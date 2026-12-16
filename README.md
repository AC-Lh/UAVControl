# PlanMap 无人机地面站

基于 Qt 5.12（QML）的地面站：高德地图航迹显示、任务规划与上传、MAVLink 遥测与飞行控制。
MAVLink 使用 ardupilotmega 方言（vendored 头文件，随仓库分发），默认监听 UDP 14550。

> 本文档面向所有拉取代码的人：环境搭建、构建部署、启动运行、连数据源、跑测试、分发，
> 以及每一步已知的坑。**请完整阅读对应章节再动手，多数"莫名其妙"都有前人踩过的记录。**

## 1. 环境要求

| 依赖 | 版本 | 默认路径 | 说明 |
|---|---|---|---|
| Qt | 5.12.12 mingw73_64 | `D:\Qt\5.12.12\mingw73_64` | 装在其他位置用 `PLANMAP_QT_ROOT` 或 `-QtRoot` 覆盖（见下） |
| MinGW | 7.3.0 64-bit | `D:\Qt\Tools\mingw730_64` | Qt 安装器 Tools 组件里勾选 |
| PowerShell | pwsh 7+ | — | 命令行 `pwsh` 可用即可 |
| OpenSSL | 1.1.1h 及以上 | `PlanMap\third_party\openssl\bin` | 见第 2 节 |

注意事项：

- **必须用 pwsh（PowerShell 7）运行所有 .ps1**。脚本是 UTF-8 无 BOM 编码，
  Windows 自带的 PowerShell 5.1 会按 GBK 解析，直接报"语法错误"——这不是脚本坏了。
- **工具链路径可配置**（不再需要改脚本）：优先级为 `-QtRoot`/`-MingwRoot` 参数 >
  `PLANMAP_QT_ROOT`/`PLANMAP_MINGW_ROOT` 环境变量 > `QTDIR` > 上表的默认路径。
  路径不符时脚本会报错并列出所有尝试过的来源（实现在 `tools\common.ps1`）。
  ```powershell
  $env:PLANMAP_QT_ROOT    = 'E:\Qt\5.12.12\mingw73_64'
  $env:PLANMAP_MINGW_ROOT = 'E:\Qt\Tools\mingw730_64'
  ```
- **MinGW 的 bin 必须在 PATH 最前**（脚本已自动处理，无需手动）。历史上缺失时的症状是：
  g++ 以"退出码 1 + 零输出"静默失败——cc1plus.exe 依赖同目录运行库 DLL，
  看起来像代码写错，实际是环境问题。
- `build-*` 目录（build-release、build-tests 等）被 .gitignore 排除，**仓库里没有现成 exe**，
  所有人拉取代码后必须自己构建（见第 3 节）。
- **依赖可选性有明文规则**：FFmpeg / OpenSSL / MAVLink / QtSerialPort 缺失时不再"悄悄降级"，
  构建会打印依赖状态表并落盘 `build-info.txt`；完整规则见
  [docs/build-baseline.md](docs/build-baseline.md)（B0 基线 / B1 门禁）。
- **新机器先跑环境预检**：`pwsh -NoProfile -File tools\check-env.ps1`（逐项 PASS/WARN/FAIL +
  修复建议，退出码 0 才算可用）。安装清单、环境变量与常见报错见
  [docs/env-setup.md](docs/env-setup.md)。

## 2. OpenSSL 准备

程序用 TLS 拉高德在线瓦片，OpenSSL 是硬依赖，windeployqt **不会**代拷。

- 需要两个 DLL：`libssl-1_1-x64.dll`、`libcrypto-1_1-x64.dll`。
- **版本必须 ≥ 1.1.1h**（早于 h 缺 CVE-2022-0778 等修复，正落在 TLS 攻击面上；
  1.1.1w 是 1.1.1 系列最终版）。deploy.ps1 会自动校验，版本不符直接拒绝部署。
- **不要用 1.0.2 的 libeay32/ssleay32**——Qt 5.12.12 不认。
- **两个 DLL 必须同版本配对**，混用属未定义行为；脚本会先整体校验再统一拷贝，
  避免留下"只换了一个"的半成品。
