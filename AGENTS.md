# AGENTS.md — 项目协作记忆（AI 工具与多人共享）

> **定位**：给 AI 编码工具（Trae / Cursor / Claude Code 等）与新成员的项目记忆。
> 分工：环境搭建、构建部署、连接数据源、测试命令、目录结构 → [README.md](README.md)；
> 产品语域（用户画像、反参照、设计原则）→ [PRODUCT.md](PRODUCT.md)；
> **本文件是前两者的增量**——改代码前后的约定、硬约束、语言级坑与验证清单。
>
> 本文件随仓库分发。改了代码里的"规矩"，必须同步本文件（见文末自检清单）。
> 回答与代码注释一律使用中文。

---

## 1. 30 秒上下文

- **PlanMap**：多工作模式无人机地面站（Qt 5.12.12 / QML / MinGW 7.3 / FFmpeg / MAVLink ardupilotmega 方言）。
- 当前 Fly 阶段核心原则：**真实状态优先**——数据缺失/无效/过期必须明确显示，禁止伪装成正常读数（[PRODUCT.md](PRODUCT.md) 是反参照级约定，冲突时以它为准）。
- 界面语言：军标 HUD 风、克制、无装饰动画；安全操作与系统操作强制分组。
- 窗口：**无边框单窗口**（C++ FramelessHelper 拦 WM_NCCALCSIZE），顶部状态栏整条是系统拖动区。

## 2. 目录地图（速查）

```
PlanMap\
  src\core\      FramelessHelper、appSettings(QSettings)、VehicleRegistry 等基础设施
  src\map\       自建瓦片引擎（QML 固定网格 + 内存/磁盘双层缓存 + TileDownloader）
  src\video\     VideoController / AvDecoder / SrtReceiver（FFmpeg，RTSP→RTP / SRT 拉流）
  src\link\      MAVLink 链路（vendored 头文件，勿手改）
  src\control\   FlightControl / MissionControl（同构：门禁→255-190 发送→超时重发）
  qml\           main.qml（主界面，5000+ 行）+ components\（Theme/组件/设置页）
  tests\         tst_* 契约测试 + tests.pro（链接 FFmpeg）
tools\           build.ps1 / deploy.ps1 / run-tests.ps1（全部 pwsh 7 运行）
docs\            设计规格与可视化指南
```

**main.qml 结构备忘**：外层 ColumnLayout 包含 [顶栏 + mainLayout(RowLayout 两列：地图 | 右栏三行) + mapContainer + videoContainer + fullscreenSafetyBar + SettingsPage]。右栏三行结构（2026-11-17 用户决策）：第一行 = videoHost（左）+ DronePFD（右，`pfdDocked` 驻泊互换态隐藏）；第二行 = 左"详情/动力/链路/曲线/航线"竖排页签列（药丸全带文字，图三稿"格子竖着排列"）+ 内容卡 + 右 sideCardGrid 遥测四格田字（2026-11-18 用户改版：2×2 等分 = 关键遥测/电池余量/Home 距离/罗盘，368 宽 Flickable 兜底，四格 preferred/min 170——SpeedArc 矮于 170 时上刻度撞顶部注记，勿压缩）；第三行 = controlPanel 控制内容固定显示（不再藏页签，"控制"页签已删）。机群列已随恒单机化删除（2026-11-12）。往 mainLayout 插列要插在 rightPanel 闭合之后。videoContainer / mapContainer 都是**动态换父**的多挂载点组件，改动前先读注释。

## 3. AI 工作流：改代码前 / 改代码后

**改代码前（必做）**
1. 读目标文件的相关注释——本项目注释记录了大量"为什么"（历史翻车、方案否决记录），**不要重复已否决的方案**。
2. 查本文件与 README 第 8/9 节是否已有同类坑。
3. UI 改动先找对应契约测试（tests\tst_mapqml.cpp 按功能锚定源码文本），改动会破坏契约的，**测试与实现同步改**。
4. 新增需求先查设置页/既有入口是否已有同源功能（主页控件减负原则）。

**改代码后（完成声明前必须全绿，"证据先于断言"）**
1. `qmllint` 目标 qml 文件，退出码 0（注意：qmllint 查不出跨模块类型缺失与括号不平衡之外的语义错——**qmllint 过 ≠ 能加载**）。
2. `pwsh -NoProfile -File tools\build.ps1`（或 run-tests.ps1 自带构建）。
3. `pwsh -NoProfile -File tools\run-tests.ps1` 全量，退出码 0。QtTest 输出在本环境管道捕获不到 Totals，**排查失败用 `-o "路径.txt,txt"`（逗号必须在引号内）**，单类跑用 `PLANMAP_TEST_CLASS` 环境变量。
4. 涉及 QML 加载路径的改动做**启动冒烟**：真实启动应用，进程存活 + stderr 无 QML 报错（qmllint 5.12 查不出 import 缺失，只有真启动能裁决）。
5. 验证期间应用可能被真人操作——出现"突然退出/窗口消失"先查是否人为，别急着怀疑崩溃。

## 4. 硬约束（违反 = 返工）

