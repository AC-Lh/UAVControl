# PlanMap 无人机地面站

基于 Qt 5.12（QML）的地面站：高德地图航迹显示、任务规划与上传、MAVLink 遥测与飞行控制。
MAVLink 使用 ardupilotmega 方言（vendored 头文件，随仓库分发），数传链路支持 UDP（默认监听 14550）与串口直连双后端（第 5a 节）。

> 本文档面向所有拉取代码的人：环境搭建、构建部署、启动运行、连数据源、跑测试、分发，
> 以及每一步已知的坑。**请完整阅读对应章节再动手，多数"莫名其妙"都有前人踩过的记录。**

## 1. 环境要求

| 依赖 | 版本 | 硬编码路径 | 说明 |
|---|---|---|---|
| Qt | 5.12.12 mingw73_64 | `D:\Qt\5.12.12\mingw73_64` | 装其他路径必须改脚本（见下） |
| MinGW | 7.3.0 64-bit | `D:\Qt\Tools\mingw730_64` | Qt 安装器 Tools 组件里勾选 |
| PowerShell | pwsh 7+ | — | 命令行 `pwsh` 可用即可 |
| OpenSSL | 1.1.1h 及以上 | 自备 DLL | 见第 2 节 |

注意事项：

- **必须用 pwsh（PowerShell 7）运行所有 .ps1**。脚本是 UTF-8 无 BOM 编码，
  Windows 自带的 PowerShell 5.1 会按 GBK 解析，直接报"语法错误"——这不是脚本坏了。
- **重装 Qt 必须回到上述两个路径**，build.ps1 / deploy.ps1 / run-tests.ps1 三处脚本
  硬编码了它们；路径不符时脚本第一道检查就会抛 `缺少工具链目录`。
  若确需改动路径，三个脚本同步修改。
- **MinGW 的 bin 必须在 PATH 最前**（脚本已自动处理，无需手动）。历史上缺失时的症状是：
  g++ 以"退出码 1 + 零输出"静默失败——cc1plus.exe 依赖同目录运行库 DLL，
  看起来像代码写错，实际是环境问题。
- `build-*` 目录（build-release、build-tests 等）被 .gitignore 排除，**仓库里没有现成 exe**，
  所有人拉取代码后必须自己构建（见第 3 节）。

## 2. OpenSSL 准备

程序用 TLS 拉高德在线瓦片，OpenSSL 是硬依赖，windeployqt **不会**代拷。

- 需要两个 DLL：`libssl-1_1-x64.dll`、`libcrypto-1_1-x64.dll`。
- **版本必须 ≥ 1.1.1h**（早于 h 缺 CVE-2022-0778 等修复，正落在 TLS 攻击面上；
  1.1.1w 是 1.1.1 系列最终版）。deploy.ps1 会自动校验，版本不符直接拒绝部署。
- **不要用 1.0.2 的 libeay32/ssleay32**——Qt 5.12.12 不认。
- **两个 DLL 必须同版本配对**，混用属未定义行为；脚本会先整体校验再统一拷贝，
  避免留下"只换了一个"的半成品。