- 建议把可信来源的 DLL 放入 `PlanMap\third_party\openssl\bin\`（该目录有占位说明），
  `deploy.ps1` 会自动优先从这里取；也可显式指定来源：
  ```powershell
  pwsh -NoProfile -File tools\deploy.ps1 -OpenSslSource PlanMap\third_party\openssl\bin
  ```
  来源优先级：`-OpenSslSource` > `PLANMAP_OPENSSL_DIR` > 仓库内 `third_party\openssl\bin`
  > 开发期本机副本（会告警）。都没有时直接报错，不会静默跳过。
- **对外发布前必须换成可信来源的 DLL，并记录版本号 + SHA256**。
  开发期若从本机第三方应用里临时取用，仅限解封自用。

## 3. 构建与部署
### 3.1 一条命令（推荐）

```powershell
pwsh -NoProfile -File tools\build.ps1 -Deploy
```

依次执行：qmake + mingw32-make 编译 → windeployqt 部署 Qt 运行时与 QML 插件
→ 拷贝 OpenSSL → **启动自检**（自动拉起一次应用，断言 8 秒后进程仍存活、
`[SSL] supportsSsl = true`、无 `TLS initialization failed`）。
结束时窗口短暂闪出属正常，那是自检，不是程序自己启动了。

产物：`build-release\release\PlanMap.exe`。
构建结束会打印"依赖状态"表（FFmpeg / MAVLink / OpenSSL / QtSerialPort 各一行），
并落盘 `build-release\build-info.txt` —— 同一 commit 重建时比对这份文件即可确认功能集没有漂移。
细节与门禁口径（`-RequireFFmpeg`）见 [docs/build-baseline.md](docs/build-baseline.md)。

**查版本 / 发布前校验**（版本号唯一来源是 `PlanMap\planmap_version.h`，编译期嵌进 exe 的 VERSIONINFO）：

```powershell
pwsh -NoProfile -File tools\version.ps1            # 比对文件头与 exe 版本，并打印 SHA256
pwsh -NoProfile -File tools\version.ps1 -SourceOnly
# 也可以直接在资源管理器看 PlanMap.exe 属性 → 详细信息 → 文件版本
```

### 3.2 build.ps1 参数与陷阱

| 参数 | 作用 | 陷阱 |
|---|---|---|
| （无参数） | release 构建 | 构建完若没部署会提示缺 Qt5Core.dll，此时直接运行 exe 必失败 |
| `-Deploy` | 构建后自动跑 deploy.ps1 | 推荐，一步到位 |
| `-Config debug` | debug 构建 | 产物在 `build-release\debug\`，部署也要 `-Config debug`，两套目录互不相通 |
| `-Clean` | 只删构建产物（*.o / moc / exe / Makefile） | **保留已部署运行时**，可放心用 |
| `-Purge` | 整目录删除 `build-release\` | **会连部署一起删掉**，必须显式加 `-Force` 才执行；删后必须重新 deploy.ps1，否则程序无法启动 |
| `-Jobs N` | 并行编译数 | 默认取 CPU 核数 |
| `-QtRoot` / `-MingwRoot` | 覆盖工具链位置 | 也可用 `PLANMAP_QT_ROOT` / `PLANMAP_MINGW_ROOT` 环境变量 |
| `-RequireFFmpeg` | 门禁口径：FFmpeg 缺失即失败 | 用于 B1 门禁，避免"降级构建也算通过" |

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

## 4. 启动与控制门禁

- **直接双击 `PlanMap.exe`：飞行控制是关闭的**（安全门禁，默认设计）。
  遥测、地图、任务编辑正常，控制按钮灰置，日志打 `[Control] SITL controls enabled = 0`。
- **开启飞行控制**（SITL 场景专用）：运行 `tools\start-planmap-sitl.bat`，
  它内部设 `PLANMAP_SITL_CONTROLS=1` 后启动；或
  `setx PLANMAP_SITL_CONTROLS 1` 持久化（之后双击 exe 即带控制）。
  该变量只对设置了它的进程生效——批处理里 `setlocal` 不会污染全局。
- **同一时间只跑一个实例**。第二个实例绑定 UDP 14550 失败，日志会打
  `[MAVLink] UDP listener unavailable; telemetry disabled`，表现为界面正常但收不到任何车。
- **抓 GUI 程序日志**：Qt GUI 应用默认不写 stderr，排查时：
  ```powershell
  $env:QT_FORCE_STDERR_LOGGING = "1"
  Start-Process -FilePath build-release\release\PlanMap.exe -RedirectStandardError err.log
  ```
  另有 `QT_ASSUME_STDERR_HAS_CONSOLE=1`（deploy.ps1 自检用的就是它）。
- **"闪退"先别急着认定崩溃**：常见情况是旧实例退出、或控制门禁造成的困惑
  （没开门禁时控制区全灰，像"没起来"）。真崩溃查 Windows 事件日志
  （事件 ID 1000，来源 Application Error），本项目无已知崩溃记录。

## 5. 连接数据源

程序监听 **UDP 14550**（可用环境变量 `MAVLINK_PORT` 覆盖，取值 1–65535，非法值回落 14550）。

- **固定对端（可选，真机/复杂网络环境建议设置）**：环境变量 `MAVLINK_PEER`。
  - `MAVLINK_PEER=192.168.150.101:14550`（或 `[::1]:14550`、`主机名:端口`）：
    精确锁定——既预配置指令目标（免等待首包），又只接受该 ip:port 的入站数据报。
  - `MAVLINK_PEER=192.168.150.101`（无端口）或 `[::1]` 或纯主机名：
    仅按来源 IP 锁定，源端口不限（端口从首个合规数据报学习）。**SITL/mavproxy
    的 UDP 源端口是临时的（重启即变），对接它们请用此形态**，否则重启后
    数据会被全部拒收。
  - 锁定后，其它来源的数据报一律丢弃并计入 `rej` 计数（诊断日志可见）。
    这是防"同网段伪造心跳抢占指令目标"的唯一手段：不设置时程序按
    last-writer-wins 自动学习对端（SITL 对接便利，但信任同网段所有主机）。
  - 配置格式非法时告警并回落自动学习，不会导致程序无法启动。

- **SITL 仿真**：VM 内 ArduPilot SITL 侧加 `--out=udp:<宿主机IP>:14550`。
  宿主机 IP 按虚拟网络而定（VMware NAT 网卡通常是 VMnet8 的宿主侧地址）。
  仓库自带仿真脚本：`tools\sim\start_sim.sh`（统一启动 + 四项自检）、
  `stop_sim.sh`、`check_sim.sh`（链路一键诊断）、宿主侧部署用 `deploy-to-vm.ps1`。
- **mavproxy 转发的坑**：非交互式 SSH 下跑 mavproxy 必须带 `--daemon`（外加
  `nohup` 与 `< /dev/null`），否则 stdin 是管道、EOF 后立即退出——表现为
  SITL"起来了"却一个 MAVLink 都发不出、tlog 0 字节。
- **实际飞控**：数传对接到本机 UDP 14550。
- **防火墙**：Windows 防火墙实测无需额外放行规则（UDP 入站已验证可达）。
- 链路诊断工具：`tools\udp_probe.py`（限时抓包 + 消息类型统计 + 退出码判定）。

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
    0 无意义）。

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
  gap 推算）、抖动（RFC 3550 A.1）、解码帧率。注意"端到端延迟"无
  同步时钟不可测，界面给出的是估算口径（缓冲深度 + 抖动折算）。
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
  放 **FFmpeg 5.1 及以上** 的 MinGW 版共享库到 `PlanMap/third_party/ffmpeg/`
  （`include/` + `lib/` + `bin/`，基线 5.1，实测 9.1 可用），
  `.pro` 自动探测后定义 `HAVE_FFMPEG`；版本低于 5.1 会在 qmake 阶段直接报错
  （`avdecoder.cpp` 用了 5.1 才有的 `AVFrame::ch_layout`）。
  运行时需把 `bin/*.dll` 拷到 PlanMap.exe 旁（同 OpenSSL 的手动部署模式，二进制不入库）。

## 6. 测试

```powershell
# 全量
pwsh -NoProfile -File tools\run-tests.ps1 -Incremental

# 单个测试类
pwsh -NoProfile -File tools\run-tests.ps1 -Incremental -Class TestVehicleState

# 门禁口径：功能集必须完整（缺 FFmpeg 直接失败，而不是少跑 3 项还算全绿）
pwsh -NoProfile -File tools\run-tests.ps1 -RequireFFmpeg
```

- **用例总数随依赖变化**：FFmpeg 就位时全量 **232** 项（AvDecoder 6、SrtReceiver 4）；
  缺失时 **228** 项（AvDecoder 3、SrtReceiver 3）——差 4 项。
  每次构建的依赖快照在 `build-tests\build-info.txt`，与 Totals 对不上就是功能集漂移。
  （本组数字为 2026-12-15 在 Wine + 官方 Windows Qt 5.12.12/MinGW 7.3 下实测，见
  [docs/validation-report.md](docs/validation-report.md)。）

### 6.1 构建门禁（B1）

```powershell
# 一条命令跑完：qmllint → 构建 → 全量测试（三步各自独立，失败不互相跳过）
pwsh -NoProfile -File tools\gate.ps1

# 发布口径：功能集必须完整（缺 FFmpeg 直接失败）
pwsh -NoProfile -File tools\gate.ps1 -RequireFFmpeg

# 只验证"这一批构建改动"是否符合预期（静态守卫 + qrc 一致性 + 依赖矩阵 + 构建 + 测试）
pwsh -NoProfile -File tools\verify-b1.ps1 -SkipBuild -SkipTests
```

产物：`build-release\gate-summary.txt` 与 `gate-1-qmllint.log` / `gate-2-build.log` / `gate-3-tests.log`。
CI 见 `.github/workflows/build-gate.yml`（边界与限制见 [docs/build-baseline.md](docs/build-baseline.md) 第 8.3 节）。

- **本环境下 QtTest 的 stdout 会被吞**，脚本统一用 `-o <file>,txt` 把结果落盘再读，
  不要直接盯着控制台等输出。
- **exit code = 失败数**，0 = 全过。
- `build-tests\` 里是历次验收留下的测试日志证据，**不要清理**。
- 截至 2026-10-11 的历史基线：全量 15 类、Totals 合计 214 项（含各类自动的
  initTestCase/cleanupTestCase 各 2 项，实际用例 194）：Smoke 4 / MavlinkLink 16 /
  VehicleState 36 / VehicleRegistry 11 / MapQml 13 / FlightControl 24 /
  MissionControl 30 / ParameterControl 23 / TileDownloader 6 / ChartExporter 8 /
  RtspClient 9 / RtpSession 11 / RtpDepacketizer 11 / AvDecoder 6 / VideoController 6。
- **2026-12-15 实测（当前口径）**：全量 16 类、**232** 项全绿（新增 TestSrtReceiver；
  VehicleState 37 / VehicleRegistry 13 / MapQml 23 / RtpDepacketizer 12 / SrtReceiver 4）。
  缺 FFmpeg 时 228 项（AvDecoder 3、SrtReceiver 3）。逐类数字以 `-o` 落盘文件的 Totals 行为准
  （exit code = 失败数）；明细见 [docs/validation-report.md](docs/validation-report.md)。

## 7. 分发给不用编译的人

`build-release\release\` 是**自包含目录**（含 Qt 运行时、MinGW 运行库、OpenSSL、QML 插件），
直接打成 zip 发给对方，解压双击 `PlanMap.exe` 即可，无需装 Qt。

- 前提：对方是 Windows x64、能联网（在线瓦片走 TLS）。
- 发出去的包同样受控制门禁约束：默认控制关闭，需要控制就用同一个 bat 方式启动。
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
- **控制类约定**：FlightControl / MissionControl 同构——SITL 门禁、255-190 发送方、
  超时重发 2 秒×3 次、finish 文案风格。新增控制类沿用同一套结构。
- 测试先红后绿（TDD）；改数据层记得同步测试里的字面值（如 MISSION_MODE_AUTO→1）。

## 9. 常见问题速查

| 症状 | 原因 | 处理 |
|---|---|---|
| 双击 exe 没反应，退出码 0xC0000135 | 没跑 deploy.ps1，缺 Qt5Core.dll | `build.ps1 -Deploy` 或 `deploy.ps1` |
| 地图全白 | OpenSSL 缺失/过老，TLS 初始化失败 | 按第 2 节重新部署，看 stderr 是否有 `TLS initialization failed` |
| 控制页签灰置 | 控制门禁未开（默认如此） | 第 4 节，`PLANMAP_SITL_CONTROLS=1` |
| 收到数据但界面没车 | 端口不一致 / SITL `--out` 指错 IP / 双实例抢端口 | 第 4、5 节逐项核对，用 udp_probe.py 抓包验证 |
| 设置 MAVLINK_PEER 后收不到数据，诊断日志 rej 持续增长 | 锁定源与实际数据源不符（典型：SITL 对接用了 ip:port 精确形态，而 SITL 重启后源端口已变） | 第 5 节：对接 SITL/mavproxy 用无端口的仅 IP 形态；用 udp_probe.py 核对实际来源 |
| 收不到任何数据 | mavproxy 缺 `--daemon` 已退出 | 第 5 节，VM 侧重启脚本 |
| g++ 退出码 1 且零输出 | MinGW 运行库 DLL 不在 PATH | 确认用 build.ps1 构建，勿手动绕过 PATH 设置 |
| pwsh 跑 .ps1 报语法错误 | 用了 Windows PowerShell 5.1 | 装/用 pwsh 7 |
| 测试跑完控制台没输出 | stdout 被吞，正常现象 | 看 run-tests.ps1 落盘的结果文件 |
| 程序"闪退" | 多为旧实例退出或门禁困惑 | 查事件日志 ID 1000，抓 stderr 日志定位 |

## 10. 目录结构

```
PlanMap/            应用源码（.pro 工程：QML 界面 + MAVLink 链路 + 任务/控制）
  src/link/         MAVLink 链路与 vendored 方言头文件
  src/core/         VehicleState / VehicleRegistry 等数据层
  src/control/      FlightControl / MissionControl（控制门禁在 main.cpp）
  src/mission/      任务文件 / 几何文件处理
  qml/              QML 界面（components/ 内含 qmldir 与 Theme 单例）
  tests/            QtTest 单元测试
  third_party/      vendored 依赖（含 OpenSSL DLL 占位说明）
tools/
  build.ps1         构建脚本（依赖状态表 + build-info.txt）
  common.ps1        构建脚本共享工具（工具链解析 / 依赖报告解析）
  check-env.ps1     开发环境预检（PASS/WARN/FAIL + 修复建议）
  deploy.ps1        运行时部署 + 启动自检
  run-tests.ps1     测试脚本
  qmllint.ps1       QML 检查（B1 门禁第一环）
  gate.ps1          B1 门禁一条命令：qmllint → 构建 → 全量测试
  verify-b1.ps1     B1 改动自证脚本（静态守卫 + 依赖矩阵 + 构建/测试）
  version.ps1       版本查询/校验（版本头 ↔ exe VERSIONINFO，打印 SHA256）
  start-planmap-sitl.bat   带控制开关启动
  sync-mavlink-headers.ps1  MAVLink 头文件同步
  udp_probe.py      UDP/MAVLink 链路诊断
  sim/              VM 内 SITL 仿真脚本与验收证据
.github/workflows/
  build-gate.yml    CI 构建门禁（Windows runner + Qt 5.12.12）
docs/
  build-baseline.md 构建基线（B0）与构建门禁（B1）基础：环境、步骤、已知限制、验证方法
  env-setup.md      开发环境准备清单（版本/获取方式/环境变量/配置步骤/验证/常见报错）
```
