# 任务下载/清除与参数系统实施方案

日期：2026-10-09
前置：真机差距分析（本会话）确认"任务上传/下载"与"参数读写"是真机地面站的核心缺口。

## 一、现状基线（已交叉验证的事实）

- `src/control/flightcontrol.{h,cpp}`：COMMAND_LONG + ACK 状态机 + SITL 门禁 + QML 控制区，已完成（81 项测试全绿）。
- `src/control/missioncontrol.{h,cpp}`（296 行）：**任务上传方向已实现**（MISSION_COUNT → REQUEST_INT → ITEM_INT → ACK，含单发 QTimer 重试），头文件注释明示"下载/清除是 handleMessage 的 msgid 分支扩展点"。**未接入 main.cpp/QML**（用户已确认）。
- MAVLink 头文件齐备：`ardupilotmega/mavlink.h`（唯一包含点 `src/link/mavlinkchannel.h`）；common 下 `mission_item_int / mission_request_int / mission_count / mission_ack / param_value / param_request_read / param_request_list / param_set` 均存在。MISSION 系列带尾参 `mission_type`（一律 `MAV_MISSION_TYPE_MISSION`）。
- 测试基建：`tests/tests.pro` + `tests/main.cpp` 的 `runClass<T>()` + `PLANMAP_TEST_CLASS` 环境变量；结果必须写文件（stdout 被吞）：`tools/run-tests.ps1 -Incremental -Class <ClassName>`。
- 构建产物：`tools/build.ps1` → `build-release\release\PlanMap.exe`。

### 探索污染警告（实施纪律）

本次规划期间工具输出多次自相矛盾（.pro 出现 4 个版本、main.cpp 两个版本、文件名大小写漂移）。因此：

1. **每个文件动手前先 Read 实际内容**，不信任本计划里的行号与片段；
2. 文件名/符号大小写以磁盘实际为准（如 mission vs mission 变体）；
3. 每完成一步立即跑对应测试类，用测试结果而非目测确认。

## 二、阶段 A：任务子系统（接入 + 下载 + 清除 + 设置当前航点）

### Task A1: 接入 MissionControl 到 main 与 QML（上传通路打通）

- Modify: `src/main.cpp` — 实例化 `MissionControl`（与 FlightControl 同参：`&mavlinkLink, &vehicleRegistry, sitlControlsEnabled, &app`），`setContextProperty("missionControl", ...)`。
- Modify: `qml/main.qml` — `missionFileDialog` 内新增"上传到飞控"按钮：调 `missionControl.uploadMission(missionToVariantList())`；绑定 `busy/uploadState/progressSent/progressTotal/statusText`；上传中禁用保存/载入按钮；`uploadState===Failed` 红色状态行。
- Verify: SITL 中上传 3 航点，`MISSION_ACK ACCEPTED`，QML 显示"已上传"。

### Task A2: 下载 downloadMission（TDD：先写失败测试）

协议（ArduPilot 惯例，与上传方向对称）：

```
GCS → MISSION_REQUEST_LIST        (msgid 43, 尾参 mission_type)
FC  → MISSION_COUNT(N)            (msgid 44)
GCS → MISSION_REQUEST_INT(seq)    (旧版回 MISSION_REQUEST 40，载荷前缀一致，两者都接受)
FC  → MISSION_ITEM_INT(seq)       (msgid 38)
...                               循环 seq 0..N-1
FC  → MISSION_ACK(MAV_MISSION_ACCEPTED)
```

- `missioncontrol.h` 扩展：
  - `enum DownloadState { Idle, Downloading, Succeeded, Failed }` + `downloadState/progressReceived/progressTotal` 属性；
  - `Q_INVOKABLE bool downloadMission()`；信号 `void missionDownloaded(const QVariantList &waypoints);`
  - 复用 `m_timeoutTimer/m_retries/m_busy`：等 COUNT 超时重发 REQUEST_LIST；等 ITEM(seq) 超时重发 REQUEST_INT(seq)；重试上限同 `m_maxRetries`。
- `handleMessage` 新增分支（沿用现有 sysid/compid 过滤）：
  - `MISSION_COUNT`：记 `m_progressTotal=N`，发 `MISSION_REQUEST_INT(0)`；
  - `MISSION_REQUEST`/`MISSION_ITEM`/`MISSION_ITEM_INT`：decode 存入 `QVector<MissionItemRecord>`，请求下一条；
  - `MISSION_ACK`：ACCEPTED → 组装 `QVariantList`（**剥掉 seq 0 home**，与上传的占位 home 对称），字段 `{cmd, lat, lon, alt}`（lat/lon 除以 1e7，z 原样），emit `missionDownloaded` + Succeeded；其他 ACK → Failed（复用 `missionAckText`）。
  - N==0：直接 Succeeded + 空列表（statusText 说明"飞控任务为空"）。
