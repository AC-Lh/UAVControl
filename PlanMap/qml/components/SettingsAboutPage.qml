import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 设置页「关于」分类：版本/诊断与快捷键两个子页。
// missionFile / tileDownloader 为 context property（与主界面同一实例）。
Item {
    id: root
    property var rerunOnboarding: null
    property var exportDiagnostics: null
    property int viewIndex: 0
    readonly property var searchPage: viewIndex === 1 ? shortcutPage : aboutFlick

    ColumnLayout {
        anchors.fill: parent
        spacing: Theme.spaceSM

        ThemeSegmented {
            id: aboutViewSwitch
            model: [
                { label: "关于与诊断", value: 0 },
                { label: "快捷键", value: 1 }
            ]
            currentValue: root.viewIndex
            onActivated: root.viewIndex = value
        }

        StackLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: root.viewIndex

            Flickable {
                id: aboutFlick
                clip: true
                contentWidth: width
                contentHeight: aboutCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: aboutCol
                    width: parent.width
                    spacing: Theme.spaceXL

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM
                        Text {
                            text: "UAV Mission Planner"
                            font.pixelSize: Theme.fontHeading; font.bold: true
                            color: Theme.textPrimary
                        }
                        Text {
                            text: "Qt 5.12 · MAVLink v2 · FFmpeg"
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM
                        Text {
                            text: "接入与诊断"
                            font.pixelSize: Theme.fontHeading; font.bold: true
                            color: Theme.textPrimary
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            ActionButton {
                                font.bold: false
                                text: "重新运行首次接入向导"
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(180 * Theme.screenScale)
                                baseColor: Theme.surfaceRaised
                                pressedColor: Theme.surfacePressed
                                enabled: root.rerunOnboarding !== null
                                onClicked: if (root.rerunOnboarding) root.rerunOnboarding()
                            }
                            ActionButton {
                                font.bold: false
                                text: "导出诊断包"
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(120 * Theme.screenScale)
                                baseColor: Theme.accentDeep
                                pressedColor: Theme.accent
                                enabled: root.exportDiagnostics !== null
                                onClicked: if (root.exportDiagnostics) root.exportDiagnostics()
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "诊断包不含坐标、图像与设备凭据。"
                            font.pixelSize: Theme.fontLabel
                            color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM
                        Text {
                            text: "数据目录"
                            font.pixelSize: Theme.fontHeading; font.bold: true
                            color: Theme.textPrimary
                        }
                        TextEdit {
                            text: "任务存档：" + missionFile.missionsRoot()
                            readOnly: true
                            selectByMouse: true
                            font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                            color: Theme.textSecondary
                            wrapMode: TextEdit.WrapAnywhere
                            Layout.fillWidth: true
                        }
                        TextEdit {
                            text: "瓦片缓存：" + tileDownloader.cacheDirectory
                            readOnly: true
                            selectByMouse: true
                            font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                            color: Theme.textSecondary
                            wrapMode: TextEdit.WrapAnywhere
                            Layout.fillWidth: true
                        }
                    }
                }
            }

            SettingsShortcutPage {
                id: shortcutPage
            }
        }
    }
}
