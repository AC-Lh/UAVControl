import QtQuick 2.12
import QtQuick.Controls 2.12

// 顶栏图标按钮（QGC 风格）：无文字、方形小按钮、悬停提亮、工具提示。
// 设置/退出从右栏标题行迁到顶部状态栏右端时新增——QGC 把系统级入口
// 放全局工具栏，业务分区只留业务控件（原右栏标题行的设置/退出/解锁
// 由此解散，解锁入口仍保留在右栏操作按钮区与全屏叠层）。
//
// 图标用 Canvas 自绘而不是 Unicode 字符（⚙/⏻）：U+23FB 电源符号的
// 字体覆盖不稳定，旧系统上会渲染成方框；矢量自绘两种主题下形态一致。
Rectangle {
    id: root

    // 图标类型："gear"（设置）| "power"（退出）
    property string iconType: "gear"
    property string toolTip: ""
    signal clicked()

    width: 28
    height: 28
    radius: 6
    // 顶栏底色上是"幽灵按钮"：常态无底，悬停提亮一档（深色提亮 / 浅色
    // 加深，与 ActionButton 同方向惯例），与顶栏背景自然融合。
    color: hover.pressed ? Theme.surfacePressed
         : hover.containsMouse ? Theme.surfaceRaised
         : "transparent"
    // 键盘可达（C2/WCAG 2.1.1 + 2.4.7）：Tab 进入 + 回车/空格触发 +
    // 焦点环；Accessible.name 用 toolTip 中文说明（图标对读屏不自明）。
    activeFocusOnTab: true
    border.width: activeFocus ? 2 : 0
    border.color: Theme.accent
    Keys.onReturnPressed: root.clicked()
    Keys.onEnterPressed: root.clicked()
    Keys.onSpacePressed: root.clicked()
    Accessible.role: Accessible.Button
    Accessible.name: root.toolTip
    Accessible.onPressAction: root.clicked()
    Behavior on color { ColorAnimation { duration: 90 } }

    Canvas {
        id: icon
        anchors.fill: parent
        // 常态用次级文字色融入顶栏，悬停/按下升为正文色（反馈随交互升级）
        readonly property color iconColor:
            hover.pressed || hover.containsMouse ? Theme.textPrimary : Theme.textSecondary
        onIconColorChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            ctx.strokeStyle = icon.iconColor
            ctx.fillStyle = icon.iconColor
            ctx.lineWidth = 1.8
            ctx.lineCap = "round"
            var cx = width / 2, cy = height / 2
            if (root.iconType === "gear") {
                // 齿轮：8 个齿 + 外环 + 中心孔
                for (var i = 0; i < 8; i++) {
                    ctx.save()
                    ctx.translate(cx, cy)
                    ctx.rotate(i * Math.PI / 4)
                    ctx.fillRect(-1.6, -7.4, 3.2, 3.2)
                    ctx.restore()
                }
                ctx.beginPath(); ctx.arc(cx, cy, 5.2, 0, 2 * Math.PI); ctx.stroke()
                ctx.beginPath(); ctx.arc(cx, cy, 2.0, 0, 2 * Math.PI); ctx.stroke()
            } else {   // power：顶部缺口圆环 + 竖线
                ctx.beginPath()
                ctx.arc(cx, cy + 0.5, 5.5, -Math.PI * 0.28, Math.PI * 1.28)
                ctx.stroke()
                ctx.beginPath()
                ctx.moveTo(cx, cy - 6.5); ctx.lineTo(cx, cy - 0.5)
                ctx.stroke()
            }
        }
    }

    ToolTip.visible: root.toolTip !== "" && hover.containsMouse
    ToolTip.delay: 400
    ToolTip.text: root.toolTip

    MouseArea {
        id: hover
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
