# PlanMap MAVLink 遥测闭环阶段 1 设计

## 目标

将现有 MAVLink UDP 解析能力接入 PlanMap 正式应用，形成：

```text
飞控/SITL
    -> MavlinkLink
    -> VehicleRegistry
    -> VehicleState
    -> QML 仪表、HUD、遥测面板和连接状态
```

阶段 1 只处理下行遥测和链路基础能力，不实现飞控控制指令、航线上传下载、视频和多机并发控制。

## 范围

### 本阶段实现

1. `MavlinkLink` 纳入 `PlanMap.pro` 并在 `main.cpp` 创建。
2. 应用启动时监听 UDP `14550`。
3. 从入站数据报学习 peer，支持 `MAVLINK_PEER=host:port` 覆盖。
4. 实现链路状态：
   - `Disconnected`：未监听。
   - `Bound`：端口已绑定，尚未收到心跳。
   - `Connected`：收到目标飞控心跳，且最近心跳不超过 3 秒。
   - `Lost`：曾经连接，心跳超过 3 秒未更新。
5. 发送 GCS `HEARTBEAT`，频率为 1 Hz。
6. 提供 `sendMessage()`，为后续指令和任务传输保留上行接口。
7. 新增 `VehicleState`，解析并暴露单架飞机的状态：
   - `HEARTBEAT`
   - `ATTITUDE`
   - `VFR_HUD`
   - `GLOBAL_POSITION_INT`
   - `GPS_RAW_INT`
   - `SYS_STATUS`
   - `BATTERY_STATUS`
   - `HOME_POSITION`
   - `STATUSTEXT`
8. 新增 `VehicleRegistry`，按 MAVLink `sysid` 路由状态，并暴露当前飞机。
9. 将当前飞机状态注册为 QML context property。
10. 将 QML 的仪表、HUD、遥测字段和连接指示绑定到真实状态。
11. 为报文状态增加超时失效语义：关键报文超过 3 秒未更新时，QML 显示无效值 `"—"`。
12. 增加单元测试、应用构建验证和 UDP/SITL 验收入口。

### 明确不在本阶段

- `CommandSender`：解锁、上锁、切换模式、起飞、返航。
- `MissionTransfer`：航线上传、下载和当前航点同步。
- 多机并发控制和多机独立航线上传。
- 视频接收、FFmpeg 解码。
- 串口 MAVLink。
- 参数读写、日志回放和引导飞行。

## 模块设计

### MavlinkLink

文件：

- `PlanMap/src/link/mavlinklink.h`
- `PlanMap/src/link/mavlinklink.cpp`

职责仅限于字节和 MAVLink 报文转换，不解析姿态、位置等业务含义。

接口要求：

```cpp
bool start(quint16 port = 14550);
void stop();
void sendMessage(const mavlink_message_t &message);
```

已有的 `messageReceived`, `linkStateChanged`, `peerChanged` 和统计属性继续保留。

实现规则：

- UDP socket 绑定 `QHostAddress::AnyIPv4`。
- 首个有效入站数据报记录 sender 地址和源端口。
- `MAVLINK_PEER` 存在且格式为 `host:port` 时优先使用覆盖值。
- `HEARTBEAT` 用于更新最近心跳时间，但不改变链路层对 sysid 的业务管理。
- GCS 心跳使用：
  - `sysid = 255`
  - `compid = 190`
  - `MAV_TYPE_GCS`
  - `MAV_AUTOPILOT_INVALID`
- 目标心跳超过 3 秒未到达时进入 `Lost`。
- 未学习到 peer 时，`sendMessage()` 不报错退出，只记录 ASCII 诊断日志。
- `stop()` 和重新 `start()` 时重置接收解析状态及 peer。

### VehicleState

文件：

- `PlanMap/src/core/vehiclestate.h`
- `PlanMap/src/core/vehiclestate.cpp`

`VehicleState` 不持有 socket，只接受 `mavlink_message_t` 并更新 Qt 属性。

核心属性：

```text
sysid, componentId
vehicleType, autopilotType
flightMode, armed
roll, pitch, yaw
heading, groundSpeed, throttle, climbRate
lat, lon, altRel, altMsl, groundCourse
gpsFixType, satellitesVisible, hdop
batteryVoltage, batteryCurrent, batteryRemaining
homeLat, homeLon, homeValid
lastStatustext, statustextSeverity
```

单位约定：

