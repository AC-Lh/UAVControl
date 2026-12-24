# HWM 生产运维手册

## 1. 账号与权限

| 角色 | 权限 |
|---|---|
| 超级管理员 admin | 全部操作：用户、注册令牌、节点审批/启停/删除、策略修改/回滚、命令、服务、进程、配置下发 |
| 运维操作员 operator | 查看全部 + 命令执行、服务启停/重启、结束进程、配置下发、告警知悉；不能管理用户/令牌/策略 |
| 只读观察员 viewer | 仅查看与导出 |

- 初始账号在数据库首次初始化时创建；通过环境变量 `HWM_ADMIN_PASSWORD` 等预设口令。
- 修改口令：`POST /api/v1/auth/change-password`（body：`old_password`、`new_password`，至少 8 位），修改后该用户全部会话失效。
- 会话默认 12 小时，过期或账号禁用后立即失效。
- 登录失败 10 次锁定 5 分钟（可配）。

## 2. 节点纳管流程

1. 管理员进入「节点纳管」→ 选择分组、类型、有效期、是否需要审批 → 生成令牌（只显示一次）。
2. 在目标主机执行 Agent 安装命令（见部署手册），令牌仅可使用一次。
3. 如令牌未开启自动批准，节点进入“待审批”，管理员点击“批准”后 Agent 下一次心跳上线。
4. 禁用节点会立即拒绝 Agent 心跳与任务；启用后恢复。删除节点会清理其指标/进程/服务/任务/配置/命令记录（审计保留）。

## 3. 监控与告警

- 指标：CPU/内存/磁盘/网络/负载，心跳默认 2s；15s 无心跳判离线（策略 `agent.heartbeat_timeout_sec`）。
- 告警阈值来自全局/分组/节点三级策略 `alert.*`（CPU、内存、磁盘、离线等）。
- 告警状态：`firing` → `acked`（知悉）→ `resolved`（自动恢复）；知悉后再次超阈值不会重复创建。
- 节点离线超过 `heartbeat_timeout_sec` 自动置离线并产生 `node_offline` 严重告警。

## 4. 命令与服务操作

- 远程命令：支持 bash/cmd/powershell（受策略 `command.shell_allow` 限制）；输出上限 2 MB；超时自动终止进程树；取消命令后 Agent 轮询状态并杀进程树。
- 幂等：创建命令带 `Idempotency-Key`，重复提交返回同一批命令。
- 服务操作：支持 start/stop/restart；`hwm-agent` 等保护名单服务前后端双重拒绝。
- 受管服务：按节点独立配置受管清单（不随策略继承），Agent 按该节点的巡检周期检查实际状态，偏离期望态时按 `restart_policy` 自动启停；节点详情「受管服务」面板展示本节点的期望态、实际态与最近一次纠正结果，支持添加、编辑、移除与「巡检」立即触发。详见第 6 节。
- 结束进程：管理端需二次点击确认；保护名单进程拒绝；默认 TERM，`force=true` 才 KILL。
- 所有操作写入审计日志，含操作者、目标、结果、trace_id。

## 5. 配置下发与漂移