- **仓库已自带可信来源 DLL**（2026-10-23 落位）：`PlanMap\third_party\openssl\bin\`
  放有 FireDaemon 官方构建的 1.1.1w（来源与 SHA256 记录见该目录说明文件），
  deploy.ps1 **默认从该目录取用**，`-OpenSslSource` 仍可显式覆盖。
  历史默认 `D:\BaiduNetdisk\module\ImageViewer` 是开发期临时取用（不可审计），
  已废弃——如脚本报缺文件，先确认 third_party 目录完整再考虑覆盖来源。
- **对外发布前核对 third_party 目录说明文件里的版本号 + SHA256 记录**。

## 3. 构建与部署

### 3.1 一条命令（推荐）

```powershell
pwsh -NoProfile -File tools\build.ps1 -Deploy
```

依次执行：qmake + mingw32-make 编译 → windeployqt 部署 Qt 运行时与 QML 插件
→ 拷贝 OpenSSL → **启动自检**（自动拉起一次应用，断言 8 秒后进程仍存活、
`[SSL] supportsSsl = true`、无 `TLS initialization failed`）。
结束时窗口短暂闪出属正常，那是自检，不是程序自己启动了。

产物：`build-release\release\PlanMap.exe` 与 `PlanMapPlayer.exe`（独立复盘播放器，
2026-12-16 起随 `-Deploy` 自动构建并拷贝到同一发布目录，共享已部署的 Qt/FFmpeg 运行时）。

### 3.2 build.ps1 参数与陷阱

| 参数 | 作用 | 陷阱 |
|---|---|---|
| （无参数） | release 构建 | 构建完若没部署会提示缺 Qt5Core.dll，此时直接运行 exe 必失败 |
| `-Deploy` | 构建后自动跑 deploy.ps1 | 推荐，一步到位 |
| `-Config debug` | debug 构建 | 产物在 `build-release\debug\`，部署也要 `-Config debug`，两套目录互不相通 |
| `-Clean` | 只删构建产物（*.o / moc / exe / Makefile） | **保留已部署运行时**，可放心用 |
| `-Purge` | 整目录删除 `build-release\` | **会连部署一起删掉**，必须显式加 `-Force` 才执行；删后必须重新 deploy.ps1，否则程序无法启动 |
| `-Jobs N` | 并行编译数 | 默认取 CPU 核数 |

关键教训（脚本注释里也写了）：`build-release\<config>\` 同时是 windeployqt 的部署目录，
里面是 Qt 运行时 DLL、QML 插件目录（platforms\、QtQuick\ …）、opengl32sw.dll 和 OpenSSL。
qmake/make 只重建 .o 与 exe，**永远不会重建这些运行时**。曾经整目录删除把部署连同应用
一起删掉，导致程序再也打不开。

### 3.3 deploy.ps1

单独执行部署（改了 OpenSSL 或 windeployqt 出问题时）：

```powershell
pwsh -NoProfile -File tools\deploy.ps1                 # release
pwsh -NoProfile -File tools\deploy.ps1 -Config debug   # debug
pwsh -NoProfile -File tools\deploy.ps1 -SkipLaunchCheck # 跳过启动自检
```

它做三件事：windeployqt（`--qmldir` 指向 `PlanMap\qml`，保证 QML 插件被扫到）→
校验并拷贝 OpenSSL → 后置断言 + 真实启动一次。
**deploy 是"能双击运行"的最后一步**，缺了它 exe 一启动就因找不到 Qt5Core.dll
以 0xC0000135 退出，且没有任何输出。

## 4. 启动与控制

- **飞行控制恒启用**（2026-11-13 用户决策）：仿真与真机不区别对待，
  **不再有 `PLANMAP_SITL_CONTROLS` 环境变量门禁**。双击 `PlanMap.exe`
  即可直接下发控制指令，日志打 `[Control] command gate = always enabled`。
- **操作级安全确认仍在**：控制区需勾选「本会话内允许向已连接飞机发送控制指令」
  （换机/断链自动重置），每个动作还有一次确认框（含空域与人员安全提醒）；
  起飞/解锁另有逐操作前置条件（链路/心跳/GPS/位置有效性/模式等）。
  起飞前检查以顶栏「安全检测」徽章呈现（图标 + 就绪计数 / 未就绪项数，点击
  看完整清单与原因）；告警胶囊只在异常时出现，无告警不再占顶栏横幅。
  顶栏「消息」图标（带未读角标）汇总告警出现/恢复、飞控 STATUSTEXT、飞控
  命令与任务传输结果，可过滤与清空（打开即视为已读）。
- **同一时间只跑一个实例**。第二个实例绑定 UDP 14550 失败，日志会打
  `[MAVLink] UDP listener unavailable; telemetry disabled`，表现为界面正常但收不到任何车。
- **抓 GUI 程序日志**：Qt GUI 应用默认不写 stderr，排查时：
  ```powershell
  $env:QT_FORCE_STDERR_LOGGING = "1"
  Start-Process -FilePath build-release\release\PlanMap.exe -RedirectStandardError err.log
  ```
  另有 `QT_ASSUME_STDERR_HAS_CONSOLE=1`（deploy.ps1 自检用的就是它）。
- **"闪退"先别急着认定崩溃**：常见情况是旧实例退出。真崩溃查 Windows
  事件日志（事件 ID 1000，来源 Application Error），本项目无已知崩溃记录。
- **航线草稿**：编辑内容按 2s 防抖自动落盘到 `missions/<key>/_draft.waypoints`，
  但**启动与切机都不自动恢复**（地图保持干净现场）；恢复入口在
  「航线文件」对话框的「恢复上次编辑」。

## 5. 连接数据源

程序监听 **UDP 14550**（可用环境变量 `MAVLINK_PORT` 覆盖，取值 1–65535，非法值回落 14550）。
控制指令超时/重发与视觉伴飞链路保活参数也可经环境变量覆盖（默认值不变，非法/越界回落默认）：
`PLANMAP_FC_ACK_TIMEOUT_MS`（3000）、`PLANMAP_FC_MODE_TIMEOUT_MS`（5000）、
`PLANMAP_FC_EXEC_TIMEOUT_MS`（15000）、`PLANMAP_FC_MAX_RETRIES`（2）；
`PLANMAP_VISION_RETRY_MS`（3000）、`PLANMAP_VISION_KEEPALIVE_MS`（5000）、
`PLANMAP_VISION_KEEPALIVE_TIMEOUT_MS`（15000）、`PLANMAP_GUIDED_ACK_TIMEOUT_MS`（3000）、
`PLANMAP_ORBIT_SPEED_MPS`（3.0）。数据目录也可经 `PLANMAP_DATA_DIR`（默认 Documents/PlanMap）、
`PLANMAP_RECORDINGS_DIR`（默认 Movies/PlanMap）、`PLANMAP_TILE_CACHE_DIR`（默认 CacheLocation/tiles）覆盖。

- **固定对端（可选，真机/复杂网络环境建议设置）**：环境变量 `MAVLINK_PEER`。
  - `MAVLINK_PEER=192.168.150.101:14550`（或 `[::1]:14550`、`主机名:端口`）：
    精确锁定——既预配置指令目标（免等待首包），又只接受该 ip:port 的入站数据报。
  - `MAVLINK_PEER=192.168.150.101`（无端口）或 `[::1]` 或纯主机名：
    仅按来源 IP 锁定，源端口不限（端口从首个合规数据报学习）。**SITL/mavlink-routerd
    的 UDP 源端口是临时的（重启即变），对接它们请用此形态**，否则重启后
    数据会被全部拒收。
  - 锁定后，其它来源的数据报一律丢弃并计入 `rej` 计数（诊断日志可见）。
    这是防"同网段伪造心跳抢占指令目标"的唯一手段：不设置时程序按
    last-writer-wins 自动学习对端（SITL 对接便利，但信任同网段所有主机）。
  - 配置格式非法时告警并回落自动学习，不会导致程序无法启动。

- **SITL 仿真**：VM 内 ArduPilot SITL 侧加 `--out=udp:<宿主机IP>:14550`。
  宿主机 IP 按虚拟网络而定（VMware NAT 网卡通常是 VMnet8 的宿主侧地址）。
  仓库自带仿真脚本：`sim\start_sim.sh`（统一启动 + 三项自检）、
  `sim\stop_sim.sh`；旧的 `tools\sim\*` 为历史版本，已由 `sim\` 取代。
- **mavlink-router 转发**：仿真与真机统一用 `mavlink-routerd`（见 `sim/start_sim.sh`），
  不再依赖 mavproxy；router 由脚本 `setsid nohup` 拉起，无需 `--daemon`。
- **实际飞控**：数传对接到本机 UDP 14550。
- **防火墙**：Windows 防火墙实测无需额外放行规则（UDP 入站已验证可达）。
- 链路诊断工具：`tools\udp_probe.py`（限时抓包 + 消息类型统计 + 退出码判定）。

## 5a. 数传链路（UDP 主链路 + 串口并存）

单机单链路架构（2026-11-12 恒单机化）：链路编排收敛在 **LinkManager**，
形态为"单 UDP 常驻主链路 + 串口并存"。主链路有独立的心跳状态机
（Bound/Connected/Lost）、对端与统计；遥测按 sysid 注册进 VehicleRegistry，
**指令经 `sendToSysid` 路由**（单上行：随最新来包刷新，仅当前机放行）。
顶栏链路状态即主链路状态：Connected 即"已连接"；曾连上后心跳丢失才报
"链路丢失"。

**冷启动死锁破除（2026-12-28）**：mavlink-router gcs-radio（UDP Client 出口）
等地面站先发包锁定单播目标，地面站等首包学习 peer——双方互等导致重启后遥测
零数据（2026-12-24 现场实测）。现无 peer 时 GCS 心跳改为喊话发出：仅 IP 锁定
定向 `ip:<本链路端口>`，完全无 peer 受限广播 `255.255.255.255:<本链路端口>`
（不跨网段，QGC 同款做法）；已学习 peer 仍单播。自身回环按"源端口==监听端口
且来源为本机"双条件过滤，不学习不冒充状态。见 tst_linkmanager 两个新用例。

MavlinkLink 支持串口传输后端（`HAVE_SERIALPORT` 条件编译，`.pro` 自动探测
Qt SerialPort 模块），参数固定 **8N1 无流控**；两条后端共用字节→报文解析
循环与心跳状态机，业务层不感知传输类型。

**配置入口**：设置页 → 数传链路（落盘进 appSettings，QSettings 单一真相）：

| 设置项 | 键 | 默认 | 说明 |
|---|---|---|---|
| 串口端口 | `mavlinkSerialName` | 空 | 系统可用串口清单下拉（名称+描述） |
| 波特率 | `mavlinkBaud` | 57600 | 数传电台惯例；自动识别会试 115200/57600 |
| 自动识别 | `mavlinkAutoConnect` | 开 | 见下 |

- 启动端口：`MAVLINK_PORT` 环境变量或默认 14550 建主链路，由 main.cpp 启动
  时建好**常驻**；设置页不再增删 UDP 链路（旧 `mavlinkUdpPortsJson` 端口集
  已随恒单机化退役）。
- 串口链路经设置页"连接"按钮建立（`startSerialLink`），与 UDP 主链路
  **并存**（不是二选一）；断开用同处"断开"。`mavlinkTransport` 键已退役。
- `MAVLINK_PEER` 环境变量锁主链路（14550）：锁定指令目标来源防同网段伪造。

**自动识别**（QGC autoconnect 惯例）：挂**主链路**，其 UDP 未连上心跳时，
独立 worker 线程每 2 秒轮询枚举串口，以 115200/57600 逐口试探——打开 → 发
GCS 心跳 → 1.5 秒窗内收到有效 MAVLink 帧即确认，自动建链。**枚举与试探全部
在 worker 线程做**：USB CDC 驱动的串口属性查询实测会把主线程挂死秒级以上
（2026-10-22 冒烟实证），绝不能在 GUI 线程做。

**遥测流请求**：主链路首次连上飞控主动请求（旧固件 `REQUEST_DATA_STREAM`
ALL@4Hz + 新固件 `SET_MESSAGE_INTERVAL` 按报文定档：ATTITUDE 10Hz / 位置·HUD
5Hz / 系统·GPS·电池 1-2Hz），首跳 2 秒后补发一轮兜底窄带丢包，重连后重新
请求（幂等无害）。

**启动恢复语义**（2026-11-12 恒单机化后）：
- UDP 主链路常驻：由 main.cpp 启动按 `MAVLINK_PORT` 或默认 14550 建好，
  无需恢复逻辑；
- 设置存了串口 → 启动尝试 `startSerialLink` 并存建链；**恢复失败只告警不
  回退**——UDP 主链路本来就在跑，串口设备可能只是本次未插，设置不改写；
- 设置页串口下拉有挂起选择：popup 重开重枚举时保留用户未应用的选项，应用
  成功后才回落 store 基准。

**测试形态**：tests.pro 故意不链 serialport（`serialAvailable=false`），正好
覆盖 QML"串口档隐藏"分支；串口解析路径经 `feedBytes()` 复用层覆盖；链路
幂等/重启/串口回退/单上行路由见 tst_linkmanager。

## 5b. 视频图传（RTSP）

图传与遥测**完全独立**：MAVLink 链路（UDP 14550）是窄带控制信令，视频走
另一条 RTSP/RTP 宽带链路，两者并行互不干扰。协议栈自研（RTSP 1.0 信令 +
RTP/RTCP 解析 + H.264/H.265/AAC 组帧），FFmpeg 只承担解码。

**使用方式**：右栏视频区右上角「连接视频」按钮（首次弹地址对话框）。
地址格式 `rtsp://[用户:密码@]主机[:554]/路径`，端口缺省 554。
也可环境变量预配置（现场部署免输入）：

