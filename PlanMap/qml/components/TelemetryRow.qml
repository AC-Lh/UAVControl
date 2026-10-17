import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 一行遥测读数：标签 / 数值 / 单位。
// 抽出成组件是因为详情页有 20 多行同样的三列结构，内联会重复上百行。
RowLayout {
    id: row

    property string label: ""
    property string value: "—"
    property string unit: ""
    property int labelWidth: 88
    // 悬停解释（impeccable critique 帮助项）：HDOP/EKF 等黑话缩写的
    // 内联教学，默认空 = 不显示，对既有 20+ 行消费零侵入
    property string hint: ""

    spacing: 6

    // 颜色走 Theme 令牌（对比度对深色 surface #1C1F22 计，WCAG）：
    //   数值 textPrimary → 15.0   标签/单位 textSecondary → 5.4
    // 原先单位用过的 #5c6b7a 只有 2.80，连大字标准的 3.0 都不到 —— 野外可读性不合格。
    // 注意在暗色底上"更暗的灰"很快就会跌破阈值，所以次要信息不能一味调暗。
    // （G-color 2026-10-17：底色换 #1C1F22 后 textSecondary 5.7→5.4，仍达标。）
    // 字号走排版令牌（P-typeset）：大字档/4K 随 Theme 双输入缩放。
    Text {
        text: row.label
        font.pixelSize: Theme.fontBody
        color: Theme.textSecondary
        Layout.preferredWidth: row.labelWidth
        elide: Text.ElideRight

        HoverHandler { id: labelHover }
        ToolTip.visible: row.hint !== "" && labelHover.hovered
        ToolTip.delay: 400
        ToolTip.text: row.hint
    }
    Text {
        text: row.value
        font.pixelSize: Theme.fontBody
        color: Theme.textPrimary
        font.family: Theme.fontFamilyMono
        Layout.fillWidth: true
        elide: Text.ElideRight
    }
    Text {
        text: row.unit
        font.pixelSize: Theme.fontLabel
        color: Theme.textSecondary
        Layout.preferredWidth: 40
    }
}
