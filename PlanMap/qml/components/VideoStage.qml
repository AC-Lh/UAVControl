import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12

// 图传舞台（2026-12-14 自 main.qml 拆出，巨石拆分第七批）：画面 Image +
// 悬浮拖拽/回停靠动画 + 四角叠层 chip（状态/预设/质量/录像/连接/全屏）
// + 空态引导 + 视频 HUD 叠层（HDG/ALT/GS + 迷你 PFD）。
//
// 这是全库唯一「三挂载点动态换父」的组件：停靠右栏第一行视频宿主 /
// 互换态左栏 / 悬浮到窗口 contentItem。换父行为与 floatW/H 几何完全由
// 本组件掌管，但 parent 绑定写在 main.qml 实例化处——三个挂载点都是
// main.qml 的 id，组件内看不到；这里只经 dockSlot / swappedSlot 消费。
//
// 拆分约定：不持有业务状态（悬浮态/互换态/全屏态/遥测/HUD 读数全在
// host），图传流 videoStream、链路 linkManager 是 C++ 上下文属性可直用；
// 「去设置」经 videoSettingsRequested 信号回 main.qml 调设置页。

Rectangle {
    id: videoContainer

    // ---- 拆分注入（2026-12-14 第七批：整块自 main.qml 拆出）----
    // main.qml 根对象：悬浮/停靠状态、互换态、全屏态、触摸/缩放档、画幅比、
    // HUD 读数与动作入口（录像/连接/预设名）都在主机；本组件不出现
    // main.qml 的 root id。
    property var host: null
    // 换父目标与投放判定（跨组件不可见的三个 id）：
    //   dockSlot    = 右栏第一行视频宿主（main.qml 的 rightTopArea.videoHost）
    //   swappedSlot = 互换态左栏（main.qml 的 leftPanel）
    //   dropZone    = 右栏容器（main.qml 的 rightPanel，松手投放判定）
    // 实际换父写在 main.qml 实例化处（那里三个 id 可见），本组件只消费。
    property Item dockSlot: null
    property Item swappedSlot: null
    property Item dropZone: null
    // 折叠态（原 rightPanel.videoCollapsed；恒 false，保留与折叠恢复方案兼容）
    property bool videoCollapsed: false
    // 「上次使用」图传地址（原 appSettings.videoLastUrl，appSettings 是 main.qml 的 id）
    property string videoLastUrl: ""
    // 图传配置入口（原 settingsPage.openPage("video")）：设置页 id 在主文件，
    // 经信号回主文件打开，组件不直接持有设置页。
    signal videoSettingsRequested()
    // 触摸档/缩放档/换父状态本地快照：host 注入后实时跟随，判空只兜首帧
    readonly property bool touchMode: host ? host.touchMode : false
    readonly property real uiScale: host ? host.uiScale : 1.0
    readonly property bool contentSwapped: host ? host.contentSwapped : false
    readonly property bool videoFullscreen: host ? host.videoFullscreen : false
    readonly property bool videoFloating: host ? host.videoFloating : false
    readonly property bool videoDocking: host ? host.videoDocking : false
    // 画幅比（2026-12-15 修复）：main.qml 的 streamAspect 原直读本文件的
    // videoImage 隐式尺寸，拆分后该 id 跨文件不可见——启动即报
    // "ReferenceError: videoImage is not defined"，视频区比例永久回退 1/3。
    // 帧原生尺寸只在本文件可见，经本属性上抛给 host。
    readonly property real streamAspect: videoImage.implicitHeight > 0
        ? videoImage.implicitWidth / videoImage.implicitHeight : 0
    width: (videoFloating || videoDocking) ? floatW : parent.width
    height: (videoFloating || videoDocking) ? floatH : parent.height
    // 停靠态恒 x=y=0（换父归位时命令式清零，见 dockNow/归位 ScriptAction）
    color: Theme.bgDeep
    clip: true
    radius: (videoFloating || videoDocking) ? Theme.radiusControl : 0
    border.width: (videoFloating || videoDocking) ? 1 : 0
    border.color: Theme.borderStrong

    // 悬浮几何（仅悬浮/归位动画期消费）。起拖时由 undockVideo() 按地图区
    // 比例给初值——停靠槽位只有 ~200px 高，拖出去那么小没有观察价值。
    // 2026-12-28 用户需求：悬浮态可自由缩放，故 floatW/H 同时是缩放真相；
    // 最小尺寸防缩到读不出画面，触摸档随 uiScale 放宽手柄操作空间。
    property real floatW: 480
    property real floatH: 270
    readonly property real minFloatW: Math.round(240 * (touchMode ? Math.max(1.0, uiScale) : 1))
    readonly property real minFloatH: Math.round(160 * (touchMode ? Math.max(1.0, uiScale) : 1))

    // 拖出右栏：按画幅比给悬浮尺寸（无流回退 16:9），中心对准原停靠位。
    // 注意先读停靠几何再置 videoFloating（换父后 parent.width 语义已变）。
    function undockVideo() {
        if (videoDocking) return
        var g = mapToItem(host.contentItem, 0, 0)
        var cx = g.x + width / 2, cy = g.y + height / 2
        var w = Math.max(320, Math.min(host.width * 0.4, 640))
        var h = host.streamAspect > 0 ? w / host.streamAspect
                                      : Math.round(w * 9 / 16)
        h = Math.min(h, host.height * 0.5)
        host.videoFloating = true
        floatW = Math.round(w); floatH = Math.round(h)
        x = Math.round(cx - w / 2); y = Math.round(cy - h / 2)
        clampFloatPos()
    }
    // 钳制在窗口范围内（悬浮态 parent 是 contentItem，坐标即窗口内容区）。
    // 缩窗时同步收窄浮窗尺寸，避免窗口比浮窗小导致浮窗越出可视区。
    function clampFloatPos() {
        if (!videoDocking) {
            floatW = Math.max(Math.min(minFloatW, host.width),
                              Math.min(floatW, host.width))
            floatH = Math.max(Math.min(minFloatH, host.height),
                              Math.min(floatH, host.height))
        }
        x = Math.max(0, Math.min(x, host.width - width))
        y = Math.max(0, Math.min(y, host.height - height))
    }
    // 悬浮窗口自由缩放（2026-12-28 用户需求）：宽高各自独立，固定对边/对角，
    // 不锁视频画幅比——画面仍由 Image.PreserveAspectFit 等比适配留暗底，
    // 不拉伸变形。dx/dy 为相对按下点的位移，sx/sy/sw/sh 为按下瞬间几何。
    function resizeFloat(edges, dx, dy, sx, sy, sw, sh) {
        if (!videoFloating || videoDocking) return
        var nx = sx, ny = sy
        var nw = sw, nh = sh
        if (edges.indexOf("w") >= 0 || edges.indexOf("e") >= 0) {
            nw = Math.max(minFloatW, sw + (edges.indexOf("e") >= 0 ? dx : -dx))
            if (edges.indexOf("e") >= 0) nw = Math.min(nw, host.width - sx)
            else { nw = Math.min(nw, sx + sw); nx = sx + sw - nw }
        }
        if (edges.indexOf("n") >= 0 || edges.indexOf("s") >= 0) {
            nh = Math.max(minFloatH, sh + (edges.indexOf("s") >= 0 ? dy : -dy))
            if (edges.indexOf("s") >= 0) nh = Math.min(nh, host.height - sy)
            else { nh = Math.min(nh, sy + sh); ny = sy + sh - nh }
        }
        floatW = Math.round(Math.min(nw, host.width))
        floatH = Math.round(Math.min(nh, host.height))
        x = Math.round(Math.max(0, Math.min(nx, host.width - floatW)))
        y = Math.round(Math.max(0, Math.min(ny, host.height - floatH)))
    }
    // 画面中心是否落在 item 边界内（松手判定/投放高亮共用）
    function centerInRect(item) {
        var c = mapToItem(host.contentItem, width / 2, height / 2)
        var r = item.mapToItem(host.contentItem, 0, 0)
        return c.x >= r.x && c.x <= r.x + item.width
            && c.y >= r.y && c.y <= r.y + item.height
    }
    // 松手判定：中心在右栏 → 回停靠动画；否则钳位保持悬浮
    function finishDrop() {
        if (centerInRect(dropZone)) { dockBack(); return }
        clampFloatPos()
    }
    // 回停靠：240ms OutCubic（项目动效档）把 x/y/floatW/floatH 归位到
    // 停靠槽位几何（dockSlot；宽高经 floatW/H 绑定驱动，
    // 不命令式写 width/height，保住停靠态的布局绑定）。动画结束才换父清零。
    function dockBack() {
        if (videoDocking) return
        host.videoDocking = true
        host.videoDragOverDock = false
        var slot = dockSlot
        var r = slot.mapToItem(host.contentItem, 0, 0)
        dockAnimX.to = r.x;              dockAnimY.to = r.y
        dockAnimW.to = slot.width;       dockAnimH.to = slot.height
        dockBackAnim.start()
    }
    // 瞬时归位（互换按钮守卫用）：悬浮/归位中先无条件回右栏槽位再互换，
    // 两个换父系统不能叠加——互换态的视频槽在左栏，悬浮面板盖在互换后
    // 的地图上没有意义。命令式清零与换父同一事件同步完成，无中间帧。
    function dockNow() {
        dockBackAnim.stop()
        host.videoDocking = false
        x = 0; y = 0
        host.videoFloating = false
    }

    SequentialAnimation {
        id: dockBackAnim
        ParallelAnimation {
            NumberAnimation { id: dockAnimX; target: videoContainer; property: "x"
                              duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic }
            NumberAnimation { id: dockAnimY; target: videoContainer; property: "y"
                              duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic }
            NumberAnimation { id: dockAnimW; target: videoContainer; property: "floatW"
                              duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic }
            NumberAnimation { id: dockAnimH; target: videoContainer; property: "floatH"
                              duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic }
        }
        ScriptAction {
            script: {
                videoContainer.x = 0
                videoContainer.y = 0
                host.videoFloating = false
                host.videoDocking = false
            }
        }
    }

    // ============ 悬浮拖拽 MouseArea ============
    // 垫在画面上、所有角标按钮之下（声明顺序在状态 chip/连接按钮/HUD
    // 之前）——chip 与按钮的点击不受影响，画面空白处即可起拖。
    // Qt 5.12 信号处理无参数注入，用隐式 mouse 对象。
    // 跟随用绝对定位：每帧把鼠标映射到 contentItem 坐标，减去抓取偏移
    // 直接给 x/y——增量式跟随（x += Δ）在钳位边界会累积漂移，绝对式不会。
    // 阈值起拖：按下位移超阈值才换父（鼠标 8px / 触摸 16px），区分"拖动"
    // 与"误碰"；undockVideo 保持左上角锚定，抓取偏移在换父前后连续。
    MouseArea {
        id: videoDragArea
        anchors.fill: parent
        enabled: !contentSwapped && !videoDocking
        cursorShape: dragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor
        property point grabOffset
        property bool dragging: false
        onPressed: { grabOffset = Qt.point(mouse.x, mouse.y) }
        onPositionChanged: {
            if (!videoFloating) {
                var d = Math.abs(mouse.x - grabOffset.x)
                      + Math.abs(mouse.y - grabOffset.y)
                if (d > (touchMode ? 16 : 8)) videoContainer.undockVideo()
                return
            }
            dragging = true
            var gm = mapToItem(host.contentItem, mouse.x, mouse.y)
            videoContainer.x = Math.round(gm.x - grabOffset.x)
            videoContainer.y = Math.round(gm.y - grabOffset.y)
            videoContainer.clampFloatPos()
            host.videoDragOverDock =
                videoContainer.centerInRect(dropZone)
        }
        onReleased: {
            var wasDragging = dragging
            dragging = false
            host.videoDragOverDock = false
            if (videoFloating && wasDragging) videoContainer.finishDrop()
        }
        onCanceled: {
            dragging = false
            host.videoDragOverDock = false
            if (videoFloating) videoContainer.clampFloatPos()
        }
    }

    // M5 图传显示：RTSP→RTP→FFmpeg 解码链（videoStream context property）。
    // 每解出一帧 frameId 递增，source 尾部随之变化触发 Image 重新请求
    // provider 取新帧（QML Image 对相同 URL 不重新请求）。无流时回空串，
    // videoCollapsed（见 rightPanel）随之折叠。
    Image { id: videoImage; anchors.fill: parent
            source: videoStream.streaming
                    ? "image://video/" + videoStream.frameId : ""
            fillMode: Image.PreserveAspectFit
            // 每帧都是唯一 URL：缓存在这里只会逐帧塞入新条目并淘汰旧纹理
            //（QQuickPixmapCache 有容量上限，30fps 下纯属抖动），且回放页
            // 已用同一做法。provider 端持有最新帧，重取不产生额外解码。
            cache: false
            visible: source != "" }

    // ============ 悬浮窗口缩放手柄（2026-12-28 用户需求）============
    // 六向：四边中点 + 底部两角。顶部两角让位左上预设与右上质量/录像 chip
    //（本块声明在 chip 之前，chip 优先拿点击，互不抢事件）；宽高各自独立
    // 自由调节，画面由 Image.PreserveAspectFit 等比适配留暗底、不拉伸。
    // 视觉克制且与空态取景括号同族：常显 overlayBorder 细线/L 形角标，
    // hover 或缩放中切 accent，无装饰动画。
    Item {
        id: resizeHandles
        anchors.fill: parent
        visible: videoFloating && !videoDocking && !videoCollapsed
        readonly property real edge: touchMode ? 16 : 10
        readonly property real corner: touchMode ? 28 : 18
        property string activeEdges: ""

        Repeater {
            model: [
                { edges: "n",  isCorner: false },
                { edges: "s",  isCorner: false },
                { edges: "w",  isCorner: false },
                { edges: "e",  isCorner: false },
                { edges: "sw", isCorner: true  },
                { edges: "se", isCorner: true  }
            ]
            MouseArea {
                id: handle
                readonly property string edges: modelData.edges
                readonly property bool isCorner: modelData.isCorner
                readonly property real hw: isCorner ? resizeHandles.corner : resizeHandles.edge
                readonly property real hh: isCorner ? resizeHandles.corner : resizeHandles.edge
                readonly property bool active: resizeHandles.activeEdges === edges
                x: edges.indexOf("w") >= 0 ? 0
                 : edges.indexOf("e") >= 0 ? resizeHandles.width - hw
                 : (resizeHandles.width - hw) / 2
                y: edges.indexOf("n") >= 0 ? 0
                 : edges.indexOf("s") >= 0 ? resizeHandles.height - hh
                 : (resizeHandles.height - hh) / 2
                width: (edges === "n" || edges === "s")
                       ? Math.max(24, Math.min(resizeHandles.width / 2, 48)) : hw
                height: (edges === "e" || edges === "w")
                        ? Math.max(24, Math.min(resizeHandles.height / 2, 48)) : hh
                hoverEnabled: true
                preventStealing: true
                cursorShape: edges === "n" || edges === "s" ? Qt.SizeVerCursor
                           : edges === "e" || edges === "w" ? Qt.SizeHorCursor
                           : Qt.SizeBDiagonalCursor
                property point startScene
                property real startX: 0
                property real startY: 0
                property real startW: 0
                property real startH: 0

                onPressed: {
                    startScene = mapToItem(host.contentItem, mouse.x, mouse.y)
                    startX = videoContainer.x; startY = videoContainer.y
                    startW = floatW; startH = floatH
                    resizeHandles.activeEdges = edges
                }
                onPositionChanged: {
                    if (!pressed) return
                    var cur = mapToItem(host.contentItem, mouse.x, mouse.y)
                    videoContainer.resizeFloat(edges, cur.x - startScene.x,
                                               cur.y - startScene.y,
                                               startX, startY, startW, startH)
                }
                onReleased: resizeHandles.activeEdges = ""
                onCanceled: resizeHandles.activeEdges = ""

                // 四边中点：细短线；四角：细 L 形角标
                Rectangle {
                    visible: !handle.isCorner
                    anchors.centerIn: parent
                    width: handle.edges === "e" || handle.edges === "w" ? 2 : 20
                    height: handle.edges === "e" || handle.edges === "w" ? 20 : 2
                    color: handle.active || handle.containsMouse
                           ? Theme.accent : Theme.overlayBorder
                }
                Item {
                    anchors.fill: parent
                    visible: handle.isCorner
                    Rectangle {
                        width: 12; height: 2
                        x: handle.edges.indexOf("w") >= 0 ? 0 : parent.width - width
                        y: handle.edges.indexOf("n") >= 0 ? 0 : parent.height - height
                        color: handle.active || handle.containsMouse
                               ? Theme.accent : Theme.overlayBorder
                    }
                    Rectangle {
                        width: 2; height: 12
                        x: handle.edges.indexOf("w") >= 0 ? 0 : parent.width - width
                        y: handle.edges.indexOf("n") >= 0 ? 0 : parent.height - height
                        color: handle.active || handle.containsMouse
                               ? Theme.accent : Theme.overlayBorder
                    }
                }
            }
        }
    }

    // 空占位角标：无流时标识"这是什么区"；有流后画面本身即身份，
    // 常驻角标盖在画面上是纯噪音（P-distill 减法）。视频全屏时同样
    // 隐藏（P1-1）：左上角让位给全屏安全条，"这是什么区"的标识在
    // 独占全屏下没有信息价值。
    // 左上角标排（impeccable layout 修复"图层重叠"）：占位角标与状态
    // chip 原本锚在同一点（父左上+同边距），无流态两者同时可见即重叠。
    // 收进同一 RowLayout 水平排开——不可见项自动跳位，有流/无流/全屏
    // 三态都不重叠、不漂移。
    RowLayout {
        anchors.left: parent.left; anchors.top: parent.top
        anchors.margins: Theme.spaceXS
        spacing: Theme.spaceXS

        // 固定暗玻璃组（overlayDark/overlayBorder/overlayForeground/
        // overlayText，不随主题翻转——AGENTS 视频叠层约定）：随主题的
        // overlay 在浅色主题是白玻璃，压视频区浅灰底上白字直接消失。
        // radius 与顶栏状态 chip 同语义对齐为 4。
        Rectangle {
            id: videoStatusBox
            // 仅连接失败时显示（保留失败诊断入口）：正常未连接/已连接
            // 不再显示状态标签——画面中央空态文字已提示"未接入"，角标
            // 冗余（2026-12-07 界面优化）。
            visible: !videoStream.streaming
                     && videoStream.failureKind !== "none"
                     && !videoFullscreen
            width: videoStatusText.width + 12; height: videoStatusText.height + 6
            radius: 4; color: Theme.overlayDark
            // 状态双通道（文字 + 描边色）：字面"未连接/statusText" +
            // 描边 success/中性。字色恒用固定浅色——随主题的
            // textSecondary/success 在浅色主题视频区叠层上对比不足。
            activeFocusOnTab: true
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent
                          : videoStream.streaming ? Theme.success
                          : Theme.overlayBorder
            Keys.onReturnPressed: videoStatusMouse.clicked()
            Keys.onEnterPressed: videoStatusMouse.clicked()
            Keys.onSpacePressed: videoStatusMouse.clicked()
            Accessible.role: Accessible.Button
            Accessible.name: videoStream.failureKind !== "none"
                             && !videoStream.streaming
                             ? "图传连接失败，点击查看原因与处置建议"
                             : "图传状态，点击修改图传地址"
            Accessible.onPressAction: videoStatusMouse.clicked()
            Text { id: videoStatusText; anchors.centerIn: parent
                   width: Math.min(implicitWidth,
                                   Math.round(360 * uiScale))
                   elide: Text.ElideRight
                   text: videoStream.statusText; font.pixelSize: Theme.fontLabel
                   color: Theme.overlayText }
            // 失败时点状态开诊断弹层（原因 + 建议 + 重试/去设置）；
            // 正常态仍直达设置页图传分类（配置统一入口）
            MouseArea {
                id: videoStatusMouse
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    if (videoStream.failureKind !== "none"
                            && !videoStream.streaming)
                        videoFailurePopup.open()
                    else
                        videoSettingsRequested()
                }
            }

            // ER-02 失败诊断弹层已拆入 components/VideoFailurePopup.qml
            //（2026-12-14）：failureKind/failureHint 仍来自 VideoController，
            //「去设置」经信号回 main.qml 的 settingsPage。
            VideoFailurePopup {
                id: videoFailurePopup
                // 本组件根属性就叫 host，写 `host: host` 的 RHS 会解析到
                // 子对象自己的同名属性（自引用绑定环，启动报 Binding loop）。
                host: videoContainer.host
                onVideoSettingsRequested: videoContainer.videoSettingsRequested()
            }
        }

        // 图传预设快切（G1，2026-12-03）：带框主流等预设一步
        // 切换——选中即重建流，不必进设置页改地址再连接。这是纯动作
        // 入口，不是配置层：地址/预设的增删改仍在「系统设置 → 图传」。
        // 全屏态隐藏让位左上 fullscreenSafetyBar（z=30），与状态 chip
        // 同一判据；停靠态同样可见（飞行中最常用的切换场景）。
        Rectangle {
            id: videoPresetButton
            visible: !videoFullscreen && !videoCollapsed
            width: videoPresetButtonRow.width + 12
            height: touchMode ? 44 : 24
            radius: 4; color: Theme.overlayDark
            // MI-01：可点叠层 chip 统一悬停描边（只改描边，不提亮底色）
            property bool hovered: false
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent
                        : (hovered ? Theme.overlayForeground : Theme.overlayBorder)
            Behavior on border.color { ColorAnimation { duration: 100 } }
            activeFocusOnTab: true
            Keys.onReturnPressed: videoPresetButton.toggle()
            Keys.onEnterPressed: videoPresetButton.toggle()
            Keys.onSpacePressed: videoPresetButton.toggle()
            Accessible.role: Accessible.Button
            Accessible.name: "图传预设，当前 " + videoPresetButton.currentName()
                             + "，回车展开预设列表"
            Accessible.onPressAction: videoPresetButton.toggle()

            function currentName() {
                var n = host.videoPresetName()
                return n !== "" ? n : "图传源"
            }
            function toggle() {
                if (videoPresetPopup.opened) videoPresetPopup.close()
                else videoPresetPopup.open()
            }

            Row {
                id: videoPresetButtonRow
                anchors.centerIn: parent
                spacing: Theme.spacePill
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: videoPresetButton.currentName()
                    font.pixelSize: Theme.fontLabel
                    color: Theme.overlayForeground
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "▾"
                    font.pixelSize: Theme.fontLabel
                    color: Theme.overlayText
                }
            }
            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onContainsMouseChanged: videoPresetButton.hovered = containsMouse
                onClicked: videoPresetButton.toggle()
            }

            // G1 图传预设快切弹层已拆入 components/VideoPresetPopup.qml
            //（2026-12-14）：预设数据（videoPresetsByMru）与切换入口仍归
            // main.qml，appSettings 的「上次使用」地址经 lastUrl 注入。
            VideoPresetPopup {
                id: videoPresetPopup
                // 同上：host 必须限定到本组件根，否则自引用
                host: videoContainer.host
                lastUrl: videoLastUrl
            }
        }
    }

    // 视频区右上 chip 行（2026-10-27 收编：录制 + 连接同锚进 Row，
    // AGENTS"同锚点多 chip 必须收进 Row"惯例）。
    Row {
        id: videoTopRightChips
        anchors.right: parent.right; anchors.top: parent.top
        anchors.margins: Theme.spaceXS
        spacing: Theme.spaceXS

        // 链路/图传质量常显（G5，2026-12-03；2026-12-28 删减）：
        // 解码帧率 + 端到端延迟两项。原三项里的 RTT 是数传链路读数，
        // 压在图传画面上语义错位且加宽顶条——链路页签已有完整展示，
        // 此处移除（不丢功能）。数值全部来自 C++ 单一真相
        //（videoStream.decodeFps / videoStream.latencyMs）；无数据
        // 显示 "—"，不伪装 0。实测延迟不加 "≈"（估测口径在链路页）。
        Rectangle {
            id: videoQualityChip
            visible: !videoCollapsed
            width: videoQualityRow.width + 12
            height: touchMode ? 44 : 24
            radius: 4; color: Theme.overlayDark
            border.width: 1; border.color: Theme.overlayBorder
            // V5 口径说明：悬浮提示区分实测/估算，与链路页同源
            ToolTip.visible: videoQualityHover.containsMouse
            ToolTip.delay: 400
            ToolTip.text: "帧率：图传解码帧率\n"
                          + "延迟：Pi 采集 → 地面解码（时钟同步实测）\n"
                          + "— = 暂无数据"

            Row {
                id: videoQualityRow
                anchors.centerIn: parent
                spacing: Theme.spacePill
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: videoStream.streaming
                          ? videoStream.decodeFps + "fps" : "—"
                    font.pixelSize: Theme.fontCaption
                    font.family: Theme.fontFamilyMono
                    color: Theme.overlayText
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "·"
                    font.pixelSize: Theme.fontCaption
                    color: Theme.overlayBorder
                }
                // UX-MI-04：端到端延迟同规则（>300ms 且 ×3 跳变）
                Item {
                    id: latencyReadout
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: latencyText.implicitWidth + 4
                    implicitHeight: latencyText.implicitHeight
                    property real lastLatency: -1

                    ValueFlash {
                        id: latencyFlash
                        anchors.fill: parent
                    }
                    Text {
                        id: latencyText
                        anchors.centerIn: parent
                        text: "延迟 " + (videoStream.latencyMs >= 0
                                         ? Math.round(videoStream.latencyMs) + "ms" : "—")
                        font.pixelSize: Theme.fontCaption
                        font.family: Theme.fontFamilyMono
                        color: Theme.overlayText
                    }
                    Connections {
                        target: videoStream
                        onStatsChanged: {
                            var v = videoStream.latencyMs
                            if (v > 0 && latencyReadout.lastLatency > 300
                                    && v > 300
                                    && v > latencyReadout.lastLatency * 3
                                    && latencyFlash)
                                latencyFlash.flash(Theme.warning)
                            else if (v > 0 && latencyReadout.lastLatency > 300
                                     && v * 3 < latencyReadout.lastLatency
                                     && latencyFlash)
                                latencyFlash.flash(Theme.success)
                            if (v > 0)
                                latencyReadout.lastLatency = v
                        }
                    }
                }
            }
            MouseArea {
                id: videoQualityHover
                anchors.fill: parent
                hoverEnabled: true
                // 只做悬浮说明，不抢任何点击（本 chip 是纯读数）
                acceptedButtons: Qt.NoButton
            }
        }

        // 图传录像按钮（2026-10-27 视频回放）：手动开关，有流且解码
        // 库可用才显示。录制中红点呼吸 + 计时。TS 直写/mux 由
        // VideoRecorder 按链路自动选择；断流自动收口（resetPipeline
        // 联动），未等到任何数据不落空文件。
        Rectangle {
            id: videoRecButton
            visible: videoStream.streaming && videoStream.decoderAvailable
            width: videoRecRow.width + 16
            height: touchMode ? 44 : 24
            radius: 4; color: Theme.overlayDark
            activeFocusOnTab: true
            property bool hovered: false
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent
                        : (hovered || videoStream.recorder.recording
                           ? Theme.overlayForeground : Theme.overlayBorder)
            Behavior on border.color { ColorAnimation { duration: 100 } }
            Keys.onReturnPressed: host.toggleVideoRecording()
            Keys.onEnterPressed: host.toggleVideoRecording()
            Keys.onSpacePressed: host.toggleVideoRecording()
            Accessible.role: Accessible.Button
            Accessible.name: videoStream.recorder.recording
                             ? "停止录像，已录 " + videoRecButton.recSeconds + " 秒"
                             : "开始录制图传视频"
            // 键盘/无障碍与鼠标走同一入口：Qt 5.12 的 click() 需要事件参数，
            // 直接写 videoRecMouse.clicked() 会报 "Insufficient arguments"
            Accessible.onPressAction: host.toggleVideoRecording()

            // 本地计时（elapsedSec 无 NOTIFY，QML 侧每秒累加显示；
            // 与实际起录时刻偏差 <1s，指示用途足够）
            property int recSeconds: 0
            Timer {
                interval: 1000
                running: videoStream.recorder.recording
                repeat: true
                onTriggered: videoRecButton.recSeconds++
                // 起录瞬间归零：计时归零归组件所有（拆出后 main.qml 看不到
                // 本 id，曾因跨文件引用抛 ReferenceError 使录像无法开始）
                onRunningChanged: if (running) videoRecButton.recSeconds = 0
            }
            // 红点呼吸（录制中）：与告警条脉冲同族（350ms×2，
            // alwaysRunToEnd 防卡半透明）。只让红点呼吸——整块 chip
            // 一起淡出会把"REC 12s"的计时读数周期性压低。
            Row {
                id: videoRecRow
                anchors.centerIn: parent
                spacing: Theme.spacePill

                Rectangle {
                    width: 8; height: 8; radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: videoStream.recorder.recording
                           ? Theme.danger : Theme.overlayBorder
                    opacity: 1.0
                    SequentialAnimation on opacity {
                        running: videoStream.recorder.recording
                        alwaysRunToEnd: true
                        loops: Animation.Infinite
                        NumberAnimation { from: 1.0; to: 0.45; duration: 350 }
                        NumberAnimation { from: 0.45; to: 1.0; duration: 350 }
                    }
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: videoStream.recorder.recording
                          ? "REC " + videoRecButton.recSeconds + "s" : "录制"
                    font.pixelSize: Theme.fontBody
                    color: Theme.overlayForeground
                }
            }
            MouseArea {
                id: videoRecMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onContainsMouseChanged: videoRecButton.hovered = containsMouse
                onClicked: host.toggleVideoRecording()
            }
        }

        // 图传连接/断开按钮：折叠态（32px 标题条）也可用——首次点击弹
        // 地址对话框（已配 PLANMAP_VIDEO_URL 时直连），已连接时一键断开。
        // 停靠右栏普通态隐藏——连接入口在右栏标题行（toggleVideoConnection
        // 共用），此处服务悬浮/互换/全屏态。
        Rectangle {
            id: videoConnectButton
            visible: videoFloating || contentSwapped || videoFullscreen
            width: videoConnectText.width + 16
            height: touchMode ? 44 : 24
            radius: 4; color: Theme.overlayDark
            // 键盘可达（C2/WCAG 2.1.1 + 2.4.7）：连接/断开图传是唯一入口按钮
            activeFocusOnTab: true
            property bool hovered: false
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent
                        : (hovered ? Theme.overlayForeground : Theme.overlayBorder)
            Behavior on border.color { ColorAnimation { duration: 100 } }
            Keys.onReturnPressed: host.toggleVideoConnection()
            Keys.onEnterPressed: host.toggleVideoConnection()
            Keys.onSpacePressed: host.toggleVideoConnection()
            Accessible.role: Accessible.Button
            Accessible.name: videoStream.streaming ? "断开图传" : "连接图传"
            Accessible.onPressAction: host.toggleVideoConnection()
            Text { id: videoConnectText; anchors.centerIn: parent
                   text: videoStream.streaming ? "断开" : "连接图传"
                   font.pixelSize: Theme.fontBody; color: Theme.overlayForeground }
            MouseArea {
                id: videoConnectMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onContainsMouseChanged: videoConnectButton.hovered = containsMouse
                onClicked: host.toggleVideoConnection()
            }
        }
    }

    // 空占位文字：没有视频源时就显示。有流后 source 非空，它自动消失。
    // 折叠态高度 32px 放不下 —— 隐藏，由角标承担"这是视频区"的标识。
    // 颜色必须走 Theme.textSecondary（对 bgDeep 5.7:1）：原 #555 只有 ~2.2:1，
    // 连大字 3:1 都不到，而这段恰是新用户唯一的接入引导。
    // 2026-11-13 图传配置统一：普通停靠态右上角不再有连接按钮，
    // 引导语统一指向「系统设置 → 图传」（悬浮/互换/全屏态仍可点右上
    // 角连接按钮，但同一句也成立——设置入口在任何布局态都在顶栏）。
    Text { anchors.centerIn: parent
           // 避让偏移已撤（2026-11-18 四次调整）：迷你 PFD 移到视频区
           // 右下角后不再占用画面中央，引导文字恢复正中。
           // MI-05：空态统一「未接入/等待数据/—」三词，并带下一步动作。
           text: videoStream.decoderAvailable
                 ? Theme.emptyText("device") + "\n" + Theme.emptyHint("video")
                 : "解码库未启用（third_party/ffmpeg 缺失）\n" + Theme.emptyHint("data")
           horizontalAlignment: Text.AlignHCenter
           font.pixelSize: Theme.fontHeading; color: Theme.textSecondary
           visible: videoImage.source == "" && !videoCollapsed }

    // 四角取景括号（2026-10-20 设计图定稿；2026-10-22 polish 合并去重）：
    // 空态青色 L 形角标框出画面区。与占位文字同可见条件——有流即退
    //（P-distill：有流后画面本身即身份；原 10-19 双态取景框与本组
    // 无流态双框重叠，已删）。全屏态同样隐藏——独占观影不给画面
    // 加框，左上角让位全屏安全条（P1-1，与角标排同逻辑）。
    Item {
        anchors.fill: parent
        visible: videoImage.source == "" && !videoCollapsed
                 && !videoFullscreen
        Repeater {
            model: [
                { left: true,  top: true  },
                { left: false, top: true  },
                { left: true,  top: false },
                { left: false, top: false }
            ]
            Item {
                width: 16; height: 16
                x: modelData.left ? 4 : parent.width - width - 4
                y: modelData.top ? 4 : parent.height - height - 4
                Rectangle {
                    width: 16; height: 2; color: Theme.accent
                    y: modelData.top ? 0 : 14
                }
                Rectangle {
                    width: 2; height: 16; color: Theme.accent
                    x: modelData.left ? 0 : 14
                }
            }
        }
    }

    // ============ 视频 HUD 叠加 ============
    // 行业主流做法：关键飞行参数半透明压在画面上，操作员盯图传时余光就能读到，
    // 不必把视线移到侧边面板。布局沿用航空 HUD 惯例：航向在上、高度在左、速度在右。
    //
    // 注意与之前被否决的做法区分：那是"把一整个姿态仪（带假数字读数）当作
    // 视频区的主体内容"，会与遥测混淆；这里是"半透明小字辅助叠加"。
    // 关键在克制：只放 3 项、小字、全部避开画面中心 —— 中心始终留给画面本身。
    //
    // 当前没有视频源，HUD 仍显示（值为"—"）以便确认布局。
    // M5 接上视频后若只想在有画面时显示，加 visible: videoImage.source != "" 即可。
    // 折叠态隐藏：32px 标题条放不下三个角标，且顶部 HDG 会与视频角标重叠。
    // D2（2026-10-11）：普通态隐藏——ALT/GS 与右栏关键遥测、HDG 与罗盘
    // 读数窗同屏重复；全屏/互换态右栏不可见，角标才是唯一读数来源（刚需）。
    // videoCollapsed 恒 false（见第一行注释），条件保留与折叠
    // 恢复方案兼容；videoFullscreen 仅在互换态可用，双条件防御性共存。
    Item {
        anchors.fill: parent
        visible: !videoCollapsed
                 && (contentSwapped || videoFullscreen)

        // 顶部居中：航向
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top; anchors.topMargin: Theme.spaceSM
            width: hudHdgText.width + 16; height: hudHdgText.height + 6
            radius: 3; color: Theme.overlayDark
            Text {
                id: hudHdgText
                anchors.centerIn: parent
                text: "HDG " + host.hudHeading
                font.pixelSize: Theme.fontEmphasis; font.bold: true
                font.family: Theme.fontFamilyMono; color: Theme.overlayText
            }
        }

        // 左下：相对高度
        Rectangle {
            anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: Theme.spaceSM
            width: hudAltText.width + 16; height: hudAltText.height + 6
            radius: 3; color: Theme.overlayDark
            Text {
                id: hudAltText
                anchors.centerIn: parent
                text: "ALT " + host.hudAltitude + " m"
                font.pixelSize: Theme.fontEmphasis; font.bold: true
                font.family: Theme.fontFamilyMono; color: Theme.overlayText
            }
        }

        // 右下：地速
        Rectangle {
            anchors.right: parent.right; anchors.bottom: parent.bottom; anchors.margins: Theme.spaceSM
            width: hudSpdText.width + 16; height: hudSpdText.height + 6
            radius: 3; color: Theme.overlayDark
            Text {
                id: hudSpdText
                anchors.centerIn: parent
                text: "GS " + host.hudSpeed + " m/s"
                font.pixelSize: Theme.fontEmphasis; font.bold: true
                font.family: Theme.fontFamilyMono; color: Theme.overlayText
            }
        }

        // 迷你 PFD（2026-11-18 新增；2026-11-18 二次调整位置与尺寸）：
        // 主 PFD 只在非互换态驻泊（pfdDocked = !contentSwapped &&
        // 宽≥600），互换/全屏态右栏第一行被地图占满、姿态仪整体消失，
        // 只剩 HDG/ALT/GS 三个数字角标，无法判读 roll/pitch。
        //  · 位置右下角、GS 地速角标之上（2026-11-18 四次调整，用户
        //    指定）：bottomMargin 58 = GS chip 高 25 + 边距 8 + 呼吸 25，
        //    首版 44 实测与 GS 角标只差 11px、观感挤在一起，加大到
        //    58 后两者清晰分层；姿态仪与地速读数仍上下成组，远离
        //    左上 fullscreenSafetyBar（z=30 硬约束）与顶部 HDG、
        //    右上连接按钮，互不交界。画面中央恢复给视频主体；
        //  · 高度 170（原 120 偏小，用户要求调大）：_k = 170/500 = 0.34，
        //    总宽 ~316，占互换态左栏大画面约 1/3，刻度数字与读数清晰；
        //  · 无效态语义由组件内建（valid 遮罩 + Accessible + 边缘淡出），
        //    与主 PFD 同源，不重复实现。
        DronePFD {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.rightMargin: Theme.spaceMD
            anchors.bottomMargin: 58
            height: 170
            attitudeValid: host.vehicle ? host.vehicle.attitudeValid : false
            navigationValid: host.vehicle ? host.vehicle.navigationValid : false
            throttleValid: host.vehicle ? host.vehicle.throttleValid : false
            positionValid: host.vehicle ? host.vehicle.positionValid : false
            roll: host.vehicle && host.vehicle.attitudeValid ? host.vehicle.roll : 0
            pitch: host.vehicle && host.vehicle.attitudeValid ? host.vehicle.pitch : 0
            throttle: host.vehicle && host.vehicle.throttleValid ? host.vehicle.throttle : 0
            speed: host.vehicle && host.vehicle.navigationValid ? host.vehicle.airspeed : 0
            altitude: host.vehicle && host.vehicle.positionValid ? host.vehicle.altMsl : 0
            climbRate: host.vehicle && host.vehicle.navigationValid ? host.vehicle.climbRate : 0
        }

        // M1 垂直高度带已迁入右栏仪表簇（2026-10-16 常驻化）：普通态
        // 即可余光读高度，不再依赖 HUD 态。本 HUD 叠层高度读数由左下
        // ALT 角标（数字）承担，避免同源图形双显。
    }

    // 全屏按钮（仅在左侧时显示；连接按钮占了右上角，本按钮让位其左）
    // 锚点必须是兄弟节点（2026-10-29 冒烟修复）：videoConnectButton
    // 在 videoTopRightChips Row 内部，是本矩形的"侄子"——锚侄子在
    // QML 非法（引擎启动即报锚定警告，互换态下锚定失败按钮跑位）。
    // 改锚 Row 左缘：录像 chip 隐藏时 Row 宽=连接钮，位置语义不变。
    Rectangle {
        visible: contentSwapped
        anchors.right: videoTopRightChips.left; anchors.top: parent.top
        anchors.margins: Theme.spaceXS
        width: 32; height: 32; radius: 4; color: Theme.overlayDark
        // 键盘可达（C2）：与地图全屏按钮同规
        activeFocusOnTab: true
        border.width: activeFocus ? 2 : 1
        border.color: activeFocus ? Theme.mapRoute : Theme.overlayBorder
        Keys.onReturnPressed: videoFullMouse.clicked()
        Keys.onEnterPressed: videoFullMouse.clicked()
        Keys.onSpacePressed: videoFullMouse.clicked()
        Accessible.role: Accessible.Button
        Accessible.name: videoFullscreen ? "退出视频全屏" : "视频全屏"
        Accessible.onPressAction: videoFullMouse.clicked()
        Text { anchors.centerIn: parent; text: videoFullscreen ? "⊟" : "⊞"; font.pixelSize: Theme.fontIcon; color: Theme.overlayForeground }
        MouseArea { id: videoFullMouse; anchors.fill: parent; onClicked: host.videoFullscreen = !videoFullscreen; cursorShape: Qt.PointingHandCursor }
    }
}
