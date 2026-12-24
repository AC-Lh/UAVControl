#!/usr/bin/env python3
"""HWM 节点代理（真实执行版）。

支持 Windows 与 Linux（含树莓派）：
- 一次性令牌注册（待管理员批准后上线）
- 心跳、真实 CPU/内存/磁盘/网络指标、进程快照、服务列表
- 真实命令执行与流式输出（超时/取消杀进程树）
- 服务启停/重启、结束进程
- 配置下发落地（允许根目录校验、多版本备份、原子替换、漂移上报）
- 下行策略同步（版本 + 哈希）
"""
import argparse
import csv
import hashlib
import json
import logging
import logging.handlers
import os
import platform
import random
import shutil
import signal
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

try:
    import psutil
except ImportError:
    psutil = None

LOG = logging.getLogger("hwm-agent")
SSL_CONTEXT = None


def setup_logging(log_file="", level="INFO"):
    LOG.setLevel(getattr(logging, level.upper(), logging.INFO))
    LOG.handlers.clear()
    LOG.propagate = False
    fmt = logging.Formatter("%(asctime)s %(levelname)s %(message)s")
    stderr = logging.StreamHandler(sys.stderr)
    stderr.setFormatter(fmt)
    LOG.addHandler(stderr)
    if log_file:
        os.makedirs(os.path.dirname(os.path.abspath(log_file)), exist_ok=True)
        fh = logging.handlers.RotatingFileHandler(log_file, maxBytes=5 * 1024 * 1024, backupCount=3, encoding="utf-8")
        fh.setFormatter(fmt)
        LOG.addHandler(fh)

PROTECTED_SERVICES = {"hwm-agent", "HWM Agent", "hwm-agent.exe"}
PROTECTED_PROCESSES = {
    "system", "idle", "registry", "memory compression", "csrss.exe", "wininit.exe",
    "lsass.exe", "smss.exe", "services.exe", "winlogon.exe", "hwm-agent", "hwm-agent.exe",
}


def http_json(url, method="GET", body=None, timeout=10):
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(
        url, data=data, method=method,
        headers={"Content-Type": "application/json"},
    )
    try:
        if SSL_CONTEXT is not None:
            with urllib.request.urlopen(req, timeout=timeout, context=SSL_CONTEXT) as resp:
                raw = resp.read().decode("utf-8") or "{}"
                return resp.status, json.loads(raw)
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8") or "{}"
            return resp.status, json.loads(raw)
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8") or "{}"
        try:
            return exc.code, json.loads(raw)
        except Exception:
            return exc.code, {"code": "HTTP_ERROR", "message": raw}
    except Exception as exc:  # noqa: BLE001
        return 0, {"code": "NETWORK_ERROR", "message": str(exc)}


