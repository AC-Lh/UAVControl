import QtQuick 2.12

// 姿态仪（现代 EFIS 方形风格，2026-10-16 按用户参考图重绘）。
//
// 形态：大圆角方形视窗、高饱和青蓝天/橄榄黄地（hudSky/hudGround 令牌）、
// 白色对称俯仰刻度梯（10° 双侧数字 / 5° 中线 / 2.5° 短线）、地平线细白线、
// 黑色双横杆 + 中心点飞机符号（DJI 风格）、顶部放射横滚刻度 + 中央下三角
// 指针（|roll|>60° 转橙）。纯 Canvas 绘制，无图片素材。
//
// 演进史：2026-10 圆形军标（玻璃拟态→P3 去装饰）→ 方形无边框 → 本风格。
// 去装饰化原则继续有效：零发光、零渐变，高饱和天地色是功能性判读色
// （天地分离）而非装饰。
//
// 契约（与 main.qml 绑定、tst_mapqml 锚定一致）：
//   valid=false 不是"水平飞行"，必须显示"等待姿态"遮罩（不得伪装读数）。
//   pitch/roll 单位度。
Item {
    id: root

    property real pitch: 0
    property real roll: 0
    property bool valid: true

    implicitWidth: 106
    implicitHeight: 106

    // 色板统一走 Theme 单例（视觉体系单一真相）
    readonly property color cPrimary:   Theme.hudPrimary
    readonly property color cWarning:   Theme.hudWarning
    readonly property color cSky:       Theme.hudSky
    readonly property color cGround:    Theme.hudGround
    // 飞机符号：近黑杆 + 白描边（参考图样式），固定不随主题
    readonly property color cSymbol:    Theme.hudSymbol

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
    onValidChanged: canvas.requestPaint()

    // 静态刻度表（预生成缓存）：±2.5° 步进，|deg|%10==0 主刻度（数字），
    // |deg|%5==0 中线，其余短线；±30 为限位
    readonly property var pitchMarks: {
        var a = []
        for (var d = -30; d <= 30; d += 2.5) if (d !== 0) a.push(d)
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
            var ink = cPrimary.toString()   // 刻度/地平线/符号主色（亮灰白）
            // 视场 ±34°：必须盖过 ±30° 限位刻度（ppd=R/25 时 30° 落在 1.2R
            // 被视窗裁剪切掉，限位告警从未显示过），也符合真实地平仪
            // ±30~40° 的视场惯例
            var ppd = R / 34
            ctx.clearRect(0, 0, w, h)

            // 大圆角半径（参考图约短边 1/6）
            var corner = Math.min(w, h) * 0.16

            // ---- 盘面（方形大圆角视窗，天地色块自身表达边界、无 bezel）----
            ctx.fillStyle = Theme.hudPanel.toString()
            ctx.beginPath()
            ctx.roundedRect(0, 0, w, h, corner, corner)
            ctx.fill()

            ctx.save()
            // 圆角方形裁剪：姿态球不出圆角
            ctx.beginPath()
            ctx.roundedRect(0, 0, w, h, corner, corner)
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
            // 俯仰刻度梯（参考图样式）：横线对称展开，10° 长线带双侧数字、
            // 5° 中线、2.5° 短线；±30° 限位转告警橙（安全功能保留）。
            // 在 translate+rotate 后的坐标系内，坐标相对盘心（数字随盘转，
            // 真实姿态仪惯例）。
            ctx.lineWidth = 2
            ctx.font = Math.max(12, h * 0.095) + "px " + Theme.fontFamilyMono
            ctx.textBaseline = "middle"
            for (var i = 0; i < pitchMarks.length; i++) {
                var deg = pitchMarks[i]
                var y = pitchOffset - deg * ppd
                var major = Math.abs(deg) % 10 === 0
                var mid = Math.abs(deg) % 5 === 0
                var halfW = major ? R * 0.34 : mid ? R * 0.20 : R * 0.11
                var limit = Math.abs(deg) === 30
                ctx.strokeStyle = limit ? cWarning.toString() : ink
                ctx.beginPath()
                ctx.moveTo(-halfW, y); ctx.lineTo(halfW, y); ctx.stroke()
                if (major) {
                    ctx.fillStyle = limit ? cWarning.toString() : ink
                    ctx.textAlign = "right"
                    ctx.fillText(Math.abs(deg), -halfW - h * 0.03, y)
                    ctx.textAlign = "left"
                    ctx.fillText(Math.abs(deg), halfW + h * 0.03, y)
                }
            }
            ctx.restore()

            // ---- 固定层：顶部放射横滚刻度（每 20°，白色细线，无数字——
            // 参考图样式）----
            ctx.strokeStyle = ink
            ctx.lineWidth = 2
            for (var a = -60; a <= 60; a += 20) {
                if (a === 0) continue
                var rad = (-90 + a) * Math.PI / 180
                var cosr = Math.cos(rad), sinr = Math.sin(rad)
                ctx.beginPath()
                ctx.moveTo(cx + cosr * R * 0.84, cy + sinr * R * 0.84)
                ctx.lineTo(cx + cosr * R * 0.97, cy + sinr * R * 0.97)
                ctx.stroke()
            }
            // 横滚指针：随 roll 旋转的中央下三角，沿顶部弧滑动；
            // |roll|>60° 超限转橙。
            // 方向约定：右滚（roll+）指针必须移向右侧 +刻度 —— 与地平线的
            // rotate(-roll)（世界相对飞机逆向旋转）符号相反，两者不能共用：
            // 共用会让指针读数与地平线倾斜方向互相矛盾（曾因此报"异常倾斜"）。
            var over = Math.abs(_dispRoll) > 60
            ctx.fillStyle = over ? cWarning.toString() : ink
            ctx.save()
            ctx.translate(cx, cy)
            ctx.rotate(_dispRoll * Math.PI / 180)
            ctx.beginPath()
            ctx.moveTo(0, -R * 0.80)
            ctx.lineTo(-R * 0.07, -R * 0.97)
            ctx.lineTo(R * 0.07, -R * 0.97)
            ctx.closePath()
            ctx.fill()
            ctx.restore()

            // ---- 飞机参考符号（固定中央，参考图样式）----
            // 左右黑色圆头横杆（外端下弯钩）+ 中央圆点；先画粗白再叠黑形成
            // 描边——符号横跨地平线时与天地色块边界分离。
            // 坐标系已回到盘面原点（restore 后），用 cx/cy 绝对坐标。
            var arm = R * 0.52          // 横杆外端
            var inR = R * 0.16          // 横杆内端（留出中心圆点）
            var hook = R * 0.14         // 外端下弯钩深
            ctx.lineCap = "round"
            // 白描边层
            ctx.strokeStyle = "#FFFFFF"
            ctx.lineWidth = 9
            ctx.beginPath()
            ctx.moveTo(cx - arm, cy); ctx.lineTo(cx - inR, cy)
            ctx.moveTo(cx - arm, cy); ctx.lineTo(cx - arm, cy + hook)
            ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(cx + arm, cy); ctx.lineTo(cx + inR, cy)
            ctx.moveTo(cx + arm, cy); ctx.lineTo(cx + arm, cy + hook)
            ctx.stroke()
            // 黑色符号层
            ctx.strokeStyle = cSymbol
            ctx.lineWidth = 6
            ctx.beginPath()
            ctx.moveTo(cx - arm, cy); ctx.lineTo(cx - inR, cy)
            ctx.moveTo(cx - arm, cy); ctx.lineTo(cx - arm, cy + hook)
            ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(cx + arm, cy); ctx.lineTo(cx + inR, cy)
            ctx.moveTo(cx + arm, cy); ctx.lineTo(cx + arm, cy + hook)
            ctx.stroke()
            // 中央圆点：白描边 + 黑填充
            ctx.beginPath()
            ctx.arc(cx, cy, R * 0.085, 0, 2 * Math.PI)
            ctx.fillStyle = "#FFFFFF"
            ctx.fill()
            ctx.beginPath()
            ctx.arc(cx, cy, R * 0.062, 0, 2 * Math.PI)
            ctx.fillStyle = cSymbol
            ctx.fill()
            ctx.lineCap = "butt"
        }
    }

    // 无效遮罩：固定层，hudMask/hudMaskText 固定暗色（仪表球不随 UI 主题，
    // 遮罩跟着翻会造成暗盘白罩的混搭）。大圆角与盘面同族。
    Rectangle {
        anchors.fill: parent
        radius: Math.min(width, height) * 0.16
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
