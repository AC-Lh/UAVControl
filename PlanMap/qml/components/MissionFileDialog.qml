import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// ============ 航线文件对话框 ============
// 用 Controls 2 的 Dialog（纯 QML，走 Popup），而不是 QtQuick.Dialogs 的 FileDialog ——
// 后者在桌面上依赖 QtWidgets 与 QApplication，为了一个文件选择把 widgets 和
// QApplication 加回来不划算，也会撤销 Controls 2 迁移的清理。
// 改为"受管任务目录 + 按名存取"：对地面站来说，任务集中在可预期的目录、
// 按名字管理，比在文件系统里翻找更合适，也便于备份与交接。
//
// 2026-12-14 自 main.qml 拆出（main.qml 巨石拆分第二批）。边界：数据与
// 持久化仍归 main.qml（航线模型、当前飞机、草稿文件），本组件只做呈现与
// 对话框内交互；回调经 host 注入，不反引 main.qml 的 root id。
// missionFile（C++ 上下文属性）与 Theme/ThemeField/ActionButton 直接可用。
Dialog {
    id: missionFileDialog

    // main.qml 根对象：doSaveMission / doLoadMission / restoreDraft /
    // doSavePlan / doLoadPlan 与当前飞机上下文都在那里
    property var host: null
    // 航线目录列表（main.qml 里的 ListModel 是 id，跨组件不可见 → 显式注入）
    property var listModel: null
    // 触摸档热区（44px）；host 未注入时退回桌面档
    readonly property bool touchMode: host ? host.touchMode : false

    anchors.centerIn: parent
    modal: true
    padding: 16
    // 草稿可用性：hasDraft 是 Q_INVOKABLE（不建立绑定依赖），
    // 每次打开对话框时刷新一次，供「恢复上次编辑」按钮的 enabled
    property bool draftAvailable: false
    onOpened: draftAvailable = host
               ? missionFile.hasDraft(host.currentDroneKey) : false

    enter: PopupEnterTransition { }
    exit: PopupExitTransition { }

    background: Rectangle {
        color: Theme.surface
        radius: Theme.radiusCard
        border.width: 1
        border.color: Theme.borderStrong
    }

    ColumnLayout {
        implicitWidth: Math.min(360, (host ? host.width : 1280) - 100)
        spacing: Theme.spaceMD

        Text { text: "航线文件"; font.pixelSize: Theme.fontHeading; font.bold: true; color: Theme.textPrimary
               Layout.fillWidth: true }

        // 明确标出这条航线属于哪一架。每机一个任务，一旦操作员搞错对象，
        // 就会把 A 机的航线规划到 B 机上 —— 这是安全相关的信息，必须显著。
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacePill
            Rectangle {
                width: 10; height: 10; radius: 2
                color: host ? host.activeDroneColor : Theme.textSecondary
                border.width: 1; border.color: Theme.markerEdge
            }
            Text {
                text: "当前飞机 " + (host ? host.currentDroneLabel : "—")
                      + (host && host.activeDroneOnline ? "" : "（航线暂存于 unassigned）")
                font.pixelSize: Theme.fontBody; color: Theme.textPrimary
                Layout.fillWidth: true; elide: Text.ElideRight
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            Text { text: "名称"; font.pixelSize: Theme.fontBody; color: Theme.textSecondary }
            // ThemeField：统一表单词汇（含悬停边框态）
            ThemeField {
                id: missionNameField
                Layout.fillWidth: true
                placeholderText: "航线名称"
                text: "mission"
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ActionButton {
                text: "保存"
                implicitHeight: missionFileDialog.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                Layout.fillWidth: true
                // 主操作按钮：accentDeep 底 + 白字（对比 5.9），与次要按钮拉开层级
                baseColor: Theme.accentDeep; pressedColor: Theme.accent
                onClicked: host.doSaveMission()
            }
            ActionButton {
                text: "载入"
                implicitHeight: missionFileDialog.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                Layout.fillWidth: true
                baseColor: Theme.border
                onClicked: host.doLoadMission(missionNameField.text)
            }
        }

        // 草稿手动恢复（2026-11-13）：启动与切机都不再自动恢复航线
        //（地图保持干净现场），编辑内容仍按 2s 防抖自动落盘——
        // 入口收在这里，规划不丢。hasDraft 是 Q_INVOKABLE 不建立
        // 绑定依赖，打开对话框时刷新一次即可。
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ActionButton {
                text: "恢复上次编辑"
                implicitHeight: missionFileDialog.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                Layout.fillWidth: true
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                enabled: missionFileDialog.draftAvailable
                Accessible.name: "载入上次退出前自动保存的航线草稿"
                onClicked: {
                    host.restoreDraft()
                    missionFileDialog.close()
                }
            }
        }

        // QGC 互操作（P1 2026-11-04）：.plan 是 QGroundControl 的计划
        // 文件（JSON），用于双向对账。只支持简单任务项（航点/悬停/返航/
        // 降落/起飞），复杂任务项载入时跳过并在提示行报数量。
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceSM
            ActionButton {
                text: "存为 .plan"
                implicitHeight: missionFileDialog.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                Layout.fillWidth: true
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                Accessible.name: "存为 QGroundControl .plan 计划文件"
                onClicked: host.doSavePlan()
            }
            ActionButton {
                text: "载入 .plan"
                implicitHeight: missionFileDialog.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                Layout.fillWidth: true
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                Accessible.name: "载入 QGroundControl .plan 计划文件"
                onClicked: host.doLoadPlan(missionNameField.text)
            }
        }
        Text {
            Layout.fillWidth: true
            text: "QGC .plan 与上方 WPL 共用名称字段；同一航线两种格式各自存一份"
            font.pixelSize: Theme.fontCaption
            color: Theme.textSecondary
            wrapMode: Text.WordWrap
        }

        Text { text: "已有航线（单击载入）"; font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
               Layout.fillWidth: true }

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 110

            ListView {
                id: missionListView
                anchors.fill: parent
                clip: true
                model: missionFileDialog.listModel
                spacing: Theme.spaceTight
                delegate: Rectangle {
                    width: missionListView.width
                    // 触摸档行高 44px 热区（与航点表同规），鼠标档 22px
                    height: missionFileDialog.touchMode ? 44 : 22
                    radius: 2
                    // 键盘可达（C2/WCAG 2.1.1）：Tab 进入，回车/空格载入该航线
                    activeFocusOnTab: true
                    border.width: activeFocus ? 1 : 0
                    border.color: Theme.accent
                    Keys.onReturnPressed: host.doLoadMission(model.name)
                    Keys.onEnterPressed: host.doLoadMission(model.name)
                    Keys.onSpacePressed: host.doLoadMission(model.name)
                    color: rowHover.containsMouse ? Theme.selection : "transparent"
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: Theme.spaceXS
                        text: model.name
                        font.pixelSize: Theme.fontBody; color: Theme.textPrimary
                    }
                    MouseArea {
                        id: rowHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: host.doLoadMission(model.name)
                    }
                }
            }

            // 空态：放在 ListView 之后才叠在它上层
            Text {
                anchors.centerIn: parent
                visible: missionFileDialog.listModel
                         ? missionFileDialog.listModel.count === 0 : false
                text: "（目录下暂无航线 — 先保存当前航线，或从飞控下载）"
                font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
            }
        }

        // 提示行：成功与失败都走这里。
        // 旧的 geometryfilehandler 打开失败只返回 false，调用方无从知道原因 ——
        // 这里改成 C++ 侧带出可读消息，界面必有反馈。
        Text {
            Layout.fillWidth: true
            text: missionFile.lastMessage
            font.pixelSize: Theme.fontLabel
            color: missionFile.lastOk ? Theme.success : Theme.danger
            wrapMode: Text.WordWrap
        }

        Text {
            Layout.fillWidth: true
            text: "目录：" + (host ? missionFile.droneDir(host.currentDroneKey) : "")
            font.pixelSize: Theme.fontCaption
            color: Theme.textSecondary
            wrapMode: Text.WrapAnywhere
        }

        ActionButton {
            text: "关闭"
            implicitHeight: missionFileDialog.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
            Layout.fillWidth: true
            baseColor: Theme.border; pressedColor: Theme.surfacePressed
            onClicked: missionFileDialog.close()
        }
    }
}
