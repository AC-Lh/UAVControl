#!/usr/bin/env python3
"""
视觉自主降落（机槽 AprilTag 方案 v1）

- 相机：机体正下方 nadir 相机 640x480@30Hz
- 标记：AprilTag 36h11（边长 1.2m）
- 解算：solvePnP 得标记在相机系的位置 -> 换算到机体 FRD -> 直接用机体速度控制
        （不依赖航向角、不需要标定矩阵）
- 剖面：爬升到 4m -> 悬停确认 -> -0.5m/s 主降 -> 1.2m 切 LAND
- 视觉丢失：1s 悬停等待；3s 未恢复爬升 1m 重捕
- 阶段通过 STATUSTEXT 前缀 "VLS:" 回传，供地面站显示

用法:
  python3 vision_land.py --probe     # 只悬停并打印检测结果（不下降）
  python3 vision_land.py             # 完整降落
"""
import math
import sys
import threading
import time

import cv2
import numpy as np
from gz.msgs10.image_pb2 import Image
from gz.transport13 import Node
from pymavlink import mavutil

WORLD = "iris_vision"
CAM_TOPIC = ("/world/%s/model/iris_with_gimbal/model/iris_with_standoffs"
             "/link/base_link/sensor/down_cam/image" % WORLD)
MAV_CONN = "udp:127.0.0.1:14560"

IMG_W, IMG_H = 640, 480
HFOV = 1.4
FX = (IMG_W / 2.0) / math.tan(HFOV / 2.0)
K = np.array([[FX, 0, IMG_W / 2.0], [0, FX, IMG_H / 2.0], [0, 0, 1]], np.float64)
DIST = np.zeros(5)
TAG_SIZE = 1.6                      # 标记黑框外边边长 (m)
DET_SCALE = 2.0                     # 检测前图像放大倍数（远处标记更易检出）
CAM_OFFSET_FRD = np.array([0.0, 0.0, 0.13])  # 相机相对机体中心（下视 0.13m）

# ---- 控制参数（方案文档 v1.1）----
CONFIRM_ALT = 5.0     # 悬停确认高度 (m)
KP = 0.5              # 位置误差 -> 速度 (1/s)
VMAX = 1.5            # 水平限速 (m/s)
DESCEND_FAST = 0.5    # 主降速度 (m/s)
DESCEND_SLOW = 0.2    # 末端速度 (m/s)
SLOW_ALT = 1.2        # 进入慢降/切 LAND 的高度 (m)
ALIGN_TOL = 0.15      # 对中容差 (m)
HOLD_TIME = 1.5       # 对中保持时间 (s)
LOST_HOVER = 1.0      # 丢失后悬停等待 (s)
LOST_REACQ = 3.0      # 丢失后爬升重捕触发 (s)
REACQ_STEP = 1.0      # 重捕爬升高度 (m)
LAND_ALT = 0.30       # 触地判定 (m)
TIMEOUT = 240

PROBE = "--probe" in sys.argv

# 相机 -> 机体(gz FLU):  相机 x=下(-z) y=+y z=+x
R_CAM_BODY = np.array([[0.0, 0.0, 1.0],
                       [0.0, 1.0, 0.0],
                       [-1.0, 0.0, 0.0]])

def log(msg):
    print("[%7.2f] %s" % (time.time() % 1000, msg), flush=True)


