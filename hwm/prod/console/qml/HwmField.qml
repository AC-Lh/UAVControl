import QtQuick
import QtQuick.Controls.Basic
import "."

TextField {
    id: root
    implicitHeight: Theme.controlHeight
    hoverEnabled: true
    color: root.readOnly ? Theme.textDim : Theme.text
    placeholderTextColor: Theme.textMuted
    selectionColor: Theme.accentSoft
    selectedTextColor: Theme.text
    font.pixelSize: Theme.fontBody
    selectByMouse: true
    leftPadding: 10
    rightPadding: 10

    HoverHandler {
        cursorShape: root.readOnly ? Qt.ArrowCursor : Qt.IBeamCursor
    }

    background: Rectangle {
        color: root.readOnly ? Theme.rowAlt : Theme.surface
        radius: Theme.radiusSm
        border.color: root.activeFocus ? Theme.accent
                    : (root.hovered && !root.readOnly ? Theme.controlBorderHover : Theme.controlBorder)
        border.width: root.activeFocus ? 2 : 1

        Behavior on border.color {
            ColorAnimation { duration: Theme.motionFast }
        }
    }
}
