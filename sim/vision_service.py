#!/usr/bin/env python3
"""
视觉降落伴飞服务（WSL 侧）

职责：
  1) 订阅 Gazebo 下视相机 -> AprilTag36h11 检测 + PnP 解算
  2) 叠加可视化（标记框、中心十字、误差/高度/阶段）后经 ffmpeg 推 RTSP
     供 PlanMap 拉流显示：rtsp://127.0.0.1:8554/vision
  3) TCP 控制通道（默认 127.0.0.1:8765，文本行协议）：
        START       开始"起飞->视觉引导降落"任务
        RETURN      返航入槽（RTL 标准返航到家上空 -> 接管 GUIDED -> 视觉入槽）
        ABORT       中止（悬停，切 LAND）
        STATUS      查询当前状态
     服务主动上报：PHASE <阶段> / STATE alt=.. err=.. range=.. / DONE ...
  4) 阶段同时用 STATUSTEXT "VLS:xxx" 回传飞控链路

用法：
  python3 vision_service.py                 # 起服务（推流 + 等 START）
  python3 vision_service.py --auto          # 起服务并立即开始任务
  python3 vision_service.py --no-stream     # 不推流，只做检测/控制
"""
import argparse
import math
import os
import queue
import socket
import subprocess
import sys
import threading
import time

import cv2
import numpy as np
from gz.msgs10.image_pb2 import Image
from gz.transport13 import Node
from pymavlink import mavutil

# ---------------- 相机/视觉 ----------------
WORLD = "iris_vision"
CAM_TOPIC = ("/world/%s/model/iris_with_gimbal/model/iris_with_standoffs"
             "/link/base_link/sensor/down_cam/image" % WORLD)
IMG_W, IMG_H = 640, 480
# 与现行仿真资产对齐（start_sim.sh 将相机 HFOV 打补丁为 0.8643，
# make_dual_pad.py / run_prod_vision.sh 使用大码 0.75 m、小码 0.10 m）。
# 可用环境变量覆盖，避免再次与资产脱节（2026-12-23 审查 S5）。
HFOV = float(os.environ.get("SIM_HFOV", "0.8643"))
FX = (IMG_W / 2.0) / math.tan(HFOV / 2.0)
K = np.array([[FX, 0, IMG_W / 2.0], [0, FX, IMG_H / 2.0], [0, 0, 1]], np.float64)
DIST = np.zeros(5)
TAG_SIZE = float(os.environ.get("SIM_TAG_SIZE", "0.75"))   # 单码边长 (m)
DET_SCALE = 2.0                     # 检测前放大倍数（远处标记）
CAM_OFFSET_FRD = np.array([0.0, 0.0, 0.13])   # 相机相对机体中心，向下 0.13m
# 下视相机系 → 机体 FRD（与上方 pos 解算同一约定）：
#   相机 x(图像右) = 机体 y(右)
#   相机 y(图像下) = 机体 -x(后)   ← 光轴已朝下，图像"下"是机尾不是地面
#   相机 z(光轴)   = 机体 z(下)
# 2026-11-28 首版把 cam y 映射成 body z，导致 θ_tag 恒为 ±90°、机头越转
# 越偏（实测航向偏差 152°）——下视相机的图像下方向必须落到机体后方。
CAM_TO_BODY = np.array([[0.0, -1.0, 0.0],
                        [1.0, 0.0, 0.0],
                        [0.0, 0.0, 1.0]])

# ---------------- 精度优化开关（2026-12-03）----------------
# 全部默认关闭/保持原行为，台架 A/B 时逐项用环境变量开启：
#   SIM_PNP_REFINE=1       PnP LM 精化（S-02）
#   SIM_REPROJ_MAX=1.0     重投影像素门控，0=关闭（R-03）
#   SIM_TAG_CONFIRM=3      连续 N 帧确认，1=关闭（R-02）
#   SIM_POSE_FILTER=0.6    一阶低通系数，1.0=关闭（R-06）
#   SIM_DUAL_FUSION=1      近地双码加权融合（R-05）
#   SIM_LATENCY_COMP=1     时延前推（E-02）
PNP_REFINE = os.environ.get("SIM_PNP_REFINE", "0") == "1"
REPROJ_MAX = float(os.environ.get("SIM_REPROJ_MAX", "0"))
TAG_CONFIRM_N = max(1, int(os.environ.get("SIM_TAG_CONFIRM", "1")))
POSE_FILTER_ALPHA = float(os.environ.get("SIM_POSE_FILTER", "1.0"))
DUAL_FUSION = os.environ.get("SIM_DUAL_FUSION", "0") == "1"
DUAL_FUSION_TOL = float(os.environ.get("SIM_DUAL_TOL", "0.05"))
LATENCY_COMP = os.environ.get("SIM_LATENCY_COMP", "0") == "1"
LATENCY_MAX_AGE = 0.15       # 前推时间上限 (s)
LATENCY_EXTRA = float(os.environ.get("SIM_LATENCY_EXTRA", "0.04"))
LATENCY_MAX_SPEED = 3.0      # 估速上限，防噪声放大 (m/s)


def _wrap_angle(a):
    """角度归一化到 [-pi, pi]，用于 yaw 低通/融合。"""
    return math.atan2(math.sin(a), math.cos(a))

# ---------------- 飞控/控制 ----------------
MAV_CONN = "udp:127.0.0.1:14560"
CONFIRM_ALT = 5.0     # 悬停确认高度 (m)
KP = 0.5              # 位置误差 -> 速度 (1/s)
VMAX = 1.5            # 水平限速 (m/s)
VMAX_LOW = 0.8        # 低空水平限幅：近地少横移，减少大速度过冲
DESCEND_FAST = 0.4    # 高空主降速度 (m/s)；0.5→0.4（用户反馈"稍快"）
DESCEND_LOW = 0.3     # 低空主降速度（< DESCEND_LOW_ALT）
DESCEND_LOW_ALT = 4.0 # 低空减速带起点 (m)
DESCEND_SLOW = 0.2
ALIGN_TOL = 0.15
HOLD_TIME = 1.5
LOST_HOVER = 1.0
LOST_REACQ = 3.0
REACQ_STEP = 1.0
LAND_ALT = 0.30
# DEC-09：与真机同构的中止分层（auto=高空 RTL、低空 LAND）。
ABORT_MODE = os.environ.get("UAV_ABORT_MODE", "auto").strip().lower()
ABORT_RTL_ALT = float(os.environ.get("UAV_ABORT_RTL_ALT", "8.0"))

