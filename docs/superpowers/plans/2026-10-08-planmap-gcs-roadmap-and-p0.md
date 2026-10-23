# PlanMap 地面站功能路线与 P0 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **2026-10-20 更新**：产品优先级任务总规划已迁移至 [2026-10-20 任务总规划](2026-10-20-planmap-product-roadmap-p0-p1-p2.md)，本文第二节"总体路线"的 P0/P1/P2 排定不再作为优先级依据；本文的 P0 设计与验收细节仍是有效实现基线。

**Goal:** 将 PlanMap 从“遥测显示与基础航线编辑原型”逐步建设为具备飞行安全闭环、任务规划、配置诊断和多机管理能力的地面站，并首先完成仅供显式启用的 SITL 飞行控制闭环。

**Architecture:** 保持现有 Qt 5.12 + QML + MAVLink 分层。`MavlinkLink` 只负责 UDP 字节与 MAVLink 报文，新增 `FlightControl` 负责控制命令、安全门禁、ACK/超时和面向 QML 的状态，`VehicleState/VehicleRegistry` 继续负责飞控状态。QML 只调用 `FlightControl` 的安全 API，不直接拼装 MAVLink 报文。

**Tech Stack:** Qt 5.12.12, C++14, Qt Quick Controls 2, QtTest, MAVLink ardupilotmega dialect, ArduPilot SITL.

---

## 一、现状基线

当前已具备：

- UDP MAVLink 14550 接收、peer 学习和 GCS 心跳；
- `HEARTBEAT`、`ATTITUDE`、`VFR_HUD`、`GLOBAL_POSITION_INT`、`GPS_RAW_INT`、电池、Home、STATUSTEXT 解析；
- 当前飞机状态、基础遥测、姿态仪、罗盘、地图飞机标记；
- 本地 WPL110 航线保存、载入、编辑；
- SITL 启动、检查和停止脚本。

当前缺少的关键事实：

- `MavlinkLink::sendMessage()` 尚无面向业务的控制封装；
- 没有解锁、上锁、起飞、降落、返航和模式切换 UI；
- 没有 COMMAND_ACK 等控制结果状态机；
- `VehicleRegistry` 已能保存多机，但 QML 只展示当前飞机；
- 航线只在本地编辑，尚未上传、下载或与飞控任务同步；
- 参数、校准、日志、视频、离线地图和串口链路尚未完成。

---

## 二、总体路线

### P0：飞行控制与安全闭环

目标：操作员可以在 PlanMap 中对 SITL 执行有限且可确认的飞行控制，并能知道指令是否成功。

范围：

1. 控制服务：模式切换、解锁、上锁、起飞、RTL、LAND；
2. 安全门禁：链路、心跳、当前飞机、位置/GPS/Home、输入高度；
3. ACK、超时、拒绝和飞控 `STATUSTEXT` 反馈；
4. QML 控制按钮、确认流程、禁用态、状态反馈；
5. 常驻告警增强：链路、GPS、位置、姿态、电池、飞控文本。

P0 不包含：

- 自动任务上传；
- 多机控制选择；
- 参数写入；
- 真机解锁专用流程；
- 视频和串口链路。

### P1：任务与多机作业

1. 任务上传、下载、清除和 `MISSION_ACK`；
2. 当前任务与飞控任务同步状态；
3. 当前执行航点、任务暂停/继续；
4. Home、跟随、轨迹、比例尺、自动缩放；
5. 多机地图标记、机队列表、当前飞机切换；
6. 航拍 Survey、ROI、拍照、录像、Loiter、Delay；
7. GeoFence 与 Rally Points；
8. WGS84 与地图显示坐标转换层。

### P2：配置、诊断与扩展

1. Fly / Plan / Setup / Analyze 顶层工作流；
2. 参数搜索、读写、恢复和变更确认；
3. 加速度计、罗盘、水平仪、RC、ESC 等校准；
4. failsafe、围栏、电池和飞行模式配置；
5. MAVLink Inspector、MAVLink Console、STATUSTEXT 历史；
6. DataFlash/Telemetry 日志下载、曲线和回放；
7. 串口 MAVLink；
8. 视频源配置、FFmpeg 解码、断流重连；
9. MBTiles 离线地图和地图源切换。

---

## 三、P0 设计与验收

### 控制命令

`FlightControl` 提供以下 QML API：

