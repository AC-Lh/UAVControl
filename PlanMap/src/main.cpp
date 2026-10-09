#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQmlNetworkAccessManagerFactory>
#include <QNetworkAccessManager>
#include <QNetworkDiskCache>
#include <QStandardPaths>
#include <QDebug>
#include <QFont>
#include <QTimer>
#include <QSslSocket>

#include "control/flightcontrol.h"
#include "control/missioncontrol.h"
#include "core/vehicleregistry.h"
#include "core/vehiclestate.h"
#include "link/mavlinklink.h"
#include "mission/geometryfilehandler.h"
#include "mission/missionfile.h"

// 给 QML 的 Image 网络加载装磁盘缓存。
// 不装的话只有 QML 内存图像缓存（默认约 2 MB ≈ 8 张 256×256 瓦片），
// 而一个 1600×900 窗口需要约 28 张 —— 平移时瓦片会被反复重新下载。
class CachingNetworkAccessManagerFactory : public QQmlNetworkAccessManagerFactory
{
public:
    QNetworkAccessManager *create(QObject *parent) override
    {
        auto *nam = new QNetworkAccessManager(parent);
        auto *cache = new QNetworkDiskCache(nam);
        cache->setCacheDirectory(QStandardPaths::writableLocation(QStandardPaths::CacheLocation)
                                 + QStringLiteral("/tiles"));
        // QNetworkDiskCache 默认只有 50 MB，对瓦片地图远远不够。
        // 一张瓦片约 30-80 KB，2 GB 可存数万张，足以覆盖常用作业区域。
        cache->setMaximumCacheSize(2LL * 1024 * 1024 * 1024);
        nam->setCache(cache);
        qInfo() << "[Tiles] disk cache at" << cache->cacheDirectory()
                << "max" << (cache->maximumCacheSize() / (1024 * 1024)) << "MB";
        return nam;
    }
};

int main(int argc, char *argv[])
{
    // PlanMap.exe.manifest 声明了 dpiAware=true，即由程序自己承担缩放。
    // 必须在构造 QGuiApplication 之前开启，否则高 DPI 屏上界面会异常偏小。
    QGuiApplication::setAttribute(Qt::AA_EnableHighDpiScaling);
    QGuiApplication::setAttribute(Qt::AA_UseHighDpiPixmaps);

    // Controls 2 不需要 QtWidgets，故用 QGuiApplication（M2 步骤一已完成控件迁移）。
    QGuiApplication app(argc, argv);
    app.setFont(QFont("Microsoft YaHei"));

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

    engine.rootContext()->setContextProperty("mavlinkLink", &mavlinkLink);
    engine.rootContext()->setContextProperty("vehicleRegistry", &vehicleRegistry);
    engine.rootContext()->setContextProperty("flightControl", &flightControl);
    engine.rootContext()->setContextProperty("missionControl", &missionControl);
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
