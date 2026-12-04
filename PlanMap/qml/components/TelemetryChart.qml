import QtQuick 2.12
import QtQuick.Window 2.12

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
    // UX-MI-06：事件标记（{tMs, level, kind, text}），与样本 t 同一时间轴
    property var events: []
    property string windowLabel: ""   // 底部时间窗说明，如"最近 5 分钟 · 2 Hz"
    // 触摸模式（B-2 第四批）：图例色块热区从 18px 扩到 30px（44 目标下
    // 10px 色块做不到，靠扩展命中区逼近），调用方传 root.touchMode
    property bool touchHints: false

    // ---- UX-MI-09：缩放 / 平移（只在曲线自身的 MouseArea 内响应）----
    // 曲线页在右栏，与地图不同容器——滚轮/拖动不经过地图手势链，不存在
    // "缩放地图还是缩放曲线"的歧义。
    //   zoomFactor：1 = 整窗；上限 20（再放大只剩个位数样本，没有信息量）；
    //   zoomCenter：可见窗口中心在样本序列上的归一位置（0..1）；
    //   双击复位；放大状态在右下角显示倍数与复位提示。
    property real zoomFactor: 1.0
    property real zoomCenter: 0.5
    readonly property bool zoomable: samples.length > 8
    readonly property bool zoomed: zoomFactor > 1.001

    // 可见窗口（原始索引区间，浮点闭区间）。zoomFactor=1 时覆盖全部样本。
    function _viewWindow() {
        var n = root.samples.length
        if (n <= 2 || root.zoomFactor <= 1.001)
            return { i0: 0, i1: Math.max(0, n - 1) }
        var span = (n - 1) / root.zoomFactor
        var center = root.zoomCenter * (n - 1)
        var i0 = Math.max(0, Math.min(n - 1 - span, center - span / 2))
        return { i0: i0, i1: i0 + span }
    }
    // 以 anchorFrac（绘图区归一 x）为锚点缩放：光标下的样本位置保持不动。
    function zoomBy(factor, anchorFrac) {
        var n = root.samples.length
        if (n <= 2)
            return
        var oldZoom = root.zoomFactor
        var newZoom = Math.max(1.0, Math.min(20.0, oldZoom * factor))
        if (Math.abs(newZoom - oldZoom) < 1e-6)
            return
        var w = root._viewWindow()
        var anchor = (anchorFrac === undefined) ? 0.5 : Math.max(0, Math.min(1, anchorFrac))
        var absFrac = (w.i0 + (w.i1 - w.i0) * anchor) / (n - 1)
        var spanFrac = 1.0 / newZoom
        root.zoomFactor = newZoom
        root.zoomCenter = Math.max(spanFrac / 2,
                                   Math.min(1 - spanFrac / 2, absFrac))
        canvas.requestPaint()
    }
    function panTo(center) {
        var n = root.samples.length
        if (n <= 2 || !root.zoomed)
            return
        var spanFrac = 1.0 / root.zoomFactor
        root.zoomCenter = Math.max(spanFrac / 2,
                                   Math.min(1 - spanFrac / 2, center))
        canvas.requestPaint()
    }
    function resetZoom() {
        if (!root.zoomed)
            return
        root.zoomFactor = 1.0
        root.zoomCenter = 0.5
        canvas.requestPaint()
    }

    // 悬停状态（F-3）：_hoverActive 悬停于绘图区时为真，_hoverX 为容器内 x。
    // 只影响绘制（参考线 + 浮签），不参与任何计算管线。
    property bool _hoverActive: false
    property real _hoverX: 0

    // 读屏可达（P1 评审修复）：Canvas 是哑元素。曲线当前值只活在悬停画布
    // 上，读屏至少要能感知"有哪些序列、当前时间窗"。
    Accessible.role: Accessible.Graphic
    Accessible.name: "遥测曲线图" + (windowLabel !== "" ? "，" + windowLabel : "")
                     + "，序列 " + fields.length + " 条"
                     + (zoomed ? "，已放大 " + zoomFactor.toFixed(1) + " 倍"
                               : "")

    readonly property real axisPad: 0.08
    readonly property int padL: 46
    readonly property int padR: 46
    // 顶部留白 = 图例行实际高度 + 8：图例从绘图区上方独立成行（2026-11-27
    // 布局整改，原 Canvas 右上角纵排图例压在绘图区、窄栏下与右轴刻度挤压）
    readonly property int padT: Math.round(legendBar.height + 8)
    readonly property int padB: 20

    // 抽列 + 重绘全部内置在组件里 —— 实例侧绝不能再写 onSamplesChanged：
    // QML 的实例级 handler 会覆盖组件级同名 handler（单一定义语义），
    // 曾经把"抽列+重绘"挂在调用方侧，任何人加一个实例 handler 就会
    // 静默吞掉整条重绘链。
    onSamplesChanged: if (visible) refresh()
    onFieldsChanged: refresh()
    onEventsChanged: if (visible) canvas.requestPaint()
    Component.onCompleted: refresh()
    // 页签不可见时不做抽列（1800 点 × 字段的复制在四张图上每 2Hz 白做）；
    // 重新可见时补一次，保证切回图表页数据是最新的
    onVisibleChanged: if (visible) refresh()
    onWidthChanged: canvas.requestPaint()
    onHeightChanged: canvas.requestPaint()
    // 主题过渡（P2 双主题）：绘图区底/网格/参考线直接读 Theme token，
    // Canvas 不追踪绑定——挂 themeProgress 每帧重绘一次（240ms 一次性成本）。
    // 序列色经 fields 数组绑定自动更新（onFieldsChanged → refresh 已覆盖）。
    Connections {
        target: Theme
        onThemeProgressChanged: canvas.requestPaint()
    }

    // 某轴的值域。无效值（null/非有限数）与被关闭的序列不参与；无有效值回退 [0,1]。
    // enabled 语义：未定义视为 true（调用方 fields 不必写该字段），显式 false 关闭。
    function _fieldOn(f) {
        return root.fields[f].enabled !== false
    }

    function _axisRange(axis) {
        var w = root._viewWindow()
        var from = Math.max(0, Math.floor(w.i0))
        var lo = Number.POSITIVE_INFINITY, hi = Number.NEGATIVE_INFINITY
        for (var f = 0; f < fields.length; ++f) {
            if (fields[f].axis !== axis || !root._fieldOn(f)) continue
            var vals = fields[f]._values || []
            var to = Math.min(vals.length - 1, Math.ceil(w.i1))
            for (var i = from; i <= to; ++i) {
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
        var s = Math.abs(v) >= 100 ? v.toFixed(0) : v.toFixed(1)
        // 负零归一（2026-11-18 截图审查）：-0.04 四舍五入成 "-0.0"，
        // 读感是负值，与详情页 telemetryValue 的负零处理保持一致。
        if (parseFloat(s) === 0) s = s.replace("-", "")
        return s
    }

    // 把样本列抽到 fields._values 并重绘。已由组件内 samples/fields 变化
    // 自动触发；公开出来供外部在数组成员原地修改（引用不变）后手动驱动。
    function refresh() {
        for (var f = 0; f < fields.length; ++f) {
            var key = fields[f].key
            var col = []
            for (var i = 0; i < samples.length; ++i) col.push(samples[i][key])
            fields[f]._values = col
        }
        canvas.requestPaint()
    }

    // min/max 抽稀（性能）：样本数超过 maxPoints（≈绘图区像素数）时按桶
    // 聚合，每桶输出 min/max 两点。返回值是**原始样本索引数组**（升序），
    // null 桶以 -1 占位表示断线——绘制与悬停参考线共用同一套"原始索引→x"
    // 映射，排查轮 C2 的两套坐标系错位（≤1 桶宽）从根上消除。
    // 选 min/max 而不是等距抽样：等距抽样会削平尖峰——电池突降、RSSI
    // 毛刺恰恰是最需要保留的告警形状。悬停读数与图例当前值走原始 _values。
    // UX-MI-09：可选 from/to 只抽稀当前可见窗口（缩放后不必再算全量）。
    function _decimate(values, maxPoints, from, to) {
        var start = (from === undefined) ? 0 : Math.max(0, Math.floor(from))
        var end = (to === undefined) ? values.length - 1
                                     : Math.min(values.length - 1, Math.ceil(to))
        var n = end - start + 1
        var out = []
        if (n <= 0)
            return out
        if (n <= maxPoints) {
            for (var i = start; i <= end; ++i) out.push(i)
            return out
        }
        var bucket = Math.ceil(n / maxPoints)
        for (var s = start; s <= end; s += bucket) {
            var e = Math.min(s + bucket, end + 1)
            var lo = -1, hi = -1
            for (var i = s; i < e; ++i) {
                var v = values[i]
                if (v === null || v === undefined || !isFinite(v)) continue
                if (lo < 0 || v < values[lo]) lo = i
                if (hi < 0 || v >= values[hi]) hi = i
            }
            if (lo < 0) { out.push(-1); continue }
            // 桶内按索引升序输出（min/max 谁先出现谁在前）——
            // x 用原始索引映射后时间单调，不产生回折线段
            if (lo <= hi) {
                out.push(lo)
                if (hi !== lo) out.push(hi)
            } else {
                out.push(hi)
                out.push(lo)
            }
        }
        return out
    }

    Canvas {
        id: canvas
        anchors.fill: parent
        antialiasing: true
        onAvailableChanged: requestPaint()
        // 高 DPI 锐化（Qt 5.12 的 Canvas 不感知 devicePixelRatio）：
        // 画布按物理像素分配，onPaint 里用绝对变换缩回逻辑坐标绘制——
        // 否则 Windows 150%/200% 缩放下整张曲线图会被纹理放大成软边。
        readonly property real dpr: Screen.devicePixelRatio > 0
                                    ? Screen.devicePixelRatio : 1
        canvasSize: Qt.size(Math.max(1, Math.round(width * dpr)),
                            Math.max(1, Math.round(height * dpr)))

        onPaint: {
            var ctx = getContext("2d")
            var w = width, h = height
            // setTransform 是绝对值（不是 scale 叠加）：跨帧状态累积不生效
            ctx.setTransform(1, 0, 0, 1, 0, 0)
            ctx.clearRect(0, 0, canvasSize.width, canvasSize.height)
            ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
            var plotL = root.padL, plotR = w - root.padR
            var plotT = root.padT, plotB = h - root.padB
            var plotW = plotR - plotL, plotH = plotB - plotT
            if (plotW < 40 || plotH < 30) return

            // 绘图区底：纯色随主题（深色暗板 / 浅色白板）——轴刻度文字走
            // textSecondary 随主题翻转，底不跟着翻会在浅色下失去对比。
            // 企业级终审（P3）：渐变已移除，专业图表绘图区一律纯色。
            ctx.fillStyle = Theme.chartBg.toString()
            ctx.fillRect(plotL, plotT, plotW, plotH)

            var rangeL = root._axisRange("l")
            var rangeR = root._axisRange("r")
            var axisText = Math.max(10, h * 0.062)
            ctx.font = axisText + "px " + Theme.fontFamilyMono
            ctx.textBaseline = "middle"

            // 网格（横 4 条）+ 有启用序列的轴的刻度值。2026-11-27 布局整改：
            // 没有启用序列的轴不画刻度（振动图三序列全在左轴，右轴曾画一份
            // [0,1] 兜底数字，纯噪声）；双轴都有序列时才左右各一列。
            var hasL = false, hasR = false
            for (var a = 0; a < root.fields.length; ++a) {
                if (!root._fieldOn(a)) continue
                if (root.fields[a].axis === "l") hasL = true
                else hasR = true
            }
            ctx.lineWidth = 1
            for (var g = 0; g <= 4; ++g) {
                var gy = plotT + plotH * g / 4
                ctx.strokeStyle = Theme.chartGrid.toString()
                ctx.beginPath()
                ctx.moveTo(plotL, gy); ctx.lineTo(plotR, gy); ctx.stroke()
                var fr = 1 - g / 4
                ctx.fillStyle = Theme.textSecondary
                if (hasL) {
                    ctx.textAlign = "right"
                    ctx.fillText(root._fmt(rangeL[0] + (rangeL[1] - rangeL[0]) * fr), plotL - 4, gy)
                }
                if (hasR) {
                    ctx.textAlign = "left"
                    ctx.fillText(root._fmt(rangeR[0] + (rangeR[1] - rangeR[0]) * fr), plotR + 4, gy)
                }
            }

            var n = root.samples.length
            // UX-MI-09：可见窗口（原始索引区间）——绘制/抽稀/事件/悬停
            // 共用同一套映射，缩放下不会出现两套坐标系。
            var view = root._viewWindow()
            var vSpan = Math.max(1e-6, view.i1 - view.i0)
            var vStart = view.i0
            // 折线：x 均匀铺满时间窗，null 断段；关闭的序列不参与轴范围与绘制。
            // 绘制走 min/max 抽稀（_decimate 返回原始索引数组），绘制点与
            // 悬停参考线用同一套"原始索引→x"映射（C2）；轴范围/图例/悬停
            // 读数仍基于原始 _values。
            for (var f = 0; f < root.fields.length; ++f) {
                if (!root._fieldOn(f)) continue
                var vals = root.fields[f]._values || []
                if (vals.length === 0) continue
                var pts = root._decimate(vals, Math.max(2, Math.floor(plotW)),
                                         view.i0, view.i1)
                var m = pts.length
                var range = root.fields[f].axis === "l" ? rangeL : rangeR
                ctx.strokeStyle = root.fields[f].color
                ctx.lineWidth = 1.6
                ctx.beginPath()
                var pen = false
                for (var i = 0; i < m; ++i) {
                    var raw = pts[i]
                    if (raw < 0) { pen = false; continue }   // null 桶断线
                    var v = vals[raw]
                    if (v === null || v === undefined || !isFinite(v)) { pen = false; continue }
                    var px = (n <= 1) ? plotL + plotW / 2
                                      : plotL + plotW * (raw - vStart) / vSpan
                    var py = plotB - plotH * (v - range[0]) / (range[1] - range[0])
                    if (!pen) { ctx.moveTo(px, py); pen = true }
                    else ctx.lineTo(px, py)
                }
                ctx.stroke()
            }

            // UX-MI-06：事件竖线（告警/失败红、命令/恢复 accent），
            // 只按样本时间轴映射；事件文本仍在消息中心，不压绘图区。
            // UX-MI-09：时间轴取可见窗口首尾样本，放大后事件跟着曲线走。
            if (root.events.length > 0 && n > 1) {
                var ti0 = Math.max(0, Math.min(n - 1, Math.floor(view.i0)))
                var ti1 = Math.max(ti0, Math.min(n - 1, Math.ceil(view.i1)))
                var t0 = root.samples[ti0].t
                var t1 = root.samples[ti1].t
                if (t0 > 0 && t1 > t0) {
                    for (var e = 0; e < root.events.length; ++e) {
                        var ev = root.events[e]
                        if (!ev || ev.tMs < t0 || ev.tMs > t1) continue
                        var ex = plotL + plotW * (ev.tMs - t0) / (t1 - t0)
                        ctx.strokeStyle = (ev.level === "fatal" || ev.level === "warn")
                                          ? Theme.danger : Theme.accent
                        ctx.globalAlpha = 0.35
                        ctx.lineWidth = 1
                        ctx.beginPath()
                        ctx.moveTo(ex, plotT)
                        ctx.lineTo(ex, plotB)
                        ctx.stroke()
                        ctx.globalAlpha = 1.0
                    }
                }
            }

            // 悬停参考线 + 读数：hoverX 有效时按 x 反推最近样本索引，
            // 参考线贯穿绘图区，顶部浮签列出各开启序列在该时刻的值。
            // null 点不显示读数（不能拿 0 冒充）。UX-MI-09：索引落在可见窗口内。
            if (root._hoverActive && n > 0) {
                var hi = (n <= 1) ? 0
                                  : Math.round(vStart
                                               + (root._hoverX - plotL) / plotW * vSpan)
                hi = Math.max(Math.floor(vStart),
                              Math.min(Math.ceil(view.i1), Math.min(n - 1, hi)))
                var hx = (n <= 1) ? plotL + plotW / 2
                                  : plotL + plotW * (hi - vStart) / vSpan
                ctx.strokeStyle = Theme.chartGuide.toString()
                ctx.lineWidth = 1
                ctx.beginPath()
                ctx.moveTo(hx, plotT); ctx.lineTo(hx, plotB); ctx.stroke()

                var tipY = plotT + 4
                ctx.font = axisText + "px " + Theme.fontFamilyMono
                ctx.textBaseline = "middle"
                ctx.textAlign = "left"
                for (var t = 0; t < root.fields.length; ++t) {
                    if (!root._fieldOn(t)) continue
                    var tv = (root.fields[t]._values || [])[hi]
                    if (tv === null || tv === undefined || !isFinite(tv)) continue
                    var tipText = root.fields[t].name + " " + root._fmt(tv) + " " + root.fields[t].unit
                    var tipW = ctx.measureText(tipText).width + 10
                    ctx.fillStyle = Theme.chartTipBg
                    ctx.fillRect(Math.min(hx + 4, plotR - tipW), tipY, tipW, axisText + 6)
                    ctx.fillStyle = root.fields[t].color
                    ctx.fillText(tipText, Math.min(hx + 9, plotR - tipW + 5), tipY + (axisText + 6) / 2)
                    tipY += axisText + 8
                }
            }

            // 图例已迁到绘图区上方（QML legendBar，见文件尾）：Canvas 内
            // 不再绘制纵排图例，绘图区只留网格/曲线/悬停浮签。

            // 底部时间窗说明
            if (root.windowLabel !== "") {
                ctx.fillStyle = Theme.textSecondary
                ctx.textAlign = "center"
                ctx.fillText(root.windowLabel, (plotL + plotR) / 2, h - root.padB / 2)
            }
        }
    }

    // 悬停 + 缩放/平移捕获：悬停只取 x（时间维），参考线 + 浮签由 paint
    // 绘制；滚轮缩放、左键拖动平移、双击复位（UX-MI-09）。曲线页在右栏，
    // 与地图不同容器，滚轮不会与地图手势争抢。
    MouseArea {
        id: plotMouse
        anchors.fill: parent
        // 只覆盖绘图区（2026-11-27 布局整改）：图例行在上方，悬停图例时
        // 不应出现参考线/浮签
        anchors.topMargin: root.padT
        hoverEnabled: true
        // 未放大时不接管左键：拖动事件继续传给外层 Flickable（曲线页可滚动）；
        // 放大后才接管拖动做平移。滚轮不受 acceptedButtons 影响。
        acceptedButtons: root.zoomed ? Qt.LeftButton : Qt.NoButton
        property real pressX: 0
        property real pressCenter: 0.5

        function plotWidth() {
            return Math.max(1, root.width - root.padL - root.padR)
        }

        onPressed: {
            pressX = mouse.x
            pressCenter = root.zoomCenter
        }
        onPositionChanged: {
            root._hoverActive = true
            root._hoverX = mouse.x
            if (root.zoomed && (mouse.buttons & Qt.LeftButton)) {
                var w = root._viewWindow()
                var spanFrac = (root.samples.length > 1)
                        ? (w.i1 - w.i0) / (root.samples.length - 1) : 1
                root.panTo(pressCenter - (mouse.x - pressX) / plotWidth() * spanFrac)
            }
            canvas.requestPaint()
        }
        onExited: {
            root._hoverActive = false
            canvas.requestPaint()
        }
        onWheel: {
            if (!root.zoomable) return
            var anchor = Math.max(0, Math.min(1,
                    (wheel.x - root.padL) / plotWidth()))
            root.zoomBy(wheel.angleDelta.y > 0 ? 1.25 : 0.8, anchor)
        }
        onDoubleClicked: root.resetZoom()
    }

    // 缩放状态提示（放大后才出现，不占常态版面）
    Text {
        visible: root.zoomed
        anchors {
            right: parent.right
            bottom: parent.bottom
            rightMargin: root.padR
            bottomMargin: 1
        }
        text: "×" + root.zoomFactor.toFixed(1) + " · 双击复位"
        font.pixelSize: Theme.fontCaption
        font.family: Theme.fontFamilyMono
        color: Theme.textSecondary
        width: Math.min(implicitWidth, root.width - root.padL - root.padR)
        horizontalAlignment: Text.AlignRight
        elide: Text.ElideRight
    }

    // 图例色块开关（F-3，2026-11-27 布局整改）：从 Canvas 右上角纵排迁到
    // 绘图区上方横向排列——原图例压在绘图区里，窄栏下与右轴刻度互相挤压，
    // 空数据时尤其杂乱。色块即开关（点击切换序列 enabled，读屏语义不变），
    // 名称/当前值/单位同排，宽度不足时 Flow 自动折行。
    property int _legendRevision: 0

    function _lastSampleValue(key) {
        var s = root.samples       // 显式依赖：新快照引用变化触发当前值重算
        if (!s || s.length === 0) return null
        return s[s.length - 1][key]
    }

    Flow {
        id: legendBar
        anchors { left: parent.left; right: parent.right; top: parent.top }
        spacing: Theme.spaceSM
        // 折行改变高度 → padT 变化 → 重绘绘图区（避免图例压住网格）
        onHeightChanged: canvas.requestPaint()

        Repeater {
            model: root.fields.length
            delegate: Row {
                spacing: Theme.spaceXS
                opacity: {
                    var r = root._legendRevision   // 显式依赖：toggle 后刷新
                    return root._fieldOn(index) ? 1.0 : 0.4
                }

                Rectangle {
                    width: 10; height: 10
                    radius: 2
                    anchors.verticalCenter: parent.verticalCenter
                    // fields 内颜色是 JS 值：显式 String() 归一为颜色字符串，
                    // 否则 QML 报 "Unable to assign QJSValue to QColor"
                    color: root._fieldOn(index) ? String(root.fields[index].color)
                                                : "transparent"
                    border.width: 1
                    border.color: String(root.fields[index].color)

                    // 读屏可达（P1 评审修复）：真实的点击开关（切换序列显隐），
                    // 不加入 Tab 序——低频操作，逐图逐序列 Tab 化会拖累键盘主路径
                    Accessible.role: Accessible.Button
                    Accessible.name: root.fields[index].name + " 显示开关"
                    Accessible.description: root._fieldOn(index)
                                             ? "当前显示，点击隐藏"
                                             : "当前隐藏，点击显示"

                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: root.touchHints ? -10 : -4   // 触摸档热区 30px
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.fields[index].enabled = !root._fieldOn(index)
                            root._legendRevision++
                            root.refresh()
                        }
                    }
                }
                Text {
                    text: root.fields[index].name
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: root._fmt(root._lastSampleValue(root.fields[index].key))
                    font.pixelSize: Theme.fontCaption
                    font.family: Theme.fontFamilyMono
                    color: String(root.fields[index].color)
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: root.fields[index].unit
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }
}
