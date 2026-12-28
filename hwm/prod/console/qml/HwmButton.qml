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
    // 主操作强调：更大尺寸；警示/危险动作用实心色区分权重
    property bool large: false
    property bool caution: false
    property bool solidDanger: false

    implicitHeight: large ? Theme.controlHeightXl
                          : (small ? Theme.controlHeightSm : Theme.controlHeightLg)
    implicitWidth: large ? Math.max(132, label.implicitWidth + 36)
                         : (small ? Math.max(60, label.implicitWidth + 22)
                                  : Math.max(92, label.implicitWidth + 30))
    font.pixelSize: small ? Theme.fontSmall : Theme.fontBody
    font.weight: (primary || large || caution || solidDanger) ? Font.DemiBold : Font.Normal
    hoverEnabled: true
    opacity: enabled ? 1.0 : 0.55

    HoverHandler {
        cursorShape: Qt.PointingHandCursor
    }

    contentItem: Text {
        id: label
        text: root.text
        font: root.font
        color: root.solidDanger ? Theme.surface
             : root.caution ? Theme.surface
             : root.primary ? Theme.accentText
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
        color: root.solidDanger
               ? (root.down ? Qt.darker(Theme.danger, 1.1) : (root.hovered ? Qt.lighter(Theme.danger, 1.08) : Theme.danger))
               : root.caution
                 ? (root.down ? Qt.darker(Theme.warning, 1.1) : (root.hovered ? Qt.lighter(Theme.warning, 1.08) : Theme.warning))
               : root.primary
                 ? (root.down ? Theme.accentPressed : (root.hovered ? Theme.accentHover : Theme.accent))
                 : root.danger
                   ? (root.hovered || root.down ? Theme.dangerSoft : Theme.surface)
                   : root.ghost
                     ? (root.hovered || root.down ? (root.onDark ? Theme.topBarSurface : Theme.surfaceHover) : "transparent")
                     : (root.down ? Theme.accentSoft : (root.hovered ? Theme.surfaceHover : Theme.surface))
        border.color: root.activeFocus ? Theme.accentFocus
                    : (root.solidDanger || root.caution || root.primary) ? "transparent"
                    : root.danger ? Theme.danger
                    : root.ghost ? "transparent"
                    : (root.hovered ? Theme.controlBorderHover : Theme.controlBorder)
        border.width: root.activeFocus ? 2 : ((root.ghost || root.primary || root.caution || root.solidDanger) ? 0 : 1)

        Behavior on color {
            ColorAnimation { duration: Theme.motionFast }
        }
    }
}
