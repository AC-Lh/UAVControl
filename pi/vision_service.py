#!/usr/bin/env python3
"""vision_service.py — AUV 视觉常驻服务 v3（systemd 托管，唯一摄像头拥有者）

变更记录：
  v3.1 2026-12-03 资源档与健壮性（PERF-02/03/06、ARCH-03/04/05/06/07/08、QUAL-07）：
      - 动态检测档：无 tag 20Hz / 有 tag 30Hz；>75°C 降一档并 STATUSTEXT；
        末端（<5m 或 Mission 下降/着陆）禁止降档。
      - `/profile?value=task|observe|vision` 资源档端点（`/mode` 保持兼容）。
      - 发送线程外层 5s 重试（IP 变化/OSError 重建 socket，线程不退出）；
        H264 编码器 30s 重试，连续失败降级为仅 HTTP /stream。
      - 8765/8000 可选 IP 白名单与 token；任务期 RC 接管检测并暂停视觉控制。
      - 日志行加 monotonic 时间戳；采集/端点共用 `process_frame()` 与路由字典。
      - 模块导入不再强依赖 picamera2/fcntl（开发机/单测可 import）。
      - 2026-12-07：B 路组播与 /watch 按需门禁已彻底删除（单路带框流形态）。
  v3 2026-11-27 双路图传（B 路已于 2026-12-07 退役，仅 A 路 + HTTP /stream）：
      - 主码流改为 YUV420（H264Encoder 硬编只接受 YUV420），OpenCV 侧每帧
        用 COLOR_YUV2BGR_I420 转 BGR 后再做检测/标注，检测行为不变。
      - 本进程独占摄像头（picamera2），输出一路 UDP 组播与 HTTP 兜底：
          路A：带检测框的 H.264 硬编码 → 239.255.42.22:57008（一帧一报文，Annex B）
          /stream：按需 MJPEG（HTTP 单播，供调试与本机 SRT relay）
      - 路A 用 picamera2 自带 H264Encoder（只占一路硬件编码会话），
        Annex-B 字节经 NALU 重帧（与 send_h264_udp.py 完全同构）后逐帧发送。
      - 编码器启动失败做成非致命：仅路A 不可用，检测/HTTP 继续。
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
  GET /health                存活探针
  TCP 8765                   视觉伴飞控制通道（START/RETURN/ABORT/STATUS
                             + PHASE/DONE/RC_TAKEOVER，协议与 sim/vision_service.py 一致）

双路图传环境变量（可选，默认已与地面端匹配，一般无需改）：
  UAV_IFACE      推流出口网卡        默认 eth0
  UAV_A_GROUP    路A 组播地址        默认 239.255.42.22（RFC 2365 本地作用域）
  UAV_A_PORT     路A 端口            默认 57008（IANA 动态/私有段）
  UAV_A_BITRATE  路A H.264 码率 bps  默认 1000000
  UAV_A_FPS      路A 输入/标称帧率   默认 51（必须与实际采集一致，否则码率翻倍）
  UAV_ENABLE_A   路A 总开关          默认 1（0 = 不启动编码器与发送线程）
  UAV_DETECT_HZ  固定检测档 Hz       未设=按 IDLE/TAG 动态切档（见下）
  UAV_JPEG_FPS   标注/JPEG 上限帧率  默认 15（只在 /stream 有人看时编码）
  UAV_JPEG_QUALITY 标注 JPEG 质量    默认 70（1–100，越低带宽越小）
  UAV_OBSERVE_JPEG_FPS observe 档上限 默认 5（观测模式无人看时不占满链路）
  UAV_TAG_SIZE        单码黑框边长 m       默认 0.18925（现有测试码）
  UAV_TAG_ID          单码白名单 ID       默认 -1=任意；建议现场固定，防锁错目标
  UAV_TAG_BIG_SIZE    大码边长 m          与 SMALL 同时给出才启用双尺度
  UAV_TAG_SMALL_SIZE  小码边长 m
  UAV_TAG_BIG_ID / UAV_TAG_SMALL_ID       默认 0 / 1
  UAV_TAG_SWITCH_ALT  双尺度切换高度 m     默认 5.0
  UAV_NESTED          嵌套大码读取器       默认 0；1=启用（需配 BIG/SMALL 尺寸）
  UAV_NEST_IDLE_SCAN  非任务也做嵌套扫描   默认 0；台架调试可设 1
  UAV_CAM_OFFSET_X/Y/Z 相机相对机体偏移 m  默认 0（台架标定后填）
  UAV_MAV_CONN        MAVLink 连接        默认 udp:127.0.0.1:14560
  UAV_MAVLINK_KEY     MAVLink 签名密钥（64 hex，空=不启用，需飞控/地面站同钥）
  UAV_TIME_PORT       精确延迟时钟服务端口  默认 8770（0=禁用）
  UAV_HTTP_PORT       HTTP 接口端口         默认 8000
  UAV_CALIB_FILE      相机标定文件路径      默认 ~/vision/calib.yaml
  UAV_STALE_S         检测结果超时判定 s     默认 0.5
  UAV_LAND_ERR_MAX    入槽合格偏差 m         默认 0.25
  UAV_LAND_ALT        切 LAND 高度 m         默认 0.30
  UAV_TERMINAL_ALT    末端慢降起始高度 m     默认 1.2
  UAV_BLIND_LAND_ALT  末端盲降门限高度 m     默认 0.5
  UAV_LAND_POSE_STALE_S / UAV_ALT_STALE_S / UAV_ALT_STALE_ABORT_S
                      末端位姿/高度陈旧判定与悬停上限 s（默认 1.0 / 1.0 / 5.0）
  UAV_SOURCE_CONF     外部视频源配置文件路径 默认 ~/vision/source.conf
  UAV_SOURCE_FALLBACK_URL source=http 且未配 url 时的兜底地址

资源档 / 健壮性环境变量（默认值保持现状，按需开启）：
  UAV_DETECT_HZ_IDLE     无 tag 检测档 Hz    默认 20（红线：不低于 20）
  UAV_DETECT_HZ_TAG      有 tag 检测档 Hz    默认 30
  UAV_DETECT_HZ          固定检测档 Hz       未设=按 IDLE/TAG 切档；设置=固定（兼容旧配置）
  UAV_THERMAL_LIMIT_C    过温降档阈值 °C     默认 75（回差 5°C，末端禁止降档）
  UAV_RESTART_GUARD      空中重启保护        默认 1（与 vision.service 的 armed 检查联动）
  UAV_ARMED_FILE         armed 标记文件      默认 /home/zf/uavcontrol/logs/armed
  UAV_RC_TAKEOVER        任务中 RC 接管检测   默认 1（0=关闭）
  UAV_CTRL_ALLOW         8765/8000 白名单   默认空=不限制（逗号分隔 IP/CIDR；回环始终允许）
  UAV_CTRL_TOKEN         8765/8000 共享 token 默认空=不鉴权（8765 首行 AUTH <token>）
  UAV_REQUIRE_AUTH       真机强制鉴权       默认 1（fail-closed）；1 时无 ALLOW/TOKEN 则不启动 8765
  UAV_REPROJ_MAX         重投影 RMSE 上限 px 默认 2.0（0=关闭）；台架后可收紧到 1.0
  UAV_TAG_CONFIRM        连续帧确认          默认 2（1=关闭）；台架后可提到 3
  UAV_FUSION             双码互验+EKF 融合   默认 1（0=退回按高度选码）
  UAV_FUSION_YAW_COMP    机体系偏航补偿      默认 1（0=关闭）
UAV_FUSION_TRUST_POLICY 先验未确认时选码   默认 range（近地小码优先）；hover=丢帧悬停
UAV_FUSION_SWITCH_HYST 近地切换迟滞(m)     默认 0.3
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
import select
import struct
import subprocess
import threading
import collections

from vision_cameras import (
    CameraError, CameraFactory, CameraProfile)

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

def _env_num(name, default, cast=float, lo=None, hi=None):
    """数值型环境变量读取：非法/越界时打日志并回退默认，不抛异常。

    systemd EnvironmentFile 会把行内 '#' 当值的一部分（2026-12-23 审查），
    任何一项写错都不能让 import 阶段 ValueError 导致整机停服。值里带
    '#' 时按注释截断，兼容 env.example 的行内注释写法。
    """
    raw = os.environ.get(name)
    if raw is None:
        return cast(default)
    text = raw.split("#", 1)[0].strip()
    if text == "":
        return cast(default)
    try:
        val = cast(text)
    except (TypeError, ValueError):
        print(f"[env] {name}={raw!r} 无法解析为数值，回退默认 {default}",
              flush=True)
        return cast(default)
    if isinstance(val, float) and not math.isfinite(val):
        print(f"[env] {name}={raw!r} 非有限值，回退默认 {default}", flush=True)
        return cast(default)
    if (lo is not None and val < lo) or (hi is not None and val > hi):
        print(f"[env] {name}={raw!r} 超出范围 [{lo}, {hi}]，回退默认 {default}",
              flush=True)
        return cast(default)
    return val


# ---------------- 配置 ----------------
W, H = 640, 360
FPS_LOCK = (2000, 19500)          # 帧时长限制 us -> ~51fps (强制 libcamera 选 1536 裁剪模式)
SCALE_K = 640.0 / 2304.0          # 标定(2304 全 FOV) -> 640 等比 (cx/cy 用此)
# fx/fy 修正: 为满足 ~51fps, libcamera 选中 1536x864 模式, 它是全传感器(4608x2592)的
# 中心裁剪 (crop_limits 3072x1728, 即 2/3 FOV) -> 等效焦距放大 4608/3072=1.5 倍;
# 再叠加实测残差 (真值 2.41m / 原解算 1.696m = 1.421), 总系数 1.421。仅乘 fx/fy;
# cx/cy 不变 (中心裁剪后主点仍在画面中心, SCALE_K 已给出 ~320/180)。
FX_CORRECT = _env_num("UAV_FX_CORRECT", "1.421", float, 0.01, 100.0)
PORT = _env_num("UAV_HTTP_PORT", "8000", int, 1, 65535)
CALIB_FILE = os.environ.get("UAV_CALIB_FILE", "~/vision/calib.yaml").strip() \
    or "~/vision/calib.yaml"
# M1：PlanMap 视觉伴飞控制通道（协议与 sim/vision_service.py 一致）
CTRL_PORT = _env_num("UAV_CTRL_PORT", "8765", int, 1, 65535)
CTRL_ENABLE = os.environ.get("UAV_ENABLE_CTRL", "1").strip().lower() \
    not in ("0", "false", "no", "off")
# 精确延迟测量的时钟同步服务（UDP，0=禁用）：地面站 PING/PONG 估时钟偏移
TIME_PORT = _env_num("UAV_TIME_PORT", "8770", int, 0, 65535)
STALE_S = _env_num("UAV_STALE_S", "0.5", float, 0.01, 60.0)  # 检测结果超时(秒)判定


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
TAG_SIZE = _env_num("UAV_TAG_SIZE", "0.18925", float, 0.001, 100.0)
# 单码模式的 ID 白名单：-1=任意（默认，兼容台架）；现场建议固定为目标码 ID
TAG_ID = _env_num("UAV_TAG_ID", "-1", int, -1, 1023)
TAG_BIG_ID = _env_num("UAV_TAG_BIG_ID", "0", int, 0, 1023)
TAG_SMALL_ID = _env_num("UAV_TAG_SMALL_ID", "1", int, 0, 1023)
_BIG_SIZE = os.environ.get("UAV_TAG_BIG_SIZE", "").split("#", 1)[0].strip()
_SMALL_SIZE = os.environ.get("UAV_TAG_SMALL_SIZE", "").split("#", 1)[0].strip()
DUAL_TAG = bool(_BIG_SIZE and _SMALL_SIZE)
TAG_SIZE_BIG = (_env_num("UAV_TAG_BIG_SIZE", str(TAG_SIZE), float, 0.001, 100.0)
                if _BIG_SIZE else TAG_SIZE)
TAG_SIZE_SMALL = (_env_num("UAV_TAG_SMALL_SIZE", str(TAG_SIZE), float, 0.001, 100.0)
                  if _SMALL_SIZE else TAG_SIZE)
TAG_SWITCH_ALT = _env_num("UAV_TAG_SWITCH_ALT", "5.0", float, 0.1, 100.0)

# ---- 方案 A/B：双码互验 + 质量评分 + EKF 融合 ----
# UAV_FUSION=0 可完全退回旧的"按高度选码"逻辑。
FUSION_ON = os.environ.get("UAV_FUSION", "1").strip().lower() \
    not in ("0", "false", "no", "off")
FUSION_FRESH_S = 0.2          # 两码都需在该时长内更新才做互验
FUSION_XY_TOL_BASE = _env_num(
    "UAV_FUSION_XY_TOL_BASE", "0.10", float, 0.0, 10.0)   # 同心中心差门限基数 m
FUSION_XY_TOL_RANGE = _env_num(
    "UAV_FUSION_XY_TOL_RANGE", "0.03", float, 0.0, 10.0)  # 随斜距增长的中心差门限
FUSION_RATIO_TOL = _env_num(
    "UAV_FUSION_RATIO_TOL", "0.25", float, 0.0, 10.0)     # 视觉边长比允许偏差
FUSION_MIN_SCORE = _env_num(
    "UAV_FUSION_MIN_SCORE", "0.25", float, 0.0, 1.0)      # 低于该质量分记一次坏帧
FUSION_BAD_FRAMES = _env_num(
    "UAV_FUSION_BAD_FRAMES", "5", int, 1, 1000)      # 连续坏帧达到该数标记污染
FUSION_GOOD_FRAMES = _env_num(
    "UAV_FUSION_GOOD_FRAMES", "10", int, 1, 1000)    # 连续好帧达到该数恢复
FUSION_RESET_S = _env_num(
    "UAV_FUSION_RESET_S", "0.5", float, 0.01, 60.0)        # EKF 超过该时长无更新则重置
FUSION_GATE_CHI2 = _env_num(
    "UAV_FUSION_GATE_CHI2", "16.27", float, 0.01, 10000.0)    # 4 自由度 99.5% 新息门限
# 双码从未"一致"过时，先验不可信：不一致先悬停，不立即给任一码判坏。
FUSION_UNRESOLVED_FRAMES = _env_num(
    "UAV_FUSION_UNRESOLVED_FRAMES", "8", int, 1, 1000)
FUSION_TRUST_HOLD_S = _env_num(
    "UAV_FUSION_TRUST_HOLD_S", "1.0", float, 0.01, 60.0)
# 先验未经双码一致确认时的选码策略：
#   range = 近地优先小码（大码更易被污染，小码是精密码）
#   hover = 无法判定就丢帧悬停
FUSION_TRUST_POLICY = os.environ.get(
    "UAV_FUSION_TRUST_POLICY", "range").strip().lower()
# range 策略的切换迟滞：小码刚出现在 5 m 边界时避免大小码来回跳
FUSION_SWITCH_HYST = _env_num(
    "UAV_FUSION_SWITCH_HYST", "0.3", float, 0.0, 10.0)
FUSION_YAW_COMP = os.environ.get("UAV_FUSION_YAW_COMP", "1").strip().lower() \
    not in ("0", "false", "no", "off")

# ---- 嵌套大码读取器（v2.4 移植，2026-12-09）----
# 大码中心被小码的 quiet zone 污染时，标准 Aruco 检测器解不出大码 ID，
# 双尺度会退化为只有小码、远距无引导。嵌套读取器用轮廓找四边形，
# 透视展开后只比对 6x6 数据位的外圈 32 位（中心 2x2 视为污染区丢弃），
# 零差异匹配才接受，再按大码真实边长做 PnP。
# 默认关闭；UAV_NESTED=1 且已配置大/小码尺寸时启用。
_NESTED_REQ = os.environ.get("UAV_NESTED", "0").strip().lower() \
    not in ("0", "false", "no", "off")
NESTED = _NESTED_REQ and DUAL_TAG
NEST_MASK = np.ones((6, 6), np.int32)
NEST_MASK[2:4, 2:4] = 0           # 中心 2x2 被内嵌小码压坏，不参与匹配
NEST_MIN_AREA_PX = 150.0          # 轮廓最小面积（像素）
NEST_QUAD_RATIO = 1.2             # 四边最长/最短比上限（透视过大丢弃）
# 非任务（IDLE/observe）是否允许全帧嵌套扫描：默认关闭，避免飞机在地面、
# 相机对着桌面/墙面时把任意方形当目标；台架调试可显式设 1。
NEST_IDLE_SCAN = os.environ.get("UAV_NEST_IDLE_SCAN", "0").strip().lower() \
    not in ("0", "false", "no", "off")
BIG_SIG = []                      # 大码 6x6 数据位真值的 4 个旋转方向
if _NESTED_REQ and not DUAL_TAG:
    print("[nested] UAV_NESTED=1 但未配置 UAV_TAG_BIG_SIZE/SMALL_SIZE，"
          "嵌套读取器不启用", flush=True)
if NESTED:
    try:
        _mk = cv2.aruco.generateImageMarker(TAG_DICT, TAG_BIG_ID, 320)
        _g = _mk if _mk.ndim == 2 else cv2.cvtColor(_mk, cv2.COLOR_BGR2GRAY)
        _bits8 = (_g.reshape(8, 40, 8, 40).mean(axis=(1, 3)) < 128).astype(np.int32)
        _d6 = _bits8[1:7, 1:7]
        for _ in range(4):
            BIG_SIG.append(_d6.copy())
            _d6 = np.rot90(_d6)
        print(f"[nested] 嵌套大码读取器已启用: id{TAG_BIG_ID} "
              f"({TAG_SIZE_BIG:.3f}m)，忽略中心 2x2", flush=True)
    except Exception as e:
        NESTED = False
        print(f"[nested] 初始化失败，已关闭: {e}", flush=True)

# 位姿质量门禁（S-1）：默认开启重投影 + 连续 2 帧确认，拦截单帧误检。
# 台架标定后可 UAV_REPROJ_MAX=1.0 / UAV_TAG_CONFIRM=3 收紧。
REPROJ_MAX = _env_num("UAV_REPROJ_MAX", "2.0", float, 0.0, 1000.0)
TAG_CONFIRM = _env_num("UAV_TAG_CONFIRM", "2", int, 1, 1000)
POSE_JUMP_M = _env_num("UAV_POSE_JUMP_M", "0.3", float, 0.01, 100.0)
POSE_JUMP_DEG = _env_num("UAV_POSE_JUMP_DEG", "20.0", float, 0.1, 180.0)

# 相机系 -> 机体 FRD（下视相机：图像"下"方向 = 机体后方，不是机体下方）。
# 真机安装若不同，改 UAV_CAM_TO_BODY_* 不在本轮范围，先在台架用打印码复核符号。
CAM_TO_BODY = np.array([[0.0, -1.0, 0.0],
                        [1.0, 0.0, 0.0],
                        [0.0, 0.0, 1.0]])
CAM_OFFSET_FRD = np.array([
    _env_num("UAV_CAM_OFFSET_X", "0.0", float, -10.0, 10.0),
    _env_num("UAV_CAM_OFFSET_Y", "0.0", float, -10.0, 10.0),
    _env_num("UAV_CAM_OFFSET_Z", "0.0", float, -10.0, 10.0)])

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
    fs = cv2.FileStorage(os.path.expanduser(CALIB_FILE), cv2.FILE_STORAGE_READ)
    _K = fs.getNode("K").mat()    # 2304x1296 标定
    DIST = fs.getNode("dist").mat()   # 归一化坐标畸变，同 FOV 模式通用
    fs.release()
    K = _K * SCALE_K
    K[0, 0] *= FX_CORRECT
    K[1, 1] *= FX_CORRECT
    K[2, 2] = 1.0
    print(f"[calib] K640 fx={K[0,0]:.1f} fy={K[1,1]:.1f} (FX_CORRECT={FX_CORRECT})", flush=True)
    if abs(FX_CORRECT - 1.0) > 0.01:
        print("[calib] 警告: FX_CORRECT=%.3f 是经验补偿（真值 2.41m 实测），"
              "不是标定结果；完成 1536x864 标定后设 UAV_FX_CORRECT=1.0"
              % FX_CORRECT, flush=True)
except Exception as e:
    print(f"[calib] 加载失败，仅检测不解算位姿: {e}", flush=True)


# ============================================================
# 单路带框主图传（2026-12-07：A/B 合并，B 路组播已退役）
# 地址标准：RFC 2365 本地管理作用域 239.255.0.0/16，项目块
# 239.255.42.0/24；端口取 IANA 动态/私有段 49152-65535。
# ============================================================
STREAM_IFACE   = os.environ.get("UAV_IFACE", "eth0")
STREAM_A_GROUP = os.environ.get("UAV_A_GROUP", "239.255.42.22")
STREAM_A_PORT  = _env_num("UAV_A_PORT", "57008", int, 1, 65535)
STREAM_A_BITRATE = _env_num("UAV_A_BITRATE", "1000000", int, 1000, 100000000)
STREAM_A_FPS   = _env_num("UAV_A_FPS", "51", float, 1.0, 200.0)
# ---- CPU 降占用（2026-12-03）----
# 检测与 JPEG 按需限频：/stream 仅在有 HTTP 观众或本机 relay 时编码。
# PERF-03：检测档按"最近是否有 tag"切档（无 tag IDLE / 有 tag TAG），
# 过温降一档；末端禁止降档。UAV_DETECT_HZ 若显式设置则固定该档（兼容旧配置/回滚）。
DETECT_HZ_FLOOR = 20.0            # 红线：检测不低于 20 Hz
DETECT_HZ_IDLE = _env_num("UAV_DETECT_HZ_IDLE", "20", float, 1.0, 200.0)
DETECT_HZ_TAG = _env_num("UAV_DETECT_HZ_TAG", "30", float, 1.0, 200.0)
_DETECT_HZ_FIXED = os.environ.get("UAV_DETECT_HZ", "").split("#", 1)[0].strip()
if _DETECT_HZ_FIXED:
    DETECT_HZ_IDLE = DETECT_HZ_TAG = _env_num(
        "UAV_DETECT_HZ", "25", float, 1.0, 200.0)
JPEG_FPS  = _env_num("UAV_JPEG_FPS", "15", float, 0.1, 120.0)
# 标注 JPEG 质量：q75→q70 在本分辨率约省 10–15% 带宽，标注文字仍可读。
JPEG_QUALITY = _env_num("UAV_JPEG_QUALITY", "70", int, 1, 100)
# observe 档检测关闭，标注帧只是"看个画面"：默认 5fps，避免待机时占满链路。
OBSERVE_JPEG_FPS = _env_num("UAV_OBSERVE_JPEG_FPS", "5", float, 0.1, 120.0)
JPEG_MIN_DT   = 1.0 / JPEG_FPS if JPEG_FPS > 0 else 0.0
OBSERVE_JPEG_MIN_DT = (1.0 / OBSERVE_JPEG_FPS if OBSERVE_JPEG_FPS > 0
                       else JPEG_MIN_DT)
RAW_MIN_DT = 0.1              # /raw 编码上限 10fps
RAW_JPEG_QUALITY = 60         # /raw 画质（对机位/排障用）
# A 路关键帧间隔固定 0.3s：iperiod 由实际帧率反算（51fps → 15）。
A_IPERIOD = max(1, int(round(0.3 * STREAM_A_FPS))) if STREAM_A_FPS > 0 else 15
CLIENT_GRACE_S = 2.0          # /stream /raw 断连后仍继续编码的宽限
# 路A 总开关：0 时编码器、A_Q、发送线程一律不启动（省一个硬件编码会话，
# 也避免发送线程缺失时 A_Q 无限堆积吃内存）。
STREAM_A_ENABLE = os.environ.get("UAV_ENABLE_A", "1").strip().lower() \
    not in ("0", "false", "no", "off")
# ARCH-05：编码器启动失败每 30s 重试，连续 N 次失败保留采集/检测/HTTP。
ENCODER_RETRY_S = 30.0
ENCODER_MAX_RETRY = 3
# COM-08：连续失败后进入冷却，不永久停流；相机健康时仍可自愈恢复路A。
ENCODER_DOWN_RETRY_S = 120.0
# ARCH-04：发送线程外层重试间隔（网卡/IP 变化时重建 socket）
SEND_RETRY_S = 5.0
PKT_MAX = 65000
# H.264 SEI 时间戳（2026-12-07）：每帧在首个 VCL NALU 前插入一条
# user_data_unregistered(5) SEI，携带 Pi 采集单调时钟（ns）。UUID 与时间戳
# 全用可打印 ASCII（无 0x00 字节），天然规避 H.264 防竞争字节插入问题，
# 地面站可直接按 UUID 定位并解析，无需去转义。UAV_SEI_TS=0 可关闭。
SEI_TS_ENABLE = os.environ.get("UAV_SEI_TS", "1").strip().lower() \
    not in ("0", "false", "no", "off")
SEI_UUID = b"PLMAP-H264-TS-01"      # 16 字节，与 PlanMap 解析端约定
A_TS_Q = collections.deque(maxlen=240)   # 每帧采集时刻（pre_callback 入队）

# ---- 温度自适应（PERF-03）----
THERMAL_ZONE = "/sys/class/thermal/thermal_zone0/temp"
THERMAL_LIMIT_C = _env_num("UAV_THERMAL_LIMIT_C", "75", float, 30.0, 120.0)
THERMAL_HYST_C = 5.0          # 回差：降到 limit-5 以下才恢复高档
THERMAL_CHECK_S = 2.0

# ---- 空中重启保护 / armed 标记（ARCH-03）----
RESTART_GUARD = os.environ.get("UAV_RESTART_GUARD", "1").strip().lower() \
    not in ("0", "false", "no", "off")
ARMED_FILE = os.environ.get("UAV_ARMED_FILE",
                            "/home/zf/uavcontrol/logs/armed")

# ---- 控制通道鉴权（ARCH-06）：空=不限制，空 token=不鉴权 ----
CTRL_TOKEN = os.environ.get("UAV_CTRL_TOKEN", "").strip()
# S-2：真机默认 fail-closed——必须配置 UAV_CTRL_ALLOW 或 UAV_CTRL_TOKEN
# 才启动 8765 控制监听；两者都空则拒绝开放控制口。
# 受控试验/回环调试可显式设 UAV_REQUIRE_AUTH=0 放开（不推荐用于实机）。
REQUIRE_AUTH = os.environ.get("UAV_REQUIRE_AUTH", "1").strip().lower() \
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
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_LOOP, 1)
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


def _sei_nalu(ts_ns):
    """构造携带采集时刻的 SEI NALU（不含起始码）。

    payload = UUID(16) + ASCII 十进制纳秒；payload_type=5，单字节长度。
    末尾 0x80 为 RBSP trailing bits。全部字节 ≥0x30（无 0x00），
    不触发 H.264 的 0x000001 竞争序列，无需 emulation prevention。
    """
    payload = SEI_UUID + str(int(ts_ns)).encode("ascii")
    if len(payload) >= 0xFF:
        return b""
    return b"\x06\x05" + bytes([len(payload)]) + payload + b"\x80"


def _send_frame(sock, nalus, group, port):
    """把一组 NALU 拼成一帧 Annex-B（4 字节起始码 + NALU）作为一个 UDP 报文发送。

    SEI 时间戳插在首个 VCL NALU（IDR/non-IDR）之前，符合访问单元顺序
    （SPS/PPS 之后、slice 之前）。单帧超 PKT_MAX 返回 False（丢该帧）；
    socket 层的 OSError 直接抛出，由发送线程外层重建 socket（ARCH-04）。"""
    prefix_nalus = list(nalus)
    if SEI_TS_ENABLE and A_TS_Q:
        ts_ns = A_TS_Q.popleft()
        sei = _sei_nalu(ts_ns)
        if sei:
            for i, n in enumerate(prefix_nalus):
                if nal_type(n) in (NAL_SLICE_NON_IDR, NAL_SLICE_IDR):
                    prefix_nalus.insert(i, sei)
                    break
    frame_bytes = b"".join(b"\x00\x00\x00\x01" + n for n in prefix_nalus)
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


def jpeg_needed(mono=None):
    """是否有 JPEG 消费者：仅 /stream 客户端（2026-12-07 B 路组播退役）。"""
    mono = time.monotonic() if mono is None else mono
    return mono - STATE["last_stream_client"] < CLIENT_GRACE_S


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

    返回 (accepted, reason)。默认重投影 2.0 px / 连续 2 帧确认；
    跳变门禁（0.3m/20°）始终生效。
    """
    if REPROJ_MAX > 0 and reproj > REPROJ_MAX:
        return False, "reproj"

    st = POSE_STATE.setdefault(int(tag_id), {
        "pos": None, "theta": None, "hits": 0, "last_ts": 0.0})
    if now - st["last_ts"] > 0.5:
        # 超过 0.5s 没有"非跳变"检测（目标丢失/连续跳变）：旧基线已失效，
        # 必须连 pos/theta 一起清空，否则新位置永远与旧基线比较、被 jump
        # 门禁无限拒绝，视觉跟踪再也回不来（2026-12-09 功能审查）。
        st["hits"] = 0
        st["pos"] = None
        st["theta"] = None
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


