# HWM 部署手册（SQLite + 双端口）

本文适用于当前版本：内嵌 SQLite（无 PostgreSQL）、无用户登录体系、服务端拆分管理口与 Agent 口两个监听器。

## 1. 架构与端口

服务端由三个可独立运行的组件组成：

- `hwm-server`：唯一读写数据库的进程，内嵌 SQLite，数据保存在一个 `.db` 文件中，首次启动自动建表；管理口根路径同时提供内嵌 Web 管理端（`console-web/` 经 `//go:embed` 编入，方案 B，单 exe 即可提供管理界面）。
- `hwm-console`：Qt 6.8.3 QML 桌面管理端（`console/`，方案 A，保留），只通过 HTTP 调服务端**管理口**。
- `hwm-agent`：每台受管机器运行一个，只出站连接服务端 **Agent 口**，自身无需开放入站端口。

服务端在同一个进程内开两个互不串通的 HTTP 监听器：

```text
本机管理端 Console ──HTTP 127.0.0.1:18444──┐
                                        ├─▶ 管理口（ManagementHandler）
远程管理（可选）──HTTPS+令牌 :18444───────┘    只提供 /api/v1/*（管理接口）、/metrics、/healthz
                                              不提供任何 /api/v1/agent/*

各机器 Agent ──HTTP/HTTPS :18443──────────┐
                                        ├─▶ Agent 口（AgentHandler）
本机 Nginx(443 TLS) ──HTTP :18443─────────┘    只提供 /api/v1/agent/*、/healthz
                                              不提供任何管理 API 与 /metrics
                                              除注册外强制校验节点专属 Agent 令牌
```

SQLite 数据文件（含运行时生成的 `hwm.db-wal`、`hwm.db-shm`）必须放在服务端进程有读写权限的目录。

## 2. 前置条件

- 不需要安装 PostgreSQL 或任何外部数据库服务，也不要求目标机安装 sqlite3 命令行工具（驱动已内嵌编译进二进制）。
- 构建机 Go 版本：按 `go.mod` 当前要求使用 **Go 1.26+**（纯 Go SQLite 驱动依赖该版本，旧版 Go 1.24 工具链会拒绝编译）。
- 服务端主机建议 2C4G 起步（几十台规模）；保持 NTP/系统时间同步。
- 管理端桌面机为 Windows，需要 Qt 6.8.3 运行库（分发用 `build.ps1 -PackageConsole` 打出的 zip，不要单拷 exe）。

## 3. 构建

在仓库根目录执行：

```powershell
# 构建 Go 服务端/Agent/downlink + Qt6 管理端，并用 windeployqt 打包管理端 zip（含 MinGW 运行库）
pwsh -NoProfile -File hwm\prod\scripts\build.ps1 -PackageConsole

# 单元/集成测试（自动用临时目录的 SQLite，无需任何数据库服务）
pwsh -NoProfile -File hwm\prod\scripts\test.ps1
```

交叉编译 Linux 服务端与 Agent（在已安装 Go 1.26+ 的机器上执行，纯静态无 CGO）：

```bash
cd hwm/prod
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-server-linux-amd64 ./cmd/hwm-server
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o bin/hwm-server-linux-arm64 ./cmd/hwm-server
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-agent-linux-amd64 ./cmd/hwm-agent
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o bin/hwm-agent-linux-arm64 ./cmd/hwm-agent
CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -trimpath -ldflags "-s -w" -o bin/hwm-agent-linux-armv7 ./cmd/hwm-agent
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/hwm-downlink-linux-amd64 ./cmd/hwm-downlink
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o bin/hwm-downlink-linux-arm64 ./cmd/hwm-downlink
```

产物位置：

- Windows 二进制：`hwm/prod/bin/hwm-server.exe`、`hwm-agent.exe`、`hwm-downlink.exe`
- 管理端发布包：`hwm/prod/dist/hwm-console-windows-x64.zip`（解压目录直接运行 `hwm-console.exe`）
- Linux 交叉编译产物：`hwm/prod/bin/hwm-server-linux-*`、`hwm-agent-linux-*`、`hwm-downlink-linux-*`

## 4. 服务端部署

### 4.1 本机一键联调（开发/演示）

```powershell
pwsh -NoProfile -File hwm\prod\scripts\run-local.ps1
```

