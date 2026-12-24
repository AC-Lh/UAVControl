# HWM 生产部署手册

## 1. 架构与端口

| 组件 | 技术栈 | 默认端口/方向 | 说明 |
|---|---|---|---|
| hwm-server | Go 1.24+ | 18443/TCP 入站（或经 Nginx 443） | REST API + Agent 接入，唯一事实源 |
| PostgreSQL | 16.x | 5432（仅服务端访问） | 持久化数据与审计链 |
| hwm-agent | Go 1.24+ | 出站访问服务端 18443/443 | Windows / Linux / 树莓派，无需入站端口 |
| hwm-console | Qt 6.8.3 | 出站访问服务端 | Windows 桌面管理端 |

## 2. 前置条件

- PostgreSQL 16，创建独立数据库与账号（最小权限）：
  ```sql
  CREATE USER hwm WITH PASSWORD '强口令';
  CREATE DATABASE hwm OWNER hwm;
  ```
- 服务端主机：2C4G 起步（≤200 节点）；磁盘按日志/指标保留规划。
- 时间同步（NTP/chrony），确保日志与审计时间一致。
- 如使用 HTTPS：准备服务端证书，或使用 Nginx 反向代理。

## 3. 构建

```powershell
# Windows：Go 服务端/Agent + Qt 6.8 管理端 + 控制台打包
pwsh -NoProfile -File hwm\prod\scripts\build.ps1 -PackageConsole

# Linux 交叉编译（在任意安装 Go 的机器上）
cd hwm/prod
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-server-linux-amd64 ./cmd/hwm-server
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o bin/hwm-agent-linux-arm64 ./cmd/hwm-agent
CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -trimpath -ldflags "-s -w" -o bin/hwm-agent-linux-armv7 ./cmd/hwm-agent
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-downlink-linux-amd64 ./cmd/hwm-downlink
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o bin/hwm-downlink-linux-arm64 ./cmd/hwm-downlink
```

产物：
- `bin/hwm-server.exe` / `bin/hwm-server-linux-amd64`
- `bin/hwm-agent.exe` / `bin/hwm-agent-linux-*`
- `bin/hwm-downlink.exe` / `bin/hwm-downlink-linux-*`（工作机下行视频/数据通道控制工具）
- `console/build/hwm-console.exe`（Qt 6.8.3）
- `dist/hwm-console-windows-x64.zip`（windeployqt 打包）

## 4. 服务端部署

### 4.1 Docker Compose（推荐）

```bash
cd hwm/prod/deploy
cp ../.env.example ../.env
# 修改 HWM_DB_PASSWORD / HWM_ADMIN_PASSWORD / HWM_TLS_CERT / HWM_TLS_KEY 等
docker compose --env-file ../.env up -d --build
curl http://127.0.0.1:18443/healthz
```

### 4.2 Linux systemd

```bash
sudo ./deploy/install-server.sh --bin ./bin/hwm-server-linux-amd64 \
  --db-url "postgres://hwm:强口令@127.0.0.1:5432/hwm?sslmode=require"
sudo editor /etc/hwm/hwm-server.env   # 修改初始账号口令
sudo systemctl restart hwm-server
```

### 4.3 Windows 计划任务

```powershell
# 管理员 PowerShell
.\deploy\install-server.ps1 -DatabaseUrl "postgres://hwm:强口令@127.0.0.1:5432/hwm?sslmode=require"
```

脚本会复制二进制到 `C:\HWM`、写入受 ACL 保护的环境文件并注册开机任务 `HWM Server`。

### 4.4 TLS / HTTPS

方式一：服务端直接 TLS

```bash
./deploy/gen-certs.sh hwm.example.com "DNS:hwm.example.com,IP:10.0.0.10"
# 将 certs/server.crt、server.key 放到服务端，设置：
HWM_TLS_CERT=/etc/hwm/certs/server.crt
HWM_TLS_KEY=/etc/hwm/certs/server.key
```

方式二：Nginx 终止 TLS（推荐，便于统一证书管理）：

```nginx
include /opt/hwm/deploy/nginx-hwm.conf;
```

此时服务端可只监听 `127.0.0.1:18443`，防火墙只放行 443。经 Nginx 反代时需设置 `HWM_TRUSTED_PROXIES=127.0.0.1`（逗号分隔 IP/CIDR），服务端才会按 `X-Forwarded-For` 识别真实客户端 IP，避免所有请求共享同一限流/登录锁定桶。

Agent 与管理端连接 HTTPS 时设置 `HWM_CA_CERT` 指向私有 CA 证书（如 `certs/ca.crt`）。

## 5. 环境变量

