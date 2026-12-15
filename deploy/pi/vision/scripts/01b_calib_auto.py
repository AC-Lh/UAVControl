"""标定图自动采集：远程触发，无需键盘。
每隔 2.5 秒自动存一张，共 28 张，存 ~/vision/calib_imgs/。
采集期间请持棋盘格缓慢变换位置/角度/距离（覆盖画面四角与中心，倾斜<45°）。
用法: python3 01b_calib_auto.py [张数,默认28] [间隔秒,默认2.5]
"""
import os
import sys
import time
import cv2
from picamera2 import Picamera2

N = int(sys.argv[1]) if len(sys.argv) > 1 else 28
GAP = float(sys.argv[2]) if len(sys.argv) > 2 else 2.5
SAVE = os.path.expanduser("~/vision/calib_imgs")
os.makedirs(SAVE, exist_ok=True)
for f in os.listdir(SAVE):                       # 清空旧图
    os.remove(os.path.join(SAVE, f))

picam2 = Picamera2()
cfg = picam2.create_still_configuration(
    main={"size": (2304, 1296), "format": "RGB888"})   # 16:9 原生模式，与 720p 检测流同 FOV
picam2.configure(cfg)
picam2.start()
try:
    picam2.set_controls({"AfMode": 2, "AfRange": 0})
except Exception:
    pass
time.sleep(1.5)

print(f"开始采集 {N} 张，间隔 {GAP}s —— 请持续移动棋盘格！", flush=True)
for i in range(N):
    frame = picam2.capture_array()               # 字节序即 BGR
    path = f"{SAVE}/img_{i+1:02d}.png"
    cv2.imwrite(path, frame)
    print(f"[{i+1}/{N}] {path}", flush=True)
    if i < N - 1:
        time.sleep(GAP)
picam2.stop()
print("采集完成", flush=True)
