import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Controls.Material 2.12
import QtQuick.Layouts 1.12

// PlanMapRecorder 主界面（2026-12-22）
//
// 三块，从上到下 = 现场使用顺序：
//   1. 记录配置：草稿图里的那张表（项目 / 本地IP / 记录组播:端口 /
//      目的组播:端口 / 帧头），可增删行，改动即时落盘；
//   2. 运行状态：每路收包数、速率、当前 bin 文件、大小、帧头命中/异常；
//   3. 回放：选项目 + 选文件 + 倍速，按原始时间戳重发到目的组播。
//
// 颜色只用局部常量，不引入地面站的 Theme（独立程序，互不依赖）。
ApplicationWindow {
    id: root

    readonly property color bgDeep: "#0f1319"
    readonly property color surface: "#161c24"
    readonly property color surfaceRaised: "#1d2530"
    readonly property color lineColor: "#2a3441"
    readonly property color textPrimary: "#e6edf3"
    readonly property color textSoft: "#9aa7b4"
    readonly property color accent: "#4d9fff"
    readonly property color danger: "#e5534b"
    readonly property color okColor: "#3fb950"

    // 配置表列宽（表头与行共用，改一处即可对齐）
    readonly property int colName: 120
    readonly property int colKind: 58
    readonly property int colIp: 118
    readonly property int colGroup: 148
    readonly property int colPort: 66
    readonly property int colHeader: 76
    readonly property int colDel: 52
    readonly property int rowGap: 8

    property string notice: ""

    width: 1320
    height: 900
    minimumWidth: 1100
    minimumHeight: 760
    visible: true
    title: "PlanMapRecorder · 链路记录与回放"
    color: bgDeep

    Material.theme: Material.Dark
    Material.accent: accent
    Material.primary: surfaceRaised

    // 引擎提示统一进底部提示行（带时间，便于现场回溯）
    Connections {
        target: recorder
        onMessage: root.notice = Qt.formatTime(new Date(), "hh:mm:ss") + "  " + text
    }
    Connections {
        target: replay
        onMessage: root.notice = Qt.formatTime(new Date(), "hh:mm:ss") + "  " + text
    }

    // ---------------- 回放下拉的数据源 ----------------
    ListModel { id: fileModel }

    function refreshReplayFiles() {
        fileModel.clear()
        fileModel.append({ "name": "全部文件", "isAll": true })
        var name = itemCombo.currentText
        if (name) {
            var files = recorder.listFiles(name)
            for (var i = 0; i < files.length; ++i) {
                fileModel.append({ "name": files[i].name,
                                   "isAll": false,
                                   "sizeText": files[i].sizeText })
            }
        }
        fileCombo.currentIndex = 0
    }

    function currentItem() {
        // items 是 Q_PROPERTY（数组），不是函数——写成 recorder.items() 会
        // 报 "Property 'items' ... is not a function"
        var items = recorder.items
        for (var i = 0; i < items.length; ++i) {
            if (items[i].name === itemCombo.currentText)
                return items[i]
        }
        return null
    }

    function startReplay() {
        var it = currentItem()
        if (!it) {
            notice = "未找到该项目"
            return
        }
        if (!it.dstGroup || it.dstPort <= 0) {
            notice = "「" + it.name + "」没有配置目的组播地址/端口，无法回放"
            return
        }
        var chosen = []
        if (fileCombo.currentIndex <= 0) {
            for (var k = 0; k < fileModel.count; ++k) {
                if (!fileModel.get(k).isAll)
                    chosen.push(fileModel.get(k).name)
            }
        } else {
            chosen.push(fileModel.get(fileCombo.currentIndex).name)
        }
        if (chosen.length === 0) {
            notice = "「" + it.name + "」还没有记录文件"
            return
        }
        var speed = parseFloat(speedCombo.currentText)
        replay.start(it.name, chosen, it.dstGroup, it.dstPort, it.localIp,
                     isNaN(speed) ? 1.0 : speed)
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 14
        spacing: 10

        // ---------------- 顶栏 ----------------
        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            Text {
                text: "链路记录与回放"
                color: textPrimary
                font.pixelSize: 19
                font.bold: true
            }
            Text {
                Layout.fillWidth: true
                text: recorder.summaryText
                color: recorder.recording ? okColor : textSoft
                font.pixelSize: 13
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
            Button {
                text: "打开记录目录"
                onClicked: recorder.openRecordsFolder()
            }
            Button {
                text: "重载配置"
                enabled: !recorder.recording
                onClicked: {
                    recorder.reloadConfig()
                    refreshReplayFiles()
                }
            }
            Button {
                text: "开始记录"
                highlighted: true
                enabled: !recorder.recording
                onClicked: {
                    recorder.startRecording()
                    refreshReplayFiles()
                }
            }
            Button {
                text: "停止记录"
                enabled: recorder.recording
                Material.background: danger
                Material.foreground: "#ffffff"
                onClicked: {
                    recorder.stopRecording()
                    refreshReplayFiles()
                }
            }
        }

        // ---------------- 配置表 ----------------
        Rectangle {
            Layout.fillWidth: true
            // 至少容下 3 行（默认三条）+ 表头 + 按钮；行数更多时表内滚动
            Layout.preferredHeight: Math.max(330, configColumn.implicitHeight + 20)
            color: surface
            radius: 6
            border.width: 1
            border.color: lineColor

            ColumnLayout {
                id: configColumn
                anchors.fill: parent
                anchors.margins: 10
                spacing: 6

                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        text: "记录配置"
                        color: textPrimary
                        font.pixelSize: 15
                        font.bold: true
                    }
                    Text {
                        Layout.fillWidth: true
                        text: "本地IP 留空 = 任意网卡；目的组播留空 = 只记录不转发；帧头可填 无"
                        color: textSoft
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }
                }

                // 表头
                Row {
                    spacing: rowGap
                    Text { width: colName; text: "项目"; color: textSoft; font.pixelSize: 12 }
                    Text { width: colKind; text: "类型"; color: textSoft; font.pixelSize: 12 }
                    Text { width: colIp; text: "本地IP"; color: textSoft; font.pixelSize: 12 }
                    Text { width: colGroup; text: "记录组播地址"; color: textSoft; font.pixelSize: 12 }
                    Text { width: colPort; text: "端口"; color: textSoft; font.pixelSize: 12 }
                    Text { width: colGroup; text: "目的组播地址"; color: textSoft; font.pixelSize: 12 }
                    Text { width: colPort; text: "端口"; color: textSoft; font.pixelSize: 12 }
                    Text { width: colHeader; text: "帧头"; color: textSoft; font.pixelSize: 12 }
                }

                ListView {
                    id: configList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    model: recorder.items
                    spacing: 4
                    ScrollBar.vertical: ScrollBar { }

                    delegate: Row {
                        spacing: rowGap
                        // 记录中禁止改结构，但字段仍可改（只影响下次启动）
                        TextField {
                            width: colName
                            text: modelData.name
                            selectByMouse: true
                            onEditingFinished: recorder.setItemField(index, "name", text)
                        }
                        Text {
                            width: colKind
                            height: 40
                            text: modelData.kindText
                            color: textSoft
                            font.pixelSize: 13
                            verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignHCenter
                        }
                        TextField {
                            width: colIp
                            text: modelData.localIp
                            placeholderText: "任意"
                            selectByMouse: true
                            onEditingFinished: recorder.setItemField(index, "localIp", text)
                        }
                        TextField {
                            width: colGroup
                            text: modelData.recGroup
                            placeholderText: "239.x.x.x"
                            selectByMouse: true
                            onEditingFinished: recorder.setItemField(index, "recGroup", text)
                        }
                        TextField {
                            width: colPort
                            text: modelData.recPort > 0 ? String(modelData.recPort) : ""
                            placeholderText: "端口"
                            selectByMouse: true
                            inputMethodHints: Qt.ImhDigitsOnly
                            validator: IntValidator { bottom: 0; top: 65535 }
                            onEditingFinished: recorder.setItemField(index, "recPort",
                                                                    parseInt(text) || 0)
                        }
                        TextField {
                            width: colGroup
                            text: modelData.dstGroup
                            placeholderText: "不转发留空"
                            selectByMouse: true
                            onEditingFinished: recorder.setItemField(index, "dstGroup", text)
                        }
                        TextField {
                            width: colPort
                            text: modelData.dstPort > 0 ? String(modelData.dstPort) : ""
                            placeholderText: "端口"
                            selectByMouse: true
                            inputMethodHints: Qt.ImhDigitsOnly
                            validator: IntValidator { bottom: 0; top: 65535 }
                            onEditingFinished: recorder.setItemField(index, "dstPort",
                                                                    parseInt(text) || 0)
                        }
                        TextField {
                            width: colHeader
                            text: modelData.header
                            placeholderText: "无"
                            selectByMouse: true
                            onEditingFinished: recorder.setItemField(index, "header", text)
                        }
                        Button {
                            width: colDel
                            height: 40
                            text: "删"
                            enabled: !recorder.recording
                            onClicked: recorder.removeItem(index)
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Button {
                        text: "+ 视频"
                        enabled: !recorder.recording
                        onClicked: recorder.addItem("video")
                    }
                    Button {
                        text: "+ 下行"
                        enabled: !recorder.recording
                        onClicked: recorder.addItem("down")
                    }
                    Button {
                        text: "+ 上行"
                        enabled: !recorder.recording
                        onClicked: recorder.addItem("up")
                    }
                    Item { Layout.fillWidth: true }
                    Text {
                        text: recorder.configPath
                        color: textSoft
                        font.pixelSize: 11
                        elide: Text.ElideMiddle
                        Layout.maximumWidth: 520
                    }
                }
            }
        }

        // ---------------- 运行状态 ----------------
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 150
            color: surface
            radius: 6
            border.width: 1
            border.color: lineColor

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 10
                spacing: 6

                Text {
                    text: "运行状态"
                    color: textPrimary
                    font.pixelSize: 15
                    font.bold: true
                }

                Row {
                    spacing: rowGap
                    Text { width: colName; text: "项目"; color: textSoft; font.pixelSize: 12 }
                    Text { width: 180; text: "状态"; color: textSoft; font.pixelSize: 12 }
                    Text { width: 84; text: "包数"; color: textSoft; font.pixelSize: 12 }
                    Text { width: 96; text: "速率"; color: textSoft; font.pixelSize: 12 }
                    Text { width: 240; text: "当前文件"; color: textSoft; font.pixelSize: 12 }
                    Text { width: 84; text: "已写"; color: textSoft; font.pixelSize: 12 }
                    Text { width: 76; text: "帧头命中"; color: textSoft; font.pixelSize: 12 }
                    Text { width: 66; text: "异常帧"; color: textSoft; font.pixelSize: 12 }
                }

                ListView {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    model: recorder.rows
                    spacing: 2
                    ScrollBar.vertical: ScrollBar { }

                    delegate: Row {
                        spacing: rowGap
                        Text {
                            width: colName
                            text: modelData.name
                            color: textPrimary
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                        Text {
                            width: 180
                            text: modelData.state
                            color: modelData.active ? okColor
                                   : (modelData.error ? danger : textSoft)
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                        Text {
                            width: 84
                            text: String(modelData.packets)
                            color: textPrimary
                            font.pixelSize: 12
                            font.family: "Consolas"
                        }
                        Text {
                            width: 96
                            text: modelData.rateText
                            color: textSoft
                            font.pixelSize: 12
                            font.family: "Consolas"
                        }
                        Text {
                            width: 240
                            text: modelData.file
                            color: textSoft
                            font.pixelSize: 12
                            elide: Text.ElideMiddle
                        }
                        Text {
                            width: 84
                            text: modelData.sizeText
                            color: textSoft
                            font.pixelSize: 12
                            font.family: "Consolas"
                        }
                        Text {
                            width: 76
                            text: String(modelData.hits)
                            color: textSoft
                            font.pixelSize: 12
                            font.family: "Consolas"
                        }
                        Text {
                            width: 66
                            text: String(modelData.bad)
                            color: modelData.bad > 0 ? danger : textSoft
                            font.pixelSize: 12
                            font.family: "Consolas"
                        }
                    }
                }
            }
        }

        // ---------------- 回放 ----------------
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 150
            color: surface
            radius: 6
            border.width: 1
            border.color: lineColor

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 10
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10

                    Text {
                        text: "回放"
                        color: textPrimary
                        font.pixelSize: 15
                        font.bold: true
                    }
                    Text {
                        text: "项目"
                        color: textSoft
                        font.pixelSize: 12
                    }
                    ComboBox {
                        id: itemCombo
                        Layout.preferredWidth: 170
                        model: recorder.itemNames()
                        onCurrentIndexChanged: refreshReplayFiles()
                    }
                    Text {
                        text: "文件"
                        color: textSoft
                        font.pixelSize: 12
                    }
                    ComboBox {
                        id: fileCombo
                        Layout.preferredWidth: 250
                        textRole: "name"
                        model: fileModel
                    }
                    Text {
                        text: "倍速"
                        color: textSoft
                        font.pixelSize: 12
                    }
                    ComboBox {
                        id: speedCombo
                        Layout.preferredWidth: 90
                        model: ["0.5", "1", "2", "4"]
                        currentIndex: 1
                    }
                    Button {
                        text: "刷新文件"
                        onClicked: refreshReplayFiles()
                    }
                    Item { Layout.fillWidth: true }
                    Button {
                        text: "开始回放"
                        highlighted: true
                        enabled: !replay.playing
                        onClicked: startReplay()
                    }
                    Button {
                        text: "停止"
                        enabled: replay.playing
                        Material.background: danger
                        Material.foreground: "#ffffff"
                        onClicked: replay.stop()
                    }
                }

                ProgressBar {
                    Layout.fillWidth: true
                    from: 0
                    to: 1
                    value: replay.progress / 1000.0
                }

                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        Layout.fillWidth: true
                        text: replay.statusText
                               + (replay.currentFile ? "  ·  " + replay.currentFile : "")
                        color: replay.playing ? okColor : textSoft
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }
                    Text {
                        text: "回放发往每行配置的「目的组播地址/端口」，视频同样按二进制原样重发"
                        color: textSoft
                        font.pixelSize: 11
                    }
                }
            }
        }

        // ---------------- 提示行 ----------------
        Text {
            Layout.fillWidth: true
            text: root.notice
            color: textSoft
            font.pixelSize: 12
            elide: Text.ElideRight
        }
    }

    Component.onCompleted: {
        // 下拉默认选中第一条，避免"空白下拉"看起来像坏了
        if (itemCombo.count > 0)
            itemCombo.currentIndex = 0
        refreshReplayFiles()
    }
}
