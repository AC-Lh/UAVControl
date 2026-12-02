import QtQuick 2.12
import QtQuick.Window 2.12

// 对比柱状图（Canvas 自绘）——组内横向对比场景（多电池剩余电量等）。
//
// 数据契约：series = [{label, value, display, color, valid}]。
//   value 参与柱高；display 为柱顶文字（调用方已格式化，如 "78%"、"12.4V"）；
//   valid===false 或 value 非有限 → 画虚线空槽 + 居中 "—"（缺失不伪装 0，
//   也不挤掉该分组——槽位存在本身是信息）。
// maxValue > 0 时为固定满刻度（如百分比 100）；≤0 时按数据自动取 1.2×max。
Item {
    id: root

    property var series: []
    property real maxValue: 100
    property bool valid: true           // false = 无数据源（整卡空态）
    // onPaint 计算出的实际左内边距（轴刻度自适应），悬停映射复用同一值
    property real _plotPadX: 10

    property int _hoverIndex: -1

    // 读屏可达（P1 评审修复）：Canvas 是哑元素。悬停读数只活在画布里，
    // 读屏用户至少要能感知"这是一张什么图、有几项、是否有效"。
    Accessible.role: Accessible.Graphic
    Accessible.name: !valid
        ? "柱状图：暂无数据"
        : "柱状图，共 " + series.length + " 项" + (maxValue > 0 ? "，满刻度 " + maxValue : "")

    onSeriesChanged: canvas.requestPaint()
    onValidChanged: canvas.requestPaint()
    // 主题过渡（P2 双主题）：网格/文字消费 Theme token，Canvas 不追踪绑定
    //（series 色经调用方绑定自动更新，见 DashboardPage 的 segments 绑定链）
    Connections {
        target: Theme
        onThemeProgressChanged: canvas.requestPaint()
    }
    // _hoverIndex 变化的重绘由 MouseArea 手动驱动（Qt 5.12 不允许为
    // 下划线开头属性声明 on_XXXChanged 处理器——实测加载即报"无效属性名"）
    onWidthChanged: canvas.requestPaint()
    onHeightChanged: canvas.requestPaint()
    Component.onCompleted: canvas.requestPaint()

    function _finiteValue(v) {
        return (typeof v === "number" && isFinite(v) && v >= 0) ? v : -1
    }

    function _effMax() {
        if (root.maxValue > 0) return root.maxValue
        var m = 0
        for (var i = 0; i < root.series.length; ++i) {
            var v = root._finiteValue(root.series[i].value)
            if (v > m) m = v
        }
        return m > 0 ? m * 1.2 : 1.0
    }

    // 轴刻度格式化：必须挂在 root（onPaint 以 root._fmtAxis 调用）；
    // 曾被误嵌进 canvas 对象内部导致每帧 TypeError
    function _fmtAxis(v) {
        return v >= 100 ? v.toFixed(0) : v.toFixed(1)
    }

    Canvas {
        id: canvas
        anchors.fill: parent
        antialiasing: true
        onAvailableChanged: requestPaint()
        // 高 DPI 锐化（同 TelemetryChart）：物理像素画布 + 绝对变换缩回逻辑坐标
        readonly property real dpr: Screen.devicePixelRatio > 0
                                    ? Screen.devicePixelRatio : 1
        canvasSize: Qt.size(Math.max(1, Math.round(width * dpr)),
                            Math.max(1, Math.round(height * dpr)))

        onPaint: {
            var ctx = getContext("2d")
            var w = width, h = height
            ctx.setTransform(1, 0, 0, 1, 0, 0)
            ctx.clearRect(0, 0, canvasSize.width, canvasSize.height)
            ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
            var effMax = root._effMax()

            // 左内边距按轴刻度文字宽度自适应：固定 padX=10 时右对齐于 padX-2
            // 的刻度值（如 "120.0"）左端越出画布被裁剪（排查轮缺陷 B3）
            ctx.font = Math.max(10, h * 0.07) + "px " + Theme.fontFamilyUi
            var axisW = Math.max(ctx.measureText(root._fmtAxis(effMax)).width,
                                 ctx.measureText(root._fmtAxis(effMax / 2)).width)
            var padX = Math.max(10, Math.ceil(axisW) + 6)
            var padT = 20, padB = 18
            var plotW = w - padX * 2, plotH = h - padT - padB
            if (plotW < 30 || plotH < 20) return

            var n = Math.max(1, root.series.length)
            var slot = plotW / n
            var barW = Math.min(slot * 0.55, 44)
            var baseY = padT + plotH
            root._plotPadX = padX   // 悬停映射与绘制用同一 padX

            // 网格：基线 + 50% 虚线 + 满刻度虚线（有效满刻度才标数字）
            ctx.lineWidth = 1
            ctx.strokeStyle = Theme.border
            ctx.beginPath()
            ctx.moveTo(padX, baseY); ctx.lineTo(padX + plotW, baseY); ctx.stroke()
            ctx.setLineDash([3, 3])
            ctx.strokeStyle = Theme.chartGridLine
            var midY = padT + plotH * 0.5
            var topY = padT
            ctx.beginPath()
            ctx.moveTo(padX, midY); ctx.lineTo(padX + plotW, midY); ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(padX, topY); ctx.lineTo(padX + plotW, topY); ctx.stroke()
            ctx.setLineDash([])

            ctx.font = Math.max(10, h * 0.07) + "px " + Theme.fontFamilyUi
            ctx.textBaseline = "middle"
            ctx.fillStyle = Theme.textSecondary
            ctx.textAlign = "right"
            ctx.fillText(root._fmtAxis(effMax), padX - 2, topY)
            ctx.fillText(root._fmtAxis(effMax / 2), padX - 2, midY)

            for (var i = 0; i < root.series.length; ++i) {
                var s = root.series[i]
                var cx = padX + slot * i + slot / 2
                var v = root._finiteValue(s.value)
                var validBar = root.valid && s.valid !== false && v >= 0
                var barH = validBar ? Math.max(2, plotH * v / effMax) : plotH
                var hovered = root._hoverIndex === i
                var color = (typeof s.color === "string" && s.color !== "")
                            ? s.color : Theme.accent

                if (validBar) {
                    ctx.globalAlpha = (root._hoverIndex < 0 || hovered) ? 1.0 : 0.45
                    ctx.fillStyle = color
                    ctx.fillRect(cx - barW / 2, baseY - barH, barW, barH)
                    ctx.globalAlpha = 1.0
                    // 柱顶值：调用方 display 优先，缺省用数值
                    var topText = (typeof s.display === "string" && s.display !== "")
                                  ? s.display : String(v)
                    ctx.fillStyle = Theme.textPrimary
                    ctx.textAlign = "center"
                    ctx.fillText(topText, cx, Math.max(padT / 2 + 4, baseY - barH - 8))
                } else {
                    // 缺失槽位：虚线空槽 + "—"（不画 0 高度假柱）
                    ctx.setLineDash([3, 3])
                    ctx.strokeStyle = Theme.border
                    ctx.strokeRect(cx - barW / 2, topY, barW, plotH)
                    ctx.setLineDash([])
                    ctx.fillStyle = Theme.textSecondary
                    ctx.textAlign = "center"
                    ctx.fillText("—", cx, padT + plotH / 2)
                }

                // 分类标签
                ctx.fillStyle = hovered ? Theme.textPrimary : Theme.textSecondary
                ctx.textAlign = "center"
                ctx.fillText(s.label || "", cx, baseY + padB / 2)
            }

            // 悬停浮签：命中柱的完整明细（label 值）
            if (root._hoverIndex >= 0 && root._hoverIndex < root.series.length) {
                var hs = root.series[root._hoverIndex]
                var tipText = (hs.label || "") + " "
                              + ((typeof hs.display === "string" && hs.display !== "")
                                 ? hs.display : String(root._finiteValue(hs.value)))
                ctx.font = Math.max(11, h * 0.075) + "px " + Theme.fontFamilyUi
                var tipW = ctx.measureText(tipText).width + 10
                var hx = padX + slot * root._hoverIndex + slot / 2
                var bx = Math.min(Math.max(padX, hx - tipW / 2), w - tipW - 2)
                ctx.fillStyle = Theme.chartTipBg
                ctx.fillRect(bx, 2, tipW, 16)
                ctx.fillStyle = Theme.textPrimary
                ctx.textAlign = "left"
                ctx.fillText(tipText, bx + 5, 10)
            }
        }

        // _fmtAxis 已上移到 root 级（见 onPaint 调用处注释）
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        onPositionChanged: {
            var slot = (root.width - root._plotPadX * 2)
                       / Math.max(1, root.series.length)
            var idx = Math.floor((mouse.x - root._plotPadX) / slot)
            root._hoverIndex = (idx >= 0 && idx < root.series.length) ? idx : -1
            canvas.requestPaint()
        }
        onExited: {
            root._hoverIndex = -1
            canvas.requestPaint()
        }
    }
}
