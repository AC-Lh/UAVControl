#!/usr/bin/env python3
"""vision_cameras.py — 相机来源抽象层 v1（ARCH-CAM）

FrameSource 统一契约：open() / read() / close() / is_healthy()。
  - Picamera2Source : CSI 相机（下视，逐行为等价迁移 capture_loop 的 picamera2 分支）
  - FfmpegSource    : 外部视频源（HTTP/RTSP/UDP-MPEGTS -> rawvideo BGR 管道）
  - V4l2Source      : 本地总线相机骨架（前置相机候选，实现后 register 即扩展）
CameraFactory：注册表模式；CameraProfile：单相机配置对象。

行为等价性约束：Picamera2Source / FfmpegSource 的 read() 与原 capture_loop /
capture_loop_http 逐行为一致（YUV->BGR、cap_ts/cap_ns 时序、buffer_age 日志、
probe 策略、stderr 落盘 vsrc.log、重试延迟），迁移不改任何数值参数。
检测/编码/双路发送（process_frame 及其下游）不依赖来源类型。
"""
import os
import subprocess
import time
from abc import ABC, abstractmethod

import numpy as np
import cv2

# picamera2 仅 Pi 上存在；缺失时模块可导入（单测/开发机环境）
try:
    from picamera2 import Picamera2, MappedArray
    from picamera2.encoders import H264Encoder
    from libcamera import controls
    HAVE_PICAMERA2 = True
except Exception:
    Picamera2 = H264Encoder = controls = MappedArray = None
    HAVE_PICAMERA2 = False

# VIS-03：相机按测量设备而非"人眼观看"配置。默认启动后锁定曝光/增益/
# 白平衡，避免下降过程中 AE/AWB 突变改变标签对比度；UAV_LOCK_AE=0 可关。
_LOCK_AE = os.environ.get("UAV_LOCK_AE", "1").strip().lower() \
    not in ("0", "false", "no", "off")
# 连续对焦速度默认 Normal：Fast 在下降/阴影切换时容易来回搜索导致丢标。
_AF_SPEED = os.environ.get("UAV_AF_SPEED", "normal").strip().lower()


class CameraError(Exception):
    """相机来源启动/读取失败；调用方按 retry_delay 重建。"""


class CameraProfile:
    """单相机配置对象（ARCH-CAM）：来源/尺寸/对焦/检测开关/外部 URL。"""

    def __init__(self, role, source, width=640, height=360, focus="",
                 af_range="full", detect_enabled=True, url=None):
        self.role = role                    # "down" / "forward" / ...
        self.source = source                # 工厂键："picamera2" / "ffmpeg" / "v4l2"
        self.width = int(width)
        self.height = int(height)
        self.focus = focus                  # 屈光度字符串，空=连续自动对焦
        self.af_range = af_range            # full / macro / normal
        self.detect_enabled = bool(detect_enabled)
        self.url = url                      # FfmpegSource 输入地址

    def __repr__(self):
        return (f"CameraProfile(role={self.role!r}, source={self.source!r}, "
                f"{self.width}x{self.height}, detect={self.detect_enabled})")


class FrameSource(ABC):
    """相机来源统一契约。read() 返回 (BGR帧, wall_ts, monotonic_ns)。"""

    start_retry_delay = 5.0                 # open() 失败后的重建延迟
    run_retry_delay = 1.0                   # 运行期异常后的重建延迟

    def __init__(self, profile):
        self.p = profile

    def set_sink(self, sink):
        """可选推模式消费者（picamera2 硬编的 Output 回调对象）。"""
        self._sink = sink

    def set_pre_callback(self, fn):
        """可选帧前置处理（picamera2 pre_callback）：在帧写入编码器/各流
        之前就地修改——用于把检测框画进硬编输入（单路带框流）。"""
        self._pre_cb = fn

    @abstractmethod
    def open(self):
        """初始化并启动采集。失败抛 CameraError，调用方按 retry_delay 重建。"""

    @abstractmethod
    def read(self):
        """阻塞取一帧。失败/断流抛 CameraError。"""

    @abstractmethod
    def close(self):
        """释放资源（幂等）。"""

    @abstractmethod
    def is_healthy(self):
        """帧龄健康检查（供外部看门狗）。"""

    def h264_supported(self):
        """是否具备硬件 H.264 编码能力（决定路A 是否可用）。"""
        return False

    def start_h264(self, h264_cfg=None):
        raise CameraError("该来源不支持硬件 H.264 编码")

    def stop_h264(self):
        pass

    def h264_active(self):
        return False


