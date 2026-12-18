#pragma once

#include <QTimer>

#include "control/compasscalibration.h"
#include "control/flightcontrol.h"
#include "control/guidedcontrol.h"
#include "control/missioncontrol.h"
#include "control/parametercontrol.h"
#include "control/rcinput.h"
#include "control/visionlink.h"
#include "core/alertsound.h"
#include "core/chartexporter.h"
#include "core/flightrecorder.h"
#include "core/framelesshelper.h"
#include "core/replayengine.h"
#include "core/systemtheme.h"
#include "core/vehicleregistry.h"
#include "link/linkmanager.h"
#include "map/tiledownloader.h"
#include "mission/geometryfilehandler.h"
#include "mission/missionfile.h"
#include "player/sessionplayer.h"

class QGuiApplication;
class QQmlApplicationEngine;
class PlaybackController;
class VideoController;

// ---------------- 引擎加载后的服务集合（2026-12-16 自 main.cpp 迁出）----------------
//
// 声明顺序即析构逆序：本对象在 engine 之后构造、之前析构，
// 保证 image provider 不会摸到已析构的 controller/link 对象。
// **成员声明顺序是生命周期契约，禁止重排。**
//
// 构造函数里的接线按主题拆分为五个 setup 方法（链路路由 / 数据记录 /
// 回放注入 / 引导门禁 / 遥测定时器）。跨成员依赖（如回放隔离判断
// replayEngine.isOpen() 出现在链路路由的 lambda 里）刻意留在同一类内，
// 拆分时不许把这些判断挪进别的类——依赖可见性优先于模块细粒度。
class AppServices {
public:
    explicit AppServices(QGuiApplication &app);

    // 把服务对象注册给 QML（必须在 engine.load 之前调用）。
    // videoStream / playback 不是本类成员——它们必须声明在 engine 之前
    //（栈析构逆序保证 engine 及其持有的 VideoImageProvider 先死，
    // 见 main.cpp 的生命周期注释），因此以参数传入。
    void registerOn(QQmlApplicationEngine &engine,
                    VideoController &videoStream,
                    PlaybackController &playback);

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

private:
    // 单 UDP 常驻链路建链 + 聚合报文流接注册表 + 主链路注入
    //（含回放期间隔离实时入站的判断）。
    void setupLinkRouting();

    // 收/发双向报文与链路状态 → 飞行数据记录（阶段①）。
    void setupRecorderRouting();

    // 回放报文注入注册表 + 跳转/首播前复位（阶段②）。
    void setupReplayRouting();

    // GCS-02：视觉任务活动期间整体门禁引导通道。
    void setupGuidedGating();

    // stale 过期回收（回放期间挂起）与周期诊断日志双定时器。
    void setupTelemetryTimers(QGuiApplication &app);

    QTimer staleTimer;
    QTimer diagnosticsTimer;
};