```cpp
Q_INVOKABLE bool arm();
Q_INVOKABLE bool disarm();
Q_INVOKABLE bool takeoff(double altitudeMeters);
Q_INVOKABLE bool setMode(const QString &mode);
Q_INVOKABLE bool rtl();
Q_INVOKABLE bool land();
Q_INVOKABLE void clearStatus();
```

支持模式：

```text
STABILIZE, ALT_HOLD, LOITER, GUIDED, POSHOLD, BRAKE
```

`AUTO` 不在 P0 放行列表内；`RTL`、`LAND` 通过专用动作执行，不作为普通模式切换入口。

控制报文：

- 解锁/上锁：`COMMAND_LONG + MAV_CMD_COMPONENT_ARM_DISARM`；
- 起飞：`COMMAND_LONG + MAV_CMD_NAV_TAKEOFF`；
- RTL：`COMMAND_LONG + MAV_CMD_NAV_RETURN_TO_LAUNCH`；
- LAND：`COMMAND_LONG + MAV_CMD_NAV_LAND`；
- 模式切换：`COMMAND_LONG + MAV_CMD_DO_SET_MODE`，等待 `COMMAND_ACK` 后再等待 `HEARTBEAT` 确认目标模式。

### 安全门禁

所有命令必须满足：

- 进程环境变量 `PLANMAP_SITL_CONTROLS=1`；
- MAVLink 链路状态为 `Connected`；
- 当前飞机存在且心跳未超时；
- 命令目标 sysid 明确；
- 没有另一条控制命令处于等待 ACK 状态。

额外规则：

- 起飞：高度必须在 `1..100m`，飞机已解锁、处于 GUIDED 模式，且 GPS 与位置有效；
- RTL：飞机已解锁，GPS 有效且 Home 有效；
- LAND：飞机已解锁，链路与心跳有效；
- 解锁：链路与心跳有效；若飞控拒绝，原样显示拒绝原因；
- 上锁：只有飞机已报告在地面时才允许；不提供强制上锁；
- Home 与落地状态按遥测 stale timeout 失效；过期落地状态不得用于上锁，过期 Home 不得用于返航；
- 任何命令发送前，QML 必须完成高风险动作确认。

### ACK/超时

- `COMMAND_ACK` 按 command id 匹配当前请求；
- 同时校验 ACK 来自目标 sysid/component，忽略其他组件的同命令 ACK；
- `MAV_RESULT_ACCEPTED` 视为成功；
- `MAV_RESULT_IN_PROGRESS` 保持等待；
- `MAV_RESULT_DENIED`、`MAV_RESULT_FAILED`、`MAV_RESULT_TEMPORARILY_REJECTED`、`MAV_RESULT_UNSUPPORTED` 视为失败；
- 3 秒未收到 ACK，显示“等待飞控确认超时”；
- 模式切换从发送后即等待心跳中的目标模式；ACK 接受/缺失时均可由目标模式心跳确认，ACK 拒绝仍立即失败，超过 5 秒视为失败；
- 新命令覆盖前必须先结束上一条命令，避免并发控制。

### QML 交互

控制区必须提供：

- 当前模式下拉菜单；
- 解锁/上锁按钮；
- 起飞高度输入或步进控件；
- 起飞、返航、降落按钮；
- 命令执行中禁用相关按钮；
- 危险动作确认区；
- 最近一条命令状态、结果、拒绝原因和超时；
- 飞控最新 `STATUSTEXT`。

按钮在门禁不满足时必须禁用，并通过状态文字说明原因，不能只用灰色。

### P0 验收

在 SITL 中完成：

1. 连接状态进入“已连接”；
2. 选择 `GUIDED`；
3. 解锁；
4. 起飞到 10m；
5. 切换 `LOITER`；
6. 执行 RTL；
7. 执行 LAND；
8. 关闭 SITL 后控制按钮禁用，界面显示链路丢失；
9. 伪造 DENIED/超时 ACK，界面显示失败而不是“成功”；
10. 全量 QtTest 通过，GUI 启动无 QML 错误。

当前进度（2026-10-08）：P0 本地实现、QtTest、主程序构建和 GUI 启动检查已完成；第 1–9 项的 VM SITL 实际命令往返尚未执行，因此 P0 的 SITL 集成验收保持未完成，不以模拟 ACK 代替。

---

## 四、P0 文件与任务

### Task 1: 新增 FlightControl 领域服务

**Files:**

