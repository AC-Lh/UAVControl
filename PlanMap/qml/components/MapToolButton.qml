import QtQuick 2.12
import QtQuick.Controls 2.12

// 地图工具按钮：叠在地图上的方形图标按钮。
// 抽出成组件是因为地图右上角要放一串（缩放、跟随、全屏、离线包…），
// 内联会把同样的样式重复多次。
//
// glyph 是单字符，语义不自明（"⌖""⤓"尤其如此）：toolTip 必填，
// 由调用方提供中文说明 —— 悬停即显，降低新用户学习成本。
Rectangle {
    id: root

    property string glyph: ""
    property string toolTip: ""
    // 热区缩放（B-2）：32px 在 1080P 鼠标场景够用，大屏（uiScale>1）随档
    // 放大保持与整体尺度一致；调用方传 root.uiScale
    property real toolScale: 1.0
    signal clicked()

    implicitWidth: Math.round(32 * toolScale)
    implicitHeight: Math.round(32 * toolScale)
    radius: Theme.radiusControl
    // 玻璃底：半透明深色 + 细描边。全透明底在地图影像上会糊掉看不出是按钮，
    // 全不透明又会打断地图的沉浸感 —— 角标类元素统一用 Theme.overlay。
    color: hover.pressed ? "#E60B1220"
         : hover.containsMouse ? "#E62B3A52"
         : Theme.overlay
    border.width: 1
    border.color: Theme.borderStrong
    Behavior on color { ColorAnimation { duration: 90 } }

    Text {
        anchors.centerIn: parent
        text: root.glyph
        font.pixelSize: 16
        color: Theme.textPrimary
    }

    ToolTip.visible: root.toolTip !== "" && hover.containsMouse
    ToolTip.delay: 400
    ToolTip.text: root.toolTip

    MouseArea {
        id: hover
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
