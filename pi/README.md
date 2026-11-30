# pi/ — 树莓派真机伴飞端

树莓派上**实际运行**的视觉服务代码，与 `sim/vision_service.py`（Gazebo 仿真版）是两个不同实现，不要互相覆盖。

## 1. 两个 vision_service 的区别

| 项 | `pi/vision_service.py`（本目录） | `sim/vision_service.py` |
|---|---|---|
| 相机 | picamera2（CSI 真实相机） | Gazebo 下视相机（gz topic） |
| 图传 | 双路 UDP 组播：H.264 `225.0.0.22:7008` + 标注 MJPEG `225.0.0.23:7009` | ffmpeg 单路 MPEG-TS → `udp://<Windows网关>:5000` |
| 地面站接口 | HTTP `:8000`（`/stream` `/status` `/mode` `/health`） | TCP `:8765` 文本行（START/RETURN/ABORT/PHASE/DONE） |
| 控制方式 | 不直连飞控；地面站切模式 + 图像制导在别处 | 自带 MAVLink 控制（`udp:127.0.0.1:14560`） |
| 依赖 | picamera2 / libcamera（Pi OS 自带） | numpy / opencv / pymavlink + ffmpeg |

## 2. 首次部署（在 Pi 上执行一次）

```bash
# 1) 依赖（Pi OS 自带版本最稳，不要 pip 覆盖 picamera2）
sudo apt update
sudo apt install -y python3-picamera2 python3-opencv python3-numpy git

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
# 然后在 vision.service 的 [Service] 段加：
# EnvironmentFile=-/etc/default/vision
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
| 组播 `225.0.0.22:7008` | **不能**（PlanMap 只支持 `udp://@:端口` 本机收） | 不可直接用，须改单播或加转发 |

也就是说：只要最终要"在地面回放"，图传就不能停留在组播形态——这是选型的硬条件，不是偏好。
