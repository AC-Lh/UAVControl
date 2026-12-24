#!/usr/bin/env python3
"""HWM 主机与工作机管理端服务端（可用版）。

在 Demo 基础上补齐了可实际使用所需的账号体系、RBAC、注册令牌与审批、
节点禁用/删除、真实 Agent 协议、进程结束、配置下发与漂移上报、审计导出。
仍使用 Python 标准库 + SQLite，便于单机/内网直接部署；生产化（Go + PostgreSQL + mTLS）
可按方案文档逐步替换。
"""
import argparse
import copy
import csv
import hashlib
import hmac
import io
import json
import logging
import logging.handlers
import os
import re
import secrets
import shutil
import signal
import sqlite3
import ssl
import sys
import threading
import time
import traceback
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

SERVER_VERSION = "0.3.0"
PROTOCOL_VERSION = 1
SCHEMA_VERSION = 1
DEFAULT_SESSION_TTL_SEC = 12 * 3600
PBKDF2_ITER = 200000
START_TIME = time.time()

LOG = logging.getLogger("hwm")
CFG = {
    "max_body_bytes": 2 * 1024 * 1024,
    "rate_limit_per_min": 1200,
    "login_max_fail": 10,
    "login_lock_sec": 300,
    "cors_origin": "",
    "session_ttl_sec": DEFAULT_SESSION_TTL_SEC,
}
METRICS_LOCK = threading.Lock()
METRICS = {
    "requests_total": 0,
    "requests_errors": 0,
    "auth_failures": 0,
    "login_locked": 0,
    "commands_created": 0,
    "configs_applied": 0,
    "policy_updates": 0,
    "rate_limited": 0,
}
RATE_LOCK = threading.Lock()
RATE_BUCKETS = {}
LOGIN_FAILS = {}

USERNAME_RE = re.compile(r"^[A-Za-z0-9_.-]{3,32}$")
NODE_NAME_RE = re.compile(r"^[A-Za-z0-9_.-]{1,64}$")
SERVICE_NAME_RE = re.compile(r"^[A-Za-z0-9_.@-]{1,128}$")
CONTROL_CHARS_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")


class PayloadTooLarge(Exception):
    pass


class BadRequest(Exception):
    pass


class JsonFormatter(logging.Formatter):
    def format(self, record):
        data = {
            "ts": time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(record.created)) + f".{int(record.msecs):03d}",
            "level": record.levelname,
            "logger": record.name,
            "message": record.getMessage(),
        }
        for key in ("event", "request_id", "method", "path", "status", "duration_ms", "client", "user"):
            val = getattr(record, key, None)
            if val is not None:
                data[key] = val
        if record.exc_info:
            data["exc"] = self.formatException(record.exc_info)
        return json.dumps(data, ensure_ascii=False)


def setup_logging(log_file="", level="INFO"):
    LOG.setLevel(getattr(logging, level.upper(), logging.INFO))
    LOG.handlers.clear()
    LOG.propagate = False
    fmt = JsonFormatter()
    stderr_handler = logging.StreamHandler(sys.stderr)
    stderr_handler.setFormatter(fmt)
    LOG.addHandler(stderr_handler)
    if log_file:
        os.makedirs(os.path.dirname(os.path.abspath(log_file)), exist_ok=True)
        file_handler = logging.handlers.RotatingFileHandler(
            log_file, maxBytes=10 * 1024 * 1024, backupCount=5, encoding="utf-8"
        )
        file_handler.setFormatter(fmt)
        LOG.addHandler(file_handler)


def load_env_file(path):
    if not path or not os.path.isfile(path):
        return
    try:
        with open(path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, value = line.split("=", 1)
                key = key.strip()
                value = value.strip().strip('"').strip("'")
                if key and key not in os.environ:
                    os.environ[key] = value
    except Exception as exc:  # noqa: BLE001
        sys.stderr.write(f"[hwm-server] 读取环境文件失败: {exc}\n")


def env_str(name, default=""):
    return os.environ.get(name, default)


def env_int(name, default, lo=None, hi=None):
    try:
        val = int(os.environ.get(name, str(default)))
    except Exception:
        val = default
    if lo is not None and val < lo:
        val = lo
    if hi is not None and val > hi:
        val = hi
    return val


def env_bool(name, default=False):
    raw = os.environ.get(name)
    if raw is None:
        return default
    return raw.strip().lower() in ("1", "true", "yes", "on")


def sanitize_text(value, max_len=128):
    if value is None:
        return ""
    text = CONTROL_CHARS_RE.sub("", str(value)).strip()
    return text[:max_len]


def check_rate_limit(client_ip):
    limit = CFG["rate_limit_per_min"]
    now = time.time()
    cutoff = now - 60.0
    with RATE_LOCK:
        bucket = RATE_BUCKETS.setdefault(client_ip, [])
        bucket[:] = [t for t in bucket if t > cutoff]
        if len(bucket) >= limit:
            return False
        bucket.append(now)
        if len(RATE_BUCKETS) > 10000:
            for ip in list(RATE_BUCKETS.keys())[:1000]:
                if not RATE_BUCKETS[ip]:
                    RATE_BUCKETS.pop(ip, None)
        return True


def login_is_locked(client_ip, username):
    key = (client_ip, (username or "").lower())
    now = time.time()
    window = CFG["login_lock_sec"]
    with RATE_LOCK:
        fails = [t for t in LOGIN_FAILS.get(key, []) if now - t < window]
        LOGIN_FAILS[key] = fails
        return len(fails) >= CFG["login_max_fail"]


def record_login_fail(client_ip, username):
    key = (client_ip, (username or "").lower())
    now = time.time()
    window = CFG["login_lock_sec"]
    with RATE_LOCK:
        fails = [t for t in LOGIN_FAILS.get(key, []) if now - t < window]
        fails.append(now)
        LOGIN_FAILS[key] = fails
        return len(fails) >= CFG["login_max_fail"]


def clear_login_fail(client_ip, username):
    key = (client_ip, (username or "").lower())
    with RATE_LOCK:
        LOGIN_FAILS.pop(key, None)


def bump_metric(name, delta=1):
    with METRICS_LOCK:
        METRICS[name] = METRICS.get(name, 0) + delta

ROLE_NAMES = {"admin": "超级管理员", "operator": "运维操作员", "viewer": "只读观察员"}
WRITE_ROLES = {"admin", "operator"}

PROTECTED_SERVICES = {"hwm-agent", "HWM Agent", "hwm-agent.exe"}
PROTECTED_PROCESSES = {
    "system", "idle", "registry", "memory compression", "csrss.exe", "wininit.exe",
    "lsass.exe", "smss.exe", "services.exe", "winlogon.exe", "hwm-agent", "hwm-agent.exe",
}

DEFAULT_POLICY = {
    "downlink": {"enabled": True, "inflight_max": 8},
    "metrics": {"interval_sec": 2},
    "agent": {"heartbeat_interval_sec": 2, "heartbeat_timeout_sec": 15},
    "proc": {"monitor_interval_sec": 10, "monitor_max_items": 20, "log_tail_lines_max": 2000},
    "command": {
        "timeout_sec_default": 60,
        "timeout_sec_max": 3600,
        "output_max_bytes": 2097152,
        "shell_allow": ["bash", "cmd", "powershell"],
    },
    "file": {"max_size_mb": 2048},
    "configpush": {"backup_keep": 3, "first_batch_count": 1, "rollout_batch_pct": [10, 100]},
    "upgrade": {"signature_required": True},
    "alert": {
        "cpu_pct": 90, "cpu_duration_sec": 300,
        "mem_pct": 90, "mem_duration_sec": 300,
        "disk_pct": 85, "offline_sec": 60, "service_down_sec": 30,
    },
}

POLICY_SCHEMA = {
    "downlink": {"enabled": bool, "inflight_max": (int, 1, 64)},
    "metrics": {"interval_sec": (int, 2, 30)},
    "agent": {"heartbeat_interval_sec": (int, 2, 30), "heartbeat_timeout_sec": (int, 6, 120)},
    "proc": {
        "monitor_interval_sec": (int, 5, 60),
        "monitor_max_items": (int, 1, 50),
        "log_tail_lines_max": (int, 100, 2000),
    },
    "command": {
        "timeout_sec_default": (int, 1, 3600),
        "timeout_sec_max": (int, 1, 3600),
        "output_max_bytes": (int, 65536, 2097152),
        "shell_allow": list,
    },
    "file": {"max_size_mb": (int, 1, 20480)},
    "configpush": {
        "backup_keep": (int, 1, 10),
        "first_batch_count": (int, 1, 20),
        "rollout_batch_pct": list,
    },
    "upgrade": {"signature_required": bool},
    "alert": {
        "cpu_pct": (int, 1, 100),
        "cpu_duration_sec": (int, 1, 3600),
        "mem_pct": (int, 1, 100),
        "mem_duration_sec": (int, 1, 3600),
        "disk_pct": (int, 1, 100),
        "offline_sec": (int, 10, 600),
        "service_down_sec": (int, 5, 600),
    },
}


def now_ts():
    return round(time.time(), 3)


def sha256_hex(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def token_hash(token):
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def hash_password(password, salt=None):
    if salt is None:
        salt = secrets.token_hex(16)
    dk = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), bytes.fromhex(salt), PBKDF2_ITER)
    return salt, dk.hex()


def verify_password(password, salt, expected):
    try:
        _, got = hash_password(password, salt)
        return hmac.compare_digest(got, expected)
    except Exception:
        return False


def deep_merge(base, override):
    out = copy.deepcopy(base)
    for k, v in (override or {}).items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = copy.deepcopy(v)
    return out


def validate_policy(cfg):
    if not isinstance(cfg, dict):
        return "策略必须是 JSON 对象"
    for section, values in cfg.items():
        if section not in POLICY_SCHEMA:
            return f"未知配置段: {section}"
        if not isinstance(values, dict):
            return f"配置段 {section} 必须是对象"
        for key, value in values.items():
            if key not in POLICY_SCHEMA[section]:
                return f"未知配置键: {section}.{key}"
            rule = POLICY_SCHEMA[section][key]
            if rule is bool:
                if not isinstance(value, bool):
                    return f"{section}.{key} 必须是布尔值"
            elif isinstance(rule, tuple):
                _, lo, hi = rule
                if isinstance(value, bool) or not isinstance(value, int):
                    return f"{section}.{key} 必须是整数"
                if value < lo or value > hi:
                    return f"{section}.{key} 超出范围 {lo}–{hi}"
            elif rule is list:
                if not isinstance(value, list):
                    return f"{section}.{key} 必须是数组"
                if key == "shell_allow" and not all(isinstance(x, str) and x for x in value):
                    return "command.shell_allow 必须是非空字符串数组"
                if key == "rollout_batch_pct" and not all(isinstance(x, int) and 1 <= x <= 100 for x in value):
                    return "configpush.rollout_batch_pct 必须是 1–100 的整数数组"
    if cfg.get("upgrade", {}).get("signature_required", True) is not True:
        return "upgrade.signature_required 为安全硬约束，不可关闭"
    if "allow_symlink_target" in cfg.get("configpush", {}):
        return "configpush.allow_symlink_target 为固定安全约束，不可配置"
    return None


