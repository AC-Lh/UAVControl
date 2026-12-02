#include <QGuiApplication>
#include <QAbstractNetworkCache>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQmlNetworkAccessManagerFactory>
#include <QMutex>
#include <QNetworkAccessManager>
#include <QNetworkDiskCache>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QStandardPaths>
#include <QDebug>
#include <QFont>
#include <QTimer>
#include <QSslSocket>
#include <QSurfaceFormat>
#include <QWindow>

#include "control/flightcontrol.h"
#include "control/guidedcontrol.h"
#include "control/missioncontrol.h"
#include "control/parametercontrol.h"
#include "control/compasscalibration.h"
#include "control/rcinput.h"
#include "control/visionlink.h"
#include "core/chartexporter.h"
#include "core/framelesshelper.h"
#include "core/systemtheme.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/linkmanager.h"
#include "link/mavlinklink.h"
#include "map/tiledownloader.h"
#include "mission/geometryfilehandler.h"
#include "mission/missionfile.h"
#include "video/playbackcontroller.h"
#include "video/videocontroller.h"
#include "video/videoimageprovider.h"

namespace {

// 瓦片是"内容永不变"的资源：同一 z/x/y 永远是同一张图。PreferCache 的语义是
// 「缓存有就直接用（无论是否过期），没有才走网络」—— 于是浏览过一次的区域永久落盘，
// 断网启动也能正常出图、规划、飞行；未缓存的瓦片自动联网下载。
//
// 曾经用过 AlwaysCache：语义是「只读缓存，绝不碰网络」，缓存未命中时 Qt 5.12
// 不会回退网络而是直接报 ContentNotFoundError —— 首次浏览（缓存必然为空）时
// 所有瓦片全部失败，地图永久全白；且失败路径不写缓存，永远无法自愈。
// 实测复现：最小 QNAM 程序对同一高德 URL，AlwaysCache+空缓存 = ContentNotFoundError，
// PreferCache = HTTP 200。故改为 PreferCache。
// 只对高德域名启用，不影响将来可能加入的其它 HTTP 调用。
class TileCacheAccessManager : public QNetworkAccessManager
{
public:
    using QNetworkAccessManager::QNetworkAccessManager;

protected:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &originalRequest,
                                 QIODevice *outgoingData) override
    {
        if (op == GetOperation
            && originalRequest.url().host().contains(QStringLiteral("autonavi.com"))) {
            QNetworkRequest req(originalRequest);
            req.setAttribute(QNetworkRequest::CacheLoadControlAttribute,
                             QNetworkRequest::PreferCache);
            return QNetworkAccessManager::createRequest(op, req, outgoingData);
        }
        return QNetworkAccessManager::createRequest(op, originalRequest, outgoingData);
    }
};

// QNetworkDiskCache 的互斥包装：全部缓存表操作（prepare/data/insert/
// remove/metaData/clear）跨 GUI 线程与 QQuickPixmapReader 线程共享单实例，
// 无锁并发是结构性数据竞争（见 sharedTileCache 注释）。
// backend 的内部过期 timer 不经此锁，剩余窗口极小且 Qt 5.12 无从根治。
// 注：Qt 5.12 的 prepare() 返回 QIODevice*，其后续写入发生在调用方线程
// 锁外——锁保护的是缓存表结构操作本身。
class LockedDiskCache : public QAbstractNetworkCache
{
public:
    LockedDiskCache(QNetworkDiskCache *backend, QObject *parent)
        : QAbstractNetworkCache(parent)
        , m_backend(backend)
    {
    }
    ~LockedDiskCache() override { delete m_backend; }

    QNetworkCacheMetaData metaData(const QUrl &url) override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->metaData(url);
    }
    void updateMetaData(const QNetworkCacheMetaData &metaData) override
    {
        QMutexLocker locker(&m_mutex);
        m_backend->updateMetaData(metaData);
    }
    QIODevice *data(const QUrl &url) override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->data(url);
    }
    bool remove(const QUrl &url) override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->remove(url);
    }
    qint64 cacheSize() const override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->cacheSize();
    }
    void clear() override
    {
        QMutexLocker locker(&m_mutex);
        m_backend->clear();
    }
    void insert(QIODevice *device) override
    {
        QMutexLocker locker(&m_mutex);
        m_backend->insert(device);
    }
    QIODevice *prepare(const QNetworkCacheMetaData &metaData) override
    {
        QMutexLocker locker(&m_mutex);
        return m_backend->prepare(metaData);
    }

