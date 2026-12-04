# pi/ — 树莓派真机伴飞端

树莓派上**实际运行**的视觉服务代码，与 `sim/vision_service.py`（Gazebo 仿真版）是两个不同实现，不要互相覆盖。

## 1. 两个 vision_service 的区别

| 项 | `pi/vision_service.py`（本目录） | `sim/vision_service.py` |
|---|---|---|
| 相机 | picamera2（CSI 真实相机） | Gazebo 下视相机（gz topic） |
| 图传 | 双路 UDP 组播：H.264 `225.0.0.22:7008` + 标注 MJPEG `225.0.0.23:7009` | ffmpeg 单路 MPEG-TS → `udp://<Windows网关>:5000` |
| 地面站接口 | HTTP `:8000`（`/stream` `/status` `/mode` `/profile` `/watch` `/health`） | TCP `:8765` 文本行（START/RETURN/ABORT/PHASE/DONE） |
| 控制方式 | 不直连飞控；地面站切模式 + 图像制导在别处 | 自带 MAVLink 控制（`udp:127.0.0.1:14560`） |
| 依赖 | picamera2 / libcamera（Pi OS 自带） | numpy / opencv / pymavlink + ffmpeg |

## 2. 首次部署（在 Pi 上执行一次）

```bash
# 1) 依赖（Pi OS 自带版本最稳，不要 pip 覆盖 picamera2）
sudo apt update
sudo apt install -y python3-picamera2 python3-opencv python3-numpy git
#    8765 控制通道需要 pymavlink（缺它不影响检测/推流，但任务指令无回执）：
sudo apt install -y python3-pymavlink || pip3 install "pymavlink>=2.4,<3"

# 2) 拉仓库（与 WSL 同一份代码）
git clone https://gitee.com/lhiyxh/uavcontrol.git /home/zf/uavcontrol

# 3) 安装服务单元
sudo cp /home/zf/uavcontrol/pi/vision.service /etc/systemd/system/vision.service
sudo systemctl daemon-reload
sudo systemctl enable --now vision.service

# 4) 健康检查
curl -s http://127.0.0.1:8000/health
curl -s http://127.0.0.1:8000/status
```

需要可选环境变量时：

```bash
sudo cp /home/zf/uavcontrol/pi/env.example /etc/default/vision
# vision.service 已内置 EnvironmentFile=-/etc/default/vision，无需再改单元
```

## 3. 日常同步（WSL 开发 → Pi）

### 方式 A（推荐，有版本记录）

```bash
# WSL / Windows：先推到远端
git push UAVControl feature/single-uav

# Pi：
cd /home/zf/uavcontrol && git pull && sudo systemctl restart vision.service
```

### 方式 B（热更，未提交的改动用这条）

WSL 里：

```bash
cd /mnt/d/UAVControl
PI_HOST=192.168.1.20 PI_USER=zf bash tools/pi-deploy.sh
```

做的事：`ssh` 连通性检查 → `rsync -az --delete pi/` → `systemctl restart` → `curl /health`。

可选一次性运维（需 sudo）：`--install-defaults` 在 `/etc/default/vision` 不存在时按 `pi/env.example` 生成（已存在则保留现场标定）；`--install-logrotate` 安装 `tools/logrotate-vision.conf` 并 dry-run 校验。

> rsync 会覆盖 Pi 上 `pi/` 目录，**只用于验证未提交改动**；验证完在 Pi 上 `git checkout -- pi/` 复位，否则下次 `git pull` 会冲突。

### 方式 C（Windows 一键）

```powershell
pwsh -NoProfile -File D:\UAVControl\tools\pi-deploy.ps1
```

## 4. 服务管理

| 操作 | 命令 |
|---|---|
| 状态 | `systemctl status vision.service` |
| 重启 | `sudo systemctl restart vision.service` |
| 日志 | `tail -f /home/zf/uavcontrol/logs/vision_service.log` |
| 停止 | `sudo systemctl stop vision.service` |
| 开机自启 | `sudo systemctl enable vision.service` |

## 5. 常见故障

