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
// 本文件里 pitch/roll 定义在组件根对象上，故子项中非限定引用其实也能解析；
// 但仍显式写作 root.pitch —— 避免日后把这层嵌套加深时又踩作用域坑。
Item {
    id: root
    implicitWidth: 240
    implicitHeight: 240

    property real pitch: 0
    property real roll: 0

    // ---- 临时：无遥测期间的演示驱动（默认关闭）----
    // 把 demoDrive 改成 true，仪表会缓慢摆动，用于在没有 MAVLink 数据时
    // 目视核对仪表本身是否正常 —— 尤其是横滚刻度盘是否真的随姿态旋转
    // （那个修正的数值恒为 0 时完全看不出来）。
    //
    // 默认 false：不做任何假数据驱动，仪表静止在 0/0，保持诚实。
    // M6 接入真实 ATTITUDE 消息后，本段连同 demoDrive 一起删除。
    property bool demoDrive: false

    SequentialAnimation {
        running: root.demoDrive
        loops: Animation.Infinite
        NumberAnimation { target: root; property: "pitch"; to: 12;  duration: 2000; easing.type: Easing.InOutSine }
        NumberAnimation { target: root; property: "pitch"; to: -12; duration: 2000; easing.type: Easing.InOutSine }
        NumberAnimation { target: root; property: "pitch"; to: 0;   duration: 1500; easing.type: Easing.InOutSine }
    }
    SequentialAnimation {
        running: root.demoDrive
        loops: Animation.Infinite
        NumberAnimation { target: root; property: "roll"; to: 20;  duration: 2500; easing.type: Easing.InOutSine }
        NumberAnimation { target: root; property: "roll"; to: -20; duration: 2500; easing.type: Easing.InOutSine }
        NumberAnimation { target: root; property: "roll"; to: 0;   duration: 2000; easing.type: Easing.InOutSine }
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

            // 天空
            Rectangle {
                anchors { left: parent.left; right: parent.right; top: parent.top }
                height: parent.height / 2 - root.pitch * (parent.height / 180)
                color: "#2196F3"
            }
            // 地面
            // 由 #795548 压暗到 #4E342E：原天地对比只有 2.10，两个大色块区分度不足。
            // 注意不能靠"把天空调亮"来解决 —— 那样白色刻度在天空上的对比会从
            // 3.12 掉到 2.00~2.30，反而牺牲刻度可读性。压暗地面是两全的选择：
            // 天地分离 2.10 → 3.62，白刻度维持 3.12。
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: parent.height / 2 + root.pitch * (parent.height / 180)
                color: "#4E342E"
            }
            // 地平线
            Rectangle {
                anchors { left: parent.left; right: parent.right }
                y: parent.height / 2 - root.pitch * (parent.height / 180) - 1
                height: 2
                color: "white"
            }
            // 俯仰刻度
            Repeater {
                model: [-30, -20, -10, 10, 20, 30]
                delegate: Item {
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: parent.height / 2 - (modelData + root.pitch) * (parent.height / 180)
                    width: parent.width
                    height: 1
                    Rectangle {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: 50; height: 1; color: "white"
                    }
                    // 俯仰刻度数字只在仪表够大时显示。
                    // 两个原因：① 白字在天空上对比只有 3.12，低于正文所需的 4.5；
                    //          ② 仪表只有 108px 时，这些 10px 数字挤在边缘本就难以辨认。
                    // 刻度线本身是图形元素（3:1 标准），3.12 是够的，所以只隐藏数字。
                    // 仪表放大到 150px 以上时数字自动出现，无需改代码。
                    Text {
                        visible: root.width >= 150
                        anchors { right: parent.horizontalCenter; rightMargin: 30; verticalCenter: parent.verticalCenter }
                        text: Math.abs(modelData); font.pixelSize: 10; color: "white"
                    }
                    Text {
                        visible: root.width >= 150
                        anchors { left: parent.horizontalCenter; leftMargin: 30; verticalCenter: parent.verticalCenter }
                        text: Math.abs(modelData); font.pixelSize: 10; color: "white"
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
        }
    }

    // 外圈
    // #555555 与面板底 #2d2d44 对比只有 1.79 —— 仪表没有可见边界，
    // 看起来就是"一些线飘在面板上"。#909090 是 4.19，边界清楚。
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: "transparent"
        border.width: 2
        border.color: "#909090"
    }
}
