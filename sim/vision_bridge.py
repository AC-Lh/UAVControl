#!/usr/bin/env python3
"""视觉状态桥：把树莓派 vision_service 的 /status 转成 PlanMap 的 8765 文本协议。

用途（2026-11-29 集成到 UAVControl）：
  PlanMap ←TCP 8765─ 本桥 ←HTTP 8000─ vision_service（检测+PnP）
  桥只上报"观测态"数据，不含控制环：阶段固定 OBSERVE（节点在线、检测在跑、
  还没有视觉降落任务），高度取飞控 relative_alt（取不到则 0），偏差取
  相机系 x/y 的模（机体系换算等控制环接入后再做）。
  START/RETURN/ABORT 一律回 DONE：控制环未接入，防止按钮看起来"能起飞"。

协议（与 PlanMap VisionLink 完全一致）：
  下发： START / RETURN / ABORT
  上报： PHASE <阶段> ALT <m> ERR <m> RANGE <m> [TAG big|small]
        DONE <说明>

用法：python3 vision_bridge.py [--port 8765] [--status-url http://127.0.0.1:8000/status]
"""
import argparse
import json
import math
import socket
import threading
import time
import urllib.request

from pymavlink import mavutil


class FcAlt:
    """后台读飞控 relative_alt（可选：连不上就一直是 0）。"""

    def __init__(self, conn="udp:127.0.0.1:14560"):
        self.alt = 0.0
        self.ok = False
        threading.Thread(target=self._run, args=(conn,), daemon=True).start()

    def _run(self, conn):
        try:
            m = mavutil.mavlink_connection(conn, source_system=251)
        except Exception:
            return
        while True:
            try:
                msg = m.recv_match(type="GLOBAL_POSITION_INT",
                                   blocking=True, timeout=2.0)
                if msg is None:
                    continue
                self.alt = msg.relative_alt / 1000.0
                self.ok = True
            except Exception:
                time.sleep(1.0)


def read_status(url, timeout=1.0):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return json.loads(r.read().decode())
    except Exception:
        return None


class Bridge:
    def __init__(self, port, status_url):
        self.status_url = status_url
        self.clients = []
        self.lock = threading.Lock()
        self.alt = FcAlt()
        self.srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(("0.0.0.0", port))
        self.srv.listen(4)
        threading.Thread(target=self._accept, daemon=True).start()
        print("[bridge] 监听 tcp://0.0.0.0:%d，状态源 %s"
              % (port, status_url), flush=True)

    def _accept(self):
        while True:
            try:
                c, addr = self.srv.accept()
            except Exception:
                return
            with self.lock:
                self.clients.append(c)
            print("[bridge] PlanMap 已连接: %s" % (addr,), flush=True)
            threading.Thread(target=self._recv, args=(c,), daemon=True).start()

    def _recv(self, c):
        buf = b""
        while True:
            try:
                d = c.recv(256)
            except Exception:
                d = b""
            if not d:
                with self.lock:
                    if c in self.clients:
                        self.clients.remove(c)
                try:
                    c.close()
                except Exception:
                    pass
                return
            buf += d
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                cmd = line.decode(errors="ignore").strip().upper()
                if not cmd:
                    continue
                print("[bridge] 收到指令: %s" % cmd, flush=True)
                self.broadcast(
                    "DONE 控制环未接入：当前为观测模式（只上报视觉状态）")

    def broadcast(self, text):
        data = (text + "\n").encode()
        with self.lock:
            for c in list(self.clients):
                try:
                    c.sendall(data)
                except Exception:
                    self.clients.remove(c)

    def tick(self):
        """2 Hz 上报：OBSERVE + 飞控高度 + 视觉水平偏差。"""
        st = read_status(self.status_url)
        err = 0.0
        if st and st.get("pose") is not None:
            pose = st["pose"]
            err = math.hypot(float(pose[0]), float(pose[1]))
        if self.clients:
            self.broadcast("PHASE OBSERVE ALT %.2f ERR %.3f RANGE %.2f"
                           % (self.alt.alt if self.alt.ok else 0.0,
                              err, 0.0))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--status-url", default="http://127.0.0.1:8000/status")
    args = ap.parse_args()
    br = Bridge(args.port, args.status_url)
    while True:
        br.tick()
        time.sleep(0.5)


if __name__ == "__main__":
    main()
