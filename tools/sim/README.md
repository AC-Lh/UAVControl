# 仿真环境（网络驱动器内）—— 部署与使用

本目录是**仿真脚本的唯一权威副本**，受版本控制。虚拟机上 `~/` 的同名文件是它的
部署产物；改动请改这里，再执行部署脚本，不要在虚拟机上直接编辑（否则又会变成
"仿真能力只活在某台 VM 的家目录里"）。

---

## 1. 这套东西在哪、怎么连

| 角色 | 实例 | 说明 |
|---|---|---|
| 地面站（开发机） | Windows `LAPTOP-O4KE623F`，项目 `D:\UAVControl` | Qt 5.12.12 / MinGW 7.3 64-bit 构建 `PlanMap` |
| 仿真机 | Ubuntu VM `192.168.150.101`，用户 `yxh` | VMware Workstation，虚拟机名"Ubuntu 64 位" |
| 网络驱动器 | `Z:` = `\\192.168.150.101\myshare` = VM 的 `/home/yxh` | Samba 共享，Windows 侧**只读式文件视图** |
| 遥测通道 | VM → `192.168.150.1:14550` UDP | `192.168.150.1` 是 Windows 的 VMware VMnet8 地址 |
| 视频通道 | VM → `192.168.150.1:5600` UDP | Gazebo 相机 GStreamer 推流 —— **Gazebo 已于 2026-09-30 卸载，该通道当前不可用** |

```
[VM 192.168.150.101 /home/yxh]                        [Windows 192.168.150.1]
  arducopter (SITL) ──tcp:5760──> mavproxy.py ──udp:14550──> PlanMap / QGC

已卸载的 Gazebo 分支（2026-09-30，视频通道 5600 随之停用）：
        └── JSON 9002 ── gz sim (Gazebo Harmonic 8.15)
                            └─ iris 云台相机 ──GStreamer──udp:5600──> 视频
```

**关键认识：仿真只能在 VM 的本地磁盘上执行。** Z: 只是文件视图——`arducopter` 是
Linux ELF，Windows 无法执行它；Samba 上也不适合编译。网络驱动器的作用是**让
Windows 能读到脚本、日志与仿真产物**，而不是承载计算。

---

## 2. 部署（在 Windows 上执行）

```powershell
cd D:\UAVControl\tools\sim
.\deploy-to-vm.ps1
```

脚本会：规范化行尾为 LF → `scp` 到 VM 的 `/home/yxh/` → `chmod +x` →
建立 `~/start_sitl.sh -> ~/start_sim.sh` 兼容软链。

> **默认不再备份旧脚本。** 2026-09-30 的迁移备份已完成，且原脚本仍留在 `~/` 下；
> 若做成"发现没有 `.bak-*` 就备份"，则清理掉备份后下一次部署又会重建它们，
> 等于把清理动作撤销（实际踩到过）。要在新机器上首次接管旧脚本，加 `-BackupLegacy`。

`scp` 是逐字节拷贝，**不会**修正行尾；所以部署脚本先在本地做 LF 规范化。若你手工
用记事本编辑过 `.sh`，务必重新部署，否则 VM 上会报 `bad interpreter: /bin/bash^M`。

---

## 3. 使用

在 VM 上（SSH 或虚拟机终端）：

```bash
~/start_sim.sh                          # 纯 SITL，北京 39.9042,116.4074,50,0
~/start_multi_sim.sh                    # 多实例：默认 3 架（多机编队仿真）
N=5 ~/start_multi_sim.sh                # 多实例：5 架（1..8）
~/check_sim.sh                          # 链路一键诊断
~/stop_sim.sh                           # 干净停止并确认端口释放（含多实例端口）

~/start_sim.sh gazebo                   # Gazebo 模式：已彻底移除，以退出码 3 明确报错
~/cleanup-artifacts.sh                  # 预览可清理的运行残留（默认 dry-run）
~/cleanup-artifacts.sh --all --yes      # 执行清理（日志 / 备份 / ~/.cache / 临时文件）
~/uninstall-gazebo.sh                   # 卸载 Gazebo（需 sudo；含 --purge-plugins/--purge-cache）
```

常用环境变量：

