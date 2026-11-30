#!/usr/bin/env python3
"""vision_service.py — AUV 视觉常驻服务 v3（systemd 托管，唯一摄像头拥有者）

变更记录：
  v3 2026-11-27 双路图传：
      - 主码流改为 YUV420（H264Encoder 硬编只接受 YUV420），OpenCV 侧每帧
        用 COLOR_YUV2BGR_I420 转 BGR 后再做检测/标注，检测行为不变。
      - 本进程独占摄像头（picamera2），同时输出两路 UDP 组播：
          路A：原始画面 H.264 硬编码 → 225.0.0.22:7008（一帧一报文，Annex B）
          路B：带识别标注画面 MJPEG  → 225.0.0.23:7009（一帧一报文，限帧 ~15fps）
      - 路A 用 picamera2 自带 H264Encoder（只占一路硬件编码会话），
        Annex-B 字节经 NALU 重帧（与 send_h264_udp.py 完全同构）后逐帧发送；
        路B 复用 /stream 已编码的标注 JPEG，采样限帧后直接逐帧发送。
      - 两路的 UDP 报文粒度与地面 srt_fdt / srt_server 协议栈完全兼容
        （该协议栈 codec 无关，只搬字节，故 H.264 与 MJPEG 都能透明穿过）。
      - 编码器启动失败做成非致命：仅路A 不可用，检测/路B/HTTP 继续。
      - 相机异常看门狗（自动释放重建）保留；重建时编码器随之重启。
  v2 2026-11-13 结构性加固：
      - 共享状态统一收进 STATE 字典：只做 STATE["k"]=v 原地更新，
        任何函数都不重新绑定容器变量 -> 从机制上杜绝 global 漏声明类 bug
      - 推流断连捕获扩展到 OSError 全族，防僵尸线程
      - /status 增加 stale 字段；除零防护复查
  v1 2026-11-13 双线程检测+MJPEG+模式切换 API（曾发生 3 次 global 漏声明事故）

模式（地面站经 HTTP 切换，毫秒级生效，无进程启停）：
  vision  : 640x360@50fps AprilTag 检测 + PnP 位姿（识别模式）
  observe : 检测关闭，纯采集显示（观测模式）

地面站接口：
  GET /stream                MJPEG 实时画面（带标注）
  GET /status                JSON 状态（模式/帧率/检测耗时/最新位姿/新鲜度）
  GET /mode?value=vision     切识别模式
  GET /mode?value=observe    切观测模式
  GET /health                存活探针

双路图传环境变量（可选，默认已与地面端匹配，一般无需改）：
  UAV_IFACE      推流出口网卡        默认 eth0
  UAV_A_GROUP    路A 组播地址        默认 225.0.0.22
  UAV_A_PORT     路A 端口            默认 7008
  UAV_B_GROUP    路B 组播地址        默认 225.0.0.23
  UAV_B_PORT     路B 端口            默认 7009
  UAV_A_BITRATE  路A H.264 码率 bps  默认 1500000
  UAV_B_FPS      路B 发送帧率        默认 15
"""
import os
import time
import json
import queue
import socket
import struct
import fcntl
import threading
import cv2
import numpy as np
from picamera2 import Picamera2
from picamera2.encoders import H264Encoder
from picamera2.outputs import Output
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# ---------------- 配置 ----------------
W, H = 640, 360
FPS_LOCK = (2000, 19500)          # 帧时长限制 us -> ~51fps (强制 libcamera 选 1536 裁剪模式)
SCALE_K = 640.0 / 2304.0          # 标定(2304 全 FOV) -> 640 等比 (cx/cy 用此)
# fx/fy 修正: 为满足 ~51fps, libcamera 选中 1536x864 模式, 它是全传感器(4608x2592)的
# 中心裁剪 (crop_limits 3072x1728, 即 2/3 FOV) -> 等效焦距放大 4608/3072=1.5 倍;
# 再叠加实测残差 (真值 2.41m / 原解算 1.696m = 1.421), 总系数 1.421。仅乘 fx/fy;
# cx/cy 不变 (中心裁剪后主点仍在画面中心, SCALE_K 已给出 ~320/180)。
FX_CORRECT = 1.421
PORT = 8000
STALE_S = 0.5                     # 检测结果超时(秒)判定

TAG_DICT = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11)
DETECTOR = cv2.aruco.ArucoDetector(TAG_DICT, cv2.aruco.DetectorParameters())
DETECTOR.getDetectorParameters().cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX

