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
    QVERIFY(source.contains(QStringLiteral("id: vehicleMarker")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.positionValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.lat")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.lon")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.heading")));
}

void TestMapQml::flightControlUiContractIsPresent()
{
    QFile qml(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(qml.open(QIODevice::ReadOnly | QIODevice::Text),
             "main.qml must be available to the test");

    const QString source = QString::fromUtf8(qml.readAll());
    QVERIFY(source.contains(QStringLiteral("flightControl")));
    QVERIFY(source.contains(QStringLiteral("function requestControl(action, mode)")));
    QVERIFY(source.contains(QStringLiteral("if (!controlActionEnabled(action))")));
    QVERIFY(source.contains(QStringLiteral("\"disarm\" : \"arm\"")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"takeoff\")")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"rtl\")")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"land\")")));
    // 模式下拉显示中文（modeCn），下发经 index 反查 availableModes 英文原值
    // （协议语义与显示层解耦——currentText 已是中文，不能直接下发）
    QVERIFY(source.contains(
        QStringLiteral("flightControl.availableModes[currentIndex])")));
    // 确认弹窗改为自绘按钮后，契约只要求确认动作必须经过
    // executeConfirmedControl() 收口（按钮 onClicked 内调用）
    QVERIFY(source.contains(QStringLiteral("root.executeConfirmedControl()")));
    QVERIFY(source.contains(QStringLiteral("function executeConfirmedControl()")));
    QVERIFY(source.contains(QStringLiteral("case \"arm\": flightControl.arm(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"disarm\": flightControl.disarm(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"takeoff\": flightControl.takeoff(controlTakeoffAltitude); break")));
    QVERIFY(source.contains(QStringLiteral("case \"rtl\": flightControl.rtl(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"land\": flightControl.land(); break")));
    QVERIFY(source.contains(QStringLiteral("case \"mode\": flightControl.setMode(pendingControlMode); break")));
    QVERIFY(source.contains(QStringLiteral("!controlActionEnabled(pendingControlAction)")));
    QVERIFY(source.contains(QStringLiteral("flightControl.availableModes")));
    QVERIFY(source.contains(QStringLiteral("controlConfirmDialog")));
    QVERIFY(source.contains(QStringLiteral("flightControl.statusText")));
    QVERIFY(source.contains(QStringLiteral("function controlActionEnabled(action)")));
    QVERIFY(source.contains(QStringLiteral("function controlActionDisabledReason(action)")));
    QVERIFY(source.contains(QStringLiteral("enabled: root.controlActionEnabled(")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionEnabled(\"takeoff\")")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionEnabled(\"rtl\")")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionEnabled(\"land\")")));
    QVERIFY(source.contains(QStringLiteral("v.landedStateValid && v.landedState === 1")));
    QVERIFY(source.contains(QStringLiteral("v.flightMode === \"GUIDED\"")));
    QVERIFY(source.contains(QStringLiteral("v.gpsValid && v.positionValid")));
    QVERIFY(source.contains(QStringLiteral("v.armed && v.gpsValid && v.homeValid")));
    QVERIFY(source.contains(QStringLiteral("controlActionDisabledReason(actions[i][0])")));
    QVERIFY(source.contains(QStringLiteral("root.controlGateSummary() !== \"\"")));
    // 门禁态去重（2026-10-23 用户截图反馈两行红字重复）：
    // controlGateSummary 不再兜底返回 blockReason——同义门禁/链路文案由
    // statusText 独自承载，本行只留确认提示与逐操作前置条件
    QVERIFY(source.contains(QStringLiteral("两行红字重复")));
    QVERIFY(source.contains(QStringLiteral("text: flightControl.busy ? \"处理中\" : \"清除状态\"")));
    QVERIFY(source.contains(QStringLiteral("enabled: !flightControl.busy && flightControl.statusCode !== 0")));
    QVERIFY(source.contains(QStringLiteral("enabled: !flightControl.busy")));
    QVERIFY(source.contains(QStringLiteral("flightControl.clearStatus()")));
    QVERIFY(source.contains(QStringLiteral("if (hasHeartbeat && !hasGps)")));
    QVERIFY(source.contains(QStringLiteral("if (hasHeartbeat && !hasPosition)")));
    QVERIFY(source.contains(QStringLiteral("v.statustextSeverity <= 4")));

    // ---- 控制页布局分组（2026-11-13 行业标准审计，QGC/Mission Planner 惯例）----
    // 起飞前组（解锁/起飞）与应急机动组（返航/降落）分行，避免安全关键
    // 操作与应急动作同权平铺；起飞高度紧邻起飞动作（参数与动作同组）；
    // Armed 状态常驻标题行（状态不能只靠按钮文案推断）。
    QVERIFY(source.contains(QStringLiteral("text: \"应急机动\"")));
    QVERIFY(source.contains(QStringLiteral("\"● 已解锁\" : \"● 已上锁\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"飞行模式\"")));
    const int takeoffBtnPos = source.indexOf(QStringLiteral("text: \"起飞\""));
    const int takeoffAltPos = source.indexOf(QStringLiteral("text: \"起飞高度\""));
    QVERIFY2(takeoffBtnPos > 0 && takeoffAltPos > takeoffBtnPos,
             "takeoff altitude must sit next to the takeoff action");
}

