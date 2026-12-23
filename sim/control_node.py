#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""视觉闭环控制节点（树莓派侧，屏幕在环 Gazebo 台架测试）

数据流：
    vision_service(HTTP :8000) --10Hz--> 本节点（取 x/z、y/z 视线偏角）
    本节点 --20Hz 机体系速度--> udp :14552 --mavlink-routerd--> SITL 飞控
    PlanMap <--TCP :8765 文本协议--> 本节点（PHASE / DONE 上报）

为什么只用 x/z、y/z（tan 角）而不用 PnP 的米制位置：
    台架里相机拍的是屏幕，PnP 的 z 是"到屏幕的距离"，不是飞行高度；
    只有视线偏角在"虚拟下视相机 → 屏幕 → 真实相机"的传递中保持不变。
    世界系水平偏差 = 高度 × M · [x/z, y/z]，M 是 2×2 传递矩阵（虚拟画幅
    到相机画幅的比例 + 相机安装转角），由 --calib 探针实测（vision_map.json）。
    没标定时退回默认 M（相机倒装 180° + 标准 CAM_TO_BODY 映射）。

用法：
    python3 control_node.py --dry-run          # 不连飞控，只打印观测
    python3 control_node.py --calib            # 探针标定 → 写 vision_map.json → 起服务
    python3 control_node.py                    # 起服务，等 START/RETURN/ABORT

指令：
    START   就地起飞（已在空中则跳过）→ 视觉对准 → 视觉引导降落
    RETURN  返航入槽（要求已在空中）：先切 RTL 走飞控标准返航，到机槽上空
            再接管 GUIDED，交视觉对准/下降入槽
    ABORT   中止（零速度悬停）