- 入口：「配置下发」页面或 `POST /api/v1/nodes/{id}/configs`（path + content + 可选 restart_service）。
- 读取现有配置：管理端「读取配置」调用 `POST /api/v1/nodes/{id}/configs/read`（path），Agent 读取 `--allowed-root` 内文件并回报内容；管理端轮询 `GET /api/v1/tasks/{id}` 获取结果。点击「配置清单」记录也会自动填充节点与路径并重新读取。
- 结构化表单：读取配置后自动识别 JSON、YAML、INI/TOML 与通用键值对格式并解析为字段表单，支持按字段编辑；JSON 支持嵌套对象与数组（数组以 JSON 值编辑），行式配置保留注释、缩进、引号与行顺序，数字与布尔字段使用对应输入控件。可随时切换到「文本编辑」直接改原文，再切回表单会重新解析。
- 服务配置档案：`GET /api/v1/service-profiles` 返回内置档案（`vision_service`、`srt-relay`、`mavlink-router`、`mediamtx`），包含默认配置文件路径与字段描述（中文标签、分组、类型、整数范围、枚举选项、说明、默认值）。管理端「服务档案」下拉选择后自动填入路径与重启服务名，表单按档案渲染中文标签、说明与下拉控件；未在档案中的字段仍按原样显示。节点详情受管服务编辑弹窗对有档案的服务提供「编辑配置文件」入口，直接跳到配置页并读取该服务的默认配置文件。
- 保存前校验：表单与文本模式保存前都会校验，整数必须为整数且在档案范围内、枚举值必须在选项内、必填字段不能为空；内容为 JSON 时先做语法校验。校验失败会阻止保存并在左栏显示红色错误提示，不会下发到节点。
- 编辑与对比：读取后原始内容保留为基线，表单或文本编辑的修改都会实时生成行级差异（新增行、删除行与行号）；未读取过现有文件时以空内容为基线。
- 版本历史与回滚：每次保存都会把内容写入 `config_versions`（每个节点每个文件保留最近 20 个版本，含版本号、SHA-256、操作者、时间）。管理端「版本历史」面板展示版本列表，点击「回滚」需二次确认，`POST /api/v1/configs/rollback`（`node_id`、`path`、`version`）用历史内容重新下发，产生新的版本号并走相同的备份、校验与可选重启流程；`GET /api/v1/configs/versions?node_id=&path=` 查询历史。回滚成功后管理端自动重新读取文件内容。
- 自动重启服务：保存时可填写 `restart_service`（服务名，支持从节点已上报服务列表选择），Agent 在配置写入并校验成功后执行服务重启；重启失败时任务标记失败但配置已落盘，管理端会提示失败原因。
- Agent 仅允许读写启动参数 `--allowed-root` / `HWM_ALLOWED_ROOTS` 内的真实路径；拒绝符号链接与路径穿越。
- 写入流程：旧文件按 `configpush.backup_keep` 轮转备份（`*.hwm.bak.1..N`）→ 临时文件写入并 fsync → 原子替换 → SHA-256 校验。
- 状态：`pending` → `applied` / `failed`；Agent 心跳上报已托管文件哈希，内容被本地修改时状态变为 `drift` 或 `missing`。
- 注意：配置内容上限 1 MB；路径长度上限 512；保护名单服务（如 `hwm-agent`）禁止作为重启目标。

## 6. 下行策略

- 三级：全局 → 分组 → 节点，逐级覆盖；策略带 `schema_version`、版本号与哈希。
- 管理端「下行策略」顶部可切换作用域：全局 / 分组 / 节点，并选择具体分组或节点。分组与节点作用域编辑区展示的是**生效策略**（全局与上级覆盖合并后的结果），保存时只把与上级的差异写入本层覆盖，未修改字段继续继承上级；删除字段不会清除继承值（DeepMerge 语义），需要回到继承值请使用「移除覆盖」。首次保存分组/节点覆盖时 `base_version` 传 0，后端创建 v1；分组与节点目标必须真实存在。
- 保存带 `base_version` 乐观锁，冲突返回 409；管理端会重新加载最新版本。
- 移除覆盖：`DELETE /api/v1/policies/{group|node}/{id}` 删除该作用域的策略覆盖与版本记录并恢复继承上级，全局策略不可删除；PUT 与 DELETE 均仅管理员可操作。
- 版本记录：`GET /api/v1/policies` 的 `versions_by_scope` 按 `作用域/ID` 返回每个作用域最近 10 条版本，管理端左侧「版本记录」面板随当前作用域切换。
- 硬约束：`upgrade.signature_required` 固定 true；`configpush.allow_symlink_target` 不可配置；`downlink.enabled=false` 时仍允许 PolicySync/取消/紧急恢复。
- 在线节点在下一次心跳（约 2s）同步策略并回报版本与哈希；节点详情显示“策略已同步/待同步”。
- 下行视频/下行数据配置项：
  - `downlink.video`：`enabled`、`protocol`(udp/rtp/tcp)、`host`、`port`、`path`、`codec`(h264/h265/mjpeg)、`bitrate_kbps`、`fps`、`start_command`、`stop_command`；
  - `downlink.data`：`enabled`、`protocol`(tcp/udp/ws)、`host`、`port`、`path`、`interval_ms`、`start_command`、`stop_command`；
  - 管理端「下行策略」提供表单编辑并实时同步到 JSON；`start_command` / `stop_command` 留空时由服务端生成默认 `hwm-downlink ...` 命令。