void TestMapQml::confirmedModeIsDistinctFromRequestedMode()
{
    QFile qml(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(qml.open(QIODevice::ReadOnly | QIODevice::Text),
             "main.qml must be available to the test");

    const QString source = QString::fromUtf8(qml.readAll());
    QVERIFY(source.contains(QStringLiteral("当前模式：")));
    // 模式显示中文化（2026-10-16）：显示层经 modeCn 映射，下发/门控仍用英文标识
    QVERIFY(source.contains(QStringLiteral("root.modeCn(root.vehicle.flightMode) : \"—\"")));
    QVERIFY(source.contains(QStringLiteral("function modeCn(mode)")));
    QVERIFY(source.contains(QStringLiteral("text: \"目标模式\"")));
}

// Phase 1 的核心契约：右栏呈现的数据必须全部来自 VehicleState 的 C++ 属性，
// 缺失值呈现为 "—"，不伪装成 0。
void TestMapQml::telemetryDataBindingsContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 导航目标（MISSION_CURRENT / NAV_CONTROLLER_OUTPUT）：2026-10-20 设计图
    // 详情五卡直绑改造后，目标量由 missionEtaText 经局部 v 别名消费（ETA 行
    // 在导航坐标卡）；航点方位/当前航点行已按稿从详情退役
    QVERIFY(source.contains(QStringLiteral("v.navigationTargetValid || !v.navigationValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.currentWaypoint")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.missionTotal")));

    // Home 导航（HOME_POSITION 推导）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeNavigationValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeDistance")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeBearing")));

    // 无线电链路（RADIO_STATUS，2026-10-20 设计图通讯射频卡）：接收错误行
    // 直绑 radioRxErrors（累计计数），rssi 经 rssiPercent 归一（0~254），
    // 未报 "—" 不冒充
    QVERIFY(source.contains(QStringLiteral("v.radioStatusValid || v.radioRssi < 0")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.radioRxErrors")));

    // 传感器健康与 EKF（SYS_STATUS / EKF_STATUS_REPORT）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.sysStatusValid")));
    QVERIFY(source.contains(QStringLiteral("model: root.vehicle ? root.vehicle.sensorHealth : []")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.ekfStatusValid")));

    // 飞行时间（FLIGHT_INFORMATION / 地面站解锁计时）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.flightTimeValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.flightTimeSeconds")));

    // 电池（2026-11-10 动力电池卡删除、电池余量块只留电池条：功率/电流/
    // 耗电量明细行退役）；HDOP 缺失值（哨兵）显示 "—"（顶栏 GPS 徽章）
    QVERIFY(source.contains(QStringLiteral("id: batteryBlock")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.hdopValid")));

    // GPS 状态徽章：定位质量提升到全局状态栏，fix/星数/HDOP 由徽章直绑
    // VehicleState 唯一承载，关键遥测不再重复一行。徽章同样必须有显式
    // valid 状态 —— fixType=0 是"无定位"，不是"没有数据"。
    const QString badge = qmlSource(QStringLiteral(":/qml/components/GpsStatusBadge.qml"));
    QVERIFY2(!badge.isEmpty(), "GpsStatusBadge.qml must be available to the test");
    QVERIFY(badge.contains(QStringLiteral("property bool valid")));
    QVERIFY(source.contains(QStringLiteral("GpsStatusBadge {")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.gpsFixType")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.satellitesVisible")));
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
    // 组件属性接收三元绑定。
    QVERIFY(source.contains(QStringLiteral("attitudeValid: root.vehicle ? root.vehicle.attitudeValid : false")));
    QVERIFY(source.contains(QStringLiteral("navigationValid: root.vehicle ? root.vehicle.navigationValid : false")));
    // THR 假读数修复（2026-10-29）：油门独立 valid 位——navigationValid
    // 会被 GLOBAL_POSITION_INT 单独点亮，飞控不发 VFR_HUD 时 THR 不得
    // 伪装 0%（真实状态优先）
    QVERIFY(source.contains(QStringLiteral("throttleValid: root.vehicle ? root.vehicle.throttleValid : false")));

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
    QVERIFY(source.count(QStringLiteral("DronePFD {")) == 1);
    QVERIFY(source.contains(QStringLiteral("* 100 / 254")));

    // 能量/任务决策行（2026-10-21 现代仪表行，用户视觉基准定稿）：
    // 形态按数据性质分配——竖条=线性量（电池/链路），环=百分比/进度
    //（剩余飞行/返航余量/任务进度）。环用 ShaderEffect 弧零 Canvas，
    // 两组件同守 valid 遮罩 + Accessible 契约。
    // 2026-11-06 仪表语义形态派（用户要求"不要过于同质化"）：视频区原
    // 4 个同款 3/4 圆环按语义拆成专属形态——相对高度 AltitudeStrip
    //（竖向标尺）、地速 SpeedArc（半圆表）、Home 距离 DistanceBar（横向
    // 里程尺）。电池余量 2026-11-10 用户要求改用详情卡同款 DroneBattery
    // 条状电池（原 SegmentedRing 环灯退役，组件本体仍供链路页消费）。
    // RingGauge 退居动力页电机转速专用（实例在 MotorPanel 组件内），
    // main.qml 的 RingGauge 实例计数归零；arcSpan/arcStart 的 4 处同参
    // 调用随之消失。
    QVERIFY(source.count(QStringLiteral("RingGauge {")) == 0);
    QVERIFY(source.count(QStringLiteral("AltitudeStrip {")) == 1);
    QVERIFY(source.count(QStringLiteral("SpeedArc {")) == 1);
    QVERIFY(source.count(QStringLiteral("SegmentedRing {")) == 0);
    QVERIFY(source.count(QStringLiteral("DroneBattery {")) == 1);
    QVERIFY(source.count(QStringLiteral("DistanceBar {")) == 1);
    QVERIFY(source.count(QStringLiteral("arcSpan: 0.75")) == 0);
    QVERIFY(source.count(QStringLiteral("arcStart: 0.625")) == 0);
    // 四件登记齐备（qmldir + qml.qrc；缺一即探针/冒烟加载失败，文本测不到）
    const QString qmlDir = qmlSource(QStringLiteral(":/qml/components/qmldir"));
    QVERIFY(qmlDir.contains(QStringLiteral("AltitudeStrip 1.0 AltitudeStrip.qml")));
    QVERIFY(qmlDir.contains(QStringLiteral("SpeedArc 1.0 SpeedArc.qml")));
    QVERIFY(qmlDir.contains(QStringLiteral("SegmentedRing 1.0 SegmentedRing.qml")));
    QVERIFY(qmlDir.contains(QStringLiteral("DistanceBar 1.0 DistanceBar.qml")));
    // 新仪表契约：显式 valid（不伪装读数）、Accessible、"等待数据"占位、
    // 字体单一真相、遥测数值不动（禁 NumberAnimation）、无 Canvas
    const QString altStrip = qmlSource(QStringLiteral(":/qml/components/AltitudeStrip.qml"));
    QVERIFY2(!altStrip.isEmpty(), "AltitudeStrip.qml must be available to the test");
    QVERIFY(altStrip.contains(QStringLiteral("property bool valid")));
    QVERIFY(altStrip.contains(QStringLiteral("Accessible.name")));
    QVERIFY(altStrip.contains(QStringLiteral("等待数据")));
    QVERIFY(altStrip.contains(QStringLiteral("Theme.fontFamilyMono")));
    QVERIFY(!altStrip.contains(QStringLiteral("NumberAnimation")));
    QVERIFY(!altStrip.contains(QStringLiteral("Canvas {")));
    QVERIFY(!altStrip.contains(QStringLiteral("Consolas")));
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


// 详情区布局契约：导航/健康/电池详情在面板内部裁剪滚动；飞控控制移入"控制"页签；
// 关键值容器保留 1 列回流断点；告警覆盖姿态失效、链路与电池低于 20%。
void TestMapQml::detailPaneLayoutContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 详情在面板内部裁剪 + 滚动，不撑破右栏
    QVERIFY(source.contains(QStringLiteral("id: detailFlick")));
    QVERIFY(source.contains(QStringLiteral("clip: true")));
    QVERIFY(source.contains(QStringLiteral("ScrollBar.vertical")));

    // 详情 4 列（2026-11-10 用户要求：动力电池卡删除，电量条并入视频区
    // 右列「电池余量」块、明细行退役，详情由五卡减为四卡）：宽栏（内容宽
    // >860）四节并排一眼全览，窄行 TelemetryRow 自动紧凑字号；中栏 2 列/
    // 窄栏 1 列回流。四卡=导航坐标/飞控核心/传感器健康/通讯射频；机队节已删。
    // 高卡契约（"该框的就要框"）：四卡均 dividers 行分隔线 + stretchRows
    // 均布撑高 + Layout.fillHeight，网格至少撑满视口（detailCol.height）。
    QVERIFY(source.contains(
        QStringLiteral("columns: detailFlick.width > 860 ? 4 : detailFlick.width > 580 ? 2 : 1")));
    QVERIFY(source.contains(QStringLiteral("title: \"导航坐标\"")));
    QVERIFY2(!source.contains(QStringLiteral("title: \"动力电池\"")),
             "battery card must stay merged into the video-side battery block (2026-11-10)");
    QVERIFY(source.contains(QStringLiteral("title: \"飞控核心\"")));
    QVERIFY(source.contains(QStringLiteral("title: \"传感器健康\"")));
    QVERIFY(source.contains(QStringLiteral("title: \"通讯射频\"")));
    QVERIFY2(!source.contains(QStringLiteral("title: \"机队\"")),
             "fleet section must stay retired (2026-10-20 design)");
    QVERIFY(source.count(QStringLiteral("stretchRows: true")) == 4);
    // dividers 共 4 处 = 详情四卡（仪表行 ATT/WIND 文本卡已退役，
    // 2026-10-21 纯图形行）
    QVERIFY(source.count(QStringLiteral("dividers: true")) == 4);
    // 大屏行距封顶（2026-11-05 impeccable layout）：stretchRows 的
    // Layout.fillHeight 无上限时，高度富余会把 7 行摊到 50-70px（密度与
    // 数据内容失配、扫读变慢）。DetailSection 引入 maxRowHeight，详情四卡
    // 统一封顶 40（1080P 实际行高约 24，不触发；只在大窗口兜底）。
    QVERIFY(source.count(QStringLiteral("maxRowHeight: 40")) == 4);
    const QString detailSec = qmlSource(
        QStringLiteral(":/qml/components/DetailSection.qml"));
    QVERIFY2(!detailSec.isEmpty(), "DetailSection.qml must be available to the test");
    QVERIFY(detailSec.contains(QStringLiteral("property int maxRowHeight: 9999")));
    QVERIFY(detailSec.contains(
        QStringLiteral("item.Layout.maximumHeight = section.stretchRows")));
    QVERIFY(source.contains(QStringLiteral("height: Math.max(detailFlick.height, implicitHeight)")));
    QVERIFY2(!source.contains(QStringLiteral("title: \"微气象流场\"")),
             "WIND placeholder card must stay retired (2026-10-21)");

    // 飞控控制移入"控制"页签（页签样式收敛进 DetailTabButton 后业务语义是 label）
    QVERIFY(source.contains(QStringLiteral("label: \"控制\"")));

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
    QVERIFY(source.contains(QStringLiteral("DronePFD {")));
    QVERIFY(source.contains(QStringLiteral("Math.round(root.gaugeSize * 1.25)")));
    // 窄栏降级断点（2026-10-22 返航/任务竖条删除后由罗盘 600 承担）
    QVERIFY(source.contains(QStringLiteral("visible: controlPanel.width >= 600")));
    QVERIFY2(!source.contains(QStringLiteral("controlPanel.width >= 780")),
             "ATT/WIND cards must stay retired (2026-10-21 pure-graphic row)");
    // PFD 行左对齐（2026-10-22 用户要求：罗盘贴右栏左缘，空白集中行尾）
    QVERIFY(source.contains(QStringLiteral("Layout.alignment: Qt.AlignLeft")));
    // 航向带退役（2026-10-21）：航向读数回归自绘罗盘，入第二行
    // "导航/能量决策行"领队位（[罗盘][电池][三环][链路]圆形件一行）
    QVERIFY(source.contains(QStringLiteral("CompassGauge {")));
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
    // gaugeSize 三档（2026-10-22 竖条删除后 PFD 行唯一消费方，宽档放大
    // 铺满行宽——用户反馈两侧留白过大）
    QVERIFY(source.contains(QStringLiteral("controlPanel.width < 600 ? 150")));
    QVERIFY(source.contains(QStringLiteral(": controlPanel.width < 800 ? 198 : 240")));

    // 解锁/上锁常驻按钮：最高频安全操作一次点击直达（确认弹窗与 SITL 门禁
    // 完全复用），文案随 armed 状态切换 —— 常驻 + 控制页各一处，≥2 验证常驻存在
    QVERIFY(source.count(QStringLiteral("armed ? \"上锁\" : \"解锁\"")) >= 2);

    // 顶部遥测卡 2+2 卡列已退役（2026-10-21 环表仪表簇取代，a86282c）：
    // 组件文件保留，main.qml 用法与专属属性归零守护
    const QString tcard = qmlSource(QStringLiteral(":/qml/components/TelemetryCard.qml"));
    QVERIFY2(!tcard.isEmpty(), "TelemetryCard.qml must be available to the test");
    QVERIFY(source.count(QStringLiteral("TelemetryCard {")) == 0);
    QVERIFY(source.count(QStringLiteral("subLabel:")) == 0);
    QVERIFY(source.contains(QStringLiteral("text: \"关键遥测\"")));
    QVERIFY(source.contains(QStringLiteral("id: rightAreaTitleRow")));
    QVERIFY(source.count(QStringLiteral("visible: !root.contentSwapped && controlPanel.width >= 600")) == 2);
    QVERIFY(source.contains(QStringLiteral("function toggleVideoConnection()")));
    // 图传组顶栏常驻契约（2026-10-21）：状态 chip + 连接按钮在顶栏
    //（GPS/电池徽章同排），并入 HTCAPTION 豁免账
    QVERIFY(source.contains(QStringLiteral("id: videoLinkGroup")));
    // 解锁状态回退不得再出现假 "DISARMED" 读数（锚代码形态，注释允许提及）
    QVERIFY(!source.contains(QStringLiteral(": \"DISARMED\"")));
    // 负零归一：舍入到 0 的读数不带负号（"-0.0" 读感是负高度）
    QVERIFY(source.contains(QStringLiteral("if (parseFloat(s) === 0) s = s.replace(\"-\", \"\")")));
    QVERIFY(source.contains(QStringLiteral("function rssiPercent()")));
    // 告警条右端健康摘要（EKF2/罗盘/GPS 速读）：无告警时显示，与计数
    // 角标互斥（有告警整段让位）；未连接显示"自检通过 · 等待飞控数据流"
    QVERIFY(source.contains(QStringLiteral("root.healthSummary()")));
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
    QVERIFY(source.contains(QStringLiteral("rightPanel.height * 0.42")));
    QVERIFY(source.contains(QStringLiteral("rightPanel.height / 4")));
    QVERIFY(source.contains(QStringLiteral("clip: true")));

    // F-2 多告警可见性：计数角标 + 点击弹出完整列表（单行 elide 会把
    // 追加序在后的严重告警裁掉）
    QVERIFY(source.contains(QStringLiteral("id: alarmListPopup")));
    QVERIFY(source.contains(QStringLiteral("alarmModel.count + \" 条\"")));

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
    QVERIFY(source.count(QStringLiteral("root.touchMode ? 88 :")) >= 1);
    QVERIFY(source.contains(QStringLiteral("toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale")));
    QVERIFY(chart2.contains(QStringLiteral("property bool touchHints")));
    QVERIFY(chart2.contains(QStringLiteral("root.touchHints ? -10 : -4")));

    // 地图加载可靠性：显示层失败重试 + 当前视野失败角标 + 坏缓存自愈入口
    QVERIFY(source.contains(QStringLiteral("property int retryCount: 0")));
    QVERIFY(source.contains(QStringLiteral("property int tileFailCount: 0")));
    QVERIFY(source.contains(QStringLiteral("块瓦片加载失败")));
    QVERIFY(source.contains(QStringLiteral("tileDownloader.clearTileCache()")));
    // 切图源必须整屏刷新（2026-11-10 修复）：重试经 retrying 参与 source
    // 声明绑定，任何命令式 img.source 赋值都会永久打断绑定 —— 某图源整屏
    // 失败后切回别的源会不再跟随 tileUrl（地图空白、失败角标停在旧值）
    QVERIFY(source.contains(QStringLiteral("property bool retrying: false")));
    QVERIFY(!source.contains(QStringLiteral("img.source =")));
    QVERIFY(source.contains(QStringLiteral("!inView || retrying")));

    // 告警覆盖：电池低于可配阈值（默认 20%，设置页「机群」可调）、
    // MAVLink 链路丢失、姿态失效超时
    QVERIFY(source.contains(QStringLiteral("电池剩余电量低")));
    QVERIFY(source.contains(QStringLiteral("MAVLink 链路丢失")));
    QVERIFY(source.contains(QStringLiteral("姿态数据超时")));
    QVERIFY(source.contains(QStringLiteral("var lowPct = appSettings.fleetLowBatteryPct")));
    QVERIFY(source.contains(QStringLiteral("v.batteryRemaining >= 0 && v.batteryRemaining < lowPct")));
    QVERIFY(source.contains(QStringLiteral("batt.remainingValid && batt.remaining < lowPct")));
    QVERIFY(source.contains(QStringLiteral("v.attitudeReceived && !v.attitudeValid")));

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
    // （详情/动力/链路/曲线/航线/控制 6 个；参数页签 2026-10-23 迁入系统设置页）
    QVERIFY(source.contains(QStringLiteral("label: \"曲线\"")));
    QVERIFY(source.count(QStringLiteral("DetailTabButton {")) == 6);
    QVERIFY2(!source.contains(QStringLiteral("label: \"参数\"")),
             "param tab must stay migrated to the settings page");
    QVERIFY(source.contains(QStringLiteral("function pushChartSample()")));
    QVERIFY(source.contains(QStringLiteral("root.clearChartSamples()")));

    // 电池徽章：安全项提升到全局状态栏（与 GPS 徽章同级），直绑 VehicleState
    const QString battery = qmlSource(QStringLiteral(":/qml/components/BatteryBadge.qml"));
    QVERIFY2(!battery.isEmpty(), "BatteryBadge.qml must be available to the test");
    QVERIFY(battery.contains(QStringLiteral("property bool valid")));
    QVERIFY(source.contains(QStringLiteral("BatteryBadge {")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.batteryVoltage")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.batteryRemaining")));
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
    // 窗按钮组：60/300/900 三档，选中态读 chartWindowSec
    QVERIFY(source.contains(QStringLiteral("baseColor: root.chartWindowSec === modelData.sec")));
    QVERIFY(source.contains(QStringLiteral("property var chartWindowedSamples")));
    // 曲线图 samples 必须绑定窗口切片（实例侧至少两处：姿态曲线 + 位置曲线）
    QVERIFY(source.count(QStringLiteral("samples: root.chartWindowedSamples")) >= 2);

    // ---- S2：压降速率（root 属性 + 徽章接线 + 徽章告警态）----
    QVERIFY(source.contains(QStringLiteral("batteryDrainRate")));
    QVERIFY(source.contains(QStringLiteral("drainRate: root.batteryDrainRate")));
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
    QVERIFY(source.contains(QStringLiteral("HealthMatrix {")));
    QVERIFY(source.contains(
        QStringLiteral("healthyMask: root.vehicle ? root.vehicle.ekfStatusFlags : -1")));
    QVERIFY(source.contains(QStringLiteral("valid: root.vehicle ? root.vehicle.ekfStatusValid : false")));

    // ---- S4：Home 标记 + root 侧数据链（原为从未赋值的静态属性）----
    QVERIFY(source.contains(QStringLiteral("id: homeMarker")));
    QVERIFY(source.contains(QStringLiteral("visible: root.homeValid && root.activeDroneOnline")));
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
    QVERIFY(source.contains(QStringLiteral("DronePFD {")));
    QVERIFY(source.contains(
        QStringLiteral("positionValid: root.vehicle ? root.vehicle.positionValid : false")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.altRel")));

    // ---- M2：任务进度（当前航点/总进度/ETA + 执行航点高亮）----
    QVERIFY(source.contains(QStringLiteral("function missionEtaText()")));
    // ETA 门禁：数据无效/目标距离非正或地速过低必须显示 "—"，不给假预估
    QVERIFY(source.contains(QStringLiteral("if (v.targetDistance <= 0 || v.groundSpeed < 0.5) return \"—\"")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.missionCurrentValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.currentWaypoint === model.seq")));
    QVERIFY(source.contains(QStringLiteral("missionProgressBar.visualPosition")));

    // ---- M3：告警时间线（历史模型 + diff + 弹窗时间线区）----
    QVERIFY(source.contains(QStringLiteral("ListModel { id: alarmHistoryModel }")));
    QVERIFY(source.contains(QStringLiteral("function pushAlarmHistory(text, resolved)")));
    QVERIFY(source.contains(QStringLiteral("root.lastAlarmKeys = currentKeys")));
    QVERIFY(source.contains(QStringLiteral("时间线（最近 50 条）")));
    // 恢复事件可视化区分（绿色）
    QVERIFY(source.contains(QStringLiteral("model.resolved ? Theme.success : Theme.textPrimary")));

    // ---- M4：CSV 导出（导出函数 + ChartExporter 接线 + 结果反馈）----
    QVERIFY(source.contains(QStringLiteral("function exportChartCsv()")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.exportCsv(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.lastMessage")));
    // 无效样本落盘为空字段（断线语义），不能写 0
    QVERIFY(source.contains(QStringLiteral("s.alt === null ? \"\" : s.alt")));
    // 采样必须带时间戳（否则导出的 time 列全空）
    QVERIFY(source.contains(QStringLiteral("t: Date.now()")));

    // ---- M5：链路质量第三图（RSSI/远端 + 采样字段）----
    QVERIFY(source.contains(QStringLiteral("id: linkChart")));
    QVERIFY(source.contains(QStringLiteral("windowLabel: \"链路 RSSI\"")));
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

    // ---- D1：看板不再存在，页签 6 个（详情/动力/链路/曲线/航线/控制；
    //      链路页签 2026-10-22 新增、参数页签 2026-10-23 迁入系统设置页） ----
    QVERIFY(source.count(QStringLiteral("DetailTabButton {")) == 6);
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
    QVERIFY(paramPanel.contains(QStringLiteral("onClicked: parameterControl.setParam(")));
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
    // 多机列表由机群列承载（复用同一 droneModel 单一真相）；详情页机队
    // 分节已删（2026-10-20 设计图定稿：详情仅四卡）
    QVERIFY(source.contains(QStringLiteral("model: droneModel")));
    // 电池对比条 2026-11-10 随电池卡删除迁入动力页（≥2 电池才显示，单电池
    // 无比较语义；显示偏好 AND 门控——两条件缺一不可）
    QVERIFY(source.contains(QStringLiteral("function batteryBars()")));
    QVERIFY(source.contains(QStringLiteral("series: root.batteryBars()")));
    QVERIFY(source.contains(QStringLiteral("batteries.length >= 2")));
    // EKF 位定义单一真相：详情页状态节 HealthMatrix 消费
    QVERIFY(source.contains(QStringLiteral("property var ekfCellDefs")));
    QVERIFY(source.count(QStringLiteral("cells: root.ekfCellDefs")) == 1);
    // SYS_STATUS 聚合回退语义保留在 batteryBars（主电池单条）
    QVERIFY(source.contains(QStringLiteral("主电池")));
    // 时间维曲线单一真相不回潮：退役标记存在（文档化删除决策，防无意识回潮）
    QVERIFY(source.contains(QStringLiteral("---- 机队页已删")));
    QVERIFY(source.contains(QStringLiteral("---- 看板页已删")));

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

    // ---- D2：指标配置 + 记忆 ----
    QVERIFY(source.contains(QStringLiteral("id: chartFieldConfigPopup")));
    QVERIFY(source.contains(QStringLiteral("import Qt.labs.settings 1.0")));
    QVERIFY(source.contains(QStringLiteral("id: appSettings")));
    QVERIFY(source.contains(QStringLiteral("property string chartFieldConfig")));
    QVERIFY(source.contains(QStringLiteral("function applySavedChartConfig()")));
    QVERIFY(source.contains(QStringLiteral("function saveChartConfig()")));
    // 曲线序列定义提升为根属性（配置弹窗/持久化/图表三方共用的单一真相）
    QVERIFY(source.contains(QStringLiteral("property var chartAltFields")));
    QVERIFY(source.contains(QStringLiteral("property var chartVoltFields")));
    QVERIFY(source.contains(QStringLiteral("property var chartLinkFields")));

    // ---- D3：配置保存/导入（profile JSON）----
    QVERIFY(source.contains(QStringLiteral("chartExporter.exportProfile(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.readProfile(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.listProfiles(")));
    QVERIFY(source.contains(QStringLiteral("chartExporter.deleteProfile(")));
    QVERIFY(source.contains(QStringLiteral("id: chartProfilePopup")));

    // ---- D4：性能降采样（min/max 保极值）----
    const QString chart = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart.isEmpty(), "TelemetryChart.qml must be available to the test");
    QVERIFY(chart.contains(QStringLiteral("function _decimate(")));
    QVERIFY(chart.contains(QStringLiteral("root._decimate(vals")));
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

    // ---- R1：fmtHms 收敛到 TimeFmt.js，本地副本零残留 ----
    QVERIFY(source.contains(QStringLiteral("import \"components/TimeFmt.js\" as TimeFmt")));
    QVERIFY(source.contains(QStringLiteral("return TimeFmt.hms(seconds)")));

    // DashboardPage 已退役（P-distill）：TimeFmt 消费方只剩 main.qml
    QVERIFY2(qmlSource(QStringLiteral(":/qml/components/DashboardPage.qml")).isEmpty(),
             "DashboardPage.qml must stay retired (file removed)");

    // TimeFmt.js 必须打进 qrc（qrc 内 import 依赖打包，漏登记加载即失败）
    QVERIFY2(!qmlSource(QStringLiteral(":/qml/components/TimeFmt.js")).isEmpty(),
             "TimeFmt.js must be packaged into qrc");
}

void TestMapQml::videoStreamContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 显示绑定：frameId 递增驱动 Image 重取（image://video/）----
    QVERIFY(source.contains(
        QStringLiteral("? \"image://video/\" + videoStream.frameId : \"\"")));
    QVERIFY(source.contains(QStringLiteral("videoStream.streaming")));

    // ---- 状态可见性：statusText chip ----
    QVERIFY(source.contains(QStringLiteral("text: videoStream.statusText")));

    // ---- 连接/断开按钮：start/stop 必须经由 controller 收口 ----
    QVERIFY(source.contains(QStringLiteral("videoStream.stop()")));
    // 有保存配置一键直连（start 带保存的 URL），首次进对话框
    QVERIFY(source.contains(QStringLiteral("videoStream.start(appSettings.videoLastUrl)")));
    QVERIFY(source.contains(QStringLiteral("videoUrlDialog.open()")));

    // ---- 对话框：地址校验 + 传输模式以属性赋值落 controller ----
    // setTransportText 是 Q_PROPERTY 的 WRITE 函数，QML 直接调用会
    // TypeError（曾导致"点连接没反应"）——断言它零残留防回归
    QVERIFY2(!source.contains(QStringLiteral("videoStream.setTransportText(")),
             "transport must be assigned as a property, not called");
    QVERIFY(source.contains(QStringLiteral("id: videoUrlDialog")));
    QVERIFY(source.contains(QStringLiteral("地址需以 rtsp:// 或 srt:// 开头")));
    // 传输模式含 srt 选项（抗丢包，无线链路差时选用）
    QVERIFY(source.contains(QStringLiteral("model: [\"tcp\", \"udp\", \"srt\"]")));
    QVERIFY(source.contains(QStringLiteral("id: videoTransportBox")));
    // 图传预设快速选择：选中仅填充地址，连接仍手动点
    QVERIFY(source.contains(QStringLiteral("id: videoPresetBox")));
    QVERIFY(source.contains(QStringLiteral("model: root.videoPresetNames()")));

    // ---- 空态提示区分"可连接"与"解码库缺失" ----
    QVERIFY(source.contains(QStringLiteral("videoStream.decoderAvailable")));
    QVERIFY(source.contains(QStringLiteral("third_party/ffmpeg")));

    // ---- 配置持久化 + 一键重连：上次地址/传输模式存 appSettings ----
    QVERIFY(source.contains(QStringLiteral("property string videoLastUrl")));
    QVERIFY(source.contains(
        QStringLiteral("property string videoLastTransport")));
    QVERIFY(source.contains(
        QStringLiteral("videoStream.transport = appSettings.videoLastTransport")));
    QVERIFY(source.contains(
        QStringLiteral("videoStream.start(appSettings.videoLastUrl)")));
    // ---- 对话框打开时预填保存值 ----
    QVERIFY(source.contains(
        QStringLiteral("videoUrlInput.text = appSettings.videoLastUrl")));

    // ---- 录像按钮（2026-10-27 视频回放）：手动开关 + 断流收口 ----
    QVERIFY(source.contains(QStringLiteral("id: videoRecButton")));
    QVERIFY(source.contains(
        QStringLiteral("videoStream.recorder.recording")));
    QVERIFY(source.contains(QStringLiteral("videoStream.recorder.start()")));
    QVERIFY(source.contains(QStringLiteral("videoStream.recorder.stop()")));
    // 与连接按钮同锚收进 Row（AGENTS"同锚点多 chip 必须收进 Row"）
    QVERIFY(source.contains(QStringLiteral("id: videoTopRightChips")));

    // ---- 设置页回放分类：注入 + 分类 key + 播放器/列表接线 ----
    const QString settings = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!settings.isEmpty(), "SettingsPage.qml must be available");
    QVERIFY(settings.contains(QStringLiteral("property var recorder: null")));
    QVERIFY(settings.contains(QStringLiteral("property var playback: null")));
    QVERIFY(settings.contains(QStringLiteral("key: \"replay\"")));
    QVERIFY(settings.contains(QStringLiteral("image://playback/")));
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

    // ---- 三个挂载点：悬浮 root.contentItem / 互换 leftPanel / 停靠 videoHost ----
    QVERIFY(source.contains(
        QStringLiteral("parent: (videoFloating || videoDocking) ? root.contentItem")));
    QVERIFY(source.contains(
        QStringLiteral(": contentSwapped ? leftPanel : videoHost")));
    // 悬浮态自由几何（floatW/H），停靠态宽高绑定 parent 随布局伸缩
    QVERIFY(source.contains(
        QStringLiteral("width: (videoFloating || videoDocking) ? floatW : parent.width")));
    QVERIFY(source.contains(QStringLiteral("property real floatW: 480")));

    // ---- 拖拽链路：阈值起拖（触摸 16 / 鼠标 8）→ 悬浮跟随 → 松手判定 ----
    QVERIFY(source.contains(QStringLiteral("id: videoDragArea")));
    // 互换态拖拽关闭 + 归位动画期不可再抓取
    QVERIFY(source.contains(
        QStringLiteral("enabled: !contentSwapped && !root.videoDocking")));
    QVERIFY(source.contains(
        QStringLiteral("if (d > (root.touchMode ? 16 : 8)) videoContainer.undockVideo()")));
    QVERIFY(source.contains(QStringLiteral("function undockVideo()")));
    QVERIFY(source.contains(QStringLiteral("function clampFloatPos()")));
    QVERIFY(source.contains(QStringLiteral("function centerInRect(item)")));
    QVERIFY(source.contains(QStringLiteral("function finishDrop()")));
    // 松手判定目标：画面中心落进右栏 → 回停靠
    QVERIFY(source.contains(
        QStringLiteral("if (centerInRect(rightPanel)) { dockBack(); return }")));

    // ---- 回停靠动画：240ms OutCubic（项目动效档；减少动效档瞬时），
    //      动画结束才换父归位 ----
    QVERIFY(source.contains(QStringLiteral("id: dockBackAnim")));
    QVERIFY(source.contains(
        QStringLiteral("duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic")));

    // ---- 安全守卫：互换/地图全屏前先瞬时归位（悬浮面板不得盖住左上角
    // 全屏安全条的解锁按钮），两处守卫（互换 + 全屏）缺一不可 ----
    QVERIFY(source.count(QStringLiteral("videoContainer.dockNow()")) == 2);
    QVERIFY(source.contains(QStringLiteral("function dockNow()")));

    // ---- 投放区高亮：拖拽悬停右栏点亮，提示"松手回停靠" ----
    QVERIFY(source.contains(QStringLiteral("visible: root.videoDragOverDock")));
    QVERIFY(source.contains(QStringLiteral("松手回停靠")));

    // ---- 窗口缩放跟随钳位：悬浮面板不留在可视范围外 ----
    QVERIFY(source.contains(
        QStringLiteral("onWidthChanged: if (videoFloating) videoContainer.clampFloatPos()")));
    QVERIFY(source.contains(
        QStringLiteral("onHeightChanged: if (videoFloating) videoContainer.clampFloatPos()")));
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
void TestMapQml::settingsPageContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    const QString page = qmlSource(
        QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page.isEmpty(), "SettingsPage.qml must be available to the test");

    // ---- 入口与挂载 ----
    // 设置入口（2026-10-16 迁顶栏 QGC 风格图标按钮）：tooltip 承载名称
    QVERIFY(source.contains(QStringLiteral("toolTip: \"设置\"")));
    QVERIFY(source.contains(QStringLiteral("onClicked: settingsPage.openPage()")));
    QVERIFY(source.contains(QStringLiteral("SettingsPage {")));
    QVERIFY(source.contains(QStringLiteral("store: appSettings")));
    QVERIFY(source.contains(QStringLiteral("onBackRequested: settingsPage.visible = false")));

    // ---- 持久化键（main.qml Settings 对象与设置页共用）----
    QVERIFY(source.contains(QStringLiteral("property int touchModeOverride: -1")));
    QVERIFY(source.contains(QStringLiteral("property bool mapSatellite: false")));
    QVERIFY(source.contains(QStringLiteral("property bool rememberMapView: true")));
    QVERIFY(source.contains(QStringLiteral("property string mavlinkUdpPortsJson: \"\"")));
    // 串口链路持久化键（2026-10-22）：传输方式/端口名/波特率
    QVERIFY(source.contains(QStringLiteral("property string mavlinkTransport: \"udp\"")));
    QVERIFY(source.contains(QStringLiteral("property string mavlinkSerialName: \"\"")));
    QVERIFY(source.contains(QStringLiteral("property int mavlinkBaud: 57600")));
    QVERIFY(page.contains(QStringLiteral("store.themeMode")));
    QVERIFY(page.contains(QStringLiteral("store.touchModeOverride")));
    QVERIFY(page.contains(QStringLiteral("store.rememberMapView")));
    QVERIFY(page.contains(QStringLiteral("store.mavlinkUdpPortsJson")));
    QVERIFY(page.contains(QStringLiteral("store.mavlinkSerialName")));
    QVERIFY(page.contains(QStringLiteral("store.mavlinkBaud")));
    // 视频设置与视频对话框共用同一组键（单一真相，不允许第二出口）
    QVERIFY(page.contains(QStringLiteral("store.videoLastUrl")));
    QVERIFY(page.contains(QStringLiteral("store.videoLastTransport")));
    // 图传预设：数据/落盘归 main.qml（单一真相），设置页只做管理 UI
    QVERIFY(source.contains(QStringLiteral("property string videoPresetsJson")));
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
    QVERIFY(page.contains(
        QStringLiteral("setMapSourceRequested(modelData.value)")));
    QVERIFY(source.contains(
        QStringLiteral("onSetMapSourceRequested: root.switchMapSource(source)")));
    QVERIFY(source.contains(QStringLiteral("function switchMapSource(src)")));
    QVERIFY(source.contains(QStringLiteral("onMapSourceChanged: {")));
    QVERIFY(source.contains(
        QStringLiteral("appSettings.mapSource = mapSource")));
    // 数传链路（2026-10-26 路线 B 多链路）：添加 UDP 链路（Q_INVOKABLE）+
    // 绑定失败反馈
    QVERIFY(page.contains(QStringLiteral("linkManager.addUdpLink(port)")));
    QVERIFY(page.contains(QStringLiteral("端口绑定失败")));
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
    QVERIFY(page.contains(QStringLiteral("cacheSizeMB()")));
    // 离线包入口走跨文件信号（对话框本体在 main.qml）
    QVERIFY(page.contains(QStringLiteral("signal requestOfflinePack()")));
    QVERIFY(source.contains(QStringLiteral("onRequestOfflinePack:")));

    // ---- 详情页模块显示偏好（P-distill 迁移模块的可见性开关；
    // showFleetSection 已退役——2026-10-20 设计图详情仅四卡）----
    QVERIFY(source.contains(QStringLiteral("property bool showBatteryBars: true")));
    QVERIFY(source.contains(QStringLiteral("property bool showEkfMatrix: true")));
    QVERIFY(page.contains(QStringLiteral("showBatteryBars")));
    QVERIFY(page.contains(QStringLiteral("showEkfMatrix")));
    // 偏好与既有门控 AND（不是替换）：电池条保 ≥2 电池门控、EKF 保有效门控
    QVERIFY(source.contains(
        QStringLiteral("visible: appSettings.showBatteryBars")));
    QVERIFY(source.contains(
        QStringLiteral("visible: appSettings.showEkfMatrix")));
    QVERIFY2(!source.contains(QStringLiteral("property bool showFleetSection")),
             "fleet-section display pref must stay retired");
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
    // cacheSizeMB 返回哨兵值 42，验证跨对象调用链。
    const char *stubQml =
        "import QtQml 2.12\n"
        "QtObject {\n"
        "  property QtObject appSettings: QtObject {\n"
        "    objectName: \"appSettings\"\n"
        "    property int themeMode: -1\n"
        "    property int touchModeOverride: -1\n"
        "    property bool rememberMapView: true\n"
        "    property string mavlinkUdpPortsJson: \"\"\n"
        "    property string mavlinkSourceWhitelistJson: \"\"\n"
        "    property string mavlinkTransport: \"udp\"\n"
        "    property string mavlinkSerialName: \"\"\n"
        "    property int mavlinkBaud: 57600\n"
        "    property bool mavlinkAutoConnect: true\n"
        "    property string videoLastUrl: \"\"\n"
        "    property string videoLastTransport: \"tcp\"\n"
        "    property int dataTextScale: 1\n"
        "    property bool reduceMotion: false\n"
        "    property bool showBatteryBars: true\n"
        "    property bool showEkfMatrix: true\n"
        // 机群分类（2026-11-06）：呼号/低电阈值/轮询间隔/面板字段开关。
        // 与 main.qml 的 Settings 键一一对应——缺一个绑定即 undefined 警告
        "    property string fleetCallsignsJson: \"\"\n"
        "    property int fleetLowBatteryPct: 20\n"
        "    property int fleetScanIntervalSec: 60\n"
        "    property bool fleetShowVoltage: true\n"
        "    property bool fleetShowAlt: true\n"
        "    property bool fleetShowHome: true\n"
        "    property bool fleetShowRadio: false\n"
        // 录像容量预算（2026-11-06）：设置页读写，录像器执行
        "    property int videoRecordBudgetMb: 2048\n"
        "  }\n"
        "  property QtObject tileDownloader: QtObject {\n"
        "    objectName: \"tileDownloader\"\n"
        "    property bool downloading: false\n"
        "    property string cacheDirectory: \"C:/stub/tiles\"\n"
        "    property var cacheSizeMB: function() { return 42 }\n"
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
        "    property var addUdpLink: function(port) { return true }\n"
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
        QStringLiteral("parameterControl"), QStringLiteral("systemTheme")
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
        // 机群分类（2026-11-06）：非空机队模型让呼号行 delegate 真实
        // 实例化（ThemeField 绑 model.alias / 指标行分支都要求求值一次）
        "  ListModel {\n"
        "    id: fleetProbe\n"
        "    ListElement { sysid: 1; callsign: \"Loiter\"; alias: \"测绘A\";"
        " armed: true; online: true }\n"
        "  }\n"
        "  SettingsPage {\n"
        "    id: page\n"
        "    store: appSettings\n"
        "    mapSource: \"gaode_road\"\n"
        "    uiScaleValue: 1.0\n"
        "    fleetModel: fleetProbe\n"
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
        "    page.setMapSourceRequested(\"google_road\")\n"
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
                 == QStringLiteral("google_road"),
             "mapSource payload must be delivered");
    // 4. 全程零 QML 警告（绑定错误/未定义引用都会在这里现形）
    QVERIFY2(errors.isEmpty(),
             qPrintable(QStringLiteral("SettingsPage probe must load without "
                                      "binding warnings:\n%1").arg(errors.join(
                                          QStringLiteral("\n")))));

    delete obj;
    delete stubs;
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

    // ---- P1-2：告警分级 + 脉冲知悉 ----
    // fatal 三类（评审点名的后果最严重项）；warn 其余
    QVERIFY(source.contains(QStringLiteral("text: \"MAVLink 链路丢失\", level: \"fatal\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"电池剩余电量低\", level: \"fatal\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"姿态数据超时\", level: \"fatal\"")));
    QVERIFY(source.contains(QStringLiteral("level: \"warn\"")));
    // 知悉状态机：键集合 + 脉冲判定 + 知悉动作
    QVERIFY(source.contains(QStringLiteral("property var ackedFatalKeys: []")));
    QVERIFY(source.contains(QStringLiteral("readonly property bool fatalAlarmPulse")));
    QVERIFY(source.contains(QStringLiteral("function ackFatalAlarms()")));
    QVERIFY(source.contains(QStringLiteral("root.fatalAlarmKeys = []")));
    // 脉冲动画：350ms×2 往复、infinite、收尾不卡半透明
    QVERIFY(source.contains(QStringLiteral("SequentialAnimation on opacity")));
    QVERIFY(source.contains(QStringLiteral("running: root.fatalAlarmPulse")));
    QVERIFY(source.contains(QStringLiteral("alwaysRunToEnd: true")));
    // 呈现预算：字号走排版令牌 emphasis 档（P-typeset 后告警字号 =
    // 13×屏幕缩放×数据字号档，大字档下自动升到 15px）。
    // 2026-10-20 告警条迁入顶栏（与设置/退出同一条）：条高受顶栏 32 约束
    // （maximumHeight 26，触摸 44 档退役）；点击热区经
    // setCaptionExcludeRight 按告警状态动态豁免（HTCAPTION 纯几何判定坑）
    QVERIFY(source.contains(
        QStringLiteral("Layout.maximumHeight: 26")));
    QVERIFY(source.contains(QStringLiteral("function syncAlarmBarCaptionExclude()")));
    QVERIFY(source.contains(
        QStringLiteral("framelessHelper.setCaptionExcludeRight(")));
    QVERIFY(source.contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis")));
    // 知悉入口三通道：鼠标（单条也可点）、键盘、读屏动作
    QVERIFY(source.contains(QStringLiteral("root.ackFatalAlarms()")));
    QVERIFY(source.contains(QStringLiteral("Accessible.onPressAction: root.ackFatalAlarms()")));
    QVERIFY(source.count(QStringLiteral("Keys.onReturnPressed: root.ackFatalAlarms()")) == 1);

    // ---- P1-1：全屏安全条 ----
    QVERIFY(source.contains(QStringLiteral("id: fullscreenSafetyBar")));
    QVERIFY(source.contains(QStringLiteral("visible: root.mapFullscreen || root.videoFullscreen")));
    QVERIFY(source.contains(QStringLiteral("parent: leftPanel")));
    // 三要素：告警计数 / 解锁状态 / 解锁按钮——且按钮复用同一门禁与确认链路
    QVERIFY(source.contains(QStringLiteral("onClicked: root.requestControl(")));
    QVERIFY(source.contains(QStringLiteral("root.activeDroneOnline && root.controlActionEnabled(")));
    // 全屏时视频左上角标让位（防重叠，PRODUCT.md 无重叠约束）；
    // 有流后"图传"角标也隐藏——画面本身即身份（P-distill 减法）。
    // 停靠右栏普通态角标也隐藏——图传状态/连接入口上移到顶栏
    //（2026-10-21 迁入顶栏），此处只服务悬浮/互换态（不重复显示）。
    // 断言随 main.qml 实际缩进层级更新（critique 全量 UI 改造时同步）
    QVERIFY(source.contains(QStringLiteral("id: videoHintBox\n"
                                           "                visible: (root.videoFloating || root.contentSwapped)\n"
                                           "                         && !root.videoFullscreen && !videoStream.streaming")));
    // 视频叠层 chip 用固定暗玻璃组（overlayDark/overlayBorder/overlayText/
    // overlayForeground，不随主题翻转）——随主题的 overlay 在浅色主题是白玻璃，
    // 压视频区浅灰底上白字直接消失；状态 chip 描边承载连接态（success/中性），
    // 字色恒固定浅色（polish 2026-10-22）。空态取景括号全屏让位（P1-1 同逻辑）。
    QVERIFY(source.count(QStringLiteral("color: Theme.overlayDark")) >= 3);
    QVERIFY(source.contains(QStringLiteral(
        "border.color: activeFocus ? Theme.accent\n"
        "                              : videoStream.streaming ? Theme.success\n"
        "                              : Theme.overlayBorder")));
    QVERIFY(source.count(QStringLiteral(
        "visible: videoImage.source == \"\" && !rightTopArea.videoCollapsed")) == 2);
    QVERIFY(source.contains(QStringLiteral(
        "visible: videoImage.source == \"\" && !rightTopArea.videoCollapsed\n"
        "                     && !root.videoFullscreen")));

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

    // ---- 曲线页工具行拆两行 ----
    // 低频动作行的 4 个按钮全部存在；时间窗行与动作行分离由
    // "导出 CSV"按钮不再与时间窗模型共享同一 RowLayout 佐证（结构上
    // 两行各自声明，文本契约锚定关键宽度档位）：
    QVERIFY(source.contains(QStringLiteral("text: \"导出 CSV\"")));
    QVERIFY(source.count(QStringLiteral("root.touchMode ? 80 : Math.round(64 * uiScale)")) == 2);
    QVERIFY(source.contains(QStringLiteral("text: \"方案存档\"")));

    // ---- 曲线三图切换查看（纵滚退役防回潮）----
    QVERIFY2(!source.contains(QStringLiteral("id: chartFlick")),
             "chart vertical scroll must stay retired (chart switch 2026-10-22)");
    QVERIFY2(source.count(QStringLiteral("Layout.minimumHeight: 180")) == 0,
             "per-chart minimumHeight belonged to the retired scroll layout");
    // 图选择行：chartIndex 切换态 + 选中样式与时间窗按钮同惯例
    QVERIFY(source.contains(QStringLiteral("property int chartIndex: 0")));
    QVERIFY(source.contains(QStringLiteral("baseColor: root.chartIndex === modelData.idx")));
    // 各图同位叠放，一次一张（visible 四处各锚一图：飞行/电池/链路/振动，
    // 2026-10-23 L3 增第四图）
    QVERIFY2(source.count(QStringLiteral("visible: root.chartIndex === ")) == 4,
             "four stacked charts must toggle by chartIndex");

    // ---- 控制确认语义色 ----
    QVERIFY(source.contains(QStringLiteral("readonly property color confirmActionColor")));
    QVERIFY(source.contains(QStringLiteral("readonly property color confirmActionPressedColor")));
    QVERIFY(source.contains(QStringLiteral("baseColor: root.confirmActionColor")));
    // 三档语义：暗红（arm/disarm）/ 橙棕（飞行机动）/ 主蓝（mode）
    QVERIFY(source.contains(QStringLiteral("? Theme.dangerDeep")));
    QVERIFY(source.contains(QStringLiteral("? Theme.cautionDeep")));
    QVERIFY(source.contains(QStringLiteral(": Theme.accentDeep")));

    // ---- 解锁置灰原因提示 ----
    QVERIFY(source.contains(QStringLiteral("id: controlArmHover")));
    QVERIFY(source.contains(
        QStringLiteral("ToolTip.visible: controlArmHover.hovered")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionDisabledReason(")));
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
    QVERIFY(source.contains(QStringLiteral("property int dataTextScale: 1")));
    QVERIFY(source.contains(
        QStringLiteral("Binding { target: Theme; property: \"screenScale\"; value: root.uiScale }")));
    QVERIFY(source.contains(QStringLiteral("property: \"dataScale\"")));
    // 数据面板关键文字全部走令牌（告警条/关键遥测/分节标题）
    QVERIFY(source.contains(QStringLiteral("font.pixelSize: Theme.fontEmphasis")));
    // critique typeset 收敛（2026-10-16）：全库字号零裸数字——五档语义
    // 令牌 + 特殊载体（fontMapPin/fontIcon）全面覆盖，此前 107 处裸字号
    // 是三套字号系统并存的根源。
    // 2026-10-20 详情五卡改稿：行渲染下沉进 TelemetryRow 组件（其自身
    // fontBody 计数在下方单独守），main.qml 内联 fontBody 字面量随之减少；
    // 真正的"零裸字号"契约由末尾 mainBareFontRx 守卫兜底，此处阈值下调到
    // 35 仅作"令牌广泛使用"的弱回归哨兵（防大面积退回内联裸写）。
    QVERIFY(source.count(QStringLiteral("font.pixelSize: Theme.fontBody")) >= 35);
    // fontHeading 阈值：详情页六分节标题迁入 DetailSection 组件（框化收编），
    // main.qml 从 16 处降到 10 处，组件内另有 1 处
    QVERIFY(source.count(QStringLiteral("font.pixelSize: Theme.fontHeading")) >= 10);
    QVERIFY(source.count(QStringLiteral("font.pixelSize: Theme.fontCaption")) >= 10);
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
    QVERIFY(page.contains(QStringLiteral("store.dataTextScale = modelData.value")));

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
    QVERIFY(source.contains(QStringLiteral("series: root.batteryBars()")));
    QVERIFY(source.contains(QStringLiteral("cells: root.ekfCellDefs")));
}

// 机群功能契约（2026-10-15）：
//   1. 右拉抽屉：FleetDrawer 组件（把手/展开态/空态引导/读屏/键盘），
//      收缩只动 x（240ms OutCubic），浮层不参与布局；
//   2. 切换链路：vehicleRegistry.setCurrentSysid（C++ Q_INVOKABLE）→
//      onCurrentChanged 全链路随动；每机视频地址记忆 fleetVideoJson，
//      连接时落库、切机时按记忆自动接入；
//   3. 地图显示占比 = 界面 1/2（左右 preferred 各 0.5，右栏上限 1100）。
void TestMapQml::fleetDrawerContractIsPresent()
{
    // ---- FleetPanel 布局列契约（2026-10-15 按用户方案重做：参与布局，
    // 不再是浮层——任何状态都不叠在按钮上）----
    const QString panel = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY2(!panel.isEmpty(), "FleetPanel.qml must be available to the test");
    // 设置页源码（本轮新增的地图占比与快捷键分类锚点用）
    const QString page2 = qmlSource(QStringLiteral(":/qml/components/SettingsPage.qml"));
    QVERIFY2(!page2.isEmpty(), "SettingsPage.qml must be available to the test");
    QVERIFY(panel.contains(QStringLiteral("property bool open")));
    QVERIFY(panel.contains(QStringLiteral("switchRequested(int sysid)")));
    QVERIFY(panel.contains(QStringLiteral("无飞机在线")));
    // 把手/行全部有读屏语义与键盘通道（C2）
    QVERIFY(panel.contains(QStringLiteral("Accessible.role: Accessible.ListItem")));
    QVERIFY(panel.contains(QStringLiteral("activeFocusOnTab")));
    // 列宽动画：收纳 26 竖条 / 展开 280，Behavior 驱动 RowLayout 逐帧回流
    QVERIFY(panel.contains(QStringLiteral("property int shownW: open ? expandedW : railW")));
    QVERIFY(panel.contains(QStringLiteral("Behavior on shownW")));
    QVERIFY(panel.contains(QStringLiteral("implicitWidth: shownW")));
    // 面板内容向右滑出被裁剪（"向右隐藏"），收纳竖条覆盖残缘
    QVERIFY(panel.contains(QStringLiteral("width: expandedW")));
    QVERIFY(panel.contains(QStringLiteral("clip: true")));
    QVERIFY(panel.contains(QStringLiteral("opacity: root.open ? 0 : 1")));

    // ---- main.qml：实例化 + 数据/切换/视频记忆接线 ----
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("FleetPanel {")));
    QVERIFY(source.contains(QStringLiteral("model: droneModel")));
    QVERIFY(source.contains(QStringLiteral("currentSysid: root.activeDroneSysid")));
    // 切换入口：C++ Q_INVOKABLE；切机后按记忆地址按需重连视频
    QVERIFY(source.contains(QStringLiteral("function switchToFleetVehicle(sysid)")));
    QVERIFY(source.contains(QStringLiteral("vehicleRegistry.setCurrentSysid(sysid)")));
    QVERIFY(source.contains(QStringLiteral("videoStream.sourceUrl !== url")));
    // 每机视频地址记忆：连接两条路径（对话框/一键直连）都落库
    QVERIFY(source.contains(QStringLiteral("property string fleetVideoJson: \"\"")));
    QVERIFY(source.contains(QStringLiteral("function fleetVideoUrl(sysid)")));
    QVERIFY(source.count(QStringLiteral("root.saveFleetVideoUrl(root.activeDroneSysid")) == 2);
    // 机队单一事实 = 全机队快照 + diff 守卫（高频刷新不重建模型）
    QVERIFY(source.contains(QStringLiteral("vehicleRegistry.fleetSnapshot()")));
    // 机群变化刷新（2026-10-31 起 block 形：遥测模型 + 他机航线层一并重建）
    QVERIFY(source.contains(QStringLiteral("onVehiclesChanged: {")));
    QVERIFY(source.contains(QStringLiteral("root.refreshOtherRoutes()")));
    QVERIFY(source.contains(QStringLiteral("property string _lastFleetKey: \"\"")));
    // 布局列全屏态隐藏；右列 preferred 同步减去机群列宽（占比取补集）
    QVERIFY(source.contains(QStringLiteral("visible: !root.mapFullscreen && !root.videoFullscreen")));
    QVERIFY(source.contains(
        QStringLiteral("Math.max(340, Math.min(root.width * (1 - appSettings.mapWidthRatio), 1100) - fleetPanel.width)")));

    // ---- 地图显示占比（2026-11-05 起可配，默认 0.5 = 原对半定稿）----
    QVERIFY(source.contains(QStringLiteral("root.width * appSettings.mapWidthRatio")));
    QVERIFY(source.contains(QStringLiteral("property real mapWidthRatio: 0.5")));
    // 设置页三档药丸 + 与 store 同源（real 比较留容差，防浮点往返误差）
    QVERIFY(page2.contains(QStringLiteral("store.mapWidthRatio = modelData.value")));
    QVERIFY(page2.contains(QStringLiteral("Math.abs(store.mapWidthRatio - modelData.value) < 0.001")));
    // 机群抽屉宽度上限：1100 封顶后再减去机群列自身宽度（当前实现
    // 比旧断言的裸表达式更精确——列互不挤压）
    QVERIFY(source.contains(
        QStringLiteral("Math.max(340, Math.min(root.width * (1 - appSettings.mapWidthRatio), 1100) - fleetPanel.width)")));

    // ---- 快捷键一览分类（2026-11-05 设置完善）----
    // 全库 11 组快捷键此前无界面入口；本分类是唯一可发现性来源，
    // 键位文字必须与 main.qml 的 Shortcut 声明同步
    QVERIFY(page2.contains(QStringLiteral("{ key: \"shortcut\", name: \"快捷键\"")));
    QVERIFY(page2.contains(QStringLiteral("// ================= 快捷键 =================")));
    QVERIFY(page2.contains(QStringLiteral("Ctrl+Shift+方向键")));

    // ---- 机群设置分类（2026-11-06 设置完善）----
    // 呼号 / 低电阈值 / 他机轮询间隔 / 面板字段开关的唯一入口，
    // 与 main.qml 的 appSettings 键同源（单一真相）
    QVERIFY(page2.contains(QStringLiteral("{ key: \"fleet\",   name: \"机群\"")));
    QVERIFY(page2.contains(QStringLiteral("// ================= 机群 =================")));
    QVERIFY(page2.contains(QStringLiteral("store.fleetLowBatteryPct = v")));
    QVERIFY(page2.contains(QStringLiteral("store.fleetScanIntervalSec = v")));
    QVERIFY(page2.contains(QStringLiteral("store.fleetShowVoltage = checked")));
    QVERIFY(page2.contains(QStringLiteral("store.fleetShowRadio = checked")));

    // main.qml：呼号读写（JSON 每机映射）+ 指纹拼 alias + 三处显示同源
    QVERIFY(source.contains(QStringLiteral("property string fleetCallsignsJson: \"\"")));
    QVERIFY(source.contains(QStringLiteral("function fleetAlias(sysid)")));
    QVERIFY(source.contains(QStringLiteral("function fleetAliasOr(sysid)")));
    QVERIFY(source.contains(QStringLiteral("function saveFleetAlias(sysid, alias)")));
    // 别名必须进机队指纹（否则 diff 守卫挡住重建、面板显示旧呼号）
    QVERIFY(source.contains(QStringLiteral("+ \"|\" + alias + \";\"")));
    // 顶栏 / 地图他机机标（Accessible 同源）走 fleetAliasOr
    QVERIFY(source.contains(QStringLiteral("root.fleetAliasOr(vehicle.sysid)")));
    QVERIFY(source.contains(QStringLiteral("root.fleetAliasOr(model.sysid)")));
    // 低电阈值与轮询间隔消费点（不再是硬编码 20 / 60000）
    QVERIFY(source.contains(QStringLiteral("appSettings.fleetLowBatteryPct")));
    QVERIFY(source.contains(
        QStringLiteral("interval: Math.max(15, appSettings.fleetScanIntervalSec) * 1000")));

    // FleetPanel：呼号显示 + 每机遥测对象 + 字段开关驱动的指标行
    QVERIFY(panel.contains(QStringLiteral("property var aliasFor:")));
    QVERIFY(panel.contains(QStringLiteral("property var vehicleFor:")));
    QVERIFY(panel.contains(QStringLiteral("property bool showVoltage: true")));
    QVERIFY(panel.contains(QStringLiteral("Math.round(vs.altRel)")));
    QVERIFY(panel.contains(QStringLiteral("vs.homeNavigationValid")));
    QVERIFY(panel.contains(QStringLiteral("vs.radioStatusValid")));
}

// 动效契约（impeccable animate，2026-10-15）：动效只传达状态、全部
// ≤240ms OutCubic、零装饰（PRODUCT.md：不采用与飞行任务无关的视觉效果）。
//   1. 设置页入场 = 淡入 + 上浮 240ms（全应用最大视图切换的 hero 档），
//      退场瞬时（visible=false 语义不被拦截，测试探针依赖）；
//   2. 页签/分类切换 = 内容淡入 150ms（主界面 + 设置页两处）；
//   3. 模态层（9 Dialog + 1 Popup）= 入场淡入+2% 缩放 180ms、退场 130ms；
//   4. 选中/悬停反馈 = 90ms 色变（FleetDrawer 行，与按钮既有惯例同档）；
//   5. 告警徽章边框 = 150ms 色变（GPS/电池，状态引导不延迟感知）；
//   6. 设置页反馈层（impeccable animate 2026-10-20）= 错误提示淡入 120ms
//      （图传/数传两处）、状态点色变 150ms（图传/链路两处）、缓存占用条
//      渐显 150ms + 宽度 240ms，全部 OutCubic（页内不再允许 OutQuad）。
void TestMapQml::motionContractIsPresent()
{
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!mainSrc.isEmpty(), "main.qml must be available to the test");
    // 模态层开合（critique 收敛后）：13 Dialog + 2 Popup 全部走共享
    // PopupEnter/ExitTransition 组件（P1 2026-11-04 新增下载差异预览对话框；
    // 2026-11-12 新增多机任务分配 + 目标点 + 侦察区域三个对话框；此前
    // 10 组内联逐字节复制（约 60 行）已消灭，内联 Transition 应为零）
    QVERIFY(mainSrc.count(QStringLiteral("enter: PopupEnterTransition")) == 15);
    QVERIFY(mainSrc.count(QStringLiteral("exit: PopupExitTransition")) == 15);
    QVERIFY(mainSrc.count(QStringLiteral("enter: Transition")) == 0);
    QVERIFY(mainSrc.count(QStringLiteral("exit: Transition")) == 0);
    // 主界面页签切换淡入
    QVERIFY(mainSrc.contains(QStringLiteral("id: detailPageFade")));
    QVERIFY(mainSrc.contains(QStringLiteral("onCurrentIndexChanged: detailPageFade.restart()")));
    // 告警列表下拉自顶缘展开
    QVERIFY(mainSrc.contains(QStringLiteral("transformOrigin: Item.Top")));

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
    // 告警呼吸脉冲属状态传达，不随减少动效关闭
    QVERIFY(mainSrc.contains(QStringLiteral("duration: 350")));
    // 全页统一 OutCubic，OutQuad 残留即回归
    QVERIFY(!settings.contains(QStringLiteral("Easing.OutQuad")));
    // 退场保持瞬时（visible=false 不被拦截——探针依赖该语义）
    QVERIFY(settings.contains(QStringLiteral("visible = false")) == false);
    // 间距令牌化（impeccable layout 2026-10-20）：设置页行距收编 spaceTight
    QVERIFY(settings.contains(QStringLiteral("spacing: Theme.spaceTight")));

    const QString fleetPanelSrc = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY(fleetPanelSrc.contains(QStringLiteral("Behavior on color { ColorAnimation { duration: 90 } }")));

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
    // 三处既有 + 多机任务分配目标表（2026-11-12）
    QVERIFY(mainSrc.count(QStringLiteral(" ThemeCheckBox {")) == 4);
    QVERIFY(!mainSrc.contains(QStringLiteral("#1F38BDF8")));
    QVERIFY(!mainSrc.contains(QStringLiteral("#FFFFFFFF")));
    QVERIFY(mainSrc.contains(QStringLiteral("Theme.waypointExecTint")));
    QVERIFY(mainSrc.count(QStringLiteral("Theme.markerWhite")) >= 4);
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
    const QString fleet = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY(!fleet.contains(QStringLiteral("pixelSize: 13")));
    QVERIFY(!fleet.contains(QStringLiteral("pixelSize: 12")));
    QVERIFY(!fleet.contains(QStringLiteral("pixelSize: 10")));
    QVERIFY(!fleet.contains(QStringLiteral("spacing: 6")));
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
    // AGENTS.md"同锚点多 chip 必须进 Row"）——旧 fill-text + 右锚结构不得回退
    QVERIFY(mainSrc.contains(QStringLiteral("id: alarmBarRow")));
    QVERIFY(!mainSrc.contains(QStringLiteral(
        "anchors.leftMargin: Theme.spaceMD; anchors.rightMargin: Theme.spaceSM")));
    // 组件侧行距/边距令牌化
    const QString tcard = qmlSource(QStringLiteral(":/qml/components/TelemetryCard.qml"));
    QVERIFY(tcard.contains(QStringLiteral("spacing: Theme.spaceTight")));
    QVERIFY(!fleet.contains(QStringLiteral("leftMargin: 10")));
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

    // 页签与页面接线
    QVERIFY(source.contains(QStringLiteral("DetailTabButton { label: \"动力\"")));
    QVERIFY(source.contains(QStringLiteral("MotorPanel {")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.motors")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.motorsRevision")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.motorsValid")));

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
//   4. 罗盘融合 PFD 行：CompassGauge 实例位于 DronePFD 之前的同一
//      RowLayout（航向与姿态同一视线），窄栏 600 断点隐藏防溢出。
void TestMapQml::linkPanelContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 页签与页面接线
    QVERIFY(source.contains(QStringLiteral("DetailTabButton { label: \"链路\"")));
    QVERIFY(source.contains(QStringLiteral("LinkPanel {")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.radioRssi")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.radioRemoteRssi")));
    QVERIFY(source.contains(QStringLiteral("linkStateText: root.activeDroneLink")));

    // 罗盘融合 PFD 行：实例顺序（罗盘在 PFD 前）+ 窄栏 600 断点
    //（2026-10-22 竖条删除、罗盘放大 128 后行宽 592，600 起安全）
    const int compassPos = source.indexOf(QStringLiteral("CompassGauge {"));
    const int pfdPos = source.indexOf(QStringLiteral("DronePFD {"));
    QVERIFY2(compassPos >= 0 && pfdPos > compassPos,
             "compass must precede DronePFD in the same PFD row");
    QVERIFY(source.contains(QStringLiteral("visible: controlPanel.width >= 600")));

    const QString panel = qmlSource(
        QStringLiteral(":/qml/components/LinkPanel.qml"));
    QVERIFY2(!panel.isEmpty(), "LinkPanel.qml must be available to the test");
    // 无效态与归一算法（不伪装 dBm）
    QVERIFY(panel.contains(QStringLiteral("property bool radioValid")));
    QVERIFY(panel.contains(QStringLiteral("等待数据")));
    QVERIFY(panel.contains(QStringLiteral("raw * 100 / 254")));
    // 五格信号条与双环
    QVERIFY(panel.contains(QStringLiteral("barCount")));
    QVERIFY(panel.contains(QStringLiteral("remoteRssiRaw")));
    // 双表 2026-11-06 改分段环灯（与视频区电池盘同"健康度"语言）：
    // 不再是 3/4 连续弧 + 指针；两处实例、各自 valid 门控与读屏语义
    QVERIFY(panel.count(QStringLiteral("SegmentedRing {")) == 2);
    QVERIFY(panel.count(QStringLiteral("RingGauge {")) == 0);
    // 无源项零呈现（参考件的编造数据面不得回流——锚定字符串字面量，
    // 头注释的合规说明不算回流）
    QVERIFY2(!panel.contains(QStringLiteral("\"dBm\"")),
             "dBm is fabricated for RADIO_STATUS");
    QVERIFY2(!panel.contains(QStringLiteral("Mbps")), "throughput has no data source");
    QVERIFY2(!panel.contains(QStringLiteral("频段")), "band has no data source");
    // 读屏语义
    QVERIFY(panel.contains(QStringLiteral("Accessible.name")));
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

    // main.qml：详情动力卡节首唯一实例 + VehicleState 直绑
    const QString mainSrc = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(mainSrc.count(QStringLiteral("DroneBattery {")) == 1,
             "exactly one DroneBattery instance in the detail PWR card");
    QVERIFY(mainSrc.contains(
        QStringLiteral("percent: root.vehicle ? root.vehicle.batteryRemaining : -1")));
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
    QVERIFY(source.contains(QStringLiteral("id: vibrationChart")));
    QVERIFY(source.contains(QStringLiteral("windowLabel: \"机体振动 X/Y/Z\"")));
    QVERIFY(source.contains(QStringLiteral("property var chartVibFields")));
    QVERIFY(source.contains(
        QStringLiteral("visible: root.chartIndex === 3")));
    QVERIFY(source.contains(QStringLiteral("{ idx: 3, label: \"振动\" }")));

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

    // ---- 配置弹窗分组 + 持久化：单一真相四处同源 ----
    QVERIFY(source.contains(QStringLiteral("{ key: \"vib\",  title: \"机体振动\" }")));
    QVERIFY(source.contains(QStringLiteral("vib: root._cleanFieldDefs(root.chartVibFields)")));
    QVERIFY(source.contains(
        QStringLiteral("if (cfg.vib  && cfg.vib.length)  root.chartVibFields  = cfg.vib")));

    // ---- 详情行：valid 门控 "—" + 削波累计直读（不做差分估算）----
    QVERIFY(source.contains(QStringLiteral("label: \"机体振动水平\"")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.vibrationValid")));
    QVERIFY(source.contains(QStringLiteral("v.vibrationClip0 + v.vibrationClip1 + v.vibrationClip2")));
}

void TestMapQml::fleetMapMarkersContractIsPresent()
{
    // ---- main.qml：多机标记层 + 切机链路 + 识别色接线 + 单层纯色航线 ----
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 其他机标记层：机队单一事实驱动 + 每机位置取自 VehicleRegistry
    //（锚 _v 定义行而非 "model: droneModel"——后者全文多处命中，防假绿）
    QVERIFY(source.contains(QStringLiteral("id: otherVehicleMarker")));
    QVERIFY(source.contains(
        QStringLiteral("readonly property var _v: {")));
    QVERIFY(source.contains(
        QStringLiteral("vehicleRegistry.qmlVehicle(model.sysid)")));
    // 当前机由 vehicleMarker 承担，本层只画非当前机（显隐互换，体系统一）
    QVERIFY(source.contains(
        QStringLiteral("model.sysid === root.activeDroneSysid")));
    // 真实状态优先：心跳有效但位置无效不画标记，不伪装位置。
    // _posOk 经 Boolean 归一（对象回收竞态窗口不产 undefined 告警）
    QVERIFY(source.contains(
        QStringLiteral("readonly property bool _posOk: Boolean(_v && _v.positionValid)")));
    QVERIFY(source.contains(
        QStringLiteral("!_isCurrent && model.online && _posOk")));
    // 单击直接切换：与机群面板同一 switchToFleetVehicle 链路
    //（切监控对象 + 按需重连该机记忆视频）
    QVERIFY(source.contains(
        QStringLiteral("root.switchToFleetVehicle(model.sysid)")));

    // 当前机识别色：sysid 固定映射（不再全员 accent）
    QVERIFY(source.contains(
        QStringLiteral("Theme.droneColor(activeDroneSysid)")));

    // 规划航线单层纯色（2026-11-11 用户决策：双层描边退役，颜色即身份）
    // ——蓝线 mapRoute 3px；mapRouteEdge 暗圈仅存于测距线（分析叠加）
    QVERIFY(source.contains(QStringLiteral("ctx.strokeStyle = Theme.mapRoute")));
    QVERIFY(source.contains(QStringLiteral("ctx.lineWidth = 3")));

    // ---- Theme.qml：识别色板 + 映射单一真相 + 描边令牌 ----
    const QString theme = qmlSource(QStringLiteral(":/qml/components/Theme.qml"));
    QVERIFY2(!theme.isEmpty(), "Theme.qml must be available to the test");
    QVERIFY(theme.contains(QStringLiteral("readonly property var droneColors")));
    QVERIFY(theme.contains(QStringLiteral("function droneColor(sysid)")));
    QVERIFY(theme.contains(QStringLiteral("readonly property color mapRouteEdge")));

    // ---- FleetPanel.qml：机群列表色块同源消费（三处一致承诺）----
    const QString fleet = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY2(!fleet.isEmpty(), "FleetPanel.qml must be available to the test");
    QVERIFY(fleet.contains(QStringLiteral("Theme.droneColor(model.sysid)")));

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
    QVERIFY(source.contains(
        QStringLiteral("if (waypoints.length === 0) return")));
    QVERIFY(source.contains(
        QStringLiteral("root.saveMissionAs(\"_draft_backup\")")));
    // currentDroneKey 判定+取值单绑定原子完成——经中间属性拼接会在
    // vehicle 失效瞬间拼出 "0" 并产生 missions/0/ 脏目录（实测）
    QVERIFY(source.contains(QStringLiteral(
        "(vehicle && vehicle.heartbeatValid && linkManager.linkState === 2)")));
    QVERIFY(source.contains(QStringLiteral(
        "? String(vehicle.sysid) : \"unassigned\"")));
}

// 航线双线与多机同屏契约（2026-10-31；2026-11-11 单层纯色化）：飞控任务线
//（绿实线 = 上次上传/下载时刻的飞控实况快照）+ 本地草稿线（蓝实线）——
// 两线分叉即"未上传的修改"直接可见；他机草稿航线（在线机过滤 + 识别色
// 实线）与他机飞行轨迹（识别色实线，2026-11-05）同屏，全线单层纯色、
// 颜色即身份。锚定快照沿（上传/下载/清除/切机）与刷新触发
//（vehiclesChanged/启动/1Hz 他机轨迹 Timer），防重构时静默丢失语义。
void TestMapQml::missionRoutesContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 状态与函数 ----
    QVERIFY(source.contains(QStringLiteral("property var _fcRoute: []")));
    QVERIFY(source.contains(QStringLiteral("property int fcRouteRev: 0")));
    QVERIFY(source.contains(QStringLiteral("property var _otherRoutes: []")));
    QVERIFY(source.contains(QStringLiteral("function snapshotFcRoute(list)")));
    QVERIFY(source.contains(QStringLiteral("function refreshOtherRoutes()")));

    // ---- 快照沿：上传/下载成功 ----
    // 2026-11-12 多机任务分配后，上传成功快照必须按 uploadTargetSysid
    // 门控：只有目标 = 当前机才快照（给 A 机下发不得点亮 B 机飞控线）
    QVERIFY(source.contains(
        QStringLiteral("if (missionControl.uploadState === 2")));
    QVERIFY(source.contains(
        QStringLiteral("&& missionControl.uploadTargetSysid")));
    QVERIFY(source.contains(
        QStringLiteral("root.snapshotFcRoute(root.missionToVariantList())")));
    QVERIFY(source.contains(QStringLiteral("root.snapshotFcRoute(waypoints)")));

    // ---- 清除飞控任务：挂起标记区分（commandState 与设置当前航点共用，
    // 不能见成功就清飞控线）----
    QVERIFY(source.contains(
        QStringLiteral("property bool _clearMissionPending: false")));
    QVERIFY(source.contains(QStringLiteral("root._clearMissionPending = true")));
    QVERIFY(source.contains(
        QStringLiteral("root._clearMissionPending = false")));
    QVERIFY(source.contains(
        QStringLiteral("&& missionControl.commandState === 2")));

    // ---- 切机沿：新机已有任务快照则转绿线、没有才留空 + 他机航线重建 ----
    // 2026-11-13 修复"三机航线全上传、切机只剩两条"：原实现切机无条件清空
    // 飞控线，而扫描又把当前机当离线清掉缓存 → 切到的机一条线都没有。
    QVERIFY(source.contains(
        QStringLiteral("var cachedFc = root.fcRouteFor(root.activeDroneSysid)")));
    QVERIFY(source.contains(QStringLiteral("root._fcRoute = fcPts")));
    QVERIFY(source.count(QStringLiteral("root._fcRoute = []")) >= 1);
    QVERIFY(source.count(QStringLiteral("root.refreshOtherRoutes()")) >= 3);
    // 机队上/下线变化也要重建他机草稿线（2026-11-13）：原实现只在切机
    // 刷新——启动初期心跳未到的机被跳过后再上线也不补画，地图少一条线
    QVERIFY(source.contains(
        QStringLiteral("if (typeof missionFile !== \"undefined\")")));
    // 切机立即重建机群扫描队列（扫描门控原本只认 otherTrailActive 变化 +
    // 60s 周期，切机后他机任务快照要等一整个周期）
    QVERIFY(source.count(QStringLiteral("root.scanFleetMissions()")) >= 3);

    // ---- 他机航线过滤：仅在线机、跳过当前机、有草稿才画 ----
    QVERIFY(source.contains(
        QStringLiteral("if (!m.online || sysid === 0 || sysid === root.activeDroneSysid)")));
    QVERIFY(source.contains(
        QStringLiteral("missionFile.hasDraft(key)")));

    // ---- lineCanvas：新触发源 + 绘制 ----
    // handler 拼写守护：on_FcRouteRevChanged 形式加载即失败（qmlscene 实证）
    QVERIFY(source.contains(QStringLiteral("onFcRouteRevChanged:")));
    QVERIFY(source.contains(QStringLiteral("onOtherRoutesRevChanged:")));
    QVERIFY(!source.contains(QStringLiteral("on_FcRouteRevChanged")));
    QVERIFY(!source.contains(QStringLiteral("on_OtherRoutesRevChanged")));
    // 他机航线识别色同源；虚线已退役（2026-11-11 单层纯色决策——每机
    // 最多一条线，靠颜色区分，反断言防虚线回潮）
    QVERIFY(source.contains(
        QStringLiteral("Theme.droneColor(route.sysid)")));
    QVERIFY(!source.contains(QStringLiteral("ctx.setLineDash([6, 4])")));
    // 飞控线绿色 = Theme.success（与草稿 mapRoute 蓝区分）
    QVERIFY(source.contains(QStringLiteral("ctx.strokeStyle = Theme.success")));
    // 绘制顺序：他机航线 → 飞控线 → 草稿线（草稿在最上，重合时遮住飞控线）
    const int otherPos = source.indexOf(QStringLiteral("if (root._otherRoutes.length > 0)"));
    const int fcPos = source.indexOf(QStringLiteral("if (root._fcRoute.length > 1)"));
    const int draftPos = source.indexOf(
        QStringLiteral("if (missionModel.count < 2) return"));
    QVERIFY2(otherPos > 0 && fcPos > otherPos && draftPos > fcPos,
             "route draw order must be: other routes -> fc line -> draft line");

    // ---- 图例（航线页签）：色样与绘制同源；他机样 = 识别色实线条
    //（2026-11-11 虚线退役，三段虚线样已换两条识别色条）----
    QVERIFY(source.contains(QStringLiteral("Rectangle { width: 14; height: 3; radius: 1; color: Theme.mapRoute }")));
    QVERIFY(source.contains(QStringLiteral("Rectangle { width: 14; height: 3; radius: 1; color: Theme.success }")));
    QVERIFY(source.contains(QStringLiteral("Rectangle { width: 14; height: 3; radius: 1; color: Theme.droneColor(1) }")));
    QVERIFY(source.contains(QStringLiteral("text: \"他机（识别色）\"")));

    // ---- 他机飞行轨迹同屏（2026-11-05 机群多机同屏）----
    // 每台在线机各画自己的历史轨迹（识别色实线），比当前机细一档；
    // 无他机时零重绘开销（otherTrailActive 门控 1Hz Timer）。
    QVERIFY(source.contains(QStringLiteral("readonly property bool otherTrailActive:")));
    QVERIFY(source.contains(QStringLiteral("id: otherTrailTimer")));
    QVERIFY(source.contains(QStringLiteral("running: root.otherTrailActive")));
    QVERIFY(source.contains(QStringLiteral("onTriggered: lineCanvas._trigger++")));
    // 遍历机队 + 跳过当前机/离线机 + 每机状态对象取轨迹
    QVERIFY(source.contains(QStringLiteral("var ov = vehicleRegistry.qmlVehicle(osys)")));
    QVERIFY(source.contains(QStringLiteral("if (!om.online || osys === 0 || osys === root.activeDroneSysid)")));
    QVERIFY(source.contains(QStringLiteral("var otrail = ov.flightTrail")));
    // 他机轨迹线宽弱于当前机（2px vs 3px 单层，2026-11-11 纯色化），
    // 识别色与机标同源
    QVERIFY(source.contains(QStringLiteral("ctx.lineWidth = 2")));
    QVERIFY(source.contains(QStringLiteral("ctx.strokeStyle = Theme.droneColor(osys)")));

    // ---- 他机飞控任务轮询（2026-11-06 机群）----
    // 与草稿文件是两回事：从各机飞控读回的真实任务，走
    // MissionControl::downloadMissionFor → fleetMissionReceived 分流。
    QVERIFY(source.contains(QStringLiteral("property var _otherFcRoutes: []")));
    QVERIFY(source.contains(QStringLiteral("property var _fleetScanQueue: []")));
    QVERIFY(source.contains(QStringLiteral("function scanFleetMissions()")));
    QVERIFY(source.contains(QStringLiteral("function pumpFleetScan()")));
    QVERIFY(source.contains(QStringLiteral("function upsertFcRoute(sysid, waypoints)")));
    QVERIFY(source.contains(QStringLiteral("function fcRouteFor(sysid)")));
    // 串行推进：忙就等 stateChanged；被拒则跳下一台（不卡死队列）
    QVERIFY(source.contains(QStringLiteral("missionControl.downloadMissionFor(sid)")));
    // busy 落回 false 时两条队列都推进（2026-11-12 任务分配共用 MissionControl）
    QVERIFY(source.contains(QStringLiteral("if (!missionControl.busy) {")));
    QVERIFY(source.contains(QStringLiteral("root.pumpFleetScan()")));
    QVERIFY(source.contains(QStringLiteral("root.pumpTaskAssignQueue()")));
    QVERIFY(source.contains(QStringLiteral("onFleetMissionReceived: root.upsertFcRoute(sysid, waypoints)")));
    QVERIFY(source.contains(QStringLiteral("Qt.callLater(root.pumpFleetScan)")));
    // 60 秒轮询 + 首次出现他机立即扫一轮；无他机零开销
    QVERIFY(source.contains(QStringLiteral("id: fleetScanTimer")));
    QVERIFY(source.contains(QStringLiteral("running: root.otherTrailActive")));
    // 真实任务优先：已读回飞控任务的机不再画草稿线（每机最多一条线，
    // 颜色即身份，2026-11-11 单层纯色决策）
    QVERIFY(source.contains(QStringLiteral("if (root.fcRouteFor(route.sysid) !== null) continue")));
    // 他机飞控任务用识别色实线
    QVERIFY(source.contains(QStringLiteral("if (root._otherFcRoutes.length > 0) {")));
    // 任务缓存是全局底账（含当前机）：扫描清理判据只认"离线"，alive 必须
    // 在跳过当前机之前登记（2026-11-13 切机丢线修复的根因锚）
    const int alivePos = source.indexOf(QStringLiteral("alive[sid] = true"));
    const int skipPos = source.indexOf(
        QStringLiteral("if (sid === root.activeDroneSysid) continue"));
    QVERIFY2(alivePos > 0 && skipPos > alivePos,
             "alive must include current vehicle before skipping scan queue");
    // 缓存里的当前机条目由 _fcRoute 绿线承担，绘制层跳过避免同机双线
    QVERIFY(source.contains(
        QStringLiteral("if (froute.sysid === root.activeDroneSysid) continue")));

    // ---- 一键闭环收尾（2026-11-13 用户需求，Home 锚点）----
    // 末项非 RTL/LAND 时飞控按 MIS_DONE_BEHAVE（默认悬停）结束，不会回
    // Home——航线页给显式一键追加入口，起飞前检查同步提示（建议项）。
    QVERIFY(source.contains(QStringLiteral("function missionHasLandingTail()")));
    QVERIFY(source.contains(QStringLiteral("function appendHomeReturn()")));
    QVERIFY(source.contains(QStringLiteral("cmd: 20,")));
    QVERIFY(source.contains(QStringLiteral("root.appendHomeReturn()")));
    QVERIFY(source.contains(QStringLiteral(
        "text: \"闭环收尾 — 追加返航（回 Home 降落）\"")));
    QVERIFY(source.contains(QStringLiteral("{ name: \"任务收尾\"")));
}

// 链路页"多链路总览"契约（2026-11-11 路线 B 实况）：与设置页链路卡同源
// 快照（linksSnapshot 指纹 diff），只读监视形态 + 本卡灵魂"当前机绑定
// 链路"标识（指令上行按"目标机所在链路"路由的第一现场）。C++ 查询接口
// linkIdForSysid 的语义（绑定/换绑/销毁回落）由 tst_vehicleregistry 覆盖。
void TestMapQml::linkOverviewContractIsPresent()
{
    // ---- LinkPanel.qml：总览卡（数据属性 + 行结构）----
    const QString panel = qmlSource(QStringLiteral(":/qml/components/LinkPanel.qml"));
    QVERIFY2(!panel.isEmpty(), "LinkPanel.qml must be available to the test");
    QVERIFY(panel.contains(QStringLiteral("property var linksData: []")));
    QVERIFY(panel.contains(QStringLiteral("property string boundLinkId: \"\"")));
    QVERIFY(panel.contains(QStringLiteral("function linkStateColor(s)")));
    QVERIFY(panel.contains(QStringLiteral("function linkStateLabel(s)")));
    QVERIFY(panel.contains(QStringLiteral("text: \"链路总览\"")));
    // 当前机绑定标识（可见性锚在 id 等值比较上——绑定即亮，摘除即隐）
    QVERIFY(panel.contains(
        QStringLiteral("visible: boundLinkId === String(modelData.id)")));
    QVERIFY(panel.contains(QStringLiteral("text: \"当前机\"")));
    // 收/丢包计数（通道层事实，不依赖 RADIO_STATUS）
    QVERIFY(panel.contains(QStringLiteral("packetsDropped")));
    // 空态明示（真实状态优先：无链路不装正常）
    QVERIFY(panel.contains(QStringLiteral("无链路")));
    // 主链路徽标（primary 兜底链路，样式与设置页同语言）
    QVERIFY(panel.contains(QStringLiteral("visible: modelData.primary")));
    QVERIFY(panel.contains(
        QStringLiteral("Accessible.role: Accessible.List")));

    // ---- main.qml：快照接线（置脏 + 节流 + 页签门控）----
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("property var _linkRows: []")));
    QVERIFY(source.contains(QStringLiteral("property string _boundLinkId: \"\"")));
    QVERIFY(source.contains(QStringLiteral("function refreshLinkOverview()")));
    QVERIFY(source.contains(
        QStringLiteral("vehicleRegistry.linkIdForSysid(root.activeDroneSysid)")));
    QVERIFY(source.contains(QStringLiteral("id: linkOverviewTimer")));
    // 门控：只在详情页"链路"页签可见时轮询（不可见零开销）
    QVERIFY(source.contains(
        QStringLiteral("running: detailTabs.currentIndex === 2")));
    QVERIFY(source.contains(QStringLiteral("linksData: root._linkRows")));
    QVERIFY(source.contains(QStringLiteral("boundLinkId: root._boundLinkId")));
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
    const QString coords = qmlSource(QStringLiteral(":/qml/components/Coords.js"));
    QVERIFY2(!coords.isEmpty(), "Coords.js must be available to the test");
    QVERIFY(coords.contains(QStringLiteral("function wgsToGcj(lat, lon)")));
    QVERIFY(coords.contains(QStringLiteral("function gcjToWgs(lat, lon)")));
    QVERIFY(coords.contains(QStringLiteral("function outOfChina(lat, lon)")));
    QVERIFY(coords.contains(QStringLiteral("6378245.0")));
    QVERIFY(coords.contains(QStringLiteral("0.00669342162296594323")));

    // ---- main.qml：导入 + 投影边界 + 反解取点 ----
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");
    QVERIFY(source.contains(QStringLiteral("import \"components/Coords.js\" as Coords")));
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
        "import \"components/Coords.js\" as Coords\n"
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

    // ---- 起飞前检查卡（只读聚合，不改变门禁）----
    QVERIFY(source.contains(QStringLiteral("function preflightChecks()")));
    QVERIFY(source.contains(QStringLiteral("function preflightAllRequiredOk()")));
    QVERIFY(source.contains(QStringLiteral("text: \"起飞前检查\"")));
    QVERIFY(source.contains(QStringLiteral("model: root.preflightChecks()")));
    QVERIFY(source.contains(QStringLiteral("gpsFixType >= 3")));
    QVERIFY(source.contains(QStringLiteral("(v.ekfStatusFlags & 0x7F) === 0x7F")));

    // ---- Esc 逐层退出（弹层打开时让给弹层）----
    QVERIFY(source.contains(QStringLiteral("function escapeWindowLayers()")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Escape\"")));
    QVERIFY(source.contains(QStringLiteral("enabled: !root.anyPopupOpen()")));
    QVERIFY(source.contains(QStringLiteral("settingsPage.visible = false; return")));

    // ---- 上传后切 AUTO 引导 / 传输失败重试 ----
    QVERIFY(source.contains(QStringLiteral("property string lastMissionTransfer: \"\"")));
    QVERIFY(source.contains(QStringLiteral("property bool uploadAutoPrompt: false")));
    QVERIFY(source.contains(QStringLiteral("root.uploadAutoPrompt = true")));
    QVERIFY(source.contains(QStringLiteral("text: \"切到 AUTO\"")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"mode\", \"AUTO\")")));
    QVERIFY(source.contains(QStringLiteral("? \"重试上传\" : \"重试下载\"")));
    QVERIFY(source.contains(QStringLiteral("root.lastMissionTransfer = \"upload\"")));
    QVERIFY(source.contains(QStringLiteral("root.lastMissionTransfer = \"download\"")));

    // ---- 全屏安全条应急快钮（仍走 controlActionEnabled/requestControl）----
    QVERIFY(source.contains(QStringLiteral("// 应急快钮（P0 2026-11-04）")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionEnabled(\"rtl\")")));
    QVERIFY(source.contains(QStringLiteral("root.controlActionEnabled(\"land\")")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"rtl\")")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"land\")")));
}

// P1 操作增强契约（2026-11-04）：八项操作级改进的回归守护。
void TestMapQml::p1OperationsContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 撤销/重做（快照栈上限 20 + 三个组合键 + 按钮）----
    QVERIFY(source.contains(QStringLiteral("property var missionUndoStack: []")));
    QVERIFY(source.contains(QStringLiteral("property var missionRedoStack: []")));
    QVERIFY(source.contains(QStringLiteral("function pushMissionUndo()")));
    QVERIFY(source.contains(QStringLiteral("function undoMission()")));
    QVERIFY(source.contains(QStringLiteral("function redoMission()")));
    QVERIFY(source.contains(QStringLiteral("if (stack.length > 20) stack.shift()")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Ctrl+Z\"")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Ctrl+Shift+Z\"")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Ctrl+Y\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"撤销\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"重做\"")));
    // 拖拽只在首次越阈记一次快照
    QVERIFY(source.contains(QStringLiteral("root.pushMissionUndo()")));
    // 切机清空历史（否则 Ctrl+Z 会把旧机航线写进新机）
    QVERIFY(source.contains(QStringLiteral("root.missionUndoStack = []")));

    // ---- 中点插入（选中点与下一点之间，插入后选中新点）----
    QVERIFY(source.contains(QStringLiteral("function insertWaypointAtMidpoint()")));
    QVERIFY(source.contains(QStringLiteral("missionModel.insert(selectedWaypoint")));
    QVERIFY(source.contains(QStringLiteral("text: \"中点插入\"")));

    // ---- 选中航点居中（WGS84 → GCJ-02 瓦片空间，关闭跟随）----
    QVERIFY(source.contains(QStringLiteral("function centerOnSelectedWaypoint()")));
    QVERIFY(source.contains(QStringLiteral("Coords.wgsToGcj(Number(w.lat), Number(w.lon))")));
    QVERIFY(source.contains(QStringLiteral("root.followVehicle = false")));

    // ---- 下载差异预览（三数对比 + 取消/覆盖两条路径）----
    QVERIFY(source.contains(QStringLiteral("function missionDiffCount(a, b)")));
    QVERIFY(source.contains(QStringLiteral("id: downloadDiffDialog")));
    QVERIFY(source.contains(QStringLiteral("\" 点 / 本地 \"")));
    QVERIFY(source.contains(QStringLiteral("\" 点不同\"")));
    QVERIFY(source.contains(QStringLiteral("root.saveMissionAs(\"_draft_backup\")")));
    QVERIFY(source.contains(QStringLiteral("text: \"覆盖本地\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"取消（只更新飞控线）\"")));

    // ---- 机群复制航线（FleetPanel 信号 + 行内按钮 + 只写草稿）----
    const QString fleet = qmlSource(QStringLiteral(":/qml/components/FleetPanel.qml"));
    QVERIFY2(!fleet.isEmpty(), "FleetPanel.qml must be available to the test");
    QVERIFY(fleet.contains(QStringLiteral("signal copyRouteRequested(int sysid)")));
    QVERIFY(fleet.contains(QStringLiteral("onClicked: root.copyRouteRequested(model.sysid)")));
    QVERIFY(source.contains(QStringLiteral("function copyRouteToFleetVehicle(sysid)")));
    QVERIFY(source.contains(QStringLiteral("saveMissionAs(\"_draft\", String(sysid))")));
    QVERIFY(source.contains(QStringLiteral("onCopyRouteRequested: root.copyRouteToFleetVehicle(sysid)")));

    // ---- QGC .plan 互操作（文件层两个入口 + 对话框两个按钮）----
    QVERIFY(source.contains(QStringLiteral("function doSavePlan()")));
    QVERIFY(source.contains(QStringLiteral("function doLoadPlan(name)")));
    QVERIFY(source.contains(QStringLiteral("missionFile.savePlan(")));
    QVERIFY(source.contains(QStringLiteral("missionFile.loadPlan(")));
    QVERIFY(source.contains(QStringLiteral("text: \"存为 .plan\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"载入 .plan\"")));

    // ---- 快捷键 F / S / Ctrl+S（门禁与删除键一致，不抢文本框按键）----
    QVERIFY(source.contains(QStringLiteral("sequence: \"F\"")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"S\"")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"Ctrl+S\"")));
    QVERIFY(source.contains(QStringLiteral("property bool _windowShortcutEnabled")));
    QVERIFY(source.contains(QStringLiteral("!settingsPage.visible && !root.anyPopupOpen()")));

    // ---- 控制页模式快钮（AUTO / LOITER / RTL，同一门禁与确认链路）----
    QVERIFY(source.contains(QStringLiteral("model: [\"AUTO\", \"LOITER\", \"RTL\"]")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"mode\", modelData)")));
    QVERIFY(source.contains(QStringLiteral("enabled: root.controlActionEnabled(\"mode\")")));
    QVERIFY(source.contains(QStringLiteral("text: \"常用模式\"")));
}

