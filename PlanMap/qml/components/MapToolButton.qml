import QtQuick 2.12

// 地图工具按钮：叠在地图上的方形图标按钮。
// 抽出成组件是因为地图右上角要放一串（缩放、全屏…），内联会把同样的
// 四行样式重复多次 —— 和当初 ActionButton 收敛 ButtonStyle 是同一个理由。
Rectangle {
    id: root

    property string glyph: ""
    signal clicked()

    implicitWidth: 32
    implicitHeight: 32
    radius: 4
    // 半透明底 + 描边：#000000 全透明底在地图影像上会糊掉，看不出是个按钮。
    color: hover.containsMouse ? "#E61a1a2e" : "#CC000000"
    border.width: 1
    border.color: "#5a5a7a"

    Text {
        anchors.centerIn: parent
        text: root.glyph
        font.pixelSize: 16
        color: "#ECEFF1"
    }

    MouseArea {
        id: hover
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