# PnP 参数
TAG_SIZE = 0.18925                # 打印标签黑框实测 (189.5+189.0)/2 mm
SQUARE_OBJP = np.array([[-TAG_SIZE/2,  TAG_SIZE/2, 0],
                        [ TAG_SIZE/2,  TAG_SIZE/2, 0],
                        [ TAG_SIZE/2, -TAG_SIZE/2, 0],
                        [-TAG_SIZE/2, -TAG_SIZE/2, 0]], dtype=np.float32)
K, DIST = None, None
try:
    fs = cv2.FileStorage(os.path.expanduser("~/vision/calib.yaml"), cv2.FILE_STORAGE_READ)
    _K = fs.getNode("K").mat()    # 2304x1296 标定
    DIST = fs.getNode("dist").mat()   # 归一化坐标畸变，同 FOV 模式通用
    fs.release()
    K = _K * SCALE_K
    K[0, 0] *= FX_CORRECT
    K[1, 1] *= FX_CORRECT
    K[2, 2] = 1.0
    print(f"[calib] K640 fx={K[0,0]:.1f} fy={K[1,1]:.1f} (FX_CORRECT={FX_CORRECT})", flush=True)
except Exception as e:
    print(f"[calib] 加载失败，仅检测不解算位姿: {e}", flush=True)


# ============================================================
# 双路图传：路A (H.264 原始) / 路B (MJPEG 标注)
# ============================================================
STREAM_IFACE   = os.environ.get("UAV_IFACE", "eth0")
STREAM_A_GROUP = os.environ.get("UAV_A_GROUP", "225.0.0.22")
STREAM_A_PORT  = int(os.environ.get("UAV_A_PORT", "7008"))
STREAM_B_GROUP = os.environ.get("UAV_B_GROUP", "225.0.0.23")
STREAM_B_PORT  = int(os.environ.get("UAV_B_PORT", "7009"))
STREAM_A_BITRATE = int(os.environ.get("UAV_A_BITRATE", "1500000"))
STREAM_B_FPS   = float(os.environ.get("UAV_B_FPS", "15"))
PKT_MAX = 65000

# 路A：H264Encoder 输出的 Annex-B 字节 -> 此队列 -> stream_a_worker 重帧发送
A_Q = queue.Queue()

# H.264 NALU type 常量 (Annex B 起始码后首字节 & 0x1F)
NAL_SLICE_NON_IDR = 1
NAL_SLICE_IDR     = 5
NAL_SEI           = 6
NAL_SPS           = 7
NAL_PPS           = 8

SIOCGIFADDR = 0x8915


def iface_ip(name):
    """取指定网卡的 IPv4（Linux fcntl，仅树莓派上运行）。"""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        packed = struct.pack("256s", name[:15].encode())
        return socket.inet_ntoa(fcntl.ioctl(s.fileno(), SIOCGIFADDR, packed)[20:24])
    finally:
        s.close()


def mcast_sock(local_ip):
    """绑定到指定网卡出口的 UDP 组播发送 socket。"""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1024 * 1024)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF,
                 socket.inet_aton(local_ip))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 1)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_LOOP, 0)
    return s


def collect_nalus(raw):
    """从 Annex B 码流切出所有完整 NALU（去起始码，NALU 本体含首字节 type）。
    返回 (完整NALU列表, 未消费尾部字节)。末尾那个 NALU 可能没收全，保留到下次拼接，
    否则会被截断丢弃（花屏/黑屏）。逻辑与 send_h264_udp.py 逐字一致。"""
    starts = []
    i = 0
    n = len(raw)
    while i + 2 < n:
        if raw[i] == 0x00 and raw[i + 1] == 0x00:
            if raw[i + 2] == 0x01:
                starts.append((i, i + 3))
                i += 3
                continue
            if i + 3 < n and raw[i + 2] == 0x00 and raw[i + 3] == 0x01:
                starts.append((i, i + 4))
                i += 4
                continue
        i += 1
    if not starts:
        return [], (raw[-65536:] if len(raw) > 65536 else raw)
    nalus = []
    for k in range(len(starts) - 1):
        s = starts[k][1]
        e = starts[k + 1][0]
        if e > s:
            nalus.append(raw[s:e])
    return nalus, raw[starts[-1][0]:]


def nal_type(nalu):
    return nalu[0] & 0x1F if nalu else 0