```powershell
setx PLANMAP_VIDEO_URL "rtsp://192.168.150.101:8554/stream"
```

- **传输模式**（对话框可选，默认 tcp）：
  - `tcp`（RTP/AVP/TCP interleaved）：RTP/RTCP 复用 RTSP 连接（554 端口），
    穿 NAT/防火墙稳，丢包由 TCP 重传兜底；
  - `udp`（RTP/AVP unicast）：本地开偶数端口对收流，延迟略低，
    但要求地面站与源双向可达，且丢包率指标才有意义（TCP 无丢包概念）；
  - `srt://` 地址前缀（SRT 模式）：由 URL 前缀决定（传输模式下拉仅对
    rtsp:// 生效）。SRT（Secure Reliable Transport，UDP + ARQ 自动重传
    + 可选 FEC + AES 加密）在**无线链路丢包率高**时延迟恒定不雪崩——
    TCP 模式丢 1 包会阻塞队列致延迟激增，SRT 靠 120ms 缓冲区把重传
    悄悄补齐。前提：树莓派 mediamtx 开启 SRT 监听（默认 udp 8890，
    配置见下方脚本），PlanMap 地址填 `srt://192.168.1.20:8890/stream`。
    streamid 走 mediamtx 约定：`read:<路径>` 拉流 / `publish:<路径>` 推流，
    裸路径会被 mediamtx 当成推流请求遭拒（握手 "Peer rejected
    connection"）——实现层自动为不含 `:` 的路径补 `read:`，显式带前缀
    的原样尊重（可对接非 mediamtx 源）。
    实现基于 FFmpeg avformat 内建 libsrt（QThread 拉流线程 → Annex-B
    直喂解码器），码率统计为字节滑动窗（SRT 无 RTP 序号，丢包率显示
    0 无意义）。SRT 缓冲/连接超时与 UDP 读超时可经环境变量覆盖（默认值
    不变）：`PLANMAP_SRT_LATENCY_US`（120000）、`PLANMAP_SRT_TIMEOUT_US`
    （3000000）、`PLANMAP_UDP_TIMEOUT_US`（5000000）、`PLANMAP_SRT_PORT`（8890）。
    断流重连退避与无帧看门狗：`PLANMAP_RECONNECT_BASE_MS`（2000）、
    `PLANMAP_RECONNECT_CAP_MS`（30000）、`PLANMAP_NOFRAME_TIMEOUT_MS`（5000）。
    离线瓦片预下载节流/超时/重试：`PLANMAP_TILE_PACE_MS`（120）、
    `PLANMAP_TILE_REQUEST_TIMEOUT_MS`（15000）、`PLANMAP_TILE_RETRY_DELAY_MS`（500）。