# ---------------- 双码互验 / 质量评分 / EKF（方案 A+B） ----------------

def _wrap_pi(a):
    while a > math.pi:
        a -= 2.0 * math.pi
    while a < -math.pi:
        a += 2.0 * math.pi
    return a


def _quality_score(reproj, edge_cv, temporal, source="standard"):
    """0..1 质量分：重投影、四边一致性、时间残差；嵌套命中略加分。"""
    s = 1.0 / (1.0 + max(0.0, float(reproj)))
    s *= 1.0 / (1.0 + 2.0 * max(0.0, float(edge_cv)))
    if temporal is not None:
        s *= 1.0 / (1.0 + max(0.0, float(temporal)) / 0.15)
    if source == "nested":
        s = min(1.0, s * 1.10)
    return max(0.0, min(1.0, s))


def _health_update(tag_id, good):
    """方案 A：连续好/坏帧迟滞；返回该码当前是否可用。"""
    with LOCK_HEALTH:
        st = TAG_HEALTH.setdefault(int(tag_id), {
            "bad": False, "bad_n": 0, "good_n": 0})
        if good:
            st["good_n"] += 1
            st["bad_n"] = 0
            if st["bad"] and st["good_n"] >= FUSION_GOOD_FRAMES:
                st["bad"] = False
        else:
            st["bad_n"] += 1
            st["good_n"] = 0
            if st["bad_n"] >= FUSION_BAD_FRAMES:
                st["bad"] = True
        return not st["bad"]


