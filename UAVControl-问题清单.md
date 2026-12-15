# UAVControl（PlanMap）问题清单

> 依据：只读代码与配置（本地快照 `8eabb73`，默认分支 `feature/draw-control-refactor`），未做任何修改。
> 口径：**P0** = 直接阻碍增量改造或让交付不可信；**P1** = 显著抬高改造成本或埋回归风险；**P2** = 工程卫生。
> 每条给出：问题 → 位置（文件:行）→ 影响 → 修复方向。行号可用文末复核命令重查。

---

## 汇总（按严重程度排序）

| 编号 | 问题 | 类别 | 位置 |
|---|---|---|---|
| **P0-1** | `main.qml` 6219 行单体，单对象 154 个成员 | 架构 | `qml/main.qml` |
| **P0-2** | 契约测试锚定源码文本（324 处 contains），锁死重构 | 测试 | `tests/tst_mapqml.cpp` |
| **P0-3** | 安全相关规则（告警阈值/分级/门禁）写在视图层 | 架构 | `qml/main.qml:400-500` 等 |
| **P0-4** | 构建强绑定单机路径 + 无 CI + qmllint 未自动化 | 构建/流程 | `tools/*.ps1`、`PlanMap.pro` |
| **P0-5** | 第三方二进制不入库且静默降级，构建/测试不可复现 | 依赖 | `PlanMap.pro:41-57` |
| **P1-1** | 三个控制类同构复制，含死声明与内联重复 | 架构 | `src/control/*` |
| **P1-2** | 瓦片 URL 模板 C++/QML 双写，图源无抽象 | 架构 | `main.qml:3998`、`tiledownloader.cpp:96` |
| **P1-3** | 死代码与半成品并存，误导改造范围 | 架构 | 见明细 |
| **P1-4** | 13 个无类型 context property，工具链失效 | 架构 | `src/main.cpp:253-311` |
| **P1-5** | 配置面分散、无 schema、无迁移 | 架构 | `main.qml:862-910` |
| **P1-6** | 仓库仅 1 个 commit，无基线可对照 | 流程 | `git log` |
| **P1-7** | 组件与主文件职责重叠（设置/机队/主题双写） | 架构 | `components/SettingsPage.qml` |
| **P1-8** | 全屏安全条与三列布局强耦合，无几何回归保护 | 架构/安全 | `main.qml:4914` |
| **P1-9** | 视频链路隐式状态机，测试覆盖与复杂度不匹配 | 测试/架构 | `src/video/videocontroller.*` |
| **P2-1** | 文档五处重复且存在断链 | 流程 | `docs/superpowers/...` |
| **P2-2** | `.gitignore` 与已跟踪文件矛盾 | 流程 | `.gitignore` |
| **P2-3** | 注释密度过高，决策散落三处 | 流程 | `qml/main.qml` |
| **P2-4** | 日志靠消息文本过滤，脆弱 | 架构 | `src/main.cpp:135-142` |
| **P2-5** | 死分支残留（恒 false 的开关仍带下游分支） | 架构 | `main.qml:1882` |
| **P2-6** | 构建目录兼部署目录，脚本无结构性护栏 | 构建 | `tools/build.ps1:48-81` |

---

## P0：直接阻碍增量改造

### P0-1　`main.qml` 6219 行单体

**位置**
- 文件总量：`qml/main.qml` 6219 行（占全部 QML 11122 行的 56%）。
- 单一根对象承载 **92 个 property + 62 个 function**（合计 154 个成员）。
- 结构块：顶层 `ColumnLayout` 1405–3938（约 2530 行）→ `rightPanel` 1857–3924（约 2060 行）；同级平铺 `mapContainer` 3940、`videoContainer` 4528、`fullscreenSafetyBar` 4914、`SettingsPage` 5135；另有 6 个 `Dialog`（5266/5493/5642/5873/5936/6083）、7 个 `Timer`（1057/1248/1326/1352/4027/4128/5158）、4 个 `ListModel`（1227/5171/5199/5253）。
- 职责混合：瓦片网格渲染（3940–4040）、航线编辑器（1089–1160）、控制门禁与确认流（237–400）、告警规则（400–500）、图传浮窗/停靠动画（4528–4910）、离线包下载编排（5660–5860）。

