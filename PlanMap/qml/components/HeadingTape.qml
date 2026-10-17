import QtQuick 2.12

// 横向航向带（PFD HSI 带，2026-10-16）：姿态仪下方的循环刻度航向读数。
//
// 为什么替换罗盘圆盘：返航/航点方位的空间关系已由地图承载（Home H 标记
// + 机标朝向箭头，main.qml vehicleMarker rotation: heading），全圆罗盘
// 只剩"机头朝向"一个数——横向带以更小面积给出同值 + 趋势感（刻度流动），
// 与 AltitudeTape（竖向高度带）构成 PFD 的横纵读数对，正是真实 PFD 的
// ADI + HSI 带构成。CompassGauge 组件保留在 qrc，需要完整 HSI 时可复用。
//
// 绘制与 PFD 暗盘族同语言（2026-10-16 样式统一）：hudPanel 盘面 +
// hudBezel 描边 + hudPrimary 白刻度 + hudMinor 次级 + 中央读数窗，
// 与竖条仪表同一固定色系（不随 UI 主题——同一行仪表混两种色族会在
// 浅色主题下割裂）。
// 数据契约：valid=false 显示 "HDG --" 遮罩，不拿 0° 伪装正北
// （全 UI 铁律：缺失值禁止伪装成读数）。
Item {
    id: root

    property real heading: 0          // 度（0~360，VFR_HUD 航向）
    property bool valid: false

    implicitWidth: 198
    implicitHeight: 36

    onHeadingChanged: tape.requestPaint()
    onValidChanged: tape.requestPaint()

    // 读屏可达（P1 契约同款）：Canvas 是哑元素，状态经 Accessible 语义层
    // 报告，读数与遮罩互斥。
    Accessible.role: Accessible.Graphic
    Accessible.name: valid
        ? "航向带：航向 " + Math.round(heading) + " 度"
        : "航向带：等待航向数据"

    Canvas {
        id: tape
        anchors.fill: parent
        antialiasing: true
        onAvailableChanged: requestPaint()

        onPaint: {
            var ctx = getContext("2d")
            var w = width, h = height
            ctx.clearRect(0, 0, w, h)

            // ---- 盘面（hudPanel 暗盘 + hudBezel 描边，与竖条仪表同语言）----
            ctx.fillStyle = Theme.hudPanel.toString()
            ctx.beginPath()
            ctx.roundedRect(0.5, 0.5, w - 1, h - 1, 6, 6)
            ctx.fill()
            ctx.strokeStyle = Theme.hudBezel.toString()
            ctx.lineWidth = 1
            ctx.stroke()

            if (!root.valid) {
                ctx.fillStyle = Theme.hudMinor.toString()
                ctx.font = "10px " + Theme.fontFamilyMono
                ctx.textAlign = "center"
                ctx.textBaseline = "middle"
                ctx.fillText("HDG", w / 2, h / 2 - 7)
                ctx.fillText("--", w / 2, h / 2 + 7)
                return
            }

            // ---- 循环刻度：可视窗 ±50°。相对角解缠：((deg - hd + 540)
            // % 360) - 180 → -180..179，359°→0° 跳变自然回绕，无需 Behavior。
            // 主刻度每 30° 带航空惯例标签（N/3/6/E/12/15/S/21/24/W/30/33）。
            var ppd = w / 100
            var hd = ((root.heading % 360) + 360) % 360
            var names = { 0: "N", 90: "E", 180: "S", 270: "W" }
            ctx.font = "10px " + Theme.fontFamilyMono
            ctx.textAlign = "center"
            ctx.textBaseline = "middle"
            for (var deg = 0; deg < 360; ++deg) {
                var rel = ((deg - hd + 540) % 360) - 180
                var x = w / 2 + rel * ppd
                if (x < -12 || x > w + 12) continue
                var major = deg % 30 === 0
                var mid = deg % 10 === 0
                ctx.strokeStyle = (major || mid)
                                  ? Theme.hudPrimary.toString()
                                  : Theme.hudMinor.toString()
                ctx.lineWidth = 1
                ctx.beginPath()
                ctx.moveTo(x, 0)
                ctx.lineTo(x, major ? 12 : mid ? 9 : 6)
                ctx.stroke()
                if (major) {
                    ctx.fillStyle = Theme.hudPrimary.toString()
                    ctx.fillText(names[deg] !== undefined ? names[deg]
                                 : String(deg / 10), x, 20)
                }
            }

            // ---- 中央机头指针（固定小三角，指向当前刻度）----
            ctx.fillStyle = Theme.accent.toString()
            ctx.beginPath()
            ctx.moveTo(w / 2 - 5, 0)
            ctx.lineTo(w / 2 + 5, 0)
            ctx.lineTo(w / 2, 7)
            ctx.closePath()
            ctx.fill()
        }
    }

    // ---- 中央读数窗（盖住中段刻度，固定数字 + 流动刻度）----
    // hudPanel 暗底 + hudPrimary 白字（与竖条读数窗同语言）；描边随 valid：
    // 有效 accent（"当前值在此"的视线锚点）/ 无效 hudBezel。
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        width: 56; height: 22
        radius: 4
        color: Theme.hudPanel
        border.width: 1
        border.color: root.valid ? Theme.accent : Theme.hudBezel

        Text {
            anchors.centerIn: parent
            text: root.valid
                  ? Math.round(((root.heading % 360) + 360) % 360)
                    .toString().padStart(3, "0") + "\u00B0"
                  : "--"
            font.pixelSize: 12; font.bold: true
            font.family: Theme.fontFamilyMono
            color: root.valid ? Theme.hudPrimary : Theme.hudMinor
        }
    }
}
