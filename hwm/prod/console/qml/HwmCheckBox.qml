import QtQuick
import QtQuick.Controls.Basic
import "."

// 复选框：接入 Theme 令牌，浅色/深色主题一致，焦点可见。
CheckBox {
    id: root
    padding: 0
    spacing: 8
    hoverEnabled: true
    font.pixelSize: Theme.fontSmall
    font.family: Theme.fontUi

    implicitWidth: Math.max(implicitBackgroundWidth + leftInset + rightInset,
                            implicitContentWidth + leftPadding + rightPadding)
    implicitHeight: Math.max(implicitBackgroundHeight + topInset + bottomInset,
                             implicitContentHeight + topPadding + bottomPadding,
                             implicitIndicatorHeight + topPadding + bottomPadding)

    HoverHandler {
        cursorShape: Qt.PointingHandCursor
    }

    indicator: Rectangle {
        x: root.leftPadding
        y: root.topPadding + (root.availableHeight - height) / 2
        width: 16
        height: 16
        radius: 3
        color: root.checked ? Theme.accent : Theme.surface
        border.width: root.activeFocus ? 2 : 1
        border.color: root.activeFocus ? Theme.accentFocus
                    : root.checked ? Theme.accent
                    : (root.hovered ? Theme.controlBorderHover : Theme.controlBorder)

        Text {
            anchors.centerIn: parent
            visible: root.checkState !== Qt.Unchecked
            text: root.checkState === Qt.PartiallyChecked ? "\u2212" : "\u2713"
            color: Theme.accentText
            font.pixelSize: Theme.fontMicro
            font.bold: true
        }
    }

    contentItem: Text {
        leftPadding: root.indicator ? root.indicator.width + root.spacing : 0
        text: root.text
        font: root.font
        color: root.enabled ? Theme.text : Theme.textMuted
        verticalAlignment: Text.AlignVCenter
        wrapMode: Text.Wrap
    }
}
