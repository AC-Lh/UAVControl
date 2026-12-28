import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 分段单选控件（2~4 项互斥选项）：单外框 + 单一选中块。
// 与 ThemeField / ThemeComboBox / ThemeCheckBox 共用表单令牌；
// 选中态固定 accent 底 + accentForeground 字（三主题文字对比度均 ≥ 4.5）。
Rectangle {
    id: control

    // model 元素支持字符串或 { label, value }
    property var model: []
    property var currentValue: null
    signal activated(var value)

    function labelOf(item) {
        return item && typeof item === "object" ? String(item.label) : String(item)
    }
    function valueOf(item) {
        return item && typeof item === "object" ? item.value : item
    }
    // real 值留 0.001 容差（QSettings 浮点往返，如 mapWidthRatio 0.66）
    function sameValue(a, b) {
        if (typeof a === "number" && typeof b === "number")
            return Math.abs(a - b) < 0.001
        return a === b
    }
    function _textUnits(s) {
        var u = 0
        for (var i = 0; i < s.length; ++i)
            u += s.charCodeAt(i) > 255 ? 1 : 0.58
        return u
    }

    readonly property real _segmentWidth: {
        var maxUnits = 2
        for (var i = 0; i < model.length; ++i)
            maxUnits = Math.max(maxUnits, _textUnits(labelOf(model[i])))
        return Math.round(Math.max(48, maxUnits * Theme.fontBody + 24) * Theme.screenScale)
    }

    color: Theme.fieldBg
    radius: Theme.radiusControl
    border.width: 1
    border.color: Theme.border
    implicitHeight: Math.round(28 * Theme.screenScale)
    implicitWidth: model.length > 0 ? Math.round(_segmentWidth * model.length) + 6 : 0

    RowLayout {
        anchors.fill: parent
        anchors.margins: 2
        spacing: 2

        Repeater {
            model: control.model
            delegate: Button {
                id: segBtn
                readonly property bool selected:
                    control.sameValue(control.valueOf(modelData), control.currentValue)
                Layout.preferredWidth: control._segmentWidth
                Layout.fillWidth: true
                Layout.fillHeight: true
                padding: 0
                font.pixelSize: Theme.fontBody
                font.bold: false
                text: control.labelOf(modelData)
                opacity: control.enabled ? 1 : 0.4
                Accessible.role: Accessible.RadioButton
                Accessible.name: text
                Accessible.checked: segBtn.selected

                background: Rectangle {
                    radius: Math.max(1, Theme.radiusControl - 2)
                    color: segBtn.selected ? Theme.accent
                         : segBtn.hovered ? Theme.surfacePressed : "transparent"
                    border.width: segBtn.visualFocus ? 2 : 0
                    border.color: Theme.accentForeground
                    Behavior on color { ColorAnimation { duration: 90 } }
                }
                contentItem: Text {
                    text: segBtn.text
                    font: segBtn.font
                    color: segBtn.selected ? Theme.accentForeground : Theme.textPrimary
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                }
                onClicked: control.activated(control.valueOf(modelData))
            }
        }
    }
}
