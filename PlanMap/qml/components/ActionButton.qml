import QtQuick 2.12
import QtQuick.Controls 2.12

// 统一的操作按钮样式。
// 原型里这段样式在 main.qml 中重复了 6 次（4 个控制按钮 + 2 个对话框按钮），
// 且用的是已废弃的 QtQuick.Controls 1.x ButtonStyle，此处收敛为一个 Controls 2 组件。
//
// 现代化改版（Material Design 3 dark 的按钮模式）：
//  · 圆角 8 + 1px 同色系描边：暗色 UI 里按钮靠"边界"而不是"高饱和底色"立起来；
//  · 悬停提亮 15%——鼠标悬停要有反馈，但只给一层浅浅的提亮，不做大幅变色；
//  · 选中态用 accent 底 + 深色文字：accent 底上白字对比只有 2.1，
//    深色文字（#0B1220）有 9.1，同时这也是 M3 dark 的标准 primary 形态；
//  · 颜色过渡 90ms：状态切换不闪烁。
// 未传 baseColor 的调用方（编辑航线/切换卫星/互换内容等模式类按钮）
// 默认走中性色——常驻按钮不再用高饱和绿，只有真正的主操作（如保存）显式传 accentDeep。
Button {
    id: control

    property color baseColor: Theme.surfaceRaised
    property color pressedColor: "#3E5C7E"
    // 选中态（checkable 按钮用）。模式类按钮必须能看出"当前是否处于该模式"，
    // 只靠按下反馈不够 —— 按下是瞬时的，模式是持续的。
    property color checkedColor: Theme.accent

    implicitHeight: 44
    font.pixelSize: 14
    font.bold: true

    background: Rectangle {
        radius: Theme.radiusControl
        color: control.checked ? control.checkedColor
             : control.pressed ? control.pressedColor
             : control.hovered ? Qt.lighter(control.baseColor, 1.15)
             : control.baseColor
        border.width: control.checked ? 0 : 1
        border.color: Qt.lighter(control.baseColor, 1.25)
        Behavior on color { ColorAnimation { duration: 90 } }
    }

    // 选中（accent 底）时文字必须换深色，白字在 accent 上读不清（对比 2.1）。
    contentItem: Text {
        text: control.text
        color: control.checked ? "#0B1220" : Theme.textPrimary
        font: control.font
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
    }
}
