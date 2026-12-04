#!/usr/bin/env python3
"""vision_service.py — AUV 视觉常驻服务 v3（systemd 托管，唯一摄像头拥有者）

变更记录：
  v3.1 2026-12-03 资源档与健壮性（PERF-02/03/06、ARCH-03/04/05/06/07/08、QUAL-07）：
      - 路B 可按需暂停：地面 `/watch` 心跳（2s 窗口）+ `/stream` 在连才发；
        默认 `UAV_B_ON_DEMAND=0` 保持现状（第三方 RTSP 观众不会被误停）。
      - 动态检测档：无 tag 20Hz / 有 tag 30Hz；>75°C 降一档并 STATUSTEXT；
        末端（<5m 或 Mission 下降/着陆）禁止降档。
      - `/profile?value=task|observe|vision` 资源档端点（`/mode` 保持兼容）。
      - 发送线程外层 5s 重试（IP 变化/OSError 重建 socket，线程不退出）；
        H264 编码器 30s 重试，连续失败降级只发路B。
      - 8765/8000 可选 IP 白名单与 token；任务期 RC 接管检测并暂停视觉控制。
      - 日志行加 monotonic 时间戳；采集/端点共用 `process_frame()` 与路由字典。
      - 模块导入不再强依赖 picamera2/fcntl（开发机/单测可 import）。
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
  GET /mode?value=vision     切识别模式（兼容旧地面站）
  GET /mode?value=observe    切观测模式
  GET|POST /profile?value=task|observe|vision   资源档（task=vision）
  GET /watch                 观众心跳（选中 B 预设时周期上报；配合 UAV_B_ON_DEMAND）
  GET /health                存活探针
  TCP 8765                   视觉伴飞控制通道（START/RETURN/ABORT/STATUS
                             + PHASE/DONE/RC_TAKEOVER，协议与 sim/vision_service.py 一致）

双路图传环境变量（可选，默认已与地面端匹配，一般无需改）：
  UAV_IFACE      推流出口网卡        默认 eth0
  UAV_A_GROUP    路A 组播地址        默认 225.0.0.22
  UAV_A_PORT     路A 端口            默认 7008
  UAV_B_GROUP    路B 组播地址        默认 225.0.0.23
  UAV_B_PORT     路B 端口            默认 7009
  UAV_A_BITRATE  路A H.264 码率 bps  默认 1000000
  UAV_A_FPS      路A H.264 标称帧率  默认 25（只写 SPS timing，不改采集帧率）
  UAV_B_FPS      路B 发送帧率        默认 15（实际受 UAV_JPEG_FPS 上限约束）
  UAV_ENABLE_A   路A 总开关          默认 1（0 = 不启动编码器与发送线程）
  UAV_DETECT_HZ  固定检测档 Hz       未设=按 IDLE/TAG 动态切档（见下）
  UAV_JPEG_FPS   标注/JPEG 上限帧率  默认 15（只在路B 或 /stream 有人看时编码）
  UAV_JPEG_QUALITY 标注 JPEG 质量    默认 70（1–100，越低带宽越小）
  UAV_OBSERVE_JPEG_FPS observe 档上限 默认 5（观测模式无人看时不占满链路）
  UAV_TAG_SIZE        单码黑框边长 m       默认 0.18925（现有测试码）
  UAV_TAG_ID          单码白名单 ID       默认 -1=任意；建议现场固定，防锁错目标
  UAV_TAG_BIG_SIZE    大码边长 m          与 SMALL 同时给出才启用双尺度
  UAV_TAG_SMALL_SIZE  小码边长 m
  UAV_TAG_BIG_ID / UAV_TAG_SMALL_ID       默认 0 / 1
  UAV_TAG_SWITCH_ALT  双尺度切换高度 m     默认 5.0
  UAV_CAM_OFFSET_X/Y/Z 相机相对机体偏移 m  默认 0（台架标定后填）
  UAV_MAV_CONN        MAVLink 连接        默认 udp:127.0.0.1:14560
  UAV_TIME_PORT       精确延迟时钟服务端口  默认 8770（0=禁用）

资源档 / 健壮性环境变量（默认值保持现状，按需开启）：
  UAV_B_ON_DEMAND        路B 按需发送        默认 0（1=仅 /watch 2s 内或 /stream 在连时发）
  UAV_DETECT_HZ_IDLE     无 tag 检测档 Hz    默认 20（红线：不低于 20）
  UAV_DETECT_HZ_TAG      有 tag 检测档 Hz    默认 30
  UAV_DETECT_HZ          固定检测档 Hz       未设=按 IDLE/TAG 切档；设置=固定（兼容旧配置）
  UAV_THERMAL_LIMIT_C    过温降档阈值 °C     默认 75（回差 5°C，末端禁止降档）
  UAV_RESTART_GUARD      空中重启保护        默认 1（与 vision.service 的 armed 检查联动）
  UAV_ARMED_FILE         armed 标记文件      默认 /home/zf/uavcontrol/logs/armed
  UAV_RC_TAKEOVER        任务中 RC 接管检测   默认 1（0=关闭）
  UAV_CTRL_ALLOW         8765/8000 白名单   默认空=不限制（逗号分隔 IP/CIDR；回环始终允许）
  UAV_CTRL_TOKEN         8765/8000 共享 token 默认空=不鉴权（8765 首行 AUTH <token>）
  UAV_REQUIRE_AUTH       真机强制鉴权       默认 0；1 时无 ALLOW/TOKEN 则不启动 8765
  UAV_REPROJ_MAX         重投影 RMSE 上限 px 默认 0=关闭；建议台架后设 1.0
  UAV_TAG_CONFIRM        连续帧确认          默认 1=关闭；建议 3
  UAV_POSE_JUMP_M/DEG    单帧跳变门限        默认 0.3m / 20°
"""
import os
import time
import math
import json
import hmac
import ipaddress
import queue
import socket
import struct
import subprocess
import threading
import cv2
import numpy as np
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, parse_qs

# fcntl 仅 Linux 有：缺它时 iface_ip 抛 OSError（发送线程走重试），模块仍可导入（单测/开发机）
try:
    import fcntl
except ImportError:
    fcntl = None

# picamera2/libcamera 只在 Pi 上存在；缺失时检测/推流不可用，但模块可导入（单测/开发机）
try:
    from picamera2 import Picamera2
    from picamera2.encoders import H264Encoder
    from picamera2.outputs import Output
    from libcamera import controls
    HAVE_PICAMERA2 = True
except Exception:
    Picamera2 = H264Encoder = controls = None
    HAVE_PICAMERA2 = False

    class Output:                     # 占位基类：仅让 StreamAOutput 可定义
        def outputframe(self, *a, **k):
            pass

# 飞控接入是可选能力：缺 pymavlink 时检测/图传/8765 照常，任务指令回执失败
try:
    from pymavlink import mavutil
    HAVE_PYMAVLINK = True
except Exception:
    mavutil = None
    HAVE_PYMAVLINK = False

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
# M1：PlanMap 视觉伴飞控制通道（协议与 sim/vision_service.py 一致）
CTRL_PORT = int(os.environ.get("UAV_CTRL_PORT", "8765"))
CTRL_ENABLE = os.environ.get("UAV_ENABLE_CTRL", "1").strip().lower() \
    not in ("0", "false", "no", "off")
# 精确延迟测量的时钟同步服务（UDP，0=禁用）：地面站 PING/PONG 估时钟偏移
TIME_PORT = int(os.environ.get("UAV_TIME_PORT", "8770"))
STALE_S = 0.5                     # 检测结果超时(秒)判定


def log(msg):
    """日志统一带墙钟 + monotonic（ARCH-08）：地面按 m= 值对齐 Pi 内部事件顺序。"""
    print(f"[{time.strftime('%H:%M:%S')} m={time.monotonic():.3f}] {msg}",
          flush=True)
# ---- 对焦 (Camera Module 3 = IMX708, 支持自动对焦) ----
# UAV_FOCUS    手动固定对焦, 单位屈光度(1/米): 0=无穷远, 4≈25cm, 5≈20cm。
#              设置后禁用AF用固定焦点 —— 拍秒表/近物时不跑焦, 最稳。
# UAV_AF_RANGE 自动对焦范围: normal/macro/full, 默认 full(近到远都能合焦)
FOCUS_DIOPTRE = os.environ.get("UAV_FOCUS", "").strip()
AF_RANGE = os.environ.get("UAV_AF_RANGE", "full").strip().lower()

TAG_DICT = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_APRILTAG_36h11)
DETECTOR = cv2.aruco.ArucoDetector(TAG_DICT, cv2.aruco.DetectorParameters())
DETECTOR.getDetectorParameters().cornerRefinementMethod = cv2.aruco.CORNER_REFINE_SUBPIX

# PnP 参数：单码默认沿用现有 18.925cm 测试码；
# 配置了 UAV_TAG_BIG_SIZE + UAV_TAG_SMALL_SIZE 才启用双尺度（大码远距/小码近距）。
TAG_SIZE = float(os.environ.get("UAV_TAG_SIZE", "0.18925"))
# 单码模式的 ID 白名单：-1=任意（默认，兼容台架）；现场建议固定为目标码 ID
TAG_ID = int(os.environ.get("UAV_TAG_ID", "-1"))
TAG_BIG_ID = int(os.environ.get("UAV_TAG_BIG_ID", "0"))
TAG_SMALL_ID = int(os.environ.get("UAV_TAG_SMALL_ID", "1"))
_BIG_SIZE = os.environ.get("UAV_TAG_BIG_SIZE", "").strip()
_SMALL_SIZE = os.environ.get("UAV_TAG_SMALL_SIZE", "").strip()
DUAL_TAG = bool(_BIG_SIZE and _SMALL_SIZE)
TAG_SIZE_BIG = float(_BIG_SIZE) if _BIG_SIZE else TAG_SIZE
TAG_SIZE_SMALL = float(_SMALL_SIZE) if _SMALL_SIZE else TAG_SIZE
TAG_SWITCH_ALT = float(os.environ.get("UAV_TAG_SWITCH_ALT", "5.0"))

# 位姿质量门禁（S-1）：默认关闭，台架验证后逐项开启。
# REPROJ_MAX=0 关闭重投影门控；TAG_CONFIRM=1 关闭连续帧确认。
REPROJ_MAX = float(os.environ.get("UAV_REPROJ_MAX", "0"))
TAG_CONFIRM = max(1, int(os.environ.get("UAV_TAG_CONFIRM", "1")))
POSE_JUMP_M = float(os.environ.get("UAV_POSE_JUMP_M", "0.3"))
POSE_JUMP_DEG = float(os.environ.get("UAV_POSE_JUMP_DEG", "20.0"))

# 相机系 -> 机体 FRD（下视相机：图像"下"方向 = 机体后方，不是机体下方）。
# 真机安装若不同，改 UAV_CAM_TO_BODY_* 不在本轮范围，先在台架用打印码复核符号。
CAM_TO_BODY = np.array([[0.0, -1.0, 0.0],
                        [1.0, 0.0, 0.0],
                        [0.0, 0.0, 1.0]])
CAM_OFFSET_FRD = np.array([
    float(os.environ.get("UAV_CAM_OFFSET_X", "0.0")),
    float(os.environ.get("UAV_CAM_OFFSET_Y", "0.0")),
    float(os.environ.get("UAV_CAM_OFFSET_Z", "0.0"))])

_OBJ_CACHE = {}


