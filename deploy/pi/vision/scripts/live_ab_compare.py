#!/usr/bin/env python3
"""live_ab_compare.py — 检测引擎 A/B 同帧对比（单摄像头双引擎双流）

一个 Picamera2 采集，同一帧灰度图分发给两个检测引擎并行处理：
  [OCV]  OpenCV ArUco（我们现在用的，端口 8000 流）
  [AT3C] AprilRobotics 官方 AprilTag3 C 库 dt-apriltags（端口 8001 流）
首页 http://192.168.1.20:8000/ 两个画面并排显示，晃动标签直接对比。
"""
import time
import threading
import cv2
import numpy as np
from picamera2 import Picamera2
from dt_apriltags import Detector
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# ---------------- 配置 ----------------
W, H = 640, 360
FPS_LOCK = (2000, 19500)
PORT = 8000

OCV_DICT = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11)
OCV_DET = cv2.aruco.ArucoDetector(OCV_DICT, cv2.aruco.DetectorParameters())
OCV_DET.getDetectorParameters().cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX

AT_DET = Detector(families="tag36h11", nthreads=2, quad_decimate=1.0, refine_edges=True)

# ---------------- 共享状态 ----------------
class Engine:
    def __init__(self, name):
        self.name = name
        self.gray = None
        self.result = []        # [(corners, id)]
        self.det_ms = 0.0
        self.det_hz = 0.0
        self.jpeg = None
        self.lock = threading.Lock()

engines = {"ocv": Engine("OCV"), "at3c": Engine("AT3C")}
fps_stat = {"fps": 0.0}
fps_lock = threading.Lock()

def worker_ocv(e):
    while True:
        with e.lock:
            frame, e.gray = e.gray, None
        if frame is None:
            time.sleep(0.001)
            continue
        try:
            t0 = time.perf_counter()
            corners, ids, _ = OCV_DET.detectMarkers(frame)
            dt = (time.perf_counter() - t0) * 1000
        except Exception as ex:
            print(f"[OCV] 异常: {ex}", flush=True)
            continue
        result = list(zip(corners, ids.flatten().tolist())) if ids is not None else []
        with e.lock:
            e.result = result
            e.det_ms = dt
            e.det_hz = 1000.0 / dt if dt > 0 else 0.0

def worker_at3c(e):
    while True:
        with e.lock:
            frame, e.gray = e.gray, None
        if frame is None:
            time.sleep(0.001)
            continue
        try:
            t0 = time.perf_counter()
            dets = AT_DET.detect(frame)
            dt = (time.perf_counter() - t0) * 1000
        except Exception as ex:
            print(f"[AT3C] 异常: {ex}", flush=True)
            continue
        result = [(d.corners, d.tag_id) for d in dets]
        with e.lock:
            e.result = result
            e.det_ms = dt
            e.det_hz = 1000.0 / dt if dt > 0 else 0.0

def annotate(frame_bgr, e, color):
    with e.lock:
        result, dms, dhz = e.result, e.det_ms, e.det_hz
    for corners, tid in result:
        pts = np.asarray(corners, dtype=np.float32).reshape(-1, 2)
        ip = pts.astype(int)
        cv2.polylines(frame_bgr, [ip], True, (0, 255, 0), 2)
        for p in ip:
            cv2.circle(frame_bgr, tuple(p), 2, (0, 0, 255), -1)
        cx, cy = pts.mean(axis=0).astype(int)
        cv2.putText(frame_bgr, f"ID {tid}", (cx - 30, cy - 14),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 0), 2)
    status = f"DETECTED x{len(result)}" if result else "searching..."
    cv2.putText(frame_bgr, f"[{e.name}] {dms:4.1f}ms/{dhz:4.1f}Hz | {status}",
                (10, 24), cv2.FONT_HERSHEY_SIMPLEX, 0.55, color, 2)
    return frame_bgr

def capture_loop():
    picam2 = Picamera2()
    cfg = picam2.create_video_configuration(
        main={"size": (W, H), "format": "RGB888"},
        controls={"FrameDurationLimits": FPS_LOCK},
    )
    picam2.configure(cfg)
    picam2.start()
    time.sleep(1.0)

    n, t_stat = 0, time.perf_counter()
    while True:
        frame = picam2.capture_array()          # RGB888 字节序实测为 BGR
        gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)

        for e in engines.values():
            with e.lock:
                e.gray = gray                    # 同一帧分发给两个引擎

        with fps_lock:
            fps = fps_stat["fps"]
        for key, e in engines.items():
            out = frame.copy()
            out = annotate(out, e, (0, 255, 0) if key == "ocv" else (255, 200, 0))
            cv2.putText(out, f"cap {fps:5.1f} fps", (10, H - 12),
                        cv2.FONT_HERSHEY_SIMPLEX, 0.5, (255, 255, 255), 1)
            ok, buf = cv2.imencode(".jpg", out, [cv2.IMWRITE_JPEG_QUALITY, 75])
            if ok:
                with e.lock:
                    e.jpeg = buf.tobytes()

        n += 1
        now = time.perf_counter()
        if now - t_stat >= 1.0:
            with fps_lock:
                fps_stat["fps"] = n / (now - t_stat)
            n, t_stat = 0, now

class StreamHandler(BaseHTTPRequestHandler):
    def _mjpeg(self, key):
        e = engines[key]
        self.send_response(200)
        self.send_header("Content-Type", "multipart/x-mixed-replace; boundary=frame")
        self.end_headers()
        try:
            while True:
                with e.lock:
                    data = e.jpeg
                if data is None:
                    time.sleep(0.02)
                    continue
                self.wfile.write(b"--frame\r\nContent-Type: image/jpeg\r\n\r\n")
                self.wfile.write(data)
                self.wfile.write(b"\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        if self.path == "/stream/ocv":
            self._mjpeg("ocv")
        elif self.path == "/stream/at3c":
            self._mjpeg("at3c")
        elif self.path == "/":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(
                b"<html><head><title>Engine A/B Compare</title>"
                b"<style>body{margin:0;background:#111;color:#eee;font-family:sans-serif}"
                b".row{display:flex}.cell{flex:1;padding:4px;text-align:center}"
                b"img{width:100%}</style></head>"
                b"<body><div class='row'>"
                b"<div class='cell'><h3>[OCV] OpenCV ArUco (8000)</h3><img src='/stream/ocv'></div>"
                b"<div class='cell'><h3>[AT3C] AprilTag3-C (dt-apriltags)</h3><img src='/stream/at3c'></div>"
                b"</div></body></html>")
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *args):
        pass

if __name__ == "__main__":
    threading.Thread(target=worker_ocv, args=(engines["ocv"],), daemon=True).start()
    threading.Thread(target=worker_at3c, args=(engines["at3c"],), daemon=True).start()
    threading.Thread(target=capture_loop, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), StreamHandler)
    print("A/B compare ready: http://192.168.1.20:8000/", flush=True)
    srv.serve_forever()
