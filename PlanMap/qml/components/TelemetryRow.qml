import QtQuick 2.12
import QtQuick.Layouts 1.12

// 一行遥测读数：标签 / 数值 / 单位。
// 抽出成组件是因为详情页有 20 多行同样的三列结构，内联会重复上百行。
RowLayout {
    id: row

    property string label: ""
    property string value: "—"
    property string unit: ""
    property int labelWidth: 88

    spacing: 6

    // 颜色经过对比度计算（WCAG，底色 #23233a / #2d2d44）：
    //   数值 #ECEFF1 → 13.24   标签 #8fa0ae → 5.69   单位 #8797a5 → 5.10
    // 原先单位用的 #5c6b7a 只有 2.80，连大字标准的 3.0 都不到 —— 野外可读性不合格。
    // 注意在暗色底上"更暗的灰"很快就会跌破阈值，所以次要信息不能一味调暗。
    Text {
        text: row.label
        font.pixelSize: 12
        color: "#8fa0ae"
        Layout.preferredWidth: row.labelWidth
        elide: Text.ElideRight
    }
    Text {
        text: row.value
        font.pixelSize: 12
        color: "#ECEFF1"
        font.family: "Consolas"
        Layout.fillWidth: true
        elide: Text.ElideRight
    }
    Text {
        text: row.unit
        font.pixelSize: 11
        color: "#8797a5"
        Layout.preferredWidth: 40
    }
}
