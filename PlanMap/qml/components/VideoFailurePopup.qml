import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// ER-02 图传失败诊断弹层：分类与建议来自 VideoController
// failureKind/failureHint 单一真相，QML 不解析 statusText。
// 2026-12-14 自 main.qml 拆出（巨石拆分第四批）：打开条件仍在状态 chip
// 的点击处理里，「去设置」经 videoSettingsRequested 信号回 main.qml
//（settingsPage 是 main.qml 的 id，跨组件不可见）。
Popup {
    id: videoFailurePopup

    // main.qml 根对象：toggleVideoConnection() / uiScale
    property var host: null
    // 「去设置」：main.qml 收到后跳设置页图传分类
    signal videoSettingsRequested()

    y: parent.height + 4
    width: Math.round(360 * (host ? host.uiScale : 1.0))
    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }
    transformOrigin: Item.Top
    padding: Theme.spaceMD
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusControl
        border.width: 1
        border.color: Theme.borderStrong
    }
    // videoStream 是 C++ 上下文属性
    Connections {
        target: videoStream
        onStateChanged: if (videoStream.streaming)
                             videoFailurePopup.close()
    }
    ColumnLayout {
        width: parent.width
        spacing: Theme.spaceSM
        Text {
            text: "图传连接失败"
            font.pixelSize: Theme.fontEmphasis
            font.bold: true
            color: Theme.textPrimary
            Layout.fillWidth: true
        }
        Text {
            text: videoStream.statusText
            font.pixelSize: Theme.fontBody
            color: Theme.textPrimary
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }
        Text {
            text: videoStream.failureHint
            font.pixelSize: Theme.fontLabel
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacePill
            ActionButton {
                text: "重试连接"
                implicitHeight: 28
                font.pixelSize: Theme.fontLabel
                Layout.fillWidth: true
                baseColor: Theme.accentDeep
                pressedColor: Theme.accentBright
                onClicked: {
                    videoFailurePopup.close()
                    if (host) host.toggleVideoConnection()
                }
            }
            ActionButton {
                text: "去设置"
                implicitHeight: 28
                font.pixelSize: Theme.fontLabel
                Layout.fillWidth: true
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                onClicked: {
                    videoFailurePopup.close()
                    videoFailurePopup.videoSettingsRequested()
                }
            }
        }
    }
}
