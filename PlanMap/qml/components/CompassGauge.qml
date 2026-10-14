import QtQuick 2.12

// 航向罗盘（航空电子 HSI 风格）。
//
// 2026-10 完整替换为"表盘固定 + 中心指针独立旋转"形态（双层 Canvas）：
//   · 静态层 dialCanvas：纯色盘面、固定刻度盘（10° 次/30° 主 + N/E/S/W、
//     航空十位数标签）、北向三角、中性外环——仅尺寸变化时重绘一次
//   · 动态层 needleCanvas：中心航向指针随 heading 旋转（300ms OutCubic、
//     最短角差解缠）、返航/航点方位标记、金色机头基准箭头、读数窗
//
// 去装饰化（P3）：初版的径向渐变底盘、每刻度 2px 发光、全盘玻璃高光/
// 暗角、霓虹青主色均为装饰堆料，参考真实 HSI/PFD 回归朴素——纯色近黑
// 盘面、白/灰刻度、零发光。发光在强光野外的可读性反而更差。
//
// 业务契约（与 main.qml 绑定、tst_mapqml 锚定一致）：
//   valid=false 不是"航向未知读数"，必须显示"无航向数据"遮罩。
//   homeBearing（返航方位）/ waypointBearing（航点方位）用绝对方位角，
//   -1 = 无数据（对应标记隐藏）——这两个"该往哪转"的标记必须保留。
Item {
    id: root

    property real heading: 0
    property real homeBearing: -1
    property real waypointBearing: -1
    property bool valid: true

    implicitWidth: 106
    implicitHeight: 106

    // 色板统一走 Theme 单例（视觉体系单一真相）
    readonly property color cPrimary:   Theme.hudPrimary
    readonly property color cGold:      Theme.hudGold
    readonly property color cMinorTick: Theme.hudMinor
    readonly property string monoFamily:
        Qt.platform.os === "windows" ? "Consolas"
      : Qt.platform.os === "osx"    ? "Menlo"
      : "DejaVu Sans Mono"

    // 解缠显示值：359°↔0° 交界取最短角差，指针不反向扫大半圈；
    // 300ms OutCubic（规范 300~500ms，起步即满速、低滞后）。
    property real _dispHeading: 0
    Behavior on _dispHeading { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }

    // 读屏可达（P1 评审修复）：Canvas 是哑元素，读屏用户原本感知不到航向
    // 与两个"该往哪转"的方位标记，invalid 遮罩（"无航向数据"）同样不可达。
    // 返航/航点方位是罗盘独有的判读信息，一并进入语义层。
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? "航向罗盘：航向 " + Math.round(heading) + " 度"
          + (homeBearing >= 0 ? "，返航方位 " + Math.round(homeBearing) + " 度" : "")
          + (waypointBearing >= 0 ? "，航点方位 " + Math.round(waypointBearing) + " 度" : "")
        : "航向罗盘：无航向数据"
    // 初始化：onCompleted 直接同步调用 _rebuild() 建立几何缓存。
    // ⚠ 不能只依赖 onWidthChanged → Qt.callLater：加载期排队的 callLater
    // 回调存在丢失风险（实测 106px 实例 geo 建立失败、Canvas 整体不渲染，
    // 表现即"罗盘不显示"）——同步初始化是唯一可靠路径。
    Component.onCompleted: {
        _dispHeading = heading
        _rebuild()
    }
    onHeadingChanged: {
        if (!valid) return
        var d = ((heading - _dispHeading + 540) % 360) - 180
        _dispHeading = ((_dispHeading + d) % 360 + 360) % 360
    }
    onValidChanged: {
        if (valid) _dispHeading = heading
        dialCanvas.requestPaint()
        needleCanvas.requestPaint()
    }

    Timer {
        id: repaintTimer
        interval: 33
        onTriggered: needleCanvas.requestPaint()
    }
    on_DispHeadingChanged: repaintTimer.restart()
    onHomeBearingChanged: needleCanvas.requestPaint()
    onWaypointBearingChanged: needleCanvas.requestPaint()
    // 主题过渡（P2 双主题）：外环 gaugeRing 随 UI 主题（罗盘内盘是暗玻璃
    // 军标风格固定），Canvas 不追踪绑定——挂 themeProgress 触发静态层重绘。
    Connections {
        target: Theme
        onThemeProgressChanged: dialCanvas.requestPaint()
    }

    // 静态刻度表（预生成缓存）：每 10° 一刻度，30° 倍数为主刻度带标签
    readonly property var cardMarks: {
        var a = []
        var cardinal = { 0: "N", 90: "E", 180: "S", 270: "W" }
        for (var d = 0; d < 360; d += 10) {
            var isMajor = d % 30 === 0
            a.push({
                deg: d, major: isMajor,
                label: isMajor ? (cardinal[d] !== undefined ? cardinal[d] : String(d / 10)) : ""
            })
        }
        return a
    }

    // ===== 几何缓存（root 级单一来源，两层 Canvas 共用）=====
    // 指针旋转围绕与盘面同一 (cx, cy) → 旋转中心严格对齐。
    property var geo: null
    onWidthChanged:  Qt.callLater(_rebuild)
    onHeightChanged: Qt.callLater(_rebuild)
    function _rebuild() {
        if (width < 8 || height < 8) return
        var R = Math.min(width, height) / 2 - 2
        geo = {
            cx: width / 2, cy: height / 2, R: R,
            tickFont:     Math.max(12, Math.round(R * 0.085)),
            cardinalFont: Math.max(12, Math.round(R * 0.105)),
            readoutFont:  Math.max(12, Math.round(R * 0.14)),
            hdgTagFont:   Math.max(12, Math.round(R * 0.062))
        }
        dialCanvas.requestPaint()
        needleCanvas.requestPaint()
    }

    // ==================== 静态层：盘面（固定不旋转）=======================
    Canvas {
        id: dialCanvas
        anchors.fill: parent
        antialiasing: true
        onAvailableChanged: requestPaint()

        onPaint: {
            if (!root.geo) return
            var ctx = getContext("2d")
            var cx = root.geo.cx, cy = root.geo.cy, R = root.geo.R
            ctx.clearRect(0, 0, width, height)

            // ---- 盘面（纯色近黑，真实 HSI 惯例；替代旧径向渐变玻璃底）----
            ctx.fillStyle = Theme.hudPanel.toString()
            ctx.beginPath(); ctx.arc(cx, cy, R, 0, 2 * Math.PI); ctx.fill()

            // ---- 外环 ----
            // invalid 态同样画完整盘面（刻度/标签/北三角），由上层半透明
            // 遮罩 + "无航向数据"文字表达状态——此前 invalid 只画暗灰轮廓，
            // 与面板同色系导致整个组件视觉上近乎隐形（"罗盘不显示"根因）。
            // 指针与读数窗仍在动态层按 valid 早退，不伪装读数。
            ctx.strokeStyle = Theme.gaugeRing.toString()
            ctx.lineWidth = 2
            ctx.beginPath(); ctx.arc(cx, cy, R, 0, 2 * Math.PI); ctx.stroke()

            // ---- 固定刻度盘（不随 heading 旋转，无任何动画/位移）。零发光。----
            ctx.save()
            ctx.beginPath(); ctx.arc(cx, cy, R - 1, 0, 2 * Math.PI); ctx.clip()
            ctx.textAlign = "center"; ctx.textBaseline = "middle"
            for (var i = 0; i < cardMarks.length; i++) {
                var m = cardMarks[i]
                var rad = (m.deg - 90) * Math.PI / 180    // 0° 在正上方（航空约定）
                var cosr = Math.cos(rad), sinr = Math.sin(rad)
                var len = m.major ? R * 0.13 : R * 0.06
                ctx.strokeStyle = m.major ? cPrimary.toString() : cMinorTick.toString()
                ctx.lineWidth = m.major ? 1.5 : 1         // 1px 细线刻度风格
                ctx.beginPath()
                ctx.moveTo(cx + cosr * (R * 0.96 - len), cy + sinr * (R * 0.96 - len))
                ctx.lineTo(cx + cosr * R * 0.96, cy + sinr * R * 0.96)
                ctx.stroke()
                if (m.major) {
                    var isCardinal = m.label.length === 1 && isNaN(m.label)
                    ctx.fillStyle = isCardinal ? cPrimary.toString() : cMinorTick.toString()
                    ctx.font = (isCardinal ? "bold " : "") + (isCardinal ? root.geo.cardinalFont : root.geo.tickFont) + "px " + monoFamily
                    ctx.fillText(m.label, cx + cosr * R * 0.72, cy + sinr * R * 0.72)
                }
            }
            // 北向三角：盘面 0° 处（盘固定 → 恒在正上方）
            ctx.fillStyle = cPrimary.toString()
            var nRad = -Math.PI / 2
            ctx.beginPath()
            ctx.moveTo(cx + Math.cos(nRad) * R * 0.985, cy + Math.sin(nRad) * R * 0.985)
            ctx.lineTo(cx + Math.cos(nRad - 0.10) * R * 0.86, cy + Math.sin(nRad - 0.10) * R * 0.86)
            ctx.lineTo(cx + Math.cos(nRad + 0.10) * R * 0.86, cy + Math.sin(nRad + 0.10) * R * 0.86)
            ctx.closePath(); ctx.fill()
            ctx.restore()   // 视口裁剪结束
        }
    }

    // ============ 动态层：指针 + 方位标记 + 读数窗（按需重绘）============
    Canvas {
        id: needleCanvas
        anchors.fill: parent
        antialiasing: true
        onAvailableChanged: requestPaint()

        onPaint: {
            if (!root.geo || !root.valid) return
            var ctx = getContext("2d")
            var cx = root.geo.cx, cy = root.geo.cy, R = root.geo.R
            ctx.clearRect(0, 0, width, height)
            ctx.save()
            ctx.beginPath(); ctx.arc(cx, cy, R - 1, 0, 2 * Math.PI); ctx.clip()

            // ---- 返航/航点方位标记（绝对方位，固定盘面位置）。零发光。----
            // homeBearing：空心白环（返航）
            if (homeBearing >= 0) {
                var hr = (homeBearing - 90) * Math.PI / 180
                var ringR = R * 0.62
                ctx.strokeStyle = cPrimary.toString()
                ctx.lineWidth = 2
                ctx.beginPath()
                ctx.arc(cx + Math.cos(hr) * ringR, cy + Math.sin(hr) * ringR, R * 0.07, 0, 2 * Math.PI)
                ctx.stroke()
            }
            // waypointBearing：实心三角（航点，与地图航线同色——mapRoute
            // 固定亮青是信息编码而非装饰，罗盘内盘暗色不随主题，
            // 信息色随主题会在暗盘上翻转）
            if (waypointBearing >= 0) {
                var br = (waypointBearing - 90) * Math.PI / 180
                var tip = R * 0.86, base = R * 0.74, half = 0.10
                ctx.fillStyle = Theme.mapRoute.toString()
                ctx.beginPath()
                ctx.moveTo(cx + Math.cos(br) * tip, cy + Math.sin(br) * tip)
                ctx.lineTo(cx + Math.cos(br - half) * base, cy + Math.sin(br - half) * base)
                ctx.lineTo(cx + Math.cos(br + half) * base, cy + Math.sin(br + half) * base)
                ctx.closePath(); ctx.fill()
            }

            // ---- 中心航向指针：随 heading 平滑旋转的独立箭头 ----
            // translate 后原点即圆心（geo 与盘面同一来源 → 旋转中心严格对齐）。
            // 本坐标系内一律相对坐标——叠加 cx/cy 会双重平移把指针画出画布
            // （上一版缺陷记录，勿回退）。
            ctx.save()
            ctx.translate(cx, cy)
            ctx.rotate(_dispHeading * Math.PI / 180)   // 0°→指上(N)，顺时针增大
            // 主针（亮灰白）：细长箭头形，尖端指向航向方位
            ctx.fillStyle = cPrimary.toString()
            ctx.beginPath()
            ctx.moveTo(0, -R * 0.60)                   // 尖端（不触及标签环 R*0.72）
            ctx.lineTo(-R * 0.045, -R * 0.08)
            ctx.lineTo(R * 0.045, -R * 0.08)
            ctx.closePath(); ctx.fill()
            // 尾针（中灰）：反方向短尾，便于辨认指向
            ctx.fillStyle = cMinorTick.toString()
            ctx.beginPath()
            ctx.moveTo(0, R * 0.22)
            ctx.lineTo(-R * 0.028, 0)
            ctx.lineTo(R * 0.028, 0)
            ctx.closePath(); ctx.fill()
            // 中心轴帽（金色小圆点，压住针根交界）
            ctx.fillStyle = cGold.toString()
            ctx.beginPath(); ctx.arc(0, 0, R * 0.032, 0, 2 * Math.PI); ctx.fill()
            ctx.restore()   // 指针旋转坐标系结束

            // ---- 顶部固定航向指示箭头（金色机头基准，不随指针旋转）----
            ctx.fillStyle = cGold.toString()
            ctx.beginPath()
            ctx.moveTo(cx, cy - R * 0.84)              // 尖端指向盘面（机头方向）
            ctx.lineTo(cx - R * 0.055, cy - R * 0.985)
            ctx.lineTo(cx + R * 0.055, cy - R * 0.985)
            ctx.closePath(); ctx.fill()

            // ---- 中心航向读数窗（等宽字体，实时数值；盖住指针根部）----
            // 纯黑底 + 中性描边 + 白字（真实 HSI 读数窗惯例，无发光无玻璃）。
            var bw = R * 0.52, bh = R * 0.20
            ctx.fillStyle = Theme.hudPanel.toString()
            ctx.fillRect(cx - bw / 2, cy - bh / 2, bw, bh)
            ctx.strokeStyle = Theme.hudBezel.toString()
            ctx.lineWidth = 1
            ctx.strokeRect(cx - bw / 2, cy - bh / 2, bw, bh)
            var hdg = Math.round(((_dispHeading % 360) + 360) % 360)
            ctx.fillStyle = cPrimary.toString()
            ctx.font = "bold " + root.geo.readoutFont + "px " + monoFamily
            ctx.textAlign = "center"; ctx.textBaseline = "middle"
            ctx.fillText(hdg.toString().padStart(3, "0") + "\u00B0", cx, cy)
            // "HDG" 小标签（读数窗上方）
            ctx.font = root.geo.hdgTagFont + "px " + monoFamily
            ctx.fillText("HDG", cx, cy - bh / 2 - root.geo.hdgTagFont * 0.8)

            ctx.restore()   // 视口裁剪结束
        }
    }

    // 无效遮罩（测试锚定："无航向数据"字符串不得改动）。
    // 用 hudMask/hudMaskText 固定暗玻璃：仪表球本身不随主题，遮罩跟着翻
    // 会在浅色主题下变成白玻璃压暗盘的怪异混搭。
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: Theme.hudMask
        visible: !root.valid
        Text {
            anchors.centerIn: parent
            text: "无航向数据"
            font.pixelSize: 10
            font.bold: true
            color: Theme.hudMaskText
        }
    }
}
