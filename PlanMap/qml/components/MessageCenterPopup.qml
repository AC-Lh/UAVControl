import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 消息中心下拉面板（S-43 拆分）：从 main.qml 抽出的顶栏下拉层。
//
// 职责边界：只做"展示 + 本地过滤 + 空态"，数据单一真相仍在地面站根对象——
//   msgModel   事件流（ListModel，告警/STATUSTEXT/命令结果同源，上限 100）
//   filterKey  过滤档（all/alarm/statustext/command）
// 清空与过滤档变更经信号回传，由 main.qml 改根属性（跨组件不写对方状态）。
// 面板关闭期间不重建展示行；onOpened 由实例化处调用 refresh()（S-32 语义保留）。
Popup {
    id: root

    property var msgModel: null
    property string filterKey: "all"
    // UX-EF-08：本次飞行起点（epoch ms，0 = 无会话）；开启 sessionOnly 后
    // 只显示该时刻之后的消息（与 kind 过滤是 AND 关系）。
    property double sessionStartMs: 0
    property bool sessionOnly: false
    // 4K/触摸档控件宽度缩放（与主界面同一 uiScale 来源）
    property real uiScaleValue: 1
    property color accent: Theme.accent

    signal filterRequested(string key)
    signal clearRequested()

    // 过滤后的展示行（快照：ListModel get(i) 不建立绑定依赖）
    property var rows: []

    function levelColor(level) {
        return level === "fatal" ? Theme.danger
             : level === "warn" ? Theme.warning
             : Theme.textSecondary
    }

    function messageKindLabel(kind) {
        return kind === "alarm" ? "告警"
             : kind === "statustext" ? "飞控"
             : kind === "command" ? "操作"
             : "系统"
    }

    function refresh() {
        var out = []
        if (msgModel) {
            for (var i = 0; i < msgModel.count; ++i) {
                var m = msgModel.get(i)
                if (filterKey !== "all" && m.kind !== filterKey)
                    continue
                if (sessionOnly && sessionStartMs > 0
                        && (m.tMs === undefined || m.tMs < sessionStartMs))
                    continue
                out.push({
                    text: m.text,
                    time: m.time,
                    tMs: m.tMs,
                    level: m.level,
                    kind: m.kind,
                    resolved: m.resolved
                })
            }
        }
        rows = out
    }

    onFilterKeyChanged: if (opened) refresh()
    onSessionOnlyChanged: if (opened) refresh()
    onSessionStartMsChanged: if (opened && sessionOnly) refresh()
    // 打开期间新消息实时刷新；关闭时只累计，打开时 refresh() 一次性同步
    Connections {
        target: root.msgModel
        ignoreUnknownSignals: true
        onCountChanged: if (root.opened) root.refresh()
    }

    width: Math.round(420 * uiScaleValue)
    height: Math.round(460 * uiScaleValue)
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
            spacing: Theme.spacePill
            Text {
                text: "消息中心"
                font.pixelSize: Theme.fontEmphasis
                font.bold: true
                color: Theme.textPrimary
                Layout.fillWidth: true
            }
            Text {
                text: (msgModel ? msgModel.count : 0) + " 条"
                font.pixelSize: Theme.fontCaption
                font.family: Theme.fontFamilyMono
                color: Theme.textSecondary
            }
            ActionButton {
                text: "清空"
                implicitHeight: 24
                font.pixelSize: Theme.fontCaption
                Layout.preferredWidth: Math.round(52 * uiScaleValue)
                enabled: msgModel && msgModel.count > 0
                baseColor: Theme.border
                pressedColor: Theme.surfacePressed
                Accessible.name: "清空全部消息记录"
                onClicked: root.clearRequested()
            }
        }

        // 过滤档：全部 / 告警 / 飞控 / 操作（kind 单一判据）
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceXS
            Repeater {
                model: [["all", "全部"], ["alarm", "告警"],
                        ["statustext", "飞控"], ["command", "操作"]]
                delegate: ActionButton {
                    text: modelData[1]
                    implicitHeight: 22
                    font.pixelSize: Theme.fontCaption
                    Layout.fillWidth: true
                    readonly property bool isCurrent:
                        root.filterKey === modelData[0]
                    baseColor: isCurrent ? root.accent : Theme.border
                    pressedColor: isCurrent ? Theme.accentBright
                                            : Theme.surfacePressed
                    Accessible.name: "筛选" + modelData[1] + "消息"
                    onClicked: root.filterRequested(modelData[0])
                }
            }
            // UX-EF-08：本次飞行（解锁→上锁）时间过滤，与 kind 过滤取交集
            ActionButton {
                visible: root.sessionStartMs > 0
                text: root.sessionOnly ? "本次 ✓" : "本次"
                implicitHeight: 22
                font.pixelSize: Theme.fontCaption
                Layout.fillWidth: true
                baseColor: root.sessionOnly ? root.accent : Theme.border
                pressedColor: root.sessionOnly ? Theme.accentBright
                                               : Theme.surfacePressed
                Accessible.name: "只看本次飞行消息"
                onClicked: root.sessionOnly = !root.sessionOnly
            }
        }

        Rectangle {
            Layout.fillWidth: true
            height: 1
            color: Theme.border
        }

        ListView {
            // ListView 虚拟化（S-32）：原 Column+Repeater 会为最多 100 条
            // 全部实例化委托，且每次消息都重建
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.rows.length > 0
            clip: true
            model: root.rows
            spacing: Theme.spacePill
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { }

            delegate: RowLayout {
                width: ListView.view ? ListView.view.width : 0
                spacing: Theme.spaceXS

                Rectangle {
                    width: 6; height: 6; radius: 3
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: 5
                    color: root.levelColor(modelData.level)
                }
                Text {
                    text: modelData.time
                    font.pixelSize: Theme.fontCaption
                    font.family: Theme.fontFamilyMono
                    color: Theme.textSecondary
                    Layout.alignment: Qt.AlignTop
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Text {
                        Layout.fillWidth: true
                        // 飞控原文/告警文本：PlainText 防富文本伪造
                        text: modelData.text
                        textFormat: Text.PlainText
                        font.pixelSize: Theme.fontBody
                        color: modelData.resolved
                               ? Theme.success
                               : (modelData.level === "info"
                                  ? Theme.textSecondary
                                  : Theme.textPrimary)
                        wrapMode: Text.WordWrap
                    }
                    Text {
                        // 类型角标（告警本身已语义自明，不再标注）
                        visible: modelData.kind !== "alarm"
                        text: root.messageKindLabel(modelData.kind)
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSoft
                    }
                }
            }
        }

        Text {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.rows.length === 0
            text: "暂无消息 — 告警、飞控消息与操作结果会按时间出现在这里"
            font.pixelSize: Theme.fontBody
            color: Theme.textSecondary
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            topPadding: Theme.spaceLG
        }
    }
}
