import QtQuick 2.12

// 环形进度仪表（2026-10-21 现代仪表行新增）。
//
// 形态（用户视觉基准定稿）：细环进度弧 + 居中大数值 + 小单位，零刻度
// 零装饰；弧=ShaderEffect GPU 着色器（shaders/ring.frag），每帧只改
// uniform percent——零 Canvas、零 CPU 重绘；数值/单位=等宽 Text。
//
// 语义：本组件承载"百分比/进度型"判据（剩余飞行时间、返航余量、任务
// 进度），属 UI 信息层——配色随 UI 主题（区别于仪表球的暗玻璃固定组）。
//
// 契约：valid=false 必须显示"—"+"等待数据"（不伪装读数），Accessible
// 同源报告；percent 越界自动钳制 0..1。
Item {
    id: root

    property real percent: 0            // 0..1
    property color arcColor: Theme.info
    property string value: "—"          // 中央主读数（含格式）
    property string unit: ""            // 单位/副注（如 min、%）
    property string semanticName: ""    // 读屏语义名（如 "剩余飞行时间"）
    property bool valid: true

    implicitWidth: 110
    implicitHeight: 110

    Accessible.role: Accessible.Graphic
    Accessible.name: semanticName !== ""
        ? (valid ? semanticName + "：" + value + (unit !== "" ? " " + unit : "")
                 : semanticName + "：等待数据")
        : ""

    // 弧（顶部起顺时针，软端帽）
    ShaderEffect {
        anchors.fill: parent
        property real percent: root.valid
                               ? Math.max(0, Math.min(1, root.percent)) : 0
        property color arcColor: root.arcColor
        // 轨道：borderStrong 的 35% 透明档（低对比衬底，主角是弧与数值）
        property color trackColor: Qt.rgba(Theme.borderStrong.r, Theme.borderStrong.g,
                                           Theme.borderStrong.b, 0.35)
        property real ringWidth: 0.075
        // Qt 5 属性名是 fragmentShader（Qt 6 改名 fragmentSource）
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }

    // 中央主读数（等宽 tabular，120ms 语义——数值本身不动画，弧长平滑
    // 由 percent 绑定逐帧更新即得）
    Text {
        id: valueText
        anchors.centerIn: parent
        anchors.verticalCenterOffset: root.unit !== "" ? -7 : 0
        text: root.valid ? root.value : "—"
        font.pixelSize: Theme.fontRingValue
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.valid ? Theme.textPrimary : Theme.textSecondary
    }
    Text {
        anchors { top: valueText.bottom; topMargin: 1; horizontalCenter: parent.horizontalCenter }
        text: root.valid ? root.unit : "等待数据"
        visible: root.unit !== "" || !root.valid
        font.pixelSize: Theme.fontCaption
        font.family: Theme.fontFamilyMono
        color: Theme.textSecondary
    }
}
