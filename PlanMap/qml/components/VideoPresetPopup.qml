import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// G1 图传预设快切弹层（选中即连接）：纯动作入口，不是配置层——
// 地址/预设的增删改仍在「系统设置 → 图传」。
// 2026-12-14 自 main.qml 拆出（巨石拆分第四批）：预设数据
//（videoPresetsByMru / videoPresetName）与切换入口（switchVideoPreset）
// 仍归 main.qml；appSettings 是 main.qml 的 id（跨组件不可见），
//「上次使用」回放地址经 lastUrl 注入。
// MI-03：键盘导航（↑↓ 选项、Enter 执行、Esc 关闭），打开时高亮当前预设行。
Popup {
    id: videoPresetPopup

    // main.qml 根对象：videoPresetsByMru / videoPresetName /
    // switchVideoPreset / lastUsedPresetName / touchMode / uiScale
    property var host: null
    // 「上次使用」行要回放的地址（appSettings.videoLastUrl）
    property string lastUrl: ""

    readonly property string currentName: host ? host.videoPresetName() : ""
    readonly property bool touchMode: host ? host.touchMode : false
    readonly property var presetList: host ? host.videoPresetsByMru() : []

    property int highlightIndex: -1
    y: parent.height + 4
    width: Math.round(280 * (host ? host.uiScale : 1.0))
    focus: true
    function indexOfCurrent() {
        for (var i = 0; i < presetList.length; ++i) {
            if (presetList[i] && presetList[i].name === videoPresetPopup.currentName)
                return i
        }
        return presetList.length > 0 ? 0 : -1
    }
    function activate(i) {
        if (i < 0 || i >= presetList.length) return
        var url = presetList[i].url
        close()
        if (host) host.switchVideoPreset(url)
    }
    onOpened: {
        highlightIndex = indexOfCurrent()
        // Keys 只能挂在 Item 上：Popup 不是 Item，直接声明
        // Keys.on* 会报 "Could not attach Keys property"
        // 且键盘导航整段失效——焦点交给内容列。
        videoPresetList.forceActiveFocus()
    }
    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }
    transformOrigin: Item.Top
    padding: Theme.spaceSM
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusControl
        border.width: 1
        border.color: Theme.borderStrong
    }
    Column {
        id: videoPresetList
        width: parent.width
        spacing: Theme.spacePill
        // MI-03 键盘导航：Keys 必须挂在 Item 上（Popup 不是
        // Item）；焦点由 onOpened 显式交给本列。
        focus: true
        Keys.onUpPressed: videoPresetPopup.highlightIndex =
            Math.max(0, videoPresetPopup.highlightIndex - 1)
        Keys.onDownPressed: videoPresetPopup.highlightIndex =
            Math.min(videoPresetPopup.presetList.length - 1,
                     videoPresetPopup.highlightIndex + 1)
        Keys.onReturnPressed:
            videoPresetPopup.activate(videoPresetPopup.highlightIndex)
        Keys.onEnterPressed:
            videoPresetPopup.activate(videoPresetPopup.highlightIndex)
        Text {
            text: "图传预设（选中即连接）"
            font.pixelSize: Theme.fontCaption
            color: Theme.textSecondary
            width: parent.width
        }
        // UX-EF-04：“上次使用”固定置顶一行（可解析到预设名时才显示）
        Item {
            visible: host ? host.lastUsedPresetName() !== "" : false
            width: videoPresetList.width
            height: videoPresetPopup.touchMode ? 44 : 28
            Rectangle {
                anchors.fill: parent
                radius: Theme.radiusControl
                color: Theme.surfaceRaised
                border.width: 1
                border.color: Theme.border
            }
            Text {
                anchors.left: parent.left
                anchors.leftMargin: Theme.spaceSM
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - Theme.spaceSM * 2
                text: "上次使用 · " + (host ? host.lastUsedPresetName() : "")
                elide: Text.ElideRight
                font.pixelSize: Theme.fontBody
                color: Theme.accent
            }
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    videoPresetPopup.close()
                    if (host) host.switchVideoPreset(videoPresetPopup.lastUrl)
                }
            }
        }
        Repeater {
            model: videoPresetPopup.presetList
            Item {
                width: videoPresetList.width
                // 触摸档行高 44（MI-03）：命中面积 +57%
                height: videoPresetPopup.touchMode ? 44 : 28
                Rectangle {
                    anchors.fill: parent
                    radius: Theme.radiusControl
                    color: (videoPresetRowArea.containsMouse
                            || index === videoPresetPopup.highlightIndex)
                           ? Theme.surfacePressed
                           : (modelData.name === videoPresetPopup.currentName
                              ? Theme.surfaceRaised : "transparent")
                }
                Text {
                    id: videoPresetNameText
                    anchors.left: parent.left
                    anchors.leftMargin: Theme.spaceSM
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(implicitWidth,
                                    videoPresetList.width * 0.38)
                    text: modelData.name
                    elide: Text.ElideRight
                    font.pixelSize: Theme.fontBody
                    color: modelData.name === videoPresetPopup.currentName
                           ? Theme.accent : Theme.textPrimary
                }
                // 协议标签（2026-12-28）：颜色之外的类型通道，扫视即可
                // 分清 SRT/RTSP/UDP，不必读完整地址
                Rectangle {
                    id: videoPresetSchemeTag
                    anchors.left: videoPresetNameText.right
                    anchors.leftMargin: Theme.spaceSM
                    anchors.verticalCenter: parent.verticalCenter
                    visible: presetSchemeText.text !== ""
                    implicitWidth: presetSchemeText.implicitWidth + Theme.spaceSM
                    implicitHeight: Math.round(16 * Theme.screenScale)
                    radius: Theme.radiusChip
                    color: Theme.surfaceRaised
                    border.width: 1
                    border.color: Theme.border
                    Text {
                        id: presetSchemeText
                        anchors.centerIn: parent
                        text: {
                            var u = String((modelData && modelData.url)
                                           || "").toLowerCase()
                            if (u.indexOf("srt://") === 0) return "SRT"
                            if (u.indexOf("rtsp://") === 0) return "RTSP"
                            if (u.indexOf("udp://") === 0) return "UDP"
                            return ""
                        }
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                    }
                }
                Text {
                    anchors.left: videoPresetSchemeTag.visible
                                  ? videoPresetSchemeTag.right
                                  : videoPresetNameText.right
                    anchors.leftMargin: Theme.spaceSM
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
                    id: videoPresetRowArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onContainsMouseChanged: if (containsMouse)
                        videoPresetPopup.highlightIndex = index
                    onClicked: videoPresetPopup.activate(index)
                }
            }
        }
    }
}
