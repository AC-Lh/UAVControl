# HWM 运维手册（SQLite + 双端口）

## 1. 访问模型与管理口保护

当前版本没有账号、角色、登录会话或密码锁定功能，也不要尝试调用已删除的 `/api/v1/auth/*`、`/api/v1/users` 接口（均返回 404）。

访问边界完全由两个端口和可选令牌决定：

- **管理口**（默认 `127.0.0.1:18444`）：只提供管理 API 与 `/metrics`。只绑本机回环时任何本机进程都能调用，因此**只允许可信用户在运行服务端的本机操作 Console**。管理口监听非回环地址时服务端强制要求 `HWM_MGMT_TOKEN`（Console 侧用 `HWM_API_TOKEN` 携带）。
- **Agent 口**（默认 `18443`）：只提供 `/api/v1/agent/*` 和 `/healthz`。除注册接口使用一次性注册令牌外，所有 Agent 接口都校验节点专属的 `agent_token`，并强制校验请求中的 `node_id` 与令牌所属节点一致（防止 A 机器冒写 B 机器数据）。

因此日常运维的第一条安全纪律是：**管理口永远优先放在本机回环（或 SSH 隧道），不要把无用户体系的管理 API 直接暴露到不可信网络。** Agent 以 root/管理员权限执行任务时，命令与配置下发能力等价于目标机高权限。

## 2. 节点纳管流程

1. 在「节点纳管」页面选择分组、节点类型（`host` 或 `workstation`）、有效期、是否自动批准，点击生成令牌。明文令牌只显示一次，及时复制。
2. 在目标机用安装脚本（见部署手册）安装 Agent，`--server` 填服务端 **Agent 口** 地址。注册令牌只能成功使用一次。
3. 未开启自动批准的节点进入 `pending`（待审批）状态，在「节点纳管」点击「批准」后，Agent 下一次心跳转为在线。
4. 节点动作说明：
   - 禁用（`disable`）：节点变 `disabled`，立即拒绝其心跳与任务请求；启用（`enable`）后恢复为离线，等下次心跳上线。
   - 拒绝（`reject`）：待审批节点拒绝接入。
   - 删除（`delete`）：删除节点及其关联的指标、进程、服务、任务、配置、命令记录（受外键级联约束），审计日志保留。删除同名节点后才可以重新用同名注册。

## 3. 监控与告警

- 指标：CPU、内存、磁盘、网络收发速率、负载，随心跳上报（默认 2 秒，可用 Agent `--interval` 调整）。
- 离线判定：超过策略 `agent.heartbeat_timeout_sec`（默认 15s）无心跳，后台巡检将节点置为 `offline` 并产生 `node_offline` 严重告警。
- 告警阈值：来自策略 `alert.*`（如 CPU/内存/磁盘百分比阈值）。
- 告警状态的真实语义（重要）：
  - `firing`（触发中）：未恢复且未人工知悉，计入总览 `alerts_firing`、侧栏告警徽标和总览告警卡片。
  - `acked`（已知悉）：已人工点「知悉」。**注意：若触发条件（如 CPU 超阈值）仍然存在，心跳侧仍把它视为未恢复条件，但当前总览的 `alerts_firing` 计数与总览卡片只统计 `firing`，不再包含 `acked`。** 因此不要把「知悉」当作故障已消除；在「告警中心」列表核对 `已知悉` 记录确认现场。
  - `resolved`（已恢复）：条件恢复正常后由心跳自动转为恢复。

## 4. 命令与服务操作

- 远程命令：支持 bash/cmd/powershell（具体可用 shell 受策略 `command.shell_allow` 限制）；单命令输出上限约 2 MB，超长截断并标记 `truncated`；超时或取消时终止进程树。
- 幂等：创建命令可带 `Idempotency-Key` 请求头，重复提交返回同一批命令，不会重复下发。
- 服务操作：支持 start/stop/restart；保护名单服务（`hwm-agent` 等）在服务端与 Agent 双重拒绝。
- 结束进程：管理端需二次点击确认；保护名单进程（如系统关键进程）拒绝；Linux 默认 TERM、`force=true` 时补 KILL，Windows 下 `Terminate` 本身为强制终止。注意 Agent 执行时按 PID 终止，若目标进程退出后 PID 被复用存在误伤风险，操作前确认进程名与快照时效。
- 结果确认：管理端对服务启停与结束进程显示「已下发」表示任务已受理并入队，最终结果取决于 Agent 拉取执行后的回报。重要操作后请结合「节点管理 → 服务状态/进程列表」刷新结果与「审计日志」「任务详情」确认。
- 受管服务：按节点独立维护的期望态清单，Agent 按周期自动巡检纠正，详见第 6 节。
- 审计：操作日志中的操作者字段，本机管理端发起的操作记为 `local`，Agent 自动/执行相关动作记为 `agent:<节点名>` 或 `system`。