# ---------------- 末段硬化（方案 v1.1 第 5 节）----------------
# 剖面：主降分档（高空 0.4 / 低空 0.3）→ 末端 1.2 m 起 -0.2 缓降且
# 持续视觉修正 → 0.3 m 切 LAND 交飞控收尾。
# 2026-11-28 用户反馈"边识别边降落精度差、速度稍快"：主降段减速 +
# 主降增益 1.5→2.0（跟踪更紧）。**末端保持 1.2/-0.2 不变**——实测
# 把末端拉长到 1.8 m、降速到 -0.15 反而更差（0.02~0.07 m vs 0.005 m）：
# 低空悬停越久随机漂移越多，而 <0.1 m/s 的小速度指令飞控执行不动
#（EKF 死区），慢末端不带来修正收益，只累积漂移。
TERMINAL_ALT = 1.2       # 末端段起点（勿上调，见上）
# 末端丢标直接交 LAND 的高度上限，与 TERMINAL_ALT 同档。
BLIND_LAND_ALT = 1.2
TERMINAL_VZ = 0.2        # 末端缓降速度 (m/s)
TERMINAL_VMAX = 0.5      # 末端水平限幅 (m/s)
TERMINAL_KP = 0.8        # 末端增益（共用 KP 0.5 在低空偏软，残差收敛慢）
# 末端小残差分段增益：P 控制在 1 cm 残差下只给 8 mm/s（飞控几乎吃不动），
# 单靠 0.8 增益最后几毫米收敛不动；残差 <0.1 m 时切高增益把残差压到
# 测量噪声量级（门限 0.02 m 以内），大残差仍走 0.8 防过冲。
TERMINAL_KP_FINE = 1.8   # 末端精修增益（err ≤ FINER_ERR）
TERMINAL_FINE_ERR = 0.1  # 精修增益切入残差 (m)
CORRECT_TOL = 0.5        # 水平偏差超过该值先停降纠偏 (m)
REACQ_MAX = 2            # 连续重捕失败上限（达到即悬停等人工）
LAND_ERR_MAX = 0.35      # 入槽判定门限（槽宽余量 50%）

# ---------------- 机头对准（方案 2.④ yaw_rate = Ky·θ_tag）----------------
# θ_tag = tag +x 轴（机槽进入方向）相对机头的夹角；正值表示需要顺时针
# （机体 z 向下为正）转。ALIGN 需位置 + 航向双条件都满足才算对中。
YAW_KP = 1.2             # 偏航误差 -> 角速度 (1/s)
YAW_MAX = 0.6            # 对中阶段角速度限幅 (rad/s)
YAW_TRACK_MAX = 0.4      # 下降阶段航向保持限幅 (rad/s)
YAW_TOL = 0.09           # 对中门限（约 5°）

CTRL_PORT = 8765
RTSP_URL = "rtsp://0.0.0.0:8554/vision"

# ---------------- 双尺度标记（方案 v1.1 第 4 节）----------------
# 大码负责远距捕获（15 m→5 m），小码负责近距精确对准（5 m→触地）——
# 单尺度大码在 1.2 m 高时占满 80° 视场，漂移 >0.12 m 角点即被裁，
# 末端根本无法持续修正（2026-11-28 实测）。仿真：大码 1.6 m（ID 0），
# 小码 0.20 m（ID 1，贴在台面白边带内，不遮挡大码）；真机按方案
# 60 cm / 8 cm 印刷，只需改这两个尺寸常量与偏移。
TAG_BIG_ID = 0
TAG_SMALL_ID = 1
# 与 make_dual_pad.py / 真机现场码板一致（2026-12-09 用户确认）
TAG_SIZE_BIG = float(os.environ.get("SIM_TAG_BIG_SIZE", "0.75"))
TAG_SIZE_SMALL = float(os.environ.get("SIM_TAG_SMALL_SIZE", "0.10"))
TAG_SWITCH_ALT = 5.0     # 高于 = 用大码，低于 = 用小码（方案第 4 节高度带）
# 小码贴槽中心（偏移为 0）：偏心的小码在低空必然出画——0.3 m 高时
# 视野半宽只有 ~0.25 m，任何 >0.25 m 的安装偏移都会丢标（1.0 m 偏移
# 实测在 1.15 m 就出画）。小码遮挡大码面积 ~1.6%，36h11 的汉明纠错
# 仍能解出大码（实测同帧可同时检出 ID 0 与 1）。
SMALL_TAG_OFFSET = np.array([0.0, 0.0, 0.0])

# ---------------- 返航入槽（方案 v1.1 第 2.③ 节）----------------
# 任务形态：机槽起飞 → 外出任务 → 返航 → 视觉入槽。返航段把飞机从外面
# 用 GUIDED 位置目标带回 home（= 机槽中心 = EKF 原点）上空，再交给既有的
# 视觉对准/下降段。到 5 m 确认高度后才进 ALIGN（方案第 5 节 ①）。
RETURN_ALT = 15.0        # 返航巡航高度 (m)
RETURN_TOL = 2.0         # 到位判据：水平距 home < 2 m（方案第 3 节）
RETURN_TIMEOUT = 150.0   # 返航总超时 (s)，超时悬停等人工


def log(msg):
    print("[%s] %s" % (time.strftime("%H:%M:%S"), msg), flush=True)


