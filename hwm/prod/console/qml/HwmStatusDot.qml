import QtQuick
import QtQuick.Controls
import "."

// 状态圆点 + 文本双编码，避免仅靠颜色传达状态。
Item {
    id: root
    property color color: Theme.textMuted
    property string label: ""
    property bool showLabel: true
    property int dotSize: 6

    implicitWidth: dotSize + (labelText.visible ? 5 + labelText.implicitWidth : 0)
    implicitHeight: Math.max(dotSize, labelText.visible ? labelText.implicitHeight : 0)

    Rectangle {
        id: dot
        width: root.dotSize
        height: root.dotSize
        radius: root.dotSize / 2
        color: root.color
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
    }

    Text {
        id: labelText
        visible: root.showLabel && root.label.length > 0
        text: root.label
        color: root.color
        font.pixelSize: Theme.fontSmall
        anchors.left: dot.right
        anchors.leftMargin: 5
        anchors.verticalCenter: parent.verticalCenter
    }
}
