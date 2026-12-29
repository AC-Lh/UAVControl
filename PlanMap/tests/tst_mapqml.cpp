#include "tst_mapqml.h"

#include <QFile>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QRegularExpression>
#include <QScopedPointer>
#include <QVariant>
#include <QtTest>
#include <QTest>

namespace {

// main.qml 字号契约（critique typeset 收敛）：font.pixelSize 后不允许
// 再出现裸数字——全部走 Theme 语义令牌
const QRegularExpression mainBareFontRx(QStringLiteral("font\\.pixelSize:\\s*\\d"));

// 契约测试读的是打包进 qrc 的 QML 源码文本。三处测试都要读，抽成一个函数。
QString qmlSource(const QString &qrcPath)
{
    QFile qml(qrcPath);
    if (!qml.open(QIODevice::ReadOnly | QIODevice::Text))
        return QString();
    return QString::fromUtf8(qml.readAll());
}

} // namespace

void TestMapQml::vehicleMarkerContractIsPresent()
{
    QFile qml(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(qml.open(QIODevice::ReadOnly | QIODevice::Text),
             "main.qml must be available to the test");

    const QString source = QString::fromUtf8(qml.readAll());
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("id: vehicleMarker")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.vehicle.positionValid")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.vehicle.lat")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.vehicle.lon")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.vehicle.heading")));
}

void TestMapQml::flightControlUiContractIsPresent()
{
    QFile qml(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(qml.open(QIODevice::ReadOnly | QIODevice::Text),
             "main.qml must be available to the test");

    const QString source = QString::fromUtf8(qml.readAll());
    // 2026-12-14：右栏第三行（飞行控制）拆为 components/ControlPanel.qml。
    // 落在该行的契约改读组件源码；组件内以 host 转发 main.qml 根对象，
    // 所以这些断言里的 root. 前缀对应 host.。
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("flightControl")));
    const QString alarmJs = qmlSource(QStringLiteral(":/qml/scripts/AlarmModel.js"));
    QVERIFY2(!alarmJs.isEmpty(), "AlarmModel.js must be embedded");
    QVERIFY(source.contains(QStringLiteral("function requestControl(action, mode)")));
    QVERIFY(source.contains(QStringLiteral("if (!controlActionEnabled(action))")));
    // 全屏安全条的解锁钮也带 arm/disarm 三元（2026-12-14 迁入组件）
    QVERIFY(source.contains(QStringLiteral("\"disarm\" : \"arm\""))
            || qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
                   .contains(QStringLiteral("\"disarm\" : \"arm\"")));
    QVERIFY(control.contains(QStringLiteral("host.requestControl(\"takeoff\")")));
    // 全屏安全条解锁钮（2026-12-14 迁入 FullscreenSafetyBar.qml）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
            .contains(QStringLiteral("host.requestControl(\"rtl\")")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
            .contains(QStringLiteral("host.requestControl(\"land\")")));
    // 模式下拉显示中文（modeCn），下发经 index 反查 availableModes 英文原值
    // （协议语义与显示层解耦——currentText 已是中文，不能直接下发）
    QVERIFY(control.contains(
        QStringLiteral("flightControl.availableModes[currentIndex])")));
    // 控制命令统一经 requestControl → executeConfirmedControl 收口。
    // 2026-11-30 确认层收敛：逐条确认弹窗已删（与会话勾选重复），
    // requestControl 直接执行；下面用"零命中"防弹窗复活。
    QVERIFY(source.contains(QStringLiteral("root.executeConfirmedControl()")));
    QVERIFY(source.contains(QStringLiteral("function executeConfirmedControl()")));
    QVERIFY(source.contains(QStringLiteral("case \"arm\": flightControl.arm(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"disarm\": flightControl.disarm(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"takeoff\": flightControl.takeoff(controlTakeoffAltitude); break")));
    QVERIFY(source.contains(QStringLiteral("case \"rtl\": flightControl.rtl(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"land\": flightControl.land(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"mode\": flightControl.setMode(pendingControlMode); break")));
    QVERIFY(source.contains(QStringLiteral("!controlActionEnabled(pendingControlAction)")));
    QVERIFY(control.contains(QStringLiteral("flightControl.availableModes")));
    QVERIFY2(!source.contains(QStringLiteral("controlConfirmDialog")),
             "per-command confirm dialog must stay deleted (session checkbox is the "
             "only confirmation layer, 2026-11-30)");
    QVERIFY(source.contains(QStringLiteral("flightControl.statusText")));
    QVERIFY(source.contains(QStringLiteral("function controlActionEnabled(action)")));
    QVERIFY(source.contains(QStringLiteral("function controlActionDisabledReason(action)")));
    QVERIFY(control.contains(QStringLiteral("enabled: host.controlActionEnabled(")));
    QVERIFY(control.contains(QStringLiteral("host.controlActionEnabled(\"takeoff\")")));
    QVERIFY(control.contains(QStringLiteral("host.controlActionEnabled(\"rtl\")")));
    QVERIFY(control.contains(QStringLiteral("host.controlActionEnabled(\"land\")")));
    // 2026-12-03 门禁合并为 controlActionPolicy：条件以 if 分支呈现
    QVERIFY(source.contains(QStringLiteral("function controlActionPolicy(action)")));
    QVERIFY(source.contains(QStringLiteral("if (!v.landedStateValid)")));
    QVERIFY(source.contains(QStringLiteral("if (v.landedState !== 1)")));
    QVERIFY(source.contains(QStringLiteral("v.flightMode !== \"GUIDED\"")));
    QVERIFY(source.contains(QStringLiteral("!v.gpsValid || !v.positionValid")));
    QVERIFY(source.contains(QStringLiteral("返航前需要有效 Home 点")));
    QVERIFY(source.contains(QStringLiteral("controlActionDisabledReason(actions[i][0])")));
    QVERIFY(control.contains(QStringLiteral("host.controlGateSummary() !== \"\"")));
    // 门禁态去重（2026-10-23 用户截图反馈两行红字重复）：
    // controlGateSummary 不再兜底返回 blockReason——同义门禁/链路文案由
    // statusText 独自承载，本行只留确认提示与逐操作前置条件
    QVERIFY(source.contains(QStringLiteral("两行红字重复")));
    QVERIFY(control.contains(QStringLiteral("text: flightControl.busy ? \"处理中\" : \"清除状态\"")));
    QVERIFY(control.contains(QStringLiteral("enabled: !flightControl.busy && flightControl.statusCode !== 0")));
    QVERIFY(control.contains(QStringLiteral("enabled: !flightControl.busy")));
    QVERIFY(control.contains(QStringLiteral("flightControl.clearStatus()")));
    QVERIFY(alarmJs.contains(QStringLiteral("if (hasHeartbeat && !hasGps)")));
    QVERIFY(alarmJs.contains(QStringLiteral("if (hasHeartbeat && !hasPosition)")));
    QVERIFY(alarmJs.contains(QStringLiteral("stSeverity <= 4")));

    // ---- 控制页布局分组（2026-11-13 行业标准审计，QGC/Mission Planner 惯例）----
    // 起飞前组（解锁/起飞）与应急机动组（返航/降落）分行，避免安全关键
    // 操作与应急动作同权平铺；起飞高度紧邻起飞动作（参数与动作同组）；
    // Armed 状态常驻标题行（状态不能只靠按钮文案推断）。
    QVERIFY(control.contains(QStringLiteral("text: \"应急机动\"")));
    QVERIFY(control.contains(QStringLiteral("\"● 已解锁\" : \"● 已上锁\"")));
    QVERIFY(control.contains(QStringLiteral("text: \"飞行模式\"")));
    const int takeoffBtnPos = control.indexOf(QStringLiteral("text: \"起飞\""));
    const int takeoffAltPos = control.indexOf(QStringLiteral("text: \"起飞高度\""));
    QVERIFY2(takeoffBtnPos > 0 && takeoffAltPos > takeoffBtnPos,
             "takeoff altitude must sit next to the takeoff action");
}

void TestMapQml::confirmedModeIsDistinctFromRequestedMode()
{
    QFile qml(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(qml.open(QIODevice::ReadOnly | QIODevice::Text),
             "main.qml must be available to the test");

    const QString source = QString::fromUtf8(qml.readAll());
    // 当前模式/目标模式读数随右栏第三行迁入 components/ControlPanel.qml
    //（2026-12-14 拆分），模式映射函数 modeCn 仍在主文件（经 host 调用）。
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");
    QVERIFY(control.contains(QStringLiteral("当前模式：")));
    // 模式显示中文化（2026-10-16）：显示层经 modeCn 映射，下发/门控仍用英文标识
    QVERIFY(control.contains(QStringLiteral(
        "host.modeCn(host.vehicle.flightMode) : \"—\"")));
    QVERIFY(source.contains(QStringLiteral("function modeCn(mode)")));
    QVERIFY(control.contains(QStringLiteral("text: \"目标模式\"")));
}

// Phase 1 的核心契约：右栏呈现的数据必须全部来自 VehicleState 的 C++ 属性，
// 缺失值呈现为 "—"，不伪装成 0。
void TestMapQml::telemetryDataBindingsContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    // 遥测四格田字已拆为独立组件（2026-12-14），仪表契约随组件迁移
    const QString quad = qmlSource(
        QStringLiteral(":/qml/components/TelemetryQuad.qml"));
    QVERIFY2(!quad.isEmpty(), "TelemetryQuad.qml must be available to the test");

    // 导航目标（MISSION_CURRENT / NAV_CONTROLLER_OUTPUT）：2026-10-20 设计图
    // 详情五卡直绑改造后，目标量由 missionEtaText 经局部 v 别名消费（ETA 行
    // 在导航坐标卡）；航点方位/当前航点行已按稿从详情退役。
    // 当前航点/总航点数呈现随航线页迁入 WaypointPage（S-43，经 app 注入）
    const QString waypointSrc = qmlSource(
        QStringLiteral(":/qml/components/WaypointPage.qml"));
    QVERIFY2(!waypointSrc.isEmpty(), "WaypointPage.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("v.navigationTargetValid || !v.navigationValid")));
    QVERIFY(waypointSrc.contains(QStringLiteral("app.vehicle.currentWaypoint")));
    QVERIFY(waypointSrc.contains(QStringLiteral("app.vehicle.missionTotal")));

    // Home 导航（HOME_POSITION 推导）：消费点随四格田字迁入 TelemetryQuad
    //（2026-12-14 拆分），主文件或组件命中均可。
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeNavigationValid"))
            || quad.contains(QStringLiteral("host.vehicle.homeNavigationValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeDistance"))
            || quad.contains(QStringLiteral("host.vehicle.homeDistance")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeBearing"))
            || quad.contains(QStringLiteral("host.vehicle.homeBearing")));

    // 无线电链路（RADIO_STATUS，2026-10-20 设计图通讯射频卡）：接收错误行
    // 直绑 radioRxErrors（累计计数），rssi 经 rssiPercent 归一（0~254），
    // 未报 "—" 不冒充
    QVERIFY(source.contains(QStringLiteral("v.radioStatusValid || v.radioRssi < 0")));
    // 通讯射频卡/链路页随 B2 迁入 views/（2026-12-16）：接线锚点跟着走
    const QString rxLinkPageSrc = qmlSource(QStringLiteral(":/qml/views/LinkPage.qml"));
    QVERIFY2(!rxLinkPageSrc.isEmpty(), "LinkPage.qml must be available to the test");
    QVERIFY(rxLinkPageSrc.contains(QStringLiteral("vehicle.radioRxErrors")));

    // 传感器健康与 EKF（SYS_STATUS / EKF_STATUS_REPORT）
    const QString healthDetailSrc = qmlSource(QStringLiteral(":/qml/views/DetailPage.qml"));
    QVERIFY2(!healthDetailSrc.isEmpty(), "DetailPage.qml must be available to the test");
    QVERIFY(healthDetailSrc.contains(QStringLiteral("vehicle.sysStatusValid")));
    QVERIFY(healthDetailSrc.contains(QStringLiteral("model: vehicle ? vehicle.sensorHealth : []")));
    // EKF 消费点随飞控核心卡迁设置页「飞控信息」（2026-11-13）：
    // 主界面不再直接读 ekfStatusValid，由设置页经 currentVehicle 注入读取
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"))
            .contains(QStringLiteral("currentVehicle.ekfStatusValid")));

    // 飞行时间（FLIGHT_INFORMATION / 地面站解锁计时）：随飞控核心卡
    // 迁设置页「飞控信息」（2026-11-13），主界面不再展示该读数
    const QString settingsFcSrc = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settingsFcSrc.isEmpty(), "SettingsPage.qml must be available");
    QVERIFY(settingsFcSrc.contains(QStringLiteral("currentVehicle.flightTimeValid")));
    QVERIFY(settingsFcSrc.contains(QStringLiteral("currentVehicle.flightTimeSeconds")));

    // 电池（2026-11-18 田字格改版：电池余量与 Home 距离各占一格，
    // 原 batteryBlock 聚合块退役）；HDOP 缺失值（哨兵）显示 "—"（顶栏
    // GPS 徽章——S-43 拆分后徽章实例在 TopBar.qml）
    const QString topBarSrc = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");
    QVERIFY(quad.contains(QStringLiteral("text: \"电池余量\"")));
    QVERIFY(topBarSrc.contains(QStringLiteral("root.vehicle.hdopValid")));

    // GPS 状态徽章：定位质量提升到全局状态栏，fix/星数/HDOP 由徽章直绑
    // VehicleState 唯一承载，关键遥测不再重复一行。徽章同样必须有显式
    // valid 状态 —— fixType=0 是"无定位"，不是"没有数据"。
    const QString badge = qmlSource(QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    QVERIFY2(!badge.isEmpty(), "GpsStatusBadge.qml must be available to the test");
    QVERIFY(badge.contains(QStringLiteral("property bool valid")));
    QVERIFY(topBarSrc.contains(QStringLiteral("GpsStatusBadge {")));
    QVERIFY(topBarSrc.contains(QStringLiteral("root.vehicle.gpsFixType")));
    QVERIFY(topBarSrc.contains(QStringLiteral("root.vehicle.satellitesVisible")));
}

// 姿态仪与罗盘必须有显式 valid 状态：无效时覆盖"等待姿态"遮罩 / 遮蔽指针，
// 不把 0° 中性姿态表现成实时读数。
void TestMapQml::instrumentValidityContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 姿态仪组件已退役（2026-11-06 清理未实例化仪表）：主界面姿态由
    // DronePFD 承载；组件文件不再随包分发，空源即"已删除"守护（防复活）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/AttitudeIndicator.qml")).isEmpty());

    const QString compass = qmlSource(QStringLiteral(":/qml/components/CompassGauge.qml"));
    QVERIFY2(!compass.isEmpty(), "CompassGauge.qml must be available to the test");
    QVERIFY(compass.contains(QStringLiteral("property bool valid")));
    QVERIFY(compass.contains(QStringLiteral("无航向数据")));

    // 横向航向带已退役（2026-10-21 用户定稿）：航向读数回归自绘罗盘
    //（CompassGauge，Canvas 双层暗玻璃族），入"导航/能量决策行"领队位。

    // main.qml 把 VehicleState 的有效性接进仪表（vehicle 为 null 时必须为 false，
    // 不能把 null 短路值赋给 bool 属性）。2026-10-22 移植 DronePFD 后由
    // 组件属性接收三元绑定。2026-12-14：两个 PFD 实例都已在组件内
    //（主档 RightTopArea / 迷你档 VideoStage），断言改读组件源码（host. 形式）。
    const QString pfdBindSrc =
        qmlSource(QStringLiteral(":/qml/components/RightTopArea.qml"))
        + qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"));
    QVERIFY(pfdBindSrc.contains(QStringLiteral(
        "attitudeValid: host.vehicle ? host.vehicle.attitudeValid : false")));
    QVERIFY(pfdBindSrc.contains(QStringLiteral(
        "navigationValid: host.vehicle ? host.vehicle.navigationValid : false")));
    // THR 假读数修复（2026-10-29）：油门独立 valid 位——navigationValid
    // 会被 GLOBAL_POSITION_INT 单独点亮，飞控不发 VFR_HUD 时 THR 不得
    // 伪装 0%（真实状态优先）
    QVERIFY(pfdBindSrc.contains(QStringLiteral(
        "throttleValid: host.vehicle ? host.vehicle.throttleValid : false")));

    // 竖条仪表（2026-10-20 设计图：油门 THR / 空速 ASPD / 升降 V/S 三支）。
    // 同一 valid 契约 + "无数据"遮罩 + 读屏语义；RSSI 判读退役出仪表行、
    // 移入详情页链路卡（0~254 归一百分比仍由 rssiPercent 单一算法承载）。
    // 2026-10-22 用户要求移植参考件 DronePFD：原六格仪表行（THR/ASPD/GND/
    // ADI/V-S/ALT）整体退场，收进单一 DronePFD 组件（内建刻度带/滑尺/
    // 姿态仪）；竖条/带类/姿态仪组件保留在库中（组件级契约仍锚定文件），
    // 主界面不再实例化——计数归零守护防复活。
    // 竖条/带类/姿态仪组件已于 2026-11-06 删除（长期未实例化的库内死代码，
    // 约 886 行）：实例计数归零 + 组件文件不再分发，双重防复活。
    QVERIFY(source.count(QStringLiteral("VerticalBarGauge {")) == 0);
    QVERIFY(source.count(QStringLiteral("SpeedTape {")) == 0);
    QVERIFY(source.count(QStringLiteral("AltitudeTape {")) == 0);
    QVERIFY(source.count(QStringLiteral("AttitudeIndicator {")) == 0);
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/VerticalBarGauge.qml")).isEmpty());
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/SpeedTape.qml")).isEmpty());
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/AltitudeTape.qml")).isEmpty());
    // 移植件：结构照参考件（THR/空速/姿态/高度/V-S 五区），视觉合规改造
    //（纯色天地、无 Canvas/无 Shapes、字体走 Theme 令牌）。渐变/发光禁令
    // 已于 2026-10-22 解除（用户决策，AGENTS.md 同步）：!DropShadow/!Gradient
    // 断言随之退役，底线改为颜色收敛 Theme 令牌 + 三主题可读
    const QString pfd = qmlSource(QStringLiteral(":/qml/components/DronePFD.qml"));
    QVERIFY2(!pfd.isEmpty(), "DronePFD.qml must be available to the test");
    QVERIFY(pfd.contains(QStringLiteral("property bool attitudeValid")));
    QVERIFY(pfd.contains(QStringLiteral("property bool throttleValid")));
    QVERIFY(pfd.contains(QStringLiteral("等待姿态")));
    QVERIFY(pfd.contains(QStringLiteral("无数据")));
    QVERIFY(pfd.contains(QStringLiteral("Accessible.name")));
    QVERIFY(pfd.contains(QStringLiteral("Theme.hudSky")));
    QVERIFY(pfd.contains(QStringLiteral("Theme.hudGround")));
    QVERIFY(pfd.contains(QStringLiteral("Theme.hudHorizonGreen")));
    QVERIFY(pfd.contains(QStringLiteral("THR")));
    QVERIFY(pfd.contains(QStringLiteral("ASPD")));
    QVERIFY(pfd.contains(QStringLiteral("V/S")));
    QVERIFY(!pfd.contains(QStringLiteral("Canvas {")));
    QVERIFY(!pfd.contains(QStringLiteral("Consolas")));
    // 两个实例（2026-11-18）：主 PFD 在右栏第一行（非互换态驻泊），
    // 迷你档在视频 HUD 叠层右中（互换/全屏态补姿态判读——主档在
    // 互换态隐藏，之前全无姿态仪）
    // 2026-12-14：主档随右栏第一行迁入 components/RightTopArea.qml、
    // 迷你档随视频舞台迁入 components/VideoStage.qml，
    // 计数改为「main + 两个组件」求和，总量仍为 2。
    QVERIFY(source.count(QStringLiteral("DronePFD {"))
            + qmlSource(QStringLiteral(":/qml/components/RightTopArea.qml"))
                  .count(QStringLiteral("DronePFD {"))
            + qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"))
                  .count(QStringLiteral("DronePFD {")) == 2);
    QVERIFY(source.contains(QStringLiteral("* 100 / 254")));

    // 能量/任务决策行（2026-10-21 现代仪表行，用户视觉基准定稿）：
    // 形态按数据性质分配——竖条=线性量（电池/链路），环=百分比/进度
    //（剩余飞行/返航余量/任务进度）。环用 ShaderEffect 弧零 Canvas，
    // 两组件同守 valid 遮罩 + Accessible 契约。
    // 2026-11-06 仪表语义形态派（用户要求"不要过于同质化"）：视频区原
    // 4 个同款 3/4 圆环按语义拆成专属形态——地速 SpeedArc（半圆表）、
    // Home 距离 DistanceBar（横向里程尺）。电池余量 2026-11-10 用户要求
    // 改用详情卡同款 DroneBattery 条状电池（原 SegmentedRing 环灯退役，
    // 组件本体仍供链路页消费）。
    // AltitudeStrip（相对高度竖向标尺）2026-11-18 用户决策退役：DronePFD
    // 内高度带已覆盖同一数据，双处同显冗余（组件/qmldir/qrc 三处删除）。
    // RingGauge 退居动力页电机转速专用（实例在 MotorPanel 组件内），
    // main.qml 的 RingGauge 实例计数归零；arcSpan/arcStart 的 4 处同参
    // 调用随之消失。
    QVERIFY(source.count(QStringLiteral("RingGauge {")) == 0);
    // AltitudeStrip 防复活（2026-11-18 退役）：main.qml 零实例 + qmldir/qrc
    // 零登记（读不到源码文本即已删净）
    QVERIFY(source.count(QStringLiteral("AltitudeStrip {")) == 0);
    // 仪表实例随四格田字迁入 TelemetryQuad（2026-12-14 拆分）：主文件零实例
    const QString quadSrc = qmlSource(
        QStringLiteral(":/qml/components/TelemetryQuad.qml"));
    QVERIFY2(!quadSrc.isEmpty(), "TelemetryQuad.qml must be available");
    QVERIFY(source.count(QStringLiteral("SpeedArc {")) == 0);
    QVERIFY(quadSrc.count(QStringLiteral("SpeedArc {")) == 1);
    QVERIFY(source.count(QStringLiteral("SegmentedRing {")) == 0);
    QVERIFY(source.count(QStringLiteral("DroneBattery {")) == 0);
    QVERIFY(quadSrc.count(QStringLiteral("DroneBattery {")) == 1);
    QVERIFY(source.count(QStringLiteral("DistanceBar {")) == 0);
    QVERIFY(quadSrc.count(QStringLiteral("DistanceBar {")) == 1);
    QVERIFY(source.count(QStringLiteral("arcSpan: 0.75")) == 0);
    QVERIFY(source.count(QStringLiteral("arcStart: 0.625")) == 0);
    // 登记齐备（qmldir + qml.qrc；缺一即探针/冒烟加载失败，文本测不到）
    const QString qmlDir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY(!qmlDir.contains(QStringLiteral("AltitudeStrip")));
    QVERIFY(qmlDir.contains(QStringLiteral("SpeedArc 1.0 SpeedArc.qml")));
    QVERIFY(qmlDir.contains(QStringLiteral("SegmentedRing 1.0 SegmentedRing.qml")));
    QVERIFY(qmlDir.contains(QStringLiteral("DistanceBar 1.0 DistanceBar.qml")));
    // AltitudeStrip.qml 已物理删除（防复活：qrc 里读不到它）
    const QString altStrip = qmlSource(QStringLiteral(":/qml/components/AltitudeStrip.qml"));
    QVERIFY2(altStrip.isEmpty(), "AltitudeStrip.qml must stay deleted (retired 2026-11-18)");
    const QString speedArc = qmlSource(QStringLiteral(":/qml/components/SpeedArc.qml"));
    QVERIFY2(!speedArc.isEmpty(), "SpeedArc.qml must be available to the test");
    QVERIFY(speedArc.contains(QStringLiteral("property bool valid")));
    QVERIFY(speedArc.contains(QStringLiteral("Accessible.name")));
    QVERIFY(speedArc.contains(QStringLiteral("等待数据")));
    // 复用既有 ring.frag（零新着色器）；半圆 = uStart 0.75 + span 0.5
    QVERIFY(speedArc.contains(QStringLiteral("qrc:/qml/shaders/ring.frag")));
    QVERIFY(speedArc.contains(QStringLiteral("property real span: 0.5")));
    QVERIFY(speedArc.contains(QStringLiteral("property real uStart: 0.75")));
    QVERIFY(!speedArc.contains(QStringLiteral("NumberAnimation")));
    QVERIFY(!speedArc.contains(QStringLiteral("Consolas")));
    const QString segRing = qmlSource(QStringLiteral(":/qml/components/SegmentedRing.qml"));
    QVERIFY2(!segRing.isEmpty(), "SegmentedRing.qml must be available to the test");
    QVERIFY(segRing.contains(QStringLiteral("property bool valid")));
    QVERIFY(segRing.contains(QStringLiteral("Accessible.name")));
    QVERIFY(segRing.contains(QStringLiteral("等待数据")));
    // 分段灯复用 ring.frag（段宽/gap 由 segments 推导）
    QVERIFY(segRing.contains(QStringLiteral("qrc:/qml/shaders/ring.frag")));
    QVERIFY(segRing.contains(QStringLiteral("property int segments: 10")));
    QVERIFY(!segRing.contains(QStringLiteral("NumberAnimation")));
    QVERIFY(!segRing.contains(QStringLiteral("Consolas")));
    const QString distBar = qmlSource(QStringLiteral(":/qml/components/DistanceBar.qml"));
    QVERIFY2(!distBar.isEmpty(), "DistanceBar.qml must be available to the test");
    QVERIFY(distBar.contains(QStringLiteral("property bool valid")));
    QVERIFY(distBar.contains(QStringLiteral("Accessible.name")));
    QVERIFY(distBar.contains(QStringLiteral("等待数据")));
    QVERIFY(distBar.contains(QStringLiteral("Theme.fontFamilyMono")));
    QVERIFY(!distBar.contains(QStringLiteral("NumberAnimation")));
    QVERIFY(!distBar.contains(QStringLiteral("Consolas")));
    // RingGauge 组件本体仍在库中（动力页电机转速唯一消费方）
    const QString ring = qmlSource(QStringLiteral(":/qml/components/RingGauge.qml"));
    QVERIFY2(!ring.isEmpty(), "RingGauge.qml must be available to the test");
    QVERIFY(ring.contains(QStringLiteral("ShaderEffect")));
    QVERIFY(ring.contains(QStringLiteral("qrc:/qml/shaders/ring.frag")));
    QVERIFY(ring.contains(QStringLiteral("Accessible.name")));
    QVERIFY(ring.contains(QStringLiteral("等待数据")));
    // 3/4 圆环形态保留在组件内（动力页电机转速唯一消费方，实例在
    // MotorPanel 内）：arcSpan/arcStart API 与 shader uniform 不变
    QVERIFY(ring.contains(QStringLiteral("property real arcSpan")));
    QVERIFY(ring.contains(QStringLiteral("property real arcStart")));
    // 表盘换版（2026-10-22）新增：刻度量程 API + 仪表刻度字号令牌；
    // 数值平滑动画与 "Consolas" 字面量禁入（遥测数值不动 / 字体单一真相）
    QVERIFY(ring.contains(QStringLiteral("property real tickInterval")));
    QVERIFY(ring.contains(QStringLiteral("Theme.fontGaugeTick")));
    // 0 进度空轨道可见性（2026-10-22 用户反馈：空环与窗口底同色不可辨）：
    // 轨道必须走仪表外圈令牌 gaugeRing，不得退回 borderStrong 透明档
    QVERIFY(ring.contains(QStringLiteral("Theme.gaugeRing")));
    // 指针形态（2026-10-23 二轮定稿）：维持 3px 细针原样——粗圆头短棒
    // 用户看实机后否决；重叠由读数下移进 3/4 环缺口解决（见各调用点
    // arcSpan 断言），与针形无关
    QVERIFY(ring.contains(QStringLiteral("width: 3")));
    QVERIFY(!ring.contains(QStringLiteral("NumberAnimation")));
    QVERIFY(!ring.contains(QStringLiteral("Consolas")));
    const QString ringFrag = qmlSource(QStringLiteral(":/qml/shaders/ring.frag"));
    QVERIFY2(!ringFrag.isEmpty(), "shaders/ring.frag must be available to the test");
    QVERIFY(ringFrag.contains(QStringLiteral("uniform float span")));
    QVERIFY(ringFrag.contains(QStringLiteral("uniform float uStart")));
    QVERIFY(ringFrag.contains(QStringLiteral("uniform vec2  uCenter")));
    // ZoneBarGauge 已退役删除（2026-11-06）：实例计数归零 + 文件空源
    QVERIFY(source.count(QStringLiteral("ZoneBarGauge {")) == 0);
    const QString zbar = qmlSource(QStringLiteral(":/qml/components/ZoneBarGauge.qml"));
    QVERIFY2(zbar.isEmpty(), "ZoneBarGauge.qml must stay retired (file removed)");
}


// 详情区布局契约：详情三卡直览不滚动（2026-11-18 用户要求信息界面禁止
// 滑动——页面级 Flickable 全部退役，第三行 controlFlick 仅作极端窄窗兜底）；
// 飞控控制固定第三行常驻；关键值容器保留 1 列回流断点；告警覆盖姿态失效、
// 链路与电池低于 20%。
void TestMapQml::detailPaneLayoutContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    // 遥测四格田字已拆为独立组件（2026-12-14）
    const QString quad = qmlSource(
        QStringLiteral(":/qml/components/TelemetryQuad.qml"));
    QVERIFY2(!quad.isEmpty(), "TelemetryQuad.qml must be available to the test");
    // 顶栏相关呈现（健康摘要注入 / 告警胶囊与弹层）已随 S-43 迁入 TopBar
    const QString topBarSrc = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");

    // 详情三卡直挂 StackLayout 直览（2026-11-18 去滚动改版）：页面级
    // 滚动容器退役，网格吃满视口、行 stretchRows 均布撑高；第三行
    // controlFlick 保留兜底滚动条（极端窄窗），非详情面板。
    // 详情页随 B2 迁入 views/DetailPage.qml（2026-12-16）：结构锚点跟着走
    const QString detailPageSrc = qmlSource(QStringLiteral(":/qml/views/DetailPage.qml"));
    QVERIFY2(!detailPageSrc.isEmpty(), "DetailPage.qml must be available to the test");
    QVERIFY(detailPageSrc.contains(QStringLiteral("id: detailCol")));
    QVERIFY(source.contains(QStringLiteral("Layout.fillHeight: true")));
    QVERIFY2(!source.contains(QStringLiteral("id: detailFlick")),
             "detail page flickable must stay retired (no-scroll since 2026-11-18)");
    QVERIFY2(!source.contains(QStringLiteral("id: sideCardScroll")),
             "side gauge grid scroll must stay retired (no-scroll since 2026-11-18)");

    // 详情 3 列（2026-11-13 用户要求：飞控核心卡迁入设置页「飞控信息」，
    // 详情由四卡减为三卡）：三卡并排一眼全览。列数判据按"每卡最小可用宽
    // 168"反算（2026-11-18 二次修复）：旧的 >860 阈值是田字格 368 宽加入
    // 之前的账，右栏减田字格后内容卡最多 720，三列分支曾是死代码，
    // 1920 窗口恒走 1 列把三卡压成 1-2 行可见。
    // 三卡=导航坐标/传感器健康/通讯射频；机队节已删。
    // 高卡契约（"该框的就要框"）：三卡均 dividers 行分隔线 + stretchRows
    // 均布撑高 + Layout.fillHeight。
    QVERIFY(detailPageSrc.contains(
        QStringLiteral("columns: detailCol.width >= 492 ? 3 : detailCol.width >= 336 ? 2 : 1")));
    QVERIFY(detailPageSrc.contains(QStringLiteral("title: \"导航坐标\"")));
    QVERIFY2(!source.contains(QStringLiteral("title: \"动力电池\"")),
             "battery card must stay merged into the video-side battery block (2026-11-10)");
    // 飞控核心卡已迁设置页「飞控信息」（2026-11-13）：主界面防复活
    QVERIFY2(!source.contains(QStringLiteral("title: \"飞控核心\"")),
             "fc-core card must stay moved into settings (2026-11-13)");
    QVERIFY(detailPageSrc.contains(QStringLiteral("title: \"传感器健康\"")));
    QVERIFY(detailPageSrc.contains(QStringLiteral("title: \"通讯射频\"")));
    QVERIFY2(!source.contains(QStringLiteral("title: \"机队\"")),
             "fleet section must stay retired (2026-10-20 design)");
    QVERIFY(detailPageSrc.count(QStringLiteral("stretchRows: true")) == 3);
    // dividers 共 3 处 = 详情三卡（仪表行 ATT/WIND 文本卡已退役，
    // 2026-10-21 纯图形行）
    QVERIFY(detailPageSrc.count(QStringLiteral("dividers: true")) == 3);
    // 大屏行距封顶（2026-11-05 impeccable layout）：stretchRows 的
    // Layout.fillHeight 无上限时，高度富余会把 7 行摊到 50-70px（密度与
    // 数据内容失配、扫读变慢）。DetailSection 引入 maxRowHeight，详情三卡
    // 统一封顶 40（1080P 实际行高约 24，不触发；只在大窗口兜底）。
    QVERIFY(detailPageSrc.count(QStringLiteral("maxRowHeight: 40")) == 3);
    const QString detailSec = qmlSource(
        QStringLiteral(":/qml/components/DetailSection.qml"));
    QVERIFY2(!detailSec.isEmpty(), "DetailSection.qml must be available to the test");
    QVERIFY(detailSec.contains(QStringLiteral("property int maxRowHeight: 9999")));
    QVERIFY(detailSec.contains(
        QStringLiteral("item.Layout.maximumHeight = section.stretchRows")));
    // 去滚动改版（2026-11-18）：详情网格直挂吃满视口，不再有
    // Math.max(视口, 内容) 的滚动高度表达式
    QVERIFY2(!source.contains(QStringLiteral("Math.max(detailFlick.height, implicitHeight)")),
             "detail grid must fill viewport directly (no-scroll since 2026-11-18)");
    QVERIFY2(!source.contains(QStringLiteral("title: \"微气象流场\"")),
             "WIND placeholder card must stay retired (2026-10-21)");

    // 控制页签已退役（2026-11-17 三行改版）：飞控命令固定第三行常驻显示，
    // 不再藏页签——防复活断言守护（门禁/确认链路断言在本函数其余处不受影响）
    QVERIFY2(!source.contains(QStringLiteral("label: \"控制\"")),
             "control tab must stay retired (fixed bottom row since 2026-11-17)");

    // 第二行生存高契约（2026-11-18 溢出修复）：第三行内容暴涨（连接后
    // statustext/着陆卡）不得挤掉动力/链路页的直览空间——第三行上限
    // 联动预留 midRowMinH（动力页 254 / 链路页 264 需求 + 内容卡边距），
    // 装不下的部分由 controlFlick 滚动兜底。锚定三件套防回归：
    // ① midRowMinH 常量声明 ② 第三行公式含该上限项 ③ 公式引用 row1H
    //（第一行也参与预算，改行高公式必须重核这笔账）。
    // 2026-12-07 右侧面板布局优化后该常量由 288 调为 200（fbb229e）；
    // 断言跟随当前实现，防止再漂移。
    QVERIFY(source.contains(QStringLiteral("readonly property real midRowMinH: 200")));
    // 行高公式随右栏第三行迁入 components/ControlPanel.qml（2026-12-14），
    // 两个高度源改为注入属性（colAvailH / row1H），算式结论不变。
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");
    QVERIFY(control.contains(QStringLiteral("colAvailH - row1H")));
    QVERIFY(control.contains(QStringLiteral("- midRowMinH))")));

    // PFD 对称重排（2026-10-16 用户方案定稿）：宽栏（≥600）五格一行
    // [THR][ASPD] (方形姿态仪) [V/S][ALT带] —— 中轴在姿态仪，
    // 左右镜像；罗盘圆盘退役（方位空间表达由地图 Home H + 机标朝向箭头
    // 承载），关键遥测行退役，速览数据上移视频两侧数据列（直接属性绑定）。
    // 窄栏（<600）竖条/高度带隐藏，中轴（姿态+航向带）保留——航向带是
    // 窄栏下唯一常驻航向读数
    // 2026-10-21 纯图形行（用户定稿）：ATT/WIND 文本卡退役（WIND 六行
    // 全 "—" 占位零信息、姿态数字与姿态仪同屏冗余）——宽栏六格
    // [THR][ASPD][GND带] (姿态仪) [V/S][ALT带]，左速度带右高度带 =
    // 真 PFD "速度带-ADI-高度带"构成；窄栏（<600）仅中轴姿态仪保留
    // 2026-10-22 移植 DronePFD：六格 GridLayout 解散，PFD 收进单一组件
    //（组件内部按右栏高度等比排布），断言改为锚定组件实例与其尺寸公式
    // 2026-12-14：右栏第一行（视频|PFD）拆为 components/RightTopArea.qml，
    // PFD 实例与挂载判据随组件走（main.qml 只留实例化与注入）。
    const QString rtop = qmlSource(
        QStringLiteral(":/qml/components/RightTopArea.qml"));
    QVERIFY2(!rtop.isEmpty(), "RightTopArea.qml must be available to the test");
    QVERIFY(rtop.contains(QStringLiteral("DronePFD {")));
    QVERIFY(source.contains(QStringLiteral("Math.round(root.gaugeSize * 1.25)")));
    // PFD 挂载判据（2026-11-17 三行改版）：第一行右侧，互换态与窄栏
    //（<600，同旧仪表列断点）隐藏
    QVERIFY(rtop.contains(QStringLiteral("readonly property bool pfdDocked:")));
    QVERIFY(rtop.contains(
        QStringLiteral("!(host && host.contentSwapped) && controlPanelWidth >= 600")));
    QVERIFY2(!source.contains(QStringLiteral("controlPanel.width >= 780")),
             "ATT/WIND cards must stay retired (2026-10-21 pure-graphic row)");
    // 页签列竖排贴左缘顶部（2026-11-17 三行改版，图三稿："这些格子
    // 竖着排列"）——竖列药丸全带文字（showLabel: true ×5），等宽铺满列
    QVERIFY(source.contains(
        QStringLiteral("Layout.alignment: Qt.AlignLeft | Qt.AlignTop")));
    QVERIFY(source.count(QStringLiteral("showLabel: true")) == 5);
    // 航向带退役（2026-10-21）：航向读数回归自绘罗盘——2026-11-17 三行
    // 改版后罗盘迁入第二行右列遥测四格；2026-12-14 四格拆为 TelemetryQuad
    QVERIFY(quad.contains(QStringLiteral("CompassGauge {")));
    QVERIFY(!source.contains(QStringLiteral("HeadingTape {")));
    // 地速带组件已退役删除（2026-11-06）：GND 读法由 DronePFD 内建空速带
    // 承载；组件文件不再分发（空源守护防复活）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/SpeedTape.qml")).isEmpty());
    // 行高钳制遗留断言：preferredHeight 计 0 处（PFD 行返航/任务竖条
    // 2026-10-22 用户要求删除，DronePFD 高度走 1.25 倍公式；原六格 5 处
    // 已随移植退场）；文本卡已退役，maximumHeight/compactRows 归零（count 防回归）
    QVERIFY(source.count(QStringLiteral("Layout.preferredHeight: root.gaugeSize")) == 0);
    QVERIFY(source.count(QStringLiteral("Layout.maximumHeight: root.gaugeSize")) == 0);
    QVERIFY(source.count(QStringLiteral("compactRows: true")) == 0);
    // 顶部 2+2 TelemetryCard 卡列已退役（2026-10-21 用户定稿：环表仪表簇
    // 取代，rightCardRow/videoDataLeft/videoDataRight，a86282c）。归零守护
    // 防复活（组件文件 TelemetryCard.qml 保留备用）
    QVERIFY(source.count(QStringLiteral("width: 168")) == 0);

    // 窗口目标 1920×1080（2026-10-15 用户指定），小屏按可用桌面收缩不超屏；
    // uiScale 按屏幕逻辑宽度自动分档；gaugeSize 放大 1/2（132→198，
    // 窄右栏 100→150 同比例回退防挤压），断点 560→600 与五联行对齐
    QVERIFY(source.contains(QStringLiteral("Math.min(1920, availW)")));
    QVERIFY(source.contains(QStringLiteral("Math.min(1080, availH)")));
    QVERIFY(source.contains(QStringLiteral("availW >= 3300 ? 1.4")));
    // gaugeSize 三档（2026-11-17 三行改版后 PFD 唯一消费方；PFD 移入第一行
    // 视频右侧，档位收一档 198/240 → 176/192 防挤压第一行）
    QVERIFY(source.contains(QStringLiteral("controlPanel.width < 600 ? 150")));
    QVERIFY(source.contains(QStringLiteral(": controlPanel.width < 800 ? 176 : 192")));

    // 解锁/上锁常驻按钮：最高频安全操作一次点击直达（确认弹窗与 SITL 门禁
    // 完全复用），文案随 armed 状态切换 —— 常驻 + 控制页各一处，≥2 验证常驻存在；
    // 空中未解锁时文案升级为「空中解锁」（强制 force=21196）。
    // 2026-12-14：控制页那处迁入 ControlPanel.qml、安全条那处迁入
    // FullscreenSafetyBar.qml，三处求和
    QVERIFY(source.count(QStringLiteral("? \"上锁\""))
            + control.count(QStringLiteral("? \"上锁\""))
            + qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
                  .count(QStringLiteral("? \"上锁\"")) >= 2);
    // 空中解锁文案（2026-12-14：安全条那处迁入组件，与控制区各一处）
    QVERIFY(source.contains(QStringLiteral("? \"空中解锁\" : \"解锁\""))
            || qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
                   .contains(QStringLiteral("? \"空中解锁\" : \"解锁\"")));

    // 顶部遥测卡 2+2 卡列已退役（2026-10-21 环表仪表簇取代，a86282c）：
    // 组件文件保留，main.qml 用法与专属属性归零守护
    const QString tcard = qmlSource(QStringLiteral(":/qml/components/TelemetryCard.qml"));
    QVERIFY2(!tcard.isEmpty(), "TelemetryCard.qml must be available to the test");
    QVERIFY(source.count(QStringLiteral("TelemetryCard {")) == 0);
    QVERIFY(source.count(QStringLiteral("subLabel:")) == 0);
    QVERIFY(source.contains(QStringLiteral("TelemetryQuad {")));
    // 三行结构锚点（2026-11-17 三行改版；2026-11-18 右列改田字格；
    // 2026-12-14 四格拆为 components/TelemetryQuad.qml）：
    // 右栏 = 第一行 视频|PFD、第二行 页签区|遥测四格田字（sideCardGrid，
    // 2×2：关键遥测/电池余量/Home 距离/罗盘）、第三行 控制固定（controlPanel）。
    // 标题行 rightAreaTitleRow 退役——"关键遥测"标题迁入右列关键遥测卡
    QVERIFY(quad.contains(QStringLiteral("text: \"关键遥测\"")));
    QVERIFY(quad.contains(QStringLiteral("id: sideCardGrid")));
    // 地图 RC 面板的 2 列布局（2026-12-14 地图块拆出后随组件走）
    QVERIFY(source.contains(QStringLiteral("columns: 2"))
            || qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                   .contains(QStringLiteral("columns: 2")));
    // 田字格宽度双向锁死（2026-11-18 二次修复）：只写 preferredWidth 时
    // 四格内仪表的隐式宽度会把 GridLayout 撑到 738，挤占页签内容卡。
    QVERIFY(quad.contains(QStringLiteral("readonly property int cardW")));
    QVERIFY(quad.contains(QStringLiteral("Layout.maximumWidth: cardW")));
    QVERIFY(quad.count(QStringLiteral("Layout.preferredWidth: 180")) == 4);
    QVERIFY(source.contains(QStringLiteral("id: midArea")));
    QVERIFY(rtop.contains(QStringLiteral("id: pfdInstrument")));
    QVERIFY2(!source.contains(QStringLiteral("id: rightAreaTitleRow")),
             "key-telemetry title row must stay retired (title moved into card)");
    // 窄栏 + 互换态隐藏判据收敛为一处：PFD 挂载判据（旧视频两侧仪表列退役）。
    // 2026-12-14：判据随右栏第一行迁入 components/RightTopArea.qml，
    // 断点输入改为注入的 controlPanelWidth——两处（main/组件）求和仍为 1。
    QVERIFY(source.count(
        QStringLiteral("!root.contentSwapped && controlPanel.width >= 600"))
        + rtop.count(QStringLiteral(
              "!(host && host.contentSwapped) && controlPanelWidth >= 600")) == 1);
    QVERIFY(source.contains(QStringLiteral("function toggleVideoConnection()")));
    // 顶栏图传组已删（2026-11-13 用户要求）：状态 chip 与连接按钮不再
    // 常驻顶栏，图传配置统一「系统设置 → 图传」——防复活断言守护
    QVERIFY(!source.contains(QStringLiteral("id: videoLinkGroup")));
    // 解锁状态回退不得再出现假 "DISARMED" 读数（锚代码形态，注释允许提及）
    QVERIFY(!source.contains(QStringLiteral(": \"DISARMED\"")));
    // 负零归一：舍入到 0 的读数不带负号（"-0.0" 读感是负高度）
    QVERIFY(source.contains(QStringLiteral("if (parseFloat(s) === 0) s = s.replace(\"-\", \"\")")));
    QVERIFY(source.contains(QStringLiteral("function rssiPercent()")));
    // 告警条右端健康摘要（EKF2/罗盘/GPS 速读）：无告警时显示，与计数
    // 角标互斥（有告警整段让位）；未连接显示"自检通过 · 等待飞控数据流"
    QVERIFY(topBarSrc.contains(QStringLiteral("root.app.healthSummary()")));
    QVERIFY(source.contains(QStringLiteral("自检通过 · 等待飞控数据流")));

    // 无源视频区自动折叠：高度条件化（32px 标题条）+ 折叠态隐藏大件内容。
    // 把 1/3 栏高让给遥测/曲线 —— 最小窗口下内容区从 ~180px 回到 ~280px。
    // O3：有流时高度改按画幅比自适应（streamAspect，2026-10-21 上限
    // 1/2 → 1/3 栏高，视频更扁让高给仪表簇）。
    // 2026-10-21 三区比例协调：无流/互换态占位档 1/3 → 1/4——能量/任务行
    // 加入后仪表簇固定高 ~322px，空占位让高给数据观测区（详情页保底 200）
    // 2026-10-22 表盘加大（用户要求）：非互换态上限 1/3 → 0.42 栏高，
    // 表盘行高上限 128→160，画面轻微 fit 换表盘空间。
    QVERIFY(source.contains(QStringLiteral("readonly property bool videoCollapsed:")));
    QVERIFY(source.contains(QStringLiteral("readonly property real streamAspect:")));
    // 2026-12-14：行高算式随右栏第一行迁入 components/RightTopArea.qml，
    // 栏高来源改为注入属性 colAvailH（原 rightPanel.colAvailH）。
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/RightTopArea.qml"))
            .contains(QStringLiteral("colAvailH * 0.42")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/RightTopArea.qml"))
            .contains(QStringLiteral("colAvailH / 4")));
    QVERIFY(source.contains(QStringLiteral("clip: true"))
            || qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                   .contains(QStringLiteral("clip: true")));

    // F-2 多告警可见性：计数角标 + 点击弹出完整列表（单行 elide 会把
    // 追加序在后的严重告警裁掉）；告警胶囊与弹层随 S-43 迁入 TopBar
    QVERIFY(topBarSrc.contains(QStringLiteral("id: alarmListPopup")));
    QVERIFY(topBarSrc.contains(QStringLiteral("root.alarmCount + \" 条\"")));

    // F-3 曲线交互：序列开关（enabled 门控）与悬停读数内置在组件内
    const QString chart2 = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY(chart2.contains(QStringLiteral("function _fieldOn(f)")));
    QVERIFY(chart2.contains(QStringLiteral("_hoverActive")));
    QVERIFY(chart2.contains(QStringLiteral("图例色块开关")));

    // B-2 小按钮热区：紧凑按钮尺寸收进令牌随 uiScale 缩放（大屏不再物理过小）
    QVERIFY(source.contains(QStringLiteral("readonly property int  szSmall:")));
    QVERIFY(source.contains(QStringLiteral("readonly property int  szTiny:")));

    // 第四批·行高体系：触摸模式（大屏自动 / -touch 参数强制）下全部紧凑
    // 按钮切 44px 档，宽度联动抬升 —— 可点击元素热区 ≥44px 触摸标准
    QVERIFY(source.contains(QStringLiteral("readonly property bool touchMode:")));
    QVERIFY(source.contains(QStringLiteral("touchMode ? 44 : 22")));
    QVERIFY(source.contains(QStringLiteral("touchMode ? 44 : 20")));
    // 曲线页工具行按钮随 B2 迁入 views/ChartPage.qml（2026-12-16）：
    // 88px 宽档（清空/导出）在组件内为 touchMode 快照
    QVERIFY(qmlSource(QStringLiteral(":/qml/views/ChartPage.qml"))
            .count(QStringLiteral("touchMode ? 88 :")) >= 1);
    // 工具列缩放（2026-12-14：地图工具列随 MapStage 迁出，touchMode/uiScale 为组件快照）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
            .contains(QStringLiteral("toolScale: touchMode ? Math.max(1.375, uiScale) : uiScale")));
    QVERIFY(chart2.contains(QStringLiteral("property bool touchHints")));
    QVERIFY(chart2.contains(QStringLiteral("root.touchHints ? -10 : -4")));

    // 地图加载可靠性：显示层失败重试 + 当前视野失败角标 + 坏缓存自愈入口
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("property int retryCount: 0")));
    QVERIFY(source.contains(QStringLiteral("property int tileFailCount: 0")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("块瓦片加载失败")));
    // 坏缓存自愈入口随离线包对话框迁入 components/OfflinePackDialog.qml
    //（2026-12-14 main.qml 拆分第二批），断言改读组件源码
    const QString offlineDlg =
        qmlSource(QStringLiteral(":/qml/components/OfflinePackDialog.qml"));
    QVERIFY2(!offlineDlg.isEmpty(), "OfflinePackDialog.qml must be available to the test");
    QVERIFY(offlineDlg.contains(QStringLiteral("tileDownloader.clearTileCache()")));
    // U10（2026-12-15）：离线包只覆盖高德（TileDownloader 硬编码 autonavi）——
    // 对话框与设置页图源处都要说清楚，否则切到 Google/Bing 断网空白无从判断
    QVERIFY(offlineDlg.contains(QStringLiteral("text: \"高德路网\"")));
    QVERIFY(offlineDlg.contains(QStringLiteral("text: \"高德卫星\"")));
    QVERIFY(offlineDlg.contains(QStringLiteral("host.mapProvider !== \"gaode\"")));
    QVERIFY(offlineDlg.contains(QStringLiteral("离线包只预下载高德")));
    // 切图源必须整屏刷新（2026-11-10 修复）：重试经 retrying 参与 source
    // 声明绑定，任何命令式 img.source 赋值都会永久打断绑定 —— 某图源整屏
    // 失败后切回别的源会不再跟随 tileUrl（地图空白、失败角标停在旧值）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("property bool retrying: false")));
    QVERIFY(!source.contains(QStringLiteral("img.source =")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("!inView || retrying")));

    // 告警覆盖：电池低于可配阈值（默认 20%，设置页「机群」可调）、
    // MAVLink 链路丢失、姿态失效超时；文案统一走 alarmLine 模板（EM-03）。
    // CQ-2：条件/顺序/级别已迁入 AlarmModel.js，源码断言跟着数据走；
    // 行为由 alarmModelRuntimeProbe 真实例化验证。
    const QString alarmJs = qmlSource(QStringLiteral(":/qml/scripts/AlarmModel.js"));
    QVERIFY2(!alarmJs.isEmpty(), "AlarmModel.js must be embedded");
    QVERIFY(source.contains(QStringLiteral("AlarmModel.build(")));
    QVERIFY(alarmJs.contains(QStringLiteral("object: \"电池\"")));
    QVERIFY(alarmJs.contains(QStringLiteral("object: \"链路\"")));
    QVERIFY(alarmJs.contains(QStringLiteral("object: \"姿态\"")));
    QVERIFY(source.contains(
        QStringLiteral("function alarmLine(objectName, cause, consequence, action)")));
    QVERIFY(source.contains(QStringLiteral("；建议")));
    QVERIFY(alarmJs.contains(QStringLiteral("var lowPct = ctx.batteryLowPct")));
    QVERIFY(alarmJs.contains(QStringLiteral("v.batteryRemaining >= 0 && v.batteryRemaining < lowPct")));
    QVERIFY(alarmJs.contains(QStringLiteral("batt.remainingValid && batt.remaining < lowPct")));
    QVERIFY(alarmJs.contains(QStringLiteral("v.attitudeReceived && !v.attitudeValid")));

    // 遥测曲线：TelemetryChart 组件 + "曲线"页签 + 采样定时器缺一不可。
    // 图表是纯接收端 —— VehicleState 无历史序列，缓冲由 UI 层 2Hz 采样累积。
    const QString chart = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart.isEmpty(), "TelemetryChart.qml must be available to the test");
    QVERIFY(chart.contains(QStringLiteral("property var samples")));
    QVERIFY(chart.contains(QStringLiteral("function refresh()")));
    // 抽列+重绘链必须内置在组件内——若回退成实例侧 handler，QML 覆盖
    // 语义会静默吞掉组件级重绘；不可见页签跳过抽列，重新可见时补刷新
    QVERIFY(chart.contains(QStringLiteral("onSamplesChanged: if (visible) refresh()")));
    QVERIFY(chart.contains(QStringLiteral("onVisibleChanged: if (visible) refresh()")));
    // 页签样式已收敛进 DetailTabButton：业务语义只剩 label/count
    // （详情/动力/链路/曲线/航线 5 个；控制页签 2026-11-17 三行改版退役
    // 为常驻第三行、参数页签 2026-10-23 迁入系统设置页）
    QVERIFY(source.contains(QStringLiteral("label: \"曲线\"")));
    QVERIFY(source.count(QStringLiteral("DetailTabButton {")) == 5);
    QVERIFY2(!source.contains(QStringLiteral("label: \"参数\"")),
             "param tab must stay migrated to the settings page");
    QVERIFY(source.contains(QStringLiteral("function pushChartSample()")));
    QVERIFY(source.contains(QStringLiteral("root.clearChartSamples()")));

    // 电池徽章：安全项提升到全局状态栏（与 GPS 徽章同级），直绑 VehicleState；
    // 徽章实例随 S-43 迁入 TopBar
    const QString battery = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY2(!battery.isEmpty(), "BatteryBadge.qml must be available to the test");
    QVERIFY(battery.contains(QStringLiteral("property bool valid")));
    QVERIFY(topBarSrc.contains(QStringLiteral("BatteryBadge {")));
    QVERIFY(topBarSrc.contains(QStringLiteral("root.vehicle.batteryVoltage")));
    QVERIFY(topBarSrc.contains(QStringLiteral("root.vehicle.batteryRemaining")));
}

// 可视化路线图短期项（S1-S4）契约：
//   S1 曲线时间窗 1/5/15 分钟切换（缓冲 15min=1800 点，绘制按窗切片）
//   S2 电池压降速率 ΔV/min（滑动差分，徽章告警）
//   S3 EKF Flags 色块矩阵（位 0-6/8/9，三态绿/红/灰）
//   S4 地图 Home 标记（homeValid 门控 + root 绑定 VehicleState）
void TestMapQml::visualizationShortTermContractsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- S1：时间窗属性 + 切片 + 两图同源 ----
    QVERIFY(source.contains(QStringLiteral("property int chartWindowSec: 300")));
    // 窗切换组已迁设置页「遥测曲线」（2026-11-13 页签减负）：main 保留属性
    // 与切片，设置页三档药丸经 applyChartWindowSec 写回
    const QString settingsWin = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settingsWin.isEmpty(), "SettingsPage.qml must be available");
    QVERIFY(!source.contains(QStringLiteral("baseColor: root.chartWindowSec === modelData.sec")));
    QVERIFY(settingsWin.contains(QStringLiteral("currentValue: root.chartWindowSec")));
    QVERIFY(settingsWin.contains(QStringLiteral("applyChartWindowSec(value)")));
    QVERIFY(source.contains(QStringLiteral("property var chartWindowedSamples")));
    // 曲线图 samples 必须绑定窗口切片（实例侧至少两处；曲线页随 B2
    // 迁入 views/ChartPage.qml，四图实例在组件内）
    const QString s1ChartPageSrc = qmlSource(QStringLiteral(":/qml/views/ChartPage.qml"));
    QVERIFY2(!s1ChartPageSrc.isEmpty(), "ChartPage.qml must be available to the test");
    QVERIFY(s1ChartPageSrc.count(QStringLiteral("samples: chartWindowedSamples")) >= 2);

    // ---- S2：压降速率（root 属性 + 徽章接线 + 徽章告警态）----
    QVERIFY(source.contains(QStringLiteral("batteryDrainRate")));
    // 顶栏电池徽章随 S-43 迁入 TopBar：组件经只读镜像接线，不复制状态
    const QString topBarSrc = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");
    QVERIFY(topBarSrc.contains(QStringLiteral("drainRate: root.drainRateValue")));
    const QString badge = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY2(!badge.isEmpty(), "BatteryBadge.qml must be available to the test");
    QVERIFY(badge.contains(QStringLiteral("property real drainRate")));
    QVERIFY(badge.contains(QStringLiteral("drainAlarming")));

    // ---- S3：HealthMatrix 组件 + 接线（位图 + 有效门控）----
    const QString matrix = qmlSource(QStringLiteral(":/qml/components/HealthMatrix.qml"));
    QVERIFY2(!matrix.isEmpty(), "HealthMatrix.qml must be available to the test");
    QVERIFY(matrix.contains(QStringLiteral("property int healthyMask")));
    QVERIFY(matrix.contains(QStringLiteral("property var cells")));
    // 三态：绿（健康）/红（异常）/灰（mask<0 无数据）—— 缺灰态会把
    // "没收到 EKF" 误渲染成全红恐慌
    QVERIFY(matrix.contains(QStringLiteral("Theme.danger")));
    QVERIFY(matrix.contains(QStringLiteral("Theme.success")));
    QVERIFY(matrix.contains(QStringLiteral("Theme.border")));
    // EKF 矩阵随飞控核心卡迁设置页「飞控信息」（2026-11-13）：
    // 消费点从详情页转为 SettingsPage（currentVehicle 注入）
    const QString settingsMatrix = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settingsMatrix.isEmpty(), "SettingsPage.qml must be available");
    QVERIFY(settingsMatrix.contains(QStringLiteral("HealthMatrix {")));
    QVERIFY(settingsMatrix.contains(
        QStringLiteral("healthyMask: currentVehicle ? currentVehicle.ekfStatusFlags : -1")));
    QVERIFY(settingsMatrix.contains(
        QStringLiteral("valid: currentVehicle ? currentVehicle.ekfStatusValid : false")));

    // ---- S4：Home 标记 + root 侧数据链（原为从未赋值的静态属性）----
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("id: homeMarker")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("visible: host.homeValid && host.activeDroneOnline")));
    // 数据链必须绑到 VehicleState（HOME_POSITION 解析），不能是常量占位
    QVERIFY(source.contains(
        QStringLiteral("readonly property bool homeValid: root.vehicle ? root.vehicle.homeValid : false")));
    QVERIFY(source.contains(
        QStringLiteral("readonly property real homeLat: root.vehicle ? root.vehicle.homeLat : 0")));
    QVERIFY(source.contains(
        QStringLiteral("readonly property real homeLon: root.vehicle ? root.vehicle.homeLon : 0")));
}

// 可视化路线图中期项（M1-M5）契约：
//   M1 垂直高度带 AltitudeTape（图传区右侧，valid 遮罩不伪装 0m）
//   M2 任务执行视图（当前航点高亮 + 段进度 + ETA）
//   M3 告警时间线（diff 历史 50 条）
//   M4 曲线 CSV 导出（C++ ChartExporter 收口落盘）
//   M5 链路质量趋势（RSSI 第三图）
void TestMapQml::visualizationMidTermContractsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- M1：高度读数（组件已退役删除，2026-11-06）----
    // 高度带实例收进 PFD 组件（DronePFD 内建高度带）；独立 AltitudeTape
    // 作为未实例化死代码已移除，主界面绑定断言保留
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/AltitudeTape.qml")).isEmpty());
    // 2026-12-14：两个 PFD 实例都已在组件内（主档 RightTopArea、
    // 迷你档 VideoStage），主文件只剩注入接线
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/RightTopArea.qml"))
            .contains(QStringLiteral("DronePFD {")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"))
            .contains(QStringLiteral("DronePFD {")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/VideoStage.qml")).contains(
        QStringLiteral("positionValid: host.vehicle ? host.vehicle.positionValid : false")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.altRel")));

    // ---- M2：任务进度（当前航点/总进度/ETA + 执行航点高亮）----
    QVERIFY(source.contains(QStringLiteral("function missionEtaText()")));
    // ETA 门禁：数据无效/目标距离非正或地速过低必须显示 "—"，不给假预估
    QVERIFY(source.contains(QStringLiteral("if (v.targetDistance <= 0 || v.groundSpeed < 0.5) return \"—\"")));
    // 执行航点读数在航线页（S-43 迁入 WaypointPage）
    const QString wpMid = qmlSource(QStringLiteral(":/qml/components/WaypointPage.qml"));
    QVERIFY2(!wpMid.isEmpty(), "WaypointPage.qml must be available to the test");
    QVERIFY(wpMid.contains(QStringLiteral("app.vehicle.missionCurrentValid")));
    QVERIFY(wpMid.contains(QStringLiteral("app.vehicle.currentWaypoint === model.seq")));
    QVERIFY(wpMid.contains(QStringLiteral("missionProgressBar.visualPosition")));

    // ---- M3：消息中心（2026-11-27 升级：告警时间线 → 统一事件流）----
    QVERIFY(source.contains(QStringLiteral("ListModel { id: messageModel }")));
    QVERIFY(source.contains(
        QStringLiteral("function pushMessage(text, level, kind, resolved)")));
    QVERIFY(source.contains(QStringLiteral("root.lastAlarmKeys = currentKeys")));
    // 恢复事件可视化区分（绿色）——展示行随消息中心迁入独立组件（S-43）
    QVERIFY(source.contains(QStringLiteral("modelData.resolved"))
            || qmlSource(QStringLiteral(":/qml/components/MessageCenterPopup.qml"))
                   .contains(QStringLiteral("modelData.resolved")));

    // ---- M4：CSV 导出（导出函数 + ChartExporter 接线 + 结果反馈）----
    QVERIFY(source.contains(QStringLiteral("function exportChartCsv()")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.exportCsv(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.lastMessage")));
    // 无效样本落盘为空字段（断线语义），不能写 0
    QVERIFY(source.contains(QStringLiteral("s.alt === null ? \"\" : s.alt")));
    // 采样必须带时间戳（否则导出的 time 列全空）
    QVERIFY(source.contains(QStringLiteral("t: Date.now()")));

    // ---- M5：链路质量第三图（RSSI/远端 + 采样字段）----
    // 第三图实例随 B2 迁入 views/ChartPage.qml（2026-12-16）
    const QString m5ChartPageSrc = qmlSource(QStringLiteral(":/qml/views/ChartPage.qml"));
    QVERIFY2(!m5ChartPageSrc.isEmpty(), "ChartPage.qml must be available to the test");
    QVERIFY(m5ChartPageSrc.contains(QStringLiteral("id: linkChart")));
    QVERIFY(m5ChartPageSrc.contains(QStringLiteral("windowLabel: \"链路 RSSI\"")));
    QVERIFY(source.contains(
        QStringLiteral("rssi:    v && v.radioStatusValid && v.radioRssi >= 0 ? v.radioRssi : null")));
    // 远端 RSSI 哨兵 -1 → null（不画 0% 假象）
    QVERIFY(source.contains(
        QStringLiteral("remrssi: v && v.radioStatusValid && v.radioRemoteRssi >= 0")));
}

// 可视化完善批契约：
//   D1 看板页签已退役（P-distill）：页签 7→5（看板 2026-10-20 退役、参数
//      页签 2026-10-22 恢复）；三张纯重复卡删除（飞行状态
//      行/告警摘要/曲线下钻入口 = 详情与告警条的超集），EKF 矩阵详情状态节
//      早有同源实现，电池对比条迁入详情动力节（≥2 电池），健康占比由详情
//      传感器健康逐行明细作为唯一呈现
//   D2 交互：曲线指标配置弹窗（轴三态 + 开关）+ Qt.labs.settings 记忆
//   D3 配置保存/导入（ChartExporter profile JSON，支持分享）
//   D4 性能：TelemetryChart min/max 降采样（极值保留，不削尖峰）
void TestMapQml::visualizationDashboardContractsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- D1：看板不再存在，页签 5 个（详情/动力/链路/曲线/航线；
    //      控制页签 2026-11-17 三行改版退役为常驻第三行、参数页签
    //      2026-10-23 迁入系统设置页） ----
    QVERIFY(source.count(QStringLiteral("DetailTabButton {")) == 5);
    // 参数页 2026-10-23 迁入设置页（协议层 ParameterControl 闭环不变）：
    // 面板持 paramModel 命令式刷新（Q_INVOKABLE 不可当绑定源）、
    // bulk 读取按钮与行内写入按钮走 canControl 门禁
    //（2026-11-06 起刷新先取列表再按"仅显示已修改"过滤）
    const QString paramPanel = qmlSource(
        QStringLiteral(":/qml/components/ParamPanel.qml"));
    QVERIFY2(!paramPanel.isEmpty(), "ParamPanel.qml must be available to the test");
    QVERIFY(paramPanel.contains(
        QStringLiteral("var list = parameterControl.paramList(paramFilterField.text)")));
    QVERIFY(paramPanel.contains(QStringLiteral("paramModel = list")));
    QVERIFY(paramPanel.contains(QStringLiteral("onClicked: parameterControl.requestAll()")));
    // UX-ER-04 起写入按钮先记回执再下发（参数仍是 setParam 单一入口）
    QVERIFY(paramPanel.contains(QStringLiteral("parameterControl.setParam(modelData.name, v)")));
    QVERIFY(paramPanel.contains(QStringLiteral("enabled: parameterControl.canControl")));
    // 设置页承载参数管理：分类注册 + ParamPanel 挂载（缺一即失联）
    const QString settingsPage = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settingsPage.isEmpty(), "SettingsPage.qml must be available to the test");
    QVERIFY(settingsPage.contains(QStringLiteral("key: \"params\"")));
    QVERIFY(settingsPage.contains(QStringLiteral("ParamPanel {")));
    QVERIFY2(!source.contains(QStringLiteral("id: paramPage")),
             "param page must stay migrated to the settings page");
    QVERIFY2(!source.contains(QStringLiteral("label: \"看板\"")),
             "dashboard tab must stay retired");
    QVERIFY2(!source.contains(QStringLiteral("label: \"机队\"")),
             "fleet tab must stay retired");
    QVERIFY2(!source.contains(QStringLiteral("DashboardPage {")),
             "DashboardPage must not be re-instantiated");
    // 机群列/droneModel 已随恒单机化物理删除（2026-11-12）——断言防复活
    QVERIFY2(!source.contains(QStringLiteral("model: droneModel")),
             "droneModel fleet list must stay removed (single-uav)");
    // 电池对比条 2026-11-10 随电池卡删除迁入动力页（≥2 电池才显示，单电池
    // 无比较语义；显示偏好 AND 门控——两条件缺一不可）；
    // 动力页随 B2 迁入 views/PowerPage.qml（2026-12-16），锚点跟着走
    const QString powerPageSrc = qmlSource(QStringLiteral(":/qml/views/PowerPage.qml"));
    QVERIFY2(!powerPageSrc.isEmpty(), "PowerPage.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("function batteryBars()")));
    QVERIFY(powerPageSrc.contains(QStringLiteral("series: batteryBars()")));
    QVERIFY(powerPageSrc.contains(QStringLiteral("batteries.length >= 2")));
    // EKF 位定义单一真相：main.qml 定义并注入设置页（飞控信息分类消费）
    QVERIFY(source.contains(QStringLiteral("property var ekfCellDefs")));
    QVERIFY(source.contains(QStringLiteral("ekfCells: root.ekfCellDefs")));
    // SYS_STATUS 聚合回退语义保留在 batteryBars（主电池单条）
    QVERIFY(source.contains(QStringLiteral("主电池")));
    // 时间维曲线单一真相不回潮：退役标记存在（文档化删除决策，防无意识回潮）
    QVERIFY(source.contains(QStringLiteral("---- 机队页已删")));
    QVERIFY(source.contains(QStringLiteral("看板页 2026-11-06 P-distill 删除")));

    const QString pie = qmlSource(QStringLiteral(":/qml/components/PieChart.qml"));
    QVERIFY2(!pie.isEmpty(), "PieChart.qml must be available to the test");
    QVERIFY(pie.contains(QStringLiteral("property var segments")));
    QVERIFY(pie.contains(QStringLiteral("property bool valid")));
    QVERIFY(pie.contains(QStringLiteral("无占比数据")));
    QVERIFY(pie.contains(QStringLiteral("_hoverIndex")));   // 悬停钻取

    const QString bar = qmlSource(QStringLiteral(":/qml/components/BarChart.qml"));
    QVERIFY2(!bar.isEmpty(), "BarChart.qml must be available to the test");
    QVERIFY(bar.contains(QStringLiteral("property var series")));
    QVERIFY(bar.contains(QStringLiteral("property bool valid")));
    // 缺失槽位画虚线空槽 + "—"，不画 0 高度假柱
    QVERIFY(bar.contains(QStringLiteral("setLineDash")));
    QVERIFY(bar.contains(QStringLiteral("_hoverIndex")));

    // ---- D2：指标配置 + 记忆（配置 UI 迁设置页「遥测曲线」，2026-11-13）----
    const QString settingsChartCfg = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settingsChartCfg.isEmpty(), "SettingsPage.qml must be available");
    // Settings 对象随 B1 迁入 stores/Store.qml（2026-12-16）
    const QString storeD2Src = qmlSource(QStringLiteral(":/qml/stores/Store.qml"));
    QVERIFY2(!storeD2Src.isEmpty(), "Store.qml must be available to the test");
    QVERIFY(storeD2Src.contains(QStringLiteral("import Qt.labs.settings 1.0")));
    QVERIFY(source.contains(QStringLiteral("id: appSettings")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property string chartFieldConfig")));
    QVERIFY(source.contains(QStringLiteral("function applySavedChartConfig()")));
    QVERIFY(source.contains(QStringLiteral("function saveChartConfig()")));
    // 写入口归 main.qml（单一真相 + 持久化），设置页只发请求
    QVERIFY(source.contains(QStringLiteral("function applyChartFields(group, defs)")));
    QVERIFY(source.contains(QStringLiteral("function applyChartWindowSec(sec)")));
    QVERIFY(settingsChartCfg.contains(QStringLiteral("root.setChartAxis(")));
    // 曲线序列定义提升为根属性（持久化/图表/设置页三方共用的单一真相）
    QVERIFY(source.contains(QStringLiteral("property var chartAltFields")));
    QVERIFY(source.contains(QStringLiteral("property var chartVoltFields")));
    QVERIFY(source.contains(QStringLiteral("property var chartLinkFields")));
    // UX-MI-08：每条序列组可一键恢复默认
    QVERIFY(source.contains(QStringLiteral("function resetChartFields(group)")));
    QVERIFY(settingsChartCfg.contains(QStringLiteral("root.resetChartFields(chartGroupWrap.groupKey)")));
    QVERIFY(source.contains(QStringLiteral("resetChartFields: root.resetChartFields")));
    // UX-MI-06：曲线事件线与消息时间轴同源（接线随 B2 迁入 ChartPage）
    QVERIFY(source.contains(QStringLiteral("function chartEvents()")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/views/ChartPage.qml"))
            .contains(QStringLiteral("events: chartEvents()")));
    const QString chartSrc = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chartSrc.isEmpty(), "TelemetryChart.qml must be available");
    QVERIFY(chartSrc.contains(QStringLiteral("property var events:")));
    QVERIFY(chartSrc.contains(QStringLiteral("root.events.length")));
    // UX-EM-02：接地任务小结卡 + CSV 导出（弹层已拆出，2026-12-14）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MissionSummaryPopup.qml"))
            .contains(QStringLiteral("id: missionSummaryPopup")));
    QVERIFY(source.contains(QStringLiteral("function missionSummaryRows()")));
    QVERIFY(source.contains(QStringLiteral("function exportMissionSummary()")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.exportCsv(")));
    // U6（2026-12-15）：小结卡补"回放本次/本次曲线"——复盘路径不再断在小结卡
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MissionSummaryPopup.qml"))
            .contains(QStringLiteral("host.openFlightReplayLatest()")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MissionSummaryPopup.qml"))
            .contains(QStringLiteral("host.openChartThisSession()")));
    QVERIFY(source.contains(QStringLiteral("function openFlightReplayLatest()")));
    QVERIFY(source.contains(QStringLiteral("function openFlightReplayPage()")));
    QVERIFY(source.contains(QStringLiteral("function openChartThisSession()")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"))
            .contains(QStringLiteral("function openFlightReplayLatest()")));
    // 旧配置弹窗已删（防复活）
    QVERIFY2(!source.contains(QStringLiteral("id: chartFieldConfigPopup")),
             "chart field config popup must stay moved into settings (2026-11-13)");

    // ---- D3：配置保存/导入（profile JSON）----
    QVERIFY(source.contains(QStringLiteral("chartExporter.exportProfile(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.readProfile(")));
    // 列表/删除 UI 迁设置页（2026-11-13）
    QVERIFY(settingsChartCfg.contains(QStringLiteral("chartExporter.listProfiles(")));
    QVERIFY(settingsChartCfg.contains(QStringLiteral("chartExporter.deleteProfile(")));
    QVERIFY2(!source.contains(QStringLiteral("id: chartProfilePopup")),
             "chart profile popup must stay moved into settings (2026-11-13)");

    // ---- D4：性能降采样（min/max 保极值）----
    const QString chart = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart.isEmpty(), "TelemetryChart.qml must be available to the test");
    QVERIFY(chart.contains(QStringLiteral("function _decimate(")));
    QVERIFY(chart.contains(QStringLiteral("root._decimate(vals")));

    // ---- UX-MI-09：曲线缩放/平移（P3）----
    // 只在曲线自身 MouseArea 内响应滚轮/拖动/双击；未放大时左键放行给
    // 外层 Flickable（可滚动），放大后才接管拖动做平移。
    QVERIFY(chart.contains(QStringLiteral("property real zoomFactor: 1.0")));
    QVERIFY(chart.contains(QStringLiteral("property real zoomCenter: 0.5")));
    QVERIFY(chart.contains(QStringLiteral("function _viewWindow()")));
    QVERIFY(chart.contains(QStringLiteral("function zoomBy(factor, anchorFrac)")));
    QVERIFY(chart.contains(QStringLiteral("function panTo(center)")));
    QVERIFY(chart.contains(QStringLiteral("function resetZoom()")));
    QVERIFY(chart.contains(QStringLiteral("onWheel:")));
    QVERIFY(chart.contains(QStringLiteral("wheel.angleDelta.y")));
    QVERIFY(chart.contains(QStringLiteral("onDoubleClicked: root.resetZoom()")));
    QVERIFY(chart.contains(QStringLiteral("acceptedButtons: root.zoomed ? Qt.LeftButton : Qt.NoButton")));
    QVERIFY(chart.contains(QStringLiteral("text: \"×\" + root.zoomFactor.toFixed(1) + \" · 双击复位\"")));
    // 绘制/事件/悬停共用可见窗口映射（不得残留全量索引映射）
    QVERIFY(chart.contains(QStringLiteral("var vSpan = Math.max(1e-6, view.i1 - view.i0)")));
    QVERIFY(chart.contains(QStringLiteral("plotL + plotW * (raw - vStart) / vSpan")));
    QVERIFY2(!chart.contains(QStringLiteral("plotL + plotW * raw / (n - 1)")),
             "chart x mapping must go through the visible window");
}

// 重复性设计 P1 整改守护：已收敛的重复禁止以字面量/本地副本形式回潮。
// 这是"零残留"验证标准——只看行为测试抓不住样式字面量回潮，必须 grep 守护。
void TestMapQml::duplicateDesignGuardsContract()
{
    // ---- R2/R3：危险红与告警色收敛到 Theme 令牌（8 种字面量零残留）----
    const QStringList bannedColors = {
        QStringLiteral("#5c1f1f"), QStringLiteral("#5C1F1F"),
        QStringLiteral("#FCA5A5"), QStringLiteral("#8c3b3b"),
        QStringLiteral("#5c2b2b"), QStringLiteral("#c94d4d"),
        QStringLiteral("#7F1D1D"), QStringLiteral("#A1263A")
    };
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    for (const QString &color : bannedColors) {
        QVERIFY2(!source.contains(color, Qt::CaseInsensitive),
                 qPrintable(QStringLiteral("main.qml must not contain %1 — "
                                           "use Theme.alarm*/danger* tokens").arg(color)));
    }

    // Theme 必须提供收敛目标令牌
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");
    QVERIFY(theme.contains(QStringLiteral("alarmSurface")));
    QVERIFY(theme.contains(QStringLiteral("alarmBorder")));
    QVERIFY(theme.contains(QStringLiteral("alarmText")));
    QVERIFY(theme.contains(QStringLiteral("dangerDeep")));
    QVERIFY(theme.contains(QStringLiteral("dangerDeepPressed")));

    // ---- R1：飞行时间格式化单一真相在 TimeFmt.js ----
    // 2026-11-13 飞控核心卡迁设置页「飞控信息」后，消费者从 main.qml
    // 转为 SettingsPage（系统运行计时行）
    const QString settingsFmt = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settingsFmt.isEmpty(), "SettingsPage.qml must be available");
    QVERIFY(settingsFmt.contains(QStringLiteral("import \"../scripts/TimeFmt.js\" as TimeFmt")));
    QVERIFY(settingsFmt.contains(
        QStringLiteral("TimeFmt.hms(currentVehicle.flightTimeSeconds)")));
    QVERIFY2(!source.contains(QStringLiteral("function fmtHms")),
             "main.qml local fmtHms must stay removed (no consumer left)");

    // DashboardPage 已退役（P-distill）：TimeFmt 消费方转为 SettingsPage
    QVERIFY2(qmlSource(QStringLiteral(":/qml/components/DashboardPage.qml")).isEmpty(),
             "DashboardPage.qml must stay retired (file removed)");

    // TimeFmt.js 必须打进 qrc（qrc 内 import 依赖打包，漏登记加载即失败）
    QVERIFY2(!qmlSource(QStringLiteral(":/qml/scripts/TimeFmt.js")).isEmpty(),
             "TimeFmt.js must be packaged into qrc");
}

void TestMapQml::videoStreamContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 显示绑定：frameId 递增驱动 Image 重取（image://video/）----
    // 2026-12-14：画面 Image 随视频舞台迁入 components/VideoStage.qml
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/VideoStage.qml")).contains(
        QStringLiteral("? \"image://video/\" + videoStream.frameId : \"\"")));
    QVERIFY(source.contains(QStringLiteral("videoStream.streaming")));

    // ---- 状态可见性：statusText chip（随视频舞台迁入组件）----
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"))
            .contains(QStringLiteral("text: videoStream.statusText")));

    // ---- 连接/断开按钮：start/stop 必须经由 controller 收口 ----
    QVERIFY(source.contains(QStringLiteral("videoStream.stop()")));
    // 有保存配置一键直连（2026-12-03：先展开 {host} 再 start）
    QVERIFY(source.contains(QStringLiteral("root.expandVideoUrl(appSettings.videoLastUrl)")));
    QVERIFY(source.contains(QStringLiteral("videoStream.start(url)")));

    // ---- 图传配置统一设置页（2026-11-13 用户要求）----
    // 顶栏图传组与地址对话框整套退役：主界面只留纯动作（连接/断开/录制），
    // 地址/传输模式/预设配置一律跳「系统设置 → 图传」——两套表单双份维护
    // 的隐患由此归零。防复活断言守护顶栏，静态目标断言守护跳转落点。
    QVERIFY(source.contains(QStringLiteral("settingsPage.openPage(\"video\")")));
    QVERIFY2(!source.contains(QStringLiteral("id: videoLinkGroup")),
             "top bar video link group must stay deleted");
    QVERIFY2(!source.contains(QStringLiteral("id: videoUrlDialog")),
             "video url dialog must stay deleted (config lives in settings)");

    // ---- 地址校验 + 传输模式以属性赋值落 controller（设置页图传分类）----
    // setTransportText 是 Q_PROPERTY 的 WRITE 函数，QML 直接调用会
    // TypeError（曾导致"点连接没反应"）——断言它零残留防回归
    QVERIFY2(!source.contains(QStringLiteral("videoStream.setTransportText(")),
             "transport must be assigned as a property, not called");
    const QString settingsVideo = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settingsVideo.isEmpty(), "SettingsPage.qml must be available");
    // 地址校验/{host} 规则单一真相在 VideoSource.js（2026-12-03 重构）
    const QString videoSourceJs = qmlSource(
        QStringLiteral(":/qml/scripts/VideoSource.js"));
    QVERIFY2(!videoSourceJs.isEmpty(), "VideoSource.js must be embedded");
    QVERIFY(videoSourceJs.contains(
        QStringLiteral("地址需以 rtsp://、srt:// 或 udp:// 开头")));
    QVERIFY(videoSourceJs.contains(QStringLiteral("function validate(raw)")));
    QVERIFY(settingsVideo.contains(
        QStringLiteral("VideoSource.migrateLegacy(videoUrlInput.text)")));
    QVERIFY(source.contains(QStringLiteral("VideoSource.expand")));
    // 传输模式含 srt 选项（抗丢包，无线链路差时选用）
    QVERIFY(settingsVideo.contains(QStringLiteral("model: [\"tcp\", \"udp\", \"srt\"]")));
    QVERIFY(settingsVideo.contains(QStringLiteral("id: videoTransportBox")));
    // 图传预设快速选择：选中仅填充地址，连接仍手动点
    QVERIFY(settingsVideo.contains(QStringLiteral("id: videoPresetBox")));

    // ---- 即时格式探针（2026-12-28 防错）：连接前就反馈协议与格式 ----
    // 单一真相在 VideoSource.js：probe（流地址）/ deviceHostProbe（设备地址）
    QVERIFY(videoSourceJs.contains(QStringLiteral("function probe(raw)")));
    QVERIFY(videoSourceJs.contains(
        QStringLiteral("function deviceHostProbe(text)")));
    QVERIFY(videoSourceJs.contains(QStringLiteral("function schemeLabel(scheme)")));
    QVERIFY(settingsVideo.contains(QStringLiteral("VideoSource.probe(")));
    QVERIFY(settingsVideo.contains(QStringLiteral("VideoSource.deviceHostProbe(")));
    // srt:// 由地址前缀决定：下拉锁定禁用（修复手输 srt 不联动时
    // UI 显示误导性 tcp 的不一致）
    QVERIFY(settingsVideo.contains(
        QStringLiteral("videoTransportBox.enabled = false")));
    // 组播自动选网卡展示：C++ normalizeMulticastUrl 后的 localaddr
    // 已含在 sourceUrl 里，设置页把它亮出来（地面站估算透明化）
    QVERIFY(settingsVideo.contains(QStringLiteral("组播经 ")));

    // ---- 链路卡诊断读数（2026-12-28）----
    // 拒收计数（packetsRejected 在 linksSnapshot 里一直有，UI 此前未展示）
    QVERIFY(settingsVideo.contains(QStringLiteral("拒收 ")));
    // Bound 态按传输类型区分语义：UDP 无 peer 时心跳在广播喊话
    QVERIFY(settingsVideo.contains(QStringLiteral("等待对端（心跳广播中）")));
    // UDP 卡展示本机监听端口（MAVLINK_PORT 覆盖值可核对）
    QVERIFY(settingsVideo.contains(QStringLiteral("监听 0.0.0.0:")));
    // 预设协议标签：设置页下拉走 tagRole，快切弹层行内自算前缀
    QVERIFY(settingsVideo.contains(QStringLiteral("tagRole: \"url\"")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/ThemeComboBox.qml"))
            .contains(QStringLiteral("function schemeTagOf")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/VideoPresetPopup.qml"))
            .contains(QStringLiteral("SRT")));

    // ---- 空态提示区分"可连接"与"解码库缺失" ----
    QVERIFY(source.contains(QStringLiteral("videoStream.decoderAvailable")));
    // 空态引导文案随视频舞台迁入 components/VideoStage.qml（2026-12-14 第七批）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"))
            .contains(QStringLiteral("third_party/ffmpeg")));

    // ---- 配置持久化 + 一键重连：上次地址/传输模式存 appSettings ----
    //（appSettings 已拆入 stores/Store.qml，2026-12-16 B1；声明锚点跟着走）
    const QString storeSrc = qmlSource(QStringLiteral(":/qml/stores/Store.qml"));
    QVERIFY2(!storeSrc.isEmpty(), "Store.qml must be available to the test");
    QVERIFY(storeSrc.contains(QStringLiteral("property string videoLastUrl")));
    QVERIFY(storeSrc.contains(
        QStringLiteral("property string videoLastTransport")));
    QVERIFY(source.contains(
        QStringLiteral("videoStream.transport = appSettings.videoLastTransport")));
    QVERIFY(source.contains(
        QStringLiteral("root.expandVideoUrl(appSettings.videoLastUrl)")));
    // 对话框预填断言随对话框一起退役（2026-11-13）；设置页的地址回显
    // 走 videoStream.sourceUrl / store.videoLastUrl 绑定，见下方分类断言

    // ---- 录像按钮（2026-10-27 视频回放）：手动开关 + 断流收口 ----
    // 2026-12-14：视频舞台整块拆为 components/VideoStage.qml，chip 实例迁出
    const QString videoStage = qmlSource(
        QStringLiteral(":/qml/components/VideoStage.qml"));
    QVERIFY2(!videoStage.isEmpty(), "VideoStage.qml must be available to the test");
    QVERIFY(videoStage.contains(QStringLiteral("id: videoRecButton")));
    QVERIFY(source.contains(
        QStringLiteral("videoStream.recorder.recording")));
    QVERIFY(source.contains(QStringLiteral("videoStream.recorder.start()")));
    QVERIFY(source.contains(QStringLiteral("videoStream.recorder.stop()")));
    // 与连接按钮同锚收进 Row（AGENTS"同锚点多 chip 必须收进 Row"）
    QVERIFY(videoStage.contains(QStringLiteral("id: videoTopRightChips")));

    // ---- 设置页回放分类：注入 + 分类 key + 播放器/列表接线 ----
    const QString settings = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settings.isEmpty(), "SettingsPage.qml must be available");
    QVERIFY(settings.contains(QStringLiteral("property var recorder: null")));
    QVERIFY(settings.contains(QStringLiteral("property var playback: null")));
    // 2026-12-15：分类 key 已由 "replay" 更名为 "flight"（name 飞行回放）
    QVERIFY(settings.contains(QStringLiteral("key: \"flight\"")));
    // 2026-12-15：完整回放改由 SessionPlayer 承担，图像源为 image://session/
    //（原 image://playback/ 随同步回放死代码一并删除）。
    QVERIFY(settings.contains(QStringLiteral("image://session/")));
    QVERIFY(settings.contains(QStringLiteral("id: recordingModel")));
    QVERIFY(settings.contains(QStringLiteral("recorder.listRecordings()")));
    QVERIFY(settings.contains(QStringLiteral("recorder.removeRecording(")));
    // main.qml 注入（设置页经 store 属性而非 context property，探针安全）。
    // 注入走 root 层中转属性 playbackController（2026-10-29 冒烟修复）：
    // SettingsPage 自有属性 playback 遮蔽同名 context property，直接写
    // `playback: playback` 是自引用绑定环
    QVERIFY(source.contains(QStringLiteral("recorder: videoStream.recorder")));
    QVERIFY(source.contains(QStringLiteral("readonly property var playbackController: playback")));
    QVERIFY(source.contains(QStringLiteral("playback: root.playbackController")));
    // 2026-12-28 回放修复契约：隐藏/切分类暂停 + 视频起点前提示（videoStartMs）
    QVERIFY(settings.contains(QStringLiteral("sessionPlayer.pause()")));
    QVERIFY(settings.contains(QStringLiteral("sessionPlayer.videoStartMs")));
    // 2026-12-28 手动录像回放恢复：录像列表入口 + image://playback/ 内嵌播放器
    //（PlaybackController 不再是无消费点的死代码）
    QVERIFY(settings.contains(QStringLiteral("image://playback/")));
    QVERIFY(settings.contains(QStringLiteral("playback.togglePlayPause()")));
    QVERIFY(settings.contains(QStringLiteral("playback.open(model.name)")));
    // 回放进度条走主题化 ThemeSlider（不再裸 Slider）
    QVERIFY(settings.contains(QStringLiteral("ThemeSlider {")));
    QVERIFY(!qmlSource(QStringLiteral(":/qml/components/ThemeSlider.qml")).isEmpty());
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/qmldir"))
            .contains(QStringLiteral("ThemeSlider 1.0 ThemeSlider.qml")));
    // U2（2026-12-15）：同步回放死代码已删（回放统一走 SessionPlayer），
    // 主界面门禁加回放互锁——回放报文不得据此点亮控制按钮。
    QVERIFY(!settings.contains(QStringLiteral("startSyncedPlayback")));
    QVERIFY(!settings.contains(QStringLiteral("findMatchingRecording")));
    QVERIFY(source.count(QStringLiteral("回放中，控制不可用")) >= 2);
}

// 视频悬浮契约（2026-10-16 用户需求）：视频既停靠右栏、又可拖到地图上方
// 悬浮、还能拖回右栏。实现是单实例换父——悬浮态 parent 切 root.contentItem
// （z 序靠 contentItem 声明顺序：地图之上、安全条/设置页/对话框之下），
// x/y 命令式管理（拖拽/归位动画直接写值，不与绑定打架），停靠态宽高绑定
// parent 尺寸。本契约锚定状态机骨架与安全守卫，防重构时静默丢失。
void TestMapQml::videoFloatContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 三态属性：悬浮 / 归位动画中 / 投放区高亮 ----
    QVERIFY(source.contains(QStringLiteral("property bool videoFloating: false")));
    QVERIFY(source.contains(QStringLiteral("property bool videoDocking: false")));
    QVERIFY(source.contains(QStringLiteral("property bool videoDragOverDock: false")));

    // ---- 三个挂载点：悬浮 root.contentItem / 互换 leftPanel /
    //      停靠右栏第一行的视频宿主（2026-12-14 起经 rightTopArea.videoHost
    //      alias 暴露——内部 id 跨组件不可见）----
    QVERIFY(source.contains(
        QStringLiteral("parent: (videoFloating || videoDocking) ? root.contentItem")));
    QVERIFY(source.contains(
        QStringLiteral(": contentSwapped ? leftPanel : rightTopArea.videoHost")));
    // 悬浮态自由几何（floatW/H），停靠态宽高绑定 parent 随布局伸缩
    // 2026-12-14 第七批：几何/拖拽/动画随视频舞台迁入 components/VideoStage.qml，
    // 换父与窗口缩放钳位接线仍留在 main.qml。
    const QString stage = qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"));
    QVERIFY2(!stage.isEmpty(), "VideoStage.qml must be available to the test");
    QVERIFY(stage.contains(
        QStringLiteral("width: (videoFloating || videoDocking) ? floatW : parent.width")));
    QVERIFY(stage.contains(QStringLiteral("property real floatW: 480")));

    // ---- 拖拽链路：阈值起拖（触摸 16 / 鼠标 8）→ 悬浮跟随 → 松手判定 ----
    QVERIFY(stage.contains(QStringLiteral("id: videoDragArea")));
    // 互换态拖拽关闭 + 归位动画期不可再抓取
    QVERIFY(stage.contains(
        QStringLiteral("enabled: !contentSwapped && !videoDocking")));
    QVERIFY(stage.contains(
        QStringLiteral("if (d > (touchMode ? 16 : 8)) videoContainer.undockVideo()")));
    QVERIFY(stage.contains(QStringLiteral("function undockVideo()")));
    QVERIFY(stage.contains(QStringLiteral("function clampFloatPos()")));
    QVERIFY(stage.contains(QStringLiteral("function centerInRect(item)")));
    QVERIFY(stage.contains(QStringLiteral("function finishDrop()")));
    // 松手判定目标：画面中心落进右栏 → 回停靠（右栏经 dropZone 注入）
    QVERIFY(stage.contains(
        QStringLiteral("if (centerInRect(dropZone)) { dockBack(); return }")));

    // ---- 回停靠动画：240ms OutCubic（项目动效档；减少动效档瞬时），
    //      动画结束才换父归位 ----
    QVERIFY(stage.contains(QStringLiteral("id: dockBackAnim")));
    QVERIFY(stage.contains(
        QStringLiteral("duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic")));

    // ---- 安全守卫：互换/地图全屏前先瞬时归位（悬浮面板不得盖住左上角
    // 全屏安全条的解锁按钮），两处守卫（互换 + 全屏）缺一不可 ----
    // 视频舞台实例经 videoStage 注入（main.qml 的 videoContainer id 跨组件不可见）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
            .count(QStringLiteral("videoStage.dockNow()")) == 2);
    QVERIFY(stage.contains(QStringLiteral("function dockNow()")));

    // ---- 投放区高亮：拖拽悬停右栏点亮，提示"松手回停靠"
    //      （2026-12-14：高亮随右栏第一行迁入 components/RightTopArea.qml，
    //       状态经 host 读取）----
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/RightTopArea.qml"))
            .contains(QStringLiteral("visible: host ? host.videoDragOverDock : false")));
    QVERIFY(source.contains(QStringLiteral("松手回停靠"))
            || qmlSource(QStringLiteral(":/qml/components/RightTopArea.qml"))
                   .contains(QStringLiteral("松手回停靠")));

    // ---- 窗口缩放跟随钳位：悬浮面板不留在可视范围外 ----
    QVERIFY(source.contains(
        QStringLiteral("onWidthChanged: if (videoFloating) videoContainer.clampFloatPos()")));
    QVERIFY(source.contains(
        QStringLiteral("onHeightChanged: if (videoFloating) videoContainer.clampFloatPos()")));
    QVERIFY(stage.contains(QStringLiteral("Math.min(floatW, host.width)")));

    // ---- 悬浮窗口自由缩放（2026-12-28 用户需求）----
    // 六向手柄（四边中点 + 底部两角），宽高各自独立调节、不锁画幅比；
    // 画面仍 PreserveAspectFit 等比留黑边，最小尺寸与窗口边界钳制。
    // 顶部两角不放手柄：让位左上预设与右上质量/录像 chip，chip 声明在
    // 手柄之后优先拿点击。
    QVERIFY(stage.contains(QStringLiteral("id: resizeHandles")));
    QVERIFY(stage.contains(
        QStringLiteral("visible: videoFloating && !videoDocking && !videoCollapsed")));
    QVERIFY(stage.contains(
        QStringLiteral("function resizeFloat(edges, dx, dy, sx, sy, sw, sh)")));
    QVERIFY(stage.contains(QStringLiteral("readonly property real minFloatW:")));
    QVERIFY(stage.contains(QStringLiteral("readonly property real minFloatH:")));
    QVERIFY(stage.contains(QStringLiteral("videoContainer.resizeFloat(edges")));
    QVERIFY(stage.contains(QStringLiteral("fillMode: Image.PreserveAspectFit")));
    QVERIFY(stage.contains(QStringLiteral("{ edges: \"sw\", isCorner: true  }")));
    QVERIFY(stage.contains(QStringLiteral("{ edges: \"se\", isCorner: true  }")));
    QVERIFY2(!stage.contains(QStringLiteral("{ edges: \"nw\"")),
             "top-left corner must stay free for preset chip");
    QVERIFY2(!stage.contains(QStringLiteral("{ edges: \"ne\"")),
             "top-right corner must stay free for quality chip");
}

// P2 双主题 + 柔雾第三主题：Theme 单例运行时验证。
// 文本契约测试抓不住运行时错误——Behavior on QtObject 属性是否可挂、
// _tok() 里 Qt.color() 对十六进制字符串的解析、themeProgress 动画期间
// 绑定重求值，这些只有真实例化才知道。用最小探针（QtObject，不依赖
// 窗口系统，测试进程是 QCoreApplication）一次验证四件事：
//   1. Theme 单例经 qmldir import 正确实例化；
//   2. setPalette(1) 切浅色后 token 走向浅色板（_tok 求值正确）；
//   3. setPalette(2) 切柔雾后归深色类（isDark 立即翻转）且 token 到柔雾板；
//   4. 切换本身不产生加载/绑定错误（Behavior/动画链路完好）。
void TestMapQml::themeSingletonLoadsAndSwitches()
{
    QQmlEngine engine;

    // 探针：深色板取值 → 切浅色 → 等动画到浅色板 → 切柔雾 → 柔雾板取值。
    // bgDeep 深板 #0b0d10（QGC 调色板 2026-11-05）/ 浅板 #E7E1D5 / 柔雾板
    // #292C3C——三值必须都取到且互不相同。换板时只允许改这里的深板期望值，
    // 不要放宽成"任意值"（该断言的价值是锁住"三板确实是三套色"）。
    const char *probe =
        "import QtQml 2.12\n"
        "import \"components\"\n"
        "QtObject {\n"
        "  property color darkBg: Theme.bgDeep\n"
        "  property color lightBg: Theme.bgDeep\n"
        "  property color frappeBg: Theme.bgDeep\n"
        "  property bool switched: false\n"
        "  property bool frappeIsDark: false\n"
        "  function goFrappe() {\n"
        "    Theme.setPalette(2)\n"
        "    frappeIsDark = Theme.isDark\n"
        "  }\n"
        "  Component.onCompleted: {\n"
        "    switched = Theme.isDark\n"
        "    darkBg = Theme.bgDeep\n"
        "    Theme.setPalette(1)\n"
        "  }\n"
        "}\n";

    QQmlComponent component(&engine);
    component.setData(QByteArray(probe), QUrl(QStringLiteral("qrc:/qml/theme-probe.qml")));
    QVERIFY2(component.isReady(),
             qPrintable(component.errorString()));

    QStringList errors;
    QObject::connect(&engine, &QQmlEngine::warnings,
                     [&errors](const QList<QQmlError> &list) {
        for (const QQmlError &e : list)
            errors << QStringLiteral("line %1: %2").arg(e.line()).arg(e.toString());
    });

    QObject *obj = component.create();
    QVERIFY2(obj != nullptr, qPrintable(errors.join(QStringLiteral("\n"))));

    // 切换前的深色板快照（onCompleted 同步段，首启短路直接落值）
    const QColor darkBg = obj->property("darkBg").value<QColor>();
    const bool switched = obj->property("switched").toBool();
    QVERIFY2(switched, "Theme.isDark must default to true (dark)");
    QVERIFY2(darkBg == QColor(QStringLiteral("#0b0d10")),
             qPrintable(QStringLiteral("dark bgDeep expected #0b0d10, got %1")
                           .arg(darkBg.name())));

    // 切换后 lightBg 仍绑定 Theme.bgDeep——等 Behavior 动画（240ms）走完
    // 必须到达浅色板值（QTRY_ 内部驱动事件循环，动画得以推进）
    QTRY_COMPARE(obj->property("lightBg").value<QColor>(),
                 QColor(QStringLiteral("#E7E1D5")));
    QVERIFY2(darkBg != obj->property("lightBg").value<QColor>(),
             "theme switch must change token values");

    // 柔雾第三主题：动画结束后再切（时序确定），isDark 立即归深色类，
    // token 经 240ms 过渡到柔雾板值
    QMetaObject::invokeMethod(obj, "goFrappe");
    QVERIFY2(obj->property("frappeIsDark").toBool(),
             "frappe palette must classify as dark (isDark true)");
    QTRY_COMPARE(obj->property("frappeBg").value<QColor>(),
                 QColor(QStringLiteral("#292C3C")));

    QVERIFY2(errors.isEmpty(),
             qPrintable(QStringLiteral("Theme probe must load without binding "
                                      "warnings:\n%1").arg(errors.join(
                                          QStringLiteral("\n")))));

    delete obj;
}

// P4 系统设置页：QGC 风格设置中心接线契约。
// 覆盖四条链路：
//   1. 入口：右栏标题行系统组「设置」→ 全窗覆盖页；
//   2. 信息架构：五个分类（通用/地图/图传/数传链路/关于）；
//   3. 持久化单一真相：设置页写 appSettings（store 注入），不另起出口；
//   4. 即时生效：主题/触摸模式/底图/端口四类设置的应用链路。
// 同时守护两个容易回退的设计决策：
//   - 运行态（satelliteMode）经信号由 main.qml 修改，设置页不直写；
//   - 视野记忆有防抖 Timer（逐帧写 QSettings 会拖垮拖动帧率）。
void TestMapQml::settingsVisualDeAiContractIsPresent()
{
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    const QString storeSrc = qmlSource(QStringLiteral(":/qml/stores/Store.qml"));
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    const QString aboutPage = qmlSource(
        QStringLiteral(":/qml/components/SettingsAboutPage.qml"));
    const QString qmldir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY(!page.isEmpty() && !aboutPage.isEmpty());

    // 1. 选中态对比度与 QGC 深色默认：柔雾降为可选低刺激档，选中统一 accent 族
    QVERIFY(storeSrc.contains(QStringLiteral("property int themeMode: 0")));
    QVERIFY(!page.contains(QStringLiteral("checkedColor: Theme.accentDeep")));
    QVERIFY(qmldir.contains(QStringLiteral("ThemeSegmented 1.0 ThemeSegmented.qml")));
    const QString segSrc = qmlSource(
        QStringLiteral(":/qml/components/ThemeSegmented.qml"));
    QVERIFY2(!segSrc.isEmpty(), "ThemeSegmented.qml must be embedded");
    QVERIFY(segSrc.contains(QStringLiteral("Theme.accent")));
    QVERIFY(segSrc.contains(QStringLiteral("Theme.accentForeground")));
    QVERIFY(segSrc.contains(QStringLiteral("font.bold: false")));

    {
        QQmlEngine engine;
        const char *probe =
            "import QtQml 2.12\n"
            "import \"components\"\n"
            "QtObject {\n"
            "  property color selBg: Theme.accent\n"
            "  property color selFg: Theme.accentForeground\n"
            "  property color trackBg: Theme.fieldBg\n"
            "  function selectTheme(i) { Theme.reduceMotion = true; Theme.setPalette(i) }\n"
            "}\n";
        QQmlComponent c(&engine);
        c.setData(QByteArray(probe), QUrl(QStringLiteral("qrc:/qml/sel-contrast-probe.qml")));
        QVERIFY2(c.isReady(), qPrintable(c.errorString()));
        QScopedPointer<QObject> obj(c.create());
        QVERIFY(obj != nullptr);
        auto lum = [](const QColor &col) {
            auto chan = [](qreal v) {
                return v <= 0.03928 ? v / 12.92 : qPow((v + 0.055) / 1.055, 2.4);
            };
            return 0.2126 * chan(col.redF()) + 0.7152 * chan(col.greenF())
                 + 0.0722 * chan(col.blueF());
        };
        auto contrast = [&](const QColor &a, const QColor &b) {
            const qreal l1 = lum(a), l2 = lum(b);
            return (qMax(l1, l2) + 0.05) / (qMin(l1, l2) + 0.05);
        };
        for (int i = 0; i < 3; ++i) {
            QMetaObject::invokeMethod(obj.data(), "selectTheme",
                                      Qt::DirectConnection,
                                      QGenericArgument("int", &i));
            const QColor bg = obj->property("selBg").value<QColor>();
            const QColor fg = obj->property("selFg").value<QColor>();
            const QColor track = obj->property("trackBg").value<QColor>();
            QVERIFY2(contrast(bg, fg) >= 4.5,
                     qPrintable(QStringLiteral("palette %1 selected fg/bg contrast %2 < 4.5")
                                .arg(i).arg(contrast(bg, fg))));
            QVERIFY2(contrast(bg, track) >= 2.0,
                     qPrintable(QStringLiteral("palette %1 selected/track contrast %2 < 2.0")
                                .arg(i).arg(contrast(bg, track))));
        }
    }

    // 2. 表单控件类型：布尔走 ThemeCheckBox，多选一走 ThemeSegmented，5 档分辨率走下拉
    QVERIFY(page.count(QStringLiteral("ThemeCheckBox {")) >= 5);
    QVERIFY(page.count(QStringLiteral("ThemeSegmented {")) >= 7);
    QVERIFY(!page.contains(QStringLiteral("baseColor: Theme.border")));
    QVERIFY(page.contains(QStringLiteral("id: windowResolutionBox")));
    QVERIFY(page.contains(QStringLiteral("store.windowResolution = index")));
    QVERIFY(page.contains(QStringLiteral("checked: store.rememberMapView")));
    QVERIFY(page.contains(QStringLiteral("store.rememberMapView = checked")));
    QVERIFY(page.contains(QStringLiteral("checked: store.rememberLastView")));
    QVERIFY(page.contains(QStringLiteral("store.rememberLastView = checked")));
    QVERIFY(page.contains(QStringLiteral("store.reduceMotion = checked")));
    QVERIFY(page.contains(QStringLiteral("store.showBatteryBars = checked")));

    // 3. 骨架：无“最近”胶囊条、无侧栏副标题双行、无选中卡片描边、无顶栏重复副标题
    QVERIFY(!page.contains(QStringLiteral("id: recentCategoryRow")));
    QVERIFY(!page.contains(QStringLiteral("text: modelData.desc")));
    QVERIFY(!page.contains(QStringLiteral("border.width: ListView.isCurrentItem ? 1 : 0")));
    QVERIFY(!page.contains(QStringLiteral("root.categories[categoryList.currentIndex].desc")));
    QVERIFY(page.contains(QStringLiteral("color: ListView.isCurrentItem ? Theme.selection")));
    QVERIFY(page.contains(QStringLiteral("id: autoSaveHint")));
    QVERIFY(page.contains(QStringLiteral("修改自动保存")));
    QVERIFY(page.contains(QStringLiteral("id: settingsSearchField")));
    QVERIFY(page.contains(QStringLiteral("backButton.mapToItem(null, backButton.width, 0).x")));
    // 宽屏不再一刀切 640 窄列，通用页宽屏双列网格
    QVERIFY(!page.contains(QStringLiteral("Math.round(640 * Theme.screenScale)")));
    QVERIFY(page.contains(QStringLiteral("id: generalGrid")));
    QVERIFY(page.contains(QStringLiteral("currentIndex: categoryList.currentIndex")));

    // 4. 文案：可见字符串无“持久化/S 键已移除/像素约束/公式定义/环境变量优先级”
    QVERIFY(!page.contains(QStringLiteral("S 键已移除")));
    const QRegularExpression strRx(QStringLiteral("\"([^\"\\n]*)\""));
    QRegularExpressionMatchIterator it = strRx.globalMatch(page);
    while (it.hasNext()) {
        const QString s = it.next().captured(1);
        QVERIFY2(!s.contains(QStringLiteral("持久化"))
                 && !s.contains(QStringLiteral("px"))
                 && !s.contains(QStringLiteral(" = ")),
                 qPrintable(QStringLiteral("verbose/dev string leaked: %1").arg(s)));
    }

    // 5. 去重与信息架构：快捷键并入关于、砍低光组合与场景预设入口（防复活）
    QVERIFY(!page.contains(QStringLiteral("{ key: \"shortcut\"")));
    QVERIFY(!page.contains(QStringLiteral("text: \"场景预设\"")));
    QVERIFY(!page.contains(QStringLiteral("text: \"低光模式\"")));
    QVERIFY(!page.contains(QStringLiteral("function toggleLowLightMode()")));
    QVERIFY(!mainSrc.contains(QStringLiteral("function applyScenePreset(key)")));
    QVERIFY(aboutPage.contains(QStringLiteral("SettingsShortcutPage {")));
    QVERIFY(aboutPage.contains(QStringLiteral("id: shortcutPage")));
    QVERIFY(aboutPage.contains(QStringLiteral("id: aboutViewSwitch")));
    QVERIFY(page.contains(QStringLiteral("group: \"常规\"")));
    QVERIFY(page.contains(QStringLiteral("group: \"工具与诊断\"")));
    QVERIFY(page.contains(QStringLiteral("categoryKey === \"shortcut\"")));
}

void TestMapQml::settingsPageContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString page = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // ---- 入口与挂载 ----
    // 设置入口（2026-10-16 迁顶栏 QGC 风格图标按钮）：tooltip 承载名称；
    // 按钮实例随 S-43 迁入 TopBar，经 settingsRequested 信号回主界面
    const QString topBarSrc = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");
    QVERIFY(topBarSrc.contains(QStringLiteral("toolTip: \"设置\"")));
    QVERIFY(source.contains(QStringLiteral("onSettingsRequested: settingsPage.openPage()")));
    QVERIFY(source.contains(QStringLiteral("SettingsPage {")));
    QVERIFY(source.contains(QStringLiteral("store: appSettings")));
    QVERIFY(source.contains(QStringLiteral("onBackRequested: settingsPage.visible = false")));

    // ---- 持久化键（stores/Store.qml 与设置页共用，2026-12-16 B1 迁入）----
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property int touchModeOverride: -1")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property bool mapSatellite: false")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property bool rememberMapView: true")));
    // mavlinkUdpPortsJson 已随恒单机化删除（2026-11-12）：UDP 端口集
    // 由 main.cpp 启动建好常驻，设置页不再增删 UDP 链路
    QVERIFY2(!source.contains(QStringLiteral("mavlinkUdpPortsJson")),
             "mavlinkUdpPortsJson must stay removed (single-uav)");
    // 串口链路持久化键（2026-10-22）：传输方式/端口名/波特率
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property string mavlinkTransport: \"udp\"")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property string mavlinkSerialName: \"\"")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property int mavlinkBaud: 57600")));
    QVERIFY(page.contains(QStringLiteral("store.themeMode")));
    QVERIFY(page.contains(QStringLiteral("store.touchModeOverride")));
    QVERIFY(page.contains(QStringLiteral("store.rememberMapView")));
    QVERIFY(page.contains(QStringLiteral("store.mavlinkSerialName")));
    QVERIFY(page.contains(QStringLiteral("store.mavlinkBaud")));
    // 视频设置与视频对话框共用同一组键（单一真相，不允许第二出口）
    QVERIFY(page.contains(QStringLiteral("store.videoLastUrl")));
    QVERIFY(page.contains(QStringLiteral("store.videoLastTransport")));
    // 图传预设：数据/落盘归 appSettings（stores/Store.qml 单一真相），
    // 设置页只做管理 UI（声明随 B1 迁移改读 Store.qml）
    const QString presetStoreSrc = qmlSource(
        QStringLiteral(":/qml/stores/Store.qml"));
    QVERIFY2(!presetStoreSrc.isEmpty(), "Store.qml must be available to the test");
    QVERIFY(presetStoreSrc.contains(QStringLiteral("property string videoPresetsJson")));
    QVERIFY(source.contains(QStringLiteral("videoPresetDefaults")));
    QVERIFY(source.contains(QStringLiteral("function videoPresets()")));
    QVERIFY(source.contains(QStringLiteral("function saveVideoPresets(list)")));
    QVERIFY(source.contains(QStringLiteral("videoPresets: root.videoPresets()")));
    QVERIFY(source.contains(QStringLiteral("saveVideoPresets: root.saveVideoPresets")));
    QVERIFY(page.contains(QStringLiteral("id: videoPresetBox")));
    QVERIFY(page.contains(QStringLiteral("property var saveVideoPresets: null")));

    // ---- 即时生效链路 ----
    // 主题：跟随系统档读 systemTheme 探测（与启动逻辑同语义）
    QVERIFY(page.contains(QStringLiteral("function applyThemeMode(mode)")));
    QVERIFY(page.contains(QStringLiteral("systemTheme.appUsesDarkTheme")));
    // 触摸模式覆盖进 touchMode 判定（自动档保持原逻辑）
    QVERIFY(source.contains(
        QStringLiteral("appSettings.touchModeOverride === 1")));
    // 底图：运行态经信号由 main.qml 修改（设置页不直写运行态）+
    // onMapSourceChanged 落盘（2026-11-05 QGC 式多源：mapSource 字符串）
    QVERIFY(page.contains(
        QStringLiteral("setMapSourceRequested(string source)")));
    // 图源三种下拉（2026-11-16 用户决策）：六药丸 modelData.value 链路
    // 已退役，经 providers[currentIndex] 拼"源_当前图层"发同一信号
    QVERIFY(page.contains(
        QStringLiteral("setMapSourceRequested(providers[currentIndex]")));
    QVERIFY2(!page.contains(QStringLiteral("setMapSourceRequested(modelData.value)")),
             "six flat source chips must stay removed (2026-11-16)");
    QVERIFY(source.contains(
        QStringLiteral("onSetMapSourceRequested: root.switchMapSource(source)")));
    QVERIFY(source.contains(QStringLiteral("function switchMapSource(src)")));
    QVERIFY(source.contains(QStringLiteral("onMapSourceChanged: {")));
    QVERIFY(source.contains(
        QStringLiteral("appSettings.mapSource = mapSource")));
    // 添加 UDP 链路入口已随恒单机化删除（2026-11-12）：单 UDP 常驻 +
    // 串口并存，设置页不再增删 UDP 链路
    QVERIFY2(!page.contains(QStringLiteral("linkManager.addUdpLink")),
             "add-UDP entry must stay removed (single-uav)");
    // 串口链路（2026-10-22；2026-10-26 路线 B 多链路改并存建链）：
    // startSerialLink 应用 + 打开失败反馈 + 编译形态降级
    //（serialAvailable 决定串口档是否显示）
    QVERIFY(page.contains(QStringLiteral("linkManager.startSerialLink(name, baud)")));
    QVERIFY(page.contains(QStringLiteral("linkManager.serialAvailable")));
    QVERIFY(page.contains(QStringLiteral("串口打开失败")));
    QVERIFY(page.contains(QStringLiteral("store.mavlinkTransport = \"serial\"")));
    // 自动识别开关（2026-10-22）：BND-2 惯例（checked 只读绑定 store +
    // onToggled 写 store 与运行态）+ 启动即应用
    QVERIFY(page.contains(QStringLiteral("自动识别 USB 飞控")));
    QVERIFY(page.contains(QStringLiteral("checked: store.mavlinkAutoConnect")));
    QVERIFY(source.contains(QStringLiteral("appSettings.mavlinkAutoConnect")));
    // 来源白名单（2026-10-29 评审【中】项）：设置页 UI + C++ 归一返回
    // 有效集 + 持久化；main.qml 启动恢复套用全部 UDP 链路
    QVERIFY(page.contains(QStringLiteral("linkManager.setUdpSourceWhitelist(tokens)")));
    QVERIFY(page.contains(QStringLiteral("store.mavlinkSourceWhitelistJson")));
    QVERIFY(source.contains(QStringLiteral("appSettings.mavlinkSourceWhitelistJson")));
    QVERIFY(source.contains(
        QStringLiteral("linkManager.setUdpSourceWhitelist(whitelist.map(String))")));
    // 串口恢复失败只告警（2026-10-26 路线 B 多链路：UDP 链路常驻，
    // 原"回退重开 UDP"分支退役，无链路风险消失）
    QVERIFY(source.contains(
        QStringLiteral("serial restore failed, keep UDP listen")));
    // 串口挂起选择（2026-10-23 审查 D-2）：重枚举同步以挂起为基准 +
    // 应用成功清挂起回落 store
    QVERIFY(page.contains(QStringLiteral("property string pendingSerialName")));
    QVERIFY(page.contains(QStringLiteral("linkSection.pendingSerialName = \"\"")));

    // ---- 视野记忆：防抖落盘 + 启动恢复 + zoom 钳制 ----
    QVERIFY(source.contains(QStringLiteral("id: mapViewSaveTimer")));
    QVERIFY(source.contains(QStringLiteral("appSettings.savedMapZoom")));
    QVERIFY(source.contains(QStringLiteral("Math.max(3, Math.min(18, appSettings.savedMapZoom))")));

    // ---- 分类信息架构（QGC 惯例：按用户意图划分，无确定/应用按钮）----
    QVERIFY(page.contains(QStringLiteral("{ key: \"general\", name: \"通用\"")));
    QVERIFY(page.contains(QStringLiteral("{ key: \"map\",     name: \"地图\"")));
    QVERIFY(page.contains(QStringLiteral("{ key: \"video\",   name: \"图传\"")));
    QVERIFY(page.contains(QStringLiteral("{ key: \"link\",    name: \"数传链路\"")));
    QVERIFY(page.contains(QStringLiteral("{ key: \"about\",   name: \"关于\"")));
    // 缓存自愈入口复用 TileDownloader（与离线包对话框同一实例）
    QVERIFY(page.contains(QStringLiteral("tileDownloader.clearTileCache()")));
    QVERIFY(page.contains(QStringLiteral("tileDownloader.refreshCacheSize()")));
    QVERIFY(page.contains(QStringLiteral("tileDownloader.cacheSizeMb")));
    // 离线包入口走跨文件信号（对话框本体在 main.qml）
    QVERIFY(page.contains(QStringLiteral("signal requestOfflinePack()")));
    QVERIFY(source.contains(QStringLiteral("onRequestOfflinePack:")));

    // ---- 详情页模块显示偏好（P-distill 迁移模块的可见性开关；
    // showFleetSection 已退役——2026-10-20 设计图详情定稿；
    // showEkfMatrix 已退役——2026-11-13 飞控核心卡迁设置页「飞控信息」，
    // EKF 矩阵随迁并恒显示，详情页不再有该模块可关）----
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property bool showBatteryBars: true")));
    QVERIFY(page.contains(QStringLiteral("showBatteryBars")));
    // 偏好与既有门控 AND（不是替换）：电池条保 ≥2 电池门控
    QVERIFY2(!source.contains(QStringLiteral("property bool showEkfMatrix")),
             "EKF matrix display pref must stay retired (moved to settings)");
    // 电池条可见性接线随 B2 迁入 views/PowerPage.qml（2026-12-16）
    const QString b2PowerSrc = qmlSource(QStringLiteral(":/qml/views/PowerPage.qml"));
    QVERIFY2(!b2PowerSrc.isEmpty(), "PowerPage.qml must be available to the test");
    QVERIFY(b2PowerSrc.contains(QStringLiteral("visible: showBatteryBars")));
    QVERIFY2(!page.contains(QStringLiteral("showEkfMatrix")),
             "settings page must not expose retired EKF matrix pref");
    QVERIFY2(!source.contains(QStringLiteral("property bool showFleetSection")),
             "fleet-section display pref must stay retired");

    // ---- 飞控信息分类（2026-11-13 详情「飞控核心」卡迁入设置页）----
    QVERIFY(page.contains(QStringLiteral("key: \"fcInfo\"")));
    QVERIFY(page.contains(QStringLiteral("name: \"飞控信息\"")));
    QVERIFY(page.contains(QStringLiteral("HealthMatrix {")));
    QVERIFY(page.contains(QStringLiteral("cells: root.ekfCells")));
    // 位定义单一真相在 main.qml（注入到设置页），不在设置页复制第二份
    QVERIFY(source.contains(QStringLiteral("ekfCells: root.ekfCellDefs")));
    QVERIFY2(!page.contains(QStringLiteral("property var ekfCellDefs")),
             "EKF bit table must stay single-sourced in main.qml");
}

// P4 系统设置页：stub 依赖真实例化。
// SettingsPage 依赖七个名字（appSettings/tileDownloader/videoStream/
// linkManager/compassCal/missionFile/systemTheme），组件文件内的非限定名只走
// 上下文链（看不到实例化处的 id）——所以 stub 必须注册为 context
// property。做法：第一阶段用纯 QML QtObject 建 stub 树（形态对齐
// main.cpp 的注册：属性 → property；Q_INVOKABLE → property var 函数；
// Qt.labs.settings 的运行时形态就是普通动态属性 QtObject），C++ 侧
// findChild(objectName) 逐个 setContextProperty；第二阶段加载探针，
// 真实例化 SettingsPage。
// 验证四条运行时链路（文本契约覆盖不了）：
//   1. 实例化零绑定警告（所有绑定在创建期完成求值）；
//   2. openPage() → visible=true 且 refreshCacheSize() 经 stub 拿到值；
//   3. applyThemeMode 四档：写 store + Theme.setPalette 正确联动
//      （含跟随系统与柔雾归深色类）；
//   4. setSatelliteModeRequested 信号签名与载荷正确。
void TestMapQml::settingsPageLoadsAndApplies()
{
    QQmlEngine engine;

    // ---- 第一阶段：stub 树（objectName 供 C++ 侧注册 context property）----
    // cacheSizeMb 固定 42，验证跨对象绑定链（S-37 异步统计）。
    const char *stubQml =
        "import QtQml 2.12\n"
        "QtObject {\n"
        "  property QtObject appSettings: QtObject {\n"
        "    objectName: \"appSettings\"\n"
        "    property int themeMode: -1\n"
        "    property int touchModeOverride: -1\n"
        "    property bool rememberMapView: true\n"
        "    property bool rememberLastView: true\n"
        "    property bool lastContentSwapped: false\n"
        "    property int lastDetailTabIndex: 0\n"
        "    property string mavlinkSourceWhitelistJson: \"\"\n"
        "    property string mavlinkTransport: \"udp\"\n"
        "    property string mavlinkSerialName: \"\"\n"
        "    property int mavlinkBaud: 57600\n"
        "    property bool mavlinkAutoConnect: true\n"
        "    property string videoLastUrl: \"\"\n"
        "    property string videoLastTransport: \"tcp\"\n"
        "    property int dataTextScale: 1\n"
        "    property int uiDensity: 1\n"
        "    property int windowResolution: 0\n"
        "    property real mapWidthRatio: 0.5\n"
        "    property bool reduceMotion: false\n"
        "    property bool showBatteryBars: true\n"
        // 低电告警阈值（2026-11-12 自「机群」分类迁入「通用」）：键名保留
        //（Theme.batteryTier 唯一输入，AGENTS 红线：不迁移）
        "    property int fleetLowBatteryPct: 20\n"
        // 录像容量预算（2026-11-06）：设置页读写，录像器执行
        "    property int videoRecordBudgetMb: 2048\n"
        // 2026-12-03 新增设置项（低光模式 / 告警阈值）
        "    property bool lowLightMode: false\n"
        "    property int lowLightPrevTheme: -1\n"
        "    property bool lowLightPrevReduceMotion: false\n"
        "    property real alarmDescentRateMps: 2.0\n"
        "    property real alarmLowAltM: 15\n"
        "    property int alarmHomeDistM: 0\n"
        // UX-EM-04：声音提示三档（默认仅致命）
        "    property int soundAlerts: 1\n"
        "  }\n"
        "  property QtObject tileDownloader: QtObject {\n"
        "    objectName: \"tileDownloader\"\n"
        "    property bool downloading: false\n"
        "    property string cacheDirectory: \"C:/stub/tiles\"\n"
        "    property int cacheSizeMb: 42\n"
        "    property var refreshCacheSize: function() { }\n"
        "    property var clearTileCache: function() { }\n"
        "  }\n"
        "  property QtObject videoStream: QtObject {\n"
        "    objectName: \"videoStream\"\n"
        "    property bool streaming: false\n"
        "    property string sourceUrl: \"\"\n"
        "    property string statusText: \"stub\"\n"
        "    property string transport: \"tcp\"\n"
        "    property var start: function(u) { }\n"
        "    property var stop: function() { }\n"
        "  }\n"
        // 2026-10-26 路线 B 多链路：stub 换 LinkManager 形态（context
        // property 同名），属性/方法集与 SettingsPage 新绑定一一对应；
        // Q_INVOKABLE 用 property var 函数模拟，Connections 需要显式信号
        "  property QtObject linkManager: QtObject {\n"
        "    objectName: \"linkManager\"\n"
        "    property int linkState: 0\n"
        "    property bool serialAvailable: true\n"
        "    property bool autoConnectEnabled: false\n"
        // 显式信号只保留 linkStatesChanged：autoConnectEnabledChanged 与
        // property 自带 change 信号重名 → QML Duplicate signal name
        "    signal linkStatesChanged()\n"
        "    property var linksSnapshot: function() { return [] }\n"
        "    // 主链路返回 null → availableSerialPorts 走空数组分支\n"
        "    property var primaryLink: function() { return null }\n"
        "    property var availableSerialPorts: function() { return [] }\n"
        "    property var startSerialLink: function(p, b) { return true }\n"
        "    property var removeLink: function(id) { }\n"
        "    property var setUdpSourceWhitelist: function(a) { return [] }\n"
        "    property var restartAll: function() { }\n"
        "  }\n"
        "  property QtObject compassCal: QtObject {\n"
        "    objectName: \"compassCal\"\n"
        "    // 字段集与 SettingsPage 罗盘校准面板的绑定一一对应：\n"
        "    // 探针只验证加载零警告，值取各分支的静默侧\n"
        "    property bool calibrating: false\n"
        "    // 2026-10-26 罗盘校准 R1：待接受态（5=WaitingAccept）——\n"
        "    // 开始/取消按钮按它放行，探针取 0 走静默分支\n"
        "    property int statusCode: 0\n"
        "    property int calStatus: 0\n"
        "    property int progressPct: 0\n"
        "    property double fitness: 0\n"
        "    property string statusText: \"stub\"\n"
        "    property string lastReportText: \"\"\n"
        "    property bool canControl: false\n"
        "    property bool busy: false\n"
        "    property var startCalibration: function() { }\n"
        "    property var acceptCalibration: function() { }\n"
        "    property var cancelCalibration: function() { }\n"
        "  }\n"
        "  property QtObject missionFile: QtObject {\n"
        "    objectName: \"missionFile\"\n"
        "    // 真实实现是 Q_INVOKABLE 方法（main.qml 调 missionsRoot()）\n"
        "    property var missionsRoot: function() { return \"C:/stub/missions\" }\n"
        "  }\n"
        "  property QtObject parameterControl: QtObject {\n"
        "    objectName: \"parameterControl\"\n"
        "    // 2026-10-23 ParamPanel 迁入设置页：探针补参数协议 stub\n"
        "    //（Q_INVOKABLE 用 property var 函数模拟，AGENTS 既定模式）\n"
        "    property int paramCount: 0\n"
        "    property int state: 0\n"       // 供 ParamPanel 的 Connections onStateChanged 连接（property 自带 change signal）
        "    property int bulkState: 0\n"
        "    property int singleState: 0\n"
        "    property int progressReceived: 0\n"
        "    property string statusText: \"stub\"\n"
        "    property bool canControl: false\n"
        "    property var paramList: function(f) { return [] }\n"
        "    property var requestAll: function() { }\n"
        "    property var setParam: function(n, v) { }\n"
        // 参数备份/恢复（2026-11-06 设置页）：Q_INVOKABLE 用函数桩模拟
        "    property int restoreState: 0\n"
        "    property var paramsRoot: function() { return \"C:/stub/params\" }\n"
        "    property var listParamFiles: function() { return [] }\n"
        "    property var exportParams: function(n) { return true }\n"
        "    property var startRestore: function(n) { return false }\n"
        "  }\n"
        "  property QtObject systemTheme: QtObject {\n"
        "    objectName: \"systemTheme\"\n"
        "    property bool appUsesDarkTheme: false\n"   // 跟随系统档 → 应切浅色
        "  }\n"
        // 2026-12-15：SessionPlayer 于 2026-12-14 接管完整回放，设置页
        // 播放器界面直接消费 context property——探针必须补同名 stub，
        // 否则加载报 ReferenceError（与 recorder/playback 同一约定）。
        "  property QtObject sessionPlayer: QtObject {\n"
        "    objectName: \"sessionPlayer\"\n"
        "    property bool open: false\n"
        "    property string sessionName: \"\"\n"
        "    property bool hasVideo: false\n"
        "    property bool hasFrame: false\n"
        "    property bool dataStale: false\n"
        "    property bool videoEnded: false\n"
        "    property int videoStartMs: 0\n"
        "    property int frameId: 0\n"
        "    property string statusText: \"\"\n"
        "    property var currentVehicle: null\n"
        "    property real fps: 0\n"
        "    property bool playing: false\n"
        "    property double positionMs: 0\n"
        "    property double durationMs: 0\n"
        "    property real speed: 1\n"
        // SettingsPage 的进度条用 Connections onPositionChanged 绑定，
        // 信号名必须显式声明（positionMs 自带的是 positionMsChanged）
        "    signal positionChanged()\n"
        "    property var togglePlayPause: function() { }\n"
        "    property var pause: function() { }\n"
        "    property var seekMs: function(v) { }\n"
        "    property var close: function() { }\n"
        "    property var openSession: function(n) { return false }\n"
        "  }\n"
        "}\n";

    QQmlComponent stubComponent(&engine);
    stubComponent.setData(QByteArray(stubQml),
                          QUrl(QStringLiteral("qrc:/qml/settings-stubs.qml")));
    QVERIFY2(stubComponent.isReady(), qPrintable(stubComponent.errorString()));
    // stubs 由本函数持有（顶层 QtObject 无父对象），children 归 QML 管
    QObject *stubs = stubComponent.create();
    QVERIFY2(stubs != nullptr, qPrintable(stubComponent.errorString()));

    const QStringList stubNames = {
        QStringLiteral("appSettings"),   QStringLiteral("tileDownloader"),
        QStringLiteral("videoStream"),   QStringLiteral("linkManager"),
        QStringLiteral("compassCal"),    QStringLiteral("missionFile"),
        QStringLiteral("parameterControl"), QStringLiteral("systemTheme"),
        QStringLiteral("sessionPlayer")
    };
    for (const QString &name : stubNames) {
        QObject *stub = stubs->findChild<QObject *>(name);
        QVERIFY2(stub != nullptr, qPrintable(QStringLiteral("stub %1 missing")
                                                .arg(name)));
        engine.rootContext()->setContextProperty(name.toUtf8().constData(), stub);
    }

    // ---- 第二阶段：探针（真实例化 SettingsPage）----
    // 根必须是 Item：SettingsPage 是 Rectangle（可视化项），
    // QtObject 没有默认子项属性，挂不进去。
    const char *probe =
        "import QtQuick 2.12\n"
        "import \"components\"\n"
        "Item {\n"
        "  id: probe\n"
        "  property bool satelliteSignalArrived: false\n"
        "  property string satelliteSignalPayload: \"\"\n"
        "  property bool themeAfterFollowSystem: false\n"
        "  property bool themeAfterDark: false\n"
        "  property bool themeAfterLight: false\n"
        "  property bool themeAfterFrappe: false\n"
        "  property int pageCacheSizeMb: 0\n"
        "  property bool pageOpened: false\n"
        "  property bool searchControlFound: false\n"
        "  property bool searchNothingFound: false\n"
        "  property string keyAfterShortcutAlias: \"\"\n"
        "  property string keyAfterShortcutSearch: \"\"\n"
        "  SettingsPage {\n"
        "    id: page\n"
        "    store: appSettings\n"
        "    mapSource: \"gaode_road\"\n"
        "    uiScaleValue: 1.0\n"
        "    onSetMapSourceRequested: {\n"
        "      probe.satelliteSignalArrived = true\n"
        "      probe.satelliteSignalPayload = source\n"
        "    }\n"
        "  }\n"
        "  Component.onCompleted: {\n"
        "    page.openPage()\n"
        "    probe.pageOpened = page.visible\n"
        "    probe.pageCacheSizeMb = page.cacheSizeMb\n"
        "    // 跟随系统档：stub 探测 appUsesDarkTheme=false → 应切浅色\n"
        "    page.applyThemeMode(-1)\n"
        "    probe.themeAfterFollowSystem =\n"
        "        (Theme.isDark === false && appSettings.themeMode === -1)\n"
        "    page.applyThemeMode(0)\n"
        "    probe.themeAfterDark =\n"
        "        (Theme.isDark === true && appSettings.themeMode === 0)\n"
        "    page.applyThemeMode(1)\n"
        "    probe.themeAfterLight =\n"
        "        (Theme.isDark === false && appSettings.themeMode === 1)\n"
        "    page.applyThemeMode(2)\n"
        "    probe.themeAfterFrappe =\n"
        "        (Theme.paletteIndex === 2 && Theme.isDark === true\n"
        "         && appSettings.themeMode === 2)\n"
        "    page.setMapSourceRequested(\"bing_sat\")\n"
        "    // U8：控件级搜索——分类元数据没命中时按控件文案定位\n"
        "    page.searchCategories(\"数据字号\")\n"
        "    probe.searchControlFound = page.settingsSearchFound\n"
        "    page.searchCategories(\"不可能存在的选项zz\")\n"
        "    probe.searchNothingFound = !page.settingsSearchFound\n"
        "    page.openPage(\"shortcut\")\n"
        "    probe.keyAfterShortcutAlias = page.currentCategoryKey\n"
        "    page.openPage(\"general\")\n"
        "    page.searchCategories(\"快捷键\")\n"
        "    probe.keyAfterShortcutSearch = page.currentCategoryKey\n"
        "  }\n"
        "}\n";

    QQmlComponent component(&engine);
    component.setData(QByteArray(probe), QUrl(QStringLiteral("qrc:/qml/settings-probe.qml")));
    QVERIFY2(component.isReady(), qPrintable(component.errorString()));

    QStringList errors;
    QObject::connect(&engine, &QQmlEngine::warnings,
                     [&errors](const QList<QQmlError> &list) {
        for (const QQmlError &e : list)
            errors << QStringLiteral("line %1: %2").arg(e.line()).arg(e.toString());
    });

    QObject *obj = component.create();
    QVERIFY2(obj != nullptr, qPrintable(errors.join(QStringLiteral("\n"))));

    // 1. 打开链路：openPage() 置 visible 并经 stub 拿到缓存占用
    QVERIFY2(obj->property("pageOpened").toBool(),
             "openPage() must make the settings page visible");
    QVERIFY2(obj->property("pageCacheSizeMb").toInt() == 42,
             "openPage must refresh cache size via injected tileDownloader");
    // 2. 主题四档：跟随系统（stub 探测=浅色）/ 深色 / 浅色 / 柔雾（归深色类），且写回 store
    QVERIFY2(obj->property("themeAfterFollowSystem").toBool(),
             "applyThemeMode(-1) must follow systemTheme probe (light)");
    QVERIFY2(obj->property("themeAfterDark").toBool(),
             "applyThemeMode(0) must switch to dark and persist mode 0");
    QVERIFY2(obj->property("themeAfterLight").toBool(),
             "applyThemeMode(1) must switch to light and persist mode 1");
    QVERIFY2(obj->property("themeAfterFrappe").toBool(),
             "applyThemeMode(2) must switch to frappe (dark-class) and persist mode 2");
    // 3. 跨文件信号：签名 + 载荷（mapSource 字符串，QGC 式多源）
    QVERIFY2(obj->property("satelliteSignalArrived").toBool(),
             "setMapSourceRequested must be emit-able from outside");
    QVERIFY2(obj->property("satelliteSignalPayload").toString()
                 == QStringLiteral("bing_sat"),
             "mapSource payload must be delivered");
    // 4. U8（2026-12-15）：控件级搜索——"数据字号"不在分类元数据里，
    //    只能靠扫控件文案命中；不存在的词必须如实报"无匹配"
    QVERIFY2(obj->property("searchControlFound").toBool(),
             "control-level search must find 数据字号 inside 通用");
    QVERIFY2(obj->property("searchNothingFound").toBool(),
             "unknown query must report no match");
    // 快捷键并入「关于」后：旧 categoryKey 与「快捷键」搜索仍直达关于分类
    QVERIFY2(obj->property("keyAfterShortcutAlias").toString() == "about",
             "openPage(\"shortcut\") must route to about category");
    QVERIFY2(obj->property("keyAfterShortcutSearch").toString() == "about",
             "searching 快捷键 must route to about category");
    // 5. 全程零 QML 警告（绑定错误/未定义引用都会在这里现形）
    QVERIFY2(errors.isEmpty(),
             qPrintable(QStringLiteral("SettingsPage probe must load without "
                                      "binding warnings:\n%1").arg(errors.join(
                                          QStringLiteral("\n")))));

    delete obj;
    delete stubs;
}

// ARCH-02：新增组件的运行时探针。
// 文本断言只能证明"源码里有某行"，这里真实例化 ConnectionCenter /
// OnboardingWizard，验证属性默认值、跨文件信号与 QML 方法确实存在——
// 这是"契约测试运行时化"的第一步：后续拆分 main.qml 时，新组件优先用
// 本类探针守护，不再为每个内部行加文本断言。
void TestMapQml::newComponentsRuntimeProbe()
{
    QQmlEngine engine;
    QStringList warnings;
    QObject::connect(&engine, &QQmlEngine::warnings,
                     [&warnings](const QList<QQmlError> &list) {
        for (const QQmlError &e : list)
            warnings << QStringLiteral("line %1: %2").arg(e.line()).arg(e.toString());
    });

    auto load = [&engine](const QString &url) -> QObject * {
        QQmlComponent component(&engine, QUrl(url));
        if (component.isError()) {
            qWarning() << component.errors();
            return nullptr;
        }
        return component.create();
    };

    QScopedPointer<QObject> center(
        load(QStringLiteral("qrc:/qml/components/ConnectionCenter.qml")));
    QVERIFY2(center, "ConnectionCenter must instantiate");
    QCOMPARE(center->property("step").toInt(), 0);
    QCOMPARE(center->property("failedStep").toInt(), 0);
    QVERIFY(center->metaObject()->indexOfSignal("connectAllRequested()") >= 0);
    QVERIFY(center->metaObject()->indexOfSignal("settingsRequested(QString)") >= 0);
    QVERIFY(center->metaObject()->indexOfMethod("openCenter()") >= 0);
    // 失败高亮的判据是 step/failedStep 的 property（QML 绑定消费）
    QVERIFY(center->setProperty("failedStep", 2));
    QCOMPARE(center->property("failedStep").toInt(), 2);

    QScopedPointer<QObject> wizard(
        load(QStringLiteral("qrc:/qml/components/OnboardingWizard.qml")));
    QVERIFY2(wizard, "OnboardingWizard must instantiate");
    QCOMPARE(wizard->property("step").toInt(), 1);
    QVERIFY(wizard->metaObject()->indexOfSignal("testVideoRequested(QString)") >= 0);
    QVERIFY(wizard->metaObject()->indexOfSignal("finished(QString,QString)") >= 0);
    QVERIFY(wizard->metaObject()->indexOfSignal("skipped()") >= 0);
    QVERIFY(wizard->metaObject()->indexOfMethod("openWizard()") >= 0);
    QVERIFY(wizard->metaObject()->indexOfMethod("canNext()") >= 0);

    // ---- 2026-12-03 新组件：读数闪 / 统计卡 / 统计行 ----
    // 文本断言只能证明源码里有某行；这里真实例化，验证方法可调用、
    // 属性默认值正确、且加载期零绑定警告（跨 Theme 单例的绑定在这里裁决）。
    QScopedPointer<QObject> flash(
        load(QStringLiteral("qrc:/qml/components/ValueFlash.qml")));
    QVERIFY2(flash, "ValueFlash must instantiate");
    QCOMPARE(flash->property("flashCount").toInt(), 0);
    QCOMPARE(flash->property("flashDuration").toInt(), 120);
    QVERIFY(QMetaObject::invokeMethod(flash.data(), "flash",
                                      Q_ARG(QVariant, QVariant())));
    QCOMPARE(flash->property("flashCount").toInt(), 1);

    QScopedPointer<QObject> card(
        load(QStringLiteral("qrc:/qml/components/StatCard.qml")));
    QVERIFY2(card, "StatCard must instantiate");
    QCOMPARE(card->property("title").toString(), QString());
    QCOMPARE(card->property("headerRightMono").toBool(), true);

    QScopedPointer<QObject> row(
        load(QStringLiteral("qrc:/qml/components/StatRow.qml")));
    QVERIFY2(row, "StatRow must instantiate");
    QCOMPARE(row->property("value").toString(), QStringLiteral("—"));

    // 电池/GPS 徽章：默认值 + 跨档/星数变化只改状态不抛异常
    //（闪层由内部 ValueFlash 承担，这里验证 handler 链在真实属性变化下不报错）
    QScopedPointer<QObject> battery(
        load(QStringLiteral("qrc:/qml/components/BatteryBadge.qml")));
    QVERIFY2(battery, "BatteryBadge must instantiate");
    QCOMPARE(battery->property("lowPct").toInt(), 20);
    QVERIFY(battery->setProperty("valid", true));
    QVERIFY(battery->setProperty("remaining", 60));
    QVERIFY(battery->setProperty("remaining", 40));   // 高档→中档
    QVERIFY(battery->setProperty("remaining", 10));   // 中档→低档
    QCOMPARE(battery->property("lastTier").toInt(), 0);

    QScopedPointer<QObject> gpsBadge(
        load(QStringLiteral("qrc:/qml/components/GpsStatusBadge.qml")));
    QVERIFY2(gpsBadge, "GpsStatusBadge must instantiate");
    QCOMPARE(gpsBadge->property("fixLabel").toString(), QStringLiteral("无数据"));
    QVERIFY(gpsBadge->setProperty("valid", true));
    QVERIFY(gpsBadge->setProperty("fixType", 3));
    QCOMPARE(gpsBadge->property("fixLabel").toString(), QStringLiteral("3D"));
    QVERIFY(gpsBadge->setProperty("satellites", 12));
    QVERIFY(gpsBadge->setProperty("satellites", 6));   // 骤降 6 颗
    QCOMPARE(gpsBadge->property("lastSatellites").toInt(), 6);

    // ---- VideoStage 悬浮缩放运行时探针（2026-12-28）----
    // 真实例化悬浮态舞台：六向手柄绑定零警告，resizeFloat 宽高独立、
    // 固定对边/对角、最小尺寸与窗口边界钳制均按预期生效。
    QQmlComponent stageProbe(&engine);
    stageProbe.setData(QByteArrayLiteral(R"(
        import QtQuick 2.12
        import "components"
        Item {
            id: rootProbe
            width: 1280; height: 720
            property var videoStream: QtObject {
                property bool streaming: false
                property int frameId: 0
                property string statusText: "—"
                property string failureKind: "none"
                property string failureHint: ""
                property bool decoderAvailable: true
                property int decodeFps: -1
                property real latencyMs: -1
                property var recorder: QtObject { property bool recording: false }
                signal statsChanged()
                signal stateChanged()
            }
            property var host: QtObject {
                property Item contentItem: rootProbe
                property bool touchMode: false
                property real uiScale: 1
                property bool contentSwapped: false
                property bool videoFullscreen: false
                property bool videoFloating: true
                property bool videoDocking: false
                property bool videoDragOverDock: false
                property int width: 1280
                property int height: 720
                property real streamAspect: 16 / 9
                property string hudHeading: "—"
                property string hudAltitude: "—"
                property string hudSpeed: "—"
                property var vehicle: null
                function videoPresetName() { return "图传源" }
                function lastUsedPresetName() { return "" }
                function videoPresetsByMru() { return [] }
                function switchVideoPreset(u) {}
                function toggleVideoConnection() {}
                function toggleVideoRecording() {}
            }
            VideoStage {
                id: stage
                host: rootProbe.host
                floatW: 400; floatH: 225
                x: 100; y: 100
            }
            function resize(args) {
                stage.resizeFloat(args[0], args[1], args[2],
                                  args[3], args[4], args[5], args[6])
                return [stage.x, stage.y, stage.floatW, stage.floatH]
            }
        }
    )"), QUrl(QStringLiteral("qrc:/qml/__video_stage_probe.qml")));
    QVERIFY2(!stageProbe.isError(), qPrintable(stageProbe.errorString()));
    QScopedPointer<QObject> stageObj(stageProbe.create());
    QVERIFY2(stageObj, "VideoStage floating probe must instantiate");
    auto resizeStage = [&stageObj](const QVariantList &args) -> QVariantList {
        QVariant ret;
        if (!QMetaObject::invokeMethod(stageObj.data(), "resize",
                                       Q_RETURN_ARG(QVariant, ret),
                                       Q_ARG(QVariant, args)))
            return QVariantList();
        return ret.toList();
    };
    QVariantList out;
    out = resizeStage({QStringLiteral("e"), 100, 0, 100, 100, 400, 225});
    QCOMPARE(out.size(), 4);
    QCOMPARE(out.at(0).toInt(), 100);   // 右边拖动：左缘不动
    QCOMPARE(out.at(2).toInt(), 500);   // 宽独立增大
    QCOMPARE(out.at(3).toInt(), 225);   // 高不变
    out = resizeStage({QStringLiteral("s"), 0, 50, 100, 100, 400, 225});
    QCOMPARE(out.at(1).toInt(), 100);   // 下边拖动：上缘不动
    QCOMPARE(out.at(2).toInt(), 400);
    QCOMPARE(out.at(3).toInt(), 275);
    out = resizeStage({QStringLiteral("w"), -50, 0, 100, 100, 400, 225});
    QCOMPARE(out.at(0).toInt(), 50);    // 左边向左扩：右缘 500 固定
    QCOMPARE(out.at(2).toInt(), 450);
    out = resizeStage({QStringLiteral("n"), 0, -25, 100, 100, 400, 225});
    QCOMPARE(out.at(1).toInt(), 75);    // 上边向上扩：下缘 325 固定
    QCOMPARE(out.at(3).toInt(), 250);
    out = resizeStage({QStringLiteral("se"), 60, 40, 100, 100, 400, 225});
    QCOMPARE(out.at(2).toInt(), 460);   // 右下角：宽高同时调
    QCOMPARE(out.at(3).toInt(), 265);
    out = resizeStage({QStringLiteral("sw"), -30, 30, 100, 100, 400, 225});
    QCOMPARE(out.at(0).toInt(), 70);
    QCOMPARE(out.at(1).toInt(), 100);
    QCOMPARE(out.at(2).toInt(), 430);
    QCOMPARE(out.at(3).toInt(), 255);
    out = resizeStage({QStringLiteral("e"), -9999, 0, 100, 100, 400, 225});
    QCOMPARE(out.at(2).toInt(), 240);   // 最小宽钳制
    out = resizeStage({QStringLiteral("e"), 9999, 0, 100, 100, 400, 225});
    QCOMPARE(out.at(2).toInt(), 1180);  // 窗口右边界钳制（1280 - 100）

    // ---- 顶栏加载探针（2026-12-28 readyChip 撤销）----
    // 真实例化验证不再向不存在的 missionReady/missionReadyGaps 属性注入
    // （Qt 5.12 会报 Cannot assign to non-existent property 并导致加载失败），
    // 且命令面板所需的检查清单入口经 TopBar.openPreflightList() 转发可调用。
    QQmlComponent mockComp(&engine);
    mockComp.setData(QByteArrayLiteral(
        "import QtQml 2.12\n"
        "QtObject {\n"
        "  property int linkState: 0\n"
        "  property bool reconnectRecovered: false\n"
        "  property int reconnectAttempt: 0\n"
        "  property int reconnectCountdown: 0\n"
        "  function restartAll() {}\n"
        "}\n"), QUrl());
    QScopedPointer<QObject> linkMock(mockComp.create());
    QVERIFY2(linkMock, "linkManager mock must instantiate");
    engine.rootContext()->setContextProperty(QStringLiteral("linkManager"), linkMock.data());
    mockComp.setData(QByteArrayLiteral(
        "import QtQml 2.12\n"
        "QtObject { property int fleetLowBatteryPct: 20 }\n"), QUrl());
    QScopedPointer<QObject> settingsMock(mockComp.create());
    QVERIFY2(settingsMock, "appSettings mock must instantiate");
    engine.rootContext()->setContextProperty(QStringLiteral("appSettings"), settingsMock.data());

    QScopedPointer<QObject> topBar(
        load(QStringLiteral("qrc:/qml/components/TopBar.qml")));
    QVERIFY2(topBar, "TopBar must instantiate after readyChip removal");
    // 只验证入口可元对象调用：实际打开 Popup 需要真实 QQuickWindow，
    // 本探针构造的是无窗口 QQmlEngine，强行触发会产生无窗口告警。
    QVERIFY(topBar->metaObject()->indexOfMethod("openPreflightList()") >= 0);

    QVERIFY2(warnings.isEmpty(),
             qPrintable(QStringLiteral("component probes must load without "
                                       "binding warnings:\n%1")
                        .arg(warnings.join(QStringLiteral("\n")))));
}

// CQ-2：AlarmModel.js 真实例化。覆盖告警顺序、级别、电池/Home/姿态/
// 飞控消息/着陆边界；不再依赖 main.qml 源码文本判断行为。
void TestMapQml::alarmModelRuntimeProbe()
{
    QQmlEngine engine;
    QQmlComponent probe(&engine);
    probe.setData(QByteArrayLiteral(R"(
        import QtQml 2.12
        import "AlarmModel.js" as AlarmModel
        QtObject {
            function build(ctx) { return AlarmModel.build(ctx) }
        }
    )"), QUrl(QStringLiteral("qrc:/qml/scripts/__alarm_probe.qml")));
    QVERIFY2(!probe.isError(), qPrintable(probe.errorString()));
    QScopedPointer<QObject> obj(probe.create());
    QVERIFY2(obj, "AlarmModel probe must instantiate");

    QVariantMap vehicle;
    vehicle[QStringLiteral("heartbeatValid")] = true;
    vehicle[QStringLiteral("gpsValid")] = false;
    vehicle[QStringLiteral("positionValid")] = true;
    vehicle[QStringLiteral("navigationValid")] = true;
    vehicle[QStringLiteral("batteryValid")] = true;
    vehicle[QStringLiteral("batteryRemaining")] = 10;
    vehicle[QStringLiteral("batteries")] = QVariantList();
    vehicle[QStringLiteral("armed")] = true;
    vehicle[QStringLiteral("homeNavigationValid")] = true;
    vehicle[QStringLiteral("homeDistance")] = 200;
    vehicle[QStringLiteral("attitudeReceived")] = true;
    vehicle[QStringLiteral("attitudeValid")] = false;
    vehicle[QStringLiteral("climbRate")] = -2.5;
    vehicle[QStringLiteral("lastStatustext")] = QStringLiteral("EKF variance");
    vehicle[QStringLiteral("statustextSeverity")] = 2;

    QVariantMap ctx;
    ctx[QStringLiteral("vehicle")] = vehicle;
    ctx[QStringLiteral("linkState")] = 3;
    ctx[QStringLiteral("batteryLowPct")] = 20;
    ctx[QStringLiteral("homeAlarmM")] = 100;
    ctx[QStringLiteral("descentRateMps")] = 2;
    ctx[QStringLiteral("hardDescent")] = true;
    ctx[QStringLiteral("onGround")] = true;
    ctx[QStringLiteral("wasAirborne")] = true;
    ctx[QStringLiteral("statustext")] = QStringLiteral("EKF variance");
    ctx[QStringLiteral("statustextSeverity")] = 2;

    QVariant ret;
    QVERIFY(QMetaObject::invokeMethod(obj.data(), "build",
                                      Qt::DirectConnection,
                                      Q_RETURN_ARG(QVariant, ret),
                                      Q_ARG(QVariant, ctx)));
    const QVariantList rows = ret.toList();
    QCOMPARE(rows.size(), 8);
    const QStringList objects = {
        QStringLiteral("链路"), QStringLiteral("GPS"), QStringLiteral("电池"),
        QStringLiteral("Home 距离"), QStringLiteral("姿态"),
        QStringLiteral("飞控"), QStringLiteral("着陆"), QStringLiteral("着陆")
    };
    const QStringList levels = {
        QStringLiteral("fatal"), QStringLiteral("warn"), QStringLiteral("fatal"),
        QStringLiteral("warn"), QStringLiteral("fatal"), QStringLiteral("fatal"),
        QStringLiteral("fatal"), QStringLiteral("warn")
    };
    for (int i = 0; i < rows.size(); ++i) {
        const QVariantMap row = rows.at(i).toMap();
        QCOMPARE(row.value(QStringLiteral("object")).toString(), objects.at(i));
        QCOMPARE(row.value(QStringLiteral("level")).toString(), levels.at(i));
        QVERIFY(!row.value(QStringLiteral("cause")).toString().isEmpty());
    }

    // 无 vehicle：只允许链路告警，不能因空对象/缺字段崩溃。
    QVariantMap emptyCtx;
    emptyCtx[QStringLiteral("vehicle")] = QVariant();
    emptyCtx[QStringLiteral("linkState")] = 3;
    emptyCtx[QStringLiteral("batteryLowPct")] = 20;
    emptyCtx[QStringLiteral("homeAlarmM")] = 100;
    emptyCtx[QStringLiteral("descentRateMps")] = 2;
    emptyCtx[QStringLiteral("hardDescent")] = false;
    emptyCtx[QStringLiteral("onGround")] = false;
    emptyCtx[QStringLiteral("wasAirborne")] = false;
    emptyCtx[QStringLiteral("statustext")] = QString();
    emptyCtx[QStringLiteral("statustextSeverity")] = 99;
    QVariant ret2;
    QVERIFY(QMetaObject::invokeMethod(obj.data(), "build",
                                      Qt::DirectConnection,
                                      Q_RETURN_ARG(QVariant, ret2),
                                      Q_ARG(QVariant, emptyCtx)));
    const QVariantList emptyRows = ret2.toList();
    QCOMPARE(emptyRows.size(), 1);
    QCOMPARE(emptyRows.first().toMap().value(QStringLiteral("object")).toString(),
             QStringLiteral("链路"));
}

// UX-ER-04：参数写入范围软提示 + 批量回执。
// 守护三层：①类型域是协议事实（UINT8 0–255）；②名称规则只覆盖电压/
// 电流/角度/百分比四类且宁宽勿窄；③回执只在用户显式写入/恢复后消费
// singleState/restoreState（读请求也走 singleState，不得误记）。
void TestMapQml::paramRangeReceiptContractIsPresent()
{
    const QString panel = qmlSource(QStringLiteral(":/qml/components/ParamPanel.qml"));
    QVERIFY2(!panel.isEmpty(), "ParamPanel.qml must be available to the test");
    const QString field = qmlSource(QStringLiteral(":/qml/components/ThemeField.qml"));

    // 类型域（MAV_PARAM_TYPE 整数范围）
    QVERIFY(panel.contains(QStringLiteral("function paramTypeDomain(type)")));
    QVERIFY(panel.contains(QStringLiteral("case 1: return { min: 0, max: 255, label: \"UINT8\" }")));
    QVERIFY(panel.contains(QStringLiteral("case 4: return { min: -32768, max: 32767, label: \"INT16\" }")));
    // 名称规则（电压/电流/角度/百分比）
    QVERIFY(panel.contains(QStringLiteral("function paramNameDomain(name)")));
    QVERIFY(panel.contains(QStringLiteral("min: 0, max: 60, unit: \"V\", label: \"电压类\"")));
    QVERIFY(panel.contains(QStringLiteral("min: 0, max: 200, unit: \"A\", label: \"电流类\"")));
    QVERIFY(panel.contains(QStringLiteral("min: -180, max: 180, unit: \"°\", label: \"角度类\"")));
    QVERIFY(panel.contains(QStringLiteral("min: 0, max: 100, unit: \"%\", label: \"百分比类\"")));
    // 软提示：说明原因但明确"飞控仍会校验"（不阻断写入）
    QVERIFY(panel.contains(QStringLiteral("function paramRangeIssue(name, valueText, type)")));
    QVERIFY(panel.contains(QStringLiteral("疑似超出")));
    QVERIFY(panel.contains(QStringLiteral("（飞控仍会校验）")));
    QVERIFY(panel.contains(QStringLiteral("warning: root.paramOutOfRange(")));
    QVERIFY(panel.contains(QStringLiteral("onTextEdited: root.paramRangeHint =")));
    // ThemeField 的警示态（悬停/焦点态优先级不变）
    QVERIFY(field.contains(QStringLiteral("property bool warning: false")));
    QVERIFY(field.contains(QStringLiteral("control.warning ? Theme.warning")));

    // 回执：写入/恢复各一条状态机，最多 3 条
    QVERIFY(panel.contains(QStringLiteral("property var paramWriteReceipts: []")));
    QVERIFY(panel.contains(QStringLiteral("function noteParamWrite(name, value)")));
    QVERIFY(panel.contains(QStringLiteral("function noteRestore(fileName)")));
    QVERIFY(panel.contains(QStringLiteral("function syncWriteReceipt()")));
    QVERIFY(panel.contains(QStringLiteral("function syncRestoreReceipt()")));
    QVERIFY(panel.contains(QStringLiteral("已写入并回读确认")));
    QVERIFY(panel.contains(QStringLiteral("\"恢复中止\"")));
    QVERIFY(panel.contains(QStringLiteral("parameterControl.restoreDone")));
    QVERIFY(panel.contains(QStringLiteral("parameterControl.restoreTotal")));
    QVERIFY(panel.contains(QStringLiteral("root.syncWriteReceipt()")));
    QVERIFY(panel.contains(QStringLiteral("root.syncRestoreReceipt()")));
    QVERIFY(panel.contains(QStringLiteral("\"最近写入\"")));
    // 批量恢复仍是"失败即停 + 已写入 x/共 y"（C++ 文案透出，不另造）
    QVERIFY(panel.contains(QStringLiteral("parameterControl.statusText")));
}

// UX-MI-04 + UX-EM-04：读数变化闪 + 可配声音提示。
// 两条反馈都必须"克制"：单次 120ms / 30s 去重 / reduceMotion 只落静态色；
// 声音默认仅致命，且只能经 noteAlarmSound 单一入口触发。
void TestMapQml::alarmFeedbackContractIsPresent()
{
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    const QString flash = qmlSource(QStringLiteral(":/qml/components/ValueFlash.qml"));
    const QString battery = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    const QString gps = qmlSource(QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    const QString settings = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!mainSrc.isEmpty(), "main.qml must be available to the test");

    // ---- UX-MI-04：读数变化闪 ----
    QVERIFY(theme.contains(QStringLiteral("readonly property color valueFlash: warning")));
    QVERIFY2(!flash.isEmpty(), "ValueFlash.qml must be packaged");
    QVERIFY(flash.contains(QStringLiteral("function flash(c)")));
    QVERIFY(flash.contains(QStringLiteral("property int flashCount")));
    QVERIFY(flash.contains(QStringLiteral("Theme.reduceMotion")));
    QVERIFY(flash.contains(QStringLiteral("duration: root.flashDuration")));
    // 消费方三处：电池跨档 / 星数 ±4 / 延迟 ×3 且超阈值。
    // 2026-12-28 删减：RTT 跳变闪从视频叠层质量 chip 移除（RTT 是数传
    // 链路读数，语义错位且加宽顶条；链路页签已有完整展示），芯片剩
    // fps/延迟，latencyReadout 的闪仍在组件内
    const QString videoStageFlash = qmlSource(
        QStringLiteral(":/qml/components/VideoStage.qml"));
    QVERIFY(battery.contains(QStringLiteral("remainingFlash.flash(")));
    QVERIFY(battery.contains(QStringLiteral("Theme.batteryTier(remaining, lowPct)")));
    QVERIFY(gps.contains(QStringLiteral("satsFlash.flash(")));
    QVERIFY(gps.contains(QStringLiteral("satellites <= lastSatellites - 4")));
    QVERIFY2(!videoStageFlash.contains(QStringLiteral("id: rttFlash")),
             "RTT 读数应已从图传质量 chip 移除（2026-12-28 删减）");
    QVERIFY(videoStageFlash.contains(QStringLiteral("id: latencyFlash")));
    QVERIFY(videoStageFlash.contains(QStringLiteral("latencyReadout.lastLatency * 3")));
    // 减少动效不闪（ValueFlash 内部分支）；动效预算仍是 120ms 单次
    QVERIFY(flash.contains(QStringLiteral("property int flashDuration: 120")));

    // ---- UX-EM-04：可配声音提示 ----
    // C++ 侧 AlertSound（src/core/alertsound.*）由编译期保证；这里守护
    // QML 侧唯一入口与设置项接线。
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property int soundAlerts: 1")));
    QVERIFY(mainSrc.contains(QStringLiteral("function noteAlarmSound(text, level)")));
    QVERIFY(mainSrc.contains(QStringLiteral("appSettings.soundAlerts")));
    QVERIFY(mainSrc.contains(QStringLiteral("30000")));
    QVERIFY(mainSrc.contains(QStringLiteral("alertSound.play(level === \"fatal\" ? 2 : 1)")));
    QVERIFY(mainSrc.contains(QStringLiteral("function previewAlertSound()")));
    // 只在"新出现"的告警上触发（恢复不响）
    QVERIFY(mainSrc.contains(QStringLiteral("root.noteAlarmSound(currentKeys[aj],")));
    QVERIFY(settings.contains(QStringLiteral("previewAlertSound")));
    QVERIFY(settings.contains(QStringLiteral("store.soundAlerts = value")));
    QVERIFY(settings.contains(QStringLiteral("currentValue: store ? store.soundAlerts : 1")));
    QVERIFY(settings.contains(QStringLiteral("{ label: \"仅致命\", value: 1 }")));
    QVERIFY(settings.contains(QStringLiteral("text: \"试听\"")));
}

// P1 评审修复契约：安全信息呈现（评审优先级最高的一批）。
// 三条 P1 的回归守护：
//   1. 全屏安全条——mapFullscreen/videoFullscreen 不再丢失全部安全信息：
//      告警状态 + 解锁状态 + 解锁/上锁按钮，复用右栏同一门禁与确认链路；
//   2. 致命告警分级脉冲知悉——alarmModel 带 level 分级，fatal 三类
//     （链路丢失/低电/姿态超时）未知悉时呼吸脉冲，点击/回车知悉；
//   3. Canvas 读屏——姿态仪/罗盘/三类图表/航点标记的 Accessible 语义，
//      invalid 遮罩态必须可被读屏感知（不伪装读数）。
void TestMapQml::p1SafetyPresentationContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString alarmJs = qmlSource(QStringLiteral(":/qml/scripts/AlarmModel.js"));
    QVERIFY2(!alarmJs.isEmpty(), "AlarmModel.js must be embedded");
    // 顶栏告警胶囊与豁免带随 S-43 迁入 TopBar（主界面只保留全屏安全条）
    const QString topBarSrc = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");

    // ---- P1-2：告警分级 + 脉冲知悉 ----
    // fatal 三类（评审点名的后果最严重项）；warn 其余
    QVERIFY(alarmJs.contains(QStringLiteral("object: \"链路\"")));
    QVERIFY(alarmJs.contains(QStringLiteral("object: \"电池\"")));
    QVERIFY(alarmJs.contains(QStringLiteral("object: \"姿态\"")));
    QVERIFY(alarmJs.contains(QStringLiteral("level: \"warn\"")));
    // 知悉状态机：键集合 + 脉冲判定 + 知悉动作
    QVERIFY(source.contains(QStringLiteral("property var ackedFatalKeys: []")));
    QVERIFY(source.contains(QStringLiteral("readonly property bool fatalAlarmPulse")));
    QVERIFY(source.contains(QStringLiteral("function ackFatalAlarms()")));
    QVERIFY(source.contains(QStringLiteral("root.fatalAlarmKeys = []")));
    // 脉冲动画：350ms×2 往复、infinite、收尾不卡半透明
    // （2026-12-14：全屏安全条告警段随条迁入组件，此处消费点在组件内）
    const QString safetyPulse = qmlSource(
        QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"));
    QVERIFY(safetyPulse.contains(QStringLiteral("SequentialAnimation on opacity")));
    QVERIFY(safetyPulse.contains(QStringLiteral("running: host.fatalAlarmPulse")));
    QVERIFY(safetyPulse.contains(QStringLiteral("alwaysRunToEnd: true")));
    // 呈现预算：字号走排版令牌 emphasis 档（P-typeset 后告警字号 =
    // 13×屏幕缩放×数据字号档，大字档下自动升到 15px）。
    // 2026-10-20 告警条迁入顶栏（与设置/退出同一条）：条高受顶栏 32 约束
    // （maximumHeight 26，触摸 44 档退役）；点击热区经
    // setCaptionExcludeRight 按告警状态动态豁免（HTCAPTION 纯几何判定坑）
    QVERIFY(topBarSrc.contains(
        QStringLiteral("Layout.maximumHeight: 26")));
    QVERIFY(topBarSrc.contains(QStringLiteral("function syncAlarmBarCaptionExclude()")));
    QVERIFY(topBarSrc.contains(
        QStringLiteral("framelessHelper.setCaptionExcludeRight(")));
    // U7（2026-12-15）：tlog 记录状态在主界面可见（只读角标，失败档告警色）
    QVERIFY(topBarSrc.contains(QStringLiteral("id: recChip")));
    QVERIFY(topBarSrc.contains(QStringLiteral("readonly property var recorder:")));
    QVERIFY(topBarSrc.contains(QStringLiteral("dataRecordStatus.indexOf(\"无法\") === 0")));
    QVERIFY(topBarSrc.contains(QStringLiteral("function recChipLabel()")));
    QVERIFY(topBarSrc.contains(QStringLiteral("root.dataRecordRequested()")));
    // 角标宽度/显隐必须参与右端豁免带重算（HTCAPTION 纯几何判定）
    QVERIFY(topBarSrc.contains(QStringLiteral("if (recChip.visible)")));
    QVERIFY(source.contains(QStringLiteral(
        "onDataRecordRequested: root.openFlightReplayPage()")));
    // 告警条大字（2026-12-14：地图块拆出后，此档字号可能落在主文件/顶栏/地图/安全条）
    QVERIFY(source.contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis"))
            || topBarSrc.contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis"))
            || qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
                   .contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis"))
            || qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                   .contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis")));
    // 知悉入口三通道：鼠标（单条也可点）、键盘、读屏动作
    // 告警点击"知悉"（2026-12-14 迁入 FullscreenSafetyBar.qml）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
            .contains(QStringLiteral("host.ackFatalAlarms()")));
    QVERIFY(topBarSrc.contains(QStringLiteral("Accessible.onPressAction: root.ackFatalAlarms()")));
    QVERIFY(topBarSrc.count(QStringLiteral("Keys.onReturnPressed: root.ackFatalAlarms()")) == 1);

    // ---- P1-1：全屏安全条 ----
    QVERIFY(source.contains(QStringLiteral("id: fullscreenSafetyBar")));
    // 2026-12-14 第八批：条内两行拆为 components/FullscreenSafetyBar.qml，
    // 挂载点（parent: leftPanel）与实例 id 仍在 main.qml。
    const QString safetyBar = qmlSource(
        QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"));
    QVERIFY2(!safetyBar.isEmpty(), "FullscreenSafetyBar.qml must be available to the test");
    QVERIFY(safetyBar.contains(
        QStringLiteral("visible: host ? (host.mapFullscreen || host.videoFullscreen) : false")));
    QVERIFY(source.contains(QStringLiteral("parent: leftPanel")));
    // 三要素：告警计数 / 解锁状态 / 解锁按钮——且按钮复用同一门禁与确认链路
    QVERIFY(safetyBar.contains(QStringLiteral("onClicked: host.requestControl(")));
    QVERIFY(safetyBar.contains(
        QStringLiteral("host.activeDroneOnline && host.controlActionEnabled(")));
    // ---- UX-EM-07：全屏四态聚合（电 / GPS / 链路 / 视觉）----
    // 全屏盯屏时右栏不可见，四态在安全条第二行只读聚合；色点 + 文字双编码，
    // 数据源与顶栏/右栏完全同源（GPS fix 标签表在 Theme 单一真相）。
    QVERIFY(safetyBar.contains(QStringLiteral("id: safetyQuadRow")));
    QVERIFY(safetyBar.contains(QStringLiteral("id: safetyBatteryText")));
    QVERIFY(safetyBar.contains(QStringLiteral("id: safetyGpsText")));
    QVERIFY(safetyBar.contains(QStringLiteral("id: safetyLinkText")));
    QVERIFY(safetyBar.contains(QStringLiteral("id: safetyVisionText")));
    QVERIFY(safetyBar.contains(QStringLiteral(
        "Theme.batteryTierColor(host.vehicle.batteryRemaining")));
    QVERIFY(safetyBar.contains(QStringLiteral("Theme.gpsFixLabel(")));
    QVERIFY(safetyBar.contains(QStringLiteral("host.activeDroneLink")));
    QVERIFY(safetyBar.contains(QStringLiteral(
        "controlPanelRef.phaseCn(visionLink.phase)")));
    // 四态必须进读屏语义（Canvas/叠层之外的纯文本也要可感知）
    QVERIFY(safetyBar.contains(QStringLiteral("+ \"，\" + safetyGpsText.text")));
    // GPS 标签/配色单一真相在 Theme：顶栏徽章与聚合行共用，防第二张 fixType 表
    const QString themeSrc = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY(themeSrc.contains(QStringLiteral("function gpsFixLabel(valid, fixType)")));
    QVERIFY(themeSrc.contains(QStringLiteral("function gpsFixColor(valid, fixType)")));
    const QString gpsBadge = qmlSource(
        QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    QVERIFY(gpsBadge.contains(QStringLiteral("Theme.gpsFixLabel(valid, fixType)")));
    QVERIFY(gpsBadge.contains(QStringLiteral("Theme.gpsFixColor(valid, fixType)")));
    // 视频左上角标精简（2026-12-07 界面优化）：删除"图传"占位角标，
    // "未连接"状态标签改为仅在连接失败时显示（保留失败诊断入口），
    // 正常未连接/已连接时左上角仅剩"图传源"预设快切。
    // 2026-12-14 第七批：整块视频舞台迁入 components/VideoStage.qml。
    const QString stage = qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"));
    QVERIFY2(!stage.isEmpty(), "VideoStage.qml must be available to the test");
    QVERIFY2(!source.contains(QStringLiteral("id: videoHintBox")),
             "videoHintBox 占位角标已删除，不得复活");
    QVERIFY(stage.contains(QStringLiteral(
        "visible: !videoStream.streaming\n"
        "                     && videoStream.failureKind !== \"none\"\n"
        "                     && !videoFullscreen")));
    // 视频叠层 chip 用固定暗玻璃组（overlayDark/overlayBorder/overlayText/
    // overlayForeground，不随主题翻转）——随主题的 overlay 在浅色主题是白玻璃，
    // 压视频区浅灰底上白字直接消失；状态 chip 描边承载连接态（success/中性），
    // 字色恒固定浅色（polish 2026-10-22）。空态取景括号全屏让位（P1-1 同逻辑）。
    QVERIFY(stage.count(QStringLiteral("color: Theme.overlayDark")) >= 3);
    QVERIFY(stage.contains(QStringLiteral(
        "border.color: activeFocus ? Theme.accent\n"
        "                          : videoStream.streaming ? Theme.success\n"
        "                          : Theme.overlayBorder")));
    // videoCollapsed 引用归一（2026-11-17 三行改版顺手修复）：
    // 组件化后 videoCollapsed 是 VideoStage 的注入属性，裸引用正确；
    // 子串出现 2 次：单行（普通态）+ 多行前缀（全屏分支）各一处
    QVERIFY(stage.count(QStringLiteral(
        "visible: videoImage.source == \"\" && !videoCollapsed")) == 2);
    QVERIFY(stage.contains(QStringLiteral(
        "visible: videoImage.source == \"\" && !videoCollapsed\n"
        "                 && !videoFullscreen")));

    // ---- P1-3：Canvas 读屏语义 ----
    // 姿态仪组件已退役（2026-11-06）：读屏契约由 DronePFD（内建姿态区）
    // 的 Accessible 断言承担（见 instrumentValidityContractIsPresent）
    const QString compass = qmlSource(
        QStringLiteral(":/qml/components/CompassGauge.qml"));
    QVERIFY(compass.contains(QStringLiteral("Accessible.name: valid")));
    QVERIFY(compass.contains(QStringLiteral(": \"航向罗盘：无航向数据\"")));
    // 罗盘独有的判读信息（返航方位）进入语义层；航点方位标记已按用户
    // 要求退役（2026-10-22），语义层同步不再输出航点段
    QVERIFY(compass.contains(QStringLiteral("返航方位 ")));

    const QString bar = qmlSource(QStringLiteral(":/qml/components/BarChart.qml"));
    QVERIFY(bar.contains(QStringLiteral("Accessible.role: Accessible.Graphic")));
    QVERIFY(bar.contains(QStringLiteral("柱状图：暂无数据")));
    const QString pie = qmlSource(QStringLiteral(":/qml/components/PieChart.qml"));
    QVERIFY(pie.contains(QStringLiteral("占比图：暂无数据")));
    const QString chart = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY(chart.contains(QStringLiteral("遥测曲线图")));
    // 图例色块开关是真实点击控件：语义 + 开关态描述
    QVERIFY(chart.contains(QStringLiteral("显示开关")));
    QVERIFY(chart.contains(QStringLiteral("当前显示，点击隐藏")));
}

// P2 评审修复契约（第二轮评审：曲线页布局 + 确认语义色 + 置灰原因）。
//   1. 曲线页工具行拆两行：时间窗行（高频）与低频动作行分离——原 7 按钮一行
//      触摸档 ~620px 超右栏最小宽 340 必然截断；
//   2. 曲线三图切换查看（2026-10-22 用户"尽量不要滑动查看"）：图选择行
//      （飞行/电池/链路三档）+ 三图同位叠放 visible 切换 + 150ms 淡入——
//      原三图纵滚（Flickable + minimumHeight 180）退役防回潮；
//   3. 控制确认主按钮按动作语义取色：arm/disarm=暗红、takeoff/rtl/land=
//      橙棕、mode=主蓝——危险确认颜色语义不再分叉；
//   4. 解锁置灰非哑状态：HoverHandler（enabled=false 时 Button.hovered
//      停更，独立 handler 才能感应）+ ToolTip 显示首条禁用原因。
void TestMapQml::p2UxPolishContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 曲线页工具行（2026-11-13 配置迁设置页后只剩看图动作）----
    // 曲线页随 B2 迁入 views/ChartPage.qml（2026-12-16），工具行锚点跟着走
    const QString uxChartPageSrc = qmlSource(QStringLiteral(":/qml/views/ChartPage.qml"));
    QVERIFY2(!uxChartPageSrc.isEmpty(), "ChartPage.qml must be available to the test");
    QVERIFY(uxChartPageSrc.contains(QStringLiteral("text: \"导出 CSV\"")));
    QVERIFY(uxChartPageSrc.contains(QStringLiteral("text: \"清空采样\"")));
    // 序列配置/方案存档按钮与两个配置弹窗已迁设置页「遥测曲线」：
    // 主界面防复活 + 设置页落点断言
    const QString settingsChartUi = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!source.contains(QStringLiteral("text: \"序列配置\"")),
             "chart field config entry must stay moved into settings (2026-11-13)");
    QVERIFY2(!source.contains(QStringLiteral("text: \"方案存档\"")),
             "chart profile entry must stay moved into settings (2026-11-13)");
    QVERIFY(settingsChartUi.contains(QStringLiteral("text: \"序列配置\"")));
    QVERIFY(settingsChartUi.contains(QStringLiteral("text: \"方案存档\"")));
    QVERIFY(settingsChartUi.contains(QStringLiteral("text: \"保存当前配置\"")));

    // ---- 曲线三图切换查看（纵滚退役防回潮）----
    QVERIFY2(!source.contains(QStringLiteral("id: chartFlick")),
             "chart vertical scroll must stay retired (chart switch 2026-10-22)");
    QVERIFY2(source.count(QStringLiteral("Layout.minimumHeight: 180")) == 0,
             "per-chart minimumHeight belonged to the retired scroll layout");
    // 图选择行：chartIndex 切换态 + 选中样式与时间窗按钮同惯例
    QVERIFY(source.contains(QStringLiteral("property int chartIndex: 0")));
    QVERIFY(uxChartPageSrc.contains(QStringLiteral("baseColor: chartIndex === modelData.idx")));
    // 各图同位叠放，一次一张（visible 四处各锚一图：飞行/电池/链路/振动，
    // 2026-10-23 L3 增第四图）
    QVERIFY2(uxChartPageSrc.count(QStringLiteral("visible: chartIndex === ")) == 4,
             "four stacked charts must toggle by chartIndex");

    // ---- 确认层收敛（2026-11-30 用户决策）----
    // 唯一确认层 = 会话勾选；逐条确认弹窗与确认按钮语义色随弹窗一起退役，
    // 用"零命中"防回潮（同文件曾有 confirmActionColor/confirmActionPressedColor）
    QVERIFY2(!source.contains(QStringLiteral("confirmActionColor")),
             "confirm-dialog action colors must stay deleted with the dialog");
    // 确认勾选与解锁置灰提示随右栏第三行迁入 ControlPanel.qml（2026-12-14）
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");
    QVERIFY(control.contains(QStringLiteral("id: controlConfirmCheck")));
    QVERIFY(control.contains(QStringLiteral(
        "本会话内允许向已连接飞机发送控制指令")));

    // ---- 解锁置灰原因提示 ----
    QVERIFY(control.contains(QStringLiteral("id: controlArmHover")));
    QVERIFY(control.contains(
        QStringLiteral("ToolTip.visible: controlArmHover.hovered")));
    QVERIFY(control.contains(QStringLiteral("host.controlActionDisabledReason(")));
}

// P-typeset 排版令牌契约：数据面板字号的单一真相。
//   1. Theme 五档语义令牌（caption/label/body/emphasis/heading）+ 双输入
//      缩放（screenScale 屏幕分档 × dataScale 用户档），语义命名不回退到
//      数值命名；
//   2. main.qml 接线：appSettings.dataTextScale 持久化 + Binding 双回写；
//   3. 设置页数据字号三档（紧凑/标准/大字）；
//   4. 数据面板组件消费令牌：TelemetryRow/GpsStatusBadge/BatteryBadge/
//      HealthMatrix/DashboardPage——9px/10px 低于可读下限的历史欠账清零
//     （caption 档 10 起步，大字档放大）。
void TestMapQml::typesetTokenContractIsPresent()
{
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");

    // ---- Theme：五档语义令牌 + 双输入 ----
    QVERIFY(theme.contains(QStringLiteral("property real screenScale: 1.0")));
    QVERIFY(theme.contains(QStringLiteral("property real dataScale: 1.0")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontCaption:")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontLabel:")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontBody:")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontEmphasis:")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int fontHeading:")));
    // 双输入相乘（屏幕 × 用户档），单一真相。6 处 = 五档正文 +
    // fontRingValue（2026-10-21 typeset：环形仪表主读数为 UI 层随双缩放）
    QVERIFY(theme.count(QStringLiteral("* screenScale * dataScale")) == 6);
    // 五档值带（2026-11-05 用户要求统一抬 1px：原 11/12/13/14/16 →
    // 现 12/13/14/15/17）——caption 12 = CJK 舒适下限，body 14 对齐
    // 正文惯例。钉死防无声回落。
    QVERIFY(theme.contains(QStringLiteral("Math.round(12 * screenScale * dataScale)")));
    QVERIFY(theme.contains(QStringLiteral("Math.round(13 * screenScale * dataScale)")));
    QVERIFY(theme.contains(QStringLiteral("Math.round(14 * screenScale * dataScale)")));
    QVERIFY(theme.contains(QStringLiteral("Math.round(15 * screenScale * dataScale)")));
    QVERIFY(theme.contains(QStringLiteral("Math.round(17 * screenScale * dataScale)")));
    // 仪表族档（2026-10-21 typeset）：固定盘面只随 screenScale、不随
    // dataScale（大字档撑爆 198 盘）；fontRingValue 随双缩放
    QVERIFY(theme.contains(QStringLiteral("fontGaugeTick:    Math.round(10 * screenScale)")));
    QVERIFY(theme.contains(QStringLiteral("fontGaugeReadout: Math.round(12 * screenScale)")));
    QVERIFY(theme.contains(QStringLiteral("fontRingValue:    Math.round(22 * screenScale * dataScale)")));
    // 仪表组件字号令牌化：刻度/读数禁止散落字面量（typeset 单一真相）。
    // 旧竖条/高度带已于 2026-11-06 删除，契约由 DronePFD 的令牌断言承担

    // ---- main.qml：持久化 + 接线 ----
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property int dataTextScale: 1")));
    QVERIFY(source.contains(
        QStringLiteral("Binding { target: Theme; property: \"screenScale\"; value: root.uiScale }")));
    QVERIFY(source.contains(QStringLiteral("property: \"dataScale\"")));
    // 数据面板关键文字全部走令牌（告警条/关键遥测/分节标题/地图叠层）
    QVERIFY(source.contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis"))
            || qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                   .contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis"))
            || qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
                   .contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis")));
    // critique typeset 收敛（2026-10-16）：全库字号零裸数字——五档语义
    // 令牌 + 特殊载体（fontMapPin/fontIcon）全面覆盖，此前 107 处裸字号
    // 是三套字号系统并存的根源。
    // 2026-10-20 详情五卡改稿：行渲染下沉进 TelemetryRow 组件（其自身
    // fontBody 计数在下方单独守），main.qml 内联 fontBody 字面量随之减少；
    // 真正的"零裸字号"契约由末尾 mainBareFontRx 守卫兜底，此处阈值下调到
    // 35 仅作"令牌广泛使用"的弱回归哨兵（防大面积退回内联裸写）。
    QVERIFY(source.count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            + qmlSource(QStringLiteral(":/qml/components/MessageCenterPopup.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            + qmlSource(QStringLiteral(":/qml/components/TopBar.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            + qmlSource(QStringLiteral(":/qml/components/WaypointPage.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            // 2026-12-14 第三批弹层拆分：任务小结/会话恢复/命令面板随组件迁出
            + qmlSource(QStringLiteral(":/qml/components/MissionSummaryPopup.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            + qmlSource(QStringLiteral(":/qml/components/SessionRestorePopup.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            + qmlSource(QStringLiteral(":/qml/components/CommandPalettePopup.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            // 2026-12-14 第七批：视频舞台（角标 chip/HUD）随之迁出
            + qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            // 2026-12-14 第八批：全屏安全条随之迁出
            // 2026-12-14 第九批：地图舞台随之迁出
            + qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody"))
            + qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontBody")) >= 35);
    // fontHeading 阈值：详情页六分节标题迁入 DetailSection 组件（框化收编）、
    // 图传/曲线两个配置对话框迁设置页（2026-11-13），main.qml 现 7 处；
    // 2026-11-30 控制确认弹窗删除（其标题占 1 处）→ 7 处；
    // 2026-12 航线页三个对话框标题随 S-43 迁入 WaypointPage，阈值跨两文件累加；
    // 2026-12-14 弹层拆分第二批：航线文件/离线包/退出确认三个标题随之迁出
    QVERIFY(source.count(QStringLiteral("font.pixelSize: Theme.fontHeading"))
            + qmlSource(QStringLiteral(":/qml/components/WaypointPage.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontHeading"))
            + qmlSource(QStringLiteral(":/qml/components/MissionFileDialog.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontHeading"))
            + qmlSource(QStringLiteral(":/qml/components/OfflinePackDialog.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontHeading"))
            + qmlSource(QStringLiteral(":/qml/components/ExitConfirmDialog.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontHeading"))
            + qmlSource(QStringLiteral(":/qml/components/MissionSummaryPopup.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontHeading"))
            + qmlSource(QStringLiteral(":/qml/components/SessionRestorePopup.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontHeading"))
            // 2026-12-14 第九批：地图工具列/面板标题随之迁出
            + qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontHeading")) >= 7);
    QVERIFY(source.count(QStringLiteral("font.pixelSize: Theme.fontCaption"))
            + qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontCaption"))
            // 2026-12-16 B2：曲线页工具行/图选择行随页迁出 main.qml，
            // 计数求和把 views/ChartPage.qml 一起算上
            + qmlSource(QStringLiteral(":/qml/views/ChartPage.qml"))
                  .count(QStringLiteral("font.pixelSize: Theme.fontCaption")) >= 10);
    QVERIFY2(!mainBareFontRx.match(source).hasMatch(),
             "main.qml font sizes must go through Theme tokens (no bare px)");

    // ---- 设置页：数据字号三档 ----
    const QString page = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");
    QVERIFY(page.contains(QStringLiteral("text: \"数据字号\"")));
    QVERIFY(page.contains(QStringLiteral("{ label: \"紧凑\", value: 0 }")));
    QVERIFY(page.contains(QStringLiteral("{ label: \"标准\", value: 1 }")));
    QVERIFY(page.contains(QStringLiteral("{ label: \"大字\", value: 2 }")));
    QVERIFY(page.contains(QStringLiteral("store.dataTextScale = value")));

    // ---- UX-PS-01：布局密度三档（右栏行距 + 列表行高，不动字号）----
    QVERIFY(theme.contains(QStringLiteral("property int uiDensity: 1")));
    QVERIFY(theme.contains(QStringLiteral("function densityGap(base)")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property int uiDensity: 1")));
    QVERIFY(source.contains(QStringLiteral("property: \"uiDensity\"")));
    QVERIFY(source.contains(QStringLiteral("spacing: Theme.densityGap(Theme.spaceXL)")));
    QVERIFY(page.contains(QStringLiteral("text: \"布局密度\"")));
    QVERIFY(page.contains(QStringLiteral("store.uiDensity = value")));
    const QString wpPage = qmlSource(
        QStringLiteral(":/qml/components/WaypointPage.qml"));
    QVERIFY(wpPage.contains(QStringLiteral("Theme.densityGap(22)")));

    // ---- UX-MI-11：曲线等宽序列色板（身份编码，不复用告警语义）----
    QVERIFY(theme.contains(QStringLiteral("readonly property var seriesPalette: [")));
    QVERIFY(source.contains(QStringLiteral("case \"series0\":   return Theme.seriesPalette[0]")));
    QVERIFY(source.contains(QStringLiteral("colorKey: \"series0\"")));
    QVERIFY(source.contains(QStringLiteral("function seriesColor(key)")));

    // ---- 数据面板组件消费令牌 ----
    const QString row = qmlSource(QStringLiteral(":/qml/components/TelemetryRow.qml"));
    QVERIFY(row.count(QStringLiteral("Theme.fontBody")) == 2);
    QVERIFY(row.contains(QStringLiteral("Theme.fontLabel")));
    const QString gps = qmlSource(QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    QVERIFY(gps.contains(QStringLiteral("Theme.fontLabel")));
    QVERIFY(gps.contains(QStringLiteral("Theme.fontCaption")));
    const QString batt = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY(batt.contains(QStringLiteral("Theme.fontLabel")));
    QVERIFY(batt.contains(QStringLiteral("Theme.fontCaption")));
    // HealthMatrix 9px 历史欠账：caption 档起步（可读性修复）
    const QString matrix = qmlSource(QStringLiteral(":/qml/components/HealthMatrix.qml"));
    QVERIFY(matrix.contains(QStringLiteral("Theme.fontCaption")));
    QVERIFY2(!matrix.contains(QStringLiteral("font.pixelSize: 9")),
             "9px must not return (below readability floor)");
    // DashboardPage 已退役：图表组件消费方为详情页（main.qml）
    QVERIFY2(qmlSource(QStringLiteral(":/qml/components/DashboardPage.qml")).isEmpty(),
             "DashboardPage.qml must stay retired");
    // 电池对比条接线随 B2 迁入 views/PowerPage.qml（2026-12-16）
    QVERIFY(qmlSource(QStringLiteral(":/qml/views/PowerPage.qml"))
            .contains(QStringLiteral("series: batteryBars()")));
    QVERIFY(source.contains(QStringLiteral("ekfCells: root.ekfCellDefs")));
}

// 机群内容退役契约（2026-11-12 恒单机化）：多机 UI 已物理删除，
// 本用例断言"不复活" + 保留项仍在：
//   1. 机群列/他机层/呼号/机群设置分类：源码零命中（防复活锚点）；
//   2. 每机视频地址记忆 fleetVideoJson 保留（视频对话框/一键直连落库）；
//   3. 地图显示占比可配 + 右栏上限 1100（机群列删除后宽度全额让回）；
//   4. 快捷键一览分类保留。
void TestMapQml::fleetDrawerContractIsPresent()
{
    // 设置页源码（地图占比与快捷键分类锚点用）
    const QString page2 = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page2.isEmpty(), "SettingsPage.qml must be available to the test");

    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 机群 UI 防复活：组件、模型、轮询、绘制、呼号全部零命中 ----
    QVERIFY2(qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml")).isEmpty(),
             "FleetPanel.qml must stay retired (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("FleetPanel")),
             "FleetPanel must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("droneModel")),
             "droneModel fleet list must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("singleUavMode")),
             "singleUavMode toggle must stay removed (always single)");
    QVERIFY2(!source.contains(QStringLiteral("otherTrail")),
             "other-trail layer must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("fleetAlias")),
             "per-vehicle callsign must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("fleetScan")),
             "fleet mission scan must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("fleetShow")),
             "fleet panel field toggles must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("switchToFleetVehicle")),
             "fleet switch entry must stay removed (single-uav)");
    QVERIFY2(!page2.contains(QStringLiteral("key: \"fleet\"")),
             "fleet settings category must stay removed (single-uav)");

    // ---- 每机视频地址记忆：保留（一键直连动作落库）----
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property string fleetVideoJson: \"\"")));
    QVERIFY(source.contains(QStringLiteral("function fleetVideoUrl(sysid)")));
    // 地址对话框已删（2026-11-13 配置统一设置页）——落库只剩动作路径：
    // 一键直连 + 视频区预设快切（G1，2026-12-03）两条
    QVERIFY(source.count(QStringLiteral("root.saveFleetVideoUrl(root.activeDroneSysid")) == 2);

    // ---- 地图显示占比（2026-11-05 起可配，默认 0.5 = 原对半定稿）----
    QVERIFY(source.contains(QStringLiteral("root.width * appSettings.mapWidthRatio")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property real mapWidthRatio: 0.5")));
    // 设置页分段单选 + 与 store 同源（real 比较留容差，防浮点往返误差）
    QVERIFY(page2.contains(QStringLiteral("store.mapWidthRatio = value")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/ThemeSegmented.qml"))
            .contains(QStringLiteral("Math.abs(a - b) < 0.001")));

    // ---- 快捷键一览分类（2026-11-05 设置完善）----
    // 全库 11 组快捷键此前无界面入口；本分类是唯一可发现性来源，
    // 键位文字必须与 main.qml 的 Shortcut 声明同步
    // 快捷键并入「关于」二级页（去除独立设置分类），键位内容组件继续复用
    QVERIFY(!page2.contains(QStringLiteral("{ key: \"shortcut\"")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/SettingsAboutPage.qml"))
            .contains(QStringLiteral("SettingsShortcutPage {")));
    const QString shortcutPage = qmlSource(
        QStringLiteral(":/qml/components/SettingsShortcutPage.qml"));
    QVERIFY2(!shortcutPage.isEmpty(),
             "SettingsShortcutPage.qml must be available to the test");
    QVERIFY(shortcutPage.contains(QStringLiteral("Ctrl+Shift+方向键")));
    // UX-EF-03：快捷键页必须能发现主流切换与录像/消息中心
    QVERIFY(shortcutPage.contains(QStringLiteral("Ctrl+1")));
    QVERIFY(!shortcutPage.contains(QStringLiteral("Ctrl+1 / Ctrl+2")));
    QVERIFY(shortcutPage.contains(QStringLiteral("Ctrl+R")));
    QVERIFY(shortcutPage.contains(QStringLiteral("Ctrl+M")));
    QVERIFY(shortcutPage.contains(QStringLiteral("Ctrl+K")));
    // 即时生效语义保留轻量说明，置于侧栏底部而非顶栏绿色徽章
    QVERIFY(page2.contains(QStringLiteral("id: autoSaveHint")));
    QVERIFY(page2.contains(QStringLiteral("修改自动保存")));
    // UX-PS-04：告警阈值个性化，默认值与旧硬编码一致（声明随 B1 迁入 Store.qml）
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property real alarmDescentRateMps: 2.0")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property real alarmLowAltM: 15")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property int alarmHomeDistM: 0")));
    QVERIFY(page2.contains(QStringLiteral("store.alarmDescentRateMps = v")));
    // 设置搜索保留；“最近访问”胶囊条与主列表重复且折行，已退役防回潮
    QVERIFY(page2.contains(QStringLiteral("function searchCategories(query)")));
    QVERIFY(page2.contains(QStringLiteral("id: settingsSearchField")));
    QVERIFY(!page2.contains(QStringLiteral("id: recentCategoryRow")));
    QVERIFY(!page2.contains(QStringLiteral("function recordRecentCategory(key)")));
    QVERIFY(page2.contains(QStringLiteral("settingsSearchFound")));
    QVERIFY(page2.contains(QStringLiteral("无匹配 — 试 图传/罗盘/剩余电量")));
    // U8（2026-12-15）：搜索从分类级扩到控件级——分类内按控件文案定位、
    // 滚动到命中项并瞬时高亮；输入防抖（控件树遍历不能逐字跑）
    QVERIFY(page2.contains(QStringLiteral("function searchControlInPage(index, q)")));
    QVERIFY(page2.contains(QStringLiteral("function findTextItem(item, q, depth)")));
    QVERIFY(page2.contains(QStringLiteral("id: searchHitFlash")));
    QVERIFY(page2.contains(QStringLiteral("id: searchDebounce")));
    QVERIFY(page2.contains(QStringLiteral("page.contentY = Math.max(0, Math.min(")));
    QVERIFY(page2.contains(QStringLiteral("placeholderText: \"搜索设置（分类或选项）\"")));
    // U10（2026-12-15）：图源选择器旁常显离线覆盖范围（高德才有离线包）
    QVERIFY(page2.contains(QStringLiteral("离线包（瓦片预下载）只覆盖高德路网/卫星")));
    QVERIFY(page2.contains(QStringLiteral("当前图源不是高德：已下载的离线包只覆盖高德瓦片")));
    // UX-EM-06：主空态一律“说明 + 下一步”，不再只有名词
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/CommandPalettePopup.qml"))
            .contains(QStringLiteral("没有匹配的动作 — 换个关键词")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MissionFileDialog.qml"))
            .contains(QStringLiteral("目录下暂无航线 — 先保存当前航线")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/ParamPanel.qml"))
            .contains(QStringLiteral("无匹配项 — 换个关键词")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MessageCenterPopup.qml"))
            .contains(QStringLiteral("暂无消息 — 告警、飞控消息与操作结果")));
    // 场景预设与低光一键组合已随设置去重退役（与主题/字号/减少动效重叠）
    QVERIFY(!source.contains(QStringLiteral("function applyScenePreset(key)")));
    QVERIFY(!page2.contains(QStringLiteral("scenePresetRequested")));
    QVERIFY(!page2.contains(QStringLiteral("text: \"场景预设\"")));
    QVERIFY(!page2.contains(QStringLiteral("text: \"低光模式\"")));
    // UX-EF-08：本次飞行分段（解锁→上锁），消息中心与录像列表同源筛选
    QVERIFY(source.contains(QStringLiteral("property double flightSessionStartMs: 0")));
    QVERIFY(source.contains(QStringLiteral("function trackFlightSession(armed)")));
    QVERIFY(source.contains(QStringLiteral("sessionStartMs: root.flightSessionStartMs")));
    const QString msgPopup = qmlSource(
        QStringLiteral(":/qml/components/MessageCenterPopup.qml"));
    QVERIFY(msgPopup.contains(QStringLiteral("property double sessionStartMs: 0")));
    QVERIFY(msgPopup.contains(QStringLiteral("Accessible.name: \"只看本次飞行消息\"")));
    QVERIFY(page2.contains(QStringLiteral("property bool recordingsSessionOnly: false")));
    QVERIFY(page2.contains(QStringLiteral("Number(list[i].modifiedMs)")));
    // 曲线同源：样本与事件线一起裁到会话起点之后
    QVERIFY(source.contains(QStringLiteral("property bool chartSessionOnly: false")));
    QVERIFY(source.contains(QStringLiteral(
        "if (!chartSessionOnly || flightSessionStartMs <= 0)")));
    // 曲线页"只看本次"按钮随 B2 迁入 views/ChartPage.qml（2026-12-16）
    QVERIFY(qmlSource(QStringLiteral(":/qml/views/ChartPage.qml")).contains(
        QStringLiteral("Accessible.name: \"曲线只显示本次飞行采样\"")));
    QVERIFY(source.contains(QStringLiteral(
        "root.chartSessionOnly && root.flightSessionStartMs > 0")));
    // UX-ER-07：录像删除进回收站（7 天），列表上方给撤销入口
    QVERIFY(page2.contains(QStringLiteral("property string lastDeletedRecording")));
    QVERIFY(page2.contains(QStringLiteral("text: \"撤销删除\"")));
    QVERIFY(page2.contains(QStringLiteral("recorder.restoreRecording(")));
    // UX-ER-08：一键诊断包（脱敏 JSON；复用 ChartExporter.exportProfile）
    QVERIFY(source.contains(QStringLiteral("function exportDiagnosticsBundle()")));
    QVERIFY(source.contains(QStringLiteral("id: \"diagnostics.export\"")));
    QVERIFY(source.contains(QStringLiteral("diagnostics_\" + Qt.formatDateTime")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.exportProfile(name, bundle)")));
    const QString aboutPage = qmlSource(
        QStringLiteral(":/qml/components/SettingsAboutPage.qml"));
    QVERIFY(aboutPage.contains(QStringLiteral("text: \"导出诊断包\"")));
    QVERIFY(page2.contains(QStringLiteral("exportDiagnostics: root.exportDiagnostics")));
    // 脱敏：诊断包设置块不得带设备地址/视觉地址/图传 URL
    QVERIFY(!source.contains(QStringLiteral("deviceHost: s.deviceHost")));
    QVERIFY(!source.contains(QStringLiteral("visionEndpoint: s.visionEndpoint")));
    // UX-ER-01：关于页可重新运行接入向导
    QVERIFY(page2.contains(QStringLiteral("rerunOnboarding")));

    // ---- 低电告警阈值消费点保留（键名不迁移，Theme.batteryTier 唯一输入）----
    QVERIFY(source.contains(QStringLiteral("appSettings.fleetLowBatteryPct")));
    // 低电阈值字段在「通用 → 告警与声音」（键名与范围不变）
    QVERIFY(page2.contains(QStringLiteral("text: \"低电告警阈值\"")));
    QVERIFY(page2.contains(QStringLiteral("store.fleetLowBatteryPct = v")));
}

// 动效契约（impeccable animate，2026-10-15）：动效只传达状态、全部
// ≤240ms OutCubic、零装饰（PRODUCT.md：不采用与飞行任务无关的视觉效果）。
//   1. 设置页入场 = 淡入 + 上浮 240ms（全应用最大视图切换的 hero 档），
//      退场瞬时（visible=false 语义不被拦截，测试探针依赖）；
//   2. 页签/分类切换 = 内容淡入 150ms（主界面 + 设置页两处）；
//   3. 模态层（9 Dialog + 1 Popup）= 入场淡入+2% 缩放 180ms、退场 130ms；
//   4. 选中/悬停反馈 = 90ms 色变（ActionButton，与按钮既有惯例同档）；
//   5. 告警徽章边框 = 150ms 色变（GPS/电池，状态引导不延迟感知）；
//   6. 设置页反馈层（impeccable animate 2026-10-20）= 错误提示淡入 120ms
//      （图传/数传两处）、状态点色变 150ms（图传/链路两处）、缓存占用条
//      渐显 150ms + 宽度 240ms，全部 OutCubic（页内不再允许 OutQuad）。
void TestMapQml::motionContractIsPresent()
{
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!mainSrc.isEmpty(), "main.qml must be available to the test");
    // 模态层开合（critique 收敛后）：6 Dialog + 2 Popup（告警列表 / 消息中心）
    // 全部走共享 PopupEnter/ExitTransition 组件（2026-11-13 图传地址/曲线序列/
    // 方案存档三个对话框删除后由 11 降为 9；2026-11-27 消息中心 +1 → 10；
    // 2026-11-30 控制确认弹窗与全屏告警浮层删除 → 8；
    // 内联 Transition 逐字节复制已消灭，内联应为零）
    // 消息中心弹层已拆为独立组件（S-43）：过渡计数跨 main + 组件
    // 顶栏（含告警列表弹层）与航线页（三个确认/差异对话框）同批拆分，
    // 过渡计数同样跨文件累加
    const QString motionMsgPopup = qmlSource(
        QStringLiteral(":/qml/components/MessageCenterPopup.qml"));
    const QString motionTopBar = qmlSource(
        QStringLiteral(":/qml/components/TopBar.qml"));
    const QString motionWaypoint = qmlSource(
        QStringLiteral(":/qml/components/WaypointPage.qml"));
    QVERIFY2(!motionTopBar.isEmpty() && !motionWaypoint.isEmpty(),
             "TopBar.qml / WaypointPage.qml must be available to the test");
    // 8 → 9：G1（2026-12-03）视频区图传预设下拉弹层；9 → 10：ER-02 失败诊断弹层
    // 10 → 11：EF-05 地图右键菜单 + EF-02 命令面板（其中一处弹层此前已合并计数）
    // 11 → 12：EM-02 任务小结卡；12 → 13：ER-06 会话恢复卡
    // 2026-12-14 弹层拆分第二批：航线文件/离线包/退出确认三组过渡随之迁出；
    // 第三批再迁出任务小结/会话恢复/命令面板/地图右键菜单四组（总数不变）
    const QString motionMissionDlg =
        qmlSource(QStringLiteral(":/qml/components/MissionFileDialog.qml"));
    const QString motionOfflineDlg =
        qmlSource(QStringLiteral(":/qml/components/OfflinePackDialog.qml"));
    const QString motionExitDlg =
        qmlSource(QStringLiteral(":/qml/components/ExitConfirmDialog.qml"));
    const QString motionSummary =
        qmlSource(QStringLiteral(":/qml/components/MissionSummaryPopup.qml"));
    const QString motionSession =
        qmlSource(QStringLiteral(":/qml/components/SessionRestorePopup.qml"));
    const QString motionPalette =
        qmlSource(QStringLiteral(":/qml/components/CommandPalettePopup.qml"));
    const QString motionMapMenu =
        qmlSource(QStringLiteral(":/qml/components/MapContextMenu.qml"));
    // 第四批：视频区两个弹层（预设快切 / 失败诊断）
    const QString motionVideoFail =
        qmlSource(QStringLiteral(":/qml/components/VideoFailurePopup.qml"));
    const QString motionVideoPreset =
        qmlSource(QStringLiteral(":/qml/components/VideoPresetPopup.qml"));
    QVERIFY2(!motionMissionDlg.isEmpty() && !motionOfflineDlg.isEmpty()
             && !motionExitDlg.isEmpty() && !motionSummary.isEmpty()
             && !motionSession.isEmpty() && !motionPalette.isEmpty()
             && !motionMapMenu.isEmpty() && !motionVideoFail.isEmpty()
             && !motionVideoPreset.isEmpty(),
             "dialog/popup components must be available to the test");
    QVERIFY(mainSrc.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionMsgPopup.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionTopBar.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionWaypoint.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionMissionDlg.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionOfflineDlg.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionExitDlg.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionSummary.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionSession.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionPalette.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionMapMenu.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionVideoFail.count(QStringLiteral("enter: PopupEnterTransition"))
            + motionVideoPreset.count(QStringLiteral("enter: PopupEnterTransition")) == 13);
    QVERIFY(mainSrc.count(QStringLiteral("exit: PopupExitTransition"))
            + motionMsgPopup.count(QStringLiteral("exit: PopupExitTransition"))
            + motionTopBar.count(QStringLiteral("exit: PopupExitTransition"))
            + motionWaypoint.count(QStringLiteral("exit: PopupExitTransition"))
            + motionMissionDlg.count(QStringLiteral("exit: PopupExitTransition"))
            + motionOfflineDlg.count(QStringLiteral("exit: PopupExitTransition"))
            + motionExitDlg.count(QStringLiteral("exit: PopupExitTransition"))
            + motionSummary.count(QStringLiteral("exit: PopupExitTransition"))
            + motionSession.count(QStringLiteral("exit: PopupExitTransition"))
            + motionPalette.count(QStringLiteral("exit: PopupExitTransition"))
            + motionMapMenu.count(QStringLiteral("exit: PopupExitTransition"))
            + motionVideoFail.count(QStringLiteral("exit: PopupExitTransition"))
            + motionVideoPreset.count(QStringLiteral("exit: PopupExitTransition")) == 13);
    QVERIFY(mainSrc.count(QStringLiteral("enter: Transition")) == 0);
    QVERIFY(mainSrc.count(QStringLiteral("exit: Transition")) == 0);
    // 主界面页签切换淡入
    QVERIFY(mainSrc.contains(QStringLiteral("id: detailPageFade")));
    QVERIFY(mainSrc.contains(QStringLiteral("onCurrentIndexChanged: detailPageFade.restart()")));
    // 告警列表下拉自顶缘展开（弹层随顶栏迁入 TopBar）
    QVERIFY(motionTopBar.contains(QStringLiteral("transformOrigin: Item.Top")));

    const QString settings = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settings.isEmpty(), "SettingsPage.qml must be available to the test");
    // 设置页入场（hero 档 240ms）+ 分类切换淡入
    QVERIFY(settings.contains(QStringLiteral("id: pageEnter")));
    QVERIFY(settings.contains(QStringLiteral("id: categoryFade")));
    // 240ms OutCubic：入场淡入/入场上浮已按"减少动效"门控（表达式不计入
    // 字面量）；余下仅缓存条宽度一处保留字面量。
    QVERIFY(settings.count(QStringLiteral("duration: 240; easing.type: Easing.OutCubic")) == 1);
    QVERIFY(settings.count(QStringLiteral("duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic")) == 2);
    // 反馈层：错误提示淡入三处（端口/串口 hint + 白名单 hint，2026-10-31
    // 同层第三处）、状态点色变两处；150ms 字面量余缓存条渐显一处，
    // 分类切换淡入已按减少动效门控。
    QVERIFY(settings.count(QStringLiteral("duration: 120; easing.type: Easing.OutCubic")) == 3);
    QVERIFY(settings.count(QStringLiteral("duration: 150; easing.type: Easing.OutCubic")) == 1);
    QVERIFY(settings.count(QStringLiteral("duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic")) == 1);
    QVERIFY(settings.count(QStringLiteral("Behavior on color { ColorAnimation { duration: 150 } }")) == 2);
    // 减少动效（无障碍）：开关 UI + Theme 注入 + 共享弹层过渡门控三件齐
    QVERIFY(settings.contains(QStringLiteral("store.reduceMotion = checked")));
    const QString themeSrc = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY(themeSrc.contains(QStringLiteral("property bool reduceMotion: false")));
    QVERIFY(mainSrc.contains(QStringLiteral("property: \"reduceMotion\"")));
    const QString popupEnter = qmlSource(QStringLiteral(":/qml/components/PopupEnterTransition.qml"));
    QVERIFY(popupEnter.contains(QStringLiteral("Theme.reduceMotion ? 0 : 180")));
    // 告警呼吸脉冲属状态传达，不随减少动效关闭（消费点在安全条组件内）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
            .contains(QStringLiteral("duration: 350")));
    // 全页统一 OutCubic，OutQuad 残留即回归
    QVERIFY(!settings.contains(QStringLiteral("Easing.OutQuad")));
    // 退场保持瞬时（visible=false 不被拦截——探针依赖该语义）
    QVERIFY(settings.contains(QStringLiteral("visible = false")) == false);
    // 间距令牌化（impeccable layout 2026-10-20）：设置页行距收编 spaceTight
    QVERIFY(settings.contains(QStringLiteral("spacing: Theme.spaceTight")));

    // 90ms 选中/悬停色变：消费方改为 ActionButton（FleetDrawer 已随恒单机
    // 化删除，按钮既有惯例同档继续守护）
    const QString actionBtn = qmlSource(QStringLiteral(":/qml/components/ActionButton.qml"));
    QVERIFY(actionBtn.contains(QStringLiteral("Behavior on color { ColorAnimation { duration: 90 } }")));

    const QString batt = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY(batt.contains(QStringLiteral("Behavior on border.color { ColorAnimation { duration: 150 } }")));
    const QString gps = qmlSource(QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    QVERIFY(gps.contains(QStringLiteral("Behavior on border.color { ColorAnimation { duration: 150 } }")));
}

// 令牌漂移契约（impeccable polish 2026-10-20）：本轮把散落的色值字面量、
// spacing:6 惯例、FleetPanel 字号魔数与三处裸 CheckBox 全部收敛。本用例
// 是回归守护——任何一项回退到字面量/裸控件即失败。
// 分类根因：裸 CheckBox = one-off（表单词汇缺员，补 ThemeCheckBox 第三员）；
// 色值/间距/字号 = missing token（新令牌 markerWhite/overlayBtnPressed/
// overlayBtnHover/waypointExecTint/healthOk/healthBad/healthUnknown/spacePill）。
void TestMapQml::tokenDriftContractIsPresent()
{
    // ---- Theme：新令牌齐备 ----
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");
    QVERIFY(theme.contains(QStringLiteral("readonly property color markerWhite")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color overlayBtnPressed")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color overlayBtnHover")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color waypointExecTint")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color healthOk")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color healthBad")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color healthUnknown")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int spacePill: 6")));

    // ---- 表单词汇第三员注册（qmldir + qrc 双登记，缺一个加载即失败）----
    const QString qmldir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY(qmldir.contains(QStringLiteral("ThemeCheckBox 1.0 ThemeCheckBox.qml")));
    const QString checkBox = qmlSource(QStringLiteral(":/qml/components/ThemeCheckBox.qml"));
    QVERIFY2(!checkBox.isEmpty(), "ThemeCheckBox.qml must be available to the test");
    // BND-2 坑惯例：组件自身不写 checked，调用方只读绑定 + onToggled
    QVERIFY(!checkBox.contains(QStringLiteral("control.checked =")));

    // ---- main.qml：裸控件/色值/占位符三类漂移清零 ----
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    // " CheckBox {"（前导空格）只匹配裸 CheckBox，不误伤 ThemeCheckBox
    QVERIFY(mainSrc.count(QStringLiteral(" CheckBox {")) == 0);
    // 控制区的确认勾选随右栏第三行迁入 ControlPanel.qml（2026-12-14），
    // 求和高必须把它算进去——否则拆分即"丢一个勾选框"。
    QVERIFY(mainSrc.count(QStringLiteral(" ThemeCheckBox {"))
            + qmlSource(QStringLiteral(":/qml/components/OfflinePackDialog.qml"))
                  .count(QStringLiteral(" ThemeCheckBox {"))
            + qmlSource(QStringLiteral(":/qml/components/ControlPanel.qml"))
                  .count(QStringLiteral(" ThemeCheckBox {")) == 3);
    QVERIFY(!mainSrc.contains(QStringLiteral("#1F38BDF8")));
    QVERIFY(!mainSrc.contains(QStringLiteral("#FFFFFFFF")));
    // 执行航点着色消费点随航线页迁入 WaypointPage（S-43）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/WaypointPage.qml"))
            .contains(QStringLiteral("Theme.waypointExecTint")));
    QVERIFY(mainSrc.count(QStringLiteral("Theme.markerWhite"))
            + qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                  .count(QStringLiteral("Theme.markerWhite")) >= 4);
    // UI 空态占位统一 "—"（仪表带 "--" 是航空等宽惯例，属组件级例外）
    QVERIFY(!mainSrc.contains(QStringLiteral("\"--\"")));
    // spacing:6 惯例全部令牌化（"spacing: 6" 后无数字，spacing: 64 不存在）
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 6")));

    // ---- 组件侧令牌化 ----
    const QString mapTool = qmlSource(QStringLiteral(":/qml/components/MapToolButton.qml"));
    QVERIFY(!mapTool.contains(QStringLiteral("#E60B1220")));
    QVERIFY(!mapTool.contains(QStringLiteral("#E62B3A52")));
    QVERIFY(mapTool.contains(QStringLiteral("Theme.overlayBtnPressed")));
    const QString health = qmlSource(QStringLiteral(":/qml/components/HealthMatrix.qml"));
    QVERIFY(!health.contains(QStringLiteral("#2934D399")));
    QVERIFY(!health.contains(QStringLiteral("#33F87171")));
    QVERIFY(!health.contains(QStringLiteral("#2494A3B8")));
    QVERIFY(health.contains(QStringLiteral("Theme.healthOk")));
    QVERIFY(!health.contains(QStringLiteral("spacing: 6")));
    // FleetPanel.qml 已随恒单机化删除（2026-11-12），令牌化清查不再覆盖它
    QVERIFY2(qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml")).isEmpty(),
             "FleetPanel.qml must stay retired (single-uav)");
    const QString settings = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY(!settings.contains(QStringLiteral("spacing: 6")));
    const QString telemetryRow = qmlSource(QStringLiteral(":/qml/components/TelemetryRow.qml"));
    QVERIFY(!telemetryRow.contains(QStringLiteral("spacing: 6")));

    // ---- 间距体系收敛（impeccable layout 2026-10-20）----
    // spaceTight(2) 行距档进令牌；main.qml 脱网格/在网格间距字面量清零
    //（spacing: 0 是"无间距"语义，允许字面量）。
    QVERIFY(theme.contains(QStringLiteral("readonly property int spaceTight: 2")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 14")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 10")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 16")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 8")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 7")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 5")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 3")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 2")));
    QVERIFY(!mainSrc.contains(QStringLiteral("spacing: 4")));
    // 顶栏告警条：文字/角标/健康摘要收进 RowLayout（1024 叠字缺陷的回归守护，
    // AGENTS.md"同锚点多 chip 必须进 Row"）——旧 fill-text + 右锚结构不得回退；
    // 告警条随 S-43 迁入 TopBar
    const QString tokenTopBar = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!tokenTopBar.isEmpty(), "TopBar.qml must be available to the test");
    QVERIFY(tokenTopBar.contains(QStringLiteral("id: alarmBarRow")));
    QVERIFY(!tokenTopBar.contains(QStringLiteral(
        "anchors.leftMargin: Theme.spaceMD; anchors.rightMargin: Theme.spaceSM")));
    // 组件侧行距/边距令牌化
    const QString tcard = qmlSource(QStringLiteral(":/qml/components/TelemetryCard.qml"));
    QVERIFY(tcard.contains(QStringLiteral("spacing: Theme.spaceTight")));
}

// 动力页签契约（2026-10-22 参考件 DroneMotorPanel 移植）：
//   1. 页签接线：DetailTabButton "动力" + StackLayout 动力页（MotorPanel 实例
//      绑 VehicleState.motors/motorsRevision/motorsValid + 电池属性）；
//   2. 真实状态优先：motors 分字段带 valid 位，电调不发遥测时对应项
//      显示 "—"；环表 RPM→PWM 档降级；无源整卡 "等待数据"；
//   3. revision 显式刷新：QVariantList 读取不建立绑定依赖，10Hz 包
//      不重建卡片 delegate（AGENTS 数据模型约定）。
void TestMapQml::motorPanelContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 页签与页面接线（动力页随 B2 迁入 views/PowerPage.qml，2026-12-16）
    QVERIFY(source.contains(QStringLiteral("DetailTabButton { label: \"动力\"")));
    const QString mpPowerPageSrc = qmlSource(QStringLiteral(":/qml/views/PowerPage.qml"));
    QVERIFY2(!mpPowerPageSrc.isEmpty(), "PowerPage.qml must be available to the test");
    QVERIFY(mpPowerPageSrc.contains(QStringLiteral("MotorPanel {")));
    QVERIFY(mpPowerPageSrc.contains(QStringLiteral("vehicle.motors")));
    QVERIFY(mpPowerPageSrc.contains(QStringLiteral("vehicle.motorsRevision")));
    QVERIFY(mpPowerPageSrc.contains(QStringLiteral("vehicle.motorsValid")));

    const QString panel = qmlSource(
        QStringLiteral(":/qml/components/MotorPanel.qml"));
    QVERIFY2(!panel.isEmpty(), "MotorPanel.qml must be available to the test");
    // 无效态契约：分字段 valid + 无源 "等待数据"（不伪装读数）
    QVERIFY(panel.contains(QStringLiteral("property bool motorsValid")));
    QVERIFY(panel.contains(QStringLiteral("property int motorsRevision")));
    QVERIFY(panel.contains(QStringLiteral("等待数据")));
    QVERIFY(panel.contains(QStringLiteral("pwmValid")));
    QVERIFY(panel.contains(QStringLiteral("rpmValid")));
    // 环表 RPM→PWM 档降级链
    QVERIFY(panel.contains(QStringLiteral("gaugeMax = 10000")));
    QVERIFY(panel.contains(QStringLiteral("gaugeMax = 100")));
    // 环表 3/4 环缺口朝下（2026-10-23 图2 定稿）：读数进底部缺口区，
    // 指针不穿中央 title/数值（全环档重叠根因）
    QVERIFY(panel.contains(QStringLiteral("arcSpan: 0.75")));
    QVERIFY(panel.contains(QStringLiteral("arcStart: 0.625")));
    // revision 驱动显式刷新（QVariantList 不建绑定依赖）
    QVERIFY(panel.contains(QStringLiteral("onMotorsRevisionChanged: _refreshCards()")));
    // 读屏语义进卡片（含无效项 "未知" 表达）
    QVERIFY(panel.contains(QStringLiteral("Accessible.name")));
    QVERIFY(panel.contains(QStringLiteral("未知")));
}

// 链路页签契约（2026-10-22 参考件 DroneLink 移植）：
//   1. 页签接线：DetailTabButton "链路" + LinkPanel 实例绑 RADIO_STATUS
//      组与 MAVLink 链路状态；
//   2. 量纲不伪装：RADIO_STATUS.rssi 是 0~254 相对值，表盘/读数按归一
//      百分比呈现（*100/254 与顶栏徽章同一真相），不得回退 dBm；
//   3. 无源项零呈现：延迟/带宽/频段信道无协议数据源，面板内不得出现；
//   4. 罗盘卡：CompassGauge 实例位于第二行右列遥测三卡（2026-11-17
//      三行改版，航向与姿态分列两行），窄栏 600 断点由第一行 PFD
//      挂载判据承担。
void TestMapQml::linkPanelContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 页签与页面接线（链路页随 B2 迁入 views/LinkPage.qml，2026-12-16）
    QVERIFY(source.contains(QStringLiteral("DetailTabButton { label: \"链路\"")));
    const QString lpLinkPageSrc = qmlSource(QStringLiteral(":/qml/views/LinkPage.qml"));
    QVERIFY2(!lpLinkPageSrc.isEmpty(), "LinkPage.qml must be available to the test");
    QVERIFY(lpLinkPageSrc.contains(QStringLiteral("LinkPanel {")));
    QVERIFY(lpLinkPageSrc.contains(QStringLiteral("vehicle.radioRssi")));
    QVERIFY(lpLinkPageSrc.contains(QStringLiteral("vehicle.radioRemoteRssi")));
    QVERIFY(lpLinkPageSrc.contains(QStringLiteral("linkStateText: activeDroneLink")));

    // 罗盘卡（2026-11-17 三行改版）：罗盘迁入第二行右列遥测三卡（图六稿），
    // 原"罗盘融合 PFD 行"退役——航向与姿态/速度/高度分列两行，PFD 在
    // 第一行（pfdInstrument 先于罗盘出现）；窄栏 600 断点由 PFD 挂载
    // 判据承担（本函数末尾锚定）
    // 罗盘随四格田字迁入 TelemetryQuad（2026-12-14 拆分）：主文件锚定
    // "四格实例在 PFD 之后"，组件内锚定 CompassGauge 实例。
    // 2026-12-14 第六批：PFD 随右栏第一行迁入 RightTopArea.qml，顺序改为
    // 锚定"四格实例在第一行实例之后"。
    const QString rtopSrc = qmlSource(
        QStringLiteral(":/qml/components/RightTopArea.qml"));
    QVERIFY2(!rtopSrc.isEmpty(), "RightTopArea.qml must be available to the test");
    const int pfdPos = source.indexOf(QStringLiteral("RightTopArea {"));
    const int quadPos = source.indexOf(QStringLiteral("TelemetryQuad {"));
    const QString quadSrc = qmlSource(
        QStringLiteral(":/qml/components/TelemetryQuad.qml"));
    QVERIFY2(pfdPos >= 0 && quadPos > pfdPos,
             "compass card (TelemetryQuad) must follow the row-1 DronePFD (2026-11-17)");
    QVERIFY(quadSrc.contains(QStringLiteral("CompassGauge {")));
    QVERIFY(rtopSrc.contains(
        QStringLiteral("!(host && host.contentSwapped) && controlPanelWidth >= 600")));

    const QString panel = qmlSource(
        QStringLiteral(":/qml/components/LinkPanel.qml"));
    QVERIFY2(!panel.isEmpty(), "LinkPanel.qml must be available to the test");
    // 无效态与归一算法（不伪装 dBm）
    QVERIFY(panel.contains(QStringLiteral("property bool radioValid")));
    QVERIFY(panel.contains(QStringLiteral("等待数据")));
    QVERIFY(panel.contains(QStringLiteral("raw * 100 / 254")));
    // 五格信号条与双卡读数
    QVERIFY(panel.contains(QStringLiteral("barCount")));
    QVERIFY(panel.contains(QStringLiteral("remoteRssiRaw")));
    // 环表已退役（2026-11-18 截图审查改版）：SegmentedRing 隐式高 130
    // 在真机渲染稳定占 ~150px（Item 布局 100、clip 无效），把卡底三小
    // 指标挤出卡外。改用固定 96 高图形区（fontRingValue 大读数 + 五格
    // 信号条 12+index*8），高度完全可控。零实例断言防环表复活。
    QVERIFY2(panel.count(QStringLiteral("SegmentedRing {")) == 0,
             "SegmentedRing must stay retired from LinkPanel (2026-11-18)");
    QVERIFY(panel.count(QStringLiteral("RingGauge {")) == 0);
    QVERIFY(panel.count(QStringLiteral("height: 12 + index * 8")) == 2);
    QVERIFY(panel.count(QStringLiteral("font.pixelSize: Theme.fontRingValue")) == 2);
    // 无源项零呈现（参考件的编造数据面不得回流——锚定字符串字面量，
    // 头注释的合规说明不算回流）
    QVERIFY2(!panel.contains(QStringLiteral("\"dBm\"")),
             "dBm is fabricated for RADIO_STATUS");
    QVERIFY2(!panel.contains(QStringLiteral("Mbps")), "throughput has no data source");
    QVERIFY2(!panel.contains(QStringLiteral("频段")), "band has no data source");
    // 读屏语义
    QVERIFY(panel.contains(QStringLiteral("Accessible.name")));

    // QUAL-03（2026-12-03）：卡片外壳与统计行已组件化——
    // 5 张卡（本地/远端/MAVLink/图传/窄栏摘要）走 StatCard，
    // 10 组标签—读数行走 StatRow；组件必须登记 qmldir（缺条目加载即失败）
    const QString qmldir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY(qmldir.contains(QStringLiteral("StatCard 1.0 StatCard.qml")));
    QVERIFY(qmldir.contains(QStringLiteral("StatRow 1.0 StatRow.qml")));
    QCOMPARE(panel.count(QStringLiteral("StatCard {")), 5);
    QCOMPARE(panel.count(QStringLiteral("StatRow {")), 10);
    const QString statCard = qmlSource(QStringLiteral(":/qml/components/StatCard.qml"));
    QVERIFY2(!statCard.isEmpty(), "StatCard.qml must be packaged");
    QVERIFY(statCard.contains(QStringLiteral("default property alias content:")));
    QVERIFY(statCard.contains(QStringLiteral("property bool headerRightMono: true")));
    const QString statRow = qmlSource(QStringLiteral(":/qml/components/StatRow.qml"));
    QVERIFY2(!statRow.isEmpty(), "StatRow.qml must be packaged");
    QVERIFY(statRow.contains(QStringLiteral("property color valueColor")));
}

void TestMapQml::droneBatteryContractIsPresent()
{
    // 组件登记（qmldir；qrc 缺条目 = 探针/冒烟加载即失败，文本测不到）
    const QString qmldir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY(qmldir.contains(QStringLiteral("DroneBattery 1.0 DroneBattery.qml")));

    const QString comp = qmlSource(
        QStringLiteral(":/qml/components/DroneBattery.qml"));
    QVERIFY2(!comp.isEmpty(), "DroneBattery.qml must be available to the test");
    // 数据语义：-1 未报告哨兵（与 VehicleState/BatteryBadge 一致）+
    // 分档统一走 Theme.batteryTierColor（低电阈值可配，2026-11-06）
    QVERIFY(comp.contains(QStringLiteral("property int percent: -1")));
    QVERIFY(comp.contains(QStringLiteral("Theme.batteryTierColor(percent, lowPct)")));
    // 真实状态优先：余量未报告显示 "—" 不伪装 0%；invalid 走占位读数 +
    // 状态行单份"无数据"（2026-10-24 用户决策去整件遮罩——遮罩曾与状态
    // 行形成同屏双份提示；禁遮罩回流）
    QVERIFY(comp.contains(QStringLiteral("余量未报告")));
    QVERIFY(comp.contains(QStringLiteral("root.known ? Theme.textPrimary : Theme.textSecondary")));
    QVERIFY2(!comp.contains(QStringLiteral("Theme.hudMask")),
             "invalid overlay mask was removed 2026-10-24; do not reintroduce");
    // 合规改造守护：参考件的 Window 演示壳/模拟驱动/游离色/第三方 import
    // 不得回流（锚定字符串字面量，头注释的合规说明不算回流）
    QVERIFY2(!comp.contains(QStringLiteral("Window {")),
             "demo Window shell must not survive the port");
    QVERIFY2(!comp.contains(QStringLiteral("Timer {")),
             "simulated driver must not survive the port");
    QVERIFY2(!comp.contains(QStringLiteral("#2ecb7f")),
             "reference free-color must not survive the port");
    QVERIFY2(!comp.contains(QStringLiteral("QtQuick.Shapes")),
             "Shapes is unused by this component");
    QVERIFY2(!comp.contains(QStringLiteral("QtGraphicalEffects")),
             "graphical effects are not needed by this component");
    QVERIFY2(!comp.contains(QStringLiteral("Consolas")),
             "font family must come from Theme.fontFamilyMono");
    // 排版令牌 + 读屏语义
    QVERIFY(comp.contains(QStringLiteral("Theme.fontFamilyMono")));
    QVERIFY(comp.contains(QStringLiteral("Theme.fontRingValue")));
    QVERIFY(comp.contains(QStringLiteral("Accessible.name")));

    // main.qml：电池实例随四格田字迁入 TelemetryQuad（2026-12-14 拆分）——
    // 主文件零实例，组件内唯一实例，仍然直绑 VehicleState
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    const QString quadSrc = qmlSource(
        QStringLiteral(":/qml/components/TelemetryQuad.qml"));
    QVERIFY2(mainSrc.count(QStringLiteral("DroneBattery {")) == 0,
             "DroneBattery instance moved into TelemetryQuad (2026-12-14)");
    QVERIFY2(quadSrc.count(QStringLiteral("DroneBattery {")) == 1,
             "exactly one DroneBattery instance in the telemetry quad");
    QVERIFY(quadSrc.contains(
        QStringLiteral("host.vehicle.batteryRemaining")));
}

// 机体振动契约（2026-10-23 L3：VIBRATION 消费）：
//   曲线第四图实例（无效存 null 断线，不画 0 假线）+ 图选择行第四钮 +
//   详情"机体振动水平"行接线（valid 门控 "—"）+ CSV 导出列 + 配置弹窗分组。
// 采样→图/行的接线缺一即盲，文本契约锚定关键接线防静默丢失；
// 链路层遥测流请求（VIBRATION 1Hz）是行为语义，由
// tst_mavlinklink::requestsTelemetryStreamsAfterFirstHeartbeat 覆盖。
void TestMapQml::vibrationTelemetryContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 曲线第四图：实例 + 三序列字段定义 ----
    // 第四图实例随 B2 迁入 views/ChartPage.qml（2026-12-16）
    const QString vibChartPageSrc = qmlSource(QStringLiteral(":/qml/views/ChartPage.qml"));
    QVERIFY2(!vibChartPageSrc.isEmpty(), "ChartPage.qml must be available to the test");
    QVERIFY(vibChartPageSrc.contains(QStringLiteral("id: vibrationChart")));
    QVERIFY(vibChartPageSrc.contains(QStringLiteral("windowLabel: \"机体振动 X/Y/Z\"")));
    QVERIFY(source.contains(QStringLiteral("property var chartVibFields")));
    QVERIFY(vibChartPageSrc.contains(
        QStringLiteral("visible: chartIndex === 3")));
    QVERIFY(vibChartPageSrc.contains(QStringLiteral("{ idx: 3, label: \"振动\" }")));

    // ---- 采样：vibrationValid 门控，无效存 null（断线语义，不伪装 0）----
    QVERIFY(source.contains(
        QStringLiteral("vibx: v && v.vibrationValid ? v.vibrationX : null")));
    QVERIFY(source.contains(
        QStringLiteral("viby: v && v.vibrationValid ? v.vibrationY : null")));
    QVERIFY(source.contains(
        QStringLiteral("vibz: v && v.vibrationValid ? v.vibrationZ : null")));

    // ---- CSV 导出：列与采样字段一一对应 ----
    QVERIFY(source.contains(QStringLiteral("vib_x_ms2")));
    QVERIFY(source.contains(QStringLiteral("s.vibz === null ? \"\" : s.vibz")));

    // ---- 序列配置分组（2026-11-13 迁设置页「遥测曲线」）：单一真相四处同源 ----
    const QString settingsVib = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY(settingsVib.contains(QStringLiteral("{ key: \"vib\",  title: \"机体振动\" }")));
    QVERIFY(source.contains(QStringLiteral("vib: root._cleanFieldDefs(root.chartVibFields)")));
    QVERIFY(source.contains(
        QStringLiteral("if (cfg.vib  && cfg.vib.length)  root.chartVibFields  = cfg.vib")));

    // ---- 详情行：valid 门控 "—" + 削波累计直读（不做差分估算）----
    // 振动行随 B2 迁入 views/DetailPage.qml（2026-12-16）
    const QString vibDetailSrc = qmlSource(QStringLiteral(":/qml/views/DetailPage.qml"));
    QVERIFY2(!vibDetailSrc.isEmpty(), "DetailPage.qml must be available to the test");
    QVERIFY(vibDetailSrc.contains(QStringLiteral("label: \"机体振动水平\"")));
    QVERIFY(vibDetailSrc.contains(QStringLiteral("vehicle.vibrationValid")));
    QVERIFY(vibDetailSrc.contains(QStringLiteral("v.vibrationClip0 + v.vibrationClip1 + v.vibrationClip2")));
}

// 机标与识别色契约（2026-11-12 恒单机化后收缩）：其他机标记层已物理
// 删除，本用例守护——当前机机标识别色（sysid 固定映射）、单层纯色规划
// 航线、Theme 识别色板、VehicleIcon 机形组件、下载覆盖保护与
// currentDroneKey 原子化；他机标记层断言防复活。
void TestMapQml::fleetMapMarkersContractIsPresent()
{
    // ---- main.qml：当前机标记 + 识别色接线 + 单层纯色航线 ----
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 他机标记层防复活（2026-11-12 删除；2026-12-14 地图块拆出后双源检查）
    QVERIFY2(!source.contains(QStringLiteral("id: otherVehicleMarker"))
             && !qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                    .contains(QStringLiteral("id: otherVehicleMarker")),
             "other-vehicle markers must stay removed (single-uav)");

    // 当前机识别色：sysid 固定映射（不再全员 accent）
    QVERIFY(source.contains(
        QStringLiteral("Theme.droneColor(activeDroneSysid)")));

    // 规划航线单层纯色（2026-11-11 用户决策：双层描边退役，颜色即身份）
    // ——蓝线 mapRoute 3px；mapRouteEdge 暗圈仅存于测距线（分析叠加）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("ctx.strokeStyle = Theme.mapRoute")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("ctx.lineWidth = 3")));

    // ---- Theme.qml：识别色板 + 映射单一真相 + 描边令牌 ----
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");
    QVERIFY(theme.contains(QStringLiteral("readonly property var droneColors")));
    QVERIFY(theme.contains(QStringLiteral("function droneColor(sysid)")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color mapRouteEdge")));

    // ---- VehicleIcon.qml：机形组件（2026-10-27 参考图定稿）----
    // qmldir + qrc 双登记（缺一个加载即失败）。渲染 = QtQuick.Shapes
    // 双层（白描边底 + 识别色填充）——Canvas 版实机暴露间歇性白板
    //（重绘时机竞态），Shapes 几何节点根治；path 静态、旋转走外层。
    const QString vicon = qmlSource(QStringLiteral(":/qml/components/VehicleIcon.qml"));
    QVERIFY2(!vicon.isEmpty(), "VehicleIcon.qml must be available to the test");
    QVERIFY(vicon.contains(QStringLiteral("import QtQuick.Shapes 1.12")));
    QVERIFY(vicon.contains(QStringLiteral("_planePath")));
    QVERIFY(vicon.count(QStringLiteral("PathSvg")) == 2);
    QVERIFY(!vicon.contains(QStringLiteral("Canvas {")));
    const QString qmldir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY(qmldir.contains(QStringLiteral("VehicleIcon 1.0 VehicleIcon.qml")));

    // ---- 下载覆盖保护 + currentDroneKey 原子化（2026-10-27 航线 bug）----
    // 下载以飞控为准覆盖本地：空任务不清本地编辑；覆盖前备份 _draft_backup
    // 下载处理随航线页迁入 WaypointPage（S-43，经 app 前缀访问根函数）
    const QString wpMarkers = qmlSource(QStringLiteral(":/qml/components/WaypointPage.qml"));
    QVERIFY2(!wpMarkers.isEmpty(), "WaypointPage.qml must be available to the test");
    QVERIFY(wpMarkers.contains(
        QStringLiteral("if (waypoints.length === 0) return")));
    QVERIFY(wpMarkers.contains(
        QStringLiteral("app.saveMissionAs(\"_draft_backup\")")));
    // currentDroneKey 判定+取值单绑定原子完成——经中间属性拼接会在
    // vehicle 失效瞬间拼出 "0" 并产生 missions/0/ 脏目录（实测）
    QVERIFY(source.contains(QStringLiteral(
        "(vehicle && vehicle.heartbeatValid && linkManager.linkState === 2)")));
    QVERIFY(source.contains(QStringLiteral(
        "? String(vehicle.sysid) : \"unassigned\"")));
}

// 航线双线契约（2026-10-31；2026-11-11 单层纯色化；2026-11-12 恒单机化
// 收缩）：飞控任务线（绿实线 = 上次上传/下载时刻的飞控实况快照）+ 本地
// 草稿线（蓝实线）——两线分叉即"未上传的修改"直接可见。他机草稿航线/
// 他机轨迹/他机飞控任务轮询已随恒单机化物理删除，断言防复活。
// 锚定快照沿（上传/下载/清除/切机）与刷新触发，防重构时静默丢失语义。
void TestMapQml::missionRoutesContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 状态与函数 ----
    QVERIFY(source.contains(QStringLiteral("property var _fcRoute: []")));
    QVERIFY(source.contains(QStringLiteral("property int fcRouteRev: 0")));
    QVERIFY(source.contains(QStringLiteral("function snapshotFcRoute(list)")));

    // ---- 快照沿：上传/下载成功 ----
    // 上传/下载成功回调随航线页迁入 WaypointPage（S-43），根函数经 app 调用
    const QString wpRoutes = qmlSource(QStringLiteral(":/qml/components/WaypointPage.qml"));
    QVERIFY2(!wpRoutes.isEmpty(), "WaypointPage.qml must be available to the test");
    QVERIFY(wpRoutes.contains(
        QStringLiteral("if (missionControl.uploadState === 2)")));
    QVERIFY(wpRoutes.contains(
        QStringLiteral("app.snapshotFcRoute(app.missionToVariantList())")));
    QVERIFY(wpRoutes.contains(QStringLiteral("app.snapshotFcRoute(waypoints)")));

    // ---- 清除飞控任务：挂起标记区分（commandState 与设置当前航点共用，
    // 不能见成功就清飞控线）----
    QVERIFY(source.contains(
        QStringLiteral("property bool _clearMissionPending: false")));
    QVERIFY(wpRoutes.contains(QStringLiteral("app._clearMissionPending = true")));
    QVERIFY(wpRoutes.contains(
        QStringLiteral("app._clearMissionPending = false")));
    QVERIFY(wpRoutes.contains(
        QStringLiteral("&& missionControl.commandState === 2")));

    // ---- 切机沿：飞控线清空（新机任务未知）；另一处清空在航线页（S-43）----
    QVERIFY(source.count(QStringLiteral("root._fcRoute = []"))
            + wpRoutes.count(QStringLiteral("app._fcRoute = []")) >= 2);

    // ---- 一键闭环收尾（2026-11-13 用户需求，Home 锚点）----
    // 末项非 RTL/LAND 时飞控按 MIS_DONE_BEHAVE（默认悬停）结束，不会回
    // Home——航线页给显式一键追加入口，起飞前检查同步提示（建议项）。
    QVERIFY(source.contains(QStringLiteral("function missionHasLandingTail()")));
    QVERIFY(source.contains(QStringLiteral("function appendHomeReturn()")));
    QVERIFY(source.contains(QStringLiteral("cmd: 20,")));
    QVERIFY(wpRoutes.contains(QStringLiteral("app.appendHomeReturn()")));
    QVERIFY(wpRoutes.contains(QStringLiteral(
        "text: \"闭环收尾 — 追加返航（回 Home 降落）\"")));
    QVERIFY(source.contains(QStringLiteral("{ name: \"任务收尾\"")));

    // ---- 他机层防复活（2026-11-12 恒单机化删除）----
    QVERIFY2(!source.contains(QStringLiteral("_otherRoutes")),
             "other draft routes must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("_otherFcRoutes")),
             "other fc routes must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("refreshOtherRoutes")),
             "other-route refresh must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("otherTrail")),
             "other-trail timer must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("fleetScan")),
             "fleet mission scan must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("downloadMissionFor")),
             "fleet mission polling must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("onOtherRoutesRevChanged"))
             && !qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                    .contains(QStringLiteral("onOtherRoutesRevChanged")),
             "other-route repaint trigger must stay removed (single-uav)");

    // ---- lineCanvas：触发沿 + 绘制 ----
    // handler 拼写守护：on_FcRouteRevChanged 形式加载即失败（qmlscene 实证）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("onFcRouteRevChanged:")));
    QVERIFY(!source.contains(QStringLiteral("on_FcRouteRevChanged"))
            && !qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                   .contains(QStringLiteral("on_FcRouteRevChanged")));
    // 虚线退役（2026-11-11 单层纯色决策——每机最多一条线，靠颜色区分；
    // 测距线 [8, 5] 是分析叠加语义，不在本断言射程）
    QVERIFY(!source.contains(QStringLiteral("ctx.setLineDash([6, 4])")));
    // 飞控线绿色 = Theme.success（与草稿 mapRoute 蓝区分）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("ctx.strokeStyle = Theme.success")));
    // 绘制顺序：飞控线 → 草稿线（草稿在最上，重合时遮住飞控线）
    const int fcPos = qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).indexOf(QStringLiteral("if (host._fcRoute.length > 1)"));
    const int draftPos = qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).indexOf(
        QStringLiteral("if (missionModelRef.count < 2) return"));
    QVERIFY2(fcPos > 0 && draftPos > fcPos,
             "route draw order must be: fc line -> draft line");

    // ---- 图例（航线页签）：色样与绘制同源；他机样已删除（防复活）----
    // 图例行随航线页迁入 WaypointPage（S-43）
    QVERIFY(wpRoutes.contains(QStringLiteral(
        "Rectangle { width: 14; height: 3; radius: 1; color: Theme.mapRoute }")));
    QVERIFY(wpRoutes.contains(QStringLiteral(
        "Rectangle { width: 14; height: 3; radius: 1; color: Theme.success }")));
    QVERIFY2(!source.contains(QStringLiteral("color: Theme.droneColor(1)"))
             && !wpRoutes.contains(QStringLiteral("color: Theme.droneColor(1)"))
             && !qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
                    .contains(QStringLiteral("color: Theme.droneColor(1)")),
             "legend other-vehicle swatch must stay removed (single-uav)");;
}

// 链路页契约（2026-11-11 路线 B；2026-11-12 恒单机化收缩）：多链路总览
// 卡与"当前机绑定链路"标识已物理删除——单链路后状态行 + 两张信号环卡
// 即全部实况。守护状态刻度三色与"监听中"文案锚（LinkState=1 恒为
// "监听中"，端口已开尚无心跳，写"已绑定"会撞语义），快照接线防复活。
void TestMapQml::linkOverviewContractIsPresent()
{
    // ---- LinkPanel.qml：单链路状态行 + 两张信号环卡 ----
    const QString panel = qmlSource(QStringLiteral(":/qml/components/LinkPanel.qml"));
    QVERIFY2(!panel.isEmpty(), "LinkPanel.qml must be available to the test");
    // 多链路总览卡防复活（数据属性/绑定行零命中）
    QVERIFY2(!panel.contains(QStringLiteral("linksData")),
             "link overview card must stay removed (single-uav)");
    QVERIFY2(!panel.contains(QStringLiteral("boundLinkId")),
             "bound-link chip must stay removed (single-uav)");
    QVERIFY(panel.contains(QStringLiteral("function linkStateColor(s)")));
    QVERIFY(panel.contains(QStringLiteral("function linkStateLabel(s)")));
    // LinkState=1 文案恒为"监听中"（AGENTS 契约锚定字符串，不得改动）
    QVERIFY(panel.contains(QStringLiteral("\"监听中\"")));
    // 状态刻度三色齐全（0 未连接灰 / 1 监听中黄 / 2 已连接绿 / 3 丢失红）
    QVERIFY(panel.contains(QStringLiteral("Theme.success")));
    QVERIFY(panel.contains(QStringLiteral("Theme.warning")));
    QVERIFY(panel.contains(QStringLiteral("Theme.danger")));
    // 两张信号环卡仍在（本地 RSSI / 远端信号）
    QVERIFY(panel.contains(QStringLiteral("链路质量")));
    QVERIFY(panel.contains(QStringLiteral("远端信号")));

    // ---- main.qml：总览快照接线防复活 ----
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY2(!source.contains(QStringLiteral("linkOverviewTimer")),
             "link overview polling must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("linksData")),
             "link overview wiring must stay removed (single-uav)");
    QVERIFY2(!source.contains(QStringLiteral("linkIdForSysid")),
             "registry link query must stay removed from QML (single-uav)");
}

// 坐标基准契约（2026-11-04）：高德瓦片是 GCJ-02，业务数据（遥测/航点/
// Home/轨迹/航线）是 WGS84。必须在投影边界转换，否则国内系统性偏移
// 数百米（北京实测约 150m/530m）。本用例守护三层：
//   1) Coords.js 存在且公式常数/方向齐全；
//   2) main.qml 的叠加与取点全部过投影边界（不再裸用 lngToPixelX 画业务点）；
//   3) 运行时探针验证正向偏移量级、逆解回归精度、境外恒等。
void TestMapQml::mapCoordDatumContractIsPresent()
{
    // ---- Coords.js：正/逆变换与椭球常数 ----
    const QString coords = qmlSource(QStringLiteral(":/qml/scripts/Coords.js"));
    QVERIFY2(!coords.isEmpty(), "Coords.js must be available to the test");
    QVERIFY(coords.contains(QStringLiteral("function wgsToGcj(lat, lon)")));
    QVERIFY(coords.contains(QStringLiteral("function gcjToWgs(lat, lon)")));
    QVERIFY(coords.contains(QStringLiteral("function outOfChina(lat, lon)")));
    QVERIFY(coords.contains(QStringLiteral("6378245.0")));
    QVERIFY(coords.contains(QStringLiteral("0.00669342162296594323")));

    // ---- main.qml：导入 + 投影边界 + 反解取点 ----
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("import \"scripts/Coords.js\" as Coords")));
    QVERIFY(source.contains(QStringLiteral("function mapPoint(lat, lon)")));
    QVERIFY(source.contains(QStringLiteral("function containerToWgsPoint(cx, cy)")));
    // 叠加层不再裸用像素换算（业务点是 WGS84，必须先过 GCJ 投影）
    QVERIFY(!source.contains(QStringLiteral("lngToPixelX(root.homeLon")));
    QVERIFY(!source.contains(QStringLiteral("latToPixelY(root.homeLat")));
    QVERIFY(!source.contains(QStringLiteral("lngToPixelX(_v.lon")));
    QVERIFY(!source.contains(QStringLiteral("lngToPixelX(tp.lon")));
    // 取点/拖航点不再把瓦片空间坐标直接写回模型
    QVERIFY(!source.contains(QStringLiteral("addWaypointAt(root.containerToLat")));
    QVERIFY(!source.contains(QStringLiteral("containerToLon(wpItem.x")));
    QVERIFY(!source.contains(QStringLiteral("setProperty(index, \"lon\", root.containerToLon")));
    // 跟随/视野记忆双向转换（设置值语义始终 WGS84）
    QVERIFY(source.contains(QStringLiteral("Coords.wgsToGcj(appSettings.savedCenterLat")));
    QVERIFY(source.contains(QStringLiteral("Coords.gcjToWgs(mapCenterLat, mapCenterLon)")));

    // ---- 运行时探针：正向量级 + 逆解回归 + 境外恒等 ----
    QQmlEngine engine;
    const char *probe =
        "import QtQml 2.12\n"
        "import \"scripts/Coords.js\" as Coords\n"
        "QtObject {\n"
        "  readonly property var bj: Coords.wgsToGcj(39.9042, 116.4074)\n"
        "  readonly property var back: Coords.gcjToWgs(bj[0], bj[1])\n"
        "  readonly property var far: Coords.wgsToGcj(40.0, -100.0)\n"
        "}\n";
    QQmlComponent component(&engine);
    component.setData(QByteArray(probe),
                      QUrl(QStringLiteral("qrc:/qml/coord-probe.qml")));
    QVERIFY2(component.isReady(), qPrintable(component.errorString()));
    QScopedPointer<QObject> obj(component.create());
    QVERIFY2(obj, qPrintable(component.errorString()));

    const QList<QVariant> bj = obj->property("bj").toList();
    QCOMPARE(bj.size(), 2);
    // 北京同公式参考值（与 Python 对账）：lat +0.0014033 / lon +0.0062423
    QVERIFY(qAbs(bj.at(0).toDouble() - 39.9056033) < 1e-5);
    QVERIFY(qAbs(bj.at(1).toDouble() - 116.4136423) < 1e-5);

    const QList<QVariant> back = obj->property("back").toList();
    QCOMPARE(back.size(), 2);
    // 逆解不动点迭代应回到原 WGS84（1e-7° ≈ 1cm）
    QVERIFY(qAbs(back.at(0).toDouble() - 39.9042) < 1e-7);
    QVERIFY(qAbs(back.at(1).toDouble() - 116.4074) < 1e-7);

    // 境外不做偏移（算法只在中国范围生效）
    const QList<QVariant> far = obj->property("far").toList();
    QCOMPARE(far.at(0).toDouble(), 40.0);
    QCOMPARE(far.at(1).toDouble(), -100.0);
}

// P0 操作增强契约（2026-11-04）：五项操作级改进的回归守护。
void TestMapQml::p0OperationsContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 起飞前检查（只读聚合，不改变门禁）----
    // 2026-11-27 用户决策：清单从控制页迁顶栏「安全检测」徽章（图标+计数，
    // 点击弹完整清单）；判据单一真相仍是 main.qml 的 preflightChecks()。
    // 徽章实例随 S-43 迁入 TopBar，只读注入判据结果
    const QString preflightTopBar = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!preflightTopBar.isEmpty(), "TopBar.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("function preflightChecks()")));
    QVERIFY(source.contains(QStringLiteral("function preflightAllRequiredOk()")));
    QVERIFY(preflightTopBar.contains(QStringLiteral("PreflightBadge {")));
    QVERIFY(preflightTopBar.contains(
        QStringLiteral("checks: root.app ? root.app.preflightChecks() : []")));
    const QString preflightBadge = qmlSource(
        QStringLiteral(":/qml/components/PreflightBadge.qml"));
    QVERIFY2(!preflightBadge.isEmpty(), "PreflightBadge.qml must be available");
    QVERIFY(preflightBadge.contains(QStringLiteral("text: \"起飞前检查\"")));
    QVERIFY(preflightBadge.contains(QStringLiteral("model: root.checks")));
    QVERIFY(source.contains(QStringLiteral("gpsFixType >= 3")));
    QVERIFY(source.contains(QStringLiteral("(v.ekfStatusFlags & 0x7F) === 0x7F")));

    // ---- Esc 逐层退出（弹层打开时让给弹层）----
    QVERIFY(source.contains(QStringLiteral("function escapeWindowLayers()")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Escape\"")));
    QVERIFY(source.contains(QStringLiteral("enabled: !root.anyPopupOpen()")));
    QVERIFY(source.contains(QStringLiteral("settingsPage.visible = false; return")));

    // ---- 上传后切 AUTO 引导 / 传输失败重试 ----
    // 引导条与重试按钮随航线页迁入 WaypointPage（S-43），根状态仍由 main 持有
    const QString wpOps = qmlSource(QStringLiteral(":/qml/components/WaypointPage.qml"));
    QVERIFY2(!wpOps.isEmpty(), "WaypointPage.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("property string lastMissionTransfer: \"\"")));
    QVERIFY(source.contains(QStringLiteral("property bool uploadAutoPrompt: false")));
    QVERIFY(wpOps.contains(QStringLiteral("app.uploadAutoPrompt = true")));
    QVERIFY(wpOps.contains(QStringLiteral("text: \"切到 AUTO\"")));
    QVERIFY(wpOps.contains(QStringLiteral("app.requestControl(\"mode\", \"AUTO\")")));
    QVERIFY(wpOps.contains(QStringLiteral("? \"重试上传\" : \"重试下载\"")));
    QVERIFY(wpOps.contains(QStringLiteral("app.lastMissionTransfer = \"upload\"")));
    QVERIFY(wpOps.contains(QStringLiteral("app.lastMissionTransfer = \"download\"")));

    // ---- 全屏安全条应急快钮（仍走 controlActionEnabled/requestControl）----
    // 2026-12-14 第八批：整条迁入 components/FullscreenSafetyBar.qml（host. 形式）
    const QString safetyOps = qmlSource(
        QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"));
    QVERIFY2(!safetyOps.isEmpty(), "FullscreenSafetyBar.qml must be available to the test");
    QVERIFY(safetyOps.contains(QStringLiteral("// 应急快钮（P0 2026-11-04）")));
    QVERIFY(safetyOps.contains(QStringLiteral("host.controlActionEnabled(\"rtl\")")));
    QVERIFY(safetyOps.contains(QStringLiteral("host.controlActionEnabled(\"land\")")));
    QVERIFY(safetyOps.contains(QStringLiteral("host.requestControl(\"rtl\")")));
    QVERIFY(safetyOps.contains(QStringLiteral("host.requestControl(\"land\")")));
}

// P1 操作增强契约（2026-11-04）：八项操作级改进的回归守护。
void TestMapQml::p1OperationsContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    // 撤销/重做/插入/居中/下载差异的按钮与对话框随航线页迁入 WaypointPage（S-43）
    const QString wpPage = qmlSource(QStringLiteral(":/qml/components/WaypointPage.qml"));
    QVERIFY2(!wpPage.isEmpty(), "WaypointPage.qml must be available to the test");
    // 航线文件对话框已拆出（2026-12-14 main.qml 拆分第二批）：
    // 对话框内文案与回调断言改读组件源码
    const QString missionDlg =
        qmlSource(QStringLiteral(":/qml/components/MissionFileDialog.qml"));
    QVERIFY2(!missionDlg.isEmpty(), "MissionFileDialog.qml must be available to the test");

    // ---- 撤销/重做（快照栈上限 20 + 三个组合键 + 按钮）----
    QVERIFY(source.contains(QStringLiteral("property var missionUndoStack: []")));
    // UX-ER-06：会话恢复卡（启动查草稿摘要，只提示不自动恢复）
    QVERIFY(source.contains(QStringLiteral("function maybeRestoreSession()")));
    QVERIFY(source.contains(QStringLiteral("missionFile.draftInfo(key)")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/SessionRestorePopup.qml"))
            .contains(QStringLiteral("id: sessionRestorePopup")));
    QVERIFY(source.contains(QStringLiteral("id: sessionRestoreTimer")));
    QVERIFY(missionDlg.contains(QStringLiteral("host.restoreDraft()")));
    QVERIFY(source.contains(QStringLiteral("property var missionRedoStack: []")));
    QVERIFY(source.contains(QStringLiteral("function pushMissionUndo()")));
    QVERIFY(source.contains(QStringLiteral("function undoMission()")));
    QVERIFY(source.contains(QStringLiteral("function redoMission()")));
    QVERIFY(source.contains(QStringLiteral("if (stack.length > 20) stack.shift()")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Ctrl+Z\"")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Ctrl+Shift+Z\"")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Ctrl+Y\"")));
    QVERIFY(wpPage.contains(QStringLiteral("text: \"撤销\"")));
    QVERIFY(wpPage.contains(QStringLiteral("text: \"重做\"")));
    // 拖拽只在首次越阈记一次快照
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.pushMissionUndo()")));
    // 切机清空历史（否则 Ctrl+Z 会把旧机航线写进新机）
    QVERIFY(source.contains(QStringLiteral("root.missionUndoStack = []")));

    // ---- 中点插入（选中点与下一点之间，插入后选中新点）----
    QVERIFY(source.contains(QStringLiteral("function insertWaypointAtMidpoint()")));
    QVERIFY(source.contains(QStringLiteral("missionModel.insert(selectedWaypoint")));
    QVERIFY(wpPage.contains(QStringLiteral("text: \"中点插入\"")));

    // ---- 航点多选与批量编辑（UX-EF-06）----
    // 多选只存 seq 数组；批量动作一次 pushMissionUndo = 一步撤销。
    QVERIFY(source.contains(QStringLiteral("property var multiSelectedWaypoints: []")));
    QVERIFY(source.contains(QStringLiteral("function toggleWaypointMulti(seq)")));
    QVERIFY(source.contains(QStringLiteral("function selectWaypointRange(seq)")));
    QVERIFY(source.contains(QStringLiteral("function batchSetWaypointAlt(seqs, alt)")));
    QVERIFY(source.contains(QStringLiteral("function batchDeleteWaypoints(seqs)")));
    QVERIFY(source.contains(QStringLiteral("function reverseMissionOrder()")));
    QVERIFY(source.contains(QStringLiteral("function closeMissionLoop()")));
    QVERIFY(source.contains(QStringLiteral("function missionIsClosed()")));
    // 表内 Ctrl/Shift 多选 + 批量区（改高/删除/反向/闭合四入口）
    QVERIFY(wpPage.contains(QStringLiteral("mouse.modifiers & Qt.ControlModifier")));
    QVERIFY(wpPage.contains(QStringLiteral("mouse.modifiers & Qt.ShiftModifier")));
    QVERIFY(wpPage.contains(QStringLiteral("readonly property bool multiMode:")));
    QVERIFY(wpPage.contains(QStringLiteral("text: \"批量删除\"")));
    QVERIFY(wpPage.contains(QStringLiteral("text: \"航线反向\"")));
    QVERIFY(wpPage.contains(QStringLiteral("? \"已闭合\" : \"闭合航线\"")));

    // ---- 选中航点居中（WGS84 → GCJ-02 瓦片空间，关闭跟随）----
    QVERIFY(source.contains(QStringLiteral("function centerOnSelectedWaypoint()")));
    QVERIFY(source.contains(QStringLiteral("Coords.wgsToGcj(Number(w.lat), Number(w.lon))")));
    QVERIFY(source.contains(QStringLiteral("root.followVehicle = false")));

    // ---- 下载差异预览（三数对比 + 取消/覆盖两条路径）----
    QVERIFY(source.contains(QStringLiteral("function missionDiffCount(a, b)")));
    QVERIFY(wpPage.contains(QStringLiteral("id: downloadDiffDialog")));
    QVERIFY(wpPage.contains(QStringLiteral("\" 点 / 本地 \"")));
    QVERIFY(wpPage.contains(QStringLiteral("\" 点不同\"")));
    QVERIFY(wpPage.contains(QStringLiteral("app.saveMissionAs(\"_draft_backup\")")));
    QVERIFY(wpPage.contains(QStringLiteral("text: \"覆盖本地\"")));
    QVERIFY(wpPage.contains(QStringLiteral("text: \"取消（只更新飞控线）\"")));

    // 机群复制航线已随恒单机化删除（2026-11-12）——断言防复活
    QVERIFY2(!source.contains(QStringLiteral("copyRouteToFleetVehicle")),
             "fleet route copy must stay removed (single-uav)");

    // ---- QGC .plan 互操作（文件层两个入口 + 对话框两个按钮）----
    QVERIFY(source.contains(QStringLiteral("function doSavePlan()")));
    QVERIFY(source.contains(QStringLiteral("function doLoadPlan(name)")));
    QVERIFY(source.contains(QStringLiteral("missionFile.savePlan(")));
    QVERIFY(source.contains(QStringLiteral("missionFile.loadPlan(")));
    QVERIFY(missionDlg.contains(QStringLiteral("text: \"存为 .plan\"")));
    QVERIFY(missionDlg.contains(QStringLiteral("text: \"载入 .plan\"")));

    // ---- 快捷键 F / Ctrl+S（门禁与删除键一致，不抢文本框按键）----
    // S 键图源循环已删（2026-11-16 用户决策：图源三种由设置页下拉选定）
    QVERIFY(source.contains(QStringLiteral("sequence: \"F\"")));
    QVERIFY2(!source.contains(QStringLiteral("sequence: \"S\"")),
             "S shortcut must stay removed (2026-11-16)");
    QVERIFY(source.contains(QStringLiteral("sequence: \"Ctrl+S\"")));
    QVERIFY(source.contains(QStringLiteral("property bool _windowShortcutEnabled")));
    QVERIFY(source.contains(QStringLiteral("!settingsPage.visible && !root.anyPopupOpen()")));

    // ---- 控制页模式快钮（2026-11-30 起 AUTO / LOITER / GUIDED，同一门禁）----
    // 原第三格是 RTL，与应急组「返航」/模式下拉/全屏条四处同义，已收敛；
    // 详见 controlEntryPointContractIsPresent。
    // 2026-12-14：快钮随右栏第三行迁入 components/ControlPanel.qml
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");
    QVERIFY(control.contains(QStringLiteral("model: [\"AUTO\", \"LOITER\", \"GUIDED\"]")));
    QVERIFY(control.contains(QStringLiteral("host.requestControl(\"mode\", modelData)")));
    QVERIFY(control.contains(QStringLiteral("enabled: host.controlActionEnabled(\"mode\")")));
    QVERIFY(control.contains(QStringLiteral("text: \"常用模式\"")));
}

// QGC 式地图模式契约（2026-11-05；2026-11-11 加 Bing/Google）：四批地图能力增强的回归守护。
//   1) 多底图源：mapSource 字符串单一真相（gaode_×2/google_×2/bing_×2；
//      OSM 与天地图 2026-11-13 退役）+
//      瓦片基准分支唯一入口（tileIsGcj/wgsToTile/tileToWgs）+ URL 工厂；
//   2) 地图旋转：mapRotation/mapLockHeading + 旋转容器（瓦片/画布）+
//      标记层旋转内嵌（mapPoint 正变换 / containerToMapPoint 逆变换）；
//   3) 手势：PinchArea 捏合/双指平移/拧转 + 双击缩放 + 单击延时派发；
//   4) 测距工具 + 比例尺（1-2-5 序列）。
void TestMapQml::mapModesContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    const QString toolBtn = qmlSource(QStringLiteral(":/qml/components/MapToolButton.qml"));
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));

    // ---- 多底图源 ----
    QVERIFY(source.contains(QStringLiteral("property string mapSource: \"gaode_road\"")));
    // 基准判据必须逐源归类（漏归类 = 航点偏移数百米且界面看不出异常）
    QVERIFY(source.contains(QStringLiteral("readonly property bool tileIsGcj:")));
    QVERIFY(source.contains(
        QStringLiteral("mapSource === \"gaode_road\" || mapSource === \"gaode_sat\"")));
    QVERIFY(source.contains(QStringLiteral("readonly property string mapProvider:")));
    QVERIFY(source.contains(QStringLiteral("readonly property string mapLayer:")));
    QVERIFY(source.contains(QStringLiteral("function setMapProvider(p)")));
    QVERIFY(source.contains(QStringLiteral("function toggleMapLayer()")));
    QVERIFY(source.contains(QStringLiteral("function switchMapSource(src)")));
    // 切源唯一入口：设置页下拉（setMapProvider）与地图图层按钮
    // （toggleMapLayer）都经 switchMapSource —— 中心点在瓦片基准间换算
    // （GCJ-02 ↔ WGS84），切图不跳视野
    QVERIFY(source.contains(QStringLiteral("switchMapSource(p + \"_\" + mapLayer)")));
    QVERIFY(source.contains(QStringLiteral(
        "switchMapSource(mapProvider + (mapLayer === \"sat\" ? \"_road\" : \"_sat\"))")));
    // 2026-11-16 用户决策：图源收敛为"源 × 图层"两级，六态循环与 S 键退役
    QVERIFY2(!source.contains(QStringLiteral("function cycleMapSource()")),
             "six-state map source cycle must stay removed (2026-11-16)");
    QVERIFY2(!source.contains(QStringLiteral("sequence: \"S\"")),
             "S shortcut must stay removed (2026-11-16)");
    QVERIFY(source.contains(QStringLiteral("Coords.gcjToWgs(mapCenterLat, mapCenterLon)")));
    QVERIFY(source.contains(QStringLiteral("function tileSourceUrl(txNum, tyNum, zoom)")));
    // OSM 与天地图源已删（2026-11-13 用户要求：OSM 境内可用性差、天地图需 tk）
    QVERIFY2(!source.contains(QStringLiteral("tile.openstreetmap.org")),
             "OSM tile endpoint must stay removed (2026-11-13)");
    QVERIFY2(!source.contains(QStringLiteral("\"tianditu_road\"")),
             "tianditu source must stay removed (2026-11-13)");
    QVERIFY2(!source.contains(QStringLiteral("tianditu.gov.cn")),
             "tianditu endpoint must stay removed (2026-11-13)");
    QVERIFY2(!source.contains(QStringLiteral("tiandituToken")),
             "tianditu token key must stay removed (2026-11-13)");
    QVERIFY2(!source.contains(QStringLiteral("mapSourceNeedsToken")),
             "token gate must stay removed with tianditu source");
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.tileSourceUrl(realTx, ty, mapZoom)")));
    // 图源白名单：退役源的历史持久化值回退高德路网（不能把地图打成空白）
    QVERIFY(source.contains(QStringLiteral("readonly property var mapSources:")));
    QVERIFY(source.contains(
        QStringLiteral("if (mapSources.indexOf(src) < 0) src = \"gaode_road\"")));
    // Bing/Google（2026-11-11）：WGS84 基准（不进 tileIsGcj）；
    // Bing quadkey 寻址（MSDN 算法）+ Google 标准 XYZ
    QVERIFY(source.contains(QStringLiteral("\"google_road\"")));
    QVERIFY(source.contains(QStringLiteral("\"google_sat\"")));
    QVERIFY(source.contains(QStringLiteral("\"bing_road\"")));
    QVERIFY(source.contains(QStringLiteral("\"bing_sat\"")));
    QVERIFY(source.contains(QStringLiteral("function tileQuadKey(tx, ty, zoom)")));
    QVERIFY(source.contains(QStringLiteral("virtualearth.net")));
    QVERIFY(source.contains(QStringLiteral("mt\" + gsub + \".google.com/vt/lyrs=\"")));
    QVERIFY(source.contains(QStringLiteral("\"google_road\"   ? \"Google\"")));
    QVERIFY(source.contains(QStringLiteral("\"bing_sat\"      ? \"Bing卫星\"")));
    // 基准分支唯一入口：投影边界必须经 wgsToTile/tileToWgs
    QVERIFY(source.contains(QStringLiteral("function wgsToTile(lat, lon)")));
    QVERIFY(source.contains(QStringLiteral("function tileToWgs(lat, lon)")));
    // 旧键迁移：mapSatellite 保留作一次性读源，不丢用户偏好
    //（持久化声明随 B1 迁入 stores/Store.qml，消费表达式仍在 main.qml）
    const QString mapStoreSrc = qmlSource(
        QStringLiteral(":/qml/stores/Store.qml"));
    QVERIFY2(!mapStoreSrc.isEmpty(), "Store.qml must be available to the test");
    QVERIFY(mapStoreSrc.contains(QStringLiteral("property string mapSource: \"\"")));
    QVERIFY(source.contains(QStringLiteral("appSettings.mapSatellite ? \"gaode_sat\" : \"gaode_road\"")));
    // 设置页三种源下拉 + 跨文件信号（六源平铺药丸已退役，2026-11-16）
    QVERIFY(page.contains(QStringLiteral("property string mapSource: \"gaode_road\"")));
    QVERIFY(page.contains(QStringLiteral("model: [\"高德\", \"Google\", \"Bing\"]")));
    QVERIFY(page.contains(QStringLiteral(
        "setMapSourceRequested(providers[currentIndex]")));
    QVERIFY2(!page.contains(QStringLiteral("value: \"gaode_sat\" }")),
             "six flat source chips must stay removed from settings (2026-11-16)");
    QVERIFY2(!page.contains(QStringLiteral("value: \"osm\" }")),
             "OSM chip must stay removed from settings (2026-11-13)");
    QVERIFY2(!page.contains(QStringLiteral("tianditu")),
             "tianditu chips/token form must stay removed from settings (2026-11-13)");

    // ---- 地图旋转 ----
    QVERIFY(source.contains(QStringLiteral("property real mapRotation: 0")));
    QVERIFY(source.contains(QStringLiteral("property bool mapLockHeading: false")));
    QVERIFY(source.contains(QStringLiteral("function normAngle(deg)")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("id: mapRotator")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("rotation: host.mapRotation")));
    // 跟随机头：航向驱动 + 机标航向叠加地图旋转（屏幕上仍指真实航向）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.mapRotation = host.normAngle(-host.vehicle.heading)")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("(host.vehicle ? host.vehicle.heading : 0) + host.mapRotation")));
    // 手动拧图退出锁定（互斥语义同"拖图退出跟随"）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("if (host.mapLockHeading) host.mapLockHeading = false")));
    // 屏幕↔地图换算：正变换（mapPoint 内嵌旋转）与逆变换（containerToMapPoint）
    QVERIFY(source.contains(QStringLiteral("mapContainer.width / 2 + dx * c - dy * s")));
    QVERIFY(source.contains(QStringLiteral("function containerToMapPoint(cx, cy)")));
    // 锚定缩放共用入口（滚轮/双击/捏合）
    QVERIFY(source.contains(QStringLiteral("function zoomAtScreenPoint(newZoom, sx, sy)")));
    // 指北复位按钮（旋转角出现，一键回正）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("visible: Math.abs(host.mapRotation) > 0.5")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("glyph: \"N\"")));

    // ---- 手势（PinchArea 包 MouseArea）----
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
            .contains(QStringLiteral("PinchArea {")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("id: mapPinch")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
            .contains(QStringLiteral("onPinchUpdated:")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("Math.log2(pinch.scale / pinch.previousScale)")));
    QVERIFY(source.contains(QStringLiteral("onDoubleClicked:")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("id: mapClickTimer")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("property point pendingClick: Qt.point(0, 0)")));

    // ---- 测距工具 ----
    QVERIFY(source.contains(QStringLiteral("property bool measureMode: false")));
    QVERIFY(source.contains(QStringLiteral("property var measurePoints: []")));
    QVERIFY(source.contains(QStringLiteral("function addMeasurePointAt(lat, lon)")));
    QVERIFY(source.contains(QStringLiteral("function clearMeasure()")));
    QVERIFY(source.contains(QStringLiteral("function bearingDeg(lat1, lon1, lat2, lon2)")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.addMeasurePointAt(mw[0], mw[1])")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("onMeasureRevChanged:     lineCanvas._trigger++")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("? \"测距：单击地图加点，Esc 结束\"")));
    // Esc 分层：测距在航线编辑模式之前退出
    QVERIFY(source.contains(QStringLiteral("if (root.measureMode) {\n"
                                           "            root.measureMode = false\n"
                                           "            root.clearMeasure()\n"
                                           "            return\n"
                                           "        }")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"M\"")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("glyph: \"↔\"")));

    // ---- 比例尺 ----
    QVERIFY(source.contains(QStringLiteral("readonly property real mapMetersPerPixel:")));
    QVERIFY(source.contains(QStringLiteral("function scaleBarMeters(mpp)")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("id: scaleBarChip")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("anchors.bottom: coordChip.top")));

    // ---- 工具按钮激活态（checkable 语义三态）----
    QVERIFY(toolBtn.contains(QStringLiteral("property bool checked: false")));
    QVERIFY(toolBtn.contains(QStringLiteral("Theme.overlayBtnChecked")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color overlayBtnChecked")));
}

// 设置页 P0 完善契约（2026-11-06）：
//   1. 飞控参数备份/恢复：导出/恢复入口 + 文件接口 + 仅显示已修改；
//   2. 录像存储：容量预算持久化 + 目录/占用 + 按预算清理；
//   3. 呼号离线可编辑：合并列表（在册 + 已配置离线）与删除入口。
void TestMapQml::settingsBackupAndStorageContractIsPresent()
{
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!mainSrc.isEmpty(), "main.qml must be available to the test");
    const QString settings = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settings.isEmpty(), "SettingsPage.qml must be available");
    const QString paramPanel = qmlSource(
        QStringLiteral(":/qml/components/ParamPanel.qml"));
    QVERIFY2(!paramPanel.isEmpty(), "ParamPanel.qml must be available");

    // ---- 参数备份/恢复 ----
    QVERIFY(paramPanel.contains(QStringLiteral("导出到文件")));
    QVERIFY(paramPanel.contains(QStringLiteral("从文件恢复")));
    QVERIFY(paramPanel.contains(QStringLiteral("parameterControl.exportParams(")));
    QVERIFY(paramPanel.contains(QStringLiteral("parameterControl.startRestore(")));
    QVERIFY(paramPanel.contains(QStringLiteral("parameterControl.listParamFiles()")));
    QVERIFY(paramPanel.contains(QStringLiteral("仅显示已修改")));
    QVERIFY(paramPanel.contains(QStringLiteral("list[i].modified === true")));
    // 状态行覆盖恢复态（进度/失败文案与既有 bulk/single 同源）
    QVERIFY(paramPanel.contains(QStringLiteral("parameterControl.restoreState !== 0")));

    // 参数值显示（2026-11-27 用户反馈"数字在格子内显示不全"）：
    // 值文本经 paramValueText 压到 float32 有效位、等宽字体；值列改为
    // 定宽（2026-11-27 用户反馈"数字被遮盖"）：preferred/maximum 同宽 +
    // 下限让位名称列 + 右边距呼吸位，数字不再被推到边框/按钮上。
    QVERIFY(paramPanel.contains(QStringLiteral("function paramValueText(value)")));
    QVERIFY(paramPanel.contains(QStringLiteral("text: root.paramValueText(modelData.value)")));
    QVERIFY(paramPanel.contains(QStringLiteral("font.family: Theme.fontFamilyMono")));
    QVERIFY(paramPanel.contains(QStringLiteral(
        "Layout.preferredWidth: root._colValueWidth")));
    QVERIFY(paramPanel.contains(QStringLiteral(
        "Layout.minimumWidth: root._colValueMinWidth")));
    QVERIFY(paramPanel.contains(QStringLiteral("rightPadding: Theme.spaceMD")));
    QVERIFY(paramPanel.contains(QStringLiteral("ToolTip.text: String(modelData.value)")));

    // ---- 录像存储 ----
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property int videoRecordBudgetMb: 2048")));
    QVERIFY(settings.contains(QStringLiteral("store.videoRecordBudgetMb")));
    // 2026-12-15：注入行改为从 store 直读（原 "recorder.budgetMb = v" 已重构）
    QVERIFY(settings.contains(
        QStringLiteral("recorder.budgetMb = store.videoRecordBudgetMb")));
    QVERIFY(settings.contains(QStringLiteral("recorder.pruneRecordings(")));
    QVERIFY(settings.contains(QStringLiteral("Qt.openUrlExternally(")));
    QVERIFY(settings.contains(QStringLiteral("encodeURI(\"file:///\"")));
    QVERIFY(settings.contains(QStringLiteral("recordingsRootText")));
    // 容量不再硬编码 2 GB（预算由设置页给出）
    QVERIFY(!settings.contains(QStringLiteral("录像总量超过 2 GB")));

    // 呼号合并列表已随恒单机化删除（2026-11-12）——断言防复活
    QVERIFY2(!settings.contains(QStringLiteral("fleetAliasRows")),
             "fleet alias rows must stay removed (single-uav)");
    QVERIFY2(!settings.contains(QStringLiteral("fleetRevision")),
             "fleet revision injection must stay removed (single-uav)");
}

// 着陆监控契约（2026-11-06）：数据全部来自 VehicleState，无新链路依赖。
//   1. 低空判据（≤ appSettings.alarmLowAltM，默认 15m + 已解锁 + 位置/导航有效）
//      与硬着陆判据（< -appSettings.alarmDescentRateMps，默认 -2 m/s）；
//   2. 控制页着陆卡（读数/中学生/中止→悬停）+ 全屏安全条读数；
//   3. 告警双条目（下降率过大 fatal / 已着陆建议上锁 warn）；
//   4. 接地收尾：LANDED_STATE=1 记录摘要（落点偏差/电量/时刻），
//      离开地面态/换机清空（不把上一架的记录挂到新机）。
void TestMapQml::landingMonitorContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    // 着陆卡（读数/中止→悬停）随右栏第三行迁入 ControlPanel.qml（2026-12-14）
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");
    const QString alarmJs = qmlSource(QStringLiteral(":/qml/scripts/AlarmModel.js"));
    QVERIFY2(!alarmJs.isEmpty(), "AlarmModel.js must be embedded");

    // ---- 判据与读数 ----
    QVERIFY(source.contains(QStringLiteral("readonly property bool onGround:")));
    QVERIFY(source.contains(QStringLiteral("readonly property bool landingPhase:")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.altRel <= appSettings.alarmLowAltM")));
    QVERIFY(source.contains(QStringLiteral("readonly property bool hardDescent:")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.climbRate < -appSettings.alarmDescentRateMps")));
    QVERIFY(source.contains(QStringLiteral("function landingReadoutRows()")));
    QVERIFY(source.contains(QStringLiteral("function landingReadout()")));
    QVERIFY(source.contains(QStringLiteral("function recordLanding()")));
    // 全屏安全条读数（2026-12-14 迁入组件）：紧凑档只留下降率/高度
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
            .contains(QStringLiteral("host.landingReadout()")));
    // U4（2026-12-15）：着陆读数拆两行 + 异常着色 + 电量写全
    QVERIFY(source.contains(QStringLiteral("label: \"剩余电量\"")));
    QVERIFY(source.contains(QStringLiteral("batt <= appSettings.fleetLowBatteryPct")));
    QVERIFY(control.contains(QStringLiteral("host.landingReadoutRows()")));
    QVERIFY(control.contains(QStringLiteral("controlPanel.landingMotionRows")));
    QVERIFY(control.contains(QStringLiteral("controlPanel.landingStateRows")));
    QVERIFY(control.contains(QStringLiteral("function readoutColor(level)")));
    // 防复活：六个读数挤回一行的旧实现（"电 N%" 缩写）不得回来
    QVERIFY(!source.contains(QStringLiteral("parts.push(\"电 \"")));

    // ---- 告警双条目（fatal 走呼吸脉冲；已着陆仍解锁只提醒）----
    QVERIFY(alarmJs.contains(QStringLiteral(
        "\"下降率 \" + Math.abs(v.climbRate).toFixed(1)")));
    QVERIFY(alarmJs.contains(QStringLiteral(" m/s 超过 ")));
    QVERIFY(source.contains(QStringLiteral(
        "descentRateMps: appSettings.alarmDescentRateMps")));
    QVERIFY(alarmJs.contains(QStringLiteral("cause: \"已接地但未上锁\"")));

    // ---- 接地收尾（LANDED_STATE 驱动 + 离地/换机清空）----
    QVERIFY(source.contains(QStringLiteral("property bool _wasAirborne: false")));
    QVERIFY(source.contains(QStringLiteral("root._wasAirborne = true")));
    QVERIFY(source.contains(QStringLiteral("onLandedStateChanged:")));
    QVERIFY(source.contains(QStringLiteral("root.recordLanding()")));
    QVERIFY(source.contains(QStringLiteral("root.landingSummary = \"\"")));
    QVERIFY(control.contains(QStringLiteral("\"接地记录：\" + host.landingSummary")));

    // ---- 中止降落：同一门禁 + 同一确认链路（不绕过）----
    QVERIFY(control.contains(QStringLiteral("text: \"中止 → 悬停\"")));
    QVERIFY(control.contains(QStringLiteral("enabled: host.controlActionEnabled(\"mode\")")));
    QVERIFY(control.contains(QStringLiteral("host.requestControl(\"mode\", \"LOITER\")")));

    // ---- 安全条不被遮挡：读数在 fullscreenSafetyBar 的 safetyRow 内 ----
    QVERIFY(source.contains(QStringLiteral("id: fullscreenSafetyBar")));
    // 2026-12-14 第八批：条内两行迁入 components/FullscreenSafetyBar.qml
    const QString safety = qmlSource(
        QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"));
    QVERIFY(safety.contains(QStringLiteral("id: safetyRow")));
    QVERIFY(control.contains(QStringLiteral("id: landingCardCol")));
    // 全屏告警弹层去重（2026-11-30）：顶栏在全屏态仍可见，弹层复用
    // 顶栏告警列表（S-43 后经 topBar.openAlarmList() 打开）；
    // 安全条不再自带第二个同构浮层
    QVERIFY2(!source.contains(QStringLiteral("fullscreenAlarmPopup"))
             && !safety.contains(QStringLiteral("fullscreenAlarmPopup")),
             "fullscreen alarm popup must reuse the top-bar alarmListPopup");
    QVERIFY(safety.contains(QStringLiteral(
        "if (alarmModelRef.count > 1) topBarRef.openAlarmList()")));
}

// 控制区信息/操作分区 + 飞控报错汉化（2026-11-27 用户决策）：
//   1. "观察 / 执行"物理分家——信息卡只读（飞行状态/当前模式/
//      着陆读数/命令反馈/操作受限），操作卡只放按钮；宽窗左右
//      两列、窄窗改上下且操作在上（飞行命令永远免滚动可达）。
//   2. STATUSTEXT 汉化词典单一真相 = scripts/StatustextCn.js；未命中
//      保留英文原文（不编造）；"Mode XXX"的模式名复用 modeCn。
//   3. 告警条 / 告警时间线两处展示都必须经 root.statustextCn
//      （信息卡第三处 2026-11-30 删除，与前者重复）。
void TestMapQml::controlZoneSplitContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    // 2026-12-14：控制区（右栏第三行）拆为 components/ControlPanel.qml。
    // 单卡双栏的布局/分区断言改读组件；翻译词典类断言仍在主文件。
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");

    // ---- 单卡双栏（2026-11-27 用户决策：左右分栏、两栏等高）----
    QVERIFY(control.contains(QStringLiteral("id: controlInfoSection")));
    QVERIFY(control.contains(QStringLiteral("id: controlOpsSection")));
    QVERIFY(control.contains(QStringLiteral("id: controlDivider")));
    QVERIFY(control.contains(
        QStringLiteral("readonly property bool splitWide: width >= 720")));
    QVERIFY(control.contains(QStringLiteral("text: \"飞行状态\"")));
    QVERIFY(control.contains(QStringLiteral("text: \"控制操作\"")));
    // 宽窗左信息/右操作（操作列宽按卡片 42% 且不低于 300）；窄窗操作上
    // （y:0）/信息下（y = 操作栏高 + 分隔线 + 行距）。不用 GridLayout
    // 显式单元格：真启动实测 "Cell (0,0) already taken"，断言锚在容器
    // 显式定位算式上（防回退到冲突写法）。
    QVERIFY(control.contains(QStringLiteral("id: controlTabCol")));
    QVERIFY(control.contains(QStringLiteral(
        "? controlBody.width - controlOpsSection.width")));
    QVERIFY(control.contains(QStringLiteral(
        ": controlOpsSection.height + 1")));
    QVERIFY(control.contains(QStringLiteral(
        "? Math.max(Math.round(300 * uiScale)")));
    QVERIFY2(!control.contains(QStringLiteral("Layout.row: controlPanel.splitWide")),
             "explicit GridLayout cells must stay retired (startup warning)");
    // 旧单卡标题"飞行控制"与两张独立卡 id 退役（高低差是本次整改对象）
    QVERIFY2(!control.contains(QStringLiteral("text: \"飞行控制\"")),
             "monolithic flight-control card must stay split (2026-11-27)");
    QVERIFY2(!control.contains(QStringLiteral("id: controlInfoCard")),
             "two-card layout must stay merged into one card (2026-11-27)");
    QVERIFY2(!control.contains(QStringLiteral("id: controlOpsCard")),
             "two-card layout must stay merged into one card (2026-11-27)");

    // ---- 左栏只读：状态读数在操作栏之前 ----
    const int infoCardPos = control.indexOf(
        QStringLiteral("id: controlInfoSection"));
    const int opsCardPos = control.indexOf(
        QStringLiteral("id: controlOpsSection"));
    QVERIFY(infoCardPos > 0 && opsCardPos > infoCardPos);
    const int modeReadoutPos = control.indexOf(QStringLiteral("当前模式："));
    QVERIFY2(modeReadoutPos > infoCardPos && modeReadoutPos < opsCardPos,
             "current-mode readout belongs to the read-only info section");
    // 解锁状态常驻信息栏（不能只靠按钮文案推断）
    const int armedPos = control.indexOf(QStringLiteral("\"● 已解锁\" : \"● 已上锁\""));
    QVERIFY2(armedPos > infoCardPos && armedPos < opsCardPos,
             "armed state must stay in the read-only info section");
    // 着陆读数 / 命令反馈 / 操作受限摘要在信息栏；
    // 起飞前检查已迁顶栏徽章（main.qml 中不再出现该标题）
    const QStringList readOnlyAnchors = {
        QStringLiteral("id: landingCardCol"),
        QStringLiteral("text: \"命令反馈\""),
        QStringLiteral("text: \"操作受限：\" + host.controlGateSummary()")
    };
    for (const QString &anchor : readOnlyAnchors) {
        const int pos = control.indexOf(anchor);
        QVERIFY2(pos > infoCardPos && pos < opsCardPos,
                 qPrintable(QStringLiteral("read-only anchor outside info section: ")
                            + anchor));
    }
    QVERIFY2(!control.contains(QStringLiteral("text: \"起飞前检查\"")),
             "preflight list must stay moved to the top-bar badge (2026-11-27)");

    // ---- 右栏只放按钮：确认勾选 / 起飞 / 应急 / 中止 / 模式选择 ----
    const QStringList actionAnchors = {
        QStringLiteral("id: controlConfirmCheck"),
        QStringLiteral("text: \"起飞\""),
        QStringLiteral("text: \"起飞高度\""),
        QStringLiteral("text: \"应急机动\""),
        QStringLiteral("text: \"中止 → 悬停\""),
        QStringLiteral("text: \"飞行模式\""),
        QStringLiteral("text: \"目标模式\""),
        QStringLiteral("text: \"常用模式\"")
    };
    for (const QString &anchor : actionAnchors) {
        QVERIFY2(control.indexOf(anchor) > opsCardPos,
                 qPrintable(QStringLiteral("action anchor outside ops section: ")
                            + anchor));
    }
    // 门禁/确认链路一行未改：操作卡仍走同一组 helper
    QVERIFY(control.contains(QStringLiteral("enabled: host.controlActionEnabled(\"rtl\")")));
    QVERIFY(control.contains(QStringLiteral("onActivated: host.requestControl(\"land\")")));
    // UX-ER-03：触摸档危险动作长按 600ms；鼠标档保持单击（holdToActivate=false）
    const QString actionButton = qmlSource(
        QStringLiteral(":/qml/components/ActionButton.qml"));
    QVERIFY2(!actionButton.isEmpty(),
             "ActionButton.qml must be available to the test");
    QVERIFY(actionButton.contains(
        QStringLiteral("property bool holdToActivate: false")));
    QVERIFY(actionButton.contains(QStringLiteral("property int holdDuration: 600")));
    QVERIFY(actionButton.contains(QStringLiteral("signal activated()")));
    QVERIFY(actionButton.contains(QStringLiteral("holdProgressTimer")));
    // 长按消费点分居三处（2026-12-14 第八批后）：控制区 3 个 +
    // 全屏安全条 2 个（rtl/land），主文件不再有
    QVERIFY(source.count(QStringLiteral("holdToActivate: root.touchMode"))
            + control.count(QStringLiteral("holdToActivate: touchMode"))
            + qmlSource(QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"))
                  .count(QStringLiteral("holdToActivate: touchMode")) == 5);
    QVERIFY(control.contains(QStringLiteral("onActivated: host.requestControl(\"rtl\")")));
    QVERIFY(control.contains(QStringLiteral("onActivated: host.requestControl(\"dock\")")));
    QVERIFY2(!control.contains(QStringLiteral("onClicked: host.requestControl(\"land\")")),
             "LAND must go through the hold-aware activated() path");

    // ---- STATUSTEXT 汉化：词典单一真相 + 两处展示同源 ----
    // 控制卡「飞控：<最后一条>」行 2026-11-30 删除（与告警条/消息中心第三处重复）
    QVERIFY(source.contains(QStringLiteral("function statustextCn(text)")));
    QVERIFY(source.contains(
        QStringLiteral("import \"scripts/StatustextCn.js\" as StatustextCn")));
    QVERIFY2(source.count(QStringLiteral("root.statustextCn(")) >= 2,
             "alarm bar / timeline must share the translation");
    QVERIFY2(!source.contains(QStringLiteral("text: \"飞控：\"")),
             "info card must not repeat STATUSTEXT (alarm bar + message center own it)");
    // 模式名不复制第二份词典：Mode 前缀走 modeCn
    QVERIFY(source.contains(QStringLiteral("root.modeCn(String(text).substring(5))")));

    const QString dict = qmlSource(QStringLiteral(":/qml/scripts/StatustextCn.js"));
    QVERIFY2(!dict.isEmpty(), "StatustextCn.js must be registered in qml.qrc");
    QVERIFY(dict.contains(QStringLiteral("function translate(text)")));
    QVERIFY(dict.contains(QStringLiteral("PreArm: ")));
    // 未命中返回英文原文（用户决策：不猜、不编造）
    QVERIFY(dict.contains(QStringLiteral("return raw")));
}

// 顶栏安全检测徽章 + 告警胶囊（2026-11-27 用户决策）：
//   1. 起飞前检查从控制页迁顶栏 PreflightBadge（图标+计数，点击弹清单）；
//   2. 告警只在异常时出现（紧凑红胶囊），无告警不再有整行绿底横幅；
//   3. 健康摘要迁入徽章弹层；HTCAPTION 豁免带覆盖徽章与胶囊。
void TestMapQml::topBarSafetyBadgeContractIsPresent()
{
    // 徽章/胶囊/豁免带随 S-43 整体迁入 TopBar（main.qml 只留接线）
    const QString source = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!source.isEmpty(), "TopBar.qml must be available to the test");

    QVERIFY(source.contains(QStringLiteral("id: preflightBadge")));
    QVERIFY(source.contains(QStringLiteral("PreflightBadge {")));
    QVERIFY(source.contains(QStringLiteral(
        "checks: root.app ? root.app.preflightChecks() : []")));
    QVERIFY(source.contains(QStringLiteral(
        "dataReady: Boolean(root.vehicle && root.vehicle.heartbeatValid)")));
    QVERIFY(source.contains(
        QStringLiteral("healthText: root.app ? root.app.healthSummary()[0] : \"\"")));

    // 告警胶囊：仅异常时出现；无告警不再有整条绿底"系统正常"横幅
    //（全屏安全条里的同名兜底文案不在此列，那是另一处独立呈现）
    QVERIFY(source.contains(QStringLiteral("visible: root.alarmCount > 0")));
    QVERIFY2(!source.contains(QStringLiteral(
                 "alarmModel.count > 0 ? root.alarmText : \"系统正常 · 无告警\"")),
             "always-on green status banner must stay retired (2026-11-27)");
    QVERIFY2(!source.contains(QStringLiteral(
                 "alarmModel.count > 0 ? Theme.alarmSurface : Theme.successSurface")),
             "green/red full-width banner styling must stay retired");
    // 静默时的健康摘要行退役（迁入徽章弹层，见 healthText 注入）
    QVERIFY2(!source.contains(QStringLiteral("text: root.healthSummary()[0]")),
             "health summary line must stay moved into the preflight popup");

    // HTCAPTION 豁免带必须覆盖恒可点的徽章与（异常时的）告警胶囊
    QVERIFY(source.contains(QStringLiteral("Math.round(preflightBadge.width)")));
    QVERIFY(source.contains(QStringLiteral("if (alarmBar.visible)")));

    // 徽章组件：图标形态 + 必需/建议分档 + 弹层清单
    const QString badge = qmlSource(
        QStringLiteral(":/qml/components/PreflightBadge.qml"));
    QVERIFY2(!badge.isEmpty(), "PreflightBadge.qml must be registered in qml.qrc");
    QVERIFY(badge.contains(QStringLiteral("text: \"安全检测\"")));
    QVERIFY(badge.contains(QStringLiteral("id: preflightPopup")));
    QVERIFY(badge.contains(QStringLiteral("model: root.checks")));
    QVERIFY(badge.contains(QStringLiteral("root.requiredFailCount")));
    QVERIFY(badge.contains(QStringLiteral("root.optionalFailCount")));
}

// 消息中心契约（2026-11-27 用户需求）：
//   1. 统一事件流（messageModel）：告警出现/恢复、飞控 STATUSTEXT（汉化）、
//      飞控命令与任务传输结果，唯一写入口 pushMessage，上限 100 条；
//   2. 顶栏图标 + 未读角标 + 下拉面板：打开即已读，可过滤（全部/告警/
//      飞控/操作）与清空；
//   3. 原告警时间线并入本模型（不保留第二份历史），告警弹层引导到消息中心。
void TestMapQml::messageCenterContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    const QString popupSrc = qmlSource(
        QStringLiteral(":/qml/components/MessageCenterPopup.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY2(!popupSrc.isEmpty(), "MessageCenterPopup.qml must be available to the test");

    // ---- 统一事件流 + 唯一写入口 ----
    QVERIFY(source.contains(QStringLiteral("ListModel { id: messageModel }")));
    QVERIFY(source.contains(
        QStringLiteral("function pushMessage(text, level, kind, resolved)")));
    QVERIFY(source.contains(QStringLiteral("while (messageModel.count > 100)")));
    QVERIFY(source.contains(QStringLiteral("property int unreadMessageCount: 0")));
    QVERIFY(source.contains(QStringLiteral("property string messageFilter: \"all\"")));
    // 展示行构建已随组件拆分迁入 MessageCenterPopup（S-43）
    QVERIFY(popupSrc.contains(QStringLiteral("function refresh()")));
    QVERIFY(source.contains(QStringLiteral("function clearMessages()")));

    // ---- 三类事件同源（不新建第二个历史模型）----
    QVERIFY(source.contains(QStringLiteral("alarmLevels[currentKeys[aj]]")));
    QVERIFY(source.contains(QStringLiteral("\"statustext\", false)")));
    QVERIFY(source.contains(
        QStringLiteral("\"飞控命令失败：\" + flightControl.statusText")));
    QVERIFY(source.contains(
        QStringLiteral("\"任务上传成功：\" + missionControl.statusText")));
    QVERIFY(source.contains(
        QStringLiteral("\"任务下载失败：\" + missionControl.statusText")));
    QVERIFY2(!source.contains(QStringLiteral("ListModel { id: alarmHistoryModel }")),
             "legacy alarm timeline model must stay merged (2026-11-27)");
    QVERIFY2(!source.contains(QStringLiteral("id: alarmHistoryList")),
             "duplicate timeline list must stay retired (2026-11-27)");

    // ---- 顶栏入口：图标 + 未读角标 + 弹层打开即已读 ----
    // 图标/角标/弹层随 S-43 迁入 TopBar，未读状态仍由 main.qml 持有
    const QString topBarSrc = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");
    QVERIFY(topBarSrc.contains(QStringLiteral("id: messageButton")));
    QVERIFY(topBarSrc.contains(QStringLiteral("iconType: \"message\"")));
    QVERIFY(topBarSrc.contains(QStringLiteral("badgeCount: root.unreadCount")));
    QVERIFY(topBarSrc.contains(
        QStringLiteral("tooltipSuppressed: messageCenterPopup.opened")));
    QVERIFY(topBarSrc.contains(QStringLiteral("id: messageCenterPopup")));
    // 打开即清未读并同步展示行（S-32/S-43：展示行在组件内构建）
    QVERIFY(topBarSrc.contains(QStringLiteral("root.app.unreadMessageCount = 0")));
    QVERIFY(topBarSrc.contains(QStringLiteral("messageCenterPopup.refresh()")));
    QVERIFY(source.contains(QStringLiteral("topBar.refreshMessageCenter()")));
    QVERIFY(popupSrc.contains(QStringLiteral("text: \"消息中心\"")));

    // ---- 过滤（全部/告警/飞控/操作）+ 清空 + 空态 ----
    QVERIFY(popupSrc.contains(QStringLiteral("[\"all\", \"全部\"], [\"alarm\", \"告警\"]")));
    QVERIFY(popupSrc.contains(QStringLiteral("root.filterRequested(modelData[0])")));
    QVERIFY(popupSrc.contains(QStringLiteral("text: \"暂无消息 — 告警、飞控消息与操作结果")));
    // 告警弹层不再重复历史列表，改为引导到消息中心
    QVERIFY(topBarSrc.contains(QStringLiteral("打开消息中心（")));

    // ---- 图标组件：message 字形 + 角标 ----
    const QString icon = qmlSource(
        QStringLiteral(":/qml/components/TopBarIconButton.qml"));
    QVERIFY2(!icon.isEmpty(), "TopBarIconButton.qml must be available");
    QVERIFY(icon.contains(QStringLiteral("\"\\uE8BD\"")));
    QVERIFY(icon.contains(QStringLiteral("property int badgeCount: 0")));
    QVERIFY(icon.contains(QStringLiteral("root.badgeCount > 99 ? \"99+\"")));
}

// 去 AI 味视觉契约（2026-11-27 用户决策）：
//   1. 圆角三档收敛到硬朗小圆角（卡片 6 / 控件 4 / 徽章 4），去药丸化；
//   2. chrome 头部微渐变删除 → 平色 chromeSurface（+ borderStrong 分界）；
//   3. 全库代码零渐变（gradient），大圆角 12 的对话框统一走 radiusCard。
void TestMapQml::deAiChromeContractIsPresent()
{
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");
    QVERIFY(theme.contains(QStringLiteral("readonly property int radiusCard: 6")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int radiusControl: 4")));
    QVERIFY(theme.contains(QStringLiteral("readonly property int radiusChip: 4")));
    // 平色 chrome 令牌（原 chromeGradTop/Bottom 退役）
    QVERIFY(theme.contains(
        QStringLiteral("readonly property color chromeSurface: _tok(\"chromeSurface\")")));
    QVERIFY2(!theme.contains(QStringLiteral("chromeGradTop")),
             "chrome gradient tokens must stay retired (2026-11-27)");
    QVERIFY2(!theme.contains(QStringLiteral("chromeGradBottom")),
             "chrome gradient tokens must stay retired (2026-11-27)");

    const QString main = qmlSource(QStringLiteral(":/qml/main.qml"));
    const QString settings = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    // 顶栏 chrome 平色面随 S-43 迁入 TopBar
    const QString topBar = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!main.isEmpty() && !settings.isEmpty() && !topBar.isEmpty(),
             "main.qml / SettingsPage.qml / TopBar.qml must be available");
    QVERIFY(topBar.contains(QStringLiteral("color: Theme.chromeSurface")));
    QVERIFY(settings.contains(QStringLiteral("color: Theme.chromeSurface")));
    // 全库代码级零渐变（装饰性渐变是 AI/SaaS 模板脸的典型特征）
    QVERIFY2(!main.contains(QStringLiteral("gradient: Gradient")),
             "gradients must stay retired in main.qml");
    QVERIFY2(!topBar.contains(QStringLiteral("gradient: Gradient")),
             "gradients must stay retired in TopBar.qml");
    QVERIFY2(!settings.contains(QStringLiteral("gradient: Gradient")),
             "gradients must stay retired in SettingsPage.qml");
    // 大圆角 12 字面量清零（对话框统一 Theme.radiusCard）
    QVERIFY2(!main.contains(QStringLiteral("radius: 12")),
             "hardcoded 12px radii must stay retired (2026-11-27)");
    QVERIFY2(!topBar.contains(QStringLiteral("radius: 12")),
             "hardcoded 12px radii must stay retired (2026-11-27)");
}

// 电量分档单一真相契约（2026-11-06）：低电阈值可配后，曾散落 5 处的
// 20/50 字面量必须全部收敛到 Theme.batteryTier/batteryTierColor。
void TestMapQml::batteryTierSingleTruthContractIsPresent()
{
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");
    QVERIFY(theme.contains(QStringLiteral("readonly property int batteryMidPct: 50")));
    QVERIFY(theme.contains(QStringLiteral("function batteryTier(pct, lowPct)")));
    QVERIFY(theme.contains(QStringLiteral("function batteryTierColor(pct, lowPct)")));

    const QString badge = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY2(!badge.isEmpty(), "BatteryBadge.qml must be available");
    QVERIFY(badge.contains(QStringLiteral("property int lowPct: 20")));
    QVERIFY(badge.contains(QStringLiteral("Theme.batteryTierColor(remaining, lowPct)")));
    QVERIFY(!badge.contains(QStringLiteral("remaining < 20")));
    QVERIFY(!badge.contains(QStringLiteral("remaining < 50")));

    const QString batteryCard = qmlSource(QStringLiteral(":/qml/components/DroneBattery.qml"));
    QVERIFY(batteryCard.contains(QStringLiteral("property int lowPct: 20")));
    QVERIFY(batteryCard.contains(QStringLiteral("Theme.batteryTierColor(percent, lowPct)")));
    QVERIFY(!batteryCard.contains(QStringLiteral("percent < 20")));
    QVERIFY(!batteryCard.contains(QStringLiteral("percent < 50")));

    const QString motor = qmlSource(QStringLiteral(":/qml/components/MotorPanel.qml"));
    QVERIFY(motor.contains(QStringLiteral("property int lowPct: 20")));
    QVERIFY(motor.contains(QStringLiteral("Theme.batteryTierColor(batteryRemaining, lowPct)")));
    QVERIFY(!motor.contains(QStringLiteral("batteryRemaining <= 20")));

    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    // 三处展示组件（顶栏徽章 / 电池余量条 / 动力页头部）共用同一阈值来源；
    // 2026-11-10 电池卡删除后 main.qml 不再直接调 Theme.batteryTierColor，
    // 分档判定全部下沉在展示组件内（组件契约见上方各段断言）。
    // 顶栏电池徽章随 S-43 迁入 TopBar —— 阈值注入点跨两文件共 3 处
    //（2026-12-14：四格田字拆为 TelemetryQuad 后，第三处变为
    //  main.qml 实例化时的 lowBatteryPct 注入，计数口径同步。）
    const QString topBarSrc = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");
    // 2026-12-14 第八批：全屏安全条也注入低电阈值 → main.qml 注入点 2 处，
    // 合计 4（内含口径：阈值键名不变，仍是单一真相）
    QVERIFY(source.count(QStringLiteral("lowPct: appSettings.fleetLowBatteryPct"))
            + topBarSrc.count(QStringLiteral("lowPct: appSettings.fleetLowBatteryPct"))
            + source.count(QStringLiteral("lowBatteryPct: appSettings.fleetLowBatteryPct")) == 4);
    QVERIFY(source.contains(QStringLiteral(
        "v.batteryRemaining >= appSettings.fleetLowBatteryPct")));
}

// 恒单机化契约（2026-11-12 用户决策，替代原 singleUavMode 开关契约）：
// feature/single-uav 分支多机形态已物理删除（不是开关隐藏）——
// singleUavMode/visibleCategories 机制/droneModel/他机层全部零命中；
// lowPct 三处注入与 Theme.batteryTier 单一真相保留（键名不迁移）。
void TestMapQml::singleUavModeContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString page = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // ---- 开关与机制防复活 ----
    QVERIFY2(!source.contains(QStringLiteral("singleUavMode")),
             "singleUavMode toggle must stay removed (always single)");
    QVERIFY2(!page.contains(QStringLiteral("singleUavMode")),
             "singleUavMode setting must stay removed (always single)");
    QVERIFY2(!page.contains(QStringLiteral("visibleCategories")),
             "category filtering must stay removed (always single)");
    QVERIFY2(!page.contains(QStringLiteral("stackIndexFor")),
             "category index reverse lookup must stay removed (always single)");
    // 页面索引回直取（侧栏不再过滤分类，可见下标即页面下标）
    QVERIFY(page.contains(QStringLiteral("currentIndex: categoryList.currentIndex")));

    // ---- 低电阈值单一真相保留（键名不迁移，AGENTS 红线）----
    // 低电阈值单一真相保留（键名不迁移，AGENTS 红线）
    // 顶栏电池徽章的阈值注入随 S-43 迁入 TopBar；2026-12-14 四格田字
    // 拆为 TelemetryQuad 后，第三处为 main.qml 的 lowBatteryPct 注入。
    const QString topBarSrc = qmlSource(QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");
    // 2026-12-14 第八批：全屏安全条也注入低电阈值 → main.qml 注入点 2 处，
    // 合计 4（内含口径：阈值键名不变，仍是单一真相）
    QVERIFY(source.count(QStringLiteral("lowPct: appSettings.fleetLowBatteryPct"))
            + topBarSrc.count(QStringLiteral("lowPct: appSettings.fleetLowBatteryPct"))
            + source.count(QStringLiteral("lowBatteryPct: appSettings.fleetLowBatteryPct")) == 4);
    QVERIFY(source.contains(QStringLiteral(
        "v.batteryRemaining >= appSettings.fleetLowBatteryPct")));
    // 设置页「通用」分类承载阈值字段
    QVERIFY(page.contains(QStringLiteral("store.fleetLowBatteryPct")));
}

// 引导操作契约（2026-11-28）：地图指点飞行 / ROI / 控制栏引导组 / 虚拟摇杆。
// 守护点：
//  · 指点飞行与 ROI 必须走"工具列显式选点模式 + 单击 + requestControl
//    确认链路"，不允许地图单击直接下发飞行指令（误触防线）；
//  · 位置目标类指令不允许用 DO_REPOSITION 兜底（ArduPilot 的
//    COMMAND_LONG 形态没有帧映射，会被判 UNSUPPORTED）；
//  · 引导参数按钮必须在控制确认勾选后可用（与解锁/起飞同一条门禁）；
//  · 虚拟摇杆只在 manualControlAllowed() 为真时发包，模式切走即自动停用。
void TestMapQml::guidedOpsContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available");

    // ---- 地图指点飞行 / ROI 选点：显式模式 + 取点落 WGS84 ----
    QVERIFY(source.contains(QStringLiteral("property bool guidedClickMode")));
    QVERIFY(source.contains(QStringLiteral("property bool roiPickMode")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.requestGuidedTarget(")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("host.requestRoiPoint(")));
    // 取点必须经 containerToWgsPoint（瓦片基准 → WGS84），位置目标是 WGS84
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral(
        "var gw = host.containerToWgsPoint(mapInput.pendingClick.x")));
    // EF-05：右键上下文菜单（指点/测距/加航点共用既有入口）
    // 2026-12-14 菜单已拆入 components/MapContextMenu.qml，菜单内断言读组件
    const QString mapMenuSrc =
        qmlSource(QStringLiteral(":/qml/components/MapContextMenu.qml"));
    QVERIFY2(!mapMenuSrc.isEmpty(), "MapContextMenu.qml must be available to the test");
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("id: mapContextMenu")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
            .contains(QStringLiteral("acceptedButtons: Qt.LeftButton | Qt.RightButton")));
    QVERIFY(mapMenuSrc.contains(QStringLiteral("host.requestGuidedTarget(mapContextMenu.clickLat")));
    QVERIFY(mapMenuSrc.contains(QStringLiteral("host.addMeasurePointAt(mapContextMenu.clickLat")));
    QVERIFY(mapMenuSrc.contains(QStringLiteral("host.addWaypointAt(mapContextMenu.clickLat")));
    // EF-05 收尾：设为 Home（C++ DO_SET_HOME + 同一控制门禁）+ 复制坐标
    QVERIFY(mapMenuSrc.contains(QStringLiteral("text: \"设为 Home\"")));
    QVERIFY(mapMenuSrc.contains(QStringLiteral("host.controlActionEnabled(\"home\")")));
    QVERIFY(source.contains(QStringLiteral("case \"home\":")));
    QVERIFY(source.contains(QStringLiteral("flightControl.setHome(")));
    QVERIFY(mapMenuSrc.contains(QStringLiteral("text: \"复制坐标\"")));
    QVERIFY(source.contains(QStringLiteral("function copyToClipboard(text)")));

    // ---- 确认链路：guided/roi 走 requestControl 的同一门禁与确认框 ----
    QVERIFY(source.contains(QStringLiteral("case \"guided\":")));
    QVERIFY(source.contains(QStringLiteral("case \"roi\":")));
    QVERIFY(source.contains(QStringLiteral("guidedControl.gotoLocation(")));
    QVERIFY(source.contains(QStringLiteral("guidedControl.roiLocation(")));

    // ---- 控制栏引导组：改高 / 改速 / 绕点 / 清除 ROI ----
    // 2026-12-14：引导组随右栏第三行迁入 components/ControlPanel.qml
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");
    QVERIFY(control.contains(QStringLiteral("id: guidedAltField")));
    QVERIFY(control.contains(QStringLiteral("id: guidedSpeedField")));
    QVERIFY(control.contains(QStringLiteral("id: orbitRadiusField")));
    QVERIFY(control.contains(QStringLiteral("guidedControl.changeAlt(")));
    QVERIFY(control.contains(QStringLiteral("guidedControl.changeSpeed(")));
    QVERIFY(control.contains(QStringLiteral("guidedControl.orbitStart(")));
    QVERIFY(control.contains(QStringLiteral("guidedControl.orbitStop()")));
    QVERIFY(control.contains(QStringLiteral("guidedControl.roiClear()")));
    // 引导参数按钮受控制确认勾选约束（与解锁/起飞同一条门禁）
    QVERIFY(control.contains(QStringLiteral("enabled: host.guidedFlightReady")));
    QVERIFY(control.contains(QStringLiteral("&& controlConfirmCheck.checked")));

    // ---- 虚拟摇杆：10Hz 流式 MANUAL_CONTROL + 模式自停 ----
    QVERIFY(source.contains(QStringLiteral("property bool joystickPanelOpen")));
    QVERIFY(source.contains(QStringLiteral("property bool joystickEnabled")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
            .contains(QStringLiteral("id: leftStick")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("id: rightStick")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("guidedControl.manualControl(")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("guidedControl.manualControlAllowed")));
    QVERIFY(source.contains(QStringLiteral("interval: 100")));

    // ---- 防复活：位置目标不得退回 DO_REPOSITION / DO_ORBIT ----
    QVERIFY2(!source.contains(QStringLiteral("DO_REPOSITION")),
             "position targets must not fall back to DO_REPOSITION "
             "(ArduPilot rejects its COMMAND_LONG form)");
    QVERIFY2(!source.contains(QStringLiteral("DO_ORBIT")),
             "ArduPilot has no DO_ORBIT; orbit must stay client-side");

    // ---- 新组件登记：qmldir + qrc 双处齐备（缺一真启动才炸）----
    const QString qmldir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY(qmldir.contains(QStringLiteral("JoystickPad 1.0 JoystickPad.qml")));
    const QString pad = qmlSource(QStringLiteral(":/qml/components/JoystickPad.qml"));
    QVERIFY2(!pad.isEmpty(), "JoystickPad.qml must be embedded");
    QVERIFY(pad.contains(QStringLiteral("property real nx")));
    QVERIFY(pad.contains(QStringLiteral("property real ny")));
    QVERIFY(pad.contains(QStringLiteral("property bool springBack")));

    // ---- 返航入槽（方案 v1.1 2.③ + 第 8 节）：地面站只做任务级开关，
    //      必须走 requestControl 的同一门禁与确认框，不得直连伴飞端 ----
    QVERIFY(source.contains(QStringLiteral("case \"dock\":")));
    QVERIFY(source.contains(QStringLiteral("visionLink.startReturnDocking()")));
    QVERIFY(source.contains(QStringLiteral("visionLink.connected")));
    QVERIFY(control.contains(QStringLiteral("text: \"返航入槽\"")));
    QVERIFY(source.contains(QStringLiteral("返航入槽需要飞机已在空中")));
    // 阶段 STATUSTEXT 必须进汉化词典（VLS: 前缀），否则消息中心显示英文
    const QString statustextCn = qmlSource(
        QStringLiteral(":/qml/scripts/StatustextCn.js"));
    QVERIFY2(!statustextCn.isEmpty(), "StatustextCn.js must be embedded");
    QVERIFY(statustextCn.contains(QStringLiteral("\"VLS:RETURN\"")));
    QVERIFY(statustextCn.contains(QStringLiteral("\"VLS:DESCEND\"")));

    // ---- 伴飞端 UI 合并（2026-11-28 用户决策）：文字主体（阶段步骤条/
    //      当前用码/任务耗时/入槽结论）进 PlanMap，视频上只留一行极小角标；
    //      检测框与中心十字仍必须留在视频上（视觉锁定的直观证据）----
    // 同日再合并：原地图左下角浮层面板删除，状态并入「控制 → 飞行状态」
    // 信息栏（VisionStatusBlock，只读），任务开关并入「控制操作」栏，
    // 观察与执行仍物理分家（2026-11-27 分区约定）。
    QVERIFY2(!source.contains(QStringLiteral("VisionLandPanel")),
             "floating vision panel must be gone (merged into flight status)");
    // 步骤条实例与任务开关按钮都随右栏第三行迁入 ControlPanel.qml（2026-12-14）
    QVERIFY(control.contains(QStringLiteral("VisionStatusBlock {")));
    const QString vlBlock = qmlSource(
        QStringLiteral(":/qml/components/VisionStatusBlock.qml"));
    QVERIFY2(!vlBlock.isEmpty(), "VisionStatusBlock.qml must be embedded");
    QVERIFY(vlBlock.contains(QStringLiteral(
        "readonly property var stepNames: [\"返航\", \"对准\", \"下降\", \"末端\", \"落地\"]")));
    QVERIFY(vlBlock.contains(QStringLiteral("function phaseStep(")));
    QVERIFY(vlBlock.contains(QStringLiteral("visionLink.activeTag")));
    QVERIFY(vlBlock.contains(QStringLiteral("visionLink.taskSeconds")));
    // 信息块只读：任务开关按钮必须留在操作栏，不许回流到信息栏
    QVERIFY(!vlBlock.contains(QStringLiteral("startVisionLanding(")));
    QVERIFY(!vlBlock.contains(QStringLiteral("abortVision(")));
    QVERIFY(control.contains(QStringLiteral("visionLink.startVisionLanding()")));
    QVERIFY(control.contains(QStringLiteral("visionLink.abortVision()")));

    // ---- 视觉伴飞端地址可配（2026-11-29 集成到 UAVControl）----
    // 真机视觉节点在树莓派（<IP>:8765，经电台网），地址必须可配置并
    // 持久化；默认 127.0.0.1:8765 保持仿真/嵌入形态零改动。
    // 持久化与落盘处理器随 B1 迁入 stores/Store.qml（2026-12-16），
    // 消费接线（main.qml 的显式注入）留在 main.qml。
    const QString visionStoreSrc = qmlSource(
        QStringLiteral(":/qml/stores/Store.qml"));
    QVERIFY2(!visionStoreSrc.isEmpty(), "Store.qml must be available to the test");
    QVERIFY(visionStoreSrc.contains(QStringLiteral(
        "property string visionEndpoint: \"127.0.0.1:8765\"")));
    // 2026-12-03：端点变化同时把图传时钟同步目标切到同一台 Pi（块式 handler）
    QVERIFY(visionStoreSrc.contains(QStringLiteral(
        "onVisionEndpointChanged: {")));
    QVERIFY(visionStoreSrc.contains(QStringLiteral(
        "visionLink.endpoint = visionEndpoint")));
    QVERIFY(visionStoreSrc.contains(QStringLiteral(
        "videoStream.clockHost = visionEndpoint.split")));
    QVERIFY(source.contains(QStringLiteral(
        "visionLink.endpoint = appSettings.visionEndpoint")));
    QVERIFY(source.contains(QStringLiteral(
        "visionConnected: visionLink.connected")));
    const QString settingsSrc = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settingsSrc.isEmpty(), "SettingsPage.qml must be embedded");
    QVERIFY(settingsSrc.contains(QStringLiteral("id: deviceHostInput")));
    QVERIFY(settingsSrc.contains(QStringLiteral("store.deviceHost = text.trim()")));
    // 控制地址改为设备地址 + 固定 8765（2026-12-03 合并）
    QVERIFY(settingsSrc.contains(QStringLiteral("+ \":8765\"")));
}

// 操作入口收敛契约（2026-11-30 用户决策）
// 守护点：
//  · RTL / LAND 在控制栏内只保留一个主入口（应急机动组），全屏安全条保留
//    一个可达入口（全屏时右栏不可见，属刻意冗余）——不得再多出第三个；
//  · 常用模式快钮不再重复 RTL，改为 GUIDED（地图指点/摇杆/起飞的前置模式）；
//  · 视觉任务入口 = 正式「返航入槽」+ 演示「视觉自检」+ 安全「视觉中止」，
//    "视觉降落"这一与「起飞」语义重叠的叫法必须下线。
void TestMapQml::controlEntryPointContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available");
    // 2026-12-14：控制操作栏（含视觉任务开关）拆为 components/ControlPanel.qml。
    // 入口计数按"主文件 + 控制区"求和——全屏安全条仍留在主文件。
    const QString control = qmlSource(
        QStringLiteral(":/qml/components/ControlPanel.qml"));
    QVERIFY2(!control.isEmpty(), "ControlPanel.qml must be available to the test");

    // ---- RTL / LAND：两个入口封顶（应急组 + 全屏安全条）----
    // 2026-12-14：应急组在控制区组件内、全屏安全条在安全条组件内（均 host.），
    // 主文件只剩实例化与注入
    const QString safetyBarEntries = qmlSource(
        QStringLiteral(":/qml/components/FullscreenSafetyBar.qml"));
    QVERIFY2(control.count(QStringLiteral("host.requestControl(\"rtl\")"))
             + safetyBarEntries.count(QStringLiteral("host.requestControl(\"rtl\")")) == 2,
             "RTL must have exactly two entry points (ops group + fullscreen bar)");
    QVERIFY2(control.count(QStringLiteral("host.requestControl(\"land\")"))
             + safetyBarEntries.count(QStringLiteral("host.requestControl(\"land\")")) == 2,
             "LAND must have exactly two entry points (ops group + fullscreen bar)");
    QVERIFY2(!control.contains(QStringLiteral("[\"AUTO\", \"LOITER\", \"RTL\"]")),
             "quick-mode buttons must not repeat RTL (2026-11-30 dedup)");
    QVERIFY(control.contains(QStringLiteral(
        "model: [\"AUTO\", \"LOITER\", \"GUIDED\"]")));

    // ---- 视觉任务：唯一正式入口 + 演示/安全两类动作 ----
    QVERIFY(control.contains(QStringLiteral("text: \"返航入槽\"")));
    QVERIFY(control.contains(QStringLiteral("\"视觉自检\"")));
    // 2026-12-03：视觉自检改为两步确认（首次点击进入待确认态）
    QVERIFY(source.contains(QStringLiteral("property bool visionStartConfirm")));
    QVERIFY(control.contains(QStringLiteral("\"再次点击确认\"")));
    // G7：任务中常显，8765 离线也不消失；文案明示重连补发
    QVERIFY(control.contains(QStringLiteral("\"视觉中止（离线·重连补发）\"")));
    QVERIFY(control.contains(QStringLiteral("visible: visionLink.taskActive")));
    QVERIFY(control.contains(QStringLiteral("|| visionLink.taskActive")));
    QVERIFY2(!control.contains(QStringLiteral("text: \"视觉降落\"")),
             "演示路径不得再叫「视觉降落」（与「起飞」语义重叠，改名视觉自检）");
    QVERIFY2(source.count(QStringLiteral("visionLink.startReturnDocking()")) == 1,
             "return-docking must stay the single production entry");
    QVERIFY2(control.count(QStringLiteral("visionLink.startVisionLanding()")) == 1,
             "self-test demo must stay a single explicit entry");
    QVERIFY2(control.count(QStringLiteral("visionLink.abortVision()")) == 1,
             "abort is a safety action with exactly one entry");
}

// 遥控器接入契约（2026-11-30）
// 守护点：
//  · 遥控器与虚拟摇杆必须是同一个 10Hz 发送器（两路 MANUAL_CONTROL 互相
//    覆盖会让杆量抖动），且共用 manualControlHint 门禁；
//  · 遥控器接管时摇杆盘只做实时回显（interactive=false，鼠标不许抢写）；
//  · 轴映射可配（不同发射机轴序不同）并持久化到 appSettings.rcAxisMap，
//    启动显式注入（Settings 初值不触发 changed）；
//  · 返航入槽改走飞控标准 RTL，阶段名 RETURN_RTL 必须有中文词条。
void TestMapQml::rcInputContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available");

    // ---- 单一发送器 + 统一门禁 ----
    QVERIFY(source.contains(QStringLiteral("readonly property bool rcDriving:")));
    QVERIFY(source.contains(QStringLiteral(
        "Boolean(rcInput && rcInput.enabled && rcInput.connected && rcInput.active)")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("running: host.joystickPanelOpen")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral(
        "&& (host.joystickEnabled || host.rcDriving)")));
    QVERIFY2(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).count(QStringLiteral("id: stickTimer")) == 1,
             "joystick + RC must share one 10Hz sender");
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
            .contains(QStringLiteral("function mirrorRcToPads()")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml"))
            .contains(QStringLiteral("Math.round(rcInput.pitch * 1000)")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("Math.round(rcInput.throttle * 1000)")));
    // 门禁一票否决：模式切走/上锁时两源一起停用（不许继续盲发 RC 覆盖）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("if (!guidedControl.manualControlAllowed)")));

    // ---- 回显：接管期摇杆盘禁拖，松杆归中 ----
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("interactive: !host.rcDriving")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("function resetPads()")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("rightStick.nx = rcInput.roll")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("leftStick.ny = rcInput.throttle * 2 - 1")));
    const QString pad = qmlSource(QStringLiteral(":/qml/components/JoystickPad.qml"));
    QVERIFY(pad.contains(QStringLiteral("property bool interactive")));
    QVERIFY(pad.contains(QStringLiteral("enabled: pad.interactive")));

    // ---- 轴映射：可配 + 持久化 + 启动注入（声明与落盘随 B1 迁入 Store.qml）----
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property string rcAxisMap: \"x,y,z,r\"")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml")).contains(
        QStringLiteral("onRcAxisMapChanged: rcInput.axisMap = rcAxisMap")));
    QVERIFY(source.contains(QStringLiteral(
        "rcInput.axisMap = appSettings.rcAxisMap")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral("model: host.rcAxisItems")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/MapStage.qml")).contains(QStringLiteral(
        "onActivated: host.setRcAxis(index, currentIndex)")));
    QVERIFY(source.contains(QStringLiteral("function rcAxisComboIndex(fn)")));
    QVERIFY(source.contains(QStringLiteral("function rcRawAxisText()")));

    // ---- 返航入槽 = 标准 RTL + 视觉末端 ----
    QVERIFY(source.contains(QStringLiteral(
        "返航入槽（RTL 返航到机槽上空，再视觉对准下降入槽）")));
    const QString vlBlock = qmlSource(
        QStringLiteral(":/qml/components/VisionStatusBlock.qml"));
    QVERIFY(vlBlock.contains(QStringLiteral("phase === \"RETURN_RTL\"")));
    QVERIFY(vlBlock.contains(QStringLiteral(
        "case \"RETURN_RTL\": return \"RTL 返航\"")));
    const QString statustextCn = qmlSource(
        QStringLiteral(":/qml/scripts/StatustextCn.js"));
    QVERIFY(statustextCn.contains(QStringLiteral("\"VLS:RETURN_RTL\"")));
}

// G1/G4/G5 可用性契约（2026-12-03，UX 分析文档 P1 批次）：
//   G1 视频区图传预设快切：选中即重建流（纯动作），配置仍在设置页；
//   G4 顶栏视觉状态 chip：只读阶段 + 实测延迟，点击聚焦控制区，
//      HTCAPTION 豁免带必须覆盖（否则点击被拖动区吞掉）；
//   G5 图传画面质量角标：解码帧率 / 端到端延迟两项常显（2026-12-28
//      删减：RTT 为数传读数语义错位移出，链路页签已有），数值全部
//      来自 C++ 单一真相（videoStream）。
void TestMapQml::videoQuickSwitchContractIsPresent()
{
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!mainSrc.isEmpty(), "main.qml must be available to the test");

    // 2026-12-14 弹层拆分第四批：预设快切/失败诊断弹层拆入组件，断言读组件
    const QString vPresetPopup =
        qmlSource(QStringLiteral(":/qml/components/VideoPresetPopup.qml"));
    const QString vFailPopup =
        qmlSource(QStringLiteral(":/qml/components/VideoFailurePopup.qml"));
    QVERIFY2(!vPresetPopup.isEmpty() && !vFailPopup.isEmpty(),
             "video popup components must be available to the test");
    // ---- G1：预设快切（动作入口，不复活配置弹层）----
    QVERIFY(mainSrc.contains(QStringLiteral("function switchVideoPreset(presetUrl)")));
    QVERIFY(mainSrc.contains(QStringLiteral("videoStream.start(url)")));
    QVERIFY(vPresetPopup.contains(QStringLiteral("id: videoPresetPopup")));
    QVERIFY(vPresetPopup.contains(QStringLiteral("model: videoPresetPopup.presetList")));
    QVERIFY(vPresetPopup.contains(QStringLiteral("host.videoPresetsByMru()")));
    QVERIFY(vPresetPopup.contains(QStringLiteral("text: \"图传预设（选中即连接）\"")));
    QVERIFY2(!mainSrc.contains(QStringLiteral("id: videoUrlDialog")),
             "主界面不得复活图传配置弹层（配置统一设置页）");
    // ER-02：失败分类 + 诊断弹层（原因/建议/重试/去设置）
    QVERIFY(mainSrc.contains(QStringLiteral("videoStream.failureKind")));
    QVERIFY(vFailPopup.contains(QStringLiteral("videoStream.failureHint")));
    QVERIFY(vFailPopup.contains(QStringLiteral("id: videoFailurePopup")));
    QVERIFY(vFailPopup.contains(QStringLiteral("text: \"重试连接\"")));
    QVERIFY(vFailPopup.contains(QStringLiteral("text: \"去设置\"")));
    // 失败弹层的打开条件在状态 chip 点击处理（2026-12-14 起随视频舞台
    // 迁入 components/VideoStage.qml）
    const QString videoStageSrc = qmlSource(
        QStringLiteral(":/qml/components/VideoStage.qml"));
    QVERIFY2(!videoStageSrc.isEmpty(), "VideoStage.qml must be available to the test");
    QVERIFY(videoStageSrc.contains(QStringLiteral("videoFailurePopup.open()")));
    // EF-03 / G10：Ctrl+1 按角色解析主流预设，不按预设序号硬编码。
    // 2026-12-07 单路带框流：B 路 7009 退役，Ctrl+2/B 角色与 /watch 心跳删除。
    QVERIFY(mainSrc.contains(QStringLiteral("function videoPresetUrlForRole(role)")));
    QVERIFY(mainSrc.contains(QStringLiteral("sequence: \"Ctrl+1\"")));
    QVERIFY(!mainSrc.contains(QStringLiteral("sequence: \"Ctrl+2\"")));
    QVERIFY(mainSrc.contains(
        QStringLiteral("root.videoPresetUrlForRole(\"A\")")));
    QVERIFY(mainSrc.contains(QStringLiteral("if (role !== \"A\") return \"\"")));
    QVERIFY(!mainSrc.contains(QStringLiteral("function watchPingUrl()")));
    QVERIFY(!mainSrc.contains(QStringLiteral("id: watchPingTimer")));
    QVERIFY(!mainSrc.contains(QStringLiteral("{ name: \"树莓派 标注 B\"")));
    // 已持久化在 QSettings 的旧 B 预设也要过滤，不能只删默认数组
    QVERIFY(mainSrc.contains(QStringLiteral("VideoSource.isRetiredB(rawUrl)")));
    // 组播标准化：RFC 2365 本地作用域 + IANA 动态端口；旧地址自动迁移
    const QString videoSourceJs = qmlSource(
        QStringLiteral(":/qml/scripts/VideoSource.js"));
    QVERIFY(mainSrc.contains(
        QStringLiteral("udp://@239.255.42.22:57008")));
    QVERIFY(videoSourceJs.contains(
        QStringLiteral("function migrateLegacy(url)")));
    QVERIFY(videoSourceJs.contains(
        QStringLiteral("225.0.0.22:7008\", \"239.255.42.22:57008")));
    QVERIFY(videoSourceJs.contains(
        QStringLiteral("225.0.0.23:7009\", \"239.255.42.22:57008")));
    // UX-EF-03 补齐：录像/消息中心快捷键，动作与按钮共用同一入口函数
    QVERIFY(mainSrc.contains(QStringLiteral("function toggleVideoRecording()")));
    QVERIFY(mainSrc.contains(QStringLiteral("sequence: \"Ctrl+R\"")));
    QVERIFY(mainSrc.contains(QStringLiteral("sequence: \"Ctrl+M\"")));
    QVERIFY(videoStageSrc.contains(QStringLiteral("host.toggleVideoRecording()")));
    QVERIFY(mainSrc.contains(QStringLiteral("topBar.toggleMessageCenter()")));
    // MI-01：可点叠层 chip 悬停统一（预设/录制/连接三处；随视频舞台迁入组件）
    QCOMPARE(videoStageSrc.count(QStringLiteral("property bool hovered: false")), 3);
    QVERIFY(videoStageSrc.contains(QStringLiteral("hovered ? Theme.overlayForeground")));
    // MI-03：预设弹层键盘导航 + 触摸档 44px 行高（弹层已拆入组件）
    QVERIFY(vPresetPopup.contains(QStringLiteral("Keys.onUpPressed")));
    QVERIFY(vPresetPopup.contains(QStringLiteral("Keys.onDownPressed")));
    QVERIFY(vPresetPopup.contains(QStringLiteral("videoPresetPopup.touchMode ? 44 : 28")));
    QVERIFY(vPresetPopup.contains(QStringLiteral("videoPresetPopup.activate(index)")));
    // EF-04：预设 MRU 置顶 + “上次使用”行
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property string videoPresetMrJson")));
    QVERIFY(mainSrc.contains(QStringLiteral("function videoPresetsByMru()")));
    QVERIFY(mainSrc.contains(QStringLiteral("root.recordVideoPresetUse(presetUrl)")));
    QVERIFY(vPresetPopup.contains(QStringLiteral("host.lastUsedPresetName()")));
    // EF-02：命令面板 Ctrl+K + 单一动作注册表
    QVERIFY(mainSrc.contains(QStringLiteral("function commandRegistry()")));
    // U3（2026-12-15）：动作面扩容——设置分类直达 / 飞行回放 / 曲线导出
    QVERIFY(mainSrc.contains(QStringLiteral("settingsPage.openPage(\"video\")")));
    QVERIFY(mainSrc.contains(QStringLiteral("settingsPage.openPage(\"params\")")));
    QVERIFY(mainSrc.contains(QStringLiteral("settingsPage.openPage(\"link\")")));
    QVERIFY(mainSrc.contains(QStringLiteral("settingsPage.openPage(\"sensor\")")));
    QVERIFY(mainSrc.contains(QStringLiteral("settingsPage.openPage(\"chart\")")));
    QVERIFY(mainSrc.contains(QStringLiteral("id: \"flight.replay\"")));
    QVERIFY(mainSrc.contains(QStringLiteral("root.openFlightReplayLatest()")));
    QVERIFY(mainSrc.contains(QStringLiteral("id: \"chart.session\"")));
    QVERIFY(mainSrc.contains(QStringLiteral("id: \"chart.export\"")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/CommandPalettePopup.qml"))
            .contains(QStringLiteral("id: commandPalette")));
    QVERIFY(mainSrc.contains(QStringLiteral("sequence: \"Ctrl+K\"")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/CommandPalettePopup.qml"))
            .contains(QStringLiteral("host.runCommand(id)")));
    // PS-06：触摸档视频叠层 chip 命中高度 44（chip 随视频舞台迁入组件）
    QVERIFY(videoStageSrc.count(QStringLiteral("height: touchMode ? 44 : 24")) >= 4);
    // MI-02：命令按钮内联 pending/ok/fail
    const QString actionButtonSrc = qmlSource(
        QStringLiteral(":/qml/components/ActionButton.qml"));
    QVERIFY2(!actionButtonSrc.isEmpty(), "ActionButton.qml must be available");
    QVERIFY(actionButtonSrc.contains(QStringLiteral("property string state: \"idle\"")));
    QVERIFY(actionButtonSrc.contains(QStringLiteral("readonly property string displayText:")));
    // U5（2026-12-15）：ok 态保留动作名（只追加 ✓），不再替换为"已发送"
    QVERIFY(actionButtonSrc.contains(QStringLiteral("state === \"ok\"      ? text + \" ✓\"")));
    QVERIFY(!actionButtonSrc.contains(QStringLiteral("? \"已发送\"")));
    QVERIFY(mainSrc.contains(QStringLiteral("function controlButtonState(action)")));
    // 按钮状态接线随控制区迁入 ControlPanel.qml（2026-12-14）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/ControlPanel.qml"))
            .contains(QStringLiteral("state: host.controlButtonState(\"land\")")));

    // ---- G5：质量角标两项（无数据显 "—"，不伪装 0；随视频舞台迁入组件；
    //      2026-12-28 删减 RTT——数传读数归链路页签，VideoStage 不再消费 rttMs）----
    QVERIFY(videoStageSrc.contains(QStringLiteral("id: videoQualityChip")));
    QVERIFY2(!videoStageSrc.contains(QStringLiteral("linkManager.rttMs")),
             "RTT 读数应已移出图传叠层（链路页签承担）");
    QVERIFY(videoStageSrc.contains(QStringLiteral("videoStream.decodeFps")));
    QVERIFY(videoStageSrc.contains(QStringLiteral("videoStream.latencyMs")));

    // ---- G4：顶栏视觉状态 chip ----
    const QString topBarSrc = qmlSource(
        QStringLiteral(":/qml/components/TopBar.qml"));
    QVERIFY2(!topBarSrc.isEmpty(), "TopBar.qml must be available to the test");
    QVERIFY(topBarSrc.contains(QStringLiteral("id: visionChip")));
    QVERIFY(topBarSrc.contains(
        QStringLiteral("property bool visionConnected: false")));
    QVERIFY(topBarSrc.contains(
        QStringLiteral("property string visionPhase: \"OFFLINE\"")));
    QVERIFY(topBarSrc.contains(QStringLiteral("signal controlFocusRequested()")));
    QVERIFY(topBarSrc.contains(QStringLiteral("function visionChipLabel()")));
    // Ctrl+M 与顶栏图标共用同一弹层开关（不复制 opened 判定）
    QVERIFY(topBarSrc.contains(QStringLiteral("function toggleMessageCenter()")));
    QVERIFY(topBarSrc.contains(QStringLiteral("onClicked: root.toggleMessageCenter()")));
    // UX-EM-01：就绪聚合 chip 已撤销（2026-12-28 删减），双入口收敛为徽章
    QVERIFY(!topBarSrc.contains(QStringLiteral("id: readyChip")));
    QVERIFY(!topBarSrc.contains(QStringLiteral("root.missionReady")));
    QVERIFY(!mainSrc.contains(QStringLiteral("missionReady: root.missionReady")));
    QVERIFY(!mainSrc.contains(QStringLiteral("readonly property bool missionReady")));
    QVERIFY(topBarSrc.contains(QStringLiteral("function openPreflightList()")));
    QVERIFY(mainSrc.contains(QStringLiteral("topBar.openPreflightList()")));
    // 三路 + 预检必需项缺口清单仍由诊断包导出（不随 UI chip 撤销而丢失）
    QVERIFY(mainSrc.contains(QStringLiteral("function missionReadyGaps()")));
    QVERIFY(mainSrc.contains(QStringLiteral("preflightGaps: root.missionReadyGaps()")));
    // 豁免带：chip 宽度必须计入右端，否则点击被 HTCAPTION 拖动区吃掉
    QVERIFY(topBarSrc.contains(QStringLiteral("Math.round(visionChip.width)")));
    // 只读注入与聚焦动作接线（main.qml 侧）
    QVERIFY(mainSrc.contains(QStringLiteral("visionConnected: visionLink.connected")));
    QVERIFY(mainSrc.contains(QStringLiteral("visionPhase: visionLink.phase")));
    QVERIFY(mainSrc.contains(
        QStringLiteral("onControlFocusRequested: root.focusControlArea()")));
    QVERIFY(mainSrc.contains(QStringLiteral("function focusControlArea()")));
    // 步骤条随右栏第三行迁入 ControlPanel.qml（2026-12-14）；主文件只留
    // focusControlArea → controlPanel.focusVisionBlock() 的转发
    QVERIFY(mainSrc.contains(QStringLiteral("controlPanel.focusVisionBlock()")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/ControlPanel.qml"))
            .contains(QStringLiteral("id: visionStatusBlock")));

    // MI-05：空态三词语义单点（Theme.emptyText/emptyHint）
    const QString themeSrc = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!themeSrc.isEmpty(), "Theme.qml must be available to the test");
    QVERIFY(themeSrc.contains(QStringLiteral("function emptyText(kind)")));
    QVERIFY(themeSrc.contains(QStringLiteral("function emptyHint(kind)")));
    // 空态文案随视频舞台迁入 components/VideoStage.qml（2026-12-14 第七批）
    QVERIFY(qmlSource(QStringLiteral(":/qml/components/VideoStage.qml"))
            .contains(QStringLiteral("Theme.emptyText(\"device\")")));

    // UX-EF-01：接入中心（三路聚合 + 顺序接入）
    const QString connCenter = qmlSource(
        QStringLiteral(":/qml/components/ConnectionCenter.qml"));
    QVERIFY2(!connCenter.isEmpty(), "ConnectionCenter.qml must be available");
    QVERIFY(mainSrc.contains(QStringLiteral("ConnectionCenter {")));
    QVERIFY(mainSrc.contains(QStringLiteral("function connectionCenterConnectAll()")));
    QVERIFY(mainSrc.contains(QStringLiteral("onConnectionCenterRequested: root.openConnectionCenter()")));
    QVERIFY(topBarSrc.contains(QStringLiteral("signal connectionCenterRequested()")));
    QVERIFY(topBarSrc.contains(QStringLiteral("iconType: \"link\"")));
    // UX-ER-05：断链透明重连进度
    QVERIFY(topBarSrc.contains(QStringLiteral("linkManager.reconnectAttempt")));
    QVERIFY(topBarSrc.contains(QStringLiteral("linkManager.reconnectRecovered")));

    // UX-ER-01：首次运行向导
    const QString wizard = qmlSource(
        QStringLiteral(":/qml/components/OnboardingWizard.qml"));
    QVERIFY2(!wizard.isEmpty(), "OnboardingWizard.qml must be available");
    QVERIFY(wizard.contains(QStringLiteral("function openWizard()")));
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property bool onboardingDone: false")));
    QVERIFY(mainSrc.contains(QStringLiteral("onboardingStartTimer.restart()")));
    QVERIFY(mainSrc.contains(QStringLiteral("OnboardingWizard {")));
    // UX-PS-07：记住最后视图（布局互换 + 详情页签；声明随 B1 迁入 Store.qml）
    QVERIFY(qmlSource(QStringLiteral(":/qml/stores/Store.qml"))
            .contains(QStringLiteral("property bool rememberLastView: true")));
    QVERIFY(mainSrc.contains(QStringLiteral("appSettings.lastContentSwapped")));
    QVERIFY(mainSrc.contains(QStringLiteral("appSettings.lastDetailTabIndex")));
    // UX-PS-01：分界拖动（双击复位；密度档未做）
    QVERIFY(mainSrc.contains(QStringLiteral("id: splitHandle")));
    QVERIFY(mainSrc.contains(QStringLiteral("appSettings.mapWidthRatio = Math.max(0.3")));
}

void TestMapQml::themeComboBoxPopupHeightContract()
{
    const QString comboSrc = qmlSource(
        QStringLiteral(":/qml/components/ThemeComboBox.qml"));
    QVERIFY2(!comboSrc.isEmpty(), "ThemeComboBox.qml must be embedded");
    // 与 Qt 5.12 原生 ComboBox 同构：保留 implicitHeight -> contentHeight 正反馈链，
    // 由 QQuickControl 设置列表尺寸；禁止固定 Popup.height + 列表 anchors.fill
    // 或 implicitHeight: Math.min(contentHeight, ...) 自锁。
    QVERIFY(comboSrc.contains(QStringLiteral("control.count")));
    QVERIFY(comboSrc.contains(QStringLiteral("maxListH")));
    QVERIFY(comboSrc.contains(QStringLiteral("implicitHeight: contentHeight")));
    QVERIFY(comboSrc.contains(QStringLiteral("highlightMoveDuration: 0")));
    QVERIFY(!comboSrc.contains(
        QStringLiteral("implicitHeight: Math.min(contentHeight")));
    QVERIFY(comboSrc.contains(QStringLiteral("height: maxListH + topPadding + bottomPadding")));
    const QRegularExpression hFromContentRx(
        QStringLiteral("height:[^\\n]*contentItem\\.implicitHeight"));
    QVERIFY(!hFromContentRx.match(comboSrc).hasMatch());
    QVERIFY(comboSrc.contains(QStringLiteral("model: control.model")));
    QVERIFY(comboSrc.contains(QStringLiteral("closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside")));
    QVERIFY(comboSrc.contains(QStringLiteral("control.activated(index)")));
    const int lvIdx = comboSrc.indexOf(QStringLiteral("contentItem: ListView"));
    QVERIFY(lvIdx >= 0);
    const QString lvHead = comboSrc.mid(lvIdx, 260);
    QVERIFY(!lvHead.contains(QStringLiteral("anchors.fill")));
    const QRegularExpression delegateModelRx(
        QStringLiteral("model:\\s*control\\.delegateModel"));
    QVERIFY(!delegateModelRx.match(comboSrc).hasMatch());

    // 行为探针：必须挂真实 Window 并 popup.open()，只测 popup.height 无法
    // 抓到「弹层高度够但 delegate 未实例化/列表滚出视野」的向上翻转错位。
    QQmlEngine engine;
    QQmlComponent probe(&engine);
    probe.setData(QByteArray(R"(
        import QtQuick 2.12
        import QtQuick.Window 2.12
        import "qrc:/qml/components" as C
        Window {
            id: win
            width: 900; height: 700
            visible: true
            C.ThemeComboBox {
                id: box
                width: 200
                model: ["自稳", "定高", "悬停", "引导", "自动", "返航", "定点", "刹车", "降落"]
                property int lastActivated: -1
                onActivated: lastActivated = currentIndex
            }
            function clickItemText(t) {
                var lv = box.popup.contentItem;
                var ci = lv.contentItem;
                for (var i = 0; i < ci.children.length; i++) {
                    var c = ci.children[i];
                    if (c.text === t && typeof c.clicked === "function") {
                        c.clicked();
                        return true;
                    }
                }
                return false;
            }
            function popupVisible() { return box.popup.visible; }
            function lastActivated() { return box.lastActivated; }
            function openAt(yPos, curIdx) {
                if (box.popup.visible) box.popup.close();
                box.y = yPos;
                box.currentIndex = curIdx;
                box.popup.open();
            }
            function closePopup() { box.popup.close(); }
            function comboCount() { return box.count; }
            function inspectPopup() {
                var p = box.popup;
                var lv = p.contentItem;
                var ci = lv.contentItem;
                var texts = [];
                for (var i = 0; i < ci.children.length; i++) {
                    var c = ci.children[i];
                    if (c.text !== undefined && c.text.length > 0) {
                        var topInLv = c.y - lv.contentY;
                        var visH = Math.min(topInLv + c.height, lv.height)
                                   - Math.max(topInLv, 0);
                        if (visH >= c.height * 0.6)
                            texts.push(c.text);
                    }
                }
                return {
                    "popupHeight": p.height,
                    "popupY": p.y,
                    "contentY": lv.contentY,
                    "contentHeight": lv.contentHeight,
                    "texts": texts
                };
            }
        }
    )"), QUrl(QStringLiteral("qrc:/qml/__theme_combo_probe.qml")));
    QVERIFY2(!probe.isError(), qPrintable(probe.errorString()));
    QScopedPointer<QObject> obj(probe.create());
    QVERIFY2(obj, "ThemeComboBox window probe must instantiate");

    auto openAt = [&](qreal yPos, int curIdx, QVariantMap *out) {
        QVariant ret;
        QVERIFY(QMetaObject::invokeMethod(obj.data(), "openAt", Qt::DirectConnection,
                                          Q_RETURN_ARG(QVariant, ret),
                                          Q_ARG(QVariant, yPos),
                                          Q_ARG(QVariant, curIdx)));
        QTest::qWait(150);
        QVERIFY(QMetaObject::invokeMethod(obj.data(), "inspectPopup",
                                          Q_RETURN_ARG(QVariant, ret)));
        *out = ret.toMap();
    };

    QVariantMap r;
    // 场景 1：底部空间不足（向上翻转），currentIndex = 0
    openAt(650, 0, &r);
    QCOMPARE(r.value(QStringLiteral("contentY")).toReal(), 0.0);
    QVERIFY2(r.value(QStringLiteral("popupHeight")).toReal() >= 180.0,
             qPrintable(QStringLiteral("popup height=%1")
                        .arg(r.value(QStringLiteral("popupHeight")).toReal())));
    const QStringList texts0 = r.value(QStringLiteral("texts")).toStringList();
    QVERIFY2(texts0.size() >= 5,
             qPrintable(QStringLiteral("bottom/up-flip visible texts: %1").arg(texts0.join(","))));
    QVERIFY(texts0.contains(QStringLiteral("自稳")));
    QVERIFY(texts0.contains(QStringLiteral("定高")));
    QVERIFY(texts0.contains(QStringLiteral("悬停")));
    QVERIFY(texts0.contains(QStringLiteral("返航")));

    // 场景 2：底部向上翻转，currentIndex = 4，当前项必须可见且不坍缩
    openAt(650, 4, &r);
    const QStringList texts4 = r.value(QStringLiteral("texts")).toStringList();
    QVERIFY2(texts4.contains(QStringLiteral("自动")) && texts4.size() >= 5,
             qPrintable(QStringLiteral("up-flip cur=4 texts: %1").arg(texts4.join(","))));

    // 场景 3：中部向下展开，currentIndex = 0，首 6 项按序完整可见，且点选生效
    openAt(100, 0, &r);
    const QStringList textsDown = r.value(QStringLiteral("texts")).toStringList();
    const QStringList expectedTop6 = QStringList()
        << QStringLiteral("自稳") << QStringLiteral("定高") << QStringLiteral("悬停")
        << QStringLiteral("引导") << QStringLiteral("自动") << QStringLiteral("返航");
    QCOMPARE(textsDown, expectedTop6);

    QVariant clicked, lastAct, popVis;
    QVERIFY(QMetaObject::invokeMethod(obj.data(), "clickItemText", Q_RETURN_ARG(QVariant, clicked),
                                      Q_ARG(QVariant, QStringLiteral("悬停"))));
    QVERIFY(clicked.toBool());
    QVERIFY(QMetaObject::invokeMethod(obj.data(), "lastActivated", Q_RETURN_ARG(QVariant, lastAct)));
    QCOMPARE(lastAct.toInt(), 2);
    QVERIFY(QMetaObject::invokeMethod(obj.data(), "popupVisible", Q_RETURN_ARG(QVariant, popVis)));
    QVERIFY(!popVis.toBool());

    // 场景 4：中部向下展开，currentIndex = 8（最后一项），自动滚到底且显示最后几项
    openAt(100, 8, &r);
    const QStringList textsLast = r.value(QStringLiteral("texts")).toStringList();
    QVERIFY2(textsLast.contains(QStringLiteral("降落")) && textsLast.size() >= 5,
             qPrintable(QStringLiteral("down cur=8 texts: %1").arg(textsLast.join(","))));

    QMetaObject::invokeMethod(obj.data(), "closePopup");
    obj.reset();
}
