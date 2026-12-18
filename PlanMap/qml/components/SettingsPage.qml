import QtQuick 2.12
import QtQuick.Controls 2.12
import QtQuick.Layouts 1.12
// 飞行时间格式化单一真相（h:mm:ss）：飞控信息分类的系统运行计时消费
import "../scripts/TimeFmt.js" as TimeFmt
// 视频地址校验/{host} 模板规则单一真相（与 main.qml 共用）
import "../scripts/VideoSource.js" as VideoSource

// ============ 系统设置页（交互参照 QGroundControl 设置中心）============
//
// QGC 设置中心的三条交互惯例，此处照搬：
//   1. 全窗独占页面 —— 设置时不与地图/遥测争空间，返回后现场原样保留
//     （地图中心、页签选中态都是状态机属性，不被设置页触碰）；
//   2. 左侧分类列表 + 右侧滚动内容 —— 分类按"用户意图"划分
//     （外观 / 地图 / 图传 / 数传链路 / 关于），不按实现模块划分；
//   3. 改动即时生效 + 即时持久化 —— 无"确定/应用"按钮，
//     杜绝"改了但忘了点应用"的歧义（QGC 同款语义）。
//
// 持久化：store（main.qml 注入的 Qt.labs.settings 对象）是唯一落盘真相，
// 与曲线配置/视频地址等既有键同库同惯例；运行态值（mapSource 等）
// 仍归 main.qml 所有，本页通过信号请求修改，保证单一数据源。
//
// 表单词汇：输入框/下拉框统一走 ThemeField/ThemeComboBox（与按钮同一套
// 底色/圆角/三态边框），设置页与主界面视频对话框是同一任务的镜像表面，
// 两处控件词汇保持一致。
//
// 排版：全部字号走 Theme.font* 令牌（P-typeset），控件定宽按
// Theme.screenScale 缩放（4K 上与文字同步放大，与 main.qml 同惯例）。
//
// 布局响应（impeccable layout）：设置行 Layout.fillWidth，窄窗口自动压缩；
// 内容列宽上限 640×screenScale（说明文字 ~50 中文字/行的阅读量测），左对齐
// 不居中；分节间距走 Theme.spaceXL（与节内 spaceSM 成 3× 节律）；侧栏
// 200×screenScale（含内边距仍留 >120px 给内容区，窗口下限 1024 时
// 内容区 ≈ 780px，不会出现横滚）。
Rectangle {
    id: root

    color: Theme.bgDeep
    visible: false

    // ---- 入场动效（impeccable animate，product 语域）----
    // 全窗覆盖层是应用里最大的一次视图切换：240ms 淡入 + 16px 上浮
    // （OutCubic）传达"进入设置层"，退场保持瞬时（animate.md：退场
    // 比入场快；且 visible=false 语义被测试契约锚定，不拦截）。
    opacity: 0
    transform: Translate {
        id: pageEnterShift
        y: Math.round(16 * root.uiScaleValue)
    }
    onVisibleChanged: if (visible) pageEnter.restart()
    ParallelAnimation {
        id: pageEnter
        // 减少动效档：入场瞬时（本页是全窗层，动效最大，优先响应无障碍偏好）
        NumberAnimation { target: root; property: "opacity"; from: 0; to: 1.0; duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic }
        NumberAnimation { target: pageEnterShift; property: "y"; from: Math.round(16 * root.uiScaleValue); to: 0; duration: Theme.reduceMotion ? 0 : 240; easing.type: Easing.OutCubic }
    }

    // ---- 注入（实例化处绑定）----
    property var store: null              // Qt.labs.settings 对象（落盘真相）
    // 无边框窗口左端豁免带（S-08）：按「‹ 返回」实际右缘计算，随
    // screenScale 缩放——固定 96px 在 1.4 档会被放大的按钮越过，
    // 落在 HTCAPTION 拖动区里的点击会被系统消费。main.qml 打开本页时读取。
    readonly property real captionExcludeLeft:
        backButton.mapToItem(null, backButton.width, 0).x
    property var currentVehicle: null     // 当前在控飞机（main.qml 注入，传感器兼容面板只读）
    // EKF 位定义（2026-11-13 飞控核心卡迁入）：单一真相在 main.qml
    // root.ekfCellDefs，本页只消费——不复制位表（防两处漂移）
    property var ekfCells: []
    // ---- 遥测曲线配置（2026-11-13 自曲线页迁入）----
    // 字段数组/时间窗的回显来源，改动一律经 apply* 回调写回 main.qml
    //（单一真相 + 持久化），本页不直接持有运行态。
    property int chartWindowSec: 300
    property var chartAltFields: []
    property var chartVoltFields: []
    property var chartLinkFields: []
    property var chartVibFields: []
    // ChartExporter（C++ context property 经 main.qml 中转注入）：方案存档
    property var chartExporter: null
    property var applyChartWindowSec: null
    property var applyChartFields: null
    // UX-MI-08：序列配置恢复默认（main.qml 提供基准与持久化）
    property var resetChartFields: null
    // UX-ER-01：重新运行首次接入向导（main.qml 提供）
    property var rerunOnboarding: null
    // UX-ER-08：诊断包导出（main.qml 提供；脱敏 JSON）
    property var exportDiagnostics: null
    // UX-EM-04：声音试听（main.qml 提供，与档位无关）
    property var previewAlertSound: null
    property var exportChartProfile: null
    property var importChartProfile: null
    // 序列配置版本号：字段数组内容原地改不建立绑定依赖，用计数强制重估
    //（与 chartFieldConfigPopup 旧实现的 rev 同惯例）
    property int chartCfgRev: 0
    property var chartProfiles: []
    property string mapSource: "gaode_road"  // 运行态回显（main.qml 绑定，QGC 式多源）
    property real uiScaleValue: 1.0       // 界面缩放展示（main.qml 绑定 uiScale）
    // 图传预设：数据与落盘函数归 main.qml（单一真相），本页只做管理 UI。
    // 默认值 []/null 保证测试探针不注入也能安全实例化
    property var videoPresets: []
    property var saveVideoPresets: null
    // 视觉伴飞端连接态（2026-11-29 集成到 UAVControl）：main.qml 注入
    // visionLink.connected；地址本体是 store.visionEndpoint（单一真相）。
    // 组件不直接引用 context property，测试探针/嵌入形态不注入也安全
    property bool visionConnected: false
    // 视频回放（2026-10-27）：录像器（列表/删除）与回放控制器（播放/seek），
    // 同为 null 保测试探针安全
    property var recorder: null
    property var playback: null
    // 飞行数据回放（2026-12-11）：tlog 记录器（列表/删除/导出）与重放引擎
    //（打开/播放/seek/变速），同为 null 保测试探针安全
    property var flightRecorder: null
    property var replayEngine: null
    // 请求主窗口修改运行态：底图源（QGC 式多源）。运行态归 main.qml，跨文件走信号。
    signal setMapSourceRequested(string source)
    // 请求打开离线包对话框（对话框本体在 main.qml）
    signal requestOfflinePack()
    // UX-PS-02：场景预设（由 main.qml 统一套用既有设置键/入口）
    signal scenePresetRequested(string key)
    signal backRequested()

    // 缓存占用（MB）：打开设置页/清缓存/下载完成后手动刷新，
    // 不做绑定——遍历缓存目录是全目录 IO，绑到属性会高频重算。
    // 缓存占用：异步统计结果（S-37），由 C++ 分片扫描后回传
    readonly property int cacheSizeMb: tileDownloader ? tileDownloader.cacheSizeMb : 0
    readonly property int cacheLimitMb: 2048

    // ---- 录像存储（2026-11-06 设置页可配）----
    // 目录与占用在刷新录像列表时一并计算（全目录 IO 不绑属性）；
    // 容量预算持久化在 store.videoRecordBudgetMb，录像器只执行
    property string recordingsRootText: ""
    property double recordingsTotalMb: 0
    property string recordCleanupNotice: ""

    // 启动即把持久化的容量预算推给录像器，并把越界旧值归一（C++ 夹紧后回写）
    Component.onCompleted: {
        if (recorder && store) {
            recorder.budgetMb = store.videoRecordBudgetMb
            store.videoRecordBudgetMb = recorder.budgetMb
        }
        loadRecentCategories()
    }

    // categoryKey（可选）：按分类 key 直达（如 "video" 图传）——主界面
    // 图传状态 chip / 首次连接等入口统一跳这里（2026-11-13 图传配置
    // 统一收进设置页）；缺省仍回「通用」。
    function openPage(categoryKey) {
        refreshCacheSize()
        refreshRecordings()   // 回放列表：进设置页时按当前录像目录刷新
        refreshFlights()      // 飞行数据回放列表：进页时按当前 tlog 目录刷新
        flightSyncNotice = ""
        refreshChartProfiles()  // 曲线方案存档：进页重载（Q_INVOKABLE 不自动刷新）
        loadRecentCategories()  // 最近访问（UX-EF-07）：进页重载持久化值
        lastDeletedRecording = ""   // 撤销条只服务本次进页的删除动作
        visible = true
        var idx = 0
        if (categoryKey) {
            for (var i = 0; i < categories.length; ++i) {
                if (categories[i].key === categoryKey) { idx = i; break }
            }
        }
        categoryList.currentIndex = idx
        // 直达分类也要计入"最近"（currentIndex 未变化时信号不触发）
        if (categories[idx]) recordRecentCategory(categories[idx].key)
        categoryList.forceActiveFocus()
    }

    // UX-EF-08：本次飞行分段（起点由 main.qml 注入；0 = 无会话）
    property double sessionStartMs: 0
    property bool recordingsSessionOnly: false
    // UX-ER-07：最近删除的录像（回收站保留 7 天，可一键撤销）
    property string lastDeletedRecording: ""
    // 录像列表（视频回放分类）：recorder.listRecordings() 是 Q_INVOKABLE
    // 非属性，不自动刷新——进页/删除后显式重载（与 missionListModel 同惯例）。
    // 函数定义在 root 层（openPage 与页内共用），不放 replayCol——作用域
    // 分裂会让 openPage 调不到（ReferenceError 中断后续 visible=true）
    ListModel { id: recordingModel }
    function refreshRecordings() {
        recordingModel.clear()
        recordingsTotalMb = 0
        if (!recorder) {
            recordingsRootText = ""
            return
        }
        recordingsRootText = recorder.recordingsRoot()
        var list = recorder.listRecordings()
        var total = 0
        for (var i = 0; i < list.length; ++i) {
            total += Number(list[i].sizeBytes)
            // UX-EF-08：仅本次飞行（modifiedMs 缺失的旧桩数据不过滤）
            if (recordingsSessionOnly && sessionStartMs > 0
                    && Number(list[i].modifiedMs) < sessionStartMs)
                continue
            recordingModel.append(list[i])
        }
        recordingsTotalMb = Math.round(total / (1024 * 1024) * 10) / 10
    }
    // 回放时间显示 m:ss（mono 字体，数据载体惯例）
    function fmtMs(ms) {
        var s = Math.max(0, Math.round(ms / 1000))
        return Math.floor(s / 60) + ":" + ("0" + (s % 60)).slice(-2)
    }

    // ---- 飞行数据回放（2026-12-11）----
    // 目录与列表：flightRecorder.listFlights() 是 Q_INVOKABLE 非属性，
    // 不自动刷新——进页/删除后显式重载（与 recordingModel 同惯例）。
    property string flightsRootText: ""
    property string flightCleanupNotice: ""
    property string flightSyncNotice: ""
    ListModel { id: flightModel }
    function refreshFlights() {
        flightModel.clear()
        if (!flightRecorder) {
            flightsRootText = ""
            return
        }
        flightsRootText = flightRecorder.flightsRoot()
        var list = flightRecorder.listFlights()
        for (var i = 0; i < list.length; ++i)
            flightModel.append(list[i])
    }
    // 回放提示（成功/失败）放在列表头部：长列表在底部操作时自动滚到提示处，
    // 避免提示文案在屏幕外看不见（失败静默 = 操作失效）。
    function showFlightNotice(text) {
        flightSyncNotice = text
        if (flightFlickable && flightListSection && flightCol) {
            var y = flightListSection.mapToItem(flightCol, 0, 0).y
            flightFlickable.contentY = Math.max(0, y - 16)
        }
    }

    // U6（2026-12-15）：复盘直达——进「飞行回放」分类并把最近一次会话直接
    // 装进内嵌播放器（listFlights 按时间降序，首项即最近一次；无记录时只
    // 停在列表，不装空会话）。入口在主界面（任务小结卡 / 命令面板）。
    function openFlightReplayLatest() {
        openPage("flight")
        if (!sessionPlayer || flightModel.count <= 0) return
        if (sessionPlayer.openSession(flightModel.get(0).name)) {
            flightSyncNotice = ""
            flightFlickable.contentY = 0
        } else {
            showFlightNotice("回放失败："
                    + (sessionPlayer.statusText !== ""
                       ? sessionPlayer.statusText
                       : flightModel.get(0).name))
        }
    }

    // 阶段③数据+视频同步回放（旧版按墙钟区间匹配录像的两支函数）已于
    // 2026-12-15 删除：完整回放改由 SessionPlayer 承担（设置页内嵌播放器
    // 与独立 PlanMapPlayer 共用），原路径无调用点，且其重放引擎会把历史
    // 报文灌进主界面 VehicleRegistry，与控制门禁形成互锁缺口。

    // ---- 遥测曲线配置辅助（2026-11-13 自曲线页迁入）----
    function chartGroupDefs(group) {
        chartCfgRev   // 版本依赖：数组内容原地改后强制重估
        return group === "alt" ? chartAltFields
             : group === "volt" ? chartVoltFields
             : group === "link" ? chartLinkFields
             : chartVibFields
    }
    function chartDefOf(group, index) {
        var defs = chartGroupDefs(group)
        return index >= 0 && index < defs.length ? defs[index] : null
    }
    // 单序列三态切换：只改目标项，其余保持——副本交回 main.qml 赋值持久化
    function setChartAxis(group, index, axis) {
        var src = chartGroupDefs(group)
        if (index < 0 || index >= src.length) return
        var copy = []
        for (var i = 0; i < src.length; ++i) {
            var d = src[i]
            copy.push({ key: d.key, name: d.name, colorKey: d.colorKey,
                        unit: d.unit, axis: i === index ? axis : d.axis,
                        enabled: i === index ? axis !== "off" : d.enabled !== false })
        }
        if (applyChartFields) applyChartFields(group, copy)
        chartCfgRev++
    }
    // 方案存档列表：listProfiles 是 Q_INVOKABLE，不自动刷新——进页/增删后显式重载
    function refreshChartProfiles() {
        chartProfiles = chartExporter ? chartExporter.listProfiles() : []
    }

    function refreshCacheSize() {
        // 触发异步统计，结果经 cacheSizeMb 绑定回传（S-37）
        if (tileDownloader) tileDownloader.refreshCacheSize()
    }

    // ---- 设置搜索（UX-EF-07 / U8 2026-12-15）：分类级 + 控件级两级命中 ----
    // 分类级：分类名/描述/分组/关键词直接切分类（既有行为，命中即停）。
    // 控件级：分类元数据都没命中时，继续在全部已实例化的分类内容里按控件
    // 文案找首个命中——这是解决"知道叫什么、不知道藏在哪个分类"的关键；
    // 命中后切到该分类并滚到控件，再把命中项闪一下说明"就是这里"。
    property bool settingsSearchFound: true
    // 最近一次搜到的控件（只服务高亮框；页面切换/清空搜索即失效）
    property Item settingsSearchHit: null
    function categoryKeywords(key) {
        switch (key) {
        case "general":  return "主题 外观 字体 缩放 密度 告警 声音 单位 语言"
        case "map":      return "地图 底图 瓦片 缓存 离线 卫星 路网"
        case "video":    return "图传 rtsp srt 推流 视觉 伴飞 地址 码流"
        case "flight":   return "飞行 回放 tlog 数据 记录 导出 遥测"
        case "link":     return "数传 串口 udp 端口 波特率 链路 电台"
        case "sensor":   return "传感器 罗盘 校准 磁偏 加速度"
        case "params":   return "参数 读写 备份 恢复 范围"
        case "fcInfo":   return "固件 硬件 ekf 健康 版本"
        case "chart":    return "曲线 遥测 序列 时间窗 方案"
        case "shortcut": return "快捷键 键位 命令面板"
        case "about":    return "关于 版本 部署 诊断 日志"
        default:         return ""
        }
    }
    function searchCategories(query) {
        var q = String(query === undefined ? "" : query).trim().toLowerCase()
        settingsSearchFound = true
        settingsSearchHit = null
        if (q === "") return
        // ① 分类级命中：切分类后仍在分类内做一次精确滚动（命中才滚）
        for (var i = 0; i < categories.length; ++i) {
            var c = categories[i]
            var hay = (c.name + " " + c.desc + " " + c.group + " "
                       + categoryKeywords(c.key)).toLowerCase()
            if (hay.indexOf(q) >= 0) {
                categoryList.currentIndex = i
                searchControlInPage(i, q)
                return
            }
        }
        // ② 控件级兜底：按页序扫全部分类（contentStack 子序 == categories 序）
        for (var j = 0; j < contentStack.children.length; ++j) {
            if (searchControlInPage(j, q)) {
                categoryList.currentIndex = j
                return
            }
        }
        settingsSearchFound = false
    }
    // 在指定分类页内找首个文案命中的控件，命中则滚动 + 高亮，返回是否命中
    function searchControlInPage(index, q) {
        var page = contentStack.children[index]
        if (!page || !page.contentItem) return false
        var hit = findTextItem(page.contentItem, q, 0)
        if (!hit) return false
        var pos = hit.mapToItem(page.contentItem, 0, 0)
        page.contentY = Math.max(0, Math.min(pos.y - Theme.spaceLG,
                                             Math.max(0, page.contentHeight
                                                         - page.height)))
        settingsSearchHit = hit
        searchHitFlash.show(hit)
        return true
    }
    // 深度优先找首个文案命中的控件。只认"短文案"（≤ 40 字）：
    // 说明段落（几十上百字）也能搜到，但拿它做定位会把整段说明当目标，
    // 高亮框盖住半屏反而看不出改动点在哪。
    function findTextItem(item, q, depth) {
        if (!item || depth > 40) return null
        if (typeof item.text === "string" && item.text.length > 0
                && item.text.length <= 40
                && item.text.toLowerCase().indexOf(q) >= 0)
            return item
        var kids = item.children
        for (var i = 0; i < kids.length; ++i) {
            var hit = findTextItem(kids[i], q, depth + 1)
            if (hit) return hit
        }
        return null
    }

    // ---- 最近访问分类（UX-EF-07）：侧栏顶部最多 3 个快捷入口 ----
    // 只记录 key 数组并持久化（store.settingsRecentCategoriesJson），不重排
    // 主列表——contentStack 的页序与 categories 索引一一对应，重排会让
    // currentIndex 指向错误页面。坏 JSON 静默回空（不卡设置页）。
    property var recentCategories: []
    function categoryIndexByKey(key) {
        for (var i = 0; i < categories.length; ++i)
            if (categories[i].key === key) return i
        return -1
    }
    function categoryNameByKey(key) {
        var i = categoryIndexByKey(key)
        return i >= 0 ? categories[i].name : key
    }
    function loadRecentCategories() {
        recentCategories = []
        if (!store) return
        var raw = store.settingsRecentCategoriesJson
        if (!raw) return
        try {
            var arr = JSON.parse(raw)
            if (!Array.isArray(arr)) return
            var out = []
            for (var i = 0; i < arr.length && out.length < 3; ++i) {
                var k = String(arr[i])
                if (categoryIndexByKey(k) >= 0 && out.indexOf(k) < 0)
                    out.push(k)
            }
            recentCategories = out
        } catch (e) {
            recentCategories = []
        }
    }
    function recordRecentCategory(key) {
        if (!store || categoryIndexByKey(key) < 0) return
        var list = recentCategories.slice()
        var i = list.indexOf(key)
        if (i >= 0) list.splice(i, 1)
        list.unshift(key)
        if (list.length > 3) list = list.slice(0, 3)
        recentCategories = list
        store.settingsRecentCategoriesJson = JSON.stringify(list)
    }

    // 主题应用：与 main.qml 启动逻辑同一套语义（手动档直用含柔雾，
    // 跟随系统档读注册表探测、只映射深/浅）。放本页一份薄实现而非
    // 回调注入：几行逻辑不值得为 DRY 引入双向依赖。
    function applyThemeMode(mode) {
        store.themeMode = mode
        Theme.setPalette(mode >= 0 ? mode
                     : (typeof systemTheme !== "undefined"
                        && systemTheme.appUsesDarkTheme ? 0 : 1))
    }

    // UX-EM-05：低光模式一键 = 柔雾主题 + 减少动效；退出恢复进入前状态。
    function toggleLowLightMode() {
        if (!store) return
        if (!store.lowLightMode) {
            store.lowLightPrevTheme = store.themeMode
            store.lowLightPrevReduceMotion = store.reduceMotion
            store.lowLightMode = true
            root.applyThemeMode(2)
            store.reduceMotion = true
        } else {
            store.lowLightMode = false
            root.applyThemeMode(store.lowLightPrevTheme)
            store.reduceMotion = store.lowLightPrevReduceMotion
        }
    }

    // 链路卡状态文案（2026-10-26 路线 B 多链路：按 linksSnapshot 的 state
    // 刻度 0 未连接/1 监听中/2 已连接/3 丢失；与 main.qml activeDroneLink
    // 同语义，独立实现因为本页按"每条链路"呈现而非聚合）
    function linkStateText(state) {
        switch (state) {
        case 1: return "监听中"
        case 2: return "已连接"
        case 3: return "链路丢失"
        default: return "未连接"
        }
    }
    // 状态点配色：已连接绿/丢失红/监听黄/未连接灰（沿用现有状态点样式）
    function linkStateColor(state) {
        return state === 2 ? Theme.success
             : state === 3 ? Theme.danger
             : state === 1 ? Theme.warning
             : Theme.textSecondary
    }

    // mavlinkSourceWhitelistJson 读写（2026-10-29 来源白名单；单一真相
    // 在 main.qml 的 appSettings/store）：JSON 数组如 ["192.168.1.20"]；
    // "" 未配置（自动学习）/ 损坏 JSON 回 []（不卡设置页）
    function readWhitelist() {
        var raw = store && store.mavlinkSourceWhitelistJson
                  ? store.mavlinkSourceWhitelistJson : ""
        try {
            var arr = JSON.parse(raw !== "" ? raw : "[]")
            if (!Array.isArray(arr)) return []
            var out = []
            for (var i = 0; i < arr.length; ++i) {
                if (typeof arr[i] === "string" && arr[i] !== "") out.push(arr[i])
            }
            return out
        } catch (e) {
            return []
        }
    }
    // 空表存 ""（未配置语义）；C++ 已归一校验，这里存"有效集"而非原始输入
    function writeWhitelist(addrs) {
        if (store)
            store.mavlinkSourceWhitelistJson =
                addrs.length > 0 ? JSON.stringify(addrs) : ""
    }

    // ---- 分类定义（sidebar 与内容页共用一份顺序）----
    // group 字段只服务侧栏分组节律（2026-11-13）：与内容区 spaceXL 分节
    // 同构的三段心智（常规/飞行/系统），不参与内容页与 headerBar desc 逻辑。
    // desc 长度以侧栏「大字」字号档为准：侧栏宽 200×screenScale 扣内边距
    // 后约 160px，dataScale 1.25 下中文 15px/字——控制在 8 个汉字当量内，
    // 否则 elide 截断（用户实测反馈的溢出源）
    readonly property var categories: [
        { key: "general", name: "通用",   desc: "外观与显示", group: "常规设置" },
        { key: "map",     name: "地图",   desc: "底图与缓存", group: "常规设置" },
        { key: "video",   name: "图传",   desc: "RTSP/SRT 接入", group: "常规设置" },
        { key: "flight",  name: "飞行回放", desc: "数据与回放", group: "常规设置" },
        { key: "link",    name: "数传链路", desc: "UDP/串口链路", group: "飞行配置" },
        { key: "sensor",  name: "传感器", desc: "罗盘与校准", group: "飞行配置" },
        { key: "params",  name: "飞控参数", desc: "参数读写", group: "飞行配置" },
        // 飞控信息（2026-11-13）：原主界面详情「飞控核心」卡迁入——固件/
        // 硬件/EKF 融合/运行计时/EKF 矩阵属地面诊断信息，不参与飞行扫读；
        // 恒为 "—" 的占位行（CPU/RAM/温度/黑匣子）随卡退役。
        { key: "fcInfo",  name: "飞控信息", desc: "固件与 EKF", group: "飞行配置" },
        // 遥测曲线（2026-11-13 页签减负）：时间窗/序列轴/方案存档迁入——
        // 曲线页只留看图，配置属低频操作
        { key: "chart",   name: "遥测曲线", desc: "窗口与序列", group: "飞行配置" },
        // 快捷键一览（2026-11-05）：全库 11 组全局快捷键此前没有任何
        // 界面入口，操作员只能靠记忆或翻文档。只读展示——改键位要动
        // main.qml 的 Shortcut 声明，超出设置页职责。
        { key: "shortcut", name: "快捷键", desc: "键位一览", group: "系统" },
        { key: "about",   name: "关于",   desc: "版本与部署", group: "系统" }
    ]

    // ============ 头部：返回 + 标题 ============
    // G-chrome 分层：设置页是全屏覆盖层，headerBar 与主界面顶栏同属
    // "chrome 层"（全局导航），borderStrong 分隔线与工作区（surface）
    // 一眼分层。2026-11-27 去 AI 味：与顶栏同步改平色 chromeSurface
    //（原微渐变删除，见 Theme.qml 平色限档）。
    Rectangle {
        id: headerBar
        anchors { top: parent.top; left: parent.left; right: parent.right }
        height: Math.round(44 * Theme.screenScale)
        color: Theme.chromeSurface

        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: 1
            color: Theme.borderStrong
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Theme.spaceMD; anchors.rightMargin: Theme.spaceMD
            spacing: Theme.spaceMD

            ActionButton {
                id: backButton
                text: "‹ 返回"
                implicitHeight: Math.round(28 * Theme.screenScale)
                font.pixelSize: Theme.fontBody
                Layout.preferredWidth: Math.round(68 * Theme.screenScale)
                baseColor: Theme.border; pressedColor: Theme.surfacePressed
                onClicked: root.backRequested()
            }
            Text {
                text: "系统设置"
                font.pixelSize: Theme.fontHeading; font.bold: true
                color: Theme.textPrimary
            }
            Text {
                // 当前分类的补充说明，帮助建立"在哪改什么"的心智地图
                text: root.categories[categoryList.currentIndex]
                      ? root.categories[categoryList.currentIndex].desc : ""
                font.pixelSize: Theme.fontBody
                color: Theme.textSecondary
            }
            // UX-EF-07 / U8：输入分类名或控件名直达（如“图传”“罗盘”“剩余电量”）
            ThemeField {
                id: settingsSearchField
                Layout.preferredWidth: Math.round(160 * Theme.screenScale)
                placeholderText: "搜索设置（分类或选项）"
                // 控件级搜索要遍历当前分类的控件树，逐字触发太浪费；
                // 空串立即复位（无结果提示要马上消失），其余 220ms 防抖。
                onTextChanged: {
                    searchDebounce.query = text
                    if (text.trim() === "") {
                        searchDebounce.stop()
                        root.searchCategories("")
                    } else {
                        searchDebounce.restart()
                    }
                }
            }
            Timer {
                id: searchDebounce
                interval: 220
                property string query: ""
                onTriggered: root.searchCategories(query)
            }
            // UX-EM-06：搜索无结果要立刻说清楚（不能静默无反应）
            Text {
                visible: settingsSearchField.text.trim() !== ""
                         && !root.settingsSearchFound
                text: "无匹配 — 试 图传/罗盘/剩余电量"
                font.pixelSize: Theme.fontLabel
                color: Theme.warning
            }
            Item { Layout.fillWidth: true }
            // UX-MI-07（G8）：设置项无“应用”按钮，必须让“已即时保存”可感知；
            // “跟随系统主题”等少数项需重启，说明文字在对应分节内单独标注。
            Text {
                id: autoSaveHint
                // 窄窗（<1200）让位给搜索框与分类说明；自动保存语义仍成立
                visible: root.width >= 1200
                text: "✓ 改动即时生效并自动保存"
                font.pixelSize: Theme.fontLabel
                color: Theme.success
                ToolTip.visible: autoSaveHover.containsMouse
                ToolTip.delay: 400
                ToolTip.text: "本页没有“确定/应用”按钮：改动立即生效并写入配置。\n"
                              + "标注“需重启”的少数项（如跟随系统主题）例外。"
                MouseArea {
                    id: autoSaveHover
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.NoButton
                }
            }
        }
    }

    // ============ 左侧分类栏 ============
    Rectangle {
        id: sidebar
        anchors { top: headerBar.bottom; left: parent.left; bottom: parent.bottom }
        // 宽度随 screenScale 缩放：4K 下内容整体放大时侧栏同比例，
        // 否则内容/侧栏字号比例失衡（原 190 固定值）。
        // 200（4pt 网格）：190 下最长描述「RTSP/SRT 接入」在「大字」
        // 数据字号档（dataScale 1.25）会被 elide 截断——侧栏须容得下
        // 字号档的最大档，而不是只按标准档定宽
        width: Math.round(200 * Theme.screenScale)
        color: Theme.surface

        Rectangle {
            anchors { top: parent.top; bottom: parent.bottom; right: parent.right }
            width: 1
            color: Theme.border
        }

        // 最近访问（UX-EF-07）：不重排主列表（contentStack 页序与索引一一
        // 对应），在侧栏顶部给最多 3 个快捷入口；Flow 在 200px 侧栏内自动
        // 折行，长分类名不会把侧栏撑破。
        Flow {
            id: recentCategoryRow
            anchors { top: parent.top; left: parent.left; right: parent.right
                      margins: Theme.spaceSM }
            spacing: Theme.spacePill
            visible: root.recentCategories.length > 0
            height: visible ? implicitHeight : 0
            Text {
                text: "最近"
                font.pixelSize: Theme.fontCaption
                color: Theme.textSecondary
                height: Math.round(22 * Theme.screenScale)
                verticalAlignment: Text.AlignVCenter
            }
            Repeater {
                model: root.recentCategories
                delegate: ActionButton {
                    text: root.categoryNameByKey(modelData)
                    implicitHeight: Math.round(22 * Theme.screenScale)
                    font.pixelSize: Theme.fontCaption
                    baseColor: Theme.border
                    pressedColor: Theme.surfacePressed
                    Accessible.name: "最近访问：" + root.categoryNameByKey(modelData)
                    onClicked: categoryList.currentIndex =
                        root.categoryIndexByKey(modelData)
                }
            }
        }

        ListView {
            id: categoryList
            anchors { top: recentCategoryRow.visible ? recentCategoryRow.bottom
                                                      : parent.top
                      left: parent.left; right: parent.right; bottom: parent.bottom
                      margins: Theme.spaceSM }
            anchors.topMargin: recentCategoryRow.visible
                              ? Theme.spaceXS : Theme.spaceSM
            model: root.categories
            currentIndex: 0
            spacing: Theme.spaceTight
            clip: true
            // 键盘上下键切换分类（QGC 设置中心同款键盘路径）
            keyNavigationEnabled: true
            boundsBehavior: Flickable.StopAtBounds
            // 分类切换（鼠标/键盘/搜索直达）都计入"最近访问"
            onCurrentIndexChanged: if (visible && root.categories[currentIndex])
                root.recordRecentCategory(root.categories[currentIndex].key)

            delegate: ItemDelegate {
                id: categoryDelegate
                width: categoryList.width
                // 组头（2026-11-13 侧栏分组）：与本类前一项 group 不同时（含
                // 首项）在项顶显示分组标签。组头是 delegate 的一部分而非独立
                // 项——ListView 的 index 语义不变，键盘导航与 contentStack 的
                // currentIndex 直取（契约锚定）零影响。
                readonly property bool isGroupStart: index === 0
                    || modelData.group !== root.categories[index - 1].group
                // 高度不固定，由 contentItem 撑开（AbstractButton 的
                // implicitHeight = contentItem.implicitHeight + padding）。
                // 固定行高是溢出根源：名称/描述字号受 dataScale 影响，
                // 「大字」档 caption 涨 25%，48/64 的定高档必然裁字；
                // 且组头行比普通行多一行，两档本身高度就不同。
                padding: Theme.spaceSM
                leftPadding: Theme.spaceMD
                // 右侧留出滚动条覆盖带（overlay 滚动条压在内容右缘）
                rightPadding: Theme.spaceMD
                highlighted: ListView.isCurrentItem
                hoverEnabled: true

                background: Rectangle {
                    radius: Theme.radiusControl
                    color: ListView.isCurrentItem ? Theme.surfaceRaised
                         : categoryDelegate.hovered ? Theme.border
                         : "transparent"
                    border.width: ListView.isCurrentItem ? 1 : 0
                    border.color: Theme.border
                    Behavior on color { ColorAnimation { duration: 90 } }

                    // 左缘 accent 竖条：桌面导航惯例的"当前位置"海锚
                    //（底色变化之外的一眼可辨指示，3px 平色，军标克制）。
                    // 上下缩进 radiusControl 避开圆角弧线。
                    Rectangle {
                        visible: categoryDelegate.ListView.isCurrentItem
                        x: Theme.spaceXS
                        y: Theme.radiusControl
                        width: 3
                        height: parent.height - 2 * Theme.radiusControl
                        radius: 1
                        color: Theme.accent
                    }
                }

                contentItem: ColumnLayout {
                    spacing: Theme.spaceTight
                    Text {
                        visible: categoryDelegate.isGroupStart
                        text: modelData.group
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSecondary
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        Layout.bottomMargin: Theme.spaceXS
                    }
                    Text {
                        text: modelData.name
                        font.pixelSize: Theme.fontEmphasis
                        font.bold: categoryDelegate.ListView.isCurrentItem
                        color: categoryDelegate.ListView.isCurrentItem
                               ? Theme.textPrimary : Theme.textSoft
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }
                    Text {
                        text: modelData.desc
                        font.pixelSize: Theme.fontCaption
                        color: Theme.textSecondary
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }
                }

                onClicked: categoryList.currentIndex = index
                Accessible.role: Accessible.PageTab
                Accessible.name: modelData.name
            }

            ScrollBar.vertical: ScrollBar { }
        }
    }

    // ============ 右侧内容区 ============
    // U8：搜索命中的瞬时高亮（240ms OutCubic 淡出，只传达"跳到这里"）。
    // 覆盖层用页面坐标直接定位在命中控件上，不参与任何布局；找不到控件
    // （分类级命中但分类内无同名项）时保持隐藏。
    Rectangle {
        id: searchHitFlash
        z: 40
        visible: opacity > 0
        color: "transparent"
        radius: Theme.radiusControl
        border.width: 2
        border.color: Theme.accent
        opacity: 0
        function show(item) {
            if (!item || item.width <= 0 || item.height <= 0) return
            var p = item.mapToItem(root, 0, 0)
            x = p.x - Theme.spaceXS
            y = p.y - Theme.spaceXS
            width = item.width + Theme.spaceXS * 2
            height = item.height + Theme.spaceXS * 2
            flashAnim.restart()
        }
        SequentialAnimation {
            id: flashAnim
            PropertyAction { target: searchHitFlash; property: "opacity"; value: 1 }
            NumberAnimation { target: searchHitFlash; property: "opacity"; to: 0
                              duration: Theme.reduceMotion ? 0 : 240
                              easing.type: Easing.OutCubic }
        }
    }

    Rectangle {
        anchors { top: headerBar.bottom; left: sidebar.right; right: parent.right; bottom: parent.bottom }
        color: Theme.bgDeep

        StackLayout {
            id: contentStack
            anchors.fill: parent
            anchors.margins: Theme.spaceLG
            currentIndex: categoryList.currentIndex

            // 分类切换内容淡入（impeccable animate）：150ms OutCubic，
            // 传达"内容层已就位"，瞬时换页的生硬感消除；布局属性不动
            onCurrentIndexChanged: categoryFade.restart()
            SequentialAnimation {
                id: categoryFade
                NumberAnimation { target: contentStack; property: "opacity"; from: 0; to: 1.0; duration: Theme.reduceMotion ? 0 : 150; easing.type: Easing.OutCubic }
            }

            // ================= 通用 =================
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: generalCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: generalCol
                    width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
                    spacing: Theme.spaceXL

                    // ---- 外观 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "外观"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "主题"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            RowLayout {
                                spacing: Theme.spacePill
                                Repeater {
                                    model: [
                                        { label: "跟随系统", value: -1 },
                                        { label: "深色", value: 0 },
                                        { label: "浅色", value: 1 },
                                        { label: "柔雾", value: 2 }
                                    ]
                                    delegate: ActionButton {
                                        text: modelData.label
                                        implicitHeight: Math.round(28 * Theme.screenScale)
                                        font.pixelSize: Theme.fontBody
                                        Layout.preferredWidth: Math.round((modelData.label.length > 2 ? 84 : 60)
                                                                          * Theme.screenScale)
                                        checked: store ? store.themeMode === modelData.value : false
                                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                        checkedColor: Theme.accentDeep
                                        onClicked: root.applyThemeMode(modelData.value)
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "「跟随系统」按启动时 Windows 的深浅色决定（运行中改系统主题需重启生效）；「柔雾」为低对比暗色板（Catppuccin Frappé）。四档改动立即生效并持久化，下次启动恢复所选档。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "低光模式"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ActionButton {
                                text: store && store.lowLightMode ? "已开启 · 点击退出" : "一键切换"
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                checked: store ? store.lowLightMode : false
                                checkedColor: Theme.accentDeep
                                onClicked: root.toggleLowLightMode()
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "低光模式 = 柔雾主题 + 减少动效，适合夜间/车内作业；退出时恢复进入前的主题与动效档。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- 显示 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "显示"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "触摸模式"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            RowLayout {
                                spacing: Theme.spacePill
                                Repeater {
                                    model: [
                                        { label: "自动", value: -1 },
                                        { label: "开启", value: 1 },
                                        { label: "关闭", value: 0 }
                                    ]
                                    delegate: ActionButton {
                                        text: modelData.label
                                        implicitHeight: Math.round(28 * Theme.screenScale)
                                        font.pixelSize: Theme.fontBody
                                        Layout.preferredWidth: Math.round(60 * Theme.screenScale)
                                        checked: store ? store.touchModeOverride === modelData.value : false
                                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                        checkedColor: Theme.accentDeep
                                        onClicked: store.touchModeOverride = modelData.value
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "自动档按屏幕尺寸判定：2K/4K（界面缩放 ≥ 1.2）或触摸屏自动开启，主要操作区热区抬升到 44px（顶栏受 32px 高度约束保持紧凑，命中区仍为 28px 桌面下限）；手动开启/关闭将永久压过自动判定。当前界面缩放 "
                                  + (uiScaleValue >= 1.2
                                     ? uiScaleValue + "，触摸档已自动开启"
                                     : uiScaleValue + "，未达触摸档阈值") + "。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // 数据字号档（P-typeset）：作用于全部数据面板文字
                        //（遥测行/关键遥测/告警条/徽章/看板），三档即时生效。
                        // 大字档面向强光/低视力——野外操作员可读性的文字侧冗余通道。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "数据字号"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            RowLayout {
                                spacing: Theme.spacePill
                                Repeater {
                                    model: [
                                        { label: "紧凑", value: 0 },
                                        { label: "标准", value: 1 },
                                        { label: "大字", value: 2 }
                                    ]
                                    delegate: ActionButton {
                                        text: modelData.label
                                        implicitHeight: Math.round(28 * Theme.screenScale)
                                        font.pixelSize: Theme.fontBody
                                        Layout.preferredWidth: Math.round(60 * Theme.screenScale)
                                        checked: store ? store.dataTextScale === modelData.value : false
                                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                        checkedColor: Theme.accentDeep
                                        onClicked: store.dataTextScale = modelData.value
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "紧凑档省出约 10% 空间；大字档面向强光/低视力场景，关键遥测与告警 13px→15px，随屏幕缩放叠加。改动立即生效并持久化。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // 布局密度档（UX-PS-01）：只压缩/放大右栏三行区间距与
                        // 航点表行高（Theme.densityGap 消费点），不改字号——
                        // 字号有上一档独立控制；设置页/对话框保持标准节律。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "布局密度"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            RowLayout {
                                spacing: Theme.spacePill
                                Repeater {
                                    model: [
                                        { label: "紧凑", value: 0 },
                                        { label: "标准", value: 1 },
                                        { label: "舒适", value: 2 }
                                    ]
                                    delegate: ActionButton {
                                        text: modelData.label
                                        implicitHeight: Math.round(28 * Theme.screenScale)
                                        font.pixelSize: Theme.fontBody
                                        Layout.preferredWidth: Math.round(60 * Theme.screenScale)
                                        checked: store ? store.uiDensity === modelData.value : false
                                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                        checkedColor: Theme.accentDeep
                                        onClicked: store.uiDensity = modelData.value
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "紧凑档收窄右栏三行区间距并压低航点表行高（小屏同屏多约 1 行遥测），舒适档加大呼吸；两者都不改变字号。改动立即生效并持久化。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // 场景预设（UX-PS-02）：一键套用既有设置键（底图/图传
                        // 角色/曲线时间窗/主题/字号），应用后仍可逐项手改——
                        // 预设是起点不是锁，不引入第二套配置模型。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "场景预设"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            Repeater {
                                model: [
                                    { label: "巡检", key: "inspect" },
                                    { label: "测绘", key: "survey" },
                                    { label: "演示", key: "demo" }
                                ]
                                delegate: ActionButton {
                                    text: modelData.label
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(60 * Theme.screenScale)
                                    baseColor: Theme.border
                                    pressedColor: Theme.surfacePressed
                                    Accessible.name: "应用" + modelData.label + "场景预设"
                                    onClicked: root.scenePresetRequested(modelData.key)
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "巡检 = 卫星底图 + 5 分钟曲线窗；测绘 = 路网底图 + 原始 A + 15 分钟窗；演示 = 深色 + 大字 + 完整动效。只改既有设置，应用后仍可手动调整。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // 减少动效（无障碍）：关闭入场/切换/抽屉/归位过渡，
                        // 告警呼吸、仪表平滑与颜色反馈保留（状态传达不可去）。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "减少动效"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ActionButton {
                                text: store && store.reduceMotion ? "已开启" : "已关闭"
                                checkable: true
                                checked: store ? store.reduceMotion : false
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(84 * Theme.screenScale)
                                baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                checkedColor: Theme.accentDeep
                                onToggled: store.reduceMotion = checked
                                Accessible.name: "减少动效"
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "开启后页面入场、页签切换、视频归位瞬时完成；告警呼吸、仪表平滑等状态提示仍保留。弱性能设备或对动效敏感时建议开启。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // 窗口分辨率档（2026-10-16）：写入 store.windowResolution
                        // 即落盘；main.qml 的 onWindowResolutionChanged 立即把
                        // 尺寸应用到窗口——与触摸模式/字号档同一条
                        // "改动即时生效 + 即时持久化"惯例（本页头注释第 3 条）。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "窗口分辨率"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            RowLayout {
                                spacing: Theme.spacePill
                                Repeater {
                                    model: [
                                        { label: "自适应", value: 0 },
                                        { label: "1280×720", value: 1 },
                                        { label: "1600×900", value: 2 },
                                        { label: "1920×1080", value: 3 },
                                        { label: "铺满", value: 4 }
                                    ]
                                    delegate: ActionButton {
                                        text: modelData.label
                                        implicitHeight: Math.round(28 * Theme.screenScale)
                                        font.pixelSize: Theme.fontBody
                                        Layout.preferredWidth: Math.round(88 * Theme.screenScale)
                                        checked: store ? store.windowResolution === modelData.value : false
                                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                        checkedColor: Theme.accentDeep
                                        onClicked: store.windowResolution = modelData.value
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "选择后窗口大小立即改变并记住（重启保持）。固定分辨率档会同时下调界面缩放避免组件溢出；「自适应/铺满」按屏幕分辨率自动缩放。屏幕小于所选分辨率时自动收缩，不会超出桌面。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // ---- 地图占屏比例（2026-11-05 布局可配）----
                        // 三档即时生效并持久化：main.qml 两列宽度直接读
                        // appSettings.mapWidthRatio，改这里即全局重排。
                        // 默认「对半」= 2026-10-15 机群改版的定稿行为不变。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "地图占比"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            RowLayout {
                                spacing: Theme.spacePill
                                Repeater {
                                    model: [
                                        { label: "对半", value: 0.5 },
                                        { label: "地图略大", value: 0.6 },
                                        { label: "地图优先", value: 0.66 }
                                    ]
                                    delegate: ActionButton {
                                        text: modelData.label
                                        implicitHeight: Math.round(28 * Theme.screenScale)
                                        font.pixelSize: Theme.fontBody
                                        Layout.preferredWidth: Math.round(88 * Theme.screenScale)
                                        // real 值比较留 0.001 容差，避免
                                        // QSettings 往返的浮点误差导致无选中态
                                        checked: store
                                                 ? Math.abs(store.mapWidthRatio - modelData.value) < 0.001
                                                 : false
                                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                        checkedColor: Theme.accentDeep
                                        onClicked: store.mapWidthRatio = modelData.value
                                    }
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "地图与右侧工作区的宽度分配。地图放大后右栏变窄，详情区四卡会自动回流成两列（需上下滚动才能看全）；宽屏建议「地图略大」以上。全屏与互换态各自独占，不受本项影响。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // ---- 详情页模块显示（P-distill 迁移模块的可见性偏好）----
                        // 关闭 = 模块不渲染（省 Canvas/图表开销），非仅视觉隐藏。
                        // 药丸即时生效并持久化；数据本体仍在详情页，这里只管
                        // "要不要显示"。机队列表开关已退役（2026-10-20）；EKF
                        // 矩阵开关随飞控核心卡迁入本页「飞控信息」而退役
                        //（2026-11-13：设置页是诊断场景，矩阵恒显示）。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "详情页模块"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale)
                                   Layout.alignment: Qt.AlignTop }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacePill
                                Flow {
                                    spacing: Theme.spacePill
                                    Repeater {
                                        model: [
                                            { label: "电池对比条", key: "showBatteryBars" }
                                        ]
                                        delegate: ActionButton {
                                            text: modelData.label
                                            checkable: true
                                            implicitHeight: Math.round(28 * Theme.screenScale)
                                            font.pixelSize: Theme.fontBody
                                            // Flow 非 Layout：Layout.* 附加属性无效，
                                            // 定宽用显式 width（药丸等宽对齐）
                                            width: Math.round(96 * Theme.screenScale)
                                            checked: store ? store[modelData.key] : true
                                            baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                            checkedColor: Theme.accentDeep
                                            onClicked: store[modelData.key] = checked
                                        }
                                    }
                                }
                                Text {
                                    text: "关闭的模块从详情页移除渲染（数据采集不受影响）；电池对比条还需 ≥2 块电池才会出现。"
                                    font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                                    wrapMode: Text.WordWrap
                                    Layout.fillWidth: true
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                    }

                    // ---- 低电告警阈值（2026-11-12 自「机群」分类迁入）----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "低电告警阈值"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }

                        Text {
                            text: "剩余电量低于该值时触发「电池剩余电量低」致命告警，"
                                  + "电池余量盘同步转红。飞控未上报剩余电量时不告警（没有数据不推结论）。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "阈值"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ThemeField {
                                Layout.preferredWidth: Math.round(100 * Theme.screenScale)
                                validator: IntValidator { bottom: 10; top: 40 }
                                font.family: Theme.fontFamilyMono
                                horizontalAlignment: TextInput.AlignHCenter
                                text: store ? store.fleetLowBatteryPct : 20
                                onEditingFinished: {
                                    if (!store) return
                                    var v = parseInt(text, 10)
                                    if (!(v >= 10 && v <= 40)) {
                                        // 仅在非法输入时还原为持久值；合法输入
                                        // 不回写控件（S-24：回写会摘掉与 store
                                        // 的绑定，外部改值后界面停在旧数字）
                                        text = store.fleetLowBatteryPct
                                        return
                                    }
                                    store.fleetLowBatteryPct = v
                                }
                            }
                            Text { text: "%（10~40）"; font.pixelSize: Theme.fontBody
                                   color: Theme.textSecondary }
                            Item { Layout.fillWidth: true }
                        }
                    }

                    // ---- 告警阈值（UX-PS-04）----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "告警阈值"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        Text {
                            text: "默认值与原有硬编码一致；越界输入不改写，飞控仍是最终权威。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "硬着陆下降率"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(120 * Theme.screenScale) }
                            ThemeField {
                                Layout.preferredWidth: Math.round(100 * Theme.screenScale)
                                validator: DoubleValidator { bottom: 0.5; top: 10.0; decimals: 1 }
                                font.family: Theme.fontFamilyMono
                                horizontalAlignment: TextInput.AlignHCenter
                                text: store ? store.alarmDescentRateMps : 2.0
                                onEditingFinished: {
                                    if (!store) return
                                    var v = parseFloat(text)
                                    if (!(v >= 0.5 && v <= 10.0)) {
                                        text = store.alarmDescentRateMps
                                        return
                                    }
                                    store.alarmDescentRateMps = v
                                }
                            }
                            Text { text: "m/s（0.5~10）"; font.pixelSize: Theme.fontBody
                                   color: Theme.textSecondary }
                            Item { Layout.fillWidth: true }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "低空判定高度"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(120 * Theme.screenScale) }
                            ThemeField {
                                Layout.preferredWidth: Math.round(100 * Theme.screenScale)
                                validator: IntValidator { bottom: 1; top: 100 }
                                font.family: Theme.fontFamilyMono
                                horizontalAlignment: TextInput.AlignHCenter
                                text: store ? store.alarmLowAltM : 15
                                onEditingFinished: {
                                    if (!store) return
                                    var v = parseInt(text, 10)
                                    if (!(v >= 1 && v <= 100)) {
                                        text = store.alarmLowAltM
                                        return
                                    }
                                    store.alarmLowAltM = v
                                }
                            }
                            Text { text: "m（1~100）"; font.pixelSize: Theme.fontBody
                                   color: Theme.textSecondary }
                            Item { Layout.fillWidth: true }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "Home 距离提醒"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(120 * Theme.screenScale) }
                            ThemeField {
                                Layout.preferredWidth: Math.round(100 * Theme.screenScale)
                                validator: IntValidator { bottom: 0; top: 5000 }
                                font.family: Theme.fontFamilyMono
                                horizontalAlignment: TextInput.AlignHCenter
                                text: store ? store.alarmHomeDistM : 0
                                onEditingFinished: {
                                    if (!store) return
                                    var v = parseInt(text, 10)
                                    if (!(v >= 0 && v <= 5000)) {
                                        text = store.alarmHomeDistM
                                        return
                                    }
                                    store.alarmHomeDistM = v
                                }
                            }
                            Text { text: "m（0 = 关闭）"; font.pixelSize: Theme.fontBody
                                   color: Theme.textSecondary }
                            Item { Layout.fillWidth: true }
                        }

                        // ---- 声音提示（UX-EM-04，默认仅致命）----
                        // 系统提示音（AlertSound/MessageBeep），不引入音频资源；
                        // 同一告警 30s 内最多响一次（main.qml noteAlarmSound）。
                        // "关闭"允许长期静默：夜间/隐蔽作业是真实场景。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "声音提示"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(120 * Theme.screenScale) }
                            RowLayout {
                                spacing: Theme.spacePill
                                Repeater {
                                    model: [
                                        { label: "关闭", value: 0 },
                                        { label: "仅致命", value: 1 },
                                        { label: "全部", value: 2 }
                                    ]
                                    delegate: ActionButton {
                                        text: modelData.label
                                        implicitHeight: Math.round(28 * Theme.screenScale)
                                        font.pixelSize: Theme.fontBody
                                        Layout.preferredWidth: Math.round(72 * Theme.screenScale)
                                        checked: store ? store.soundAlerts === modelData.value : false
                                        baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                        checkedColor: Theme.accentDeep
                                        onClicked: {
                                            if (store)
                                                store.soundAlerts = modelData.value
                                        }
                                    }
                                }
                            }
                            ActionButton {
                                text: "试听"
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontCaption
                                Layout.preferredWidth: Math.round(56 * Theme.screenScale)
                                baseColor: Theme.border
                                pressedColor: Theme.surfacePressed
                                enabled: !!previewAlertSound
                                onClicked: if (previewAlertSound) previewAlertSound()
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "致命告警双响、告诫单响；同一告警 30 秒内最多响一次。"
                                  + "伴飞端阶段播报不发声（步骤条已单独呈现）。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }

            // ================= 地图 =================
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: mapCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: mapCol
                    width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
                    spacing: Theme.spaceXL

                    // ---- 底图 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "底图"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "图源"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            // 三种源下拉（2026-11-16 用户决策）：完整组合有六种
                            // （源 × 图层），但本页只选瓦片后端；路网/卫星由地图
                            // 工具列「图层」按钮在当前源内切换——切源保持当前图层
                            ThemeComboBox {
                                id: mapSourceBox
                                model: ["高德", "Google", "Bing"]
                                currentIndex: root.mapSource.indexOf("google_") === 0 ? 1
                                            : root.mapSource.indexOf("bing_") === 0 ? 2
                                            : 0
                                Layout.preferredWidth: Math.round(140 * Theme.screenScale)
                                Accessible.name: "底图源"
                                onActivated: {
                                    var providers = ["gaode", "google", "bing"]
                                    var layer = root.mapSource.indexOf("_sat") > 0
                                                ? "sat" : "road"
                                    root.setMapSourceRequested(providers[currentIndex]
                                                               + "_" + layer)
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "启动时恢复上次使用的图源与图层。地图工具列「图层」按钮在当前图源的路网/卫星间切换（S 键已移除）。高德为 GCJ-02 瓦片（由投影边界自动换算）；Bing、Google 为 WGS84 瓦片，与飞控遥测同基准，航点无偏移。Bing 中国节点境内一般直连可用；Google 境内通常需代理网络。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // U10（2026-12-15）：离线覆盖范围必须写在选源的地方。
                        // TileDownloader 的瓦片地址硬编码高德，Google/Bing 只能
                        // 在线加载——此前界面对此零说明，切源后断网空白无从判断。
                        Text {
                            text: root.mapSource.indexOf("gaode_") === 0
                                  ? "离线包（瓦片预下载）只覆盖高德路网/卫星；Google、Bing 的瓦片只能在线加载。"
                                  : "当前图源不是高德：已下载的离线包只覆盖高德瓦片，断网时本图源仍会空白（可切回高德再看离线区域）。"
                            font.pixelSize: Theme.fontLabel
                            color: root.mapSource.indexOf("gaode_") === 0
                                   ? Theme.textSecondary : Theme.warning
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- 视野记忆 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "视野记忆"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "记住地图位置"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            // 用 checkable 药丸而非 CheckBox：CheckBox 的内部
                            // setChecked 会打破 checked 绑定（BND-2），而药丸的
                            // checked 绑定只读 store、点击只写 store——
                            // 显示态与持久态始终同源。文字同时明示当前态。
                            ActionButton {
                                text: store && store.rememberMapView ? "已开启" : "已关闭"
                                checkable: true
                                checked: store ? store.rememberMapView : true
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(84 * Theme.screenScale)
                                baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                checkedColor: Theme.accentDeep
                                onToggled: store.rememberMapView = checked
                                Accessible.name: "记住地图位置"
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "开启后启动时恢复上次的地图中心与缩放级别（操作中持续记忆，拖动/跟随/缩放都算）；关闭则每次启动回到默认视野（北京）。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "记住最后视图"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ActionButton {
                                text: store && store.rememberLastView ? "已开启" : "已关闭"
                                checkable: true
                                checked: store ? store.rememberLastView : true
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(84 * Theme.screenScale)
                                baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                checkedColor: Theme.accentDeep
                                onToggled: store.rememberLastView = checked
                                Accessible.name: "记住最后视图"
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "开启后重启恢复上次的布局互换（地图/视频左右）与详情页签；关闭则回到默认布局与「详情」页签。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- 缓存 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "瓦片缓存"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        // 路径可选中复制（行业标准）：报障/配置数传时操作员
                        // 直接取路径。Text 无 selectByMouse（那是 TextEdit 的
                        // 属性，5.12 加载即失败）——只读 TextEdit 承担
                        TextEdit {
                            text: "缓存目录：" + tileDownloader.cacheDirectory
                            readOnly: true
                            selectByMouse: true
                            font.pixelSize: Theme.fontLabel; font.family: Theme.fontFamilyMono
                            color: Theme.textSecondary
                            wrapMode: TextEdit.WrapAnywhere
                            Layout.fillWidth: true
                        }
                        Text {
                            text: "占用 " + root.cacheSizeMb + " MB（上限 "
                                  + root.cacheLimitMb + " MB，超出后最旧瓦片自动淘汰）"
                            font.pixelSize: Theme.fontBody; color: Theme.textPrimary
                            Layout.fillWidth: true
                        }
                        // 占用条：文字之外的图形通道，容量压力一眼可辨
                        //（≥75% 转警示色，与"最旧瓦片自动淘汰"的说明互为冗余）
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 4
                            radius: 2
                            color: Theme.border
                            // 占用条"出现/消失"本身传达状态变化：150ms 渐显渐隐
                            //（visible 跟随 opacity>0，淡完才折叠空间）
                            opacity: root.cacheSizeMb > 0 ? 1 : 0
                            visible: opacity > 0
                            Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                            Rectangle {
                                anchors { top: parent.top; left: parent.left; bottom: parent.bottom }
                                radius: 2
                                width: Math.min(parent.width,
                                                parent.width * root.cacheSizeMb / root.cacheLimitMb)
                                color: root.cacheSizeMb >= root.cacheLimitMb * 0.75
                                       ? Theme.warning : Theme.accent
                                Behavior on width {
                                    NumberAnimation { duration: 240; easing.type: Easing.OutCubic }
                                }
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            ActionButton {
                                text: "清空瓦片缓存"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(120 * Theme.screenScale)
                                enabled: !tileDownloader.downloading && root.cacheSizeMb > 0
                                baseColor: Theme.border; pressedColor: Theme.alarmBorder
                                onClicked: {
                                    tileDownloader.clearTileCache()
                                    root.refreshCacheSize()
                                }
                            }
                            ActionButton {
                                text: "离线包预下载…"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(130 * Theme.screenScale)
                                enabled: !tileDownloader.downloading
                                baseColor: Theme.border
                                onClicked: root.requestOfflinePack()
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "已浏览的瓦片自动落盘，断网后仍可浏览；离线包可把指定区域整层预下载。清空后所有区域需重新联网加载。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }

            // ================= 图传 =================
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: videoCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: videoCol
                    width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
                    spacing: Theme.spaceXL

                    Text {
                        // 页面级说明：协议格式与预设入口（两节共用）
                        text: "流地址支持三种协议：srt://主机:端口/路径（抗丢包，推荐无线链路）、"
                              + "rtsp://用户:密码@主机:端口/路径（端口缺省 554，传输模式选 tcp/udp），"
                              + "或 udp://@:端口（直收裸 UDP MPEG-TS，仿真推流用）。"
                              + "也可用环境变量 PLANMAP_VIDEO_URL 预配置。"
                        font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }

                    // ---- 设备根地址（2026-12-03 合并）----
                    // 视频 SRT/RTSP、视觉伴飞端 8765、延迟时钟共用同一 IP；
                    // 换 IP 只改这里，预设里的 {host} 自动展开。
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "设备接入"; font.pixelSize: Theme.fontHeading
                               font.bold: true; color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "设备地址"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ThemeField {
                                id: deviceHostInput
                                Layout.fillWidth: true
                                text: (store && store.deviceHost) ? store.deviceHost : ""
                                placeholderText: "192.168.1.20（树莓派 / 设备 IP）"
                                onEditingFinished: {
                                    if (!store) return
                                    store.deviceHost = text.trim()
                                }
                            }
                            Text {
                                text: ":8765"
                                font.pixelSize: Theme.fontBody
                                font.family: Theme.fontFamilyMono
                                color: Theme.textSecondary
                            }
                        }
                        Text {
                            text: "视频 SRT/RTSP、视觉伴飞端（8765）与图传延迟时钟共用此地址；"
                                  + "换 IP 只改这里。组播/仿真预设不受影响。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- 视频接入（主任务：填地址 → 连接）----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "视频接入"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "流地址"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ThemeField {
                                id: videoUrlInput
                                Layout.fillWidth: true
                                text: videoStream.sourceUrl !== ""
                                      ? videoStream.sourceUrl
                                      : (store ? store.videoLastUrl : "")
                                placeholderText: "srt://<主机IP>:8890/stream、rtsp://<主机IP>:8554/stream 或 udp://@:5000"
                            }
                            // 预设并入地址行（2026-12-03）：选中只填充地址，
                            // 连接仍手动点；{host} 展开为设备根地址
                            ThemeComboBox {
                                id: videoPresetBox
                                model: videoPresets.map(function(p) {
                                    return (p && p.name) ? p.name : ""
                                })
                                currentIndex: -1
                                displayText: (videoPresetBox.count === 0
                                              || videoPresetBox.currentIndex < 0)
                                             ? "预设" : videoPresetBox.currentText
                                Layout.preferredWidth: Math.round(120 * Theme.screenScale)
                                showItemDelete: true
                                showAddFooter: true
                                onActivated: {
                                    var p = videoPresets[index]
                                    if (!p) return
                                    var host = (store && store.deviceHost) ? store.deviceHost : ""
                                    videoUrlInput.text = VideoSource.expand(p.url, host)
                                    if (p.url && p.url.toLowerCase().indexOf("srt://") === 0)
                                        videoTransportBox.currentIndex = 2
                                    videoHint.text = ""
                                }
                                onItemDeleteRequested: {
                                    var idx = index
                                    if (idx < 0 || idx >= videoPresets.length) return
                                    if (!saveVideoPresets) return
                                    var list = []
                                    for (var i = 0; i < videoPresets.length; ++i) {
                                        if (i !== idx) list.push(videoPresets[i])
                                    }
                                    saveVideoPresets(list)
                                    videoPresetBox.currentIndex = -1
                                }
                                onAddRequested: {
                                    videoPresetNewNameField.text = ""
                                    videoPresetNewNameDialog.open()
                                }
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "传输模式"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ThemeComboBox {
                                id: videoTransportBox
                                model: ["tcp", "udp", "srt"]
                                Layout.preferredWidth: Math.round(110 * Theme.screenScale)
                                // tcp 穿 NAT 稳；udp 低延迟需双向可达；srt 抗丢包
                                // （无线链路差时选它）。srt:// 由地址前缀决定，下拉仅对 rtsp 生效
                            }
                            // 状态点：颜色之外的图形通道，与状态文字互为冗余
                            Rectangle {
                                Layout.alignment: Qt.AlignVCenter
                                width: 6; height: 6; radius: 3
                                color: videoStream.streaming ? Theme.success : Theme.textSecondary
                                // 状态点色变 150ms（与告警徽章同档）：连接
                                // 状态切换是本页最实质的状态变化
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }
                            Text {
                                text: videoStream.statusText
                                font.pixelSize: Theme.fontBody
                                color: videoStream.streaming ? Theme.success : Theme.textSecondary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                            ActionButton {
                                text: videoStream.streaming ? "断开" : "连接"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(88 * Theme.screenScale)
                                baseColor: videoStream.streaming ? Theme.dangerDeep : Theme.accentDeep
                                pressedColor: videoStream.streaming
                                              ? Theme.dangerDeepPressed : Theme.accent
                                onClicked: {
                                    if (videoStream.streaming) {
                                        videoStream.stop()
                                        return
                                    }
                                    // 校验与 {host} 展开统一走 VideoSource.js；
                                    // 旧组播地址先迁移，避免历史值继续连接退役端口
                                    var check = VideoSource.validate(
                                        VideoSource.migrateLegacy(videoUrlInput.text))
                                    if (!check.ok) {
                                        videoHint.text = check.error
                                        return
                                    }
                                    var host = (store && store.deviceHost) ? store.deviceHost : ""
                                    const url = VideoSource.expand(check.url, host)
                                    const lower = url.toLowerCase()
                                    videoHint.text = ""
                                    // transport 是 Q_PROPERTY(WRITE)：QML 只能赋值属性
                                    // 传输模式下拉仅对 rtsp:// 生效——srt:// 由地址前缀决定
                                    if (lower.indexOf("rtsp://") === 0)
                                        videoStream.transport = videoTransportBox.currentText
                                    // 与视频对话框共用同一组持久化键（单一真相）
                                    store.videoLastUrl = url
                                    store.videoLastTransport =
                                        lower.indexOf("srt://") === 0
                                            ? "srt" : videoTransportBox.currentText
                                    videoStream.start(url)
                                }
                            }
                        }
                        Text {
                            id: videoHint
                            text: ""
                            font.pixelSize: Theme.fontLabel; color: Theme.danger
                            // 错误提示淡入（impeccable animate 反馈层）：120ms
                            // 传达"新反馈出现"，避免生硬弹出；visible 跟随
                            // opacity>0，淡出走完才折叠空间。
                            opacity: text !== "" ? 1 : 0
                            visible: opacity > 0
                            Behavior on opacity { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- 视觉伴飞端（2026-11-29 集成到 UAVControl）----
                    // 视觉降落/返航入槽的状态与命令走 TCP 文本协议（8765）。
                    // 这里是唯一配置入口：仿真 127.0.0.1:8765；真机填
                    // <树莓派IP>:8765（电台网）。编辑完成即写 store，
                    // main.qml 的 onVisionEndpointChanged 立即重连（不重启）。
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "视觉伴飞端"; font.pixelSize: Theme.fontHeading
                               font.bold: true; color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "控制地址"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            Text {
                                // 2026-12-03 合并：控制地址 = 设备地址 + 固定 8765，
                                // 不再单独编辑（换 IP 只改上方「设备地址」）
                                text: (store && store.deviceHost
                                       ? store.deviceHost : "127.0.0.1") + ":8765"
                                font.pixelSize: Theme.fontBody
                                font.family: Theme.fontFamilyMono
                                color: Theme.textSecondary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                            // 状态点：颜色之外的图形通道，与状态文字互为冗余
                            Rectangle {
                                Layout.alignment: Qt.AlignVCenter
                                width: 6; height: 6; radius: 3
                                color: visionConnected ? Theme.success
                                                       : Theme.textSecondary
                            }
                            Text {
                                text: visionConnected ? "已连接" : "未连接"
                                font.pixelSize: Theme.fontBody
                                color: visionConnected ? Theme.success
                                                       : Theme.textSecondary
                            }
                        }
                        Text {
                            text: "控制地址随「设备地址」自动生成（固定 8765）。视觉降落/返航入槽的"
                                  + "阶段、用码与入槽结论在主界面「控制 → 飞行状态」显示，任务开关在"
                                  + "「控制操作」。图传地址另填（SRT/RTSP 各自独立）。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }

            // ================= 飞行数据回放 =================
            // tlog 原始报文流回放：按时间戳原样重放，让地面站重走遥测解算
            // 路径——看到的就是当时飞行时的真实数据（不经过舍入/抽样）。
            Flickable {
                id: flightFlickable
                clip: true
                contentWidth: width
                contentHeight: flightCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: flightCol
                    width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
                    spacing: Theme.spaceXL

                    // ---- 内嵌复盘播放器（2026-12-14）----
                    // 与独立 PlanMapPlayer.exe 共用 SessionPlayer 引擎：
                    // 视频 + 遥测 + 25 帧同步，地面站设置页内即可完整复盘。
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: sessionPlayer ? sessionPlayer.open : false
                        spacing: Theme.spaceSM

                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                text: "正在回放：" + (sessionPlayer ? sessionPlayer.sessionName : "")
                                font.pixelSize: Theme.fontEmphasis
                                font.bold: true
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                            ActionButton {
                                text: "关闭"
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                                baseColor: Theme.border
                                pressedColor: Theme.surfacePressed
                                onClicked: if (sessionPlayer) sessionPlayer.close()
                            }
                        }

                        // 视频画面（无视频时显示占位提示）
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.round(300 * Theme.screenScale)
                            color: "#0a0e13"
                            radius: Theme.radiusControl
                            border.width: 1
                            border.color: Theme.borderStrong

                            Image {
                                anchors.fill: parent
                                anchors.margins: 6
                                fillMode: Image.PreserveAspectFit
                                cache: false
                                source: (sessionPlayer && sessionPlayer.hasVideo
                                         && sessionPlayer.frameId > 0
                                         && sessionPlayer.hasFrame)
                                        ? ("image://session/" + sessionPlayer.frameId) : ""
                            }
                            Text {
                                anchors.centerIn: parent
                                visible: sessionPlayer && !sessionPlayer.hasVideo
                                text: "本次飞行没有视频，仅回放数据"
                                color: Theme.textSecondary
                                font.pixelSize: Theme.fontBody
                            }
                            Text {
                                anchors.centerIn: parent
                                visible: sessionPlayer && sessionPlayer.open
                                         && sessionPlayer.hasVideo
                                         && sessionPlayer.videoEnded
                                text: "视频已结束（数据继续回放）"
                                color: Theme.textSecondary
                                font.pixelSize: Theme.fontBody
                            }
                            // 状态条：打开失败/播放结束等提示（不再藏在页面底部）
                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                height: sessStatus.implicitHeight + 12
                                color: "#cc000000"
                                visible: sessionPlayer && sessionPlayer.statusText !== ""
                                Text {
                                    id: sessStatus
                                    anchors.fill: parent
                                    anchors.margins: 6
                                    text: sessionPlayer ? sessionPlayer.statusText : ""
                                    color: "#e8eef6"
                                    font.pixelSize: Theme.fontCaption
                                    elide: Text.ElideRight
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }
                        }

                        // 遥测面板：12 项，index 驱动绑定（属性一变即刷新）
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.round(104 * Theme.screenScale)
                            color: Theme.surface
                            radius: Theme.radiusControl
                            border.width: 1
                            border.color: Theme.borderStrong

                            GridLayout {
                                anchors.fill: parent
                                anchors.margins: Theme.spaceMD
                                columns: 6
                                columnSpacing: Theme.spaceSM
                                rowSpacing: 6

                                Repeater {
                                    model: 12
                                    delegate: Column {
                                        property var veh: sessionPlayer ? sessionPlayer.currentVehicle : null
                                        Layout.fillWidth: true
                                        spacing: 0
                                        Text {
                                            text: ["飞行模式", "解锁", "滚转", "俯仰", "偏航", "航向",
                                                   "高度", "地速", "纬度", "经度", "系统号", "帧率"][index]
                                            font.pixelSize: Theme.fontCaption
                                            color: Theme.textSecondary
                                        }
                                        Text {
                                            font.pixelSize: Theme.fontBody
                                            font.bold: true
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                            text: {
                                                if (index === 11)
                                                    return Math.round(sessionPlayer.fps) + " fps"
                                                // 真实状态优先：无数据/超时断档显示“—”，
                                                // 不把默认 0 值或旧读数伪装成真实遥测
                                                if (!veh
                                                        || (sessionPlayer
                                                            && sessionPlayer.dataStale))
                                                    return "—"
                                                switch (index) {
                                                case 0: return veh.heartbeatValid ? veh.flightMode : "—"
                                                case 1: return veh.heartbeatValid
                                                               ? (veh.armed ? "已解锁" : "未解锁") : "—"
                                                case 2: return veh.attitudeValid
                                                               ? Number(veh.roll).toFixed(1) + "°" : "—"
                                                case 3: return veh.attitudeValid
                                                               ? Number(veh.pitch).toFixed(1) + "°" : "—"
                                                case 4: return veh.attitudeValid
                                                               ? Number(veh.yaw).toFixed(1) + "°" : "—"
                                                case 5: return veh.navigationValid
                                                               ? Number(veh.heading).toFixed(0) + "°" : "—"
                                                case 6: return veh.navigationValid
                                                               ? Number(veh.altitude).toFixed(1) + " m" : "—"
                                                case 7: return veh.navigationValid
                                                               ? Number(veh.groundSpeed).toFixed(1) + " m/s" : "—"
                                                case 8: return veh.positionValid
                                                               ? Number(veh.lat).toFixed(6) : "—"
                                                case 9: return veh.positionValid
                                                               ? Number(veh.lon).toFixed(6) : "—"
                                                case 10: return String(veh.sysid)
                                                default: return "—"
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // 播放头 + 进度
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM

                            ActionButton {
                                text: sessionPlayer && sessionPlayer.playing ? "暂停" : "播放"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                                baseColor: Theme.accentDeep
                                enabled: Boolean(sessionPlayer && sessionPlayer.open)
                                onClicked: if (sessionPlayer) sessionPlayer.togglePlayPause()
                            }

                            Text {
                                text: fmtMs(sessionPlayer ? sessionPlayer.positionMs : 0)
                                font.pixelSize: Theme.fontCaption
                                font.family: Theme.fontFamilyMono
                                color: Theme.textPrimary
                            }

                            Slider {
                                id: sessSlider
                                Layout.fillWidth: true
                                from: 0
                                to: sessionPlayer && sessionPlayer.durationMs > 0
                                    ? sessionPlayer.durationMs : 1
                                value: 0
                                enabled: Boolean(sessionPlayer && sessionPlayer.open)
                                Connections {
                                    target: sessionPlayer
                                    onPositionChanged: {
                                        if (!sessSlider.pressed && sessionPlayer)
                                            sessSlider.value = sessionPlayer.positionMs
                                    }
                                }
                                onMoved: if (!pressed && sessionPlayer)
                                             sessionPlayer.seekMs(value)
                                onPressedChanged: if (!pressed && sessionPlayer)
                                                      sessionPlayer.seekMs(value)
                            }

                            Text {
                                text: fmtMs(sessionPlayer ? sessionPlayer.durationMs : 0)
                                font.pixelSize: Theme.fontCaption
                                font.family: Theme.fontFamilyMono
                                color: Theme.textSecondary
                            }
                        }

                        // 帧率（老师要求的一秒 25 帧）+ 倍速
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM

                            Text {
                                text: "帧率"
                                font.pixelSize: Theme.fontBody
                                color: Theme.textPrimary
                            }
                            Repeater {
                                model: [15, 25, 30]
                                delegate: ActionButton {
                                    text: modelData + " fps"
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                                    baseColor: sessionPlayer
                                               && Math.abs(sessionPlayer.fps - modelData) < 0.5
                                               ? Theme.accent : Theme.border
                                    pressedColor: sessionPlayer
                                                  && Math.abs(sessionPlayer.fps - modelData) < 0.5
                                                  ? Theme.accentBright : Theme.surfacePressed
                                    onClicked: if (sessionPlayer) sessionPlayer.fps = modelData
                                }
                            }
                            Item { Layout.preferredWidth: Theme.spaceMD }
                            Text {
                                text: "倍速"
                                font.pixelSize: Theme.fontBody
                                color: Theme.textPrimary
                            }
                            Repeater {
                                model: [0.5, 1.0, 2.0, 4.0]
                                delegate: ActionButton {
                                    text: modelData + "x"
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(56 * Theme.screenScale)
                                    baseColor: sessionPlayer
                                               && Math.abs(sessionPlayer.speed - modelData) < 0.01
                                               ? Theme.accent : Theme.border
                                    pressedColor: sessionPlayer
                                                  && Math.abs(sessionPlayer.speed - modelData) < 0.01
                                                  ? Theme.accentBright : Theme.surfacePressed
                                    onClicked: if (sessionPlayer) sessionPlayer.speed = modelData
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                    }


                    // ---- 记录存储 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text {
                            text: "飞行数据存储"
                            font.pixelSize: Theme.fontHeading; font.bold: true
                            color: Theme.textPrimary
                        }
                        TextEdit {
                            text: "目录：" + (flightsRootText !== ""
                                               ? flightsRootText : "—")
                            readOnly: true
                            selectByMouse: true
                            font.pixelSize: Theme.fontLabel
                            font.family: Theme.fontFamilyMono
                            color: Theme.textSecondary
                            wrapMode: TextEdit.WrapAnywhere
                            Layout.fillWidth: true
                        }
                        Text {
                            text: "共 " + flightModel.count + " 段 · 预算 "
                                  + (flightRecorder ? flightRecorder.budgetMb : 1024)
                                  + " MB（每次起录前自动清理最旧记录）"
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            ActionButton {
                                text: "打开目录"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(96 * Theme.screenScale)
                                baseColor: Theme.border
                                pressedColor: Theme.surfacePressed
                                enabled: flightsRootText !== ""
                                onClicked: if (flightsRootText !== "")
                                    Qt.openUrlExternally(
                                        encodeURI("file:///" + flightsRootText))
                            }
                            ActionButton {
                                text: flightRecorder && flightRecorder.paused
                                      ? "继续录制" : "暂停录制"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(96 * Theme.screenScale)
                                baseColor: flightRecorder && flightRecorder.paused
                                           ? Theme.accentDeep : Theme.border
                                pressedColor: flightRecorder && flightRecorder.paused
                                              ? Theme.accentDeepPressed : Theme.surfacePressed
                                enabled: Boolean(flightRecorder
                                                 && flightRecorder.recording)
                                onClicked: if (flightRecorder) flightRecorder.togglePause()
                            }
                            ActionButton {
                                text: "按预算清理"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(110 * Theme.screenScale)
                                baseColor: Theme.cautionDeep
                                pressedColor: Theme.cautionDeepPressed
                                enabled: Boolean(flightRecorder)
                                onClicked: {
                                    if (!flightRecorder) return
                                    var n = flightRecorder.pruneFlights(
                                        flightRecorder.budgetMb * 1024 * 1024)
                                    flightCleanupNotice = n > 0
                                        ? "已清理 " + n + " 个旧记录"
                                        : "未超出预算，无需清理"
                                    refreshFlights()
                                }
                            }
                            Text {
                                visible: flightCleanupNotice !== ""
                                text: flightCleanupNotice
                                font.pixelSize: Theme.fontBody
                                color: Theme.textSecondary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }
                    }

                    // ---- 记录文件列表 ----
                    ColumnLayout {
                        id: flightListSection
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text {
                            text: "飞行记录"
                            font.pixelSize: Theme.fontHeading; font.bold: true
                            color: Theme.textPrimary
                            Layout.fillWidth: true
                        }
                        Text {
                            text: "连接飞控即自动记录（标准 tlog），断链后 5 秒自动封口。"
                                  + "回放按原始报文与时间戳重走遥测解算，"
                                  + "导出后可用 Mission Planner / QGC 交叉验证。"
                            font.pixelSize: Theme.fontLabel
                            color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        Text {
                            visible: flightSyncNotice !== ""
                            text: flightSyncNotice
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                        }
                        Text {
                            visible: flightModel.count === 0
                            text: "暂无飞行记录 —— 连接飞控后自动开始记录"
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                        }

                        Repeater {
                            model: flightModel
                            delegate: RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spaceSM

                                ColumnLayout {
                                    spacing: 0
                                    Layout.fillWidth: true
                                    Text {
                                        text: model.name
                                        font.pixelSize: Theme.fontBody
                                        font.family: Theme.fontFamilyMono
                                        color: Theme.textPrimary
                                        elide: Text.ElideMiddle
                                        Layout.fillWidth: true
                                    }
                                    Text {
                                        text: model.sizeText + " · " + model.modifiedText
                                              + (model.recording
                                                 ? " · 录制中"
                                                 : (model.hasVideo ? " · 含视频" : " · 仅数据"))
                                        font.pixelSize: Theme.fontCaption
                                        color: model.recording ? Theme.warning
                                                               : Theme.textSecondary
                                    }
                                }
                                ActionButton {
                                    text: "播放器"
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(72 * Theme.screenScale)
                                    baseColor: Theme.accentDeep
                                    pressedColor: Theme.accentDeepPressed
                                    enabled: Boolean(flightRecorder) && !model.recording
                                    onClicked: {
                                        if (!flightRecorder) return
                                        // 2026-12-14：数据+视频的完整回放交给独立
                                        // 播放器（同一会话、25 帧同步），地面站不再
                                        // 内嵌一套重复的播放界面。
                                        if (flightRecorder.openInPlayer(model.name))
                                            showFlightNotice("已在独立播放器中打开：" + model.name)
                                        else
                                            showFlightNotice("无法打开：未找到 PlanMapPlayer.exe 或该记录不可用")
                                    }
                                }
                                ActionButton {
                                    text: "回放"
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                                    baseColor: Theme.border
                                    pressedColor: Theme.surfacePressed
                                    enabled: Boolean(sessionPlayer) && !model.recording
                                    onClicked: {
                                        // 2026-12-14：地面站内直接用内嵌播放器打开
                                        // （视频 + 遥测 + 25 帧），与独立程序一致。
                                        if (!sessionPlayer) return
                                        if (sessionPlayer.openSession(model.name)) {
                                            flightSyncNotice = ""
                                            // 内嵌播放器在列表上方：自动滚回顶部，
                                            // 避免点击后看不到播放器误以为无反应
                                            flightFlickable.contentY = 0
                                        } else {
                                            showFlightNotice("回放失败："
                                                    + (sessionPlayer.statusText !== ""
                                                       ? sessionPlayer.statusText
                                                       : model.name))
                                        }
                                    }
                                }
                                ActionButton {
                                    text: "导出"
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                                    baseColor: Theme.border
                                    pressedColor: Theme.surfacePressed
                                    enabled: !model.recording
                                    onClicked: {
                                        if (!flightRecorder) return
                                        var dst = flightRecorder.exportFlight(model.name)
                                        flightCleanupNotice = dst !== ""
                                            ? "已导出：" + dst : "导出失败"
                                        refreshFlights()
                                    }
                                }
                                ActionButton {
                                    text: "删除"
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                                    baseColor: Theme.dangerDeep
                                    pressedColor: Theme.dangerDeepPressed
                                    enabled: !model.recording
                                    onClicked: {
                                        if (!flightRecorder) return
                                        if (flightRecorder.removeFlight(model.name)) {
                                            // 正在回放该会话：关闭内嵌播放器（实际回放走
                                            // sessionPlayer，原先只查 replayEngine 会漏）
                                            if (sessionPlayer && sessionPlayer.open
                                                    && sessionPlayer.sessionName === model.name)
                                                sessionPlayer.close()
                                            if (replayEngine
                                                    && replayEngine.open
                                                    && replayEngine.fileName === model.name)
                                                replayEngine.close()
                                            flightSyncNotice = ""
                                            refreshFlights()
                                        } else {
                                            showFlightNotice("删除失败：该记录可能正在录制或文件被占用")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ---- 录像存储（2026-12-15 恢复）----
                    // f8f7264 引入飞行数据回放时整体删除了「视频回放」分类，
                    // 连带丢失录像文件管理（目录/预算/清理/删除/撤销）——
                    // 回放已交 SessionPlayer，这里只保留文件与容量运维。
                    ColumnLayout {
                        id: recordingSection
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text {
                            text: "录像存储"
                            font.pixelSize: Theme.fontHeading; font.bold: true
                            color: Theme.textPrimary
                            Layout.fillWidth: true
                        }
                        Text {
                            Layout.fillWidth: true
                            text: "目录：" + (recordingsRootText !== ""
                                             ? recordingsRootText : "—")
                                  + " · 已用 " + recordingsTotalMb.toFixed(1) + " MB"
                            font.pixelSize: Theme.fontLabel
                            color: Theme.textSecondary
                            elide: Text.ElideMiddle
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text {
                                text: "容量预算"
                                font.pixelSize: Theme.fontBody
                                color: Theme.textPrimary
                                Layout.preferredWidth: Math.round(90 * Theme.screenScale)
                            }
                            ThemeField {
                                Layout.preferredWidth: Math.round(100 * Theme.screenScale)
                                validator: IntValidator { bottom: 256; top: 8192 }
                                font.family: Theme.fontFamilyMono
                                horizontalAlignment: TextInput.AlignHCenter
                                text: store ? store.videoRecordBudgetMb : 2048
                                onEditingFinished: {
                                    if (!store) return
                                    var v = parseInt(text, 10)
                                    if (!(v >= 256 && v <= 8192)) {
                                        text = store.videoRecordBudgetMb
                                        return
                                    }
                                    store.videoRecordBudgetMb = v
                                }
                            }
                            Text {
                                text: "MB（256~8192）：每次起录前自动清理最旧录像"
                                font.pixelSize: Theme.fontBody
                                color: Theme.textSecondary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            ActionButton {
                                text: "打开目录"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(96 * Theme.screenScale)
                                baseColor: Theme.border
                                pressedColor: Theme.surfacePressed
                                enabled: recordingsRootText !== ""
                                onClicked: if (recordingsRootText !== "")
                                    Qt.openUrlExternally(
                                        encodeURI("file:///" + recordingsRootText))
                            }
                            ActionButton {
                                text: "按预算清理旧录像"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(140 * Theme.screenScale)
                                baseColor: Theme.cautionDeep
                                pressedColor: Theme.cautionDeepPressed
                                enabled: Boolean(recorder)
                                onClicked: {
                                    if (!recorder || !store) return
                                    var n = recorder.pruneRecordings(
                                        store.videoRecordBudgetMb * 1024 * 1024)
                                    recordCleanupNotice = n > 0
                                        ? "已清理 " + n + " 个旧录像"
                                        : "未超出预算，无需清理"
                                    refreshRecordings()
                                }
                            }
                            Text {
                                visible: recordCleanupNotice !== ""
                                text: recordCleanupNotice
                                font.pixelSize: Theme.fontBody
                                color: Theme.textSecondary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }

                        // UX-ER-07：删除撤销（回收站保留 7 天，惰性清理）
                        RowLayout {
                            Layout.fillWidth: true
                            visible: lastDeletedRecording !== ""
                            spacing: Theme.spaceSM
                            Text {
                                text: "已删除 " + lastDeletedRecording
                                font.pixelSize: Theme.fontBody
                                color: Theme.textSecondary
                                Layout.fillWidth: true
                                elide: Text.ElideMiddle
                            }
                            ActionButton {
                                text: "撤销删除"
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(88 * Theme.screenScale)
                                baseColor: Theme.border
                                pressedColor: Theme.surfacePressed
                                enabled: Boolean(recorder)
                                onClicked: {
                                    if (!recorder) return
                                    if (recorder.restoreRecording(lastDeletedRecording)) {
                                        lastDeletedRecording = ""
                                        refreshRecordings()
                                    }
                                }
                            }
                        }

                        Text {
                            visible: recordingModel.count === 0
                            text: "暂无录像 —— 连接图传后点视频区右上「录制」开始"
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                            Layout.fillWidth: true
                        }

                        Repeater {
                            model: recordingModel
                            delegate: RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spaceSM
                                ColumnLayout {
                                    spacing: 0
                                    Layout.fillWidth: true
                                    Text {
                                        text: model.name
                                        font.pixelSize: Theme.fontBody
                                        font.family: Theme.fontFamilyMono
                                        color: Theme.textPrimary
                                        elide: Text.ElideMiddle
                                        Layout.fillWidth: true
                                    }
                                    Text {
                                        text: model.sizeText + " · " + model.modifiedText
                                        font.pixelSize: Theme.fontCaption
                                        color: Theme.textSecondary
                                    }
                                }
                                ActionButton {
                                    text: "删除"
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(64 * Theme.screenScale)
                                    baseColor: Theme.dangerDeep
                                    pressedColor: Theme.dangerDeepPressed
                                    enabled: Boolean(recorder)
                                    onClicked: {
                                        if (!recorder) return
                                        if (recorder.removeRecording(model.name)) {
                                            lastDeletedRecording = model.name
                                            refreshRecordings()
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }

            // ================= 数传链路 =================
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: linkCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: linkCol
                    width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
                    spacing: Theme.spaceXL

                    ColumnLayout {
                        id: linkSection

                        // 串口下拉数据源（availableSerialPorts 快照）与
                        // 波特率档（数传电台常见档，默认 57600 = SiK 系惯例）
                        property var serialPortList: []
                        property var baudRates: [9600, 19200, 38400, 57600,
                                                115200, 230400, 460800, 921600]
                        // 用户挂起选择（下拉已选但未点"连接"）。重枚举同步
                        // 以它为基准——popup 每次打开都会重枚举，若一律按
                        // store 恢复会把未应用的挂起选择抹掉（选完再点开
                        // 下拉核对即丢失，2026-10-23 审查 D-2）
                        property string pendingSerialName: ""
                        // 链路卡数据源（2026-10-26 路线 B 多链路）：linksSnapshot
                        // 拷贝 + 指纹 diff 守卫（_lastLinkKey），内容不变
                        // 不重建 model，防 Repeater 整列重置闪烁
                        property var linkRows: []
                        property string _lastLinkKey: ""
                        // 脏标记：onLinkStatesChanged 置位，1s 节流 Timer 消费
                        //（context property 信号不能直接驱动属性绑定）
                        property bool linkStatesDirty: false

                        // 链路卡重建：构建快照指纹，变化才赋 model。
                        // 触发源 = onLinkStatesChanged 置脏 + Timer 节流
                        function refreshLinkCards() {
                            var snap = linkManager.linksSnapshot()
                            var key = ""
                            for (var i = 0; i < snap.length; ++i) {
                                var l = snap[i]
                                key += l.id + "|" + l.state + "|" + l.primary
                                     + "|" + l.peerText
                                     + "|" + Number(l.packetsReceived)
                                     + "|" + Number(l.packetsDropped) + ";"
                            }
                            if (key !== _lastLinkKey) {
                                _lastLinkKey = key
                                linkRows = snap
                            }
                        }
                        // 串口枚举经 LinkManager 的静态枚举（不依赖主链路），
                        // 主链路缺失时也能列出端口。
                        function refreshSerialPorts() {
                            serialPortList = linkManager.availableSerialPorts()
                            syncSerialSelection()
                        }
                        // 同步下拉选中项：挂起选择优先，其次 store 上次端口
                        //（都找不到保持 -1 空态引导——挂起端口被拔出时同样
                        // 回落，真实状态优先）
                        function syncSerialSelection() {
                            var want = pendingSerialName !== ""
                                       ? pendingSerialName
                                       : store.mavlinkSerialName
                            var idx = -1
                            for (var i = 0; i < serialPortList.length; ++i) {
                                if (serialPortList[i].name === want) {
                                    idx = i
                                    break
                                }
                            }
                            serialNameBox.currentIndex = idx
                        }
                        Component.onCompleted: {
                            refreshSerialPorts()
                            refreshLinkCards()   // 初始建卡（此后走信号置脏 + Timer）
                        }

                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "数传链路（MAVLink）"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        // ---- 链路卡列表（2026-10-26 路线 B 多链路）----
                        // 每条活动链路一卡：传输类型 + 名称 + 状态点 + 对端 +
                        // 收/丢包计数；主链路标"主"且不可断开
                        Repeater {
                            model: linkSection.linkRows
                            delegate: Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: linkCardCol.implicitHeight
                                                + Theme.spaceMD * 2
                                radius: Theme.radiusCard
                                color: Theme.surface
                                border.width: 1
                                border.color: modelData.primary
                                              ? Theme.borderStrong : Theme.border

                                ColumnLayout {
                                    id: linkCardCol
                                    x: Theme.spaceMD; y: Theme.spaceMD
                                    width: parent.width - Theme.spaceMD * 2
                                    spacing: Theme.spaceXS

                                    RowLayout {
                                        width: parent.width
                                        spacing: Theme.spaceSM
                                        // 状态点：颜色 + 文字双通道（不只靠颜色表意）
                                        Rectangle {
                                            Layout.alignment: Qt.AlignVCenter
                                            width: 6; height: 6; radius: 3
                                            color: linkStateColor(modelData.state)
                                            Behavior on color { ColorAnimation { duration: 150 } }
                                        }
                                        // 传输类型：UDP / 串口（标识类数据走等宽字）
                                        Text {
                                            text: modelData.transport === "udp" ? "UDP" : "串口"
                                            font.pixelSize: Theme.fontLabel
                                            font.family: Theme.fontFamilyMono
                                            color: Theme.textSecondary
                                        }
                                        // 链路名：去掉 "udp:"/"serial:" 前缀
                                        Text {
                                            text: String(modelData.id).indexOf(":") >= 0
                                                  ? String(modelData.id).slice(
                                                        String(modelData.id).indexOf(":") + 1)
                                                  : String(modelData.id)
                                            font.pixelSize: Theme.fontBody
                                            font.family: Theme.fontFamilyMono
                                            color: Theme.textPrimary
                                            elide: Text.ElideRight
                                            Layout.maximumWidth: Math.round(160 * Theme.screenScale)
                                        }
                                        // 主链路徽标（primary 永不移除，兜底链路）
                                        Rectangle {
                                            visible: modelData.primary
                                            implicitWidth: primaryText.implicitWidth + Theme.spaceSM
                                            implicitHeight: Math.round(16 * Theme.screenScale)
                                            radius: Theme.radiusChip
                                            color: Theme.accentDeep
                                            Text {
                                                id: primaryText
                                                anchors.centerIn: parent
                                                text: "主"
                                                font.pixelSize: Theme.fontLabel
                                                color: Theme.overlayForeground
                                            }
                                        }
                                        Item { Layout.fillWidth: true }
                                        Text {
                                            text: linkStateText(modelData.state)
                                            font.pixelSize: Theme.fontBody
                                            color: modelData.state === 2 ? Theme.success
                                                 : modelData.state === 3 ? Theme.danger
                                                 : Theme.textPrimary
                                        }
                                        // 断开：主链路不显示
                                        ActionButton {
                                            visible: !modelData.primary
                                            text: "断开"
                                            implicitHeight: Math.round(26 * Theme.screenScale)
                                            font.pixelSize: Theme.fontLabel
                                            onClicked: {
                                                linkManager.removeLink(modelData.id)
                                                linkSection.refreshLinkCards()
                                            }
                                        }
                                    }
                                    Text {
                                        // 对端：链路上报了有效 peerText 才展示（"—"为无效占位）
                                        visible: modelData.peerText !== ""
                                                 && modelData.peerText !== "—"
                                        text: "对端 " + modelData.peerText
                                        font.pixelSize: Theme.fontLabel
                                        font.family: Theme.fontFamilyMono
                                        color: Theme.textSecondary
                                    }
                                    Text {
                                        text: "收包 " + Number(modelData.packetsReceived)
                                              + " · 丢包 " + Number(modelData.packetsDropped)
                                        font.pixelSize: Theme.fontLabel
                                        font.family: Theme.fontFamilyMono
                                        color: Theme.textSecondary
                                    }
                                }
                            }
                        }
                        // 自动识别开关（QGC autoconnect 惯例）：UDP 未连上
                        // 心跳时后台试探 USB 串口（排除蓝牙/被占用口，
                        // 115200→57600 轮换），收到有效 MAVLink 帧即自动建链。
                        // BND-2 惯例：checked 只读绑定 store，onToggled 写
                        // store + 运行态（C++ 探测状态机即时启停）
                        ThemeCheckBox {
                            text: "自动识别 USB 飞控（插入即连接）"
                            checked: store.mavlinkAutoConnect
                            onToggled: {
                                store.mavlinkAutoConnect = checked
                                linkManager.autoConnectEnabled = checked
                            }
                        }
                        // ---- 来源白名单（2026-10-29 评审【中】项）----
                        // 未配 MAVLINK_PEER 时，任何同网段主机发心跳都能成为
                        // 指令目标；白名单把"谁有资格建链"收敛到显式信任集。
                        // 空表 = 自动学习（SITL 对接便利）；MAVLINK_PEER 环
                        // 境变量是更严的单源锁定，同时存在时以锁定为准。
                        // C++ setUdpSourceWhitelist 归一校验（无效项忽略），
                        // 返回有效集——回显与持久化都存"有效集"。
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Component.onCompleted: {
                                whitelistInput.text =
                                    readWhitelist().join(", ")
                            }

                            Text { text: "来源白名单"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ThemeField {
                                id: whitelistInput
                                Layout.fillWidth: true
                                placeholderText: "如 192.168.1.20，逗号分隔，留空不限制"
                                font.family: Theme.fontFamilyMono
                            }
                            ActionButton {
                                text: "应用"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(72 * Theme.screenScale)
                                baseColor: Theme.accentDeep; pressedColor: Theme.accent
                                onClicked: {
                                    var tokens = whitelistInput.text.split(/[,;\s]+/)
                                        .filter(function(t) { return t !== "" })
                                    var accepted =
                                        linkManager.setUdpSourceWhitelist(tokens)
                                    writeWhitelist(accepted)
                                    whitelistInput.text = accepted.join(", ")
                                    var ignored = tokens.length - accepted.length
                                    whitelistHint.text =
                                        accepted.length === 0
                                        ? "已清空：自动学习模式（任意来源可建立链路）"
                                        : "已应用 " + accepted.length + " 项：仅这些来源可建立链路"
                                          + (ignored > 0
                                             ? "（忽略 " + ignored + " 项无效地址）" : "")
                                }
                            }
                        }
                        Text {
                            id: whitelistHint
                            text: ""
                            font.pixelSize: Theme.fontLabel
                            color: Theme.textSecondary
                            opacity: text !== "" ? 1 : 0
                            visible: opacity > 0
                            Behavior on opacity { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        // ---- 串口链路：端口 + 波特率（数传电台/机载电脑直连）----
                        // 2026-10-26 路线 B 多链路：串口与 UDP 并存建链不替换，
                        // 断开走链路卡「断开」；未编译串口支持时整档隐藏
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            visible: linkManager.serialAvailable

                            Text { text: "串口端口"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ThemeComboBox {
                                id: serialNameBox
                                model: linkSection.serialPortList.map(function(p) {
                                    return p && p.name ? p.name : ""
                                })
                                // 空态引导：没有可用串口时显示占位文案
                                displayText: count === 0
                                             ? "未检测到串口"
                                             : (currentIndex < 0
                                                ? "请选择串口"
                                                : currentText)
                                currentIndex: -1
                                // 记录挂起选择（5.12 信号处理无参数注入，
                                // 激活时 currentIndex 已更新为新选项）
                                onActivated: {
                                    linkSection.pendingSerialName =
                                        (linkSection.serialPortList[currentIndex]
                                         || {}).name || ""
                                }
                                Layout.preferredWidth: Math.round(150 * Theme.screenScale)
                                // 下拉打开前重枚举（最强刷新保险）：串口
                                // 枚举 ~10ms 同步成本，设置页低频操作可接受
                                popup.onAboutToShow: linkSection.refreshSerialPorts()
                            }
                            // 与"串口端口"标签同宽对齐（表单行多标签时的
                            // 行业惯例：列对齐扫视）
                            Text { text: "波特率"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            ThemeComboBox {
                                id: baudBox
                                model: linkSection.baudRates.map(function(b) {
                                    return String(b)
                                })
                                // 恢复上次使用的波特率（未知值回 57600 档）
                                currentIndex: {
                                    var idx = linkSection.baudRates.indexOf(store.mavlinkBaud)
                                    return idx >= 0 ? idx : 3
                                }
                                Layout.preferredWidth: Math.round(110 * Theme.screenScale)
                            }
                            ActionButton {
                                text: "连接"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(72 * Theme.screenScale)
                                baseColor: Theme.accentDeep; pressedColor: Theme.accent
                                onClicked: {
                                    var p = linkSection.serialPortList[serialNameBox.currentIndex]
                                    var name = p && p.name ? p.name : ""
                                    var baud = parseInt(baudBox.currentText, 10)
                                    if (name === "" || !(baud > 0)) {
                                        portHint.text = "请选择串口端口"
                                        return
                                    }
                                    // 并存建链（路线 B）：不替换 UDP；已存在同
                                    // 端口串口链路则由 C++ 侧先移除再建
                                    if (linkManager.startSerialLink(name, baud)) {
                                        store.mavlinkTransport = "serial"
                                        store.mavlinkSerialName = name
                                        store.mavlinkBaud = baud
                                        // 已生效：清挂起，回落 store 基准
                                        linkSection.pendingSerialName = ""
                                        portHint.text = ""
                                    } else {
                                        portHint.text = "串口打开失败（可能被占用或已拔出）"
                                    }
                                    linkSection.refreshLinkCards()
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        // 链路卡刷新接线（2026-10-26 路线 B 多链路）：状态/
                        // 统计/对端变化先置脏，1s 节流 Timer 统一重建（遥测
                        // 高频期避免每包重建整列）；页隐藏时 Timer 停转
                        Connections {
                            target: linkManager
                            onLinkStatesChanged: linkSection.linkStatesDirty = true
                        }
                        Timer {
                            id: linkCardTimer
                            interval: 1000
                            repeat: true
                            running: root.visible
                            onTriggered: {
                                if (!linkSection.linkStatesDirty) return
                                linkSection.linkStatesDirty = false
                                linkSection.refreshLinkCards()
                            }
                        }
                        Text {
                            id: portHint
                            text: ""
                            font.pixelSize: Theme.fontLabel; color: Theme.danger
                            // 与 videoHint 同一反馈层惯例：120ms 淡入淡出
                            opacity: text !== "" ? 1 : 0
                            visible: opacity > 0
                            Behavior on opacity { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        Text {
                            text: "UDP：飞控/数传把心跳发往本机端口即建立链路（常规端口 14550），主链路常驻。串口：数传电台/机载电脑直连，固定 8N1 无流控，与 UDP 并存。来源白名单：限定哪些主机有资格与本站建立 UDP 链路（多来源/中继场景填多个，逗号分隔），留空不限制；环境变量 MAVLINK_PEER 的单源锁定优先于白名单。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }

            // ================= 传感器 =================
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: sensorCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: sensorCol
                    width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
                    spacing: Theme.spaceXL

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "罗盘校准"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }

                        // ---- 状态与进度 ----
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Rectangle {
                                Layout.alignment: Qt.AlignVCenter
                                width: 6; height: 6; radius: 3
                                color: compassCal.calibrating ? Theme.warning
                                     : compassCal.calStatus === 4 ? Theme.success
                                     : compassCal.calStatus >= 5 ? Theme.danger
                                     : Theme.textSecondary
                            }
                            Text {
                                text: "状态：" + compassCal.statusText
                                font.pixelSize: Theme.fontBody
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }

                        // 进度条（校准中显示）
                        Rectangle {
                            Layout.fillWidth: true
                            height: 6
                            radius: 3
                            color: Theme.border
                            visible: compassCal.calibrating
                            Rectangle {
                                width: parent.width * (compassCal.progressPct / 100.0)
                                height: parent.height
                                radius: 3
                                color: Theme.accentDeep
                            }
                        }

                        // 质量系数与上一次报告
                        Text {
                            text: "质量系数：" + (compassCal.fitness > 0 ? compassCal.fitness.toFixed(2) : "—")
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                            visible: compassCal.fitness > 0
                        }
                        Text {
                            text: compassCal.lastReportText
                            font.pixelSize: Theme.fontLabel
                            color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                            visible: compassCal.lastReportText !== ""
                        }

                        // ---- 操作按钮 ----
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM

                            ActionButton {
                                text: compassCal.calibrating ? "校准中…" : "开始校准"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(96 * Theme.screenScale)
                                baseColor: Theme.accentDeep; pressedColor: Theme.accent
                                // 5 = WaitingAccept（2026-10-26 罗盘校准 R1）：
                                // 待接受态不开新轮，先接受或取消上一轮结果
                                enabled: compassCal.canControl && !compassCal.busy
                                         && !compassCal.calibrating
                                         && compassCal.statusCode !== 5
                                onClicked: compassCal.startCalibration()
                            }
                            ActionButton {
                                text: "接受结果"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(96 * Theme.screenScale)
                                baseColor: Theme.success; pressedColor: Theme.success
                                enabled: compassCal.canControl && !compassCal.busy && compassCal.calStatus === 4
                                onClicked: compassCal.acceptCalibration()
                            }
                            ActionButton {
                                text: "取消校准"
                                implicitHeight: Math.round(30 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(96 * Theme.screenScale)
                                baseColor: Theme.dangerDeep; pressedColor: Theme.danger
                                // 5 = WaitingAccept（R1）：待接受态也能放弃，
                                // 否则操作员被锁死在"只能接受"里
                                enabled: compassCal.canControl && !compassCal.busy
                                         && (compassCal.calibrating
                                             || compassCal.statusCode === 5)
                                onClicked: compassCal.cancelCalibration()
                            }
                            Item { Layout.fillWidth: true }
                        }

                        Text {
                            text: "校准期间请按提示旋转飞机各轴；校准成功后会显示质量系数（越小越好，通常 < 0.5）。校准结果需点击「接受结果」写入飞控，否则重启后丢失。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- 传感器兼容（飞控上报的传感器安装/启用/健康一览）----
                    // 数据源是 VehicleState.sensorHealth（SYS_STATUS 三张位图解释，
                    // 与详情页"上报状态"明细同源）——设置页只做只读呈现，
                    // 不做第二份解析。数据缺失/未上报时明确显示，不伪装读数。
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "传感器兼容"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }

                        Text {
                            text: !root.currentVehicle ? "未连接飞机"
                                : !root.currentVehicle.sysStatusValid
                                  ? "已连接，等待飞控上报传感器状态（SYS_STATUS）"
                                : ""
                            font.pixelSize: Theme.fontBody
                            color: Theme.textSecondary
                            visible: text !== ""
                        }

                        Repeater {
                            model: root.currentVehicle && root.currentVehicle.sysStatusValid
                                   ? root.currentVehicle.sensorHealth : []
                            delegate: RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spaceSM
                                Text {
                                    text: modelData.name
                                    font.pixelSize: Theme.fontBody
                                    color: Theme.textPrimary
                                    Layout.preferredWidth: Math.round(110 * Theme.screenScale)
                                }
                                Rectangle {
                                    Layout.alignment: Qt.AlignVCenter
                                    width: 6; height: 6; radius: 3
                                    color: modelData.status === "正常" ? Theme.success
                                         : modelData.status === "故障" ? Theme.danger
                                         : modelData.status === "未知" ? Theme.warning
                                         : Theme.textSecondary
                                }
                                Text {
                                    text: modelData.status
                                    font.pixelSize: Theme.fontBody
                                    color: modelData.status === "正常" ? Theme.success
                                         : modelData.status === "故障" ? Theme.danger
                                         : modelData.status === "未知" ? Theme.warning
                                         : Theme.textSecondary
                                    Layout.fillWidth: true
                                }
                            }
                        }

                        Text {
                            text: "显示飞控通过 MAVLink SYS_STATUS 上报的传感器安装/启用/健康状态：「故障」表示飞控自检未通过，「未安装」表示飞控未配置该传感器，「未启用」表示已安装但被当前固件配置停用。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }

            // ================= 机群 =================
            // 机群分类整节已随恒单机化删除（2026-11-12）：呼号表/轮询间隔/
            // 面板字段开关随多机 UI 退役；低电告警阈值迁入「通用」分类。

            // ================= 飞控参数 =================
            // ParamPanel 自管滚动（内部 ListView）+ 填满内容区；
            // parameterControl 是全局 context property，面板内直接读写
            ParamPanel {
            }

            // ================= 飞控信息 =================
            // 原主界面详情「飞控核心」卡迁入（2026-11-13 用户要求）：
            // 固件/硬件/EKF 融合/运行计时/EKF 矩阵属地面诊断信息，不参与
            // 飞行扫读，统一收进设置页；未连接飞控时全部 "—"（不伪装读数）。
            // 恒为 "—" 的占位行（CPU/RAM/地磁/温度/黑匣子，无标准 MAVLink
            // 遥测）随原卡退役，不再搬运。
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: fcInfoCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: fcInfoCol
                    width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
                    spacing: Theme.spaceXL

                    Text {
                        text: currentVehicle
                              ? "已连接飞控，以下信息随遥测实时刷新。"
                              : "未连接飞控——以下读数显示「—」（无数据不伪装）。"
                        font.pixelSize: Theme.fontLabel
                        color: currentVehicle ? Theme.success : Theme.textSecondary
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }

                    // ---- 固件与硬件 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "固件与硬件"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "固件版本"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            Text {
                                // AUTOPILOT_VERSION（注册沿主动索取）：版本 + git hash
                                text: currentVehicle && currentVehicle.firmwareValid
                                      ? currentVehicle.firmwareVersion
                                        + (currentVehicle.firmwareGitHash !== ""
                                           ? " · " + currentVehicle.firmwareGitHash : "")
                                      : "—"
                                font.pixelSize: Theme.fontBody
                                font.family: Theme.fontFamilyMono
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "硬件板卡"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            Text {
                                text: currentVehicle && currentVehicle.firmwareValid
                                      ? currentVehicle.boardVersion : "—"
                                font.pixelSize: Theme.fontBody
                                font.family: Theme.fontFamilyMono
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }
                    }

                    // ---- 状态与计时 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "状态与计时"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "EKF3 融合状态"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            Text {
                                // 核心健康位（姿态/速度/位置估计，bit0-6）任一缺失
                                // 即"未收敛"——错误状态不能伪装（PRODUCT.md 红线）
                                property bool converged: currentVehicle
                                                         && currentVehicle.ekfStatusValid
                                                         && (currentVehicle.ekfStatusFlags & 0x7F) === 0x7F
                                text: {
                                    if (!currentVehicle || !currentVehicle.ekfStatusValid) return "—"
                                    var f = currentVehicle.ekfStatusFlags
                                    var hex = "0x" + ("0000" + f.toString(16)).slice(-4)
                                    return converged ? "收敛 (" + hex + ")" : "未收敛 (" + hex + ")"
                                }
                                font.pixelSize: Theme.fontBody
                                font.family: Theme.fontFamilyMono
                                color: !currentVehicle || !currentVehicle.ekfStatusValid
                                       ? Theme.textSecondary
                                       : converged ? Theme.success : Theme.danger
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceSM
                            Text { text: "系统运行计时"; font.pixelSize: Theme.fontBody
                                   color: Theme.textPrimary
                                   Layout.preferredWidth: Math.round(90 * Theme.screenScale) }
                            Text {
                                text: currentVehicle && currentVehicle.flightTimeValid
                                      ? TimeFmt.hms(currentVehicle.flightTimeSeconds) : "—"
                                font.pixelSize: Theme.fontBody
                                font.family: Theme.fontFamilyMono
                                color: Theme.textPrimary
                                Layout.fillWidth: true
                            }
                        }
                        Text {
                            text: "运行计时无飞控起飞基准时，由地面站从解锁沿开始计时。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- EKF 状态矩阵 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "EKF 状态矩阵"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        Text {
                            text: "EKF_STATUS_FLAGS 逐位展开：绿=该估计器健康，红=异常，灰=无数据"
                                  + "（bit7 CONST_POS_MODE 是模式指示，非健康位，不列入）。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        HealthMatrix {
                            Layout.fillWidth: true
                            valid: currentVehicle ? currentVehicle.ekfStatusValid : false
                            healthyMask: currentVehicle ? currentVehicle.ekfStatusFlags : -1
                            // 位定义单一真相在 main.qml root.ekfCellDefs（注入）
                            cells: root.ekfCells
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }

            // ================= 遥测曲线 =================
            // 原曲线页的时间窗/序列配置/方案存档（2026-11-13 页签减负）：
            // 曲线页只留看图（视图切换/清空采样/导出 CSV），低频配置收进
            // 设置页；全部改动经 main.qml 的 apply* 写回单一真相并持久化。
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: chartCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { }

                ColumnLayout {
                    id: chartCol
                    width: Math.min(parent.width, Math.round(640 * Theme.screenScale))
                    spacing: Theme.spaceXL

                    // ---- 时间窗 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "时间窗"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacePill
                            Repeater {
                                model: [{ sec: 60,  label: "1 分钟" },
                                        { sec: 300, label: "5 分钟" },
                                        { sec: 900, label: "15 分钟" }]
                                delegate: ActionButton {
                                    text: modelData.label
                                    implicitHeight: Math.round(28 * Theme.screenScale)
                                    font.pixelSize: Theme.fontBody
                                    Layout.preferredWidth: Math.round(80 * Theme.screenScale)
                                    checked: root.chartWindowSec === modelData.sec
                                    baseColor: Theme.border; pressedColor: Theme.surfacePressed
                                    checkedColor: Theme.accentDeep
                                    onClicked: if (applyChartWindowSec)
                                                   applyChartWindowSec(modelData.sec)
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }
                        Text {
                            text: "采样缓冲 1800 点（2Hz，满窗 15 分钟）；时间窗只决定曲线展示时长，不改变采样。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    // ---- 序列配置 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "序列配置"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        Text {
                            text: "每条序列可选 左轴 / 右轴 / 关闭；配置自动记忆，重启恢复。"
                                  + "曲线图内的图例色块仍可直接开关序列。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }

                        Repeater {
                            model: [
                                { key: "alt",  title: "相对高度 / 地速" },
                                { key: "volt", title: "电池电压 / 剩余" },
                                { key: "link", title: "链路 RSSI" },
                                { key: "vib",  title: "机体振动" }
                            ]
                            delegate: ColumnLayout {
                                id: chartGroupWrap
                                readonly property string groupKey: modelData.key
                                Layout.fillWidth: true
                                spacing: Theme.spaceXS

                                Text {
                                    text: chartGroupWrap.groupKey === "alt"  ? "相对高度 / 地速"
                                        : chartGroupWrap.groupKey === "volt" ? "电池电压 / 剩余"
                                        : chartGroupWrap.groupKey === "link" ? "链路 RSSI"
                                        :                                      "机体振动"
                                    font.pixelSize: Theme.fontLabel
                                    color: Theme.textSecondary
                                    Layout.topMargin: Theme.spaceXS
                                }

                                Repeater {
                                    model: root.chartGroupDefs(chartGroupWrap.groupKey).length
                                    delegate: RowLayout {
                                        readonly property var def:
                                            root.chartDefOf(chartGroupWrap.groupKey, index)
                                        readonly property bool off: !def || def.enabled === false
                                        readonly property bool onL: !off && def.axis === "l"
                                        readonly property bool onR: !off && def.axis === "r"
                                        Layout.fillWidth: true
                                        spacing: Theme.spacePill

                                        Rectangle {
                                            // QJSValue→QColor：字段数组里的 color 是
                                            // JS 数组元素（QJSValue），直接赋给 color
                                            // 会报 "Unable to assign QJSValue to
                                            // QColor"——经 String() 归一为 "#rrggbb"
                                            // 字符串再赋值（color 属性接受字符串）
                                            readonly property color fieldColor:
                                                def ? String(def.color) : "transparent"
                                            width: 9; height: 9; radius: 2
                                            Layout.alignment: Qt.AlignVCenter
                                            color: off ? "transparent" : fieldColor
                                            border.width: 1
                                            border.color: def ? fieldColor : Theme.border
                                            opacity: off ? 0.45 : 1.0
                                        }
                                        Text {
                                            text: def ? def.name + "（" + def.unit + "）" : ""
                                            font.pixelSize: Theme.fontBody
                                            color: Theme.textPrimary
                                            Layout.preferredWidth: Math.round(120 * Theme.screenScale)
                                            elide: Text.ElideRight
                                        }
                                        ActionButton {
                                            text: "左轴"
                                            implicitHeight: Math.round(24 * Theme.screenScale)
                                            font.pixelSize: Theme.fontCaption
                                            Layout.preferredWidth: Math.round(56 * Theme.screenScale)
                                            baseColor: onL ? Theme.accent : Theme.border
                                            onClicked: root.setChartAxis(
                                                           chartGroupWrap.groupKey, index, "l")
                                        }
                                        ActionButton {
                                            text: "右轴"
                                            implicitHeight: Math.round(24 * Theme.screenScale)
                                            font.pixelSize: Theme.fontCaption
                                            Layout.preferredWidth: Math.round(56 * Theme.screenScale)
                                            baseColor: onR ? Theme.accent : Theme.border
                                            onClicked: root.setChartAxis(
                                                           chartGroupWrap.groupKey, index, "r")
                                        }
                                        ActionButton {
                                            text: "关闭"
                                            implicitHeight: Math.round(24 * Theme.screenScale)
                                            font.pixelSize: Theme.fontCaption
                                            Layout.preferredWidth: Math.round(56 * Theme.screenScale)
                                            baseColor: off ? Theme.dangerDeep : Theme.border
                                            onClicked: root.setChartAxis(
                                                           chartGroupWrap.groupKey, index,
                                                           off ? (def && def.axis === "l" ? "l" : "r")
                                                               : "off")
                                        }
                                        Item { Layout.fillWidth: true }
                                    }
                                }
                                ActionButton {
                                    text: "恢复默认"
                                    implicitHeight: Math.round(24 * Theme.screenScale)
                                    font.pixelSize: Theme.fontCaption
                                    Layout.preferredWidth: Math.round(84 * Theme.screenScale)
                                    baseColor: Theme.border
                                    pressedColor: Theme.surfacePressed
                                    onClicked: if (root.resetChartFields)
                                                   root.resetChartFields(chartGroupWrap.groupKey)
                                }
                            }
                        }
                    }

                    // ---- 方案存档 ----
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceSM

                        Text { text: "方案存档"; font.pixelSize: Theme.fontHeading; font.bold: true
                               color: Theme.textPrimary }
                        Text {
                            text: "把当前时间窗与序列配置保存为命名方案；分享时把"
                                  + " 文档/PlanMap 下的对应 .json 文件发给对方即可。"
                            font.pixelSize: Theme.fontLabel; color: Theme.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spacePill
                            ThemeField {
                                id: chartProfileName
                                Layout.fillWidth: true
                                placeholderText: "存档名（中文/字母/数字/连字符）"
                            }
                            ActionButton {
                                text: "保存当前配置"
                                implicitHeight: Math.round(28 * Theme.screenScale)
                                font.pixelSize: Theme.fontBody
                                Layout.preferredWidth: Math.round(120 * Theme.screenScale)
                                enabled: chartProfileName.text.trim() !== ""
                                         && exportChartProfile !== null
                                baseColor: Theme.accentDeep
                                pressedColor: Theme.accent
                                onClicked: {
                                    if (!exportChartProfile) return
                                    exportChartProfile(chartProfileName.text.trim())
                                    chartProfileName.text = ""
                                    refreshChartProfiles()
                                }
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceXS
                            Repeater {
                                model: chartProfiles
                                delegate: RowLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spacePill
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 0
                                        Text {
                                            text: modelData.name
                                            font.pixelSize: Theme.fontBody
                                            color: Theme.textPrimary
                                            elide: Text.ElideMiddle
                                            Layout.fillWidth: true
                                        }
                                        Text {
                                            text: modelData.modified
                                            font.pixelSize: Theme.fontCaption
                                            color: Theme.textSecondary
                                        }
                                    }
                                    ActionButton {
                                        text: "载入"
                                        implicitHeight: Math.round(24 * Theme.screenScale)
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: Math.round(56 * Theme.screenScale)
                                        baseColor: Theme.accentDeep
                                        pressedColor: Theme.accent
                                        onClicked: {
                                            if (!importChartProfile) return
                                            importChartProfile(modelData.name)
                                            chartCfgRev++
                                        }
                                    }
                                    ActionButton {
                                        text: "删除"
                                        implicitHeight: Math.round(24 * Theme.screenScale)
                                        font.pixelSize: Theme.fontCaption
                                        Layout.preferredWidth: Math.round(56 * Theme.screenScale)
                                        baseColor: Theme.border
                                        pressedColor: Theme.surfacePressed
                                        onClicked: {
                                            if (!chartExporter) return
                                            chartExporter.deleteProfile(modelData.name)
                                            refreshChartProfiles()
                                        }
                                    }
                                }
                            }
                            Text {
                                visible: chartProfiles.length === 0
                                text: "暂无存档 — 输入名字后点「保存当前配置」"
                                font.pixelSize: Theme.fontLabel
                                color: Theme.textSecondary
                                Layout.fillWidth: true
                            }
                            Text {
                                // Boolean() 归一：chartExporter 为 null 时裸 `obj &&`
                                // 会把 undefined 漏给 bool 属性（AGENTS 坑）
                                visible: Boolean(chartExporter)
                                         && chartExporter.lastMessage !== ""
                                text: chartExporter ? chartExporter.lastMessage : ""
                                font.pixelSize: Theme.fontCaption
                                color: Boolean(chartExporter) && chartExporter.lastOk
                                       ? Theme.success : Theme.danger
                                elide: Text.ElideMiddle
                                Layout.fillWidth: true
                            }
                        }
                    }

                    Item { Layout.fillHeight: true }
                }
            }

            SettingsShortcutPage { }

            // ================= 关于 =================
            SettingsAboutPage {
                rerunOnboarding: root.rerunOnboarding
                exportDiagnostics: root.exportDiagnostics
            }
        }
    }

    // 新设预设对话框（2026-12-07）：视频区下拉底部「＋」点击后弹出，
    // 名称 + 「流地址」栏当前值组合保存（与「地址预设」区块同口径）。
    Dialog {
        id: videoPresetNewNameDialog
        title: "新设预设"
        modal: true
        x: Math.round((parent.width - width) / 2)
        y: Math.round((parent.height - height) / 2)
        width: Math.round(360 * Theme.screenScale)
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        contentItem: ColumnLayout {
            spacing: Theme.spaceSM
            Text {
                text: "地址将使用「流地址」栏当前值："
                      + (videoUrlInput.text.trim() !== "" ? videoUrlInput.text : "（空）")
                font.pixelSize: Theme.fontLabel
                color: Theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
            ThemeField {
                id: videoPresetNewNameField
                Layout.fillWidth: true
                placeholderText: "预设名称"
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceSM
                Item { Layout.fillWidth: true }
                ActionButton {
                    text: "取消"
                    implicitHeight: Math.round(30 * Theme.screenScale)
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.surfacePressed
                    pressedColor: Theme.surfaceRaised
                    onClicked: videoPresetNewNameDialog.close()
                }
                ActionButton {
                    text: "保存"
                    implicitHeight: Math.round(30 * Theme.screenScale)
                    font.pixelSize: Theme.fontBody
                    baseColor: Theme.accentDeep
                    pressedColor: Theme.accent
                    onClicked: root.saveNewPreset()
                }
            }
        }
    }

    // 新增预设（与「地址预设」区块保存口径一致）：校验 → 压回 {host} →
    // 同名覆盖/异名追加 → 落盘。
    function saveNewPreset() {
        var name = videoPresetNewNameField.text.trim()
        if (name === "") {
            videoHint.text = "请输入预设名称"
            return
        }
        var check = VideoSource.validate(videoUrlInput.text)
        if (!check.ok) {
            videoHint.text = check.error
            return
        }
        var host = (store && store.deviceHost) ? store.deviceHost : ""
        var url = VideoSource.compact(check.url, host)
        if (!saveVideoPresets) return
        var list = []
        for (var i = 0; i < videoPresets.length; ++i) {
            if (videoPresets[i].name !== name) list.push(videoPresets[i])
        }
        list.push({ name: name, url: url })
        saveVideoPresets(list)
        videoHint.text = ""
        videoPresetNewNameDialog.close()
    }
}
