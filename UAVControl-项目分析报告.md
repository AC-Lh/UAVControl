# UAVControl（PlanMap）项目整体分析报告

> 分析对象：团队仓库 UAVControl，默认分支 `feature/draw-control-refactor`（本地快照 commit `8eabb73`；代码内容与 `b721c44` 一致，仅提交历史被重整为单次导入）。
> 分析方式：只读代码与配置，未做任何修改。所有结论均可按文中给出的文件与行号复核。
> 结论口径：先给判断，再给证据；不确定处明确标注"假设/待验证"。

---

## 0. 结论摘要（先看这段）

| 维度 | 结论 |
|---|---|
| 项目性质 | 不是通用无人机控制框架，而是一个**单体 Qt Quick 无人机地面站（GCS）应用**，产品名 PlanMap，覆盖「地图 + 遥测 + 航线 + 控制 + 图传 + 参数协议」六块能力。 |
| 工程形态 | qmake 单工程（`PlanMap/PlanMap.pro`）+ 单一测试二进制；C++ 约 8.7k 行、QML 约 11.1k 行、测试约 6.9k 行；**无 CI**。 |
| 最大结构性风险 | `qml/main.qml` **6219 行单体**，同时承载地图引擎、航线编辑器、遥测面板、控制门禁、图传浮窗与全部对话框；而 `tests/tst_mapqml.cpp` 用**约 320 处"源文本 contains"断言**把这个单体的写法锁死——**"先拆 QML"的动作会被测试体系本身挡住**。 |
| 改造的正确起手式 | 不是先拆文件，而是**先把契约测试从"锚定源码文本"改为"锚定可观测行为"**，再拆 `main.qml`。这是本仓库"存量改造"的**唯一硬前提**。 |
| 可运行性 | 仅在 **Windows 10/11 x64 + Qt 5.12.12 MinGW 7.3** 下可构建运行；Linux 当前不可能（`LIBS += -ldwmapi` 无平台守卫，`framelesshelper.cpp` 无条件 `#include <windows.h>`）。 |
| 依赖完整度 | 新克隆**开箱不可运行**：FFmpeg、OpenSSL DLL 均未入库（仅占位说明），且 `.pro` 探测失败时**静默降级**为桩，连带测试用例数会漂移（README 记录 AvDecoder 6 项 / 3 项两种口径）。 |
| 团队配置结论 | 需要 5+1 个角色：架构/技术负责人（存量改造主责）、QML 前端 1–2、C++ 协议与网络 1、测试与质量 1、构建与发布 0.5（兼），外加兼任的领域验收（ArduPilot 语义/飞行安全）。详见第 6 节。 |

---

## 1. 项目定位与用途

### 1.1 是什么

