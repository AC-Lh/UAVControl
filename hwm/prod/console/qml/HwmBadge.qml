import QtQuick
import "."

// 统一状态徽标：色点 + 文本双编码 + 柔和底色胶囊，供节点状态与配置状态复用。
Rectangle {
    id: root
    property string text: ""
    property string tone: "muted" // success / warning / danger / accent / muted
    property bool showDot: true

    readonly property color fg: tone === "success" ? Theme.success
                                  : tone === "warning" ? Theme.warning
                                  : tone === "danger" ? Theme.danger
                                  : tone === "accent" ? Theme.accent
                                  : Theme.textMuted
    readonly property color bg: tone === "success" ? Theme.successSoft
                                  : tone === "warning" ? Theme.warningSoft
                                  : tone === "danger" ? Theme.dangerSoft
                                  : tone === "accent" ? Theme.accentSoft
                                  : Theme.rowAlt

    visible: text.length > 0
    implicitHeight: Theme.badgeHeight
    implicitWidth: badgeRow.implicitWidth + 16
    radius: Theme.radiusPill
    color: bg
    border.color: fg
    border.width: 1

    Row {
        id: badgeRow
        anchors.centerIn: parent
        spacing: 5

        Rectangle {
            visible: root.showDot
            width: 6
            height: 6
            radius: 3
            color: root.fg
            anchors.verticalCenter: parent.verticalCenter
        }

        Text {
            text: root.text
            color: root.fg
            font.pixelSize: Theme.fontSmall
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
        }
    }
}
