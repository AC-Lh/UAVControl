import QtQuick
import QtQuick.Controls
import "."

// 列表/面板空状态：标题说明现状，hint 给出下一步操作。
Item {
    id: root
    property string title: "暂无数据"
    property string hint: ""
    implicitHeight: 108

    Column {
        anchors.centerIn: parent
        width: Math.min(parent.width - 32, 420)
        spacing: 6

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.title
            color: Theme.textDim
            font.pixelSize: Theme.fontBody
            font.weight: Font.DemiBold
        }

        Text {
            visible: root.hint.length > 0
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.hint
            color: Theme.textMuted
            font.pixelSize: Theme.fontSmall
            lineHeight: 1.4
            wrapMode: Text.Wrap
        }
    }
}
