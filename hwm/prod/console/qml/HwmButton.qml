import QtQuick
import QtQuick.Controls.Basic
import "."

Button {
    id: root
    property bool primary: false
    property bool danger: false
    property bool small: false
    property bool ghost: false
    property bool onDark: false

    implicitHeight: small ? Theme.controlHeightSm : Theme.controlHeightLg
    implicitWidth: small ? Math.max(56, label.implicitWidth + 20)
                         : Math.max(84, label.implicitWidth + 28)
    font.pixelSize: small ? Theme.fontSmall : Theme.fontBody
    font.weight: primary ? Font.DemiBold : Font.Normal
    hoverEnabled: true
    opacity: enabled ? 1.0 : 0.55

    HoverHandler {
        cursorShape: Qt.PointingHandCursor
    }

    contentItem: Text {
        id: label
        text: root.text
        font: root.font
        color: root.primary ? Theme.accentText
             : root.danger ? Theme.danger
             : root.ghost ? (root.onDark ? (root.hovered ? Theme.topBarText : Theme.topBarDim)
                                         : (root.hovered ? Theme.text : Theme.textDim))
             : Theme.text
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }

    background: Rectangle {
        radius: Theme.radiusSm
        color: root.primary
               ? (root.down ? Theme.accentPressed : (root.hovered ? Theme.accentHover : Theme.accent))
               : root.danger
                 ? (root.hovered || root.down ? Theme.dangerSoft : Theme.surface)
                 : root.ghost
                   ? (root.hovered || root.down ? (root.onDark ? Theme.topBarSurface : Theme.surfaceHover) : "transparent")
                   : (root.down ? Theme.accentSoft : (root.hovered ? Theme.surfaceHover : Theme.surface))
        border.color: root.activeFocus ? Theme.accentFocus
                    : root.primary ? "transparent"
                    : root.danger ? Theme.danger
                    : root.ghost ? "transparent"
                    : (root.hovered ? Theme.controlBorderHover : Theme.controlBorder)
        border.width: root.activeFocus ? 2 : ((root.ghost || root.primary) ? 0 : 1)

        Behavior on color {
            ColorAnimation { duration: Theme.motionFast }
        }
    }
}