```bash
HOST_IP=192.168.150.1   # 转发目标（默认值）
VEHICLE=ArduCopter      # 机型（注意：当前只编译了 arducopter，换机型需先编译）
SITL_LOC=39.9042,116.4074,50,0
REBUILD=1               # 先执行 waf 编译（默认 --no-rebuild，秒级启动）
```

从 Windows 一条命令启动（无需登录交互式 shell）：

```powershell
ssh yxh@192.168.150.101 '~/start_sim.sh'                 # 纯 SITL
ssh yxh@192.168.150.101 '~/check_sim.sh'
ssh yxh@192.168.150.101 '~/stop_sim.sh'
```

### Windows 侧验证收包

```powershell
cd D:\UAVControl
python tools\udp_probe.py --seconds 20 --log tools\sim\logs\verify.log
```

`--seconds` 到点自动结束并按收包数量给出退出码（`0` = 收到 MAVLink）。

### 多实例（多机编队仿真，2026-10-16 新增）

`~/start_multi_sim.sh` 在同一台 VM 上并行跑 N 架**完全独立**的 SITL。每架机隔离
SYSID、端口、进程、工作目录与日志，互不干扰：

| 实例 | SYSID | SITL TCP | 遥测 UDP（→ 192.168.150.1） | 起始位置 |
|---|---|---|---|---|
| 0 | 1 | 5760 | 14550 | 基准点（SITL_LOC，实例 0 在原点） |
| 1 | 2 | 5770 | 14551 | 基准点沿方位角偏移 SPACING 米 |
| 2 | 3 | 5780 | 14552 | 基准点沿方位角偏移 2·SPACING 米 |

```
[VM 192.168.150.101]                                [Windows 192.168.150.1]
  arducopter -I0 SYSID=1 ─ tcp:5760 ─┐
  arducopter -I1 SYSID=2 ─ tcp:5770 ─┼─ 各自 mavproxy --daemon
  arducopter -I2 SYSID=3 ─ tcp:5780 ─┘      ├─ udp:14550 → PlanMap/QGC（实例 0）
                                            ├─ udp:14551 → （实例 1）
                                            └─ udp:14552 → （实例 2）
```

要点：

- **规则**：`SITL TCP = 5760 + 10*i`（`sim_vehicle.py -I i` 的固定规则）；
  `遥测 UDP = 14550 + i`；`MAV_SYSID = i + 1`（实例 0 仍是 1，与单机链路兼容）。
- **两种拓扑（`TOPO` 环境变量）**：
  - `split`（默认）：实例 i 的遥测发 `14550+i`，每架一条独立链路，适合单机窗口
    分别监控、`udp_probe` 逐架验证；
  - `shared`：三架 mavproxy 都发 `14550` 混流。MAVLink 按帧解析、按 SYSID 区分，
    **PlanMap 的机群模型（VehicleRegistry 按 sysid 建档）一个端口即可显示全部
    飞机**——机群只显示一架时用它。
    ⚠ shared 模式下 PlanMap 的指令回传目标仍是"最后学习到的对端"
    （MavlinkLink 单 peer），切换选中机后发指令不一定到达那一架——需要按
    sysid 路由指令时得改 PlanMap 的发送路径。
- **起始位置**：实例 0 用 `SITL_LOC`，其余沿 `BEARING`（默认正北）每 `SPACING`
  （默认 50 m）一架，脚本内按经纬度换算，避免多机叠在同一个 HOME 上。
- **每实例独立 cwd**（`~/logs/<ts>/inst<i>/`）：SITL 把 `eeprom.bin` 等运行时文件
  写在启动目录，共用会互相覆盖；`TMPDIR` 也按实例隔离，否则 N 个 arducopter
  争写同一个 `ArduCopter.log`（坑 4 的多实例版）。
- **绝不并发构建**：`REBUILD=1` 时脚本先串行执行一次 `waf copter` 再启动（坑 6）；
  默认 `--no-rebuild` 秒级启动。
- **验证**（Windows，D:\UAVControl 下）：

  ```powershell
  python tools\udp_probe.py --seconds 15 --port 14550   # 实例 0，sysid 应为 1
  python tools\udp_probe.py --seconds 15 --port 14551   # 实例 1，sysid 应为 2
  ```

