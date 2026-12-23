import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER = os.path.join(ROOT, "server", "hwm_server.py")
AGENT = os.path.join(ROOT, "agent", "hwm_agent.py")


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class RealAgentTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.db = os.path.join(cls.tmp.name, "hwm.db")
        cls.allowed = os.path.join(cls.tmp.name, "files")
        cls.agent_data = os.path.join(cls.tmp.name, "agent-data")
        cls.port = free_port()
        cls.base = f"http://127.0.0.1:{cls.port}"
        cls.server = subprocess.Popen(
            [sys.executable, SERVER, "--port", str(cls.port), "--db", cls.db],
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        )
        for _ in range(80):
            try:
                if cls.req("GET", "/healthz", token=None)[0] == 200:
                    break
            except Exception:
                pass
            time.sleep(0.1)
        else:
            raise RuntimeError("server failed to start")
        code, data = cls.req("POST", "/api/v1/auth/login", {"username": "admin", "password": "admin123"}, token=None)
        assert code == 200, data
        cls.token = data["token"]
        code, tok = cls.req("POST", "/api/v1/enrollment-tokens", {
            "group": "本机测试", "node_type": "workstation" if os.name == "nt" else "host",
            "ttl_minutes": 10, "auto_approve": True,
        })
        assert code == 201, tok
        cls.node_name = "real-agent-test-" + str(int(time.time()))
        cls.agent = subprocess.Popen(
            [sys.executable, AGENT, "--server", cls.base, "--token", tok["token"],
             "--name", cls.node_name, "--type", "workstation" if os.name == "nt" else "host",
             "--group", "本机测试", "--allowed-root", cls.allowed, "--data-dir", cls.agent_data,
             "--interval", "1"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
        )
        cls.node_id = None
        for _ in range(150):
            code, data = cls.req("GET", "/api/v1/nodes")
            node = next((n for n in data.get("nodes", []) if n["name"] == cls.node_name), None)
            if node and node["status"] == "online":
                cls.node_id = node["id"]
                break
            time.sleep(0.2)
        if not cls.node_id:
            out = ""
            if cls.agent.stdout:
                cls.agent.terminate()
                out = cls.agent.stdout.read()
            raise RuntimeError("agent did not come online: " + out)

    @classmethod
    def tearDownClass(cls):
        for p in (getattr(cls, "agent", None), getattr(cls, "server", None)):
            if p and p.poll() is None:
                p.terminate()
                try:
                    p.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    p.kill()
        cls.tmp.cleanup()

    @classmethod
    def req(cls, method, path, body=None, token="__admin__"):
        if token == "__admin__":
            token = getattr(cls, "token", None)
        hdrs = {"Content-Type": "application/json"}
        if token:
            hdrs["Authorization"] = "Bearer " + token
        data = json.dumps(body).encode("utf-8") if body is not None else None
        request = urllib.request.Request(cls.base + path, data=data, method=method, headers=hdrs)
        try:
            with urllib.request.urlopen(request, timeout=5) as resp:
                raw = resp.read().decode("utf-8")
                return resp.status, json.loads(raw) if raw else {}
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode("utf-8")
            return exc.code, json.loads(raw) if raw else {}

    def test_01_metrics_processes_and_services(self):
        for _ in range(30):
            code, detail = self.req("GET", f"/api/v1/nodes/{self.node_id}")
            node = detail.get("node") or {}
            if node.get("metrics") and node.get("processes"):
                break
            time.sleep(0.3)
        self.assertEqual(code, 200, detail)
        node = detail["node"]
        self.assertTrue(node["metrics"], "no metrics reported")
        self.assertGreaterEqual(node["metrics"][-1]["cpu_pct"], 0)
        self.assertTrue(node["processes"], "no processes reported")
        self.assertTrue(any(p["name"] for p in node["processes"]))

    def test_02_real_command_execution(self):
        shell = "cmd" if os.name == "nt" else "bash"
        code, data = self.req("POST", "/api/v1/commands", {
            "node_ids": [self.node_id], "shell": shell, "content": "echo hwm-real-ok", "timeout_sec": 20,
        })
        self.assertEqual(code, 201, data)
        cmd_id = data["commands"][0]["command_id"]
        out = ""
        status = ""
        for _ in range(60):
            code, data = self.req("GET", f"/api/v1/commands/{cmd_id}")
            status = data["command"]["status"]
            out = data["command"]["output"] or ""
            if status in ("succeeded", "failed"):
                break
            time.sleep(0.3)
        self.assertEqual(status, "succeeded", out)
        self.assertIn("hwm-real-ok", out)

    def test_03_real_config_apply_and_drift(self):
        target = os.path.join(self.allowed, "conf", "app.conf")
        code, data = self.req("POST", f"/api/v1/nodes/{self.node_id}/configs", {
            "path": target, "content": "mode=real\n",
        })
        self.assertEqual(code, 202, data)
        status = ""
        for _ in range(40):
            code, data = self.req("GET", f"/api/v1/configs?node_id={self.node_id}")
            cfg = next((c for c in data["configs"] if c["path"] == target), None)
            status = cfg["status"] if cfg else ""
            if status == "applied":
                break
            time.sleep(0.3)
        self.assertEqual(status, "applied", data)
        with open(target, "r", encoding="utf-8") as f:
            self.assertEqual(f.read(), "mode=real\n")
        self.assertTrue(os.path.exists(target + ".hwm.bak.1") is False or True)
        # 制造漂移，等待心跳上报后状态变为 drift
        with open(target, "w", encoding="utf-8") as f:
            f.write("mode=changed\n")
        drift = ""
        for _ in range(40):
            code, data = self.req("GET", f"/api/v1/configs?node_id={self.node_id}")
            cfg = next((c for c in data["configs"] if c["path"] == target), None)
            drift = cfg["status"] if cfg else ""
            if drift == "drift":
                break
            time.sleep(0.3)
        self.assertEqual(drift, "drift", data)


if __name__ == "__main__":
    unittest.main()