脚本会启动 `hwm-server`（本机管理口 `127.0.0.1:18444`、Agent 口 `127.0.0.1:18443`），生成注册令牌拉起本机 Agent，并打开 Console 直连 `http://127.0.0.1:18444`（免登录）。SQLite 默认写到 `hwm/prod/hwm.db`，可用 `-DatabaseUrl <路径>` 指定库文件。

### 4.2 Linux systemd（推荐原生部署）

脚本默认把二进制装到 `/opt/hwm/bin/hwm-server`，数据库放 `/var/lib/hwm/hwm.db`，环境文件写到 `/etc/hwm/hwm-server.env`（已存在则保留不覆盖），并注册 `hwm-server.service`。

1. 本机/同机 Nginx 反代模式（默认最安全）：

```bash
sudo ./deploy/install-server.sh --bin ./bin/hwm-server-linux-amd64
curl -s http://127.0.0.1:18444/healthz   # 管理口健康检查
curl -s http://127.0.0.1:18443/healthz   # Agent 口健康检查
```

2. 局域网 Agent 直连服务端（不走 Nginx）：

```bash
# 先生成证书（SAN 必须包含 Agent 访问用的 IP/域名）
./deploy/gen-certs.sh 10.0.0.10 "DNS:hwm.example.com,IP:10.0.0.10,IP:127.0.0.1" /tmp/hwm-certs

sudo ./deploy/install-server.sh --bin ./bin/hwm-server-linux-amd64 \
  --agent-host 0.0.0.0 --agent-port 18443 \
  --tls-cert /tmp/hwm-certs/server.crt --tls-key /tmp/hwm-certs/server.key
```

3. 封闭内网临时用明文 HTTP（不推荐，仅调试）：在上面命令加 `--allow-plaintext`，Agent 侧也必须同时允许（见第 8 节）。

脚本参数速查：

- `--bin <路径>`：服务端二进制来源。
- `--db-file <路径>`：SQLite 文件位置，默认 `/var/lib/hwm/hwm.db`。
- `--agent-host` / `--agent-port`：Agent 口监听地址与端口，默认 `127.0.0.1:18443`。
- `--mgmt-host` / `--mgmt-port`：管理口监听地址与端口，默认 `127.0.0.1:18444`。
- `--tls-cert` / `--tls-key`：启用 HTTPS（成对使用）。
- `--allow-plaintext`：显式允许非回环明文 HTTP。

`hwm-server.service` 已开启 `ProtectSystem=strict`，写权限只放行 `/var/lib/hwm` 和 `/var/log/hwm`。若通过 `--db-file` 把库放到其它目录，必须同步把该目录加进 `hwm-server.service` 的 `ReadWritePaths`，否则进程因只读文件系统打不开数据库。

### 4.3 Windows 计划任务

用**管理员 PowerShell**执行：

```powershell
# 默认：管理口 127.0.0.1:18444，Agent 口 127.0.0.1:18443，库在 C:\HWM\data\hwm.db
.\deploy\install-server.ps1

# Agent 跨机器直连（原生 TLS）
.\deploy\install-server.ps1 -AgentHost "0.0.0.0" -TlsCert "C:\HWM\certs\server.crt" -TlsKey "C:\HWM\certs\server.key"
```

脚本会：

- 复制二进制到 `C:\HWM\bin`，创建 `data`、`logs`、`etc` 目录；
- 首次生成 `etc\hwm-server.env`（内含随机 `HWM_AUDIT_HMAC_KEY`，并用 ACL 限制只有 SYSTEM/Administrators 可读）；
- 注册并启动开机计划任务 `HWM Server`（SYSTEM 运行）；
- 仅当 Agent 口监听非回环地址时放行防火墙对应端口；管理口默认不开放防火墙。

### 4.4 Docker Compose

Compose 只需要一个服务端容器，SQLite 数据放在命名卷 `hwm_data` 中。

```bash
cd hwm/prod/deploy
cp ../.env.example .env
# 编辑 .env：必须修改 HWM_MGMT_TOKEN（容器内管理口绑定 0.0.0.0，服务端强制要求非空令牌）
docker compose up -d --build
docker compose ps
curl http://127.0.0.1:18444/healthz
```

端口与网络说明：

