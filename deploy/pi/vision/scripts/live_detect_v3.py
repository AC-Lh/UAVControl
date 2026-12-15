"""实时 AprilTag 检测 v3.2 —— 50fps 达标版
50fps 排障结论（本机四组隔离基准实测）：
  - 相机管线/前处理不是瓶颈：纯采集 52fps、采集+灰度缩放 51.7fps；
  - 主犯 cv2.imshow：720p 帧经 X11 上传每帧 ~15ms → 降到 640x360 后恢复 51.7fps
    （F 组实测），窗口用 WINDOW_NORMAL 放大到 1280x720，GTK 缩放显示不缩水；
  - 从犯 暗光下连续对焦拉风箱丢帧：帧时长锁定后影响已可接受（F 组含 AF 达标）；
  - FrameDurationLimits=(2ms,19.5ms) 锁 50fps 交付，AE 只能提增益不能拖快门。
架构：相机直接输出 640x360@50（ISP 一次缩放完成）→ 灰度交后台检测线程
      （~50Hz，检出即绿框）→ 原帧叠加检测框直接 imshow（放大窗口）。按 Q 退出。
注：暗光下 AE 以增益换快门（Gain 可到 12+），画面会偏噪——补光即可改善。
"""
import time
import threading
import cv2
from picamera2 import Picamera2

DISP_W, DISP_H = 640, 360          # 检测/显示/采集三位一体：相机直接出 640x360
DET_W, DET_H = 640, 360            # 消除 720p 全尺寸 cvtColor 与两次缩放开销
TARGET_FPS = 50

picam2 = Picamera2()
cfg = picam2.create_video_configuration(
    main={"size": (DISP_W, DISP_H), "format": "RGB888"},
    controls={"FrameRate": TARGET_FPS})
picam2.configure(cfg)
picam2.start()
try:
    picam2.set_controls({"AfMode": 2, "AfRange": 0})  # 连续自动对焦
    print("连续自动对焦已启用")
except Exception as e:
    print("AF 设置失败:", e)
picam2.set_controls({"FrameDurationLimits": (2000, 19500)})  # 锁 ≥51fps
time.sleep(1.5)
meta = picam2.capture_metadata()
print("实际生效: ExposureTime=%dus Gain=%.1f FrameRate=%.1f" % (
    meta["ExposureTime"], meta["AnalogueGain"], 1e6 / meta["FrameDuration"]), flush=True)

params = cv2.aruco.DetectorParameters()
params.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
detector = cv2.aruco.ArucoDetector(
    cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11), params)

# ---- 后台检测线程：取走即清，每帧只检一次（最多 50Hz，杜绝同帧重检）----
det_gray = None
det_result = (None, None)
running = True

def detect_worker():
    global det_result, det_gray
    while running:
        g = det_gray
        if g is None:
            time.sleep(0.001)
            continue
        det_gray = None                    # 先清空再检，主循环可继续写入新帧
        corners, ids, _ = detector.detectMarkers(g)
        det_result = (corners, ids)

threading.Thread(target=detect_worker, daemon=True).start()

cv2.namedWindow("AprilTag Live Detect", cv2.WINDOW_NORMAL)
cv2.resizeWindow("AprilTag Live Detect", 1280, 720)

GREEN = (0, 255, 0)
t_stat = time.time()
frames = hits = 0
ms_cap = ms_show = 0.0
last_fps = 0.0
snap_t = 0.0
frame = None

print(f"v3.2 实时检测运行中（目标 {TARGET_FPS}fps），按 Q 退出", flush=True)
try:
    while True:
        t0 = time.time()
        frame = picam2.capture_array()                # 640x360 BGR，字节序直接用
        det_gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)   # 小图转换 ~0.7ms
        t1 = time.time()

        corners, ids = det_result                     # 最新检测结果（至多旧一帧）
        n = 0 if ids is None else len(ids)
        show = frame                                  # 原地叠加，无需缩放
        if n:
            hits += n
            for i in range(n):
                c = corners[i][0].astype(int)         # 640x360 坐标直接用
                cv2.polylines(show, [c], True, GREEN, 2)
                cx, cy = int(c[:, 0].mean()), int(c[:, 1].mean())
                cv2.putText(show, f"ID {int(ids[i][0])}", (cx - 20, cy - 12),
                            cv2.FONT_HERSHEY_SIMPLEX, 0.55, GREEN, 2)
            if time.time() - snap_t > 5:              # 存快照供远程查验
                cv2.imwrite("/tmp/detect_snap.jpg", frame)
                snap_t = time.time()
        cv2.putText(show, f"{last_fps:.0f} FPS  tags={n}", (10, 22),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.6, GREEN, 2)
        cv2.imshow("AprilTag Live Detect", show)
        t2 = time.time()

        frames += 1
        ms_cap += (t1 - t0) * 1000
        ms_show += (t2 - t1) * 1000
        if t2 - t_stat >= 1.0:
            last_fps = frames / (t2 - t_stat)
            state = f"DETECTED x{hits}" if hits else "searching..."
            print(f"FPS {last_fps:.0f} | {state} | cap+pre {ms_cap/frames:.0f}ms "
                  f"det+show {ms_show/frames:.0f}ms", flush=True)
            t_stat, frames, hits = t2, 0, 0
            ms_cap = ms_show = 0.0

        if cv2.pollKey() & 0xFF == ord('q'):          # 非阻塞按键轮询
            break
finally:
    running = False
    if frame is not None:
        cv2.imwrite("/tmp/last_detect_frame.png", frame)
    picam2.stop()
    cv2.destroyAllWindows()
    print("已退出", flush=True)
