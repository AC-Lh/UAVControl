CREATE TABLE IF NOT EXISTS schema_migrations (
    version INTEGER PRIMARY KEY,
    applied_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS enrollment_tokens (
    id TEXT PRIMARY KEY,
    token_hash TEXT UNIQUE NOT NULL,
    group_name TEXT NOT NULL DEFAULT '未分组',
    node_type TEXT NOT NULL DEFAULT 'host',
    note TEXT NOT NULL DEFAULT '',
    auto_approve INTEGER NOT NULL DEFAULT 0,
    created_by TEXT NOT NULL,
    created_at TEXT NOT NULL,
    expires_at TEXT NOT NULL,
    used_at TEXT,
    used_by TEXT,
    revoked INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS nodes (
    id TEXT PRIMARY KEY,
    name TEXT UNIQUE NOT NULL,
    type TEXT NOT NULL DEFAULT 'host',
    group_name TEXT NOT NULL DEFAULT '未分组',
    labels TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending',
    agent_version TEXT NOT NULL DEFAULT '0.0.0',
    os TEXT NOT NULL DEFAULT '',
    ip TEXT NOT NULL DEFAULT '127.0.0.1',
    last_seen TEXT,
    enrolled_at TEXT NOT NULL,
    approved_at TEXT,
    approved_by TEXT,
    policy_version INTEGER NOT NULL DEFAULT 0,
    policy_hash TEXT NOT NULL DEFAULT '',
    agent_token_hash TEXT NOT NULL DEFAULT '',
    allowed_roots TEXT NOT NULL DEFAULT '[]'
);

CREATE TABLE IF NOT EXISTS metrics (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    ts TEXT NOT NULL,
    cpu_pct REAL DEFAULT 0,
    mem_pct REAL DEFAULT 0,
    disk_pct REAL DEFAULT 0,
    net_rx_bps REAL DEFAULT 0,
    net_tx_bps REAL DEFAULT 0,
    load1 REAL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_metrics_node_ts ON metrics(node_id, ts DESC);

CREATE TABLE IF NOT EXISTS processes (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    pid INTEGER NOT NULL DEFAULT 0,
    name TEXT NOT NULL DEFAULT '',
    exe TEXT NOT NULL DEFAULT '',
    cmdline TEXT NOT NULL DEFAULT '',
    cpu_pct REAL NOT NULL DEFAULT 0,
    mem_mb REAL NOT NULL DEFAULT 0,
    username TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_processes_node ON processes(node_id);

CREATE TABLE IF NOT EXISTS services (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'unknown',
    updated_at TEXT NOT NULL,
    PRIMARY KEY(node_id, name)
);

CREATE TABLE IF NOT EXISTS service_targets (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'unknown',
    last_action TEXT NOT NULL DEFAULT '',
    last_action_at INTEGER NOT NULL DEFAULT 0,
    last_result TEXT NOT NULL DEFAULT '',
    updated_at TEXT NOT NULL,
    PRIMARY KEY(node_id, name)
);

CREATE TABLE IF NOT EXISTS node_service_config (
    node_id TEXT PRIMARY KEY REFERENCES nodes(id) ON DELETE CASCADE,
    auto_reconcile INTEGER NOT NULL DEFAULT 1,
    interval_sec INTEGER NOT NULL DEFAULT 15,
    updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS managed_services (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    label TEXT NOT NULL DEFAULT '',
    desired TEXT NOT NULL DEFAULT 'running',
    restart_policy TEXT NOT NULL DEFAULT 'always',
    updated_at TEXT NOT NULL,
    PRIMARY KEY(node_id, name)
);

CREATE TABLE IF NOT EXISTS commands (
    id TEXT PRIMARY KEY,
    batch_id TEXT,
    trace_id TEXT,
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    shell TEXT NOT NULL DEFAULT 'bash',
    content TEXT NOT NULL,
    timeout_sec INTEGER NOT NULL DEFAULT 60,
    status TEXT NOT NULL DEFAULT 'pending',
    exit_code INTEGER,
    output TEXT NOT NULL DEFAULT '',
    output_bytes INTEGER NOT NULL DEFAULT 0,
    truncated INTEGER NOT NULL DEFAULT 0,
    cancel_requested INTEGER NOT NULL DEFAULT 0,
    created_by TEXT,
    created_at TEXT NOT NULL,
    started_at TEXT,
    finished_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_commands_created ON commands(created_at DESC);

CREATE TABLE IF NOT EXISTS tasks (
    id INTEGER PRIMARY KEY,
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    kind TEXT NOT NULL,
    payload TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending',
    result TEXT,
    created_at TEXT NOT NULL,
    dispatched_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_tasks_node_status ON tasks(node_id, status);

CREATE TABLE IF NOT EXISTS config_files (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    path TEXT NOT NULL,
    content TEXT NOT NULL,
    sha256 TEXT NOT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    status TEXT NOT NULL DEFAULT 'pending',
    updated_by TEXT,
    updated_at TEXT NOT NULL,
    PRIMARY KEY(node_id, path)
);

CREATE TABLE IF NOT EXISTS config_versions (
    id INTEGER PRIMARY KEY,
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    path TEXT NOT NULL,
    content TEXT NOT NULL,
    sha256 TEXT NOT NULL DEFAULT '',
    version INTEGER NOT NULL,
    created_by TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_config_versions ON config_versions(node_id, path, version DESC);

-- 节点上最近一次读取到的文件现状（基线），用于与 config_files 比对漂移
CREATE TABLE IF NOT EXISTS config_observed (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    path TEXT NOT NULL,
    content TEXT NOT NULL,
    sha256 TEXT NOT NULL DEFAULT '',
    size INTEGER NOT NULL DEFAULT 0,
    observed_by TEXT NOT NULL DEFAULT '',
    observed_at TEXT NOT NULL,
    PRIMARY KEY(node_id, path)
);

CREATE TABLE IF NOT EXISTS policies (
    scope_type TEXT NOT NULL,
    scope_id TEXT NOT NULL,
    schema_version INTEGER NOT NULL,
    config TEXT NOT NULL,
    version INTEGER NOT NULL,
    updated_by TEXT,
    updated_at TEXT NOT NULL,
    PRIMARY KEY(scope_type, scope_id)
);

CREATE TABLE IF NOT EXISTS policy_versions (
    id INTEGER PRIMARY KEY,
    scope_type TEXT,
    scope_id TEXT,
    version INTEGER,
    schema_version INTEGER,
    config TEXT,
    sha256 TEXT,
    created_by TEXT,
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS audit_logs (
    id INTEGER PRIMARY KEY,
    ts TEXT NOT NULL,
    actor TEXT,
    action TEXT,
    target TEXT,
    result TEXT,
    detail TEXT,
    prev_hash TEXT,
    record_hash TEXT
);
CREATE INDEX IF NOT EXISTS idx_audit_ts ON audit_logs(ts DESC);

CREATE TABLE IF NOT EXISTS audit_anchors (
    id INTEGER PRIMARY KEY,
    ts TEXT NOT NULL,
    head_hash TEXT,
    count INTEGER
);

CREATE TABLE IF NOT EXISTS alerts (
    id TEXT PRIMARY KEY,
    node_id TEXT REFERENCES nodes(id) ON DELETE CASCADE,
    kind TEXT,
    severity TEXT,
    title TEXT,
    status TEXT NOT NULL DEFAULT 'firing',
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    acked_by TEXT,
    acked_at TEXT
);

CREATE TABLE IF NOT EXISTS idempotency (
    scope TEXT NOT NULL,
    key TEXT NOT NULL,
    response TEXT NOT NULL,
    created_at TEXT NOT NULL,
    PRIMARY KEY(scope, key)
);
