# HWM Windows 主机管理端（生产版）

生产化技术栈：**Go 1.26+（服务端 + Windows Agent，按 go.mod 要求） + SQLite（内嵌，零安装） + 双形态管理端（内嵌 Web 管理端 `console-web` 随服务端单 exe 交付；保留 Qt 6.8 LTS QML 桌面管理端 `console`）**。

> **需求收敛（2026-12-28）**：本管理端仅纳管 **Windows 主机**，不再支持 Linux/ARM 节点与 systemd 系统服务模型。
> 管理对象是 **Agent 直接挂载托管的 Windows .exe 子进程**（程序清单由服务端下发、Agent 拉起/停止/重启/自动看护），
> 并支持主机 **关机、重启与 Wake-on-LAN 远程开机**。

服务端分两个监听口：

- **管理口**（默认 `127.0.0.1:18444`，参数 `--mgmt-host` / `--mgmt-port` 或 `HWM_MGMT_HOST` / `HWM_MGMT_PORT`）：提供管理 API、指标与内嵌 Web 管理端静态页面（根路径 `/`），不提供任何 `/api/v1/agent/*`。默认本机免登录；若需让管理口监听非回环地址，必须同时设置 `HWM_MGMT_TOKEN`（共享令牌，Qt 管理端用 `HWM_API_TOKEN` 携带）并配置 TLS（或显式 `HWM_ALLOW_PLAINTEXT=1`）。
- **Agent 口**（默认 `127.0.0.1:18443`，参数 `--host` / `--port` 或 `HWM_HOST` / `HWM_PORT`）：只提供 `/api/v1/agent/*` 与健康检查，不提供任何管理 API。供各机器上的 Agent 连接（局域网部署时把 `--host` 设为内网 IP 或 `0.0.0.0`，并配置 TLS，或内网调试显式设 `HWM_ALLOW_PLAINTEXT=1`）；除注册外强制校验节点专属 Agent 令牌。

本目录是 HWM Windows 主机管理端的唯一生产实现（早期 Python + SQLite + Qt 5.12 演示版已移除）：

- 服务端 [cmd/hwm-server](cmd/hwm-server)：REST API、双监听口隔离、Agent 令牌接入、挂载程序清单与任务派发、电源控制（关机/重启/WoL 广播）、审计哈希链、告警、Prometheus 指标、结构化日志、TLS 与限流。
- Windows Agent [cmd/hwm-agent](cmd/hwm-agent)：仅交付 Windows amd64；真实指标/进程采集、按节点清单挂载托管 .exe 子进程（启动/停止/重启/看护/路径白名单/状态上报）、执行关机与重启指令、结束进程、策略同步、节点专属 Agent 令牌；默认以系统托盘程序运行，支持通过托盘菜单手动 UAC 提权。
- 下行通道工具 [cmd/hwm-downlink](cmd/hwm-downlink)：下行视频/数据通道状态工具，保留源码但不作为主链路。
- 管理端 **方案 B · 内嵌 Web 管理端** [console-web](console-web)：Go `//go:embed` 内嵌单页应用，编入 `hwm-server.exe` 单程序交付（无 Qt、无 Node、无外部 CDN）；浏览器打开管理口根地址即可使用，覆盖运行总览、Windows 主机与电源（关机/重启/WoL）、挂载程序（手动编辑 + 从本机上传 .exe 并挂载）、配置文件（读取现状/编辑下发/保存后重启/版本历史与回滚）、告警、审计、节点纳管、深浅主题与登录/权限显隐。
- 管理端 **方案 A · Qt 桌面管理端**（保留）[console](console)：Qt 6.8.3 + QML，7 个页面（运行总览 / Windows 主机与电源 / 挂载程序 / 配置文件 / 主机纳管 / 告警中心 / 审计日志），支持 HTTPS 私有 CA（`HWM_CA_CERT`）与用户会话权限显隐。
- 部署与运维：[deploy](deploy)、[docs](docs)。

## 快速开始

### 方式 A：本地联调（零数据库安装）

```powershell
# 1. 构建 Go + Qt6（SQLite 库文件 hwm.db 自动创建）
pwsh -NoProfile -File hwm\prod\scripts\build.ps1

# 2a. 方案 A：启动服务端 + 本机 Agent + Qt 桌面管理端
pwsh -NoProfile -File hwm\prod\scripts\run-local.ps1

# 2b. 方案 B：启动服务端（内嵌 Web 管理端）+ 本机 Agent，并用默认浏览器打开 Web 管理端
pwsh -NoProfile -File hwm\prod\scripts\run-local.ps1 -Web
# 也可直接运行 bin\hwm-server.exe，然后浏览器访问 http://127.0.0.1:18444/
```

