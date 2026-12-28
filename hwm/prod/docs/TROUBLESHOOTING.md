# HWM 故障排查指南（SQLite + 双端口）

排查时先分清两个端口：**管理口默认 `127.0.0.1:18444`**（管理 API / Console），**Agent 口默认 `18443`**（`/api/v1/agent/*`）。绝大多数「404 / 接口不存在 / 401」问题都是把客户端指到了错的端口上。

## 1. 服务端无法启动

服务端配置不合法时通常在监听前以退出码 **2** 拒绝启动，错误原因直接打印到 stderr（或 systemd `journalctl -u hwm-server -n 50` / 日志文件）。按报错文字对号入座：

### 安全护栏拒绝启动（退出码 2）

- `管理口监听非回环地址 ... 时必须设置 HWM_MGMT_TOKEN`：
  - 原因：`HWM_MGMT_HOST` / `--mgmt-host` 被设成了 `0.0.0.0` 或内网 IP，但没有设令牌。
  - 处理：改回 `127.0.0.1`；或设置强随机 `HWM_MGMT_TOKEN` 并配 TLS 后再启动（Console 侧对应设 `HWM_API_TOKEN`）。
- `拒绝在非回环管理口使用明文 HTTP`：
  - 原因：管理口绑了非回环地址且已设令牌，但没配 `HWM_TLS_CERT`/`HWM_TLS_KEY`。
  - 处理：配置 TLS；或仅限可信内网调试显式设 `HWM_ALLOW_PLAINTEXT=1`。
- `拒绝以明文 HTTP 在 Agent 口监听非回环地址 ...`：
  - 原因：Agent 口 `--host 0.0.0.0` 未配 TLS。
  - 处理：配 `HWM_TLS_CERT`/`HWM_TLS_KEY`；或改用 Nginx 443 终止 TLS（服务端 Agent 口保持 `127.0.0.1`）；内网临时调试显式设 `HWM_ALLOW_PLAINTEXT=1`。
- `HWM_TLS_CERT 与 HWM_TLS_KEY 必须同时配置`：两个环境变量必须成对设置，只填一个会退出。

### 数据库与其它启动错误

- `数据库已迁移到 SQLite ... 不再支持 PostgreSQL`：
  - 原因：`HWM_DATABASE_URL` / `--dsn` 填了 `postgres://...` 或含 `host=` 的旧连接串。
  - 处理：改成文件路径，例如 `HWM_DATABASE_URL=/var/lib/hwm/hwm.db` 或 `D:\HWM\data\hwm.db`。
- `database open failed` 且报 `unable to open database file` / `readonly database`：
  - 原因：目标目录不存在、运行用户无写权限，或 systemd `ProtectSystem=strict` 沙箱没放行自定义 `--db-file` 目录。
  - 处理：先 `mkdir -p` 创建目录并给属主 `chown`（或 Windows `icacls`）写权限；自定义目录要加进 `hwm-server.service` 的 `ReadWritePaths` 后 `daemon-reload`。
  - 也可能是残留旧库的 `-wal`/`-shm` 权限不一致，检查同目录 `hwm.db*` 三个文件权限属主一致。
- `migrate: ...`：SQLite 文件损坏或 schema 冲突。先用 `PRAGMA integrity_check`（或拿备份库恢复）确认库文件完整，检查是否有两个 `hwm-server` 进程同时指向同一个 `.db` 文件。
- 端口被占用（`address already in use`）：分别检查 18443 与 18444（Windows `netstat -ano | findstr 1844`，Linux `ss -lntp | grep 1844`），改掉占用进程或调整 `--port` / `--mgmt-port`。注意两个端口不能配成同一个值。
- TLS 启动失败：检查证书/私钥路径匹配，确认证书链完整。可用 `openssl x509 -in server.crt -noout -text` 查看 SAN 与有效期。
- systemd 下 `WorkingDirectory` 权限：服务默认在 `/var/lib/hwm` 下运行，确认 `/var/lib/hwm` 属主为 `hwm:hwm`（安装脚本已处理；手工部署时需自己创建并 chown）。

## 2. 管理端 Console 连不上、401 或 404

- **界面所有列表为空，服务端日志大量 `GET ... status=404`**：
  - 典型原因：Console 的 `HWM_API_BASE` 指到了 Agent 口（如 `http://<IP>:18443`）。Agent 口不提供管理接口。
  - 处理：改成管理口地址。本机默认 `http://127.0.0.1:18444`；可用 `curl http://<地址>/healthz` 确认连通后再确认没指错口。