class StreamAOutput(Output):
    """picamera2 H264Encoder 的输出回调：把每段 Annex-B 字节塞进 A_Q。
    不同 picamera2 版本传入 frame 可能是 bytes / bytearray / memoryview，
    统一转 bytes，避免下游 buf += 拼接类型不兼容。"""
    def outputframe(self, frame, keyframe=None, timestamp=None,
                    packet=None, audio=None):
        if frame:
            A_Q.put(bytes(frame))


def _send_frame(sock, nalus, group, port):
    """把一组 NALU 拼成一帧 Annex-B（4 字节起始码 + NALU）作为一个 UDP 报文发送。"""
    frame_bytes = b"".join(b"\x00\x00\x00\x01" + n for n in nalus)
    if len(frame_bytes) >= PKT_MAX:
        return False
    try:
        sock.sendto(frame_bytes, (group, port))
        return True
    except OSError:
        return False


def stream_a_worker():
    """路A：消费 A_Q 的 H.264 字节 → NALU 重帧 → 一帧一报文发到组播。
    组帧规则与 send_h264_udp.py 完全一致：I 帧 = SPS+PPS+IDR，P 帧 = 单个 non-IDR。"""
    try:
        local_ip = iface_ip(STREAM_IFACE)
    except OSError:
        print(f"[streamA] 网卡 {STREAM_IFACE} 无 IPv4，路A 停止（检测/路B 不受影响）",
              flush=True)
        return
    sock = mcast_sock(local_ip)
    print(f"[streamA] 出口 {STREAM_IFACE}={local_ip} -> udp://{STREAM_A_GROUP}:{STREAM_A_PORT} "
          f"({W}x{H} H.264 {STREAM_A_BITRATE}bps)", flush=True)
    buf = b""
    sps_nalu = None
    pps_nalu = None
    cur_nalus = []
    sent = 0
    dropped = 0
    t0 = time.time()
    while True:
        try:
            buf += A_Q.get(timeout=1.0)
        except Exception:
            continue
        while True:                 # 把队列里已就绪的字节一次取空
            try:
                buf += A_Q.get_nowait()
            except Exception:
                break
        nalus, buf = collect_nalus(buf)
        for nalu in nalus:
            t = nal_type(nalu)
            if t == NAL_SPS:
                sps_nalu = nalu
                continue
            if t == NAL_PPS:
                pps_nalu = nalu
                continue
            if t == NAL_SEI:
                continue
            if t == NAL_SLICE_IDR:
                if cur_nalus:
                    if _send_frame(sock, cur_nalus, STREAM_A_GROUP, STREAM_A_PORT):
                        sent += 1
                    else:
                        dropped += 1
                cur_nalus = []
                if sps_nalu:
                    cur_nalus.append(sps_nalu)
                if pps_nalu:
                    cur_nalus.append(pps_nalu)
                cur_nalus.append(nalu)
            elif t == NAL_SLICE_NON_IDR:
                if cur_nalus:
                    if _send_frame(sock, cur_nalus, STREAM_A_GROUP, STREAM_A_PORT):
                        sent += 1
                    else:
                        dropped += 1
                cur_nalus = [nalu]
            else:
                if cur_nalus:
                    cur_nalus.append(nalu)
            if sent > 0 and sent % 100 == 0:
                dt = max(time.time() - t0, 0.001)
                print(f"[streamA] frames={sent} drop={dropped} fps={sent / dt:.1f}",
                      flush=True)


def stream_b_worker():
    """路B：复用 STATE["jpeg"]（已编码的标注画面），采样限帧后逐帧发到组播。
    一帧一报文，地面 ffplay -f mjpeg 直接解码显示。"""
    try:
        local_ip = iface_ip(STREAM_IFACE)
    except OSError:
        print(f"[streamB] 网卡 {STREAM_IFACE} 无 IPv4，路B 停止", flush=True)
        return
    sock = mcast_sock(local_ip)
    interval = 1.0 / STREAM_B_FPS if STREAM_B_FPS > 0 else 0
    print(f"[streamB] 出口 {STREAM_IFACE}={local_ip} -> udp://{STREAM_B_GROUP}:{STREAM_B_PORT} "
          f"(@{STREAM_B_FPS:.0f}fps)", flush=True)
    last_id = -1
    sent = 0
    t0 = time.time()
    while True:
        with LOCK_JPEG:
            data = STATE["jpeg"]
            cur_id = STATE["jpeg_id"]
        if data is not None and cur_id != last_id and len(data) < PKT_MAX:
            try:
                sock.sendto(data, (STREAM_B_GROUP, STREAM_B_PORT))
                last_id = cur_id
                sent += 1
                if sent % 100 == 0:
                    dt = max(time.time() - t0, 0.001)
                    print(f"[streamB] frames={sent} fps={sent / dt:.1f}", flush=True)
            except OSError:
                pass
        time.sleep(interval)