class Vision:
    """下视相机 AprilTag 检测，输出标记在机体系(FRD)的位置"""

    def __init__(self):
        self.lock = threading.Lock()
        self.pos = None
        self.range = None
        self.yaw_err = None
        self.cands = {}          # {tag_id: (pos, range, yaw)} 双尺度候选
        self.used = None         # 最近一次 read 选中的 tag id（调试用）
        self.stamp = 0.0
        # 精度项内部状态：重投影误差、低通历史、连续帧确认、估速历史
        self._cand_err = {}
        self._filt = {}
        self._prev = {}
        self._confirm_key = None
        self._confirm_n = 0
        self.frames = 0
        self.hits = 0
        self.last_img = None
        self.pts = None
        # OpenCV 4.10+ 已移除 Dictionary_get/DetectorParameters_create（2026-12-23 审查）
        self.dict = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11)
        self.params = cv2.aruco.DetectorParameters()
        self.params.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
        self.detector = cv2.aruco.ArucoDetector(self.dict, self.params)
        # 两种尺寸的物体点缓存（solvePnP 需要与实际 tag 边长匹配）
        self.obj_by_size = {}
        for size in (TAG_SIZE_BIG, TAG_SIZE_SMALL):
            h = size / 2.0
            self.obj_by_size[size] = np.array(
                [[-h, h, 0], [h, h, 0], [h, -h, 0], [-h, -h, 0]], np.float32)
        self.obj = self.obj_by_size[TAG_SIZE_BIG]
        self.node = Node()
        self.ok = self.node.subscribe(Image, CAM_TOPIC, self._on_image)
        if not self.ok:
            log("相机订阅失败: %s" % CAM_TOPIC)

    def _on_image(self, msg):
        if msg.pixel_format_type != 3:
            return
        buf = np.frombuffer(msg.data, dtype=np.uint8)
        # 回调在 gz-transport 的 C++ 线程里，异常必须全部兜住，否则进程会 terminate
        try:
            bgr = cv2.cvtColor(buf.reshape(msg.height, msg.width, 3),
                               cv2.COLOR_RGB2BGR)
            gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
            gray2 = cv2.resize(gray, None, fx=DET_SCALE, fy=DET_SCALE,
                               interpolation=cv2.INTER_LINEAR)
            corners, ids, _ = self.detector.detectMarkers(gray2)
            with self.lock:
                self.frames += 1
                self.last_img = bgr
                if ids is None or len(ids) == 0:
                    self.pts = None
                    self.cands = {}
                    self._cand_err = {}
                    self._confirm_key = None
                    self._confirm_n = 0
                    return
                # 双尺度：同一帧里大码/小码各自解算，按各自真实边长做 PnP
                cands = {}
                cand_err = {}
                big_pts = None
                for i, raw_id in enumerate(ids.flatten()):
                    mid = int(raw_id)
                    if mid == TAG_BIG_ID:
                        size = TAG_SIZE_BIG
                    elif mid == TAG_SMALL_ID:
                        size = TAG_SIZE_SMALL
                    else:
                        continue
                    pts = (corners[i].reshape(4, 2) / DET_SCALE).astype(
                        np.float32)
                    obj = self.obj_by_size[size]
                    ok, rvec, tvec = cv2.solvePnP(
                        obj, pts, K, DIST,
                        flags=cv2.SOLVEPNP_IPPE_SQUARE)
                    if not ok:
                        continue
                    # 精度项 S-02：LM 精化（默认关）。精化失败保留原始解。
                    if PNP_REFINE:
                        try:
                            rvec, tvec = cv2.solvePnPRefineLM(
                                obj, pts.reshape(-1, 1, 2), K, DIST,
                                rvec, tvec,
                                (cv2.TERM_CRITERIA_EPS
                                 + cv2.TERM_CRITERIA_COUNT, 20, 1e-6))
                        except Exception:
                            pass
                    # 精度项 R-03：重投影门控（默认关）
                    err = 0.0
                    if REPROJ_MAX > 0:
                        try:
                            proj, _ = cv2.projectPoints(
                                obj, rvec, tvec, K, DIST)
                            diff = (proj.reshape(-1, 2)
                                    - pts.reshape(-1, 2))
                            err = float(np.sqrt(np.mean(
                                np.sum(diff * diff, axis=1))))
                        except Exception:
                            err = 999.0
                        if err > REPROJ_MAX:
                            continue
                    t = tvec.ravel()
                    # OpenCV 相机系 (x右 y下 z前) -> 机体 FRD (前右下)
                    pos = np.array([-t[1], t[0], t[2]]) + CAM_OFFSET_FRD
                    rng = float(np.linalg.norm(t))
                    # ---- 机头对准（方案 2.④ yaw_rate = Ky·θ_tag）----
                    # tag 的 +x 轴定义为机槽"进入方向"。rvec → R_cam_tag，
                    # 取 tag x 轴在相机系的方向，经 CAM_TO_BODY 转到机体系
                    # 求夹角 θ；θ=0 表示机头正对进入方向。
                    r_cam_tag, _ = cv2.Rodrigues(rvec)
                    r_body_tag = CAM_TO_BODY @ r_cam_tag
                    tag_x_body = r_body_tag[:, 0]
                    yaw = math.atan2(float(tag_x_body[1]),
                                     float(tag_x_body[0]))
                    if mid == TAG_SMALL_ID:
                        # 小码印在白边带上，位置要补偿回机槽中心：
                        # 槽中心 = 小码位置 - R_body_tag·offset
                        pos = pos - r_body_tag @ SMALL_TAG_OFFSET
                        self.pts = pts
                    else:
                        big_pts = pts
                    # 精度项 R-06：一阶低通（默认 alpha=1.0 关闭）
                    if POSE_FILTER_ALPHA < 1.0:
                        prev = self._filt.get(mid)
                        a = max(0.05, min(1.0, POSE_FILTER_ALPHA))
                        if prev is not None:
                            pos = a * pos + (1.0 - a) * prev[0]
                            yaw = prev[1] + a * _wrap_angle(yaw - prev[1])
                        self._filt[mid] = (pos.copy(), yaw)
                    cands[mid] = (pos, rng, yaw)
                    cand_err[mid] = err
                if not cands:
                    self.pts = None
                    self._confirm_key = None
                    self._confirm_n = 0
                    return
                # 精度项 R-02：连续 N 帧确认（默认 1 = 关闭）。
                # 用"候选码集合"做键：大/小码同帧稳定才算确认，码集变化即重计。
                key = tuple(sorted(cands.keys()))
                if key == self._confirm_key:
                    self._confirm_n += 1
                else:
                    self._confirm_key = key
                    self._confirm_n = 1
                if self._confirm_n < TAG_CONFIRM_N:
                    return
                if big_pts is not None:
                    self.pts = big_pts     # 叠加框优先画大码
                self.cands = cands
                self._cand_err = cand_err
                if TAG_BIG_ID in cands:
                    self.pos, self.range, self.yaw_err = cands[TAG_BIG_ID]
                else:
                    self.pos, self.range, self.yaw_err = cands[TAG_SMALL_ID]
                self.stamp = time.time()
                self.hits += 1
        except Exception:
            return

    def read(self, max_age=0.6, alt=None):
        """返回 (机体系位置, 标记斜距, 机头偏航误差rad)。

        alt 给出当前相对高度：高于 TAG_SWITCH_ALT 优先大码，低于优先小码，
        首选缺失时自动回退到另一个（双尺度热切换，方案第 4 节）。
        yaw 误差与位置同帧同锁返回，避免调用方读到上一次的值。

        精度项（默认全关）：
          SIM_DUAL_FUSION=1  近地两码同帧且中心一致时按距离平方加权融合；
          SIM_LATENCY_COMP=1 用相邻两次读数估速，按位姿年龄前推。
        """
        with self.lock:
            if time.time() - self.stamp > max_age or not self.cands:
                return None, None, None
            use_small = alt is not None and alt <= TAG_SWITCH_ALT
            cands = self.cands
            # R-05：双码融合。只在近地、两码都在、且解算中心一致时启用；
            # 两码中心差超限说明其中一码角点/尺寸有问题，退回主码。
            if (DUAL_FUSION and use_small
                    and TAG_BIG_ID in cands and TAG_SMALL_ID in cands):
                pb, rb, yb = cands[TAG_BIG_ID]
                ps, rs, ys = cands[TAG_SMALL_ID]
                if np.linalg.norm(pb - ps) <= DUAL_FUSION_TOL:
                    wb = 1.0 / max(rb * rb, 1e-6)
                    ws = 1.0 / max(rs * rs, 1e-6)
                    pos = (pb * wb + ps * ws) / (wb + ws)
                    yaw = math.atan2(
                        wb * math.sin(yb) + ws * math.sin(ys),
                        wb * math.cos(yb) + ws * math.cos(ys))
                    rng = (rb * wb + rs * ws) / (wb + ws)
                    self.used = TAG_SMALL_ID
                    return self._compensate(TAG_SMALL_ID, pos, yaw, rng)
            order = ((TAG_SMALL_ID, TAG_BIG_ID) if use_small
                     else (TAG_BIG_ID, TAG_SMALL_ID))
            for tag_id in order:
                if tag_id in cands:
                    self.used = tag_id
                    pos, rng, yaw = cands[tag_id]
                    return self._compensate(tag_id, pos, yaw, rng)
            return None, None, None

    def _compensate(self, tag_id, pos, yaw, rng):
        """E-02 时延前推（默认关）。

        用相邻两次 read 的位置差估码相对速度，按"位姿年龄 + 半个控制周期"
        前推；年龄上限 LATENCY_MAX_AGE，速度上限防噪声放大。
        仿真无采集时间戳，只能以检测发布时间近似；真机应改用采集 monotonic。
        """
        if not LATENCY_COMP:
            return pos.copy(), rng, yaw
        now = time.time()
        prev = self._prev.get(tag_id)
        out = pos.copy()
        if prev is not None:
            dt = now - prev[2]
            if 0.01 < dt < 0.4:
                vel = (pos - prev[0]) / dt
                if np.linalg.norm(vel) < LATENCY_MAX_SPEED:
                    age = min(max(now - self.stamp, 0.0) + LATENCY_EXTRA,
                              LATENCY_MAX_AGE)
                    out = out + vel * age
        self._prev[tag_id] = (pos.copy(), yaw, now)
        return out, rng, yaw

    def snapshot(self):
        with self.lock:
            return self.last_img.copy() if self.last_img is not None else None, \
                   (None if self.pts is None else self.pts.copy())


