# HWM 故障排查指南

## 1. 服务端无法启动

| 现象 | 排查 | 处理 |
|---|---|---|
| 日志 `database open failed` / `connection refused` | `pg_isready -h <host> -p <port>`；检查 `HWM_DATABASE_URL` | 启动 PostgreSQL；核对主机/端口/账号/库名；密码含特殊字符时用 URL 编码或 `HWM_DB_*` 分量 |
| `pq: SSL is not enabled on the server` | DSN 未带 `sslmode` | 本地加 `sslmode=disable`，生产加 `sslmode=require` 并启用数据库 TLS |
| `migrate: ...` | 数据库账号无建表/改表权限 | 授予 schema 权限或以 owner 连接；确认 schema 未被并发迁移 |
| 端口占用 | `netstat -ano | findstr 18443` / `ss -lntp` | 停止占用进程或修改 `HWM_PORT` |
| TLS 启动失败 | 检查 `HWM_TLS_CERT/KEY` 路径、证书链、私钥匹配 | 用 `openssl x509 -in server.crt -noout -text` 检查；重签证书 |

## 2. 登录与权限

- **401 AUTH_FAILED**：账号/口令错误或账号被禁用；查看审计 `auth.login` 的 `denied` 记录。
- **429 LOGIN_LOCKED**：同一 IP+账号连续失败达到 `HWM_LOGIN_MAX_FAIL`，等待 `HWM_LOGIN_LOCK_SEC` 或由管理员重启/调整阈值。
- **429 RATE_LIMITED**：单 IP 每分钟请求超过 `HWM_RATE_LIMIT_PER_MIN`；排查脚本/管理端轮询频率或调高阈值。
- **会话过期/被踢出**：默认 12 小时；修改口令、禁用用户会清空会话，重新登录即可。
- **403 FORBIDDEN**：角色权限不足（viewer 只读；operator 不能管理用户/令牌/策略）。核对角色或使用管理员账号。

## 3. Agent 无法上线

| 现象 | 原因 | 处理 |
|---|---|---|
| Agent 日志 `enroll failed: 403` | 注册令牌错误/过期/已使用/已撤销 | 在管理端重新生成令牌 |
| `enroll failed: 409 NODE_EXISTS` | 同名节点已存在 | 删除/重命名旧节点，或使用新节点名 |
| `enroll failed: 403 NODE_PENDING` | 节点待审批 | 管理端「节点纳管」点击“批准”，或生成令牌时选择“自动批准” |
| `heartbeat failed: 403 NODE_DISABLED/REJECTED` | 节点被禁用/拒绝 | 管理端启用节点或删除后重新纳管 |
| `Agent 未认证或令牌无效` | Agent 本地状态缺少/损坏 `agent_token` | 停止 Agent，删除 `data-dir/agent.json`，用新令牌重新注册（注意同名节点先删除） |
| 连接超时/`connection refused` | 服务端未监听、防火墙、地址错误 | 在 Agent 主机执行 `curl http://<server>:18443/healthz`；放行防火墙；检查 `HWM_SERVER` |
| TLS 证书错误 | Agent 未信任私有 CA 或证书 SAN 不含主机名 | 配置 `--ca-cert` / `HWM_CA_CERT`；重新签发包含正确 DNS/IP SAN 的证书 |
| 节点显示离线但进程在跑 | 心跳超时（默认 15s）或网络抖动 | 查看 Agent 日志与服务状态；检查系统时间与 CPU 占用 |

### Windows 托盘与权限

- **托盘图标不显示**：确认以当前登录用户运行（不是旧版 SYSTEM 计划任务）、任务栏通知区域未折叠、日志中有 `agent started`；旧版安装请以管理员身份运行新版 `install-agent.ps1` 自动迁移。
- **重复启动提示已在运行**：同一用户会话只允许一个实例；右键托盘图标选择「退出」，或在任务管理器结束 `hwm-agent.exe`。
- **服务启停/结束进程失败**：托盘菜单「权限」显示普通用户；右键托盘图标 →「以管理员身份重启（授权服务控制）」，在 Windows UAC 弹窗中手动确认；取消 UAC 则原普通权限实例继续运行。
- **无人值守/无桌面服务器**：使用 `install-agent.ps1 -Background` 安装为 SYSTEM 计划任务（无托盘，`--no-tray`）。

## 4. 管理端（Qt 6.8）

- **无法登录/提示连接中断**：确认 `HWM_API_BASE` 正确、服务端可达；HTTPS 时设置 `HWM_CA_CERT` 指向 CA 证书。
- **启动报缺少 DLL**：使用 `windeployqt` 打包后的目录运行（`scripts/build.ps1 -PackageConsole`），不要只拷贝 exe。
- **QML 报错/白屏**：用命令行运行并开启 `QT_FORCE_STDERR_LOGGING=1` 查看 `qml` 错误；确认 qrc 内 QML 与 Qt 6.8 兼容（版本无关 import）。
- **会话过期后无法操作**：重新登录即可（管理端已自动回到登录页）。
- **节点/命令页面不刷新**：检查系统时间、服务端日志 `http_request` 状态码；网络恢复后管理端会自动重试并提示“服务端连接已恢复”。