class Vision:
    """订阅下视相机，检测 tag36h11，输出标记在机体系下的位置 (FRD, m)"""

    def __init__(self):
        self.lock = threading.Lock()
        self.pos = None      # 机体系 (前, 右, 下) 的标记相对位置
        self.range = None    # 相机到标记的直线距离
        self.stamp = 0.0
        self.frames = 0
        self.hits = 0
        self.err = None
        self.last_img = None
        self.det = None
        self.dict = cv2.aruco.Dictionary_get(cv2.aruco.DICT_APRILTAG_36h11)
        self.params = cv2.aruco.DetectorParameters_create()
        self.params.cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX
        # SOLVEPNP_IPPE_SQUARE 要求角点顺序：左上、右上、右下、左下（标记坐标系 y 轴向上）
        self.obj = np.array([[-TAG_SIZE / 2, TAG_SIZE / 2, 0],
                             [TAG_SIZE / 2, TAG_SIZE / 2, 0],
                             [TAG_SIZE / 2, -TAG_SIZE / 2, 0],
                             [-TAG_SIZE / 2, -TAG_SIZE / 2, 0]], np.float32)
        node = Node()
        self.ok = node.subscribe(Image, CAM_TOPIC, self._on_image)
        if not self.ok:
            log("相机订阅失败: %s" % CAM_TOPIC)
        self.node = node

    def _on_image(self, msg):
        if msg.pixel_format_type != 3:
            return
        buf = np.frombuffer(msg.data, dtype=np.uint8)
        # 回调跑在 gz-transport 的 C++ 线程里，抛出 Python 异常会导致 terminate，
        # 因此整个处理过程必须兜住异常
        try:
            bgr = cv2.cvtColor(buf.reshape(msg.height, msg.width, 3),
                               cv2.COLOR_RGB2BGR)
            gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
            # 标记在 6m 处只有 ~75px，放大 2 倍再检测显著提高检出率
            gray2 = cv2.resize(gray, None, fx=DET_SCALE, fy=DET_SCALE,
                               interpolation=cv2.INTER_LINEAR)
            if self.det is not None:
                corners, ids, _ = self.det.detectMarkers(gray2)
            else:
                corners, ids, _ = cv2.aruco.detectMarkers(gray2, self.dict,
                                                          parameters=self.params)
            with self.lock:
                self.frames += 1
                self.last_img = bgr
                if ids is None or len(ids) == 0:
                    return
                pts = corners[0].reshape(4, 2) / DET_SCALE
                ok, rvec, tvec = cv2.solvePnP(
                    self.obj, pts.astype(np.float32),
                    K, DIST, flags=cv2.SOLVEPNP_IPPE_SQUARE)
                if not ok:
                    return
                t = tvec.ravel()
                # OpenCV 相机系 x右 y下 z前 -> 机体 FRD（前右下）
                self.pos = np.array([-t[1], t[0], t[2]]) + CAM_OFFSET_FRD
                self.range = float(np.linalg.norm(t))
                self.stamp = time.time()
                self.hits += 1
        except Exception as e:
            with self.lock:
                self.err = repr(e)
            return

    def read(self, max_age=0.6):
        with self.lock:
            if self.pos is None or time.time() - self.stamp > max_age:
                return None, None
            return self.pos.copy(), self.range


# ---------------- 飞控 ----------------
def set_mode(mav, name, retries=5):
    mapping = mav.mode_mapping()
    if name not in mapping:
        log("不支持模式 %s" % name)
        return False
    for _ in range(retries):
        mav.set_mode(mapping[name])
        for _ in range(20):
            hb = mav.recv_match(type="HEARTBEAT", blocking=True, timeout=0.5)
            if hb and hb.custom_mode == mapping[name]:
                log("模式 -> %s" % name)
                return True
        time.sleep(0.5)
    log("切换 %s 失败" % name)
    return False


def statustext(mav, text, sev=6):
    mav.mav.statustext_send(sev, text.encode()[:50])


def wait_ekf(mav, timeout=180):
    need = 1 | 16 | 32
    t0 = time.time()
    while time.time() - t0 < timeout:
        mav.mav.command_long_send(mav.target_system, mav.target_component,
                                  mavutil.mavlink.MAV_CMD_REQUEST_MESSAGE, 0,
                                  230, 0, 0, 0, 0, 0, 0)
        msg = mav.recv_match(type="EKF_STATUS_REPORT", blocking=True, timeout=2)
        if msg and (int(msg.flags) & need) == need:
            log("EKF 就绪 flags=0x%03x" % int(msg.flags))
            return True
        time.sleep(1.5)
    log("EKF 等待超时")
    return False