private:
    mutable QMutex m_mutex;
    QNetworkDiskCache *m_backend;
};

} // namespace

// Qt 5.12 已知良性警告：QNetworkDiskCache + PreferCache/AlwaysCache 命中缓存时，
// _q_startOperation 会同时走"缓存后端同步完成"与"常规启动"两条路径，
// 于是每个缓存瓦片打一条日志。瓦片照常出图，Qt 5.12 已 EOL 不会再修。
// 这里按完整消息文本精确过滤这一条，其余日志原样转发给默认处理器 ——
// 本应用里 QNetworkReplyImpl 只有瓦片一个用户，不会误吞别处的真实问题。
QtMessageHandler g_defaultMessageHandler = nullptr;
void tileCacheWarningFilter(QtMsgType type, const QMessageLogContext &context,
                            const QString &message)
{
    if (message.contains(QStringLiteral("_q_startOperation was called more than once")))
        return;
    if (g_defaultMessageHandler)
        g_defaultMessageHandler(type, context, message);
}

// 给 QML 的 Image 网络加载装磁盘缓存。
// 不装的话只有 QML 内存图像缓存（默认约 2 MB ≈ 8 张 256×256 瓦片），
// 而一个 1600×900 窗口需要约 28 张 —— 平移时瓦片会被反复重新下载。
//
// 缓存是全局共享单例：QML 显示层与 TileDownloader（离线包预下载）必须
// 读写同一个缓存实例——多个实例指向同一目录会互相破坏缓存索引。共享后，
// 预下载的瓦片显示层直接 PreferCache 命中。
//
// 线程模型：Qt 5.12 的 QQuickPixmapReader 是独立线程，工厂 create() 在该
// 线程被调用，显示层 NAM 的缓存命中/写入跑在 reader 线程；TileDownloader
// 的 metaData/remove/clear/下载写入跑在 GUI 线程。QNetworkDiskCache 无内部
// 锁，两线程并发访问同一实例是数据竞争（QCache 结构性破坏，症状即下文
// 记录的"命中路径访问冲突"）。LockedDiskCache 用互斥量把全部缓存表操作
// 串行化——backend 内部的容量过期 timer 仍有极小窗口（Qt 5.12 无从根治），
// 但高频 per-tile 路径的竞争面已消除。
QAbstractNetworkCache *g_tileCache = nullptr;
QAbstractNetworkCache *sharedTileCache()
{
    if (!g_tileCache) {
        // backend 不挂父对象：它由 LockedDiskCache 独占持有并在析构里释放。
        // 曾同时把 qApp 设为 backend 的父对象，导致 qApp 先删 backend、
        // wrapper 析构再 delete 一次（正常退出即堆破坏）。
        auto *disk = new QNetworkDiskCache(nullptr);
        disk->setCacheDirectory(QStandardPaths::writableLocation(
                                    QStandardPaths::CacheLocation)
                                + QStringLiteral("/tiles"));
        // QNetworkDiskCache 默认只有 50 MB，对瓦片地图远远不够。
        // 一张瓦片约 30-80 KB，2 GB 可存数万张，足以覆盖常用作业区域。
        disk->setMaximumCacheSize(2LL * 1024 * 1024 * 1024);
        g_tileCache = new LockedDiskCache(disk, qApp);
        qInfo() << "[Tiles] disk cache at" << disk->cacheDirectory()
                << "max" << (disk->maximumCacheSize() / (1024 * 1024)) << "MB"
                << "(cache-first: browsed tiles work offline)";
    }
    return g_tileCache;
}

class CachingNetworkAccessManagerFactory : public QQmlNetworkAccessManagerFactory
{
public:
    QNetworkAccessManager *create(QObject *parent) override
    {
        auto *nam = new TileCacheAccessManager(parent);
        nam->setCache(sharedTileCache());
        // sslErrors 显式处理：Qt 默认（信号无人接）整个请求静默失败。
        // 瓦片源是公开 CDN，证书异常多因现场系统时间漂移/节点轮换，
        // 地图可用性优先——显式忽略并留日志
        QObject::connect(nam, &QNetworkAccessManager::sslErrors, nam,
                         [](QNetworkReply *reply, const QList<QSslError> &errors) {
            const QUrl url = reply->url();
            if (!TileDownloader::sslErrorsIgnorable(url, errors)) {
                qWarning() << "[SSL] tile cert refused for" << url.host()
                           << (errors.isEmpty() ? QString()
                                                : errors.first().errorString());
                return;   // 不忽略：请求失败并进入显示层失败计数
            }
            qWarning() << "[SSL] tile cert issue ignored for" << url.host();
            reply->ignoreSslErrors();
        });
        return nam;
    }
};

