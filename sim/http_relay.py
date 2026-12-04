#!/usr/bin/env python3
"""Windows 侧 TCP 端口转发：树莓派 → 本机 listen 端口 → WSL 的 MJPEG 服务。

为什么需要：WSL2 在 NAT 后面，树莓派访问不到 WSL 内网 IP；而 UDP 大包
（MPEG-TS 1316B）在电台链路上不通（实测 6s 零增长，TCP 正常）。
树莓派拉 http://<Windows-IP>:<listen>/ 即拿到 Gazebo 下视相机画面。

用法：python http_relay.py [--listen 5100] [--target 172.17.79.181:5000]
"""
import argparse
import socket
import threading


def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except Exception:
        pass
    finally:
        for s in (src, dst):
            try:
                s.close()
            except Exception:
                pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--listen", type=int, default=5100)
    ap.add_argument("--target", default="172.17.79.181:5000")
    args = ap.parse_args()
    host, port = args.target.split(":")
    port = int(port)

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", args.listen))
    srv.listen(8)
    print("[relay] 0.0.0.0:%d -> %s:%d" % (args.listen, host, port), flush=True)

    while True:
        c, addr = srv.accept()
        print("[relay] 连接 %s" % (addr,), flush=True)
        try:
            u = socket.create_connection((host, port), timeout=5)
        except Exception as e:
            print("[relay] 目标不可达: %r" % e, flush=True)
            c.close()
            continue
        threading.Thread(target=pipe, args=(c, u), daemon=True).start()
        threading.Thread(target=pipe, args=(u, c), daemon=True).start()


if __name__ == "__main__":
    main()
