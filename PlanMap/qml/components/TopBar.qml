import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 顶部状态栏（S-43 拆分）：从 main.qml 抽出的全局 chrome 层。
//
// 职责边界：只做"呈现 + 顶栏内局部交互"，飞行状态/告警/消息的单一真相
// 仍在地面站根对象。数据经注入读取（app = main.qml 根对象），动作经信号
// 回传（设置/退出），跨组件不写对方状态。
// 留在组件内的只有两类本层职责：
//   1. HTCAPTION 豁免带（framelessHelper）——顶栏可点区是纯几何判定，
//      只有顶栏自己知道徽章/告警条的实时宽度；
//   2. 消息中心/告警列表两个下拉弹层——它们的锚点就是顶栏按钮。
// 高度 32 须与 main.cpp 的 setTitleBarHeight(32) 保持同步。
Rectangle {
    id: root

    // main.qml 根对象（ApplicationWindow）
    property var app: null
    // 事件流与瞬时告警快照（ListModel 由 main.qml 持有，组件只读）
    property var msgModel: null
    property var alarmModel: null
    property string filterKey: "all"

    // ---- 视觉任务状态（G4，2026-12-03）----
    // 只读注入：阶段/在线来自 VisionLink，延迟是图传端到端实测值。
    // 本组件不复制任何门禁或阶段中文映射（步骤条在 VisionStatusBlock）。
    property bool visionConnected: false
    property string visionPhase: "OFFLINE"
    property real videoLatencyMs: -1
    // UX-EM-01：起飞前就绪聚合（只读；缺口清单由 main.qml 与预检同源生成）
    property bool missionReady: false
    property var missionReadyGaps: []

    signal filterRequested(string key)
    signal clearRequested()
    signal settingsRequested()
    signal exitRequested()
    // UX-EF-01：接入中心入口
    signal connectionCenterRequested()
    // 视觉 chip 点击：聚焦控制区（步骤条/任务开关所在卡，由 main.qml 处理）
    signal controlFocusRequested()
    // U7：数据记录角标点击 → 飞行回放页（main.qml 统一跳转）
    signal dataRecordRequested()
    // 左端可点文本右缘变化（主界面 HTCAPTION 豁免带由 main.qml 统一收敛）
    signal captionLeftExcludeChanged()

    // ---- 根属性只读镜像（app 尚未注入时给安全默认值，避免绑定报错）----
    readonly property var vehicle: app ? app.vehicle : null
    readonly property real uiScaleValue: app ? app.uiScale : 1
    readonly property color accentColor: app ? app.accentColor : Theme.accent
    readonly property color droneColor: app ? app.activeDroneColor
                                                  : Theme.borderStrong
    readonly property string droneLabel: app ? app.activeDroneLabel
                                             : "— 未连接"
    readonly property bool droneOnline: app ? app.activeDroneOnline : false
    readonly property string droneLink: app ? app.activeDroneLink : ""
    readonly property bool fatalPulse: app ? app.fatalAlarmPulse : false
    readonly property string alarmTextValue: app ? app.alarmText : ""
    readonly property real drainRateValue: app ? app.batteryDrainRate : 0
    readonly property int unreadCount: app ? app.unreadMessageCount : 0
    readonly property int windowWidth: app ? app.width : 0
    readonly property int alarmCount: alarmModel ? alarmModel.count : 0

    // ---- U7（2026-12-15）：飞行数据（tlog）记录只读角标 ----
    // FlightRecorder 此前只有设置页可见：记录失败（目录/文件不可写）在主界面
    // 毫无提示，飞完才发现数据没留下；与视频区有"录像"chip 也不对称。
    // 本组件只读它的状态，不起停录（起停仍由装配层按链路自动决定）。
    readonly property var recorder: app ? app.flightRecorderRef : null
    readonly property bool dataRecording: recorder ? recorder.recording : false
    readonly property bool dataPaused: recorder ? recorder.paused : false
    readonly property string dataRecordStatus: recorder ? recorder.statusText : ""
    // 失败态判定：未在记录且状态是 C++ 写入的失败文案（"无法创建…"）。
    // 只认这个前缀，避免把"已记录 N 秒"/"已停止（未记录到数据）"误判为故障。
    readonly property bool dataRecordFailed:
        !dataRecording && dataRecordStatus.indexOf("无法") === 0

    // 角标文案：记录中显示 REC + 时长（每秒随 stateChanged 刷新），失败显式
    // 说明"数据未记录"，不拿空白角标暗示成功。
    function recChipLabel() {
        if (dataRecordFailed) return "数据未记录"
        if (!dataRecording) return ""
        if (dataPaused) return "数据已暂停"
        var s = recorder ? Math.max(0, recorder.elapsedSec) : 0
        return "REC 数据 " + Math.floor(s / 60) + ":" + ("0" + (s % 60)).slice(-2)
    }

    // 飞行录制暂停/继续切换（数据与同批视频录像联动，见 main.cpp）
    function toggleDataRecordingPause() {
        if (!recorder || !recorder.recording) return
        if (recorder.paused) recorder.resume()
        else recorder.pause()
    }

    // 消息中心是否展开（main.qml 的 pushMessage 据此决定实时刷新还是累计）
    readonly property bool messageCenterOpen: messageCenterPopup.opened

    function refreshMessageCenter() {
        messageCenterPopup.refresh()
    }

    // 消息中心开关（顶栏图标与 Ctrl+M 共用同一弹层状态）。
    function toggleMessageCenter() {
        if (messageCenterPopup.opened) messageCenterPopup.close()
        else messageCenterPopup.open()
    }

    // 全屏安全条等外部入口打开完整告警列表（本弹层归顶栏所有）
    function openAlarmList() {
        alarmListPopup.open()
    }

    function ackFatalAlarms() {
        if (app) app.ackFatalAlarms()
    }

    // 视觉 chip 文案：离线/待命/完成只报状态；任务进行中附实测图传延迟。
    // 阶段名沿用伴飞端协议原值——中文步骤条在 VisionStatusBlock 是唯一
    // 映射真相，这里不复制第二份（避免两张中文表漂移）。
    // 窄窗（<1200）不带延迟后缀：1024 下"任务中 + 告警胶囊"同屏时，
    // 再把 chip 撑宽会把设置/退出挤出窗口（与告警条文字同一断点口径）。
    function visionChipLabel() {
        if (!visionConnected || visionPhase === "OFFLINE") return "视觉 离线"
        if (visionPhase === "IDLE") return "视觉 待命"
        if (visionPhase === "DONE") return "视觉 完成"
        var text = "视觉 " + visionPhase
        if (videoLatencyMs >= 0 && windowWidth >= 1200)
            text += " · " + Math.round(videoLatencyMs) + "ms"
        return text
    }
    // 阶段配色：中止/丢失走告警色、完成走强调色、待命/离线中性，
    // 其余进行中成功色（与 VisionStatusBlock 的 phaseColor 同族语义）
    function visionChipColor() {
        if (!visionConnected || visionPhase === "OFFLINE") return Theme.textSoft
        if (visionPhase === "ABORT" || visionPhase === "LOST") return Theme.danger
        if (visionPhase === "DONE") return Theme.accent
        if (visionPhase === "IDLE") return Theme.textSecondary
        return Theme.success
    }

    // 左端豁免带数值：链路文本可点时取其实际右缘（场景坐标）
    function captionExcludeLeft() {
        return linkStatusText.restartable
            ? linkStatusText.mapToItem(null, linkStatusText.width, 0).x : 0
    }

    // 顶栏右端豁免带（HTCAPTION 拖动区纯几何判定）：
    // 右端可点区 = 设置/退出组 + 分组细线 + 消息图标（恒可点）
    // + 视觉状态 chip（恒可点，聚焦控制区）+ 安全检测徽章（恒可点）
    // + 数据记录角标（U7：记录中/失败才出现）+ 告警胶囊（有告警才可点）。
    // 宽度变化（检查计数/告警条显隐/阶段文案变长）都必须重算，否则
    // 点击被拖动区吃掉。framelessHelper 由 main.cpp setContextProperty
    // 注入（测试环境没有，typeof 守卫静默跳过）。
    function syncAlarmBarCaptionExclude() {
        if (typeof framelessHelper === "undefined") return
        // 右端累加（自右向左）：设置/退出组 108 + 分组细线 1 + 消息图标
        // + 视觉状态 chip + 安全检测徽章 + 有告警时的告警胶囊；
        // 相邻项间距 spaceLG（五个元素 → 四处间距）。
        var width = 108 + 1 + Math.round(messageButton.width)
                    + Math.round(visionChip.width)
                    + Math.round(preflightBadge.width)
                    + Theme.spaceLG * 4
        // 就绪 chip 窄窗隐藏（与视觉 chip 延迟后缀同一断点口径）
        if (readyChip.visible)
            width += Math.round(readyChip.width) + Theme.spaceLG
        // U7：数据记录角标（记录中/失败才显示，窄窗只在失败态出现）
        if (recChip.visible)
            width += Math.round(recChip.width) + Theme.spaceLG
        // 暂停/继续录制按钮与角标同时出现（录制中可随时暂停）
        if (recPauseChip.visible)
            width += Math.round(recPauseChip.width) + Theme.spaceLG
        if (alarmBar.visible)
            width += Math.round(alarmBar.width) + Theme.spaceLG
        framelessHelper.setCaptionExcludeRight(width)
    }

    Layout.fillWidth: true
    implicitHeight: 32
    // 2026-11-27 去 AI 味：原 chrome 微渐变删除，改平色 chromeSurface
    //（比工作区亮一档，底部 1px borderStrong 分界表达全局工具栏层次）
    color: Theme.chromeSurface

    // 底部一条分隔线，避免状态栏和下方内容糊在一起
    Rectangle {
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: 1
        color: Theme.borderStrong
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.spaceMD; anchors.rightMargin: Theme.spaceMD
        spacing: Theme.spaceLG

        // 应用名已删（P-distill）：窗口自绘标题的重复身份信息，
        // 顶栏聚焦飞行上下文（当前飞机 / GPS / 电池）。

        // 当前飞机：色块 + 呼号 + 链路状态
        // 色块是该机的识别色，与地图机标、机队列表三处必须一致 ——
        // 否则颜色编码形同虚设，操作员无法把它们对应起来。
        RowLayout {
            spacing: Theme.spacePill

            Rectangle {
                width: 11; height: 11; radius: 2
                color: root.droneColor
                border.width: 1; border.color: Theme.markerEdge
            }
            Text {
                text: "当前飞机  " + root.droneLabel
                font.pixelSize: Theme.fontEmphasis
                font.bold: true
                color: Theme.textPrimary
            }
            Text {
                id: linkStatusText
                // 链路状态用"符号 + 文字"双重编码，不靠颜色单独表意。
                // 丢失/未连接态可点 = 一键重启全部链路（critique 控制项
                // 3 分，应激场景少翻层）。2026-10-26 路线 B 多链路：
                // 多链路无单一"重开某端口"口径，统一 restartAll()
                // 全部原地重开，原 _lastListenPort 记忆随之退役
                property bool restartable: linkManager.linkState === 0
                                           || linkManager.linkState === 3
                text: {
                    var s = linkManager.linkState
                    // UX-ER-05：透明重连进度与 3s 恢复提示
                    if (linkManager.reconnectRecovered) return "● 链路恢复"
                    if (linkManager.reconnectAttempt > 0)
                        return "○ 重连中 " + linkManager.reconnectAttempt
                               + "/10 · " + linkManager.reconnectCountdown + "s"
                    if (s === 3) return "○ 链路丢失 · 点击重启"
                    if (s === 0) return "○ 未连接 · 点击重启"
                    return (root.droneOnline ? "● " : "○ ") + root.droneLink
                }
                font.pixelSize: Theme.fontBody
                color: root.droneOnline ? Theme.success : Theme.danger
                // 键盘/读屏可达：链路丢失/未连接态可点重启（恢复动作），
                // 不能只依赖鼠标——Tab 进入 + 回车/空格触发 + 下划线焦点
                activeFocusOnTab: restartable
                font.underline: activeFocus
                Accessible.role: Accessible.Button
                Accessible.name: text
                Accessible.onPressAction: if (restartable) linkManager.restartAll()
                Keys.onReturnPressed: if (restartable) linkManager.restartAll()
                Keys.onEnterPressed: if (restartable) linkManager.restartAll()
                Keys.onSpacePressed: if (restartable) linkManager.restartAll()
                // 左端豁免带随可点文本的实际右缘变化（S-08）：固定 96px
                // 时"链路丢失 · 点击重启"整块落在 HTCAPTION 拖动区里
                onWidthChanged: root.captionLeftExcludeChanged()
                onXChanged: root.captionLeftExcludeChanged()
                onRestartableChanged: root.captionLeftExcludeChanged()

                MouseArea {
                    anchors.fill: parent
                    enabled: parent.restartable
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: linkManager.restartAll()
                }
            }
        }

        // 分组细线（2026-11-13 顶栏重排）：左=飞行上下文（当前飞机+
        // 链路），右=传感器上下文（GPS/BAT）——1px borderStrong 竖线
        // 是军标 chrome 的克制分组手段，不加底色、不做装饰。
        Rectangle {
            Layout.preferredWidth: 1
            Layout.preferredHeight: 16
            Layout.alignment: Qt.AlignVCenter
            color: Theme.borderStrong
        }

        // GPS 状态徽章：定位质量是"能不能飞"的判据，提升到全局状态栏
        // 余光可读（原先埋在右栏遥测一行文本里）。数据由 VehicleState
        // 直绑；无 GPS_RAW_INT / 超时时由徽章显示"无数据"。
        GpsStatusBadge {
            valid: root.vehicle ? root.vehicle.gpsValid : false
            fixType: root.vehicle ? root.vehicle.gpsFixType : 0
            satellites: root.vehicle ? root.vehicle.satellitesVisible : 0
            hdopValid: root.vehicle ? root.vehicle.hdopValid : false
            hdop: root.vehicle ? root.vehicle.hdop : 0
        }

        // 电池徽章：飞行安全项提升到全局状态栏，余光可读
        //（原先埋在右栏关键遥测第 3/4 行）。剩余未报告时只显示电压。
        // S2 压降速率：采样缓冲 80s 差分，≤ -0.1 V/min 橙色示警。
        BatteryBadge {
            valid: root.vehicle ? root.vehicle.batteryValid : false
            voltage: root.vehicle ? root.vehicle.batteryVoltage : 0
            remaining: root.vehicle ? root.vehicle.batteryRemaining : -1
            lowPct: appSettings.fleetLowBatteryPct
            drainRate: root.drainRateValue
        }

        // 图传组已删（2026-11-13 用户要求）：连接图传按钮与图传状态
        // chip 不再占顶栏——图传地址/传输模式/预设/连接统一归
        // 「系统设置 → 图传」分类（单一配置入口）。顶栏只留飞行
        // 上下文（当前飞机/链路/GPS/BAT）、告警条与系统按钮，
        // 遥控链路状态的"未连接"不再与图传状态的"未连接"同屏歧义。

        // D5（2026-10-11）：原"机队在线 N"文字已删——与页签"机队 N"
        // 计数同屏重复（同源机队模型计数，该模型已随恒单机化删除）。
        // 顶部状态栏以 GPS/电池徽章收尾。

        // 弹性留白（2026-11-27 顶栏改版）：状态区靠左、安全/告警
        // 徽章贴右，中间空白保持可拖窗（HTCAPTION，不在豁免带内）。
        Item { Layout.fillWidth: true }

        // ============ 视觉任务状态 chip（G4，2026-12-03）============
        // 视觉阶段原先只在右栏「飞行状态」步骤条里，任务中盯图传/地图时
        // 余光看不到；这里常显阶段（离线态也显示，提示伴飞端未接入），
        // 任务进行中附实测图传延迟。点击聚焦控制区（main.qml
        // focusControlArea：滚到步骤条；离线时开设置页视觉地址）。
        // 纯状态呈现，不是配置入口；HTCAPTION 豁免带随之扩展。
        Rectangle {
            id: visionChip
            Layout.alignment: Qt.AlignVCenter
            implicitHeight: 20
            implicitWidth: visionChipLabelText.implicitWidth + Theme.spaceMD * 2
            radius: Theme.radiusChip
            color: Theme.surfaceRaised
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent : Theme.border
            activeFocusOnTab: true
            Keys.onReturnPressed: root.controlFocusRequested()
            Keys.onEnterPressed: root.controlFocusRequested()
            Keys.onSpacePressed: root.controlFocusRequested()
            Accessible.role: Accessible.Button
            Accessible.name: "视觉任务状态：" + root.visionChipLabel()
                             + "，点击聚焦控制区"
            Accessible.onPressAction: root.controlFocusRequested()
            // 阶段文案长度变化（IDLE→DESCEND · 86ms）要重算豁免带
            onWidthChanged: root.syncAlarmBarCaptionExclude()
            ToolTip.visible: visionChipHover.containsMouse
            ToolTip.delay: 400
            ToolTip.text: "视觉任务阶段（伴飞端 8765 上报）\n"
                          + "任务中附带图传端到端实测延迟\n"
                          + "点击聚焦控制区"

            Text {
                id: visionChipLabelText
                anchors.centerIn: parent
                text: root.visionChipLabel()
                font.pixelSize: Theme.fontCaption
                font.family: Theme.fontFamilyMono
                color: root.visionChipColor()
            }
            MouseArea {
                id: visionChipHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.controlFocusRequested()
            }
        }

        // ============ 数据记录角标（U7，2026-12-15）============
        // 只读状态呈现：记录中显 "REC 数据 m:ss"，记录失败显 "数据未记录"
        //（告警档）。窄窗（<1200）正常态让位——1024 右端已排满，异常态
        // 仍然显示（记录失败必须被看见）。点击进飞行回放页。
        Rectangle {
            id: recChip
            visible: root.dataRecordFailed
                     || (root.dataRecording && root.windowWidth >= 1200)
            Layout.alignment: Qt.AlignVCenter
            implicitHeight: 20
            implicitWidth: recChipText.implicitWidth + Theme.spaceMD * 2
            radius: Theme.radiusChip
            color: root.dataRecordFailed ? Theme.alarmSurface : Theme.surfaceRaised
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent
                        : (root.dataRecordFailed ? Theme.alarmBorder : Theme.border)
            activeFocusOnTab: visible
            Keys.onReturnPressed: root.dataRecordRequested()
            Keys.onEnterPressed: root.dataRecordRequested()
            Keys.onSpacePressed: root.dataRecordRequested()
            Accessible.role: Accessible.Button
            Accessible.name: root.dataRecordFailed
                             ? "飞行数据未记录，点击查看飞行回放"
                             : (root.dataPaused ? "飞行数据录制已暂停，点击查看飞行回放"
                                                : "飞行数据记录中，点击查看飞行回放")
            Accessible.onPressAction: root.dataRecordRequested()
            // 显隐与文案变化都会改变右端豁免带（HTCAPTION 纯几何判定）
            onVisibleChanged: root.syncAlarmBarCaptionExclude()
            onWidthChanged: root.syncAlarmBarCaptionExclude()
            ToolTip.visible: recChipHover.containsMouse
            ToolTip.delay: 400
            ToolTip.text: root.dataRecordFailed
                          ? "飞行数据（tlog）未能落盘：" + root.dataRecordStatus
                          : (root.dataPaused ? "飞行数据录制已暂停（视频同步暂停）"
                                             : "飞行数据正在记录（tlog，一次飞行一个文件夹）")
            Text {
                id: recChipText
                anchors.centerIn: parent
                text: root.recChipLabel()
                font.pixelSize: Theme.fontCaption
                font.family: Theme.fontFamilyMono
                color: root.dataRecordFailed ? Theme.alarmText
                                             : (root.dataPaused ? Theme.warning : Theme.success)
            }
            MouseArea {
                id: recChipHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.dataRecordRequested()
            }
        }

        // 录制暂停/继续开关（2026-12-16）：与记录角标同行，地面待机时可
        // 随时暂停录制，避免把长时间通电等待写进飞行会话。
        Rectangle {
            id: recPauseChip
            visible: root.dataRecording && root.windowWidth >= 1200
            Layout.alignment: Qt.AlignVCenter
            implicitHeight: 20
            implicitWidth: recPauseText.implicitWidth + Theme.spaceMD * 2
            radius: Theme.radiusChip
            color: recPauseHover.containsMouse ? Theme.surfacePressed : Theme.surfaceRaised
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent : Theme.border
            activeFocusOnTab: visible
            Keys.onReturnPressed: root.toggleDataRecordingPause()
            Keys.onEnterPressed: root.toggleDataRecordingPause()
            Keys.onSpacePressed: root.toggleDataRecordingPause()
            Accessible.role: Accessible.Button
            Accessible.name: root.dataPaused ? "继续飞行录制" : "暂停飞行录制"
            Accessible.onPressAction: root.toggleDataRecordingPause()
            onVisibleChanged: root.syncAlarmBarCaptionExclude()
            onWidthChanged: root.syncAlarmBarCaptionExclude()
            ToolTip.visible: recPauseHover.containsMouse
            ToolTip.delay: 400
            ToolTip.text: root.dataPaused
                          ? "继续飞行数据与图传录像"
                          : "暂停飞行数据与图传录像（会话保留，可随时继续）"
            Text {
                id: recPauseText
                anchors.centerIn: parent
                text: root.dataPaused ? "继续录制" : "暂停录制"
                font.pixelSize: Theme.fontCaption
                color: Theme.textPrimary
            }
            MouseArea {
                id: recPauseHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.toggleDataRecordingPause()
            }
        }

        // ============ 消息中心入口（2026-11-27 用户需求）============
        // 顶栏图标 + 下拉面板：汇总告警出现/恢复、飞控 STATUSTEXT
        //（已汉化）、飞控命令与任务传输结果。未读数走图标右上角
        // 红点数字，打开面板即清零（打开期间新消息不再累计）。
        Item {
            Layout.preferredWidth: 28
            Layout.preferredHeight: 28
            Layout.alignment: Qt.AlignVCenter

            TopBarIconButton {
                id: messageButton
                anchors.fill: parent
                iconType: "message"
                toolTip: "消息中心"
                tooltipSuppressed: messageCenterPopup.opened
                badgeCount: root.unreadCount
                onClicked: root.toggleMessageCenter()
            }

            MessageCenterPopup {
                id: messageCenterPopup
                // 右对齐到消息图标下方（顶栏 32 高，弹层从 y≈32 起）
                x: messageButton.width - width
                y: messageButton.height + 4
                uiScaleValue: root.uiScaleValue
                msgModel: root.msgModel
                filterKey: root.filterKey
                // UX-EF-08：本次飞行时间过滤起点（0 = 无会话，chip 隐藏）
                sessionStartMs: root.app ? root.app.flightSessionStartMs : 0
                accent: root.accentColor
                // 打开即视为已读（角标清零）；展示行此时一次性同步
                onOpened: {
                    if (root.app) root.app.unreadMessageCount = 0
                    refresh()
                }
                onFilterRequested: root.filterRequested(key)
                onClearRequested: root.clearRequested()
            }
        }

        // ============ 起飞前“就绪”聚合（UX-EM-01）============
        // 只读聚合：数传在线 && 图传解码中 && 视觉在线 && 预检必需项全过；
        // 未就绪显示缺口数，点击展开与预检徽章同一份清单。
        Rectangle {
            id: readyChip
            Layout.alignment: Qt.AlignVCenter
            // 1024 最小窗右端已排满，就绪 chip 在窄窗让位（清单仍可从预检徽章打开）
            visible: root.windowWidth >= 1200
            implicitHeight: 20
            implicitWidth: readyChipText.implicitWidth + Theme.spaceMD * 2
            radius: Theme.radiusChip
            color: root.missionReady ? Theme.surfaceRaised : Theme.alarmSurface
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent
                        : (root.missionReady ? Theme.success : Theme.alarmBorder)
            activeFocusOnTab: true
            Keys.onReturnPressed: preflightBadge.openList()
            Keys.onEnterPressed: preflightBadge.openList()
            Keys.onSpacePressed: preflightBadge.openList()
            Accessible.role: Accessible.Button
            Accessible.name: root.missionReady
                             ? "起飞前就绪，点击查看检查清单"
                             : "起飞前还差 " + root.missionReadyGaps.length + " 项，点击查看"
            Accessible.onPressAction: preflightBadge.openList()
            onWidthChanged: root.syncAlarmBarCaptionExclude()
            ToolTip.visible: readyChipHover.containsMouse
            ToolTip.delay: 400
            ToolTip.text: root.missionReady
                          ? "数传 / 图传 / 视觉与预检必需项全部就绪"
                          : "缺口：" + root.missionReadyGaps.join("、")
            Text {
                id: readyChipText
                anchors.centerIn: parent
                text: root.missionReady
                      ? "✓ 就绪"
                      : "差 " + root.missionReadyGaps.length + " 项"
                font.pixelSize: Theme.fontCaption
                font.family: Theme.fontFamilyMono
                color: root.missionReady ? Theme.success : Theme.alarmText
            }
            MouseArea {
                id: readyChipHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: preflightBadge.openList()
            }
        }

        // ============ 安全检测徽章（2026-11-27 用户决策）============
        // 起飞前检查从控制页迁入顶栏：图标 + 计数常驻，点击弹完整
        // 清单（名称/状态/未就绪原因/子系统摘要）。判据单一真相仍是
        // root.preflightChecks()——本组件只做呈现，不复制任何门禁。
        PreflightBadge {
            id: preflightBadge
            Layout.alignment: Qt.AlignVCenter
            checks: root.app ? root.app.preflightChecks() : []
            readyCount: root.app ? root.app.preflightReadyCount() : 0
            healthText: root.app ? root.app.healthSummary()[0] : ""
            dataReady: Boolean(root.vehicle && root.vehicle.heartbeatValid)
            onWidthChanged: root.syncAlarmBarCaptionExclude()
        }

        // ============ 告警胶囊（仅异常时出现，2026-11-27 用户决策）============
        // 无告警不再占一整条绿底横幅——"系统正常"由安全检测徽章承担。
        // 异常时出现紧凑红胶囊：图标 + 首条告警（elide）+ 计数，点击=
        // 知悉致命脉冲并弹出完整列表/时间线。条高 ≤26（顶栏 32 约束）。
        // 致命级未知悉时整条呼吸脉冲（见 fatalAlarmPulse），点击=知悉。
        // HTCAPTION 豁免带按徽章/条宽动态扩展（见 syncAlarmBarCaptionExclude）。
        Rectangle {
            id: alarmBar
            visible: root.alarmCount > 0
            Layout.alignment: Qt.AlignVCenter
            Layout.maximumHeight: 26
            implicitHeight: 24
            // 紧凑胶囊（2026-11-27）：首条告警最多 420 逻辑像素宽，
            // 其余靠计数 + 弹层；不再铺满顶栏——原先整行绿底/红底
            // 横幅是顶栏最显眼的"丑"来源。
            Layout.preferredWidth: Math.min(
                Math.round(alarmBarRow.implicitWidth + Theme.spaceMD * 2),
                Math.round(420 * root.uiScaleValue))
            radius: Theme.radiusControl
            color: Theme.alarmSurface

            // 顶栏右端豁免带同步：徽章/条宽变化时重算（HTCAPTION）
            onWidthChanged: root.syncAlarmBarCaptionExclude()
            Connections {
                target: root.alarmModel
                ignoreUnknownSignals: true
                onCountChanged: root.syncAlarmBarCaptionExclude()
            }

            // 致命告警呼吸脉冲：700ms 完整往复（1 → 0.55 → 1）。
            // alwaysRunToEnd 保证知悉后动画收在 1.0，不会停在半透明。
            opacity: 1.0
            SequentialAnimation on opacity {
                running: root.fatalPulse
                alwaysRunToEnd: true
                loops: Animation.Infinite
                NumberAnimation { to: 0.55; duration: 350; easing.type: Easing.InOutQuad }
                NumberAnimation { to: 1.0; duration: 350; easing.type: Easing.InOutQuad }
            }

            // 键盘可达（C2/WCAG 2.1.1）：有告警时 Tab 进入、回车/空格
            // 知悉致命告警并打开完整列表，焦点环 accent。
            activeFocusOnTab: root.alarmCount > 0
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent : Theme.alarmBorder
            Keys.onReturnPressed: root.ackFatalAlarms()
            Keys.onEnterPressed: root.ackFatalAlarms()
            Keys.onSpacePressed: root.ackFatalAlarms()
            Accessible.role: Accessible.Button
            Accessible.name: {
                if (root.alarmCount === 0) return "系统正常，无告警"
                return root.fatalPulse
                    ? "致命告警 " + root.alarmCount + " 条，点击或按回车键确认知悉"
                    : "告警 " + root.alarmCount + " 条，回车查看列表"
            }
            Accessible.onPressAction: root.ackFatalAlarms()

            // 图标 + 文字 + 计数三重编码（不靠颜色单独表意）：
            // 紧凑胶囊内按"⚠ → 首条告警 → N 条"排，空间不足时
            // 文字 elide，计数角标保证严重告警不丢（点击弹完整列表）。
            RowLayout {
                id: alarmBarRow
                anchors.fill: parent
                anchors.leftMargin: Theme.spaceSM
                anchors.rightMargin: Theme.spaceSM
                spacing: Theme.spaceXS

                Text {
                    text: "⚠"
                    font.pixelSize: Theme.fontLabel
                    font.bold: true
                    color: Theme.danger
                    Layout.alignment: Qt.AlignVCenter
                }

                Text {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    // 窄窗（<1200）折叠为"图标 + 计数"：1024 最小窗下
                    // 安全徽章 + 消息图标 + 设置已占满右端，再放首条
                    // 告警文字会把设置/退出挤出窗口（实测）。完整文本
                    // 点击胶囊看列表，不丢信息。
                    visible: root.windowWidth >= 1200
                    // alarmText 含飞控 STATUSTEXT：PlainText 防富文本伪造
                    text: root.alarmTextValue
                    textFormat: Text.PlainText
                    font.pixelSize: Theme.fontBody
                    color: Theme.alarmText
                    elide: Text.ElideRight
                }

                // 计数角标：>1 条告警时单行必然显示不全 —— 点击弹出
                // 完整列表（Popup）保证最严重的告警（追加序在后）不丢。
                // 追加顺序即严重度顺序（链路→GPS→位置→电池→姿态→飞控文本）。
                Rectangle {
                    // 窄窗折叠态下即使单条也显示计数（文字已隐藏，
                    // 计数是唯一的条数线索）
                    visible: root.alarmCount > 1
                             || (root.alarmCount > 0 && root.windowWidth < 1200)
                    Layout.alignment: Qt.AlignVCenter
                    width: alarmCountText.width + 12
                    height: 16
                    radius: Theme.radiusControl
                    color: Theme.alarmBorder
                    Text {
                        id: alarmCountText
                        anchors.centerIn: parent
                        text: root.alarmCount + " 条"
                        font.pixelSize: Theme.fontCaption
                        font.bold: true
                        color: Theme.alarmText
                    }
                }
            }

            // 点击语义（P1 评审修复）：知悉致命脉冲是第一动作——
            // 操作员看向/点中告警条本身就是"已看到"；多条时顺带弹出
            // 完整列表。此前仅 count>1 可点，单条致命告警无法知悉。
            MouseArea {
                anchors.fill: parent
                enabled: root.alarmCount > 0
                cursorShape: root.alarmCount > 0 ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    root.ackFatalAlarms()
                    if (root.alarmCount > 1) alarmListPopup.open()
                }
            }

            Popup {
                id: alarmListPopup
                y: parent.height + 4
                // 胶囊≤420 宽：弹层放宽到至少 340，保证时间线可读
                width: Math.max(parent.width, Math.round(340 * root.uiScaleValue))
                // 动效收敛（impeccable critique 重复项 #8）：与全部
                // Dialog 共用同一进出场过渡组件
                enter: PopupEnterTransition { }
                exit: PopupExitTransition { }
                transformOrigin: Item.Top
                // M3：加了时间线后内容变高，限高防溢出窗口
                height: Math.min(360, alarmColumn.implicitHeight + 20)
                padding: 10
                modal: false
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

                background: Rectangle {
                    color: Theme.surface
                    radius: Theme.radiusControl
                    border.width: 1
                    border.color: Theme.alarmBorder
                }

                ColumnLayout {
                    id: alarmColumn
                    anchors.fill: parent
                    spacing: Theme.spacePill

                    Text {
                        text: "当前告警（" + root.alarmCount + "）"
                        font.pixelSize: Theme.fontLabel
                        font.bold: true
                        color: Theme.alarmText
                    }
                    // 告警多时内部滚动（S-28）：原先 Repeater 直接平铺在
                    // ColumnLayout 里，超过约 6 条会被压缩/裁切，而弹层是
                    // "看全当前告警"的唯一入口
                    Flickable {
                        id: alarmScroll
                        Layout.fillWidth: true
                        // 显式给高度：Flickable 自身 implicitHeight 为 0，若用
                        // fillHeight 则 ColumnLayout 的 implicitHeight 只剩
                        // 标题+按钮，弹层高度塌缩成 ~80px（列表区被压成 0）
                        implicitHeight: Math.min(
                            Math.round(280 * root.uiScaleValue),
                            alarmRows.implicitHeight)
                        Layout.preferredHeight: implicitHeight
                        contentWidth: width
                        contentHeight: alarmRows.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        ScrollBar.vertical: ScrollBar {
                            policy: ScrollBar.AsNeeded
                        }

                        ColumnLayout {
                            id: alarmRows
                            width: alarmScroll.width
                            spacing: Theme.spacePill

                            Repeater {
                                model: root.alarmModel
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    Rectangle {
                                        width: 6; height: 6; radius: 3
                                        color: Theme.danger
                                        Layout.alignment: Qt.AlignVCenter
                                    }
                                    Text {
                                        // 飞控 STATUSTEXT 透传进告警文本：显式
                                        // PlainText，防富文本自动检测伪造 UI 内容
                                        text: model.text
                                        textFormat: Text.PlainText
                                        font.pixelSize: Theme.fontBody
                                        color: Theme.textPrimary
                                        Layout.fillWidth: true
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }
                        }
                    }

                    // 历史回溯统一走消息中心（2026-11-27）：本弹层只负责
                    // "当前活跃告警"，同一份事件流不在两处展示。
                    ActionButton {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacePill
                        text: "打开消息中心（"
                              + (root.msgModel ? root.msgModel.count : 0)
                              + " 条记录）"
                        implicitHeight: 26
                        font.pixelSize: Theme.fontLabel
                        baseColor: Theme.border
                        pressedColor: Theme.surfacePressed
                        onClicked: {
                            alarmListPopup.close()
                            messageCenterPopup.open()
                        }
                    }
                }
            }
        }

        // 告警条与系统按钮之间的分组细线（2026-11-13 顶栏重排）：
        // 状态区（可读）与系统操作区（可点）视觉分家，避免图标贴着
        // 告警条右端的健康摘要点。豁免账见 syncAlarmBarCaptionExclude。
        Rectangle {
            Layout.preferredWidth: 1
            Layout.preferredHeight: 16
            Layout.alignment: Qt.AlignVCenter
            color: Theme.borderStrong
        }

        // ---- 系统按钮组（QGC 风格，2026-10-16）----
        // 设置/退出从右栏标题行迁到顶栏右端：QGC 把系统级入口放在
        // 全局工具栏（图标按钮），业务分区只留业务控件。右栏标题行
        // （遥测标题 + 解锁 + 设置/退出）随之解散——解锁入口仍保留
        // 在右栏操作按钮区与全屏叠层（同一 requestControl 门禁）。
        // 退出保留确认框（exitConfirmDialog）不直退。
        //
        // 顶栏 0..32px 是 HTCAPTION 拖动区，本组按钮可点击的前提是
        // main.cpp 的 setCaptionExcludeRight 把右端豁免到本组之外
        //（豁免宽度 = 12 边距 + 28 + 4 + 28 = 72 → 76 留缓冲）。
        RowLayout {
            spacing: Theme.spaceXS

            TopBarIconButton {
                iconType: "link"
                toolTip: "接入中心"
                onClicked: root.connectionCenterRequested()
            }
            TopBarIconButton {
                iconType: "gear"
                toolTip: "设置"
                onClicked: root.settingsRequested()
            }
            TopBarIconButton {
                iconType: "power"
                toolTip: "退出"
                onClicked: root.exitRequested()
            }
        }
    }
}