**安全类**
- **控制指令恒启用（2026-11-13 用户决策）**：移除 `PLANMAP_SITL_CONTROLS` 环境变量门禁，仿真与真机不区别对待（main.cpp 用 `constexpr bool controlsEnabled = true`；控制类的 enabled 形参保留——测试靠构造注入禁用态验证门禁逻辑）。操作级安全仍在：解锁按钮复用 `requestControl` 门禁链路（控制确认框 + 逐操作前置条件，换机/断链重置勾选），确认框文案只陈述后果与"空域与人员安全"，**不得再提 SITL/环境变量**；安全关键操作（解锁）与系统偏好操作（主题/退出）视觉分组，热区满足桌面可用性下限。
- 全屏态（地图/视频/互换）必须保留最低安全集：fullscreenSafetyBar 承载告警 + 解锁状态 + 解锁按钮。**新增全窗覆盖层/浮层前必须确认不遮挡它**（其 z=30，挂在 leftPanel 左上角）。
- 告警分 fatal/warn 两级，致命告警未知悉时呼吸脉冲；同源遥测数据全屏去重（HUD 角标只在右栏不可见时显示）。
- Canvas 仪表（姿态/罗盘/图表/高度带）必须带 Accessible 语义与明确的 invalid 指示，不伪装读数。invalid 呈现形式（2026-10-24 用户决策去遮罩）：读数位占位（"—"/"--"）+ 当前值指示线/指针/三角隐藏 + Accessible 报"无数据/等待"，刻度骨架照常；**不再用整面暗遮罩**（DronePFD 四面 hudMask、罗盘整盘 hudMask、DroneBattery 整件 hudMask 已删——DroneBattery 遮罩曾与状态行形成同屏双份"无数据"，实测观感破碎；罗盘仅保留盘心"无航向数据"文字——该字符串测试锚定不得改动）。**库内未实例化的旧仪表（AttitudeIndicator/VerticalBarGauge/ZoneBarGauge/SpeedTape/AltitudeTape）已于 2026-11-06 整体删除**（约 886 行死代码，组件文件/qmldir/qrc 三处同步移除；契约测试改为"空源 + 实例计数 0"防复活）。
- **仪表盘面主题化 + 立体感（2026-10-24 用户决策）**：DronePFD/CompassGauge 的盘面底/描边/刻度、RingGauge 的立体着色假设统一走 gaugePanel/gaugeBezel/gaugeTickPri/gaugeTickSec 四令牌随主题（深/柔雾=凹陷暗井、浅=白仪表面）；天地色/罗盘红针三件/hudGold/hudPointerDark/hudCyan(ADI 胶囊) 仍行业编码固定。立体感统一做法=**低透明 #AARRGGBB 平色叠层**：凹陷仪表井内缘"上影下光"1px 线、环带经 ring.frag 半弧叠层（上半白/下半黑=圆柱管着色）、凸起壳体（DroneBattery）"上光下影"；禁渐变/发光/DropShadow 实现立体感。

**主题与视觉类**
- 所有颜色收敛到 Theme 令牌（qml\components\Theme.qml），**禁止散落硬编码色值**；深/浅/柔雾三主题下都可读；地图/视频叠层用固定暗玻璃组（overlayDark 系），不随主题翻转。
- 字号一律走 Theme.font* 五档令牌 + screenScale/dataScale 双输入缩放，禁止魔数。
- 动效预算：只传达状态（层切换/模态开合/选中反馈/告警色变），全部 ≤240ms OutCubic；遥测数值/告警脉冲/仪表平滑/地图/ComboBox popup 不动，**禁止花哨动画**。
- 渐变/发光/投影**不设禁令**（2026-10-22 用户决策解禁，原"禁止发光/渐变"废止；DronePFD 等既有纯色实现不变，是否引入新效果按需个案决定）。底线仍是两条：颜色收敛 Theme 令牌（半透明叠层可用 #AARRGGBB 或新增令牌档）+ 深/浅/柔雾三主题逐一验证可读。刻度线/告警色等细线与小字号元素上叠加发光会直接降低辨识度，引入前自查对比度。
- **渐变限档与四层约定（G-layer 2026-10-23）**：全库唯一允许的渐变是 chrome 头部条微渐变（`chromeGradTop`→`chromeGradBottom`，明度差 ~1.1:1 近乎不可察，仅顶栏/设置页头部）；主按钮/药丸/卡片/语义色一律平色，按压反馈走 surfacePressed 色变。层次感靠"层+线"而非光效：四层色阶越抬越亮（bgDeep→surface→surfaceRaised，fieldBg 反向下陷=输入框），结构用 1px border（常规）/borderStrong（激活/浮层）表达，禁止用渐变/发光造层次（AI 模板脸的来源）。
- **区间 3× 节律（2026-10-24 呼吸感改版；2026-11-17 右栏三行改版）**：右栏按"视频+PFD 行 / 页签+侧卡行 / 控制行"三行分层，**区间隔 spaceXL(24) / 组内 spaceSM~MD(8-12)**，与设置页 spaceXL 分节同构；页签与其内容卡是组内关系保持紧档。面板/块间距一律用 Theme.space* 令牌（4pt 网格），不持有网格外孤儿档（panelGap 10×uiScale 已退役）。第一行高 `row1H` 由 `pfdHeight`（`gaugeSize * 1.25`）与视频宽高比共同钳定，可用栏高基准是 `rightPanel.colAvailH = root.height - 32`（禁止读布局高度，见第 6 节绑定环坑）；第二行右列 176 宽 + Flickable 滚动兜底（窗口过矮列内滚动，不静默裁切）；第三行控制行 preferredHeight = `max(180, min(contentHeight+16, colAvailH×0.52, colAvailH−row1H−2×spaceXL−midRowMinH))`（2026-11-18 溢出修复定稿：内容驱动 + 52% 上限之外再预留第二行生存高 `midRowMinH=288`——动力页 PACK 头+卡 224 = 256 / 链路页 264 取大者加边距呼吸；第三行装不下走 controlFlick 滚动兜底，第二行信息直览不裁切）。改 gaugeSize 分档/区间档位/行高公式/动力或链路卡高时必须重核 1080p 三行完整可见这笔账（临界退 spaceLG(16)，勿用网格外值）。
- **详情三卡 + 飞控信息归设置页（2026-11-13 用户决策）**：详情页只留导航坐标/传感器健康/通讯射频三卡（宽栏 3 列）；原「飞控核心」卡（固件版本/硬件板卡/EKF3 融合状态/系统运行计时/EKF 矩阵）迁入「系统设置 → 飞控信息」，恒为 "—" 的占位行（CPU/RAM/地磁/温度/黑匣子，无标准 MAVLink 源）随卡退役。EKF 矩阵显示开关 `showEkfMatrix` 一并退役（设置页诊断场景恒显示）；EKF 位表单一真相仍是 main.qml `root.ekfCellDefs`，经 `ekfCells` 注入设置页，禁止在设置页复制第二份。
- 同锚点多 chip 必须收进 Row/RowLayout（不可见项自动跳位），禁止条件 margin 或互相锚定。
- **两栏分界（2026-11-13）**：地图与右栏之间是主结构分界——mainLayout spacing 取 `spaceSM(8)` 深色沟 + leftPanel 右缘 1px `borderStrong` 竖线（panelDivider，z:100 盖在 mapContainer 之上，全屏态隐藏）。地图工具列本身是深色玻璃按钮，两栏直接相贴会与 bgDeep 连成一片；这 8px 沟与 1px 线是边界感的唯一来源，不要当多余留白删掉。
- 窗口恒无边框（WM_NCCALCSIZE + DWMWA_BORDER_COLOR），仅保留 DWM 阴影与 Win11 圆角。