def _objp(size):
    """按边长缓存 solvePnP 的物体点（单码/双尺度共用）。"""
    key = round(size, 6)
    if key not in _OBJ_CACHE:
        h = size / 2.0
        _OBJ_CACHE[key] = np.array(
            [[-h, h, 0], [h, h, 0], [h, -h, 0], [-h, -h, 0]], np.float32)
    return _OBJ_CACHE[key]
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
STREAM_A_BITRATE = int(os.environ.get("UAV_A_BITRATE", "1000000"))
STREAM_A_FPS   = float(os.environ.get("UAV_A_FPS", "25"))
STREAM_B_FPS   = float(os.environ.get("UAV_B_FPS", "15"))
# ---- CPU 降占用（2026-12-03）----
# 检测与标注/JPEG 都按需限频：地面控制拍 80–100ms，25Hz 已是 2 倍余量；
# 标注/JPEG 是给人看的，15fps 足够。无人看 /stream 且路B 关闭时完全跳过
# annotate + imencode（每帧约 7ms×50fps 的固定开销）。
# PERF-03：检测档按"最近是否有 tag"切档（无 tag IDLE / 有 tag TAG），
# 过温降一档；末端禁止降档。UAV_DETECT_HZ 若显式设置则固定该档（兼容旧配置/回滚）。
DETECT_HZ_FLOOR = 20.0            # 红线：检测不低于 20 Hz
DETECT_HZ_IDLE = float(os.environ.get("UAV_DETECT_HZ_IDLE", "20"))
DETECT_HZ_TAG = float(os.environ.get("UAV_DETECT_HZ_TAG", "30"))
_DETECT_HZ_FIXED = os.environ.get("UAV_DETECT_HZ", "").strip()
if _DETECT_HZ_FIXED:
    DETECT_HZ_IDLE = DETECT_HZ_TAG = float(_DETECT_HZ_FIXED)
JPEG_FPS  = float(os.environ.get("UAV_JPEG_FPS", "15"))
# 标注 JPEG 质量：q75→q70 在本分辨率约省 10–15% 带宽，标注文字仍可读。
JPEG_QUALITY = min(100, max(1, int(os.environ.get("UAV_JPEG_QUALITY", "70"))))
# observe 档检测关闭，标注帧只是"看个画面"：默认 5fps，避免待机时占满链路。
OBSERVE_JPEG_FPS = float(os.environ.get("UAV_OBSERVE_JPEG_FPS", "5"))
JPEG_MIN_DT   = 1.0 / JPEG_FPS if JPEG_FPS > 0 else 0.0
OBSERVE_JPEG_MIN_DT = (1.0 / OBSERVE_JPEG_FPS if OBSERVE_JPEG_FPS > 0
                       else JPEG_MIN_DT)
RAW_MIN_DT = 0.1              # /raw 编码上限 10fps
RAW_JPEG_QUALITY = 60         # /raw 画质（对机位/排障用）
# PERF-02：路B 按需发送。默认 0=保持现状（无人看也持续发），
# 1=仅"最近 2s 有 /watch"或"/stream 有客户端"时发（第三方 RTSP 观众不受 /watch 影响）。
B_ON_DEMAND = os.environ.get("UAV_B_ON_DEMAND", "0").strip().lower() \
    not in ("0", "false", "no", "off")
WATCH_GRACE_S = 2.0           # /watch 心跳有效期
# A 路关键帧间隔固定 0.3s：iperiod 由标称帧率反算（25fps → 8）。
A_IPERIOD = max(1, int(round(0.3 * STREAM_A_FPS))) if STREAM_A_FPS > 0 else 15
STREAM_B_ENABLE = STREAM_B_FPS > 0
CLIENT_GRACE_S = 2.0          # /stream /raw 断连后仍继续编码的宽限
# 路A 总开关：0 时编码器、A_Q、发送线程一律不启动（省一个硬件编码会话，
# 也避免发送线程缺失时 A_Q 无限堆积吃内存）。
STREAM_A_ENABLE = os.environ.get("UAV_ENABLE_A", "1").strip().lower() \
    not in ("0", "false", "no", "off")
# ARCH-05：编码器启动失败每 30s 重试，连续 N 次失败降级只发路B（相机重建后重置）
ENCODER_RETRY_S = 30.0
ENCODER_MAX_RETRY = 3
# ARCH-04：发送线程外层重试间隔（网卡/IP 变化时重建 socket）
SEND_RETRY_S = 5.0
PKT_MAX = 65000

# ---- 温度自适应（PERF-03）----
THERMAL_ZONE = "/sys/class/thermal/thermal_zone0/temp"
THERMAL_LIMIT_C = float(os.environ.get("UAV_THERMAL_LIMIT_C", "75"))
THERMAL_HYST_C = 5.0          # 回差：降到 limit-5 以下才恢复高档
THERMAL_CHECK_S = 2.0

# ---- 空中重启保护 / armed 标记（ARCH-03）----
RESTART_GUARD = os.environ.get("UAV_RESTART_GUARD", "1").strip().lower() \
    not in ("0", "false", "no", "off")
ARMED_FILE = os.environ.get("UAV_ARMED_FILE",
                            "/home/zf/uavcontrol/logs/armed")

# ---- 控制通道鉴权（ARCH-06）：空=不限制，空 token=不鉴权 ----
CTRL_TOKEN = os.environ.get("UAV_CTRL_TOKEN", "").strip()
# S-2：真机要求必须配置白名单或 token 才启动 8765 控制监听。
# 默认 0 保持现有部署行为；现场设 1 后若两者都空，Control 不启动。
REQUIRE_AUTH = os.environ.get("UAV_REQUIRE_AUTH", "0").strip().lower() \
    not in ("0", "false", "no", "off")


def _parse_allow(spec):
    """解析 UAV_CTRL_ALLOW（逗号分隔 IP/CIDR）为 ip_network 列表；非法项忽略。"""
    nets = []
    for item in spec.replace(";", ",").split(","):
        item = item.strip()
        if not item:
            continue
        try:
            nets.append(ipaddress.ip_network(item, strict=False))
        except ValueError:
            print(f"[ctrl] UAV_CTRL_ALLOW 忽略非法项: {item}", flush=True)
    return nets


CTRL_ALLOW = _parse_allow(os.environ.get("UAV_CTRL_ALLOW", ""))


def ctrl_allowed(ip):
    """8765/8000 来源地址是否在白名单内；回环始终允许，空名单=不限制。"""
    if not CTRL_ALLOW:
        return True
    try:
        addr = ipaddress.ip_address(ip)
    except ValueError:
        return False
    if addr.is_loopback:
        return True
    return any(addr in net for net in CTRL_ALLOW)


# ---- RC 接管检测（ARCH-07）----
RC_TAKEOVER_ON = os.environ.get("UAV_RC_TAKEOVER", "1").strip().lower() \
    not in ("0", "false", "no", "off")
RC_STICK_THR = 400            # 杆量偏转阈值（µs，相对任务开始时的基线）
RC_TAKEOVER_HOLD = 0.5        # 持续多久判定接管（s）


# 路A：H264Encoder 输出的 Annex-B 字节 -> 此队列 -> stream_a_worker 重帧发送
# 上限 300 帧（约 6s @51fps）：发送线程异常退出时丢最旧帧，绝不无限涨内存
#（2026-12-03：曾因线程退出导致 A_Q 按码率堆积，2–3h 后 OOM）
A_Q = queue.Queue(maxsize=300)

# H.264 NALU type 常量 (Annex B 起始码后首字节 & 0x1F)
NAL_SLICE_NON_IDR = 1
NAL_SLICE_IDR     = 5
NAL_SEI           = 6
NAL_SPS           = 7
NAL_PPS           = 8

SIOCGIFADDR = 0x8915


def iface_ip(name):
    """取指定网卡的 IPv4（Linux fcntl，仅树莓派上运行）。
    非 Linux / 无 fcntl 时抛 OSError，由发送线程外层 5s 重试（ARCH-04）。"""
    if fcntl is None:
        raise OSError("fcntl 不可用（非 Linux），无法取网卡地址")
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
            data = bytes(frame)
            try:
                A_Q.put_nowait(data)
            except queue.Full:
                # 消费端落后/已退出：丢最旧一帧再入队，避免无界堆积
                try:
                    A_Q.get_nowait()
                except queue.Empty:
                    pass
                try:
                    A_Q.put_nowait(data)
                except queue.Full:
                    pass


def _send_frame(sock, nalus, group, port):
    """把一组 NALU 拼成一帧 Annex-B（4 字节起始码 + NALU）作为一个 UDP 报文发送。

    单帧超 PKT_MAX 返回 False（丢该帧）；socket 层的 OSError 直接抛出，
    由发送线程外层重建 socket（ARCH-04：网卡/IP 变化后自动恢复）。"""
    frame_bytes = b"".join(b"\x00\x00\x00\x01" + n for n in nalus)
    if len(frame_bytes) >= PKT_MAX:
        return False
    sock.sendto(frame_bytes, (group, port))
    return True


def stream_a_worker():
    """路A 发送线程（ARCH-04）：外层 5s 重试，取 IP 失败或发送 OSError 时重建
    socket，线程不退出。内层逻辑见 _stream_a_loop。"""
    while True:
        try:
            _stream_a_loop()
        except Exception as e:
            print(f"[streamA] 发送异常，{SEND_RETRY_S:.0f}s 后重建 socket 重试: {e}",
                  flush=True)
        time.sleep(SEND_RETRY_S)


def _stream_a_loop():
    """路A：消费 A_Q 的 H.264 字节 → NALU 重帧 → 一帧一报文发到组播。
    组帧规则与 send_h264_udp.py 完全一致：I 帧 = SPS+PPS+IDR，P 帧 = 单个 non-IDR。"""
    try:
        local_ip = iface_ip(STREAM_IFACE)
    except OSError as e:
        raise RuntimeError(
            f"网卡 {STREAM_IFACE} 无 IPv4（{e}），路A 等待重试") from e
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


def _stamp_jpeg(data, ts_ns):
    """在 JPEG SOI 后插入 COM(FFFE) 段：PLMAP_TS=<monotonic_ns>。
    解码器（ffmpeg/ffplay）忽略 COM；地面站据此算采集→解码的真实延迟。"""
    if not data or data[:2] != b"\xff\xd8" or not ts_ns:
        return data
    payload = b"PLMAP_TS=%d" % int(ts_ns)
    seg = b"\xff\xfe" + struct.pack(">H", len(payload) + 2) + payload
    return data[:2] + seg + data[2:]


def watch_active(mono=None):
    """/watch 心跳是否在有效窗口内（PERF-02）。"""
    mono = time.monotonic() if mono is None else mono
    return mono - STATE["last_watch_client"] < WATCH_GRACE_S


def stream_b_needed(mono=None):
    """是否有 JPEG 消费者：路B 开启（按需模式下还需 /watch 有效）或 /stream 在连。"""
    mono = time.monotonic() if mono is None else mono
    if STREAM_B_ENABLE and (not B_ON_DEMAND or watch_active(mono)):
        return True
    return mono - STATE["last_stream_client"] < CLIENT_GRACE_S


def stream_b_worker():
    """路B 发送线程（ARCH-04）：外层 5s 重试；内层逻辑见 _stream_b_loop。
    PERF-02：UAV_B_ON_DEMAND=1 时只在"最近 2s 有 /watch"或"/stream 在连"时发送，
    默认 0 保持现状（第三方 RTSP 观众不依赖 /watch，不会被误停）。"""
    while True:
        try:
            _stream_b_loop()
        except Exception as e:
            print(f"[streamB] 发送异常，{SEND_RETRY_S:.0f}s 后重建 socket 重试: {e}",
                  flush=True)
        time.sleep(SEND_RETRY_S)