两个管理端启动后都先探测 `/api/v1/auth/me`：本机回环免登录模式直接进入主界面；生产模式（`HWM_PROD=1` 或 `HWM_AUTH_MODE=required`）显示登录界面（Qt 为登录弹层，Web 为登录页）。首次安装生成随机管理员口令并强制首登改密。

### 方式 B：Docker Compose（单容器内嵌 SQLite）

```bash
cd hwm/prod/deploy
cp ../.env.example .env   # 编辑 .env，修改 HWM_MGMT_TOKEN
docker compose up -d --build
```

Compose 不再启动数据库容器，SQLite 数据保存在命名卷 `hwm_data`（`/data/hwm.db`）。默认宿主机只映射本机回环 `127.0.0.1:18444`（管理口）与 `127.0.0.1:18443`（Agent 口）；宿主机本机 Console 连接容器管理口时需设置 `HWM_API_BASE=http://127.0.0.1:18444` 和 `HWM_API_TOKEN`（与 `.env` 中 `HWM_MGMT_TOKEN` 一致）。远程 Agent 推荐经宿主机 Nginx(443 TLS) 反代接入，详见 [部署手册](docs/DEPLOYMENT.md)。

## 目录结构

```
prod/
  cmd/hwm-server/        Go 服务端入口（环境变量/参数、TLS、日志轮转、优雅停机）
  cmd/hwm-agent/         Go 节点 Agent 入口
  cmd/hwm-downlink/      工作机下行视频/数据通道控制工具
  internal/store/        SQLite 数据访问、程序与电源业务、迁移、策略校验、审计哈希链、后台任务
  internal/server/       双端口 HTTP 路由隔离、RBAC、WoL 广播、限流、指标、安全响应头、测试
  internal/agent/        Windows Agent 采集、挂载程序托管、电源执行、进程控制、测试
  internal/wol/          Wake-on-LAN 魔法包构造与广播发送
  console/               方案 A：Qt 6.8.3 QML 桌面管理端（qmake + qml.qrc）
  console-web/           方案 B：Go 内嵌 Web 管理端（//go:embed static + SPA，编入 hwm-server.exe）
  deploy/                Dockerfile、compose、systemd、Windows 安装脚本、Nginx、证书与备份脚本
  scripts/               build.ps1 / run-local.ps1 / test.ps1 / ci.sh
  docs/                  部署手册、运维手册、故障排查指南
```

## 测试与验证

```powershell
# Go 单元/集成测试（SQLite 临时库自动创建，无需外部依赖）
pwsh -NoProfile -File hwm\prod\scripts\test.ps1

# 全链路冒烟（Go 服务端 + 真实 Windows Agent + Qt6 管理端自动切页/审计）
pwsh -NoProfile -File hwm\prod\scripts\run-local.ps1 -Smoke
```

## 文档索引

- [部署手册](docs/DEPLOYMENT.md)
- [运维手册](docs/OPERATIONS.md)
- [故障排查指南](docs/TROUBLESHOOTING.md)
- [UI 设计规范](docs/UI_DESIGN.md)
- 环境变量模板：[.env.example](.env.example)

## 安全与权限

- 生产护栏：非回环监听必须配 TLS 与 `HWM_MGMT_TOKEN`，且强制 `HWM_AUDIT_HMAC_KEY`；`/metrics` 与管理口共享令牌保护。内嵌 Web 管理端仅对非 `/api/` 的 GET/HEAD 静态资源免令牌（页面本身不含数据），所有管理接口仍走原有令牌/会话/RBAC 校验。
- 编号迁移：`internal/store/migrations/*.sql` 按版本号执行并记录于 `schema_migrations`（v1 基础表结构、v2 用户与会话、v3 Windows 挂载程序/电源字段与表）。
- RBAC：`HWM_AUTH_MODE=auto` 时生产模式自动启用用户会话（viewer/operator/admin 三角色与权限点），本机回环仍免登录；`POST /api/v1/auth/login` 获取会话令牌，`/api/v1/users` 管理用户，`POST /api/v1/auth/change-password` 改密。管理端启动时调用 `/api/v1/auth/me`，401 时弹出登录框并按权限隐藏导航；顶栏显示当前用户与退出按钮，`Ctrl+Shift+L` 快捷键仍可退出登录。
- 高危命令门禁：`command.danger_patterns` 正则黑名单 + `command.danger_confirm_required`，服务端与 Agent 双侧兜底；命中需 `cmd.exec_danger` 权限与 `confirm_danger: true` 二次确认。

## Windows 挂载程序与电源控制