## 5. 工程约定

- **单一真相**：设置类持久化唯一归 main.qml 的 appSettings（经 store 属性注入子页面）；图传预设 videoPresetsJson、每机视频记忆 fleetVideoJson 均以 JSON 字符串存 QSettings，损坏回默认。
- **顶栏配置入口收敛（2026-11-13 用户决策）**：顶部状态栏只承载飞行上下文（当前飞机/链路/GPS/BAT）、告警条与系统按钮（设置/退出），**不得再放业务配置入口**——图传地址/传输模式/预设/连接统一「系统设置 → 图传」（`SettingsPage.openPage("video")` 直达分类），原顶栏图传组与 videoUrlDialog 已物理删除，契约用"源码零命中"防复活。主界面只保留纯动作（视频区连接/断开、录制）；视频区图传状态 chip 点击跳设置页而非弹配置层。顶栏分组用 1px borderStrong 细线（飞行上下文 | 传感器 | 系统操作），TopBarIconButton 图标走 Segoe MDL2 字形 15px、常态 textSoft / 悬停 textPrimary。
- **页签配置出口收敛（2026-11-13 用户决策；2026-11-17 控制页出签固定）**：右栏页签只做"飞行中扫读"——详情/动力/链路=遥测，航线=任务编辑，曲线=看图（视图切换/清空采样/导出 CSV）；**"控制"不再是页签**，控制内容固定在右栏第三行（controlPanel，确认框 controlConfirmDialog 随迁），契约用负断言防"控制"页签复活。低频配置一律收进设置页：曲线的**时间窗/序列轴/方案存档**在「遥测曲线」（设置页只编辑注入副本，经 `root.applyChartFields(group, defs)` / `root.applyChartWindowSec(sec)` 写回单一真相并持久化，键 `chartFieldConfig`/`chartWindowSec` 不变；`chartExporter` 走 root 中转注入防同名遮蔽环），原 chartFieldConfigPopup/chartProfilePopup 已物理删除；飞控核心卡在「飞控信息」。
- **契约测试模式**：tests\tst_mapqml.cpp 用"读 qrc 源码文本 + 断言关键行"锚定 UI 行为与动效预算。改 UI 结构时同步更新契约断言（含缩进敏感的断言）。
- **新增 QML 组件**必须同步登记 `qml\components\qmldir` 与 `qml.qrc`，然后**重跑 qmake**（Makefile 的 qrc 文件清单有缓存）。
- **qrc 内嵌 QML 改动后必须重建测试二进制**再跑测试，否则跑的是旧嵌入版本（假绿）。run-tests.ps1 默认全新构建即为此；ffmpeg 运行时 DLL 由脚本在构建后自动从 `PlanMap\third_party\ffmpeg\bin` 重拷到 `build-tests\release`（2026-10-23 起，勿再手动补拷）。
- 数据模型：ListModel 遍历 get(i) 不建立绑定依赖——"同数异文"刷新靠显式维护的键集合/计数器（参考 fatalAlarmKeys、missionRevision 模式）。
- 高频刷新列表用**指纹 diff 守卫**（_lastFleetKey 模式）防止 model 重置重建 delegate。
- 表单控件一律用 ThemeField / ThemeComboBox / ThemeCheckBox（全库裸 TextField/ComboBox/CheckBox 已清零；裸 CheckBox 走系统 palette，暗底文字实测不可读——impeccable polish 2026-10-20 补第三员）；checkable 状态开关用只读 checked 绑定 + onToggled 写 store（BND-2 坑，见下）。
- 中性底（`baseColor: Theme.border`）按钮的按压色一律走 ActionButton 默认 `surfacePressed`（蓝灰，G-color 2026-10-17），禁止显式传 `accentBright`——灰底突跳高饱和蓝是"亮蓝闪跳"；选中态（accent 底）按压才用 accentBright，主操作/危险按钮各用 accent、dangerDeepPressed 语义对。
- 字体家族同样收敛 Theme 单一真相（G-typeset，2026-10-16）：界面 sans 用 `Theme.fontFamilyUi`，遥测数值/时间戳/航点表等数据载体一律 `Theme.fontFamilyMono`（等宽，平台感知）——禁止再写 `"Consolas"` / `"Segoe UI"` 字面量（含仪表 Canvas 的 `ctx.font` 拼串与组件本地平台分支副本）。顶栏/设置页头部属 chrome 层：`bgDeep` + `borderStrong` 分隔线，与工作区 `surface` 分层；顶栏高度改 32 须与 main.cpp `setTitleBarHeight(32)` 同步。
- 控制类（FlightControl/MissionControl）同构：SITL 门禁 → 255-190 发送 → 2 秒×3 超时重发；新增控制类沿用同一结构。罗盘校准（CompassCalibration）在此之上加**多窗超时按 statusCode 分派**（2026-10-26 真机评审 R1）：命令窗/校准窗/待接受窗三段独立——校准成功进 WaitingAccept 必须清校准态、换窗续跑，否则人工确认会被校准窗判超时（曾因此"校准白做"）；多罗盘按 compass_id 分存聚合（进度最慢/质量最差/任一失败整体失败），禁止只看 0 号。该模块已入测试工程（tst_compasscalibration），**新控制类必须随做进 tests.pro**——罗盘校准曾因不在测试工程让两处高危存活到真机评审前。
- **单机单链路架构（2026-11-12 恒单机化重构）**：链路形态收敛为"单 UDP 常驻主链路 + 串口并存"（LinkManager `ensureUdpLink(port)` 幂等建链，`setupUdpLinks/addUdpLink` 已删）。VehicleRegistry 单上行化：sysid→链路绑定 Map 收敛为单上行成员（handleMessage 随最新来包刷新 + destroyed 生命周期守卫防 UAF），**`linkForSysid/sendToSysid` 签名不变**（仅当前机 sysid 放行，保留目标机校验）——四个控制类 33 处调用点零改动；`setCurrentSysid/fleetSnapshot/qmlVehicle/linkIdForSysid` 已删。链路层纪律不变："不知道 sysid 语义"——上行路由决策在 Registry，LinkManager 只做通道编排。blockReason 双层判定退化为单链路级："MAVLink 链路未连接"（linkManager.linkState）→ "目标机链路未连接"（linkForSysid 为空）。串口数传语义不变：UDP 主链路恒在，串口按 `mavlinkTransport` **并存**（不是二选一）；白名单/MAVLINK_PEER/USB 自动识别保留。`mavlinkUdpPortsJson` 端口集已删（UDP 由 main.cpp 启动建好常驻，设置页不再增删 UDP 链路）。链路页只保留单链路状态卡（多链路总览卡与"当前机绑定"标识已删；LinkState=1 文案恒为"监听中"）。

