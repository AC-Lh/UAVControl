import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 全屏安全条（P1-1 评审修复；2026-12-14 自 main.qml 拆出，巨石拆分第八批）
// mapFullscreen/videoFullscreen 时右栏整体不可见（visible 门禁在
// rightPanel 上），连带告警条、解锁按钮、关键遥测全部消失——飞行中
// 放大看态势，恰恰丢掉安全信息，这是评审点名的 P1。
// 本条挂到 leftPanel（全屏时地图/视频都独占 leftPanel），左上角是
// 唯一空位：地图工具列在右上、HUD 航向窗在顶部居中、视频连接钮在
// 右上（statusBox 全屏时已隐藏让位）。承载全屏期间的
// 最低安全集：告警状态 + 解锁状态 + 解锁/上锁按钮，全部复用右栏
// 同一数据源与门禁链路，不做第二份逻辑。
// 暗玻璃底 = 与地图工具/HUD 角标同一套压影像惯例（overlayDark，
// 固定不随主题），叠在任意底图/视频画面上都可读。
Item {
    id: fullscreenSafetyBar
    // ---- 拆分注入（2026-12-14 第八批：自 main.qml 拆出）----
    property var host: null
    // 告警模型：main.qml 的 ListModel id（跨组件不可见），单实例注入
    property var alarmModelRef: null
    // 顶栏实例 id：告警段点击复用顶栏同一告警弹层（不另起全屏浮层）
    property var topBarRef: null
    // 控制区实例 id：视觉阶段中文名单一真相在 VisionStatusBlock，经其转发
    property var controlPanelRef: null
    // 低电阈值（原 appSettings.fleetLowBatteryPct，appSettings 是 main.qml 的 id）
    property real lowBatteryPct: 30
    // 触摸档本地快照（保持裸写法）
    readonly property bool touchMode: host ? host.touchMode : false
    visible: host ? (host.mapFullscreen || host.videoFullscreen) : false
    z: 30

    // 两行：上行安全动作（告警/着陆/解锁/返航/降落），下行四态聚合
    //（UX-EM-07）。宽度取两行较宽者；触摸档解锁按钮 44px 的高度由
    // 上行内容自然撑开，不再靠固定档（固定 36 会让按钮溢出条带）。
    width: Math.max(safetyRow.width, safetyQuadRow.width) + Theme.spaceMD * 2
    height: safetyRow.implicitHeight + Theme.spaceXS
            + safetyQuadRow.implicitHeight + Theme.spaceSM
    x: Theme.spaceSM
    y: Theme.spaceSM

    Rectangle {
        anchors.fill: parent
        radius: Theme.radiusControl
        color: Theme.overlayDark
        border.width: 1
        border.color: alarmModelRef.count > 0 ? Theme.danger : Theme.overlayBorder
    }

    RowLayout {
        id: safetyRow
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.leftMargin: Theme.spaceMD
        anchors.topMargin: Theme.spaceXS
        spacing: Theme.spaceMD

        // 告警段：色点 + 首条告警文本 + 计数。致命告警未知悉时色点
        // 呼吸脉冲（与右栏告警条同源 fatalAlarmPulse）；点击 = 知悉 +
        // 多条时展开全屏告警浮层。此前全屏只有"告警 N 条"计数——
        // 读不到内容、无法知悉，应激盯屏时刻必须先退全屏才能处置。
        Item {
            id: fullscreenAlarmSegment
            Layout.preferredHeight: 28
            Layout.preferredWidth: fullscreenAlarmRow.width
            enabled: alarmModelRef.count > 0

            RowLayout {
                id: fullscreenAlarmRow
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.spaceSM

                // 色点：致命未知悉时呼吸脉冲（局部脉冲，不盖解锁按钮）
                Rectangle {
                    id: fullscreenAlarmDot
                    width: 10; height: 10; radius: 5
                    color: alarmModelRef.count > 0 ? Theme.danger : Theme.success
                    opacity: 1.0
                    SequentialAnimation on opacity {
                        running: host.fatalAlarmPulse
                        alwaysRunToEnd: true
                        loops: Animation.Infinite
                        NumberAnimation { to: 0.45; duration: 350; easing.type: Easing.InOutQuad }
                        NumberAnimation { to: 1.0; duration: 350; easing.type: Easing.InOutQuad }
                    }
                }
                Text {
                    // 首条告警是追加序最严重项（链路→GPS→位置→电池→姿态→飞控文本）
                    text: alarmModelRef.count > 0
                          ? (alarmModelRef.count > 1
                             ? "告警 " + alarmModelRef.count + " 条 · " + alarmModelRef.get(0).text
                             : "告警 · " + alarmModelRef.get(0).text)
                          : "系统正常"
                    textFormat: Text.PlainText
                    font.pixelSize: Theme.fontBody
                    font.bold: alarmModelRef.count > 0
                    color: alarmModelRef.count > 0 ? Theme.hudWarning : Theme.overlayForeground
                    elide: Text.ElideRight
                    // 全屏安全条新增 RTL/LAND 快钮后，告警文字让出宽度；
                    // 240px 足够识别首条告警，完整内容仍可点开浮层查看
                    Layout.maximumWidth: 240
                }
                // 知悉提示：致命未知悉时明示可点（与脉冲双通道）
                Text {
                    visible: host.fatalAlarmPulse
                    text: "点击知悉"
                    font.pixelSize: Theme.fontLabel
                    color: Theme.overlayForeground
                    opacity: 0.75
                }
            }
            MouseArea {
                anchors.fill: parent
                enabled: alarmModelRef.count > 0
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    host.ackFatalAlarms()
                    if (alarmModelRef.count > 1) topBarRef.openAlarmList()
                }
            }
        }

        // 着陆段读数（2026-11-06）：全屏盯屏时不必退出全屏找控制页。
        // 下降中显示紧凑读数（下降率/高度）；接地后显示接地摘要，
        // "已着陆，建议上锁"由告警段承载（避免同一条里重复两遍）。
        Text {
            visible: host.landingPhase
                     || (host.onGround && host._wasAirborne
                         && host.landingSummary !== "")
            text: host.onGround ? host.landingSummary
                                : host.landingReadout(true)
            font.pixelSize: Theme.fontBody
            font.family: Theme.fontFamilyMono
            color: host.hardDescent ? Theme.danger
                 : host.onGround ? Theme.success : Theme.overlayForeground
            elide: Text.ElideRight
            Layout.maximumWidth: 260
        }

        // 解锁状态：色点 + 文字（心跳无效时明确"未连接"，不伪装）
        Rectangle {
            width: 10; height: 10; radius: 5
            color: host.activeDroneOnline
                   ? (host.vehicle && host.vehicle.armed ? Theme.danger : Theme.success)
                   : Theme.borderStrong
        }
        Text {
            text: host.activeDroneOnline
                  ? (host.vehicle && host.vehicle.armed ? "已解锁" : "已上锁")
                  : "未连接"
            font.pixelSize: Theme.fontBody
            color: Theme.overlayForeground
        }

        // 解锁/上锁：与右栏标题行同一门禁（controlActionEnabled）与
        // 确认链路（requestControl），全屏不降低任何安全门槛；
        // 语义色走 controlActionButtonColor 单一真相
        ActionButton {
            text: host.vehicle && host.vehicle.armed ? "上锁"
                  : (host.vehicleAirborne(host.vehicle)
                     ? "空中解锁" : "解锁")
            implicitHeight: touchMode ? 44 : 28
            font.pixelSize: Theme.fontLabel
            Layout.preferredWidth: touchMode ? 76 : 56
            enabled: host.activeDroneOnline && host.controlActionEnabled(
                         host.vehicle && host.vehicle.armed ? "disarm" : "arm")
            baseColor: host.controlActionButtonColor(
                           host.vehicle && host.vehicle.armed ? "disarm" : "arm")
            pressedColor: host.controlActionButtonPressedColor(
                              host.vehicle && host.vehicle.armed ? "disarm" : "arm")
            onClicked: host.requestControl(
                           host.vehicle && host.vehicle.armed ? "disarm" : "arm")
        }

        // 应急快钮（P0 2026-11-04）：全屏盯屏时不必退出全屏再找控制页。
        // 与右栏完全同一门禁/确认链路（requestControl），不绕过任何检查；
        // 语义色统一走 controlActionButtonColor（返航/降落 = 橙族）。
        ActionButton {
            text: "返航"
            implicitHeight: touchMode ? 44 : 28
            font.pixelSize: Theme.fontLabel
            Layout.preferredWidth: touchMode ? 64 : 48
            enabled: host.activeDroneOnline
                     && host.controlActionEnabled("rtl")
            baseColor: host.controlActionButtonColor("rtl")
            pressedColor: host.controlActionButtonPressedColor("rtl")
            holdToActivate: touchMode
            onActivated: host.requestControl("rtl")
        }
        ActionButton {
            text: "降落"
            implicitHeight: touchMode ? 44 : 28
            font.pixelSize: Theme.fontLabel
            Layout.preferredWidth: touchMode ? 64 : 48
            enabled: host.activeDroneOnline
                     && host.controlActionEnabled("land")
            baseColor: host.controlActionButtonColor("land")
            pressedColor: host.controlActionButtonPressedColor("land")
            holdToActivate: touchMode
            onActivated: host.requestControl("land")
        }
    }

    // ---- UX-EM-07：四态聚合（电 / GPS / 链路 / 视觉）----
    // 全屏盯屏时右栏整体不可见，低电/GPS/链路/视觉阶段原先分散在顶栏、
    // 控制区与状态 chip——"还能不能继续飞"要退出全屏才能确认。本行只读
    // 聚合四态，色点 + 文字双编码（与上行解锁段同一套编码，不引入第二套
    // 图标词汇），数据源与顶栏/右栏完全同源：
    //   电   = batteryValid/batteryRemaining，分档走 Theme.batteryTierColor
    //          （阈值 lowBatteryPct，禁止写字面量）
    //   GPS  = gpsValid/fixType/satellites，标签表在 Theme.gpsFixLabel
    //          （与顶栏 GpsStatusBadge 共用，防第二份 fixType 表）
    //   链路 = linkManager.linkState + 重连进度（与顶栏链路文案同源）
    //   视觉 = visionLink.connected/phase，中文名复用 VisionStatusBlock
    // 本行不参与任何门禁，安全条既有的告警/解锁/应急入口一律不动。
    RowLayout {
        id: safetyQuadRow
        anchors.left: safetyRow.left
        anchors.top: safetyRow.bottom
        anchors.topMargin: Theme.spaceXS
        spacing: Theme.spaceMD

        // 电：色点分档（绿/黄/红）+ 百分比；无效明确 "—" 不伪装
        Row {
            spacing: Theme.spaceXS
            Rectangle {
                width: 8; height: 8; radius: 4
                anchors.verticalCenter: parent.verticalCenter
                color: (host.vehicle && host.vehicle.batteryValid)
                       ? Theme.batteryTierColor(host.vehicle.batteryRemaining,
                                                lowBatteryPct)
                       : Theme.overlayBorder
            }
            Text {
                id: safetyBatteryText
                anchors.verticalCenter: parent.verticalCenter
                text: "电 " + ((host.vehicle && host.vehicle.batteryValid)
                               ? Math.round(host.vehicle.batteryRemaining) + "%"
                               : "—")
                font.pixelSize: Theme.fontLabel
                font.family: Theme.fontFamilyMono
                color: Theme.overlayForeground
            }
        }

        // GPS：fix 质量文字（3D/2D/RTK…）+ 卫星数，色点只作辅助
        Row {
            spacing: Theme.spaceXS
            Rectangle {
                width: 8; height: 8; radius: 4
                anchors.verticalCenter: parent.verticalCenter
                color: (host.vehicle && host.vehicle.gpsValid)
                       ? Theme.gpsFixColor(true, host.vehicle.gpsFixType)
                       : Theme.overlayBorder
            }
            Text {
                id: safetyGpsText
                anchors.verticalCenter: parent.verticalCenter
                text: "GPS " + Theme.gpsFixLabel(
                          Boolean(host.vehicle && host.vehicle.gpsValid),
                          host.vehicle ? host.vehicle.gpsFixType : 0)
                      + ((host.vehicle && host.vehicle.gpsValid
                          && host.vehicle.satellitesVisible > 0)
                         ? "·" + host.vehicle.satellitesVisible + "星" : "")
                font.pixelSize: Theme.fontLabel
                font.family: Theme.fontFamilyMono
                color: Theme.overlayForeground
            }
        }

        // 链路：已连接/监听中/丢失/未连接，重连进度优先（ER-05 同源）
        Row {
            spacing: Theme.spaceXS
            Rectangle {
                width: 8; height: 8; radius: 4
                anchors.verticalCenter: parent.verticalCenter
                color: linkManager.reconnectAttempt > 0 ? Theme.warning
                     : linkManager.linkState === 2 ? Theme.success
                     : linkManager.linkState === 3 ? Theme.danger
                     : Theme.overlayBorder
            }
            Text {
                id: safetyLinkText
                anchors.verticalCenter: parent.verticalCenter
                text: "链路 " + (linkManager.reconnectAttempt > 0
                                 ? "重连中" : host.activeDroneLink)
                font.pixelSize: Theme.fontLabel
                font.family: Theme.fontFamilyMono
                color: Theme.overlayForeground
            }
        }

        // 视觉：伴飞端连接态 + 阶段中文名（phaseCn 单一真相在
        // VisionStatusBlock，这里不复制阶段表）
        Row {
            spacing: Theme.spaceXS
            Rectangle {
                width: 8; height: 8; radius: 4
                anchors.verticalCenter: parent.verticalCenter
                color: visionLink.connected
                       ? (visionLink.phase === "ABORT"
                          || visionLink.phase === "LOST"
                          ? Theme.danger
                          : (visionLink.phase === "HOVER"
                             || visionLink.phase === "DESCEND_BLIND")
                            ? Theme.hudWarning : Theme.success)
                       : Theme.overlayBorder
            }
            Text {
                id: safetyVisionText
                anchors.verticalCenter: parent.verticalCenter
                text: "视觉 " + (visionLink.connected
                                 ? controlPanelRef.phaseCn(visionLink.phase)
                                 : "离线")
                font.pixelSize: Theme.fontLabel
                font.family: Theme.fontFamilyMono
                color: Theme.overlayForeground
            }
        }
    }

    // 全屏告警列表不再单起浮层（2026-11-30 去冗余）：顶栏在全屏态仍
    // 可见，它的告警胶囊弹层（alarmListPopup）与本处曾有的全屏浮层
    // 内容完全同构（当前告警列表 + 知悉动作）。
    // 安全条只保留"点告警段 → 知悉 + 打开顶栏同一弹层"。

    Accessible.role: Accessible.Graphic
    Accessible.name: "全屏安全条：" + (alarmModelRef.count > 0
                      ? "告警 " + alarmModelRef.count + " 条" : "系统正常")
                     + "，" + (host.activeDroneOnline
                     ? (host.vehicle && host.vehicle.armed ? "已解锁" : "已上锁")
                     : "未连接")
                     // UX-EM-07：四态聚合也进读屏语义（只读快照）
                     + "；" + safetyBatteryText.text
                     + "，" + safetyGpsText.text
                     + "，" + safetyLinkText.text
                     + "，" + safetyVisionText.text
}
