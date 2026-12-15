"""执行标定：读 calib_imgs 全部图，输出 RMS、内参、畸变，存 calib.yaml。
同时输出缩放到 1280x720 检测流的内参 calib_720p.yaml（live 检测直接用）。
"""
import cv2
import glob
import os
import sys
import numpy as np

BOARD = (9, 6)
SQUARE = 0.025                       # 方格边长(米)——实测 25mm（2026-11-13 卡尺/直尺测量）
objp = np.zeros((BOARD[0] * BOARD[1], 3), np.float32)
objp[:, :2] = np.mgrid[0:BOARD[0], 0:BOARD[1]].T.reshape(-1, 2) * SQUARE

objpoints, imgpoints = [], []
imgs = sorted(glob.glob(os.path.expanduser("~/vision/calib_imgs/*.png")))
print(f"共 {len(imgs)} 张待标定图", flush=True)
gray_shape = None
for p in imgs:
    img = cv2.imread(p)
    if img is None:
        continue
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    gray_shape = gray.shape[::-1]
    ok, corners = cv2.findChessboardCorners(gray, BOARD, None)
    if not ok:
        print(f"[跳过] 检不到角点: {os.path.basename(p)}", flush=True)
        continue
    corners = cv2.cornerSubPix(gray, corners, (11, 11), (-1, -1),
        criteria=(cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 30, 1e-3))
    objpoints.append(objp)
    imgpoints.append(corners)
    print(f"[OK] {os.path.basename(p)}", flush=True)

if len(objpoints) < 10:
    print(f"有效图仅 {len(objpoints)} 张(<10)，标定不可靠，请重新采集", flush=True)
    sys.exit(1)

rms, mtx, dist, _, _ = cv2.calibrateCamera(objpoints, imgpoints, gray_shape, None, None)
print(f"\n参与标定图像数: {len(objpoints)}")
print(f"重投影误差 RMS: {rms:.4f} px  （放行要求 < 0.5）")
print("内参 K:\n", np.round(mtx, 1))
print("畸变系数:\n", np.round(dist, 5))

def save(path, K):
    fs = cv2.FileStorage(path, cv2.FILE_STORAGE_WRITE)
    fs.write("K", K)
    fs.write("dist", dist)
    fs.release()
    print("已保存", path)

save(os.path.expanduser("~/vision/calib.yaml"), mtx)

# 2304x1296 -> 1280x720 等比缩放（同 FOV，f/c 均乘 720/1296）
s = 720.0 / gray_shape[1]
K720 = mtx * s
K720[2, 2] = 1.0
print("\n720p 检测流内参 K720:\n", np.round(K720, 1))
save(os.path.expanduser("~/vision/calib_720p.yaml"), K720)
