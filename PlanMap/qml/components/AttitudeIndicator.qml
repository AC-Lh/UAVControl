import QtQuick 2.12

// 姿态仪（航空电子 PFD 风格，圆形仪表）。
//
// 2026-10 由 QML-Examples-Collection 风格组件完整替换旧实现：
// 天地姿态球随横滚旋转、军标俯仰刻度梯（正俯仰实线/负俯仰虚线端帽）、
// ±30° 俯仰限位告警橙、固定横滚弧 + 随 roll 滑动指针（超限转橙）、
// 金色 W 形机身符号固定中心。纯 Canvas 绘制，无图片素材。
//
// 去装饰化（P3）：初版带"玻璃拟态"装饰——径向渐变底盘、每个刻度的
// 2px 发光、全盘高光/暗角叠加、霓虹青主色。这些是装饰堆料而非判读
// 信息，参考真实 PFD（波音/空客）回归朴素：纯色近黑盘面、白/灰刻度、
// 零发光、1-2px 清晰线条。发光与渐变在强光野外的可读性反而更差。
//
// 契约（与 main.qml 绑定、tst_mapqml 锚定一致）：
//   valid=false 不是"水平飞行"，必须显示"等待姿态"遮罩（不得伪装读数）。
//   pitch/roll 单位度；heading >= 0 时底部显示航向数字窗（图传区 PFD 复用）。
Item {
    id: root

    property real pitch: 0
    property real roll: 0
    property real heading: -1
    property bool valid: true

    implicitWidth: 106
    implicitHeight: 106

    // 色板统一走 Theme 单例（视觉体系单一真相）
    readonly property color cPrimary:   Theme.hudPrimary
    readonly property color cGold:      Theme.hudGold
    readonly property color cWarning:   Theme.hudWarning
    readonly property color cMinorTick: Theme.hudMinor
    readonly property color cSky:       Theme.hudSky
    readonly property color cGround:    Theme.hudGround
    readonly property string monoFamily:
        Qt.platform.os === "windows" ? "Consolas"
      : Qt.platform.os === "osx"    ? "Menlo"
      : "DejaVu Sans Mono"

    // 显示值经 Behavior 平滑（遥测 100+ 包/秒，直绘会抖）。roll 无需解缠：
    // ±180 过顶跳变即物理真实；pitch 本身有界。
    property real _dispPitch: valid ? pitch : 0
    property real _dispRoll: valid ? roll : 0
    Behavior on _dispPitch { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }
    Behavior on _dispRoll { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

    // 读屏可达（P1 评审修复）：Canvas 是哑元素，读屏用户原本完全感知不到
    // 仪表状态——包括 invalid 遮罩（"等待姿态"）。状态经 Accessible 语义层
    // 报告，读数与遮罩互斥（与绘制契约一致：无效绝不伪装成读数）。
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? "姿态指示器：俯仰 " + Math.round(pitch) + " 度，横滚 " + Math.round(roll) + " 度"
        : "姿态指示器：等待姿态数据"

    // 合并重绘：Behavior 动画期间每帧都会触发，33ms 单次定时器把重绘
    // 封顶到约 30fps（与 main.qml lineRepaintTimer 同一模式）。
    Timer {
        id: repaintTimer
        interval: 33
        onTriggered: canvas.requestPaint()
    }
    on_DispPitchChanged: repaintTimer.restart()
    on_DispRollChanged: repaintTimer.restart()
    onHeadingChanged: if (heading >= 0) repaintTimer.restart()
    onValidChanged: canvas.requestPaint()

    // 静态刻度表（预生成缓存）：±5° 步进，|deg|%10==0 为主刻度，±30 为限位
    readonly property var pitchMarks: {
        var a = []
        for (var d = -30; d <= 30; d += 5) if (d !== 0) a.push(d)
        return a
    }
    // 横滚环：-90°~+90° 每 10°，30° 倍数为主刻度
    readonly property var rollMarks: {
        var a = []
        for (var d = -90; d <= 90; d += 10) a.push(d)
        return a
    }

    Canvas {
        id: canvas
        anchors.fill: parent
        antialiasing: true            // 地平线/刻度边界抗锯齿
        onAvailableChanged: requestPaint()

        onPaint: {
            var ctx = getContext("2d")
            var w = width, h = height
            var cx = w / 2, cy = h / 2
            var R = Math.min(cx, cy) - 2
            var ink = cPrimary.toString()   // 刻度/地平线主色（亮灰白）
            var dim = cMinorTick.toString()
            // 视场 ±34°：必须盖过 ±30° 限位刻度（ppd=R/25 时 30° 落在 1.2R
            // 被圆形裁剪切掉，限位告警从未显示过），也符合真实地平仪
            // ±30~40° 的视场惯例
            var ppd = R / 34
            ctx.clearRect(0, 0, w, h)

            // ---- 盘面（纯色近黑，真实 PFD 惯例；替代旧径向渐变玻璃底）----
            ctx.fillStyle = Theme.hudPanel.toString()
            ctx.beginPath(); ctx.arc(cx, cy, R, 0, 2 * Math.PI); ctx.fill()

            ctx.save()
            // 圆形裁剪：姿态球不出界
            ctx.beginPath()
            ctx.arc(cx, cy, R, 0, 2 * Math.PI)
            ctx.clip()
            ctx.fillStyle = cSky.toString()
            ctx.fillRect(0, 0, w, h)

            // ---- 姿态球：随横滚旋转、随俯仰平移 ----
            // 注意：translate 后原点即圆心，本坐标系内一律相对坐标
            // （叠加 cx/cy 会双重平移，把地平线画出画布——罗盘曾踩此坑）。
            ctx.translate(cx, cy)
            ctx.rotate(-_dispRoll * Math.PI / 180)
            var pitchOffset = _dispPitch * ppd
            ctx.fillStyle = cGround.toString()
            ctx.fillRect(-w, pitchOffset, 2 * w, 3 * R)   // 地（旋转任意角盖满）
            // 地平线
            ctx.strokeStyle = ink
            ctx.lineWidth = 2
            ctx.beginPath()
            ctx.moveTo(-w, pitchOffset)
            ctx.lineTo(w, pitchOffset)
            ctx.stroke()
            // 俯仰刻度梯（HUD 军标：上实线下虚线，端帽方向区分天地）。
            // 零发光：发光让刻度边界发糊，强光野外可读性更差（P3 去装饰）。
            ctx.lineWidth = 1.5
            ctx.font = Math.max(12, h * 0.075) + "px " + monoFamily
            ctx.textBaseline = "middle"
            for (var i = 0; i < pitchMarks.length; i++) {
                var deg = pitchMarks[i]
                var y = pitchOffset - deg * ppd
                var major = Math.abs(deg) % 10 === 0
                var limit = Math.abs(deg) === 30
                var halfW = major ? R * 0.30 : R * 0.18
                ctx.strokeStyle = limit ? cWarning.toString()
                             : major ? ink : dim
                var cap = R * 0.045
                ctx.beginPath()
                ctx.moveTo(-halfW, y); ctx.lineTo(halfW, y); ctx.stroke()
                ctx.beginPath()
                ctx.moveTo(-halfW, y); ctx.lineTo(-halfW, y + (deg > 0 ? cap : -cap)); ctx.stroke()
                ctx.beginPath()
                ctx.moveTo(halfW, y);  ctx.lineTo(halfW, y + (deg > 0 ? cap : -cap)); ctx.stroke()
                if (major) {
                    ctx.fillStyle = limit ? cWarning.toString() : ink
                    ctx.textAlign = "right"
                    ctx.fillText(Math.abs(deg), -halfW - h * 0.02, y)
                    ctx.textAlign = "left"
                    ctx.fillText(Math.abs(deg), halfW + h * 0.02, y)
                }
            }
            ctx.restore()

            // ---- 固定层：横滚弧刻度 + 标签（顶部 ±60°）----
            ctx.strokeStyle = dim
            ctx.lineWidth = 1
            ctx.font = Math.max(12, h * 0.062) + "px " + monoFamily
            ctx.textAlign = "center"; ctx.textBaseline = "middle"
            for (var a = -60; a <= 60; a += 30) {
                var rad = (-90 + a) * Math.PI / 180
                var cosr = Math.cos(rad), sinr = Math.sin(rad)
                var r0 = (a === 0) ? R * 0.86 : R * 0.90
                ctx.beginPath()
                ctx.moveTo(cx + cosr * r0, cy + sinr * r0)
                ctx.lineTo(cx + cosr * R * 0.96, cy + sinr * R * 0.96)
                ctx.stroke()
                if (a !== 0) {
                    ctx.fillStyle = dim
                    ctx.fillText(Math.abs(a), cx + cosr * R * 0.68, cy + sinr * R * 0.68)
                }
            }
            // 横滚指针：随 roll 旋转的小三角，沿顶部弧滑动；|roll|>60° 超限转橙。
            // 方向约定：右滚（roll+）指针必须移向右侧 +刻度 —— 与地平线的
            // rotate(-roll)（世界相对飞机逆向旋转）符号相反，两者不能共用：
            // 共用会让指针读数与地平线倾斜方向互相矛盾（曾因此报"异常倾斜"）。
            var over = Math.abs(_dispRoll) > 60
            ctx.fillStyle = over ? cWarning.toString() : ink
            ctx.save()
            ctx.translate(cx, cy)
            ctx.rotate(_dispRoll * Math.PI / 180)
            ctx.beginPath()
            ctx.moveTo(0, -R * 0.84)
            ctx.lineTo(-R * 0.05, -R * 0.94)
            ctx.lineTo(R * 0.05, -R * 0.94)
            ctx.closePath()
            ctx.fill()
            ctx.restore()

            // ---- W 形机身参考符号（固定中央，琥珀黄——军标惯例色）----
            ctx.strokeStyle = cGold.toString()
            ctx.lineWidth = 2.5
            ctx.lineCap = "round"
            var s = R * 0.16
            ctx.beginPath()
            ctx.moveTo(cx - s * 1.6, cy); ctx.lineTo(cx - s * 0.6, cy)
            ctx.moveTo(cx + s * 0.6, cy); ctx.lineTo(cx + s * 1.6, cy)
            ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(cx - s * 0.6, cy); ctx.lineTo(cx - s * 0.6, cy + s * 0.6)
            ctx.lineTo(cx, cy);           ctx.lineTo(cx + s * 0.6, cy + s * 0.6)
            ctx.lineTo(cx + s * 0.6, cy)
            ctx.stroke()
            ctx.lineCap = "butt"

            // ---- 航向数字窗（底部，heading>=0 时显示，图传区 PFD 复用）----
            // 纯黑底 + 中性描边 + 白字（真实 PFD 读数窗惯例，无发光无玻璃）。
            if (heading >= 0) {
                var hdgStr = Math.round(((heading % 360) + 360) % 360).toString().padStart(3, "0")
                var bw = R * 0.5, bh = h * 0.12
                ctx.fillStyle = Theme.hudPanel.toString()
                ctx.fillRect(cx - bw / 2, h - bh * 1.4, bw, bh)
                ctx.strokeStyle = Theme.hudBezel.toString()
                ctx.lineWidth = 1
                ctx.strokeRect(cx - bw / 2, h - bh * 1.4, bw, bh)
                ctx.fillStyle = ink
                ctx.font = "bold " + Math.max(12, h * 0.09) + "px " + monoFamily
                ctx.textAlign = "center"
                ctx.textBaseline = "middle"
                ctx.fillText(hdgStr + "\u00B0", cx, h - bh * 0.9)
            }
        }
    }

    // 外环（中性深灰 bezel，替代旧青色玻璃描边）+ 无效遮罩：固定层。
    // 遮罩用 hudMask/hudMaskText 固定暗色（仪表球不随 UI 主题，
    // 遮罩跟着翻会造成暗盘白罩的混搭）。
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: "transparent"
        border.width: 1
        border.color: Theme.hudBezel
    }
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: Theme.hudMask
        visible: !root.valid
        Text {
            anchors.centerIn: parent
            text: "等待姿态"
            font.pixelSize: 11
            font.bold: true
            color: Theme.hudMaskText
        }
    }
}