def _stream_b_loop():
    """路B：复用 STATE["jpeg"]（已编码的标注画面），采样限帧后逐帧发到组播。
    一帧一报文，地面 ffplay -f mjpeg 直接解码显示。"""
    try:
        local_ip = iface_ip(STREAM_IFACE)
    except OSError as e:
        raise RuntimeError(f"网卡 {STREAM_IFACE} 无 IPv4（{e}），路B 等待重试") from e
    sock = mcast_sock(local_ip)
    interval = 1.0 / STREAM_B_FPS if STREAM_B_FPS > 0 else 0
    print(f"[streamB] 出口 {STREAM_IFACE}={local_ip} -> udp://{STREAM_B_GROUP}:{STREAM_B_PORT} "
          f"(@{STREAM_B_FPS:.0f}fps on_demand={int(B_ON_DEMAND)})", flush=True)
    last_id = -1
    sent = 0
    t0 = time.time()
    gated = None
    while True:
        mono = time.monotonic()
        # 按需门控：没有观众时不发包（也不刷新 last_id，恢复后从最新帧继续）
        allowed = (not B_ON_DEMAND) or watch_active(mono) or \
            (mono - STATE["last_stream_client"] < CLIENT_GRACE_S)
        if allowed != gated:
            gated = allowed
            print(f"[streamB] 按需门控: {'恢复发送' if allowed else '暂停发送'}"
                  f"（/watch 观众{'在' if watch_active(mono) else '无'}）", flush=True)
        if not allowed:
            time.sleep(max(interval, 0.2))
            continue
        with LOCK_JPEG:
            data = STATE["jpeg"]
            cur_id = STATE["jpeg_id"]
            cap_ts = STATE["jpeg_cap_ts"]
            cap_ns = STATE["jpeg_cap_ns"]
        if data is not None and cur_id != last_id:
            pkt = _stamp_jpeg(data, cap_ns)
            if len(pkt) < PKT_MAX:
                sock.sendto(pkt, (STREAM_B_GROUP, STREAM_B_PORT))
                last_id = cur_id
                sent += 1
                if sent % 100 == 0:
                    dt = max(time.time() - t0, 0.001)
                    age_ms = (time.time() - cap_ts) * 1000 if cap_ts else 0.0
                    print(f"[streamB] frames={sent} fps={sent / dt:.1f} "
                          f"frame_age_pi={age_ms:.0f}ms", flush=True)
        time.sleep(interval)
# ============================================================


def euler_from_rvec(rv):
    """rvec -> (yaw, pitch, roll) 度。yaw = 绕相机光轴(图像内)的旋转角。"""
    R, _ = cv2.Rodrigues(rv)
    yaw = float(np.degrees(np.arctan2(R[1, 0], R[0, 0])))
    pitch = float(np.degrees(np.arctan2(-R[2, 0], np.sqrt(R[2, 1] ** 2 + R[2, 2] ** 2))))
    roll = float(np.degrees(np.arctan2(R[2, 1], R[2, 2])))
    return yaw, pitch, roll


def _angle_diff_deg(a, b):
    """两个角度（度）的最小差值，结果 0..180。"""
    d = (float(a) - float(b)) % 360.0
    return d if d <= 180.0 else 360.0 - d


def _reproj_rmse(objp, corners, rvec, tvec):
    """4 角点重投影 RMSE（像素）；K/DIST 未就绪时返回 0（不启用门控）。"""
    if K is None or DIST is None:
        return 0.0
    proj, _ = cv2.projectPoints(objp, rvec, tvec, K, DIST)
    a = corners.reshape(-1, 2).astype(np.float64)
    b = proj.reshape(-1, 2).astype(np.float64)
    return float(np.sqrt(np.mean(np.sum((a - b) ** 2, axis=1))))


def _pose_gate(tag_id, pos, theta, reproj, now):
    """S-1 位姿门禁：重投影 → 跳变 → 连续帧确认。

    返回 (accepted, reason)。默认 REPROJ_MAX=0 / TAG_CONFIRM=1 时
    只有跳变门禁生效（阈值 0.3m/20°，正常飞行不会误杀）。
    """
    if REPROJ_MAX > 0 and reproj > REPROJ_MAX:
        return False, "reproj"

    st = POSE_STATE.setdefault(int(tag_id), {
        "pos": None, "theta": None, "hits": 0, "last_ts": 0.0})
    if now - st["last_ts"] > 0.5:
        st["hits"] = 0
    if st["pos"] is not None:
        jump_m = float(np.linalg.norm(np.asarray(pos, dtype=float) - st["pos"]))
        jump_deg = _angle_diff_deg(theta, st["theta"])
        if jump_m > POSE_JUMP_M or jump_deg > POSE_JUMP_DEG:
            st["hits"] = 0
            return False, "jump"

    st["hits"] += 1
    st["last_ts"] = now
    if st["hits"] < TAG_CONFIRM:
        return False, "confirm"

    st["pos"] = np.array(pos, dtype=float)
    st["theta"] = float(theta)
    return True, "ok"


# ---------------- 共享状态（唯一机制：原地更新，禁止重新绑定容器） ----------------
STATE = {
    "mode": "vision",                 # vision | observe
    "gray": None,                     # 最新灰度帧（检测线程取走后置 None）
    "result": ([], 0.0),              # ([ (corners,id,(rvec,tvec)) ], 时间戳)
    "jpeg": None,                     # 最新 JPEG 字节（带标注）
    "jpeg_id": 0,                     # JPEG 版本号, 每产一帧新图自增
    "raw_jpeg": None,                 # 最新原始画面 JPEG（无标注，/raw 用）
    "raw_id": 0,                      # 原始 JPEG 版本号
    "jpeg_cap_ts": 0.0,               # 该 JPEG 对应帧从 capture_array 取出的墙钟时刻(测帧年龄用)
    "jpeg_cap_ns": 0,                 # 同帧的 monotonic_ns（精确延迟测量用）
    "jpeg_ts": 0.0,                   # 上次标注 JPEG 编码的 monotonic 时刻
    "raw_ts": 0.0,                    # 上次原始 JPEG 编码时刻
    "last_stream_client": 0.0,        # /stream 客户端最近一次活跃时刻
    "last_raw_client": 0.0,           # /raw 客户端最近一次活跃时刻
    "last_watch_client": 0.0,         # /watch 心跳最近一次时刻（PERF-02）
    "profile": "vision",              # 资源档 task|observe|vision（PERF-06）
    "temp_c": None,                   # SoC 温度 °C（PERF-03，None=读不到）
    "detect_hz_cur": 0.0,             # 当前生效的检测档 Hz（PERF-03）
    "cands": {},                      # {tag_id: (pos_body, range, theta_tag)}
    "cand_ts": 0.0,                   # 候选结果的 monotonic 时刻
    "alt": 0.0,                       # 飞控相对高度（Mission 更新，显示用）
    "fps": 0.0, "det_ms": 0.0, "det_hz": 0.0,
    "reproj_px": 0.0,                 # 最近一次被接受的 4 角点重投影 RMSE
    "gate_rejects": 0,                # 位姿门禁累计拒帧数（诊断用）
    "tag_used": "",                   # 最近控制选用的码：big/small
}
LOCK_MODE = threading.Lock()
LOCK_GRAY = threading.Lock()
LOCK_RES = threading.Lock()
LOCK_JPEG = threading.Lock()
LOCK_STATS = threading.Lock()
# S-1：位姿门禁状态（与 LOCK_RES 分开，避免检测线程和 /status 抢同一把锁）
LOCK_POSE = threading.Lock()
POSE_STATE = {}          # {tag_id: {pos, theta, hits, last_ts}}
CAND_META = {}           # {tag_id: {ts, reproj}}，供选码判断新鲜度

# 资源档 → 模式映射（PERF-06）：task=任务期（检测开），observe=待机，vision=识别
PROFILES = {"task": "vision", "vision": "vision", "observe": "observe"}

# 温度/末端锁定状态（原地更新，不加锁：只做布尔/浮点单值读写）
THERMAL_STATE = {"hot": False}

# 任务期 Fc 实例（供 STATUSTEXT 提示复用同一条链路；无任务时为 None）
FC_ACTIVE = [None]

# Mission 阶段（PERF-03 末端判定 / 8765 广播；Mission 内原地更新）
MISSION = {"running": False, "phase": "IDLE"}

# 末端阶段白名单：这些阶段禁止降检测档，也不降分辨率
TERMINAL_PHASES = ("DESCEND", "DESCEND_BLIND", "CORRECT", "TERMINAL", "LAND")

# RC 接管检测只在这些"本机在发速度目标"的阶段生效（RTL/起飞段由模式守卫处理）
RC_TAKEOVER_PHASES = ("ALIGN", "DESCEND", "DESCEND_BLIND", "CORRECT", "TERMINAL")


def get_mode():
    with LOCK_MODE:
        return STATE["mode"]


def set_mode(v):
    with LOCK_MODE:
        old = STATE["mode"]
        STATE["mode"] = v
        if v in ("vision", "observe"):
            STATE["profile"] = v
    return old


def set_profile(name):
    """切换资源档（PERF-06）：返回 (旧档, 新模式)；非法档返回 None。"""
    name = (name or "").strip().lower()
    if name not in PROFILES:
        return None
    with LOCK_MODE:
        old = STATE["profile"]
        STATE["profile"] = name
        old_mode = STATE["mode"]
        STATE["mode"] = PROFILES[name]
    return old, old_mode


def terminal_phase():
    """末端保护（PERF-03）：Mission 下降/着陆阶段，或 <5 m 高度带内。

    末端禁止降检测档/降分辨率。优先用 Mission 阶段；阶段不可用（非下降段）时
    按 `/status` 可读的 STATE["alt"] 判断（0 = 未拿到高度，不判末端）。
    任务收尾（phase=DONE）后 alt 属历史值，不再判末端。
    """
    phase = MISSION.get("phase")
    if phase in TERMINAL_PHASES:
        return True
    if phase == "DONE":
        return False
    alt = float(STATE.get("alt") or 0.0)
    return 0.0 < alt < 5.0


def has_tag_now(max_age=1.0):
    """最近是否检出 tag（决定用 TAG 档还是 IDLE 档）。"""
    with LOCK_RES:
        result, ts = STATE["result"]
    return bool(result) and (time.monotonic() - ts < max_age)


def detect_hz_now(has_tag=None):
    """当前检测档 Hz：有 tag→TAG 档，无 tag→IDLE 档；过温降一档（末端不降）。

    红线：结果不低于 DETECT_HZ_FLOOR（20 Hz）。
    """
    if has_tag is None:
        has_tag = has_tag_now()
    hz = DETECT_HZ_TAG if has_tag else DETECT_HZ_IDLE
    if THERMAL_STATE["hot"] and not terminal_phase():
        lower = [h for h in {DETECT_HZ_IDLE, DETECT_HZ_TAG} if h < hz]
        if lower:
            hz = max(lower)            # 降一档：取低于当前档的最高档
    return max(DETECT_HZ_FLOOR, hz)


def read_temp_c(zone=THERMAL_ZONE):
    """读 SoC 温度（毫摄氏度 → °C）；读不到返回 None。"""
    try:
        with open(zone, encoding="ascii") as f:
            return int(f.read().strip()) / 1000.0
    except Exception:
        return None


def notify_statustext(text, sev=6):
    """发 STATUSTEXT：有任务期 Fc 链路才发（无链路只记日志，避免多连接抢消息）。"""
    fc = FC_ACTIVE[0]
    if fc is None or not HAVE_PYMAVLINK:
        return False
    try:
        fc.statustext(text, sev)
        return True
    except Exception:
        return False


