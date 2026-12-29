#include "core/serviceassembly.h"

#include <QDebug>
#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQmlContext>

#include "core/apppaths.h"
#include "core/startupconfig.h"
#include "core/vehiclestate.h"
#include "link/mavlinklink.h"
#include "map/tilecachestack.h"
#include "player/sessionplayer.h"
#include "video/playbackcontroller.h"
#include "video/videocontroller.h"
#include "video/videoimageprovider.h"

AppServices::AppServices(QGuiApplication &app)
    : tileDownloader(TileCacheStack::sharedTileCache(), AppPaths::tileCacheDir(), &app)
    , linkManager(&app)
    , flightRecorder(&app)
    , replayEngine(&app)
    , vehicleRegistry(&app)
    , flightControl(&linkManager, &vehicleRegistry, true, &app)
    , guidedControl(&linkManager, &vehicleRegistry, true, &app)
    , missionControl(&linkManager, &vehicleRegistry, true, &app)
    , parameterControl(&linkManager, &vehicleRegistry, true, &app)
    , compassCal(&linkManager, &vehicleRegistry, true, &app)
{
    qInfo() << "[Mission] root =" << missionFile.missionsRoot() << "(每机一个子目录)";

    setupLinkRouting();
    setupRecorderRouting();
    setupReplayRouting();

    // 连接飞控后自动读取一次全部参数（2026-11-27 用户决策）：操作员不再
    // 进设置页手点"读取全部参数"；失败不循环重试，手动按钮保留兜底
    parameterControl.setAutoReadOnConnect(true);
    qInfo() << "[Control] command gate = always enabled";

    setupGuidedGating();
    setupTelemetryTimers(app);
}

// 链路管理器（恒单机化 2026-11-12）：单 UDP 常驻链路，先建链再装配，
// primaryLink 才有值可注入
void AppServices::setupLinkRouting()
{
    if (!linkManager.ensureUdpLink(StartupConfig::mavlinkUdpPort())) {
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
}

// 飞行数据记录（阶段①）：连上即自动开录、断链停录；收/发双向报文都落盘。
// 记录器只关心"报文流 + 链路状态"，不参与解算——回放阶段再把落盘流原样
// 注入 VehicleState，保证与当时飞行完全一致。
void AppServices::setupRecorderRouting()
{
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
}

// 飞行数据回放（阶段②）：重放报文注入注册表走 VehicleState 解算路径；
// 跳转/首播前清空状态从零重建。回放激活（isOpen）期间已在上方隔离
// 实时入站，且下方 staleTimer 不按真实墙钟判 stale/回收。
void AppServices::setupReplayRouting()
{
    QObject::connect(&replayEngine, &ReplayEngine::messageReplayed,
                     &vehicleRegistry, [this](const mavlink_message_t &msg) {
        vehicleRegistry.handleReplayMessage(msg);
    });
    QObject::connect(&replayEngine, &ReplayEngine::resetRequested,
                     &vehicleRegistry, [this]() {
        vehicleRegistry.reset();
    });
}

// GCS-02：视觉任务期间，机上伴飞端与地面站引导会争抢同一 GUIDED
// setpoint。任务活动时把引导通道整体门禁掉，只保留视觉中止/返航入口。
void AppServices::setupGuidedGating()
{
    QObject::connect(&visionLink, &VisionLink::changed,
                     &guidedControl, [this]() {
        guidedControl.setExternalControlActive(visionLink.taskActive());
    });
}

void AppServices::setupTelemetryTimers(QGuiApplication &app)
{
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
void AppServices::registerOn(QQmlApplicationEngine &engine,
                             VideoController &videoStream,
                             PlaybackController &playback,
                             SessionPlayer &sessionPlayer)
{
    engine.rootContext()->setContextProperty("systemTheme", &systemTheme);
    engine.rootContext()->setContextProperty("framelessHelper",
                                             &framelessHelper);
    // addImageProvider 接管 provider 所有权（heap 构造，勿用栈对象）
    engine.addImageProvider(QStringLiteral("video"),
                            new VideoImageProvider(&videoStream));
    engine.rootContext()->setContextProperty("videoStream", &videoStream);
    engine.rootContext()->setContextProperty("visionLink", &visionLink);
    engine.rootContext()->setContextProperty("rcInput", &rcInput);
    engine.rootContext()->setContextProperty("playback", &playback);
    engine.addImageProvider(QStringLiteral("playback"),
                            playback.createImageProvider());
    engine.rootContext()->setContextProperty("geometryFileHandler",
                                             &fileHandler);
    engine.rootContext()->setContextProperty("missionFile", &missionFile);
    engine.rootContext()->setContextProperty("chartExporter",
                                             &chartExporter);
    engine.rootContext()->setContextProperty("tileDownloader",
                                             &tileDownloader);
    engine.rootContext()->setContextProperty("linkManager", &linkManager);
    engine.rootContext()->setContextProperty("flightRecorder",
                                             &flightRecorder);
    engine.rootContext()->setContextProperty("replayEngine",
                                             &replayEngine);
    // 内嵌复盘播放器：设置页飞行回放用它显示"视频 + 遥测 + 25 帧控制"，
    // 与独立 PlanMapPlayer.exe 共用 SessionPlayer，界面一致。
    engine.addImageProvider(QStringLiteral("session"),
                            sessionPlayer.createImageProvider());
    engine.rootContext()->setContextProperty("sessionPlayer",
                                             &sessionPlayer);
    engine.rootContext()->setContextProperty("vehicleRegistry",
                                             &vehicleRegistry);
    engine.rootContext()->setContextProperty("flightControl",
                                             &flightControl);
    engine.rootContext()->setContextProperty("guidedControl",
                                             &guidedControl);
    engine.rootContext()->setContextProperty("missionControl",
                                             &missionControl);
    engine.rootContext()->setContextProperty("parameterControl",
                                             &parameterControl);
    engine.rootContext()->setContextProperty("compassCal", &compassCal);
    // UX-EM-04：声音提示（去重/档位策略在 main.qml noteAlarmSounds）
    engine.rootContext()->setContextProperty("alertSound", &alertSound);
    engine.rootContext()->setContextProperty("currentVehicle",
                                             vehicleRegistry.currentObject());
    QObject::connect(&vehicleRegistry, &VehicleRegistry::currentChanged,
                     &engine, [&engine, this]() {
        engine.rootContext()->setContextProperty(
            "currentVehicle", vehicleRegistry.currentObject());
    });
}
