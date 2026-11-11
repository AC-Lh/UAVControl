import QtQuick 2.12

// 分段环灯（2026-11-06 仪表语义形态派：百分比/健康度=离散灯段）。
//
// 为什么不是 RingGauge 的连续弧：电池余量与链路质量都是"健康度/余量"
// 类百分比，原视频区电池盘、链路页双环全部复用同款"连续弧 + 细针 +
// 刻度数字 + 端点亮珠"，与高度/速度环同形。本组件改用 10 段离散弧灯
// （每段之间留缝、无针、无刻度数字、无端珠）：读数即"亮了几段"，
// 弱光/强光下都能整段计数，形态语言是"电量指示灯"而非"表盘"。
//
// 实现：每段一个 ShaderEffect 复用 ring.frag（span=1/segments-gap，
// uStart 逐段偏移），点亮段走调用方注入的分档色（电池/链路各自单一
// 真相），未点亮段走 gaugeRing 低透明档——骨架常显、零 Canvas、
// 段数变化只改 uniform/颜色，不重绘几何。
//
// 契约：valid=false 时全段熄灭 + 读数 "—" + 注记"等待数据"，
// 不伪装读数；Accessible 同源报告。
Item {
    id: root

    property real percent: 0           // 0..1
    property bool valid: false
    property string readout: "—"
    property string unit: "%"
    property string title: ""
    property string semanticName: ""
    property color arcColor: Theme.success
    property int segments: 10

    implicitWidth: 144
    implicitHeight: 130

    readonly property real _m: Math.min(width, height)
    readonly property real _cx: width / 2
    readonly property real _cy: height / 2
    readonly property real _ringR: _m * 0.30
    readonly property real _gap: 0.02
    readonly property real _segSpan: Math.max(0.01, 1.0 / segments - _gap)
    // 降级：小盘舍 title（中央读数仍可读）
    readonly property bool _showTitle: _m >= 92
    readonly property real _ratio: valid ? Math.max(0, Math.min(1, percent)) : 0
    // 亮段数：四舍五入到整段；任何 >0 的余量至少亮 1 段（4% 不能显示
    // 为全灭——那会被读成"电量耗尽"）
    readonly property int litCount: valid
        ? (percent > 0 ? Math.max(1, Math.min(segments, Math.round(_ratio * segments))) : 0)
        : 0

    Accessible.role: Accessible.Graphic
    Accessible.name: semanticName !== ""
        ? (valid ? semanticName + "：" + readout + (unit !== "" ? " " + unit : "")
                 : semanticName + "：等待数据")
        : ""

    // ---- 10 段离散弧灯 ----
    Repeater {
        model: root.segments

        ShaderEffect {
            anchors.fill: parent
            property real percent: 1
            property color arcColor: index < root.litCount
                ? root.arcColor
                : Qt.rgba(Theme.gaugeRing.r, Theme.gaugeRing.g,
                          Theme.gaugeRing.b, 0.30)
            property color trackColor: "transparent"
            property real ringWidth: 0.12
            property real span: root._segSpan
            property real uStart: index / root.segments + root._gap / 2
            property point uCenter: Qt.point(0.5, 0.5)
            property size uSizePx: Qt.size(width, height)
            property real uRingR: root._ringR
            fragmentShader: "qrc:/qml/shaders/ring.frag"
        }
    }

    // ---- 中央读数（值 + 单位同字号一行；与 RingGauge 三层读数区分）----
    Text {
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.round(root._cy - height / 2
                      - (root._showTitle && root.title !== "" ? Theme.fontGaugeTick / 2 + 2 : 0))
        text: root.valid ? root.readout + root.unit : "—"
        font.pixelSize: Theme.fontRingValue
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.valid ? Theme.textPrimary : Theme.gaugeTickSec
    }
    // 注记：无效态在同一行位报"等待数据"（单份提示，不叠遮罩）
    Text {
        visible: root._showTitle && root.title !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.round(root._cy + Theme.fontGaugeTick / 2 + 2)
        text: root.valid ? root.title : "等待数据"
        font.pixelSize: Theme.fontGaugeTick
        color: Theme.gaugeTickSec
    }
}