| 现象 | 首查 | 处理 |
|---|---|---|
| 服务起不来 | `journalctl -u vision.service -n 50` | 多为 picamera2 未装或相机被别的进程占用 |
| `/health` 不通 | `ss -lntp \| grep 8000` | 端口被占 / 服务没起 |
| 画面卡住但进程在 | `/status` 的 `fps` / 帧龄 | 相机看门狗会重建；持续异常重启服务 |
| 地面站收不到两路流 | `ip -brief addr` 看 `UAV_IFACE` | 网卡名不是 `eth0` 时改 `env` |
| 组播不通 | `ip maddr show` | 交换机/网卡需允许组播；跨网段要 IGMP |

## 6. 录像与回放策略（2026-11-30 决策：只放地面）

**唯一录制点 = PlanMap 地面站**，Pi 侧不录像、不落盘：

- `vision_service.py` 是纯实时转发器（`start_recording` 是 picamera2 编码会话，不是写文件），组播发完即弃；
- `mediamtx` 的 `record` 保持关闭（Pi 上不生成录像文件，避免写 SD 卡）；
- 地面站侧用 `VideoRecorder`：文件 `rec_<时间戳>.ts`，设置页「视频回放」可看列表、删除、配额（`videoRecordBudgetMb`，64~32768 MB），支持播放/seek。

**由此产生的硬约束**：地面站必须能直接收到实时流，否则录像必然断档。

| 图传方案 | PlanMap 能否直收 | 结论 |
|---|---|---|
| `rtsp://<Pi>:8850/stream` | 能（tcp/udp 可选） | 可用 |
| `srt://<Pi>:8890/stream` | 能（抗丢包） | 可用，无线优先 |
| 单播 `udp://<地面站IP>:端口` | 能（需推流目标改成地面站 IP） | 可用，需改 vision_service 发送目标 |
| 组播 `225.0.0.22:7008` | 能（地址填 `udp://@225.0.0.22:7008?localaddr=<地面站IP>`） | PlanMap 直收组播需显式绑定电台网卡，否则 Windows 可能选错网卡 |

也就是说：只要最终要"在地面回放"，图传就不能停留在组播形态——这是选型的硬条件，不是偏好。

## 7. 部署参数与日志轮转（2026-12-03）

运行参数统一走 `/etc/default/vision`（模板见 `pi/env.example`），systemd drop-in 已配置 `EnvironmentFile=-/etc/default/vision`；改完执行 `sudo systemctl restart vision.service`。

| 参数 | 默认 | 说明 |
|---|---|---|
| `UAV_DETECT_HZ_IDLE` | 20 | 无 tag 时检测上限（红线：不低于 20 Hz） |
| `UAV_DETECT_HZ_TAG` | 30 | 有 tag 时检测上限 |
| `UAV_DETECT_HZ` | 未设 | 设了就固定该档（兼容旧配置/回滚，覆盖上面两档） |
| `UAV_THERMAL_LIMIT_C` | 75 | SoC 超过该温度降一档（回落 5 °C 恢复，末端禁止降档） |
| `UAV_JPEG_FPS` | 15 | 标注/JPEG 上限帧率 |
| `UAV_JPEG_QUALITY` | 70 | 标注 JPEG 质量（1–100，越低带宽越小） |
| `UAV_OBSERVE_JPEG_FPS` | 5 | observe 档标注上限帧率 |
| `UAV_B_ON_DEMAND` | 0 | 1=仅 `/watch` 2 s 内或 `/stream` 在连时发路B；0=保持现状 |
| `UAV_A_BITRATE` / `UAV_A_FPS` | 1000000 / 25 | 路 A 码率与 SPS 标称帧率（iperiod=0.3×fps） |
| `UAV_B_FPS` | 15 | 路 B 标注 MJPEG 发送帧率 |
| `UAV_TAG_SIZE` / `UAV_TAG_ID` | 0.18925 / -1 | 单码尺寸与 ID 白名单（-1=任意） |
| `UAV_TAG_BIG_SIZE` / `UAV_TAG_SMALL_SIZE` | 未设 | 同时设置才启用双尺度 |
| `UAV_MAV_CONN` | udp:127.0.0.1:14560 | mavlink-router 本机出口 |
| `UAV_TIME_PORT` | 8770 | 精确延迟时钟同步（0=禁用） |
| `UAV_RESTART_GUARD` | 1 | 空中重启保护：任务期写 `logs/armed`，服务见到该文件拒绝启动 |
| `UAV_ARMED_FILE` | /home/zf/uavcontrol/logs/armed | armed 标记路径 |
| `UAV_RC_TAKEOVER` | 1 | 任务中 RC 杆量偏转判定人工接管（暂停视觉控制） |
| `UAV_CTRL_ALLOW` | 空 | 8765/8000 来源白名单（逗号分隔 IP/CIDR；空=不限制，回环始终允许） |
| `UAV_CTRL_TOKEN` | 空 | 8765/8000 共享 token（空=不鉴权） |

