#include "tst_mapqml.h"

#include <QFile>
#include <QtTest>

namespace {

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
    QVERIFY(source.contains(QStringLiteral("root.requestControl(\"mode\", currentText)")));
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
    QVERIFY(source.contains(QStringLiteral("text: flightControl.busy ? \"处理中\" : \"清除状态\"")));
    QVERIFY(source.contains(QStringLiteral("enabled: !flightControl.busy && flightControl.statusCode !== 0")));
    QVERIFY(source.contains(QStringLiteral("enabled: !flightControl.busy")));
    QVERIFY(source.contains(QStringLiteral("flightControl.clearStatus()")));
    QVERIFY(source.contains(QStringLiteral("if (hasHeartbeat && !hasGps)")));
    QVERIFY(source.contains(QStringLiteral("if (hasHeartbeat && !hasPosition)")));
    QVERIFY(source.contains(QStringLiteral("v.statustextSeverity <= 4")));
}

void TestMapQml::confirmedModeIsDistinctFromRequestedMode()
{
    QFile qml(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(qml.open(QIODevice::ReadOnly | QIODevice::Text),
             "main.qml must be available to the test");

    const QString source = QString::fromUtf8(qml.readAll());
    QVERIFY(source.contains(QStringLiteral("当前模式：")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.flightMode : \"—\"")));
    QVERIFY(source.contains(QStringLiteral("text: \"目标模式\"")));
}