- 宿主机默认只映射两个回环端口：`127.0.0.1:18444`（管理口）和 `127.0.0.1:18443`（Agent 口）。
- 宿主机本机的 Console 这样连（因为管理口在容器内非回环监听，令牌必填）：
  ```powershell
  $env:HWM_API_BASE = "http://127.0.0.1:18444"
  $env:HWM_API_TOKEN = "<.env 中设置的 HWM_MGMT_TOKEN>"
  .\hwm-console.exe
  ```
- 远程 Agent 推荐走宿主机 Nginx（443 TLS）反代到 `127.0.0.1:18443`（见第 5 节）。
- 若要让 Agent 不经 Nginx 直连宿主机的 18443：把 `docker-compose.yml` 中 Agent 口映射改为 `"18443:18443"`，并配置 `HWM_TLS_CERT`/`HWM_TLS_KEY`（或仅限可信内网调试保持 `HWM_ALLOW_PLAINTEXT=1`）。

## 5. 网络安全与 TLS

### 5.1 非回环监听的三道强制护栏（不满足直接退出，退出码 2）

1. 管理口绑非回环地址（`--mgmt-host 0.0.0.0`）时，必须设置 `HWM_MGMT_TOKEN`。
2. 管理口绑非回环地址时，默认还要求 TLS（`HWM_TLS_CERT`/`HWM_TLS_KEY`）或显式 `HWM_ALLOW_PLAINTEXT=1`。
3. Agent 口绑非回环地址时，默认要求 TLS，或显式 `HWM_ALLOW_PLAINTEXT=1`。

此外，Agent 客户端自己也有一道限制：非回环 `HWM_SERVER` 若不是 `https://`，默认拒绝连接，除非显式设置 `HWM_AGENT_ALLOW_INSECURE_HTTP=1`（或安装脚本加 `--allow-insecure-http` / `-AllowInsecureHttp`）。

### 5.2 方案 A：Nginx 终止 TLS（跨机器推荐）

Nginx 只对外提供 Agent 接口与健康检查的 HTTPS 入口，**不反代管理 API 和 `/metrics`**。

1. 服务端保持默认本机监听（Agent 口 `127.0.0.1:18443`、管理口 `127.0.0.1:18444`，均为明文回环）。
2. 编辑 `/etc/hwm/hwm-server.env`，设置 `HWM_TRUSTED_PROXIES=127.0.0.1`（让按 IP 限流能识别真实客户端 IP），然后 `systemctl restart hwm-server`。
3. 把 `deploy/nginx-hwm.conf` 放到 `/etc/nginx/conf.d/hwm.conf`，把证书与 `server_name` 换成实际值，执行 `nginx -t && systemctl reload nginx`。
4. 防火墙只对 Agent 开放 443，不需要开放 18443 或 18444。
5. Agent 的 `--server` 填 `https://hwm.example.com`（443 默认端口）或 `https://hwm.example.com:443`，并配置 CA。

`deploy/nginx-hwm.conf` 只允许 `location /api/v1/agent/` 与 `/healthz` 转发到 `http://127.0.0.1:18443`，其它路径一律返回 404。

### 5.3 方案 B：服务端原生 TLS

不经过 Nginx，直接由 `hwm-server` 的 Agent 口监听 HTTPS：

```bash
./deploy/gen-certs.sh hwm.example.com "DNS:hwm.example.com,IP:10.0.0.10,IP:127.0.0.1" /etc/hwm/certs
# 编辑 /etc/hwm/hwm-server.env：
#   HWM_HOST=0.0.0.0
#   HWM_TLS_CERT=/etc/hwm/certs/server.crt
#   HWM_TLS_KEY=/etc/hwm/certs/server.key
sudo systemctl restart hwm-server
```

注意：管理口若仍绑在 `127.0.0.1:18444`，**本机回环管理口始终保持明文 HTTP**（回环流量不出机器），Console 在本机连接时地址写 `http://127.0.0.1:18444`，不要写成 `https://`。只有管理口绑非回环地址时才复用同一证书启用 HTTPS。

### 5.4 证书生成工具

- Linux：`./deploy/gen-certs.sh <CommonName> "<SAN列表>" <输出目录>`，例：`./deploy/gen-certs.sh hwm.example.com "DNS:hwm.example.com,IP:192.168.1.10" ./certs`
- Windows：`.\deploy\gen-certs.ps1 -OutDir .\certs -CommonName "hwm.example.com" -San @("DNS:hwm.example.com","IP:192.168.1.10")`

