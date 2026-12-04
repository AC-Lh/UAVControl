import QtQuick 2.12
import QtQuick.Controls 2.12

// 统一的复选框样式（CheckBox）——表单词汇第三员（ThemeField/ThemeComboBox/ThemeCheckBox）。
//
// 收敛前的三处裸 CheckBox（SITL 门禁确认、离线包图层选择 ×2）走系统 palette：
// 暗色主题下文字按系统黑色渲染、深底上实测不可读（门禁确认文字），白色指示器
// 方块与全库暗玻璃词汇冲突。本组件对齐 ActionButton/ThemeField 既有惯例：
//   · 文字 Theme.textPrimary（禁用降 textSecondary），字号 Theme.fontBody 双缩放；
//   · 指示器小方：fieldBg 底 + border 描边 → 悬停 borderStrong → 选中 accent 底
//     + accentForeground 对勾（与 ActionButton 选中态同一前景语义）；
//   · 键盘焦点环 2px accent（C2/WCAG 2.4.7，与 ActionButton 同语义）；
//   · 色变/对勾 90ms，与按钮选中/悬停同档；
//   · checked 语义（BND-2 坑）：调用方一律"checked 只读绑定 store + onToggled
//     写 store"，内部 setChecked 会打破绑定，组件不做任何 checked 写入。
CheckBox {
    id: control

    hoverEnabled: true
    spacing: Theme.spaceSM

    indicator: Rectangle {
        id: box
        implicitWidth: Math.round(18 * Theme.screenScale)
        implicitHeight: implicitWidth
        x: control.leftPadding
        y: control.height / 2 - height / 2
        // 指示器小方圆角 4：与 radiusControl 同档（2026-11-27 去 AI 味后
        // 控件圆角 4，18px 方上不再出现药丸感）
        radius: 4
        color: control.checked ? Theme.accent : Theme.fieldBg
        border.width: control.visualFocus ? 2 : 1
        border.color: control.visualFocus ? Theme.accent
                    : control.hovered ? Theme.borderStrong
                    : Theme.border
        opacity: control.enabled ? 1 : 0.4
        Behavior on color { ColorAnimation { duration: 90 } }
        Behavior on border.color { ColorAnimation { duration: 90 } }

        Text {
            anchors.centerIn: parent
            text: "✓"
            // 对勾字形随指示器几何缩放（非正文五档载体）
            font.pixelSize: Math.round(box.height * 0.7)
            font.bold: true
            color: Theme.accentForeground
            opacity: control.checked ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 90; easing.type: Easing.OutCubic } }
        }
    }

    contentItem: Text {
        leftPadding: control.indicator.width + control.spacing
        text: control.text
        font.pixelSize: Theme.fontBody
        color: control.enabled ? Theme.textPrimary : Theme.textSecondary
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
}
