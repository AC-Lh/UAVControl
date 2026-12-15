#!/usr/bin/env python3
"""live_detect_stream.py — AprilTag 识别 + MJPEG 网络推流（无显示器调试用）

架构与 live_detect_v3 一致（双线程、50fps 锁定、SUBPIX 精修），
仅把 cv2.imshow 显示替换为 MJPEG HTTP 流：
  浏览器打开 http://<pi_ip>:8000 即可看到带识别标注的实时画面。
"""
import os
import time
import threading
import cv2
import numpy as np
from picamera2 import Picamera2
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# ---------------- 配置 ----------------
W, H = 640, 360
FPS_LOCK = (2000, 19500)          # 帧时长上限 19.5ms -> 51.3fps
PORT = 8000
TAG_DICT = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11)
DETECTOR = cv2.aruco.ArucoDetector(
    TAG_DICT,
    cv2.aruco.DetectorParameters(),  # 默认参数 + 下方精修
)
DETECTOR.getDetectorParameters().cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX

# ---------------- PnP 位姿解算 ----------------
TAG_SIZE = 0.18925                # 打印标签黑框实测 (189.5+189.0)/2 mm（2026-11-13）
SQUARE_OBJP = np.array([[-TAG_SIZE/2,  TAG_SIZE/2, 0],
                        [ TAG_SIZE/2,  TAG_SIZE/2, 0],
                        [ TAG_SIZE/2, -TAG_SIZE/2, 0],
                        [-TAG_SIZE/2, -TAG_SIZE/2, 0]], dtype=np.float32)  # TL,TR,BR,BL
CALIB_PATH = os.path.expanduser("~/vision/calib.yaml")   # 2304x1296 标定输出
K, DIST = None, None
try:
    fs = cv2.FileStorage(CALIB_PATH, cv2.FILE_STORAGE_READ)
    _K = fs.getNode("K").mat()          # 2304 宽
    DIST = fs.getNode("dist").mat()     # 归一化坐标畸变，跨分辨率模式通用（同 FOV）
    fs.release()
    s = 640.0 / 2304.0                   # 等比缩放到检测流分辨率
    K = _K * s
    K[2, 2] = 1.0
    print(f"[calib] 已加载 {CALIB_PATH} -> K640 fx={K[0,0]:.1f} fy={K[1,1]:.1f}", flush=True)
except Exception as e:
    print(f"[calib] 加载失败，仅检测不解算位姿: {e}", flush=True)

# ---------------- 共享状态 ----------------
gray_latest = None        # 检测线程待处理的最新灰度帧
gray_lock = threading.Lock()
det_result = []           # [(cornersNx1x2, id), ...] 最新识别结果
det_lock = threading.Lock()
stats = {"fps": 0.0, "det_ms": 0.0, "det_hz": 0.0}
stats_lock = threading.Lock()

def detect_worker():
    """检测线程：取最新灰度帧 -> 检测 -> 存结果（带时间戳），旧帧即弃。"""
    global gray_latest, det_result
    first_log = False
    while True:
        with gray_lock:
            frame = gray_latest
            gray_latest = None
        if frame is None:
            time.sleep(0.001)
            continue
        try:
            t0 = time.perf_counter()
            corners, ids, _ = DETECTOR.detectMarkers(frame)
            dt = (time.perf_counter() - t0) * 1000
            result = []
            if ids is not None:
                for c, tid in zip(corners, ids.flatten().tolist()):
                    pose = None
                    if K is not None:
                        okp, rv, tv = cv2.solvePnP(
                            SQUARE_OBJP, c, K, DIST, flags=cv2.SOLVEPNP_IPPE_SQUARE)
                        if okp:
                            pose = (rv, tv)
                    result.append((c, tid, pose))
                if not first_log:
                    z_info = ""
                    if result and result[0][2] is not None:
                        z_info = f"，z={result[0][2][1][2][0]:.3f}m"
                    print(f"[detect_worker] 首次检出 ID {ids.flatten().tolist()}"
                          f"{z_info}，耗时 {dt:.1f}ms", flush=True)
                    first_log = True
        except Exception as e:
            # 后处理与检测一体保护：任何异常不允许杀死检测线程
            print(f"[detect_worker] 检测异常: {e}", flush=True)
            time.sleep(0.01)
            continue
        with det_lock:
            det_result = (result, time.monotonic())   # 结果带时间戳，供超时失效
        with stats_lock:
            stats["det_ms"] = dt
            stats["det_hz"] = 1000.0 / dt if dt > 0 else 0.0