- **管理端提示令牌无效或请求返回 `401 MGMT_UNAUTHORIZED`**：
  - 原因：服务端管理口配置了 `HWM_MGMT_TOKEN`，Console 未带或带错令牌。
  - 处理：Console 启动前设置 `$env:HWM_API_TOKEN = "<与服务端 HWM_MGMT_TOKEN 完全一致>"` 后重启 Console。不要手工在 `HWM_API_TOKEN` 里加 `Bearer ` 前缀，程序会自动加。
- **远程管理连接超时/拒绝连接**：
  - 服务端 `--mgmt-host` 是否仍为 `127.0.0.1`（外部机器连不到回环地址）；
  - 防火墙是否放行管理端口（`install-server.ps1` 默认不开管理口防火墙）；
  - 若管理口走了 TLS：Console 的 `HWM_API_BASE` 必须是 `https://...`，私有 CA 需设 `HWM_CA_CERT`；若管理口仍在本机回环 `127.0.0.1:18444`，它是 HTTP 不是 HTTPS，写成 `https://` 会握手失败。
  - 若你更倾向简单方案：把管理口收回 `127.0.0.1`，在 Console 电脑用 SSH 隧道 `ssh -N -L 18444:127.0.0.1:18444 user@<服务器>` 连接。
- **双击 hwm-console.exe 提示缺少 Qt6Core.dll / libstdc++-6.dll / libgcc_s_seh-1.dll**：
  - 原因：只拷了单个 exe（windeployqt 不带 MinGW 运行库）。
  - 处理：在构建机运行 `pwsh -NoProfile -File hwm\prod\scripts\build.ps1 -PackageConsole`，分发 `hwm/prod/dist/hwm-console-windows-x64.zip` 解压运行。
- **QML 报错/白屏**：命令行设置 `QT_FORCE_STDERR_LOGGING=1` 后运行 exe，看 stderr 的 `qml` 日志。
- **页面间歇性提示连接中断后自动恢复**：看服务端日志 `http_request` 的 `status` 与 `duration_ms`。若大量 429 为 `RATE_LIMITED`（超出 `HWM_RATE_LIMIT_PER_MIN`）；若管理端跑了本机大导出请求，SQLite 单写者/单连接下短时排队属正常现象，拉长等待即可。

## 3. Agent 无法上线

先分清 Agent 日志卡在哪一步（注册 `enroll` 还是心跳 `heartbeat`）：

### 注册阶段报错

- `enroll failed: 404` 或 `接口不存在`：Agent `--server` / `HWM_SERVER` 指到了**管理口 18444**（管理口不提供 `/api/v1/agent/enroll`）。改成 Agent 口 18443 或 Nginx 的 `https://域名`。
- `拒绝以明文 HTTP 连接 ...`：Agent 侧安全检查。`--server` 非回环且是 `http://` 时默认拒绝。内网调试显式设 `HWM_AGENT_ALLOW_INSECURE_HTTP=1`（或重跑安装脚本加 `--allow-insecure-http` / `-AllowInsecureHttp`），并确认服务端 Agent 口允许明文（`HWM_ALLOW_PLAINTEXT=1` 或走回环/Nginx）。
- `enroll failed: 403 ENROLL_DENIED`：注册令牌无效、已使用、已过期或被撤销。在管理端「节点纳管」重新生成。
- `enroll failed: 409 NODE_EXISTS`：节点名已被占用。删除旧节点或换名字（注意大小写敏感策略按库内唯一约束）。
- 连接超时 / `connection refused`：
  - 服务端 Agent 口监听的是否为 `127.0.0.1`（跨机连接时须设为 `0.0.0.0` 或内网 IP）；
  - 防火墙/安全组是否放行 Agent 口；
  - 在 Agent 机器上直接测连通性：`curl -k https://<server>:18443/healthz`（配了自签 CA 就去掉 `-k` 改用 `--cacert ca.crt`），或本机 `curl http://127.0.0.1:18443/healthz`。
- TLS 报错（证书不受信任 / SAN 不匹配 / 自签证书）：检查证书 SAN 是否含 `--server` 里写的 IP 或域名，Agent 的 `HWM_CA_CERT` 是否指向签发它的 `ca.crt`，客户端系统时间是否正确（时间偏差过大会导致证书未生效/过期判断错误）。
- `Agent 未认证或令牌无效`（401 `AGENT_UNAUTHORIZED`）：注册后本地保存的 `agent_token` 与服务端不符（例如服务端删了节点或重建了库）。停 Agent，删除 `data-dir` 下的状态文件，用新注册令牌重新注册（若同名节点还在，先在管理端删旧节点）。

### 心跳阶段报错与状态异常

