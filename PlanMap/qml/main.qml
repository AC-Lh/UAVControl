import QtQuick 2.12
import QtQuick.Window 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12
import QtPositioning 5.12
import Qt.labs.settings 1.0
import "components"
import "components/Coords.js" as Coords
import "components/StatustextCn.js" as StatustextCn
import "components/VideoSource.js" as VideoSource
import "components/AlarmModel.js" as AlarmModel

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
    // 退出收口唯一入口（S-11）：Alt+F4 走 onClosing、顶栏「退出」走
    // Qt.quit()——后者不产生 Close 事件，onClosing 不会执行。清理必须
    // 抽成函数由两条路径共用，否则防抖窗口内的航线编辑不落盘、appClosing
    // 不置位、根级 Timer 在 C++ 上下文对象析构后继续回调。
    function beginShutdown() {
        root.appClosing = true
        chartTimer.stop()
        telemetryCoalesceTimer.stop()
        windowResTimer.stop()
        mapViewSaveTimer.stop()
        mapClickTimer.stop()
        lineRepaintTimer.stop()
        stickTimer.stop()
        // 草稿 flush（2026-10-27 航线 bug 修复）：防抖窗口（2s）内的
        // 最后编辑若不落盘，重启后恢复的是旧草稿——"删了航点重开又
        // 出现"的第二根因。空模型走 removeDraft（清空草稿语义）。
        if (draftTimer.running) {
            draftTimer.stop()
            root.saveDraft()
        }
    }
    onClosing: root.beginShutdown()
    property bool appClosing: false

    // 剪贴板辅助（UX-EF-05 地图右键「复制坐标」）：Qt 5.12 的 QML 没有
    // Clipboard API，TextEdit 的 selectAll()+copy() 是唯一内置路径。
    // 不显示、不占布局；主界面无裸 TextEdit（表单控件走 ThemeField）。
    TextEdit {
        id: clipboardHelper
        visible: false
        width: 0
        height: 0
        readOnly: true
    }
    function copyToClipboard(text) {
        clipboardHelper.text = String(text)
        clipboardHelper.selectAll()
        clipboardHelper.copy()
    }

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
    // 其余=WGS84，见 tileIsGcj）：瓦片按各自基准切图，瓦片网格/平移/缩放
    // 全部在瓦片空间里算才不漂；业务数据（机标/Home/航点/航线/轨迹）恒为
    // WGS84，只在投影边界经 wgsToTile / tileToWgs 转换。
    property real mapCenterLat: 39.9042
    property real mapCenterLon: 116.4074
    property int mapZoom: 15
    property real tileSize: 256
    // ---- 底图源（QGC 式多源，2026-11-05；2026-11-11 加 Bing/Google；
    // 2026-11-13 删 OSM 与天地图——OSM 境内可用性差，天地图需申请 tk，
    // 两者都增加配置负担且已被 Bing/Google 覆盖）----
    // "gaode_road" 高德路网 / "gaode_sat" 高德卫星 /
    // "google_road" Google 路网 / "google_sat" Google 卫星 /
    // "bing_road" Bing 路网 / "bing_sat" Bing 卫星。
    // 基准差异：高德瓦片是 GCJ-02（必须经 Coords 换算）；Bing、Google
    // 都是 WGS84 —— 瓦片空间 = 业务空间，投影边界恒等。
    // Bing 用 quadkey 寻址（virtualearth.net 经典免 key 端点），Google 用
    // 标准 XYZ；两者境内可达性不同——Bing 中国节点一般直连可用，Google
    // 境内通常需要代理网络，加载失败走瓦片重试显示空白格（真实状态）。
    // 2026-11-16 用户决策：六值收敛为"源 × 图层"两级视图——设置页只列
    // 三种源（高德/Google/Bing）下拉，地图工具列只在本源的路网/卫星两
    // 图层间切换，不再六态循环（S 键已删）。mapSource 仍是单一真相与
    // 持久化键，mapProvider/mapLayer 是它的只读派生。
    property string mapSource: "gaode_road"
    // 图源白名单：启动恢复/设置页请求经此校验，已退役源（osm/tianditu_*）
    // 的历史持久化值回退高德路网——不能让旧键把地图打成空白
    readonly property var mapSources: [
        "gaode_road", "gaode_sat",
        "google_road", "google_sat",
        "bing_road", "bing_sat"
    ]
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
    // "源"维度（三种瓦片后端）：设置页下拉三选一
    readonly property string mapProvider:
        mapSource === "google_road" || mapSource === "google_sat" ? "google"
      : mapSource === "bing_road"   || mapSource === "bing_sat"   ? "bing"
      :                                                              "gaode"
    // "图层"维度（两种）：地图工具列按钮只在本源这两层间切换
    readonly property string mapLayer:
        mapSource === "gaode_sat" || mapSource === "google_sat"
        || mapSource === "bing_sat" ? "sat" : "road"
    // 切源（设置页下拉）：保持当前图层，跨基准中心换算由 switchMapSource 收口
    function setMapProvider(p) {
        if (p !== "gaode" && p !== "google" && p !== "bing") return
        switchMapSource(p + "_" + mapLayer)
    }
    // 切图层（地图工具列）：只在本源的 路网 ⇄ 卫星 之间切换
    function toggleMapLayer() {
        switchMapSource(mapProvider + (mapLayer === "sat" ? "_road" : "_sat"))
    }
    // 切图源唯一入口（设置页下拉 / 地图图层按钮都走这里）。
    // 中心点数值依赖瓦片基准：高德是 GCJ-02，其余是 WGS84。直接
    // 改 mapSource 会把旧基准的中心数值当成新基准解释（北京约 150m/530m
    // 系统性偏移）——先折回 WGS84，切源后再落到新基准，视野不跳。
    function switchMapSource(src) {
        if (mapSources.indexOf(src) < 0) src = "gaode_road"   // 退役源回退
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
    // ---- 引导操作（2026-11-28，GUIDED）----
    // 地图指点飞行 / 兴趣点都走"显式选点模式 + 单击"两段式：
    // 工具列按钮进模式（防误触），单击地图取 WGS84 点，经 requestControl
    // 下发——确认层是会话勾选（逐条弹窗 2026-11-30 已删），与解锁/起飞
    // 同一条门禁，不绕过任何前置条件。
    // 底层报文：指点/改高/绕点 = SET_POSITION_TARGET_GLOBAL_INT（无 ACK），
    // 改速/ROI = COMMAND_LONG（ACK + 超时重发），见 GuidedControl。
    property bool guidedClickMode: false
    property bool roiPickMode: false
    property var guidedTargetPoint: null   // WGS84 {lat, lon}（地图标记）
    property var roiPoint: null
    property real pendingGuidedLat: 0
    property real pendingGuidedLon: 0
    property real pendingRoiLat: 0
    property real pendingRoiLon: 0
    // EF-05：地图右键「设为 Home」的待发坐标（requestControl("home") 消费）
    property real pendingHomeLat: 0
    property real pendingHomeLon: 0
    // 引导执行前置条件：仅作 UI 可达性提示，最终判定在 C++ 门禁
    readonly property bool guidedFlightReady:
        !!(vehicle && vehicle.armed && vehicle.flightMode === "GUIDED"
           && vehicle.gpsValid && vehicle.positionValid)
    property real guidedAlt: 10      // 引导高度（米）
    property real guidedSpeed: 5     // 引导速度（m/s）
    property real orbitRadius: 10    // 绕点半径（米）
    property bool joystickPanelOpen: false
    property bool joystickEnabled: false
    // ---- 遥控器 / 手柄（2026-11-30）----
    // 与虚拟摇杆共用同一个 10Hz MANUAL_CONTROL 发送器（见 joystickHost 的
    // stickTimer）：遥控器 enabled 且杆量离开中位（active）时由它接管，
    // 两个摇杆盘转为实时回显（interactive=false，不许鼠标抢写）；
    // 松杆回中即停发杆量（下发中位，不跳变）。
    readonly property bool rcDriving:
        Boolean(rcInput && rcInput.enabled && rcInput.connected && rcInput.active)
    property bool rcDroveLast: false      // 上一拍是遥控器在驱动（用于回显归中）
    property bool rcAxisPanelOpen: false  // 轴映射/轴监视展开（低频操作才展开）
    readonly property var rcAxisItems: ["X", "Y", "Z", "R", "U", "V",
                                        "X 反", "Y 反", "Z 反", "R 反", "U 反", "V 反"]
    readonly property var rcAxisFunctions: ["横滚", "俯仰", "油门", "偏航"]
    // 轴映射串解析成 4 段 {letter, invert}；非法段回落该功能的默认轴
    //（与 C++ RcInput::parseAxisMap 同一规则，QML 只做显示与回写）
    function rcAxisTokens() {
        var text = Boolean(rcInput) ? String(rcInput.axisMap) : "x,y,z,r"
        var parts = text.split(",")
        var tokens = []
        for (var i = 0; i < 4; ++i) {
            var t = String(parts.length > i ? parts[i] : "").trim().toLowerCase()
            var inv = t.charAt(0) === "-"
            var letter = inv ? t.substring(1) : t
            if (letter.length !== 1 || "xyzruv".indexOf(letter) < 0) {
                letter = "xyzr".charAt(i)
                inv = false
            }
            tokens.push({ letter: letter, invert: inv })
        }
        return tokens
    }
    function rcAxisComboIndex(fn) {
        var token = rcAxisTokens()[fn]
        var idx = "xyzruv".indexOf(token.letter)
        return (idx < 0 ? fn : idx) + (token.invert ? 6 : 0)
    }
    function setRcAxis(fn, comboIndex) {
        var tokens = rcAxisTokens()
        var idx = comboIndex % 6
        tokens[fn] = { letter: "xyzruv".charAt(idx), invert: comboIndex >= 6 }
        var parts = []
        for (var i = 0; i < 4; ++i)
            parts.push((tokens[i].invert ? "-" : "") + tokens[i].letter)
        appSettings.rcAxisMap = parts.join(",")
    }
    // 6 轴原始读数（归一化）：映射对不上时靠这行核对轴序
    function rcRawAxisText() {
        if (!Boolean(rcInput) || !rcInput.connected)
            return ""
        var axes = rcInput.rawAxes
        var letters = ["X", "Y", "Z", "R", "U", "V"]
        var out = []
        for (var i = 0; i < axes.length; ++i) {
            var v = Number(axes[i])
            out.push(letters[i] + (v >= 0 ? "+" : "−")
                     + Math.abs(v).toFixed(2))
        }
        return out.join("  ")
    }

    function requestGuidedTarget(lat, lon) {
        pendingGuidedLat = lat
        pendingGuidedLon = lon
        requestControl("guided", "")
    }
    function requestRoiPoint(lat, lon) {
        pendingRoiLat = lat
        pendingRoiLon = lon
        requestControl("roi", "")
    }

    property bool mapFullscreen: false
    property bool videoFullscreen: false
    property bool contentSwapped: false
    // UX-PS-07：记住最后视图（互换态 + 详情页签），开关在设置页
    onContentSwappedChanged: if (appSettings.rememberLastView)
                                 appSettings.lastContentSwapped = contentSwapped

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
    // 只读投影：当前机是 registry 的派生值，禁止命令式赋值（那会永久打断
    // 绑定，两套机制维护同一事实，2026-12-02 审查 S-23）
    readonly property var vehicle: (typeof vehicleRegistry !== "undefined")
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
    // PFD 基准档（2026-11-17 三行改版后 PFD 唯一消费方）：随右栏宽度
    // 三档伸展。三行改版把 PFD 移入第一行视频右侧，第一行高度优先贴合
    // 视频画幅，档位整体收一档（198/240 → 176/192）防挤压第一行。
    // 不再乘 uiScale：仪表内部字号随直径自适应，固定值在 4K@100% 下仍
    // 大于旧值 132×1.4=185。controlPanel 尺寸由 Layout 决定，不依赖
    // gaugeSize，无绑定循环。
    readonly property int  gaugeSize: controlPanel.width < 600 ? 150
                                    : controlPanel.width < 800 ? 176 : 192
    // PFD 高度 = gaugeSize × 1.25。2026-11-17 三行改版：PFD 移入第一行
    // 视频右侧竖向居中，档位整体收一档（198/240 → 176/192）——第一行
    // 高度优先贴合视频画幅，PFD 不再像旧仪表行那样铺满行宽。
    readonly property int  pfdHeight: Math.round(root.gaugeSize * 1.25)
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
    property string activeDroneLabel:
        activeDroneOnline ? ("飞机 " + vehicle.sysid) : "— 未连接"
    // 2026-10-26 路线 B 多链路：聚合刻度 0 未连接 / 1 监听中 / 2 已连接 / 3 丢失
    // 2026-12-03 UX-EM-07：case 3 文案由"链路丢失"收敛为"丢失"——顶栏
    // 丢失态有自己的整句（"○ 链路丢失 · 点击重启"），本属性被全屏安全条
    // 四态聚合以"链路 "前缀复用时"链路 链路丢失"是重复词。
    property string activeDroneLink: {
        switch (linkManager.linkState) {
        case 0: return "未连接"
        case 1: return "监听中"
        case 2: return "已连接"
        case 3: return "丢失"
        default: return "未知"
        }
    }
    property int activeDroneSysid:
        activeDroneOnline && vehicle ? vehicle.sysid : 0
    property real controlTakeoffAltitude: 10
    property string pendingControlAction: ""
    property string pendingControlMode: ""
    // UX-MI-02：最近一条控制命令的就地执行态（idle/pending/ok/fail），
    // 3s 后回落 idle；只影响按钮呈现，不改变任何门禁。
    property string controlFeedbackAction: ""
    property int controlFeedbackCode: 0
    function controlButtonState(action) {
        if (action !== controlFeedbackAction) return "idle"
        return controlFeedbackCode === 1 ? "pending"
             : controlFeedbackCode === 2 ? "ok"
             : controlFeedbackCode === 3 ? "fail" : "idle"
    }
    Timer {
        id: controlFeedbackReset
        interval: 3000
        onTriggered: {
            root.controlFeedbackCode = 0
            root.controlFeedbackAction = ""
        }
    }
    Connections {
        target: flightControl
        // StatusCode: 0 Idle / 1 Pending / 2 Succeeded / 3 Failed
        onStatusCodeChanged: {
            if (root.controlFeedbackAction === "") return
            var code = flightControl.statusCode
            if (code === 1) {
                root.controlFeedbackCode = 1
            } else if (code === 2 || code === 3) {
                root.controlFeedbackCode = code
                controlFeedbackReset.restart()
            }
        }
    }
    // 视觉自检二次确认（2026-12-03）：含 arm+takeoff，首次点击只进入待确认态
    property bool visionStartConfirm: false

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
        activeDroneOnline ? ("飞机 " + activeDroneSysid) : "未连接"

    function telemetryValue(valid, value, decimals) {
        if (!valid) return "—"
        var s = Number(value).toFixed(decimals)
        // 负零归一：-0.04 → "-0.0" 是舍入伪影，"负高度"读感误导
        //（视频左卡实测 -0.0 m；impeccable critique 2026-10-20）
        if (parseFloat(s) === 0) s = s.replace("-", "")
        return s
    }

    // 控制命令唯一入口（2026-11-30 确认层收敛）：
    // 确认只有一层 —— 「本会话内允许向已连接飞机发送控制指令」勾选
    // （controlConfirmCheck，换机/断链自动重置）。原先勾选之外每条命令再弹
    // 一次确认框，同一件事确认两遍；且应急机动（返航/降落/返航入槽）被
    // 弹窗拖慢，违反"逃生路径不许加塞"的约定。前置条件仍逐操作判定
    //（controlActionEnabled），执行前再判一次防双击/竞态。
    function requestControl(action, mode) {
        if (!controlActionEnabled(action))
            return
        pendingControlAction = action
        pendingControlMode = mode || ""
        root.executeConfirmedControl()
    }

    // 空中判定：优先用 EXTENDED_SYS_STATE，数据缺失时用相对高度兜底。
    // 决定"解锁"按钮是否进入"空中解锁"（C++ 侧发 force=21196）路径。
    function vehicleAirborne(v) {
        if (!v) return false
        if (v.landedStateValid) return v.landedState !== 1
        return v.altRel > 0.5
    }

    // 控制门禁单一策略（2026-12-03 重构）：enabled 与 reason 由同一处判定，
    // 避免两个 switch 条件镜像不同步（曾出现"按钮可点但提示不允许"的隐患）。
    // 返回 { enabled: bool, reason: string }；reason 仅在不允许时非空。
    function controlActionPolicy(action) {
        var v = root.vehicle
        // controlConfirmCheck 判空：窗口关闭的拆除序列里绑定仍会重估，
        // 此时控制区（含确认勾选框）已销毁，直接访问状态会刷 TypeError
        if (!flightControl.canControl)
            return { enabled: false, reason: flightControl.blockReason }
        if (!controlPanel || !controlPanel.confirmChecked)
            return { enabled: false, reason: "请先勾选控制确认" }
        if (!v)
            return { enabled: false, reason: "没有当前飞机" }

        switch (action) {
        case "arm":
            return v.armed
                ? { enabled: false, reason: "飞机已经解锁" }
                : { enabled: true, reason: "" }
        case "disarm":
            if (!v.armed)
                return { enabled: false, reason: "飞机尚未解锁" }
            if (!v.landedStateValid)
                return { enabled: false, reason: "等待有效的落地状态" }
            if (v.landedState !== 1)
                return { enabled: false, reason: "仅允许飞机在地面时上锁" }
            return { enabled: true, reason: "" }
        case "takeoff":
            if (!v.armed)
                return { enabled: false, reason: "起飞前需要先解锁" }
            if (v.flightMode !== "GUIDED")
                return { enabled: false, reason: "起飞前需要切换到 引导(GUIDED) 模式" }
            if (!v.gpsValid || !v.positionValid)
                return { enabled: false, reason: "起飞前需要有效 GPS 和位置" }
            if (root.controlTakeoffAltitude < 1 || root.controlTakeoffAltitude > 100)
                return { enabled: false, reason: "起飞高度必须在 1 到 100 米之间" }
            return { enabled: true, reason: "" }
        case "rtl":
            if (!v.armed)
                return { enabled: false, reason: "返航前需要先解锁" }
            if (!v.gpsValid)
                return { enabled: false, reason: "返航前需要有效 GPS" }
            if (!v.homeValid)
                return { enabled: false, reason: "返航前需要有效 Home 点" }
            return { enabled: true, reason: "" }
        case "land":
            return v.armed
                ? { enabled: true, reason: "" }
                : { enabled: false, reason: "降落前需要先解锁" }
        case "guided":
            if (!v.armed)
                return { enabled: false, reason: "指点飞行需要先解锁" }
            if (v.flightMode !== "GUIDED")
                return { enabled: false, reason: "指点飞行需要切换到 引导(GUIDED) 模式" }
            if (!v.gpsValid || !v.positionValid)
                return { enabled: false, reason: "指点飞行需要有效 GPS 和位置" }
            return { enabled: true, reason: "" }
        case "roi":
            return v.armed
                ? { enabled: true, reason: "" }
                : { enabled: false, reason: "设置兴趣点需要先解锁" }
        case "dock":
            // 返航入槽：飞机必须已在空中，且伴飞端在线
            if (!v.armed)
                return { enabled: false, reason: "返航入槽需要飞机已在空中" }
            if (!v.gpsValid || !v.positionValid)
                return { enabled: false, reason: "返航入槽需要有效 GPS 与位置" }
            if (!v.homeValid)
                return { enabled: false, reason: "返航入槽需要有效 Home（机槽）点" }
            if (!visionLink.connected)
                return { enabled: false, reason: "视觉伴飞端未连接（设置 → 图传 → 控制地址）" }
            return { enabled: true, reason: "" }
        case "mode":
            return { enabled: true, reason: "" }
        case "home":
            // EF-05：仅未解锁（空中改 Home 会让 RTL 目标跳变）且 GPS 有效
            if (v.armed)
                return { enabled: false, reason: "重设 Home 仅允许未解锁时" }
            if (!v.gpsValid)
                return { enabled: false, reason: "重设 Home 需要有效 GPS" }
            return { enabled: true, reason: "" }
        default:
            return { enabled: false, reason: "不支持的控制操作" }
        }
    }

    function controlActionEnabled(action) {
        return controlActionPolicy(action).enabled
    }

    function controlActionDisabledReason(action) {
        return controlActionPolicy(action).reason
    }

    function controlGateSummary() {
        var v = root.vehicle
        // PreArm/最近飞控失败原因优先（2026-12-03）：解锁被拒时操作员
        // 不必翻消息中心，控制区直接看到原因（与告警条同源）
        if (v && v.lastStatustext !== "" && v.statustextSeverity <= 4)
            return root.statustextCn(v.lastStatustext)
        // 链路未连接/busy 等 blockReason 态不在此重复——命令状态行
        // statusText 已承载同义文案（2026-10-23 用户截图反馈两行红字重复）。
        // 本行只留确认提示与逐操作前置条件。
        if (!flightControl.canControl)
            return ""
        if (!controlPanel || !controlPanel.confirmChecked)
            return "请先勾选控制确认"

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
        // 空中未解锁时明确提示这是强制恢复动力的高风险入口
        if (v && !v.armed && root.vehicleAirborne(v))
            reasons.unshift("空中解锁：强制恢复动力，仅在误上锁时使用")
        return reasons.join("；")
    }

    // 唯一执行收口：requestControl 直接调它（无弹窗）。首行仍复判
    // 勾选与逐操作前置条件——双保险，防双击/状态在两次求值之间变化。
    function executeConfirmedControl() {
        // 与 controlActionPolicy 同款判空：窗口关闭的拆除序列里控制区
        //（含确认勾选框）可能已销毁，直接读状态会抛 TypeError
        if (!controlPanel || !controlPanel.confirmChecked
                || !controlActionEnabled(pendingControlAction)) {
            pendingControlAction = ""
            pendingControlMode = ""
            return
        }
        root.controlFeedbackAction = pendingControlAction
        root.controlFeedbackCode = 1
        switch (pendingControlAction) {
        case "arm": flightControl.arm(); break
        case "disarm": flightControl.disarm(); break
        case "takeoff": flightControl.takeoff(controlTakeoffAltitude); break
        case "rtl": flightControl.rtl(); break
        case "land": flightControl.land(); break
        case "home":
            // EF-05：地图右键「设为 Home」，高度用当前 AMSL 兜底
            flightControl.setHome(pendingHomeLat, pendingHomeLon,
                                  root.vehicle ? root.vehicle.altMsl : 0)
            break
        case "guided":
            guidedControl.gotoLocation(pendingGuidedLat, pendingGuidedLon,
                                       root.guidedAlt)
            root.guidedTargetPoint = { lat: pendingGuidedLat,
                                       lon: pendingGuidedLon }
            break
        case "roi":
            guidedControl.roiLocation(pendingRoiLat, pendingRoiLon, 0)
            root.roiPoint = { lat: pendingRoiLat, lon: pendingRoiLon }
            break
        case "dock":
            // 视觉入槽全程由伴飞端编排（返航→对准→下降→LAND），
            // 地面站只做任务级开关（方案第 8 节），不重复制导。
            // 发送失败必须显示失败态，不能先报"已下发"再丢弃命令。
            if (!visionLink.startReturnDocking()) {
                root.controlFeedbackCode = 3
                controlFeedbackReset.restart()
            }
            break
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
        case "guided":
            return "指点飞行到 " + pendingGuidedLat.toFixed(5) + ", "
                   + pendingGuidedLon.toFixed(5) + "（高度 "
                   + root.guidedAlt.toFixed(0) + " 米）"
        case "roi":
            return "设置兴趣点 " + pendingRoiLat.toFixed(5) + ", "
                   + pendingRoiLon.toFixed(5)
        case "dock":
            return "返航入槽（RTL 返航到机槽上空，再视觉对准下降入槽）"
        case "home":
            return "重设 Home 到 " + pendingHomeLat.toFixed(5) + ", "
                   + pendingHomeLon.toFixed(5)
        case "mode": return "切换模式到 " + pendingControlMode
        default: return "执行控制"
        }
    }

    // 飞行控制按钮语义色：标题行 / 控制页 / 全屏安全条三处共用的唯一
    // 真相（impeccable critique 色级漂移项）。此前 armed 时标题行解锁钮
    // 变红、控制页同名钮恒绿——危险等级色标被拉平会脱敏"红色 = 紧急"
    // 的编码。降落归橙族：受控机动而非紧急事件。
    function controlActionButtonColor(action) {
        var armed = root.vehicle && root.vehicle.armed
        switch (action) {
        case "arm":     return armed ? Theme.dangerDeep : Theme.successDeep
        case "disarm":  return Theme.dangerDeep
        case "takeoff": return Theme.warningDeep
        case "rtl":     return Theme.cautionDeep
        case "land":    return Theme.cautionDeep
        case "dock":    return Theme.cautionDeep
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
                && root.vehicle.altRel <= appSettings.alarmLowAltM && !onGround)
    // 下降率：VFR_HUD climb 正 = 上升，着陆看的是 -climb
    readonly property bool hardDescent:
        landingPhase && Boolean(root.vehicle && root.vehicle.navigationValid)
        && root.vehicle.climbRate < -appSettings.alarmDescentRateMps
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
        // UX-EM-02：接地后弹任务小结卡（非模态、可关闭）
        missionSummaryPopup.open()
    }

    // UX-EM-02：任务小结（数据来自既有 chartSamples/landingSummary/消息计数，
    // 不新增遥测解析；样本窗只有 15 min，超时按“—/窗内”口径展示）。
    function missionSummaryRows() {
        var rows = []
        rows.push(["接地摘要", root.landingSummary !== "" ? root.landingSummary : "—"])
        var dur = "—", maxAlt = "—", maxSpd = "—"
        if (chartSamples.length > 1) {
            var first = chartSamples[0], last = chartSamples[chartSamples.length - 1]
            if (first.t > 0 && last.t >= first.t)
                dur = Math.max(1, Math.round((last.t - first.t) / 1000)) + " s（窗内）"
            var a = -Infinity, s = -Infinity
            for (var i = 0; i < chartSamples.length; ++i) {
                var smp = chartSamples[i]
                if (smp.alt !== null && smp.alt !== undefined && isFinite(smp.alt))
                    a = Math.max(a, smp.alt)
                if (smp.spd !== null && smp.spd !== undefined && isFinite(smp.spd))
                    s = Math.max(s, smp.spd)
            }
            if (isFinite(a)) maxAlt = a.toFixed(1) + " m"
            if (isFinite(s)) maxSpd = s.toFixed(1) + " m/s"
        }
        rows.push(["窗内时长", dur])
        rows.push(["最大相对高度", maxAlt])
        rows.push(["最大地速", maxSpd])
        rows.push(["本次消息", messageModel.count + " 条"])
        return rows
    }
    function exportMissionSummary() {
        if (!chartExporter) return
        var path = chartExporter.defaultDir()
                   + "/flight_summary_"
                   + Qt.formatDateTime(new Date(), "yyyyMMdd_HHmmss") + ".csv"
        var rows = root.missionSummaryRows()
        var ok = chartExporter.exportCsv(path, ["项目", "数值"], rows)
        root.pushMessage(ok ? "任务小结已导出：" + path : "任务小结导出失败：" + chartExporter.lastMessage,
                         ok ? "info" : "warn", "command")
    }

    // ---- UX-ER-08：一键诊断包（脱敏 JSON）----
    // 复用 ChartExporter.exportProfile 落盘（文档/PlanMap/diagnostics_*.json）。
    // 内容只含"排障需要的状态"，**不含坐标轨迹/图像/地址凭据**：
    //   · 设置只导出非敏感项（主题/字号/密度/阈值/底图源/时间窗）；
    //   · deviceHost / visionEndpoint / 图传 URL / 路径一律不导出；
    //   · 消息文本为飞控/告警原文（可能含航点编号，不含坐标串）。
    function exportDiagnosticsBundle() {
        if (!chartExporter) return
        var s = appSettings
        var v = root.vehicle
        var alarms = []
        for (var a = 0; a < alarmModel.count; ++a)
            alarms.push(alarmModel.get(a).text)
        var msgs = []
        var n = Math.min(30, messageModel.count)
        for (var i = 0; i < n; ++i) {
            var m = messageModel.get(i)
            msgs.push({ time: m.time, level: m.level, kind: m.kind, text: m.text })
        }
        var bundle = {
            generatedAt: Qt.formatDateTime(new Date(), "yyyy-MM-dd HH:mm:ss"),
            app: { name: Qt.application.name, version: Qt.application.version },
            settings: {
                themeMode: s.themeMode,
                dataTextScale: s.dataTextScale,
                uiDensity: Math.max(0, Math.min(2, s.uiDensity)),
                touchModeOverride: s.touchModeOverride,
                reduceMotion: s.reduceMotion,
                mapSource: root.mapSource,
                chartWindowSec: root.chartWindowSec,
                fleetLowBatteryPct: s.fleetLowBatteryPct,
                alarmDescentRateMps: s.alarmDescentRateMps,
                alarmLowAltM: s.alarmLowAltM,
                alarmHomeDistM: s.alarmHomeDistM,
                rememberMapView: s.rememberMapView,
                rememberLastView: s.rememberLastView
            },
            link: { state: linkManager.linkState,
                    reconnectAttempt: linkManager.reconnectAttempt,
                    reconnectRecovered: linkManager.reconnectRecovered },
            video: { streaming: videoStream.streaming,
                     transport: videoStream.transport,
                     bitrateKbps: videoStream.bitrateKbps,
                     lossPct: videoStream.packetLossPercent,
                     latencyMs: videoStream.latencyMs,
                     failureKind: videoStream.failureKind },
            vision: { connected: visionLink.connected,
                      phase: visionLink.phase,
                      taskActive: visionLink.taskActive },
            vehicle: v ? {
                sysid: v.sysid, flightMode: v.flightMode, armed: v.armed,
                gpsFixType: v.gpsFixType, satellites: v.satellitesVisible,
                batteryRemaining: v.batteryRemaining, altRel: v.altRel,
                homeDistance: v.homeDistance
            } : null,
            session: { startMs: root.flightSessionStartMs,
                       endMs: root.flightSessionEndMs,
                       active: root.flightSessionActive },
            preflightGaps: root.missionReadyGaps(),
            alarms: alarms,
            messages: msgs
        }
        var name = "diagnostics_" + Qt.formatDateTime(new Date(), "yyyyMMdd_HHmmss")
        var ok = chartExporter.exportProfile(name, bundle)
        root.pushMessage(ok
                         ? "诊断包已导出：" + name + ".json（脱敏）"
                         : "诊断包导出失败：" + chartExporter.lastMessage,
                         ok ? "info" : "warn", "command")
    }

    // ---- 本次飞行会话（UX-EF-08）----
    // 会话边界 = 解锁 → 上锁（地面通电不开始）；只读投影，不参与任何数据
    // 写入。消息中心与录像列表按它做"本次飞行"筛选；掉线/切机不清会话，
    // 上锁才封口（复盘时仍能看到刚结束的这一架次）。
    property double flightSessionStartMs: 0
    property double flightSessionEndMs: 0
    readonly property bool flightSessionActive:
        flightSessionStartMs > 0 && flightSessionEndMs === 0
    function trackFlightSession(armed) {
        if (armed) {
            if (flightSessionStartMs === 0 || flightSessionEndMs > 0) {
                flightSessionStartMs = Date.now()
                flightSessionEndMs = 0
            }
        } else if (flightSessionStartMs > 0 && flightSessionEndMs === 0) {
            flightSessionEndMs = Date.now()
        }
    }
    Connections {
        target: root.vehicle
        ignoreUnknownSignals: true
        // armed 的 NOTIFY 是 heartbeatChanged（VehicleState 无独立信号），
        // 心跳 1Hz 重入；trackFlightSession 对"仍已解锁/仍已上锁"是幂等的
        onHeartbeatChanged: root.trackFlightSession(root.vehicle ? root.vehicle.armed : false)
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
        root.applyAlarmRows(root.buildAlarmRows())
        root.refreshStatustextTimeline()
    }

    // CQ-2（2026-12-04）：告警行条件/顺序/级别移入 AlarmModel.js，
    // main.qml 只负责把语义行套上 alarmLine 模板。该 JS 由
    // tst_mapqml::alarmModelRuntimeProbe 真实例化验证，不靠源码文本。
    function buildAlarmRows() {
        var v = root.vehicle
        var specs = AlarmModel.build({
            vehicle: v,
            linkState: linkManager.linkState,
            batteryLowPct: appSettings.fleetLowBatteryPct,
            homeAlarmM: appSettings.alarmHomeDistM,
            descentRateMps: appSettings.alarmDescentRateMps,
            hardDescent: root.hardDescent,
            onGround: root.onGround,
            wasAirborne: root._wasAirborne,
            statustext: (v && v.lastStatustext !== "")
                    ? root.statustextCn(v.lastStatustext) : "",
            statustextSeverity: v ? v.statustextSeverity : 99
        })
        var rows = []
        for (var i = 0; i < specs.length; ++i) {
            var s = specs[i]
            rows.push({
                text: root.alarmLine(s.object, s.cause, s.consequence, s.action),
                level: s.level
            })
        }
        return rows
    }

    function applyAlarmRows(alarmRows) {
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

        // 时间线 diff：新出现记“出现”，消失记“恢复”。
        var currentKeys = []
        var alarmLevels = {}
        for (var ai = 0; ai < alarmRows.length; ++ai) {
            currentKeys.push(alarmRows[ai].text)
            alarmLevels[alarmRows[ai].text] = alarmRows[ai].level
        }
        for (var aj = 0; aj < currentKeys.length; ++aj) {
            if (root.lastAlarmKeys.indexOf(currentKeys[aj]) < 0) {
                root.pushMessage(currentKeys[aj],
                                 alarmLevels[currentKeys[aj]] || "warn",
                                 "alarm", false)
                root.noteAlarmSound(currentKeys[aj],
                                    alarmLevels[currentKeys[aj]] || "warn")
            }
        }
        for (var ak = 0; ak < root.lastAlarmKeys.length; ++ak) {
            if (currentKeys.indexOf(root.lastAlarmKeys[ak]) < 0)
                root.pushMessage(root.lastAlarmKeys[ak], "info", "alarm", true)
        }
        root.lastAlarmKeys = currentKeys

        // 致命告警键集合：从本次收集行直接取，不依赖 ListModel。
        root.fatalAlarmKeys = []
        for (var fi = 0; fi < alarmRows.length; ++fi) {
            if (alarmRows[fi].level === "fatal")
                root.fatalAlarmKeys.push(alarmRows[fi].text)
        }
    }

    function refreshStatustextTimeline() {
        var v = root.vehicle
        if (!v) return
        // 飞控 statustext 历史入时间线：同文本重发去重，滑出不伪造“恢复”。
        var stHistory = v.statustextHistory
        for (var ah = 0; ah < stHistory.length; ++ah) {
            var st = stHistory[ah]
            if (st.severity > 4)
                continue
            var stCn = root.statustextCn(st.text)
            if (root.statustextTimelineKeys.indexOf(stCn) < 0) {
                root.statustextTimelineKeys.push(stCn)
                root.pushMessage(stCn, st.severity <= 2 ? "fatal" : "warn",
                                 "statustext", false)
            }
        }
    }

    // Connections 用 Qt 5.12 的隐式 onXxx 属性语法。
    // 注意：function onXxx() 函数语法是 Qt 5.15 才加入的，5.12 下会
    // **静默失效**（不报错也不连信号）——曾因此导致航线编辑不重绘、
    // 遥测模型停更。Qt 6 迁移时需统一改为 function 语法（见迁移清单）。
    Connections {
        target: flightControl
        onStateChanged: {
            // 已发出的飞行命令成功/失败（Pending→Succeeded/Failed 边沿，
            // 门禁拒绝不算——那类"失败"从未上线）进消息中心：命令结果与
            // 遥测告警同属复盘证据链，此前只活在 10px 状态行里，一闪而过
            var code = flightControl.statusCode
            if (code === 3 && root._lastFlightStatusCode === 1) {
                root.pushMessage("飞控命令失败：" + flightControl.statusText,
                                 "warn", "command", false)
            } else if (code === 2 && root._lastFlightStatusCode === 1) {
                root.pushMessage("飞控命令：" + flightControl.statusText,
                                 "info", "command", false)
            }
            root._lastFlightStatusCode = code
        }
    }
    Connections {
        target: missionControl
        onStateChanged: {
            // 任务上传/下载结果入消息中心（1=进行中 → 2=成功 / 3=失败）。
            // 三个方向各自独立枚举，按边沿分别记录，不互相踩踏。
            var up = missionControl.uploadState
            if (up === 2 && root._lastMissionUploadState === 1) {
                root.pushMessage("任务上传成功：" + missionControl.statusText,
                                 "info", "command", false)
            } else if (up === 3 && root._lastMissionUploadState === 1) {
                root.pushMessage("任务上传失败：" + missionControl.statusText,
                                 "warn", "command", false)
            }
            root._lastMissionUploadState = up

            var down = missionControl.downloadState
            if (down === 2 && root._lastMissionDownloadState === 1) {
                root.pushMessage("任务下载成功：" + missionControl.statusText,
                                 "info", "command", false)
            } else if (down === 3 && root._lastMissionDownloadState === 1) {
                root.pushMessage("任务下载失败：" + missionControl.statusText,
                                 "warn", "command", false)
            }
            root._lastMissionDownloadState = down
        }
    }
    Connections {
        target: vehicleRegistry
        onCurrentChanged: {
            // 绑定已覆盖 vehicle 本身，这里只做会话隔离副作用
            // 曲线缓冲按飞机会话隔离：上一架的历史画在新机的图里是假趋势
            root.clearChartSamples()
            root.refreshTelemetryModels()
            // 控制确认框会话级重置（critique 效率项）：换机即换会话——
            // 勾选不再每条命令重置（那只是高频路径的摩擦税），但换机
            // 必须重新确认，防"旧机确认习惯直接套到新机"
            if (controlPanel)
                controlPanel.confirmChecked = false
            // 着陆摘要按飞机会话隔离：上一架的接地记录不能挂到新机上
            root._landingRecorded = false
            root._wasAirborne = false
            root.landingSummary = ""
        }
        onVehiclesChanged: {
            root.refreshTelemetryModels()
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
            // 控制确认框会话级重置：聚合链路离开已连接（非 2）
            // 即会话结束，重连后需重新勾选确认
            if (linkManager.linkState !== 2 && controlPanel)
                controlPanel.confirmChecked = false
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

    // 飞控 STATUSTEXT 汉化（2026-11-27 用户需求）：词典命中显示中文，
    // 未命中保留英文原文（不编造含义）。词典单一真相在
    // components/StatustextCn.js；"Mode XXX" 里的模式名复用 modeCn，
    // 不在词典里复制第二份模式中文表。
    function statustextCn(text) {
        if (!text)
            return text
        if (String(text).indexOf("Mode ") === 0)
            return "已切换模式：" + root.modeCn(String(text).substring(5))
        return StatustextCn.translate(text)
    }

    // 告警文案统一模板（EM-03，2026-12-03）：
    //   [对象]：[原因/当前值]，[后果]；建议[动作]。
    // 只用于本机生成的告警；飞控 STATUSTEXT 保留原意翻译，动作在调用处补。
    // 新增告警一律走这里，避免又回到"只有名词、没有下一步"的旧文案。
    function alarmLine(objectName, cause, consequence, action) {
        var text = objectName + "：" + cause
        if (consequence !== "")
            text += "，" + consequence
        if (action !== "")
            text += "；建议" + action
        return text
    }

    // UX-EM-04：可配声音提示（默认仅致命）。
    // 单一入口：refreshTelemetryModelsNow 算出本轮活跃告警后调用一次；
    //   · 档位：0 关闭 / 1 仅致命 / 2 全部（设置页「通用→告警」）；
    //   · 去重：同一告警文本 30s 内最多响一次（PreArm 连发/遥测抖动不轰炸）；
    //   · 伴飞端 VLS 阶段是 INFO（severity 6）本就进不了 alarmRows，天然静音；
    //   · 试听走 previewAlertSound()，与档位无关（用户显式动作）。
    property var alarmSoundAt: ({})
    property int alarmSoundCount: 0
    // 只在"告警新出现"时调用（恢复不响）；level 由告警构造处给出。
    function noteAlarmSound(text, level) {
        var mode = appSettings.soundAlerts
        if (mode <= 0 || typeof alertSound === "undefined" || !alertSound)
            return
        if (mode === 1 && level !== "fatal")
            return
        var now = Date.now()
        var last = alarmSoundAt[text] || 0
        if (now - last < 30000)
            return
        alarmSoundAt[text] = now
        alarmSoundCount++
        alertSound.play(level === "fatal" ? 2 : 1)
    }
    function previewAlertSound() {
        if (typeof alertSound === "undefined" || !alertSound)
            return
        alertSound.play(2)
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

    // 左端豁免带（S-08，2026-12-02 审查）：主界面按顶栏"链路丢失/未连接 ·
    // 点击重启"可点文本的实际右缘计算（顶栏内几何，见 TopBar.qml）；
    // 设置页覆盖时按「‹ 返回」右缘计算（后者随 screenScale 缩放，固定
    // 96px 在 1.4 档会被按钮越过）。
    // 右端豁免带（顶栏徽章/告警条/视觉 chip 宽度累加）由 TopBar 实算，
    // 根对象只保留 main.cpp 回调用的同名转发（见下方函数）。
    function syncCaptionExcludeLeft() {
        if (typeof framelessHelper === "undefined") return
        var left = 0
        if (settingsPage.visible) {
            left = Math.round(settingsPage.captionExcludeLeft)
        } else {
            left = Math.round(topBar.captionExcludeLeft())
        }
        framelessHelper.setCaptionExcludeLeft(left)
    }

    // 右端豁免带（顶栏徽章/告警条/视觉 chip 宽度累加）实算在 TopBar 内。
    // main.cpp 在 setCaptionExcludeRight(76) 之后按本名回调一次，因此根
    // 对象必须提供同名转发入口——此前只有组件内有该函数，启动日志会报
    // "No such method"，且初始豁免带停在 76（顶栏可点项点击被吞）。
    function syncAlarmBarCaptionExclude() {
        topBar.syncAlarmBarCaptionExclude()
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

    // UX-EM-01：起飞前“就绪”聚合（只读呈现，不新增门禁）。
    // 数传/图传/视觉三路 + 预检必需项，缺口逐项列出。
    function missionReadyGaps() {
        var gaps = []
        if (linkManager.linkState !== 2) gaps.push("数传链路")
        if (!videoStream.streaming) gaps.push("图传")
        if (!visionLink.connected) gaps.push("视觉伴飞端")
        var checks = preflightChecks()
        for (var i = 0; i < checks.length; ++i)
            if (checks[i].required && !checks[i].ok) gaps.push(checks[i].name)
        return gaps
    }
    readonly property bool missionReady: missionReadyGaps().length === 0

    // UX-EF-02：命令面板动作注册表（单一清单；执行仍走既有门禁函数）。
    property var commandRecentIds: []
    function commandRegistry() {
        return [
            { id: "video.a", name: "切换到带框主图传", keys: "Ctrl+1",
              enabled: root.videoPresetUrlForRole("A") !== "",
              run: function() { var u = root.videoPresetUrlForRole("A"); if (u) root.switchVideoPreset(u) } },
            { id: "video.record", name: "开始 / 停止录像", keys: "Ctrl+R",
              enabled: videoStream.streaming && videoStream.decoderAvailable,
              run: function() { root.toggleVideoRecording() } },
            { id: "message.open", name: "打开消息中心", keys: "Ctrl+M",
              enabled: true,
              run: function() { topBar.toggleMessageCenter() } },
            { id: "connection.center", name: "打开接入中心（三路一键接入）", keys: "",
              enabled: true,
              run: function() { root.openConnectionCenter() } },
            { id: "onboarding.restart", name: "重新运行首次接入向导", keys: "",
              enabled: true,
              run: function() { root.restartOnboarding() } },
            { id: "diagnostics.export", name: "导出诊断包（脱敏 JSON）", keys: "",
              enabled: chartExporter !== null && chartExporter !== undefined,
              run: function() { root.exportDiagnosticsBundle() } },
            { id: "view.fullscreen", name: "切换全屏（地图 / 视频）", keys: "F",
              enabled: true,
              run: function() {
                  if (root.contentSwapped) root.videoFullscreen = !root.videoFullscreen
                  else root.mapFullscreen = !root.mapFullscreen
              } },
            { id: "view.measure", name: "测距工具开关", keys: "M",
              enabled: true,
              run: function() { root.measureMode = !root.measureMode
                                if (!root.measureMode) root.clearMeasure() } },
            { id: "mission.save", name: "保存当前航线", keys: "Ctrl+S",
              enabled: true,
              run: function() { root.doSaveMission() } },
            { id: "settings.open", name: "打开系统设置", keys: "",
              enabled: true,
              run: function() { settingsPage.openPage() } },
            { id: "preflight.list", name: "查看起飞前检查清单", keys: "",
              enabled: true,
              run: function() { preflightBadge.openList() } },
            { id: "vision.focus", name: "聚焦视觉任务控制区", keys: "",
              enabled: true,
              run: function() { root.focusControlArea() } },
            { id: "app.exit", name: "退出地面站", keys: "",
              enabled: true,
              run: function() { exitConfirmDialog.open() } }
        ]
    }
    function commandRows(query) {
        var q = String(query === undefined ? "" : query).trim().toLowerCase()
        var all = root.commandRegistry()
        var rows = []
        for (var i = 0; i < all.length; ++i) {
            if (q === "" || all[i].name.toLowerCase().indexOf(q) >= 0
                    || all[i].keys.toLowerCase().indexOf(q) >= 0)
                rows.push(all[i])
        }
        if (q === "") {
            var recent = root.commandRecentIds
            rows.sort(function(a, b) {
                var ia = recent.indexOf(a.id), ib = recent.indexOf(b.id)
                if (ia < 0) ia = 999
                if (ib < 0) ib = 999
                return ia - ib
            })
        }
        return rows
    }
    function runCommand(id) {
        var all = root.commandRegistry()
        for (var i = 0; i < all.length; ++i) {
            if (all[i].id !== id) continue
            if (!all[i].enabled) return
            var list = root.commandRecentIds.slice()
            var at = list.indexOf(id)
            if (at >= 0) list.splice(at, 1)
            list.unshift(id)
            root.commandRecentIds = list.slice(0, 5)
            all[i].run()
            return
        }
    }

    // UX-ER-01：首次运行向导（三步接入；退出入口在“关于”页/命令面板）
    function restartOnboarding() {
        appSettings.onboardingDone = false
        onboardingWizard.openWizard()
    }

    // UX-EF-01：接入中心（三路聚合；动作仍走既有入口）。
    function openConnectionCenter() {
        connectionCenter.openCenter()
    }
    function connectionCenterConnectAll() {
        connectionCenter.failedStep = 0
        connectionCenter.step = 1
        linkManager.restartAll()
        connectionStepTimer.restart()
    }
    function advanceConnectionCenterStep() {
        if (connectionCenter.step === 1) {
            if (linkManager.linkState !== 2) {
                connectionCenter.failedStep = 1
                connectionCenter.step = 0
                return
            }
            connectionCenter.step = 2
            if (!videoStream.streaming) root.toggleVideoConnection()
            connectionStepTimer.restart()
        } else if (connectionCenter.step === 2) {
            if (!videoStream.streaming) {
                connectionCenter.failedStep = 2
                connectionCenter.step = 0
                return
            }
            connectionCenter.step = 3
            if (!visionLink.connected) visionLink.connectToService()
            connectionStepTimer.restart()
        } else if (connectionCenter.step === 3) {
            if (!visionLink.connected)
                connectionCenter.failedStep = 3
            connectionCenter.step = 0
        }
    }
    Timer {
        id: connectionStepTimer
        interval: 3000
        onTriggered: root.advanceConnectionCenterStep()
    }

    // 图传连接/断开唯一逻辑入口（视频区快捷按钮共用一套行为）。
    // 已连接断开；未连接时有保存配置一键直连（同址记到当前飞机名下），
    // 无保存地址时跳「系统设置 → 图传」——地址/传输模式/预设只在那里配
    //（2026-11-13 用户要求：图传配置统一收起，顶栏不再留配置按钮）。
    function toggleVideoConnection() {
        if (videoStream.streaming) {
            videoStream.stop()
        } else if (appSettings.videoLastUrl !== "") {
            videoStream.transport = appSettings.videoLastTransport
            const url = root.expandVideoUrl(appSettings.videoLastUrl)
            videoStream.start(url)
            root.saveFleetVideoUrl(root.activeDroneSysid, url)
        } else {
            settingsPage.openPage("video")
        }
    }

    // 图传录像开关唯一逻辑入口（视频区录制按钮与 Ctrl+R 共用）。
    // 无流或解码库不可用时按钮不可见，快捷键同样保持无动作。
    function toggleVideoRecording() {
        if (!videoStream.streaming || !videoStream.decoderAvailable) return
        videoRecButton.recSeconds = 0
        if (videoStream.recorder.recording)
            videoStream.recorder.stop()
        else
            videoStream.recorder.start()
    }

    // G1（2026-12-03）：图传预设一键切换——视频区「图传源」chip 选中即调用。
    // 纯动作，不是配置层：地址/预设的增删改仍在「系统设置 → 图传」。
    // 不写 appSettings.videoLastUrl（"上次连接"口径由设置页保存维护），
    // 只把实际地址记到当前飞机名下（切机自动接入沿用同一记忆）。
    // ---- 场景预设（UX-PS-02）----
    // 只写既有设置键 / 走既有入口，不新增第二套配置模型；应用后全部仍可
    // 手动改（预设是起点不是锁）。图传只切已有 A/B 角色预设，找不到就
    // 保持当前流（不造地址）。
    function applyScenePreset(key) {
        if (key === "inspect") {            // 巡检：卫星底图 + 5 分钟窗（视频沿用当前带框主流）
            root.switchMapSource("gaode_sat")
            root.applyChartWindowSec(300)
        } else if (key === "survey") {      // 测绘：路网底图 + 原始 A + 15 分钟窗
            root.switchMapSource("gaode_road")
            root.applyChartWindowSec(900)
            var aUrl = root.videoPresetUrlForRole("A")
            if (aUrl !== "") root.switchVideoPreset(aUrl)
        } else if (key === "demo") {        // 演示：深色 + 大字 + 完整动效
            appSettings.themeMode = 0
            Theme.setPalette(0)
            appSettings.dataTextScale = 2
            appSettings.reduceMotion = false
        }
    }

    function switchVideoPreset(presetUrl) {
        if (!presetUrl) return
        const url = root.expandVideoUrl(presetUrl)
        videoStream.start(url)
        root.saveFleetVideoUrl(root.activeDroneSysid, url)
        root.recordVideoPresetUse(presetUrl)
    }
    // 当前流命中的预设名（chip 文案）；未命中返回空串。
    // 比较用展开后的地址：预设存的是 {host} 模板，sourceUrl 是实际 URL。
    function videoPresetName() {
        var list = root.videoPresets()
        for (var i = 0; i < list.length; ++i) {
            if (list[i] && root.expandVideoUrl(list[i].url) === videoStream.sourceUrl)
                return list[i].name
        }
        return ""
    }

    // ---- 图传预设角色解析（G10 / UX-EF-03）----
    // 预设允许用户改名/改地址，快捷键不能按"第几个"硬编码。按默认组播
    // 地址识别，再退回名称关键词；匹配不到返回空串——宁可不动作，也不误切。
    // 2026-12-07 单路带框流：B 路 7009 已退役，只保留 A/主流角色。
    function videoPresetUrlForRole(role) {
        if (role !== "A") return ""
        var list = root.videoPresets()
        var keys = ["239.255.42.22:57008", "225.0.0.22:7008", "原始 A", "原始A", "带框主流"]
        for (var k = 0; k < keys.length; ++k) {
            for (var i = 0; i < list.length; ++i) {
                var u = (list[i] && list[i].url) ? String(list[i].url) : ""
                var n = (list[i] && list[i].name) ? String(list[i].name) : ""
                if (u.indexOf(keys[k]) >= 0 || n.indexOf(keys[k]) >= 0)
                    return list[i].url
            }
        }
        return ""
    }

    // G4（2026-12-03）：顶栏视觉状态 chip 点击 → 聚焦控制区。
    // 视觉阶段步骤条在控制卡左栏「飞行状态」（VisionStatusBlock），
    // 任务开关在右栏「控制操作」——同一张卡的两栏。控制行内容超高时
    // （controlFlick 滚动兜底）先滚到步骤条，操作员不必自己找。
    // 伴飞端离线时步骤条整块隐藏，改为打开设置页「图传」分类里的
    // 视觉伴飞端地址（既有配置入口，不新增配置层）。
    // 滚动算式随控制区组件走（2026-12-14 拆分）：controlFlick 与
    // visionStatusBlock 都是组件内部 id，主文件只见 focusVisionBlock()。
    function focusControlArea() {
        if (!visionLink.connected) {
            settingsPage.openPage("video")
            return
        }
        controlPanel.focusVisionBlock()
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
    // OSM 瓦片 WGS84 恒等。业务坐标画到地图容器：先 WGS84→瓦片基准，再走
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

    // ---- 底图瓦片 URL（QGC 式多源）----
    // 高德路网/卫星四子域轮换；Google 标准 XYZ（mt 子域，境内通常需代理）；
    // Bing quadkey 寻址（virtualearth.net 经典免 key 端点，r=路网 png /
    // a=影像 jpeg）。OSM 与天地图已退役（2026-11-13）。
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

    // 当前时间窗内的样本切片（负索引取尾部）；图表与窗说明都消费它。
    // UX-EF-08：开启“本次飞行”后进一步裁到会话起点之后（0 = 无会话时
    // 该开关不生效，按钮也不显示）。
    property bool chartSessionOnly: false
    readonly property var chartWindowedSamples: {
        var out = chartSnapshot.slice(Math.max(0,
            chartSnapshot.length - chartWindowSec * 2))
        if (!chartSessionOnly || flightSessionStartMs <= 0)
            return out
        var cut = []
        for (var i = 0; i < out.length; ++i) {
            if (Number(out[i].t) >= flightSessionStartMs)
                cut.push(out[i])
        }
        return cut
    }

    // ---- 曲线序列定义（自定义指标的单一真相）----
    // 曲线页三张图与"指标配置"弹窗、Qt.labs.settings 持久化三方共用。
    // enabled/axis 可被用户改（配置弹窗/图例开关），key/name/color/unit 固定。
    // 图表实例绑定此属性（不写内联数组）——否则配置改了曲线不跟。
    property var chartAltFields: [
        { key: "alt",  name: "高度", colorKey: "series0", color: Theme.seriesPalette[0], unit: "m",   axis: "l" },
        { key: "spd",  name: "地速", colorKey: "series1", color: Theme.seriesPalette[1], unit: "m/s", axis: "r" },
        { key: "climb",name: "升降", colorKey: "series2", color: Theme.seriesPalette[2], unit: "m/s", axis: "r" }
    ]
    property var chartVoltFields: [
        { key: "volt", name: "电压", colorKey: "series3", color: Theme.seriesPalette[3], unit: "V", axis: "l" },
        { key: "rem",  name: "剩余", colorKey: "series2", color: Theme.seriesPalette[2], unit: "%", axis: "r" }
    ]
    property var chartLinkFields: [
        { key: "rssi",    name: "RSSI", colorKey: "series0", color: Theme.seriesPalette[0], unit: "%", axis: "l" },
        { key: "remrssi", name: "远端", colorKey: "series5", color: Theme.seriesPalette[5], unit: "%", axis: "r" }
    ]
    // L3 机体振动：VIBRATION 三轴原值（m/s²）。序列色用色板前三位
    //（序列色是身份编码，振动三轴不需要语义色联想）
    property var chartVibFields: [
        { key: "vibx", name: "X", colorKey: "series0", color: Theme.seriesPalette[0], unit: "m/s²", axis: "l" },
        { key: "viby", name: "Y", colorKey: "series1", color: Theme.seriesPalette[1], unit: "m/s²", axis: "l" },
        { key: "vibz", name: "Z", colorKey: "series2", color: Theme.seriesPalette[2], unit: "m/s²", axis: "l" }
    ]
    // UX-MI-08：序列配置“恢复默认”基准（只读；用户改轴/开关不回写这里）。
    property var chartAltDefaults: [
        { key: "alt",  name: "高度", colorKey: "series0", unit: "m",   axis: "l" },
        { key: "spd",  name: "地速", colorKey: "series1", unit: "m/s", axis: "r" },
        { key: "climb",name: "升降", colorKey: "series2", unit: "m/s", axis: "r" }
    ]
    property var chartVoltDefaults: [
        { key: "volt", name: "电压", colorKey: "series3", unit: "V", axis: "l" },
        { key: "rem",  name: "剩余", colorKey: "series2", unit: "%", axis: "r" }
    ]
    property var chartLinkDefaults: [
        { key: "rssi",    name: "RSSI", colorKey: "series0", unit: "%", axis: "l" },
        { key: "remrssi", name: "远端", colorKey: "series5", unit: "%", axis: "r" }
    ]
    property var chartVibDefaults: [
        { key: "vibx", name: "X", colorKey: "series0", unit: "m/s²", axis: "l" },
        { key: "viby", name: "Y", colorKey: "series1", unit: "m/s²", axis: "l" },
        { key: "vibz", name: "Z", colorKey: "series2", unit: "m/s²", axis: "l" }
    ]
    function resetChartFields(group) {
        if (group === "alt") applyChartFields("alt", root.chartAltDefaults)
        else if (group === "volt") applyChartFields("volt", root.chartVoltDefaults)
        else if (group === "link") applyChartFields("link", root.chartLinkDefaults)
        else if (group === "vib") applyChartFields("vib", root.chartVibDefaults)
    }

    // 语义色档 → 当前主题令牌（S-41）：序列只持久化 colorKey，切主题时
    // 重新解析取色；直接存 Theme.accent 的求值快照会永远停在旧色板
    function seriesColor(key) {
        switch (key) {
        case "warning":   return Theme.warning
        case "success":   return Theme.success
        case "danger":    return Theme.danger
        case "secondary": return Theme.chartSecondary
        // UX-MI-11：等宽序列色板（旧持久化 colorKey 仍按上面语义色解析）
        case "series0":   return Theme.seriesPalette[0]
        case "series1":   return Theme.seriesPalette[1]
        case "series2":   return Theme.seriesPalette[2]
        case "series3":   return Theme.seriesPalette[3]
        case "series4":   return Theme.seriesPalette[4]
        case "series5":   return Theme.seriesPalette[5]
        default:          return Theme.accent
        }
    }
    function _resolveFieldColors(defs) {
        var out = []
        for (var i = 0; i < defs.length; ++i) {
            var d = defs[i]
            var ck = d.colorKey !== undefined ? d.colorKey : "accent"
            out.push({ key: d.key, name: d.name, colorKey: ck,
                       color: root.seriesColor(ck), unit: d.unit,
                       axis: d.axis, enabled: d.enabled })
        }
        return out
    }
    function refreshChartColors() {
        // 主题过渡期间随 themeProgress 反复重解析；抑制持久化回写
        root._restoringChartConfig = true
        root.chartAltFields  = root._resolveFieldColors(root.chartAltFields)
        root.chartVoltFields = root._resolveFieldColors(root.chartVoltFields)
        root.chartLinkFields = root._resolveFieldColors(root.chartLinkFields)
        root.chartVibFields  = root._resolveFieldColors(root.chartVibFields)
        root._restoringChartConfig = false
    }
    Connections {
        target: Theme
        onThemeProgressChanged: root.refreshChartColors()
    }

    // ---- 曲线配置写入口（2026-11-13 页签减负：配置迁设置页「遥测曲线」）----
    // 设置页只编辑注入的数组副本，经这里赋值 root 单一真相并持久化——
    // 跨文件运行态归 main.qml 的惯例（与 setMapSourceRequested 同构）。
    function applyChartFields(group, defs) {
        // 设置页只改轴/开关，取色按 colorKey 运行时解析（S-41）
        var copy = root._resolveFieldColors(defs)
        if (group === "alt") chartAltFields = copy
        else if (group === "volt") chartVoltFields = copy
        else if (group === "link") chartLinkFields = copy
        else if (group === "vib") chartVibFields = copy
        saveChartConfig()
    }
    function applyChartWindowSec(sec) {
        if (sec === 60 || sec === 300 || sec === 900) chartWindowSec = sec
    }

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
        // 视觉伴飞端 TCP 地址（2026-11-29 集成到 UAVControl）：
        // 视觉降落/返航入槽的状态与命令通道（visionLink）。仿真默认本机
        // 8765；真机填树莓派 <IP>:8765（经电台网）。设置页「图传」分类
        // 是唯一配置入口，改后即时重连（setEndpoint 内部 abort+重连）。
        // 设备根地址（2026-12-03）：视频 SRT/RTSP、视觉伴飞端 8765、
        // 图传延迟时钟共用；换 IP 只改这一处。组播/仿真预设不走 host。
        property string deviceHost: ""
        onDeviceHostChanged: {
            const h = deviceHost.trim()
            if (h === "") return
            const ep = h + ":8765"
            if (visionEndpoint !== ep) visionEndpoint = ep
            videoStream.clockHost = h
        }
        property string visionEndpoint: "127.0.0.1:8765"
        // 图传精确延迟的时钟同步目标 = 视觉伴飞端同一台 Pi
        onVisionEndpointChanged: {
            visionLink.endpoint = visionEndpoint
            videoStream.clockHost = visionEndpoint.split(":")[0]
        }
        // 遥控器轴映射（2026-11-30）：roll,pitch,throttle,yaw 四段，段内
        // `<轴>` 或 `-<轴>`（取反），轴 = X/Y/Z/R/U/V。摇杆面板里改，这里
        // 落盘；仿真默认 "x,y,z,r"（WinMM 发射机常见轴序，XInput 手柄同序）。
        property string rcAxisMap: "x,y,z,r"
        onRcAxisMapChanged: rcInput.axisMap = rcAxisMap
        // 图传预设（JSON 数组 [{name,url}]，与 chartFieldConfig 同惯例）。
        // "" = 首次未改过（用内置默认）；"[]" = 用户删光（尊重选择，
        // 不再复活默认）；JSON 损坏 = 回默认（不让坏数据卡启动）
        property string videoPresetsJson: ""
        // 图传预设使用计数（JSON 对象 {name: count}，UX-EF-04）：
        // 弹层按计数降序、同计数保持原序；损坏 JSON 回空（不卡启动）。
        property string videoPresetMrJson: ""
        // 每机视频地址记忆（机群功能，JSON 对象 {"sysid": "url"}）：
        // 连接图传时记到"当时的当前飞机"名下，机群面板切机时按它自动
        // 重连该机的流。"" = 无记忆（{}）；损坏 JSON 回空（不卡启动）
        property string fleetVideoJson: ""
        // ---- 机群设置（2026-11-06 设置页「机群」分类）----
        // 低电告警阈值（%）：低电 fatal 告警与电池余量盘红档共用本值
        //（范围 10~40，设置页 IntValidator 夹紧；损坏/越界按默认 20 走）。
        property int fleetLowBatteryPct: 20
        // 告警阈值个性化（UX-PS-04）：默认值保持原有硬编码行为。
        property real alarmDescentRateMps: 2.0
        property real alarmLowAltM: 15
        property int alarmHomeDistM: 0        // 0 = 关闭 Home 距离提醒
        // 声音提示（UX-EM-04）：0 关闭 / 1 仅致命（默认）/ 2 全部。
        // 同一告警 30s 内最多响一次；伴飞端 VLS 阶段不发声（天然进不了告警）。
        property int soundAlerts: 1
        // 录像容量预算（MB，2026-11-06 设置页「视频回放」）：录像器每次
        // 起录前按它清理最旧录像。默认 2048 沿用原硬编码；设置页写入后
        // 即时推到 recorder.budgetMb（C++ 侧夹紧 64~32768）。
        property int videoRecordBudgetMb: 2048
        // 主题偏好持久化（P2 双主题 + 柔雾第三主题）：-1 从未手动选过
        //（跟随系统）/ 0 深色 / 1 浅色 / 2 柔雾（Catppuccin Frappé）。
        // 读写走显式赋值（与 chartWindowSec 同一套惯例）
        property int themeMode: -1
        // UX-ER-01：首次运行向导是否已完成/跳过（只写这一个键）
        property bool onboardingDone: false
        // UX-EF-07：设置页最近访问分类（JSON 数组，最多 3 个 key，
        // 新→旧；损坏 JSON 在设置页回空，不卡设置页）
        property string settingsRecentCategoriesJson: ""
        // 低光工作模式（UX-EM-05）：只组合既有开关，退出时恢复进入前的
        // 主题与减少动效档；不新增主题。
        property bool lowLightMode: false
        property int lowLightPrevTheme: -1
        property bool lowLightPrevReduceMotion: false
        // ---- 系统设置页新增（P4）：与 SettingsPage.qml 共用本对象 ----
        // 触摸模式覆盖：-1 自动 / 1 强制开 / 0 强制关（见 touchMode 注释）
        property int touchModeOverride: -1
        // 默认底图源（QGC 式多源 2026-11-05）："gaode_road"/"gaode_sat"/
        // "google_*"/"bing_*"。运行态是 root.mapSource，本键只做启动恢复与
        // 持久化（onMapSourceChanged 落盘）。旧键 mapSatellite（bool）保留
        // 声明作一次性迁移读源：mapSource 为空（老版本用户）时按它回推。
        // 已退役源（osm/tianditu_*）的旧值启动时经 root.mapSources 白名单
        // 回退高德路网（见 switchMapSource）。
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
        // UX-PS-07：最后视图记忆（布局互换 + 详情页签）
        property bool rememberLastView: true
        property bool lastContentSwapped: false
        property int lastDetailTabIndex: 0
        property real savedCenterLat: 39.9042
        property real savedCenterLon: 116.4074
        property int savedMapZoom: 15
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
        // 布局密度档（UX-PS-01）：0 紧凑 / 1 标准 / 2 舒适。经 Theme.uiDensity
        // 只作用于右栏行间距与列表行高（不动字号），设置页「通用 → 外观」。
        property int uiDensity: 1
        // 减少动效（无障碍/低配机降载）：开启后入场/切换/抽屉/归位动画瞬时，
        // 告警呼吸、仪表平滑与颜色反馈保留（状态传达不可去）。经 Theme 注入。
        property bool reduceMotion: false
        // 详情页模块显示偏好（P-distill 后迁移模块的可见性开关）：
        // 关闭 = 该模块不渲染（非仅隐藏——省 Canvas/图表开销）。
        // 电池对比条另有 ≥2 电池门控，两条件 AND。
        // showFleetSection 已退役（2026-10-20 设计图定稿：详情仅四卡，
        // 机队节删除，多机切换由机群列承载；2026-11-10 动力电池卡
        // 整合进视频区右列电池余量块）。
        // showEkfMatrix 已退役（2026-11-13 飞控核心卡迁入设置页「飞控信息」，
        // EKF 矩阵随之迁出详情页并恒显示——设置页是诊断场景，不再需要开关）。
        property bool showBatteryBars: true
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
            out.push({ key: d.key, name: d.name, colorKey: d.colorKey,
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
                // 旧配置里存的是色值快照：按语义档重新解析，切主题才跟随（S-41）
                root.refreshChartColors()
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

    // 链路页统计快照（2026-12-03）：LinkManager::linksSnapshot() 没有 NOTIFY，
    // 由 1Hz 定时器刷新；只服务链路页显示，不参与飞行逻辑。
    property var mavlinkLinks: []

    Timer {
        id: chartTimer
        interval: 500                   // 2 Hz
        repeat: true
        // S2 后全程采样（压降速率需要持续历史）；曲线页不可见时图表
        // 不绘制，采样开销仅为 2Hz 数组追加，可忽略
        running: root.vehicle && root.vehicle.heartbeatValid
        onTriggered: root.pushChartSample()
    }

    Timer {
        id: mavlinkStatsTimer
        interval: 1000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: root.mavlinkLinks = linkManager.linksSnapshot()
    }

    // 遥测刷新合并定时器（120ms）：高频信号只置脏，真正重建在这里做
    Timer {
        id: visionStartConfirmTimer
        interval: 3000
        repeat: false
        onTriggered: root.visionStartConfirm = false
    }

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
        multiSelectedWaypoints = []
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
        multiSelectedWaypoints = []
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
        multiSelectedWaypoints = []
    }

    // ---- 航点多选与批量编辑（UX-EF-06）----
    // 多选只存"航点序号数组"；单点编辑仍走 selectedWaypoint。任一批量
    // 动作只 pushMissionUndo() 一次 —— 一次批量 = 一步撤销（需求口径）。
    // 数组变更一律整体赋新值：QML 对 var 属性只认引用变化（in-place
    // push 不触发绑定），列表行高亮靠这条通知刷新。
    property var multiSelectedWaypoints: []
    function clearWaypointMulti() {
        if (multiSelectedWaypoints.length > 0) multiSelectedWaypoints = []
    }
    // Ctrl+单击：切换该点（同时把单点选中移到它，便于地图联动）
    function toggleWaypointMulti(seq) {
        var list = multiSelectedWaypoints.slice()
        var i = list.indexOf(seq)
        if (i >= 0) list.splice(i, 1)
        else list.push(seq)
        multiSelectedWaypoints = list
        selectedWaypoint = seq
    }
    // Shift+单击：从当前单点锚点（selectedWaypoint）到目标点整段加入
    function selectWaypointRange(seq) {
        if (selectedWaypoint < 1 || missionModel.count === 0) {
            selectedWaypoint = seq
            multiSelectedWaypoints = [seq]
            return
        }
        var a = Math.min(selectedWaypoint, seq)
        var b = Math.max(selectedWaypoint, seq)
        var list = multiSelectedWaypoints.slice()
        for (var s = a; s <= b; ++s)
            if (list.indexOf(s) < 0) list.push(s)
        multiSelectedWaypoints = list
        selectedWaypoint = seq
    }
    // 批量改高：高度合法范围与单点编辑一致（0~500 m）
    function batchSetWaypointAlt(seqs, alt) {
        var a = Number(alt)
        if (!isFinite(a) || a < 0 || a > 500) return
        if (!seqs || seqs.length === 0) return
        var idxs = []
        for (var i = 0; i < seqs.length; ++i) {
            var idx = Number(seqs[i]) - 1
            if (idx >= 0 && idx < missionModel.count) idxs.push(idx)
        }
        if (idxs.length === 0) return
        pushMissionUndo()
        for (var j = 0; j < idxs.length; ++j)
            missionModel.setProperty(idxs[j], "alt", a)
        missionRevision++
    }
    // 批量删除：倒序删（索引不漂），一次撤销
    function batchDeleteWaypoints(seqs) {
        if (!seqs || seqs.length === 0) return
        var idxs = []
        for (var i = 0; i < seqs.length; ++i) {
            var idx = Number(seqs[i]) - 1
            if (idx >= 0 && idx < missionModel.count) idxs.push(idx)
        }
        if (idxs.length === 0) return
        idxs.sort(function (x, y) { return y - x })
        pushMissionUndo()
        for (var j = 0; j < idxs.length; ++j)
            missionModel.remove(idxs[j])
        renumberMission()
        missionRevision++
        selectedWaypoint = -1
        multiSelectedWaypoints = []
    }
    // 航线反向：整表倒序（seq 按索引重建），一次撤销
    function reverseMissionOrder() {
        if (missionModel.count < 2) { return }
        pushMissionUndo()
        var list = missionSnapshot()
        list.reverse()
        applyMissionList(list)
    }
    // 闭合判定：首尾同点（1e-7 ≈ 1 cm）即视为已闭合
    function missionIsClosed() {
        var rev = missionRevision   // 显式依赖：拖动首/末点后按钮文案要重估
        if (missionModel.count < 2) { return false }   // 环至少需两点
        var a = missionModel.get(0)
        var b = missionModel.get(missionModel.count - 1)
        return Math.abs(Number(a.lat) - Number(b.lat)) < 1e-7
            && Math.abs(Number(a.lon) - Number(b.lon)) < 1e-7
    }
    // 闭合航线：末尾补首点副本（已闭合时幂等跳过，不产生重复点）
    function closeMissionLoop() {
        if (missionModel.count < 2 || missionIsClosed()) return
        pushMissionUndo()
        var first = missionModel.get(0)
        missionModel.append({
            seq: missionModel.count + 1,
            cmd: 16,
            lat: Number(first.lat),
            lon: Number(first.lon),
            alt: Number(first.alt)
        })
        missionRevision++
        selectedWaypoint = -1
        multiSelectedWaypoints = []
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
        multiSelectedWaypoints = []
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
        if (root.waypointEditMode) {
            root.waypointEditMode = false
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
        // 切机分流（2026-11-13 起草稿不再自动恢复——用户决策：地图不能
        // 出现"默认航线"，草稿只在"航线文件"对话框手动恢复）：
        //   · 旧上下文 unassigned → 保留编辑内容：保住"先规划、连机后
        //     上传"的流程（规划的内容跟着进第一架连接的机）；
        //   · 旧上下文是另一架真机 → 清空开新航线。保留旧机航线会让
        //     操作员在新机语境里无意上传（A 的航线传给 B/C = 多机同一
        //     航线，实测 bug）。想把 A 的航线复制给 B：切到 B 后点
        //     "从飞控下载"，或从草稿手动恢复。
        if (fromRealVehicle) {
            missionModel.clear()
            missionRevision++
            selectedWaypoint = -1
        }
        // 双线切机收尾：飞控线是按机的快照，新机的飞控任务未知
        // → 清空待上传/下载重建
        root._fcRoute = []
        root.fcRouteRev++
        // 传输上下文随切机失效：旧机的"重试上传/下载"与 AUTO 引导不能带到新机
        root.lastMissionTransfer = ""
        root.uploadAutoPrompt = false
        // 撤销栈是"这架机的编辑历史"：切机后快照属于旧机航线，
        // 留着会让 Ctrl+Z 把旧机内容写进新机
        root.missionUndoStack = []
        root.missionRedoStack = []
        // 多选序号同样属于旧机航线（seq 会指向新机别的点）
        root.multiSelectedWaypoints = []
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
        // 迁移一次（老版本用户偏好不丢）；已退役源（osm/tianditu_*）的
        // 历史值经白名单回退高德路网——必须在视野恢复之前，瓦片基准
        // 分支（tileIsGcj）决定 savedCenter 的换算路径。
        var savedSrc = appSettings.mapSource !== ""
                       ? appSettings.mapSource
                       : (appSettings.mapSatellite ? "gaode_sat" : "gaode_road")
        mapSource = root.mapSources.indexOf(savedSrc) >= 0 ? savedSrc : "gaode_road"
        // 地图视野恢复（P4 设置页）：用户关闭"记住位置"时回默认视野。
        // zoom 先钳制——旧版本写进设置的花值不能带崩换算（lngToPixelX
        // 的 2^zoom 在 zoom>30 时溢出 double 语义无意义）
        if (appSettings.rememberMapView) {
            mapZoom = Math.max(3, Math.min(18, appSettings.savedMapZoom))
            // 设置里存的是 WGS84（人类可读/可迁移）；地图中心是瓦片空间，
            // 基准随底图源（高德 GCJ-02 走 Coords，其余恒等）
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
        // 数传链路（UDP 主链路 + 串口并存）：UDP 链路由 main.cpp 启动时
        // 建好且常驻，这里只开串口并存链路（QGC 式并存，不"串口替换
        // UDP"）。自动识别开关即时生效（写入 C++ 探测状态机，不重启链路）
        linkManager.autoConnectEnabled = appSettings.mavlinkAutoConnect
        // 视觉伴飞端地址恢复：Settings 初值不触发 onVisionEndpointChanged，
        // 首帧绑定后必须显式注入一次（否则加载期一直连着默认 127.0.0.1）
        if (appSettings.deviceHost === "")
            appSettings.deviceHost = appSettings.visionEndpoint.split(":")[0]
        // 旧组播地址一次性迁移（保留 {host} 模板形态，不展开成具体 IP）
        var migratedLast = VideoSource.migrateLegacy(appSettings.videoLastUrl)
        if (migratedLast !== appSettings.videoLastUrl)
            appSettings.videoLastUrl = migratedLast
        visionLink.endpoint = appSettings.visionEndpoint
        // 图传时钟同步目标与视觉伴飞端同源（Pi 的 IP）
        videoStream.clockHost = appSettings.deviceHost
        // 遥控器轴映射同理：初值不触发 changed，必须显式注入一次
        rcInput.axisMap = appSettings.rcAxisMap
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
        // 启动不再自动恢复草稿（2026-11-13 用户决策）：地图启动必须是
        // 干净现场，不出现"默认航线"。草稿仍按编辑自动落盘（不丢规划），
        // 恢复入口在"航线文件"对话框的「恢复上次编辑」。
        applySavedChartConfig()
        // 窗口分辨率档（P4 设置页）：启动恢复上次的窗口尺寸/最大化态
        root.applyWindowResolution()
        // UX-PS-07：恢复最后视图（布局互换 + 详情页签；越界回 0）
        if (appSettings.rememberLastView) {
            root.contentSwapped = appSettings.lastContentSwapped
            detailTabs.currentIndex = Math.max(0, Math.min(4,
                                              appSettings.lastDetailTabIndex))
        }
        // UX-ER-01：首次运行向导（老用户 onboardingDone=true 不打扰）
        if (!appSettings.onboardingDone)
            onboardingStartTimer.restart()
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
                // 基准随底图源：高德走 Coords 反解，OSM 恒等）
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
    // 不清零会让上一图源（如 OSM 断网）的失败数挂在新图源上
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
    // 布局密度档 → Theme.uiDensity（UX-PS-01）：钳 0..2，坏持久化值不致
    // 让右栏行距算出负数/异常档；只影响 densityGap 消费点。
    Binding {
        target: Theme; property: "uiDensity"
        value: Math.max(0, Math.min(2, appSettings.uiDensity))
    }

    // 注意：原来的 getTileParams() 已随瓦片层改为整数键网格而删除。
    // 它原先被 Repeater.model 调用，正是「每次鼠标移动重建整个 model」的根源。

    // 主布局
    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ============ 顶部状态栏（S-43 拆分为 components/TopBar.qml）============
        // 全局上下文：当前在控哪一架、机队在网几架。放在窗口最顶而不是右栏
        // 内部，是因为它约束的是整个作业上下文（地图、视频、遥测三处都跟随
        // 当前选中机），不属于任何单一分区。顶栏结构与 HTCAPTION 豁免带
        // （framelessHelper 几何判定）都在组件内，这里只做接线。
        TopBar {
            id: topBar
            app: root
            msgModel: messageModel
            alarmModel: alarmModel
            filterKey: root.messageFilter
            onFilterRequested: root.messageFilter = key
            onClearRequested: root.clearMessages()
            onSettingsRequested: settingsPage.openPage()
            onExitRequested: exitConfirmDialog.open()
            onCaptionLeftExcludeChanged: root.syncCaptionExcludeLeft()
            // G4（2026-12-03）：视觉任务状态 chip 只读注入（阶段/在线/实测
            // 图传延迟）；点击聚焦控制区——不复制门禁与阶段中文映射
            visionConnected: visionLink.connected
            visionPhase: visionLink.phase
            videoLatencyMs: videoStream.latencyMs
            // UX-EM-01：起飞前就绪聚合（只读，缺口清单与预检同源）
            missionReady: root.missionReady
            missionReadyGaps: root.missionReadyGaps()
            onControlFocusRequested: root.focusControlArea()
            onConnectionCenterRequested: root.openConnectionCenter()
        }

        // UX-EF-01：接入中心（状态只读注入；连接动作回 main 的既有入口）
        ConnectionCenter {
            id: connectionCenter
            linkConnected: linkManager.linkState === 2
            linkText: {
                var s = linkManager.linkState
                return s === 3 ? "链路丢失" : s === 0 ? "未连接"
                     : s === 1 ? "监听中" : "已连接"
            }
            linkAddress: appSettings.mavlinkSerialName !== ""
                         ? "串口 " + appSettings.mavlinkSerialName
                         : "UDP · " + appSettings.mavlinkTransport
            videoStreaming: videoStream.streaming
            videoText: videoStream.statusText
            videoAddress: videoStream.sourceUrl
            visionConnected: visionLink.connected
            visionAddress: appSettings.visionEndpoint
            onConnectAllRequested: root.connectionCenterConnectAll()
            onConnectLinkRequested: linkManager.restartAll()
            onConnectVideoRequested: root.toggleVideoConnection()
            onConnectVisionRequested: visionLink.connectToService()
            onSettingsRequested: settingsPage.openPage(page)
        }

        RowLayout {
            id: mainLayout
            Layout.fillWidth: true
            Layout.fillHeight: true
            // 两栏之间留 8px 深色沟（2026-11-13 边界感）：地图工具列本身是
            // 深色玻璃按钮，与右栏 bgDeep 直接相贴时连成一片、只剩 1px 线；
            // 一档 spaceSM 沟槽让"地图画布 | 遥测工作区"成为两块面板
            //（按组间档取，4pt 网格内的紧档不足以撑开两块面）。左栏是
            // fillWidth 项，8px 由它吸收（右栏宽度语义不变）。
            spacing: Theme.spaceSM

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

            // ---- 地图 | 遥测 分界线（2026-11-13 用户反馈边界感不足）----
            // 地图瓦片铺满左栏、右栏是纯 bgDeep，两者直接相贴时只剩"两种
            // 底色拼接"，没有结构线——与顶栏/工作区已有的 borderStrong 分层
            // 语言不一致。1px 竖线沿左栏右缘全高，是主结构分界，不做装饰。
            // z:100 盖在 mapContainer（动态换父到本 Item、anchors.fill）之上；
            // 全屏态（地图/视频独占）右栏不可见，分界线随之隐藏。
            Rectangle {
                anchors { top: parent.top; bottom: parent.bottom; right: parent.right }
                width: 1
                z: 100
                color: Theme.borderStrong
                visible: !mapFullscreen && !videoFullscreen
            }

            // UX-PS-01：地图/右栏分界拖动（双击复位 0.5；范围 0.3–0.7）
            Rectangle {
                id: splitHandle
                anchors { top: parent.top; bottom: parent.bottom; right: parent.right }
                width: Theme.spaceSM
                z: 101
                visible: !mapFullscreen && !videoFullscreen
                color: splitDrag.containsMouse || splitDrag.pressed
                       ? Theme.surfaceRaised : "transparent"
                Behavior on color { ColorAnimation { duration: 90 } }
                MouseArea {
                    id: splitDrag
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.SplitHCursor
                    property real startRatio: 0.5
                    property real startX: 0
                    onPressed: {
                        startRatio = appSettings.mapWidthRatio
                        startX = mapToItem(root, mouse.x, 0).x
                    }
                    onPositionChanged: {
                        if (!pressed) return
                        var dx = mapToItem(root, mouse.x, 0).x - startX
                        appSettings.mapWidthRatio = Math.max(0.3, Math.min(0.7,
                                                     startRatio + dx / root.width))
                    }
                    onDoubleClicked: appSettings.mapWidthRatio = 0.5
                }
            }
        }

        // 右侧容器（视频 + 控制）
        ColumnLayout {
            id: rightPanel
            visible: !mapFullscreen && !videoFullscreen
            Layout.fillWidth: true
            Layout.fillHeight: true
            // 视频/状态列的下限，窄屏时优先保地图
            Layout.minimumWidth: 340
            // 与地图对半分（机群列已随恒单机化删除，宽度不再让出）；上限 1100 必须是硬上限——
            // 只写 preferredWidth 时 RowLayout 的 fillWidth 仍会把超宽屏的
            // 余量摊给本列（注释里的"防超宽屏拉伸"实际不生效）
            // 2026-11-05：右栏取地图比例的补集，保证两列始终铺满窗口
            //（mapWidthRatio=0.5 时与原 0.5 等价，默认行为不变）
            Layout.preferredWidth: Math.max(340,
                Math.min(root.width * (1 - appSettings.mapWidthRatio), 1100))
            Layout.maximumWidth: 1100
            // 三行之间的区间隔（2026-11-17 三行改版）：标准档 spaceXL=24，
            // 与设置页分节同构；UX-PS-01 起随布局密度档缩放（紧凑 19 /
            // 舒适 29），行内组距仍由各行内部承担。
            spacing: Theme.densityGap(Theme.spaceXL)
            // 可用栏高（2026-11-17 三行改版）= 窗口高 − 顶栏 32：外层
            // ColumnLayout 只有两项（顶栏 32 + 本栏 fillHeight 吃满余量）。
            // 行高公式禁止读 rightPanel.height / mainLayout.height——布局
            // 高度经布局引擎重入子项约束求值（子项 preferredHeight 又读它），
            // 真启动实测报 "Binding loop detected for property row1H"；
            // 与 leftPanel 宽度必须用 root.width 而非 mainLayout.width 是
            // 同一教训（见 leftPanel 注释）。
            readonly property real colAvailH: root.height - 32

            // 第二行最小生存高（2026-12-07 用户要求控制区免滚动，降至内容卡
            // minimumHeight=200）：页签内容视口可收缩到 200（详情/动力/链路
            // 卡内容不足时"裁底"而非滚动，见 detailPages 注释）。第三行控制
            // 区优先完整直览，第二行信息在矮窗时收缩裁底承担。
            readonly property real midRowMinH: 200

            // ---- 第一行：图传视频（左）| 主飞行显示 PFD（右）----
            // 2026-11-17 三行改版（用户需求）：右栏收拢为三行——第一行
            // 视频+PFD、第二行 页签区|遥测三卡、第三行 飞行控制固定底部。
            // 2026-12-14 整行拆为 components/RightTopArea.qml（巨石拆分
            // 第六批）：布局算式、PFD 挂载判据随组件走；主文件只留实例化
            // 与注入（videoCollapsed/colAvailH 属右栏布局量、
            // controlPanel.width 是 PFD 断点——组件内看不到这两个 id）。
            // videoContainer 的停靠挂载点经 rightTopArea.videoHost（alias）
            // 暴露，mapContainer 的互换挂载点仍用实例 id 本身。
            // 原视频两侧仪表列（videoDataLeft/videoDataRight）整体迁出，
            // 运动量/能量遥测由第二行右列三卡承载（图四五六稿）。
            // 视频区高度：无图传源（M5 之前常态）且未互换时折叠为标题条
            // 高度，把空间让给遥测/曲线 —— 空占位没有值得保留的信息。
            // contentSwapped 时视频在左栏占大区、mapContainer 换父到本区
            // 占满整行：PFD 隐藏、videoHost 空置垫底，不跟随流比例（避免
            // 左栏大画面 + 右栏同步变化的联动跳变）；videoFullscreen 只在
            // 互换态可用，天然互斥。
            // 用户要求（2026-10-11）：视频区恒占位不折叠——无流时显示
            // "视频/图像区域"占位提示而不是缩成 32px 标题条。保留属性与
            // 下方 32px 分支，未来要恢复折叠把判据改回
            // "!contentSwapped && videoImage.source == \"\"" 即可。
            readonly property bool videoCollapsed: false
            RightTopArea {
                id: rightTopArea
                host: root
                videoCollapsed: rightPanel.videoCollapsed
                colAvailH: rightPanel.colAvailH
                controlPanelWidth: controlPanel.width
            }

            // ---- 第二行：页签区（详情/动力/链路/曲线/航线）| 遥测三卡 ----
            // 2026-11-17 三行改版：原"控制"页签退役出页签组（飞控命令固定
            // 第三行），PFD/罗盘迁出（PFD → 第一行右侧；罗盘 → 右列三卡），
            // 视频两侧仪表列的数据迁入右列三卡。页签按图三稿**竖着排列**：
            // 左缘一列药丸（全带文字，等宽铺满列），右侧内容卡占余宽。
            // 组内左右间隔 spaceMD；右列三卡卡间 spaceSM；行与行的区间隔
            // 由 rightPanel spacing（spaceXL）承担。
            RowLayout {
                id: midArea
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Theme.spaceMD

                RowLayout {
                    id: tabPageArea
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    // 页签列与内容卡是组内关系，紧档（spaceMD）
                    spacing: Theme.spaceMD

                    // ================= 详情（页签列，竖排）=================
                    // 2026-11-10 的"横排紧凑圆点"改竖排（2026-11-17 图三稿
                    // "这些格子竖着排列"）：一列药丸贴左缘，全部常显文字
                    //（常显文字档，等宽铺满列成纵向菜单）——竖列宽度
                    // 充裕，无需再走圆点压缩档（compact 退役不传）。
                    // 不用 TabBar：它会把页签拉成等宽，无法做"选中项展开"；
                    // 页面切换状态收敛在本列 currentIndex（StackLayout 同绑）。
                    ColumnLayout {
                        id: detailTabs
                        property int currentIndex: 0
                        onCurrentIndexChanged: if (appSettings.rememberLastView)
                                                   appSettings.lastDetailTabIndex = currentIndex
                        // 只占内容宽度；纵向吃满第二行——五个药丸之间放
                        // fillHeight 弹簧均匀分布（2026-11-18 用户反馈：列底
                        // 留白太多，要均匀），行矮时弹簧先被压到 0 不挤药丸
                        Layout.fillWidth: false
                        Layout.fillHeight: true
                        Layout.alignment: Qt.AlignLeft | Qt.AlignTop
                        spacing: 0

                        DetailTabButton { label: "详情"; index: 0
                                          showLabel: true
                                          Layout.fillWidth: true
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        Item { Layout.fillHeight: true; Layout.minimumHeight: Theme.spaceXS; width: 1 }
                        // 动力页：四电机动力遥测（2026-10-22 参考件
                        // DroneMotorPanel.qml 移植）——转速/输出环 + 温度条 +
                        // 电流/PWM 读数 + PACK 电能头
                        DetailTabButton { label: "动力"; index: 1
                                          showLabel: true
                                          Layout.fillWidth: true
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        Item { Layout.fillHeight: true; Layout.minimumHeight: Theme.spaceXS; width: 1 }
                        // 链路页：数据链路遥测（2026-10-22 参考件 DroneLink.qml
                        // 移植）——质量/远端双环 + 五格信号条 + 链路详情
                        DetailTabButton { label: "链路"; index: 2
                                          showLabel: true
                                          Layout.fillWidth: true
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        Item { Layout.fillHeight: true; Layout.minimumHeight: Theme.spaceXS; width: 1 }
                        DetailTabButton { label: "曲线"; index: 3
                                          showLabel: true
                                          Layout.fillWidth: true
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        Item { Layout.fillHeight: true; Layout.minimumHeight: Theme.spaceXS; width: 1 }
                        // 机队页签已删（P-distill）：单机场景恒空且信息为详情/顶栏
                        // 子集，多机列表并入详情页顶部"机队"分节。
                        // 航线页：任务航点表 + 属性编辑。
                        // 选航线表而不是右键菜单，是因为任务常有上百个航点：
                        // 列表能通览、能交叉核对（地图上找不到的航点在列表里能找到），
                        // 而且高度编辑天然就该是个数值字段的位置。
                        DetailTabButton { label: "航线"; index: 4; count: missionModel.count
                                          showLabel: true
                                          Layout.fillWidth: true
                                          active: index === detailTabs.currentIndex
                                          onClicked: detailTabs.currentIndex = index }
                        // 控制页签已退役（2026-11-17 三行改版）：飞控命令与
                        // 辅助操作固定显示在第三行，不再藏页签——飞行中一次
                        // 直达，门禁/确认链路原样保留。
                        // 参数页签 2026-10-23 迁入系统设置页（用户要求：飞控所有
                        // 参数管理归"系统设置"，组件 ParamPanel.qml）。
                        // 看板页签已删（P-distill）：六卡中状态行/告警摘要/EKF 为
                        // 详情页与告警条的超集重复，EKF 矩阵本就在详情状态节；
                        // 电池对比条迁入动力页。StackLayout 子项顺序与页签顺序
                        // 一致（详情/动力/链路/曲线/航线）。
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        // 内容卡最小宽（S-40）：田字格收缩后仍要给三卡并排
                        // 留出可读宽度，防止被挤成几十像素
                        Layout.minimumWidth: 300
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

                            // ---- 详情页（三卡直览，2026-11-18 去滚动改版）----
                            // 用户要求信息界面禁止滑动：去掉页面级 Flickable，
                            // 三卡直挂 StackLayout 吃满视口——行 stretchRows
                            // 均布撑高（maxRowHeight 封顶），窗口矮时行距收紧
                            // 而不是滚动。
                            // 列数判据（2026-11-18 二次修复）：原阈值
                            // `>860 ? 3 : >580 ? 2 : 1` 是田字格 368 宽加入
                            // 之前的账——右栏上限 1100 减田字格后内容卡只有
                            // 720（上限档）/580（1920 窗口），>860 的三列分支
                            // 成了死代码，1920 窗口恒走 1 列，三卡垂直堆叠把
                            // 每卡压到 ~110px，7 行内容只剩 1-2 行可见（真启动
                            // 截图实证）。改为按"每卡最小可用宽 168"反算：
                            // 3 列需 3×168+2×12=528，2 列需 168×2+12=348。
                            // 三卡并排是原设计意图（一眼全览），也让行高有
                            // 空间放下全部 7 行。
                            // 显式 fillWidth/fillHeight：StackLayout 对隐式
                            // 尺寸为 0 的子项可能算成零高度（静默看不见）。
                            GridLayout {
                                id: detailCol
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                // 3 列阈值 492 = 3×(compact 卡最小宽 156)+2×12：
                                // compact 行 = 标签 60 + 单位 28 + 值 ~40 + 边距 16。
                                // 原 528 在 1080p 实测档位下差 9px 落回 2 列
                                //（内容卡 519），故按最小可用宽反算。
                                columns: detailCol.width >= 492 ? 3 : detailCol.width >= 336 ? 2 : 1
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
                                        // 固定 fillHeight（不要改成读布局链高度
                                        // 的条件绑定——2026-11-18 实测
                                        // "detailPages.height >= detailCol.implicitHeight"
                                        // 判据触发 "Binding loop for fillHeight"，
                                        // detailPages.height 是布局链输出，row1H
                                        // 教训的横向翻版）。矮视口的行保护由
                                        // DetailSection 行 minimumHeight 固有高
                                        // 下限承担：行不再叠印，卡内容溢出裁底。
                                        Layout.fillHeight: true
                                        stretchRows: true
                                        // 大屏行距封顶（2026-11-05 layout）：
                                        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
                                        // 不触发；4K/大窗口防止 7 行被摊散
                                        maxRowHeight: 40
                                        dividers: true
                                        compactRows: detailCol.width >= 492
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
                                      labelCompact: "纬度"
                                        value: root.telemetryValue(root.vehicle && root.vehicle.positionValid,
                                                                   root.vehicle ? root.vehicle.lat : 0,
                                                                   detailCol.width >= 492 ? 6 : 4)
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "经度 LON"
                                      labelCompact: "经度"
                                        value: root.telemetryValue(root.vehicle && root.vehicle.positionValid,
                                                                   root.vehicle ? root.vehicle.lon : 0,
                                                                   detailCol.width >= 492 ? 6 : 4)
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
                                      labelCompact: "航向"
                                        value: root.vehicle && root.vehicle.positionValid
                                               ? Math.round(root.vehicle.groundCourse) + "°" : "—"
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "任务剩余 ETA"
                                      labelCompact: "任务"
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

                                    // ---- 飞控核心卡已迁出（2026-11-13 用户要求）----
                                    // 固件版本/硬件板卡/EKF3 融合状态/系统运行计时/EKF 矩阵
                                    // 属地面诊断信息，不随飞行扫读——统一迁入「系统设置 →
                                    // 飞控信息」分类（SettingsPage.qml）。恒为 "—" 的
                                    // 占位行（CPU/RAM/地磁/温度/黑匣子，无标准 MAVLink
                                    // 遥测）随卡退役，不再占详情页。详情由四卡减为三卡。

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
                                        // 固定 fillHeight（不要改成读布局链高度
                                        // 的条件绑定——2026-11-18 实测
                                        // "detailPages.height >= detailCol.implicitHeight"
                                        // 判据触发 "Binding loop for fillHeight"，
                                        // detailPages.height 是布局链输出，row1H
                                        // 教训的横向翻版）。矮视口的行保护由
                                        // DetailSection 行 minimumHeight 固有高
                                        // 下限承担：行不再叠印，卡内容溢出裁底。
                                        Layout.fillHeight: true
                                        stretchRows: true
                                        // 大屏行距封顶（2026-11-05 layout）：
                                        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
                                        // 不触发；4K/大窗口防止 7 行被摊散
                                        maxRowHeight: 40
                                        dividers: true
                                        compactRows: detailCol.width >= 492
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
                                      labelCompact: "自检"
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
                                      labelCompact: "双IMU"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "加速度计零偏"
                                      labelCompact: "加计零偏"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "双磁罗盘校验"
                                      labelCompact: "磁罗盘"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "动压差空速计"
                                      labelCompact: "空速计"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "激光对地雷达"
                                      labelCompact: "激光雷达"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "机体振动水平"
                                      labelCompact: "振动"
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
                                            // 行高下限（2026-11-18 二次修复）：本行
                                            // 不是 TelemetryRow，拿不到其内置的
                                            // minimumHeight 绑定；矮视口被压塌时
                                            // 两列文字会叠印（同款坑，声明式绑定）
                                            Layout.minimumHeight: implicitHeight
                                            spacing: Theme.spacePill
                                            Text { text: modelData.name; font.pixelSize: Theme.fontBody; color: Theme.textSecondary
                                                   Layout.preferredWidth: 64 }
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
                                        // 固定 fillHeight（不要改成读布局链高度
                                        // 的条件绑定——2026-11-18 实测
                                        // "detailPages.height >= detailCol.implicitHeight"
                                        // 判据触发 "Binding loop for fillHeight"，
                                        // detailPages.height 是布局链输出，row1H
                                        // 教训的横向翻版）。矮视口的行保护由
                                        // DetailSection 行 minimumHeight 固有高
                                        // 下限承担：行不再叠印，卡内容溢出裁底。
                                        Layout.fillHeight: true
                                        stretchRows: true
                                        // 大屏行距封顶（2026-11-05 layout）：
                                        // 40 ≈ 1.7 倍行高。1080P 实际行高约 24，
                                        // 不触发；4K/大窗口防止 7 行被摊散
                                        maxRowHeight: 40
                                        dividers: true
                                        compactRows: detailCol.width >= 492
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
                                      labelCompact: "遥控上行"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "数传频段信道"
                                      labelCompact: "频段信道"
                                        value: "—"
                                        hideEmpty: true
                                    }
                                    TelemetryRow {
                                        Layout.fillWidth: true
                                        label: "数传吞吐速率"
                                      labelCompact: "吞吐速率"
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
                                      labelCompact: "往返延时"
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
                            }   // detailCol 闭合（详情三卡直览）

                            // ---- 动力页：四电机动力遥测（2026-10-22 参考件
                            // DroneMotorPanel.qml 移植 + 合规改造）----
                            // 数据源：VehicleState.motors（SERVO_OUTPUT_RAW 输出
                            // PWM + ESC_TELEMETRY_1_TO_4 转速/温度/电流）。电调
                            // 不发遥测时环表自动降级 PWM 输出档、温度/电流显示
                            // "—"（真实状态优先）；QVariantList 不建绑定依赖，
                            // 卡片由 motorsRevision 驱动显式刷新（组件内实现）。
                            // 2026-11-18 去滚动：Flickable 兜底退役，直挂直览。
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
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
                                    // 窄高视口隐藏环表单位（防与温度行重叠）
                                    compact: detailPages.height < 300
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

                            // ---- 链路页：数据链路遥测（2026-10-22 参考件
                            // DroneLink.qml 移植 + 合规改造）----
                            // 数据源：RADIO_STATUS（本地/远端 RSSI 0~254、TX 缓冲、
                            // 噪声、接收错误、FEC 修复）+ MAVLink 链路状态。参考件
                            // 的 dBm/延迟/带宽/频段无数据源，一律不显示（真实状态
                            // 优先）；RSSI 归一算法与顶栏徽章同一真相（*100/254）。
                            // 2026-11-18 去滚动：单卡直挂直览。
                            ColumnLayout {
                                id: linkCol
                                Layout.fillWidth: true
                                Layout.fillHeight: true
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
                                    // 多链路总览卡已随恒单机化删除（2026-11-12）
                                    // 链路统计（2026-12-03）：MAVLink 快照 + 图传指标
                                    mavlinkLinks: root.mavlinkLinks
                                    videoStreaming: videoStream.streaming
                                    videoStatus: videoStream.statusText
                                    videoUrl: videoStream.sourceUrl
                                    videoTransport: videoStream.transport
                                    videoBitrateKbps: videoStream.bitrateKbps
                                    videoLossPct: videoStream.packetLossPercent
                                    videoJitterMs: videoStream.jitterMs
                                    videoDecodeFps: videoStream.decodeFps
                                    videoRtpActive: videoStream.rtpActive
                                    videoLatencyMeasuredMs: videoStream.latencyMs
                                    mavlinkRttMs: linkManager.rttMs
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

                                // 图选择行：行首"图表"小标签把这一排与下面的
                                // 状态/动作行区分开（2026-11-27 排版整改：
                                // 原"视图"语义偏泛，这里选的是图表类型）。
                                RowLayout {
                                    Layout.fillWidth: true
                                    Text {
                                        text: "图表"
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
                                // 时间窗与序列配置已迁「系统设置 → 遥测曲线」
                                //（2026-11-13 页签减负）：曲线页只留看图操作——
                                // 时间窗读数仍在此显示，切换去设置页。
                                // 2026-11-18 紧凑改版：采样状态与低频动作并一行
                                //（原两行合并），省下的行高全部让给图。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill

                                    Text {
                                        Layout.fillWidth: true
                                        Layout.leftMargin: Theme.spaceXS
                                        text: root.vehicle
                                              ? (root.chartWindowedSamples.length
                                                 ? "窗口 " + (root.chartWindowSec / 60) + " 分钟 · 最近 "
                                                   + (root.chartWindowedSamples.length / 2 / 60).toFixed(1)
                                                   + " 分钟 · " + (root.chartWindowedSamples.length >= root.chartWindowSec * 2
                                                                  ? "采样已满窗" : "积累中")
                                                 : "采样中 · 等待数据")
                                              : "未连接 · 等待连接"
                                        font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                        elide: Text.ElideRight
                                    }
                                    // 低频动作：清空采样 / 导出 CSV（序列配置与
                                    // 方案存档已迁设置页「遥测曲线」，2026-11-13）。
                                    // 动作语义彼此独立 → 间距分开。导出结果跟随
                                    // 本行显示，不独占一行。
                                    // UX-EF-08：曲线只看本次飞行（会话起点之后）
                                    ActionButton {
                                        visible: root.flightSessionStartMs > 0
                                        text: root.chartSessionOnly ? "本次 ✓" : "本次"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 76 : Math.round(64 * uiScale)
                                        baseColor: root.chartSessionOnly
                                                   ? Theme.accent : Theme.border
                                        pressedColor: root.chartSessionOnly
                                                      ? Theme.accentBright
                                                      : Theme.surfacePressed
                                        Accessible.name: "曲线只显示本次飞行采样"
                                        onClicked: root.chartSessionOnly =
                                                   !root.chartSessionOnly
                                    }
                                    ActionButton {
                                        text: "清空采样"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 88 : Math.round(84 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: root.clearChartSamples()
                                    }
                                    // M4 CSV 导出：飞行数据留档/离线分析（roadmap M4）
                                    ActionButton {
                                        text: "导出 CSV"
                                        implicitHeight: root.szSmall
                                        font.pixelSize: Theme.fontCaption
                                        // 与"清空采样"同宽（2026-11-27 排版整改：
                                        // 两个相邻动作等宽，按钮右缘成一条线）
                                        Layout.preferredWidth: root.touchMode ? 88 : Math.round(84 * uiScale)
                                        baseColor: Theme.border
                                        onClicked: root.exportChartCsv()
                                    }
                                    // 导出结果反馈（成功/失败都走这里，与航线文件行同款模式）
                                    Text {
                                        Layout.leftMargin: Theme.spaceXS
                                        Layout.maximumWidth: 160
                                        visible: chartExporter.lastMessage !== ""
                                        text: chartExporter.lastMessage
                                        font.pixelSize: Theme.fontCaption
                                        color: chartExporter.lastOk ? Theme.success : Theme.danger
                                        elide: Text.ElideMiddle
                                    }
                                }

                                // 工具栏与绘图区的结构分界（2026-11-27 排版整改）：
                                // 1px 结构线让"操作区 / 看图区"各成一块
                                Rectangle {
                                    Layout.fillWidth: true
                                    height: 1
                                    color: Theme.border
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
                                        anchors.fill: parent
                                        touchHints: root.touchMode
                                        visible: root.chartIndex === 0
                                        opacity: visible ? 1 : 0
                                        Behavior on opacity {
                                            NumberAnimation { duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
                                        }
                                        samples: root.chartWindowedSamples
                                        events: root.chartEvents()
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
                                            NumberAnimation { duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
                                        }
                                        samples: root.chartWindowedSamples
                                        events: root.chartEvents()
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
                                            NumberAnimation { duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
                                        }
                                        samples: root.chartWindowedSamples
                                        events: root.chartEvents()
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
                                            NumberAnimation { duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
                                        }
                                        samples: root.chartWindowedSamples
                                        events: root.chartEvents()
                                        windowLabel: "机体振动 X/Y/Z"
                                        fields: root.chartVibFields
                                    }
                                }
                            }

                            // ---- 机队页已删（P-distill）----
                            // 原页只有一行 "#sysid flightMode" + 内部黑话空态；
                            // 多机列表并入详情页顶部"机队"分节。

                            // ---- 航线页：航点表 + 属性编辑（S-43 拆分为
                            // components/WaypointPage.qml；结构/交互原样迁移）----
                            WaypointPage {
                                app: root
                                missionModel: missionModel
                                panelWidth: controlPanel.width
                                onFileDialogRequested: missionFileDialog.open()
                            }

                        }   // detailPages 闭合（五页：详情/动力/链路/曲线/航线）
                    }   // 页签内容卡闭合
                }   // tabPageArea 闭合

                // ---- 第二行右列：遥测四格田字（2026-11-18 用户改版；2026-12-14
                // 拆分为 components/TelemetryQuad.qml）----
                // 几何算式、立体边框与"为什么"注释随组件走；主文件只保留
                // 实例化与三个注入（host 仅供复用 telemetryValue/fmtDistance）。
                TelemetryQuad {
                    host: root
                    mapWidthRatio: appSettings.mapWidthRatio
                    lowBatteryPct: appSettings.fleetLowBatteryPct
                }
            }   // midArea 闭合

            // ---- 第三行：飞行控制（固定底部，2026-11-17 三行改版；
            // 2026-11-27 用户决策：单卡内信息/操作分区；2026-12-14 拆为
            // components/ControlPanel.qml）----
            // 布局算式、分区、门禁接线全部随组件走；主文件只保留实例化与
            // 注入（host 供门禁/确认链路/业务状态/触摸档，其余四个是布局
            // 高度与硬下降阈值——组件内看不到 rightPanel / rightTopArea /
            // appSettings 三个 id）。
            // 参数页 2026-10-23 迁入系统设置页（ParamPanel.qml）；
            // 看板页 2026-11-06 P-distill 删除；控制确认弹窗 2026-11-30 删除。
            ControlPanel {
                id: controlPanel
                host: root
                colAvailH: rightPanel.colAvailH
                midRowMinH: rightPanel.midRowMinH
                row1H: rightTopArea.row1H
                alarmDescentRateMps: appSettings.alarmDescentRateMps
            }
        }

        // ============ 机群侧栏（布局第三列，已随恒单机化删除） ============
        // 2026-11-12：第三列整体退役，右栏宽度全额让回（上限 1100 不变）。
    }
    }

    // ============ 地图内容（动态切换父容器） ============
    MapStage {
        id: mapContainer
        parent: contentSwapped ? rightTopArea : leftPanel
        host: root
        missionModelRef: missionModel
        videoStage: videoContainer
    }

    // ============ 图片/视频占位（动态切换父容器） ============
    // 无源折叠态（videoCollapsed，见 rightPanel）高度仅 32px：
    // clip 防止空占位文字/HUD 溢出到地图与控制面板上，大件内容同步隐藏。
    // 2026-12-14 第七批：画面 / 悬浮拖拽 / 角标 chip / HUD 叠层整块拆为
    // components/VideoStage.qml，实例 id 仍为 videoContainer——外部两处
    // 「瞬时归位」守卫（地图工具列）与 root 的 onWidthChanged/onHeightChanged
    // 窗口钳位调用点一行未改。
    //
    // 三个挂载点（2026-10-16 悬浮扩展）保留在主文件：parent 绑定里的
    // rightTopArea.videoHost / leftPanel / root.contentItem 都是 main.qml
    // 的 id（跨组件不可见），故换父写在实例化处，组件经注入的
    // dockSlot / swappedSlot / dropZone 消费。悬浮的 z 序由 contentItem
    // 子项声明顺序保证：本项声明在 mapContainer 之后（画在地图上方）、
    // fullscreenSafetyBar(z=30)/SettingsPage(z=60)/各 Dialog 之前。
    VideoStage {
        id: videoContainer
        parent: (videoFloating || videoDocking) ? root.contentItem
              : contentSwapped ? leftPanel : rightTopArea.videoHost
        host: root
        dockSlot: rightTopArea.videoHost
        swappedSlot: leftPanel
        dropZone: rightPanel
        videoCollapsed: rightPanel.videoCollapsed
        videoLastUrl: appSettings.videoLastUrl
        onVideoSettingsRequested: settingsPage.openPage("video")
    }

    // ============ 全屏安全条（P1-1 评审修复）============
    // 挂载点与 z 序留在主文件：leftPanel 是 main.qml 的 id；z=30 是硬约束
    //（任何全窗覆盖层/浮层不得遮挡本条，见 AGENTS 安全类）。
    // 2026-12-14 第八批：条内两行（安全动作 / 四态聚合）拆为
    // components/FullscreenSafetyBar.qml，门禁与确认链路一行未改。
    FullscreenSafetyBar {
        id: fullscreenSafetyBar
        parent: leftPanel
        host: root
        alarmModelRef: alarmModel
        topBarRef: topBar
        controlPanelRef: controlPanel
        lowBatteryPct: appSettings.fleetLowBatteryPct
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
    // 飞行数据回放（2026-12-11）同理走中转：SettingsPage 自有同名属性会
    // 遮蔽 context property，直接写 `flightRecorder: flightRecorder` /
    // `replayEngine: replayEngine` 是自引用绑定环。
    readonly property var flightRecorderRef: flightRecorder
    readonly property var replayEngineRef: replayEngine
    // ChartExporter 同理走中转：SettingsPage 自有同名属性会遮蔽 context
    // property "chartExporter"，直接写 `chartExporter: chartExporter` 是
    // 自引用绑定环（2026-11-13 曲线配置迁设置页时按 playback 的坑预防）
    readonly property var chartExporterRef: chartExporter
    // 屏幕分档变化（uiScale 绑定写入 Theme.screenScale）时重算左端豁免带：
    // 设置页返回按钮宽度随 screenScale 缩放（S-08）
    Connections {
        target: Theme
        onScreenScaleChanged: root.syncCaptionExcludeLeft()
    }
    SettingsPage {
        id: settingsPage
        anchors.fill: parent
        z: 60
        onVisibleChanged: root.syncCaptionExcludeLeft()
        store: appSettings
        currentVehicle: root.vehicle
        // UX-EF-08：本次飞行分段（录像列表筛选；0 = 尚无会话）
        sessionStartMs: root.flightSessionStartMs
        // 视觉伴飞端连接态（设置页「图传」分类的视觉地址行只做回显）
        visionConnected: visionLink.connected
        // EKF 位定义单一真相注入（飞控信息分类的 EKF 矩阵消费）
        ekfCells: root.ekfCellDefs
        // 遥测曲线配置（2026-11-13 页签减负：曲线页只留看图）——
        // 字段数组/时间窗注入回显，改动经 root.apply* 写回单一真相并持久化
        chartWindowSec: root.chartWindowSec
        chartAltFields: root.chartAltFields
        chartVoltFields: root.chartVoltFields
        chartLinkFields: root.chartLinkFields
        chartVibFields: root.chartVibFields
        chartExporter: root.chartExporterRef
        applyChartWindowSec: root.applyChartWindowSec
        applyChartFields: root.applyChartFields
        resetChartFields: root.resetChartFields
        rerunOnboarding: root.restartOnboarding
        exportDiagnostics: root.exportDiagnosticsBundle
        previewAlertSound: root.previewAlertSound
        exportChartProfile: root.exportChartProfile
        importChartProfile: root.importChartProfile
        mapSource: root.mapSource
        uiScaleValue: root.uiScale
        // 图传预设：数据与落盘函数都归 main.qml（单一真相），设置页只做管理 UI
        videoPresets: root.videoPresets()
        saveVideoPresets: root.saveVideoPresets
        // 机群分类已随恒单机化删除（2026-11-12）
        // 视频回放（2026-10-27）：录制器在 videoStream 组合内，回放独立装配
        recorder: videoStream.recorder
        playback: root.playbackController
        // 飞行数据回放（2026-12-11）：tlog 记录器与重放引擎（context property 中转）
        flightRecorder: root.flightRecorderRef
        replayEngine: root.replayEngineRef
        // 运行态归 main.qml：设置页只发请求（回显经上两行绑定回流）
        onSetMapSourceRequested: root.switchMapSource(source)
        onScenePresetRequested: root.applyScenePreset(key)
        onRequestOfflinePack: {
            offlinePackRadiusKm = 10
            offlinePackZoomMax = Math.max(15, Math.min(18, mapZoom + 1))
            offlinePackDone = false
            offlinePackDialog.open()
        }
        onBackRequested: settingsPage.visible = false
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

    // 任务小结卡已拆入 components/MissionSummaryPopup.qml（2026-12-14）：
    // 弹出时机（接地检测）与数据（missionSummaryRows）仍归 main.qml。
    MissionSummaryPopup {
        id: missionSummaryPopup
        host: root
    }

    // UX-ER-01：首次运行向导（老用户 onboardingDone=true 时永不自动打开）
    Timer {
        id: onboardingStartTimer
        interval: 900
        onTriggered: if (!appSettings.onboardingDone) onboardingWizard.openWizard()
    }
    OnboardingWizard {
        id: onboardingWizard
        initialHost: appSettings.deviceHost
        presets: root.videoPresets()
        videoStreaming: videoStream.streaming
        heartbeatValid: root.vehicle ? root.vehicle.heartbeatValid : false
        preflightReadyCount: root.preflightReadyCount()
        preflightTotalCount: root.preflightChecks().length
        onTestVideoRequested: if (url !== "") root.switchVideoPreset(url)
        onFinished: {
            if (host !== "") appSettings.deviceHost = host
            if (presetUrl !== "") root.switchVideoPreset(presetUrl)
            appSettings.onboardingDone = true
        }
        onSkipped: appSettings.onboardingDone = true
    }

    // ---- UX-ER-06：会话恢复卡（崩溃/断电后）----
    // 启动时只查一次当前上下文（默认 unassigned）的草稿摘要；有内容才弹，
    // 卡片写明"未上传的草稿 + 时间 + 航点数"，恢复走既有 restoreDraft()
    //（不记撤销快照）。只提示不自动恢复——旧任务静默复活比丢草稿更危险。
    property string sessionRestoreKey: ""
    property var sessionRestoreInfo: ({ waypoints: 0, modifiedText: "" })
    function maybeRestoreSession() {
        if (missionModel.count > 0) return
        var key = root.currentDroneKey
        if (root.sessionRestoreKey === key) return
        var info = missionFile.draftInfo(key)
        if (!info.exists || Number(info.waypoints) <= 0) return
        root.sessionRestoreKey = key
        root.sessionRestoreInfo = info
        sessionRestorePopup.open()
    }
    Timer {
        id: sessionRestoreTimer
        interval: 1200
        onTriggered: if (!onboardingWizard.opened) root.maybeRestoreSession()
    }
    // 会话恢复卡已拆入 components/SessionRestorePopup.qml（2026-12-14）：
    // 触发（maybeRestoreSession / sessionRestoreTimer）与状态仍归 main.qml。
    SessionRestorePopup {
        id: sessionRestorePopup
        host: root
    }

    // 命令面板（UX-EF-02，Ctrl+K）已拆入 components/CommandPalettePopup.qml
    //（2026-12-14）：动作注册表（commandRegistry/commandRows/runCommand）与
    // 门禁仍归 main.qml，组件只做搜索、高亮与转发。
    CommandPalettePopup {
        id: commandPalette
        host: root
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
    // S 键图源循环已删（2026-11-16 用户决策）：图源三种由设置页下拉选定，
    // 图层由地图工具列按钮在当前源内切换。F 键保留。
    // M：测距工具开关（QGC 式量距；退出即清点，与 Esc 同语义）
    Shortcut {
        sequence: "M"
        enabled: root._windowShortcutEnabled
        onActivated: {
            root.measureMode = !root.measureMode
            if (!root.measureMode) root.clearMeasure()
        }
    }
    // Ctrl+1：切回带框主图传（G10 / UX-EF-03）。
    // 只在能解析到对应预设时生效；预设改名/改地址后匹配不到就无动作，
    // 不按"第几个"硬编码，避免误切到 SRT/RTSP 等其它源。
    Shortcut {
        sequence: "Ctrl+1"
        enabled: root._windowShortcutEnabled
        onActivated: {
            var url = root.videoPresetUrlForRole("A")
            if (url !== "") root.switchVideoPreset(url)
        }
    }
    // Ctrl+R / Ctrl+M：录像与消息中心（UX-EF-03 补齐）。
    // 与视频区录制按钮、顶栏消息图标共用同一入口，不复制门禁与状态。
    Shortcut {
        sequence: "Ctrl+R"
        enabled: root._windowShortcutEnabled
        onActivated: root.toggleVideoRecording()
    }
    Shortcut {
        sequence: "Ctrl+M"
        enabled: root._windowShortcutEnabled
        onActivated: topBar.toggleMessageCenter()
    }
    // Ctrl+K：命令面板（UX-EF-02）
    Shortcut {
        sequence: "Ctrl+K"
        enabled: root._windowShortcutEnabled
        onActivated: commandPalette.openPalette()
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

    // 消息中心数据源（2026-11-27 用户需求）：原告警时间线升级为统一事件流，
    // alarmModel 仍是瞬时快照，本模型按 diff/事件记录"出现过什么"。
    // 角色：text / time / level(fatal|warn|info) / kind(alarm|statustext|command) /
    //       resolved（告警恢复标记）。最新在前，上限 100 条（环形淘汰最旧）。
    ListModel { id: messageModel }
    property var lastAlarmKeys: []      // 上次刷新时的活跃告警文本集合
    // 命令失败恢复链路（impeccable critique 9 分项）：最后执行的飞行命令
    // 快照（executeConfirmedControl 写入），状态行"重试"按钮消费；
    // _lastFlightStatusCode 供 onStateChanged 识别 Pending→Succeeded/Failed 边沿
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
    // 任务传输状态边沿（消息中心：上传/下载成功与失败各记一条）
    property int _lastMissionUploadState: 0
    property int _lastMissionDownloadState: 0
    // _lastListenPort 已随多链路退役（2026-10-26 路线 B）：一键重启统一
    // restartAll()，无需记忆"最后实际绑定端口"
    // _lastFleetKey 已随恒单机化删除（2026-11-12）：机队模型退役后无指纹可守
    property string _lastAlarmKey: ""   // 告警内容指纹（同上，避免告警弹层高频重建）
    // 飞控 statustext 已入消息流的文本集合（M5）：同文本重发去重，防
    // PreArm 重复消息把消息流刷屏
    property var statustextTimelineKeys: []

    // ---- 消息中心（2026-11-27 用户需求：顶栏图标 + 下拉面板）----
    // 未读数（顶栏角标；面板打开即清零，打开期间新消息不累计——
    // 用户正看着面板，不再算"未读"）
    property int unreadMessageCount: 0
    // 过滤档：all / alarm（系统告警）/ statustext（飞控消息）/ command（操作结果）
    property string messageFilter: "all"

    // 唯一写入入口（告警出现/恢复、飞控 STATUSTEXT、命令与任务结果同源）：
    // level = fatal|warn|info；kind = alarm|statustext|command。
    function pushMessage(text, level, kind, resolved) {
        var panelOpen = topBar.messageCenterOpen
        messageModel.insert(0, {
            text: resolved ? "已恢复 — " + text : text,
            time: Qt.formatDateTime(new Date(), "HH:mm:ss"),
            tMs: Date.now(),
            level: level !== undefined ? level : "info",
            kind: kind !== undefined ? kind : "alarm",
            resolved: resolved === true
        })
        while (messageModel.count > 100)
            messageModel.remove(messageModel.count - 1)
        if (!panelOpen)
            root.unreadMessageCount++
        // 面板关闭时只累计数据；打开时面板自身经 count 变化/onOpened 同步
        // （展示行构建已随组件拆分迁入 MessageCenterPopup，S-43）
        if (panelOpen)
            topBar.refreshMessageCenter()
    }

    function clearMessages() {
        messageModel.clear()
        root.unreadMessageCount = 0
        // 清空后同文本 statustext 可再次入流（去重集合同步复位）
        root.statustextTimelineKeys = []
    }

    // UX-MI-06：曲线事件线数据（告警/命令/消息与曲线同一时间轴）。
    // 只读聚合，不改消息模型；最多取 100 条（与消息中心上限一致）。
    function chartEvents() {
        var out = []
        for (var i = 0; i < messageModel.count; ++i) {
            var m = messageModel.get(i)
            if (m.tMs === undefined || m.tMs <= 0) continue
            // UX-EF-08：曲线只看本次飞行时，事件线同步裁到会话起点之后
            if (root.chartSessionOnly && root.flightSessionStartMs > 0
                    && m.tMs < root.flightSessionStartMs) continue
            out.push({ tMs: m.tMs, level: m.level, kind: m.kind, text: m.text })
        }
        return out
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

    // 机队注册表 ListModel 已随恒单机化删除（2026-11-12）。

    // 原 placePoint() 已删除。它只能生成"固定偏移的假航点链"
    // （每个点在上一个点基础上前移 lon+0.0011 / lat-0.0009），不是真实航点。
    // 现在航点由 addWaypointAt() 按地图点击位置生成，数据在 missionModel 里。

    // 航线文件对话框已拆入 components/MissionFileDialog.qml（2026-12-14，
    // main.qml 巨石拆分第二批）：组件只做呈现与对话框内交互，保存/载入/
    // 草稿恢复/.plan 互操作仍回调 main.qml 的 root 方法。
    MissionFileDialog {
        id: missionFileDialog
        host: root
        listModel: missionListModel
    }

    // ============ 图传预设（连接配置档案） ============
    // 内置默认 = 当前实际链路（树莓派 SRT/RTSP），用户可删可改。
    // videoPresetsJson 的三态语义见 appSettings 处注释。
    readonly property var videoPresetDefaults: [
        { name: "树莓派 SRT",  url: "srt://{host}:8890/stream" },
        { name: "树莓派 RTSP", url: "rtsp://{host}:8554/stream" },
        { name: "树莓派 带框主流", url: "udp://@239.255.42.22:57008" },
        { name: "仿真下视 (WSL)", url: "udp://@:5000" }
    ]
    // 预设里的 {host} 与设备根地址的展开/压缩规则统一在 VideoSource.js
    //（连接、保存、主界面一键重连共用同一份，避免两套逻辑漂移）
    function expandVideoUrl(url) {
        return VideoSource.expand(VideoSource.migrateLegacy(url),
                                  appSettings.deviceHost)
    }
    function compactVideoUrl(url) {
        return VideoSource.compact(VideoSource.migrateLegacy(url),
                                   appSettings.deviceHost)
    }
    function videoPresets() {
        var list = null
        if (appSettings.videoPresetsJson !== "") {
            try {
                var arr = JSON.parse(appSettings.videoPresetsJson)
                if (arr !== null && typeof arr === "object" && arr.length !== undefined)
                    list = arr
            } catch (e) { /* 损坏 JSON 回默认 */ }
        }
        if (list === null)
            list = root.videoPresetDefaults
        // 2026-12-07：B 路 7009 组播随单路带框流退役。用户已持久化的旧
        // 「标注 B」条目也要隐藏，仅删默认数组无法清除 QSettings 旧值。
        var filtered = []
        for (var i = 0; i < list.length; ++i) {
            var item = list[i]
            if (!item)
                continue
            var rawUrl = item.url ? String(item.url) : ""
            // 旧 B 预设已退役，不再出现在列表；其历史连接记忆由
            // expandVideoUrl 迁移到 A 主流。旧 A 预设就地标准化。
            if (VideoSource.isRetiredB(rawUrl))
                continue
            var migratedUrl = VideoSource.migrateLegacy(rawUrl)
            if (migratedUrl !== rawUrl)
                item = { name: item.name || "带框主流", url: migratedUrl }
            filtered.push(item)
        }
        return filtered
    }
    function saveVideoPresets(list) {
        appSettings.videoPresetsJson = JSON.stringify(list)
    }

    // UX-EF-04：预设 MRU（按使用次数置顶，同次数保持稳定原序）。
    function videoPresetUseCounts() {
        if (appSettings.videoPresetMrJson === "") return {}
        try {
            var map = JSON.parse(appSettings.videoPresetMrJson)
            if (map !== null && typeof map === "object") return map
        } catch (e) { /* 损坏回空 */ }
        return {}
    }
    function videoPresetsByMru() {
        var list = root.videoPresets()
        var counts = root.videoPresetUseCounts()
        var decorated = []
        for (var i = 0; i < list.length; ++i) {
            var n = (list[i] && list[i].name) ? String(list[i].name) : ""
            decorated.push({ item: list[i], count: counts[n] || 0, order: i })
        }
        decorated.sort(function(a, b) {
            if (a.count !== b.count) return b.count - a.count
            return a.order - b.order
        })
        var out = []
        for (var k = 0; k < decorated.length; ++k) out.push(decorated[k].item)
        return out
    }
    function recordVideoPresetUse(presetUrl) {
        var list = root.videoPresets()
        var name = ""
        for (var i = 0; i < list.length; ++i) {
            if (list[i] && root.expandVideoUrl(list[i].url) === root.expandVideoUrl(presetUrl)) {
                name = list[i].name
                break
            }
        }
        if (name === "") return
        var counts = root.videoPresetUseCounts()
        counts[name] = (counts[name] || 0) + 1
        appSettings.videoPresetMrJson = JSON.stringify(counts)
    }
    // “上次使用”行：只显示能匹配到预设名的最近地址（避免展示裸 URL）。
    function lastUsedPresetName() {
        if (appSettings.videoLastUrl === "") return ""
        var target = root.expandVideoUrl(appSettings.videoLastUrl)
        var list = root.videoPresets()
        for (var i = 0; i < list.length; ++i) {
            if (list[i] && root.expandVideoUrl(list[i].url) === target)
                return list[i].name
        }
        return ""
    }

    // ---- 每机视频地址记忆（机群功能）----
    // 连接图传时把地址记到"当时的当前飞机"名下；机群面板点行切换时，
    // 目标机有记忆地址 → 自动接入它的流（"快速切换不同飞机的监控视图"）。
    // 没有当前飞机时连接的视频不归属任何机（仅存 videoLastUrl 全局档）。
    function fleetVideoUrl(sysid) {
        if (appSettings.fleetVideoJson === "" || sysid <= 0) return ""
        try {
            var map = JSON.parse(appSettings.fleetVideoJson)
            if (map !== null && typeof map === "object") {
                var saved = map[String(sysid)]
                return saved !== undefined && saved !== ""
                        ? root.expandVideoUrl(String(saved)) : ""
            }
        } catch (e) { /* 损坏 JSON 回无记忆 */ }
        return ""
    }
    function saveFleetVideoUrl(sysid, url) {
        if (sysid <= 0) return
        url = root.expandVideoUrl(url)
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

    // 每机呼号与机群切机入口已随恒单机化删除（2026-11-12）。
    // 每机视频地址记忆（fleetVideoJson）保留。

    // ============ 图传配置入口（2026-11-13 统一到设置页）============
    // 原「连接图传」对话框（地址 + 传输模式 + 预设 + 连接）已删：
    // 地址/传输模式/预设/连接/断开全部收进「系统设置 → 图传」分类，
    // 视频区状态 chip 与顶栏均不再弹配置层（单一配置入口，避免两套表单
    // 双份维护）。视频区的连接/断开快捷按钮仍保留（纯动作，不配置）。

    // 离线包（瓦片预下载）对话框已拆入 components/OfflinePackDialog.qml
    //（2026-12-14）：半径/细节级别/图层参数与「已就绪」标记仍归 root 持有，
    // 组件经 host 读写；下载器是 C++ 上下文属性。
    OfflinePackDialog {
        id: offlinePackDialog
        host: root
    }

    // 退出确认对话框已拆入 components/ExitConfirmDialog.qml（2026-12-14）：
    // 清理出口 root.beginShutdown() 不变，组件只负责确认与转发。
    ExitConfirmDialog {
        id: exitConfirmDialog
        host: root
    }

    // ============ 曲线序列配置（2026-11-13 迁设置页「遥测曲线」）============
    // 原 Dialog 已删除：每序列 左轴/右轴/关闭 三态改由设置页直接操作注入的
    // chartXxxFields，回调 root.applyChartFields(group, defs) 赋值并持久化。
    // 曲线页只留看图（视图切换/清空采样/导出 CSV）。

    // ============ 曲线方案存档（2026-11-13 迁设置页「遥测曲线」）============
    // 原 Dialog 已删除：保存/载入/删除改由设置页消费注入的 chartExporter 与
    // root.exportChartProfile / root.importChartProfile —— 存档文件语义不变
    //（文档/PlanMap 下的 .json，发文件即分享）。

    // ============ 视觉降落（2026-11-28）============
    // 原地图左下角的视觉浮层面板已删除（同日用户决策）：状态信息并入
    // 「控制 → 飞行状态」栏的 VisionStatusBlock，任务开关（视觉降落/
    // 视觉中止）并入「控制操作」栏，与「返航入槽」同组。制导与标记检测
    // 仍全部在 WSL 伴飞端完成（方案文档第 7 节），链路见
    // src/control/visionlink.h。
}
