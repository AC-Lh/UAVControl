import QtQuick 2.12
import QtQuick.Layouts 1.12

// QUAL-03：卡内"标签 — 读数"行。
//
// 链路页 MAVLink/图传统计共 10 组同构行（标签 caption/secondary、
// 读数 caption/mono/primary），逐对写 Text 时改一处口径要改十处；
// 收敛后新增指标只加一行。
RowLayout {
    id: root

    property string label: ""
    property string value: "—"
    property color valueColor: Theme.textPrimary
    property bool valueBold: false
    // 标签列宽：中文标签 4 字内为常态，56×screenScale 足够；超长走省略
    property int labelWidth: Math.round(64 * Theme.screenScale)

    Layout.fillWidth: true
    spacing: Theme.spaceSM

    Text {
        text: root.label
        font.pixelSize: Theme.fontCaption
        color: Theme.textSecondary
        Layout.preferredWidth: root.labelWidth
        elide: Text.ElideRight
    }
    Text {
        text: root.value
        font.pixelSize: Theme.fontCaption
        font.family: Theme.fontFamilyMono
        font.bold: root.valueBold
        color: root.valueColor
        elide: Text.ElideRight
        Layout.fillWidth: true
    }
}
