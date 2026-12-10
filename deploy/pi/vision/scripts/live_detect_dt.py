#!/usr/bin/env python3
"""live_detect_dt.py — A/B 对照组：AprilRobotics 官方 AprilTag3 C 引擎（dt-apriltags）

与 live_detect_stream.py（端口 8000，OpenCV ArUco 引擎）架构完全一致：
同样的 640×360@50fps 采集、双线程、画面叠加样式。
唯一变量：检测引擎换成 AprilRobotics 官方 C 库。
浏览器打开 http://192.168.1.20:8001/stream 对比观看。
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
PORT = 8001
ENGINE = "AT3C"  # AprilTag3 C 官方引擎标签

DETECTOR = Detector(
    families="tag36h11",
    nthreads=4,
    quad_decimate=1.0,   # 不降采样，与 OpenCV 侧公平对比
    refine_edges=True,   # 与 OpenCV SUBPIX 精修对应
)

# ---------------- 共享状态 ----------------
gray_latest = None
gray_lock = threading.Lock()
det_result = []           # [(cornersNx2, id), ...]
det_lock = threading.Lock()
stats = {"fps": 0.0, "det_ms": 0.0, "det_hz": 0.0}
stats_lock = threading.Lock()
jpeg_frame = None
jpeg_lock = threading.Lock()

def detect_worker():
    global gray_latest, det_result
    while True:
        with gray_lock:
            frame = gray_latest
            gray_latest = None
        if frame is None:
            time.sleep(0.001)
            continue
        try:
            t0 = time.perf_counter()
            dets = DETECTOR.detect(frame)
            dt = (time.perf_counter() - t0) * 1000
        except Exception as e:
            print(f"[detect_worker] 检测异常: {e}", flush=True)
            continue
        result = [(d.corners, d.tag_id) for d in dets]
        with det_lock:
            det_result = result
        with stats_lock:
            stats["det_ms"] = dt
            stats["det_hz"] = 1000.0 / dt if dt > 0 else 0.0

def annotate(frame_bgr):
    with det_lock:
        result = det_result
    for corners, tid in result:
        pts = np.asarray(corners, dtype=np.float32).reshape(-1, 2)
        ip = pts.astype(int)
        cv2.polylines(frame_bgr, [ip], True, (0, 255, 0), 2)
        for p in ip:
            cv2.circle(frame_bgr, tuple(p), 2, (0, 0, 255), -1)
        cx, cy = pts.mean(axis=0).astype(int)
        cv2.putText(frame_bgr, f"ID {tid}", (cx - 30, cy - 14),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 0), 2)
    with stats_lock:
        fps, dms, dhz = stats["fps"], stats["det_ms"], stats["det_hz"]
    status = f"DETECTED x{len(result)}" if result else "searching..."
    color = (0, 255, 0) if result else (0, 200, 255)
    cv2.putText(frame_bgr, f"[{ENGINE}] {fps:5.1f} fps | det {dms:4.1f}ms/{dhz:4.1f}Hz | {status}",
                (10, 24), cv2.FONT_HERSHEY_SIMPLEX, 0.55, color, 2)
    return frame_bgr

def capture_loop():
    global jpeg_frame, gray_latest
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
        with gray_lock:
            gray_latest = gray

        out = annotate(frame)

        n += 1
        now = time.perf_counter()
        if now - t_stat >= 1.0:
            with stats_lock:
                stats["fps"] = n / (now - t_stat)
            n, t_stat = 0, now

        ok, buf = cv2.imencode(".jpg", out, [cv2.IMWRITE_JPEG_QUALITY, 75])
        if ok:
            with jpeg_lock:
                jpeg_frame = buf.tobytes()

class StreamHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/stream":
            self.send_response(200)
            self.send_header("Content-Type", "multipart/x-mixed-replace; boundary=frame")
            self.end_headers()
            try:
                while True:
                    with jpeg_lock:
                        data = jpeg_frame
                    if data is None:
                        time.sleep(0.02)
                        continue
                    self.wfile.write(b"--frame\r\nContent-Type: image/jpeg\r\n\r\n")
                    self.wfile.write(data)
                    self.wfile.write(b"\r\n")
            except (BrokenPipeError, ConnectionResetError):
                pass
        else:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(
                b"<html><head><title>AprilTag3-C Engine</title></head>"
                b"<body style='margin:0;background:#111;text-align:center'>"
                b"<img src='/stream' style='max-width:100%;max-height:100vh'>"
                b"</body></html>")
    def log_message(self, *args):
        pass

if __name__ == "__main__":
    threading.Thread(target=detect_worker, daemon=True).start()
    threading.Thread(target=capture_loop, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), StreamHandler)
    print(f"[{ENGINE}] MJPEG stream ready: http://192.168.1.20:{PORT}/stream", flush=True)
    srv.serve_forever()