## 5. 配置下发与漂移

- 入口：「配置下发」页面或 `POST /api/v1/nodes/{id}/configs`（参数：`path`、`content`、可选 `restart_service`、`base_sha256`）。
- 读取配置：「读取配置」调用 `POST /api/v1/nodes/{id}/configs/read` 创建 `config_read` 任务，Agent 读取 `--allowed-root` 内文件回报内容并落为「观测快照」（`config_observed`）。管理端轮询 `GET /api/v1/tasks/{id}` 获取结果（任务正文只在需要时从观测快照回填，`tasks.result` 本身不长期保存大正文）。
- 表单与文本模式：支持把 JSON、YAML、INI/TOML 与键值对配置解析为字段表单，也可随时切回文本编辑。JSON 表单回写会按标准格式重新序列化（键序/空白可能规范化），对格式敏感的严格文本配置建议用文本模式编辑并核对差异预览。
- 服务档案：「服务档案」下拉提供内置模板（如 `vision`、`srt-relay` 等）的路径、重启服务名与字段中文说明。注意内置档案主要面向树莓派/Linux 业务服务（路径如 `/etc/default/...`），**当前下拉不会按节点操作系统类型自动过滤**，在 Windows 工作站上选档案后请核对并改成该机器的真实路径。
- 保存前校验：整数范围、枚举选项、必填项、JSON 语法、本机允许的根路径等本地校验失败会阻止提交并红字提示。跨服务关联校验（字段联动一致性）的 `warnings` 是**提示性告警，不会阻止下发**，而且是在提交后随结果返回；涉及多个文件互相配合的参数，保存后请再点「读取配置」核对实际落盘内容。
- 差异对比与版本：修改实时显示行级 diff（新增/删除行）。每次保存产生新版本写入 `config_versions`。回滚用 `POST /api/v1/configs/rollback`（`node_id`、`path`、`version`）以历史内容重新下发为一个新版本，走同样的备份/写入/重启流程。
- 写入安全：仅允许写入 Agent `--allowed-root` 内的非符号链接真实路径；写入前按 `configpush.backup_keep` 轮转旧文件备份（`*.hwm.bak.*`），临时文件写入后原子替换并校验 SHA-256。
- 重启失败处理：Agent 写入并重启指定服务失败时会尝试恢复原文件并重启服务、回报回滚结果（`rolled_back`）；请结合任务详情确认回滚是否成功。
- 状态说明：`pending`（待应用）、`applied`（已应用）、`drift`（已漂移：节点文件哈希与期望不一致）、`observed`（仅读取过现状、未下发过）、`missing`（文件缺失）、`failed`（失败）、`rolled_back`（已回滚）。
  提示：当前列表中 `status` 与布尔字段 `drift` 的计算口径不完全一致（一个含观测快照对比），遇到「状态显示已漂移但顶部漂移计数为 0」时，以「读取配置」拉到的节点实际文件内容为准判断。
- 限制：内容上限 1 MB；路径上限 512 字符；`restart_service` 不能填保护名单服务（如 `hwm-agent`），否则服务端拒绝。`hwm-agent` 自身配置改动请按部署手册在主机上手工改并重启服务。

## 6. 下行策略与受管服务

### 策略作用域与覆盖

