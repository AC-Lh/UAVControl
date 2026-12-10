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

# 输出几何与真机 picamera2 对齐：真机 1536x864 等比缩到 640x360（16:9、
# 方形像素、fy=fx）。这里绝不能把 4:3 直接 resize 成 16:9 —— 纵向压 25%
# 会让等效 fy 从 379.9 变成 506.5，PnP 靠倾斜 41.4° 去拟合畸变的正方形，
# 于是解出虚假俯仰、位姿跳变、落点偏移（2026-12-09 仿真复现并定位）。
OUT_W, OUT_H = 640, 360


def fit_output(bgr):
    """任意输入尺寸 -> 640x360，保持方形像素（等比缩放 + 居中裁剪）。

    等比缩放优先保证短边填满，再居中裁掉多余部分；绝不拉伸。
    """
    h, w = bgr.shape[:2]
    if (w, h) == (OUT_W, OUT_H):
        return bgr
    scale = max(OUT_W / float(w), OUT_H / float(h))
    nw, nh = int(round(w * scale)), int(round(h * scale))
    resized = cv2.resize(bgr, (nw, nh), interpolation=cv2.INTER_AREA)
    x0 = (nw - OUT_W) // 2
    y0 = (nh - OUT_H) // 2
    return resized[y0:y0 + OUT_H, x0:x0 + OUT_W]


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
    # 仿真本地 HTTP 源不需要电台窄带限速；默认 50 fps 与 Gazebo 相机、
    # 视觉检测 50 Hz 对齐。若走真实电台链路再显式调低。
    ap.add_argument("--fps", type=int, default=50)
    # Windows 防火墙默认拦 UDP 入站（ffplay/ffmpeg 未放行时会静默收不到）。
    # --tcp 让 WSL 做监听端、Windows 作客户端拉流（出站不受拦），
    # Windows 侧：ffplay tcp://<WSL_IP>:<port>
    ap.add_argument("--tcp", action="store_true")
    # --http：标准库起 MJPEG-over-HTTP（Windows 侧 ffplay 播
    # http://<WSL_IP>:<port>/）。比 ffmpeg 的 tcp?listen 更省事：
    # 断开重连不会让编码器退出，也不需要额外进程。
    ap.add_argument("--http", action="store_true")
    args = ap.parse_args()
    # fps 同时用于 ffmpeg -r/-g 与 HTTP 帧间隔 1/fps：<=0 会在
    # HTTP 分支触发 ZeroDivisionError、在编码分支产生非法 ffmpeg 参数。
    if args.fps <= 0:
        ap.error("--fps 必须为正整数（仿真默认 50，窄带链路可调低）")
    if not 1 <= args.port <= 65535:
        ap.error("--port 必须在 1..65535 之间")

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
             "-s", "%dx%d" % (OUT_W, OUT_H), "-r", str(args.fps), "-i", "-",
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
            bgr = fit_output(bgr)
            if args.http:
                # 注入链路降码率：640x360 + 质量 55（约 1.4 Mbps），
                # 保证电台链路不排队
                okj, bufj = cv2.imencode(
                    ".jpg", bgr, [cv2.IMWRITE_JPEG_QUALITY, 55])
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