class Streamer:
    """把叠加后的画面编码成 H.264/MPEG-TS 推到 Windows 侧（PlanMap 用 udp:// 收）"""

    def __init__(self, host=None, port=5000):
        if host is None:
            host = self._windows_host()
        url = "udp://%s:%d?pkt_size=1316" % (host, port)
        self.q = queue.Queue(maxsize=2)
        self.proc = subprocess.Popen(
            ["ffmpeg", "-loglevel", "error",
             "-f", "rawvideo", "-pix_fmt", "bgr24",
             "-s", "%dx%d" % (IMG_W, IMG_H), "-r", "30", "-i", "-",
             "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
             "-g", "30", "-pix_fmt", "yuv420p",
             "-f", "mpegts", url],
            stdin=subprocess.PIPE)
        self.url = url
        self.alive = True
        threading.Thread(target=self._run, daemon=True).start()
        log("视频流已启动: %s （PlanMap 源填 udp://@:%d）" % (url, port))

    @staticmethod
    def _windows_host():
        try:
            out = subprocess.check_output(["ip", "route"], text=True)
            for line in out.splitlines():
                if line.startswith("default"):
                    return line.split()[2]
        except Exception:
            pass
        return "172.17.64.1"

    def push(self, frame):
        try:
            self.q.put_nowait(frame)
        except queue.Full:
            pass

    def _run(self):
        while self.alive:
            try:
                frame = self.q.get(timeout=0.5)
            except queue.Empty:
                continue
            try:
                self.proc.stdin.write(frame.tobytes())
            except Exception:
                log("推流中断（ffmpeg 退出）")
                self.alive = False
                return


class Control:
    """给 PlanMap 的 TCP 文本控制通道"""

    def __init__(self, port=CTRL_PORT):
        self.clients = []
        self.lock = threading.Lock()
        self.port = port
        self.srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(("0.0.0.0", port))
        self.srv.listen(4)
        self.cmd = None
        # 当前用码（big/small），由主循环按 vis.used 每拍同步。
        # 必须在构造时就存在：set_phase / overlay 角标都会读它，若等
        # "首次检测到标记"才赋值，相机第一帧看到标记时主循环就抛
        # AttributeError 直接崩（2026-11-28 实测：一起飞就崩、视频卡死）。
        self.tag = ""
        self.state = {"phase": "IDLE", "alt": 0.0, "err": 0.0, "range": 0.0}
        threading.Thread(target=self._accept, daemon=True).start()
        log("控制通道: tcp://127.0.0.1:%d  (START / RETURN / ABORT / STATUS)" % port)

    def _accept(self):
        while True:
            try:
                c, addr = self.srv.accept()
            except Exception:
                return
            with self.lock:
                self.clients.append(c)
            log("PlanMap 已连接: %s" % (addr,))
            threading.Thread(target=self._recv, args=(c,), daemon=True).start()

    def _recv(self, c):
        buf = b""
        while True:
            try:
                d = c.recv(256)
            except Exception:
                d = b""
            if not d:
                with self.lock:
                    if c in self.clients:
                        self.clients.remove(c)
                return
            buf += d
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                cmd = line.decode(errors="ignore").strip().upper()
                if not cmd:
                    continue
                log("收到指令: %s" % cmd)
                if cmd in ("START", "ABORT", "RETURN"):
                    self.cmd = cmd
                self.broadcast("PHASE %s" % self.state["phase"])

    def broadcast(self, text):
        data = (text + "\n").encode()
        with self.lock:
            for c in list(self.clients):
                try:
                    c.sendall(data)
                except Exception:
                    self.clients.remove(c)

    def set_phase(self, phase, alt=None, err=None, rng=None):
        self.state["phase"] = phase
        if alt is not None:
            self.state["alt"] = alt
        if err is not None:
            self.state["err"] = err
        if rng is not None:
            self.state["range"] = rng
        # 附带当前使用的标记尺度（big/small），供地面站面板显示；
        # 旧版 VisionLink 解析器会忽略该键（向后兼容）
        tag_suffix = (" TAG %s" % self.tag) if self.tag else ""
        self.broadcast("PHASE %s ALT %.2f ERR %.2f RANGE %.2f%s" % (
            phase, self.state["alt"], self.state["err"],
            self.state["range"], tag_suffix))

    def take_cmd(self):
        c, self.cmd = self.cmd, None
        return c


