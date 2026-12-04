import QtQuick 2.12

// 环形表盘（2026-10-22 用户参考外部 CircularGauge 定稿换版：极简细环 →
// 完整表盘）。形态：
//   · 弧：ShaderEffect + ring.frag（轨道+进度，每帧只改 uniform percent
//     的既定选型，零 Canvas 零 CPU 光栅）；
//   · 光晕弧：第二 ShaderEffect 同源 ring.frag——ringWidth 放大约 1.9 倍、
//     arcColor 低 alpha、trackColor 全透明，静态衬亮进度弧（零动画）；
//   · 刻度：主刻度线+数字（min 起 tickInterval 分度，≥1000 缩写 k 防
//     Home 距离四位溢出）+ 小刻度（主刻度间 3 等分插值）；刻度线用
//     CompassGauge 同款"满幅 Item 旋转、刻度钉项内 12 点"模式；数字放
//     旋转子树外极坐标定位——旋转 Item 内再算绝对坐标会双重变换错位；
//   · 指针/端点亮珠/轴帽：极坐标绑定随 percent 逐帧更新（仪表平滑既定
//     模式；数值文字不动画——遥测数值不动）；指针维持细针原样
//     （2026-10-23 粗圆头短棒试过被用户否决，见指针块注释）；
//   · 读数分档：3/4 环 title/主读数/单位下移进底部缺口（指针行程外）；
//     全环与降级小盘居中——注意全环 + title 会被针穿过，调用点一律用
//     3/4 环（2026-10-23 起全库统一）。
//
// 空间自适应：几何全按 min(width,height) 比例化（非正方形 item 保正圆）；
// 降级阶梯——盘径 <112 隐藏刻度数字、端点珠与 title，<88 再隐藏小刻度
// 与光晕（窄右栏 600~750 区间退化为小盘，主读数仍可读）。
//
// arcSpan / arcStart（0=12 点顶归一）语义不变：0.75+0.625=3/4 圆环缺口
// 朝下；默认 1.0 全环。原右上 1/4 环贴角布局（span≈0.25 专用）随换版
// 退役——全库无调用点，几何单一居中。
//
// 语义：UI 信息层，配色随 UI 主题（区别于仪表球的暗玻璃固定组）。
//
// 契约：valid=false 必须显示"—"+"等待数据"（不伪装读数），盘面骨架
//（轨道弧/刻度）照常、指针/珠/光晕隐藏；Accessible 同源报告；percent
// 越界自动钳制 0..1。
Item {
    id: root

    property real percent: 0            // 0..1（弧/指针/端点珠共用比例）
    property real arcSpan: 1.0          // 1=全环；0.75=3/4 圆环
    property real arcStart: 0.0         // 起始角 0..1（0=12 点顶；0.625=7 点半起）
    property real min: 0                // 量程下限（刻度数字起点）
    property real max: 100              // 量程上限
    property real tickInterval: 25      // 主刻度间隔（按数值）
    property color arcColor: Theme.info
    property string value: "—"          // 中央主读数（含格式）
    property string unit: ""            // 单位/副注（如 min、%）
    property string title: ""           // 表盘名称（读数上方，如 "电池余量"）
    property string semanticName: ""    // 读屏语义名（如 "剩余飞行时间"）
    property bool valid: true

    implicitWidth: 110
    implicitHeight: 110

    // ---- 几何单一来源（全按 min 边比例化；含弧/光晕/刻度/数字总预算）----
    readonly property real _m: Math.min(width, height)
    readonly property real _cx: width / 2
    readonly property real _cy: height / 2
    readonly property real _ringR: _m * 0.30       // 弧带中心半径
    readonly property real _tickIn: _m * 0.345     // 主刻度线内端半径
    readonly property real _tickOut: _m * 0.385    // 主刻度线外端半径
    readonly property real _numR: _m * 0.442       // 刻度数字中心半径
    readonly property real _needleR: _m * 0.26     // 指针长（不触弧带）
    // 降级阶梯：小盘先舍数字/珠/title，再舍小刻度与光晕
    readonly property bool _showNums: _m >= 112
    readonly property bool _showMinor: _m >= 88
    // 钳制比例（弧/指针/端点珠三处共用）
    readonly property real _ratio: valid ? Math.max(0, Math.min(1, percent)) : 0
    readonly property int _tickSteps: Math.max(1, Math.round((max - min) / tickInterval))
    // 进度末端极坐标角（0=12 点顶顺时针）
    readonly property real _endRad: (arcStart * 360 + arcSpan * 360 * _ratio)
                                    * Math.PI / 180

    Accessible.role: Accessible.Graphic
    Accessible.name: semanticName !== ""
        ? (valid ? semanticName + "：" + value + (unit !== "" ? " " + unit : "")
                 : semanticName + "：等待数据")
        : ""

    // 刻度数字格式：≥1000 缩写 k（Home 0~5000 防四位溢出）
    function fmtTick(v) {
        if (v >= 1000) return Math.round(v / 1000) + "k"
        return Math.abs(v - Math.round(v)) < 1e-6
                ? Math.round(v).toString() : v.toFixed(1)
    }

    // ==================== 轨道+进度弧（每帧只改 uniform）====================
    ShaderEffect {
        anchors.fill: parent
        property real percent: root._ratio
        property color arcColor: root.arcColor
        // 轨道（2026-10-22 用户二次反馈：0.70 档对背景 ~3.2-3.8:1 仍偏弱，
        // 空环在近黑右栏上只剩灰影）：改用仪表外圈令牌 gaugeRing 全不透明
        //——对 bgDeep 深 6.0:1 / 浅 6.1:1 / 柔雾 6.2:1。进度弧靠色相
        //（chromatic）+ 光晕 + 端点珠保持主角地位，中性灰轨道不抢判读。
        property color trackColor: Theme.gaugeRing
        property real ringWidth: 0.0915
        property real span: root.arcSpan
        property real uStart: root.arcStart
        property point uCenter: Qt.point(0.5, 0.5)
        property size uSizePx: Qt.size(width, height)
        property real uRingR: root._ringR
        // Qt 5 属性名是 fragmentShader（Qt 6 改名 fragmentSource）
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }

    // ==================== 外圈光晕弧（静态衬亮，零动画）====================
    ShaderEffect {
        anchors.fill: parent
        visible: root.valid && root._showMinor
        property real percent: root._ratio
        property color arcColor: Qt.rgba(root.arcColor.r, root.arcColor.g,
                                         root.arcColor.b, 0.18)
        property color trackColor: "transparent"
        property real ringWidth: 0.174          // 主弧 1.9 倍宽
        property real span: root.arcSpan
        property real uStart: root.arcStart
        property point uCenter: Qt.point(0.5, 0.5)
        property size uSizePx: Qt.size(width, height)
        property real uRingR: root._ringR
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }

    // ==================== 环带圆柱明暗（2026-10-24 立体感）====================
    // 光来自上方的管状着色假设：上半弧叠白、下半弧叠黑（低透明平色半弧
    // 叠层，非渐变非发光）——叠在轨道与进度弧共同的环带几何上，让弧带
    // 有圆柱体积感；画在光晕之上、刻度之下。
    ShaderEffect {
        anchors.fill: parent
        property real percent: 1
        property color arcColor: "#26FFFFFF"
        property color trackColor: "transparent"
        property real ringWidth: 0.0915
        property real span: 0.5
        property real uStart: 0.75
        property point uCenter: Qt.point(0.5, 0.5)
        property size uSizePx: Qt.size(width, height)
        property real uRingR: root._ringR
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }
    ShaderEffect {
        anchors.fill: parent
        property real percent: 1
        property color arcColor: "#44000000"
        property color trackColor: "transparent"
        property real ringWidth: 0.0915
        property real span: 0.5
        property real uStart: 0.25
        property point uCenter: Qt.point(0.5, 0.5)
        property size uSizePx: Qt.size(width, height)
        property real uRingR: root._ringR
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }

    // ==================== 矢量层超采样（2026-10-24 丝滑边线）====================
    // 旋转细矩形（刻度/指针）即使整窗 8x MSAA，边缘 AA 渐变也只有 ~1px，
    // 高倍放大呈阶梯（用户反馈"边线不丝滑"）。本层按 2x 纹理渲染 + 线性
    // 降采样：细线以 2 倍几何精度光栅、边缘渐变翻倍。弧带（shader
    // smoothstep 自带 AA）与读数文字留在层外保持原生锐度。每表一块
    // ~300² FBO，GPU 开销可忽略；指针逐帧动画时层随子树重绘，同为 GPU pass。
    Item {
        anchors.fill: parent
        layer.enabled: true
        layer.smooth: true
        layer.textureSize: Qt.size(Math.ceil(width) * 2, Math.ceil(height) * 2)

    // ==================== 主刻度线 + 数字 ====================
    Repeater {
        model: root._tickSteps + 1

        Item {
            anchors.fill: parent
            readonly property real deg: root.arcStart * 360
                                        + root.arcSpan * 360 * (index / root._tickSteps)
            readonly property real rad: deg * Math.PI / 180

            // 刻度线：满幅 Item 旋转、线钉项内 12 点（CompassGauge 同款）
            Item {
                anchors.fill: parent
                rotation: parent.deg
                Rectangle {
                    x: root._cx - 0.75
                    y: root._cy - root._tickOut
                    width: 1.5
                    height: root._tickOut - root._tickIn
                    color: Theme.borderStrong
                }
            }
            // 刻度数字：不旋转（旋转子树外极坐标定位，避免双重变换）
            Text {
                visible: root._showNums
                text: root.fmtTick(root.min + index * root.tickInterval)
                x: root._cx + Math.sin(parent.rad) * root._numR - width / 2
                y: root._cy - Math.cos(parent.rad) * root._numR - height / 2
                font.pixelSize: Math.max(Theme.fontGaugeTick,
                                         Math.round(root._m * 0.070))
                font.family: Theme.fontFamilyMono
                color: Theme.textSecondary
            }
        }
    }

    // ==================== 小刻度（主刻度间 3 等分插值）====================
    Repeater {
        model: root._showMinor ? root._tickSteps * 3 : 0

        Item {
            anchors.fill: parent
            // seq = index+1（1..3N），逢 4 落主刻度位
            rotation: root.arcStart * 360 + root.arcSpan * 360
                      * ((index + 1) / (root._tickSteps * 4))
            visible: (index + 1) % 4 !== 0
            Rectangle {
                x: root._cx - 0.5
                y: root._cy - root._tickOut + (root._tickOut - root._tickIn) * 0.25
                width: 1
                height: (root._tickOut - root._tickIn) * 0.5
                color: Theme.border
            }
        }
    }

    // ==================== 指针（绕盘心旋转）====================
    // 2026-10-23 曾按用户参考图改粗圆头短棒，用户看实机后要求退回细针
    // 原样（重叠已由读数下移进 3/4 环缺口解决，与针形无关）——粗棒方案
    // 已否决，勿再引入。
    Item {
        anchors.fill: parent
        visible: root.valid
        rotation: root.arcStart * 360 + root.arcSpan * 360 * root._ratio

        Rectangle {
            x: root._cx - 1.5
            y: root._cy - root._needleR
            width: 3
            height: root._needleR
            radius: 1.5
            color: root.arcColor
        }
    }

    // ==================== 端点亮珠（弧末端，白心彩边）====================
    Rectangle {
        visible: root.valid && root._showNums && root._ratio > 0.002
        width: root._m * 0.07; height: width; radius: width / 2
        x: root._cx + Math.sin(root._endRad) * root._ringR - width / 2
        y: root._cy - Math.cos(root._endRad) * root._ringR - height / 2
        color: Theme.markerWhite
        border.color: root.arcColor
        border.width: 2
    }

    // ==================== 轴帽（外圈描边帽 + 中心点，2026-10-23 随指针退回原样）====================
    Rectangle {
        visible: root.valid
        x: root._cx - root._m * 0.055
        y: root._cy - root._m * 0.055
        width: root._m * 0.11; height: width; radius: width / 2
        color: Theme.bgDeep
        border.color: root.arcColor
        border.width: 2
    }
    Rectangle {
        visible: root.valid
        x: root._cx - root._m * 0.0225
        y: root._cy - root._m * 0.0225
        width: root._m * 0.045; height: width; radius: width / 2
        color: root.arcColor
    }
    }   // 超采样层结束（刻度/指针/珠/帽）

    // ==================== 读数布局（分档，2026-10-22 用户定稿数值放底部）====
    // 完整档 3/4 环（缺口朝下）：title 落轴帽下方（参考件 0.60H 位），
    // 主读数+单位顺势下移进缺口区——指针只扫上方 270°，底部读数不再被
    // 针杆穿过，更大更清楚。
    // 全环与降级小盘：读数居中（全环底部会压弧带；小盘底部贴边）。
    readonly property bool _bottomReadout: arcSpan < 0.999 && _showNums

    Text {
        id: titleText
        visible: root.title !== "" && root._showNums
        anchors.horizontalCenter: parent.horizontalCenter
        y: root._bottomReadout ? root._cy + root._m * 0.08
                               : root._cy - root._m * 0.20
        text: root.title
        font.pixelSize: Theme.fontCaption
        color: Theme.textSecondary
    }
    Text {
        id: valueText
        anchors.horizontalCenter: parent.horizontalCenter
        y: root._bottomReadout ? titleText.y + titleText.height + 3
                               : root._cy - height / 2 + root._m * 0.02
        text: root.valid ? root.value : "—"
        font.pixelSize: Theme.fontRingValue
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.valid ? Theme.textPrimary : Theme.textSecondary
    }
    Text {
        anchors {
            top: valueText.bottom; topMargin: 1
            horizontalCenter: parent.horizontalCenter
        }
        text: root.valid ? root.unit : "等待数据"
        visible: root.unit !== "" || !root.valid
        font.pixelSize: Theme.fontCaption
        font.family: Theme.fontFamilyMono
        color: Theme.textSecondary
    }
}