- 姿态从 MAVLink 弧度转换为 QML 使用的度数，或在接口文档中统一声明为弧度；本阶段统一对 QML 暴露度数，避免 QML 重复换算。
- 经纬度为度。
- 高度为米。
- 速度和爬升率为米/秒。
- 航向为 0 至 359 度。
- 电压为伏，电流为安。
- `hdop` 按 MAVLink 的 `eph / 100.0` 转换。

报文映射：

| 报文 | 更新字段 |
|---|---|
| `HEARTBEAT` | 飞行器类型、自驾仪类型、模式、解锁状态 |
| `ATTITUDE` | 横滚、俯仰、偏航 |
| `VFR_HUD` | 航向、地速、油门、爬升率、相对高度 |
| `GLOBAL_POSITION_INT` | 经纬度、相对高度、MSL 高度、地面航向 |
| `GPS_RAW_INT` | GPS 定位类型、卫星数、HDOP |
| `SYS_STATUS` | 电压、电流、剩余电量、传感器健康 |
| `BATTERY_STATUS` | 主电池电压和剩余百分比 |
| `HOME_POSITION` | Home 经纬度及有效标志 |
| `STATUSTEXT` | 最近状态文本和严重级别 |

每类报文维护最近更新时间。属性读取时如果对应数据超过 3 秒未更新，返回无效状态，QML 显示 `"—"`。

### VehicleRegistry

文件：

- `PlanMap/src/core/vehicleregistry.h`
- `PlanMap/src/core/vehicleregistry.cpp`

职责：

- 使用 `QHash<uint8_t, VehicleState*>` 管理飞机。
- 收到报文时按 `msg.sysid` 创建或查找状态对象。
- 暴露 `current`，阶段 1 默认选择第一架收到心跳的飞机。
- 忽略 GCS 自己发送的 `sysid=255`。
- 暴露 `vehicleAdded`, `vehicleRemoved`, `currentChanged` 信号。

阶段 1 的 UI 只绑定 `current`，机队列表暂不实现多机控制交互。

## QML 接口

`main.cpp` 注册：

```text
mavlinkLink
vehicleRegistry
currentVehicle
```

QML 绑定规则：

- 顶部连接状态来自 `mavlinkLink.linkState`。
- HUD 来自 `currentVehicle.heading`, `altRel`, `groundSpeed`。
- 姿态仪来自 `currentVehicle.roll`, `pitch`。
- 罗盘来自 `currentVehicle.heading`。
- 关键遥测改为可响应的 `Q_PROPERTY` 或 delegate role，不能继续依赖 `ListModel.get(i)` 的非响应式读取。
- 无效数据统一显示 `"—"`，不显示过期值。
- 断链时保留最后一条诊断信息，但飞行数据显示无效。

## 错误处理和可观测性

- UDP 绑定失败：输出 ASCII `qWarning`，应用仍可启动。
- 没有 peer：上行发送记录警告，不导致程序退出。
- 坏 CRC：继续使用现有丢包计数。
- 未知 MAVLink 报文：忽略但不影响解析。
- 每 5 秒输出收包数、丢包数、最近报文、peer、链路状态、当前 sysid 和模式。
- QML 连接指示至少显示“未监听”“等待心跳”“已连接”“链路丢失”。

## 测试策略

### 单元测试

新增或补充：

- `MavlinkLink`：
  - 收到心跳后进入 `Connected`
  - 心跳超时进入 `Lost`
  - GCS 心跳周期发送
  - `sendMessage()` 发往学习到的 peer
  - `MAVLINK_PEER` 覆盖生效
- `VehicleState`：
  - `HEARTBEAT` 更新模式和解锁状态
  - `ATTITUDE` 更新姿态并转换单位
  - `GLOBAL_POSITION_INT` 更新位置和高度
  - `BATTERY_STATUS` 更新电池
  - 超时后数据失效
- `VehicleRegistry`：
  - 按 sysid 创建状态
  - 同一 sysid 复用对象
  - 第一架心跳飞机成为 current

### 集成验收

启动 SITL 后：

1. PlanMap 监听 UDP `14550`。
2. 日志显示收到 MAVLink 报文。
3. 链路状态进入 `Connected`。
4. QML HUD、姿态仪和遥测面板显示非占位值。
5. 停止 SITL 后链路进入 `Lost`，数据不继续显示旧值。
6. 无 SITL 时应用仍能正常启动。

## 完成标准

- `PlanMap.pro` 编译包含链路和核心状态模块。
- `tools/run-tests.ps1` 全部通过。
- `tools/build.ps1` 返回退出码 0。
- 应用日志能证明已监听并收到 MAVLink。
- QML 不再依赖固定演示数据。
- 阶段 1 的所有非目标功能仍保持未实现且不影响启动。
