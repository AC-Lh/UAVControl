import QtQuick 2.12

// 环形进度仪表（2026-10-21 现代仪表行新增）。
//
// 形态（用户视觉基准定稿）：细环进度弧 + 居中大数值 + 小单位，零刻度
// 零装饰；弧=ShaderEffect GPU 着色器（shaders/ring.frag），每帧只改
// uniform percent——零 Canvas、零 CPU 重绘；数值/单位=等宽 Text。
//
// arcSpan / arcStart（2026-10-22 弧形态支持，用户要求"有些仪表采用四分
// 之一环"后改定"3/4 圆环"）：
//   arcSpan=1.0（默认）=全环，居中数值，视觉与初版等值。
//   arcSpan=0.75 + arcStart=0.625 = 3/4 圆环：圆心居中，弧从 7 点半顺时针
//   扫 270° 到 4 点半，缺口朝正下方（与居中单位文字呼应）。环表簇 4 件
//   用此形态，高度 96→76。
//   arcSpan=0.25 = 右上四分之一环（保留能力）：圆心落 item 左下角，弧体
//   占右上 90°，数值/单位移入弧内左对齐。仅当 span≈0.25 时启用贴角布局
//   （cornerArc），其余 span 一律居中布局。
// 语义：本组件承载"百分比/进度型"判据（剩余飞行时间、返航余量、任务
// 进度），属 UI 信息层——配色随 UI 主题（区别于仪表球的暗玻璃固定组）。
//
// 契约：valid=false 必须显示"—"+"等待数据"（不伪装读数），Accessible
// 同源报告；percent 越界自动钳制 0..1。
Item {
    id: root

    property real percent: 0            // 0..1
    property real arcSpan: 1.0          // 1=全环；0.75=3/4 圆环；0.25=右上 1/4 环
    property real arcStart: 0.0         // 起始角 0..1（0=12 点顶；0.625=7 点半起）
    property color arcColor: Theme.info
    property string value: "—"          // 中央主读数（含格式）
    property string unit: ""            // 单位/副注（如 min、%）
    property string semanticName: ""    // 读屏语义名（如 "剩余飞行时间"）
    property bool valid: true

    // 贴角布局仅服务右上 1/4 环；3/4 环与全环圆心居中、数值居中
    readonly property bool cornerArc: arcSpan < 0.249

    implicitWidth: 110
    implicitHeight: 110

    Accessible.role: Accessible.Graphic
    Accessible.name: semanticName !== ""
        ? (valid ? semanticName + "：" + value + (unit !== "" ? " " + unit : "")
                 : semanticName + "：等待数据")
        : ""

    // 弧（顶部起顺时针，软端帽）。ringWidth 0.0915 = 原 0.075×(0.82/2)/(0.41)
    // 像素等值换算（d 基准从半宽改为 uRingR）；贴角 1/4 环 uRingR 取 min 边
    // ×0.92，弧体贴 item 左/下缘留呼吸。
    ShaderEffect {
        anchors.fill: parent
        property real percent: root.valid
                               ? Math.max(0, Math.min(1, root.percent)) : 0
        property color arcColor: root.arcColor
        // 轨道：borderStrong 的 35% 透明档（低对比衬底，主角是弧与数值）
        property color trackColor: Qt.rgba(Theme.borderStrong.r, Theme.borderStrong.g,
                                           Theme.borderStrong.b, 0.35)
        property real ringWidth: 0.0915
        property real span: root.arcSpan
        property real uStart: root.arcStart
        property point uCenter: root.cornerArc ? Qt.point(0, 1) : Qt.point(0.5, 0.5)
        property size uSizePx: Qt.size(width, height)
        property real uRingR: root.cornerArc ? Math.min(width, height) * 0.92
                                             : Math.min(width, height) * 0.41
        // Qt 5 属性名是 fragmentShader（Qt 6 改名 fragmentSource）
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }

    // 中央主读数（等宽 tabular，120ms 语义——数值本身不动画，弧长平滑
    // 由 percent 绑定逐帧更新即得）。3/4 环与全环居中（3/4 环数值随
    // verticalCenterOffset 微升 2，与下方缺口视觉平衡）；贴角 1/4 环
    // 左对齐入弧内（圆心右上空间）。
    Text {
        id: valueText
        anchors.centerIn: root.cornerArc ? undefined : parent
        anchors.left: root.cornerArc ? parent.left : undefined
        anchors.leftMargin: root.cornerArc ? Math.round(parent.width * 0.16) : 0
        anchors.verticalCenter: root.cornerArc ? parent.verticalCenter : undefined
        anchors.verticalCenterOffset: root.cornerArc ? 2
                                          : (root.arcSpan > 0.249 && root.arcSpan < 0.999 ? -2
                                                                 : (root.unit !== "" ? -7 : 0))
        text: root.valid ? root.value : "—"
        font.pixelSize: Theme.fontRingValue
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.valid ? Theme.textPrimary : Theme.textSecondary
    }
    Text {
        anchors {
            top: valueText.bottom; topMargin: 1
            horizontalCenter: root.cornerArc ? undefined : parent.horizontalCenter
            left: root.cornerArc ? valueText.left : undefined
        }
        text: root.valid ? root.unit : "等待数据"
        visible: root.unit !== "" || !root.valid
        font.pixelSize: Theme.fontCaption
        font.family: Theme.fontFamilyMono
        color: Theme.textSecondary
    }
}
