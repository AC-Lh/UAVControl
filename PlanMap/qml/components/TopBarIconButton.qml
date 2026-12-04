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

    // 图标类型："gear"（设置）| "power"（退出）| "message"（消息中心）
    property string iconType: "gear"
    property string toolTip: ""
    // 未读角标（消息中心）：>0 时右上角红点数字；0 隐藏
    property int badgeCount: 0
    // 弹层打开时抑制悬停提示（否则 ToolTip 会压在弹层标题上）
    property bool tooltipSuppressed: false
    signal clicked()

    width: 28
    height: 28
    radius: Theme.radiusControl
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
    Accessible.name: root.badgeCount > 0
                     ? root.toolTip + "，未读 " + root.badgeCount + " 条"
                     : root.toolTip
    Accessible.onPressAction: root.clicked()
    Behavior on color { ColorAnimation { duration: 90 } }

    // 图标（2026-10-21 二次换版）：Segoe MDL2 Assets 系统图标字体字形
    //（E713 设置齿轮 / E7E8 电源）——Windows 10+ 系统必带（本应用仅部署
    // Windows），字体栅格化的专业矢量图标，观感优于此前 Rectangle 拼装
    //（方齿齿轮）与更早的 Canvas 手绘；颜色绑定悬停态自动跟随。
    // 2026-11-13 顶栏图标优化：14→15px（顶栏 32 高下更易辨认），常态色
    // textSecondary→textSoft（对 chrome 底对比更高，悬停仍提亮一档）。
    Text {
        id: icon
        anchors.centerIn: parent
        font.family: "Segoe MDL2 Assets"
        font.pixelSize: Math.round(15 * Theme.screenScale)
        text: root.iconType === "gear" ? "\uE713"
            : root.iconType === "power" ? "\uE7E8"
            : root.iconType === "link" ? "\uE71B"
            : "\uE8BD"   // 消息中心（Segoe MDL2 Message）
        color: hover.pressed || hover.containsMouse ? Theme.textPrimary : Theme.textSoft
        Behavior on color { ColorAnimation { duration: 90 } }
    }

    // 未读角标：小圆点 + 数字（>99 收敛为 99+）。红色只在"有新消息"时出现，
    // 与告警红胶囊同一语义色；数字走等宽，宽度随位数自适应。
    Rectangle {
        visible: root.badgeCount > 0
        anchors { top: parent.top; right: parent.right; topMargin: 0; rightMargin: 0 }
        width: Math.max(14, badgeText.implicitWidth + 6)
        height: 14
        radius: 7
        color: Theme.danger
        border.width: 1
        border.color: Theme.bgDeep
        Text {
            id: badgeText
            anchors.centerIn: parent
            text: root.badgeCount > 99 ? "99+" : root.badgeCount
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            font.bold: true
            color: Theme.accentForeground
        }
    }

    ToolTip.visible: root.toolTip !== "" && hover.containsMouse
                     && !root.tooltipSuppressed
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
