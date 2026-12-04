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
    // 激活态（checkable 开关：跟随机头/测距等持续性模式）：亮蓝描边 +
    // 加深玻璃底，与 hover/press 三态并列
    property bool checked: false
    signal clicked()

    implicitWidth: Math.round(32 * toolScale)
    implicitHeight: Math.round(32 * toolScale)
    radius: Theme.radiusControl
    // 玻璃底：半透明深色 + 细描边。全透明底在地图影像上会糊掉看不出是按钮，
    // 全不透明又会打断地图的沉浸感 —— 角标类元素统一用 Theme.overlayDark。
    // 固定暗玻璃组（不随 UI 主题翻转）：按钮压在任意亮暗的地图影像上，
    // 浅色主题下翻成白玻璃会在亮影像上消失 —— 地图叠层跟随影像而非 UI。
    color: hover.pressed ? Theme.overlayBtnPressed
         : hover.containsMouse ? Theme.overlayBtnHover
         : root.checked ? Theme.overlayBtnChecked
         : Theme.overlayDark
    // 键盘可达（C2/WCAG 2.1.1 + 2.4.7）：glyph（"⌖""⤓"）对键盘/读屏用户
    // 不自明 —— Tab 进入 + 回车/空格触发 + 焦点环，Accessible.name 用 toolTip 中文说明。
    // 禁用态（如跟随按钮无位置数据）由 Item.enabled 统一拦截鼠标与按键。
    activeFocusOnTab: true
    border.width: activeFocus ? 2 : 1
    border.color: activeFocus ? Theme.mapRoute
                : root.checked ? Theme.mapRoute : Theme.overlayBorder
    Keys.onReturnPressed: root.clicked()
    Keys.onEnterPressed: root.clicked()
    Keys.onSpacePressed: root.clicked()
    Accessible.role: Accessible.Button
    Accessible.name: root.toolTip
    Accessible.onPressAction: root.clicked()
    Behavior on color { ColorAnimation { duration: 90 } }

    Text {
        anchors.centerIn: parent
        text: root.glyph
        // 字形随热区一起缩放（W1）：toolScale 由调用方传 root.uiScale，
        // 32px 按钮配 16px 字形、44px 配 ~22px，视觉比例保持一致
        font.pixelSize: Math.round(16 * toolScale)
        color: Theme.overlayForeground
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
