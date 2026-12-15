# B0 测试基线（测试侧）

> 范围：`PlanMap/tests/`（16 个测试类、约 6.9k 行）。
> 目的：在 QML 拆分前把"现状"固化成可比对基线，并把 `tst_mapqml.cpp` 的源文本断言按类别、按界面块、按拆分敏感度排好迁移顺序。
> 本轮不改业务代码、不改测试代码；本文是唯一新增文件。
> 证据边界：**本环境（Linux 沙箱）没有 Qt/qmake，所有 QtTest 结论均来自静态阅读 + 断言语义模拟，未实际执行测试**。第 7 节给出在 Windows 机器上落地的验证方式。

---

## 0. 结论摘要

1. **规模比团队认知更大**：`tst_mapqml.cpp` 共 21 个用例、**624 条断言**，其中 **391 条锚定 `qml/main.qml`**（不是"约 320 处"），233 条锚定组件文件。形态上 **600 条是源文本判定**（`contains` 为主，另有 `.count()`、`!contains`、文件存在性、1 条正则），24 条是文件打开与运行时探针断言（`qml.open`、`component.isReady`、`obj->property`）。
2. **真正的阻塞不是"断言太多"，而是三种耦合**：跨块计数（46 条）、`root.*` 作用域前缀（391 条中大量）、多行缩进快照（3 条）。前两类会在拆分时"红得没有信息量"，第三类会把纯缩进调整当成回归。
3. **比变红更危险的是静默变绿**：52 条负向/归零守护（44 条 `!contains` + 8 条 `count == 0`）只扫 `main.qml`，代码搬进组件后守护目标消失但仍显示通过；其中 **43 条的目标字面量在当前全库已不存在**，属于"守着一个已删除的对象"。拆分后必须改为全库扫描。
4. **拆分预演（模拟）**：把单块搬到组件、测试不改，红用例 4～12 个/块，最重的是右栏页签块（12 个用例红、79 条断言失败）与根函数区（10 个用例红、53 条断言失败）。
5. **已有 2 个用例是行为级范本**（`themeSingletonLoadsAndSwitches`、`settingsPageLoadsAndApplies`），证明"QQmlEngine + stub context property + 真例化"在本工程可行，应作为迁移模板。
6. **README 第 6 节的基线数字已过时**：写的是 15 类 214 项、MapQml 13 项；实际 16 类（缺 SrtReceiver）、MapQml 21 个用例。B0 必须用实测 Totals 覆盖它。
7. **最大覆盖缺口**：控制门禁的**逐动作**判定（arm/disarm/takeoff/rtl/land/mode）、告警分级规则、ETA/串口格式化、视频悬浮状态机、布局断点——这些只有源文本断言，C++ 侧零覆盖（`FlightControl` 只暴露全局 `canControl/blockReason`）。这类改造收益高于"把 contains 换成另一种 contains"。

---

## 1. 清点：现有测试体系

### 1.1 运行架构