- Create: `PlanMap/src/control/flightcontrol.h`
- Create: `PlanMap/src/control/flightcontrol.cpp`
- Modify: `PlanMap/PlanMap.pro`
- Test: `PlanMap/tests/tst_flightcontrol.h`
- Test: `PlanMap/tests/tst_flightcontrol.cpp`
- Modify: `PlanMap/tests/tests.pro`
- Modify: `PlanMap/tests/main.cpp`

- [x] 写测试：未连接时控制命令拒绝并返回可读原因；
- [x] 写测试：起飞拒绝非法高度、无 GPS、无位置；
- [x] 写测试：解锁、起飞、RTL、LAND 生成正确 `COMMAND_LONG`；
- [x] 写测试：模式字符串映射到正确 ArduCopter custom mode；
- [x] 写测试：`COMMAND_ACK` accepted/denied/timeout、错误组件和发送失败状态正确；
- [x] 运行测试确认先失败；
- [x] 实现 `FlightControl` 状态属性和命令状态机；
- [x] 运行测试确认通过。

### Task 2: 接入主程序和 QML 上下文

**Files:**

- Modify: `PlanMap/src/main.cpp`
- Modify: `PlanMap/qml/main.qml`
- Test: `PlanMap/tests/tst_mapqml.cpp`

- [x] 写 QML 契约测试：控制按钮、确认区、命令状态文本存在；
- [x] 运行测试确认失败；
- [x] 创建 `FlightControl`，连接 `MavlinkLink::messageReceived`、`VehicleRegistry::currentChanged` 和链路状态；
- [x] 注册 `flightControl` context property；
- [x] 在 QML 增加控制 API 调用、安全确认、动作禁用态和状态绑定；
- [x] 运行测试确认通过。

### Task 3: 完成安全告警和状态反馈

**Files:**

- Modify: `PlanMap/src/core/vehiclestate.h`
- Modify: `PlanMap/src/core/vehiclestate.cpp`
- Modify: `PlanMap/qml/main.qml`
- Test: `PlanMap/tests/tst_vehiclestate.cpp`
- Test: `PlanMap/tests/tst_flightcontrol.cpp`

- [x] 增加 GPS、位置、Home、飞控文本的可读门禁原因；
- [x] 将最新 `STATUSTEXT` 显示到控制区，并将高优先级文本汇入常驻告警；
- [x] 增加拒绝、超时、链路丢失状态的稳定显示；
- [x] 补充 Home、落地状态 stale 测试；
- [x] 运行全量测试。

### Task 4: P0 SITL 集成验证

**Files:**

- Modify if needed: `tools/sim/README.md`
- Modify if needed: `tools/sim/check_sim.sh`
- Create if needed: `tools/sim/verify_control.sh`

- [ ] 启动 VM SITL；
- [ ] 启动启用 SITL 控制的 PlanMap；
- [ ] 按 P0 验收顺序执行控制；
- [ ] 记录每一步 UI 状态和 SITL 模式/解锁状态；
- [ ] 停止 SITL，确认 UI 禁止控制；
- [ ] 保存验证日志。

---

## 五、后续阶段拆分建议

P0 完成后，每个阶段单独建立计划并单独验收：

1. `planmap-mission-sync`: 任务上传/下载/清除与执行状态；
2. `planmap-multi-vehicle`: 多机 registry、选择、标记和任务隔离；
3. `planmap-map-operations`: 跟随、轨迹、Home、比例尺、坐标转换；
4. `planmap-setup`: 参数、校准、failsafe、围栏；
5. `planmap-analyze`: 日志、Inspector、Console、回放；
6. `planmap-video-serial`: 视频和串口 MAVLink。

每个后续计划必须继续遵循：先写失败测试，确认失败，再写最小实现，最后执行全量构建和 SITL 验证。

本地验证记录（2026-10-08）：QtTest 六个类共 60 项通过；`qmllint` 与 `git diff --check` 通过；独立目录 release 构建成功，GUI 启动烟测运行 7 秒后正常存活且未输出 QML 错误。VM SITL 指令联调未运行。

---

## 六、计划自检

- P0、P1、P2 的边界明确，没有把任务上传或参数写入混入 P0；
- 控制逻辑放在 C++ 服务，不让 QML 直接构造 MAVLink 报文；
- ACK、超时、拒绝和链路丢失都有明确结果；
- 每个新增生产接口都有对应测试任务；
- 验收包含正常路径和安全失败路径；
- 没有使用 TBD、TODO 或未定义的接口名称。