- **图传预设**（连接配置档案，免重复输入协议/IP/端口）：设置页 → 图传
  → 「快速选择」下拉 + 「保存预设」行（名称 + 当前流地址，同名覆盖、
  异名追加，「删除」移除选中项）；主界面「连接视频」对话框顶部同款
  「快速选择」下拉，选中仅填充地址表单（协议由 URL 前缀决定，srt 地址
  传输模式下拉显示切 srt 档），连接仍手动点。内置默认两条（树莓派
  SRT/RTSP，可删可改），落盘键 `videoPresetsJson`（JSON 数组
  `[{name,url}]`，与曲线配置同惯例：`""` 用默认、`"[]"` 尊重删光、
  解析失败回默认）。

- **树莓派 SRT 开启脚本**（`~/setup-srt.sh`，需 sudo）：
  ```bash
  sudo bash ~/setup-srt.sh   # sed 开启 mediamtx.yml 的 srt: yes + 重启服务
  ```
- **自动重连**：断流后指数退避（2s→4s→…→30s 封顶）自动重连，
  连接成功后归零；用户点「断开」不触发重连。重连进度显示在状态 chip。
- **流质量监控**：状态区实时显示码率（1s 滑动窗）、丢包率（RTP 序号
  gap 推算）、抖动（RFC 3550 A.1）、解码帧率。**端到端延迟**：SRT/UDP
  直收配合 Pi 注入的 H.264 SEI 采集时间戳（`PLMAP-H264-TS-01`）+ UDP 8770
  时钟同步可给出实测值；RTSP 链路无同步时钟，界面只给估算口径。