**日志轮转**：`vision_service.log` 由服务以 append 持有，必须用 `copytruncate`。仓库已提供 `tools/logrotate-vision.conf`：

```bash
sudo cp tools/logrotate-vision.conf /etc/logrotate.d/vision
sudo logrotate -d /etc/logrotate.d/vision   # dry-run
```

## 8. 资源档与健壮性（2026-12-03）

### 8.1 端点

| 端点 | 说明 |
|---|---|
| `GET /mode?value=vision\|observe` | 旧接口，保留兼容（内部同步 `profile`） |
| `GET\|POST /profile?value=task\|observe\|vision` | 资源档：`task`→识别模式（任务期），`observe`→待机，`vision`→识别。PlanMap 任务开始切 `task`、`DONE` 切 `observe` |
| `GET /watch` | 观众心跳：地面选中 B 预设时周期上报（≤2 s 一次）；只更新时间戳，开销可忽略 |
| `GET /status` | 新增 `profile` / `detect_hz_cfg` / `temp_c` / `b_on_demand` 字段 |

全部新增环境变量都有默认值，**默认行为与改动前一致**（唯一变化是检测档默认 20/30 Hz，末端禁止降档）。

### 8.2 路B 按需暂停（PERF-02）

`UAV_B_ON_DEMAND=1` 时，`stream_b_worker` 只在"最近 2 s 有 `/watch`"或"`/stream` 有客户端"时发包，否则暂停（日志打 `[streamB] 按需门控: 暂停发送`）。

- 默认 `0`：与现状一致，无人观看也持续发路B。
- `/watch` 只是 PlanMap 的心跳，**第三方 RTSP 观众不经过它**，因此默认不开启，避免误停导致黑屏。

### 8.3 动态检测档 + 温度自适应（PERF-03）

- 无 tag → `UAV_DETECT_HZ_IDLE`（20 Hz）；最近 1 s 内有 tag → `UAV_DETECT_HZ_TAG`（30 Hz）。
- `/sys/class/thermal/thermal_zone0/temp` > `UAV_THERMAL_LIMIT_C`（75 °C）时降一档，回落 5 °C 恢复；有任务期 MAVLink 链路时发 `STATUSTEXT VLS:THERMAL`。
- **末端禁止降档**：Mission 阶段为 `DESCEND/DESCEND_BLIND/CORRECT/TERMINAL/LAND`，或 `STATE["alt"]` 在 (0, 5) m 内（任务收尾 DONE 后不再按 alt 判定）时不降档。
- 红线：结果不低于 20 Hz；`FPS_LOCK`、末端分辨率不动。设了 `UAV_DETECT_HZ` 则固定该档（回滚用）。

### 8.4 空中重启保护（ARCH-03）

- `vision.service` 改 `Restart=on-failure`（正常 stop 不拉起），并加启动前检查。
- Mission `START` 写 `logs/armed`，`DONE/ABORT/异常` 必清；任务期崩溃/断电后该文件仍在 → 服务拒绝自动启动并写日志。
- 处理：确认飞机落地后 `rm /home/zf/uavcontrol/logs/armed` 再 `systemctl start`；临时关闭保护设 `UAV_RESTART_GUARD=0`。
- 改了 unit 必须重新安装并重载：`sudo cp pi/vision.service /etc/systemd/system/ && sudo systemctl daemon-reload && sudo systemctl restart vision.service`。

### 8.5 发送线程重试（ARCH-04）

