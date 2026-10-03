# PlanMap 接入 MAVLink：让 SITL 与地面站真正建立连接

- 日期：2026-09-30
- 状态：设计待评审
- 相关代码：`PlanMap/`（Qt 5.12.12 / MinGW 7.3.0 64-bit）、`tools/sim/`（仿真环境脚本）
- 仿真侧：Ubuntu VM `192.168.150.101`，ArduPilot SITL `665c0dee`（`ArduPilot-4.6.0-beta1-8627-g665c0deeec`）

---

## 1. 背景与目标

### 1.1 现状（已实测）

仿真链路本身**已经打通**：`tools/udp_probe.py` 实测 20 秒收到 2194 个数据报，全部为 MAVLink v2（109.5 包/秒），源 `192.168.150.101:44912`，sysid=1；`HEARTBEAT`/`ATTITUDE`/`GLOBAL_POSITION_INT`/`VFR_HUD` 均在链路上。

**缺口在地面站一侧**：`PlanMap` 没有任何 MAVLink 接收实现。

- `PlanMap/src/link/`、`src/video/`、`src/core/`、`src/map/` 都是空目录；
- `PlanMap.pro:49-57` 的探测钩子因找不到 `src/link/mavlink/common/mavlink.h` 而打印
  `MAVLink headers not found ... telemetry disabled (M3)`，`HAVE_MAVLINK` 未定义；
- `qml/main.qml:70-72` 的 `hudHeading`/`hudAltitude`/`hudSpeed` 恒为 `"—"`；
- `qml/components/AttitudeIndicator.qml:23-40` 与 `CompassGauge.qml:27-33` 有 `demoDrive`
  演示开关，默认 `false`，注释写明"不做任何假数据驱动……保持诚实"。

### 1.2 目标

让 SITL 与当前地面站**真正建立连接**：PlanMap 能接收遥测并驱动界面，能下发基本指令，能与飞控双向传输航线。

### 1.3 已确认的范围决策

| 决策 | 结论 |
|---|---|
| 连接深度 | **遥测 + 指令 + 航线上传/下载**（完整双向） |
| 机队范围 | **先只做单机（sysid=1）**，但架构留出多机口子 |
| 技术方案 | **自研薄封装 + 官方 MAVLink C 库**（方案 1） |
| 上行指令 | **只做基本四条**：解锁/上锁、切飞行模式、起飞、返航 |
| 视频通道 | 不在本次范围（Gazebo 已卸载，视频通路暂不可用） |

---

## 2. 技术可行性证据（探针实测，2026-09-30）

本节记录的结论均已实际验证，是方案选型与后续实现的前提。

| 验证项 | 结果 |
|---|---|
| 头文件来源 | 取自 `~/ardupilot/build/sitl/libraries/GCS_MAVLink/include/mavlink/v2.0/`，**离线可得**，由构建 SITL 的同一次 mavgen 生成，与飞控二进制严格同版本 |
| 线协议版本 | `MAVLINK_WIRE_PROTOCOL_VERSION` = `"2.0"`，`MAVLINK_BUILD_DATE` = `Fri Sep 18 2026` |
| 顶层方言 | **必须用 `ardupilotmega`**：`MAV_CMD_COMPONENT_ARM_DISARM`（cmd=400）不在 `common` 中，仅在 `ardupilotmega` |
| 依赖闭包 | `ardupilotmega` 级联引用 `common`、`csAirLink`、`cubepilot`、`icarous`、`loweheiser`、`uAvionix`；`common` 又需要 `minimal`、`standard` |
| 裁剪后体积 | **344 个文件 / 7.72 MB**（完整树为 428 文件 / 9.19 MB）；裁剪树编译通过，故只需裁剪集 |
| 编译器 | `D:\Qt\Tools\mingw730_64\bin\g++.exe`（MinGW-W64 7.3.0），`-std=c++14`，**零警告通过** |
| 运行时回环 | HEARTBEAT 打包 21 字节；ATTITUDE 解码 `roll=0.30 pitch=-0.10 yaw=1.57` 正确；`COMMAND_LONG`(ARM_DISARM, cmd=400) 44 字节；`MISSION_ITEM_INT`(cmd=16) 打包正常 |
| 多翻译单元 | **安全**：3 个 TU 各自 `#include <ardupilotmega/mavlink.h>` 一起链接成功，无重复符号（辅助函数均为 `static inline`） |
| 解析状态字段 | `mavlink_status_t::msg_received` 取值 `MAVLINK_FRAMING_INCOMPLETE/OK/BAD_CRC/BAD_SIGNATURE`；`parse_error` 与 `packet_rx_drop_count` 是**计数器**（非枚举），可据此统计丢包 |

