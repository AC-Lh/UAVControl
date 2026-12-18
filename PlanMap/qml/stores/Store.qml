import Qt.labs.settings 1.0

// 全局持久化 store（2026-12-16 B1 自 main.qml 拆出，拆分设计见
// docs/mainqml模块化拆分设计-20261216.md）。
// 单一真相不变：全部持久化键名/默认值/落盘时机原样迁移，QSettings 键与
// 拆分前完全一致（重启后配置无缝延续）。id 由 main.qml 实例化处赋予
//（id: appSettings），全库消费点一行未改。
// 三个落盘处理器只触碰本对象属性与 C++ 上下文属性（videoStream/visionLink/
// rcInput），对 main.qml 的反向依赖经 main.qml 的 Connections 回接
//（onWindowResolutionChanged → root.applyWindowResolution()）——
// 本文件不反引 main 的 root id。
Settings {
    // 记住时间窗与指标配置（enabled/axis），重启恢复。配置文件损坏时
    // 静默回默认值（catch 分支），不让一个坏 JSON 卡死启动。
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
    // 设置页选择后立即应用到窗口并落盘（应用动作经 main.qml 的
    // Connections 回接 applyWindowResolution）。
    property int windowResolution: 0
}