## 5. 命令与服务操作

- **SHELL_NOT_ALLOWED**：策略 `command.shell_allow` 未包含该 shell（如 Windows 节点需 `cmd`/`powershell`）。
- **DOWNLINK_DISABLED**：策略 `downlink.enabled=false`；恢复为 true（PolicySync 仍会下发）。
- **NODE_OFFLINE**：节点非 online 状态，先确认心跳/审批/禁用状态。
- **命令一直 pending/running**：Agent 是否在线并轮询任务；查看 Agent 日志与 `/api/v1/agent/tasks`；取消命令后再重试。
- **取消无效**：Agent 在命令执行期间每 ~200ms 查询 `command-status`；若 Agent 版本过旧或网络断开，等待超时终止。
- **服务操作失败**：
  - Windows：托盘模式默认普通权限，需右键托盘图标「以管理员身份重启」并确认 UAC 授权；服务名需为 `Get-Service` 的 Name（不是显示名）；查看 Agent 日志中的 PowerShell 错误。
  - Linux：确认存在 systemd（容器内无 systemd 时需使用进程方式）；`systemctl status <unit>` 排查。
  - 保护名单服务（`hwm-agent` 等）始终拒绝。
- **进程列表为空/刷新慢**：Agent 首次进程采集在后台执行，Windows 约 1–2 秒；若持续为空，检查 Agent 是否具备权限及日志。

## 6. 配置下发与漂移

| 现象 | 原因 | 处理 |
|---|---|---|
| 状态 `failed`，详情“路径不在 allowed_file_roots 内” | 目标路径不在 Agent 允许根目录 | 将目标目录加入 Agent 启动参数 `--allowed-root`/`HWM_ALLOWED_ROOTS` 并重启 Agent |
| 拒绝写入符号链接 | 目标路径是符号链接或指向允许目录外 | 使用真实文件路径，删除符号链接 |
| 状态 `drift` | 文件被本地修改，哈希与期望不一致 | 重新下发配置覆盖；排查谁修改了文件 |
| 状态 `missing` | 文件被删除 | 重新下发配置 |
| 状态一直 `pending` | 节点离线/禁用/未批准 | 检查节点状态；上线后 Agent 拉取任务并应用 |
| 下发 413 | 请求体超过 `HWM_MAX_BODY_BYTES` 或内容超过 1MB | 减小内容或调整上限（注意与 Agent 侧限制一致） |

## 7. 策略与告警

- **保存返回 409 VERSION_CONFLICT**：其他管理员已更新策略；管理端会重新加载，确认 diff 后再保存。
- **400 INVALID_POLICY**：未知段/键、类型或范围错误、关闭了安全硬约束；按返回信息修正。
- **节点策略不同步**：节点离线或 Agent 版本过旧；查看节点详情“策略 vN 待同步”，确认 Agent 心跳日志“policy synced”。
- **CPU/内存告警不触发**：检查策略 `alert.cpu_pct` 等阈值与节点实际上报；告警恢复后保留历史记录。
- **告警无法知悉**：状态可能已 `resolved`（返回 409 ALREADY_HANDLED），刷新列表即可。

## 8. 审计与数据库

- **审计链校验失败**：返回 `broken_id` 为第一处不一致记录；说明 `audit_logs` 被直接修改或数据库损坏。立即隔离数据库、从备份恢复并保留现场。
- **数据库连接耗尽/响应慢**：检查 PostgreSQL `max_connections`、慢查询、磁盘 IO；服务端默认连接池 25，可调大数据库连接数或部署多实例+连接池。
- **磁盘空间不足**：检查 `HWM_LOG_FILE` 轮转、PostgreSQL 数据增长、备份目录；`/healthz` 的 `disk_free_mb` 可用于监控。
- **备份/恢复**：`backup-postgres.sh` 使用 `pg_dump -Fc`；恢复用 `pg_restore --clean --if-exists`。恢复后验证 `/healthz`、登录、审计校验。

## 9. 性能与容量

- 指标表按节点保留最近 300 个样本（默认 5s/2s 心跳约 10–25 分钟明细）；长期历史建议扩展为分区/降采样表或接入外部时序库。
- 进程采集在 Agent 后台每 5 秒执行一次，避免阻塞心跳；Windows 进程数量多时属正常。
- 单服务端 + PostgreSQL 可支撑数百节点；更大规模可水平扩展无状态服务端 + 连接池 + Redis（后续迭代）。
- 指标抓取 `/metrics` 建议设置独立内网访问控制，避免公网暴露。

## 10. 收集诊断信息

```bash
# 服务端
curl -s http://127.0.0.1:18443/healthz
curl -s http://127.0.0.1:18443/metrics | head -40
tail -n 200 /var/log/hwm/hwm-server.log
systemctl status hwm-server

# Agent
tail -n 200 /var/log/hwm/hwm-agent.log
systemctl status hwm-agent

# 数据库
pg_isready -h 127.0.0.1 -p 5432
psql -h 127.0.0.1 -U hwm -d hwm -c "select count(*) from nodes; select count(*) from audit_logs;"
```