- **地图坐标系双基准（2026-11-04；2026-11-05 随多底图源泛化）**：瓦片基准随底图源——高德瓦片是 **GCJ-02**，其余源（Bing/Google）是 **WGS84**；MAVLink 遥测/任务航点/Home/轨迹/航线恒为 **WGS84**。基准分支唯一入口是 `root.tileIsGcj` → `wgsToTile/tileToWgs`（**禁止调用点各自判基准或直呼 Coords**）。`mapCenterLat/Lon` 的语义是瓦片空间；业务坐标画到地图容器必须经 `root.mapX/mapY/mapPoint`（内含基准换算 + mapRotation 旋转矩阵），取点/拖航点/坐标读数必须经 `containerToWgsPoint()`（内含旋转逆变换 `containerToMapPoint`）；QSettings 的 `savedCenterLat/Lon` 始终存 WGS84（保存/恢复各转换一次）。**禁止把业务坐标直接喂 `lngToPixelX/latToPixelY`**——高德瓦片与 WGS84 在国内有数百米系统性偏移（北京约 150m/530m）。契约测试 `mapCoordDatumContractIsPresent`（正向值/逆解回归/境外恒等）与 `mapModesContractIsPresent`（多源/旋转/手势/测距/比例尺）共同守护。
- **QGC 式地图模式（2026-11-05；2026-11-11 加 Bing/Google；2026-11-13 删 OSM/天地图，六源定稿）**：①多底图源 `mapSource`（"gaode_road"/"gaode_sat"/"google_road"/"google_sat"/"bing_road"/"bing_sat"，URL 工厂 `tileSourceUrl` 单一真相，旧键 `mapSatellite` 只作一次性迁移读源；`root.mapSources` 是图源白名单——**退役源的历史持久化值启动/切源时回退高德路网**，不能让旧键把地图打成空白）。基准归类**必须逐源进 tileIsGcj 判据**：仅高德两源是 GCJ-02，其余全部 WGS84（漏归类=航点偏移数百米且界面看不出）。Bing 用 quadkey 寻址（`tileQuadKey`，virtualearth.net 免 key 端点 r=路网 png / a=影像 jpeg）；Google 标准 XYZ（mt 子域，lyrs=m/s）。**离线预下载器 TileDownloader 只支持高德双源**（既有范围，Bing/Google 不在预下载内）；境内可达性：Bing 中国节点一般直连可用，Google 通常需代理。**OSM 与天地图已物理删除**（OSM 境内可用性差、天地图需申请 tk；tiandituToken 键与"缺 tk"提示一并退役，契约零命中防复活）。②地图旋转：瓦片+航线画布挂在 `mapRotator`（对角线尺寸，绕中心转），**标记层不进旋转容器**——标记 x/y 由 mapPoint 内嵌旋转直接算屏幕坐标，画布内一律用 `mapPointUnrotated`（禁止双重旋转）；③手势：PinchArea 包 MouseArea（捏合缩放走整数步进、累积 log2 跨 0.8 档），**单击取点经 260ms `mapClickTimer` 延时派发**（双击缩放会取消它，改单击取点逻辑时不得绕开该定时器）；④测距工具（measureMode/measurePoints，画在 lineCanvas 的 mission 早退**之前**）与比例尺（`mapMetersPerPixel` 1-2-5 序列）。**2026-11-16 用户决策：底图源收敛为"源 × 图层"两级**——`mapSource` 六值仍是单一真相与持久化键，`root.mapProvider`（gaode/google/bing）与 `root.mapLayer`（road/sat）是其只读派生；设置页只列三种源下拉（切源保持当前图层，`setMapProvider`），地图工具列 ◉ 按钮只在本源路网/卫星两图层间切换（`toggleMapLayer`）；六态循环 `cycleMapSource` 与 S 键已物理删除（契约防复活）。M 键 = 测距开关。
- **恒单机化（2026-11-12 用户决策，取代原"单机主线/多机冻结"约定）**：`feature/single-uav` 分支多机形态已**物理删除**（不是开关隐藏）——singleUavMode 开关、机群列（FleetPanel.qml 整文件删）、他机机标/轨迹/航线绘制、他机任务轮询（downloadMissionFor/fleetMissionReceived）、呼号体系、机群设置分类、`mavlinkUdpPortsJson` 全部退役；tst_mapqml 用"防复活断言"（源码零命中）守护。`feature/dev` 多机版分支冻结归档，**永不回流**；新功能直接在 single-uav 开发。保留的单机功能红线：串口数传并存语义、USB 自动识别、白名单、MAVLINK_PEER、`fleetLowBatteryPct`/`fleetVideoJson` 键名不迁移、`missions/<sysid>/` 目录结构、`activeDroneSysid` 当前机标识、控制类门禁结构。
- **遥测刷新合并（2026-11-04）**：高频信号（位置/导航 5Hz 级）只调用 `refreshTelemetryModels()` 置脏，120ms 后由 `refreshTelemetryModelsNow()` 重建遥测/告警模型；需要即时生效的动作显式调用 Now。禁止在信号处理器里直接重建重模型。
- **录像容量与失败语义（2026-11-04；2026-11-06 预算可配）**：`VideoRecorder::start()` 起录前按**可配预算**（`appSettings.videoRecordBudgetMb`，默认 2 GB，设置页「视频回放」；C++ 夹紧 64 MB~32 GB）清理最旧 `.ts`（`pruneRecordings`，清理数在状态行可见）；直写失败（磁盘满/权限）显式停录并在状态行报错，不再静默丢数据。现场核显/4K 可用 `PLANMAP_MSAA=0/2/4/8` 降档（默认 8）。
- **操作层 P0 增量（2026-11-04）**：Esc 逐层退出（弹层打开时让给各自 CloseOnEscape）；任务传输失败保留 `lastMissionTransfer` 供"重试上传/下载"（复用同一门禁，不绕过）；上传成功置 `uploadAutoPrompt`，切 AUTO 走 `requestControl("mode","AUTO")` 确认链路；全屏安全条含 RTL/LAND 快钮（同一 `controlActionEnabled` 门禁）；控制页"起飞前检查"是只读聚合，**不得据此绕过任何门禁判定**。
- **操作层 P1 增量（2026-11-04）**：航点编辑撤销/重做（快照栈上限 20，Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y；拖拽只在首次越阈记一次；切机清空两栈）；中点插入（选中点与下一点的中点，末点不给）；选中航点居中（业务坐标 WGS84 → `Coords.wgsToGcj` 写 mapCenter，并关跟随）；下载差异预览（本地空直用；非空弹「飞控 N / 本地 M / K 点不同」，取消只刷飞控线，覆盖前备份 `_draft_backup`）；QGC `.plan` 双向（MissionFile `savePlan/loadPlan`，仅 SimpleItem + frame 3 + 命令 16/19/20/21/22，其余跳过并报数量）；全局快捷键 F（按 contentSwapped 切地图/视频全屏）/ S（图源循环，2026-11-05 起）/ Ctrl+S（保存航线）——**新快捷键一律复用 `root._windowShortcutEnabled`（设置页或任何弹层打开时不抢按键）**。
- **参数备份/恢复（2026-11-06 设置页 P0）**：参数备份文件在 `文档/PlanMap/params`（`ParameterControl::exportParams`，逐行 `NAME,VALUE`）；恢复走 `startRestore` **顺序 PARAM_SET + 逐条回读确认**，只写缓存里存在的参数、与飞控现值一致的跳过、失败即停并报"已写入 x/共 y"（复用 `kMaxStepRetries` 重发；链路丢失/切机/离线一律中止）。"仅显示已修改"依赖 `finishBulkSuccess` 的基线快照（切机清空），`paramList` 的 `modified` 角色是唯一判据。（机群呼号合并列表 fleetAliasRows 已随恒单机化退役——呼号体系整体删除。）
- **电量分档单一真相（2026-11-06）**：`Theme.batteryTier/batteryTierColor(pct, lowPct)` 是唯一判据——低电阈值来自 `appSettings.fleetLowBatteryPct`（默认 20，10~40），中等固定 `batteryMidPct=50`；BatteryBadge/DroneBattery/MotorPanel/起飞前检查/电池余量盘全部消费它，**禁止再写 20/50 字面量**。新增电量展示一律注入 `lowPct` 属性（组件默认 20，main 三处注入 `appSettings.fleetLowBatteryPct`）。契约 `batteryTierSingleTruthContractIsPresent` 守护。
- **着陆监控（2026-11-06）**：低空判据 = 已解锁 + 位置/导航有效 + `altRel ≤ 15m` + 未在地面（`landedState ≠ 1`）；下降率取 `-climbRate`（VFR_HUD climb 正 = 上升），`< -2 m/s` 触发 fatal「着陆下降率过大」；`landedState == 1 且 armed` 且**本会话到过空中**（`_wasAirborne`，LANDED_STATE≠1 时置位）出 warn「已着陆，建议上锁」——不加这层会在地面通电时就报"已着陆"。接地瞬间 `recordLanding()` 记录摘要（Home 偏差/电量/时刻），离开地面态或切机清空——**无 LANDED_STATE 消息的固件不记录接地结论（不伪造）**。控制页着陆卡与全屏安全条读数同源（`landingReadout`），中止降落统一走 `requestControl("mode","LOITER")`（同一门禁/确认链路，不绕过）。15m 与 2 m/s 是契约锚定档，改档须同步 `landingMonitorContractIsPresent`。

