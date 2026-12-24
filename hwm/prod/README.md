# HWM 主机与工作机管理端（生产版）

生产化技术栈：**Go 1.24+（服务端 + 节点 Agent） + PostgreSQL 16 + Qt 6.8 LTS（QML 管理端）**。

本目录是对 `hwm/` 下 Python + SQLite + Qt 5.12 演示版的完整生产化替换：

- 服务端 [cmd/hwm-server](cmd/hwm-server)：REST API、RBAC、Agent 接入、策略、配置下发、审计、告警、Prometheus 指标、结构化日志、TLS、限流与登录锁定。
- 节点 Agent [cmd/hwm-agent](cmd/hwm-agent)：真实指标/进程/服务采集、命令流式执行与取消、服务启停、结束进程、配置落地与漂移上报、策略同步、节点专属 Agent 令牌；Windows 下默认以系统托盘程序运行，支持通过托盘菜单手动 UAC 提权授权服务控制。
- 下行通道工具 [cmd/hwm-downlink](cmd/hwm-downlink)：工作机端下行视频/数据通道启停与状态查询（可在策略中替换为自定义启停命令）。
- 管理端 [console](console)：Qt 6.8.3 + QML，保留原有界面与交互，支持 HTTPS 私有 CA（`HWM_CA_CERT`）；「下行策略」提供下行视频/下行数据表单配置，「远程命令」提供工作机下行指令快捷下发。
- 部署与运维：[deploy](deploy)、[docs](docs)。

## 快速开始

### 方式 A：本地联调（已有 PostgreSQL）

```powershell
# 1. 准备数据库（示例）
# createdb -h 127.0.0.1 -p 5432 -U postgres hwm

# 2. 构建 Go + Qt6，启动服务端 + 本机 Agent + 管理端
pwsh -NoProfile -File hwm\prod\scripts\build.ps1
pwsh -NoProfile -File hwm\prod\scripts\run-local.ps1 `
  -DatabaseUrl "host=127.0.0.1 port=5432 user=postgres dbname=hwm sslmode=disable"
```

首次初始化数据库时创建的账号（不再内置固定默认口令）：

| 账号 | 初始口令来源 | 角色 |
|---|---|---|
| `admin` | `HWM_ADMIN_PASSWORD`；未设置时随机生成并打印在首次启动日志 | 超级管理员 |
| `operator` | `HWM_OPERATOR_PASSWORD`；未设置时随机生成并打印 | 运维操作员 |
| `viewer` | `HWM_VIEWER_PASSWORD`；未设置时随机生成并打印 | 只读观察员 |

生产部署请通过环境变量预设强口令（compose 已要求 `HWM_ADMIN_PASSWORD` 必填），登录后立即修改。

### 方式 B：Docker Compose

```bash
cd hwm/prod/deploy
cp ../.env.example ../.env   # 修改口令与证书配置
docker compose --env-file ../.env up -d --build
```

服务端在容器内监听 `18443`，compose 默认只映射到宿主机 `127.0.0.1`；数据库使用持久化卷 `hwm_pgdata`。未配置 `HWM_TLS_CERT/HWM_TLS_KEY` 时服务端拒绝在非回环地址明文启动（仅内网调试可显式 `HWM_ALLOW_PLAINTEXT=1`）。

## 目录结构

```
prod/
  cmd/hwm-server/        Go 服务端入口（环境变量/参数、TLS、日志轮转、优雅停机）
  cmd/hwm-agent/         Go 节点 Agent 入口
  cmd/hwm-downlink/      工作机下行视频/数据通道控制工具
  internal/store/        PostgreSQL 数据访问、策略校验、审计哈希链、后台任务
  internal/server/       HTTP 路由、认证/RBAC、限流、指标、安全响应头、测试
  internal/agent/        Agent 采集、命令执行、服务/进程控制、配置下发、测试
  console/               Qt 6.8.3 管理端（qmake + qml.qrc）
  deploy/                Dockerfile、compose、systemd、Windows 安装脚本、Nginx、证书与备份脚本
  scripts/               build.ps1 / run-local.ps1 / test.ps1 / ci.sh
  docs/                  部署手册、运维手册、故障排查指南
```

## 测试与验证

```powershell
# Go 单元/集成测试（需要 PostgreSQL 测试库 hwm_test）
pwsh -NoProfile -File hwm\prod\scripts\test.ps1 `
  -TestDSN "host=127.0.0.1 port=5432 user=postgres dbname=hwm_test sslmode=disable"

# 全链路冒烟（Go 服务端 + 真实 Go Agent + Qt6 管理端自动登录/切页/命令/审计）
pwsh -NoProfile -File hwm\prod\scripts\run-local.ps1 -Smoke `
  -DatabaseUrl "host=127.0.0.1 port=5432 user=postgres dbname=hwm sslmode=disable"
```

## 文档索引

- [部署手册](docs/DEPLOYMENT.md)
- [运维手册](docs/OPERATIONS.md)
- [故障排查指南](docs/TROUBLESHOOTING.md)
- [UI 设计规范](docs/UI_DESIGN.md)
- 环境变量模板：[.env.example](.env.example)

## 当前边界

已实现生产使用核心链路；以下能力仍作为后续迭代（接口与数据模型已预留扩展位）：

- 文件传输、定时任务调度、双人复核审批流；
- 管理端自动升级与修改口令界面（口令修改 API 已提供：`POST /api/v1/auth/change-password`）；
- 生产环境建议通过 Nginx/网关终止 TLS，或直接配置 `HWM_TLS_CERT/HWM_TLS_KEY`；Agent 使用每节点专属令牌认证。