# ============================================================


def euler_from_rvec(rv):
    """rvec -> (yaw, pitch, roll) 度。yaw = 绕相机光轴(图像内)的旋转角。"""
    R, _ = cv2.Rodrigues(rv)
    yaw = float(np.degrees(np.arctan2(R[1, 0], R[0, 0])))
    pitch = float(np.degrees(np.arctan2(-R[2, 0], np.sqrt(R[2, 1] ** 2 + R[2, 2] ** 2))))
    roll = float(np.degrees(np.arctan2(R[2, 1], R[2, 2])))
    return yaw, pitch, roll


# ---------------- 共享状态（唯一机制：原地更新，禁止重新绑定容器） ----------------
STATE = {
    "mode": "vision",                 # vision | observe
    "gray": None,                     # 最新灰度帧（检测线程取走后置 None）
    "result": ([], 0.0),              # ([ (corners,id,(rvec,tvec)) ], 时间戳)
    "jpeg": None,                     # 最新 JPEG 字节
    "jpeg_id": 0,                     # JPEG 版本号, 每产一帧新图自增
    "fps": 0.0, "det_ms": 0.0, "det_hz": 0.0,
}
LOCK_MODE = threading.Lock()
LOCK_GRAY = threading.Lock()
LOCK_RES = threading.Lock()
LOCK_JPEG = threading.Lock()
LOCK_STATS = threading.Lock()


def get_mode():
    with LOCK_MODE:
        return STATE["mode"]


def set_mode(v):
    with LOCK_MODE:
        old = STATE["mode"]
        STATE["mode"] = v
    return old


def detect_worker():
    """检测线程：vision 模式逐帧检测+PnP；observe 模式弃帧让 CPU。"""
    first_log = False
    while True:
        if get_mode() != "vision":
            with LOCK_GRAY:
                STATE["gray"] = None
            time.sleep(0.005)
            continue
        with LOCK_GRAY:
            frame = STATE["gray"]
            STATE["gray"] = None
        if frame is None:
            time.sleep(0.001)
            continue
        try:
            t0 = time.perf_counter()
            corners, ids, _ = DETECTOR.detectMarkers(frame)
            dt = (time.perf_counter() - t0) * 1000
            result = []
            if ids is not None:
                for c, tid in zip(corners, ids.flatten().tolist()):
                    pose = None
                    meta = None
                    if K is not None:
                        okp, rv, tv = cv2.solvePnP(
                            SQUARE_OBJP, c, K, DIST, flags=cv2.SOLVEPNP_IPPE_SQUARE)
                        if okp:
                            pose = (rv, tv)
                            cc = c.reshape(4, 2)
                            edges = [np.linalg.norm(cc[i] - cc[(i + 1) % 4])
                                     for i in range(4)]
                            side = float(np.mean(edges))
                            yaw, pitch, roll = euler_from_rvec(rv)
                            meta = (side, yaw, pitch, roll)
                    result.append((c, tid, pose, meta))
                if not first_log:
                    z_info = ""
                    if result and result[0][2] is not None:
                        z_info = f"，z={result[0][2][1][2][0]:.3f}m"
                    print(f"[detect] 首次检出 ID {ids.flatten().tolist()}{z_info}"
                          f"，耗时 {dt:.1f}ms", flush=True)
                    first_log = True
        except Exception as e:
            print(f"[detect] 检测异常(继续): {e}", flush=True)
            time.sleep(0.01)
            continue
        # 注意：STATE["result"] 是原地更新（元组整体换新值），不重新绑定 STATE
        with LOCK_RES:
            STATE["result"] = (result, time.monotonic())
        with LOCK_STATS:
            STATE["det_ms"] = dt
            STATE["det_hz"] = 1000.0 / dt if dt > 0 else 0.0