- Test（`tests/tst_missioncontrol.cpp` 追加）：
  - 下载 3 项：注入 COUNT(3) → 断言收到 REQUEST_INT(0..2) → 逐条喂 ITEM_INT → 收 ACK 后 `missionDownloaded` 载荷与注入项一致（值、顺序、home 剥离）；
  - 超时重发：等 COUNT 超时 → 重发 REQUEST_LIST；等 ITEM 超时 → 重发同 seq 的 REQUEST_INT；
  - ACK 拒绝 → Failed；链路丢失 → Failed；COUNT(0) → 成功空列表；
  - busy 互斥：下载中 upload/clear/setCurrent 全部拒绝。

### Task A3: 清除 clearMission + 设置当前航点 setCurrentItem

- 两条都是 `COMMAND_LONG`，复用 FlightControl 的 ACK 匹配模式（匹配 msgid + target sysid/compid + command id）：
  - `clearMission()` → `MAV_CMD_MISSION_CLEAR(52)`；成功仅清飞控侧，本地草稿不动（statusText 说明）。
  - `setCurrentItem(int seq)` → `MAV_CMD_DO_SET_MISSION_CURRENT(201, param1=seq)`；成功后 `VehicleState::missionCurrent` 由飞控 `MISSION_CURRENT` 自动刷新（已有解析）。
- 与上传/下载互斥（busy 时拒绝）；门禁同 `blockReason()`。
- Test：ACK ACCEPTED → Succeeded；ACK FAILED/超时 → Failed；busy 互斥。

### Task A4: QML 任务面板整合

- `missionFileDialog`：上传/下载/清除三按钮 + 下载进度行（`progressReceived/progressTotal`）；
- `Connections { target: missionControl; onMissionDownloaded: replaceMission(waypoints) }`（复用现有 `replaceMission()`，main.qml 已有）；
- 清除走 `controlConfirmDialog` 式确认（复用现有确认对话框模式）；下载完成后提示"已载入编辑器，未保存本地"。

### Task A5: SITL 往返验证

1. 启动 SITL（`sim_vehicle.py -v ArduCopter --out 127.0.0.1:14550`）+ `PLANMAP_SITL_CONTROLS=1` 启动 PlanMap；
2. 编辑 3 航点 → 上传 → 状态"已上传"；
3. 清空本地编辑器 → 下载 → 航点与上传一致；
4. 清除 → 重新下载 → "飞控任务为空"；
5. 上传 5 航点 → setCurrentItem(2) → 详情页"当前航点"显示 2（MISSION_CURRENT）；
6. 停 SITL → 三按钮禁用 + 链路丢失文案。

## 三、阶段 B：参数系统（ParameterControl，新建）

### 类设计

`Create: src/control/parametercontrol.{h,cpp}`，与 FlightControl/MissionControl 完全同构（构造签名、门禁、状态机、单发 QTimer、单一 `stateChanged()` 信号）。

```
Q_PROPERTY(bool enabled / busy / canControl)
Q_PROPERTY(QString blockReason / statusText)
Q_PROPERTY(int bulkState)            // Idle/BulkReading/Succeeded/Failed
Q_PROPERTY(int progressReceived)     // 已收 PARAM_VALUE 条数（requestAll 用）
Q_PROPERTY(int paramCount)           // 当前已缓存参数总数
Q_INVOKABLE bool  requestAll();                          // PARAM_REQUEST_LIST
Q_INVOKABLE bool  requestRead(const QString &name);      // PARAM_REQUEST_READ
Q_INVOKABLE bool  setParam(const QString &name, double value);
Q_INVOKABLE QVariantList paramList(const QString &filter) const;
                  // [{name, value, type}]，按 name 升序；QML ListModel 直填
Q_INVOKABLE double paramValue(const QString &name) const;
signals: void stateChanged(); void paramValueChanged(const QString &name);
```

协议要点：