// QGC 式地图模式契约（2026-11-05；2026-11-11 加 Bing/Google；
// 2026-11-12 移除天地图/OSM）：四批地图能力增强的回归守护。
//   1) 多底图源：mapSource 字符串单一真相（gaode_×2/google_×2/bing_×2）+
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
    QVERIFY(source.contains(QStringLiteral("function cycleMapSource()")));
    QVERIFY(source.contains(QStringLiteral("function switchMapSource(src)")));
    // 切源唯一入口：S 键循环与设置页请求都经 switchMapSource —— 中心点
    // 在瓦片基准间换算（GCJ-02 ↔ WGS84），切图不跳视野
    QVERIFY(source.contains(QStringLiteral("switchMapSource(next)")));
    QVERIFY(source.contains(QStringLiteral("Coords.gcjToWgs(mapCenterLat, mapCenterLon)")));
    QVERIFY(source.contains(QStringLiteral("function tileSourceUrl(txNum, tyNum, zoom)")));
    QVERIFY(source.contains(QStringLiteral("root.tileSourceUrl(realTx, ty, mapZoom)")));
    // 天地图/OSM 已删除（2026-11-12）：URL 工厂、设置页选项、tk 键不得复活
    QVERIFY(!source.contains(QStringLiteral("tile.openstreetmap.org")));
    QVERIFY(!source.contains(QStringLiteral("tianditu.gov.cn")));
    QVERIFY(!source.contains(QStringLiteral("tiandituToken")));
    QVERIFY(!source.contains(QStringLiteral("mapSourceNeedsToken")));
    QVERIFY(!page.contains(QStringLiteral("tianditu_road")));
    QVERIFY(!page.contains(QStringLiteral("\"osm\"")));
    // Bing/Google（2026-11-11）：WGS84 基准（不进 tileIsGcj）；
    // Bing quadkey 寻址（MSDN 算法）+ Google 标准 XYZ
    QVERIFY(source.contains(QStringLiteral("\"google_road\"")));
    QVERIFY(source.contains(QStringLiteral("\"google_sat\"")));
    QVERIFY(source.contains(QStringLiteral("\"bing_road\"")));
    QVERIFY(source.contains(QStringLiteral("\"bing_sat\"")));
    // 旧设置里的已删除源必须归一到 gaode_road（迁移防线）
    QVERIFY(source.contains(QStringLiteral("function normalizeMapSource(src)")));
    QVERIFY(source.contains(QStringLiteral("function tileQuadKey(tx, ty, zoom)")));
    QVERIFY(source.contains(QStringLiteral("virtualearth.net")));
    QVERIFY(source.contains(QStringLiteral("mt\" + gsub + \".google.com/vt/lyrs=\"")));
    QVERIFY(source.contains(QStringLiteral("\"google_road\"   ? \"Google\"")));
    QVERIFY(source.contains(QStringLiteral("\"bing_sat\"      ? \"Bing卫星\"")));
    // 基准分支唯一入口：投影边界必须经 wgsToTile/tileToWgs
    QVERIFY(source.contains(QStringLiteral("function wgsToTile(lat, lon)")));
    QVERIFY(source.contains(QStringLiteral("function tileToWgs(lat, lon)")));
    // 旧键迁移：mapSatellite 保留作一次性读源，不丢用户偏好
    QVERIFY(source.contains(QStringLiteral("property string mapSource: \"\"")));
    QVERIFY(source.contains(QStringLiteral("appSettings.mapSatellite ? \"gaode_sat\" : \"gaode_road\"")));
    // 设置页六源按钮（2026-11-12 移除天地图/OSM）+ 跨文件信号
    QVERIFY(page.contains(QStringLiteral("property string mapSource: \"gaode_road\"")));
    QVERIFY(page.contains(QStringLiteral("value: \"gaode_road\" }")));
    QVERIFY(page.contains(QStringLiteral("value: \"google_sat\" }")));
    QVERIFY(page.contains(QStringLiteral("value: \"bing_sat\" }")));
    QVERIFY(!page.contains(QStringLiteral("value: \"osm\" }")));

    // ---- 地图旋转 ----
    QVERIFY(source.contains(QStringLiteral("property real mapRotation: 0")));
    QVERIFY(source.contains(QStringLiteral("property bool mapLockHeading: false")));
    QVERIFY(source.contains(QStringLiteral("function normAngle(deg)")));
    QVERIFY(source.contains(QStringLiteral("id: mapRotator")));
    QVERIFY(source.contains(QStringLiteral("rotation: root.mapRotation")));
    // 跟随机头：航向驱动 + 机标航向叠加地图旋转（屏幕上仍指真实航向）
    QVERIFY(source.contains(QStringLiteral("root.mapRotation = root.normAngle(-root.vehicle.heading)")));
    QVERIFY(source.contains(QStringLiteral("(root.vehicle ? root.vehicle.heading : 0) + root.mapRotation")));
    // 手动拧图退出锁定（互斥语义同"拖图退出跟随"）
    QVERIFY(source.contains(QStringLiteral("if (root.mapLockHeading) root.mapLockHeading = false")));
    // 屏幕↔地图换算：正变换（mapPoint 内嵌旋转）与逆变换（containerToMapPoint）
    QVERIFY(source.contains(QStringLiteral("mapContainer.width / 2 + dx * c - dy * s")));
    QVERIFY(source.contains(QStringLiteral("function containerToMapPoint(cx, cy)")));
    // 锚定缩放共用入口（滚轮/双击/捏合）
    QVERIFY(source.contains(QStringLiteral("function zoomAtScreenPoint(newZoom, sx, sy)")));
    // 指北复位按钮（旋转角出现，一键回正）
    QVERIFY(source.contains(QStringLiteral("visible: Math.abs(root.mapRotation) > 0.5")));
    QVERIFY(source.contains(QStringLiteral("glyph: \"N\"")));

    // ---- 手势（PinchArea 包 MouseArea）----
    QVERIFY(source.contains(QStringLiteral("PinchArea {")));
    QVERIFY(source.contains(QStringLiteral("id: mapPinch")));
    QVERIFY(source.contains(QStringLiteral("onPinchUpdated:")));
    QVERIFY(source.contains(QStringLiteral("Math.log2(pinch.scale / pinch.previousScale)")));
    QVERIFY(source.contains(QStringLiteral("onDoubleClicked:")));
    QVERIFY(source.contains(QStringLiteral("id: mapClickTimer")));
    QVERIFY(source.contains(QStringLiteral("property point pendingClick: Qt.point(0, 0)")));

    // ---- 测距工具 ----
    QVERIFY(source.contains(QStringLiteral("property bool measureMode: false")));
    QVERIFY(source.contains(QStringLiteral("property var measurePoints: []")));
    QVERIFY(source.contains(QStringLiteral("function addMeasurePointAt(lat, lon)")));
    QVERIFY(source.contains(QStringLiteral("function clearMeasure()")));
    QVERIFY(source.contains(QStringLiteral("function bearingDeg(lat1, lon1, lat2, lon2)")));
    QVERIFY(source.contains(QStringLiteral("root.addMeasurePointAt(mw[0], mw[1])")));
    QVERIFY(source.contains(QStringLiteral("onMeasureRevChanged:     lineCanvas._trigger++")));
    QVERIFY(source.contains(QStringLiteral("? \"测距：单击地图加点，Esc 结束\"")));
    // Esc 分层：测距在航线编辑模式之前退出
    QVERIFY(source.contains(QStringLiteral("if (root.measureMode) {\n"
                                           "            root.measureMode = false\n"
                                           "            root.clearMeasure()\n"
                                           "            return\n"
                                           "        }")));
    QVERIFY(source.contains(QStringLiteral("sequence: \"M\"")));
    QVERIFY(source.contains(QStringLiteral("glyph: \"↔\"")));

    // ---- 比例尺 ----
    QVERIFY(source.contains(QStringLiteral("readonly property real mapMetersPerPixel:")));
    QVERIFY(source.contains(QStringLiteral("function scaleBarMeters(mpp)")));
    QVERIFY(source.contains(QStringLiteral("id: scaleBarChip")));
    QVERIFY(source.contains(QStringLiteral("anchors.bottom: coordChip.top")));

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

    // ---- 录像存储 ----
    QVERIFY(mainSrc.contains(QStringLiteral("property int videoRecordBudgetMb: 2048")));
    QVERIFY(settings.contains(QStringLiteral("store.videoRecordBudgetMb")));
    QVERIFY(settings.contains(QStringLiteral("recorder.budgetMb = v")));
    QVERIFY(settings.contains(QStringLiteral("recorder.pruneRecordings(")));
    QVERIFY(settings.contains(QStringLiteral("Qt.openUrlExternally(")));
    QVERIFY(settings.contains(QStringLiteral("encodeURI(\"file:///\"")));
    QVERIFY(settings.contains(QStringLiteral("recordingsRootText")));
    // 容量不再硬编码 2 GB（预算由设置页给出）
    QVERIFY(!settings.contains(QStringLiteral("录像总量超过 2 GB")));

    // ---- 呼号离线可编辑 ----
    QVERIFY(mainSrc.contains(QStringLiteral("fleetRevision: root._lastFleetKey")));
    QVERIFY(settings.contains(QStringLiteral("property string fleetRevision: \"\"")));
    QVERIFY(settings.contains(
        QStringLiteral("readonly property var fleetAliasRows: aliasRows()")));
    QVERIFY(settings.contains(QStringLiteral("JSON.parse(store.fleetCallsignsJson)")));
    QVERIFY(settings.contains(QStringLiteral("visible: modelData.alias !== \"\"")));
}