def sha256_text(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


class Agent:
    def __init__(self, args):
        self.args = args
        self.base = args.server.rstrip("/")
        self.data_dir = os.path.abspath(os.path.expanduser(args.data_dir))
        os.makedirs(self.data_dir, exist_ok=True)
        self.state_path = os.path.join(self.data_dir, "agent.json")
        self.state = self._load_state()
        self.node_id = self.state.get("node_id") or ""
        self.allowed_roots = [os.path.realpath(os.path.expanduser(p)) for p in args.allowed_root]
        for root in self.allowed_roots:
            os.makedirs(root, exist_ok=True)
        self.stop_event = threading.Event()
        self.heartbeat_sec = args.interval
        self.policy_version = 0
        self.policy_hash = ""
        self.services_cache = []
        self.services_at = 0.0
        self.processes_cache = []
        self.seq_lock = threading.Lock()
        self.command_sem = threading.Semaphore(4)
        self._last_net = None
        self._last_net_ts = time.time()
        if psutil:
            psutil.cpu_percent(interval=None)

    def _load_state(self):
        try:
            with open(self.state_path, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            return {}

    def _save_state(self):
        tmp = self.state_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(self.state, f, ensure_ascii=False, indent=2)
        os.replace(tmp, self.state_path)

    def _log(self, msg):
        LOG.info("[%s] %s", self.args.name, msg)

    # ---------------- 注册 ----------------
    def enroll(self):
        if not self.args.token:
            self._log("未提供注册令牌，且本地无 node_id，无法注册")
            return False
        code, data = http_json(self.base + "/api/v1/agent/enroll", "POST", {
            "token": self.args.token,
            "name": self.args.name,
            "type": self.args.type,
            "group": self.args.group,
            "labels": self.args.labels,
            "version": self.args.version,
            "os": platform.platform(),
        })
        if code == 200 and data.get("node_id"):
            self.node_id = data["node_id"]
            self.state["node_id"] = self.node_id
            self.state["server"] = self.base
            self._save_state()
            self._log(f"注册成功 node_id={self.node_id} status={data.get('status')}")
            return True
        self._log(f"注册失败: {code} {data.get('message') or data}")
        return False

    # ---------------- 采集 ----------------
    def collect_metrics(self):
        if not psutil:
            return {"cpu_pct": 0, "mem_pct": 0, "disk_pct": 0, "net_rx_bps": 0, "net_tx_bps": 0, "load1": 0}
        cpu = psutil.cpu_percent(interval=None)
        mem = psutil.virtual_memory().percent
        try:
            root = os.path.abspath(os.sep)
            disk = psutil.disk_usage(root).percent
        except Exception:
            disk = 0.0
        rx_bps = tx_bps = 0.0
        try:
            net = psutil.net_io_counters()
            now = time.time()
            if self._last_net is not None and now > self._last_net_ts:
                dt = now - self._last_net_ts
                rx_bps = max(0.0, (net.bytes_recv - self._last_net.bytes_recv) / dt)
                tx_bps = max(0.0, (net.bytes_sent - self._last_net.bytes_sent) / dt)
            self._last_net = net
            self._last_net_ts = now
        except Exception:
            pass
        try:
            load1 = psutil.getloadavg()[0]
        except Exception:
            load1 = 0.0
        return {
            "cpu_pct": round(cpu, 1), "mem_pct": round(mem, 1), "disk_pct": round(disk, 1),
            "net_rx_bps": round(rx_bps, 1), "net_tx_bps": round(tx_bps, 1), "load1": round(load1, 2),
        }

    def collect_processes(self):
        if not psutil:
            return []
        out = []
        if os.name == "nt":
            try:
                cp = subprocess.run(["tasklist", "/FO", "CSV", "/NH"], capture_output=True,
                                    text=True, timeout=8, errors="replace")
                rows = list(csv.reader(cp.stdout.splitlines()))
                base = []
                for row in rows:
                    if len(row) < 5:
                        continue
                    try:
                        pid = int(row[1].strip())
                        mem_kb = int("".join(ch for ch in row[4] if ch.isdigit()) or 0)
                    except Exception:
                        continue
                    base.append({"pid": pid, "name": row[0].strip(), "mem_mb": round(mem_kb / 1024.0, 1)})
                base.sort(key=lambda x: x["mem_mb"], reverse=True)
                for item in base[:60]:
                    entry = {
                        "pid": item["pid"], "name": item["name"], "exe": "", "cmdline": "",
                        "cpu_pct": 0.0, "mem_mb": item["mem_mb"], "user": "",
                    }
                    if len(out) < 40:
                        try:
                            p = psutil.Process(item["pid"])
                            entry["exe"] = p.exe() or ""
                            entry["cmdline"] = " ".join(p.cmdline() or [])
                            entry["user"] = p.username() or ""
                            entry["cpu_pct"] = round(float(p.cpu_percent(interval=None) or 0.0), 1)
                        except Exception:
                            pass
                    out.append(entry)
                return out
            except Exception:
                return []
        try:
            for p in psutil.process_iter(attrs=["pid", "name", "exe", "cmdline", "cpu_percent", "memory_info", "username"]):
                try:
                    info = p.info
                    mi = info.get("memory_info")
                    cmd = info.get("cmdline") or []
                    out.append({
                        "pid": info.get("pid") or 0,
                        "name": info.get("name") or "",
                        "exe": info.get("exe") or "",
                        "cmdline": " ".join(cmd) if isinstance(cmd, list) else str(cmd),
                        "cpu_pct": round(float(info.get("cpu_percent") or 0.0), 1),
                        "mem_mb": round((mi.rss if mi else 0) / (1024 * 1024), 1),
                        "user": info.get("username") or "",
                    })
                except (psutil.NoSuchProcess, psutil.AccessDenied, psutil.ZombieProcess):
                    continue
        except Exception:
            return out
        out.sort(key=lambda x: (x["cpu_pct"], x["mem_mb"]), reverse=True)
        return out[:60]

    def collect_services(self):
        result = []
        try:
            if os.name == "nt":
                ps = ["powershell", "-NoProfile", "-Command",
                      "Get-Service | Select-Object -First 120 Name,Status | ConvertTo-Json -Compress"]
                cp = subprocess.run(ps, capture_output=True, text=True, timeout=12,
                                    encoding="utf-8", errors="replace")
                if cp.returncode == 0 and cp.stdout.strip():
                    data = json.loads(cp.stdout.strip())
                    if isinstance(data, dict):
                        data = [data]
                    for item in data:
                        st = item.get("Status", "")
                        if isinstance(st, int):
                            status = "running" if st == 4 else ("stopped" if st == 1 else "unknown")
                        else:
                            s = str(st).lower()
                            status = "running" if s.startswith("run") else (
                                "stopped" if s.startswith("stop") else "unknown")
                        result.append({"name": item.get("Name") or "", "status": status})
            else:
                cp = subprocess.run(
                    ["systemctl", "list-units", "--type=service", "--all", "--no-pager", "--plain", "--no-legend"],
                    capture_output=True, text=True, timeout=8, encoding="utf-8", errors="replace",
                )
                if cp.returncode == 0:
                    for line in cp.stdout.splitlines():
                        parts = line.split()
                        if len(parts) >= 4:
                            unit = parts[0]
                            if unit.endswith(".service"):
                                unit = unit[:-8]
                            active = parts[2] if len(parts) > 2 else ""
                            sub = parts[3] if len(parts) > 3 else ""
                            if sub == "running" or active == "active":
                                status = "running"
                            elif active == "failed" or sub == "failed":
                                status = "failed"
                            else:
                                status = "stopped"
                            result.append({"name": unit, "status": status})
        except Exception:
            return list(self.services_cache)
        return result

    def _services_loop(self):
        while not self.stop_event.is_set():
            try:
                self.services_cache = self.collect_services()
            except Exception:
                pass
            self.stop_event.wait(20)

    def _processes_loop(self):
        while not self.stop_event.is_set():
            try:
                self.processes_cache = self.collect_processes()
            except Exception:
                pass
            self.stop_event.wait(5)

    def config_hashes(self):
        out = {}
        configs = self.state.get("configs") or {}
        for path in configs.keys():
            if os.path.isfile(path):
                try:
                    out[path] = sha256_file(path)
                except Exception:
                    out[path] = "missing"
            else:
                out[path] = "missing"
        return out

    # ---------------- 心跳 ----------------
    def heartbeat_loop(self):
        pending_logged = False
        backoff = 1.0
        while not self.stop_event.is_set():
            if not self.node_id:
                if not self.enroll():
                    self.stop_event.wait(min(30.0, backoff) + random.uniform(0, 0.5))
                    backoff = min(30.0, backoff * 2)
                    continue
                backoff = 1.0
            payload = {
                "node_id": self.node_id,
                "agent_version": self.args.version,
                "os": platform.platform(),
                "metrics": self.collect_metrics(),
                "processes": list(self.processes_cache),
                "services": list(self.services_cache),
                "config_hashes": self.config_hashes(),
                "policy_version": self.policy_version,
                "policy_hash": self.policy_hash,
            }
            code, data = http_json(self.base + "/api/v1/agent/heartbeat", "POST", payload)
            if code == 200:
                pending_logged = False
                backoff = 1.0
                new_ver = int(data.get("policy_version") or 0)
                new_hash = data.get("policy_hash") or ""
                if new_hash and new_hash != self.policy_hash:
                    self.policy_version = new_ver
                    self.policy_hash = new_hash
                    policy = data.get("policy") or {}
                    hb = int((policy.get("agent") or {}).get("heartbeat_interval_sec") or self.args.interval)
                    self.heartbeat_sec = max(1, min(30, hb))
                    self._log(f"策略已同步 v{new_ver} hash={new_hash}")
                self.heartbeat_sec = max(1, int(data.get("heartbeat_interval_sec") or self.heartbeat_sec))
            elif code == 403 and data.get("code") == "NODE_PENDING":
                if not pending_logged:
                    self._log("等待管理员在管理端批准节点…")
                    pending_logged = True
                self.heartbeat_sec = 3
            elif code == 404 and self.args.token:
                self._log("服务端不存在该节点，尝试重新注册")
                self.node_id = ""
                self.state.pop("node_id", None)
                self._save_state()
            else:
                self._log(f"心跳失败: {code} {data.get('message') or data}")
                self.heartbeat_sec = min(30.0, backoff)
                backoff = min(30.0, backoff * 2)
            self.stop_event.wait(self.heartbeat_sec + random.uniform(0, 0.3))

    # ---------------- 任务 ----------------
    def task_loop(self):
        backoff = 0.4
        while not self.stop_event.is_set():
            if not self.node_id:
                self.stop_event.wait(0.5)
                continue
            code, data = http_json(self.base + f"/api/v1/agent/tasks?node_id={urllib.parse.quote(self.node_id)}")
            if code == 200:
                backoff = 0.4
                for task in data.get("tasks") or []:
                    kind = task.get("kind")
                    if kind == "command":
                        threading.Thread(target=self._handle_command, args=(task,), daemon=True).start()
                    elif kind == "service_action":
                        threading.Thread(target=self._handle_service, args=(task,), daemon=True).start()
                    elif kind == "process_kill":
                        threading.Thread(target=self._handle_kill, args=(task,), daemon=True).start()
                    elif kind == "config_apply":
                        threading.Thread(target=self._handle_config, args=(task,), daemon=True).start()
                    else:
                        LOG.warning("未知任务类型: %s", kind)
                self.stop_event.wait(0.4)
            else:
                self.stop_event.wait(min(5.0, backoff))
                backoff = min(5.0, backoff * 2)

    def _post_output(self, cmd_id, seq, chunk):
        http_json(self.base + "/api/v1/agent/command-output", "POST", {
            "command_id": cmd_id, "node_id": self.node_id, "seq": seq, "chunk": chunk,
        })

    def _post_result(self, cmd_id, exit_code):
        http_json(self.base + "/api/v1/agent/command-result", "POST", {
            "command_id": cmd_id, "node_id": self.node_id, "exit_code": exit_code,
        })

    def _kill_tree(self, proc, force=False):
        try:
            parent = psutil.Process(proc.pid)
            children = parent.children(recursive=True)
        except Exception:
            parent = None
            children = []
        for child in children:
            try:
                child.terminate()
            except Exception:
                pass
        if parent:
            try:
                parent.terminate()
            except Exception:
                pass
        gone, alive = psutil.wait_procs(children + ([parent] if parent else []), timeout=2)
        if alive:
            for p in alive:
                try:
                    p.kill()
                except Exception:
                    pass
        try:
            proc.wait(timeout=1)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass

    def _handle_command(self, task):
        payload = task.get("payload") or {}
        cmd_id = payload.get("command_id")
        shell = payload.get("shell") or ("cmd" if os.name == "nt" else "bash")
        content = payload.get("content") or ""
        timeout_sec = int(payload.get("timeout_sec") or 60)
        with self.command_sem:
            if os.name == "nt":
                if shell == "powershell":
                    argv = ["powershell", "-NoProfile", "-Command", content]
                elif shell == "bash":
                    argv = ["bash", "-lc", content]
                else:
                    argv = ["cmd", "/c", content]
            else:
                if shell == "bash":
                    argv = ["/bin/bash", "-lc", content]
                else:
                    argv = ["/bin/sh", "-c", content]
            seq = 0
            try:
                proc = subprocess.Popen(
                    argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                    text=True, encoding="utf-8", errors="replace", bufsize=1,
                    start_new_session=(os.name != "nt"),
                )
            except Exception as exc:
                self._post_output(cmd_id, 0, f"启动失败: {exc}\n")
                self._post_result(cmd_id, 1)
                return

            def reader():
                nonlocal seq
                try:
                    for line in iter(proc.stdout.readline, ""):
                        with self.seq_lock:
                            seq += 1
                            s = seq
                        self._post_output(cmd_id, s, line)
                except Exception:
                    pass

            rt = threading.Thread(target=reader, daemon=True)
            rt.start()
            started = time.time()
            canceled = False
            timed_out = False
            last_check = 0.0
            while proc.poll() is None:
                if time.time() - started > timeout_sec:
                    timed_out = True
                    self._kill_tree(proc)
                    break
                if time.time() - last_check > 0.5:
                    last_check = time.time()
                    q = urllib.parse.urlencode({"command_id": cmd_id, "node_id": self.node_id})
                    code, data = http_json(self.base + "/api/v1/agent/command-status?" + q, timeout=3)
                    if code == 200 and data.get("cancel_requested"):
                        canceled = True
                        self._kill_tree(proc)
                        break
                time.sleep(0.15)
            rt.join(timeout=2)
            if canceled:
                self._post_result(cmd_id, 130)
            elif timed_out:
                self._post_output(cmd_id, 9999, f"\n[timeout] 超过 {timeout_sec}s，已终止进程树\n")
                self._post_result(cmd_id, 124)
            else:
                self._post_result(cmd_id, proc.returncode if proc.returncode is not None else 1)

    def _handle_service(self, task):
        payload = task.get("payload") or {}
        svc = payload.get("service") or ""
        action = payload.get("action") or ""
        task_id = task.get("task_id")
        if svc in PROTECTED_SERVICES or not all(c.isalnum() or c in "._@-" for c in svc):
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "failed", "detail": "保护名单或非法服务名",
            })
            return
        try:
            if os.name == "nt":
                verb = {"start": "Start-Service", "stop": "Stop-Service", "restart": "Restart-Service"}.get(action)
                if not verb:
                    raise ValueError("非法动作")
                ps = f"{verb} -Name '{svc}' -ErrorAction Stop" + (" -Force" if action in ("stop", "restart") else "")
                cp = subprocess.run(["powershell", "-NoProfile", "-Command", ps],
                                    capture_output=True, text=True, timeout=30,
                                    encoding="utf-8", errors="replace")
                ok = cp.returncode == 0
                detail = (cp.stdout + cp.stderr).strip()[:200] or ("ok" if ok else f"exit {cp.returncode}")
            else:
                if action not in ("start", "stop", "restart"):
                    raise ValueError("非法动作")
                cp = subprocess.run(["systemctl", action, svc], capture_output=True, text=True,
                                    timeout=30, encoding="utf-8", errors="replace")
                ok = cp.returncode == 0
                detail = (cp.stdout + cp.stderr).strip()[:200] or ("ok" if ok else f"exit {cp.returncode}")
            new_status = "stopped" if action == "stop" else "running"
            http_json(self.base + "/api/v1/agent/service-state", "POST", {
                "node_id": self.node_id, "name": svc, "status": new_status if ok else "failed",
            })
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "succeeded" if ok else "failed", "detail": detail,
            })
        except Exception as exc:
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "failed", "detail": str(exc),
            })

    def _handle_kill(self, task):
        payload = task.get("payload") or {}
        pid = int(payload.get("pid") or 0)
        force = bool(payload.get("force"))
        task_id = task.get("task_id")
        try:
            p = psutil.Process(pid)
            name = (p.name() or "").lower()
            if name in PROTECTED_PROCESSES:
                raise PermissionError("保护名单内的进程")
            children = p.children(recursive=True)
            for c in children:
                try:
                    c.terminate()
                except Exception:
                    pass
            p.terminate()
            gone, alive = psutil.wait_procs(children + [p], timeout=2)
            if alive and force:
                for a in alive:
                    try:
                        a.kill()
                    except Exception:
                        pass
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "succeeded", "detail": f"已结束进程 {name}({pid})",
            })
        except psutil.NoSuchProcess:
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "succeeded", "detail": "进程已不存在",
            })
        except Exception as exc:
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "failed", "detail": str(exc),
            })

    def _path_allowed(self, path):
        real = os.path.realpath(path)
        for root in self.allowed_roots:
            try:
                if os.path.commonpath([real, root]) == root:
                    return real
            except ValueError:
                continue
        return None

    def _handle_config(self, task):
        payload = task.get("payload") or {}
        path = payload.get("path") or ""
        content = payload.get("content")
        digest = payload.get("sha256") or ""
        keep = int(payload.get("backup_keep") or 3)
        task_id = task.get("task_id")
        real = self._path_allowed(path)
        if not real:
            detail = "路径不在 allowed_file_roots 内"
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "failed", "detail": detail,
            })
            http_json(self.base + "/api/v1/agent/config-report", "POST", {
                "node_id": self.node_id, "path": path, "status": "failed",
            })
            return
        try:
            if os.path.islink(real):
                raise PermissionError("拒绝写入符号链接")
            os.makedirs(os.path.dirname(real), exist_ok=True)
            if os.path.exists(real):
                for i in range(max(1, keep), 1, -1):
                    prev = f"{real}.hwm.bak.{i - 1}"
                    if os.path.exists(prev):
                        os.replace(prev, f"{real}.hwm.bak.{i}")
                shutil.copy2(real, f"{real}.hwm.bak.1")
            tmp = real + ".hwm.tmp"
            with open(tmp, "w", encoding="utf-8", newline="") as f:
                f.write(content)
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp, real)
            actual = sha256_file(real)
            configs = self.state.get("configs") or {}
            configs[path] = actual
            self.state["configs"] = configs
            self._save_state()
            ok = (not digest) or (actual == digest)
            http_json(self.base + "/api/v1/agent/config-report", "POST", {
                "node_id": self.node_id, "path": path, "status": "applied" if ok else "drift",
            })
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "succeeded" if ok else "failed",
                "detail": f"sha={actual[:12]}" + ("" if ok else " 哈希不一致"),
            })
        except Exception as exc:
            http_json(self.base + "/api/v1/agent/config-report", "POST", {
                "node_id": self.node_id, "path": path, "status": "failed",
            })
            http_json(self.base + "/api/v1/agent/task-result", "POST", {
                "task_id": task_id, "status": "failed", "detail": str(exc),
            })

    def run(self):
        if not psutil:
            self._log("警告：未安装 psutil，指标/进程/服务能力将受限")
        if not self.node_id:
            if not self.enroll():
                return
        self._log(f"启动 node_id={self.node_id} allowed_roots={self.allowed_roots}")
        threading.Thread(target=self._services_loop, daemon=True).start()
        threading.Thread(target=self._processes_loop, daemon=True).start()
        threading.Thread(target=self.heartbeat_loop, daemon=True).start()
        threading.Thread(target=self.task_loop, daemon=True).start()
        while not self.stop_event.wait(0.5):
            pass


