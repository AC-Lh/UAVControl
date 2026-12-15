"""实时 AprilTag 检测 v2 —— 修色偏 + 提帧率
修复与优化：
  1. 色偏：picamera2 RGB888 数组为 RGB 序，OpenCV 默认 BGR，直接 imshow 会红蓝互换
     （米色墙面/肤色泛青绿）。现采集后立即转 BGR。
  2. 帧率：检测改在半分辨率(640x360)灰度图上跑，角点×2 映射回全分辨率画框，
     检测耗时约降为 1/4，显示仍为 720p 全清。
  3. 对焦：IMX708 启用连续自动对焦(AfMode=2)，0.5~3m 标签保持清晰。
每秒打印 FPS 与分段耗时(capture/detect/show)，检出时绿框+ID。
检出期间每 5 秒自动存一张 /tmp/detect_snap.jpg 供远程查验。
按 Q 退出（焦点需在 OpenCV 窗口）。
"""
import time
import cv2
from picamera2 import Picamera2

DISP_W, DISP_H = 1280, 720
DET_W, DET_H = 640, 360            # 检测分辨率（显示的 1/2）
SCALE = DISP_W / DET_W             # 角点坐标映射回全分辨率的倍数

picam2 = Picamera2()
cfg = picam2.create_video_configuration(
    main={"size": (DISP_W, DISP_H), "format": "RGB888"},
    controls={"FrameRate": 30, "ExposureTime": 5000, "AnalogueGain": 8.0})
picam2.configure(cfg)
picam2.start()
try:
    picam2.set_controls({"AfMode": 2, "AfRange": 0})   # 连续对焦 / Normal 范围
    print("连续自动对焦已启用 (IMX708)")
except Exception as e:
    print("AF 设置失败，沿用当前焦点:", e)
time.sleep(1)

params = cv2.aruco.DetectorParameters()
params.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
detector = cv2.aruco.ArucoDetector(
    cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11), params)

GREEN = (0, 255, 0)
t_stat = time.time()
frames = hits = 0
ms_cap = ms_det = ms_show = 0.0
last_fps = 0.0
snap_t = 0.0

print("v2 实时检测运行中（色偏已修 + 半分辨率检测），按 Q 退出", flush=True)
frame = None
try:
    while True:
        t0 = time.time()
        rgb = picam2.capture_array()
        frame = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)      # 色偏修复
        t1 = time.time()

        gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
        small = cv2.resize(gray, (DET_W, DET_H), interpolation=cv2.INTER_AREA)
        corners, ids, _ = detector.detectMarkers(small)
        if ids is not None and len(ids):
            hits += len(ids)
            for i in range(len(ids)):
                c = (corners[i][0] * SCALE).astype(int)
                cv2.polylines(frame, [c], True, GREEN, 2)
                cx, cy = int(c[:, 0].mean()), int(c[:, 1].mean())
                cv2.putText(frame, f"ID {int(ids[i][0])}", (cx - 30, cy - 20),
                            cv2.FONT_HERSHEY_SIMPLEX, 0.8, GREEN, 2)
            if time.time() - snap_t > 5:                  # 存快照供远程查验
                cv2.imwrite("/tmp/detect_snap.jpg", frame)
                snap_t = time.time()
        t2 = time.time()

        cv2.putText(frame, f"{last_fps:.0f} FPS  tags={0 if ids is None else len(ids)}",
                    (20, 40), cv2.FONT_HERSHEY_SIMPLEX, 1.0, GREEN, 2)
        cv2.imshow("AprilTag Live Detect v2", frame)
        t3 = time.time()

        ms_cap += (t1 - t0) * 1000
        ms_det += (t2 - t1) * 1000
        ms_show += (t3 - t2) * 1000
        frames += 1
        if t3 - t_stat >= 1.0:
            last_fps = frames / (t3 - t_stat)
            state = f"DETECTED x{hits}" if hits else "searching..."
            print(f"FPS {last_fps:.0f} | {state} | cap {ms_cap/frames:.0f}ms "
                  f"det {ms_det/frames:.0f}ms show {ms_show/frames:.0f}ms", flush=True)
            t_stat, frames, hits = t3, 0, 0
            ms_cap = ms_det = ms_show = 0.0

        if cv2.waitKey(1) & 0xFF == ord('q'):
            break
finally:
    if frame is not None:
        cv2.imwrite("/tmp/last_detect_frame.png", frame)
    picam2.stop()
    cv2.destroyAllWindows()
    print("已退出，最后一帧存于 /tmp/last_detect_frame.png", flush=True)
