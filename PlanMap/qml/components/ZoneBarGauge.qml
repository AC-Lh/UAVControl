import QtQuick 2.12

// 竖状分区条仪表（2026-10-21 现代仪表行新增，电池/链路用）。
//
// 形态（用户视觉基准定稿）：竖条 = 线性量的正确形态（油量表语义），
// 底部分区带（红/黄背景档）+ 白色填充 + 琥珀游标 + 顶部读数 + 底部标签。
// 全 Rectangle/Text 声明式，零 Canvas——填充高度 120ms 平滑（与竖条仪表
// 同一惯例），分区带是静态 Rectangle。
//
// 配色随 UI 主题（UI 信息层，区别于仪表球固定组）。
//
// 契约：valid=false 读数"—"+标签保留（不伪装），Accessible 同源报告。
Item {
    id: root

    property real percent: 0            // 0..1 自底填充
    property bool valid: true
    property string readout: "—"        // 顶部读数（含单位，如 "78%"）
    property string label: ""           // 底部标签（电池/链路）
    property string semanticName: ""    // 读屏语义名
    property real warnBelow: 0.5        // 低于此进黄档
    property real dangerBelow: 0.25     // 低于此进红档

    implicitWidth: 44
    implicitHeight: 110

    readonly property real _clamped: Math.max(0, Math.min(1, percent))
    // 填充恒白（与 VerticalBarGauge 同族），判读语义由分区带 + 游标位置
    // 承载（2026-10-21 统一胶囊暗玻璃族；档位色见 Theme hudLevel* 令牌）

    Accessible.role: Accessible.Graphic
    Accessible.name: semanticName !== ""
        ? (valid ? semanticName + "：" + readout : semanticName + "：无数据")
        : ""

    // 顶部读数
    Text {
        id: readoutText
        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
        text: root.valid ? root.readout : "—"
        font.pixelSize: Theme.fontGaugeReadout
        font.bold: true
        font.family: Theme.fontFamilyMono
        color: root.valid ? Theme.hudPrimary : Theme.hudMaskText
    }

    // 轨道（胶囊）
    Rectangle {
        id: track
        anchors { bottom: labelText.top; bottomMargin: Theme.spaceXS; horizontalCenter: parent.horizontalCenter }
        width: 28
        height: Math.max(0, parent.height - readoutText.height - labelText.height - Theme.spaceSM * 2 - 4)
        radius: 4
        color: Theme.hudPanel
        border.width: 1
        border.color: Theme.hudBezel

        // 分区带：红（底 dangerBelow）/ 黄（dangerBelow..warnBelow）——
        // 档位色即判读色，固定 HUD 档（电平三色）
        Rectangle {
            anchors { bottom: parent.bottom; left: parent.left; right: parent.right; leftMargin: 1; rightMargin: 1 }
            height: parent.height * root.dangerBelow
            color: Theme.hudLevelLow
            opacity: 0.16
        }
        Rectangle {
            anchors { bottom: parent.bottom; bottomMargin: parent.height * root.dangerBelow
                      left: parent.left; right: parent.right; leftMargin: 1; rightMargin: 1 }
            height: parent.height * (root.warnBelow - root.dangerBelow)
            color: Theme.hudLevelWarn
            opacity: 0.14
        }

        // 填充（自底，120ms 平滑）
        Rectangle {
            anchors { bottom: parent.bottom; bottomMargin: 2; horizontalCenter: parent.horizontalCenter }
            width: parent.width - 6
            height: Math.max(0, (parent.height - 4) * (root.valid ? root._clamped : 0))
            radius: width / 2
            color: Theme.hudPrimary
            Behavior on height { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }
        }

        // 游标（填充顶端琥珀细线）
        Rectangle {
            anchors {
                left: parent.left; leftMargin: -5
                right: parent.right; rightMargin: -5
                bottom: parent.bottom
                bottomMargin: Math.max(0, (parent.height - 4) * (root.valid ? root._clamped : 0)) + 1
            }
            height: 1.5
            radius: 1
            color: Theme.hudGold
            visible: root.valid
        }
    }

    // 底部标签
    Text {
        id: labelText
        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
        text: root.label
        font.pixelSize: Theme.fontGaugeTick
        color: Theme.hudMinor
    }
}
