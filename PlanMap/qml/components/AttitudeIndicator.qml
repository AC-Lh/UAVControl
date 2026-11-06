import QtQuick 2.12

// 姿态仪（ADI，2026-10-21 纯色换版 + 滚转弧去 Canvas）。
//
// 形态（用户参考图定稿，QGC 风格纯色人工地平线）：天蓝 / 橙地纯色平涂
// + 绿色地平线带（弃天地渐变——对齐"禁止渐变"硬约束；具体色值统一走
// Theme.hudSky/hudGround/hudHorizonGreen，2026-11-05 已随全局降饱和
// 压暗一档，勿在本文件写字面量）；±10/±20 对称俯仰刻度梯（随姿态旋转平移）；
// 顶部滚转刻度组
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
// 圆角实现（2026-10-21 用户要求"做成圆角"）：Qt 5.12 的 Item.clip 是
// **矩形裁剪**，直接调大 radius 会出现"天地直角溢出盖住圆弧"的脏角
// （天蓝色四角突出到弧外）。三段式方案（零模块依赖，不引
// QtGraphicalEffects/OpacityMask）：
//   1. root 不再 clip（maskRing 需要外扩超界），radius 提到 16；
//   2. attitudeLayer 自身 clip: true——矩形裁剪天地运动层到盘面方形
//     （与原 root clip 行为一致），四角因此被天地色填满；
//   3. maskRing 外扩 7px 的"回"形环（border 即遮罩带）沿弧内缘
//      精确盖掉角部月牙溢出区——环内缘弧与盘面圆弧同心同半径，
//      不遮任何盘面内容；maskColor 默认 Theme.bgDeep（唯一消费方
//      controlPanel 的底色令牌），宿主底色不同时经属性覆盖。
//   4. bezelRing 重描 1px 弧形边框——原 root.border 被天地子项盖住
//      形同虚设，描边移到最上层才真正可见。
// 环外扩 7px < GridLayout 间距 12，不触碰邻件。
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
    // 角部遮罩色 = 宿主背景。当前唯一宿主 controlPanel 底色为
    // Theme.bgDeep（三主题同令牌跟随）；换宿主时消费方覆盖此属性
    property color maskColor: Theme.bgDeep

    // 俯仰灵敏度（px/°）：±20° 刻度梯约占盘面 60% 高，比例随盘高换算
    readonly property real pitchSensitivity: height / 66
    // 圆角半径与遮罩环外扩量：环外扩须 ≥ 角溢出对角距 0.414×radius
    readonly property int cornerRadius: 16
    readonly property int maskOutset: 7

    implicitWidth: 106
    implicitHeight: 106
    radius: cornerRadius
    color: Theme.hudPanel
    clip: false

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
    // clip 与 rotation 必须分层（2026-10-23 仿真测试修复，DronePFD 同步）：
    // QML 的 clip 在 Item 自身坐标系裁剪后再随 Item 整体旋转，clip+rotation
    // 同体会让矩形裁剪框跟着滚转转出盘面——大滚转角时天地色溢出圆弧外
    // （45° 滚转下边缘中点外溢可达 ~0.2×盘宽，固定遮罩环盖不住）。
    // 现 attitudeLayer 只裁剪不旋转，滚转+俯仰变换移入内层 attitudeMover。
    Item {
        id: attitudeLayer
        anchors.fill: parent
        // 矩形裁剪天地运动层到盘面方形（原 root.clip 行为移到这里——
        // root.clip 已放开给 maskRing 外扩让路）。四角月牙溢出区由
        // 末端 maskRing 沿弧遮盖（见文件头"圆角实现"）。
        clip: true

        // 核心变换：滚转旋转（旋转中心=盘几何中心）+ 俯仰平移（抬头地平线下移）。
        // 平移走 Translate——anchors.fill 钉住 x/y，直接赋 y 与锚定冲突
        //（Qt 5.12 锚定项几何不可写）
        Item {
            id: attitudeMover
            anchors.fill: parent
            rotation: -root._dispRoll
            transform: Translate { y: root._dispPitch * root.pitchSensitivity }

            // 天（纯色平涂，宽 2.4 倍、高 6 倍——高须覆盖旋转后方形裁剪窗
            // 角距（0.707×盘宽）加俯仰平移（±90° ≈1.36×盘高），原 3 倍
            // 在大俯仰角下露底色，6 倍覆盖到 ±150° 俯仰）
            Rectangle {
                anchors.centerIn: parent
                width: parent.width * 2.4
                height: parent.height * 6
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

            // 俯仰刻度梯（2026-10-22 参考件加密）：每 5° 一格，逢 10° 长线并
            // 左右两侧标数（数字-横线-数字，参考件双侧标数）；精确落在
            // deg × pitchSensitivity 偏移位。±40 覆盖盘面可视范围（198 高、
            // 3px/° ≈ ±33°，留滚转余量），越界项由 attitudeLayer.clip 裁掉。
            Repeater {
                model: 17
                // 显式 x/y 定位（Qt 5.12 坑：anchors.centerOffset 是 QPointF
                // 值类型，其 .y 子属性不可写——实测加载失败；锚定项直接赋 y
                // 同样冲突，故用几何中心 + 偏移算式）
                Row {
                    readonly property int p: (index - 8) * 5
                    readonly property bool major: p % 10 === 0
                    // 0° 由地平线绿带表达，刻度梯不重复画
                    visible: p !== 0
                    x: (attitudeMover.width - width) / 2
                    y: attitudeMover.height / 2 - height / 2 - p * root.pitchSensitivity
                    spacing: Theme.spaceXS
                    Text {
                        visible: parent.major
                        text: Math.abs(parent.p)
                        font.pixelSize: Theme.fontGaugeTick
                        font.family: Theme.fontFamilyMono
                        color: Theme.hudPrimary
                    }
                    Rectangle {
                        width: parent.major ? Math.round(root.width * 0.17)
                                            : Math.round(root.width * 0.07)
                        height: parent.major ? 2 : 1
                        anchors.verticalCenter: parent.verticalCenter
                        color: Theme.hudPrimary
                        opacity: parent.major ? 1.0 : 0.55
                    }
                    Text {
                        visible: parent.major
                        text: Math.abs(parent.p)
                        font.pixelSize: Theme.fontGaugeTick
                        font.family: Theme.fontFamilyMono
                        color: Theme.hudPrimary
                    }
                }
            }
        }
    }

    // ================= 2. 固定指示层 =================

    // 2.0 滚转弧轨（2026-10-22 参考件）：±45° 连续弧线，用 24 段短线段
    //     沿刻度圆拼接（每段 3.75°，段长略大于弧长形成重叠，视觉连续）。
    //     与刻度同一"容器底边钉盘心 + 绕底边中点旋转"手法，零新模块。
    Repeater {
        model: 24
        Item {
            width: 2
            height: root.height / 2 - 4
            x: root.width / 2 - width / 2
            y: 4
            transformOrigin: Item.Bottom
            // 段中心角：-45 + (index+0.5) × 3.75
            rotation: -45 + (index + 0.5) * 3.75
            Rectangle {
                anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
                width: 1.5
                height: Math.max(4, Math.round(root.height / 2 * 0.075))
                color: Theme.hudBezel
            }
        }
    }

    // 2.1 顶部滚转刻度组（±45° 每 15° 一根，声明式旋转委托，零 Canvas）
    //     手法：容器 Item 底边钉盘心、高=半径，rotation 绕底边中点 → 顶端的
    //     短刻度精确落在刻度圆上（transformOrigin Item.Bottom 是 5.12 合法值）
    Repeater {
        model: [-45, -30, -15, 0, 15, 30, 45]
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

    // 2.2 滚转指针（三角，随 _dispRoll 旋转；深蓝在亮蓝天空上的视线锚点）
    Item {
        width: 14
        height: root.height / 2 - 4
        x: root.width / 2 - width / 2
        y: 4
        transformOrigin: Item.Bottom
        rotation: -root._dispRoll
        visible: root.valid
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            y: 0
            text: "▲"
            font.pixelSize: Math.max(Theme.fontGaugeTick, Math.round(root.width * 0.08))
            font.family: Theme.fontFamilyMono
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

    // ================= 3. 圆角遮罩与描边（见文件头"圆角实现"） =================

    // 回形遮罩环：border 带即遮罩——外扩 maskOutset、radius 同步加大，
    // border 向内涂 maskOutset 后内缘 = 尺寸 root、radius cornerRadius
    // 的圆角矩形（与盘面弧同心同半径），恰好只盖住四角月牙溢出区，
    // 不遮任何盘面内容。放在固定指示层之后（环体不与盘内元素重叠）。
    Rectangle {
        x: -root.maskOutset
        y: -root.maskOutset
        width: root.width + root.maskOutset * 2
        height: root.height + root.maskOutset * 2
        radius: root.cornerRadius + root.maskOutset
        color: "transparent"
        border.width: root.maskOutset
        border.color: root.maskColor
    }

    // 弧形描边环：root.border 会被天地子项盖住（子项恒画在父 paint 之上），
    // 描边移到最上层才真正可见——直段与弧段全周 1px hudBezel。
    Rectangle {
        anchors.fill: parent
        radius: root.cornerRadius
        color: "transparent"
        border.width: 1
        border.color: Theme.hudBezel
    }
}