class Store:
    def __init__(self, db_path, reset=False, demo_seed=False):
        if reset and os.path.exists(db_path):
            os.remove(db_path)
        os.makedirs(os.path.dirname(os.path.abspath(db_path)), exist_ok=True)
        self.db_path = db_path
        self.db = sqlite3.connect(db_path, check_same_thread=False, timeout=10)
        self.db.row_factory = sqlite3.Row
        self.lock = threading.RLock()
        with self.lock:
            self.db.execute("PRAGMA journal_mode=WAL")
            self.db.execute("PRAGMA synchronous=NORMAL")
            self.db.execute("PRAGMA busy_timeout=5000")
            self.db.execute("PRAGMA foreign_keys=ON")
        try:
            if os.name != "nt":
                os.chmod(db_path, 0o600)
        except Exception:
            pass
        self._init_schema()
        self._migrate()
        self._seed(demo_seed)

    def backup(self, dest_dir, keep=14):
        os.makedirs(dest_dir, exist_ok=True)
        stamp = time.strftime("%Y%m%d-%H%M%S")
        dest = os.path.join(dest_dir, f"hwm-{stamp}.db")
        with self.lock:
            dst = sqlite3.connect(dest)
            try:
                self.db.backup(dst)
            finally:
                dst.close()
        files = sorted(
            (os.path.join(dest_dir, f) for f in os.listdir(dest_dir) if f.startswith("hwm-") and f.endswith(".db")),
            key=os.path.getmtime, reverse=True,
        )
        for old in files[keep:]:
            try:
                os.remove(old)
            except Exception:
                pass
        LOG.info("数据库备份完成", extra={"event": "db.backup", "path": dest})
        return dest

    def write_anchor(self):
        with self.lock:
            last = self.db.execute("SELECT record_hash FROM audit_logs ORDER BY id DESC LIMIT 1").fetchone()
            count = self.db.execute("SELECT COUNT(*) FROM audit_logs").fetchone()[0]
            head = last["record_hash"] if last else "GENESIS"
            ts = now_ts()
            self.db.execute("INSERT INTO audit_anchors(ts,head_hash,count) VALUES(?,?,?)", (ts, head, count))
            self.db.commit()
            return {"ts": ts, "head_hash": head, "count": count}

    def _init_schema(self):
        with self.lock:
            self.db.executescript(
                """
                CREATE TABLE IF NOT EXISTS users(
                    id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT UNIQUE, password_hash TEXT,
                    salt TEXT, role TEXT, status TEXT DEFAULT 'active',
                    created_at REAL, last_login REAL
                );
                CREATE TABLE IF NOT EXISTS sessions(
                    token_hash TEXT PRIMARY KEY, user_id INTEGER, created_at REAL, expires_at REAL
                );
                CREATE TABLE IF NOT EXISTS enrollment_tokens(
                    id TEXT PRIMARY KEY, token_hash TEXT UNIQUE, group_name TEXT, node_type TEXT,
                    note TEXT, auto_approve INTEGER DEFAULT 0, created_by TEXT, created_at REAL,
                    expires_at REAL, used_at REAL, used_by TEXT, revoked INTEGER DEFAULT 0
                );
                CREATE TABLE IF NOT EXISTS nodes(
                    id TEXT PRIMARY KEY, name TEXT UNIQUE, type TEXT, group_name TEXT,
                    labels TEXT, status TEXT, agent_version TEXT, os TEXT, ip TEXT,
                    last_seen REAL, enrolled_at REAL, approved_at REAL, approved_by TEXT,
                    policy_version INTEGER DEFAULT 0, policy_hash TEXT DEFAULT ''
                );
                CREATE TABLE IF NOT EXISTS metrics(
                    node_id TEXT, ts REAL, cpu_pct REAL, mem_pct REAL, disk_pct REAL,
                    net_rx_bps REAL, net_tx_bps REAL, load1 REAL
                );
                CREATE INDEX IF NOT EXISTS idx_metrics_node_ts ON metrics(node_id, ts);
                CREATE TABLE IF NOT EXISTS processes(
                    node_id TEXT, pid INTEGER, name TEXT, exe TEXT, cmdline TEXT,
                    cpu_pct REAL, mem_mb REAL, user TEXT
                );
                CREATE TABLE IF NOT EXISTS services(
                    node_id TEXT, name TEXT, status TEXT, updated_at REAL,
                    PRIMARY KEY(node_id, name)
                );
                CREATE TABLE IF NOT EXISTS commands(
                    id TEXT PRIMARY KEY, batch_id TEXT, trace_id TEXT, node_id TEXT,
                    shell TEXT, content TEXT, timeout_sec INTEGER, status TEXT,
                    exit_code INTEGER, output TEXT, output_bytes INTEGER DEFAULT 0,
                    truncated INTEGER DEFAULT 0, cancel_requested INTEGER DEFAULT 0,
                    created_by TEXT, created_at REAL, started_at REAL, finished_at REAL
                );
                CREATE TABLE IF NOT EXISTS tasks(
                    id INTEGER PRIMARY KEY AUTOINCREMENT, node_id TEXT, kind TEXT,
                    payload TEXT, status TEXT DEFAULT 'pending', result TEXT,
                    created_at REAL, dispatched_at REAL
                );
                CREATE TABLE IF NOT EXISTS config_files(
                    node_id TEXT, path TEXT, content TEXT, sha256 TEXT, version INTEGER DEFAULT 1,
                    status TEXT, updated_by TEXT, updated_at REAL,
                    PRIMARY KEY(node_id, path)
                );
                CREATE TABLE IF NOT EXISTS policies(
                    scope_type TEXT, scope_id TEXT, schema_version INTEGER, config TEXT,
                    version INTEGER, updated_by TEXT, updated_at REAL,
                    PRIMARY KEY(scope_type, scope_id)
                );
                CREATE TABLE IF NOT EXISTS policy_versions(
                    id INTEGER PRIMARY KEY AUTOINCREMENT, scope_type TEXT, scope_id TEXT,
                    version INTEGER, schema_version INTEGER, config TEXT, sha256 TEXT,
                    created_by TEXT, created_at REAL
                );
                CREATE TABLE IF NOT EXISTS audit_logs(
                    id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, actor TEXT, action TEXT,
                    target TEXT, result TEXT, detail TEXT, prev_hash TEXT, record_hash TEXT
                );
                CREATE TABLE IF NOT EXISTS audit_anchors(
                    id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, head_hash TEXT, count INTEGER
                );
                CREATE TABLE IF NOT EXISTS alerts(
                    id TEXT PRIMARY KEY, node_id TEXT, kind TEXT, severity TEXT, title TEXT,
                    status TEXT, created_at REAL, updated_at REAL,
                    acked_by TEXT, acked_at REAL
                );
                CREATE TABLE IF NOT EXISTS idempotency(
                    scope TEXT, key TEXT, response TEXT, created_at REAL,
                    PRIMARY KEY(scope, key)
                );
                """
            )
            self.db.commit()

    def _ensure_column(self, table, column, decl):
        cols = {r["name"] for r in self.db.execute(f"PRAGMA table_info({table})").fetchall()}
        if column not in cols:
            self.db.execute(f"ALTER TABLE {table} ADD COLUMN {column} {decl}")

    def _migrate(self):
        with self.lock:
            self._ensure_column("nodes", "approved_at", "REAL")
            self._ensure_column("nodes", "approved_by", "TEXT")
            self._ensure_column("commands", "cancel_requested", "INTEGER DEFAULT 0")
            self.db.commit()

    def _seed(self, demo_seed=False):
        with self.lock:
            cfg_text = json.dumps(DEFAULT_POLICY, ensure_ascii=False)
            if not self.db.execute("SELECT 1 FROM policies WHERE scope_type='global' AND scope_id='global'").fetchone():
                self.db.execute(
                    "INSERT INTO policies(scope_type,scope_id,schema_version,config,version,updated_by,updated_at)"
                    " VALUES('global','global',?,?,1,'system',?)",
                    (SCHEMA_VERSION, cfg_text, now_ts()),
                )
                self.db.execute(
                    "INSERT INTO policy_versions(scope_type,scope_id,version,schema_version,config,sha256,created_by,created_at)"
                    " VALUES('global','global',1,?,?,?,'system',?)",
                    (SCHEMA_VERSION, cfg_text, sha256_hex(cfg_text), now_ts()),
                )
            if not self.db.execute("SELECT 1 FROM users LIMIT 1").fetchone():
                ts = now_ts()
                admin_pw = os.environ.get("HWM_ADMIN_PASSWORD") or "admin123"
                operator_pw = os.environ.get("HWM_OPERATOR_PASSWORD") or "operator123"
                viewer_pw = os.environ.get("HWM_VIEWER_PASSWORD") or "viewer123"
                if admin_pw == "admin123":
                    LOG.warning("使用默认管理员口令 admin123，请尽快修改", extra={"event": "security.default_password"})
                for username, password, role in [
                    ("admin", admin_pw, "admin"),
                    ("operator", operator_pw, "operator"),
                    ("viewer", viewer_pw, "viewer"),
                ]:
                    salt, pw = hash_password(password)
                    self.db.execute(
                        "INSERT INTO users(username,password_hash,salt,role,status,created_at) VALUES(?,?,?,?,'active',?)",
                        (username, pw, salt, role, ts),
                    )
                self._audit_locked("system", "user.seed", "admin/operator/viewer", "ok", "初始账号")
            if demo_seed:
                offline_id = "node-offline-01"
                if not self.db.execute("SELECT 1 FROM nodes WHERE id=?", (offline_id,)).fetchone():
                    ts = now_ts()
                    self.db.execute(
                        "INSERT INTO nodes(id,name,type,group_name,labels,status,agent_version,os,ip,last_seen,enrolled_at,approved_at,approved_by)"
                        " VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        (
                            offline_id, "ws-02", "workstation", "地面站",
                            "os=Windows11;site=lab-b;role=backup", "offline",
                            "0.1.0-demo", "Windows 11", "10.0.0.22", ts - 180, ts - 3600, ts - 3600, "system",
                        ),
                    )
                    for name, status in [("HWM Agent", "running"), ("PlanMap", "stopped"), ("Spooler", "running")]:
                        self.db.execute(
                            "INSERT INTO services(node_id,name,status,updated_at) VALUES(?,?,?,?)",
                            (offline_id, name, status, ts - 180),
                        )
                    self._audit_locked("system", "node.seed", offline_id, "ok", "离线示例节点")
            self.db.commit()

    # ---------------- 审计 ----------------
    def _audit_locked(self, actor, action, target, result, detail=""):
        last = self.db.execute("SELECT record_hash FROM audit_logs ORDER BY id DESC LIMIT 1").fetchone()
        prev = last["record_hash"] if last else "GENESIS"
        ts = now_ts()
        payload = json.dumps(
            {"ts": ts, "actor": actor, "action": action, "target": target, "result": result, "detail": detail},
            ensure_ascii=False, sort_keys=True, separators=(",", ":"),
        )
        rec_hash = sha256_hex(prev + payload)
        self.db.execute(
            "INSERT INTO audit_logs(ts,actor,action,target,result,detail,prev_hash,record_hash) VALUES(?,?,?,?,?,?,?,?)",
            (ts, actor, action, target, result, detail, prev, rec_hash),
        )
        return rec_hash

    def audit(self, actor, action, target, result, detail=""):
        with self.lock:
            h = self._audit_locked(actor, action, target, result, detail)
            self.db.commit()
            return h

    def verify_audit(self):
        with self.lock:
            rows = self.db.execute("SELECT * FROM audit_logs ORDER BY id").fetchall()
            prev = "GENESIS"
            for row in rows:
                payload = json.dumps(
                    {"ts": row["ts"], "actor": row["actor"], "action": row["action"],
                     "target": row["target"], "result": row["result"], "detail": row["detail"]},
                    ensure_ascii=False, sort_keys=True, separators=(",", ":"),
                )
                expected = sha256_hex(prev + payload)
                if expected != row["record_hash"] or row["prev_hash"] != prev:
                    return {"ok": False, "count": len(rows), "broken_id": row["id"],
                            "expected": expected, "actual": row["record_hash"]}
                prev = row["record_hash"]
            return {"ok": True, "count": len(rows), "head_hash": prev}

    def audit_list(self, limit=100):
        with self.lock:
            rows = self.db.execute(
                "SELECT id,ts,actor,action,target,result,detail,prev_hash,record_hash FROM audit_logs ORDER BY id DESC LIMIT ?",
                (limit,),
            ).fetchall()
            return {"logs": [dict(r) for r in rows]}

    def audit_export(self, fmt="csv"):
        with self.lock:
            rows = [dict(r) for r in self.db.execute(
                "SELECT id,ts,actor,action,target,result,detail,record_hash FROM audit_logs ORDER BY id"
            ).fetchall()]
        if fmt == "json":
            return "application/json; charset=utf-8", json.dumps({"logs": rows}, ensure_ascii=False, indent=2)

        def csv_safe(value):
            text = str(value if value is not None else "")
            if text and text[0] in ("=", "+", "-", "@", "\t", "\r"):
                return "'" + text
            return text

        buf = io.StringIO()
        writer = csv.writer(buf)
        writer.writerow(["id", "ts", "time", "actor", "action", "target", "result", "detail", "record_hash"])
        for r in rows:
            writer.writerow([
                r["id"], r["ts"], time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(r["ts"])),
                csv_safe(r["actor"]), csv_safe(r["action"]), csv_safe(r["target"]),
                csv_safe(r["result"]), csv_safe(r["detail"]), r["record_hash"],
            ])
        return "text/csv; charset=utf-8", buf.getvalue()

    # ---------------- 账号与权限 ----------------
    def login(self, username, password):
        with self.lock:
            row = self.db.execute("SELECT * FROM users WHERE username=?", (username or "",)).fetchone()
            if not row or row["status"] != "active" or not verify_password(password or "", row["salt"], row["password_hash"]):
                self._audit_locked(username or "unknown", "auth.login", username or "", "denied", "用户名或口令错误")
                self.db.commit()
                return 401, {"code": "AUTH_FAILED", "message": "用户名或口令错误"}
            token = secrets.token_urlsafe(32)
            ts = now_ts()
            self.db.execute("DELETE FROM sessions WHERE expires_at < ?", (ts,))
            self.db.execute(
                "INSERT INTO sessions(token_hash,user_id,created_at,expires_at) VALUES(?,?,?,?)",
                (token_hash(token), row["id"], ts, ts + CFG["session_ttl_sec"]),
            )
            self.db.execute("UPDATE users SET last_login=? WHERE id=?", (ts, row["id"]))
            self._audit_locked(row["username"], "auth.login", row["username"], "ok", "role=" + row["role"])
            self.db.commit()
            return 200, {
                "token": token,
                "user": {
                    "id": row["id"], "username": row["username"], "role": row["role"],
                    "role_name": ROLE_NAMES.get(row["role"], row["role"]),
                },
            }

    def authenticate(self, token):
        if not token:
            return None
        with self.lock:
            row = self.db.execute(
                "SELECT u.id,u.username,u.role,u.status FROM sessions s JOIN users u ON u.id=s.user_id"
                " WHERE s.token_hash=? AND s.expires_at>?",
                (token_hash(token), now_ts()),
            ).fetchone()
            if not row or row["status"] != "active":
                return None
            return {"id": row["id"], "username": row["username"], "role": row["role"],
                    "role_name": ROLE_NAMES.get(row["role"], row["role"])}

    def logout(self, token, user):
        with self.lock:
            self.db.execute("DELETE FROM sessions WHERE token_hash=?", (token_hash(token),))
            self._audit_locked(user["username"], "auth.logout", user["username"], "ok", "")
            self.db.commit()
            return 200, {"ok": True}

    def change_password(self, user, old_password, new_password):
        if not new_password or len(new_password) < 8 or len(new_password) > 128:
            return 400, {"code": "WEAK_PASSWORD", "message": "新口令长度需为 8–128 位"}
        with self.lock:
            row = self.db.execute("SELECT * FROM users WHERE id=?", (user["id"],)).fetchone()
            if not row or not verify_password(old_password or "", row["salt"], row["password_hash"]):
                return 400, {"code": "BAD_PASSWORD", "message": "原口令错误"}
            salt, pw = hash_password(new_password)
            self.db.execute("UPDATE users SET password_hash=?, salt=? WHERE id=?", (pw, salt, user["id"]))
            self.db.execute("DELETE FROM sessions WHERE user_id=?", (user["id"],))
            self._audit_locked(user["username"], "user.change_password", user["username"], "ok", "")
            self.db.commit()
            return 200, {"ok": True, "message": "口令已修改，请重新登录"}

    def users_list(self):
        with self.lock:
            rows = self.db.execute(
                "SELECT id,username,role,status,created_at,last_login FROM users ORDER BY id"
            ).fetchall()
            out = []
            for r in rows:
                d = dict(r)
                d["role_name"] = ROLE_NAMES.get(d["role"], d["role"])
                out.append(d)
            return 200, {"users": out}

    def user_create(self, body, actor):
        username = (body.get("username") or "").strip()
        password = body.get("password") or ""
        role = body.get("role") or "viewer"
        if not USERNAME_RE.match(username):
            return 400, {"code": "BAD_USERNAME", "message": "用户名需为 3–32 位字母/数字/._-"}
        if len(password) < 8 or len(password) > 128:
            return 400, {"code": "WEAK_PASSWORD", "message": "口令长度需为 8–128 位"}
        if role not in ROLE_NAMES:
            return 400, {"code": "BAD_ROLE", "message": "角色必须是 admin/operator/viewer"}
        with self.lock:
            if self.db.execute("SELECT 1 FROM users WHERE username=?", (username,)).fetchone():
                return 409, {"code": "USER_EXISTS", "message": "用户名已存在"}
            salt, pw = hash_password(password)
            cur = self.db.execute(
                "INSERT INTO users(username,password_hash,salt,role,status,created_at) VALUES(?,?,?,?,'active',?)",
                (username, pw, salt, role, now_ts()),
            )
            self._audit_locked(actor["username"], "user.create", username, "ok", "role=" + role)
            self.db.commit()
            return 201, {"id": cur.lastrowid, "username": username, "role": role, "role_name": ROLE_NAMES[role], "status": "active"}

    def user_update(self, user_id, body, actor):
        with self.lock:
            row = self.db.execute("SELECT * FROM users WHERE id=?", (user_id,)).fetchone()
            if not row:
                return 404, {"code": "USER_NOT_FOUND", "message": "用户不存在"}
            role = body.get("role", row["role"])
            status = body.get("status", row["status"])
            if role not in ROLE_NAMES:
                return 400, {"code": "BAD_ROLE", "message": "非法角色"}
            if status not in ("active", "disabled"):
                return 400, {"code": "BAD_STATUS", "message": "非法状态"}
            if row["role"] == "admin" and (role != "admin" or status != "active"):
                admin_count = self.db.execute("SELECT COUNT(*) FROM users WHERE role='admin' AND status='active'").fetchone()[0]
                if admin_count <= 1:
                    return 409, {"code": "LAST_ADMIN", "message": "至少保留一个启用的管理员"}
            self.db.execute("UPDATE users SET role=?, status=? WHERE id=?", (role, status, user_id))
            if body.get("password"):
                if len(body["password"]) < 8 or len(body["password"]) > 128:
                    return 400, {"code": "WEAK_PASSWORD", "message": "口令长度需为 8–128 位"}
                salt, pw = hash_password(body["password"])
                self.db.execute("UPDATE users SET password_hash=?, salt=? WHERE id=?", (pw, salt, user_id))
                self.db.execute("DELETE FROM sessions WHERE user_id=?", (user_id,))
            if status == "disabled":
                self.db.execute("DELETE FROM sessions WHERE user_id=?", (user_id,))
            self._audit_locked(actor["username"], "user.update", row["username"], "ok", f"role={role} status={status}")
            self.db.commit()
            return 200, {"ok": True}

    def user_delete(self, user_id, actor):
        with self.lock:
            row = self.db.execute("SELECT * FROM users WHERE id=?", (user_id,)).fetchone()
            if not row:
                return 404, {"code": "USER_NOT_FOUND", "message": "用户不存在"}
            if row["id"] == actor["id"]:
                return 409, {"code": "SELF_DELETE", "message": "不能删除当前登录用户"}
            if row["role"] == "admin":
                admin_count = self.db.execute("SELECT COUNT(*) FROM users WHERE role='admin' AND status='active'").fetchone()[0]
                if admin_count <= 1:
                    return 409, {"code": "LAST_ADMIN", "message": "至少保留一个启用的管理员"}
            self.db.execute("DELETE FROM sessions WHERE user_id=?", (user_id,))
            self.db.execute("DELETE FROM users WHERE id=?", (user_id,))
            self._audit_locked(actor["username"], "user.delete", row["username"], "ok", "")
            self.db.commit()
            return 200, {"ok": True}

    # ---------------- 注册令牌与节点 ----------------
    def token_create(self, body, actor):
        ttl = int(body.get("ttl_minutes") or 30)
        ttl = max(1, min(ttl, 1440))
        auto = 1 if body.get("auto_approve") else 0
        group = sanitize_text(body.get("group"), 64) or "未分组"
        node_type = body.get("node_type") if body.get("node_type") in ("host", "workstation") else "host"
        note = sanitize_text(body.get("note"), 128)
        plain = "enr-" + secrets.token_urlsafe(24)
        tid = "tok-" + uuid.uuid4().hex[:10]
        ts = now_ts()
        with self.lock:
            self.db.execute(
                "INSERT INTO enrollment_tokens(id,token_hash,group_name,node_type,note,auto_approve,created_by,created_at,expires_at)"
                " VALUES(?,?,?,?,?,?,?,?,?)",
                (tid, token_hash(plain), group, node_type, note, auto,
                 actor["username"], ts, ts + ttl * 60),
            )
            self._audit_locked(actor["username"], "enroll_token.create", tid, "ok", f"ttl={ttl}m auto={auto}")
            self.db.commit()
            return 201, {"id": tid, "token": plain, "group_name": body.get("group") or "未分组",
                         "node_type": body.get("node_type") or "host", "expires_at": ts + ttl * 60,
                         "auto_approve": bool(auto)}

    def token_list(self):
        with self.lock:
            rows = self.db.execute(
                "SELECT id,group_name,node_type,note,auto_approve,created_by,created_at,expires_at,used_at,used_by,revoked"
                " FROM enrollment_tokens ORDER BY created_at DESC LIMIT 100"
            ).fetchall()
            return 200, {"tokens": [dict(r) for r in rows]}

    def token_revoke(self, tid, actor):
        with self.lock:
            row = self.db.execute("SELECT * FROM enrollment_tokens WHERE id=?", (tid,)).fetchone()
            if not row:
                return 404, {"code": "TOKEN_NOT_FOUND", "message": "令牌不存在"}
            self.db.execute("UPDATE enrollment_tokens SET revoked=1 WHERE id=?", (tid,))
            self._audit_locked(actor["username"], "enroll_token.revoke", tid, "ok", "")
            self.db.commit()
            return 200, {"ok": True}

    def enroll(self, body):
        plain = body.get("token") or ""
        name = sanitize_text(body.get("name"), 64)
        if not NODE_NAME_RE.match(name):
            return 400, {"code": "BAD_NAME", "message": "节点名需为 1–64 位字母/数字/._-"}
        labels = sanitize_text(body.get("labels"), 256)
        group_req = sanitize_text(body.get("group"), 64)
        with self.lock:
            tok = self.db.execute("SELECT * FROM enrollment_tokens WHERE token_hash=?", (token_hash(plain),)).fetchone()
            ts = now_ts()
            if not tok or tok["revoked"] or tok["used_at"] or tok["expires_at"] < ts:
                self._audit_locked("unknown", "node.enroll", name, "denied", "注册令牌无效或已过期")
                self.db.commit()
                return 403, {"code": "ENROLL_DENIED", "message": "注册令牌无效、已使用或已过期"}
            if self.db.execute("SELECT 1 FROM nodes WHERE name=?", (name,)).fetchone():
                return 409, {"code": "NODE_EXISTS", "message": "节点名已存在"}
            node_id = "node-" + uuid.uuid4().hex[:10]
            auto = bool(tok["auto_approve"])
            status = "offline" if auto else "pending"
            group = group_req or sanitize_text(tok["group_name"], 64) or "未分组"
            node_type = body.get("type") if body.get("type") in ("host", "workstation") else (tok["node_type"] or "host")
            self.db.execute(
                "INSERT INTO nodes(id,name,type,group_name,labels,status,agent_version,os,ip,last_seen,enrolled_at,approved_at,approved_by)"
                " VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (
                    node_id, name, node_type, group, labels, status,
                    sanitize_text(body.get("version"), 32) or "0.0.0", sanitize_text(body.get("os"), 64), body.get("ip") or "127.0.0.1",
                    ts, ts, ts if auto else None, "token:auto" if auto else None,
                ),
            )
            services = (
                ["HWM Agent", "PlanMap", "Spooler"] if node_type == "workstation"
                else ["hwm-agent", "vision_service", "mediamtx", "srt-relay"]
            )
            for svc in services:
                self.db.execute(
                    "INSERT OR IGNORE INTO services(node_id,name,status,updated_at) VALUES(?,?,?,?)",
                    (node_id, svc, "running", ts),
                )
            self.db.execute(
                "UPDATE enrollment_tokens SET used_at=?, used_by=? WHERE id=?", (ts, node_id, tok["id"])
            )
            self._audit_locked("agent:" + name, "node.enroll", node_id, "ok", f"group={group} status={status}")
            self.db.commit()
            return 200, {
                "node_id": node_id, "status": status, "protocol_version": PROTOCOL_VERSION,
                "schema_version": SCHEMA_VERSION, "heartbeat_interval_sec": 2, "metrics_interval_sec": 2,
            }

    def _node_by_id(self, node_id):
        return self.db.execute("SELECT * FROM nodes WHERE id=?", (node_id,)).fetchone()

    def node_action(self, node_id, action, actor):
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            ts = now_ts()
            if action == "approve":
                if node["status"] != "pending":
                    return 409, {"code": "BAD_STATE", "message": "仅待审批节点可批准"}
                self.db.execute(
                    "UPDATE nodes SET status='offline', approved_at=?, approved_by=? WHERE id=?",
                    (ts, actor["username"], node_id),
                )
                self._audit_locked(actor["username"], "node.approve", node_id, "ok", node["name"])
            elif action == "reject":
                if node["status"] != "pending":
                    return 409, {"code": "BAD_STATE", "message": "仅待审批节点可拒绝"}
                self.db.execute("UPDATE nodes SET status='rejected' WHERE id=?", (node_id,))
                self._audit_locked(actor["username"], "node.reject", node_id, "ok", node["name"])
            elif action == "disable":
                self.db.execute("UPDATE nodes SET status='disabled' WHERE id=?", (node_id,))
                self._audit_locked(actor["username"], "node.disable", node_id, "ok", node["name"])
            elif action == "enable":
                self.db.execute("UPDATE nodes SET status='offline' WHERE id=?", (node_id,))
                self._audit_locked(actor["username"], "node.enable", node_id, "ok", node["name"])
            elif action == "delete":
                for table in ("metrics", "processes", "services", "tasks", "config_files", "commands", "alerts"):
                    self.db.execute(f"DELETE FROM {table} WHERE node_id=?", (node_id,))
                self.db.execute("DELETE FROM nodes WHERE id=?", (node_id,))
                self._audit_locked(actor["username"], "node.delete", node_id, "ok", node["name"])
            else:
                return 400, {"code": "BAD_ACTION", "message": "未知动作"}
            self.db.commit()
            return 200, {"ok": True, "status": self._node_by_id(node_id)["status"] if action != "delete" else "deleted"}

    def node_update(self, node_id, body, actor):
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            name = sanitize_text(body.get("name") or node["name"], 64)
            if not NODE_NAME_RE.match(name):
                return 400, {"code": "BAD_NAME", "message": "节点名需为 1–64 位字母/数字/._-"}
            if name != node["name"] and self.db.execute("SELECT 1 FROM nodes WHERE name=?", (name,)).fetchone():
                return 409, {"code": "NODE_EXISTS", "message": "节点名已存在"}
            group = sanitize_text(body.get("group") or node["group_name"], 64)
            labels = sanitize_text(body.get("labels") if "labels" in body else node["labels"], 256)
            self.db.execute(
                "UPDATE nodes SET name=?, group_name=?, labels=? WHERE id=?",
                (name, group, labels, node_id),
            )
            self._audit_locked(actor["username"], "node.update", node_id, "ok", f"name={name}")
            self.db.commit()
            return 200, {"ok": True}

    def heartbeat(self, body):
        node_id = body.get("node_id")
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            if node["status"] == "pending":
                return 403, {"code": "NODE_PENDING", "message": "节点待管理员批准"}
            if node["status"] == "rejected":
                return 403, {"code": "NODE_REJECTED", "message": "节点已被拒绝"}
            if node["status"] == "disabled":
                return 403, {"code": "NODE_DISABLED", "message": "节点已被禁用"}
            ts = now_ts()
            self.db.execute(
                "UPDATE nodes SET status='online', last_seen=?, agent_version=COALESCE(?,agent_version), os=COALESCE(?,os),"
                " policy_version=?, policy_hash=? WHERE id=?",
                (ts, body.get("agent_version"), body.get("os"), int(body.get("policy_version") or 0),
                 body.get("policy_hash") or "", node_id),
            )
            m = body.get("metrics") or {}
            self.db.execute(
                "INSERT INTO metrics(node_id,ts,cpu_pct,mem_pct,disk_pct,net_rx_bps,net_tx_bps,load1) VALUES(?,?,?,?,?,?,?,?)",
                (node_id, ts, float(m.get("cpu_pct") or 0), float(m.get("mem_pct") or 0),
                 float(m.get("disk_pct") or 0), float(m.get("net_rx_bps") or 0),
                 float(m.get("net_tx_bps") or 0), float(m.get("load1") or 0)),
            )
            self.db.execute(
                "DELETE FROM metrics WHERE node_id=? AND ts NOT IN ("
                " SELECT ts FROM metrics WHERE node_id=? ORDER BY ts DESC LIMIT 300)", (node_id, node_id)
            )
            procs = body.get("processes")
            if isinstance(procs, list):
                self.db.execute("DELETE FROM processes WHERE node_id=?", (node_id,))
                for p in procs[:120]:
                    self.db.execute(
                        "INSERT INTO processes(node_id,pid,name,exe,cmdline,cpu_pct,mem_mb,user) VALUES(?,?,?,?,?,?,?,?)",
                        (node_id, int(p.get("pid") or 0), p.get("name") or "", p.get("exe") or "",
                         p.get("cmdline") or "", float(p.get("cpu_pct") or 0),
                         float(p.get("mem_mb") or 0), p.get("user") or ""),
                    )
            services = body.get("services")
            if isinstance(services, list):
                self.db.execute("DELETE FROM services WHERE node_id=?", (node_id,))
                for svc in services[:200]:
                    self.db.execute(
                        "INSERT OR REPLACE INTO services(node_id,name,status,updated_at) VALUES(?,?,?,?)",
                        (node_id, svc.get("name") or "", svc.get("status") or "unknown", ts),
                    )
            cfg_hashes = body.get("config_hashes")
            if isinstance(cfg_hashes, dict):
                for path, actual in cfg_hashes.items():
                    row = self.db.execute(
                        "SELECT sha256 FROM config_files WHERE node_id=? AND path=?", (node_id, path)
                    ).fetchone()
                    if row:
                        status = "applied" if actual == row["sha256"] else ("missing" if actual == "missing" else "drift")
                        self.db.execute(
                            "UPDATE config_files SET status=?, updated_at=? WHERE node_id=? AND path=?",
                            (status, ts, node_id, path),
                        )
            cfg, _, _ = self.effective_policy_locked(node)
            alert_cfg = cfg.get("alert", {})
            cpu = float(m.get("cpu_pct") or 0)
            mem = float(m.get("mem_pct") or 0)
            disk = float(m.get("disk_pct") or 0)
            if cpu >= float(alert_cfg.get("cpu_pct", 90)):
                self._ensure_alert_locked(node_id, "cpu_high", "warning", f"{node['name']} CPU 使用率 {cpu:.0f}% 超过阈值")
            else:
                self._resolve_alert_locked(node_id, "cpu_high")
            if mem >= float(alert_cfg.get("mem_pct", 90)):
                self._ensure_alert_locked(node_id, "mem_high", "warning", f"{node['name']} 内存使用率 {mem:.0f}% 超过阈值")
            else:
                self._resolve_alert_locked(node_id, "mem_high")
            if disk >= float(alert_cfg.get("disk_pct", 85)):
                self._ensure_alert_locked(node_id, "disk_high", "warning", f"{node['name']} 磁盘使用率 {disk:.0f}% 超过阈值")
            else:
                self._resolve_alert_locked(node_id, "disk_high")
            self._resolve_alert_locked(node_id, "node_offline")
            self.db.commit()
            cfg, version, cfg_hash = self.effective_policy_locked(node)
            return 200, {
                "protocol_version": PROTOCOL_VERSION, "schema_version": SCHEMA_VERSION,
                "policy_version": version, "policy_hash": cfg_hash, "policy": cfg,
                "heartbeat_interval_sec": cfg.get("agent", {}).get("heartbeat_interval_sec", 2),
                "metrics_interval_sec": cfg.get("metrics", {}).get("interval_sec", 2),
            }

    def effective_policy_locked(self, node):
        cfg = copy.deepcopy(DEFAULT_POLICY)
        version = 0
        g = self.db.execute("SELECT config,version FROM policies WHERE scope_type='global' AND scope_id='global'").fetchone()
        if g:
            cfg = deep_merge(cfg, json.loads(g["config"]))
            version = max(version, g["version"])
        if node and node["group_name"]:
            gp = self.db.execute(
                "SELECT config,version FROM policies WHERE scope_type='group' AND scope_id=?", (node["group_name"],)
            ).fetchone()
            if gp:
                cfg = deep_merge(cfg, json.loads(gp["config"]))
                version = max(version, gp["version"])
        if node:
            np = self.db.execute(
                "SELECT config,version FROM policies WHERE scope_type='node' AND scope_id=?", (node["id"],)
            ).fetchone()
            if np:
                cfg = deep_merge(cfg, json.loads(np["config"]))
                version = max(version, np["version"])
        cfg_hash = sha256_hex(json.dumps(cfg, ensure_ascii=False, sort_keys=True))[:16]
        return cfg, version, cfg_hash

    def _ensure_alert_locked(self, node_id, kind, severity, title):
        existing = self.db.execute(
            "SELECT id FROM alerts WHERE node_id=? AND kind=? AND status IN ('firing','acked')", (node_id, kind)
        ).fetchone()
        if existing:
            return existing["id"]
        aid = "al-" + uuid.uuid4().hex[:10]
        ts = now_ts()
        self.db.execute(
            "INSERT INTO alerts(id,node_id,kind,severity,title,status,created_at,updated_at)"
            " VALUES(?,?,?,?,?,'firing',?,?)", (aid, node_id, kind, severity, title, ts, ts),
        )
        self._audit_locked("system", "alert.firing", node_id, "ok", title)
        return aid

    def _resolve_alert_locked(self, node_id, kind):
        rows = self.db.execute(
            "SELECT id,title FROM alerts WHERE node_id=? AND kind=? AND status IN ('firing','acked')", (node_id, kind)
        ).fetchall()
        for row in rows:
            self.db.execute("UPDATE alerts SET status='resolved', updated_at=? WHERE id=?", (now_ts(), row["id"]))
            self._audit_locked("system", "alert.resolved", node_id, "ok", row["title"])

    # ---------------- Agent 任务与结果 ----------------
    def agent_tasks(self, node_id):
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            if node["status"] in ("pending", "rejected", "disabled"):
                return 403, {"code": "NODE_" + node["status"].upper(), "message": "节点不可接收任务"}
            rows = self.db.execute(
                "SELECT * FROM tasks WHERE node_id=? AND status='pending' ORDER BY id LIMIT 10", (node_id,)
            ).fetchall()
            out = []
            ts = now_ts()
            for row in rows:
                self.db.execute("UPDATE tasks SET status='dispatched', dispatched_at=? WHERE id=?", (ts, row["id"]))
                out.append({"task_id": row["id"], "kind": row["kind"], "payload": json.loads(row["payload"])})
            self.db.commit()
            return 200, {"tasks": out}

    def command_output(self, body):
        cmd_id = body.get("command_id")
        node_id = body.get("node_id")
        chunk = body.get("chunk") or ""
        with self.lock:
            row = self.db.execute("SELECT * FROM commands WHERE id=?", (cmd_id,)).fetchone()
            if not row:
                return 404, {"code": "COMMAND_NOT_FOUND", "message": "命令不存在"}
            if row["status"] in ("canceled", "succeeded", "failed", "timeout"):
                return 200, {"ok": True, "ignored": True}
            node = self._node_by_id(node_id or row["node_id"])
            cfg, _, _ = self.effective_policy_locked(node)
            max_bytes = int(cfg.get("command", {}).get("output_max_bytes", 2097152))
            cur = row["output"] or ""
            new_len = (row["output_bytes"] or 0) + len(chunk.encode("utf-8"))
            truncated = row["truncated"]
            if new_len <= max_bytes:
                cur += chunk
            else:
                truncated = 1
            self.db.execute(
                "UPDATE commands SET status='running', started_at=COALESCE(started_at,?), output=?, output_bytes=?, truncated=? WHERE id=?",
                (now_ts(), cur, new_len, truncated, cmd_id),
            )
            self.db.commit()
            return 200, {"ok": True}

    def command_result(self, body):
        cmd_id = body.get("command_id")
        exit_code = body.get("exit_code")
        with self.lock:
            row = self.db.execute("SELECT * FROM commands WHERE id=?", (cmd_id,)).fetchone()
            if not row:
                return 404, {"code": "COMMAND_NOT_FOUND", "message": "命令不存在"}
            if row["status"] == "canceled":
                return 200, {"ok": True, "ignored": True}
            status = "succeeded" if exit_code == 0 else "failed"
            self.db.execute(
                "UPDATE commands SET status=?, exit_code=?, finished_at=? WHERE id=?",
                (status, exit_code, now_ts(), cmd_id),
            )
            self._audit_locked("agent:" + row["node_id"], "command.result", cmd_id, status, f"exit_code={exit_code}")
            self.db.commit()
            return 200, {"ok": True, "status": status}

    def agent_command_status(self, cmd_id, node_id):
        with self.lock:
            row = self.db.execute("SELECT status,cancel_requested,node_id FROM commands WHERE id=?", (cmd_id,)).fetchone()
            if not row:
                return 404, {"code": "COMMAND_NOT_FOUND", "message": "命令不存在"}
            if node_id and row["node_id"] != node_id:
                return 403, {"code": "FORBIDDEN", "message": "命令不属于该节点"}
            return 200, {"status": row["status"], "cancel_requested": bool(row["cancel_requested"])}

    def service_state(self, body):
        node_id = body.get("node_id")
        name = body.get("name")
        status = body.get("status")
        if status not in ("running", "stopped", "failed", "unknown"):
            return 400, {"code": "BAD_REQUEST", "message": "非法服务状态"}
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            self.db.execute(
                "INSERT INTO services(node_id,name,status,updated_at) VALUES(?,?,?,?)"
                " ON CONFLICT(node_id,name) DO UPDATE SET status=excluded.status, updated_at=excluded.updated_at",
                (node_id, name, status, now_ts()),
            )
            self._audit_locked("agent:" + node["name"], "service.state", f"{node['name']}/{name}", status)
            self.db.commit()
            return 200, {"ok": True}

    def task_result(self, body):
        task_id = body.get("task_id")
        status = body.get("status") or "succeeded"
        detail = body.get("detail") or ""
        with self.lock:
            row = self.db.execute("SELECT * FROM tasks WHERE id=?", (task_id,)).fetchone()
            if not row:
                return 404, {"code": "TASK_NOT_FOUND", "message": "任务不存在"}
            self.db.execute("UPDATE tasks SET status=?, result=? WHERE id=?", (status, detail, task_id))
            self.db.commit()
            return 200, {"ok": True}

    def config_report(self, body):
        node_id = body.get("node_id")
        path = body.get("path")
        status = body.get("status") or "applied"
        if status not in ("applied", "failed", "missing", "drift"):
            return 400, {"code": "BAD_REQUEST", "message": "非法配置状态"}
        with self.lock:
            row = self.db.execute("SELECT * FROM config_files WHERE node_id=? AND path=?", (node_id, path)).fetchone()
            if not row:
                return 404, {"code": "CONFIG_NOT_FOUND", "message": "配置记录不存在"}
            self.db.execute(
                "UPDATE config_files SET status=?, updated_at=? WHERE node_id=? AND path=?",
                (status, now_ts(), node_id, path),
            )
            self.db.commit()
            return 200, {"ok": True}

    # ---------------- 管理端操作 ----------------
    def nodes_list(self):
        with self.lock:
            rows = self.db.execute(
                """
                SELECT n.*, m.cpu_pct, m.mem_pct, m.disk_pct, m.net_rx_bps, m.net_tx_bps, m.ts AS metric_ts
                FROM nodes n LEFT JOIN metrics m ON m.node_id=n.id
                  AND m.ts=(SELECT MAX(ts) FROM metrics WHERE node_id=n.id)
                ORDER BY n.name
                """
            ).fetchall()
            out = []
            for r in rows:
                node = dict(r)
                _, version, cfg_hash = self.effective_policy_locked(r)
                node["policy_effective_version"] = version
                node["policy_synced"] = bool(r["policy_hash"] and r["policy_hash"] == cfg_hash)
                out.append(node)
            return 200, {"nodes": out}

    def node_detail(self, node_id):
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            metrics = [dict(r) for r in self.db.execute(
                "SELECT * FROM metrics WHERE node_id=? ORDER BY ts DESC LIMIT 60", (node_id,)
            ).fetchall()][::-1]
            processes = [dict(r) for r in self.db.execute(
                "SELECT pid,name,exe,cmdline,cpu_pct,mem_mb,user FROM processes WHERE node_id=? ORDER BY cpu_pct DESC",
                (node_id,),
            ).fetchall()]
            services = [dict(r) for r in self.db.execute(
                "SELECT name,status,updated_at FROM services WHERE node_id=? ORDER BY name", (node_id,)
            ).fetchall()]
            configs = [dict(r) for r in self.db.execute(
                "SELECT path,sha256,version,status,updated_by,updated_at FROM config_files WHERE node_id=? ORDER BY path",
                (node_id,),
            ).fetchall()]
            cfg, version, cfg_hash = self.effective_policy_locked(node)
            data = dict(node)
            data["metrics"] = metrics
            data["processes"] = processes
            data["services"] = services
            data["configs"] = configs
            data["policy_effective_version"] = version
            data["policy_effective_hash"] = cfg_hash
            data["policy_synced"] = bool(node["policy_hash"] and node["policy_hash"] == cfg_hash)
            data["effective_policy"] = cfg
            return 200, {"node": data}

    def create_command(self, body, user, idem_key):
        node_ids = body.get("node_ids") or []
        content = (body.get("content") or "").strip()
        shell = body.get("shell") or "bash"
        try:
            timeout_sec = int(body.get("timeout_sec") or 60)
        except Exception:
            return 400, {"code": "BAD_TIMEOUT", "message": "timeout_sec 必须是整数"}
        if not isinstance(node_ids, list) or not node_ids or not content:
            return 400, {"code": "BAD_REQUEST", "message": "node_ids 与 content 必填"}
        if len(node_ids) > 200:
            return 400, {"code": "TOO_MANY_NODES", "message": "单次最多下发 200 个节点"}
        if len(content) > 16384:
            return 400, {"code": "COMMAND_TOO_LONG", "message": "命令内容上限 16 KB"}
        if len(shell) > 32:
            return 400, {"code": "BAD_SHELL", "message": "非法 shell"}
        with self.lock:
            if idem_key:
                row = self.db.execute("SELECT response FROM idempotency WHERE scope='commands' AND key=?", (idem_key,)).fetchone()
                if row:
                    return 200, json.loads(row["response"])
            for nid in node_ids:
                node = self._node_by_id(nid)
                if not node:
                    return 404, {"code": "NODE_NOT_FOUND", "message": f"节点不存在: {nid}"}
                if node["status"] != "online":
                    return 409, {"code": "NODE_OFFLINE", "message": f"节点不可用: {node['name']} ({node['status']})"}
                cfg, _, _ = self.effective_policy_locked(node)
                if not cfg.get("downlink", {}).get("enabled", True):
                    return 409, {"code": "DOWNLINK_DISABLED", "message": f"节点下行已关闭: {node['name']}"}
                if shell not in cfg.get("command", {}).get("shell_allow", []):
                    return 400, {"code": "SHELL_NOT_ALLOWED", "message": f"shell 不在白名单: {shell}"}
                max_timeout = int(cfg.get("command", {}).get("timeout_sec_max", 3600))
                if timeout_sec < 1 or timeout_sec > max_timeout:
                    return 400, {"code": "BAD_TIMEOUT", "message": f"timeout_sec 超出 1–{max_timeout}"}
            batch_id = "batch-" + uuid.uuid4().hex[:10]
            trace_id = "trace-" + uuid.uuid4().hex[:12]
            ts = now_ts()
            created = []
            for nid in node_ids:
                cmd_id = "cmd-" + uuid.uuid4().hex[:10]
                self.db.execute(
                    "INSERT INTO commands(id,batch_id,trace_id,node_id,shell,content,timeout_sec,status,output,output_bytes,truncated,cancel_requested,created_by,created_at)"
                    " VALUES(?,?,?,?,?,?,?,'pending','',0,0,0,?,?)",
                    (cmd_id, batch_id, trace_id, nid, shell, content, timeout_sec, user["username"], ts),
                )
                self.db.execute(
                    "INSERT INTO tasks(node_id,kind,payload,created_at) VALUES(?,?,?,?)",
                    (nid, "command", json.dumps({"command_id": cmd_id, "shell": shell, "content": content, "timeout_sec": timeout_sec}), ts),
                )
                created.append({"command_id": cmd_id, "node_id": nid, "status": "pending"})
            resp = {"batch_id": batch_id, "trace_id": trace_id, "commands": created}
            self._audit_locked(user["username"], "command.create", batch_id, "ok", f"nodes={len(created)} content={content[:80]}")
            if idem_key:
                self.db.execute(
                    "INSERT INTO idempotency(scope,key,response,created_at) VALUES('commands',?,?,?)",
                    (idem_key, json.dumps(resp, ensure_ascii=False), ts),
                )
            self.db.commit()
            return 201, resp

    def commands_list(self, limit=30):
        with self.lock:
            rows = self.db.execute(
                "SELECT id,batch_id,trace_id,node_id,shell,content,status,exit_code,created_by,created_at,started_at,finished_at"
                " FROM commands ORDER BY created_at DESC LIMIT ?", (limit,)
            ).fetchall()
            return 200, {"commands": [dict(r) for r in rows]}

    def command_detail(self, cmd_id):
        with self.lock:
            row = self.db.execute("SELECT * FROM commands WHERE id=?", (cmd_id,)).fetchone()
            if not row:
                return 404, {"code": "COMMAND_NOT_FOUND", "message": "命令不存在"}
            return 200, {"command": dict(row)}

    def cancel_command(self, cmd_id, user):
        with self.lock:
            row = self.db.execute("SELECT * FROM commands WHERE id=?", (cmd_id,)).fetchone()
            if not row:
                return 404, {"code": "COMMAND_NOT_FOUND", "message": "命令不存在"}
            if row["status"] in ("succeeded", "failed", "canceled", "timeout"):
                return 409, {"code": "ALREADY_TERMINAL", "message": f"命令已处于终态: {row['status']}"}
            self.db.execute(
                "UPDATE commands SET status='canceled', cancel_requested=1, finished_at=? WHERE id=?", (now_ts(), cmd_id)
            )
            self._audit_locked(user["username"], "command.cancel", cmd_id, "ok", "")
            self.db.commit()
            return 200, {"command_id": cmd_id, "status": "canceled"}

    def service_action(self, node_id, name, action, user):
        if action not in ("start", "stop", "restart"):
            return 400, {"code": "BAD_REQUEST", "message": "action 必须是 start/stop/restart"}
        if not SERVICE_NAME_RE.match(name or ""):
            return 400, {"code": "BAD_SERVICE_NAME", "message": "非法服务名"}
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            if node["status"] != "online":
                return 409, {"code": "NODE_OFFLINE", "message": "节点不可用"}
            if name in PROTECTED_SERVICES:
                self._audit_locked(user["username"], "service.denied", f"{node['name']}/{name}", "denied", "保护名单拦截")
                self.db.commit()
                return 403, {"code": "PROTECTED_SERVICE", "message": "保护名单内的服务禁止操作"}
            svc = self.db.execute("SELECT * FROM services WHERE node_id=? AND name=?", (node_id, name)).fetchone()
            if not svc:
                return 404, {"code": "SERVICE_NOT_FOUND", "message": "服务不存在"}
            trace_id = "trace-" + uuid.uuid4().hex[:12]
            ts = now_ts()
            cur = self.db.execute(
                "INSERT INTO tasks(node_id,kind,payload,created_at) VALUES(?,?,?,?)",
                (node_id, "service_action", json.dumps({"service": name, "action": action}), ts),
            )
            self._audit_locked(user["username"], "service.action", f"{node['name']}/{name}", "ok", f"action={action} trace={trace_id}")
            self.db.commit()
            return 202, {"task_id": cur.lastrowid, "trace_id": trace_id, "status": "dispatched"}

    def process_kill(self, node_id, pid, force, user):
        if not isinstance(pid, int) or pid <= 0 or pid > 2**31:
            return 400, {"code": "BAD_PID", "message": "非法 PID"}
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            if node["status"] != "online":
                return 409, {"code": "NODE_OFFLINE", "message": "节点不可用"}
            proc = self.db.execute(
                "SELECT name FROM processes WHERE node_id=? AND pid=?", (node_id, pid)
            ).fetchone()
            pname = (proc["name"] if proc else "").lower()
            if pname in PROTECTED_PROCESSES:
                self._audit_locked(user["username"], "process.denied", f"{node['name']}/{pid}", "denied", pname)
                self.db.commit()
                return 403, {"code": "PROTECTED_PROCESS", "message": "保护名单内的进程禁止结束"}
            ts = now_ts()
            trace_id = "trace-" + uuid.uuid4().hex[:12]
            cur = self.db.execute(
                "INSERT INTO tasks(node_id,kind,payload,created_at) VALUES(?,?,?,?)",
                (node_id, "process_kill", json.dumps({"pid": pid, "force": bool(force), "name": pname}), ts),
            )
            self._audit_locked(user["username"], "process.kill", f"{node['name']}/{pid}", "ok",
                               f"name={pname} force={bool(force)} trace={trace_id}")
            self.db.commit()
            return 202, {"task_id": cur.lastrowid, "trace_id": trace_id, "status": "dispatched"}

    def configs_list(self, node_id=None):
        with self.lock:
            if node_id:
                rows = self.db.execute(
                    "SELECT c.*, n.name AS node_name FROM config_files c LEFT JOIN nodes n ON n.id=c.node_id"
                    " WHERE c.node_id=? ORDER BY c.updated_at DESC", (node_id,)
                ).fetchall()
            else:
                rows = self.db.execute(
                    "SELECT c.node_id,c.path,c.sha256,c.version,c.status,c.updated_by,c.updated_at,n.name AS node_name"
                    " FROM config_files c LEFT JOIN nodes n ON n.id=c.node_id ORDER BY c.updated_at DESC LIMIT 200"
                ).fetchall()
            return 200, {"configs": [dict(r) for r in rows]}

    def config_apply(self, node_id, body, user):
        path = (body.get("path") or "").strip()
        content = body.get("content")
        if not path or content is None:
            return 400, {"code": "BAD_REQUEST", "message": "path 与 content 必填"}
        if not isinstance(path, str) or "\x00" in path or len(path) > 512:
            return 400, {"code": "BAD_PATH", "message": "非法路径"}
        if not isinstance(content, str):
            return 400, {"code": "BAD_CONTENT", "message": "content 必须是字符串"}
        if len(content.encode("utf-8")) > 1024 * 1024:
            return 400, {"code": "TOO_LARGE", "message": "单文件配置上限 1 MB"}
        with self.lock:
            node = self._node_by_id(node_id)
            if not node:
                return 404, {"code": "NODE_NOT_FOUND", "message": "节点不存在"}
            if node["status"] in ("disabled", "rejected"):
                return 409, {"code": "NODE_DISABLED", "message": "节点不可用"}
            cfg, _, _ = self.effective_policy_locked(node)
            backup_keep = int(cfg.get("configpush", {}).get("backup_keep", 3))
            digest = sha256_hex(content)
            row = self.db.execute("SELECT version FROM config_files WHERE node_id=? AND path=?", (node_id, path)).fetchone()
            version = (row["version"] + 1) if row else 1
            ts = now_ts()
            self.db.execute(
                "INSERT INTO config_files(node_id,path,content,sha256,version,status,updated_by,updated_at)"
                " VALUES(?,?,?,?,?,'pending',?,?)"
                " ON CONFLICT(node_id,path) DO UPDATE SET content=excluded.content,sha256=excluded.sha256,"
                " version=excluded.version,status='pending',updated_by=excluded.updated_by,updated_at=excluded.updated_at",
                (node_id, path, content, digest, version, user["username"], ts),
            )
            trace_id = "trace-" + uuid.uuid4().hex[:12]
            cur = self.db.execute(
                "INSERT INTO tasks(node_id,kind,payload,created_at) VALUES(?,?,?,?)",
                (node_id, "config_apply", json.dumps({
                    "path": path, "content": content, "sha256": digest, "backup_keep": backup_keep,
                }), ts),
            )
            self._audit_locked(user["username"], "config.apply", f"{node['name']}:{path}", "ok",
                               f"v{version} sha={digest[:12]} trace={trace_id}")
            self.db.commit()
            return 202, {"task_id": cur.lastrowid, "trace_id": trace_id, "node_id": node_id,
                         "path": path, "version": version, "sha256": digest, "status": "pending"}

    def policies_get(self):
        with self.lock:
            rows = self.db.execute("SELECT * FROM policies ORDER BY scope_type, scope_id").fetchall()
            out = {"schema_version": SCHEMA_VERSION, "global": None, "groups": [], "nodes": [], "versions": []}
            for r in rows:
                item = {
                    "scope_type": r["scope_type"], "scope_id": r["scope_id"],
                    "version": r["version"], "schema_version": r["schema_version"],
                    "config": json.loads(r["config"]), "updated_by": r["updated_by"], "updated_at": r["updated_at"],
                }
                if r["scope_type"] == "global":
                    out["global"] = item
                elif r["scope_type"] == "group":
                    out["groups"].append(item)
                elif r["scope_type"] == "node":
                    out["nodes"].append(item)
            versions = self.db.execute(
                "SELECT scope_type,scope_id,version,schema_version,sha256,created_by,created_at FROM policy_versions"
                " WHERE scope_type='global' AND scope_id='global' ORDER BY version DESC LIMIT 10"
            ).fetchall()
            out["versions"] = [dict(r) for r in versions]
            return 200, out

    def policy_put(self, scope_type, scope_id, body, user):
        base_version = body.get("base_version")
        cfg = body.get("config")
        err = validate_policy(cfg)
        if err:
            return 400, {"code": "INVALID_POLICY", "message": err}
        with self.lock:
            row = self.db.execute(
                "SELECT * FROM policies WHERE scope_type=? AND scope_id=?", (scope_type, scope_id)
            ).fetchone()
            if not row:
                return 404, {"code": "POLICY_NOT_FOUND", "message": "策略不存在"}
            if base_version is None or int(base_version) != row["version"]:
                return 409, {
                    "code": "VERSION_CONFLICT", "message": "策略版本冲突，请刷新后重试",
                    "current": {"version": row["version"], "schema_version": row["schema_version"],
                                "config": json.loads(row["config"])},
                }
            new_version = row["version"] + 1
            cfg_text = json.dumps(cfg, ensure_ascii=False)
            ts = now_ts()
            self.db.execute(
                "UPDATE policies SET config=?, version=?, schema_version=?, updated_by=?, updated_at=? WHERE scope_type=? AND scope_id=?",
                (cfg_text, new_version, SCHEMA_VERSION, user["username"], ts, scope_type, scope_id),
            )
            self.db.execute(
                "INSERT INTO policy_versions(scope_type,scope_id,version,schema_version,config,sha256,created_by,created_at)"
                " VALUES(?,?,?,?,?,?,?,?)",
                (scope_type, scope_id, new_version, SCHEMA_VERSION, cfg_text, sha256_hex(cfg_text), user["username"], ts),
            )
            self._audit_locked(user["username"], "policy.update", f"{scope_type}/{scope_id}", "ok",
                               f"v{row['version']} -> v{new_version}")
            self.db.commit()
            return 200, {"scope_type": scope_type, "scope_id": scope_id, "version": new_version,
                         "schema_version": SCHEMA_VERSION, "config": cfg, "sha256": sha256_hex(cfg_text)}

    def policy_rollback(self, scope_type, scope_id, body, user):
        target_version = body.get("version")
        if not isinstance(target_version, int):
            return 400, {"code": "BAD_REQUEST", "message": "version 必须是整数"}
        with self.lock:
            cur = self.db.execute(
                "SELECT * FROM policies WHERE scope_type=? AND scope_id=?", (scope_type, scope_id)
            ).fetchone()
            if not cur:
                return 404, {"code": "POLICY_NOT_FOUND", "message": "策略不存在"}
            old = self.db.execute(
                "SELECT * FROM policy_versions WHERE scope_type=? AND scope_id=? AND version=?",
                (scope_type, scope_id, target_version),
            ).fetchone()
            if not old:
                return 404, {"code": "VERSION_NOT_FOUND", "message": "目标版本不存在"}
            new_version = cur["version"] + 1
            ts = now_ts()
            self.db.execute(
                "UPDATE policies SET config=?, version=?, updated_by=?, updated_at=? WHERE scope_type=? AND scope_id=?",
                (old["config"], new_version, user["username"], ts, scope_type, scope_id),
            )
            self.db.execute(
                "INSERT INTO policy_versions(scope_type,scope_id,version,schema_version,config,sha256,created_by,created_at)"
                " VALUES(?,?,?,?,?,?,?,?)",
                (scope_type, scope_id, new_version, SCHEMA_VERSION, old["config"], sha256_hex(old["config"]), user["username"], ts),
            )
            self._audit_locked(user["username"], "policy.rollback", f"{scope_type}/{scope_id}", "ok",
                               f"v{cur['version']} -> restore v{target_version}")
            self.db.commit()
            return 200, {"scope_type": scope_type, "scope_id": scope_id, "version": new_version,
                         "schema_version": SCHEMA_VERSION, "config": json.loads(old["config"])}

    def alerts_list(self):
        with self.lock:
            rows = self.db.execute(
                "SELECT a.*, n.name AS node_name FROM alerts a LEFT JOIN nodes n ON n.id=a.node_id ORDER BY a.created_at DESC LIMIT 100"
            ).fetchall()
            return 200, {"alerts": [dict(r) for r in rows]}

    def alert_ack(self, alert_id, user):
        with self.lock:
            row = self.db.execute("SELECT * FROM alerts WHERE id=?", (alert_id,)).fetchone()
            if not row:
                return 404, {"code": "ALERT_NOT_FOUND", "message": "告警不存在"}
            if row["status"] != "firing":
                return 409, {"code": "ALREADY_HANDLED", "message": f"告警状态为 {row['status']}"}
            self.db.execute(
                "UPDATE alerts SET status='acked', acked_by=?, acked_at=?, updated_at=? WHERE id=?",
                (user["username"], now_ts(), now_ts(), alert_id),
            )
            self._audit_locked(user["username"], "alert.ack", alert_id, "ok", row["title"])
            self.db.commit()
            return 200, {"id": alert_id, "status": "acked"}

    def overview(self):
        with self.lock:
            total = self.db.execute("SELECT COUNT(*) FROM nodes").fetchone()[0]
            online = self.db.execute("SELECT COUNT(*) FROM nodes WHERE status='online'").fetchone()[0]
            pending = self.db.execute("SELECT COUNT(*) FROM nodes WHERE status='pending'").fetchone()[0]
            firing = self.db.execute("SELECT COUNT(*) FROM alerts WHERE status='firing'").fetchone()[0]
            audit = [dict(r) for r in self.db.execute(
                "SELECT id,ts,actor,action,target,result FROM audit_logs ORDER BY id DESC LIMIT 6"
            ).fetchall()]
            alerts = [dict(r) for r in self.db.execute(
                "SELECT a.*, n.name AS node_name FROM alerts a LEFT JOIN nodes n ON n.id=a.node_id"
                " WHERE a.status='firing' ORDER BY a.created_at DESC LIMIT 6"
            ).fetchall()]
            g = self.db.execute("SELECT version FROM policies WHERE scope_type='global' AND scope_id='global'").fetchone()
            return 200, {
                "nodes_total": total, "nodes_online": online, "nodes_offline": total - online - pending,
                "nodes_pending": pending, "alerts_firing": firing, "policy_version": g["version"] if g else 0,
                "recent_audit": audit, "firing_alerts": alerts, "server_version": SERVER_VERSION,
            }