**影响**
- 任何单点改动都要在 6k 行上下文里做，评审无法界定影响面；多人并行必然冲突（同一文件同一区域）。
- 状态散落在根对象上（92 个 property），组件间靠隐式 id 引用互通，**没有可测试的边界**。
- 与 P0-2 叠加后形成死锁：想拆 → 测试红；不拆 → 复杂度继续上涨。

**修复方向**：按 `MapView / TelemetryColumn / ControlPanel / VideoDock / MissionEditor / Alarms / dialogs` 切块，但**必须先完成 P0-2**。

---

### P0-2　契约测试锚定源码文本，锁死重构

**位置**
- `tests/tst_mapqml.cpp`：1574 行、21 个用例、624 条 `QVERIFY`，其中 **324 处是对 `:/qml/main.qml` / `:/qml/components/*.qml` 源文本的 `contains()`**。
- 只有 3 处是真正的运行时探针（`QQmlComponent`：802、1018、1086 行，用于 Theme 单例与 SettingsPage），**19/21 个用例是纯文本断言**。
- 断言直接绑定代码写法：`"function requestControl(action, mode)"`、`"flightControl.availableModes[currentIndex])"`（tst_mapqml.cpp:42-95）；**13 处是多行字面量拼接**，其中 **10 处带固定缩进**（如 1185–1187 行的 `"                visible: ..."`）。

**影响**
- 把一段 UI 从 `main.qml` 搬到新组件（行为完全不变）→ 断言变红。团队随后只有两种选择：放弃拆分，或随手改断言——**后者会摧毁测试公信力**，之后再也无法用它证明"没改坏"。
- 文本断言无法发现真正的语义错误（绑定环、类型缺失、作用域错），与 AGENTS.md 自述"qmllint 过 ≠ 能加载"叠加，等于**没有任何自动化能证明 QML 正确**。

**修复方向**：先做"断言口径迁移"——改为加载组件后断言**可观测结果**（属性值、信号、可见性、几何），文本断言只保留"禁止回归项"（如禁用色值黑名单）。这是所有结构改造的**唯一硬前提**。

---

### P0-3　安全相关业务规则写在视图层

**位置**
- 低电告警阈值 20% **硬编码且重复两处**：`qml/main.qml:454`、`459`；同级还有链路丢失/姿态超时/STATUSTEXT 严重度的 fatal-warn 分级（约 430–470 行）。
- 告警历史 diff（"出现/恢复"判定）与致命告警键集合维护：约 471–500 行。
- 控制门禁的用户可见理由与危险动作文案：`main.qml:237-400`（`requestControl` / `controlActionEnabled` / `controlActionDisabledReason` / `controlGateSummary`）。
- 航线编辑规则（追加/重编号/删除/距离/ETA）：`main.qml:1089-1160`。

**影响**
- 这些是**安全语义**（漏报低电、误判姿态超时、门禁理由与真实阻塞条件不一致），却只能被 P0-2 的文本断言覆盖，无法在 CI 做行为回归。
- 阈值不可配置、不可集中审计；改一个阈值要改两处（已实证重复）。

**修复方向**：下沉为 QML 单例（`AlarmService` / `MissionEditor`）或 C++ 服务，阈值集中为常量/配置项，视图只绑定结果。

---

### P0-4　构建强绑定单机路径、无 CI、qmllint 未自动化

**位置**
- Qt/MinGW 路径硬编码 **6 处**：`tools/build.ps1:36-37`、`tools/deploy.ps1:35-36`、`tools/run-tests.ps1:37-38`（`D:\Qt\5.12.12\mingw73_64\bin`、`D:\Qt\Tools\mingw730_64\bin`）。
- 平台守卫缺失：`PlanMap/PlanMap.pro:108` 的 `LIBS += -ldwmapi` 无 `win32:` 前缀；`src/core/framelesshelper.cpp:8` 无条件 `#include <windows.h>`。→ 非 Windows 构建必定失败。
- 无 `.github/`、无任何 CI 配置文件；`qmllint` **只在 AGENTS.md:46 作为人工步骤存在**，仓库内无脚本调用它（`grep -rn qmllint tools/` 为空）。

