import QtQuick 2.12

// 姿态仪（ADI，2026-10-20 按用户参考代码重写为声明式风格）。
//
// 形态（对照参考代码）：深蓝/深绿渐变天地 + 白色细地平线 + ±10/±20 对称
// 俯仰刻度梯（随姿态旋转平移）；顶部滚转刻度弧 + 青色中央指针（固定）、
// 中央琥珀色机身准星（固定）、底部 PITCH 数值胶囊（固定，无效时显示
// "等待姿态"——不伪装读数，与 Accessible 语义同源）。
//
// 实现选型：声明式 Item 变换（rotation + y）替代原 Canvas 手绘——天地
// 渐变 Rectangle.gradient 原生支持，刻度/准星/胶囊是静态元素，无需逐帧
// 重绘。遥测 100+ 包/秒，显示值仍走 120ms InOutQuad 平滑（与竖条仪表
// 同一惯例，rotation/y 是变换属性不进布局，无绑定环）。
//
// 颜色全部走 Theme HUD 固定令牌（仪表盘不随 UI 主题——暗玻璃军标惯例，
// 天地色是信息编码而非装饰）。
//
// 契约（与 main.qml 绑定、tst_mapqml 锚定一致，重写不得破坏）：
//   property bool valid / real pitch / real roll（度，抬头/右滚为正）。
//   valid=false 必须显示"等待姿态"（不得伪装读数）。
//   Accessible 语义层报告姿态值或"等待姿态数据"。
Rectangle {
    id: root

    property real pitch: 0
    property real roll: 0
    property bool valid: true

    // 俯仰灵敏度（px/°）：±20° 刻度梯约占盘面 60% 高（参考代码 1.6px/°
    // 对应 ~110px 盘，按比例随盘高换算，大字档/大屏档不挤刻度）
    readonly property real pitchSensitivity: height / 66

    implicitWidth: 106
    implicitHeight: 106
    radius: 6
    color: Theme.hudPanel
    border.width: 1
    border.color: Theme.hudBezel
    clip: true

    // 显示值平滑（原组件同款：120ms InOutQuad；roll ±180 过顶跳变即物理
    // 真实，不解缠）
    property real _dispPitch: valid ? pitch : 0
    property real _dispRoll: valid ? roll : 0
    Behavior on _dispPitch { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }
    Behavior on _dispRoll { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

    // 读屏可达：状态经 Accessible 语义层报告，读数与"等待姿态"互斥
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? "姿态指示器：俯仰 " + Math.round(pitch) + " 度，横滚 " + Math.round(roll) + " 度"
        : "姿态指示器：等待姿态数据"

    // ================= 1. 姿态运动层（天地 + 地平线 + 俯仰刻度） =================
    Item {
        id: attitudeLayer
        anchors.fill: parent
        // 核心变换：滚转旋转（旋转中心=盘几何中心）+ 俯仰平移（抬头地平线下移）。
        // 平移走 Translate——anchors.fill 钉住 x/y，直接赋 y 与锚定冲突
        //（Qt 5.12 锚定项几何不可写）
        rotation: -root._dispRoll
        transform: Translate { y: root._dispPitch * root.pitchSensitivity }

        // 天地渐变（宽 2.4 倍、高 3 倍覆盖大姿态与滚转角；0.49/0.51 让
        // 地平线色带留出 1.5px 白线位）
        Rectangle {
            anchors.centerIn: parent
            width: parent.width * 2.4
            height: parent.height * 3
            gradient: Gradient {
                GradientStop { position: 0.0;  color: Theme.hudSkyTop }
                GradientStop { position: 0.49; color: Theme.hudSkyBottom }
                GradientStop { position: 0.51; color: Theme.hudGroundTop }
                GradientStop { position: 1.0;  color: Theme.hudGroundBottom }
            }
        }

        // 地平线（白色细实线，随层运动）
        Rectangle {
            anchors.centerIn: parent
            width: parent.width * 2.4
            height: 1.5
            color: Theme.hudPrimary
        }

        // 俯仰刻度梯：±10/±20 对称（数字-横线-数字），精确落在
        // deg × pitchSensitivity 偏移位；±20 弱档（余光层），±10 主判读
        Repeater {
            model: [20, 10, -10, -20]
            // 显式 x/y 定位（Qt 5.12 坑：anchors.centerOffset 是 QPointF
            // 值类型，其 .y 子属性不可写——实测加载失败；锚定项直接赋 y
            // 同样冲突，故用几何中心 + 偏移算式）
            Row {
                x: (attitudeLayer.width - width) / 2
                y: attitudeLayer.height / 2 - height / 2 - modelData * root.pitchSensitivity
                spacing: Theme.spaceXS
                readonly property bool dim: Math.abs(modelData) === 20
                Text {
                    text: Math.abs(modelData)
                    font.pixelSize: 8
                    font.family: Theme.fontFamilyMono
                    font.bold: !parent.dim
                    color: Theme.hudMinor
                    opacity: parent.dim ? 0.6 : 1.0
                }
                Rectangle {
                    width: parent.dim ? 28 : 24
                    height: 1
                    anchors.verticalCenter: parent.verticalCenter
                    color: parent.dim ? Theme.hudMinor : Theme.hudPrimary
                    opacity: parent.dim ? 0.6 : 1.0
                }
                Text {
                    text: Math.abs(modelData)
                    font.pixelSize: 8
                    font.family: Theme.fontFamilyMono
                    font.bold: !parent.dim
                    color: Theme.hudMinor
                    opacity: parent.dim ? 0.6 : 1.0
                }
            }
        }
    }

    // ================= 2. 固定指示层 =================

    // 2.1 顶部滚转刻度弧（±30° 弧段）+ 青色中央指针（参考代码同款几何）
    Canvas {
        id: rollArc
        anchors { top: parent.top; topMargin: 2; horizontalCenter: parent.horizontalCenter }
        width: Math.round(root.width * 0.72)
        height: 18
        antialiasing: true
        onWidthChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)
            var cx = width / 2
            ctx.strokeStyle = Theme.hudMinor.toString()
            ctx.lineWidth = 1
            ctx.beginPath()
            ctx.arc(cx, height + 8, 22, Math.PI * 1.25, Math.PI * 1.75)
            ctx.stroke()
            ctx.fillStyle = Theme.hudCyan.toString()
            ctx.beginPath()
            ctx.moveTo(cx, 2)
            ctx.lineTo(cx - 3, 7)
            ctx.lineTo(cx + 3, 7)
            ctx.closePath()
            ctx.fill()
        }
    }

    // 2.2 机身参考准星（固定中心，琥珀色双翼 + 中心环——最不能丢的元素）
    Item {
        anchors.centerIn: parent
        width: Math.round(root.width * 0.47)
        height: 10
        Rectangle {
            anchors { left: parent.left; verticalCenter: parent.verticalCenter }
            width: Math.round(parent.width * 0.32); height: 2
            radius: 1
            color: Theme.hudWarning
        }
        Rectangle {
            anchors.centerIn: parent
            width: 6; height: 6; radius: 3
            color: "transparent"
            border.color: Theme.hudWarning
            border.width: 1.5
        }
        Rectangle {
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            width: Math.round(parent.width * 0.32); height: 2
            radius: 1
            color: Theme.hudWarning
        }
    }

    // 2.3 底部俯仰数值胶囊（有效=PITCH 读数 + 青色锚点描边；
    // 无效="等待姿态" + 中性描边——同位互斥，不伪装读数）
    Rectangle {
        anchors {
            bottom: parent.bottom; bottomMargin: 6
            horizontalCenter: parent.horizontalCenter
        }
        width: pitchReadout.implicitWidth + 16
        height: 18
        radius: 3
        color: Theme.hudMask
        border.width: 1
        border.color: root.valid ? Theme.hudCyan : Theme.hudBezel
        Text {
            id: pitchReadout
            anchors.centerIn: parent
            text: root.valid
                  ? "PITCH " + (root.pitch >= 0 ? "+" : "") + root.pitch.toFixed(1) + "°"
                  : "等待姿态"
            font.pixelSize: 9
            font.bold: true
            font.family: Theme.fontFamilyMono
            color: Theme.hudPrimary
        }
    }
}
