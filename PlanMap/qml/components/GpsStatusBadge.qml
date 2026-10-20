import QtQuick 2.12
import QtQuick.Layouts 1.12

// GPS 状态徽章（顶部状态栏）。
//
// 为什么值得加：GPS 定位质量（fix 类型）是"能不能飞"的判据之一，原先埋在
// 右栏遥测面板一行文本里（"24 / 3"），飞行中确认定位质量必须把视线移到右栏。
// 提升到全局状态栏后与链路状态同级，盯地图/视频时余光可读。
//
// 数据由 main.qml 从 VehicleState 直绑，本组件是纯显示件：
//   valid=false（未收到 GPS_RAW_INT 或超时）→ 显示"无数据"，
//   不把 fixType=0 伪装成实时读数；HDOP 只有在 eph 有估计值时显示
//   （hdopValid 的哨兵规则与详情页一致，缺失不显示而不是显示 0）。
//
// fix 质量用"文字 + 颜色"双重编码，不靠颜色单独表意（强光/色盲下也能读）。
// 颜色沿用项目的状态语义：绿=好、黄=降级、红=不可用；RTK 用青色区别于
// 普通 3D 定位（红色在本项目是保留告警色，不能用于 RTK 标记）。
Rectangle {
    id: root
    implicitWidth: contentRow.implicitWidth + 16
    implicitHeight: 22

    property bool valid: false
    property int fixType: 0            // GPS_RAW_INT.fix_type
    property int satellites: 0
    property bool hdopValid: false
    property real hdop: 0

    // 状态色。readonly 保证绑定表达式不会被命令式改写。
    // 色值取 Theme 语义色：绿=好、黄=降级、红=不可用；RTK 用 info 青区别于
    // 普通 3D 定位（红色在本项目是保留告警色，不能用于 RTK 标记）。
    readonly property color qualityColor:
        !valid          ? Theme.textSecondary      // 无数据：灰
        : fixType >= 5  ? Theme.info
        : fixType >= 3  ? Theme.success
        : fixType === 2 ? Theme.warning
        : Theme.danger

    readonly property string fixLabel:
        !valid          ? "无数据"
        : fixType === 0 ? "无 GPS"
        : fixType === 1 ? "未定位"
        : fixType === 2 ? "2D"
        : fixType === 3 ? "3D"
        : fixType === 4 ? "DGPS"
        : fixType === 5 ? "RTK浮"
        : fixType === 6 ? "RTK固"
        : fixType === 7 ? "静态"
        : "未知"

    radius: Theme.radiusChip
    color: Theme.bgDeep
    // 边框颜色跟随定位质量：可飞=中性蓝灰、不可飞=暗红 —— 与告警语义一致，
    // 但只有 1px 细线，不与真正的告警条抢注意力；文字/颜色本身已承载信息。
    border.width: 1
    // 状态切换 150ms 过渡（与 BatteryBadge 同惯例）：定位质量降级/恢复
    // 的色变平滑传达，不延迟感知
    Behavior on border.color { ColorAnimation { duration: 150 } }
    border.color: !valid ? Theme.border
                  : fixType >= 3 ? Theme.selection
                  : Theme.alarmEdge

    RowLayout {
        id: contentRow
        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
        anchors.leftMargin: Theme.spaceSM; anchors.rightMargin: Theme.spaceSM
        spacing: Theme.spacePill

        // 信号弧图标：卫星点 + 三道弧，颜色随定位质量变化。
        // 14px 里画不出可辨识的卫星本体，信号弧是同尺寸下可读性最好的隐喻。
        Canvas {
            id: iconCanvas
            width: 14; height: 14
            Layout.alignment: Qt.AlignVCenter

            Connections {
                target: root
                // 属性名不能叫 state/stateColor：Item 自带 state 属性与
                // stateChanged 信号，同名会在 Connections 里产生歧义。
                onQualityColorChanged: iconCanvas.requestPaint()
            }
            onPaint: {
                var ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                ctx.strokeStyle = root.qualityColor
                ctx.fillStyle = root.qualityColor
                ctx.lineWidth = 1.5
                // 卫星点（左下角）
                ctx.beginPath()
                ctx.arc(3.5, 10.5, 2, 0, Math.PI * 2)
                ctx.fill()
                // 三道扇形弧（右上方向）
                for (var i = 1; i <= 3; ++i) {
                    ctx.beginPath()
                    ctx.arc(3.5, 10.5, 3 + i * 3, -Math.PI / 2, 0)
                    ctx.stroke()
                }
            }
        }

        Text {
            text: "GPS"
            font.pixelSize: Theme.fontLabel
            font.bold: true
            color: Theme.textSecondary
        }

        // fix 徽章：文字是主编码，颜色是辅助 —— 不认识颜色也能读出定位质量。
        Rectangle {
            implicitWidth: fixText.implicitWidth + 10
            implicitHeight: 15
            radius: 2
            color: Qt.rgba(root.qualityColor.r, root.qualityColor.g,
                           root.qualityColor.b, 0.18)
            border.width: 1
            border.color: root.qualityColor

            Text {
                id: fixText
                anchors.centerIn: parent
                text: root.fixLabel
                font.pixelSize: Theme.fontCaption
                font.bold: true
                font.family: Theme.fontFamilyMono
                color: root.qualityColor
            }
        }

        Text {
            visible: root.valid
            text: root.satellites + " 星"
            font.pixelSize: Theme.fontLabel
            font.family: Theme.fontFamilyMono
            color: Theme.textPrimary
        }

        Text {
            visible: root.valid && root.hdopValid
            text: "HDOP " + root.hdop.toFixed(1)
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            color: Theme.textSecondary
        }
    }
}
