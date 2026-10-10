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
            controlConfirmCheck.checked = false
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
        controlConfirmCheck.checked = false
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

    function refreshTelemetryModels() {
        var v = root.vehicle
        var hasPosition = v && v.positionValid
        var hasNavigation = v && v.navigationValid
        var hasHeartbeat = v && v.heartbeatValid
        var hasBattery = v && v.batteryValid
        var hasGps = v && v.gpsValid

        keyTelemetryModel.setProperty(0, "value",
                                      telemetryValue(hasPosition, v ? v.altRel : 0, 1))
        keyTelemetryModel.setProperty(1, "value",
                                      telemetryValue(hasNavigation, v ? v.groundSpeed : 0, 1))
        keyTelemetryModel.setProperty(2, "value",
                                      telemetryValue(hasBattery, v ? v.batteryVoltage : 0, 1))
        keyTelemetryModel.setProperty(3, "value",
                                      hasBattery && v.batteryRemaining >= 0
                                      ? v.batteryRemaining.toString() : "—")
        // GPS（星数/fix/HDOP）已移到顶部状态栏 GpsStatusBadge 直绑 VehicleState，
        // 不再进本模型 —— 同一数据出现两处会让操作员扫视变慢（规范：避免重复数据）。
        keyTelemetryModel.setProperty(4, "value", root.activeDroneLink)
        keyTelemetryModel.setProperty(5, "value",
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

        droneModel.clear()
        if (hasHeartbeat) {
            droneModel.append({ sysid: v.sysid, callsign: v.flightMode })
        }

        alarmModel.clear()
        if (typeof mavlinkLink !== "undefined" && mavlinkLink.linkState === 3) {
            alarmModel.append({ text: "MAVLink 链路丢失" })
        }
        if (hasHeartbeat && !hasGps) {
            alarmModel.append({ text: "GPS 数据无效或超时" })
        }
        if (hasHeartbeat && !hasPosition) {
            alarmModel.append({ text: "位置数据无效或超时" })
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
            alarmModel.append({ text: "电池剩余电量低" })
        }
        if (v && v.attitudeReceived && !v.attitudeValid) {
            alarmModel.append({ text: "姿态数据超时" })
        }
        if (v && v.lastStatustext !== "" && v.statustextSeverity <= 4) {
            alarmModel.append({ text: "飞控告警：" + v.lastStatustext })
        }
    }

    // Connections 用 Qt 5.12 的隐式 onXxx 属性语法。
    // 注意：function onXxx() 函数语法是 Qt 5.15 才加入的，5.12 下会
    // **静默失效**（不报错也不连信号）——曾因此导致航线编辑不重绘、
    // 遥测模型停更。Qt 6 迁移时需统一改为 function 语法（见迁移清单）。
    Connections {
        target: vehicleRegistry
        onCurrentChanged: {
            root.vehicle = vehicleRegistry.current
            // 曲线缓冲按飞机会话隔离：上一架的历史画在新机的图里是假趋势
            root.clearChartSamples()
            root.refreshTelemetryModels()
        }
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
        onLinkStateChanged: root.refreshTelemetryModels()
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

    // 飞行时间 → HH:MM:SS。适航报告与 QGC 惯例都是这个格式，
    // 秒数裸显（"3725 s"）读不出量级。
    function fmtHms(seconds) {
        var s = Math.max(0, Math.floor(seconds))
        var h = Math.floor(s / 3600)
        var m = Math.floor((s % 3600) / 60)
        var sec = s % 60
        var mm = (m < 10 ? "0" : "") + m
        var ss = (sec < 10 ? "0" : "") + sec
        return h > 0 ? h + ":" + mm + ":" + ss : m + ":" + ss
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

    // ---- 遥测曲线（详情区"曲线"页签）----
    // VehicleState 只保留"当前值"（单值属性 + NOTIFY），没有历史序列 ——
    // 曲线的历史缓冲只能由 UI 层采样累积。2 Hz × 600 点 = 最近 5 分钟，
    // Canvas 绘制 600 点 @2Hz 重绘开销可忽略；再长对趋势判读没有增益。
    // 无效样本存 null（图表断线显示），不伪装成 0。
    readonly property int chartCapacity: 600
    property var chartSamples: []
    property var chartSnapshot: []      // 浅拷贝引用，赋新值触发图表重绘

    function pushChartSample() {
        var v = root.vehicle
        chartSamples.push({
            alt:  v && v.positionValid   ? v.altRel : null,
            spd:  v && v.navigationValid ? v.groundSpeed : null,
            climb:v && v.navigationValid ? v.climbRate : null,
            volt: v && v.batteryValid && v.batteryVoltage > 0 ? v.batteryVoltage : null,
            rem:  v && v.batteryValid && v.batteryRemaining >= 0 ? v.batteryRemaining : null
        })
        if (chartSamples.length > chartCapacity)
            chartSamples.shift()        // 环形语义：丢最旧（600 元素 shift 开销可忽略）
        chartSnapshot = chartSamples.slice()
    }

    function clearChartSamples() {
        chartSamples = []
        chartSnapshot = []
    }

    Timer {
        id: chartTimer
        interval: 500                   // 2 Hz
        repeat: true
        // 只在曲线页可见且有数据源时采样；后台页签不积累无意义的点
        running: root.vehicle && root.vehicle.heartbeatValid
                 && detailTabs.currentIndex === 1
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
            color: Theme.surface

            // 底部一条分隔线，避免状态栏和下方内容糊在一起
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: 1
                color: Theme.border
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12; anchors.rightMargin: 12
                spacing: 14

                Text {
                    text: "UAV Mission Planner"
                    font.pixelSize: 12
                    color: Theme.textSecondary
                }

                Rectangle {
                    Layout.preferredWidth: 1
                    Layout.fillHeight: true
                    Layout.topMargin: 7; Layout.bottomMargin: 7
                    color: Theme.border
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
                        color: Theme.textPrimary
                    }
                    Text {
                        // 链路状态用"符号 + 文字"双重编码，不靠颜色单独表意
                        text: (root.activeDroneOnline ? "● " : "○ ") + root.activeDroneLink
                        font.pixelSize: 12
                        color: root.activeDroneOnline ? Theme.success : Theme.danger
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

                Item { Layout.fillWidth: true }

                Text {
                    text: "机队在线 " + droneModel.count
                    font.pixelSize: 12
                    color: Theme.textSecondary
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
                color: Theme.bgDeep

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
                        radius: 8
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
                            color: alarmModel.count > 0 ? Theme.danger : Theme.success
                        }

                        // 文字本身也带语义（"系统正常" / 告警内容），不靠颜色单独表意
                        Text {
                            anchors.fill: parent
                            anchors.leftMargin: 12; anchors.rightMargin: 8
                            verticalAlignment: Text.AlignVCenter
                            text: alarmModel.count > 0 ? root.alarmText : "系统正常 · 无告警"
                            font.pixelSize: 12
                            color: alarmModel.count > 0 ? "#FCA5A5" : Theme.success
                            elide: Text.ElideRight
                        }
                    }

                    // ================= 常驻关键遥测 =================
                    // 这 6 项是"飞的时候必须盯着的"，不吃滚动、永远可见。
                    // GPS 已移到顶部状态栏徽章；详情项放下面的标签页里，
                    // 平铺一定放不下。
                    RowLayout {
                        Layout.fillWidth: true
                        Text { text: "遥测"; font.pixelSize: 13; font.bold: true; color: Theme.textSecondary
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
                            baseColor: Theme.border; pressedColor: "#8c3b3b"
                            onClicked: showExitDialog = true
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12

                        // 姿态仪由当前飞机的 ATTITUDE 消息驱动。无效姿态不是
                        // "水平飞行"，遮罩交给组件的 valid 状态呈现。
                        AttitudeIndicator {
                            Layout.preferredWidth: root.gaugeSize
                            Layout.preferredHeight: root.gaugeSize
                            Layout.alignment: Qt.AlignTop
                            valid: root.vehicle ? root.vehicle.attitudeValid : false
                            pitch: root.vehicle && root.vehicle.attitudeValid ? root.vehicle.pitch : 0
                            roll: root.vehicle && root.vehicle.attitudeValid ? root.vehicle.roll : 0
                        }

                        // 航向罗盘：额外承载"返航方位"和"下一航点方位"两个标记 ——
                        // 这两个"该往哪转"的信息纯数字面板给不了，而操作上最有用。
                        // homeBearing / waypointBearing 用绝对方位角，-1 = 无数据。
                        CompassGauge {
                            Layout.preferredWidth: root.gaugeSize
                            Layout.preferredHeight: root.gaugeSize
                            Layout.alignment: Qt.AlignTop
                            valid: root.vehicle ? root.vehicle.navigationValid : false
                            heading: root.vehicle && root.vehicle.navigationValid ? root.vehicle.heading : 0
                            homeBearing: root.vehicle && root.vehicle.homeNavigationValid
                                         ? root.vehicle.homeBearing : -1
                            waypointBearing: root.vehicle && root.vehicle.navigationTargetValid
                                             ? root.vehicle.targetBearing : -1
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
                                    Text { text: model.label; font.pixelSize: 12; color: Theme.textSecondary
                                           Layout.preferredWidth: 52 }
                                    Text { text: model.value; font.pixelSize: 12; color: Theme.textPrimary
                                           font.family: "Consolas"
                                           Layout.fillWidth: true; elide: Text.ElideRight }
                                    Text { text: model.unit; font.pixelSize: 11; color: Theme.textSecondary
                                           Layout.preferredWidth: 32 }
                                }
                            }
                        }
                    }

                    // ================= 详情 / 机队（标签页）=================
                    // 让每页独占剩余空间，而不是把 14 项详情和机队列表一起挤在竖排里。
                    // 也留出日后加「日志」「参数」页的位置。
                    // 分段式页签（segmented control）：选中页签用整块药丸高亮，
                    // 不再用底部下划线 —— 药丸的命中区域感更强，页签间的边界
                    // 由容器凹槽表达，是现代桌面/移动端通用控件形态。
                    TabBar {
                        id: detailTabs
                        Layout.fillWidth: true
                        background: Rectangle {
                            radius: 9
                            color: Theme.bgDeep
                            border.width: 1
                            border.color: Theme.border
                        }

                        TabButton {
                            id: tabDetail
                            text: "详情"
                            // 不再写死宽度：标签数会变（加"航线"后是三个），
                            // 写死宽度在窄窗口下会溢出且看不出来。改用内容宽度 + 内边距自适应。
                            horizontalPadding: 12
                            contentItem: Text {
                                text: tabDetail.text; font.pixelSize: 12
                                color: tabDetail.checked ? Theme.textPrimary : Theme.textSecondary
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                radius: 7
                                color: tabDetail.checked ? Theme.surfaceRaised : "transparent"
                                Behavior on color { ColorAnimation { duration: 90 } }
                            }
                        }
                        TabButton {
                            id: tabChart
                            text: "曲线"
                            horizontalPadding: 12
                            contentItem: Text {
                                text: tabChart.text; font.pixelSize: 12
                                color: tabChart.checked ? Theme.textPrimary : Theme.textSecondary
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                radius: 7
                                color: tabChart.checked ? Theme.surfaceRaised : "transparent"
                                Behavior on color { ColorAnimation { duration: 90 } }
                            }
                        }
                        TabButton {
                            id: tabFleet
                            text: "机队 " + droneModel.count
                            horizontalPadding: 12
                            contentItem: Text {
                                text: tabFleet.text; font.pixelSize: 12
                                color: tabFleet.checked ? Theme.textPrimary : Theme.textSecondary
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                radius: 7
                                color: tabFleet.checked ? Theme.surfaceRaised : "transparent"
                                Behavior on color { ColorAnimation { duration: 90 } }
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
                                color: tabRoute.checked ? Theme.textPrimary : Theme.textSecondary
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                radius: 7
                                color: tabRoute.checked ? Theme.surfaceRaised : "transparent"
                                Behavior on color { ColorAnimation { duration: 90 } }
                            }
                        }
                        // 控制页：飞控命令与辅助操作独占一页。
                        // 原先这些控件直接排在详情下方，把导航/健康/电池详情挤到
                        // 视口外还互相争抢高度；收进页签后详情区可以安心滚动，
                        // 控制逻辑（requestControl/SITL 门禁/确认框）一行不动。
                        TabButton {
                            id: tabControl
                            text: "控制"
                            horizontalPadding: 12
                            contentItem: Text {
                                text: tabControl.text; font.pixelSize: 12
                                color: tabControl.checked ? Theme.textPrimary : Theme.textSecondary
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                radius: 7
                                color: tabControl.checked ? Theme.surfaceRaised : "transparent"
                                Behavior on color { ColorAnimation { duration: 90 } }
                            }
                        }
                        // 参数页：飞控参数的读取 / 过滤 / 写入。
                        // 读取走 bulk 协议（PARAM_REQUEST_LIST + 静默判完成），
                        // 写入先读类型再 SET —— 这套流程在 ParameterControl 里闭环。
                        TabButton {
                            id: tabParam
                            text: "参数"
                            horizontalPadding: 12
                            contentItem: Text {
                                text: tabParam.text; font.pixelSize: 12
                                color: tabParam.checked ? Theme.textPrimary : Theme.textSecondary
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                radius: 7
                                color: tabParam.checked ? Theme.surfaceRaised : "transparent"
                                Behavior on color { ColorAnimation { duration: 90 } }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: Theme.radiusCard
                        color: Theme.surface
                        border.color: Theme.border; border.width: 1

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
                                    // 前四行随位置/导航消息高频刷新（走模型）；
                                    // 任务与 Home 行是 Phase 1 新增的独立有效性标记，
                                    // 直接绑定 VehicleState —— 值与有效性同源，不会出现
                                    // "数值刷新了、有效性忘更新"的两处状态漂移。
                                    Text { text: "导航"; font.pixelSize: 12; font.bold: true; color: Theme.textSecondary
                                           Layout.fillWidth: true }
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

                                    // ---------- 动力 ----------
                                    // 每块电池一组，直接吃 VehicleState.batteries（按 id 升序，
                                    // stale 项已由 C++ 剔除）。多电池 = 多条 BATTERY_STATUS 流，
                                    // 加电池不需要改 UI。
                                    Text { text: "动力"; font.pixelSize: 12; font.bold: true; color: Theme.textSecondary
                                           Layout.topMargin: 6; Layout.fillWidth: true }
                                    Repeater {
                                        model: root.vehicle ? root.vehicle.batteries : []
                                        delegate: ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 3

                                            // 只有一块电池时不显示编号，避免多余标题
                                            Text {
                                                visible: root.vehicle && root.vehicle.batteries.length > 1
                                                text: "电池 " + (index + 1) + "（id " + modelData.id + "）"
                                                font.pixelSize: 11; color: Theme.textSecondary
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

                                    // ---------- 状态 ----------
                                    // HDOP 是"能不能飞"的判据之一：eph 哨兵（无估计值）必须
                                    // 显示 "—" 而不是 0。飞行时间/传感器/EKF/链路同段直绑。
                                    Text { text: "状态"; font.pixelSize: 12; font.bold: true; color: Theme.textSecondary
                                           Layout.topMargin: 6; Layout.fillWidth: true }
                                    Repeater {
                                        model: statusTelemetryModel
                                        delegate: TelemetryRow {
                                            Layout.fillWidth: true
                                            label: model.label; value: model.value; unit: model.unit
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
                                        value: root.vehicle && root.vehicle.flightTimeValid
                                               ? (root.vehicle.flightTimeSource === "flight_information"
                                                  ? "飞控上报" : "地面站计时") : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "EKF"
                                        value: root.vehicle && root.vehicle.ekfStatusValid
                                               ? "正常 (0x" + ("0000" + root.vehicle.ekfStatusFlags.toString(16)).slice(-4) + ")"
                                               : "—"
                                    }

                                    // ---------- 传感器健康 ----------
                                    // 六项固定顺序由 C++ 提供（陀螺仪/加速度计/罗盘/气压计/GPS/RC接收机），
                                    // SYS_STATUS 超时后 C++ 会把全部项置为"未知"。
                                    Text { text: "传感器健康"; font.pixelSize: 12; font.bold: true; color: Theme.textSecondary
                                           Layout.topMargin: 6; Layout.fillWidth: true }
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
                                            Text { text: modelData.name; font.pixelSize: 12; color: Theme.textSecondary
                                                   Layout.preferredWidth: 52 }
                                            Text { text: modelData.status; font.pixelSize: 12
                                                   font.family: "Consolas"
                                                   color: modelData.status === "正常" ? Theme.success
                                                          : (modelData.status === "故障" ? Theme.danger : Theme.textSoft)
                                                   Layout.fillWidth: true }
                                        }
                                    }

                                    // ---------- 链路详情 ----------
                                    // RSSI 等来自 RADIO_STATUS。数传未上报（很多链路不发这条消息）
                                    // 时明确说"无无线电数据"，不能拿 0% 冒充读数。
                                    Text { text: "链路详情"; font.pixelSize: 12; font.bold: true; color: Theme.textSecondary
                                           Layout.topMargin: 6; Layout.fillWidth: true }
                                    Text {
                                        visible: !(root.vehicle && root.vehicle.radioStatusValid)
                                        text: "无无线电数据"
                                        font.pixelSize: 11; color: Theme.textSecondary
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
                                                           value: root.vehicle.radioRssi + " %" }
                                            TelemetryRow { Layout.fillWidth: true
                                                           label: "远端 RSSI"
                                                           value: root.vehicle.radioRemoteRssi >= 0
                                                                  ? root.vehicle.radioRemoteRssi + " %" : "—" }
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

                            // ---- 曲线页：遥测趋势图 ----
                            // 数据流：chartTimer(2Hz) 采样 VehicleState 当前值 →
                            // chartSamples 环形缓冲 → chartSnapshot 浅拷贝触发重绘。
                            // 两图双轴：高度(m)/地速(m·s⁻¹) 与 电压(V)/剩余(%)，
                            // 量纲相近的序列同轴会互相压扁，必须分轴。
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: 6

                                RowLayout {
                                    Layout.fillWidth: true
                                    Text {
                                        text: root.vehicle
                                              ? (root.chartSnapshot.length
                                                 ? "最近 " + (root.chartSnapshot.length / 2 / 60).toFixed(1) + " 分钟 · 2 Hz"
                                                 : "采样中 — 曲线随时间积累")
                                              : "未连接 — 连接飞机后开始记录"
                                        font.pixelSize: 11; color: Theme.textSecondary
                                        Layout.fillWidth: true; elide: Text.ElideRight
                                    }
                                    ActionButton {
                                        text: "清空"
                                        implicitHeight: 22
                                        font.pixelSize: 11
                                        Layout.preferredWidth: 48
                                        baseColor: Theme.border; pressedColor: Theme.accentDeep
                                        onClicked: root.clearChartSamples()
                                    }
                                }

                                TelemetryChart {
                                    id: flightChart
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    samples: root.chartSnapshot
                                    windowLabel: "相对高度 / 地速"
                                    fields: [
                                        { key: "alt",  name: "高度", color: "#38BDF8", unit: "m",   axis: "l" },
                                        { key: "spd",  name: "地速", color: "#FBBF24", unit: "m/s", axis: "r" },
                                        { key: "climb",name: "升降", color: "#34D399", unit: "m/s", axis: "r" }
                                    ]
                                    Component.onCompleted: refresh()
                                    onSamplesChanged: refresh()
                                }

                                TelemetryChart {
                                    id: batteryChart
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    samples: root.chartSnapshot
                                    windowLabel: "电池电压 / 剩余电量"
                                    fields: [
                                        { key: "volt", name: "电压", color: "#F87171", unit: "V", axis: "l" },
                                        { key: "rem",  name: "剩余", color: "#34D399", unit: "%", axis: "r" }
                                    ]
                                    Component.onCompleted: refresh()
                                    onSamplesChanged: refresh()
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
                                        font.pixelSize: 12; color: Theme.textSoft
                                    }
                                }
                                // 空态提示：必须放在 ListView 之后才叠在它上层
                                Text {
                                    anchors.centerIn: parent
                                    visible: droneModel.count === 0
                                    text: "未连接 — MAVLink 于 M3 接入"
                                    font.pixelSize: 11; color: Theme.textSecondary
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
                                        font.pixelSize: 11; color: Theme.textSecondary
                                        Layout.fillWidth: true; elide: Text.ElideRight
                                    }
                                    // 上传任务：把本地编辑的航线经 MAVLink Mission Protocol
                                    // 写进飞控。上传后需手动切 AUTO 模式才开始按航线飞行
                                    // （不上传/不切模式，飞控根本不知道这条航线的存在）。
                                    ActionButton {
                                        text: missionControl.busy ? "上传中…" : "上传任务"
                                        implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 74
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        enabled: missionControl.canUpload && missionModel.count > 0
                                        onClicked: missionControl.uploadMission(
                                                       root.missionToVariantList())
                                    }
                                    ActionButton {
                                        id: downloadMissionButton
                                        text: missionControl.busy ? "传输中…" : "从飞控下载"
                                        implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 74
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        enabled: missionControl.canDownload
                                        onClicked: missionControl.downloadMission()
                                    }
                                    ActionButton {
                                        id: clearMissionButton
                                        text: "清除飞控任务"
                                        implicitHeight: 20; font.pixelSize: 11
                                        // 6 个汉字内容（66px）+ 16px 内边距，74 放不下会截字
                                        Layout.preferredWidth: 86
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
                                                font.pixelSize: 14; font.bold: true
                                                color: Theme.textPrimary
                                                Layout.fillWidth: true
                                            }
                                            Text {
                                                text: "将清除飞控内存中的任务航线（本地航线草稿不受影响）。\n该操作不可撤销，确定继续吗？"
                                                font.pixelSize: 12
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
                                                    font.pixelSize: 12
                                                    baseColor: Theme.border
                                                    pressedColor: Theme.accentBright
                                                    onClicked: clearMissionConfirmDialog.close()
                                                }
                                                // 危险操作主按钮用暗红系，与中性的"取消"拉开层级
                                                ActionButton {
                                                    text: "清除"
                                                    implicitHeight: 30
                                                    Layout.preferredWidth: 88
                                                    font.pixelSize: 12
                                                    baseColor: "#7F1D1D"
                                                    pressedColor: "#A1263A"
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
                                        implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 74
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: {
                                            root.reloadMissionList()
                                            missionFileDialog.open()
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
                                    font.pixelSize: 11
                                    color: missionControl.uploadState === 3 ? "#FF8A80"
                                           : (missionControl.uploadState === 2
                                              ? "#8BBF8E" : "#FFD54F")
                                    elide: Text.ElideRight
                                }
                        Text {
                            visible: missionControl.downloadState !== 0
                            text: missionControl.downloadState === 1
                                  ? "下载中 " + missionControl.progressReceived + " / " + missionControl.downloadTotal
                                  : missionControl.statusText
                            color: missionControl.downloadState === 3 ? "#FF8A80" : "#E0E0E0"
                        }
                        // 命令类操作（清除任务 / 设置当前航点）的状态反馈。
                        // 之前 commandState 没有任何显示位置，操作后用户看不到
                        // "已请求从第 N 项继续"或失败原因。
                        Text {
                            visible: missionControl.commandState !== 0
                            text: missionControl.statusText
                            font.pixelSize: 11
                            color: missionControl.commandState === 3 ? "#FF8A80"
                                   : (missionControl.commandState === 2
                                      ? "#8BBF8E" : "#FFD54F")
                            elide: Text.ElideRight
                            Layout.fillWidth: true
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
                                               ? Theme.selection : "transparent"

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 4; anchors.rightMargin: 4
                                            spacing: 8

                                            Text { text: model.seq
                                                   font.pixelSize: 11; font.family: "Consolas"
                                                   color: Theme.textSecondary; Layout.preferredWidth: 20 }
                                            Text { text: root.cmdLabel(model.cmd)
                                                   font.pixelSize: 11; color: Theme.textPrimary
                                                   Layout.preferredWidth: 36 }
                                            Text { text: Number(model.alt).toFixed(0) + " m"
                                                   font.pixelSize: 11; font.family: "Consolas"
                                                   color: Theme.textPrimary; Layout.preferredWidth: 54 }
                                            Text { text: root.legDistanceText(index)
                                                   font.pixelSize: 11; font.family: "Consolas"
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
                                        font.pixelSize: 11; color: Theme.textSecondary
                                    }
                                }

                                // 选中航点的属性编辑。未选中时整块隐藏 ——
                                // 规范要求避免无关信息占据注意力。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    visible: root.selectedWaypoint > 0

                                    Text { text: "航点 " + root.selectedWaypoint
                                           font.pixelSize: 11; color: Theme.textSecondary }
                                    Item { Layout.fillWidth: true }

                                    // 命令类型用按钮而非下拉框：只有五项，全展开比"点开再选"
                                    // 少一次操作，而且当前类型始终可见（下拉框收起时看不到当前值）。
                                    // 宽度 40 与删除/步进按钮一致：36px 减 16px 内边距只剩
                                    // 20px 内容区，两个汉字约需 22px，会被 elide 截成单字。
                                    Repeater {
                                        model: root.cmdTable
                                        delegate: ActionButton {
                                            text: modelData.label
                                            implicitHeight: 20
                                            font.pixelSize: 11
                                            Layout.preferredWidth: 40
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
                                           font.pixelSize: 11; color: Theme.textSecondary }
                                    ActionButton {
                                        text: "−50"; implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 40
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: root.stepSelectedAlt(-50)
                                    }
                                    ActionButton {
                                        text: "−10"; implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 40
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: root.stepSelectedAlt(-10)
                                    }
                                    Text {
                                        text: root.selectedAlt.toFixed(0) + " m"
                                        font.pixelSize: 12; font.family: "Consolas"
                                        color: Theme.textPrimary
                                        Layout.preferredWidth: 56
                                        horizontalAlignment: Text.AlignHCenter
                                    }
                                    ActionButton {
                                        text: "+10"; implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 40
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        onClicked: root.stepSelectedAlt(10)
                                    }
                                    ActionButton {
                                        text: "+50"; implicitHeight: 20; font.pixelSize: 11
                                        Layout.preferredWidth: 40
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
                                        implicitHeight: 20; font.pixelSize: 11
                                        // 6 汉字（66px）+ 16px 内边距
                                        Layout.preferredWidth: 88
                                        baseColor: Theme.border; pressedColor: Theme.accentBright
                                        enabled: missionControl.canDownload && !missionControl.busy
                                        onClicked: setCurrentItemConfirmDialog.open()
                                    }
                                    Text {
                                        text: "让飞控跳转到航点 " + root.selectedWaypoint
                                              + " 并从那里继续执行任务"
                                        font.pixelSize: 10
                                        color: Theme.textSecondary
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                }

                                Dialog {
                                    id: setCurrentItemConfirmDialog
                                    modal: true
                                    visible: false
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
                                            font.pixelSize: 14; font.bold: true
                                            color: Theme.textPrimary
                                            Layout.fillWidth: true
                                        }
                                        Text {
                                            text: "飞行中的飞机将中止当前航段，直接飞向航点 "
                                                  + root.selectedWaypoint + " 并继续执行后续任务。\n"
                                                  + "请确认飞机位置适合切换航线。"
                                            font.pixelSize: 12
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
                                                font.pixelSize: 12
                                                baseColor: Theme.border
                                                pressedColor: Theme.accentBright
                                                onClicked: setCurrentItemConfirmDialog.close()
                                            }
                                            // 主操作按钮：accentDeep 底（与控制确认同级惯例）
                                            ActionButton {
                                                text: "继续"
                                                implicitHeight: 30
                                                Layout.preferredWidth: 88
                                                font.pixelSize: 12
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

                                    // ================= P0 飞行控制 =================
                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: controlGroup.implicitHeight + 16
                                        radius: Theme.radiusCard
                                        color: Theme.surfaceRaised
                                        border.width: 1
                                        border.color: flightControl.canControl ? "#3E5C7E" : Theme.border

                                        ColumnLayout {
                                            id: controlGroup
                                            anchors { left: parent.left; right: parent.right; top: parent.top }
                                            anchors.margins: 8
                                            spacing: 6

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Text {
                                                    text: "飞行控制"
                                                    font.pixelSize: 13
                                                    font.bold: true
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                }
                                                Text {
                                                    text: flightControl.enabled
                                                          ? "SITL 专用，不自动识别飞控"
                                                          : "控制已关闭"
                                                    font.pixelSize: 10
                                                    color: flightControl.enabled ? Theme.warning : Theme.danger
                                                }
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6
                                                Text {
                                                    text: "当前模式：" + (root.vehicle && root.vehicle.heartbeatValid
                                                                          ? root.vehicle.flightMode : "—")
                                                    font.pixelSize: 11
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    text: "目标模式"
                                                    font.pixelSize: 11
                                                    color: Theme.textSecondary
                                                }
                                                ComboBox {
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
                                                    implicitHeight: 28
                                                    enabled: root.controlActionEnabled("mode")
                                                    onActivated: root.requestControl("mode", currentText)
                                                }
                                                ActionButton {
                                                    text: flightControl.busy ? "处理中" : "清除状态"
                                                    implicitHeight: 28
                                                    font.pixelSize: 11
                                                    Layout.preferredWidth: 76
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
                                                    font.pixelSize: 11
                                                    color: Theme.textSecondary
                                                }
                                                ActionButton {
                                                    text: "−"
                                                    implicitHeight: 28
                                                    font.pixelSize: 14
                                                    Layout.preferredWidth: 32
                                                    baseColor: Theme.border
                                                    pressedColor: Theme.accentBright
                                                    onClicked: root.controlTakeoffAltitude =
                                                               Math.max(1, root.controlTakeoffAltitude - 1)
                                                }
                                                Text {
                                                    text: root.controlTakeoffAltitude.toFixed(0) + " m"
                                                    font.pixelSize: 12
                                                    font.family: "Consolas"
                                                    color: Theme.textPrimary
                                                    horizontalAlignment: Text.AlignHCenter
                                                    Layout.preferredWidth: 52
                                                }
                                                ActionButton {
                                                    text: "+"
                                                    implicitHeight: 28
                                                    font.pixelSize: 14
                                                    Layout.preferredWidth: 32
                                                    baseColor: Theme.border
                                                    pressedColor: Theme.accentBright
                                                    onClicked: root.controlTakeoffAltitude =
                                                               Math.min(100, root.controlTakeoffAltitude + 1)
                                                }
                                                CheckBox {
                                                    id: controlConfirmCheck
                                                    text: "我确认这是 SITL 仿真"
                                                    font.pixelSize: 10
                                                    enabled: flightControl.enabled
                                                    Layout.fillWidth: true
                                                }
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6
                                                ActionButton {
                                                    text: root.vehicle && root.vehicle.armed ? "上锁" : "解锁"
                                                    implicitHeight: 32
                                                    font.pixelSize: 11
                                                    Layout.fillWidth: true
                                                    enabled: root.controlActionEnabled(
                                                                 root.vehicle && root.vehicle.armed
                                                                 ? "disarm" : "arm")
                                                    baseColor: "#2E7D32"
                                                    pressedColor: "#66BB6A"
                                                    onClicked: root.requestControl(
                                                                   root.vehicle && root.vehicle.armed
                                                                   ? "disarm" : "arm")
                                                }
                                                ActionButton {
                                                    text: "起飞"
                                                    implicitHeight: 32
                                                    font.pixelSize: 11
                                                    Layout.fillWidth: true
                                                    enabled: root.controlActionEnabled("takeoff")
                                                    baseColor: "#8A6D1D"
                                                    pressedColor: "#C5A43A"
                                                    onClicked: root.requestControl("takeoff")
                                                }
                                                ActionButton {
                                                    text: "返航"
                                                    implicitHeight: 32
                                                    font.pixelSize: 11
                                                    Layout.fillWidth: true
                                                    enabled: root.controlActionEnabled("rtl")
                                                    baseColor: "#7A4A1D"
                                                    pressedColor: "#C47F3A"
                                                    onClicked: root.requestControl("rtl")
                                                }
                                                ActionButton {
                                                    text: "降落"
                                                    implicitHeight: 32
                                                    font.pixelSize: 11
                                                    Layout.fillWidth: true
                                                    enabled: root.controlActionEnabled("land")
                                                    baseColor: "#7A2E2E"
                                                    pressedColor: "#C94D4D"
                                                    onClicked: root.requestControl("land")
                                                }
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                text: flightControl.statusText
                                                font.pixelSize: 11
                                                color: flightControl.statusCode === 3
                                                       ? Theme.danger
                                                       : (flightControl.statusCode === 2
                                                          ? Theme.success : Theme.textSoft)
                                                wrapMode: Text.WordWrap
                                                elide: Text.ElideRight
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                visible: root.vehicle && root.vehicle.lastStatustext !== ""
                                                text: "飞控：" + (root.vehicle ? root.vehicle.lastStatustext : "")
                                                font.pixelSize: 10
                                                color: Theme.warning
                                                elide: Text.ElideRight
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                visible: root.controlGateSummary() !== ""
                                                text: "操作受限：" + root.controlGateSummary()
                                                font.pixelSize: 10
                                                color: "#FFB3B3"
                                                wrapMode: Text.WordWrap
                                            }
                                        }
                                    }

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
                                                 ? "#3E5C7E" : Theme.border

                                    ColumnLayout {
                                        id: paramHeaderCol
                                        anchors { left: parent.left; right: parent.right; top: parent.top }
                                        anchors.margins: 8
                                        spacing: 6

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Text {
                                                text: "飞控参数"
                                                font.pixelSize: 13; font.bold: true
                                                color: Theme.textSecondary
                                                Layout.fillWidth: true
                                            }
                                            Text {
                                                text: parameterControl.paramCount > 0
                                                      ? "已缓存 " + parameterControl.paramCount + " 项"
                                                      : ""
                                                font.pixelSize: 10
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
                                                Layout.fillWidth: true
                                                enabled: parameterControl.canControl
                                                onClicked: parameterControl.requestAll()
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            Text { text: "过滤"; font.pixelSize: 12; color: Theme.textSecondary }
                                            TextField {
                                                id: paramFilterField
                                                Layout.fillWidth: true
                                                placeholderText: "按名称过滤（大小写不敏感）"
                                                color: Theme.textPrimary
                                                font.pixelSize: 12
                                                selectByMouse: true
                                                background: Rectangle {
                                                    color: "#1f2433"; radius: 4
                                                    border.width: 1; border.color: Theme.border
                                                }
                                                onTextChanged: paramPage.refreshParams()
                                            }
                                        }

                                        // 状态行：传输中 / 完成文案（失败红字）
                                        Text {
                                            visible: parameterControl.bulkState !== 0
                                                     || parameterControl.singleState !== 0
                                            text: parameterControl.statusText
                                            font.pixelSize: 11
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
                                        anchors.fill: parent; anchors.margins: 8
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
                                            color: Theme.textSecondary; font.pixelSize: 12
                                        }

                                        delegate: RowLayout {
                                            width: paramListView.width
                                            spacing: 6

                                            Text {
                                                text: modelData.name
                                                font.pixelSize: 12
                                                color: Theme.textPrimary
                                                Layout.preferredWidth: paramListView.width * 0.38
                                                elide: Text.ElideMiddle
                                            }
                                            Text {
                                                text: paramPage.paramNameTypeLabel(modelData.type)
                                                font.pixelSize: 10
                                                color: Theme.textSecondary
                                            }
                                            TextField {
                                                id: paramValueField
                                                Layout.fillWidth: true
                                                implicitHeight: 24
                                                text: modelData.value
                                                color: Theme.textPrimary
                                                font.pixelSize: 12
                                                selectByMouse: true
                                                horizontalAlignment: Text.AlignRight
                                                background: Rectangle {
                                                    color: "#1f2433"; radius: 4
                                                    border.width: 1; border.color: Theme.border
                                                }
                                            }
                                            ActionButton {
                                                text: "写入"
                                                implicitHeight: 24
                                                implicitWidth: 44
                                                font.pixelSize: 11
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
                        }
                    }

                    // 控制确认层保留为独立对象，后续扩展真实飞机确认流程时不必重做布局。
                    Dialog {
                        id: controlConfirmDialog
                        modal: true
                        visible: false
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
                                font.pixelSize: 14; font.bold: true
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
                                font.pixelSize: 12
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
                                    font.pixelSize: 12
                                    baseColor: Theme.border
                                    pressedColor: Theme.accentBright
                                    onClicked: {
                                        controlConfirmCheck.checked = false
                                        root.pendingControlAction = ""
                                        root.pendingControlMode = ""
                                        controlConfirmDialog.close()
                                    }
                                }
                                // 主操作按钮：accentDeep 底（与航线保存同层级惯例）
                                ActionButton {
                                    text: "确认执行"
                                    implicitHeight: 30
                                    Layout.preferredWidth: 96
                                    font.pixelSize: 12
                                    baseColor: Theme.accentDeep
                                    pressedColor: Theme.accent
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
                    ctx.strokeStyle = "#FF9800"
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
                ctx.strokeStyle = Theme.info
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
                color: Theme.overlay
                border.width: 1
                border.color: "#FFFFFFFF"

                Text {
                    id: vehicleLabel
                    anchors.centerIn: parent
                    text: root.activeDroneLabel
                    color: "#FFFFFFFF"
                    font.pixelSize: 10
                    font.bold: true
                }
            }
        }

        // 地图状态角标（左上）
        // 「航点数」是任务状态、「卫星/普通」是地图状态，两者都不属于遥测。
        // 原先放在遥测标题行里是分类错误：操作员找地图信息不该去遥测面板找。
        Rectangle {
            anchors.left: parent.left; anchors.top: parent.top; anchors.margins: 8
            width: mapInfoText.width + 16; height: mapInfoText.height + 6
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.border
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
                color: root.waypointEditMode ? Theme.warning : Theme.textPrimary
            }
        }

        // 坐标叠加（左下）
        Rectangle {
            anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: 8
            width: coordText.width + 16; height: coordText.height + 8
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.border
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
            // 定位/跟随飞机。无飞机或位置无效时禁用态（点了也没意义）。
            // 按下即居中一次并进入跟随；再次按下退出。拖图自动退出（见 mapInput）。
            MapToolButton {
                glyph: "⌖"
                enabled: root.vehicle && root.vehicle.positionValid
                onClicked: {
                    root.followVehicle = !root.followVehicle
                    if (root.followVehicle && root.vehicle) {
                        mapCenterLat = root.vehicle.lat
                        mapCenterLon = root.vehicle.lon
                    }
                }
            }
            MapToolButton {
                // 全屏只在"地图位于左栏"时出现：内容互换后地图在右上角，
                // 全屏语义由视频区那个按钮承担，两个都显示会让人不知道全屏的是什么。
                visible: !contentSwapped
                glyph: mapFullscreen ? "⊟" : "⊞"
                onClicked: mapFullscreen = !mapFullscreen
            }
            // 离线包：预下载当前视野周边的瓦片到磁盘缓存，
            // 之后断网也能浏览该区域（根治"未浏览区域空白"）。
            MapToolButton {
                glyph: "⤓"
                onClicked: {
                    offlinePackRadiusKm = 5
                    offlinePackZoomMax = Math.max(15, Math.min(18, mapZoom + 1))
                    offlinePackDone = false
                    offlinePackDialog.open()
                }
            }
        }
    }

    // ============ 图片/视频占位（动态切换父容器） ============
    Rectangle {
        id: videoContainer
        parent: contentSwapped ? leftPanel : rightTopArea
        anchors.fill: parent
        color: Theme.bgDeep

        Image { id: videoImage; anchors.fill: parent; source: ""; fillMode: Image.PreserveAspectFit
                visible: source != "" }

        // 常驻角标：无论区内是视频还是空占位，都能一眼认出这是视频区。
        // 原先只有一句居中文本、且 visible 条件写反（只在内容互换后才显示），
        // 默认态下区里没有任何标识，看不出这里是视频区。
        Rectangle {
            anchors.left: parent.left; anchors.top: parent.top; anchors.margins: 8
            width: videoHint.width + 12; height: videoHint.height + 6
            radius: 8; color: Theme.overlay
            border.width: 1; border.color: Theme.border
            Text { id: videoHint; anchors.centerIn: parent
                   text: "视频 / 图像"; font.pixelSize: 12; color: Theme.textSoft }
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
            width: 32; height: 32; radius: 4; color: Theme.overlay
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

    // 常驻关键 6 项 —— "飞的时候必须盯着"
    // 注意没有"航向"：航向已由罗盘承载。规范要求"最小化信息密度、避免重复数据"，
    // 仪表与数值并存会让面板变成两套重复信息，扫视反而更慢。
    // 也没有 GPS：定位质量（fix/星数/HDOP）已提升到顶部状态栏 GpsStatusBadge，
    // 飞行中余光可读，无需再把视线移到右栏。加垂直高度带时同理，
    // 届时应删掉"相对高度"这一行。
    ListModel {
        id: keyTelemetryModel
        ListElement { label: "相对高度"; value: "—"; unit: "m" }     // GLOBAL_POSITION_INT.relative_alt
        ListElement { label: "地速";     value: "—"; unit: "m/s" }   // VFR_HUD.groundspeed
        ListElement { label: "电压";     value: "—"; unit: "V" }     // BATTERY_STATUS
        ListElement { label: "剩余";     value: "—"; unit: "%" }     // BATTERY_STATUS
        ListElement { label: "链路";     value: "—"; unit: "%" }     // RADIO_STATUS
        ListElement { label: "模式";     value: "—"; unit: "" }      // HEARTBEAT.custom_mode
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
    ListModel {
        id: statusTelemetryModel
        ListElement { label: "HDOP";       value: "—"; unit: "" }
        ListElement { label: "解锁状态";   value: "—"; unit: "" }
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
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }

        ColumnLayout {
            implicitWidth: Math.min(360, root.width - 100)
            spacing: 10

            Text { text: "航线文件"; font.pixelSize: 14; font.bold: true; color: Theme.textPrimary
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
                    font.pixelSize: 12; color: Theme.textPrimary
                    Layout.fillWidth: true; elide: Text.ElideRight
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text { text: "名称"; font.pixelSize: 12; color: Theme.textSecondary }
                TextField {
                    id: missionNameField
                    Layout.fillWidth: true
                    placeholderText: "航线名称"
                    text: "mission"
                    color: Theme.textPrimary
                    font.pixelSize: 12
                    selectByMouse: true
                    background: Rectangle {
                        color: "#1f2433"; radius: 4
                        border.width: 1; border.color: Theme.border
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
                    // 主操作按钮：accentDeep 底 + 白字（对比 5.9），与次要按钮拉开层级
                    baseColor: Theme.accentDeep; pressedColor: Theme.accent
                    onClicked: root.doSaveMission()
                }
                ActionButton {
                    text: "载入"
                    implicitHeight: 28; font.pixelSize: 12
                    Layout.fillWidth: true
                    baseColor: Theme.border; pressedColor: Theme.accentBright
                    onClicked: root.doLoadMission(missionNameField.text)
                }
            }

            Text { text: "已有航线（单击载入）"; font.pixelSize: 11; color: Theme.textSecondary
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
                        color: rowHover.containsMouse ? Theme.selection : "transparent"
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 4
                            text: model.name
                            font.pixelSize: 12; color: Theme.textPrimary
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
                    font.pixelSize: 11; color: Theme.textSecondary
                }
            }

            // 提示行：成功与失败都走这里。
            // 旧的 geometryfilehandler 打开失败只返回 false，调用方无从知道原因 ——
            // 这里改成 C++ 侧带出可读消息，界面必有反馈。
            Text {
                Layout.fillWidth: true
                text: missionFile.lastMessage
                font.pixelSize: 11
                color: missionFile.lastOk ? Theme.success : Theme.danger
                wrapMode: Text.WordWrap
            }

            Text {
                Layout.fillWidth: true
                text: "目录：" + missionFile.droneDir(root.currentDroneKey)
                font.pixelSize: 10
                color: Theme.textSecondary
                wrapMode: Text.WrapAnywhere
            }

            ActionButton {
                text: "关闭"
                implicitHeight: 28; font.pixelSize: 12
                Layout.fillWidth: true
                baseColor: Theme.border; pressedColor: "#6b6b8a"
                onClicked: missionFileDialog.close()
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
                   font.pixelSize: 14; font.bold: true; color: Theme.textPrimary
                   Layout.fillWidth: true }
            Text {
                text: "将当前地图中心周边区域预下载到本地缓存，"
                      + "完成后断网也能正常浏览。下载时长取决于区域大小与网络。"
                font.pixelSize: 11; color: Theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }

            // 半径
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text { text: "覆盖半径"; font.pixelSize: 12; color: Theme.textSecondary }
                ActionButton {
                    text: "−"; implicitHeight: 24
                    Layout.preferredWidth: 28; font.pixelSize: 12
                    enabled: !tileDownloader.downloading
                             && root.offlinePackRadiusKm > 1
                    onClicked: { root.offlinePackDone = false; root.offlinePackRadiusKm-- }
                }
                Text {
                    text: root.offlinePackRadiusKm + " km"
                    font.pixelSize: 12; font.family: "Consolas"
                    color: Theme.textPrimary
                    Layout.preferredWidth: 56
                    horizontalAlignment: Text.AlignHCenter
                }
                ActionButton {
                    text: "+"; implicitHeight: 24
                    Layout.preferredWidth: 28; font.pixelSize: 12
                    enabled: !tileDownloader.downloading
                             && root.offlinePackRadiusKm < 30
                    onClicked: { root.offlinePackDone = false; root.offlinePackRadiusKm++ }
                }
                Item { Layout.fillWidth: true }
            }

            // 最大缩放级别（zoomMin 自动 = zoomMax-3）
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text { text: "细节级别"; font.pixelSize: 12; color: Theme.textSecondary }
                ActionButton {
                    text: "−"; implicitHeight: 24
                    Layout.preferredWidth: 28; font.pixelSize: 12
                    enabled: !tileDownloader.downloading
                             && root.offlinePackZoomMax > 12
                    onClicked: { root.offlinePackDone = false; root.offlinePackZoomMax-- }
                }
                Text {
                    text: "z " + root.offlinePackZoomMin + " – " + root.offlinePackZoomMax
                    font.pixelSize: 12; font.family: "Consolas"
                    color: Theme.textPrimary
                    Layout.preferredWidth: 70
                    horizontalAlignment: Text.AlignHCenter
                }
                ActionButton {
                    text: "+"; implicitHeight: 24
                    Layout.preferredWidth: 28; font.pixelSize: 12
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
                        font.pixelSize: 12; color: Theme.textPrimary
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
                        font.pixelSize: 12; color: Theme.textPrimary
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
                font.pixelSize: 11; color: Theme.textSecondary
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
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
                    font.pixelSize: 11; font.family: "Consolas"
                    color: Theme.textPrimary
                }
                Text {
                    visible: !tileDownloader.downloading && root.offlinePackDone
                    text: tileDownloader.failed > 0
                          ? "完成，" + tileDownloader.failed + " 张失败（可重跑补齐）"
                          : "离线包已就绪 — 该区域断网可浏览"
                    font.pixelSize: 11
                    color: tileDownloader.failed > 0 ? "#FFD54F" : "#8BBF8E"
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
                    font.pixelSize: 12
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
                    font.pixelSize: 12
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
    Rectangle {
        visible: showExitDialog
        anchors.fill: parent
        color: "#80000000"
        z: 1000

        MouseArea { anchors.fill: parent; onClicked: showExitDialog = false }

        Rectangle {
            anchors.centerIn: parent
            width: 320; height: 160
            radius: 12; color: Theme.surface
            border.color: Theme.borderStrong; border.width: 1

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
                        baseColor: Theme.borderStrong; pressedColor: "#64748B"
                        Layout.fillWidth: true; Layout.preferredHeight: 40
                        onClicked: showExitDialog = false
                    }
                }
            }
        }
    }
}
