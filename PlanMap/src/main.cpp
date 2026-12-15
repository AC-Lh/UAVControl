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
#include "core/apppaths.h"
#include "core/alertsound.h"
#include "core/chartexporter.h"
#include "core/flightrecorder.h"
#include "core/replayengine.h"
#include "player/sessionplayer.h"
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
#include "video/videorecorder.h"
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

QString tileCacheDir()
{
    return AppPaths::tileCacheDir();
}

QAbstractNetworkCache *sharedTileCache()
{
    if (!g_tileCache) {
        // backend 不挂父对象：它由 LockedDiskCache 独占持有并在析构里释放。
        // 曾同时把 qApp 设为 backend 的父对象，导致 qApp 先删 backend、
        // wrapper 析构再 delete 一次（正常退出即堆破坏）。
        auto *disk = new QNetworkDiskCache(nullptr);
        disk->setCacheDirectory(tileCacheDir());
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

// ---------------- 启动阶段辅助函数 ----------------

// PlanMap.exe.manifest 声明了 dpiAware=true，即由程序自己承担缩放。
// 必须在构造 QGuiApplication 之前开启，否则高 DPI 屏上界面会异常偏小。
void configureUiAttributes()
{
    QGuiApplication::setAttribute(Qt::AA_EnableHighDpiScaling);
    QGuiApplication::setAttribute(Qt::AA_UseHighDpiPixmaps);

    // 抗锯齿（2026-10-23 组件锯齿修复）：Qt Quick 场景窗口默认 0 samples、
    // 无 MSAA，而 Qt 5 的两处绘制全依赖帧缓冲多重采样做边缘 AA——
    //   · QtQuick.Shapes（GeometryRenderer）：Qt 5 自身不做边缘 AA，罗盘
    //     指针（CompassGauge）的 PathSvg 全靠它；
    //   · 所有旋转图元：姿态仪天地/地平线/刻度梯（DronePFD）是滚转旋转
    //     的矩形，非轴向直边在 0 sample 下硬边锯齿 + 滚转时闪烁爬行。
    // 8x MSAA 在桌面 GPU 上开销可忽略（整窗一块多重采样 FBO，非逐元素）。
    // 现场核显/4K 可经 PLANMAP_MSAA=0/2/4 降档（0 = 关闭）。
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
}

// QSettings（Qt.labs.settings 持久化）的标识：不设这两个值，
// QSettings 初始化失败，全部配置保存静默失效。
void configureApplicationIdentity()
{
    QCoreApplication::setOrganizationName(QStringLiteral("PlanMap"));
    QCoreApplication::setApplicationName(QStringLiteral("PlanMap"));
}

void installTileCacheMessageFilter()
{
    g_defaultMessageHandler = qInstallMessageHandler(tileCacheWarningFilter);
}

// 在线瓦片（高德）是 HTTPS-only，TLS 是硬依赖。Qt 官方不附带 OpenSSL 二进制，
// 缺失时表现为「地图全白且无任何报错」——启动就把实情打出来。
// 日志一律用 ASCII：Windows 控制台默认按 GBK 解码，中文 qInfo 会变成乱码。
void logSslSupport()
{
    qInfo() << "[SSL] supportsSsl   =" << QSslSocket::supportsSsl();
    qInfo() << "[SSL] build-time ver=" << QSslSocket::sslLibraryBuildVersionString();
    qInfo() << "[SSL] runtime  ver=" << QSslSocket::sslLibraryVersionString();
    if (!QSslSocket::supportsSsl()) {
        qWarning() << "[SSL] NOT AVAILABLE -- online tiles will all fail to load"
                   << "(offline MBTiles is unaffected). Put OpenSSL DLLs matching the"
                   << "build-time version above next to the exe.";
    }
}

quint16 mavlinkPortFromEnv()
{
    bool portOk = false;
    const int configuredPort = qEnvironmentVariableIntValue("MAVLINK_PORT", &portOk);
    if (portOk && configuredPort > 0 && configuredPort <= 65535)
        return static_cast<quint16>(configuredPort);
    return 14550;
}

// 现场部署可环境变量预配置：
//   PLANMAP_VIDEO_URL=rtsp://[user:pass@]树莓派IP:554/stream
void configureVideoStream(VideoController &videoStream)
{
    const QString envVideoUrl = qEnvironmentVariable("PLANMAP_VIDEO_URL");
    if (!envVideoUrl.isEmpty())
        videoStream.setSourceUrl(envVideoUrl);
    QObject::connect(&videoStream, &VideoController::logMessage,
                     [](const QString &line) { qInfo() << qPrintable(line); });
}

// 无边框参数绑定（load 后主窗口才存在）：
//   标题栏 32 = 顶部状态栏高度；整条 HTCAPTION 可拖动；
//   左端豁免 96 = 设置页"‹ 返回"按钮；右端初始豁免 76 = 顶栏系统按钮组。
// 初始豁免会覆盖 QML 在加载期算好的动态右端豁免（安全检测徽章/告警胶囊），
// 窗口就绪后让 QML 依当前徽章实际宽度重算一次。
void applyFramelessWindow(FramelessHelper &helper, QQmlApplicationEngine &engine)
{
    QWindow *mainWindow = qobject_cast<QWindow *>(engine.rootObjects().first());
    if (!mainWindow)
        return;
    helper.setWindow(mainWindow);
    helper.setTitleBarHeight(32);
    helper.setCaptionExcludeRight(76);
    helper.setCaptionExcludeLeft(96);
    helper.setResizeBorder(6);
    if (QObject *rootObject = engine.rootObjects().first())
        QMetaObject::invokeMethod(rootObject, "syncAlarmBarCaptionExclude");
}

// ---------------- 引擎加载后的服务集合 ----------------
//
// 声明顺序即析构逆序：本对象在 engine 之后构造、之前析构，
// 保证 image provider 不会摸到已析构的 controller/link 对象。
struct AppServices {
    explicit AppServices(QGuiApplication &app);

    SystemThemeProbe systemTheme;
    FramelessHelper framelessHelper;
    AlertSound alertSound;
    VisionLink visionLink;
    RcInput rcInput;
    GeometryFileHandler fileHandler;
    MissionFile missionFile;
    ChartExporter chartExporter;
    TileDownloader tileDownloader;
    LinkManager linkManager;
    FlightRecorder flightRecorder;
    ReplayEngine replayEngine;
    // 内嵌复盘播放器（2026-12-14）：设置页飞行回放直接使用，与独立
    // PlanMapPlayer.exe 同一套 25 帧同步引擎，界面与行为完全一致。
    SessionPlayer sessionPlayer;
    VehicleRegistry vehicleRegistry;
    FlightControl flightControl;
    GuidedControl guidedControl;
    MissionControl missionControl;
    ParameterControl parameterControl;
    CompassCalibration compassCal;
    QTimer staleTimer;
    QTimer diagnosticsTimer;
};

AppServices::AppServices(QGuiApplication &app)
    : tileDownloader(sharedTileCache(), tileCacheDir(), &app)
    , linkManager(&app)
    , flightRecorder(&app)
    , replayEngine(&app)
    , sessionPlayer(&app)
    , vehicleRegistry(&app)
    , flightControl(&linkManager, &vehicleRegistry, true, &app)
    , guidedControl(&linkManager, &vehicleRegistry, true, &app)
    , missionControl(&linkManager, &vehicleRegistry, true, &app)
    , parameterControl(&linkManager, &vehicleRegistry, true, &app)
    , compassCal(&linkManager, &vehicleRegistry, true, &app)
{
    qInfo() << "[Mission] root =" << missionFile.missionsRoot() << "(每机一个子目录)";

    // 链路管理器（恒单机化 2026-11-12）：单 UDP 常驻链路，先建链再装配，
    // primaryLink 才有值可注入
    if (!linkManager.ensureUdpLink(mavlinkPortFromEnv())) {
        qWarning() << "[MAVLink] UDP listener unavailable; telemetry disabled";
    }

    // 聚合报文流接注册表：handleMessage 有单参/双参重载，函数指针绑定
    // 二义性，走 lambda 显式选双参形态（from 用于 sysid→链路绑定路由）
    QObject::connect(&linkManager, &LinkManager::messageReceived,
                     &vehicleRegistry,
                     [this](const mavlink_message_t &msg, MavlinkLink *from) {
        // 回放期间隔离实时链路：不把实时报文混进正在回放的状态
        if (replayEngine.isOpen())
            return;
        vehicleRegistry.handleMessage(msg, from);
    });
    // 注册沿索取 AUTOPILOT_VERSION（详情页固件识别数据源）：主链路。
    if (MavlinkLink *primary = linkManager.primaryLink())
        vehicleRegistry.setLink(primary);

    // 飞行数据记录（阶段①）：连上即自动开录、断链停录；收/发双向报文都落盘。
    // 记录器只关心"报文流 + 链路状态"，不参与解算——回放阶段再把落盘流原样
    // 注入 VehicleState，保证与当时飞行完全一致。
    QObject::connect(&linkManager, &LinkManager::messageReceived,
                     &flightRecorder,
                     [this](const mavlink_message_t &msg, MavlinkLink *) {
        flightRecorder.recordMessage(msg);
    });
    QObject::connect(&linkManager, &LinkManager::messageSent,
                     &flightRecorder,
                     [this](const mavlink_message_t &msg, MavlinkLink *) {
        flightRecorder.recordMessage(msg);
    });
    QObject::connect(&linkManager, &LinkManager::linkStatesChanged,
                     &flightRecorder, [this]() {
        flightRecorder.onLinkStateChanged(linkManager.linkState());
    });

    // 飞行数据回放（阶段②）：重放报文注入注册表走 VehicleState 解算路径；
    // 跳转/首播前清空状态从零重建。回放激活（isOpen）期间已在上方隔离
    // 实时入站，且下方 staleTimer 不按真实墙钟判 stale/回收。
    QObject::connect(&replayEngine, &ReplayEngine::messageReplayed,
                     &vehicleRegistry, [this](const mavlink_message_t &msg) {
        vehicleRegistry.handleReplayMessage(msg);
    });
    QObject::connect(&replayEngine, &ReplayEngine::resetRequested,
                     &vehicleRegistry, [this]() {
        vehicleRegistry.reset();
    });

    // 连接飞控后自动读取一次全部参数（2026-11-27 用户决策）：操作员不再
    // 进设置页手点"读取全部参数"；失败不循环重试，手动按钮保留兜底
    parameterControl.setAutoReadOnConnect(true);
    qInfo() << "[Control] command gate = always enabled";

    // GCS-02：视觉任务期间，机上伴飞端与地面站引导会争抢同一 GUIDED
    // setpoint。任务活动时把引导通道整体门禁掉，只保留视觉中止/返航入口。
    QObject::connect(&visionLink, &VisionLink::changed,
                     &guidedControl, [this]() {
        guidedControl.setExternalControlActive(visionLink.taskActive());
    });

    staleTimer.setInterval(1000);
    QObject::connect(&staleTimer, &QTimer::timeout,
                     &vehicleRegistry, [this]() {
        if (replayEngine.isOpen())
            return;   // 回放期间不按真实墙钟判 stale/回收，保留重放数据
        vehicleRegistry.expireStaleData();
    });
    staleTimer.start();

    diagnosticsTimer.setInterval(5000);
    QObject::connect(&diagnosticsTimer, &QTimer::timeout,
                     &app, [this]() {
        const VehicleState *vehicle = vehicleRegistry.current();
        qInfo("[MAVLink] state=%d sysid=%d mode=%s armed=%d vehicles=%d",
              linkManager.linkState(),
              vehicle ? vehicle->sysid() : -1,
              vehicle ? qPrintable(vehicle->flightMode()) : "-",
              vehicle && vehicle->armed() ? 1 : 0,
              vehicleRegistry.vehicleCount());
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
}

// 把服务对象注册给 QML（必须在 engine.load 之前调用）。
void registerQmlContext(QQmlApplicationEngine &engine, VideoController &videoStream,
                        PlaybackController &playback, AppServices &services)
{
    engine.rootContext()->setContextProperty("systemTheme", &services.systemTheme);
    engine.rootContext()->setContextProperty("framelessHelper",
                                             &services.framelessHelper);
    // addImageProvider 接管 provider 所有权（heap 构造，勿用栈对象）
    engine.addImageProvider(QStringLiteral("video"),
                            new VideoImageProvider(&videoStream));
    engine.rootContext()->setContextProperty("videoStream", &videoStream);
    engine.rootContext()->setContextProperty("visionLink", &services.visionLink);
    engine.rootContext()->setContextProperty("rcInput", &services.rcInput);
    engine.rootContext()->setContextProperty("playback", &playback);
    engine.addImageProvider(QStringLiteral("playback"),
                            playback.createImageProvider());
    engine.rootContext()->setContextProperty("geometryFileHandler",
                                             &services.fileHandler);
    engine.rootContext()->setContextProperty("missionFile", &services.missionFile);
    engine.rootContext()->setContextProperty("chartExporter",
                                             &services.chartExporter);
    engine.rootContext()->setContextProperty("tileDownloader",
                                             &services.tileDownloader);
    engine.rootContext()->setContextProperty("linkManager", &services.linkManager);
    engine.rootContext()->setContextProperty("flightRecorder",
                                             &services.flightRecorder);
    engine.rootContext()->setContextProperty("replayEngine",
                                             &services.replayEngine);
    // 内嵌复盘播放器：设置页飞行回放用它显示"视频 + 遥测 + 25 帧控制"，
    // 与独立 PlanMapPlayer.exe 共用 SessionPlayer，界面一致。
    engine.addImageProvider(QStringLiteral("session"),
                            services.sessionPlayer.createImageProvider());
    engine.rootContext()->setContextProperty("sessionPlayer",
                                             &services.sessionPlayer);
    engine.rootContext()->setContextProperty("vehicleRegistry",
                                             &services.vehicleRegistry);
    engine.rootContext()->setContextProperty("flightControl",
                                             &services.flightControl);
    engine.rootContext()->setContextProperty("guidedControl",
                                             &services.guidedControl);
    engine.rootContext()->setContextProperty("missionControl",
                                             &services.missionControl);
    engine.rootContext()->setContextProperty("parameterControl",
                                             &services.parameterControl);
    engine.rootContext()->setContextProperty("compassCal", &services.compassCal);
    // UX-EM-04：声音提示（去重/档位策略在 main.qml noteAlarmSounds）
    engine.rootContext()->setContextProperty("alertSound", &services.alertSound);
    engine.rootContext()->setContextProperty("currentVehicle",
                                             services.vehicleRegistry.currentObject());
    QObject::connect(&services.vehicleRegistry, &VehicleRegistry::currentChanged,
                     &engine, [&engine, &services]() {
        engine.rootContext()->setContextProperty(
            "currentVehicle", services.vehicleRegistry.currentObject());
    });
}

} // namespace

int main(int argc, char *argv[])
{
    configureUiAttributes();
    configureApplicationIdentity();

    // Controls 2 不需要 QtWidgets，故用 QGuiApplication。
    QGuiApplication app(argc, argv);
    app.setFont(QFont("Microsoft YaHei"));
    // 装在引擎初始化之前，保证首批瓦片请求就已经在过滤之下。
    installTileCacheMessageFilter();
    logSslSupport();

    // 图传链路：RTSP → RTP → 组帧 → FFmpeg 解码。声明在 engine 之前：
    // 栈析构逆序保证 engine（及其拥有的 VideoImageProvider）先死。
    VideoController videoStream;
    configureVideoStream(videoStream);

    // 录像回放控制器独立装配（隔离原则：回放故障不影响实时图传）。
    PlaybackController playback;

    // NAM 工厂：声明在 engine 之前（栈析构逆序 → factory 比 engine 后死），
    // 且必须在 engine.load() 之前安装。
    CachingNetworkAccessManagerFactory namFactory;
    QQmlApplicationEngine engine;
    engine.setNetworkAccessManagerFactory(&namFactory);

    // 引擎之后构造、之前析构：系统主题、无边框、视觉/遥控链路、链路与各控制类。
    AppServices services(app);
    app.installNativeEventFilter(&services.framelessHelper);
    registerQmlContext(engine, videoStream, playback, services);

    // 一次飞行一个文件夹（2026-12-14）：数据开录即让同批视频写进同一目录，
    // 数据封口即收视频。视频晚于数据连上时，streaming 变true 再补一次启动。
    if (VideoRecorder *vr = qobject_cast<VideoRecorder *>(videoStream.recorder())) {
        QObject::connect(&services.flightRecorder, &FlightRecorder::sessionStarted,
                         vr, [&videoStream, vr](const QString &dir) {
            vr->setOutputDir(dir);
            if (videoStream.streaming() && !vr->recording())
                vr->start();
        });
        QObject::connect(&services.flightRecorder, &FlightRecorder::sessionFinished,
                         vr, [vr](const QString &) {
            if (vr->recording())
                vr->stop();
            vr->setOutputDir(QString());   // 回到手动录像的默认目录
        });
        QObject::connect(&videoStream, &VideoController::stateChanged,
                         vr, [&videoStream, &services, vr]() {
            if (videoStream.streaming() && services.flightRecorder.recording()
                    && !vr->recording() && !vr->outputDir().isEmpty()) {
                vr->start();
            }
        });
    }

    engine.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));
    if (engine.rootObjects().isEmpty()) {
        qCritical() << "Failed to load QML!";
        return -1;
    }

    applyFramelessWindow(services.framelessHelper, engine);
    const int rc = app.exec();
    // 退出前先销毁 QML 组件树：QML 端的 Component.onDestruction 与退出期
    // 绑定求值可能访问 context property（服务对象），必须在 AppServices
    // 析构之前跑完，消除 teardown 期悬垂访问窗口。app.exec() 已返回，
    // 事件循环停止，services 内的定时器此刻不会触发。
    const QList<QObject *> roots = engine.rootObjects();
    for (QObject *root : roots) {
        delete root;
    }
    return rc;
}