def annotate(frame_bgr):
    with LOCK_RES:
        result, res_ts = STATE["result"]
    age = time.monotonic() - res_ts
    stale = (len(result) > 0) and (age > STALE_S)
    for corners, tid, pose, meta in result:
        pts = corners.reshape(-1, 2).astype(int)
        cv2.polylines(frame_bgr, [pts], True, (0, 255, 0), 2)
        cx, cy = pts.mean(axis=0).astype(int)
        cv2.putText(frame_bgr, f"ID {tid}", (cx - 30, cy - 14),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 0), 2)
        if pose is not None:
            rv, tv = pose
            x, y, z = tv[0][0], tv[1][0], tv[2][0]
            cv2.drawFrameAxes(frame_bgr, K, DIST, rv, tv, 0.08, 2)
            yaw_s = f" yaw{meta[1]:.0f}" if meta is not None else ""
            cv2.putText(frame_bgr, f"x{x:+.3f} y{y:+.3f} z{z:.2f}m{yaw_s}",
                        (cx - 60, cy + 20), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (0, 255, 255), 2)
    with LOCK_STATS:
        fps, dms, dhz = STATE["fps"], STATE["det_ms"], STATE["det_hz"]
    m = get_mode()
    if m == "observe":
        status, color = "MODE observe (det off)", (255, 160, 0)
    elif stale:
        status, color = f"STALE {age*1000:.0f}ms (detect stalled)", (0, 0, 255)
    elif result:
        status, color = f"DETECTED x{len(result)}", (0, 255, 0)
    else:
        status, color = "searching...", (0, 200, 255)
    cv2.putText(frame_bgr, f"{fps:.0f} fps | {status}",
                (10, 24), cv2.FONT_HERSHEY_SIMPLEX, 0.55, color, 2)
    return frame_bgr


def capture_loop():
    """采集主循环 + 看门狗（相机异常自动释放重建，杜绝静默冻结）。
    路A 硬件编码器随相机生命周期启停：相机起来后 start_recording，
    相机异常重建前 stop_recording。编码器启动失败不影响采集/检测。"""
    while True:
        picam2 = None
        encoder = None
        try:
            picam2 = Picamera2()
            # 主码流必须是 YUV420：picamera2 的 H264Encoder 只吃 YUV420 输入，
            # 配成 RGB888 会让 start_recording 直接抛异常（路A 起不来）。
            # OpenCV 侧在下面每帧用 COLOR_YUV2BGR_I420 转成 BGR 再检测/标注。
            cfg = picam2.create_video_configuration(
                main={"size": (W, H), "format": "YUV420"},
                controls={"FrameDurationLimits": FPS_LOCK})
            picam2.configure(cfg)
            picam2.start()
            # 路A：硬件 H.264 编码，Annex-B 输出喂给 A_Q（失败非致命）
            try:
                encoder = H264Encoder(bitrate=STREAM_A_BITRATE)
                picam2.start_recording(encoder, StreamAOutput())
                print(f"[streamA] H264 编码器已启动 {W}x{H} @ {STREAM_A_BITRATE}bps",
                      flush=True)
            except Exception as e:
                encoder = None
                print(f"[streamA] 编码器启动失败（路A 不可用，检测/路B 继续）: {e}",
                      flush=True)
        except Exception as e:
            print(f"[capture] 启动失败 5s 重试: {e}", flush=True)
            try:
                if picam2 is not None:
                    if encoder is not None:
                        picam2.stop_recording()
                    picam2.stop()
                    picam2.close()
            except Exception:
                pass
            time.sleep(5)
            continue

        n, t_stat = 0, time.perf_counter()
        try:
            while True:
                # YUV420(I420) 缓冲 -> BGR；Y 平面是全分辨率，灰度检测不受色度抽样影响
                yuv = picam2.capture_array()
                frame = cv2.cvtColor(np.ascontiguousarray(yuv),
                                     cv2.COLOR_YUV2BGR_I420)
                gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
                if get_mode() == "vision":
                    with LOCK_GRAY:
                        STATE["gray"] = gray
                out = annotate(frame)
                n += 1
                now = time.perf_counter()
                if now - t_stat >= 1.0:
                    with LOCK_STATS:
                        STATE["fps"] = n / (now - t_stat)
                    n, t_stat = 0, now
                ok, buf = cv2.imencode(".jpg", out, [cv2.IMWRITE_JPEG_QUALITY, 75])
                if ok:
                    with LOCK_JPEG:
                        STATE["jpeg"] = buf.tobytes()
                        STATE["jpeg_id"] += 1
        except Exception as e:
            print(f"[capture] 采集异常，重建相机: {e}", flush=True)
            try:
                if encoder is not None:
                    picam2.stop_recording()
            except Exception:
                pass
            try:
                picam2.stop()
                picam2.close()
            except Exception:
                pass
            time.sleep(1.0)


