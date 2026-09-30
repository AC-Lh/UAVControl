import QtQuick 2.12
import QtQuick.Controls 2.12

// 统一的操作按钮样式。
// 原型里这段样式在 main.qml 中重复了 6 次（4 个控制按钮 + 2 个对话框按钮），
// 且用的是已废弃的 QtQuick.Controls 1.x ButtonStyle，此处收敛为一个 Controls 2 组件。
Button {
    id: control

    property color baseColor: "#2E7D32"
    property color pressedColor: "#66BB6A"
    // 选中态（checkable 按钮用）。模式类按钮必须能看出"当前是否处于该模式"，
    // 只靠按下反馈不够 —— 按下是瞬时的，模式是持续的。
    property color checkedColor: "#1565C0"
    property color checkedBorder: "#90CAF9"

    implicitHeight: 44
    font.pixelSize: 14
    font.bold: true

    background: Rectangle {
        radius: 4
        color: control.checked ? control.checkedColor
             : (control.pressed ? control.pressedColor : control.baseColor)
        border.width: control.checked ? 2 : 0
        border.color: control.checkedBorder
    }

    contentItem: Text {
        text: control.text
        color: "white"
        font: control.font
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
}
