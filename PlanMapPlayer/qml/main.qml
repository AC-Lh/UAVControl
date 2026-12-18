import QtQuick 2.12
import QtQuick.Window 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 飞行复盘播放器界面（2026-12-14）
// 左：会话列表；右：视频画面 + 当时遥测 + 25 帧同步控制。
// 数据与视频共用 sessionPlayer 的同一播放头，暂停/拖动两边一起动。
ApplicationWindow {
    id: root
    visible: true
    width: 1200
    height: 760
    minimumWidth: 900
    minimumHeight: 600
    title: "PlanMap 飞行复盘 — " + (sessionPlayer.sessionName || "未打开")
    color: "#11161d"

    property color panel: "#1a222c"
    property color panelAlt: "#212b37"
    property color accent: "#3d8bfd"
    property color textMain: "#e8eef6"
    property color textDim: "#8b9bb0"
    property color okColor: "#37c26b"
    property color warnColor: "#e8a33d"

    function fmtMs(ms) {
        var s = Math.max(0, Math.floor(ms / 1000))
        return Math.floor(s / 60) + ":" + ("0" + (s % 60)).slice(-2)
    }
    function fmt(v, digits, suffix) {
        if (v === undefined || v === null) return "—"
        return Number(v).toFixed(digits) + (suffix || "")
    }

    // ---- 会话列表 ----
    ListModel { id: sessionsModel }
    function refreshSessions() {
        sessionsModel.clear()
        var list = sessionPlayer.listSessions()
        for (var i = 0; i < list.length; ++i)
            sessionsModel.append(list[i])
    }
    Component.onCompleted: refreshSessions()

    RowLayout {
        anchors.fill: parent
        anchors.margins: 14
        spacing: 14

        // ================= 左：会话列表 =================
        Rectangle {
            Layout.preferredWidth: 300
            Layout.fillHeight: true
            radius: 10
            color: root.panel

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 10

                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        text: "飞行记录"
                        color: root.textMain
                        font.pixelSize: 17
                        font.bold: true
                        Layout.fillWidth: true
                    }
                    Button {
                        text: "刷新"
                        font.pixelSize: 12
                        onClicked: refreshSessions()
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: sessionsRoot
                    color: root.textDim
                    font.pixelSize: 10
                    elide: Text.ElideMiddle
                }

                ListView {
                    id: sessionList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 8
                    model: sessionsModel

                    delegate: Rectangle {
                        width: sessionList.width
                        height: 68
                        radius: 8
                        color: sessionList.currentIndex === index ? "#2b3a4d"
                             : (hoverArea.containsMouse ? "#243040" : root.panelAlt)
                        border.width: sessionList.currentIndex === index ? 1 : 0
                        border.color: root.accent

                        Column {
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 4
                            Text {
                                text: model.name
                                color: root.textMain
                                font.pixelSize: 13
                                font.bold: true
                            }
                            Row {
                                spacing: 10
                                Text {
                                    text: model.hasVideo ? "● 数据+视频" : "○ 仅数据"
                                    color: model.hasVideo ? root.okColor : root.textDim
                                    font.pixelSize: 11
                                }
                                Text {
                                    text: model.sizeText
                                    color: root.textDim
                                    font.pixelSize: 11
                                }
                            }
                        }

                        MouseArea {
                            id: hoverArea
                            anchors.fill: parent
                            hoverEnabled: true
                            onClicked: {
                                sessionList.currentIndex = index
                                // 直接用角色名取会话名（与左侧列表同源），
                                // 避免 model.name 在某些绑定时机取空导致打不开。
                                var ok = sessionPlayer.openSession(name)
                                console.log("[Player] open", name, "->", ok,
                                            sessionPlayer.statusText)
                                progress.value = sessionPlayer.positionMs
                            }
                        }
                    }
                }

                Text {
                    Layout.fillWidth: true
                    visible: sessionsModel.count === 0
                    text: "暂无飞行记录\n先在地面站飞行一遍，\n数据与视频会自动记录"
                    color: root.textDim
                    font.pixelSize: 12
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
            }
        }

        // ================= 右：画面 + 数据 + 控制 =================
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 12

            // 视频画面
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 10
                color: "#0a0e13"
                border.width: 1
                border.color: "#2a3542"

                Image {
                    id: videoImage
                    anchors.fill: parent
                    anchors.margins: 8
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    cache: false
                    source: (sessionPlayer.frameId > 0 && sessionPlayer.hasVideo
                             && sessionPlayer.hasFrame)
                            ? ("image://session/" + sessionPlayer.frameId) : ""
                }

                Text {
                    anchors.centerIn: parent
                    visible: !sessionPlayer.hasVideo
                    text: sessionPlayer.open ? "本次飞行没有视频，仅回放数据"
                                             : "从左侧选择一次飞行"
                    color: root.textDim
                    font.pixelSize: 15
                }

                Text {
                    anchors.centerIn: parent
                    visible: sessionPlayer.open && sessionPlayer.hasVideo
                             && sessionPlayer.videoEnded
                    text: "视频已结束（数据继续回放）"
                    color: root.textDim
                    font.pixelSize: 14
                }

                // 状态条叠加在画面底部：打开失败/播放结束等提示都在这里，
                // 不再藏在窗口最底部（容易被裁掉，看不到原因）
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: statusLabel.implicitHeight + 14
                    color: "#cc000000"
                    visible: sessionPlayer.statusText !== ""

                    Text {
                        id: statusLabel
                        anchors.fill: parent
                        anchors.margins: 7
                        text: sessionPlayer.statusText
                        color: root.textMain
                        font.pixelSize: 12
                        elide: Text.ElideRight
                        verticalAlignment: Text.AlignVCenter
                    }
                }
            }

            // 遥测面板
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 120
                radius: 10
                color: root.panel

                GridLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    columns: 6
                    columnSpacing: 8
                    rowSpacing: 6

                    Repeater {
                        // index 驱动的绑定：属性一变就重算。原先用 JS 数组做
                        // model，数组在初始化时求值一次，回放开始后不会刷新，
                        // 面板会一直显示"—"。
                        model: 12

                        delegate: Column {
                            property var veh: sessionPlayer.currentVehicle
                            Layout.fillWidth: true
                            spacing: 2

                            Text {
                                text: ["飞行模式", "解锁", "滚转", "俯仰", "偏航", "航向",
                                       "高度", "地速", "纬度", "经度", "系统号", "帧率"][index]
                                color: root.textDim
                                font.pixelSize: 11
                            }
                            Text {
                                color: root.textMain
                                font.pixelSize: 15
                                font.bold: true
                                text: {
                                    if (index === 11)
                                        return Math.round(sessionPlayer.fps) + " fps"
                                    // 真实状态优先：无效/断档显示“—”，不显示伪零值或旧值
                                    if (!veh || sessionPlayer.dataStale)
                                        return "—"
                                    switch (index) {
                                    case 0: return veh.heartbeatValid ? veh.flightMode : "—"
                                    case 1: return veh.heartbeatValid
                                                   ? (veh.armed ? "已解锁" : "未解锁") : "—"
                                    case 2: return veh.attitudeValid
                                                   ? Number(veh.roll).toFixed(1) + "°" : "—"
                                    case 3: return veh.attitudeValid
                                                   ? Number(veh.pitch).toFixed(1) + "°" : "—"
                                    case 4: return veh.attitudeValid
                                                   ? Number(veh.yaw).toFixed(1) + "°" : "—"
                                    case 5: return veh.navigationValid
                                                   ? Number(veh.heading).toFixed(0) + "°" : "—"
                                    case 6: return veh.navigationValid
                                                   ? Number(veh.altitude).toFixed(1) + " m" : "—"
                                    case 7: return veh.navigationValid
                                                   ? Number(veh.groundSpeed).toFixed(1) + " m/s" : "—"
                                    case 8: return veh.positionValid
                                                   ? Number(veh.lat).toFixed(6) : "—"
                                    case 9: return veh.positionValid
                                                   ? Number(veh.lon).toFixed(6) : "—"
                                    case 10: return String(veh.sysid)
                                    default: return "—"
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 播放控制
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 76
                radius: 10
                color: root.panel

                RowLayout {
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 12

                    Button {
                        text: sessionPlayer.playing ? "暂停" : "播放"
                        enabled: sessionPlayer.open
                        Layout.preferredWidth: 88
                        font.pixelSize: 14
                        onClicked: sessionPlayer.togglePlayPause()
                    }

                    Text {
                        text: fmtMs(sessionPlayer.positionMs)
                        color: root.textMain
                        font.pixelSize: 13
                        font.family: "Consolas"
                    }

                    Slider {
                        id: progress
                        Layout.fillWidth: true
                        from: 0
                        to: Math.max(1, sessionPlayer.durationMs)
                        // 只松手时提交 seek：拖动过程中每步都重建数据/重开
                        // 视频会卡死 UI（2026-12-16 优化）
                        onPressedChanged: if (!pressed && sessionPlayer.open)
                                             sessionPlayer.seekMs(value)
                    }

                    Text {
                        text: fmtMs(sessionPlayer.durationMs)
                        color: root.textDim
                        font.pixelSize: 13
                        font.family: "Consolas"
                    }

                    // 帧率（老师要求的一秒 25 帧）
                    ComboBox {
                        Layout.preferredWidth: 96
                        model: [15, 25, 30]
                        currentIndex: 1
                        onActivated: sessionPlayer.fps = model[currentIndex]
                    }

                    // 倍速
                    ComboBox {
                        Layout.preferredWidth: 88
                        model: ["0.5x", "1x", "2x", "4x"]
                        currentIndex: 1
                        onActivated: {
                            var arr = [0.5, 1, 2, 4]
                            sessionPlayer.speed = arr[currentIndex]
                        }
                    }
                }
            }
        }
    }

    // 播放头变化 → 进度条跟随（拖动时不打断用户）
    Connections {
        target: sessionPlayer
        onPositionChanged: {
            if (!progress.pressed)
                progress.value = sessionPlayer.positionMs
        }
    }
}