| 变量 | 默认 | 说明 |
|---|---|---|
| `HWM_HOST` / `HWM_PORT` | `127.0.0.1` / `18443` | 服务端监听地址 |
| `HWM_DATABASE_URL` | — | PostgreSQL DSN，优先于分量变量 |
| `HWM_DB_HOST/PORT/USER/PASSWORD/NAME/SSLMODE` | `127.0.0.1/5432/postgres//hwm/disable` | 分量式 DSN |
| `HWM_ADMIN_PASSWORD` 等 | 空（随机生成并打印） | 首次初始化账号口令；未设置时生成随机口令并只在首次启动日志显示 |
| `HWM_SESSION_TTL_SEC` | `43200` | 会话有效期 |
| `HWM_RATE_LIMIT_PER_MIN` | `1200` | 管理端每 IP 每分钟请求上限（Agent 认证后按节点独立限流，默认 ≥6000/分钟） |
| `HWM_LOGIN_MAX_FAIL` / `HWM_LOGIN_LOCK_SEC` | `10` / `300` | 登录失败锁定策略 |
| `HWM_MAX_BODY_BYTES` | `2097152` | 请求体上限 |
| `HWM_TLS_CERT` / `HWM_TLS_KEY` | 空 | 直接启用 HTTPS；未配置时拒绝在非回环地址明文监听 |
| `HWM_ALLOW_PLAINTEXT` | `0` | 显式允许非回环地址明文 HTTP（仅内网调试，不推荐） |
| `HWM_LOG_FILE` / `HWM_LOG_LEVEL` | 空 / `INFO` | JSON 日志文件（10MB×5 轮转） |
| `HWM_CORS_ORIGIN` | 空 | 仅浏览器跨域场景需要 |
| `HWM_TRUSTED_PROXIES` | 空（反代部署必须设 `127.0.0.1`） | 可信反向代理 IP/CIDR（逗号分隔）；配置后按 `X-Forwarded-For` 识别客户端 IP；否则限流/登录锁定会共享到反代地址 |
| `HWM_AUDIT_HMAC_KEY` | 空（回退无密钥 SHA-256 兼容旧库） | 审计链 HMAC-SHA256 密钥，生产建议必填 |
| `HWM_SERVER` | `https://127.0.0.1:18443` | Agent 服务端地址（非 https 仅限回环或显式 `HWM_AGENT_ALLOW_INSECURE_HTTP=1`） |
| `HWM_AGENT_TOKEN` | — | Agent 一次性注册令牌 |
| `HWM_AGENT_NAME/TYPE/GROUP/LABELS` | — | 节点身份信息 |
| `HWM_ALLOWED_ROOTS` | `~/.hwm-agent/files` | 允许配置下发的根目录（路径分隔符分隔）；Agent 自身凭据/状态/CA/安装目录始终禁止 |
| `HWM_CA_CERT` | 空 | Agent/管理端信任的私有 CA |
| `HWM_API_BASE` | `http://127.0.0.1:18443` | 管理端服务端地址 |

## 6. 节点 Agent 部署

### 6.1 Linux / 树莓派

1. 管理端「节点纳管」生成注册令牌（可选择“注册后自动批准”或人工审批）。
2. 将对应架构的二进制放到目标机，执行：
   ```bash
   sudo ./deploy/install-agent.sh \
     --bin ./bin/hwm-agent-linux-arm64 \
     --server https://hwm.example.com:18443 \
     --token enr-xxxx \
     --name pi-vision-01 --type host --group 树莓派机群 \
     --allowed-root /home/zf/uavcontrol --ca-cert /etc/hwm/ca.crt
   ```
3. 查看状态：`systemctl status hwm-agent`、`journalctl -u hwm-agent -f`。
4. 如令牌未开启自动批准，在管理端「节点纳管」点击“批准”。
5. 安装脚本会同时安装 `hwm-downlink`（`/opt/hwm/bin/hwm-downlink`，并软链到 `/usr/local/bin/hwm-downlink`），供管理端「远程命令」下发下行视频/数据指令；如使用自定义推流或数据发送程序，请在策略的 `start_command` / `stop_command` 中填写实际命令。
6. Linux Agent 以 root 运行（`hwm-agent.service` 已启用 NoNewPrivileges/ProtectSystem/ProtectHome/PrivateTmp 沙箱）。注意：operator 角色可下发命令与服务操作，**等价于目标机 root 权限**，请只授予可信人员并限制 `HWM_ALLOWED_ROOTS`；若 `--allowed-root` 指向 `/etc/hwm/conf`、`/var/lib/hwm-agent`、`/var/log/hwm` 之外的目录，需同步把该目录加入 service 的 `ReadWritePaths`。

### 6.2 Windows（系统托盘程序）

Windows 上 Agent 默认安装为当前用户的**系统托盘程序**（开机自启，普通用户权限）：

