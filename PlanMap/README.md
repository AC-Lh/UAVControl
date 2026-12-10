# PlanMap 无人机地面站

> 本文档面向首次接手 PlanMap 的开发与运维人员：从环境搭建、构建部署、连接数据源，
> 到功能使用、参数配置与故障排查。所有内容以当前仓库代码为准（单机单链路形态，
> 2026-12 基线）。更细的设计规格见 `docs/`，逐批变更见仓库根目录 `CHANGELOG.md`。

---

## 一、项目概述

### 1.1 功能定位

PlanMap 是一套面向中型无人机（ArduPilot 系飞控）的**桌面地面控制站**，基于 Qt 5.12 + QML
实现。它承担三类职责：

1. **态势感知**：在地图上实时显示飞机位置、航向、航迹与任务航线，叠加视频与关键遥测；
2. **任务与参数管理**：航线规划、上传/下载、QGC `.plan` 双向兼容、飞控参数批量读写与备份；
3. **飞行控制与安全兜底**：解锁/起飞/返航/降落、引导飞行、虚拟摇杆与物理遥控器接入、
   视觉引导自动入巢、告警与起飞前检查。

设计取向是**工程可运维优先**：单一配置真相（QSettings）、单一动作入口（所有按钮与快捷键
共用同一门禁函数）、关键链路过期判据统一收敛，避免"两套逻辑漂移"。

### 1.2 核心作用

- 与飞控的链路是**窄带控制信道**（MAVLink over UDP/串口），与视频链路完全独立；
- 飞行控制**恒启用**（2026-11-13 决策）：仿真与真机不区别对待，不再有 SITL 环境变量门禁；
  安全由"会话级控制确认 + 逐动作前置条件 + 确认框"三层保证；
- 视觉降落的地面侧只做**观察与任务下发**：20Hz 级视觉闭环在机上（树莓派）本地完成，
  经 TCP 8765 交换任务级命令与阶段状态。

### 1.3 系统架构

```
外部数据源                    PlanMap 内部模块                                  界面
────────────                  ─────────────────                                 ────
飞控 (ArduPilot)
  └─MAVLink(UDP 14550/串口)─▶ LinkManager / MavlinkLink
                                 ├─▶ VehicleRegistry / VehicleState ──▶ 遥测仪表、曲线、告警、地图
                                 ├─▶ FlightControl / MissionControl / ParameterControl
                                 ├─▶ GuidedControl（指点、改高改速、绕点、ROI）
                                 ├─▶ CompassCalibration
                                 └─▶ RcInput（XInput / WinMM 只读摇杆）

树莓派 vision_service
  └─TCP 8765 任务/状态──────▶ VisionLink ──▶ 视觉状态步骤条、任务按钮

树莓派视频源
  └─RTSP/SRT/UDP───────────▶ VideoController
                                 ├─▶ RtspClient → RtpSession → RtpDepacketizer
                                 ├─▶ SrtReceiver（SRT / UDP 直收）
                                 ├─▶ AvDecoder → VideoImageProvider ──▶ QML Image（image://video/N）
                                 └─▶ VideoRecorder（MPEG-TS 录制，唯一录像点）

其他：地图为自建瓦片引擎（QML Canvas + 内存/磁盘双层缓存 + TileDownloader）；
      持久化为 QSettings + 文档\PlanMap（航线、参数、导出）。
```

分层与目录：

| 目录 | 职责 |
|---|---|
| `src/link/` | MAVLink 编解码、UDP/串口通道、链路编排与统计 |
| `src/core/` | 遥测状态、注册表、无边框窗口、主题探测、路径、告警音 |
| `src/control/` | 飞控指令、任务、参数、罗盘校准、引导飞行、视觉链路、遥控器 |
| `src/video/` | RTSP/RTP 栈、SRT/UDP 直收、解码、录像、回放控制 |
| `src/mission/` | 航线文件（自有格式 + QGC `.plan`）、几何文件导入 |
| `src/map/` | 离线瓦片预下载 |
| `qml/` | 主界面、组件库、设置页、JS 规则模块（`VideoSource.js` 等） |
| `tests/` | QtTest 单元测试与 QML 契约测试 |

---

## 二、环境依赖

### 2.1 操作系统与工具链

