# Fly Cockpit Phase 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** 补齐 Fly 当前飞机的导航、Home、链路、飞控健康和多电池遥测，并确保无效数据与窄窗口布局不会误导或溢出。

**Architecture:** MAVLink 解码继续留在 `VehicleState`，以带有效性状态的 Qt 属性提供给 QML。QML 只负责显示与分组，不解析协议；现有链接、地图和控制逻辑保持原样，关键仪表与告警常驻，低优先级详情和控制放入可滚动的分组面板。

**Tech Stack:** Qt 5.12、C++14、QtTest、Qt Quick/QML、仓库内生成的 MAVLink common dialect。

---

## 范围与约束

- 本计划只执行已批准 spec 的阶段 1。MBTiles、视频、参数写入、任务上传下载、录制回放和多机交互不在范围内。
- 沿用周期遥测 3000 ms stale 超时；Home 与一次性 `FLIGHT_INFORMATION` 不因 3 秒未重复而失效。
- 电池低告警阈值为有效剩余量 `< 20%`。MAVLink 未提供的字段用“—”呈现。
- 电池电流按 MAVLink centiampere 转为 A；传感器状态必须区分未安装、未启用、正常、故障、未知。
- 不清理 `build-tests`，其中有用户保留的测试日志。验证用 `tools/run-tests.ps1 -Incremental`；若需干净构建，使用独立临时目录。
- 现有工作区有未提交改动，不执行 reset、checkout、stash 或自动提交；只增量编辑本计划列出的源文件。

## 文件职责

- `PlanMap/src/core/vehiclestate.h/.cpp`：MAVLink 状态解析、单位换算、有效性与 stale 处理、计算 Home 导航数据。
- `PlanMap/tests/tst_vehiclestate.h/.cpp`：消息打包、状态转换、单位、sentinel 和超时测试。
- `PlanMap/qml/components/AttitudeIndicator.qml`：姿态无效/超时遮罩。
- `PlanMap/qml/components/CompassGauge.qml`：无有效航向时的显式无效呈现。
- `PlanMap/qml/main.qml`：当前遥测派生、告警、导航/健康/动力分组及响应式右侧工作区。
- `PlanMap/tests/tst_mapqml.h/.cpp`：QML 遥测绑定、失效提示、内部滚动与响应式布局契约。
- `PRODUCT.md`：从已批准 spec 固化产品目标和安全呈现原则，供后续 UI 工作复用。

## VehicleState 属性契约

- 导航：`missionCurrentValid`、`currentWaypoint`、`missionTotal`、`navigationTargetValid`、`targetDistance`、`targetBearing`、`homeNavigationValid`、`homeDistance`、`homeBearing`。
- 定位：`hdopValid` 独立表达 HDOP 是否由 GPS 报文有效提供；GPS fix 无效不把 HDOP sentinel 写成 0。
- 无线电：`radioStatusValid`、`radioRssi`、`radioRemoteRssi`、`radioTxBuffer`、`radioNoise`、`radioRemoteNoise`、`radioRxErrors`、`radioFixedErrors`。RSSI/noise 保留设备相关原始值；`255` 为无效值，只有 `radioTxBuffer` 按百分比解释。
- 飞控健康：`sysStatusValid`、`sensorHealth`、`ekfStatusValid`、`ekfStatusFlags`。`sensorHealth` 是按稳定传感器顺序排列的 QVariantMap 列表，每项包含 `name`、`status`；状态为“未安装 / 未启用 / 正常 / 故障 / 未知”。
- 飞行时间：`flightTimeValid`、`flightTimeSeconds`、`flightTimeSource`。`FLIGHT_INFORMATION.arming_time_utc` 与 `takeoff_time_utc` 按生成协议注释视为自系统启动以来的微秒值，不用墙上 UTC 解释。
- 电池：`batteries` 为按 `BATTERY_STATUS.id` 升序的 QVariantMap 列表，键为 `id`、`source`、`voltage`、`voltageValid`、`cellVoltages`、`current`、`currentValid`、`remaining`、`remainingValid`、`consumedMah`、`consumedValid`。聚合回退项的 `source` 为 `"SYS_STATUS"`，MAVLink 明细为 `"BATTERY_STATUS"`。

## Task 1: 导航目标与 Home 导航数据

**Files:**
- Modify: `PlanMap/src/core/vehiclestate.h`
- Modify: `PlanMap/src/core/vehiclestate.cpp`
- Modify: `PlanMap/tests/tst_vehiclestate.h`
- Modify: `PlanMap/tests/tst_vehiclestate.cpp`

- [x] **Step 1: 先写目标遥测与 Home 几何测试**

