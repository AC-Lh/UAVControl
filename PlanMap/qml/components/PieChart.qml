import QtQuick 2.12
import QtQuick.Window 2.12

// 环形占比图（Canvas 自绘）。
// 为什么自绘：与 TelemetryChart 同理——Qt 5.12 的 Charts 属可选安装包且
// QML 版重绘开销高；Canvas 直绘可用 Theme 令牌保持视觉一致，占比分段
// 个位数规模毫无压力。
//
// 数据契约：segments = [{label, value, color}]。value 非有限或 ≤0 的段
// 不参与占比（不画 0% 假弧）；valid=false 或全部无效时画"无数据"空态，
// 与全 UI 的缺失值规则一致（不把未知画成正常）。
//
// 悬停钻取：命中段加粗、其余压暗，环心显示该段 label/值/占比——
// 看板"一眼全局"之外的第一层数据下钻。
Item {
    id: root

    property var segments: []           // [{label, value, color}]
    property string centerTitle: ""     // 环心默认主文字（悬停时被命中段明细覆盖）
    property string centerSubtitle: ""
    property bool valid: true           // false = 无数据源（未连接/未上报）

    readonly property real total: _totalOf(segments)
    property int _hoverIndex: -1

    // 读屏可达（P1 评审修复）：Canvas 是哑元素。环心标题 + 分段数进入
    // 语义层，悬停明细只活在画布上的问题至少给出结构性描述兜底。
    Accessible.role: Accessible.Graphic
    Accessible.name: !valid
        ? "占比图：暂无数据"
        : "占比图" + (centerTitle !== "" ? "：" + centerTitle : "")
          + "，共 " + segments.length + " 段"

    onSegmentsChanged: canvas.requestPaint()
    onValidChanged: canvas.requestPaint()
    // 主题过渡（P2 双主题）：图例文字消费 Theme token，Canvas 不追踪绑定
    //（segments 色经调用方绑定自动更新，见 DashboardPage 的 segments 绑定链）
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
        return (typeof v === "number" && isFinite(v) && v > 0) ? v : 0
    }

    function _totalOf(list) {
        var t = 0
        for (var i = 0; i < list.length; ++i)
            t += root._finiteValue(list[i].value)
        return t
    }

    function _segColor(i) {
        var c = root.segments[i].color
        return (typeof c === "string" && c !== "") ? c : Theme.accent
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

        // 图例：右半区纵排（色块 + 名称 + 占比），与 TelemetryChart 图例同构。
        // 画布太窄放不下时整体省略（环体优先）。
        function _legend(ctx, w, h, hoverSeg) {
            var lx = w * 0.30 + 24
            if (lx + 130 > w) return
            var rowH = Math.max(16, h / Math.max(4, root.segments.length + 1))
            var ly = Math.max(10, (h - rowH * root.segments.length) / 2)
            ctx.textBaseline = "middle"
            ctx.font = Math.max(11, h * 0.075) + "px " + Theme.fontFamilyUi
            for (var i = 0; i < root.segments.length; ++i) {
                var s = root.segments[i]
                var v = root._finiteValue(s.value)
                var on = v > 0
                ctx.globalAlpha = (hoverSeg && hoverSeg !== s) ? 0.35 : 1.0
                ctx.fillStyle = on ? root._segColor(i) : Theme.border
                ctx.fillRect(lx, ly + i * rowH + rowH / 2 - 4, 9, 9)
                ctx.fillStyle = on ? Theme.textPrimary : Theme.textSecondary
                ctx.textAlign = "left"
                var pct = on ? " " + Math.round(v / root.total * 100) + "%" : " —"
                ctx.fillText(s.label + pct, lx + 14, ly + i * rowH + rowH / 2)
                ctx.globalAlpha = 1.0
            }
        }

        onPaint: {
            var ctx = getContext("2d")
            var w = width, h = height
            ctx.setTransform(1, 0, 0, 1, 0, 0)
            ctx.clearRect(0, 0, canvasSize.width, canvasSize.height)
            ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
            // 窄画布（<80px，排查轮 D4）：环体居中而不是偏左——
            // 偏左公式 cx=0.3w 会让空态文字与环体越出左缘
            var cx = (w < 80) ? w / 2 : Math.min(w * 0.30, h / 2)
            var cy = h / 2
            var outer = Math.max(8, Math.min(cx, cy) - 10)
            var inner = outer * 0.58

            if (!root.valid || root.total <= 0) {
                // 空态：虚线环 + 文案。不画 0% 假盘。
                ctx.setLineDash([4, 4])
                ctx.strokeStyle = Theme.border
                ctx.lineWidth = 1.5
                ctx.beginPath()
                ctx.arc(cx, cy, outer, 0, Math.PI * 2)
                ctx.stroke()
                ctx.setLineDash([])
                ctx.fillStyle = Theme.textSecondary
                ctx.textAlign = "center"; ctx.textBaseline = "middle"
                ctx.font = Math.max(11, h * 0.08) + "px " + Theme.fontFamilyUi
                ctx.fillText(root.valid ? "无占比数据" : "无数据", cx, cy)
                _legend(ctx, w, h, null)
                return
            }

            var hoverSeg = (root._hoverIndex >= 0
                            && root._hoverIndex < root.segments.length)
                ? root.segments[root._hoverIndex] : null

            var a0 = -Math.PI / 2
            for (var i = 0; i < root.segments.length; ++i) {
                var v = root._finiteValue(root.segments[i].value)
                if (v <= 0) continue
                var sweep = v / root.total * Math.PI * 2
                var hovered = root._hoverIndex === i
                ctx.beginPath()
                ctx.arc(cx, cy, hovered ? outer + 2 : outer, a0, a0 + sweep)
                ctx.arc(cx, cy, inner, a0 + sweep, a0, true)
                ctx.closePath()
                ctx.fillStyle = root._segColor(i)
                ctx.globalAlpha = (root._hoverIndex < 0 || hovered) ? 1.0 : 0.35
                ctx.fill()
                ctx.globalAlpha = 1.0
                a0 += sweep
            }

            // 环心文字：悬停命中段时显示该段明细（钻取层），否则默认标题
            ctx.textAlign = "center"; ctx.textBaseline = "middle"
            ctx.fillStyle = Theme.textPrimary
            ctx.font = "bold " + Math.max(13, h * 0.10) + "px " + Theme.fontFamilyUi
            if (hoverSeg && root._finiteValue(hoverSeg.value) > 0) {
                var pct = Math.round(root._finiteValue(hoverSeg.value) / root.total * 100)
                ctx.fillText(hoverSeg.label, cx, cy - 8)
                ctx.font = Math.max(11, h * 0.075) + "px " + Theme.fontFamilyUi
                ctx.fillStyle = Theme.textSecondary
                ctx.fillText(pct + "% · " + root._finiteValue(hoverSeg.value), cx, cy + 12)
            } else {
                if (root.centerTitle !== "") ctx.fillText(root.centerTitle, cx, cy - 8)
                if (root.centerSubtitle !== "") {
                    ctx.font = Math.max(10, h * 0.066) + "px " + Theme.fontFamilyUi
                    ctx.fillStyle = Theme.textSecondary
                    ctx.fillText(root.centerSubtitle, cx, cy + 12)
                }
            }

            _legend(ctx, w, h, hoverSeg)
        }
    }

    // 悬停捕获：反推命中段（环带半径过滤 + 极角落段），只改 _hoverIndex
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        onPositionChanged: {
            var cx = Math.min(root.width * 0.30, root.height / 2)
            var cy = root.height / 2
            var dx = mouse.x - cx, dy = mouse.y - cy
            var r = Math.sqrt(dx * dx + dy * dy)
            var outer = Math.max(8, Math.min(cx, cy) - 10)
            var inner = outer * 0.58
            root._hoverIndex = -1
            if (r >= inner - 2 && r <= outer + 4 && root.valid && root.total > 0) {
                var ang = Math.atan2(dy, dx)          // (-π, π]
                var a0 = -Math.PI / 2
                for (var i = 0; i < root.segments.length; ++i) {
                    var v = root._finiteValue(root.segments[i].value)
                    if (v <= 0) continue
                    var sweep = v / root.total * Math.PI * 2
                    var rel = ang                     // 归一到 [a0, a0+2π) 域比较
                    while (rel < a0) rel += Math.PI * 2
                    while (rel >= a0 + Math.PI * 2) rel -= Math.PI * 2
                    if (rel < a0 + sweep) { root._hoverIndex = i; break }
                    a0 += sweep
                }
            }
            canvas.requestPaint()
        }
        onExited: {
            root._hoverIndex = -1
            canvas.requestPaint()
        }
    }
}