class Picamera2Source(FrameSource):
    """CSI 相机来源（下视现有实现，等价迁移）。

    start_retry_delay=5.0（原启动失败重试）/ run_retry_delay=1.0（原采集
    异常重建）；硬编会话随相机生命周期，open() 不启动编码器——由调用方
    按 ARCH-05 控制重试与降级节奏。
    """

    start_retry_delay = 5.0
    run_retry_delay = 1.0

    def __init__(self, profile):
        if not HAVE_PICAMERA2:
            raise CameraError("picamera2/libcamera 不可用（开发机/无相机环境）")
        self.p = profile
        self.picam2 = None
        self._encoder = None
        self._last_frame_mono = None
        self._n = 0
        self._pre_cb = None

    # ---- FrameSource 契约 ----
    def open(self):
        try:
            self.picam2 = Picamera2()
            # 主码流必须 YUV420：H264Encoder 只吃 YUV420；OpenCV 侧每帧
            # COLOR_YUV2BGR_I420 转 BGR 再检测/标注。buffer_count=3：
            # 取帧滞后从默认 ~5 帧降到 ~2 帧（51fps 下省 ~60ms）。
            cfg = self.picam2.create_video_configuration(
                main={"size": (self.p.width, self.p.height), "format": "YUV420"},
                controls={"FrameDurationLimits": (2000, 19500)},
                buffer_count=3)
            self.picam2.configure(cfg)
            self._apply_focus()
            # 单路带框流（ARCH-CAM）：pre_callback 在帧写入编码器/各流之前
            # 调用，就地修改会反映到 H.264 编码输入——检测框由业务侧注入。
            # 注意：picamera2 传入的是 libcamera.Request 而非数组，必须经
            # MappedArray(request, "main") 取得可写缓冲区，否则静默失效。
            if self._pre_cb is not None:
                self.picam2.pre_callback = self._make_pre_bridge(self._pre_cb)
            self.picam2.start()
            self._last_frame_mono = time.monotonic()
            if not self.p.focus:
                try:
                    self.picam2.set_controls(
                        {"AfTrigger": controls.AfTriggerEnum.Start})
                except Exception:
                    pass
            self._lock_exposure()
        except Exception as e:
            self.close()
            raise CameraError(f"相机启动失败: {e}") from e

    def _lock_exposure(self):
        """VIS-03：预热后把 AE/AWB 当前值写成手动，锁定测量工况。

        启动场景（地面/甲板）与下降场景的光照接近；锁定后标签灰度对比度
        不再随云影/逆光变化。元数据不可用或控制不支持时保持自动，不阻断启动。
        """
        if not _LOCK_AE:
            return
        try:
            time.sleep(0.8)                    # 让 AE/AWB 先收敛
            md = self.picam2.capture_metadata()
            exp = int(md.get("ExposureTime", 0) or 0)
            gain = float(md.get("AnalogueGain", 0.0) or 0.0)
            gains = md.get("ColourGains")
            if exp <= 0 or gain <= 0:
                print("[ae] 元数据无效，保持自动曝光", flush=True)
                return
            ctl = {"AeEnable": False, "ExposureTime": exp,
                   "AnalogueGain": gain}
            if gains:
                ctl["AwbEnable"] = False
                ctl["ColourGains"] = tuple(float(g) for g in gains)
            self.picam2.set_controls(ctl)
            print("[ae] 已锁定 ExposureTime=%dus Gain=%.2f ColourGains=%s"
                  % (exp, gain, ctl.get("ColourGains")), flush=True)
        except Exception as e:
            print(f"[ae] 锁定失败(保持自动): {e}", flush=True)

    def _apply_focus(self):
        """对焦控制（IMX708）：默认连续自动对焦；设了屈光度则固定焦点。"""
        try:
            if self.p.focus:
                lp = float(self.p.focus)
                self.picam2.set_controls(
                    {"AfMode": controls.AfModeEnum.Manual, "LensPosition": lp})
                print(f"[af] 手动对焦 LensPosition={lp} (≈{100 / lp:.0f}cm)",
                      flush=True)
            else:
                rmap = {"full": controls.AfRangeEnum.Full,
                        "macro": controls.AfRangeEnum.Macro,
                        "normal": controls.AfRangeEnum.Normal}
                for r in [self.p.af_range] + [x for x in
                                              ("full", "macro", "normal")
                                              if x != self.p.af_range]:
                    try:
                        speed = (controls.AfSpeedEnum.Fast
                                 if _AF_SPEED == "fast"
                                 else controls.AfSpeedEnum.Normal)
                        self.picam2.set_controls(
                            {"AfMode": controls.AfModeEnum.Continuous,
                             "AfRange": rmap[r],
                             "AfSpeed": speed})
                        print(f"[af] 连续自动对焦 AfRange={r} "
                              f"AfSpeed={_AF_SPEED}", flush=True)
                        break
                    except Exception:
                        continue
        except Exception as e:
            print(f"[af] 设置失败(忽略): {e}", flush=True)

    def _make_pre_bridge(self, fn):
        """把 libcamera.Request 桥接为可写数组回调（pre_callback 适配层）。

        MappedArray(request, "main") 退出时写回缓冲区，修改即进入编码输入。
        同时取本帧采集单调时钟（SensorTimestamp，取不到回退当前时刻）传给
        回调，供 H.264 SEI 时间戳使用。异常只在首次打印，避免刷屏。
        """
        reported = [False]

        def _bridge(request):
            try:
                ts_ns = 0
                for getter in (lambda: request.get_metadata(),
                               lambda: request.request.metadata,
                               lambda: request.metadata):
                    try:
                        md = getter()
                        ts_ns = int(md.get("SensorTimestamp", 0) or 0)
                    except Exception:
                        ts_ns = 0
                    if ts_ns > 0:
                        break
                if ts_ns <= 0:
                    ts_ns = time.monotonic_ns()
                with MappedArray(request, "main") as m:
                    try:
                        fn(m.array, ts_ns)
                    except TypeError:
                        fn(m.array)   # 兼容只接一个参数的旧回调
            except Exception as e:
                if not reported[0]:
                    reported[0] = True
                    print(f"[annotate] pre_callback 异常（首次，后续静默）: {e}",
                          flush=True)
        return _bridge

    def read(self):
        # YUV420(I420) -> BGR；Y 平面全分辨率，灰度检测不受色度抽样影响
        yuv = self.picam2.capture_array()
        cap_ts = time.time()
        cap_ns = time.monotonic_ns()
        self._last_frame_mono = time.monotonic()
        self._n += 1
        # 缓冲驻留测量：SensorTimestamp 与当前单调钟之差 = 帧在相机内部
        # 缓冲等待时长（不含后续处理）。≈280ms 说明延迟在取帧，很小则在地面端。
        if self._n % 50 == 0:
            try:
                md = self.picam2.capture_metadata()
                sts = md.get("SensorTimestamp")
                if sts is not None:
                    buf_ms = (time.monotonic() * 1e9 - sts) / 1e6
                    print(f"[capture] buffer_age_ms={buf_ms:.0f}", flush=True)
            except Exception:
                pass
        frame = cv2.cvtColor(np.ascontiguousarray(yuv), cv2.COLOR_YUV2BGR_I420)
        return frame, cap_ts, cap_ns

    def close(self):
        try:
            if self._encoder is not None and self.picam2 is not None:
                self.picam2.stop_recording()
        except Exception:
            pass
        try:
            if self.picam2 is not None:
                self.picam2.stop()
                self.picam2.close()
        except Exception:
            pass
        self._encoder = None
        self.picam2 = None

    def is_healthy(self):
        return (self._last_frame_mono is not None
                and time.monotonic() - self._last_frame_mono < 3.0)

    # ---- 硬编（路A）----
    def h264_supported(self):
        return HAVE_PICAMERA2

    def start_h264(self, h264_cfg=None):
        if self.picam2 is None:
            raise CameraError("相机未启动")
        bitrate, fps, iperiod = h264_cfg
        # constrained baseline = 无 B 帧 + CAVLC，解码端无需重排缓冲，延迟最低；
        # iperiod 按"关键帧间隔 0.3s"反算；enable_sps_framerate 把标称帧率写进
        # SPS timing（raw 裸流无 PTS，误判帧率会缓冲堆积）。
        enc = H264Encoder(bitrate=bitrate, repeat=True,
                          iperiod=iperiod,
                          profile="constrained baseline",
                          framerate=int(round(fps)),
                          enable_sps_framerate=True)
        try:
            self.picam2.start_recording(enc, self._sink)
        except Exception:
            # 启动失败必须收口：否则 _encoder 非 None 会让 h264_active() 误报可用
            self.stop_h264()
            raise
        self._encoder = enc

    def stop_h264(self):
        try:
            if self._encoder is not None and self.picam2 is not None:
                self.picam2.stop_recording()
        except Exception:
            pass
        self._encoder = None

    def h264_active(self):
        return self._encoder is not None


