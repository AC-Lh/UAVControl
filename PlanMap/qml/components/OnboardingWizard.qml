import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 首次运行向导（UX-ER-01）：三步接入。
//   ① 设备根地址（派生图传/视觉地址）
//   ② 选图传预设并试连（失败可继续，不阻断）
//   ③ 心跳 / 图传 / 预检摘要检查
// 只写既有 appSettings（deviceHost / onboardingDone），不引入新配置模型；
// 老用户不会被打断（main.qml 只在 onboardingDone=false 时打开）。
Popup {
    id: root

    property string initialHost: ""
    property var presets: []
    property bool videoStreaming: false
    property bool heartbeatValid: false
    property int preflightReadyCount: 0
    property int preflightTotalCount: 0

    signal testVideoRequested(string url)
    signal finished(string host, string presetUrl)
    signal skipped()

    property int step: 1
    property string selectedUrl: ""

    function openWizard() {
        step = 1
        hostField.text = initialHost
        selectedUrl = presets.length > 0 ? presets[0].url : ""
        open()
    }
    function canNext() {
        return step !== 1 || hostField.text.trim() !== ""
    }
    function goNext() {
        if (step < 3) { step++ ; return }
        var host = hostField.text.trim()
        var url = selectedUrl
        close()
        finished(host, url)
    }

    width: Math.round(520 * Theme.screenScale)
    x: Math.round((parent ? parent.width - width : 0) / 2)
    y: Math.round((parent ? parent.height - height : 0) / 3)
    padding: Theme.spaceLG
    modal: true
    dim: true
    closePolicy: Popup.NoAutoClose
    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }

    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusControl
        border.width: 1
        border.color: Theme.borderStrong
    }

    ColumnLayout {
        // 不写 anchors.fill：Popup.implicitHeight 由 contentItem 隐式尺寸反推，
        // fill 会构成"内容高度 ↔ 弹层高度"绑定环（Qt 5.12 真启动实测）。
        // 与 videoFailurePopup 同惯例：宽度跟随内容区，高度交给隐式尺寸；
        // 末尾 fillHeight 间隔项在自适应高度下自然为 0。
        width: parent.width
        spacing: Theme.spaceMD

        RowLayout {
            Layout.fillWidth: true
            Text {
                text: "首次接入向导"
                font.pixelSize: Theme.fontHeading
                font.bold: true
                color: Theme.textPrimary
                Layout.fillWidth: true
            }
            Text {
                text: root.step + " / 3"
                font.pixelSize: Theme.fontLabel
                font.family: Theme.fontFamilyMono
                color: Theme.textSecondary
            }
        }

        // ---- 步骤 1：设备根地址 ----
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            visible: root.step === 1
            Text {
                Layout.fillWidth: true
                text: "填写机载设备（树莓派/电台网关）的 IP。图传与视觉地址会按该地址自动派生，后续可在设置页单独修改。"
                font.pixelSize: Theme.fontBody
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text { text: "设备地址"; font.pixelSize: Theme.fontBody
                       color: Theme.textPrimary
                       Layout.preferredWidth: Math.round(80 * Theme.screenScale) }
                ThemeField {
                    id: hostField
                    Layout.fillWidth: true
                    placeholderText: "例如 192.168.1.20"
                }
            }
        }

        // ---- 步骤 2：图传预设试连 ----
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            visible: root.step === 2
            Text {
                Layout.fillWidth: true
                text: "选择一个图传预设并试连；失败可跳过，进入主界面后仍可重连。"
                font.pixelSize: Theme.fontBody
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
            }
            Repeater {
                model: root.presets
                delegate: Rectangle {
                    Layout.fillWidth: true
                    height: 32
                    radius: Theme.radiusControl
                    color: root.selectedUrl === modelData.url
                           ? Theme.surfaceRaised : "transparent"
                    border.width: root.selectedUrl === modelData.url ? 1 : 0
                    border.color: Theme.accent
                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Theme.spaceSM
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width * 0.4
                        text: modelData.name
                        elide: Text.ElideRight
                        font.pixelSize: Theme.fontBody
                        color: Theme.textPrimary
                    }
                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: parent.width * 0.42
                        anchors.right: parent.right
                        anchors.rightMargin: Theme.spaceSM
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.url
                        elide: Text.ElideMiddle
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSoft
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.selectedUrl = modelData.url
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    text: "试连"
                    implicitHeight: 28
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.accentDeep
                    pressedColor: Theme.accent
                    enabled: root.selectedUrl !== ""
                    onClicked: root.testVideoRequested(root.selectedUrl)
                }
                Text {
                    Layout.fillWidth: true
                    text: root.videoStreaming ? "已连接，画面已就绪" : "等待首帧…（失败可下一步）"
                    font.pixelSize: Theme.fontLabel
                    color: root.videoStreaming ? Theme.success : Theme.textSecondary
                }
            }
        }

        // ---- 步骤 3：心跳与预检摘要 ----
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            visible: root.step === 3
            Text {
                Layout.fillWidth: true
                text: "最后确认：飞控心跳、图传、起飞前检查。任一项未就绪不影响进入主界面，但起飞前必须补齐。"
                font.pixelSize: Theme.fontBody
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
            }
            Repeater {
                model: [
                    { name: "飞控心跳", ok: root.heartbeatValid },
                    { name: "图传首帧", ok: root.videoStreaming },
                    { name: "预检必需项", ok: root.preflightTotalCount > 0
                                             && root.preflightReadyCount === root.preflightTotalCount }
                ]
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spaceSM
                    Text {
                        text: modelData.ok ? "✓" : "—"
                        font.pixelSize: Theme.fontBody
                        color: modelData.ok ? Theme.success : Theme.textSoft
                    }
                    Text {
                        text: modelData.name
                        font.pixelSize: Theme.fontBody
                        color: Theme.textPrimary
                        Layout.fillWidth: true
                    }
                    Text {
                        text: modelData.ok ? "就绪" : "待补齐"
                        font.pixelSize: Theme.fontLabel
                        color: modelData.ok ? Theme.success : Theme.warning
                    }
                }
            }
        }

        Item { Layout.fillHeight: true }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ActionButton {
                text: "跳过"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                onClicked: { root.close(); root.skipped() }
            }
            Item { Layout.fillWidth: true }
            ActionButton {
                text: "上一步"
                visible: root.step > 1
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                onClicked: root.step--
            }
            ActionButton {
                text: root.step === 3 ? "完成" : "下一步"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                baseColor: Theme.accentDeep
                pressedColor: Theme.accent
                enabled: root.canNext()
                onClicked: root.goNext()
            }
        }
    }
}
