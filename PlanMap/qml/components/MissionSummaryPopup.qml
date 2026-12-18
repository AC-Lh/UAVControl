import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// UX-EM-02：任务小结卡（接地后非模态弹出，可关闭/导出 CSV）
// 2026-12-14 自 main.qml 拆出（巨石拆分第三批）：弹出时机与数据仍在
// main.qml（recordLanding / missionSummaryRows / exportMissionSummary），
// 本组件只做呈现，回调经 host 注入。
Popup {
    id: missionSummaryPopup

    // main.qml 根对象：missionSummaryRows() / exportMissionSummary() / uiScale
    property var host: null

    width: Math.round(380 * (host ? host.uiScale : 1.0))
    x: Math.round(((host ? host.width : 1280) - width) / 2)
    y: Math.round((host ? host.height : 800) * 0.22)
    modal: false
    padding: Theme.spaceMD
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }
    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusControl
        border.width: 1
        border.color: Theme.borderStrong
    }
    ColumnLayout {
        anchors.fill: parent
        spacing: Theme.spaceSM
        Text {
            text: "任务小结"
            font.pixelSize: Theme.fontHeading
            font.bold: true
            color: Theme.textPrimary
        }
        Repeater {
            model: host ? host.missionSummaryRows() : []
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text {
                    text: modelData[0]
                    font.pixelSize: Theme.fontBody
                    color: Theme.textSecondary
                    Layout.preferredWidth: Math.round(100 * Theme.screenScale)
                }
                Text {
                    text: modelData[1]
                    font.pixelSize: Theme.fontBody
                    font.family: Theme.fontFamilyMono
                    color: Theme.textPrimary
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }
            }
        }
        // U6（2026-12-15）：落地后最自然的两个复盘动作直接放卡里——
        // 此前回放藏在「设置 → 飞行回放」、曲线藏在右栏页签，要多跳三层。
        // 两支入口都由 main.qml 统一收敛（openFlightReplayLatest /
        // openChartThisSession），本组件不拼跳转逻辑。
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ActionButton {
                text: "回放本次"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                Layout.fillWidth: true
                baseColor: Theme.accentDeep
                pressedColor: Theme.accent
                Accessible.name: "打开本次飞行数据回放"
                onClicked: if (host) host.openFlightReplayLatest()
            }
            ActionButton {
                text: "本次曲线"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                Layout.fillWidth: true
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                Accessible.name: "查看本次飞行遥测曲线"
                onClicked: if (host) host.openChartThisSession()
            }
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ActionButton {
                text: "保存 CSV"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                Layout.fillWidth: true
                baseColor: Theme.accentDeep
                pressedColor: Theme.accent
                onClicked: if (host) host.exportMissionSummary()
            }
            ActionButton {
                text: "关闭"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                Layout.fillWidth: true
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                onClicked: missionSummaryPopup.close()
            }
        }
    }
}
