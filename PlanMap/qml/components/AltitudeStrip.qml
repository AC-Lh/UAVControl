import QtQuick 2.12

// 相对高度竖向标尺（2026-11-06 仪表语义形态派：高度=垂直位置，
// 与视频区其余三个指标按数据语义各配专属形态，替代原"万能 3/4 圆环"）。
//
// 为什么不是环：原视频区左右两列并排 4 个同款 3/4 圆环（相对高度/地速/
// 电池余量/Home 距离），四种语义同一形态，扫读时先认形状再认读数，
// 同屏视觉噪声大。高度是"垂直位置"量，竖向量程柱 + 水平指针线最贴直觉；
// 与 DronePFD 内建 MSL 滚动高度带的区别：本表量程固定 0~max，数值不随
// 带滚动、指针线水平，柱状填充表达"已爬升多少"。
//
// 形态：左侧固定读数（大数字 + 单位），右侧竖直量程柱（轨道 + 已达高度
// 填充）+ 主刻度线/数字（0/30/60/90/120）+ 水平指针线（通透全宽，
// 止于刻度尺右缘不进读数区）；0m 地面基准线更亮一档。
// 无效态：柱填充/指针线隐藏、读数 "—"，刻度骨架照常、Accessible 报
// "等待数据"（不伪装高度）。
Item {
    id: root

    property real value: 0             // 当前相对高度（几何判据）
    property bool valid: false
    property real maxAltitude: 120     // 量程上限
    property string readout: "—"       // 调用方格式化读数（"42.5"/"—"）
    property string unit: "m"
    property string title: "相对高度"
    property string semanticName: "相对高度"

    implicitWidth: 144
    implicitHeight: 120

    // ---- 几何（比例化 + 可读下限；列宽 160 内余地）----
    readonly property real _titleH: Math.max(Theme.fontGaugeTick + 2, 14)
    readonly property real _yTop: _titleH + 4
    readonly property real _yBot: height - 10
    readonly property real _barW: Math.max(10, Math.round(width * 0.10))
    readonly property real _barX: width - _barW - 34
    readonly property real _tickOut: width - 24        // 刻度线外端（数字区左缘）
    readonly property real _tickLen: Math.max(6, Math.round(width * 0.055))
    readonly property real _numX: width - 22
    // 指针线止于刻度线外端，起点让出左侧读数区（不压大数字）
    readonly property real _needleX0: Math.max(4, _barX - 24)
    // 刻度数字降级：矮行只留 0/中/满三档，5 档会挤成一条灰带
    readonly property bool _showAllTicks: height >= 118

    function yOf(v) {
        var f = Math.max(0, Math.min(1, v / Math.max(1, maxAltitude)))
        return _yBot - (_yBot - _yTop) * f
    }

    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? semanticName + "：" + readout + (unit !== "" ? " " + unit : "")
        : semanticName + "：等待数据"

    // ---- 标题 ----
    Text {
        text: root.title
        x: 4; y: 0
        font.pixelSize: Theme.fontGaugeTick
        color: Theme.gaugeTickSec
    }

    // ---- 固定读数（左侧，垂直居中；不与指针线水平重叠）----
    Text {
        id: readoutText
        x: 4
        y: Math.round(root._yTop + (root._yBot - root._yTop) / 2 - height / 2)
        text: root.valid ? root.readout : "—"
        font.pixelSize: Theme.fontRingValue
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.valid ? Theme.gaugeTickPri : Theme.gaugeTickSec
    }
    Text {
        x: 4
        y: readoutText.y + readoutText.height + 1
        text: root.valid ? root.unit : "等待数据"
        font.pixelSize: Theme.fontGaugeTick
        font.family: Theme.fontFamilyMono
        color: Theme.gaugeTickSec
    }

    // ---- 竖直量程柱：轨道（下陷暗轨）+ 已达高度填充 ----
    Rectangle {
        x: root._barX
        y: root._yTop
        width: root._barW
        height: root._yBot - root._yTop
        radius: Math.min(width / 2, 4)
        // 轨道走仪表外圈令牌的低透明档：暗盘上可见但不抢填充
        color: Qt.rgba(Theme.gaugeRing.r, Theme.gaugeRing.g,
                       Theme.gaugeRing.b, 0.30)
        border.width: 1
        border.color: Theme.gaugeBezel
    }
    Rectangle {
        x: root._barX
        y: Math.round(root.yOf(root.value))
        width: root._barW
        height: Math.max(0, root._yBot - y)
        radius: Math.min(width / 2, 4)
        visible: root.valid
        color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.82)
    }

    // ---- 主刻度线 + 数字（骨架常显；矮行降级为 3 档）----
    Repeater {
        model: 5

        Item {
            readonly property real tickValue: root.maxAltitude * index / 4
            readonly property real ty: Math.round(root.yOf(tickValue))

            Rectangle {
                x: root._tickOut - root._tickLen
                y: parent.ty
                width: root._tickLen
                height: 1
                color: index === 0 ? Theme.gaugeTickPri : Theme.gaugeTickSec
            }
            Text {
                visible: root._showAllTicks || index === 0 || index === 2 || index === 4
                x: root._numX
                y: parent.ty - height / 2
                text: root.maxAltitude * index / 4
                font.pixelSize: Theme.fontGaugeTick
                font.family: Theme.fontFamilyMono
                color: Theme.gaugeTickSec
            }
        }
    }

    // ---- 0m 地面基准线（横跨读数区到刻度尺，比普通刻度更亮）----
    Rectangle {
        x: 4
        y: Math.round(root.yOf(0))
        width: root._tickOut - 4
        height: 1
        color: Theme.gaugeTickPri
    }

    // ---- 当前高度指针线（水平贯穿；端点实心方块钉在刻度尺上）----
    Rectangle {
        visible: root.valid
        x: root._needleX0
        y: Math.round(root.yOf(root.value))
        width: Math.max(0, root._tickOut - x)
        height: 2
        color: Theme.accent
    }
    Rectangle {
        visible: root.valid
        x: root._tickOut - 4
        y: Math.round(root.yOf(root.value)) - 3
        width: 4
        height: 8
        color: Theme.accent
    }
}