### 2.1 构建环境的坑（必须固化）

编译 C++ 时 **`D:\Qt\Tools\mingw730_64\bin` 必须在 PATH 中**。否则 `cc1plus.exe` 因
`STATUS_DLL_NOT_FOUND`（退出码 `0xC0000135` / `-1073741515`）无法启动，而 `g++` 表现为
**退出码 1 且不打印任何错误**——极易被误判为代码问题。`tools/build.ps1` 负责固化此设置。

---

## 3. 架构设计

### 3.1 分层与文件划分

沿用项目既有的 `src/{core,link,map,video,mission}` 分层意图。新增文件：

```
PlanMap/src/link/mavlink/            第三方 vendored MAVLink v2 C 库（344 文件 / 7.72 MB）
PlanMap/src/link/mavlinklink.{h,cpp} MavlinkLink     : QObject —— 网口 + 报文编解码
PlanMap/src/link/commandsender.{h,cpp}   CommandSender   —— 上行指令与 ACK 时序
PlanMap/src/link/missiontransfer.{h,cpp} MissionTransfer —— 航线上传/下载状态机
PlanMap/src/core/vehiclestate.{h,cpp}    VehicleState    : QObject —— 单机状态
PlanMap/src/core/vehicleregistry.{h,cpp} VehicleRegistry : QObject —— sysid 路由与当前机
```

### 3.2 各单元职责与接口

**`MavlinkLink`（src/link）**
- 职责：**字节 ↔ 报文**。不理解"姿态""航点"等业务含义。
- 持有 `QUdpSocket`，绑定 `0.0.0.0:14550`（可用 `MAVLINK_PORT` 环境变量覆盖，**无 UI 配置项**）。
- 用 `mavlink_parse_char()` 逐字节解析，天然支持 UDP 分包/粘包；坏 CRC 丢弃并计数。
- 收到完整报文后 `emit messageReceived(const mavlink_message_t &msg)`。
- **从入站数据报学习 peer**（`QHostAddress` + `quint16`），`send()` 一律发往该 peer；
  可用 `MAVLINK_PEER` 环境变量覆盖。
- 1 Hz 心跳定时器：`sysid=255`、`compid=190`（`MAV_COMP_ID_MISSIONPLANNER`）、
  `MAV_TYPE_GCS`、`MAV_AUTOPILOT_INVALID`。
- 链路状态机 `LinkState`：`Disconnected` → `Bound`（已绑定无心跳）→ `Connected`
  （心跳间隔 < 3 s）→ `Lost`（心跳超时）。
- 通过 `src/link/mavlinkchannel.h`（薄封装，内部 `#include <ardupilotmega/mavlink.h>`）使用库，
  使依赖集中在一处。**多翻译单元同时包含方言头是安全的**（已实测 3 个 TU 一起链接成功，
  库内辅助函数均为 `static inline`，不存在重复符号）。

**`VehicleState`（src/core）**
- 职责：**报文 → 状态属性**。不持有 socket。
- 由 `MavlinkLink::messageReceived` 驱动，解析它关心的报文并更新 `Q_PROPERTY` + `NOTIFY`。
- 属性集（初版）：
  - 姿态：`roll`、`pitch`、`yaw`（rad）
  - 位置：`lat`、`lon`、`altRel`、`altMsl`、`groundCourse`
  - 飞行：`heading`、`groundSpeed`、`throttle`、`climbRate`、`flightMode`、`armed`
  - 电源：`batteryVoltage`、`batteryRemaining`（%）、`batteryCellCount`
  - 卫星：`gpsFixType`、`satellitesVisible`、`hdop`
  - 系统：`sysid`、`componentId`、`vehicleType`、`autopilotType`、`firmwareVersion`
  - 家：`homeLat`、`homeLon`、`homeValid`
  - 最近告警：`lastStatustext`、`statustextSeverity`
- 超时保护：某类报文超过 3 s 未更新则对应属性标记为"无效"，UI 显示 `—` 而非过期值。