| 项 | 事实 | 依据 |
|---|---|---|
| 形态 | 单可执行 `planmap_tests`，自定义 `main.cpp` 逐个 `QTest::qExec` | `tests/main.cpp` |
| 选类 | 环境变量 `PLANMAP_TEST_CLASS`（未设置=全跑）；未知类返回 1 | `main.cpp:54,73` |
| 应用对象 | `QGuiApplication` + 默认 `QT_QPA_PLATFORM=offscreen` | `main.cpp:50-52`（注释记录了 QCoreApplication 下 `QQuickControl` 创建期 0xC0000005） |
| 退出码 | `g_status \|= qExec(...)` 按位或累加 → **只能判"是否全绿"，不能当失败数**（README §6 的"exit code = 失败数"不成立：两类各失败 2、3 条时结果为 `2\|3=3`） | `main.cpp:39` |
| 结果捕获 | 本环境 stdout 被吞，须 `-o "<file>,txt"` 落盘（逗号在引号内） | README §6、AGENTS §3 |
| 源文本来源 | `RESOURCES += ../qml.qrc`，测试读 `:/qml/...`，**读的是编译进二进制的旧副本** | `tests.pro:98` |
| 工具链 | Qt 5.12.12 / MinGW 7.3 64-bit，`qmake + mingw32-make`，路径硬编码 `D:\Qt` | `tools/run-tests.ps1:37-42` |
| 默认策略 | 先清空 `build-tests\` 全新构建（防 mtime 倒退导致假绿） | `run-tests.ps1:48-51` |

> 直接后果（B0/B1 必须固化）：**任何 `qml/` 下的改动（含拆分为新文件、改 qml.qrc）都必须重建测试二进制**，否则跑的是旧嵌入文本 → 假绿。AGENTS.md 已记录该坑。

### 1.2 逐类清单

| 测试类 | 文件(行) | 用例 | 被测目标 | 运行依赖 | 覆盖性质 |
|---|---|---|---|---|---|
| TestSmoke | `tst_smoke.cpp` (42) | 2 | MAVLink 头可用、心跳打包往返 | 无 | 编译期/协议冒烟 |
| TestMavlinkLink | (293) | 14 | UDP 收发、字节流拆包、CRC 丢弃计数、peer 锁（含 `MAVLINK_PEER`） | **localhost UDP**、`qputenv` | 行为级 |
| TestVehicleState | (838) | 35 | 遥测字段解析/单位/哨兵/超时失效/航迹/多电池 | 无 | 行为级（最厚） |
| TestVehicleRegistry | (216) | 11 | 多机注册、当前机、过期清理、机队快照 | 无 | 行为级 |
| **TestMapQml** | (1574) | **21** | **QML 源文本契约（624 断言）** | qrc、QML 模块、QQmlEngine（2 个探针） | **文本级为主** |
| TestFlightControl | (547) | 22 | 门禁、255-190 发送、ACK 超时重发、模式确认 | 无（多为直调 handleDatagram） | 行为级 |
| TestMissionControl | (855) | 28 | 上传/下载/清除/设置当前航点状态机 | 无 | 行为级 |
| TestParameterControl | (609) | 21 | PARAM 批量读、写入校验、切换机中止 | 无 | 行为级（**QML 未消费**） |
| TestTileDownloader | (76) | 4 | 瓦片范围/钳制/估算/内容校验 | 无 | 行为级 |
| TestChartExporter | (168) | 8 | profile/CSV 落盘、消毒、注入防护 | **QTemporaryDir + `PLANMAP_EXPORT_DIR`** | 行为级 |
| TestRtspClient | (242) | 7 | RTSP 握手/Digest/SDP/交织帧/超时 | **localhost TCP（mock server）** | 行为级 |
| TestRtpSession | (177) | 9 | 序号/丢包/回绕/重复/码率窗 | 无 | 行为级 |
| TestRtpDepacketizer | (265) | 10 | H.264/H.265/AAC 分片重组 | 无 | 行为级 |
| TestAvDecoder | (146) | 4 | 解码器打开、H.264 环回、H.265 可用、垃圾帧 | **FFmpeg**（缺失时 `QSKIP`/桩分支） | 行为级（条件） |
| TestVideoController | (134) | 4 | TCP 握手、断流重连、URL 拒绝、停止 | localhost TCP | 行为级 |
| TestSrtReceiver | (28) | 2 | 停止前安全、连接失败上报 | **FFmpeg**（`#ifdef HAVE_FFMPEG`） | 行为级（条件） |

- 静态推导用例总数 **202**；QtTest 每类自动 `initTestCase/cleanupTestCase` 共 2 项 → **预计 234 项**。该数字必须用落盘 Totals 校准后冻结（不要沿用 README 的 214）。
- `tests.pro` 链接 `core gui network testlib qml`，**未链接 quick**；但两个探针 `import QtQuick 2.12`，靠已安装 Qt 的默认 import 路径（`QLibraryInfo::Qml2ImportsPath`）加载 QtQuick 插件。搬到容器/CI 时必须 `windeployqt` 或设 `QML2_IMPORT_PATH`，否则探针用例会以"module not installed"失败。
- `tests/main.cpp` **没有** `setOrganizationName/setApplicationName`（主程序 `src/main.cpp:208-209` 有）。当前无碍（没有用例实例化 `Qt.labs.settings`），但未来若做"加载 main.qml 的整窗探针"，`QSettings` 会初始化失败并刷警告——B0 阶段建议补上，属环境对齐而非放宽断言。

### 1.3 环境条件汇总

