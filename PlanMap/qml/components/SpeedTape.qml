import QtQuick 2.12

// 垂直地速带（2026-10-21 新增，用户定稿）：真 PFD "速度带-ADI-高度带"
// 构成的左带——与 AltitudeTape 同构的卷动刻度带（刻度向下增大、向上
// 减小的航空惯例：数值向上增长），窗 ±10 m/s，主刻度 5 m/s。
//
// 全声明式矢量：Repeater 21 项（1 m/s 一格）y 绑定 _dispSpd，遥测只改
// 一个属性，GPU 合成零 CPU 光栅；显示值 120ms InOutQuad 平滑（与高度带
// 同惯例）。绘制与 PFD 暗盘族同语言（hudPanel/hudBezel/hudPrimary/
// hudMinor + 固定青锚点），与高度带左右呼应。
//
// 数据契约：valid=false 显示 "GND --" 遮罩，不拿 0 伪装读数（与高度带
// ALT -- 同铁律）。groundSpeed 由调用方以 navigationValid 门控传入。
Item {
    id: root
    implicitWidth: 54
    implicitHeight: 198

    property real groundSpeed: 0         // m/s
    property bool valid: false
    property real windowMs: 10           // 可视窗 ±10 m/s
    readonly property int majorStep: 5   // 主刻度 5 m/s（窗内 5 条）

    property real _dispSpd: valid ? groundSpeed : 0
    Behavior on _dispSpd { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

    readonly property real _pxPerV: height / (2 * windowMs)

    // 刻度边缘淡出（2026-10-22 参考件细节）：离中心越远越淡，替代遮罩层
    //（纯声明式：每个刻度项按自身距中心距离算 opacity，零额外图元）
    function _edgeFade(yc) {
        var half = height / 2
        var d = Math.abs(yc - half) / Math.max(1, half - 20)
        return Math.max(0.15, 1 - d * d)
    }

    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? "地速 " + groundSpeed.toFixed(1) + " 米每秒"
        : "地速：无数据"

    Rectangle {
        anchors.fill: parent
        radius: 6
        color: Theme.hudPanel
        border.width: 1
        border.color: Theme.hudBezel
        clip: true

        // 刻度：1 m/s 一格（右缘短线），majorStep 主刻度带数字。
        // v 从 ceil(spd-10) 起 21 项，覆盖 [spd-10, spd+10] 整窗
        Repeater {
            model: 21

            Item {
                readonly property int v: Math.ceil(root._dispSpd - root.windowMs) + index
                readonly property bool major: v % root.majorStep === 0
                readonly property real yC: root.height / 2 - (v - root._dispSpd) * root._pxPerV
                width: root.width
                y: 0
                // 边缘淡出（与刻度自身的主/次档透明度相乘）
                opacity: root._edgeFade(yC)

                Rectangle {
                    x: parent.width - (parent.major ? 14 : 7)
                    y: parent.yC - 0.5
                    width: parent.major ? 14 : 7
                    height: 1
                    color: parent.major ? Theme.hudPrimary : Theme.hudMinor
                    opacity: parent.major ? 1.0 : 0.8
                }
                Text {
                    visible: parent.major
                    x: 4
                    y: parent.yC - height / 2
                    text: parent.v
                    font.pixelSize: Theme.fontGaugeTick
                    font.family: Theme.fontFamilyMono
                    color: Theme.hudMinor
                }
            }
        }

        // 中央指针：固定青横线（当前地速位置）；三角指针改挂读数框右缘
        //（2026-10-22 参考件：指针属于读数框，不再挂盘缘——同屏双三角重复）
        Rectangle {
            anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
            height: 2
            color: Theme.hudCyan
        }

        // 顶部标签（盖住流入刻度）
        Rectangle {
            anchors { top: parent.top; left: parent.left; right: parent.right }
            height: 14
            color: Theme.hudPanel
            Text {
                anchors.centerIn: parent
                text: "GND"
                font.pixelSize: Theme.fontGaugeTick
                font.bold: true
                font.family: Theme.fontFamilyMono
                color: Theme.hudMinor
            }
        }

        // 无效态：不画刻度只画 GND --（不拿 0 伪装静止）
        Column {
            anchors.centerIn: parent
            visible: !root.valid
            spacing: Theme.spaceTight
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "GND"
                font.pixelSize: Theme.fontGaugeTick
                font.family: Theme.fontFamilyMono
                color: Theme.hudMinor
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "--"
                font.pixelSize: Theme.fontGaugeTick
                font.family: Theme.fontFamilyMono
                color: Theme.hudMinor
            }
        }
    }

    // 中央读数框（与高度带读数窗同语言）。宽度铺满盘内（留 2px 边），
    // 右缘三角指向刻度——参考件的"读数框指针"（窄盘放不下框外三角，
    // 收进框内右缘，文字随之中偏左 4px）
    Rectangle {
        anchors.centerIn: parent
        width: parent.width - 4; height: 20
        radius: 4
        color: Theme.hudPanel
        border.width: 1
        border.color: root.valid ? Theme.hudCyan : Theme.hudBezel

        Text {
            anchors.centerIn: parent
            anchors.horizontalCenterOffset: -4
            text: root.valid ? root.groundSpeed.toFixed(1) : "--"
            font.pixelSize: Theme.fontGaugeReadout; font.bold: true; font.family: Theme.fontFamilyMono
            color: root.valid ? Theme.hudPrimary : Theme.hudMinor
        }
        Text {
            anchors { right: parent.right; rightMargin: 2; verticalCenter: parent.verticalCenter }
            text: "▶"
            font.pixelSize: Theme.fontGaugeTick
            font.family: Theme.fontFamilyMono
            color: root.valid ? Theme.hudCyan : Theme.hudMinor
        }
    }
}