| 依赖 | 版本 | 说明 |
|---|---|---|
| Windows | 10/11 x64 | 无边框窗口与 DWM 相关实现为 Win32 专用 |
| Qt | **5.12.12 mingw73_64** | 工程按 5.12 编写，禁止直接套用 Qt 6 语法 |
| MinGW | **7.3.0 64-bit** | Qt 安装器 Tools 组件内勾选 |
| C++ 标准 | C++14 | `CONFIG += c++14` |
| PowerShell | **pwsh 7+** | 所有 `.ps1` 必须用 pwsh；5.1 会按 GBK 解析 UTF-8 脚本并用语法错误 |

工具链默认路径为 `D:\Qt\5.12.12\mingw73_64` 与 `D:\Qt\Tools\mingw730_64`。
可用环境变量覆盖：`PLANMAP_QT_BIN`、`PLANMAP_MINGW_BIN`。

### 2.2 Qt 模块

必需：`core gui qml quick quickcontrols2 network concurrent sql positioning`。

可选：`serialport`（串口 MAVLink 链路）。`.pro` 用 `qtHaveModule` 探测，缺失时仅关闭串口
后端，UDP 主链路不受影响。

### 2.3 第三方组件

| 组件 | 是否必需 | 位置 | 缺失后果 |
|---|---|---|---|
| FFmpeg（MinGW 共享库） | 视频解码必需 | `PlanMap/third_party/ffmpeg/{include,lib,bin}` | `HAVE_FFMPEG` 未定义：协议栈与统计照常，但无画面，界面提示解码库未启用 |
| MAVLink（ardupilotmega 方言头文件） | 遥测必需 | `PlanMap/src/link/mavlink/common/` | `HAVE_MAVLINK` 未定义，遥测功能关闭 |
| OpenSSL 1.1.1h+ | 在线地图瓦片必需 | `PlanMap/third_party/openssl/bin/`（仓库自带 1.1.1w） | 在线瓦片 TLS 失败，地图空白 |

说明：

- FFmpeg 推荐 BtbN `win64-gpl-shared` 构建；运行时需把 `bin/*.dll` 拷到 exe 旁，
  `tools/deploy.ps1` 会自动处理。
- OpenSSL 两个 DLL（`libssl-1_1-x64.dll`、`libcrypto-1_1-x64.dll`）必须同版本配对；
  1.0.2 的 `libeay32/ssleay32` 不被 Qt 5.12 接受。`deploy.ps1` 会校验版本后统一拷贝。
- 仓库不提交构建产物：拉到代码后必须自行构建，没有现成 exe。

---

## 三、部署安装

### 3.1 首次构建（推荐一条命令）

```powershell
pwsh -NoProfile -File tools\build.ps1 -Deploy
```

该命令依次完成：qmake 生成 Makefile → `mingw32-make` 编译 → `windeployqt` 部署 Qt 运行时
与 QML 插件 → 拷贝 OpenSSL → 启动自检（8 秒存活、`[SSL] supportsSsl = true`、
无 `TLS initialization failed`）。结束时窗口短暂闪出属正常，那是自检。

产物：`build-release\release\PlanMap.exe`。

### 3.2 分步构建

```powershell
# 仅编译（不部署：此时直接双击 exe 会因缺 Qt5Core.dll 以 0xC0000135 退出）
pwsh -NoProfile -File tools\build.ps1

# 单独部署（改了 OpenSSL、QML import 或 windeployqt 异常时）
pwsh -NoProfile -File tools\deploy.ps1
pwsh -NoProfile -File tools\deploy.ps1 -Config debug
pwsh -NoProfile -File tools\deploy.ps1 -SkipLaunchCheck
```

`build.ps1` 参数说明：

