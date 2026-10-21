import QtQuick 2.12
import QtQuick.Layouts 1.12

// 顶部遥测大数值卡（2026-10-20 设计图定稿：状态表达由左竖条改标题行右端圆点）：
//   [标题行] 中文名 + 英文缩写 + 状态圆点（无效灰 / 警告琥珀 / 正常 accentColor）
//   [主行]   大数值（mono bold）+ 单位
//   [副行]   次要读数 label 左（暗）/ value 右（次亮）
// 圆点三态与文字语义双编码（不靠颜色单独表意）；数值 "—" 的无效语义
// 仍由消费侧保证，缺失数据不伪装成正常读数。
// accentColor 一律由调用方传 Theme 令牌（健康语义卡传 success），
// 组件自身不引入任何硬编码色值。
Rectangle {
    id: card

    property string title: ""
    property string en: ""
    property bool valid: false
    property bool warning: false
    property string value: "—"
    property string unit: ""
    property string subLabel: ""
    property string subValue: ""
    property string subUnit: ""
    property color accentColor: Theme.accent
    // 迷你量级条（2026-10-21 typeset 可视化：数字保精确 + 图形供余光判读）。
    // 0~1 填充比；<0 不显示（默认纯文字卡，对既有消费零侵入）。量程由
    // 调用方换算钳制；色随 warning 三态与状态圆点同源双编码
    property real barFrac: -1
    readonly property real _barClamped: Math.max(0, Math.min(1, barFrac))

    implicitWidth: 140
    implicitHeight: cardCol.implicitHeight + Theme.spaceSM * 2
    // 视频区 3+3 六卡均分后单卡可能低于内容高（极小窗口）：clip 截底，
    // 副行按可用高度自动隐藏——大值（主读数）永远优先保留
    clip: true
    color: Theme.surface
    radius: Theme.radiusCard
    border.width: 1
    border.color: Theme.border

    // 读屏：整卡一个语义单元（标题 + 读数 + 副行），数值经消费侧
    // telemetryValue 已含 "—" 无效语义，不重复遮罩
    Accessible.role: Accessible.StaticText
    Accessible.name: title + (en !== "" ? " " + en : "") + "：" + value
                     + (unit !== "" ? " " + unit : "")
                     + (subLabel !== "" ? "，" + subLabel + " " + subValue : "")

    ColumnLayout {
        id: cardCol
        x: Theme.spaceSM
        y: Theme.spaceSM
        width: parent.width - x - Theme.spaceSM
        spacing: Theme.spaceTight

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceXS

            Text {
                text: card.title
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                elide: Text.ElideRight
                Layout.fillWidth: true
            }
            Text {
                visible: card.en !== ""
                text: card.en
                font.pixelSize: Theme.fontCaption
                font.family: Theme.fontFamilyMono
                color: Theme.textSoft
            }
            // 状态圆点：无效灰 → 警告琥珀 → 正常身份色（设计图三态规则）。
            // 收进标题 RowLayout（同锚点多元素必须进 Row，不可见项自动跳位）
            Rectangle {
                Layout.alignment: Qt.AlignVCenter
                width: 7; height: 7; radius: 3.5
                color: !card.valid ? Theme.border
                                   : card.warning ? Theme.warning : card.accentColor
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceXS

            Text {
                text: card.value
                font.pixelSize: Theme.fontHeading
                font.bold: true
                font.family: Theme.fontFamilyMono
                color: Theme.textPrimary
                elide: Text.ElideRight
                Layout.fillWidth: true
            }
            Text {
                visible: card.unit !== ""
                text: card.unit
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
            }
        }

        RowLayout {
            Layout.fillWidth: true
            // 高度阈值：卡高不足以容纳副行（3 卡均分 / 极小窗口）时隐藏，
            // 标题+大值优先——"藏次要读数"好于"截断主读数"。
            // 68 = 五档提级后（11/16/11 + 行距 + 上下边距）的完整内容高
            //（impeccable typeset 2026-10-20 随字号联动）
            visible: card.subLabel !== "" && card.height >= 68
            spacing: Theme.spaceXS

            Text {
                text: card.subLabel
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                elide: Text.ElideRight
                Layout.fillWidth: true
            }
            Text {
                text: card.subValue + (card.subUnit !== "" ? " " + card.subUnit : "")
                font.pixelSize: Theme.fontCaption
                font.family: Theme.fontFamilyMono
                color: Theme.textSoft
            }
        }

        // 迷你量级条：轨道 border 低透明，填充随三态色；120ms 平滑
        //（动效预算内——量级渐变是状态传达）。排在最末，卡高不足时
        // 先被 clip 裁掉（大值 > 副行 > 条的优先序）
        Rectangle {
            Layout.fillWidth: true
            visible: card.barFrac >= 0 && card.valid
            height: 3
            radius: 1.5
            color: Theme.border
            opacity: 0.6

            Rectangle {
                anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                width: Math.max(3, parent.width * card._barClamped)
                radius: 1.5
                color: card.warning ? Theme.warning : card.accentColor
                Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.InOutQuad } }
            }
        }
    }
}