def make_handler(store):
    class Handler(BaseHTTPRequestHandler):
        server_version = "HWM/" + SERVER_VERSION

        def log_message(self, fmt, *args):
            if os.environ.get("HWM_VERBOSE"):
                LOG.debug(fmt % args)

        def _base_headers(self):
            headers = {
                "X-Content-Type-Options": "nosniff",
                "X-Frame-Options": "DENY",
                "Referrer-Policy": "no-referrer",
                "Cache-Control": "no-store",
                "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'",
                "X-Request-Id": getattr(self, "request_id", ""),
            }
            if CFG.get("cors_origin"):
                headers["Access-Control-Allow-Origin"] = CFG["cors_origin"]
                headers["Access-Control-Allow-Headers"] = "Content-Type, Authorization, Idempotency-Key"
                headers["Access-Control-Allow-Methods"] = "GET, POST, PUT, DELETE, OPTIONS"
            return headers

        def _log_request(self, code):
            if getattr(self, "_logged", False):
                return
            self._logged = True
            duration_ms = round((time.time() - getattr(self, "_start_ts", time.time())) * 1000, 2)
            bump_metric("requests_total")
            if code >= 400:
                bump_metric("requests_errors")
            LOG.info(
                "request",
                extra={
                    "event": "http_request",
                    "request_id": getattr(self, "request_id", ""),
                    "method": getattr(self, "command", ""),
                    "path": urlparse(getattr(self, "path", "")).path,
                    "status": code,
                    "duration_ms": duration_ms,
                    "client": self.client_address[0] if self.client_address else "",
                    "user": getattr(self, "current_user", ""),
                },
            )

        def _send(self, code, obj):
            body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            for k, v in self._base_headers().items():
                self.send_header(k, v)
            self.end_headers()
            try:
                self.wfile.write(body)
            except Exception:
                pass
            self._log_request(code)

        def _send_text(self, code, content_type, text, filename=None):
            body = text.encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            if filename:
                self.send_header("Content-Disposition", f'attachment; filename="{filename}"')
            for k, v in self._base_headers().items():
                self.send_header(k, v)
            self.end_headers()
            try:
                self.wfile.write(body)
            except Exception:
                pass
            self._log_request(code)

        def _body(self):
            try:
                length = int(self.headers.get("Content-Length") or 0)
            except Exception:
                raise BadRequest("非法 Content-Length")
            if length < 0:
                raise BadRequest("非法 Content-Length")
            if length > CFG["max_body_bytes"]:
                raise PayloadTooLarge("请求体过大")
            if length == 0:
                return {}
            raw = self.rfile.read(length)
            try:
                data = json.loads(raw.decode("utf-8"))
            except Exception:
                raise BadRequest("请求体不是合法 JSON")
            if not isinstance(data, dict):
                raise BadRequest("请求体必须是 JSON 对象")
            return data

        def _token(self):
            hdr = self.headers.get("Authorization") or ""
            return hdr[7:].strip() if hdr.startswith("Bearer ") else ""

        def do_OPTIONS(self):
            self._send(204, {})

        def _dispatch(self, method):
            self._start_ts = time.time()
            self.request_id = uuid.uuid4().hex[:16]
            self.current_user = ""
            self._logged = False
            parsed = urlparse(self.path)
            path = parsed.path.rstrip("/") or "/"
            query = parse_qs(parsed.query)
            try:
                client_ip = self.client_address[0] if self.client_address else "unknown"
                if path not in ("/healthz", "/readyz", "/metrics") and not check_rate_limit(client_ip):
                    bump_metric("rate_limited")
                    return self._send(429, {"code": "RATE_LIMITED", "message": "请求过于频繁，请稍后重试",
                                            "request_id": self.request_id})
                if path in ("/healthz", "/readyz"):
                    db_ok = True
                    try:
                        with store.lock:
                            store.db.execute("SELECT 1").fetchone()
                    except Exception:
                        db_ok = False
                    try:
                        usage = shutil.disk_usage(os.path.dirname(store.db_path) or ".")
                        disk_free_mb = round(usage.free / (1024 * 1024), 1)
                    except Exception:
                        disk_free_mb = -1
                    status = "ok" if db_ok else "degraded"
                    return self._send(200 if db_ok else 503, {
                        "status": status, "version": SERVER_VERSION, "db": db_ok,
                        "disk_free_mb": disk_free_mb, "uptime_sec": round(time.time() - START_TIME, 1),
                        "tls": bool(getattr(self.server, "tls_enabled", False)),
                    })
                if path == "/metrics" and method == "GET":
                    with METRICS_LOCK:
                        counters = dict(METRICS)
                    with store.lock:
                        nodes_online = store.db.execute("SELECT COUNT(*) FROM nodes WHERE status='online'").fetchone()[0]
                        nodes_total = store.db.execute("SELECT COUNT(*) FROM nodes").fetchone()[0]
                        alerts_firing = store.db.execute("SELECT COUNT(*) FROM alerts WHERE status='firing'").fetchone()[0]
                        sessions = store.db.execute("SELECT COUNT(*) FROM sessions WHERE expires_at>?", (now_ts(),)).fetchone()[0]
                        audit_count = store.db.execute("SELECT COUNT(*) FROM audit_logs").fetchone()[0]
                    lines = [
                        "# HELP hwm_requests_total Total HTTP requests",
                        "# TYPE hwm_requests_total counter",
                        f"hwm_requests_total {counters.get('requests_total', 0)}",
                        f"hwm_request_errors_total {counters.get('requests_errors', 0)}",
                        f"hwm_auth_failures_total {counters.get('auth_failures', 0)}",
                        f"hwm_login_locked_total {counters.get('login_locked', 0)}",
                        f"hwm_rate_limited_total {counters.get('rate_limited', 0)}",
                        f"hwm_commands_created_total {counters.get('commands_created', 0)}",
                        f"hwm_configs_applied_total {counters.get('configs_applied', 0)}",
                        f"hwm_policy_updates_total {counters.get('policy_updates', 0)}",
                        f"hwm_nodes_online {nodes_online}",
                        f"hwm_nodes_total {nodes_total}",
                        f"hwm_alerts_firing {alerts_firing}",
                        f"hwm_sessions_active {sessions}",
                        f"hwm_audit_records {audit_count}",
                        f"hwm_uptime_seconds {round(time.time() - START_TIME, 1)}",
                    ]
                    return self._send_text(200, "text/plain; version=0.0.4; charset=utf-8", "\n".join(lines) + "\n")
                if path == "/api/v1/auth/login" and method == "POST":
                    body = self._body()
                    username = body.get("username")
                    if login_is_locked(client_ip, username):
                        bump_metric("login_locked")
                        return self._send(429, {"code": "LOGIN_LOCKED", "message": "登录失败次数过多，请稍后重试",
                                                "request_id": self.request_id})
                    code, obj = store.login(username, body.get("password"))
                    if code == 401:
                        bump_metric("auth_failures")
                        if record_login_fail(client_ip, username):
                            bump_metric("login_locked")
                    else:
                        clear_login_fail(client_ip, username)
                        self.current_user = (obj.get("user") or {}).get("username", "")
                    obj["request_id"] = self.request_id
                    return self._send(code, obj)
                if path.startswith("/api/v1/agent/"):
                    body = self._body()
                    if path == "/api/v1/agent/enroll" and method == "POST":
                        code, obj = store.enroll(body)
                        return self._send(code, obj)
                    if path == "/api/v1/agent/heartbeat" and method == "POST":
                        code, obj = store.heartbeat(body)
                        return self._send(code, obj)
                    if path == "/api/v1/agent/tasks" and method == "GET":
                        code, obj = store.agent_tasks((query.get("node_id") or [""])[0])
                        return self._send(code, obj)
                    if path == "/api/v1/agent/command-output" and method == "POST":
                        code, obj = store.command_output(body)
                        return self._send(code, obj)
                    if path == "/api/v1/agent/command-result" and method == "POST":
                        code, obj = store.command_result(body)
                        return self._send(code, obj)
                    if path == "/api/v1/agent/command-status" and method == "GET":
                        code, obj = store.agent_command_status(
                            (query.get("command_id") or [""])[0], (query.get("node_id") or [""])[0]
                        )
                        return self._send(code, obj)
                    if path == "/api/v1/agent/service-state" and method == "POST":
                        code, obj = store.service_state(body)
                        return self._send(code, obj)
                    if path == "/api/v1/agent/task-result" and method == "POST":
                        code, obj = store.task_result(body)
                        return self._send(code, obj)
                    if path == "/api/v1/agent/config-report" and method == "POST":
                        code, obj = store.config_report(body)
                        return self._send(code, obj)
                    return self._send(404, {"code": "NOT_FOUND", "message": "未知 Agent 接口"})

                token = self._token()
                user = store.authenticate(token)
                if not user:
                    return self._send(401, {"code": "UNAUTHORIZED", "message": "未登录或会话已过期"})
                self.current_user = user["username"]

                if path == "/api/v1/auth/logout" and method == "POST":
                    code, obj = store.logout(token, user)
                    return self._send(code, obj)
                if path == "/api/v1/auth/me" and method == "GET":
                    return self._send(200, {"user": user})
                if path == "/api/v1/auth/change-password" and method == "POST":
                    body = self._body()
                    code, obj = store.change_password(user, body.get("old_password"), body.get("new_password"))
                    return self._send(code, obj)

                parts = path.strip("/").split("/")
                is_admin = user["role"] == "admin"
                can_write = user["role"] in WRITE_ROLES

                # 管理员专属写操作
                if method in ("POST", "PUT", "DELETE"):
                    admin_only = (
                        path.startswith("/api/v1/users")
                        or path.startswith("/api/v1/enrollment-tokens")
                        or (len(parts) == 5 and parts[:3] == ["api", "v1", "nodes"] and parts[4] in ("approve", "reject", "disable", "enable"))
                        or (len(parts) == 4 and parts[:3] == ["api", "v1", "nodes"] and method in ("PUT", "DELETE"))
                        or (len(parts) == 5 and parts[:3] == ["api", "v1", "policies"] and method == "PUT")
                        or (len(parts) == 6 and parts[:3] == ["api", "v1", "policies"] and parts[5] == "rollback")
                    )
                    if admin_only and not is_admin:
                        return self._send(403, {"code": "FORBIDDEN", "message": "需要管理员权限"})
                    if not can_write and not is_admin:
                        return self._send(403, {"code": "FORBIDDEN", "message": "只读角色禁止写操作"})

                if path == "/api/v1/system/version" and method == "GET":
                    return self._send(200, {
                        "server_version": SERVER_VERSION, "protocol_version": PROTOCOL_VERSION,
                        "policy_schema_version": SCHEMA_VERSION, "console_latest": SERVER_VERSION,
                    })
                if path == "/api/v1/overview" and method == "GET":
                    code, obj = store.overview()
                    return self._send(code, obj)
                if path == "/api/v1/nodes" and method == "GET":
                    code, obj = store.nodes_list()
                    return self._send(code, obj)
                if len(parts) >= 4 and parts[:3] == ["api", "v1", "nodes"]:
                    node_id = unquote(parts[3])
                    if len(parts) == 4 and method == "GET":
                        code, obj = store.node_detail(node_id)
                        return self._send(code, obj)
                    if len(parts) == 4 and method == "PUT":
                        code, obj = store.node_update(node_id, self._body(), user)
                        return self._send(code, obj)
                    if len(parts) == 4 and method == "DELETE":
                        code, obj = store.node_action(node_id, "delete", user)
                        return self._send(code, obj)
                    if len(parts) == 5 and parts[4] in ("approve", "reject", "disable", "enable") and method == "POST":
                        code, obj = store.node_action(node_id, parts[4], user)
                        return self._send(code, obj)
                    if len(parts) == 7 and parts[4] == "services" and parts[6] == "action" and method == "POST":
                        body = self._body()
                        code, obj = store.service_action(node_id, unquote(parts[5]), body.get("action") or "", user)
                        return self._send(code, obj)
                    if len(parts) == 7 and parts[4] == "processes" and parts[6] == "kill" and method == "POST":
                        body = self._body()
                        try:
                            pid = int(unquote(parts[5]))
                        except ValueError:
                            return self._send(400, {"code": "BAD_PID", "message": "pid 必须是整数"})
                        code, obj = store.process_kill(node_id, pid, bool(body.get("force")), user)
                        return self._send(code, obj)
                    if len(parts) == 5 and parts[4] == "configs" and method == "POST":
                        code, obj = store.config_apply(node_id, self._body(), user)
                        if code == 202:
                            bump_metric("configs_applied")
                        return self._send(code, obj)
                if path == "/api/v1/commands" and method == "GET":
                    try:
                        limit = int((query.get("limit") or ["30"])[0])
                    except ValueError:
                        return self._send(400, {"code": "BAD_REQUEST", "message": "limit 必须是整数"})
                    code, obj = store.commands_list(min(max(limit, 1), 200))
                    return self._send(code, obj)
                if path == "/api/v1/commands" and method == "POST":
                    code, obj = store.create_command(self._body(), user, self.headers.get("Idempotency-Key"))
                    if code in (200, 201):
                        bump_metric("commands_created")
                    return self._send(code, obj)
                if len(parts) == 4 and parts[:3] == ["api", "v1", "commands"] and method == "GET":
                    code, obj = store.command_detail(unquote(parts[3]))
                    return self._send(code, obj)
                if len(parts) == 5 and parts[:3] == ["api", "v1", "commands"] and parts[4] == "cancel" and method == "POST":
                    code, obj = store.cancel_command(unquote(parts[3]), user)
                    return self._send(code, obj)
                if path == "/api/v1/configs" and method == "GET":
                    code, obj = store.configs_list((query.get("node_id") or [None])[0])
                    return self._send(code, obj)
                if path == "/api/v1/policies" and method == "GET":
                    code, obj = store.policies_get()
                    return self._send(code, obj)
                if len(parts) == 5 and parts[:3] == ["api", "v1", "policies"] and method == "PUT":
                    code, obj = store.policy_put(parts[3], unquote(parts[4]), self._body(), user)
                    if code == 200:
                        bump_metric("policy_updates")
                    return self._send(code, obj)
                if len(parts) == 6 and parts[:3] == ["api", "v1", "policies"] and parts[5] == "rollback" and method == "POST":
                    code, obj = store.policy_rollback(parts[3], unquote(parts[4]), self._body(), user)
                    return self._send(code, obj)
                if path == "/api/v1/audit-logs" and method == "GET":
                    try:
                        limit = int((query.get("limit") or ["100"])[0])
                    except ValueError:
                        return self._send(400, {"code": "BAD_REQUEST", "message": "limit 必须是整数"})
                    return self._send(200, store.audit_list(min(max(limit, 1), 500)))
                if path == "/api/v1/audit-logs/verify" and method == "GET":
                    return self._send(200, store.verify_audit())
                if path == "/api/v1/audit-logs/anchors" and method == "GET":
                    with store.lock:
                        rows = store.db.execute(
                            "SELECT id,ts,head_hash,count FROM audit_anchors ORDER BY id DESC LIMIT 50"
                        ).fetchall()
                    return self._send(200, {"anchors": [dict(r) for r in rows]})
                if path == "/api/v1/audit-logs/export" and method == "GET":
                    fmt = (query.get("format") or ["csv"])[0]
                    ctype, text = store.audit_export("json" if fmt == "json" else "csv")
                    return self._send_text(200, ctype, text, "hwm-audit." + ("json" if fmt == "json" else "csv"))
                if path == "/api/v1/alerts" and method == "GET":
                    code, obj = store.alerts_list()
                    return self._send(code, obj)
                if len(parts) == 5 and parts[:3] == ["api", "v1", "alerts"] and parts[4] == "ack" and method == "POST":
                    code, obj = store.alert_ack(unquote(parts[3]), user)
                    return self._send(code, obj)
                if path == "/api/v1/enrollment-tokens" and method == "GET":
                    code, obj = store.token_list()
                    return self._send(code, obj)
                if path == "/api/v1/enrollment-tokens" and method == "POST":
                    code, obj = store.token_create(self._body(), user)
                    return self._send(code, obj)
                if len(parts) == 4 and parts[:3] == ["api", "v1", "enrollment-tokens"] and method == "DELETE":
                    code, obj = store.token_revoke(unquote(parts[3]), user)
                    return self._send(code, obj)
                if path == "/api/v1/users" and method == "GET":
                    code, obj = store.users_list()
                    return self._send(code, obj)
                if path == "/api/v1/users" and method == "POST":
                    code, obj = store.user_create(self._body(), user)
                    return self._send(code, obj)
                if len(parts) == 4 and parts[:3] == ["api", "v1", "users"] and method == "PUT":
                    try:
                        uid = int(parts[3])
                    except ValueError:
                        return self._send(400, {"code": "BAD_ID", "message": "用户 id 必须是整数"})
                    code, obj = store.user_update(uid, self._body(), user)
                    return self._send(code, obj)
                if len(parts) == 4 and parts[:3] == ["api", "v1", "users"] and method == "DELETE":
                    try:
                        uid = int(parts[3])
                    except ValueError:
                        return self._send(400, {"code": "BAD_ID", "message": "用户 id 必须是整数"})
                    code, obj = store.user_delete(uid, user)
                    return self._send(code, obj)
                return self._send(404, {"code": "NOT_FOUND", "message": "接口不存在"})
            except PayloadTooLarge:
                return self._send(413, {"code": "PAYLOAD_TOO_LARGE", "message": "请求体过大",
                                        "request_id": self.request_id})
            except BadRequest as exc:
                return self._send(400, {"code": "BAD_REQUEST", "message": str(exc),
                                        "request_id": self.request_id})
            except sqlite3.Error as exc:
                LOG.exception("database error", extra={"request_id": self.request_id, "method": method, "path": path})
                return self._send(503, {"code": "DB_UNAVAILABLE", "message": "数据库暂时不可用",
                                        "request_id": self.request_id})
            except Exception as exc:  # noqa: BLE001
                LOG.exception("unhandled error", extra={"request_id": self.request_id, "method": method, "path": path})
                return self._send(500, {"code": "INTERNAL", "message": "服务内部错误",
                                        "request_id": self.request_id})

        def do_GET(self):
            self._dispatch("GET")

        def do_POST(self):
            self._dispatch("POST")

        def do_PUT(self):
            self._dispatch("PUT")

        def do_DELETE(self):
            self._dispatch("DELETE")

    return Handler


class HwmHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    tls_enabled = False


def offline_watchdog(store, stop_event):
    while not stop_event.wait(1.5):
        try:
            with store.lock:
                rows = store.db.execute("SELECT * FROM nodes WHERE status='online'").fetchall()
                ts = now_ts()
                for node in rows:
                    cfg, _, _ = store.effective_policy_locked(node)
                    timeout = float(cfg.get("agent", {}).get("heartbeat_timeout_sec", 15))
                    if ts - (node["last_seen"] or 0) > timeout:
                        store.db.execute("UPDATE nodes SET status='offline' WHERE id=?", (node["id"],))
                        store._audit_locked("system", "node.offline", node["id"], "ok", node["name"])
                        store._ensure_alert_locked(node["id"], "node_offline", "critical",
                                                   f"{node['name']} 离线超过 {int(timeout)}s")
                store.db.commit()
        except Exception as exc:  # noqa: BLE001
            LOG.exception("offline watchdog error")


def anchor_loop(store, stop_event):
    while not stop_event.wait(60):
        try:
            store.write_anchor()
        except Exception:
            LOG.exception("audit anchor error")


def backup_loop(store, stop_event, backup_dir, interval_hours, keep):
    interval = max(1, interval_hours) * 3600
    while not stop_event.wait(interval):
        try:
            store.backup(backup_dir, keep)
        except Exception:
            LOG.exception("database backup error")


