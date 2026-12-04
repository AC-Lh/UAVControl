import QtQuick 2.12
import QtQuick.Controls 2.12

// 统一的输入框样式（TextField）。
//
// 原先这段 background 在 main.qml（视频对话框/航线命名/参数过滤/参数编辑）
// 与 SettingsPage 各内联一份、逐字重复，且输入框 radius 4 与按钮 radius 8
// 两套圆角并存——同一表面的表单词汇割裂。收敛为一个组件后：
//   · 底色 fieldBg / 圆角 radiusControl，与 ActionButton 同一词汇；
//   · 边框三态：默认 border → 悬停 borderStrong → 键盘焦点 accent
//    （焦点可见性沿用原内联实现的 C2/WCAG 2.4.7 语义，补上悬停态）；
//   · 字号走 Theme.fontBody 令牌（随 screenScale × dataScale 放大）；
//   · 高度 28×screenScale，与设置页药丸行高对齐（Controls 默认 ~40 偏高）。
// 行为属性（占位文本/校验器/对齐/等宽字体等）由调用方按需覆盖。
TextField {
    id: control

    // UX-ER-04：软校验提示（不阻断输入）——值疑似越界时边框走警示色，
    // 焦点态仍以 accent 优先（键盘用户先看到"正在输入"）。
    // 飞控才是参数范围权威，这里只做"写入前一眼可辨"的提示。
    property bool warning: false

    color: Theme.textPrimary
    placeholderTextColor: Theme.textSecondary
    font.pixelSize: Theme.fontBody
    selectByMouse: true
    hoverEnabled: true
    implicitHeight: Math.round(28 * Theme.screenScale)
    leftPadding: Theme.spaceSM
    rightPadding: Theme.spaceSM

    background: Rectangle {
        color: Theme.fieldBg
        radius: Theme.radiusControl
        border.width: 1
        border.color: control.activeFocus ? Theme.accent
                    : control.warning ? Theme.warning
                    : control.hovered ? Theme.borderStrong
                    : Theme.border
    }
}