def arm(mav, timeout=90):
    t0 = time.time()
    n = 0
    while time.time() - t0 < timeout:
        n += 1
        mav.mav.command_long_send(mav.target_system, mav.target_component,
                                  mavutil.mavlink.MAV_CMD_COMPONENT_ARM_DISARM,
                                  0, 1, 0, 0, 0, 0, 0, 0)
        for _ in range(12):
            msg = mav.recv_match(type=["COMMAND_ACK", "HEARTBEAT"],
                                 blocking=True, timeout=0.5)
            if msg is None:
                continue
            if msg.get_type() == "COMMAND_ACK" and \
                    msg.command == mavutil.mavlink.MAV_CMD_COMPONENT_ARM_DISARM:
                if msg.result == mavutil.mavlink.MAV_RESULT_ACCEPTED:
                    log("解锁成功（第 %d 次）" % n)
                    return True
                break
            if msg.get_type() == "HEARTBEAT" and \
                    (msg.base_mode & mavutil.mavlink.MAV_MODE_FLAG_SAFETY_ARMED):
                log("已解锁")
                return True
        time.sleep(4)
    log("解锁超时")
    return False


def get_alt(mav, timeout=0.3):
    msg = mav.recv_match(type="GLOBAL_POSITION_INT", blocking=True, timeout=timeout)
    return msg.relative_alt / 1000.0 if msg else None


def get_ned(mav, timeout=0.3):
    msg = mav.recv_match(type="LOCAL_POSITION_NED", blocking=True, timeout=timeout)
    return (np.array([msg.x, msg.y, msg.z]), -msg.z) if msg else (None, None)


def send_body_vel(mav, vf, vr, vd):
    """机体系速度指令（MAV_FRAME_BODY_OFFSET_NED，仅速度生效）"""
    mav.mav.set_position_target_local_ned_send(
        0, mav.target_system, mav.target_component,
        mavutil.mavlink.MAV_FRAME_BODY_OFFSET_NED,
        0b0000111111000111,
        0, 0, 0, vf, vr, vd,
        0, 0, 0, 0, 0)


def hold_position(mav, x, y, z, dur):
    """LOCAL_NED 位置保持，用于压住起飞爬升惯性、锁定悬停高度"""
    t0 = time.time()
    while time.time() - t0 < dur:
        mav.mav.set_position_target_local_ned_send(
            0, mav.target_system, mav.target_component,
            mavutil.mavlink.MAV_FRAME_LOCAL_NED,
            0b110111111000,
            x, y, z, 0, 0, 0, 0, 0, 0, 0, 0)
        time.sleep(0.1)


def clamp(v, lim):
    return max(-lim, min(lim, v))


def takeoff_to(mav, alt, timeout=60):
    """GUIDED 起飞。注意：飞控用 current_loc.alt 比较，必须给足够大的起飞高度，
    到高度后由视觉伺服的速度指令接管"""
    cmd_alt = alt + 8.0
    pre = get_alt(mav, 1.0)
    if pre is not None and pre > 1.0:
        log("已在空中 %.2f m，跳过起飞" % pre)
        return True
    # 刚解锁时降落检测器尚未判定"已落地"，起飞会被拒，需要重试
    for attempt in range(6):
        mav.mav.command_long_send(mav.target_system, mav.target_component,
                                  mavutil.mavlink.MAV_CMD_NAV_TAKEOFF, 0,
                                  0, 0, 0, 0, 0, 0, cmd_alt)
        t0 = time.time()
        ok = None
        while time.time() - t0 < 2.5:
            m = mav.recv_match(type="COMMAND_ACK", blocking=True, timeout=0.5)
            if m and m.command == mavutil.mavlink.MAV_CMD_NAV_TAKEOFF:
                ok = (m.result == mavutil.mavlink.MAV_RESULT_ACCEPTED)
                log("起飞指令 ack=%d（目标 %.1f m，第 %d 次）"
                    % (m.result, cmd_alt, attempt + 1))
                break
        if ok:
            break
        time.sleep(1.0)
    else:
        return False

    t0 = time.time()
    cur = 0.0
    while time.time() - t0 < timeout:
        alt_now = get_alt(mav, 0.4)
        if alt_now is not None:
            cur = alt_now
            if cur > alt - 0.35:
                log("到达 %.2f m" % cur)
                return True
    log("起飞超时（当前 %.2f m）" % cur)
    return cur > 0.5