- **日志**：`Z:\<时间戳>\inst<i>\console.log`（sim_vehicle+mavproxy）、
  `Z:\<时间戳>\inst<i>\tmp\ArduCopter.log`（车辆控制台）。
- `stop_sim.sh` 的 pkill 按模式全杀，多实例一次停干净；端口释放检查已覆盖
  5760..5830（8 实例）。`check_sim.sh` 第 1/3 节会显示实例数与各实例接入状态。

---

## 4. 四个必须保留的坑

这四条都踩过，其中前两条共同造成了 2026-09-30 那次"仿真看起来起来了、其实一个包
都没转发出去"的静默失败。

### 坑 1 —— mavproxy 必须带 `--daemon`

不带时 mavproxy 进入**交互式控制台**（日志里出现 `MAV>`）。在非交互式 SSH 下
stdin 是管道，EOF 后 mavproxy 立即退出：

```
SIM_VEHICLE: Run MavProxy
SIM_VEHICLE: "mavproxy.py" "--retries" "5" "--out" "127.0.0.1:14550" ... "--out" "udp:192.168.150.1:14550"
SIM_VEHICLE: MAVProxy exited
SIM_VEHICLE: Killing tasks
```

现场特征：`mav.tlog` / `mav.tlog.raw` 为 **0 字节**。

### 坑 2 —— 必须 `nohup ... > 日志 2>&1 < /dev/null &`

否则 mavproxy 拿到的是随 SSH 会话关闭的 stdin/stdout。

### 坑 3 —— 非交互式 SSH 的 `PATH` 不含 `~/.local/bin`

`~/.local/bin` 是 `.bashrc` 加的，而 `.bashrc` 只对交互式 shell 生效。`sim_vehicle.py`
需要调用 `mavproxy.py` 才能把 MAVLink 转发出去，缺了这句会**完全没有任何输出**。

### 坑 4 —— 车辆控制台默认落在 `/tmp`，共享里看不到

`Tools/autotest/run_in_terminal_window.sh` 在无 X（非交互式 SSH 没有 `DISPLAY`）时走：

```bash
filename="${TMPDIR:-/tmp}/$name.log"
```

即 `/tmp/ArduCopter.log`——**不在 Samba 共享内**，Windows 侧永远看不到，只能 SSH 进
VM 猜。`start_sim.sh` 把 `TMPDIR` 指到 `~/logs/<时间戳>/tmp/` 后，车辆控制台就落在
共享里了。

---

## 5. 日志与产物在哪

