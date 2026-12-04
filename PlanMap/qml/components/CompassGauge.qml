import QtQuick 2.12
import QtQuick.Shapes 1.12

// 航向罗盘（极简导航风 · 黑盘白字红箭头，2026-10-22 参考件 DroneCompass.qml
// 换版，替换原 HSI 细针形态）。
//
// 形态（north-up 北向朝上）：刻度盘与 N/E/S/W 方位标识固定不动，中央红色
// 双瓣导航箭头绕盘心旋转、箭尖指向当前航向，航向读数在盘外底部。全部
// 矢量图元（Rectangle/Text/Shape）：刻度与字母加载一次零重绘，遥测只改
// 变箭头 rotation——GPU 合成，零 Canvas 位图。
//
// 对参考件的合规改造（P3 去装饰化沿革）：
//   · 参考件的窗口渐变底 / 中央柔光 RadialGradient / 盘面与箭头 DropShadow
//     投影一律不引入——发光投影在强光野外降低可读性，且组件压在右栏深底上；
//   · 盘面/描边回归仪表族令牌 hudPanel/hudBezel（参考件纯黑 #080a0d 贴近
//     黑背景糊成一团，与 2026-10-16 盘面提亮结论一致）；
//   · 红色箭头三色收编为仪表令牌（hudNeedle/hudNeedleDeep/hudNeedleRidge），
//     是"当前航向所指"的信息编码固定色（与 hudSky/hudGround 同性质）；
//   · 字体家族走 Theme 单一真相（字母 sans / 读数等宽），字号走仪表族
//     令牌钳制下限——106 槽位按参考件 500 盘等比换算后刻度/字母过细。
//
// 业务契约（与 main.qml 绑定、tst_mapqml 锚定一致）：
//   valid=false 不是"航向未知读数"，必须显示"无航向数据"提示
//   （2026-10-24 用户决策去遮罩：整盘暗玻璃已删，仅保留盘心文字，
//   指针与 HEADING 读数按 valid 隐藏，刻度骨架照常）。
//   homeBearing（返航方位）用绝对方位角，-1 = 无数据——盘面白环已按
//   用户要求退役（2026-10-23），数值仍经 Accessible 语义层报告。
//   航点方位标记已按用户要求退役（2026-10-22），"该往哪飞"由地图
//   航线与任务进度竖条承担。
Item {
    id: root

    property real heading: 0
    property real homeBearing: -1
    property bool valid: true

    implicitWidth: 106
    implicitHeight: 106

    // 色板统一走 Theme 单例（视觉体系单一真相）。盘面/刻度 2026-10-24
    // 起随主题（gauge* 令牌）；红箭头三件是行业编码保持固定。
    readonly property color cTick:       Theme.gaugeTickPri   // 刻度/方位字母/箭头描边
    readonly property color cNeedle:     Theme.hudNeedle       // 箭头受光瓣（亮红）
    readonly property color cNeedleDeep: Theme.hudNeedleDeep   // 箭头背光瓣（暗红）
    readonly property color cRidge:      Theme.hudNeedleRidge  // 箭头中央脊线高光

    // ---- 几何：盘面占上部，读数行贴底（参考件"盘外底部读数"布局）----
    readonly property real _readoutH: Math.max(Theme.fontGaugeTick, Math.round(height * 0.11))
    readonly property real _R: Math.min(width, height - _readoutH - 2) / 2
    readonly property real _cx: width / 2
    readonly property real _cy: _R + 1
    // 参考件按 500 见方（盘半径 238）设计，细元素等比换算 + 可读下限钳制
    readonly property real _k: _R / 238

    // 航向三位数格式（读数行）
    function pad3(v) {
        var n = Math.round(((v % 360) + 360) % 360) % 360
        return ("00" + n).slice(-3)
    }
    // 箭头折线路径：参考件固定点集 × 缩放因子 _k（closed=false 为开放折线，
    // 用于中央脊线）
    function arrowPath(pts, closed) {
        var d = "M " + (pts[0][0] * _k).toFixed(2) + " " + (pts[0][1] * _k).toFixed(2)
        for (var i = 1; i < pts.length; i++)
            d += " L " + (pts[i][0] * _k).toFixed(2) + " " + (pts[i][1] * _k).toFixed(2)
        return closed ? d + " Z" : d
    }
    // 参考件箭头点集（本地坐标 150×240，中轴 x=75，箭尖朝上；pivot 在盘心，
    // 形状整体前伸——箭尖距盘心 123、尾角 64，恒在方位标记环 0.62R 内侧）
    readonly property var _ptsOutline: [[75, 2], [140, 189], [75, 152], [10, 189]]
    readonly property var _ptsLeft:    [[75, 2], [10, 189], [75, 152]]
    readonly property var _ptsRight:   [[75, 2], [140, 189], [75, 152]]
    readonly property var _ptsRidge:   [[75, 6], [75, 150]]

    // 解缠显示值：359°↔0° 交界取最短角差，箭头不反向扫大半圈；
    // 300ms OutCubic（规范 300~500ms，起步即满速、低滞后；仪表平滑，
    // 不在 ≤240ms 动效预算约束内）。
    property real _dispHeading: 0
    Behavior on _dispHeading { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }

    // 读屏可达（P1 评审修复）：返航方位是罗盘独有的判读信息，
    // invalid 遮罩（"无航向数据"）同样不可达，一并进入语义层。
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? "航向罗盘：航向 " + Math.round(heading) + " 度"
          + (homeBearing >= 0 ? "，返航方位 " + Math.round(homeBearing) + " 度" : "")
        : "航向罗盘：无航向数据"

    Component.onCompleted: _dispHeading = heading
    onHeadingChanged: {
        if (!valid) return
        var d = ((heading - _dispHeading + 540) % 360) - 180
        _dispHeading = ((_dispHeading + d) % 360 + 360) % 360
    }
    onValidChanged: if (valid) _dispHeading = heading

    // 盘面（仪表族纯色近黑圆 + 描边）。invalid 态同样画完整盘面
    //（刻度/字母），由盘心"无航向数据"文字表达状态——箭头与读数按 valid 隐藏，
    // 不伪装读数。
    Rectangle {
        x: root._cx - width / 2
        y: root._cy - height / 2
        width: root._R * 2 + 2
        height: width
        radius: width / 2
        color: Theme.gaugePanel
        border.width: 2
        border.color: Theme.gaugeBezel

        // 内亮环（2026-10-24 立体边框二轮：双线 bezel 内线，圆随盘）
        Rectangle {
            anchors.centerIn: parent
            width: parent.width - 4
            height: width
            radius: width / 2
            color: "transparent"
            border.width: 1
            border.color: Theme.gaugeWellRim
        }
    }

    // ---- 盘缘弧向明暗（2026-10-24 立体感）----
    // 凹陷盘面假设：上缘背光（黑叠层）、下缘受光（白叠层），低透明平色
    // 半弧叠层非渐变；uCenter 钉在盘心（盘心不在 item 几何中心——底部
    // 留了读数行）。画在刻度层之下、盘面之上。
    ShaderEffect {
        anchors.fill: parent
        property real percent: 1
        property color arcColor: "#42000000"
        property color trackColor: "transparent"
        property real ringWidth: 3 / root._R
        property real span: 0.5
        property real uStart: 0.75
        property point uCenter: Qt.point(root._cx / root.width, root._cy / root.height)
        property size uSizePx: Qt.size(width, height)
        property real uRingR: root._R
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }
    ShaderEffect {
        anchors.fill: parent
        property real percent: 1
        property color arcColor: "#28FFFFFF"
        property color trackColor: "transparent"
        property real ringWidth: 3 / root._R
        property real span: 0.5
        property real uStart: 0.25
        property point uCenter: Qt.point(root._cx / root.width, root._cy / root.height)
        property size uSizePx: Qt.size(width, height)
        property real uRingR: root._R
        fragmentShader: "qrc:/qml/shaders/ring.frag"
    }

    // ---- 固定刻度盘（north-up，不随 heading 旋转，零动画零重绘）----
    // 每 30° 一条白色短刻度（共 12 条，参考件极简刻度）：中心落在极坐标
    // 0.91R 上，自身旋转 a 保持径向朝向。
    // 刻度线收进超采样层（2026-10-24 丝滑边线，同 RingGauge：2x 纹理渲染
    // + 线性降采样；方位字母/箭头留在层外保持原生锐度，箭头是 Shapes 几何
    // 走整窗 MSAA）
    Item {
        anchors.fill: parent
        layer.enabled: true
        layer.smooth: true
        layer.textureSize: Qt.size(Math.ceil(width) * 2, Math.ceil(height) * 2)

    Repeater {
        model: 12
        delegate: Rectangle {
            property real a: index * 30
            width: Math.max(1.5, 4.5 * root._k)
            height: Math.max(root._R * 0.09, 20 * root._k)
            radius: width / 2
            color: root.cTick
            x: root._cx + root._R * 0.91 * Math.sin(a * Math.PI / 180) - width / 2
            y: root._cy - root._R * 0.91 * Math.cos(a * Math.PI / 180) - height / 2
            rotation: a
        }
    }
    }   // 刻度超采样层结束

    // 主方位字母 N/E/S/W（固定水平不旋转——标签进旋转子树会被双重变换
    // 到 2×deg 方向且文字倒置，前版实证的坑，标签必须留在极坐标定位层）
    Repeater {
        model: [
            { a: 0,   t: "N" },
            { a: 90,  t: "E" },
            { a: 180, t: "S" },
            { a: 270, t: "W" }
        ]
        delegate: Text {
            property real a: modelData.a
            text: modelData.t
            color: root.cTick
            font.pixelSize: Math.max(Theme.fontGaugeTick, Math.round(root._R * 0.155))
            font.bold: true
            font.family: Theme.fontFamilyUi
            width: font.pixelSize * 1.8
            horizontalAlignment: Text.AlignHCenter
            x: root._cx + root._R * 0.72 * Math.sin(a * Math.PI / 180) - width / 2
            y: root._cy - root._R * 0.72 * Math.cos(a * Math.PI / 180) - height / 2
        }
    }

    // ---- 中央红色导航箭头：绕盘心旋转的独立层，箭尖指向当前航向 ----
    // Shape 的 PathSvg 点集经 arrowPath() 按 _k 等比生成，整个罗盘随
    // 槽位尺寸缩放（参考件 500 盘的矢量形态在任意尺寸下保持比例）。
    Item {
        id: arrowPivot
        x: root._cx
        y: root._cy
        width: 0; height: 0
        rotation: root._dispHeading   // 0°→指上(N)，顺时针增大
        visible: root.valid

        Shape {
            id: navArrow
            x: -75 * root._k
            y: -125 * root._k
            width: 150 * root._k
            height: 240 * root._k

            ShapePath {                       // 白色描边底（外扩形成白边）
                fillColor: root.cTick
                strokeColor: root.cTick
                strokeWidth: Math.max(1.2, 5 * root._k)
                joinStyle: ShapePath.RoundJoin
                capStyle: ShapePath.RoundCap
                PathSvg { path: root.arrowPath(root._ptsOutline, true) }
            }
            ShapePath {                       // 左瓣（暗红 · 背光面）
                fillColor: root.cNeedleDeep
                strokeColor: "transparent"
                PathSvg { path: root.arrowPath(root._ptsLeft, true) }
            }
            ShapePath {                       // 右瓣（亮红 · 受光面）
                fillColor: root.cNeedle
                strokeColor: "transparent"
                PathSvg { path: root.arrowPath(root._ptsRight, true) }
            }
            ShapePath {                       // 中央脊线（立体折痕）
                fillColor: "transparent"
                strokeColor: root.cRidge
                strokeWidth: Math.max(1, 2 * root._k)
                capStyle: ShapePath.RoundCap
                PathSvg { path: root.arrowPath(root._ptsRidge, false) }
            }
        }
    }

    // ---- 方位标记 ----
    // homeBearing 空心白环（0.62R 处小圆圈）已按用户要求退役
    //（2026-10-23"罗盘内的小圆圈可以删除掉了"）。属性与读屏语义保留：
    // 返航方位数值仍经 Accessible.name 报告，main.qml 绑定不断（契约
    // 测试锚定），只是不再画盘面圆环。

    // ---- 底部航向读数（参考件"盘外底部"位置，等宽字体）----
    Text {
        visible: root.valid
        anchors.horizontalCenter: parent.horizontalCenter
        y: root.height - root._readoutH + (root._readoutH - height) / 2
        text: "HEADING " + root.pad3(root.heading) + "°"
        font.pixelSize: Theme.fontGaugeTick
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: Theme.gaugeTickSec
    }

    // 无效提示（测试锚定："无航向数据"字符串不得改动）。
    // 2026-10-24 用户决策去遮罩：原 hudMask 整盘暗玻璃已删——指针与
    // 底部 HEADING 读数的 valid 门控 + 盘心文字已足量传达无效态，
    // 刻度骨架照常；gaugeTickSec 对三主题盘面色均可辨。
    Text {
        visible: !root.valid
        anchors.centerIn: parent
        text: "无航向数据"
        font.pixelSize: Theme.fontGaugeTick
        font.bold: true
        color: Theme.gaugeTickSec
    }
}