```powershell
# 普通 PowerShell 即可（默认安装到 %LOCALAPPDATA%\HWM Agent）
.\deploy\install-agent.ps1 -Server "https://hwm.example.com:18443" -Token "enr-xxxx" `
  -Name "WS-01" -Type workstation -Group "地面站" -AllowedRoots "D:\hwm-configs" `
  -CaCert "C:\HWM\certs\ca.crt"
```

脚本会：

- 复制 `hwm-agent.exe`、`hwm-downlink.exe` 到安装目录 `bin`，并把 `bin` 加入当前用户 PATH；
- 写入 `etc\hwm-agent.env`（包含服务端地址、注册令牌、节点信息、允许根目录、CA 证书）；
- 在“启动”文件夹创建 `HWM Agent.lnk`（登录后自动启动），并立即启动托盘程序。

托盘图标右键菜单：

- **状态 / 节点 / 权限**：显示在线、待审批、离线、节点 ID、当前是否管理员；
- **以管理员身份重启（授权服务控制）**：通过 Windows UAC 弹窗**手动授权**管理员权限；授权后重启的 Agent 可执行服务启停、结束系统进程等操作；
- **打开日志 / 打开数据目录**：查看 `logs\hwm-agent.log` 和 `data\agent.json`；
- **退出**：停止 Agent 并移除托盘图标。

说明：

- 默认普通用户权限下，指标采集、心跳、远程命令（普通权限）均可用；服务启停、结束受保护进程、写入受保护目录会因权限不足失败，需要先通过托盘菜单授权管理员权限。
- 每次从“启动”项自动启动都是普通权限，需要管理员操作时手动通过托盘菜单授权（UAC）。
- 同一用户会话只允许运行一个 Agent 实例，重复启动会提示已在运行。
- 无交互桌面的服务器可使用 `-Background` 安装为 SYSTEM 后台计划任务（无托盘，`--no-tray`，需要管理员权限）。
- 从旧版（SYSTEM 计划任务）升级时，请以管理员身份运行安装脚本，脚本会自动注销旧任务并切换为托盘模式。

## 7. 管理端部署

- 分发 `dist/hwm-console-windows-x64.zip`，解压后运行 `hwm-console.exe`。
- 通过环境变量指定服务端与 CA：
  ```powershell
  $env:HWM_API_BASE = "https://hwm.example.com:18443"
  $env:HWM_CA_CERT = "C:\HWM\certs\ca.crt"
  .\hwm-console.exe
  ```
- 管理端为 Qt 6.8.3（LGPLv3）动态链接，打包时已包含许可证与 Qt 运行库。

## 7.1 多主机部署与连接建立（清单）

### 连接关系

```
管理端 (Windows)   ──HTTPS 443/18443──▶  服务端主机 (hwm-server + PostgreSQL)
工作机/主机 Agent  ──HTTPS 443/18443──▶  服务端主机
```

- 工作机/主机 Agent 只主动出站连接服务端，不需要任何入站端口，可位于 NAT/防火墙后。
- 服务端只对管理端/工作机网段开放 18443（或经 Nginx 443）；PostgreSQL 仅监听本机/内网，不对工作机开放。
- 管理端只连接服务端，不直接连接工作机。

### 步骤一：服务端主机

1. 安装 PostgreSQL 16 并创建库/账号（见第 2 节），或使用 Docker Compose（第 4.1 节）。
2. 部署 `hwm-server`（Linux 用 `deploy/install-server.sh`，Windows 用 `deploy/install-server.ps1`，或容器）。
3. 配置 TLS（推荐 Nginx 443 或直接 `HWM_TLS_CERT/HWM_TLS_KEY`）；私有 CA 可用 `deploy/gen-certs.sh` / `gen-certs.ps1` 生成，证书 SAN 必须包含客户端访问的域名/IP。
4. 防火墙放行 443/18443；本机验证：
   ```bash
   curl --cacert /etc/hwm/certs/ca.crt https://hwm.example.com:18443/healthz
   ```
5. 首次启动后立即修改默认口令。

### 步骤二：工作机/主机 Agent

