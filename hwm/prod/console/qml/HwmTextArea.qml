import QtQuick
import QtQuick.Controls.Basic
import "."

// 多行等宽文本编辑区：内置滚动，用于配置文件内容编辑，接入主题令牌与焦点边框。
Item {
    id: root

    property alias text: edit.text
    property alias placeholderText: edit.placeholderText
    property alias readOnly: edit.readOnly
    property alias cursorPosition: edit.cursorPosition

    implicitHeight: 160

    Rectangle {
        anchors.fill: parent
        color: Theme.rowAlt
        radius: Theme.radiusSm
        border.color: edit.activeFocus ? Theme.accent : Theme.controlBorder
        border.width: edit.activeFocus ? 2 : 1

        ScrollView {
            anchors.fill: parent
            anchors.margins: 2
            clip: true
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            TextArea {
                id: edit
                width: parent.width
                color: Theme.text
                placeholderTextColor: Theme.textMuted
                selectionColor: Theme.accentSoft
                selectedTextColor: Theme.text
                font.family: Theme.fontMono
                font.pixelSize: Theme.fontBody
                selectByMouse: true
                wrapMode: TextEdit.Wrap
                leftPadding: 8
                rightPadding: 8
                topPadding: 6
                bottomPadding: 6
                background: null
                Accessible.name: "配置文件内容"
            }
        }
    }
}
