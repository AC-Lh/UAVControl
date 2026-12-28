# HWM 主机与工作机管理端（生产版）

生产化技术栈：**Go 1.26+（服务端 + 节点 Agent，按 go.mod 要求） + SQLite（内嵌，零安装） + Qt 6.8 LTS（QML 管理端）**。

服务端分两个监听口：

- **管理口**（默认 `127.0.0.1:18444`，参数 `--mgmt-host` / `--mgmt-port` 或 `HWM_MGMT_HOST` / `HWM_MGMT_PORT`）：只提供管理 API 与指标，不提供任何 `/api/v1/agent/*`。默认本机免登录；若需让管理口监听非回环地址，必须同时设置 `HWM_MGMT_TOKEN`（共享令牌，管理端用 `HWM_API_TOKEN` 携带）并配置 TLS（或显式 `HWM_ALLOW_PLAINTEXT=1`）。
- **Agent 口**（默认 `127.0.0.1:18443`，参数 `--host` / `--port` 或 `HWM_HOST` / `HWM_PORT`）：只提供 `/api/v1/agent/*` 与健康检查，不提供任何管理 API。供各机器上的 Agent 连接（局域网部署时把 `--host` 设为内网 IP 或 `0.0.0.0`，并配置 TLS，或内网调试显式设 `HWM_ALLOW_PLAINTEXT=1`）；除注册外强制校验节点专属 Agent 令牌。

本目录是对 `hwm/` 下 Python + SQLite + Qt 5.12 演示版的完整生产化替换：

- 服务端 [cmd/hwm-server](cmd/hwm-server)：REST API、双监听口隔离、Agent 令牌接入、策略、配置下发、审计哈希链、告警、Prometheus 指标、结构化日志、TLS 与限流。
- 节点 Agent [cmd/hwm-agent](cmd/hwm-agent)：真实指标/进程/服务采集、命令流式执行与取消、服务启停、结束进程、配置落地与漂移上报、策略同步、节点专属 Agent 令牌；Windows 下默认以系统托盘程序运行，支持通过托盘菜单手动 UAC 提权授权服务控制。
- 下行通道工具 [cmd/hwm-downlink](cmd/hwm-downlink)：工作机端下行视频/数据通道启停与状态查询（可在策略中替换为自定义启停命令）。
- 管理端 [console](console)：Qt 6.8.3 + QML，保留原有界面与交互，支持 HTTPS 私有 CA（`HWM_CA_CERT`）；「下行策略」提供下行视频/下行数据表单配置，「远程命令」提供工作机下行指令快捷下发。
- 部署与运维：[deploy](deploy)、[docs](docs)。

## 快速开始

### 方式 A：本地联调（零数据库安装）

```powershell
# 1. 构建 Go + Qt6，启动服务端 + 本机 Agent + 管理端（SQLite 库文件 hwm.db 自动创建）
pwsh -NoProfile -File hwm\prod\scripts\build.ps1
pwsh -NoProfile -File hwm\prod\scripts\run-local.ps1
```

管理端启动后直接进入主界面，无登录页、无用户账号表；本机访问默认 `http://127.0.0.1:18444` 免登录。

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
  internal/store/        SQLite 数据访问、策略校验、审计哈希链、后台任务
  internal/server/       双端口 HTTP 路由隔离、管理口令牌校验、限流、指标、安全响应头、测试
  internal/agent/        Agent 采集、命令执行、服务/进程控制、配置下发、测试
  console/               Qt 6.8.3 管理端（qmake + qml.qrc）
  deploy/                Dockerfile、compose、systemd、Windows 安装脚本、Nginx、证书与备份脚本
  scripts/               build.ps1 / run-local.ps1 / test.ps1 / ci.sh
  docs/                  部署手册、运维手册、故障排查指南
```

## 测试与验证

```powershell
# Go 单元/集成测试（SQLite 临时库自动创建，无需外部依赖）
pwsh -NoProfile -File hwm\prod\scripts\test.ps1

# 全链路冒烟（Go 服务端 + 真实 Go Agent + Qt6 管理端自动切页/命令/审计）
pwsh -NoProfile -File hwm\prod\scripts\run-local.ps1 -Smoke
```

## 文档索引

- [部署手册](docs/DEPLOYMENT.md)
- [运维手册](docs/OPERATIONS.md)
- [故障排查指南](docs/TROUBLESHOOTING.md)
- [UI 设计规范](docs/UI_DESIGN.md)
- 环境变量模板：[.env.example](.env.example)

## 安全与权限

- 生产护栏：非回环监听必须配 TLS 与 `HWM_MGMT_TOKEN`，且强制 `HWM_AUDIT_HMAC_KEY`；`/metrics` 与管理口共享令牌保护。
- 编号迁移：`internal/store/migrations/*.sql` 按版本号执行并记录于 `schema_migrations`（v1 为基础表结构，v2 为用户与会话）。
- RBAC：`HWM_AUTH_MODE=auto` 时生产模式自动启用用户会话（viewer/operator/admin 三角色与权限点），本机回环仍免登录；`POST /api/v1/auth/login` 获取会话令牌，`/api/v1/users` 管理用户，`POST /api/v1/auth/change-password` 改密。管理端启动时调用 `/api/v1/auth/me`，401 时弹出登录框并按权限隐藏导航；`Ctrl+Shift+L` 退出登录。
- 高危命令门禁：`command.danger_patterns` 正则黑名单 + `command.danger_confirm_required`，服务端与 Agent 双侧兜底；命中需 `cmd.exec_danger` 权限与 `confirm_danger: true` 二次确认。

## 当前边界

已实现生产使用核心链路；以下能力仍作为后续迭代（接口与数据模型已预留扩展位）：

- 文件传输、定时任务调度、双人复核审批流；
- 管理端用户管理界面与自动升级（用户管理、改密 API 已提供，管理端登录/权限显隐已接入）；
- 生产环境建议通过 Nginx/网关终止 TLS，或直接配置 `HWM_TLS_CERT/HWM_TLS_KEY`；Agent 使用每节点专属令牌认证。