def thermal_worker():
    """温度自适应（PERF-03）：>75°C 降一档并 STATUSTEXT；回落 5°C 后恢复。"""
    while True:
        t = read_temp_c()
        with LOCK_STATS:
            STATE["temp_c"] = None if t is None else round(t, 1)
        if t is not None:
            hot = THERMAL_STATE["hot"]
            if not hot and t > THERMAL_LIMIT_C:
                THERMAL_STATE["hot"] = True
                lock = terminal_phase()
                log(f"[thermal] {t:.1f}°C > {THERMAL_LIMIT_C:.0f}°C，检测降一档"
                    f"{'（末端保护：暂不降档）' if lock else ''}")
                notify_statustext(
                    f"VLS:THERMAL {t:.0f}C detect downgrade"
                    + (" (terminal hold)" if lock else ""))
            elif hot and t < THERMAL_LIMIT_C - THERMAL_HYST_C:
                THERMAL_STATE["hot"] = False
                log(f"[thermal] {t:.1f}°C 已回落，检测档恢复")
                notify_statustext(f"VLS:THERMAL {t:.0f}C detect normal")
        time.sleep(THERMAL_CHECK_S)


# ---------------- armed 标记（ARCH-03 空中重启保护） ----------------
def mark_armed(active, reason=""):
    """写/清 armed 标记：Service 的 ExecStartPre 见到该文件拒绝自动启动。

    保守策略：任何异常只记日志，不影响任务（保护失效优于任务中断）。
    """
    if not RESTART_GUARD:
        return
    try:
        if active:
            d = os.path.dirname(ARMED_FILE)
            if d:
                os.makedirs(d, exist_ok=True)
            with open(ARMED_FILE, "w", encoding="utf-8") as f:
                f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {reason}\n")
            log(f"[armed] 写 armed 标记 {ARMED_FILE}（任务期禁止自动重启）")
        elif os.path.exists(ARMED_FILE):
            os.remove(ARMED_FILE)
            log(f"[armed] 清除 armed 标记 {ARMED_FILE}")
    except Exception as e:
        log(f"[armed] 标记操作失败（忽略）: {e}")


# ============================================================
# 视觉伴飞控制通道（TCP 8765，文本行协议）
# 与 sim/vision_service.py 的 Control 同协议，PlanMap 零改动即可连上。
# M2 起 START/RETURN 会真正启动 Mission（机上闭环），ABORT 切 LAND。
# ============================================================
class Control:
    def __init__(self, port=CTRL_PORT):
        self.clients = []
        self.lock = threading.Lock()
        self.port = port
        self.cmd = None
        self.tag = ""
        self.state = {"phase": "IDLE", "alt": 0.0, "err": 0.0, "range": 0.0}
        self.enabled = True
        self.srv = None
        if REQUIRE_AUTH and not CTRL_ALLOW and not CTRL_TOKEN:
            # 真机安全默认：要求鉴权但既没白名单也没 token，拒绝开放控制口；
            # 图传/HTTP/状态仍可用，现场按 README 配好后重启。
            self.enabled = False
            print("[control] 拒绝启动控制通道：UAV_REQUIRE_AUTH=1 但 "
                  "UAV_CTRL_ALLOW/UAV_CTRL_TOKEN 均为空", flush=True)
            return
        self.srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.srv.bind(("0.0.0.0", port))
        self.srv.listen(4)
        threading.Thread(target=self._accept, daemon=True).start()
        auth = "token" if CTRL_TOKEN else "off"
        allow = ",".join(str(n) for n in CTRL_ALLOW) if CTRL_ALLOW else "any"
        print(f"[control] 控制通道 tcp://0.0.0.0:{port} "
              f"(START / RETURN / ABORT / STATUS) auth={auth} allow={allow}",
              flush=True)

    def _accept(self):
        if not self.enabled or self.srv is None:
            return
        while True:
            try:
                c, addr = self.srv.accept()
            except Exception:
                return
            if not ctrl_allowed(addr[0]):
                print(f"[control] 拒绝连接 {addr}（不在 UAV_CTRL_ALLOW）", flush=True)
                try:
                    c.close()
                except Exception:
                    pass
                continue
            try:
                c.settimeout(30.0)  # 半包/僵死连接最多占 30s
            except Exception:
                pass
            with self.lock:
                self.clients.append(c)
            print(f"[control] PlanMap 已连接: {addr}", flush=True)
            threading.Thread(target=self._recv, args=(c,), daemon=True).start()

    def _recv(self, c):
        buf = b""
        authed = not CTRL_TOKEN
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
            if len(buf) > 4096:
                print(f"[control] 单行超长（{len(buf)}B），断开连接", flush=True)
                with self.lock:
                    if c in self.clients:
                        self.clients.remove(c)
                try:
                    c.close()
                except Exception:
                    pass
                return
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                raw = line.decode(errors="ignore").strip()
                cmd = raw.upper()
                if not cmd:
                    continue
                if not authed:
                    # ARCH-06：设了 UAV_CTRL_TOKEN 时首行必须是 AUTH <token>
                    # （PlanMap 未改时不设 token，行为与原来完全一致）
                    if cmd.startswith("AUTH "):
                        if hmac.compare_digest(raw[5:].strip(), CTRL_TOKEN):
                            authed = True
                            print("[control] AUTH 通过", flush=True)
                            continue
                    print("[control] 未鉴权，断开连接", flush=True)
                    try:
                        c.close()
                    except Exception:
                        pass
                    with self.lock:
                        if c in self.clients:
                            self.clients.remove(c)
                    return
                print(f"[control] 收到指令: {cmd}", flush=True)
                if cmd in ("START", "ABORT", "RETURN"):
                    self.cmd = cmd
                elif cmd == "STATUS":
                    self.broadcast_phase()

    def broadcast(self, text):
        data = (text + "\n").encode()
        with self.lock:
            for c in list(self.clients):
                try:
                    c.sendall(data)
                except Exception:
                    self.clients.remove(c)

    def broadcast_phase(self):
        tag_suffix = (" TAG %s" % self.tag) if self.tag else ""
        self.broadcast("PHASE %s ALT %.2f ERR %.2f RANGE %.2f%s" % (
            self.state["phase"], self.state["alt"], self.state["err"],
            self.state["range"], tag_suffix))

    def set_phase(self, phase, alt=None, err=None, rng=None):
        self.state["phase"] = phase
        if alt is not None:
            self.state["alt"] = alt
        if err is not None:
            self.state["err"] = err
        if rng is not None:
            self.state["range"] = rng
        self.broadcast_phase()

    def take_cmd(self):
        c, self.cmd = self.cmd, None
        return c


# ============================================================
# M2-M4：真机视觉入槽闭环（Fc + Mission，移植自 sim/vision_service.py）
# 与仿真保持同一套阶段、门限与控制量；差异只在相机/标签/标定。
# ============================================================
CONFIRM_ALT = 5.0
KP = 0.5
VMAX = 1.5
VMAX_LOW = 0.8
DESCEND_FAST = 0.4
DESCEND_LOW = 0.3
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
TERMINAL_VMAX = 0.5
TERMINAL_KP = 0.8
TERMINAL_KP_FINE = 1.8
TERMINAL_FINE_ERR = 0.1
CORRECT_TOL = 0.5
REACQ_MAX = 2
LAND_ERR_MAX = 0.35
YAW_KP = 1.2
YAW_MAX = 0.6
YAW_TRACK_MAX = 0.4
YAW_TOL = 0.09
RETURN_ALT = 15.0
RETURN_TOL = 2.0
RETURN_TIMEOUT = 150.0
MAV_CONN = os.environ.get("UAV_MAV_CONN", "udp:127.0.0.1:14560")

# MISSION / ABORT_EVT 在共享状态区定义（PERF-03/ARCH-07 需提前引用）
ABORT_EVT = threading.Event()


class Fc:
    """pymavlink 封装：模式/解锁/起飞/位置与速度目标（与仿真同构）。"""

    def __init__(self):
        if not HAVE_PYMAVLINK:
            raise RuntimeError("未安装 pymavlink（apt install python3-pymavlink）")
        self.mav = mavutil.mavlink_connection(MAV_CONN)
        if not self.mav.wait_heartbeat(timeout=20):
            raise RuntimeError(f"未收到飞控心跳（{MAV_CONN}）")
        self.mav.mav.request_data_stream_send(
            self.mav.target_system, self.mav.target_component, 0, 20, 1)

    # ---- 链路/模式看门狗（任务中每拍检查）----
    def heartbeat_age(self):
        """距最后一个飞控心跳的秒数；没收到过返回一个大值。"""
        hb = getattr(self.mav, "messages", {}).get("HEARTBEAT")
        if hb is None:
            return 999.0
        return max(0.0, time.time() - getattr(hb, "_timestamp", 0.0))

    def mode_num(self):
        hb = getattr(self.mav, "messages", {}).get("HEARTBEAT")
        return None if hb is None else int(hb.custom_mode)

    def mode_num_of(self, name):
        return (self.mav.mode_mapping() or {}).get(name)

    def mode_name(self):
        num = self.mode_num()
        for name, value in (self.mav.mode_mapping() or {}).items():
            if value == num:
                return name
        return "?" if num is None else str(num)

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
                    log(f"模式 -> {name}")
                    return True
            time.sleep(0.5)
        return False

    def statustext(self, text, sev=6):
        try:
            self.mav.mav.statustext_send(sev, text.encode()[:50])
        except Exception:
            pass

    def alt(self, timeout=0.4):
        m = self.mav.recv_match(type="GLOBAL_POSITION_INT", blocking=True,
                                timeout=timeout)
        return m.relative_alt / 1000.0 if m else None

    def ned(self, timeout=0.4):
        m = self.mav.recv_match(type="LOCAL_POSITION_NED", blocking=True,
                                timeout=timeout)
        return (np.array([m.x, m.y, m.z]), -m.z) if m else (None, None)

    def wait_ekf(self, timeout=180, stop_check=None):
        need = 1 | 16 | 32
        t0 = time.time()
        while time.time() - t0 < timeout:
            if stop_check is not None and stop_check():
                return False
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_REQUEST_MESSAGE, 0,
                230, 0, 0, 0, 0, 0, 0)
            msg = self.mav.recv_match(type="EKF_STATUS_REPORT",
                                      blocking=True, timeout=2)
            if msg and (int(msg.flags) & need) == need:
                return True
            time.sleep(1.5)
        return False

    def arm(self, timeout=90, stop_check=None):
        t0 = time.time()
        while time.time() - t0 < timeout:
            if stop_check is not None and stop_check():
                return False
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

    def takeoff(self, alt, timeout=60, stop_check=None):
        pre = self.alt(1.0)
        if pre is not None and pre > 1.0:
            log(f"已在空中 {pre:.2f} m")
            return True
        cmd_alt = alt + 8.0
        ok = False
        for _ in range(6):
            if stop_check is not None and stop_check():
                return False
            self.mav.mav.command_long_send(
                self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_CMD_NAV_TAKEOFF, 0, 0, 0, 0, 0, 0, 0,
                cmd_alt)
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
            if stop_check is not None and stop_check():
                return False
            a = self.alt(0.4)
            if a is not None:
                cur = a
                if cur > alt - 0.35:
                    return True
        return cur > 0.5

    def body_vel(self, vf, vr, vd, yaw_rate=None):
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
        t0 = time.time()
        while time.time() - t0 < timeout:
            m = self.mav.recv_match(type="HEARTBEAT", blocking=True,
                                    timeout=0.5)
            if m is not None:
                return bool(m.base_mode
                            & mavutil.mavlink.MAV_MODE_FLAG_SAFETY_ARMED)
        return False

    def rc_channels(self):
        """最近一帧 RC_CHANNELS 的 1–4 通道值（µs）；没收到/为 0 返回 None。"""
        m = getattr(self.mav, "messages", {}).get("RC_CHANNELS")
        if m is None:
            return None
        ch = tuple(int(v) for v in (m.chan1_raw, m.chan2_raw,
                                    m.chan3_raw, m.chan4_raw))
        return None if all(v == 0 for v in ch) else ch

    def wait_home(self, tol, timeout, stop_check=None):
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
                        log(f"RTL 到位：水平 {d:.2f} m / 高 {h:.2f} m")
                        return True
                else:
                    good_since = None
            time.sleep(0.2)
        return False

    def goto_local(self, x, y, z, tol_xy, tol_z, timeout, stop_check=None):
        t0 = time.time()
        good_since = None
        while time.time() - t0 < timeout:
            if stop_check is not None and stop_check():
                return False
            self.mav.mav.set_position_target_local_ned_send(
                0, self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_FRAME_LOCAL_NED,
                0b110111111000, x, y, z, 0, 0, 0, 0, 0, 0, 0, 0)
            p, h = self.ned(0.2)
            if p is not None and h is not None:
                d = math.hypot(p[0] - x, p[1] - y)
                dz = abs(h + z)
                if d < tol_xy and dz < tol_z:
                    good_since = good_since or time.time()
                    if time.time() - good_since >= 1.0:
                        log(f"到位：水平 {d:.2f} m / 高度差 {dz:.2f} m")
                        return True
                else:
                    good_since = None
            time.sleep(0.1)
        return False


