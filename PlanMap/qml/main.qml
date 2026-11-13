import QtQuick 2.12
import QtQuick.Window 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12
import QtPositioning 5.12
import Qt.labs.settings 1.0
import "components"
import "components/Coords.js" as Coords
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
    // 4K@100%（逻辑宽 ≥3300，没有系统缩放补偿）下 1920×1080 窗口只占工作区
    // 约四分之一，"2K 档"反而浪费屏幕；这类屏幕默认铺满工作区。其余屏幕
    // （含 4K@150%、1440p）维持用户指定的 1920×1080 档不变。
    readonly property bool wideScreenDefault: availW >= 3300
    width:  wideScreenDefault ? availW : Math.min(1920, availW)
    height: wideScreenDefault ? availH : Math.min(1080, availH)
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
    // 中文按字形回退到系统字体（微软雅黑），数值读数统一走
    // Theme.fontFamilyMono 等宽（G-typeset 收敛，市面 GCS 惯例）。
    font.family: Theme.fontFamilyUi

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
        // 草稿 flush（2026-10-27 航线 bug 修复）：防抖窗口（2s）内的
        // 最后编辑若不落盘，重启后恢复的是旧草稿——"删了航点重开又
        // 出现"的第二根因。空模型走 removeDraft（清空草稿语义）。
        if (draftTimer.running) {
            draftTimer.stop()
            root.saveDraft()
        }
        // 退出时序守卫：析构期 linkManager 的 linkStatesChanged 仍会触发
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
    property real cursorLat: 39.9042   // WGS84（坐标读数/取点用）
    property real cursorLon: 116.4074  // WGS84
    // mapCenter 的语义是"瓦片空间中心"（基准随底图源：高德=GCJ-02，
    // Google/Bing=WGS84，见 tileIsGcj）：瓦片按各自基准切图，瓦片网格/
    // 平移/缩放全部在瓦片空间里算才不漂；业务数据（机标/Home/航点/航线/
    // 轨迹）恒为 WGS84，只在投影边界经 wgsToTile / tileToWgs 转换。
    property real mapCenterLat: 39.9042
    property real mapCenterLon: 116.4074
    property int mapZoom: 15
    property real tileSize: 256
    // ---- 底图源（QGC 式多源，2026-11-05；2026-11-11 加 Bing/Google；
    // 2026-11-12 移除天地图与 OSM）----
    // "gaode_road" 高德路网 / "gaode_sat" 高德卫星 /
    // "google_road" Google 路网 / "google_sat" Google 卫星 /
    // "bing_road" Bing 路网 / "bing_sat" Bing 卫星。
    // 基准差异：高德瓦片是 GCJ-02（必须经 Coords 换算）；Bing、Google 是
    // WGS84 —— 瓦片空间 = 业务空间，投影边界恒等。
    // Bing 用 quadkey 寻址（virtualearth.net 经典免 key 端点），Google 用
    // 标准 XYZ；两者境内可达性不同——Bing 中国节点一般直连可用，Google
    // 境内通常需要代理网络，加载失败走瓦片重试显示空白格（真实状态）。
    property string mapSource: "gaode_road"
    // 合法图源清单（2026-11-12 收敛为三族）：旧设置里残留的 tianditu_*/osm
    // 一律归一到 gaode_road，避免启动后指向已删除的 URL 工厂分支。
    readonly property var mapSourceOptions: [
        "gaode_road", "gaode_sat",
        "google_road", "google_sat",
        "bing_road", "bing_sat"
    ]
    function normalizeMapSource(src) {
        return mapSourceOptions.indexOf(src) >= 0 ? src : "gaode_road"
    }
    // GCJ-02 基准判据：只有高德两个源需要偏移换算。新增图源时**必须**
    // 在这里明确归类——漏归类会让航点偏移数百米且界面看不出异常。
    readonly property bool tileIsGcj:
        mapSource === "gaode_road" || mapSource === "gaode_sat"
    readonly property string mapSourceName:
        mapSource === "gaode_sat"     ? "卫星"
      : mapSource === "google_road"   ? "Google"
      : mapSource === "google_sat"    ? "Google卫星"
      : mapSource === "bing_road"     ? "Bing"
      : mapSource === "bing_sat"      ? "Bing卫星"
      :                                 "普通"
    // 图源家族（2026-11-12 离线包按源下载）：与 C++ TileDownloader::tileUrlFor
    // 的家族划分一致；新增图源必须同步这里、tileSourceUrl 与 main.cpp
    // isTileHost 三处。
    readonly property string mapSourceFamily:
        (mapSource === "google_road" || mapSource === "google_sat") ? "google"
      : (mapSource === "bing_road" || mapSource === "bing_sat") ? "bing"
      : "gaode"
    function cycleMapSource() {
        var next = mapSource === "gaode_road"     ? "gaode_sat"
                 : mapSource === "gaode_sat"      ? "google_road"
                 : mapSource === "google_road"    ? "google_sat"
                 : mapSource === "google_sat"     ? "bing_road"
                 : mapSource === "bing_road"      ? "bing_sat"
                 :                                  "gaode_road"
        switchMapSource(next)
    }
    // 切图源唯一入口（S 键循环 / 设置页请求都走这里）。
    // 中心点数值依赖瓦片基准：高德是 GCJ-02，Google/Bing 是 WGS84。直接
    // 改 mapSource 会把旧基准的中心数值当成新基准解释（北京约 150m/530m
    // 系统性偏移）——先折回 WGS84，切源后再落到新基准，视野不跳。
    function switchMapSource(src) {
        src = normalizeMapSource(src)
        if (src === mapSource) return
        var wgs = tileIsGcj ? Coords.gcjToWgs(mapCenterLat, mapCenterLon)
                            : [mapCenterLat, mapCenterLon]
        mapSource = src
        var g = tileIsGcj ? Coords.wgsToGcj(wgs[0], wgs[1]) : wgs
        mapCenterLat = g[0]
        mapCenterLon = g[1]
    }
    // ---- 地图旋转（QGC 式，2026-11-05）----
    // mapRotation 度，[-180,180)：0 = 正北朝上。跟随机头模式把地图反转
    // 航向角（机头恒朝上，航空惯例）；手动拧图（捏合）/指北复位退出锁定。
    // 旋转只作用于瓦片/航线画布层（见 mapRotator 注释）；标记层位置由
    // mapX/mapY/mapPoint 内嵌旋转矩阵直接算出屏幕坐标。
    property real mapRotation: 0
    property bool mapLockHeading: false
    function normAngle(deg) {
        return ((deg + 180.0) % 360.0 + 360.0) % 360.0 - 180.0
    }
    // ---- 测距工具（QGC 式，2026-11-05）----
    // 测距模式下单击地图逐段加点，折线/顶点/段标注画在 lineCanvas（与大
    // 画布合并，不再起第二个全尺寸 Canvas——平移重绘成本翻倍不可接受）。
    // measureRev 是显式依赖计数：JS 数组不建立绑定，消费方读一次触发重算
    //（ListModel 遍历同款惯例）。
    property bool measureMode: false
    property var measurePoints: []          // WGS84 [{lat, lon}]
    property int measureRev: 0
    function addMeasurePointAt(lat, lon) {
        measurePoints = measurePoints.concat([{ lat: lat, lon: lon }])
        measureRev++
    }
    function clearMeasure() {
        measurePoints = []
        measureRev++
    }
    function measureTotalM() {
        var rev = measureRev                 // 建立重算依赖
        var total = 0.0
        for (var i = 1; i < measurePoints.length; ++i)
            total += distanceM(measurePoints[i - 1].lat, measurePoints[i - 1].lon,
                               measurePoints[i].lat, measurePoints[i].lon)
        return total
    }

    // ---- 侦察区域 / 目标点（2026-11-12 需求 4 增量）----
    // 目标点：地图点选一个 WGS84 点 → 生成单航点任务 → 走多机任务分配。
    // 侦察区域：拖拽框出经纬度矩形 → 按间距生成蛇形覆盖航线 → 预览 → 分配。
    // 两者都只产生"待分配航线"，真正下发统一走 uploadMissionFor 串行队列
    //（同一门禁/进度/收口，不新增第二条上传路径）。
    property bool targetPointMode: false
    property bool targetPointSet: false
    property real targetLat: 0
    property real targetLon: 0
    property int targetAltM: 50
    function setTargetPoint(lat, lon) {
        targetLat = lat
        targetLon = lon
        targetPointSet = true
        targetPointMode = false
        targetAltField.text = String(targetAltM)
        targetPointDialog.open()
    }
    function clearTargetPoint() {
        targetPointSet = false
        targetPointMode = false
    }

    // 地图取点语义互斥（目标点/侦察区域/测距/航线编辑）：同一时刻只能有
    // 一个模式，否则一次单击会同时被多个处理器消费。进入侦察区域清旧区域。
    function enterExclusiveMapMode(mode) {
        root.targetPointMode = (mode === "target")
        root.reconAreaMode = (mode === "recon")
        if (mode !== "measure" && root.measureMode) {
            root.measureMode = false
            root.clearMeasure()
        }
        if (mode !== "waypoint" && root.waypointEditMode) {
            root.waypointEditMode = false
            // ActionButton 的 checked 会被内部 setChecked 打破绑定（BND-2）：
            // 被互斥模式顶掉时这里显式回落按钮态，否则界面仍显示"编辑中"
            waypointEditButton.checked = false
        }
        if (mode === "recon") root.clearReconArea()
    }

    property bool reconAreaMode: false
    property bool reconSelecting: false
    property bool reconAreaValid: false
    property real reconDragStartLat: 0
    property real reconDragStartLon: 0
    property real reconDragEndLat: 0
    property real reconDragEndLon: 0
    property real reconCornerLatA: 0
    property real reconCornerLonA: 0
    property real reconCornerLatB: 0
    property real reconCornerLonB: 0
    property real reconSpacingM: 50
    property int reconAltM: 50
    property bool reconNorthSouth: false
    property var reconPreviewRoute: []
    property int reconPreviewRev: 0
    property string reconInfoText: ""

    function clearReconArea() {
        reconAreaValid = false
        reconSelecting = false
        reconPreviewRoute = []
        reconInfoText = ""
        reconPreviewRev++
    }
    // 框选中的实时矩形 / 已确认的矩形统一成一个取角函数（画布与尺寸计算共用）
    function reconRectCorners() {
        if (reconSelecting)
            return [reconDragStartLat, reconDragStartLon,
                    reconDragEndLat, reconDragEndLon]
        return [reconCornerLatA, reconCornerLonA, reconCornerLatB, reconCornerLonB]
    }
    function reconSelectionValid() {
        var c = reconRectCorners()
        var midLat = (c[0] + c[2]) / 2
        var midLon = (c[1] + c[3]) / 2
        var w = distanceM(midLat, c[1], midLat, c[3])
        var h = distanceM(c[0], midLon, c[2], midLon)
        return w >= 10 && h >= 10
    }
    function reconAreaSizeText() {
        var c = reconRectCorners()
        var midLat = (c[0] + c[2]) / 2
        var midLon = (c[1] + c[3]) / 2
        var w = distanceM(midLat, c[1], midLat, c[3])
        var h = distanceM(c[0], midLon, c[2], midLon)
        return Math.round(w) + " m × " + Math.round(h) + " m"
    }
    // 蛇形（boustrophedon）覆盖航线：东西向 = 逐纬度扫、经度往返；
    // 南北向 = 逐经度扫、纬度往返。间距夹紧 10~500 m，点数上限 400
    //（超过时停止加线，避免误输间距把飞控任务撑爆）。
    function generateReconRoute(latA, lonA, latB, lonB, spacingM, altM, northSouth) {
        var latMin = Math.min(latA, latB), latMax = Math.max(latA, latB)
        var lonMin = Math.min(lonA, lonB), lonMax = Math.max(lonA, lonB)
        var spacing = Math.max(10, Math.min(500, Number(spacingM)))
        var alt = Math.max(5, Math.min(500, Number(altM)))
        var midLat = (latMin + latMax) / 2
        var dLat = spacing / 111320.0
        var dLon = spacing / (111320.0
                   * Math.max(0.01, Math.cos(midLat * Math.PI / 180.0)))
        var pts = []
        var flip = false
        if (!northSouth) {
            var lat = latMin + dLat / 2
            while (lat <= latMax && pts.length < 400) {
                pts.push({ lat: lat, lon: flip ? lonMax : lonMin })
                pts.push({ lat: lat, lon: flip ? lonMin : lonMax })
                flip = !flip
                lat += dLat
            }
            if (pts.length === 0) {          // 区域窄于一个间距：至少一条中线
                var mid = (latMin + latMax) / 2
                pts.push({ lat: mid, lon: lonMin })
                pts.push({ lat: mid, lon: lonMax })
            }
        } else {
            var lon = lonMin + dLon / 2
            while (lon <= lonMax && pts.length < 400) {
                pts.push({ lat: flip ? latMax : latMin, lon: lon })
                pts.push({ lat: flip ? latMin : latMax, lon: lon })
                flip = !flip
                lon += dLon
            }
            if (pts.length === 0) {
                var midLon2 = (lonMin + lonMax) / 2
                pts.push({ lat: latMin, lon: midLon2 })
                pts.push({ lat: latMax, lon: midLon2 })
            }
        }
        var wps = []
        for (var i = 0; i < pts.length; ++i)
            wps.push({ seq: i + 1, cmd: 16,
                       lat: pts[i].lat, lon: pts[i].lon, alt: alt })
        return wps
    }
    function updateReconPreview() {
        if (!reconAreaValid) return
        var spacing = Number(reconSpacingField.text)
        var alt = Number(reconAltField.text)
        reconSpacingM = Math.max(10, Math.min(500, isFinite(spacing) ? spacing : 50))
        reconAltM = Math.max(5, Math.min(500, isFinite(alt) ? alt : 50))
        reconPreviewRoute = root.generateReconRoute(
            reconCornerLatA, reconCornerLonA, reconCornerLatB, reconCornerLonB,
            reconSpacingM, reconAltM, reconNorthSouth)
        reconInfoText = "覆盖航线 " + reconPreviewRoute.length + " 点"
        reconPreviewRev++
    }
    function finishReconSelection() {
        // 先用"拖拽中"的角点判定（此时 reconSelecting 仍为 true），
        // 通过后再落盘到确认角点并退出框选态
        if (!root.reconSelectionValid()) {
            reconSelecting = false
            reconPreviewRev++                  // 清掉拖拽中的临时框
            return                             // 区域太小：留在框选模式重拖
        }
        reconCornerLatA = reconDragStartLat
        reconCornerLonA = reconDragStartLon
        reconCornerLatB = reconDragEndLat
        reconCornerLonB = reconDragEndLon
        reconSelecting = false
        reconAreaValid = true
        reconAreaMode = false
        // 参数栏回填上次使用的间距/高度（首次为默认 50/50）
        reconSpacingField.text = String(reconSpacingM)
        reconAltField.text = String(reconAltM)
        root.updateReconPreview()
        reconAreaDialog.open()
    }
    function assignTargetPoint() {
        var alt = Number(targetAltField.text)
        targetAltM = Math.max(5, Math.min(500, isFinite(alt) ? alt : 50))
        var wp = [{ seq: 1, cmd: 16, lat: targetLat, lon: targetLon,
                    alt: targetAltM }]
        targetPointDialog.close()
        root.openTaskAssignDialogFor(wp,
            "目标点 " + targetLat.toFixed(6) + ", " + targetLon.toFixed(6))
    }
    function assignReconRoute() {
        root.updateReconPreview()
        if (reconPreviewRoute.length === 0) return
        reconAreaDialog.close()
        root.openTaskAssignDialogFor(reconPreviewRoute.slice(),
            "侦察区域 " + root.reconAreaSizeText() + " · "
            + reconPreviewRoute.length + " 点")
    }
    property bool mapFullscreen: false
    property bool videoFullscreen: false
    property bool contentSwapped: false

    // ---- 机群多机同屏（2026-11-05）----
    // 地图同时显示机群全部在线机：各自的飞行轨迹（识别色实线）+ 他机草稿
    // 航线（识别色虚线，见 _otherRoutes）。当前机是主角，他机一律弱一档。
    // otherTrailActive = 是否存在"非当前机的在线机"：他机轨迹无法用
    // Connections 逐台绑定（在场机是动态集合），靠 1Hz Timer 兜底重绘；
    // 本属性即该 Timer 的运行门控 —— 无他机时不做任何额外重绘。
    // 遍历 ListModel.get() 不建立绑定依赖：显式读 _lastFleetKey（机队内容
    // 指纹，refreshTelemetryModels 维护）让上/下线与内容变化驱动重算。
    readonly property bool otherTrailActive: {
        var rev = root._lastFleetKey
        for (var i = 0; i < droneModel.count; ++i) {
            var m = droneModel.get(i)
            if (m.online && Number(m.sysid) !== root.activeDroneSysid) return true
        }
        return false
    }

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
    property int  offlinePackRadiusKm: 10
    property int  offlinePackZoomMax: 17
    // zoomMin 自动 = zoomMax - 3（低缩放瓦片数少、覆盖大，多下几层不亏）
    readonly property int offlinePackZoomMin:
        Math.max(9, offlinePackZoomMax - 3)
    property bool offlinePackRoadmap: true
    property bool offlinePackSatellite: true
    property bool offlinePackDone: false

    // 视频 HUD 叠加的数值（半透明小字压在画面上）。
    // M3 接入 MAVLink 后绑定到当前飞机的 C++ 状态属性（带 NOTIFY 信号）。
    // 注：HUD 走独立属性而不是 ListModel —— QML 里用 get(i) 读 ListModel
    // 不会建立依赖，值变了界面不刷新；ListModel 只有在 Repeater delegate 内
    // 按 model.role 访问才具备响应性（关键遥测行退役前的既有教训）。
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
    // 圆形仪表直径（现 PFD 行唯一消费方）：随右栏宽度三档伸展——
    // 2026-10-22 竖条删除后行内容 592 在宽右栏下两侧留白过大（用户反馈
    // "左边空缺太大"），≥800 档放大 PFD 与罗盘铺满行宽；窄档同比例回退
    // 防挤压（原 150/198 两档保留）。不再乘 uiScale：仪表内部字号随直径
    // 自适应，固定值在 4K@100% 下仍大于旧值 132×1.4=185。controlPanel
    // 尺寸由 Layout 决定，不依赖 gaugeSize，无绑定循环。
    readonly property int  gaugeSize: controlPanel.width < 600 ? 150
                                    : controlPanel.width < 800 ? 198 : 240
    readonly property int  btnHeight: Math.round(44 * uiScale)    // 操作按钮高
    // panelGap(10×uiScale) 已退役（2026-10-24 区间节律改版）：面板/块间距
    // 统一归位 Theme 间距令牌（space*，4pt 网格），不再持有 uiScale 缩放的
    // 网格外孤儿档——全库 space* 消费点本就是不缩放令牌。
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
    // 2026-10-27 起识别色真正落地：sysid 固定映射 Theme.droneColor（映射
    // 单一真相在 Theme），不再全员 accent——多机同屏一眼区分。
    // 2026-10-26 路线 B 多链路：链路状态取 LinkManager 聚合值
    //（2=任一链路已连接；context property 由 main.cpp 启动即注册）
    property bool activeDroneOnline:
        vehicle && vehicle.heartbeatValid && linkManager.linkState === 2
    property color activeDroneColor:
        activeDroneOnline ? Theme.droneColor(activeDroneSysid) : Theme.borderStrong
    // 呼号（每机别名）优先，未配置回"飞机 N"（fleetAliasOr 是唯一显示入口）
    property string activeDroneLabel:
        activeDroneOnline ? root.fleetAliasOr(vehicle.sysid) : "— 未连接"
    // 2026-10-26 路线 B 多链路：聚合刻度 0 未连接 / 1 监听中 / 2 已连接 / 3 丢失
    property string activeDroneLink: {
        switch (linkManager.linkState) {
        case 0: return "未连接"
        case 1: return "监听中"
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
    // 判定+取值必须在一个绑定内原子完成（2026-10-27 实测 bug）：此前
    // 经 activeDroneOnline/activeDroneSysid 两个中间属性拼接，vehicle
    // 失效瞬间 online 还是旧值 true 而 sysid 已变 0，拼出中间态 "0" 并
    // 触发切机接力落盘——missions/0/ 脏目录由此产生。
    readonly property string currentDroneKey:
        (vehicle && vehicle.heartbeatValid && linkManager.linkState === 2)
        ? String(vehicle.sysid) : "unassigned"
    readonly property string currentDroneLabel:
        activeDroneOnline ? root.fleetAliasOr(activeDroneSysid) : "未连接"

    function telemetryValue(valid, value, decimals) {
        if (!valid) return "—"
        var s = Number(value).toFixed(decimals)
        // 负零归一：-0.04 → "-0.0" 是舍入伪影，"负高度"读感误导
        //（视频左卡实测 -0.0 m；impeccable critique 2026-10-20）
        if (parseFloat(s) === 0) s = s.replace("-", "")
        return s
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
            return "请先勾选控制确认框"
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
                return "起飞前需要切换到 引导(GUIDED) 模式"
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
        // 门禁未启用/链路未连接/busy 等 blockReason 态不在此重复——命令
        // 状态行 statusText 已承载同义文案（含 PLANMAP_SITL_CONTROLS=1
        // 指引；2026-10-23 用户截图反馈两行红字重复）。本行只留确认提示
        // 与逐操作前置条件。
        if (!flightControl.canControl)
            return ""
        if (!controlConfirmCheck || !controlConfirmCheck.checked)
            return "请先勾选控制确认框"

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

    // ---- 着陆阶段监控（2026-11-06）----
    // 低空着陆段：已解锁 + 位置/导航有效 + 相对高度 ≤15m 且未判"在地面"。
    // 数据全部来自 VehicleState（climbRate/altRel/groundSpeed/homeDistance/
    // batteryRemaining/landedState），不新增链路依赖；阈值 15m/2m/s 是
    // 着陆读数与硬着陆告警的判定档（改档须同步契约测试）。
    readonly property bool onGround:
        Boolean(root.vehicle && root.vehicle.landedStateValid
                && root.vehicle.landedState === 1)
    readonly property bool landingPhase:
        Boolean(root.vehicle && root.vehicle.armed
                && root.vehicle.positionValid && root.vehicle.navigationValid
                && root.vehicle.altRel <= 15 && !onGround)
    // 下降率：VFR_HUD climb 正 = 上升，着陆看的是 -climb
    readonly property bool hardDescent:
        landingPhase && Boolean(root.vehicle && root.vehicle.navigationValid)
        && root.vehicle.climbRate < -2.0
    // 最近一次接地摘要：LANDED_STATE=1 时记录（落点偏差/电量/时刻），
    // 进入空中态（再次起飞）或切机时清空；无 LANDED_STATE 消息的固件
    // 不会触发记录——不伪造落地结论。
    property string landingSummary: ""
    property bool _landingRecorded: false
    // 本会话是否到过空中（LANDED_STATE ≠1 且有效）：出厂/地面通电时
    // armed 会一直是"在地面"，不加这层会在地面通电时就报"已着陆"，
    // 也会把"通电即接地"记成一次着陆
    property bool _wasAirborne: false

    // 着陆读数（完整版给控制页卡，compact 给全屏安全条）
    function landingReadout(compact) {
        var v = root.vehicle
        if (!v) return ""
        var parts = []
        parts.push("下降 " + (v.navigationValid
                              ? Math.max(0, -v.climbRate).toFixed(1) : "—") + " m/s")
        parts.push("高 " + (v.positionValid ? v.altRel.toFixed(1) : "—") + " m")
        if (!compact) {
            parts.push("地速 " + (v.navigationValid
                                  ? v.groundSpeed.toFixed(1) : "—") + " m/s")
            parts.push("距Home " + (v.homeNavigationValid
                                    ? Math.round(v.homeDistance) + " m" : "—"))
            parts.push("电 " + (v.batteryValid && v.batteryRemaining >= 0
                                ? v.batteryRemaining + "%" : "—"))
        }
        return parts.join(" · ")
    }
    function recordLanding() {
        if (!root._wasAirborne) return   // 地面通电不是着陆
        if (root._landingRecorded) return
        root._landingRecorded = true
        var v = root.vehicle
        if (!v) return
        var when = Qt.formatDateTime(new Date(), "HH:mm:ss")
        var home = v.homeNavigationValid
                 ? ("距 Home " + Math.round(v.homeDistance) + " m")
                 : "Home 距离未知"
        var batt = (v.batteryValid && v.batteryRemaining >= 0)
                 ? ("剩余电量 " + v.batteryRemaining + "%") : "电量未知"
        root.landingSummary = when + " 接地 · " + home + " · " + batt
    }

    // 遥测刷新入口（消息合并）：位置/导航等信号可达 5Hz，直接重建机队/
    // 告警模型是稳态 CPU 的主要来源。统一置脏 + 120ms 合并；需要立即
    // 生效的动作（切机、页面动作后的收尾）显式调 refreshTelemetryModelsNow。
    property bool _telemetryDirty: false
    function refreshTelemetryModels() {
        root._telemetryDirty = true
        if (!telemetryCoalesceTimer.running)
            telemetryCoalesceTimer.start()
    }

    function refreshTelemetryModelsNow() {
        if (root.appClosing) return
        var v = root.vehicle
        var hasPosition = v && v.positionValid
        var hasNavigation = v && v.navigationValid
        var hasHeartbeat = v && v.heartbeatValid
        var hasBattery = v && v.batteryValid
        var hasGps = v && v.gpsValid

        // keyTelemetryModel 已随三段对称改造退役（速览数据上移视频两侧，
        // 直接属性绑定不再走 ListModel）。2026-10-20 设计图定稿：详情卡
        // 全部直绑 VehicleState（值与有效性同源），navTelemetryModel /
        // statusTelemetryModel 随之退役——不再有"数值刷新了、有效性忘更新"
        // 的模型同步问题。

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
                // alias 是纯显示字段（每机呼号），callsign 仍是飞行模式名
                // （历史命名，勿改——FleetPanel 与契约测试按此角色访问）。
                var alias = root.fleetAlias(s.sysid)
                fleetRows.push({ sysid: s.sysid, callsign: root.modeCn(s.flightMode),
                                 alias: alias,
                                 armed: s.armed, online: s.heartbeatValid })
                // 别名必须进指纹：否则改呼号后 diff 守卫挡住重建，
                // 面板仍显示旧名（ListModel 行是静态快照）
                fleetKey += s.sysid + "|" + s.flightMode + "|"
                            + (s.armed ? 1 : 0) + "|" + (s.heartbeatValid ? 1 : 0)
                            + "|" + alias + ";"
            }
        }
        if (fleetKey !== root._lastFleetKey) {
            root._lastFleetKey = fleetKey
            droneModel.clear()
            for (var fj = 0; fj < fleetRows.length; ++fj)
                droneModel.append(fleetRows[fj])
            // 机队上/下线变化同步刷新他机草稿航线（2026-11-13）：原实现只在
            // 切机时刷新——应用启动初期某机心跳未到时它会被跳过，之后上线
            // 也不再补画，地图上"少一条线"。文件读取仅在指纹变化时发生。
            if (typeof missionFile !== "undefined")
                root.refreshOtherRoutes()
        }

        // 告警模型：先在 JS 数组里收集，再按指纹决定是否重建 ListModel。
        // refreshTelemetryModels 随遥测信号最高 5Hz 进入；旧实现每次
        // clear()+append 会让打开中的告警列表 Repeater 整体重建（5Hz 闪烁
        // + 委托 churn）。与机队列表同一防线：内容指纹不变就不动模型。
        var alarmRows = []
        // level 分级（P1 评审修复）：fatal = 后果最严重、飞行中必须立即处置的
        // 三类（链路丢失/低电/姿态超时），告警条对其脉冲提醒（见 fatalAlarmPulse）；
        // 其余为 warn 级，静态呈现即可。告警历史时间线以 text 为键，不受影响。
        if (linkManager.linkState === 3) {  // 2026-10-26 路线 B 多链路：聚合丢失态
            alarmRows.push({ text: "MAVLink 链路丢失", level: "fatal" })
        }
        if (hasHeartbeat && !hasGps) {
            alarmRows.push({ text: "GPS 数据无效或超时", level: "warn" })
        }
        if (hasHeartbeat && !hasPosition) {
            alarmRows.push({ text: "位置数据无效或超时", level: "warn" })
        }
        // 低电告警：便捷属性（主电池）与 batteries 列表（多电池）任一命中即告警。
        // BATTERY_STATUS 未报剩余 % 时（remainingValid=false）静默 —— 没有数据
        // 不能推出"不低"，但反复弹无依据的告警更糟。
        // 阈值可配（设置页「机群」，默认 20%，10~40）：appSettings 是唯一真相。
        var lowPct = appSettings.fleetLowBatteryPct
        var lowBattery = hasBattery && v.batteryRemaining >= 0 && v.batteryRemaining < lowPct
        if (v) {
            var batts = v.batteries
            for (var bi = 0; bi < batts.length && !lowBattery; ++bi) {
                var batt = batts[bi]
                lowBattery = batt.remainingValid && batt.remaining < lowPct
            }
        }
        if (lowBattery) {
            alarmRows.push({ text: "电池剩余电量低", level: "fatal" })
        }
        if (v && v.attitudeReceived && !v.attitudeValid) {
            alarmRows.push({ text: "姿态数据超时", level: "fatal" })
        }
        // M3（2026-10-26 评审）：statustext 按协议严重度分级——0-2
        //（EMERGENCY/ALERT/CRITICAL）是飞行中必须立即处置的 failsafe
        //（EKF variance/crash/radio），升 fatal 走呼吸脉冲；3-4
        //（ERROR/WARNING）多为 PreArm 提醒，保持 warn 静态（地面反复
        // 解锁不轰炸操作员）
        if (v && v.lastStatustext !== "" && v.statustextSeverity <= 4) {
            alarmRows.push({
                text: "飞控告警：" + v.lastStatustext,
                level: v.statustextSeverity <= 2 ? "fatal" : "warn"
            })
        }
        // 着陆监控（2026-11-06）：低空下降率 >2 m/s = 硬着陆风险，升 fatal；
        // 已着陆仍解锁 = 漏收尾（上锁门禁仍生效，此处只提醒）
        if (root.hardDescent) {
            alarmRows.push({ text: "着陆下降率过大", level: "fatal" })
        }
        if (root.onGround && v && v.armed && root._wasAirborne) {
            alarmRows.push({ text: "已着陆，建议上锁", level: "warn" })
        }

        // 指纹（级别+文本，顺序敏感）：只有内容变化才重建模型
        var alarmKey = ""
        for (var ark = 0; ark < alarmRows.length; ++ark)
            alarmKey += alarmRows[ark].level + "|" + alarmRows[ark].text + ";"
        if (alarmKey !== root._lastAlarmKey) {
            root._lastAlarmKey = alarmKey
            alarmModel.clear()
            for (var arm = 0; arm < alarmRows.length; ++arm)
                alarmModel.append(alarmRows[arm])
        }

        // M3 告警时间线：diff 本次活跃集合与上次集合 ——
        // 新出现的记"出现"，消失的记"恢复"。alarmModel 本身是瞬时快照，
        // 没有这一步 PreArm 序列根本无法回溯。
        var currentKeys = []
        for (var ai = 0; ai < alarmRows.length; ++ai)
            currentKeys.push(alarmRows[ai].text)
        for (var aj = 0; aj < currentKeys.length; ++aj) {
            if (root.lastAlarmKeys.indexOf(currentKeys[aj]) < 0)
                root.pushAlarmHistory(currentKeys[aj], false)
        }
        for (var ak = 0; ak < root.lastAlarmKeys.length; ++ak) {
            if (currentKeys.indexOf(root.lastAlarmKeys[ak]) < 0)
                root.pushAlarmHistory(root.lastAlarmKeys[ak], true)
        }
        root.lastAlarmKeys = currentKeys

        // M5（2026-10-26 评审）：飞控 statustext 历史入时间线——PreArm 连发
        // 多条时告警条只显示最后一条，时间线必须收全（环形缓冲容量 5）。
        // 出现即记录、不参与上面的恢复 diff：statustext 无"恢复"语义，
        // 滑出缓冲不伪造"已恢复"；同文本重发去重（PreArm 消息常重复）
        if (v) {
            var stHistory = v.statustextHistory
            for (var ah = 0; ah < stHistory.length; ++ah) {
                var st = stHistory[ah]
                if (st.severity > 4)
                    continue
                if (root.statustextTimelineKeys.indexOf(st.text) < 0) {
                    root.statustextTimelineKeys.push(st.text)
                    root.pushAlarmHistory(st.text, false)
                }
            }
        }

        // P1 评审修复：致命告警键集合。从本次收集行直接取（不依赖 ListModel
        // get(i) —— 那条路径不建立绑定依赖，也不该在每次刷新里再遍历一遍模型）
        root.fatalAlarmKeys = []
        for (var fi = 0; fi < alarmRows.length; ++fi) {
            if (alarmRows[fi].level === "fatal")
                root.fatalAlarmKeys.push(alarmRows[fi].text)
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
            // 着陆摘要按飞机会话隔离：上一架的接地记录不能挂到新机上
            root._landingRecorded = false
            root._wasAirborne = false
            root.landingSummary = ""
        }
        // 机群功能：车辆上线/回收（心跳超宽限期）刷新机队列表。
        // fleetSnapshot 只读不发信号，refresh 无循环风险。
        onVehiclesChanged: {
            root.refreshTelemetryModels()
            // 新机上线 → 它的草稿航线进入他机航线层（下线即移除）
            root.refreshOtherRoutes()
        }
    }

    Connections {
        target: root.vehicle
        onHeartbeatChanged: root.refreshTelemetryModels()
        onHeartbeatValidChanged: root.refreshTelemetryModels()
        onPositionChanged: {
            // 跟随模式：位置更新把飞机钉在地图中心（仅位置有效时；
            // 无效坐标会把地图拽到 (0,0) 几内亚湾）。飞机是 WGS84、
            // 地图中心是瓦片空间，进来先过基准转换（分支见 tileIsGcj）。
            if (root.followVehicle && root.vehicle && root.vehicle.positionValid) {
                var fg = root.wgsToTile(root.vehicle.lat, root.vehicle.lon)
                mapCenterLat = fg[0]
                mapCenterLon = fg[1]
            }
            root.refreshTelemetryModels()
        }
        onHeadingChanged: {
            // 跟随机头（QGC 式地图旋转）：地图反向旋转航向角，机头恒朝上。
            // 手动拧图/指北复位会退出本模式（互斥语义同"拖图退出跟随"）。
            if (root.mapLockHeading && root.vehicle)
                root.mapRotation = root.normAngle(-root.vehicle.heading)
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
        // 着陆监控（2026-11-06）：LANDED_STATE 变化重估告警，并在接地瞬间
        // 记录收尾摘要（落点偏差/电量/时刻）；离开地面态即清摘要与记录位，
        // 下次接地重新记录
        onLandedStateChanged: {
            root.refreshTelemetryModels()
            if (!root.vehicle || !root.vehicle.landedStateValid)
                return
            if (root.vehicle.landedState === 1) {
                root.recordLanding()
            } else {
                // 2=空中 / 3=起飞中 / 4=降落中：本会话已离地
                root._wasAirborne = true
                root._landingRecorded = false
                root.landingSummary = ""
            }
        }
        onMissionChanged: root.refreshTelemetryModels()
        onRadioStatusChanged: root.refreshTelemetryModels()
        onSysStatusChanged: root.refreshTelemetryModels()
        onEkfStatusChanged: root.refreshTelemetryModels()
        onFlightTimeChanged: root.refreshTelemetryModels()
        onBatteriesChanged: root.refreshTelemetryModels()
    }

    // 2026-10-26 路线 B 多链路：改绑 LinkManager 聚合信号（任何链路状态/
    // 统计/对端变化都发）；一键重启语义统一为 restartAll()，原单链路
    // listenPort 记忆（_lastListenPort）随多链路口径退役
    Connections {
        target: linkManager
        onLinkStatesChanged: {
            root.refreshTelemetryModels()
            // SITL 门禁会话级重置：聚合链路离开已连接（非 2）
            // 即会话结束，重连后需重新勾选确认
            if (linkManager.linkState !== 2 && controlConfirmCheck)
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

    // ArduPilot Copter 飞行模式中文对照（2026-10-16 用户要求：显示层中文化，
    // "哪来那么多洋相"）。仅用于**显示**——模式下发/门控链路（availableModes、
    // flightMode === "GUIDED" 等协议语义）必须保持英文标识，不可经此转换。
    // 未收录的模式回退原英文名（鲁棒：飞控固件可能上报新模式）。
    function modeCn(mode) {
        var table = {
            "STABILIZE": "自稳",       "ACRO": "特技",
            "ALT_HOLD": "定高",        "AUTO": "自动",
            "GUIDED": "引导",          "LOITER": "悬停",
            "RTL": "返航",             "CIRCLE": "环绕",
            "LAND": "降落",            "DRIFT": "漂移",
            "SPORT": "运动",           "FLIP": "翻滚",
            "POSHOLD": "定点",         "BRAKE": "刹车",
            "THROW": "抛飞",           "FOLLOW": "跟随",
            "GUIDED_NOGPS": "引导(无GPS)",
            "SMART_RTL": "智能返航",   "FLOWHOLD": "光流悬停",
            "ZIGZAG": "之字",          "SYSTEMID": "系统识别",
            "AUTOTUNE": "自动调参"
        }
        return table[mode] !== undefined ? table[mode] : mode
    }

    // 方位角 → 8 向缩写（2026-10-19 顶部遥测卡副行："222° SW" 式读数）。
    // 纯显示格式化，角度无效由调用方门控。
    function bearingDir(deg) {
        var dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return dirs[Math.round(((deg % 360) + 360) % 360 / 45) % 8]
    }

    // 链路信号百分比（2026-10-20 原型对齐：LINK 卡副行）。RADIO_STATUS.rssi
    // 按 MAVLink 约定 0~254（255=无效，C++ 已转 -1）归一；-1 = 未上报，
    // 调用方显示 "—"（全库 UI 空态占位统一档），不拿 0% 伪装弱信号（与 RSSI 竖条同一判据）。
    function rssiPercent() {
        var v = root.vehicle
        if (!v || !v.radioStatusValid || v.radioRssi < 0) return -1
        return Math.round(v.radioRssi * 100 / 254)
    }

    // 顶栏告警条的 HTCAPTION 豁免带同步（2026-10-20 告警条迁入顶栏）：
    // FramelessHelper 的拖动区是纯几何判定（AGENTS.md 坑），顶栏内可交互
    // 区必须经 setCaptionExcludeRight 豁免才收得到点击。告警条有告警时
    // 才可点（知悉/弹列表）——此时把右端豁免扩到"设置组 76 + 间距 14 +
    // 条宽"；无告警回落 76，告警条区域保持可拖窗（它只是状态显示）。
    // framelessHelper 由 main.cpp setContextProperty 注入（测试环境没有，
    // typeof 守卫静默跳过）。
    function syncAlarmBarCaptionExclude() {
        if (typeof framelessHelper === "undefined") return
        // 豁免带（从右端累加）：设置/退出按钮组 76 + spacing + 图传组恒宽
        //（chip/连接按钮恒可点）+ 有告警时的告警条宽。图传组 2026-10-21
        // 迁入顶栏后并入本账——中间可点区不豁免会被 HTCAPTION 吞点击
        framelessHelper.setCaptionExcludeRight(
            76 + Theme.spaceSM + videoLinkGroup.implicitWidth + Theme.spaceSM
            + (alarmModel.count > 0 ? Math.round(alarmBar.width) : 0))
    }

    // 传感器健康摘要（2026-10-19 设计图对齐：告警条右端速读）。
    // 返回 [文本, 全正常]：EKF2 核心位判据与详情页 EKF 行同一语义
    // （bit0-6 全 1 = 收敛）；罗盘/GPS 按 name 匹配 SYS_STATUS 健康列表
    // （C++ 固定顺序不当契约，列表重排不漂移）。未上报如实标"未报"，
    // 不拿"正常"冒充——真实状态优先。
    function healthSummary() {
        var v = root.vehicle
        if (!v) return ["自检通过 · 等待飞控数据流", true]
        var parts = []
        var allOk = true
        if (v.ekfStatusValid) {
            var ok = (v.ekfStatusFlags & 0x7F) === 0x7F
            parts.push(ok ? "EKF2 正常" : "EKF2 未收敛")
            allOk = allOk && ok
        } else {
            parts.push("EKF2 未报")
            allOk = false
        }
        var compassState = -1, gpsState = -1
        for (var i = 0; i < v.sensorHealth.length; ++i) {
            var s = v.sensorHealth[i]
            if (s.name === "罗盘") compassState = s.status === "正常" ? 1 : (s.status === "故障" ? 0 : -1)
            if (s.name === "GPS") gpsState = s.status === "正常" ? 1 : (s.status === "故障" ? 0 : -1)
        }
        if (compassState < 0) { parts.push("罗盘未报"); allOk = false }
        else { parts.push(compassState === 1 ? "罗盘健康" : "罗盘异常"); allOk = allOk && compassState === 1 }
        if (gpsState < 0) { parts.push("GPS 未报"); allOk = false }
        else { parts.push(gpsState === 1 ? "GPS 健康" : "GPS 异常"); allOk = allOk && gpsState === 1 }
        return [parts.join(" · "), allOk]
    }

    // 起飞前检查（P0，2026-11-04）：把分散在徽章/门禁/告警里的前置条件
    // 汇总成一次扫读。只读聚合，不改变任何门禁判定；required=false 的
    // 条目（任务）只作建议，不计入"未就绪"。
    function sensorHealthOk(name) {
        var v = root.vehicle
        if (!v || !v.sysStatusValid) return false
        for (var i = 0; i < v.sensorHealth.length; ++i) {
            if (v.sensorHealth[i].name === name)
                return v.sensorHealth[i].status === "正常"
        }
        return false
    }
    function preflightChecks() {
        var v = root.vehicle
        var linkOk = linkManager.linkState === 2
        var hbOk = Boolean(v && v.heartbeatValid)
        var gpsOk = Boolean(v && v.gpsValid && v.positionValid
                            && v.gpsFixType >= 3)
        var ekfOk = Boolean(v && v.ekfStatusValid
                            && (v.ekfStatusFlags & 0x7F) === 0x7F)
        var compassOk = Boolean(v && sensorHealthOk("罗盘"))
        var batteryOk = Boolean(v && v.batteryValid
                                && v.batteryRemaining >= appSettings.fleetLowBatteryPct)
        var homeOk = root.homeValid
        var controlOk = flightControl.canControl
        var missionOk = missionModel.count > 0
        return [
            { name: "控制门禁", ok: controlOk, required: true,
              hint: flightControl.canControl ? "" : flightControl.blockReason },
            { name: "链路", ok: linkOk, required: true,
              hint: "MAVLink 链路未连接" },
            { name: "心跳", ok: hbOk, required: true,
              hint: "等待飞控心跳" },
            { name: "GPS/定位", ok: gpsOk, required: true,
              hint: "需要 3D 定位且位置有效" },
            { name: "EKF", ok: ekfOk, required: true,
              hint: "EKF 未收敛" },
            { name: "罗盘", ok: compassOk, required: true,
              hint: "罗盘未上报或异常" },
            { name: "电池", ok: batteryOk, required: true,
              hint: "剩余电量 <" + appSettings.fleetLowBatteryPct + "% 或未上报" },
            { name: "Home", ok: homeOk, required: true,
              hint: "等待 Home 点" },
            { name: "任务", ok: missionOk, required: false,
              hint: "航线为空（起飞不强制需要任务）" },
            // 任务收尾（2026-11-13 闭环）：末项非 RTL/LAND 时飞控按
            // MIS_DONE_BEHAVE（默认悬停）结束，不会自动回 Home——
            // 只作建议项，不阻塞起飞（作业中悬停收尾也是合法用法）
            { name: "任务收尾", ok: !missionOk || root.missionHasLandingTail(),
              required: false,
              hint: "末项不是返航/降落，任务结束后将悬停" }
        ]
    }
    function preflightAllRequiredOk() {
        var checks = preflightChecks()
        for (var i = 0; i < checks.length; ++i)
            if (checks[i].required && !checks[i].ok) return false
        return true
    }
    function preflightReadyCount() {
        var checks = preflightChecks()
        var ready = 0
        for (var i = 0; i < checks.length; ++i)
            if (checks[i].ok) ready++
        return ready
    }

    // 图传连接/断开唯一逻辑入口（2026-10-19 标题行快捷按钮与视频区按钮
    // 共用——两处入口一套行为，不复制代码）。已连接断开；未连接时有
    // 保存配置一键直连（同址记到当前飞机名下），否则弹地址对话框。
    function toggleVideoConnection() {
        if (videoStream.streaming) {
            videoStream.stop()
        } else if (appSettings.videoLastUrl !== "") {
            videoStream.transport = appSettings.videoLastTransport
            videoStream.start(appSettings.videoLastUrl)
            root.saveFleetVideoUrl(root.activeDroneSysid,
                                   appSettings.videoLastUrl)
        } else {
            videoUrlDialog.open()
        }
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

    // 视口坐标 → 瓦片空间经纬度。地图平移/缩放的锚点计算用它；
    // **业务取点不要直接用**——单击加点/拖航点/坐标读数必须走
    // containerToWgsPoint() 反解回 WGS84，否则写进任务模型的会是错误基准坐标。
    // 输出钳制在 Web Mercator 有效域内：拖航点越过反子午线/极区时，
    // 无钳制会把 |lon|>180 或 |lat|>85 的脏值写进 missionModel ——
    // 航线距离、WPL 上传全部跟着错（下游无从校验，必须源头挡住）。
    // 经度用回卷（跨 ±180 是合法地理位置），纬度用钳制（Mercator 无极区）。
    // 旋转态（2026-11-05）：屏幕向量先按 mapRotation 反旋转回地图空间，
    // 再走 Web Mercator 正解 —— 与 mapPoint 的正变换互为逆。
    function containerToMapPoint(cx, cy) {
        var th = mapRotation * Math.PI / 180.0
        var c = Math.cos(th), s = Math.sin(th)
        var sox = cx - mapContainer.width / 2
        var soy = cy - mapContainer.height / 2
        var mdx = sox * c + soy * s
        var mdy = -sox * s + soy * c
        var lng = pixelXToLng(lngToPixelX(mapCenterLon, mapZoom) + mdx, mapZoom)
        var lat = pixelYToLat(latToPixelY(mapCenterLat, mapZoom) + mdy, mapZoom)
        return [Math.max(-85.0, Math.min(85.0, lat)),
                ((lng + 180.0) % 360.0 + 360.0) % 360.0 - 180.0]
    }

    // ---- 投影边界（WGS84 ↔ 瓦片空间）----
    // 基准分支唯一入口（2026-11-05 多底图源）：高德瓦片 GCJ-02 走 Coords，
    // Google/Bing 瓦片 WGS84 恒等。业务坐标画到地图容器：先 WGS84→瓦片基准，再走
    // Web Mercator + mapRotation 旋转矩阵。Canvas 热路径用 mapPointUnrotated
    // 一次算出画布坐标（画布挂在旋转容器内，坐标系是未旋转的地图空间）；
    // QML 绑定里标记 x/y 分开只能各算一次，航点/机标数量小可接受。
    function wgsToTile(lat, lon) {
        if (!tileIsGcj) return [lat, lon]
        var g = Coords.wgsToGcj(lat, lon)
        return [g[0], g[1]]
    }
    function tileToWgs(lat, lon) {
        if (!tileIsGcj) return [lat, lon]
        var w = Coords.gcjToWgs(lat, lon)
        return [w[0], w[1]]
    }
    function mapX(lat, lon) {
        var p = mapPoint(lat, lon)
        return p[0]
    }
    function mapY(lat, lon) {
        var p = mapPoint(lat, lon)
        return p[1]
    }
    // 业务坐标 → 视口（屏幕）像素：瓦片基准换算 + Mercator + 旋转。
    function mapPoint(lat, lon) {
        var g = wgsToTile(lat, lon)
        var dx = lngToPixelX(g[1], mapZoom) - lngToPixelX(mapCenterLon, mapZoom)
        var dy = latToPixelY(g[0], mapZoom) - latToPixelY(mapCenterLat, mapZoom)
        var th = mapRotation * Math.PI / 180.0
        var c = Math.cos(th), s = Math.sin(th)
        return [mapContainer.width / 2 + dx * c - dy * s,
                mapContainer.height / 2 + dx * s + dy * c]
    }
    // 业务坐标 → 画布坐标（未旋转的地图空间，lineCanvas 专用）：瓦片基准
    // 换算 + Mercator，相对 mapRotator 中心。旋转由容器的 rotation 变换
    // 承担，画布内容不得再叠一次旋转。
    function mapPointUnrotated(lat, lon) {
        var g = wgsToTile(lat, lon)
        return [lngToPixelX(g[1], mapZoom) - lngToPixelX(mapCenterLon, mapZoom) + mapRotator.width / 2,
                latToPixelY(g[0], mapZoom) - latToPixelY(mapCenterLat, mapZoom) + mapRotator.height / 2]
    }
    // 地图容器 → 业务坐标（WGS84）：cursor 读数 / 单击加点 / 拖动航点共用。
    function containerToWgsPoint(cx, cy) {
        var m = containerToMapPoint(cx, cy)
        return tileToWgs(m[0], m[1])
    }

    // ---- 锚定缩放（滚轮/双击/捏合共用，QGC 式）----
    // 让同一"屏幕点"在缩放前后落在同一地理位置：锚点的瓦片像素固定，
    // 反推新中心。旋转态下屏幕偏移先反旋转回地图空间再解中心。
    function zoomAtScreenPoint(newZoom, sx, sy) {
        newZoom = Math.max(3, Math.min(18, newZoom))
        if (newZoom === mapZoom) return
        var anchor = containerToMapPoint(sx, sy)   // [lat, lon] 瓦片基准
        mapZoom = newZoom
        var ax = lngToPixelX(anchor[1], mapZoom)
        var ay = latToPixelY(anchor[0], mapZoom)
        var th = mapRotation * Math.PI / 180.0
        var c = Math.cos(th), s = Math.sin(th)
        var sox = sx - mapContainer.width / 2
        var soy = sy - mapContainer.height / 2
        var mdx = sox * c + soy * s
        var mdy = -sox * s + soy * c
        mapCenterLon = pixelXToLng(ax - mdx, mapZoom)
        mapCenterLat = pixelYToLat(ay - mdy, mapZoom)
    }

    // ---- 底图瓦片 URL（QGC 式多源；2026-11-12 移除天地图/OSM）----
    // 高德路网/卫星四子域轮换；Google 标准 XYZ（mt 子域，境内通常需代理）；
    // Bing quadkey 寻址（virtualearth.net 经典免 key 端点，
    // r=路网 png / a=影像 jpeg）。
    // 瓦片坐标 tx/ty 已在各自基准空间内（各源自洽）。
    // Bing quadkey：每级取 2*(ty奇)+ (tx奇) 拼接（MSDN 标准算法），JS 位运算
    // 32 位内安全（本项目 zoom ≤ 23）。
    function tileQuadKey(tx, ty, zoom) {
        var q = ""
        for (var i = zoom; i > 0; --i) {
            var digit = 0
            var mask = 1 << (i - 1)
            if ((tx & mask) !== 0) digit += 1
            if ((ty & mask) !== 0) digit += 2
            q += digit
        }
        return q
    }
    function tileSourceUrl(txNum, tyNum, zoom) {
        if (mapSource === "google_road" || mapSource === "google_sat") {
            var glyr = mapSource === "google_sat" ? "s" : "m"
            var gsub = (txNum + tyNum) % 4
            return "https://mt" + gsub + ".google.com/vt/lyrs=" + glyr
                 + "&x=" + txNum + "&y=" + tyNum + "&z=" + zoom
        }
        if (mapSource === "bing_road" || mapSource === "bing_sat") {
            var bsub = (txNum + tyNum) % 4
            var bkind = mapSource === "bing_sat" ? "a" : "r"
            var bext = mapSource === "bing_sat" ? "jpeg" : "png"
            return "https://ecn.t" + bsub + ".tiles.virtualearth.net/tiles/"
                 + bkind + tileQuadKey(txNum, tyNum, zoom) + "." + bext + "?g=1"
        }
        // 高德（默认；未知值已在 normalizeMapSource 归一）
        var srv = (txNum + tyNum) % 4 + 1
        if (mapSource === "gaode_sat")
            return "https://webst0" + srv + ".is.autonavi.com/appmaptile?style=6&x=" + txNum + "&y=" + tyNum + "&z=" + zoom
        return "https://webrd0" + srv + ".is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x=" + txNum + "&y=" + tyNum + "&z=" + zoom
    }

    // ---- 测距方位角（真北大圆初始方位，度 0-360）----
    // 与 distanceM 同源使用（haversine 的伴随量）：航向对齐靠它。
    function bearingDeg(lat1, lon1, lat2, lon2) {
        var f1 = lat1 * Math.PI / 180.0, f2 = lat2 * Math.PI / 180.0
        var dl = (lon2 - lon1) * Math.PI / 180.0
        var y = Math.sin(dl) * Math.cos(f2)
        var x = Math.cos(f1) * Math.sin(f2) - Math.sin(f1) * Math.cos(f2) * Math.cos(dl)
        return (Math.atan2(y, x) * 180.0 / Math.PI + 360.0) % 360.0
    }

    // ---- 比例尺（QGC 式，左下）----
    // 米/像素随中心纬度与 zoom 变化（Web Mercator 性质）；1-2-5 序列取
    // 不超过 120px 的最大刻度。旋转不影响比例（刚体变换）。
    readonly property real mapMetersPerPixel:
        156543.03392 * Math.cos(containerToMapPoint(mapContainer.width / 2,
                                                    mapContainer.height / 2)[0] * Math.PI / 180.0)
        / Math.pow(2, mapZoom)
    function scaleBarMeters(mpp) {
        if (!(mpp > 0)) return 0
        var raw = 120 * mpp
        var pow = Math.pow(10, Math.floor(Math.log(raw) / Math.LN10))
        var cands = [5, 2, 1]
        for (var i = 0; i < cands.length; ++i)
            if (pow * cands[i] <= raw) return pow * cands[i]
        return pow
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
    // 当前查看的曲线图：0 飞行 / 1 电池 / 2 链路 / 3 振动（2026-10-22 用户"尽量不要
    // 滑动查看"——三图纵滚换为切换查看，单图占满视口判读性更好；查看态
    // 不持久化，重启回到第一张。2026-10-23 L3 增第四图"振动"）
    property int chartIndex: 0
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
    // L3 机体振动：VIBRATION 三轴原值（m/s²）。序列色沿用飞行图三色系
    //（accent/warning/success），同一色系跨图同语义不新增色板
    property var chartVibFields: [
        { key: "vibx", name: "X", color: Theme.accent,  unit: "m/s²", axis: "l" },
        { key: "viby", name: "Y", color: Theme.warning, unit: "m/s²", axis: "l" },
        { key: "vibz", name: "Z", color: Theme.success, unit: "m/s²", axis: "l" }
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
        // 每机呼号（机群，2026-11-06）：JSON 对象 {"3":"测绘机A"}，sysid → 别名。
        // "" = 未配置（显示"飞机 N"）；损坏 JSON 静默回空不卡启动。
        // 与 fleetVideoJson 同库同惯例（每机一份，跟着 sysid 走）。
        property string fleetCallsignsJson: ""
        // ---- 机群设置（2026-11-06 设置页「机群」分类）----
        // 低电告警阈值（%）：低电 fatal 告警与电池余量盘红档共用本值
        //（范围 10~40，设置页 IntValidator 夹紧；损坏/越界按默认 20 走）。
        property int fleetLowBatteryPct: 20
        // 他机任务轮询间隔（秒，15~300）：只在他机在线时运行，
        // 回答"各机飞控里现在装的是什么"，不需要秒级。
        property int fleetScanIntervalSec: 60
        // 机群面板显示字段（默认电压/相对高度/距Home 开、链路质量关）：
        // 面板只有 280px 宽，RSSI 又常因电台未上报而无效——默认只留
        // 最有决策价值的三个读数，其余按需打开。
        property bool fleetShowVoltage: true
        property bool fleetShowAlt: true
        property bool fleetShowHome: true
        property bool fleetShowRadio: false
        // 录像容量预算（MB，2026-11-06 设置页「视频回放」）：录像器每次
        // 起录前按它清理最旧录像。默认 2048 沿用原硬编码；设置页写入后
        // 即时推到 recorder.budgetMb（C++ 侧夹紧 64~32768）。
        property int videoRecordBudgetMb: 2048
        // 主题偏好持久化（P2 双主题 + 柔雾第三主题）：-1 从未手动选过
        //（跟随系统）/ 0 深色 / 1 浅色 / 2 柔雾（Catppuccin Frappé）。
        // 读写走显式赋值（与 chartWindowSec 同一套惯例）
        property int themeMode: -1
        // ---- 系统设置页新增（P4）：与 SettingsPage.qml 共用本对象 ----
        // 触摸模式覆盖：-1 自动 / 1 强制开 / 0 强制关（见 touchMode 注释）
        property int touchModeOverride: -1
        // 默认底图源（QGC 式多源 2026-11-05；2026-11-12 收敛为六源）：
        // 见 root.mapSourceOptions（gaode/google/bing 各两档）。
        // 运行态是 root.mapSource，本键只做启动恢复与持久化（onMapSourceChanged
        // 落盘）。旧键 mapSatellite（bool）保留声明作一次性迁移读源：mapSource
        // 为空（老版本用户）时按它回推，不丢偏好。
        property bool mapSatellite: false
        property string mapSource: ""
        // 地图占屏比例（2026-11-05 用户要求"优化布局"）：0.5 对半（默认，
        // 沿用 2026-10-15 机群改版的定稿）/ 0.6 地图略大 / 0.66 地图优先。
        // 只影响非全屏态的主布局两列宽度；全屏/互换态各自独占，不参与。
        // 写在设置页「通用」分类，改后即时生效（绑定自动重算）。
        property real mapWidthRatio: 0.5
        // 记住地图位置：开启时拖动/缩放/跟随引起的视野变化防抖落盘，
        // 启动时恢复；关闭则每次回到默认视野
        property bool rememberMapView: true
        property real savedCenterLat: 39.9042
        property real savedCenterLon: 116.4074
        property int savedMapZoom: 15
        // UDP 链路端口集（2026-10-26 路线 B 多链路）：JSON 数组如
        // "[14550,14551]"，设置页增删 UDP 链路即同步写。"" = 未配置
        //（沿用 main.cpp 启动默认端口，启动校正跳过）；"[]" = 用户明确
        // 清空（同样只留启动默认，跳过增删）；损坏 JSON 静默回默认不卡启动
        property string mavlinkUdpPortsJson: ""
        // 数传链路传输方式（2026-10-22 串口链路；路线 B 后串口与 UDP
        // 并存，本键仅作"上次使用串口"的启动恢复判据）：
        // 串口档记录端口名与波特率（8N1 无流控固定，不持久化进阶参数）
        property string mavlinkTransport: "udp"
        property string mavlinkSerialName: ""
        property int mavlinkBaud: 57600
        // 串口自动识别（QGC autoconnect 惯例）：UDP 未连上心跳时后台
        // 试探 USB 串口飞控，插入即连接（设置页开关）
        property bool mavlinkAutoConnect: true
        // UDP 来源白名单（2026-10-27 评审【中】项）：JSON 数组如
        // ["192.168.1.20"]，仅清单内来源的数据报被接受（防同网段伪造
        // 心跳抢占指令目标）；"" = 未配置（自动学习，SITL 对接便利）；
        // "[]" = 用户明确清空（同样不限制）。MAVLINK_PEER 环境变量是
        // 更严的单源锁定，同时存在时以锁定为准。损坏 JSON 静默不限制
        property string mavlinkSourceWhitelistJson: ""
        // 数据字号档（P-typeset）：0 紧凑 / 1 标准 / 2 大字（强光/低视力）。
        // 经 Theme.dataScale 作用于全部数据面板文字（遥测/告警/徽章/看板）
        property int dataTextScale: 1
        // 减少动效（无障碍/低配机降载）：开启后入场/切换/抽屉/归位动画瞬时，
        // 告警呼吸、仪表平滑与颜色反馈保留（状态传达不可去）。经 Theme 注入。
        property bool reduceMotion: false
        // 详情页模块显示偏好（P-distill 后迁移模块的可见性开关）：
        // 关闭 = 该模块不渲染（非仅隐藏——省 Canvas/图表开销）。
        // 电池对比条另有 ≥2 电池门控，两条件 AND。
        // showFleetSection 已退役（2026-10-20 设计图定稿：详情仅四卡，
        // 机队节删除，多机切换由机群列承载；2026-11-10 动力电池卡
        // 整合进视频区右列电池余量块）。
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
            link: root._cleanFieldDefs(root.chartLinkFields),
            vib: root._cleanFieldDefs(root.chartVibFields)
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
                if (cfg.vib  && cfg.vib.length)  root.chartVibFields  = cfg.vib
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
                link: root.chartLinkFields,
                vib: root.chartVibFields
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
        if (p.fields.vib  && p.fields.vib.length)  root.chartVibFields  = p.fields.vib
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
                     ? v.radioRemoteRssi : null,
            // L3 机体振动：VIBRATION 三轴原值。无数据/过期存 null 断线，
            // 不画 0 假线（真实状态优先）
            vibx: v && v.vibrationValid ? v.vibrationX : null,
            viby: v && v.vibrationValid ? v.vibrationY : null,
            vibz: v && v.vibrationValid ? v.vibrationZ : null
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
                s.remrssi === null ? "" : s.remrssi,
                s.vibx === null ? "" : s.vibx,
                s.viby === null ? "" : s.viby,
                s.vibz === null ? "" : s.vibz
            ])
        }
        var stamp = Qt.formatDateTime(new Date(), "yyyyMMdd_HHmmss")
        chartExporter.exportCsv(
            chartExporter.defaultDir() + "/telemetry_" + stamp + ".csv",
            ["time", "alt_rel_m", "ground_speed_ms", "climb_ms",
             "voltage_v", "remaining_pct", "rssi_pct", "remote_rssi_pct",
             "vib_x_ms2", "vib_y_ms2", "vib_z_ms2"],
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

    // 遥测刷新合并定时器（120ms）：高频信号只置脏，真正重建在这里做
    Timer {
        id: telemetryCoalesceTimer
        interval: 120
        repeat: false
        onTriggered: {
            if (!root._telemetryDirty) return
            root._telemetryDirty = false
            root.refreshTelemetryModelsNow()
        }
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

    // ---- 航点编辑撤销/重做（P1 2026-11-04）----
    // 快照栈：每次结构性编辑**前**推入当时整条航线（上限 20——"刚改错"
    // 的回溯窗口足够，栈深不会无限吃内存）。快照只含任务字段
    // （cmd/lat/lon/alt），seq 由索引重建，与 renumberMission 语义一致。
    // 拖拽是连续 setProperty，只在首次越阈时记一次（见地图 wpMouse）。
    property var missionUndoStack: []
    property var missionRedoStack: []
    function missionSnapshot() {
        var out = []
        for (var i = 0; i < missionModel.count; ++i) {
            var w = missionModel.get(i)
            out.push({ cmd: Number(w.cmd), lat: Number(w.lat),
                       lon: Number(w.lon), alt: Number(w.alt) })
        }
        return out
    }
    // 编辑动作开头调用。新编辑使 redo 栈失效（分叉语义，与通用编辑器一致）。
    function pushMissionUndo() {
        var stack = root.missionUndoStack.slice()
        stack.push(root.missionSnapshot())
        if (stack.length > 20) stack.shift()
        root.missionUndoStack = stack
        root.missionRedoStack = []
    }
    // 应用快照（撤销/重做/外部载入共用）：seq 按索引重建，选中态清空
    function applyMissionList(list) {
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
    function undoMission() {
        var stack = root.missionUndoStack
        if (stack.length === 0) return
        var redo = root.missionRedoStack.slice()
        redo.push(root.missionSnapshot())
        root.missionRedoStack = redo
        root.missionUndoStack = stack.slice(0, stack.length - 1)
        root.applyMissionList(stack[stack.length - 1])
    }
    function redoMission() {
        var stack = root.missionRedoStack
        if (stack.length === 0) return
        var undo = root.missionUndoStack.slice()
        undo.push(root.missionSnapshot())
        if (undo.length > 20) undo.shift()
        root.missionUndoStack = undo
        root.missionRedoStack = stack.slice(0, stack.length - 1)
        root.applyMissionList(stack[stack.length - 1])
    }

    function addWaypointAt(lat, lon) {
        pushMissionUndo()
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
        pushMissionUndo()
        missionModel.remove(selectedWaypoint - 1)
        // 删除后重排序号 —— MAVLink 的 seq 必须连续，否则上传飞控会失败
        renumberMission()
        missionRevision++
        selectedWaypoint = -1
    }

    // 插入航点（P1）：选中点与下一点的中点，继承前一点高度。
    // 末点没有"下一点"，按钮在 QML 侧只对该区间开放（不猜延长方向）。
    function insertWaypointAtMidpoint() {
        if (selectedWaypoint < 1 || selectedWaypoint >= missionModel.count) return
        var a = missionModel.get(selectedWaypoint - 1)
        var b = missionModel.get(selectedWaypoint)
        pushMissionUndo()
        missionModel.insert(selectedWaypoint, {
            seq: selectedWaypoint + 1,
            cmd: 16,
            lat: (Number(a.lat) + Number(b.lat)) / 2,
            lon: (Number(a.lon) + Number(b.lon)) / 2,
            alt: Number(a.alt)
        })
        renumberMission()
        missionRevision++
        selectedWaypoint = selectedWaypoint + 1   // 插入后选中新点
    }

    // 任务末项是否已有收尾（返航/降落）——闭环判定与起飞前提示共用。
    // RTL(20)/LAND(21) 都会让任务在飞控侧显式结束，而不是停在
    // MIS_DONE_BEHAVE（默认悬停）。
    function missionHasLandingTail() {
        var rev = missionRevision   // 显式依赖（ListModel.get 不建绑定）
        if (missionModel.count === 0) return false
        var last = missionModel.get(missionModel.count - 1)
        return Number(last.cmd) === 20 || Number(last.cmd) === 21
    }

    // 一键闭环收尾（2026-11-13 用户需求）：末尾追加 RTL(cmd 20)，执行到
    // 该项时飞控回 Home 并自动降落——形成"起飞点 → 巡检 → 回 Home 降落"
    // 的闭环。锚点选 Home（用户决策）：RTL 由飞控使用实时 Home，不依赖
    // 规划时抓取的坐标；任务里的坐标只用于地图画出闭环段，Home 无效时
    // 退回末点坐标，避免图上连到 (0,0)。
    function appendHomeReturn() {
        if (missionModel.count === 0) return
        if (missionHasLandingTail()) return
        pushMissionUndo()
        var lastWp = missionModel.get(missionModel.count - 1)
        missionModel.append({
            seq: missionModel.count + 1,
            cmd: 20,
            lat: root.homeValid ? root.homeLat : Number(lastWp.lat),
            lon: root.homeValid ? root.homeLon : Number(lastWp.lon),
            alt: Number(lastWp.alt)
        })
        missionRevision++
        selectedWaypoint = missionModel.count
    }

    // 居中选中航点（P1）：mapCenter 是瓦片空间（基准随底图源），业务坐标
    // 是 WGS84 —— 必须经基准转换，否则国内偏数百米（见坐标系双基准）。
    // 跟随中先关闭，否则地图会被拉回飞机位置（看起来"没生效"）。
    function centerOnSelectedWaypoint() {
        if (selectedWaypoint < 1 || selectedWaypoint > missionModel.count) return
        var w = missionModel.get(selectedWaypoint - 1)
        var g = root.tileIsGcj ? Coords.wgsToGcj(Number(w.lat), Number(w.lon))
                               : [Number(w.lat), Number(w.lon)]
        if (root.followVehicle) root.followVehicle = false
        root.mapCenterLat = g[0]
        root.mapCenterLon = g[1]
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

    // Esc 逐层退出（P0，2026-11-04）：弹层由各自 CloseOnEscape 处理，
    // 这里只处理窗口级层：设置页 → 视频全屏 → 地图全屏 → 内容互换 →
    // 测距工具 → 航线编辑模式。一次一层，避免一按全关。
    function escapeWindowLayers() {
        if (settingsPage.visible) { settingsPage.visible = false; return }
        if (root.videoFullscreen) { root.videoFullscreen = false; return }
        if (root.mapFullscreen) { root.mapFullscreen = false; return }
        if (root.contentSwapped) { root.contentSwapped = false; return }
        if (root.measureMode) {
            root.measureMode = false
            root.clearMeasure()
            return
        }
        if (root.targetPointMode) {
            root.targetPointMode = false
            return
        }
        if (root.reconAreaMode) {
            root.reconAreaMode = false
            root.reconSelecting = false
            root.reconPreviewRev++
            return
        }
        if (root.waypointEditMode) {
            root.waypointEditMode = false
            waypointEditButton.checked = false
            root.selectedWaypoint = -1
        }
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
        pushMissionUndo()
        missionModel.setProperty(selectedWaypoint - 1, "cmd", c)
        missionRevision++
    }

    // 高度范围 0..1000m。设上限不是偷懒：多旋翼相对高度输错一位数
    // （比如想输 100 打成 1000）在真实作业里是能出事的。
    function stepSelectedAlt(d) {
        if (selectedWaypoint < 1) return
        var cur = Number(missionModel.get(selectedWaypoint - 1).alt)
        var v = Math.max(0, Math.min(1000, cur + d))
        // 已到边界时不产生历史项（避免"按了没变"也进撤销栈）
        if (v === cur) return
        pushMissionUndo()
        missionModel.setProperty(selectedWaypoint - 1, "alt", v)
        missionRevision++
    }

    // 选中航点键盘微调（Ctrl+方向 = 1m，Ctrl+Shift = 10m）。地图交互以
    // 指针为主，但精密规划与无鼠标环境需要键盘等价操作；经纬度换算用
    // 纬度相关的米/度系数（经度随纬度收缩），并沿用拖拽的钳制/回卷规则。
    function nudgeSelectedWaypoint(dLatM, dLonM) {
        if (selectedWaypoint < 1 || selectedWaypoint > missionModel.count) return
        var idx = selectedWaypoint - 1
        var w = missionModel.get(idx)
        var lat = Number(w.lat) + dLatM / 111320.0
        lat = Math.max(-85.0, Math.min(85.0, lat))
        var cosLat = Math.max(0.1, Math.cos(lat * Math.PI / 180.0))
        var lon = Number(w.lon) + dLonM / (111320.0 * cosLat)
        lon = ((lon + 180.0) % 360.0 + 360.0) % 360.0 - 180.0
        pushMissionUndo()
        missionModel.setProperty(idx, "lat", lat)
        missionModel.setProperty(idx, "lon", lon)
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

    // 两份航线的点数差异（P1 下载预览）：按索引逐点比较 cmd/经纬度/高度，
    // 一方多出的点也计为不同。容差=坐标 1e-7°（约 1cm）、高度 0.01m——
    // 飞控回传的浮点格式与本地存储精度不同，避免"同一航线报全不同"。
    function missionDiffCount(a, b) {
        var n = 0
        var maxN = Math.max(a.length, b.length)
        for (var i = 0; i < maxN; ++i) {
            var x = a[i]
            var y = b[i]
            if (!x || !y) { n++; continue }
            if (Number(x.cmd) !== Number(y.cmd)
                    || Math.abs(Number(x.lat) - Number(y.lat)) > 1e-7
                    || Math.abs(Number(x.lon) - Number(y.lon)) > 1e-7
                    || Math.abs(Number(x.alt) - Number(y.alt)) > 0.01)
                n++
        }
        return n
    }

    // 外部内容整条替换本地航线（载入文件/下载覆盖）：先记快照，
    // Ctrl+Z 可回到替换前（"下载覆盖误点了也能退回"）。
    function replaceMission(list) {
        pushMissionUndo()
        applyMissionList(list)
    }

    // ---- 飞控任务线快照（2026-10-31 双线区分）----
    // _fcRoute = 上次上传/下载成功瞬间的飞控任务内容（绿实线）。本地草稿
    // （missionModel，蓝实线）此后再编辑就会与绿线分叉——"未上传的修改"
    // 直接看两条线的差异，不靠猜测。清除飞控任务成功后清空（飞控确实
    // 没有任务了，留绿线是过期快照）。切机即清（新机的飞控任务未知）。
    property var _fcRoute: []
    property int fcRouteRev: 0
    // 快照 list（missionToVariantList / 下载 waypoints 同构 [{lat,lon,...}]）
    // 为飞控线点集；零坐标项跳过（home 占位/坏项不画上地图）
    function snapshotFcRoute(list) {
        var pts = []
        for (var i = 0; i < list.length; ++i) {
            var w = list[i]
            if (Number(w.lat) !== 0 || Number(w.lon) !== 0)
                pts.push({ lat: Number(w.lat), lon: Number(w.lon) })
        }
        root._fcRoute = pts
        root.fcRouteRev++
    }
    // 清除飞控任务与设置当前航点共用 commandState——用挂起标记区分"这次
    // 成功是清除"（设置当前航点成功不得清飞控线）
    property bool _clearMissionPending: false

    // ---- 其他在线机的草稿航线（2026-10-31 多机同屏）----
    // 每架机一条虚线，颜色 = Theme.droneColor(sysid)（与机标识别色同源）。
    // 数据源 = missions/<sysid>/_draft 草稿文件（只读快照，不碰飞控）——
    // 该机作为当前机被编辑后切走时，接力落盘的草稿即此处内容。
    // 仅在线机：离线机的陈旧草稿画出来会误导（不代表飞控实况）。
    property var _otherRoutes: []
    property int otherRoutesRev: 0
    function refreshOtherRoutes() {
        var routes = []
        for (var i = 0; i < droneModel.count; ++i) {
            var m = droneModel.get(i)
            var sysid = Number(m.sysid)
            if (!m.online || sysid === 0 || sysid === root.activeDroneSysid)
                continue
            var key = String(sysid)
            if (!missionFile.hasDraft(key))
                continue
            var list = missionFile.loadWpl(key, "_draft")
            var pts = []
            for (var j = 0; j < list.length; ++j) {
                var w = list[j]
                if (Number(w.lat) !== 0 || Number(w.lon) !== 0)
                    pts.push([Number(w.lon), Number(w.lat)])
            }
            if (pts.length >= 2)
                routes.push({ sysid: sysid, points: pts })
        }
        root._otherRoutes = routes
        root.otherRoutesRev++
    }

    // ---- 他机飞控任务快照（2026-11-06 机群）----
    // 与上面的 _otherRoutes（本地草稿文件）是两回事：这份是**从各机飞控
    // 实际读回来的任务内容**（MISSION_REQUEST_LIST 轮询，经
    // MissionControl::downloadMissionFor → fleetMissionReceived）。
    // 地图优先显示真实任务（识别色实线）；没有快照的机才退回草稿虚线。
    // 一次只扫一台（MissionControl 状态机单套 + busy 互斥 + 应答过滤只认
    // 单一 target sysid），因此用队列串行推进。
    property var _otherFcRoutes: []      // [{ sysid, points: [[lon,lat]...] }]
    property int otherFcRev: 0
    property var _fleetScanQueue: []

    function fcRouteFor(sysid) {
        var rev = root.otherFcRev        // 显式读依赖（JS 数组不建绑定）
        for (var i = 0; i < _otherFcRoutes.length; ++i)
            if (_otherFcRoutes[i].sysid === sysid) return _otherFcRoutes[i]
        return null
    }

    // 收到某机任务：写快照（航点少于 2 视为该机任务已清空，移除记录）。
    // 坐标是 WGS84（与草稿同基准），绘制时统一走 mapPointUnrotated。
    function upsertFcRoute(sysid, waypoints) {
        var pts = []
        for (var i = 0; i < waypoints.length; ++i) {
            var w = waypoints[i]
            var lat = Number(w.lat), lon = Number(w.lon)
            if (lat === 0 && lon === 0) continue      // home 占位/坏项不画
            pts.push([lon, lat])
        }
        var list = _otherFcRoutes.slice()
        var found = -1
        for (var j = 0; j < list.length; ++j)
            if (list[j].sysid === sysid) { found = j; break }
        if (pts.length >= 2) {
            var rec = { sysid: sysid, points: pts }
            if (found >= 0) list[found] = rec
            else list.push(rec)
        } else if (found >= 0) {
            list.splice(found, 1)
        }
        _otherFcRoutes = list
        otherFcRev++
    }

    // 扫描一轮：重建队列（在线且非当前机），并清掉已离线机的陈旧快照。
    // 离线机的任务快照留着会被误读成"它还在按这个任务飞"。
    // 存活集合必须含当前机：缓存是"各机真实任务"的全局底账，清理判据是
    // 离线而非"是否当前机"——把当前机当离线清掉会导致切机后本机任务线
    // 消失（2026-11-13 实测：三机航线全上传，每次切机只剩两条）。
    function scanFleetMissions() {
        if (typeof missionControl === "undefined") return
        var alive = {}
        var q = []
        for (var i = 0; i < droneModel.count; ++i) {
            var m = droneModel.get(i)
            var sid = Number(m.sysid)
            if (!m.online || sid <= 0) continue
            alive[sid] = true
            if (sid === root.activeDroneSysid) continue
            q.push(sid)
        }
        // 清理离线机的快照
        var kept = []
        for (var k = 0; k < _otherFcRoutes.length; ++k)
            if (alive[_otherFcRoutes[k].sysid]) kept.push(_otherFcRoutes[k])
        if (kept.length !== _otherFcRoutes.length) {
            _otherFcRoutes = kept
            otherFcRev++
        }
        _fleetScanQueue = q
        pumpFleetScan()
    }

    // 串行推进：MissionControl 忙就等 stateChanged 再回来（见下方 Connections）
    function pumpFleetScan() {
        if (_fleetScanQueue.length === 0) return
        if (!missionControl || missionControl.busy) return
        var sid = _fleetScanQueue[0]
        _fleetScanQueue = _fleetScanQueue.slice(1)
        // 该机不可达（链路未绑定/无状态对象）：跳过，继续下一台。
        // Qt.callLater 避免在信号处理栈内深递归
        if (!missionControl.downloadMissionFor(sid))
            Qt.callLater(root.pumpFleetScan)
    }

    // 机群任务轮询接线（2026-11-06）：
    //   fleetMissionReceived → 存该机快照；
    //   stateChanged 且 busy 落回 false → 推进队列下一台。
    // 轮询周期可配（设置页「机群」，默认 60 秒，15~300）：任务不是高频
    // 变化量，轮询只为回答"现在各机飞的是什么"，不需要秒级。
    // 只在存在他机时运行，无他机零开销；首次出现他机时立即扫一轮
    //（不等第一个周期）。
    Connections {
        target: missionControl
        ignoreUnknownSignals: true
        onFleetMissionReceived: root.upsertFcRoute(sysid, waypoints)
        // 多机任务分配收口（2026-11-12）：成功/失败/取消/超时都会到这里，
        // 串行队列靠它推进下一架；成功后立即点亮该机地图任务线，
        // 不必等 60s 机群任务轮询。
        onFleetMissionUploaded: {
            var idx = root.taskAssignRowIndex(sysid)
            if (idx >= 0) taskAssignModel.setProperty(idx, "state", ok ? 2 : 3)
            root.taskAssignDone++
            if (!ok) root.taskAssignFailed++
            root.taskAssignStatusText = ok
                ? (root.fleetAliasOr(sysid) + " 下发成功")
                : (root.fleetAliasOr(sysid) + " 下发失败：" + message)
            if (ok) root.upsertFcRoute(sysid, root.taskAssignWaypoints)
            Qt.callLater(root.pumpTaskAssignQueue)
        }
        // busy 落回 false 时两条串行队列都推进一次：机群任务扫描与
        // 任务分配共用 MissionControl，单推一条会让另一条在占用后卡死。
        onStateChanged: {
            if (!missionControl.busy) {
                root.pumpFleetScan()
                root.pumpTaskAssignQueue()
            }
        }
    }
    Timer {
        id: fleetScanTimer
        interval: Math.max(15, appSettings.fleetScanIntervalSec) * 1000
        repeat: true
        running: root.otherTrailActive
        onTriggered: root.scanFleetMissions()
    }
    onOtherTrailActiveChanged: {
        if (otherTrailActive) root.scanFleetMissions()
    }

    // ---- 链路页"多链路总览"数据（2026-11-11 路线 B 实况）----
    // 与设置页链路卡同源（linksSnapshot 指纹 diff）；当前机绑定链路经
    // linkIdForSysid（Q_INVOKABLE 不建绑定依赖——与快照同一 Timer 命令式
    // 刷新，照 SettingsPage 惯例）。刷新门控 = 详情页"链路"页签可见：
    // 不可见零开销（快照只拼几条字符串，但空转也是浪费）。绑定换链路、
    // 收包计数增长都落在 1s 轮询粒度——链路页是监视语境，足够。
    property var _linkRows: []
    property string _boundLinkId: ""
    property string _lastLinkOverviewKey: ""
    function refreshLinkOverview() {
        var snap = linkManager.linksSnapshot()
        var key = ""
        for (var i = 0; i < snap.length; ++i) {
            var l = snap[i]
            key += l.id + "|" + l.state + "|" + l.primary + "|" + l.peerText
                 + "|" + Number(l.packetsReceived)
                 + "|" + Number(l.packetsDropped) + ";"
        }
        var bound = String(vehicleRegistry.linkIdForSysid(root.activeDroneSysid))
        key += "bound=" + root.activeDroneSysid + "=" + bound
        if (key !== root._lastLinkOverviewKey) {
            root._lastLinkOverviewKey = key
            root._linkRows = snap
            root._boundLinkId = bound
        }
    }
    Timer {
        id: linkOverviewTimer
        interval: 1000
        repeat: true
        running: detailTabs.currentIndex === 2
        onTriggered: root.refreshLinkOverview()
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

    // 机群复制航线（P1 2026-11-04）：把当前编辑的航线写成**目标机**的草稿
    // 文件（切到该机即恢复），并重建他机虚线。只写草稿文件，不碰目标机飞控
    // 任务——"复制"不等于"上传"，上传仍要切到该机后显式操作。
    function copyRouteToFleetVehicle(sysid) {
        if (sysid <= 0 || missionModel.count === 0) return
        var n = missionModel.count
        if (!saveMissionAs("_draft", String(sysid))) return
        root.refreshOtherRoutes()
        fleetPanel.notice = "已复制 " + n + " 个航点到 " + root.fleetAliasOr(sysid) + " 的草稿"
    }

    // ---- 多机任务分配（2026-11-12 任务规划与监控增量）----
    // 把当前编辑航线批量下发到勾选的在线机。MissionControl 一次只传一架
    //（单套状态机 + busy 互斥 + 应答过滤只认单一 target sysid），QML 侧
    // 用串行队列推进；每架的收口都经 fleetMissionUploaded（成功/失败/
    // 取消/超时都发），失败继续下一架，最后汇总。
    property bool taskAssignRunning: false
    property var taskAssignQueue: []
    property var taskAssignWaypoints: []
    property int taskAssignDone: 0
    property int taskAssignFailed: 0
    property int taskAssignSelected: 0
    property string taskAssignStatusText: ""
    // 任务来源文案（当前航线 / 目标点 / 侦察区域航线），对话框顶部展示
    property string taskAssignSourceText: ""

    function taskAssignRowIndex(sysid) {
        for (var i = 0; i < taskAssignModel.count; ++i)
            if (Number(taskAssignModel.get(i).sysid) === Number(sysid)) return i
        return -1
    }

    function countTaskAssignSelected() {
        var n = 0
        for (var i = 0; i < taskAssignModel.count; ++i) {
            var m = taskAssignModel.get(i)
            if (m.online && m.checked) n++
        }
        root.taskAssignSelected = n
    }

    // checkedAll：undefined = 保持在线机全勾（打开对话框的默认）
    function rebuildTaskAssignModel(checkedAll) {
        taskAssignModel.clear()
        for (var i = 0; i < droneModel.count; ++i) {
            var m = droneModel.get(i)
            var sid = Number(m.sysid)
            if (sid <= 0) continue
            var online = Boolean(m.online)
            var checked = online && (checkedAll === undefined ? true : checkedAll)
            taskAssignModel.append({
                sysid: sid,
                label: root.fleetAliasOr(sid),
                mode: m.callsign,          // 历史命名：此角色装飞行模式中文名
                online: online,
                isCurrent: sid === root.activeDroneSysid,
                checked: checked,
                state: 0
            })
        }
        root.countTaskAssignSelected()
    }

    function openTaskAssignDialog() {
        root.openTaskAssignDialogFor(root.missionToVariantList(),
            root.currentDroneLabel + " 的当前航线 · "
            + missionModel.count + " 航点")
    }

    // 通用入口：任务来源可以是当前航线、目标点或侦察区域生成的航线。
    // 打开即快照 waypoints（对话框是模态的，期间不会改源，但快照让
    // "关闭对话框后继续编辑"不影响已排队下发）。
    function openTaskAssignDialogFor(waypoints, sourceText) {
        root.taskAssignWaypoints = waypoints
        root.taskAssignSourceText = sourceText
        root.taskAssignRunning = false
        root.taskAssignQueue = []
        root.taskAssignDone = 0
        root.taskAssignFailed = 0
        root.taskAssignStatusText = ""
        // 默认不勾选：向多架飞机下发任务是控制类操作，必须由操作员
        // 逐架确认（"全选在线"一键勾选仍可用）
        root.rebuildTaskAssignModel(false)
        fleetTaskAssignDialog.open()
    }

    function startTaskAssign() {
        if (root.taskAssignRunning) return
        if (root.taskAssignWaypoints.length === 0) {
            root.taskAssignStatusText = "没有可分配的任务"
            return
        }
        var targets = []
        for (var i = 0; i < taskAssignModel.count; ++i) {
            var m = taskAssignModel.get(i)
            if (m.online && m.checked) {
                targets.push(Number(m.sysid))
                taskAssignModel.setProperty(i, "state", 0)
            }
        }
        if (targets.length === 0) {
            root.taskAssignStatusText = "请先勾选目标飞机"
            return
        }
        root.taskAssignRunning = true
        root.taskAssignQueue = targets
        root.taskAssignDone = 0
        root.taskAssignFailed = 0
        root.taskAssignStatusText = "准备向 " + targets.length + " 架飞机下发任务"
        root.pumpTaskAssignQueue()
    }

    function pumpTaskAssignQueue() {
        if (!root.taskAssignRunning) return
        if (root.taskAssignQueue.length === 0) {
            // 队列空但 MissionControl 仍忙 = 最后一架还在传（或他机扫描
            // 占用），此时不能宣告完成；等 busy 落回 false 再走这里。
            if (missionControl.busy) return
            root.taskAssignRunning = false
            var okCount = root.taskAssignDone - root.taskAssignFailed
            root.taskAssignStatusText = "下发完成：成功 " + okCount
                                       + " 架，失败 " + root.taskAssignFailed + " 架"
            // 立即刷新他机任务快照：地图优先画真实任务，不必等 60s 轮询
            root.scanFleetMissions()
            return
        }
        if (missionControl.busy) return
        var sid = root.taskAssignQueue[0]
        root.taskAssignQueue = root.taskAssignQueue.slice(1)
        var idx = root.taskAssignRowIndex(sid)
        if (idx >= 0) taskAssignModel.setProperty(idx, "state", 1)
        root.taskAssignStatusText = "正在向 " + root.fleetAliasOr(sid) + " 下发…"
        if (!missionControl.uploadMissionFor(sid, root.taskAssignWaypoints)) {
            // 同步门禁拒绝（链路未绑定/心跳无效/忙）：按失败收口，继续下一架
            if (idx >= 0) taskAssignModel.setProperty(idx, "state", 3)
            root.taskAssignDone++
            root.taskAssignFailed++
            root.taskAssignStatusText = root.fleetAliasOr(sid) + " 下发失败："
                                       + missionControl.statusText
            Qt.callLater(root.pumpTaskAssignQueue)
        }
    }

    function doLoadMission(name) {
        if (!name) return
        var list = missionFile.loadWpl(currentDroneKey, name)
        if (list.length > 0) {
            replaceMission(list)
            missionNameField.text = name
        }
    }

    // QGC .plan 双向（P1 2026-11-04）：Design 文件与 WPL 共用名称字段。
    // 写入 Home 的规则与 WPL 一致（无 Home 数据时用第一个航点顶替并提示）。
    function doSavePlan() {
        if (missionModel.count === 0) return
        var fallback = !homeValid
        var hLat = homeValid ? homeLat : Number(missionModel.get(0).lat)
        var hLon = homeValid ? homeLon : Number(missionModel.get(0).lon)
        missionFile.savePlan(currentDroneKey, missionNameField.text,
                             missionToVariantList(), hLat, hLon, fallback)
    }

    function doLoadPlan(name) {
        if (!name) return
        var list = missionFile.loadPlan(currentDroneKey, name)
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
        // 草稿记录"当前编辑态"：删光航点也是编辑态（=清空草稿）。
        // 走 saveMissionAs 会被 count===0 拦截（具名保存拒存空文件是
        // 合理的），_draft 滞留旧内容 → 重开后复活已删除的航线（实测 bug）
        if (missionModel.count === 0) {
            missionFile.removeDraft(key)
            return
        }
        saveMissionAs("_draft", key)
    }
    function saveDraft() {
        saveDraftAs(currentDroneKey)
    }

    function restoreDraft() {
        if (!missionFile.hasDraft(currentDroneKey)) return
        var list = missionFile.loadWpl(currentDroneKey, "_draft")
        // 草稿恢复是"打开现场的既成内容"，不算一次编辑：不记撤销快照
        //（否则启动后 Ctrl+Z 会把刚开始的航线清空，语义反直觉）。
        if (list.length > 0)
            applyMissionList(list)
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
    // Timer，防止同一份内容稍后又被写给新机。新机没有草稿时的分流见下方
    // onCurrentDroneKeyChanged（unassigned 接力保留 / 真机→真机清空）。
    // _draftKeyOwner 在 Component.onCompleted 里初始化为启动时的 key，
    // 之前的 key 变化（实际上不会有）不落盘。
    property string _draftKeyOwner: ""
    onCurrentDroneKeyChanged: {
        draftTimer.stop()
        if (_draftKeyOwner !== "")
            saveDraftAs(_draftKeyOwner)
        // 旧上下文是否真机：unassigned 是"办公室规划"态，不算真机
        var fromRealVehicle = _draftKeyOwner !== "" && _draftKeyOwner !== "unassigned"
        _draftKeyOwner = currentDroneKey
        // 新机有草稿 → 恢复该机自己的航线。无草稿时分流（2026-10-27
        // 串机 bug 修复）：
        //   · 旧上下文 unassigned → 保留编辑内容：保住"先规划、连机后
        //     上传"的流程（规划的内容跟着进第一架连接的机）；
        //   · 旧上下文是另一架真机 → 清空开新航线。保留旧机航线会让
        //     操作员在新机语境里无意上传（A 的航线传给 B/C = 三机同一
        //     航线，实测 bug）。想把 A 的航线复制给 B：切到 B 后点
        //     "从飞控下载"，下载完成自动落 B 的草稿。
        if (missionFile.hasDraft(currentDroneKey)) {
            restoreDraft()
        } else if (fromRealVehicle) {
            missionModel.clear()
            missionRevision++
            selectedWaypoint = -1
        }
        // 双线与多机航线的切机收尾（2026-10-31）：飞控线是按机的快照。
        // 新机若已有轮询带回的任务快照（_otherFcRoutes 全局底账含各机），
        // 直接转成飞控线（绿线）——切机即显示本机任务，不必等下一轮扫描；
        // 没有快照才留空（未知即不画，不伪造）。旧机草稿刚被接力落盘
        // （上方 saveDraftAs）→ 他机航线列表重建把这份新内容收进来。
        var cachedFc = root.fcRouteFor(root.activeDroneSysid)
        var fcPts = []
        if (cachedFc) {
            for (var fc = 0; fc < cachedFc.points.length; ++fc)
                fcPts.push({ lat: cachedFc.points[fc][1],
                             lon: cachedFc.points[fc][0] })
        }
        root._fcRoute = fcPts
        root.fcRouteRev++
        root.refreshOtherRoutes()
        // 切机立即重建扫描队列（扫描门控只认 otherTrailActive 变化 + 60s
        // 周期，切机本身不改变它）：旧当前机要进队列、新当前机要移出，
        // 否则切机后他机任务快照要等一整个轮询周期才更新
        root.scanFleetMissions()
        // 传输上下文随切机失效：旧机的"重试上传/下载"与 AUTO 引导不能带到新机
        root.lastMissionTransfer = ""
        root.uploadAutoPrompt = false
        // 撤销栈是"这架机的编辑历史"：切机后快照属于旧机航线，
        // 留着会让 Ctrl+Z 把旧机内容写进新机
        root.missionUndoStack = []
        root.missionRedoStack = []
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
                if (root.wideScreenDefault) {
                    // 4K@100%：按工作区铺满（而不是 1920 只占四分之一屏）
                    root.width  = availW
                    root.height = availH
                } else {
                    root.width  = Math.min(1920, availW)
                    root.height = Math.min(1080, availH)
                }
                root.visibility = Window.Windowed
            }
        }
    }
    function applyWindowResolution() {
        windowResTimer.start()
    }

    // 启动链路校正（2026-10-26 路线 B 多链路）：按 mavlinkUdpPortsJson
    // 对齐 UDP 链路集合——快照里有而配置无的 UDP 链路移除（主链路永不
    // 移除），配置里有而快照没有的补建。""（未配置）与 "[]"（明确清空，
    // 只留启动默认）都跳过对比，语义与设置页写回闭环；损坏 JSON 静默
    // 回默认，不让坏数据卡启动
    function applyPersistedLinks() {
        var raw = appSettings.mavlinkUdpPortsJson
        if (raw === "" || raw === "[]") return
        var ports
        try {
            ports = JSON.parse(raw)
        } catch (e) {
            return
        }
        if (!Array.isArray(ports)) return
        var want = []
        for (var i = 0; i < ports.length; ++i) {
            var p = parseInt(ports[i], 10)
            if (p >= 1024 && p <= 65535) want.push(p)
        }
        if (want.length === 0) return
        var snap = linkManager.linksSnapshot()
        for (var s = 0; s < snap.length; ++s) {
            var l = snap[s]
            if (l.transport !== "udp" || l.primary) continue
            var port = parseInt(String(l.id).split(":")[1], 10)
            if (want.indexOf(port) < 0)
                linkManager.removeLink(l.id)
        }
        for (var w = 0; w < want.length; ++w)
            linkManager.addUdpLink(want[w])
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
        // 底图源恢复（QGC 式多源 2026-11-05）：新键为空按旧键 mapSatellite
        // 迁移一次（老版本用户偏好不丢）；必须在视野恢复之前——瓦片基准
        // 分支（tileIsGcj）决定 savedCenter 的换算路径。旧设置里的
        // tianditu_*/osm（2026-11-12 已删除）经 normalize 归一到 gaode_road。
        mapSource = normalizeMapSource(
                    appSettings.mapSource !== ""
                    ? appSettings.mapSource
                    : (appSettings.mapSatellite ? "gaode_sat" : "gaode_road"))
        // 归一结果可能等于运行态默认值（无 changed 信号 → onMapSourceChanged
        // 不触发）——显式回写一次，把旧设置里的已删除源（tianditu_*/osm）
        // 永久纠正，避免每次启动重复归一。
        appSettings.mapSource = mapSource
        // 地图视野恢复（P4 设置页）：用户关闭"记住位置"时回默认视野。
        // zoom 先钳制——旧版本写进设置的花值不能带崩换算（lngToPixelX
        // 的 2^zoom 在 zoom>30 时溢出 double 语义无意义）
        if (appSettings.rememberMapView) {
            mapZoom = Math.max(3, Math.min(18, appSettings.savedMapZoom))
            // 设置里存的是 WGS84（人类可读/可迁移）；地图中心是瓦片空间，
            // 基准随底图源（高德 GCJ-02 走 Coords，Google/Bing 恒等）
            var rg = root.tileIsGcj
                     ? Coords.wgsToGcj(appSettings.savedCenterLat,
                                       appSettings.savedCenterLon)
                     : [appSettings.savedCenterLat, appSettings.savedCenterLon]
            mapCenterLat = rg[0]
            mapCenterLon = rg[1]
        } else {
            // 默认视野同样是 WGS84 语义（北京），进入瓦片空间前转换
            var dg = root.wgsToTile(39.9042, 116.4074)
            mapCenterLat = dg[0]
            mapCenterLon = dg[1]
        }
        // 数传链路（2026-10-26 路线 B 多链路）：UDP 链路由 main.cpp 启动时
        // 建好且常驻，这里只做两件事——①按 mavlinkUdpPortsJson 校正 UDP
        // 链路集合；②串口模式额外并存一条串口链路（QGC 式并存，不再
        // "串口替换 UDP"，原"恢复失败回退重开 UDP"分支随之退役）。
        // 自动识别开关即时生效（写入 C++ 探测状态机，不重启链路）
        linkManager.autoConnectEnabled = appSettings.mavlinkAutoConnect
        root.applyPersistedLinks()
        // 他机航线层启动初始化（此后 vehiclesChanged / 切机沿驱动重建）
        root.refreshOtherRoutes()
        // UDP 来源白名单启动恢复（2026-10-29 评审【中】项落地）：交给
        // LinkManager 归一校验后套用全部 UDP 链路（无效项被忽略）
        if (appSettings.mavlinkSourceWhitelistJson !== "") {
            try {
                var whitelist = JSON.parse(appSettings.mavlinkSourceWhitelistJson)
                if (Array.isArray(whitelist) && whitelist.length > 0)
                    linkManager.setUdpSourceWhitelist(whitelist.map(String))
            } catch (e) {
                console.warn("[MAVLink] whitelist json broken, keep auto-learn")
            }
        }
        if (appSettings.mavlinkTransport === "serial"
                && appSettings.mavlinkSerialName !== "") {
            // 恢复失败（设备未插/被占用）只告警：UDP 链路仍在，不存在
            // 无链路风险；store 不改写——设备可能只是本次未插，下次启动
            // 仍按串口恢复
            if (!linkManager.startSerialLink(appSettings.mavlinkSerialName,
                                             appSettings.mavlinkBaud)) {
                console.warn("[MAVLink] serial restore failed, keep UDP listen")
            }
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
                // 瓦片空间中心 → WGS84 再落盘（设置值语义始终是真实坐标；
                // 基准随底图源：高德走 Coords 反解，Google/Bing 恒等）
                var sw = root.tileIsGcj ? Coords.gcjToWgs(mapCenterLat, mapCenterLon)
                                        : [mapCenterLat, mapCenterLon]
                appSettings.savedCenterLat = sw[0]
                appSettings.savedCenterLon = sw[1]
                appSettings.savedMapZoom = mapZoom
            }
        }
    }
    onMapCenterLatChanged: mapViewSaveTimer.restart()
    onMapCenterLonChanged: mapViewSaveTimer.restart()
    onMapZoomChanged: mapViewSaveTimer.restart()
    // 图源变化即持久化（与 tileSourceUrl 同一属性单一真相）；
    // 同时清零瓦片失败角标——计数语义是"当前图源、当前视野内"的失败数，
    // 不清零会让上一图源（如 Google 断网）的失败数挂在新图源上
    onMapSourceChanged: {
        appSettings.mapSource = mapSource
        tileFailCount = 0
    }

    // 能量/任务派生值整段退役（2026-10-22 用户要求）：最后两个消费者——
    // PFD 行返航余量/任务进度竖条删除后，drainSampleTimer 耗电估算链
    //（enduranceKnown/returnEstimable/returnMarginPct）与 missionKnown
    // 均无消费者，按单一真相原则整体退场，不保留无源计算。
    // 任务进度判读由地图任务态势与详情页承担，返航余量由电量环+地图
    // Home 距离承担。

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
    // 减少动效档 → Theme.reduceMotion（各组件据此把非必要动效时长归零）
    Binding { target: Theme; property: "reduceMotion"; value: appSettings.reduceMotion }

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
        // G-chrome 分层（对照 QGC / Auterion / DJI Pilot 2 的全局工具栏
        // 惯例）：顶栏属"chrome 层"，比工作区深一档，一眼分清
        // 全局状态条与业务面板；分隔线同步加强一档保证深底上分界可读。
        // G-layer 2026-10-23：顶栏底走 chrome 头部微渐变（chromeGradTop→
        // chromeGradBottom，明度差 ~1.1:1 近乎不可察，让 chrome"沉"下去）
        // ——全库唯一允许的渐变，限档见 Theme.qml，其余控件一律平色。
        // 高度 32 与市面 GCS 顶栏下限一致（原 30 塞 22px 徽章偏挤），
        // 须与 main.cpp 的 setTitleBarHeight(32) 保持同步。
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 32
            gradient: Gradient {
                GradientStop { position: 0.0; color: Theme.chromeGradTop }
                GradientStop { position: 1.0; color: Theme.chromeGradBottom }
            }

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
                        // 丢失/未连接态可点 = 一键重启全部链路（critique 控制项
                        // 3 分，应激场景少翻层）。2026-10-26 路线 B 多链路：
                        // 多链路无单一"重开某端口"口径，统一 restartAll()
                        // 全部原地重开，原 _lastListenPort 记忆随之退役
                        property bool restartable: linkManager.linkState === 0
                                                   || linkManager.linkState === 3
                        text: {
                            var s = linkManager.linkState
                            if (s === 3) return "○ 链路丢失 · 点击重启"
                            if (s === 0) return "○ 未连接 · 点击重启"
                            return (root.activeDroneOnline ? "● " : "○ ") + root.activeDroneLink
                        }
                        font.pixelSize: Theme.fontBody
                        color: root.activeDroneOnline ? Theme.success : Theme.danger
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

                        MouseArea {
                            anchors.fill: parent
                            enabled: parent.restartable
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: linkManager.restartAll()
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
                    lowPct: appSettings.fleetLowBatteryPct
                    drainRate: root.batteryDrainRate
                }

                // 图传组（2026-10-21 迁入顶栏，用户要求）：状态 chip + 连接/
                // 断开按钮与 GPS/电池徽章同排——图传是飞行安全链路，状态
                // 应全局余光可读（原在视频区标题行，互换态即不可见）。
                // chip 点击改地址（与悬浮/互换态 videoStatusBox 同语义），
                // 按钮与视频区按钮共用 toggleVideoConnection（一套行为）。
                // HTCAPTION 豁免：本组恒可点，宽度计入
                // syncAlarmBarCaptionExclude 豁免账（见函数注释）。
                RowLayout {
                    id: videoLinkGroup
                    spacing: Theme.spaceSM

                    Rectangle {
                        id: videoTitleChip
                        height: videoTitleChipText.height + 6
                        width: videoTitleChipText.width + 12
                        radius: 4
                        color: videoStream.streaming ? Theme.successSurface : Theme.surface
                        // 键盘/读屏可达（与悬浮态 videoStatusBox 同规）：改图传
                        // 地址是恢复/切换链路的关键入口，不能只靠鼠标
                        activeFocusOnTab: true
                        border.width: activeFocus ? 2 : 1
                        border.color: activeFocus ? Theme.accent
                                      : videoStream.streaming ? Theme.success
                                      : Theme.border
                        Keys.onReturnPressed: videoTitleChipMouse.clicked()
                        Keys.onEnterPressed: videoTitleChipMouse.clicked()
                        Keys.onSpacePressed: videoTitleChipMouse.clicked()
                        Accessible.role: Accessible.Button
                        Accessible.name: "图传状态，点击修改图传地址"
                        Accessible.onPressAction: videoTitleChipMouse.clicked()
                        Text {
                            id: videoTitleChipText
                            anchors.centerIn: parent
                            text: videoStream.streaming ? videoStream.statusText : "未连接"
                            font.pixelSize: Theme.fontCaption
                            font.family: Theme.fontFamilyMono
                            color: videoStream.streaming ? Theme.success : Theme.textSecondary
                        }
                        MouseArea {
                            id: videoTitleChipMouse
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: videoUrlDialog.open()
                        }
                    }
                    ActionButton {
                        id: videoLinkBtn
                        text: videoStream.streaming ? "断开图传" : "连接图传"
                        implicitHeight: root.szSmall
                        font.pixelSize: Theme.fontCaption
                        baseColor: videoStream.streaming ? Theme.border : Theme.accent
                        pressedColor: videoStream.streaming
                                      ? Theme.surfacePressed : Theme.accentBright
                        onClicked: root.toggleVideoConnection()
                    }
                }
                Connections {
                    target: videoLinkGroup
                    function onImplicitWidthChanged() { root.syncAlarmBarCaptionExclude() }
                }

                // D5（2026-10-11）：原"机队在线 N"文字已删——与页签"机队 N"
                // 计数同屏重复（同源 droneModel.count）。保留页签计数（导航
                // 上下文），顶部状态栏以 GPS/电池徽章收尾。

                // ================= 状态 / 告警条（常驻，顶栏）=================
                // 2026-10-20 用户要求迁入顶栏（与设置/退出同一条），右栏让出
                // 一整行给仪表/详情。由「有告警才显示」改为「常驻」，三个理由：
                //  1. 原实现有告警时把下方全部内容下推 22px，而告警恰恰出现在
                //     最需要操作员稳定操作的时刻 —— 界面重排会把控件从光标下挪走。
                //     这正是人因规范点名的 GCS 缺陷类型。
                //  2. 常驻不遮挡内容（浮层会盖住遥测，同样不好）。
                //  3. 满足规范要求的「持续指示系统状态」，而不是"没事时什么都不显示"。
                // 状态点 + 文字双重编码，不靠颜色单独表意（强光/色盲下也能读）。
                // 致命级未知悉时整条呼吸脉冲（见 fatalAlarmPulse），点击=知悉。
                // 顶栏高度约束：条高 ≤26（顶栏 32 与 main.cpp
                // setTitleBarHeight(32) 同步钉死，触摸 44 档不适用顶栏——
                // 整条即热区，26px 达桌面可用性下限）。
                // HTCAPTION 豁免（AGENTS.md 坑：顶栏拖动区纯几何判定）：
                // 有告警才可点 → 豁免带按条宽动态扩展（见
                // syncAlarmBarCaptionExclude）；无告警不扩、整条仍可拖窗。
                Rectangle {
                    id: alarmBar
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.maximumHeight: 26
                    radius: 8
                    color: alarmModel.count > 0 ? Theme.alarmSurface : Theme.successSurface

                    // 顶栏右端豁免带同步：设置组 76 + RowLayout spacing 14 +
                    // 条宽（有告警才可点；无告警回落 76 保留拖动区）
                    onWidthChanged: root.syncAlarmBarCaptionExclude()
                    Connections {
                        target: alarmModel
                        function onCountChanged() { root.syncAlarmBarCaptionExclude() }
                    }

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

                    // 文字/角标/健康摘要同排收编 RowLayout（impeccable layout
                    // 2026-10-20）：原"告警文字 anchors.fill + 角标/摘要右锚"是
                    // "同锚点多 chip 必须进 Row"禁令的现场违规——1024 档条宽
                    // 不足时摘要与告警文字直接叠字（实测）。现在不可见项自动
                    // 跳位，空间不足时告警文字 elide 截断而不是被叠盖。
                    RowLayout {
                        id: alarmBarRow
                        anchors.fill: parent
                        anchors.leftMargin: Theme.spaceMD
                        anchors.rightMargin: Theme.spaceMD
                        spacing: Theme.spaceSM

                        // 文字本身也带语义（"系统正常" / 告警内容），不靠颜色单独表意。
                        Text {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignVCenter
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
                            Layout.alignment: Qt.AlignVCenter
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

                        // 右端健康摘要（2026-10-19 设计图对齐）：无告警时
                        // 展示 EKF2/罗盘/GPS 三项子系统速读——告警条回答
                        // "有没有事"，摘要回答"各子系统好不好"。未连接时
                        // 显示"自检通过 · 等待飞控数据流"（healthSummary
                        // 内处理）。有告警时整段让位（Row 自动跳位）。
                        // 全正常次亮色（不与左侧"系统正常"抢层级），
                        // 任一异常/未报转警示色。
                        Text {
                            visible: alarmModel.count === 0
                            Layout.alignment: Qt.AlignVCenter
                            text: root.healthSummary()[0]
                            font.pixelSize: Theme.fontCaption
                            font.family: Theme.fontFamilyMono
                            color: root.healthSummary()[1] ? Theme.textSecondary : Theme.alarmText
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
                            spacing: Theme.spacePill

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

                            // M3 告警时间线：出现/恢复事件按时间倒序，
                            // PreArm 序列一闪过后仍能回溯（roadmap M3）
                            Text {
                                text: "时间线（最近 50 条）"
                                font.pixelSize: Theme.fontLabel; font.bold: true
                                color: Theme.textSecondary
                                Layout.topMargin: Theme.spacePill
                            }
                            ListView {
                                id: alarmHistoryList
                                Layout.fillWidth: true
                                Layout.preferredHeight: 150
                                clip: true
                                model: alarmHistoryModel
                                spacing: Theme.spaceTight
                                delegate: RowLayout {
                                    width: alarmHistoryList.width
                                    spacing: Theme.spacePill
                                    Text {
                                        text: model.time
                                        font.pixelSize: Theme.fontCaption; font.family: Theme.fontFamilyMono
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
            // 2026-11-05 起比例可配（appSettings.mapWidthRatio，默认仍 0.5）：
            // 宽屏想多看态势就调到 0.6/0.66，右栏自动让位，无需改代码。
            Layout.preferredWidth: (mapFullscreen || videoFullscreen) ? root.width
                                 : root.width * appSettings.mapWidthRatio
        }

        // 右侧容器（视频 + 控制）
        ColumnLayout {
            id: rightPanel
            visible: !mapFullscreen && !videoFullscreen
            Layout.fillWidth: true
            Layout.fillHeight: true
            // 视频/状态列的下限，窄屏时优先保地图
            Layout.minimumWidth: 340
            // 与地图对半分后再让出机群列的宽度；上限 1100 必须是硬上限——
            // 只写 preferredWidth 时 RowLayout 的 fillWidth 仍会把超宽屏的
            // 余量摊给本列（注释里的"防超宽屏拉伸"实际不生效）
            // 2026-11-05：右栏取地图比例的补集，保证两列始终铺满窗口
            //（mapWidthRatio=0.5 时与原 0.5 等价，默认行为不变）
            Layout.preferredWidth: Math.max(340, Math.min(root.width * (1 - appSettings.mapWidthRatio), 1100) - fleetPanel.width)
            Layout.maximumWidth: 1100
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
                // 2026-10-16 三段对称改造（用户方案）：关键遥测数据上移到
                // 画面两侧（左=运动量 高度/地速，右=任务量 Home 距离/模式），
                // 航向由第二行自绘罗盘承担（2026-10-21 航向带退役）。
                // 高度公式按 videoHost 宽算：画面贴合画幅，无上下黑边。
                // videoHost 宽依赖本区宽度、高度依赖 videoHost 宽——宽度由
                // 布局横向决定，无绑定环。
                // 2026-10-21 比例贴合收紧（用户要求"视频再窄一点、比例合适"）：
                // 无流占位不再按栏高比例（1/4）取高——那与画面比例无关，
                // 栏越高占位越空；改按 16:9 由 videoHost 宽推高（与有流
                // 同一逻辑，画幅未知回退 16:9），容器比例始终贴合画面，
                // 占位期不再有大块空带；videoHost 宽依赖布局横向、高度依赖
                // videoHost 宽——无绑定环。
                // 2026-10-22 表盘加大（用户要求"仪表盘再大一点，适当压缩
                // 视频占位"）：非互换态上限 1/3 → 0.42 栏高——宽右栏下
                // videoAspectH（画面贴合高）先触顶，区域随画面比例变高，
                // 两侧表盘行高上限同步 128→160；画面在更高容器内轻微
                // fit（左右小黑边），换表盘显著放大。
                readonly property real videoAspectH:
                    videoHost.width / (root.streamAspect > 0 ? root.streamAspect : (16 / 9))
                Layout.preferredHeight: rightPanel.videoCollapsed ? 32
                    : (!contentSwapped
                       ? Math.min(rightPanel.height * 0.42,
                                  Math.max(160, videoAspectH))
                       : rightPanel.height / 4)
                Layout.maximumHeight: rightPanel.videoCollapsed ? 32
                    : (!contentSwapped
                       ? Math.min(rightPanel.height * 0.42,
                                  Math.max(160, videoAspectH))
                       : rightPanel.height / 4)
                Layout.minimumHeight: rightPanel.videoCollapsed ? 32 : 160

                // 区标题行（2026-10-19 原型布局对齐）：左"关键遥测"。
                // 图传状态 chip + 连接按钮已迁入顶栏（2026-10-21 用户要求，
                // 互换态也常驻可见）；视频区内的角标/按钮在停靠右栏时隐藏
                //（不重复）。互换态整行隐藏：此时 mapContainer 换父到本区
                //（地图占满），标题叠在地图上是误触陷阱。
                RowLayout {
                    id: rightAreaTitleRow
                    visible: !root.contentSwapped
                    anchors {
                        top: parent.top; left: parent.left; right: parent.right
                        // 标题与顶栏 chrome 边界的一口呼吸（2026-10-24
                        // 呼吸感改版；仪表列高随 rightCardRow 自适应吸收）
                        topMargin: Theme.spaceSM
                    }
                    spacing: Theme.spaceSM

                    Text {
                        text: "关键遥测"
                        font.pixelSize: Theme.fontLabel
                        font.bold: true
                        color: Theme.textSecondary
                    }
                    Item { Layout.fillWidth: true }
                }

                // 视频区两侧仪表（2026-11-06 仪表语义形态派）：左右各两表
                // 夹视频宿主——左=运动量 高度/地速，右=能量/任务 电池/Home。
                // 原 4 个同款 3/4 圆环（RingGauge）已按数据语义拆成专属形态：
                //   相对高度 → AltitudeStrip 竖向标尺（垂直位置）
                //   地速     → SpeedArc 半圆表（速度指针扫过 180°）
                //   电池余量 → DroneBattery 条状电池（2026-11-10 用户要求：
                //              沿用详情卡同款电池条，原 SegmentedRing 环灯退役）
                //   Home 距离 → DistanceBar 横向里程尺（H 标记 + 游标）
                // 列宽 160、行高随 rightCardRow 高度均分自适应 96..160。
                // 窄栏（<600）与互换态隐藏，videoHost 条件锚定回落两缘。
                Item {
                    id: rightCardRow
                    anchors {
                        top: rightAreaTitleRow.visible ? rightAreaTitleRow.bottom : parent.top
                        topMargin: Theme.spaceXS
                        left: parent.left; right: parent.right; bottom: parent.bottom
                    }

                    // 左仪表列（运动量）：相对高度 / 地速 —— 一框两表
                    //（2026-10-24 用户要求框线框起来）：凹陷仪表井与 PFD
                    // 面板同一立体语言（gaugePanel 井底 + gaugeBezel 外线 +
                    // 内亮环 + 上/左内影下/右内光）。
                    // 列宽 160（2026-10-22 用户二轮加大：盘径由列宽卡住
                    // min(宽,高)，加宽列 = 盘变大 + videoHost 变窄 → 画面
                    // 比例高自动下降，视频区同步压缩；框内边距吃掉 16px，
                    // 盘径略缩——框化换结构感，用户权衡取舍）
                    Rectangle {
                        id: videoDataLeft
                        width: 160
                        visible: !root.contentSwapped && controlPanel.width >= 600
                        anchors {
                            left: parent.left; top: parent.top; bottom: parent.bottom
                        }
                        radius: Theme.radiusControl
                        color: Theme.gaugePanel
                        border.width: 1
                        border.color: Theme.gaugeBezel

                        // ---- 立体边框（凹陷井；角部内缩防伸出圆角）----
                        Rectangle {
                            anchors { fill: parent; margins: 1 }
                            radius: parent.radius - 1
                            color: "transparent"
                            border.width: 1
                            border.color: Theme.gaugeWellRim
                        }
                        Rectangle {
                            anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                            height: 1; color: Theme.gaugeWellShadowTop
                        }
                        Rectangle {
                            anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                            width: 1; color: Theme.gaugeWellShadowLeft
                        }
                        Rectangle {
                            anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                            height: 1; color: Theme.gaugeWellLightBottom
                        }
                        Rectangle {
                            anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                            width: 1; color: Theme.gaugeWellLightRight
                        }

                        ColumnLayout {
                            id: videoDataLeftCol
                            anchors.fill: parent
                            anchors.margins: Theme.spaceSM
                            spacing: Theme.spaceSM

                        // 相对高度竖向标尺（0~120m 量程，超量程柱满格钳制）
                        // 形态见 AltitudeStrip 头注释：柱+指针线，与 PFD 内
                        // MSL 滚动高度带区分（固定量程、数值不滚动）。
                        AltitudeStrip {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.max(96, Math.min(160,
                                Math.round((videoDataLeftCol.height - Theme.spaceSM) / 2)))
                            title: "相对高度"
                            semanticName: "相对高度"
                            maxAltitude: 120
                            valid: root.vehicle ? root.vehicle.positionValid : false
                            value: root.vehicle && root.vehicle.positionValid
                                   ? root.vehicle.altRel : 0
                            readout: root.telemetryValue(root.vehicle && root.vehicle.positionValid,
                                                         root.vehicle ? root.vehicle.altRel : 0, 1)
                            unit: "m"
                        }

                        // 地速半圆表（0~30 m/s 量程，与 ASPD 竖条同量程）
                        SpeedArc {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.max(96, Math.min(160,
                                Math.round((videoDataLeftCol.height - Theme.spaceSM) / 2)))
                            title: "地速"
                            semanticName: "地速"
                            maxValue: 30
                            tickInterval: 10
                            arcColor: Theme.warning
                            valid: root.vehicle ? root.vehicle.navigationValid : false
                            value: root.vehicle && root.vehicle.navigationValid
                                   ? root.vehicle.groundSpeed : 0
                            readout: root.telemetryValue(root.vehicle && root.vehicle.navigationValid,
                                                         root.vehicle ? root.vehicle.groundSpeed : 0, 1)
                            unit: "m/s"
                        }
                        }
                    }

                    // 中：视频宿主（videoContainer 动态挂这里，见其 parent 绑定）。
                    // 两侧仪表列隐藏时锚点回落到本区两缘（固定 spaceSM 呼吸）。
                    Item {
                        id: videoHost
                        anchors {
                            top: parent.top; bottom: parent.bottom
                            left: !root.contentSwapped && controlPanel.width >= 600
                                  ? videoDataLeft.right : parent.left
                            right: !root.contentSwapped && controlPanel.width >= 600
                                   ? videoDataRight.left : parent.right
                            leftMargin: Theme.spaceSM; rightMargin: Theme.spaceSM
                        }

                        // 投放区高亮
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

                    // 右仪表列（能量/任务）：电池余量 / Home 距离 —— 一框
                    // 两表（2026-10-24 用户要求框线框起来，凹陷井同左列）。
                    // 电池在上（安全关键项更醒目），Home 在下（列宽 160 同左列）
                    Rectangle {
                        id: videoDataRight
                        width: 160
                        visible: !root.contentSwapped && controlPanel.width >= 600
                        anchors {
                            right: parent.right; top: parent.top; bottom: parent.bottom
                        }
                        radius: Theme.radiusControl
                        color: Theme.gaugePanel
                        border.width: 1
                        border.color: Theme.gaugeBezel

                        // ---- 立体边框（凹陷井；角部内缩防伸出圆角）----
                        Rectangle {
                            anchors { fill: parent; margins: 1 }
                            radius: parent.radius - 1
                            color: "transparent"
                            border.width: 1
                            border.color: Theme.gaugeWellRim
                        }
                        Rectangle {
                            anchors { top: parent.top; topMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                            height: 1; color: Theme.gaugeWellShadowTop
                        }
                        Rectangle {
                            anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                            width: 1; color: Theme.gaugeWellShadowLeft
                        }
                        Rectangle {
                            anchors { bottom: parent.bottom; bottomMargin: 2; left: parent.left; leftMargin: 3; right: parent.right; rightMargin: 3 }
                            height: 1; color: Theme.gaugeWellLightBottom
                        }
                        Rectangle {
                            anchors { right: parent.right; rightMargin: 2; top: parent.top; topMargin: 3; bottom: parent.bottom; bottomMargin: 3 }
                            width: 1; color: Theme.gaugeWellLightRight
                        }

                        ColumnLayout {
                            id: videoDataRightCol
                            anchors.fill: parent
                            anchors.margins: Theme.spaceSM
                            spacing: Theme.spaceSM

                        // 电池余量（2026-11-10 用户要求：10 段环灯退役，改用
                        // 详情页同款条状电池样式；原「动力电池」详情卡随之外迁，
                        // 卡里的功率/电流/耗电量明细行不再显示——余量块只保留
                        // 电池条本身，余光扫读不被明细挤占）。
                        // DroneBattery 内部对余量 -1 已做"余量未报告"呈现
                        //（壳体骨架 + "—" + 状态语），不需要再包判据。
                        ColumnLayout {
                            id: batteryBlock
                            Layout.fillWidth: true
                            spacing: Theme.spaceXS

                            Text {
                                text: "电池余量"
                                font.pixelSize: Theme.fontGaugeTick
                                color: Theme.gaugeTickSec
                            }
                            DroneBattery {
                                Layout.fillWidth: true
                                valid: root.vehicle ? root.vehicle.batteryValid : false
                                percent: root.vehicle ? root.vehicle.batteryRemaining : -1
                                lowPct: appSettings.fleetLowBatteryPct
                            }
                        }

                        // Home 距离横向里程尺（0~5000m 量程，超量程游标满格
                        // 钳制；刻度数字 ≥1000 由组件缩写 k）
                        DistanceBar {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.max(96, Math.min(160,
                                Math.round((videoDataRightCol.height - Theme.spaceSM) / 2)))
                            title: "Home 距离"
                            semanticName: "Home 距离"
                            maxDistance: 5000
                            tickInterval: 2500
                            valid: root.vehicle ? root.vehicle.homeNavigationValid : false
                            distance: root.vehicle && root.vehicle.homeNavigationValid
                                      ? root.vehicle.homeDistance : 0
                            readout: root.vehicle && root.vehicle.homeNavigationValid
                                   ? root.fmtDistance(root.vehicle.homeDistance) : "—"
                        }
                        }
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
                    anchors.fill: parent
                    // 区间 3× 节律（2026-10-24 呼吸感改版）：区隔 24 / 组内
                    // 12。ColumnLayout 无逐对 spacing，用"spacing 基档 + 页签
                    // 行 topMargin 叠加"表达：上边距 spaceXL = 视频区↔仪表区
                    // 区间隔；PFD 行↔页签 = spacing 12 + 页签 topMargin 12 =
                    // 24（区间隔）；页签↔内容卡 = 12（组内紧档，tab 与其
                    // 内容一体）。原方案的内层包装列会连带重排 ~2000 行缩进，
                    // 弃用，几何等价。
                    // 预算前提：PFD 行高由 controlPanel 宽度三档固定
                    //（gaugeSize），不随右栏高度压缩——1920×1080 内容卡可用
                    // ~308px 仍高于详情四卡最小需求（~264），四卡不滚动；
                    // 临界（如大字档）时区间退 spaceLG(16)，勿用网格外值。
                    anchors.margins: Theme.spaceMD
                    anchors.topMargin: Theme.spaceXL
                    spacing: Theme.spaceMD

                    // ================= 常驻飞行仪表 =================
                    // 仪表不吃滚动、永远可见（飞的时候必须盯着的）。
                    // 2026-10-16：原标题行（"遥测"标题 + 解锁按钮 + 弹性分隔
                    // + 设置/退出）已解散——设置/退出迁顶栏右端（QGC 风格
                    // 图标按钮），解锁入口保留在下方操作按钮区与全屏叠层。
                    // 关键遥测行（高度/地速/模式 + Home 距离）已上移到视频
                    // 两侧数据列（三段对称），仪表簇下方直连页签。
                    // 2026-10-16 PFD 对称重排（用户方案）：罗盘圆盘退役（返航/
                    // 航点方位的空间表达由地图承载——Home H 标记 + 机标朝向
                    // 箭头），五格 [THR][ASPD] (方形姿态+航向带) [V/S][ALT带] ——
                    // 中轴落在姿态仪上，左右各两竖条严格镜像；左翼=控制面
                    // （油门/空速），右翼=状态面（升降/高度），正是真实 PFD
                    // "速度带-ADI-HSI带-高度带"的构成。整簇去 fillWidth 改
                    // 内容宽居中——宽右栏下不再堆行尾空白，且与上方视频区/
                    // 窗口同轴。
                    // 断点 600：五格行宽 44×4+198+54+4×12=476，600 起绰绰
                    // 有余（1920 机群展开右栏 680、收纳 934 均宽栏）。
                    // 2026-10-21 纯图形行（用户定稿）：ATT/WIND 文本卡退役
                    //（WIND 六行全 "—" 占位零信息；姿态数字与姿态仪/读数窗
                    // 同屏冗余）——宽栏六格 [THR][ASPD][GND带] (姿态仪)
                    // [V/S][ALT带]，总宽 44×3+54×2+198+5×12=504，600 内安全；
                    // 左 GND 速度带 + 右 ALT 高度带 = 真 PFD "速度带-ADI-
                    // 高度带"构成。窄栏（<600）仅中轴姿态仪保留。
                    // 2026-10-22 移植 DronePFD（用户定稿）：原六格仪表行整体
                    // 退场，改由单一 DronePFD 组件承载 [THR][空速带][姿态仪]
                    // [高度带][V/S]——组件内部按右栏高度等比缩放，原 ScaleTape
                    // 刻度带能力收进组件内（组件外不再有实例）。行宽由组件
                    // implicitWidth 决定（约 420@248 高），断点 600 不受影响。
                    // PFD 两端竖条（2026-10-21 挂载）已删除（2026-10-22 用户
                    // 要求）：返航余量/任务进度判读改由地图任务态势、详情页
                    // 与电量环承担——释放的宽度给罗盘放大（106→128）。
                    // 行左对齐（2026-10-22 用户要求：罗盘再往左移）——居中
                    // 会在行两侧各留一段空白，左对齐后罗盘贴近右栏左缘，
                    // 仪表簇随宽档放大时多余空白集中在行尾。
                    RowLayout {
                        Layout.alignment: Qt.AlignLeft
                        spacing: Theme.spaceMD

                        // 罗盘融合 PFD 行（2026-10-22 用户要求）：置于 PFD 左端
                        // 垂直居中——航向与姿态/速度/高度同一视线，扫读不再跨行。
                        // 竖条删除后罗盘放大（2026-10-22 用户要求），并随右栏
                        // 宽度与 PFD 同步两档（128@600-799 / 164@800+，gaugeSize
                        // 240 档 PFD 高 300 宽 518，行宽 164+12+518+12=706，
                        // 800 起不溢出）；窄栏航向判读由地图 Home 标记与机标
                        // 朝向兜底。
                        CompassGauge {
                            Layout.preferredWidth: controlPanel.width >= 800 ? 164 : 128
                            Layout.preferredHeight: controlPanel.width >= 800 ? 164 : 128
                            Layout.alignment: Qt.AlignVCenter
                            visible: controlPanel.width >= 600
                            valid: root.vehicle ? root.vehicle.navigationValid : false
                            heading: root.vehicle && root.vehicle.navigationValid
                                     ? root.vehicle.heading : 0
                            homeBearing: root.vehicle && root.vehicle.homeNavigationValid
                                         ? root.vehicle.homeBearing : -1
                        }

                        // ================= 主飞行显示（PFD）=================
                        // 2026-10-22 用户要求：删除原六格仪表行，移植参考件
                        // DronePFD.qml 源码（合规改造版），按右栏可用高度等比
                        // 缩放——[THR][空速带][姿态仪][高度带][V/S] 收进单一组件，
                        // 组件内已含 valid 遮罩 / Accessible / 边缘淡出 / 刻度指针。
                        // 高 = gaugeSize × 1.25（198→248），姿态仪随之为 248 见方。
                        // 旧 AttitudeIndicator/SpeedTape/AltitudeTape/VerticalBarGauge
                        // 组件保留在库中（契约与备用复用），本行不再实例化；
                        // 地速读数由视频左列"地速"环表承担，不丢数据面。
                        DronePFD {
                            Layout.preferredHeight: Math.round(root.gaugeSize * 1.25)
                            Layout.alignment: Qt.AlignVCenter
                            attitudeValid: root.vehicle ? root.vehicle.attitudeValid : false
                            navigationValid: root.vehicle ? root.vehicle.navigationValid : false
                            throttleValid: root.vehicle ? root.vehicle.throttleValid : false
                            positionValid: root.vehicle ? root.vehicle.positionValid : false
                            roll: root.vehicle && root.vehicle.attitudeValid ? root.vehicle.roll : 0
                            pitch: root.vehicle && root.vehicle.attitudeValid ? root.vehicle.pitch : 0
                            throttle: root.vehicle && root.vehicle.throttleValid ? root.vehicle.throttle : 0
                            speed: root.vehicle && root.vehicle.navigationValid ? root.vehicle.airspeed : 0
                            altitude: root.vehicle && root.vehicle.positionValid ? root.vehicle.altMsl : 0
                            climbRate: root.vehicle && root.vehicle.navigationValid ? root.vehicle.climbRate : 0
                        }
                    }

                    // 导航 / 能量决策行已删（2026-10-22 用户定稿）：罗盘上移
                    // PFD 行左端后本行只剩剩余飞行时间环与链路竖条两个常显
                    // "等待数据"的组件，整体退役；其下游耗电估算链与 PFD 行
                    // 返航/任务竖条也已删除（2026-10-22 用户要求，见上方
                    // 能量/任务派生值退役注释）。链路速读由顶栏图传组与
                    // "链路"页签承担。

                    // ================= 详情 / 机队（标签页）=================
                    // 让每页独占剩余空间，而不是把 14 项详情和机队列表一起挤在竖排里。
                    // 紧凑圆点页签（2026-11-10 用户要求）：不再铺满整栏——
                    // 一排小圆点居中，选中项展开为药丸（圆点 + 中文名），
                    // 整条 bgDeep 槽随文字栏退役，垂直空间也省一档。
                    // 不用 TabBar：它会把页签拉成等宽，无法做"选中项展开"；
                    // 页面切换状态收敛在本行 currentIndex（StackLayout 同绑）。
                    RowLayout {
                        id: detailTabs
                        property int currentIndex: 0
                        // 只占内容宽度并居中
                        Layout.fillWidth: false
                        Layout.alignment: Qt.AlignHCenter
                        // 区间隔叠加（见 controlColumn 头注释）：与上方 PFD
                        // 行隔开 24，与下方内容卡保持组内 12 紧档
                        Layout.topMargin: Theme.spaceMD
                        spacing: Theme.spaceXS

                        DetailTabButton { label: "详情"; index: 0
                                          compact: controlPanel.width < 560
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        // 动力页：四电机动力遥测（2026-10-22 参考件
                        // DroneMotorPanel.qml 移植）——转速/输出环 + 温度条 +
                        // 电流/PWM 读数 + PACK 电能头
                        DetailTabButton { label: "动力"; index: 1
                                          compact: controlPanel.width < 560
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        // 链路页：数据链路遥测（2026-10-22 参考件 DroneLink.qml
                        // 移植）——质量/远端双环 + 五格信号条 + 链路详情
                        DetailTabButton { label: "链路"; index: 2
                                          compact: controlPanel.width < 560
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        DetailTabButton { label: "曲线"; index: 3
                                          compact: controlPanel.width < 560
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        // 机队页签已删（P-distill）：单机场景恒空且信息为详情/顶栏
                        // 子集，多机列表并入详情页顶部"机队"分节。
                        // 航线页：任务航点表 + 属性编辑。
                        // 选航线表而不是右键菜单，是因为任务常有上百个航点：
                        // 列表能通览、能交叉核对（地图上找不到的航点在列表里能找到），
                        // 而且高度编辑天然就该是个数值字段的位置。
                        DetailTabButton { label: "航线"; index: 4; count: missionModel.count
                                          compact: controlPanel.width < 560
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        // 控制页：飞控命令与辅助操作独占一页。
                        // 原先这些控件直接排在详情下方，把导航/健康/电池详情挤到
                        // 视口外还互相争抢高度；收进页签后详情区可以安心滚动，
                        // 控制逻辑（requestControl/SITL 门禁/确认框）一行不动。
                        DetailTabButton { label: "控制"; index: 5
                                          compact: controlPanel.width < 560
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        // 参数页签 2026-10-23 迁入系统设置页（用户要求：飞控所有
                        // 参数管理归"系统设置"，组件 ParamPanel.qml）。
                        // 看板页签已删（P-distill）：六卡中状态行/告警摘要/EKF 为
                        // 详情页与告警条的超集重复，EKF 矩阵本就在详情状态节；
                        // 电池对比条迁入动力页。StackLayout 子项顺序与页签顺序
                        // 一致（详情/动力/链路/曲线/航线/控制）。
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        // 数据区保底（2026-10-21 三区比例协调）：窗口矮时
                        // 挤压顺序=视频区先让（min 160 兜底），页签内容区
                        // 不再被仪表簇顶到不可读（200 档区别于曲线三图的
                        // 180 契约锚，两语义不互扰）
                        Layout.minimumHeight: 200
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
                                NumberAnimation { target: detailPages; property: "opacity"; from: 0; to: 1.0; duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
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
                                contentHeight: detailCol.height
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar { }

                                GridLayout {
                                    id: detailCol
                                    width: detailFlick.width
                                    // 高卡视口撑满（2026-10-20 设计图：详情四卡
                                    // 纵向填满可视区、行均布）：至少一屏高，内容
                                    // 超高（窄栏多行回流）时退化为滚动
                                    height: Math.max(detailFlick.height, implicitHeight)
                                    // 多列分节（impeccable layout：右栏加宽后竖排一列
                                    // 必须滚轮才能看全）——宽栏固定 4 列并排
                                    //（导航坐标/飞控核心/传感器健康/通讯射频一眼
                                    // 全览；2026-11-10 动力电池卡整合进视频区后
                                    // 由五卡减为四卡，TelemetryRow 窄行自动紧凑
                                    // 字号）；中栏 2 列、窄栏 1 列回流。
                                    columns: detailFlick.width > 860 ? 4 : detailFlick.width > 580 ? 2 : 1
                                    columnSpacing: Theme.spaceMD
                                    rowSpacing: Theme.spaceMD

                                    // ---------- 导航坐标 ----------
                                    // 2026-10-20 设计图定稿：详情卡改高竖卡——每卡
                                    // 七行、行间分隔细线（dividers）、行均布撑高
                                    // （stretchRows + Layout.fillHeight）。有 MAVLink
                                    // 源的行直绑 VehicleState（值与有效性同源，不伪装
                                    // 读数）；无源行按稿 "—" 占位，接通后替换绑定。
                                    DetailSection {
                                        // 显式 preferredWidth：列宽需求钉死，
                                        // 与行内容字号解耦（TelemetryRow 紧凑
                                        // 判据读父卡宽，回流链在此断开）
                                        Layout.preferredWidth: 160
                                        Layout.fillHeight: true
                                        stretchRows: true
                                        // 大屏行距封顶（2026-11-05 layout）：
                                        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
                                        // 不触发；4K/大窗口防止 7 行被摊散
                                        maxRowHeight: 40
                                        dividers: true
                                        compactRows: detailFlick.width > 860
                                        // 状态灯（2026-11-10）：有定位解=绿；有飞控
                                        // 但无定位解=红；无飞控=灰（无数据不伪装）
                                        dotColor: root.vehicle
                                                  ? (root.vehicle.positionValid
                                                     ? Theme.success : Theme.danger)
                                                  : Theme.borderStrong
                                        title: "导航坐标"
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "纬度 LAT"
                                        value: root.telemetryValue(root.vehicle && root.vehicle.positionValid,
                                                                   root.vehicle ? root.vehicle.lat : 0, 6)
                                        unit: "°"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "经度 LON"
                                        value: root.telemetryValue(root.vehicle && root.vehicle.positionValid,
                                                                   root.vehicle ? root.vehicle.lon : 0, 6)
                                        unit: "°"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "UTM 投影"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "偏离航线 X-TRK"
                                        value: "—"
                                        unit: "m"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "已飞总里程"
                                        value: "—"
                                        unit: "km"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "航向对地 COG"
                                        value: root.vehicle && root.vehicle.positionValid
                                               ? Math.round(root.vehicle.groundCourse) + "°" : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "任务剩余 ETA"
                                        hint: "到下一航点预估：目标距离 ÷ 地速；悬停/无目标不给假预估"
                                        value: root.missionEtaText()
                                    }
                                    }

                                    // ---- 动力电池卡已删（2026-11-10 用户要求）----
                                    // 电量条整合进视频区右列「电池余量」块（详情页
                                    // 不再有电池卡）；功率/电流/耗电量明细行与
                                    // 单体压差/放电倍率/电芯温升/电调转速一并退役
                                    //（后者本就无标准 MAVLink 源，按稿 "—" 占位）；
                                    // 多电池对比条迁入动力页 MotorPanel 上方。

                                    // ---------- 飞控核心 ----------
                                    // 设计稿七行定稿（原"状态 SYS"节更名重排）：EKF
                                    // 融合与系统运行计时有源直绑；CPU/RAM/芯片温度/
                                    // 黑匣子/地磁偏角飞控无标准 MAVLink 遥测，按稿 "—"
                                    // 占位。HDOP/卫星颗数在顶栏 GPS 徽章、解锁状态在
                                    // 顶部模式卡承载，不再重复成行。
                                    DetailSection {
                                        Layout.preferredWidth: 160
                                        Layout.fillHeight: true
                                        stretchRows: true
                                        // 大屏行距封顶（2026-11-05 layout）：
                                        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
                                        // 不触发；4K/大窗口防止 7 行被摊散
                                        maxRowHeight: 40
                                        dividers: true
                                        compactRows: detailFlick.width > 860
                                        // 状态灯：EKF3 核心位（bit0-6）全收敛=绿，
                                        // 未收敛=红（与下方 EKF 行同一判据），
                                        // 无 EKF 遥测=灰
                                        dotColor: {
                                            if (!root.vehicle || !root.vehicle.ekfStatusValid)
                                                return Theme.borderStrong
                                            return (root.vehicle.ekfStatusFlags & 0x7F) === 0x7F
                                                   ? Theme.success : Theme.danger
                                        }
                                        title: "飞控核心"
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "CPU 算力负载"
                                        value: "—"
                                        unit: "%"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "RAM 内存占用"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "EKF3 融合状态"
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
                                                ? "收敛 (" + hex + ")"
                                                : "未收敛 (" + hex + ")"
                                        }
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "地磁偏角"
                                        value: "—"
                                        unit: "°"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "主芯片温度"
                                        value: "—"
                                        unit: "℃"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "黑匣子日志"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "系统运行计时"
                                        hint: "无飞控起飞基准时，由地面站从解锁沿开始计时"
                                        value: root.vehicle && root.vehicle.flightTimeValid
                                               ? root.fmtHms(root.vehicle.flightTimeSeconds) : "—"
                                    }
                                    TelemetryRow {
                                        // 固件识别（AUTOPILOT_VERSION，注册沿主动索取）：
                                        // 版本 + 发布档 + git hash；未回包时不伪装读数
                                        Layout.fillWidth: true
                                        label: "固件版本"
                                        hint: "飞控固件版本与构建哈希（AUTOPILOT_VERSION）"
                                        value: root.vehicle && root.vehicle.firmwareValid
                                               ? root.vehicle.firmwareVersion
                                                 + (root.vehicle.firmwareGitHash !== ""
                                                    ? " · " + root.vehicle.firmwareGitHash : "")
                                               : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "硬件板卡"
                                        hint: "飞控板卡 ID（board_version）"
                                        value: root.vehicle && root.vehicle.firmwareValid
                                               ? root.vehicle.boardVersion : "—"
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

                                    // ---------- 传感器健康 ----------
                                    // 设计稿七行定稿：自检上报状态由 SYS_STATUS 聚合
                                    //（任一项故障即"存在故障"，不伪装"全部正常"）；
                                    // 双IMU一致性/加速度计零偏/双磁罗盘校验/动压差
                                    // 空速计/激光对地雷达无对应遥测，按稿 "—"。七行
                                    // 之后保留 SYS_STATUS 逐项健康列表（真实数据，
                                    // C++ 固定六项顺序：主陀螺仪/加速度计/罗盘/气压计/
                                    // GPS/RC接收机，超时后全部置"未知"）。
                                    DetailSection {
                                        Layout.preferredWidth: 160
                                        Layout.fillHeight: true
                                        stretchRows: true
                                        // 大屏行距封顶（2026-11-05 layout）：
                                        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
                                        // 不触发；4K/大窗口防止 7 行被摊散
                                        maxRowHeight: 40
                                        dividers: true
                                        compactRows: detailFlick.width > 860
                                        // 状态灯：自检全正常=绿，任一项故障=红
                                        //（与"自检上报状态"行同判据），无自检=灰
                                        dotColor: {
                                            if (!root.vehicle || !root.vehicle.sysStatusValid)
                                                return Theme.borderStrong
                                            var list = root.vehicle.sensorHealth
                                            for (var i = 0; i < list.length; ++i)
                                                if (list[i].status === "故障") return Theme.danger
                                            return Theme.success
                                        }
                                        title: "传感器健康"
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "自检上报状态"
                                        hint: "SYS_STATUS 3 秒未刷新即视为超时"
                                        value: {
                                            if (!root.vehicle || !root.vehicle.sysStatusValid) return "—"
                                            var list = root.vehicle.sensorHealth
                                            for (var i = 0; i < list.length; ++i)
                                                if (list[i].status === "故障") return "存在故障"
                                            return "全部正常"
                                        }
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "双 IMU 一致性"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "加速度计零偏"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "双磁罗盘校验"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "动压差空速计"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "激光对地雷达"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "机体振动水平"
                                        hint: "VIBRATION 三轴振动（m/s²）+ 加速度计削波累计；3 秒未刷新即视为超时"
                                        value: {
                                            if (!root.vehicle || !root.vehicle.vibrationValid) return "—"
                                            var v = root.vehicle
                                            var clip = v.vibrationClip0 + v.vibrationClip1 + v.vibrationClip2
                                            return v.vibrationX.toFixed(2) + " / "
                                                   + v.vibrationY.toFixed(2) + " / "
                                                   + v.vibrationZ.toFixed(2)
                                                   + " m/s² · 削波 " + clip
                                        }
                                    }
                                    Repeater {
                                        model: root.vehicle ? root.vehicle.sensorHealth : []
                                        delegate: RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Theme.spacePill
                                            Text { text: modelData.name; font.pixelSize: Theme.fontBody; color: Theme.textSecondary
                                                   Layout.preferredWidth: 52 }
                                            Text { text: modelData.status; font.pixelSize: Theme.fontBody
                                                   font.family: Theme.fontFamilyMono
                                                   color: modelData.status === "正常" ? Theme.success
                                                          : (modelData.status === "故障" ? Theme.danger : Theme.textSoft)
                                                   Layout.fillWidth: true }
                                        }
                                    }
                                    }

                                    // ---------- 通讯射频 ----------
                                    // 设计稿七行定稿（原"链路"节更名）：接收错误行走
                                    // RADIO_STATUS rxerrors（累计计数，不是百分比）；
                                    // 链路质量行用 rssiPercent（0~254 归一，不拿 0% 冒充）；
                                    // 遥控上行/频段信道/吞吐/RTT/图传射频无标准遥测，
                                    // 按稿 "—" 占位。远端 RSSI/TX 缓冲稿面没有，退役。
                                    DetailSection {
                                        Layout.preferredWidth: 160
                                        Layout.fillHeight: true
                                        stretchRows: true
                                        // 大屏行距封顶（2026-11-05 layout）：
                                        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
                                        // 不触发；4K/大窗口防止 7 行被摊散
                                        maxRowHeight: 40
                                        dividers: true
                                        compactRows: detailFlick.width > 860
                                        // 状态灯：链路质量三档（≥60 稳 / ≥35 弱 /
                                        // 更低危险，与 LinkPanel.levelColor 同档），
                                        // 无 RADIO_STATUS=灰
                                        dotColor: {
                                            var p = root.rssiPercent()
                                            if (p < 0) return Theme.borderStrong
                                            if (p >= 60) return Theme.success
                                            if (p >= 35) return Theme.warning
                                            return Theme.danger
                                        }
                                        title: "通讯射频"
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "遥控上行链路"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "数传频段信道"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "数传吞吐速率"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "接收错误"
                                        hint: "RADIO_STATUS rxerrors：累计计数，不是百分比"
                                        value: root.vehicle && root.vehicle.radioRxErrors >= 0
                                               ? root.vehicle.radioRxErrors : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "往返通信延时"
                                        value: "—"
                                        unit: "ms"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "链路质量"
                                        hint: "RADIO_STATUS.rssi 0~254 归一为百分比（与链路页同一算法）"
                                        value: root.rssiPercent() >= 0
                                               ? root.rssiPercent() + " %" : "—"
                                        // 链路质量量级条（0~100%，与链路页"链路质量"同一真相）
                                        barFrac: root.rssiPercent() >= 0
                                                 ? root.rssiPercent() / 100.0 : -1
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "图传射频"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    }

                                    // 机队节已删（2026-10-20 设计图定稿：详情仅四卡）：
                                    // 多机切换由机群列承载，当前机信息顶栏/详情四卡都有。
                                }
                            }

                            // ---- 动力页：四电机动力遥测（2026-10-22 参考件
                            // DroneMotorPanel.qml 移植 + 合规改造）----
                            // 数据源：VehicleState.motors（SERVO_OUTPUT_RAW 输出
                            // PWM + ESC_TELEMETRY_1_TO_4 转速/温度/电流）。电调
                            // 不发遥测时环表自动降级 PWM 输出档、温度/电流显示
                            // "—"（真实状态优先）；QVariantList 不建绑定依赖，
                            // 卡片由 motorsRevision 驱动显式刷新（组件内实现）。
                            Flickable {
                                id: powerFlick
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                contentWidth: width
                                contentHeight: powerCol.height
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar { }

                                ColumnLayout {
                                    id: powerCol
                                    width: powerFlick.width
                                    spacing: Theme.spaceMD

                                    // 多电池对比条（2026-11-10 随「动力电池」
                                    // 详情卡删除迁入动力页）：≥2 块电池才有
                                    // 比较语义，显示偏好（设置页）与门控 AND
                                    BarChart {
                                        Layout.fillWidth: true
                                        visible: appSettings.showBatteryBars
                                                 && root.vehicle
                                                 && root.vehicle.batteries.length >= 2
                                        implicitHeight: 96
                                        series: root.batteryBars()
                                        maxValue: 100
                                        valid: !!root.vehicle
                                    }

                                    MotorPanel {
                                        Layout.fillWidth: true
                                        motors: root.vehicle ? root.vehicle.motors : []
                                        motorsRevision: root.vehicle
                                                        ? root.vehicle.motorsRevision : 0
                                        motorsValid: root.vehicle
                                                     ? root.vehicle.motorsValid : false
                                        packVoltage: root.vehicle
                                                     ? root.vehicle.batteryVoltage : 0
                                        packVoltageValid: root.vehicle
                                                          ? root.vehicle.batteryValid : false
                                        packCurrent: root.vehicle
                                                     ? root.vehicle.batteryCurrent : 0
                                        batteryRemaining: root.vehicle
                                                          ? root.vehicle.batteryRemaining : -1
                                        lowPct: appSettings.fleetLowBatteryPct
                                    }
                                }
                            }

                            // ---- 链路页：数据链路遥测（2026-10-22 参考件
                            // DroneLink.qml 移植 + 合规改造）----
                            // 数据源：RADIO_STATUS（本地/远端 RSSI 0~254、TX 缓冲、
                            // 噪声、接收错误、FEC 修复）+ MAVLink 链路状态。参考件
                            // 的 dBm/延迟/带宽/频段无数据源，一律不显示（真实状态
                            // 优先）；RSSI 归一算法与顶栏徽章同一真相（*100/254）。
                            Flickable {
                                id: linkFlick
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                contentWidth: width
                                contentHeight: linkCol.height
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar { }

                                ColumnLayout {
                                    id: linkCol
                                    width: linkFlick.width
                                    spacing: Theme.spaceMD

                                    LinkPanel {
                                        Layout.fillWidth: true
                                        radioValid: root.vehicle
                                                    ? root.vehicle.radioStatusValid : false
                                        rssiRaw: root.vehicle
                                                 ? root.vehicle.radioRssi : -1
                                        remoteRssiRaw: root.vehicle
                                                       ? root.vehicle.radioRemoteRssi : -1
                                        txbufPercent: root.vehicle
                                                      ? root.vehicle.radioTxBuffer : -1
                                        noiseRaw: root.vehicle
                                                  ? root.vehicle.radioNoise : -1
                                        rxErrors: root.vehicle
                                                  ? root.vehicle.radioRxErrors : 0
                                        fixedErrors: root.vehicle
                                                     ? root.vehicle.radioFixedErrors : 0
                                        linkUp: root.activeDroneOnline
                                        linkStateText: root.activeDroneLink
                                        // 多链路总览（2026-11-11）：1s 节流快照
                                        //（linkOverviewTimer 命令式刷新，非绑定）
                                        linksData: root._linkRows
                                        boundLinkId: root._boundLinkId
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
                            // 2026-10-22 图切换行（用户"尽量不要滑动查看"）：
                            // 多图一次一张占满视口，纵滚退役（工具行变三行，
                            // 每行独立语义：选图 / 选窗 / 操作）。
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: Theme.spacePill

                                // 图选择行：行首"视图"小标签把两排同款药丸区分开
                                // （2026-11-10 polish：原图选择行与时间窗行外观完全
                                // 相同，不读代码分不出哪排是图、哪排是窗口）。
                                RowLayout {
                                    Layout.fillWidth: true
                                    Text {
                                        text: "视图"
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.textSecondary
                                        Layout.rightMargin: Theme.spaceXS
                                    }
                                    Repeater {
                                        model: [{ idx: 0, label: "飞行" },
                                                { idx: 1, label: "电池" },
                                                { idx: 2, label: "链路" },
                                                { idx: 3, label: "振动" }]
                                        delegate: ActionButton {
                                            text: modelData.label
                                            implicitHeight: root.szSmall
                                            font.pixelSize: Theme.fontCaption
                                            Layout.preferredWidth: root.touchMode ? 76 : Math.round(56 * uiScale)
                                            baseColor: root.chartIndex === modelData.idx
                                                       ? Theme.accent : Theme.border
                                            pressedColor: root.chartIndex === modelData.idx
                                                          ? Theme.accentBright : Theme.surfacePressed
                                            onClicked: root.chartIndex = modelData.idx
                                        }
                                    }
                                    Item { Layout.fillWidth: true }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    Text {
                                        text: "时间窗"
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.textSecondary
                                        Layout.rightMargin: Theme.spaceXS
                                    }
                                    // S1 时间窗切换：1/5/15 分钟（采样缓冲 1800 点 = 15min 上限）
                                    Repeater {
                                        model: [{ sec: 60, label: "1 分钟" },
                                                { sec: 300, label: "5 分钟" },
                                                { sec: 900, label: "15 分钟" }]
                                        delegate: ActionButton {
                                            text: modelData.label
                                            implicitHeight: root.szSmall
                                            font.pixelSize: Theme.fontCaption
                                            Layout.preferredWidth: root.touchMode ? 76 : Math.round(56 * uiScale)
                                            baseColor: root.chartWindowSec === modelData.sec
                                                       ? Theme.accent : Theme.border
                                            // 按压色随底色走：选中(accent 底)按压提亮，
                                            // 未选中(中性底)走默认 surfacePressed——中性灰上
                                            // 突跳高饱和蓝是"亮蓝闪跳"，与 G-color 基调冲突
                                            pressedColor: root.chartWindowSec === modelData.sec
                                                          ? Theme.accentBright : Theme.surfacePressed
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
                                // 低频动作行：清空采样 / 导出 / 序列配置 / 方案存档。
                                // 动作语义彼此独立 → 间距分开（上方两排是互斥选择，
                                // 保持连排药丸）。导出结果跟随本行显示，不再独占
                                // 一行（2026-11-10 polish：省下的高度留给图）。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    ActionButton {
                                        text: "清空采样"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 88 : Math.round(68 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: root.clearChartSamples()
                                    }
                                    // M4 CSV 导出：飞行数据留档/离线分析（roadmap M4）
                                    ActionButton {
                                        text: "导出 CSV"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 84 : Math.round(64 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: root.exportChartCsv()
                                    }
                                    // D2 序列配置：每序列 左轴/右轴/关闭 三态
                                    ActionButton {
                                        text: "序列配置"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 80 : Math.round(64 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: {
                                            chartFieldConfigPopup.refreshFromDefs()
                                            chartFieldConfigPopup.open()
                                        }
                                    }
                                    // D3 方案存档：保存/导入（分享 = 发 json 文件）
                                    ActionButton {
                                        text: "方案存档"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 80 : Math.round(64 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: {
                                            chartProfilePopup.refreshList()
                                            chartProfilePopup.open()
                                        }
                                    }
                                    // 导出结果反馈（成功/失败都走这里，与航线文件行同款模式）
                                    Text {
                                        Layout.fillWidth: true
                                        Layout.leftMargin: Theme.spaceXS
                                        visible: chartExporter.lastMessage !== ""
                                        text: chartExporter.lastMessage
                                        font.pixelSize: Theme.fontCaption
                                        color: chartExporter.lastOk ? Theme.success : Theme.danger
                                        elide: Text.ElideMiddle
                                    }
                                }

                                // 多图切换查看（2026-10-22 用户"尽量不要滑动
                                // 查看"，2026-10-23 L3 增振动第四图）：纵滚时
                                // 右栏 ~500px 每图净绘图区仅
                                // ~120px 双轴刻度挤成一团难判读，切换后单图
                                // 占满全部可用高度。各图同位叠放 visible 切换，
                                // 切入 150ms OutCubic 淡入（页签切换内容淡入
                                // 同档，退场瞬时）；不可见图不重绘，采样在根层
                                // 持续进行不丢数据。
                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true

                                    TelemetryChart {
                                        id: flightChart
                                        anchors.fill: parent
                                        touchHints: root.touchMode
                                        visible: root.chartIndex === 0
                                        opacity: visible ? 1 : 0
                                        Behavior on opacity {
                                            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                                        }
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
                                        anchors.fill: parent
                                        touchHints: root.touchMode
                                        visible: root.chartIndex === 1
                                        opacity: visible ? 1 : 0
                                        Behavior on opacity {
                                            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                                        }
                                        samples: root.chartWindowedSamples
                                        windowLabel: "电池电压 / 剩余电量"
                                        fields: root.chartVoltFields
                                    }

                                    // M5 链路质量趋势：RSSI 劣化提前于断链可见
                                    // （roadmap M5）。数传未上报时两条线全 null（空图），
                                    // 与"无无线电数据"详情行语义一致，不画 0% 假象。
                                    TelemetryChart {
                                        id: linkChart
                                        anchors.fill: parent
                                        touchHints: root.touchMode
                                        visible: root.chartIndex === 2
                                        opacity: visible ? 1 : 0
                                        Behavior on opacity {
                                            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                                        }
                                        samples: root.chartWindowedSamples
                                        windowLabel: "链路 RSSI"
                                        fields: root.chartLinkFields
                                    }

                                    // L3 机体振动趋势：三轴 VIBRATION 原值。飞控未发
                                    // 振动流/数据过期时三条线全 null（空图），与详情行
                                    // "—" 同语义，不画 0 假象（真实状态优先）
                                    TelemetryChart {
                                        id: vibrationChart
                                        anchors.fill: parent
                                        touchHints: root.touchMode
                                        visible: root.chartIndex === 3
                                        opacity: visible ? 1 : 0
                                        Behavior on opacity {
                                            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                                        }
                                        samples: root.chartWindowedSamples
                                        windowLabel: "机体振动 X/Y/Z"
                                        fields: root.chartVibFields
                                    }
                                }
                            }

                            // ---- 机队页已删（P-distill）----
                            // 原页只有一行 "#sysid flightMode" + 内部黑话空态；
                            // 多机列表并入详情页顶部"机队"分节。

                            // ---- 航线页：航点表 + 属性编辑 ----
                            // 2026-11-10 polish：页面改为整页滚动。原实现是固定高度
                            // 的 ColumnLayout，选中航点后编辑区一出现就把 fillHeight
                            // 的航点表压成 0 高（列表凭空消失），状态行/引导行也参与
                            // 争抢。整页 Flickable 后列表给固定档高度，其余内容按序
                            // 滚动，选中编辑不再吞掉列表。
                            Flickable {
                                id: missionFlick
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                contentWidth: width
                                contentHeight: missionPageCol.implicitHeight
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar { }

                            ColumnLayout {
                                id: missionPageCol
                                width: missionFlick.width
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
                                        text: root.currentDroneLabel + " · " + missionModel.count + " 航点"
                                              + (missionModel.count > 1
                                                 ? " · " + root.fmtDistance(root.missionDistanceM) : "")
                                        font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                        Layout.fillWidth: true; elide: Text.ElideRight
                                    }
                                    ActionButton {
                                        text: "航线文件"
                                        implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 88 : Math.round(74 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: {
                                            root.reloadMissionList()
                                            missionFileDialog.open()
                                        }
                                    }
                                    // 多机任务分配（2026-11-12）：把当前航线批量
                                    // 下发到勾选的在线机；确认与进度在对话框内完成，
                                    // 不占右栏常驻空间。
                                    ActionButton {
                                        text: "分配任务"
                                        Accessible.name: "把当前航线批量下发到勾选的在线飞机"
                                        enabled: missionModel.count > 0
                                        implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 88 : Math.round(74 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: root.openTaskAssignDialog()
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
                                    Row {
                                        spacing: Theme.spaceTight
                                        Rectangle { width: 14; height: 3; radius: 1; color: Theme.droneColor(1) }
                                        Rectangle { width: 14; height: 3; radius: 1; color: Theme.droneColor(2) }
                                    }
                                    Text { text: "他机（识别色）"; font.pixelSize: Theme.fontCaption; color: Theme.textSecondary }
                                    Item { Layout.fillWidth: true }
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
                                        id: waypointEditButton
                                        text: root.waypointEditMode ? "结束编辑" : "编辑航线"
                                        checkable: true
                                        implicitHeight: root.szTiny
                                        font.pixelSize: Theme.fontCaption
                                        Layout.fillWidth: true; Layout.minimumWidth: 66
                                        // 不把 checked 绑定到 waypointEditMode —— Button 会命令式
                                        // 改写 checked 破坏绑定；checked 即唯一模式来源
                                        onClicked: {
                                            // 与目标点/侦察区域/测距互斥：进入编辑航线
                                            // 前先退出其他取点模式
                                            if (checked) root.enterExclusiveMapMode("waypoint")
                                            root.waypointEditMode = checked
                                            if (!checked) root.selectedWaypoint = -1
                                        }
                                    }
                                    // 上传任务：把本地编辑的航线经 MAVLink Mission Protocol
                                    // 写进飞控。上传后需手动切 AUTO 模式才开始按航线飞行
                                    // （不上传/不切模式，飞控根本不知道这条航线的存在）。
                                    ActionButton {
                                        text: missionControl.busy ? "上传中…" : "上传任务"
                                        implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        Layout.fillWidth: true; Layout.minimumWidth: 74
                                        baseColor: Theme.border
                                        enabled: missionControl.canUpload && missionModel.count > 0
                                        onClicked: {
                                            root.lastMissionTransfer = "upload"
                                            missionControl.uploadMission(
                                                root.missionToVariantList())
                                        }
                                    }
                                    ActionButton {
                                        id: downloadMissionButton
                                        text: missionControl.busy ? "传输中…" : "从飞控下载"
                                        implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        // 触摸档字号随 uiScale 放大（1.4 档 15.4px，5 汉字
                                        // 需 93px），固定 88 会截字 —— 宽度同步乘档
                                        Layout.fillWidth: true; Layout.minimumWidth: 74
                                        baseColor: Theme.border
                                        enabled: missionControl.canDownload
                                        onClicked: {
                                            root.lastMissionTransfer = "download"
                                            missionControl.downloadMission()
                                        }
                                    }
                                    ActionButton {
                                        id: clearMissionButton
                                        text: "清除飞控任务"
                                        implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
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
                                            // 只有"目标 = 当前机"的上传才快照飞控线：
                                            // 多机任务分配给 A 机下发时，不能把 B 机
                                            // （当前机）的本地航线误点亮成"已上传"，
                                            // 也不该弹当前机的切 AUTO 引导
                                            if (missionControl.uploadState === 2
                                                    && missionControl.uploadTargetSysid
                                                       === root.activeDroneSysid) {
                                                root.snapshotFcRoute(root.missionToVariantList())
                                                // 上传成功 → 给"切 AUTO 开始执行"引导；
                                                // 当前已在 AUTO 时不提示
                                                root.uploadAutoPrompt = true
                                            } else if (missionControl.uploadState === 1) {
                                                root.uploadAutoPrompt = false
                                            }
                                        }
                                        // 命令成功（CommandSucceeded = 2）：仅清除
                                        // 飞控任务时清飞控线（挂起标记区分，设置
                                        // 当前航点成功不动它）
                                        onCommandStateChanged: {
                                            if (root._clearMissionPending
                                                    && missionControl.commandState === 2) {
                                                root._clearMissionPending = false
                                                root._fcRoute = []
                                                root.fcRouteRev++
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
                                                root.replaceMission(waypoints)
                                                root.snapshotFcRoute(waypoints)
                                                return
                                            }
                                            root.pendingFcWaypoints = waypoints
                                            root.downloadDiffFcCount = waypoints.length
                                            root.downloadDiffLocalCount = missionModel.count
                                            root.downloadDiffCount = root.missionDiffCount(
                                                        root.missionToVariantList(), waypoints)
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
                                            radius: 12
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
                                                        root._clearMissionPending = true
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
                                            radius: 12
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
                                                text: "飞控 " + root.downloadDiffFcCount + " 点 / 本地 "
                                                      + root.downloadDiffLocalCount + " 点 / "
                                                      + root.downloadDiffCount + " 点不同"
                                                font.pixelSize: Theme.fontLabel
                                                font.family: Theme.fontFamilyMono
                                                color: Theme.textPrimary
                                                wrapMode: Text.WordWrap
                                                Layout.fillWidth: true
                                            }
                                            Text {
                                                text: "覆盖会以飞控任务为准替换本地航线"
                                                      + (root.downloadDiffLocalCount > 0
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
                                                        root.snapshotFcRoute(root.pendingFcWaypoints)
                                                        root.pendingFcWaypoints = []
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
                                                        root.saveMissionAs("_draft_backup")
                                                        root.replaceMission(root.pendingFcWaypoints)
                                                        root.snapshotFcRoute(root.pendingFcWaypoints)
                                                        root.pendingFcWaypoints = []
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
                                        implicitHeight: root.touchMode ? 44 : 24
                                        Layout.preferredWidth: Math.round(88 * uiScale)
                                        Layout.alignment: Qt.AlignVCenter
                                        baseColor: Theme.border
                                        pressedColor: Theme.alarmBorder
                                        onClicked: missionControl.cancelTransfer()
                                    }
                                    // 传输失败重试（复用同一门禁与路径，不绕过）
                                    ActionButton {
                                        visible: missionStatusRow.transferFailed
                                                 && ((root.lastMissionTransfer === "upload"
                                                      && missionControl.uploadState === 3)
                                                     || (root.lastMissionTransfer === "download"
                                                         && missionControl.downloadState === 3))
                                        text: root.lastMissionTransfer === "upload"
                                              ? "重试上传" : "重试下载"
                                        implicitHeight: root.touchMode ? 44 : 24
                                        Layout.preferredWidth: root.touchMode ? 96 : 84
                                        font.pixelSize: Theme.fontLabel
                                        Layout.alignment: Qt.AlignVCenter
                                        baseColor: Theme.accentDeep
                                        pressedColor: Theme.accent
                                        enabled: root.lastMissionTransfer === "upload"
                                                 ? (missionControl.canUpload
                                                    && missionModel.count > 0)
                                                 : missionControl.canDownload
                                        onClicked: {
                                            if (root.lastMissionTransfer === "upload")
                                                missionControl.uploadMission(
                                                    root.missionToVariantList())
                                            else
                                                missionControl.downloadMission()
                                        }
                                    }
                                }

                                // 上传成功 → 引导切 AUTO（走 requestControl 确认链路）
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spaceSM
                                    visible: root.uploadAutoPrompt
                                             && root.vehicle && root.vehicle.heartbeatValid
                                             && root.vehicle.flightMode !== "AUTO"
                                    Text {
                                        text: "任务已上传 — 切到 AUTO 后飞控才会执行"
                                        font.pixelSize: Theme.fontLabel
                                        color: Theme.success
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    ActionButton {
                                        text: "切到 AUTO"
                                        implicitHeight: root.touchMode ? 44 : 26
                                        Layout.preferredWidth: root.touchMode ? 96 : 84
                                        font.pixelSize: Theme.fontLabel
                                        baseColor: Theme.accentDeep
                                        pressedColor: Theme.accent
                                        enabled: root.controlActionEnabled("mode")
                                        onClicked: root.requestControl("mode", "AUTO")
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
                                        implicitHeight: root.szTiny
                                        font.pixelSize: Theme.fontCaption
                                        Layout.fillWidth: true
                                        enabled: root.missionUndoStack.length > 0
                                        baseColor: Theme.border
                                        pressedColor: Theme.surfacePressed
                                        Accessible.name: "撤销航点编辑（Ctrl+Z）"
                                        onClicked: root.undoMission()
                                    }
                                    ActionButton {
                                        text: "重做"
                                        implicitHeight: root.szTiny
                                        font.pixelSize: Theme.fontCaption
                                        Layout.fillWidth: true
                                        enabled: root.missionRedoStack.length > 0
                                        baseColor: Theme.border
                                        pressedColor: Theme.surfacePressed
                                        Accessible.name: "重做航点编辑（Ctrl+Shift+Z）"
                                        onClicked: root.redoMission()
                                    }
                                    ActionButton {
                                        visible: root.selectedWaypoint > 0
                                        text: "中点插入"
                                        implicitHeight: root.szTiny
                                        font.pixelSize: Theme.fontCaption
                                        Layout.fillWidth: true
                                        enabled: root.selectedWaypoint > 0
                                                 && root.selectedWaypoint < missionModel.count
                                        baseColor: Theme.border
                                        pressedColor: Theme.surfacePressed
                                        Accessible.name: "在选中航点与下一点之间插入新航点"
                                        onClicked: root.insertWaypointAtMidpoint()
                                    }
                                    ActionButton {
                                        visible: root.selectedWaypoint > 0
                                        text: "居中"
                                        implicitHeight: root.szTiny
                                        font.pixelSize: Theme.fontCaption
                                        Layout.fillWidth: true
                                        baseColor: Theme.border
                                        pressedColor: Theme.surfacePressed
                                        Accessible.name: "地图居中到选中航点"
                                        onClicked: root.centerOnSelectedWaypoint()
                                    }
                                }

                                // 闭环收尾（2026-11-13 用户需求）：末项不是
                                // 返航/降落时给出显式入口——否则任务飞完停在
                                // MIS_DONE_BEHAVE（默认悬停），操作员易误以为
                                // 会自动回来。已有收尾则整行隐藏（不重复提示）。
                                ActionButton {
                                    Layout.fillWidth: true
                                    visible: missionModel.count > 0
                                             && !root.missionHasLandingTail()
                                    text: "闭环收尾 — 追加返航（回 Home 降落）"
                                    implicitHeight: root.szTiny
                                    font.pixelSize: Theme.fontCaption
                                    baseColor: Theme.border
                                    pressedColor: Theme.surfacePressed
                                    Accessible.name: "在航线末尾追加返航，形成回 Home 降落的闭环"
                                    onClicked: root.appendHomeReturn()
                                }

                                // M2 任务执行视图：当前航点 + 段进度 + 到达 ETA
                                // （roadmap M2：任务态势从"列表"升级为"进度"）。
                                // 数据链：MISSION_CURRENT(当前航点) +
                                // NAV_CONTROLLER_OUTPUT(目标距离) + VFR_HUD(地速)。
                                // 飞控无激活任务（missionCurrentValid=false）时整块隐藏。
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spaceXS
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

                                // 航点表。列为 序号 / 命令 / 高度 / 距上一点。
                                // 「距上一点」比总长更有用：规划时最常问的是"这一段多长"。
                                ListView {
                                    id: wpListView
                                    Layout.fillWidth: true
                                    // 固定档高度（不再 fillHeight）：航点表自带滚动条，
                                    // 页面整体滚动交给外层 Flickable；选中编辑区出现时
                                    // 列表不会被压成 0 高。96 档保证空态提示可见，260
                                    // 档封顶，更多航点在表内滚动。
                                    Layout.preferredHeight: Math.max(96, Math.min(260,
                                        missionModel.count * (root.touchMode ? 44 : 22) + 8))
                                    clip: true
                                    model: missionModel
                                    spacing: Theme.spaceTight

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
                                                  ? Theme.waypointExecTint : "transparent")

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
                                                   font.pixelSize: Theme.fontCaption; font.family: Theme.fontFamilyMono
                                                   color: Theme.textSecondary
                                                   // 序号可到 3 位数，字号放大后 20 固定宽会截
                                                   Layout.preferredWidth: Math.round(20 * uiScale) }
                                            Text { text: root.cmdLabel(model.cmd)
                                                   font.pixelSize: Theme.fontCaption; color: Theme.textPrimary
                                                   Layout.preferredWidth: 36 }
                                            Text { text: Number(model.alt).toFixed(0) + " m"
                                                   font.pixelSize: Theme.fontCaption; font.family: Theme.fontFamilyMono
                                                   color: Theme.textPrimary; Layout.preferredWidth: 54 }
                                            Text { text: root.legDistanceText(index)
                                                   font.pixelSize: Theme.fontCaption; font.family: Theme.fontFamilyMono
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

                                // 选中航点编辑区（2026-11-10 polish）：分隔线与航点表
                                // 切开；标题行承担区块标题与"删除"入口，命令按钮行
                                // 只留类型选择（原先 8 个按钮挤一行，触摸档会溢出）。
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.topMargin: Theme.spaceXS
                                    height: 1
                                    color: Theme.border
                                    visible: root.selectedWaypoint > 0
                                }
                                // 标题行：航点号 + 删除（危险操作与类型按钮分开放）
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    visible: root.selectedWaypoint > 0

                                    Text {
                                        text: "航点 " + root.selectedWaypoint + " · 属性"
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
                                        implicitHeight: root.szTiny
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.dangerDeep
                                        pressedColor: Theme.dangerDeepPressed
                                        onClicked: root.deleteSelectedWaypoint()
                                    }
                                }
                                // 类型行：命令类型用按钮而非下拉框（只有五项，全展开
                                // 比"点开再选"少一次操作，当前类型始终可见）。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    visible: root.selectedWaypoint > 0

                                    Text { text: "类型"
                                           font.pixelSize: Theme.fontCaption; color: Theme.textSecondary }

                                    Repeater {
                                        model: root.cmdTable
                                        delegate: ActionButton {
                                            text: modelData.label
                                            implicitHeight: root.szTiny
                                            font.pixelSize: Theme.fontCaption
                                            Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                            baseColor: root.selectedCmd === modelData.cmd
                                                       ? root.accentColor : Theme.border
                                            // 按压色随底色走（与图表窗口档按钮同款）
                                            pressedColor: root.selectedCmd === modelData.cmd
                                                          ? Theme.accentBright : Theme.surfacePressed
                                            onClicked: root.setSelectedCmd(modelData.cmd)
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
                                    visible: root.selectedWaypoint > 0

                                    Text { text: "相对高度"
                                           font.pixelSize: Theme.fontCaption; color: Theme.textSecondary }
                                    ActionButton {
                                        text: "−50"; implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: root.stepSelectedAlt(-50)
                                    }
                                    ActionButton {
                                        text: "−10"; implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: root.stepSelectedAlt(-10)
                                    }
                                    Text {
                                        text: root.selectedAlt.toFixed(0) + " m"
                                        font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                                        color: Theme.textPrimary
                                        Layout.preferredWidth: root.touchMode ? 76 : Math.round(56 * uiScale)
                                        horizontalAlignment: Text.AlignHCenter
                                    }
                                    ActionButton {
                                        text: "+10"; implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: root.stepSelectedAlt(10)
                                    }
                                    ActionButton {
                                        text: "+50"; implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 64 : Math.round(40 * uiScale)
                                        baseColor: Theme.border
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
                                    spacing: Theme.spacePill
                                    visible: root.selectedWaypoint > 0

                                    ActionButton {
                                        text: "从此航点继续"
                                        implicitHeight: root.szTiny; font.pixelSize: Theme.fontCaption
                                        // 6 汉字（66px）+ 16px 内边距；触摸档宽度同步抬升，
                                        // 字号随档放大后宽度再乘 uiScale（1.4 档 6 字需 109px）
                                        Layout.preferredWidth: root.touchMode ? Math.round(96 * uiScale) : 88
                                        baseColor: Theme.border
                                        enabled: missionControl.canDownload && !missionControl.busy
                                        onClicked: setCurrentItemConfirmDialog.open()
                                    }
                                    Text {
                                        text: "让飞控跳转到航点 " + root.selectedWaypoint
                                              + " 并从那里继续执行任务"
                                        font.pixelSize: Theme.fontCaption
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
                                        spacing: Theme.spaceLG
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
                                                    missionControl.setCurrentItem(root.selectedWaypoint)
                                                    setCurrentItemConfirmDialog.close()
                                                }
                                            }
                                        }
                                    }
                                }
                            }   // missionPageCol 闭合
                            }   // missionFlick 闭合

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
                                    spacing: Theme.spaceMD

                                    // D7 门禁常驻警示：SITL 控制开关开启期间持续可见。
                                    // 风险场景是"测试时开了门禁，连真机时忘了关"——
                                    // 环境变量级门禁本机可绕过（评估轮 R5），常驻
                                    // 警示是低成本的操作级缓解；口令级门禁列为产品决策。
                                    Rectangle {
                                        Layout.fillWidth: true
                                        visible: flightControl.enabled
                                        // 文案较长：窄右栏单行会溢出，改为可换行的高度自适应
                                        implicitHeight: Math.max(30, sitlBannerText.implicitHeight + 10)
                                        radius: Theme.radiusControl
                                        color: Theme.alarmSurface
                                        border.width: 1
                                        border.color: Theme.danger

                                        Text {
                                            id: sitlBannerText
                                            anchors {
                                                left: parent.left; right: parent.right
                                                leftMargin: Theme.spaceSM; rightMargin: Theme.spaceSM
                                                verticalCenter: parent.verticalCenter
                                            }
                                            text: "SITL 控制门禁已开启 — 连接真机前必须关闭（去掉 PLANMAP_SITL_CONTROLS 后重启）"
                                            font.pixelSize: Theme.fontLabel
                                            color: Theme.alarmText
                                            wrapMode: Text.WordWrap
                                            horizontalAlignment: Text.AlignHCenter
                                        }
                                    }

                                    // ================= 起飞前检查（P0 2026-11-04）=================
                                    // 聚合展示前置条件（只读，不改变任何门禁判定）：
                                    // 链路/心跳/GPS/EKF/罗盘/电池/Home 为阻塞项，
                                    // 任务为非阻塞建议；悬停看单项原因。
                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: preflightCol.implicitHeight + 16
                                        radius: Theme.radiusCard
                                        color: Theme.surfaceRaised
                                        border.width: 1
                                        border.color: root.preflightAllRequiredOk()
                                                      ? Theme.success : Theme.border

                                        ColumnLayout {
                                            id: preflightCol
                                            anchors { left: parent.left; right: parent.right; top: parent.top }
                                            anchors.margins: Theme.spaceSM
                                            spacing: Theme.spacePill

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Text {
                                                    text: "起飞前检查"
                                                    font.pixelSize: Theme.fontEmphasis
                                                    font.bold: true
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                }
                                                Text {
                                                    text: root.preflightAllRequiredOk()
                                                          ? "● 可起飞"
                                                          : "● 未就绪 "
                                                            + (root.preflightChecks().length
                                                               - root.preflightReadyCount()) + " 项"
                                                    font.pixelSize: Theme.fontCaption
                                                    font.bold: true
                                                    color: root.preflightAllRequiredOk()
                                                           ? Theme.success : Theme.warning
                                                    Accessible.name: root.preflightAllRequiredOk()
                                                        ? "起飞前检查全部通过" : "起飞前检查存在未就绪项"
                                                }
                                            }
                                            Flow {
                                                Layout.fillWidth: true
                                                spacing: Theme.spaceXS
                                                Repeater {
                                                    model: root.preflightChecks()
                                                    delegate: Rectangle {
                                                        readonly property bool ready: modelData.ok
                                                        implicitWidth: preflightChip.implicitWidth + 12
                                                        implicitHeight: 22
                                                        radius: 4
                                                        // 就绪项收敛为中性壳（✓ 与绿点仍双编码）；
                                                        // 只有未就绪项用告警底/边——整排全绿会把
                                                        // "未就绪 N 项"掩埋在同色块里（2026-11-10 polish）
                                                        color: ready ? "transparent" : Theme.alarmSurface
                                                        border.width: 1
                                                        border.color: ready ? Theme.border
                                                            : (modelData.required ? Theme.danger : Theme.warning)
                                                        Row {
                                                            id: preflightChip
                                                            anchors.centerIn: parent
                                                            spacing: Theme.spaceXS
                                                            Rectangle {
                                                                width: 6; height: 6; radius: 3
                                                                anchors.verticalCenter: parent.verticalCenter
                                                                color: ready ? Theme.success
                                                                       : (modelData.required ? Theme.danger : Theme.warning)
                                                            }
                                                            Text {
                                                                text: (ready ? "✓ " : "✕ ") + modelData.name
                                                                font.pixelSize: Theme.fontCaption
                                                                color: ready ? Theme.textSecondary : Theme.alarmText
                                                            }
                                                        }
                                                        ToolTip.visible: preflightHover.hovered && !ready
                                                        ToolTip.delay: 400
                                                        ToolTip.text: modelData.hint
                                                        HoverHandler { id: preflightHover }
                                                        Accessible.name: modelData.name
                                                            + (ready ? "：就绪" : "：未就绪，"
                                                               + modelData.hint)
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // ================= 着陆监控卡（2026-11-06）=================
                                    // 低空/接地态才出现（平时不占控制页空间）；读数全部
                                    // 来自遥测，缺失显 "—"（不伪装）。
                                    // 2026-11-10 impeccable polish：从飞行控制卡内部拆出——
                                    // 卡中卡的双层边框是纯装饰噪音，且着陆段最需要的
                                    // "中止 → 悬停"原来埋在卡中部要滚动才能找到；独立成
                                    // 卡并排在动作区之前，着陆段首屏可见。
                                    Rectangle {
                                        Layout.fillWidth: true
                                        visible: root.landingPhase
                                                 || (root.onGround && root._wasAirborne)
                                        implicitHeight: landingCardCol.implicitHeight
                                                        + Theme.spaceSM * 2
                                        radius: Theme.radiusCard
                                        color: Theme.surfaceRaised
                                        border.width: 1
                                        border.color: root.hardDescent ? Theme.danger
                                                    : root.onGround ? Theme.success
                                                    : Theme.warning

                                        ColumnLayout {
                                            id: landingCardCol
                                            anchors { left: parent.left; right: parent.right; top: parent.top }
                                            anchors.margins: Theme.spaceSM
                                            spacing: Theme.spacePill

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.spaceSM
                                                Text {
                                                    text: "着陆监控"
                                                    font.pixelSize: Theme.fontEmphasis
                                                    font.bold: true
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                }
                                                Text {
                                                    text: root.onGround ? "已着陆"
                                                        : root.hardDescent ? "下降过快" : "下降中"
                                                    font.pixelSize: Theme.fontBody
                                                    font.bold: true
                                                    color: root.hardDescent ? Theme.danger
                                                         : root.onGround ? Theme.success
                                                         : Theme.warning
                                                }
                                            }

                                            Text {
                                                text: root.landingReadout(false)
                                                font.pixelSize: Theme.fontLabel
                                                font.family: Theme.fontFamilyMono
                                                color: Theme.textPrimary
                                                wrapMode: Text.WordWrap
                                                Layout.fillWidth: true
                                            }

                                            Text {
                                                visible: root.hardDescent
                                                text: "下降率超过 2 m/s —— 硬着陆风险，建议中止降落转悬停"
                                                font.pixelSize: Theme.fontLabel
                                                color: Theme.danger
                                                wrapMode: Text.WordWrap
                                                Layout.fillWidth: true
                                            }

                                            // 接地收尾：LANDED_STATE 摘要（无消息时明确未知，
                                            // 不编造"已落地"结论）
                                            Text {
                                                visible: root.onGround
                                                text: root.landingSummary !== ""
                                                      ? "接地记录：" + root.landingSummary
                                                      : "已在地面（未收到落地状态摘要）"
                                                font.pixelSize: Theme.fontLabel
                                                color: Theme.textSecondary
                                                wrapMode: Text.WordWrap
                                                Layout.fillWidth: true
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.spaceSM
                                                // 中止降落 → 悬停：LAND 后唯一安全退路，
                                                // 走模式切换的同一门禁与确认链路（不绕过）
                                                ActionButton {
                                                    visible: root.landingPhase
                                                    text: "中止 → 悬停"
                                                    implicitHeight: root.touchMode ? 44 : 28
                                                    font.pixelSize: Theme.fontLabel
                                                    Layout.preferredWidth: Math.round(110 * uiScale)
                                                    enabled: root.controlActionEnabled("mode")
                                                    baseColor: Theme.border
                                                    pressedColor: Theme.surfacePressed
                                                    onClicked: root.requestControl("mode", "LOITER")
                                                }
                                                Item { Layout.fillWidth: true }
                                            }
                                        }
                                    }

                                    // ================= 飞行控制（执行 + 反馈）=================
                                    // 2026-11-10 impeccable polish：卡内按"确认 → 动作 →
                                    // 反馈"三段组织，模式选择/起飞高度另立「模式与起飞
                                    // 参数」卡。原先六类内容平铺同一张卡、主次同权，且
                                    // 主操作压在页面底部（着陆段要滚动才够得到）。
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
                                            spacing: Theme.spacePill

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Text {
                                                    text: "飞行控制"
                                                    font.pixelSize: Theme.fontEmphasis
                                                    font.bold: true
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                }
                                                // 解锁状态常驻（行业惯例：Armed 状态必须持续可见，
                                                // 不能只靠按钮文案"上锁/解锁"推断）。无心跳时不显示，
                                                // 不伪装状态。
                                                Text {
                                                    visible: root.vehicle
                                                             && root.vehicle.heartbeatValid
                                                    text: root.vehicle && root.vehicle.armed
                                                          ? "● 已解锁" : "● 已上锁"
                                                    font.pixelSize: Theme.fontCaption
                                                    font.bold: true
                                                    color: root.vehicle && root.vehicle.armed
                                                           ? Theme.success : Theme.textSoft
                                                }
                                                // 页首常驻警示条已说明 SITL 门禁开启，
                                                // 标题行不再重复同一句话；只在门禁关闭时提示
                                                Text {
                                                    visible: !flightControl.enabled
                                                    text: "控制已关闭"
                                                    font.pixelSize: Theme.fontCaption
                                                    color: Theme.danger
                                                }
                                            }

                                            // 会话级门禁（critique 效率项）：勾选在本会话内保持
                                            //（换机/断链自动重置），不再每条命令清一次——
                                            // 常驻警示条提供持续提醒。放在动作行正上方：
                                            // 先确认、再操作（原先挤在起飞高度行里）。
                                            ThemeCheckBox {
                                                id: controlConfirmCheck
                                                text: "我确认允许向已连接飞机发送控制指令（本会话保持）"
                                                enabled: flightControl.enabled
                                                Layout.fillWidth: true
                                            }

                                            // ---- 起飞前组（行业顺序：解锁 → 起飞）----
                                            // 2026-11-13 控制页布局审计：原四按钮平排把
                                            // "解锁"与"返航/降落"拉成同权重，安全关键操作
                                            // 失去层级；现按行业标准分组——起飞前操作与
                                            // 应急机动分行，色标/门禁/确认链路一行未改。
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.spacePill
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

                                                    // 置灰非哑状态（P2 成果）：悬停显示首条禁用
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
                                            }

                                            // 起飞高度紧邻起飞动作（QGC 惯例：Takeoff 参数与
                                            // Takeoff 同组；原先放在"模式与起飞参数"卡里，
                                            // 执行前要跨卡来回找）
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.spacePill
                                                Text {
                                                    text: "起飞高度"
                                                    font.pixelSize: Theme.fontCaption
                                                    color: Theme.textSecondary
                                                }
                                                ActionButton {
                                                    text: "−"
                                                    implicitHeight: root.touchMode ? 44 : 28
                                                    font.pixelSize: Theme.fontEmphasis
                                                    Layout.preferredWidth: Math.round(32 * uiScale)
                                                    baseColor: Theme.border
                                                    onClicked: root.controlTakeoffAltitude =
                                                               Math.max(1, root.controlTakeoffAltitude - 1)
                                                }
                                                Text {
                                                    text: root.controlTakeoffAltitude.toFixed(0) + " m"
                                                    font.pixelSize: Theme.fontLabel
                                                    font.family: Theme.fontFamilyMono
                                                    color: Theme.textPrimary
                                                    horizontalAlignment: Text.AlignHCenter
                                                    Layout.preferredWidth: Math.round(52 * uiScale)
                                                }
                                                ActionButton {
                                                    text: "+"
                                                    implicitHeight: root.touchMode ? 44 : 28
                                                    font.pixelSize: Theme.fontEmphasis
                                                    Layout.preferredWidth: Math.round(32 * uiScale)
                                                    baseColor: Theme.border
                                                    onClicked: root.controlTakeoffAltitude =
                                                               Math.min(100, root.controlTakeoffAltitude + 1)
                                                }
                                                Item { Layout.fillWidth: true }
                                            }

                                            // ---- 应急机动组（返航 / 降落）----
                                            // 细线 + 小标题做视觉分组：这两类是空中应急动作，
                                            // 与起飞前操作不同权；避让错觉（QGC Actions 面板
                                            // 同样把 RTL/Land 与 Arm/Takeoff 分区呈现）。
                                            Rectangle {
                                                Layout.fillWidth: true
                                                Layout.topMargin: Theme.spaceXS
                                                height: 1
                                                color: Theme.border
                                            }
                                            Text {
                                                text: "应急机动"
                                                font.pixelSize: Theme.fontCaption
                                                color: Theme.textSecondary
                                                Layout.fillWidth: true
                                            }
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.spacePill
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

                                            // 命令反馈：细线切开"操作"与"结果"，反馈文字降一档
                                            //（caption/次要色），不与人可点的动作抢注意力
                                            Rectangle {
                                                Layout.fillWidth: true
                                                Layout.topMargin: Theme.spaceXS
                                                height: 1
                                                color: Theme.border
                                            }
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.spacePill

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
                                                // 清除状态：只在有可清结果时出现（Idle 态不占位）
                                                ActionButton {
                                                    visible: flightControl.statusCode !== 0
                                                    text: flightControl.busy ? "处理中" : "清除状态"
                                                    implicitHeight: root.touchMode ? 44 : 24
                                                    font.pixelSize: Theme.fontCaption
                                                    // 4 汉字在 1.4 档字号（15.4px）下 77.6px，
                                                    // 原 76 会截末字边 —— 宽度随档放大
                                                    Layout.preferredWidth: Math.round(76 * uiScale)
                                                    Layout.alignment: Qt.AlignVCenter
                                                    enabled: !flightControl.busy && flightControl.statusCode !== 0
                                                    baseColor: Theme.border
                                                    onClicked: flightControl.clearStatus()
                                                }
                                                // 失败时行内"重试"：重新走确认链路，不让操作员
                                                // 回忆上一条命令是什么（critique 9 分项）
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

                                    // ================= 飞行模式 =================
                                    // 2026-11-10 impeccable polish：从飞行控制卡拆出——
                                    // 这些是"设置"而非"执行"，和动作/反馈混排是控制页
                                    // 显得杂乱的主因。设置集中成卡，动作卡只留操作。
                                    // 2026-11-13 布局审计：起飞高度迁到起飞动作同组
                                    // （QGC 惯例：Takeoff 参数紧邻 Takeoff），本卡只留模式。
                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: modeGroup.implicitHeight + 16
                                        radius: Theme.radiusCard
                                        color: Theme.surfaceRaised
                                        border.width: 1
                                        border.color: Theme.border

                                        ColumnLayout {
                                            id: modeGroup
                                            anchors { left: parent.left; right: parent.right; top: parent.top }
                                            anchors.margins: Theme.spaceSM
                                            spacing: Theme.spacePill

                                            Text {
                                                text: "飞行模式"
                                                font.pixelSize: Theme.fontEmphasis
                                                font.bold: true
                                                color: Theme.textSecondary
                                                Layout.fillWidth: true
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.spacePill
                                                Text {
                                                    text: "当前模式：" + (root.vehicle && root.vehicle.heartbeatValid
                                                                          ? root.modeCn(root.vehicle.flightMode) : "—")
                                                    font.pixelSize: Theme.fontCaption
                                                    color: Theme.textSecondary
                                                    Layout.fillWidth: true
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    text: "目标模式"
                                                    font.pixelSize: Theme.fontCaption
                                                    color: Theme.textSecondary
                                                }
                                                // ThemeComboBox：统一表单词汇（全库最后一个
                                                // 原生 ComboBox 收编）；热区语义原样保留
                                                ThemeComboBox {
                                                    id: controlModeBox
                                                    Layout.fillWidth: true
                                                    // 显示中文（modeCn 映射），下发仍用英文标识：
                                                    // onActivated 经 index 反查 availableModes
                                                    // 原数组——协议语义与显示层解耦。
                                                    model: (flightControl.availableModes || []).map(
                                                               function(m) { return root.modeCn(m) })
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
                                                    onActivated: root.requestControl(
                                                                     "mode",
                                                                     flightControl.availableModes[currentIndex])
                                                }
                                            }

                                            // 常用模式快钮（P1 2026-11-04）：AUTO / LOITER / RTL
                                            // 一键直达确认链路（仍走 requestControl("mode") 的
                                            // 同一门禁与确认框，不绕过）。当前模式高亮，
                                            // 省去从下拉框里逐项翻找；下拉框保留给其余模式。
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: Theme.spacePill
                                                Text {
                                                    text: "常用模式"
                                                    font.pixelSize: Theme.fontCaption
                                                    color: Theme.textSecondary
                                                }
                                                Repeater {
                                                    model: ["AUTO", "LOITER", "RTL"]
                                                    delegate: ActionButton {
                                                        text: modelData
                                                        implicitHeight: root.touchMode ? 44 : 28
                                                        font.pixelSize: Theme.fontCaption
                                                        Layout.fillWidth: true
                                                        enabled: root.controlActionEnabled("mode")
                                                        readonly property bool isCurrent:
                                                            root.vehicle
                                                            ? root.vehicle.flightMode === modelData
                                                            : false
                                                        baseColor: isCurrent ? root.accentColor : Theme.border
                                                        pressedColor: isCurrent
                                                                      ? Theme.accentBright
                                                                      : Theme.surfacePressed
                                                        Accessible.name: "切换到 " + modelData + " 模式"
                                                        onClicked: root.requestControl("mode", modelData)
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // 三个错位按钮已迁出（P-distill，评审 IA 归位）：
                                    // 编辑航线 → 航线页（任务编辑语义归属）；切换卫星 /
                                    // 互换内容 → 地图右上工具列（地图操作归属）。
                                    // 控制页只剩飞控命令与状态，不再混入业务外操作。
                                }
                            }

                            // ---- 参数页已迁（2026-10-23）----
                            // 飞控参数的读取/过滤/写入整块迁入系统设置页
                            //（ParamPanel.qml，用户要求：飞控所有参数管理归
                            // "系统设置"）。协议层 ParameterControl 不动。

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
                            spacing: Theme.spaceLG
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
                                spacing: Theme.spaceMD
                                Item { Layout.fillWidth: true }
                                ActionButton {
                                    text: "取消"
                                    implicitHeight: 30
                                    Layout.preferredWidth: 88
                                    font.pixelSize: Theme.fontBody
                                    baseColor: Theme.border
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
            aliasFor: root.fleetAlias
            vehicleFor: function(sysid) { return vehicleRegistry.qmlVehicle(sysid) }
            showVoltage: appSettings.fleetShowVoltage
            showAlt: appSettings.fleetShowAlt
            showHome: appSettings.fleetShowHome
            showRadio: appSettings.fleetShowRadio
            onSwitchRequested: root.switchToFleetVehicle(sysid)
            onCopyRouteRequested: root.copyRouteToFleetVehicle(sysid)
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

        // ============ 手势层：捏合 + 平移 / 缩放 / 单击取点 ============
        // 声明顺序很关键：手势层必须在旋转层与标记层之前（z 序更低），
        // 否则它会盖住标记，航点根本点不中 —— 原来就是反的，标记形同装饰。
        // PinchArea 包住 MouseArea：双指捏合/平移/拧转归 PinchArea，
        // 单指与鼠标事件穿透给 MouseArea（QGC 手势语义）。
        PinchArea {
            id: mapPinch
            anchors.fill: parent
            // 捏合缩放走整数步进（瓦片引擎按整数 zoom 铺网格）：累积 log2
            // 步差，跨过 0.8 档走一次锚定缩放 —— 0.8 是"跟手"与"抖动"折中。
            property real zoomAccum: 0
            onPinchStarted: {
                zoomAccum = 0
                // 双指上手 = 进入手势浏览，退出跟随（同拖图语义）
                if (root.followVehicle) root.followVehicle = false
            }
            onPinchUpdated: {
                // 1) 双指平移：屏幕向量按 mapRotation 反旋转回地图空间
                var pdx = pinch.center.x - pinch.previousCenter.x
                var pdy = pinch.center.y - pinch.previousCenter.y
                if (pdx !== 0 || pdy !== 0) {
                    if (root.followVehicle) root.followVehicle = false
                    var pth = root.mapRotation * Math.PI / 180.0
                    var pc = Math.cos(pth), ps = Math.sin(pth)
                    var pmdx = pdx * pc + pdy * ps
                    var pmdy = -pdx * ps + pdy * pc
                    mapCenterLon = pixelXToLng(lngToPixelX(mapCenterLon, mapZoom) - pmdx, mapZoom)
                    mapCenterLat = pixelYToLat(latToPixelY(mapCenterLat, mapZoom) - pmdy, mapZoom)
                }
                // 2) 拧转旋转：手动拧图退出"跟随机头"（互斥语义同拖图退出跟随）
                var dRot = pinch.rotation - pinch.previousRotation
                if (Math.abs(dRot) > 0.05) {
                    if (root.mapLockHeading) root.mapLockHeading = false
                    root.mapRotation = root.normAngle(root.mapRotation + dRot)
                }
                // 3) 捏合缩放：锚定双指中点，整数步进
                if (pinch.previousScale > 0)
                    zoomAccum += Math.log2(pinch.scale / pinch.previousScale)
                if (Math.abs(zoomAccum) >= 0.8) {
                    var step = zoomAccum > 0 ? 1 : -1
                    zoomAccum -= step
                    root.zoomAtScreenPoint(root.mapZoom + step,
                                           pinch.center.x, pinch.center.y)
                }
            }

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
                // 单击延时派发（双击缩放与单击取点区分，QGC 同款）：单击
                // 松手先挂起 260ms，双击到达则取消 —— 否则双击缩放会连出
                // 两个航点。取点有 260ms 延迟，远低于可感知操作阈值。
                property point pendingClick: Qt.point(0, 0)
                Timer {
                    id: mapClickTimer
                    interval: 260
                    repeat: false
                    onTriggered: {
                        if (root.measureMode) {
                            // 测距取点必须落 WGS84（与航线模型同一基准语义）
                            var mw = root.containerToWgsPoint(mapInput.pendingClick.x,
                                                             mapInput.pendingClick.y)
                            root.addMeasurePointAt(mw[0], mw[1])
                        } else if (root.waypointEditMode) {
                            // 取点必须落 WGS84：missionModel 要上传给飞控
                            var aw = root.containerToWgsPoint(mapInput.pendingClick.x,
                                                             mapInput.pendingClick.y)
                            root.addWaypointAt(aw[0], aw[1])
                        } else if (root.targetPointMode) {
                            // 目标点（2026-11-12）：同样落 WGS84，设为瞄准点
                            // 后退出模式并弹分配对话框（一次性动作）
                            var tw = root.containerToWgsPoint(mapInput.pendingClick.x,
                                                             mapInput.pendingClick.y)
                            root.setTargetPoint(tw[0], tw[1])
                        } else
                            root.selectedWaypoint = -1    // 空白处单击 = 取消选中
                    }
                }

                onPressed: {
                    pressX = mouse.x; pressY = mouse.y
                    dragMoved = false
                    dragStartCenterLon = mapCenterLon
                    dragStartCenterLat = mapCenterLat
                    // 侦察区域框选（2026-11-12）：按下即记录起点，拖拽期间
                    // 不进平移分支（矩形与地图移动同时发生会画歪）
                    if (root.reconAreaMode) {
                        var rs = root.containerToWgsPoint(mouse.x, mouse.y)
                        root.reconDragStartLat = rs[0]
                        root.reconDragStartLon = rs[1]
                        root.reconDragEndLat = rs[0]
                        root.reconDragEndLon = rs[1]
                        root.reconSelecting = true
                        root.reconPreviewRev++
                    }
                }
                onPositionChanged: {
                    // 容器像素 → 真实坐标（WGS84）：坐标读数与后续取点都必须是
                    // 真实基准，不能把瓦片空间的经纬度露给业务层
                    var cw = root.containerToWgsPoint(mouse.x, mouse.y)
                    cursorLat = cw[0]
                    cursorLon = cw[1]
                    if (root.reconSelecting) {
                        root.reconDragEndLat = cw[0]
                        root.reconDragEndLon = cw[1]
                        root.reconPreviewRev++
                        return
                    }
                    if (!pressed) return
                    if (!dragMoved && (Math.abs(mouse.x - pressX) > clickSlop
                                    || Math.abs(mouse.y - pressY) > clickSlop)) {
                        dragMoved = true
                        // 手动拖图 = 用户要自由浏览，立即退出跟随（按钮态同步回落）
                        if (root.followVehicle) root.followVehicle = false
                    }
                    if (!dragMoved) return
                    // 平移向量按 mapRotation 反旋转回地图空间：旋转态下拖图
                    // 依然"1:1 跟手"（屏幕位移 = 地图位移的刚体旋转）
                    var dth = root.mapRotation * Math.PI / 180.0
                    var dc = Math.cos(dth), ds = Math.sin(dth)
                    var mdx = (mouse.x - pressX) * dc + (mouse.y - pressY) * ds
                    var mdy = -(mouse.x - pressX) * ds + (mouse.y - pressY) * dc
                    mapCenterLon = pixelXToLng(lngToPixelX(dragStartCenterLon, mapZoom) - mdx, mapZoom)
                    mapCenterLat = pixelYToLat(latToPixelY(dragStartCenterLat, mapZoom) - mdy, mapZoom)
                }
                onReleased: {
                    // 侦察区域：松手即确认矩形并弹参数对话框（不进入单击取点）
                    if (root.reconSelecting) {
                        root.finishReconSelection()
                        return
                    }
                    if (dragMoved) return
                    pendingClick = Qt.point(mouse.x, mouse.y)
                    mapClickTimer.restart()
                }
                onDoubleClicked: {
                    mapClickTimer.stop()   // 双击到达，取消挂起的单击取点
                    root.zoomAtScreenPoint(mapZoom + 1, mouse.x, mouse.y)
                }
                onWheel: {
                    // 注意：onWheel 的作用域里没有 `mouse`，形参是 `wheel`。
                    // 原代码写 mouse.x / mouse.y 是未定义引用，导致「以光标为锚点缩放」
                    // 从未真正生效（缩放锚点落在 undefined）。这类错误只在用户滚动滚轮时
                    // 才报出来，静态检查看不见。
                    var delta = wheel.angleDelta.y > 0 ? 1 : -1
                    root.zoomAtScreenPoint(mapZoom + delta, wheel.x, wheel.y)
                    var aw = root.containerToWgsPoint(wheel.x, wheel.y)
                    cursorLat = aw[0]; cursorLon = aw[1]
                }
            }
        }

        // ============ 旋转层（瓦片 + 航线画布，QGC 式地图旋转）============
        // 瓦片层与航线画布整体挂在 mapRotation 下（绕中心刚体旋转）；标记层
        // 不进来——标记 x/y 由 mapPoint 内嵌旋转矩阵直接算屏幕坐标，避免
        // 大批量 Item 变换。容器边长取视口对角线 + 余量：任何旋转角下四角
        // 都被瓦片覆盖；超出视口的瓦片由 delegate 的 inView 门控不请求。
        Item {
            id: mapRotator
            x: (mapContainer.width - width) / 2
            y: (mapContainer.height - height) / 2
            width: Math.ceil(Math.sqrt(mapContainer.width * mapContainer.width
                                       + mapContainer.height * mapContainer.height)) + 64
            height: width
            rotation: root.mapRotation
            transformOrigin: Item.Center
            // 回正动画只用于"指北复位"（状态切换 ≤240ms 预算）；跟随机头时
            // 航向 5Hz 连续小幅更新，动画反而滞后遥测 —— 按模式关断。
            Behavior on rotation {
                enabled: !root.mapLockHeading && !Theme.reduceMotion
                NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
            }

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
                    // 世界之外的行（极区之外）不请求：置空 source，而不是只改 visible ——
                    // 不可见的 Image 仍会发起请求并污染 QQuickPixmapCache。
                    // 这同时修掉了原来 realTy 被钳制导致顶行瓦片重复平铺的问题。
                    readonly property bool inWorld: ty >= 0 && ty < tileLayer.maxN
                    // 旋转层覆盖门控：瓦片中心偏移经 mapRotation 正旋转得屏幕
                    // 偏移，落在视口外（含 1 块余量）的瓦片不请求 —— 旋转层
                    // 尺寸是视口对角线，无门控时请求量约为视口的 2.3 倍。
                    readonly property real _ox: tx * tileSize - tileLayer.cxPx + tileSize / 2
                    readonly property real _oy: ty * tileSize - tileLayer.cyPx + tileSize / 2
                    readonly property bool inView: {
                        var vth = root.mapRotation * Math.PI / 180.0
                        var vc = Math.cos(vth), vs = Math.sin(vth)
                        var vsx = _ox * vc - _oy * vs
                        var vsy = _ox * vs + _oy * vc
                        return Math.abs(vsx) < mapContainer.width / 2 + tileSize
                            && Math.abs(vsy) < mapContainer.height / 2 + tileSize
                    }
                    // 加载失败重试（F-修复）：Image onError 后不会自动重发，
                    // 未缓存瓦片的瞬时网络故障会一直空白到 delegate 重建。
                    // 重试 = 置空 source 再还原（强制重新请求），最多 2 次。
                    // 2026-11-10 修：重试必须走声明绑定 —— 原实现直接给
                    // img.source 赋值，命令式赋值会永久打断 source 绑定，
                    // 某图源整屏失败后切回别的源，delegate 不再跟随 tileUrl
                    // （地图空白、失败角标停在旧值）。retrying 参与 source
                    // 绑定：true → 置空丢掉错误态，false → 重新求值发请求。
                    property int retryCount: 0
                    property bool retrying: false
                    // 同一瓦片多次重试只计一次失败：角标文案是"块瓦片"，
                    // 不能按请求次数虚增
                    property bool failCounted: false
                    onTileUrlChanged: {
                        retryCount = 0
                        failCounted = false
                    }
                    // URL 经 tileSourceUrl（多底图源单一真相，2026-11-05）：
                    // 高德路网/卫星 GCJ-02、Google/Bing WGS84，瓦片坐标已在各自基准空间。
                    readonly property string tileUrl: root.tileSourceUrl(realTx, ty, mapZoom)

                    width: tileSize; height: tileSize
                    x: tx * tileSize - tileLayer.cxPx + tileLayer.width  / 2
                    y: ty * tileSize - tileLayer.cyPx + tileLayer.height / 2

                    // URL 里绝不能含 cache-buster，否则会直接废掉 QQuickPixmapCache 的复用
                    source: (!inWorld || !inView || retrying) ? "" : tileUrl

                    asynchronous: true
                    cache: true
                    smooth: false
                    fillMode: Image.Stretch

                    onStatusChanged: {
                        if (status === Image.Error) {
                            if (!failCounted) {
                                failCounted = true
                                root.tileFailCount++
                            }
                            if (retryCount < 2) {
                                retryCount++
                                retryTimer.interval = 800 * retryCount
                                retryTimer.restart()
                            }
                        } else if (status === Image.Ready) {
                            retryCount = 0
                            failCounted = false
                        }
                    }
                    Timer {
                        id: retryTimer
                        repeat: false
                        onTriggered: {
                            img.retrying = true
                            retryRestoreTimer.restart()
                        }
                    }
                    // 置空只是一瞬间：下一拍放开，绑定重新求值 tileUrl 发请求
                    Timer {
                        id: retryRestoreTimer
                        interval: 60
                        repeat: false
                        onTriggered: img.retrying = false
                    }
                }
            }
        }

        // ============ 航线（画在标记之下；挂在旋转层内）============
        // 画布坐标系是"未旋转的地图空间"（mapPointUnrotated），旋转由容器
        // mapRotator 的 rotation 变换承担 —— 画布内容不得再叠一次旋转。
        Canvas {
            id: lineCanvas
            anchors.fill: parent
            // 航线/轨迹斜线抗锯齿（Canvas 默认关闭）：30fps 封顶下 CPU 成本
            // 可控；不开时 2px 内线在斜段呈明显阶梯（卫星影像上尤其扎眼）
            antialiasing: true

            property int _trigger: 0
            Connections {
                target: root
                // 隐式语法（Qt 5.12；function 语法 5.15 才支持）
                onMapCenterLatChanged:    lineCanvas._trigger++
                onMapCenterLonChanged:    lineCanvas._trigger++
                onMapZoomChanged:         lineCanvas._trigger++
                onMissionRevisionChanged: lineCanvas._trigger++
                // 飞控任务线/他机航线（2026-10-31 双线 + 多机同屏）。
                // handler 必须写 onFcRouteRevChanged 形式（去下划线、首字母
                // 大写）——"on_ 下划线保留 + 后续大写"的拼写在 Qt 5.12 加载
                // 即失败（qmlscene 实证 non-existent property，命名归一化对
                // 下划线开头属性不稳定，见 AGENTS 第 6 节）
                onFcRouteRevChanged:     lineCanvas._trigger++
                onOtherRoutesRevChanged: lineCanvas._trigger++
                // 他机飞控任务快照（2026-11-06）：轮询回来一批就重绘一次
                onOtherFcRevChanged:     lineCanvas._trigger++
                // 测距工具（QGC 式）：加点/清点经 measureRev 驱动重绘
                onMeasureRevChanged:     lineCanvas._trigger++
                // 侦察区域（2026-11-12）：拖拽框/预览航线重生成驱动重绘
                onReconPreviewRevChanged: lineCanvas._trigger++
                // 切机沿（评审中-1）：轨迹画的是当前机 flightTrail，切机后
                // 若新机 trail 为空且不再变化，旧机轨迹会无限期残留并被误读
                // 为当前机轨迹——切机必须触发一次重绘清场
                onVehicleChanged:         lineCanvas._trigger++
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

            // 他机轨迹低频刷新（2026-11-05 机群多机同屏）：Connections 只能挂
            // 静态 target，而"在场他机"是动态集合 —— 每台机的 trailChanged
            // 无法逐个绑定。用 1Hz Timer 兜底重绘：轨迹是历史事实，1 秒延迟
            // 无感知；running 由 otherTrailActive 门控，无他机时零开销。
            Timer {
                id: otherTrailTimer
                interval: 1000
                repeat: true
                running: root.otherTrailActive
                onTriggered: lineCanvas._trigger++
            }

            onPaint: {
                var ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)

                // ---- 他机飞行轨迹（机群多机同屏，2026-11-05）----
                // 机群里每台在线机各画自己的历史轨迹：识别色实线（与机标、
                // 机群列表同源），比当前机轨迹细一档、压在其下 —— 当前机是
                // 主角，他机是背景事实。单层纯色靠线宽分主次：他机 2px vs
                // 当前机 3px（2026-11-11 用户决策：航线/轨迹全线去黑边去
                // 虚线，颜色即身份）。离线机不画（与"他机航线只画在线机"
                // 同一判据：离线机的陈旧轨迹会被误读成"它还在那儿飞"）。
                // 数据每机独立（VehicleState.flightTrail，600 点环形上限）。
                for (var oi = 0; oi < droneModel.count; ++oi) {
                    var om = droneModel.get(oi)
                    var osys = Number(om.sysid)
                    if (!om.online || osys === 0 || osys === root.activeDroneSysid)
                        continue
                    var ov = vehicleRegistry.qmlVehicle(osys)
                    if (!ov) continue
                    var otrail = ov.flightTrail
                    if (!otrail || otrail.length < 2) continue
                    var opts = []
                    for (var ot = 0; ot < otrail.length; ++ot) {
                        var otp = otrail[ot]
                        opts.push(root.mapPointUnrotated(otp.lat, otp.lon))
                    }
                    // 末端补一点连到该机实时位置（同当前机轨迹的断点衔接）
                    if (ov.positionValid)
                        opts.push(root.mapPointUnrotated(ov.lat, ov.lon))
                    ctx.lineJoin = "round"
                    ctx.lineCap = "round"
                    ctx.beginPath()
                    for (var op = 0; op < opts.length; ++op) {
                        if (op === 0) ctx.moveTo(opts[op][0], opts[op][1])
                        else ctx.lineTo(opts[op][0], opts[op][1])
                    }
                    ctx.strokeStyle = Theme.droneColor(osys)
                    ctx.lineWidth = 2
                    ctx.stroke()
                }

                // ---- 飞行轨迹（末端衔接机位，2026-10-29 完善）----
                // 先画轨迹再画航线：航线是"计划"，视觉层级在已飞事实之上。
                // 橙色单层 3px（2026-11-11 用户决策：双层描边退役——双层
                // 当初为压卫星影像可读性引入，实测单层 3px 圆角圆帽在卫星
                // 底图上同样清晰，且多线同屏时无黑边更简洁，颜色即身份）。
                // 末端补一点连到当前机实时位置：最后一个 trail 采样点与
                // 当前位之间隔着一个采样周期（~250ms）的位移，不补则飞行中
                // 轨迹总"断"在机标后方一截。
                var trail = (root.vehicle && root.vehicle.flightTrail)
                            ? root.vehicle.flightTrail : []
                var trailPts = []
                for (var t = 0; t < trail.length; ++t) {
                    var tp = trail[t]
                    // WGS84 → 瓦片基准 → 画布像素（mapPointUnrotated 一步到位；
                    // 画布在旋转层内，禁止用带旋转的 mapPoint 双重旋转）
                    var tpp = root.mapPointUnrotated(tp.lat, tp.lon)
                    trailPts.push(tpp)
                }
                if (root.vehicle && root.vehicle.positionValid) {
                    trailPts.push(root.mapPointUnrotated(root.vehicle.lat, root.vehicle.lon))
                }
                if (trailPts.length > 1) {
                    ctx.lineJoin = "round"
                    ctx.lineCap = "round"
                    ctx.beginPath()
                    for (var p = 0; p < trailPts.length; ++p) {
                        if (p === 0) ctx.moveTo(trailPts[p][0], trailPts[p][1])
                        else ctx.lineTo(trailPts[p][0], trailPts[p][1])
                    }
                    ctx.strokeStyle = Theme.trackOrange
                    ctx.lineWidth = 3
                    ctx.stroke()
                }

                // ---- 规划航线（单层纯色）----
                // 2026-11-11 用户决策：双层描边（2026-10-27 选型）退役——
                // 航线/轨迹全线单层纯色，颜色即身份（当前机蓝 3px、绿线
                // 3px、他机识别色 2px），去黑边去虚线保持多线同屏简洁。

                // ---- 其他在线机草稿航线（识别色实线，只读快照）----
                // 每架机一条：颜色 = 该机识别色（与机标同源）。数据是他机
                // 草稿文件快照（不碰飞控），画在当前机两线之下、轨迹之上。
                // 已有飞控任务快照的机跳过本层：真实任务（下面实线）优先，
                // 同机不会同时画两条线（去重即"草稿 vs 飞控"的区分——
                // 每机最多一条线，虚线/实线线型区分随之退役）。
                if (root._otherRoutes.length > 0) {
                    for (var r = 0; r < root._otherRoutes.length; ++r) {
                        var route = root._otherRoutes[r]
                        if (root.fcRouteFor(route.sysid) !== null) continue
                        var rpts = route.points
                        if (rpts.length < 2) continue
                        ctx.lineJoin = "round"
                        ctx.lineCap = "round"
                        ctx.beginPath()
                        for (var rp = 0; rp < rpts.length; ++rp) {
                            // 文件里是 [lon, lat]（WGS84）→ mapPointUnrotated(point.lat, point.lon)
                            var rpp = root.mapPointUnrotated(rpts[rp][1], rpts[rp][0])
                            if (rp === 0) ctx.moveTo(rpp[0], rpp[1])
                            else ctx.lineTo(rpp[0], rpp[1])
                        }
                        ctx.strokeStyle = Theme.droneColor(route.sysid)
                        ctx.lineWidth = 2
                        ctx.stroke()
                    }
                }

                // ---- 其他在线机的飞控任务（识别色实线，2026-11-06）----
                // 数据是 MISSION_REQUEST_LIST 轮询读回的**真实任务**，不是本地
                // 草稿。与草稿线同识别色——草稿层在上方已跳过（每机最多一
                // 条线，颜色即身份，2026-11-11 单层纯色决策）。
                if (root._otherFcRoutes.length > 0) {
                    for (var fr = 0; fr < root._otherFcRoutes.length; ++fr) {
                        var froute = root._otherFcRoutes[fr]
                        // 当前机的任务线由 _fcRoute（绿 3px）承担：缓存里
                        // 也留着它的条目（全局底账，切机恢复用），此处跳过
                        // 避免同机双线（2026-11-13）。
                        if (froute.sysid === root.activeDroneSysid) continue
                        var fpts = froute.points
                        if (fpts.length < 2) continue
                        ctx.lineJoin = "round"
                        ctx.lineCap = "round"
                        ctx.beginPath()
                        for (var fp = 0; fp < fpts.length; ++fp) {
                            var fpp = root.mapPointUnrotated(fpts[fp][1], fpts[fp][0])
                            if (fp === 0) ctx.moveTo(fpp[0], fpp[1])
                            else ctx.lineTo(fpp[0], fpp[1])
                        }
                        ctx.strokeStyle = Theme.droneColor(froute.sysid)
                        ctx.lineWidth = 2
                        ctx.stroke()
                    }
                }

                // ---- 飞控任务线（绿实线 = 上次上传/下载时刻的飞控实况）----
                // 画在草稿线之下：两线重合时只见草稿蓝线（= 一致），草稿
                // 再编辑后蓝线移走，绿线原位露出 = "未上传的修改"一目了然。
                if (root._fcRoute.length > 1) {
                    ctx.lineJoin = "round"
                    ctx.lineCap = "round"
                    ctx.beginPath()
                    for (var f = 0; f < root._fcRoute.length; ++f) {
                        var fw = root._fcRoute[f]
                        var fpp = root.mapPointUnrotated(fw.lat, fw.lon)
                        if (f === 0) ctx.moveTo(fpp[0], fpp[1])
                        else ctx.lineTo(fpp[0], fpp[1])
                    }
                    ctx.strokeStyle = Theme.success
                    ctx.lineWidth = 3
                    ctx.stroke()
                }

                // ---- 侦察区域框 + 覆盖航线预览（2026-11-12）----
                // 矩形用琥珀虚线（分析叠加语义，与测距同色系）；预览航线
                // 用琥珀实线 2px，与任务蓝线区分——它是"待分配方案"，
                // 不是当前机任务。画在测距与任务线之前，压在任何航线下。
                if (root.reconSelecting || root.reconAreaValid) {
                    var rc = root.reconRectCorners()
                    var rp1 = root.mapPointUnrotated(rc[0], rc[1])
                    var rp2 = root.mapPointUnrotated(rc[2], rc[3])
                    // 框选虚线用 [10,6]（与测距 [8,5] 不同、也避开航线
                    // 虚线退役的反断言锚 [6,4]——区域框是"选择框"语义）
                    ctx.setLineDash([10, 6])
                    ctx.strokeStyle = Theme.warning
                    ctx.lineWidth = 2
                    ctx.strokeRect(Math.min(rp1[0], rp2[0]),
                                   Math.min(rp1[1], rp2[1]),
                                   Math.abs(rp2[0] - rp1[0]),
                                   Math.abs(rp2[1] - rp1[1]))
                    ctx.setLineDash([])
                }
                if (root.reconPreviewRoute.length > 1) {
                    var rpv = root.reconPreviewRev   // 显式依赖（JS 数组不建绑定）
                    ctx.lineJoin = "round"
                    ctx.lineCap = "round"
                    ctx.beginPath()
                    for (var ri = 0; ri < root.reconPreviewRoute.length; ++ri) {
                        var rw0 = root.reconPreviewRoute[ri]
                        var rpp = root.mapPointUnrotated(rw0.lat, rw0.lon)
                        if (ri === 0) ctx.moveTo(rpp[0], rpp[1])
                        else ctx.lineTo(rpp[0], rpp[1])
                    }
                    ctx.strokeStyle = Theme.warning
                    ctx.lineWidth = 2
                    ctx.stroke()
                }

                // ---- 测距工具（QGC 式，画在任务线之前、早退之上）----
                // 琥珀虚线 + 白描边顶点 + 段标注（距离 + 真北方位角）。
                // 虚线 = "分析叠加，不是任务线"（2026-11-11 航线全线实线化
                // 后，虚线是测距独有语义）。标注白字加暗晕，压任意底图可读。
                // 必须在 mission 早退之前：无任务（count<2）时测距线照画。
                var mrev = root.measureRev
                if (root.measurePoints.length > 0) {
                    ctx.lineJoin = "round"
                    ctx.lineCap = "round"
                    ctx.setLineDash([8, 5])
                    ctx.beginPath()
                    var mpts = []
                    for (var mi = 0; mi < root.measurePoints.length; ++mi) {
                        var mp0 = root.measurePoints[mi]
                        var mpx = root.mapPointUnrotated(mp0.lat, mp0.lon)
                        mpts.push(mpx)
                        if (mi === 0) ctx.moveTo(mpx[0], mpx[1]); else ctx.lineTo(mpx[0], mpx[1])
                    }
                    ctx.strokeStyle = Theme.mapRouteEdge
                    ctx.lineWidth = 5
                    ctx.stroke()
                    ctx.strokeStyle = Theme.warning
                    ctx.lineWidth = 2
                    ctx.stroke()
                    ctx.setLineDash([])
                    for (var vi = 0; vi < mpts.length; ++vi) {
                        ctx.beginPath()
                        ctx.arc(mpts[vi][0], mpts[vi][1], 4, 0, 2 * Math.PI)
                        ctx.fillStyle = Theme.warning
                        ctx.fill()
                        ctx.lineWidth = 2
                        ctx.strokeStyle = Theme.markerWhite
                        ctx.stroke()
                    }
                    ctx.font = "bold " + Theme.fontLabel + "px " + Theme.fontFamilyMono
                    ctx.textAlign = "center"
                    for (var si = 1; si < mpts.length; ++si) {
                        var ma = root.measurePoints[si - 1]
                        var mb = root.measurePoints[si]
                        var segBear = Math.round(root.bearingDeg(ma.lat, ma.lon, mb.lat, mb.lon))
                        var label = root.fmtDistance(
                                        root.distanceM(ma.lat, ma.lon, mb.lat, mb.lon))
                                    + " " + ("00" + segBear).slice(-3) + "°"
                        var lx = (mpts[si - 1][0] + mpts[si][0]) / 2
                        var ly = (mpts[si - 1][1] + mpts[si][1]) / 2 - 10
                        ctx.lineWidth = 3
                        ctx.strokeStyle = "#CC000000"
                        ctx.strokeText(label, lx, ly)
                        ctx.fillStyle = Theme.overlayText
                        ctx.fillText(label, lx, ly)
                    }
                }

                if (missionModel.count < 2) return
                ctx.lineJoin = "round"
                ctx.lineCap = "round"
                ctx.beginPath()
                for (var i = 0; i < missionModel.count; ++i) {
                    var m = missionModel.get(i)
                    var mp = root.mapPointUnrotated(m.lat, m.lon)
                    if (i === 0) ctx.moveTo(mp[0], mp[1]); else ctx.lineTo(mp[0], mp[1])
                }
                ctx.strokeStyle = Theme.mapRoute
                ctx.lineWidth = 3
                ctx.stroke()
            }
        }
        }   // mapRotator 闭合（旋转层：tileLayer + lineCanvas）

        // ============ 航点标记（最上层，可点选 / 可拖动）============
        Repeater {
            model: missionModel
            delegate: Item {
                id: wpItem
                // -width/2 让标记的"中心"落在经纬度对应的像素点上。
                // 拖拽换算依赖这一点（cursor 容器坐标 = wpItem.x + mouse.x，
                // 且该点即标记中心），两边必须一致，否则拖起来会漂。
                // 坐标是 WGS84，投影时经 mapX/mapY 转换到瓦片空间（GCJ-02）
                x: root.mapX(model.lat, model.lon) - width / 2
                y: root.mapY(model.lat, model.lon) - height / 2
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
                    border.color: Theme.markerWhite
                }
                // 序号：MAVLink 的 seq 是任务项标识，必须能和上传的航线对上号
                Text {
                    anchors.centerIn: parent
                    text: model.seq
                    font.pixelSize: Theme.fontMapPin
                    font.bold: true
                    color: Theme.markerWhite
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
                        if (!moved
                                && (Math.abs(mouse.x - pressX) > 2
                                    || Math.abs(mouse.y - pressY) > 2)) {
                            moved = true
                            // 一次拖拽只记一个快照（首次越阈、模型尚未改写前）
                            root.pushMissionUndo()
                        }
                        if (!moved) return
                        // 把光标位置换算成经纬度写回模型，而**不是**直接改标记的 x/y。
                        // 直接改 x/y 会破坏"标记位置 ← 模型"的绑定，之后再平移地图，
                        // 这个标记就原地不动了 —— 这类 bug 要等下次平移才暴露，很难查。
                        // 模型存 WGS84：容器像素先反解瓦片空间再回 WGS84
                        var dw = root.containerToWgsPoint(wpItem.x + mouse.x,
                                                          wpItem.y + mouse.y)
                        missionModel.setProperty(index, "lon", dw[1])
                        missionModel.setProperty(index, "lat", dw[0])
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

            x: root.mapX(root.homeLat, root.homeLon) - width / 2
            y: root.mapY(root.homeLat, root.homeLon) - height / 2

            Rectangle {
                anchors.centerIn: parent
                width: 16; height: 16
                radius: 8
                color: Theme.success
                border.width: 2
                border.color: Theme.markerWhite
            }
            Text {
                anchors.centerIn: parent
                text: "H"
                font.pixelSize: Theme.fontMapPin
                font.bold: true
                color: Theme.markerWhite
            }
        }

        // ============ 目标点标记（2026-11-12 侦察/目标点分配）============
        // 地图点选的目标（WGS84）：琥珀十字环 + "目标"标签。z 取 16：
        // Home(15) 之上、他机(18)/当前机(20) 之下，不遮挡飞机标记。
        Item {
            id: targetMarker
            visible: root.targetPointSet
            width: 34; height: 34
            z: 16

            x: root.mapX(root.targetLat, root.targetLon) - width / 2
            y: root.mapY(root.targetLat, root.targetLon) - height / 2

            Rectangle {
                anchors.centerIn: parent
                width: 20; height: 20
                radius: 10
                color: "transparent"
                border.width: 2
                border.color: Theme.warning
            }
            Rectangle {
                anchors.centerIn: parent
                width: 2; height: 30
                color: Theme.warning
            }
            Rectangle {
                anchors.centerIn: parent
                width: 30; height: 2
                color: Theme.warning
            }
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.bottom
                anchors.topMargin: 2
                width: targetLabel.width + 8
                height: targetLabel.height + 4
                color: Theme.overlay
                radius: 4
                Text {
                    id: targetLabel
                    anchors.centerIn: parent
                    text: "目标"
                    font.pixelSize: Theme.fontCaption
                    color: Theme.warning
                }
            }
            Accessible.role: Accessible.Graphic
            Accessible.name: "目标点 " + root.targetLat.toFixed(6) + ", "
                             + root.targetLon.toFixed(6)
        }

        // ============ 其他在线飞机标记（多机同屏，单击切换监控对象）============
        // 数据链：droneModel（机队单一事实：sysid/armed/online 角色）×
        // vehicleRegistry.vehicle(sysid)（每机位置/航向/位置有效性）。
        // 当前机由下方 vehicleMarker 承担，本层只画非当前机——切换后两
        // 标记显隐互换，标记体系统一。z 取 18：Home(15) 之上、当前机(20)
        // 之下。心跳有效但位置无效时不画标记（真实状态优先：不伪装位置）。
        Repeater {
            model: droneModel

            delegate: Item {
                id: otherVehicleMarker
                // vehicle() 是 Q_INVOKABLE 调用，绑定不依赖其内部状态——
                // 显式读一次 vehicleCount，让上/下线（vehiclesChanged）驱动
                // 重取对象；之后位置/航向随 _v 自身 NOTIFY 走。
                // _v 可能在飞机掉线（对象回收）与 delegate 销毁的竞态窗口
                // 变 null/undefined——所有消费都经 _posOk 的 Boolean 归一，
                // 禁止裸读 _v.* 让 undefined 污染绑定（冒烟实测的
                // "Unable to assign [undefined] to bool" 即此）。
                readonly property var _v: {
                    var regCount = vehicleRegistry.vehicleCount
                    return vehicleRegistry.qmlVehicle(model.sysid)
                }
                readonly property bool _posOk: Boolean(_v && _v.positionValid)
                readonly property bool _isCurrent:
                    model.sysid === root.activeDroneSysid
                visible: !_isCurrent && model.online && _posOk
                width: 40; height: 40
                z: 18

                x: _posOk ? (root.mapX(_v.lat, _v.lon) - width / 2) : 0
                y: _posOk ? (root.mapY(_v.lat, _v.lon) - height / 2) : 0

                // 小号机形：与 vehicleMarker 同款 VehicleIcon 整体缩放
                // 0.75（22px 档实测像"火苗"——剪影细节在 <26px 下不可读，
                // 30px 起双翼可辨）。均匀缩放与旋转可交换，无 clip 不踩
                // 裁剪旋转禁忌。识别色按 sysid 固定映射，与机群列表/详情
                // 页三处同源。
                Item {
                    anchors.centerIn: parent
                    width: 40; height: 40
                    scale: 0.75
                    // 机头朝向 = 航向 + 地图旋转（旋转层转走 mapRotation 后，
                    // 屏幕上机头仍指真实航向；0°=正北惯例不变）
                    rotation: _posOk ? _v.heading + root.mapRotation : 0

                    VehicleIcon {
                        anchors.fill: parent
                        fillColor: Theme.droneColor(model.sysid)
                        strokeColor: Theme.markerWhite
                    }
                }

                // 标签 chip：与 vehicleLabel 同款暗玻璃（压影像固定组）
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.top: parent.bottom
                    anchors.topMargin: -4
                    width: otherVehicleLabel.implicitWidth + 10
                    height: otherVehicleLabel.implicitHeight + 4
                    radius: 3
                    color: Theme.overlayDark
                    border.width: 1
                    border.color: Theme.markerWhite

                    Text {
                        id: otherVehicleLabel
                        anchors.centerIn: parent
                        text: root.fleetAliasOr(model.sysid)
                        color: Theme.markerWhite
                        font.pixelSize: Theme.fontCaption
                        font.bold: true
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    // 单击直接切换（2026-10-27 用户选型）：与机群面板同一
                    // switchToFleetVehicle 链路——切监控对象 + 按需重连该机
                    // 记忆视频。小热区不拦地图拖拽（40×40 仅机标局部）。
                    // 拖动判定（评审中-2）：在机标上起手平移地图，松手不算
                    // 点击——否则拖图即误切机（阈值与航点 wpMouse 同款 2px）
                    property bool moved: false
                    property real pressX: 0
                    property real pressY: 0

                    onPressed: {
                        pressX = mouse.x; pressY = mouse.y
                        moved = false
                    }
                    onPositionChanged: {
                        if (pressed && (Math.abs(mouse.x - pressX) > 2
                                        || Math.abs(mouse.y - pressY) > 2))
                            moved = true
                    }
                    onClicked: if (!moved) root.switchToFleetVehicle(model.sysid)
                }

                Accessible.role: Accessible.Graphic
                Accessible.name: root.fleetAliasOr(model.sysid) + "，点击切换监控"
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

            x: root.mapX(root.vehicle ? root.vehicle.lat : 0,
                         root.vehicle ? root.vehicle.lon : 0) - width / 2
            y: root.mapY(root.vehicle ? root.vehicle.lat : 0,
                         root.vehicle ? root.vehicle.lon : 0) - height / 2

            // 轻微光晕用于把飞机从复杂底图中分离出来。
            Rectangle {
                anchors.centerIn: parent
                width: 34
                height: 34
                radius: 17
                color: "transparent"
                border.width: 2
                border.color: Theme.markerWhite
                opacity: 0.9
            }

            // 机标方向剪影（2026-10-27 用户参考图定稿：VehicleIcon 客机
            // 剪影，替代 2026-10-21 的矩形机身+双翼+尾杆拼装）。机头朝上
            // + 外层 rotation=heading+mapRotation（地图旋转后屏幕上机头
            // 仍指真实航向，0°=正北）；识别色绑定
            // activeDroneColor，切机换色由 VehicleIcon 自治重绘——
            // 2026-10-21 去 Canvas 时的"手动 Connections 重绘"坑已在
            // 组件内消除（重绘责任收进 onFillColorChanged，见组件头注释）
            Item {
                anchors.centerIn: parent
                width: 40; height: 40
                rotation: (root.vehicle ? root.vehicle.heading : 0) + root.mapRotation

                VehicleIcon {
                    anchors.fill: parent
                    fillColor: root.activeDroneColor
                    strokeColor: Theme.markerWhite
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
                border.color: Theme.markerWhite

                Text {
                    id: vehicleLabel
                    anchors.centerIn: parent
                    text: root.activeDroneLabel
                    color: Theme.markerWhite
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
                spacing: Theme.spaceSM
                Text {
                    text: "航点 " + missionModel.count
                          + (missionModel.count > 1 ? " · " + root.fmtDistance(root.missionDistanceM) : "")
                          + " · " + root.mapSourceName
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

        // 地图状态提示簇（左上第二行起）：多条提示收进一个 Column，
        // 不可见项自动跳位 —— 各条独立锚到角标底部会互相重叠
        //（AGENTS：同锚点多 chip 必须收进容器，禁止互相锚定）。
        // 顺序 = 因果优先级：先报"根本没配源"，再报"配了源但加载失败"。
        Column {
            anchors.left: parent.left
            anchors.top: mapInfoBadge.bottom; anchors.topMargin: Theme.spaceSM
            anchors.leftMargin: Theme.spaceSM
            spacing: Theme.spaceSM

            // 瓦片加载失败角标：失败 >0 时显示，提示可能原因与自愈入口。
            // 区分三种场景：服务端无该级别数据（海洋/无人区 z17+）、
            // 网络受限（限流/断网未缓存）、坏缓存（清缓存按钮自愈）。
            Rectangle {
                visible: root.tileFailCount > 0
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
        }

        // 测距工具读数条（顶中）：模式提示 + 总距。空态提示怎么用，
        // 有点后报总长 —— 与折线上的分段标注互补（画布只标段不标总）。
        Rectangle {
            visible: root.measureMode
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top; anchors.topMargin: Theme.spaceSM
            width: measureChipText.width + 16; height: measureChipText.height + 8
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.warning
            Text {
                id: measureChipText
                anchors.centerIn: parent
                text: root.measurePoints.length === 0
                      ? "测距：单击地图加点，Esc 结束"
                      : "测距总长 " + root.fmtDistance(root.measureTotalM())
                        + " · " + root.measurePoints.length + " 点 · 单击加点，Esc 结束"
                font.pixelSize: Theme.fontBody
                color: Theme.textPrimary
            }
            Accessible.role: Accessible.StatusBar
            Accessible.name: measureChipText.text
        }

        // 目标点模式提示条（顶中；与测距/侦察提示互斥显示）
        Rectangle {
            visible: root.targetPointMode
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top; anchors.topMargin: Theme.spaceSM
            width: targetChipText.width + 16; height: targetChipText.height + 8
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.warning
            Text {
                id: targetChipText
                anchors.centerIn: parent
                text: "目标点：单击地图选取目标（Esc 取消）"
                font.pixelSize: Theme.fontBody
                color: Theme.textPrimary
            }
            Accessible.role: Accessible.StatusBar
            Accessible.name: targetChipText.text
        }

        // 侦察区域提示条（顶中）：框选过程中报实时尺寸，确认后报区域与点数
        Rectangle {
            visible: root.reconAreaMode || root.reconAreaValid
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top; anchors.topMargin: Theme.spaceSM
            width: reconChipText.width + 16; height: reconChipText.height + 8
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.warning
            Text {
                id: reconChipText
                anchors.centerIn: parent
                text: root.reconSelecting
                      ? "侦察区域 " + root.reconAreaSizeText() + "（松开确认）"
                      : root.reconAreaMode
                        ? "侦察区域：按住左键拖出矩形（Esc 取消）"
                        : "侦察区域 " + root.reconAreaSizeText() + " · "
                          + root.reconPreviewRoute.length + " 点 · 点工具列重新框选"
                font.pixelSize: Theme.fontBody
                color: Theme.textPrimary
            }
            Accessible.role: Accessible.StatusBar
            Accessible.name: reconChipText.text
        }

        // 比例尺（左下，QGC 式）：米/像素随中心纬度与 zoom 走，1-2-5 序列
        // 取 ≤120px 刻度。压影像叠层走固定暗玻璃组（同坐标角标）。
        Rectangle {
            id: scaleBarChip
            readonly property real barMeters: root.scaleBarMeters(root.mapMetersPerPixel)
            readonly property real barPx: root.mapMetersPerPixel > 0
                ? Math.min(120, barMeters / root.mapMetersPerPixel) : 0
            anchors.left: parent.left
            anchors.bottom: coordChip.top
            anchors.leftMargin: Theme.spaceSM
            anchors.bottomMargin: Theme.spaceSM
            width: scaleBarRow.width + 16; height: scaleBarRow.height + 8
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.border
            Row {
                id: scaleBarRow
                anchors.centerIn: parent
                spacing: Theme.spaceSM
                Text {
                    text: root.fmtDistance(scaleBarChip.barMeters)
                    font.pixelSize: Theme.fontLabel
                    font.family: Theme.fontFamilyMono
                    color: Theme.textPrimary
                }
                Item {
                    width: Math.max(8, scaleBarChip.barPx); height: 8
                    anchors.verticalCenter: parent.verticalCenter
                    // 刻度横线 + 两端出头竖线（地图比例尺惯例）
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width; height: 2
                        color: Theme.textPrimary
                    }
                    Rectangle { anchors.left: parent.left; width: 1; height: 8; color: Theme.textPrimary }
                    Rectangle { anchors.right: parent.right; width: 1; height: 8; color: Theme.textPrimary }
                }
            }
            Accessible.role: Accessible.Graphic
            Accessible.name: "地图比例尺，一格代表 " + root.fmtDistance(scaleBarChip.barMeters)
        }

        // 坐标叠加（左下）
        Rectangle {
            id: coordChip
            anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: Theme.spaceSM
            width: coordText.width + 16; height: coordText.height + 8
            color: Theme.overlay; radius: 8
            border.width: 1; border.color: Theme.border
            Text { id: coordText; anchors.centerIn: parent
                // 文字随主题（Theme.overlay 浅色板是白玻璃，固定白字会消失）
                text: "Lat: " + cursorLat.toFixed(6) + "  Lon: " + cursorLon.toFixed(6) + "  Zoom: " + mapZoom
                font.pixelSize: Theme.fontBody; font.family: Theme.fontFamilyMono; color: Theme.textPrimary }
        }

        // ============ 地图工具（右上竖排）============
        // 原先只有滚轮缩放、没有按钮：触控板用户、以及需要精确单步缩放时都不好用。
        // 全屏按钮并入这一列，使地图上的工具集中在一处而不是散落。
        Column {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spaceSM
            spacing: Theme.spacePill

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
                        var fc = root.wgsToTile(root.vehicle.lat,
                                                root.vehicle.lon)
                        mapCenterLat = fc[0]
                        mapCenterLon = fc[1]
                    }
                }
            }
            // 底图源循环切换（P-distill：自控制页迁入——地图操作归位地图工具列）：
            // 高德街道 → 高德卫星 → Google 路网 → Google 卫星 → Bing 路网 →
            // Bing 卫星 六态循环（2026-11-12 移除天地图/OSM），S 键同；
            // 设置页可选默认源。
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "◉"
                toolTip: "底图源：" + root.mapSourceName + "（点击切换，S 键同）"
                onClicked: root.cycleMapSource()
            }
            // 地图随航向旋转（QGC 式，2026-11-05）：机头恒朝上，航空惯例。
            // 需要有效航向；手动拧图（捏合）会退出本模式
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "⟳"
                checked: root.mapLockHeading
                enabled: root.vehicle && root.vehicle.navigationValid
                toolTip: root.mapLockHeading ? "地图随航向旋转中 — 点击取消"
                                             : "地图随航向旋转（机头朝上）"
                onClicked: {
                    root.mapLockHeading = !root.mapLockHeading
                    if (root.mapLockHeading && root.vehicle)
                        root.mapRotation = root.normAngle(-root.vehicle.heading)
                }
            }
            // 指北复位：地图有旋转角时出现，一键回正（240ms 动画）
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "N"
                visible: Math.abs(root.mapRotation) > 0.5
                toolTip: "地图回正（正北朝上）"
                onClicked: {
                    root.mapLockHeading = false
                    root.mapRotation = 0
                }
            }
            // 测距工具（QGC 式）：逐段显示距离/方位角，Esc/M 键结束
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "↔"
                checked: root.measureMode
                toolTip: "测距工具 — 单击地图加点显示距离/方位角，Esc 结束（M 键同）"
                onClicked: {
                    if (root.measureMode) {
                        root.measureMode = false
                        root.clearMeasure()
                    } else {
                        root.enterExclusiveMapMode("measure")
                        root.measureMode = true
                    }
                }
            }
            // 目标点（2026-11-12 需求 4）：单击地图选目标 → 分配到单/多架机
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "◎"
                checked: root.targetPointMode
                toolTip: "目标点 — 单击地图选取目标并分配给飞机（Esc 取消）"
                onClicked: {
                    if (root.targetPointMode) root.targetPointMode = false
                    else root.enterExclusiveMapMode("target")
                }
            }
            // 侦察区域（2026-11-12 需求 4）：拖拽矩形 → 生成蛇形覆盖航线
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "▭"
                checked: root.reconAreaMode
                toolTip: "侦察区域 — 按住左键拖出矩形，自动生成覆盖航线（Esc 取消）"
                onClicked: {
                    if (root.reconAreaMode) {
                        root.reconAreaMode = false
                        root.reconSelecting = false
                        root.reconPreviewRev++
                    } else {
                        root.enterExclusiveMapMode("recon")
                    }
                }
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
                // 每帧都是唯一 URL：缓存在这里只会逐帧塞入新条目并淘汰旧纹理
                //（QQuickPixmapCache 有容量上限，30fps 下纯属抖动），且回放页
                // 已用同一做法。provider 端持有最新帧，重取不产生额外解码。
                cache: false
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

            // 停靠右栏普通态由顶栏图传组承担（2026-10-21 迁入顶栏），
            // 此处只服务悬浮/互换两态，避免同屏两份。
            // 固定暗玻璃组（overlayDark/overlayBorder/overlayForeground/
            // overlayText，不随主题翻转——AGENTS 视频叠层约定）：随主题的
            // overlay 在浅色主题是白玻璃，压视频区浅灰底上白字直接消失。
            // radius 与顶栏同语义 chip（videoTitleChip）对齐为 4。
            Rectangle {
                id: videoHintBox
                visible: (root.videoFloating || root.contentSwapped)
                         && !root.videoFullscreen && !videoStream.streaming
                width: videoHint.width + 12; height: videoHint.height + 6
                radius: 4; color: Theme.overlayDark
                border.width: 1; border.color: Theme.overlayBorder
                Text { id: videoHint; anchors.centerIn: parent
                       text: "图传"; font.pixelSize: Theme.fontBody; color: Theme.overlayForeground }
            }
            Rectangle {
                id: videoStatusBox
                visible: (root.videoFloating || root.contentSwapped)
                         && !root.videoFullscreen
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
                Accessible.name: "图传状态，点击修改图传地址"
                Accessible.onPressAction: videoStatusMouse.clicked()
                Text { id: videoStatusText; anchors.centerIn: parent
                       text: videoStream.statusText; font.pixelSize: Theme.fontLabel
                       color: Theme.overlayText }
                // 点状态改地址：一键直连模式下唯一改地址入口（换图传 IP 场景）
                MouseArea {
                    id: videoStatusMouse
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: videoUrlDialog.open()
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

            // 图传录像按钮（2026-10-27 视频回放）：手动开关，有流且解码
            // 库可用才显示。录制中红点呼吸 + 计时。TS 直写/mux 由
            // VideoRecorder 按链路自动选择；断流自动收口（resetPipeline
            // 联动），未等到任何数据不落空文件。
            Rectangle {
                id: videoRecButton
                visible: videoStream.streaming && videoStream.decoderAvailable
                width: videoRecRow.width + 16; height: 24
                radius: 4; color: Theme.overlayDark
                activeFocusOnTab: true
                border.width: activeFocus ? 2 : 1
                border.color: activeFocus ? Theme.accent : Theme.overlayBorder
                Keys.onReturnPressed: videoRecMouse.clicked()
                Keys.onEnterPressed: videoRecMouse.clicked()
                Keys.onSpacePressed: videoRecMouse.clicked()
                Accessible.role: Accessible.Button
                Accessible.name: videoStream.recorder.recording
                                 ? "停止录像，已录 " + videoRecButton.recSeconds + " 秒"
                                 : "开始录制图传视频"
                Accessible.onPressAction: videoRecMouse.clicked()

                // 本地计时（elapsedSec 无 NOTIFY，QML 侧每秒累加显示；
                // 与实际起录时刻偏差 <1s，指示用途足够）
                property int recSeconds: 0
                Timer {
                    interval: 1000
                    running: videoStream.recorder.recording
                    repeat: true
                    onTriggered: videoRecButton.recSeconds++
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
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        videoRecButton.recSeconds = 0
                        if (videoStream.recorder.recording)
                            videoStream.recorder.stop()
                        else
                            videoStream.recorder.start()
                    }
                }
            }

            // 图传连接/断开按钮：折叠态（32px 标题条）也可用——首次点击弹
            // 地址对话框（已配 PLANMAP_VIDEO_URL 时直连），已连接时一键断开。
            // 停靠右栏普通态隐藏——连接入口在右栏标题行（toggleVideoConnection
            // 共用），此处服务悬浮/互换/全屏态。
            Rectangle {
                id: videoConnectButton
                visible: root.videoFloating || root.contentSwapped || root.videoFullscreen
                width: videoConnectText.width + 16; height: 24
                radius: 4; color: Theme.overlayDark
                // 键盘可达（C2/WCAG 2.1.1 + 2.4.7）：连接/断开图传是唯一入口按钮
                activeFocusOnTab: true
                border.width: activeFocus ? 2 : 1
                border.color: activeFocus ? Theme.accent : Theme.overlayBorder
                Keys.onReturnPressed: videoConnectMouse.clicked()
                Keys.onEnterPressed: videoConnectMouse.clicked()
                Keys.onSpacePressed: videoConnectMouse.clicked()
                Accessible.role: Accessible.Button
                Accessible.name: videoStream.streaming ? "断开图传" : "连接图传"
                Accessible.onPressAction: videoConnectMouse.clicked()
                Text { id: videoConnectText; anchors.centerIn: parent
                       text: videoStream.streaming ? "断开" : "连接图传"
                       font.pixelSize: Theme.fontBody; color: Theme.overlayForeground }
                MouseArea {
                    id: videoConnectMouse
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggleVideoConnection()
                }
            }
        }

        // 空占位文字：没有视频源时就显示。有流后 source 非空，它自动消失。
        // 折叠态高度 32px 放不下 —— 隐藏，由角标承担"这是视频区"的标识。
        // 颜色必须走 Theme.textSecondary（对 bgDeep 5.7:1）：原 #555 只有 ~2.2:1，
        // 连大字 3:1 都不到，而这段恰是新用户唯一的接入引导。
        // 按钮两态都在右上角（停靠态=右栏标题行右端、悬浮/互换/全屏态=视频
        // 区右上角），设计图文案"点击右上角"对全部布局态均成立。
        Text { anchors.centerIn: parent
               text: videoStream.decoderAvailable
                     ? "图传区域\n点击右上角「连接图传」接入"
                     : "图传区域\n解码库未启用（third_party/ffmpeg 缺失）"
               horizontalAlignment: Text.AlignHCenter
               font.pixelSize: Theme.fontHeading; color: Theme.textSecondary
               visible: videoImage.source == "" && !rightTopArea.videoCollapsed }

        // 四角取景括号（2026-10-20 设计图定稿；2026-10-22 polish 合并去重）：
        // 空态青色 L 形角标框出画面区。与占位文字同可见条件——有流即退
        //（P-distill：有流后画面本身即身份；原 10-19 双态取景框与本组
        // 无流态双框重叠，已删）。全屏态同样隐藏——独占观影不给画面
        // 加框，左上角让位全屏安全条（P1-1，与角标排同逻辑）。
        Item {
            anchors.fill: parent
            visible: videoImage.source == "" && !rightTopArea.videoCollapsed
                     && !root.videoFullscreen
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
                    text: "ALT " + root.hudAltitude + " m"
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
                    text: "GS " + root.hudSpeed + " m/s"
                    font.pixelSize: Theme.fontEmphasis; font.bold: true
                    font.family: Theme.fontFamilyMono; color: Theme.overlayText
                }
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
        // 高度随内容：触摸档解锁按钮 44px，固定 36 会让按钮溢出条带
        //（安全集在触摸设备上被裁切 = 安全项不可用）
        height: Math.max(root.touchMode ? 52 : 36, safetyRow.implicitHeight + Theme.spaceSM)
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
            spacing: Theme.spaceMD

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
                    spacing: Theme.spaceSM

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
                        // 全屏安全条新增 RTL/LAND 快钮后，告警文字让出宽度；
                        // 240px 足够识别首条告警，完整内容仍可点开浮层查看
                        Layout.maximumWidth: 240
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

            // 着陆段读数（2026-11-06）：全屏盯屏时不必退出全屏找控制页。
            // 下降中显示紧凑读数（下降率/高度）；接地后显示接地摘要，
            // "已着陆，建议上锁"由告警段承载（避免同一条里重复两遍）。
            Text {
                visible: root.landingPhase
                         || (root.onGround && root._wasAirborne
                             && root.landingSummary !== "")
                text: root.onGround ? root.landingSummary
                                    : root.landingReadout(true)
                font.pixelSize: Theme.fontBody
                font.family: Theme.fontFamilyMono
                color: root.hardDescent ? Theme.danger
                     : root.onGround ? Theme.success : Theme.overlayForeground
                elide: Text.ElideRight
                Layout.maximumWidth: 260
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

            // 应急快钮（P0 2026-11-04）：全屏盯屏时不必退出全屏再找控制页。
            // 与右栏完全同一门禁/确认链路（requestControl），不绕过任何检查；
            // 语义色统一走 controlActionButtonColor（返航/降落 = 橙族）。
            ActionButton {
                text: "返航"
                implicitHeight: root.touchMode ? 44 : 28
                font.pixelSize: Theme.fontLabel
                Layout.preferredWidth: root.touchMode ? 64 : 48
                enabled: root.activeDroneOnline
                         && root.controlActionEnabled("rtl")
                baseColor: root.controlActionButtonColor("rtl")
                pressedColor: root.controlActionButtonPressedColor("rtl")
                onClicked: root.requestControl("rtl")
            }
            ActionButton {
                text: "降落"
                implicitHeight: root.touchMode ? 44 : 28
                font.pixelSize: Theme.fontLabel
                Layout.preferredWidth: root.touchMode ? 64 : 48
                enabled: root.activeDroneOnline
                         && root.controlActionEnabled("land")
                baseColor: root.controlActionButtonColor("land")
                pressedColor: root.controlActionButtonPressedColor("land")
                onClicked: root.requestControl("land")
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
                spacing: Theme.spaceSM

                Text {
                    text: "当前告警（" + alarmModel.count + "）"
                    font.pixelSize: Theme.fontBody
                    font.bold: true
                    color: Theme.alarmText
                }

                ColumnLayout {
                    id: fullscreenAlarmList
                    Layout.fillWidth: true
                    spacing: Theme.spacePill

                    Repeater {
                        model: alarmModel
                        RowLayout {
                            id: fullscreenAlarmEntry
                            // Qt 5.12 无 required property（5.15+）：model role
                            // 经上下文直接可读；text role 与 Text.text 同名，
                            // 先缓存在行级属性避免自引用绑定环
                            readonly property string entryText: text
                            readonly property string entryLevel: level
                            spacing: Theme.spaceSM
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
    // 回放控制器中转（2026-10-29 冒烟修复）：PlaybackController 是 C++
    // context property "playback"，但 SettingsPage 自有同名属性会遮蔽
    // context property——直接写 `playback: playback` 是自引用绑定环
    //（环内值 undefined 还连带播放器 enabled 报 [undefined] to bool）。
    // root 层无同名属性/id，此处 unqualified 解析到 context property，
    // 注入行改引中转属性即断环。
    readonly property var playbackController: playback
    SettingsPage {
        id: settingsPage
        anchors.fill: parent
        z: 60
        store: appSettings
        currentVehicle: root.vehicle
        mapSource: root.mapSource
        uiScaleValue: root.uiScale
        // 图传预设：数据与落盘函数都归 main.qml（单一真相），设置页只做管理 UI
        videoPresets: root.videoPresets()
        saveVideoPresets: root.saveVideoPresets
        // 机群分类：机队快照模型 + 呼号读写（单一真相在 main.qml/appSettings）
        fleetModel: droneModel
        saveFleetAlias: root.saveFleetAlias
        // 机队内容指纹：设置页呼号合并列表的重算依赖（含别名/上下线变化）
        fleetRevision: root._lastFleetKey
        // 视频回放（2026-10-27）：录制器在 videoStream 组合内，回放独立装配
        recorder: videoStream.recorder
        playback: root.playbackController
        // 运行态归 main.qml：设置页只发请求（回显经上两行绑定回流）
        onSetMapSourceRequested: root.switchMapSource(source)
        onRequestOfflinePack: {
            offlinePackRadiusKm = 10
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

    // 选中航点键盘微调：Ctrl+方向 = 1m，Ctrl+Shift+方向 = 10m。
    // 门禁与删除键一致：设置页/任何弹层打开时不拦截按键（避免输入框冲突）。
    readonly property bool _waypointNudgeEnabled:
        root.selectedWaypoint > 0
        && !settingsPage.visible
        && !root.anyPopupOpen()
    // Esc 逐层退出：弹层打开时让给弹层（CloseOnEscape），否则按层退出
    Shortcut {
        sequence: "Escape"
        enabled: !root.anyPopupOpen()
        onActivated: root.escapeWindowLayers()
    }
    Shortcut {
        sequence: "Ctrl+Left"
        enabled: root._waypointNudgeEnabled
        onActivated: root.nudgeSelectedWaypoint(0, -1)
    }
    Shortcut {
        sequence: "Ctrl+Right"
        enabled: root._waypointNudgeEnabled
        onActivated: root.nudgeSelectedWaypoint(0, 1)
    }
    Shortcut {
        sequence: "Ctrl+Up"
        enabled: root._waypointNudgeEnabled
        onActivated: root.nudgeSelectedWaypoint(1, 0)
    }
    Shortcut {
        sequence: "Ctrl+Down"
        enabled: root._waypointNudgeEnabled
        onActivated: root.nudgeSelectedWaypoint(-1, 0)
    }
    Shortcut {
        sequence: "Ctrl+Shift+Left"
        enabled: root._waypointNudgeEnabled
        onActivated: root.nudgeSelectedWaypoint(0, -10)
    }
    Shortcut {
        sequence: "Ctrl+Shift+Right"
        enabled: root._waypointNudgeEnabled
        onActivated: root.nudgeSelectedWaypoint(0, 10)
    }
    Shortcut {
        sequence: "Ctrl+Shift+Up"
        enabled: root._waypointNudgeEnabled
        onActivated: root.nudgeSelectedWaypoint(10, 0)
    }
    Shortcut {
        sequence: "Ctrl+Shift+Down"
        enabled: root._waypointNudgeEnabled
        onActivated: root.nudgeSelectedWaypoint(-10, 0)
    }

    // 单键/组合键快捷操作（P1 2026-11-04）。门禁与删除键一致：设置页
    // 或任何弹层（含文本框）打开时不抢按键，避免"打字触发地图动作"。
    readonly property bool _windowShortcutEnabled:
        !settingsPage.visible && !root.anyPopupOpen()
    // F：全屏切换。互换态（地图/视频内容互换了位置）下切视频全屏，
    // 否则切地图全屏——按"当前看的是哪块"的直觉走。
    Shortcut {
        sequence: "F"
        enabled: root._windowShortcutEnabled
        onActivated: {
            if (root.contentSwapped)
                root.videoFullscreen = !root.videoFullscreen
            else
                root.mapFullscreen = !root.mapFullscreen
        }
    }
    // S：底图源循环（高德路网 → 高德卫星 → Google → Bing，与工具列按钮同链路）
    Shortcut {
        sequence: "S"
        enabled: root._windowShortcutEnabled
        onActivated: root.cycleMapSource()
    }
    // M：测距工具开关（QGC 式量距；退出即清点，与 Esc 同语义）
    Shortcut {
        sequence: "M"
        enabled: root._windowShortcutEnabled
        onActivated: {
            root.measureMode = !root.measureMode
            if (!root.measureMode) root.clearMeasure()
        }
    }
    // Ctrl+S：保存当前航线（与菜单/对话框保存同一条函数链路）。
    // 名称字段为空时才打开对话框让操作员命名，不留"保存到哪去了"的疑问。
    Shortcut {
        sequence: "Ctrl+S"
        enabled: root._windowShortcutEnabled
        onActivated: {
            if (missionNameField.text === "") {
                root.reloadMissionList()
                missionFileDialog.open()
            } else {
                root.doSaveMission()
            }
        }
    }
    // 航点编辑撤销/重做（P1）：Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y。
    // 可与下拉框/文本框共存的通用编辑器惯例组合键。
    Shortcut {
        sequence: "Ctrl+Z"
        enabled: root._windowShortcutEnabled
        onActivated: root.undoMission()
    }
    Shortcut {
        sequence: "Ctrl+Shift+Z"
        enabled: root._windowShortcutEnabled
        onActivated: root.redoMission()
    }
    Shortcut {
        sequence: "Ctrl+Y"
        enabled: root._windowShortcutEnabled
        onActivated: root.redoMission()
    }

    // ============ 遥测字段：按行业（QGC / Mission Planner / 适航文件）共识分组 ============
    // 分两层：速览项（2026-10-16 上移到视频两侧数据列，直接属性绑定），
    // 详情项进标签页可滚动。
    // 依据：电池不是一个数（电压/电流/容量/剩余%），GPS 也不是一个数（星数/fix/HDOP），
    // HDOP 与解锁状态是"能不能飞"的判据；告警是安全关键项。
    // 原 keyTelemetryModel（关键遥测行）已随三段对称改造退役：高度/地速/
    // 模式上移画面两侧，Home 距离从详情页速览位补入右列——速览层不再
    // 需要独立 ListModel（直接绑定 VehicleState 属性，NOTIFY 自动刷新）。

    // 原 navTelemetryModel / statusTelemetryModel（详情·导航前 4 项与
    // HDOP/解锁状态）已退役（2026-10-20 设计图定稿）：详情卡全部直绑
    // VehicleState 属性，NOTIFY 自动刷新，不再手动同步模型。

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
    // P0 操作增强（2026-11-04）：
    //   lastMissionTransfer —— 最近一次任务传输类型（失败时给"重试"按钮）；
    //   uploadAutoPrompt —— 上传成功后提示"切 AUTO 开始执行"，切机/新传输时清。
    property string lastMissionTransfer: ""
    property bool uploadAutoPrompt: false
    // 下载差异预览（P1 2026-11-04）：下载内容先挂起，确认后才覆盖本地。
    property var pendingFcWaypoints: []
    property int downloadDiffFcCount: 0
    property int downloadDiffLocalCount: 0
    property int downloadDiffCount: 0
    property int _lastFlightStatusCode: 0
    // _lastListenPort 已随多链路退役（2026-10-26 路线 B）：一键重启统一
    // restartAll()，无需记忆"最后实际绑定端口"
    property string _lastFleetKey: ""   // 机队快照指纹（diff 守卫，见 refreshTelemetryModels）
    property string _lastAlarmKey: ""   // 告警内容指纹（同上，避免告警弹层高频重建）
    // 飞控 statustext 已入时间线的文本集合（M5）：同文本重发去重，防
    // PreArm 重复消息把时间线刷屏
    property var statustextTimelineKeys: []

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

    // 多机任务分配目标表（2026-11-12）：对话框打开时由 droneModel 快照重建。
    // 角色：sysid / label（呼号）/ mode（飞行模式中文）/ online / isCurrent /
    // checked（是否勾选）/ state（0 待下发 1 上传中 2 成功 3 失败）。
    // 复选框广播（全选/清空）走"整体重建"而非逐行改 checked：CheckBox 的
    // checked 绑定会被内部 setChecked 打破（BND-2），重建 delegate 最稳。
    ListModel { id: taskAssignModel }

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
            spacing: Theme.spaceMD

            Text { text: "航线文件"; font.pixelSize: Theme.fontHeading; font.bold: true; color: Theme.textPrimary
                   Layout.fillWidth: true }

            // 明确标出这条航线属于哪一架。每机一个任务，一旦操作员搞错对象，
            // 就会把 A 机的航线规划到 B 机上 —— 这是安全相关的信息，必须显著。
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacePill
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
                    implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    // 主操作按钮：accentDeep 底 + 白字（对比 5.9），与次要按钮拉开层级
                    baseColor: Theme.accentDeep; pressedColor: Theme.accent
                    onClicked: root.doSaveMission()
                }
                ActionButton {
                    text: "载入"
                    implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border
                    onClicked: root.doLoadMission(missionNameField.text)
                }
            }

            // QGC 互操作（P1 2026-11-04）：.plan 是 QGroundControl 的计划
            // 文件（JSON），用于双向对账。只支持简单任务项（航点/悬停/返航/
            // 降落/起飞），复杂任务项载入时跳过并在提示行报数量。
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    text: "存为 .plan"
                    implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border
                    pressedColor: Theme.surfacePressed
                    Accessible.name: "存为 QGroundControl .plan 计划文件"
                    onClicked: root.doSavePlan()
                }
                ActionButton {
                    text: "载入 .plan"
                    implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border
                    pressedColor: Theme.surfacePressed
                    Accessible.name: "载入 QGroundControl .plan 计划文件"
                    onClicked: root.doLoadPlan(missionNameField.text)
                }
            }
            Text {
                Layout.fillWidth: true
                text: "QGC .plan 与上方 WPL 共用名称字段；同一航线两种格式各自存一份"
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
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
                    spacing: Theme.spaceTight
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
                implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                Layout.fillWidth: true
                baseColor: Theme.border; pressedColor: Theme.surfacePressed
                onClicked: missionFileDialog.close()
            }
        }
    }

    // ============ 多机任务分配对话框（2026-11-12） ============
    // 任务来源 = 当前机正在编辑的航线；目标 = 勾选的在线机（可多选）。
    // 下发走 MissionControl::uploadMissionFor 串行队列，逐机显示
    // 待下发/上传中/成功/失败；成功后立即在地图上点亮该机任务线。
    // 显式宽高：内容含 wrapMode Text，Dialog 自适应高度会构成绑定环
    //（AGENTS 第 6 节 ParamPanel 实测），必须钉死尺寸。
    Dialog {
        id: fleetTaskAssignDialog
        anchors.centerIn: parent
        modal: true
        padding: 16
        width: Math.min(460, root.width - 100)
        height: Math.min(560, root.height - 120)
        // 下发期间禁止 Esc/点外关闭：传输必须跑完串行队列
        closePolicy: root.taskAssignRunning ? Popup.NoAutoClose : Popup.CloseOnEscape
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }

        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: Theme.spaceMD

            Text {
                Layout.fillWidth: true
                text: "多机任务分配"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
            }
            Text {
                Layout.fillWidth: true
                text: "任务来源：" + root.taskAssignSourceText
                font.pixelSize: Theme.fontBody
                color: Theme.textPrimary
                wrapMode: Text.WordWrap
            }
            Text {
                Layout.fillWidth: true
                text: "下发会把该航线写入各目标机的飞控任务区（不改变本地草稿）。"
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
            }

            // 目标机列表（在线可选，离线置灰）
            Flickable {
                id: taskAssignFlick
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: taskAssignCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: taskAssignCol
                    width: taskAssignFlick.width
                    spacing: Theme.spaceTight

                    Repeater {
                        model: taskAssignModel

                        delegate: Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.round(38 * Theme.screenScale)
                            radius: Theme.radiusControl
                            color: model.isCurrent ? Theme.surfaceRaised : "transparent"
                            border.width: model.isCurrent ? 1 : 0
                            border.color: Theme.border

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Theme.spaceSM
                                anchors.rightMargin: Theme.spaceSM
                                spacing: Theme.spaceSM

                                Rectangle {
                                    width: 10; height: 10; radius: 2
                                    color: Theme.droneColor(model.sysid)
                                    border.width: 1; border.color: Theme.markerEdge
                                }
                                ThemeCheckBox {
                                    Layout.fillWidth: true
                                    text: model.label + (model.isCurrent ? "（当前）" : "")
                                    enabled: model.online && !root.taskAssignRunning
                                    // checked 只读绑定模型 + onToggled 写回
                                    //（BND-2 惯例；广播勾选走整体重建）
                                    checked: model.checked
                                    onToggled: {
                                        taskAssignModel.setProperty(index, "checked", checked)
                                        root.countTaskAssignSelected()
                                    }
                                }
                                Text {
                                    text: model.state === 1 ? "上传中…"
                                        : model.state === 2 ? "✓ 成功"
                                        : model.state === 3 ? "✗ 失败"
                                        : (model.online ? model.mode : "离线")
                                    font.pixelSize: Theme.fontCaption
                                    color: model.state === 3 ? Theme.danger
                                         : model.state === 2 ? Theme.success
                                         : Theme.textSecondary
                                }
                            }
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    text: "全选在线"
                    enabled: !root.taskAssignRunning
                    implicitHeight: root.touchMode ? 40 : 28
                    font.pixelSize: Theme.fontLabel
                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                    onClicked: root.rebuildTaskAssignModel(true)
                }
                ActionButton {
                    text: "清空"
                    enabled: !root.taskAssignRunning
                    implicitHeight: root.touchMode ? 40 : 28
                    font.pixelSize: Theme.fontLabel
                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                    onClicked: root.rebuildTaskAssignModel(false)
                }
                Text {
                    Layout.fillWidth: true
                    text: "已选 " + root.taskAssignSelected + " 架"
                    font.pixelSize: Theme.fontLabel
                    color: Theme.textSecondary
                    horizontalAlignment: Text.AlignRight
                }
            }

            Text {
                Layout.fillWidth: true
                text: root.taskAssignStatusText !== ""
                      ? root.taskAssignStatusText : "勾选目标飞机后点「下发」"
                font.pixelSize: Theme.fontLabel
                color: root.taskAssignFailed > 0 ? Theme.danger : Theme.textSecondary
                wrapMode: Text.WordWrap
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    text: "关闭"
                    enabled: !root.taskAssignRunning
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                    onClicked: fleetTaskAssignDialog.close()
                }
                ActionButton {
                    text: root.taskAssignSelected > 0
                          ? "下发 " + root.taskAssignSelected + " 架" : "下发"
                    enabled: !root.taskAssignRunning && root.taskAssignSelected > 0
                             && root.taskAssignWaypoints.length > 0
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.accentDeep; pressedColor: Theme.accent
                    onClicked: root.startTaskAssign()
                }
            }
        }
    }

    // ============ 目标点分配对话框（2026-11-12） ============
    // 地图点选目标 → 生成单航点任务 → 复用多机任务分配对话框下发。
    // 显式宽高：内容含 wrapMode Text，Dialog 自适应高度会构成绑定环。
    Dialog {
        id: targetPointDialog
        anchors.centerIn: parent
        modal: true
        padding: 16
        width: Math.min(400, root.width - 100)
        height: Math.min(270, root.height - 120)
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }

        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: Theme.spaceMD

            Text {
                Layout.fillWidth: true
                text: "目标点任务"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
            }
            Text {
                Layout.fillWidth: true
                text: "坐标 " + root.targetLat.toFixed(6) + ", "
                      + root.targetLon.toFixed(6)
                font.pixelSize: Theme.fontBody
                font.family: Theme.fontFamilyMono
                color: Theme.textPrimary
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text {
                    text: "飞行高度（米）"
                    font.pixelSize: Theme.fontBody
                    color: Theme.textSecondary
                }
                ThemeField {
                    id: targetAltField
                    Layout.fillWidth: true
                    text: "50"
                    inputMethodHints: Qt.ImhDigitsOnly
                    validator: IntValidator { bottom: 5; top: 500 }
                }
            }
            Text {
                Layout.fillWidth: true
                text: "生成单航点任务，下发到勾选的飞机（走统一任务分配队列）。"
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    text: "关闭"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                    onClicked: targetPointDialog.close()
                }
                ActionButton {
                    text: "清除"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                    onClicked: {
                        root.clearTargetPoint()
                        targetPointDialog.close()
                    }
                }
                ActionButton {
                    text: "分配目标点"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.accentDeep; pressedColor: Theme.accent
                    onClicked: root.assignTargetPoint()
                }
            }
        }
    }

    // ============ 侦察区域覆盖航线对话框（2026-11-12） ============
    // 拖拽框选后设置间距/高度/扫描方向 → 生成蛇形覆盖航线 → 预览 → 分配。
    // 参数改动只影响预览与下一次生成，不会自动下发（控制类操作必须显式确认）。
    Dialog {
        id: reconAreaDialog
        anchors.centerIn: parent
        modal: true
        padding: 16
        width: Math.min(440, root.width - 100)
        height: Math.min(430, root.height - 120)
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }

        background: Rectangle {
            color: Theme.surface
            radius: 12
            border.width: 1
            border.color: Theme.borderStrong
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: Theme.spaceMD

            Text {
                Layout.fillWidth: true
                text: "侦察区域覆盖航线"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
            }
            Text {
                Layout.fillWidth: true
                text: "区域 " + root.reconAreaSizeText()
                font.pixelSize: Theme.fontBody
                color: Theme.textPrimary
                wrapMode: Text.WordWrap
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text {
                    text: "航线间距（米）"
                    font.pixelSize: Theme.fontBody
                    color: Theme.textSecondary
                    Layout.preferredWidth: Math.round(110 * Theme.screenScale)
                }
                ThemeField {
                    id: reconSpacingField
                    Layout.fillWidth: true
                    text: "50"
                    inputMethodHints: Qt.ImhDigitsOnly
                    validator: IntValidator { bottom: 10; top: 500 }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text {
                    text: "飞行高度（米）"
                    font.pixelSize: Theme.fontBody
                    color: Theme.textSecondary
                    Layout.preferredWidth: Math.round(110 * Theme.screenScale)
                }
                ThemeField {
                    id: reconAltField
                    Layout.fillWidth: true
                    text: "50"
                    inputMethodHints: Qt.ImhDigitsOnly
                    validator: IntValidator { bottom: 5; top: 500 }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text {
                    text: "扫描方向"
                    font.pixelSize: Theme.fontBody
                    color: Theme.textSecondary
                    Layout.preferredWidth: Math.round(110 * Theme.screenScale)
                }
                RowLayout {
                    spacing: Theme.spacePill
                    ActionButton {
                        text: "东西向"
                        checkable: true
                        checked: !root.reconNorthSouth
                        implicitHeight: Math.round(28 * Theme.screenScale)
                        font.pixelSize: Theme.fontLabel
                        Layout.preferredWidth: Math.round(72 * Theme.screenScale)
                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                        checkedColor: Theme.accentDeep
                        onClicked: {
                            root.reconNorthSouth = false
                            checked = true          // 方向按钮是互斥"单选"，不允许点灭
                            root.updateReconPreview()
                        }
                    }
                    ActionButton {
                        text: "南北向"
                        checkable: true
                        checked: root.reconNorthSouth
                        implicitHeight: Math.round(28 * Theme.screenScale)
                        font.pixelSize: Theme.fontLabel
                        Layout.preferredWidth: Math.round(72 * Theme.screenScale)
                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                        checkedColor: Theme.accentDeep
                        onClicked: {
                            root.reconNorthSouth = true
                            checked = true          // 方向按钮是互斥"单选"，不允许点灭
                            root.updateReconPreview()
                        }
                    }
                }
                Item { Layout.fillWidth: true }
            }
            Text {
                Layout.fillWidth: true
                text: root.reconInfoText !== "" ? root.reconInfoText
                                                : "点「预览航线」生成覆盖航线"
                font.pixelSize: Theme.fontLabel
                color: Theme.textSecondary
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    text: "关闭"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                    onClicked: reconAreaDialog.close()
                }
                ActionButton {
                    text: "清除区域"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                    onClicked: {
                        root.clearReconArea()
                        reconAreaDialog.close()
                    }
                }
                ActionButton {
                    text: "预览航线"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                    onClicked: root.updateReconPreview()
                }
                ActionButton {
                    text: "分配任务"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.accentDeep; pressedColor: Theme.accent
                    onClicked: root.assignReconRoute()
                }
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

    // ---- 每机呼号（机群功能，2026-11-06）----
    // 显示层唯一入口：别名非空时替换"飞机 N"，空则回原显示（不伪装）。
    // 注意 droneModel 的 callsign 角色装的是飞行模式中文名（历史命名），
    // 呼号是新增的独立概念 alias，两者不要混用。
    // 别名是纯显示层数据：任务目录 currentDroneKey 仍按数字 sysid，
    // 改名不迁移任务目录（否则历史任务会失联）。
    function fleetAlias(sysid) {
        if (appSettings.fleetCallsignsJson === "" || sysid <= 0) return ""
        try {
            var map = JSON.parse(appSettings.fleetCallsignsJson)
            if (map !== null && typeof map === "object") {
                var v = map[String(sysid)]
                return (typeof v === "string") ? v : ""
            }
        } catch (e) { /* 损坏 JSON 回无别名 */ }
        return ""
    }
    function fleetAliasOr(sysid) {
        var a = root.fleetAlias(sysid)
        return a !== "" ? a : ("飞机 " + sysid)
    }
    function saveFleetAlias(sysid, alias) {
        if (sysid <= 0) return
        var map = {}
        if (appSettings.fleetCallsignsJson !== "") {
            try {
                var parsed = JSON.parse(appSettings.fleetCallsignsJson)
                if (parsed !== null && typeof parsed === "object") map = parsed
            } catch (e) { map = {} }
        }
        var key = String(sysid)
        var name = String(alias).trim()
        if (name === "") delete map[key]
        else map[key] = name
        appSettings.fleetCallsignsJson = JSON.stringify(map)
        // 别名已拼进 _lastFleetKey：下一次重建即刷新面板/地图机标；
        // 显式刷新保证设置页改完不必等 1Hz 心跳档
        root.refreshTelemetryModels()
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
            spacing: Theme.spaceMD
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
                spacing: Theme.spaceMD
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: "取消"
                    implicitHeight: 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.border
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
            spacing: Theme.spaceMD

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
            // 图源归属（2026-11-12）：离线包按当前图源下载，缓存键才与显示层
            // 一致（Bing/Google 预下载后显示层能直接命中）。
            Text {
                Layout.fillWidth: true
                text: "当前图源：" + root.mapSourceName + "（路网/影像按下方勾选）"
                font.pixelSize: Theme.fontLabel
                color: Theme.textPrimary
                wrapMode: Text.WordWrap
            }

            // 半径
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Text { text: "覆盖半径"; font.pixelSize: Theme.fontLabel; color: Theme.textSecondary }
                ActionButton {
                    text: "−"; implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                    Layout.preferredWidth: 28; font.pixelSize: Theme.fontLabel
                    enabled: !tileDownloader.downloading
                             && root.offlinePackRadiusKm > 1
                    onClicked: { root.offlinePackDone = false; root.offlinePackRadiusKm-- }
                }
                Text {
                    text: root.offlinePackRadiusKm + " km"
                    font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                    color: Theme.textPrimary
                    Layout.preferredWidth: root.touchMode ? 76 : Math.round(56 * uiScale)
                    horizontalAlignment: Text.AlignHCenter
                }
                ActionButton {
                    text: "+"; implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                    Layout.preferredWidth: 28; font.pixelSize: Theme.fontLabel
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
                Text { text: "细节级别"; font.pixelSize: Theme.fontLabel; color: Theme.textSecondary }
                ActionButton {
                    text: "−"; implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                    Layout.preferredWidth: 28; font.pixelSize: Theme.fontLabel
                    enabled: !tileDownloader.downloading
                             && root.offlinePackZoomMax > 12
                    onClicked: { root.offlinePackDone = false; root.offlinePackZoomMax-- }
                }
                Text {
                    text: "z " + root.offlinePackZoomMin + " – " + root.offlinePackZoomMax
                    font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                    color: Theme.textPrimary
                    // "z 12 – 18" 9 字符 Consolas 在 1.4 档字号下需 ~90px
                    Layout.preferredWidth: Math.round(70 * uiScale)
                    horizontalAlignment: Text.AlignHCenter
                }
                ActionButton {
                    text: "+"; implicitHeight: root.touchMode ? 44 : Math.round(24 * uiScale)
                    Layout.preferredWidth: 28; font.pixelSize: Theme.fontLabel
                    enabled: !tileDownloader.downloading
                             && root.offlinePackZoomMax < 18
                    onClicked: { root.offlinePackDone = false; root.offlinePackZoomMax++ }
                }
                Item { Layout.fillWidth: true }
            }

            // 图层选择
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceLG
                ThemeCheckBox {
                    text: "普通地图"
                    checked: root.offlinePackRoadmap
                    enabled: !tileDownloader.downloading
                    onToggled: root.offlinePackRoadmap = checked
                }
                ThemeCheckBox {
                    text: "卫星影像"
                    checked: root.offlinePackSatellite
                    enabled: !tileDownloader.downloading
                    onToggled: root.offlinePackSatellite = checked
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
                    font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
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
                spacing: Theme.spaceMD
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: tileDownloader.downloading ? "取消" : "关闭"
                    implicitHeight: 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.border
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
                                             root.offlinePackSatellite,
                                             root.mapSourceFamily)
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
            spacing: Theme.spaceLG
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
                spacing: Theme.spaceMD
                Item { Layout.fillWidth: true }
                ActionButton {
                    id: exitCancelButton
                    text: "取消"
                    implicitHeight: root.touchMode ? 44 : 30
                    Layout.preferredWidth: 88
                    font.pixelSize: Theme.fontLabel
                    baseColor: Theme.border
                    onClicked: exitConfirmDialog.close()
                }
                // 危险侧主按钮用暗红系（与清除任务/删除航点同级惯例）。
                // 默认焦点给「取消」而不是这里 —— 回车误触的后果必须落在安全侧。
                ActionButton {
                    text: "确认退出"
                    implicitHeight: root.touchMode ? 44 : 30
                    Layout.preferredWidth: 96
                    font.pixelSize: Theme.fontLabel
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
                 : group === "link" ? root.chartLinkFields
                 : root.chartVibFields
        }

        function reassign(group, defs) {
            var copy = defs.slice()
            if (group === "alt") root.chartAltFields = copy
            else if (group === "volt") root.chartVoltFields = copy
            else if (group === "link") root.chartLinkFields = copy
            else root.chartVibFields = copy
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
            spacing: Theme.spaceMD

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
                    { key: "link", title: "链路 RSSI" },
                    { key: "vib",  title: "机体振动" }
                ]
                delegate: ColumnLayout {
                    id: cfgGroup
                    readonly property string groupKey: modelData.key
                    readonly property string groupTitle: modelData.title
                    Layout.fillWidth: true
                    spacing: Theme.spaceXS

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
                            spacing: Theme.spacePill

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
                                font.pixelSize: Theme.fontCaption
                                Layout.preferredWidth: root.touchMode ? 60 : Math.round(44 * uiScale)
                                baseColor: onL ? Theme.accent : Theme.border
                                onClicked: chartFieldConfigPopup.setAxis(
                                               cfgGroup.groupKey, index, "l")
                            }
                            ActionButton {
                                text: "右轴"
                                implicitHeight: root.szTiny
                                font.pixelSize: Theme.fontCaption
                                Layout.preferredWidth: root.touchMode ? 60 : Math.round(44 * uiScale)
                                baseColor: onR ? Theme.accent : Theme.border
                                onClicked: chartFieldConfigPopup.setAxis(
                                               cfgGroup.groupKey, index, "r")
                            }
                            ActionButton {
                                text: "关闭"
                                implicitHeight: root.szTiny
                                font.pixelSize: Theme.fontCaption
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
                font.pixelSize: Theme.fontLabel
                baseColor: Theme.border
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
            spacing: Theme.spaceMD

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
                spacing: Theme.spacePill
                // ThemeField：统一表单词汇（含悬停边框态）
                ThemeField {
                    id: profileNameField
                    Layout.fillWidth: true
                    placeholderText: "存档名（中文/字母/数字/连字符）"
                }
                ActionButton {
                    text: "保存当前配置"
                    implicitHeight: root.touchMode ? 44 : 28
                    font.pixelSize: Theme.fontCaption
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
                spacing: Theme.spaceXS
                model: chartProfilePopup.profiles
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                delegate: RowLayout {
                    width: profileList.width
                    spacing: Theme.spacePill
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
                        font.pixelSize: Theme.fontCaption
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
                        font.pixelSize: Theme.fontCaption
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
                font.pixelSize: Theme.fontLabel
                baseColor: Theme.border
                onClicked: chartProfilePopup.close()
            }
        }
    }
}