**`VehicleRegistry`（src/core）**
- 职责：`QMap<uint8_t sysid, VehicleState*>`；对未注册的 sysid 按需创建。
- 暴露 `current`（当前选中机），本次固定为唯一那架。
- 配置 `allowedSysIds`，默认 `{1}`，用于单机模式下过滤无关 sysid。

**`CommandSender`（src/link）**
- 职责：上行指令的**请求-应答时序**。
- 接口（示意）：
  - `arm(bool)` / `setFlightMode(quint32 customMode)` / `takeoff(float altM)` / `returnToLaunch()`
  - 信号：`commandAccepted(quint16 cmd)`、`commandFailed(quint16 cmd, quint8 result)`、
    `commandTimeout(quint16 cmd)`
- 逻辑：发送 `COMMAND_LONG` → 匹配 `COMMAND_ACK`（按 `command` 字段）；3 s 未收到则重发，
  最多 3 次；仍失败则 `commandTimeout`。
- 使用独立的 `target_system`/`target_component`（来自 `VehicleState`）。

**`MissionTransfer`（src/link）**
- 职责：航线上传/下载状态机，桥接既有 `src/mission/missionfile`。
- 接口：`upload(QVector<MissionItem>)`、`download()`；信号 `uploadFinished(bool)`、
  `downloadFinished(bool, QVector<MissionItem>)`、`progress(int done, int total)`、`error(QString)`。
- 详见第 5 节。

### 3.3 依赖方向

```
QML ──绑定──> VehicleState / VehicleRegistry / CommandSender / MissionTransfer
                            ▲                    │
                            │ messageReceived    │ send(msg)
                        MavlinkLink <────────────┘
                            │
                     (mavlink C 库, 仅 mavlinklink.cpp 展开)
```

单向：`core` 与上层不反向依赖 `link` 的 socket 细节；`link` 不依赖 QML。

---

## 4. 数据流与链路语义

### 4.1 数据流

```
SITL ──tcp:5760──> mavproxy ──udp:192.168.150.1:14550──> PlanMap(MavlinkLink)
                                                              │ emit messageReceived
                                                              ▼
                                                    VehicleRegistry（按 sysid 路由）
                                                              ▼
                                                    VehicleState（Q_PROPERTY + NOTIFY）
                                                              │ QML 绑定
                                                              ▼
                                          仪表 / HUD / 遥测面板 / 告警条

上行：QML 按钮 → CommandSender / MissionTransfer → MavlinkLink::send → 已学到的 peer
```

### 4.2 peer 学习（关键，写错就连不上）

mavproxy 的 `--out=udp:192.168.150.1:14550` **使用临时源端口，且不在 14550 上监听**。
实测每次运行的源端口都不同：`:44912`、`:53694`、`:45966`。

因此：

1. PlanMap **绑定 14550 被动接收**；
2. 从**入站数据报的源地址:端口学习 peer**，所有上行发往它；
3. 提供 `MAVLINK_PEER`（形如 `192.168.150.101:44912`）覆盖，用于 peer 固定的部署；
4. peer 每次收到新源地址都更新（mavproxy 重启后端口会变）。

### 4.3 报文流请求

实测飞控经 mavproxy 已在主动推流（109 包/秒），**不请求也能收到数据**。但为不依赖
mavproxy 的默认流配置：

1. 链路进入 `Connected` 后，对所需报文发送 `COMMAND_LONG` + `MAV_CMD_SET_MESSAGE_INTERVAL`
   （`param1` = 报文 ID，`param2` = 间隔微秒）。
2. 若收到 `COMMAND_ACK` 为 `MAV_RESULT_UNSUPPORTED`，回退使用 `REQUEST_DATA_STREAM`。
3. **两种方式都失败也不致命**：继续使用飞控默认流，仅记录诊断日志。

期望频率：`ATTITUDE` 10 Hz、`VFR_HUD` 5 Hz、`GLOBAL_POSITION_INT` 5 Hz、
`GPS_RAW_INT` 2 Hz、`SYS_STATUS` 2 Hz、`BATTERY_STATUS` 1 Hz、`HOME_POSITION` 1 Hz。

### 4.4 消费报文清单

