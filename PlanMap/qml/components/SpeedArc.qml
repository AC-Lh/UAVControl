import QtQuick 2.12

// 地速半圆表（2026-11-06 仪表语义形态派：速度=指针扫过半圆表盘）。
//
// 为什么不是环：视频左列原先"相对高度/地速"两个同款 3/4 圆环并排，
// 语义完全不同却同形。速度类量的行业天然形态是半圆速度表——指针从
// 左端 0 扫到右端满量程，弧只在 180°，与 3/4 环（缺口朝下 + 轴帽 +
// 端点亮珠 + 刻度数字环绕）的轮廓差异一眼可辨。
//
// 形态：上半圆弧带（轨道 + 进度，复用 ring.frag：uStart 0.75、span 0.5）
// + 弧外主刻度线/数字（0/10/20/30）+ 圆心细针 + 小轴帽；读数固定在
// 弧下底部（不进入指针行程，不重演"针穿读数"）。
// 无效态：指针/轴帽隐藏、读数 "—"、顶部注记转"等待数据"，弧与刻度
// 骨架照常；Accessible 同源报告。
Item {
    id: root

    property real value: 0             // 当前地速（几何判据）
    property bool valid: false
    property real maxValue: 30         // 量程上限
    property real tickInterval: 10     // 主刻度间隔
    property string readout: "—"
    property string unit: "m/s"
    property string title: "地速"
    property string semanticName: "地速"
    property color arcColor: Theme.warning
    property bool showHeader: true  // 顶部注记；false 时交给外层标题行显示

    implicitWidth: 144
    implicitHeight: 130

    // ---- 几何：圆心贴底部读数区上缘，半径取宽/高较小者；宽度侧留 18px
    // 给两端的刻度数字（0/30 不压弧端）----
    readonly property real _readoutH: Theme.fontRingValue + 8
    // 顶部注记预留高度：注记显示时（showHeader）留出一个注记字高，
    // 否则矮表/大字号档弧顶与文字重叠；注记移出（false）后仅留最小空隙。
    readonly property real _topH: root.showHeader ? Theme.fontGaugeTick + 8 : 4
    readonly property real _R: Math.max(20, Math.min(width / 2 - 18, height - _readoutH - _topH))
    readonly property real _cx: width / 2
    readonly property real _cy: height - _readoutH
    readonly property int _steps: Math.max(1, Math.round(maxValue / tickInterval))
    readonly property real _ratio: valid ? Math.max(0, Math.min(1, value / maxValue)) : 0
    // 半圆参数角（0=12 点顶顺时针）：左端 0.75 → 顶 1.0/0.0 → 右端 0.25
    readonly property real _needleDeg: 270 + 180 * _ratio

    // 刻度数字中心（极坐标，贴弧外）；Text 内再减自身宽高并夹到表宽内
    //（数字比刻度线宽，两端不夹会溢出列宽）
    function numCenterX(deg) {
        return _cx + Math.sin(deg * Math.PI / 180) * (_R + 14)
    }
    function numCenterY(deg) {
        return _cy - Math.cos(deg * Math.PI / 180) * (_R + 14)
    }
    function fmtTick(v) {
        return Math.abs(v - Math.round(v)) < 1e-6 ? Math.round(v).toString()
                                                  : v.toFixed(1)
    }

    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? semanticName + "：" + readout + (unit !== "" ? " " + unit : "")
        : semanticName + "：等待数据"

    // ---- 顶部注记：标题 + 单位；无效态在单位位报"等待数据"（单份提示）----
    Text {
        visible: root.showHeader
        anchors.horizontalCenter: parent.horizontalCenter
        y: 0
        text: root.title + (root.unit !== "" ? " · " + root.unit : "")
              + (root.valid ? "" : " · 等待数据")
        font.pixelSize: Theme.fontGaugeTick
        color: Theme.gaugeTickSec
    }

    // ---- 半圆弧带（轨道 + 进度，GPU 只改 uniform）----
    ShaderEffect {
        anchors.fill: parent
        property real percent: root._ratio
        property color arcColor: root.arcColor
        property color trackColor: Theme.gaugeRing
        property real ringWidth: 0.075
        property real span: 0.5
        property real uStart: 0.75
        property point uCenter: Qt.point(root._cx / width, root._cy / height)
        property size uSizePx: Qt.size(width, height)
        property real uRingR: root._R
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }

    // ---- 主刻度线：旋转 Item（中心即圆心），线钉在本地 12 点方向 ----
    Repeater {
        model: root._steps + 1

        Item {
            x: root._cx - root._R
            y: root._cy - root._R
            width: root._R * 2
            height: root._R * 2
            rotation: 270 + 180 * (index / root._steps)

            Rectangle {
                x: parent.width / 2 - 0.75
                y: parent.height / 2 - (root._R + 9)
                width: 1.5
                height: 6
                color: Theme.gaugeTickSec
            }
        }
    }
    // ---- 刻度数字：极坐标定位在旋转子树外（旋转子树内会倒置）----
    Repeater {
        model: root._steps + 1

        Text {
            readonly property real deg: 270 + 180 * (index / root._steps)
            x: Math.max(2, Math.min(root.width - width - 2,
                                    root.numCenterX(deg) - width / 2))
            y: root.numCenterY(deg) - height / 2
            text: root.fmtTick(root.tickInterval * index)
            font.pixelSize: Theme.fontGaugeTick
            font.family: Theme.fontFamilyMono
            color: Theme.gaugeTickSec
        }
    }

    // ---- 细针（圆心出发，长 R-12 不触弧带；轴帽单独画）----
    Item {
        x: root._cx
        y: root._cy
        width: 0; height: 0
        rotation: root._needleDeg
        visible: root.valid

        Rectangle {
            x: -1
            y: -(root._R - 12)
            width: 2
            height: root._R - 12
            color: root.arcColor
        }
    }
    // 小轴帽（8px，比 RingGauge 的 12px 轴帽收一档——半圆表针短，重帽压针）
    Rectangle {
        visible: root.valid
        x: root._cx - 4
        y: root._cy - 4
        width: 8; height: 8; radius: 4
        color: Theme.gaugePanel
        border.width: 1.5
        border.color: root.arcColor
    }
    Rectangle {
        visible: root.valid
        x: root._cx - 1.5
        y: root._cy - 1.5
        width: 3; height: 3; radius: 1.5
        color: root.arcColor
    }

    // ---- 底部读数（弧下游离区，指针行程外）----
    Text {
        anchors.horizontalCenter: parent.horizontalCenter
        y: root._cy + 2
        text: root.valid ? root.readout : "—"
        font.pixelSize: Theme.fontRingValue
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.valid ? Theme.textPrimary : Theme.gaugeTickSec
    }
}
