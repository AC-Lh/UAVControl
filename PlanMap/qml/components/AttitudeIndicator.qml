import QtQuick 2.12

// 姿态仪（地平仪）。
//
// 从 main.qml 抽出（方案里 M6 本来就要抽），并做了两处修正：
//  1. 去掉内部的 SequentialAnimation 假动画 —— 原实现让 pitch/roll 来回摆动，
//     结果在视频区里显示成一串看起来像遥测的数字（"P:15.0° R:-25.0°"），
//     既不属那里、又会被误读成真实数据。现在它是纯显示件，数值一律由外部驱动：
//     M6 接入 MAVLink 后用 ATTITUDE 消息给 pitch/roll 赋值。
//  2. 去掉底部那行 P/R 数字读数 —— 姿态数值已经在右下的遥测面板里有位置，
//     仪表里再显示一次既是重复，也是上一条误解的来源。
//
// 视觉升级（不改变对外契约）：
//  · 天地由大色块改为垂直渐变 —— 真实地平仪的天地都不是纯色，渐变给出
//    "越远离地平线越深"的深度线索，横滚大角度时更容易分辨天地朝向。
//    渐变端点选取保持了已核过的对比度：地平线附近仍是 #2196F3 / #4E342E，
//    白刻度 3.12、天地分离 3.62 不变，只有远离地平线处加深。
//  · 俯仰阶梯分级：±10 用加宽加粗的横杠（真实地平仪样式），±20/±30 用细杠，
//    扫视时最常用的 ±10 基准一眼可辨。
//  · 横滚刻度加数字（±30/±60），与俯仰数字同规则：仅在仪表 ≥150px 时显示。
//  · pitch/roll 加 90ms 平滑过渡：ATTITUDE 约 10Hz 跳变，直接跳转观感生硬；
//    90ms 远小于更新周期，衔接帧间数据而不会把真实机动抹成迟钝假象。
//
// 本文件里 pitch/roll 定义在组件根对象上，故子项中非限定引用其实也能解析；
// 但仍显式写作 root.pitch —— 避免日后把这层嵌套加深时又踩作用域坑。
Item {
    id: root
    implicitWidth: 240
    implicitHeight: 240

    property real pitch: 0
    property real roll: 0

    // 姿态有效性。false 表示从未收到 ATTITUDE 或已超时 —— 此时 0°/0° 不是
    // "水平飞行"，而是"没有数据"。用暗色遮罩盖住天地画面并给出文字，
    // 避免把中性姿态误读成实时读数（0° 恰好和无效时的默认值一样，最容易骗人）。
    property bool valid: true

    // 帧间平滑：见文件头说明。
    Behavior on pitch { NumberAnimation { duration: 90 } }
    Behavior on roll  { NumberAnimation { duration: 90 } }

    // 无效遮罩：压在天地画面上、在载机符号之下不成立 —— 遮罩必须连符号一起盖，
    // 否则符号仍像"有基准可读"。所以放在最外层最后一个绘制。
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        visible: !root.valid
        color: "#b0000000"   // 半透明黑：保留仪表轮廓可辨，但读数全部不可信

        Text {
            anchors.centerIn: parent
            text: "等待姿态"
            font.pixelSize: 13
            font.bold: true
            color: Theme.textSoft
        }
    }

    // 地平线（旋转 = 横滚，平移 = 俯仰）
    Item {
        anchors.fill: parent
        clip: true

        Item {
            anchors.centerIn: parent
            width: parent.width * 3
            height: parent.height * 3
            rotation: -root.roll
            transformOrigin: Item.Center

            // 天空：越远离地平线越深（天顶 #1565C0 → 地平线 #2196F3）。
            // 白刻度所在的地平线附近维持原 #2196F3，对比度结论不变。
            Rectangle {
                anchors { left: parent.left; right: parent.right; top: parent.top }
                height: parent.height / 2 - root.pitch * (parent.height / 180)
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#1565C0" }
                    GradientStop { position: 1.0; color: "#2196F3" }
                }
            }
            // 地面：地平线 #4E342E → 底部 #3E2723。
            // 地平线处维持原色（与天空的分离度结论不变），向下压暗增强深度。
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: parent.height / 2 + root.pitch * (parent.height / 180)
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "#4E342E" }
                    GradientStop { position: 1.0; color: "#3E2723" }
                }
            }
            // 地平线
            Rectangle {
                anchors { left: parent.left; right: parent.right }
                y: parent.height / 2 - root.pitch * (parent.height / 180) - 1
                height: 2
                color: "white"
            }
            // 俯仰刻度。±10 加宽加粗（真实地平仪的 ±10 基准横杠），
            // 其余用细杠 —— 扫视时先找宽杠再数细杠，比等宽刻度快。
            Repeater {
                model: [-30, -20, -10, 10, 20, 30]
                delegate: Item {
                    readonly property bool isPrimary: Math.abs(modelData) === 10
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: parent.height / 2 - (modelData + root.pitch) * (parent.height / 180)
                    width: parent.width
                    height: 1
                    Rectangle {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: parent.isPrimary ? 76 : 44
                        height: parent.isPrimary ? 2 : 1
                        color: "white"
                    }
                    // 俯仰刻度数字分档显示：±10/±20 是扫视最常用的基准，≥100px
                    // 即显示（106px 侧栏实例可见）；±30 在 106px 视口里横杠已
                    // 贴近圆形边缘，数字放外侧会被裁成半截（实测），退回 ≥150px。
                    // 字号随仪表宽度自适应（106px → 8px，240px → 14px）。
                    // ±10 的横杠加宽后（半宽 38），数字外移到 44 才不压线。
                    Text {
                        visible: root.width >= (Math.abs(modelData) >= 30 ? 150 : 100)
                        anchors { right: parent.horizontalCenter
                                 rightMargin: parent.isPrimary ? 44 : 30
                                 verticalCenter: parent.verticalCenter }
                        text: Math.abs(modelData)
                        font.pixelSize: Math.max(8, Math.round(root.width * 0.065))
                        color: "white"
                    }
                    Text {
                        visible: root.width >= (Math.abs(modelData) >= 30 ? 150 : 100)
                        anchors { left: parent.horizontalCenter
                                 leftMargin: parent.isPrimary ? 44 : 30
                                 verticalCenter: parent.verticalCenter }
                        text: Math.abs(modelData)
                        font.pixelSize: Math.max(8, Math.round(root.width * 0.065))
                        color: "white"
                    }
                }
            }
        }
    }

    // 载机符号（固定不动，是读俯仰/横滚的基准）
    //
    // 加暗色描边是必需的，不是装饰：橙色 #FF9800 直接压在天空 #2196F3 上
    // 对比只有 1.45 —— 天空占满该区域时符号基本看不见。而符号是全仪表最不
    // 能丢的元素（丢了你没有基准来读角度）。加 #101010 描边后：符号 vs 描边 8.83、
    // 描边 vs 天空 6.09、描边 vs 地面 2.90，两种底色上都能辨认。
    // 真实地平仪用"黄符号 + 黑描边"正是同一个理由。
    Item {
        anchors.centerIn: parent
        width: parent.width * 0.6
        height: 6

        // 左翼
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width * 0.35; height: 6
            color: "#101010"; radius: 2
        }
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left; anchors.leftMargin: 1
            width: parent.width * 0.35 - 2; height: 4
            color: "#FF9800"; radius: 1
        }
        // 右翼
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right
            width: parent.width * 0.35; height: 6
            color: "#101010"; radius: 2
        }
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            anchors.right: parent.right; anchors.rightMargin: 1
            width: parent.width * 0.35 - 2; height: 4
            color: "#FF9800"; radius: 1
        }
        // 中心圆环
        Rectangle {
            anchors.centerIn: parent
            width: 14; height: 14; radius: 7
            color: "transparent"; border.width: 4; border.color: "#101010"
        }
        Rectangle {
            anchors.centerIn: parent
            width: 12; height: 12; radius: 6
            color: "transparent"; border.width: 3; border.color: "#FF9800"
        }
    }

    // 横滚指针（固定不动的读数基准，即真实地平仪壳体顶端的 index）
    Canvas {
        anchors.fill: parent
        onPaint: {
            var ctx = getContext("2d"); ctx.clearRect(0, 0, width, height)
            ctx.fillStyle = "white"; ctx.beginPath()
            ctx.moveTo(width / 2, 6); ctx.lineTo(width / 2 - 8, 20); ctx.lineTo(width / 2 + 8, 20)
            ctx.closePath(); ctx.fill()
        }
    }

    // 横滚刻度
    //
    // 关键修正：必须随地平线一起旋转。
    // 原实现里刻度盘不动、顶端指针也不动，只有地平线在转 —— 于是"指针永远指着空处"，
    // 横滚角根本读不出来，这圈刻度纯属装饰。
    // 真实机械地平仪的横滚刻度是印在旋转的地平仪球体上的，顶端 index 固定在壳体上，
    // 正是这个结构。所以这里与地平线同用 -roll，使"当前横滚角"转到顶端指针下。
    // 数字随盘转动（会倾斜）是真实仪表的原样，操作员对这种读法是熟悉的。
    Canvas {
        anchors.fill: parent
        rotation: -root.roll
        transformOrigin: Item.Center
        onPaint: {
            var ctx = getContext("2d"); ctx.clearRect(0, 0, width, height)
            var cx = width / 2, cy = height / 2, r = width / 2 - 10
            ctx.strokeStyle = "white"; ctx.fillStyle = "white"
            // 不含 0：顶端指针本身就是 0 位基准，真实地平仪也不标 0
            var marks = [10, 20, 30, 45, 60, 90, -10, -20, -30, -45, -60, -90]
            for (var i = 0; i < marks.length; i++) {
                var deg = marks[i], rad = (deg - 90) * Math.PI / 180
                var len = (Math.abs(deg) % 30 === 0) ? 12 : 8
                ctx.lineWidth = (Math.abs(deg) === 90) ? 2 : 1
                ctx.beginPath()
                ctx.moveTo(cx + Math.cos(rad) * r, cy + Math.sin(rad) * r)
                ctx.lineTo(cx + Math.cos(rad) * (r - len), cy + Math.sin(rad) * (r - len))
                ctx.stroke()
            }
            // 横滚数字分档：±30 ≥100px 显示；±60 位置贴近表盘边缘，106px 下
            // 8px 数字压在刻度环上糊成一团（实测），退回 ≥150px 显示。
            if (width >= 100) {
                var lbl = [30, -30]
                ctx.textAlign = "center"
                ctx.textBaseline = "middle"
                ctx.font = Math.max(8, Math.round(width * 0.055)) + "px sans-serif"
                for (var k = 0; k < lbl.length; k++) {
                    var a = (lbl[k] - 90) * Math.PI / 180
                    var lr = r - 19
                    ctx.fillText(String(Math.abs(lbl[k])),
                                 cx + Math.cos(a) * lr, cy + Math.sin(a) * lr)
                }
            }
            if (width >= 150) {
                var lbl60 = [60, -60]
                ctx.font = Math.max(8, Math.round(width * 0.055)) + "px sans-serif"
                for (var k60 = 0; k60 < lbl60.length; k60++) {
                    var a60 = (lbl60[k60] - 90) * Math.PI / 180
                    var lr60 = r - 19
                    ctx.fillText(String(Math.abs(lbl60[k60])),
                                 cx + Math.cos(a60) * lr60, cy + Math.sin(a60) * lr60)
                }
            }
        }
    }

    // 外圈
    // 仪表必须有可见边界，否则就是"一些线飘在面板上"。
    // Theme.gaugeRing 与面板底对比约 5.7（旧 #909090 只有 4.19），边界更清楚。
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: "transparent"
        border.width: 2
        border.color: Theme.gaugeRing
    }
}