| 报文 | 用途 |
|---|---|
| `HEARTBEAT` | 链路状态、机型、自驾仪类型、`base_mode` → `armed`、`custom_mode` → 飞行模式 |
| `ATTITUDE` | 姿态仪 `roll`/`pitch`，罗盘 `yaw` |
| `VFR_HUD` | HUD：`heading`、`groundspeed`、`throttle`、`climb`、`alt` |
| `GLOBAL_POSITION_INT` | 经纬度、相对/绝对高度、地速航向 |
| `GPS_RAW_INT` | 定位类型、可见卫星、HDOP |
| `SYS_STATUS` | 传感器健康、电压、剩余电量 |
| `BATTERY_STATUS` | 多电池明细（`id` 区分） |
| `HOME_POSITION` | 家位置（罗盘"返航方位"标记） |
| `STATUSTEXT` | 文本告警，喂 `alarmModel` |
| `AUTOPILOT_VERSION` | 固件版本显示 |
| `COMMAND_ACK` | 上行指令结果 |
| `MISSION_COUNT`/`MISSION_REQUEST_INT`/`MISSION_ITEM_INT`/`MISSION_ACK`/`MISSION_REQUEST_LIST`/`MISSION_CURRENT` | 航线上传/下载与当前航点 |

---

## 5. 上行指令与航线传输

### 5.1 基本指令（本次范围）

| 动作 | 报文 | 参数要点 |
|---|---|---|
| 解锁 / 上锁 | `COMMAND_LONG` + `MAV_CMD_COMPONENT_ARM_DISARM`(400) | `param1` = 1 / 0 |
| 切换飞行模式 | `COMMAND_LONG` + `MAV_CMD_DO_SET_MODE`(176) | `param1` = `MAV_MODE_FLAG_CUSTOM_MODE_ENABLED`(1)，`param2` = ArduCopter 模式号 |
| 起飞 | `COMMAND_LONG` + `MAV_CMD_NAV_TAKEOFF`(22) | `param7` = 目标相对高度（m） |
| 返航 | `COMMAND_LONG` + `MAV_CMD_DO_SET_MODE` | 切到 RTL 模式 |

**ArduCopter 模式表**（`custom_mode` → 名称），初版至少含：
`0 STABILIZE`、`1 ACRO`、`2 ALT_HOLD`、`3 AUTO`、`4 GUIDED`、`5 LOITER`、`6 RTL`、
`7 CIRCLE`、`9 LAND`、`16 POSHOLD`、`17 BRAKE`。

前置条件在 UI 层做基本拦截（如未解锁不允许起飞），但**以飞控返回的 `COMMAND_ACK` 为最终依据**。

**不在本次范围**：引导/指点飞行（`SET_POSITION_TARGET_GLOBAL_INT`、`DO_REPOSITION`）。

### 5.2 航线上传状态机

```
Idle
 └─ upload(items) ─> 发送 MISSION_COUNT(count)
      └─ 收 MISSION_REQUEST_INT(seq) ─> 发送 MISSION_ITEM_INT(seq)
           └─ 重复直到全部发完
                └─ 收 MISSION_ACK(ACCEPTED) ─> 完成
                   MISSION_ACK(错误码)      ─> 失败，报告错误码
                   超时 3 s                 ─> 重发当前项，最多 3 次后失败
```

- `frame` = `MAV_FRAME_GLOBAL_RELATIVE_ALT`(3)
- `mission_type` = `MAV_MISSION_TYPE_MISSION`(0)
- 支持飞控乱序请求（按 `seq` 索引取项，而非假定顺序）

### 5.3 航线下载状态机

```
Idle
 └─ download() ─> 发送 MISSION_REQUEST_LIST
      └─ 收 MISSION_COUNT(count)
           └─ 依次发送 MISSION_REQUEST_INT(seq) ─> 收 MISSION_ITEM_INT(seq)
                └─ 全部收齐后发送 MISSION_ACK(ACCEPTED) ─> 完成
```

### 5.4 与既有 `missionfile` 的衔接

`src/mission/missionfile.cpp` 已实现 QGC WPL 110 读写，且其 `cmd` 列**就是 `MAV_CMD_*` 数值**
（`missionfile.cpp:116-131`）。内部模型 `{seq, cmd, lat, lon, alt}` 与 `MISSION_ITEM_INT`
的字段映射是直接的：`x/y` = 经纬度 × 1e7（`int32_t`），`z` = 高度（float），`command` = `cmd`。

上传时把当前 `missionModel` 转成 `MAVLink` 任务项；下载时把收到的任务项填回 `missionModel`。

---

## 6. UI 绑定与交互

### 6.1 连接状态

在控制区新增连接指示：`MavlinkLink::linkState` 驱动

