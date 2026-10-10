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
    QVERIFY(source.contains(QStringLiteral("id: tabChart")));
    QVERIFY(source.contains(QStringLiteral("function pushChartSample()")));
    QVERIFY(source.contains(QStringLiteral("root.clearChartSamples()")));
}