| 条件 | 必需性 | 影响 |
|---|---|---|
| Qt 5.12.12 + MinGW 7.3（Windows x64） | 硬 | 构建脚本硬编码 `D:\Qt`；沙箱无 qmake |
| offscreen QPA | 硬 | `QGuiApplication` 必需；不弹窗、CI 友好 |
| QtQuick QML 模块在 import 路径 | 硬（2 个探针） | 缺则 `settingsPageLoadsAndApplies` 失败 |
| FFmpeg（`HAVE_FFMPEG`） | 软 | 缺失时 AvDecoder/SrtReceiver 走桩/`QSKIP`，全量项数 -3 左右 |
| localhost UDP/TCP | 软（仅 4 类） | 无网络命名空间限制即可；不访问外网 |
| `PLANMAP_EXPORT_DIR` | 软 | ChartExporter 落盘目录 |
| Qt 源码可移植性 | — | 被测源码无 Windows 专有依赖（`framelesshelper` 未编入测试）；移植到 Linux CI 的阻塞点只有脚本路径与 Qt 5.12 供应 |

---

## 2. `tst_mapqml.cpp` 断言画像

### 2.1 规模（静态计数，脚本可复现）

- 用例 21 个；`QVERIFY` 546 + `QVERIFY2` 78 = **624 条**。
- 锚 `main.qml`：**391 条**；锚组件/资源：**233 条**（另有 2 条为探针 qrc 路径字符串，不参与源文本判定）。
- 可被脚本完整复刻的源文本判定：**600 条**（基线 0 失败）；剩余 24 条为 `qml.open/isReady/obj->property` 等运行时断言。
- `qmlSource` 读到 **23 个** qrc 文件；另有 6 处用 `QFile` 直接打开 `:/qml/main.qml`。

### 2.2 按类别

| 类 | 条数 | 占比 | 锚定的是什么写法 | 对应界面能力 | 行为级可替代性 |
|---|---|---|---|---|---|
| A 数据绑定/表达式 | 221 | 35.4% | `root.vehicle.xxx`、`valid: root.vehicle ? … : false`、`model:`、`samples:` | 遥测呈现、仪表有效性、曲线绑定 | **高**（探针注入属性断言） |
| D 逻辑函数/属性声明 | 105 | 16.8% | `function requestControl(action, mode)`、`property bool videoFloating: false` | 控制门禁、悬浮状态机、派生值 | **最高**（下沉 C++/JS 单例后直接单测） |
| C 文案/标示 | 57 | 9.1% | `text: "目标模式"`、"无数据"、"时间线（最近 50 条）" | 空态、告警文案、页签标签 | 中（保留，改锚点） |
| F 实例/出现次数 | 46 | 7.4% | `count("RingGauge {") == 5`、`count("arcSpan: 0.75") == 4` | 仪表簇构成、页签数、弹窗动效数 | **高**（`findChildren` 计数） |
| K 负向守护 | 45 | 7.2% | `!contains("HeadingTape {")`、`!contains("#1F38BDF8")` | 退役守卫、令牌零残留 | 中（改全库扫描；另有 8 条 `count == 0` 归零守护计入 F 类） |
| B 布局几何 | 31 | 5.0% | `columns: … > 860 ? 5 : …`、`controlPanel.width < 600 ? 2 : 6` | 五卡回流、PFD 断点 | **高**（改纯函数 + 设宽断言） |
| G 令牌/样式/动效 | 32 | 5.1% | `Theme.hudSky`、`duration: 240; easing.type: Easing.OutCubic` | 主题令牌、动效预算 | 中（全库扫描 + 表驱动） |
| E 组件实例化 | 33 | 5.3% | `id: vehicleMarker`、`GpsStatusBadge {` | 机标/Home/徽章/仪表挂载 | 高 |
| H 资源登记 | 2 | 0.3% | `qmldir` 行、`ring.frag` 路径 | 组件注册/着色器 | 保留（低成本） |
| P0 前置 | 52 | 8.3% | `qml.open(...)`、`!source.isEmpty()` | 测试自身可用性 | 保留（无害） |

> 注：`P0` 与其余类互斥（同一断言只归一类）。本表按**语义**归类（一条 count 断言可能同时是"实例计数"和"归零守护"）；若按**语句形态**统计则为：`contains` 468、`!contains` 44、`.count()` 42（含 8 条 `== 0`）、`isEmpty` 存在性 45、正则 1、运行时探针 24。

### 2.3 按界面块（`main.qml` 6219 行的 15 个块）

