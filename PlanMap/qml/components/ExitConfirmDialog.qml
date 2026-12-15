import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// ============ 退出确认对话框 ============
// 与全项目确认弹窗统一为 Controls 2 Dialog：Escape / 点击遮罩外可关闭，
// 打开时焦点落在「取消」（回车 = 安全侧），文字颜色走 Theme 令牌。
// 原实现是裸 Rectangle + MouseArea 遮罩，键盘完全无法退出（WCAG 可操作性），
// 且硬编码 "white" 绕过了 Theme。
//
// 2026-12-14 自 main.qml 拆出（main.qml 巨石拆分第二批）：退出清理
//（beginShutdown）仍归 main.qml，本组件只负责确认与转发。
Dialog {
    id: exitConfirmDialog

    // main.qml 根对象：beginShutdown 与 touchMode
    property var host: null
    readonly property bool touchMode: host ? host.touchMode : false

    anchors.centerIn: parent
    modal: true
    visible: false
    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }
    padding: 16
    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusCard
        border.width: 1
        border.color: Theme.borderStrong
    }
    contentItem: ColumnLayout {
        implicitWidth: 320
        spacing: Theme.spaceLG
        Text {
            text: "确认退出程序？"
            font.pixelSize: Theme.fontHeading; font.bold: true
            color: Theme.textPrimary
            Layout.fillWidth: true
        }
        Text {
            text: "退出地面站将中断 MAVLink 遥测与图传连接。"
            font.pixelSize: Theme.fontBody
            color: Theme.textPrimary
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceMD
            Item { Layout.fillWidth: true }
            ActionButton {
                id: exitCancelButton
                text: "取消"
                implicitHeight: exitConfirmDialog.touchMode ? 44 : 30
                Layout.preferredWidth: 88
                font.pixelSize: Theme.fontLabel
                baseColor: Theme.border
                onClicked: exitConfirmDialog.close()
            }
            // 危险侧主按钮用暗红系（与清除任务/删除航点同级惯例）。
            // 默认焦点给「取消」而不是这里 —— 回车误触的后果必须落在安全侧。
            ActionButton {
                text: "确认退出"
                implicitHeight: exitConfirmDialog.touchMode ? 44 : 30
                Layout.preferredWidth: 96
                font.pixelSize: Theme.fontLabel
                baseColor: Theme.dangerDeep
                pressedColor: Theme.dangerDeepPressed
                onClicked: {
                    // 与 Alt+F4 同一条清理路径（S-11），再退事件循环
                    if (host) host.beginShutdown()
                    Qt.quit()
                }
            }
        }
    }
    onOpened: exitCancelButton.forceActiveFocus()
}