- **挂载程序清单**：`GET/PUT /api/v1/nodes/{id}/programs`、`POST /api/v1/nodes/{id}/programs/{name}/action`（start/stop/restart）、`POST /api/v1/nodes/{id}/programs/reconcile`。每条声明包含 `name`、`label`、`exe`（Windows .exe 绝对路径）、`args`、`work_dir`、`desired`、`restart_policy`；Agent 心跳回报真实 `status`、`pid`、`started_at`、`last_action`、`last_result`。
- **零配置一键部署与行内配置（Web 管理端）**：在「挂载程序」页点击「一键部署」选择本机 `.exe`（或把 `.exe` 拖到页面）即自动上传、安装并启动，程序标识由文件名自动生成（冲突时自动追加 `-2` 等后缀），无需填写任何表单；需要自定义参数时使用「高级部署」。服务端自动补齐默认值——工作目录=程序所在目录、配置文件=`<程序目录>\config.ini`、默认自动启动且异常自动重启。部署完成后程序行点击「配置」可在弹层直接编辑该程序配置：自动读取主机现状或最新下发版本，文件不存在时可直接填写创建，点击「保存并重启」（或 `Ctrl+S`）一次完成写入并重启程序，也可跳转完整配置页管理版本历史与回滚；Agent 未显式配置 `HWM_ALLOWED_ROOTS` 时默认使用 `<data-dir>\files` 作为部署根目录。
- **路径白名单**：挂载程序必须位于 Agent 的 `HWM_ALLOWED_ROOTS` 目录内，且禁止直接挂载 `powershell.exe`/`cmd.exe` 等解释器与 Agent/管理端自身程序；`install-agent.ps1 -AllowedRoots` 安装时指定业务程序目录。
- **电源控制**：`POST /api/v1/nodes/{id}/power`（`shutdown` / `reboot` / `wol`）、`PUT /api/v1/nodes/{id}/power-config`（`mac`、`wol_enabled`）、`GET /api/v1/power-events`。关机/重启由在线 Agent 通过 `shutdown /s|/r /t 10 /f` 执行（需管理员权限，10 秒后生效以留出任务回报窗口）；WoL 由服务端按 MAC 发送 102 字节魔法包到各本地子网广播地址（可用 `HWM_WOL_BROADCAST` 指定定向广播），**广播已发出不代表主机已开机**，须以心跳重新上线为准。WoL 需目标机 BIOS/网卡开启唤醒功能。
- **权限点**：`program.read`（viewer+）、`program.write`（operator+，程序清单与启停）、`power.control`（admin 专属，关机/重启/WoL）；管理端对电源操作提供二次确认弹层，所有操作写入审计哈希链。

## 两个管理端（方案 A / 方案 B）

两套管理端分开放在两个目录，调用同一套管理口 `/api/v1` 与权限点，可按场景任选其一或同时使用：

- **方案 A：`console/`（Qt 6.8.3 QML 桌面端，保留）**：独立桌面程序 `hwm-console.exe`（qmake 构建，`build.ps1 -PackageConsole` 打包 windeployqt + 内嵌 `hwm-server.exe` sidecar）；连接服务端管理口，支持 `HWM_API_BASE` / `HWM_API_TOKEN` / `HWM_CA_CERT`。运行：`run-local.ps1` 或不带 `-Web` 参数。
- **方案 B：`console-web/`（内嵌 Web 管理端，Go 单 exe）**：静态资源（`index.html`、`app.css`、`app.js`）通过 `//go:embed` 编入 `hwm-server.exe`，无需 Qt/Node/外部 CDN，服务端单程序即可对外提供管理界面；被管端仍只有单个 `hwm-agent.exe`。浏览器访问管理口根地址（默认 `http://127.0.0.1:18444/`）；管理口静态资源免令牌，`/api/v1` 仍按 `HWM_AUTH_MODE`（本机 optional 免登录，required 登录后携带会话令牌）与 RBAC 权限点校验。运行：`run-local.ps1 -Web` 或直接双击/运行 `bin\hwm-server.exe` 后打开浏览器。
- 挂载程序上传的 exe 制品保存在服务端 `HWM_ARTIFACT_DIR`（默认数据库同级 `artifacts/`），由 Agent 经 Agent 口按 SHA-256 拉取并原子落盘到节点允许根目录；两个管理端共用该能力。

## 当前边界

已实现生产使用核心链路；以下能力仍作为后续迭代：

- 文件传输、定时任务调度、双人复核审批流；
- 管理端用户管理界面与自动升级（用户管理、改密 API 已提供，管理端登录/权限显隐已接入）；
- 生产环境建议通过 Nginx/网关终止 TLS，或直接配置 `HWM_TLS_CERT/HWM_TLS_KEY`；Agent 使用每节点专属令牌认证；
- 远程开机依赖 WoL，跨网段需配置定向广播或中继；无带外（IPMI/iDRAC）集成。
