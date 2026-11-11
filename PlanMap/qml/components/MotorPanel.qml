import QtQuick 2.12
import QtQuick.Layouts 1.12

// 四电机动力面板（2026-10-22 参考件 DroneMotorPanel.qml 移植 + 合规改造，
// 详情区"动力"页签专用）。
//
// 数据源（VehicleState.motors，SERVO_OUTPUT_RAW + ESC_TELEMETRY_1_TO_4）：
//   · 每卡一个输出环表——有 ESC 遥测时显示转速（0~10000 RPM），电调不发
//     遥测时自动降级为 PWM 输出档（1000~2000μs → 0~100%），两档都无源
//     时环表进 "等待数据" 态（真实状态优先，不伪装读数）；
//   · 温度条三态（success/warning/danger，55/70°C 档）+ 电流/PWM 读数——
//     ESC 遥测缺失时对应项显示 "—"；
//   · 头部 PACK 电压/总电流/电池余量复用既有电池属性。
//
// 对参考件的合规改造：渐变底/柔光/卡片投影全部去除（UI 主题层组件，
// 非暗玻璃仪表族）；四电机身份色收编 Theme 令牌（info/success/violet/
// warning）；字体走 Theme 单一真相；每电机几何位置/转向标签（"前左"/CCW）
// 不引入——飞控不上报安装信息，显示即编造。
//
// 刷新契约（AGENTS 数据模型约定）：motors 是 QVariantList，遍历读取
// 不建立绑定依赖——卡片属性由 motorsRevision 驱动显式刷新
//（missionRevision 同款模式），10Hz 包不会整卡重建 delegate。
ColumnLayout {
    id: root

    // ---- 数据接口（main.qml 绑 VehicleState）----
    property var motors: []               // [{index,pwmUs,pwmValid,rpm,rpmValid,tempC,tempValid,currentA,currentValid}]
    property int motorsRevision: 0        // 显式刷新触发
    property bool motorsValid: false      // PWM 或 ESC 任一源新鲜
    property real packVoltage: 0
    property bool packVoltageValid: false
    property real packCurrent: 0
    property int batteryRemaining: -1     // -1 = 未上报
    // 低电阈值（与设置页/告警同一真相，main 注入）
    property int lowPct: 20

    // 四电机身份色（Theme 令牌：info/success/violet/warning，随 UI 主题）
    readonly property var motorColors: [Theme.info, Theme.success, Theme.violet, Theme.warning]

    // 温度档位（参考件 55/70°C 档收编）：success / warning / danger
    function tempColor(valid, t) {
        if (!valid) return Theme.border
        if (t > 70) return Theme.danger
        if (t > 55) return Theme.warning
        return Theme.success
    }

    spacing: Theme.spaceMD

    // revision 驱动显式刷新：QVariantList 不建立绑定依赖（同数异文靠
    // 键集合/计数器模式），初始同步一次
    Component.onCompleted: _refreshCards()
    onMotorsRevisionChanged: _refreshCards()
    function _refreshCards() {
        for (var i = 0; i < motorCards.count; ++i) {
            var card = motorCards.itemAt(i)
            if (card)
                card.refresh(motors[i])
        }
    }

    // ---- 头部行：PACK 电能读数 + 动力遥测状态 ----
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceSM

        Text {
            text: "PACK"
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            font.bold: true
            color: Theme.textSecondary
        }
        Text {
            text: packVoltageValid ? packVoltage.toFixed(1) + " V" : "—"
            font.pixelSize: Theme.fontBody
            font.bold: true
            font.family: Theme.fontFamilyMono
            color: Theme.textPrimary
        }
        Text {
            text: packVoltageValid && packCurrent >= 0
                  ? packCurrent.toFixed(1) + " A" : "—"
            font.pixelSize: Theme.fontBody
            font.family: Theme.fontFamilyMono
            color: Theme.textSoft
        }
        Text {
            text: batteryRemaining >= 0 ? batteryRemaining + "%" : "—"
            font.pixelSize: Theme.fontBody
            font.family: Theme.fontFamilyMono
            color: batteryRemaining >= 0
                   ? Theme.batteryTierColor(batteryRemaining, lowPct) : Theme.textSoft
        }

        Item { Layout.fillWidth: true }

        // 遥测状态（与状态圆点双编码，不靠颜色单独表意）
        Rectangle {
            width: 7; height: 7; radius: 3.5
            Layout.alignment: Qt.AlignVCenter
            color: motorsValid ? Theme.success : Theme.border
        }
        Text {
            text: motorsValid ? "动力遥测正常" : "等待数据"
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: motorsValid ? Theme.success : Theme.textSecondary
        }
    }

    // ---- 四电机卡片（2×2 回流：窄右栏 400~760 两列，宽栏四列）----
    GridLayout {
        Layout.fillWidth: true
        columns: width > 760 ? 4 : 2
        columnSpacing: Theme.spaceMD
        rowSpacing: Theme.spaceMD

        Repeater {
            id: motorCards
            model: 4

            delegate: Rectangle {
                id: card

                // ---- 卡片显式维护状态（refresh 写入，无 QML 绑定依赖）----
                property int mIndex: index + 1
                property bool hasData: false        // pwm 或 rpm 任一有效
                property bool gaugeValid: false     // 环表：RPM 或 PWM 档可用
                property string gaugeTitle: "输出"
                property string gaugeValue: "—"
                property string gaugeUnit: ""
                property real gaugePercent: 0
                property int gaugeMax: 100          // 环表量程（RPM 10000 / PWM 100）
                property int gaugeTick: 25          // 主刻度间隔
                property bool rpmMode: false        // true=转速环 false=PWM 档环
                property bool tempValid: false
                property real tempC: 0
                property string currentText: "—"
                property string pwmText: "—"
                property color mColor: root.motorColors[index]

                Layout.fillWidth: true
                Layout.preferredHeight: 252
                radius: Theme.radiusCard
                color: Theme.surfaceRaised
                border.width: 1
                border.color: Theme.border

                // 读屏：整卡一个语义单元，无效项明示"未知"（不伪装读数）
                Accessible.role: Accessible.Graphic
                Accessible.name: "电机 M" + mIndex + "："
                    + (gaugeValid
                       ? (rpmMode ? "转速 " + gaugeValue + " RPM"
                                  : "输出 " + gaugeValue + " 百分比")
                       : "输出未知")
                    + "，温度 " + (tempValid ? Math.round(tempC) + " 度" : "未知")
                    + "，电流 " + (currentText !== "—" ? currentText : "未知")
                    + "，输出 " + (pwmText !== "—" ? pwmText + " 微秒" : "未知")

                function refresh(d) {
                    if (!d) {
                        hasData = false; gaugeValid = false
                        gaugeTitle = "输出"; gaugeValue = "—"; gaugeUnit = ""
                        gaugePercent = 0; gaugeMax = 100; gaugeTick = 25
                        rpmMode = false
                        tempValid = false; tempC = 0
                        currentText = "—"; pwmText = "—"
                        return
                    }
                    mIndex = d.index
                    hasData = d.pwmValid || d.rpmValid
                    if (d.rpmValid) {
                        // ESC 遥测在源：转速环（0~10000，超量程钳制）
                        rpmMode = true
                        gaugeTitle = "转速"; gaugeUnit = "RPM"
                        gaugeValue = d.rpm.toString()
                        gaugePercent = Math.max(0, Math.min(1, d.rpm / 10000))
                        gaugeMax = 10000; gaugeTick = 2500
                        gaugeValid = true
                    } else if (d.pwmValid) {
                        // 电调不发遥测：降级为 PWM 输出档环（1000~2000μs → 0~100%）
                        rpmMode = false
                        var pct = Math.max(0, Math.min(1, (d.pwmUs - 1000) / 1000))
                        gaugeTitle = "输出"; gaugeUnit = "%"
                        gaugeValue = Math.round(pct * 100).toString()
                        gaugePercent = pct
                        gaugeMax = 100; gaugeTick = 25
                        gaugeValid = true
                    } else {
                        rpmMode = false
                        gaugeTitle = "输出"; gaugeValue = "—"; gaugeUnit = ""
                        gaugePercent = 0; gaugeMax = 100; gaugeTick = 25
                        gaugeValid = false
                    }
                    tempValid = d.tempValid
                    tempC = d.tempC
                    currentText = d.currentValid ? d.currentA.toFixed(1) + " A" : "—"
                    pwmText = d.pwmValid ? d.pwmUs + " μs" : "—"
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: Theme.spaceSM
                    spacing: Theme.spaceXS

                    // 标题行：身份色条 + 通道号 + 状态文字（三态双编码）
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXS

                        Rectangle {
                            width: 4; height: 14; radius: 2
                            Layout.alignment: Qt.AlignVCenter
                            color: card.mColor
                        }
                        Text {
                            text: "M" + card.mIndex
                            font.pixelSize: Theme.fontLabel
                            font.bold: true
                            font.family: Theme.fontFamilyMono
                            color: Theme.textPrimary
                        }
                        Item { Layout.fillWidth: true }
                        Text {
                            text: !root.motorsValid ? "无数据"
                                : card.gaugeValid ? "OK"
                                : "—"
                            font.pixelSize: Theme.fontCaption
                            font.family: Theme.fontFamilyMono
                            color: !root.motorsValid ? Theme.textSecondary
                                : card.gaugeValid ? Theme.success
                                : Theme.textSecondary
                        }
                    }

                    // 输出环表（RPM / PWM 档双形态；无源 → "等待数据"）
                    // 3/4 环缺口朝下（2026-10-23 图2 定稿）：title/读数/单位
                    // 下移进缺口，指针不再穿过中央文字（全环档重叠根因）
                    RingGauge {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: 158
                        Layout.preferredHeight: 150
                        arcSpan: 0.75
                        arcStart: 0.625
                        title: card.gaugeTitle
                        unit: card.gaugeUnit
                        value: card.gaugeValue
                        min: 0
                        max: card.gaugeMax
                        tickInterval: card.gaugeTick
                        arcColor: card.mColor
                        valid: card.gaugeValid
                        percent: card.gaugePercent
                        semanticName: "电机 M" + card.mIndex
                                      + (card.rpmMode ? "转速" : "输出")
                    }

                    // 温度行 + 分段三态条
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXS

                        Text {
                            text: "温度"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                        }
                        Text {
                            text: card.tempValid ? Math.round(card.tempC) + "°C" : "—"
                            font.pixelSize: Theme.fontCaption
                            font.bold: true
                            font.family: Theme.fontFamilyMono
                            color: root.tempColor(card.tempValid, card.tempC)
                        }
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        height: 5
                        radius: 2.5
                        color: Theme.border
                        opacity: 0.6

                        Rectangle {
                            width: Math.max(3, parent.width
                                            * Math.max(0, Math.min(1, card.tempC / 100)))
                            height: parent.height
                            radius: 2.5
                            visible: card.tempValid
                            color: root.tempColor(card.tempValid, card.tempC)
                            Behavior on width {
                                NumberAnimation {
                                    duration: 120; easing.type: Easing.InOutQuad
                                }
                            }
                        }
                    }

                    // 底行：电流 + PWM 输出（mono，无效 "—"）
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text {
                            text: "电流"
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                        }
                        Text {
                            text: card.currentText
                            font.pixelSize: Theme.fontCaption
                            font.family: Theme.fontFamilyMono
                            color: card.currentText !== "—"
                                   ? Theme.textPrimary : Theme.textSecondary
                        }
                        Text {
                            text: card.pwmText
                            font.pixelSize: Theme.fontCaption
                            font.family: Theme.fontFamilyMono
                            color: card.pwmText !== "—"
                                   ? Theme.textSoft : Theme.textSecondary
                        }
                    }
                }
            }
        }
    }
}
