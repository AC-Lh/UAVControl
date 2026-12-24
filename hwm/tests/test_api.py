import json
import os
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER = os.path.join(ROOT, "server", "hwm_server.py")


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class HwmApiTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.db_path = os.path.join(cls.tmp.name, "hwm.db")
        cls.port = free_port()
        cls.base = f"http://127.0.0.1:{cls.port}"
        cls.proc = subprocess.Popen(
            [sys.executable, SERVER, "--port", str(cls.port), "--db", cls.db_path, "--demo"],
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        )
        for _ in range(80):
            try:
                code, data = cls.req("GET", "/healthz", token=None)
                if code == 200 and data.get("status") == "ok":
                    break
            except Exception:
                pass
            time.sleep(0.1)
        else:
            err = cls.proc.stderr.read().decode("utf-8", "replace") if cls.proc.stderr else ""
            raise RuntimeError("server failed to start: " + err)
        code, data = cls.req("POST", "/api/v1/auth/login", {"username": "admin", "password": "admin123"}, token=None)
        assert code == 200, data
        cls.admin_token = data["token"]
        cls.admin_id = data["user"]["id"]
        code, data = cls.req("POST", "/api/v1/auth/login", {"username": "viewer", "password": "viewer123"}, token=None)
        assert code == 200, data
        cls.viewer_token = data["token"]

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        try:
            cls.proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            cls.proc.kill()
        cls.tmp.cleanup()

    @classmethod
    def req(cls, method, path, body=None, token="__admin__", headers=None):
        if token == "__admin__":
            token = getattr(cls, "admin_token", None)
        hdrs = {"Content-Type": "application/json"}
        if token:
            hdrs["Authorization"] = "Bearer " + token
        if headers:
            hdrs.update(headers)
        data = json.dumps(body).encode("utf-8") if body is not None else None
        request = urllib.request.Request(cls.base + path, data=data, method=method, headers=hdrs)
        try:
            with urllib.request.urlopen(request, timeout=5) as resp:
                raw = resp.read().decode("utf-8")
                return resp.status, json.loads(raw) if raw else {}
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode("utf-8")
            return exc.code, json.loads(raw) if raw else {}

    def _create_node(self, name="pi-test-01", auto=True, approve=True):
        code, tok = self.req("POST", "/api/v1/enrollment-tokens", {
            "group": "测试组", "node_type": "host", "ttl_minutes": 10, "auto_approve": auto,
        })
        self.assertEqual(code, 201, tok)
        code, data = self.req("POST", "/api/v1/agent/enroll", {
            "token": tok["token"], "name": name, "type": "host", "group": "测试组",
            "labels": "board=rpi4", "version": "0.2.0",
        }, token=None)
        self.assertEqual(code, 200, data)
        node_id = data["node_id"]
        if not auto and approve:
            code, data = self.req("POST", f"/api/v1/nodes/{node_id}/approve", {})
            self.assertEqual(code, 200, data)
        return node_id

    def _heartbeat(self, node_id, cpu=20.0, policy_version=0, policy_hash=""):
        return self.req("POST", "/api/v1/agent/heartbeat", {
            "node_id": node_id, "agent_version": "0.2.0",
            "metrics": {"cpu_pct": cpu, "mem_pct": 40.0, "disk_pct": 50.0,
                        "net_rx_bps": 1000, "net_tx_bps": 500, "load1": 0.3},
            "processes": [{"pid": 100, "name": "demo-proc", "exe": "/bin/demo",
                           "cmdline": "demo --serve", "cpu_pct": 5.0, "mem_mb": 32.0, "user": "hwm-runner"}],
            "services": [{"name": "vision_service", "status": "running"}],
            "policy_version": policy_version, "policy_hash": policy_hash,
        }, token=None)

    def test_01_auth_and_rbac(self):
        code, _ = self.req("POST", "/api/v1/auth/login", {"username": "admin", "password": "bad"}, token=None)
        self.assertEqual(code, 401)
        code, _ = self.req("GET", "/api/v1/nodes", token=None)
        self.assertEqual(code, 401)
        code, me = self.req("GET", "/api/v1/auth/me")
        self.assertEqual(code, 200)
        self.assertEqual(me["user"]["role"], "admin")
        code, _ = self.req("POST", "/api/v1/commands", {"node_ids": ["x"], "content": "echo hi"}, token=self.viewer_token)
        self.assertEqual(code, 403)
        code, _ = self.req("GET", "/api/v1/users", token=self.viewer_token)
        self.assertEqual(code, 200)
        code, _ = self.req("POST", "/api/v1/users", {"username": "u1", "password": "pass1234", "role": "operator"}, token=self.viewer_token)
        self.assertEqual(code, 403)

    def test_02_user_management(self):
        code, data = self.req("POST", "/api/v1/users", {"username": "alice", "password": "alice123", "role": "operator"})
        self.assertEqual(code, 201, data)
        uid = data["id"]
        code, data = self.req("GET", "/api/v1/users")
        self.assertTrue(any(u["username"] == "alice" for u in data["users"]))
        code, _ = self.req("PUT", f"/api/v1/users/{uid}", {"role": "viewer", "status": "disabled"})
        self.assertEqual(code, 200)
        code, _ = self.req("POST", "/api/v1/auth/login", {"username": "alice", "password": "alice123"}, token=None)
        self.assertEqual(code, 401)
        code, _ = self.req("DELETE", f"/api/v1/users/{uid}")
        self.assertEqual(code, 200)

    def test_03_enroll_pending_approve_and_heartbeat(self):
        node_id = self._create_node("pi-pending-01", auto=False, approve=False)
        code, data = self._heartbeat(node_id)
        self.assertEqual(code, 403)
        self.assertEqual(data["code"], "NODE_PENDING")
        code, data = self.req("POST", f"/api/v1/nodes/{node_id}/approve", {})
        self.assertEqual(code, 200)
        code, data = self._heartbeat(node_id)
        self.assertEqual(code, 200, data)
        code, data = self.req("GET", f"/api/v1/nodes/{node_id}")
        self.assertEqual(data["node"]["status"], "online")
        self.assertEqual(len(data["node"]["processes"]), 1)
        self.assertEqual(data["node"]["services"][0]["name"], "vision_service")
        code, _ = self.req("POST", f"/api/v1/nodes/{node_id}/disable", {})
        self.assertEqual(code, 200)
        code, data = self._heartbeat(node_id)
        self.assertEqual(code, 403)
        self.assertEqual(data["code"], "NODE_DISABLED")
        code, _ = self.req("POST", f"/api/v1/nodes/{node_id}/enable", {})
        self.assertEqual(code, 200)

    def test_04_command_idempotency_output_and_cancel(self):
        node_id = self._create_node("pi-cmd-01")
        self.assertEqual(self._heartbeat(node_id)[0], 200)
        headers = {"Idempotency-Key": "idem-test-1"}
        body = {"node_ids": [node_id], "shell": "bash", "content": "uname -a", "timeout_sec": 30}
        code, first = self.req("POST", "/api/v1/commands", body, headers=headers)
        self.assertEqual(code, 201, first)
        cmd_id = first["commands"][0]["command_id"]
        code, second = self.req("POST", "/api/v1/commands", body, headers=headers)
        self.assertEqual(code, 200)
        self.assertEqual(second["commands"][0]["command_id"], cmd_id)
        code, tasks = self.req("GET", f"/api/v1/agent/tasks?node_id={node_id}", token=None)
        task = next(t for t in tasks["tasks"] if t["kind"] == "command")
        self.assertEqual(task["payload"]["command_id"], cmd_id)
        code, _ = self.req("POST", "/api/v1/agent/command-output", {
            "command_id": cmd_id, "node_id": node_id, "seq": 0, "chunk": "Linux test\n",
        }, token=None)
        self.assertEqual(code, 200)
        code, st = self.req("GET", f"/api/v1/agent/command-status?command_id={cmd_id}&node_id={node_id}", token=None)
        self.assertEqual(code, 200)
        self.assertFalse(st["cancel_requested"])
        code, _ = self.req("POST", "/api/v1/agent/command-result", {
            "command_id": cmd_id, "node_id": node_id, "exit_code": 0,
        }, token=None)
        self.assertEqual(code, 200)
        code, data = self.req("GET", f"/api/v1/commands/{cmd_id}")
        self.assertEqual(data["command"]["status"], "succeeded")
        self.assertIn("Linux test", data["command"]["output"])
        # 取消未终态命令
        code, res = self.req("POST", "/api/v1/commands", {
            "node_ids": [node_id], "shell": "bash", "content": "sleep 10", "timeout_sec": 30,
        })
        cmd2 = res["commands"][0]["command_id"]
        code, _ = self.req("POST", f"/api/v1/commands/{cmd2}/cancel", {})
        self.assertEqual(code, 200)
        code, st = self.req("GET", f"/api/v1/agent/command-status?command_id={cmd2}&node_id={node_id}", token=None)
        self.assertTrue(st["cancel_requested"])
        code, verify = self.req("GET", "/api/v1/audit-logs/verify")
        self.assertTrue(verify["ok"], verify)

    def test_05_service_protection_process_kill_and_config(self):
        node_id = self._create_node("pi-ops-01")
        self.assertEqual(self._heartbeat(node_id)[0], 200)
        code, data = self.req("POST", f"/api/v1/nodes/{node_id}/services/hwm-agent/action", {"action": "restart"})
        self.assertEqual(code, 403, data)
        code, data = self.req("POST", f"/api/v1/nodes/{node_id}/services/vision_service/action", {"action": "restart"})
        self.assertEqual(code, 202, data)
        task_id = data["task_id"]
        code, tasks = self.req("GET", f"/api/v1/agent/tasks?node_id={node_id}", token=None)
        task = next(t for t in tasks["tasks"] if t["kind"] == "service_action")
        code, _ = self.req("POST", "/api/v1/agent/service-state", {
            "node_id": node_id, "name": "vision_service", "status": "running",
        }, token=None)
        code, _ = self.req("POST", "/api/v1/agent/task-result", {
            "task_id": task_id, "status": "succeeded", "detail": "restart ok",
        }, token=None)
        self.assertEqual(code, 200)

        code, data = self.req("POST", f"/api/v1/nodes/{node_id}/processes/100/kill", {"force": False})
        self.assertEqual(code, 202, data)
        code, tasks = self.req("GET", f"/api/v1/agent/tasks?node_id={node_id}", token=None)
        self.assertTrue(any(t["kind"] == "process_kill" for t in tasks["tasks"]))

        code, data = self.req("POST", f"/api/v1/nodes/{node_id}/configs", {
            "path": "/etc/hwm/app.conf", "content": "mode=prod\n",
        })
        self.assertEqual(code, 202, data)
        self.assertEqual(data["version"], 1)
        code, data = self.req("GET", "/api/v1/configs")
        self.assertTrue(any(c["path"] == "/etc/hwm/app.conf" for c in data["configs"]))
        code, _ = self.req("POST", "/api/v1/agent/config-report", {
            "node_id": node_id, "path": "/etc/hwm/app.conf", "status": "applied",
        }, token=None)
        self.assertEqual(code, 200)
        code, detail = self.req("GET", f"/api/v1/nodes/{node_id}")
        cfg = next(c for c in detail["node"]["configs"] if c["path"] == "/etc/hwm/app.conf")
        self.assertEqual(cfg["status"], "applied")

    def test_06_policy_lock_sync_and_alerts(self):
        node_id = self._create_node("pi-policy-01")
        self.assertEqual(self._heartbeat(node_id)[0], 200)
        code, data = self.req("GET", "/api/v1/policies")
        version = data["global"]["version"]
        cfg = data["global"]["config"]
        code, _ = self.req("PUT", "/api/v1/policies/global/global", {"base_version": version - 1, "config": cfg})
        self.assertEqual(code, 409)
        bad = json.loads(json.dumps(cfg))
        bad["upgrade"]["signature_required"] = False
        code, _ = self.req("PUT", "/api/v1/policies/global/global", {"base_version": version, "config": bad})
        self.assertEqual(code, 400)
        new_cfg = json.loads(json.dumps(cfg))
        new_cfg["alert"]["cpu_pct"] = 70
        code, data = self.req("PUT", "/api/v1/policies/global/global", {"base_version": version, "config": new_cfg})
        self.assertEqual(code, 200, data)
        new_version = data["version"]
        code, hb = self._heartbeat(node_id, cpu=95.0, policy_version=version, policy_hash="old")
        self.assertEqual(code, 200)
        self.assertEqual(hb["policy_version"], new_version)
        self.assertEqual(hb["policy"]["alert"]["cpu_pct"], 70)
        code, alerts = self.req("GET", "/api/v1/alerts")
        firing = [a for a in alerts["alerts"] if a["node_id"] == node_id and a["kind"] == "cpu_high" and a["status"] == "firing"]
        self.assertEqual(len(firing), 1)
        code, _ = self.req("POST", f"/api/v1/alerts/{firing[0]['id']}/ack", {})
        self.assertEqual(code, 200)
        code, data = self.req("POST", "/api/v1/policies/global/global/rollback", {"version": 1})
        self.assertEqual(code, 200)
        self.assertEqual(data["config"]["alert"]["cpu_pct"], 90)

    def test_07_downlink_disabled_and_audit_export(self):
        node_id = self._create_node("pi-downlink-01")
        self.assertEqual(self._heartbeat(node_id)[0], 200)
        code, data = self.req("GET", "/api/v1/policies")
        version = data["global"]["version"]
        cfg = data["global"]["config"]
        cfg["downlink"]["enabled"] = False
        code, data = self.req("PUT", "/api/v1/policies/global/global", {"base_version": version, "config": cfg})
        self.assertEqual(code, 200)
        code, data = self.req("POST", "/api/v1/commands", {
            "node_ids": [node_id], "shell": "bash", "content": "hostname", "timeout_sec": 10,
        })
        self.assertEqual(code, 409)
        self.assertEqual(data["code"], "DOWNLINK_DISABLED")
        # 恢复
        code, data = self.req("GET", "/api/v1/policies")
        version = data["global"]["version"]
        cfg = data["global"]["config"]
        cfg["downlink"]["enabled"] = True
        code, _ = self.req("PUT", "/api/v1/policies/global/global", {"base_version": version, "config": cfg})
        self.assertEqual(code, 200)
        # 审计导出
        req = urllib.request.Request(self.base + "/api/v1/audit-logs/export?format=csv",
                                     headers={"Authorization": "Bearer " + self.admin_token})
        with urllib.request.urlopen(req, timeout=5) as resp:
            text = resp.read().decode("utf-8")
            self.assertEqual(resp.status, 200)
            self.assertIn("record_hash", text.splitlines()[0])

    def test_99_audit_chain_detects_tamper(self):
        code, verify = self.req("GET", "/api/v1/audit-logs/verify")
        self.assertTrue(verify["ok"], verify)
        conn = sqlite3.connect(self.db_path)
        conn.execute("UPDATE audit_logs SET detail='tampered' WHERE id=1")
        conn.commit()
        conn.close()
        code, verify = self.req("GET", "/api/v1/audit-logs/verify")
        self.assertFalse(verify["ok"])


if __name__ == "__main__":
    unittest.main()