`stream_a_worker` / `stream_b_worker` 外层 5 s 重试：`iface_ip` 失败或 `sendto` 抛 `OSError` 时重建 socket，线程不退出（网卡/IP 变化后自动恢复）。

### 8.6 编码器重试与降级（ARCH-05）

H264 编码器启动失败后每 30 s 重试；连续 3 次失败降级为"只发路B"并打日志；相机重建时重试计数清零，重新尝试路A。

### 8.7 控制通道鉴权（ARCH-06）

- `UAV_CTRL_ALLOW`：8765 与 8000 共用的来源白名单（IP 或 CIDR，逗号分隔）。空 = 不限制（默认，PlanMap 无需改动）；127.0.0.1 始终允许。
- `UAV_CTRL_TOKEN`：设置后 8765 首行必须 `AUTH <token>`，8000 需带 `X-Auth-Token: <token>` 或 `Authorization: Bearer <token>`（`/health` 免 token）。
- 两者都默认关闭，不破坏现有 PlanMap 连接；开启前先确认地面站已支持。

### 8.8 任务中 RC 接管检测（ARCH-07）

`UAV_RC_TAKEOVER=1`（默认）时，Mission 以任务开始时的 `RC_CHANNELS` 为基线，任一杆量偏转 > 400 µs 持续 0.5 s 判定人工接管：广播 `RC_TAKEOVER ...`、阶段置 `HOLD`、发零速度兜底后结束制导（不切 LAND，飞机保持 GUIDED 悬停等人工）。手动接管时不再与视觉指令对抗；恢复任务需重新下发 `START/RETURN`。

### 8.9 时间源与日志时基（ARCH-08）

- 日志行格式：`[HH:MM:SS m=<monotonic>] msg`——墙钟用于跨端对时，`m=` 用于进程内事件顺序；图传延迟链路（ClockSync + JPEG `PLMAP_TS`）仍只用 monotonic，不受墙钟跳变影响。
- 时间源：有网用 NTP，无网回退 GPS。脚本：

```bash
bash tools/pi-time-sync.sh                # 只读检查（timedatectl / chronyc）
sudo bash tools/pi-time-sync.sh --apply-ntp    # chrony + NTP（默认 ntp.aliyun.com 等）
sudo bash tools/pi-time-sync.sh --apply-gps    # chrony + gpsd SHM 0（无网现场）
```

两个模式只在 `/etc/chrony/conf.d/` 写独立 drop-in，不改系统 chrony.conf；后执行的模式会删掉另一个 drop-in。

### 8.10 视觉位姿门禁（S-1）

默认全部关闭，台架验证后逐项开启：

| 变量 | 默认 | 建议 | 作用 |
|---|---|---|---|
| `UAV_REPROJ_MAX` | 0 | 1.0 | 4 角点重投影 RMSE 超过该值（px）丢弃 |
| `UAV_TAG_CONFIRM` | 1 | 3 | 连续 N 帧同 ID 才发布位姿 |
| `UAV_POSE_JUMP_M` | 0.3 | 0.3 | 单帧平移跳变上限（m） |
| `UAV_POSE_JUMP_DEG` | 20 | 20 | 单帧航向跳变上限（度） |

`/status` 新增 `reproj_px`、`gate_rejects`、`tag_used`；`gate_rejects` 持续快速增长说明阈值过严或标定有偏，先查重投影与标定，不要直接关掉门禁。

### 8.11 真机控制通道强制鉴权（S-2）

`UAV_REQUIRE_AUTH=1` 时，若 `UAV_CTRL_ALLOW` 与 `UAV_CTRL_TOKEN` 都为空，`vision_service` 不启动 8765 控制监听（图传/HTTP 仍工作），日志会打印拒绝原因。

推荐现场配置：

```bash
UAV_REQUIRE_AUTH=1
UAV_CTRL_ALLOW=192.168.1.0/24
# 或
# UAV_CTRL_TOKEN=<随机长串>
```

改完 `sudo systemctl restart vision.service`。如果误配把 PlanMap 锁在外面，在本机改 `/etc/default/vision` 后重启即可；本机 `127.0.0.1` 始终允许。