| 参数 | 作用 | 注意 |
|---|---|---|
| 无参数 | release 构建 | 编译完不会自动部署 |
| `-Deploy` | 构建 + 部署 + 自检 | 推荐 |
| `-Config debug` | debug 构建 | 产物在 `build-release\debug\`，部署也要指定 debug |
| `-Clean` | 只删构建产物 | 保留已部署运行时，可安全使用 |
| `-Purge -Force` | 删除整个 `build-release\` | **会连部署一起删**，删后必须重新 deploy |
| `-Jobs N` | 并行编译数 | 默认取 CPU 核数 |

### 3.3 修改 QML 后的强制重编（重要）

`.qml` 内容变化不会自动触发 rcc 重编，增量构建可能仍嵌入旧 QML（冒烟"假绿"）。
`build.ps1` 已内置防护：构建前若发现 qml/js 比 `qml.qrc` 新，会刷新 `qml.qrc`
时间戳强制重编。手工构建时请自行确认，或删除 `build-release\release\qrc_qml.o`。

**新增 QML 组件必须同时登记** `qml/components/qmldir` 与 `qml.qrc`，然后重跑 qmake；
qrc 文件清单变化后不重跑 qmake 会报 `No rule to make target`。

### 3.4 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `MAVLINK_PORT` | `14550` | UDP 主链路监听端口（1–65535，非法值回落 14550） |
| `MAVLINK_PEER` | 空 | 锁定遥测对端：`IP:端口` 精确锁定；`IP`/主机名仅按来源 IP 锁定。真机建议设置，防止同网段伪造心跳抢占指令目标 |
| `PLANMAP_VIDEO_URL` | 空 | 预置视频地址（写入 VideoController 的 sourceUrl），连接时无需再输入 |
| `PLANMAP_MSAA` | `8` | 多重采样档位（`0/2/4/8`），现场核显性能不足或 4K 掉帧时降档 |
| `PLANMAP_EXPORT_DIR` | 文档/PlanMap | 图表与诊断包导出目录覆盖 |
| `PLANMAP_QT_BIN` / `PLANMAP_MINGW_BIN` | 见 2.1 | 构建脚本工具链路径覆盖 |
| `QT_FORCE_STDERR_LOGGING` | 未设 | 设为 `1` 让 GUI 程序输出 stderr，排查必用 |
| `QT_ASSUME_STDERR_HAS_CONSOLE` | 未设 | deploy 自检使用的 stderr 通道开关 |

### 3.5 运行时目录

| 内容 | 路径 |
|---|---|
| 航线草稿 / 任务文件 | `文档\PlanMap\missions\<key>\` |
| 参数备份 | `文档\PlanMap\params\` |
| 图表与诊断包导出 | `文档\PlanMap\` |
| 视频录像 | `视频\PlanMap\recordings\`（回收站 `.trash\` 保留 7 天） |
| 瓦片磁盘缓存 | `QStandardPaths::CacheLocation\tiles` |
| 全部界面设置 | 注册表 QSettings（`PlanMap` 组织名下） |

---

## 四、功能说明

### 4.1 主界面布局

无边框窗口，自上而下为：顶栏（链路/告警/消息/就绪聚合/设置/退出）→ 主工作区
（地图 | 右栏三行）→ 地图与视频全屏容器 → 全屏安全条 → 设置页覆盖层。

右栏三行：视频区 + 姿态仪；详情/动力/链路/曲线/航线页签 + 遥测四格；
控制卡（左「飞行状态」只读 / 右「控制操作」按钮）。

### 4.2 地图与航线

- **底图源**：高德路网/影像、Google 路网/影像、Bing 路网/影像六源。
  高德为 GCJ-02，其余为 WGS84；业务坐标（遥测/航线）恒为 WGS84，
  显示时统一经 `wgsToTile/tileToWgs` 换算。**切换底图源不会导致航点偏移**。
- **操作**：拖动平移、滚轮/捏合缩放、旋转、测距（M）、图源图层切换（◉）、
  离线包预下载（设置页）、右键菜单（设为 Home / 复制坐标 / 加点 / 指点）。
- **航线**：点击加点、拖动改点、表中批量多选（Ctrl/Shift）改高/删除、
  反向、闭合；撤销/重做（Ctrl+Z / Ctrl+Shift+Z）；上传/下载与差异预览；
  QGC `.plan` 导入导出。草稿按 2s 防抖落盘，但**启动与切机不自动恢复**，
  恢复入口在「航线文件 → 恢复上次编辑」。

### 4.3 遥测与仪表

姿态仪、罗盘、油门/升降/信号仪表簇、关键遥测（高度/速度/电压/电流/GPS/Home 距离）、
电池余量盘、电机输出、EKF 健康矩阵、链路统计（含 ICMP 网络 RTT 与图传延迟）、
遥测曲线（多序列、时间窗、缩放平移、导出 PNG/CSV）。

### 4.4 飞行控制

- **门禁**：先勾选「本会话内允许向已连接飞机发送控制指令」，每个动作再弹一次
  含空域与人员安全提醒的确认框；断链或切机自动重置勾选。
- **动作**：解锁/上锁、起飞（高度可设）、返航、降落、模式切换、中止悬停、
  引导飞行（地图指点、改高、改速、绕点、ROI 设置/清除）、虚拟摇杆、物理遥控器。
- **前置检查**：起飞前检查以顶栏「安全检测」徽章呈现（就绪计数 / 未就绪项数，
  点击看完整清单），不阻塞只提示。
- **着陆监控**：低空下降率超限、接地时上锁提醒、接地摘要（Home 偏差/电量/时刻）。

### 4.5 参数与校准

- 飞控参数：全量读取（增量合并、200ms 合并刷新）、搜索过滤、仅显示已修改、
  写入（类型与取值域软校验，越界染色提示）、文本备份（`文档\PlanMap\params\`，
  逐行 `名称,数值`）与顺序恢复（逐条回读确认，失败即停并报告已写入进度）。
- 罗盘校准：多罗盘按 `compass_id` 聚合、三窗超时按状态码分派、校准后待接受窗口。

### 4.6 视频图传

视频与遥测**完全独立**：遥测走窄带 MAVLink，视频走独立宽带链路。支持三种地址：

| 协议 | 地址示例 | 特点 |
|---|---|---|
| `rtsp://` | `rtsp://192.168.1.20:8554/stream` | 自研 RTSP/RTP 栈；`tcp` 穿 NAT 稳、`udp` 延迟略低；支持 Basic/Digest 认证 |
| `srt://` | `srt://192.168.1.20:8890/stream` | 基于 FFmpeg libsrt，弱网用 ARQ 重传，延迟恒定不雪崩；实现自动补 `read:` streamid |
| `udp://` | `udp://@239.255.42.22:57008` | 裸 UDP 直收（组播/单播），最低延迟；组播缺少 `localaddr` 时按设备地址自动选同网段网卡 |

