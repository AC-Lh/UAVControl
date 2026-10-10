import QtQuick 2.12

// 航向罗盘（飞扬青云 qcomgauge 设计规格的 QML 版）。
//
// 2026-10 重构：原"卡盘式"（刻度盘随航向反向旋转 + 顶部固定小三角）被用户
// 反馈为"罗盘在转、中间没箭头"——那是航空仪表的读法，但对不熟悉航空惯例的
// 操作员反直觉。本版按传统罗盘形态重做：
//   · 表盘固定：N 恒指正上，绝对方位一目了然；
//   · 中心双指针随航向旋转：白色长针指北 = 机头朝向，红色短针指南 ——
//     与飞扬青云 qcomgauge 的"指北白 / 指南红"配色一致；
//   · 密刻度：主刻度 30° 一格（N/E/S/W + 度数数字），次刻度 10° 一格；
//   · 方位标记（返航/航点）直接画在绝对方位角上（表盘固定后不再需要
//     "绝对方位 - 当前航向"的相对换算）；
//   · 航向数字居中于半透明轴帽，压在指针交点上方，始终可读。
//
// valid 门禁语义不变：false 时指针与数字隐藏（0° 是"正北"不是"没数据"），
// 显示"无航向数据"。
Item {
    id: root
    implicitWidth: 106
    implicitHeight: 106

    property real heading: 0          // 当前航向，度，0=正北
    // 方位用 -1 表示"无数据"，不用 NaN —— real 属性对 NaN 的赋值行为
    // 在各版本间不完全一致，用哨兵值更稳。
    property real homeBearing: -1
    property real waypointBearing: -1

    // 航向有效性。false 时指针与数字必须隐藏 —— 0° 是"正北"，不是"没有数据"。
    property bool valid: true

    // ---- 刻度盘：固定不动，N 恒指正上 ----
    Canvas {
        id: rose
        anchors.fill: parent

        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)
            var cx = width / 2, cy = height / 2
            var rOuter = width / 2 - 4

            // 主刻度 30° 一格：长线 + 字母/度数；次刻度 10° 一格：短线。
            // 106px 下 10° 密度（36 条）仍可辨，6°（60 条）会糊成毛边。
            for (var deg = 0; deg < 360; deg += 10) {
                var rad = (deg - 90) * Math.PI / 180
                var isMajor = (deg % 30 === 0)
                var isCard = (deg % 90 === 0)
                var len = isCard ? 9 : (isMajor ? 7 : 4)
                ctx.strokeStyle = isCard ? Theme.textPrimary
                                         : (isMajor ? Theme.textSoft
                                                    : Theme.textSecondary)
                ctx.lineWidth = isCard ? 2 : 1
                ctx.beginPath()
                ctx.moveTo(cx + Math.cos(rad) * rOuter,
                           cy + Math.sin(rad) * rOuter)
                ctx.lineTo(cx + Math.cos(rad) * (rOuter - len),
                           cy + Math.sin(rad) * (rOuter - len))
                ctx.stroke()
            }

            // 方位字母 + 非正交主刻度的度数数字。
            // 红色只留给南针（见下），刻度一律中性色，不与告警色混淆。
            ctx.textAlign = "center"
            ctx.textBaseline = "middle"
            var labels = { "0": "N", "90": "E", "180": "S", "270": "W" }
            for (var key in labels) {
                var a = (Number(key) - 90) * Math.PI / 180
                var lr = rOuter - 19
                ctx.fillStyle = Theme.textPrimary
                ctx.font = (key === "0") ? "bold 12px sans-serif"
                                         : "11px sans-serif"
                ctx.fillText(labels[key],
                             cx + Math.cos(a) * lr, cy + Math.sin(a) * lr)
            }
            var nums = [30, 60, 120, 150, 210, 240, 300, 330]
            ctx.font = "8px sans-serif"
            ctx.fillStyle = Theme.textSecondary
            for (var n = 0; n < nums.length; n++) {
                var an = (nums[n] - 90) * Math.PI / 180
                var nr = rOuter - 12
                ctx.fillText(String(nums[n]),
                             cx + Math.cos(an) * nr, cy + Math.sin(an) * nr)
            }
        }
    }

    // ---- 返航方位标记：空心圆环（绝对方位角，表盘固定无需相对换算）----
    Item {
        anchors.fill: parent
        visible: root.homeBearing >= 0
        rotation: root.homeBearing >= 0 ? root.homeBearing : 0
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
        rotation: root.waypointBearing >= 0 ? root.waypointBearing : 0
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

    // ---- 中心双指针：随航向旋转（表盘的"针"，即机头朝向本身）----
    // 白长针指北 = 机头方向；红短针指南（对称配重，真实罗盘的物理形态）。
    // 每针带 #101010 描边：指针要压过刻度与字母，无描边会被背景吃掉。
    Canvas {
        anchors.fill: parent
        visible: root.valid
        rotation: root.heading
        transformOrigin: Item.Center

        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)
            var cx = width / 2, cy = height / 2
            // 南针比北针短一截但保持可见长度：轴帽 15px 半径会盖住根部，
            // 太短只剩一个红点看不出"针"的形态（106px 实测教训）。
            var rNorth = width / 2 - 16
            var rSouth = width / 2 - 22

            // 北针（白）：机头方向
            ctx.beginPath()
            ctx.moveTo(cx, cy - rNorth)
            ctx.lineTo(cx - 4, cy + 4)
            ctx.lineTo(cx + 4, cy + 4)
            ctx.closePath()
            ctx.fillStyle = "#F1F5F9"
            ctx.strokeStyle = "#101010"
            ctx.lineWidth = 1.5
            ctx.fill(); ctx.stroke()

            // 南针（红）：配重方向
            ctx.beginPath()
            ctx.moveTo(cx, cy + rSouth)
            ctx.lineTo(cx - 3, cy - 4)
            ctx.lineTo(cx + 3, cy - 4)
            ctx.closePath()
            ctx.fillStyle = "#E53935"
            ctx.strokeStyle = "#101010"
            ctx.lineWidth = 1.5
            ctx.fill(); ctx.stroke()
        }
    }

    // ---- 轴帽 + 航向数字 ----
    // 半透明暗底圆帽压住指针交点，数字浮在其上：指针穿过中心也不影响读数。
    Rectangle {
        anchors.centerIn: parent
        visible: root.valid
        width: 30; height: 30; radius: 15
        color: "#CC101010"
        border.width: 1; border.color: Theme.gaugeRing

        Text {
            anchors.centerIn: parent
            text: Math.round(root.heading) + "°"
            font.pixelSize: 11
            font.bold: true
            font.family: "Consolas"
            color: Theme.textPrimary
        }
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