def safe_land(fc, ctrl, reason):
    """安全收尾：已解锁先 LAND，失败回退 RTL；两者都失败必须显式告警。

    返回 True 表示已交给飞控自主降落（或本就未解锁），False 表示
    LAND/RTL 都失败、需要人工接管。调用方必须把 False 的后果写进
    DONE/STATUSTEXT，禁止静默悬停。
    """
    try:
        armed = fc.armed(1.0)
    except Exception as e:
        log(f"[safe] armed 查询失败: {e!r}")
        try:
            ctrl.broadcast(f"SAFE armed 查询失败：{e!r}")
        except Exception:
            pass
        return False

    if not armed:
        return True

    land_error = None
    try:
        if fc.set_mode("LAND"):
            log(f"[safe] {reason}：已切 LAND")
            try:
                ctrl.broadcast(f"SAFE {reason}：已切 LAND")
                fc.statustext("VLS:LAND")
            except Exception:
                pass
            return True
    except Exception as e:
        land_error = e

    rtl_error = None
    try:
        if fc.set_mode("RTL"):
            log(f"[safe] {reason}：LAND 失败，已切 RTL")
            try:
                ctrl.broadcast(f"SAFE {reason}：LAND 失败，已切 RTL")
                fc.statustext("VLS:RTL")
            except Exception:
                pass
            return True
    except Exception as e:
        rtl_error = e

    msg = (f"SAFE {reason}：LAND/RTL 均失败，需人工接管"
           f"（LAND={land_error!r} RTL={rtl_error!r}）")
    log(msg)
    try:
        ctrl.broadcast(msg)
        fc.statustext("VLS:SAFE FAIL")
    except Exception:
        pass
    return False


def clamp(v, lim):
    return max(-lim, min(lim, v))


class Mission:
    """视觉引导降落状态机（与 sim 同阶段/同门限）。"""

    def __init__(self, fc, ctrl):
        self.fc = fc
        self.ctrl = ctrl
        self.abort = False
        self.abort_reason = "操作员中止"
        self.rc_base = None
        self.rc_since = None

    def phase(self, name):
        log(f"阶段 {name}")
        MISSION["phase"] = name
        self.ctrl.tag = _USED_TAG[0]
        self.ctrl.set_phase(name)
        self.fc.statustext(f"VLS:{name}")

    def check_abort(self):
        # 中止即切 LAND（安全动作；与 PlanMap 文案一致），不再只停制导
        if ABORT_EVT.is_set():
            ABORT_EVT.clear()
            self.abort = True
            self.abort_reason = "操作员中止"
            log("操作员中止：切 LAND")
            if not safe_land(self.fc, self.ctrl, self.abort_reason):
                self.abort_reason = "操作员中止：LAND/RTL 均失败，需人工接管"
        elif self.check_rc_takeover():
            # ARCH-07：人工接管 → 暂停视觉控制（悬停），不再与飞控抢控制。
            # 只发零速度兜底，不切模式、不切 LAND（飞机保持 GUIDED 悬停等人工）。
            self.abort = True
            self.abort_reason = "检测到 RC 人工接管，已暂停视觉控制（悬停）"
            log(self.abort_reason)
            self.ctrl.set_phase("HOLD")
            self.ctrl.broadcast("RC_TAKEOVER 检测到人工接管，视觉控制已暂停")
            for _ in range(5):
                try:
                    self.fc.body_vel(0, 0, 0)
                except Exception:
                    break
                time.sleep(0.1)
            self.fc.statustext("VLS:RC TAKEOVER")
        return self.abort

    def check_rc_takeover(self):
        """RC 杆量相对任务开始时的基线偏转 >RC_STICK_THR 持续 0.5s → 接管。

        只在本机正在发速度目标的阶段检测（ALIGN/DESCEND/...），RTL 与起飞段
        交给 guard() 的模式/链路判断，避免文案与实际状态不符。
        """
        if not RC_TAKEOVER_ON:
            return False
        if MISSION.get("phase") not in RC_TAKEOVER_PHASES:
            return False
        rc = self.fc.rc_channels()
        if rc is None:
            return False
        if self.rc_base is None:
            self.rc_base = rc
            return False
        if not any(abs(a - b) > RC_STICK_THR
                   for a, b in zip(rc, self.rc_base)):
            self.rc_since = None
            return False
        now = time.monotonic()
        self.rc_since = self.rc_since or now
        return now - self.rc_since >= RC_TAKEOVER_HOLD

    def guard(self, expected):
        """任务中监视链路与模式：返回 None / 'link' / 'mode'。

        链路丢了就停发目标（飞控在 GUIDED 下会自行悬停）；
        模式被切走（人工接管/RTL）则立即停止制导，不再与飞控抢控制。
        """
        if self.fc.heartbeat_age() > 2.0:
            return "link"
        exp = self.fc.mode_num_of(expected)
        cur = self.fc.mode_num()
        if exp is not None and cur is not None and cur != exp:
            return "mode"
        return None

    def safe_abort(self, text):
        """异常收尾：已解锁则 LAND，失败回退 RTL；失败细节必须进入 DONE。"""
        ok = safe_land(self.fc, self.ctrl, text)
        if not ok:
            text = f"{text}（安全收尾失败，需人工接管）"
        return self.finish(text)

    def run(self, outbound_return=False):
        fc, ctrl = self.fc, self.ctrl
        self.abort = False
        self.abort_reason = "操作员中止"
        self.rc_base = fc.rc_channels()   # ARCH-07：以任务开始时的杆量为基线
        self.rc_since = None
        try:
            self.phase("INIT")
            if outbound_return:
                if not fc.armed():
                    return self.finish("返航入槽需要飞机已在空中（当前未解锁）")
                self.phase("RETURN_RTL")
                if fc.set_mode("RTL"):
                    if not fc.wait_home(RETURN_TOL, RETURN_TIMEOUT,
                                        self.check_abort):
                        if self.abort:
                            return self.finish(self.abort_reason)
                        return self.finish("RTL 返航超时（飞机仍在 RTL，将自主降落）")
                    if not fc.set_mode("GUIDED"):
                        return self.finish("RTL 到位后切 GUIDED 失败（飞机仍在 RTL）")
                else:
                    log("RTL 模式不可用，回退 GUIDED 位置目标返航")
                    if not fc.set_mode("GUIDED"):
                        return self.finish("模式切换失败")
                    if not fc.wait_ekf(stop_check=self.check_abort):
                        return self.finish("EKF 未就绪")
                    if not fc.goto_local(0.0, 0.0, -RETURN_ALT,
                                         RETURN_TOL, 0.8, RETURN_TIMEOUT,
                                         stop_check=self.check_abort):
                        return self.finish("返航到位超时，已悬停")
                self.phase("RETURN")
                if not fc.goto_local(0.0, 0.0, -CONFIRM_ALT,
                                     RETURN_TOL, 0.8, 60.0,
                                     stop_check=self.check_abort):
                    return self.finish("降高到确认高度超时，已悬停")
                fc.hold(0.0, 0.0, -CONFIRM_ALT, 2.0)
            else:
                if fc.armed():
                    return self.finish("视觉自检需要未解锁（当前已解锁）")
                if not fc.set_mode("GUIDED"):
                    return self.finish("模式切换失败")
                if not fc.wait_ekf(stop_check=self.check_abort):
                    return self.finish("EKF 未就绪")
                if not fc.arm(stop_check=self.check_abort):
                    return self.finish("解锁失败")
                if not fc.takeoff(CONFIRM_ALT, stop_check=self.check_abort):
                    return self.safe_abort("起飞失败，已切 LAND")
                ned, _ = fc.ned(1.0)
                hx, hy = (ned[0], ned[1]) if ned is not None else (0.0, 0.0)
                if not fc.goto_local(hx, hy, -CONFIRM_ALT, 1.0, 0.5, 45.0,
                                     stop_check=self.check_abort):
                    log("降高到确认高度超时，按当前高度继续")
                fc.hold(hx, hy, -CONFIRM_ALT, 2.0)

            # ---- 对中确认 ----
            self.phase("ALIGN")
            t0 = time.time()
            hold = None
            alt = CONFIRM_ALT
            while time.time() - t0 < 40:
                if self.check_abort():
                    return self.finish(self.abort_reason)
                g = self.guard("GUIDED")
                if g == "link":
                    return self.finish("MAVLink 链路丢失，已停止制导")
                if g == "mode":
                    return self.finish(
                        f"飞控模式被接管（{self.fc.mode_name()}），已停止制导")
                p, r, yaw = vision_read(0.6, alt)
                a = fc.alt(0.2)
                if a is not None:
                    alt = a
                    STATE["alt"] = alt
                vz_cmd = -clamp((CONFIRM_ALT - alt) * 0.8, 0.5)
                self.ctrl.tag = _USED_TAG[0]
                if p is None:
                    fc.body_vel(0, 0, vz_cmd)
                    time.sleep(0.1)
                    continue
                err = math.hypot(p[0], p[1])
                ctrl.set_phase("ALIGN", alt, err, r)
                yr = None if yaw is None else clamp(YAW_KP * yaw, YAW_MAX)
                fc.body_vel(clamp(KP * p[0], VMAX), clamp(KP * p[1], VMAX),
                            vz_cmd, yr)
                aligned = err < ALIGN_TOL and yaw is not None \
                    and abs(yaw) < YAW_TOL
                if aligned:
                    hold = hold or time.time()
                    if time.time() - hold > HOLD_TIME:
                        log(f"对中完成 err={err:.3f} m yaw={yaw:.3f} rad "
                            f"tag={_USED_TAG[0] or '-'}")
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
            while time.time() - t0 < 90:
                if self.check_abort():
                    return self.finish(self.abort_reason)
                g = self.guard("GUIDED")
                if g == "link":
                    return self.finish("MAVLink 链路丢失，已停止制导")
                if g == "mode":
                    return self.finish(
                        f"飞控模式被接管（{self.fc.mode_name()}），已停止制导")
                p, r, yaw = vision_read(0.6, alt)
                a = fc.alt(0.2)
                if a is not None:
                    alt = a
                    STATE["alt"] = alt
                self.ctrl.tag = _USED_TAG[0]
                if p is not None:
                    last_p, last_p_t = p, time.time()
                    last_yaw = yaw
                    lost_at = None
                    lost_episodes = 0

                if alt < LAND_ALT:
                    if last_p is not None:
                        landed_err = math.hypot(last_p[0], last_p[1])
                    log(f"到达 {alt:.2f} m，切 LAND（tag={_USED_TAG[0] or '-'} "
                        f"err={'—' if landed_err is None else '%.3f m' % landed_err}）")
                    break

                if p is None:
                    lost_at = lost_at or time.time()
                    lost = time.time() - lost_at
                    if alt <= BLIND_LAND_ALT and last_p is not None \
                            and math.hypot(last_p[0], last_p[1]) < 0.4 \
                            and lost >= LOST_HOVER:
                        landed_err = math.hypot(last_p[0], last_p[1])
                        log(f"末端丢标，切 LAND 收尾 alt={alt:.2f} "
                            f"err={landed_err:.2f}")
                        break
                    if last_p is not None and time.time() - last_p_t < 6 \
                            and TERMINAL_ALT < alt < 5.0:
                        ctrl.set_phase("DESCEND_BLIND", alt, 0.0, 0.0)
                        fc.body_vel(0, 0, DESCEND_SLOW)
                    elif lost < LOST_HOVER:
                        ctrl.set_phase("HOVER")
                        fc.body_vel(0, 0, 0)
                    elif lost < LOST_REACQ:
                        ctrl.set_phase("LOST")
                        fc.body_vel(0, 0, -REACQ_STEP * 0.5)
                    else:
                        lost_episodes += 1
                        if lost_episodes >= REACQ_MAX:
                            fc.body_vel(0, 0, 0)
                            return self.finish(
                                f"视觉连续 {lost_episodes} 次丢失未恢复，已悬停等人工")
                        ctrl.set_phase("REACQ", alt, 0.0, 0.0)
                        fc.hold(0, 0, -max(alt, 3.0), 1.5)
                        lost_at = None
                    time.sleep(0.1)
                    continue

                err = math.hypot(p[0], p[1])
                yr = None if yaw is None else clamp(YAW_KP * yaw, YAW_TRACK_MAX)
                if alt > TERMINAL_ALT and err > CORRECT_TOL:
                    ctrl.set_phase("CORRECT", alt, err, r)
                    fc.body_vel(clamp(KP * p[0] * 1.5, VMAX),
                                clamp(KP * p[1] * 1.5, VMAX), 0, yr)
                elif alt <= TERMINAL_ALT:
                    ctrl.set_phase("TERMINAL", alt, err, r)
                    kp_t = TERMINAL_KP_FINE if err <= TERMINAL_FINE_ERR \
                        else TERMINAL_KP
                    fc.body_vel(clamp(kp_t * p[0], TERMINAL_VMAX),
                                clamp(kp_t * p[1], TERMINAL_VMAX),
                                TERMINAL_VZ, yr)
                else:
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
            return self.safe_abort(f"异常: {e!r}")

    def finish(self, text):
        log(text)
        MISSION["phase"] = "DONE"
        self.ctrl.set_phase("DONE")
        self.ctrl.broadcast("DONE %s" % text)
        self.fc.statustext("VLS:DONE")


