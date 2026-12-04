import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 接入中心（UX-EF-01）：数传 / 图传 / 视觉三路状态聚合与一键接入。
//
// 设计边界：
//   · 只做“呈现 + 发起动作”，不复制任何门禁/连接逻辑——动作经信号回
//     main.qml，由既有入口（linkManager.restartAll / toggleVideoConnection /
//     visionLink.connectToService）执行；
//   · 地址只读展示，编辑仍跳对应设置分类（不复制第二套表单）；
//   · “全部接入”按依赖顺序 数传 → 图传 → 视觉，失败即停并把该行标红。
Popup {
    id: root

    property bool linkConnected: false
    property string linkText: ""
    property string linkAddress: ""
    property bool videoStreaming: false
    property string videoText: ""
    property string videoAddress: ""
    property bool visionConnected: false
    property string visionAddress: ""
    // 当前执行步骤：0=空闲 1=数传 2=图传 3=视觉；failedStep 用于失败高亮
    property int step: 0
    property int failedStep: 0

    signal connectAllRequested()
    signal connectLinkRequested()
    signal connectVideoRequested()
    signal connectVisionRequested()
    signal settingsRequested(string page)

    function openCenter() {
        failedStep = 0
        open()
    }

    width: Math.round(460 * Theme.screenScale)
    x: Math.round((parent ? parent.width - width : 0) / 2)
    y: 60
    padding: Theme.spaceMD
    modal: true
    dim: true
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
        // 不写 anchors.fill：Popup 的 implicitHeight 由 contentItem 隐式尺寸
        // 反推，fill 会让"内容高度 ↔ 弹层高度"互相求值（Qt 5.12 真启动实测
        // "Binding loop detected for property implicitHeight"）。与
        // videoFailurePopup 同惯例：宽度跟随内容区，高度交给隐式尺寸。
        width: parent.width
        spacing: Theme.spaceSM

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            Text {
                text: "接入中心"
                font.pixelSize: Theme.fontHeading
                font.bold: true
                color: Theme.textPrimary
                Layout.fillWidth: true
            }
            ActionButton {
                text: "全部接入"
                implicitHeight: 28
                font.pixelSize: Theme.fontBody
                baseColor: Theme.accentDeep
                pressedColor: Theme.accent
                enabled: root.step === 0
                onClicked: {
                    root.failedStep = 0
                    root.connectAllRequested()
                }
            }
        }
        Text {
            Layout.fillWidth: true
            text: "按 数传 → 图传 → 视觉 顺序接入；任一路失败即停并高亮该行。"
            font.pixelSize: Theme.fontLabel
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }

        // 三行统一结构：状态点 + 名称/地址/最近错误 + 连接 + 设置
        Repeater {
            model: [
                { key: 1, name: "数传链路", page: "link" },
                { key: 2, name: "图传",     page: "video" },
                { key: 3, name: "视觉伴飞端", page: "video" }
            ]
            delegate: Rectangle {
                id: rowCard
                Layout.fillWidth: true
                implicitHeight: rowLayout.implicitHeight + Theme.spaceSM * 2
                radius: Theme.radiusControl
                color: Theme.fieldBg
                border.width: root.failedStep === modelData.key ? 2
                            : root.step === modelData.key ? 2 : 1
                border.color: root.failedStep === modelData.key ? Theme.danger
                            : root.step === modelData.key ? Theme.accent
                            : Theme.border

                readonly property bool isLink: modelData.key === 1
                readonly property bool isVideo: modelData.key === 2
                readonly property bool ok: isLink ? root.linkConnected
                      : isVideo ? root.videoStreaming : root.visionConnected
                readonly property string detail: isLink ? root.linkText
                      : isVideo ? root.videoText : (root.visionConnected ? "已连接" : "未接入")
                readonly property string addr: isLink ? root.linkAddress
                      : isVideo ? root.videoAddress : root.visionAddress

                RowLayout {
                    id: rowLayout
                    anchors.fill: parent
                    anchors.margins: Theme.spaceSM
                    spacing: Theme.spaceSM

                    Rectangle {
                        width: 9; height: 9; radius: 5
                        Layout.alignment: Qt.AlignVCenter
                        color: rowCard.ok ? Theme.success
                             : root.failedStep === modelData.key ? Theme.danger
                             : Theme.borderStrong
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            text: modelData.name + (rowCard.ok ? "" : " · 未接入")
                            font.pixelSize: Theme.fontBody
                            font.bold: true
                            color: Theme.textPrimary
                        }
                        Text {
                            Layout.fillWidth: true
                            text: rowCard.detail
                                   + (rowCard.addr !== ""
                                      ? "  ·  " + rowCard.addr : "")
                            font.pixelSize: Theme.fontCaption
                            color: Theme.textSecondary
                            elide: Text.ElideRight
                        }
                    }
                    ActionButton {
                        text: rowCard.ok ? "重连" : "连接"
                        implicitHeight: 26
                        font.pixelSize: Theme.fontCaption
                        baseColor: Theme.border
                        pressedColor: Theme.surfacePressed
                        enabled: root.step === 0
                        onClicked: {
                            root.failedStep = 0
                            if (modelData.key === 1) root.connectLinkRequested()
                            else if (modelData.key === 2) root.connectVideoRequested()
                            else root.connectVisionRequested()
                        }
                    }
                    ActionButton {
                        text: "设置"
                        implicitHeight: 26
                        font.pixelSize: Theme.fontCaption
                        baseColor: Theme.border
                        pressedColor: Theme.surfacePressed
                        onClicked: {
                            root.close()
                            root.settingsRequested(modelData.page)
                        }
                    }
                }
            }
        }

        Text {
            Layout.fillWidth: true
            text: "地址与协议仍在「系统设置 → 图传 / 数传链路」修改；本面板只聚合连接动作。"
            font.pixelSize: Theme.fontLabel
            color: Theme.textSoft
            wrapMode: Text.WordWrap
        }
    }
}
