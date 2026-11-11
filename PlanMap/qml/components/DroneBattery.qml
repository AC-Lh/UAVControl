/**
 * 电池电量图形组件（横向电池外形 · 10 格分段变色）。
 *
 * 参考件移植（2026-10-22，用户 Downloads/DroneBattery.qml）：保留外形语言
 * （壳 + 正极凸头 + 10 格 + 中央百分比叠字 + 状态语），按项目惯例合规改造：
 *   · Window 演示件 → Item 纯显示件；模拟 Timer/背景渐变/柔光/DropShadow/
 *     Shapes/GraphicalEffects 全部不搬（详情卡自带底色，渐变属装饰）；
 *   · 电量分档从参考件四档（60/30/15）收敛为项目三档 50/20 —— 与
 *     BatteryBadge 徽章、低电 fatal 告警（<20%）同阈值同语义，颜色一律
 *     Theme.success/warning/danger 令牌，禁止参考件游离色；
 *   · 电压/电流小字不搬——动力电池节的 TelemetryRow 已有同源行（去重）；
 *   · 呼吸告警对齐项目告警脉冲惯例 350ms×2（参考件 480ms，超动效档）；
 *   · 补 valid 占位与 Accessible（参考件没有）——真实状态优先：
 *     valid=false 壳体骨架 + 读数 "—" + 状态行"无数据"（2026-10-24
 *     用户决策去整件遮罩，单份提示）；电压在而余量未报告时读数 "—"，
 *     不拿 0% 伪装读数。
 * 数据由 main.qml 从 VehicleState 直绑，本组件是纯显示件。
 */
import QtQuick 2.12

Item {
    id: root
    implicitWidth: 200
    implicitHeight: shell.height + Theme.spaceXS + statusRow.height

    // batteryValid / batteryRemaining（-1 = 未报告哨兵，与 BatteryBadge 一致）
    property bool valid: false
    property int percent: -1
    // 低电阈值（与设置页/告警同一真相，main 注入）
    property int lowPct: 20

    readonly property bool known: valid && percent >= 0
    // 分档即色：统一走 Theme.batteryTierColor（低电阈值可配 / 中等 50），
    // 与徽章/告警/电机页同源；文字是主编码，颜色辅助
    readonly property color levelColor:
        !known             ? Theme.textSecondary
        :                  Theme.batteryTierColor(percent, lowPct)
    readonly property bool low:
        known && Theme.batteryTier(percent, lowPct) === 0
    // 点亮格数：10 格满量程；保底 1 格让低电呼吸始终可见（0% 极罕见，
    // 真实枯竭态由红色状态语与 fatal 告警承担）
    property int litCount: known ? Math.max(1, Math.round(percent / 10)) : 0

    Accessible.role: Accessible.Indicator
    Accessible.name: known ? "电池电量 " + percent + "%"
                           : "电池电量 无数据"

    // ---------- 电池外壳（粗描边圆角矩形）+ 正极凸头 ----------
    Rectangle {
        id: shell
        anchors {
            left: parent.left; right: parent.right
            top: parent.top
            rightMargin: 6          // 右侧留凸头位（凸头 4 + 间隙 2）
        }
        height: 32
        radius: Theme.radiusControl
        color: Theme.fieldBg
        border.width: 2
        border.color: root.known ? Theme.borderStrong : Theme.border

        Rectangle {
            // 正极凸头：贴壳右缘外侧，垂直居中
            x: shell.width + 2
            anchors.verticalCenter: parent.verticalCenter
            width: 4
            height: 14
            radius: 2
            color: Theme.borderStrong
        }

        // ---------- 内部 10 格（间距走 spaceTight，格宽自适应卡宽） ----------
        Item {
            x: 5; y: 5
            width: parent.width - 10
            height: parent.height - 10

            property int cellGap: Theme.spaceTight
            property real cellW: (width - 9 * cellGap) / 10

            Repeater {
                model: 10
                delegate: Rectangle {
                    property bool lit: root.known && index < root.litCount
                    x: index * (parent.cellW + parent.cellGap)
                    width: parent.cellW
                    height: parent.height
                    radius: 4
                    // 未点亮 = 更深一档底 + 细描边（在 fieldBg 壳内可辨）；
                    // 点亮 = 档位色纯色，色变 150ms 传达档位切换
                    color: lit ? root.levelColor : Theme.bgDeep
                    border.width: 1
                    border.color: lit ? root.levelColor : Theme.border
                    visible: lit || root.known
                    Behavior on color { ColorAnimation { duration: 150 } }

                    // 低电呼吸告警（对齐告警条脉冲惯例 350ms×2；只在
                    // 告警态运转，alwaysRunToEnd 防卡在半透明帧）
                    SequentialAnimation on opacity {
                        loops: Animation.Infinite
                        running: root.low && root.visible && lit
                        alwaysRunToEnd: true
                        NumberAnimation { to: 0.35; duration: 350; easing.type: Easing.InOutQuad }
                        NumberAnimation { to: 1.0; duration: 350; easing.type: Easing.InOutQuad }
                    }
                }
            }
        }

        // ---------- 中央百分比叠字（等宽 mono，未报告显示 "—"） ----------
        Text {
            anchors.centerIn: parent
            text: root.known ? root.percent + "%" : "—"
            font.pixelSize: Theme.fontRingValue
            font.family: Theme.fontFamilyMono
            font.bold: true
            // 无效/未报告 = 次要灰占位（不伪装正常读数）；低电红色告警
            color: root.low ? Theme.danger
                 : root.known ? Theme.textPrimary : Theme.textSecondary
            style: Text.Outline
            styleColor: "#A0000000"     // 半透明描边压彩格，保证读数可辨
        }

        // 内缘立体光线（2026-10-24 立体感：凸起塑料壳"上光下影"，
        // 低透明平色叠层非渐变；右缘让位正极凸头间隙）
        Rectangle {
            anchors {
                top: parent.top; topMargin: 1
                left: parent.left; leftMargin: 1
                right: parent.right; rightMargin: 7
            }
            height: 1
            color: "#24FFFFFF"
        }
        Rectangle {
            anchors {
                bottom: parent.bottom; bottomMargin: 1
                left: parent.left; leftMargin: 1
                right: parent.right; rightMargin: 7
            }
            height: 1
            color: "#2E000000"
        }
    }

    // ---------- 状态行：档位色点 + 状态语（壳下方居中） ----------
    Row {
        id: statusRow
        anchors {
            horizontalCenter: shell.horizontalCenter
            top: shell.bottom; topMargin: Theme.spaceXS
        }
        spacing: Theme.spaceXS

        Rectangle {
            width: 6; height: 6; radius: 3
            anchors.verticalCenter: parent.verticalCenter
            color: root.levelColor
            Behavior on color { ColorAnimation { duration: 150 } }
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: !root.valid ? "无数据"
                : !root.known ? "余量未报告"
                : root.low ? "电量低"
                : Theme.batteryTier(root.percent, root.lowPct) === 1 ? "电量中等"
                : "电量充足"
            font.pixelSize: Theme.fontCaption
            color: root.levelColor
        }
    }

    // 无效态呈现（2026-10-24 去遮罩改版）：原 hudMask 整件遮罩已删——
    // 它会与状态行"无数据"形成同屏双份提示（实测观感破碎）。现在壳体
    // 骨架 + 灰 "—" 读数 + 状态行单份"• 无数据"足量传达，格条在
    // invalid 时已按 visible 门控隐藏。
}