def mission_job(ctrl, outbound_return):
    """任务线程：建 Fc（失败即回执）→ 跑状态机 → 清运行标志与 armed 标记。"""
    try:
        fc = Fc()
    except Exception as e:
        log(f"飞控连接失败: {e}")
        ctrl.broadcast(f"DONE 飞控连接失败：{e}")
        ctrl.set_phase("IDLE")
        MISSION["running"] = False
        MISSION["phase"] = "IDLE"
        mark_armed(False)
        set_profile("observe")
        return
    FC_ACTIVE[0] = fc
    try:
        Mission(fc, ctrl).run(outbound_return)
    except Exception as e:
        log(f"任务异常: {e!r}")
        ok = safe_land(fc, ctrl, f"任务异常: {e!r}")
        suffix = "" if ok else "（安全收尾失败，需人工接管）"
        ctrl.broadcast(f"DONE 任务异常：{e}{suffix}")
        ctrl.set_phase("IDLE")
    finally:
        FC_ACTIVE[0] = None
        MISSION["running"] = False
        MISSION["phase"] = "DONE"
        # ARCH-03：任务收尾（正常/中止/异常）一律清 armed 标记，允许开机自恢复
        mark_armed(False)
        # PERF-06：任务结束切回 observe 档（检测关闭，降 CPU/温度）
        set_profile("observe")


def control_loop(ctrl):
    """保活广播 + 任务调度：START/RETURN 起 Mission，ABORT 置中止事件。"""
    while True:
        if not MISSION["running"]:
            with LOCK_RES:
                cands = dict(STATE["cands"])
                ts = STATE["cand_ts"]
            alt = err = rng = 0.0
            tag = ""
            if cands and time.monotonic() - ts <= 1.0:
                tid = TAG_BIG_ID if TAG_BIG_ID in cands else next(iter(cands))
                pos, rng_v, _theta = cands[tid]
                err = float(math.hypot(float(pos[0]), float(pos[1])))
                rng = rng_v
                alt = max(0.0, float(pos[2]))
                if DUAL_TAG:
                    tag = "big" if tid == TAG_BIG_ID else "small"
            ctrl.tag = tag
            # DONE 后不再周期广播，避免把 PlanMap 面板的结论刷成 IDLE
            if ctrl.state["phase"] != "DONE":
                ctrl.set_phase("IDLE", alt, err, rng)
        cmd = ctrl.take_cmd()
        if cmd in ("START", "RETURN"):
            if MISSION["running"]:
                ctrl.broadcast("DONE 已有视觉任务在执行")
            elif not HAVE_PYMAVLINK:
                ctrl.broadcast("DONE 未安装 pymavlink，无法执行飞行任务")
            else:
                MISSION["running"] = True
                MISSION["phase"] = "INIT"
                STATE["alt"] = 0.0        # 高度未读到前按 0 处理（不影响末端判定）
                ABORT_EVT.clear()
                # PERF-06：任务期切 task 档（vision），DONE 由 mission_job 切回 observe
                set_profile("task")
                # ARCH-03：任务一开始就落 armed 标记，空中断电/崩溃后不自动重启
                mark_armed(True, cmd)
                ctrl.set_phase("INIT")
                threading.Thread(target=mission_job,
                                 args=(ctrl, cmd == "RETURN"),
                                 daemon=True).start()
        elif cmd == "ABORT":
            if MISSION["running"]:
                ABORT_EVT.set()
            else:
                ctrl.broadcast("DONE 当前无任务在运行，ABORT 已忽略")
        time.sleep(0.2 if MISSION["running"] else 2.0)


def time_service(port=TIME_PORT):
    """UDP 时钟同步服务：收 PING <t0_ns> -> 回 PONG <t0> <t1> <t2>。

    t1/t2 为 Pi 的 monotonic_ns（收到/发出时刻）；地面站用
    (t3-t0)-(t2-t1) 得 RTT，取最小 RTT 样本估算时钟偏移，
    再用视频帧里的 PLMAP_TS 算采集->解码的真实单程延迟。
    """
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", port))
    print(f"[timesync] udp://0.0.0.0:{port} 就绪", flush=True)
    while True:
        try:
            data, addr = s.recvfrom(128)
            t1 = time.monotonic_ns()
            parts = data.split()
            if len(parts) >= 2 and parts[0] == b"PING":
                t2 = time.monotonic_ns()
                s.sendto(b"PONG " + parts[1] + b" %d %d" % (t1, t2), addr)
        except OSError:
            pass


def detect_worker():
    """检测线程：vision 模式按动态检测档限频检测+PnP；observe 模式弃帧让 CPU。

    PERF-03：无 tag 用 UAV_DETECT_HZ_IDLE（默认 20），有 tag 用 UAV_DETECT_HZ_TAG
    （默认 30）；过温降一档且末端（<5m / 下降着陆）禁止降档。
    """
    first_log = False
    last_detect = 0.0
    last_hz = 0.0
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
        # 限频：丢掉超出当前检测档的帧（不排队、不补算），下一帧由采集侧覆盖
        mono = time.monotonic()
        hz = detect_hz_now()
        if hz != last_hz:
            last_hz = hz
            with LOCK_STATS:
                STATE["detect_hz_cur"] = hz
            log(f"[detect] 检测档 {hz:.0f} Hz"
                f"（tag={'有' if has_tag_now() else '无'}"
                f"{'，过温降档' if THERMAL_STATE['hot'] else ''}）")
        min_dt = 1.0 / hz if hz > 0 else 0.0
        if mono - last_detect < min_dt:
            time.sleep(0.002)
            continue
        last_detect = mono
        try:
            t0 = time.perf_counter()
            corners, ids, _ = DETECTOR.detectMarkers(frame)
            dt = (time.perf_counter() - t0) * 1000
            result = []
            cands = {}
            with LOCK_POSE:
                CAND_META.clear()
            if ids is not None:
                for c, tid in zip(corners, ids.flatten().tolist()):
                    pose = None
                    meta = None
                    size = None
                    if DUAL_TAG:
                        if tid == TAG_BIG_ID:
                            size = TAG_SIZE_BIG
                        elif tid == TAG_SMALL_ID:
                            size = TAG_SIZE_SMALL
                    else:
                        # 单码：默认任意 ID 都解算；配了 UAV_TAG_ID 则只认该 ID
                        size = TAG_SIZE if (TAG_ID < 0 or tid == TAG_ID) else None
                    if K is not None and size is not None:
                        okp, rv, tv = cv2.solvePnP(
                            _objp(size), c, K, DIST,
                            flags=cv2.SOLVEPNP_IPPE_SQUARE)
                        if okp:
                            pose = (rv, tv)
                            cc = c.reshape(4, 2)
                            edges = [np.linalg.norm(cc[i] - cc[(i + 1) % 4])
                                     for i in range(4)]
                            side = float(np.mean(edges))
                            yaw, pitch, roll = euler_from_rvec(rv)
                            meta = (side, yaw, pitch, roll)
                            # ---- 机体系位置 / 斜距 / θ_tag（控制用）----
                            t = tv.ravel()
                            pos = np.array([-t[1], t[0], t[2]]) + CAM_OFFSET_FRD
                            rng = float(np.linalg.norm(t))
                            r_ct, _ = cv2.Rodrigues(rv)
                            tag_x = (CAM_TO_BODY @ r_ct)[:, 0]
                            theta = math.atan2(float(tag_x[1]),
                                               float(tag_x[0]))
                            reproj = _reproj_rmse(_objp(size), c, rv, tv)
                            gate_now = time.monotonic()
                            accepted, gate_reason = _pose_gate(
                                int(tid), pos, theta, reproj, gate_now)
                            if accepted:
                                cands[int(tid)] = (pos, rng, theta)
                                with LOCK_POSE:
                                    CAND_META[int(tid)] = {
                                        "ts": gate_now, "reproj": reproj}
                                with LOCK_STATS:
                                    STATE["reproj_px"] = reproj
                            else:
                                with LOCK_STATS:
                                    STATE["gate_rejects"] += 1
                                # 诊断节流：每 100 次拒帧打一行，避免刷屏
                                if STATE["gate_rejects"] % 100 == 1:
                                    log(f"[detect] 位姿门禁拒帧: id={tid} "
                                        f"reason={gate_reason} "
                                        f"reproj={reproj:.2f}px")
                    result.append((c, tid, pose, meta))
                # 大码优先：小码角点精度差，同帧双码时中心读数用大码
                result.sort(key=lambda r: 0 if r[1] == TAG_BIG_ID else 1)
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
        mono_res = time.monotonic()
        with LOCK_RES:
            STATE["result"] = (result, mono_res)
            STATE["cands"] = cands
            STATE["cand_ts"] = mono_res
        with LOCK_STATS:
            STATE["det_ms"] = dt
            STATE["det_hz"] = 1000.0 / dt if dt > 0 else 0.0


_USED_TAG = [""]


