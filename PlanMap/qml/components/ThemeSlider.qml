import QtQuick 2.12
import QtQuick.Controls 2.12

// 主题化滑块（回放进度条等）：轨道走 fieldBg/border，已选段 accent，
// 手柄 accent + borderStrong 描边；尺寸随 screenScale，圆角全圆（轨道/手柄）。
// 与 ThemeField/ThemeComboBox/ThemeCheckBox/ThemeSegmented 同一表单控件词汇。
Slider {
    id: control

    implicitHeight: Math.round(24 * Theme.screenScale)

    background: Item {
        x: control.leftPadding
        y: control.topPadding + (control.availableHeight - height) / 2
        width: control.availableWidth
        height: Math.round(4 * Theme.screenScale)

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: Theme.fieldBg
            border.width: 1
            border.color: Theme.border
        }
        Rectangle {
            width: control.visualPosition * parent.width
            height: parent.height
            radius: height / 2
            color: Theme.accent
        }
    }

    handle: Rectangle {
        x: control.leftPadding + control.visualPosition
           * Math.max(0, control.availableWidth - width)
        y: control.topPadding + (control.availableHeight - height) / 2
        width: Math.round(14 * Theme.screenScale)
        height: width
        radius: width / 2
        color: control.pressed ? Theme.accentBright : Theme.accent
        border.width: 1
        border.color: Theme.borderStrong
    }
}
