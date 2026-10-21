import QtQuick 2.12

// 竖直条形仪表（PFD 仪表簇的条形成员：油门 THR / 空速 ASPD / 升降速度 V/S）。
//
// 2026-10-21 二次统一（用户定稿：弃胶囊改矩形圆角，全行柱子同宽同色）：
//   · 轨道统一 28px 宽矩形圆角 4（与 ZoneBarGauge/高度带同一形态语言）；
//   · 填充统一 hudPrimary 白（V/S 双极也白，零线区分升降段；越限转警示橙）；
//   · 顶部等宽读数 + 底部短标 + 25% 分点刻度横线，全行同一节奏。
// 实现全声明式（Rectangle 绑定 + Behavior 120ms）——Canvas 逐帧重绘退役。
//
// 数据契约（与 main.qml 绑定、tst_mapqml 锚定一致）：
//   valid=false 必须显示"无数据"遮罩（不得把 0 冒充读数）。
//   value 映射到 [minValue, maxValue]；bipolar=true 时从零线向两侧填充
//   （升降率 ±10 m/s），否则从底部向上填充（油门/空速 0~100%）。
//   warning=true 时填充与读数转警示橙（判据由调用方给出，组件只管呈现）。
//   readout 由调用方格式化（"85%" / "+3.2"），组件不做数值换算。
Item {
    id: root

    property bool valid: true
    property real value: 0
    property real minValue: 0
    property real maxValue: 100
    property bool bipolar: false
    property string label: ""            // 盘面短标（THR/ASPD/V/S，航空仪表惯例）
    property string semanticName: label  // 读屏全名（中文，如"油门"）
    property string readout: "—"         // 顶部读数（调用方格式化）
    property bool warning: false
    property color fillColor: Theme.hudPrimary   // 常规填充色（V/S 传 hudCyan）

    implicitWidth: 44
    implicitHeight: 132

    // 显示值平滑（与姿态仪同一 120ms InOutQuad；遥测 100+ 包/秒直绘会抖。
    // 填充几何全部由 _dispValue 绑定推导，动画即几何过渡）
    property real _dispValue: valid ? value : 0
    Behavior on _dispValue { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

    readonly property real _frac: {
        var range = maxValue - minValue
        var f = range > 0 ? (_dispValue - minValue) / range : 0
        return Math.max(0, Math.min(1, f))
    }
    readonly property real _zeroFrac: {
        var range = maxValue - minValue
        var z = range > 0 ? (0 - minValue) / range : 0.5
        return Math.max(0, Math.min(1, z))
    }

    // 读屏可达（P1 惯例）：无效遮罩同样进语义层。
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? semanticName + " " + readout
        : semanticName + "：无数据"

    // 顶部读数（越限同转警示色，双重编码）
    Text {
        id: readoutText
        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
        text: root.valid ? root.readout : "—"
        font.pixelSize: Theme.fontGaugeReadout
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.warning ? Theme.hudWarning : Theme.hudPrimary
    }

    // 胶囊轨道（暗玻璃底 + 中性描边；内缩贴满中部）
    Rectangle {
        id: track
        anchors { top: readoutText.bottom; bottom: labelText.top; topMargin: Theme.spaceXS
                  bottomMargin: Theme.spaceXS; horizontalCenter: parent.horizontalCenter }
        width: 28
        radius: 4
        color: Theme.hudPanel
        border.width: 1
        border.color: Theme.hudBezel
        clip: true

        // 25% 分点刻度横线（端点/中线略长不区分——胶囊族统一低透明）
        Repeater {
            model: [0, 0.25, 0.5, 0.75, 1]
            Rectangle {
                x: 3; width: track.width - 6; height: 1
                y: track.height * (1 - modelData) - 0.5
                color: Theme.hudMinor
                opacity: 0.28
            }
        }

        // 填充条：单极从底起；双极从零线起（近零留 2px 可见）
        Rectangle {
            x: 2; width: track.width - 4
            radius: (track.width - 4) / 2
            color: root.warning ? Theme.hudWarning : root.fillColor
            readonly property real inner: track.height - 4
            y: root.bipolar
               ? 2 + inner * (1 - Math.max(root._frac, root._zeroFrac))
               : 2 + inner * (1 - root._frac)
            height: root.bipolar
                    ? Math.max(2, inner * Math.abs(root._frac - root._zeroFrac))
                    : Math.max(0, inner * root._frac)
        }

        // 双极零线（区分升降两段）
        Rectangle {
            visible: root.bipolar
            x: 1; width: track.width - 2; height: 1
            y: 2 + (track.height - 4) * (1 - root._zeroFrac)
            color: Theme.hudMinor
        }

        // 无效遮罩（测试锚定："无数据"字符串不得改动）。胶囊同形，
        // hudMask 固定暗玻璃——仪表族不随主题（浅色主题下白玻璃压暗盘
        // 的混搭教训，与姿态仪/罗盘同规则）
        Rectangle {
            anchors.fill: parent
            radius: track.radius
            color: Theme.hudMask
            visible: !root.valid
            Text {
                anchors.centerIn: parent
                text: "无数据"
                font.pixelSize: Theme.fontGaugeTick
                font.bold: true
                color: Theme.hudMaskText
            }
        }
    }

    // 底部短标
    Text {
        id: labelText
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        text: root.label
        font.pixelSize: Theme.fontGaugeTick
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: Theme.hudMinor
    }
}