签发时需要 `openssl`。证书 SAN 必须包含 Agent 实际访问的域名或 IP；自签私有 CA 场景下，Agent 通过 `--ca-cert` 或 `HWM_CA_CERT` 指向 `ca.crt`。

## 6. 管理端 Console 部署与远程连接

两套管理端分别位于 `console/`（方案 A：Qt 6.8.3 QML 桌面端）与 `console-web/`（方案 B：内嵌 Web 端，静态资源编入 `hwm-server.exe`），共用同一管理口 API 与权限模型。

- **方案 B · 内嵌 Web 管理端（部署最简单）**：无需安装 Qt 运行库或额外管理端程序；服务端启动后浏览器直接打开管理口根地址（本机默认 `http://127.0.0.1:18444/`）。本机回环 optional 模式免登录；`HWM_AUTH_MODE=required` 时在页面内登录（会话令牌保存在浏览器 localStorage，退出即清除）。`run-local.ps1 -Web` 可在本地联调时自动拉起服务端/Agent 并打开浏览器。

方案 A（Qt 桌面端）两种分发形态：**安装器（推荐）** 或 **绿色 zip**。

- **安装器形态**：`build.ps1 -PackageConsole` 在打包后自动调用 Inno Setup（ISCC.exe，
  未安装则跳过并保留 zip），产出 `dist\hwm-console-setup.exe` 与 `dist\hwm-agent-setup.exe`。
  - 管理端安装器：装 console + 内嵌服务端 + 证书到 `Program Files\HWM Console`，可选桌面快捷方式与
    开机自启（自启用户 Startup 文件夹），带卸载器；数据按 sidecar 约定落 `%APPDATA%\HWM`，
    卸载时有意保留（卸载完成有提示）。
  - Agent 安装器：装 agent + downlink + 站点 CA 到 `Program Files\HWM Agent`，向导页收集
    服务端地址 / 节点名 / 纳管令牌写入 `agent.env`（agent 以 `--env-file` 读取），注册
    `HKCU\...\Run` 开机自启，卸载时自动结束托盘进程并清理。静默安装参数：
    `/VERYSILENT /SERVER=<地址> /NAME=<节点名> /TOKEN=<令牌>`。
  - 节点名约定与 enroll 一致：仅 `字母/数字/._-`（1–64 位），中文不被接受。
  - 安装器脚本：`deploy\installer\hwm-console.iss`、`deploy\installer\hwm-agent.iss`；
    中文界面语言包 `ChineseSimplified.isl` 官方不随包分发（ISSRC Unofficial 翻译），需手动放入
    Inno Setup `Languages\` 目录。
- **绿色 zip 形态**：分发 `dist/hwm-console-windows-x64.zip`，解压后运行 `hwm-console.exe`，不需要登录页。

- **合并部署（sidecar，推荐：管理端 + 内嵌服务端一台起）**

  `build.ps1 -PackageConsole` 打出的包内含 `hwm-server.exe` 与 `certs\`。console 启动时检测到同目录存在
  `hwm-server.exe` 即自动拉起内嵌服务端（隐藏子进程），退出时一并回收；崩溃自动重启（上限 3 次）。
  各 Agent 把 `HWM_SERVER` 指向 console 所在机器的 `https://<console机器IP>:18443`（`--ca-cert` 用包内
  `certs\ca.crt`）即可，Agent 安装流程不变。默认零配置，行为约定：

  - 管理口固定 `127.0.0.1:18444`（回环明文，console 默认 `HWM_API_BASE` 直连免登录）；
  - Agent 口：`certs\server.crt`+`server.key` 存在时绑 `0.0.0.0:18443`（TLS），缺证书退回
    `127.0.0.1:18443`（仅本机可用，保证双击必然能起）；
  - 数据与日志落在包目录 `data\`（不可写时退回 `%APPDATA%\HWM`）；`data\server.env` 首次运行自动生成
    `HWM_AUDIT_HMAC_KEY` 与 `HWM_MGMT_TOKEN`（只补缺失键，不重写已有值），console 自身经
    `HWM_API_TOKEN` 注入同一令牌完成管理口鉴权（Agent 口绑非回环时服务端为生产鉴权模式）；
  - 可选环境变量：`HWM_EMBEDDED_SERVER=0` 关闭内嵌；`HWM_EMBEDDED_AGENT_PORT` /
    `HWM_EMBEDDED_MGMT_PORT` 覆盖端口；`HWM_EMBEDDED_DATA_DIR` 覆盖数据目录；
  - 包内自签证书仅便于开箱即用，正式对外部署应替换为站点自有证书（替换后重启 console 即生效）。

- **场景一：Console 与独立部署的 Server 装在同一台机器**

  什么都不用设，默认连接 `http://127.0.0.1:18444` 免登录。若显式指定：
  ```powershell
  $env:HWM_API_BASE = "http://127.0.0.1:18444"
  ```

