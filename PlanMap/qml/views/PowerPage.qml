import QtQuick 2.12
import QtQuick.Layouts 1.12
import "../components"

// 动力页：四电机动力遥测（2026-12-16 B2 自 main.qml 拆出至 views/）
//（2026-10-22 参考件 DroneMotorPanel.qml 移植 + 合规改造）。
// 数据源：VehicleState.motors（SERVO_OUTPUT_RAW 输出
// PWM + ESC_TELEMETRY_1_TO_4 转速/温度/电流）。电调
// 不发遥测时环表自动降级 PWM 输出档、温度/电流显示
// "—"（真实状态优先）；QVariantList 不建绑定依赖，
// 卡片由 motorsRevision 驱动显式刷新（组件内实现）。
// 2026-11-18 去滚动：Flickable 兜底退役，直挂直览。
ColumnLayout {
    property var host: null
    readonly property var vehicle: host ? host.vehicle : null

    // 视口高度由 main 注入（detailPages.height）：本组件是 StackLayout
    // 孙辈，注入而非自读布局链高度（row1H 绑定环教训）。
    property real pageHeight: 0
    // 显示偏好与低电阈值走显式注入（AGENTS 惯例：main 侧注入 appSettings，
    // 组件内不反引 main 的 id）。阈值属性名用 lowBatteryPct 而非 lowPct——
    // MotorPanel 自有同名属性 lowPct，本层再叫 lowPct 会遮蔽成自引用绑定环
    //（AGENTS 第 6 节 prop: prop 坑）。
    property bool showBatteryBars: true
    property int lowBatteryPct: 20
    function batteryBars() {
        return host ? host.batteryBars() : []
    }

    Layout.fillWidth: true
    Layout.fillHeight: true
    spacing: Theme.spaceMD

    // 多电池对比条（2026-11-10 随「动力电池」
    // 详情卡删除迁入动力页）：≥2 块电池才有
    // 比较语义，显示偏好（设置页）与门控 AND
    BarChart {
        Layout.fillWidth: true
        visible: showBatteryBars
                 && vehicle
                 && vehicle.batteries.length >= 2
        implicitHeight: 96
        series: batteryBars()
        maxValue: 100
        valid: !!vehicle
    }

    MotorPanel {
        Layout.fillWidth: true
        // 窄高视口隐藏环表单位（防与温度行重叠）
        compact: pageHeight < 300
        motors: vehicle ? vehicle.motors : []
        motorsRevision: vehicle
                        ? vehicle.motorsRevision : 0
        motorsValid: vehicle
                     ? vehicle.motorsValid : false
        packVoltage: vehicle
                     ? vehicle.batteryVoltage : 0
        packVoltageValid: vehicle
                          ? vehicle.batteryValid : false
        packCurrent: vehicle
                     ? vehicle.batteryCurrent : 0
        batteryRemaining: vehicle
                          ? vehicle.batteryRemaining : -1
        lowPct: lowBatteryPct
    }
}