// 着陆监控契约（2026-11-06）：数据全部来自 VehicleState，无新链路依赖。
//   1. 低空判据（≤15m + 已解锁 + 位置/导航有效）与硬着陆判据（<-2 m/s）；
//   2. 控制页着陆卡（读数/中学生/中止→悬停）+ 全屏安全条读数；
//   3. 告警双条目（下降率过大 fatal / 已着陆建议上锁 warn）；
//   4. 接地收尾：LANDED_STATE=1 记录摘要（落点偏差/电量/时刻），
//      离开地面态/换机清空（不把上一架的记录挂到新机）。
void TestMapQml::landingMonitorContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 判据与读数 ----
    QVERIFY(source.contains(QStringLiteral("readonly property bool onGround:")));
    QVERIFY(source.contains(QStringLiteral("readonly property bool landingPhase:")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.altRel <= 15")));
    QVERIFY(source.contains(QStringLiteral("readonly property bool hardDescent:")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.climbRate < -2.0")));
    QVERIFY(source.contains(QStringLiteral("function landingReadout(compact)")));
    QVERIFY(source.contains(QStringLiteral("function recordLanding()")));
    QVERIFY(source.contains(QStringLiteral("root.landingReadout(true)")));
    QVERIFY(source.contains(QStringLiteral("root.landingReadout(false)")));

    // ---- 告警双条目（fatal 走呼吸脉冲；已着陆仍解锁只提醒）----
    QVERIFY(source.contains(
        QStringLiteral("alarmRows.push({ text: \"着陆下降率过大\", level: \"fatal\" })")));
    QVERIFY(source.contains(
        QStringLiteral("alarmRows.push({ text: \"已着陆，建议上锁\", level: \"warn\" })")));

    // ---- 接地收尾（LANDED_STATE 驱动 + 离地/换机清空）----
    QVERIFY(source.contains(QStringLiteral("property bool _wasAirborne: false")));
    QVERIFY(source.contains(QStringLiteral("root._wasAirborne = true")));
    QVERIFY(source.contains(QStringLiteral("onLandedStateChanged:")));
    QVERIFY(source.contains(QStringLiteral("root.recordLanding()")));
    QVERIFY(source.contains(QStringLiteral("root.landingSummary = \"\"")));
    QVERIFY(source.contains(QStringLiteral("\"接地记录：\" + root.landingSummary")));

    // ---- 中止降落：同一门禁 + 同一确认链路（不绕过）----
    QVERIFY(source.contains(QStringLiteral("text: \"中止 → 悬停\"")));
    QVERIFY(source.contains(QStringLiteral("enabled: root.controlActionEnabled(\"mode\")")));
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"mode\", \"LOITER\")")));

    // ---- 安全条不被遮挡：读数在 fullscreenSafetyBar 的 safetyRow 内 ----
    QVERIFY(source.contains(QStringLiteral("id: fullscreenSafetyBar")));
    QVERIFY(source.contains(QStringLiteral("id: safetyRow")));
    QVERIFY(source.contains(QStringLiteral("id: landingCardCol")));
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
    // 分档判定全部下沉在展示组件内（组件契约见上方各段断言）
    QVERIFY(source.count(QStringLiteral("lowPct: appSettings.fleetLowBatteryPct")) == 3);
    QVERIFY(source.contains(QStringLiteral(
        "v.batteryRemaining >= appSettings.fleetLowBatteryPct")));
}