# ---------------- 飞控封装 ----------------
class Fc:
    def __init__(self):
        self.mav = mavutil.mavlink_connection(MAV_CONN)
        if not self.mav.wait_heartbeat(timeout=20):
            raise RuntimeError("未收到飞控心跳，检查 mavlink-router 是否把遥测转发到 udp:127.0.0.1:14560")
        self.mav.mav.request_data_stream_send(self.mav.target_system,
                                              self.mav.target_component, 0, 20, 1)

    def set_mode(self, name, retries=5):
        m = self.mav.mode_mapping()
        if name not in m:
            return False
        for _ in range(retries):
            self.mav.set_mode(m[name])
            for _ in range(20):
                hb = self.mav.recv_match(type="HEARTBEAT", blocking=True, timeout=0.5)
                if hb and hb.custom_mode == m[name]:
                    log("模式 -> %s" % name)
                    return True
            time.sleep(0.5)
        return False

    def statustext(self, text, sev=6):
        self.mav.mav.statustext_send(sev, text.encode()[:50])

    def alt(self, timeout=0.4):
        m = self.mav.recv_match(type="GLOBAL_POSITION_INT", blocking=True,
                                timeout=timeout)
        return m.relative_alt / 1000.0 if m else None

    def ned(self, timeout=0.4):
        m = self.mav.recv_match(type="LOCAL_POSITION_NED", blocking=True,
                                timeout=timeout)
        return (np.array([m.x, m.y, m.z]), -m.z) if m else (None, None)

    def wait_ekf(self, timeout=180):
        need = 1 | 16 | 32
        t0 = time.time()
        while time.time() - t0 < timeout:
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_REQUEST_MESSAGE, 0, 230, 0, 0, 0, 0, 0, 0)
            msg = self.mav.recv_match(type="EKF_STATUS_REPORT", blocking=True, timeout=2)
            if msg and (int(msg.flags) & need) == need:
                return True
            time.sleep(1.5)
        return False

    def arm(self, timeout=90):
        t0 = time.time()
        while time.time() - t0 < timeout:
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_COMPONENT_ARM_DISARM, 0, 1, 0, 0, 0, 0, 0, 0)
            for _ in range(12):
                msg = self.mav.recv_match(type=["COMMAND_ACK", "HEARTBEAT"],
                                          blocking=True, timeout=0.5)
                if msg is None:
                    continue
                if msg.get_type() == "COMMAND_ACK" and \
                        msg.command == mavutil.mavlink.MAV_CMD_COMPONENT_ARM_DISARM:
                    if msg.result == mavutil.mavlink.MAV_RESULT_ACCEPTED:
                        return True
                    break
                if msg.get_type() == "HEARTBEAT" and \
                        (msg.base_mode & mavutil.mavlink.MAV_MODE_FLAG_SAFETY_ARMED):
                    return True
            time.sleep(4)
        return False

    def takeoff(self, alt, timeout=60):
        pre = self.alt(1.0)
        if pre is not None and pre > 1.0:
            log("已在空中 %.2f m" % pre)
            return True
        cmd_alt = alt + 8.0
        for _ in range(6):
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_NAV_TAKEOFF, 0, 0, 0, 0, 0, 0, 0, cmd_alt)
            t0 = time.time()
            ok = None
            while time.time() - t0 < 2.5:
                m = self.mav.recv_match(type="COMMAND_ACK", blocking=True, timeout=0.5)
                if m and m.command == mavutil.mavlink.MAV_CMD_NAV_TAKEOFF:
                    ok = (m.result == mavutil.mavlink.MAV_RESULT_ACCEPTED)
                    break
            if ok:
                break
            time.sleep(1.0)
        if not ok:
            return False
        t0 = time.time()
        cur = 0.0
        while time.time() - t0 < timeout:
            a = self.alt(0.4)
            if a is not None:
                cur = a
                if cur > alt - 0.35:
                    return True
        return cur > 0.5

    def body_vel(self, vf, vr, vd, yaw_rate=None):
        """机体系速度目标；yaw_rate 非 None 时使能偏航角速度通道。

        type_mask：0b0000111111000111 = 速度有效、位置/加速度/偏航角忽略；
        带 yaw_rate 时把 bit11(YAW_RATE) 清零 -> 0b0000011111000111。
        """
        if yaw_rate is None:
            mask = 0b0000111111000111
            yr = 0.0
        else:
            mask = 0b0000011111000111
            yr = yaw_rate
        self.mav.mav.set_position_target_local_ned_send(
            0, self.mav.target_system, self.mav.target_component,
            mavutil.mavlink.MAV_FRAME_BODY_OFFSET_NED,
            mask, 0, 0, 0, vf, vr, vd, 0, 0, 0, 0, yr)

    def hold(self, x, y, z, dur):
        t0 = time.time()
        while time.time() - t0 < dur:
            self.mav.mav.set_position_target_local_ned_send(
                0, self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_FRAME_LOCAL_NED,
                0b110111111000, x, y, z, 0, 0, 0, 0, 0, 0, 0, 0)
            time.sleep(0.1)

    def armed(self, timeout=3.0):
        """读心跳判断解锁态。

        不能"读一次 + 1 s 超时"（2026-11-28 实测踩中）：上游转发器转发的
        心跳在 1 s 窗口内可能恰好没有到达，会误判"未解锁"把返航任务直接
        拒掉。改为在窗口内循环，读到心跳即返回。
        """
        t0 = time.time()
        while time.time() - t0 < timeout:
            m = self.mav.recv_match(type="HEARTBEAT", blocking=True, timeout=0.5)
            # 只认飞控心跳（sysid=1/comp=1）：总线上还有 GCS 心跳（armed=0），
            # 不过滤会把已解锁误判成未解锁（2026-12-23 审查）
            if m is not None and m.get_srcSystem() == 1 \
                    and m.get_srcComponent() == 1:
                return bool(m.base_mode
                            & mavutil.mavlink.MAV_MODE_FLAG_SAFETY_ARMED)
        return None

    def wait_home(self, tol, timeout, stop_check=None):
        """等 RTL 把飞机带回机槽上空（水平距 < tol 连续 1 s 才算到位）。

        只判水平、不等高度：RTL 在 home 上空会继续下降并自动 LAND，接管窗口
        就在"已到家门口、还没落"的这几秒，等高度差收敛会直接错过。
        """
        t0 = time.time()
        good_since = None
        while time.time() - t0 < timeout:
            if stop_check is not None and stop_check():
                return False
            p, h = self.ned(0.3)
            if p is not None and h is not None:
                d = math.hypot(p[0], p[1])
                if d < tol:
                    good_since = good_since or time.time()
                    if time.time() - good_since >= 1.0:
                        log("RTL 到位：水平 %.2f m / 高 %.2f m" % (d, h))
                        return True
                else:
                    good_since = None
            time.sleep(0.2)
        return False

    def goto_local(self, x, y, z, tol_xy, tol_z, timeout):
        """飞往 home 坐标系目标点（LOCAL_NED 位置目标，10 Hz 持续重发）。

        返航段用：home = EKF 原点 = 机槽中心，直接给 (0, 0, -RETURN_ALT)。
        到位判据按方案第 3 节：水平距 < tol_xy 且高度差 < tol_z，
        连续保持 1 s 才算到位（单帧命中可能是过冲瞬间）。
        """
        t0 = time.time()
        good_since = None
        while time.time() - t0 < timeout:
            self.mav.mav.set_position_target_local_ned_send(
                0, self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_FRAME_LOCAL_NED,
                0b110111111000, x, y, z, 0, 0, 0, 0, 0, 0, 0, 0)
            p, h = self.ned(0.2)
            if p is not None and h is not None:
                d = math.hypot(p[0] - x, p[1] - y)
                dz = abs(h + z)          # z 向下为负：目标高度 = -z
                if d < tol_xy and dz < tol_z:
                    good_since = good_since or time.time()
                    if time.time() - good_since >= 1.0:
                        log("到位：水平 %.2f m / 高度差 %.2f m" % (d, dz))
                        return True
                else:
                    good_since = None
            time.sleep(0.1)
        return False