- **播放**：FFmpeg 只负责解码，解出帧经 `VideoImageProvider` 交给 QML `Image`，
  `frameId` 递增驱动刷新。
- **预设**：设置页「图传 → 快速选择」，保存名称 + 地址，MRU 置顶；
  地址支持 `{host}` 模板，随「设备地址」一处修改全局生效。
- **旧地址迁移**：旧 `225.0.0.22:7008` / `225.0.0.23:7009` 会在读取预设、
  上次连接与每机记忆时自动迁移到标准地址（B 路已退役）。
- **录像与回放**：地面站是**唯一录制点**（Pi 不录像）。录像封装为 MPEG-TS，
  不重编码（SRT/UDP 直收为 TS 包直写，RTSP 路径经 FFmpeg 封装），
  按容量预算清理最旧文件，删除进入回收站可撤销；设置页可列表播放、seek、删除。
- **监控指标**：码率（1s 滑动窗）、丢包/抖动（RTP 链路）、解码帧率、端到端延迟
  （SRT/UDP 直收解析 Pi 注入的 H.264 SEI 采集时间戳 + UDP 8770 时钟同步，
  给出实测值；RTSP 链路无同步时钟，不显示伪值）。

### 4.7 视觉引导入巢

- 前置：树莓派 `vision_service` 在线（TCP 8765），设置页填「设备地址」。
- 地面站下发三类任务级命令：视觉自检（START）、返航入槽（RETURN）、中止（ABORT）；
  阶段状态、用码、耗时与入槽结论回显在控制卡「飞行状态」的步骤条。
- 20Hz 闭环控制在机上完成，**地面站不参与逐帧控制**；RTL 返航与 GUIDED 接管由机上
  状态机编排，操作员只做任务级监督。
- 检测框与中心十字画在机上传来的视频上（视觉锁定的直观证据），不在地面叠加。

### 4.8 告警、消息与诊断

- **告警**：分级（fatal/warn），致命告警未确认时呼吸脉冲；告警条只在异常时出现，
  点击展开清单；声音提示三档（关闭/仅致命/全部，同一告警 30s 内最多一次）。
- **消息中心**：统一事件流（告警、飞控 STATUSTEXT、命令结果、任务传输结果），
  上限 100 条，按全部/告警/飞控/操作过滤，打开即清零未读。
- **诊断包**：关于页或命令面板导出脱敏 JSON（设置摘要/链路/图传/视觉/飞控/最近消息），
  不含设备地址、坐标轨迹与图像。

### 4.9 界面与无障碍