// 多机任务分配契约（2026-11-12 任务规划与监控增量）：
//   1. 航线页入口 + 对话框：任务来源 = 当前航线，目标 = 勾选的多架在线机；
//   2. 下发走 MissionControl::uploadMissionFor 串行队列（一次一架），
//      fleetMissionUploaded 收口并推进下一架（成功/失败都发）；
//   3. 成功后立即 upsertFcRoute 点亮该机地图任务线；
//   4. 当前机的上传快照必须按 uploadTargetSysid 门控——给 A 机下发不得
//      把 B 机（当前机）的本地航线误点亮成"已上传"。
void TestMapQml::fleetTaskAssignContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 入口 + 对话框 ----
    QVERIFY(source.contains(QStringLiteral("text: \"分配任务\"")));
    QVERIFY(source.contains(QStringLiteral("onClicked: root.openTaskAssignDialog()")));
    QVERIFY(source.contains(QStringLiteral("id: fleetTaskAssignDialog")));
    QVERIFY(source.contains(QStringLiteral("function openTaskAssignDialog()")));
    // 目标表 + 角色（sysid/label/online/checked/state）
    QVERIFY(source.contains(QStringLiteral("ListModel { id: taskAssignModel }")));
    QVERIFY(source.contains(QStringLiteral("function rebuildTaskAssignModel(checkedAll)")));
    QVERIFY(source.contains(QStringLiteral("text: \"全选在线\"")));
    QVERIFY(source.contains(QStringLiteral("ThemeCheckBox {")));

    // ---- 串行队列 + 收口 ----
    QVERIFY(source.contains(QStringLiteral("function startTaskAssign()")));
    QVERIFY(source.contains(QStringLiteral("function pumpTaskAssignQueue()")));
    QVERIFY(source.contains(QStringLiteral(
        "missionControl.uploadMissionFor(sid, root.taskAssignWaypoints)")));
    QVERIFY(source.contains(QStringLiteral("onFleetMissionUploaded: {")));
    QVERIFY(source.contains(QStringLiteral(
        "root.upsertFcRoute(sysid, root.taskAssignWaypoints)")));
    // 队列空但 busy 时不得宣告完成（最后一架仍在传）
    QVERIFY(source.contains(QStringLiteral(
        "if (root.taskAssignQueue.length === 0) {")));
    QVERIFY(source.contains(QStringLiteral("if (missionControl.busy) return")));

    // ---- 当前机上传快照门控 ----
    QVERIFY(source.contains(QStringLiteral(
        "missionControl.uploadTargetSysid")));
    QVERIFY(source.contains(QStringLiteral(
        "=== root.activeDroneSysid) {")));

    // ---- 失败继续下一架（不能因一架失败卡死整个队列）----
    QVERIFY(source.contains(QStringLiteral("root.taskAssignFailed++")));
    QVERIFY(source.contains(QStringLiteral("Qt.callLater(root.pumpTaskAssignQueue)")));
}