- 工作机指令：管理端「远程命令」选择节点后自动调用 `GET /api/v1/nodes/{id}/policy` 获取生效配置与命令，点击「启动/停止/状态」填入命令框并执行；命令经 Agent 回显输出与退出码并写入审计。

### 受管服务与自动纠正

用「按节点独立配置的声明式清单」管理指定服务，行为接近 Docker Compose 的 `services` + `restart` 语义。
受管服务清单保存在节点维度（`managed_services` 与 `node_service_config` 表），**不随策略继承**，多台机器之间互不影响，避免不同机器的服务混淆在一起。

- 管理入口：管理端「节点管理」选中某台机器后，在右侧「受管服务」面板操作：
  - 「添加」：填写服务名、显示名、期望状态与重启策略；
  - 点击某行名称：打开编辑弹窗，可修改期望状态、重启策略、自动纠正开关，或「移除」该服务；
  - 每行保留「重启 / 停止 / 启动」即时操作。
- 接口：`PUT /api/v1/nodes/{id}/managed-services` 整体替换当前节点的受管清单，请求体：

```json
{
  "auto_reconcile": true,
  "interval_sec": 15,
  "manage": [
    { "name": "hwm-groundstation", "label": "地面站主服务", "desired": "running", "restart_policy": "always" },
    { "name": "hwm-video-relay", "label": "视频转发", "desired": "running", "restart_policy": "on-failure" },
    { "name": "cups", "label": "打印服务", "desired": "stopped", "restart_policy": "always" }
  ]
}
```

- 字段语义：
  - `name`：系统服务名（Windows 服务名 / systemd unit 名，去掉 `.service` 后缀），必须匹配 `^[A-Za-z0-9_.@-]{1,128}$`，且不能是保护名单服务；同一节点内不可重复，最多 50 个。
  - `label`：管理端显示名，留空则用 `name`。
  - `desired`：期望状态，`running` 或 `stopped`，缺省 `running`。
  - `restart_policy`：干预条件。`always` 只要实际态偏离期望态就纠正；`on-failure` 仅在服务处于 `failed` 时拉起；`never` 只观察不动作。缺省 `always`。
  - `auto_reconcile`：该节点开关，`false` 时 Agent 只采集状态不做纠正（「巡检」按钮仍会强制执行一轮）。
  - `interval_sec`：该节点巡检周期，5–300 秒，缺省 15 秒。
- 执行链路：Agent 每次心跳从响应 `managed_services` 读取**本节点**的清单 → 本地按周期只查询清单内服务状态（Windows `Get-Service -Name`，Linux `systemctl is-active`）→ 判定需要干预时执行 start/stop 并上报 `service-state` → 下一次心跳带上 `service_targets`（实际态 + 最近一次动作/时间/结果）→ 服务端落库 `service_targets`，节点详情按本节点清单合并期望态后返回。
- 防抖：同一服务两次自动纠正间隔不小于 20 秒，避免反复拉起失败服务拖垮节点；人工「巡检」不受冷却限制，可立即重试。
- 手动干预：节点详情「受管服务」每行可直接「重启 / 停止 / 启动」，由人工操作覆盖期望态；若清单仍声明 `desired=running` 且 `restart_policy=always`，下一次巡检会再次纠正，需要长期停机请先调整该节点的受管服务配置。
- 立即巡检：`POST /api/v1/nodes/{id}/services/reconcile`（管理端「巡检」按钮），下发 `service_reconcile` 任务，Agent 立即执行一轮并回传“巡检 N 个、纠正 M 个、失败 K 个”及逐项结果；节点未配置受管服务时返回 409。
- 审计：人工操作记 `service.action`，受管配置变更记 `service.config`，自动巡检记 `service.reconcile`，Agent 状态回写记 `service.state`，均带节点名与服务名。
- 与手工清单的关系：`services` 表仍保留心跳全量枚举用于展示；受管服务即使不在全量枚举结果内（例如 Windows 只取前 120 个），也允许直接操作与自动纠正。
- 迁移说明：旧版写在策略里的 `services` 段已废弃，服务端启动时会自动从已有策略中清理；受管服务请改为在对应节点上配置。

## 7. 审计与合规