"""
import argparse
import json
import math
import os
import socket
import threading
import time
import urllib.request

import numpy as np
from pymavlink import mavutil

STATUS_URL = "http://127.0.0.1:8000/status"
CTRL_PORT = 8765
# 与 start_sim.sh 拓扑一致：mavlink-router 转发到 127.0.0.1:14560
# （2026-12-23 审查 S6：旧默认 14552 开箱连不上飞控）
MAV_CONN = os.environ.get("SIM_MAV_CONN", "udpin:0.0.0.0:14560")
MAV_SRC = 252
DEFAULT_MAP_FILE = os.path.expanduser("~/land/vision_map.json")

# ---------------- 控制参数 ----------------
# 台架（屏幕在环）的显示链路有 1~2 s 延迟（Gazebo 画面→屏幕→相机→检测），
# 增益必须比纯仿真保守一档，否则相位滞后导致振荡发散（2026-11-30 实测：
# KP 0.5 + 主降增益 1.5 时 err 从 0.4 m 飙到 30 m）。
CONFIRM_ALT = 5.0
KP = 0.25
VMAX = 1.0
VMAX_LOW = 0.6
DESCEND_FAST = 0.3
DESCEND_LOW = 0.2
DESCEND_LOW_ALT = 4.0
DESCEND_SLOW = 0.2
ALIGN_TOL = 0.15
HOLD_TIME = 1.5
LOST_HOVER = 1.0
LOST_REACQ = 3.0
REACQ_STEP = 1.0
LAND_ALT = 0.30
TERMINAL_ALT = 1.2
BLIND_LAND_ALT = 1.2
TERMINAL_VZ = 0.2
TERMINAL_VMAX = 0.4
TERMINAL_KP = 0.5
TERMINAL_KP_FINE = 0.9
TERMINAL_FINE_ERR = 0.1
CORRECT_TOL = 0.25
CORRECT_KP = 0.6
SETTLE_TIME = 0.6
REACQ_MAX = 2
LAND_ERR_MAX = 0.35
YAW_KP = 1.2
YAW_MAX = 0.6
YAW_TRACK_MAX = 0.4
YAW_TOL_DEG = 5.0           # 对中门限（约 0.09 rad）
RETURN_ALT = 15.0
RETURN_TOL = 2.0
RETURN_TIMEOUT = 150.0
TAG_HEADING_DEG = 180.0     # 仿真机槽 tag 的 +x 轴指向南（AGENTS.md 实测）
# 位置/速度目标掩码：只给位置（或速度），忽略加速度/力/机头角速度，
# 但**显式给机头角**——bit10 置 1（忽略 yaw）时 ArduCopter 会按行进方向
# 转头、bit10 置 0 且 yaw=0 时直接转去正北；两种都会让机头在飞行中转
# ~90°，下视相机随机体转，固定 M 的标定立刻失效（2026-11-30 实测闭环
# 变成正反馈、下降中越修越偏、落点 0.01 m → 1 m 以上）。
# 所以全程显式发送 hyaw（标定/任务开始时的机头角）把它钉住。
POS_HOLD_YAW_MASK = 0b101111111000
VEL_HOLD_YAW_MASK = 0b0000101111000111


def log(msg):
    print("[%s] %s" % (time.strftime("%H:%M:%S"), msg), flush=True)


def wrap180(deg):
    d = math.fmod(deg + 180.0, 360.0)
    if d < 0:
        d += 360.0
    return d - 180.0


def clamp(v, lim):
    return max(-lim, min(lim, v))


# ---------------- 视觉偏角 -> 机体系偏差 ----------------
class Mapping:
    """把相机视线偏角 (x/z, y/z) 映射成机体系水平偏差（米/米高度）。

    默认（无标定文件）：先按相机安装 roll 反向旋转（倒装 180°），
    再套标准 CAM_TO_BODY（机体前 = -相机 y，机体右 = 相机 x）。
    M = [[0,1],[-1,0]] @ Rz(-roll) 展开即下面构造。
    标定文件给出实测 M 与偏航比例/零点，优先使用。
    """

    def __init__(self, roll_deg=180.0, data=None):
        if data is not None:
            self.M = np.array(data["M"], dtype=float)
            self.yaw_scale = float(data.get("yaw_scale", 1.0))
            self.yaw_offset = float(data.get("yaw_offset_deg", 0.0))
            # 中心基准：飞机在机槽正上方时的视线偏角。
            # 相机安装不正/屏幕透视会让 pad 在画面里不居中，不减去这个
            # 基准，误差里就带一个恒定偏置（实测 2.5 m，飞机被带着飞走）。
            self.t0 = np.array(data.get("t0", [0.0, 0.0]), dtype=float)
            self.alt_ref = float(data.get("probe_alt", CONFIRM_ALT))
            # 标定时的机头航向（rad）。下视相机是机体系固定安装，航向一变
            # 同一世界位移在画面里的方向就跟着转，M 只在标定航向下有效。
            self.yaw_cal = float(data.get("yaw_cal", 0.0))
            self.has_yaw_cal = "yaw_cal" in data
            self.calibrated = True
        else:
            phi = math.radians(roll_deg)
            r = np.array([[math.cos(phi), math.sin(phi)],
                          [-math.sin(phi), math.cos(phi)]])
            c = np.array([[0.0, -1.0], [1.0, 0.0]])
            self.M = c @ r
            self.yaw_scale = 1.0
            # 机体系 yaw = 相机系 yaw + 90°（CAM_TO_BODY 约定），再减安装 roll
            self.yaw_offset = 90.0 - roll_deg
            self.t0 = np.zeros(2)
            self.alt_ref = CONFIRM_ALT
            self.calibrated = False

    def err(self, tx, ty, alt, yaw=None):
        # 返回"机槽相对飞行器"的世界系水平位移（东/北为正），与
        # vision_service 的 p 语义一致：vel = KP*err 直接朝机槽飞。
        #
        # 高度归一化：M 是在 probe_alt（默认 5 m）标定的，已包含"该高度下
        # tan 偏差 → 世界位移"的换算（≈ alt_ref × 693.6/380 ≈ 9.1）。误差
        # 必须按 alt/alt_ref 缩放——再乘裸 alt 会放大 5 倍（2026-11-30 实测
        # err 从 0.16 冲到 10 米、振荡发散）。
        v = self.M @ (self.t0 - np.array([tx, ty], dtype=float))
        v = v * (alt / self.alt_ref)
        # 航向补偿：相机随机体转，标定后机头转了 Δψ，同一世界位移在画面里
        # 的响应就转了 -Δψ，误差要按 +Δψ 转回世界系，否则航向一变闭环立刻
        # 变正反馈（2026-11-30 实测：LAND 后机头从 -123° 转到 -18°，落点从
        # 0.01 m 恶化到 1 m 以上，下降中越修越偏）。
        if yaw is not None and self.has_yaw_cal:
            d = float(yaw) - self.yaw_cal
            c, s = math.cos(d), math.sin(d)
            v = np.array([c * v[0] - s * v[1], s * v[0] + c * v[1]])
        return v

    def theta(self, yaw_deg):
        return wrap180(self.yaw_scale * float(yaw_deg) + self.yaw_offset)


def load_mapping(path, roll_deg):
    try:
        with open(path) as f:
            data = json.load(f)
        log("已加载标定 %s" % path)
        return Mapping(roll_deg, data)
    except Exception:
        log("无标定文件（%s），使用默认映射 roll=%.0f°" % (path, roll_deg))
        return Mapping(roll_deg)


def read_status(url, timeout=1.0):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return json.loads(r.read().decode())
    except Exception:
        return None


class Vis:
    """10 Hz 轮询 /status，缓存视线偏角；read() 时按当前高度折算成米"""

    def __init__(self, url, mapping):
        self.url = url
        self.mapping = mapping
        self.lock = threading.Lock()
        self.tx = self.ty = None
        self.yaw_deg = None
        self.range = None
        self.tag = None
        self.stamp = 0.0
        self.targets = 0
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        while True:
            st = read_status(self.url)
            with self.lock:
                self.targets = int(st.get("targets") or 0) if st else 0
                if st and self.targets > 0 and not st.get("stale"):
                    c = st.get("center")
                    fx = st.get("fx")
                    if c and fx:
                        # 优先用 tag 中心像素偏差：正方形 tag 的 PnP 姿态解
                        # 会在 90° 等价解之间翻转（实测 yaw 每次跳 ~90°、
                        # 位置 x 恒定 y 摆动），中心像素均值不受角点顺序影响。
                        # 检测分辨率 640x360（vision_service 的 W,H），主点是
                        # (320,180)——写成 240 会引入恒定的 y 偏置。
                        self.tx = (float(c["u"]) - 320.0) / float(fx)
                        self.ty = (float(c["v"]) - 180.0) / float(fx)
                        self.range = 1.0
                        tid = st.get("id")
                        self.tag = "big" if tid == 0 else (
                            "small" if tid == 1 else str(tid))
                        self.yaw_deg = None      # 台架不用机头对准
                        self.stamp = time.time()
                    elif st.get("pose"):
                        pose = st["pose"]
                        z = float(pose["z"])
                        if z > 1e-6:
                            self.tx = float(pose["x"]) / z
                            self.ty = float(pose["y"]) / z
                            self.range = z
                            self.yaw_deg = st.get("yaw")
                            tid = st.get("id")
                            self.tag = "big" if tid == 0 else (
                                "small" if tid == 1 else str(tid))
                            self.stamp = time.time()
            time.sleep(0.1)

    def read(self, alt, max_age=0.5, yaw=None):
        """返回 (机体系水平偏差(米), 斜距, 机头误差(度|None), tag)"""
        with self.lock:
            if self.tx is None or time.time() - self.stamp > max_age:
                return None, None, None, self.tag
            p = self.mapping.err(self.tx, self.ty, alt, yaw)
            yaw = self.mapping.theta(self.yaw_deg) \
                if self.yaw_deg is not None else None
            return p, self.range, yaw, self.tag

    def raw(self):
        with self.lock:
            return self.tx, self.ty, self.yaw_deg, self.stamp


# ---------------- 飞控封装（沿用 vision_service 的已验证实现）----------------
class Fc:
    def __init__(self, conn=MAV_CONN):
        self.mav = mavutil.mavlink_connection(conn, source_system=MAV_SRC)
        if not self.mav.wait_heartbeat(timeout=20):
            raise RuntimeError("未收到飞控心跳，检查 mavlink-router 是否把遥测转发到 udp:14552")
        self._alt = None
        self._alt_ts = 0.0
        self._ned = None
        self._ned_ts = 0.0
        self._yaw = None
        self._yaw_ts = 0.0
        self.hyaw = None        # 全程保持的机头角（rad），首次使用时锁存
        # 只订阅本节点真正用到的三种消息、按最低够用速率：
        # 原实现 request_data_stream(0, 20) 让上游转发量翻几倍，
        # 树莓派侧消费不及时直接在 socket 里堆成几十秒的积压。
        for mid, hz in ((mavutil.mavlink.MAVLINK_MSG_ID_ATTITUDE, 10),
                        (mavutil.mavlink.MAVLINK_MSG_ID_LOCAL_POSITION_NED, 5),
                        (mavutil.mavlink.MAVLINK_MSG_ID_GLOBAL_POSITION_INT, 5)):
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_SET_MESSAGE_INTERVAL, 0,
                mid, int(1e6 / hz), 0, 0, 0, 0, 0)
        threading.Thread(target=self._hb, daemon=True).start()

    def drain(self, max_n=600):
        """非阻塞排空 socket，只缓存本节点需要的最新值（防积压）。"""
        n = 0
        while n < max_n:
            try:
                m = self.mav.recv_match(blocking=False)
            except Exception:
                break
            if m is None:
                break
            n += 1
            t = m.get_type()
            now = time.time()
            if t == "GLOBAL_POSITION_INT":
                self._alt = m.relative_alt / 1000.0
                self._alt_ts = now
            elif t == "LOCAL_POSITION_NED":
                self._ned = (m.x, m.y, m.z)
                self._ned_ts = now
            elif t == "ATTITUDE":
                self._yaw = m.yaw
                self._yaw_ts = now
        return n

    def _yaw_arg(self):
        """位置/速度目标里显式携带的机头角；首次调用时锁存当前航向。"""
        if self.hyaw is None:
            y = self.att_yaw()
            self.hyaw = y if y is not None else 0.0
            log("锁存机头角 %.1f°（全程保持，防止相机随转动）"
                % math.degrees(self.hyaw))
        return self.hyaw

    def _hb(self):
        # 1 Hz 地面站心跳：让 mavlink-router/飞控知道有一个 GCS 在线
        while True:
            try:
                self.mav.mav.heartbeat_send(
                    mavutil.mavlink.MAV_TYPE_GCS,
                    mavutil.mavlink.MAV_AUTOPILOT_INVALID, 0, 0, 0)
            except Exception:
                pass
            time.sleep(1.0)

    def set_mode(self, name, retries=5):
        m = self.mav.mode_mapping()
        if name not in m:
            return False
        for _ in range(retries):
            self.mav.set_mode(m[name])
            for _ in range(20):
                hb = self.mav.recv_match(type="HEARTBEAT", blocking=True,
                                         timeout=0.5)
                if hb and hb.custom_mode == m[name]:
                    log("模式 -> %s" % name)
                    return True
            time.sleep(0.5)
        return False

    def statustext(self, text, sev=6):
        self.mav.mav.statustext_send(sev, text.encode()[:50])

    def alt(self, timeout=0.4):
        """取最新相对高度（米）。

        mavlink-routerd 会把全部遥测转发给本节点，读取速度跟不上时 socket 里会
        积压几十秒的消息（2026-11-30 实测：att_yaw 读到的是 90° 之前的
        航向、ned 读到的是几秒前的位置，标定与闭环全被带偏）。所以所有
        读取都走 drain()：每轮非阻塞地把积压读空并只保留最新一条。
        """
        self.drain()
        t0 = time.time()
        while self._alt is None or time.time() - self._alt_ts > 0.5:
            if time.time() - t0 >= timeout:
                break
            time.sleep(0.02)
            self.drain()
        return self._alt

    def ned(self, timeout=0.4):
        self.drain()
        t0 = time.time()
        while self._ned is None or time.time() - self._ned_ts > 0.5:
            if time.time() - t0 >= timeout:
                break
            time.sleep(0.02)
            self.drain()
        if self._ned is None:
            return None, None
        x, y, z = self._ned
        return np.array([x, y, z]), -z

    def att_yaw(self, timeout=0.6):
        """返回最新 ATTITUDE 的 yaw（弧度）。同样走 drain，见 alt()。"""
        self.drain()
        t0 = time.time()
        while self._yaw is None or time.time() - self._yaw_ts > 0.5:
            if time.time() - t0 >= timeout:
                break
            time.sleep(0.02)
            self.drain()
        return self._yaw

    def wait_ekf(self, timeout=180):
        need = 1 | 16 | 32
        t0 = time.time()
        while time.time() - t0 < timeout:
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_REQUEST_MESSAGE, 0,
                230, 0, 0, 0, 0, 0, 0)
            msg = self.mav.recv_match(type="EKF_STATUS_REPORT", blocking=True,
                                      timeout=2)
            if msg and (int(msg.flags) & need) == need:
                return True
            time.sleep(1.5)
        return False

    def arm(self, timeout=90):
        t0 = time.time()
        while time.time() - t0 < timeout:
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_COMPONENT_ARM_DISARM, 0,
                1, 0, 0, 0, 0, 0, 0)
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
        ok = False
        for _ in range(6):
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_NAV_TAKEOFF, 0, 0, 0, 0, 0, 0, 0, cmd_alt)
            t0 = time.time()
            ok = None
            while time.time() - t0 < 2.5:
                m = self.mav.recv_match(type="COMMAND_ACK", blocking=True,
                                        timeout=0.5)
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
        """机体系速度目标；yaw_rate 非 None 时使能偏航角速度通道。"""
        if yaw_rate is None:
            mask = VEL_HOLD_YAW_MASK
            yr = 0.0
            yaw = self._yaw_arg()
        else:
            mask = 0b0000011111000111
            yr = yaw_rate
            yaw = 0.0
        self.mav.mav.set_position_target_local_ned_send(
            0, self.mav.target_system, self.mav.target_component,
            mavutil.mavlink.MAV_FRAME_BODY_OFFSET_NED,
            mask, 0, 0, 0, vf, vr, vd, 0, 0, 0, yaw, yr)

    def vel_ned(self, vx, vy, vz, yaw_rate=None):
        """世界系（LOCAL_NED）速度目标：vx=北, vy=东, vz=下（正即下降）。

        本节点标定出的误差 M 用的是"世界系位移"（探针沿北/东飞），
        必须发世界系速度。发 BODY_OFFSET_NED 时误差方向会随机头旋转
        （2026-11-30 实测：机头约 127° 时机体系/世界系错位，err 从
        0.5 m 发散到 30 m、tag 出画）。
        """
        if yaw_rate is None:
            mask = VEL_HOLD_YAW_MASK
            yr = 0.0
            yaw = self._yaw_arg()
        else:
            mask = 0b0000011111000111
            yr = yaw_rate
            yaw = 0.0
        self.mav.mav.set_position_target_local_ned_send(
            0, self.mav.target_system, self.mav.target_component,
            mavutil.mavlink.MAV_FRAME_LOCAL_NED,
            mask, 0, 0, 0, vx, vy, vz, 0, 0, 0, yaw, yr)

    def hold(self, x, y, z, dur):
        t0 = time.time()
        yaw = self._yaw_arg()
        while time.time() - t0 < dur:
            self.mav.mav.set_position_target_local_ned_send(
                0, self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_FRAME_LOCAL_NED,
                POS_HOLD_YAW_MASK, x, y, z, 0, 0, 0, 0, 0, 0, yaw, 0)
            time.sleep(0.1)

    def armed(self, timeout=3.0):
        """True=已解锁，False=未解锁，None=超时内未读到飞控心跳。

        只认飞控心跳（sysid=1/comp=1）：总线上的 GCS 心跳 armed=0 会把
        已解锁误判成未解锁（2026-12-23 审查）。
        """
        t0 = time.time()
        while time.time() - t0 < timeout:
            m = self.mav.recv_match(type="HEARTBEAT", blocking=True,
                                    timeout=0.5)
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
        t0 = time.time()
        good_since = None
        while time.time() - t0 < timeout:
            self.mav.mav.set_position_target_local_ned_send(
                0, self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_FRAME_LOCAL_NED,
                POS_HOLD_YAW_MASK, x, y, z, 0, 0, 0, 0, 0, 0,
                self._yaw_arg(), 0)
            p, h = self.ned(0.2)
            if p is not None and h is not None:
                d = math.hypot(p[0] - x, p[1] - y)
                dz = abs(h + z)
                if d < tol_xy and dz < tol_z:
                    good_since = good_since or time.time()
                    if time.time() - good_since >= 1.0:
                        log("到位：水平 %.2f m / 高度差 %.2f m" % (d, dz))
                        return True
                else:
                    good_since = None
            time.sleep(0.1)
        return False


# ---------------- TCP 控制通道（Protocol 与 PlanMap VisionLink 一致）----------------
class Control:
    def __init__(self, port=CTRL_PORT):
        self.clients = []
        self.lock = threading.Lock()
        self.cmd = None
        self.tag = ""
        self.state = {"phase": "IDLE", "alt": 0.0, "err": 0.0, "range": 0.0}
        self.srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(("0.0.0.0", port))
        self.srv.listen(4)
        threading.Thread(target=self._accept, daemon=True).start()
        log("控制通道: tcp://0.0.0.0:%d  (START / RETURN / ABORT / STATUS)" % port)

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
                try:
                    c.close()
                except Exception:
                    pass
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
                self.broadcast("PHASE %s ALT %.2f ERR %.2f RANGE %.2f"
                               % (self.state["phase"], self.state["alt"],
                                  self.state["err"], self.state["range"]))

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
        tag_suffix = (" TAG %s" % self.tag) if self.tag else ""
        self.broadcast("PHASE %s ALT %.2f ERR %.2f RANGE %.2f%s" % (
            phase, self.state["alt"], self.state["err"],
            self.state["range"], tag_suffix))

    def take_cmd(self):
        c, self.cmd = self.cmd, None
        return c


# ---------------- 安全收尾（与 pi / sim vision_service 同构） ----------------
ABORT_RTL_ALT = 8.0


def safe_land(fc, ctrl, reason):
    """中止/异常时的分层安全收尾：高空 RTL、低空 LAND，失败必须显式告警。"""
    try:
        armed = fc.armed(1.0)
    except Exception:
        armed = None
    if armed is None:
        log("[safe] %s：读不到飞控心跳，无法确认解锁状态" % reason)
        try:
            ctrl.broadcast("SAFE %s：读不到飞控心跳，安全收尾失败" % reason)
        except Exception:
            pass
        return False
    if not armed:
        return True
    try:
        alt = fc.alt(0.5)
    except Exception:
        alt = None
    order = (["RTL", "LAND"]
             if (alt is None or alt > ABORT_RTL_ALT) else ["LAND", "RTL"])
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


# ---------------- 任务状态机（沿用 sim/vision_service.py 的已验证剖面）----------------
class Mission:
    def __init__(self, vis, ctrl, fc, no_yaw=False):
        self.vis = vis
        self.ctrl = ctrl
        self.fc = fc
        self.no_yaw = no_yaw
        self.abort = False
        self._abort_safe = False

    def phase(self, name):
        log("阶段 %s" % name)
        self.ctrl.set_phase(name)
        self.fc.statustext("VLS:%s" % name)

    def run(self, outbound_return=False):
        fc, vis, ctrl = self.fc, self.vis, self.ctrl
        self.abort = False
        self._abort_safe = False
        fc.hyaw = None          # 每轮任务重新锁存机头角（LAND 会转头）
        try:
            self.phase("INIT")
            # 视觉预检只在"已在空中"时做：飞机在地面时下视相机是贴地
            # 近景，tag 角点出画本来就看不清（起飞到确认高度后才有完整
            # 靶标）——地面 START 一律跳过，进 ALIGN 时再判。
            pre_alt = fc.alt(1.0)
            if pre_alt is not None and pre_alt > 1.0:
                p, _r, _y, _t = vis.read(CONFIRM_ALT, max_age=1.5,
                                        yaw=fc.att_yaw())
                if p is None:
                    return self.finish("未检测到标记：请检查视频链/相机")
            if outbound_return:
                if not fc.armed():
                    return self.finish("返航入槽需要飞机已在空中（当前未解锁）")
                # ---- 标准返航（2026-11-30）：RTL 返航 + 视觉末端 ----
                # 为什么不再用 GUIDED 位置目标自飞 home：RTL 是飞控标准返航
                #（RTL_ALT 爬升、巡航速度、home 上空悬停、失控保护全是同一套
                # 经过验证的逻辑），地面站不必在伴飞端重造一套返航剖面。
                # RTL 到家上空后会继续下降并自动 LAND，所以必须抢在落地前
                # 接管：水平到位即切 GUIDED，再交既有 ALIGN/DESCEND/LAND 段。
                self.phase("RETURN_RTL")
                if fc.set_mode("RTL"):
                    # 飞行中不等 EKF：wait_ekf 最长 180 s，会直接错过接管窗口；
                    # 切 GUIDED 失败时会明确报错并留在 RTL（飞控自主降落）。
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
                    if not fc.goto_local(0.0, 0.0, -RETURN_ALT,
                                         RETURN_TOL, 0.8, RETURN_TIMEOUT):
                        return self.finish("返航到位超时，已悬停")
                self.phase("RETURN")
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
                # 起飞后先回到槽心（home = EKF 原点 = 机槽中心）再做视觉：
                # 上一轮落点偏多少，这一轮就从哪里起飞——不先归位的话，
                # 一旦某轮落偏，下一轮在确认高度看不到 tag，ALIGN 超时后
                # 盲降，落点越偏越远（2026-11-30 实测第 4 轮 6.7 m 连锁失败）。
                if not fc.goto_local(0.0, 0.0, -CONFIRM_ALT, 0.5, 0.4, 30.0):
                    return self.finish("起飞后回槽心超时，已悬停")
                fc.hold(0.0, 0.0, -CONFIRM_ALT, 2.0)

            # ---- 对中确认 ----
            self.phase("ALIGN")
            t0 = time.time()
            hold = None
            alt = CONFIRM_ALT
            while time.time() - t0 < 40:
                if self.check_abort():
                    return self.finish("操作员中止")
                p, r, yaw_deg, tag = vis.read(alt, yaw=fc.att_yaw())
                a = fc.alt(0.2)
                if a is not None:
                    alt = a
                vz_cmd = -clamp((CONFIRM_ALT - alt) * 0.8, 0.5)
                if p is None:
                    fc.vel_ned(0, 0, vz_cmd)
                    time.sleep(0.1)
                    continue
                err = math.hypot(p[0], p[1])
                ctrl.set_phase("ALIGN", alt, err, r)
                yaw = None if (self.no_yaw or yaw_deg is None) \
                    else math.radians(yaw_deg)
                yr = None if yaw is None else clamp(YAW_KP * yaw, YAW_MAX)
                fc.vel_ned(clamp(KP * p[0], VMAX), clamp(KP * p[1], VMAX),
                           vz_cmd, yr)
                # 台架（--no-yaw）：对准只看位置。屏幕在环下视觉 yaw 读数
                # 受屏幕/相机安装旋转影响，把机头对准当门闸会让 ALIGN 卡死
                # 并持续旋转导致 tag 出画（2026-11-30 实测 41 s 超时、飞偏）。
                aligned = err < ALIGN_TOL and (
                    self.no_yaw
                    or (yaw is not None
                        and abs(math.degrees(yaw)) < YAW_TOL_DEG))
                if aligned:
                    hold = hold or time.time()
                    if time.time() - hold > HOLD_TIME:
                        log("对中完成 err=%.3f m yaw=%s tag=%s"
                            % (err, "—" if yaw is None
                               else "%.1f°" % math.degrees(yaw), tag))
                        break
                else:
                    hold = None
                time.sleep(0.08)

            # ---- 视觉引导下降 ----
            self.phase("DESCEND")
            t0 = time.time()
            lost_at = None
            last_p, last_p_t = None, 0.0
            lost_episodes = 0
            landed_err = None
            last_yaw = None
            alt = CONFIRM_ALT
            dbg_t = 0.0
            settle_t = None
            while time.time() - t0 < 90:
                if self.check_abort():
                    return self.finish("操作员中止")
                p, r, yaw_deg, tag = vis.read(alt, yaw=fc.att_yaw())
                a = fc.alt(0.2)
                if a is not None:
                    alt = a
                # 台架诊断（1 Hz）：视觉误差 vs 飞控真实位置，用来判断
                # "视觉报大偏差而飞机其实在槽心"这类标定/链路问题。
                now = time.time()
                if now - dbg_t >= 1.0:
                    dbg_t = now
                    tx, ty, _yy, _st = vis.raw()
                    nd, _h = fc.ned(0.1)
                    log("DBG alt=%.2f err=%s tan=(%s,%s) ned=%s" % (
                        alt,
                        "—" if p is None else "%.2f" % math.hypot(p[0], p[1]),
                        "—" if tx is None else "%.4f" % tx,
                        "—" if ty is None else "%.4f" % ty,
                        "None" if nd is None else "(%.2f,%.2f,%.2f)"
                        % (nd[0], nd[1], nd[2])))
                yaw = None if (self.no_yaw or yaw_deg is None) \
                    else math.radians(yaw_deg)
                if p is not None:
                    last_p, last_p_t = p, time.time()
                    last_yaw = yaw
                    lost_at = None
                    lost_episodes = 0

                if alt < LAND_ALT:
                    if last_p is not None:
                        landed_err = math.hypot(last_p[0], last_p[1])
                    # 切 LAND 前先刹车：末段还有 0.2~0.4 m/s 水平速度时直接交
                    # LAND，最后 0.3 m 的下降过程会继续漂 0.2~0.4 m（台架实测
                    # 视觉报 0.25 m、真实落点 0.53 m）。零速悬停 0.8 s 让速度
                    # 收掉再交飞控。
                    fc.vel_ned(0, 0, -TERMINAL_VZ)
                    time.sleep(0.8)
                    log("到达 %.2f m，切 LAND（tag=%s err=%s）"
                        % (alt, tag,
                           "—" if landed_err is None
                           else "%.3f m" % landed_err))
                    break

                if p is None:
                    lost_at = lost_at or time.time()
                    lost = time.time() - lost_at
                    if alt <= BLIND_LAND_ALT and last_p is not None \
                            and math.hypot(last_p[0], last_p[1]) < 0.4 \
                            and lost >= LOST_HOVER:
                        landed_err = math.hypot(last_p[0], last_p[1])
                        log("末端丢标，切 LAND 收尾 alt=%.2f err=%.2f"
                            % (alt, landed_err))
                        break
                    if last_p is not None and time.time() - last_p_t < 6 \
                            and TERMINAL_ALT < alt < 5.0:
                        ctrl.set_phase("DESCEND_BLIND", alt, 0.0, 0.0)
                        fc.vel_ned(0, 0, DESCEND_SLOW)
                    elif lost < LOST_HOVER:
                        ctrl.set_phase("HOVER")
                        fc.vel_ned(0, 0, 0)
                    elif lost < LOST_REACQ:
                        ctrl.set_phase("LOST")
                        fc.vel_ned(0, 0, -REACQ_STEP * 0.5)
                    else:
                        lost_episodes += 1
                        if lost_episodes >= REACQ_MAX:
                            fc.vel_ned(0, 0, 0)
                            return self.finish(
                                "视觉连续 %d 次丢失未恢复，已悬停等人工"
                                % lost_episodes)
                        ctrl.set_phase("REACQ", alt, 0.0, 0.0)
                        fc.hold(0, 0, -max(alt, 3.0), 1.5)
                        lost_at = None
                    time.sleep(0.1)
                    continue

                err = math.hypot(p[0], p[1])
                yr = None if yaw is None else clamp(YAW_KP * yaw, YAW_TRACK_MAX)
                # 步降+稳定（2026-11-30 台架实测）：注入链路有 ~0.5 s 视觉延迟，
                # 连续下降时水平偏差会随高度增加（err 0.16→0.47 m 一路涨），
                # 因为下降过程中视觉修正永远慢半拍。改成"偏差超限就停止下降、
                # 零速把偏差压回门限并稳定住再继续降"——每降一段先归零横速，
                # 迟滞破坏不了静止收敛，代价是总时长变长。
                if err > CORRECT_TOL:
                    settle_t = None
                elif settle_t is None:
                    settle_t = time.time()
                settled = settle_t is not None and \
                    time.time() - settle_t >= SETTLE_TIME
                if not settled:
                    ctrl.set_phase("CORRECT", alt, err, r)
                    fc.vel_ned(clamp(CORRECT_KP * p[0], VMAX),
                               clamp(CORRECT_KP * p[1], VMAX), 0, yr)
                elif alt <= TERMINAL_ALT:
                    ctrl.set_phase("TERMINAL", alt, err, r)
                    kp_t = TERMINAL_KP_FINE if err <= TERMINAL_FINE_ERR \
                        else TERMINAL_KP
                    fc.vel_ned(clamp(kp_t * p[0], TERMINAL_VMAX),
                               clamp(kp_t * p[1], TERMINAL_VMAX),
                               TERMINAL_VZ, yr)
                else:
                    low = alt <= DESCEND_LOW_ALT
                    vz = DESCEND_LOW if low else DESCEND_FAST
                    ctrl.set_phase("DESCEND", alt, err, r)
                    fc.vel_ned(clamp(CORRECT_KP * p[0], VMAX),
                               clamp(CORRECT_KP * p[1], VMAX), vz, yr)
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
            verdict = ""
            if landed_err is not None:
                verdict = " 入槽偏差 %.3f m %s" % (
                    landed_err, "OK" if landed_err < LAND_ERR_MAX else "偏大")
            if last_yaw is not None:
                verdict += " 航向偏差 %.1f° %s" % (
                    abs(math.degrees(last_yaw)),
                    "OK" if abs(math.degrees(last_yaw)) < YAW_TOL_DEG
                    else "偏大")
            self.finish("降落完成 alt=%.2f%s ned=%s" % (
                alt or 0, verdict,
                "None" if ned is None else np.round(ned, 2)))
        except Exception as e:
            ok = safe_land(self.fc, self.ctrl, "任务异常: %r" % e)
            suffix = "" if ok else "（安全收尾失败，需人工接管）"
            self.finish("异常: %r%s" % (e, suffix))

    def check_abort(self):
        if self.ctrl.take_cmd() == "ABORT":
            self.abort = True
        if self.abort and not self._abort_safe:
            self._abort_safe = True
            # 与真机一致：中止不能只停制导，必须交给飞控 RTL/LAND
            safe_land(self.fc, self.ctrl, "操作员中止")
        return self.abort

    def finish(self, text):
        log(text)
        self.ctrl.set_phase("DONE")
        self.ctrl.broadcast("DONE %s" % text)
        self.fc.statustext("VLS:DONE")


# ---------------- 标定探针 ----------------
def sample_vis(vis, alt, dur=2.0):
    """在 dur 秒内取视线偏角中位数（抗单帧检测抖动）"""
    xs, ys = [], []
    t0 = time.time()
    while time.time() - t0 < dur:
        tx, ty, _y, st = vis.raw()
        if tx is not None and time.time() - st < 0.5:
            xs.append(tx)
            ys.append(ty)
        time.sleep(0.05)
    if len(xs) < 3:
        return None
    return np.array([float(np.median(xs)), float(np.median(ys))])


def calibrate(fc, vis, alt=CONFIRM_ALT, step=1.5, no_yaw=False):
    """飞两个正交 1.5 m 探针，解出 2×2 传递矩阵 M 和偏航比例/零点。

    M 同时吸收：相机安装 roll、虚拟画幅→屏幕→相机画幅的比例、
    屏幕透视近似带来的轴向旋转。返回 data dict 或 None。
    """
    a = fc.alt(1.0)
    if a is None or a < 1.0:
        log("标定需要飞机在空中：起飞到 %.1f m" % alt)
        if not fc.set_mode("GUIDED"):
            return None
        if not fc.wait_ekf():
            return None
        if not fc.arm():
            return None
        if not fc.takeoff(alt):
            return None

    ned, _ = fc.ned(1.0)
    if ned is None:
        log("标定中止：读不到 LOCAL_POSITION_NED")
        return None
    fc.hyaw = None           # 锁存本轮标定的机头角，三个采样点全程保持
    # home = EKF 原点 = 机槽中心（方案第 6 节）。中心基准 t0 必须在
    # 机槽正上方采样——用"当前位置"采样会把飞机偏出去的位移也算进基准，
    # 闭环里表现为恒定偏置（实测 ERR 2.5 m、飞机被带着飞走）。
    x0, y0 = 0.0, 0.0
    if not fc.goto_local(0.0, 0.0, -alt, 1.0, 0.6, 45.0):
        log("回机槽中心超时，按当前高度继续")
    fc.hold(0.0, 0.0, -alt, 4.0)
    if vis.read(alt, max_age=1.5)[0] is None:
        log("标定中止：视觉无标记（相机是否对准屏幕？）")
        return None
    # 相机随机体转：三个采样点必须同航向，否则 M 会把机体转角当成世界系
    # 旋转（2026-11-30 实测两探针响应夹角 161°、M 畸变、闭环变正反馈）。
    yaw0 = fc.att_yaw()
    s0 = sample_vis(vis, alt)
    if s0 is None:
        log("标定中止：视觉采样不足")
        return None
    yaw0 = yaw0 if yaw0 is not None else fc.att_yaw()

    log("探针 1：+x（北） %.1f m" % step)
    if not fc.goto_local(x0 + step, y0, -alt, 0.5, 0.5, 40):
        log("探针 1 超时")
    # 注入/屏幕链路有 1~2 s 延迟：每段到位后多等 4 s 再采样，避免采到
    # 上一阶段的画面（2026-11-30 实测 2 s 时两探针响应相同、标定病态）
    fc.hold(x0 + step, y0, -alt, 4.0)
    yaw1 = fc.att_yaw()
    s1 = sample_vis(vis, alt)
    fc.goto_local(x0, y0, -alt, 0.5, 0.5, 40)
    fc.hold(x0, y0, -alt, 4.0)

    log("探针 2：+y（东） %.1f m" % step)
    if not fc.goto_local(x0, y0 + step, -alt, 0.5, 0.5, 40):
        log("探针 2 超时")
    fc.hold(x0, y0 + step, -alt, 4.0)
    yaw2 = fc.att_yaw()
    s2 = sample_vis(vis, alt)
    fc.goto_local(x0, y0, -alt, 0.5, 0.5, 40)
    fc.hold(x0, y0, -alt, 4.0)

    if s1 is None or s2 is None:
        log("标定中止：探针采样不足")
        return None
    if None not in (yaw0, yaw1, yaw2):
        d1 = abs(wrap180(math.degrees(yaw1 - yaw0)))
        d2 = abs(wrap180(math.degrees(yaw2 - yaw0)))
        log("探针航向变化 %.1f° / %.1f°" % (d1, d2))
        if d1 > 3.0 or d2 > 3.0:
            log("标定失败：探针期间机头转动超过 3°，M 无法代表固定安装")
            return None
    else:
        yaw0 = None
    dv1 = s1 - s0
    dv2 = s2 - s0
    A = np.array([[dv1[0], dv2[0]], [dv1[1], dv2[1]]])
    B = np.array([[step, 0.0], [0.0, step]])
    det = float(np.linalg.det(A))
    log("探针响应 dv1=%s dv2=%s det=%.3g" % (np.round(dv1, 4),
                                             np.round(dv2, 4), det))
    if abs(det) < 1e-6:
        log("标定失败：两个探针响应共线（det≈0），检查屏幕/相机")
        return None
    M = B @ np.linalg.inv(A)

    # ---- 偏航探针（--no-yaw 台架模式跳过：不做机头对准就不需要标）----
    yaw_scale, yaw_off = 1.0, 90.0 - 180.0
    if no_yaw:
        log("--no-yaw：跳过偏航探针与机头对准")
    else:
        yaw_meas0, yaw_true0 = None, fc.att_yaw()
        tx, ty, ym, st = vis.raw()
        if ym is not None and time.time() - st < 0.5:
            yaw_meas0 = float(ym)
        log("偏航探针：+0.4 rad/s × 2 s")
        t0 = time.time()
        while time.time() - t0 < 2.0:
            fc.body_vel(0, 0, 0, yaw_rate=0.4)
            time.sleep(0.08)
        fc.hold(x0, y0, -alt, 1.5)
        yaw_true1 = fc.att_yaw()
        tx, ty, ym, st = vis.raw()
        yaw_meas1 = float(ym) if ym is not None \
            and time.time() - st < 0.5 else None

        if None not in (yaw_meas0, yaw_meas1, yaw_true0, yaw_true1):
            dm = wrap180(yaw_meas1 - yaw_meas0)
            dt = wrap180(math.degrees(yaw_true1 - yaw_true0))
            if abs(dm) > 3.0:
                yaw_scale = dt / dm
                yaw_off = wrap180(TAG_HEADING_DEG - math.degrees(yaw_true1)
                                  - yaw_scale * yaw_meas1)
                log("偏航：测量 %.1f° 实际 %.1f° → scale=%.3f offset=%.1f°"
                    % (dm, dt, yaw_scale, yaw_off))
            else:
                log("偏航探针无效（视觉 yaw 不动 %.1f°），保留默认" % dm)
        else:
            log("偏航探针数据缺失，保留默认")

    data = {"M": M.tolist(), "t0": s0.tolist(),
            "yaw_scale": yaw_scale,
            "yaw_offset_deg": yaw_off, "probe_alt": alt, "step": step,
            "yaw_cal": yaw0 if yaw0 is not None else 0.0,
            "stamp": time.strftime("%Y-%m-%d %H:%M:%S")}
    log("M = [[%.3f, %.3f], [%.3f, %.3f]]"
        % (M[0][0], M[0][1], M[1][0], M[1][1]))
    sv = np.linalg.svd(M, compute_uv=False)
    ang = math.degrees(math.atan2(M[1][0], M[0][0]))
    log("M 奇异值 %s，主轴旋转 %.1f°" % (np.round(sv, 3), ang))
    return data


def save_map(path, data):
    with open(path, "w") as f:
        json.dump(data, f, indent=2)
    log("标定已保存: %s" % path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=CTRL_PORT)
    ap.add_argument("--status-url", default=STATUS_URL)
    ap.add_argument("--mav", default=MAV_CONN)
    ap.add_argument("--map-file", default=DEFAULT_MAP_FILE)
    ap.add_argument("--cam-roll", type=float, default=180.0,
                    help="相机安装 roll（度），仅在无标定文件时使用")
    ap.add_argument("--calib", action="store_true", help="先跑探针标定再起服务")
    ap.add_argument("--calib-alt", type=float, default=CONFIRM_ALT)
    ap.add_argument("--no-yaw", action="store_true",
                    help="台架调试：只做位置闭环，不做机头对准/偏航探针")
    ap.add_argument("--dry-run", action="store_true", help="不连飞控，只观测")
    args = ap.parse_args()

    log("=" * 56)
    log(" 视觉闭环控制节点（屏幕在环台架）")
    log(" 视觉源 %s" % args.status_url)
    log("=" * 56)

    mapping = load_mapping(args.map_file, args.cam_roll)
    vis = Vis(args.status_url, mapping)
    time.sleep(1.0)

    ctrl = Control(args.port)
    fc = None
    if not args.dry_run:
        try:
            fc = Fc(args.mav)
            log("飞控已连接（sysid=%s）" % fc.mav.target_system)
        except Exception as e:
            log("飞控连接失败（观测模式）: %r" % e)

    if args.calib and fc is not None:
        data = calibrate(fc, vis, args.calib_alt, no_yaw=args.no_yaw)
        if data is not None:
            save_map(args.map_file, data)
            mapping = Mapping(args.cam_roll, data)
            vis.mapping = mapping
            log("标定生效：请再跑一次不带 --calib 的实例或用本次会话继续")
        else:
            log("标定失败，继续用默认映射")

    mission = Mission(vis, ctrl, fc, no_yaw=args.no_yaw) if fc else None
    running = False
    last_print = 0.0

    while True:
        # 用码同步给面板
        tx, ty, ym, st = vis.raw()
        with vis.lock:
            ctrl.tag = vis.tag or ""
        if not running:
            alt = 0.0
            if fc is not None:
                a = fc.alt(0.05)
                if a is not None:
                    alt = a
            p, r, yaw, tag = vis.read(alt if alt > 0.2 else CONFIRM_ALT)
            err = math.hypot(p[0], p[1]) if p is not None else 0.0
            ctrl.set_phase("OBSERVE", alt, err, r)
            now = time.time()
            if args.dry_run and now - last_print > 1.0:
                last_print = now
                log("OBSERVE alt=%.2f targets=%d tag=%s tan=(%s, %s) "
                    "err=%.3f m yaw=%s"
                    % (alt, vis.targets, tag,
                       "—" if tx is None else "%.3f" % tx,
                       "—" if ty is None else "%.3f" % ty,
                       err, "—" if ym is None else "%.1f°" % ym))
            cmd = ctrl.take_cmd()
            if cmd in ("START", "RETURN") and mission is not None:
                return_mode = (cmd == "RETURN")
                running = True

                def job(outbound_return):
                    nonlocal running
                    try:
                        ctrl.take_cmd()   # 丢弃起飞前残留的重复指令
                        mission.run(outbound_return)
                    finally:
                        # 任务期间收到的 START 会积压在 ctrl.cmd 里（Mission
                        # 只在 check_abort 里消费非 ABORT 指令），不清掉会
                        # 紧接着连跑下一轮，批测轮次错位（2026-11-30 实测）。
                        ctrl.take_cmd()
                        running = False

                threading.Thread(target=job, args=(return_mode,),
                                 daemon=True).start()
            elif cmd in ("START", "RETURN"):
                ctrl.broadcast("DONE 飞控未连接，无法执行任务")
        time.sleep(0.3)


if __name__ == "__main__":
    main()
