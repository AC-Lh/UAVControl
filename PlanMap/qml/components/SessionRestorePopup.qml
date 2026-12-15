import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// UX-ER-06：会话恢复卡（崩溃/断电后，2026-12-14 自 main.qml 拆出）。
// 启动时只查一次当前上下文（默认 unassigned）的草稿摘要；有内容才弹，
// 卡片写明"未上传的草稿 + 时间 + 航点数"，恢复走既有 restoreDraft()
//（不记撤销快照）。只提示不自动恢复——旧任务静默复活比丢草稿更危险。
//
// 拆分约定：触发与状态（maybeRestoreSession / sessionRestoreTimer /
// sessionRestoreKey / sessionRestoreInfo）仍归 main.qml，本组件只呈现。
Popup {
    id: sessionRestorePopup

    // main.qml 根对象：sessionRestoreKey/Info、currentDroneKey、
    // restoreDraft()、uiScale
    property var host: null

    width: Math.round(420 * (host ? host.uiScale : 1.0))
    x: Math.round(((host ? host.width : 1280) - width) / 2)
    y: Math.round((host ? host.height : 800) * 0.24)
    modal: true
    dim: true
    padding: Theme.spaceMD
    closePolicy: Popup.CloseOnEscape
    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }
    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusControl
        border.width: 1
        border.color: Theme.borderStrong
    }
    ColumnLayout {
        width: parent.width
        spacing: Theme.spaceSM
        Text {
            text: "恢复上次会话"
            font.pixelSize: Theme.fontHeading; font.bold: true
            color: Theme.textPrimary
        }
        Text {
            Layout.fillWidth: true
            text: "上次退出时"
                  + (host && host.sessionRestoreKey === "unassigned"
                     ? "「未指派」"
                     : "「飞机 " + (host ? host.sessionRestoreKey : "") + "」")
                  + "还有 " + Number(host ? host.sessionRestoreInfo.waypoints : 0)
                  + " 个航点的草稿（" + (host ? host.sessionRestoreInfo.modifiedText : "")
                  + "），且尚未上传飞控。恢复后请核对航线再上传。"
            font.pixelSize: Theme.fontBody
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ActionButton {
                text: "恢复草稿"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                Layout.fillWidth: true
                baseColor: Theme.accentDeep
                pressedColor: Theme.accent
                onClicked: {
                    sessionRestorePopup.close()
                    // 卡片展示后若已切机，恢复会把草稿读进新上下文——拒绝
                    if (host && host.currentDroneKey === host.sessionRestoreKey)
                        host.restoreDraft()
                }
            }
            ActionButton {
                text: "忽略"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                Layout.fillWidth: true
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                Accessible.name: "忽略上次会话草稿（不删除）"
                onClicked: sessionRestorePopup.close()
            }
        }
    }
}