int main(int argc, char *argv[])
{
    // PlanMap.exe.manifest 声明了 dpiAware=true，即由程序自己承担缩放。
    // 必须在构造 QGuiApplication 之前开启，否则高 DPI 屏上界面会异常偏小。
    QGuiApplication::setAttribute(Qt::AA_EnableHighDpiScaling);
    QGuiApplication::setAttribute(Qt::AA_UseHighDpiPixmaps);

    // 抗锯齿（2026-10-23 组件锯齿修复）：Qt Quick 场景窗口默认 0 samples、
    // 无 MSAA，而 Qt 5 的两处绘制全依赖帧缓冲多重采样做边缘 AA——
    //   · QtQuick.Shapes（GeometryRenderer）：Qt 5 自身不做边缘 AA，罗盘
    //     指针（CompassGauge）的 PathSvg 全靠它；
    //   · 所有旋转图元：姿态仪天地/地平线/刻度梯（DronePFD）是滚转旋转
    //     的矩形，非轴向直边在 0 sample 下硬边锯齿 + 滚转时闪烁爬行。
    // 8x MSAA 在桌面 GPU 上开销可忽略（整窗一块多重采样 FBO，非逐元素）。
    // 必须在 QGuiApplication 构造前设置默认格式才生效。
    // 现场核显/4K 可经 PLANMAP_MSAA=0/2/4 降档（0 = 关闭）——降档只会让
    // Shapes/旋转图元边缘略硬，不改变任何布局或功能。
    QSurfaceFormat fmt = QSurfaceFormat::defaultFormat();
    int msaaSamples = 8;
    bool msaaOk = false;
    const int envSamples = qEnvironmentVariableIntValue("PLANMAP_MSAA", &msaaOk);
    if (msaaOk && (envSamples == 0 || envSamples == 2
                   || envSamples == 4 || envSamples == 8)) {
        msaaSamples = envSamples;
    }
    fmt.setSamples(msaaSamples);
    QSurfaceFormat::setDefaultFormat(fmt);

    // QSettings（Qt.labs.settings 持久化）的标识：不设这两个值，
    // QSettings 初始化失败，全部配置保存静默失效（启动日志有
    // "Failed to initialize QSettings" 警告）
    QCoreApplication::setOrganizationName(QStringLiteral("PlanMap"));
    QCoreApplication::setApplicationName(QStringLiteral("PlanMap"));

    // Controls 2 不需要 QtWidgets，故用 QGuiApplication（M2 步骤一已完成控件迁移）。
    QGuiApplication app(argc, argv);
    app.setFont(QFont("Microsoft YaHei"));
    // 装在引擎初始化之前，保证首批瓦片请求就已经在过滤之下（见过滤函数注释）。
    g_defaultMessageHandler = qInstallMessageHandler(tileCacheWarningFilter);

    // 在线瓦片（高德）是 HTTPS-only，TLS 是硬依赖。Qt 官方不附带 OpenSSL 二进制，
    // 缺失时表现为「地图全白且无任何报错」，极难排查 —— 所以启动就把实情打出来。
    // 日志一律用 ASCII：Windows 控制台默认按 GBK 解码，中文 qInfo 会变成乱码，
    // 而这段信息恰恰是现场排查时最需要看清楚的。
    qInfo() << "[SSL] supportsSsl   =" << QSslSocket::supportsSsl();
    qInfo() << "[SSL] build-time ver=" << QSslSocket::sslLibraryBuildVersionString();
    qInfo() << "[SSL] runtime  ver=" << QSslSocket::sslLibraryVersionString();
    if (!QSslSocket::supportsSsl()) {
        qWarning() << "[SSL] NOT AVAILABLE -- online tiles will all fail to load"
                   << "(offline MBTiles is unaffected). Put OpenSSL DLLs matching the"
                   << "build-time version above next to the exe.";
    }

    // 图传链路（M5）：RTSP → RTP → 组帧 → FFmpeg 解码。声明在 engine
    // 之前：栈析构逆序保证 engine（及其拥有的 VideoImageProvider）先死，
    // provider 不会摸到悬垂的 controller。
    VideoController videoStream;
    // 现场部署可环境变量预配置：
    //   PLANMAP_VIDEO_URL=rtsp://[user:pass@]树莓派IP:554/stream
    const QString envVideoUrl = qEnvironmentVariable("PLANMAP_VIDEO_URL");
    if (!envVideoUrl.isEmpty())
        videoStream.setSourceUrl(envVideoUrl);
    QObject::connect(&videoStream, &VideoController::logMessage,
                     [](const QString &line) { qInfo() << qPrintable(line); });

    // 录像回放（2026-10-27 视频回放功能）：录制器组合在 videoStream
    // 里（videoStream.recorder），回放控制器独立装配（隔离原则：
    // 回放链路故障不影响实时图传）。
    // 与 videoStream 同理声明在 engine 之前：栈析构逆序保证 engine（及其
    // 拥有的 PlaybackImageProvider）先死，provider 不会摸到悬垂的 controller。
    PlaybackController playback;

    // NAM 工厂：声明在 engine 之前（栈析构逆序 → factory 比 engine 后死）。
    // 必须在 engine.load() 之前安装：QML 的 Image 网络请求是在引擎初始化时
    // 取用该工厂的，装晚了就不生效。栈对象——引擎文档明确不接管工厂所有权，
    // 裸 new 是进程级泄漏
    CachingNetworkAccessManagerFactory namFactory;
    QQmlApplicationEngine engine;
    engine.setNetworkAccessManagerFactory(&namFactory);

    // 系统深浅色探测（主题跟随系统用）：首启 QML 读 appUsesDarkTheme
    // 决定初始主题。必须先于 load() 注册——main.qml 顶层 onCompleted 就读它。
    SystemThemeProbe systemTheme;
    engine.rootContext()->setContextProperty("systemTheme", &systemTheme);

    // 无边框窗口（P3）：WM_NCCALCSIZE 吃掉系统标题栏，QML 顶部状态栏即
    // 自绘标题栏。native 事件让拖动/8 向缩放/Aero Snap 保持系统级体验
    //（Qt 5.12 无 startSystemMove，QML 手写不可行——见类注释）。
    FramelessHelper framelessHelper;
    app.installNativeEventFilter(&framelessHelper);
    // 暴露给 QML：告警条迁入顶栏后按告警状态动态调右端豁免带
    //（setCaptionExcludeRight，见 framelesshelper.h 注释）
    engine.rootContext()->setContextProperty("framelessHelper", &framelessHelper);

    // addImageProvider 接管 provider 所有权（heap 构造，勿用栈对象）
    engine.addImageProvider(QStringLiteral("video"),
                            new VideoImageProvider(&videoStream));
    engine.rootContext()->setContextProperty("videoStream", &videoStream);

    // 视觉降落伴飞链路（WSL 侧 vision_service.py 的 TCP 控制通道）：
    // 地面站只发 START/ABORT 并显示阶段，制导与检测在伴飞端完成
    VisionLink visionLink;
    engine.rootContext()->setContextProperty("visionLink", &visionLink);

    // 遥控器/手柄输入（2026-11-30）：只读设备并归一化，不发任何报文——
    // 与虚拟摇杆共用 QML 侧同一个 10Hz MANUAL_CONTROL 发送器（遥控器
    // 有杆量时接管，摇杆盘只做实时回显）。无设备时 connected 恒 false。
    RcInput rcInput;
    engine.rootContext()->setContextProperty("rcInput", &rcInput);

    // 回放控制器的上下文属性与图像 provider 注册（对象本身已在 engine
    // 之前声明，见上方注释）
    engine.rootContext()->setContextProperty("playback", &playback);
    engine.addImageProvider(QStringLiteral("playback"),
                            playback.createImageProvider());

    GeometryFileHandler fileHandler;
    engine.rootContext()->setContextProperty("geometryFileHandler", &fileHandler);

    MissionFile missionFile;
    engine.rootContext()->setContextProperty("missionFile", &missionFile);
    qInfo() << "[Mission] root =" << missionFile.missionsRoot() << "(每机一个子目录)";

    ChartExporter chartExporter;
    engine.rootContext()->setContextProperty("chartExporter", &chartExporter);

    TileDownloader tileDownloader(sharedTileCache(),
                                  QStandardPaths::writableLocation(
                                      QStandardPaths::CacheLocation)
                                      + QStringLiteral("/tiles"), &app);
    engine.rootContext()->setContextProperty("tileDownloader", &tileDownloader);

    // 数传端口：MAVLINK_PORT 环境变量或默认 14550（appSettings 持久化
    // 端口列表由 QML 侧后续应用，本阶段只装配环境变量单口）
    bool portOk = false;
    const int configuredPort = qEnvironmentVariableIntValue("MAVLINK_PORT", &portOk);
    const quint16 mavlinkPort = portOk && configuredPort > 0
        && configuredPort <= 65535
        ? static_cast<quint16>(configuredPort)
        : 14550;

    // 链路管理器（恒单机化 2026-11-12）：单 UDP 常驻链路，先建链再装配，
    // primaryLink 才有值可注入
    LinkManager linkManager(&app);
    if (!linkManager.ensureUdpLink(mavlinkPort)) {
        qWarning() << "[MAVLink] UDP listener unavailable; telemetry disabled";
    }
    VehicleRegistry vehicleRegistry(&app);
    // 聚合报文流接注册表：handleMessage 有单参/双参重载，函数指针绑定
    // 二义性，走 lambda 显式选双参形态（from 用于 sysid→链路绑定路由）
    QObject::connect(&linkManager, &LinkManager::messageReceived,
                     &vehicleRegistry,
                     [&vehicleRegistry](const mavlink_message_t &msg,
                                        MavlinkLink *from) {
        vehicleRegistry.handleMessage(msg, from);
    });
    // 注册沿索取 AUTOPILOT_VERSION（详情页固件识别数据源）：
    // 主链路；ensureUdpLink 失败时为空，守卫后再注入
    if (MavlinkLink *primary = linkManager.primaryLink()) {
        vehicleRegistry.setLink(primary);
    }

    // 控制功能恒启用（2026-11-13 用户决策）：仿真与真机不区别对待，
    // 移除 PLANMAP_SITL_CONTROLS 环境变量门禁。控制类的 enabled 形参
    // 保留——测试仍需注入禁用态验证门禁逻辑本身，只是运行时不再有
    // 环境变量入口（改门禁只需改这一个值）。
    constexpr bool controlsEnabled = true;
    FlightControl flightControl(&linkManager, &vehicleRegistry,
                                controlsEnabled, &app);
    // 引导控制（2026-11-28）：地图指点飞行 / 改高 / 改速 / 绕点 / ROI /
    // 虚拟摇杆。位置目标与 MANUAL_CONTROL 无 ACK，命令类沿用同一重发惯例
    GuidedControl guidedControl(&linkManager, &vehicleRegistry,
                                controlsEnabled, &app);
    MissionControl missionControl(&linkManager, &vehicleRegistry,
                                  controlsEnabled, &app);
    ParameterControl parameterControl(&linkManager, &vehicleRegistry,
                                      controlsEnabled, &app);
    // 连接飞控后自动读取一次全部参数（2026-11-27 用户决策）：操作员不再
    // 进设置页手点"读取全部参数"；失败不循环重试，手动按钮保留兜底
    parameterControl.setAutoReadOnConnect(true);
    CompassCalibration compassCal(&linkManager, &vehicleRegistry,
                                  controlsEnabled, &app);

    // QML 侧 main.qml 后续阶段改绑 linkManager 聚合属性/快照
    engine.rootContext()->setContextProperty("linkManager", &linkManager);
    engine.rootContext()->setContextProperty("vehicleRegistry", &vehicleRegistry);
    engine.rootContext()->setContextProperty("flightControl", &flightControl);
    engine.rootContext()->setContextProperty("guidedControl", &guidedControl);
    engine.rootContext()->setContextProperty("missionControl", &missionControl);
    engine.rootContext()->setContextProperty("parameterControl",
                                             &parameterControl);
    engine.rootContext()->setContextProperty("compassCal", &compassCal);
    engine.rootContext()->setContextProperty("currentVehicle",
                                             vehicleRegistry.currentObject());
    qInfo() << "[Control] command gate = always enabled";

    QObject::connect(&vehicleRegistry, &VehicleRegistry::currentChanged,
                     &engine, [&engine, &vehicleRegistry]() {
        engine.rootContext()->setContextProperty(
            "currentVehicle", vehicleRegistry.currentObject());
    });

    QTimer staleTimer;
    staleTimer.setInterval(1000);
    QObject::connect(&staleTimer, &QTimer::timeout,
                     &vehicleRegistry, [&vehicleRegistry]() {
        vehicleRegistry.expireStaleData();
    });
    staleTimer.start();

    QTimer diagnosticsTimer;
    diagnosticsTimer.setInterval(5000);
    QObject::connect(&diagnosticsTimer, &QTimer::timeout,
                     &app, [&linkManager, &vehicleRegistry]() {
        const VehicleState *vehicle = vehicleRegistry.current();
        // 聚合行：刻度 + 当前机概览（保持单行可 grep）
        qInfo("[MAVLink] state=%d sysid=%d mode=%s armed=%d vehicles=%d",
              linkManager.linkState(),
              vehicle ? vehicle->sysid() : -1,
              vehicle ? qPrintable(vehicle->flightMode()) : "-",
              vehicle && vehicle->armed() ? 1 : 0,
              vehicleRegistry.vehicleCount());
        // 逐链路行（2026-10-26 路线 B）：多链路下只看主链路会漏掉其余口
        // 的断流/丢包——真机多机调试按链路逐行对账
        const QVariantList snapshot = linkManager.linksSnapshot();
        for (const QVariant &entry : snapshot) {
            const QVariantMap l = entry.toMap();
            qInfo("[MAVLink] link=%s state=%d rx=%llu drop=%llu rej=%llu "
                  "peer=%s%s",
                  qPrintable(l.value("id").toString()),
                  l.value("state").toInt(),
                  static_cast<unsigned long long>(
                      l.value("packetsReceived").toULongLong()),
                  static_cast<unsigned long long>(
                      l.value("packetsDropped").toULongLong()),
                  static_cast<unsigned long long>(
                      l.value("packetsRejected").toULongLong()),
                  qPrintable(l.value("peerText").toString()),
                  l.value("primary").toBool() ? " [primary]" : "");
        }
    });
    diagnosticsTimer.start();

    engine.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));

    if (engine.rootObjects().isEmpty()) {
        qCritical() << "Failed to load QML!";
        return -1;
    }

    // 无边框参数绑定（load 后主窗口才存在）：
    //   标题栏 32 = 顶部状态栏高度（与 main.qml 顶栏 implicitHeight 同步，
    //   2026-10-16 G-chrome 优化 30→32，对齐市面 GCS 顶栏下限；整条
    //   HTCAPTION 可拖动，双击最大化、
    //   贴边分屏、最大化后拖拽还原均为系统原生行为）；窗口三钮已于
    //   2026-10-11 移除，退出走顶栏"退出"图标按钮（带确认框，2026-10-16
    //   从右栏标题行迁入顶栏右端）或 Alt+F4 / Alt+Space 系统菜单（原生
    //   保留）；左端豁免
    //   96 逻辑像素 = 设置页"‹ 返回"按钮（12+68+边距，Theme.spaceMD 起）
    //   ——设置页 headerBar 在窗口顶部 y<32 内，不豁免点击会被拖动区
    //   消费（返回按钮点不动的根因）；主界面顶栏左端同区域为 logo/
    //   标题（非交互），拖动区损失可忽略；边缘命中带 6 逻辑像素。
    if (QWindow *mainWindow = qobject_cast<QWindow *>(engine.rootObjects().first())) {
        framelessHelper.setWindow(mainWindow);
        framelessHelper.setTitleBarHeight(32);
        // 顶栏右端豁免 76 逻辑像素 = 顶栏系统按钮组（设置/退出图标按钮，
        // 2026-10-16 从右栏标题行迁入：右边距 12 + 28 + 4 + 28 留 4 缓冲）。
        // 豁免区内不返回 HTCAPTION，QML 按钮才能收到点击；其余顶栏仍整条可拖动。
        framelessHelper.setCaptionExcludeRight(76);
        framelessHelper.setCaptionExcludeLeft(96);
        framelessHelper.setResizeBorder(6);
        // 上面的初始豁免会把 QML 在加载期算好的动态右端豁免（安全检测
        // 徽章 / 告警胶囊，2026-11-27）覆盖回 76——窗口就绪后让 QML 依
        // 当前徽章实际宽度重算一次，否则徽章点击会被 HTCAPTION 拖动区吞掉。
        if (QObject *rootObject = engine.rootObjects().first())
            QMetaObject::invokeMethod(rootObject, "syncAlarmBarCaptionExclude");
    }

    return app.exec();
}