三主题（深色/浅色/柔雾）平滑过渡并持久化；数据字号三档、布局密度三档、
减少动效、低光模式、触摸模式；1024px 最小宽度下无页面级滚动；
全部 Canvas 仪表带 Accessible 语义。

### 4.10 快捷键

| 快捷键 | 功能 |
|---|---|
| `Ctrl+K` | 命令面板 |
| `Ctrl+1` | 切换到带框主图传预设 |
| `Ctrl+R` | 开始 / 停止录像 |
| `Ctrl+M` | 消息中心 |
| `F` | 地图/视频全屏切换 |
| `M` | 测距开关 |
| `Ctrl+S` | 保存航线 |
| `Ctrl+Z` / `Ctrl+Shift+Z` / `Ctrl+Y` | 撤销 / 重做 |
| `Esc` | 逐层退出弹层 |

设置页与任何弹层打开时，全局快捷键自动让出按键。

---

## 五、配置指南

### 5.1 配置入口与持久化

界面配置唯一入口是**设置页**（顶栏「设置」）。所有键通过 `Qt.labs.settings` 写入
QSettings，改动即时生效并自动保存，无需重启。视频地址、任务级命令与参数备份
另见第三节的运行时目录。

### 5.2 关键配置项

**通用**

| 设置项 | 键 | 默认 | 说明 |
|---|---|---|---|
| 底图源 | `mapSource` | `gaode_road` | 六源；退役源历史值自动回退高德路网 |
| 地图占屏比例 | `mapWidthRatio` | 0.5 | 0.5 / 0.6 / 0.66，仅非全屏态生效 |
| 记住地图位置 | `rememberMapView` | 开 | 关闭则每次回默认视野 |
| 窗口分辨率 | `windowResolution` | 自适应 | 0 自适应 / 1–3 固定档 / 4 最大化 |
| 主题 | `themeMode` | -1 | -1 跟随系统 / 0 深色 / 1 浅色 / 2 柔雾 |
| 数据字号 | `dataTextScale` | 1 | 0 紧凑 / 1 标准 / 2 大字 |
| 布局密度 | `uiDensity` | 1 | 只影响右栏间距与列表行高 |
| 减少动效 | `reduceMotion` | 关 | 关闭非状态类动画 |

**链路与设备**

| 设置项 | 键 | 默认 | 说明 |
|---|---|---|---|
| 设备地址 | `deviceHost` | 空 | 树莓派的 IP。视频 SRT/RTSP、视觉 8765、延迟时钟统一引用此值；换 IP 只改这一处 |
| 视觉伴飞端 | `visionEndpoint` | `127.0.0.1:8765` | 随设备地址自动同步为 `<设备地址>:8765` |
| 串口端口 | `mavlinkSerialName` | 空 | 与 UDP 主链路**并存**，不是二选一 |
| 波特率 | `mavlinkBaud` | 57600 | 自动识别会试 115200 / 57600 |
| 串口自动识别 | `mavlinkAutoConnect` | 开 | UDP 无心跳时后台线程试探串口 |
| UDP 来源白名单 | `mavlinkSourceWhitelistJson` | 空 | 空 = 自动学习；`MAVLINK_PEER` 优先级更高 |

**图传**

| 设置项 | 键 | 默认 | 说明 |
|---|---|---|---|
| 上次地址 | `videoLastUrl` | 空 | 连接成功后保存的实际地址（设置页连接时写入展开后的 URL） |
| 传输模式 | `videoLastTransport` | `tcp` | 仅对 `rtsp://` 生效 |
| 预设 | `videoPresetsJson` | 空 | `""` 用默认；`"[]"` 尊重删光；损坏回默认 |
| 预设使用计数 | `videoPresetMrJson` | 空 | 预设弹层 MRU 排序 |
| 每机视频记忆 | `fleetVideoJson` | 空 | 切机时按 sysid 自动接入该机的流 |
| 录像容量预算 | `videoRecordBudgetMb` | 2048 | 64–32768 MB，起录前按预算清理最旧 |

**告警与安全**

| 设置项 | 键 | 默认 | 说明 |
|---|---|---|---|
| 低电阈值 | `fleetLowBatteryPct` | 20 | 10–40，低电告警与电池红档共用 |
| 下降率阈值 | `alarmDescentRateMps` | 2.0 | 低空超过即报致命告警 |
| 低空高度 | `alarmLowAltM` | 15 | 着陆监控的低空判据 |
| Home 距离提醒 | `alarmHomeDistM` | 0 | 0 = 关闭 |
| 声音提示 | `soundAlerts` | 1 | 0 关闭 / 1 仅致命 / 2 全部 |