- 三级作用域：全局 → 分组 → 节点，逐级覆盖；策略带 `schema_version`、版本号与内容哈希。
- 管理端「下行策略」顶部切换作用域。分组/节点编辑区显示的是**合并后的生效策略**，保存时只把与上级的差异写入当前层覆盖；需要恢复继承上级值时用「移除覆盖」（DeepMerge 语义，单纯删字段不会取消继承）。
- 乐观锁：保存携带 `base_version`，版本已被他人改动时返回 409，管理端重新加载最新版本后再确认保存。
- 移除覆盖：`DELETE /api/v1/policies/{group|node}/{id}` 删除该层覆盖并恢复继承；全局策略不可删除。首次创建分组/节点覆盖时 `base_version` 传 0。
- 硬约束：`upgrade.signature_required` 固定为 true；`configpush.allow_symlink_target` 不可配置。`downlink.enabled=false` 时策略同步、取消和紧急恢复仍可用。
- 生效时间：在线节点在下一次心跳（默认约 2s）收到新策略并回报版本/哈希，节点详情显示「已同步/待同步」。
- 版本记录：「下行策略」左侧展示当前作用域最近版本；需要回滚时调用 `POST /api/v1/policies/{scope}/{id}/rollback`（body `{"version": N}`），全局作用域为 `global/global`。

### 下行视频/下行数据参数

- `downlink.video`：`enabled`、`protocol`（udp/rtp/tcp）、`host`、`port`、`path`、`codec`（h264/h265/mjpeg）、`bitrate_kbps`、`fps`、`start_command`、`stop_command`。
- `downlink.data`：`enabled`、`protocol`（tcp/udp/ws）、`host`、`port`、`path`、`interval_ms`、`start_command`、`stop_command`。
- 表单编辑实时同步到 JSON；`start_command`/`stop_command` 留空时服务端自动生成默认 `hwm-downlink ...` 命令。
- 使用方式：「远程命令」选中节点后自动加载生效策略，点「启动/停止/状态」把命令填入命令框，确认 Shell 后执行，输出与退出码回显并写审计。

### 受管服务（按节点独立配置）

用节点维度的声明式清单管理指定服务，不随策略继承，多台机器互不影响（存于 `managed_services` 与 `node_service_config` 表）。

管理入口：「节点管理」选中机器后，在右侧「受管服务」面板操作：

- 「添加」填写服务名、显示名、期望状态与重启策略；
- 点击某行名称打开编辑弹窗修改期望状态、重启策略、自动纠正开关或移除服务；
- 每行可直接点「重启 / 停止 / 启动」即时干预。

接口：`PUT /api/v1/nodes/{id}/managed-services` 整体替换该节点清单：

```json
{
  "auto_reconcile": true,
  "interval_sec": 15,
  "manage": [
    { "name": "hwm-groundstation", "label": "地面站主服务", "desired": "running", "restart_policy": "always" },
    { "name": "cups", "label": "打印服务", "desired": "stopped", "restart_policy": "always" }
  ]
}
```

字段与执行语义：

- `name`：系统服务名（Windows 服务 Name / systemd unit 去掉 `.service` 后缀），匹配 `^[A-Za-z0-9_.@-]{1,128}$`，不能是保护名单服务；同节点不可重复，最多 50 个。
- `desired`：`running` 或 `stopped`；`restart_policy`：`always`（偏离就纠正）、`on-failure`（仅 failed 拉起）、`never`（只观察）。
- `auto_reconcile: false` 时只采集状态不自动纠正（手动点「巡检」仍会执行一轮）；`interval_sec` 范围 5–300 秒，默认 15。
- 防抖：同一服务两次自动纠正间隔不小于 20 秒，避免反复拉起故障服务；手动「巡检」不受冷却限制。
- 注意：若清单仍声明 `desired=running` 且 `restart_policy=always`，手动把服务停掉后下一轮巡检会再把它拉起；要长期停机先改清单。
- 立即巡检：`POST /api/v1/nodes/{id}/services/reconcile` 下发 `service_reconcile` 任务；节点未配置受管服务时返回 409。

## 7. 审计与合规

- 审计记录只追加写入 `audit_logs`。链式哈希：默认 `SHA-256(prev_hash + 规范化字段)`；设置了 `HWM_AUDIT_HMAC_KEY` 时使用 HMAC-SHA256。服务端定期写入锚点（`audit_anchors`）。
- 校验：管理端「审计日志 → 校验审计链」或请求 `GET /api/v1/audit-logs/verify`；若 `ok=false` 会返回首个断点 `broken_id`。
- 导出：`GET /api/v1/audit-logs/export?format=csv|json`；CSV 已做公式注入字符转义。
- 局限提醒：当前管理操作的操作者统一记为 `local`（本机免登录），审计能证明「发生过什么、记录有没有被改」，但不能区分操作者个人身份。
- 日常要求：每日执行 SQLite 备份（见部署手册第 9 节）；定期导出审计到独立存储；重要操作保留人工变更单。

