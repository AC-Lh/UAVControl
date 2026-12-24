#!/usr/bin/env python3
"""HWM Demo 节点代理（模拟器）。

按方案演示 Agent 侧关键行为：
- 一次性令牌注册、心跳与指标上报、进程快照上报
- 心跳响应中同步下行策略（版本 + 哈希）
- 轮询任务：命令执行流式输出、服务启停/重启状态回报
- 默认降权 run_as 语义通过进程/命令输出模拟展示
"""
import argparse
import json
import random
import signal
import sys
import threading
import time
import urllib.error
import urllib.request


def http_json(url, method="GET", body=None, timeout=5):
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(
        url, data=data, method=method,
        headers={"Content-Type": "application/json"},
    )
    try:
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


class DemoAgent:
    def __init__(self, args):
        self.args = args
        self.base = args.server.rstrip("/")
        self.node_id = None
        self.heartbeat_sec = args.interval
        self.policy_version = 0
        self.policy_hash = ""
        self.run_as = "hwm-runner"
        self.type = args.type
        self.stop_event = threading.Event()
        self.rand = random.Random(args.name)
        self.metrics = {
            "cpu_pct": 18.0 if args.type == "workstation" else 32.0,
            "mem_pct": 42.0 if args.type == "workstation" else 47.0,
            "disk_pct": 55.0 if args.type == "workstation" else 61.0,
            "net_rx_bps": 80000.0,
            "net_tx_bps": 45000.0,
            "load1": 0.6,
        }
        self.services = (
            ["HWM Agent", "PlanMap", "Spooler"] if args.type == "workstation"
            else ["hwm-agent", "vision_service", "mediamtx", "srt-relay"]
        )
        self.processes = self._init_processes()

    def _init_processes(self):
        if self.type == "workstation":
            return [
                {"pid": 1024, "name": "hwm-agent.exe", "exe": r"C:\Program Files\HWM Agent\hwm-agent.exe",
                 "cmdline": "hwm-agent.exe --config agent.yaml", "cpu_pct": 1.2, "mem_mb": 22.0, "user": "SYSTEM"},
                {"pid": 2208, "name": "ManageConsole.exe", "exe": r"C:\Program Files\HWM Console\ManageConsole.exe",
                 "cmdline": "ManageConsole.exe", "cpu_pct": 4.5, "mem_mb": 96.0, "user": self.run_as},
                {"pid": 3312, "name": "PlanMap.exe", "exe": r"D:\UAVControl\PlanMap\PlanMap.exe",
                 "cmdline": "PlanMap.exe", "cpu_pct": 12.8, "mem_mb": 310.0, "user": self.run_as},
                {"pid": 880, "name": "explorer.exe", "exe": r"C:\Windows\explorer.exe",
                 "cmdline": "explorer.exe", "cpu_pct": 0.8, "mem_mb": 74.0, "user": "admin"},
                {"pid": 1492, "name": "svchost.exe", "exe": r"C:\Windows\System32\svchost.exe",
                 "cmdline": "svchost.exe -k netsvcs", "cpu_pct": 0.6, "mem_mb": 48.0, "user": "SYSTEM"},
            ]
        return [
            {"pid": 421, "name": "vision_service.py", "exe": "/home/zf/uavcontrol/pi/vision_service.py",
             "cmdline": "python3 vision_service.py", "cpu_pct": 38.0, "mem_mb": 118.0, "user": self.run_as},
            {"pid": 512, "name": "mediamtx", "exe": "/usr/local/bin/mediamtx",
             "cmdline": "mediamtx /etc/mediamtx.yml", "cpu_pct": 9.5, "mem_mb": 42.0, "user": self.run_as},
            {"pid": 603, "name": "hwm-agent", "exe": "/usr/local/bin/hwm-agent",
             "cmdline": "hwm-agent --config /etc/hwm-agent/agent.yaml", "cpu_pct": 1.0, "mem_mb": 18.0, "user": "root"},
            {"pid": 714, "name": "srt-relay", "exe": "/usr/local/bin/srt-relay",
             "cmdline": "srt-relay --streamid live/vision", "cpu_pct": 3.2, "mem_mb": 24.0, "user": self.run_as},
        ]

    def enroll(self):
        while not self.stop_event.is_set():
            code, data = http_json(self.base + "/api/v1/agent/enroll", "POST", {
                "token": self.args.token,
                "name": self.args.name,
                "type": self.args.type,
                "group": self.args.group,
                "labels": self.args.labels,
                "version": self.args.version,
                "os": "Windows 11" if self.args.type == "workstation" else "Raspberry Pi OS Bookworm",
            })
            if code == 200 and data.get("node_id"):
                self.node_id = data["node_id"]
                self.heartbeat_sec = max(1, int(data.get("heartbeat_interval_sec") or self.args.interval))
                print(f"[agent {self.args.name}] enrolled node_id={self.node_id}", flush=True)
                return True
            print(f"[agent {self.args.name}] enroll retry: {code} {data}", flush=True)
            time.sleep(1.5)
        return False

    def _step_metrics(self):
        t = time.time()
        spike = self.args.spike and (int(t) % 24 in (0, 1, 2))
        if spike:
            self.metrics["cpu_pct"] = 94.0 + self.rand.random() * 4.0
        else:
            base = 18.0 if self.type == "workstation" else 32.0
            self.metrics["cpu_pct"] = max(2.0, min(85.0, self.metrics["cpu_pct"] + (base - self.metrics["cpu_pct"]) * 0.25 + self.rand.uniform(-6, 6)))
        self.metrics["mem_pct"] = max(15.0, min(88.0, self.metrics["mem_pct"] + self.rand.uniform(-1.5, 1.5)))
        self.metrics["disk_pct"] = min(92.0, self.metrics["disk_pct"] + 0.002)
        self.metrics["net_rx_bps"] = max(1000.0, self.metrics["net_rx_bps"] + self.rand.uniform(-15000, 15000))
        self.metrics["net_tx_bps"] = max(500.0, self.metrics["net_tx_bps"] + self.rand.uniform(-8000, 8000))
        self.metrics["load1"] = max(0.05, self.metrics["cpu_pct"] / 100.0 * (2.0 if self.type == "host" else 1.2))
        for p in self.processes:
            p["cpu_pct"] = round(max(0.0, p["cpu_pct"] + self.rand.uniform(-1.2, 1.2)), 2)
            p["mem_mb"] = round(max(8.0, p["mem_mb"] + self.rand.uniform(-2.0, 2.0)), 1)

    def heartbeat_loop(self):
        while not self.stop_event.is_set():
            self._step_metrics()
            code, data = http_json(self.base + "/api/v1/agent/heartbeat", "POST", {
                "node_id": self.node_id,
                "agent_version": self.args.version,
                "os": "Windows 11" if self.type == "workstation" else "Raspberry Pi OS Bookworm",
                "metrics": self.metrics,
                "processes": self.processes,
                "policy_version": self.policy_version,
                "policy_hash": self.policy_hash,
            })
            if code == 200:
                new_ver = int(data.get("policy_version") or 0)
                new_hash = data.get("policy_hash") or ""
                if new_hash and new_hash != self.policy_hash:
                    self.policy_version = new_ver
                    self.policy_hash = new_hash
                    policy = data.get("policy") or {}
                    hb = int((policy.get("agent") or {}).get("heartbeat_interval_sec") or self.args.interval)
                    self.heartbeat_sec = max(1, min(30, hb))
                    print(f"[agent {self.args.name}] policy synced v{new_ver} hash={new_hash}", flush=True)
                self.heartbeat_sec = max(1, int(data.get("heartbeat_interval_sec") or self.heartbeat_sec))
            else:
                print(f"[agent {self.args.name}] heartbeat failed: {code} {data}", flush=True)
            self.stop_event.wait(self.heartbeat_sec)

    def _simulate_command(self, payload):
        cmd_id = payload.get("command_id")
        content = payload.get("content") or ""
        shell = payload.get("shell") or "bash"
        lines = [f"[{self.args.name}] $ {content}"]
        low = content.lower()
        if "fail" in low:
            lines.append("simulated failure: exit code 1")
            exit_code = 1
        elif "uname" in low:
            lines.append("Linux pi-vision-01 6.1.0-v8+ #1 SMP aarch64 GNU/Linux")
            exit_code = 0
        elif "hostname" in low:
            lines.append(self.args.name)
            exit_code = 0
        elif "whoami" in low or "id" == low.strip():
            lines.append(self.run_as)
            exit_code = 0
        elif "systemctl" in low:
            lines.append("● vision_service - UAV Vision Service")
            lines.append("   Active: active (running) since today")
            exit_code = 0
        elif "ipconfig" in low or "ip " in low:
            lines.append("eth0: 10.0.0.21/24  (simulated)")
            exit_code = 0
        else:
            lines.append(f"executing with shell={shell}, run_as={self.run_as}")
            lines.append("done (exit 0)")
            exit_code = 0
        seq = 0
        for line in lines:
            http_json(self.base + "/api/v1/agent/command-output", "POST", {
                "command_id": cmd_id, "node_id": self.node_id, "seq": seq,
                "chunk": line + "\n",
            })
            seq += 1
            time.sleep(0.28)
        http_json(self.base + "/api/v1/agent/command-result", "POST", {
            "command_id": cmd_id, "node_id": self.node_id, "exit_code": exit_code,
        })

    def _simulate_service(self, task):
        payload = task.get("payload") or {}
        svc = payload.get("service")
        action = payload.get("action")
        time.sleep(0.4)
        if action == "stop":
            status = "stopped"
        else:
            status = "running"
        http_json(self.base + "/api/v1/agent/service-state", "POST", {
            "node_id": self.node_id, "name": svc, "status": status,
        })
        http_json(self.base + "/api/v1/agent/task-result", "POST", {
            "task_id": task.get("task_id"), "status": "succeeded",
            "detail": f"{action} {svc} -> {status}",
        })
        print(f"[agent {self.args.name}] service {action} {svc} -> {status}", flush=True)

    def task_loop(self):
        while not self.stop_event.is_set():
            code, data = http_json(self.base + f"/api/v1/agent/tasks?node_id={self.node_id}")
            if code == 200:
                for task in data.get("tasks") or []:
                    try:
                        if task.get("kind") == "command":
                            self._simulate_command(task.get("payload") or {})
                        elif task.get("kind") == "service_action":
                            self._simulate_service(task)
                    except Exception as exc:  # noqa: BLE001
                        print(f"[agent {self.args.name}] task error: {exc}", flush=True)
            self.stop_event.wait(0.35)

    def run(self):
        if not self.enroll():
            return
        threading.Thread(target=self.heartbeat_loop, daemon=True).start()
        threading.Thread(target=self.task_loop, daemon=True).start()
        while not self.stop_event.wait(0.5):
            pass


def main():
    parser = argparse.ArgumentParser(description="HWM Demo 节点代理（模拟器）")
    parser.add_argument("--server", default="http://127.0.0.1:18443")
    parser.add_argument("--token", default="demo-token")
    parser.add_argument("--name", required=True)
    parser.add_argument("--type", choices=["workstation", "host"], default="host")
    parser.add_argument("--group", default="未分组")
    parser.add_argument("--labels", default="")
    parser.add_argument("--version", default="0.1.0-demo")
    parser.add_argument("--interval", type=int, default=2)
    parser.add_argument("--spike", action="store_true", help="周期性制造 CPU 高峰用于演示告警")
    args = parser.parse_args()
    agent = DemoAgent(args)

    def _stop(*_):
        agent.stop_event.set()

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)
    print(f"[agent {args.name}] starting, server={args.server}", flush=True)
    agent.run()


if __name__ == "__main__":
    main()