**影响**
- 改造没有回归网：目前"全绿"靠开发者本地手跑 `run-tests.ps1`，且需人工确认 ffmpeg DLL 在位、是否全新构建（否则假绿）。
- 换一台机器就要改 3 份脚本；新人环境成本高，直接抑制"多人协作改造"。
- 5.12 的 qmllint 本就能查的语法/括号问题也无人自动把关。

**修复方向**：脚本参数化工具链路径（环境变量/配置文件）→ `.pro` 补 `win32:` 守卫 → 建 Windows runner 最小 CI（构建 + 全量 QtTest + qmllint + 启动冒烟）。

---

### P0-5　第三方二进制不入库 + 静默降级，构建不可复现

**位置**
- `PlanMap/third_party/ffmpeg/` 被 `PlanMap/.gitignore` 排除；`PlanMap/third_party/openssl/bin/` 仅有 `放这里.txt` 占位。
- `.pro` 探测失败只打一行 `message()` 继续构建：`PlanMap/PlanMap.pro:41-47`（FFmpeg）、`51-57`（MAVLink）。
- 测试同款降级：`tests/tests.pro:22-29` → `AvDecoder` 用例自动 `QSKIP`；README 第 6 节明文记录"AvDecoder 6 项 / 桩口径 3 项"两种总量。

**影响**
- 新克隆**开箱不可运行**（OpenSSL 缺失表现为地图全白且无报错）；同 commit 在不同机器上**功能集与测试用例数都不同**。
- 改造前后的 A/B 对比可能比的是两套构建配置，基线不可信。

**修复方向**：依赖固定（版本 + SHA256 清单 + 一键拉取脚本），`HAVE_*` 缺失时的口径写入测试（断言"降级已明示"），并在 CI 上固定一套完整依赖。

---

## P1：显著抬高改造成本

### P1-1　三个控制类同构复制，且含死声明与内联重复

**位置**
- 同构骨架三份：`watchCurrentVehicle` 在 `flightcontrol.cpp:299`、`missioncontrol.cpp:655`、`parametercontrol.cpp:454`；`finishSuccess/finishFailure` 在 `flightcontrol.cpp:345/355`、`missioncontrol.cpp:674/685`、`parametercontrol.cpp:411-452`（拆分双份）；`m_enabled/m_busy/blockReason/m_targetSysid/m_targetComponent/m_vehicleConnections` 三份。
- 发送方 255/190 硬编码 **8 处以上**：`flightcontrol.cpp:277`；`missioncontrol.cpp:218/269/322/340/358`；`parametercontrol.cpp:167`。
- `MissionControl::selectTargetVehicle()` **只有声明（missioncontrol.h:162），全仓库无定义、无调用**——死声明；而四个入口各自内联重复目标刷新：`missioncontrol.cpp:106/159/199/254`。
- 语义同源但三种写法：Mission/Parameter 用 `selectTargetVehicle()`，Flight 用 `watchCurrentVehicle()` 内联。

**影响**
- 门禁/重发/收口三套规则各自演进，容易出现"一个类修了、另两个没修"的不一致（这正是安全类代码最怕的）。
- 新增控制类（如云台、围栏）会继续复制第四份。

**修复方向**：抽 `CommandServiceBase`（门禁链 → 目标选择 → 发送 → ACK 匹配 → finish 收口）；先补"三类的门禁行为一致"测试再动。

---

### P1-2　瓦片 URL 模板 C++/QML 双写，图源无抽象

**位置**
- QML：`qml/main.qml:3998-4001`（`webst0{srv}.is.autonavi.com` / `webrd0{srv}...`，子域轮换 `srv = (realTx + ty) % 4 + 1`）。
- C++：`src/map/tiledownloader.cpp:96-105` 同一模板第二份。
- 域名判定硬编码：`src/main.cpp:55`（`contains("autonavi.com")` 决定是否 PreferCache）。
- 作者已注明风险：`src/map/tiledownloader.h:17-19`"URL 必须与 QML 模板逐字符一致，否则缓存键不匹配，下载了显示层也读不到"。

**影响**
- 两处漂移的故障模式是**静默的**（离线包显示"下载完成"，地图仍空白），且排查成本高。
- 无法换图源/加第二图源/做 attribution，且瓦片源合规性无集中落点。

