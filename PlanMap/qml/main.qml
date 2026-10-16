import QtQuick 2.12
import QtQuick.Window 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12
import QtPositioning 5.12
import Qt.labs.settings 1.0
import "components"
import "components/TimeFmt.js" as TimeFmt

// M2 步骤一：已从 QtQuick.Controls 1.4 + Controls.Styles 1.4 迁到 Controls 2.12。
// 瓦片引擎、无边框窗口等本步骤不动，待步骤二整体替换为异步 TileImageProvider。
ApplicationWindow {
    id: root
    visible: true

    // ---- 自适应尺寸 ----
    // 目标分辨率 1920×1080（2026-10-15 用户指定，即"2K"档）：窗口默认
    // 铺满 1920×1080 工作区；屏幕更小时按可用桌面收缩 —— 无边框窗口
    // 超屏的后果是右下按钮直接不可达，不能超。
    readonly property int availW: Screen.desktopAvailableWidth
    readonly property int availH: Screen.desktopAvailableHeight
    width:  Math.min(1920, availW)
    height: Math.min(1080, availH)
    // 下限同时受屏幕约束：屏幕本身比下限还小时不能让窗口大于屏幕
    minimumWidth:  Math.min(1024, availW)
    minimumHeight: Math.min(640,  availH)

    // 无边框窗口（P3 改造，2026-10-11）：系统标题栏已由 C++ WM_NCCALCSIZE
    // 吃掉（src/core/framelesshelper.cpp，原生 WM_NCHITTEST 提供系统级
    // 拖动/8 向缩放/Aero Snap——Qt 5.12 无 startSystemMove 的约束就此
    // 解除），顶部状态栏即自绘标题栏（整条可拖动、双击最大化）。窗口
    // 控制途径：双击顶栏最大化/还原、任务栏点击最小化/还原、Alt+Space
    // 系统菜单、关闭走右栏"退出"按钮（带确认框）或 Alt+F4。
    // 保留 minimumWidth / minimumHeight：原生 sizing 循环经 WM_GETMINMAXINFO
    // 仍受其约束，「用户缩放窗口 → 布局实时回流」继续成立。
    title: "UAV Mission Planner"
    color: Theme.bgDeep
    // 统一 UI 字体：Controls 2 子控件（按钮/页签/下拉框）继承此设置。
    // 中文按字形回退到系统字体（微软雅黑），数值读数仍单独用 Consolas 等宽。
    font.family: "Segoe UI"

    // 退出时停掉自己的 QML Timer。
    // 背景：偶尔（实测约 6 次里 1 次）退出时会打印
    //   QObject::~QObject: Timers cannot be stopped from another thread
    // 这是关闭时序竞态 —— 引擎析构时仍有 Timer 处于活动状态。
    // **尚未确认根因**：可能来自这个 Timer，也可能来自 Qt Quick Controls 内部
    // （ToolTip/ScrollBar/Popup 都有内部计时器）。这里只做了针对自己代码的
    // 确定性清理；若日后该警告变频繁，需要另找来源。
    // 影响面：仅退出时一行 stderr，不影响运行。
    onClosing: {
        lineRepaintTimer.stop()
        // 退出时序守卫：析构期 mavlinkLink 的 linkStateChanged 仍会触发
        // refreshTelemetryModels，而 vehicleRegistry 可能已销毁——
        // 调 fleetSnapshot() 会抛 TypeError（退出 stderr 噪音，实测）。
        root.appClosing = true
    }
    property bool appClosing: false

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

    // ---- 视频悬浮（2026-10-16 用户需求）----
    // 视频既可停靠右栏（videoHost），也可按住拖到地图上方悬浮，再拖回右栏
    // 投放区停靠。悬浮 = videoContainer 换父到 root.contentItem（z 序：地图
    // 之上、对话框/设置页之下——contentItem 声明顺序天然保证，见
    // videoContainer 注释），停靠 = 回 videoHost。单实例换父，解码帧照常渲染。
    // videoDocking：回停靠动画进行中（期间仍挂 contentItem，动画结束后才
    // 换父归位——动画写 x/y 与 floatW/H，换父后几何由布局绑定接管）。
    // videoDragOverDock：悬浮拖拽中画面中心悬在右栏投放区，高亮提示可回停靠。
    // 与互换态（contentSwapped）互斥：悬浮中点互换先瞬时归位再互换
    // （同一事件内同步完成，无中间帧，见地图工具列互换按钮）。
    property bool videoFloating: false
    property bool videoDocking: false
    property bool videoDragOverDock: false
    // 窗口缩放时悬浮面板跟随钳位，避免缩窗后面板留在可视范围外
    onWidthChanged: if (videoFloating) videoContainer.clampFloatPos()
    onHeightChanged: if (videoFloating) videoContainer.clampFloatPos()

    // ---- 离线包（瓦片预下载）----
    property int  offlinePackRadiusKm: 5
    property int  offlinePackZoomMax: 17
    // zoomMin 自动 = zoomMax - 3（低缩放瓦片数少、覆盖大，多下几层不亏）
    readonly property int offlinePackZoomMin:
        Math.max(9, offlinePackZoomMax - 3)
    property bool offlinePackRoadmap: true
    property bool offlinePackSatellite: true
    property bool offlinePackDone: false

    // 视频 HUD 叠加的数值（半透明小字压在画面上）。
    // M3 接入 MAVLink 后绑定到当前飞机的 C++ 状态属性（带 NOTIFY 信号）。
    // 注：这里没有直接复用 keyTelemetryModel —— QML 里用 get(i) 读 ListModel
    // 不会建立依赖，值变了界面不刷新；ListModel 只有在 Repeater delegate 内
    // 按 model.role 访问才具备响应性。故 HUD 走独立属性。
    property var vehicle: (typeof vehicleRegistry !== "undefined")
                          ? vehicleRegistry.current : null
    property string hudHeading:
        vehicle && vehicle.navigationValid ? Math.round(vehicle.heading).toString() : "—"
    property string hudAltitude:
        vehicle && vehicle.positionValid ? vehicle.altRel.toFixed(1) : "—"
    property string hudSpeed:
        vehicle && vehicle.navigationValid ? vehicle.groundSpeed.toFixed(1) : "—"

    // ---- O3：流画幅比（宽/高）----
    // 来源是 videoImage 的隐式尺寸（Image 加载后 implicitWidth/implicitHeight
    // = 帧原生尺寸，加载前为 0）。有流时视频区高度按比例给——PreserveAspectFit
    // 下 1/3 栏高会让画面上下留黑边（16:9 流在 640×213 区只用 640×360 的
    // 中段）；比例未知/无流时回退 1/3 占位（原状）。上限 1/2 栏高：视频
    // 再大就挤占遥测/操作区的常驻空间，右栏的主体仍是控制。
    // 注意：不能用 Qt 6 的 implicitSourceSize（Qt 5.12 的 Image 无此属性，
    // 引用它会抛 TypeError 且绑定永久死亡——无真实属性可建立依赖）。
    readonly property real streamAspect:
        videoImage.implicitHeight > 0
        ? videoImage.implicitWidth / videoImage.implicitHeight
        : 0

    // ---- 尺寸令牌（单点控制整体尺度）----
    // uiScale 按屏幕自动分档（availW 是 DPI 缩放后的逻辑像素）：
    //   <2200（1080P 及以下）1.0；2200~3299（2K/4K@150%）1.2；≥3300（4K@100%）1.4
    // 4K@100% 无系统缩放时物理字过小是野外语读的硬伤，靠 uiScale 补偿；
    // 触摸屏确认后在此处再抬档即可整体放大到 44px 触摸标准，不必逐个改尺寸。
    // 固定窗口分辨率档（设置页）：下调缩放上限，避免小窗口大字体溢出。
    readonly property real uiScale: {
        var base = availW >= 3300 ? 1.4 : availW >= 2200 ? 1.2 : 1.0
        // 自适应/铺满档保持 base 不变
        if (appSettings.windowResolution === 1) return Math.min(base, 1.0)   // 1280×720
        if (appSettings.windowResolution === 2) return Math.min(base, 1.15)  // 1600×900
        if (appSettings.windowResolution === 3) return Math.min(base, 1.2)   // 1920×1080
        return base
    }
    // 圆形仪表直径：2026-10-15 用户指定放大 1/2 —— 132→198（窄右栏回退
    // 100→150 同比例）。不再乘 uiScale：五联仪表行（198×2 + 3 竖条 +
    // 间距 ≈ 576px 内容宽）必须放进 640px 右栏，乘 uiScale 1.4 档会溢出；
    // 仪表内部字号随直径自适应，固定 198 在 4K@100% 下仍大于旧值
    // 132×1.4=185。controlPanel 尺寸由 Layout 决定，不依赖 gaugeSize，
    // 无绑定循环。
    readonly property int  gaugeSize: controlPanel.width < 600 ? 150 : 198
    readonly property int  btnHeight: Math.round(44 * uiScale)    // 操作按钮高
    readonly property int  panelGap:  Math.round(10 * uiScale)    // 面板内间距
    // 小按钮令牌（B-2）：页签内/标题行的紧凑按钮原先写死 20/22/24/40px，
    // 全部绕过了 btnHeight 令牌 —— 大屏（uiScale 1.2/1.4）上热区物理过小。
    // 统一收进令牌随 uiScale 缩放；44px 全达标需要行高体系重构（第四批），
    // 本批先保证大屏等比放大。
    readonly property int  szSmall:  Math.round((touchMode ? 44 : 22) * (touchMode ? 1.0 : uiScale))     // 标题行/告警条按钮
    readonly property int  szTiny:   Math.round((touchMode ? 44 : 20) * (touchMode ? 1.0 : uiScale))     // 页签内按钮
    // 触摸模式（B-2 第四批）+ 设置页手动覆盖（P4 设置页）。
    // appSettings.touchModeOverride：-1 = 自动（默认），1 = 强制开，0 = 强制关。
    // 自动档维持原判定：大屏（uiScale≥1.2，野外一体机概率高）自动开启；
    // 低分屏触摸设备用启动参数 -touch 强制开启。手动档永久压过自动判定，
    // 设置页改动即时生效（touchMode 是 readonly 绑定，依赖变化自动重算）。
    // 紧凑行的高与宽在触摸档整体抬升，
    // RowLayout 的 implicitHeight 随最大子项自动长高，无需逐行改布局。
    readonly property bool touchMode:
        appSettings.touchModeOverride === 1
        || (appSettings.touchModeOverride === -1
            && (uiScale >= 1.2 || Qt.application.arguments.indexOf("-touch") >= 0))
    // 强调色（控件选中态）。原先 TabBar 选中线、按钮选中态各自写死不同的蓝，
    // 散落的字面量迟早会不一致。新增控件请一律取这个值。
    readonly property color accentColor: Theme.accent

    // ---- 顶部状态栏：当前在控飞机 ----
    // 多机作业时这是最要命的缺失项：不知道自己在控哪一架，就可能把指令
    // 下给错误的飞机。规范把"系统状态反馈不足"列为 GCS 常见人因缺陷，
    // 而"在控哪架"是其中后果最严重的一条。
    // M3 接入 DroneRegistry 后由选中机绑定：颜色取该机识别色（与地图机标、
    // 机队列表同色，三处必须一致，否则色彩编码就失去意义）。
    property bool activeDroneOnline:
        vehicle && vehicle.heartbeatValid && mavlinkLink && mavlinkLink.linkState === 2
    property color activeDroneColor: activeDroneOnline ? Theme.accent : Theme.borderStrong
    property string activeDroneLabel:
        activeDroneOnline ? ("飞机 " + vehicle.sysid) : "— 未连接"
    property string activeDroneLink: {
        if (typeof mavlinkLink === "undefined") return "无链路"
        switch (mavlinkLink.linkState) {
        case 0: return "未监听"
        case 1: return "等待心跳"
        case 2: return "已连接"
        case 3: return "链路丢失"
        default: return "未知"
        }
    }
    property int activeDroneSysid:
        activeDroneOnline && vehicle ? vehicle.sysid : 0
    property real controlTakeoffAltitude: 10
    property string pendingControlAction: ""
    property string pendingControlMode: ""

    // 任务归属的飞机标识 —— "每机一个航线任务"的落地方式。
    // 任务目录按它分：missions/<key>/。未连接时归入 unassigned，
    // 允许"先在办公室规划、连上再上传"这个常见流程，但目录名要明确它还不属于任何一架。
    readonly property string currentDroneKey:
        activeDroneOnline ? String(activeDroneSysid) : "unassigned"
    readonly property string currentDroneLabel:
        activeDroneOnline ? ("飞机 " + activeDroneSysid) : "未连接"

    function telemetryValue(valid, value, decimals) {
        return valid ? Number(value).toFixed(decimals) : "—"
    }

    // 控制确认弹窗主按钮的语义色（P2 评审修复）：
    //   arm/disarm → 暗红（后果最重，与清除任务/退出同档）；
    //   takeoff/rtl/land → 橙棕（飞行中机动，返航告警同族）；
    //   mode → 主蓝（低危切换）。弹窗打开时按 pendingControlAction 重估。
    readonly property color confirmActionColor:
        pendingControlAction === "arm" || pendingControlAction === "disarm"
        ? Theme.dangerDeep
        : pendingControlAction === "takeoff" || pendingControlAction === "rtl"
          || pendingControlAction === "land"
        ? Theme.cautionDeep
        : Theme.accentDeep
    readonly property color confirmActionPressedColor:
        pendingControlAction === "arm" || pendingControlAction === "disarm"
        ? Theme.dangerDeepPressed
        : pendingControlAction === "takeoff" || pendingControlAction === "rtl"
          || pendingControlAction === "land"
        ? Theme.cautionDeepPressed
        : Theme.accent

    function requestControl(action, mode) {
        if (!controlActionEnabled(action))
            return
        pendingControlAction = action
        pendingControlMode = mode || ""
        controlConfirmDialog.open()
    }

    function controlActionEnabled(action) {
        var v = root.vehicle
        // controlConfirmCheck 判空：窗口关闭的拆除序列里绑定仍会重估，
        // 此时该 CheckBox 已销毁（undefined），直接访问 .checked 会刷 TypeError
        if (!flightControl.canControl || !controlConfirmCheck
                || !controlConfirmCheck.checked || !v)
            return false

        switch (action) {
        case "arm": return !v.armed
        case "disarm": return v.armed && v.landedStateValid && v.landedState === 1
        case "takeoff":
            return v.armed && v.flightMode === "GUIDED"
                    && v.gpsValid && v.positionValid
                    && root.controlTakeoffAltitude >= 1
                    && root.controlTakeoffAltitude <= 100
        case "rtl": return v.armed && v.gpsValid && v.homeValid
        case "land": return v.armed
        case "mode": return true
        default: return false
        }
    }

    function controlActionDisabledReason(action) {
        var v = root.vehicle
        if (!flightControl.canControl)
            return flightControl.blockReason
        if (!controlConfirmCheck.checked)
            return "请确认当前连接是 SITL 仿真"
        if (!v)
            return "没有当前飞机"

        switch (action) {
        case "arm":
            return v.armed ? "飞机已经解锁" : ""
        case "disarm":
            if (!v.armed)
                return "飞机尚未解锁"
            if (!v.landedStateValid)
                return "等待有效的落地状态"
            return v.landedState === 1 ? "" : "仅允许飞机在地面时上锁"
        case "takeoff":
            if (!v.armed)
                return "起飞前需要先解锁"
            if (v.flightMode !== "GUIDED")
                return "起飞前需要切换到 GUIDED 模式"
            if (!v.gpsValid || !v.positionValid)
                return "起飞前需要有效 GPS 和位置"
            if (root.controlTakeoffAltitude < 1 || root.controlTakeoffAltitude > 100)
                return "起飞高度必须在 1 到 100 米之间"
            return ""
        case "rtl":
            if (!v.armed)
                return "返航前需要先解锁"
            if (!v.gpsValid)
                return "返航前需要有效 GPS"
            return v.homeValid ? "" : "返航前需要有效 Home 点"
        case "land":
            return v.armed ? "" : "降落前需要先解锁"
        case "mode":
            return ""
        default:
            return "不支持的控制操作"
        }
    }

    function controlGateSummary() {
        if (!flightControl.canControl || !controlConfirmCheck
                || !controlConfirmCheck.checked)
            return flightControl.canControl
                    ? "请确认当前连接是 SITL 仿真"
                    : flightControl.blockReason

        var toggleAction = root.vehicle && root.vehicle.armed
                ? ["disarm", "上锁"] : ["arm", "解锁"]
        var actions = [
            toggleAction,
            ["takeoff", "起飞"],
            ["rtl", "返航"],
            ["land", "降落"]
        ]
        var reasons = []
        for (var i = 0; i < actions.length; ++i) {
            var reason = controlActionDisabledReason(actions[i][0])
            if (reason)
                reasons.push(actions[i][1] + "：" + reason)
        }
        return reasons.join("；")
    }

    function executeConfirmedControl() {
        if (!controlConfirmCheck.checked
                || !controlActionEnabled(pendingControlAction)) {
            pendingControlAction = ""
            pendingControlMode = ""
            return
        }
        switch (pendingControlAction) {
        case "arm": flightControl.arm(); break
        case "disarm": flightControl.disarm(); break
        case "takeoff": flightControl.takeoff(controlTakeoffAltitude); break
        case "rtl": flightControl.rtl(); break
        case "land": flightControl.land(); break
        case "mode": flightControl.setMode(pendingControlMode); break
        }
        // 记录最后执行的命令（命令失败重试用）：重试按钮重新走
        // requestControl 确认链路，不绕过任何安全门禁
        root.lastFlightCommand = {
            action: pendingControlAction,
            mode: pendingControlMode,
            label: controlActionLabel(pendingControlAction)
        }
        pendingControlAction = ""
        pendingControlMode = ""
    }

    function controlActionLabel(action) {
        switch (action) {
        case "arm": return "解锁"
        case "disarm": return "上锁"
        case "takeoff": return "起飞"
        case "rtl": return "返航"
        case "land": return "降落"
        case "mode": return "切换模式到 " + pendingControlMode
        default: return "执行控制"
        }
    }

    // 飞行控制按钮语义色：标题行 / 控制页 / 全屏安全条三处共用的唯一
    // 真相（impeccable critique 色级漂移项）。此前 armed 时标题行解锁钮
    // 变红、控制页同名钮恒绿，降落钮红而其确认框橙——危险等级色标被
    // 拉平会脱敏"红色 = 紧急"的编码。降落归橙族：受控机动而非紧急事件。
    function controlActionButtonColor(action) {
        var armed = root.vehicle && root.vehicle.armed
        switch (action) {
        case "arm":     return armed ? Theme.dangerDeep : Theme.successDeep
        case "disarm":  return Theme.dangerDeep
        case "takeoff": return Theme.warningDeep
        case "rtl":     return Theme.cautionDeep
        case "land":    return Theme.cautionDeep
        }
        return Theme.border
    }
    function controlActionButtonPressedColor(action) {
        var armed = root.vehicle && root.vehicle.armed
        switch (action) {
        case "arm":     return armed ? Theme.dangerDeepPressed : Theme.successDeepPressed
        case "disarm":  return Theme.dangerDeepPressed
        case "takeoff": return Theme.warningDeepPressed
        case "rtl":     return Theme.cautionDeepPressed
        case "land":    return Theme.cautionDeepPressed
        }
        return Theme.accentBright
    }

    function refreshTelemetryModels() {
        if (root.appClosing) return
        var v = root.vehicle
        var hasPosition = v && v.positionValid
        var hasNavigation = v && v.navigationValid
        var hasHeartbeat = v && v.heartbeatValid
        var hasBattery = v && v.batteryValid
        var hasGps = v && v.gpsValid

        keyTelemetryModel.setProperty(0, "value",
                                      telemetryValue(hasPosition, v ? v.altRel : 0, 1))
        // O4 趋势：climbRate 阈值 ±0.3 m/s 与 AltitudeTape 的箭头判据一致
        keyTelemetryModel.setProperty(0, "trend",
                                      hasNavigation && v.climbRate > 0.3 ? 1
                                      : hasNavigation && v.climbRate < -0.3 ? -1 : 0)
        keyTelemetryModel.setProperty(1, "value",
                                      telemetryValue(hasNavigation, v ? v.groundSpeed : 0, 1))
        // D1（2026-10-11）：电压/剩余的 setProperty 已随模型行删除——顶部
        // BatteryBadge 是它们的唯一显示位。GPS（星数/fix/HDOP）已移到顶部
        // 状态栏 GpsStatusBadge 直绑 VehicleState。
        // 2026-10-15：原 index 2"信号"行删除——顶栏本就有链路状态文字
        //（同源重复），信号强度改由仪表行 RSSI 竖条承载；模式索引 3→2。
        keyTelemetryModel.setProperty(2, "value",
                                      hasHeartbeat ? v.flightMode : "—")

        navTelemetryModel.setProperty(0, "value",
                                      telemetryValue(hasPosition, v ? v.lat : 0, 6))
        navTelemetryModel.setProperty(1, "value",
                                      telemetryValue(hasPosition, v ? v.lon : 0, 6))
        navTelemetryModel.setProperty(2, "value",
                                      telemetryValue(hasPosition, v ? v.altMsl : 0, 1))
        navTelemetryModel.setProperty(3, "value",
                                      telemetryValue(hasNavigation, v ? v.climbRate : 0, 1))
        // HDOP：eph 哨兵（无估计值）必须显示 "—"，不能拿 0 冒充精度读数
        statusTelemetryModel.setProperty(0, "value",
                                         root.vehicle && root.vehicle.gpsValid
                                             && root.vehicle.hdopValid
                                         ? root.vehicle.hdop.toFixed(2) : "—")
        statusTelemetryModel.setProperty(1, "value",
                                         hasHeartbeat ? (v.armed ? "已解锁" : "已上锁") : "—")

        // 机队列表：单一事实 = vehicleRegistry.fleetSnapshot（全机队，
        // 非仅当前机）。diff 守卫——refreshTelemetryModels 随遥测信号
        // 高频进入，指纹无变化不重建模型，Repeater 反复销毁重建既闪烁
        // 又会打破面板行的悬停态。
        var fleetKey = ""
        var fleetRows = []
        if (typeof vehicleRegistry !== "undefined") {
            var snap = vehicleRegistry.fleetSnapshot()
            for (var fi = 0; fi < snap.length; ++fi) {
                var s = snap[fi]
                fleetRows.push({ sysid: s.sysid, callsign: s.flightMode,
                                 armed: s.armed, online: s.heartbeatValid })
                fleetKey += s.sysid + "|" + s.flightMode + "|"
                            + (s.armed ? 1 : 0) + "|" + (s.heartbeatValid ? 1 : 0) + ";"
            }
        }
        if (fleetKey !== root._lastFleetKey) {
            root._lastFleetKey = fleetKey
            droneModel.clear()
            for (var fj = 0; fj < fleetRows.length; ++fj)
                droneModel.append(fleetRows[fj])
        }

        alarmModel.clear()
        // level 分级（P1 评审修复）：fatal = 后果最严重、飞行中必须立即处置的
        // 三类（链路丢失/低电/姿态超时），告警条对其脉冲提醒（见 fatalAlarmPulse）；
        // 其余为 warn 级，静态呈现即可。告警历史时间线以 text 为键，不受影响。
        if (typeof mavlinkLink !== "undefined" && mavlinkLink.linkState === 3) {
            alarmModel.append({ text: "MAVLink 链路丢失", level: "fatal" })
        }
        if (hasHeartbeat && !hasGps) {
            alarmModel.append({ text: "GPS 数据无效或超时", level: "warn" })
        }
        if (hasHeartbeat && !hasPosition) {
            alarmModel.append({ text: "位置数据无效或超时", level: "warn" })
        }
        // 低电告警：便捷属性（主电池）与 batteries 列表（多电池）任一命中即告警。
        // BATTERY_STATUS 未报剩余 % 时（remainingValid=false）静默 —— 没有数据
        // 不能推出"不低"，但反复弹无依据的告警更糟。
        var lowBattery = hasBattery && v.batteryRemaining >= 0 && v.batteryRemaining < 20
        if (v) {
            var batts = v.batteries
            for (var bi = 0; bi < batts.length && !lowBattery; ++bi) {
                var batt = batts[bi]
                lowBattery = batt.remainingValid && batt.remaining < 20
            }
        }
        if (lowBattery) {
            alarmModel.append({ text: "电池剩余电量低", level: "fatal" })
        }
        if (v && v.attitudeReceived && !v.attitudeValid) {
            alarmModel.append({ text: "姿态数据超时", level: "fatal" })
        }
        if (v && v.lastStatustext !== "" && v.statustextSeverity <= 4) {
            alarmModel.append({ text: "飞控告警：" + v.lastStatustext, level: "warn" })
        }

        // M3 告警时间线：diff 本次活跃集合与上次集合 ——
        // 新出现的记"出现"，消失的记"恢复"。alarmModel 本身是瞬时快照，
        // 没有这一步 PreArm 序列根本无法回溯。
        var currentKeys = []
        for (var ai = 0; ai < alarmModel.count; ++ai)
            currentKeys.push(alarmModel.get(ai).text)
        for (var aj = 0; aj < currentKeys.length; ++aj) {
            if (root.lastAlarmKeys.indexOf(currentKeys[aj]) < 0)
                root.pushAlarmHistory(currentKeys[aj], false)
        }
        for (var ak = 0; ak < root.lastAlarmKeys.length; ++ak) {
            if (currentKeys.indexOf(root.lastAlarmKeys[ak]) < 0)
                root.pushAlarmHistory(root.lastAlarmKeys[ak], true)
        }
        root.lastAlarmKeys = currentKeys

        // P1 评审修复：致命告警键集合。显式维护而非绑定遍历——ListModel
        // get(i) 不建立依赖，靠 count 变化会漏"同数异文"的刷新。
        root.fatalAlarmKeys = []
        for (var fi = 0; fi < alarmModel.count; ++fi) {
            if (alarmModel.get(fi).level === "fatal")
                root.fatalAlarmKeys.push(alarmModel.get(fi).text)
        }
    }

    // Connections 用 Qt 5.12 的隐式 onXxx 属性语法。
    // 注意：function onXxx() 函数语法是 Qt 5.15 才加入的，5.12 下会
    // **静默失效**（不报错也不连信号）——曾因此导致航线编辑不重绘、
    // 遥测模型停更。Qt 6 迁移时需统一改为 function 语法（见迁移清单）。
    Connections {
        target: flightControl
        onStateChanged: {
            // 已发出的飞行命令失败（Pending→Failed 边沿，门禁拒绝不算——
            // 那类"失败"从未上线）进告警时间线：命令失败与遥测告警同属
            // 复盘证据链，此前只活在 10px 状态行里，一闪而过
            if (flightControl.statusCode === 3
                    && root._lastFlightStatusCode === 1) {
                root.pushAlarmHistory(
                    "飞控命令失败：" + flightControl.statusText, false)
            }
            root._lastFlightStatusCode = flightControl.statusCode
        }
    }
    Connections {
        target: vehicleRegistry
        onCurrentChanged: {
            root.vehicle = vehicleRegistry.current
            // 曲线缓冲按飞机会话隔离：上一架的历史画在新机的图里是假趋势
            root.clearChartSamples()
            root.refreshTelemetryModels()
            // SITL 门禁会话级重置（critique 效率项）：换机即换会话——
            // 勾选不再每条命令重置（那只是高频路径的摩擦税），但换机
            // 必须重新确认，防"SITL 习惯直接摸真机"
            if (controlConfirmCheck)
                controlConfirmCheck.checked = false
        }
        // 机群功能：车辆上线/回收（心跳超宽限期）刷新机队列表。
        // fleetSnapshot 只读不发信号，refresh 无循环风险。
        onVehiclesChanged: root.refreshTelemetryModels()
    }

    Connections {
        target: root.vehicle
        onHeartbeatChanged: root.refreshTelemetryModels()
        onHeartbeatValidChanged: root.refreshTelemetryModels()
        onPositionChanged: {
            // 跟随模式：位置更新把飞机钉在地图中心（仅位置有效时；
            // 无效坐标会把地图拽到 (0,0) 几内亚湾）
            if (root.followVehicle && root.vehicle && root.vehicle.positionValid) {
                mapCenterLat = root.vehicle.lat
                mapCenterLon = root.vehicle.lon
            }
            root.refreshTelemetryModels()
        }
        onAttitudeValidChanged: root.refreshTelemetryModels()
        onNavigationChanged: root.refreshTelemetryModels()
        onNavigationValidChanged: root.refreshTelemetryModels()
        onPositionValidChanged: root.refreshTelemetryModels()
        onGpsChanged: root.refreshTelemetryModels()
        onGpsValidChanged: root.refreshTelemetryModels()
        onBatteryChanged: root.refreshTelemetryModels()
        onBatteryValidChanged: root.refreshTelemetryModels()
        onHomeChanged: root.refreshTelemetryModels()
        onStatustextChanged: root.refreshTelemetryModels()
        // Phase 1 新增数据源的刷新触发。详情页各节直绑这些属性，
        // 绑定本身会自动更新；这里再刷一次是让常驻关键项与告警重估，
        // 例如电池列表变化会影响"剩余"关键行与低电告警。
        onNavigationTargetChanged: root.refreshTelemetryModels()
        onHomeNavigationChanged: root.refreshTelemetryModels()
        onMissionChanged: root.refreshTelemetryModels()
        onRadioStatusChanged: root.refreshTelemetryModels()
        onSysStatusChanged: root.refreshTelemetryModels()
        onEkfStatusChanged: root.refreshTelemetryModels()
        onFlightTimeChanged: root.refreshTelemetryModels()
        onBatteriesChanged: root.refreshTelemetryModels()
    }

    Connections {
        target: mavlinkLink
        onLinkStateChanged: {
            root.refreshTelemetryModels()
            // 记录最后实际绑定端口（一键重启用：stop 后 listenPort 归零，
            // 但重启用回同一个端口）
            if (mavlinkLink.listenPort > 0)
                root._lastListenPort = mavlinkLink.listenPort
            // SITL 门禁会话级重置：链路断开/丢失/重绑（非 Connected）
            // 即会话结束，重连后需重新勾选确认
            if (state !== 2 && controlConfirmCheck)
                controlConfirmCheck.checked = false
        }
    }

    Connections {
        target: flightControl
        onStateChanged: root.refreshTelemetryModels()
    }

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

    // 飞行时间格式化已收敛到 components/TimeFmt.js（重复性排查 R1：
    // 与看板页双实现曾漂移出 "5:07" vs "05:07"）。保留同名薄委托
    // 是为了调用点零改动；格式语义以 TimeFmt.hms 为唯一真相。
    function fmtHms(seconds) {
        return TimeFmt.hms(seconds)
    }

    // M2：到达下一航点的 ETA（目标距离 / 地速）。
    // 数据任一无效或地速过低（悬停/起飞前摇，除法发散无意义）返回 "—"，
    // 不给假预估。函数体引用的属性变化会自动驱动绑定重算。
    function missionEtaText() {
        var v = root.vehicle
        if (!v || !v.navigationTargetValid || !v.navigationValid) return "—"
        // targetDistance <= 0 视为无效（排查轮 D1）：悬停/无目标时
        // NAV_CONTROLLER_OUTPUT 报 wp_dist=0 且 navigationTargetValid=true，
        // 不挡会显示"预计 0 秒"的假预估
        if (v.targetDistance <= 0 || v.groundSpeed < 0.5) return "—"
        var sec = v.targetDistance / v.groundSpeed
        if (sec >= 3600) return "预计 " + (sec / 3600).toFixed(1) + " 小时"
        if (sec >= 60) return "预计 " + Math.floor(sec / 60) + " 分 " + Math.round(sec % 60) + " 秒"
        return "预计 " + Math.round(sec) + " 秒"
    }

    // 视口坐标 → 经纬度。拖拽航点和单击加点都靠它，
    // 避免各处重复同一段换算（重复处越多越容易有一处写错）。
    // 输出必须钳制在 Web Mercator 有效域内：拖航点越过反子午线/极区时，
    // 无钳制会把 |lon|>180 或 |lat|>85 的脏值写进 missionModel ——
    // 航线距离、WPL 上传全部跟着错（下游无从校验，必须源头挡住）。
    // 经度用回卷（跨 ±180 是合法地理位置），纬度用钳制（Mercator 无极区）。
    function containerToLon(cx) {
        var lng = pixelXToLng(lngToPixelX(mapCenterLon, mapZoom) - mapContainer.width / 2 + cx, mapZoom)
        return ((lng + 180.0) % 360.0 + 360.0) % 360.0 - 180.0
    }
    function containerToLat(cy) {
        var lat = pixelYToLat(latToPixelY(mapCenterLat, mapZoom) - mapContainer.height / 2 + cy, mapZoom)
        return Math.max(-85.0, Math.min(85.0, lat))
    }

    // ---- 地图跟随（定位飞机）----
    // 开启后每次位置更新把飞机移到地图中心；任何手动拖图立即退出 ——
    // "跟随"与"自由浏览"必须互斥，否则拖开又被拽回，地图根本没法看。
    property bool followVehicle: false

    // ---- 瓦片加载失败监控 ----
    // 每个 delegate 的 Image 失败时自增；视口变化（tx0 变化 = 重新铺瓦片）
    // 时清零 —— 计数语义是"当前视野内的失败数"。用于失败角标提示，
    // 区分"服务端无该级别数据"与"网络受限"，并给重跑预下载/清缓存提供依据。
    property int tileFailCount: 0

    // ---- 遥测曲线（详情区"曲线"页签）----
    // VehicleState 只保留"当前值"（单值属性 + NOTIFY），没有历史序列 ——
    // 曲线的历史缓冲只能由 UI 层采样累积。S1 时间窗：缓冲扩到 1800 点
    // （15 分钟 @2Hz），绘制按 chartWindowSec 切片；电池压降速率（S2）
    // 也从这里取 80s 差分 —— 所以连接期间全程采样（不再限曲线页可见）。
    // 无效样本存 null（图表断线显示），不伪装成 0。
    readonly property int chartCapacity: 1800
    property int chartWindowSec: 300    // 当前时间窗：60 / 300 / 900
    property var chartSamples: []
    property var chartSnapshot: []      // 浅拷贝引用，赋新值触发图表重绘

    // 当前时间窗内的样本切片（负索引取尾部）；图表与窗说明都消费它
    readonly property var chartWindowedSamples:
        chartSnapshot.slice(Math.max(0, chartSnapshot.length - chartWindowSec * 2))

    // ---- 曲线序列定义（自定义指标的单一真相）----
    // 曲线页三张图与"指标配置"弹窗、Qt.labs.settings 持久化三方共用。
    // enabled/axis 可被用户改（配置弹窗/图例开关），key/name/color/unit 固定。
    // 图表实例绑定此属性（不写内联数组）——否则配置改了曲线不跟。
    property var chartAltFields: [
        { key: "alt",  name: "高度", color: Theme.accent, unit: "m",   axis: "l" },
        { key: "spd",  name: "地速", color: Theme.warning, unit: "m/s", axis: "r" },
        { key: "climb",name: "升降", color: Theme.success, unit: "m/s", axis: "r" }
    ]
    property var chartVoltFields: [
        { key: "volt", name: "电压", color: Theme.danger, unit: "V", axis: "l" },
        { key: "rem",  name: "剩余", color: Theme.success, unit: "%", axis: "r" }
    ]
    property var chartLinkFields: [
        { key: "rssi",    name: "RSSI", color: Theme.accent, unit: "%", axis: "l" },
        { key: "remrssi", name: "远端", color: Theme.chartSecondary, unit: "%", axis: "r" }
    ]

    // EKF 位定义单一真相：详情页状态节 HealthMatrix 消费
    //（bit7 CONST_POS_MODE 是模式指示非健康位，跳过——与 C++ 侧注释一致）
    property var ekfCellDefs: [
        { label: "姿态", bit: 0 },
        { label: "水平速度", bit: 1 },
        { label: "垂直速度", bit: 2 },
        { label: "相对位置", bit: 3 },
        { label: "绝对位置", bit: 4 },
        { label: "海拔高度", bit: 5 },
        { label: "对地高度", bit: 6 },
        { label: "预测相对", bit: 8 },
        { label: "预测绝对", bit: 9 }
    ]

    // 多电池剩余电量对比条数据（P-distill：原看板卡迁入详情动力节，
    // 仅 ≥2 块电池时显示——单电池的对比图没有比较语义）。
    // 无 BATTERY_STATUS 剩余时 valid=false，柱画虚线空槽不伪装读数。
    function batteryBars() {
        var v = root.vehicle
        var list = v ? v.batteries : []
        var bars = []
        if (list.length === 0 && v && v.batteryValid) {
            bars.push({
                label: "主电池",
                value: v.batteryRemaining >= 0 ? v.batteryRemaining : 0,
                display: v.batteryRemaining >= 0
                         ? v.batteryRemaining + "%"
                         : (v.batteryVoltage > 0 ? v.batteryVoltage.toFixed(1) + "V" : "—"),
                color: Theme.info,
                valid: v.batteryRemaining >= 0
            })
        }
        for (var i = 0; i < list.length; ++i) {
            var b = list[i]
            bars.push({
                label: "BAT" + (b.id + 1),
                value: b.remainingValid ? b.remaining : 0,
                display: b.remainingValid
                         ? b.remaining + "%"
                         : (b.voltageValid ? b.voltage.toFixed(1) + "V" : "—"),
                color: Theme.info,
                valid: b.remainingValid
            })
        }
        return bars
    }

    // ---- 可视化偏好持久化（Qt.labs.settings）----
    // 记住时间窗与指标配置（enabled/axis），重启恢复。配置文件损坏时
    // 静默回默认值（catch 分支），不让一个坏 JSON 卡死启动。
    Settings {
        id: appSettings
        property int chartWindowSec: 300
        property string chartFieldConfig: ""
        // 视频连接配置持久化（M5）：记录上次成功连接的地址与传输模式，
        // 下次点「连接图传」直接重连，不再进对话框
        property string videoLastUrl: ""
        property string videoLastTransport: "tcp"
        // 图传预设（JSON 数组 [{name,url}]，与 chartFieldConfig 同惯例）。
        // "" = 首次未改过（用内置默认）；"[]" = 用户删光（尊重选择，
        // 不再复活默认）；JSON 损坏 = 回默认（不让坏数据卡启动）
        property string videoPresetsJson: ""
        // 每机视频地址记忆（机群功能，JSON 对象 {"sysid": "url"}）：
        // 连接图传时记到"当时的当前飞机"名下，机群面板切机时按它自动
        // 重连该机的流。"" = 无记忆（{}）；损坏 JSON 回空（不卡启动）
        property string fleetVideoJson: ""
        // 主题偏好持久化（P2 双主题 + 柔雾第三主题）：-1 从未手动选过
        //（跟随系统）/ 0 深色 / 1 浅色 / 2 柔雾（Catppuccin Frappé）。
        // 读写走显式赋值（与 chartWindowSec 同一套惯例）
        property int themeMode: -1
        // ---- 系统设置页新增（P4）：与 SettingsPage.qml 共用本对象 ----
        // 触摸模式覆盖：-1 自动 / 1 强制开 / 0 强制关（见 touchMode 注释）
        property int touchModeOverride: -1
        // 默认底图：false 街道 / true 卫星。运行态是 root.satelliteMode，
        // 本键只做启动恢复与持久化（onSatelliteModeChanged 落盘）
        property bool mapSatellite: false
        // 记住地图位置：开启时拖动/缩放/跟随引起的视野变化防抖落盘，
        // 启动时恢复；关闭则每次回到默认视野
        property bool rememberMapView: true
        property real savedCenterLat: 39.9042
        property real savedCenterLon: 116.4074
        property int savedMapZoom: 15
        // MAVLink UDP 监听端口：0 = 未自定义（用环境变量/默认 14550）。
        // 设置页「应用」即重启监听并落盘
        property int mavlinkPort: 0
        // 数据字号档（P-typeset）：0 紧凑 / 1 标准 / 2 大字（强光/低视力）。
        // 经 Theme.dataScale 作用于全部数据面板文字（遥测/告警/徽章/看板）
        property int dataTextScale: 1
        // 详情页模块显示偏好（P-distill 后迁移模块的可见性开关）：
        // 关闭 = 该模块不渲染（非仅隐藏——省 Canvas/图表开销）。
        // 电池对比条另有 ≥2 电池门控，两条件 AND。
        property bool showFleetSection: true
        property bool showBatteryBars: true
        property bool showEkfMatrix: true
        // 窗口分辨率档（2026-10-16 设置页）：0 自适应（默认 1920×1080，
        // 小屏收缩）/ 1 1280×720 / 2 1600×900 / 3 1920×1080 / 4 铺满（最大化）。
        // 设置页选择后经 onWindowResolutionChanged 立即应用到窗口并落盘。
        property int windowResolution: 0
        onWindowResolutionChanged: root.applyWindowResolution()
    }

    // 序列化前剥离运行时字段：TelemetryChart.refresh() 会往 fields 元素
    // 原地写 _values（每序列最多 1800 点），不剥离则每次切窗/改配置都把
    // 数百 KB 采样数据写进 QSettings（启动 parse 同样爆炸）。
    function _cleanFieldDefs(defs) {
        var out = []
        for (var i = 0; i < defs.length; ++i) {
            var d = defs[i]
            out.push({ key: d.key, name: d.name, color: d.color,
                       unit: d.unit, axis: d.axis, enabled: d.enabled })
        }
        return out
    }

    function saveChartConfig() {
        if (root._restoringChartConfig) return
        appSettings.chartWindowSec = root.chartWindowSec
        appSettings.chartFieldConfig = JSON.stringify({
            alt: root._cleanFieldDefs(root.chartAltFields),
            volt: root._cleanFieldDefs(root.chartVoltFields),
            link: root._cleanFieldDefs(root.chartLinkFields)
        })
    }

    // 恢复期间抑制 saveChartConfig：先设 windowSec 会触发 onXxxChanged，
    // 此刻 fields 还是默认值——不加守卫会把默认序列覆盖进设置，
    // 跨两次重启后用户自定义字段配置丢失（排查轮实测推演确认）。
    property bool _restoringChartConfig: false

    function applySavedChartConfig() {
        root._restoringChartConfig = true
        if (appSettings.chartWindowSec === 60
                || appSettings.chartWindowSec === 300
                || appSettings.chartWindowSec === 900) {
            root.chartWindowSec = appSettings.chartWindowSec
        }
        if (appSettings.chartFieldConfig !== "") {
            try {
                var cfg = JSON.parse(appSettings.chartFieldConfig)
                if (cfg.alt  && cfg.alt.length)  root.chartAltFields  = cfg.alt
                if (cfg.volt && cfg.volt.length) root.chartVoltFields = cfg.volt
                if (cfg.link && cfg.link.length) root.chartLinkFields = cfg.link
            } catch (e) {
                // 坏配置忽略，保持默认序列定义
            }
        }
        root._restoringChartConfig = false
    }

    // 时间窗变化即持久化（恢复时的回写无害——同值不触发、异值写回即所读值）
    onChartWindowSecChanged: saveChartConfig()

    // 配置存档导出/导入（D3 分享语义：json 落在 文档/PlanMap，
    // 发文件给对方即可；导入走"载配置"弹窗按名字选）。
    function exportChartProfile(name) {
        var cfg = {
            version: 1,
            chartWindowSec: root.chartWindowSec,
            fields: {
                alt: root.chartAltFields,
                volt: root.chartVoltFields,
                link: root.chartLinkFields
            }
        }
        return chartExporter.exportProfile(name, cfg)
    }

    function importChartProfile(name) {
        var p = chartExporter.readProfile(name)
        if (!p || p.version !== 1 || !p.fields) return false
        if (p.fields.alt  && p.fields.alt.length)  root.chartAltFields  = p.fields.alt
        if (p.fields.volt && p.fields.volt.length) root.chartVoltFields = p.fields.volt
        if (p.fields.link && p.fields.link.length) root.chartLinkFields = p.fields.link
        if (p.chartWindowSec === 60 || p.chartWindowSec === 300
                || p.chartWindowSec === 900) {
            root.chartWindowSec = p.chartWindowSec
        }
        saveChartConfig()
        return true
    }


    function pushChartSample() {
        var v = root.vehicle
        chartSamples.push({
            t: Date.now(),   // M4 CSV 导出的时间戳（毫秒）；旧样本无此字段导出为空
            alt:  v && v.positionValid   ? v.altRel : null,
            spd:  v && v.navigationValid ? v.groundSpeed : null,
            climb:v && v.navigationValid ? v.climbRate : null,
            volt: v && v.batteryValid && v.batteryVoltage > 0 ? v.batteryVoltage : null,
            rem:  v && v.batteryValid && v.batteryRemaining >= 0 ? v.batteryRemaining : null,
            // M5 链路质量：RADIO_STATUS。数传未上报（remote 哨兵 -1）存 null 断线
            // rssi 哨兵 -1（本端未上报）→ null 断线，不画 -1% 假线（与 remrssi 同规）
            rssi:    v && v.radioStatusValid && v.radioRssi >= 0 ? v.radioRssi : null,
            remrssi: v && v.radioStatusValid && v.radioRemoteRssi >= 0
                     ? v.radioRemoteRssi : null
        })
        if (chartSamples.length > chartCapacity)
            chartSamples.shift()        // 环形语义：丢最旧
        chartSnapshot = chartSamples.slice()
    }

    function clearChartSamples() {
        chartSamples = []
        chartSnapshot = []
    }

    // M4：曲线 CSV 导出。列与 chartSamples 字段一一对应（列名见 header），
    // 无效样本（null）落盘为空字段——与图表断线语义一致，不写成 0。
    // 文件名带时间戳，落在 文档/PlanMap/ 下（chartExporter.defaultDir）。
    function exportChartCsv() {
        var rows = []
        for (var i = 0; i < chartSamples.length; ++i) {
            var s = chartSamples[i]
            rows.push([
                typeof s.t === "number" ? new Date(s.t).toISOString() : "",
                s.alt === null ? "" : s.alt,
                s.spd === null ? "" : s.spd,
                s.climb === null ? "" : s.climb,
                s.volt === null ? "" : s.volt,
                s.rem === null ? "" : s.rem,
                s.rssi === null ? "" : s.rssi,
                s.remrssi === null ? "" : s.remrssi
            ])
        }
        var stamp = Qt.formatDateTime(new Date(), "yyyyMMdd_HHmmss")
        chartExporter.exportCsv(
            chartExporter.defaultDir() + "/telemetry_" + stamp + ".csv",
            ["time", "alt_rel_m", "ground_speed_ms", "climb_ms",
             "voltage_v", "remaining_pct", "rssi_pct", "remote_rssi_pct"],
            rows)
    }

    // S2 电池压降速率（V/min）：80 秒滑动差分（160 个样本点）。
    // 任一端无效返回 0（徽章按 0 不显示速率，不伪装下降）。
    readonly property real batteryDrainRate: {
        var s = chartSnapshot
        if (s.length <= 160) return 0
        var now = s[s.length - 1].volt
        var before = s[s.length - 161].volt
        if (now === null || before === null) return 0
        return (now - before) * 0.75     // (60 min / 80 s) 折算
    }

    Timer {
        id: chartTimer
        interval: 500                   // 2 Hz
        repeat: true
        // S2 后全程采样（压降速率需要持续历史）；曲线页不可见时图表
        // 不绘制，采样开销仅为 2Hz 数组追加，可忽略
        running: root.vehicle && root.vehicle.heartbeatValid
        onTriggered: root.pushChartSample()
    }

    // MAV_CMD 常用任务命令。只放多旋翼任务真正会用到的，
    // 避免菜单里塞满固定翼/Rover 才需要的项。
    readonly property var cmdTable: [
        { cmd: 16, label: "航点",   glyph: "W" },   // MAV_CMD_NAV_WAYPOINT
        { cmd: 22, label: "起飞",   glyph: "T" },   // MAV_CMD_NAV_TAKEOFF
        // 19 是 LOITER_TIME 不是 LOITER_UNLIM（17 才是 UNLIM）；
        // ArduPilot Copter 用 19 + param1=0 表示无限悬停，语义等价。
        { cmd: 19, label: "悬停",   glyph: "H" },   // MAV_CMD_NAV_LOITER_TIME (p1=0: 无限)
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

    // 是否有任何 Popup/Dialog 打开（含 ComboBox 下拉等瞬态层）。
    // 遍历 Overlay 的 children 而不是逐个枚举名字：弹层集合会持续增加，
    // 枚举必然漏（删除航点快捷键曾因此漏掉设置页）。绑定依赖在首次求值时
    // 建立在已存在弹层的 visible 上 —— 本项目的弹层都是静态声明，覆盖足够。
    function anyPopupOpen() {
        var items = Overlay.overlay.children
        for (var i = 0; i < items.length; ++i)
            if (items[i].visible) return true
        return false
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
    // Home 位置：绑定 VehicleState（HOME_POSITION 消息解析，vehiclestate.cpp）。
    // 无飞机在线或未上报 Home 时为无效 —— 导出会用第一个航点顶替 ——
    // 那是猜的，必须让操作员知道；地图 Home 标记（S4）同样消费这三个属性。
    readonly property bool homeValid: root.vehicle ? root.vehicle.homeValid : false
    readonly property real homeLat: root.vehicle ? root.vehicle.homeLat : 0
    readonly property real homeLon: root.vehicle ? root.vehicle.homeLon : 0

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
    // key 可选：切机接力要用旧 key 落盘，其余调用沿用当前 key
    function saveMissionAs(name, key) {
        if (missionModel.count === 0) return false
        var k = (key === undefined) ? currentDroneKey : key
        var fallback = !homeValid
        var hLat = homeValid ? homeLat : Number(missionModel.get(0).lat)
        var hLon = homeValid ? homeLon : Number(missionModel.get(0).lon)
        return missionFile.saveWpl(k, name, missionToVariantList(), hLat, hLon, fallback)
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
    // 切机接力由下方 onCurrentDroneKeyChanged 实现（切走用旧 key 落盘、切入恢复新机草稿）。
    function saveDraftAs(key) {
        saveMissionAs("_draft", key)
    }
    function saveDraft() {
        saveDraftAs(currentDroneKey)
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

    // 切机接力：key 变化的瞬间，用**旧 key**同步落一份草稿，再恢复新机草稿。
    // 必须在这里同步落盘、不能等 draftTimer——防抖窗口（2s）内切机的话，
    // Timer 触发时 currentDroneKey 已经换人，旧机的航线会写进新机的草稿目录
    // （串机污染：B 机上传的是 A 机路线，且 B 原有草稿被覆盖）。落盘后立即停
    // Timer，防止同一份内容稍后又被写给新机。新机没有草稿时保留当前编辑内容
    // 不清空：保住"在办公室先规划（unassigned）→ 连机后上传"的流程。
    // _draftKeyOwner 在 Component.onCompleted 里初始化为启动时的 key，
    // 之前的 key 变化（实际上不会有）不落盘。
    property string _draftKeyOwner: ""
    onCurrentDroneKeyChanged: {
        draftTimer.stop()
        if (_draftKeyOwner !== "")
            saveDraftAs(_draftKeyOwner)
        _draftKeyOwner = currentDroneKey
        restoreDraft()
    }

    // ---- 窗口分辨率档（2026-10-16 设置页"显示"节）----
    // 把 appSettings.windowResolution 应用到本窗口。命令式赋值会取代
    // width/height 顶部的声明式绑定（QML 语义：赋值断开绑定），所以
    // 默认"自适应"档也统一走这里，不依赖绑定。固定档在小于所选分辨率
    // 的屏幕上按可用桌面收缩——无边框窗口超屏的后果是右下按钮不可达。
    // "铺满"= 系统级最大化（拖动/贴边仍是原生行为）；从铺满切回固定档
    // 先还原 Windowed 再赋尺寸，覆盖最大化还原的旧几何。
    // 延迟 200ms 确保窗口已创建完成，避免 Component.onCompleted 中的赋值被初始绑定覆盖
    Timer {
        id: windowResTimer
        interval: 200
        repeat: false
        onTriggered: {
            switch (appSettings.windowResolution) {
            case 1:
                root.width  = Math.min(1280, availW)
                root.height = Math.min(720,  availH)
                root.visibility = Window.Windowed
                break
            case 2:
                root.width  = Math.min(1600, availW)
                root.height = Math.min(900,  availH)
                root.visibility = Window.Windowed
                break
            case 3:
                root.width  = Math.min(1920, availW)
                root.height = Math.min(1080, availH)
                root.visibility = Window.Windowed
                break
            case 4:
                root.visibility = Window.Maximized
                break
            default:
                root.width  = Math.min(1920, availW)
                root.height = Math.min(1080, availH)
                root.visibility = Window.Windowed
            }
        }
    }
    function applyWindowResolution() {
        windowResTimer.start()
    }

    // 根级唯一 Component.onCompleted（同一对象重复声明会致命，合并入口）
    Component.onCompleted: {
        // 主题初始化（P2 双主题 + 柔雾第三主题）：手动选过 → 用偏好
        //（0 深色 / 1 浅色 / 2 柔雾，>=0 分支天然覆盖持久化恢复柔雾）；
        // 否则跟随系统深浅色（systemTheme 探测注册表，探测失败回退
        // 深色——本应用既有默认；系统档只映射深/浅，柔雾仅手动选）。
        Theme.setPalette(appSettings.themeMode >= 0
                         ? appSettings.themeMode
                         : (typeof systemTheme !== "undefined"
                            && systemTheme.appUsesDarkTheme ? 0 : 1))
        // 底图偏好（P4 设置页）：启动恢复上次使用的图源
        satelliteMode = appSettings.mapSatellite
        // 地图视野恢复（P4 设置页）：用户关闭"记住位置"时回默认视野。
        // zoom 先钳制——旧版本写进设置的花值不能带崩换算（lngToPixelX
        // 的 2^zoom 在 zoom>30 时溢出 double 语义无意义）
        if (appSettings.rememberMapView) {
            mapZoom = Math.max(3, Math.min(18, appSettings.savedMapZoom))
            mapCenterLat = appSettings.savedCenterLat
            mapCenterLon = appSettings.savedCenterLon
        }
        // 自定义数传端口（P4 设置页）：0 = 未自定义（沿用 main.cpp 的
        // 环境变量/默认 14550）；与当前监听端口一致则不重启（无谓抖动）
        if (appSettings.mavlinkPort >= 1024
                && appSettings.mavlinkPort !== mavlinkLink.listenPort) {
            mavlinkLink.start(appSettings.mavlinkPort)
        }
        root._draftKeyOwner = root.currentDroneKey
        root.restoreDraft()
        applySavedChartConfig()
        // 窗口分辨率档（P4 设置页）：启动恢复上次的窗口尺寸/最大化态
        root.applyWindowResolution()
    }

    // ---- 地图视野记忆（P4 设置页）----
    // 拖动/跟随/缩放期间 center 每帧都变，QSettings 同步写不能逐帧做 ——
    // 1.2s 防抖收敛成"停下后一次写"。关闭"记住位置"后不再触发。
    // 恢复期的回写无害：同值写回即所读值。
    Timer {
        id: mapViewSaveTimer
        interval: 1200
        repeat: false
        onTriggered: {
            if (appSettings.rememberMapView) {
                appSettings.savedCenterLat = mapCenterLat
                appSettings.savedCenterLon = mapCenterLon
                appSettings.savedMapZoom = mapZoom
            }
        }
    }
    onMapCenterLatChanged: mapViewSaveTimer.restart()
    onMapCenterLonChanged: mapViewSaveTimer.restart()
    onMapZoomChanged: mapViewSaveTimer.restart()
    // 图源变化即持久化（与 tileUrl 模板三处消费同一属性，单一真相）
    onSatelliteModeChanged: appSettings.mapSatellite = satelliteMode

    // ---- 排版双输入接线（P-typeset）----
    // Theme 排版令牌的两个缩放输入：屏幕分档跟随 uiScale（4K 数据文字
    // 与按钮同步放大），数据字号档跟随设置（大字档面向强光/低视力）。
    // Binding 元素随依赖自动回写，设置页改 dataTextScale 即全局生效。
    Binding { target: Theme; property: "screenScale"; value: root.uiScale }
    Binding {
        target: Theme; property: "dataScale"
        value: appSettings.dataTextScale === 0 ? 0.9
             : appSettings.dataTextScale === 2 ? 1.15 : 1.0
    }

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
            color: Theme.surface

            // 底部一条分隔线，避免状态栏和下方内容糊在一起
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: 1
                color: Theme.border
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.spaceMD; anchors.rightMargin: Theme.spaceMD
                spacing: 14

                // 应用名已删（P-distill）：窗口自绘标题的重复身份信息，
                // 顶栏聚焦飞行上下文（当前飞机 / GPS / 电池）。

                // 当前飞机：色块 + 呼号 + 链路状态
                // 色块是该机的识别色，与地图机标、机队列表三处必须一致 ——
                // 否则颜色编码形同虚设，操作员无法把它们对应起来。
                RowLayout {
                    spacing: 7

                    Rectangle {
                        width: 11; height: 11; radius: 2
                        color: root.activeDroneColor
                        border.width: 1; border.color: Theme.markerEdge
                    }
                    Text {
                        text: "当前飞机  " + root.activeDroneLabel
                        font.pixelSize: Theme.fontEmphasis
                        font.bold: true
                        color: Theme.textPrimary
                    }
                    Text {
                        // 链路状态用"符号 + 文字"双重编码，不靠颜色单独表意。
                        // 丢失/未监听态可点 = 一键重启监听（critique 控制项 3 分）：
                        // 此前唯一入口埋在设置页端口"应用"，应激场景要翻两层。
                        // 端口优先级：设置页自定义 > 最后实际绑定 > 默认 14550
                        property bool restartable: mavlinkLink.linkState === 0
                                                   || mavlinkLink.linkState === 3
                        text: {
                            var s = mavlinkLink.linkState
                            if (s === 3) return "○ 链路丢失 · 点击重启"
                            if (s === 0) return "○ 未监听 · 点击重启"
                            return (root.activeDroneOnline ? "● " : "○ ") + root.activeDroneLink
                        }
                        font.pixelSize: Theme.fontBody
                        color: root.activeDroneOnline ? Theme.success : Theme.danger

                        MouseArea {
                            anchors.fill: parent
                            enabled: parent.restartable
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: {
                                var port = appSettings.mavlinkPort >= 1024
                                    ? appSettings.mavlinkPort
                                    : (root._lastListenPort > 0 ? root._lastListenPort : 14550)
                                mavlinkLink.start(port)
                            }
                        }
                    }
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
                    drainRate: root.batteryDrainRate
                }

                // D5（2026-10-11）：原"机队在线 N"文字已删——与页签"机队 N"
                // 计数同屏重复（同源 droneModel.count）。保留页签计数（导航
                // 上下文），顶部状态栏以 GPS/电池徽章收尾。

                Item { Layout.fillWidth: true }

                // ---- 系统按钮组（QGC 风格，2026-10-16）----
                // 设置/退出从右栏标题行迁到顶栏右端：QGC 把系统级入口放在
                // 全局工具栏（图标按钮），业务分区只留业务控件。右栏标题行
                // （遥测标题 + 解锁 + 设置/退出）随之解散——解锁入口仍保留
                // 在右栏操作按钮区与全屏叠层（同一 requestControl 门禁）。
                // 退出保留确认框（exitConfirmDialog）不直退。
                //
                // 顶栏 0..30px 是 HTCAPTION 拖动区，本组按钮可点击的前提是
                // main.cpp 的 setCaptionExcludeRight 把右端豁免到本组之外
                //（豁免宽度 = 12 边距 + 28 + 4 + 28 = 72 → 76 留缓冲）。
                RowLayout {
                    spacing: 4

                    TopBarIconButton {
                        iconType: "gear"
                        toolTip: "设置"
                        onClicked: settingsPage.openPage()
                    }
                    TopBarIconButton {
                        iconType: "power"
                        toolTip: "退出"
                        onClicked: exitConfirmDialog.open()
                    }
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
            // 2026-10-15 机群改版：地图显示占比调整为界面的 1/2
            //（旧 0.6 让右栏最窄 340 时地图可达 ~72%；对半后右栏获得等宽
            // 空间承载视频+遥测+机群抽屉，地图态势范围不减半屏）。
            Layout.preferredWidth: (mapFullscreen || videoFullscreen) ? root.width : root.width * 0.5
        }

        // 右侧容器（视频 + 控制）
        ColumnLayout {
            id: rightPanel
            visible: !mapFullscreen && !videoFullscreen
            Layout.fillWidth: true
            Layout.fillHeight: true
            // 视频/状态列的下限，窄屏时优先保地图
            Layout.minimumWidth: 340
            // 与地图对半分后再让出机群列的宽度（上限 1100 防超宽屏拉伸；
            // 机群列收纳 26px/展开 280px，宽度动画期间本列逐帧回填——
            // 地图 preferred 恒为 1/2 不变，机群列宽度全由本列吸收）
            Layout.preferredWidth: Math.max(340, Math.min(root.width * 0.5, 1100) - fleetPanel.width)
            spacing: 0

            // 右上：视频 —— 占右侧栏高度的 1/3
            // rightPanel.height 不依赖其子项（它的高度由外层 RowLayout/窗口决定），
            // 所以这里不会形成绑定循环。用 preferred+maximum 双设把比例钉死在 1/3。
            // 视频区高度：无图传源（M5 之前常态）且未互换时折叠为标题条高度，
            // 把 1/3 栏高让给遥测/曲线 —— 空占位没有值得保留的信息，
            // 折叠是自动的（有源立即恢复 1/3），无需手动展开/收起交互。
            // contentSwapped 时视频在左栏占大区，不参与折叠；videoFullscreen
            // 只在互换态可用，天然互斥。
            // 用户要求（2026-10-11）：视频区恒占位不折叠——无流时显示
            // "视频/图像区域"占位提示而不是缩成 32px 标题条。保留属性与
            // 下方 32px 分支，未来要恢复折叠把判据改回
            // "!contentSwapped && videoImage.source == \"\"" 即可。
            readonly property bool videoCollapsed: false
            Item {
                id: rightTopArea
                Layout.fillWidth: true
                // 注意必须限定 rightPanel. —— videoCollapsed 声明在祖先
                // ColumnLayout 上，QML 作用域不含中间祖先的自有属性
                //（非限定引用是运行时 ReferenceError，qmllint 查不出来）
                // O3（2026-10-11）：非互换态且有流时按画幅比给高度
                //（上限 1/2 栏高、下限 160px），无流/互换态保持 1/3 占位。
                // 互换态守卫：videoContainer 已挂去左栏，右栏此处是纯占位，
                // 不跟随流比例（避免左栏大画面 + 右栏同步变化的联动跳变）。
                // 2026-10-16 两列改造：视频不再横向占满——左侧 videoHost
                // 承载视频容器，右侧预留竖列（用户要求留空待用）。高度
                // 公式改按 videoHost 宽算：视频列变窄后画面仍贴合，不因
                // 整行宽度产生上下黑边。videoHost 宽依赖本区宽度、高度
                // 依赖 videoHost 宽——宽度由布局横向决定，无绑定环。
                Layout.preferredHeight: rightPanel.videoCollapsed ? 32
                    : (!contentSwapped && root.streamAspect > 0
                       ? Math.min(rightPanel.height / 2,
                                  Math.max(160, videoHost.width / root.streamAspect))
                       : rightPanel.height / 3)
                Layout.maximumHeight: rightPanel.videoCollapsed ? 32
                    : (!contentSwapped && root.streamAspect > 0
                       ? Math.min(rightPanel.height / 2,
                                  Math.max(160, videoHost.width / root.streamAspect))
                       : rightPanel.height / 3)
                Layout.minimumHeight: rightPanel.videoCollapsed ? 32 : 160

                // 左：视频宿主（videoContainer 动态挂这里，见其 parent 绑定）
                Item {
                    id: videoHost
                    anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                    width: parent.width - videoSideColumn.width - Theme.spaceSM

                    // 投放区高亮（2026-10-16 视频悬浮）：悬浮拖拽中画面中心
                    // 悬进右栏即点亮，提示"松手回停靠"；平时被停靠的
                    // videoContainer 整个盖住，不构成额外视觉。
                    Rectangle {
                        anchors.fill: parent
                        visible: root.videoDragOverDock
                        radius: 4
                        color: "transparent"
                        border.width: 2
                        border.color: Theme.accent
                        Text {
                            anchors.centerIn: parent
                            text: "松手回停靠"
                            font.pixelSize: Theme.fontEmphasis
                            color: Theme.accent
                        }
                    }
                }

                // 右：航向罗盘 + 预留空间（2026-10-16）：罗盘从仪表簇迁入，
                // "盯画面时余光看航向"；绑定与仪表簇同源（单一真相，无双显），
                // 返航/航点方位标记随行。互换态/全屏态罗盘继续显示——数据
                // 来自遥测不依赖视频。剩余空间留空待用（上限 1/3 栏宽，
                // 防止窄栏时视频被挤到不可读）。
                Rectangle {
                    id: videoSideColumn
                    anchors { right: parent.right; top: parent.top; bottom: parent.bottom }
                    width: Math.min(Math.round(120 * uiScale), parent.width / 3)
                    radius: 6
                    color: "transparent"
                    border.width: 1
                    border.color: Theme.border

                    CompassGauge {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        anchors.topMargin: Theme.spaceSM
                        width: Math.min(parent.width - 12, parent.height - 12)
                        height: width
                        valid: root.vehicle ? root.vehicle.navigationValid : false
                        heading: root.vehicle && root.vehicle.navigationValid ? root.vehicle.heading : 0
                        homeBearing: root.vehicle && root.vehicle.homeNavigationValid
                                     ? root.vehicle.homeBearing : -1
                        waypointBearing: root.vehicle && root.vehicle.navigationTargetValid
                                         ? root.vehicle.targetBearing : -1
                    }

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: Theme.spaceXS
                        text: "预留"
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSoft
                    }
                }
            }

            // 右下：遥测 / 数据面板 / 操作按钮 —— 占右侧栏的 2/3
            Rectangle {
                id: controlPanel
                Layout.fillWidth: true
                Layout.fillHeight: true
                color: Theme.bgDeep

                ColumnLayout {
                    id: controlColumn
                    anchors.fill: parent; anchors.margins: Theme.spaceMD
                    spacing: root.panelGap

                    // ================= 状态 / 告警条（常驻）=================
                    // 由「有告警才显示」改为「常驻」，三个理由：
                    //  1. 原实现有告警时把下方全部内容下推 22px，而告警恰恰出现在
                    //     最需要操作员稳定操作的时刻 —— 界面重排会把控件从光标下挪走。
                    //     这正是人因规范点名的 GCS 缺陷类型。
                    //  2. 常驻不遮挡内容（浮层会盖住遥测，同样不好）。
                    //  3. 满足规范要求的「持续指示系统状态」，而不是"没事时什么都不显示"。
                    // 状态点 + 文字双重编码，不靠颜色单独表意（强光/色盲下也能读）。
                    // P1 评审修复：高度 22→28px、字号 12→13px——致命告警是全应用
                    // 后果最严重的事件，呈现预算必须配得上后果（强光/余光可读）；
                    // 致命级未知悉时整条呼吸脉冲（见 fatalAlarmPulse），点击=知悉。
                    Rectangle {
                        id: alarmBar
                        Layout.fillWidth: true
                        implicitHeight: root.touchMode ? 44 : Math.round(28 * uiScale)
                        radius: 8
                        color: alarmModel.count > 0 ? Theme.alarmSurface : Theme.successSurface

                        // 致命告警呼吸脉冲：700ms 完整往复（1 → 0.55 → 1）。
                        // alwaysRunToEnd 保证知悉后动画收在 1.0，不会停在半透明。
                        opacity: 1.0
                        SequentialAnimation on opacity {
                            running: root.fatalAlarmPulse
                            alwaysRunToEnd: true
                            loops: Animation.Infinite
                            NumberAnimation { to: 0.55; duration: 350; easing.type: Easing.InOutQuad }
                            NumberAnimation { to: 1.0; duration: 350; easing.type: Easing.InOutQuad }
                        }

                        // 键盘可达（C2/WCAG 2.1.1）：有告警时 Tab 进入、回车/空格
                        // 知悉致命告警并打开完整列表，焦点环 accent。
                        activeFocusOnTab: alarmModel.count > 0
                        border.width: activeFocus ? 2 : 0
                        border.color: Theme.accent
                        Keys.onReturnPressed: root.ackFatalAlarms()
                        Keys.onEnterPressed: root.ackFatalAlarms()
                        Keys.onSpacePressed: root.ackFatalAlarms()
                        Accessible.role: Accessible.Button
                        Accessible.name: {
                            if (alarmModel.count === 0) return "系统正常，无告警"
                            return root.fatalAlarmPulse
                                ? "致命告警 " + alarmModel.count + " 条，点击或按回车键确认知悉"
                                : "告警 " + alarmModel.count + " 条，回车查看列表"
                        }
                        Accessible.onPressAction: root.ackFatalAlarms()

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
                            color: alarmModel.count > 0 ? Theme.danger : Theme.success
                        }

                        // 文字本身也带语义（"系统正常" / 告警内容），不靠颜色单独表意。
                        // 右侧让位给计数角标（多告警时单行必然截断，角标明示"还有几条"）
                        Text {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spaceMD; anchors.rightMargin: Theme.spaceSM
                            verticalAlignment: Text.AlignVCenter
                            // alarmText 含飞控 STATUSTEXT 透传：PlainText 防富文本伪造
                            text: alarmModel.count > 0 ? root.alarmText : "系统正常 · 无告警"
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontEmphasis
                            color: alarmModel.count > 0 ? Theme.alarmText : Theme.success
                            elide: Text.ElideRight
                        }

                        // 计数角标：>1 条告警时单行必然显示不全 —— 角标 + 点击弹出
                        // 完整列表（Popup）保证最严重的告警（追加序在后）不丢。
                        // 追加顺序即严重度顺序（链路→GPS→位置→电池→姿态→飞控文本）。
                        Rectangle {
                            visible: alarmModel.count > 1
                            anchors.right: parent.right
                            anchors.rightMargin: 6
                            anchors.verticalCenter: parent.verticalCenter
                            width: alarmCountText.width + 12
                            height: 16
                            radius: 8
                            color: Theme.alarmBorder
                            Text {
                                id: alarmCountText
                                anchors.centerIn: parent
                                text: alarmModel.count + " 条"
                                font.pixelSize: Theme.fontCaption
                                font.bold: true
                                color: Theme.alarmText
                            }
                        }

                        // 点击语义（P1 评审修复）：知悉致命脉冲是第一动作——
                        // 操作员看向/点中告警条本身就是"已看到"；多条时顺带弹出
                        // 完整列表。此前仅 count>1 可点，单条致命告警无法知悉。
                        MouseArea {
                            anchors.fill: parent
                            enabled: alarmModel.count > 0
                            cursorShape: alarmModel.count > 0 ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: {
                                root.ackFatalAlarms()
                                if (alarmModel.count > 1) alarmListPopup.open()
                            }
                        }

                        Popup {
                            id: alarmListPopup
                            y: parent.height + 4
                            width: parent.width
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
                                spacing: 5

                                Text {
                                    text: "当前告警（" + alarmModel.count + "）"
                                    font.pixelSize: Theme.fontLabel
                                    font.bold: true
                                    color: Theme.alarmText
                                }
                                Repeater {
                                    model: alarmModel
                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6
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

                                // M3 告警时间线：出现/恢复事件按时间倒序，
                                // PreArm 序列一闪过后仍能回溯（roadmap M3）
                                Text {
                                    text: "时间线（最近 50 条）"
                                    font.pixelSize: Theme.fontLabel; font.bold: true
                                    color: Theme.textSecondary
                                    Layout.topMargin: 6
                                }
                                ListView {
                                    id: alarmHistoryList
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 150
                                    clip: true
                                    model: alarmHistoryModel
                                    spacing: 2
                                    delegate: RowLayout {
                                        width: alarmHistoryList.width
                                        spacing: 6
                                        Text {
                                            text: model.time
                                            font.pixelSize: Theme.fontCaption; font.family: "Consolas"
                                            color: Theme.textSecondary
                                        }
                                        Text {
                                            text: model.text
                                            textFormat: Text.PlainText
                                            font.pixelSize: Theme.fontLabel
                                            color: model.resolved ? Theme.success : Theme.textPrimary
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                        }
                                    }
                                    Text {
                                        anchors.centerIn: parent
                                        visible: alarmHistoryModel.count === 0
                                        text: "暂无记录"
                                        font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                    }
                                    ScrollBar.vertical: ScrollBar { }
                                }
                            }
                        }
                    }

                    // ================= 常驻关键遥测 =================
                    // 这 6 项是"飞的时候必须盯着的"，不吃滚动、永远可见。
                    // GPS 已移到顶部状态栏徽章；详情项放下面的标签页里，
                    // 平铺一定放不下。
                    // 2026-10-16：原标题行（"遥测"标题 + 解锁按钮 + 弹性分隔
                    // + 设置/退出）已解散——设置/退出迁顶栏右端（QGC 风格
                    // 图标按钮），解锁入口保留在下方操作按钮区与全屏叠层。
                    // 标题行删除后仪表簇直接顶到告警条下方，右栏省出一行。

                    // 仪表簇 + 关键遥测（2026-10-15 改版：仪表放大 1/2 +
                    // 三支竖条仪表加入，原 C1/W3 双形态随之升级）。
                    //   宽栏（≥600）4 列：[姿态][油门][升降][信号]
                    //                     一行仪表簇，关键遥测 span4 下一行 3 列；
                    //   窄栏（<600）2 列：圆形仪表首行（竖条隐藏——油门/升降/
                    //                     信号在详情页有文字行、曲线页有趋势兜底），
                    //                     遥测 span2 独占整行。
                    // 断点 560→600：五联行内容宽 198×2 + 3×~44 + 4×12 ≈ 576，
                    // 右栏 600 起才放得下；竖条 Layout.fillWidth 弹性吸收
                    // 600~640 面板间的富余宽（44~57px 自适应）。
                    // W3：关键遥测独占整行后不再有"钉在仪表顶部"的对齐问题。
                    GridLayout {
                        Layout.fillWidth: true
                        // 罗盘 2026-10-16 迁视频侧列（盯画面时余光看航向），
                        // 仪表簇收敛为姿态仪 + 三支竖条。同源信息不双显。
                        columns: controlPanel.width < 600 ? 2 : 4
                        columnSpacing: Theme.spaceMD
                        rowSpacing: Theme.spaceSM

                        // 姿态仪由当前飞机的 ATTITUDE 消息驱动。无效姿态不是
                        // "水平飞行"，遮罩交给组件的 valid 状态呈现。
                        AttitudeIndicator {
                            Layout.preferredWidth: root.gaugeSize
                            Layout.preferredHeight: root.gaugeSize
                            valid: root.vehicle ? root.vehicle.attitudeValid : false
                            pitch: root.vehicle && root.vehicle.attitudeValid ? root.vehicle.pitch : 0
                            roll: root.vehicle && root.vehicle.attitudeValid ? root.vehicle.roll : 0
                        }

                        // ---- 竖条仪表（PFD 仪表簇扩充，数据全部来自既有
                        // VehicleState 属性，无新增 C++）----
                        // 油门：VFR_HUD.throttle（0~100），>90% 转警示橙
                        // （自动任务里长时间满油门通常意味着爬升吃力或顶风）。
                        VerticalBarGauge {
                            Layout.fillWidth: true
                            Layout.minimumWidth: Math.round(40 * uiScale)
                            Layout.maximumWidth: Math.round(64 * uiScale)
                            Layout.preferredHeight: root.gaugeSize
                            visible: controlPanel.width >= 600
                            semanticName: "油门"
                            label: "THR"
                            valid: root.vehicle ? root.vehicle.navigationValid : false
                            value: root.vehicle && root.vehicle.navigationValid
                                   ? root.vehicle.throttle : 0
                            readout: root.vehicle && root.vehicle.navigationValid
                                     ? Math.round(root.vehicle.throttle) + "%" : "—"
                            warning: root.vehicle && root.vehicle.navigationValid
                                     ? root.vehicle.throttle > 90 : false
                        }

                        // 升降速度：climbRate ±10 m/s 中心零点，向上=爬升。
                        // 与 O4 趋势箭头（±0.3 m/s 阈值）同源不同形——那是
                        // "方向提示"，这是"幅度仪表"。
                        VerticalBarGauge {
                            Layout.fillWidth: true
                            Layout.minimumWidth: Math.round(40 * uiScale)
                            Layout.maximumWidth: Math.round(64 * uiScale)
                            Layout.preferredHeight: root.gaugeSize
                            visible: controlPanel.width >= 600
                            semanticName: "升降速度"
                            label: "VS"
                            bipolar: true
                            minValue: -10
                            maxValue: 10
                            valid: root.vehicle ? root.vehicle.navigationValid : false
                            value: root.vehicle && root.vehicle.navigationValid
                                   ? root.vehicle.climbRate : 0
                            readout: root.vehicle && root.vehicle.navigationValid
                                     ? root.vehicle.climbRate.toFixed(1) : "—"
                        }

                        // 链路信号：RADIO_STATUS.rssi 按 MAVLink 约定 0~254
                        // （255=无效，C++ 已转 -1）归一为百分比，<30% 警示橙。
                        // 原 keyTelemetryModel"信号"行随之删除：顶栏本就有
                        // 链路状态文字（同源重复），信号判读改由本仪表承载。
                        VerticalBarGauge {
                            Layout.fillWidth: true
                            Layout.minimumWidth: Math.round(40 * uiScale)
                            Layout.maximumWidth: Math.round(64 * uiScale)
                            Layout.preferredHeight: root.gaugeSize
                            visible: controlPanel.width >= 600
                            semanticName: "链路信号"
                            label: "RSSI"
                            property int rssiRaw:
                                root.vehicle && root.vehicle.radioStatusValid
                                ? root.vehicle.radioRssi : -1
                            property int rssiPct:
                                rssiRaw >= 0 ? Math.round(rssiRaw * 100 / 254) : -1
                            maxValue: 100
                            valid: rssiPct >= 0
                            value: rssiPct >= 0 ? rssiPct : 0
                            readout: rssiPct >= 0 ? rssiPct + "%" : "—"
                            warning: rssiPct >= 0 && rssiPct < 30
                        }

                        // 关键遥测（去"信号"行后 3 项：高度/地速/模式）。
                        // 宽栏 3 列独占一行；窄栏 2 列独占整行（C1 判读宽度保留）。
                        GridLayout {
                            Layout.fillWidth: true
                            Layout.columnSpan: controlPanel.width < 600 ? 2 : 4
                            columns: controlPanel.width < 600 ? 2 : 3
                            columnSpacing: 12
                            rowSpacing: 6

                            Repeater {
                                model: keyTelemetryModel
                                delegate: RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    // 颜色同 TelemetryRow.qml：对比度算过，单位不能用 #5c6b7a（仅 2.80）
                                    // 字号走排版令牌（P-typeset）：大字档/4K 随双输入缩放
                                    Text { text: model.label; font.pixelSize: Theme.fontBody; color: Theme.textSecondary
                                           Layout.preferredWidth: 52 }
                                    Text { text: model.value; font.pixelSize: Theme.fontBody; color: Theme.textPrimary
                                           font.family: "Consolas"
                                           Layout.fillWidth: true; elide: Text.ElideRight }
                                    // O4 趋势微指示：仅高度/电压有现成趋势源，其余行恒隐
                                    Text {
                                        visible: model.trend !== 0
                                        text: model.trend > 0 ? "▲" : "▼"
                                        font.pixelSize: Theme.fontCaption
                                        color: model.trend > 0 ? Theme.success : Theme.info
                                        Layout.preferredWidth: 12
                                    }
                                    Text { text: model.unit; font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                           Layout.preferredWidth: 32 }
                                }
                            }
                        }
                    }

                    // ================= 详情 / 机队（标签页）=================
                    // 让每页独占剩余空间，而不是把 14 项详情和机队列表一起挤在竖排里。
                    // 分段式页签（segmented control）：选中页签用整块药丸高亮，
                    // 不再用底部下划线 —— 药丸的命中区域感更强，页签间的边界
                    // 由容器凹槽表达，是现代桌面/移动端通用控件形态。
                    // 样式已收敛进 DetailTabButton（原 7 份内联复制，两处漂移史），
                    // 此处只保留页签的业务语义（label + 计数）。
                    TabBar {
                        id: detailTabs
                        Layout.fillWidth: true
                        background: Rectangle {
                            radius: 9
                            color: Theme.bgDeep
                            border.width: 1
                            border.color: Theme.border
                        }

                        DetailTabButton { label: "详情"; compact: controlPanel.width < 560 }
                        DetailTabButton { label: "曲线"; compact: controlPanel.width < 560 }
                        // 机队页签已删（P-distill）：单机场景恒空且信息为详情/顶栏
                        // 子集，多机列表并入详情页顶部"机队"分节。
                        // 航线页：任务航点表 + 属性编辑。
                        // 选航线表而不是右键菜单，是因为任务常有上百个航点：
                        // 列表能通览、能交叉核对（地图上找不到的航点在列表里能找到），
                        // 而且高度编辑天然就该是个数值字段的位置。
                        DetailTabButton { label: "航线"; count: missionModel.count
                                          compact: controlPanel.width < 560 }
                        // 控制页：飞控命令与辅助操作独占一页。
                        // 原先这些控件直接排在详情下方，把导航/健康/电池详情挤到
                        // 视口外还互相争抢高度；收进页签后详情区可以安心滚动，
                        // 控制逻辑（requestControl/SITL 门禁/确认框）一行不动。
                        DetailTabButton { label: "控制"; compact: controlPanel.width < 560 }
                        // 参数页：飞控参数的读取 / 过滤 / 写入。
                        // 读取走 bulk 协议（PARAM_REQUEST_LIST + 静默判完成），
                        // 写入先读类型再 SET —— 这套流程在 ParameterControl 里闭环。
                        DetailTabButton { label: "参数"; compact: controlPanel.width < 560 }
                        // 看板页签已删（P-distill）：六卡中状态行/告警摘要/EKF 为
                        // 详情页与告警条的超集重复，EKF 矩阵本就在详情状态节；
                        // 电池对比条迁入详情动力节。StackLayout 子项顺序与
                        // TabButton 顺序一致（详情/曲线/航线/控制/参数）。
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: Theme.radiusCard
                        color: Theme.surface
                        border.color: Theme.border; border.width: 1

                        StackLayout {
                            id: detailPages
                            anchors.fill: parent; anchors.margins: Theme.spaceSM
                            currentIndex: detailTabs.currentIndex

                            // 页签切换内容淡入（impeccable animate）：150ms
                            // OutCubic，瞬时换页的生硬感消除；Canvas 图表页
                            // 不受影响（opacity 走合成器，不触发重绘）。
                            onCurrentIndexChanged: detailPageFade.restart()
                            SequentialAnimation {
                                id: detailPageFade
                                NumberAnimation { target: detailPages; property: "opacity"; from: 0; to: 1.0; duration: 150; easing.type: Easing.OutCubic }
                            }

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

                                GridLayout {
                                    id: detailCol
                                    width: detailFlick.width
                                    // 多列分节（impeccable layout：右栏加宽后竖排一列
                                    // 必须滚轮才能看全）——按内容宽自动 1/2/3 列，高度
                                    // 近乎减半，多数窗口一屏看全，滚动退化为兜底。
                                    columns: detailFlick.width > 880 ? 3 : detailFlick.width > 580 ? 2 : 1
                                    columnSpacing: Theme.spaceLG
                                    rowSpacing: Theme.spaceLG

                                    // ---------- 导航 ----------
                                    // 分节框化（2026-10-16 用户要求方框区分增加对比度）：
                                    // 六节统一收编 DetailSection 边框卡，节序重排为
                                    // 高节组（导航/动力/状态）一行 + 矮节组（机队/传感器/
                                    // 链路）一行，消除原机队节与高节同行留下的大段空白，
                                    // 多数窗口一屏看全，滚动退化为兜底。
                                    // 前四行随位置/导航消息高频刷新（走模型）；
                                    // 任务与 Home 行是 Phase 1 新增的独立有效性标记，
                                    // 直接绑定 VehicleState —— 值与有效性同源，不会出现
                                    // "数值刷新了、有效性忘更新"的两处状态漂移。
                                    DetailSection {
                                        title: "导航"
                                    Repeater {
                                        model: navTelemetryModel
                                        delegate: TelemetryRow {
                                            Layout.fillWidth: true
                                            label: model.label; value: model.value; unit: model.unit
                                        }
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "距 Home"
                                        value: root.vehicle && root.vehicle.homeNavigationValid
                                               ? root.fmtDistance(root.vehicle.homeDistance) : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "到下一航点"
                                        value: root.vehicle && root.vehicle.navigationTargetValid
                                               ? root.fmtDistance(root.vehicle.targetDistance) : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "航点方位"
                                        value: root.vehicle && root.vehicle.navigationTargetValid
                                               ? Math.round(root.vehicle.targetBearing) + "°" : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "返航方位"
                                        value: root.vehicle && root.vehicle.homeNavigationValid
                                               ? Math.round(root.vehicle.homeBearing) + "°" : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "当前航点"
                                        value: root.vehicle && root.vehicle.missionCurrentValid
                                               ? (root.vehicle.currentWaypoint + " / " + root.vehicle.missionTotal)
                                               : "—"
                                    }
                                    }

                                    // ---------- 动力 ----------
                                    // 每块电池一组，直接吃 VehicleState.batteries（按 id 升序，
                                    // stale 项已由 C++ 剔除）。多电池 = 多条 BATTERY_STATUS 流，
                                    // 加电池不需要改 UI。
                                    DetailSection {
                                        title: "动力"
                                    Repeater {
                                        model: root.vehicle ? root.vehicle.batteries : []
                                        delegate: ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 3

                                            // 只有一块电池时不显示编号，避免多余标题
                                            Text {
                                                visible: root.vehicle && root.vehicle.batteries.length > 1
                                                text: "电池 " + (index + 1) + "（id " + modelData.id + "）"
                                                font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                                Layout.fillWidth: true
                                            }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "电压"
                                                           value: modelData.voltageValid
                                                                  ? modelData.voltage.toFixed(1) : "—"
                                                           unit: "V" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "电流"
                                                           value: modelData.currentValid
                                                                  ? modelData.current.toFixed(1) : "—"
                                                           unit: "A" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "剩余"
                                                           value: modelData.remainingValid
                                                                  ? modelData.remaining : "—"
                                                           unit: "%" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "已耗容量"
                                                           value: modelData.consumedValid
                                                                  ? modelData.consumedMah : "—"
                                                           unit: "mAh" }
                                        }
                                    }
                                    // 多电池对比条（P-distill：原看板卡迁入，仅 ≥2 块
                                    // 电池时显示——单电池没有比较语义，逐行已足够）
                                    BarChart {
                                        Layout.fillWidth: true
                                        Layout.topMargin: 4
                                        // 显示偏好（设置页）与 ≥2 电池门控 AND
                                        visible: appSettings.showBatteryBars
                                                 && root.vehicle
                                                 && root.vehicle.batteries.length >= 2
                                        implicitHeight: 96
                                        series: root.batteryBars()
                                        maxValue: 100
                                        valid: !!root.vehicle
                                    }
                                    }

                                    // ---------- 状态 ----------
                                    // HDOP 是"能不能飞"的判据之一：eph 哨兵（无估计值）必须
                                    // 显示 "—" 而不是 0。飞行时间/传感器/EKF/链路同段直绑。
                                    DetailSection {
                                        title: "状态"
                                    Repeater {
                                        model: statusTelemetryModel
                                        delegate: TelemetryRow {
                                            Layout.fillWidth: true
                                            label: model.label; value: model.value; unit: model.unit
                                            // ListElement 的 hint 字段可选：未定义时回退空
                                            hint: model.hint !== undefined ? model.hint : ""
                                        }
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "飞行时间"
                                        value: root.vehicle && root.vehicle.flightTimeValid
                                               ? root.fmtHms(root.vehicle.flightTimeSeconds) : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "计时来源"
                                        hint: "无飞控起飞基准时，由地面站从解锁沿开始计时"
                                        value: root.vehicle && root.vehicle.flightTimeValid
                                               ? (root.vehicle.flightTimeSource === "flight_information"
                                                  ? "飞控上报" : "地面站计时") : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "EKF"
                                        hint: "扩展卡尔曼滤波状态：姿态/速度/位置估计收敛情况"
                                        value: {
                                            if (!root.vehicle || !root.vehicle.ekfStatusValid) return "—"
                                            var f = root.vehicle.ekfStatusFlags
                                            // 核心健康位（姿态/速度/位置估计，bit0-6）任一
                                            // 缺失即"未收敛"，不再一律显示"正常"——错误
                                            // 状态不能伪装（PRODUCT.md 红线）
                                            var core = 0x7F
                                            var hex = "0x" + ("0000" + f.toString(16)).slice(-4)
                                            return (f & core) === core
                                                ? "正常 (" + hex + ")"
                                                : "估计未收敛 (" + hex + ")"
                                        }
                                    }
                                    // S3：EKF Flags 色块矩阵 —— 十六进制读数不直观，
                                    // 把核心位展开成绿/红色块一眼可判（visualization-roadmap S3）。
                                    // 位号对应 MAVLink EKF_STATUS_FLAGS（ardupilotmega.h）：
                                    // 0=姿态 1=水平速度 2=垂直速度 3=相对位置 4=绝对位置
                                    // 5=海拔高度 6=对地高度 8/9=预测位置；
                                    // bit7 CONST_POS_MODE 是模式指示非健康位，跳过。
                                    // 罗盘/地磁/GPS/气压计健康在 SYS_STATUS（下方传感器健康节）。
                                    HealthMatrix {
                                        Layout.fillWidth: true
                                        // 显示偏好（设置页）AND 有效门控
                                        visible: appSettings.showEkfMatrix
                                                 && root.vehicle && root.vehicle.ekfStatusValid
                                        valid: root.vehicle ? root.vehicle.ekfStatusValid : false
                                        healthyMask: root.vehicle ? root.vehicle.ekfStatusFlags : -1
                                        // 位定义单一真相在 root.ekfCellDefs
                                        cells: root.ekfCellDefs
                                    }
                                    }

                                    // ---------- 机队（页签收缩 P-distill：原机队页并入）----------
                                    // 原机队页单机 SITL 场景恒空（只有一行 "#1 GUIDED"），
                                    // 且当前机信息顶栏/详情页都有。收缩为详情页矮节组：
                                    // 有机在线时列出（多机可辨、单机一行成本极低），未连接
                                    // 时整节隐藏（GridLayout 自动补位）——空态引导由顶栏
                                    // "未连接"承担。与传感器/链路同行避免与高节同行留白。
                                    DetailSection {
                                        title: "机队"
                                        visible: droneModel.count > 0 && appSettings.showFleetSection
                                    Repeater {
                                        model: droneModel
                                        delegate: RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 6
                                            // 识别色块与顶栏/地图机标同源（三处一致的承诺）
                                            Rectangle {
                                                width: 10; height: 10; radius: 2
                                                color: root.activeDroneOnline ? Theme.accent : Theme.borderStrong
                                            }
                                            Text {
                                                text: "#" + model.sysid + "   " + model.callsign
                                                      + (root.activeDroneOnline && root.vehicle
                                                         && root.vehicle.sysid === model.sysid ? "   ·   当前" : "")
                                                font.pixelSize: Theme.fontBody
                                                font.family: "Consolas"
                                                color: Theme.textSoft
                                                elide: Text.ElideRight
                                                Layout.fillWidth: true
                                            }
                                        }
                                    }
                                    }

                                    // ---------- 传感器健康 ----------
                                    // 六项固定顺序由 C++ 提供（陀螺仪/加速度计/罗盘/气压计/GPS/RC接收机），
                                    // SYS_STATUS 超时后 C++ 会把全部项置为"未知"。
                                    DetailSection {
                                        title: "传感器健康"
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "上报状态"
                                        value: root.vehicle && root.vehicle.sysStatusValid
                                               ? "已上报" : "未上报 / 超时"
                                    }
                                    Repeater {
                                        model: root.vehicle ? root.vehicle.sensorHealth : []
                                        delegate: RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 6
                                            Text { text: modelData.name; font.pixelSize: Theme.fontBody; color: Theme.textSecondary
                                                   Layout.preferredWidth: 52 }
                                            Text { text: modelData.status; font.pixelSize: Theme.fontBody
                                                   font.family: "Consolas"
                                                   color: modelData.status === "正常" ? Theme.success
                                                          : (modelData.status === "故障" ? Theme.danger : Theme.textSoft)
                                                   Layout.fillWidth: true }
                                        }
                                    }
                                    }

                                    // ---------- 链路详情 ----------
                                    // RSSI 等来自 RADIO_STATUS。数传未上报（很多链路不发这条消息）
                                    // 时明确说"无无线电数据"，不能拿 0% 冒充读数。
                                    DetailSection {
                                        title: "链路详情"
                                    Text {
                                        visible: !(root.vehicle && root.vehicle.radioStatusValid)
                                        text: "无无线电数据"
                                        font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                        Layout.fillWidth: true
                                    }
                                    Repeater {
                                        // 空模型 + visible 组合：未上报时整组行直接不渲染
                                        model: root.vehicle && root.vehicle.radioStatusValid ? 1 : 0
                                        delegate: ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 3
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "RSSI"
                                                           // MAVLink 约定 rssi 0~254（255=无效
                                                           // → C++ 已转 -1），归一为百分比，
                                                           // 与仪表行 RSSI 竖条同一算法
                                                           value: root.vehicle.radioRssi >= 0
                                                                  ? Math.round(root.vehicle.radioRssi * 100 / 254) + " %" : "—" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "远端 RSSI"
                                                           value: root.vehicle.radioRemoteRssi >= 0
                                                                  ? Math.round(root.vehicle.radioRemoteRssi * 100 / 254) + " %" : "—" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "TX 缓冲"
                                                           value: root.vehicle.radioTxBuffer >= 0
                                                                  ? root.vehicle.radioTxBuffer + " %" : "—" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "接收错误"
                                                           value: root.vehicle.radioRxErrors >= 0
                                                                  ? root.vehicle.radioRxErrors : "—" }
                                        }
                                    }
                                    }
                                }
                            }

                            // ---- 曲线页：遥测趋势图 ----
                            // 数据流：chartTimer(2Hz) 采样 VehicleState 当前值 →
                            // chartSamples 环形缓冲 → chartSnapshot 浅拷贝触发重绘。
                            // 两图双轴：高度(m)/地速(m·s⁻¹) 与 电压(V)/剩余(%)，
                            // 量纲相近的序列同轴会互相压扁，必须分轴。
                            //
                            // P1 评审修复：工具拆两行。原实现 7 个按钮挤一行，
                            // 触摸档总宽 ~620px 超右栏最小宽 340 必然截断。
                            // 第一行 = 时间窗（高频切换，与采样状态文本同组）；
                            // 第二行 = 低频动作（清空/导出/配置），行宽 336 ≤ 340。
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: 6

                                RowLayout {
                                    Layout.fillWidth: true
                                    // S1 时间窗切换：1/5/15 分钟（采样缓冲 1800 点 = 15min 上限）
                                    Repeater {
                                        model: [{ sec: 60, label: "1 分钟" },
                                                { sec: 300, label: "5 分钟" },
                                                { sec: 900, label: "15 分钟" }]
                                        delegate: ActionButton {
                                            text: modelData.label
                                            implicitHeight: root.szSmall
                                            font.pixelSize: Math.round(11 * uiScale)
                                            Layout.preferredWidth: root.touchMode ? 76 : Math.round(56 * uiScale)
                                            baseColor: root.chartWindowSec === modelData.sec
                                                       ? Theme.accent : Theme.border
                                            pressedColor: Theme.accentBright
                                            onClicked: root.chartWindowSec = modelData.sec
                                        }
                                    }
                                    Text {
                                        text: root.vehicle
                                              ? (root.chartWindowedSamples.length
                                                 ? "最近 " + (root.chartWindowedSamples.length / 2 / 60).toFixed(1)
                                                   + " 分钟 · " + (root.chartWindowSec === 60 ? "采样已满窗" : "积累中")
                                                 : "采样中 — 曲线随时间积累")
                                              : "未连接 — 连接飞机后开始记录"
                                        font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                        Layout.fillWidth: true; elide: Text.ElideRight
                                        Layout.leftMargin: Theme.spaceSM
                                    }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    ActionButton {
                                        text: "清空"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 72 : Math.round(48 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentDeep
                                        onClicked: root.clearChartSamples()
                                    }
                                    // M4 CSV 导出：飞行数据留档/离线分析（roadmap M4）
                                    ActionButton {
                                        text: "导出 CSV"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 84 : Math.round(64 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: root.exportChartCsv()
                                    }
                                    // D2 序列配置：每序列 左轴/右轴/关闭 三态
                                    ActionButton {
                                        text: "序列配置"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 80 : Math.round(64 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: {
                                            chartFieldConfigPopup.refreshFromDefs()
                                            chartFieldConfigPopup.open()
                                        }
                                    }
                                    // D3 方案存档：保存/导入（分享 = 发 json 文件）
                                    ActionButton {
                                        text: "方案存档"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 80 : Math.round(64 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: {
                                            chartProfilePopup.refreshList()
                                            chartProfilePopup.open()
                                        }
                                    }
                                    Item { Layout.fillWidth: true }
                                }
                                // 导出结果反馈（成功/失败都走这里，与航线文件行同款模式）
                                Text {
                                    Layout.fillWidth: true
                                    visible: chartExporter.lastMessage !== ""
                                    text: chartExporter.lastMessage
                                    font.pixelSize: Theme.fontCaption
                                    color: chartExporter.lastOk ? Theme.success : Theme.danger
                                    elide: Text.ElideMiddle
                                }

                                // P1 评审修复：三图纵滚 + 每图最小高 180。
                                // 原实现三图均分 fillHeight，右栏 ~500px 时每图
                                // 净绘图区仅 ~120px，双轴刻度挤成一团难判读。
                                // 视口够高时图表均摊占满（不留空洞），不够高时
                                // 面板内纵滚——符合"低优先级详情在面板内滚动"。
                                Flickable {
                                    id: chartFlick
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    clip: true
                                    contentWidth: width
                                    contentHeight: chartCol.implicitHeight
                                    boundsBehavior: Flickable.StopAtBounds
                                    ScrollBar.vertical: ScrollBar { }

                                    ColumnLayout {
                                        id: chartCol
                                        width: chartFlick.width
                                        // 高度至少占满视口（少图时不留空洞），内容
                                        // 更高时随内容纵滚——两态由 max 自然切换
                                        height: Math.max(chartFlick.height, chartCol.implicitHeight)
                                        spacing: 6

                                        TelemetryChart {
                                            id: flightChart
                                            touchHints: root.touchMode
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            Layout.minimumHeight: 180
                                            samples: root.chartWindowedSamples
                                            windowLabel: "相对高度 / 地速"
                                            // 序列定义在根属性 chartAltFields（指标配置弹窗
                                            // 与持久化共用；内联数组会让配置改了曲线不跟）
                                            fields: root.chartAltFields
                                            // 抽列与重绘由组件内置（samples 变化自动触发）；
                                            // 实例侧写 onSamplesChanged 会覆盖组件级 handler
                                            // 静默吞掉重绘链 —— 禁止添加
                                        }

                                        TelemetryChart {
                                            id: batteryChart
                                            touchHints: root.touchMode
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            Layout.minimumHeight: 180
                                            samples: root.chartWindowedSamples
                                            windowLabel: "电池电压 / 剩余电量"
                                            fields: root.chartVoltFields
                                        }

                                        // M5 链路质量趋势：RSSI 劣化提前于断链可见
                                        // （roadmap M5）。数传未上报时两条线全 null（空图），
                                        // 与"无无线电数据"详情行语义一致，不画 0% 假象。
                                        TelemetryChart {
                                            id: linkChart
                                            touchHints: root.touchMode
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            Layout.minimumHeight: 180
                                            samples: root.chartWindowedSamples
                                            windowLabel: "链路 RSSI"
                                            fields: root.chartLinkFields
                                        }
                                    }
                                }
                            }

                            // ---- 机队页已删（P-distill）----
                            // 原页只有一行 "#sysid flightMode" + 内部黑话空态；
                            // 多机列表并入详情页顶部"机队"分节。

                            // ---- 航线页：航点表 + 属性编辑 ----
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: 6

                                // P-distill：原三钮行加入编辑模式后触摸档 5 控件超
                                // 右栏最小宽 340——改为文本行 + 按钮网格（随宽 4/2 列
                                // 回流，与控制页同款策略），归属文本独立整行可完整读。
                                Text {
                                    // 标明归属：每机一个任务，编辑对象搞错会把 A 的航线
                                    // 规划到 B 上。这个信息必须始终可见，不能只靠"我记得我选了谁"。
                                    text: root.currentDroneLabel + " · " + missionModel.count + " 航点"
                                          + (missionModel.count > 1
                                             ? " · " + root.fmtDistance(root.missionDistanceM) : "")
                                    font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                    Layout.fillWidth: true; elide: Text.ElideRight
                                }
                                GridLayout {
                                    Layout.fillWidth: true
                                    columns: controlPanel.width < 420 ? 2 : 4
                                    columnSpacing: 6
                                    rowSpacing: 6
                                    // 航点编辑模式开关（P-distill：自控制页迁入——任务编辑
                                    // 语义归属航线页，Alex 角色不再跨页找）。开启后单击地图
                                    // 即在该处追加航点。用模式而不是"每点一次加一个"是因为
                                    // 加点位置必须由用户在地图上指定，不能由程序猜。
                                    ActionButton {
                                        text: root.waypointEditMode ? "结束编辑" : "编辑航线"
                                        checkable: true
                                        implicitHeight: root.szTiny
                                        font.pixelSize: Math.round(11 * uiScale)
                                        Layout.fillWidth: true; Layout.minimumWidth: 66
                                        // 不把 checked 绑定到 waypointEditMode —— Button 会命令式
                                        // 改写 checked 破坏绑定；checked 即唯一模式来源
                                        onClicked: {
                                            root.waypointEditMode = checked
                                            if (!checked) root.selectedWaypoint = -1
                                        }
                                    }
                                    // 上传任务：把本地编辑的航线经 MAVLink Mission Protocol
                                    // 写进飞控。上传后需手动切 AUTO 模式才开始按航线飞行
                                    // （不上传/不切模式，飞控根本不知道这条航线的存在）。
                                    ActionButton {
                                        text: missionControl.busy ? "上传中…" : "上传任务"
                                        implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        Layout.fillWidth: true; Layout.minimumWidth: 74
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        enabled: missionControl.canUpload && missionModel.count > 0
                                        onClicked: missionControl.uploadMission(
                                                       root.missionToVariantList())
                                    }
                                    ActionButton {
                                        id: downloadMissionButton
                                        text: missionControl.busy ? "传输中…" : "从飞控下载"
                                        implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        // 触摸档字号随 uiScale 放大（1.4 档 15.4px，5 汉字
                                        // 需 93px），固定 88 会截字 —— 宽度同步乘档
                                        Layout.fillWidth: true; Layout.minimumWidth: 74
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        enabled: missionControl.canDownload
                                        onClicked: missionControl.downloadMission()
                                    }
                                    ActionButton {
                                        id: clearMissionButton
                                        text: "清除飞控任务"
                                        implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        // 6 个汉字内容（66px）+ 16px 内边距，74 放不下会截字；
                                        // 触摸档宽度同步抬升（六字按钮比其它 88 档需 96），
                                        // 且字号随 uiScale 放大后宽度需再乘档（1.4 档需 109px）
                                        Layout.fillWidth: true; Layout.minimumWidth: 86
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        enabled: missionControl.canDownload && !missionControl.busy
                                        // 清除飞控侧任务是不可逆操作：误触一次按钮就把
                                        // 飞控里整条任务抹掉（本地草稿不受影响但需要
                                        // 重新上传）。弹确认框，与控制页危险操作一致。
                                        onClicked: clearMissionConfirmDialog.open()
                                    }
                                    Connections {
                                        target: missionControl
                                        // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
                                        onMissionDownloaded: {
                                            replaceMission(waypoints)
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
                                            radius: 12
                                            border.width: 1
                                            border.color: Theme.borderStrong
                                        }
                                        contentItem: ColumnLayout {
                                            implicitWidth: 320
                                            spacing: 14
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
                                                spacing: 10
                                                Item { Layout.fillWidth: true }
                                                ActionButton {
                                                    text: "取消"
                                                    implicitHeight: 30
                                                    Layout.preferredWidth: 88
                                                    font.pixelSize: Theme.fontBody
                                                    baseColor: Theme.border
                                                    pressedColor: Theme.accentBright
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
                                                        clearMissionConfirmDialog.close()
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    ActionButton {
                                        text: "航线文件"
                                        implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 88 : Math.round(74 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: {
                                            root.reloadMissionList()
                                            missionFileDialog.open()
                                        }
                                    }
                                }

                                // M2 任务执行视图：当前航点 + 段进度 + 到达 ETA
                                // （roadmap M2：任务态势从"列表"升级为"进度"）。
                                // 数据链：MISSION_CURRENT(当前航点) +
                                // NAV_CONTROLLER_OUTPUT(目标距离) + VFR_HUD(地速)。
                                // 飞控无激活任务（missionCurrentValid=false）时整块隐藏。
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 3
                                    visible: root.vehicle && root.vehicle.missionCurrentValid
                                             && root.vehicle.missionTotal > 0

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Text {
                                            text: "任务执行 · 航点 "
                                                  + (root.vehicle ? root.vehicle.currentWaypoint : "—")
                                                  + " / " + (root.vehicle ? root.vehicle.missionTotal : "—")
                                            font.pixelSize: Theme.fontLabel; font.bold: true
                                            color: Theme.accent
                                            Layout.fillWidth: true; elide: Text.ElideRight
                                        }
                                        Text {
                                            // 到达下一航点 ETA：地速 <0.5 m/s（悬停/前摇）
                                            // 时除法发散，显示 "—" 不给假预估
                                            text: root.missionEtaText()
                                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                        }
                                    }
                                    ProgressBar {
                                        id: missionProgressBar
                                        Layout.fillWidth: true
                                        implicitHeight: 6
                                        from: 0
                                        to: Math.max(1, root.vehicle ? root.vehicle.missionTotal : 1)
                                        value: Math.min(root.vehicle ? root.vehicle.currentWaypoint : 0,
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

                                // 上传状态行：Idle 时完全隐藏，不占据视线的注意力；
                                // 上传中带进度计数（x / N+1，含飞控侧 WP0 占位）。
                                Text {
                                    Layout.fillWidth: true
                                    visible: missionControl.uploadState !== 0
                                    text: missionControl.uploadState === 1
                                          ? missionControl.statusText + "  "
                                            + missionControl.progressSent + " / "
                                            + missionControl.progressTotal
                                          : missionControl.statusText
                                    font.pixelSize: Theme.fontLabel
                                    color: missionControl.uploadState === 3 ? Theme.alarmText
                                           : (missionControl.uploadState === 2
                                              ? Theme.success : Theme.warning)
                                    elide: Text.ElideRight
                                }
                        Text {
                            visible: missionControl.downloadState !== 0
                            text: missionControl.downloadState === 1
                                  ? "下载中 " + missionControl.progressReceived + " / " + missionControl.downloadTotal
                                  : missionControl.statusText
                            color: missionControl.downloadState === 3 ? Theme.alarmText : Theme.textPrimary
                        }
                        // 命令类操作（清除任务 / 设置当前航点）的状态反馈。
                        // 之前 commandState 没有任何显示位置，操作后用户看不到
                        // "已请求从第 N 项继续"或失败原因。
                        Text {
                            visible: missionControl.commandState !== 0
                            text: missionControl.statusText
                            font.pixelSize: Theme.fontLabel
                            color: missionControl.commandState === 3 ? Theme.alarmText
                                   : (missionControl.commandState === 2
                                      ? Theme.success : Theme.warning)
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }

                        // 传输取消（critique 情绪谷项）：上传/下载/命令在途时
                        // 操作员可主动中止并看到已完成的进度，不再只能干等超时
                        ActionButton {
                            visible: missionControl.busy
                            text: "取消传输"
                            implicitHeight: 26
                            Layout.preferredWidth: 88
                            baseColor: Theme.border
                            pressedColor: Theme.alarmBorder
                            onClicked: missionControl.cancelTransfer()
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
                                        // 触摸档行高抬到 44px 热区标准（19mm）：
                                        // 航点表是飞行中的高频点选目标，鼠标档维持 22px 紧凑密度
                                        height: root.touchMode ? 44 : 22
                                        radius: 2
                                        // 键盘可达（C2/WCAG 2.1.1）：Tab 进入，回车/空格选中航点
                                        activeFocusOnTab: true
                                        border.width: activeFocus ? 1 : 0
                                        border.color: Theme.accent
                                        Keys.onReturnPressed: root.selectedWaypoint = model.seq
                                        Keys.onEnterPressed: root.selectedWaypoint = model.seq
                                        Keys.onSpacePressed: root.selectedWaypoint = model.seq
                                        // M2：飞控正在执行的航点淡青高亮（与手工选中
                                        // selection 蓝区分），任务态势一眼可对。
                                        // #AARRGGBB：QML color 不支持 rgba() 函数语法
                                        color: root.selectedWaypoint === model.seq
                                               ? Theme.selection
                                               : (root.vehicle && root.vehicle.missionCurrentValid
                                                  && root.vehicle.currentWaypoint === model.seq
                                                  ? "#1F38BDF8" : "transparent")

                                        // 执行航点左缘 accent 色条（色盲下不只靠底色表意）
                                        Rectangle {
                                            visible: root.vehicle && root.vehicle.missionCurrentValid
                                                     && root.vehicle.currentWaypoint === model.seq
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
                                                   font.pixelSize: Math.round(11 * uiScale); font.family: "Consolas"
                                                   color: Theme.textSecondary
                                                   // 序号可到 3 位数，字号放大后 20 固定宽会截
                                                   Layout.preferredWidth: Math.round(20 * uiScale) }
                                            Text { text: root.cmdLabel(model.cmd)
                                                   font.pixelSize: Math.round(11 * uiScale); color: Theme.textPrimary
                                                   Layout.preferredWidth: 36 }
                                            Text { text: Number(model.alt).toFixed(0) + " m"
                                                   font.pixelSize: Math.round(11 * uiScale); font.family: "Consolas"
                                                   color: Theme.textPrimary; Layout.preferredWidth: 54 }
                                            Text { text: root.legDistanceText(index)
                                                   font.pixelSize: Math.round(11 * uiScale); font.family: "Consolas"
                                                   color: Theme.textSecondary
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
                                        font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                    }
                                }

                                // 选中航点的属性编辑。未选中时整块隐藏 ——
                                // 规范要求避免无关信息占据注意力。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    visible: root.selectedWaypoint > 0

                                    Text { text: "航点 " + root.selectedWaypoint
                                           font.pixelSize: Math.round(11 * uiScale); color: Theme.textSecondary }
                                    Item { Layout.fillWidth: true }

                                    // 命令类型用按钮而非下拉框：只有五项，全展开比"点开再选"
                                    // 少一次操作，而且当前类型始终可见（下拉框收起时看不到当前值）。
                                    // 宽度 40 与删除/步进按钮一致：36px 减 16px 内边距只剩
                                    // 20px 内容区，两个汉字约需 22px，会被 elide 截成单字。
                                    Repeater {
                                        model: root.cmdTable
                                        delegate: ActionButton {
                                            text: modelData.label
                                            implicitHeight: root.szTiny
                                            font.pixelSize: Math.round(11 * uiScale)
                                            Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                            baseColor: root.selectedCmd === modelData.cmd
                                                       ? root.accentColor : Theme.border
                                            pressedColor: Theme.accentBright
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
                                        implicitHeight: root.szTiny
                                        font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.dangerDeep
                                        pressedColor: Theme.dangerDeepPressed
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
                                           font.pixelSize: Math.round(11 * uiScale); color: Theme.textSecondary }
                                    ActionButton {
                                        text: "−50"; implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: root.stepSelectedAlt(-50)
                                    }
                                    ActionButton {
                                        text: "−10"; implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: root.stepSelectedAlt(-10)
                                    }
                                    Text {
                                        text: root.selectedAlt.toFixed(0) + " m"
                                        font.pixelSize: Math.round(12 * uiScale); font.family: "Consolas"
                                        color: Theme.textPrimary
                                        Layout.preferredWidth: root.touchMode ? 76 : Math.round(56 * uiScale)
                                        horizontalAlignment: Text.AlignHCenter
                                    }
                                    ActionButton {
                                        text: "+10"; implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: root.stepSelectedAlt(10)
                                    }
                                    ActionButton {
                                        text: "+50"; implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: root.stepSelectedAlt(50)
                                    }
                                    Item { Layout.fillWidth: true }
                                }

                                // 设置当前航点：让飞控从选中航点继续执行任务
                                //（MAV_CMD_DO_SET_MISSION_CURRENT）。这是飞行中命令，
                                // 影响真实飞机的任务进程，走确认对话框（与清除任务同级防护）。
                                // seq 0 是 home 占位不可选（编辑行 visible 门禁已排除）。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    visible: root.selectedWaypoint > 0

                                    ActionButton {
                                        text: "从此航点继续"
                                        implicitHeight: root.szTiny; font.pixelSize: Math.round(11 * uiScale)
                                        // 6 汉字（66px）+ 16px 内边距；触摸档宽度同步抬升，
                                        // 字号随档放大后宽度再乘 uiScale（1.4 档 6 字需 109px）
                                        Layout.preferredWidth: root.touchMode ? Math.round(96 * uiScale) : 88
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        enabled: missionControl.canDownload && !missionControl.busy
                                        onClicked: setCurrentItemConfirmDialog.open()
                                    }
                                    Text {
                                        text: "让飞控跳转到航点 " + root.selectedWaypoint
                                              + " 并从那里继续执行任务"
                                        font.pixelSize: Math.round(10 * uiScale)
                                        color: Theme.textSecondary
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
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
                                        radius: 12
                                        border.width: 1
                                        border.color: Theme.borderStrong
                                    }
                                    contentItem: ColumnLayout {
                                        implicitWidth: 320
                                        spacing: 14
                                        Text {
                                            text: "确认从航点 " + root.selectedWaypoint + " 继续？"
                                            font.pixelSize: Theme.fontHeading; font.bold: true
                                            color: Theme.textPrimary
                                            Layout.fillWidth: true
                                        }
                                        Text {
                                            text: "飞行中的飞机将中止当前航段，直接飞向航点 "
                                                  + root.selectedWaypoint + " 并继续执行后续任务。\n"
                                                  + "请确认飞机位置适合切换航线。"
                                            font.pixelSize: Theme.fontBody
                                            color: Theme.textPrimary
                                            wrapMode: Text.WordWrap
                                            Layout.fillWidth: true
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 10
                                            Item { Layout.fillWidth: true }
                                            ActionButton {
                                                text: "取消"
                                                implicitHeight: 30
                                                Layout.preferredWidth: 88
                                                font.pixelSize: Theme.fontBody
                                                baseColor: Theme.border
                                                pressedColor: Theme.accentBright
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
                                                    missionControl.setCurrentItem(root.selectedWaypoint)
                                                    setCurrentItemConfirmDialog.close()
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // ---- 控制页：飞控命令与辅助操作独占一页 ----
                            // 详情区改为内部滚动后，控制块不再与详情争抢右栏高度。
                            // 控制逻辑（requestControl/SITL 门禁/确认框）一行未改。
                            Flickable {
                                id: controlFlick
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                contentWidth: width
                                contentHeight: controlTabCol.implicitHeight + 16
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar { }

                                ColumnLayout {
                                    id: controlTabCol
                                    width: controlFlick.width
                                    spacing: root.panelGap

                                    // D7 门禁常驻警示：SITL 控制开关开启期间持续可见。
                                    // 风险场景是"测试时开了门禁，连真机时忘了关"——
                                    // 环境变量级门禁本机可绕过（评估轮 R5），常驻
                                    // 警示是低成本的操作级缓解；口令级门禁列为产品决策。
                                    Rectangle {
                                        Layout.fillWidth: true
                                        visible: flightControl.enabled
                                        implicitHeight: 30
                                        radius: Theme.radiusControl
                                        color: Theme.alarmSurface
                                        border.width: 1
                                        border.color: Theme.danger

                                        Text {
                                            anchors.centerIn: parent
                                            text: "SITL 控制门禁已开启 — 连接真机前必须关闭（去掉 PLANMAP_SITL_CONTROLS 后重启）"
                                            font.pixelSize: Theme.fontLabel
                                            color: Theme.alarmText
                                        }
                                    }

                                    // ================= P0 飞行控制 =================
                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: controlGroup.implicitHeight + 16
                                        radius: Theme.radiusCard
                                        color: Theme.surfaceRaised
                                        border.width: 1
                                        border.color: flightControl.canControl ? Theme.surfacePressed : Theme.border

                                        ColumnLayout {
                                            id: controlGroup
                                            anchors { left: parent.left; right: parent.right; top: parent.top }
                                            anchors.margins: Theme.spaceSM
                                            spacing: 6

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Text {
                                                    text: "飞行控制"
                                                    font.pixelSize: Theme.fontEmphasis
                                                    font.bold: true
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                }
                                                Text {
                                                    text: flightControl.enabled
                                                          ? "SITL 专用，不自动识别飞控"
                                                          : "控制已关闭"
                                                    font.pixelSize: Theme.fontCaption
                                                    color: flightControl.enabled ? Theme.warning : Theme.danger
                                                }
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6
                                                Text {
                                                    text: "当前模式：" + (root.vehicle && root.vehicle.heartbeatValid
                                                                          ? root.vehicle.flightMode : "—")
                                                    font.pixelSize: Math.round(11 * uiScale)
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    text: "目标模式"
                                                    font.pixelSize: Math.round(11 * uiScale)
                                                    color: Theme.textSecondary
                                                }
                                                // ThemeComboBox：统一表单词汇（全库最后一个
                                                // 原生 ComboBox 收编）；热区语义原样保留
                                                ThemeComboBox {
                                                    id: controlModeBox
                                                    Layout.fillWidth: true
                                                    model: flightControl.availableModes
                                                    currentIndex: {
                                                        var modes = flightControl.availableModes
                                                        // 拆除序列防御：availableModes 可能在
                                                        // 对象树拆除期变 undefined
                                                        var index = (modes && modes.length)
                                                            ? modes.indexOf(root.vehicle
                                                                ? root.vehicle.flightMode : "")
                                                            : 0
                                                        return index >= 0 ? index : 0
                                                    }
                                                    // 安全关键交互：触摸档 44 热区不随组件默认值变化
                                                    implicitHeight: root.touchMode ? 44 : 28
                                                    enabled: root.controlActionEnabled("mode")
                                                    onActivated: root.requestControl("mode", currentText)
                                                }
                                                ActionButton {
                                                    text: flightControl.busy ? "处理中" : "清除状态"
                                                    implicitHeight: root.touchMode ? 44 : 28
                                                    font.pixelSize: Math.round(11 * uiScale)
                                                    // 4 汉字在 1.4 档字号（15.4px）下 77.6px，
                                                    // 原 76 会截末字边 —— 宽度随档放大
                                                    Layout.preferredWidth: Math.round(76 * uiScale)
                                                    enabled: !flightControl.busy && flightControl.statusCode !== 0
                                                    baseColor: Theme.border
                                                    pressedColor: Theme.accentBright
                                                    onClicked: flightControl.clearStatus()
                                                }
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6
                                                Text {
                                                    text: "起飞高度"
                                                    font.pixelSize: Math.round(11 * uiScale)
                                                    color: Theme.textSecondary
                                                }
                                                ActionButton {
                                                    text: "−"
                                                    implicitHeight: root.touchMode ? 44 : 28
                                                    font.pixelSize: Math.round(14 * uiScale)
                                                    Layout.preferredWidth: Math.round(32 * uiScale)
                                                    baseColor: Theme.border
                                                    pressedColor: Theme.accentBright
                                                    onClicked: root.controlTakeoffAltitude =
                                                               Math.max(1, root.controlTakeoffAltitude - 1)
                                                }
                                                Text {
                                                    text: root.controlTakeoffAltitude.toFixed(0) + " m"
                                                    font.pixelSize: Math.round(12 * uiScale)
                                                    font.family: "Consolas"
                                                    color: Theme.textPrimary
                                                    horizontalAlignment: Text.AlignHCenter
                                                    Layout.preferredWidth: Math.round(52 * uiScale)
                                                }
                                                ActionButton {
                                                    text: "+"
                                                    implicitHeight: root.touchMode ? 44 : 28
                                                    font.pixelSize: Math.round(14 * uiScale)
                                                    Layout.preferredWidth: Math.round(32 * uiScale)
                                                    baseColor: Theme.border
                                                    pressedColor: Theme.accentBright
                                                    onClicked: root.controlTakeoffAltitude =
                                                               Math.min(100, root.controlTakeoffAltitude + 1)
                                                }
                                                CheckBox {
                                                    id: controlConfirmCheck
                                                    // 会话级门禁（critique 效率项）：勾选在本
                                                    // 会话内保持（换机/断链自动重置），不再
                                                    // 每条命令清一次——常驻警示条提供持续提醒
                                                    text: "我确认这是 SITL 仿真（本会话保持）"
                                                    font.pixelSize: Math.round(10 * uiScale)
                                                    enabled: flightControl.enabled
                                                    Layout.fillWidth: true
                                                }
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6
                                                ActionButton {
                                                    text: root.vehicle && root.vehicle.armed ? "上锁" : "解锁"
                                                    implicitHeight: root.touchMode ? 44 : 32
                                                    font.pixelSize: Theme.fontLabel
                                                    Layout.fillWidth: true
                                                    enabled: root.controlActionEnabled(
                                                                 root.vehicle && root.vehicle.armed
                                                                 ? "disarm" : "arm")
                                                    baseColor: root.controlActionButtonColor(
                                                                   root.vehicle && root.vehicle.armed
                                                                   ? "disarm" : "arm")
                                                    pressedColor: root.controlActionButtonPressedColor(
                                                                      root.vehicle && root.vehicle.armed
                                                                      ? "disarm" : "arm")
                                                    onClicked: root.requestControl(
                                                                   root.vehicle && root.vehicle.armed
                                                                   ? "disarm" : "arm")

                                                    // 置灰非哑状态（P2 成果，原在已解散的标题行，
                                                    // 2026-10-16 迁到本按钮）：悬停显示首条禁用
                                                    // 原因。HoverHandler 独立于 enabled，置灰时
                                                    // 仍能感应悬停（Button.hovered 停更）。
                                                    HoverHandler { id: controlArmHover }
                                                    ToolTip.visible: controlArmHover.hovered && !enabled
                                                    ToolTip.delay: 500
                                                    ToolTip.text: root.activeDroneOnline
                                                        ? root.controlActionDisabledReason(
                                                              root.vehicle && root.vehicle.armed
                                                              ? "disarm" : "arm")
                                                        : "未连接飞机——建立 MAVLink 链路后可用"
                                                }
                                                ActionButton {
                                                    text: "起飞"
                                                    implicitHeight: root.touchMode ? 44 : 32
                                                    font.pixelSize: Theme.fontLabel
                                                    Layout.fillWidth: true
                                                    enabled: root.controlActionEnabled("takeoff")
                                                    baseColor: root.controlActionButtonColor("takeoff")
                                                    pressedColor: root.controlActionButtonPressedColor("takeoff")
                                                    onClicked: root.requestControl("takeoff")
                                                }
                                                ActionButton {
                                                    text: "返航"
                                                    implicitHeight: root.touchMode ? 44 : 32
                                                    font.pixelSize: Theme.fontLabel
                                                    Layout.fillWidth: true
                                                    enabled: root.controlActionEnabled("rtl")
                                                    baseColor: root.controlActionButtonColor("rtl")
                                                    pressedColor: root.controlActionButtonPressedColor("rtl")
                                                    onClicked: root.requestControl("rtl")
                                                }
                                                ActionButton {
                                                    text: "降落"
                                                    implicitHeight: root.touchMode ? 44 : 32
                                                    font.pixelSize: Theme.fontLabel
                                                    Layout.fillWidth: true
                                                    enabled: root.controlActionEnabled("land")
                                                    baseColor: root.controlActionButtonColor("land")
                                                    pressedColor: root.controlActionButtonPressedColor("land")
                                                    onClicked: root.requestControl("land")
                                                }
                                            }

                                            // 命令状态行 + 失败重试（critique 9 分项）：
                                            // 失败时行内"重试"按钮重新走确认链路，
                                            // 不再让操作员回忆上一条命令是什么
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6

                                                Text {
                                                    Layout.fillWidth: true
                                                    text: flightControl.statusText
                                                    font.pixelSize: Theme.fontLabel
                                                    color: flightControl.statusCode === 3
                                                           ? Theme.danger
                                                           : (flightControl.statusCode === 2
                                                              ? Theme.success : Theme.textSoft)
                                                    wrapMode: Text.WordWrap
                                                    elide: Text.ElideRight
                                                }
                                                ActionButton {
                                                    visible: flightControl.statusCode === 3
                                                             && root.lastFlightCommand !== null
                                                    text: "重试 " + (root.lastFlightCommand
                                                                        ? root.lastFlightCommand.label : "")
                                                    implicitHeight: root.touchMode ? 44 : 24
                                                    Layout.alignment: Qt.AlignVCenter
                                                    enabled: root.controlActionEnabled(
                                                                 root.lastFlightCommand
                                                                     ? root.lastFlightCommand.action : "")
                                                    onClicked: root.requestControl(
                                                                   root.lastFlightCommand.action,
                                                                   root.lastFlightCommand.mode)
                                                }
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                visible: root.vehicle && root.vehicle.lastStatustext !== ""
                                                // lastStatustext 是飞控原文透传：PlainText
                                                text: "飞控：" + (root.vehicle ? root.vehicle.lastStatustext : "")
                                                textFormat: Text.PlainText
                                                font.pixelSize: Theme.fontCaption
                                                color: Theme.warning
                                                elide: Text.ElideRight
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                visible: root.controlGateSummary() !== ""
                                                text: "操作受限：" + root.controlGateSummary()
                                                font.pixelSize: Theme.fontCaption
                                                color: Theme.alarmText
                                                wrapMode: Text.WordWrap
                                            }
                                        }
                                    }

                                    // 三个错位按钮已迁出（P-distill，评审 IA 归位）：
                                    // 编辑航线 → 航线页（任务编辑语义归属）；切换卫星 /
                                    // 互换内容 → 地图右上工具列（地图操作归属）。
                                    // 控制页只剩飞控命令与状态，不再混入业务外操作。
                                }
                            }

                            // ---- 参数页：飞控参数的读取 / 过滤 / 写入 ----
                            // paramList() 是 Q_INVOKABLE，不能直接当绑定源：页面持一份
                            // paramModel，stateChanged / 过滤词变化时命令式刷新。
                            ColumnLayout {
                                id: paramPage
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: root.panelGap

                                property var paramModel: []
                                function refreshParams() {
                                    // model 整体替换会把 ListView 拉回顶部：
                                    // 单条写入触发的刷新不能打断用户浏览，
                                    // 保存并恢复浏览位置（首次无内容时是 0，无副作用）
                                    const savedY = paramListView.contentY
                                    const savedIndex = paramListView.currentIndex
                                    paramModel = parameterControl.paramList(
                                        paramFilterField.text)
                                    paramListView.currentIndex = savedIndex
                                    paramListView.contentY = savedY
                                }
                                // MAV_PARAM_TYPE 数字 → 短标签（列表里只认这几种）
                                function paramNameTypeLabel(type) {
                                    switch (type) {
                                        case 1: return "UINT8"
                                        case 2: return "INT8"
                                        case 3: return "UINT16"
                                        case 4: return "INT16"
                                        case 5: return "UINT32"
                                        case 6: return "INT32"
                                        case 9: return "REAL32"
                                        default: return "T" + type
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    implicitHeight: paramHeaderCol.implicitHeight + 16
                                    radius: Theme.radiusCard
                                    color: Theme.surfaceRaised
                                    border.width: 1
                                    border.color: parameterControl.canControl
                                                 ? Theme.surfacePressed : Theme.border

                                    ColumnLayout {
                                        id: paramHeaderCol
                                        anchors { left: parent.left; right: parent.right; top: parent.top }
                                        anchors.margins: Theme.spaceSM
                                        spacing: 6

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Text {
                                                text: "飞控参数"
                                                font.pixelSize: Theme.fontEmphasis; font.bold: true
                                                color: Theme.textSecondary
                                                Layout.fillWidth: true
                                            }
                                            Text {
                                                text: parameterControl.paramCount > 0
                                                      ? "已缓存 " + parameterControl.paramCount + " 项"
                                                      : ""
                                                font.pixelSize: Theme.fontCaption
                                                color: Theme.textSecondary
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 6
                                            ActionButton {
                                                // bulkState: 0 Idle / 1 Reading / 2 Ok / 3 Fail
                                                text: parameterControl.bulkState === 1
                                                      ? "读取中 " + parameterControl.progressReceived + " 项…"
                                                      : "读取全部参数"
                                                implicitHeight: root.btnHeight
                                                font.pixelSize: Math.round(14 * uiScale)
                                                Layout.fillWidth: true
                                                enabled: parameterControl.canControl
                                                onClicked: parameterControl.requestAll()
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Theme.spaceSM
                                            Text { text: "过滤"; font.pixelSize: Theme.fontBody; color: Theme.textSecondary }
                                            // ThemeField：统一表单词汇（含悬停边框态）
                                            ThemeField {
                                                id: paramFilterField
                                                Layout.fillWidth: true
                                                placeholderText: "按名称过滤（大小写不敏感）"
                                                onTextChanged: paramPage.refreshParams()
                                            }
                                        }

                                        // 状态行：传输中 / 完成文案（失败红字）
                                        Text {
                                            visible: parameterControl.bulkState !== 0
                                                     || parameterControl.singleState !== 0
                                            text: parameterControl.statusText
                                            font.pixelSize: Theme.fontLabel
                                            color: (parameterControl.bulkState === 3
                                                    || parameterControl.singleState === 3)
                                                   ? Theme.danger : Theme.textSecondary
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                        }
                                    }
                                }

                                // 参数表：行内编辑 + 写入（ListView 自滚动）
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    radius: Theme.radiusCard
                                    color: Theme.surface
                                    border.color: Theme.border; border.width: 1

                                    ListView {
                                        id: paramListView
                                        anchors.fill: parent; anchors.margins: Theme.spaceSM
                                        clip: true
                                        model: paramPage.paramModel
                                        boundsBehavior: Flickable.StopAtBounds
                                        spacing: 2
                                        ScrollBar.vertical: ScrollBar { }

                                        Text {
                                            anchors.centerIn: parent
                                            // 空态判定用 paramModel（refreshParams 同步刷新）
                                            // 而非 paramCount：bulk 完成瞬间 paramCount 先变、
                                            // 模型后到，用 count 判定会闪一帧"无匹配项"（实测）。
                                            // 且"无匹配项"只在确有过滤词时显示——
                                            // 读取完成的瞬时空模型不再误导。
                                            visible: paramPage.paramModel.length === 0
                                                     && (parameterControl.paramCount === 0
                                                         || paramFilterField.text !== "")
                                            text: parameterControl.paramCount === 0
                                                  ? "尚未读取参数（点击“读取全部参数”）"
                                                  : "无匹配项"
                                            color: Theme.textSecondary; font.pixelSize: Theme.fontBody
                                        }

                                        delegate: RowLayout {
                                            width: paramListView.width
                                            spacing: 6

                                            Text {
                                                text: modelData.name
                                                font.pixelSize: Math.round(12 * uiScale)
                                                color: Theme.textPrimary
                                                Layout.preferredWidth: paramListView.width * 0.38
                                                elide: Text.ElideMiddle
                                            }
                                            Text {
                                                text: paramPage.paramNameTypeLabel(modelData.type)
                                                font.pixelSize: Math.round(10 * uiScale)
                                                color: Theme.textSecondary
                                            }
                                            // ThemeField：统一表单词汇；行内编辑高度
                                            // 随触摸档/界面缩放（组件默认 28×screenScale 不适用密集列表行）
                                            ThemeField {
                                                id: paramValueField
                                                Layout.fillWidth: true
                                                implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                                                text: modelData.value
                                                horizontalAlignment: Text.AlignRight
                                            }
                                            ActionButton {
                                                text: "写入"
                                                implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                                                // 2 汉字 + 16px 内边距：字号随档放大后 44 固定
                                                // 宽度在 1.4 档（15.4px 字号）会截字
                                                implicitWidth: Math.round(44 * uiScale)
                                                font.pixelSize: Math.round(11 * uiScale)
                                                enabled: parameterControl.canControl
                                                onClicked: parameterControl.setParam(
                                                    modelData.name,
                                                    parseFloat(paramValueField.text))
                                            }
                                        }
                                    }
                                }

                                Component.onCompleted: refreshParams()
                                Connections {
                                    target: parameterControl
                                    // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
                                    onStateChanged: paramPage.refreshParams()
                                }
                            }

                            // ---- 看板页已删（P-distill）----
                            // 六卡去向：飞行状态行/告警摘要/"打开曲线页"入口 =
                            // 详情页与告警条的超集重复（删）；EKF 矩阵 = 详情状态节
                            // 早有同源实现（删）；电池对比条迁入详情动力节（≥2 电池）；
                            // 健康占比 = 详情传感器健康逐行明细的重复形态（删，留逐行）。
                        }
                    }

                    // 控制确认层保留为独立对象，后续扩展真实飞机确认流程时不必重做布局。
                    Dialog {
                        id: controlConfirmDialog
                        modal: true
                        visible: false
                        enter: PopupEnterTransition { }
exit: PopupExitTransition { }
                        padding: 16
                        background: Rectangle {
                            color: Theme.surface
                            radius: 12
                            border.width: 1
                            border.color: Theme.borderStrong
                        }
                        contentItem: ColumnLayout {
                            implicitWidth: 340
                            spacing: 14
                            Text {
                                text: "确认" + root.controlActionLabel(root.pendingControlAction)
                                font.pixelSize: Theme.fontHeading; font.bold: true
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                            }
                            Text {
                                text: "当前连接必须是 SITL 仿真。此开关不会自动识别飞控类型。\n"
                                      + "确认执行："
                                      + root.controlActionLabel(root.pendingControlAction)
                                      + (root.pendingControlAction === "takeoff"
                                         ? " 至 " + root.controlTakeoffAltitude.toFixed(0) + " 米？"
                                         : "？")
                                font.pixelSize: Theme.fontBody
                                color: Theme.textPrimary
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10
                                Item { Layout.fillWidth: true }
                                ActionButton {
                                    text: "取消"
                                    implicitHeight: 30
                                    Layout.preferredWidth: 88
                                    font.pixelSize: Theme.fontBody
                                    baseColor: Theme.border
                                    pressedColor: Theme.accentBright
                                    onClicked: {
                                        controlConfirmCheck.checked = false
                                        root.pendingControlAction = ""
                                        root.pendingControlMode = ""
                                        controlConfirmDialog.close()
                                    }
                                }
                                // 主操作按钮（P2 评审修复）：按动作语义取色——
                                // arm/disarm 后果最重取暗红（与清除任务/退出同档）；
                                // takeoff/rtl/land 是飞行中机动取橙棕（返航同档）；
                                // mode 切换低危保留主蓝。原实现全部 accentDeep 蓝，
                                // 危险确认的颜色语义分叉。
                                ActionButton {
                                    text: "确认执行"
                                    implicitHeight: 30
                                    Layout.preferredWidth: 96
                                    font.pixelSize: Theme.fontBody
                                    baseColor: root.confirmActionColor
                                    pressedColor: root.confirmActionPressedColor
                                    onClicked: {
                                        root.executeConfirmedControl()
                                        controlConfirmDialog.close()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ============ 机群侧栏（布局第三列） ============
        // 参与 RowLayout：展开 280 / 收纳 26 竖条，宽度动画期间右列逐帧
        // 让位/回填——任何状态都不叠在按钮上（浮层方案已按用户反馈否决）。
        // 全屏态整列隐藏（布局忽略不可见项，空间全额让给地图）。
        FleetPanel {
            id: fleetPanel
            Layout.fillHeight: true
            visible: !root.mapFullscreen && !root.videoFullscreen
            model: droneModel
            currentSysid: root.activeDroneSysid
            touchMode: root.touchMode
            videoUrlFor: root.fleetVideoUrl
            onSwitchRequested: root.switchToFleetVehicle(sysid)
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
            // 视口跨瓦片边界 = 重新铺瓦片：失败计数语义是"当前视野内"，
            // 此时清零重统计（否则滑出视野的失败会让角标永久停留）
            onTx0Changed: root.tileFailCount = 0
            onTy0Changed: root.tileFailCount = 0
            onNxChanged: root.tileFailCount = 0
            onNyChanged: root.tileFailCount = 0   // 原缺：竖向 resize 跨瓦片边界不重置，与横向不对称
            readonly property int  nx:   Math.ceil(width  / tileSize) + 3
            readonly property int  ny:   Math.ceil(height / tileSize) + 3

            Repeater {
                // 整数 model：不会因平移而重建
                model: tileLayer.nx * tileLayer.ny

                delegate: Image {
                    id: img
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
                    // 加载失败重试（F-修复）：Image onError 后不会自动重发，
                    // 未缓存瓦片的瞬时网络故障会一直空白到 delegate 重建。
                    // 重试 = 置空 source 再还原（强制重新请求），最多 2 次。
                    property int retryCount: 0
                    readonly property string tileUrl: !inWorld ? ""
                        : (satelliteMode
                           ? "https://webst0" + srv + ".is.autonavi.com/appmaptile?style=6&x=" + realTx + "&y=" + ty + "&z=" + mapZoom
                           : "https://webrd0"  + srv + ".is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x=" + realTx + "&y=" + ty + "&z=" + mapZoom)

                    width: tileSize; height: tileSize
                    x: tx * tileSize - tileLayer.cxPx + tileLayer.width  / 2
                    y: ty * tileSize - tileLayer.cyPx + tileLayer.height / 2

                    // URL 里绝不能含 cache-buster，否则会直接废掉 QQuickPixmapCache 的复用
                    source: tileUrl

                    asynchronous: true
                    cache: true
                    smooth: false
                    fillMode: Image.Stretch

                    onStatusChanged: {
                        if (status === Image.Error) {
                            root.tileFailCount++
                            if (retryCount < 2) {
                                retryCount++
                                retryTimer.interval = 800 * retryCount
                                retryTimer.restart()
                            }
                        } else if (status === Image.Ready) {
                            retryCount = 0
                        }
                    }
                    Timer {
                        id: retryTimer
                        repeat: false
                        onTriggered: {
                            img.source = ""
                            img.source = img.tileUrl   // 置空再还原 = 强制重新请求
                        }
                    }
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
                    // 手动拖图 = 用户要自由浏览，立即退出跟随（按钮态同步回落）
                    if (root.followVehicle) root.followVehicle = false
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
                // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
                onMapCenterLatChanged:    lineCanvas._trigger++
                onMapCenterLonChanged:    lineCanvas._trigger++
                onMapZoomChanged:         lineCanvas._trigger++
                onMissionRevisionChanged: lineCanvas._trigger++
            }
            // 飞行轨迹：飞机位置历史沿（解锁沿自动清空，VehicleState 维护）
            Connections {
                target: root.vehicle
                ignoreUnknownSignals: true
                onTrailChanged: lineCanvas._trigger++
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

                // ---- 飞行轨迹（实线橙色，与蓝色规划航线区分）----
                // 先画轨迹再画航线：航线是"计划"，视觉层级在已飞事实之上。
                var trail = (root.vehicle && root.vehicle.flightTrail)
                            ? root.vehicle.flightTrail : []
                if (trail.length > 1) {
                    ctx.strokeStyle = Theme.trackOrange
                    ctx.lineWidth = 2
                    ctx.setLineDash([])
                    ctx.beginPath()
                    for (var t = 0; t < trail.length; ++t) {
                        var tp = trail[t]
                        var tx = lngToPixelX(tp.lon, mapZoom)
                                 - lngToPixelX(mapCenterLon, mapZoom)
                                 + mapContainer.width / 2
                        var ty = latToPixelY(tp.lat, mapZoom)
                                 - latToPixelY(mapCenterLat, mapZoom)
                                 + mapContainer.height / 2
                        if (t === 0) ctx.moveTo(tx, ty); else ctx.lineTo(tx, ty)
                    }
                    ctx.stroke()
                }

                // ---- 规划航线 ----
                if (missionModel.count < 2) return
                ctx.strokeStyle = Theme.mapRoute
                ctx.lineWidth = 2
                ctx.setLineDash([])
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
                    border.color: Theme.warning
                    visible: root.selectedWaypoint === model.seq
                }
                // 标记本体。2px 白环是必需的：地图影像底色任意，
                // 没有白环的标记在亮影像或暗影像上都会糊掉。
                Rectangle {
                    anchors.centerIn: parent
                    width: 16; height: 16
                    radius: root.markerRadius(model.cmd)
                    color: Theme.markerBlue
                    border.width: 2
                    border.color: "white"
                }
                // 序号：MAVLink 的 seq 是任务项标识，必须能和上传的航线对上号
                Text {
                    anchors.centerIn: parent
                    text: model.seq
                    font.pixelSize: Theme.fontMapPin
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

                // 读屏可达（P1 评审修复）：地图标记此前是哑元素。提供语义描述
                // （序号/选中态/可拖动）；不加入 Tab 序——空间定位类交互无法
                // 用线性焦点流替代，读屏用户经航线列表页签完成同等编辑。
                Accessible.role: Accessible.Graphic
                Accessible.name: "航点 " + model.seq
                                 + (root.selectedWaypoint === model.seq ? "，已选中" : "")
                                 + "，按住可拖动调整位置"
            }
        }

        // ============ Home 标记（返航锚点）============
        // 位置来自 HOME_POSITION（C++ 映射到 root.homeLat/homeLon）。
        // 返航方向的空间锚点（roadmap S4）：绿色 H 区分航点蓝。
        // z 取 15：航点(10)之上、飞机(20)之下。
        Item {
            id: homeMarker
            visible: root.homeValid && root.activeDroneOnline
            width: 26; height: 26
            z: 15

            x: root.lngToPixelX(root.homeLon, root.mapZoom)
               - root.lngToPixelX(root.mapCenterLon, root.mapZoom)
               + mapContainer.width / 2 - width / 2
            y: root.latToPixelY(root.homeLat, root.mapZoom)
               - root.latToPixelY(root.mapCenterLat, root.mapZoom)
               + mapContainer.height / 2 - height / 2

            Rectangle {
                anchors.centerIn: parent
                width: 16; height: 16
                radius: 8
                color: Theme.success
                border.width: 2
                border.color: "white"
            }
            Text {
                anchors.centerIn: parent
                text: "H"
                font.pixelSize: Theme.fontMapPin
                font.bold: true
                color: "white"
            }
        }

        // ============ 当前飞机标记（真实遥测位置）============
        // 位置来自 GLOBAL_POSITION_INT，航向来自 VFR_HUD。
        // 标记放在航点之上，但不拦截地图拖拽；地图仍由 mapInput 负责平移和编辑。
        Item {
            id: vehicleMarker
            visible: root.vehicle
                     && root.vehicle.positionValid
                     && root.activeDroneOnline
            width: 56
            height: 56
            z: 20

            x: root.lngToPixelX(root.vehicle ? root.vehicle.lon : 0, root.mapZoom)
               - root.lngToPixelX(root.mapCenterLon, root.mapZoom)
               + mapContainer.width / 2 - width / 2
            y: root.latToPixelY(root.vehicle ? root.vehicle.lat : 0, root.mapZoom)
               - root.latToPixelY(root.mapCenterLat, root.mapZoom)
               + mapContainer.height / 2 - height / 2

            // 轻微光晕用于把飞机从复杂底图中分离出来。
            Rectangle {
                anchors.centerIn: parent
                width: 34
                height: 34
                radius: 17
                color: "transparent"
                border.width: 2
                border.color: "#FFFFFFFF"
                opacity: 0.9
            }

            // Canvas 中的箭头默认朝正北，旋转后与飞控航向一致。
            Canvas {
                id: vehicleArrow
                anchors.centerIn: parent
                width: 30
                height: 38
                rotation: root.vehicle ? root.vehicle.heading : 0
                antialiasing: true

                onPaint: {
                    var ctx = getContext("2d")
                    ctx.reset()
                    ctx.beginPath()
                    ctx.moveTo(width / 2, 2)
                    ctx.lineTo(width - 4, height - 5)
                    ctx.lineTo(width / 2, height - 12)
                    ctx.lineTo(4, height - 5)
                    ctx.closePath()
                    ctx.fillStyle = root.activeDroneColor
                    ctx.fill()
                    ctx.lineWidth = 2
                    ctx.strokeStyle = "#FFFFFFFF"
                    ctx.stroke()
                }

                Connections {
                    target: root.vehicle
                    // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
                    onNavigationChanged: vehicleArrow.requestPaint()
                }
                // 切换飞机会改变识别色（activeDroneColor），Canvas 不因绘制用到的
                // 外部属性变化而自动重绘 —— 不补这条，新机的箭头会沿用上一架的颜色。
                Connections {
                    target: root
                    onActiveDroneColorChanged: vehicleArrow.requestPaint()
                }
            }

            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.bottom
                anchors.topMargin: -2
                width: vehicleLabel.implicitWidth + 10
                height: vehicleLabel.implicitHeight + 4
                radius: 3
                // 机标标签白字白边是固定的（与地图机标识别配套），底必须
                // 固定暗玻璃——随主题翻成白玻璃会在浅色下白字不可读
                color: Theme.overlayDark
                border.width: 1
                border.color: "#FFFFFFFF"

                Text {
                    id: vehicleLabel
                    anchors.centerIn: parent
                    text: root.activeDroneLabel
                    color: "#FFFFFFFF"
                    font.pixelSize: Theme.fontCaption
                    font.bold: true
                }
            }
        }

        // 地图状态角标（左上）
        // 「航点数」是任务状态、「卫星/普通」是地图状态，两者都不属于遥测。
        // 原先放在遥测标题行里是分类错误：操作员找地图信息不该去遥测面板找。
        Rectangle {
            id: mapInfoBadge
            anchors.left: parent.left; anchors.top: parent.top; anchors.margins: Theme.spaceSM
            width: mapInfoRow.width + 16; height: mapInfoRow.height + 6
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.border
            // 编辑模式必须持续可见 —— 规范要求"持续指示运行模式"。
            // 模式是持续性状态，不能只在按下按钮的一瞬间反馈。
            // "● 编辑中"是独立元素而非拼接空格：颜色已单独走 warning，
            // 读屏时也是独立节点（拼接串会让读屏用户听到无语义的空格）。
            Row {
                id: mapInfoRow
                anchors.centerIn: parent
                spacing: 8
                Text {
                    text: "航点 " + missionModel.count
                          + (missionModel.count > 1 ? " · " + root.fmtDistance(root.missionDistanceM) : "")
                          + " · " + (satelliteMode ? "卫星" : "普通")
                    font.pixelSize: Theme.fontBody
                    color: Theme.textPrimary
                }
                Text {
                    visible: root.waypointEditMode
                    text: "● 编辑中"
                    font.pixelSize: Theme.fontBody
                    color: Theme.warning
                }
            }
        }

        // 瓦片加载失败角标（左上第二行）：失败 >0 时显示，提示可能原因与
        // 自愈入口。区分三种场景：服务端无该级别数据（海洋/无人区 z17+）、
        // 网络受限（限流/断网未缓存）、坏缓存（清缓存按钮自愈）。
        Rectangle {
            visible: root.tileFailCount > 0
            anchors.left: parent.left
            anchors.top: mapInfoBadge.bottom; anchors.topMargin: Theme.spaceSM
            anchors.leftMargin: Theme.spaceSM
            width: tileFailText.width + 16; height: tileFailText.height + 6
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.warning
            Text {
                id: tileFailText
                anchors.centerIn: parent
                text: root.tileFailCount + " 块瓦片加载失败"
                      + (mapZoom >= 17 ? "（高缩放级别部分区域服务端无数据）" : "（网络受限或未缓存）")
                font.pixelSize: Theme.fontLabel
                color: Theme.warning
            }
        }

        // 坐标叠加（左下）
        Rectangle {
            anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: Theme.spaceSM
            width: coordText.width + 16; height: coordText.height + 8
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.border
            Text { id: coordText; anchors.centerIn: parent
                text: "Lat: " + cursorLat.toFixed(6) + "  Lon: " + cursorLon.toFixed(6) + "  Zoom: " + mapZoom
                font.pixelSize: Theme.fontBody; font.family: "Consolas"; color: "white" }
        }

        // ============ 地图工具（右上竖排）============
        // 原先只有滚轮缩放、没有按钮：触控板用户、以及需要精确单步缩放时都不好用。
        // 全屏按钮并入这一列，使地图上的工具集中在一处而不是散落。
        Column {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spaceSM
            spacing: 6

            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "+"
                toolTip: "放大地图"
                onClicked: root.zoomBy(1)
            }
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "−"
                toolTip: "缩小地图"
                onClicked: root.zoomBy(-1)
            }
            // 定位/跟随飞机。无飞机或位置无效时禁用态（点了也没意义）。
            // 按下即居中一次并进入跟随；再次按下退出。拖图自动退出（见 mapInput）。
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "⌖"
                toolTip: root.followVehicle ? "跟随中 — 点击取消，拖动地图也会取消"
                                            : "定位并跟随当前飞机"
                enabled: root.vehicle && root.vehicle.positionValid
                onClicked: {
                    root.followVehicle = !root.followVehicle
                    if (root.followVehicle && root.vehicle) {
                        mapCenterLat = root.vehicle.lat
                        mapCenterLon = root.vehicle.lon
                    }
                }
            }
            // 底图切换（P-distill：自控制页迁入——地图操作归位地图工具列）
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "◉"
                toolTip: satelliteMode ? "切换到街道底图" : "切换到卫星底图"
                onClicked: satelliteMode = !satelliteMode
            }
            // 内容互换（地图 ⇄ 视频主副位，P-distill：自控制页迁入）
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "⇄"
                toolTip: contentSwapped ? "恢复默认布局（地图在左）" : "互换内容（视频在左）"
                onClicked: {
                    // 悬浮守卫（2026-10-16 视频悬浮）：悬浮/归位中先瞬时归位
                    // 右栏槽位再互换——两个换父系统串行执行，同一事件内同步
                    // 完成（无中间帧），避免悬浮面板叠在互换后的地图上。
                    if (root.videoFloating || root.videoDocking)
                        videoContainer.dockNow()
                    contentSwapped = !contentSwapped
                }
            }
            MapToolButton {
                // 全屏只在"地图位于左栏"时出现：内容互换后地图在右上角，
                // 全屏语义由视频区那个按钮承担，两个都显示会让人不知道全屏的是什么。
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                visible: !contentSwapped
                glyph: mapFullscreen ? "⊟" : "⊞"
                toolTip: mapFullscreen ? "退出地图全屏" : "地图全屏"
                onClicked: {
                    // 悬浮守卫：全屏安全条（解锁按钮所在）挂在 leftPanel 左上角，
                    // z 序在悬浮视频之下——带着悬浮面板进全屏可能盖住解锁按钮，
                    // 先瞬时归位再切换（同 dockNow 惯例，同步无中间帧）。
                    if (root.videoFloating || root.videoDocking)
                        videoContainer.dockNow()
                    mapFullscreen = !mapFullscreen
                }
            }
            // 离线包预下载入口收敛到设置页「地图」（P-distill：低频准备
            // 操作，设置页有完整说明与同款对话框入口），工具列只留高频
            // 地图操作。
        }
    }

    // ============ 图片/视频占位（动态切换父容器） ============
    // 无源折叠态（videoCollapsed，见 rightTopArea）高度仅 32px：
    // clip 防止空占位文字/HUD 溢出到地图与控制面板上，大件内容同步隐藏。
    //
    // 三个挂载点（2026-10-16 悬浮扩展）：
    //   停靠右栏 videoHost（默认） / 互换态 leftPanel / 悬浮 root.contentItem。
    // 悬浮的 z 序由 contentItem 子项声明顺序保证：本项声明在 mapContainer
    // 之后（画在地图上方）、fullscreenSafetyBar(z=30)/SettingsPage(z=60)/
    // 各 Dialog 之前（被其覆盖）——无需显式 z。悬浮态用自由 x/y + floatW/H
    // （x/y 全程命令式管理，不设绑定——拖拽与归位动画都直接写值，避免
    // 绑定被命令式写破坏）；停靠态宽高绑定 parent 尺寸随布局伸缩。
    // 悬浮态加 1px 描边 + 圆角作浮层提示（压在地图影像上需要边界，
    // 与地图工具按钮 overlay 组同一克制档，无发光无阴影）。
    Rectangle {
        id: videoContainer
        parent: (videoFloating || videoDocking) ? root.contentItem
              : contentSwapped ? leftPanel : videoHost
        width: (videoFloating || videoDocking) ? floatW : parent.width
        height: (videoFloating || videoDocking) ? floatH : parent.height
        // 停靠态恒 x=y=0（换父归位时命令式清零，见 dockNow/归位 ScriptAction）
        color: Theme.bgDeep
        clip: true
        radius: (videoFloating || videoDocking) ? 6 : 0
        border.width: (videoFloating || videoDocking) ? 1 : 0
        border.color: Theme.borderStrong

        // 悬浮几何（仅悬浮/归位动画期消费）。起拖时由 undockVideo() 按地图区
        // 比例给初值——停靠槽位只有 ~200px 高，拖出去那么小没有观察价值。
        property real floatW: 480
        property real floatH: 270

        // 拖出右栏：按画幅比给悬浮尺寸（无流回退 16:9），中心对准原停靠位。
        // 注意先读停靠几何再置 videoFloating（换父后 parent.width 语义已变）。
        function undockVideo() {
            if (videoDocking) return
            var g = mapToItem(root.contentItem, 0, 0)
            var cx = g.x + width / 2, cy = g.y + height / 2
            var w = Math.max(320, Math.min(root.width * 0.4, 640))
            var h = root.streamAspect > 0 ? w / root.streamAspect
                                          : Math.round(w * 9 / 16)
            h = Math.min(h, root.height * 0.5)
            root.videoFloating = true
            floatW = Math.round(w); floatH = Math.round(h)
            x = Math.round(cx - w / 2); y = Math.round(cy - h / 2)
            clampFloatPos()
        }
        // 钳制在窗口范围内（悬浮态 parent 是 contentItem，坐标即窗口内容区）
        function clampFloatPos() {
            x = Math.max(0, Math.min(x, root.width - width))
            y = Math.max(0, Math.min(y, root.height - height))
        }
        // 画面中心是否落在 item 边界内（松手判定/投放高亮共用）
        function centerInRect(item) {
            var c = mapToItem(root.contentItem, width / 2, height / 2)
            var r = item.mapToItem(root.contentItem, 0, 0)
            return c.x >= r.x && c.x <= r.x + item.width
                && c.y >= r.y && c.y <= r.y + item.height
        }
        // 松手判定：中心在右栏 → 回停靠动画；否则钳位保持悬浮
        function finishDrop() {
            if (centerInRect(rightPanel)) { dockBack(); return }
            clampFloatPos()
        }
        // 回停靠：240ms OutCubic（项目动效档）把 x/y/floatW/floatH 归位到
        // videoHost 几何（宽高经 floatW/H 绑定驱动，不命令式写 width/height，
        // 保住停靠态的布局绑定）。动画结束才换父清零。
        function dockBack() {
            if (videoDocking) return
            root.videoDocking = true
            root.videoDragOverDock = false
            var r = videoHost.mapToItem(root.contentItem, 0, 0)
            dockAnimX.to = r.x;              dockAnimY.to = r.y
            dockAnimW.to = videoHost.width;  dockAnimH.to = videoHost.height
            dockBackAnim.start()
        }
        // 瞬时归位（互换按钮守卫用）：悬浮/归位中先无条件回右栏槽位再互换，
        // 两个换父系统不能叠加——互换态的视频槽在左栏，悬浮面板盖在互换后
        // 的地图上没有意义。命令式清零与换父同一事件同步完成，无中间帧。
        function dockNow() {
            dockBackAnim.stop()
            root.videoDocking = false
            x = 0; y = 0
            root.videoFloating = false
        }

        SequentialAnimation {
            id: dockBackAnim
            ParallelAnimation {
                NumberAnimation { id: dockAnimX; target: videoContainer; property: "x"
                                  duration: 240; easing.type: Easing.OutCubic }
                NumberAnimation { id: dockAnimY; target: videoContainer; property: "y"
                                  duration: 240; easing.type: Easing.OutCubic }
                NumberAnimation { id: dockAnimW; target: videoContainer; property: "floatW"
                                  duration: 240; easing.type: Easing.OutCubic }
                NumberAnimation { id: dockAnimH; target: videoContainer; property: "floatH"
                                  duration: 240; easing.type: Easing.OutCubic }
            }
            ScriptAction {
                script: {
                    videoContainer.x = 0
                    videoContainer.y = 0
                    root.videoFloating = false
                    root.videoDocking = false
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
            enabled: !contentSwapped && !root.videoDocking
            cursorShape: dragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor
            property point grabOffset
            property bool dragging: false
            onPressed: { grabOffset = Qt.point(mouse.x, mouse.y) }
            onPositionChanged: {
                if (!root.videoFloating) {
                    var d = Math.abs(mouse.x - grabOffset.x)
                          + Math.abs(mouse.y - grabOffset.y)
                    if (d > (root.touchMode ? 16 : 8)) videoContainer.undockVideo()
                    return
                }
                dragging = true
                var gm = mapToItem(root.contentItem, mouse.x, mouse.y)
                videoContainer.x = Math.round(gm.x - grabOffset.x)
                videoContainer.y = Math.round(gm.y - grabOffset.y)
                videoContainer.clampFloatPos()
                root.videoDragOverDock =
                    videoContainer.centerInRect(rightPanel)
            }
            onReleased: {
                var wasDragging = dragging
                dragging = false
                root.videoDragOverDock = false
                if (root.videoFloating && wasDragging) videoContainer.finishDrop()
            }
            onCanceled: {
                dragging = false
                root.videoDragOverDock = false
                if (root.videoFloating) videoContainer.clampFloatPos()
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
                visible: source != "" }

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

            Rectangle {
                id: videoHintBox
                visible: !root.videoFullscreen && !videoStream.streaming
                width: videoHint.width + 12; height: videoHint.height + 6
                radius: 8; color: Theme.overlay
                border.width: 1; border.color: Theme.border
                Text { id: videoHint; anchors.centerIn: parent
                       text: "图传"; font.pixelSize: Theme.fontBody; color: Theme.textSoft }
            }
            Rectangle {
                id: videoStatusBox
                visible: !root.videoFullscreen
                width: videoStatusText.width + 12; height: videoStatusText.height + 6
                radius: 8; color: Theme.overlay
                border.width: 1; border.color: Theme.border
                Text { id: videoStatusText; anchors.centerIn: parent
                       text: videoStream.statusText; font.pixelSize: Theme.fontLabel
                       color: videoStream.streaming ? Theme.success : Theme.textSecondary }
                // 点状态改地址：一键直连模式下唯一改地址入口（换图传 IP 场景）
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: videoUrlDialog.open()
                }
            }
        }

        // 图传连接/断开按钮：折叠态（32px 标题条）也可用——首次点击弹
        // 地址对话框（已配 PLANMAP_VIDEO_URL 时直连），已连接时一键断开。
        Rectangle {
            id: videoConnectButton
            anchors.right: parent.right; anchors.top: parent.top; anchors.margins: Theme.spaceXS
            width: videoConnectText.width + 16; height: 24
            radius: 4; color: Theme.overlay
            // 键盘可达（C2/WCAG 2.1.1 + 2.4.7）：连接/断开图传是唯一入口按钮
            activeFocusOnTab: true
            border.width: activeFocus ? 2 : 1
            border.color: activeFocus ? Theme.accent : Theme.border
            Keys.onReturnPressed: videoConnectMouse.clicked()
            Keys.onEnterPressed: videoConnectMouse.clicked()
            Keys.onSpacePressed: videoConnectMouse.clicked()
            Accessible.role: Accessible.Button
            Accessible.name: videoStream.streaming ? "断开图传" : "连接图传"
            Accessible.onPressAction: videoConnectMouse.clicked()
            Text { id: videoConnectText; anchors.centerIn: parent
                   text: videoStream.streaming ? "断开" : "连接图传"
                   font.pixelSize: Theme.fontBody; color: "white" }
            MouseArea {
                id: videoConnectMouse
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    if (videoStream.streaming) {
                        videoStream.stop()
                    } else if (appSettings.videoLastUrl !== "") {
                        // 已有保存配置：一键重连（简化——不进对话框）。
                        // 同址记到当前飞机名下（机群面板切机自动接入）
                        videoStream.transport = appSettings.videoLastTransport
                        videoStream.start(appSettings.videoLastUrl)
                        root.saveFleetVideoUrl(root.activeDroneSysid,
                                               appSettings.videoLastUrl)
                    } else {
                        videoUrlDialog.open()
                    }
                }
            }
        }

        // 空占位文字：没有视频源时就显示。有流后 source 非空，它自动消失。
        // 折叠态高度 32px 放不下 —— 隐藏，由角标承担"这是视频区"的标识。
        // 颜色必须走 Theme.textSecondary（对 bgDeep 5.7:1）：原 #555 只有 ~2.2:1，
        // 连大字 3:1 都不到，而这段恰是新用户唯一的接入引导。
        Text { anchors.centerIn: parent
               text: videoStream.decoderAvailable
                     ? "图传区域\n点击右上角「连接图传」接入"
                     : "图传区域\n解码库未启用（third_party/ffmpeg 缺失）"
               horizontalAlignment: Text.AlignHCenter
               font.pixelSize: Theme.fontHeading; color: Theme.textSecondary
               visible: videoImage.source == "" && !rightTopArea.videoCollapsed }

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
        // videoCollapsed 恒 false（见 rightTopArea 注释），条件保留与折叠
        // 恢复方案兼容；videoFullscreen 仅在互换态可用，双条件防御性共存。
        Item {
            anchors.fill: parent
            visible: !rightTopArea.videoCollapsed
                     && (root.contentSwapped || root.videoFullscreen)

            // 顶部居中：航向
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top; anchors.topMargin: Theme.spaceSM
                width: hudHdgText.width + 16; height: hudHdgText.height + 6
                radius: 3; color: Theme.overlayDark
                Text {
                    id: hudHdgText
                    anchors.centerIn: parent
                    text: "HDG " + root.hudHeading
                    font.pixelSize: Theme.fontEmphasis; font.bold: true
                    font.family: "Consolas"; color: Theme.overlayText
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
                    text: "ALT " + root.hudAltitude + " m"
                    font.pixelSize: Theme.fontEmphasis; font.bold: true
                    font.family: "Consolas"; color: Theme.overlayText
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
                    text: "GS " + root.hudSpeed + " m/s"
                    font.pixelSize: Theme.fontEmphasis; font.bold: true
                    font.family: "Consolas"; color: Theme.overlayText
                }
            }

            // M1 垂直高度带：飞行中高度与升降方向余光可读，不切页签（roadmap M1）。
            // 高度取相对值 altRel（与任务航点高度同基准）；valid 严格三元，
            // vehicle 为 null 时必须是 false（不能把 null 短路值赋给 bool 属性）。
            // 与右下地速角标同侧但不重叠：本组件垂直居中，角标贴底。
            AltitudeTape {
                anchors.right: parent.right
                anchors.rightMargin: Theme.spaceSM
                anchors.verticalCenter: parent.verticalCenter
                width: 54
                height: Math.min(260, Math.max(140, Math.round(parent.height * 0.6)))
                valid: root.vehicle ? root.vehicle.positionValid : false
                altitude: root.vehicle && root.vehicle.positionValid ? root.vehicle.altRel : 0
                climbRate: root.vehicle && root.vehicle.navigationValid
                           ? root.vehicle.climbRate : 0
            }
        }

        // 全屏按钮（仅在左侧时显示；连接按钮占了右上角，本按钮让位其左）
        Rectangle {
            visible: contentSwapped
            anchors.right: videoConnectButton.left; anchors.top: parent.top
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
            Text { anchors.centerIn: parent; text: videoFullscreen ? "⊟" : "⊞"; font.pixelSize: Theme.fontIcon; color: "white" }
            MouseArea { id: videoFullMouse; anchors.fill: parent; onClicked: videoFullscreen = !videoFullscreen; cursorShape: Qt.PointingHandCursor }
        }
    }

    // ============ 全屏安全条（P1-1 评审修复）============
    // mapFullscreen/videoFullscreen 时右栏整体不可见（visible 门禁在
    // rightPanel 上），连带告警条、解锁按钮、关键遥测全部消失——飞行中
    // 放大看态势，恰恰丢掉安全信息，这是评审点名的 P1。
    // 本条挂到 leftPanel（全屏时地图/视频都独占 leftPanel），左上角是
    // 唯一空位：地图工具列在右上、HUD 航向窗在顶部居中、视频连接钮在
    // 右上（videoHintBox/statusBox 全屏时已隐藏让位）。承载全屏期间的
    // 最低安全集：告警状态 + 解锁状态 + 解锁/上锁按钮，全部复用右栏
    // 同一数据源与门禁链路，不做第二份逻辑。
    // 暗玻璃底 = 与地图工具/HUD 角标同一套压影像惯例（overlayDark，
    // 固定不随主题），叠在任意底图/视频画面上都可读。
    Item {
        id: fullscreenSafetyBar
        parent: leftPanel
        visible: root.mapFullscreen || root.videoFullscreen
        z: 30

        width: safetyRow.width + Theme.spaceMD * 2
        height: 36
        x: Theme.spaceSM
        y: Theme.spaceSM

        Rectangle {
            anchors.fill: parent
            radius: 8
            color: Theme.overlayDark
            border.width: 1
            border.color: alarmModel.count > 0 ? Theme.danger : Theme.overlayBorder
        }

        RowLayout {
            id: safetyRow
            anchors.left: parent.left
            anchors.leftMargin: Theme.spaceMD
            anchors.verticalCenter: parent.verticalCenter
            spacing: 10

            // 告警段：色点 + 首条告警文本 + 计数。致命告警未知悉时色点
            // 呼吸脉冲（与右栏告警条同源 fatalAlarmPulse）；点击 = 知悉 +
            // 多条时展开全屏告警浮层。此前全屏只有"告警 N 条"计数——
            // 读不到内容、无法知悉，应激盯屏时刻必须先退全屏才能处置。
            Item {
                id: fullscreenAlarmSegment
                Layout.preferredHeight: 28
                Layout.preferredWidth: fullscreenAlarmRow.width
                enabled: alarmModel.count > 0

                RowLayout {
                    id: fullscreenAlarmRow
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8

                    // 色点：致命未知悉时呼吸脉冲（局部脉冲，不盖解锁按钮）
                    Rectangle {
                        id: fullscreenAlarmDot
                        width: 10; height: 10; radius: 5
                        color: alarmModel.count > 0 ? Theme.danger : Theme.success
                        opacity: 1.0
                        SequentialAnimation on opacity {
                            running: root.fatalAlarmPulse
                            alwaysRunToEnd: true
                            loops: Animation.Infinite
                            NumberAnimation { to: 0.45; duration: 350; easing.type: Easing.InOutQuad }
                            NumberAnimation { to: 1.0; duration: 350; easing.type: Easing.InOutQuad }
                        }
                    }
                    Text {
                        // 首条告警是追加序最严重项（链路→GPS→位置→电池→姿态→飞控文本）
                        text: alarmModel.count > 0
                              ? (alarmModel.count > 1
                                 ? "告警 " + alarmModel.count + " 条 · " + alarmModel.get(0).text
                                 : "告警 · " + alarmModel.get(0).text)
                              : "系统正常"
                        textFormat: Text.PlainText
                        font.pixelSize: Theme.fontBody
                        font.bold: alarmModel.count > 0
                        color: alarmModel.count > 0 ? Theme.hudWarning : Theme.overlayForeground
                        elide: Text.ElideRight
                        Layout.maximumWidth: 380
                    }
                    // 知悉提示：致命未知悉时明示可点（与脉冲双通道）
                    Text {
                        visible: root.fatalAlarmPulse
                        text: "点击知悉"
                        font.pixelSize: Theme.fontLabel
                        color: Theme.overlayForeground
                        opacity: 0.75
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    enabled: alarmModel.count > 0
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.ackFatalAlarms()
                        if (alarmModel.count > 1) fullscreenAlarmPopup.open()
                    }
                }
            }

            // 解锁状态：色点 + 文字（心跳无效时明确"未连接"，不伪装）
            Rectangle {
                width: 10; height: 10; radius: 5
                color: root.activeDroneOnline
                       ? (root.vehicle && root.vehicle.armed ? Theme.danger : Theme.success)
                       : Theme.borderStrong
            }
            Text {
                text: root.activeDroneOnline
                      ? (root.vehicle && root.vehicle.armed ? "已解锁" : "已上锁")
                      : "未连接"
                font.pixelSize: Theme.fontBody
                color: Theme.overlayForeground
            }

            // 解锁/上锁：与右栏标题行同一门禁（controlActionEnabled）与
            // 确认链路（requestControl），全屏不降低任何安全门槛；
            // 语义色走 controlActionButtonColor 单一真相
            ActionButton {
                text: root.vehicle && root.vehicle.armed ? "上锁" : "解锁"
                implicitHeight: root.touchMode ? 44 : 28
                font.pixelSize: Theme.fontLabel
                Layout.preferredWidth: root.touchMode ? 76 : 56
                enabled: root.activeDroneOnline && root.controlActionEnabled(
                             root.vehicle && root.vehicle.armed ? "disarm" : "arm")
                baseColor: root.controlActionButtonColor(
                               root.vehicle && root.vehicle.armed ? "disarm" : "arm")
                pressedColor: root.controlActionButtonPressedColor(
                                  root.vehicle && root.vehicle.armed ? "disarm" : "arm")
                onClicked: root.requestControl(
                               root.vehicle && root.vehicle.armed ? "disarm" : "arm")
            }
        }

        // 全屏告警浮层：列出全部活跃告警（级别着色）+ 知悉动作。
        // 与右栏 alarmListPopup 同一数据源（alarmModel），但宿主挂在
        // 全屏安全条上——右栏不可见时浮层定位才有意义。
        Popup {
            id: fullscreenAlarmPopup
            y: parent.height + 6
            x: 0
            width: Math.max(parent.width, 340)
            padding: 10
            modal: false
            closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
            enter: PopupEnterTransition { }
            exit: PopupExitTransition { }

            background: Rectangle {
                color: Theme.surface
                radius: Theme.radiusControl
                border.width: 1
                border.color: Theme.alarmBorder
            }

            contentItem: ColumnLayout {
                spacing: 8

                Text {
                    text: "当前告警（" + alarmModel.count + "）"
                    font.pixelSize: Theme.fontBody
                    font.bold: true
                    color: Theme.alarmText
                }

                ColumnLayout {
                    id: fullscreenAlarmList
                    Layout.fillWidth: true
                    spacing: 6

                    Repeater {
                        model: alarmModel
                        RowLayout {
                            id: fullscreenAlarmEntry
                            // Qt 5.12 无 required property（5.15+）：model role
                            // 经上下文直接可读；text role 与 Text.text 同名，
                            // 先缓存在行级属性避免自引用绑定环
                            readonly property string entryText: text
                            readonly property string entryLevel: level
                            spacing: 8
                            Rectangle {
                                width: 8; height: 8; radius: 4
                                color: fullscreenAlarmEntry.entryLevel === "fatal" ? Theme.danger : Theme.warning
                                Layout.alignment: Qt.AlignVCenter
                            }
                            Text {
                                text: fullscreenAlarmEntry.entryText
                                textFormat: Text.PlainText
                                font.pixelSize: Theme.fontBody
                                color: Theme.textPrimary
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }
                    }
                }

                Text {
                    visible: alarmModel.count === 0
                    text: "系统正常 · 无告警"
                    font.pixelSize: Theme.fontBody
                    color: Theme.success
                }

                ActionButton {
                    visible: root.fatalAlarmPulse
                    text: "知悉致命告警"
                    implicitHeight: 30
                    Layout.fillWidth: true
                    baseColor: Theme.alarmBorder
                    pressedColor: Theme.dangerDeep
                    onClicked: root.ackFatalAlarms()
                }
            }
        }

        Accessible.role: Accessible.Graphic
        Accessible.name: "全屏安全条：" + (alarmModel.count > 0
                          ? "告警 " + alarmModel.count + " 条" : "系统正常")
                         + "，" + (root.activeDroneOnline
                         ? (root.vehicle && root.vehicle.armed ? "已解锁" : "已上锁")
                         : "未连接")
    }

    // ============ 系统设置页（QGC 风格，P4）============
    // 全窗独占覆盖层：打开时盖住地图+右栏（QGC 设置中心惯例——设置时
    // 不与业务内容争空间），返回后现场原样保留（地图中心、选中页签
    // 都是状态属性，不被设置页触碰）。z 序在全部业务内容之上；
    // Dialog/Popup 渲染在窗口 overlay 层，天然更高，不受影响。
    // store 注入 = appSettings：设置落盘与曲线/视频/主题同库同惯例，
    // 不另起第二个持久化出口（单一真相）。
    SettingsPage {
        id: settingsPage
        anchors.fill: parent
        z: 60
        store: appSettings
        currentVehicle: root.vehicle
        satelliteMode: root.satelliteMode
        uiScaleValue: root.uiScale
        // 图传预设：数据与落盘函数都归 main.qml（单一真相），设置页只做管理 UI
        videoPresets: root.videoPresets()
        saveVideoPresets: root.saveVideoPresets
        // 运行态归 main.qml：设置页只发请求（回显经上两行绑定回流）
        onSetSatelliteModeRequested: root.satelliteMode = satellite
        onRequestOfflinePack: {
            offlinePackRadiusKm = 5
            offlinePackZoomMax = Math.max(15, Math.min(18, mapZoom + 1))
            offlinePackDone = false
            offlinePackDialog.open()
        }
        onBackRequested: settingsPage.visible = false
    }

    // 机群列展开期的低频心跳档：非当前机的模式/解锁态变化不经过
    // root.vehicle 的 Connections（target 只挂当前机），1Hz 快照刷新兜底；
    // diff 守卫保证无变化不重建模型。
    Timer {
        interval: 1000
        running: fleetPanel.open
        repeat: true
        onTriggered: root.refreshTelemetryModels()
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
        // 必须排除"焦点不在航点操作面"的情况。QML 的 Shortcut 默认是
        // Qt.WindowShortcut：只要窗口有焦点就生效，而且会在焦点项之前拦截按键 ——
        // 结果是在"航线文件"对话框里输入文件名时按退格，会删掉选中的航点而不是删字符。
        // 这类冲突只有真正往文本框里打字才会暴露，静态检查与"能启动"都发现不了。
        // 排除法曾经只枚举 missionFileDialog，后来设置页的文本框里按退格
        // 又静默删航点 —— 枚举必然漏（弹层会持续增加），改为两层通用防线：
        // 1) 全窗覆盖层（设置页）显式排除；2) 其余 Popup/Dialog（含各确认框、
        // ComboBox 下拉等瞬态层）经 Overlay.overlay 统一探测，未来新增弹层不再漏。
        enabled: root.selectedWaypoint > 0
                 && !settingsPage.visible
                 && !root.anyPopupOpen()
        onActivated: root.deleteSelectedWaypoint()
    }

    // ============ 遥测字段：按行业（QGC / Mission Planner / 适航文件）共识分组 ============
    // 分两层：常驻关键项永远可见，详情项进标签页可滚动。
    // 依据：电池不是一个数（电压/电流/容量/剩余%），GPS 也不是一个数（星数/fix/HDOP），
    // HDOP 与解锁状态是"能不能飞"的判据；告警是安全关键项。
    // M3 接入 MAVLink 后只需更新 value，面板结构不用动。

    // 常驻关键 6 项 —— "飞的时候必须盯着"
    // 注意没有"航向"：航向已由罗盘承载。规范要求"最小化信息密度、避免重复数据"，
    // 仪表与数值并存会让面板变成两套重复信息，扫视反而更慢。
    // 也没有 GPS：定位质量（fix/星数/HDOP）已提升到顶部状态栏 GpsStatusBadge，
    // 飞行中余光可读，无需再把视线移到右栏。加垂直高度带时同理，
    // 届时应删掉"相对高度"这一行。
    ListModel {
        id: keyTelemetryModel
        // O4 趋势微指示：trend ∈ {1 上升, -1 下降, 0 平/无数据}，由
        // refreshTelemetryModels 写入（仅两项有现成趋势源——高度用
        // climbRate，电压用压降速率；地速趋势需要新差分管线，按需再加）。
        // 方向色与 AltitudeTape 同语义：▲ success / ▼ info；压降异常
        // 的"告警性"由顶部 BatteryBadge 橙示警承担，此处只表方向。
        ListElement { label: "相对高度"; value: "—"; unit: "m"; trend: 0 }     // GLOBAL_POSITION_INT.relative_alt
        ListElement { label: "地速";     value: "—"; unit: "m/s"; trend: 0 }   // VFR_HUD.groundspeed
        // D1（2026-10-11）：电压/剩余两行已删——顶部状态栏 BatteryBadge
        // 提升时（信息量更大：电量格/压降/无数据态）漏了这里的去重，
        // 同源同值同屏两处"表"。与 GPS 提升时的去重先例对齐。
        // 2026-10-15：原"信号"行删除——顶栏已有链路状态文字（同源重复），
        // 且该行实际写入的是 activeDroneLink 与 "%" 单位错位；信号强度
        // 判读改由仪表行 RSSI 竖条（图形+数值）承载。
        ListElement { label: "模式";     value: "—"; unit: ""; trend: 0 }      // HEARTBEAT.custom_mode
    }

    // 详情·导航（前 4 项走模型，随位置/导航消息高频刷新）。
    // 任务与 Home 相关行已改为直绑 VehicleState（见详情页"导航"节）——
    // 它们有独立的有效性标记（missionCurrentValid / navigationTargetValid /
    // homeNavigationValid），放在模型里还得手动同步有效性，直绑更不易漂移。
    ListModel {
        id: navTelemetryModel
        ListElement { label: "纬度";       value: "—"; unit: "°" }
        ListElement { label: "经度";       value: "—"; unit: "°" }
        ListElement { label: "海拔 MSL";   value: "—"; unit: "m" }
        ListElement { label: "升降速度";   value: "—"; unit: "m/s" }
    }

    // 详情·状态（HDOP / 解锁状态走模型）。飞行时间、传感器健康、EKF、
    // 链路详情有各自的独立有效性，已直绑 VehicleState，不再进模型。
    // hint = 悬停内联解释（critique 帮助项 2 分）：黑话缩写不出站可懂
    ListModel {
        id: statusTelemetryModel
        ListElement { label: "HDOP";     value: "—"; unit: ""
                      hint: "水平定位精度衰减因子：<1 优，<2 良，>5 定位质量差" }
        ListElement { label: "解锁状态"; value: "—"; unit: "" }
    }

    // 告警：低压 / 丢星 / 链路断 / 传感器异常。空 = 无告警，告警条自动隐藏。
    ListModel { id: alarmModel }

    // M3 告警时间线：alarmModel 每次刷新是全清重填（瞬时快照），
    // PreArm 序列一闪而过无法回溯。历史模型按 diff 记录"出现/恢复"事件，
    // 最新在前，上限 50 条（环形淘汰最旧）。
    ListModel { id: alarmHistoryModel }
    property var lastAlarmKeys: []      // 上次刷新时的活跃告警文本集合
    // 命令失败恢复链路（impeccable critique 9 分项）：最后执行的飞行命令
    // 快照（executeConfirmedControl 写入），状态行"重试"按钮消费；
    // _lastFlightStatusCode 供 onStateChanged 识别 Pending→Failed 边沿
    property var lastFlightCommand: null
    property int _lastFlightStatusCode: 0
    // 顶栏链路一键重启用：stop 后 listenPort 归零，记忆最后实际绑定端口
    property int _lastListenPort: 14550
    property string _lastFleetKey: ""   // 机队快照指纹（diff 守卫，见 refreshTelemetryModels）

    // 记录一条告警历史。resolved=true 表示该告警已恢复。
    function pushAlarmHistory(text, resolved) {
        alarmHistoryModel.insert(0, {
            text: resolved ? "已恢复 — " + text : text,
            time: Qt.formatDateTime(new Date(), "HH:mm:ss"),
            resolved: resolved
        })
        while (alarmHistoryModel.count > 50)
            alarmHistoryModel.remove(alarmHistoryModel.count - 1)
    }

    readonly property string alarmText: {
        var parts = []
        for (var i = 0; i < alarmModel.count; ++i)
            parts.push(alarmModel.get(i).text)
        return parts.join("   ·   ")
    }

    // ---- 致命告警知悉（P1 评审修复）----
    // 链路丢失/低电/姿态超时是后果最严重的告警，此前只有 22px 静态条，
    // 呈现预算与后果倒挂。现在致命级未"知悉"时告警条呼吸脉冲（350ms×2
    // 往复，视觉提醒不侵入——按用户决策不引入声音）；点击告警条即知悉
    // （键集合记录），同级别新告警（键不在已知悉集合）重新触发脉冲。
    // 告警恢复后键自然失效：fatalAlarmKeys 不再含它，脉冲随之停止。
    property var ackedFatalKeys: []
    property var fatalAlarmKeys: []
    readonly property bool fatalAlarmPulse: {
        var active = root.fatalAlarmKeys
        var acked = root.ackedFatalKeys
        for (var i = 0; i < active.length; ++i)
            if (acked.indexOf(active[i]) < 0) return true
        return false
    }
    function ackFatalAlarms() {
        root.ackedFatalKeys = root.fatalAlarmKeys.slice()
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
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }

        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }

        ColumnLayout {
            implicitWidth: Math.min(360, root.width - 100)
            spacing: 10

            Text { text: "航线文件"; font.pixelSize: Theme.fontHeading; font.bold: true; color: Theme.textPrimary
                   Layout.fillWidth: true }

            // 明确标出这条航线属于哪一架。每机一个任务，一旦操作员搞错对象，
            // 就会把 A 机的航线规划到 B 机上 —— 这是安全相关的信息，必须显著。
            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                Rectangle {
                    width: 10; height: 10; radius: 2
                    color: root.activeDroneColor
                    border.width: 1; border.color: Theme.markerEdge
                }
                Text {
                    text: "当前飞机 " + root.currentDroneLabel
                          + (root.activeDroneOnline ? "" : "（航线暂存于 unassigned）")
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
                    implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Math.round(12 * uiScale)
                    Layout.fillWidth: true
                    // 主操作按钮：accentDeep 底 + 白字（对比 5.9），与次要按钮拉开层级
                    baseColor: Theme.accentDeep; pressedColor: Theme.accent
                    onClicked: root.doSaveMission()
                }
                ActionButton {
                    text: "载入"
                    implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Math.round(12 * uiScale)
                    Layout.fillWidth: true
                    baseColor: Theme.border; pressedColor: Theme.accentBright
                    onClicked: root.doLoadMission(missionNameField.text)
                }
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
                    model: missionListModel
                    spacing: 2
                    delegate: Rectangle {
                        width: missionListView.width
                        // 触摸档行高 44px 热区（与航点表同规），鼠标档 22px
                        height: root.touchMode ? 44 : 22
                        radius: 2
                        // 键盘可达（C2/WCAG 2.1.1）：Tab 进入，回车/空格载入该航线
                        activeFocusOnTab: true
                        border.width: activeFocus ? 1 : 0
                        border.color: Theme.accent
                        Keys.onReturnPressed: root.doLoadMission(model.name)
                        Keys.onEnterPressed: root.doLoadMission(model.name)
                        Keys.onSpacePressed: root.doLoadMission(model.name)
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
                            onClicked: root.doLoadMission(model.name)
                        }
                    }
                }

                // 空态：放在 ListView 之后才叠在它上层
                Text {
                    anchors.centerIn: parent
                    visible: missionListModel.count === 0
                    text: "（目录下暂无航线）"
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
                text: "目录：" + missionFile.droneDir(root.currentDroneKey)
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                wrapMode: Text.WrapAnywhere
            }

            ActionButton {
                text: "关闭"
                implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Math.round(12 * uiScale)
                Layout.fillWidth: true
                baseColor: Theme.border; pressedColor: Theme.surfacePressed
                onClicked: missionFileDialog.close()
            }
        }
    }

    // ============ 图传预设（连接配置档案） ============
    // 内置默认 = 当前实际链路（树莓派 SRT/RTSP），用户可删可改。
    // videoPresetsJson 的三态语义见 appSettings 处注释。
    readonly property var videoPresetDefaults: [
        { name: "树莓派 SRT",  url: "srt://192.168.1.20:8890/stream" },
        { name: "树莓派 RTSP", url: "rtsp://192.168.1.20:8554/stream" }
    ]
    function videoPresets() {
        if (appSettings.videoPresetsJson !== "") {
            try {
                var arr = JSON.parse(appSettings.videoPresetsJson)
                if (arr !== null && typeof arr === "object" && arr.length !== undefined)
                    return arr
            } catch (e) { /* 损坏 JSON 回默认 */ }
        }
        return root.videoPresetDefaults
    }
    function saveVideoPresets(list) {
        appSettings.videoPresetsJson = JSON.stringify(list)
    }
    // ComboBox model 用 name 数组（两处下拉共用）
    function videoPresetNames() {
        var src = root.videoPresets()
        var names = []
        for (var i = 0; i < src.length; ++i) names.push(src[i].name)
        return names
    }

    // ---- 每机视频地址记忆（机群功能）----
    // 连接图传时把地址记到"当时的当前飞机"名下；机群面板点行切换时，
    // 目标机有记忆地址 → 自动接入它的流（"快速切换不同飞机的监控视图"）。
    // 没有当前飞机时连接的视频不归属任何机（仅存 videoLastUrl 全局档）。
    function fleetVideoUrl(sysid) {
        if (appSettings.fleetVideoJson === "" || sysid <= 0) return ""
        try {
            var map = JSON.parse(appSettings.fleetVideoJson)
            if (map !== null && typeof map === "object")
                return map[String(sysid)] !== undefined ? map[String(sysid)] : ""
        } catch (e) { /* 损坏 JSON 回无记忆 */ }
        return ""
    }
    function saveFleetVideoUrl(sysid, url) {
        if (sysid <= 0) return
        var map = {}
        if (appSettings.fleetVideoJson !== "") {
            try {
                var parsed = JSON.parse(appSettings.fleetVideoJson)
                if (parsed !== null && typeof parsed === "object") map = parsed
            } catch (e) { map = {} }
        }
        map[String(sysid)] = url
        appSettings.fleetVideoJson = JSON.stringify(map)
    }

    // ---- 机群面板：切换当前飞机（监控对象）----
    // 1) vehicleRegistry.setCurrentSysid 切 current —— root.vehicle、
    //    详情/曲线/控制全链路经 onCurrentChanged 随动；
    // 2) 目标机有记忆视频地址且与当前流不同 → 自动重连（同址或无记忆
    //    不动流——重复断流重连是操作员最反感的"切一下闪一下"）。
    function switchToFleetVehicle(sysid) {
        if (!vehicleRegistry.setCurrentSysid(sysid)) return
        var url = root.fleetVideoUrl(sysid)
        if (url !== "" && videoStream.sourceUrl !== url) {
            videoStream.transport =
                url.toLowerCase().indexOf("srt://") === 0 ? "srt"
                : appSettings.videoLastTransport
            videoStream.start(url)
        }
    }

    // ============ 视频连接对话框（M5 图传） ============
    // 树莓派/机载相机输出 RTSP 流（rtsp://[user:pass@]host[:554]/path），
    // 此处填地址与传输模式。也支持环境变量 PLANMAP_VIDEO_URL 预配置。
    // 顶部"快速选择"从图传预设（设置页管理）一键填充，连接仍手动点。
    Dialog {
        id: videoUrlDialog
        anchors.centerIn: parent
        modal: true
        visible: false
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }
        // 每次打开预填上次保存的配置（首次为空）
        onOpened: {
            videoUrlInput.text = appSettings.videoLastUrl
            videoTransportBox.currentIndex =
                appSettings.videoLastTransport === "udp" ? 1 : 0
            videoUrlHint.text = ""
        }
        padding: 16
        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }
        contentItem: ColumnLayout {
            implicitWidth: 380
            spacing: 10
            Text {
                text: "连接图传（RTSP / SRT）"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
                Layout.fillWidth: true
            }
            Text {
                text: "流地址支持两种协议：\n" +
                      "srt://192.168.1.20:8890/stream （抗丢包，推荐无线链路）\n" +
                      "rtsp://192.168.1.20:8554/stream （传输模式下拉选 tcp/udp）"
                font.pixelSize: Theme.fontBody
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text { text: "快速选择"; font.pixelSize: Theme.fontBody
                       color: Theme.textSecondary }
                // 图传预设（设置页管理）：选中即填充地址，连接仍手动点
                // ThemeComboBox：与设置页同一表单词汇（镜像表面一致性）
                ThemeComboBox {
                    id: videoPresetBox
                    model: root.videoPresetNames()
                    currentIndex: -1
                    implicitHeight: 30
                    Layout.preferredWidth: 200
                    // 空态引导：空模型下显示占位文案而非空白
                    displayText: videoPresetBox.count === 0
                                 ? "暂无预设（设置页可保存）"
                                 : videoPresetBox.currentText
                    onActivated: {
                        var p = root.videoPresets()[index]
                        if (!p) return
                        videoUrlInput.text = p.url
                        // srt 地址把传输模式下拉显示切到 srt 档（仅显示，
                        // transport 对 srt:// 不生效——由前缀决定）
                        if (p.url.toLowerCase().indexOf("srt://") === 0)
                            videoTransportBox.currentIndex = 2
                        videoUrlHint.text = ""
                    }
                }
                Item { Layout.fillWidth: true }
            }
            // ThemeField：与设置页同一表单词汇（镜像表面一致性）
            ThemeField {
                id: videoUrlInput
                Layout.fillWidth: true
                implicitHeight: 30
                text: videoStream.sourceUrl
                placeholderText: "srt://<主机IP>:8890/stream 或 rtsp://<主机IP>:8554/stream"
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text { text: "传输模式"; font.pixelSize: Theme.fontBody; color: Theme.textSecondary }
                // tcp 穿 NAT 稳；udp 低延迟需双向可达；srt 抗丢包（无线链路差时选它）
                ThemeComboBox {
                    id: videoTransportBox
                    model: ["tcp", "udp", "srt"]
                    currentIndex: 0
                    implicitHeight: 30
                    Layout.preferredWidth: 110
                }
                Item { Layout.fillWidth: true }
            }
            Text {
                id: videoUrlHint
                text: ""
                font.pixelSize: Theme.fontLabel; color: Theme.danger
                visible: text !== ""
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 10
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: "取消"
                    implicitHeight: 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.border
                    pressedColor: Theme.accentBright
                    onClicked: videoUrlDialog.close()
                }
                ActionButton {
                    text: "连接"
                    implicitHeight: 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Theme.fontBody
                    onClicked: {
                        const url = videoUrlInput.text.trim()
                        const lower = url.toLowerCase()
                        if (lower.indexOf("rtsp://") !== 0
                                && lower.indexOf("srt://") !== 0) {
                            videoUrlHint.text = "地址需以 rtsp:// 或 srt:// 开头"
                            return
                        }
                        videoUrlHint.text = ""
                        // transport 是 Q_PROPERTY(WRITE)：QML 只能赋值属性，
                        // 直接调 setTransportText() 会 TypeError（write 函数非 Q_INVOKABLE）
                        // 传输模式下拉仅对 rtsp:// 生效——srt:// 由地址前缀决定
                        if (lower.indexOf("rtsp://") === 0)
                            videoStream.transport = videoTransportBox.currentText
                        // 保存本次配置：下次点「连接图传」一键直连。
                        // 同地址记到当前飞机名下（机群面板切机自动接入）
                        appSettings.videoLastUrl = url
                        appSettings.videoLastTransport =
                            lower.indexOf("srt://") === 0
                                ? "srt" : videoTransportBox.currentText
                        root.saveFleetVideoUrl(root.activeDroneSysid, url)
                        videoUrlDialog.close()
                        videoStream.start(url)
                    }
                }
            }
        }
    }

    // ============ 离线包（瓦片预下载）对话框 ============
    // 把当前地图中心周边 radiusKm 范围、zoomMin..zoomMax 的瓦片
    // 预下载进磁盘缓存。完成后该区域断网可浏览（根治空白块）。
    // 下载中不关窗也能继续（最小化即可），关闭按钮只在空闲/完成后可点。
    Dialog {
        id: offlinePackDialog
        anchors.centerIn: parent
        modal: true
        visible: false
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }
        padding: 16
        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }

        ColumnLayout {
            implicitWidth: 360
            spacing: 10

            Text { text: "离线地图包"
                   font.pixelSize: Theme.fontHeading; font.bold: true; color: Theme.textPrimary
                   Layout.fillWidth: true }
            Text {
                text: "将当前地图中心周边区域预下载到本地缓存，"
                      + "完成后断网也能正常浏览。下载时长取决于区域大小与网络。"
                font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }

            // 半径
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text { text: "覆盖半径"; font.pixelSize: Math.round(12 * uiScale); color: Theme.textSecondary }
                ActionButton {
                    text: "−"; implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                    Layout.preferredWidth: 28; font.pixelSize: Math.round(12 * uiScale)
                    enabled: !tileDownloader.downloading
                             && root.offlinePackRadiusKm > 1
                    onClicked: { root.offlinePackDone = false; root.offlinePackRadiusKm-- }
                }
                Text {
                    text: root.offlinePackRadiusKm + " km"
                    font.pixelSize: Math.round(12 * uiScale); font.family: "Consolas"
                    color: Theme.textPrimary
                    Layout.preferredWidth: root.touchMode ? 76 : Math.round(56 * uiScale)
                    horizontalAlignment: Text.AlignHCenter
                }
                ActionButton {
                    text: "+"; implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                    Layout.preferredWidth: 28; font.pixelSize: Math.round(12 * uiScale)
                    enabled: !tileDownloader.downloading
                             && root.offlinePackRadiusKm < 30
                    onClicked: { root.offlinePackDone = false; root.offlinePackRadiusKm++ }
                }
                Item { Layout.fillWidth: true }
            }

            // 最大缩放级别（zoomMin 自动 = zoomMax-3）
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text { text: "细节级别"; font.pixelSize: Math.round(12 * uiScale); color: Theme.textSecondary }
                ActionButton {
                    text: "−"; implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                    Layout.preferredWidth: 28; font.pixelSize: Math.round(12 * uiScale)
                    enabled: !tileDownloader.downloading
                             && root.offlinePackZoomMax > 12
                    onClicked: { root.offlinePackDone = false; root.offlinePackZoomMax-- }
                }
                Text {
                    text: "z " + root.offlinePackZoomMin + " – " + root.offlinePackZoomMax
                    font.pixelSize: Math.round(12 * uiScale); font.family: "Consolas"
                    color: Theme.textPrimary
                    // "z 12 – 18" 9 字符 Consolas 在 1.4 档字号下需 ~90px
                    Layout.preferredWidth: Math.round(70 * uiScale)
                    horizontalAlignment: Text.AlignHCenter
                }
                ActionButton {
                    text: "+"; implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                    Layout.preferredWidth: 28; font.pixelSize: Math.round(12 * uiScale)
                    enabled: !tileDownloader.downloading
                             && root.offlinePackZoomMax < 18
                    onClicked: { root.offlinePackDone = false; root.offlinePackZoomMax++ }
                }
                Item { Layout.fillWidth: true }
            }

            // 图层选择
            RowLayout {
                Layout.fillWidth: true
                spacing: 16
                CheckBox {
                    text: "普通地图"
                    checked: root.offlinePackRoadmap
                    enabled: !tileDownloader.downloading
                    onToggled: root.offlinePackRoadmap = checked
                    contentItem: Text {
                        text: parent.text
                        font.pixelSize: Theme.fontBody; color: Theme.textPrimary
                        leftPadding: parent.indicator.width + parent.spacing
                        verticalAlignment: Text.AlignVCenter
                    }
                }
                CheckBox {
                    text: "卫星影像"
                    checked: root.offlinePackSatellite
                    enabled: !tileDownloader.downloading
                    onToggled: root.offlinePackSatellite = checked
                    contentItem: Text {
                        text: parent.text
                        font.pixelSize: Theme.fontBody; color: Theme.textPrimary
                        leftPadding: parent.indicator.width + parent.spacing
                        verticalAlignment: Text.AlignVCenter
                    }
                }
                Item { Layout.fillWidth: true }
            }

            // 预估 + 进度
            Text {
                Layout.fillWidth: true
                visible: !tileDownloader.downloading
                text: {
                    var layers = (root.offlinePackRoadmap ? 1 : 0)
                                 + (root.offlinePackSatellite ? 1 : 0)
                    if (layers === 0) return "请至少选择一个图层"
                    var n = tileDownloader.estimateCount(
                                mapCenterLat, mapCenterLon,
                                root.offlinePackZoomMin, root.offlinePackZoomMax,
                                root.offlinePackRadiusKm) * layers
                    return "预计 " + n + " 张瓦片 · 约 "
                           + Math.round(n * 0.06) + " MB"
                }
                font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ProgressBar {
                    id: offlinePackBar
                    Layout.fillWidth: true
                    visible: tileDownloader.downloading
                    from: 0; to: Math.max(1, tileDownloader.total)
                    value: tileDownloader.done
                }
                Text {
                    visible: tileDownloader.downloading
                    text: tileDownloader.done + " / " + tileDownloader.total
                          + (tileDownloader.failed > 0
                             ? "（失败 " + tileDownloader.failed + "）" : "")
                    font.pixelSize: Theme.fontLabel; font.family: "Consolas"
                    color: Theme.textPrimary
                }
                Text {
                    visible: !tileDownloader.downloading && root.offlinePackDone
                    text: tileDownloader.failed > 0
                          ? "完成，" + tileDownloader.failed + " 张失败（可重跑补齐）"
                          : "离线包已就绪 — 该区域断网可浏览"
                    font.pixelSize: Theme.fontLabel
                    color: tileDownloader.failed > 0 ? Theme.warning : Theme.success
                    Layout.fillWidth: true
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 10
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: tileDownloader.downloading ? "取消" : "关闭"
                    implicitHeight: 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.border
                    pressedColor: Theme.accentBright
                    onClicked: {
                        if (tileDownloader.downloading) tileDownloader.cancel()
                        offlinePackDialog.close()
                    }
                }
                ActionButton {
                    text: tileDownloader.downloading ? "下载中…" : "开始下载"
                    implicitHeight: 30
                    Layout.preferredWidth: 110
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.accentDeep; pressedColor: Theme.accent
                    enabled: !tileDownloader.downloading
                             && (root.offlinePackRoadmap || root.offlinePackSatellite)
                    onClicked: {
                        root.offlinePackDone = false
                        tileDownloader.start(mapCenterLat, mapCenterLon,
                                             root.offlinePackZoomMin,
                                             root.offlinePackZoomMax,
                                             root.offlinePackRadiusKm,
                                             root.offlinePackRoadmap,
                                             root.offlinePackSatellite)
                    }
                }
            }

            // 清空瓦片缓存：坏缓存（限流期被缓存的 200+错误页）在 PreferCache
            // 策略下命中即用、不重下，这是唯一的自愈入口。下载中禁用（clear 会打断
            // 进行中的缓存写入）。
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    text: "清空瓦片缓存"
                    implicitHeight: 30
                    Layout.preferredWidth: 130
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.dangerDeep; pressedColor: Theme.dangerDeepPressed
                    enabled: !tileDownloader.downloading
                    onClicked: {
                        tileDownloader.clearTileCache()
                        root.offlinePackDone = false
                    }
                }
                Text {
                    text: "修复地图局部空白（会清掉已缓存的全部瓦片）"
                    font.pixelSize: Theme.fontCaption
                    color: Theme.textSecondary
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                }
            }
        }
    }

    // 下载完成提示（隐式语法：Qt 5.12）
    Connections {
        target: tileDownloader
        onFinished: {
            if (!cancelled) root.offlinePackDone = true
        }
    }

    // ============ 退出确认对话框 ============
    // 与全项目确认弹窗统一为 Controls 2 Dialog：Escape / 点击遮罩外可关闭，
    // 打开时焦点落在「取消」（回车 = 安全侧），文字颜色走 Theme 令牌。
    // 原实现是裸 Rectangle + MouseArea 遮罩，键盘完全无法退出（WCAG 可操作性），
    // 且硬编码 "white" 绕过了 Theme。
    Dialog {
        id: exitConfirmDialog
        anchors.centerIn: parent
        modal: true
        visible: false
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }
        padding: 16
        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }
        contentItem: ColumnLayout {
            implicitWidth: 320
            spacing: 14
            Text {
                text: "确认退出程序？"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
                Layout.fillWidth: true
            }
            Text {
                text: "退出地面站将中断 MAVLink 遥测与图传连接。"
                font.pixelSize: Theme.fontBody
                color: Theme.textPrimary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 10
                Item { Layout.fillWidth: true }
                ActionButton {
                    id: exitCancelButton
                    text: "取消"
                    implicitHeight: root.touchMode ? 44 : 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Math.round(12 * uiScale)
                    baseColor: Theme.border
                    pressedColor: Theme.accentBright
                    onClicked: exitConfirmDialog.close()
                }
                // 危险侧主按钮用暗红系（与清除任务/删除航点同级惯例）。
                // 默认焦点给「取消」而不是这里 —— 回车误触的后果必须落在安全侧。
                ActionButton {
                    text: "确认退出"
                    implicitHeight: root.touchMode ? 44 : 30
                    Layout.preferredWidth: 96
                    font.pixelSize: Math.round(12 * uiScale)
                    baseColor: Theme.dangerDeep
                    pressedColor: Theme.dangerDeepPressed
                    onClicked: Qt.quit()
                }
            }
        }
        onOpened: exitCancelButton.forceActiveFocus()
    }

    // ============ 曲线序列配置弹窗（D2 交互自定义）============
    // 每条序列三态：左轴 / 右轴 / 关闭。读写目标 = root 级 chartXxxFields
    //（单一真相），改动即持久化（Qt.labs.settings）并经 fields 引用变化
    // 触发组件内重绘。
    Dialog {
        id: chartFieldConfigPopup
        anchors.centerIn: parent
        modal: true
        visible: false
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }
        padding: 16
        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }

        // 打开时自增，强制 delegate 行重估（defs 是可变数组，成员原地改
        // 不触发绑定，用版本号门控刷新）
        property int rev: 0
        function refreshFromDefs() { rev++ }

        function defsOf(group) {
            return group === "alt" ? root.chartAltFields
                 : group === "volt" ? root.chartVoltFields
                 : root.chartLinkFields
        }

        function reassign(group, defs) {
            var copy = defs.slice()
            if (group === "alt") root.chartAltFields = copy
            else if (group === "volt") root.chartVoltFields = copy
            else root.chartLinkFields = copy
            root.saveChartConfig()
        }

        // 三态切换：目标轴与当前相同 → 视为再点一次"关"防误触？不——
        // 直接设为目标态；"关闭"是显式选项。enabled 与 axis 一并写齐。
        function setAxis(group, index, axis) {
            var defs = defsOf(group)
            if (index < 0 || index >= defs.length) return
            defs[index].axis = axis
            defs[index].enabled = axis !== "off"
            reassign(group, defs)
            rev++
        }

        contentItem: ColumnLayout {
            implicitWidth: 400
            spacing: 10

            Text { text: "曲线序列配置"
                   font.pixelSize: Theme.fontHeading; font.bold: true; color: Theme.textPrimary
                   Layout.fillWidth: true }
            Text {
                text: "每条序列可选 左轴 / 右轴 / 关闭。配置自动记忆，重启恢复；"
                      + "图例色块也可直接开关序列。"
                font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                wrapMode: Text.WordWrap; Layout.fillWidth: true
            }

            Repeater {
                model: [
                    { key: "alt",  title: "相对高度 / 地速" },
                    { key: "volt", title: "电池电压 / 剩余" },
                    { key: "link", title: "链路 RSSI" }
                ]
                delegate: ColumnLayout {
                    id: cfgGroup
                    readonly property string groupKey: modelData.key
                    readonly property string groupTitle: modelData.title
                    Layout.fillWidth: true
                    spacing: 4

                    Text { text: cfgGroup.groupTitle
                           font.pixelSize: Theme.fontLabel; color: Theme.textSecondary }

                    Repeater {
                        model: chartFieldConfigPopup.defsOf(cfgGroup.groupKey).length
                        delegate: RowLayout {
                            readonly property var def: {
                                chartFieldConfigPopup.rev   // 版本门控：强制重估
                                return chartFieldConfigPopup.defsOf(cfgGroup.groupKey)[index]
                            }
                            readonly property bool off: def.enabled === false
                            readonly property bool onL: !off && def.axis === "l"
                            readonly property bool onR: !off && def.axis === "r"
                            Layout.fillWidth: true
                            spacing: 6

                            Rectangle {
                                width: 9; height: 9; radius: 2
                                color: off ? "transparent" : def.color
                                border.color: def.color
                                opacity: off ? 0.45 : 1.0
                            }
                            Text {
                                text: def.name + "（" + def.unit + "）"
                                font.pixelSize: Theme.fontBody; color: Theme.textPrimary
                                Layout.preferredWidth: 120
                                elide: Text.ElideRight
                            }
                            ActionButton {
                                text: "左轴"
                                implicitHeight: root.szTiny
                                font.pixelSize: Math.round(11 * uiScale)
                                Layout.preferredWidth: root.touchMode ? 60 : Math.round(44 * uiScale)
                                baseColor: onL ? Theme.accent : Theme.border
                                onClicked: chartFieldConfigPopup.setAxis(
                                               cfgGroup.groupKey, index, "l")
                            }
                            ActionButton {
                                text: "右轴"
                                implicitHeight: root.szTiny
                                font.pixelSize: Math.round(11 * uiScale)
                                Layout.preferredWidth: root.touchMode ? 60 : Math.round(44 * uiScale)
                                baseColor: onR ? Theme.accent : Theme.border
                                onClicked: chartFieldConfigPopup.setAxis(
                                               cfgGroup.groupKey, index, "r")
                            }
                            ActionButton {
                                text: "关闭"
                                implicitHeight: root.szTiny
                                font.pixelSize: Math.round(11 * uiScale)
                                Layout.preferredWidth: root.touchMode ? 60 : Math.round(44 * uiScale)
                                baseColor: off ? Theme.danger : Theme.border
                                onClicked: chartFieldConfigPopup.setAxis(
                                               cfgGroup.groupKey, index,
                                               off ? def.axis === "l" ? "l" : "r" : "off")
                            }
                        }
                    }
                }
            }

            ActionButton {
                text: "关闭"
                implicitHeight: root.touchMode ? 44 : 28
                Layout.fillWidth: true
                font.pixelSize: Math.round(12 * uiScale)
                baseColor: Theme.border; pressedColor: Theme.accentBright
                onClicked: chartFieldConfigPopup.close()
            }
        }
    }

    // ============ 配置存档弹窗（D3 保存与分享）============
    // 保存 = exportProfile 落 JSON 到 文档/PlanMap（发文件即分享）；
    // 导入 = 按名字选择已存档配置。名字白名单由 C++ sanitizeProfileName 收口。
    Dialog {
        id: chartProfilePopup
        anchors.centerIn: parent
        modal: true
        visible: false
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }
        padding: 16
        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }

        property var profiles: []
        function refreshList() {
            profiles = chartExporter.listProfiles()
        }

        contentItem: ColumnLayout {
            implicitWidth: 420
            spacing: 10

            Text { text: "曲线方案存档"
                   font.pixelSize: Theme.fontHeading; font.bold: true; color: Theme.textPrimary
                   Layout.fillWidth: true }
            Text {
                text: "保存当前时间窗与序列配置为命名方案；分享时把"
                      + " 文档/PlanMap 下的对应 .json 文件发给对方即可。"
                font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                wrapMode: Text.WordWrap; Layout.fillWidth: true
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                // ThemeField：统一表单词汇（含悬停边框态）
                ThemeField {
                    id: profileNameField
                    Layout.fillWidth: true
                    placeholderText: "存档名（中文/字母/数字/连字符）"
                }
                ActionButton {
                    text: "保存当前配置"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Math.round(11 * uiScale)
                    enabled: profileNameField.text.trim() !== ""
                    baseColor: Theme.accentDeep; pressedColor: Theme.accent
                    onClicked: {
                        root.exportChartProfile(profileNameField.text.trim())
                        chartProfilePopup.refreshList()
                    }
                }
            }

            // 存档列表（时间倒序，listProfiles 已排序）
            ListView {
                id: profileList
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(220,
                    Math.max(1, chartProfilePopup.profiles.length) * 34 + 6)
                clip: true
                spacing: 4
                model: chartProfilePopup.profiles
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                delegate: RowLayout {
                    width: profileList.width
                    spacing: 6
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            text: modelData.name
                            font.pixelSize: Theme.fontBody; color: Theme.textPrimary
                            elide: Text.ElideMiddle
                            Layout.fillWidth: true
                        }
                        Text {
                            text: modelData.modified
                            font.pixelSize: Theme.fontCaption; color: Theme.textSecondary
                        }
                    }
                    ActionButton {
                        text: "载入"
                        implicitHeight: root.szTiny
                        font.pixelSize: Math.round(11 * uiScale)
                        Layout.preferredWidth: root.touchMode ? 60 : Math.round(44 * uiScale)
                        baseColor: Theme.accentDeep; pressedColor: Theme.accent
                        onClicked: {
                            if (root.importChartProfile(modelData.name))
                                chartProfilePopup.close()
                        }
                    }
                    ActionButton {
                        text: "删除"
                        implicitHeight: root.szTiny
                        font.pixelSize: Math.round(11 * uiScale)
                        Layout.preferredWidth: root.touchMode ? 60 : Math.round(44 * uiScale)
                        baseColor: Theme.border
                        onClicked: {
                            chartExporter.deleteProfile(modelData.name)
                            chartProfilePopup.refreshList()
                        }
                    }
                }

                Text {
                    anchors.centerIn: parent
                    visible: chartProfilePopup.profiles.length === 0
                    text: "暂无存档 — 输入名字后点\"保存当前配置\""
                    font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                }
            }

            // 结果反馈（保存/载入/删除共用，C++ lastMessage 收口）
            Text {
                Layout.fillWidth: true
                visible: chartExporter.lastMessage !== ""
                text: chartExporter.lastMessage
                font.pixelSize: Theme.fontCaption
                color: chartExporter.lastOk ? Theme.success : Theme.danger
                elide: Text.ElideMiddle
            }

            ActionButton {
                text: "关闭"
                implicitHeight: root.touchMode ? 44 : 28
                Layout.fillWidth: true
                font.pixelSize: Math.round(12 * uiScale)
                baseColor: Theme.border; pressedColor: Theme.accentBright
                onClicked: chartProfilePopup.close()
            }
        }
    }
}