PlanMap 是**多工作模式的无人机地面站**，当前聚焦「Fly（飞行监视与控制）」阶段。产品语域由 [PRODUCT.md](file:///workspace/UAVControl-pbcqzxdu/PRODUCT.md) 定义：

- 目标用户：ArduCopter SITL 操作员（当前阶段）→ 演进方向为现场飞手；
- 核心原则：**真实状态优先**——数据缺失/无效/过期必须明确显示，不得伪装成正常读数；
- 反参照：不做营销式首屏、不做装饰动画、不把未知数据显示成 0；
- 视觉语域：军标 HUD 风、克制、深/浅/柔雾三主题。

### 1.2 能力边界（按代码实证，不按规划文档）

| 能力域 | 实现状态 | 证据 |
|---|---|---|
| MAVLink 遥测（UDP 14550） | 已实现，消费 15 类消息 | `src/core/vehiclestate.cpp` 的 `MAVLINK_MSG_ID_*` switch：HEARTBEAT/ATTITUDE/VFR_HUD/GLOBAL_POSITION_INT/GPS_RAW_INT/SYS_STATUS/RADIO_STATUS/EKF_STATUS_REPORT/FLIGHT_INFORMATION/BATTERY_STATUS/MISSION_CURRENT/NAV_CONTROLLER_OUTPUT/HOME_POSITION/EXTENDED_SYS_STATE/STATUSTEXT |
| 多机（机队） | 已实现 | `src/core/vehicleregistry.h`（按 sysid 注册、当前机切换、30s 静默回收） |
| 飞行控制（解锁/起飞/RTL/LAND/模式） | 已实现，**受环境变量门禁** | `src/control/flightcontrol.*` + `main.cpp` 的 `PLANMAP_SITL_CONTROLS` |
| 航线上传/下载/清除/设当前 | 已实现 | `src/control/missioncontrol.*`（Mission Protocol 双向 + COMMAND_LONG） |
| 航线文件（WPL110） | 已实现，按机分目录 | `src/mission/missionfile.h`：`missions/<droneKey>/<name>.waypoints` |
| 参数读写（MAVLink Param Protocol） | **协议层已实现且已有 21 项测试，但 QML 零消费** | `src/control/parametercontrol.*` 完整，`grep -r parameterControl PlanMap/qml/` 为空 |
| 在线地图（高德瓦片） | 已实现（QML 固定网格 + 磁盘缓存 + 离线包预下载） | `main.qml` 的 `tileLayer`（约 3940–4040 行）+ `src/map/tiledownloader.*` + `main.cpp` 的 `LockedDiskCache` |
| 离线 MBTiles | **未实现**（只有一句日志提及） | `QT += sql` 已声明但 `src/` 中 `QSqlDatabase` 零引用 |
| 影像图传（RTSP/RTP/SRT + FFmpeg） | 协议栈自研已实现，解码依赖外部 DLL | `src/video/`（rtspclient/rtpsession/rtpdepacketizer/srtreceiver/avdecoder/videocontroller） |
| 标注几何（点/线/圆/矩形） | 类存在但 QML 零消费 | `src/mission/geometryfilehandler.*`，`grep` 为 0 |
| 串口 MAVLink | **未实现**（仅 `.pro` 探测开关） | `HAVE_SERIALPORT` 已定义但 `src/` 中无 `QSerialPort` 引用 |

### 1.3 一句话定位

> PlanMap = 「以 MAVLink 遥测为真相源、以 QML Canvas 为仪表表现层、以 SITL 为验收靶场」的单机 Qt 地面站；当前处于**功能已铺满、结构未收敛**的阶段——这正是"存量改造"要解决的形态。

---

## 2. 技术栈与关键依赖

### 2.1 语言与框架

| 层 | 技术 | 版本约束 | 证据 |
|---|---|---|---|
| 应用框架 | Qt（Core/Gui/Qml/Quick/QuickControls2/Network） | **5.12.12**（mingw73_64 官方二进制） | `PlanMap.pro:9-12` |
| UI 语言 | QML + Qt Quick Controls 2 + Canvas 自绘仪表 | QML 2.12 | `qml/main.qml`、`qml/components/*.qml` |
| 业务语言 | C++14 | `CONFIG += c++14` | `PlanMap.pro:27` |
| 构建 | **qmake + mingw32-make**（FreeBSD makefile 语法，非 CMake） | MinGW 7.3.0 64-bit | `tools/build.ps1:36-41` |
| 测试 | QtTest，单可执行文件多测试类（自定义 main） | testlib | `tests/main.cpp`、`tests/tests.pro` |
| 脚本 | PowerShell 7（**必须 pwsh，不能用 5.1**）、Bash（VM 侧）、Python 3（UDP 诊断） | — | `tools/*.ps1`、`tools/sim/*.sh`、`tools/udp_probe.py` |

### 2.2 第三方依赖

| 依赖 | 引入方式 | 缺失时行为 | 风险等级 |
|---|---|---|---|
| **MAVLink（ardupilotmega 方言）** | vendored 头文件，`src/link/mavlink/`，344 个 `.h`、8.5 MB | `.pro` 未探测到则 `HAVE_MAVLINK` 不定义 → 遥测禁用 | 低（随仓库分发，但体积大、禁止手改，同步靠 `tools/sync-mavlink-headers.ps1`） |
| **FFmpeg 6.x/7.x（shared, MinGW 版）** | 外部放入 `PlanMap/third_party/ffmpeg/`（**被 .gitignore 排除**） | `HAVE_FFMPEG` 未定义 → `AvDecoder`/`SrtReceiver` 走桩，**协议栈可测、无画面**；7 个 DLL 需手工拷到 exe 旁 | **高**（不可复现构建/测试口径漂移） |
| **OpenSSL 1.1.1h+** | 运行时 DLL（`libssl-1_1-x64.dll`、`libcrypto-1_1-x64.dll`），仓库仅留占位 `放这里.txt` | 在线瓦片全白且**无任何报错**（Qt 支持静默失败） | **高**（部署必踩坑，`deploy.ps1` 已加校验与启动自检） |
| QtPositioning | `QT += positioning` | — | 低，但**代码零使用**（见 5.3） |
| QtSql（SQLite） | `QT += sql` | — | 低，但**代码零使用**（MBTiles 未实现） |
| QtSerialPort | `qtHaveModule(serialport)` 条件加 | 降级，串口链路关闭 | 低（无实现） |
| dwmapi | `LIBS += -ldwmapi`（**无 `win32:` 守卫**） | 非 Windows 直接链接失败 | 中（阻碍跨平台/CI） |
| `third_party/QFlightinstruments` | Git submodule 指针（`160000`），但**无 `.gitmodules`、目录为空** | `git submodule update` 无法还原 | 中（僵尸引用） |

### 2.3 协议与数据格式

- MAVLink ardupilotmega 方言，**UDP 14550** 主链路（`MAVLINK_PORT` 可覆盖），对端学习 / `MAVLINK_PEER` 锁定；
- Mission Protocol（MISSION_COUNT/REQUEST_INT/ITEM_INT/ACK）；seq 0 固定为 home 占位（`missioncontrol.h:30-32`）；
- Parameter Protocol（PARAM_REQUEST_LIST/READ/SET，靠 1500ms 静默判完成）；
- RTSP 1.0（Basic/Digest 认证、TCP interleaved / UDP unicast）+ RTP/RTCP + H.264(FU-A/STAP-A)/H.265(FU/AP)/AAC(RFC 3640)；
- SRT（经 FFmpeg avformat libsrt，streamid 走 mediamtx `read:` 约定）；
- 航线文件 **WPL110**（QGC/Mission Planner 通用），刻意不造原生 JSON 格式（`missionfile.h:11-17`）。

---

## 3. 目录结构与核心模块

### 3.1 目录地图（含实测行数）

```
UAVControl-pbcqzxdu/
├─ PlanMap/                       应用工程（qmake）
│  ├─ PlanMap.pro                 QT 模块 + 第三方探测 + 源文件清单
│  ├─ qml.qrc                     全部 QML 与 shader 打包（漏登记 → 运行时找不到类型）
│  ├─ mainwindow.{cpp,h,ui}       ★ QtWidgets 时代残留，未入 .pro（死代码）
│  ├─ src/
│  │  ├─ main.cpp         (383)   组装根：13 个 context property + NAM 工厂 + 无边框 + 定时器
│  │  ├─ link/  mavlinklink (326) 字节↔报文；mavlink/ 为 vendored 方言（8.5 MB）
│  │  ├─ core/  vehiclestate(763+h378) / vehicleregistry(150) / chartexporter(264)
│  │  │         / framelesshelper(Win32) / systemtheme
│  │  ├─ control/ flightcontrol(457) / missioncontrol(744) / parametercontrol(501)
│  │  ├─ map/   tiledownloader(302)
│  │  ├─ mission/ missionfile(288) / geometryfilehandler(205)
│  │  └─ video/ rtspclient(702) / rtpdepacketizer(303) / rtpsession(256)
│  │            / srtreceiver(159) / avdecoder(244) / videocontroller(456) / videoimageprovider
│  ├─ qml/
│  │  ├─ main.qml        (6219)  ★ 单体：全部业务编排 + 地图 + 控制 + 图传 + 6 个对话框
│  │  └─ components/     (28 个组件) Theme(458) / SettingsPage(1072) / 仪表与徽章
│  └─ tests/             (6949)  16 个测试类，tst_mapqml(1574) 为 QML 契约测试
├─ tools/                         build/deploy/run-tests(.ps1) + udp_probe.py + sim/（VM SITL 脚本）
├─ docs/                          设计规格、可视化路线图、color-preview.html
├─ AGENTS.md / README.md / PRODUCT.md   三层项目记忆（协作约定 / 环境运维 / 产品语域）
└─ third_party/QFlightinstruments ★ 空目录 + 悬空 submodule 指针
```

### 3.2 分层与依赖方向

```
                    ┌──────────────────────────── QML（表现层，11.1k 行）────────────────────────────┐
                    │  main.qml：地图引擎 / 航线编辑 / 控制门禁 / 告警规则 / 图传浮窗 / 对话框        │
                    │  components/*：Theme 单例、仪表 Canvas、SettingsPage（store 注入）、表单控件    │
                    └───────────────┬───────────────────────────────────────────┬─────────────────────┘
                                    │ context property（无类型，13 个）          │ image://video/<frameId>
        ┌───────────────────────────▼───────────────────────────────────────────▼──────────────────┐
        │ 控制服务层  FlightControl / MissionControl / ParameterControl（门禁 → 255-190 发送 → 超时重发）│
        │ 视频编排层  VideoController → RtspClient / SrtReceiver → RtpSession → Depacketizer → AvDecoder │
        │ 数据层      VehicleRegistry（多机） → VehicleState（15 类消息 → 80+ Q_PROPERTY）              │
        │ 链路层      MavlinkLink（UDP 字节 ↔ 报文，含对端学习/锁定、GCS 心跳、丢包统计）              │
        └──────────────────────────────────────────────────────────────────────────────────────────┘
```

### 3.3 关键调用链路（改造时最先碰到的四条）

1. **遥测上行**：UDP → `MavlinkLink::onReadyRead` → `messageReceived` 信号 → `VehicleRegistry::handleMessage`（按 sysid 建/取 `VehicleState`）→ `VehicleState::handleMessage`（15 个 case，各带 `QElapsedTimer` 失效判定）→ QML 属性绑定 + `refreshTelemetryModels()`（约 400–500 行，含告警规则与机队指纹 diff）。
2. **控制下发**：QML `root.requestControl(action)`（门禁 + 确认弹窗）→ `flightControl.arm()/takeoff()/rtl()/land()` → `blockReason()` 五道门禁 → `sendCommandLong`（sysid 255 / compid 190）→ `MavlinkLink::sendMessage` → 等 `COMMAND_ACK`（按 command id + 目标 sysid 严格匹配）→ 超时 3s×3。
3. **图传**：`main.cpp` 构造 `VideoController` → `VideoImageProvider`（`engine.addImageProvider("video", …)`）→ QML `Image.source = "image://video/" + frameId`；SRT 模式走 `srt://` 前缀分支（FFmpeg 拉流线程 → Annex-B 喂解码器）。
4. **地图**：QML `tileLayer` Repeater（固定整数网格 `nx*ny`，`tx0/ty0` 由中心像素算）→ `Image` 走 `CachingNetworkAccessManagerFactory`（PreferCache）→ 共享 `LockedDiskCache`（2 GB，跨 GUI 线程与 QQuickPixmapReader 线程加锁）；离线包 `TileDownloader` **复用同一缓存实例**，且 URL 模板必须与 QML 逐字符一致。

### 3.4 数据持久化（无数据库）

| 载体 | 内容 | 位置/键 |
|---|---|---|
| QSettings（`Qt.labs.settings`） | **18 个键**：主题、地图位置、字号档、分辨率档、图传预设 `videoPresetsJson`、每机视频记忆 `fleetVideoJson`、曲线配置、MAVLink 端口等 | 组织名/应用名 `PlanMap/PlanMap`（`main.cpp:208-209`） |
| 文件系统 | 航线 `missions/<droneKey>/<name>.waypoints`（WPL110） | `MissionFile::missionsRoot()` |
| 文件系统 | 曲线 CSV 导出（`PLANMAP_EXPORT_DIR` 可覆盖） | `ChartExporter` |
| 磁盘缓存 | 瓦片 `CacheLocation/tiles`，上限 2 GB | `main.cpp:sharedTileCache()` |
| 环境变量 | `PLANMAP_SITL_CONTROLS` / `MAVLINK_PORT` / `MAVLINK_PEER` / `PLANMAP_VIDEO_URL` / `PLANMAP_EXPORT_DIR` / `PLANMAP_TEST_CLASS` | 见 `main.cpp`、`chartexporter.cpp`、`tests/main.cpp` |

---

## 4. 运行与构建方式

### 4.1 前置环境（缺一不可）

| 项 | 要求 | 说明 |
|---|---|---|
| OS | Windows 10/11 x64 | Win32 API（DWM、WM_NCCALCSIZE）硬依赖 |
| Qt | 5.12.12 mingw73_64，路径 `D:\Qt\5.12.12\mingw73_64` | **三份脚本硬编码该路径**（`build.ps1:36`、`deploy.ps1`、`run-tests.ps1:37`），不符即抛 `缺少工具链目录` |
| MinGW | 7.3.0 64-bit，`D:\Qt\Tools\mingw730_64` | 其 `bin` 必须在 PATH 最前，否则 g++ "退出码 1 + 零输出" |
| PowerShell | pwsh 7+ | .ps1 为 UTF-8 无 BOM，5.1 按 GBK 解析直接语法错误 |
| OpenSSL | 1.1.1h ~ 1.1.1w 两个 DLL | 手工放入 exe 旁；`deploy.ps1` 校验版本 |
| FFmpeg | MinGW shared 构建（可选） | 缺失则无画面，`decoderAvailable=false` |

### 4.2 构建 / 部署 / 测试命令

```powershell
pwsh -NoProfile -File tools\build.ps1 -Deploy      # 编译 + windeployqt + OpenSSL + 启动自检
pwsh -NoProfile -File tools\build.ps1 -Clean       # 只清构建产物（保留已部署运行时）
pwsh -NoProfile -File tools\deploy.ps1             # 单独部署（--qmldir 指向 qml/）
pwsh -NoProfile -File tools\run-tests.ps1          # 默认全新构建后跑全量（exit code = 失败数）
pwsh -NoProfile -File tools\run-tests.ps1 -Incremental -Class TestVehicleState
./tools/start-planmap-sitl.bat                     # 带 PLANMAP_SITL_CONTROLS=1 启动
```

关键机制（改造时务必遵守，否则会得到"假绿"）：

- **qrc 内嵌 QML 改动后必须重建测试二进制**，否则测试读的是旧嵌入版本；
- 全新构建会清掉手工拷入的 ffmpeg DLL，需从 `PlanMap/third_party/ffmpeg/bin` 重拷 7 个；
- QtTest 的 stdout 在本环境被吞，必须 `-o "路径.txt,txt"` 落盘看 Totals；
- `build-release\<config>\` **同时是部署目录**，`-Purge` 会连运行时一起删。

### 4.3 外部依赖：硬件 / 仿真 / 服务

| 类型 | 对象 | 用法 | 现状 |
|---|---|---|---|
| 仿真 | ArduPilot SITL（`arducopter`）+ mavproxy，Ubuntu VM `192.168.150.101`，用户 `yxh` | VM 内 `~/start_sim.sh`（含四项自检）/ `start_multi_sim.sh`（1–8 架）/ `check_sim.sh` / `stop_sim.sh`；VM → `192.168.150.1:14550` | 可用；脚本唯一权威副本在 `tools/sim/`，部署走 `deploy-to-vm.ps1`（自动 LF 规范化） |
| 仿真（已废弃） | Gazebo + iris 云台相机 → GStreamer UDP 5600 | 2026-09-30 已卸载，`start_sim.sh gazebo` 以退出码 3 明确报错 | 视频通道当前不可用 |
| 硬件 | 树莓派 `192.168.1.20`（CSI 摄像头 + mediamtx） | SRT `udp 8890` / RTSP `554`，`setup-srt.sh` 开 srt | 需现场 |
| 硬件 | 数字电台（网段 192.168.2.x） | 根目录 `固定IP-数字电台网段.bat` 改 Windows 网卡静态 IP（默认 `192.168.2.10`） | 需现场 |
| 网络 | 高德在线瓦片（HTTPS，`webst0*.is.autonavi.com` / `webrd0*.is.autonavi.com`） | 无 TLS 即地图全白 | 强依赖 |
| 数据库 | **无** | 持久化 = QSettings + 文件 + 瓦片缓存 | — |

---

## 5. 现有代码的结构性问题与风险

> 分级口径：**P0** = 直接阻碍"渐进式改造"落地或让交付不可信；**P1** = 增加改造成本/回归风险；**P2** = 卫生问题。

### 5.1 P0：阻碍改造本身

**P0-1　`main.qml` 6219 行单体，且被测试"源文本断言"锁死**

- 事实：`qml/main.qml` 6219 行，占全部 QML 的 56%（11122 行）；顶层 `ColumnLayout`（1405–3938）约 2530 行内含顶栏 + 三列主布局；`rightPanel`（1857–3924）单列约 2060 行塞入视频区、三段对称遥测、模式/控制、页签、曲线、告警；`mapContainer`、`videoContainer`、`fullscreenSafetyBar`、`SettingsPage` 与 6 个 `Dialog` 平铺在同一文件；根对象上有 **62 个函数**。
- 事实：`tests/tst_mapqml.cpp` 1574 行、21 个用例、624 条 `QVERIFY`，其中**约 320 处是对 `:/qml/main.qml` 源文本的 `contains("…")`**（例如断言 `"function requestControl(action, mode)"`、`"flightControl.availableModes[currentIndex])"` 等字面量）。
- 后果：**任何"把某块 UI 抽成组件"的重构都会立刻让几十条断言变红**，而变红的原因不是功能坏了，是文本搬家了。这会让团队对"改造"产生错误信号（要么放弃拆分，要么习惯性改断言——两者都在破坏测试的公信力）。
- 改造边界建议：拆文件前先做一次**断言口径迁移**（见 6.4 第 1 步），否则不要动 `main.qml` 结构。

**P0-2　业务规则写在视图层，无法单测**

- 告警分级规则（fatal/warn 判定：链路丢失、低电 <20%、姿态超时、STATUSTEXT 严重度 ≤4）、告警历史 diff、机队指纹 diff、航线编辑（`addWaypointAt`/`renumberMission`/`deleteSelectedWaypoint`/`missionDistanceM`/`missionEtaText`）、离线包范围计算全在 `main.qml` 的 JS 函数里（约 400–1160 行区间）。
- 后果：这些是**安全相关逻辑**（告警漏报/误报直接关系飞行安全），却只能被"文本 contains"覆盖，无法在 CI 里做行为回归。
- 方向：下沉为 QML 单例（`AlarmService.js` / `MissionEditor.js`）或 C++ 服务（可挂 QtTest），视图只绑定结果。

**P0-3　构建与运行强绑定单机环境，无 CI**

- 硬编码 `D:\Qt\5.12.12\mingw73_64` 与 `D:\Qt\Tools\mingw730_64` 出现在 3 份脚本；`PlanMap.pro:108` 的 `LIBS += -ldwmapi` 无 `win32:` 守卫；`framelesshelper.cpp:8` 无条件 `#include <windows.h>`；仓库无 `.github/`、无 Jenkinsfile、无任何自动门禁。
- 后果：**改造没有回归网**。目前"全绿"依赖开发者本地手动跑 `run-tests.ps1`，且需人工确认 ffmpeg DLL 是否在位、是否全新构建。存量改造如果没有自动门禁，等于用人力做回归。
- 方向：先固化依赖（FFmpeg/OpenSSL 校验入库或校验和清单）+ 建 Windows runner 的最小 CI（构建 + 全量 QtTest + qmllint），再谈结构。

**P0-4　第三方二进制不入库 + 静默降级 → 构建/测试结果不可复现**

- `PlanMap/third_party/ffmpeg/` 被 `.gitignore` 排除；`third_party/openssl/bin/` 只有 `放这里.txt`。
- `.pro` 探测失败时只打一行 `message()` 就继续（`PlanMap.pro:46,56`）→ 同一 commit 在不同机器上**功能集不同**；README 亦承认 AvDecoder 用例数 6 / 3 两种口径。
- 后果：改造前后的"A/B 对比"可能比的是不同构建配置。

### 5.2 P1：显著增加改造成本

**P1-1　三个控制类同构复制（共 1702 行，估计 20–30% 是重复骨架）**

`FlightControl`(457) / `MissionControl`(744) / `ParameterControl`(501) 各自重复实现：
`m_enabled/m_busy/blockReason()/canXxx()/m_targetSysid/m_targetComponent/QList<QMetaObject::Connection> m_vehicleConnections/watchCurrentVehicle()/finishSuccess()/finishFailure()/onLinkStateChanged()/onTimeout()`，以及 255-190 发送约定。
`MissionControl::selectTargetVehicle()` 与 `ParameterControl::selectTargetVehicle()` 几乎逐行相同；`FlightControl` 则用 `watchCurrentVehicle` 内联同一逻辑——**同一语义三种写法**。
改造方向：抽 `CommandServiceBase`（模板方法：门禁链 → 目标选择 → 发送 → ACK 匹配 → finish 收口）。**风险**：71 项控制类测试（22+28+21）大量断言现有文案与状态枚举，需先确认哪些文案属于"契约"。

**P1-2　瓦片 URL 模板 C++/QML 双写，仅靠注释约束**

`main.qml:3998-4001` 与 `src/map/tiledownloader.cpp:96-105` 各写一份 `webst0{1..4}` / `webrd0{1..4}` 模板与 `srv = (x+y)%4+1` 子域轮换。缓存键即 URL，二者漂移的后果是"下载了但显示层读不到"，**且不报错**（`tiledownloader.h:17-19` 明确警告）。同时高德域名硬编码在 `main.cpp:55` 的 `contains("autonavi.com")` 里，图源无抽象、无 attribution。
改造方向：图源模板单一真相（配置或 C++ 提供）+ QML 侧只取模板。

**P1-3　死代码与半成品并存，误导改造范围判断**

| 对象 | 状态 | 影响 |
|---|---|---|
| `PlanMap/mainwindow.{cpp,h,ui}` | 未入 `.pro` 的 QtWidgets 残留 | 新人误判技术栈（以为是 Widgets 应用） |
| `third_party/QFlightinstruments` | submodule 指针（mode 160000）+ **无 `.gitmodules`** + 目录空 | 无法 `submodule update`；克隆后 `git status` 干净但实际悬空 |
| `ParameterControl` + 21 项测试 | 协议与状态机完整，**QML 零消费** | 维护成本已付、用户价值为零，却计入"覆盖率" |
| `GeometryFileHandler` | C++ 有、QML 零消费 | 同上 |
| `QT += sql` / `QT += positioning` | 声明但 `src/` 零引用 | 部署体积、误导依赖分析 |
| `HAVE_SERIALPORT` | 有开关无实现 | 让人以为支持串口链路 |

**P1-4　13 个全局 context property，类型信息在工具链之外**

`main.cpp` 通过 `setContextProperty` 注入 `systemTheme / framelessHelper / videoStream / geometryFileHandler / missionFile / chartExporter / tileDownloader / mavlinkLink / vehicleRegistry / flightControl / missionControl / parameterControl / currentVehicle`。
后果：① QML 侧全部是非限定名访问，**qmllint 查不出属性/方法拼写错误**（README 第 8 节已承认"qmllint 过 ≠ 能加载"），只能靠真实启动裁决；② 测试必须手工 `setContextProperty` 打桩；③ 无法做静态类型与 IDE 补全。
方向：逐步迁到 QML 单例注册类型（`qmlRegisterSingletonInstance`），context property 只留引导期临时项。

**P1-5　配置面无 schema、无版本、无迁移**

QSettings 18 个键由 QML 直接读写（`main.qml:862-910`），JSON 型键（`videoPresetsJson`/`fleetVideoJson`/`chartFieldConfig`）靠"空串=默认、`[]`=用户删空、损坏=回默认"的**口头约定**维持，没有集中定义、没有版本号、没有迁移路径；键一旦重命名，老用户配置静默丢失。
方向：C++ 侧单一 `AppSettings` 门面（统一默认值/校验/迁移），QML 只读它——与项目已有的"单一真相"原则一致。

**P1-6　仓库只有 1 个 commit（快照式历史）**

`git log` 仅 `b721c44`。后果：无 `git blame`、无法按演进做对照式重构、无法用"改造前后 diff 大小"衡量渐进性；出问题时也无从二分定位。
影响：改造期必须**自己建基线**（打 tag + 记录全量测试 Totals + 截图基线），否则"没变坏"无法证明。

### 5.3 P2：卫生与文档

- **文档重复与断链**：`README.md`(18 KB) / `AGENTS.md`(12 KB) / `PRODUCT.md` / `docs/` / `.trae/documents/` 五处承载规范，同一事实多处维护；`docs/superpowers/plans/2026-10-08-…md:5` 引用的 `2026-10-20-planmap-product-roadmap-p0-p1-p2.md` **在仓库中不存在**。
- **`.gitignore` 与已入库文件矛盾**：`.gitignore` 忽略 `.trae/` 与 `docs/superpowers/`，但两者都有文件被跟踪——后续修改不会出现在 `git status` 里，容易"改了没提交"。
- **注释密度极高**：`main.qml` 大量段落是设计史与"为什么否决某方案"。对单人维护是资产，对团队是噪声（同一个决策在代码注释、AGENTS.md、docs 三处重复）。建议把"为什么"迁到 `docs/adr/`，代码注释只留"此处不可改/改了会怎样"。
- **风险断言未闭环**：`LockedDiskCache` 注释承认 `QNetworkDiskCache` 内部过期 timer 未加锁"剩余窗口极小且 Qt 5.12 无从根治"（`main.cpp:65-70`）——这是已知的、被接受的竞态，改造时应记录在案而非遗忘。

### 5.4 安全相关的结构性问题（不能只当代码风格看）

- 控制门禁是**进程级环境变量**（`PLANMAP_SITL_CONTROLS=1`），QML 侧无二次确认状态机；一旦现场用 `setx` 持久化，双击启动即带控制能力——**代码正确但运维语义危险**。建议门禁状态在顶栏常驻可见（当前仅日志 `[Control] SITL controls enabled = 1`）。
- 全屏态最低安全集（`fullscreenSafetyBar`，`main.qml:4914`，z=30）是硬约束，新增覆盖层极易遮挡；而它挂在 `leftPanel` 左上角，位置依赖布局——改造列结构时这是**第一优先回归点**。

---

## 6. 团队配置建议（面向"先梳理、再逐步优化"）

### 6.1 角色与职责

| # | 角色 | 人数 | 核心职责 | 必备技能与知识 |
|---|---|---|---|---|
| 1 | **架构 / 技术负责人**（存量改造主责） | 1 | 冻结"改造不碰区"（安全条、控制门禁、Theme 令牌体系）；定义断言口径迁移方案；把改造拆成可独立回滚的批次；评审每个 PR 的边界 | Qt 5.12 QML 作用域与绑定语义；qmake 工程；MAVLink 分层；能读懂本仓库"为什么"注释并分辨"约定"与"历史妥协" |
| 2 | **QML 前端工程师** | 1–2 | 把 `main.qml` 按"地图 / 遥测 / 控制 / 图传 / 航线 / 对话框"拆为组件；维护 Theme 令牌与三主题可读性；Canvas 仪表性能与无效态遮罩 | Qt Quick Controls 2、Layout/Positioner 绑定环陷阱、Canvas 2D、QML 性能剖析（Repeater 规模、绑定求值）、无障碍语义 |
| 3 | **C++ 协议 / 网络工程师** | 1 | 抽取 `CommandServiceBase`；维护 MAVLink 方言与超时重发；网络缓存线程模型；FFmpeg 管线与 SRT/RTSP 栈 | MAVLink 协议族（Mission/Param/Command）、UDP/QNAM 线程模型、FFmpeg libav* 、QtTest 状态机测试 |
| 4 | **测试 / 质量工程师** | 1 | 建立基线（Totals + 截图）；把"源文本断言"改造为"可观测行为断言"；维护 SITL 回归脚本；守 CI 绿灯 | QtTest（含 `-o` 落盘口径、多测试类单二进制）、QML 运行时探针（`QQmlComponent` + context stub）、SITL/mavproxy 运维 |
| 5 | **构建 / 发布工程师**（可由 1 或 3 兼任 0.5） | 0.5 | 依赖固化（FFmpeg/OpenSSL 校验和）；去硬编码路径；qmake→CMake 可行性评估；Windows CI runner | qmake 与 CMake、MinGW 工具链、windeployqt、PowerShell 7、Windows 打包 |
| 6 | **领域验收（飞手 / ArduPilot 使用者）** | 兼职 | 控制门禁语义、告警优先级、真实状态优先原则的验收签字 | ArduCopter 模式与 failsafe 语义、PreArm 报错含义、现场作业流程 |

> 最小可用配置：**角色 1 + 2 + 4**（架构/QML/测试）即可启动前两个改造批次；C++ 与构建角色在批次 2 之后介入。

### 6.2 运行时依赖结论（团队开工前必须锁定）

**必须（阻塞项）**
1. Windows 10/11 x64 开发机；Qt 5.12.12 mingw73_64 + MinGW 7.3 安装到**非 `D:\` 也可**的路径（建议第一批改造就参数化脚本路径）。
2. OpenSSL 1.1.1h–1.1.1w 一对 DLL（记录版本 + SHA256），否则地图全白且无报错。
3. pwsh 7（不是 5.1）。
4. 能访问高德瓦片域名（TLS）。

**必须（验收项）**
5. Ubuntu VM + ArduPilot SITL + mavproxy（`tools/sim/` 脚本部署），用于控制/任务/参数的端到端回归。
6. 至少一台可跑 Windows 构建的 CI 机器（当前为零）。

**可选（缺失需明示降级，不可默认"应该有"）**
7. FFmpeg shared 构建（无则无画面，`decoderAvailable=false`）。
8. 树莓派 + mediamtx（SRT/RTSP 图传联调）。
9. 数字电台 + 静态 IP 网卡配置（真机链路联调）。
10. Gazebo 视频链路**已废弃**，不要按文档旧描述准备环境。

**无依赖项**：无数据库、无消息中间件、无 Web 后端。持久化全部落在本地 QSettings / 文件 / 瓦片缓存目录。

### 6.3 给团队的三条硬性工作规则（源自代码实证）

1. **先立基线，再动手**：改造前必须固化「全量 QtTest Totals（16 类 / 202 函数）+ 三类启动冒烟（正常 / 全屏 / 设置页）+ 三主题截图」，否则 1-commit 历史下无法证明"没变坏"。
2. **改 QML 结构必须同批改契约测试**，并且**优先改断言口径而不是断言值**——把 `source.contains("function requestControl(...)")` 换成对真实组件/属性的行为断言，避免"为了测试通过而改测试"。
3. **不碰区清单**（改造中被评审直接拒绝的改动）：`fullscreenSafetyBar` 最低安全集与 z 序、`PLANMAP_SITL_CONTROLS` 门禁链路、Theme 令牌单一真相（禁止散落色值/字号）、`LockedDiskCache` 线程模型、TileDownloader 与显示层共享同一缓存实例、`PlanMap.pro` 的 Qt 5.12 版本约束（升 5.15/6 属独立立项，不在存量改造范围）。

### 6.4 建议的改造批次（每批次可独立交付、可回滚）

| 批次 | 目标 | 改动边界 | 完成判据 |
|---|---|---|---|
| **B0 基线** | 让"没变坏"可证明 | 只加不改：tag、测试 Totals 存档、启动冒烟脚本、依赖校验和清单 | 三份基线存档入库；`run-tests.ps1` 一条命令产出同一口径 |
| **B1 门禁** | 建最小 CI | 脚本参数化路径（去 `D:\` 硬编码）、`.pro` 加 `win32:` 守卫、Windows runner 跑构建 + QtTest | CI 绿；新人照 README 一次通过 |
| **B2 测试解耦** | 拆 `main.qml` 的前置条件 | 只改 `tests/tst_mapqml.cpp`：把文本 contains 换为行为断言（组件是否加载、属性/信号是否生效） | 契约测试数量不减少，且 `main.qml` 挪 10 行代码不再致红 |
| **B3 QML 拆分** | 拆单体 | `main.qml` → MapView / TelemetryColumn / ControlPanel / VideoDock / MissionEditor / Alarms + 对话框；每次只搬一块并保持 qrc/qmldir 同步 | 每块独立提交，全量测试 + 冒烟绿 |
| **B4 C++ 收敛** | 消重复 | 抽 `CommandServiceBase`；图源模板单一真相；删死代码（mainwindow、QFlightinstruments 指针、未用 Qt 模块） | 控制类测试全绿且代码量下降；`.pro` 依赖与实际使用一致 |
| **B5 配置收口** | 单一真相 | QSettings → C++ `AppSettings` 门面（默认值/校验/迁移/版本号）；环境变量清单化 | 配置键有唯一声明处；损坏配置有明确回落路径 |

---

## 附录：本次分析的复核命令

```bash
# 规模
find PlanMap/src -path PlanMap/src/link/mavlink -prune -o -type f \( -name '*.cpp' -o -name '*.h' \) -print | xargs wc -l
wc -l PlanMap/qml/main.qml PlanMap/qml/components/*.qml PlanMap/tests/*.cpp

# 契约测试耦合度
grep -c 'source.contains' PlanMap/tests/tst_mapqml.cpp

# 死代码/未用依赖
grep -rn 'parameterControl\|geometryFileHandler' PlanMap/qml/          # 空
grep -rn 'QSqlDatabase\|QGeoCoordinate\|QSerialPort' PlanMap/src/      # 空
git ls-files -s third_party/QFlightinstruments                          # 160000（悬空 submodule）

# 硬编码工具链路径
grep -n 'D:\\\\Qt' tools/*.ps1

# 瓦片模板双写
grep -n 'autonavi' PlanMap/src/map/tiledownloader.cpp PlanMap/qml/main.qml PlanMap/src/main.cpp
```
