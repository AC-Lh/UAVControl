"""迭代精修标定：逐图重投影误差 → 剔除离群帧 → 重算，循环至收敛。
基于 01b/02b 采集的 ~/vision/calib_imgs，输出同 02b（calib.yaml / calib_720p.yaml）。
"""
import cv2
import glob
import os
import sys
import numpy as np

BOARD = (9, 6)
SQUARE = 0.025                       # 实测 25mm（2026-11-13）
MIN_KEEP = 24                        # 剔除下限，防止剔穿

objp = np.zeros((BOARD[0] * BOARD[1], 3), np.float32)
objp[:, :2] = np.mgrid[0:BOARD[0], 0:BOARD[1]].T.reshape(-1, 2) * SQUARE

imgs = sorted(glob.glob(os.path.expanduser("~/vision/calib_imgs/*.png")))
print(f"共 {len(imgs)} 张待标定图", flush=True)
views = []                           # (文件名, objp, corners)
gray_shape = None
for p in imgs:
    img = cv2.imread(p)
    if img is None:
        continue
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    gray_shape = gray.shape[::-1]
    ok, corners = cv2.findChessboardCorners(gray, BOARD, None)
    if not ok:
        print(f"[跳过] {os.path.basename(p)} 检不到角点", flush=True)
        continue
    corners = cv2.cornerSubPix(gray, corners, (11, 11), (-1, -1),
        criteria=(cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER, 30, 1e-3))
    views.append((os.path.basename(p), objp, corners))

print(f"检出角点 {len(views)} 张，开始迭代筛选", flush=True)

kept = list(range(len(views)))
rms = None
for it in range(8):
    o = [views[i][1] for i in kept]
    ip = [views[i][2] for i in kept]
    rms, mtx, dist, rvecs, tvecs = cv2.calibrateCamera(o, ip, gray_shape, None, None)
    # 逐图误差
    per = []
    for idx, rv, tv in zip(kept, rvecs, tvecs):
        proj, _ = cv2.projectPoints(views[idx][1], rv, tv, mtx, dist)
        err = cv2.norm(views[idx][2], proj, cv2.NORM_L2) / np.sqrt(len(views[idx][1]))
        per.append((err, idx))
    per.sort(reverse=True)
    if rms < 0.5 or len(kept) <= MIN_KEEP:
        break
    worst_err, worst_idx = per[0]
    if worst_err <= max(1.3, rms * 1.5):   # 离群不明显就停
        break
    print(f"[迭代{it+1}] RMS={rms:.4f}  剔除 {views[worst_idx][0]} (误差 {worst_err:.3f}px, "
          f"中位 {per[len(per)//2][0]:.3f}px)", flush=True)
    kept.remove(worst_idx)

print(f"\n=== 收敛结果 ===")
print(f"保留 {len(kept)}/{len(views)} 张 | RMS = {rms:.4f} px（放行线 0.5 @2304）")
o = [views[i][1] for i in kept]
ip = [views[i][2] for i in kept]
rms, mtx, dist, _, _ = cv2.calibrateCamera(o, ip, gray_shape, None, None)
print(f"最终 RMS = {rms:.4f} px")
print("内参 K:\n", np.round(mtx, 1))
print("畸变系数:\n", np.round(dist, 5))

def save(path, K):
    fs = cv2.FileStorage(path, cv2.FILE_STORAGE_WRITE)
    fs.write("K", K)
    fs.write("dist", dist)
    fs.release()
    print("已保存", path)

save(os.path.expanduser("~/vision/calib.yaml"), mtx)
s = 720.0 / gray_shape[1]
K720 = mtx * s
K720[2, 2] = 1.0
print("\n720p 内参 K720:\n", np.round(K720, 1))
save(os.path.expanduser("~/vision/calib_720p.yaml"), K720)
print("\n[换算说明] RMS 是在 2304x1296 上算的：折算到 640x360 检测分辨率 = RMS×(640/2304)=%.3f px"
      % (rms * 640.0 / gray_shape[0]), flush=True)
