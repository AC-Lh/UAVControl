import QtQuick 2.12
import QtQuick.Layouts 1.12
import QtQuick.Controls 2.12

// 顶栏「安全检测」徽章（2026-11-27 用户决策）
//
// 起飞前检查从控制页迁到顶栏，以图标形态常驻（控制页只留飞行状态与操作，
// 不再被 10 个 chips 占掉半屏）。数据来源不变：main.qml 的 preflightChecks()
// 是唯一真相，经 checks/allRequiredOk/readyCount/healthText 注入本组件——
// 本组件不复制任何判据，只做呈现与弹出清单。
//
// 三档视觉（文字 + 图标双编码，不靠颜色单独表意）：
//   · 就绪       ✓ 安全检测 n/n   绿壳
//   · 未就绪     ⚠ 未就绪 N       红壳（必需项未过）
//   · 仅建议项   ! 建议 N         警示壳（必需项全过、非必需项有提示）
//   · 无数据     — 安全检测       中性壳（等待飞控心跳，不冒充"通过"）
//
// 点击/回车弹出完整清单（名称 + 就绪状态 + 未就绪原因 + 子系统摘要）；
// 顶栏属 HTCAPTION 拖动区，点击热区由 main.qml 的
// syncAlarmBarCaptionExclude 纳入右端豁免带。
Rectangle {
    id: root

    // ---- 注入（单一真相在 main.qml）----
    property var checks: []
    property bool allRequiredOk: false
    property int readyCount: 0
    // 传感器健康摘要（EKF2/罗盘/GPS 速读，原先挂在告警条右端）
    property string healthText: ""
    // 飞控心跳是否就绪：未就绪时徽章呈中性"—"，不把全红读成"飞机有问题"
    property bool dataReady: false

    readonly property int totalCount: checks.length
    readonly property int requiredFailCount: {
        var fails = 0
        for (var i = 0; i < checks.length; ++i)
            if (checks[i].required && !checks[i].ok) fails++
        return fails
    }
    readonly property int optionalFailCount: {
        var fails = 0
        for (var i = 0; i < checks.length; ++i)
            if (!checks[i].required && !checks[i].ok) fails++
        return fails
    }
    // 三态互斥：就绪 = 必需项与非必需项全过。旧实现 ready 只看必需项，
    // 与 advisory 同时为真，导致下面的配色/边框按 ready 先命中 success，
    // "仅建议项"的警示壳永远不可达（2026-12-09 逻辑审查）。
    readonly property bool ready: dataReady && requiredFailCount === 0
                                  && optionalFailCount === 0
    readonly property bool blocked: dataReady && requiredFailCount > 0
    readonly property bool advisory: dataReady && requiredFailCount === 0
                                       && optionalFailCount > 0

    // 展开完整检查清单（顶栏徽章点击 / 命令面板经 TopBar.openPreflightList() 转发）
    function openList() {
        preflightPopup.open()
    }

    // 未就绪项清单（悬停提示用）：名称 + 原因
    function failingText() {        var parts = []
        for (var i = 0; i < checks.length; ++i) {
            if (!checks[i].ok)
                parts.push(checks[i].name)
        }
        if (parts.length === 0)
            return ""
        return "未就绪：" + parts.join("、")
    }

    implicitWidth: chipRow.implicitWidth + Theme.spaceMD
    implicitHeight: 24
    radius: Theme.radiusControl
    color: blocked ? Theme.alarmSurface
         : ready ? Theme.successSurface
         : Theme.fieldBg
    border.width: 1
    border.color: blocked ? Theme.alarmBorder
                : ready ? Theme.success
                : advisory ? Theme.warning
                : (hoverHandler.hovered ? Theme.borderStrong : Theme.border)

    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: !dataReady ? "安全检测：等待飞控心跳"
                   : blocked ? "安全检测未就绪 " + requiredFailCount + " 项，点击查看清单"
                   : advisory ? "安全检测必需项已就绪，建议 " + optionalFailCount + " 项，点击查看清单"
                   : "安全检测就绪，点击查看起飞前检查清单"
    Accessible.onPressAction: root.togglePopup()
    Keys.onReturnPressed: root.togglePopup()
    Keys.onEnterPressed: root.togglePopup()
    Keys.onSpacePressed: root.togglePopup()

    function togglePopup() {
        if (preflightPopup.opened)
            preflightPopup.close()
        else
            preflightPopup.open()
    }

    HoverHandler { id: hoverHandler }

    ToolTip.visible: hoverHandler.hovered && !preflightPopup.opened
    ToolTip.delay: 400
    ToolTip.text: !dataReady ? "等待飞控心跳后判定起飞前检查"
                : blocked ? root.failingText()
                : advisory ? "必需项全部就绪，存在非阻塞建议"
                : "起飞前检查全部通过"

    RowLayout {
        id: chipRow
        anchors.centerIn: parent
        spacing: Theme.spaceXS

        // 状态字形（✓/⚠/!/—）：与文字双重编码
        Text {
            text: !root.dataReady ? "—"
                : root.blocked ? "⚠"
                : root.advisory ? "!"
                : "✓"
            font.pixelSize: Theme.fontLabel
            font.bold: true
            color: root.blocked ? Theme.danger
                 : root.ready ? Theme.success
                 : root.advisory ? Theme.warning
                 : Theme.textSecondary
        }
        Text {
            text: "安全检测"
            font.pixelSize: Theme.fontCaption
            color: Theme.textSecondary
        }
        Text {
            // 数字读数走等宽，随主题/字号档缩放
            text: !root.dataReady ? "—"
                : root.blocked ? "未就绪 " + root.requiredFailCount
                : root.advisory ? "建议 " + root.optionalFailCount
                : root.readyCount + "/" + root.totalCount
            font.pixelSize: Theme.fontCaption
            font.family: Theme.fontFamilyMono
            font.bold: true
            color: root.blocked ? Theme.alarmText
                 : root.ready ? Theme.success
                 : root.advisory ? Theme.warning
                 : Theme.textSecondary
        }
    }

    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: preflightPopup.opened ? preflightPopup.close()
                                         : preflightPopup.open()
    }

    // ---- 完整清单弹层 ----
    Popup {
        id: preflightPopup
        // 顶栏右端附近：向右对齐到徽章，避免超出窗口
        x: root.width - width
        y: root.height + 4
        width: Math.round(360 * Theme.screenScale)
        // 显式高度：高度只由条目数推算，不绑定内容 implicitHeight
        //（Dialog/Popup 高度与含 wrap 文本的 contentItem 会成绑定环）
        height: Math.min(Math.round(440 * Theme.screenScale),
                         Math.round(96 * Theme.screenScale)
                         + root.checks.length * Math.round(34 * Theme.screenScale))
        padding: Theme.spaceMD
        modal: false
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        enter: PopupEnterTransition { }
        exit: PopupExitTransition { }

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusControl
            border.width: 1
            border.color: Theme.borderStrong
        }

        contentItem: ColumnLayout {
            spacing: Theme.spacePill

            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: "起飞前检查"
                    font.pixelSize: Theme.fontEmphasis
                    font.bold: true
                    color: Theme.textPrimary
                    Layout.fillWidth: true
                }
                Text {
                    text: !root.dataReady ? "等待飞控数据"
                        : root.blocked ? "未就绪 " + root.requiredFailCount + " 项"
                        : root.advisory ? "建议 " + root.optionalFailCount + " 项"
                        : "全部就绪"
                    font.pixelSize: Theme.fontCaption
                    font.bold: true
                    color: root.blocked ? Theme.danger
                         : root.ready ? Theme.success
                         : root.advisory ? Theme.warning
                         : Theme.textSecondary
                }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Theme.border }

            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: checkCol.height
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                Column {
                    id: checkCol
                    width: parent.width
                    spacing: Theme.spacePill

                    Repeater {
                        model: root.checks
                        delegate: Column {
                            width: checkCol.width
                            spacing: 2

                            RowLayout {
                                width: parent.width
                                spacing: Theme.spaceSM

                                Rectangle {
                                    width: 6; height: 6; radius: 3
                                    Layout.alignment: Qt.AlignVCenter
                                    color: modelData.ok ? Theme.success
                                         : (modelData.required ? Theme.danger
                                                               : Theme.warning)
                                }
                                Text {
                                    text: modelData.name
                                    font.pixelSize: Theme.fontBody
                                    font.bold: modelData.required
                                    color: modelData.ok ? Theme.textPrimary : Theme.alarmText
                                    Layout.preferredWidth: Math.round(88 * Theme.screenScale)
                                    elide: Text.ElideRight
                                }
                                Text {
                                    text: modelData.ok ? "就绪"
                                        : (modelData.required ? "未就绪" : "建议")
                                    font.pixelSize: Theme.fontCaption
                                    color: modelData.ok ? Theme.success
                                         : (modelData.required ? Theme.danger
                                                               : Theme.warning)
                                    Layout.fillWidth: true
                                }
                            }
                            // 未就绪原因：只在对失败项展示（就绪项不产生噪音）
                            Text {
                                visible: !modelData.ok && modelData.hint !== ""
                                width: parent.width
                                leftPadding: 14
                                text: modelData.hint
                                font.pixelSize: Theme.fontCaption
                                color: Theme.textSecondary
                                wrapMode: Text.WordWrap
                            }
                        }
                    }

                    Rectangle {
                        width: parent.width
                        height: 1
                        color: Theme.border
                    }
                    Text {
                        width: parent.width
                        text: root.healthText
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.textSecondary
                        wrapMode: Text.WordWrap
                    }
                }
            }
        }
    }
}