| 块 | 行段 | 行数 | 被锚断言 | 密度(/百行) | 说明 |
|---|---|---|---|---|---|
| B1 根属性/函数 | 1-608 | 608 | 74 | 12.2 | 控制门禁、告警模型、Connections、尺寸令牌 |
| B2 地理/格式化函数 | 609-768 | 160 | 20 | 12.5 | `modeCn`/`rssiPercent`/`missionEtaText`/`healthSummary` |
| B3 曲线采样/设置 store/排版接线 | 769-1408 | 640 | 48 | 7.5 | `appSettings`、`chartAltFields`、`ekfCellDefs`、`batteryBars` |
| B4 顶部状态栏 | 1409-1855 | 447 | 53 | 11.9 | 徽章、图传组、告警条、系统按钮 |
| B5 右栏视频区 + 4 环 | 1856-2091 | 236 | 18 | 7.6 | `rightTopArea`、`videoDataLeft/Right` |
| B6 PFD 常驻仪表 | 2092-2286 | 195 | 15 | 7.7 | THR/ASPD/V-S 竖条、姿态仪、GND/ALT 带 |
| B7 决策行 | 2287-2352 | 66 | 3 | 4.5 | 罗盘/电池/环/链路 |
| **B8 右栏四页签** | 2353-3920 | 1568 | **79** | 5.0 | 详情五卡、曲线页、航线页、控制页 |
| B9 机群侧栏 | 3921-3937 | 17 | 5 | 29.4 | `FleetPanel` 实例化（组件本体已外置） |
| B10 地图容器 | 3938-4513 | 576 | 12 | 2.1 | 瓦片、航点、Home、机标、工具 |
| B11 视频容器 | 4514-4902 | 389 | 24 | 6.2 | 悬浮拖拽、HUD 叠层 |
| B12 全屏安全条 | 4903-5126 | 224 | 4 | 1.8 | 告警+解锁状态+解锁按钮 |
| B13 设置页实例 | 5127-5164 | 38 | 8 | 21.1 | `SettingsPage` 挂载与 store 注入 |
| B14 告警/遥测字段 | 5165-5258 | 94 | 6 | 6.4 | `alarmModel` 字段、致命告警知悉 |
| B15 对话框群 | 5259-6219 | 961 | 22 | 2.3 | 航线/图传/离线包/退出/曲线配置/存档 |

> 密度含义：迁移一个块要改的断言数 ∝ 断言数；但**改造成本 ∝ 断言数 × 断言类型**（B1/B4 多为逻辑与绑定，B8 多为结构，B5/B6 多为计数）。

---

## 3. 拆分最先失败的断言（三层）

> 方法：用真实文件内容模拟 `contains/count/isEmpty/!contains` 语义，基线 **21/21 通过**（说明解析可信）。下面是"把某块原样搬到新文件、测试不改"的模拟结果；数字是**预演值，非实测**。

### Tier 0：先崩（与语义无关，纯位置/缩进）

| 断言 | 位置 | 崩的原因 |
|---|---|---|
| `id: videoHintBox\n                visible: … && !videoStream.streaming` | `tst:1185` | 多行 + **硬编码 16 空格缩进**；换父/提层即失败 |
| `border.color: activeFocus ? Theme.accent\n                              : …` | `tst:1193` | 同上（30 空格对齐） |
| `visible: videoImage.source == "" && !rightTopArea.videoCollapsed\n                     && !root.videoFullscreen` | `tst:1199` | 同上 |
| `columns: detailFlick.width > 860 ? 5 : …` | `tst:258` | 单行但依赖 `detailFlick` 这个 id 留在同一文件 |

### Tier 1：跨块计数（46 条，11 个用例）——拆分后"红得没有信息量"

按"出现位置跨越的块数"排序（越靠前越先炸）：