**修复方向**：模板单一真相（C++ 提供或配置项），QML 只取用；域名判定与缓存策略同源。

---

### P1-3　死代码与半成品并存，误导改造范围判断

**位置与实证**

| 对象 | 状态 | 位置 |
|---|---|---|
| `mainwindow.cpp/h/ui` | QtWidgets 时代残留，**未入 `.pro`** | `PlanMap/mainwindow.*` |
| `QFlightinstruments` | Git submodule 指针（mode `160000`），**无 `.gitmodules`、目录为空** | `third_party/QFlightinstruments` |
| `ParameterControl` | 协议/状态机完整、21 项测试，**QML 零消费** | `src/control/parametercontrol.*`；`grep -r parameterControl PlanMap/qml/` 为空 |
| `GeometryFileHandler` | C++ 完整，**QML 零消费** | `src/mission/geometryfilehandler.*` |
| `QT += sql` / `QT += positioning` | 声明但 `src/` 零引用（MBTiles 未实现） | `PlanMap.pro:11-12` |
| `HAVE_SERIALPORT` | 有探测开关，无串口实现 | `PlanMap.pro:18-23`；`grep QSerialPort src/` 为空 |

**影响**
- 新人误判技术栈（以为有 Widgets 层）与能力边界（以为支持串口/离线 MBTiles/参数页）。
- 维护成本已付、用户价值为零的模块仍计入"完成度"，让改造优先级失真。
- 空 submodule 使 `git clone` 后无法 `submodule update`，且 `git status` 干净（问题被隐藏）。

**修复方向**：一次性清理（删死代码、删悬空 gitlink、未用 Qt 模块出 `.pro`）；`ParameterControl` 二选一——接入 UI 或明确标注"协议层待接线"。

---

### P1-4　13 个无类型 context property，工具链失效

**位置**：`src/main.cpp:253-311` 注入 `systemTheme / framelessHelper / videoStream / geometryFileHandler / missionFile / chartExporter / tileDownloader / mavlinkLink / vehicleRegistry / flightControl / missionControl / parameterControl / currentVehicle`（`currentVehicle` 在 305 与 311 两次注入）。

**影响**
- QML 侧全是非限定名访问，**属性/方法拼写错误 qmllint 查不出**，只能靠真实启动裁决（README 第 8 节与 AGENTS.md 均已承认）。
- 测试必须手工 `setContextProperty` 打桩（tst_mapqml.cpp:1018 一带），桩与真实现易漂移。
- 无静态类型 → 无 IDE 补全/跳转，6k 行文件里的改动风险更高。

**修复方向**：逐步迁到 `qmlRegisterSingletonInstance` / `qmlRegisterType`，context property 只保留引导期临时项。

---

### P1-5　配置面分散、无 schema、无迁移

**位置**
- QSettings **18 个键**由 QML 直接读写：`qml/main.qml:862-910`（含 `videoPresetsJson` / `fleetVideoJson` / `chartFieldConfig` 三个 JSON 串键）。
- JSON 键靠**口头约定**维持（`""`=默认、`"[]"`=用户删空、损坏=回默认），无集中定义/校验/版本号。
- 另有 6 个环境变量构成第二套配置面：`PLANMAP_SITL_CONTROLS`、`MAVLINK_PORT`、`MAVLINK_PEER`、`PLANMAP_VIDEO_URL`、`PLANMAP_EXPORT_DIR`、`PLANMAP_TEST_CLASS`。

**影响**
- 键重命名 = 老用户配置静默丢失；坏 JSON 的容错各写各的。
- 配置行为不可测试（QML 内读写），"单一真相"只靠约定。

**修复方向**：C++ `AppSettings` 门面（默认值 + 校验 + 迁移 + 版本号），QML 只读；环境变量清单化并文档化。

---

### P1-6　仓库仅 1 个 commit，无基线可对照

**位置**：`git log` 唯一提交 `8eabb73`（全量导入式快照），无 tag、无对照分支。

**影响**
- 无 `git blame`（改一行不知历史原因，而本仓库大量"为什么"只写在注释里）。
- 无法用"改造前后 diff 规模"衡量渐进性，也无法二分定位回归。
- 与 P0-4 叠加：没有 CI，也没有基线 → **"没改坏"无法被证明**。