// 侦察区域 / 目标点契约（2026-11-12 需求 4 收尾）：
//   1. 地图工具：目标点/侦察区域按钮 + 取点模式互斥 + Esc 退出；
//   2. 目标点：WGS84 点选 → 单航点任务（cmd 16）→ 复用任务分配队列；
//   3. 侦察区域：拖拽矩形（WGS84 角点）→ 蛇形覆盖航线生成 → 预览画布；
//   4. 下发统一走 uploadMissionFor 串行队列（不新增第二条上传路径）。
void TestMapQml::reconTargetContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- 模式互斥 + 工具入口 ----
    QVERIFY(source.contains(QStringLiteral("function enterExclusiveMapMode(mode)")));
    QVERIFY(source.contains(QStringLiteral("glyph: \"◎\"")));
    QVERIFY(source.contains(QStringLiteral("glyph: \"▭\"")));
    QVERIFY(source.contains(QStringLiteral("目标点 — 单击地图选取目标并分配给飞机")));
    QVERIFY(source.contains(QStringLiteral("侦察区域 — 按住左键拖出矩形")));
    QVERIFY(source.contains(QStringLiteral("else root.enterExclusiveMapMode(\"target\")")));
    QVERIFY(source.contains(QStringLiteral("root.enterExclusiveMapMode(\"recon\")")));
    QVERIFY(source.contains(QStringLiteral(
        "if (checked) root.enterExclusiveMapMode(\"waypoint\")")));

    // ---- 目标点：WGS84 取点 + 单航点任务 ----
    QVERIFY(source.contains(QStringLiteral("function setTargetPoint(lat, lon)")));
    QVERIFY(source.contains(QStringLiteral("root.setTargetPoint(tw[0], tw[1])")));
    QVERIFY(source.contains(QStringLiteral("function assignTargetPoint()")));
    QVERIFY(source.contains(QStringLiteral(
        "{ seq: 1, cmd: 16, lat: targetLat, lon: targetLon,")));
    QVERIFY(source.contains(QStringLiteral("id: targetPointDialog")));
    QVERIFY(source.contains(QStringLiteral("id: targetMarker")));

    // ---- 侦察区域：拖拽框选（WGS84 角点）----
    QVERIFY(source.contains(QStringLiteral("property bool reconAreaMode: false")));
    QVERIFY(source.contains(QStringLiteral("function reconRectCorners()")));
    QVERIFY(source.contains(QStringLiteral("function reconSelectionValid()")));
    QVERIFY(source.contains(QStringLiteral("function finishReconSelection()")));
    QVERIFY(source.contains(QStringLiteral("root.reconSelecting = true")));
    QVERIFY(source.contains(QStringLiteral("root.finishReconSelection()")));

    // ---- 蛇形覆盖航线生成：WGS84 经纬度 + cmd 16 + 点数上限 ----
    QVERIFY(source.contains(QStringLiteral(
        "function generateReconRoute(latA, lonA, latB, lonB, spacingM, altM, northSouth)")));
    QVERIFY(source.contains(QStringLiteral("var dLat = spacing / 111320.0")));
    QVERIFY(source.contains(QStringLiteral("pts.length < 400")));
    QVERIFY(source.contains(QStringLiteral("wps.push({ seq: i + 1, cmd: 16,")));
    QVERIFY(source.contains(QStringLiteral("function assignReconRoute()")));
    QVERIFY(source.contains(QStringLiteral("id: reconAreaDialog")));

    // ---- 预览画布 + 重绘触发 ----
    QVERIFY(source.contains(QStringLiteral(
        "onReconPreviewRevChanged: lineCanvas._trigger++")));
    QVERIFY(source.contains(QStringLiteral(
        "if (root.reconSelecting || root.reconAreaValid) {")));
    QVERIFY(source.contains(QStringLiteral(
        "if (root.reconPreviewRoute.length > 1) {")));

    // ---- 下发统一走任务分配队列 ----
    QVERIFY(source.contains(QStringLiteral(
        "function openTaskAssignDialogFor(waypoints, sourceText)")));
    QVERIFY(source.contains(QStringLiteral("root.openTaskAssignDialogFor(wp,")));
    QVERIFY(source.contains(QStringLiteral(
        "root.openTaskAssignDialogFor(reconPreviewRoute.slice(),")));
    QVERIFY(source.contains(QStringLiteral(
        "missionControl.uploadMissionFor(sid, root.taskAssignWaypoints)")));
    QVERIFY(source.contains(QStringLiteral(
        "text: \"任务来源：\" + root.taskAssignSourceText")));
}