- **读取全部**：发 `PARAM_REQUEST_LIST(255,190, target,0)` → 飞控流式回 `PARAM_VALUE` → **静默超时**（1500ms 无新 PARAM_VALUE）判完成（MAVLink 无"列表结束"标记）；每条入库覆盖同名旧值，`progressReceived` 递增。
- **单条读**：`PARAM_REQUEST_READ(param_id)` → 等 `PARAM_VALUE` 按 name 匹配 → 成功；超时 Failed（复用单发 QTimer + `setStepTimeoutMs` 可测）。
- **写**：`PARAM_SET(param_id, value, type)` → 飞控回 `PARAM_VALUE`：name 匹配且值等于期望（ArduPilot 值经 float 通道，容差 `1e-4` 相对）→ Succeeded；不匹配 → Failed（文案给出期望/实际）；超时 → Failed。**type 字段必须回传飞控原发的 MAV_PARAM_TYPE**（保存于记录）。
- **存储**：`QHash<QString, ParamRecord>`，`ParamRecord{double value; uint8_t type;}`；重复 PARAM_VALUE 覆盖。
- **id 截断**：param_id 是 16 字节定长，超 15 字符的名称在 statusText 警告并拒绝发送。
- **QVariantList 模型**：不引入 QAbstractListModel（项目无先例），沿用 missionFile 的 QVariantList + QML 显式 reload 模式；`paramList(filter)` 内做前缀/子串过滤。

### QML

`detailTabs`（main.qml TabBar）新增"参数"页签（与"详情/控制"并列，StackLayout 第 3 页）：

- 顶部：过滤 TextField + "读取全部"按钮 + 进度/状态行；
- 中部：ListView（name / value 两列，内部滚动，遵循阶段 1 布局纪律——不挤压仪表区）；
- 编辑：点击行打开参数编辑 Dialog（当前值 + 新值输入 + 发送），发送前无需 SITL 之外的确认，但 busy 时禁用；
- 值显示：type 为整型（UINT8/16/32、INT8/16/32）显示无小数，浮点显示原始值。

### 测试（Create: tests/tst_parametercontrol.{h,cpp}，注册进 tests.pro 与 main.cpp）

1. requestAll：注入 3 条 PARAM_VALUE → `paramCount==3`；静默超时后 `bulkState==Succeeded`；`paramList("")` 按 name 排序；`paramList("WP")` 过滤生效；
2. 重复/乱序 PARAM_VALUE：同名覆盖，不重复计数；
3. requestRead 匹配 → Succeeded；超时 → Failed；
4. setParam 回值匹配 → Succeeded；回值不匹配 → Failed 且文案含期望/实际；超时 → Failed；
5. 整型参数值经 float 往返不失真（如 3 → 3.0）；
6. 门禁：未启用（PLANMAP_SITL_CONTROLS 缺省）/链路未连/心跳无效 → 拒绝并返回原因；
7. 链路丢失：bulk 读取中 → Failed。

### 注册清单

- `PlanMap.pro`：HEADERS/SOURCES 追加 `src/control/missioncontrol.*`（若实际 .pro 缺失——以磁盘为准）与 `src/control/parametercontrol.*`；
- `src/main.cpp`：实例化 + `setContextProperty("parameterControl", ...)`；
- `tests/tests.pro`、`tests/main.cpp`：注册 `TestParameterControl`（模板照抄 TestFlightControl 行）。

## 四、实施顺序与验收

| 步骤 | 内容 | 验证 |
|---|---|---|
| 1 | A1 接入 + 上传按钮 | 现有 tst_missioncontrol 全绿 + SITL 上传成功 |
| 2 | A2 下载（先失败测试） | `run-tests.ps1 -Class TestMissionControl` |
| 3 | A3 清除 + set_current | 同上 |
| 4 | A4 QML 整合 | GUI 启动无 QML 错误 + 手动流程 |
| 5 | B 参数服务（先失败测试） | `-Class TestParameterControl` |
| 6 | B QML 参数页签 | 同 4 |
| 7 | 全量回归 + 构建 | `tools/run-tests.ps1 -Incremental` + `tools/build.ps1` |
| 8 | SITL 端到端 | A5 全部 6 步 + 参数读改写回读一致 |

每步遵循项目 TDD 规约：先写失败测试 → 确认失败 → 最小实现 → 测试转绿 → 再进下一步。

## 五、明确不在本方案范围

- 参数批量写、参数文件导入导出、按组件（compid）分组；
- GeoFence/Rally 下载（mission_type 只用 MISSION）；
- 任务暂停/继续（ArduPilot 语义即模式切换，FlightControl 已覆盖）；
- 参数修改持久化到本地配置文件。
