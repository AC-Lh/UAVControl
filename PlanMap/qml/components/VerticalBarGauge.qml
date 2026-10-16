import QtQuick 2.12

// 竖直条形仪表（PFD 仪表簇的条形成员：油门 THR / 升降速度 VS / 链路信号 RSSI）。
//
// 2026-10-15 仪表簇扩充：姿态仪/罗盘放大后，仪表行加入三支竖条仪表，
// 承载"纯数字面板给不了余光判读"的三项飞行状态——油门功率、升降幅度、
// 数传链路质量。视觉语言与姿态仪/罗盘同一军标：纯色近黑盘面、白/灰
// 刻度、零发光、等宽读数窗、无效态遮罩（不伪装读数）。
//
// 数据契约（与 main.qml 绑定、tst_mapqml 锚定一致）：
//   valid=false 必须显示"无数据"遮罩（不得把 0 冒充读数）。
//   value 映射到 [minValue, maxValue]；bipolar=true 时从零线向两侧填充
//   （升降率 ±10 m/s），否则从底部向上填充（油门/信号 0~100%）。
//   warning=true 时填充与读数转警示橙（油门 >90%、信号 <30% 等越限判据
//   由调用方给出，组件只管呈现）。
//   readout 由调用方格式化（"85%" / "+3.2"），组件不做数值换算。
Item {
    id: root

    property bool valid: true
    property real value: 0
    property real minValue: 0
    property real maxValue: 100
    property bool bipolar: false
    property string label: ""            // 盘面短标（THR/VS/RSSI，航空仪表惯例）
    property string semanticName: label  // 读屏全名（中文，如"油门"）
    property string readout: "—"         // 读数窗文字（调用方格式化）
    property bool warning: false

    implicitWidth: 44
    implicitHeight: 132

    // 色板统一走 Theme 单例 HUD 固定档（仪表盘不随 UI 主题，与姿态仪/罗盘
    // 一致：暗盘上信息色随主题翻转会形成浅色遮罩压暗盘的混搭）。
    readonly property color cPrimary:   Theme.hudPrimary
    readonly property color cWarning:   Theme.hudWarning
    readonly property color cMinorTick: Theme.hudMinor
    readonly property string monoFamily:
        Qt.platform.os === "windows" ? "Consolas"
      : Qt.platform.os === "osx"    ? "Menlo"
      : "DejaVu Sans Mono"

    // 显示值平滑（与姿态仪同一 120ms InOutQuad + 33ms 合并重绘；
    // 遥测 100+ 包/秒，直绘会抖）。
    property real _dispValue: valid ? value : 0
    Behavior on _dispValue { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }

    // 读屏可达（P1 惯例）：Canvas 是哑元素，无效遮罩同样要进语义层。
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? semanticName + " " + readout
        : semanticName + "：无数据"

    // 合并重绘：动画期间每帧触发，33ms 定时器把重绘封顶到约 30fps。
    Timer {
        id: repaintTimer
        interval: 33
        onTriggered: canvas.requestPaint()
    }
    on_DispValueChanged: repaintTimer.restart()
    onReadoutChanged: canvas.requestPaint()
    onWarningChanged: canvas.requestPaint()
    onBipolarChanged: canvas.requestPaint()
    onValidChanged: canvas.requestPaint()
    onWidthChanged: canvas.requestPaint()
    onHeightChanged: canvas.requestPaint()
    Component.onCompleted: canvas.requestPaint()

    // 盘面（纯色近黑 + 中性描边，真实 PFD 条形仪表惯例；零发光零渐变）
    Rectangle {
        anchors.fill: parent
        radius: 4
        color: Theme.hudPanel
        border.width: 1
        border.color: Theme.hudBezel
    }

    Canvas {
        id: canvas
        anchors.fill: parent
        antialiasing: true
        onAvailableChanged: requestPaint()

        onPaint: {
            var ctx = getContext("2d")
            var w = width, h = height
            ctx.clearRect(0, 0, w, h)
            var ink = cPrimary.toString()
            var dim = cMinorTick.toString()
            var fill = warning ? cWarning.toString() : ink

            // ---- 布局：顶部标签 / 中部条形区 / 底部读数窗 ----
            var labelH = 18, readoutH = 22
            var barX = 6, barW = w - 12
            var plotTop = labelH + 6
            var plotBottom = h - readoutH - 8
            var plotH = plotBottom - plotTop
            if (barW < 10 || plotH < 10) return

            var range = root.maxValue - root.minValue
            var frac = range > 0 ? (root._dispValue - root.minValue) / range : 0
            frac = Math.max(0, Math.min(1, frac))
            var zeroFrac = range > 0 ? (0 - root.minValue) / range : 0.5
            zeroFrac = Math.max(0, Math.min(1, zeroFrac))

            // ---- 轨道刻度：两侧 1/4 分点短横线，端点与中线加长 ----
            ctx.lineWidth = 1
            ctx.strokeStyle = dim
            for (var t = 0; t <= 4; ++t) {
                var y = plotBottom - (t / 4) * plotH
                var len = (t === 0 || t === 2 || t === 4) ? 6 : 4
                ctx.beginPath()
                ctx.moveTo(barX, y + 0.5); ctx.lineTo(barX + len, y + 0.5); ctx.stroke()
                ctx.beginPath()
                ctx.moveTo(barX + barW - len, y + 0.5); ctx.lineTo(barX + barW, y + 0.5); ctx.stroke()
            }
            // 轨道描边
            ctx.strokeRect(barX + 0.5, plotTop + 0.5, barW - 1, plotH - 1)

            // ---- 填充（内缩 2px；单极从底部起，双极从零线起）----
            var ix = barX + 2, iw = barW - 4
            var innerH = plotH - 4
            if (!root.bipolar) {
                var fh = innerH * frac
                if (fh > 0.5) {
                    ctx.fillStyle = fill
                    ctx.fillRect(ix, plotBottom - 2 - fh, iw, fh)
                }
            } else {
                var yZero = plotBottom - 2 - innerH * zeroFrac
                var yVal = plotBottom - 2 - innerH * frac
                var topY = Math.min(yZero, yVal)
                var botY = Math.max(yZero, yVal)
                if (botY - topY < 2) botY = topY + 2   // 近零也留 2px 可见填充
                ctx.fillStyle = fill
                ctx.fillRect(ix, topY, iw, botY - topY)
                // 零线压在填充上（1px，区分升降两段）
                ctx.strokeStyle = dim
                ctx.beginPath()
                ctx.moveTo(barX + 1, yZero + 0.5); ctx.lineTo(barX + barW - 1, yZero + 0.5)
                ctx.stroke()
            }

            // ---- 顶部标签（盘面短标，宽度自适应防溢出）----
            ctx.fillStyle = dim
            ctx.font = "bold " + Math.max(9, Math.min(11, Math.round(w * 0.22))) + "px " + monoFamily
            ctx.textAlign = "center"; ctx.textBaseline = "middle"
            ctx.fillText(root.label, w / 2, labelH / 2 + 2)

            // ---- 底部读数窗（等宽字体；越限时读数同转警示色，双重编码）----
            var ry = h - readoutH - 2
            ctx.strokeStyle = Theme.hudBezel.toString()
            ctx.lineWidth = 1
            ctx.strokeRect(barX + 0.5, ry + 0.5, barW - 1, readoutH - 1)
            ctx.fillStyle = warning ? cWarning.toString() : ink
            ctx.font = "bold " + Math.max(10, Math.min(13, Math.round(w * 0.26))) + "px " + monoFamily
            ctx.fillText(root.readout, w / 2, ry + readoutH / 2)
        }
    }

    // 无效遮罩（测试锚定："无数据"字符串不得改动）。
    // 用 hudMask/hudMaskText 固定暗色：仪表盘本身不随主题，遮罩跟着翻
    // 会在浅色主题下变成白玻璃压暗盘的怪异混搭（与姿态仪/罗盘同规则）。
    Rectangle {
        anchors.fill: parent
        radius: 4
        color: Theme.hudMask
        visible: !root.valid
        Text {
            anchors.centerIn: parent
            text: "无数据"
            font.pixelSize: 10
            font.bold: true
            color: Theme.hudMaskText
        }
    }
}
