import QtQuick 2.12
import QtQuick.Controls 2.12

// 右栏详情区分段式页签按钮。
// 原实现 7 个页签各自内联 ~17 行完全相同的样式（药丸高亮/文字色/内边距），
// 任何样式调整都要逐个复制 7 处，已经出现过两次漂移（内边距断点、字号）。
// 收敛为单一组件后，页签声明处只剩 label/count 两行业务语义。
//
// 计数作为独立的导航上下文展示（"机队 3"）：与正文同色降级，不抢视觉 ——
// 计数变化不应像告警一样吸引注意力。
TabButton {
    id: control

    property string label: ""
    // -1 = 不显示计数；>= 0 追加在标签后（空格分隔，同旧实现视觉）
    property int count: -1
    // 窄栏压缩档（由宿主传入 controlPanel.width < 560 的判定，
    // 组件内不感知 main.qml 的作用域）
    property bool compact: false

    text: count >= 0 ? label + " " + count : label
    horizontalPadding: compact ? 6 : 12
    // 键盘可达（critique 小问题）：页签是详情区的第一级导航，Tab 必须
    // 能进入；焦点环与 ActionButton 同款 accent。
    activeFocusOnTab: true

    contentItem: Text {
        text: control.text
        font.pixelSize: Theme.fontLabel
        color: control.checked ? Theme.textPrimary : Theme.textSecondary
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }
    background: Rectangle {
        radius: 7
        color: control.checked ? Theme.surfaceRaised : "transparent"
        border.width: control.visualFocus ? 2 : 0
        border.color: Theme.accent
        Behavior on color { ColorAnimation { duration: 90 } }
    }

    Accessible.role: Accessible.PageTab
    Accessible.name: text
}