def climb_to(mav, alt, timeout=45):
    t0 = time.time()
    cur = 0.0
    while time.time() - t0 < timeout:
        cur = get_alt(mav, 0.3) or cur
        if abs(cur - alt) < 0.35:
            log("到达 %.2f m" % cur)
            return True
        send_body_vel(mav, 0, 0, -clamp((alt - cur) * 0.8, 0.6))
        time.sleep(0.1)
    log("爬升超时（当前 %.2f m）" % cur)
    return False


def main():
    log("=" * 56)
    log(" 视觉自主降落：AprilTag 36h11 + PnP")
    log(" 相机 %s" % CAM_TOPIC)
    log(" 飞控 %s" % MAV_CONN)
    log("=" * 56)

    vis = Vision()
    time.sleep(2)
    log("相机订阅=%s 已收 %d 帧" % (vis.ok, vis.frames))

    mav = mavutil.mavlink_connection(MAV_CONN)
    if not mav.wait_heartbeat(timeout=20):
        log("未收到心跳，检查 mavlink-router 是否把遥测转发到 udp:127.0.0.1:14560")
        return
    log("心跳 OK sysid=%d" % mav.target_system)
    mav.mav.request_data_stream_send(mav.target_system, mav.target_component, 0, 20, 1)

    if not set_mode(mav, "GUIDED"):
        return
    if not wait_ekf(mav):
        return
    if not arm(mav):
        return

    statustext(mav, "VLS:CLIMB")
    log("起飞到 %.1f m" % CONFIRM_ALT)
    if not takeoff_to(mav, CONFIRM_ALT):
        log("起飞失败，退出")
        return

    # 压住起飞爬升，锁定在确认高度
    ned, _ = get_ned(mav, 1.0)
    hx, hy = (ned[0], ned[1]) if ned is not None else (0.0, 0.0)
    log("锁定悬停高度 %.1f m" % CONFIRM_ALT)
    hold_position(mav, hx, hy, -CONFIRM_ALT, 2.0)

    if PROBE:
        log("探针模式：悬停 15s 记录检测")
        t0 = time.time()
        while time.time() - t0 < 15:
            p, r = vis.read()
            ned, alt = get_ned(mav, 0.2)
            log("frames=%d hits=%d pos=%s range=%s ned=%s alt=%s" % (
                vis.frames, vis.hits,
                "None" if p is None else np.round(p, 2),
                "None" if r is None else "%.2f" % r,
                "None" if ned is None else np.round(ned, 2),
                "None" if alt is None else "%.2f" % alt))
            send_body_vel(mav, 0, 0, 0)
            time.sleep(1.0)
        if vis.last_img is not None:
            img = vis.last_img.copy()
            gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
            cor, ids, _ = cv2.aruco.detectMarkers(gray, vis.dict, parameters=vis.params)
            if ids is not None:
                cv2.aruco.drawDetectedMarkers(img, cor, ids)
                print("角点像素:", np.round(cor[0].reshape(4, 2), 1).tolist(),
                      "id", ids.ravel().tolist())
            cv2.imwrite("/mnt/c/Users/余祥皓/AppData/Local/Temp/probe_view.jpg", img)
        set_mode(mav, "LAND")
        time.sleep(8)
        return

    # ---------- 阶段 1：对中确认 ----------
    statustext(mav, "VLS:ALIGN")
    log("阶段 ALIGN：对中")
    t_align = time.time()
    hold = None
    t_lost = None
    alt = CONFIRM_ALT
    while time.time() - t_align < 40:
        p, r = vis.read()
        a = get_alt(mav, 0.2)
        if a is not None:
            alt = a
        if p is None:
            send_body_vel(mav, 0, 0, -clamp((CONFIRM_ALT - alt) * 0.8, 0.5))
            t_lost = t_lost or time.time()
            log("目标丢失 %.1fs" % (time.time() - t_lost))
            if time.time() - t_lost > LOST_HOVER:
                statustext(mav, "VLS:LOST")
            time.sleep(0.1)
            continue
        t_lost = None
        vf = clamp(KP * p[0], VMAX)
        vr = clamp(KP * p[1], VMAX)
        vd = -clamp((CONFIRM_ALT - alt) * 0.8, 0.5)
        send_body_vel(mav, vf, vr, vd)
        err = math.hypot(p[0], p[1])
        log("ALIGN err=%.2fm  fwd=%+.2f right=%+.2f alt=%.2f range=%.2f"
            % (err, p[0], p[1], alt, r))
        if err < ALIGN_TOL:
            hold = hold or time.time()
            if time.time() - hold > HOLD_TIME:
                log("对中完成")
                break
        else:
            hold = None
        time.sleep(0.08)
    else:
        log("对中超时")

    # ---------- 阶段 2：视觉引导下降 ----------
    statustext(mav, "VLS:DESCEND")
    log("阶段 DESCEND")
    t0 = time.time()
    lost_at = None
    last_p = None
    last_p_t = 0.0
    alt = CONFIRM_ALT
    while time.time() - t0 < 90:
        p, r = vis.read()
        a = get_alt(mav, 0.2)
        if a is not None:
            alt = a
        if p is not None:
            last_p, last_p_t = p, time.time()
        if alt < SLOW_ALT:
            log("到达 %.2f m，切 LAND" % alt)
            break
        if p is None:
            if lost_at is None:
                lost_at = time.time()
                with vis.lock:
                    if vis.last_img is not None:
                        cv2.imwrite("/mnt/c/Users/余祥皓/AppData/Local/Temp/lost_%d.png"
                                    % int(time.time()), vis.last_img)
                        log("丢失时帧计数=%d 命中=%d err=%s"
                            % (vis.frames, vis.hits, vis.err))
            lost = time.time() - lost_at
            # 低空丢标记属于正常（超出视场），用最近一次位置继续慢降
            if last_p is not None and time.time() - last_p_t < 6.0 and alt < 5.0:
                send_body_vel(mav, 0, 0, DESCEND_SLOW)
                log("低空无标记 %.1fs，按记忆位置慢降 alt=%.2f" % (lost, alt))
            elif lost < LOST_HOVER:
                statustext(mav, "VLS:HOVER")
                send_body_vel(mav, 0, 0, 0)
                log("视觉丢失 %.1fs 悬停" % lost)
            elif lost < LOST_REACQ:
                statustext(mav, "VLS:LOST")
                send_body_vel(mav, 0, 0, -REACQ_STEP * 0.5)
                log("视觉丢失 %.1fs 爬升重捕" % lost)
            else:
                statustext(mav, "VLS:ABORT")
                log("视觉丢失超过 %.1fs，中止 -> 悬停" % LOST_REACQ)
                send_body_vel(mav, 0, 0, 0)
                time.sleep(3)
                return
            time.sleep(0.1)
            continue
            time.sleep(0.1)
            continue
        lost_at = None
        vf = clamp(KP * p[0] * 1.5, VMAX)
        vr = clamp(KP * p[1] * 1.5, VMAX)
        vd = DESCEND_FAST
        send_body_vel(mav, vf, vr, vd)
        log("DESC alt=%.2f err=%.2fm fwd=%+.2f right=%+.2f vz=%.1f rng=%.2f 帧%d/命中%d"
            % (alt, math.hypot(p[0], p[1]), p[0], p[1], vd, r,
               vis.frames, vis.hits))
        time.sleep(0.08)

    # ---------- 阶段 3：LAND ----------
    statustext(mav, "VLS:LAND")
    log("阶段 LAND")
    set_mode(mav, "LAND")
    t0 = time.time()
    while time.time() - t0 < 30:
        alt = get_alt(mav, 0.5)
        if alt is not None and alt < LAND_ALT:
            log("已触地 alt=%.2f" % alt)
            break
        time.sleep(0.5)
    statustext(mav, "VLS:DONE")
    ned, alt = get_ned(mav)
    log("结束 alt=%s ned=%s" % (alt, "None" if ned is None else np.round(ned, 2)))


if __name__ == "__main__":
    main()
