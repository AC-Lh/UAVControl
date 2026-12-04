import QtQuick 2.12

// Home 距离横向标尺（2026-11-06 仪表语义形态派：距离=横向里程尺）。
//
// 为什么不是环：原视频右列"电池余量/Home 距离"两个同款 3/4 圆环并排。
// 距离是"沿一条线走了多远"的量，横向刻度尺 + 游标最贴直觉：左端 H
// 固定在家，游标随距离右移，已行段低透明着色——一眼读出"离家多远"。
// 与 RingGauge 的圆周刻度、与电池分段环的灯段语言均不同形。
//
// 返航方位不放本表：方位由地图 Home 标记与 PFD 行罗盘承载（同源数据
// 同屏去重铁律），本表只回答"多远"。
//
// 契约：valid=false 时游标/已行段隐藏、读数 "—"，刻度骨架照常；
// Accessible 报"等待数据"。
Item {
    id: root

    property real distance: 0          // 当前距离（米，几何判据）
    property bool valid: false
    property real maxDistance: 5000
    property real tickInterval: 2500
    property string readout: "—"       // 调用方格式化读数（fmtDistance）
    property string title: "Home 距离"
    property string semanticName: "Home 距离"

    implicitWidth: 144
    implicitHeight: 120

    readonly property real _x0: 8
    readonly property real _x1: width - 8
    readonly property real _barY: height - 22
    readonly property int _steps: Math.max(1, Math.round(maxDistance / tickInterval))
    readonly property real _ratio: valid
        ? Math.max(0, Math.min(1, distance / Math.max(1, maxDistance))) : 0
    readonly property real _cursorX: _x0 + (_x1 - _x0) * _ratio

    function tickX(index) { return _x0 + (_x1 - _x0) * index / _steps }
    // 刻度数字：≥1000 缩写 k（5000 → "5k"，2500 → "2.5k"）
    function fmtTick(v) {
        if (v >= 1000) {
            var k = v / 1000
            return (Math.abs(k - Math.round(k)) < 1e-6 ? Math.round(k).toString()
                                                       : k.toFixed(1)) + "k"
        }
        return Math.round(v).toString()
    }

    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? semanticName + "：" + Math.round(distance) + " 米"
        : semanticName + "：等待数据"

    // ---- 标题 + 读数（左上）----
    Text {
        text: root.title
        x: 4; y: 0
        font.pixelSize: Theme.fontGaugeTick
        color: Theme.gaugeTickSec
    }
    Text {
        x: 4; y: 16
        text: root.valid ? root.readout : "—"
        font.pixelSize: Theme.fontRingValue
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.valid ? Theme.gaugeTickPri : Theme.gaugeTickSec
    }

    // ---- 尺身：轨道 + 已行段 ----
    Rectangle {
        x: root._x0
        y: root._barY
        width: root._x1 - root._x0
        height: 1
        color: Qt.rgba(Theme.gaugeRing.r, Theme.gaugeRing.g,
                       Theme.gaugeRing.b, 0.35)
    }
    Rectangle {
        visible: root.valid
        x: root._x0
        y: root._barY - 1
        width: Math.max(0, root._cursorX - root._x0)
        height: 2
        color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.75)
    }

    // ---- 主刻度线 + 数字（0/2.5k/5k；两端数字贴边对齐防溢出）----
    Repeater {
        model: root._steps + 1

        Item {
            Rectangle {
                x: Math.round(root.tickX(index))
                y: root._barY - 3
                width: 1
                height: 6
                color: Theme.gaugeTickSec
            }
            Text {
                x: index === 0 ? root._x0
                   : index === root._steps ? root._x1 - width
                   : Math.round(root.tickX(index)) - width / 2
                y: root._barY + 6
                text: root.fmtTick(root.tickInterval * index)
                font.pixelSize: Theme.fontGaugeTick
                font.family: Theme.fontFamilyMono
                color: Theme.gaugeTickSec
            }
        }
    }

    // ---- 左端 H 标记（固定"家在尺的左端"；与游标三角同区，接近 0 时叠放可接受）----
    Text {
        x: 4
        y: root._barY - 16
        text: "H"
        font.pixelSize: Theme.fontGaugeTick
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: Theme.gaugeTickPri
    }

    // ---- 游标：竖线 + 顶部小三角 ----
    Rectangle {
        visible: root.valid
        x: Math.round(root._cursorX) - 1
        y: root._barY - 5
        width: 2
        height: 10
        color: Theme.accent
    }
    Text {
        visible: root.valid
        x: Math.round(root._cursorX) - width / 2
        y: root._barY - 16
        text: "▼"
        font.pixelSize: Theme.fontGaugeTick
        font.family: Theme.fontFamilyMono
        color: Theme.accent
    }
}