### 5.3 修改注意事项

1. **不要手工编辑 QSettings 注册表**：JSON 键损坏虽有兜底（回默认、不卡启动），
   但会静默丢配置；改配置一律走设置页。
2. **`{host}` 模板只用于预设**：保存预设时会把当前设备 IP 压回 `{host}`，
   换设备不失效；组播与仿真地址不带 host，填实际地址。
3. **组播必须显式绑定网卡**：多网卡（含 VirtualBox/VMware 虚拟网卡）环境下，
   系统默认选路可能指向错误网卡。程序会按设备地址自动补 `localaddr`；
   若手工填写了 `localaddr`，程序不再覆盖，请确认其为本机地址。
4. **切换图传协议前缀即切换实现**：`srt://` 与 `udp://` 走 FFmpeg 直收，
   `rtsp://` 走自研协议栈；传输模式下拉只影响 `rtsp://`。
5. **改 QML 后必须重建并确认 qrc 已重编**（见 3.3），否则跑的是旧界面。

---

## 六、常见问题排查

### 6.1 构建与部署

**报"缺少工具链目录"**
Qt 或 MinGW 不在默认路径。设置 `PLANMAP_QT_BIN` / `PLANMAP_MINGW_BIN`，或按 2.1 安装。

**脚本报语法错误、乱码**
用了 Windows 自带 PowerShell 5.1。改用 `pwsh`（PowerShell 7）。

**双击 exe 无任何反应，或 0xC0000135 退出**
未部署或部署目录被清理。执行 `tools\deploy.ps1`。
`-Purge` 会删除部署，删后必须重新部署。

**链接报 Permission denied**
有残留 `PlanMap.exe` 进程占用文件。先 `Stop-Process -Name PlanMap -Force`；
管理员权限启动过的实例同样会锁 exe。

**改了 QML 但界面没变**
qrc 未重编（嵌入旧 QML）。用 `build.ps1`（自动刷新 qml.qrc 时间戳），
或删除 `build-release\release\qrc_qml.o` 后重编。

**新增 QML 组件后报找不到类型**
未登记 `qmldir` / `qml.qrc`，或登记后未重跑 qmake。qrc 清单变化必须重跑 qmake。

**报 "No rule to make target"**
qrc 文件列表变化但 Makefile 缓存了旧清单。重跑 qmake。

### 6.2 遥测与链路

**界面正常但收不到任何飞机**
1. 是否已有第二个实例在运行（UDP 14550 只能被一个进程绑定）；
2. 日志是否出现 `UDP listener unavailable`；
3. 用 `tools\udp_probe.py` 抓包确认遥测是否到达；
4. 防火墙/虚拟网卡是否抢占了 14550。

**设置了 `MAVLINK_PEER` 后数据全被丢弃**
锁定形态与对端不匹配。SITL / mavlink-routerd 的源端口是临时的，请用
`MAVLINK_PEER=<IP>`（不带端口）形态，不要写死端口。

**串口链路连不上**
确认波特率（常见 57600/115200）、8N1 无流控；串口枚举与试探在后台线程，
界面可能延迟 1–2 秒刷新。自动识别开启时优先尝试插入设备。

### 6.3 视频图传

**黑屏但状态显示"已连接"**
- 组播：`localaddr` 是否指向电台网卡；
- `udp://@:端口` 监听式地址在 Windows 会优先绑 IPv6，程序已归一为 `0.0.0.0`，
  若手工改过地址请保持该形态；
- 推流端是否真在发（看 Pi 日志 `[streamA] frames=... fps=...`）。

**SRT 连不上，日志提示 Peer rejected connection**
streamid 不符合 mediamtx 约定。用 `srt://<IP>:8890/stream`（程序自动补 `read:`）
或显式 `?streamid=read:stream`；裸路径会被当成推流请求而拒绝。

**RTSP 有画面但延迟越来越大**
用 `tcp` 传输时丢包会阻塞队列。改 `udp` 传输，或改用 `srt://`（ARQ 重传）。

**画面周期性花屏**
UDP 组播大帧分片在弱网下丢片。改用 SRT 预设，或降低上行码率与帧率。