def clamp(v, lim):
    return max(-lim, min(lim, v))


def safe_land(fc, ctrl, reason):
    """DEC-09：仿真中止也执行 RTL/LAND 分层收尾，与真机同构。"""
    try:
        armed = fc.armed(1.0)
    except Exception:
        armed = None
    if armed is None:
        log("[safe] %s：读不到飞控心跳，无法确认解锁状态" % reason)
        return False
    if not armed:
        return True
    try:
        alt = fc.alt(0.5)
    except Exception:
        alt = None
    if ABORT_MODE == "land":
        order = ["LAND", "RTL"]
    elif ABORT_MODE == "rtl":
        order = ["RTL", "LAND"]
    else:
        order = (["RTL", "LAND"]
                 if (alt is None or alt > ABORT_RTL_ALT)
                 else ["LAND", "RTL"])
    alt_txt = "?" if alt is None else "%.2f m" % alt
    for mode in order:
        try:
            if fc.set_mode(mode):
                log("[safe] %s：alt=%s，已切 %s" % (reason, alt_txt, mode))
                try:
                    ctrl.broadcast("SAFE %s：alt=%s，已切 %s"
                                   % (reason, alt_txt, mode))
                    fc.statustext("VLS:%s" % mode)
                except Exception:
                    pass
                return True
        except Exception:
            continue
    msg = "SAFE %s：%s 均失败，需人工接管" % (reason, "/".join(order))
    log(msg)
    try:
        ctrl.broadcast(msg)
    except Exception:
        pass
    return False


