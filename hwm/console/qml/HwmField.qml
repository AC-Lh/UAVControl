import QtQuick 2.12
import QtQuick.Controls 2.12

TextField {
    id: control
    implicitHeight: 30
    color: "#1f2933"
    placeholderTextColor: "#8a97a5"
    font.pixelSize: 12
    selectByMouse: true
    leftPadding: 8
    rightPadding: 8

    background: Rectangle {
        color: "#ffffff"
        radius: 2
        border.color: control.activeFocus ? "#1f5fa8" : "#b6c0cb"
        border.width: control.activeFocus ? 2 : 1
    }
}
