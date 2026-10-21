import QtQuick 2.12

// 航向罗盘（航空电子 HSI 风格，2026-10-21 去Canvas → 全声明式矢量）。
//
// 形态（沿用"表盘固定 + 中心指针独立旋转"双层结构）：
//   · 静态层：纯色近黑盘面（Rectangle 圆）、固定刻度盘（Repeater 36 项
//     每 10° 一刻度，30° 倍数主刻度带 N/E/S/W 与十位数标签）、北向三角、
//     中性外环——全部 Item/Rectangle/Text 声明，加载一次零重绘；
//   · 动态层：中心航向指针随 heading 旋转（Item rotation + 300ms OutCubic
//     最短角差解缠）、返航（白环）/航点（青三角）方位标记（极坐标绑定）、
//     金色机头基准、读数窗——遥测只改变换属性，GPU 合成零 CPU 光栅。
//
// 去装饰化（P3 沿革）：纯色近黑盘面、白/灰刻度、零发光——发光在强光
// 野外的可读性反而更差。
//
// 业务契约（与 main.qml 绑定、tst_mapqml 锚定一致）：
//   valid=false 不是"航向未知读数"，必须显示"无航向数据"遮罩。
//   homeBearing（返航方位）/ waypointBearing（航点方位）用绝对方位角，
//   -1 = 无数据（对应标记隐藏）——这两个"该往哪转"的标记必须保留。
Item {
    id: root

    property real heading: 0
    property real homeBearing: -1
    property real waypointBearing: -1
    property bool valid: true

    implicitWidth: 106
    implicitHeight: 106

    // 色板统一走 Theme 单例（视觉体系单一真相）
    readonly property color cPrimary:   Theme.hudPrimary
    readonly property color cGold:      Theme.hudGold
    readonly property color cMinorTick: Theme.hudMinor

    // 解缠显示值：359°↔0° 交界取最短角差，指针不反向扫大半圈；
    // 300ms OutCubic（规范 300~500ms，起步即满速、低滞后）。
    property real _dispHeading: 0
    Behavior on _dispHeading { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }

    // 几何单一来源（原 geo 缓存的声明式等价）：R=盘半径，其余按比例绑定
    readonly property real _R: Math.min(width, height) / 2 - 2
    readonly property real _cx: width / 2
    readonly property real _cy: height / 2

    // 读屏可达（P1 评审修复）：返航/航点方位是罗盘独有的判读信息，
    // invalid 遮罩（"无航向数据"）同样不可达，一并进入语义层。
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? "航向罗盘：航向 " + Math.round(heading) + " 度"
          + (homeBearing >= 0 ? "，返航方位 " + Math.round(homeBearing) + " 度" : "")
          + (waypointBearing >= 0 ? "，航点方位 " + Math.round(waypointBearing) + " 度" : "")
        : "航向罗盘：无航向数据"

    Component.onCompleted: _dispHeading = heading
    onHeadingChanged: {
        if (!valid) return
        var d = ((heading - _dispHeading + 540) % 360) - 180
        _dispHeading = ((_dispHeading + d) % 360 + 360) % 360
    }
    onValidChanged: if (valid) _dispHeading = heading

    // 固定刻度模型：每 10° 一项，30° 倍数主刻度带标签（N/E/S/W 或十位数）
    readonly property var cardMarks: {
        var a = []
        var cardinal = { 0: "N", 90: "E", 180: "S", 270: "W" }
        for (var d = 0; d < 360; d += 10) {
            var isMajor = d % 30 === 0
            a.push({
                deg: d, major: isMajor,
                label: isMajor ? (cardinal[d] !== undefined ? cardinal[d] : String(d / 10)) : ""
            })
        }
        return a
    }

    // 盘面（纯色近黑圆 + 外环，真实 HSI 惯例）。invalid 态同样画完整盘面
    //（刻度/标签/北三角），由上层遮罩 + "无航向数据"文字表达状态——
    // 指针与读数窗按 valid 隐藏，不伪装读数。
    Rectangle {
        anchors.centerIn: parent
        width: root._R * 2 + 2
        height: width
        radius: width / 2
        color: Theme.hudPanel
        border.width: 2
        border.color: Theme.gaugeRing
    }

    // ---- 固定刻度盘（不随 heading 旋转，零动画零重绘）----
    // 每项一个满幅 Item 绕盘心旋转（transformOrigin: Item.Center），
    // 刻度线钉在项内正上方——旋转后精确落在刻度圆 (R*0.96) 上。
    Repeater {
        model: root.cardMarks

        Item {
            anchors.fill: parent
            rotation: modelData.deg
            readonly property bool major: modelData.major
            // 极坐标标签（航空约定 0° 在正上方）
            readonly property real rad: (modelData.deg - 90) * Math.PI / 180

            Rectangle {
                x: root._cx - (parent.major ? 0.75 : 0.5)
                y: root._cy - root._R * 0.96
                width: parent.major ? 1.5 : 1
                height: parent.major ? root._R * 0.13 : root._R * 0.06
                color: parent.major ? root.cPrimary : root.cMinorTick
            }
            Text {
                visible: parent.major
                text: modelData.label
                x: root._cx + Math.cos(parent.rad) * root._R * 0.72 - width / 2
                y: root._cy + Math.sin(parent.rad) * root._R * 0.72 - height / 2
                font.pixelSize: Math.max(Theme.fontGaugeReadout, Math.round(root._R * (parent.major && modelData.label.length === 1 && isNaN(modelData.label) ? 0.105 : 0.085)))
                font.bold: parent.major && modelData.label.length === 1 && isNaN(modelData.label)
                font.family: Theme.fontFamilyMono
                color: parent.major && modelData.label.length === 1 && isNaN(modelData.label)
                       ? root.cPrimary : root.cMinorTick
            }
        }
    }

    // 北向三角：盘面 0° 处（盘固定 → 恒在正上方）
    Text {
        anchors.horizontalCenter: parent.horizontalCenter
        y: root._cy - root._R * 0.92 - 2
        text: "▲"
        font.pixelSize: Theme.fontGaugeTick
        color: root.cPrimary
    }

    // ---- 方位标记（绝对方位，固定盘面位置；极坐标绑定）----
    // homeBearing：空心白环（返航）
    Rectangle {
        visible: root.homeBearing >= 0
        width: root._R * 0.14; height: width
        radius: width / 2
        color: "transparent"
        border.width: 2
        border.color: root.cPrimary
        x: root._cx + Math.cos((root.homeBearing - 90) * Math.PI / 180) * root._R * 0.62 - width / 2
        y: root._cy + Math.sin((root.homeBearing - 90) * Math.PI / 180) * root._R * 0.62 - height / 2
    }
    // waypointBearing：实心青三角（与地图航线同色——mapRoute 固定亮青是
    // 信息编码而非装饰；字形旋转即指向方位）
    Text {
        visible: root.waypointBearing >= 0
        text: "▲"
        font.pixelSize: Math.max(Theme.fontGaugeReadout, Math.round(root._R * 0.24))
        color: Theme.mapRoute
        rotation: root.waypointBearing
        x: root._cx + Math.cos((root.waypointBearing - 90) * Math.PI / 180) * root._R * 0.80 - width / 2
        y: root._cy + Math.sin((root.waypointBearing - 90) * Math.PI / 180) * root._R * 0.80 - height / 2
    }

    // ---- 中心航向指针：随 _dispHeading 平滑旋转的独立层 ----
    Item {
        anchors.fill: parent
        rotation: root._dispHeading   // 0°→指上(N)，顺时针增大
        visible: root.valid

        // 主针（亮灰白细长杆，尖端指向航向方位，不触及标签环 R*0.72）
        Rectangle {
            x: root._cx - 2
            y: root._cy - root._R * 0.58
            width: 4; height: root._R * 0.50
            radius: 2
            color: root.cPrimary
        }
        // 尾针（中灰短尾，便于辨认指向）
        Rectangle {
            x: root._cx - 1.5
            y: root._cy
            width: 3; height: root._R * 0.22
            radius: 1.5
            color: root.cMinorTick
        }
    }

    // 中心轴帽（金色小圆点，压住针根交界；不随指针旋转）
    Rectangle {
        anchors.centerIn: parent
        width: 7; height: 7
        radius: 3.5
        color: root.cGold
        visible: root.valid
    }

    // ---- 顶部固定航向指示箭头（金色机头基准，不随指针旋转）----
    Text {
        visible: root.valid
        anchors.horizontalCenter: parent.horizontalCenter
        y: root._cy - root._R * 0.99
        text: "▼"
        font.pixelSize: Math.max(Theme.fontGaugeReadout, Math.round(root._R * 0.20))
        color: root.cGold
    }

    // ---- 中心航向读数窗（等宽字体，实时数值；盖住指针根部）----
    // 纯黑底 + 中性描边 + 白字（真实 HSI 读数窗惯例，无发光无玻璃）。
    Rectangle {
        visible: root.valid
        anchors.centerIn: parent
        width: root._R * 0.52 + 8
        height: root._R * 0.20 + 4
        radius: 3
        color: Theme.hudPanel
        border.width: 1
        border.color: Theme.hudBezel

        Column {
            anchors.centerIn: parent
            spacing: 0
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "HDG"
                font.pixelSize: Math.max(Theme.fontGaugeTick, Math.round(root._R * 0.10))
                font.family: Theme.fontFamilyMono
                color: root.cMinorTick
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: Math.round(((root._dispHeading % 360) + 360) % 360).toString().padStart(3, "0") + "\u00B0"
                font.pixelSize: Math.max(Theme.fontGaugeReadout, Math.round(root._R * 0.16))
                font.bold: true
                font.family: Theme.fontFamilyMono
                color: root.cPrimary
            }
        }
    }

    // 无效遮罩（测试锚定："无航向数据"字符串不得改动）。
    // 用 hudMask 固定暗玻璃：仪表球本身不随主题，遮罩跟着翻会在浅色
    // 主题下变成白玻璃压暗盘的怪异混搭。
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: Theme.hudMask
        visible: !root.valid
        Text {
            anchors.centerIn: parent
            text: "无航向数据"
            font.pixelSize: Theme.fontGaugeTick
            font.bold: true
            color: Theme.hudMaskText
        }
    }
}