// 离线包按当前图源下载契约（2026-11-12 瓦片缓存修复）：
// 修复前 TileDownloader 硬编码只下高德，Bing/Google 预下载写的是别的源的
// 缓存键，显示层永远读不到。现在 QML 传图源家族，C++ 用 tileUrlFor 生成
// 与 tileSourceUrl 逐字符一致的 URL（tst_tiledownloader 验证）。
void TestMapQml::offlinePackSourceContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 图源家族划分（新增图源必须同步这里 / tileSourceUrl / isTileHost）
    QVERIFY(source.contains(QStringLiteral("readonly property string mapSourceFamily:")));
    QVERIFY(source.contains(QStringLiteral("? \"google\"")));
    QVERIFY(source.contains(QStringLiteral("? \"bing\"")));
    // 天地图/OSM 已删除：家族与 tk 不得复活
    QVERIFY(!source.contains(QStringLiteral("? \"tianditu\"")));
    QVERIFY(!source.contains(QStringLiteral("offlinePackTokenMissing")));
    QVERIFY(!source.contains(QStringLiteral("mapFamilyHasSatellite")));
    // 下载调用必须带家族（URL 缓存键不匹配即白下载）
    QVERIFY(source.contains(QStringLiteral("root.mapSourceFamily)")));
    QVERIFY(source.contains(QStringLiteral("root.offlinePackSatellite,")));
}