| 状态 | 显示 |
|---|---|
| `Disconnected` | 灰灯 · "未监听" |
| `Bound` | 黄灯 · "等待心跳" |
| `Connected` | 绿灯 · "已连接 ArduCopter"（机型取自 HEARTBEAT） |
| `Lost` | 红灯 · "链路丢失" |

### 6.2 替换占位符（具体位置）

| 位置 | 现状 | 改为 |
|---|---|---|
| `qml/main.qml:70-72` | `hudHeading`/`hudAltitude`/`hudSpeed` 恒为 `"—"` | 绑定 `VehicleState` 属性 |
| `qml/main.qml:537-543` | 注释"pitch/roll 现为 0，M6 由 ATTITUDE 驱动" | 绑定 `VehicleState.roll/pitch` |
| `qml/components/AttitudeIndicator.qml:23-40` | `demoDrive` 演示开关 | **删除**，由真实数据驱动 |
| `qml/components/CompassGauge.qml:27-33` | `demoDrive` 演示开关 | **删除**，接 `heading`（可选 `homeBearing`） |
| `qml/main.qml:1399-1440` 遥测字段区 | `keyTelemetryModel` 全为占位 | 由 `VehicleState` 驱动 |
| `qml/main.qml:1455-1466` | `alarmModel` 为空；`droneModel` 为占位（注释"M3 由 C++ 侧 DroneRegistry 填充"） | `alarmModel` 接链路/电源/卫星告警；`droneModel` 由 `VehicleRegistry` 填充 |

**响应性注意**：`main.qml:66-69` 已注明 `ListModel` 用 `get(i)` 不会建立依赖、值变了界面
不刷新。遥测面板必须改为在 delegate 内按 `model.role` 访问，或改用独立 `Q_PROPERTY`。

### 6.3 指令与航线交互

- 控制区新增按钮：解锁/上锁、模式选择、起飞（带高度输入）、返航。
- **危险动作二次确认**：解锁、起飞、返航弹出确认对话框（复用既有 `showExitDialog` 的样式模式）。
- 航线面板新增"上传到飞控"／"从飞控下载"两个动作，与既有 `missionFile` 存取并列。
- 上传/下载过程中显示进度（`MissionTransfer::progress`）并禁用重复触发。

### 6.4 不做的事

- **不新增设置面板**：本地端口默认 14550，peer 自动学习，覆盖走 `MAVLINK_PEER` 环境变量。
- 不实现视频通路。
- 不实现引导/指点飞行。

---

## 7. 错误处理与可观测性

1. **绝不静默**：链路断开、指令超时、`COMMAND_ACK` 失败、任务传输错误码，
   全部有 UI 反馈 + 诊断日志。
2. **解析健壮性**：坏 CRC 丢弃、未知报文忽略，都计入计数器。
3. **诊断日志**：每 5 秒一条 `qInfo`，含
   `收包数 / 丢弃数 / 最后一报文ID / peer / 链路状态 / 各关键报文超时标记`，
   使"不看 GUI 也能从日志确认链路"。
4. **超时语义**：`VehicleState` 对每类报文独立计时，超时后属性失效（UI 显示 `—`），
   避免把过期值当成实时值展示。
5. **日志一律 ASCII**：延续 `src/main.cpp:50-51` 的既有约定（Windows 控制台按 GBK 解码）。

---

## 8. 构建与工程改动

