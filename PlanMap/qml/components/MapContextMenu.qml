import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// EF-05：地图右键上下文菜单（动作仍走既有门禁与入口函数）。
// 2026-12-14 自 main.qml 拆出（巨石拆分第三批）：定位点（clickLat/Lon）
// 与弹出位置由调用方 showAt(px, py, lat, lon) 给定，parent 仍是实例化处
// 的地图区域（x/y 钳在 parent 内），动作一律回调 host。
Popup {
    id: mapContextMenu

    // main.qml 根对象：requestGuidedTarget / addMeasurePointAt /
    // addWaypointAt / requestControl / controlActionEnabled /
    // controlActionDisabledReason / copyToClipboard / pendingHome* / uiScale
    property var host: null

    property real clickLat: 0
    property real clickLon: 0
    width: Math.round(180 * (host ? host.uiScale : 1.0))
    padding: Theme.spaceXS
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }
    function showAt(px, py, lat, lon) {
        clickLat = lat
        clickLon = lon
        x = Math.max(0, Math.min(px, parent.width - width))
        y = Math.max(0, Math.min(py, parent.height - height))
        open()
    }
    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusControl
        border.width: 1
        border.color: Theme.borderStrong
    }
    ColumnLayout {
        anchors.fill: parent
        spacing: Theme.spaceXS
        Text {
            text: "地图操作"
            font.pixelSize: Theme.fontCaption
            color: Theme.textSecondary
            Layout.leftMargin: Theme.spaceXS
        }
        ActionButton {
            Layout.fillWidth: true
            text: "飞到这里（GUIDED）"
            implicitHeight: 26
            font.pixelSize: Theme.fontCaption
            baseColor: Theme.accentDeep
            pressedColor: Theme.accent
            onClicked: {
                mapContextMenu.close()
                host.requestGuidedTarget(mapContextMenu.clickLat,
                                         mapContextMenu.clickLon)
            }
        }
        ActionButton {
            Layout.fillWidth: true
            text: "测量到此"
            implicitHeight: 26
            font.pixelSize: Theme.fontCaption
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            onClicked: {
                mapContextMenu.close()
                host.measureMode = true
                host.addMeasurePointAt(mapContextMenu.clickLat,
                                       mapContextMenu.clickLon)
            }
        }
        ActionButton {
            Layout.fillWidth: true
            text: "添加航点"
            implicitHeight: 26
            font.pixelSize: Theme.fontCaption
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            onClicked: {
                mapContextMenu.close()
                host.addWaypointAt(mapContextMenu.clickLat,
                                   mapContextMenu.clickLon)
            }
        }
        // 设为 Home（EF-05）：走 requestControl("home") 同一确认
        // 链路与门禁（未解锁 + GPS 有效）；不可用时置灰并用
        // ToolTip 给出原因（不只靠颜色表达禁用）。
        ActionButton {
            id: mapSetHomeButton
            Layout.fillWidth: true
            text: "设为 Home"
            implicitHeight: 26
            font.pixelSize: Theme.fontCaption
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            enabled: host ? host.controlActionEnabled("home") : false
            ToolTip.visible: hovered && !enabled
            ToolTip.delay: 400
            ToolTip.text: host ? host.controlActionDisabledReason("home") : ""
            onClicked: {
                host.pendingHomeLat = mapContextMenu.clickLat
                host.pendingHomeLon = mapContextMenu.clickLon
                mapContextMenu.close()
                host.requestControl("home")
            }
        }
        // 复制坐标（EF-05 新增能力）：WGS84 十进制度 6 位 ≈ 0.1 m
        ActionButton {
            Layout.fillWidth: true
            text: "复制坐标"
            implicitHeight: 26
            font.pixelSize: Theme.fontCaption
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            onClicked: {
                mapContextMenu.close()
                host.copyToClipboard(
                    Number(mapContextMenu.clickLat).toFixed(6) + ", "
                    + Number(mapContextMenu.clickLon).toFixed(6))
            }
        }
    }
}