- **场景二：Console 在另一台电脑（推荐 SSH 隧道，不动管理口监听）**

  Server 保持 `127.0.0.1:18444` 不变，在管理端电脑建立本地端口转发（Windows 10+ 自带 OpenSSH 客户端）：
  ```powershell
  ssh -N -L 18444:127.0.0.1:18444 user@<服务端IP>
  # 另开窗口启动 Console（隧道期间 HWM_API_BASE 用默认 18444 即可）
  ```
  隧道把远端回环管理口映射到本机回环，管理面依然不出内网监听，Console 也不需要令牌。

- **场景三：Console 远程直连管理口（开放非回环管理口）**

  服务端必须同时满足：设 `HWM_MGMT_HOST=0.0.0.0`、设 `HWM_MGMT_TOKEN=<强随机串>`、配置 TLS 证书。Console 侧：
  ```powershell
  $env:HWM_API_BASE = "https://<服务端地址>:18444"
  $env:HWM_API_TOKEN = "<与 HWM_MGMT_TOKEN 一致>"
  $env:HWM_CA_CERT = "C:\HWM\certs\ca.crt"   # 使用私有 CA 时设置
  .\hwm-console.exe
  ```

## 7. 环境变量清单

配置文件均为 `KEY=VALUE` 格式（服务端支持 `--env-file`；systemd 的 `EnvironmentFile` 也兼容）。进程环境中已有的同名变量优先级高于 `--env-file`。

### 服务端

- `HWM_DATABASE_URL` / `HWM_DB_FILE`：SQLite 数据库文件路径，默认 `hwm.db`（相对当前工作目录）。不要再填 `postgres://` 或 `host=...` 形式的连接串，服务端会直接报错拒绝。
- `--dsn`：命令行指定 SQLite 路径，优先级高于环境变量。
- `--backup <新文件路径>`：执行一次在线一致性备份后退出，不启动 HTTP 监听。
- `HWM_HOST` / `HWM_PORT`：Agent 口监听地址与端口，默认 `127.0.0.1:18443`（对应 `--host`/`--port`）。
- `HWM_MGMT_HOST` / `HWM_MGMT_PORT`：管理口监听地址与端口，默认 `127.0.0.1:18444`（对应 `--mgmt-host`/`--mgmt-port`）。
- `HWM_MGMT_TOKEN`：管理口共享令牌。非空时管理口要求 `Authorization: Bearer <值>`；非回环管理口必填。
- `HWM_TLS_CERT` / `HWM_TLS_KEY`：TLS 证书与私钥路径，必须成对设置。
- `HWM_ALLOW_PLAINTEXT`：设为 `1` 时允许非回环明文 HTTP，默认 `0`。
- `HWM_AUDIT_HMAC_KEY`：审计链 HMAC-SHA256 密钥。为空时使用无密钥 SHA-256；启用后请勿随意更换，否则旧审计链无法通过校验。
- `HWM_RATE_LIMIT_PER_MIN`：管理口按来源 IP 限流（次/分钟），默认 `1200`（Agent 口认证后按节点限流，阈值独立且更高）。
- `HWM_MAX_BODY_BYTES`：请求体上限（字节），默认 `2097152`。
- `HWM_TRUSTED_PROXIES`：可信反代 IP/CIDR（逗号分隔）；反代在同机时设为 `127.0.0.1`。
- `HWM_LOG_FILE` / `HWM_LOG_LEVEL`：JSON 日志文件路径（10MB×5 轮转）与级别（默认 `INFO`，支持 `DEBUG`）。

### 节点 Agent