- 审计日志只追加，`record_hash = SHA-256(prev_hash + 规范化字段)`；服务端每 60 秒写入签名锚点（`audit_anchors`）。
- 校验：管理端「审计日志 → 校验审计链」或 `GET /api/v1/audit-logs/verify`；返回断点 id 表示被篡改记录。
- 导出：`GET /api/v1/audit-logs/export?format=csv|json`；CSV 已做公式注入转义。
- 建议：每日备份数据库；定期导出审计归档到只写存储；对高危操作保留变更单。

## 8. 日志与指标

- 服务端日志：`HWM_LOG_FILE`（默认 `/var/log/hwm/hwm-server.log` 或 `logs/hwm-server.log`），JSON 行，10MB×5 轮转。
- Agent 日志：`HWM_AGENT_LOG`（`/var/log/hwm/hwm-agent.log` 或 Windows `logs/hwm-agent.log`）。
- 关键字段：`request_id`、`method`、`path`、`status`、`duration_ms`、`client`、`user`；Agent 日志包含 node_id/任务/错误。
- Prometheus 抓取 `/metrics`（建议仅内网/监控网段可访问）。
- 建议告警：
  - `hwm_nodes_online` 突降；
  - `hwm_request_errors_total` 增长率；
  - `hwm_auth_failures_total` / `hwm_login_locked_total` 突增；
  - `hwm_alerts_firing` 持续上升；
  - 数据库磁盘余量与连接数。

## 9. 日常巡检清单

- [ ] `/healthz` 返回 200，`db=true`，磁盘余量充足。
- [ ] 管理端登录正常，在线节点数与预期一致。
- [ ] 待审批节点及时处理；长期离线节点确认。
- [ ] 活跃告警已知悉/处理。
- [ ] 审计链校验通过，锚点持续写入。
- [ ] 备份文件生成成功，定期做恢复演练。
- [ ] 证书到期前 30 天更新（服务端/反向代理）。
- [ ] 检查服务端与 Agent 日志无持续错误。

## 10. 安全加固清单

- 修改所有默认口令，使用强口令并定期轮换。
- 公网/跨网段必须启用 HTTPS（服务端 TLS 或 Nginx），Agent/管理端配置 `HWM_CA_CERT`。
- 数据库仅监听内网/本机，使用最小权限账号与 `sslmode=require`。
- 防火墙仅放行管理端/Agent 所需端口；`/metrics`、`/healthz` 限制来源。
- 限制 `HWM_ALLOWED_ROOTS` 到最小目录，避免配置下发覆盖系统文件。
- 注册令牌短有效期、单次使用；不使用时撤销。
- 定期升级 Go 与 Qt 依赖并重新构建；关注安全公告。
- 控制台安装包通过可信渠道分发，校验 SHA-256。

## 11. 常见变更操作

### 修改策略
管理端「下行策略」顶部选择作用域（全局 / 分组 / 节点）与目标 → 编辑生效策略（表单或 JSON）→ 保存 → 确认版本递增；节点在 2s 内心跳同步。分组/节点保存后只记录与上级的差异，未修改字段继续继承上级；「移除覆盖」可删除该作用域覆盖并恢复继承。需要回滚时调用 `POST /api/v1/policies/{scope}/{id}/rollback`（body `{"version": N}`），全局为 `global/global`。

### 新增/禁用用户
管理端「用户管理」新增用户并指定角色；禁用后其会话立即失效。不能删除当前登录用户或最后一个管理员。

### 更换服务端证书
替换证书文件 → 重启服务（systemd `systemctl restart hwm-server` / 计划任务重启）→ 确认 `/healthz` 中 `tls=true` → Agent 与管理端无需变更根 CA（除非更换了根 CA）。

### 迁移/重装 Agent
在管理端删除旧节点或禁用 → 生成新令牌 → 在目标机重新安装 Agent（保留/清理 `data-dir`）。删除节点会清理该节点历史命令/配置/指标记录，审计保留。

### Windows 工作机托盘与授权
- Agent 默认以当前用户托盘程序运行并开机自启；托盘菜单可查看状态/节点/权限，打开日志与数据目录，或退出。
- 默认普通权限；需要服务启停、结束受保护进程时，右键托盘图标「以管理员身份重启（授权服务控制）」，在 Windows UAC 弹窗中手动授权。
- 无交互桌面环境使用 `install-agent.ps1 -Background` 安装为 SYSTEM 计划任务（`--no-tray`）。
- 升级旧版 SYSTEM 计划任务时以管理员身份运行安装脚本，自动迁移为托盘模式。
