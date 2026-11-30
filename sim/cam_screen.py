#!/usr/bin/env python3
"""Gazebo 下视相机画面 → Windows 全屏显示（树莓派相机在环测试用）。

用途：把仿真里的下视相机画面推到 Windows 指定 UDP 端口，Windows 侧用
ffplay 全屏显示。树莓派摄像头对准这个窗口拍摄，形成
"真实相机 → 真实检测 → 仿真世界"的硬件在环闭环（屏幕在环）。

闭环为什么成立：屏幕里 tag 偏离画面中心 = 虚拟下视相机光轴偏离，
树莓派 PnP 的 x/y 正好等效这个偏差；高度用飞控 relative_alt，不用 PnP z
（相机到屏幕距离恒定，z 无意义）。

用法：
  python3 cam_screen.py                # 推 udp://<网关>:5020
  python3 cam_screen.py --port 5021
"""
import argparse
import subprocess
import threading
import time

import cv2
import numpy as np
from gz.msgs10.image_pb2 import Image
from gz.transport13 import Node

WORLD = "iris_vision"
CAM_TOPIC = ("/world/%s/model/iris_with_gimbal/model/iris_with_standoffs"
             "/link/base_link/sensor/down_cam/image" % WORLD)


def windows_host():
    """WSL 默认网关 = Windows 宿主（WSL2 NAT）。"""
    try:
        out = subprocess.check_output(["ip", "route"], text=True)
        for line in out.splitlines():
            if line.startswith("default"):
                return line.split()[2]
    except Exception:
        pass
    return "172.17.64.1"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=5020)
    # 注入链路（WSL→Windows→电台→树莓派）带宽有限：默认 15fps，
    # 30fps 全质量 MJPEG（~10 Mbps）会把链路打满、TCP 排队出秒级延迟，
    # 标定探针采样因此错位（2026-11-30 实测）。
    ap.add_argument("--fps", type=int, default=15)
    # Windows 防火墙默认拦 UDP 入站（ffplay/ffmpeg 未放行时会静默收不到）。
    # --tcp 让 WSL 做监听端、Windows 作客户端拉流（出站不受拦），
    # Windows 侧：ffplay tcp://<WSL_IP>:<port>
    ap.add_argument("--tcp", action="store_true")
    # --http：标准库起 MJPEG-over-HTTP（Windows 侧 ffplay 播
    # http://<WSL_IP>:<port>/）。比 ffmpeg 的 tcp?listen 更省事：
    # 断开重连不会让编码器退出，也不需要额外进程。
    ap.add_argument("--http", action="store_true")
    args = ap.parse_args()

    host = windows_host()
    if args.http:
        url = "http://0.0.0.0:%d/" % args.port
    elif args.tcp:
        url = "tcp://0.0.0.0:%d?listen=1" % args.port
    else:
        url = "udp://%s:%d?pkt_size=1316" % (host, args.port)

    # 编码器看门狗：TCP 模式下客户端（ffplay）断开会让 ffmpeg 退出，
    # 这里在下一次写帧时自动重建，免得"关一下窗口就得重启脚本"。
    enc = {"proc": None}

    def ensure_encoder():
        proc = enc["proc"]
        if proc is not None and proc.poll() is None:
            return proc
        proc = subprocess.Popen(
            ["ffmpeg", "-loglevel", "error",
             "-f", "rawvideo", "-pix_fmt", "bgr24",
             "-s", "640x480", "-r", str(args.fps), "-i", "-",
             "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
             "-g", str(args.fps), "-pix_fmt", "yuv420p",
             "-f", "mpegts", url],
            stdin=subprocess.PIPE)
        enc["proc"] = proc
        print("[cam] 编码器已启动 -> %s" % url, flush=True)
        return proc

    state = {"w": 0, "h": 0}
    jpeg = {"data": None}

    def on_image(msg):
        if msg.pixel_format_type != 3:      # 只要 RGB
            return
        buf = np.frombuffer(msg.data, dtype=np.uint8)
        try:
            bgr = cv2.cvtColor(buf.reshape(msg.height, msg.width, 3),
                               cv2.COLOR_RGB2BGR)
            if (msg.width, msg.height) != (state["w"], state["h"]):
                state["w"], state["h"] = msg.width, msg.height
                print("[cam] 帧尺寸 %dx%d" % (msg.width, msg.height),
                      flush=True)
            if (msg.width, msg.height) != (640, 480):
                bgr = cv2.resize(bgr, (640, 480))
            if args.http:
                # 注入链路降码率：640x360 + 质量 55（约 1.4 Mbps），
                # 保证电台链路不排队
                small = bgr
                if bgr.shape[1] != 640 or bgr.shape[0] != 360:
                    small = cv2.resize(bgr, (640, 360))
                okj, bufj = cv2.imencode(
                    ".jpg", small, [cv2.IMWRITE_JPEG_QUALITY, 55])
                if okj:
                    jpeg["data"] = bufj.tobytes()
            else:
                ensure_encoder().stdin.write(bgr.tobytes())
        except Exception:
            # 管道断了：丢掉这个编码器，下一帧重建
            proc = enc["proc"]
            if proc is not None:
                try:
                    proc.kill()
                except Exception:
                    pass
                enc["proc"] = None
            return

    node = Node()
    ok = node.subscribe(Image, CAM_TOPIC, on_image)
    print("[cam] 订阅=%s -> %s" % (ok, CAM_TOPIC), flush=True)

    if args.http:
        import http.server

        class H(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header(
                    "Content-Type", "multipart/x-mixed-replace; boundary=frame")
                self.end_headers()
                while True:
                    d = jpeg["data"]
                    if d is None:
                        time.sleep(0.01)
                        continue
                    try:
                        self.wfile.write(
                            b"--frame\r\nContent-Type: image/jpeg\r\n"
                            b"Content-Length: " + str(len(d)).encode()
                            + b"\r\n\r\n" + d + b"\r\n")
                    except Exception:
                        return
                    time.sleep(1.0 / args.fps)

            def log_message(self, *a):
                pass

        srv = http.server.ThreadingHTTPServer(("0.0.0.0", args.port), H)
        threading.Thread(target=srv.serve_forever, daemon=True).start()

    print("[cam] 推流 -> %s（Windows: ffplay %s）" % (url, url), flush=True)
    while True:
        time.sleep(1)


if __name__ == "__main__":
    main()