为 `TestVehicleState` 增加 `missionCurrentUpdatesSequence()`、`navControllerOutputUpdatesTarget()`、`computesHomeDistanceAndBearing()`、`homeRemainsValidWithoutRepeat()`、`navigationTargetBecomesStale()`。测试分别打包 `MISSION_CURRENT`、`NAV_CONTROLLER_OUTPUT`、不同经纬度的 `HOME_POSITION` 与 `GLOBAL_POSITION_INT`，断言序号、目标距离/方位、赤道向东约一度的距离约 111195 m、方位 90°、无任务 sentinel 无效、目标超时独立失效以及 Home 不因普通周期 stale 超时失效。

- [x] **Step 2: 运行单类测试并确认按预期失败**

运行 `.\tools\run-tests.ps1 -Incremental -Class TestVehicleState`。新增测试必须因缺少对应状态属性/行为而失败，不得先改生产代码。

- [x] **Step 3: 增加最小状态接口与消息解析**

添加 `missionCurrentValid`、`currentWaypoint`、`missionTotal`、`navigationTargetValid`、`targetDistance`、`targetBearing`、`homeDistance`、`homeBearing` 与 `homeNavigationValid` Qt 属性。`MISSION_CURRENT` 和 `NAV_CONTROLLER_OUTPUT` 各自维护 `QElapsedTimer`，进入 stale 时只使对应数据无效；Home 坐标保留为 last-known。Home 距离使用 haversine，方位用 `atan2` 并归一化到 `[0, 360)`；缺少有效 Home 或位置时，计算结果保持无效而非输出 0。

- [x] **Step 4: 重跑单类并确认通过**

再次运行 `.\tools\run-tests.ps1 -Incremental -Class TestVehicleState`。新增导航/Home 测试和原状态测试均通过。

## Task 2: 链路、传感器/EKF 与飞行时间

**Files:**
- Modify: `PlanMap/src/core/vehiclestate.h`
- Modify: `PlanMap/src/core/vehiclestate.cpp`
- Modify: `PlanMap/tests/tst_vehiclestate.h`
- Modify: `PlanMap/tests/tst_vehiclestate.cpp`

- [x] **Step 1: 先写健康与失效测试**

增加 `radioStatusExposesReportedMetrics()`、`systemSensorsDistinguishHealthStates()`、`ekfFlagsBecomeStale()`、`flightInformationUsesTakeoffTime()`、`observedArmedDurationHasExplicitSource()`。覆盖 `RADIO_STATUS` 原始 RSSI/噪声/缓冲/错误计数、`SYS_STATUS` present/enabled/health 位图的四种解释、EKF 标志及 3 秒 stale、`time_boot_ms` 与 `takeoff_time_utc` 的相减结果、已降落时用 `landing_time` 固定最终时长，以及无起飞基准时地面站观测解锁时长。

- [x] **Step 2: 确认测试因缺少状态而失败**

运行 `.\tools\run-tests.ps1 -Incremental -Class TestVehicleState`，确认失败点对应尚未提供的属性或解析行为。

- [x] **Step 3: 实现健康状态与一次性飞行信息**

增加 radio、SYS_STATUS、EKF 各自的有效标记和 stale 计时器，并增加 `sensorHealth` 与 `ekfStatusFlags` 可读属性。sensorHealth 项依序映射为“未安装 / 未启用 / 正常 / 故障”，整个 SYS_STATUS 过期时映射为“未知”。`FLIGHT_INFORMATION` 的起飞计数非零时，用 `time_boot_ms * 1000 - takeoff_time_utc` 得到当前已飞时长，之后使用本地 `QElapsedTimer` 推进；`landing_time` 非零时用它减去起飞计数形成固定最终时长。没有有效起飞基准时用 HEARTBEAT 解锁沿启动本地计时，并通过 `flightTimeSource` 明确标记为“地面站观测解锁时长”。

- [x] **Step 4: 确认单类测试通过**

重跑 `.\tools\run-tests.ps1 -Incremental -Class TestVehicleState`，确认 radio/SYS_STATUS/EKF 周期 stale、生效与恢复、一次性信息保留和飞行时间来源测试通过。

## Task 3: 多电池与 GPS 缺失值

**Files:**
- Modify: `PlanMap/src/core/vehiclestate.h`
- Modify: `PlanMap/src/core/vehiclestate.cpp`
- Modify: `PlanMap/tests/tst_vehiclestate.h`
- Modify: `PlanMap/tests/tst_vehiclestate.cpp`

- [x] **Step 1: 先写多电池、单位和 sentinel 测试**

