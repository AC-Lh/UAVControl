import QtQuick 2.12
import QtQuick.Layouts 1.12

// 详情页分节框：标题 + 边框方卡（2026-10-16 用户要求"方框区分增加对比度"）。
// 六个分节（导航/动力/状态/机队/传感器健康/链路详情）统一收编：原来各节是
// 裸 ColumnLayout 流式排列，节与节之间只有间距没有边界，低对比主题（柔雾）
// 下糊成一片；框化后每节一眼可辨，浏览落点也更明确。
// 消费方式：default 属性直挂内容行（TelemetryRow/Repeater/Canvas 混排均可），
// visible 门控挂实例（GridLayout 跳过不可见项，后续节自动补位）。
// 底色透明 + 细边框：border 令牌对三个主题各自的 surface 都有可辨对比，
// 不引入新的底色层级（企业级简洁，不加灰底重装饰）。
Rectangle {
    id: section

    property string title: ""
    // 内容承载列：实例子项（含 Repeater 等非可视对象）全部进这里
    default property alias content: bodyCol.data

    Layout.fillWidth: true
    Layout.alignment: Qt.AlignTop
    color: "transparent"
    border.color: Theme.border
    border.width: 1
    radius: Theme.radiusCard
    implicitWidth: 200
    // 高度 = 内容列首选高 + 上下内边距（frame.implicitHeight 不含锚定 margins）
    implicitHeight: frame.implicitHeight + Theme.spaceMD * 2

    ColumnLayout {
        id: frame
        x: Theme.spaceMD
        y: Theme.spaceMD
        width: parent.width - Theme.spaceMD * 2
        spacing: Theme.spaceSM

        Text {
            text: section.title
            font.pixelSize: Theme.fontHeading
            font.bold: true
            color: Theme.textSecondary
            Layout.fillWidth: true
        }
        ColumnLayout {
            id: bodyCol
            Layout.fillWidth: true
            spacing: 3
        }
    }
}
