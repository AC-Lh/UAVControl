import QtQuick
import "."

// 任务管理器风格资源占用进度条：标签 + 百分比 + 圆角填充条（带阈值变色由外部决定）。
// 高度较小时单行紧凑展示，较高时标签居中、进度条贴近底部，避免留白失衡。
Rectangle {
    id: root

    property string label: ""
    property real ratio: 0            // 0~1，填充比例
    property string valueText: ""     // 右侧读数（外部格式化）
    property color fillColor: Theme.accent

    readonly property bool tall: height > 90

    implicitHeight: 44
    radius: Theme.radiusSm
    color: Theme.rowAlt
    border.color: Theme.lineSoft
    border.width: 1

    Text {
        x: 10
        y: root.tall ? Math.round((root.height - 26) / 2) : 7
        text: root.label
        color: Theme.textDim
        font.pixelSize: Theme.fontSmall
    }

    Text {
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: root.label.verticalCenter
        text: root.valueText
        color: root.valueText === "—" ? Theme.textMuted : Theme.text
        font.pixelSize: Theme.fontCardTitle
        font.bold: true
        font.family: Theme.fontMono
    }

    Rectangle {
        x: 10
        anchors.bottom: parent.bottom
        anchors.bottomMargin: root.tall ? 20 : 8
        width: parent.width - 20
        height: 7
        radius: 3
        color: Theme.surfaceAlt
        border.color: Theme.lineSoft
        border.width: 1

        Rectangle {
            width: Math.max(0, Math.min(1, root.ratio)) * (parent.width - 2)
            height: parent.height - 2
            x: 1
            y: 1
            radius: 2
            color: root.fillColor
            Behavior on width { NumberAnimation { duration: Theme.motionFast } }
            Behavior on color { ColorAnimation { duration: Theme.motionFast } }
        }
    }
}