- `HWM_SERVER`：服务端 **Agent 口** 地址（默认 `https://127.0.0.1:18443`），或经 Nginx 的 `https://域名`。
- `HWM_AGENT_ALLOW_INSECURE_HTTP`：设为 `1` 才允许非回环明文 HTTP 连接。
- `HWM_AGENT_TOKEN`：首次注册用的一次性注册令牌（纳管令牌）；注册成功后节点专属 `agent_token` 保存在 data-dir 中。
- `HWM_AGENT_NAME` / `HWM_AGENT_TYPE` / `HWM_AGENT_GROUP` / `HWM_AGENT_LABELS`：节点名（必填）、类型（`host`/`workstation`）、分组、标签。
- `HWM_AGENT_DATA_DIR`：Agent 数据目录（存节点 ID 与专属令牌）。
- `HWM_ALLOWED_ROOTS`：允许配置下发的根目录。多个目录用系统路径分隔符分隔：**Linux 用冒号 `:`，Windows 用分号 `;`**（不要用逗号）。Agent 自身凭据、状态、安装目录始终禁止下发写入。
- `HWM_CA_CERT`：信任的私有 CA 证书路径（`https` 自签场景使用）。
- `HWM_AGENT_LOG`：Agent 日志路径。

### 管理端 Console

- `HWM_API_BASE`：管理口地址，默认 `http://127.0.0.1:18444`。
- `HWM_API_TOKEN`：可选，管理口启用 `HWM_MGMT_TOKEN` 时填入同一令牌（未设 `HWM_API_TOKEN` 时也会尝试读取 `HWM_MGMT_TOKEN`）。
- `HWM_CA_CERT`：远程管理口使用私有 CA HTTPS 时的 CA 证书路径。
- `HWM_THEME`：可选 `light`/`dark` 主题。

## 8. 节点 Agent 部署

先在管理端「节点纳管」生成注册令牌（单次有效，可设置是否自动批准），然后在目标机安装。注意 `--server` 永远指向**Agent 口**（或 Nginx 443），不要填管理口 18444。

### 8.1 Linux / 树莓派

安装脚本默认把 `--allowed-root` 设为 `/etc/hwm/conf`，并把沙箱写目录也限制在 `/etc/hwm/conf`、`/var/lib/hwm-agent`、`/var/log/hwm`：

```bash
sudo ./deploy/install-agent.sh \
  --bin ./bin/hwm-agent-linux-arm64 \
  --downlink-bin ./bin/hwm-downlink-linux-arm64 \
  --server https://hwm.example.com \
  --token enr-xxxx \
  --name pi-vision-01 --type host --group 树莓派机群 \
  --allowed-root /home/zf/uavcontrol \
  --ca-cert /etc/hwm/certs/ca.crt
```

注意事项：

- `--allowed-root` 若不在默认沙箱写路径内（如上面的 `/home/zf/uavcontrol`），脚本会打印提示。需要手动编辑 `/etc/systemd/system/hwm-agent.service` 的 `ReadWritePaths` 加上该目录，再执行 `systemctl daemon-reload && systemctl restart hwm-agent`，否则配置下发写文件会被 systemd 拦截（只读）。
- 若 `--server` 是内网明文 `http://<IP>:18443`，必须显式加 `--allow-insecure-http`（脚本会写入 `HWM_AGENT_ALLOW_INSECURE_HTTP=1`）且服务端 Agent 口允许明文。
- Agent 以 root 运行并带 systemd 沙箱（`ProtectSystem=full`、`ProtectHome=read-only` 等）。`ProtectHome=read-only` 意味着即使允许根目录在 `/home/...` 下，还需把该具体目录加入 `ReadWritePaths` 覆盖只读挂载，务必改完 unit 后重启验证一次下发。
- 下行工具 `hwm-downlink` 会被安装到 `/opt/hwm/bin/hwm-downlink` 并软链到 `/usr/local/bin/hwm-downlink`。

### 8.2 Windows（系统托盘）

```powershell
# 普通 PowerShell（默认装到 %LOCALAPPDATA%\HWM Agent）
.\deploy\install-agent.ps1 -Server "https://hwm.example.com" -Token "enr-xxxx" `
  -Name "WS-01" -Type workstation -Group "地面站" -AllowedRoots "D:\hwm-configs" `
  -CaCert "C:\HWM\certs\ca.crt"
```

