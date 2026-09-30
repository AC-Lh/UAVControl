import QtQuick 2.12
import QtQuick.Window 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12
import QtPositioning 5.12
import "components"

// M2 步骤一：已从 QtQuick.Controls 1.4 + Controls.Styles 1.4 迁到 Controls 2.12。
// 瓦片引擎、无边框窗口等本步骤不动，待步骤二整体替换为异步 TileImageProvider。
ApplicationWindow {
    id: root
    visible: true

    // ---- 自适应尺寸 ----
    // 不再写死 1600x900：按可用桌面取比例，小屏不会超出屏幕（超出的后果是
    // 无边框窗口下右下按钮直接不可达），大屏封顶 —— GCS 再大也无意义。
    readonly property int availW: Screen.desktopAvailableWidth
    readonly property int availH: Screen.desktopAvailableHeight
    width:  Math.min(1600, Math.round(availW * 0.92))
    height: Math.min(900,  Math.round(availH * 0.92))
    // 下限同时受屏幕约束：屏幕本身比下限还小时不能让窗口大于屏幕
    minimumWidth:  Math.min(1024, availW)
    minimumHeight: Math.min(640,  availH)

    // 不再用 Qt.FramelessWindowHint：Qt 5.12 没有 QWindow::startSystemMove()/
    // startSystemResize()（5.15 才有），无边框就等于既不能拖也不能缩放，
    // 上面那些 minimumWidth / 断点回流全是摆设。改用系统标题栏后
    // 「用户缩放窗口 → 布局实时回流」才真正成立。
    title: "UAV Mission Planner"
    color: "#2d2d44"

    // 退出时停掉自己的 QML Timer。
    // 背景：偶尔（实测约 6 次里 1 次）退出时会打印
    //   QObject::~QObject: Timers cannot be stopped from another thread
    // 这是关闭时序竞态 —— 引擎析构时仍有 Timer 处于活动状态。
    // **尚未确认根因**：可能来自这个 Timer，也可能来自 Qt Quick Controls 内部
    // （ToolTip/ScrollBar/Popup 都有内部计时器）。这里只做了针对自己代码的
    // 确定性清理；若日后该警告变频繁，需要另找来源。
    // 影响面：仅退出时一行 stderr，不影响运行。
    onClosing: lineRepaintTimer.stop()

    // ---- 航点编辑状态 ----
    // 原实现是 pointCount + lastLat/lastLon，只能生成"固定偏移的假航点链"，
    // 且与 markerModel.count 构成同一事实的两份真相。改为只以 missionModel
    // 为唯一数据源，页面上显示的数量一律取 missionModel.count。
    property bool waypointEditMode: false    // 开启后单击地图追加航点
    property int  selectedWaypoint: -1       // 选中航点的 seq，-1 = 未选中
    property real defaultWaypointAlt: 50     // 新航点默认相对高度（米）
    // 每次改动任务后自增。QML 里用 get(i) 读 ListModel 不会建立依赖，
    // 所以"航线总长"这类由内容算出的值必须显式依赖这个计数器才会刷新
    // （只加/删航点时 count 变化能触发，但拖动航点不改变 count）。
    property int missionRevision: 0
    property real cursorLat: 39.9042
    property real cursorLon: 116.4074
    property real mapCenterLat: 39.9042
    property real mapCenterLon: 116.4074
    property int mapZoom: 15
    property real tileSize: 256
    property bool satelliteMode: false
    property bool mapFullscreen: false
    property bool videoFullscreen: false
    property bool contentSwapped: false
    property bool showExitDialog: false

    // 视频 HUD 叠加的数值（半透明小字压在画面上）。
    // M3 接入 MAVLink 后绑定到当前飞机的 C++ 状态属性（带 NOTIFY 信号）。
    // 注：这里没有直接复用 keyTelemetryModel —— QML 里用 get(i) 读 ListModel
    // 不会建立依赖，值变了界面不刷新；ListModel 只有在 Repeater delegate 内
    // 按 model.role 访问才具备响应性。故 HUD 走独立属性。
    property string hudHeading: "—"     // 航向，源自 VFR_HUD.heading
    property string hudAltitude: "—"    // 相对高度，源自 GLOBAL_POSITION_INT.relative_alt
    property string hudSpeed: "—"       // 地速，源自 VFR_HUD.groundspeed

    // ---- 尺寸令牌（单点控制整体尺度）----
    // 集中在一处，是为了让"触摸屏 / 鼠标键盘"这个决策可以晚点定：
    // 若确认是触摸操作，把 uiScale 调到约 1.6 即可整体放大
    // （按钮 44px → 72px，达到规范要求的 19mm 触摸目标），不必回头逐个改尺寸。
    readonly property real uiScale: 1.0
    readonly property int  gaugeSize: Math.round(106 * uiScale)   // 圆形仪表直径
    readonly property int  btnHeight: Math.round(44 * uiScale)    // 操作按钮高
    readonly property int  panelGap:  Math.round(10 * uiScale)    // 面板内间距
    // 强调色（控件选中态）。原先 TabBar 选中线、按钮选中态各自写死不同的蓝，
    // 散落的字面量迟早会不一致。新增控件请一律取这个值。
    readonly property color accentColor: "#42A5F5"

    // ---- 顶部状态栏：当前在控飞机 ----
    // 多机作业时这是最要命的缺失项：不知道自己在控哪一架，就可能把指令
    // 下给错误的飞机。规范把"系统状态反馈不足"列为 GCS 常见人因缺陷，
    // 而"在控哪架"是其中后果最严重的一条。
    // M3 接入 DroneRegistry 后由选中机绑定：颜色取该机识别色（与地图机标、
    // 机队列表同色，三处必须一致，否则色彩编码就失去意义）。
    property color  activeDroneColor: "#5a5a7a"   // 未连接时的中性色
    property string activeDroneLabel: "— 未连接"
    property string activeDroneLink:  "无链路"
    property bool   activeDroneOnline: false
    property int    activeDroneSysid: 0

    // 任务归属的飞机标识 —— "每机一个航线任务"的落地方式。
    // 任务目录按它分：missions/<key>/。未连接时归入 unassigned，
    // 允许"先在办公室规划、连上再上传"这个常见流程，但目录名要明确它还不属于任何一架。
    readonly property string currentDroneKey:
        activeDroneOnline ? String(activeDroneSysid) : "unassigned"
    readonly property string currentDroneLabel:
        activeDroneOnline ? ("飞机 " + activeDroneSysid) : "未连接"

    function lngToPixelX(lng, zoom) {
        return (lng + 180.0) / 360.0 * Math.pow(2, zoom) * tileSize
    }
    function latToPixelY(lat, zoom) {
        var latRad = lat * Math.PI / 180.0
        return (1.0 - Math.log(Math.tan(latRad) + 1.0 / Math.cos(latRad)) / Math.PI) / 2.0 * Math.pow(2, zoom) * tileSize
    }
    function pixelXToLng(px, zoom) {
        return px / (Math.pow(2, zoom) * tileSize) * 360.0 - 180.0
    }
    function pixelYToLat(py, zoom) {
        var n = Math.PI - 2.0 * Math.PI * py / (Math.pow(2, zoom) * tileSize)
        return Math.atan(Math.sinh(n)) * 180.0 / Math.PI
    }

    // 按钮缩放以视口中心为锚点。滚轮缩放是以光标为锚点 —— 两者锚点不同是
    // 有意的：按钮没有"光标位置"这个语义，只能用中心。别误当成不一致去"修正"。
    function zoomBy(step) {
        mapZoom = Math.max(3, Math.min(18, mapZoom + step))
    }

    // ---------- 任务航点 ----------

    // 大圆距离（米）。用 haversine 而非平面近似：航线常跨几十公里，
    // 平面近似在纬度偏高时误差明显（北京纬度下会偏小约 20%）。
    function distanceM(lat1, lon1, lat2, lon2) {
        var R = 6371000.0
        var f1 = lat1 * Math.PI / 180.0, f2 = lat2 * Math.PI / 180.0
        var df = (lat2 - lat1) * Math.PI / 180.0
        var dl = (lon2 - lon1) * Math.PI / 180.0
        var a = Math.sin(df / 2) * Math.sin(df / 2)
              + Math.cos(f1) * Math.cos(f2) * Math.sin(dl / 2) * Math.sin(dl / 2)
        return 2.0 * R * Math.atan2(Math.sqrt(a), Math.sqrt(1.0 - a))
    }

    function fmtDistance(m) {
        return m >= 1000.0 ? (m / 1000.0).toFixed(2) + " km" : Math.round(m) + " m"
    }

    // 视口坐标 → 经纬度。拖拽航点和单击加点都靠它，
    // 避免各处重复同一段换算（重复处越多越容易有一处写错）。
    function containerToLon(cx) {
        return pixelXToLng(lngToPixelX(mapCenterLon, mapZoom) - mapContainer.width / 2 + cx, mapZoom)
    }
    function containerToLat(cy) {
        return pixelYToLat(latToPixelY(mapCenterLat, mapZoom) - mapContainer.height / 2 + cy, mapZoom)
    }

    // MAV_CMD 常用任务命令。只放多旋翼任务真正会用到的，
    // 避免菜单里塞满固定翼/Rover 才需要的项。
    readonly property var cmdTable: [
        { cmd: 16, label: "航点",   glyph: "W" },   // MAV_CMD_NAV_WAYPOINT
        { cmd: 22, label: "起飞",   glyph: "T" },   // MAV_CMD_NAV_TAKEOFF
        { cmd: 19, label: "悬停",   glyph: "H" },   // MAV_CMD_NAV_LOITER_UNLIM
        { cmd: 20, label: "返航",   glyph: "R" },   // MAV_CMD_NAV_RETURN_TO_LAUNCH
        { cmd: 21, label: "降落",   glyph: "L" }    // MAV_CMD_NAV_LAND
    ]
    function cmdLabel(c) {
        for (var i = 0; i < cmdTable.length; ++i)
            if (cmdTable[i].cmd === c) return cmdTable[i].label
        return "未知(" + c + ")"
    }
    // 命令靠"形状"区分而不是颜色：颜色在本项目里已被状态色（绿/黄/红）
    // 和多机识别色占用，再挤进一套命令配色必然造成混淆。
    // 普通航点用圆形，其余命令用方角 —— 一眼能分出"这里不是普通航点"。
    function isNavWaypoint(c) { return c === 16 }
    function markerRadius(c) { return isNavWaypoint(c) ? 8 : 3 }

    function addWaypointAt(lat, lon) {
        missionModel.append({
            seq: missionModel.count + 1,
            cmd: 16,
            lat: lat,
            lon: lon,
            alt: defaultWaypointAlt
        })
        missionRevision++
        selectedWaypoint = missionModel.count      // 新加的即选中，便于接着拖动或删除
    }

    function renumberMission() {
        for (var i = 0; i < missionModel.count; ++i)
            missionModel.setProperty(i, "seq", i + 1)
    }

    function deleteSelectedWaypoint() {
        if (selectedWaypoint < 1) return
        missionModel.remove(selectedWaypoint - 1)
        // 删除后重排序号 —— MAVLink 的 seq 必须连续，否则上传飞控会失败
        renumberMission()
        missionRevision++
        selectedWaypoint = -1
    }

    // 航线总长。显式读一次 missionRevision 以建立依赖（见该属性的注释）。
    readonly property real missionDistanceM: {
        var rev = missionRevision
        var total = 0.0
        for (var i = 1; i < missionModel.count; ++i) {
            var a = missionModel.get(i - 1)
            var b = missionModel.get(i)
            total += distanceM(a.lat, a.lon, b.lat, b.lon)
        }
        return total
    }

    // 第 i 段航程的文本（i=0 无上一段）。
    // 包成函数而不是在绑定里直接写：这个值要读**其它**航点，而 ListModel 的
    // get() 不建立依赖 —— 不显式读 missionRevision 的话，拖动航点后这一列不刷新。
    function legDistanceText(i) {
        var rev = missionRevision
        if (i <= 0 || i >= missionModel.count) return "—"
        var a = missionModel.get(i - 1)
        var b = missionModel.get(i)
        return fmtDistance(distanceM(a.lat, a.lon, b.lat, b.lon))
    }

    // ---- 当前选中航点的属性读写 ----
    readonly property var selectedWp: {
        var rev = missionRevision
        if (selectedWaypoint < 1 || selectedWaypoint > missionModel.count) return null
        return missionModel.get(selectedWaypoint - 1)
    }
    readonly property int  selectedCmd: selectedWp ? Number(selectedWp.cmd) : -1
    readonly property real selectedAlt: selectedWp ? Number(selectedWp.alt) : 0

    function setSelectedCmd(c) {
        if (selectedWaypoint < 1) return
        missionModel.setProperty(selectedWaypoint - 1, "cmd", c)
        missionRevision++
    }

    // 高度范围 0..1000m。设上限不是偷懒：多旋翼相对高度输错一位数
    // （比如想输 100 打成 1000）在真实作业里是能出事的。
    function stepSelectedAlt(d) {
        if (selectedWaypoint < 1) return
        var cur = Number(missionModel.get(selectedWaypoint - 1).alt)
        var v = Math.max(0, Math.min(1000, cur + d))
        missionModel.setProperty(selectedWaypoint - 1, "alt", v)
        missionRevision++
    }

    // ---------- 任务文件（WPL110）----------
    // Home 位置。M3 接入 MAVLink 后由 HOME_POSITION 消息填充。
    // 未设置时导出会用第一个航点顶替 —— 那是猜的，必须让操作员知道。
    property bool homeValid: false
    property real homeLat: 0
    property real homeLon: 0

    function missionToVariantList() {
        var out = []
        for (var i = 0; i < missionModel.count; ++i) {
            var w = missionModel.get(i)
            out.push({ seq: w.seq, cmd: w.cmd, lat: w.lat, lon: w.lon, alt: w.alt })
        }
        return out
    }

    function replaceMission(list) {
        missionModel.clear()
        for (var i = 0; i < list.length; ++i) {
            var w = list[i]
            missionModel.append({
                seq: i + 1,
                cmd: Number(w.cmd),
                lat: Number(w.lat),
                lon: Number(w.lon),
                alt: Number(w.alt)
            })
        }
        missionRevision++
        selectedWaypoint = -1
    }

    // 保存的公共实现：显式保存与草稿自动保存共用，
    // 避免两处各写一遍 Home 回退逻辑而分叉。
    function saveMissionAs(name) {
        if (missionModel.count === 0) return false
        var fallback = !homeValid
        var hLat = homeValid ? homeLat : Number(missionModel.get(0).lat)
        var hLon = homeValid ? homeLon : Number(missionModel.get(0).lon)
        return missionFile.saveWpl(currentDroneKey, name, missionToVariantList(), hLat, hLon, fallback)
    }

    function doSaveMission() {
        if (saveMissionAs(missionNameField.text))
            reloadMissionList()
    }

    function doLoadMission(name) {
        if (!name) return
        var list = missionFile.loadWpl(currentDroneKey, name)
        if (list.length > 0) {
            replaceMission(list)
            missionNameField.text = name
        }
    }

    // 文件列表来自 Q_INVOKABLE，不是属性，不会自动刷新，需显式重载。
    function reloadMissionList() {
        missionListModel.clear()
        var names = missionFile.listMissions(currentDroneKey)
        for (var i = 0; i < names.length; ++i)
            missionListModel.append({ name: names[i] })
    }
    ListModel { id: missionListModel }

    // ---- 草稿自动保存：解决"切换飞机时未保存的航线怎么办" ----
    // 不靠提示、也不指望操作员记得保存，而是每次改动后延迟落一份草稿。
    // 草稿按飞机分目录（与其他任务文件同一套规则），所以切换飞机时天然不会串机。
    // 选"静默自动保存"而不是"弹框提醒"，是因为提醒会被习惯性忽略，自动保存不会 ——
    // 而丢一条规划好的航线比丢一个数字严重得多。
    // M3/M4 实现切换飞机时，只需：切走前 saveDraft()、切入后 restoreDraft()。
    function saveDraft() {
        if (missionModel.count === 0) return
        saveMissionAs("_draft")
    }

    function restoreDraft() {
        if (!missionFile.hasDraft(currentDroneKey)) return
        var list = missionFile.loadWpl(currentDroneKey, "_draft")
        if (list.length > 0)
            replaceMission(list)
    }

    // 防抖：编辑时 missionRevision 每次都变，不能每次落盘
    Timer {
        id: draftTimer
        interval: 2000
        repeat: false
        onTriggered: root.saveDraft()
    }
    onMissionRevisionChanged: draftTimer.restart()

    Component.onCompleted: root.restoreDraft()

    // 注意：原来的 getTileParams() 已随瓦片层改为整数键网格而删除。
    // 它原先被 Repeater.model 调用，正是「每次鼠标移动重建整个 model」的根源。

    // 主布局
    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ============ 顶部状态栏 ============
        // 全局上下文：当前在控哪一架、机队在网几架。
        // 放在窗口最顶而不是右栏内部，是因为它约束的是整个作业上下文
        // （地图、视频、遥测三处都跟随当前选中机），不属于任何单一分区。
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 30
            color: "#23233a"

            // 底部一条分隔线，避免状态栏和下方内容糊在一起
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: 1
                color: "#3a3a55"
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12; anchors.rightMargin: 12
                spacing: 14

                Text {
                    text: "UAV Mission Planner"
                    font.pixelSize: 12
                    color: "#8fa0ae"
                }

                Rectangle {
                    Layout.preferredWidth: 1
                    Layout.fillHeight: true
                    Layout.topMargin: 7; Layout.bottomMargin: 7
                    color: "#3a3a55"
                }

                // 当前飞机：色块 + 呼号 + 链路状态
                // 色块是该机的识别色，与地图机标、机队列表三处必须一致 ——
                // 否则颜色编码形同虚设，操作员无法把它们对应起来。
                RowLayout {
                    spacing: 7

                    Rectangle {
                        width: 11; height: 11; radius: 2
                        color: root.activeDroneColor
                        border.width: 1; border.color: "#101010"
                    }
                    Text {
                        text: "当前飞机  " + root.activeDroneLabel
                        font.pixelSize: 13
                        font.bold: true
                        color: "#ECEFF1"
                    }
                    Text {
                        // 链路状态用"符号 + 文字"双重编码，不靠颜色单独表意
                        text: (root.activeDroneOnline ? "● " : "○ ") + root.activeDroneLink
                        font.pixelSize: 12
                        color: root.activeDroneOnline ? "#8bbf8e" : "#ff8a80"
                    }
                }

                Item { Layout.fillWidth: true }

                Text {
                    text: "机队在线 " + droneModel.count
                    font.pixelSize: 12
                    color: "#8fa0ae"
                }
            }
        }

        RowLayout {
            id: mainLayout
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

        // 左侧容器（地图常驻区）
        Item {
            id: leftPanel
            Layout.fillWidth: true
            Layout.fillHeight: true
            // 地图窄于 480 就失去规划价值，设下限避免被右侧挤没
            Layout.minimumWidth: 480
            // 用 root.width 而非 mainLayout.width：后者是 RowLayout 自身宽度，
            // 依赖子项的 preferredWidth，会形成绑定循环（Binding loop）。
            // root.width 由窗口决定，不依赖布局子项，比例照旧。
            Layout.preferredWidth: (mapFullscreen || videoFullscreen) ? root.width : root.width * 0.6
        }

        // 右侧容器（视频 + 控制）
        ColumnLayout {
            id: rightPanel
            visible: !mapFullscreen && !videoFullscreen
            Layout.fillWidth: true
            Layout.fillHeight: true
            // 视频/状态列的下限，窄屏时优先保地图
            Layout.minimumWidth: 340
            Layout.preferredWidth: root.width * 0.4
            spacing: 0

            // 右上：视频 —— 占右侧栏高度的 1/3
            // rightPanel.height 不依赖其子项（它的高度由外层 RowLayout/窗口决定），
            // 所以这里不会形成绑定循环。用 preferred+maximum 双设把比例钉死在 1/3。
            Item {
                id: rightTopArea
                Layout.fillWidth: true
                Layout.preferredHeight: rightPanel.height / 3
                Layout.maximumHeight: rightPanel.height / 3
                Layout.minimumHeight: 160
            }

            // 右下：遥测 / 数据面板 / 操作按钮 —— 占右侧栏的 2/3
            Rectangle {
                id: controlPanel
                Layout.fillWidth: true
                Layout.fillHeight: true
                color: "#2d2d44"

                ColumnLayout {
                    id: controlColumn
                    anchors.fill: parent; anchors.margins: 12
                    spacing: root.panelGap

                    // ================= 状态 / 告警条（常驻）=================
                    // 由「有告警才显示」改为「常驻」，三个理由：
                    //  1. 原实现有告警时把下方全部内容下推 22px，而告警恰恰出现在
                    //     最需要操作员稳定操作的时刻 —— 界面重排会把控件从光标下挪走。
                    //     这正是人因规范点名的 GCS 缺陷类型。
                    //  2. 常驻不遮挡内容（浮层会盖住遥测，同样不好）。
                    //  3. 满足规范要求的「持续指示系统状态」，而不是"没事时什么都不显示"。
                    // 状态点 + 文字双重编码，不靠颜色单独表意（强光/色盲下也能读）。
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 22
                        radius: 3
                        color: alarmModel.count > 0 ? "#5c1f1f" : "#1f2b22"

                        // 左侧色条 —— 不是装饰，是必需的。
                        // 实测：条带底 #1f2b22 与面板底 #2d2d44 对比只有 1.10，
                        // 两条深色根本分不出来，只描一圈细边框（1.21）也没用。
                        // 结果是"看得出几行字、但看不出这是个状态条"。
                        // 色条是图形元素，对比足够（正常 7.05 / 告警 4.53），
                        // 既建立了条带边界，又不必让整条变亮刺眼。
                        Rectangle {
                            anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                            width: 4
                            radius: 2
                            color: alarmModel.count > 0 ? "#ff6b6b" : "#7CC47F"
                        }

                        // 文字本身也带语义（"系统正常" / 告警内容），不靠颜色单独表意
                        Text {
                            anchors.fill: parent
                            anchors.leftMargin: 12; anchors.rightMargin: 8
                            verticalAlignment: Text.AlignVCenter
                            text: alarmModel.count > 0 ? root.alarmText : "系统正常 · 无告警"
                            font.pixelSize: 12
                            color: alarmModel.count > 0 ? "#FFCDD2" : "#8bbf8e"
                            elide: Text.ElideRight
                        }
                    }

                    // ================= 常驻关键遥测 =================
                    // 这 8 项是"飞的时候必须盯着的"，不吃滚动、永远可见。
                    // 详情项放下面的标签页里，平铺一定放不下。
                    RowLayout {
                        Layout.fillWidth: true
                        Text { text: "遥测"; font.pixelSize: 13; font.bold: true; color: "#90A4AE"
                               Layout.fillWidth: true }

                        // 「退出程序」从操作按钮区移到这里。规范点名的 GCS 常见人因缺陷之一
                        // 就是「关键控件紧邻非关键控件」—— 原来它紧挨着高频的「放置航点」，
                        // 是个实打实的误触风险（一旦误触会弹确认框，打断操作）。
                        // 移到标题行右侧 + 缩小 + 换成次要配色，进一步降低误触概率。
                        ActionButton {
                            text: "退出"
                            implicitHeight: 22
                            font.pixelSize: 11
                            Layout.preferredWidth: 48
                            baseColor: "#3a3a55"; pressedColor: "#8c3b3b"
                            onClicked: showExitDialog = true
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12

                        // 姿态仪：pitch/roll 现为 0，M6 由 ATTITUDE 消息驱动。
                        // 需要目视核对仪表本身时可打开其 demoDrive（默认关闭）。
                        AttitudeIndicator {
                            Layout.preferredWidth: root.gaugeSize
                            Layout.preferredHeight: root.gaugeSize
                            Layout.alignment: Qt.AlignTop
                        }

                        // 航向罗盘：额外承载"返航方位"和"下一航点方位"两个标记 ——
                        // 这两个"该往哪转"的信息纯数字面板给不了，而操作上最有用。
                        // homeBearing / waypointBearing 用绝对方位角，-1 = 无数据。
                        CompassGauge {
                            Layout.preferredWidth: root.gaugeSize
                            Layout.preferredHeight: root.gaugeSize
                            Layout.alignment: Qt.AlignTop
                        }

                        // 阈值由 480 提到 560：两个 106px 仪表占掉约 236px，
                        // 剩余宽度不够再排两列读数。
                        GridLayout {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignTop
                            columns: controlPanel.width < 560 ? 1 : 2
                            columnSpacing: 12
                            rowSpacing: 3

                            Repeater {
                                model: keyTelemetryModel
                                delegate: RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    // 颜色同 TelemetryRow.qml：对比度算过，单位不能用 #5c6b7a（仅 2.80）
                                    Text { text: model.label; font.pixelSize: 12; color: "#8fa0ae"
                                           Layout.preferredWidth: 52 }
                                    Text { text: model.value; font.pixelSize: 12; color: "#ECEFF1"
                                           font.family: "Consolas"
                                           Layout.fillWidth: true; elide: Text.ElideRight }
                                    Text { text: model.unit; font.pixelSize: 11; color: "#8797a5"
                                           Layout.preferredWidth: 32 }
                                }
                            }
                        }
                    }

                    // ================= 详情 / 机队（标签页）=================
                    // 让每页独占剩余空间，而不是把 14 项详情和机队列表一起挤在竖排里。
                    // 也留出日后加「日志」「参数」页的位置。
                    TabBar {
                        id: detailTabs
                        Layout.fillWidth: true
                        background: Rectangle { color: "transparent" }

                        TabButton {
                            id: tabDetail
                            text: "遥测详情"
                            // 不再写死宽度：标签数会变（加"航线"后是三个），
                            // 写死宽度在窄窗口下会溢出且看不出来。改用内容宽度 + 内边距自适应。
                            horizontalPadding: 12
                            contentItem: Text {
                                text: tabDetail.text; font.pixelSize: 12
                                color: tabDetail.checked ? "#ECEFF1" : "#8fa0ae"
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                color: "transparent"
                                Rectangle {
                                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                                    height: 2
                                    color: tabDetail.checked ? "#42A5F5" : "transparent"
                                }
                            }
                        }
                        TabButton {
                            id: tabFleet
                            text: "机队 " + droneModel.count
                            horizontalPadding: 12
                            contentItem: Text {
                                text: tabFleet.text; font.pixelSize: 12
                                color: tabFleet.checked ? "#ECEFF1" : "#8fa0ae"
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                color: "transparent"
                                Rectangle {
                                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                                    height: 2
                                    color: tabFleet.checked ? root.accentColor : "transparent"
                                }
                            }
                        }
                        // 航线页：任务航点表 + 属性编辑。
                        // 选航线表而不是右键菜单，是因为任务常有上百个航点：
                        // 列表能通览、能交叉核对（地图上找不到的航点在列表里能找到），
                        // 而且高度编辑天然就该是个数值字段的位置。
                        TabButton {
                            id: tabRoute
                            text: "航线 " + missionModel.count
                            horizontalPadding: 12
                            contentItem: Text {
                                text: tabRoute.text; font.pixelSize: 12
                                color: tabRoute.checked ? "#ECEFF1" : "#8fa0ae"
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                color: "transparent"
                                Rectangle {
                                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                                    height: 2
                                    color: tabRoute.checked ? root.accentColor : "transparent"
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: 4
                        color: "#23233a"
                        border.color: "#3a3a55"; border.width: 1

                        StackLayout {
                            anchors.fill: parent; anchors.margins: 8
                            currentIndex: detailTabs.currentIndex

                            // ---- 详情页（分节 + 可滚动）----
                            // 用 Flickable 而不是 ListView：内容是三节异质结构
                            // （静态行 + 每块电池一组），ListView 处理不了嵌套分组。
                            // 也不用 ScrollView —— Qt 5.12 的 ScrollView 不会自动
                            // 把内容宽度对齐视口，显式 Flickable 更可控。
                            Flickable {
                                id: detailFlick
                                // 显式填充：StackLayout 对隐式尺寸为 0 的子项可能算成零高度，
                                // 那种情况不报错、只是静默看不见，很难查。
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                contentWidth: width
                                contentHeight: detailCol.implicitHeight
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar { }

                                ColumnLayout {
                                    id: detailCol
                                    width: detailFlick.width
                                    spacing: 3

                                    // ---------- 导航 ----------
                                    Text { text: "导航"; font.pixelSize: 12; font.bold: true; color: "#90A4AE"
                                           Layout.fillWidth: true }
                                    Repeater {
                                        model: navTelemetryModel
                                        delegate: TelemetryRow {
                                            Layout.fillWidth: true
                                            label: model.label; value: model.value; unit: model.unit
                                        }
                                    }

                                    // ---------- 动力 ----------
                                    // 每块电池一组。M3 从 BATTERY_STATUS 按 id 分组后
                                    // 增删 batteryModel，分组自动跟着变 —— 加电池不用改 UI。
                                    Text { text: "动力"; font.pixelSize: 12; font.bold: true; color: "#90A4AE"
                                           Layout.topMargin: 6; Layout.fillWidth: true }
                                    Repeater {
                                        model: batteryModel
                                        delegate: ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 3

                                            // 只有一块电池时不显示编号，避免多余标题
                                            Text {
                                                visible: batteryModel.count > 1
                                                text: "电池 " + (model.batteryIndex + 1)
                                                font.pixelSize: 11; color: "#8797a5"
                                                Layout.fillWidth: true
                                            }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "电压"; value: model.voltage; unit: "V" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "电流"; value: model.current; unit: "A" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "剩余"; value: model.remaining; unit: "%" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "已耗容量"; value: model.consumed; unit: "mAh" }
                                        }
                                    }

                                    // ---------- 状态 ----------
                                    Text { text: "状态"; font.pixelSize: 12; font.bold: true; color: "#90A4AE"
                                           Layout.topMargin: 6; Layout.fillWidth: true }
                                    Repeater {
                                        model: statusTelemetryModel
                                        delegate: TelemetryRow {
                                            Layout.fillWidth: true
                                            label: model.label; value: model.value; unit: model.unit
                                        }
                                    }
                                }
                            }

                            // ---- 机队页 ----
                            Item {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                ListView {
                                    id: droneListView
                                    anchors.fill: parent
                                    clip: true
                                    model: droneModel
                                    spacing: 2
                                    delegate: Text {
                                        text: "#" + model.sysid + "   " + model.callsign
                                        font.pixelSize: 12; color: "#B0BEC5"
                                    }
                                }
                                // 空态提示：必须放在 ListView 之后才叠在它上层
                                Text {
                                    anchors.centerIn: parent
                                    visible: droneModel.count === 0
                                    text: "未连接 — MAVLink 于 M3 接入"
                                    font.pixelSize: 11; color: "#8797a5"
                                }
                            }

                            // ---- 航线页：航点表 + 属性编辑 ----
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: 6

                                RowLayout {
                                    Layout.fillWidth: true
                                    Text {
                                        // 标明归属：每机一个任务，编辑对象搞错会把 A 的航线
                                        // 规划到 B 上。这个信息必须始终可见，不能只靠"我记得我选了谁"。
                                        text: root.currentDroneLabel + " · " + missionModel.count + " 航点"
                                              + (missionModel.count > 1
                                                 ? " · " + root.fmtDistance(root.missionDistanceM) : "")
                                        font.pixelSize: 11; color: "#8fa0ae"
                                        Layout.fillWidth: true; elide: Text.ElideRight
                                    }
                                    ActionButton {
                                        text: "航线文件"
                                        implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 74
                                        baseColor: "#3a3a55"; pressedColor: "#90CAF9"
                                        onClicked: {
                                            root.reloadMissionList()
                                            missionFileDialog.open()
                                        }
                                    }
                                }

                                // 航点表。列为 序号 / 命令 / 高度 / 距上一点。
                                // 「距上一点」比总长更有用：规划时最常问的是"这一段多长"。
                                ListView {
                                    id: wpListView
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true
                                    model: missionModel
                                    spacing: 2

                                    delegate: Rectangle {
                                        width: wpListView.width
                                        height: 22
                                        radius: 2
                                        color: root.selectedWaypoint === model.seq
                                               ? "#2f4a63" : "transparent"

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 4; anchors.rightMargin: 4
                                            spacing: 8

                                            Text { text: model.seq
                                                   font.pixelSize: 11; font.family: "Consolas"
                                                   color: "#8fa0ae"; Layout.preferredWidth: 20 }
                                            Text { text: root.cmdLabel(model.cmd)
                                                   font.pixelSize: 11; color: "#ECEFF1"
                                                   Layout.preferredWidth: 36 }
                                            Text { text: Number(model.alt).toFixed(0) + " m"
                                                   font.pixelSize: 11; font.family: "Consolas"
                                                   color: "#ECEFF1"; Layout.preferredWidth: 54 }
                                            Text { text: root.legDistanceText(index)
                                                   font.pixelSize: 11; font.family: "Consolas"
                                                   color: "#8fa0ae"
                                                   Layout.fillWidth: true; elide: Text.ElideRight }
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: root.selectedWaypoint = model.seq
                                        }
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        visible: missionModel.count === 0
                                        text: "航线为空 — 打开「编辑航线」后单击地图添加航点"
                                        font.pixelSize: 11; color: "#8797a5"
                                    }
                                }

                                // 选中航点的属性编辑。未选中时整块隐藏 ——
                                // 规范要求避免无关信息占据注意力。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    visible: root.selectedWaypoint > 0

                                    Text { text: "航点 " + root.selectedWaypoint
                                           font.pixelSize: 11; color: "#8fa0ae" }
                                    Item { Layout.fillWidth: true }

                                    // 命令类型用按钮而非下拉框：只有五项，全展开比"点开再选"
                                    // 少一次操作，而且当前类型始终可见（下拉框收起时看不到当前值）。
                                    // 宽度 36 而非 40：这一行还要放下删除按钮，窄窗口下才不至于溢出。
                                    Repeater {
                                        model: root.cmdTable
                                        delegate: ActionButton {
                                            text: modelData.label
                                            implicitHeight: 20
                                            font.pixelSize: 11
                                            Layout.preferredWidth: 36
                                            baseColor: root.selectedCmd === modelData.cmd
                                                       ? root.accentColor : "#3a3a55"
                                            pressedColor: "#90CAF9"
                                            onClicked: root.setSelectedCmd(modelData.cmd)
                                        }
                                    }

                                    // 删除按钮。原先只有 Delete/Backspace 快捷键：
                                    // ① 没有可见入口，操作员不知道能删（发现性问题）
                                    // ② 将来若改用触摸屏，没有任何办法删除航点
                                    // 放在命令按钮之后、并单独用红色区分 —— 不与步进/命令按钮混淆。
                                    // 取消确认对话框：删掉一个航点代价很小且可重建，
                                    // 每次都弹确认反而让正常操作变累赘。
                                    ActionButton {
                                        text: "删除"
                                        implicitHeight: 20
                                        font.pixelSize: 11
                                        Layout.preferredWidth: 40
                                        baseColor: "#5c2b2b"
                                        pressedColor: "#c94d4d"
                                        onClicked: root.deleteSelectedWaypoint()
                                    }
                                }

                                // 高度步进。用 ±10 / ±50 而不是文本框：
                                // 现场不易输错，也不必处理输入校验与虚拟键盘。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    visible: root.selectedWaypoint > 0

                                    Text { text: "相对高度"
                                           font.pixelSize: 11; color: "#8fa0ae" }
                                    ActionButton {
                                        text: "−50"; implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 40
                                        baseColor: "#3a3a55"; pressedColor: "#90CAF9"
                                        onClicked: root.stepSelectedAlt(-50)
                                    }
                                    ActionButton {
                                        text: "−10"; implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 40
                                        baseColor: "#3a3a55"; pressedColor: "#90CAF9"
                                        onClicked: root.stepSelectedAlt(-10)
                                    }
                                    Text {
                                        text: root.selectedAlt.toFixed(0) + " m"
                                        font.pixelSize: 12; font.family: "Consolas"
                                        color: "#ECEFF1"
                                        Layout.preferredWidth: 56
                                        horizontalAlignment: Text.AlignHCenter
                                    }
                                    ActionButton {
                                        text: "+10"; implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 40
                                        baseColor: "#3a3a55"; pressedColor: "#90CAF9"
                                        onClicked: root.stepSelectedAlt(10)
                                    }
                                    ActionButton {
                                        text: "+50"; implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 40
                                        baseColor: "#3a3a55"; pressedColor: "#90CAF9"
                                        onClicked: root.stepSelectedAlt(50)
                                    }
                                    Item { Layout.fillWidth: true }
                                }
                            }
                        }
                    }

                    // ================= 操作按钮 =================
                    // 只剩操作类按钮 —— 「退出程序」已移到标题行右侧，不再与高频操作相邻。
                    // 随可用宽度回流：够宽一行 3 个，窄了自动折成 2 列。
                    GridLayout {
                        Layout.fillWidth: true
                        columns: controlPanel.width < 360 ? 2 : 3
                        columnSpacing: 12
                        rowSpacing: 10

                        // 尺寸走 root.btnHeight 令牌：触摸/鼠标的选择确定后
                        // 只需改 uiScale 一个值即可整体放大，不必逐个改按钮。
                        // 原来叫"放置航点"，但只是生成假航点链。现在改为航点编辑模式的开关：
                        // 开启后单击地图即在该处追加航点。
                        // 用模式而不是"每点一次加一个"是因为加点的位置必须有意义 ——
                        // 必须由用户在地图上指定，不能由程序猜。
                        ActionButton {
                            text: root.waypointEditMode ? "结束编辑" : "编辑航线"
                            checkable: true
                            implicitHeight: root.btnHeight
                            Layout.fillWidth: true; Layout.minimumWidth: 96
                            onClicked: {
                                // 不把 checked 绑定到 waypointEditMode —— Button 会命令式改写
                                // checked，绑定会被破坏。改为以 checked 作为唯一模式来源；
                                // 模式只能由本按钮切换，两边不会失步。
                                // 若日后加入别的入口（快捷键/菜单），这里要改成双向同步。
                                root.waypointEditMode = checked
                                if (!checked) root.selectedWaypoint = -1
                            }
                        }
                        ActionButton {
                            text: satelliteMode ? "切换地图" : "切换卫星"
                            implicitHeight: root.btnHeight
                            Layout.fillWidth: true; Layout.minimumWidth: 96
                            onClicked: satelliteMode = !satelliteMode
                        }
                        ActionButton {
                            text: "互换内容"
                            implicitHeight: root.btnHeight
                            Layout.fillWidth: true; Layout.minimumWidth: 96
                            onClicked: contentSwapped = !contentSwapped
                        }
                    }
                }
            }
        }
        }
    }

    // ============ 地图内容（动态切换父容器） ============
    Item {
        id: mapContainer
        parent: contentSwapped ? rightTopArea : leftPanel
        visible: !videoFullscreen || !contentSwapped
        anchors.fill: parent
        clip: true

        // ============ 瓦片层：固定网格 + 整数键 ============
        // 原实现的 model 是 JS 数组绑定、经 getTileParams() 读到 mapCenterLat/Lon，
        // 于是**每次鼠标移动**都生成新数组 → 整个 model 重置 → 全部 delegate 销毁重建
        // → 所有 Image 重新请求。1600×900 视口约 42 个 delegate、约 10 MB 纹理 churn。
        //
        // 改为：model 只依赖整数属性 tx0/ty0/nx/ny —— 它们只在平移跨过 256px 瓦片边界时
        // 才变化。于是平移过程中只有 delegate 的 x/y 重新求值，model 不重建。
        //
        // 注意边界情形：跨过瓦片边界时 tx0 会 +1，所有 delegate 的 realTx 随之改变，
        // source 会整体重解析一次。但那时用到的 URL 绝大多数已在 QQuickPixmapCache 里，
        // 是缓存命中而非重新下载。收益在于：这件事从「每次鼠标移动」降到「每 256px 一次」。
        Item {
            id: tileLayer
            anchors.fill: parent
            clip: true

            readonly property int  maxN: Math.pow(2, mapZoom)
            readonly property real cxPx: lngToPixelX(mapCenterLon, mapZoom)
            readonly property real cyPx: latToPixelY(mapCenterLat, mapZoom)
            // 四周各多铺 1 块，避免一跨边界就露白边
            readonly property int  tx0:  Math.floor((cxPx - width  / 2) / tileSize) - 1
            readonly property int  ty0:  Math.floor((cyPx - height / 2) / tileSize) - 1
            readonly property int  nx:   Math.ceil(width  / tileSize) + 3
            readonly property int  ny:   Math.ceil(height / tileSize) + 3

            Repeater {
                // 整数 model：不会因平移而重建
                model: tileLayer.nx * tileLayer.ny

                delegate: Image {
                    // Qt 5.12 没有 required property（5.15+ 才有），用隐式 index 反算瓦片坐标
                    readonly property int tx: tileLayer.tx0 + (index % tileLayer.nx)
                    readonly property int ty: tileLayer.ty0 + Math.floor(index / tileLayer.nx)
                    // 注意必须限定 tileLayer. —— QML 作用域只含「本对象 + 组件根对象 + 全局 id」，
                    // 不含中间祖先（tileLayer 是祖先）。漏了限定就会 ReferenceError。
                    readonly property int realTx: ((tx % tileLayer.maxN) + tileLayer.maxN) % tileLayer.maxN
                    readonly property int srv: (realTx + ty) % 4 + 1
                    // 世界之外的行（极区之外）不请求：置空 source，而不是只改 visible ——
                    // 不可见的 Image 仍会发起请求并污染 QQuickPixmapCache。
                    // 这同时修掉了原来 realTy 被钳制导致顶行瓦片重复平铺的问题。
                    readonly property bool inWorld: ty >= 0 && ty < tileLayer.maxN

                    width: tileSize; height: tileSize
                    x: tx * tileSize - tileLayer.cxPx + tileLayer.width  / 2
                    y: ty * tileSize - tileLayer.cyPx + tileLayer.height / 2

                    // URL 里绝不能含 cache-buster，否则会直接废掉 QQuickPixmapCache 的复用
                    source: !inWorld ? ""
                        : (satelliteMode
                           ? "https://webst0" + srv + ".is.autonavi.com/appmaptile?style=6&x=" + realTx + "&y=" + ty + "&z=" + mapZoom
                           : "https://webrd0"  + srv + ".is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x=" + realTx + "&y=" + ty + "&z=" + mapZoom)

                    asynchronous: true
                    cache: true
                    smooth: false
                    fillMode: Image.Stretch
                }
            }
        }

        // ============ 平移 / 缩放 / 单击加点 ============
        // 声明顺序很关键：本 MouseArea 必须在航点标记之前（z 序更低），
        // 否则它会盖住标记，航点根本点不中 —— 原来就是反的，标记形同装饰。
        MouseArea {
            id: mapInput
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton

            // 单击与拖拽靠位移阈值区分。没有阈值的话手一抖就成了平移，
            // 永远点不出航点；反过来，阈值太大又会让小幅平移失效。
            readonly property int clickSlop: 4
            property real pressX: 0
            property real pressY: 0
            property bool dragMoved: false
            property real dragStartCenterLon: 0
            property real dragStartCenterLat: 0

            onPressed: {
                pressX = mouse.x; pressY = mouse.y
                dragMoved = false
                dragStartCenterLon = mapCenterLon
                dragStartCenterLat = mapCenterLat
            }
            onPositionChanged: {
                cursorLon = root.containerToLon(mouse.x)
                cursorLat = root.containerToLat(mouse.y)
                if (!pressed) return
                if (!dragMoved && (Math.abs(mouse.x - pressX) > clickSlop
                                || Math.abs(mouse.y - pressY) > clickSlop))
                    dragMoved = true
                if (dragMoved) {
                    mapCenterLon = pixelXToLng(lngToPixelX(dragStartCenterLon, mapZoom) - (mouse.x - pressX), mapZoom)
                    mapCenterLat = pixelYToLat(latToPixelY(dragStartCenterLat, mapZoom) - (mouse.y - pressY), mapZoom)
                }
            }
            onReleased: {
                if (dragMoved) return
                if (root.waypointEditMode)
                    root.addWaypointAt(root.containerToLat(mouse.y), root.containerToLon(mouse.x))
                else
                    root.selectedWaypoint = -1        // 空白处单击 = 取消选中
            }
            onWheel: {
                // 注意：onWheel 的作用域里没有 `mouse`，形参是 `wheel`。
                // 原代码写 mouse.x / mouse.y 是未定义引用，导致「以光标为锚点缩放」
                // 从未真正生效（缩放锚点落在 undefined）。这类错误只在用户滚动滚轮时
                // 才报出来，静态检查看不见。
                var delta = wheel.angleDelta.y > 0 ? 1 : -1
                var newZoom = Math.max(3, Math.min(18, mapZoom + delta))
                if (newZoom !== mapZoom) {
                    var wx = wheel.x, wy = wheel.y
                    var anchorLon = root.containerToLon(wx)
                    var anchorLat = root.containerToLat(wy)
                    mapZoom = newZoom
                    // 缩放后让同一经纬度仍落在光标处
                    mapCenterLon = pixelXToLng(lngToPixelX(anchorLon, mapZoom) - wx + mapContainer.width  / 2, mapZoom)
                    mapCenterLat = pixelYToLat(latToPixelY(anchorLat, mapZoom) - wy + mapContainer.height / 2, mapZoom)
                    cursorLon = anchorLon; cursorLat = anchorLat
                }
            }
        }

        // ============ 航线（画在标记之下）============
        Canvas {
            id: lineCanvas
            anchors.fill: parent

            property int _trigger: 0
            Connections {
                target: root
                onMapCenterLatChanged:    lineCanvas._trigger++
                onMapCenterLonChanged:    lineCanvas._trigger++
                onMapZoomChanged:         lineCanvas._trigger++
                onMissionRevisionChanged: lineCanvas._trigger++
            }

            // 合并重绘：平移/缩放时视口变化是高频的，但整屏 Canvas 重新栅格化 + 纹理上传
            // 很贵（1600×900 约 2-4ms CPU + 约 3.8MB 上传；若按 60Hz 顶着就是 228MB/s）。
            // 这里用 33ms 单次定时器把重绘频率封顶到约 30fps。
            Timer {
                id: lineRepaintTimer
                interval: 33
                repeat: false
                onTriggered: lineCanvas.requestPaint()
            }
            on_TriggerChanged: lineRepaintTimer.restart()

            onPaint: {
                var ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                if (missionModel.count < 2) return
                ctx.strokeStyle = "#4FC3F7"
                ctx.lineWidth = 2
                ctx.beginPath()
                for (var i = 0; i < missionModel.count; ++i) {
                    var m = missionModel.get(i)
                    var px = lngToPixelX(m.lon, mapZoom) - lngToPixelX(mapCenterLon, mapZoom) + mapContainer.width / 2
                    var py = latToPixelY(m.lat, mapZoom) - latToPixelY(mapCenterLat, mapZoom) + mapContainer.height / 2
                    if (i === 0) ctx.moveTo(px, py); else ctx.lineTo(px, py)
                }
                ctx.stroke()
            }
        }

        // ============ 航点标记（最上层，可点选 / 可拖动）============
        Repeater {
            model: missionModel
            delegate: Item {
                id: wpItem
                // -width/2 让标记的"中心"落在经纬度对应的像素点上。
                // 拖拽换算依赖这一点（cursor 容器坐标 = wpItem.x + mouse.x，
                // 且该点即标记中心），两边必须一致，否则拖起来会漂。
                x: root.lngToPixelX(model.lon, root.mapZoom)
                   - root.lngToPixelX(root.mapCenterLon, root.mapZoom)
                   + mapContainer.width / 2 - width / 2
                y: root.latToPixelY(model.lat, root.mapZoom)
                   - root.latToPixelY(root.mapCenterLat, root.mapZoom)
                   + mapContainer.height / 2 - height / 2
                width: 26; height: 26
                z: wpMouse.pressed ? 100 : 10

                // 选中环
                Rectangle {
                    anchors.centerIn: parent
                    width: 26; height: 26; radius: 13
                    color: "transparent"
                    border.width: 2
                    border.color: "#FFD54F"
                    visible: root.selectedWaypoint === model.seq
                }
                // 标记本体。2px 白环是必需的：地图影像底色任意，
                // 没有白环的标记在亮影像或暗影像上都会糊掉。
                Rectangle {
                    anchors.centerIn: parent
                    width: 16; height: 16
                    radius: root.markerRadius(model.cmd)
                    color: "#1565C0"
                    border.width: 2
                    border.color: "white"
                }
                // 序号：MAVLink 的 seq 是任务项标识，必须能和上传的航线对上号
                Text {
                    anchors.centerIn: parent
                    text: model.seq
                    font.pixelSize: 9
                    font.bold: true
                    color: "white"
                }
                MouseArea {
                    id: wpMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor

                    property bool moved: false
                    property real pressX: 0
                    property real pressY: 0

                    onPressed: {
                        root.selectedWaypoint = model.seq
                        pressX = mouse.x; pressY = mouse.y
                        moved = false
                    }
                    onPositionChanged: {
                        if (!pressed) return
                        if (Math.abs(mouse.x - pressX) > 2 || Math.abs(mouse.y - pressY) > 2)
                            moved = true
                        if (!moved) return
                        // 把光标位置换算成经纬度写回模型，而**不是**直接改标记的 x/y。
                        // 直接改 x/y 会破坏"标记位置 ← 模型"的绑定，之后再平移地图，
                        // 这个标记就原地不动了 —— 这类 bug 要等下次平移才暴露，很难查。
                        missionModel.setProperty(index, "lon", root.containerToLon(wpItem.x + mouse.x))
                        missionModel.setProperty(index, "lat", root.containerToLat(wpItem.y + mouse.y))
                        root.missionRevision++
                    }
                }
            }
        }

        // 地图状态角标（左上）
        // 「航点数」是任务状态、「卫星/普通」是地图状态，两者都不属于遥测。
        // 原先放在遥测标题行里是分类错误：操作员找地图信息不该去遥测面板找。
        Rectangle {
            anchors.left: parent.left; anchors.top: parent.top; anchors.margins: 8
            width: mapInfoText.width + 16; height: mapInfoText.height + 6
            color: "#CC000000"; radius: 4
            Text {
                id: mapInfoText
                anchors.centerIn: parent
                // 编辑模式必须持续可见 —— 规范要求"持续指示运行模式"。
                // 模式是持续性状态，不能只在按下按钮的一瞬间反馈。
                text: "航点 " + missionModel.count
                      + (missionModel.count > 1 ? " · " + root.fmtDistance(root.missionDistanceM) : "")
                      + " · " + (satelliteMode ? "卫星" : "普通")
                      + (root.waypointEditMode ? "   ● 编辑中" : "")
                font.pixelSize: 12
                color: root.waypointEditMode ? "#FFD54F" : "#ECF0F1"
            }
        }

        // 坐标叠加（左下）
        Rectangle {
            anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: 8
            width: coordText.width + 16; height: coordText.height + 8; color: "#CC000000"; radius: 4
            Text { id: coordText; anchors.centerIn: parent
                text: "Lat: " + cursorLat.toFixed(6) + "  Lon: " + cursorLon.toFixed(6) + "  Zoom: " + mapZoom
                font.pixelSize: 12; font.family: "Consolas"; color: "white" }
        }

        // ============ 地图工具（右上竖排）============
        // 原先只有滚轮缩放、没有按钮：触控板用户、以及需要精确单步缩放时都不好用。
        // 全屏按钮并入这一列，使地图上的工具集中在一处而不是散落。
        Column {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 8
            spacing: 6

            MapToolButton {
                glyph: "+"
                onClicked: root.zoomBy(1)
            }
            MapToolButton {
                glyph: "−"
                onClicked: root.zoomBy(-1)
            }
            MapToolButton {
                // 全屏只在"地图位于左栏"时出现：内容互换后地图在右上角，
                // 全屏语义由视频区那个按钮承担，两个都显示会让人不知道全屏的是什么。
                visible: !contentSwapped
                glyph: mapFullscreen ? "⊟" : "⊞"
                onClicked: mapFullscreen = !mapFullscreen
            }
        }
    }

    // ============ 图片/视频占位（动态切换父容器） ============
    Rectangle {
        id: videoContainer
        parent: contentSwapped ? leftPanel : rightTopArea
        anchors.fill: parent
        color: "#1a1a2e"

        Image { id: videoImage; anchors.fill: parent; source: ""; fillMode: Image.PreserveAspectFit
                visible: source != "" }

        // 常驻角标：无论区内是视频还是空占位，都能一眼认出这是视频区。
        // 原先只有一句居中文本、且 visible 条件写反（只在内容互换后才显示），
        // 默认态下区里没有任何标识，看不出这里是视频区。
        Rectangle {
            anchors.left: parent.left; anchors.top: parent.top; anchors.margins: 8
            width: videoHint.width + 12; height: videoHint.height + 6
            radius: 3; color: "#80000000"
            Text { id: videoHint; anchors.centerIn: parent
                   text: "视频 / 图像"; font.pixelSize: 12; color: "#B0BEC5" }
        }

        // 空占位文字：没有视频源时就显示。M5 接上视频后 source 非空，它自动消失。
        Text { anchors.centerIn: parent; text: "视频 / 图像区域"; font.pixelSize: 18; color: "#555"
               visible: videoImage.source == "" }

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
        Item {
            anchors.fill: parent

            // 顶部居中：航向
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top; anchors.topMargin: 8
                width: hudHdgText.width + 16; height: hudHdgText.height + 6
                radius: 3; color: "#66000000"
                Text {
                    id: hudHdgText
                    anchors.centerIn: parent
                    text: "HDG " + root.hudHeading
                    font.pixelSize: 13; font.bold: true
                    font.family: "Consolas"; color: "#E8F5E9"
                }
            }

            // 左下：相对高度
            Rectangle {
                anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: 8
                width: hudAltText.width + 16; height: hudAltText.height + 6
                radius: 3; color: "#66000000"
                Text {
                    id: hudAltText
                    anchors.centerIn: parent
                    text: "ALT " + root.hudAltitude + " m"
                    font.pixelSize: 13; font.bold: true
                    font.family: "Consolas"; color: "#E8F5E9"
                }
            }

            // 右下：地速
            Rectangle {
                anchors.right: parent.right; anchors.bottom: parent.bottom; anchors.margins: 8
                width: hudSpdText.width + 16; height: hudSpdText.height + 6
                radius: 3; color: "#66000000"
                Text {
                    id: hudSpdText
                    anchors.centerIn: parent
                    text: "GS " + root.hudSpeed + " m/s"
                    font.pixelSize: 13; font.bold: true
                    font.family: "Consolas"; color: "#E8F5E9"
                }
            }
        }

        // 全屏按钮（仅在左侧时显示）
        Rectangle {
            visible: contentSwapped
            anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 8
            width: 32; height: 32; radius: 4; color: "#CC000000"
            Text { anchors.centerIn: parent; text: videoFullscreen ? "⊟" : "⊞"; font.pixelSize: 18; color: "white" }
            MouseArea { anchors.fill: parent; onClicked: videoFullscreen = !videoFullscreen; cursorShape: Qt.PointingHandCursor }
        }
    }

    // ============ 数据与功能 ============
    // 任务航线 —— 全应用唯一的航点数据源。
    // 字段按 MAVLink 任务项（WPL110）组织：seq 连续从 1 起，cmd 为 MAV_CMD_*，
    // alt 为**相对起飞点**高度（对应 frame=3 GLOBAL_RELATIVE_ALT）。
    // 这样组织是为了日后能直接上传飞控，也能导出成 QGC/Mission Planner 认的格式
    // 做交叉验证 —— 用自定义格式存会在这里埋一个必然要还的债。
    ListModel { id: missionModel }

    // 删除选中航点。规范要求交互控件有键盘等价操作；
    // 航点编辑是高频动作，每次删除都去右键菜单会非常低效。
    Shortcut {
        sequences: [StandardKey.Delete, "Backspace"]
        // 必须排除"对话框打开"的情况。QML 的 Shortcut 默认是 Qt.WindowShortcut：
        // 只要窗口有焦点就生效，而且会在焦点项之前拦截按键 ——
        // 结果是在"航线文件"对话框里输入文件名时按退格，会删掉选中的航点而不是删字符。
        // 这类冲突只有真正往文本框里打字才会暴露，静态检查与"能启动"都发现不了。
        enabled: root.selectedWaypoint > 0 && !missionFileDialog.visible
        onActivated: root.deleteSelectedWaypoint()
    }

    // ============ 遥测字段：按行业（QGC / Mission Planner / 适航文件）共识分组 ============
    // 分两层：常驻关键项永远可见，详情项进标签页可滚动。
    // 依据：电池不是一个数（电压/电流/容量/剩余%），GPS 也不是一个数（星数/fix/HDOP），
    // HDOP 与解锁状态是"能不能飞"的判据；告警是安全关键项。
    // M3 接入 MAVLink 后只需更新 value，面板结构不用动。

    // 常驻关键 7 项 —— "飞的时候必须盯着"
    // 注意没有"航向"：航向已由罗盘承载。规范要求"最小化信息密度、避免重复数据"，
    // 仪表与数值并存会让面板变成两套重复信息，扫视反而更慢。
    // 加垂直高度带时同理，届时应删掉"相对高度"这一行。
    ListModel {
        id: keyTelemetryModel
        ListElement { label: "相对高度"; value: "—"; unit: "m" }     // GLOBAL_POSITION_INT.relative_alt
        ListElement { label: "地速";     value: "—"; unit: "m/s" }   // VFR_HUD.groundspeed
        ListElement { label: "电压";     value: "—"; unit: "V" }     // BATTERY_STATUS
        ListElement { label: "剩余";     value: "—"; unit: "%" }     // BATTERY_STATUS
        ListElement { label: "GPS";      value: "—"; unit: "" }      // GPS_RAW_INT 星数/fix
        ListElement { label: "链路";     value: "—"; unit: "%" }     // RADIO_STATUS
        ListElement { label: "模式";     value: "—"; unit: "" }      // HEARTBEAT.custom_mode
    }

    // 详情·导航（8 项）
    // 注意：没有"空速"—— 本项目是多旋翼，没有空速计，显示空速只会在
    // 那一栏看到 0 或"—"，属误导。若日后要支持固定翼，按 HEARTBEAT.type ==
    // MAV_TYPE_FIXED_WING 条件插入该行即可。
    ListModel {
        id: navTelemetryModel
        ListElement { label: "纬度";       value: "—"; unit: "°" }
        ListElement { label: "经度";       value: "—"; unit: "°" }
        ListElement { label: "海拔 MSL";   value: "—"; unit: "m" }
        ListElement { label: "升降速度";   value: "—"; unit: "m/s" }
        ListElement { label: "距 Home";    value: "—"; unit: "m" }
        ListElement { label: "到下一航点"; value: "—"; unit: "m" }
        ListElement { label: "航点方位";   value: "—"; unit: "°" }
        ListElement { label: "当前航点";   value: "—"; unit: "" }
    }

    // 详情·电池 —— 一架机一块。
    // 现在是单电池，与机型匹配；但结构是数据驱动的：M3 收到 BATTERY_STATUS 时
    // 按 id 字段分组，有新的 id 就 append 一项，消失就 remove。
    // 面板用 Repeater 渲染，所以「加电池 / 自动识别」不需要改任何 UI 代码。
    // 这也是 MAVLink 的原生语义：多电池 = 多条不同 id 的 BATTERY_STATUS 流。
    ListModel {
        id: batteryModel
        ListElement { batteryIndex: 0; voltage: "—"; current: "—"; remaining: "—"; consumed: "—" }
    }

    // 详情·状态（4 项）
    ListModel {
        id: statusTelemetryModel
        ListElement { label: "HDOP";       value: "—"; unit: "" }
        ListElement { label: "解锁状态";   value: "—"; unit: "" }
        ListElement { label: "飞行时间";   value: "—"; unit: "" }
        ListElement { label: "传感器健康"; value: "—"; unit: "" }
    }

    // 告警：低压 / 丢星 / 链路断 / 传感器异常。空 = 无告警，告警条自动隐藏。
    ListModel { id: alarmModel }

    readonly property string alarmText: {
        var parts = []
        for (var i = 0; i < alarmModel.count; ++i)
            parts.push(alarmModel.get(i).text)
        return parts.join("   ·   ")
    }

    // 机队注册表（>16 架）。M3 由 C++ 侧 DroneRegistry 填充，此处仅占位。
    ListModel { id: droneModel }

    // 原 placePoint() 已删除。它只能生成"固定偏移的假航点链"
    // （每个点在上一个点基础上前移 lon+0.0011 / lat-0.0009），不是真实航点。
    // 现在航点由 addWaypointAt() 按地图点击位置生成，数据在 missionModel 里。

    // ============ 航线文件对话框 ============
    // 用 Controls 2 的 Dialog（纯 QML，走 Popup），而不是 QtQuick.Dialogs 的 FileDialog ——
    // 后者在桌面上依赖 QtWidgets 与 QApplication，为了一个文件选择把 widgets 和
    // QApplication 加回来不划算，也会撤销 Controls 2 迁移的清理。
    // 改为"受管任务目录 + 按名存取"：对地面站来说，任务集中在可预期的目录、
    // 按名字管理，比在文件系统里翻找更合适，也便于备份与交接。
    Dialog {
        id: missionFileDialog
        anchors.centerIn: parent
        modal: true
        padding: 16

        background: Rectangle {
            color: "#2d2d44"
            radius: 8
            border.width: 1
            border.color: "#5a5a7a"
        }

        ColumnLayout {
            implicitWidth: Math.min(360, root.width - 100)
            spacing: 10

            Text { text: "航线文件"; font.pixelSize: 14; font.bold: true; color: "#ECEFF1"
                   Layout.fillWidth: true }

            // 明确标出这条航线属于哪一架。每机一个任务，一旦操作员搞错对象，
            // 就会把 A 机的航线规划到 B 机上 —— 这是安全相关的信息，必须显著。
            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                Rectangle {
                    width: 10; height: 10; radius: 2
                    color: root.activeDroneColor
                    border.width: 1; border.color: "#101010"
                }
                Text {
                    text: "当前飞机 " + root.currentDroneLabel
                          + (root.activeDroneOnline ? "" : "（航线暂存于 unassigned）")
                    font.pixelSize: 12; color: "#ECEFF1"
                    Layout.fillWidth: true; elide: Text.ElideRight
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text { text: "名称"; font.pixelSize: 12; color: "#8fa0ae" }
                TextField {
                    id: missionNameField
                    Layout.fillWidth: true
                    placeholderText: "航线名称"
                    text: "mission"
                    color: "#ECEFF1"
                    font.pixelSize: 12
                    selectByMouse: true
                    background: Rectangle {
                        color: "#1f2433"; radius: 4
                        border.width: 1; border.color: "#3a3a55"
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                ActionButton {
                    text: "保存"
                    implicitHeight: 28; font.pixelSize: 12
                    Layout.fillWidth: true
                    onClicked: root.doSaveMission()
                }
                ActionButton {
                    text: "载入"
                    implicitHeight: 28; font.pixelSize: 12
                    Layout.fillWidth: true
                    baseColor: "#3a3a55"; pressedColor: "#90CAF9"
                    onClicked: root.doLoadMission(missionNameField.text)
                }
            }

            Text { text: "已有航线（单击载入）"; font.pixelSize: 11; color: "#8fa0ae"
                   Layout.fillWidth: true }

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 110

                ListView {
                    id: missionListView
                    anchors.fill: parent
                    clip: true
                    model: missionListModel
                    spacing: 2
                    delegate: Rectangle {
                        width: missionListView.width
                        height: 22
                        radius: 2
                        color: rowHover.containsMouse ? "#2f4a63" : "transparent"
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 4
                            text: model.name
                            font.pixelSize: 12; color: "#ECEFF1"
                        }
                        MouseArea {
                            id: rowHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.doLoadMission(model.name)
                        }
                    }
                }

                // 空态：放在 ListView 之后才叠在它上层
                Text {
                    anchors.centerIn: parent
                    visible: missionListModel.count === 0
                    text: "（目录下暂无航线）"
                    font.pixelSize: 11; color: "#8797a5"
                }
            }

            // 提示行：成功与失败都走这里。
            // 旧的 geometryfilehandler 打开失败只返回 false，调用方无从知道原因 ——
            // 这里改成 C++ 侧带出可读消息，界面必有反馈。
            Text {
                Layout.fillWidth: true
                text: missionFile.lastMessage
                font.pixelSize: 11
                color: missionFile.lastOk ? "#8bbf8e" : "#ff8a80"
                wrapMode: Text.WordWrap
            }

            Text {
                Layout.fillWidth: true
                text: "目录：" + missionFile.droneDir(root.currentDroneKey)
                font.pixelSize: 10
                color: "#8797a5"
                wrapMode: Text.WrapAnywhere
            }

            ActionButton {
                text: "关闭"
                implicitHeight: 28; font.pixelSize: 12
                Layout.fillWidth: true
                baseColor: "#3a3a55"; pressedColor: "#6b6b8a"
                onClicked: missionFileDialog.close()
            }
        }
    }

    // ============ 退出确认对话框 ============
    Rectangle {
        visible: showExitDialog
        anchors.fill: parent
        color: "#80000000"
        z: 1000

        MouseArea { anchors.fill: parent; onClicked: showExitDialog = false }

        Rectangle {
            anchors.centerIn: parent
            width: 320; height: 160
            radius: 8; color: "#2d2d44"
            border.color: "#555"; border.width: 1

            MouseArea { anchors.fill: parent }

            ColumnLayout {
                anchors.fill: parent; anchors.margins: 20
                spacing: 20

                Text {
                    text: "确认退出程序？"
                    font.pixelSize: 16; color: "white"
                    horizontalAlignment: Text.AlignHCenter
                    Layout.fillWidth: true
                }

                RowLayout {
                    Layout.fillWidth: true; spacing: 20

                    ActionButton {
                        text: "确认退出"
                        Layout.fillWidth: true; Layout.preferredHeight: 40
                        onClicked: Qt.quit()
                    }
                    ActionButton {
                        text: "取消"
                        baseColor: "#666"; pressedColor: "#999"
                        Layout.fillWidth: true; Layout.preferredHeight: 40
                        onClicked: showExitDialog = false
                    }
                }
            }
        }
    }
}
