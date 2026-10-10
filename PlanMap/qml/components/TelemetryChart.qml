import QtQuick 2.12

// 遥测趋势图（Canvas 自绘双轴折线图）。
//
// 为什么不用 Qt Charts：Qt 5.12 的 Charts 属可选安装包（本机未必装），且其
// QML 版在数百点周期重绘下的开销高于一张自绘 Canvas；自绘还能直接用
// Theme 令牌保持视觉一致。
//
// 数据契约：samples 是按固定节拍追加的点数组（每个元素是一个 JS 对象），
// fields 声明要画的序列：{ key, name, color, unit, axis }——key 对应样本
// 字段名，axis 取 "l"/"r"。值无效时样本字段存 null，绘制断线、当前值
// 显示 "—" —— 不把无效伪装成 0（与全 UI 的缺失值规则一致）。
//
// 每轴值域取该轴全部序列 min/max 并留 8% 白边；区间为零（恒值）时上下
// 各加 1 个单位，避免除零与"直线贴边"。
Item {
    id: root

    property var samples: []          // 点数组，浅拷贝引用变化触发重绘
    property var fields: []           // 序列定义，见文件头
    property string windowLabel: ""   // 底部时间窗说明，如"最近 5 分钟 · 2 Hz"

    readonly property real axisPad: 0.08
    readonly property int padL: 40
    readonly property int padR: 40
    readonly property int padT: 8
    readonly property int padB: 18

    onSamplesChanged: canvas.requestPaint()
    onFieldsChanged: canvas.requestPaint()
    onWidthChanged: canvas.requestPaint()
    onHeightChanged: canvas.requestPaint()

    // 某轴的值域。无效值（null/非有限数）不参与；无有效值回退 [0,1]。
    function _axisRange(axis) {
        var lo = Number.POSITIVE_INFINITY, hi = Number.NEGATIVE_INFINITY
        for (var f = 0; f < fields.length; ++f) {
            if (fields[f].axis !== axis) continue
            var vals = fields[f]._values || []
            for (var i = 0; i < vals.length; ++i) {
                var v = vals[i]
                if (v === null || v === undefined || !isFinite(v)) continue
                if (v < lo) lo = v
                if (v > hi) hi = v
            }
        }
        if (!isFinite(lo) || !isFinite(hi)) return [0.0, 1.0]
        if (hi - lo < 1e-9) { lo -= 1.0; hi += 1.0 }
        var pad = (hi - lo) * axisPad
        return [lo - pad, hi + pad]
    }

    function _fmt(v) {
        if (v === null || v === undefined || !isFinite(v)) return "—"
        return Math.abs(v) >= 100 ? v.toFixed(0) : v.toFixed(1)
    }

    // 外部（main.qml）在采样后调用：把样本列抽到 fields._values 并重绘。
    // 抽列放在组件里，调用方不必手写四份 map。
    function refresh() {
        for (var f = 0; f < fields.length; ++f) {
            var key = fields[f].key
            var col = []
            for (var i = 0; i < samples.length; ++i) col.push(samples[i][key])
            fields[f]._values = col
        }
        canvas.requestPaint()
    }

    Canvas {
        id: canvas
        anchors.fill: parent
        antialiasing: true
        onAvailableChanged: requestPaint()

        onPaint: {
            var ctx = getContext("2d")
            var w = width, h = height
            var plotL = root.padL, plotR = w - root.padR
            var plotT = root.padT, plotB = h - root.padB
            var plotW = plotR - plotL, plotH = plotB - plotT
            ctx.clearRect(0, 0, w, h)
            if (plotW < 40 || plotH < 30) return

            var bg = ctx.createLinearGradient(0, 0, 0, h)
            bg.addColorStop(0, "rgba(17,24,39,0.55)")
            bg.addColorStop(1, "rgba(17,24,39,0.85)")
            ctx.fillStyle = bg
            ctx.fillRect(plotL, plotT, plotW, plotH)

            var rangeL = root._axisRange("l")
            var rangeR = root._axisRange("r")
            var axisText = Math.max(10, h * 0.062)
            ctx.font = axisText + "px sans-serif"
            ctx.textBaseline = "middle"

            // 网格（横 4 条）+ 左右轴刻度值
            ctx.lineWidth = 1
            for (var g = 0; g <= 4; ++g) {
                var gy = plotT + plotH * g / 4
                ctx.strokeStyle = "rgba(148,163,184,0.16)"
                ctx.beginPath()
                ctx.moveTo(plotL, gy); ctx.lineTo(plotR, gy); ctx.stroke()
                var fr = 1 - g / 4
                ctx.fillStyle = Theme.textSecondary
                ctx.textAlign = "right"
                ctx.fillText(root._fmt(rangeL[0] + (rangeL[1] - rangeL[0]) * fr), plotL - 4, gy)
                ctx.textAlign = "left"
                ctx.fillText(root._fmt(rangeR[0] + (rangeR[1] - rangeR[0]) * fr), plotR + 4, gy)
            }

            var n = root.samples.length
            // 折线：x 均匀铺满时间窗，null 断段
            for (var f = 0; f < root.fields.length; ++f) {
                var vals = root.fields[f]._values || []
                if (vals.length === 0) continue
                var range = root.fields[f].axis === "l" ? rangeL : rangeR
                ctx.strokeStyle = root.fields[f].color
                ctx.lineWidth = 1.6
                ctx.beginPath()
                var pen = false
                for (var i = 0; i < vals.length; ++i) {
                    var v = vals[i]
                    if (v === null || v === undefined || !isFinite(v)) { pen = false; continue }
                    var px = (n <= 1) ? plotL + plotW / 2
                                      : plotL + plotW * i / (n - 1)
                    var py = plotB - plotH * (v - range[0]) / (range[1] - range[0])
                    if (!pen) { ctx.moveTo(px, py); pen = true }
                    else ctx.lineTo(px, py)
                }
                ctx.stroke()
            }

            // 图例（右上角纵排）：名称 + 当前值 + 单位
            ctx.textBaseline = "middle"
            var ly = plotT + 4
            ctx.font = "bold " + axisText + "px sans-serif"
            for (var l = 0; l < root.fields.length; ++l) {
                var fd = root.fields[l]
                var vals2 = fd._values || []
                var cur = vals2.length ? vals2[vals2.length - 1] : null
                ctx.fillStyle = fd.color
                ctx.textAlign = "right"
                ctx.fillText(fd.name + " " + root._fmt(cur) + " " + fd.unit,
                             plotR - 6, ly + l * (axisText + 4))
            }

            // 底部时间窗说明
            if (root.windowLabel !== "") {
                ctx.fillStyle = Theme.textSecondary
                ctx.textAlign = "center"
                ctx.fillText(root.windowLabel, (plotL + plotR) / 2, h - root.padB / 2)
            }
        }
    }
}
