import QtQuick 2.12
import QtQuick.Layouts 1.12

// 电池状态徽章（顶部状态栏）。
//
// 为什么值得加：电池是仅次于姿态的飞行安全项，原先埋在右栏关键遥测第 3/4 行，
// 飞行中确认电压/余量必须把视线移离地图。提升到全局状态栏后与 GPS 徽章同级，
// 余光可读（QGC / Mission Planner 均在顶部常驻电池）。
//
// 数据由 main.qml 从 VehicleState 直绑，本组件是纯显示件。语义规则：
//   valid=false（无 BATTERY_STATUS/SYS_STATUS）→ "无数据"灰；
//   电压有效性按 >0 判定（不引入 C++ 新属性，0 不是可信电压）；
//   剩余 <0 视为未报告（与 VehicleState 哨兵一致），此时只显示电压、
//   颜色用中性 —— 没有数据不能推出"电量好"。
// 颜色语义（有剩余读数时）：走 Theme.batteryTierColor（低电阈值可配 /
// 中等 50，单一真相）；文字是主编码，颜色辅助（色盲/强光可读）。
Rectangle {
    id: root
    implicitWidth: contentRow.implicitWidth + 16
    implicitHeight: 22

    property bool valid: false
    property real voltage: 0
    property int remaining: -1        // -1 = 未报告（哨兵，与 VehicleState 一致）
    // 低电阈值（与设置页/告警同一真相，main 注入 appSettings.fleetLowBatteryPct）
    property int lowPct: 20
    // S2 压降速率（V/min，负 = 下降）。由调用方从采样缓冲做 80s 差分。
    // ≤ -0.1 V/min 视为压降异常先兆（单节故障/大电流），徽章橙色示警。
    property real drainRate: 0

    readonly property bool drainAlarming: drainRate <= -0.1

    readonly property bool voltageKnown: valid && voltage > 0
    readonly property bool remainingKnown: valid && remaining >= 0

    // UX-MI-04：剩余百分比跨档（低/中/高）时单次闪一次——降档 warning、
    // 回升 success；同档内的正常抖动不闪（避免噪声）。
    property int lastTier: -1
    onRemainingChanged: {
        if (!remainingKnown) {
            lastTier = -1
            return
        }
        var tier = Theme.batteryTier(remaining, lowPct)
        if (lastTier >= 0 && tier !== lastTier && remainingFlash)
            remainingFlash.flash(tier > lastTier ? Theme.success : Theme.warning)
        lastTier = tier
    }

    // 状态色：无数据灰；有剩余走统一分档；只有电压时中性亮色（不作好坏判断）
    readonly property color levelColor:
        !valid              ? Theme.textSecondary
        : remainingKnown    ? Theme.batteryTierColor(remaining, lowPct)
        : voltageKnown      ? Theme.textPrimary
        : Theme.textSecondary

    radius: Theme.radiusChip
    color: Theme.bgDeep
    border.width: 1
    // 边框随状态：压降异常先兆 = 橙（比剩余色阶优先——趋势比瞬时值更早暴露问题）；
    // 低电档暗红；其余中性。状态切换 150ms 过渡：平滑传达"进入告警态"，
    // 色变本身的注意力引导保留（不是装饰）
    Behavior on border.color { ColorAnimation { duration: 150 } }
    border.color: drainAlarming ? Theme.warningDeep
                  : remainingKnown && Theme.batteryTier(remaining, lowPct) === 0
                    ? Theme.alarmEdge : Theme.border

    RowLayout {
        id: contentRow
        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
        anchors.leftMargin: Theme.spaceSM; anchors.rightMargin: Theme.spaceSM
        spacing: Theme.spacePill

        // 电池图标（2026-10-21 去 Canvas）：外壳 + 极头 + 电量格全 Rectangle，
        // 颜色/格数都是属性绑定——levelColor/remaining 变化自动跟随
        Item {
            width: 16; height: 14
            Layout.alignment: Qt.AlignVCenter

            Rectangle {
                x: 0.75; y: 2.75; width: 12; height: 8.5
                color: "transparent"
                border.width: 1.5
                border.color: root.levelColor
            }
            Rectangle {
                x: 13.2; y: 5; width: 2; height: 4
                radius: 1
                color: root.levelColor
            }
            // 电量格：满 4 格 = 100%，25% 一格
            Repeater {
                model: 4
                Rectangle {
                    x: 2.5 + index * 2.8; y: 4.5
                    width: 1.8; height: 5
                    color: root.levelColor
                    visible: root.remainingKnown
                             && index < Math.min(4, Math.ceil(root.remaining / 25))
                }
            }
        }

        Text {
            text: "BAT"
            font.pixelSize: Theme.fontLabel
            font.bold: true
            color: Theme.textSecondary
        }

        // 电压：未知显示 "—"，不伪装 0
        Text {
            text: root.voltageKnown ? root.voltage.toFixed(1) + " V" : "— V"
            font.pixelSize: Theme.fontLabel
            font.family: Theme.fontFamilyMono
            color: Theme.textPrimary
        }

        // 剩余：未报告不显示（不能拿 0% 冒充读数）
        Item {
            visible: root.remainingKnown
            implicitWidth: remainingText.implicitWidth + 4
            implicitHeight: remainingText.implicitHeight
            Layout.alignment: Qt.AlignVCenter

            ValueFlash {
                id: remainingFlash
                anchors.fill: parent
            }
            Text {
                id: remainingText
                anchors.centerIn: parent
                text: root.remaining + " %"
                font.pixelSize: Theme.fontLabel
                font.family: Theme.fontFamilyMono
                color: root.levelColor
            }
        }

        // S2 压降速率：仅异常区间显示（≤ -0.1 V/min），橙色示警
        Text {
            visible: root.drainAlarming
            text: "▼" + Math.abs(root.drainRate).toFixed(2) + "/min"
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: Theme.warning
        }

        Text {
            visible: !root.valid
            text: "无数据"
            font.pixelSize: Theme.fontCaption
            color: Theme.textSecondary
        }
    }
}