def _health_bad(tag_id):
    with LOCK_HEALTH:
        st = TAG_HEALTH.get(int(tag_id))
        return bool(st and st["bad"])


def _cross_tag_ok(cb, cs, mb, ms):
    """同心双码几何一致性：中心差 + 视觉边长比。返回 (ok, d, ratio)。"""
    d = float(np.linalg.norm(np.asarray(cb[0], float)
                             - np.asarray(cs[0], float)))
    rng = 0.5 * (float(cb[1]) + float(cs[1]))
    tol_d = FUSION_XY_TOL_BASE + FUSION_XY_TOL_RANGE * max(0.0, rng)
    ratio = float(mb.get("side", 0.0)) / max(1e-6, float(ms.get("side", 0.0)))
    expect = TAG_SIZE_BIG / max(1e-6, TAG_SIZE_SMALL)
    ratio_ok = abs(ratio - expect) <= FUSION_RATIO_TOL * expect
    return (d <= tol_d and ratio_ok), d, ratio


def _fuse_measurements(cb, cs, mb, ms):
    """按质量/重投影加权融合两个码，返回 pos/rng/theta/score/sigma_xy。"""
    def sigma(meta):
        return 0.02 + 0.01 * max(0.0, float(meta.get("reproj", 0.0)))

    wb = max(1e-3, float(mb.get("score", 0.0))) / (sigma(mb) ** 2)
    ws = max(1e-3, float(ms.get("score", 0.0))) / (sigma(ms) ** 2)
    # 轻度距离先验：远距偏向大码、近距偏向小码，但不再是硬切换。
    if float(cb[1]) > TAG_SWITCH_ALT:
        wb *= 1.25
    if float(cs[1]) <= TAG_SWITCH_ALT:
        ws *= 1.25
    pb = np.asarray(cb[0], float)
    ps = np.asarray(cs[0], float)
    pos = (wb * pb + ws * ps) / (wb + ws)
    rng = (wb * cb[1] + ws * cs[1]) / (wb + ws)
    tb, ts = float(cb[2]), float(cs[2])
    theta = math.atan2(wb * math.sin(tb) + ws * math.sin(ts),
                       wb * math.cos(tb) + ws * math.cos(ts))
    score = 1.0 - (1.0 - mb.get("score", 0.0)) * \
        (1.0 - ms.get("score", 0.0))
    return pos, float(rng), theta, score, math.sqrt(1.0 / (wb + ws))


class VisionEKF:
    """方案 B：7 维常速度 EKF（位置/速度/θ_tag），带新息门限。"""

    def __init__(self):
        self.x = np.zeros(7, dtype=float)
        self.P = np.eye(7, dtype=float)
        self.last_t = None
        self.reject_n = 0

    def reset(self, pos, theta):
        self.x = np.zeros(7, dtype=float)
        self.x[:3] = np.asarray(pos, float)
        self.x[6] = float(theta)
        self.P = np.eye(7, dtype=float)
        self.P[:3, :3] *= 0.05
        self.P[3:, 3:] *= 0.5
        self.last_t = None
        self.reject_n = 0

    def _predict(self, dt):
        F = np.eye(7)
        F[0, 3] = F[1, 4] = F[2, 5] = dt
        q = np.array([0.002, 0.002, 0.002,
                      0.05, 0.05, 0.05, 0.002]) * max(dt, 0.02)
        self.x = F @ self.x
        self.P = F @ self.P @ F.T + np.diag(q)

    def _out(self):
        pos = self.x[:3].copy()
        rng = float(np.linalg.norm(pos - CAM_OFFSET_FRD))
        return pos, max(0.0, rng), float(self.x[6])

    def update(self, pos, theta, sigma_xy, sigma_z, sigma_th, now):
        """返回 (输出, accepted)。连续 3 次被门限拒绝则重置到测量。"""
        pos = np.asarray(pos, float)
        if self.last_t is None or now - self.last_t > FUSION_RESET_S:
            self.reset(pos, theta)
            self.last_t = now
            return self._out(), True
        # 机体系随偏航旋转：用 θ_tag 变化先把状态/协方差转到新机体系，
        # 否则无人机原地转向时 EKF 会把"正确旋转"当成跳变而滞后。
        dth = _wrap_pi(theta - self.x[6])
        if abs(dth) > 0.6:
            self.reset(pos, theta)
            self.last_t = now
            return self._out(), True
        if FUSION_YAW_COMP and abs(dth) > 0.02:
            # 机体系旋转 -ψ 时 θ_tag 变化 dth=-ψ；把旧状态按 +dth 转到新机体系。
            c, s = math.cos(dth), math.sin(dth)
            Rc = np.eye(7)
            Rc[0, 0] = Rc[1, 1] = c
            Rc[0, 1], Rc[1, 0] = -s, s
            Rc[3, 3] = Rc[4, 4] = c
            Rc[3, 4], Rc[4, 3] = -s, s
            self.x = Rc @ self.x
            self.P = Rc @ self.P @ Rc.T
        dt = max(1e-3, now - self.last_t)
        self._predict(dt)
        self.last_t = now
        z = np.array([pos[0], pos[1], pos[2], theta], float)
        H = np.zeros((4, 7))
        H[0, 0] = H[1, 1] = H[2, 2] = H[3, 6] = 1.0
        R = np.diag([sigma_xy ** 2, sigma_xy ** 2,
                     sigma_z ** 2, sigma_th ** 2])
        nu = z - H @ self.x
        nu[3] = _wrap_pi(nu[3])
        S = H @ self.P @ H.T + R
        try:
            d2 = float(nu @ np.linalg.solve(S, nu))
        except Exception:
            d2 = 1e9
        if d2 > FUSION_GATE_CHI2:
            self.reject_n += 1
            if self.reject_n >= 3:
                self.reset(pos, theta)
                self.last_t = now
                return self._out(), True
            return self._out(), False
        self.reject_n = 0
        K = self.P @ H.T @ np.linalg.inv(S)
        self.x = self.x + K @ nu
        self.x[6] = _wrap_pi(self.x[6])
        self.P = (np.eye(7) - K @ H) @ self.P
        return self._out(), True

    def predict_only(self, now):
        if self.last_t is None:
            return self._out()
        dt = now - self.last_t
        if dt > 0:
            self._predict(dt)
            self.last_t = now
        return self._out()


FUSION_EKF = VisionEKF()
FUSION_STATE = {"last_meas_ts": 0.0}


def _fusion_read(cands, cand_meta, now, max_age=0.6, ref_pos=None,
                 prior_trusted=False):
    """方案 A：双码新鲜度/健康/互验/加权融合。

    两码都在 FUSION_FRESH_S 内才做互验。先验只有在双码曾经一致过
    （fusion_trust_ts 新鲜）时才用于判定谁漂了；否则先验可能已被
    唯一可见的污染码带偏。此时按 FUSION_TRUST_POLICY 处理：
    range 近地优先小码，hover 丢帧悬停；绝不把新出现的健康码判坏。
    返回 (pos, rng, theta, tag, score, sigma_xy)；无可用码返回 None。
    """
    entries = {}
    for tid in (TAG_BIG_ID, TAG_SMALL_ID):
        if tid not in cands:
            continue
        m = cand_meta.get(tid, {})
        age = now - m.get("ts", 0.0)
        if age > max_age:
            continue
        if _health_bad(tid):
            continue
        entries[tid] = (m, age)
    if not entries:
        return None

    both = (TAG_BIG_ID in entries and TAG_SMALL_ID in entries
            and entries[TAG_BIG_ID][1] <= FUSION_FRESH_S
            and entries[TAG_SMALL_ID][1] <= FUSION_FRESH_S)
    if both:
        mb = entries[TAG_BIG_ID][0]
        ms = entries[TAG_SMALL_ID][0]
        cb, cs = cands[TAG_BIG_ID], cands[TAG_SMALL_ID]
        ok, d, ratio = _cross_tag_ok(cb, cs, mb, ms)
        if not ok:
            # 不一致：只有"双码曾一致"的先验才可信；否则先验可能已被
            # 高空唯一可见的污染码带偏，新出现的另一码不能立即判坏。
            score_b = float(mb.get("score", 0.0))
            score_s = float(ms.get("score", 0.0))
            with LOCK_STATS:
                STATE["fusion_rejects"] = STATE.get("fusion_rejects", 0) + 1
                unresolved = STATE.get("fusion_unresolved", 0) + 1
                STATE["fusion_unresolved"] = unresolved
                rejects = STATE["fusion_rejects"]
            chosen = None
            if prior_trusted:
                if ref_pos is not None:
                    db = float(np.linalg.norm(
                        np.asarray(cb[0], float)
                        - np.asarray(ref_pos, float)))
                    ds = float(np.linalg.norm(
                        np.asarray(cs[0], float)
                        - np.asarray(ref_pos, float)))
                    tol_ref = max(
                        0.5, 0.2 * 0.5 * (float(cb[1]) + float(cs[1])))
                    if min(db, ds) <= tol_ref:
                        chosen = TAG_BIG_ID if db <= ds else TAG_SMALL_ID
                if chosen is None and abs(score_b - score_s) >= 0.15:
                    chosen = TAG_BIG_ID if score_b > score_s else TAG_SMALL_ID
            elif FUSION_TRUST_POLICY == "range":
                # 领域先验：近地小码是精密码，大码在外圈更易被污染。
                # 用少量迟滞避免 5 m 边界大小码来回跳。远近判定用两码
                # 斜距均值：任一码尺度被污染时比单点参考更稳。
                # entries 已在入口过滤坏码，无需再查健康码。
                rng_ref = 0.5 * (float(cb[1]) + float(cs[1]))
                chosen = (TAG_SMALL_ID
                          if rng_ref <= TAG_SWITCH_ALT + FUSION_SWITCH_HYST
                          else TAG_BIG_ID)
            elif (unresolved >= FUSION_UNRESOLVED_FRAMES
                    and abs(score_b - score_s) >= 0.25):
                # 先验未确认，只有质量差距足够大才敢选
                chosen = TAG_BIG_ID if score_b > score_s else TAG_SMALL_ID
            if chosen is None:
                if rejects % 50 == 1:
                    log("[fusion] 双码不一致 d=%.3f ratio=%.2f，先验%s，"
                        "本帧丢弃" % (d, ratio,
                                      "已确认" if prior_trusted else "未确认"))
                return None
            other = (TAG_SMALL_ID if chosen == TAG_BIG_ID else TAG_BIG_ID)
            _health_update(other, False)
            if rejects % 50 == 1:
                log("[fusion] 双码不一致 d=%.3f ratio=%.2f，选 id%d"
                    % (d, ratio, chosen))
            m = entries[chosen][0]
            pos, rng, theta = cands[chosen]
            return (pos, rng, theta,
                    "big" if chosen == TAG_BIG_ID else "small",
                    m.get("score", 0.0),
                    0.02 + 0.01 * max(0.0, float(m.get("reproj", 0.0))))
        pos, rng, theta, score, sigma = _fuse_measurements(cb, cs, mb, ms)
        with LOCK_STATS:
            STATE["fusion_hits"] = STATE.get("fusion_hits", 0) + 1
            # 双码一致 -> 建立/刷新先验可信窗口
            STATE["fusion_trust_ts"] = now
            STATE["fusion_unresolved"] = 0
        # 控制/UI 显示主导码；融合本身由 fusion_hits/tag_score 诊断体现。
        label = ("big" if mb.get("score", 0.0) >= ms.get("score", 0.0)
                 else "small")
        return pos, rng, theta, label, score, sigma

    # 只有一个码可用：选最新鲜的那个；单码不建立"双码一致"可信窗口
    tid = min(entries, key=lambda k: entries[k][1])
    with LOCK_STATS:
        STATE["fusion_unresolved"] = 0
    m = entries[tid][0]
    pos, rng, theta = cands[tid]
    return (pos, rng, theta, "big" if tid == TAG_BIG_ID else "small",
            m.get("score", 0.0),
            0.02 + 0.01 * max(0.0, float(m.get("reproj", 0.0))))


# ---------------- 嵌套大码读取器（v2.4 移植） ----------------
def _order_quad(ap):
    """四点多边形排序为 [TL, TR, BR, BL]（图像坐标）。"""
    pts = ap.reshape(-1, 2).astype(np.float32)
    s = pts.sum(axis=1)
    d = pts[:, 1] - pts[:, 0]
    return np.array([pts[np.argmin(s)], pts[np.argmin(d)],
                     pts[np.argmax(s)], pts[np.argmax(d)]], dtype=np.float32)