class FfmpegSource(FrameSource):
    """外部视频源（视频注入/网络相机）：ffmpeg 读 HTTP/RTSP/UDP -> BGR。"""

    start_retry_delay = 3.0
    run_retry_delay = 3.0

    def __init__(self, profile):
        self.p = profile
        self.proc = None
        self._last_frame_mono = None

    def open(self):
        url = self.p.url
        if not url:
            raise CameraError("FfmpegSource 需要 profile.url")
        nbytes = self.p.width * self.p.height * 3
        self._nbytes = nbytes
        # UDP/MPEG-TS 需要更大探测窗口（32B 只适合已知格式低延迟 RTSP）；
        # 显式指定格式避免大 probesize 与直连推流形成死锁。
        if url.startswith("rtsp://"):
            probe = ["-probesize", "32", "-analyzeduration", "0",
                     "-rtsp_transport", "tcp"]
        elif url.startswith("http://") or url.startswith("https://"):
            probe = ["-f", "mjpeg", "-probesize", "65536",
                     "-analyzeduration", "0"]
        else:
            probe = ["-f", "mpegts", "-probesize", "32768",
                     "-analyzeduration", "0"]
        # stderr 留档便于排障；目录不存在时（开发机/单测）静默丢弃
        errf = None
        try:
            errf = open(os.path.expanduser("~/vision/vsrc.log"), "ab")
        except OSError:
            errf = None
        try:
            self.proc = subprocess.Popen(
                ["ffmpeg", "-hide_banner", "-loglevel", "error",
                 "-fflags", "nobuffer", "-flags", "low_delay"]
                + probe
                + ["-i", url, "-vf", "scale=%d:%d" % (self.p.width, self.p.height),
                   "-pix_fmt", "bgr24", "-f", "rawvideo", "-"],
                stdout=subprocess.PIPE,
                stderr=errf if errf is not None else subprocess.DEVNULL,
                bufsize=nbytes)
        except Exception:
            # Popen 失败（ffmpeg 缺失/参数错误）不能让已打开的日志句柄悬挂：
            # 采集循环会每 retry_delay 重试一次，逐次泄漏最终耗尽 fd。
            self.proc = None
            raise
        finally:
            # 子进程已复制/继承 stderr 描述符，父进程不需要保留该句柄
            if errf is not None:
                try:
                    errf.close()
                except Exception:
                    pass
        self._last_frame_mono = time.monotonic()

    def read(self):
        proc = self.proc
        if proc is None or proc.stdout is None:
            raise CameraError("外部源已关闭")
        # 读取超时：进程活着但停发帧时不能让采集线程无限阻塞（POSIX 用
        # select；Windows 无管道 select，保持阻塞由调用侧看门狗兜底）
        if os.name != "nt":
            try:
                import select
                ready, _, _ = select.select([proc.stdout], [], [], 5.0)
                if not ready:
                    raise CameraError("外部源读取超时（5s 无新帧）")
            except CameraError:
                raise
            except Exception:
                pass
        buf = proc.stdout.read(self._nbytes)
        if len(buf) < self._nbytes:
            raise CameraError("外部源断流")
        cap_ts = time.time()
        cap_ns = time.monotonic_ns()
        self._last_frame_mono = time.monotonic()
        frame = np.frombuffer(buf, np.uint8).reshape(
            self.p.height, self.p.width, 3).copy()
        return frame, cap_ts, cap_ns

    def close(self):
        proc, self.proc = self.proc, None
        if proc is None:
            return
        try:
            if proc.poll() is None:
                proc.kill()
                # 回收子进程：只 kill 不 wait 会留下僵尸并触发
                # subprocess 的 "still running" 资源告警。
                try:
                    proc.wait(timeout=2.0)
                except Exception:
                    pass
        except Exception:
            pass
        finally:
            try:
                if proc.stdout is not None:
                    proc.stdout.close()
            except Exception:
                pass

    def is_healthy(self):
        if self.proc is None or self.proc.poll() is not None:
            return False
        return (self._last_frame_mono is not None
                and time.monotonic() - self._last_frame_mono < 3.0)