def vision_read(max_age=0.6, alt=None):
    """读最新候选解，返回 (机体系位置, 斜距, θ_tag)。

    alt 给出当前相对高度：双尺度下高于 TAG_SWITCH_ALT 优先大码，低于优先
    小码，首选缺失自动回退另一个；单码模式不区分 ID。
    """
    with LOCK_RES:
        cands = dict(STATE["cands"])
        ts = STATE["cand_ts"]
    with LOCK_POSE:
        cand_meta = {k: dict(v) for k, v in CAND_META.items()}
    if not cands or time.monotonic() - ts > max_age:
        _USED_TAG[0] = ""
        return None, None, None
    if DUAL_TAG and alt is not None:
        order = ((TAG_SMALL_ID, TAG_BIG_ID) if alt <= TAG_SWITCH_ALT
                 else (TAG_BIG_ID, TAG_SMALL_ID))
    else:
        order = (TAG_BIG_ID, TAG_SMALL_ID)

    now = time.monotonic()
    # 首选 ID 若明显比另一 ID 旧（>0.2s），说明它本帧丢了但旧 cands 还在，
    # 此时回退到新鲜的另一 ID；两码都新鲜才按高度优先级选。
    chosen = None
    for tid in order:
        if tid in cands and now - cand_meta.get(tid, {}).get("ts", 0.0) <= 0.2:
            chosen = tid
            break
    if chosen is None:
        for tid in order:
            if tid in cands:
                chosen = tid
                break
    if chosen is None:
        _USED_TAG[0] = ""
        return None, None, None

    _USED_TAG[0] = ("big" if chosen == TAG_BIG_ID else
                    "small" if chosen == TAG_SMALL_ID else "")
    with LOCK_STATS:
        STATE["tag_used"] = _USED_TAG[0]
    return cands[chosen]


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


def process_frame(frame, cap_ts, cap_ns=None, mode=None):
    """一帧的共用处理（QUAL-07）：灰度喂检测、/raw 编码、标注 JPEG 编码。

    相机采集（capture_loop）与外部源采集（capture_loop_http）共用本函数，
    两路采集只有"取帧来源"不同。返回 True 表示本次产出了新的标注 JPEG。
    """
    if mode is None:
        mode = get_mode()
    if mode == "vision":
        with LOCK_GRAY:
            STATE["gray"] = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
    # 原始画面（无标注）单独编码：annotate() 是就地绘制，必须先编码再标注；
    # 限帧 10fps + 质量 60——50fps 全质量 MJPEG 会把电台窄带打满。
    mono = time.monotonic()
    if (mono - STATE["last_raw_client"] < CLIENT_GRACE_S
            and mono - STATE["raw_ts"] >= RAW_MIN_DT):
        okr, bufr = cv2.imencode(
            ".jpg", frame, [cv2.IMWRITE_JPEG_QUALITY, RAW_JPEG_QUALITY])
        if okr:
            with LOCK_JPEG:
                STATE["raw_jpeg"] = bufr.tobytes()
                STATE["raw_id"] += 1
            STATE["raw_ts"] = mono
    # 标注/JPEG 只在有消费者（路B 按需门控通过、或 /stream 客户端）时编码；
    # observe 档检测关闭，画面只供监看，按 OBSERVE_JPEG_FPS 更低频编码。
    jpeg_dt = OBSERVE_JPEG_MIN_DT if mode == "observe" else JPEG_MIN_DT
    if not stream_b_needed(mono) or mono - STATE["jpeg_ts"] < jpeg_dt:
        return False
    out = annotate(frame)
    ok, buf = cv2.imencode(".jpg", out,
                           [cv2.IMWRITE_JPEG_QUALITY, JPEG_QUALITY])
    if not ok:
        return False
    with LOCK_JPEG:
        STATE["jpeg"] = buf.tobytes()
        STATE["jpeg_id"] += 1
        STATE["jpeg_cap_ts"] = cap_ts
        STATE["jpeg_cap_ns"] = cap_ns
    STATE["jpeg_ts"] = mono
    return True


def capture_loop_http(url):
    """外部视频源（视频注入）：ffmpeg 读 HTTP/RTSP -> rawvideo BGR 管道。

    检测/PnP/标注/双路推流逻辑与相机模式完全一致；差别只是取帧来源。
    """
    nbytes = W * H * 3
    while True:
        proc = None
        try:
            # UDP/MPEG-TS 需要更大的探测窗口才能识别流（32 字节只适合
            # 已知格式的低延迟 RTSP）；stderr 留档便于排障。
            if url.startswith("rtsp://"):
                probe = ["-probesize", "32", "-analyzeduration", "0",
                         "-rtsp_transport", "tcp"]
            elif url.startswith("http://") or url.startswith("https://"):
                # HTTP MJPEG：显式格式避免探测死锁
                probe = ["-f", "mjpeg", "-probesize", "65536",
                         "-analyzeduration", "0"]
            else:
                # tcp/udp 上是 MPEG-TS：显式指定格式，避免大 probesize 与
                # 直连推流形成死锁（推流方写满 TCP 缓冲、拉流方等 1 MB 才探测）
                probe = ["-f", "mpegts", "-probesize", "32768",
                         "-analyzeduration", "0"]
            errf = open(os.path.expanduser("~/vision/vsrc.log"), "ab")
            proc = subprocess.Popen(
                ["ffmpeg", "-hide_banner", "-loglevel", "error",
                 "-fflags", "nobuffer", "-flags", "low_delay"]
                + probe +
                ["-i", url,
                 "-vf", "scale=%d:%d" % (W, H),
                 "-pix_fmt", "bgr24", "-f", "rawvideo", "-"],
                stdout=subprocess.PIPE, stderr=errf,
                bufsize=nbytes)
            print(f"[capture] 外部视频源: {url}", flush=True)
            n, t_stat = 0, time.perf_counter()
            while True:
                buf = proc.stdout.read(nbytes)
                if len(buf) < nbytes:
                    break
                cap_ts = time.time()
                cap_ns = time.monotonic_ns()
                frame = np.frombuffer(buf, np.uint8).reshape(H, W, 3).copy()
                process_frame(frame, cap_ts, cap_ns)
                n += 1
                now = time.perf_counter()
                if now - t_stat >= 1.0:
                    with LOCK_STATS:
                        STATE["fps"] = n / (now - t_stat)
                    n, t_stat = 0, now
        except Exception as e:
            print(f"[capture] 外部源异常，3s 重试: {e}", flush=True)
        finally:
            try:
                if proc is not None:
                    proc.kill()
            except Exception:
                pass
        time.sleep(3)