## 6. Qt 5.12 / QML 高频坑（README 未覆盖的语言级）

- **信号处理无参数注入**（5.15 才有）：MouseArea 处理器用隐式 `mouse` 对象，写 `onClicked:` 而非 `onClicked: (m) =>`。
- **Qt 5.12 的 Image 没有 implicitSourceSize**（Qt 6 才有）——引用即 TypeError 且绑定永久死亡；等价物是加载后的 implicitWidth/implicitHeight。
- **Behavior on 不能挂 readonly 属性**，否则 QML 加载失败。
- **QtObject 单例的 JS 环境中 Qt.color() 抛 TypeError**（测试探针环境实测）——纯 JS 十六进制解析替代（Theme._tok 的 mix 实现即为此）。
- **CheckBox/AbstractButton 的 checked 绑定会被内部 setChecked 打破**：状态开关用"checked 只读绑定 store + onToggled 只写 store"。
- **Dialog 不设 height 时是自适应高度**：contentItem 里带 `wrapMode` 的 Text 与 Dialog 的 implicitHeight 会构成绑定环（2026-11-06 ParamPanel 探针实测：加载即报 "Binding loop detected for property implicitHeight"）。给 Dialog 设**显式 height**（宽度可固定），或 contentItem 用显式 `implicitWidth/implicitHeight`——纯 qmllint 查不出，只有 QML 探针/真启动裁决。
- **QQuickPixmapReader 是独立线程**，QQmlNetworkAccessManagerFactory::create() 在该线程被调；共享 QNetworkDiskCache 的 NAM 必须**全程共存不销毁**（"前一个 NAM 已析构、新 NAM 再挂同一缓存"会访问冲突）。瓦片 cache-first 必须用 PreferCache（5.12 的 AlwaysCache 未命中直接报错不回退网络）。
- **Qt 5.12 QMap 无 QHash 构造器**，手动循环 insert。
- **QDirIterator 循环先 next() 再取 fileInfo()**，只判 hasNext() 会无限循环卡死主线程；耗时同步 IO 不能绑属性，只能动作后手动刷新。
- **测试进程必须 QGuiApplication**（默认 offscreen）：QML 探针实例化 QQuickControl 读 QStyleHints，QCoreApplication 下 0xC0000005；QML stub 必须用 setContextProperty 注册（组件内非限定名只走上下文链），stub 的 Q_INVOKABLE 用 property var 函数模拟。
- **同步读动画中间值会拿到过渡态颜色**，断言前等动画完成。
- **Positioner（Column/Row）的 implicitWidth 按子项当前 width 计算**——子项 width 绑父 implicitWidth 是真绑定环，实测布局随机错乱（标签与值挤同行，qmllint 查不出）。子项块内右/中对齐用"父级显式固定宽 + 子项 width: parent.width + horizontalAlignment"，不绑 implicitWidth（视频右数据列即此写法）。
- **Layout 子项的 `Layout.preferredWidth` 引用父 Layout 的 width 也是绑定环**（2026-11-13 ParamPanel 表头首例，真启动报 "QQuickLayoutAttached: Binding loop detected for property preferredWidth"）：父 RowLayout 的 width = 子项 preferredWidth 之和，子项再写 `Layout.preferredWidth: parentRow.width * 0.38` 即闭环，且**只有真启动/探针才裁决**（qmllint 与契约测试全查不出，测试探针加载不检查 warning）。列宽比例的正确写法 = "fillWidth + 固定 preferredWidth 基数"（固定列给常量、比例列 `Layout.fillWidth: true` + 基数常量，剩余空间在 fillWidth 项间均分），基数收敛到 root 层 readonly 属性供表头与行内共用，保证列线对齐。
- **Layout 子项读"布局链高度"（rightPanel.height / mainLayout.height）同样成环**（2026-11-17 右栏三行改版首例，真启动报 "Binding loop detected for property row1H"）：即使布局高度理论上"由外层窗口分配"，读它会经布局引擎重入子项约束求值（子项 preferredHeight 又依赖它）——leftPanel 宽度用 root.width 的教训在**纵向同样成立**。正确写法 = 从窗口属性推导可用空间：`readonly property real colAvailH: root.height - 32`（外层 ColumnLayout 只有顶栏 32 + fillHeight 主布局两项，顶栏高改档须同步此常数与 main.cpp setTitleBarHeight）。
- **Text 没有 `selectByMouse`**（那是 TextEdit 的属性，2026-11-13 设置页路径可复制首例）：写上去即 "Cannot assign to non-existent property" 加载失败，qmllint 5.12 查不出内建属性缺失（与 textureSize 同类，只有探针/真启动裁决）。只读可复制文本用 `TextEdit { readOnly: true; selectByMouse: true; wrapMode: TextEdit.WrapAnywhere }`。**冒烟 stderr 必须 grep "Binding loop|Cannot assign|qrc:" 全量**——本轮两项都是既有 grep 模式才抓到的。
- **clip 与 rotation 禁止同一 Item**（2026-10-23 姿态仪仿真溢出首例）：clip 在 Item 自身坐标系裁剪后才随 Item 整体旋转，rotation 一转裁剪框跟着转出目标区域——矩形窗旋转 45° 时边缘中点外溢可达 ~0.2×边长，固定遮罩环盖不住。须拆两层：外层只 clip 不旋转，内层只做旋转/平移变换（AttitudeIndicator 与 DronePFD 姿态层即此结构）。
- **Q_INVOKABLE 给 QML 返回自定义 QObject\* 派生指针，返回类型必须写 QObject\***（2026-10-27 地图多机标记首例）：QML 引擎不认前置声明类型，`Q_INVOKABLE VehicleState*` 启动后每次调用报 "Unknown method return type: VehicleState*"（qmllint/契约测试全查不出，只有冒烟 stderr 裁决）；且该前置声明下连 `static_cast<QObject*>(v)` 头文件内联都编不过（向上转型需完整类型）——实现放 .cpp，头文件只留声明。QML 侧拿 QObject\* 后属性绑定照常。另：绑定链里的 Q_INVOKABLE 结果若可能为 null/undefined（对象回收竞态），消费必须经 `Boolean(...)` 归一，裸 `obj && obj.prop` 会把 undefined 漏给 bool 属性报 "Unable to assign [undefined] to bool"。
- **Q_INVOKABLE 结果做绑定依赖的惯例**：按 id 取对象（`vehicleRegistry.vehicle(sysid)` 这类 Q_INVOKABLE）不建立依赖——delegate 内显式读一次 `vehicleCount`（NOTIFY vehiclesChanged）让上/下线驱动重取，之后属性随返回对象自身 NOTIFY 走。（多机机标层已随恒单机化删除，此惯例保留给未来按 id 取对象的场景。）
- **Canvas 高清晰度用 canvasSize 放大，5.12 没有 textureSize 属性**（2026-10-27 VehicleIcon 首例）：textureSize 是 5.15+ 引入，写了即 "Cannot assign to non-existent property" 加载失败（qmllint 查不出内建类型属性缺失，启动/qmlscene 才裁决——qml.exe 对加载失败静默退出 2 不报错，**qmlscene.exe 才吐详细错误**）。5.12 高 DPI 清晰度做法：canvasSize = 逻辑尺寸×dpr + onPaint 里 clearRect（设备像素坐标）后 ctx.scale(dpr,dpr)。
- **QML 锚点只能锚父/兄弟，锚"侄子"非法**（2026-10-29 视频全屏按钮首例）：`anchors.right: someId.left` 若 someId 在兄弟容器（Row/RowLayout）内部，引擎启动即报锚定警告且锚定失效（互换态下按钮跑位）；qmllint/契约测试全查不出。**该警告经 qPrintable 编码转换后 stderr 显示为一串 '?' 乱码**，内容不可读——定位靠二分注释法（临时消息钩子把 message.toUtf8() 落盘也还原不了，损坏发生在 QML 引擎格式化阶段）。换行书写+分号多属性的 anchors 行出此类问题时先查目标 id 的真实层级。
- **对象自有属性遮蔽同名 context property，`prop: prop` 是自引用绑定环**（2026-10-29 SettingsPage.playback 首例）：组件声明了 `property var playback` 后，注入行 `playback: playback` 的 RHS 解析到**自己的属性**而非 C++ context property（自有属性 > context property），启动报 "Binding loop detected" 且环值 undefined 连带下游 bool 绑定报 "[undefined] to bool"——这是第 6 节"stub 走上下文链"坑的镜像（注入方向 context property 会被遮蔽）。修法 = root 层加中转属性（`readonly property var playbackController: playback`）再注入。**冒烟 stderr 校验必须 grep "qrc:" 全量**（只 grep "Failed|error" 会漏 Binding loop/锚定警告——两者既无 error 也无 Failed 字样）。
- **根层函数不能经子对象 id 限定调用**（2026-10-31 SettingsPage 首例，qmlscene 30 秒实证）：文档根定义的 `function f()` 是**根对象的成员**，`childId.f()` 抛 TypeError "not a function"——作用域链只救非限定名，不救限定访问。设置页"添加 UDP/断开"曾因此潜伏 5 天（点击即异常、端口不落盘），qmllint/契约/探针全查不出（探针只验加载期绑定，点击处理器不加载）。**根层函数一律非限定调用；子对象自有方法才可限定调用。**
- **下划线开头属性的 Connections handler 拼写不稳定，加载即失败**（2026-10-31 首例，qmlscene 探针实证）：`property int _xxxRev` 的隐式 handler 写 `on_XxxRevChanged`（下划线保留+后续大写）会报 "Cannot assign to non-existent property" **加载失败**（qmllint 查不出）；同文件里 `_trigger`+`on_TriggerChanged` 又是好的——归一化行为随上下文漂移，不可依赖。**规矩：需要进 Connections 隐式 handler 的属性一律不带下划线前缀**（`fcRouteRev` → `onFcRouteRevChanged`），数据属性保留 `_` 前缀无妨（不走信号映射）。加载失败只有真启动/qmlscene 裁决。
- **MavlinkLink 线上防劫持双闸**（2026-10-29 落地）：①锁定模式 = `MAVLINK_PEER` 环境变量（单源，最严）；②来源白名单 = 设置页"来源白名单"（appSettings 键 `mavlinkSourceWhitelistJson`，JSON 数组）→ main.qml 启动经 `linkManager.setUdpSourceWhitelist()` 套用全部 UDP 链路、新建 UDP 链路自动继承（LinkManager 存 `m_udpWhitelist`）。空表 = 自动学习（SITL 便利）；锁定优先于白名单（handleDatagram 先判锁定）。MAVLINK_PEER 主机名形态走 `QHostInfo::lookupHost` 异步解析（fromName 同步 DNS 卡主线程已退役），端口存挂起成员配对锁定。