class V4l2Source(FrameSource):
    """本地总线相机骨架（前置 USB/CSI 候选）。前置相机接入时补全实现。"""

    def open(self):
        raise CameraError("v4l2 来源尚未实现（前置相机接入时补全）")

    def read(self):
        raise CameraError("v4l2 来源尚未实现")

    def close(self):
        pass

    def is_healthy(self):
        return False


class CameraFactory:
    """注册表工厂：新相机类型 register() 一行接入，核心业务零改动。"""

    _REGISTRY = {
        "picamera2": Picamera2Source,
        "ffmpeg": FfmpegSource,
        "v4l2": V4l2Source,
    }

    @classmethod
    def register(cls, name, source_cls):
        cls._REGISTRY[name] = source_cls

    @classmethod
    def create(cls, profile):
        source_cls = cls._REGISTRY.get(profile.source)
        if source_cls is None:
            raise CameraError(
                f"未知相机来源类型 {profile.source!r}（已注册: "
                f"{sorted(cls._REGISTRY)}）")
        return source_cls(profile)


class CameraManager:
    """多相机编排（v1：单相机等价迁移；多相机为前置接入预留）。"""

    def __init__(self, profiles):
        self.profiles = list(profiles)

    def build(self):
        return [CameraFactory.create(p) for p in self.profiles]