def main():
    # 提前加载 --env-file，确保后续默认值来自环境文件
    pre = argparse.ArgumentParser(add_help=False)
    pre.add_argument("--env-file", default=os.environ.get("HWM_ENV_FILE", ""))
    known, _ = pre.parse_known_args()
    load_env_file(known.env_file)

    parser = argparse.ArgumentParser(description="HWM 主机与工作机管理端服务端")
    parser.add_argument("--env-file", default=os.environ.get("HWM_ENV_FILE", ""))
    parser.add_argument("--host", default=env_str("HWM_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=env_int("HWM_PORT", 18443, 1, 65535))
    parser.add_argument("--db", default=env_str("HWM_DB", os.path.join(os.path.dirname(os.path.abspath(__file__)), "hwm.db")))
    parser.add_argument("--reset", action="store_true", help="清空并重建数据库（慎用）")
    parser.add_argument("--demo", action="store_true", help="写入离线示例节点用于界面演示")
    parser.add_argument("--tls-cert", default=env_str("HWM_TLS_CERT", ""))
    parser.add_argument("--tls-key", default=env_str("HWM_TLS_KEY", ""))
    parser.add_argument("--log-file", default=env_str("HWM_LOG_FILE", ""))
    parser.add_argument("--log-level", default=env_str("HWM_LOG_LEVEL", "INFO"))
    parser.add_argument("--backup-dir", default=env_str("HWM_BACKUP_DIR", ""))
    parser.add_argument("--backup-interval-hours", type=int, default=env_int("HWM_BACKUP_INTERVAL_HOURS", 24, 1, 168))
    parser.add_argument("--backup-keep", type=int, default=env_int("HWM_BACKUP_KEEP", 14, 1, 365))
    parser.add_argument("--rate-limit", type=int, default=env_int("HWM_RATE_LIMIT_PER_MIN", 1200, 10, 1000000))
    parser.add_argument("--login-max-fail", type=int, default=env_int("HWM_LOGIN_MAX_FAIL", 10, 3, 1000))
    parser.add_argument("--login-lock-sec", type=int, default=env_int("HWM_LOGIN_LOCK_SEC", 300, 10, 86400))
    parser.add_argument("--max-body-bytes", type=int, default=env_int("HWM_MAX_BODY_BYTES", 2 * 1024 * 1024, 1024, 64 * 1024 * 1024))
    parser.add_argument("--cors-origin", default=env_str("HWM_CORS_ORIGIN", ""))
    parser.add_argument("--session-ttl-sec", type=int, default=env_int("HWM_SESSION_TTL_SEC", DEFAULT_SESSION_TTL_SEC, 300, 7 * 86400))
    args = parser.parse_args()

    CFG.update({
        "max_body_bytes": args.max_body_bytes,
        "rate_limit_per_min": args.rate_limit,
        "login_max_fail": args.login_max_fail,
        "login_lock_sec": args.login_lock_sec,
        "cors_origin": args.cors_origin,
        "session_ttl_sec": args.session_ttl_sec,
    })
    setup_logging(args.log_file, args.log_level)

    store = Store(args.db, reset=args.reset, demo_seed=args.demo)
    stop_event = threading.Event()
    threading.Thread(target=offline_watchdog, args=(store, stop_event), daemon=True).start()
    threading.Thread(target=anchor_loop, args=(store, stop_event), daemon=True).start()
    if args.backup_dir:
        threading.Thread(
            target=backup_loop,
            args=(store, stop_event, args.backup_dir, args.backup_interval_hours, args.backup_keep),
            daemon=True,
        ).start()

    httpd = HwmHTTPServer((args.host, args.port), make_handler(store))
    scheme = "http"
    if args.tls_cert and args.tls_key:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        try:
            ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        except Exception:
            pass
        ctx.load_cert_chain(certfile=args.tls_cert, keyfile=args.tls_key)
        httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
        httpd.tls_enabled = True
        scheme = "https"

    def _shutdown(signum, _frame):
        LOG.info("收到退出信号，准备优雅停机", extra={"event": "shutdown", "signal": signum})
        stop_event.set()
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    try:
        signal.signal(signal.SIGINT, _shutdown)
        if hasattr(signal, "SIGTERM"):
            signal.signal(signal.SIGTERM, _shutdown)
    except Exception:
        pass

    LOG.info("服务端启动", extra={"event": "server.start", "host": args.host, "port": args.port,
                                "tls": httpd.tls_enabled, "version": SERVER_VERSION})
    print(f"[hwm-server] listening {scheme}://{args.host}:{args.port}  version={SERVER_VERSION}", flush=True)
    print("[hwm-server] 初始账号：admin/admin123（管理员） operator/operator123（操作员） viewer/viewer123（只读）", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        stop_event.set()
        try:
            httpd.shutdown()
        except Exception:
            pass
        httpd.server_close()
        LOG.info("服务端已停止", extra={"event": "server.stop"})


if __name__ == "__main__":
    main()