def annotate(frame_bgr):
    """叠加识别结果与状态信息（结果超过 0.5s 未刷新则标记 STALE）。"""
    with det_lock:
        result, det_ts = det_result
    stale = (time.monotonic() - det_ts) > 0.5
    for corners, tid, pose in result:
        pts = corners.reshape(-1, 2).astype(int)
        cv2.polylines(frame_bgr, [pts], True, (0, 255, 0), 2)
        cx, cy = pts.mean(axis=0).astype(int)
        cv2.putText(frame_bgr, f"ID {tid}", (cx - 30, cy - 14),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 0), 2)
        if pose is not None:
            rv, tv = pose
            x, y, z = tv[0][0], tv[1][0], tv[2][0]
            cv2.drawFrameAxes(frame_bgr, K, DIST, rv, tv, 0.08, 2)
            cv2.putText(frame_bgr,
                        f"x{x:+.3f} y{y:+.3f} z{z:.2f}m",
                        (cx - 60, cy + 20),
                        cv2.FONT_HERSHEY_SIMPLEX, 0.5, (0, 255, 255), 2)
    with stats_lock:
        fps, dms, dhz = stats["fps"], stats["det_ms"], stats["det_hz"]
    if result and stale:
        status, color = "STALE (detect stalled)", (0, 0, 255)
    elif result:
        status, color = f"DETECTED x{len(result)}", (0, 255, 0)
    else:
        status, color = "searching...", (0, 200, 255)
    cv2.putText(frame_bgr, f"[OCV] {fps:5.1f} fps | det {dms:4.1f}ms/{dhz:4.1f}Hz | {status}",
                (10, 24), cv2.FONT_HERSHEY_SIMPLEX, 0.55, color, 2)
    return frame_bgr

def capture_loop():
    """主循环：采集 -> 标注 -> 编码 JPEG。带看门狗：相机异常自动释放并重启恢复。"""
    global jpeg_frame, jpeg_lock, gray_latest
    while True:
        picam2 = None
        try:
            picam2 = Picamera2()
            cfg = picam2.create_video_configuration(
                main={"size": (W, H), "format": "RGB888"},
                controls={"FrameDurationLimits": FPS_LOCK},
            )
            picam2.configure(cfg)
            picam2.start()
        except Exception as e:
            print(f"[capture] 相机启动失败，释放后 5s 重试: {e}", flush=True)
            try:
                if picam2 is not None:
                    picam2.close()      # close() 才真正释放相机设备
            except Exception:
                pass
            time.sleep(5)
            continue

        n, t_stat = 0, time.perf_counter()
        try:
            while True:
                frame = picam2.capture_array()      # RGB888 字节序实测为 BGR
                gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
                with gray_lock:
                    gray_latest = gray               # 交给检测线程，旧帧被覆盖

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
        except Exception as e:
            # 看门狗：CSI/USB 抖动等导致采集崩溃时，彻底释放相机后重启而不是静默冻结
            print(f"[capture] 采集异常，释放相机并重启: {e}", flush=True)
            try:
                picam2.stop()
                picam2.close()          # 必须 close()，仅 stop() 会留下 Device busy
            except Exception:
                pass
            time.sleep(1.0)

class StreamHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(
                b"<html><head><title>AprilTag Live</title></head>"
                b"<body style='margin:0;background:#111;text-align:center'>"
                b"<img src='/stream' style='max-width:100%;max-height:100vh'>"
                b"</body></html>")
            return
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
                    self.wfile.write(
                        b"--frame\r\nContent-Type: image/jpeg\r\n\r\n")
                    self.wfile.write(data)
                    self.wfile.write(b"\r\n")
            except (BrokenPipeError, ConnectionResetError):
                pass  # 浏览器断开属正常
        else:
            self.send_response(404)
            self.end_headers()
    def log_message(self, *args):
        pass  # 静默访问日志

if __name__ == "__main__":
    jpeg_frame, jpeg_lock = None, threading.Lock()
    threading.Thread(target=detect_worker, daemon=True).start()
    threading.Thread(target=capture_loop, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), StreamHandler)
    print(f"MJPEG stream ready: http://192.168.1.20:{PORT}/stream", flush=True)
    srv.serve_forever()
