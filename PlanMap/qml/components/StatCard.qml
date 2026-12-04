import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// QUAL-03：链路/统计卡外壳（标题 + 可选右上说明 + 1px 分隔 + 内容列）。
//
// 背景：链路页原本 4 张同构卡各写一遍"Rectangle + ColumnLayout + 标题行 +
// 分隔线"，新增一张卡要抄 20 行外壳；标题行里的右上说明与分隔线透明度
// 也在两处漂移。收敛成本组件后，卡片只声明"标题 + 内容"。
//
// 高度仍由调用方用 Layout.preferredHeight 给定：链路页的行高是按第二行
// 视口实算的（信号卡 232 / 统计卡 168），卡片内部不做自适应，避免与
// 外层兜底滚动互相影响。
Rectangle {
    id: root

    property string title: ""
    property string headerRight: ""
    property color headerRightColor: Theme.textSecondary
    // 右上说明默认等宽（统计口径），信号卡的说明文字用比例字体
    property bool headerRightMono: true
    // 卡片内容（Layout 子项直接声明在实例体内）
    default property alias content: contentColumn.data
    readonly property alias contentLayout: contentColumn

    Layout.fillWidth: true
    radius: Theme.radiusCard
    color: Theme.surfaceRaised
    border.width: 1
    border.color: Theme.border

    ColumnLayout {
        id: contentColumn
        anchors.fill: parent
        anchors.margins: Theme.spaceSM
        spacing: Theme.spaceXS

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceXS
            Text {
                text: root.title
                font.pixelSize: Theme.fontBody
                font.bold: true
                color: Theme.textPrimary
                Layout.fillWidth: true
                elide: Text.ElideRight
            }
            Text {
                text: root.headerRight
                visible: text !== ""
                font.pixelSize: Theme.fontCaption
                font.family: root.headerRightMono ? Theme.fontFamilyMono
                                                  : Theme.fontFamilyUi
                color: root.headerRightColor
                elide: Text.ElideRight
                Layout.maximumWidth: Math.round(150 * Theme.screenScale)
            }
        }
        Rectangle {
            Layout.fillWidth: true
            height: 1
            color: Theme.border
            opacity: 0.6
        }
    }
}