class StreamHandler(BaseHTTPRequestHandler):
    def _json(self, obj):
        body = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        try:
            if self.path.startswith("/mode"):
                v = self.path.split("value=")[-1].split("&")[0]
                if v in ("vision", "observe"):
                    old = set_mode(v)
                    print(f"[mode] {old} -> {v}", flush=True)
                    self._json({"ok": True, "mode": v, "previous": old})
                else:
                    self._json({"ok": False,
                                "error": "value must be vision|observe"})
            elif self.path == "/status":
                with LOCK_RES:
                    result, res_ts = STATE["result"]
                pose_out = None
                tid_out = None
                side_out = yaw_out = pitch_out = roll_out = None
                if result:
                    tid_out = result[0][1]
                    if result[0][2] is not None:
                        tv = result[0][2][1]
                        pose_out = {"x": round(float(tv[0][0]), 4),
                                    "y": round(float(tv[1][0]), 4),
                                    "z": round(float(tv[2][0]), 4)}
                    if result[0][3] is not None:
                        side_out, yaw_out, pitch_out, roll_out = result[0][3]
                        side_out = round(side_out, 2)
                        yaw_out = round(yaw_out, 2)
                        pitch_out = round(pitch_out, 2)
                        roll_out = round(roll_out, 2)
                with LOCK_STATS:
                    fps, dms, dhz = (STATE["fps"], STATE["det_ms"],
                                     STATE["det_hz"])
                age_ms = (time.monotonic() - res_ts) * 1000
                self._json({
                    "mode": get_mode(),
                    "fx": round(float(K[0, 0]), 1) if K is not None else None,
                    "fps": round(fps, 1), "det_ms": round(dms, 2),
                    "det_hz": round(dhz, 1),
                    "targets": len(result), "id": tid_out,
                    "pose": pose_out,
                    "side_px": side_out, "yaw": yaw_out,
                    "pitch": pitch_out, "roll": roll_out,
                    "pose_age_ms": round(age_ms),
                    "stale": bool(result) and age_ms > STALE_S * 1000,
                    "uptime_s": round(time.time() - T0),
                })
            elif self.path == "/health":
                body = b"ok"
                self.send_response(200)
                self.send_header("Content-Type", "text/plain")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            elif self.path == "/stream":
                self.send_response(200)
                self.send_header(
                    "Content-Type",
                    "multipart/x-mixed-replace; boundary=frame")
                self.end_headers()
                try:
                    last_id = -1
                    while True:
                        with LOCK_JPEG:
                            data = STATE["jpeg"]
                            cur_id = STATE["jpeg_id"]
                        if data is None or cur_id == last_id:
                            # 没有新帧: 让出 CPU, ~4ms 后再查 (低延迟, 不狂发重复帧)
                            time.sleep(0.004)
                            continue
                        last_id = cur_id
                        self.wfile.write(
                            b"--frame\r\nContent-Type: image/jpeg\r\n\r\n")
                        self.wfile.write(data)
                        self.wfile.write(b"\r\n")
                except OSError:
                    pass                      # 客户端断开（含 Broken/Reset/Aborted）
            elif self.path == "/":
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.end_headers()
                self.wfile.write(
                    b"<html><head><title>AUV Vision</title></head>"
                    b"<body style='margin:0;background:#111;text-align:center'>"
                    b"<img src='/stream' style='max-width:100%;max-height:100vh'>"
                    b"</body></html>")
            else:
                self.send_response(404)
                self.end_headers()
        except (BrokenPipeError, ConnectionResetError):
            pass                              # 客户端提前断开
        except Exception as e:
            print(f"[http] {self.path} 处理异常: {e}", flush=True)

    def log_message(self, *a):
        pass


T0 = time.time()
if __name__ == "__main__":
    threading.Thread(target=detect_worker, daemon=True).start()
    threading.Thread(target=capture_loop, daemon=True).start()
    threading.Thread(target=stream_a_worker, daemon=True).start()
    threading.Thread(target=stream_b_worker, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), StreamHandler)
    print(f"[vision_service] v3 ready on :{PORT} (mode={get_mode()})", flush=True)
    print(f"[vision_service] 路A udp://{STREAM_A_GROUP}:{STREAM_A_PORT} "
          f"| 路B udp://{STREAM_B_GROUP}:{STREAM_B_PORT} "
          f"(@{STREAM_B_FPS:.0f}fps) | iface={STREAM_IFACE}", flush=True)
    srv.serve_forever()