增加 `batteriesRemainSeparatedById()`、`batterySentinelsStayUnavailable()`、`sysStatusIsSingleBatteryFallback()`、`batteryCurrentUsesCentiampUnits()`、`gpsHdopSentinelIsUnavailable()`。两条不同 ID 的 `BATTERY_STATUS` 必须维持独立值；缺失 current/capacity/cell voltage/remaining 均不可被显示为 0；没有收到任何 `BATTERY_STATUS` 时才允许 SYS_STATUS 提供标明来源的聚合电池。

- [x] **Step 2: 确认测试按预期失败**

运行 `.\tools\run-tests.ps1 -Incremental -Class TestVehicleState`，检查失败是缺少按 ID 分组或字段有效性，而不是打包参数错误。

- [x] **Step 3: 实现电池记录与字段有效性**

用按 `BATTERY_STATUS.id` 排序的容器保存每块电池，向 QML 提供契约中定义的 `batteries` QVariantList。每块电池单独跟踪 3 秒 stale；无 BATTERY_STATUS 时仅提供一个 `source == "SYS_STATUS"` 的聚合回退项。保持现有单电池便捷属性兼容，并把两个 MAVLink 电流字段从 cA 正确换算为 A。GPS `eph == UINT16_MAX` 时令 `hdopValid` 为 false，不写入 0。

- [x] **Step 4: 确认单类测试通过**

重跑 `.\tools\run-tests.ps1 -Incremental -Class TestVehicleState`，确认字段有效性、不同 ID 隔离、回退来源、单位和 stale 测试通过。

## Task 4: Fly 呈现与窗口适配

**Files:**
- Modify: `PlanMap/qml/components/AttitudeIndicator.qml`
- Modify: `PlanMap/qml/components/CompassGauge.qml`
- Modify: `PlanMap/qml/main.qml`
- Modify: `PlanMap/tests/tst_mapqml.h`
- Modify: `PlanMap/tests/tst_mapqml.cpp`

- [x] **Step 1: 先扩展 QML 契约测试**

增加契约断言：Home/航点/无线电/传感器/EKF/飞行时间/电池数据都绑定到 `VehicleState`；姿态与罗盘均有 `valid` 状态；导航详情、健康列表和电池列表在面板内部裁剪/滚动；告警明确覆盖姿态失效、链路与电池低于 20%；关键值容器存在 1 列回流断点。先运行 `.\tools\run-tests.ps1 -Incremental -Class TestMapQml`，确认新增契约失败。

- [x] **Step 2: 接入仪表有效性与 telemetry 绑定**

`AttitudeIndicator` 收到无效姿态时覆盖“等待姿态 / 姿态超时”遮罩，不再把 0°中性姿态表现成实时读数；罗盘航向无效时遮蔽指针并显示无数据。`main.qml` 只消费 C++ 属性；Home/导航目标使用独立有效标记，radio 未报时显示“无无线电数据”，GPS sentinel 显示“—”，各电池按 id 动态渲染。

- [x] **Step 3: 将低优先级内容放进可滚动分组**

保留告警条、姿态/罗盘和关键遥测常驻。导航、动力、定位健康、链路详情使用裁剪的内部滚动区域。把现有飞控控制和辅助操作移入单独的“控制”页签，避免它们挤压详情区；不更改控制命令逻辑或 SITL 门禁。

- [x] **Step 4: 验证 QML 契约与尺寸边界**

运行 `.\tools\run-tests.ps1 -Incremental -Class TestMapQml`。检查 1024×640、1280×720、1600×900 下右栏/关键指标/详情区无横向越界、无互相遮挡，详情滚动不覆盖告警和仪表；不能仅依赖静态文本断言宣布视觉验收通过。

## Task 5: 全量回归与交付核对

**Files:**
- Verify: `PlanMap/PlanMap.pro`
- Verify: `PlanMap/tests/tests.pro`
- Verify: `tools/run-tests.ps1`
- Verify: `tools/build.ps1`

- [x] **Step 1: 运行全量测试**

运行 `.\tools\run-tests.ps1 -Incremental`。预期所有测试类退出码为 0；若出现失败，先定位失败类别再修复。

- [x] **Step 2: 构建桌面程序**

运行 `.\tools\build.ps1`。预期 qmake 与 MinGW 构建成功，产物为 `build-release\release\PlanMap.exe`。

- [x] **Step 3: 对照 spec 核对实现**

逐项检查导航目标/Home、radio、SYS_STATUS、EKF、飞行时间、多电池、GPS sentinel、stale 独立性、20% 告警与三种尺寸验收；明确记录未能实际运行 ArduCopter SITL 或 GUI 尺寸测试的项目，不将静态检查写成已通过。

- [x] **Step 4: 检查差异边界**

运行 `git diff --check`，检查只改动本计划范围内的文件；特别确认现有未提交的控制、地图、MAVLink 解析与构建部署改动仍保留且未被重写或提交。