每次启动建立独立目录，Windows 侧直接打开 `Z:\<时间戳>\`：

| 路径（VM） | Z: 路径 | 内容 |
|---|---|---|
| `~/logs/<ts>/console.log` | `Z:\<ts>\console.log` | `sim_vehicle.py` + `mavproxy` 输出 |
| `~/logs/<ts>/tmp/ArduCopter.log` | `Z:\<ts>\tmp\ArduCopter.log` | **车辆自身控制台**（原先丢在 `/tmp`） |
| `~/logs/<ts>/gz-sim.log` | `Z:\<ts>\gz-sim.log` | Gazebo server 输出（gazebo 模式） |
| `~/logs/last-run.txt` | `Z:\logs\last-run.txt` | 最近一次运行的日志入口清单 |
| `~/ardupilot/logs/0000000N.BIN` | `Z:\ardupilot\logs\` | 飞控 dataflash 日志（每次飞行新增） |
| `~/ardupilot/mav.parm` | `Z:\ardupilot\mav.parm` | 从飞控下载的参数表 |
| `~/ardupilot/terrain/*.DAT` | `Z:\ardupilot\terrain\` | 地形数据 |

---

## 6. 已知缺陷与注意事项

- **只编译了 `bin/arducopter`。** `VEHICLE=ArduPlane` 之类会失败，需先
  `cd ~/ardupilot && ./waf configure --board sitl && ./waf plane`（编译约需数分钟）。
- **Gazebo 已彻底移除**（2026-09-30，两步完成）：
  1. 移除 121 个 `gz-*`/`libgz-*`/`sdformat`/`python3-gz-*` 包与 OSRF apt 源、keyring
     （`df` 实测释放 156 MB），由 `~/uninstall-gazebo.sh` 执行；
  2. 按后续决定，再用 `uninstall-gazebo.sh --purge-plugins --purge-cache` 删除
     `/usr/local/{lib,share}/ardupilot_gazebo` 插件与模型、`~/.gz`、`~/.sdformat`
     （又释放 204 MB）。

  因此 **`gazebo` 模式与视频通道 5600 不可用**，`~/start_sim.sh gazebo` 会以退出码 3
  明确报错而不是抛出一堆看不懂的错。**纯 SITL 遥测链路不受影响（清理前后均已实测复验）。**
  - ⚠ **Gazebo 仿现在无法恢复**：`~/ardupilot_gazebo` 源码目录早已不存在，VM 也访问不到
    github，插件源码无从获取。若要重建，需要先设法拿到 `ardupilot_gazebo` 源码并让
    github 可达；Gazebo 本体本身可从 OSRF 源重装（`sudo apt install gz-harmonic`）。
  - 原始安装记录 `~/gz-install.log` 已按清理决定一并删除（其中含明文密码）。
- **apt 里还留着 164 个"孤儿"依赖，约 471 MB**（Qt5/gdal/ogre/bullet/protobuf/ruby 等，
  是随 Gazebo 一起装进来的；其中 44 个是 Qt5/QML 运行库）。这一步**未执行**。
  要清理可跑 `sudo apt-get autoremove --purge`（会先列出清单）；
  但**若日后打算在这台 VM 上跑 Qt 程序，建议保留**。
- **地形瓦片**：`~/ardupilot/terrain/` 下的 `.DAT` 由 MAVProxy 的 terrain 模块按需下载。
  被中断的下载会留下 **0 字节文件**（如 `N39E116.DAT`，2026-09-30 19:34 那次失败运行
  的残留）。`check_sim.sh` 会检出，删除即可让飞控重新拉取。
  需要离线预置时可用 `https://terrain.ardupilot.org/continentsdat3/Eurasia.zip`（北京属欧亚区）。
- **`~/.mavproxy` 在共享内**，不要在 Windows 侧对它做删除/改名，它属于 VM 上的运行时状态
  （`~/.gz` 与 `~/.sdformat` 已随 Gazebo 清理一并删除）。
- **`~/.cache` 是 GNOME 桌面会话缓存**（不是 pip 缓存）：含 `gnome-initial-setup`、
  `mesa_shader_cache`、`fontconfig`、`ibus`、`evolution` 等。可安全删除且会自动重建，
  但**删除后首次登录可能出现一次 GNOME 初始设置向导**。注意：只要有桌面会话在跑，
  `rm -rf ~/.cache` 之后目录会被立刻重建（清理效果是清空内容，不是移除目录）。
- **不要从 Windows 侧对 `Z:\ardupilot` 执行 git 操作**，`.git` 在共享内，Samba 与 ext4
  的权限/行尾语义不同，容易污染工作区。Git 操作请在 VM 上做。
- **两种模式的车辆控制台落点不同**（2026-09-30 实测；`gazebo` 行现为历史记录，
  但**若日后恢复 Gazebo 仿真，这个差异会重新出现**）：

  | 模式 | RiTW 的选择 | 车辆控制台去向 | 预启动输出是否在共享内 |
  |---|---|---|---|
  | `sitl` | 无 `DISPLAY` → 回退写文件 | `~/logs/<ts>/tmp/ArduCopter.log` | ✅ 是 |
  | `gazebo` | `DISPLAY=:0` → 开 `xterm` | VM 桌面上的 xterm 窗口 | ❌ 否 |

  Gazebo 模式会设 `DISPLAY=:0`，因为无头渲染相机仍需要显示环境 —— 这是 9/19 验证过
  的可用配置，不要轻易去掉。好在**车辆的主要消息（`AP:` 开头的 STATUSTEXT）会经
  mavproxy 镜像进 `console.log`**，所以 Gazebo 模式下依旧能从共享里看到飞控状态，
  缺的只是 mavproxy 接入之前的那几行启动输出。
  若确实要把它也写进文件，可试 `DISPLAY= ~/start_sim.sh gazebo`（未经充分验证，
  有导致相机渲染失败的风险）。

---

## 7. 已验证记录

| 日期 | 项目 | 结果 |
|---|---|---|
| 2026-09-30 | `sitl` 链路 | **通过**。20 秒收到 2194 个数据报，全部 MAVLink v2（109.5 包/秒），源 `192.168.150.101:44912`，sysid=1；`HEARTBEAT`/`ATTITUDE`/`GLOBAL_POSITION_INT`/`VFR_HUD` 均在链路上。详见 `logs/verify.log`。 |
| 2026-09-30 | `gazebo` 冒烟 | **通过**。9002、5760 就绪，四项自检通过，相机推流在第 2 次尝试确认开启；随后按要求停止。 |
| 2026-09-30 | Windows 防火墙 | 无需放行规则：探针直接收到数据报，说明入站 UDP 未被拦截。 |
| 2026-09-30 | **卸载 Gazebo** | 121 个包已 purge、OSRF 源已移除、释放 156 MB。脚本二次执行幂等（无包可删、无源文件可移）。 |
| 2026-09-30 | **清理残留文件** | 按决定删除插件与模型（110 MB）、`~/.gz`+`~/.sdformat`（96 MB）、历史日志（23 项）、脚本备份、`~/.cache`（102 MB）。Gazebo 仿现不可恢复。 |
| 2026-09-30 | `sitl` 清理后复测 | **通过**。15 秒收到 385 个 MAVLink v2 包（25.5 包/秒），`HEARTBEAT`/`ATTITUDE`/`GLOBAL_POSITION_INT`/`VFR_HUD` 齐全 → 清理未影响遥测链路。 |
| 2026-09-30 | 保留项核对 | `~/ardupilot/**`（4 个 BIN 飞行日志、`mav.parm`、3 个地形 `.DAT`、build）、`~/*.sh`、`~/sim-README.md`、`~/.mavproxy` 均未被触碰。 |
| 2026-09-30 | `deploy-to-vm.ps1` 修正 | 旧脚本备份改为**默认跳过**（`-BackupLegacy` 才执行），修掉"清理掉 `.bak-*` 后下次部署又重建、等于撤销清理"的循环。 |
| 2026-09-30 | `check_sim.sh` 修正 | 进程检测改为"排除本诊断自身及父进程链"+ 对 arducopter 用 `pgrep -x` 精确匹配，修掉 **`pgrep -f` 命令行子串假阳性**（实测：外层命令含 `arducopter`/`gz sim` 字样时曾误报"在跑"）；Gazebo 已卸载后不再对 9002 报红。已用对抗性命令复测。 |
| 2026-09-30 | `sitl` 卸载后复测 | **通过**。15 秒收到 409 个 MAVLink v2 包，`HEARTBEAT`/`ATTITUDE`/`GLOBAL_POSITION_INT`/`VFR_HUD` 齐全 → 卸载未影响遥测链路。`gazebo` 模式以退出码 3 明确报错。 |
| 2026-10-16 | **多实例 `start_multi_sim.sh`（N=3）** | **通过**。3 架并行：tcp 5760/5770/5780 全部 LISTEN + ESTABLISHED；Windows 探针 14550/14551/14552 各收 1638~2184 包（约 108 pkt/s），**sysid 分别为 1/2/3**、源端口相互独立；HOME 沿正北每 50 m 一架（39.9042 / 39.90465 / 39.90510）；每实例独立 cwd 与 TMPDIR；`stop_sim.sh` 一次全停、5760..5830 端口全部释放。 |

---

## 8. 排障顺序

1. `~/check_sim.sh` —— 一条命令看完整条链路，含四个坑的自动结论。
2. `~/logs/last-run.txt` —— 定位最近一次运行的日志。
3. 若"仿真正常但 PlanMap 收不到"：先跑 `tools\udp_probe.py`。
   - 探针能收到 → 链路通，问题在 PlanMap（M3 的 MAVLink 接收尚未实现）。
   - 探针收不到 → 检查 `check_sim.sh` 第 2 节（`--daemon` / 转发目标）。
4. Windows 防火墙：探针收到包即说明未被拦截，无需额外放行规则。
