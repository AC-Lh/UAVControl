"""带实时预览的标定采集：浏览器看画面摆姿势，检测到棋盘格才存图。
预览: http://192.168.1.20:8000/stream  绿字=可见(会存图) 红字=不可见(不会存)
用法: python3 calib_preview_capture.py [张数,默认36] [间隔秒,默认3]
"""
import os
import sys
import time
import threading
import cv2
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from picamera2 import Picamera2

BOARD = (9, 6)
N = int(sys.argv[1]) if len(sys.argv) > 1 else 36
GAP = float(sys.argv[2]) if len(sys.argv) > 2 else 3.0
SAVE = os.path.expanduser("~/vision/calib_imgs")
os.makedirs(SAVE, exist_ok=True)
for f in os.listdir(SAVE):                       # 清空旧图
    os.remove(os.path.join(SAVE, f))

jpeg_frame, jpeg_lock = None, threading.Lock()
cam_lock = threading.Lock()                      # picamera2 非线程安全，所有 capture 加锁
state = {"visible": False, "saved": 0}

picam2 = Picamera2()
cfg = picam2.create_video_configuration(
    main={"size": (2304, 1296), "format": "RGB888"},
    lores={"size": (640, 360), "format": "YUV420"})
picam2.configure(cfg)
try:
    picam2.set_controls({"AfMode": 2, "AfRange": 0})
except Exception:
    pass
picam2.start()

# ---- 标定专用：手动固定焦点 + 锁曝光（AF 易对近处杂物合焦，禁用）----
try:
    picam2.set_controls({"AfMode": 0, "LensPosition": 0.8})   # 焦点≈1.25m，景深覆盖0.8~2m
    md = picam2.capture_metadata()
    exp = md.get("ExposureTime")
    gain = md.get("AnalogueGain")
    picam2.set_controls({"AeEnable": False,
                         "ExposureTime": exp, "AnalogueGain": gain})
    print(f"[锁定] 手动焦点 0.80D(≈1.25m) | 曝光 {exp}us | 增益 {gain:.2f}", flush=True)
except Exception as e:
    print(f"[警告] 锁定失败(继续连续AF): {e}", flush=True)


def lores_bgr(lores):
    small = cv2.cvtColor(lores, cv2.COLOR_YUV2BGR_I420)
    gray = cv2.cvtColor(small, cv2.COLOR_BGR2GRAY)
    ok, _ = cv2.findChessboardCorners(
        gray, BOARD,
        cv2.CALIB_CB_FAST_CHECK + cv2.CALIB_CB_ADAPTIVE_THRESH + cv2.CALIB_CB_NORMALIZE_IMAGE)
    return ok, small


def preview_worker():
    """预览线程 ~15fps：lores 缩小图 + 可见性提示。"""
    global jpeg_frame
    while True:
        with cam_lock:
            lores = picam2.capture_array("lores")
        ok, small = lores_bgr(lores)
        color = (0, 255, 0) if ok else (0, 0, 255)
        tip = f"BOARD VISIBLE -> saving {state['saved']}/{N}" if ok \
            else f"NOT VISIBLE - move board  {state['saved']}/{N}"
        cv2.putText(small, tip, (10, 26), cv2.FONT_HERSHEY_SIMPLEX, 0.6, color, 2)
        okj, buf = cv2.imencode(".jpg", small, [cv2.IMWRITE_JPEG_QUALITY, 75])
        if okj:
            with jpeg_lock:
                jpeg_frame = buf.tobytes()
        time.sleep(0.03)


def capture_worker():
    """采集线程：每隔 GAP 秒检查一次，仅当棋盘格可见才存主分辨率大图。"""
    time.sleep(1.5)
    print(f"开始采集 {N} 张（仅存可见帧），间隔 {GAP}s", flush=True)
    while state["saved"] < N:
        t0 = time.time()
        with cam_lock:
            ok, _ = lores_bgr(picam2.capture_array("lores"))
        if ok:
            with cam_lock:
                frame = picam2.capture_array("main")
            state["saved"] += 1
            path = f"{SAVE}/img_{state['saved']:02d}.png"
            cv2.imwrite(path, frame)
            print(f"[{state['saved']}/{N}] {path}", flush=True)
        time.sleep(max(0.0, GAP - (time.time() - t0)))
    print("采集完成", flush=True)


class H(BaseHTTPRequestHandler):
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
                        time.sleep(0.05)
                        continue
                    self.wfile.write(b"--frame\r\nContent-Type: image/jpeg\r\n\r\n")
                    self.wfile.write(data)
                    self.wfile.write(b"\r\n")
            except Exception:
                pass
        else:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(b'<html><body style="margin:0;background:#111;'
                             b'text-align:center"><img src="/stream" '
                             b'style="max-width:100vw;max-height:100vh"></body></html>')

    def log_message(self, *a):
        pass


threading.Thread(target=preview_worker, daemon=True).start()
threading.Thread(target=capture_worker, daemon=True).start()
print("预览就绪: http://192.168.1.20:8000/stream", flush=True)
ThreadingHTTPServer(("0.0.0.0", 8000), H).serve_forever()