| 字面量 | 期望 | 实际 | 跨越块 | 敏感度说明 |
|---|---|---|---|---|
| `font.pixelSize: Theme.fontBody` | ≥35 | 37 | B1/B11/B14/B8（4 块） | **余量仅 2**，搬走任一块即破 |
| `font.pixelSize: Theme.fontCaption` | ≥10 | 13 | B4/B8/B15（4 块） | 余量 3 |
| `enter/exit: PopupEnterTransition/ExitTransition` | ==11 | 11 | B4/B8/B12/B15（4 块） | **精确等值**，任何弹窗外移即破 |
| `font.pixelSize: Theme.fontHeading` | ≥10 | 10 | B8/B11/B15（3 块） | **余量 0**，最脆的单条 |
| `color: Theme.overlayDark` | ≥3 | 9 | B5/B11/B12（3 块） | 余量 6，尚可 |
| `RingGauge {` | ==5 | 5 | B5(4)+B7(1) | 视频区与决策行分属两块 |
| `ZoneBarGauge {` | ==3 | 3 | B6(2)+B7(1) | 同上 |
| `VerticalBarGauge {` | ==3 | 3 | B6 | 单块内，随块迁移 |
| `Layout.preferredHeight: root.gaugeSize` | ==7 | 7 | B6 | 单块内 |
| `arcSpan: 0.75` / `arcStart: 0.625` | ==4 | 4 | B5 | 单块内 |
| `DetailTabButton {` | ==4 | 4 | B8 | 单块内（出现两次断言） |
| `stretchRows/dividers: true` | ==5 | 5 | B8 | 单块内 |
| `armed ? "上锁" : "解锁"` | ≥2 | 2 | B1/B12 | 控制页 + 全屏安全条，跨两块 |
| `root.saveFleetVideoUrl(…)` | ==2 | 2 | B1/B15 | 函数 + 对话框 |
| ` ThemeCheckBox {` | ==3 | 3 | B1/B15 | 控制确认 + 两个对话框 |
| `videoContainer.dockNow()` | ==2 | 2 | B10 | 互换/全屏两处守卫同块 |
| `Theme.markerWhite` | ≥4 | 6 | B10 | 单块 |
| `samples: root.chartWindowedSamples` | ≥2 | 3 | B8 | 三图同块 |
| `Layout.minimumHeight: 180` | ==3 | 3 | B8 | 三图同块 |
| `visible: !root.contentSwapped && controlPanel.width >= 600` | ==2 | 2 | B5 | 左右两列 |

### Tier 2：块内锚定（391 条）——随块迁移，按块统计预估红用例

| 拆分块 | 红用例 | 断言失败 | 首个失败断言（模拟） |
|---|---|---|---|
| B15 对话框群（961 行→7 个 Dialog） | 8 / 21 | 25 / 600 | `videoStreamContract`：`id: videoUrlDialog` |
| B4 顶栏（447 行） | 10 / 21 | 22 / 600 | `telemetryDataBindings`：`root.vehicle.hdopValid` |
| B11 视频容器（389 行） | 4 / 21 | 25 / 600 | `videoStreamContract`：`image://video/` |
| B6+B7 仪表区（261 行） | 4 / 21 | 15 / 600 | `telemetryDataBindings`：`root.vehicle.homeBearing` |
| B8 右栏四页签（1568 行） | **12 / 21** | **79 / 600** | `flightControlUiContract`：`root.requestControl("takeoff")` |
| B10 地图容器（576 行） | 6 / 21 | 9 / 600 | `vehicleMarkerContract`：`id: vehicleMarker` |
| B1 根函数区（608 行） | 10 / 21 | **53 / 600** | `flightControlUiContract`：`function requestControl` |

> 注意 QtTest 语义：**用例内首个 `QVERIFY` 失败即 `return`**，后续断言不再执行。所以"一个用例 40 条断言"在拆分时会只报 1 条 → 失败信息被吃掉，这正是必须先把巨型用例拆小（M0.1）的原因。

### Tier 3：静默变绿（比红更危险）

- 52 条负向/归零守护全部以 `mainSrc/source.contains` 为范围。代码搬进组件后：
  - `!source.contains(" HeadingTape {")`、`count("spacing: 6") == 0`、`!contains("#1F38BDF8")` 等**仍然通过**，但已不再检查新文件；
  - 其中 **43 条的目标字面量在当前全库已不存在**（`HeadingTape {`、`title: "微气象流场"`、`Easing.OutQuad`、`spacing: 3/4/5/…`、`#2934D399`、`enter: Transition` 等），即"守着一个已删除的对象"；
  - 只有 `Canvas {` 一条会在 B10 拆分后立刻失去覆盖（真实 `main.qml` 里有 4 处 `Canvas {`，全库 4 处，均在 main.qml）。
- 结论：令牌守护的**正确性 = 扫描范围 ⊇ 代码所在范围**。拆分前必须把负向守护改为"全 qml 目录扫描"（M0.2），否则拆分等于给令牌漂移开后门。

---

## 4. B0 基线定义

### 4.1 覆盖范围（在册）

- **在册 16 类 / 202 用例（预计 234 项）**：`tests.pro` 中 `HEADERS+SOURCES` 全量，含条件编译类（AvDecoder/SrtReceiver）。
- **在册 QML 契约 21 用例**，作为"拆分前对照"单独登记断言条数 624（QtTest 只报用例级，必须自带断言计数脚本）。
- **不在册**（明确声明，避免误以为有覆盖）：
  - QML 运行时行为：除 2 个探针外，界面交互（点击/拖拽/键鼠/读屏）零覆盖；
  - 布局/回流/分辨率断点的实际几何结果；
  - 图传真实链路（RTSP/SRT 真实服务器）、真机 MAVLink；
  - ParameterControl 的 QML 消费（协议层 21 用例 ≠ 产品可见能力）；
  - 覆盖率/耗时/内存等指标（当前无采集）。

