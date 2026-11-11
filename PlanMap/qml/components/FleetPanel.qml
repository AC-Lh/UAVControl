import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 机群侧栏（布局第三列：[地图 | 视频+控制 | 机群]）。
//
// 2026-10-15 按用户方案重做（浮层抽屉否决——展开遮按钮、收纳残条叠内容）：
// 本列参与 RowLayout 布局，任何状态都不叠在按钮上。
//   · 展开 = 列宽 280，右列让出宽度（rightPanel preferred 同步减去本列宽，
//     地图恒占界面 1/2 不变）；
//   · 收纳 = 列宽收到 26px 竖条，面板内容随列缘右移滑出容器被裁剪
//     （"向右隐藏"），释放的宽度由右列即时回填（RowLayout 逐帧回流，
//     240ms OutCubic 与主题/抽屉动画同档）；
//   · 全屏态（地图/视频全屏）整列隐藏，布局忽略不可见项，空间全额让出。
//
// 数据契约（与 main.qml 接线、tst_mapqml 锚定一致）：
//   model = droneModel（sysid/callsign/alias/armed/online 角色，机队单一事实；
//   callsign 是历史命名的**飞行模式名**，alias 才是每机呼号）
//   currentSysid = root.activeDroneSysid（0 = 未连接，无行高亮）
//   videoUrlFor(sysid) = 每机记忆的视频地址（"" = 无记忆）→ 行内 ▣ 标记
//   aliasFor(sysid) = 每机呼号（"" = 未配置 → 显示"飞机 N"）
//   vehicleFor(sysid) = 该机 VehicleState（遥测指标行取实时值；null = 不可达）
//   点行 → switchRequested(sysid)（main 切 current + 按需重连视频）
//   空态必须引导接入（"无飞机在线"），不留白板。
Rectangle {
    id: root

    signal switchRequested(int sysid)
    // 复制航线（P1 2026-11-04）：把当前编辑的航线存为该机的草稿
    //（任务归属仍按机隔离，不碰目标机飞控任务）。
    signal copyRouteRequested(int sysid)

    property bool open: false
    property var model: null
    property int currentSysid: 0
    // 复制结果短提示（main 注入文案；4s 后自动消失，不长期占用视线）
    property string notice: ""
    Timer {
        interval: 4000
        repeat: false
        running: root.notice !== ""
        onTriggered: root.notice = ""
    }
    // 每机视频地址查询（main.qml 注入 fleetVideoUrl，避免组件直读设置库）
    property var videoUrlFor: function(sysid) { return "" }
    // 每机呼号查询（main.qml 注入 fleetAlias；"" = 未配置）
    property var aliasFor: function(sysid) { return "" }
    // 每机遥测对象查询（main.qml 注入 vehicleRegistry.qmlVehicle；
    // 对象回收竞态下可能是 null/undefined——消费一律经 Boolean 归一）
    property var vehicleFor: function(sysid) { return null }
    // 指标行字段开关（设置页「机群」分类，main.qml 注入 appSettings）
    property bool showVoltage: true
    property bool showAlt: true
    property bool showHome: true
    property bool showRadio: false
    readonly property bool metricsEnabled:
        showVoltage || showAlt || showHome || showRadio
    // 指标行文本：启用字段按固定顺序拼接，无效读数显式 "—"（真实状态
    // 优先，不伪装正常读数）。短标签压 280px 列宽（全称在设置页勾选项）。
    function metricsText(vs) {
        if (!vs) return ""
        var parts = []
        if (root.showVoltage)
            parts.push("电" + (vs.batteryValid && vs.batteryRemaining >= 0
                               ? vs.batteryRemaining + "%" : "—"))
        if (root.showAlt)
            parts.push("高" + (vs.positionValid
                               ? Math.round(vs.altRel) + "m" : "—"))
        if (root.showHome)
            parts.push("距" + (vs.homeNavigationValid
                               ? Math.round(vs.homeDistance) + "m" : "—"))
        if (root.showRadio)
            parts.push("信" + (vs.radioStatusValid ? vs.radioRssi : "—"))
        return parts.join(" · ")
    }
    property bool touchMode: false

    readonly property int railW: 26
    readonly property int expandedW: 280

    // 列宽动画（Behavior 不能挂 readonly——既有教训）。RowLayout 取
    // implicitWidth 为首选宽，逐帧回流即可让右列让位/回填，无跳变。
    property int shownW: open ? expandedW : railW
    // 减少动效档：列宽瞬时切换（布局仍逐帧回流，只去掉缓动过程）
    Behavior on shownW {
        enabled: !Theme.reduceMotion
        NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
    }
    implicitWidth: shownW

    clip: true
    color: Theme.surface

    // 左缘分隔线（列界）
    Rectangle {
        anchors { top: parent.top; bottom: parent.bottom; left: parent.left }
        width: 1
        color: Theme.border
    }

    // ---- 面板内容（展开态；收纳时随列缘右移滑出被裁剪）----
    ColumnLayout {
        id: panelCol
        x: 0
        width: expandedW
        anchors { top: parent.top; bottom: parent.bottom }
        spacing: Theme.spaceSM

        // 标题行：机群 N + 收起
        RowLayout {
            Layout.fillWidth: true
            Layout.margins: Theme.spaceSM
            spacing: Theme.spacePill

            Text {
                text: "机群 " + (root.model ? root.model.count : 0)
                font.pixelSize: Theme.fontHeading
                font.bold: true
                color: Theme.textPrimary
                Layout.fillWidth: true
            }
            ActionButton {
                text: "收起 ›"
                implicitHeight: root.touchMode ? 44 : 24
                font.pixelSize: Theme.fontLabel
                Layout.preferredWidth: root.touchMode ? 72 : 56
                baseColor: Theme.border; pressedColor: Theme.surfacePressed
                onClicked: root.open = false
            }
        }

        // 机群列表：内容超出列高时列表内滚动（行多不挤标题/说明）
        Flickable {
            id: listFlick
            Layout.fillWidth: true
            Layout.fillHeight: true
            implicitHeight: fleetList.implicitHeight
            contentWidth: width
            contentHeight: fleetList.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            ScrollBar.vertical: ScrollBar { }

            ColumnLayout {
                id: fleetList
                width: listFlick.width
                spacing: Theme.spaceXS

                // 空态：引导接入，不留白板
                ColumnLayout {
                    Layout.fillWidth: true
                    visible: !root.model || root.model.count === 0
                    spacing: Theme.spacePill

                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: Theme.spaceLG
                        text: "无飞机在线"
                        font.pixelSize: Theme.fontEmphasis
                        font.bold: true
                        color: Theme.textSecondary
                    }
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.bottomMargin: Theme.spaceLG
                        text: "建立 MAVLink 链路后\n机群在此列出，点行切换监控"
                        horizontalAlignment: Text.AlignHCenter
                        font.pixelSize: Theme.fontBody
                        color: Theme.textSecondary
                    }
                }

                Repeater {
                    model: root.model

                    delegate: Rectangle {
                        Layout.fillWidth: true
                        // 呼号显示名：别名优先，未配置回"飞机 N"（唯一入口）。
                        // 绑定依赖 fleetCallsignsJson（aliasFor 内部读到），
                        // 设置页改呼号即时刷新，不必等模型重建
                        readonly property string displayName: {
                            var a = root.aliasFor(model.sysid)
                            return (a && a !== "") ? a : "飞机 " + model.sysid
                        }
                        // 每机遥测对象：指标行取实时值（位置/电量/Home/电台
                        // 各自 NOTIFY 直连本行，不走 ListModel 静态快照）
                        readonly property var vs: root.vehicleFor(model.sysid)
                        // 指标行只在在线机显示：离线机的"无数据"已在副行
                        // 明示，再铺一行 "—" 只是噪声
                        readonly property bool metricsVisible:
                            model.online && root.metricsEnabled
                        // 行高随指标行增长（内容驱动，触摸档下限 44 不变）
                        implicitHeight: Math.max(root.touchMode ? 44 : 42,
                                                 infoCol.implicitHeight + Theme.spaceXS * 2)
                        radius: 8
                        // 选中/悬停底色过渡 90ms（与 ActionButton/DetailTabButton
                        // 同一惯例——状态切换不闪烁）
                        Behavior on color { ColorAnimation { duration: 90 } }
                        color: model.online && model.sysid === root.currentSysid
                               ? Theme.selection
                               : rowHover.hovered ? Theme.surfaceRaised
                               : "transparent"
                        border.width: model.online && model.sysid === root.currentSysid ? 1 : 0
                        border.color: Theme.accent

                        activeFocusOnTab: true
                        Keys.onReturnPressed: root.switchRequested(model.sysid)
                        Keys.onEnterPressed: root.switchRequested(model.sysid)
                        Accessible.role: Accessible.ListItem
                        Accessible.name: displayName + "，"
                            + (model.online ? (model.armed ? "已解锁" : "已上锁")
                                            : "无数据")
                            + (model.sysid === root.currentSysid
                               ? "，当前监控" : "，点击切换监控")

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spaceSM
                            anchors.rightMargin: Theme.spaceSM
                            spacing: Theme.spacePill

                            // 识别色块：sysid 固定映射（Theme.droneColor 单一
                            // 真相），与地图机标/详情页三处一致——色彩编码成立
                            Rectangle {
                                width: 10; height: 10; radius: 2
                                color: model.online ? Theme.droneColor(model.sysid) : Theme.borderStrong
                            }
                            ColumnLayout {
                                id: infoCol
                                spacing: 0
                                Layout.fillWidth: true
                                Text {
                                    text: displayName
                                          + (model.sysid === root.currentSysid ? "  ·  当前" : "")
                                    font.pixelSize: Theme.fontBody
                                    font.bold: model.sysid === root.currentSysid
                                    color: model.online ? Theme.textPrimary : Theme.textSecondary
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                                Text {
                                    text: model.online
                                          ? (model.armed ? "已解锁 · " : "已上锁 · ") + model.callsign
                                          : "无数据"
                                    font.pixelSize: Theme.fontCaption
                                    color: model.armed && model.online ? Theme.danger : Theme.textSecondary
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                                // 遥测指标行（设置页勾选显示哪些字段）；
                                // 等宽字体 + mono 数据惯例，无效读数显式 "—"
                                Text {
                                    visible: metricsVisible
                                    text: root.metricsText(vs)
                                    font.pixelSize: Theme.fontCaption
                                    font.family: Theme.fontFamilyMono
                                    color: Theme.textSecondary
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                            }
                            // 每机视频记忆标记：有记忆地址才显示（无数据不伪装）
                            Text {
                                visible: root.videoUrlFor(model.sysid) !== ""
                                text: "▣"
                                font.pixelSize: Theme.fontEmphasis
                                color: Theme.info
                            }
                            // 复制航线：把当前编辑中的航线存为该机草稿。
                            // 只在在线机展示（离线机复制没有可恢复的语义）。
                            ActionButton {
                                visible: model.online && model.sysid !== root.currentSysid
                                text: "复制"
                                implicitHeight: root.touchMode ? 28 : 22
                                font.pixelSize: Theme.fontCaption
                                Layout.preferredWidth: root.touchMode ? 48 : 40
                                baseColor: Theme.border
                                pressedColor: Theme.surfacePressed
                                Accessible.name: "复制当前航线到飞机 " + model.sysid + " 的草稿"
                                onClicked: root.copyRouteRequested(model.sysid)
                            }
                        }
                        HoverHandler { id: rowHover }
                        TapHandler {
                            onTapped: {
                                if (model.sysid !== root.currentSysid) {
                                    root.switchRequested(model.sysid)
                                }
                            }
                        }
                    }
                }
            }
        }

        // 复制结果短提示（4s 自动消失，见 notice/Timer）
        Text {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.spaceSM
            Layout.rightMargin: Theme.spaceSM
            visible: root.notice !== ""
            text: root.notice
            font.pixelSize: Theme.fontCaption
            color: Theme.success
            wrapMode: Text.WordWrap
        }

        // 底部说明：视频标记语义（一行，克制）
        Text {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.spaceSM
            Layout.rightMargin: Theme.spaceSM
            Layout.bottomMargin: Theme.spaceSM
            visible: root.model && root.model.count > 0
            text: "▣ = 该机有记忆的视频地址，切换时自动接入"
            font.pixelSize: Theme.fontCaption
            color: Theme.textSecondary
            wrapMode: Text.Wrap
        }
    }

    // ---- 收纳竖条（26px，覆盖面板残缘；展开态淡出让位）----
    Rectangle {
        id: rail
        anchors { top: parent.top; bottom: parent.bottom; left: parent.left }
        width: root.railW
        color: root.color
        opacity: root.open ? 0 : 1
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: 150 } }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top; anchors.topMargin: Theme.spaceMD
            text: "‹"
            font.pixelSize: Theme.fontEmphasis; font.bold: true
            color: Theme.textPrimary
        }
        // 竖排"机群"标签（旋转 90° 顺时针，自上而下阅读）
        Text {
            anchors.centerIn: parent
            rotation: 90
            text: "机群"
            font.pixelSize: Theme.fontBody; font.bold: true
            color: Theme.textSecondary
        }
        // 在线数角标
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom; anchors.bottomMargin: Theme.spaceMD
            width: 18; height: 18; radius: 9
            visible: root.model && root.model.count > 0
            color: Theme.accentDeep
            Text {
                anchors.centerIn: parent
                text: root.model ? root.model.count : 0
                font.pixelSize: Theme.fontCaption; font.bold: true
                color: Theme.accentForeground
            }
        }
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.open = true
        }
        Accessible.role: Accessible.Button
        Accessible.name: "展开机群面板，" + (root.model ? root.model.count : 0) + " 架在线"
        Accessible.onPressAction: root.open = true
    }
}
