CREATE TABLE IF NOT EXISTS schema_migrations (
    version INT PRIMARY KEY,
    applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS users (
    id BIGSERIAL PRIMARY KEY,
    username TEXT UNIQUE NOT NULL,
    password_hash TEXT NOT NULL,
    salt TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'viewer',
    status TEXT NOT NULL DEFAULT 'active',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_login TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS sessions (
    token_hash TEXT PRIMARY KEY,
    user_id BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sessions_expires ON sessions(expires_at);

CREATE TABLE IF NOT EXISTS enrollment_tokens (
    id TEXT PRIMARY KEY,
    token_hash TEXT UNIQUE NOT NULL,
    group_name TEXT NOT NULL DEFAULT '未分组',
    node_type TEXT NOT NULL DEFAULT 'host',
    note TEXT NOT NULL DEFAULT '',
    auto_approve BOOLEAN NOT NULL DEFAULT FALSE,
    created_by TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at TIMESTAMPTZ NOT NULL,
    used_at TIMESTAMPTZ,
    used_by TEXT,
    revoked BOOLEAN NOT NULL DEFAULT FALSE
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
    last_seen TIMESTAMPTZ,
    enrolled_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    approved_at TIMESTAMPTZ,
    approved_by TEXT,
    policy_version INT NOT NULL DEFAULT 0,
    policy_hash TEXT NOT NULL DEFAULT '',
    agent_token_hash TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS metrics (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    ts TIMESTAMPTZ NOT NULL DEFAULT now(),
    cpu_pct DOUBLE PRECISION DEFAULT 0,
    mem_pct DOUBLE PRECISION DEFAULT 0,
    disk_pct DOUBLE PRECISION DEFAULT 0,
    net_rx_bps DOUBLE PRECISION DEFAULT 0,
    net_tx_bps DOUBLE PRECISION DEFAULT 0,
    load1 DOUBLE PRECISION DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_metrics_node_ts ON metrics(node_id, ts DESC);

CREATE TABLE IF NOT EXISTS processes (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    pid INT NOT NULL DEFAULT 0,
    name TEXT NOT NULL DEFAULT '',
    exe TEXT NOT NULL DEFAULT '',
    cmdline TEXT NOT NULL DEFAULT '',
    cpu_pct DOUBLE PRECISION NOT NULL DEFAULT 0,
    mem_mb DOUBLE PRECISION NOT NULL DEFAULT 0,
    username TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_processes_node ON processes(node_id);

CREATE TABLE IF NOT EXISTS services (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'unknown',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY(node_id, name)
);

CREATE TABLE IF NOT EXISTS service_targets (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'unknown',
    last_action TEXT NOT NULL DEFAULT '',
    last_action_at BIGINT NOT NULL DEFAULT 0,
    last_result TEXT NOT NULL DEFAULT '',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY(node_id, name)
);

CREATE TABLE IF NOT EXISTS node_service_config (
    node_id TEXT PRIMARY KEY REFERENCES nodes(id) ON DELETE CASCADE,
    auto_reconcile BOOLEAN NOT NULL DEFAULT TRUE,
    interval_sec INT NOT NULL DEFAULT 15,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS managed_services (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    label TEXT NOT NULL DEFAULT '',
    desired TEXT NOT NULL DEFAULT 'running',
    restart_policy TEXT NOT NULL DEFAULT 'always',
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY(node_id, name)
);

CREATE TABLE IF NOT EXISTS commands (
    id TEXT PRIMARY KEY,
    batch_id TEXT,
    trace_id TEXT,
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    shell TEXT NOT NULL DEFAULT 'bash',
    content TEXT NOT NULL,
    timeout_sec INT NOT NULL DEFAULT 60,
    status TEXT NOT NULL DEFAULT 'pending',
    exit_code INT,
    output TEXT NOT NULL DEFAULT '',
    output_bytes BIGINT NOT NULL DEFAULT 0,
    truncated BOOLEAN NOT NULL DEFAULT FALSE,
    cancel_requested BOOLEAN NOT NULL DEFAULT FALSE,
    created_by TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    started_at TIMESTAMPTZ,
    finished_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_commands_created ON commands(created_at DESC);

CREATE TABLE IF NOT EXISTS tasks (
    id BIGSERIAL PRIMARY KEY,
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    kind TEXT NOT NULL,
    payload TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending',
    result TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    dispatched_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_tasks_node_status ON tasks(node_id, status);

CREATE TABLE IF NOT EXISTS config_files (
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    path TEXT NOT NULL,
    content TEXT NOT NULL,
    sha256 TEXT NOT NULL,
    version INT NOT NULL DEFAULT 1,
    status TEXT NOT NULL DEFAULT 'pending',
    updated_by TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY(node_id, path)
);

CREATE TABLE IF NOT EXISTS config_versions (
    id BIGSERIAL PRIMARY KEY,
    node_id TEXT NOT NULL REFERENCES nodes(id) ON DELETE CASCADE,
    path TEXT NOT NULL,
    content TEXT NOT NULL,
    sha256 TEXT NOT NULL DEFAULT '',
    version INT NOT NULL,
    created_by TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_config_versions ON config_versions(node_id, path, version DESC);

CREATE TABLE IF NOT EXISTS policies (
    scope_type TEXT NOT NULL,
    scope_id TEXT NOT NULL,
    schema_version INT NOT NULL,
    config TEXT NOT NULL,
    version INT NOT NULL,
    updated_by TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY(scope_type, scope_id)
);

CREATE TABLE IF NOT EXISTS policy_versions (
    id BIGSERIAL PRIMARY KEY,
    scope_type TEXT,
    scope_id TEXT,
    version INT,
    schema_version INT,
    config TEXT,
    sha256 TEXT,
    created_by TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS audit_logs (
    id BIGSERIAL PRIMARY KEY,
    ts TIMESTAMPTZ NOT NULL DEFAULT now(),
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
    id BIGSERIAL PRIMARY KEY,
    ts TIMESTAMPTZ NOT NULL DEFAULT now(),
    head_hash TEXT,
    count INT
);

CREATE TABLE IF NOT EXISTS alerts (
    id TEXT PRIMARY KEY,
    node_id TEXT REFERENCES nodes(id) ON DELETE CASCADE,
    kind TEXT,
    severity TEXT,
    title TEXT,
    status TEXT NOT NULL DEFAULT 'firing',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    acked_by TEXT,
    acked_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS idempotency (
    scope TEXT NOT NULL,
    key TEXT NOT NULL,
    response TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY(scope, key)
);