### 4.2 通过标准（硬指标）

| 指标 | 标准 | 采集方式 |
|---|---|---|
| 失败数 | **0** | `planmap_tests` 退出码 0（按位或，非计数） |
| 崩溃/超时 | 0 | 进程退出码 + 日志 |
| 用例数 | 与冻结快照一致（基线首次记录为准） | `-o "<file>,txt"` 的 `Totals:` 行 |
| 跳过 | 仅白名单：`tst_avdecoder.cpp:104`（无 H.264 编码器）、无 FFmpeg 时的桩口径 | `QSKIP` 行 |
| 稳定性 | 连续 3 次全绿（flaky=0） | 逐类跑 3 轮 |
| 环境一致性 | Qt 5.12.12/MinGW7.3、`QT_QPA_PLATFORM=offscreen`、无 FFmpeg 版本变更 | 构建日志 + 版本串 |
| 构建新鲜度 | **全新构建**（禁 `-Incremental`）做基线 | `run-tests.ps1` 默认行为 |

### 4.3 基线产物（建议提交，当前缺失）

```
PlanMap/tests/baseline/
  baseline-<date>.json     # 逐类 Totals + 用例名 + 断言条数 + 耗时
  baseline-<date>.md       # 差异说明（与上一版比：新增/删除/改名用例）
```
- 现存问题：`build-tests/` 被 `.gitignore` 排除，README 称"历次验收日志证据不要清理"，但仓库里实际没有基线文件 → **B0 的交付物必须是可提交的基线快照**，否则下一轮无从比较。

### 4.4 基线验收流程（需在 Windows 机器执行）

```powershell
# 1) 全新构建并全量跑，逐类落盘
pwsh -NoProfile -File tools\run-tests.ps1
$LASTEXITCODE   # 必须为 0

# 2) 逐类落盘（QtTest stdout 被吞，必须 -o）
build-tests\release\planmap_tests.exe -o "build-tests\results\TestMapQml.txt,txt"
# 其余 15 类同法；PLANMAP_TEST_CLASS 选类

# 3) 稳定性：同一份二进制连跑 3 次，比较 Totals
```
- 基线冻结后，任何一次全量必须与 `baseline-*.json` 的用例清单逐项对齐；**用例减少必须显式说明**（防止"删测试换绿"）。

---

## 5. 迁移顺序

### 5.1 原则

1. **先解耦测试，再动结构**（团队既定顺序）：M0 阶段零业务改动，只改"断言口径"与"用例粒度"。
2. **每次提交必须"红可归因"**：拆分提交里出现的红，必须是"文件位置变了"，不能混入语义变化。
3. **不许用放宽标准换绿**：`==5` 改 `>=3`、`contains` 改 `count>=1` 都属于降标，必须走"替代断言 + 语义等价依据"（如 `findChildren` 计数替代 `source.count`）。
4. **负向守护只许收紧不许放空**：改全库扫描是收紧；删掉或改成只扫 main 是放空。

### 5.2 阶段表