| 文件 | 改动 |
|---|---|
| `PlanMap/src/link/mavlink/` | 新增 vendored 头文件（344 文件 / 7.72 MB），来自 VM 构建输出 |
| `PlanMap/src/link/mavlink/README.md` | 记录来源路径、ArduPilot 提交 `665c0dee`、线协议 v2.0、裁剪闭包清单、重新同步方法 |
| `PlanMap/PlanMap.pro` | `HEADERS`/`SOURCES` 增加新文件；MAVLink 探测保留（`exists` + `HAVE_MAVLINK`），并考虑增加 `ardupilotmega/mavlink.h` 探测 |
| `PlanMap/src/main.cpp` | 构造 `MavlinkLink`、`VehicleRegistry`，注册 context property |
| `tools/build.ps1` | 新增：设置 PATH（`D:\Qt\Tools\mingw730_64\bin`）→ `qmake` → `mingw32-make`；固化第 2.1 节的坑 |
| `tools/sync-mavlink-headers.ps1` | 新增：从 `Z:\ardupilot\build\...\v2.0\` 重新同步裁剪集，供 ArduPilot 升级后使用 |

---

## 9. 验证方案（端到端，可复现）

1. `ssh yxh@192.168.150.101 '~/start_sim.sh sitl'` 启动仿真，确认自检通过。
2. `python tools\udp_probe.py --seconds 15` 确认链路（已有工具）。
3. 启动 `PlanMap.exe`：
   - 诊断日志显示收包数持续增长、`链路状态 = Connected`；
   - HUD 与仪表的数值非 `—` 且随仿真变化；姿态仪随 SITL 的微小漂移摆动。
4. **指令验证**：切模式 → 日志与 UI 的模式字段变化；解锁 → `armed` 变化；
   起飞 → `altRel` 增长；返航 → 模式变为 RTL。
5. **航线验证（第三方交叉验证）**：用 PlanMap 上传 `reference.waypoints`
   （`D:\Users\余祥皓\Documents\PlanMap\missions\reference.waypoints`），
   然后**用已安装的独立 QGC（`D:\QGroundControl`）连上同一 SITL 核对航点确实在飞控中**，
   避免"自己发自己收"的自证。
6. **回归**：`stop_sim.sh` 停止；确认无残留进程与端口占用。

---

## 10. 风险与对策

| 风险 | 对策 |
|---|---|
| 曾担心 `mavlink_helpers.h` 多处展开会重复符号 | **已实测排除**：3 个 TU 各自包含方言头一起链接成功（辅助函数均为 `static inline`）。仍以 `mavlinkchannel.h` 集中依赖，便于日后更换方言 |
| **丢帧计数不能读传入的 `m_rxStatus.parse_error`** | 已核对库源码：该字段从不被写（`mavlink_helpers.h:863-871`），`_mav_parse_error()` 累加的是通道状态（`:1017`），且每次调用末尾清零（`:871`）—— 它是"本字节产生的错误数"，不是累计值。必须逐字节读走 `mavlink_get_channel_status(MAVLINK_COMM_0)->parse_error` 并手动清零，**不能做跨字节差值**（那会在清零边沿虚增 255 次丢包） |
| **解析状态按翻译单元共享**：`m_mavlink_status[]` 是函数内静态（`mavlink_helpers.h:33`），通道写死 `MAVLINK_COMM_0` | 单链路阶段无碍。**新增第二条链路（多机 / 串口）时必须给每条链路分配独立通道**（`MAVLINK_COMM_1` 起），否则两个实例互相破坏分帧并共享丢包计数。另：`stop()` 未重置解析状态，重启链路会残留半帧，应在 `start()` 里一并清掉通道状态 |
| 首次编译 344 个头文件较慢 | 可接受（预计数十秒）；必要时预编译头 |
| peer 端口变化导致上行丢失 | peer 学习 + `MAVLINK_PEER` 覆盖（4.2 节） |
| 飞控不响应 `SET_MESSAGE_INTERVAL` | 回退 `REQUEST_DATA_STREAM`；再失败用默认流（4.3 节） |
| `ListModel` 响应性陷阱 | 明确改为 delegate 内按 role 访问（6.2 节） |
| Qt 5.12 的 `QUdpSocket` 在大量小包下的性能 | 110 包/秒量级无压力；如异常可加读取缓冲 |
| 危险指令误触 | 二次确认对话框（6.3 节） |
| 无 git 仓库，改动无版本追踪 | **已解决**：Task 0 已建立仓库，工作在 `feature/mavlink-telemetry` 分支（默认分支为 `main`） |
| 构建导致应用打不开（部署被误删） | **已解决**：`build-release\<config>\` 同时是 `windeployqt` 部署目录，`build.ps1 -Clean` 曾整目录删除它，使应用以 `0xC0000135` 打不开。现在 `-Clean` 只删构建产物；整目录清空必须 `-Purge -Force`；部署由 `tools\deploy.ps1` 负责，并在末尾**真的启动一次**断言 `supportsSsl = true` |

---

## 11. 明确不在范围内

- 视频通路（`src/video`、FFmpeg）——Gazebo 已卸载，视频源当前不可用。
- 引导/指点飞行、自动任务执行编排。
- 多机并发（仅预留架构口子）。
- 串口链路（`QtSerialPort` 探测保留现状，UDP 为主链路）。
- 参数读写（`PARAM_*`）界面。
- 日志回放（`.BIN`/`.tlog` 解析）。