1. 管理端「节点纳管」生成注册令牌：工作机选 `workstation`，主机/树莓派选 `host`；生产环境建议关闭“注册后自动批准”，由管理员审批。
2. 将对应架构的 `hwm-agent` 与 `hwm-downlink` 拷贝到目标机并执行安装脚本：
   - Linux/树莓派：
     ```bash
     sudo ./deploy/install-agent.sh --bin ./bin/hwm-agent-linux-arm64 \
       --downlink-bin ./bin/hwm-downlink-linux-arm64 \
       --server https://hwm.example.com:18443 --token enr-xxxx \
       --name pi-vision-01 --type host --group 树莓派机群 \
       --allowed-root /home/zf/uavcontrol --ca-cert /etc/hwm/ca.crt
     ```
   - Windows（系统托盘，普通 PowerShell 即可；`-Background` 才需要管理员）：
     ```powershell
     .\deploy\install-agent.ps1 -Server "https://hwm.example.com:18443" -Token "enr-xxxx" `
       -Name "WS-01" -Type workstation -Group "地面站" -AllowedRoots "D:\hwm-configs" `
       -CaCert "C:\HWM\certs\ca.crt"
     ```
     安装后托盘图标出现在通知区域；默认普通权限，需要服务控制时右键托盘图标选择「以管理员身份重启（授权服务控制）」并在 UAC 中手动确认。
3. 连接建立过程：
   - Agent 按 `HWM_SERVER` 主动请求 `POST /api/v1/agent/enroll`（携带一次性注册令牌）；
   - 服务端返回 `node_id` 与节点专属 `agent_token`，Agent 保存到 data-dir；后续心跳、任务、结果全部携带 `Authorization: Bearer <agent_token>`；
   - 若令牌未自动批准，在管理端「节点纳管」点击批准；批准后约 2 秒内节点上线；
   - 节点详情显示在线、指标、进程、服务，策略状态显示“已同步”。
4. 连接故障排查：确认目标机可访问 `https://hwm.example.com:18443/healthz`、证书 SAN 与访问地址一致、系统时间正确、注册令牌未过期/未使用、节点未被禁用。

### 步骤三：管理端

1. 解压 `dist/hwm-console-windows-x64.zip`。
2. 设置服务端地址与私有 CA（使用公共证书时无需 CA）：
   ```powershell
   $env:HWM_API_BASE = "https://hwm.example.com:18443"
   $env:HWM_CA_CERT = "C:\HWM\certs\ca.crt"
   .\hwm-console.exe
   ```
3. 使用管理员账号登录，确认节点列表在线。

### 步骤四：下行视频/下行数据配置与指令下发

1. 管理端「下行策略」：
   - 下行视频：启用/禁用、协议（udp/rtp/tcp）、监听地址、端口、路径、编码（h264/h265/mjpeg）、码率(kbps)、帧率(fps)、启动命令、停止命令；
   - 下行数据：启用/禁用、协议（tcp/udp/ws）、监听地址、端口、路径、间隔(ms)、启动命令、停止命令；
   - 表单修改实时同步到下方 JSON，点击「保存策略」；节点约 2 秒内通过心跳同步。
2. 管理端「远程命令」选择目标工作机，页面自动加载节点生效策略（`GET /api/v1/nodes/{id}/policy`）；在「下行指令」区域点击启动/停止/状态，将生成的命令填入命令框，确认 Shell 后点击「执行」。
3. 命令来源：
   - 默认使用 `hwm-downlink video|data start|stop|status ...`，参数取自策略；
   - 若策略填写了 `start_command` / `stop_command`，优先使用配置的命令（例如 `/opt/uav/start_video.sh`）；
   - 命令输出与退出码在管理端「执行输出」回显并写入审计。

## 8. 升级与回滚

1. 备份数据库：`deploy/backup-postgres.sh`（或 `backup-postgres.ps1`）。
2. 替换服务端二进制并重启服务；数据库迁移在启动时自动执行（`CREATE TABLE IF NOT EXISTS` + `ADD COLUMN IF NOT EXISTS`，向前兼容）。
3. Agent：Linux 替换二进制并重启 systemd 服务；Windows 托盘模式右键托盘图标退出后替换 `bin\hwm-agent.exe` 并重新启动（或重新运行 `install-agent.ps1`）。`-Background` 模式则重启计划任务。
4. 管理端替换 zip 即可，配置仅存环境变量与内存会话。
5. 回滚：恢复上一版二进制与数据库备份；审计记录不可删除，回滚操作请记录变更单。

## 9. 备份与恢复

```bash
# 每日备份（cron）
0 2 * * * /opt/hwm/deploy/backup-postgres.sh >> /var/log/hwm/backup.log 2>&1

# 恢复
pg_restore -h 127.0.0.1 -U hwm -d hwm --clean --if-exists /var/backups/hwm/hwm-YYYYMMDD-HHMMSS.dump
```

建议每季度做一次恢复演练，并验证管理端登录、节点列表、审计校验。

## 10. 健康检查与可观测性

- `GET /healthz` / `GET /readyz`：数据库、磁盘余量、运行时长、TLS 状态。
- `GET /metrics`：Prometheus 文本指标（请求量、错误数、认证失败、限流、在线节点、告警数、会话数、审计记录数）。
- 日志：JSON 结构化日志，包含 `request_id/method/path/status/duration_ms/client/user`，支持 10MB×5 轮转。