class Mission:
    """视觉引导降落状态机"""

    def __init__(self, vis, ctrl, fc):
        self.vis = vis
        self.ctrl = ctrl
        self.fc = fc
        self.abort = False
        self._abort_safe = False

    def phase(self, name):
        log("阶段 %s" % name)
        self.ctrl.set_phase(name)
        # 方案第 8 节：阶段经 STATUSTEXT 回传地面站（消息中心实时显示），
        # VLS: 前缀由 StatustextCn.js 汉化
        self.fc.statustext("VLS:%s" % name)

    def run(self, outbound_return=False):
        fc, vis, ctrl = self.fc, self.vis, self.ctrl
        self.abort = False
        try:
            self.phase("INIT")
            if outbound_return:
                # ---- 返航入槽（方案 2.③；2026-11-30 改标准返航）----
                # 先 RTL 走飞控标准返航（RTL_ALT 爬升/巡航/失控保护同一套），
                # 到机槽上空立刻切 GUIDED 接管——RTL 在 home 上空会继续下降并
                # 自动 LAND，抢不到接管窗口就变成普通 RTL 降落（无视觉修正）。
                if not fc.armed():
                    return self.finish("返航入槽需要飞机已在空中（当前未解锁）")
                self.phase("RETURN_RTL")
                if fc.set_mode("RTL"):
                    # 飞行中不等 EKF：wait_ekf 最长 180 s，会直接错过接管窗口
                    if not fc.wait_home(RETURN_TOL, RETURN_TIMEOUT,
                                        self.check_abort):
                        if self.abort:
                            return self.finish("操作员中止")
                        return self.finish("RTL 返航超时（飞机仍在 RTL，将自主降落）")
                    if not fc.set_mode("GUIDED"):
                        return self.finish("RTL 到位后切 GUIDED 失败（飞机仍在 RTL）")
                else:
                    # RTL 不可用（模式表无该项/被拒绝）→ 回退 GUIDED 位置目标返航
                    log("RTL 模式不可用，回退 GUIDED 位置目标返航")
                    if not fc.set_mode("GUIDED"):
                        return self.finish("模式切换失败")
                    if not fc.wait_ekf():
                        return self.finish("EKF 未就绪")
                    # home = EKF 原点 = 机槽中心（方案第 6 节），飞回 (0,0) 上空
                    if not fc.goto_local(0.0, 0.0, -RETURN_ALT,
                                         RETURN_TOL, 0.8, RETURN_TIMEOUT):
                        return self.finish("返航到位超时，已悬停")
                self.phase("RETURN")
                # 拿到家上空后先降到确认高度（5~8 m 带内），再交给视觉对中
                if not fc.goto_local(0.0, 0.0, -CONFIRM_ALT,
                                     RETURN_TOL, 0.8, 60.0):
                    return self.finish("降高到确认高度超时，已悬停")
                fc.hold(0.0, 0.0, -CONFIRM_ALT, 2.0)
            else:
                if not fc.set_mode("GUIDED"):
                    return self.finish("模式切换失败")
                if not fc.wait_ekf():
                    return self.finish("EKF 未就绪")
                if not fc.arm():
                    return self.finish("解锁失败")
                if not fc.takeoff(CONFIRM_ALT):
                    return self.finish("起飞失败")
                ned, _ = fc.ned(1.0)
                hx, hy = (ned[0], ned[1]) if ned is not None else (0.0, 0.0)
                # 起飞目标特意设得高于确认高度（takeoff 里 alt+8）保证离地，
                # SITL 会继续爬向那个目标——必须显式收敛回 CONFIRM_ALT 再交给
                # 视觉。2026-11-29 台架实测：不收敛直接在 8.6 m 进 DESCEND，
                # 高空视场里大码偏心 + 固定增益 → 横移 3 m 振荡，90 s 超时
                # 才切 LAND（落点偏 0.9 m）。
                if not fc.goto_local(hx, hy, -CONFIRM_ALT, 1.0, 0.5, 45.0):
                    log("降高到确认高度超时，按当前高度继续")
                fc.hold(hx, hy, -CONFIRM_ALT, 2.0)

            # ---- 对中确认 ----
            self.phase("ALIGN")
            t0 = time.time()
            hold = None
            alt = CONFIRM_ALT
            while time.time() - t0 < 40:
                if self.check_abort():
                    return self.finish("操作员中止")
                p, r, yaw = vis.read(0.6, alt)
                a = fc.alt(0.2)
                if a is not None:
                    alt = a
                vz_cmd = -clamp((CONFIRM_ALT - alt) * 0.8, 0.5)
                if p is None:
                    fc.body_vel(0, 0, vz_cmd)
                    time.sleep(0.1)
                    continue
                err = math.hypot(p[0], p[1])
                ctrl.set_phase("ALIGN", alt, err, r)
                # 机头对准：yaw_rate = Ky·θ_tag（θ 为 None 时不使能该通道）
                yr = None if yaw is None else clamp(YAW_KP * yaw, YAW_MAX)
                fc.body_vel(clamp(KP * p[0], VMAX), clamp(KP * p[1], VMAX),
                            vz_cmd, yr)
                # 双条件对中：位置 < ALIGN_TOL 且航向 < YAW_TOL 持续 HOLD_TIME
                aligned = err < ALIGN_TOL and yaw is not None \
                    and abs(yaw) < YAW_TOL
                if aligned:
                    hold = hold or time.time()
                    if time.time() - hold > HOLD_TIME:
                        log("对中完成 err=%.3f m yaw=%.3f rad tag=%s"
                            % (err, yaw,
                               "small" if vis.used == TAG_SMALL_ID else "big"))
                        break
                else:
                    hold = None
                time.sleep(0.08)

            # ---- 视觉引导下降（三段剖面 + 纠偏 + 失败计数，方案第 5 节）----
            self.phase("DESCEND")
            t0 = time.time()
            lost_at = None
            last_p, last_p_t = None, 0.0
            lost_episodes = 0      # 连续重捕失败计数（视觉恢复即清零）
            landed_err = None      # 切 LAND 前最后一次视觉水平偏差（入槽判定）
            last_yaw = None        # 切 LAND 前最后一次航向误差（入槽判定）
            alt = CONFIRM_ALT
            while time.time() - t0 < 90:
                if self.check_abort():
                    return self.finish("操作员中止")
                p, r, yaw = vis.read(0.6, alt)
                a = fc.alt(0.2)
                if a is not None:
                    alt = a
                if p is not None:
                    last_p, last_p_t = p, time.time()
                    last_yaw = yaw
                    lost_at = None
                    lost_episodes = 0

                if alt < LAND_ALT:
                    # 末端贴地：记录最后视觉偏差供入槽判定，切 LAND 交飞控。
                    # 此处**不做悬停精对准**（2026-11-28 实测）：低空把残差
                    # 从 5 cm 压到 2 cm 需要 <0.1 m/s 的速度指令，飞控速度环
                    # 在 EKF 噪声下执行不动；悬停等待只会拉长随机漂移时间，
                    # 实测比"直接交 LAND"更差（0.02~0.07 m vs 0.005 m）。
                    if last_p is not None:
                        landed_err = math.hypot(last_p[0], last_p[1])
                    log("到达 %.2f m，切 LAND（tag=%s err=%s）"
                        % (alt, "small" if vis.used == TAG_SMALL_ID else "big",
                           "—" if landed_err is None
                           else "%.3f m" % landed_err))
                    break

                if p is None:
                    # ---- 视觉丢失分级（方案 5 节中止条件）----
                    lost_at = lost_at or time.time()
                    lost = time.time() - lost_at
                    # 末端段丢标 = tag 出画（1.6 m 单码在 1.2 m 高时占满 80°
                    # 视场，漂移 >0.12 m 角点即被裁）——此时爬升重捕只会形成
                    # "降→丢→爬→再降"的振荡（2026-11-28 实测 4 分钟 6 轮）。
                    # 最后一次水平偏差足够小就直接交 LAND 收尾：LAND_SPEED
                    # 限速下降，比来回爬升安全也更快。
                    if alt <= BLIND_LAND_ALT and last_p is not None \
                            and math.hypot(last_p[0], last_p[1]) < 0.4 \
                            and lost >= LOST_HOVER:
                        landed_err = math.hypot(last_p[0], last_p[1])
                        log("末端丢标（tag 出画），切 LAND 收尾 alt=%.2f err=%.2f"
                            % (alt, landed_err))
                        break
                    if last_p is not None and time.time() - last_p_t < 6 \
                            and TERMINAL_ALT < alt < 5.0:
                        # 仅主降段允许短时盲降；末端贴地段不再盲降
                        ctrl.set_phase("DESCEND_BLIND", alt, 0.0, 0.0)
                        fc.body_vel(0, 0, DESCEND_SLOW)
                    elif lost < LOST_HOVER:
                        ctrl.set_phase("HOVER")
                        fc.body_vel(0, 0, 0)
                    elif lost < LOST_REACQ:
                        ctrl.set_phase("LOST")
                        fc.body_vel(0, 0, -REACQ_STEP * 0.5)
                    else:
                        # ---- 连续 2 次重捕失败 → 悬停等人工（不自动飞走）----
                        lost_episodes += 1
                        if lost_episodes >= REACQ_MAX:
                            fc.body_vel(0, 0, 0)
                            return self.finish(
                                "视觉连续 %d 次丢失未恢复，已悬停等人工"
                                % lost_episodes)
                        ctrl.set_phase("REACQ", alt, 0.0, 0.0)
                        fc.hold(0, 0, -max(alt, 3.0), 1.5)
                        lost_at = None
                    time.sleep(0.1)
                    continue

                err = math.hypot(p[0], p[1])
                # 下降全程保持机头对准（限幅小一档，避免下降中甩头）
                yr = None if yaw is None else clamp(YAW_KP * yaw, YAW_TRACK_MAX)
                if alt > TERMINAL_ALT and err > CORRECT_TOL:
                    # ---- 偏差过大先停降纠偏，偏差回落再降 ----
                    ctrl.set_phase("CORRECT", alt, err, r)
                    fc.body_vel(clamp(KP * p[0] * 1.5, VMAX),
                                clamp(KP * p[1] * 1.5, VMAX), 0, yr)
                elif alt <= TERMINAL_ALT:
                    # ---- 末端段：-0.15 缓降 + 持续视觉修正（不再 1.2m 盲降）----
                    # 末端单独调增益：低空残差小，共用 KP 0.5 的增益在
                    # 厘米级误差下几乎不动；<0.1 m 再切精修增益压残差
                    ctrl.set_phase("TERMINAL", alt, err, r)
                    kp_t = TERMINAL_KP_FINE if err <= TERMINAL_FINE_ERR \
                        else TERMINAL_KP
                    fc.body_vel(clamp(kp_t * p[0], TERMINAL_VMAX),
                                clamp(kp_t * p[1], TERMINAL_VMAX),
                                TERMINAL_VZ, yr)
                else:
                    # 主降段分档（2026-11-28 用户反馈"稍快、精度差"）：高空
                    # 快降，低空减速给视觉修正留时间；近地再收窄水平限幅。
                    # 增益保持 1.5：试过 2.0，低空横向速度过大引发过冲振荡
                    #（erm 在 0.01↔0.09 之间来回摆，落点反弹到 0.08 m）。
                    low = alt <= DESCEND_LOW_ALT
                    vlim = VMAX_LOW if low else VMAX
                    vz = DESCEND_LOW if low else DESCEND_FAST
                    ctrl.set_phase("DESCEND", alt, err, r)
                    fc.body_vel(clamp(KP * p[0] * 1.5, vlim),
                                clamp(KP * p[1] * 1.5, vlim), vz, yr)
                time.sleep(0.08)

            # ---- LAND ----
            self.phase("LAND")
            fc.set_mode("LAND")
            t0 = time.time()
            while time.time() - t0 < 40:
                a = fc.alt(0.5)
                if a is not None and a < LAND_ALT:
                    break
                time.sleep(0.5)
            ned, alt = fc.ned(1.0)
            # 入槽判定（方案第 7 节判据：水平偏差 < 槽宽余量 50% + 航向对齐）
            # 精度给到毫米（%.3f）：两位数会把 4~14 mm 的差异全显示成 0.01
            verdict = ""
            if landed_err is not None:
                verdict = " 入槽偏差 %.3f m %s" % (
                    landed_err, "OK" if landed_err < LAND_ERR_MAX else "偏大")
            if last_yaw is not None:
                verdict += " 航向偏差 %.1f° %s" % (
                    math.degrees(abs(last_yaw)),
                    "OK" if abs(last_yaw) < YAW_TOL else "偏大")
            self.finish("降落完成 alt=%.2f%s ned=%s" % (
                alt or 0, verdict,
                "None" if ned is None else np.round(ned, 2)))
        except Exception as e:
            self.finish("异常: %r" % e)

    def check_abort(self):
        if self.ctrl.take_cmd() == "ABORT":
            self.abort = True
        if self.abort and not self._abort_safe:
            self._abort_safe = True
            # 与真机一致：中止不能只停制导，必须交给飞控 RTL/LAND。
            safe_land(self.fc, self.ctrl, "操作员中止")
        return self.abort

    def finish(self, text):
        log(text)
        self.ctrl.set_phase("DONE")
        self.ctrl.broadcast("DONE %s" % text)
        self.fc.statustext("VLS:DONE")


