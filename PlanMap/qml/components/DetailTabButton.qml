import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 右栏详情区页签（2026-11-10 用户要求：改为紧凑圆点切换）。
// 未选中 = 单个小圆点；选中 = 药丸底 + 圆点 + 中文名（"● 详情"）。
// 2026-11-17 三行改版：页签改竖排（图三稿，"格子竖着排列"）——
// 竖列有充足宽度，宿主传 showLabel: true 让五个药丸全部显示文字
//（等宽铺满页签列，成纵向菜单）；横排圆点档（showLabel: false）保留，
// 供未来窄横栏场景复用。
//
// 激活态由宿主绑定 active（index === 页签行 currentIndex），点击只上报
// clicked —— 不再依赖 TabBar 的等宽布局（TabBar 会把页签拉成同宽，
// 无法做"选中项展开"）。checkable 关闭，避免内部 checked 翻转打断绑定。
//
// 计数作为独立的导航上下文展示（"航线 6"）：只在选中/悬停时可读，
// 不常驻挤占圆点行 —— 计数变化不应像告警一样吸引注意力。
TabButton {
    id: control

    property string label: ""
    // -1 = 不显示计数；>= 0 追加在标签后（空格分隔，同旧实现视觉）
    property int count: -1
    // 窄栏压缩档（由宿主传入 controlPanel.width < 560 的判定，
    // 组件内不感知 main.qml 的作用域）
    property bool compact: false
    // 常显文字档（2026-11-17 竖排页签列）：true 时五个药丸全带文字，
    // 悬停 ToolTip 不再弹（文字已可见，提示冗余）
    property bool showLabel: false
    // 页签序号（宿主绑定 active / 点击回写 currentIndex 用）
    property int index: -1
    // 选中态（宿主绑定；不用 checked，避免按钮内部翻转）
    property bool active: false

    readonly property string fullText: count >= 0 ? label + " " + count : label
    // 圆点直径：未选中时按钮即一颗点（外围留 6px 命中余量）
    readonly property int dotSize: 8

    checkable: false
    text: fullText
    horizontalPadding: active ? (compact ? 8 : 12) : 6
    // 内容区吃满 22px 高：圆点 + 13px 文字不被风格默认的上下内边距压扁
    verticalPadding: 0
    implicitHeight: 22
    // 选中态宽度 = 圆点 + 间距 + 文本 + 两侧内边距；未选中只剩圆点
    implicitWidth: contentRow.implicitWidth + horizontalPadding * 2
    // 键盘可达（critique 小问题）：页签是详情区的第一级导航，Tab 必须
    // 能进入；焦点环与 ActionButton 同款 accent。
    activeFocusOnTab: true

    // 圆点无文字，悬停补名称（含计数）；选中态/常显文字档已有文字，不再弹
    ToolTip.visible: hovered && !active && !showLabel
    ToolTip.text: fullText
    ToolTip.delay: 500

    contentItem: RowLayout {
        id: contentRow
        spacing: 6
        // 两侧弹簧：内容区被拉宽时圆点/药丸仍居中
        Item { Layout.fillWidth: true }
        Rectangle {
            Layout.alignment: Qt.AlignVCenter
            width: control.dotSize; height: control.dotSize
            radius: width / 2
            color: control.active ? Theme.accent
                 : control.hovered ? Theme.textSoft : Theme.borderStrong
            Behavior on color { ColorAnimation { duration: 90 } }
        }
        Text {
            Layout.alignment: Qt.AlignVCenter
            visible: control.active || control.showLabel
            text: control.fullText
            font.pixelSize: Theme.fontLabel
            color: Theme.textPrimary
        }
        Item { Layout.fillWidth: true }
    }
    background: Rectangle {
        radius: height / 2
        color: control.active ? Theme.surfaceRaised
             : control.down ? Theme.surfacePressed : "transparent"
        border.width: control.visualFocus ? 2 : 0
        border.color: Theme.accent
        Behavior on color { ColorAnimation { duration: 90 } }
    }

    Accessible.role: Accessible.PageTab
    Accessible.name: fullText
}
