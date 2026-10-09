# PlanMap 任务协议（Mission Sync）：上传航线 + AUTO 模式

## Context

用户在 SITL 环境下已跑通链路、遥测、解锁/起飞/返航/降落（Phase 1 + P0 成果），但地图上编辑的航线只存地面站本地（missionModel + .waypoints 文件），从未上传到飞控；模式表也没有 AUTO（custom_mode=3），导致"不能按航线飞行"。

本计划实现 MAVLink Mission Protocol 的**上传方向**与 AUTO 模式：上传航线 → 切 AUTO → 按航线飞行。对应路线图（docs/superpowers/plans/2026-10-08-planmap-gcs-roadmap-and-p0.md）"P1：任务与多机作业"的第一步。任务下载/清除/Survey 等不在本次范围。

**已有设施（复用，不重造）**：
- `MavlinkLink::sendMessage(const mavlink_message_t&)` 通用发送（src/link/mavlinklink.h:44）
- FlightControl 的状态机模式（beginPending/finishSuccess/finishFailure + QTimer）与 SITL 门禁（`PLANMAP_SITL_CONTROLS`）
- QML `missionToVariantList()`（main.qml:541）——本地航点 {seq(1起), cmd, lat/lon(度), alt(米)}
- VehicleState 的 missionCurrentValid/currentWaypoint/missionTotal（Phase 1 已接，上传后可直接显示执行进度）
- 测试 harness：tst_flightcontrol.cpp 的真实 UDP 对发模式（QUdpSocket peer + MavlinkLink.start(0) + handleDatagram 注入 + receiveMessage 轮询）

## 设计决策

1. **独立 `MissionControl` 类**（src/control/missioncontrol.h/.cpp），与 FlightControl 同构：
   - 构造 `(MavlinkLink*, VehicleRegistry*, bool enabled, QObject*)`——上传也是主动控制指令，复用同一 `PLANMAP_SITL_CONTROLS` 门禁与 blockReason 文案风格
   - `enum UploadState { Idle=0, Uploading, Succeeded, Failed }`，Q_PROPERTY：`canUpload`（链路 Connected + 当前机心跳有效 + ArduPilot + 非 busy）、`blockReason`、`uploadState`、`progressSent`/`progressTotal`、`statusText`
   - `Q_INVOKABLE bool uploadMission(const QVariantList &waypoints)`——忽略传入 seq，按 index+1 重编号（防编辑后残留脏 seq）
   - `setStepTimeoutMs(2000)` / `setMaxRetries(3)` 可注入
   - 不做 clearMission/下载，注释留扩展点
2. **状态机最小化**：无显式状态枚举，仅 `m_busy + m_currentSeq（下一个等待被请求的 seq，初始 0）+ m_retries`：
   - 上传：校验门禁与非空 → 发 `MISSION_COUNT(target_sysid, target_comp, N+1)`，启动单次定时器
   - 收 `MISSION_REQUEST_INT(51)` **或** `MISSION_REQUEST(40)`（ArduPilot 两者都发，兼容成本为零，旧版 mavproxy 兜底）：`seq==m_currentSeq` → 发 MISSION_ITEM_INT、`m_currentSeq++`、清零 retries；`seq<m_currentSeq` → 对端丢包，重发该 item 不推进；越界忽略
   - 收 `MISSION_ACK`：type=0 → finishSuccess("任务已上传 N 航点")；非 0 → finishFailure（ack 结果映射文案）
   - 超时：`m_currentSeq==0` 重发 COUNT，否则重发 item(m_currentSeq-1)；retries>3 → Failed；链路丢失 → Failed（仿 FlightControl::onLinkStateChanged）
   - handleMessage 先按 sysid/compid 过滤；发送方 pack 用与 FlightControl.sendCommandLong 相同约定 **255/190**（flightcontrol.cpp:257），target = vehicle->sysid()/componentId()
3. **seq 0 对齐**：count=N+1，item0 发占位 home（cmd=16, frame=3, lat=0, lon=0, alt=0）——与 Mission Planner/QGC 惯例一致，本地 seq 1..N 与飞控 WP1..N 天然对齐（ArduPilot 对 item0 坐标不校验；此推断由步骤 6 SITL 实测兜底）
4. **MISSION_ITEM_INT 填充**：frame=3 (MAV_FRAME_GLOBAL_RELATIVE_ALT)、current=0、autocontinue=1、x=lat*1e7、y=lon*1e7、z=alt；param：16 航点全 0、22 起飞 p7=alt（与 FlightControl::takeoff 一致）、19 悬停 p1=0（ArduPilot 用 LOITER_TIME param1=0 表示无限）、20 返航全 0、21 降落 p1=0。不发明用户未编辑的参数
5. **AUTO 模式**：modeTable 加 `{"AUTO", 3}`，availableModes() 同步插入（QML 模式下拉直接吃 availableModes，零改动）
6. **上传后不自动切 AUTO / 不自动解锁**——用户手动操作，保持每步可见可控

## 实现步骤（TDD：先红后绿）

