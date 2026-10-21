import QtQuick 2.12

// 姿态仪（ADI，2026-10-21 纯色换版 + 滚转弧去 Canvas）。
//
// 形态（用户参考图定稿，QGC 风格纯色人工地平线）：天蓝 #42B9FF / 橙地
// #F95706 纯色平涂 + 绿色地平线带 #27D14A（弃天地渐变——对齐"禁止渐变"
// 硬约束）；±10/±20 对称俯仰刻度梯（随姿态旋转平移）；顶部滚转刻度组
// （-30~30 每 10° 一根，声明式 Repeater+旋转，零 Canvas）+ 深蓝滚转指针
// （亮蓝天空上的锚点，旧青色在亮底糊掉）；中央琥珀色机身准星（固定）、
// 底部 PITCH 数值胶囊（固定，无效时显示"等待姿态"——不伪装读数，与
// Accessible 语义同源）。
//
// 实现选型：全程声明式 Item 变换（rotation + y + Translate）——天地是
// Rectangle 纯色、刻度是 Repeater 委托、指针是旋转 Item，遥测 100+ 包/秒
// 只改变换属性，GPU 合成零重绘（本组件已无 Canvas，主题切换也无需重绘）。
// 显示值仍走 120ms InOutQuad 平滑（与竖条仪表同一惯例，rotation/y 是变换
// 属性不进布局，无绑定环）。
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

    // 俯仰灵敏度（px/°）：±20° 刻度梯约占盘面 60% 高，比例随盘高换算
    readonly property real pitchSensitivity: height / 66

    implicitWidth: 106
    implicitHeight: 106
    radius: 6
    color: Theme.hudPanel
    border.width: 1
    border.color: Theme.hudBezel
    clip: true

    // 显示值平滑（120ms InOutQuad；roll ±180 过顶跳变即物理真实，不解缠）
    property real _dispPitch: valid ? pitch : 0
    property real _dispRoll: valid ? roll : 0
    Behavior on _dispPitch { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }
    Behavior on _dispRoll { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

    // 读屏可达：状态经 Accessible 语义层报告，读数与"等待姿态"互斥
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? "姿态指示器：俯仰 " + Math.round(pitch) + " 度，横滚 " + Math.round(roll) + " 度"
        : "姿态指示器：等待姿态数据"

    // ================= 1. 姿态运动层（纯色天地 + 地平线带 + 俯仰刻度） =================
    Item {
        id: attitudeLayer
        anchors.fill: parent
        // 核心变换：滚转旋转（旋转中心=盘几何中心）+ 俯仰平移（抬头地平线下移）。
        // 平移走 Translate——anchors.fill 钉住 x/y，直接赋 y 与锚定冲突
        //（Qt 5.12 锚定项几何不可写）
        rotation: -root._dispRoll
        transform: Translate { y: root._dispPitch * root.pitchSensitivity }

        // 天（纯色平涂，宽 2.4 倍、高 3 倍覆盖大姿态与滚转角）
        Rectangle {
            anchors.centerIn: parent
            width: parent.width * 2.4
            height: parent.height * 3
            color: Theme.hudSky
            // 地：下半区同尺寸纯色矩形（贴天地上线）
            Rectangle {
                anchors { top: parent.verticalCenter; left: parent.left; right: parent.right }
                height: parent.height / 2
                color: Theme.hudGround
            }
            // 地平线绿带（4px，取代旧白色细线——参考图定稿）
            Rectangle {
                anchors { top: parent.verticalCenter; topMargin: -2; left: parent.left; right: parent.right }
                height: 4
                color: Theme.hudHorizonGreen
            }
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
                    font.pixelSize: Theme.fontGaugeTick
                    font.family: Theme.fontFamilyMono
                    font.bold: !parent.dim
                    color: Theme.hudPrimary
                    opacity: parent.dim ? 0.6 : 1.0
                }
                Rectangle {
                    width: parent.dim ? 28 : 24
                    height: 2
                    radius: 1
                    anchors.verticalCenter: parent.verticalCenter
                    color: Theme.hudPrimary
                    opacity: parent.dim ? 0.6 : 1.0
                }
                Text {
                    text: Math.abs(modelData)
                    font.pixelSize: Theme.fontGaugeTick
                    font.family: Theme.fontFamilyMono
                    font.bold: !parent.dim
                    color: Theme.hudPrimary
                    opacity: parent.dim ? 0.6 : 1.0
                }
            }
        }
    }

    // ================= 2. 固定指示层 =================

    // 2.1 顶部滚转刻度组（±30° 每 10° 一根，声明式旋转委托，零 Canvas）
    //     手法：容器 Item 底边钉盘心、高=半径，rotation 绕底边中点 → 顶端的
    //     短刻度精确落在刻度圆上（transformOrigin Item.Bottom 是 5.12 合法值）
    Repeater {
        model: [-30, -20, -10, 0, 10, 20, 30]
        Item {
            id: rollTick
            width: 2
            height: root.height / 2 - 4
            x: root.width / 2 - width / 2
            y: 4
            transformOrigin: Item.Bottom
            rotation: modelData
            Rectangle {
                anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
                width: rollTick.modelData === 0 ? 2 : 1.5
                height: rollTick.modelData === 0 ? 10 : 7
                radius: 1
                color: rollTick.modelData === 0 ? Theme.hudPrimary : Theme.hudMinor
            }
        }
    }

    // 2.2 滚转指针（随 _dispRoll 旋转的深蓝短杆——亮蓝天空上的视线锚点）
    Item {
        width: 3
        height: root.height / 2 - 4
        x: root.width / 2 - width / 2
        y: 4
        transformOrigin: Item.Bottom
        rotation: -root._dispRoll
        visible: root.valid
        Rectangle {
            anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
            width: 3
            height: 12
            radius: 1.5
            color: Theme.hudPointerDark
        }
    }

    // 2.3 机身参考准星（固定中心，琥珀色双翼 + 中心环——最不能丢的元素）
    Item {
        anchors.centerIn: parent
        width: Math.round(root.width * 0.47)
        height: 10
        Rectangle {
            anchors { left: parent.left; verticalCenter: parent.verticalCenter }
            width: Math.round(parent.width * 0.32); height: 3
            radius: 1.5
            color: Theme.hudGold
        }
        Rectangle {
            anchors.centerIn: parent
            width: 8; height: 8; radius: 4
            color: "transparent"
            border.color: Theme.hudGold
            border.width: 2
        }
        Rectangle {
            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
            width: Math.round(parent.width * 0.32); height: 3
            radius: 1.5
            color: Theme.hudGold
        }
    }

    // 2.4 底部俯仰数值胶囊（有效=PITCH 读数 + 青色锚点描边；
    // 无效="等待姿态" + 中性描边——同位互斥，不伪装读数）
    Rectangle {
        anchors {
            bottom: parent.bottom; bottomMargin: 6
            horizontalCenter: parent.horizontalCenter
        }
        width: pitchReadout.implicitWidth + 16
        height: 22
        radius: 4
        color: Theme.hudMask
        border.width: 1
        border.color: root.valid ? Theme.hudCyan : Theme.hudBezel
        Text {
            id: pitchReadout
            anchors.centerIn: parent
            text: root.valid
                  ? "PITCH " + (root.pitch >= 0 ? "+" : "") + root.pitch.toFixed(1) + "°"
                  : "等待姿态"
            font.pixelSize: Theme.fontGaugeReadout
            font.bold: true
            font.family: Theme.fontFamilyMono
            color: Theme.hudPrimary
        }
    }
}