**录像文件无法播放**
直收链路（SRT/UDP）的录像语义与 RTP 链路不同，若遇到损坏请先用 RTSP 链路录制，
并反馈实际流类型以便定位。录像写入失败（磁盘满/权限）时状态会显式报错并停录，
不会出现"显示录制中但文件缺尾"。

**删除的录像找不回**
删除进入 `recordings\.trash\`，7 天内可在设置页「视频回放」点「撤销删除」恢复；
超出保留期会被惰性清理。

### 6.4 视觉与地图

**视觉状态一直离线**
1. 设置页「设备地址」是否已填树莓派 IP；
2. Pi 上 `ss -tlnp | grep 8765` 是否监听；
3. 若 Pi 启用了控制通道鉴权（`UAV_REQUIRE_AUTH` / `UAV_CTRL_ALLOW`），
   确认地面站 IP 在白名单内。

**地图空白 / 瓦片加载失败**
OpenSSL 缺失或版本不符（见 2.3）；或底图源在当前网络不可达。可切换高德源，
或用离线包预下载后断网浏览。

**航点整体偏移几百米**
底图源与业务坐标基准不一致。请使用内置六源；不要把 WGS84 业务坐标直接
当成瓦片坐标喂给地图换算。

### 6.5 日志抓取

GUI 程序默认不写 stderr，排查时：

```powershell
$env:QT_FORCE_STDERR_LOGGING = "1"
Start-Process -FilePath build-release\release\PlanMap.exe -RedirectStandardError err.log
```

注意中文乱码通常是编码误读，判断错误类型请看枚举码而非错误文本。

---

## 七、版本更新记录与贡献说明

### 7.1 版本记录

版本号采用日期（`YYYY.MM.DD`），避免与飞控/电台固件版本混淆。
逐批变更、现场部署注意事项与回滚参数见仓库根目录 **`CHANGELOG.md`**；
详细方案与评审结论见 `docs/`。

近期要点（完整内容以 CHANGELOG 为准）：

- **2026.12**：图传统一为单路带框流；组播地址标准化为
  `239.255.42.22:57008`（RFC 2365 本地作用域 + IANA 动态端口段），
  旧 A/B 地址自动迁移；组播接收按设备地址自动绑定网卡；单路带框 H.264
  由机上前置绘制，B 路组播退役。
- **2026.12.03**：交互 P0/P1 批次、快捷键补齐、场景预设、航点批量编辑、
  录像删除可撤销、一键诊断包、告警阈值个性化、曲线缩放平移。
- **2026.11**：恒单机化重构（多机能力物理删除）、视频 SRT 支持、
  遥控器接入、视觉入巢集成、串口数传并存。

### 7.2 贡献与开发约定

提交前请确认以下几点（多数来自历史事故）：

1. **新增 QML 组件**必须登记 `qml/components/qmldir` 与 `qml.qrc`，并重跑 qmake。
2. **改 UI 结构**同步更新 `tests/tst_mapqml.cpp` 的契约断言（部分断言对缩进敏感）。
3. **新增控制类**必须加入 `tests/tests.pro`，否则会逃过测试直到真机评审。
4. **禁止在 QML 里写死颜色/字体**：颜色统一走 `Theme` 令牌，字体走
   `Theme.fontFamilyUi / fontFamilyMono`。
5. **禁止页面级滚动**：仅允许列表类组件内部滚动。
6. **异常处理按边界划分**：只在系统边界（用户输入、外部 API、网络）做校验，
   内部代码信任框架保证。
7. **提交前跑全量测试**：

   ```powershell
   pwsh -NoProfile -File tools\run-tests.ps1
   ```

   全量默认全新构建；`-Incremental` 复用目标文件。exit code = 失败数。
8. **发布前跑一遍 release 构建 + 启动冒烟**，确认无 QML 加载错误与绑定环
   （冒烟 stderr 需 grep `Binding loop|Cannot assign|qrc:`）。
9. **不要提交** `build-*`、`third_party/ffmpeg/bin/*.dll`、日志与本地配置。

### 7.3 分支与协作

当前主线为**单机形态**（`main` 与 `feature/single-uav` 对齐）。多机版本冻结在
独立分支、永不回流；新功能直接在单机主线开发。改动前先读 `AGENTS.md` 与
`docs/` 中对应主题的设计说明，避免与既有约定冲突。
