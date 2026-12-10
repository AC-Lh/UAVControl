"""AprilTag 检测实测（无屏模式，SSH 可跑）
用 cv2.aruco + DICT_APRILTAG_36h11 检测打印的 tag36h11 标签，
连续采 100 帧，统计检出情况并保存一张标注图到 ~/vision/results/。
"""
import cv2
import numpy as np
import os
from picamera2 import Picamera2

OUT = os.path.expanduser("~/vision/results")
os.makedirs(OUT, exist_ok=True)

picam2 = Picamera2()
cfg = picam2.create_video_configuration(
    main={"size": (1280, 720), "format": "RGB888"},
    controls={"FrameRate": 30, "ExposureTime": 2000, "AnalogueGain": 8.0})
picam2.configure(cfg)
picam2.start()

params = cv2.aruco.DetectorParameters()
# 台架静态场景：角点亚像素精修有助于 PnP 精度
params.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
detector = cv2.aruco.ArucoDetector(
    cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11), params)

N = 100
hits = 0
ids_seen = set()
last = None
for i in range(N):
    frame = picam2.capture_array()
    gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
    corners, ids, _ = detector.detectMarkers(gray)
    if ids is not None and len(ids) > 0:
        hits += 1
        last = (frame, corners, ids)
        ids_seen.update(int(x) for x in ids.flatten())

print(f"采样 {N} 帧, 检出 {hits} 帧, 检出率 {hits/N*100:.0f}%")
print(f"看到的标签 ID: {sorted(ids_seen) if ids_seen else '无'}")

if last:
    frame, corners, ids = last
    cv2.aruco.drawDetectedMarkers(frame, corners, ids)
    path = os.path.join(OUT, "tag_detected.png")
    cv2.imwrite(path, frame)
    c = corners[0][0]
    print(f"角点像素坐标: TL({c[0][0]:.0f},{c[0][1]:.0f}) TR({c[1][0]:.0f},{c[1][1]:.0f}) "
          f"BR({c[2][0]:.0f},{c[2][1]:.0f}) BL({c[3][0]:.0f},{c[3][1]:.0f})")
    print(f"标注图已保存: {path}")
else:
    print("100 帧全部未检出——检查标签是否在画面内、光照是否充足")
picam2.stop()
