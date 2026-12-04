import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 航线页（S-43 拆分）：从 main.qml 的 StackLayout 子项抽出。
//
// 职责边界：本组件只承载"航点表 + 属性编辑 + 任务传输/文件入口"的
// 呈现与局部交互；航点数据（missionModel）与全部业务状态/函数仍在
// main.qml 根对象，经 app 注入只读使用，动作经信号回传（文件对话框）。
// 页面结构与布局（含航点表吃余量、编辑区让位）按原样迁移，不改行为。
ColumnLayout {
    id: root

    // main.qml 根对象（ApplicationWindow）
    property var app: null
    // 任务航点唯一数据源（ListModel 由 main.qml 持有，本组件只读/经信号改）
    property var missionModel: null
    // 右栏宽度（网格列数断点用；main.qml 注入 controlPanel.width）
    property real panelWidth: 0
    // 根属性只读镜像（app 尚未注入时给安全默认值，避免绑定报错）
    readonly property real uiScale: app ? app.uiScale : 1
    readonly property bool touchMode: app ? app.touchMode : false
    readonly property int szTiny: app ? app.szTiny : 20
    // 多选批量模式（UX-EF-06）：≥2 点时单点属性区让位给批量区，
    // 避免"到底改哪几个点"的歧义；数组整体赋值触发本绑定刷新。
    readonly property bool multiMode:
        app && app.multiSelectedWaypoints
        ? app.multiSelectedWaypoints.length >= 2 : false

    // 航线文件对话框归 main.qml（与草稿存取同源），本组件只发请求
    signal fileDialogRequested()

    Layout.fillWidth: true
    Layout.fillHeight: true
    spacing: Theme.spacePill


    // 归属 + 概览 + 文件入口（2026-11-10 polish）：
    // "航线文件"原来混在任务传输按钮网格里（第 5 个，
    // 与上传/下载/清除不同语义）；移到标题行右端作
    // 次级文档操作，按钮网格回到整齐的 4 格。
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceSM
        Text {
            // 标明归属：每机一个任务，编辑对象搞错会把 A 的航线
            // 规划到 B 上。这个信息必须始终可见，不能只靠"我记得我选了谁"。
            text: app.currentDroneLabel + " · " + missionModel.count + " 航点"
                  + (missionModel.count > 1
                     ? " · " + app.fmtDistance(app.missionDistanceM) : "")
            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
            Layout.fillWidth: true; elide: Text.ElideRight
        }
        ActionButton {
            text: "航线文件"
            implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 88 : Math.round(74 * uiScale)
            baseColor: Theme.border
            onClicked: {
                app.reloadMissionList()
                root.fileDialogRequested()
            }
        }
    }
    // 地图线型图例（2026-10-31 双线 + 多机同屏；2026-11-11
    // 单层纯色化同步）：操作员必须能分辨"哪条线是什么"，
    // 色样与 lineCanvas 绘制同源（改线色须同步这里）
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceSM
        Rectangle { width: 14; height: 3; radius: 1; color: Theme.mapRoute }
        Text { text: "草稿"; font.pixelSize: Theme.fontCaption; color: Theme.textSecondary }
        Rectangle { width: 14; height: 3; radius: 1; color: Theme.success }
        Text { text: "飞控"; font.pixelSize: Theme.fontCaption; color: Theme.textSecondary }
        Item { Layout.fillWidth: true }
    }
    GridLayout {
        Layout.fillWidth: true
        columns: root.panelWidth < 420 ? 2 : 4
        columnSpacing: 6
        rowSpacing: 6
        // 航点编辑模式开关（P-distill：自控制页迁入——任务编辑
        // 语义归属航线页，Alex 角色不再跨页找）。开启后单击地图
        // 即在该处追加航点。用模式而不是"每点一次加一个"是因为
        // 加点位置必须由用户在地图上指定，不能由程序猜。
        ActionButton {
            text: app.waypointEditMode ? "结束编辑" : "编辑航线"
            checkable: true
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.fillWidth: true; Layout.minimumWidth: 66
            // 不把 checked 绑定到 waypointEditMode —— Button 会命令式
            // 改写 checked 破坏绑定；checked 即唯一模式来源
            onClicked: {
                app.waypointEditMode = checked
                if (!checked) app.selectedWaypoint = -1
            }
        }
        // 上传任务：把本地编辑的航线经 MAVLink Mission Protocol
        // 写进飞控。上传后需手动切 AUTO 模式才开始按航线飞行
        // （不上传/不切模式，飞控根本不知道这条航线的存在）。
        ActionButton {
            text: missionControl.busy ? "上传中…" : "上传任务"
            implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            Layout.fillWidth: true; Layout.minimumWidth: 74
            baseColor: Theme.border
            enabled: missionControl.canUpload && missionModel.count > 0
            onClicked: {
                app.lastMissionTransfer = "upload"
                missionControl.uploadMission(
                    app.missionToVariantList())
            }
        }
        ActionButton {
            id: downloadMissionButton
            text: missionControl.busy ? "传输中…" : "从飞控下载"
            implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            // 触摸档字号随 uiScale 放大（1.4 档 15.4px，5 汉字
            // 需 93px），固定 88 会截字 —— 宽度同步乘档
            Layout.fillWidth: true; Layout.minimumWidth: 74
            baseColor: Theme.border
            enabled: missionControl.canDownload
            onClicked: {
                app.lastMissionTransfer = "download"
                missionControl.downloadMission()
            }
        }
        ActionButton {
            id: clearMissionButton
            text: "清除飞控任务"
            implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            // 6 个汉字内容（66px）+ 16px 内边距，74 放不下会截字；
            // 触摸档宽度同步抬升（六字按钮比其它 88 档需 96），
            // 且字号随 uiScale 放大后宽度需再乘档（1.4 档需 109px）
            Layout.fillWidth: true; Layout.minimumWidth: 86
            baseColor: Theme.border
            enabled: missionControl.canDownload && !missionControl.busy
            // 清除飞控侧任务是不可逆操作：误触一次按钮就把
            // 飞控里整条任务抹掉（本地草稿不受影响但需要
            // 重新上传）。弹确认框，与控制页危险操作一致。
            onClicked: clearMissionConfirmDialog.open()
        }
        Connections {
            target: missionControl
            // 上传成功（UploadState.Succeeded = 2）：
            // 此刻飞控内容 = 刚上传的草稿 → 飞控线
            // 快照同步。此后草稿再编辑即与绿线分叉，
            // "未上传的修改"直接可见
            onUploadStateChanged: {
                if (missionControl.uploadState === 2) {
                    app.snapshotFcRoute(app.missionToVariantList())
                    // 上传成功 → 给"切 AUTO 开始执行"引导；
                    // 当前已在 AUTO 时不提示
                    app.uploadAutoPrompt = true
                } else if (missionControl.uploadState === 1) {
                    app.uploadAutoPrompt = false
                }
            }
            // 命令成功（CommandSucceeded = 2）：仅清除
            // 飞控任务时清飞控线（挂起标记区分，设置
            // 当前航点成功不动它）
            onCommandStateChanged: {
                if (app._clearMissionPending
                        && missionControl.commandState === 2) {
                    app._clearMissionPending = false
                    app._fcRoute = []
                    app.fcRouteRev++
                }
            }
            // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
            onMissionDownloaded: {
                // 下载语义 = 以飞控为准覆盖本地，但覆盖前
                // 先给差异预览（P1 2026-11-04）：
                //   ① 飞控空任务不覆盖本地（本地未上传的
                //      编辑不能被"空"清掉）；
                //   ② 本地为空 → 直接采用（没有可丢的内容）；
                //   ③ 本地非空 → 挂起下载内容并弹确认框，
                //      取消时只把飞控线快照刷成实况，
                //      确认时先备份本地到 _draft_backup
                //      （下划线前缀不进载入列表）再覆盖。
                if (waypoints.length === 0) return
                if (missionModel.count === 0) {
                    app.replaceMission(waypoints)
                    app.snapshotFcRoute(waypoints)
                    return
                }
                app.pendingFcWaypoints = waypoints
                app.downloadDiffFcCount = waypoints.length
                app.downloadDiffLocalCount = missionModel.count
                app.downloadDiffCount = app.missionDiffCount(
                            app.missionToVariantList(), waypoints)
                downloadDiffDialog.open()
            }
        }
        Dialog {
            id: clearMissionConfirmDialog
            modal: true
            visible: false
            // 动效（impeccable animate）：模态层开合——
            // 入场淡入+2% 缩放 180ms，退场更快 130ms；
            // 交互不被动画阻塞
            enter: PopupEnterTransition { }
            exit: PopupExitTransition { }
            padding: 16
            background: Rectangle {
                color: Theme.surface
                radius: Theme.radiusCard
                border.width: 1
                border.color: Theme.borderStrong
            }
            contentItem: ColumnLayout {
                implicitWidth: 320
                spacing: Theme.spaceLG
                Text {
                    text: "确认清除飞控任务"
                    font.pixelSize: Theme.fontHeading; font.bold: true
                    color: Theme.textPrimary
                    Layout.fillWidth: true
                }
                Text {
                    text: "将清除飞控内存中的任务航线（本地航线草稿不受影响）。\n该操作不可撤销，确定继续吗？"
                    font.pixelSize: Theme.fontBody
                    color: Theme.textPrimary
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spaceMD
                    Item { Layout.fillWidth: true }
                    ActionButton {
                        text: "取消"
                        implicitHeight: 30
                        Layout.preferredWidth: 88
                        font.pixelSize: Theme.fontBody
                        baseColor: Theme.border
                        onClicked: clearMissionConfirmDialog.close()
                    }
                    // 危险操作主按钮用暗红系，与中性的"取消"拉开层级
                    ActionButton {
                        text: "清除"
                        implicitHeight: 30
                        Layout.preferredWidth: 88
                        font.pixelSize: Theme.fontBody
                        baseColor: Theme.dangerDeep
                        pressedColor: Theme.dangerDeepPressed
                        onClicked: {
                            missionControl.clearMission()
                            app._clearMissionPending = true
                            clearMissionConfirmDialog.close()
                        }
                    }
                }
            }
        }
        // 下载差异预览（P1 2026-11-04）：覆盖本地前把
        // "飞控 / 本地 / 不同"三个数摆出来，避免一按
        // 下载就把本地未上传的编辑静默冲掉。
        Dialog {
            id: downloadDiffDialog
            modal: true
            visible: false
            enter: PopupEnterTransition { }
            exit: PopupExitTransition { }
            padding: 16
            background: Rectangle {
                color: Theme.surface
                radius: Theme.radiusCard
                border.width: 1
                border.color: Theme.borderStrong
            }
            contentItem: ColumnLayout {
                implicitWidth: 340
                spacing: Theme.spaceLG
                Text {
                    text: "下载任务与本地航线不同"
                    font.pixelSize: Theme.fontHeading; font.bold: true
                    color: Theme.textPrimary
                    Layout.fillWidth: true
                }
                Text {
                    text: "飞控 " + app.downloadDiffFcCount + " 点 / 本地 "
                          + app.downloadDiffLocalCount + " 点 / "
                          + app.downloadDiffCount + " 点不同"
                    font.pixelSize: Theme.fontLabel
                    font.family: Theme.fontFamilyMono
                    color: Theme.textPrimary
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                }
                Text {
                    text: "覆盖会以飞控任务为准替换本地航线"
                          + (app.downloadDiffLocalCount > 0
                             ? "（本地现有内容先备份到 _draft_backup）" : "")
                          + "；取消则只更新地图上的飞控线。"
                    font.pixelSize: Theme.fontBody
                    color: Theme.textSecondary
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spaceMD
                    Item { Layout.fillWidth: true }
                    ActionButton {
                        text: "取消（只更新飞控线）"
                        implicitHeight: 30
                        Layout.preferredWidth: 132
                        font.pixelSize: Theme.fontBody
                        baseColor: Theme.border
                        onClicked: {
                            app.snapshotFcRoute(app.pendingFcWaypoints)
                            app.pendingFcWaypoints = []
                            downloadDiffDialog.close()
                        }
                    }
                    ActionButton {
                        text: "覆盖本地"
                        implicitHeight: 30
                        Layout.preferredWidth: 96
                        font.pixelSize: Theme.fontBody
                        baseColor: Theme.accentDeep
                        pressedColor: Theme.accent
                        onClicked: {
                            app.saveMissionAs("_draft_backup")
                            app.replaceMission(app.pendingFcWaypoints)
                            app.snapshotFcRoute(app.pendingFcWaypoints)
                            app.pendingFcWaypoints = []
                            downloadDiffDialog.close()
                        }
                    }
                }
            }
        }
    }

    // ---- 任务传输/命令状态（2026-11-10 polish）----
    // 原先上传/下载/命令三条状态行各自常驻（状态机完成后
    // 不复位），成功后会同屏重复同一句 statusText；重试与
    // 取消又各占一行。收敛为一条状态行 + 行内动作：
    // 优先级 下载中/上传中（带进度）→ 失败 → 最近结果。
    RowLayout {
        id: missionStatusRow
        Layout.fillWidth: true
        spacing: Theme.spacePill
        readonly property bool uploading: missionControl.uploadState === 1
        readonly property bool downloading: missionControl.downloadState === 1
        readonly property bool transferFailed: missionControl.uploadState === 3
                                              || missionControl.downloadState === 3
        readonly property bool anyFailed: transferFailed
                                          || missionControl.commandState === 3
        readonly property bool anyPending: uploading || downloading
                                           || missionControl.commandState === 1
        visible: missionControl.uploadState !== 0
                 || missionControl.downloadState !== 0
                 || missionControl.commandState !== 0

        Text {
            Layout.fillWidth: true
            text: missionStatusRow.downloading
                  ? "下载中 " + missionControl.progressReceived
                    + " / " + missionControl.downloadTotal
                  : missionStatusRow.uploading
                    ? missionControl.statusText + "  "
                      + missionControl.progressSent + " / "
                      + missionControl.progressTotal
                    : missionControl.statusText
            font.pixelSize: Theme.fontLabel
            color: missionStatusRow.anyFailed ? Theme.alarmText
                   : missionStatusRow.anyPending ? Theme.warning
                   : Theme.success
            wrapMode: Text.WordWrap
            elide: Text.ElideRight
        }
        // 主动取消在途传输（上传/下载/命令）
        ActionButton {
            visible: missionControl.busy
            text: "取消传输"
            implicitHeight: app.touchMode ? 44 : 24
            Layout.preferredWidth: Math.round(88 * uiScale)
            Layout.alignment: Qt.AlignVCenter
            baseColor: Theme.border
            pressedColor: Theme.alarmBorder
            onClicked: missionControl.cancelTransfer()
        }
        // 传输失败重试（复用同一门禁与路径，不绕过）
        ActionButton {
            visible: missionStatusRow.transferFailed
                     && ((app.lastMissionTransfer === "upload"
                          && missionControl.uploadState === 3)
                         || (app.lastMissionTransfer === "download"
                             && missionControl.downloadState === 3))
            text: app.lastMissionTransfer === "upload"
                  ? "重试上传" : "重试下载"
            implicitHeight: app.touchMode ? 44 : 24
            Layout.preferredWidth: app.touchMode ? 96 : 84
            font.pixelSize: Theme.fontLabel
            Layout.alignment: Qt.AlignVCenter
            baseColor: Theme.accentDeep
            pressedColor: Theme.accent
            enabled: app.lastMissionTransfer === "upload"
                     ? (missionControl.canUpload
                        && missionModel.count > 0)
                     : missionControl.canDownload
            onClicked: {
                if (app.lastMissionTransfer === "upload")
                    missionControl.uploadMission(
                        app.missionToVariantList())
                else
                    missionControl.downloadMission()
            }
        }
    }

    // 上传成功 → 引导切 AUTO（走 requestControl 确认链路）
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceSM
        visible: app.uploadAutoPrompt
                 && app.vehicle && app.vehicle.heartbeatValid
                 && app.vehicle.flightMode !== "AUTO"
        Text {
            text: "任务已上传 — 切到 AUTO 后飞控才会执行"
            font.pixelSize: Theme.fontLabel
            color: Theme.success
            Layout.fillWidth: true
            elide: Text.ElideRight
        }
        ActionButton {
            text: "切到 AUTO"
            implicitHeight: app.touchMode ? 44 : 26
            Layout.preferredWidth: app.touchMode ? 96 : 84
            font.pixelSize: Theme.fontLabel
            baseColor: Theme.accentDeep
            pressedColor: Theme.accent
            enabled: app.controlActionEnabled("mode")
            onClicked: app.requestControl("mode", "AUTO")
        }
    }

    // ---- 编辑操作行（P1 2026-11-04）----
    // 撤销/重做常驻（历史栈空时置灰）；插入/居中只在
    // 选中航点时出现（"末点插入"没有下一点，不猜延长
    // 方向，故 selected==count 时插入也置灰）。
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill

        ActionButton {
            text: "撤销"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.fillWidth: true
            enabled: app.missionUndoStack.length > 0
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            Accessible.name: "撤销航点编辑（Ctrl+Z）"
            onClicked: app.undoMission()
        }
        ActionButton {
            text: "重做"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.fillWidth: true
            enabled: app.missionRedoStack.length > 0
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            Accessible.name: "重做航点编辑（Ctrl+Shift+Z）"
            onClicked: app.redoMission()
        }
        ActionButton {
            visible: app.selectedWaypoint > 0 && !root.multiMode
            text: "中点插入"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.fillWidth: true
            enabled: app.selectedWaypoint > 0
                     && app.selectedWaypoint < missionModel.count
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            Accessible.name: "在选中航点与下一点之间插入新航点"
            onClicked: app.insertWaypointAtMidpoint()
        }
        ActionButton {
            visible: app.selectedWaypoint > 0 && !root.multiMode
            text: "居中"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.fillWidth: true
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            Accessible.name: "地图居中到选中航点"
            onClicked: app.centerOnSelectedWaypoint()
        }
    }

    // 闭环收尾（2026-11-13 用户需求）：末项不是
    // 返航/降落时给出显式入口——否则任务飞完停在
    // MIS_DONE_BEHAVE（默认悬停），操作员易误以为
    // 会自动回来。已有收尾则整行隐藏（不重复提示）。
    ActionButton {
        Layout.fillWidth: true
        visible: missionModel.count > 0
                 && !app.missionHasLandingTail()
        text: "闭环收尾 — 追加返航（回 Home 降落）"
        implicitHeight: app.szTiny
        font.pixelSize: Theme.fontCaption
        baseColor: Theme.border
        pressedColor: Theme.surfacePressed
        Accessible.name: "在航线末尾追加返航，形成回 Home 降落的闭环"
        onClicked: app.appendHomeReturn()
    }

    // M2 任务执行视图：当前航点 + 段进度 + 到达 ETA
    // （roadmap M2：任务态势从"列表"升级为"进度"）。
    // 数据链：MISSION_CURRENT(当前航点) +
    // NAV_CONTROLLER_OUTPUT(目标距离) + VFR_HUD(地速)。
    // 飞控无激活任务（missionCurrentValid=false）时整块隐藏。
    ColumnLayout {
        Layout.fillWidth: true
        spacing: Theme.spaceXS
        visible: app.vehicle && app.vehicle.missionCurrentValid
                 && app.vehicle.missionTotal > 0

        RowLayout {
            Layout.fillWidth: true
            Text {
                text: "任务执行 · 航点 "
                      + (app.vehicle ? app.vehicle.currentWaypoint : "—")
                      + " / " + (app.vehicle ? app.vehicle.missionTotal : "—")
                font.pixelSize: Theme.fontLabel; font.bold: true
                color: Theme.accent
                Layout.fillWidth: true; elide: Text.ElideRight
            }
            Text {
                // 到达下一航点 ETA：地速 <0.5 m/s（悬停/前摇）
                // 时除法发散，显示 "—" 不给假预估
                text: app.missionEtaText()
                font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
            }
        }
        ProgressBar {
            id: missionProgressBar
            Layout.fillWidth: true
            implicitHeight: 6
            from: 0
            to: Math.max(1, app.vehicle ? app.vehicle.missionTotal : 1)
            value: Math.min(app.vehicle ? app.vehicle.currentWaypoint : 0,
                            to)
            background: Rectangle {
                implicitHeight: 6; radius: 3
                color: Theme.border
            }
            contentItem: Item {
                implicitHeight: 6
                Rectangle {
                    width: parent.width * missionProgressBar.visualPosition
                    height: parent.height; radius: 3
                    color: Theme.accent
                }
            }
        }
    }

    // 航点表。列为 序号 / 命令 / 高度 / 距上一点。
    // 「距上一点」比总长更有用：规划时最常问的是"这一段多长"。
    ListView {
        id: wpListView
        Layout.fillWidth: true
        // 2026-11-18 去滚动改版：吃第二行余量
        //（fillHeight），96 下限保证空态提示可见；
        // 编辑区出现时列表弹性让位（fillHeight），
        // 航点在表内滚动。
        Layout.fillHeight: true
        Layout.minimumHeight: Math.max(96,
            Math.min(160,
                missionModel.count * (app.touchMode ? 44 : 22) + 8))
        clip: true
        model: missionModel
        spacing: Theme.spaceTight

        delegate: Rectangle {
            width: wpListView.width
            // 触摸档行高抬到 44px 热区标准（19mm）：
            // 航点表是飞行中的高频点选目标，鼠标档维持 22px 紧凑密度；
            // UX-PS-01 起 22px 基准随布局密度档缩放（紧凑 18 / 舒适 26），
            // 触摸档固定 44 不参与缩放（热区下限不可破）。
            height: app.touchMode ? 44 : Theme.densityGap(22)
            radius: 2
            // 多选命中（UX-EF-06）：Ctrl/Shift 选择的点用描边 + 底色双编码，
            // 不只靠颜色——描边在深浅/柔雾三主题下都可辨。
            readonly property bool multiSel:
                app.multiSelectedWaypoints
                && app.multiSelectedWaypoints.indexOf(model.seq) >= 0
            // 键盘可达（C2/WCAG 2.1.1）：Tab 进入，回车/空格选中航点
            activeFocusOnTab: true
            border.width: activeFocus || multiSel ? 1 : 0
            border.color: Theme.accent
            Keys.onReturnPressed: app.selectedWaypoint = model.seq
            Keys.onEnterPressed: app.selectedWaypoint = model.seq
            Keys.onSpacePressed: app.selectedWaypoint = model.seq
            // M2：飞控正在执行的航点淡青高亮（与手工选中
            // selection 蓝区分），任务态势一眼可对。
            // #AARRGGBB：QML color 不支持 rgba() 函数语法
            color: (multiSel || app.selectedWaypoint === model.seq)
                   ? Theme.selection
                   : (app.vehicle && app.vehicle.missionCurrentValid
                      && app.vehicle.currentWaypoint === model.seq
                      ? Theme.waypointExecTint : "transparent")

            // 执行航点左缘 accent 色条（色盲下不只靠底色表意）
            Rectangle {
                visible: app.vehicle && app.vehicle.missionCurrentValid
                         && app.vehicle.currentWaypoint === model.seq
                anchors.left: parent.left
                anchors.top: parent.top; anchors.bottom: parent.bottom
                width: 3; radius: 1.5
                color: Theme.accent
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spaceXS; anchors.rightMargin: Theme.spaceXS
                spacing: Theme.spaceSM

                Text { text: model.seq
                       font.pixelSize: Theme.fontCaption; font.family: Theme.fontFamilyMono
                       color: Theme.textSecondary
                       // 序号可到 3 位数，字号放大后 20 固定宽会截
                       Layout.preferredWidth: Math.round(20 * uiScale) }
                Text { text: app.cmdLabel(model.cmd)
                       font.pixelSize: Theme.fontCaption; color: Theme.textPrimary
                       Layout.preferredWidth: 36 }
                Text { text: Number(model.alt).toFixed(0) + " m"
                       font.pixelSize: Theme.fontCaption; font.family: Theme.fontFamilyMono
                       color: Theme.textPrimary; Layout.preferredWidth: 54 }
                Text { text: app.legDistanceText(index)
                       font.pixelSize: Theme.fontCaption; font.family: Theme.fontFamilyMono
                       color: Theme.textSecondary
                       Layout.fillWidth: true; elide: Text.ElideRight }
            }
            MouseArea {
                anchors.fill: parent
                // Ctrl+单击 = 切换多选；Shift+单击 = 从单点锚点整段加入；
                // 普通单击 = 单点选择并清空多选（与桌面表格惯例一致）。
                onClicked: {
                    if (mouse.modifiers & Qt.ControlModifier)
                        app.toggleWaypointMulti(model.seq)
                    else if (mouse.modifiers & Qt.ShiftModifier)
                        app.selectWaypointRange(model.seq)
                    else {
                        app.clearWaypointMulti()
                        app.selectedWaypoint = model.seq
                    }
                }
            }
        }

        Text {
            // 声明在 ListView 内的子项会被重挂到 contentItem，
            // 而空模型时 contentItem 尺寸为 0——必须锚到视图
            // 本身才能居中（S-28，原先 centerIn: parent 会落在
            // 左上角并随内容滚动）
            anchors.centerIn: wpListView
            z: 2
            visible: missionModel.count === 0
            text: "航线为空 — 打开「编辑航线」后单击地图添加航点"
            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
        }
    }

    // ---- 多选批量编辑（UX-EF-06）----
    // 表内 Ctrl+单击切换、Shift+单击整段；≥2 点显示批量区（单点属性区
    // 让位，避免"到底改哪几个点"的歧义）。每个批量动作在 main.qml 只
    // pushMissionUndo 一次 = 一步撤销。
    Rectangle {
        Layout.fillWidth: true
        Layout.topMargin: Theme.spaceXS
        height: 1
        color: Theme.border
        visible: root.multiMode
    }
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill
        visible: root.multiMode
        Text {
            text: "已选 " + app.multiSelectedWaypoints.length + " 点 · 批量编辑"
            font.pixelSize: Theme.fontLabel; font.bold: true
            color: Theme.textPrimary
            Layout.fillWidth: true; elide: Text.ElideRight
        }
        ActionButton {
            text: "清除选择"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 84 : Math.round(64 * uiScale)
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            onClicked: app.clearWaypointMulti()
        }
    }
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill
        visible: root.multiMode
        Text { text: "批量高度"
               font.pixelSize: Theme.fontCaption; color: Theme.textSecondary }
        ThemeField {
            id: batchAltField
            Layout.fillWidth: true
            placeholderText: "相对高度（米）"
            text: "50"
        }
        ActionButton {
            text: "应用"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 64 : Math.round(40 * uiScale)
            baseColor: Theme.accentDeep
            pressedColor: Theme.accent
            enabled: app.multiSelectedWaypoints.length >= 2
                     && batchAltField.text.trim() !== ""
                     && !isNaN(parseFloat(batchAltField.text))
                     && parseFloat(batchAltField.text) >= 0
                     && parseFloat(batchAltField.text) <= 500
            Accessible.name: "把批量高度应用到已选航点"
            onClicked: app.batchSetWaypointAlt(app.multiSelectedWaypoints,
                                               parseFloat(batchAltField.text))
        }
        ActionButton {
            text: "批量删除"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 84 : Math.round(56 * uiScale)
            baseColor: Theme.dangerDeep
            pressedColor: Theme.dangerDeepPressed
            Accessible.name: "删除已选航点"
            onClicked: app.batchDeleteWaypoints(app.multiSelectedWaypoints)
        }
    }
    // 结构操作（反向/闭合）不依赖多选：航线 ≥2 点时常显，1 键完成。
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill
        visible: missionModel.count >= 2
        ActionButton {
            text: "航线反向"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.fillWidth: true
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            Accessible.name: "倒序排列全部航点"
            onClicked: app.reverseMissionOrder()
        }
        ActionButton {
            text: app.missionIsClosed() ? "已闭合" : "闭合航线"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.fillWidth: true
            enabled: !app.missionIsClosed()
            baseColor: Theme.border
            pressedColor: Theme.surfacePressed
            Accessible.name: "在航线末尾补首点，形成闭合环"
            onClicked: app.closeMissionLoop()
        }
    }

    // 选中航点编辑区（2026-11-10 polish）：分隔线与航点表
    // 切开；标题行承担区块标题与"删除"入口，命令按钮行
    // 只留类型选择（原先 8 个按钮挤一行，触摸档会溢出）。
    Rectangle {
        Layout.fillWidth: true
        Layout.topMargin: Theme.spaceXS
        height: 1
        color: Theme.border
        visible: app.selectedWaypoint > 0 && !root.multiMode
    }
    // 标题行：航点号 + 删除（危险操作与类型按钮分开放）
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill
        visible: app.selectedWaypoint > 0 && !root.multiMode

        Text {
            text: "航点 " + app.selectedWaypoint + " · 属性"
            font.pixelSize: Theme.fontLabel
            font.bold: true
            color: Theme.textPrimary
            Layout.fillWidth: true
            elide: Text.ElideRight
        }
        // 删除按钮。原先只有 Delete/Backspace 快捷键：
        // ① 没有可见入口，操作员不知道能删（发现性问题）
        // ② 将来若改用触摸屏，没有任何办法删除航点
        // 取消确认对话框：删掉一个航点代价很小且可重建，
        // 每次都弹确认反而让正常操作变累赘。
        ActionButton {
            text: "删除"
            implicitHeight: app.szTiny
            font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 64 : Math.round(40 * uiScale)
            baseColor: Theme.dangerDeep
            pressedColor: Theme.dangerDeepPressed
            onClicked: app.deleteSelectedWaypoint()
        }
    }
    // 类型行：命令类型用按钮而非下拉框（只有五项，全展开
    // 比"点开再选"少一次操作，当前类型始终可见）。
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill
        visible: app.selectedWaypoint > 0 && !root.multiMode

        Text { text: "类型"
               font.pixelSize: Theme.fontCaption; color: Theme.textSecondary }

        Repeater {
            model: app.cmdTable
            delegate: ActionButton {
                text: modelData.label
                implicitHeight: app.szTiny
                font.pixelSize: Theme.fontCaption
                Layout.preferredWidth: app.touchMode ? 64 : Math.round(40 * uiScale)
                baseColor: app.selectedCmd === modelData.cmd
                           ? app.accentColor : Theme.border
                // 按压色随底色走（与图表窗口档按钮同款）
                pressedColor: app.selectedCmd === modelData.cmd
                              ? Theme.accentBright : Theme.surfacePressed
                onClicked: app.setSelectedCmd(modelData.cmd)
            }
        }

        // 宽度 40 与步进按钮一致：36px 减 16px 内边距只剩
        // 20px 内容区，两个汉字约需 22px，会被 elide 截成单字。
    }

    // 高度步进。用 ±10 / ±50 而不是文本框：
    // 现场不易输错，也不必处理输入校验与虚拟键盘。
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill
        visible: app.selectedWaypoint > 0 && !root.multiMode

        Text { text: "相对高度"
               font.pixelSize: Theme.fontCaption; color: Theme.textSecondary }
        ActionButton {
            text: "−50"; implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 64 : Math.round(40 * uiScale)
            baseColor: Theme.border
            onClicked: app.stepSelectedAlt(-50)
        }
        ActionButton {
            text: "−10"; implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 64 : Math.round(40 * uiScale)
            baseColor: Theme.border
            onClicked: app.stepSelectedAlt(-10)
        }
        Text {
            text: app.selectedAlt.toFixed(0) + " m"
            font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
            color: Theme.textPrimary
            Layout.preferredWidth: app.touchMode ? 76 : Math.round(56 * uiScale)
            horizontalAlignment: Text.AlignHCenter
        }
        ActionButton {
            text: "+10"; implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 64 : Math.round(40 * uiScale)
            baseColor: Theme.border
            onClicked: app.stepSelectedAlt(10)
        }
        ActionButton {
            text: "+50"; implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            Layout.preferredWidth: app.touchMode ? 64 : Math.round(40 * uiScale)
            baseColor: Theme.border
            onClicked: app.stepSelectedAlt(50)
        }
        Item { Layout.fillWidth: true }
    }

    // 设置当前航点：让飞控从选中航点继续执行任务
    //（MAV_CMD_DO_SET_MISSION_CURRENT）。这是飞行中命令，
    // 影响真实飞机的任务进程，走确认对话框（与清除任务同级防护）。
    // seq 0 是 home 占位不可选（编辑行 visible 门禁已排除）。
    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.spacePill
        visible: app.selectedWaypoint > 0 && !root.multiMode

        ActionButton {
            text: "从此航点继续"
            implicitHeight: app.szTiny; font.pixelSize: Theme.fontCaption
            // 6 汉字（66px）+ 16px 内边距；触摸档宽度同步抬升，
            // 字号随档放大后宽度再乘 uiScale（1.4 档 6 字需 109px）
            Layout.preferredWidth: app.touchMode ? Math.round(96 * uiScale) : 88
            baseColor: Theme.border
            enabled: missionControl.canDownload && !missionControl.busy
            onClicked: setCurrentItemConfirmDialog.open()
        }
        // 2026-11-18 紧凑改版：按钮语义已自明
        //（"从此航点继续"），行为说明文字删除
    }

    Dialog {
        id: setCurrentItemConfirmDialog
        modal: true
        visible: false
        enter: PopupEnterTransition { }
        exit: PopupExitTransition { }
        padding: 16
        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusCard
            border.width: 1
            border.color: Theme.borderStrong
        }
        contentItem: ColumnLayout {
            implicitWidth: 320
            spacing: Theme.spaceLG
            Text {
                text: "确认从航点 " + app.selectedWaypoint + " 继续？"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
                Layout.fillWidth: true
            }
            Text {
                text: "飞行中的飞机将中止当前航段，直接飞向航点 "
                      + app.selectedWaypoint + " 并继续执行后续任务。\n"
                      + "请确认飞机位置适合切换航线。"
                font.pixelSize: Theme.fontBody
                color: Theme.textPrimary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceMD
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: "取消"
                    implicitHeight: 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.border
                    onClicked: setCurrentItemConfirmDialog.close()
                }
                // 主操作按钮：accentDeep 底（与控制确认同级惯例）
                ActionButton {
                    text: "继续"
                    implicitHeight: 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.accentDeep
                    pressedColor: Theme.accent
                    onClicked: {
                        missionControl.setCurrentItem(app.selectedWaypoint)
                        setCurrentItemConfirmDialog.close()
                    }
                }
            }
        }
    }
}   // 航线页根布局（S-43 拆分自 main.qml）
