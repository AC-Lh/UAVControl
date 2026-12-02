import QtQuick 2.12
import QtQuick.Window 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12
import QtPositioning 5.12
import Qt.labs.settings 1.0
import "components"
import "components/Coords.js" as Coords
import "components/StatustextCn.js" as StatustextCn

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
        case "guided":
            return v.armed && v.flightMode === "GUIDED"
                    && v.gpsValid && v.positionValid
        case "roi": return v.armed
        case "dock":
            // 返航入槽（方案 v1.1 2.③；2026-11-30 改标准返航）：飞机必须
            // 已在空中，且伴飞端在线
            return v.armed && v.gpsValid && v.positionValid && v.homeValid
                    && visionLink.connected
        case "mode": return true
        default: return false
        }
    }

    function controlActionDisabledReason(action) {
        var v = root.vehicle
        if (!flightControl.canControl)
            return flightControl.blockReason
        if (!controlConfirmCheck.checked)
            return "请先勾选控制确认"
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
        case "guided":
            if (!v.armed)
                return "指点飞行需要先解锁"
            if (v.flightMode !== "GUIDED")
                return "指点飞行需要切换到 引导(GUIDED) 模式"
            if (!v.gpsValid || !v.positionValid)
                return "指点飞行需要有效 GPS 和位置"
            return ""
        case "roi":
            return v.armed ? "" : "设置兴趣点需要先解锁"
        case "dock":
            if (!v.armed)
                return "返航入槽需要飞机已在空中"
            if (!v.gpsValid || !v.positionValid)
                return "返航入槽需要有效 GPS 与位置"
            if (!v.homeValid)
                return "返航入槽需要有效 Home（机槽）点"
            if (!visionLink.connected)
                return "视觉伴飞端未连接（WSL vision_service）"
            return ""
        case "mode":
            return ""
        default:
            return "不支持的控制操作"
        }
    }

    function controlGateSummary() {
        // 链路未连接/busy 等 blockReason 态不在此重复——命令状态行
        // statusText 已承载同义文案（2026-10-23 用户截图反馈两行红字重复）。
        // 本行只留确认提示与逐操作前置条件。
        if (!flightControl.canControl)
            return ""
        if (!controlConfirmCheck || !controlConfirmCheck.checked)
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
        return reasons.join("；")
    }

    // 唯一执行收口：requestControl 直接调它（无弹窗）。首行仍复判
    // 勾选与逐操作前置条件——双保险，防双击/状态在两次求值之间变化。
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
            // 地面站只做任务级开关（方案第 8 节），不重复制导
            visionLink.startReturnDocking()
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

        // 机队列表模型已随恒单机化删除（2026-11-12）：机群列/他机机标
        // 退役后无消费者，机队指纹同批移除。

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
        // 阈值可配（设置页「通用」，默认 20%，10~40）：appSettings 是唯一真相。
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
                // 汉化词典命中显示中文，未命中保留英文原文（2026-11-27）
                text: "飞控告警：" + root.statustextCn(v.lastStatustext),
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
        var alarmLevels = {}
        for (var ai = 0; ai < alarmRows.length; ++ai) {
            currentKeys.push(alarmRows[ai].text)
            alarmLevels[alarmRows[ai].text] = alarmRows[ai].level
        }
        for (var aj = 0; aj < currentKeys.length; ++aj) {
            if (root.lastAlarmKeys.indexOf(currentKeys[aj]) < 0)
                root.pushMessage(currentKeys[aj],
                                 alarmLevels[currentKeys[aj]] || "warn",
                                 "alarm", false)
        }
        for (var ak = 0; ak < root.lastAlarmKeys.length; ++ak) {
            if (currentKeys.indexOf(root.lastAlarmKeys[ak]) < 0)
                root.pushMessage(root.lastAlarmKeys[ak], "info", "alarm", true)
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
                // 时间线与告警条同一份汉化文本（2026-11-27）：去重键也用
                // 译文，同一消息的中英文两次到达不会记成两条
                var stCn = root.statustextCn(st.text)
                if (root.statustextTimelineKeys.indexOf(stCn) < 0) {
                    root.statustextTimelineKeys.push(stCn)
                    root.pushMessage(stCn, st.severity <= 2 ? "fatal" : "warn",
                                     "statustext", false)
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
            if (controlConfirmCheck)
                controlConfirmCheck.checked = false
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
    // 才可点（知悉/弹列表）——此时把右端豁免扩到"设置组 76 + 组间距 +
    // 条宽"；无告警回落 76，告警条区域保持可拖窗（它只是状态显示）。
    // 图传组已删（2026-11-13）——原并入本账的 chip/连接按钮宽度项随之退役，
    // 顶栏只剩告警条一项动态可点区。
    // framelessHelper 由 main.cpp setContextProperty 注入（测试环境没有，
    // typeof 守卫静默跳过）。
    // 顶栏右端豁免带（HTCAPTION 拖动区纯几何判定）：
    // 右端可点区 = 设置/退出组 + 分组细线 + 安全检测徽章（恒可点）
    // + 告警胶囊（有告警才可点）。2026-11-27 顶栏改版后两项都在右端，
    // 宽度变化（检查计数/告警条显隐）都必须重算。
    function syncAlarmBarCaptionExclude() {
        if (typeof framelessHelper === "undefined") return
        // 右端累加（自右向左）：设置/退出组 76 + 分组细线 1 + 消息图标
        // + 安全检测徽章 + 有告警时的告警胶囊；相邻项间距 spaceLG。
        var width = 76 + 1 + Math.round(messageButton.width)
                    + Math.round(preflightBadge.width)
                    + Theme.spaceLG * 3
        if (alarmBar.visible)
            width += Math.round(alarmBar.width) + Theme.spaceLG
        framelessHelper.setCaptionExcludeRight(width)
    }

    // 左端豁免带（S-08，2026-12-02 审查）：主界面按顶栏"链路丢失/未连接 ·
    // 点击重启"可点文本的实际右缘计算；设置页覆盖时按「‹ 返回」右缘计算
    //（后者随 screenScale 缩放，固定 96px 在 1.4 档会被按钮越过）。
    function syncCaptionExcludeLeft() {
        if (typeof framelessHelper === "undefined") return
        var left = 0
        if (settingsPage.visible) {
            left = Math.round(settingsPage.captionExcludeLeft)
        } else if (linkStatusText.restartable) {
            left = Math.round(linkStatusText.mapToItem(
                                  null, linkStatusText.width, 0).x)
        }
        framelessHelper.setCaptionExcludeLeft(left)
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

    // 图传连接/断开唯一逻辑入口（视频区快捷按钮共用一套行为）。
    // 已连接断开；未连接时有保存配置一键直连（同址记到当前飞机名下），
    // 无保存地址时跳「系统设置 → 图传」——地址/传输模式/预设只在那里配
    //（2026-11-13 用户要求：图传配置统一收起，顶栏不再留配置按钮）。
    function toggleVideoConnection() {
        if (videoStream.streaming) {
            videoStream.stop()
        } else if (appSettings.videoLastUrl !== "") {
            videoStream.transport = appSettings.videoLastTransport
            videoStream.start(appSettings.videoLastUrl)
            root.saveFleetVideoUrl(root.activeDroneSysid,
                                   appSettings.videoLastUrl)
        } else {
            settingsPage.openPage("video")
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

    // 当前时间窗内的样本切片（负索引取尾部）；图表与窗说明都消费它
    readonly property var chartWindowedSamples:
        chartSnapshot.slice(Math.max(0, chartSnapshot.length - chartWindowSec * 2))

    // ---- 曲线序列定义（自定义指标的单一真相）----
    // 曲线页三张图与"指标配置"弹窗、Qt.labs.settings 持久化三方共用。
    // enabled/axis 可被用户改（配置弹窗/图例开关），key/name/color/unit 固定。
    // 图表实例绑定此属性（不写内联数组）——否则配置改了曲线不跟。
    property var chartAltFields: [
        { key: "alt",  name: "高度", colorKey: "accent",  color: Theme.accent,  unit: "m",   axis: "l" },
        { key: "spd",  name: "地速", colorKey: "warning", color: Theme.warning, unit: "m/s", axis: "r" },
        { key: "climb",name: "升降", colorKey: "success", color: Theme.success, unit: "m/s", axis: "r" }
    ]
    property var chartVoltFields: [
        { key: "volt", name: "电压", colorKey: "danger",  color: Theme.danger,  unit: "V", axis: "l" },
        { key: "rem",  name: "剩余", colorKey: "success", color: Theme.success, unit: "%", axis: "r" }
    ]
    property var chartLinkFields: [
        { key: "rssi",    name: "RSSI", colorKey: "accent",    color: Theme.accent, unit: "%", axis: "l" },
        { key: "remrssi", name: "远端", colorKey: "secondary", color: Theme.chartSecondary, unit: "%", axis: "r" }
    ]
    // L3 机体振动：VIBRATION 三轴原值（m/s²）。序列色沿用飞行图三色系
    //（accent/warning/success），同一色系跨图同语义不新增色板
    property var chartVibFields: [
        { key: "vibx", name: "X", colorKey: "accent",  color: Theme.accent,  unit: "m/s²", axis: "l" },
        { key: "viby", name: "Y", colorKey: "warning", color: Theme.warning, unit: "m/s²", axis: "l" },
        { key: "vibz", name: "Z", colorKey: "success", color: Theme.success, unit: "m/s²", axis: "l" }
    ]

    // 语义色档 → 当前主题令牌（S-41）：序列只持久化 colorKey，切主题时
    // 重新解析取色；直接存 Theme.accent 的求值快照会永远停在旧色板
    function seriesColor(key) {
        switch (key) {
        case "warning":   return Theme.warning
        case "success":   return Theme.success
        case "danger":    return Theme.danger
        case "secondary": return Theme.chartSecondary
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
        property string visionEndpoint: "127.0.0.1:8765"
        onVisionEndpointChanged: visionLink.endpoint = visionEndpoint
        // 遥控器轴映射（2026-11-30）：roll,pitch,throttle,yaw 四段，段内
        // `<轴>` 或 `-<轴>`（取反），轴 = X/Y/Z/R/U/V。摇杆面板里改，这里
        // 落盘；仿真默认 "x,y,z,r"（WinMM 发射机常见轴序，XInput 手柄同序）。
        property string rcAxisMap: "x,y,z,r"
        onRcAxisMapChanged: rcInput.axisMap = rcAxisMap
        // 图传预设（JSON 数组 [{name,url}]，与 chartFieldConfig 同惯例）。
        // "" = 首次未改过（用内置默认）；"[]" = 用户删光（尊重选择，
        // 不再复活默认）；JSON 损坏 = 回默认（不让坏数据卡启动）
        property string videoPresetsJson: ""
        // 每机视频地址记忆（机群功能，JSON 对象 {"sysid": "url"}）：
        // 连接图传时记到"当时的当前飞机"名下，机群面板切机时按它自动
        // 重连该机的流。"" = 无记忆（{}）；损坏 JSON 回空（不卡启动）
        property string fleetVideoJson: ""
        // ---- 机群设置（2026-11-06 设置页「机群」分类）----
        // 低电告警阈值（%）：低电 fatal 告警与电池余量盘红档共用本值
        //（范围 10~40，设置页 IntValidator 夹紧；损坏/越界按默认 20 走）。
        property int fleetLowBatteryPct: 20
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
        visionLink.endpoint = appSettings.visionEndpoint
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
        // 惯例）：顶栏属"chrome 层"，比工作区亮一档（平色 chromeSurface），
        // 一眼分清全局状态条与业务面板；底部 1px borderStrong 保证分界可读。
        // 2026-11-27 去 AI 味：原 chrome 微渐变删除，全库禁止渐变/发光/投影。
        // 高度 32 与市面 GCS 顶栏下限一致（原 30 塞 22px 徽章偏挤），
        // 须与 main.cpp 的 setTitleBarHeight(32) 保持同步。
        Rectangle {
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
                        // 左端豁免带随可点文本的实际右缘变化（S-08）：固定 96px
                        // 时"链路丢失 · 点击重启"整块落在 HTCAPTION 拖动区里
                        onWidthChanged: root.syncCaptionExcludeLeft()
                        onXChanged: root.syncCaptionExcludeLeft()
                        onRestartableChanged: root.syncCaptionExcludeLeft()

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
                    drainRate: root.batteryDrainRate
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
                        badgeCount: root.unreadMessageCount
                        onClicked: messageCenterPopup.opened
                                   ? messageCenterPopup.close()
                                   : messageCenterPopup.open()
                    }

                    Popup {
                        id: messageCenterPopup
                        // 右对齐到消息图标下方（顶栏 32 高，弹层从 y≈32 起）
                        x: messageButton.width - width
                        y: messageButton.height + 4
                        width: Math.round(420 * uiScale)
                        height: Math.round(460 * uiScale)
                        padding: Theme.spaceMD
                        modal: false
                        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
                        enter: PopupEnterTransition { }
                        exit: PopupExitTransition { }
                        // 打开即视为已读（角标清零）；事件流本身保留供回溯。
                        // 关闭期间只累计事件、不重建展示行（S-32）
                        onOpened: {
                            root.unreadMessageCount = 0
                            root.refreshMessageRows()
                        }

                        background: Rectangle {
                            color: Theme.surface
                            radius: Theme.radiusControl
                            border.width: 1
                            border.color: Theme.borderStrong
                        }

                        contentItem: ColumnLayout {
                            spacing: Theme.spacePill

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacePill
                                Text {
                                    text: "消息中心"
                                    font.pixelSize: Theme.fontEmphasis
                                    font.bold: true
                                    color: Theme.textPrimary
                                    Layout.fillWidth: true
                                }
                                Text {
                                    text: messageModel.count + " 条"
                                    font.pixelSize: Theme.fontCaption
                                    font.family: Theme.fontFamilyMono
                                    color: Theme.textSecondary
                                }
                                ActionButton {
                                    text: "清空"
                                    implicitHeight: 24
                                    font.pixelSize: Theme.fontCaption
                                    Layout.preferredWidth: Math.round(52 * uiScale)
                                    enabled: messageModel.count > 0
                                    baseColor: Theme.border
                                    pressedColor: Theme.surfacePressed
                                    Accessible.name: "清空全部消息记录"
                                    onClicked: root.clearMessages()
                                }
                            }

                            // 过滤档：全部 / 告警 / 飞控 / 操作（kind 单一判据）
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spaceXS
                                Repeater {
                                    model: [["all", "全部"], ["alarm", "告警"],
                                            ["statustext", "飞控"], ["command", "操作"]]
                                    delegate: ActionButton {
                                        text: modelData[1]
                                        implicitHeight: 22
                                        font.pixelSize: Theme.fontCaption
                                        Layout.fillWidth: true
                                        readonly property bool isCurrent:
                                            root.messageFilter === modelData[0]
                                        baseColor: isCurrent ? root.accentColor : Theme.border
                                        pressedColor: isCurrent ? Theme.accentBright
                                                                : Theme.surfacePressed
                                        Accessible.name: "筛选" + modelData[1] + "消息"
                                        onClicked: {
                                            root.messageFilter = modelData[0]
                                            root.refreshMessageRows()
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 1
                                color: Theme.border
                            }

                            ListView {
                                // ListView 虚拟化（S-32）：原 Column+Repeater 会
                                // 为最多 100 条全部实例化委托，且每次消息都重建
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                visible: root.messageRows.length > 0
                                clip: true
                                model: root.messageRows
                                spacing: Theme.spacePill
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar { }

                                delegate: RowLayout {
                                    width: ListView.view ? ListView.view.width : 0
                                    spacing: Theme.spaceXS

                                    Rectangle {
                                        width: 6; height: 6; radius: 3
                                        Layout.alignment: Qt.AlignTop
                                        Layout.topMargin: 5
                                        color: root.levelColor(modelData.level)
                                    }
                                    Text {
                                        text: modelData.time
                                        font.pixelSize: Theme.fontCaption
                                        font.family: Theme.fontFamilyMono
                                        color: Theme.textSecondary
                                        Layout.alignment: Qt.AlignTop
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 0
                                        Text {
                                            Layout.fillWidth: true
                                            // 飞控原文/告警文本：PlainText 防富文本伪造
                                            text: modelData.text
                                            textFormat: Text.PlainText
                                            font.pixelSize: Theme.fontBody
                                            color: modelData.resolved
                                                   ? Theme.success
                                                   : (modelData.level === "info"
                                                      ? Theme.textSecondary
                                                      : Theme.textPrimary)
                                            wrapMode: Text.WordWrap
                                        }
                                        Text {
                                            // 类型角标（告警本身已语义自明，不再标注）
                                            visible: modelData.kind !== "alarm"
                                            text: root.messageKindLabel(modelData.kind)
                                            font.pixelSize: Theme.fontCaption
                                            color: Theme.textSoft
                                        }
                                    }
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                visible: root.messageRows.length === 0
                                text: "暂无消息"
                                font.pixelSize: Theme.fontBody
                                color: Theme.textSecondary
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                topPadding: Theme.spaceLG
                            }
                        }
                    }
                }

                // ============ 安全检测徽章（2026-11-27 用户决策）============
                // 起飞前检查从控制页迁入顶栏：图标 + 计数常驻，点击弹完整
                // 清单（名称/状态/未就绪原因/子系统摘要）。判据单一真相仍是
                // root.preflightChecks()——本组件只做呈现，不复制任何门禁。
                PreflightBadge {
                    id: preflightBadge
                    Layout.alignment: Qt.AlignVCenter
                    checks: root.preflightChecks()
                    readyCount: root.preflightReadyCount()
                    healthText: root.healthSummary()[0]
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
                    visible: alarmModel.count > 0
                    Layout.alignment: Qt.AlignVCenter
                    Layout.maximumHeight: 26
                    implicitHeight: 24
                    // 紧凑胶囊（2026-11-27）：首条告警最多 420 逻辑像素宽，
                    // 其余靠计数 + 弹层；不再铺满顶栏——原先整行绿底/红底
                    // 横幅是顶栏最显眼的"丑"来源。
                    Layout.preferredWidth: Math.min(
                        Math.round(alarmBarRow.implicitWidth + Theme.spaceMD * 2),
                        Math.round(420 * uiScale))
                    radius: Theme.radiusControl
                    color: Theme.alarmSurface

                    // 顶栏右端豁免带同步：徽章/条宽变化时重算（HTCAPTION）
                    onWidthChanged: root.syncAlarmBarCaptionExclude()
                    Connections {
                        target: alarmModel
                        onCountChanged: root.syncAlarmBarCaptionExclude()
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
                    border.width: activeFocus ? 2 : 1
                    border.color: activeFocus ? Theme.accent : Theme.alarmBorder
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
                            visible: root.width >= 1200
                            // alarmText 含飞控 STATUSTEXT：PlainText 防富文本伪造
                            text: root.alarmText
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
                            visible: alarmModel.count > 1
                                     || (alarmModel.count > 0 && root.width < 1200)
                            Layout.alignment: Qt.AlignVCenter
                            width: alarmCountText.width + 12
                            height: 16
                            radius: Theme.radiusControl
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
                        // 胶囊≤420 宽：弹层放宽到至少 340，保证时间线可读
                        width: Math.max(parent.width, Math.round(340 * uiScale))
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
                            // 告警多时内部滚动（S-28）：原先 Repeater 直接平铺在
                            // ColumnLayout 里，超过约 6 条会被压缩/裁切，而弹层是
                            // "看全当前告警"的唯一入口
                            Flickable {
                                id: alarmScroll
                                Layout.fillWidth: true
                                Layout.fillHeight: true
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
                                }
                            }

                            // 历史回溯统一走消息中心（2026-11-27）：本弹层只负责
                            // "当前活跃告警"，同一份事件流不在两处展示。
                            ActionButton {
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacePill
                                text: "打开消息中心（" + messageModel.count + " 条记录）"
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
            // 三行之间的区间隔（2026-11-17 三行改版）：spaceXL=24，
            // 与设置页分节同构；行内组距由各行内部承担
            spacing: Theme.spaceXL
            // 可用栏高（2026-11-17 三行改版）= 窗口高 − 顶栏 32：外层
            // ColumnLayout 只有两项（顶栏 32 + 本栏 fillHeight 吃满余量）。
            // 行高公式禁止读 rightPanel.height / mainLayout.height——布局
            // 高度经布局引擎重入子项约束求值（子项 preferredHeight 又读它），
            // 真启动实测报 "Binding loop detected for property row1H"；
            // 与 leftPanel 宽度必须用 root.width 而非 mainLayout.width 是
            // 同一教训（见 leftPanel 注释）。
            readonly property real colAvailH: root.height - 32

            // 第二行最小生存高（2026-11-18 溢出修复）：页签内容视口必须
            // 容下动力/链路两页的最高需求——动力页 PACK 头 ~20 + 间距 12
            // + 电机卡 222 = 254；链路页头部 ~20 + 12 + 信号卡 232 = 264，
            // 头部行高随字体缩放（125% 时 ~23）再加余量 → 内容区 272，
            // 加内容卡上下边距 spaceSM×2 = 288。第三行内容暴涨（连接后
            // 操作受限/statustext/着陆卡）时优先压第三行——controlFlick
            // 滚动兜底可达，第二行信息直览不裁切（去滚动语义）。
            readonly property real midRowMinH: 288

            // ---- 第一行：图传视频（左）| 主飞行显示 PFD（右）----
            // 2026-11-17 三行改版（用户需求）：右栏收拢为三行——第一行
            // 视频+PFD、第二行 页签区|遥测三卡、第三行 飞行控制固定底部。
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
            Item {
                id: rightTopArea
                Layout.fillWidth: true
                // 注意必须限定 rightPanel. —— videoCollapsed 声明在祖先
                // ColumnLayout 上，QML 作用域不含中间祖先的自有属性
                //（非限定引用是运行时 ReferenceError，qmllint 查不出来）
                // 高度公式按 videoHost 宽算（2026-10-21 比例贴合收紧）：
                // 画面贴合画幅无上下黑边，画幅未知回退 16:9；非互换态上限
                // 0.42 栏高（2026-10-22 表盘加大档），下限 160。
                // 三行改版（2026-11-17）新增 PFD 下限：PFD 挂载时行高
                // ≥ PFD 高 + spaceLG 组内呼吸——PFD 竖向居中不被裁。
                // 无绑定环：videoHost 宽依赖本区宽度（横向）、行高依赖
                // videoHost 宽与 root.pfdHeight（后者只随 controlPanel 宽
                // 分档），全部输入互不依赖对方的高度。
                readonly property real videoAspectH:
                    videoHost.width / (root.streamAspect > 0 ? root.streamAspect : (16 / 9))
                // PFD 挂载判据：互换态与窄栏（<600，同旧仪表列断点）隐藏，
                // videoHost 右缘回落本区右缘
                readonly property bool pfdDocked:
                    !root.contentSwapped && controlPanel.width >= 600
                // 驻泊态行高 = PFD 高 + spaceSM，并钳到可用高度的 30%
                //（2026-11-18 二次修复）：原公式是纯固定值，矮窗口里第一行
                // 与第三行各自"按内容取高"，两者之和超可用高度时中间行
                // 被压成 0、第三行溢出窗口底缘（真启动截图实证）。第一/
                // 第三行都改成随 colAvailH 收缩，中间信息行才有生存空间。
                // 1080p 下 248 < 314 不触发，主场景尺寸不变。
                readonly property real row1H: rightPanel.videoCollapsed ? 32
                    : !root.contentSwapped
                      ? (pfdDocked
                         ? Math.min(root.pfdHeight + Theme.spaceSM,
                                    rightPanel.colAvailH * 0.30)
                         : Math.min(rightPanel.colAvailH * 0.42, Math.max(160, videoAspectH)))
                      : rightPanel.colAvailH / 4
                Layout.preferredHeight: row1H
                Layout.maximumHeight: row1H
                // 下限 132：PFD 收到该高度仍可读（仪表内部字号随直径自适应）
                Layout.minimumHeight: rightPanel.videoCollapsed ? 32
                                      : Math.min(160, rightPanel.colAvailH * 0.30)

                // 中左：视频宿主（videoContainer 动态挂这里，见其 parent 绑定）。
                // PFD 隐藏（互换态/窄栏）时右缘回落本区右缘（spaceSM 呼吸）。
                Item {
                    id: videoHost
                    anchors {
                        top: parent.top; bottom: parent.bottom
                        topMargin: Theme.spaceSM
                        left: parent.left; leftMargin: Theme.spaceSM
                        right: rightTopArea.pfdDocked ? pfdInstrument.left : parent.right
                        rightMargin: Theme.spaceSM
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

                // 右：主飞行显示（PFD，图二稿）——[THR][空速带][姿态仪][高度带][V/S]
                // 单组件承载（2026-10-22 移植），内含 valid 遮罩/Accessible/
                // 边缘淡出。高度 = root.pfdHeight（gaugeSize × 1.25），宽度由
                // 组件 implicitWidth 按 height 推导——不设 width（拉伸变形），
                // 锚右缘垂直居中。三行改版前 PFD 与罗盘同行排在第二行仪表区。
                DronePFD {
                    id: pfdInstrument
                    anchors {
                        right: parent.right; rightMargin: Theme.spaceSM
                        verticalCenter: parent.verticalCenter
                    }
                    visible: rightTopArea.pfdDocked
                    // 高度跟随行高（2026-11-18 二次修复）：行高被 colAvailH
                    // 收缩时固定 pfdHeight 会溢出第一行、压到第二行上。
                    // 1080p 下行高 248 ≥ pfdHeight 不触发，尺寸不变。
                    height: Math.min(root.pfdHeight, rightTopArea.row1H - Theme.spaceSM)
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
                            // 2026-11-18 去滚动改版（信息界面禁止滑动）：页面级
                            // Flickable 退役，内容直挂 StackLayout——航点表吃余量
                            //（fillHeight + 96 下限保空态可见），表内滚动是列表
                            // 控件本性；其余内容按序直览。编辑区出现时列表弹性
                            // 让位，不再压成 0 高。
                            ColumnLayout {
                                id: missionPageCol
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
                                        font.pixelSize: Theme.fontCaption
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
                                            if (missionControl.uploadState === 2) {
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
                                    // 2026-11-18 去滚动改版：吃第二行余量
                                    //（fillHeight），96 下限保证空态提示可见；
                                    // 编辑区出现时列表弹性让位（fillHeight），
                                    // 航点在表内滚动。
                                    Layout.fillHeight: true
                                    Layout.minimumHeight: Math.max(96,
                                        Math.min(160,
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
                            }   // missionPageCol 闭合（航线页直览）

                        }   // detailPages 闭合（五页：详情/动力/链路/曲线/航线）
                    }   // 页签内容卡闭合
                }   // tabPageArea 闭合

                // ---- 第二行右列：遥测四格田字（2026-11-18 用户改版）----
                // 地速 / 电池余量 / Home 距离 / 罗盘 2×2 等分田字格——原三卡
                // 竖排（图四五六稿）加宽为双列，电池卡拆分（余量与 Home 距离
                // 各占一格）。互换态保持可见（纯遥测，不随视频去留）。凹陷
                // 仪表井沿用旧视频侧仪表列的立体语言（gaugePanel 井底 +
                // gaugeBezel 外线 + 内亮环 + 上/左内影 下/右内光）。
                // 2026-11-18 去滚动改版（信息界面禁止滑动）：列内滚动兜底
                // 退役，GridLayout 直挂吃满第二行——四格 fillHeight 等分
                //（preferred 170，田字对齐），窗口矮时格子收紧到 148 下限
                // 而不是滚动。
                GridLayout {
                    id: sideCardGrid
                    // 宽度必须双向锁死（2026-11-18 二次修复）：只写 preferredWidth
                    // 时，四格内仪表的隐式宽度（DroneBattery 200 / DistanceBar 144
                    // / SpeedArc 144）经 GridLayout 传导成 implicitWidth≈738，
                    // RowLayout 的隐式下限压不住它——实测田字格吃走 738px，
                    // 页签区只剩 205、内容卡 103，三卡被挤成窄条（真启动
                    // DBG 实测 midArea=955 tabPage=205 side=738）。
                    // maximumWidth 钳住隐式下限；四格显式 preferredWidth 使
                    // GridLayout 隐式宽 = 2×180+8 = 368，与公式自洽。
                    // 0.31 比例：955 宽档 → 296，让内容卡拿到 555（三列阈值
                    // 528 + margins），三卡才能并排显示全部 7 行。
                    // 宽度按"剩余可用"反算（S-40）：原 220 硬地板在 1024
                    // 最小窗（地图优先 0.66 档右栏约 344）把内容卡挤到 ~30px。
                    // 下限收到 170（单列仪表仍可读），上限 368（2×180+8）。
                    readonly property int cardW: {
                        var avail = rightPanel.width
                                    - Math.round(70 * Theme.screenScale)
                                    - 300 - Theme.spaceLG * 2
                        return Math.round(Math.max(170, Math.min(368, avail)))
                    }
                    Layout.preferredWidth: cardW
                    Layout.maximumWidth: cardW
                    Layout.minimumWidth: 170
                    Layout.fillHeight: true
                    // 窄宽档单列（S-40）：两列时每格不足 85px，仪表降级失效
                    columns: cardW < 300 ? 1 : 2
                    columnSpacing: Theme.spaceSM
                    rowSpacing: Theme.spaceSM

                        // === 格 1（左上）：关键遥测——地速半圆表 ===
                        // "关键遥测"标题（原第一行标题行迁入，契约锚定不得改名）
                        // 相对高度 AltitudeStrip 已退役（2026-11-18 用户决策：
                        // DronePFD 内高度带已覆盖同一数据，双处同显冗余）。
                        // SpeedArc 给足高度：刻度数字按 R+14 极坐标定位，
                        // 矮表时上刻度撞顶部注记（重叠实测），格高 ≥170。
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            // 显式首选宽（2026-11-18 二次修复）：让 GridLayout
                            // 隐式宽 = 2×180+8 而不是被仪表隐式宽撑到 738
                            Layout.preferredWidth: 180
                            Layout.preferredHeight: 170
                            // 不设最小值（2026-11-18 二次修复）：任何 minimum
                            // 都会顶住父行预算，矮窗口下把整格网格挤出行外覆盖
                            // 第三行。允许压扁 + clip，内部仪表尺寸已按格高
                            // 自适应（CompassGauge/DistanceBar 的 min 公式）。
                            radius: Theme.radiusControl
                            color: Theme.gaugePanel
                            border.width: 1
                            border.color: Theme.gaugeBezel
                            // 裁到格框内：极端矮格时仪表骨架不溢出盖邻居
                            clip: true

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
                                anchors.fill: parent
                                anchors.margins: Theme.spaceSM
                                spacing: Theme.spaceXS

                                Text {
                                    text: "关键遥测"
                                    font.pixelSize: Theme.fontGaugeTick
                                    font.bold: true
                                    color: Theme.gaugeTickSec
                                }

                                // 地速半圆表（0~30 m/s 量程，与 ASPD 竖条同量程）
                                SpeedArc {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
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

                        // === 格 2（右上）：电池余量 ===
                        // 电池条沿用详情卡同款 DroneBattery（2026-11-10 决策）。
                        // DroneBattery 内部对余量 -1 已做"余量未报告"呈现
                        //（壳体骨架 + "—" + 状态语），不需要再包判据。
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            // 显式首选宽（2026-11-18 二次修复）：让 GridLayout
                            // 隐式宽 = 2×180+8 而不是被仪表隐式宽撑到 738
                            Layout.preferredWidth: 180
                            Layout.preferredHeight: 170
                            // 不设最小值（2026-11-18 二次修复）：任何 minimum
                            // 都会顶住父行预算，矮窗口下把整格网格挤出行外覆盖
                            // 第三行。允许压扁 + clip，内部仪表尺寸已按格高
                            // 自适应（CompassGauge/DistanceBar 的 min 公式）。
                            radius: Theme.radiusControl
                            color: Theme.gaugePanel
                            border.width: 1
                            border.color: Theme.gaugeBezel
                            // 裁到格框内：极端矮格时仪表骨架不溢出盖邻居
                            clip: true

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
                                anchors.fill: parent
                                anchors.margins: Theme.spaceSM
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
                        }

                        // === 格 3（左下）：Home 距离里程尺 ===
                        // 0~5000m 量程，超量程游标满格钳制；刻度数字 ≥1000
                        // 由组件缩写 k
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            // 显式首选宽（2026-11-18 二次修复）：让 GridLayout
                            // 隐式宽 = 2×180+8 而不是被仪表隐式宽撑到 738
                            Layout.preferredWidth: 180
                            Layout.preferredHeight: 170
                            // 不设最小值（2026-11-18 二次修复）：任何 minimum
                            // 都会顶住父行预算，矮窗口下把整格网格挤出行外覆盖
                            // 第三行。允许压扁 + clip，内部仪表尺寸已按格高
                            // 自适应（CompassGauge/DistanceBar 的 min 公式）。
                            radius: Theme.radiusControl
                            color: Theme.gaugePanel
                            border.width: 1
                            border.color: Theme.gaugeBezel
                            // 裁到格框内：极端矮格时仪表骨架不溢出盖邻居
                            clip: true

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

                            DistanceBar {
                                anchors {
                                    left: parent.left; right: parent.right
                                    verticalCenter: parent.verticalCenter
                                    margins: Theme.spaceSM
                                }
                                // 高度跟随格子（2026-11-18 layout 修复）：矮窗口
                                // 四格压缩到 <96 时固定 80 会溢出格框盖邻居
                                height: Math.min(80, parent.height - Theme.spaceSM * 2)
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

                        // === 格 4（右下）：罗盘卡——航向 + Home 方位 ===
                        // 2026-11-17 三行改版：罗盘从 PFD 行左端迁入本列——
                        // 航向与姿态/速度/高度分列两行，扫读动线 = PFD（第一行）
                        // → 罗盘（第二行右列）；窄栏航向判读由地图 Home 标记
                        // 与机标朝向兜底。
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            // 显式首选宽（2026-11-18 二次修复）：让 GridLayout
                            // 隐式宽 = 2×180+8 而不是被仪表隐式宽撑到 738
                            Layout.preferredWidth: 180
                            Layout.preferredHeight: 170
                            // 不设最小值（2026-11-18 二次修复）：任何 minimum
                            // 都会顶住父行预算，矮窗口下把整格网格挤出行外覆盖
                            // 第三行。允许压扁 + clip，内部仪表尺寸已按格高
                            // 自适应（CompassGauge/DistanceBar 的 min 公式）。
                            radius: Theme.radiusControl
                            color: Theme.gaugePanel
                            border.width: 1
                            border.color: Theme.gaugeBezel
                            // 裁到格框内：极端矮格时仪表骨架不溢出盖邻居
                            clip: true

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

                            CompassGauge {
                                anchors.centerIn: parent
                                // 尺寸跟随格子（2026-11-18 layout 修复）：固定
                                // 128 在矮格中上下溢出盖到相邻格；16 = 上下
                                // spaceSM 呼吸合计
                                width: Math.min(128, parent.height - Theme.spaceSM * 2)
                                height: width
                                valid: root.vehicle ? root.vehicle.navigationValid : false
                                heading: root.vehicle && root.vehicle.navigationValid
                                         ? root.vehicle.heading : 0
                                homeBearing: root.vehicle && root.vehicle.homeNavigationValid
                                             ? root.vehicle.homeBearing : -1
                            }
                        }
                }   // sideCardGrid 闭合（四格直览）
            }   // midArea 闭合

            // ---- 第三行：飞行控制（固定底部，2026-11-17 三行改版；
            // 2026-11-27 用户决策：单卡内信息/操作分区）----
            // 原"控制"页签内容整体上收为常驻行。行内按"观察 / 执行"分家：
            // 单卡左栏"飞行状态"只读（解锁/模式/着陆读数/命令反馈/飞控消息/
            // 操作受限），右栏"控制操作"只放按钮（确认勾选/解锁/起飞/高度/
            // 应急/模式）；起飞前检查已迁顶栏安全检测徽章（2026-11-27），
            // 控制页只留飞行状态与操作；窄栏（<720）自动改上下且操作在上
            // ——飞行命令永远免滚动可达，状态信息随 controlFlick 滚动兜底。
            // 门禁/确认链路一行未改。
            Rectangle {
                id: controlPanel
                Layout.fillWidth: true
                // 信息/操作分栏判据（2026-11-27）：低于 720 两栏会被状态
                // 文字（飞控消息/反馈）挤成锯齿，改上下排列。
                readonly property bool splitWide: width >= 720
                // 行高由内容驱动，上限按可用高度的 52%（2026-11-18 三次
                // 修复）：42% 在 1048 可用高下只有 440，而控制区内容会随
                // 飞行状态动态增长——连接后出现「操作受限」摘要行、飞控
                // statustext 行，低空再叠加着陆监控卡（+120），42% 上限
                // 一超就要滑动（用户实测仍在滚）。52% 把基础档全部与
                // 常见动态行兜住；极端叠加（着陆卡 + 全部状态行）仍由
                // controlFlick 兜底滚动，不裁切（安全信息优先可达）。
                Layout.preferredHeight: Math.min(
                    Math.max(150, Math.round(controlFlick.contentHeight) + Theme.spaceSM * 2),
                    rightPanel.colAvailH * 0.52,
                    // 溢出修复上限（2026-11-18）：给第二行留出 midRowMinH
                    // 生存高（动力 254 / 链路 264 页需求 + 内容卡边距），本行
                    // 装不下的部分走 controlFlick 滚动兜底——第二行信息区
                    // 优先直览不裁切，安全操作仍可达。
                    // S-40：预算不足时不再被 Math.max(180) 抬回 180 并把缺口
                    // 转嫁给第二行，改为保底 150（控制按钮仍可达）
                    Math.max(150, rightPanel.colAvailH - rightTopArea.row1H
                        - Theme.spaceXL * 2 - rightPanel.midRowMinH))
                // 显式最小高（S-40）：原先只有 preferred，矮窗会被压到 ~105
                Layout.minimumHeight: 150
                color: Theme.bgDeep

                Flickable {
                    id: controlFlick
                    anchors.fill: parent
                    clip: true
                    contentWidth: width
                    contentHeight: controlTabCol.implicitHeight + 16
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar { }

                    // 单卡分区（2026-11-27 用户决策：左右分栏、两栏等高）：
                    // 一块 surface 卡片内左"飞行状态"、右"控制操作"，中间
                    // 1px 竖分隔线；窄窗改上下（操作在上，横线分隔）。不再
                    // 用两张独立卡——短卡与高卡并排的高低差是上一版的视觉
                    // 噪音。也不用 GridLayout 显式单元格：真启动实测报
                    // "QGridLayoutEngine::addItem: Cell (0,0) already taken"。
                    Rectangle {
                        id: controlTabCol
                        x: Theme.spaceSM
                        width: controlFlick.width - Theme.spaceSM * 2
                        height: implicitHeight
                        implicitHeight: controlBody.implicitHeight
                                        + Theme.spaceSM * 2
                        radius: Theme.radiusCard
                        color: Theme.surfaceRaised
                        border.width: 1
                        // 可控制时边框提亮（沿用原飞行控制卡的门禁提示语义）
                        border.color: flightControl.canControl
                                      ? Theme.surfacePressed : Theme.border

                        Item {
                            id: controlBody
                            x: Theme.spaceSM
                            y: Theme.spaceSM
                            width: parent.width - Theme.spaceSM * 2
                            // 宽窗取两栏高者（单卡统一高度）；窄窗上下累加。
                            // 分隔线厚度写常量 1（不读 controlDivider.height）：
                            // 分隔线高度在宽窗又依赖本属性，互相读取会被
                            // QML 判成 implicitHeight 绑定环（真启动实测）。
                            implicitHeight: controlPanel.splitWide
                                ? Math.max(controlInfoSection.implicitHeight,
                                           controlOpsSection.implicitHeight)
                                : controlOpsSection.implicitHeight
                                  + 1 + Theme.spaceMD * 2
                                  + controlInfoSection.implicitHeight

                        // D7 门禁常驻警示条已删（2026-11-13 用户决策）：
                        // 控制功能恒启用、不再有环境变量门禁，原红色横幅
                        // 若保留会永远常亮成噪音。安全提醒转移到动作确认框
                        //（"请确认空域与人员安全"）与页面标题行。

                        // ---- 左栏：飞行状态（只读）----
                        // 观察区只呈现数据，不放飞行命令按钮（"清除状态/重试"
                        // 属反馈管理，与反馈文字同组——拆开会让"失败原因 →
                        // 一键重试"跨栏跳视线）。
                        ColumnLayout {
                            id: controlInfoSection
                            x: 0
                            y: controlPanel.splitWide ? 0
                               : controlOpsSection.height + 1
                                 + Theme.spaceMD * 2
                            width: controlPanel.splitWide
                                   ? controlBody.width - controlOpsSection.width
                                     - controlDivider.width - Theme.spaceMD * 2
                                   : controlBody.width
                            spacing: Theme.spaceXS

                                // 标题行 + Armed 常驻（行业惯例：解锁状态必须
                                // 持续可见，不能只靠按钮文案推断；无心跳不显示）
                                RowLayout {
                                    Layout.fillWidth: true
                                    Text {
                                        text: "飞行状态"
                                        font.pixelSize: Theme.fontEmphasis
                                        font.bold: true
                                        color: Theme.textSecondary
                                        Layout.fillWidth: true
                                    }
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
                                }

                                // 当前模式（显示层经 modeCn 中文化，下发仍英文标识）
                                Text {
                                    text: "当前模式：" + (root.vehicle && root.vehicle.heartbeatValid
                                                          ? root.modeCn(root.vehicle.flightMode) : "—")
                                    font.pixelSize: Theme.fontCaption
                                    color: Theme.textSecondary
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }

                                // 起飞前检查已迁顶栏「安全检测」徽章（2026-11-27
                                // 用户决策）：控制页不再铺 10 个 chips，观察区只留
                                // 飞行状态与反馈；完整清单/原因见顶栏徽章弹层。

                                // ================= 着陆监控（2026-11-06）=================
                                // 低空/接地态才出现（平时不占空间）；读数全部来自
                                // 遥测，缺失显 "—"（不伪装）。2026-11-27 分区后
                                // 本块并入信息卡（只读）；"中止 → 悬停"迁入操作卡
                                // 应急组——着陆段唯一安全退路与返航/降落同组。
                                ColumnLayout {
                                    id: landingCardCol
                                    Layout.fillWidth: true
                                    visible: root.landingPhase
                                             || (root.onGround && root._wasAirborne)
                                    spacing: Theme.spaceXS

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
                                }

                                // ---- 视觉降落（伴飞端状态并入飞行状态栏）----
                                // 2026-11-28 用户决策：原地图左下角的视觉浮层
                                // 面板已删除——阶段步骤条/用码/耗时/入槽结论在
                                // 这里随飞行状态常驻；任务开关在右栏「控制
                                // 操作」，观察与执行仍分家。伴飞端未连接时
                                // 整块隐藏（不占空间、不冒充）。
                                VisionStatusBlock {
                                    Layout.fillWidth: true
                                    Layout.topMargin: Theme.spaceXS
                                }

                                // ---- 命令反馈（信息卡尾部，2026-11-27 分区）----
                                // 反馈文字属观察信息；"清除状态/重试"依赖这段结果，
                                // 作为反馈管理留在同组——拆到操作卡会让"失败原因 →
                                // 一键重试"跨卡跳视线。
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.topMargin: Theme.spaceXS
                                    height: 1
                                    color: Theme.border
                                }
                                Text {
                                    text: "命令反馈"
                                    font.pixelSize: Theme.fontCaption
                                    color: Theme.textSecondary
                                    Layout.fillWidth: true
                                }
                                // 命令反馈：文字降一档（caption/次要色），
                                // 不与人可点的动作抢注意力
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
                                // 飞控 STATUSTEXT 不再在此复述（2026-11-30）：
                                // 同一条消息已经进告警条（severity≤4）与消息中心
                                //（时间线 + 汉化），控制卡再显示一遍是第三处重复；
                                // VLS 阶段文本另有 VisionStatusBlock 步骤条承载。
                                // 操作受限摘要：只解释"为什么按钮置灰"，不改变门禁
                                Text {
                                    Layout.fillWidth: true
                                    visible: root.controlGateSummary() !== ""
                                    text: "操作受限：" + root.controlGateSummary()
                                    font.pixelSize: Theme.fontCaption
                                    color: Theme.alarmText
                                    wrapMode: Text.WordWrap
                                }
                        }   // controlInfoSection 闭合（左栏：飞行状态，只读）

                        // ---- 右栏：控制操作（只放按钮，2026-11-27）----
                        // 执行区：确认勾选 → 起飞前组（解锁/起飞/高度）→ 应急组
                        //（返航/降落/中止悬停）→ 飞行模式。窄窗（<720）本栏在
                        // 上（飞行命令永远免滚动可达）；宽窗在右列，宽度按卡片
                        // 42% 取（QGC Actions 面板惯例：按钮区不随信息宽度无限
                        // 拉伸，热区可预期）。
                        ColumnLayout {
                            id: controlOpsSection
                            x: controlPanel.splitWide
                               ? controlBody.width - width : 0
                            y: 0
                            width: controlPanel.splitWide
                                   ? Math.max(Math.round(300 * uiScale),
                                              Math.round(controlBody.width * 0.42))
                                   : controlBody.width
                            spacing: Theme.spaceXS

                                RowLayout {
                                    Layout.fillWidth: true
                                    Text {
                                        text: "控制操作"
                                        font.pixelSize: Theme.fontEmphasis
                                        font.bold: true
                                        color: Theme.textSecondary
                                        Layout.fillWidth: true
                                    }
                                    // 环境变量门禁已移除（2026-11-13），
                                    // enabled 恒真；保留判定以防将来
                                    // 重新引入门禁时漏提示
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
                                    // 操作卡宽 336（宽窗固定列宽）：原长句
                                    // "我确认允许……（本会话保持）"会截末尾，
                                    // 收敛为同义的短句
                                    text: "本会话内允许向已连接飞机发送控制指令"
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
                                        implicitHeight: root.touchMode ? 44 : 28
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
                                        implicitHeight: root.touchMode ? 44 : 28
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
                                        implicitHeight: root.touchMode ? 44 : 24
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
                                        implicitHeight: root.touchMode ? 44 : 24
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
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontLabel
                                        Layout.fillWidth: true
                                        enabled: root.controlActionEnabled("rtl")
                                        baseColor: root.controlActionButtonColor("rtl")
                                        pressedColor: root.controlActionButtonPressedColor("rtl")
                                        onClicked: root.requestControl("rtl")
                                    }
                                    ActionButton {
                                        text: "降落"
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontLabel
                                        Layout.fillWidth: true
                                        enabled: root.controlActionEnabled("land")
                                        baseColor: root.controlActionButtonColor("land")
                                        pressedColor: root.controlActionButtonPressedColor("land")
                                        onClicked: root.requestControl("land")
                                    }
                                    // 返航入槽（方案 v1.1 2.③；2026-11-30 改标准
                                    // 返航）：伴飞端先切 RTL 让飞控按标准返航
                                    //（爬升/巡航/RTL_ALT 全由飞控自管，含失效保护），
                                    // 到机槽上空由伴飞端接管 GUIDED 后再视觉对准下降
                                    // 入槽。地面站走同一确认门禁下发（方案第 8 节）。
                                    ActionButton {
                                        text: "返航入槽"
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontLabel
                                        Layout.fillWidth: true
                                        enabled: root.controlActionEnabled("dock")
                                        baseColor: root.controlActionButtonColor("dock")
                                        pressedColor: root.controlActionButtonPressedColor("dock")
                                        Accessible.name: "返航入槽：RTL 返航到机槽上空并视觉入槽"
                                        onClicked: root.requestControl("dock")
                                    }
                                }

                                // ---- 视觉任务开关（2026-11-28；2026-11-30 入口收敛）----
                                // 「视觉自检」= 伴飞端 START 演示路径（解锁 → 起飞 →
                                // 回槽心 → 视觉降落）。它内部含 arm+takeoff，与「起飞」
                                // 语义重叠、且门禁方向相反（要求未解锁），因此改名并
                                // 标注"自检"：正式任务的视觉入槽一律用上面的「返航入槽」。
                                // 「视觉中止」是安全动作（伴飞端悬停后切 LAND），任务中
                                // 常驻、直接下发，不经过任何确认层（逃生路径不许加塞）。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    visible: visionLink.connected
                                    ActionButton {
                                        text: "视觉自检"
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontLabel
                                        Layout.fillWidth: true
                                        enabled: root.vehicle && root.vehicle.heartbeatValid
                                                 && !root.vehicle.armed
                                                 && controlConfirmCheck.checked
                                        baseColor: Theme.accentDeep
                                        pressedColor: Theme.accentBright
                                        Accessible.name: "视觉自检：伴飞端就地起飞并视觉降落（演示路径，需未解锁）"
                                        onClicked: visionLink.startVisionLanding()
                                    }
                                    ActionButton {
                                        text: "视觉中止"
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontLabel
                                        Layout.fillWidth: true
                                        visible: visionLink.phase !== "IDLE"
                                                 && visionLink.phase !== "DONE"
                                                 && visionLink.phase !== "OFFLINE"
                                        baseColor: Theme.dangerDeep
                                        pressedColor: Theme.dangerDeepPressed
                                        onClicked: visionLink.abortVision()
                                    }
                                }

                                // 中止降落 → 悬停：LAND 后唯一安全退路，走模式
                                // 切换的同一门禁与确认链路（不绕过）。仅着陆段
                                // 出现，与返航/降落同组（2026-11-27 分区：应急
                                // 动作集中在操作卡，不埋在信息卡读数里）。
                                ActionButton {
                                    visible: root.landingPhase
                                    text: "中止 → 悬停"
                                    implicitHeight: root.touchMode ? 44 : 28
                                    font.pixelSize: Theme.fontLabel
                                    Layout.fillWidth: true
                                    enabled: root.controlActionEnabled("mode")
                                    baseColor: Theme.border
                                    pressedColor: Theme.surfacePressed
                                    onClicked: root.requestControl("mode", "LOITER")
                                }

                                // ---- 飞行模式（执行：命令区，不是信息）----
                                // 2026-11-27 分区后从独立卡并入操作卡：模式切换
                                // 是飞控命令，与解锁/起降同属"执行"；当前模式
                                // 读数已在信息卡顶部，这里只留选择器与快钮。
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.topMargin: Theme.spaceXS
                                    height: 1
                                    color: Theme.border
                                }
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

                                // 常用模式快钮（P1 2026-11-04；2026-11-30 入口收敛）：
                                // AUTO / LOITER / GUIDED。原先第三格是 RTL，与上方应急组
                                // 「返航」、模式下拉 RTL、全屏安全条「返航」共四处同义，
                                // 属入口层重复；GUIDED 是地图指点/摇杆/起飞的前置模式，
                                // 缺它反而要翻下拉。RTL 仍保留在应急组（带 GPS/Home
                                // 前置校验）与模式下拉（完整列表），全屏条另留可达入口。
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    Text {
                                        text: "常用模式"
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.textSecondary
                                    }
                                    Repeater {
                                        model: ["AUTO", "LOITER", "GUIDED"]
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

                                // ---- 引导操作（GUIDED，2026-11-28）----
                                // 指点飞行/ROI 在地图上选点（工具列 ◎ / ◇）；
                                // 这里承接"参数化引导"：改高/改速/绕点/清除 ROI。
                                // 全部按钮以控制确认勾选 + 对应前置条件为 enabled，
                                // 点击直接下发（不再二次弹窗——勾选本就是确认）。
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.topMargin: Theme.spaceXS
                                    height: 1
                                    color: Theme.border
                                }
                                Text {
                                    text: "引导操作"
                                    font.pixelSize: Theme.fontEmphasis
                                    font.bold: true
                                    color: Theme.textSecondary
                                    Layout.fillWidth: true
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    Text {
                                        text: "高度"
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.textSecondary
                                    }
                                    ThemeField {
                                        id: guidedAltField
                                        Layout.fillWidth: true
                                        text: root.guidedAlt.toFixed(0)
                                        placeholderText: "1~500 米"
                                        onEditingFinished: {
                                            var v = parseFloat(text)
                                            if (isFinite(v)) root.guidedAlt = v
                                        }
                                    }
                                    ActionButton {
                                        text: "改高"
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 64 : 52
                                        enabled: root.guidedFlightReady
                                                 && controlConfirmCheck.checked
                                        Accessible.name: "在引导模式改高度"
                                        onClicked: guidedControl.changeAlt(
                                                       parseFloat(guidedAltField.text))
                                    }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    Text {
                                        text: "速度"
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.textSecondary
                                    }
                                    ThemeField {
                                        id: guidedSpeedField
                                        Layout.fillWidth: true
                                        text: root.guidedSpeed.toFixed(0)
                                        placeholderText: "0.5~30 m/s"
                                        onEditingFinished: {
                                            var v = parseFloat(text)
                                            if (isFinite(v)) root.guidedSpeed = v
                                        }
                                    }
                                    ActionButton {
                                        text: "改速"
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 64 : 52
                                        enabled: !!(root.vehicle && root.vehicle.armed)
                                                 && controlConfirmCheck.checked
                                        Accessible.name: "修改飞行速度"
                                        onClicked: guidedControl.changeSpeed(
                                                       parseFloat(guidedSpeedField.text))
                                    }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    Text {
                                        text: "半径"
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.textSecondary
                                    }
                                    ThemeField {
                                        id: orbitRadiusField
                                        Layout.fillWidth: true
                                        text: root.orbitRadius.toFixed(0)
                                        placeholderText: "2~200 米（以当前位置为圆心）"
                                        onEditingFinished: {
                                            var v = parseFloat(text)
                                            if (isFinite(v)) root.orbitRadius = v
                                        }
                                    }
                                    ActionButton {
                                        text: guidedControl.orbitActive ? "停止" : "绕点"
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 64 : 52
                                        enabled: guidedControl.orbitActive
                                                 || (root.guidedFlightReady
                                                     && controlConfirmCheck.checked)
                                        baseColor: guidedControl.orbitActive
                                                   ? Theme.cautionDeep : Theme.border
                                        pressedColor: guidedControl.orbitActive
                                                      ? Theme.cautionDeepPressed
                                                      : Theme.surfacePressed
                                        Accessible.name: guidedControl.orbitActive
                                                         ? "停止绕点飞行" : "开始绕点飞行"
                                        onClicked: {
                                            if (guidedControl.orbitActive) {
                                                guidedControl.orbitStop()
                                            } else {
                                                guidedControl.orbitStart(
                                                    parseFloat(orbitRadiusField.text))
                                            }
                                        }
                                    }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    // ROI 选点入口在地图工具列（◇）：这里只
                                    // 显示已设点状态 + 清除；未设点时提示去地图
                                    Text {
                                        text: root.roiPoint === null
                                              ? "ROI：未设置（地图 ◇ 选点）"
                                              : "ROI：已设置"
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.textSecondary
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    ActionButton {
                                        text: "清除 ROI"
                                        implicitHeight: root.touchMode ? 44 : 28
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: root.touchMode ? 84 : 72
                                        enabled: root.roiPoint !== null
                                        onClicked: {
                                            guidedControl.roiClear()
                                            root.roiPoint = null
                                        }
                                    }
                                }
                        }   // controlOpsSection 闭合（右栏：控制操作）

                        // 分隔线（2026-11-27 单卡分区）：宽窗竖线分隔左信息/
                        // 右操作，窄窗横线分隔上操作/下信息；两栏等高由单卡
                        // 统一外框承担，不再出现短卡与高卡的高低差。
                        Rectangle {
                            id: controlDivider
                            x: controlPanel.splitWide
                               ? controlInfoSection.width + Theme.spaceMD : 0
                            y: controlPanel.splitWide
                               ? 0 : controlOpsSection.height + Theme.spaceMD
                            width: controlPanel.splitWide ? 1 : controlBody.width
                            height: controlPanel.splitWide
                                    ? controlBody.implicitHeight : 1
                            color: Theme.border
                        }

                        // 三个错位按钮已迁出（P-distill，评审 IA 归位）：
                        // 编辑航线 → 航线页（任务编辑语义归属）；切换卫星 /
                        // 互换内容 → 地图右上工具列（地图操作归属）。
                        // 控制页只剩飞控命令与状态，不再混入业务外操作。
                        }   // controlBody 闭合（单卡内容区）
                    }   // controlTabCol 闭合（单卡双栏）
                }   // controlFlick 闭合（第三行控制内容，超高滚动）

                // ---- 已迁出注释（保留出处线索）----
                // 参数页 2026-10-23 迁入系统设置页（ParamPanel.qml，协议层
                // ParameterControl 不动）；看板页 2026-11-06 P-distill 删除。
                // 控制确认弹窗 2026-11-30 删除：确认层收敛为会话勾选一层，
                // 逐条弹窗与勾选重复且拖慢应急动作（见 requestControl 注释）。
            }   // controlPanel（第三行：飞行控制）闭合
        }

        // ============ 机群侧栏（布局第三列，已随恒单机化删除） ============
        // 2026-11-12：第三列整体退役，右栏宽度全额让回（上限 1100 不变）。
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
                        } else if (root.guidedClickMode) {
                            // 指点飞行取点：同样必须落 WGS84（位置目标报文
                            // 是 WGS84 坐标系，喂瓦片基准会偏数百米）
                            var gw = root.containerToWgsPoint(mapInput.pendingClick.x,
                                                             mapInput.pendingClick.y)
                            root.guidedClickMode = false
                            root.requestGuidedTarget(gw[0], gw[1])
                        } else if (root.roiPickMode) {
                            var rw = root.containerToWgsPoint(mapInput.pendingClick.x,
                                                             mapInput.pendingClick.y)
                            root.roiPickMode = false
                            root.requestRoiPoint(rw[0], rw[1])
                        } else if (root.waypointEditMode) {
                            // 取点必须落 WGS84：missionModel 要上传给飞控
                            var aw = root.containerToWgsPoint(mapInput.pendingClick.x,
                                                             mapInput.pendingClick.y)
                            root.addWaypointAt(aw[0], aw[1])
                        } else
                            root.selectedWaypoint = -1    // 空白处单击 = 取消选中
                    }
                }

                onPressed: {
                    pressX = mouse.x; pressY = mouse.y
                    dragMoved = false
                    dragStartCenterLon = mapCenterLon
                    dragStartCenterLat = mapCenterLat
                }
                onPositionChanged: {
                    // 容器像素 → 真实坐标（WGS84）：坐标读数与后续取点都必须是
                    // 真实基准，不能把瓦片空间的经纬度露给业务层
                    var cw = root.containerToWgsPoint(mouse.x, mouse.y)
                    cursorLat = cw[0]
                    cursorLon = cw[1]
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
                    // 高德路网/卫星 GCJ-02、OSM WGS84，瓦片坐标已在各自基准空间。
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
                // 飞控任务线（2026-10-31 双线；他机航线层已随恒单机化删除）。
                // handler 必须写 onFcRouteRevChanged 形式（去下划线、首字母
                // 大写）——"on_ 下划线保留 + 后续大写"的拼写在 Qt 5.12 加载
                // 即失败（qmlscene 实证 non-existent property，命名归一化对
                // 下划线开头属性不稳定，见 AGENTS 第 6 节）
                onFcRouteRevChanged:     lineCanvas._trigger++
                // 测距工具（QGC 式）：加点/清点经 measureRev 驱动重绘
                onMeasureRevChanged:     lineCanvas._trigger++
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
                onTriggered: {
                    // 无内容不重绘（S-34）：空画布 30fps 重栅格化 + 纹理上传
                    // 是纯开销（画布按视口对角线分配，面积约为视口 2.5 倍）
                    var trail = root.vehicle ? root.vehicle.flightTrail : null
                    var hasTrail = trail && trail.length > 1
                    if (hasTrail || missionModel.count >= 2
                            || root.measureRev > 0 || root.fcRouteRev > 0
                            || (root.vehicle && root.vehicle.positionValid))
                        lineCanvas.requestPaint()
                }
            }
            on_TriggerChanged: lineRepaintTimer.restart()

            onPaint: {
                var ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)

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
                // 航线/轨迹全线单层纯色，颜色即身份，去黑边保持简洁。
                // 他机草稿/飞控任务线已随恒单机化删除（2026-11-12）。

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
                        // 拖动过程中不自增 missionRevision（S-33）：航点表
                        // "距上一点"列依赖它，逐鼠标事件自增会让整表委托重算
                    }
                    onReleased: {
                        // 拖拽结束统一刷新一次航线相关派生值（总长/逐段距离）
                        if (moved)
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

        // ---- 摇杆控制（2026-11-28 虚拟摇杆；2026-11-30 遥控器接入）----
        // 地图右下角浮层：默认收起为按钮，展开后两盘（左 = 油门/偏航，
        // 右 = 俯仰/横滚）。**两条输入源共用同一个 10Hz 发送器**
        //（见本块底部 stickTimer），避免两路 MANUAL_CONTROL 互相覆盖：
        //   · 虚拟摇杆：鼠标拖拽，松手回中（油门中位 = 悬停，比保持杆量安全）
        //   · 遥控器/手柄：XInput 或 WinMM 摇杆（RC 发射机 USB 摇杆模式），
        //     enabled 且杆量离开中位时接管，两盘转实时回显、鼠标拖拽停用
        // 下发仍是 MANUAL_CONTROL：ArduPilot 把它转成 RC 通道覆盖，只在
        // STABILIZE/ALT_HOLD/LOITER/POSHOLD 等读 RC 的模式生效（GUIDED/AUTO
        // 直接忽略）——提示语由 C++ manualControlHint 给。
        Item {
            id: joystickHost
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spaceSM
            z: 60
            width: root.joystickPanelOpen ? joystickPanel.width : joystickToggle.width
            height: root.joystickPanelOpen ? joystickPanel.height : joystickToggle.height

            MapToolButton {
                id: joystickToggle
                visible: !root.joystickPanelOpen
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "⊹"
                toolTip: "摇杆控制 — 虚拟摇杆 / 遥控器，需 定高/悬停/自稳 等 RC 模式（GUIDED 下飞控忽略）"
                onClicked: root.joystickPanelOpen = true
            }

            Rectangle {
                id: joystickPanel
                visible: root.joystickPanelOpen
                width: Math.round(268 * Theme.screenScale)
                height: panelColumn.implicitHeight + 2 * Theme.spaceSM
                color: Theme.overlayDark
                radius: Theme.radiusCard
                border.width: 1
                border.color: Theme.borderStrong

                Column {
                    id: panelColumn
                    anchors.centerIn: parent
                    width: parent.width - 2 * Theme.spaceSM
                    spacing: Theme.spaceSM

                    Row {
                        width: parent.width
                        spacing: Theme.spaceSM
                        Text {
                            text: "摇杆控制"
                            font.pixelSize: Theme.fontEmphasis
                            font.bold: true
                            color: Theme.overlayForeground
                            width: parent.width - closeStickButton.width
                                   - Theme.spaceSM
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        ActionButton {
                            id: closeStickButton
                            text: "收起"
                            implicitHeight: 26
                            width: 56
                            font.pixelSize: Theme.fontCaption
                            baseColor: Theme.border
                            onClicked: {
                                root.joystickPanelOpen = false
                                root.joystickEnabled = false
                                rcInput.enabled = false
                                root.rcAxisPanelOpen = false
                                resetPads()
                                releaseSticks()
                            }
                        }
                    }

                    ActionButton {
                        width: parent.width
                        text: root.joystickEnabled ? "摇杆已启用 — 点击停用"
                                                   : "启用摇杆"
                        implicitHeight: 28
                        font.pixelSize: Theme.fontBody
                        baseColor: root.joystickEnabled ? Theme.cautionDeep
                                                        : Theme.border
                        pressedColor: root.joystickEnabled
                                      ? Theme.cautionDeepPressed
                                      : Theme.surfacePressed
                        enabled: root.joystickEnabled
                                 || guidedControl.manualControlAllowed
                        onClicked: {
                            root.joystickEnabled = !root.joystickEnabled
                            if (!root.joystickEnabled) releaseSticks()
                        }
                    }

                    // ---- 遥控器 / 手柄（2026-11-30）----
                    // 与虚拟摇杆共用同一个发送器：启用且有杆量时接管，摇杆盘
                    // 只做回显。「轴映射」是低频校准（换发射机才动），默认收起。
                    Row {
                        width: parent.width
                        spacing: Theme.spaceSM
                        ActionButton {
                            id: rcEnableButton
                            width: parent.width - rcAxisToggle.width - Theme.spaceSM
                            text: rcInput.enabled ? "遥控器已启用 — 点击停用"
                                                  : "启用遥控器"
                            implicitHeight: 28
                            font.pixelSize: Theme.fontBody
                            baseColor: rcInput.enabled ? Theme.cautionDeep
                                                       : Theme.border
                            pressedColor: rcInput.enabled
                                          ? Theme.cautionDeepPressed
                                          : Theme.surfacePressed
                            enabled: rcInput.enabled
                                     || (rcInput.connected
                                         && guidedControl.manualControlAllowed)
                            onClicked: {
                                rcInput.enabled = !rcInput.enabled
                                if (!rcInput.enabled) {
                                    root.rcDroveLast = false
                                    resetPads()
                                    releaseSticks()
                                }
                            }
                        }
                        ActionButton {
                            id: rcAxisToggle
                            text: "轴映射"
                            implicitHeight: 28
                            width: 60
                            font.pixelSize: Theme.fontCaption
                            enabled: rcInput.connected
                            baseColor: root.rcAxisPanelOpen ? Theme.overlayBtnChecked
                                                            : Theme.border
                            pressedColor: Theme.surfacePressed
                            onClicked: root.rcAxisPanelOpen = !root.rcAxisPanelOpen
                        }
                    }

                    Text {
                        width: parent.width
                        text: !rcInput.connected
                              ? "遥控器：未检测到设备（USB 手柄 / RC 发射机摇杆模式）"
                              : root.rcDriving
                                ? "遥控器接管中 · " + rcInput.backend
                                : rcInput.backend + " · " + rcInput.deviceName
                        font.pixelSize: Theme.fontCaption
                        color: Theme.overlayForeground
                        elide: Text.ElideRight
                    }

                    // 轴映射：四段 = 横滚/俯仰/油门/偏航，可选轴 X/Y/Z/R/U/V
                    // 与取反档（"反"）。改动即时生效并落盘（appSettings.rcAxisMap）。
                    Column {
                        width: parent.width
                        visible: root.rcAxisPanelOpen && rcInput.connected
                        spacing: Theme.spaceXS
                        Grid {
                            columns: 2
                            spacing: Theme.spaceXS
                            Repeater {
                                model: root.rcAxisFunctions
                                delegate: Row {
                                    spacing: Theme.spaceXS
                                    Text {
                                        text: modelData
                                        width: 26
                                        anchors.verticalCenter: parent.verticalCenter
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.overlayForeground
                                    }
                                    ThemeComboBox {
                                        width: 84
                                        font.pixelSize: Theme.fontCaption
                                        model: root.rcAxisItems
                                        currentIndex: root.rcAxisComboIndex(index)
                                        onActivated: root.setRcAxis(index, currentIndex)
                                    }
                                }
                            }
                        }
                        Text {
                            width: parent.width
                            text: root.rcRawAxisText()
                            visible: text !== ""
                            font.pixelSize: Theme.fontCaption
                            font.family: Theme.fontFamilyMono
                            color: Theme.overlayBorder
                            elide: Text.ElideRight
                        }
                    }

                    Row {
                        width: parent.width
                        spacing: Theme.spaceMD
                        // 高度必须含组件外置的 caption（S-26）：JoystickPad 的
                        // 标签锚在自身 bottom 之外、不计入 implicitHeight，
                        // 不补会让下一条提示文字压在标签上
                        height: leftStick.height + Theme.fontCaption + 4
                        JoystickPad {
                            id: leftStick
                            width: Math.round(112 * Theme.screenScale)
                            height: width
                            caption: "油门 / 偏航"
                            interactive: !root.rcDriving
                            baseColor: Theme.overlayBtnHover
                            borderColor: Theme.overlayBorder
                            knobColor: Theme.accentDeep
                            captionColor: Theme.overlayForeground
                        }
                        JoystickPad {
                            id: rightStick
                            width: Math.round(112 * Theme.screenScale)
                            height: width
                            caption: "俯仰 / 横滚"
                            interactive: !root.rcDriving
                            baseColor: Theme.overlayBtnHover
                            borderColor: Theme.overlayBorder
                            knobColor: Theme.accentDeep
                            captionColor: Theme.overlayForeground
                        }
                    }

                    Text {
                        width: parent.width
                        text: root.rcDriving ? "遥控器接管中 — 摇杆盘为实时回显"
                              : root.joystickEnabled ? "松开回中；油门中位 = 悬停"
                              : guidedControl.manualControlHint
                        font.pixelSize: Theme.fontCaption
                        color: root.rcDriving || root.joystickEnabled
                               ? Theme.success : Theme.warning
                        wrapMode: Text.WordWrap
                    }
                }
            }

            // 遥控器松杆/断开：发送器 running 变 false 就不再触发，
            // 归中不能只靠 Timer 里清 —— 状态一变立即复位回显
            Connections {
                target: root
                onRcDrivingChanged: {
                    if (!root.rcDriving) {
                        resetPads()
                        root.rcDroveLast = false
                    }
                }
            }

            // 10Hz 发送（QGC 虚拟摇杆同档）：**虚拟摇杆与遥控器共用一个发送器**。
            // 只在面板展开且（虚拟摇杆启用 或 遥控器接管中）时跑；一旦模式
            // 切走/上锁，立即双双停用，绝不继续盲发 RC 覆盖。
            Timer {
                id: stickTimer
                interval: 100
                repeat: true
                running: root.joystickPanelOpen
                         && (root.joystickEnabled || root.rcDriving)
                onTriggered: {
                    if (!guidedControl.manualControlAllowed) {
                        root.joystickEnabled = false
                        rcInput.enabled = false
                        root.rcDroveLast = false
                        resetPads()
                        return
                    }
                    if (root.rcDriving) {
                        // 遥控器接管：摇杆盘同步回显（界面与下发严格同源）
                        mirrorRcToPads()
                        guidedControl.manualControl(
                            Math.round(rcInput.pitch * 1000),
                            Math.round(rcInput.roll * 1000),
                            Math.round(rcInput.throttle * 1000),
                            Math.round(rcInput.yaw * 1000))
                        root.rcDroveLast = true
                        return
                    }
                    if (root.rcDroveLast) {
                        // 遥控器松杆/断开：回显归中，别把最后杆量留在盘上
                        root.rcDroveLast = false
                        resetPads()
                    }
                    if (!root.joystickEnabled)
                        return
                    guidedControl.manualControl(
                        Math.round(rightStick.ny * 1000),
                        Math.round(rightStick.nx * 1000),
                        Math.round((leftStick.ny + 1) * 500),
                        Math.round(leftStick.nx * 1000))
                }
            }

            // 遥控器 → 摇杆盘回显（同一杆量：右盘=俯仰/横滚，左盘=油门/偏航）
            function mirrorRcToPads() {
                rightStick.nx = rcInput.roll
                rightStick.ny = rcInput.pitch
                leftStick.nx = rcInput.yaw
                leftStick.ny = rcInput.throttle * 2 - 1
            }

            function resetPads() {
                rightStick.nx = 0
                rightStick.ny = 0
                leftStick.nx = 0
                leftStick.ny = 0
            }

            function releaseSticks() {
                if (guidedControl.manualControlAllowed)
                    guidedControl.manualControl(0, 0, 500, 0)
            }
        }

        // ---- 引导目标 / 兴趣点标记（2026-11-28）----
        // 位置经 mapPoint 内嵌旋转直接算屏幕坐标（不进 mapRotator，与机标
        // 同一层语义）；只做可视锚点，不拦截地图拖拽。
        Item {
            id: guidedTargetMarker
            visible: root.guidedTargetPoint !== null
            width: 20; height: 20
            z: 21
            readonly property var target: root.guidedTargetPoint
            x: target ? root.mapX(target.lat, target.lon) - width / 2 : 0
            y: target ? root.mapY(target.lat, target.lon) - height / 2 : 0
            Rectangle {
                anchors.fill: parent
                radius: width / 2
                color: "transparent"
                border.width: 2
                border.color: Theme.warning
            }
            Rectangle {
                width: 4; height: 4; radius: 2
                anchors.centerIn: parent
                color: Theme.warning
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.bottom
                anchors.topMargin: 2
                text: "引导目标"
                font.pixelSize: Theme.fontMapPin
                color: Theme.warning
            }
        }
        Item {
            id: roiMarker
            visible: root.roiPoint !== null
            width: 16; height: 16
            z: 21
            readonly property var target: root.roiPoint
            x: target ? root.mapX(target.lat, target.lon) - width / 2 : 0
            y: target ? root.mapY(target.lat, target.lon) - height / 2 : 0
            Rectangle {
                anchors.fill: parent
                rotation: 45
                color: "transparent"
                border.width: 2
                border.color: Theme.accent
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.bottom
                anchors.topMargin: 2
                text: "ROI"
                font.pixelSize: Theme.fontMapPin
                color: Theme.accent
            }
        }

        // ============ 当前飞机标记（真实遥测位置）============
        // 他机机标 Repeater 已随恒单机化删除（2026-11-12）。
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
            color: Theme.overlayDark; radius: Theme.radiusControl
            border.width: 1; border.color: Theme.overlayBorder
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
                    color: Theme.overlayForeground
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
        Column {
            anchors.left: parent.left
            anchors.top: mapInfoBadge.bottom; anchors.topMargin: Theme.spaceSM
            anchors.leftMargin: Theme.spaceSM
            spacing: Theme.spaceSM

            // 瓦片加载失败角标：失败 >0 时显示，提示可能原因与自愈入口。
            // 区分三种场景：服务端无该级别数据（海洋/无人区 z17+）、
            // 网络受限（限流/断网未缓存）、坏缓存（清缓存按钮自愈）。
            // （原"天地图缺 tk"提示随天地图源退役，2026-11-13）
            Rectangle {
                visible: root.tileFailCount > 0
                width: tileFailText.width + 16; height: tileFailText.height + 6
                color: Theme.overlayDark; radius: Theme.radiusControl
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
            color: Theme.overlayDark; radius: Theme.radiusControl
            border.width: 1; border.color: Theme.warning
            Text {
                id: measureChipText
                anchors.centerIn: parent
                text: root.measurePoints.length === 0
                      ? "测距：单击地图加点，Esc 结束"
                      : "测距总长 " + root.fmtDistance(root.measureTotalM())
                        + " · " + root.measurePoints.length + " 点 · 单击加点，Esc 结束"
                font.pixelSize: Theme.fontBody
                color: Theme.overlayForeground
            }
            Accessible.role: Accessible.StatusBar
            Accessible.name: measureChipText.text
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
            color: Theme.overlayDark; radius: Theme.radiusControl
            border.width: 1; border.color: Theme.overlayBorder
            Row {
                id: scaleBarRow
                anchors.centerIn: parent
                spacing: Theme.spaceSM
                Text {
                    text: root.fmtDistance(scaleBarChip.barMeters)
                    font.pixelSize: Theme.fontLabel
                    font.family: Theme.fontFamilyMono
                    color: Theme.overlayForeground
                }
                Item {
                    width: Math.max(8, scaleBarChip.barPx); height: 8
                    anchors.verticalCenter: parent.verticalCenter
                    // 刻度横线 + 两端出头竖线（地图比例尺惯例）
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width; height: 2
                        color: Theme.overlayForeground
                    }
                    Rectangle { anchors.left: parent.left; width: 1; height: 8; color: Theme.overlayForeground }
                    Rectangle { anchors.right: parent.right; width: 1; height: 8; color: Theme.overlayForeground }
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
            color: Theme.overlayDark; radius: Theme.radiusControl
            border.width: 1; border.color: Theme.overlayBorder
            Text { id: coordText; anchors.centerIn: parent
                // 压影像叠层走固定暗玻璃组（与比例尺/地图角标同组），文字用固定浅色
                text: "Lat: " + cursorLat.toFixed(6) + "  Lon: " + cursorLon.toFixed(6) + "  Zoom: " + mapZoom
                font.pixelSize: Theme.fontBody; font.family: Theme.fontFamilyMono; color: Theme.overlayForeground }
        }

        // ============ 地图工具（右上；互换态两列）============
        // 原先只有滚轮缩放、没有按钮：触控板用户、以及需要精确单步缩放时都不好用。
        // 全屏按钮并入这一列，使地图上的工具集中在一处而不是散落。
        // 2026-11-18 互换态溢出修复：互换后地图只占右栏第一行
        // （row1H = colAvailH/4 ≈ 250），6~8 个按钮竖排需 ≈290，
        // 溢出压到第二行的四格遥测卡上（真启动截图实证）。改 Flow：
        // 非互换态 width = 单键宽（每行 1 个，仍是竖排，习惯不变），
        // 互换态 width = 两键宽（两列，竖向省一半，250 高放得下）。
        Flow {
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spaceSM
            spacing: Theme.spacePill
            readonly property int btnW: Math.round(32 * (root.touchMode
                ? Math.max(1.375, root.uiScale) : root.uiScale))
            width: root.contentSwapped ? btnW * 2 + Theme.spacePill : btnW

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
            // 底图图层切换（2026-11-16 用户决策：图源三种由设置页下拉选定，
            // 地图工具列只在本源的「路网 / 卫星」两图层间切换——不再跨源
            // 六态循环，S 键已删）
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "◉"
                toolTip: "图层：" + (root.mapLayer === "sat" ? "卫星" : "路网")
                         + "（" + root.mapSourceName + "）— 点击切换路网/卫星"
                onClicked: root.toggleMapLayer()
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
                    root.measureMode = !root.measureMode
                    if (!root.measureMode) root.clearMeasure()
                }
            }
            // 指点飞行（GUIDED 位置目标，2026-11-28）：必须已解锁且处于
            // 引导模式才能进入选点态——不带隐式切模式，避免"点一下就飞"
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "◎"
                checked: root.guidedClickMode
                enabled: root.guidedClickMode || root.guidedFlightReady
                toolTip: root.guidedFlightReady
                         ? "指点飞行 — 单击地图设定引导目标点（GUIDED）"
                         : "指点飞行需要：已解锁 + 引导(GUIDED) 模式 + 有效位置"
                onClicked: {
                    root.guidedClickMode = !root.guidedClickMode
                    if (root.guidedClickMode) root.roiPickMode = false
                }
            }
            // 兴趣点 ROI：让机头/云台锁定地图上一点
            MapToolButton {
                toolScale: root.touchMode ? Math.max(1.375, root.uiScale) : root.uiScale
                glyph: "◇"
                checked: root.roiPickMode
                enabled: root.roiPickMode
                         || !!(root.vehicle && root.vehicle.armed)
                toolTip: "兴趣点 ROI — 单击地图锁定该点，机头/云台朝它"
                onClicked: {
                    root.roiPickMode = !root.roiPickMode
                    if (root.roiPickMode) root.guidedClickMode = false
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
                    // 全屏归一化（S-25）：地图全屏时右栏隐藏，直接互换会把
                    // 地图挂进不可见的右栏，留下"没有地图的全屏视频"
                    if (root.mapFullscreen)
                        root.mapFullscreen = false
                    if (root.videoFullscreen)
                        root.videoFullscreen = false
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
        radius: (videoFloating || videoDocking) ? Theme.radiusControl : 0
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
            // radius 与顶栏状态 chip 同语义对齐为 4。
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
                // 点状态进设置页图传分类（2026-11-13 配置统一）：
                // 换图传 IP / 传输模式 / 预设都在设置页，视频区只留状态
                MouseArea {
                    id: videoStatusMouse
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: settingsPage.openPage("video")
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
        // 2026-11-13 图传配置统一：普通停靠态右上角不再有连接按钮，
        // 引导语统一指向「系统设置 → 图传」（悬浮/互换/全屏态仍可点右上
        // 角连接按钮，但同一句也成立——设置入口在任何布局态都在顶栏）。
        Text { anchors.centerIn: parent
               // 避让偏移已撤（2026-11-18 四次调整）：迷你 PFD 移到视频区
               // 右下角后不再占用画面中央，引导文字恢复正中。
               text: videoStream.decoderAvailable
                     ? "图传区域\n在「系统设置 → 图传」接入"
                     : "图传区域\n解码库未启用（third_party/ffmpeg 缺失）"
               horizontalAlignment: Text.AlignHCenter
               font.pixelSize: Theme.fontHeading; color: Theme.textSecondary
               visible: videoImage.source == "" && !rightPanel.videoCollapsed }

        // 四角取景括号（2026-10-20 设计图定稿；2026-10-22 polish 合并去重）：
        // 空态青色 L 形角标框出画面区。与占位文字同可见条件——有流即退
        //（P-distill：有流后画面本身即身份；原 10-19 双态取景框与本组
        // 无流态双框重叠，已删）。全屏态同样隐藏——独占观影不给画面
        // 加框，左上角让位全屏安全条（P1-1，与角标排同逻辑）。
        Item {
            anchors.fill: parent
            visible: videoImage.source == "" && !rightPanel.videoCollapsed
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
        // videoCollapsed 恒 false（见第一行注释），条件保留与折叠
        // 恢复方案兼容；videoFullscreen 仅在互换态可用，双条件防御性共存。
        Item {
            anchors.fill: parent
            visible: !rightPanel.videoCollapsed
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
            radius: Theme.radiusControl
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
                        if (alarmModel.count > 1) alarmListPopup.open()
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

        // 全屏告警列表不再单起浮层（2026-11-30 去冗余）：顶栏在全屏态仍
        // 可见，它的告警胶囊弹层（alarmListPopup）与本处曾有的全屏浮层
        // 内容完全同构（当前告警列表 + 知悉动作）。
        // 安全条只保留"点告警段 → 知悉 + 打开顶栏同一弹层"。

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
    // 过滤后的展示行（ListModel 的 get(i) 不建立绑定依赖，显式刷新）
    property var messageRows: []

    function levelColor(level) {
        return level === "fatal" ? Theme.danger
             : level === "warn" ? Theme.warning
             : Theme.textSecondary
    }

    function messageKindLabel(kind) {
        return kind === "alarm" ? "告警"
             : kind === "statustext" ? "飞控"
             : kind === "command" ? "操作"
             : "系统"
    }

    function refreshMessageRows() {
        var rows = []
        for (var i = 0; i < messageModel.count; ++i) {
            var m = messageModel.get(i)
            if (root.messageFilter !== "all" && m.kind !== root.messageFilter)
                continue
            rows.push({
                text: m.text,
                time: m.time,
                level: m.level,
                kind: m.kind,
                resolved: m.resolved
            })
        }
        root.messageRows = rows
    }

    // 唯一写入入口（告警出现/恢复、飞控 STATUSTEXT、命令与任务结果同源）：
    // level = fatal|warn|info；kind = alarm|statustext|command。
    function pushMessage(text, level, kind, resolved) {
        var panelOpen = (typeof messageCenterPopup !== "undefined")
                        && messageCenterPopup.opened
        messageModel.insert(0, {
            text: resolved ? "已恢复 — " + text : text,
            time: Qt.formatDateTime(new Date(), "HH:mm:ss"),
            level: level !== undefined ? level : "info",
            kind: kind !== undefined ? kind : "alarm",
            resolved: resolved === true
        })
        while (messageModel.count > 100)
            messageModel.remove(messageModel.count - 1)
        if (!panelOpen)
            root.unreadMessageCount++
        // 面板关闭时只累计数据：每条消息都重建 100 行委托是无收益的
        // （S-32），打开时 onOpened 一次性同步
        if (panelOpen)
            root.refreshMessageRows()
    }

    function clearMessages() {
        messageModel.clear()
        root.messageRows = []
        root.unreadMessageCount = 0
        // 清空后同文本 statustext 可再次入流（去重集合同步复位）
        root.statustextTimelineKeys = []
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
        // 草稿可用性：hasDraft 是 Q_INVOKABLE（不建立绑定依赖），
        // 每次打开对话框时刷新一次，供「恢复上次编辑」按钮的 enabled
        property bool draftAvailable: false
        onOpened: draftAvailable = missionFile.hasDraft(root.currentDroneKey)
        enter: PopupEnterTransition { }
exit: PopupExitTransition { }

        background: Rectangle {
            color: Theme.surface
            radius: Theme.radiusCard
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

            // 草稿手动恢复（2026-11-13）：启动与切机都不再自动恢复航线
            //（地图保持干净现场），编辑内容仍按 2s 防抖自动落盘——
            // 入口收在这里，规划不丢。hasDraft 是 Q_INVOKABLE 不建立
            // 绑定依赖，打开对话框时刷新一次即可。
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                ActionButton {
                    text: "恢复上次编辑"
                    implicitHeight: root.touchMode ? 44 : 28; font.pixelSize: Theme.fontLabel
                    Layout.fillWidth: true
                    baseColor: Theme.border
                    pressedColor: Theme.surfacePressed
                    enabled: missionFileDialog.draftAvailable
                    Accessible.name: "载入上次退出前自动保存的航线草稿"
                    onClicked: {
                        root.restoreDraft()
                        missionFileDialog.close()
                    }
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

    // ============ 图传预设（连接配置档案） ============
    // 内置默认 = 当前实际链路（树莓派 SRT/RTSP），用户可删可改。
    // videoPresetsJson 的三态语义见 appSettings 处注释。
    readonly property var videoPresetDefaults: [
        { name: "树莓派 SRT",  url: "srt://192.168.1.20:8890/stream" },
        { name: "树莓派 RTSP", url: "rtsp://192.168.1.20:8554/stream" },
        { name: "仿真下视 (WSL)", url: "udp://@:5000" }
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

    // 每机呼号与机群切机入口已随恒单机化删除（2026-11-12）。
    // 每机视频地址记忆（fleetVideoJson）保留。

    // ============ 图传配置入口（2026-11-13 统一到设置页）============
    // 原「连接图传」对话框（地址 + 传输模式 + 预设 + 连接）已删：
    // 地址/传输模式/预设/连接/断开全部收进「系统设置 → 图传」分类，
    // 视频区状态 chip 与顶栏均不再弹配置层（单一配置入口，避免两套表单
    // 双份维护）。视频区的连接/断开快捷按钮仍保留（纯动作，不配置）。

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
            radius: Theme.radiusCard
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
            radius: Theme.radiusCard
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
                    onClicked: {
                        // 与 Alt+F4 同一条清理路径（S-11），再退事件循环
                        root.beginShutdown()
                        Qt.quit()
                    }
                }
            }
        }
        onOpened: exitCancelButton.forceActiveFocus()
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