## 8. 日志与指标

- 服务端日志：`HWM_LOG_FILE` 指定路径，JSON 行格式，10MB×5 自动轮转；systemd 下也可看 `journalctl -u hwm-server`。
- Agent 日志：`HWM_AGENT_LOG`（默认 `/var/log/hwm/hwm-agent.log` 或安装目录下 `logs/hwm-agent.log`）。
- 服务端请求日志关键字段：`request_id`、`method`、`path`、`status`、`duration_ms`、`client`、`user`（管理端请求为 `local`）。
- Prometheus 指标只在管理口 `/metrics` 提供。当前暴露的主要指标：
  - `hwm_requests_total`、`hwm_request_errors_total`、`hwm_rate_limited_total`
  - `hwm_commands_created_total`、`hwm_configs_applied_total`、`hwm_policy_updates_total`
  - `hwm_nodes_online`、`hwm_nodes_total`、`hwm_alerts_firing`、`hwm_audit_records`、`hwm_uptime_seconds`
- 建议监控告警：`hwm_nodes_online` 突降、`hwm_request_errors_total` 增长、磁盘可用空间过低、`/healthz` 非 200 或 `db=false`。`/metrics` 不要直接暴露公网。

## 9. 日常巡检清单

- 检查本机 `curl http://127.0.0.1:18444/healthz` 与 Agent 口 `http://127.0.0.1:18443/healthz` 均返回 200 且 `db=true`。
- 打开管理端「运行总览」确认在线节点数符合预期、无未处理的活跃故障（同时留意已 `acked` 未恢复的告警）。
- 检查「节点纳管」中的待审批节点；处理长期离线节点。
- 在「审计日志」执行一次审计链校验，确认通过。
- 确认备份任务有生成新的 `hwm-*.db` 文件，定期做恢复演练。
- 检查 TLS 证书有效期（建议提前 30 天更换）与服务端/Agent 日志是否有持续报错。

## 10. 安全加固清单

- 保持管理口在 `127.0.0.1:18444`（本机用或 SSH 隧道）；确需非回环监听时强制配强随机 `HWM_MGMT_TOKEN` + HTTPS，防火墙只放行管理机来源 IP。
- Agent 口对外提供跨机器服务时使用 HTTPS（原生 TLS 或 Nginx 443 TLS 反代），禁止公网明文 HTTP；Nginx 只反代 `/api/v1/agent/`，不反代管理 API 和 `/metrics`。
- 保护 `HWM_AUDIT_HMAC_KEY` 与服务端/Agent 的 `.env` 文件权限（含注册令牌与 HMAC 密钥）：Linux `0600/0640`、Windows 限 SYSTEM/Administrators。
- 把 `HWM_ALLOWED_ROOTS` 收窄到业务配置目录，不要把整个 `/` 或 `C:\` 设为允许根目录。
- 注册令牌设置合理有效期与次数（默认单次使用），泄露或不用时在「节点纳管」撤销。
- 定期升级 Go、SQLite 驱动与 Qt 依赖并重新构建测试；分发 Console 安装包走可信渠道。

## 11. 常见变更操作

### 修改或回滚策略
「下行策略」选作用域与目标 → 编辑 → 保存 → 确认版本号递增。回滚调用 `POST /api/v1/policies/{scope}/{id}/rollback`（body `{"version": N}`）。节点在下次心跳自动同步。

### 更换服务端 TLS 证书
替换证书文件 → 重启服务端（`systemctl restart hwm-server` 或重启 Windows `HWM Server` 计划任务；Nginx 模式 `nginx -s reload`）→ 用 `curl --cacert ca.crt https://.../healthz` 确认证书链 → 若根 CA 没变，Agent 无需改动。

### 迁移或重装 Agent
先在管理端删除或禁用旧节点（或换一个新节点名），生成新注册令牌，在目标机重跑安装脚本。保留原 `data-dir` 会沿用已存的 `agent_token`（若服务端该节点已删，旧令牌失效，需要删 `data-dir/agent.json` 或换新 data-dir 重新注册）。