- **编码兼容**：H.264（FU-A/STAP-A）、H.265（FU/AP）、AAC（RFC 3640
  mpeg4-generic）。SDP sprop 带外参数集自动前置；AAC 要求 SDP 带
  config=（AudioSpecificConfig）。
- **认证**：支持 Basic 与 Digest（RFC 2617，含 qop=auth），
  401 质询后自动重试一次。
- **树莓派侧推流参考**（CSI 摄像头）：
  ```bash
  # picamera2 自带示例（HTTP MJPEG，非 RTSP，可作为无解码依赖的过渡）
  python3 /usr/share/doc/python3-picamera2/examples/mjpeg_server.py
  # RTSP 标准方案：mediamtx + ffmpeg（或 libcamera/GStreamer 推流）
  ffmpeg -f v4l2 -i /dev/video0 -c:v h264_v4l2m2m -b:v 2M \
         -f rtsp rtsp://localhost:8554/stream
  ```
- **FFmpeg 解码库部署**（H.264/H.265/AAC 解码必需，缺失时协议栈与
  监控照常工作但无画面，`decoderAvailable=false` 会在空态提示）：
  放 MinGW 版共享库到 `PlanMap/third_party/ffmpeg/`
  （`include/` + `lib/` + `bin/`，推荐 BtbN win64-gpl-shared 构建），
  `.pro` 自动探测后定义 `HAVE_FFMPEG`。运行时需把 `bin/*.dll`
  拷到 PlanMap.exe 旁（同 OpenSSL 的手动部署模式，二进制不入库）。