def _nest_read_bits(gray, quad):
    """透视展开 8x8，Otsu 二值化，采样内部 6x6 数据位（1=黑）。"""
    dst = np.array([[0, 0], [799, 0], [799, 799], [0, 799]], np.float32)
    m = cv2.getPerspectiveTransform(quad, dst)
    warp = cv2.warpPerspective(gray, m, (800, 800))
    _, bw = cv2.threshold(warp, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    cell = 100
    bits = np.zeros((6, 6), np.int32)
    for r in range(6):
        for c in range(6):
            y0 = (r + 1) * cell + cell // 4
            x0 = (c + 1) * cell + cell // 4
            patch = bw[y0:y0 + cell // 2, x0:x0 + cell // 2]
            bits[r, c] = 1 if patch.mean() < 128 else 0
    return bits


def _nest_quiet_ok(gray, quad, side):
    """黑框外一圈应为浅色 quiet zone：四边中点外扩采样，至少 3 边为浅色。"""
    h, w = gray.shape
    center = quad.mean(axis=0)
    vals = []
    for i in range(4):
        p0, p1 = quad[i], quad[(i + 1) % 4]
        mid = (p0 + p1) / 2.0
        edge = p1 - p0
        n = np.array([-edge[1], edge[0]], np.float32)
        norm = float(np.linalg.norm(n))
        if norm < 1e-6:
            return False
        n /= norm
        # 法向必须指向远离 quad 中心（黑框外侧）
        if float(np.dot(n, center - mid)) > 0:
            n = -n
        p = mid + n * (side / 16.0)
        x, y = int(round(p[0])), int(round(p[1]))
        if x < 0 or y < 0 or x >= w or y >= h:
            return False
        patch = gray[max(0, y - 2):y + 3, max(0, x - 2):x + 3]
        if patch.size == 0:
            return False
        vals.append(float(patch.mean()))
    return sum(1 for v in vals if v > 110) >= 3


def nested_big_quad(gray, max_area_ratio=0.9):
    """嵌套感知大码读取器：外圈 32 位与大码真值零差异匹配。

    中心 2x2 被内嵌小码污染，NEST_MASK 将其排除；支持四个旋转方向。
    为防止把任意方形当目标，额外校验：四边比例、对角线比、黑框外
    quiet zone 亮度，并做角点亚像素精化。
    返回 [TL,TR,BR,BL] 角点（float32）或 None。
    """
    if not NESTED or not BIG_SIG:
        return None
    h, w = gray.shape
    frame_area = h * w
    bw = cv2.adaptiveThreshold(gray, 255, cv2.ADAPTIVE_THRESH_MEAN_C,
                               cv2.THRESH_BINARY_INV, 51, 7)
    cnts, _ = cv2.findContours(bw, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)
    best, best_a = None, 0.0
    for c in cnts:
        a = cv2.contourArea(c)
        if a < NEST_MIN_AREA_PX or a <= best_a or a > max_area_ratio * frame_area:
            continue
        ap = cv2.approxPolyDP(c, 0.02 * cv2.arcLength(c, True), True)
        if len(ap) != 4 or not cv2.isContourConvex(ap):
            continue
        quad = _order_quad(ap)
        e = [float(np.linalg.norm(quad[i] - quad[(i + 1) % 4])) for i in range(4)]
        if min(e) < 8 or max(e) / max(min(e), 1e-6) > NEST_QUAD_RATIO:
            continue
        # 正方形对角线应接近相等；菱形/梯形不接收
        d1 = float(np.linalg.norm(quad[0] - quad[2]))
        d2 = float(np.linalg.norm(quad[1] - quad[3]))
        if min(d1, d2) < 8 or abs(d1 - d2) / max(d1, d2) > 0.35:
            continue
        # 角点亚像素精化（失败则沿用轮廓角点）
        try:
            quad = cv2.cornerSubPix(
                gray, quad.reshape(-1, 1, 2), (5, 5), (-1, -1),
                (cv2.TERM_CRITERIA_EPS + cv2.TERM_CRITERIA_MAX_ITER,
                 20, 0.05)).reshape(4, 2)
        except Exception:
            pass
        side = float(np.mean(
            [np.linalg.norm(quad[i] - quad[(i + 1) % 4]) for i in range(4)]))
        if not _nest_quiet_ok(gray, quad, side):
            continue
        bits = _nest_read_bits(gray, quad)
        for sig in BIG_SIG:
            if int(((bits != sig) * NEST_MASK).sum()) == 0:
                best, best_a = quad, a
                break
    return best


def nested_big_quad_roi(gray, box):
    """ROI 跟踪扫描：只在上帧大码位置附近找，连续丢失后再全帧扫。

    box=(cx, cy, half)。命中返回全帧坐标角点，否则 None。
    """
    cx, cy, half = box
    h, w = gray.shape
    x0 = max(int(cx - half), 0)
    y0 = max(int(cy - half), 0)
    x1 = min(int(cx + half), w)
    y1 = min(int(cy + half), h)
    if x1 - x0 < 40 or y1 - y0 < 40:
        return None
    q = nested_big_quad(gray[y0:y1, x0:x1])
    if q is None:
        return None
    return q + np.array([x0, y0], dtype=np.float32)


# ---------------- 共享状态（唯一机制：原地更新，禁止重新绑定容器） ----------------
STATE = {
    "mode": "vision",                 # vision | observe
    "gray": None,                     # 最新灰度帧（检测线程取走后置 None）
    "result": ([], 0.0),              # ([ (corners,id,(rvec,tvec)) ], 时间戳)
    "jpeg": None,                     # 最新 JPEG 字节（带标注）
    "jpeg_id": 0,                     # JPEG 版本号, 每产一帧新图自增
    "raw_jpeg": None,                 # 最新原始画面 JPEG（无标注，/raw 用）
    "raw_id": 0,                      # 原始 JPEG 版本号
    "jpeg_ts": 0.0,                   # 上次标注 JPEG 编码的 monotonic 时刻
    "raw_ts": 0.0,                    # 上次原始 JPEG 编码时刻
    "last_stream_client": 0.0,        # /stream 客户端最近一次活跃时刻
    "last_raw_client": 0.0,           # /raw 客户端最近一次活跃时刻
    "profile": "vision",              # 资源档 task|observe|vision（PERF-06）
    "temp_c": None,                   # SoC 温度 °C（PERF-03，None=读不到）
    "detect_hz_cur": 0.0,             # 当前生效的检测档 Hz（PERF-03）
    "cands": {},                      # {tag_id: (pos_body, range, theta_tag)}
    "cand_ts": 0.0,                   # 候选结果的 monotonic 时刻
    "alt": 0.0,                       # 飞控相对高度（Mission 更新，显示用）
    "fps": 0.0, "det_ms": 0.0, "det_hz": 0.0,
    "reproj_px": 0.0,                 # 最近一次被接受的 4 角点重投影 RMSE
    "gate_rejects": 0,                # 位姿门禁累计拒帧数（诊断用）
    "tag_used": "",                   # 最近控制选用的码：big/small/fused
    "tag_score": 0.0,                 # 最近选用码的质量分 0..1
    "fusion_hits": 0,                 # 双码一致并融合的帧数
    "fusion_rejects": 0,              # 双码不一致的帧数
    "fusion_unresolved": 0,           # 先验未确认时连续不一致帧数
    "fusion_trust_ts": 0.0,           # 最近一次双码一致的 monotonic 时间
    "big_scan": False,                # 本帧是否运行嵌套大码扫描（/status 诊断）
    "nested_hit": False,              # 本帧嵌套读取器是否命中（/status 诊断）
}
LOCK_MODE = threading.Lock()
LOCK_GRAY = threading.Lock()
LOCK_RES = threading.Lock()
LOCK_JPEG = threading.Lock()
LOCK_STATS = threading.Lock()
# S-1：位姿门禁/候选元数据与 STATE 结果共用同一把锁做原子快照
# （2026-12-23 审查：原先跨 LOCK_RES/LOCK_POSE 两锁读，检测线程每帧清空
# CAND_META 时会出现"cands 新鲜但 meta 为空"的撕裂）
LOCK_POSE = LOCK_RES
POSE_STATE = {}          # {tag_id: {pos, theta, hits, last_ts}}
CAND_META = {}           # {tag_id: {ts, reproj, score, side, source}}
# 方案 A：每个码的连续好/坏帧计数，用于污染迟滞（坏 5 帧标记，恢复 10 帧）
LOCK_HEALTH = threading.Lock()
TAG_HEALTH = {}          # {tag_id: {bad, bad_n, good_n}}

# 资源档 → 模式映射（PERF-06）：task=任务期（检测开），observe=待机，vision=识别
PROFILES = {"task": "vision", "vision": "vision", "observe": "observe"}

# 温度/末端锁定状态（原地更新，不加锁：只做布尔/浮点单值读写）
THERMAL_STATE = {"hot": False}

# 任务期 Fc 实例（供 STATUSTEXT 提示复用同一条链路；无任务时为 None）
FC_ACTIVE = [None]

# Mission 阶段（PERF-03 末端判定 / 8765 广播；Mission 内原地更新）
MISSION = {"running": False, "phase": "IDLE", "gen": 0}

# 末端阶段白名单：这些阶段禁止降检测档，也不降分辨率
TERMINAL_PHASES = ("DESCEND", "DESCEND_BLIND", "CORRECT", "TERMINAL", "LAND")

# RC 接管检测只在这些"本机在发速度目标"的阶段生效（RTL/起飞段由模式守卫处理）
# 含 HOVER/LOST/REACQ：丢标悬停/重捕时本机仍可能发速度或悬停，人工接管必须可感知
RC_TAKEOVER_PHASES = ("ALIGN", "DESCEND", "DESCEND_BLIND", "CORRECT",
                      "TERMINAL", "HOVER", "LOST", "REACQ")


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
        # 最后一次 DONE 结论文本：重连时随 PHASE 一起补发，避免 UI 只看到
        # "完成"却丢掉入槽偏差结论（任务可能在断线期间结束）。
        self.last_done = ""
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

    def _send_phase(self, c):
        """向单个客户端补发当前阶段：重连后立即同步，避免 UI 停在旧阶段。"""
        tag_suffix = (" TAG %s" % self.tag) if self.tag else ""
        line = "PHASE %s ALT %.2f ERR %.2f RANGE %.2f%s\n" % (
            self.state["phase"], self.state["alt"], self.state["err"],
            self.state["range"], tag_suffix)
        try:
            c.sendall(line.encode())
            if self.state["phase"] == "DONE" and self.last_done:
                c.sendall(("DONE %s\n" % self.last_done).encode())
        except Exception:
            pass

    def _recv(self, c):
        buf = b""
        authed = not CTRL_TOKEN
        if authed:
            # 任务可能在断线期间已结束（DONE 广播没收到）；连接即补发当前
            # 阶段，否则 PlanMap 会一直停在最后一次 PHASE（如"对准"）。
            self._send_phase(c)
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
                            # 鉴权通过后补发当前阶段（连接时未鉴权不发）
                            self._send_phase(c)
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
        # COM-01：控制环每轮都会 broadcast。绝不能在持锁状态下对半开/不读
        # 数据的客户端做阻塞 sendall——先复制客户端列表并释放锁，再逐个
        # 只对 50 ms 内可写的 socket 发送；不可写直接判死并关闭，让 GCS
        # 收到 FIN 后重连，而不是把视觉制导线程卡住最长 30 s。
        with self.lock:
            clients = list(self.clients)
        dead = []
        for c in clients:
            try:
                _, writable, _ = select.select([], [c], [], 0.05)
                if not writable:
                    raise OSError("send buffer not writable")
                c.sendall(data)
            except Exception:
                dead.append(c)
        if dead:
            with self.lock:
                for c in dead:
                    try:
                        c.close()
                    except Exception:
                        pass
                    if c in self.clients:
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
LAND_ALT = _env_num("UAV_LAND_ALT", "0.30", float, 0.05, 10.0)  # 切 LAND 高度（真机 0.30）
TERMINAL_ALT = _env_num("UAV_TERMINAL_ALT", "1.2", float, 0.05, 50.0)
BLIND_LAND_ALT = _env_num("UAV_BLIND_LAND_ALT", "0.5", float, 0.05, 50.0)  # 盲降门限
# 盲降 LAND 横向门限（0.25 是"允许无视觉收尾"的合格线，严于 LAND_GATE_ERR）；
# 盲降下降段同样受 BLIND_DESCEND_ERR 约束，超过则走重捕而不是带误差下冲。
BLIND_LAND_ERR = _env_num("UAV_BLIND_LAND_ERR", "0.25", float, 0.01, 50.0)
BLIND_DESCEND_ERR = _env_num("UAV_BLIND_DESCEND_ERR", "0.5", float, 0.01, 50.0)
TERMINAL_VZ = 0.15          # 末端下降更慢，增加视觉修正帧数
TERMINAL_VMAX = 0.4         # 末端横移限速收紧，减少过冲
TERMINAL_KP = 0.8
TERMINAL_KP_FINE = 1.8
TERMINAL_FINE_ERR = 0.1
CORRECT_TOL = 0.5
REACQ_MAX = 2
LAND_ERR_MAX = _env_num("UAV_LAND_ERR_MAX", "0.25", float, 0.01, 50.0)  # 入槽合格线
# P0 安全门禁（DEC-01/DEC-03）：未收敛不切 LAND，高度陈旧即悬停。
# 0.25 m 是质量合格线；0.50 m 是"允许就地 LAND"的安全门限，可用环境变量调整。
LAND_GATE_ERR = _env_num("UAV_LAND_GATE_ERR", "0.50", float, 0.01, 50.0)
LAND_POSE_STALE_S = _env_num("UAV_LAND_POSE_STALE_S", "1.0", float, 0.05, 60.0)
ALIGN_MAX_ERR = _env_num("UAV_ALIGN_MAX_ERR", "1.0", float, 0.01, 50.0)
ALT_STALE_S = _env_num("UAV_ALT_STALE_S", "1.0", float, 0.05, 60.0)
ALT_STALE_ABORT_S = _env_num("UAV_ALT_STALE_ABORT_S", "5.0", float, 0.1, 600.0)
# EXE-01：独立监督线程。控制阶段 setpoint 停发 >1s 发零速，>3s 收尾。
WATCHDOG_ON = os.environ.get("UAV_WATCHDOG", "1").strip().lower() \
    not in ("0", "false", "no", "off")
WATCHDOG_ZERO_S = _env_num("UAV_WATCHDOG_ZERO_S", "1.0", float, 0.1, 60.0)
WATCHDOG_SAFE_S = _env_num("UAV_WATCHDOG_SAFE_S", "3.0", float, 0.2, 120.0)
WATCHDOG_PHASES = {"ALIGN", "DESCEND", "CORRECT", "TERMINAL",
                   "DESCEND_BLIND", "REACQ", "HOVER", "LOST"}
# DEC-05/EXE-06：中止分层。auto=高空 RTL、低空 LAND；可强制 land/rtl。
ABORT_MODE = os.environ.get("UAV_ABORT_MODE", "auto").strip().lower()
ABORT_RTL_ALT = _env_num("UAV_ABORT_RTL_ALT", "8.0", float, 0.5, 500.0)
YAW_KP = 1.2
YAW_MAX = 0.6
YAW_TRACK_MAX = 0.4
YAW_TOL = 0.09
RETURN_ALT = 15.0
RETURN_TOL = 2.0
RETURN_TIMEOUT = 150.0
MAV_CONN = os.environ.get("UAV_MAV_CONN", "udp:127.0.0.1:14560")
# COM-04：可选 MAVLink 签名。启用后伴飞端所有包带签名，防注入/伪造；
# 必须与飞控及地面站使用同一 32 字节密钥（SIGNING_REQUIRE 由飞控侧决定）。
MAV_SIGN_KEY = os.environ.get("UAV_MAVLINK_KEY", "").strip()

# MISSION / ABORT_EVT 在共享状态区定义（PERF-03/ARCH-07 需提前引用）
ABORT_EVT = threading.Event()


class Fc:
    """pymavlink 封装：模式/解锁/起飞/位置与速度目标（与仿真同构）。"""

    def __init__(self):
        if not HAVE_PYMAVLINK:
            raise RuntimeError("未安装 pymavlink（apt install python3-pymavlink）")
        self.mav = mavutil.mavlink_connection(MAV_CONN)
        if MAV_SIGN_KEY:
            try:
                key = bytes.fromhex(MAV_SIGN_KEY)
                if len(key) != 32:
                    raise ValueError("密钥必须为 64 个 hex 字符（32 字节）")
                self.mav.setup_signing(key, sign_outgoing=True)
                log("MAVLink signing 已启用")
            except Exception as e:
                raise RuntimeError(f"MAVLink signing 配置失败: {e}")
        # 等飞控心跳：分片轮询以便响应操作员 ABORT（原 wait_heartbeat(20)
        # 最长 20s 不可打断，且不区分 GCS 心跳）
        hb = None
        t0 = time.time()
        while time.time() - t0 < 20:
            if ABORT_EVT.is_set():
                raise RuntimeError("操作员中止（等待飞控心跳）")
            m = self.mav.recv_match(type="HEARTBEAT", blocking=True,
                                    timeout=0.5)
            if self._is_fc_heartbeat(m):
                hb = m
                break
        if hb is None:
            raise RuntimeError(f"未收到飞控心跳（{MAV_CONN}）")
        # 只记飞控心跳：总线上还混着 PlanMap/GCS 的 255 心跳（armed=0、
        # autopilot=INVALID），不过滤会让 armed()/mode_num() 随机误判。
        self._fc_hb = None
        self._fc_hb_ts = None
        # 显式锁定飞控来源，避免 target_system 被 GCS 心跳（255）污染
        t0 = time.time()
        while time.time() - t0 < 5.0:
            m = self.mav.recv_match(type="HEARTBEAT", blocking=True,
                                    timeout=0.5)
            if self._is_fc_heartbeat(m):
                self.mav.target_system = m.get_srcSystem()
                self.mav.target_component = m.get_srcComponent()
                self._fc_hb = m
                self._fc_hb_ts = time.time()
                break
        self.mav.mav.request_data_stream_send(
            self.mav.target_system, self.mav.target_component, 0, 20, 1)

    # ---- 链路/模式看门狗（任务中每拍检查）----
    def _is_fc_heartbeat(self, m):
        return (m is not None
                and m.get_type() == "HEARTBEAT"
                and m.autopilot != mavutil.mavlink.MAV_AUTOPILOT_INVALID)

    def heartbeat_age(self):
        """距最后一个飞控心跳的秒数；只认飞控（非 GCS）心跳。

        注意：任务循环里的 alt()/ned() 也在收消息，HEARTBEAT 会被它们
        解析进 mav.messages 而不经过本方法的 recv_match；所以必须同时看
        messages 里的最后一条心跳，否则会误报链路丢失。
        """
        now = time.time()
        while True:
            m = self.mav.recv_match(type="HEARTBEAT", blocking=False)
            if m is None:
                break
            if self._is_fc_heartbeat(m):
                self._fc_hb = m
                self._fc_hb_ts = now
        ts = self._fc_hb_ts or 0.0
        hb = self.mav.messages.get("HEARTBEAT")
        if self._is_fc_heartbeat(hb):
            self._fc_hb = hb
            ts = max(ts, getattr(hb, "_timestamp", 0.0))
            self._fc_hb_ts = ts
        if ts <= 0.0:
            return 999.0
        return max(0.0, now - ts)

    def mode_num(self):
        hb = self._fc_hb
        if hb is None or not self._is_fc_heartbeat(hb):
            cand = self.mav.messages.get("HEARTBEAT")
            if self._is_fc_heartbeat(cand):
                hb = cand
        return None if hb is None else int(hb.custom_mode)

    def mode_num_of(self, name):
        return (self.mav.mode_mapping() or {}).get(name)

    def mode_name(self):
        num = self.mode_num()
        for name, value in (self.mav.mode_mapping() or {}).items():
            if value == num:
                return name
        return "?" if num is None else str(num)

    def set_mode(self, name, retries=5, stop_check=None):
        m = self.mav.mode_mapping()
        if name not in m:
            return False
        for _ in range(retries):
            if stop_check is not None and stop_check():
                return False
            self.mav.set_mode(m[name])
            for _ in range(20):
                if stop_check is not None and stop_check():
                    return False
                hb = self.mav.recv_match(type="HEARTBEAT", blocking=True,
                                         timeout=0.25)
                if hb and hb.custom_mode == m[name]:
                    log(f"模式 -> {name}")
                    return True
            if stop_check is not None and stop_check():
                return False
            time.sleep(0.5)
        return False

    def request_mode(self, name):
        """只发模式切换请求，不等 ACK（供监督线程使用，避免并发 recv）。"""
        m = self.mav.mode_mapping() or {}
        if name not in m:
            return False
        try:
            self.mav.mav.set_mode_send(
                self.mav.target_system,
                mavutil.mavlink.MAV_MODE_FLAG_CUSTOM_MODE_ENABLED, m[name])
            return True
        except Exception:
            return False

    def param(self, name, timeout=1.5):
        """读一个飞控参数；超时/不存在返回 None（EXE-03 航前校验）。"""
        try:
            self.mav.mav.param_request_read_send(
                self.mav.target_system, self.mav.target_component,
                name.encode(), -1)
        except Exception:
            return None
        t0 = time.time()
        while time.time() - t0 < timeout:
            m = self.mav.recv_match(type="PARAM_VALUE", blocking=True,
                                    timeout=0.5)
            if m is None:
                continue
            pid = m.param_id
            if isinstance(pid, bytes):
                pid = pid.decode(errors="ignore")
            if pid.strip("\x00") == name:
                return float(m.param_value)
        return None

    def statustext(self, text, sev=6):
        try:
            self.mav.mav.statustext_send(sev, text.encode()[:50])
        except Exception:
            pass

    def alt(self, timeout=0.4):
        m = self.mav.recv_match(type="GLOBAL_POSITION_INT", blocking=True,
                                timeout=timeout)
        return m.relative_alt / 1000.0 if m else None

    def alt_cached(self, max_age=ALT_STALE_S):
        """DEC-04：读 latest-value 缓存，控制环不再阻塞等高度。"""
        m = self.mav.messages.get("GLOBAL_POSITION_INT")
        if m is None:
            return None
        ts = getattr(m, "_timestamp", None)
        if ts is None or time.time() - ts > max_age:
            return None
        return m.relative_alt / 1000.0

    def landed_state(self, max_age=2.0):
        """EXTENDED_SYS_STATE.landed_state（1=ON_GROUND）；不新鲜返回 None。"""
        m = self.mav.messages.get("EXTENDED_SYS_STATE")
        if m is None:
            return None
        ts = getattr(m, "_timestamp", None)
        if ts is None or time.time() - ts > max_age:
            return None
        try:
            return int(m.landed_state)
        except Exception:
            return None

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

    def body_vel(self, vf, vr, vd, yaw_rate=None, _watchdog=False):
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
        # 监督线程自己发的零速不算"任务存活"信号，否则卡死检测会被自己重置。
        if not _watchdog:
            STATE["last_setpoint_ts"] = time.monotonic()

    def hold(self, x, y, z, dur):
        t0 = time.time()
        while time.time() - t0 < dur:
            self.mav.mav.set_position_target_local_ned_send(
                0, self.mav.target_system, self.mav.target_component,
                mavutil.mavlink.MAV_FRAME_LOCAL_NED,
                0b110111111000, x, y, z, 0, 0, 0, 0, 0, 0, 0, 0)
            STATE["last_setpoint_ts"] = time.monotonic()
            # 只发不收会让 messages["HEARTBEAT"] 的时间戳停滞：hold 结束后的
            # 第一轮 guard() 会把 heartbeat_age() 判成 >2s（链路丢失误报）。
            self._pump()
            time.sleep(0.1)

    def _pump(self):
        """非阻塞读空已到达的消息，保持飞控心跳/遥测时间戳新鲜。"""
        while True:
            m = self.mav.recv_match(blocking=False)
            if m is None:
                break
            if self._is_fc_heartbeat(m):
                self._fc_hb = m
                self._fc_hb_ts = time.time()

    def pump(self):
        """DEC-04：控制环每周期排空接收队列，后续只读最新值。"""
        self._pump()

    def armed(self, timeout=3.0):
        """True=已解锁，False=未解锁，None=超时内未读到飞控心跳（链路丢失）。

        2026-12-23 审查：原来超时与未解锁都返回 False，safe_land 会把
        "读不到心跳"当成"未解锁"直接报安全收尾成功。
        """
        t0 = time.time()
        while time.time() - t0 < timeout:
            m = self.mav.recv_match(type="HEARTBEAT", blocking=True,
                                    timeout=0.5)
            if self._is_fc_heartbeat(m):
                return bool(m.base_mode
                            & mavutil.mavlink.MAV_MODE_FLAG_SAFETY_ARMED)
        return None

    def rc_channels(self, max_age=1.0):
        """最近一帧 RC_CHANNELS 的 1–4 通道值（µs）；过期/为 0 返回 None。"""
        m = getattr(self.mav, "messages", {}).get("RC_CHANNELS")
        if m is None:
            return None
        # EXE-04：RC 遥测超时不参与接管判定，避免用最后值带着杆量误判。
        ts = getattr(m, "_timestamp", None)
        if ts is None or time.time() - ts > max_age:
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


def preflight_check(fc, stop_check=None):
    """EXE-03：航前校验 LAND 相关飞控参数；缺失/异常只告警不阻断。

    stop_check：操作员 ABORT 时尽快退出参数读取（每项 param 最长 1.5s）。
    """
    warnings = []
    names = ("RNGFND1_TYPE", "RNGFND1_MAX_CM", "LAND_SPEED", "LAND_REPOSITION")
    vals = {}
    for name in names:
        if stop_check is not None and stop_check():
            return warnings
        # 参数读取期间刷新存活时间，避免误触监督线程（INIT 阶段虽不在
        # WATCHDOG_PHASES，但阶段切换边界仍需保持时间戳新鲜）
        STATE["last_setpoint_ts"] = time.monotonic()
        vals[name] = fc.param(name)
    rng = vals["RNGFND1_TYPE"]
    if rng is None:
        warnings.append("未读到 RNGFND1_TYPE（无测距仪？触地检测依赖气压）")
    elif rng == 0:
        warnings.append("RNGFND1_TYPE=0（未配置测距仪，触地检测依赖气压）")
    max_cm = vals["RNGFND1_MAX_CM"]
    if max_cm is not None and max_cm < 500:
        warnings.append("RNGFND1_MAX_CM=%.0f cm < 5 m，低空测距可能失效"
                        % max_cm)
    speed = vals["LAND_SPEED"]
    if speed is not None and speed > 50:
        warnings.append("LAND_SPEED=%.0f cm/s > 50，触地冲击偏大" % speed)
    reposition = vals["LAND_REPOSITION"]
    if reposition is not None and reposition == 0:
        warnings.append("LAND_REPOSITION=0，LAND 不修正落点")
    for w in warnings:
        log("[preflight] " + w)
        try:
            fc.statustext(("VLS:PRE " + w)[:50])
        except Exception:
            pass
    return warnings


def safe_land(fc, ctrl, reason):
    """安全收尾：按高度分层选择 RTL/LAND，失败必须显式告警。

    DEC-05/EXE-06：高空直接在障碍/人员上方 LAND 可能比返航更危险，因此
    auto 模式下 alt > ABORT_RTL_ALT 先 RTL，低空才 LAND；UAV_ABORT_MODE
    可强制 land/rtl。返回 True 表示已交给飞控自主收尾。
    """
    # 安全收尾期间退出监督线程的监视阶段：否则 set_mode 等待期间
    # setpoint 停发会触发 watchdog 抢先发零速/切模式，与收尾动作冲突
    MISSION["phase"] = "SAFE"
    STATE["last_setpoint_ts"] = time.monotonic()
    try:
        armed = fc.armed(1.0)
    except Exception as e:
        log(f"[safe] armed 查询失败: {e!r}")
        try:
            ctrl.broadcast(f"SAFE armed 查询失败：{e!r}")
        except Exception:
            pass
        return False

    if armed is None:
        # 无飞控心跳 = 链路丢失：不能当成"未解锁"，必须按收尾失败告警
        log(f"[safe] {reason}：读不到飞控心跳，无法确认解锁状态")
        try:
            ctrl.broadcast(f"SAFE {reason}：读不到飞控心跳，安全收尾失败")
        except Exception:
            pass
        return False

    if not armed:
        return True

    alt = None
    try:
        alt = fc.alt(0.5)
    except Exception:
        pass
    if ABORT_MODE == "land":
        order = ["LAND", "RTL"]
    elif ABORT_MODE == "rtl":
        order = ["RTL", "LAND"]
    else:
        # 高度未知按 RTL：宁可返航，不在未知位置上方就地降落。
        order = (["RTL", "LAND"]
                 if (alt is None or alt > ABORT_RTL_ALT)
                 else ["LAND", "RTL"])
    alt_txt = "?" if alt is None else "%.2f m" % alt

    errors = {}
    for mode in order:
        try:
            if fc.set_mode(mode):
                log(f"[safe] {reason}：alt={alt_txt}，已切 {mode}")
                try:
                    ctrl.broadcast(f"SAFE {reason}：alt={alt_txt}，已切 {mode}")
                    fc.statustext("VLS:%s" % mode)
                except Exception:
                    pass
                return True
        except Exception as e:
            errors[mode] = e

    msg = (f"SAFE {reason}：{'/'.join(order)} 均失败，需人工接管"
           f"（{errors!r}）")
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
            log("操作员中止：执行分层安全收尾")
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
                if fc.set_mode("RTL", stop_check=self.check_abort):
                    if not fc.wait_home(RETURN_TOL, RETURN_TIMEOUT,
                                        self.check_abort):
                        if self.abort:
                            return self.finish(self.abort_reason)
                        return self.finish("RTL 返航超时（飞机仍在 RTL，将自主降落）")
                    if not fc.set_mode("GUIDED", stop_check=self.check_abort):
                        return self.finish("RTL 到位后切 GUIDED 失败（飞机仍在 RTL）")
                else:
                    if self.abort:
                        return self.finish(self.abort_reason)
                    log("RTL 模式不可用，回退 GUIDED 位置目标返航")
                    if not fc.set_mode("GUIDED", stop_check=self.check_abort):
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
                if not fc.set_mode("GUIDED", stop_check=self.check_abort):
                    if self.abort:
                        return self.finish(self.abort_reason)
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
            aligned_ok = False
            align_err = None
            alt = CONFIRM_ALT
            last_alt_ts = time.time()
            alt_stale_since = None
            while time.time() - t0 < 40:
                fc.pump()
                if self.check_abort():
                    return self.finish(self.abort_reason)
                g = self.guard("GUIDED")
                if g == "link":
                    return self.finish("MAVLink 链路丢失，已停止制导")
                if g == "mode":
                    return self.finish(
                        f"飞控模式被接管（{self.fc.mode_name()}），已停止制导")
                p, r, yaw = vision_read(0.6, alt)
                fc.pump()
                a = fc.alt_cached()
                if a is not None:
                    alt = a
                    STATE["alt"] = alt
                    last_alt_ts = time.time()
                    alt_stale_since = None
                    # 飞机已被人工/飞控降落：不要在对准循环里空转 40s，
                    # 更不要继续发速度；立即收尾并广播 DONE。
                    if alt < LAND_ALT:
                        log(f"已在地面 alt={alt:.2f} m，结束对准")
                        return self.finish(
                            "飞机已在地面（alt=%.2f m），任务结束" % alt)
                elif time.time() - last_alt_ts > ALT_STALE_S:
                    # DEC-03：高度遥测陈旧时继续对准有撞地风险，先悬停。
                    alt_stale_since = alt_stale_since or time.time()
                    self.ctrl.set_phase("HOVER")
                    fc.body_vel(0, 0, 0)
                    if time.time() - alt_stale_since > ALT_STALE_ABORT_S:
                        return self.finish(
                            "高度遥测连续 %.1fs 不可用，已悬停等人工"
                            % ALT_STALE_ABORT_S)
                    time.sleep(0.2)
                    continue
                vz_cmd = -clamp((CONFIRM_ALT - alt) * 0.8, 0.5)
                self.ctrl.tag = _USED_TAG[0]
                if p is None:
                    fc.body_vel(0, 0, vz_cmd)
                    time.sleep(0.1)
                    continue
                err = math.hypot(p[0], p[1])
                align_err = err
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
                        aligned_ok = True
                        break
                else:
                    hold = None
                time.sleep(0.08)
            if not aligned_ok:
                # DEC-01：对中失败不得盲目进入下降。无有效标签或偏差超过
                # 安全门限时悬停等人工，而不是继续下降。
                if align_err is None:
                    self.ctrl.set_phase("HOVER")
                    fc.body_vel(0, 0, 0)
                    return self.finish("对中阶段未获得有效标签，已悬停等人工")
                if align_err > ALIGN_MAX_ERR:
                    self.ctrl.set_phase("HOVER")
                    fc.body_vel(0, 0, 0)
                    return self.finish(
                        "对中超时且横向偏差 %.2f m 超过门限 %.2f m，已悬停等人工"
                        % (align_err, ALIGN_MAX_ERR))
                log("对中 40s 超时，未达门限，继续下降（不等于对齐成功）")

            # ---- 视觉引导下降 ----
            self.phase("DESCEND")
            t0 = time.time()
            lost_at = None
            last_p, last_p_t = None, 0.0
            lost_episodes = 0
            landed_err = None
            last_yaw = None
            alt = CONFIRM_ALT
            last_alt_ts = time.time()
            alt_stale_since = None
            land_requested = False
            while time.time() - t0 < 90:
                fc.pump()
                if self.check_abort():
                    return self.finish(self.abort_reason)
                g = self.guard("GUIDED")
                if g == "link":
                    return self.finish("MAVLink 链路丢失，已停止制导")
                if g == "mode":
                    return self.finish(
                        f"飞控模式被接管（{self.fc.mode_name()}），已停止制导")
                p, r, yaw = vision_read(0.6, alt)
                fc.pump()
                a = fc.alt_cached()
                if a is not None:
                    alt = a
                    STATE["alt"] = alt
                    last_alt_ts = time.time()
                    alt_stale_since = None
                elif time.time() - last_alt_ts > ALT_STALE_S:
                    # DEC-03：高度陈旧时绝不再下发下降速度。
                    alt_stale_since = alt_stale_since or time.time()
                    self.ctrl.set_phase("HOVER")
                    fc.body_vel(0, 0, 0)
                    if time.time() - alt_stale_since > ALT_STALE_ABORT_S:
                        return self.finish(
                            "高度遥测连续 %.1fs 不可用，已悬停等人工"
                            % ALT_STALE_ABORT_S)
                    time.sleep(0.2)
                    continue
                self.ctrl.tag = _USED_TAG[0]
                if p is not None:
                    last_p, last_p_t = p, time.time()
                    last_yaw = yaw
                    lost_at = None
                    lost_episodes = 0

                if alt < LAND_ALT:
                    if last_p is None:
                        # 从未获得有效末端位姿：不能绕过 LAND 门禁直接降落
                        self.ctrl.set_phase("HOVER")
                        fc.body_vel(0, 0, 0)
                        return self.finish(
                            "到达 LAND 高度但无有效末端位姿，已悬停等人工")
                    landed_err = math.hypot(last_p[0], last_p[1])
                    pose_age = time.time() - last_p_t
                    # DEC-01：到达 LAND 高度后，若位姿陈旧或横向偏差
                    # 超过安全门限，不允许就地 LAND。
                    if pose_age > LAND_POSE_STALE_S:
                        self.ctrl.set_phase("HOVER")
                        fc.body_vel(0, 0, 0)
                        return self.finish(
                            "到达 LAND 高度但末端位姿已陈旧 %.1fs，已悬停等人工"
                            % pose_age)
                    if landed_err > LAND_GATE_ERR:
                        self.ctrl.set_phase("HOVER")
                        fc.body_vel(0, 0, 0)
                        return self.finish(
                            "到达 LAND 高度但横向偏差 %.2f m 超过安全门限 "
                            "%.2f m，已悬停等人工"
                            % (landed_err, LAND_GATE_ERR))
                    land_requested = True
                    log(f"到达 {alt:.2f} m，切 LAND（tag={_USED_TAG[0] or '-'} "
                        f"err={'—' if landed_err is None else '%.3f m' % landed_err}）")
                    break

                if p is None:
                    lost_at = lost_at or time.time()
                    lost = time.time() - lost_at
                    if alt <= BLIND_LAND_ALT and last_p is not None \
                            and time.time() - last_p_t < 6.0 \
                            and math.hypot(last_p[0], last_p[1]) \
                            < BLIND_LAND_ERR \
                            and lost >= LOST_HOVER:
                        landed_err = math.hypot(last_p[0], last_p[1])
                        land_requested = True
                        log(f"末端丢标，切 LAND 收尾 alt={alt:.2f} "
                            f"err={landed_err:.2f}")
                        break
                    if last_p is not None and time.time() - last_p_t < 6 \
                            and TERMINAL_ALT < alt < 5.0 \
                            and math.hypot(last_p[0], last_p[1]) \
                            <= BLIND_DESCEND_ERR:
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
                        # 原地爬升重捕：不假设码板在 EKF 原点。丢失多因漂移，
                        # 码板大概率仍在当前位置下方附近；读不到位置再回退原点。
                        ned0, _h0 = fc.ned(0.3)
                        rx, ry = (ned0[0], ned0[1]) if ned0 is not None \
                            else (0.0, 0.0)
                        fc.hold(rx, ry, -max(alt, 3.0), 1.5)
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

            if not land_requested:
                # DEC-01：90 s 未收敛（或循环因其它原因退出）不得发 LAND。
                self.ctrl.set_phase("HOVER")
                fc.body_vel(0, 0, 0)
                return self.finish(
                    "下降超时 %.0fs 未到达 LAND 高度（alt=%.2f m），已悬停等人工"
                    % (time.time() - t0, alt))

            # ---- LAND ----
            self.phase("LAND")
            # DEC-06：记录切 LAND 瞬间的位姿年龄，供入槽结论标注可信度。
            land_pose_age = (None if last_p_t <= 0.0
                             else time.time() - last_p_t)
            # DEC-02：LAND 切换失败必须收口，不能继续报"降落完成"。
            if not fc.set_mode("LAND", stop_check=self.check_abort):
                self.ctrl.set_phase("HOVER")
                fc.body_vel(0, 0, 0)
                if self.abort:
                    return self.finish(self.abort_reason)
                return self.finish("切换 LAND 模式失败，已悬停等人工")
            t0 = time.time()
            landed_confirmed = False
            while time.time() - t0 < 40:
                a = fc.alt(0.5)
                ls = fc.landed_state()
                if ls == 1:                    # MAV_LANDED_STATE_ON_GROUND
                    landed_confirmed = True
                    break
                if a is not None and a < LAND_ALT:
                    landed_confirmed = True
                    break
                time.sleep(0.5)
            ned, alt = fc.ned(1.0)
            # 高度遥测可能带气压偏差：LAND 模式下低于 LAND_ALT+0.5 m 视为已触地。
            if not landed_confirmed and alt is not None \
                    and alt < LAND_ALT + 0.5:
                landed_confirmed = True
            if not landed_confirmed:
                self.ctrl.set_phase("HOVER")
                return self.finish(
                    "LAND 未确认（mode=%s alt=%s m），飞机可能仍在空中，请人工接管"
                    % (fc.mode_name(),
                       "?" if alt is None else "%.2f" % alt))
            verdict = ""
            pose_stale = (land_pose_age is None
                          or land_pose_age > LAND_POSE_STALE_S)
            if landed_err is not None:
                verdict = " 入槽偏差 %.3f m %s" % (
                    landed_err,
                    ("STALE(%s)" % ("?" if land_pose_age is None
                                    else "%.1fs" % land_pose_age))
                    if pose_stale
                    else ("OK" if landed_err < LAND_ERR_MAX else "偏大"))
            if last_yaw is not None:
                verdict += " 航向偏差 %.1f° %s" % (
                    math.degrees(abs(last_yaw)),
                    "STALE" if pose_stale
                    else ("OK" if abs(last_yaw) < YAW_TOL else "偏大"))
            if pose_stale:
                verdict += " 末端位姿陈旧，精度结论不可信"
            self.finish("降落完成 alt=%.2f%s ned=%s" % (
                alt or 0, verdict,
                "None" if ned is None else np.round(ned, 2)))
        except Exception as e:
            return self.safe_abort(f"异常: {e!r}")

    def finish(self, text):
        log(text)
        MISSION["phase"] = "DONE"
        self.ctrl.last_done = text
        self.ctrl.set_phase("DONE")
        self.ctrl.broadcast("DONE %s" % text)
        self.fc.statustext("VLS:DONE")


def watchdog_job(fc, ctrl, gen):
    """EXE-01：独立监督线程。任务线程/控制环卡死时先零速、再切 RTL/LAND。

    按任务代次 gen 隔离（2026-12-23 审查）：线程只监视启动它的那一代
    任务，代次变化或本代任务结束后立即退出，不再跨任务并发或泄漏。
    """
    if not WATCHDOG_ON:
        return
    tripped_zero = False
    while True:
        time.sleep(0.2)
        if MISSION.get("gen") != gen:
            return
        if not MISSION.get("running"):
            return
        if MISSION.get("phase") not in WATCHDOG_PHASES:
            tripped_zero = False
            continue
        age = time.monotonic() - STATE.get("last_setpoint_ts", 0.0)
        if age < WATCHDOG_ZERO_S:
            tripped_zero = False
            continue
        if not tripped_zero:
            tripped_zero = True
            log(f"[watchdog] setpoint 停发 {age:.1f}s，发零速")
            try:
                ctrl.set_phase("HOVER")
                fc.body_vel(0, 0, 0, _watchdog=True)
            except Exception:
                pass
        if age >= WATCHDOG_SAFE_S:
            # 高度未知/偏高按 RTL；只有确证低于 2 m 才 LAND，避免在别处落地。
            alt = STATE.get("alt", 0.0) or 0.0
            action = "LAND" if 0.05 < alt < 2.0 else "RTL"
            log(f"[watchdog] setpoint 停发 {age:.1f}s，请求切 {action}")
            fc.request_mode(action)
            try:
                ctrl.broadcast(
                    "DONE 监督线程接管：setpoint 停发 %.1fs，已请求切 %s"
                    % (age, action))
            except Exception:
                pass
            # 任务线程可能已卡死，无法执行 finally：由监督线程收口运行标志，
            # 否则后续 START 会一直被 "任务已在运行" 拒绝。
            MISSION["running"] = False
            MISSION["phase"] = "DONE"
            return


def mission_job(ctrl, outbound_return, gen):
    """任务线程：建 Fc（失败即回执）→ 跑状态机 → 清运行标志与 armed 标记。"""
    try:
        fc = Fc()
    except Exception as e:
        log(f"飞控连接失败: {e}")
        if MISSION.get("gen") == gen:
            ctrl.broadcast(f"DONE 飞控连接失败：{e}")
            ctrl.set_phase("IDLE")
            MISSION["running"] = False
            MISSION["phase"] = "IDLE"
            mark_armed(False)
            set_profile("observe")
        return
    FC_ACTIVE[0] = fc
    STATE["last_setpoint_ts"] = time.monotonic()
    try:
        ctrl.set_phase("INIT")      # 参数校验期间给 GCS 一个明确阶段
        preflight_check(fc, stop_check=lambda: ABORT_EVT.is_set())
    except Exception as e:
        log(f"[preflight] 参数检查异常: {e!r}")
    if WATCHDOG_ON:
        threading.Thread(target=watchdog_job, args=(fc, ctrl, gen),
                         daemon=True).start()
    try:
        Mission(fc, ctrl).run(outbound_return)
    except Exception as e:
        log(f"任务异常: {e!r}")
        if MISSION.get("gen") == gen:
            ok = safe_land(fc, ctrl, f"任务异常: {e!r}")
            suffix = "" if ok else "（安全收尾失败，需人工接管）"
            ctrl.broadcast(f"DONE 任务异常：{e}{suffix}")
            ctrl.set_phase("IDLE")
    finally:
        # 代次不匹配说明已有新任务接管，不能清掉新任务的运行状态
        if MISSION.get("gen") == gen:
            if FC_ACTIVE[0] is fc:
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
                MISSION["gen"] = int(MISSION.get("gen", 0)) + 1
                gen = MISSION["gen"]
                MISSION["running"] = True
                MISSION["phase"] = "INIT"
                ctrl.last_done = ""
                STATE["alt"] = 0.0        # 高度未读到前按 0 处理（不影响末端判定）
                # 新任务重置双码融合状态，避免上一任务的速度/位姿残留
                FUSION_STATE["last_meas_ts"] = 0.0
                FUSION_EKF.reset(np.zeros(3), 0.0)
                STATE["fusion_hits"] = 0
                STATE["fusion_rejects"] = 0
                STATE["fusion_unresolved"] = 0
                STATE["fusion_trust_ts"] = 0.0
                ABORT_EVT.clear()
                # PERF-06：任务期切 task 档（vision），DONE 由 mission_job 切回 observe
                set_profile("task")
                # ARCH-03：任务一开始就落 armed 标记，空中断电/崩溃后不自动重启
                mark_armed(True, cmd)
                ctrl.set_phase("INIT")
                threading.Thread(target=mission_job,
                                 args=(ctrl, cmd == "RETURN", gen),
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
    # 嵌套大码读取器状态：ROI 跟踪 + 小码丢失 failsafe
    nested_log = False
    last_small_ts = 0.0
    nested_roi = None
    nested_miss = 0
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
            result = []
            cands = {}
            cand_meta = {}

            def ingest(c, tid, size, ref_range=None, source="standard"):
                """标准/嵌套共用：PnP + 距离一致性 + 位姿门禁 + cands/result。"""
                c = np.ascontiguousarray(c, dtype=np.float32)
                pose = None
                meta = None
                if K is not None and size is not None:
                    okp, rv, tv = cv2.solvePnP(
                        _objp(size), c, K, DIST,
                        flags=cv2.SOLVEPNP_IPPE_SQUARE)
                    if okp:
                        t = tv.ravel()
                        # P0-2：嵌套大码必须与参考距离一致（飞控高度或小码
                        # 斜距 ±35%）。防止同 ID 不同尺寸的码板/远距误检
                        # 被当成目标大码，导致 PnP 距离错误、控制飞错目标。
                        if (ref_range is not None and ref_range > 0.2
                                and abs(float(t[2]) - ref_range)
                                > 0.35 * ref_range):
                            with LOCK_STATS:
                                STATE["gate_rejects"] += 1
                            _health_update(int(tid), False)
                            return None
                        pose = (rv, tv)
                        cc = c.reshape(4, 2)
                        edges = [np.linalg.norm(cc[i] - cc[(i + 1) % 4])
                                 for i in range(4)]
                        side = float(np.mean(edges))
                        edge_cv = float(np.std(edges) / max(1e-6, side))
                        yaw, pitch, roll = euler_from_rvec(rv)
                        meta = (side, yaw, pitch, roll)
                        # ---- 机体系位置 / 斜距 / θ_tag（控制用）----
                        pos = np.array([-t[1], t[0], t[2]]) + CAM_OFFSET_FRD
                        rng = float(np.linalg.norm(t))
                        r_ct, _ = cv2.Rodrigues(rv)
                        tag_x = (CAM_TO_BODY @ r_ct)[:, 0]
                        theta = math.atan2(float(tag_x[1]),
                                           float(tag_x[0]))
                        reproj = _reproj_rmse(_objp(size), c, rv, tv)
                        gate_now = time.monotonic()
                        # 方案 A：时间残差用斜距+航向，避免偏航时把机体系
                        # 位置的正常旋转误判成污染。
                        prev = POSE_STATE.get(int(tid))
                        temporal = None
                        if (prev is not None and prev.get("pos") is not None
                                and gate_now - prev.get("last_ts", 0.0) <= 0.5):
                            prev_rng = float(np.linalg.norm(
                                prev["pos"] - CAM_OFFSET_FRD))
                            temporal = abs(float(rng) - prev_rng) + 0.01 * abs(
                                _angle_diff_deg(theta, prev["theta"]))
                        score = _quality_score(reproj, edge_cv, temporal,
                                               source)
                        accepted, gate_reason = _pose_gate(
                            int(tid), pos, theta, reproj, gate_now)
                        if accepted:
                            cands[int(tid)] = (pos, rng, theta)
                            cand_meta[int(tid)] = {
                                "ts": gate_now, "reproj": reproj,
                                "score": score, "side": side,
                                "source": source}
                            _health_update(int(tid),
                                           score >= FUSION_MIN_SCORE)
                            with LOCK_STATS:
                                STATE["reproj_px"] = reproj
                        else:
                            # confirm 只是连续帧确认过程，不算污染
                            if gate_reason != "confirm":
                                _health_update(int(tid), False)
                            with LOCK_STATS:
                                STATE["gate_rejects"] += 1
                            # 诊断节流：每 100 次拒帧打一行，避免刷屏
                            if STATE["gate_rejects"] % 100 == 1:
                                log(f"[detect] 位姿门禁拒帧: id={tid} "
                                    f"reason={gate_reason} "
                                    f"reproj={reproj:.2f}px")
                result.append((c, tid, pose, meta))
                return (pose, meta)

            corners, ids, _ = DETECTOR.detectMarkers(frame)
            found_ids = set()
            if ids is not None:
                for c, tid in zip(corners, ids.flatten().tolist()):
                    tid = int(tid)
                    found_ids.add(tid)
                    size = None
                    if DUAL_TAG:
                        if tid == TAG_BIG_ID:
                            size = TAG_SIZE_BIG
                        elif tid == TAG_SMALL_ID:
                            size = TAG_SIZE_SMALL
                    else:
                        # 单码：默认任意 ID 都解算；配了 UAV_TAG_ID 则只认该 ID
                        size = TAG_SIZE if (TAG_ID < 0 or tid == TAG_ID) else None
                    ingest(c, tid, size)

            # ---- 嵌套大码读取器（v2.4 移植）----
            nested_hit = False
            big_scan = False
            now_m = time.monotonic()
            if TAG_SMALL_ID in found_ids:
                last_small_ts = now_m
            if NESTED and TAG_BIG_ID not in found_ids:
                alt_now = float(STATE.get("alt") or 0.0)
                # P0-3：非任务默认不做全帧嵌套扫描。地面/杂景下持续扫描
                # 会把任意方形送进读取器，是"无明确触发条件误识别"的根因。
                # 台架调试用 UAV_NEST_IDLE_SCAN=1 显式打开。
                if not MISSION.get("running") and not NEST_IDLE_SCAN:
                    big_scan = False
                elif alt_now > TAG_SWITCH_ALT:
                    big_scan = True                 # 远距：需要大码补扫
                elif nested_roi is not None and nested_miss < 3:
                    # 近地且有大码 ROI 跟踪框：小码可见时也扫，制造双码
                    # 同帧窗口（互验的前提）。ROI 扫描算力极低；误识别由
                    # 下方"近地命中必须小码同帧同心"校验兜底。旧的
                    # "小码丢失 >0.7s 才扫"与小码可见互斥，导致融合窗口
                    # 结构性为零（2026-12-10 悬停验证实测 both%=0）。
                    big_scan = True
                else:
                    # 无跟踪框：只在小码丢失 >0.7s 后重开全帧扫描
                    big_scan = now_m - last_small_ts > 0.7
                if big_scan:
                    quad = None
                    if nested_roi is not None and nested_miss < 3:
                        quad = nested_big_quad_roi(frame, nested_roi)
                        if quad is None:
                            nested_miss += 1
                    if quad is None and (nested_roi is None
                                         or nested_miss >= 3):
                        quad = nested_big_quad(frame)
                    if quad is not None:
                        big_pts = quad.reshape(4, 2)
                        big_side = float(np.mean([
                            np.linalg.norm(big_pts[i] - big_pts[(i + 1) % 4])
                            for i in range(4)]))
                        # P0-1：近地时小码必须同帧可见且与大码同心，否则
                        # 视为非目标方形。远距小码物理上检不出，改由 P0-2
                        # 距离一致性与 quiet zone 校验兜底。
                        if 0.0 < alt_now <= TAG_SWITCH_ALT:
                            small_c = None
                            for c_i, tid_i, _p, _m in result:
                                if tid_i == TAG_SMALL_ID:
                                    small_c = np.asarray(
                                        c_i).reshape(4, 2).mean(axis=0)
                                    break
                            if (small_c is None
                                    or np.linalg.norm(
                                        big_pts.mean(axis=0) - small_c)
                                    > 0.35 * big_side):
                                nested_miss += 1
                                nested_roi = None
                                quad = None
                        if quad is not None:
                            # P0-2：优先飞控高度做参考；否则用小码斜距
                            ref_range = alt_now if alt_now > 0.2 else None
                            if ref_range is None and TAG_SMALL_ID in cands:
                                ref_range = float(cands[TAG_SMALL_ID][1])
                            got = ingest(quad.reshape(1, 4, 2),
                                         TAG_BIG_ID, TAG_SIZE_BIG,
                                         ref_range=ref_range,
                                         source="nested")
                            if got is not None:
                                nested_hit = True
                                nested_miss = 0
                                if not nested_log:
                                    print(f"[nested] 首次命中大码 ID{TAG_BIG_ID}"
                                          f"（外圈 32 位匹配）", flush=True)
                                    nested_log = True
                            else:
                                nested_miss += 1
                                nested_roi = None

            # 大码优先：小码角点精度差，同帧双码时中心读数用大码
            result.sort(key=lambda r: 0 if r[1] == TAG_BIG_ID else 1)
            # 命中过大码则更新 ROI 跟踪框（标准/嵌套共用）
            for c, tid, pose, meta in result:
                if tid == TAG_BIG_ID and meta:
                    cc = np.asarray(c).reshape(4, 2)
                    nested_roi = (float(cc[:, 0].mean()),
                                  float(cc[:, 1].mean()),
                                  float(meta[0]) * 0.75 + 20.0)
                    nested_miss = 0
            dt = (time.perf_counter() - t0) * 1000
            if not first_log and result:
                z_info = ""
                if result[0][2] is not None:
                    z_info = f"，z={result[0][2][1][2][0]:.3f}m"
                print(f"[detect] 首次检出 ID {sorted({r[1] for r in result})}"
                      f"{z_info}，耗时 {dt:.1f}ms", flush=True)
                first_log = True
        except Exception as e:
            print(f"[detect] 检测异常(继续): {e}", flush=True)
            time.sleep(0.01)
            continue
        # 注意：STATE["result"] 是原地更新（元组整体换新值），不重新绑定 STATE
        mono_res = time.monotonic()
        # 结果/候选/元数据同锁原子发布：读侧单锁快照，不再出现撕裂
        with LOCK_RES:
            STATE["result"] = (result, mono_res)
            STATE["cands"] = cands
            STATE["cand_ts"] = mono_res
            CAND_META.clear()
            CAND_META.update(cand_meta)
        with LOCK_STATS:
            STATE["det_ms"] = dt
            STATE["det_hz"] = 1000.0 / dt if dt > 0 else 0.0
            STATE["big_scan"] = big_scan
            STATE["nested_hit"] = nested_hit


_USED_TAG = [""]


def vision_read(max_age=0.6, alt=None):
    """读最新候选解，返回 (机体系位置, 斜距, θ_tag)。

    双码且 UAV_FUSION=1：先做中心/边长比互验与质量加权，再进 EKF；
    UAV_FUSION=0 时退回按高度选码。单码模式不区分 ID。
    """
    # 单锁快照：候选位姿与元数据必须来自同一检测帧
    with LOCK_RES:
        cands = dict(STATE["cands"])
        ts = STATE["cand_ts"]
        cand_meta = {k: dict(v) for k, v in CAND_META.items()}
    if not cands or time.monotonic() - ts > max_age:
        _USED_TAG[0] = ""
        return None, None, None
    now = time.monotonic()
    if DUAL_TAG and FUSION_ON:
        # 方案 A+B：双码互验/质量加权/EKF 融合；不再按高度硬切。
        # 双码不一致时用 EKF 先验判定哪个码漂了。
        ref_pos = None
        if (FUSION_EKF.last_t is not None
                and now - FUSION_EKF.last_t <= FUSION_RESET_S):
            ref_pos = FUSION_EKF.x[:3].copy()
        prior_trusted = (now - STATE.get("fusion_trust_ts", 0.0)
                         <= FUSION_TRUST_HOLD_S)
        fused = _fusion_read(cands, cand_meta, now, max_age, ref_pos,
                             prior_trusted)
        if fused is None:
            _USED_TAG[0] = ""
            with LOCK_STATS:
                STATE["tag_used"] = ""
            return None, None, None
        pos, rng, theta, tag, score, sigma_xy = fused
        # 先取上一帧主导码再写新值：读取顺序反了会让换码重置分支永不触发。
        prev_tag = _USED_TAG[0]
        _USED_TAG[0] = tag
        with LOCK_STATS:
            STATE["tag_used"] = tag
            STATE["tag_score"] = round(float(score), 2)
        meas_ts = max(cand_meta.get(TAG_BIG_ID, {}).get("ts", 0.0),
                      cand_meta.get(TAG_SMALL_ID, {}).get("ts", 0.0))
        if (meas_ts > FUSION_STATE["last_meas_ts"] + 1e-6
                or FUSION_EKF.last_t is None):
            FUSION_STATE["last_meas_ts"] = meas_ts
            # 先验未确认且换码：旧先验可能被污染码带偏，直接重置到新码，
            # 避免新息门限把正确的健康码拒绝 3 帧（近地交接抖动）。
            if not prior_trusted and prev_tag and prev_tag != tag:
                FUSION_EKF.reset(pos, theta)
            # σ_z 随斜距放宽：远距 PnP 的 z 向噪声远大于近距固定 0.03 m。
            out, _ok = FUSION_EKF.update(
                pos, theta, float(sigma_xy),
                max(float(sigma_xy) * 1.5, 0.02 * float(rng)),
                0.03, now)
        else:
            out = FUSION_EKF.predict_only(now)
        return out
    if DUAL_TAG:
        order = ((TAG_SMALL_ID, TAG_BIG_ID) if alt is not None
                 and alt <= TAG_SWITCH_ALT
                 else (TAG_BIG_ID, TAG_SMALL_ID))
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
    else:
        # 单码模式：检测侧已按 TAG_ID 白名单过滤（TAG_ID<0 = 任意 ID）。
        # 不能只认 TAG_BIG_ID/TAG_SMALL_ID（默认 0/1）——否则现场把码换成
        # 任意 ID 时会"检测得到却永远读不到"，控制侧持续丢标。
        # 同帧多码（极少）取最新候选；单码无大小码语义，tag 显示为空。
        chosen = max(cands, key=lambda t: cand_meta.get(t, {}).get("ts", 0.0))
        _USED_TAG[0] = ""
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
    # 标注/JPEG 只在 /stream 有客户端时编码（B 路组播已退役）；
    # observe 档检测关闭，画面只供监看，按 OBSERVE_JPEG_FPS 更低频编码。
    jpeg_dt = OBSERVE_JPEG_MIN_DT if mode == "observe" else JPEG_MIN_DT
    if not jpeg_needed(mono) or mono - STATE["jpeg_ts"] < jpeg_dt:
        return False
    out = annotate(frame)
    ok, buf = cv2.imencode(".jpg", out,
                           [cv2.IMWRITE_JPEG_QUALITY, JPEG_QUALITY])
    if not ok:
        return False
    with LOCK_JPEG:
        STATE["jpeg"] = buf.tobytes()
        STATE["jpeg_id"] += 1
    STATE["jpeg_ts"] = mono
    return True


SOURCE_CONF = os.environ.get("UAV_SOURCE_CONF", "~/vision/source.conf").strip() \
    or "~/vision/source.conf"
SOURCE_FALLBACK_URL = os.environ.get(
    "UAV_SOURCE_FALLBACK_URL", "rtsp://127.0.0.1:8554/sim").strip() \
    or "rtsp://127.0.0.1:8554/sim"


def _external_source():
    """读 source.conf（UAV_SOURCE_CONF）或环境变量，返回外部视频源 URL（无则 None）。"""
    src = os.environ.get("UAV_SOURCE", "").strip()
    url = os.environ.get("UAV_HTTP_URL", "").strip()
    conf = os.path.expanduser(SOURCE_CONF)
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
        return url or SOURCE_FALLBACK_URL
    return None


def yuv_annotate(arr, ts_ns=None):
    """A 路硬编前的 YUV(I420) 平面画框（ARCH-CAM 单路带框流）。

    picamera2 pre_callback 在帧写入编码器/各流之前调用，就地修改反映到
    编码输入。只画核心视觉证据（绿框 + ID + 中心十字）——坐标数字/状态行
    由 PlanMap VisionStatusBlock 承载，不在机内 YUV 平面重复。检测 30Hz
    vs 采集 51fps 的帧差 ~20ms，与原 B 路 annotate 同一机制。stale/无目标
    时不画（画面干净即"搜索中"信号，PlanMap 另有 STALE 告警）。异常必须
    吞掉：pre_callback 在 picamera2 内部线程运行，不能拖垮采集。

    ts_ns：本帧采集单调时钟（ns，缺省取当前时刻），入 A_TS_Q 供发送线程
    在 H.264 SEI 中携带——每帧都记录，与是否有检测目标无关。
    """
    try:
        A_TS_Q.append(int(ts_ns) if ts_ns else time.monotonic_ns())
        h, w = H, W
        with LOCK_RES:
            result, res_ts = STATE["result"]
        if not result or (time.monotonic() - res_ts) > STALE_S:
            return
        y = arr[:h, :]
        # UV 平面从扁平字节流分离（I420 布局：Y[h,w]+U[h*w/4]+V[h*w/4]），
        # 拷贝重组为连续 2D 绘制后经同一扁平视图写回
        flat = arr[h:].reshape(-1)
        u = flat[:h * w // 4].reshape(h // 2, w // 2).copy()
        v = flat[h * w // 4:h * w // 2].reshape(h // 2, w // 2).copy()
        gy, gu, gv = 150, 43, 21          # RGB(0,255,0) 的 YUV 值
        for corners, tid, pose, meta in result:
            pts = corners.reshape(-1, 2).astype(int)
            cv2.polylines(y, [pts], True, gy, 2)
            cv2.polylines(u, [pts // 2], True, gu, 1)
            cv2.polylines(v, [pts // 2], True, gv, 1)
            cx, cy = pts.mean(axis=0).astype(int)
            cv2.putText(y, f"ID {tid}", (cx - 30, cy - 14),
                        cv2.FONT_HERSHEY_SIMPLEX, 0.6, gy, 2)
            cv2.drawMarker(y, (int(cx), int(cy)), gy, cv2.MARKER_CROSS, 24, 2)
            cv2.drawMarker(u, (int(cx) // 2, int(cy) // 2), gu,
                           cv2.MARKER_CROSS, 12, 1)
            cv2.drawMarker(v, (int(cx) // 2, int(cy) // 2), gv,
                           cv2.MARKER_CROSS, 12, 1)
        flat[:h * w // 4] = u.ravel()
        flat[h * w // 4:h * w // 2] = v.ravel()
    except Exception:
        pass


def _down_profile(ext=None):
    """下视相机 profile（ARCH-CAM）：来源=外部 ffmpeg 或本机 CSI。"""
    if ext:
        return CameraProfile(role="down", source="ffmpeg", url=ext,
                             width=W, height=H)
    return CameraProfile(role="down", source="picamera2", width=W, height=H,
                         focus=FOCUS_DIOPTRE, af_range=AF_RANGE)


def capture_loop():
    """采集主循环（ARCH-CAM：来源抽象化，FrameSource 统一契约）+ 看门狗。
    路A 硬件编码器随相机生命周期启停；ARCH-05 重试/降级节奏保留在调用侧。"""
    ext = _external_source()
    if ext is None and not HAVE_PICAMERA2:
        log("[capture] 未安装 picamera2/libcamera，采集线程不启动"
            "（开发机/无相机环境属预期）")
        return
    profile = _down_profile(ext)
    while True:
        src = None
        stop_wd = None
        # ARCH-05：编码器重试计数随相机生命周期重置（相机重建=新会话，重新计时）
        enc_fail = 0
        enc_next_try = 0.0
        try:
            src = CameraFactory.create(profile)
            if STREAM_A_ENABLE:
                src.set_sink(StreamAOutput())
            # 单路带框流：检测框画进硬编输入（原 B 路标注内容的核心证据）
            src.set_pre_callback(yuv_annotate)
            src.open()
            # 采集看门狗：read() 阻塞/停帧时 is_healthy() 超时（>3s）→ 关闭
            # 来源强制 read 抛错，由外层按 run_retry_delay 重建相机
            stop_wd = threading.Event()

            def _capture_watchdog(s=src, ev=stop_wd):
                while not ev.wait(1.0):
                    try:
                        if not s.is_healthy():
                            log("[capture] 采集看门狗：超过 3s 无新帧，重建相机")
                            s.close()
                            return
                    except Exception:
                        return

            threading.Thread(target=_capture_watchdog, daemon=True).start()
            # 路A：硬件 H.264 编码，Annex-B 输出喂给 A_Q（失败非致命，30s 重试）
            if STREAM_A_ENABLE and src.h264_supported():
                try:
                    src.start_h264((STREAM_A_BITRATE, STREAM_A_FPS, A_IPERIOD))
                    print(f"[streamA] H264 编码器已启动 {W}x{H} @ "
                          f"{STREAM_A_BITRATE}bps {STREAM_A_FPS:.0f}fps "
                          f"iperiod={A_IPERIOD}", flush=True)
                except Exception as e:
                    enc_next_try = time.monotonic() + ENCODER_RETRY_S
                    print(f"[streamA] 编码器启动失败（第 1 次，"
                          f"{ENCODER_RETRY_S:.0f}s 后重试，检测/HTTP 继续）: {e}",
                          flush=True)
        except Exception as e:
            delay = src.start_retry_delay if src is not None else 5.0
            print(f"[capture] 启动失败 {delay:.0f}s 重试: {e}", flush=True)
            if stop_wd is not None:
                stop_wd.set()
            try:
                if src is not None:
                    src.close()
            except Exception:
                pass
            time.sleep(delay)
            continue

        n, t_stat = 0, time.perf_counter()
        try:
            while True:
                frame, cap_ts, cap_ns = src.read()
                # ARCH-05：编码器未起来时每 30s 重试；连续失败降级为仅 HTTP /stream
                if (STREAM_A_ENABLE and src.h264_supported()
                        and not src.h264_active()
                        and time.monotonic() >= enc_next_try):
                    try:
                        src.start_h264((STREAM_A_BITRATE, STREAM_A_FPS,
                                        A_IPERIOD))
                        enc_fail = 0
                        log("[streamA] 编码器重试成功，路A 恢复")
                    except Exception as e:
                        enc_fail += 1
                        src.stop_h264()
                        if enc_fail >= ENCODER_MAX_RETRY:
                            enc_fail = 0
                            enc_next_try = (time.monotonic()
                                            + ENCODER_DOWN_RETRY_S)
                            log(f"[streamA] 编码器连续失败，降级为仅 HTTP /stream，"
                                f"{ENCODER_DOWN_RETRY_S:.0f}s 后自愈重试: {e}")
                        else:
                            enc_next_try = time.monotonic() + ENCODER_RETRY_S
                            log(f"[streamA] 编码器第 {enc_fail} 次重试失败，"
                                f"{ENCODER_RETRY_S:.0f}s 后再试: {e}")
                process_frame(frame, cap_ts, cap_ns)
                n += 1
                now = time.perf_counter()
                if now - t_stat >= 1.0:
                    with LOCK_STATS:
                        STATE["fps"] = n / (now - t_stat)
                    STATE["h264_ok"] = bool(src.h264_active())
                    n, t_stat = 0, now
        except Exception as e:
            print(f"[capture] 采集异常，重建相机: {e}", flush=True)
        finally:
            if stop_wd is not None:
                stop_wd.set()
            try:
                src.close()
            except Exception:
                pass
        time.sleep(src.run_retry_delay)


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
    # COM-03：任务运行中禁止把检测降到 observe——否则视觉环会丢标。
    if MISSION.get("running") and _value_of(qs) == "observe":
        h._json({"ok": False,
                 "error": "mission running; observe downgrade rejected"}, 409)
        return
    v = _value_of(qs)
    if v in ("vision", "observe"):
        old = set_mode(v)
        log(f"[mode] {old} -> {v}")
        h._json({"ok": True, "mode": v, "previous": old})
    else:
        h._json({"ok": False, "error": "value must be vision|observe"})


def _h_profile(h, qs):
    """/profile?value=task|observe|vision（PERF-06）：任务开始切 task、DONE 切 observe。"""
    # COM-03：任务运行中禁止切到 observe（低帧率空闲档），避免误停检测。
    if MISSION.get("running") and _value_of(qs) == "observe":
        h._json({"ok": False,
                 "error": "mission running; observe downgrade rejected"}, 409)
        return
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
    # 双通道真实检出状态（嵌套读取器命中的大码也在 result 里）
    big_side = small_side = None
    for _, tid, _, meta in result:
        if tid == TAG_BIG_ID and big_side is None and meta:
            big_side = meta[0]
        elif tid == TAG_SMALL_ID and small_side is None and meta:
            small_side = meta[0]
    with LOCK_STATS:
        fps, dms, dhz = (STATE["fps"], STATE["det_ms"], STATE["det_hz"])
        hz_cfg, temp_c = STATE["detect_hz_cur"], STATE["temp_c"]
        reproj_px = STATE["reproj_px"]
        gate_rejects = STATE["gate_rejects"]
        tag_used = STATE["tag_used"]
        big_scan, nested_hit = STATE["big_scan"], STATE["nested_hit"]
    age_ms = (time.monotonic() - res_ts) * 1000
    h._json({
        "mode": get_mode(),
        "profile": STATE["profile"],
        "h264_ok": bool(STATE.get("h264_ok", False)),
        "fx": round(float(K[0, 0]), 1) if K is not None else None,
        "fps": round(fps, 1), "det_ms": round(dms, 2),
        "det_hz": round(dhz, 1),
        "detect_hz_cfg": round(hz_cfg, 1),
        "temp_c": temp_c,
        "reproj_px": round(reproj_px, 2),
        "gate_rejects": gate_rejects,
        "tag_used": tag_used,
        "tag_score": round(float(STATE.get("tag_score", 0.0)), 2),
        "fusion_hits": int(STATE.get("fusion_hits", 0)),
        "fusion_rejects": int(STATE.get("fusion_rejects", 0)),
        "fusion_unresolved": int(STATE.get("fusion_unresolved", 0)),
        "ch_big": {"detected": big_side is not None,
                   "side_px": round(big_side, 1) if big_side else None},
        "ch_small": {"detected": small_side is not None,
                     "side_px": round(small_side, 1) if small_side else None},
        "big_scan": bool(big_scan),
        "nested": bool(nested_hit),
        "targets": len(result), "id": tid_out,
        "pose": pose_out, "center": center_out,
        "side_px": side_out, "yaw": yaw_out,
        "pitch": pitch_out, "roll": roll_out,
        "pose_age_ms": round(age_ms),
        "stale": bool(result) and age_ms > STALE_S * 1000,
        "alt": round(STATE["alt"], 2),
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
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), StreamHandler)
    print(f"[vision_service] v3.1 ready on :{PORT} (mode={get_mode()} "
          f"profile={STATE['profile']})", flush=True)
    a_info = (f"路A udp://{STREAM_A_GROUP}:{STREAM_A_PORT}"
              if STREAM_A_ENABLE else "路A 已禁用(UAV_ENABLE_A=0)")
    print(f"[vision_service] {a_info} | iface={STREAM_IFACE}", flush=True)
    print(f"[vision_service] 检测档 idle={DETECT_HZ_IDLE:.0f}Hz tag={DETECT_HZ_TAG:.0f}Hz "
          f"| 过温阈值 {THERMAL_LIMIT_C:.0f}°C | RC 接管检测="
          f"{'on' if RC_TAKEOVER_ON else 'off'} | armed 保护="
          f"{'on' if RESTART_GUARD else 'off'} ({ARMED_FILE})", flush=True)
    srv.serve_forever()