### 步骤 1：AUTO 模式（先红后绿）
- 改 `tests/tst_flightcontrol.cpp`：
  - `availableModesAreRestrictedToApprovedCopterModes`（326 行）：期望列表在 GUIDED 后插入 "AUTO"；被拒列表（340 行）删去 "AUTO"
  - `setModeSendsAcknowledgedCommand`（348 行）：追加 setMode("AUTO") 断言 command_long.param2 == 3
- 改 `src/control/flightcontrol.cpp`：modeTable 加 `{"AUTO", 3}`（:11-22），availableModes 同步（:85-94）
- 验证：`pwsh -NoProfile -File tools\run-tests.ps1 -Incremental -Class TestFlightControl`

### 步骤 2：MissionControl 骨架 + 门禁测试（红）
- 新建 `tests/tst_missioncontrol.h/.cpp`：Harness 复制 tst_flightcontrol 的 UDP 对发模式，成员换 MissionControl
- 用例：`uploadRejectsWithoutConnectedVehicle`（无机/心跳无效 → 返回 false 且 peer 无数据报）、`uploadRejectsWithEmptyMission`
- 登记：`tests/tests.pro` HEADERS/SOURCES 各加 missioncontrol 两行；`tests/main.cpp` 加 include + `runClass<TestMissionControl>`；`PlanMap.pro` HEADERS/SOURCES 各加一行
- 验证：`... -Class TestMissionControl`（新用例红）

### 步骤 3：成功流（红→绿）
- 用例：`uploadSendsMissionCountThenItemsOnRequest`（peer 逐条回 REQUEST_INT 驱动；断言首包 MSG 44、count==N+1、target_system==1）；`itemIntFieldsAreMappedCorrectly`（seq0 占位 home、seq1 x==lat*1e7/frame==3/current==0/autocontinue==1、五种 cmd 的 param 逐项断言、22 的 z==alt）；`ackAcceptedCompletesUpload`（MISSION_ACK type=0 → Succeeded、progressSent==N+1、statusText 含"已上传"）
- 实现 `missioncontrol.cpp` 主体（状态机按设计决策 2）

### 步骤 4：超时与失败路径（红→绿）
- `setStepTimeoutMs(20)` 加速：`requestTimeoutResendsMissionCount`、`itemTimeoutResendsSameItem`、`retryLimitFailsUpload`（3 次后 Failed 且 busy=false）、`rejectedAckFailsUpload`（type=3 → Failed 含拒绝文案）、`linkLossAbortsUpload`
- 验证：`... -Class TestMissionControl` 全绿

### 步骤 5：QML 接线
- `src/main.cpp`：flightControl 之后构造 MissionControl 并 `setContextProperty("missionControl", ...)`
- `qml/main.qml` 航线页签（1230 行"航线文件"按钮旁）加"上传任务"ActionButton：`enabled: missionControl.canUpload && missionModel.count > 0`，onClicked `missionControl.uploadMission(root.missionToVariantList())`；旁边 statusText 绑定 `missionControl.statusText`（Uploading 时显示 `progressSent + " / " + progressTotal`）
- 顺手修正 main.qml:446 cmd 19 注释：19 是 `MAV_CMD_NAV_LOITER_TIME`（17 才是 UNLIM；ArduPilot Copter 用 19+param1=0 表示无限悬停）
- 详情页"当前航点 x / y"（1043-1049 行附近）已有，不改
- 验证：`... -Class TestMapQml`

### 步骤 6：全量回归 + SITL 实测
- `pwsh -NoProfile -File tools\run-tests.ps1 -Incremental` 全绿
- `pwsh -NoProfile -File tools\build.ps1` 构建产物
- SITL 实测（用户配合）：虚拟机 SITL 发流到 14550 → 上传任务 → 观察 MISSION_CURRENT.total 回报 N+1 → 切 AUTO + 解锁 → 飞机按航线巡航、UI 当前航点推进
- 核对：`git diff --check`；计划复选框打勾

## 关键文件
- 新建：`PlanMap/src/control/missioncontrol.h` / `.cpp`（核心状态机）
- 新建：`PlanMap/tests/tst_missioncontrol.h` / `.cpp`
- 修改：`PlanMap/src/control/flightcontrol.cpp`（AUTO）、`PlanMap/src/main.cpp`（注册）、`PlanMap/qml/main.qml`（按钮/状态/注释）、`PlanMap/PlanMap.pro`、`PlanMap/tests/tests.pro`、`PlanMap/tests/main.cpp`、`PlanMap/tests/tst_flightcontrol.cpp`

## 风险与边界
- item0 占位 home 被 ArduPilot 接受是协议惯例推断，步骤 6 实测兜底；若 SITL 拒绝则改发真实 home（VehicleState homeLat/homeLon 已有）
- 旧版飞控只发 MISSION_REQUEST(40)：步骤 3 已双 msgid 兼容
- 上传中用户切飞机/断链：状态机链路丢失即 Failed，无跨机残留状态
- 不含：任务下载、清除任务、Survey/ROI、GeoFence、自动切 AUTO