def _external_source():
    """读 ~/vision/source.conf 或环境变量，返回外部视频源 URL（无则 None）。"""
    src = os.environ.get("UAV_SOURCE", "").strip()
    url = os.environ.get("UAV_HTTP_URL", "").strip()
    conf = os.path.expanduser("~/vision/source.conf")
    if os.path.exists(conf):
        try:
            with open(conf, encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if line.startswith("source=") and not src:
                        src = line.split("=", 1)[1].strip()
                    elif line.startswith("url=") and not url:
                        url = line.split("=", 1)[1].strip()
        except Exception:
            pass
    if src == "http":
        return url or "rtsp://127.0.0.1:8554/sim"
    return None


def _start_h264(picam2):
    """启动路A 硬件 H.264 编码器（ARCH-05 重试复用同一入口）。

    constrained baseline = 无 B 帧 + CAVLC，解码端无需重排缓冲，延迟最低；
    iperiod 按"关键帧间隔 0.3s"反算（25fps → 8），ffplay 丢关键帧后最多
    0.3s 自愈；framerate + enable_sps_framerate = 把标称帧率写进 SPS timing，
    让 ffplay 探测到正确帧率（raw 裸流无 PTS，误判帧率会缓冲堆积→卡几分钟）。
    """
    enc = H264Encoder(bitrate=STREAM_A_BITRATE, repeat=True,
                      iperiod=A_IPERIOD, profile="constrained baseline",
                      framerate=int(round(STREAM_A_FPS)),
                      enable_sps_framerate=True)
    picam2.start_recording(enc, StreamAOutput())
    return enc


def capture_loop():
    """采集主循环 + 看门狗（相机异常自动释放重建，杜绝静默冻结）。
    路A 硬件编码器随相机生命周期启停：相机起来后 start_recording，
    相机异常重建前 stop_recording。编码器启动失败不影响采集/检测，
    失败后每 30s 重试，连续失败降级只发路B（ARCH-05）。"""
    ext = _external_source()
    if ext:
        capture_loop_http(ext)
        return
    if not HAVE_PICAMERA2:
        log("[capture] 未安装 picamera2/libcamera，采集线程不启动"
            "（开发机/无相机环境属预期）")
        return
    while True:
        picam2 = None
        encoder = None
        # ARCH-05：编码器重试计数随相机生命周期重置（相机重建=新会话，重新计时）
        enc_fail = 0
        enc_down = False
        enc_next_try = 0.0
        try:
            picam2 = Picamera2()
            # 主码流必须是 YUV420：picamera2 的 H264Encoder 只吃 YUV420 输入，
            # 配成 RGB888 会让 start_recording 直接抛异常（路A 起不来）。
            # OpenCV 侧在下面每帧用 COLOR_YUV2BGR_I420 转成 BGR 再检测/标注。
            # buffer_count 尽量小: capture_array() 从内部环形缓冲按 FIFO 取帧,
            # 缓冲越大取到的帧越旧 -> 路B 端到端延迟越大。3 已足够路A 硬件编码器运行,
            # 又能把取帧滞后从默认 ~5 帧降到 ~2 帧 (51fps 下省 ~60ms)。
            cfg = picam2.create_video_configuration(
                main={"size": (W, H), "format": "YUV420"},
                controls={"FrameDurationLimits": FPS_LOCK},
                buffer_count=3)
            picam2.configure(cfg)
            # ---- 对焦控制 (IMX708): 默认连续自动对焦; 设了 UAV_FOCUS 则固定焦点 ----
            try:
                if FOCUS_DIOPTRE:
                    _lp = float(FOCUS_DIOPTRE)
                    picam2.set_controls({"AfMode": controls.AfModeEnum.Manual,
                                         "LensPosition": _lp})
                    print(f"[af] 手动对焦 LensPosition={_lp} (≈{100/_lp:.0f}cm)", flush=True)
                else:
                    _rmap = {"full": controls.AfRangeEnum.Full,
                             "macro": controls.AfRangeEnum.Macro,
                             "normal": controls.AfRangeEnum.Normal}
                    for _r in [AF_RANGE] + [x for x in ("full", "macro", "normal") if x != AF_RANGE]:
                        try:
                            picam2.set_controls({"AfMode": controls.AfModeEnum.Continuous,
                                                 "AfRange": _rmap[_r],
                                                 "AfSpeed": controls.AfSpeedEnum.Fast})
                            print(f"[af] 连续自动对焦 AfRange={_r}", flush=True)
                            break
                        except Exception:
                            continue
            except Exception as e:
                print(f"[af] 设置失败(忽略): {e}", flush=True)
            picam2.start()
            if not FOCUS_DIOPTRE:
                try:
                    picam2.set_controls({"AfTrigger": controls.AfTriggerEnum.Start})
                except Exception:
                    pass
            # 路A：硬件 H.264 编码，Annex-B 输出喂给 A_Q（失败非致命）
            # STREAM_A_ENABLE=0：整条路A 不启动（编码器/队列/发送线程全免）
            if STREAM_A_ENABLE:
                try:
                    encoder = _start_h264(picam2)
                    print(f"[streamA] H264 编码器已启动 {W}x{H} @ {STREAM_A_BITRATE}bps "
                          f"{STREAM_A_FPS:.0f}fps iperiod={A_IPERIOD}", flush=True)
                except Exception as e:
                    encoder = None
                    enc_fail += 1
                    enc_next_try = time.monotonic() + ENCODER_RETRY_S
                    print(f"[streamA] 编码器启动失败（第 {enc_fail} 次，"
                          f"{ENCODER_RETRY_S:.0f}s 后重试，路B/检测继续）: {e}",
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
                cap_ts = time.time()
                cap_ns = time.monotonic_ns()  # 取帧时刻, 用于测路B 帧年龄(取帧->发送)
                # 测缓冲驻留: 该帧 SensorTimestamp(ns, 开机单调时钟) 与当前单调时钟之差
                # = 帧在相机/picamera2 内部缓冲里待了多久才被取到(不含后续处理)。
                # 若此值≈280ms -> 延迟在取帧; 若很小 -> 延迟在地面 ffplay。
                if n % 50 == 0:
                    try:
                        _md = picam2.capture_metadata()
                        _sts = _md.get("SensorTimestamp")
                        if _sts is not None:
                            _buf_ms = (time.monotonic() * 1e9 - _sts) / 1e6
                            print(f"[capture] buffer_age_ms={_buf_ms:.0f}", flush=True)
                    except Exception:
                        pass
                frame = cv2.cvtColor(np.ascontiguousarray(yuv),
                                     cv2.COLOR_YUV2BGR_I420)
                process_frame(frame, cap_ts, cap_ns)
                n += 1
                now = time.perf_counter()
                if now - t_stat >= 1.0:
                    with LOCK_STATS:
                        STATE["fps"] = n / (now - t_stat)
                    n, t_stat = 0, now
                # ARCH-05：编码器未起来时每 30s 重试；连续失败降级只发路B
                if STREAM_A_ENABLE and encoder is None and not enc_down \
                        and time.monotonic() >= enc_next_try:
                    try:
                        encoder = _start_h264(picam2)
                        enc_fail = 0
                        log("[streamA] 编码器重试成功，路A 恢复")
                    except Exception as e:
                        enc_fail += 1
                        try:
                            picam2.stop_recording()
                        except Exception:
                            pass
                        if enc_fail >= ENCODER_MAX_RETRY:
                            enc_down = True
                            log(f"[streamA] 编码器连续 {enc_fail} 次启动失败，"
                                f"降级为只发路B（相机重建后重试）: {e}")
                        else:
                            enc_next_try = time.monotonic() + ENCODER_RETRY_S
                            log(f"[streamA] 编码器第 {enc_fail} 次重试失败，"
                                f"{ENCODER_RETRY_S:.0f}s 后再试: {e}")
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
    """HTTP 端点（QUAL-07）：只做鉴权/分发/异常兜底，具体处理在模块级 handler。

    路由表见文件末尾 ROUTES；新增端点只需加 handler + 一行注册，便于单测。
    """

    def _json(self, obj, code=200):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _text(self, code, body, ctype="text/plain; charset=utf-8"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _token_ok(self):
        """ARCH-06：设了 UAV_CTRL_TOKEN 时要求 X-Auth-Token / Bearer。"""
        if not CTRL_TOKEN:
            return True
        tok = self.headers.get("X-Auth-Token", "") or ""
        if not tok:
            auth = self.headers.get("Authorization", "") or ""
            if auth.lower().startswith("bearer "):
                tok = auth[7:].strip()
        return hmac.compare_digest(tok, CTRL_TOKEN)

    def do_GET(self):
        self._dispatch("GET")

    def do_POST(self):
        self._dispatch("POST")

    def _dispatch(self, method):
        try:
            ip = self.client_address[0]
            if not ctrl_allowed(ip):
                log(f"[http] 拒绝 {ip} {self.path}（不在 UAV_CTRL_ALLOW）")
                self._json({"ok": False, "error": "forbidden"}, 403)
                return
            url = urlsplit(self.path)
            path = url.path or "/"
            handler = ROUTES.get((method, path)) or ROUTES.get(("GET", path))
            if handler is None:
                self._text(404, "not found")
                return
            # /health 供探活/部署脚本使用，不校验 token（IP 白名单仍生效）
            if path != "/health" and not self._token_ok():
                self._json({"ok": False, "error": "auth required"}, 401)
                return
            handler(self, parse_qs(url.query))
        except (BrokenPipeError, ConnectionResetError):
            pass                              # 客户端提前断开
        except Exception as e:
            print(f"[http] {self.path} 处理异常: {e}", flush=True)

    def log_message(self, *a):
        pass


def _value_of(qs):
    """取 query 的 value 参数（去空白、转小写）。"""
    return (qs.get("value") or [""])[0].strip().lower()


def _h_mode(h, qs):
    """/mode?value=vision|observe：兼容旧地面站（内部同步 profile，错误码仍为 200）。"""
    v = _value_of(qs)
    if v in ("vision", "observe"):
        old = set_mode(v)
        log(f"[mode] {old} -> {v}")
        h._json({"ok": True, "mode": v, "previous": old})
    else:
        h._json({"ok": False, "error": "value must be vision|observe"})


def _h_profile(h, qs):
    """/profile?value=task|observe|vision（PERF-06）：任务开始切 task、DONE 切 observe。"""
    v = _value_of(qs)
    r = set_profile(v)
    if r is None:
        h._json({"ok": False,
                 "error": "value must be task|observe|vision"}, 400)
        return
    old_profile, old_mode = r
    log(f"[profile] {old_profile} -> {v}（mode {old_mode} -> {PROFILES[v]}）")
    h._json({"ok": True, "profile": v, "mode": PROFILES[v],
             "previous": old_profile})


def _h_watch(h, qs):
    """/watch：地面选中 B 预设时的心跳（PERF-02），只刷新时间戳、不做重活。"""
    mono = time.monotonic()
    STATE["last_watch_client"] = mono
    with LOCK_JPEG:
        jid = STATE["jpeg_id"]
    h._json({"ok": True, "on_demand": B_ON_DEMAND,
             "grace_s": WATCH_GRACE_S, "jpeg_id": jid,
             "b_fps": STREAM_B_FPS, "mode": get_mode(),
             "stream_active":
                 mono - STATE["last_stream_client"] < CLIENT_GRACE_S})


def _h_status(h, qs):
    with LOCK_RES:
        result, res_ts = STATE["result"]
    pose_out = None
    tid_out = None
    center_out = None
    side_out = yaw_out = pitch_out = roll_out = None
    if result:
        tid_out = result[0][1]
        cc = result[0][0].reshape(4, 2).mean(axis=0)
        center_out = {"u": round(float(cc[0]), 2),
                      "v": round(float(cc[1]), 2)}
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
        fps, dms, dhz = (STATE["fps"], STATE["det_ms"], STATE["det_hz"])
        hz_cfg, temp_c = STATE["detect_hz_cur"], STATE["temp_c"]
        reproj_px = STATE["reproj_px"]
        gate_rejects = STATE["gate_rejects"]
        tag_used = STATE["tag_used"]
    age_ms = (time.monotonic() - res_ts) * 1000
    h._json({
        "mode": get_mode(),
        "profile": STATE["profile"],
        "fx": round(float(K[0, 0]), 1) if K is not None else None,
        "fps": round(fps, 1), "det_ms": round(dms, 2),
        "det_hz": round(dhz, 1),
        "detect_hz_cfg": round(hz_cfg, 1),
        "temp_c": temp_c,
        "reproj_px": round(reproj_px, 2),
        "gate_rejects": gate_rejects,
        "tag_used": tag_used,
        "targets": len(result), "id": tid_out,
        "pose": pose_out, "center": center_out,
        "side_px": side_out, "yaw": yaw_out,
        "pitch": pitch_out, "roll": roll_out,
        "pose_age_ms": round(age_ms),
        "stale": bool(result) and age_ms > STALE_S * 1000,
        "alt": round(STATE["alt"], 2),
        "b_on_demand": B_ON_DEMAND,
        "uptime_s": round(time.time() - T0),
    })


def _h_health(h, qs):
    h._text(200, b"ok")


def _mjpeg_stream(h, client_key, data_key, id_key):
    """MJPEG 长连接（/stream 与 /raw 共用）：每帧一个 multipart part。"""
    h.send_response(200)
    h.send_header("Content-Type",
                  "multipart/x-mixed-replace; boundary=frame")
    h.end_headers()
    last_id = -1
    try:
        while True:
            STATE[client_key] = time.monotonic()   # 刷新客户端活跃时间
            with LOCK_JPEG:
                data = STATE[data_key]
                cur_id = STATE[id_key]
            if data is None or cur_id == last_id:
                # 没有新帧: 让出 CPU, ~4ms 后再查 (低延迟, 不狂发重复帧)
                time.sleep(0.004)
                continue
            last_id = cur_id
            h.wfile.write(b"--frame\r\nContent-Type: image/jpeg\r\n\r\n")
            h.wfile.write(data)
            h.wfile.write(b"\r\n")
    except OSError:
        pass                                  # 客户端断开（Broken/Reset/Aborted）


def _h_stream(h, qs):
    _mjpeg_stream(h, "last_stream_client", "jpeg", "jpeg_id")


def _h_raw(h, qs):
    # 原始画面（无识别标注）：对机位/排障用
    _mjpeg_stream(h, "last_raw_client", "raw_jpeg", "raw_id")


def _h_root(h, qs):
    h._text(200,
            b"<html><head><title>AUV Vision</title></head>"
            b"<body style='margin:0;background:#111;text-align:center'>"
            b"<img src='/stream' style='max-width:100%;max-height:100vh'>"
            b"</body></html>",
            "text/html; charset=utf-8")


# 端点路由表（QUAL-07）：(方法, 路径) -> handler(handler_self, query_dict)
ROUTES = {
    ("GET", "/"): _h_root,
    ("GET", "/mode"): _h_mode,
    ("GET", "/profile"): _h_profile,
    ("POST", "/profile"): _h_profile,
    ("GET", "/watch"): _h_watch,
    ("GET", "/status"): _h_status,
    ("GET", "/health"): _h_health,
    ("GET", "/stream"): _h_stream,
    ("GET", "/raw"): _h_raw,
}


T0 = time.time()
if __name__ == "__main__":
    ctrl = None
    if CTRL_ENABLE:
        try:
            ctrl = Control()
            threading.Thread(target=control_loop, args=(ctrl,),
                             daemon=True).start()
        except Exception as e:
            # 端口被占/权限问题不能拖垮检测与图传
            print(f"[control] 控制通道启动失败（HTTP/图传不受影响）: {e}",
                  flush=True)
    threading.Thread(target=detect_worker, daemon=True).start()
    threading.Thread(target=thermal_worker, daemon=True).start()
    if TIME_PORT > 0:
        threading.Thread(target=time_service, daemon=True).start()
    threading.Thread(target=capture_loop, daemon=True).start()
    if STREAM_A_ENABLE:
        threading.Thread(target=stream_a_worker, daemon=True).start()
    else:
        print("[streamA] 已按 UAV_ENABLE_A=0 禁用", flush=True)
    threading.Thread(target=stream_b_worker, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), StreamHandler)
    print(f"[vision_service] v3.1 ready on :{PORT} (mode={get_mode()} "
          f"profile={STATE['profile']})", flush=True)
    a_info = (f"路A udp://{STREAM_A_GROUP}:{STREAM_A_PORT}"
              if STREAM_A_ENABLE else "路A 已禁用(UAV_ENABLE_A=0)")
    print(f"[vision_service] {a_info} "
          f"| 路B udp://{STREAM_B_GROUP}:{STREAM_B_PORT} "
          f"(@{STREAM_B_FPS:.0f}fps on_demand={int(B_ON_DEMAND)}, "
          f"/watch 宽限 {WATCH_GRACE_S:.0f}s) | iface={STREAM_IFACE}", flush=True)
    print(f"[vision_service] 检测档 idle={DETECT_HZ_IDLE:.0f}Hz tag={DETECT_HZ_TAG:.0f}Hz "
          f"| 过温阈值 {THERMAL_LIMIT_C:.0f}°C | RC 接管检测="
          f"{'on' if RC_TAKEOVER_ON else 'off'} | armed 保护="
          f"{'on' if RESTART_GUARD else 'off'} ({ARMED_FILE})", flush=True)
    srv.serve_forever()