- `403 NODE_PENDING`：节点处于待审批状态，到管理端「节点纳管」点「批准」，批准后下一次心跳上线。
- `403 NODE_DISABLED` / `NODE_REJECTED`：节点被禁用或拒绝，在管理端启用节点，或删除后重新纳管。
- 429 `RATE_LIMITED`：单节点 Agent 请求超过每分钟限额，检查是否同机跑了多个 Agent 实例共用同一节点身份（Agent 已做单实例限制，检查是否有计划任务和托盘程序同时运行）。
- 节点显示离线但 Agent 进程在跑：心跳超时（默认策略 15 秒无心跳判离线）或网络抖动。查 Agent 日志最近心跳状态码与耗时、服务端是否在高负载写入阻塞。

### Windows 托盘与权限

- **托盘图标不显示**：确认以当前登录用户运行（非 SYSTEM 旧任务）、通知区域未折叠、日志中有启动成功记录；从旧版迁移请用管理员运行新版 `install-agent.ps1`。
- **提示已在运行**：同一用户会话只运行一个实例；退出托盘图标或在任务管理器结束 `hwm-agent.exe`。
- **服务启停/结束进程报权限不足**：托盘菜单确认当前权限；右键托盘「以管理员身份重启（授权服务控制）」确认 UAC。
- **无人值守服务器**：用 `install-agent.ps1 -Background` 安装为 SYSTEM 计划任务（无托盘）。

## 4. 命令与服务操作异常

- **SHELL_NOT_ALLOWED**：策略 `command.shell_allow` 不含该 shell（如 Windows 节点用 `cmd`/`powershell`）。
- **DOWNLINK_DISABLED**：策略 `downlink.enabled=false`，改为 true 后等待心跳同步（约 2s）。
- **NODE_OFFLINE / 节点非 online**：先恢复心跳、审批或启用节点。
- **命令一直 pending / running**：
  - 确认 Agent 在线且 `--server` 连的是 Agent 口；
  - Agent 拉取任务的接口是 `GET /api/v1/agent/tasks`，看它返回的状态码（401 为令牌问题、403 为节点状态问题）；
  - 任务超时由服务端/Agent 超时控制处理，可在管理端取消命令或检查 Agent 日志。
- **取消不立即生效**：命令运行中 Agent 每约 200ms 查一次取消标志；网络断开或进程僵死时需等待超时强制清理（进程退出最长额外等待数秒）。
- **服务操作提示成功/已下发但服务没变**：
  - 「已下发」仅代表任务入队，请稍后刷新「服务状态」或在服务端查任务详情/结果字段；
  - Windows：确认 Agent 是否已 UAC 提权、服务名用的是 `Get-Service` 的 `Name` 而非显示名；
  - Linux：确认存在 systemd（容器里可能没有）、`systemctl status <unit>` 排查；
  - 保护名单服务（`hwm-agent` 等）始终拒绝操作。
- **进程列表找不到要结束的进程**：进程快照按 CPU 排序只保留头部样本（最多约 60–120 条），低 CPU 进程可能不在快照内；进程表展示与身份匹配也不是严格的 exe+cmdline 校验，操作前核实 PID 与名称。

## 5. 配置下发与漂移

- **失败详情「路径不在 allowed_file_roots 内」/ 403 `PATH_NOT_AUTHORIZED`**：目标路径不在 Agent 允许根目录内。改 Agent `--allowed-root`/`HWM_ALLOWED_ROOTS`（多路径 Linux 用 `:`、Windows 用 `;`）并重启 Agent。若已放开仍写失败且路径在 `/home/...` 等目录，检查 `hwm-agent.service` 的 `ReadWritePaths` 沙箱写权限。
- **拒绝写入符号链接**：目标路径是符号链接，改用真实文件路径。
- **显示「已漂移」(drift)**：节点磁盘上的文件被本地修改，哈希与下发记录不一致。先点「读取配置」看真实内容，再决定以哪边为准覆盖或保留。若顶部「漂移计数」与列表徽标不一致，以「读取配置」结果为准。
- **保存成功但提示关联告警 `warnings`**：跨服务字段关联检查目前只提示不阻断，而且是在下发时生成。检查关联文件（如视觉与 SRT 端口配置）的实际落盘值是否一致，必要时重新下发关联的另一份文件。
- **状态一直 `pending`**：节点离线、未批准或禁用，或 `config_apply` 任务排队未被执行（同一路径在途任务未完成会报 409 `CONFIG_BUSY`，稍后再试）。
- **413 / 内容过大**：单配置内容上限 1 MB，请求体也受 `HWM_MAX_BODY_BYTES` 限制。
- **回滚失败**：检查目标版本号是否存在于 `config_versions`，以及节点当前是否允许下发与重启目标服务。

