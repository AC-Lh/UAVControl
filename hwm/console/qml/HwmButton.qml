import QtQuick 2.12
import QtQuick.Controls 2.12

Button {
    id: control
    property bool primary: false
    property bool danger: false
    property bool small: false
    property bool ghost: false
    property bool onDark: false

    implicitHeight: small ? 24 : 30
    implicitWidth: small ? Math.max(48, label.implicitWidth + 16)
                         : Math.max(72, label.implicitWidth + 22)
    font.pixelSize: small ? 11 : 12

    contentItem: Text {
        id: label
        text: control.text
        font: control.font
        color: control.primary ? "#ffffff"
             : control.danger ? "#b42318"
             : control.ghost ? (control.onDark ? "#c9d6e2" : "#5c6b7a")
             : "#1f2933"
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }

    background: Rectangle {
        radius: 2
        color: control.primary ? (control.hovered ? "#184e8c" : "#1f5fa8")
             : control.danger ? (control.hovered ? "#fdf0ef" : "#ffffff")
             : control.ghost ? (control.hovered ? (control.onDark ? "#2c3a48" : "#eef3f8") : "transparent")
             : (control.hovered ? "#eef3f8" : "#ffffff")
        border.color: control.activeFocus ? (control.primary ? "#8ab4e8" : "#1f5fa8")
                    : control.primary ? "transparent"
                    : control.danger ? "#b42318"
                    : control.ghost ? (control.onDark ? "#465666" : "transparent")
                    : "#b6c0cb"
        border.width: control.activeFocus ? 2
                    : (control.ghost && !control.onDark) ? 0 : 1
        opacity: control.enabled ? 1.0 : 0.45
    }
}