def main():
    global SSL_CONTEXT
    parser = argparse.ArgumentParser(description="HWM 节点代理（真实执行版）")
    parser.add_argument("--server", default=os.environ.get("HWM_SERVER", "http://127.0.0.1:18443"))
    parser.add_argument("--token", default=os.environ.get("HWM_AGENT_TOKEN", ""))
    parser.add_argument("--name", default=os.environ.get("HWM_AGENT_NAME", ""), required=not bool(os.environ.get("HWM_AGENT_NAME")))
    parser.add_argument("--type", choices=["workstation", "host"], default=os.environ.get("HWM_AGENT_TYPE", "host"))
    parser.add_argument("--group", default=os.environ.get("HWM_AGENT_GROUP", "未分组"))
    parser.add_argument("--labels", default=os.environ.get("HWM_AGENT_LABELS", ""))
    parser.add_argument("--version", default="0.3.0")
    parser.add_argument("--interval", type=int, default=2)
    parser.add_argument("--data-dir", default=os.environ.get("HWM_AGENT_DATA_DIR", os.path.join(os.path.expanduser("~"), ".hwm-agent")))
    parser.add_argument("--allowed-root", action="append", default=[],
                        help="允许配置下发的根目录（可多次指定）")
    parser.add_argument("--ca-cert", default=os.environ.get("HWM_CA_CERT", ""))
    parser.add_argument("--log-file", default=os.environ.get("HWM_AGENT_LOG", ""))
    parser.add_argument("--log-level", default=os.environ.get("HWM_LOG_LEVEL", "INFO"))
    args = parser.parse_args()
    if not args.name:
        parser.error("--name 或 HWM_AGENT_NAME 必填")
    if not args.allowed_root:
        env_roots = os.environ.get("HWM_ALLOWED_ROOTS", "")
        if env_roots:
            args.allowed_root = [p.strip() for p in env_roots.split(os.pathsep) if p.strip()]
    if not args.allowed_root:
        args.allowed_root = [os.path.join(os.path.expanduser("~"), ".hwm-agent", "files")]
    setup_logging(args.log_file, args.log_level)
    if args.ca_cert:
        try:
            SSL_CONTEXT = ssl.create_default_context(cafile=args.ca_cert)
        except Exception as exc:  # noqa: BLE001
            LOG.error("加载 CA 证书失败: %s", exc)
            sys.exit(2)
    agent = Agent(args)

    def _stop(*_):
        agent.stop_event.set()

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)
    agent.run()


if __name__ == "__main__":
    main()
