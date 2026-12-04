import QtQuick 2.12

// 主飞行显示 PFD（2026-10-22 用户要求：删除原 PFD 仪表行，移植参考件
// DronePFD.qml 源码，按右栏可用高度等比缩放）。
//
// 移植边界（用户授权：保留参考件结构，合规改造视觉）：
//   · Window → Item；标题栏/时钟/SIM 角标/FMA 模式条不移植——前两者是
//     窗口 chrome，后两者与顶栏/机群列同源双显（同屏去重硬约束）。
//   · 天地渐变 → Theme.hudSky/hudGround 纯色 + hudHorizonGreen 地平线带
//     （2026-10-21 纯色定稿，禁渐变）；外发光/投影/径向柔光全部删除。
//   · QtQuick.Shapes（三角/斜线）→ 声明式 Rectangle + Text 字形；
//     QtGraphicalEffects（投影/发光/蒙版）→ 遮罩环三段式。
//   · 硬编码色值 → Theme 令牌；等宽字体字面量 → Theme.fontFamilyMono；字号以
//     参考件 500 高设计基准等比缩放，带 Theme 令牌下限。
//   · 底部航向带不移植：航向由导航行 CompassGauge 承担（2026-10-21 定稿），
//     同屏双显违反去重约束；右栏 <600 窄档由本组件整体兜底。
//   · 每个分区保留 valid 指示（读数 "—"/"--"、当前值指示线/三角隐藏、
//     "等待姿态"胶囊；2026-10-24 用户决策去掉整面暗遮罩——无效态靠
//     读数占位与指示线隐藏表达，刻度骨架照常）与 Accessible 语义
//     （参考件无此层，按项目铁律补齐）。
//
// 2026-10-22 刻度辨识度强化（用户反馈"刻度刻画不好、辨识度低"）：
//   · 刻度线整数像素取整——原 yC-0.5 半像素定位遇遥测小数恒跨两像素，
//     1px 线渲染成 50% 灰雾，从未清晰过；取整后静止态锐利，滚动态
//     整像素步进是卷动带惯例。
//   · 主刻度数字升 fontGaugeReadout/hudPrimary（数字是带上首要信息，
//     不再借用次级色）；次刻度加长 7→9；边缘淡出下限 0.15→0.4。
//   · 滚转弧轨 hudBezel→hudMinor（bezel 对暗盘 ~2.2:1 几乎不可见）。
//
// 2026-10-22 飞行态姿态溢出修复（用户反馈"模拟飞行姿态仪溢出"）：
//   · adi 角部补遮罩环（三段式，先例 AttitudeIndicator 2026-10-21）——
//     attLayer 矩形 clip 随滚转旋转，天地方角探出盘面弧且旋转越大外扫
//     越远；移植时 maskOutset 常量预留了但环本体漏移植，补齐
//     （maskColor = 宿主底 Theme.bgDeep，不引 QtGraphicalEffects）。
//
// 2026-10-22 刻度辨识度二轮强化（用户反馈"刻度线看不清楚"）：
//   · hudMinor 令牌二次提亮 #8C97A6→#A5B1C0（暗盘 ~6.5:1，Theme 同步）；
//   · 空速/高度带次刻度加长 9→12、THR/V/S 次刻度 8→10（长线在暗底更醒目）；
//   · 边缘淡出下限 0.4→0.55（两端刻度不过淡，层次仍保留）。
//
// 布局（参考件比例，以根高为 500 设计基准等比）：
//   [THR] [空速带] [姿态仪(正方形)] [高度带] [V/S]
Item {
    id: root

    // ---- 数据（调用方绑定真实遥测；valid=false 时各分区遮罩）----
    property bool attitudeValid: false
    property bool navigationValid: false
    // 油门独立有效位（2026-10-29 THR 假读数修复）：throttle 唯一来源是
    // VFR_HUD，navigationValid 会被 GLOBAL_POSITION_INT 单独点亮——
    // 飞控不发 VFR_HUD 时 THR 区显示 "—"/隐藏指针，不伪装 0%
    property bool throttleValid: false
    property bool positionValid: false
    property real roll: 0           // 度，右滚为正
    property real pitch: 0          // 度，抬头为正
    property real throttle: 0       // 0~100
    property real speed: 0          // 空速 m/s
    property real altitude: 0       // 海拔 MSL m
    property real climbRate: 0      // m/s

    implicitHeight: 240
    implicitWidth: Math.round(_thrW + _spdW + height + _altW + _vsiW + 4 * _gap)

    // ---- 比例（参考件 500 高设计基准；带宽留可读下限）----
    readonly property real _k: height / 500
    readonly property real _gap: Math.max(4, Math.round(14 * _k))
    readonly property real _thrW: Math.max(24, Math.round(32 * _k))
    readonly property real _spdW: Math.max(40, Math.round(110 * _k))
    // V/S 下限 30：24 宽会把顶部带符号读数（"+0.0"）裁成 "0.0"，
    // 参考件同区宽 34@500（≈17@248），字号可读优先于等比
    readonly property real _vsiW: Math.max(30, Math.round(34 * _k))
    readonly property real _altW: _spdW
    readonly property int _corner: Math.max(6, Math.round(28 * _k))

    // 带符号一位小数：|v|<0.05 归零——遥测在 0 附近抖动时
    // toFixed(1) 会产出 "-0.0"，读数框里是伪精度
    function signed1(v) {
        if (Math.abs(v) < 0.05) return "0.0"
        return (v > 0 ? "+" : "") + v.toFixed(1)
    }

    Accessible.role: Accessible.Graphic
    Accessible.name: attitudeValid
        ? "主飞行显示：俯仰 " + Math.round(pitch) + " 度，横滚 " + Math.round(roll)
          + " 度，空速 " + speed.toFixed(1) + " 米每秒，高度 " + Math.round(altitude) + " 米"
        : "主飞行显示：等待姿态数据"

    Row {
        anchors.fill: parent
        spacing: root._gap

        // ================= 最左：油门刻度带（参考件 THR）=================
        Item {
            width: root._thrW
            height: root.height

            Accessible.role: Accessible.Graphic
            Accessible.name: root.throttleValid
                ? "油门 " + Math.round(root.throttle) + " %"
                : "油门：无数据"

            Rectangle {
                id: thrPanel
                anchors.fill: parent
                radius: root._corner
                color: Theme.gaugePanel
                border.width: 1
                border.color: Theme.gaugeBezel
                clip: true

                Text {
                    id: thrReadout
                    anchors { top: parent.top; topMargin: 2; horizontalCenter: parent.horizontalCenter }
                    text: root.throttleValid ? Math.round(root.throttle) : "—"
                    font.pixelSize: Theme.fontGaugeTick
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: root.throttleValid
                           ? (root.throttle > 90 ? Theme.warning : Theme.gaugeTickPri)
                           : Theme.gaugeTickSec
                }
                Text {
                    id: thrLabel
                    anchors { bottom: parent.bottom; bottomMargin: 2; horizontalCenter: parent.horizontalCenter }
                    text: "THR"
                    font.pixelSize: Theme.fontGaugeTick
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: Theme.gaugeTickSec
                }

                // 标尺：0/50/100 刻度 + 50% 悬停参考线 + 指针
                Item {
                    id: thrScale
                    anchors { top: thrReadout.bottom; bottom: thrLabel.top; left: parent.left; right: parent.right
                              topMargin: 3; bottomMargin: 3 }

                    function yOf(v) {
                        var f = Math.max(0, Math.min(1, v / 100))
                        return 2 + (height - 4) * (1 - f)
                    }

                    Repeater {
                        model: [0, 50, 100]
                        Rectangle {
                            x: thrScale.width - (modelData === 50 ? 12 : 10)
                            y: Math.round(thrScale.yOf(modelData)) - 1
                            width: modelData === 50 ? 12 : 10
                            height: 2
                            color: modelData === 50 ? Theme.gaugeTickPri : Theme.gaugeTickSec
                        }
                    }
                    // 悬停位参考线（参考件 "50% 悬停" 的线化表达——24px 宽
                    // 放不下文字标签，改全宽中性线）
                    Rectangle {
                        x: 0
                        width: thrScale.width
                        height: 1
                        y: Math.round(thrScale.yOf(50))
                        color: Theme.gaugeTickSec
                        opacity: 0.45
                    }
                    // 当前油门：横线 + 右缘三角（参考件指针形态）
                    Rectangle {
                        visible: root.throttleValid
                        x: 0
                        width: Math.max(0, thrScale.width - 7)
                        height: 2
                        y: Math.round(thrScale.yOf(root.throttle)) - 1
                        color: root.throttle > 90 ? Theme.warning : Theme.info
                    }
                    Text {
                        visible: root.throttleValid
                        x: thrScale.width - 7
                        y: Math.round(thrScale.yOf(root.throttle)) - height / 2
                        text: "▶"
                        font.pixelSize: Theme.fontGaugeTick
                        font.family: Theme.fontFamilyMono
                        color: root.throttle > 90 ? Theme.warning : Theme.info
                    }
                }

                // 无效态（2026-10-24 用户决策去遮罩）：读数 "—"+灰、当前
                // 油门线/三角上方 visible 门控隐藏，标尺骨架照常——不再
                // 整面暗遮罩（原 hudMask"无数据"块已删）。
                // 立体边框二轮加强（2026-10-24）：双线 bezel（外 gaugeBezel +
                // 内亮环全周）+ 上/左内影、下/右内光（角部内缩 2px 防伸出
                // 圆角）——凹陷井方向光感，低透明平色叠层非渐变
                Rectangle {
                    anchors { fill: parent; margins: 1 }
                    radius: parent.radius - 1
                    color: "transparent"
                    border.width: 1
                    border.color: Theme.gaugeWellRim
                }
                Rectangle {
                    anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                    height: 1
                    color: Theme.gaugeWellShadowTop
                }
                Rectangle {
                    anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                    width: 1
                    color: Theme.gaugeWellShadowLeft
                }
                Rectangle {
                    anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                    height: 1
                    color: Theme.gaugeWellLightBottom
                }
                Rectangle {
                    anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                    width: 1
                    color: Theme.gaugeWellLightRight
                }
            }
        }

        // ================= 左：空速带（参考件滑尺）=================
        Item {
            width: root._spdW
            height: root.height

            Accessible.role: Accessible.Graphic
            Accessible.name: root.navigationValid
                ? "空速 " + root.speed.toFixed(1) + " 米每秒"
                : "空速：无数据"

            Rectangle {
                id: spdPanel
                anchors.fill: parent
                radius: root._corner
                color: Theme.gaugePanel
                border.width: 1
                border.color: Theme.gaugeBezel
                clip: true

                readonly property real yTop: 16
                readonly property real yBot: height - 6
                readonly property real pxPer: (yBot - yTop) / 20
                property real _disp: root.navigationValid ? root.speed : 0
                Behavior on _disp { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

                function yOf(v) { return (yTop + yBot) / 2 - (v - _disp) * pxPer }
                // 刻度边缘淡出（参考件细节）：离中心越远越淡；下限 0.55——
                // 淡出是层次不是消失（原 0.15→0.4→0.55 两轮用户反馈上调）
                function edgeFade(yc) {
                    var half = (yBot - yTop) / 2
                    var d = Math.abs(yc - (yTop + yBot) / 2) / Math.max(1, half - 14)
                    return Math.max(0.55, 1 - d * d)
                }

                // 顶部标签
                Text {
                    anchors { top: parent.top; topMargin: 2; horizontalCenter: parent.horizontalCenter }
                    text: "ASPD"
                    font.pixelSize: Theme.fontGaugeTick
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: Theme.gaugeTickSec
                }

                // 刻度：窗 ±10 m/s，1 m/s 一格，5 m/s 主刻度带数字。
                // 整数像素取整（y=round(yC)）：半像素定位遇遥测小数恒为
                // 模糊灰线；主刻度 2px 厚，数字升 fontGaugeReadout/hudPrimary
                Repeater {
                    model: 21
                    Item {
                        readonly property int v: Math.ceil(spdPanel._disp - 10) + index
                        readonly property bool major: v % 5 === 0
                        readonly property real yC: spdPanel.yOf(v)
                        width: spdPanel.width
                        y: 0
                        visible: yC > spdPanel.yTop - 6 && yC < spdPanel.yBot + 6
                        opacity: spdPanel.edgeFade(yC)

                        Rectangle {
                            // 刻度长随 _k 缩放（同高度带：46/36×_k，2026-10-23 二次加长）
                            x: parent.width - (parent.major ? Math.max(12, Math.round(46 * root._k))
                                                            : Math.max(10, Math.round(36 * root._k)))
                            y: parent.major ? Math.round(parent.yC) - 1 : Math.round(parent.yC)
                            width: parent.major ? Math.max(12, Math.round(46 * root._k))
                                                : Math.max(10, Math.round(36 * root._k))
                            height: parent.major ? 2 : 1
                            color: parent.major ? Theme.gaugeTickPri : Theme.gaugeTickSec
                        }
                        Text {
                            visible: parent.major
                            x: 4
                            y: Math.round(parent.yC - height / 2)
                            text: parent.v
                            font.pixelSize: Theme.fontGaugeReadout
                            font.family: Theme.fontFamilyMono
                            color: Theme.gaugeTickPri
                        }
                    }
                }

                // 中央指针线（读数框盖住中段，线在两侧露出；无效时隐藏——
                // 去遮罩后若常亮会伪装成"0 m/s 实时读数"，2026-10-24）
                Rectangle {
                    visible: root.navigationValid
                    anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
                    height: 2
                    color: Theme.info
                }

                // 中央读数框（铺满盘内，右缘三角指标尺方向）
                Rectangle {
                    anchors.centerIn: parent
                    width: parent.width - 4; height: 20
                    radius: 4
                    color: Theme.gaugePanel
                    border.width: 1
                    border.color: root.navigationValid ? Theme.info : Theme.gaugeBezel

                    Text {
                        anchors.centerIn: parent
                        anchors.horizontalCenterOffset: -3
                        text: root.navigationValid ? root.speed.toFixed(1) : "--"
                        font.pixelSize: Theme.fontGaugeReadout; font.bold: true
                        font.family: Theme.fontFamilyMono
                        color: root.navigationValid ? Theme.gaugeTickPri : Theme.gaugeTickSec
                    }
                    Text {
                        anchors { right: parent.right; rightMargin: 1; verticalCenter: parent.verticalCenter }
                        text: "▶"
                        font.pixelSize: Theme.fontGaugeTick
                        font.family: Theme.fontFamilyMono
                        color: root.navigationValid ? Theme.info : Theme.gaugeTickSec
                    }
                }

                // 无效态（2026-10-24 用户决策去遮罩）：读数框 "--"+灰边、
                // 中央指针线隐藏，刻度骨架照常——原 hudMask"ASPD --"
                // 整面块已删。
                // 立体边框二轮加强（同 THR 井：内亮环 + 上/左影下/右光）
                Rectangle {
                    anchors { fill: parent; margins: 1 }
                    radius: parent.radius - 1
                    color: "transparent"
                    border.width: 1
                    border.color: Theme.gaugeWellRim
                }
                Rectangle {
                    anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                    height: 1
                    color: Theme.gaugeWellShadowTop
                }
                Rectangle {
                    anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                    width: 1
                    color: Theme.gaugeWellShadowLeft
                }
                Rectangle {
                    anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                    height: 1
                    color: Theme.gaugeWellLightBottom
                }
                Rectangle {
                    anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                    width: 1
                    color: Theme.gaugeWellLightRight
                }
            }
        }

        // ================= 中：姿态仪（参考件方形地平仪）=================
        Item {
            id: adi
            width: root.height
            height: root.height

            // 俯仰灵敏度（参考件 500 高 ppd=7 ≈ 高/71；项目姿态仪惯例
            // 高/66，这里沿项目口径——240 高下约 3.6px/°）
            readonly property real sens: height / 66
            property real _dispPitch: root.attitudeValid ? root.pitch : 0
            property real _dispRoll: root.attitudeValid ? root.roll : 0
            Behavior on _dispPitch { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }
            Behavior on _dispRoll { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

            readonly property int maskOutset: Math.max(3, Math.round(root._corner * 0.42))

            Accessible.role: Accessible.Graphic
            Accessible.name: root.attitudeValid
                ? "姿态指示器：俯仰 " + Math.round(root.pitch) + " 度，横滚 " + Math.round(root.roll) + " 度"
                : "姿态指示器：等待姿态数据"

            // 盘面底色（圆角矩形，参考件外壳）
            Rectangle {
                anchors.fill: parent
                radius: root._corner
                color: Theme.gaugePanel
            }

            // ---- 姿态运动层（纯色天地 + 地平线带 + 俯仰刻度）----
            // clip 与 rotation 必须分层（2026-10-23 仿真测试修复）：QML 的
            // clip 在 Item 自身坐标系裁剪后再随 Item 整体旋转，clip+rotation
            // 同体会让矩形裁剪框跟着滚转转出盘面——大滚转角时天地色溢出
            // 圆弧外（45° 滚转下边缘中点外溢可达 ~0.2×盘宽，固定遮罩环
            // 盖不住）。现 attLayer 只裁剪不旋转，滚转+俯仰变换移入内层
            // attMover（变换组合顺序与原同体写法一致，显示行为不变）。
            Item {
                id: attLayer
                anchors.fill: parent
                clip: true

                Item {
                    id: attMover
                    anchors.fill: parent
                    rotation: -adi._dispRoll
                    transform: Translate { y: adi._dispPitch * adi.sens }

                    // 天地矩形 2.4×6 倍盘面：旋转后须完整盖住方形裁剪窗
                    //（窗角距盘心 0.707×盘宽）加俯仰平移（±90° 平移
                    // ≈1.36×盘高）——原 3 倍高在大俯仰角下会露底色，6 倍
                    // 覆盖到 ±150° 俯仰。
                    Rectangle {
                        anchors.centerIn: parent
                        width: parent.width * 2.4
                        height: parent.height * 6
                        color: Theme.hudSky
                        Rectangle {
                            anchors { top: parent.verticalCenter; left: parent.left; right: parent.right }
                            height: parent.height / 2
                            color: Theme.hudGround
                        }
                        Rectangle {
                            anchors { top: parent.verticalCenter; topMargin: -2; left: parent.left; right: parent.right }
                            height: 4
                            color: Theme.hudHorizonGreen
                        }
                    }

                // 俯仰刻度梯（每 5° 一格，逢 10° 长线 + 双侧标数）
                Repeater {
                    model: 17
                    Row {
                        readonly property int p: (index - 8) * 5
                        readonly property bool major: p % 10 === 0
                        visible: p !== 0
                        x: (attMover.width - width) / 2
                        y: attMover.height / 2 - height / 2 - p * adi.sens
                        spacing: Theme.spaceXS
                        Text {
                            visible: parent.major
                            text: Math.abs(parent.p)
                            font.pixelSize: Theme.fontGaugeReadout
                            font.family: Theme.fontFamilyMono
                            color: Theme.hudPrimary
                        }
                        Rectangle {
                            width: parent.major ? Math.round(adi.width * 0.17)
                                                : Math.round(adi.width * 0.09)
                            height: 2
                            anchors.verticalCenter: parent.verticalCenter
                            color: Theme.hudPrimary
                            opacity: parent.major ? 1.0 : 0.7
                        }
                        Text {
                            visible: parent.major
                            text: Math.abs(parent.p)
                            font.pixelSize: Theme.fontGaugeReadout
                            font.family: Theme.fontFamilyMono
                            color: Theme.hudPrimary
                        }
                    }
                }
                }
            }

            // 角部遮罩环（三段式，先例 AttitudeIndicator 2026-10-21）：attLayer
            // 的 clip 是矩形裁剪且裁剪框随滚转旋转——天地方角探出盘面弧，
            // 旋转越大角部外扫越远（2026-10-22 用户报"模拟飞行姿态仪溢出"；
            // 移植时 maskOutset 常量预留了但环本体漏移植，此为补齐）。环外扩
            // maskOutset、内缘弧与盘面弧同心同半径，只盖角部月牙与盘外带，
            // 不遮任何盘面内容；maskColor 取宿主 controlPanel 底色 Theme.bgDeep
            // （本组件根为透明 Item，月牙区露出的是宿主底）。
            Rectangle {
                anchors.centerIn: parent
                width: parent.width + 2 * adi.maskOutset
                height: parent.height + 2 * adi.maskOutset
                radius: root._corner + adi.maskOutset
                color: "transparent"
                border.width: adi.maskOutset
                border.color: Theme.bgDeep
            }

            // ---- 滚转弧轨（±45°，12 段短线段拼连续弧）----
            // hudMinor：原 hudBezel 对暗盘对比仅 ~2.2:1，弧轨形同虚设。
            // 24 段（3.75° 间距）过密显得糊成一片（2026-10-23 用户反馈
            // "上弯形刻度过于密集影响观感"），减半到 12 段（7.5° 间距），
            // 与 15° 滚转刻度错档呼吸
            Repeater {
                model: 12
                Item {
                    width: 2
                    height: adi.height / 2 - 4
                    x: adi.width / 2 - width / 2
                    y: 4
                    transformOrigin: Item.Bottom
                    rotation: -45 + (index + 0.5) * 7.5
                    Rectangle {
                        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
                        width: 2
                        height: Math.max(4, Math.round(adi.height / 2 * 0.075))
                        color: Theme.hudMinor
                    }
                }
            }

            // ---- 滚转刻度（±45° 每 15° 一根）----
            Repeater {
                model: [-45, -30, -15, 0, 15, 30, 45]
                Item {
                    id: rollTick
                    width: 2
                    height: adi.height / 2 - 4
                    x: adi.width / 2 - width / 2
                    y: 4
                    transformOrigin: Item.Bottom
                    rotation: modelData
                    Rectangle {
                        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
                        width: 2
                        height: rollTick.modelData === 0 ? 12 : 9
                        radius: 1
                        color: rollTick.modelData === 0 ? Theme.hudPrimary : Theme.hudMinor
                    }
                }
            }

            // ---- 滚转指针（三角，随滚转旋转）----
            Item {
                width: 14
                height: adi.height / 2 - 4
                x: adi.width / 2 - width / 2
                y: 4
                transformOrigin: Item.Bottom
                rotation: -adi._dispRoll
                visible: root.attitudeValid
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 0
                    text: "▲"
                    font.pixelSize: Math.max(Theme.fontGaugeTick, Math.round(adi.width * 0.07))
                    font.family: Theme.fontFamilyMono
                    color: Theme.hudPointerDark
                }
            }

            // ---- 机身参考准星（固定中心，琥珀双翼 + 中心环）----
            Item {
                anchors.centerIn: parent
                width: Math.round(adi.width * 0.47)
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

            // ---- 底部俯仰读数胶囊（有效=PITCH 读数；无效="等待姿态"）----
            Rectangle {
                anchors {
                    bottom: parent.bottom; bottomMargin: 4
                    horizontalCenter: parent.horizontalCenter
                }
                width: pitchReadout.implicitWidth + 14
                height: 20
                radius: 4
                color: Theme.hudMask
                border.width: 1
                border.color: root.attitudeValid ? Theme.hudCyan : Theme.hudBezel
                Text {
                    id: pitchReadout
                    anchors.centerIn: parent
                    text: root.attitudeValid
                          ? "PITCH " + root.signed1(root.pitch) + "°"
                          : "等待姿态"
                    font.pixelSize: Theme.fontGaugeReadout
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: Theme.hudPrimary
                }
            }

            // ---- 圆角遮罩环（盖住四角天地月牙溢出，见 AttitudeIndicator
            //      文件头"圆角实现"；遮罩色取宿主 controlPanel 底色）----
            Rectangle {
                x: -adi.maskOutset
                y: -adi.maskOutset
                width: adi.width + adi.maskOutset * 2
                height: adi.height + adi.maskOutset * 2
                radius: root._corner + adi.maskOutset
                color: "transparent"
                border.width: adi.maskOutset
                border.color: Theme.bgDeep
            }
            // ---- 弧形描边环（最上层才可见）----
            Rectangle {
                anchors.fill: parent
                radius: root._corner
                color: "transparent"
                border.width: 1
                border.color: Theme.gaugeBezel
            }
        }

        // ================= 右：高度带（参考件滑尺 + 升降速度另列）=================
        Item {
            width: root._altW
            height: root.height

            Accessible.role: Accessible.Graphic
            Accessible.name: root.positionValid
                ? "高度 " + root.altitude.toFixed(1) + " 米"
                : "高度：无数据"

            Rectangle {
                id: altPanel
                anchors.fill: parent
                radius: root._corner
                color: Theme.gaugePanel
                border.width: 1
                border.color: Theme.gaugeBezel
                clip: true

                readonly property real yTop: 16
                readonly property real yBot: height - 6
                readonly property real windowM: 25
                readonly property real pxPer: (yBot - yTop) / (2 * windowM)
                property real _disp: root.positionValid ? root.altitude : 0
                Behavior on _disp { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }
                // 整数分裂（2026-10-23 高度带掉帧修复）：高度带 51 格 +
                // 4.4px/m，连续 _disp 驱动时每个动画帧重估全部 delegate 的
                // m/几何/显隐并逐米跨越重排版数字，120Hz 屏 8.33ms 帧预算
                // 下掉帧（空速带 21 格、10.9px/(m/s)，压力仅约 1/4 所以不
                // 卡）。现 m/文字/几何只随整数跨越（_dispInt）重估，连续
                // 运动交给刻度容器单个 Translate（每帧一次 GPU 变换）。
                readonly property int _dispInt: Math.round(_disp)
                readonly property real _frac: _disp - _dispInt

                // 整数基准位（不含亚像素部分，亚像素由容器 Translate 提供）
                function yOfBase(m) { return (yTop + yBot) / 2 - (m - _dispInt) * pxPer }
                function edgeFade(yc) {
                    var half = (yBot - yTop) / 2
                    var d = Math.abs(yc - (yTop + yBot) / 2) / Math.max(1, half - 14)
                    return Math.max(0.55, 1 - d * d) // 下限 0.55：淡出是层次不是消失
                }

                Text {
                    anchors { top: parent.top; topMargin: 2; horizontalCenter: parent.horizontalCenter }
                    text: "ALT(MSL)"
                    font.pixelSize: Theme.fontGaugeTick
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: Theme.gaugeTickSec
                }

                // 刻度：窗 ±25m，1m 一格，5m 主刻度带数字（1m 间距仅 ~4.5px，
                // 次刻度保持 1px 整数像素防糊成色带；主刻度 2px + 亮数字）。
                // 结构见 yOfBase/_frac 注释：delegate 定位在整数基准位，
                // 容器 Translate 补亚像素连续运动——每帧仅一次变换更新。
                Item {
                    anchors.fill: parent
                    transform: Translate { y: altPanel._frac * altPanel.pxPer }

                    Repeater {
                        model: 51
                        Item {
                            readonly property int m: altPanel._dispInt - altPanel.windowM + index
                            readonly property bool major: m % 5 === 0
                            readonly property real yC: altPanel.yOfBase(m)
                            // 屏幕位 = 整数基准 + 容器亚像素（显隐/淡出按屏幕位算，
                            // 与视觉一致；几何 y 保持整数基准，每帧零重排）
                            readonly property real yScreen: yC + altPanel._frac * altPanel.pxPer
                            width: altPanel.width
                            y: 0
                            visible: yScreen > altPanel.yTop - 6 && yScreen < altPanel.yBot + 6
                            opacity: altPanel.edgeFade(yScreen)

                            Rectangle {
                                // 刻度长随 _k 缩放（2026-10-23 二次加长：14→18px
                                // 用户实测无感——绝对像素在参考件比例下占比过小；
                                // 现 46/36×_k 在 300 高盘约 28/22px，占带宽
                                // 42%/33%，下限保窄右栏 4 位数字不重叠）
                                x: parent.width - (parent.major ? Math.max(12, Math.round(46 * root._k))
                                                                : Math.max(10, Math.round(36 * root._k)))
                                y: parent.major ? Math.round(parent.yC) - 1 : Math.round(parent.yC)
                                width: parent.major ? Math.max(12, Math.round(46 * root._k))
                                                    : Math.max(10, Math.round(36 * root._k))
                                height: parent.major ? 2 : 1
                                color: parent.major ? Theme.gaugeTickPri : Theme.gaugeTickSec
                            }
                            Text {
                                visible: parent.major
                                x: 4
                                y: Math.round(parent.yC - height / 2)
                            text: parent.m
                            font.pixelSize: Theme.fontGaugeReadout
                            font.family: Theme.fontFamilyMono
                            color: Theme.gaugeTickPri
                            }
                        }
                    }
                }

                // 中央指针线（无效时隐藏——去遮罩后常亮会伪装成
                // "0 m 实时读数"，2026-10-24）
                Rectangle {
                    visible: root.positionValid
                    anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
                    height: 2
                    color: Theme.info
                }

                // 中央读数框（数值 + 升降箭头 + 右缘三角）
                Rectangle {
                    anchors.centerIn: parent
                    width: parent.width - 4; height: 20
                    radius: 4
                    color: Theme.gaugePanel
                    border.width: 1
                    border.color: root.positionValid ? Theme.info : Theme.gaugeBezel

                    Row {
                        anchors.centerIn: parent
                        anchors.horizontalCenterOffset: -3
                        spacing: Theme.spaceTight
                        Text {
                            text: root.positionValid ? root.altitude.toFixed(1) : "--"
                            font.pixelSize: Theme.fontGaugeReadout; font.bold: true
                            font.family: Theme.fontFamilyMono
                            color: root.positionValid ? Theme.gaugeTickPri : Theme.gaugeTickSec
                        }
                        Text {
                            visible: root.positionValid && Math.abs(root.climbRate) > 0.3
                            text: root.climbRate > 0 ? "▲" : "▼"
                            font.pixelSize: Theme.fontGaugeTick
                            color: Theme.info
                        }
                    }
                    Text {
                        anchors { right: parent.right; rightMargin: 1; verticalCenter: parent.verticalCenter }
                        text: "▶"
                        font.pixelSize: Theme.fontGaugeTick
                        font.family: Theme.fontFamilyMono
                        color: root.positionValid ? Theme.info : Theme.gaugeTickSec
                    }
                }

                // 无效态（2026-10-24 用户决策去遮罩）：读数框 "--"+灰边、
                // 中央指针线隐藏，刻度骨架照常——原 hudMask"ALT --"
                // 整面块已删。
                // 立体边框二轮加强（同 THR 井：内亮环 + 上/左影下/右光）
                Rectangle {
                    anchors { fill: parent; margins: 1 }
                    radius: parent.radius - 1
                    color: "transparent"
                    border.width: 1
                    border.color: Theme.gaugeWellRim
                }
                Rectangle {
                    anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                    height: 1
                    color: Theme.gaugeWellShadowTop
                }
                Rectangle {
                    anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                    width: 1
                    color: Theme.gaugeWellShadowLeft
                }
                Rectangle {
                    anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                    height: 1
                    color: Theme.gaugeWellLightBottom
                }
                Rectangle {
                    anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                    width: 1
                    color: Theme.gaugeWellLightRight
                }
            }
        }

        // ================= 最右：升降速度刻度带（参考件 VSI）=================
        Item {
            id: vsi
            width: root._vsiW
            height: root.height

            readonly property bool hasClimb: Math.abs(root.climbRate) > 0.05
            // 配色与 signed1 同一 ±0.05 死区：读数显示 0.0 时不能同时
            // 亮"下降"告警色（-0.02 的噪声抖动不是下降）
            readonly property color levelColor: !root.navigationValid
                ? Theme.gaugeTickSec
                : (root.climbRate > 0.05 ? Theme.success
                   : root.climbRate < -0.05 ? Theme.warning : Theme.info)

            Accessible.role: Accessible.Graphic
            Accessible.name: root.navigationValid
                ? "升降速度 " + root.climbRate.toFixed(1) + " 米每秒"
                : "升降速度：无数据"

            Rectangle {
                id: vsiPanel
                anchors.fill: parent
                radius: root._corner
                color: Theme.gaugePanel
                border.width: 1
                border.color: Theme.gaugeBezel
                clip: true

                Text {
                    id: vsiReadout
                    anchors { top: parent.top; topMargin: 2; horizontalCenter: parent.horizontalCenter }
                    text: root.navigationValid
                          ? root.signed1(root.climbRate)
                          : "—"
                    font.pixelSize: Theme.fontGaugeTick
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: root.navigationValid ? vsi.levelColor : Theme.gaugeTickSec
                }
                Text {
                    id: vsiLabel
                    anchors { bottom: parent.bottom; bottomMargin: 2; horizontalCenter: parent.horizontalCenter }
                    text: "V/S"
                    font.pixelSize: Theme.fontGaugeTick
                    font.bold: true
                    font.family: Theme.fontFamilyMono
                    color: Theme.gaugeTickSec
                }

                // 标尺：±10 m/s，2 m/s 一格
                Item {
                    id: vsiScale
                    anchors { top: vsiReadout.bottom; bottom: vsiLabel.top; left: parent.left; right: parent.right
                              topMargin: 3; bottomMargin: 3 }

                    function yOf(v) {
                        var f = Math.max(0, Math.min(1, (v + 10) / 20))
                        return 2 + (height - 4) * (1 - f)
                    }

                    Repeater {
                        model: 11
                        Rectangle {
                            readonly property real v: -10 + index * 2
                            readonly property bool major: index % 5 === 0
                            x: vsiScale.width - (major ? 12 : 10)
                            y: Math.round(vsiScale.yOf(v)) - 1
                            width: major ? 12 : 10
                            height: 2
                            color: major ? Theme.gaugeTickPri : Theme.gaugeTickSec
                        }
                    }
                    // 零线（平飞参照）
                    Rectangle {
                        x: 0
                        width: vsiScale.width
                        height: 1
                        y: Math.round(vsiScale.yOf(0))
                        color: Theme.gaugeTickPri
                        opacity: 0.5
                    }
                    // 当前升降率：横线 + 右缘三角（按方向着色）
                    Rectangle {
                        visible: root.navigationValid
                        x: 0
                        width: Math.max(0, vsiScale.width - 7)
                        height: 2
                        y: Math.round(vsiScale.yOf(root.climbRate)) - 1
                        color: vsi.hasClimb ? vsi.levelColor : Theme.info
                    }
                    Text {
                        visible: root.navigationValid
                        x: vsiScale.width - 7
                        y: Math.round(vsiScale.yOf(root.climbRate)) - height / 2
                        text: "▶"
                        font.pixelSize: Theme.fontGaugeTick
                        font.family: Theme.fontFamilyMono
                        color: vsi.hasClimb ? vsi.levelColor : Theme.info
                    }
                }

                // 无效态（2026-10-24 用户决策去遮罩）：读数 "—"+灰、当前
                // 升降线/三角上方 visible 门控隐藏，标尺骨架照常——原
                // hudMask"无数据"整面块已删。
                // 立体边框二轮加强（同 THR 井：内亮环 + 上/左影下/右光）
                Rectangle {
                    anchors { fill: parent; margins: 1 }
                    radius: parent.radius - 1
                    color: "transparent"
                    border.width: 1
                    border.color: Theme.gaugeWellRim
                }
                Rectangle {
                    anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                    height: 1
                    color: Theme.gaugeWellShadowTop
                }
                Rectangle {
                    anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                    width: 1
                    color: Theme.gaugeWellShadowLeft
                }
                Rectangle {
                    anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                    height: 1
                    color: Theme.gaugeWellLightBottom
                }
                Rectangle {
                    anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                    width: 1
                    color: Theme.gaugeWellLightRight
                }
            }
        }
    }
}