| 阶段 | 动作 | 动到的文件 | 绿判据 | 风险 |
|---|---|---|---|---|
| **M0.1** 用例粒度 | 21 个巨型用例按能力拆成小用例（断言内容一字不改，只搬移 + 改名）——**已执行：拆成 88 个，见 [test-refactor-m0.md](test-refactor-m0.md)** | `tst_mapqml.cpp` / `tst_mapqml.h` | 624 条断言逐条仍在、全绿 | 极低；收益是失败定位从"1 条"变"全部" |
| **M0.2** 扫描范围（**已执行**：27 条全库 + 5 条 main 系） | 新增 `qmlSources()`（`QDir(":/qml").entryList(..., QDir::Files|Recursive)` 汇总）替换负向守护的 `mainSrc` | `tst_mapqml.cpp`（新增 1 个 helper） | 52 条守护仍需通过；人为在组件里加 `spacing: 6` 必须变红（自测） | 低；`QDir` 对 qrc 目录可用 |
| **M0.3** 计数参数化（**已执行**：28 行 `kLineageCounts`） | 46 条计数改为"按组件文件 + 期望计数表"（`kRingGauge.count = 5` 之类），或直接改为探针 `findChildren` | `tst_mapqml.cpp` | 与现状等价 | 中；需逐个确认"这个 5 是什么意思" |
| **M1** 逻辑下沉 | ① 逐动作门禁下沉 `FlightControl`（`canArm/canDisarm/canTakeoff/canRtl/canLand/canMode` + `disabledReason(action)`）；② ETA/`rssiPercent`/`fmtDistance`/`fmtHms`/`modeCn` 集中到 `js/` 单例；③ 告警规则抽 `AlarmPolicy` | `src/control/flightcontrol.*`、`qml/js/*`、`qml/main.qml` 绑定化简 | 新增约 15 条 C++/JS 单测；`tst_mapqml` 对应 105 条 D 类断言删到 <40 条 | **中高**：动业务代码，需与构建/开发协同排期 |
| **M2** 组件探针 | 每个组件落地一个"注入属性 → 断言输出"的探针（模板见 `settingsPageLoadsAndApplies`） | `tst_mapqml.cpp` 或新 `tst_components.cpp` | 替代 233 条组件 contains | 中；stub 名要与 `main.cpp` 的 context property 严格对齐 |
| **M3** 布局策略纯函数 | `layoutColumns(width)`/`gaugeSize(width)`/`chartHeight(...)` 抽纯函数，测函数 + 一处绑定 | `js/LayoutPolicy.js`、`main.qml` | 替代 31 条 B 类 | 中；要防"纯函数与 QML 实现漂移"（可加一条 contains 兜底） |
| **M4** 令牌/动效全库扫描 | 表驱动：禁用字面量清单、允许令牌清单、动效档位表，全库扫描 | `tst_mapqml.cpp` 或 `tests/tst_tokens.cpp` | 替代 77 条 G/K 类 | 低 |
| **M5** 文件拆分 | 按 §5.4 顺序拆 | `qml/`、`qml.qrc`、`qmldir` | 拆分 PR 只允许"锚点重定向"类红→绿 | 高；必须 M0 全部完成后再动 |

> M1 排期建议：先做 ①（控制门禁）——它是**安全关键**且 QML 里的 `controlActionEnabled` 与 C++ `FlightControl` 已有 `ensureArmed/ensureGps` 等重复判定，下沉同时消除双实现漂移。

### 5.3 逐类别替代思路（可直接照做）

| 类 | 现状 | 替代 | 具体写法 |
|---|---|---|---|
| A 数据绑定 221 | `source.contains("valid: root.vehicle ? … : false")` | 探针注入 | 例化组件 → `setProperty("valid", false)` → 断言遮罩文案/`Accessible.name`；不再关心写法 |
| D 逻辑函数 105 | `contains("function controlActionEnabled(action)")` | C++ 接口 | `FlightControl::takeoff()` 前置条件用 `canTakeoff` 暴露 → `tst_flightcontrol` 断言"未 GUIDED 时 false + reason 文案"，复用现有 22 用例的 harness |
| F 计数 46 | `source.count("RingGauge {") == 5` | 实例计数 | 探针里 `findChildren<QObject*>("...")` 或 `Repeater.count`；组件需加 `objectName` 或按类型统计 |
| K 负向 45 | `!mainSrc.contains("spacing: 6")` | 全库扫描 | `for (path : allQml()) QVERIFY2(!text.contains(bad), path)` — 失败信息带文件名 |
| B 布局 31 | `contains("controlPanel.width < 600 ? 2 : 6")` | 纯函数 + 设宽 | `layoutColumns(599)==1/2`、`(600)==6`；QML 侧保留一行绑定断言防漂移 |
| G 令牌/动效 77 | `contains("duration: 240; easing.type: Easing.OutCubic")` | 表驱动 + 全库 | 正则 `duration:\s*(\d+)` 提取，统一断言 ≤240 且 `OutCubic`；比 `count(字符串)==3` 更抗重排 |
| C 文案 57 | `contains("无数据")` | **保留** | 文案是契约本身，只把锚点从 main.qml 改到所属组件 |

### 5.4 拆分顺序与前置条件