## 6. 策略与告警

- **保存返回 409 VERSION_CONFLICT / `VERSION_CONFLICT`**：策略版本被其他会话更新，刷新后基于最新版本再保存。
- **首次保存分组/节点策略报错**：新建覆盖时 `base_version` 必须传 0，且分组/节点目标必须真实存在。
- **400 策略校验失败**：未知字段、协议非法（如 video protocol 不在允许范围）或修改了安全硬约束（`upgrade.signature_required` 必须为 true）。
- **保存提示「无权限/403」**：当前版本已无角色限制，若仍收到 403，一般是**路径/进程/服务在保护名单内**（返回详情如 `DANGEROUS_PATH`、受保护服务），不是账号权限问题。
- **「知悉」告警后总览活跃数减少但故障还在**：当前实现 `alerts_firing` 只统计 `firing` 状态，`acked` 不再计入；请在「告警中心」按状态文本区分「已知悉」（条件可能未恢复）与「已恢复」（条件已恢复）。

## 7. 审计与 SQLite 数据库

- **审计链校验失败（`ok=false`，含 `broken_id`）**：
  - 说明记录被直接改库篡改、文件损坏，或更换了 `HWM_AUDIT_HMAC_KEY`（换密钥会让用旧密钥签的记录全部不匹配）。
  - 处理：若刚换过密钥，改回原密钥再校验；否则立即停服保护现场，从最近的 `backup-sqlite` 备份恢复，并排查数据库文件访问权限。
- **目录里出现很大的 `hwm.db-wal` 文件**：SQLite WAL 模式的正常现象。服务会在检查点（checkpoint）回收，**不要在服务运行时单独删除 `-wal` 文件**。
- **磁盘空间不足**：看 `/healthz` 的 `disk_free_mb`；清理旧日志（服务端自带 10MB×5 轮转，确认是否手工配置了外部日志重定向未轮转）、过期备份文件，或迁移更大的数据盘。
- **备份报错「备份目标文件已存在」**：`--backup` 底层用 `VACUUM INTO`，要求输出文件事先不存在。换一个带新时间戳的文件名（自带脚本已按秒生成时间戳；若同一秒内重跑两次脚本也会撞名，隔 1 秒再跑）。
- **恢复备份后节点要求重新注册**：若恢复的备份较老，之后新注册的节点不在旧库里，需要在管理端重新纳管或重新审批。恢复后若鉴权/心跳异常，核对 `nodes` 表是否存在及 Agent `data-dir` 中 node_id 是否匹配。

## 8. 性能与容量边界

- 服务端 SQLite 采用单连接串行访问：适合几十台规模的心跳/配置/命令负载。大量并发导出与高频心跳同时发生时，短时间排队正常。
- 指标历史：每个节点数据库保留最近约 300 条样本（心跳 2s 时约 10 分钟），节点详情页图表只画最近 60 个采样点且横轴按序号等距，离线时段会被画成连续折线，判断离线时长请以「最近心跳」时间为准。
- 已完成任务有保留清理机制（`PruneTasks`），审计与配置版本随时间增长，长期运行请定期归档审计与备份。
- 需要数百节点以上或多机高可用时，当前单 Server + 内嵌 SQLite 架构不是目标形态，应重新评估中心化数据库方案。

## 9. 收集诊断信息

```bash
# 1) 本机服务端两个监听口状态
curl -s http://127.0.0.1:18444/healthz
curl -s http://127.0.0.1:18443/healthz
curl -s http://127.0.0.1:18444/metrics | head -n 40

# 2) 确认两端口都没有串接口（应都返回 404）
curl -s http://127.0.0.1:18443/api/v1/overview
curl -s http://127.0.0.1:18444/api/v1/agent/tasks

# 3) 日志与进程
sudo tail -n 200 /var/log/hwm/hwm-server.log
sudo systemctl status hwm-server hwm-agent
sudo journalctl -u hwm-server -n 100 --no-pager
sudo tail -n 200 /var/log/hwm/hwm-agent.log

# 4) 检查 SQLite 文件与监听端口（不需要 psql）
ls -lh /var/lib/hwm/hwm.db*
ss -lntp | grep -E '18443|18444'
```

Windows 对应命令（PowerShell）：

```powershell
Invoke-RestMethod http://127.0.0.1:18444/healthz
Invoke-RestMethod http://127.0.0.1:18443/healthz
netstat -ano | findstr "18443 18444"
Get-ScheduledTask -TaskName "HWM Server" | Format-List State,TaskName
Get-Content "C:\HWM\logs\hwm-server.log" -Tail 100
```
