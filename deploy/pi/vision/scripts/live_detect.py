"""实时 AprilTag 检测 + 显示器叠加显示（树莓派桌面 DISPLAY=:0）
画面实时显示，检出 tag36h11 时画绿色角框并显示 ID 与帧率。
Ctrl+C 或按 Q 退出。
"""
import cv2
import time
from picamera2 import Picamera2

picam2 = Picamera2()
cfg = picam2.create_video_configuration(
    main={"size": (1280, 720), "format": "RGB888"},
    controls={"FrameRate": 30, "ExposureTime": 5000, "AnalogueGain": 8.0})
picam2.configure(cfg)
picam2.start()
# Camera Module 3 (IMX708) 自带对焦马达：开连续自动对焦
try:
    picam2.set_controls({"AfMode": 2, "AfRange": 0})  # 连续对焦, Normal 范围
    print("自动对焦已启用")
except Exception as e:
    print("无自动对焦(定焦模块), 跳过:", e)

params = cv2.aruco.DetectorParameters()
params.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
detector = cv2.aruco.ArucoDetector(
    cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11), params)

GREEN = (0, 255, 0)
fps_t0, frames, hits = time.time(), 0, 0
print("实时检测运行中，按 Q 退出")

try:
    while True:
        frame = picam2.capture_array()
        gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
        corners, ids, _ = detector.detectMarkers(gray)
        frames += 1

        if ids is not None and len(ids) > 0:
            hits += len(ids)
            cv2.aruco.drawDetectedMarkers(frame, corners, ids)
            c = corners[0][0]
            cx, cy = (c[:, 0].mean(), c[:, 1].mean())
            cv2.putText(frame, f"ID {int(ids[0][0])}", (int(cx) - 30, int(cy) - 40),
                        cv2.FONT_HERSHEY_SIMPLEX, 0.8, GREEN, 2)

        if time.time() - fps_t0 >= 1.0:
            fps = frames / (time.time() - fps_t0)
            state = f"DETECTED x{hits}" if hits else "searching..."
            print(f"FPS {fps:.0f} | {state}")
            fps_t0, frames, hits = time.time(), 0, 0
            cv2.putText(frame, f"{fps:.0f} FPS", (20, 40),
                        cv2.FONT_HERSHEY_SIMPLEX, 1.0, GREEN, 2)

        cv2.imshow("AprilTag Live Detect", frame)
        if cv2.waitKey(1) & 0xFF == ord('q'):
            break
finally:
    cv2.imwrite("/tmp/last_detect_frame.png", frame)
    picam2.stop()
    cv2.destroyAllWindows()
    print("已退出，最后一帧存于 /tmp/last_detect_frame.png")
