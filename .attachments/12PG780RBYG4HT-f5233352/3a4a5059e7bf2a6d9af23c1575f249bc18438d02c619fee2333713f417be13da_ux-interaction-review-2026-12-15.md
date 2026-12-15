# PlanMap 界面与用户操作专项分析

> 范围：`PlanMap/qml/`（main.qml 6219 行 + 24 个组件）与 QML 实际消费的 C++ 接口（FlightControl / MissionControl / ParameterControl / VehicleController / MavlinkLink / VehicleState / MissionFile）。
> 方式：静态阅读 + 跨层链路对照（QML 绑定 ↔ context property ↔ 信号/门限）。**未修改任何代码**。
> 基线：分支 `trae/agent-2dee3142f50a7218`，提交 `b721c44`（2026-10-22）。
> 行号均对应该提交；改动 UI 结构后需同步 `tests/tst_mapqml.cpp`（513 处 `contains` 断言锚定源码文本，是"改动成本"的主要来源之一）。

---

## 0. 结论摘要（先做什么）

按"安全后果 × 改动成本"排序，五件事应当优先：

| # | 问题 | 后果 | 成本 |
|---|---|---|---|
| 1 | **切机不切换航线任务**：[main.qml:515](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L515-L527) 只换 `current`，`missionModel` 与草稿都不动，而归属文本已变成新机 | 把 A 机的航线规划/上传给 B 机（A1） | S |
| 2 | **致命告警"知悉"集合永不失效**：[main.qml:5239](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5239-L5250) | 同一类断链/低电第二次出现不再脉冲（A2） | S |
| 3 | **Delete/Backspace 会在非航线对话框的输入框里删航点**：[main.qml:5175](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5175-L5183) 只排除了航线文件对话框 | 静默删除选中航点（A3） | S |
| 4 | **上传/下载/清除按钮置灰无原因，且只读的"下载"也被 SITL 门禁挡住**：[main.qml:3062](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3062-L3096)、[missioncontrol.cpp:47](file:///workspace/UAVControl-3913p4dx/PlanMap/src/control/missioncontrol.cpp#L47-L68) | 现场既不能核对飞控任务，也不知道为什么不能（A9） | M |
| 5 | **顶栏 8 组信息在 1024 最小宽度下把告警条压到百余像素**：[main.qml:1430](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1430-L1831) | 安全信息被 elide，告警"看不见具体"（D1） | M |

一句话判断：**"真实状态优先"在数值层落得很扎实，但在"操作对象（哪一架 / 哪条任务 / 哪份配置）"这一层缺少同等的显式约束**——最容易出事的不是读数错，而是作用对象错、门禁原因不可见、以及一键操作缺少回退。

---

## 1. 使用路径实测（按现有实现逐步推演）

| 路径 | 现有步骤 | 卡点 |
|---|---|---|
| 设备连接 | 启动即监听 UDP（`main.cpp:342-350`）→ 有告警才点顶栏"点击重启" | 无"对端地址"概念、无链路诊断可见；无数据时只能去设置页改端口（4 步） |
| 参数配置 | **无入口**（页签已删，`main.qml:2385-2388`） | `ParameterControl` 21 项测试、协议完整，但 QML 零引用 |
| 航线编辑 | 航线页 →「编辑航线」→ 地图单击（每点 3 次视线转移）→ 回右栏按 ±10/±50 调高 | 无直接输入、无地图侧属性条、无撤销 |
| 航线上传 | 上传任务 → 控制页 → 目标模式选 AUTO → 确认执行 | 上传后无"下一步"引导，无"本地 vs 飞控"一致性 |
| 解锁/上锁 | 控制页 → 勾选 SITL 确认 → 解锁 → 确认执行（4 步；切机/断链即复位） | 全屏态解锁按钮无禁用原因；取消弹窗会连带清勾选 |
| 告警处置 | 顶栏告警条点击（=知悉 + 开列表）→ 读时间线 | 二次致命告警不再脉冲；高频刷新会重建列表 |
| 图传 | 顶栏「连接图传」→（有记忆地址则直连，否则弹对话框） | 无质量指标（码率/丢包/抖动/帧率 C++ 已备）；长状态文本会撑爆顶栏 |

---

## 2. 问题清单

优先级定义：**P0** = 会造成数据/对象错误或安全信息失效，应立刻修；**P1** = 高频路径效率或状态误读，本迭代内；**P2** = 打磨。
成本定义（按改动面，不按工时）：**S** = 单文件小改、不动契约测试；**M** = 跨 QML/C++ 或需同步 `tst_mapqml` 断言；**L** = 结构调整（如 main.qml 拆分）。

### A. 安全与误触

**A1｜切机不切换航线任务 —— P0 / S**
- 依据：[main.qml:515](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L515-L527)（`onCurrentChanged` 只刷新 vehicle / 清曲线 / 复位勾选）、[main.qml:1234](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1234-L1245)（注释已写明"切走前 saveDraft()、切入后 restoreDraft()"，但两函数仅被启动与防抖定时器调用）、[main.qml:3031](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3031-L3033)（归属文本随 `currentDroneLabel` 变）。全库搜索确认 `saveDraft/restoreDraft` 无切机调用点。
- 影响：机群面板点一行切到 B，右栏航线页立刻显示"飞机 B · 12 航点"，内容却是 A 的；此时点"上传任务"直接把 A 的航线写进 B 的飞控。这是本项目最严重的对象错配路径。
- 建议：`switchToFleetVehicle()` 内先 `saveDraft()`（旧机）再 `restoreDraft()`（新机）；若无草稿则 `replaceMission([])` 并提示"该机无本地航线"。同时把归属文本改为主色徽章而非次要色小字。

**A2｜致命告警知悉集合永不失效 —— P0 / S**
- 依据：[main.qml:5239](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5239-L5250)（`ackedFatalKeys` 只增不减）、[main.qml:5241-5247](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5241-L5247)（`fatalAlarmPulse` 只判断"是否在已知悉集合"）。
- 影响：断链 → 知悉 → 链路恢复 → 再次断链，第二次不再呼吸脉冲（`fatalAlarmKeys` 内容相同、`ackedFatalKeys` 仍含该文本）。低电同理。属于"安全提醒只生效一次"。
- 建议：告警恢复时从 `ackedFatalKeys` 移除对应键（在刷新告警集合处做集合差集）；或改为"记录告警首次出现的时间戳/序号"，只有新实例才脉冲。

**A3｜Delete/Backspace 快捷键在其它输入框内仍生效 —— P0 / S**
- 依据：[main.qml:5175](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5175-L5183)（`enabled:` 只排除 `missionFileDialog.visible`，注释已记录"输入框里退格会删航点"这一坑）；仍存在输入框的对话框/页面：[图传地址对话框 5492-5568](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5492-L5568)、[方案存档名 6120-6136](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L6120-L6136)、[设置页端口输入 SettingsPage.qml:948-957](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/components/SettingsPage.qml#L948-L957)。
- 影响：`WindowShortcut` 在按键进入焦点项之前拦截，退格/Delete 会命中全局 `Shortcut`。选中航点存在时，在设置页端口框里退格会删掉海图后面的航点（设置页是 z=60 覆盖层，用户看不见）。这是已记录坑的遗漏扩散。
- 建议：`enabled` 增加"无任何 Dialog/Popup/设置页可见"（可用一个根级 `anyOverlayOpen` 汇总）；更稳的做法是把该快捷键挂到地图/航点列表的 `Keys` 上，不再用窗口级 Shortcut。

**A4｜确认弹窗点"取消"会连带清掉 SITL 勾选 —— P1 / S**
- 依据：[main.qml:3884](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3884-L3896)（取消时 `controlConfirmCheck.checked = false`）；对照 [main.qml:3696-3707](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3696-L3707) 的"本会话保持"语义。
- 影响：误点解锁 → 取消确认 → 想再点必须重新勾选；应急操作中这是"退回起点"的惩罚。
- 建议：取消只清 `pendingControlAction`，不动勾选；勾选只在门禁关闭/链路断开/换机时复位（这三处已有实现）。

**A5｜解锁/起飞/返航/降落四钮等宽紧邻 —— P1 / S**
- 依据：[main.qml:3710](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3710-L3774)（四个 `Layout.fillWidth` 同排，间距 `spacePill`=6）。
- 影响：触摸档 44px 热区但仅 6px 间隔，"解锁"与"降落"位置相邻；车载/颠簸环境误触代价极高。
- 建议：`arm/disarm`（红）与 `land` 之间加分隔或换行；或对 arm/land 采用"按住 600ms 生效"（视觉提示可做，不违反动效预算）。

**A6｜退出确认不区分飞行状态 —— P1 / S**
- 依据：[main.qml:5895](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5895-L5925)（文案固定"将中断 MAVLink 遥测与图传"）。
- 影响：飞机已解锁或任务执行中退出，风险提示与平时一样；操作员可能低估后果（飞控继续飞，但失去监控）。
- 建议：`armed || missionCurrentValid` 时追加"飞机当前已解锁/任务执行中，退出将失去监控"并使用致命色；确认按钮改为二次确认（再点一次或长按）。

**A7｜模式下拉可能滞留"未生效"的目标模式 —— P1 / S**
- 依据：[main.qml:3624](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3624-L3648)（`currentIndex` 绑定当前模式，`onActivated` 仅 `requestControl`）。Controls 2 的 `ComboBox` 会在用户选择时内部写 `currentIndex`，命令式赋值会断开该绑定。
- 影响：选"自动"→ 确认框点取消后，下拉仍显示"自动"，而旁边的"当前模式"文本仍显示"引导"；此后下拉不再跟随飞控真实模式刷新，直到重载。两个同屏控件互相矛盾，操作员更容易信下拉。
- 建议：不要绑定 `currentIndex`；用只读的 `displayText`/`indicator` 显示真实模式，或 `onActivated` 后延时回写 `currentIndex = indexOf(vehicle.flightMode)`。

**A8｜地图航点热区 26px 不随触摸档放大 —— P1 / S**
- 依据：[main.qml:4192](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4192-L4199)（`width: 26; height: 26` 固定）；对照航点表行高 [main.qml:3290](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3290) 已按 `touchMode ? 44 : 22`。
- 影响：触摸设备上选中/拖动航点明显低于 44px 标准，且拖动阈值只有 2px（[4240](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4239-L4241)），误触/手抖概率高。
- 建议：`touchMode` 下热区扩到 40-44（视觉标记不变，只扩 MouseArea）；拖动阈值与地图的 `clickSlop` 对齐（4px）。

**A9｜上传/下载/清除置灰无原因；只读的"下载"也被 SITL 门禁挡住 —— P0 / P1，成本 M**
- 依据：[main.qml:3062](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3062-L3096)（三个按钮仅 `enabled: missionControl.canUpload/canDownload`，无 `ToolTip`、无原因文本）；[missioncontrol.cpp:47](file:///workspace/UAVControl-3913p4dx/PlanMap/src/control/missioncontrol.cpp#L47-L68)（`blockReason()` 首条即"SITL 未启用"，`downloadMission()` 同样受其门禁）；门禁说明条只出现在控制页 [main.qml:3556](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3556-L3571)。
- 影响：① 用户停在航线页，看不到任何"为什么不能按"；② 真机现场"从飞控下载任务来核对"是纯读取操作，却被 SITL 门禁挡住——恰恰是最该允许的核对动作；③ 上传按钮还叠加"航点为空"这一第二原因，也无法区分。
- 建议：`downloadMission()` 的只读方向与 `SITL` 门禁解耦（写入方向保持门禁）；三个按钮各加 `HoverHandler + ToolTip` 显示 `blockReason()`（沿用 arm 按钮 [3735-3742](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3735-L3742) 的做法），并把门禁条同时显示在航线页。

### B. 操作路径与步骤数

**B1｜起飞高度只能 ±1 步进 —— P1 / S**
- 依据：[main.qml:197](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L197)（默认 10m）、[main.qml:3670](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3670-L3695)（`−`/`+` 各 1m）。
- 影响：从 10m 设到 50m 需点 40 次；应急起飞来不及。
- 建议：点击数值直接输入（`IntValidator 1..100`），旁挂 10/30/50 常用档；± 保留为微调。

**B2｜航点高度只有 ±10/±50 步进 —— P1 / S**
- 依据：[main.qml:3403](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3403-L3442)、[main.qml:1155](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1155-L1161)（0..1000 钳制）。
- 影响：85m、120m 这类作业高度无法直接表达；只能凑近似值，与"数值须可追溯"的产品原则相悖。
- 建议：数值可点击编辑；多选航点后批量设高（列表加 CheckBox 或用 Shift 区间选择）。

**B3｜上传后无"下一步"引导，也无本地/飞控任务一致性指示 —— P0 / P1，成本 M**
- 依据：[main.qml:3059](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3059-L3061)（注释明确"上传后需手动切 AUTO"）、[main.qml:3181](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3181-L3185)（任务执行块仅在 `missionCurrentValid` 时出现）、[main.qml:3229](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3229-L3262)（只有一次性状态文本，无持久同步态）。
- 影响：① 上传成功后界面只闪一行"上传成功"，操作员很可能以为飞机已在执行；② 本地改了一个航点后，无任何"飞控里的任务与本地不一致"的提示，重新上传与否则全凭记忆。
- 建议：上传成功后常驻一行"飞控任务 N 点 · 本地 M 点 · 一致/不一致"（上传时记录快照指纹，本地编辑即置为"不一致"）；上传完成行内追加"下一步：控制页切 AUTO"的直跳按钮。这与仓库已有的 `missionRevision` / 指纹 diff 模式一致。

**B4｜参数配置无任何入口 —— P1，成本 M**
- 依据：[main.qml:2385](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2385-L2388)（"参数页签已删……未来要恢复入口只加页签"）、[parametercontrol.h:29-82](file:///workspace/UAVControl-3913p4dx/PlanMap/src/control/parametercontrol.h#L29-L82)（读全部/单读/写/过滤列表全部就绪）。
- 影响：现场改不了 RTL 高度、围栏、PID 等关键参数，必须另开 Mission Planner/QGC；而本项目的告警阈值（低电 20%）又是硬编码，无法与飞控参数对齐（见 C6）。
- 建议：恢复"参数"页签，最小可用形态 = 过滤输入 + 虚拟列表（`paramList(filter)`）+ 单条写确认；写入走既有门禁链路。

**B5｜航线编辑需跨页往返 —— P1，成本 M**
- 依据：[main.qml:3046](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3046-L3058)（编辑模式按钮在航线页）、[main.qml:4077](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4077-L4083)（地图单击加点）、[main.qml:3355](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3355-L3442)（高度/命令编辑在右栏）。
- 影响：每加一个点都要"看地图→看右栏→回地图"；规划 20 点以上的航线时注意力被反复打断，也是漏改高度的来源。
- 建议：地图上加一个航点迷你属性条（选中时出现，含高度 ±10/±50、删除、命令类型），右栏继续作为精修面板——两处消费同一组函数，不复制逻辑。

**B6｜航线保存静默覆盖同名文件 —— P2 / S**
- 依据：[main.qml:1198](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1198-L1209)（直接 `saveWpl`）、[main.qml:5310](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5310-L5315)（名称默认 "mission"）、[missionfile.cpp:110](file:///workspace/UAVControl-3913p4dx/PlanMap/src/mission/missionfile.cpp#L110-L124)（覆盖写）。
- 影响：默认名 "mission" 之下，第二次保存覆盖上一次的航线文件，无提示。
- 建议：同名时二次确认（或自动加 `_2` 后缀并在结果行明示）；保存成功后可顺手刷新列表当前项。

**B7｜删除航点无撤销 —— P2，成本 M**
- 依据：[main.qml:1106](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1106-L1113)（删除即重排 seq）、[main.qml:3390](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3390-L3398)（不弹确认，理由充分）。
- 影响：删除后序号整体前移，无法从视觉上恢复原位；百点任务里误删一点只能凭记忆重规划。
- 建议：保留"不弹确认"，增加一次性撤销（删除后在列表底部显示 5s"已删除航点 N · 撤销"），不需完整 undo 栈。

**B8｜模式切换每次都要过确认框 —— P2 / S**
- 依据：[main.qml:3639](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3639-L3648)（`onActivated → requestControl("mode")`）；[main.qml:222](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L222-L235) 已把 mode 定为"低危（主蓝）"。
- 影响：切 LOITER/GUIDED 是高频动作，每次多一次确认；与"低危"定级不一致。
- 建议：mode 免确认（或仅在 `armed` 时确认），把确认预算留给 arm/takeoff/land。

### C. 状态可见性与交互反馈

**C1｜图传质量指标 C++ 已备、界面零消费 —— P1 / S**
- 依据：[videocontroller.h:42-47](file:///workspace/UAVControl-3913p4dx/PlanMap/src/video/videocontroller.h#L42-L47)（`bitrateKbps / packetLossPercent / jitterMs / decodeFps / rtpActive`）；全 `qml/` 搜索无任何引用；详情页"图传射频"恒为 `—`（[main.qml:2831](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2831-L2836)）。
- 影响：现场判断图传链路只能靠"画面卡不卡"，无法在劣化初期（码率掉、抖动升、丢包起）提前处置。
- 建议：顶栏图传 chip 悬停显示四项；详情页"图传射频"行改为绑定真实指标（无 RTP 时按 `rtpActive` 显示"—"，不伪装 0）。

**C2｜链路诊断数据未暴露 —— P1 / S**
- 依据：[mavlinklink.h:23-26](file:///workspace/UAVControl-3913p4dx/PlanMap/src/link/mavlinklink.h#L23-L26)、[69-73](file:///workspace/UAVControl-3913p4dx/PlanMap/src/link/mavlinklink.h#L69-L73)（`packetsReceived/Dropped/Rejected/peerText`）；QML 只用了 `linkState` 与 `listenPort`（[main.qml:573-581](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L573-L581)、[SettingsPage.qml:934](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/components/SettingsPage.qml#L934-L940)）。
- 影响：README 里"rx=0 drop=N rej=N"这类一线排障信息只存在于 stderr 日志；用户在界面里无法判断"没收到包"还是"被 MAVLINK_PEER 拒收"，只能翻文档开控制台。
- 建议：设置页"数传链路"节增加只读诊断区（最后来源 IP:端口 / 收包 / 丢弃 / 拒收 / 最后消息 ID）；`rej` 持续增长时直接给"来源与锁定对端不符"的提示。

**C3｜告警模型每次刷新全清重建，列表随之重建 —— P2，成本 M**
- 依据：[main.qml:438](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L438-L470)（`alarmModel.clear()` 后重填）、[main.qml:533-567](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L533-L567)（约 20 个遥测信号都调 `refreshTelemetryModels`）、[main.qml:1739-1760](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1739-L1760)（弹窗 Repeater 直接吃 `alarmModel`）。
- 影响：告警弹窗打开期间，每次遥测刷新都会让列表重建（滚动位置回顶、可能闪烁），同时 `count` 抖动会反复触发 `syncAlarmBarCaptionExclude()` 的跨语言调用。机队列表已有指纹守卫（`_lastFleetKey`），告警没有同等待遇。
- 建议：改按键集合 diff 增量更新（`pushAlarmHistory` 已经维护了键集合，可复用）；并给告警刷新加 200ms 节流。

**C4｜只保留最后一条 STATUSTEXT —— P2，成本 M**
- 依据：[vehiclestate.h:103-104](file:///workspace/UAVControl-3913p4dx/PlanMap/src/core/vehiclestate.h#L103-L104)（单字段 + 严重级）、[main.qml:468-470](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L468-L470)（只把最后一条转成告警）。
- 影响：PreArm 检查是一串连续 STATUSTEXT，先到的会被后到的覆盖；告警时间线只能记录"被采样到的那一条"，复盘证据不完整。
- 建议：C++ 侧保留最近 N 条环形缓冲（带序号），QML 按序号逐条入时间线——这与 A2 的"告警实例"改造是同一件事。

**C5｜GPS 失效只是 warn 级（不脉冲） —— P2 / S**
- 依据：[main.qml:445](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L445-L450)（GPS/位置 = warn）对照 [462-467](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L462-L467)（低电/姿态 = fatal）。
- 影响：GPS 丢星在 ArduPilot 侧会触发 EKF failsafe，但地面站只静态显示一行；对"正在执行任务"的飞机，这一条的后果不低于姿态超时。
- 建议：分级按上下文判定——`armed || missionCurrentValid` 时 GPS/位置失效升为 fatal。

**C6｜低电阈值硬编码 20%，与飞控参数无关 —— P2，成本 M**
- 依据：[main.qml:454](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L454-L464)（`< 20` 写死）；[main.qml:2049-2051](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2049-L2051) 环表同样 `< 25/< 50` 写死。
- 影响：三处阈值（告警 20%、环表 25/50%、徽章 20/50%）各自为政；与飞控 `BATT_LOW_VOLT`/`BATT_CRT_VOLT` 无关联，不同机型同一套阈值。
- 建议：阈值收进一处（QML 常量或读取参数），并允许在设置页覆盖；与 B4 参数页共用数据源。

**C7｜全屏安全条的解锁按钮无禁用原因 —— P1 / S**
- 依据：[main.qml:5021](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5021-L5034)（只有 `enabled`，无 tooltip/原因文本），对照控制页 [3819-3826](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3819-L3826) 有 `controlGateSummary()`。
- 影响：全屏盯态势时想解锁，按钮是灰的；原因可能是"未勾 SITL 确认"（该勾选框在右栏控制页，全屏不可见），用户没有可发现的路径。
- 建议：安全条上直接显示 `controlGateSummary()` 的一行摘要（截断），或在按钮悬停时给出原因；未勾选时提供"回控制页确认"的跳转（退出全屏）。

**C8｜状态文本三处重叠 —— P2 / S**
- 依据：[main.qml:3783](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L3783-L3826)（命令状态行 + "飞控：<STATUSTEXT>" + "操作受限：…"）。
- 影响：三条同时可见时语义交叉（尤其失败时既有 statusText 又有受限原因），视觉拥挤且难以判断"现在到底卡在哪"。
- 建议：合并为一条带状态点的主行 + 一条可展开的详情。

### D. 布局与信息层级

**D1｜顶栏最小宽度下告警条被挤到百余像素 —— P1，成本 M**
- 依据：[main.qml:1430](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1430-L1831)。顶栏同一行固定项：当前飞机组、GPS 徽章、电池徽章、图传 chip+按钮、设置/退出组，`alarmBar` 是唯一 `fillWidth` 项（[1575-1580](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1575-L1580)），其文本 `elide: ElideRight`（[1645-1654](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1645-L1654)）。
- 影响：1024 最小宽度下按字号估算，固定项合计约 750-850px，告警条只剩约 150-200px（≈6-10 个汉字）；而告警条是 fatal 级第一落点。无告警时的"健康摘要"同样被挤掉。1280 档约 350px，仍不足以显示两条以上告警。
- 建议：按 `root.width` 断点降级——<1280 时把图传组收成图标、健康摘要隐藏、当前飞机缩短为"机号"；或把告警条改为顶栏下方的独立 24px 状态条（会占高度，需与既有"高度预算"评估一起做）。

**D2｜图传状态 chip 无最大宽度/elide —— P1 / S**
- 依据：[main.qml:1517](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1517-L1538)（`width: videoTitleChipText.width + 12`，无上限）；状态文本来自 [videocontroller.cpp:432](file:///workspace/UAVControl-3913p4dx/PlanMap/src/video/videocontroller.cpp#L432)（"重连中（第 N 次，Xs 后）：原因"）。
- 影响：一次失败重连的长文案会把顶栏其余项全部挤走（包括告警条），恰在链路最差的时刻。
- 建议：`Layout.maximumWidth` + `elide`，完整原因放 ToolTip/详情节。

**D3｜触摸档顶栏控件 44px 塞进 32px —— P1 / S**
- 依据：[main.qml:1420](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1420)（顶栏 32 与 `main.cpp:373` 绑定）、[main.qml:1542](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1542-L1548)（图传按钮 `implicitHeight: root.szSmall`，触摸档 = 44）、[main.qml:1569-1571](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1569-L1571)（注释已承认"触摸 44 档不适用顶栏"）。
- 影响：触摸模式下图传按钮被压到 32px（文字可能裁切/错位），同时热区并未真正达到 44。
- 建议：顶栏控件固定 26/28px 视觉高度，触摸档用透明 `Item` 扩展命中区（超出顶栏范围的命中会被 FramelessHelper 拖动区吃掉，需同步 `setCaptionExcludeRight`）。

**D4｜详情五卡的永久"—"占位行 —— P2，成本 M**
- 依据：[main.qml:2487-2503](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2487-L2503)、[2553-2587](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2553-L2587)、[2617-2666](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2617-L2666)、[2722-2757](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2722-L2757)、[2789-2836](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2789-L2836)；`hideEmpty` 在 [TelemetryRow.qml:20](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/components/TelemetryRow.qml#L20-L52)。
- 影响：约 17 行"永远 —"在默认参数下不可见（`hideEmpty: true`），卡片因此被 `stretchRows` 拉出大块空白；一旦某行接通又会突然出现，卡片高度跳变。既有评审已记录"23 行死代码"，本报告补充其**布局后果**。
- 建议：把"无遥测源"的行整体折叠为一个"未接入项（17）"分组，展开可查看清单——既保留设计稿的行位语义，也避免空白。

**D5｜详情五列紧凑档，6 字标签被 elide —— P2 / S**
- 依据：[TelemetryRow.qml:41-42](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/components/TelemetryRow.qml#L41-L42)（`compact` 时标签宽 60）、[main.qml:2467](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2467) 等 `compactRows: detailFlick.width > 860`；实际 6 字标签："回路放电电流""瞬时放电倍率""累计已耗电量""电芯最高温升"（[2544](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2542-L2587)）。
- 影响：caption 档 11px 下 6 个汉字约 66px > 60px，末字被截断成"…"，而标签是唯一语义来源。
- 建议：compact 标签宽 68-72px，或把这四个标签缩短为"放电电流/放电倍率/已耗电量/电芯温升"。

**D6｜"关键遥测"标题行只有标题 —— P2 / S**
- 依据：[main.qml:1925](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1925-L1940)（标题 + 一个 `fillWidth` 空 Item）。
- 影响：占约 20px 高度却不承载任何信息/操作；同一标题还与内容（视频两侧环表）语义不符。
- 建议：改为承载采样/图传状态摘要，或删除并把高度让给视频区。

**D7｜高度预算与断点体系（既有评审已记录） —— P1**
- 依据：既有 `.impeccable/critique/2026-10-22T01-06-29Z__planmap-main-qml.md` 的 P0/P1 项；断点魔数仍散落于 [main.qml:2129](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2129)（640）、[2144](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2144)（600）、[2298](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2298)（400）、[2370](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2370)（560）、[2449](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2449)（860/580）。
- 说明：本报告不重复计分，但 C7/D1 的修改会与它相交，建议与"断点单一真相"一起做。

### E. 空态与异常

**E1｜视频空态文案指向已迁走的按钮 —— P1 / S**
- 依据：[main.qml:4775](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4775-L4777)（"点击右上角「连接图传」接入"）对照连接入口已迁至顶栏 [main.qml:1539](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1539-L1548)。
- 影响：停靠态下视频区右上角没有该按钮（那是设置/退出），新用户按提示找不到入口——这是首启最贵的一次点击。
- 建议：按布局态给文案：停靠态"点击顶栏「连接图传」"；悬浮/互换/全屏态保持"右上角"。

**E2｜无飞机时显示"自检通过" —— P2 / S**
- 依据：[main.qml:697](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L697)（`healthSummary()` 无飞机返回"自检通过 · 等待飞控数据流"），[1686](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1683-L1690) 消费。
- 影响：首启告警条呈现"自检通过"绿字，与真实状态（没有任何飞控参与）不符，削弱整条状态条的可信度。
- 建议：无飞机时显示"未接入飞控 · 等待心跳"，颜色用中性灰而非 success。

**E3｜位置无效时地图无任何说明 —— P2 / S**
- 依据：[main.qml:4298](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4298-L4305)（机标 `visible: positionValid && activeDroneOnline`）。
- 影响：飞机在线但定位失效时，地图上机标消失、无提示，容易被误判为"地图/软件卡住"。
- 建议：地图角标区（[4372](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4372-L4400)）追加"位置无效/超时"状态。

**E4｜图传预设默认写死 192.168.1.20 —— P2 / S**
- 依据：[main.qml:5421](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L5421-L5424)。
- 影响：示例 IP 作为**可选预设**出现在下拉里，现场误点即连到不存在的地址；也把某一现场的拓扑写进了产品默认值。
- 建议：默认列表为空，示例只放在输入框 `placeholderText`（已有）；首启在空态里给"如何填写"的引导。

**E5｜设置页无法用 Esc 返回 —— P2 / S**
- 依据：[SettingsPage.qml:130-157](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/components/SettingsPage.qml#L130-L157)（只有"‹ 返回"按钮）；全库无 `Keys.onEscapePressed`。
- 影响：全窗覆盖层没有键盘退出路径（WCAG 2.1.2 无键盘陷阱）；对照退出/确认对话框均支持 Esc。
- 建议：设置页根节点加 `Keys.onEscapePressed: root.backRequested()`（并 `focus: true`）。

### F. 主题与可读性

**F1｜残留 5 处 `"white"` 字面量 —— P2 / S**
- 依据：[main.qml:4212](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4212)、[4220](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4220)、[4284](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4284)、[4291](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4291)、[4431](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L4431)；`Theme` 已有对应令牌 `markerWhite`（[Theme.qml:336](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/components/Theme.qml#L336)），且同文件其余机标已用令牌。
- 影响：违反仓库硬约束（禁止散落硬编码色值）；三主题下这些位置无法统一调色，未来换色必然漏改。
- 建议：替换为 `Theme.markerWhite`（纯等价改动，可作热身 PR 验证流程）。

**F2｜字号/按钮高度旁路（既有评审已记录） —— P2**
- 依据：既有 critique 的 P2 项；本报告只补充一处新增证据：顶栏/航线/曲线共约 26 处 `Math.round(11 * uiScale)` 与 `Theme.fontCaption` 双体系并存，导致 4K 下曲线页字小于详情页。
- 说明：与 D5 的截断根因相同（两套缩放），建议一并收口。

### G. 反馈流畅度（可感知性能）

**G1｜曲线采样与重绘在不可见时仍全量运行 —— P1 / S**
- 依据：[main.qml:1057](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L1057-L1065)（2Hz 常开，`running: heartbeatValid`）、[main.qml:995-1013](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L995-L1013)（每样本 `slice()` 复制最多 1800 项）、[main.qml:2963-3011](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L2963-L3011)（三张图常驻 StackLayout）、[TelemetryChart.qml:47](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/components/TelemetryChart.qml#L47)（`onSamplesChanged: refresh()` 逐列抽 1800×N）。
- 影响：停留在详情/控制页时仍每 500ms 做一次"复制 + 3×(1800×2~3) 次取值"，并触发 Canvas 重绘；在长时间巡检/电池供电场景是持续的可见成本（风扇/续航），也挤压地图与视频的渲染预算。
- 建议：数据累积保留（压降速率需要历史），但 `visible` 为假时跳过 `refresh()`；采样频率在曲线页不可见时降到 0.5Hz。

**G2｜遥测刷新把机队与告警绑在同一高频入口 —— P2，成本 M**
- 依据：[main.qml:400](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L400-L495)（`fleetSnapshot()` + 告警重估 + 历史 diff 全在同一函数）、[main.qml:533-567](file:///workspace/UAVControl-3913p4dx/PlanMap/qml/main.qml#L533-L567)（约 20 个信号源）。
- 影响：机队有指纹守卫（`_lastFleetKey`），告警/历史没有；每次遥测帧都做字符串拼接、数组比较与模型写入。
- 建议：拆成 `refreshAlarms()`（200ms 节流）与 `refreshFleet()`（已有守卫），历史 diff 只在告警集合变化时做。

---

## 3. 优先级矩阵（影响 × 成本）

| 影响 \ 成本 | S（单文件小改） | M（跨层/动契约） | L（结构） |
|---|---|---|---|
| **高（安全/对象错配）** | **A1 A2 A3**、A4、A9(拆门禁部分)、C7、D2 | A9、B3 | — |
| **中（效率/误读）** | A5 A6 A7 A8、B1 B2 B6 B8、C1 C2 C5、D3 D5、E1、F1、G1 | D1、C3、C4、C6 | — |
| **低（打磨）** | C8、D6、E2 E3 E4 E5 | B4 B5 B7、D4、G2 | main.qml 拆分（受 513 处 contains 断言约束，需先解耦测试口径） |

---

## 4. 建议的落地批次

**批次 1 · 安全正确性（全部 S，先发）**
A1 → A2 → A3 → A4 → A8 → C7 → D2 → D3 → F1。
验收：切机后航线页归属与内容一致；断链→知悉→恢复→再断链会重新脉冲；设置页端口框退格不删航点；全屏解锁能看到禁用原因；顶栏长状态文本不再挤压告警条；1024×640 与触摸档顶栏无裁切；`grep "\"white\"" qml/` 结果为空。

**批次 2 · 状态与效率**
B3 → B1 → B2 → C1 → C2 → C5 → E1 → D1 → G1。
验收：上传后常驻"本地/飞控一致性"行；起飞高度可直接输入；图传四项指标可见；设置页可看到 `rx/drop/rej/peer`；1024 档告警条能显示至少一条完整告警；详情页停留 10 分钟 CPU 占用明显下降（可用任务管理器粗测）。

**批次 3 · 能力补全**
B4（参数页）→ B7 → A9（拆分只读下载）→ C3/C4（告警实例化）→ D4 → E2/E3/E5 → B5 → B8。

**不建议现在做**：`main.qml` 拆分。`tests/tst_mapqml.cpp` 有 513 处源文本 `contains` 断言（含缩进敏感项），直接搬文件会造成大面积假红；应先按团队既定方向把断言口径改为"行为探针/类型接口"，再拆。

---

## 5. 与既有评审的关系（避免重复计分）

| 项 | 状态 |
|---|---|
| 高度预算超支（1024×640 底部裁切）、断点魔数、地速双显、字号令牌旁路、按钮高度漂移、死占位行 | 既有评审已记录（`.impeccable/critique/2026-10-22…`），本报告只补 D4/D5 的**布局后果**与 F2 的新增证据 |
| 对象错配（切机/航线）、告警知悉失效、快捷键越界、门禁原因不可见、C++ 指标未消费、参数能力缺失 | **本报告新增**（跨 QML↔C++ 对照发现） |
| SITL 门禁常驻警示、危险操作分级、真实状态优先（"—"不伪装） | 已做得很好，建议保持，不在本报告"改进"范围内 |

---

## 6. 验证方式（改动后按仓库规矩）

1. `qmllint` 目标 qml，退出码 0（查不出类型缺失，仅作第一道）。
2. `pwsh -NoProfile -File tools\build.ps1`（或 `run-tests.ps1` 自带构建）。
3. `pwsh -NoProfile -File tools\run-tests.ps1` 全量，退出码 0；结构改动同步 `tests/tst_mapqml.cpp` 断言（含缩进敏感项）。
4. QML 加载路径改动做真实启动冒烟（进程存活 + stderr 无 QML 报错）。
5. 布局类改动实测三档：1024×640 / 1280×720 / 1920×1080，外加触摸档（设置页强制开启）与三主题各一遍；重点看顶栏告警条、详情五列标签、全屏安全条。

---

## 附录 · 逐条索引

| ID | 主题 | 优先级 | 成本 | 关键依据 |
|---|---|---|---|---|
| A1 | 切机不换航线任务 | P0 | S | main.qml:515-527、1234-1245、3031 |
| A2 | 知悉集合永不清理 | P0 | S | main.qml:5241-5247、5239-5250 |
| A3 | 退格删航点（其它输入框） | P0 | S | main.qml:5175-5183、5492-5568、6120-6136；SettingsPage:948-957 |
| A4 | 取消清掉 SITL 勾选 | P1 | S | main.qml:3696-3707、3884-3896 |
| A5 | 四钮等宽紧邻 | P1 | S | main.qml:3710-3774 |
| A6 | 退出不区分飞行状态 | P1 | S | main.qml:5895-5925 |
| A7 | 模式下拉滞留目标态 | P1 | S | main.qml:3624-3648 |
| A8 | 航点热区 26px | P1 | S | main.qml:4192、4239-4241、3290 |
| A9 | 门禁静默禁用/只读被挡 | P0 | M | main.qml:3062-3096、3556-3571；missioncontrol.cpp:47-68 |
| B1 | 起飞高度 ±1 | P1 | S | main.qml:197、3670-3695 |
| B2 | 航点高度只能步进 | P1 | S | main.qml:1155-1161、3403-3442 |
| B3 | 无切 AUTO 引导/无一致性 | P0 | M | main.qml:3059-3061、3181-3185、3229-3262 |
| B4 | 参数无入口 | P1 | M | main.qml:2385-2388；parametercontrol.h:29-82 |
| B5 | 航线编辑跨页往返 | P1 | M | main.qml:3046-3058、4077-4083、3355-3442 |
| B6 | 同名静默覆盖 | P2 | S | main.qml:1198-1209、5310-5315；missionfile.cpp:110-124 |
| B7 | 删除无撤销 | P2 | M | main.qml:1106-1113、3390-3398 |
| B8 | 模式切换每次确认 | P2 | S | main.qml:222-235、3639-3648 |
| C1 | 图传指标未消费 | P1 | S | videocontroller.h:42-47；main.qml:2831-2836 |
| C2 | 链路诊断未暴露 | P1 | S | mavlinklink.h:23-26、69-73；SettingsPage:934-940 |
| C3 | 告警模型全清重建 | P2 | M | main.qml:438-470、533-567、1739-1760 |
| C4 | 仅保留一条 STATUSTEXT | P2 | M | vehiclestate.h:103-104；main.qml:468-470 |
| C5 | GPS 仅 warn | P2 | S | main.qml:445-467 |
| C6 | 低电阈值写死 | P2 | M | main.qml:454-464、2049-2051 |
| C7 | 全屏解锁无原因 | P1 | S | main.qml:5021-5034、3819-3826 |
| C8 | 状态文本三重 | P2 | S | main.qml:3783-3826 |
| D1 | 顶栏挤压告警条 | P1 | M | main.qml:1430-1831、1575-1654 |
| D2 | 图传 chip 无上限 | P1 | S | main.qml:1517-1538；videocontroller.cpp:432 |
| D3 | 44px 塞 32px 顶栏 | P1 | S | main.qml:1420、1542-1548、1569-1571 |
| D4 | 永久 — 占位行 | P2 | M | main.qml:2487-2503 等五处；TelemetryRow:20-52 |
| D5 | 六字标签截断 | P2 | S | TelemetryRow:41-42；main.qml:2467、2544-2587 |
| D6 | 空标题行 | P2 | S | main.qml:1925-1940 |
| D7 | 高度预算/断点 | P1 | — | 既有评审 |
| E1 | 空态文案指错位置 | P1 | S | main.qml:4775-4777、1539-1548 |
| E2 | 无飞机显示"自检通过" | P2 | S | main.qml:697、1683-1690 |
| E3 | 位置无效无说明 | P2 | S | main.qml:4298-4305、4372-4400 |
| E4 | 预设写死示例 IP | P2 | S | main.qml:5421-5424 |
| E5 | 设置页无 Esc | P2 | S | SettingsPage:130-157 |
| F1 | 残留 "white" | P2 | S | main.qml:4212、4220、4284、4291、4431；Theme:336 |
| F2 | 字号旁路 | P2 | S/M | 既有评审 + main.qml 约 26 处 |
| G1 | 曲线不可见仍全量 | P1 | S | main.qml:995-1013、1057-1065、2963-3011；TelemetryChart:47 |
| G2 | 遥测刷新粒度粗 | P2 | M | main.qml:400-495、533-567 |
