import QtQuick 2.12

// 垂直高度带（M1）：右栏仪表簇滑尺（2026-10-16 自视频 HUD 迁入常驻化）。
// 为什么值得做：高度是飞行监控五要素之一，原先藏在曲线页/详情页要切页签；
// HUD 角标只有瞬时数值、没有趋势感。滑尺把"当前高度 + 升降方向"变成
// 余光可读的图形——刻度流动，一眼看出正在接近/远离哪个高度档。
// 绘制与 PFD 暗盘族同语言（2026-10-16 样式统一）：hudPanel 盘面 +
// hudBezel 描边 + hudPrimary 白刻度 + hudMinor 次级 + 中央读数窗，
// 与竖条仪表/航向带同一固定色系（不随 UI 主题——同一行仪表混两种
// 色族会在浅色主题下割裂）。
//
// 数据契约：valid=false 时显示 "ALT --" 遮罩，不拿 0m 伪装成在地面
// （全 UI 铁律：缺失值禁止伪装成 0）。climbRate 仅用于方向箭头。
Item {
    id: root
    implicitWidth: 54
    implicitHeight: 220

    property real altitude: 0           // m（相对高度）
    property bool valid: false
    property real climbRate: 0          // m/s，navigationValid 门控下传入
    property real windowM: 25           // 可视窗 ±25m
    readonly property int majorStep: 5  // 主刻度 5m（±25m 窗内 11 条）

    onAltitudeChanged: tape.requestPaint()
    onValidChanged: tape.requestPaint()
    onClimbRateChanged: tape.requestPaint()
    onWindowMChanged: tape.requestPaint()

    Canvas {
        id: tape
        anchors.fill: parent
        antialiasing: true

        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)

            // 盘面（hudPanel 暗盘 + hudBezel 描边，与竖条仪表同语言）
            ctx.fillStyle = Theme.hudPanel
            ctx.beginPath()
            ctx.roundedRect(0.5, 0.5, width - 1, height - 1, 6, 6)
            ctx.fill()
            ctx.strokeStyle = Theme.hudBezel
            ctx.lineWidth = 1
            ctx.stroke()

            // 顶部标签（2026-10-20 设计图 "ALT(MSL)"）：盘面色盖住顶端
            // 流入的刻度，标签恒可辨（与竖条仪表顶部标签区同语言）
            ctx.fillStyle = Theme.hudPanel
            ctx.fillRect(1, 1, width - 2, 13)
            ctx.fillStyle = Theme.hudMinor
            ctx.font = "bold 9px " + Theme.fontFamilyMono
            ctx.textAlign = "center"
            ctx.textBaseline = "middle"
            ctx.fillText("ALT(MSL)", width / 2, 8)
            ctx.textBaseline = "alphabetic"

            if (!root.valid) {
                ctx.fillStyle = Theme.hudMinor
                ctx.font = "10px " + Theme.fontFamilyMono
                ctx.textAlign = "center"
                ctx.fillText("ALT", width / 2, height / 2 - 7)
                ctx.fillText("--", width / 2, height / 2 + 8)
                return
            }

            // 刻度：1m 一格（右缘短线），majorStep 主刻度带数字。
            // m 循环从下往上：ceil(bot)..floor(top)，窗内约 51 条短线。
            var pxPerM = height / (2 * root.windowM)
            var bot = root.altitude - root.windowM
            var top = root.altitude + root.windowM
            ctx.textAlign = "left"
            ctx.font = "10px " + Theme.fontFamilyMono
            for (var m = Math.ceil(bot); m <= Math.floor(top); ++m) {
                var y = height / 2 - (m - root.altitude) * pxPerM
                var major = (m % root.majorStep === 0)
                ctx.strokeStyle = major ? Theme.hudPrimary : Theme.hudMinor
                ctx.beginPath()
                ctx.moveTo(width, y)
                ctx.lineTo(width - (major ? 14 : 7), y)
                ctx.stroke()
                if (major) {
                    ctx.fillStyle = Theme.hudMinor
                    ctx.fillText(String(m), 4, y + 3)
                }
            }

            // 中央指针：accent 横条 + 左缘三角（当前高度位置）
            var cy = height / 2
            ctx.fillStyle = Theme.accent
            ctx.fillRect(0, cy - 1, width, 2)
            ctx.beginPath()
            ctx.moveTo(0, cy - 5)
            ctx.lineTo(7, cy)
            ctx.lineTo(0, cy + 5)
            ctx.closePath()
            ctx.fill()
        }
    }

    // 中央读数框：盖住中段刻度（主流高度带做法——读数固定、刻度流动）。
    // hudPanel 暗底 + hudPrimary 白字（与竖条/航向带读数窗同语言）；
    // 升降箭头只在 navigationValid 的 climbRate 显著非零时出现。
    Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        anchors.horizontalCenter: parent.horizontalCenter
        width: 46; height: 20
        radius: 4
        // 注意：QML color 字面量不支持 rgba() 函数语法（编译期 fatal，
        // "Invalid property assignment"），半透明一律用 Theme 令牌或 #AARRGGBB
        color: Theme.hudPanel
        border.width: 1
        border.color: root.valid ? Theme.accent : Theme.hudBezel

        Row {
            anchors.centerIn: parent
            spacing: Theme.spaceTight
            Text {
                text: root.valid ? root.altitude.toFixed(1) : "--"
                font.pixelSize: 12; font.bold: true; font.family: Theme.fontFamilyMono
                color: root.valid ? Theme.hudPrimary : Theme.hudMinor
            }
            Text {
                visible: root.valid && Math.abs(root.climbRate) > 0.3
                text: root.climbRate > 0 ? "▲" : "▼"
                font.pixelSize: 9
                color: root.climbRate > 0 ? Theme.success : Theme.info
            }
        }
    }
}