**修复方向**：改造前打 tag + 固化基线（全量 Totals、启动冒烟、三主题截图）；此后每个批次一个可回滚提交。

---

### P1-7　组件与主文件职责重叠

**位置**
- `SettingsPage.qml` 1072 行，通过 `property var store`（第 54 行）接收 `main.qml` 的 `appSettings`，同时**主文件仍持有全部键定义与部分运行态**（`main.qml:862-910` + `onWindowResolutionChanged` 回调根对象函数）。
- 机队：`components/FleetPanel.qml`（268 行）渲染，但数据模型 `droneModel`（5253）、指纹 diff、切机回调都在 `main.qml`。
- 主题：`Theme.qml`（458 行）单例 + `main.qml:1394-1395` 的 `Binding` 注入 `screenScale`，主题切换逻辑跨两处。

**影响**
- 改设置项要同时改 3 处（键定义、页面表单、运行态消费），漏改即"设置保存但不生效"。
- `property var store` 是无类型契约，IDE 与 qmllint 都无法校验键名。

**修复方向**：设置项定义与运行态收敛为单一门面（与 P1-5 同批做）；机队模型下沉到 C++ `VehicleRegistry` 已具备的 `fleetSnapshot`，QML 只渲染。

---

### P1-8　全屏安全条与三列布局强耦合，且无几何回归保护

**位置**：`qml/main.qml:4914`（`fullscreenSafetyBar`，`z=30`，锚在 `leftPanel` 左上角）；其可见性依赖 `fullscreenSafetyBar` 与顶栏暴露带的联动：`main.qml:680`（`syncAlarmBarCaptionExclude`）+ `main.cpp:377`（`setCaptionExcludeRight(76)`）。

**影响**
- 这是硬性安全约束（全屏态必须保留告警 + 解锁状态 + 解锁按钮）。它挂在一个会随布局重排的位置上，**P0-1 的拆列动作第一个就会碰到它**。
- 现有测试只有文本断言（"存在 id / 存在绑定"），**没有任何几何或可见性断言**能证明"全屏时它没被遮挡"。

**修复方向**：拆布局前先补一条运行时断言（全屏三态下安全条 `visible` 且不被更高 `z` 覆盖），再动列结构。

---

### P1-9　视频链路隐式状态机，测试覆盖与复杂度不匹配

**位置**：`src/video/videocontroller.h`（163 行，20+ 个状态成员：`m_sdpApplied / m_videoPt / m_audioPt / m_hasVideoTrack / m_videoInterleaveChannel / m_streaming / m_userStopped …`）+ `videocontroller.cpp`(456)；测试仅 `tst_videocontroller.cpp`(4 用例)、`tst_srtreceiver.cpp`(2 用例)，而协议栈底层 `tst_rtspclient`(7)/`tst_rtpsession`(9)/`tst_rtpdepacketizer`(10) 覆盖相对充分。

**影响**
- 复杂度集中在编排层（重连退避、SDP 应用时序、双通道 interleaved），却恰好是测试最薄的一层；`HAVE_FFMPEG` 缺失时该层走桩，**CI 上很可能从未跑过真实解码路径**。
- 隐式布尔组合无法穷举，回归只能靠现场。

**修复方向**：把编排状态显式化为枚举状态机（Idle/Signaling/Playing/Reconnecting/Failed），补"重连退避""SDP 应用顺序"的确定性测试。

---

## P2：工程卫生

### P2-1　文档五处重复且存在断链

**位置**：`README.md`(18 KB) / `AGENTS.md`(12 KB) / `PRODUCT.md` / `docs/` / `.trae/documents/`；`docs/superpowers/plans/2026-10-08-planmap-gcs-roadmap-and-p0.md:5` 引用的 `2026-10-20-planmap-product-roadmap-p0-p1-p2.md` **在仓库中不存在**。
**影响**：同一约定多处维护，必然不同步；断链让"最新优先级"无处可查。
**修复方向**：一处仲裁（README 管环境、AGENTS 管约定、docs 管决策），其余改为引用；断链补文件或删引用。

