import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// UX-EF-02：命令面板（Ctrl+K）。动作来自 commandRegistry() 单一清单，
// 执行仍走既有门禁函数；首屏按最近使用排序。
// 2026-12-14 自 main.qml 拆出（巨石拆分第三批）：注册表与门禁仍在
// main.qml（commandRegistry / commandRows / runCommand），本组件只做
// 搜索、高亮与转发。
Popup {
    id: commandPalette

    // main.qml 根对象：commandRows(query) / runCommand(id) / uiScale
    property var host: null

    width: Math.round(420 * (host ? host.uiScale : 1.0))
    x: Math.round(((host ? host.width : 1280) - width) / 2)
    y: Math.round((host ? host.height : 800) * 0.18)
    modal: true
    dim: true
    padding: Theme.spaceSM
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    property int highlight: 0
    property var rows: []
    function openPalette() {
        commandSearch.text = ""
        rows = host ? host.commandRows("") : []
        highlight = 0
        open()
        commandSearch.forceActiveFocus()
    }
    function moveHighlight(delta) {
        if (rows.length === 0) return
        highlight = Math.max(0, Math.min(rows.length - 1, highlight + delta))
    }
    function activateHighlight() {
        if (highlight < 0 || highlight >= rows.length) return
        var id = rows[highlight].id
        close()
        if (host) host.runCommand(id)
    }
    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusControl
        border.width: 1
        border.color: Theme.borderStrong
    }
    ColumnLayout {
        anchors.fill: parent
        spacing: Theme.spaceSM
        ThemeField {
            id: commandSearch
            Layout.fillWidth: true
            placeholderText: "搜索动作或快捷键（↑↓ 选择，Enter 执行）"
            onTextChanged: {
                commandPalette.rows = host ? host.commandRows(text) : []
                commandPalette.highlight = 0
            }
            Keys.onUpPressed: commandPalette.moveHighlight(-1)
            Keys.onDownPressed: commandPalette.moveHighlight(1)
            Keys.onReturnPressed: commandPalette.activateHighlight()
            Keys.onEnterPressed: commandPalette.activateHighlight()
        }
        Text {
            visible: commandPalette.rows.length === 0
            text: "没有匹配的动作 — 换个关键词，或按 Esc 关闭"
            font.pixelSize: Theme.fontLabel
            color: Theme.textSecondary
            Layout.leftMargin: Theme.spaceXS
        }
        Repeater {
            model: commandPalette.rows
            Rectangle {
                Layout.fillWidth: true
                height: 30
                radius: Theme.radiusControl
                color: index === commandPalette.highlight
                       ? Theme.surfacePressed : "transparent"
                opacity: modelData.enabled ? 1.0 : 0.45
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spaceSM
                    anchors.rightMargin: Theme.spaceSM
                    spacing: Theme.spaceSM
                    Text {
                        text: modelData.name
                        font.pixelSize: Theme.fontBody
                        color: Theme.textPrimary
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }
                    Text {
                        text: modelData.keys
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    enabled: modelData.enabled
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: {
                        commandPalette.highlight = index
                        commandPalette.activateHighlight()
                    }
                }
            }
        }
    }
}