// Phase 1 的核心契约：右栏呈现的数据必须全部来自 VehicleState 的 C++ 属性，
// 缺失值呈现为 "—"，不伪装成 0。
void TestMapQml::telemetryDataBindingsContractIsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // 导航目标（MISSION_CURRENT / NAV_CONTROLLER_OUTPUT）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.navigationTargetValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.targetDistance")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.targetBearing")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.currentWaypoint")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.missionTotal")));

    // Home 导航（HOME_POSITION 推导）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeNavigationValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeDistance")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.homeBearing")));

    // 无线电链路（RADIO_STATUS），未报时显示"无无线电数据"
    QVERIFY(source.contains(QStringLiteral("root.vehicle.radioStatusValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.radioRssi")));
    QVERIFY(source.contains(QStringLiteral("无无线电数据")));

    // 传感器健康与 EKF（SYS_STATUS / EKF_STATUS_REPORT）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.sysStatusValid")));
    QVERIFY(source.contains(QStringLiteral("model: root.vehicle ? root.vehicle.sensorHealth : []")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.ekfStatusValid")));

    // 飞行时间（FLIGHT_INFORMATION / 地面站解锁计时）
    QVERIFY(source.contains(QStringLiteral("root.vehicle.flightTimeValid")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.flightTimeSeconds")));
    QVERIFY(source.contains(QStringLiteral("root.vehicle.flightTimeSource")));

    // 多电池按 id 动态渲染；HDOP 缺失值（sentinel）显示 "—"
    QVERIFY(source.contains(QStringLiteral("model: root.vehicle ? root.vehicle.batteries : []")));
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

    const QString attitude = qmlSource(QStringLiteral(":/qml/components/AttitudeIndicator.qml"));
    QVERIFY2(!attitude.isEmpty(), "AttitudeIndicator.qml must be available to the test");
    QVERIFY(attitude.contains(QStringLiteral("property bool valid")));
    QVERIFY(attitude.contains(QStringLiteral("等待姿态")));

    const QString compass = qmlSource(QStringLiteral(":/qml/components/CompassGauge.qml"));
    QVERIFY2(!compass.isEmpty(), "CompassGauge.qml must be available to the test");
    QVERIFY(compass.contains(QStringLiteral("property bool valid")));
    QVERIFY(compass.contains(QStringLiteral("无航向数据")));

    // main.qml 把 VehicleState 的有效性接进仪表（vehicle 为 null 时必须为 false，
    // 不能把 null 短路值赋给 bool 属性）
    QVERIFY(source.contains(QStringLiteral("valid: root.vehicle ? root.vehicle.attitudeValid : false")));
    QVERIFY(source.contains(QStringLiteral("valid: root.vehicle ? root.vehicle.navigationValid : false")));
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

    // 飞控控制移入"控制"页签
    QVERIFY(source.contains(QStringLiteral("text: \"控制\"")));

    // 1 列回流断点（窄窗口下仪表改单列）
    QVERIFY(source.contains(QStringLiteral("controlPanel.width < 560 ? 1 : 2")));

    // 大屏适配：窗口上限 2200×1300 比例式（旧 1600×900 让 2K/4K 利用率仅 47%），
    // uiScale 按屏幕逻辑宽度自动分档；gaugeSize 窄右栏回退防挤压
    QVERIFY(source.contains(QStringLiteral("Math.min(2200, Math.round(availW * 0.95))")));
    QVERIFY(source.contains(QStringLiteral("availW >= 3300 ? 1.4")));
    QVERIFY(source.contains(QStringLiteral("controlPanel.width < 560 ? 100 : 132")));

    // 解锁/上锁常驻按钮：最高频安全操作一次点击直达（确认弹窗与 SITL 门禁
    // 完全复用），文案随 armed 状态切换 —— 常驻 + 控制页各一处，≥2 验证常驻存在
    QVERIFY(source.count(QStringLiteral("armed ? \"上锁\" : \"解锁\"")) >= 2);

    // 无源视频区自动折叠：高度条件化（32px 标题条）+ 折叠态隐藏大件内容。
    // 把 1/3 栏高让给遥测/曲线 —— 最小窗口下内容区从 ~180px 回到 ~280px。
    QVERIFY(source.contains(QStringLiteral("readonly property bool videoCollapsed:")));
    QVERIFY(source.contains(QStringLiteral("videoCollapsed ? 32 : rightPanel.height / 3")));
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
    QVERIFY(source.count(QStringLiteral("root.touchMode ? 72 :")) >= 1);
    QVERIFY(source.contains(QStringLiteral("toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale")));
    QVERIFY(chart2.contains(QStringLiteral("property bool touchHints")));
    QVERIFY(chart2.contains(QStringLiteral("root.touchHints ? -10 : -4")));

    // 地图加载可靠性：显示层失败重试 + 当前视野失败角标 + 坏缓存自愈入口
    QVERIFY(source.contains(QStringLiteral("property int retryCount: 0")));
    QVERIFY(source.contains(QStringLiteral("property int tileFailCount: 0")));
    QVERIFY(source.contains(QStringLiteral("块瓦片加载失败")));
    QVERIFY(source.contains(QStringLiteral("tileDownloader.clearTileCache()")));

    // 告警覆盖：电池 <20%、MAVLink 链路丢失、姿态失效超时
    QVERIFY(source.contains(QStringLiteral("电池剩余电量低")));
    QVERIFY(source.contains(QStringLiteral("MAVLink 链路丢失")));
    QVERIFY(source.contains(QStringLiteral("姿态数据超时")));
    QVERIFY(source.contains(QStringLiteral("v.batteryRemaining < 20")));
    QVERIFY(source.contains(QStringLiteral("v.attitudeReceived && !v.attitudeValid")));

    // 遥测曲线：TelemetryChart 组件 + "曲线"页签 + 采样定时器缺一不可。
    // 图表是纯接收端 —— VehicleState 无历史序列，缓冲由 UI 层 2Hz 采样累积。
    const QString chart = qmlSource(QStringLiteral(":/qml/components/TelemetryChart.qml"));
    QVERIFY2(!chart.isEmpty(), "TelemetryChart.qml must be available to the test");
    QVERIFY(chart.contains(QStringLiteral("property var samples")));
    QVERIFY(chart.contains(QStringLiteral("function refresh()")));
    // 抽列+重绘链必须内置在组件内（onSamplesChanged: refresh()）——
    // 若回退成实例侧 handler，QML 覆盖语义会静默吞掉组件级重绘
    QVERIFY(chart.contains(QStringLiteral("onSamplesChanged: refresh()")));
    QVERIFY(source.contains(QStringLiteral("id: tabChart")));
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

    // ---- M1：高度带组件 + 接入（valid 三元，vehicle null 必须 false）----
    const QString tape = qmlSource(QStringLiteral(":/qml/components/AltitudeTape.qml"));
    QVERIFY2(!tape.isEmpty(), "AltitudeTape.qml must be available to the test");
    QVERIFY(tape.contains(QStringLiteral("property real altitude")));
    QVERIFY(tape.contains(QStringLiteral("property bool valid")));
    // 遮罩文案：无效时不画刻度只画 ALT --
    QVERIFY(tape.contains(QStringLiteral("ALT")));
    QVERIFY(source.contains(QStringLiteral("AltitudeTape {")));
    QVERIFY(source.contains(
        QStringLiteral("valid: root.vehicle ? root.vehicle.positionValid : false")));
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
//   D1 看板页签（状态聚合 / 传感器健康占比 / 电池对比 / EKF / 趋势缩略 / 告警摘要）
//   D2 交互：曲线指标配置弹窗（轴三态 + 开关）+ Qt.labs.settings 记忆
//   D3 配置保存/导入（ChartExporter profile JSON，支持分享）
//   D4 性能：TelemetryChart min/max 降采样（极值保留，不削尖峰）
void TestMapQml::visualizationDashboardContractsPresent()
{
    const QString source = qmlSource(QStringLiteral(":/qml/main.qml"));
    QVERIFY2(!source.isEmpty(), "main.qml must be available to the test");

    // ---- D1：看板页签 + 接线（数据全部来自既有真实数据源）----
    QVERIFY(source.contains(QStringLiteral("id: tabDashboard")));
    QVERIFY(source.contains(QStringLiteral("text: \"看板\"")));
    QVERIFY(source.contains(QStringLiteral("DashboardPage {")));
    QVERIFY(source.contains(QStringLiteral("vehicle: root.vehicle")));
    QVERIFY(source.contains(QStringLiteral("online: root.activeDroneOnline")));
    QVERIFY(source.contains(QStringLiteral("chartSamples: root.chartWindowedSamples")));
    QVERIFY(source.contains(QStringLiteral("alarmCount: alarmModel.count")));
    QVERIFY(source.contains(QStringLiteral("alarmHistory: alarmHistoryModel")));
    // EKF 位定义单一真相：详情页 cells 与看板页 ekfCells 共用 root.ekfCellDefs
    QVERIFY(source.contains(QStringLiteral("property var ekfCellDefs")));
    QVERIFY(source.contains(QStringLiteral("cells: root.ekfCellDefs")));
    QVERIFY(source.contains(QStringLiteral("ekfCells: root.ekfCellDefs")));

    const QString dash = qmlSource(
        QStringLiteral(":/qml/components/DashboardPage.qml"));
    QVERIFY2(!dash.isEmpty(), "DashboardPage.qml must be available to the test");
    QVERIFY(dash.contains(QStringLiteral("PieChart {")));
    QVERIFY(dash.contains(QStringLiteral("BarChart {")));
    QVERIFY(dash.contains(QStringLiteral("HealthMatrix {")));
    QVERIFY(dash.contains(QStringLiteral("_sensorSegments")));
    QVERIFY(dash.contains(QStringLiteral("_batteryBars")));
    // SYS_STATUS 聚合回退（BATTERY_STATUS 未上报但 batteryValid → "主电池"单条）
    QVERIFY(dash.contains(QStringLiteral("主电池")));
    // 诚实空态：未连接横幅 + 每卡 valid 门控
    QVERIFY(dash.contains(QStringLiteral("未连接飞机")));
    QVERIFY(dash.contains(QStringLiteral("valid: !!pageRoot.vehicle")));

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