### P2-2　`.gitignore` 与已跟踪文件矛盾

**位置**：`.gitignore` 忽略 `.trae/` 与 `docs/superpowers/`，但 `git ls-files` 显示两者均有文件被跟踪。
**影响**：修改这些文件不进 `git status`，容易"改了没提交"；规则与事实不符会误导后来者。
**修复方向**：要么取消忽略、要么移出索引，二者选一。

### P2-3　注释密度过高，决策散落三处

**位置**：`qml/main.qml` 中大量段注释为设计史与"方案否决记录"（如 1876–1900 关于视频区折叠的反复）；同一决策在代码注释、`AGENTS.md`、`docs/` 重复。
**影响**：单人维护是资产，团队交接是噪声；注释与代码不同步时无人敢删。
**修复方向**：决策迁 `docs/adr/`，代码注释只留"不可改/改了会怎样"。

### P2-4　日志靠消息文本过滤，脆弱

**位置**：`src/main.cpp:135-142` 用 `message.contains("_q_startOperation was called more than once")` 过滤 Qt 5.12 已知噪音。
**影响**：依赖上游字符串，Qt 文案变化即失效（噪音重现或真问题被吞）；无日志级别/分类体系，各模块用 `[CTRL]/[RTSP]/[MAVLink]` 前缀字符串。
**修复方向**：按 `QtMsgType` + 上下文分类过滤；保留前缀约定但集中定义。

### P2-5　死分支残留

**位置**：`qml/main.qml:1882` `readonly property bool videoCollapsed: false`，下游仍保留 `32px` 折叠分支（同一段注释说明"用户要求常占位，保留属性以备恢复"）。
**影响**：读代码需自行判断哪条分支永远不可达；覆盖率统计失真。
**修复方向**：删除分支并在注释留一句"曾支持折叠，2026-10-11 移除"，或做成真实配置项。

### P2-6　构建目录兼部署目录，脚本无结构性护栏

**位置**：`tools/build.ps1:48-81`（`-Purge` 需 `-Force`，`-Clean` 按文件类型删）；`build-release\<config>\` 同时是 `windeployqt` 部署目录。
**影响**：仓库已记录"整目录删除导致程序再也打不开"的历史事故；当前只靠提示文案与参数约束，不是结构隔离。
**修复方向**：部署输出与构建输出分离目录（如 `dist\`），让 `-Purge` 天然安全。

---

## 问题之间的依赖关系（决定动手顺序）

```
P0-5 依赖可复现 ─┐
P0-4 构建+CI 门禁 ─┼─→ P1-6 基线固化 ─→ P0-2 断言口径迁移 ─→ P0-1 拆 main.qml ─→ P0-3 规则下沉
                 │                                    │
                 └────────────────────────────────────┴─→ P1-8 安全条几何断言（必须在拆列前）
P1-1 / P1-2 / P1-3 / P1-5 / P1-7 可并行（互不阻塞），但都要在 P1-6 基线之后
P2-* 随时可做，不阻塞任何批次
```

**三条硬判断**

1. **P0-2 是唯一硬前提**：不迁移断言口径就拆 `main.qml`，等于用删除测试的方式"通过"改造。
2. **P0-4 是唯一硬约束**：没有自动化门禁，"没改坏"只能靠人肉承诺，存量改造无法长期维持。
3. **P1-8 是唯一硬安全项**：全屏安全条是产品级硬约束，而当前无任何几何级回归保护，拆布局前必须先补断言。

---

## 复核命令

```bash
cd PlanMap
wc -l qml/main.qml                                   # 6219
grep -cE '^    (readonly )?property ' qml/main.qml    # 92
grep -cE '^    function ' qml/main.qml                # 62
grep -c 'source.contains' tests/tst_mapqml.cpp        # 324
grep -n 'D:\\Qt' ../tools/*.ps1                       # 6 处硬编码
grep -rn 'selectTargetVehicle' src/control/           # h:162 仅声明
grep -rn 'parameterControl\|geometryFileHandler' qml/ # 空
git ls-files -s ../third_party/QFlightinstruments     # 160000
grep -rn 'qmllint' ../tools/                          # 空（无自动化）
git log --oneline | wc -l                             # 1
```