## 6. 测试

```powershell
# 全量
pwsh -NoProfile -File tools\run-tests.ps1 -Incremental

# 单个测试类
pwsh -NoProfile -File tools\run-tests.ps1 -Incremental -Class TestVehicleState
```

- **本环境下 QtTest 的 stdout 会被吞**，脚本统一用 `-o <file>,txt` 把结果落盘再读，
  不要直接盯着控制台等输出。
- **exit code = 失败数**，0 = 全过。
- `build-tests\` 里是历次验收留下的测试日志证据，**不要清理**。
- 截至 2026-12-23 全量 24 类全绿，逐类 Totals 合计 376 项（含各类自动的
  initTestCase/cleanupTestCase 各 2 项）：Smoke 4 / MavlinkLink 24 /
  VehicleState 51 / VehicleRegistry 15 / MapQml 50 / FlightControl 30 /
  GuidedControl 14 / RcInput 8 / VisionLink 5 / MissionControl 30 /
  MissionFile 6 / ParameterControl 31 / CompassCalibration 10 / LinkManager 8 /
  TileDownloader 6 / ChartExporter 9 / RtspClient 9 / RtpSession 11 /
  RtpDepacketizer 12 / AvDecoder 7 / VideoController 12 / SrtReceiver 4 /
  VideoRecorder 9 / ReplayEngine 11。
  逐类数字以 `-o` 落盘文件的 Totals 行为准（exit code = 失败数）。

## 7. 分发给不用编译的人

`build-release\release\` 是**自包含目录**（含 Qt 运行时、MinGW 运行库、OpenSSL、QML 插件），
直接打成 zip 发给对方，解压双击 `PlanMap.exe` 即可，无需装 Qt。

- 前提：对方是 Windows x64、能联网（在线瓦片走 TLS）。
- 发出去的包直接可用：控制功能恒启用（无环境变量门禁，见第 4 节）。
- 对外发布前按第 2 节要求更换可信来源的 OpenSSL 并记录版本与 SHA256。
- 更新代码后重新 `build.ps1 -Deploy`，再重新打包。

## 8. 开发者注意事项（改代码前必读）

- **新增 QML 组件必须同步登记两处**：`qml\components\qmldir` 与 `qml.qrc`，
  否则运行时"目录导入找不到该类型"。
- **qmllint 不报未知类型错误**——QML 能否真正加载，裁决手段是真实窗口启动
  （存活 + stderr 无 QML 报错 = 成功）。
- **MAVLink 用 ardupilotmega 方言**（mavlinkchannel.h include
  `<ardupilotmega/mavlink.h>`），EKF_STATUS_REPORT 等消息只在此方言里。
- **vendored 头文件不要手改**，同步用 `tools\sync-mavlink-headers.ps1`。
  已知方言差异：vendored nav_controller_output 是旧字段序（nav_bearing、
  target_bearing、wp_dist 相邻，target_bearing 单位是 deg）；mission_current 的
  mission_mode 字面值 1 = In mission mode（头文件无 MISSION_MODE_AUTO 枚举）；
  vendored MISSION 系列 pack 函数均带扩展尾参 mission_type，统一传
  MAV_MISSION_TYPE_MISSION(0)。
- **控制类约定**：FlightControl / MissionControl 同构——控制门禁（enabled，运行时恒启用）、
  255-190 发送方、超时重发 2 秒×3 次、finish 文案风格。新增控制类沿用同一套结构。
- 测试先红后绿（TDD）；改数据层记得同步测试里的字面值（如 MISSION_MODE_AUTO→1）。

## 9. 常见问题速查

| 症状 | 原因 | 处理 |
|---|---|---|
| 双击 exe 没反应，退出码 0xC0000135 | 没跑 deploy.ps1，缺 Qt5Core.dll | `build.ps1 -Deploy` 或 `deploy.ps1` |
| 地图全白 | OpenSSL 缺失/过老，TLS 初始化失败 | 按第 2 节重新部署，看 stderr 是否有 `TLS initialization failed` |
| 控制按钮灰置（右栏底部控制行） | 链路未连接（控制按钮还受链路/心跳/位置等前置条件约束） | 看"起飞前检查"逐项原因，第 5 节核对数据源 |
| 收到数据但界面没车 | 端口不一致 / SITL `--out` 指错 IP / 双实例抢端口 | 第 4、5 节逐项核对，用 udp_probe.py 抓包验证 |
| 设置 MAVLINK_PEER 后收不到数据，诊断日志 rej 持续增长 | 锁定源与实际数据源不符（典型：SITL 对接用了 ip:port 精确形态，而 SITL 重启后源端口已变） | 第 5 节：对接 SITL/mavlink-routerd 用无端口的仅 IP 形态；用 udp_probe.py 核对实际来源 |
| 收不到任何数据 | mavlink-routerd 未启动 | 重跑 start_sim.sh；看 `/root/mavrouter.log` |
| 设置页选了串口但启动后没链路 | 串口恢复失败已自动回退 UDP（看 stderr 有 `[MAVLink] serial restore failed`） | 插好 USB 飞控后自动识别建链，或设置页手动重选；确认设备未被其它程序占用 |
| g++ 退出码 1 且零输出 | MinGW 运行库 DLL 不在 PATH | 确认用 build.ps1 构建，勿手动绕过 PATH 设置 |
| pwsh 跑 .ps1 报语法错误 | 用了 Windows PowerShell 5.1 | 装/用 pwsh 7 |
| 测试跑完控制台没输出 | stdout 被吞，正常现象 | 看 run-tests.ps1 落盘的结果文件 |
| 程序"闪退" | 多为旧实例退出 | 查事件日志 ID 1000，抓 stderr 日志定位 |

## 10. 目录结构

```
PlanMap/            应用源码（.pro 工程：QML 界面 + MAVLink 链路 + 任务/控制）
  src/link/         MAVLink 链路与 vendored 方言头文件
  src/core/         VehicleState / VehicleRegistry 等数据层
  src/control/      FlightControl / MissionControl 等控制类（门禁恒启用，在 main.cpp）
  src/mission/      任务文件 / 几何文件处理
  qml/              QML 界面（components/ 内含 qmldir 与 Theme 单例）
  tests/            QtTest 单元测试
  third_party/      vendored 依赖（含 OpenSSL DLL 占位说明）
tools/
  build.ps1         构建脚本
  deploy.ps1        运行时部署 + 启动自检
  run-tests.ps1     测试脚本
  start-planmap-sitl.bat   历史脚本（门禁已移除，等价于直接双击 exe）
  sync-mavlink-headers.ps1  MAVLink 头文件同步
  udp_probe.py      UDP/MAVLink 链路诊断
  sim/              VM 内 SITL 仿真脚本与验收证据
```