- 默认安装为当前用户托盘程序（普通权限、开机启动）。需要启停服务、结束受保护进程时，右键托盘图标「以管理员身份重启（授权服务控制）」走一次 UAC。
- 无桌面服务器使用 `-Background`（需管理员）安装为 SYSTEM 后台计划任务。
- 多根目录用分号分隔，例如 `-AllowedRoots "D:\hwm-configs;D:\vision-conf"`。
- 内网调试连明文 `http://<IP>:18443` 时加 `-AllowInsecureHttp`。
- 注册流程：Agent 请求 `POST /api/v1/agent/enroll`（携带注册令牌）→ 服务端返回 `node_id` 与专属 `agent_token` 并存入 data-dir → 之后心跳和任务轮询均携带 `Authorization: Bearer <agent_token>`。若令牌要求审批，在管理端「节点纳管」批准后下一次心跳上线。

## 9. 备份、升级与回滚

### 9.1 在线备份（无需停服）

服务端内置了 `--backup`（基于 SQLite `VACUUM INTO` 生成一致性快照，目标文件必须事先不存在）。即使服务正在对外提供服务也可执行，且**不需要** `sqlite3` 或 `pg_dump`：

```bash
/opt/hwm/bin/hwm-server --dsn /var/lib/hwm/hwm.db --backup /var/backups/hwm/hwm-manual.db
```

日常定时备份直接用脚本（默认保留 14 天，支持 `HWM_BACKUP_DIR` / `HWM_BACKUP_KEEP_DAYS` 环境变量覆盖）：

```bash
# Linux（cron 示例：每天 2:00 执行）
0 2 * * * /opt/hwm/deploy/backup-sqlite.sh >> /var/log/hwm/backup.log 2>&1
```

```powershell
# Windows（建议任务计划程序每日执行）
.\deploy\backup-sqlite.ps1 -BackupDir "C:\HWM\backups" -DatabaseFile "C:\HWM\data\hwm.db" -KeepDays 14
```

不要只手工复制 `hwm.db` 主文件：运行中最新数据还在 `hwm.db-wal` 里，单拷主文件会丢近期数据。

### 9.2 升级

1. 用 `--backup` 或 `backup-sqlite` 做一次备份。
2. 替换 `hwm-server` 二进制并重启（`systemctl restart hwm-server` 或重启 Windows `HWM Server` 计划任务）。启动时自动执行幂等建表/补列迁移。
3. Agent 升级：Linux 替换二进制后 `systemctl restart hwm-agent`；Windows 托盘模式退出托盘后替换 exe 再启动（或重跑安装脚本）。
4. 管理端升级：解压新版 zip 替换旧目录。
5. `HWM_AUDIT_HMAC_KEY` 在升级中保持原值不动（安装脚本不会覆盖已有 env 文件）。

### 9.3 回滚与恢复

恢复 SQLite 备份必须先停服务并清理旧 WAL 文件，不能把旧 `-wal` 留在新库旁边（否则 SQLite 会把旧 WAL 重放到新库上）：

```bash
sudo systemctl stop hwm-server
sudo cp /var/backups/hwm/hwm-YYYYMMDD-HHMMSS.db /var/lib/hwm/hwm.db
sudo rm -f /var/lib/hwm/hwm.db-wal /var/lib/hwm/hwm.db-shm
sudo systemctl start hwm-server
curl -s http://127.0.0.1:18444/healthz
```

启动后在管理端「审计日志」执行一次「校验审计链」，并确认节点心跳恢复。若回滚到旧版本二进制，请确保旧二进制与当前库 schema 兼容；如旧版不兼容，用同一备份库配套恢复旧二进制。

## 10. 健康检查与可观测性

两个监听口都提供 `GET /healthz` 和 `GET /readyz`，返回 JSON：`status`（`ok` 或 `degraded`）、`db`（数据库探活）、`disk_free_mb`（数据库所在目录磁盘剩余 MB）、`uptime_sec`、`version`、日志请求号等。

Prometheus 指标 `GET /metrics` **只在管理口提供**（本机默认 `http://127.0.0.1:18444/metrics`）。监控若在外部主机，可在同机用 `curl` + 本地 exporter 推送，或自行加带认证的采集代理，不要为抓指标把管理口暴露到网络。