def overlay(img, pts, status):
    if img is None:
        return None
    h, w = img.shape[:2]
    cv2.line(img, (w // 2 - 12, h // 2), (w // 2 + 12, h // 2), (0, 255, 255), 1)
    cv2.line(img, (w // 2, h // 2 - 12), (w // 2, h // 2 + 12), (0, 255, 255), 1)
    if pts is not None:
        poly = pts.reshape(-1, 1, 2).astype(np.int32)
        cv2.polylines(img, [poly], True, (0, 255, 0), 2)
        cx, cy = pts.mean(axis=0)
        cv2.line(img, (w // 2, h // 2), (int(cx), int(cy)), (0, 200, 255), 1)
    y = 18
    for line in status:
        # 极小角标（2026-11-28 用户决策）：文字主体已上移 PlanMap 面板，
        # 画面只留这行排障角标；检测框与中心十字才是锁定的直观证据
        cv2.putText(img, line, (10, y), cv2.FONT_HERSHEY_SIMPLEX, 0.45,
                    (0, 255, 0), 1, cv2.LINE_AA)
        y += 18
    return img


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--auto", action="store_true", help="启动后立即开始任务")
    ap.add_argument("--no-stream", action="store_true", help="不推流")
    args = ap.parse_args()

    log("=" * 56)
    log(" 视觉降落伴飞服务")
    log(" 相机 %s" % CAM_TOPIC)
    log("=" * 56)

    vis = Vision()
    time.sleep(1.5)
    log("相机订阅=%s 已收 %d 帧" % (vis.ok, vis.frames))

    ctrl = Control()
    streamer = None if args.no_stream else Streamer()

    try:
        fc = Fc()
    except Exception as e:
        log("飞控连接失败: %r" % e)
        fc = None

    mission = Mission(vis, ctrl, fc) if fc else None
    running = False
    t_start = time.time()

    while True:
        # 双尺度用码同步给控制通道（面板显示"大码/小码"）：
        # 无检测时也要显式清空，保证 ctrl.tag 任何时候都读得到
        if vis.used == TAG_SMALL_ID:
            ctrl.tag = "small"
        elif vis.used == TAG_BIG_ID:
            ctrl.tag = "big"
        else:
            ctrl.tag = ""
        img, pts = vis.snapshot()
        if streamer is not None and img is not None:
            p, r, _yaw = vis.read(0.6, ctrl.state["alt"])
            if p is not None:
                # 视频上只留一行极小角标（2026-11-28 用户决策）：完整读数
                # 已并入 PlanMap 视觉面板，画面文字不再压画面主体
                st = ["%s/%s alt=%.1f err=%.2f m" % (
                    ctrl.state["phase"], ctrl.tag or "-",
                    ctrl.state["alt"], math.hypot(p[0], p[1]))]
            else:
                st = ["%s  无标记" % ctrl.state["phase"]]
            streamer.push(overlay(img, pts, st))

        if not running and mission is not None:
            cmd = ctrl.take_cmd()
            if cmd in ("START", "RETURN") or args.auto:
                # START = 就地起飞→视觉降落（演示/自检）；
                # RETURN = 返航入槽（飞机已在外面飞，方案 2.③ 正式任务形态）
                return_mode = (cmd == "RETURN")
                args.auto = False
                running = True

                def job(outbound_return):
                    nonlocal running
                    try:
                        mission.run(outbound_return)
                    finally:
                        running = False

                threading.Thread(target=job, args=(return_mode,),
                                 daemon=True).start()
        time.sleep(0.05)


if __name__ == "__main__":
    main()
