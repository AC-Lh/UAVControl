import QtQuick 2.12

// 虚拟摇杆盘（2026-11-28，GUIDED 自由飞行配套）
//
// 圆形触控区 + 可拖拽手柄，输出归一化 nx/ny ∈ [-1, 1]（上/右为正）。
//   左盘：垂直 = 油门（0..1000 映射在 main.qml 完成），水平 = 偏航
//   右盘：垂直 = 俯仰，水平 = 横滚
// 松手回中（springBack）：ArduCopter 悬停油门即中位，回中 = 停止输入，
// 比"保持杆量"安全；需要保持的场景由上层显式传 springBack: false。
// 圆形是功能语义形状（摇杆底盘），不走 Theme 圆角令牌——项目约定只允许
// 状态点/角标/摇杆盘这类功能语义圆形保留圆形设计。
Item {
    id: pad

    property string caption: ""
    property real nx: 0            // 水平输出 -1..1
    property real ny: 0            // 垂直输出 -1..1（上 = +1）
    property bool springBack: true
    // 交互开关（2026-11-30 遥控器接入）：遥控器接管期间摇杆盘只做回显，
    // 鼠标拖拽必须停用 —— 否则两源同时写 nx/ny，画面与下发值互相打架。
    property bool interactive: true
    // 配色可注入：地图叠层用固定暗玻璃组（overlayDark 系），不随主题翻转
    property color baseColor: Theme.fieldBg
    property color borderColor: Theme.borderStrong
    property color knobColor: Theme.accentDeep
    property color captionColor: Theme.textSecondary

    readonly property real knobRadius: Math.max(8, width / 12)
    readonly property real travel: width / 2 - knobRadius - 3

    implicitWidth: 120
    implicitHeight: 120

    Rectangle {
        id: base
        anchors.fill: parent
        radius: width / 2
        color: pad.baseColor
        border.width: 1
        border.color: pad.borderColor
    }

    // 十字参考线：中立位可视锚点
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width * 0.55; height: 1
        color: Theme.border
    }
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        width: 1; height: parent.height * 0.55
        color: Theme.border
    }

    Rectangle {
        id: knob
        width: pad.knobRadius * 2; height: width
        radius: width / 2
        x: pad.width / 2 - width / 2 + pad.nx * pad.travel
        y: pad.height / 2 - height / 2 - pad.ny * pad.travel
        color: pad.active ? Theme.accent : pad.knobColor
        border.width: 1
        border.color: pad.borderColor
    }

    readonly property bool active: mouse.pressed || (nx !== 0 || ny !== 0)

    Text {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.bottom
        anchors.topMargin: 2
        text: pad.caption
        font.pixelSize: Theme.fontCaption
        color: pad.captionColor
    }

    function setFromPoint(px, py) {
        var dx = px - width / 2
        var dy = py - height / 2
        var len = Math.sqrt(dx * dx + dy * dy)
        if (len > travel && len > 0) {
            dx = dx / len * travel
            dy = dy / len * travel
        }
        // 圆盘外沿留 5% 死区，避免贴边抖动
        nx = Math.max(-1, Math.min(1, dx / travel))
        ny = Math.max(-1, Math.min(1, -dy / travel))
        if (Math.abs(nx) < 0.05) nx = 0
        if (Math.abs(ny) < 0.05) ny = 0
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        enabled: pad.interactive
        preventStealing: true
        onPressed: pad.setFromPoint(mouse.x, mouse.y)
        onPositionChanged: if (pressed) pad.setFromPoint(mouse.x, mouse.y)
        onReleased: {
            if (pad.springBack) {
                pad.nx = 0
                pad.ny = 0
            }
        }
        onCanceled: {
            pad.nx = 0
            pad.ny = 0
        }
    }

    Accessible.role: Accessible.Slider
    Accessible.name: caption
}
