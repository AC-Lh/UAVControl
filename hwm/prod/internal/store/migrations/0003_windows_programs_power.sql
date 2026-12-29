-- v3：需求收敛为 Windows 主机管理 + Agent 挂载程序 + 电源控制（关机/重启/WoL）
-- 保留 v1/v2 旧表以兼容已有库文件，业务逻辑不再使用 systemd 系统服务模型。

ALTER TABLE nodes ADD COLUMN mac TEXT NOT NULL DEFAULT '';
ALTER TABLE nodes ADD COLUMN wol_enabled INTEGER NOT NULL DEFAULT 0;
ALTER TABLE nodes ADD COLUMN power_state TEXT NOT NULL DEFAULT 'unknown';

CREATE TABLE IF NOT EXISTS managed_programs (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    label TEXT NOT NULL DEFAULT '',
    exe TEXT NOT NULL,
    args TEXT NOT NULL DEFAULT '',
    work_dir TEXT NOT NULL DEFAULT '',
    desired TEXT NOT NULL DEFAULT 'running',
    restart_policy TEXT NOT NULL DEFAULT 'always',
    status TEXT NOT NULL DEFAULT 'unknown',
    pid INTEGER NOT NULL DEFAULT 0,
    started_at INTEGER NOT NULL DEFAULT 0,
    last_action TEXT NOT NULL DEFAULT '',
    last_action_at INTEGER NOT NULL DEFAULT 0,
    last_result TEXT NOT NULL DEFAULT '',
    updated_at TEXT NOT NULL,
    PRIMARY KEY(node_id, name)
);

CREATE TABLE IF NOT EXISTS power_events (
    id INTEGER PRIMARY KEY,
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    action TEXT NOT NULL,
    actor TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending',
    detail TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_power_events_node_ts ON power_events(node_id, created_at DESC);
