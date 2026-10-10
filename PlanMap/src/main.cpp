#include <QGuiApplication>
#include <QApplication>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQmlNetworkAccessManagerFactory>
#include <QNetworkAccessManager>
#include <QNetworkDiskCache>
#include <QNetworkRequest>
#include <QStandardPaths>
#include <QDebug>
#include <QFont>
#include <QTimer>
#include <QSslSocket>

#include "control/flightcontrol.h"
#include "control/missioncontrol.h"
#include "control/parametercontrol.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/mavlinklink.h"
#include "map/tiledownloader.h"
#include "mission/geometryfilehandler.h"
#include "mission/missionfile.h"
#include "ui/QfiQuickInstruments.h"

namespace {

// 瓦片是"内容永不变"的资源：同一 z/x/y 永远是同一张图。AlwaysCache 的语义是
// 「缓存有就绝不碰网络，没有才走网络」—— 于是浏览过一次的区域永久落盘，
// 断网启动也能正常出图、规划、飞行；未缓存的瓦片显示空白（地图留白不报错）。
// 默认的 PreferNetwork 策略做不到这一点：缓存过期后它会先问网络，断网直接报错。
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
                             QNetworkRequest::AlwaysCache);
            return QNetworkAccessManager::createRequest(op, req, outgoingData);
        }
        return QNetworkAccessManager::createRequest(op, originalRequest, outgoingData);
    }
};

} // namespace

// Qt 5.12 已知良性警告：QNetworkDiskCache + AlwaysCache 命中缓存时，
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
// 读写同一个 QNetworkDiskCache 实例——多个实例指向同一目录会互相破坏
// 缓存索引。共享后，预下载的瓦片显示层直接 AlwaysCache 命中。
QNetworkDiskCache *g_tileCache = nullptr;
QNetworkDiskCache *sharedTileCache()
{
    if (!g_tileCache) {
        g_tileCache = new QNetworkDiskCache(qApp);
        g_tileCache->setCacheDirectory(QStandardPaths::writableLocation(
                                           QStandardPaths::CacheLocation)
                                       + QStringLiteral("/tiles"));
        // QNetworkDiskCache 默认只有 50 MB，对瓦片地图远远不够。
        // 一张瓦片约 30-80 KB，2 GB 可存数万张，足以覆盖常用作业区域。
        g_tileCache->setMaximumCacheSize(2LL * 1024 * 1024 * 1024);
        qInfo() << "[Tiles] disk cache at" << g_tileCache->cacheDirectory()
                << "max" << (g_tileCache->maximumCacheSize() / (1024 * 1024)) << "MB"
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
        return nam;
    }
};

int main(int argc, char *argv[])
{
    // PlanMap.exe.manifest 声明了 dpiAware=true，即由程序自己承担缩放。
    // 必须在构造 QGuiApplication 之前开启，否则高 DPI 屏上界面会异常偏小。
    QGuiApplication::setAttribute(Qt::AA_EnableHighDpiScaling);
    QGuiApplication::setAttribute(Qt::AA_UseHighDpiPixmaps);

    // Controls 2 + qfi 飞行仪表（QWidget 系）都需要 QApplication：QWidget 在
    // QGuiApplication 下构造会直接 fatal。QGC 同样是 QApplication + QML 组合。
    QApplication app(argc, argv);
    app.setFont(QFont("Microsoft YaHei"));
    // 装在引擎初始化之前，保证首批瓦片请求就已经在过滤之下（见过滤函数注释）。
    g_defaultMessageHandler = qInstallMessageHandler(tileCacheWarningFilter);

    // QFlightInstruments（MIT）仪表的 QML 类型：import QFlightInstruments 1.0
    qmlRegisterType<QfiQuickEadi>("QFlightInstruments", 1, 0, "Eadi");
    qmlRegisterType<QfiQuickEhsi>("QFlightInstruments", 1, 0, "Ehsi");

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

    QQmlApplicationEngine engine;
    // 必须在 engine.load() 之前安装：QML 的 Image 网络请求是在引擎初始化时
    // 取用该工厂的，装晚了就不生效。
    engine.setNetworkAccessManagerFactory(new CachingNetworkAccessManagerFactory);

    GeometryFileHandler fileHandler;
    engine.rootContext()->setContextProperty("geometryFileHandler", &fileHandler);

    MissionFile missionFile;
    engine.rootContext()->setContextProperty("missionFile", &missionFile);
    qInfo() << "[Mission] root =" << missionFile.missionsRoot() << "(每机一个子目录)";

    TileDownloader tileDownloader(sharedTileCache(), &app);
    engine.rootContext()->setContextProperty("tileDownloader", &tileDownloader);

    MavlinkLink mavlinkLink(&app);
    VehicleRegistry vehicleRegistry(&app);
    QObject::connect(&mavlinkLink, &MavlinkLink::messageReceived,
                     &vehicleRegistry, &VehicleRegistry::handleMessage);

    const bool sitlControlsEnabled =
        qEnvironmentVariable("PLANMAP_SITL_CONTROLS") == QStringLiteral("1");
    FlightControl flightControl(&mavlinkLink, &vehicleRegistry,
                                sitlControlsEnabled, &app);
    MissionControl missionControl(&mavlinkLink, &vehicleRegistry,
                                  sitlControlsEnabled, &app);
    ParameterControl parameterControl(&mavlinkLink, &vehicleRegistry,
                                      sitlControlsEnabled, &app);

    engine.rootContext()->setContextProperty("mavlinkLink", &mavlinkLink);
    engine.rootContext()->setContextProperty("vehicleRegistry", &vehicleRegistry);
    engine.rootContext()->setContextProperty("flightControl", &flightControl);
    engine.rootContext()->setContextProperty("missionControl", &missionControl);
    engine.rootContext()->setContextProperty("parameterControl",
                                             &parameterControl);
    engine.rootContext()->setContextProperty("currentVehicle",
                                             vehicleRegistry.currentObject());
    qInfo() << "[Control] SITL controls enabled =" << sitlControlsEnabled;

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
                     &app, [&mavlinkLink, &vehicleRegistry]() {
        const VehicleState *vehicle = vehicleRegistry.current();
        qInfo("[MAVLink] state=%d rx=%llu drop=%llu last=%u peer=%s "
              "sysid=%d mode=%s armed=%d",
              static_cast<int>(mavlinkLink.linkState()),
              static_cast<unsigned long long>(mavlinkLink.packetsReceived()),
              static_cast<unsigned long long>(mavlinkLink.packetsDropped()),
              mavlinkLink.lastMessageId(),
              qPrintable(mavlinkLink.peerText()),
              vehicle ? vehicle->sysid() : -1,
              vehicle ? qPrintable(vehicle->flightMode()) : "-",
              vehicle && vehicle->armed() ? 1 : 0);
    });
    diagnosticsTimer.start();

    bool portOk = false;
    const int configuredPort = qEnvironmentVariableIntValue("MAVLINK_PORT", &portOk);
    const quint16 mavlinkPort = portOk && configuredPort > 0
        && configuredPort <= 65535
        ? static_cast<quint16>(configuredPort)
        : 14550;
    if (!mavlinkLink.start(mavlinkPort)) {
        qWarning() << "[MAVLink] UDP listener unavailable; telemetry disabled";
    }

    engine.load(QUrl(QStringLiteral("qrc:/qml/main.qml")));

    if (engine.rootObjects().isEmpty()) {
        qCritical() << "Failed to load QML!";
        return -1;
    }

    return app.exec();
}