| 序 | 块 | 原因 | 前置 |
|---|---|---|---|
| 1 | B15 对话框群 → 7 个 Dialog 组件 | 边界最清晰（无布局参与）、961 行、只影响 8 个用例 | M0.1/M0.2 |
| 2 | B4 顶栏 | 纯展示 + 2 个信号出口；探针化成本低 | M0.2、M2 模板 |
| 3 | B6+B7 仪表区 | 计数断言密集，需 M0.3 先做参数化 | M0.3 |
| 4 | B11 视频容器 + 悬浮状态机 | 状态机价值最高（`videoFloating/Docking/DragOverDock`），适合行为探针 | M2 |
| 5 | B5 右栏视频区 | 依赖 B11 的挂载点约定 | M2 |
| 6 | B10 地图容器 | 瓦片/航点/机标耦合紧，注意 `Canvas {` 守护 | M0.2 |
| 7 | B8 右栏四页签 | 最大、断言最多（79），最后拆 | M1/M2/M3 完成 |
| 8 | B1/B2/B3 根函数区 | 依赖 M1 下沉；拆完 main.qml 才可能 <1000 行 | M1 |

---

## 6. 本轮改动说明

- **未改任何业务代码或测试代码**，未新增 `.qml`/`.cpp`。
- 新增文件：本文件（`docs/test-baseline-b0.md`），用于固化基线与迁移方案。
- 分析用脚本（模拟器）留在沙箱 `/tmp/sim_split.py`，**未入库**：它只是评估手段，入库会变成需要维护的工具；如需复现，按其算法重写约 80 行（解析 `QVERIFY` 语句 → 目标变量→qrc 路径 → 在模拟文件集上求值）。

---

## 7. 证据与验证方式

### 7.1 结论来源标注

| 结论 | 来源 |
|---|---|
| 用例数、断言数、类别分布、块映射、跨块敏感度 | **静态阅读 + 脚本计数**（可复现） |
| 拆分后红用例/失败断言数（§3 Tier2） | **模拟**（以真实文件内容求值，基线自检 21/21 通过；非实测） |
| QtTest 行为（首个 QVERIFY 失败即 return、`-o` 落盘、退出码） | 静态阅读 `tests/main.cpp` + README/AGENTS 记录 |
| "沙箱不能跑测试" | **实测**：`qmake -v` 不存在、`/usr/lib/x86_64-linux-gnu` 无 Qt 库 |

### 7.2 在 Windows 机器上的验证清单（B0 落地）

1. 全新构建 + 全量跑：`pwsh -NoProfile -File tools\run-tests.ps1`，退出码 0。
2. 逐类 `-o "<file>,txt"` 落盘，抄录每类 `Totals:`，与 §1.2 的静态推导比对（重点校准 202 vs 实际、AvDecoder 6/3 口径、是否缺 SrtReceiver 记录）。
3. 连跑 3 次确认无 flaky；记录总耗时。
4. 拆分预演校验：单独提交一个小实验（如把「退出确认对话框」搬到 `components/ExitConfirmDialog.qml`，"不改测试"），观察红点是否落在 §3 表里的位置——若实测与预演不一致，先修预演再谈拆分。
5. §7.2 第 4 步的回滚：实验用独立分支，不合入。

### 7.3 本环境可做的静态校验（已做/可重复）

- 断言 ↔ `main.qml` 行号映射（本文件 §2.3、§3 的全部数字）；
- 禁用字面量全库 grep（§3 Tier3 的 43 条）；
- `qml.qrc` / `components/qmldir` / 实际文件三者一致性（当前：`qrc` 登记 32 个文件 = `main.qml` + 28 个组件（含 `Theme` 单例）+ `qmldir` + `TimeFmt.js` + `ring.frag`，与磁盘完全一致；`qmldir` 28/28 已登记；`DashboardPage.qml` 已删且被 2 条"必须不存在"守护覆盖）。

---

## 8. 待决事项（需与构建/开发对齐）

1. **M1 是否授权改 C++ 接口**（`FlightControl` 增 `can*`）——这是把 105 条 D 类断言换成真覆盖的唯一路径；若本轮不做，拆分后这些断言只能"搬家不升级"。
2. **ParameterControl 的 QML 消费**要不要进 B0 之后的 B2：21 个用例覆盖了一个界面上不存在的层。
3. **B1 构建门禁**需要构建工程师配合的点：`tst_mapqml` 断言条数统计、用例清单快照比对、qmllint 步骤（`qmllint` 只在 Qt 环境可用）。
4. 是否接受把 `qmlSources()` 全库扫描做成测试内 helper（M0.2）——这是唯一能防止"拆分给令牌守护开后门"的低成本手段。
5. README §6 的基线数字需要更新（16 类 / 实测项数 / MapQml 21 用例 / 624 断言）。
