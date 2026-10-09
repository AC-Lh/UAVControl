import QtQuick 2.12

// 航向罗盘。
//
// 为什么值得加：航向原先只有一个数值 + HUD 小字。罗盘能额外承载两个方位标记，
// 而这两个信息是纯数字面板给不了的、也是操作员真正想要的：
//   · 返航方位 —— Home 在哪个方向（丢链路/失控时第一个要看的信息）
//   · 下一航点方位 —— 该往哪转
// 操作员关心的是"我该转向多少度"，而不是"我当前朝多少度"。
//
// 结构沿用真实罗盘：刻度盘随航向反向旋转（N 始终指向真北），
// 顶部固定指针即当前航向的读数基准，方位角数字居中显示。
//
// 方位标记用"绝对方位角"（0=正北），不是相对机头 —— 与 MAVLink 的
// 方位语义一致，也方便直接由坐标计算得到。
Item {
    id: root
    implicitWidth: 106
    implicitHeight: 106

    property real heading: 0          // 当前航向，度，0=正北
    // 方位用 -1 表示"无数据"，不用 NaN —— real 属性对 NaN 的赋值行为
    // 在各版本间不完全一致，用哨兵值更稳。
    property real homeBearing: -1
    property real waypointBearing: -1

    // 航向有效性。false 时指针与度数必须隐藏 —— 0° 是"正北"，不是"没有数据"，
    // 把无效航向画成 0° 会把机头指向骗成朝北。刻度盘归零并显示文字说明。
    // （无数据文字的 Text 在文件末尾声明，保证叠在最上层。）
    property bool valid: true

    // ---- 刻度盘：随航向反向旋转，使 N 恒指向真北 ----
    Canvas {
        id: rose
        anchors.fill: parent
        rotation: root.valid ? -root.heading : 0
        transformOrigin: Item.Center

        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)
            var cx = width / 2, cy = height / 2
            var rOuter = width / 2 - 3

            // 每 30° 一格：106px 下每 10° 一格会密到糊成一片，30° 才是这个尺寸的可读密度
            var marks = [0, 30, 60, 90, 120, 150, 180, 210, 240, 270, 300, 330]
            for (var i = 0; i < marks.length; i++) {
                var deg = marks[i]
                var rad = (deg - 90) * Math.PI / 180     // 0° 指向正上方
                var isCard = (deg % 90 === 0)
                var len = isCard ? 10 : 6
                ctx.strokeStyle = isCard ? Theme.textPrimary : Theme.textSecondary
                ctx.lineWidth = isCard ? 2 : 1
                ctx.beginPath()
                ctx.moveTo(cx + Math.cos(rad) * rOuter, cy + Math.sin(rad) * rOuter)
                ctx.lineTo(cx + Math.cos(rad) * (rOuter - len), cy + Math.sin(rad) * (rOuter - len))
                ctx.stroke()
            }

            // 方位字母。真实罗盘的字母印在旋转的卡盘上，所以这里随刻度一起转。
            // 颜色不用传统罗盘的"北为红"—— 红色在本项目里是保留的告警色，
            // 复用会让操作员在余光里误判。改用加粗加亮来突出北。
            var lbl = { "0": "N", "90": "E", "180": "S", "270": "W" }
            ctx.textAlign = "center"
            ctx.textBaseline = "middle"
            for (var k in lbl) {
                var a = (Number(k) - 90) * Math.PI / 180
                var lr = rOuter - 19
                ctx.fillStyle = Theme.textPrimary
                ctx.font = (k === "0") ? "bold 12px sans-serif" : "11px sans-serif"
                ctx.fillText(lbl[k], cx + Math.cos(a) * lr, cy + Math.sin(a) * lr)
            }
        }
    }

    // ---- 返航方位标记：空心圆环（形状与航点标记区分，不单靠颜色）----
    Item {
        anchors.fill: parent
        visible: root.homeBearing >= 0
        rotation: root.homeBearing >= 0 ? (root.homeBearing - root.heading) : 0
        transformOrigin: Item.Center

        Rectangle {   // 暗色底衬：标记要压在刻度线上，没有它会被线条切碎
            anchors.horizontalCenter: parent.horizontalCenter
            y: 8
            width: 11; height: 11; radius: 5.5
            color: "#101010"
        }
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            y: 9
            width: 9; height: 9; radius: 4.5
            color: "transparent"
            border.width: 2; border.color: "#e8eef4"
        }
    }

    // ---- 下一航点方位标记：实心三角 ----
    Item {
        anchors.fill: parent
        visible: root.waypointBearing >= 0
        rotation: root.waypointBearing >= 0 ? (root.waypointBearing - root.heading) : 0
        transformOrigin: Item.Center

        Canvas {
            anchors.fill: parent
            onPaint: {
                var ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                var cx = width / 2
                ctx.beginPath()
                ctx.moveTo(cx, 9); ctx.lineTo(cx - 6, 19); ctx.lineTo(cx + 6, 19)
                ctx.closePath()
                ctx.fillStyle = "#4FC3F7"
                ctx.strokeStyle = "#101010"
                ctx.lineWidth = 1.5
                ctx.fill(); ctx.stroke()
            }
        }
    }

    // ---- 顶部固定指针（当前航向的读数基准）----
    // 无效时随度数一起隐藏：指针指向的方向会被当成"机头朝向"
    Canvas {
        anchors.fill: parent
        visible: root.valid
        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)
            var cx = width / 2
            ctx.beginPath()
            ctx.moveTo(cx, 26); ctx.lineTo(cx - 5, 15); ctx.lineTo(cx + 5, 15)
            ctx.closePath()
            ctx.fillStyle = Theme.textPrimary
            ctx.strokeStyle = "#101010"
            ctx.lineWidth = 1.5
            ctx.fill(); ctx.stroke()
        }
    }

    // ---- 居中方位角数字 ----
    // 放中心而不是顶部：刻度只在边缘，中心是空的，数字放这里与刻度互不干扰
    Text {
        anchors.centerIn: parent
        visible: root.valid
        text: Math.round(root.heading) + "°"
        font.pixelSize: 17
        font.bold: true
        font.family: "Consolas"
        color: Theme.textPrimary
    }

    // ---- 外圈：与姿态仪一致，用 Theme.gaugeRing 建立可见边界 ----
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: "transparent"
        border.width: 2
        border.color: Theme.gaugeRing
    }

    // ---- 无数据提示 ----
    // 声明在最后：压在刻度盘/指针/度数之上，无效时完全替代读数。
    Text {
        anchors.centerIn: parent
        visible: !root.valid
        text: "无航向数据"
        font.pixelSize: 11
        color: Theme.textSecondary
    }
}