## 7. 环境与进程坑（Windows）

- 所有 .ps1 用 **pwsh 7**（`$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe`），PowerShell 5.1 按 GBK 读 UTF-8 脚本直接解析爆炸。
- **管理员权限跑过的 PlanMap.exe 会锁住链接**（Permission denied / tasklist 可见但 taskkill 拒绝）——改完代码链接前先让用户关窗；僵尸进程（0 线程无窗口）不锁 exe 可直接构建。
- 看程序 stderr：`QT_ASSUME_STDERR_HAS_CONSOLE=1` + 重定向；中文乱码是 GBK/UTF-8 误读，用枚举码判断而非 errorString 文本。
- 真机接入：`MAVLINK_PEER=192.168.1.20` 锁定仅接受树莓派数据包（环境变量锁了 IP 时 127.0.0.1 全 drop，症状 rx=0 drop=N）。
- Windows 自动化点击验证两件利器：NCHITTEST SendMessage 直查窗口命中；临时挂 contentItem 级 TapHandler 打印命中链。**截图点击坐标先放大裁剪定位**，凭缩略图目测 y 轴普遍偏低 15-30px。
- FramelessHelper 的 HTCAPTION 拖动区是纯几何判定：全窗覆盖层的顶部交互按钮会被吞，须检查 setCaptionExcludeLeft/Right 豁免带。
- **QML 新引入 import 模块后必须重跑 deploy.ps1**（2026-10-22 罗盘换 Shapes 首例）：qrc 内嵌 qml 不经 windeployqt 扫描源目录就不会部署对应 QML 插件（如 QtQuick\Shapes），qmllint/契约测试全查不出（测试 offscreen 加载走 Qt 安装目录），只有真实启动报"模块未安装"才裁决——新增 import 后冒烟前先 deploy。
- 树莓派远端（图传/数传调试）：plink/pscp + 固定 hostkey 指纹，`-batch` 必须配 `-hostkey`；sudo 密码禁止内嵌命令，root 操作写脚本让用户自跑。SSH 免密走 `ssh pi137`（~/.ssh/config 绑定专用免口令密钥 `id_ed25519_pi137`，直接 `ssh zf@192.168.137.91` 会失败——主密钥有口令保护）。
- 树莓派数传链路（2026-10-22 搭建）：飞控 USB（ArduPilot fmuv3，`/dev/serial/by-id/usb-ArduPilot_fmuv3_*`，115200）→ 树莓派 mavlink-router（源码 `~/mavlink-router`，meson 编译需加 `-Dsystemdsystemunitdir=/lib/systemd/system` 绕过缺 libsystemd-dev）→ UDP 双出口：电台网 192.168.1.100:14550（主，实测遥测流 ~3KB/s）+ 热点网 192.168.137.1:14550（冗余）。systemd 服务 `mavlink-router.service` 开机自启；重装/改配置重跑 `~/mavlink-router/install-mavlink-router.sh`（root，用户自跑）。GCS 侧 PlanMap 默认监听 14550，真机接入配 `MAVLINK_PEER=192.168.1.20`。
- **GCS 数传双后端（2026-10-23 串口直连落地）**：UDP 监听或串口直连二选一（8N1 无流控固定，设置页数传链路节配置，键 `mavlinkTransport`/`mavlinkSerialName`/`mavlinkBaud`/`mavlinkAutoConnect`）。自动识别走独立 worker 线程试探 115200/57600（串口枚举绝不能进主线程——USB CDC 驱动会挂死 GUI）；串口恢复失败自动回退 UDP 且**不改写设置**（下次启动仍按串口恢复）；首次连上主动请求遥测流（旧 `REQUEST_DATA_STREAM` + 新 `SET_MESSAGE_INTERVAL` 双路径）。配置语义与回退规则详见 README 5a，勿在本文件重复展开。测试工程 tests.pro 故意不链 serialport，`serialAvailable=false` 覆盖 QML 串口档隐藏分支——串口 C++ 新逻辑要保证无串口形态可编过。

## 8. 改动自检清单（提交前）

- [ ] qmllint 退出码 0
- [ ] 全量测试退出码 0（含新功能同步的契约断言）
- [ ] 涉及 QML 加载路径：真实启动冒烟通过
- [ ] 新组件：qmldir + qml.qrc + qmake 三件套齐
- [ ] 颜色/字号/间距/圆角全部走 Theme 令牌，无新硬编码
- [ ] 动效 ≤240ms OutCubic 且只传达状态
- [ ] 深/浅/柔雾三主题 + 窄右栏（<600px 回流档）可读不溢出
- [ ] 安全项：解锁门禁、安全条可见性、Accessible 语义未被破坏
- [ ] 改了"规矩"（约定/流程/坑）：本文件与 README 已同步
