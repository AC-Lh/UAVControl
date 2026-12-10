"""pi/vision_cameras.py 的抽象层测试（ARCH-CAM）。

约束：本机无 picamera2/libcamera，模块必须在缺少依赖时可导入；
FfmpegSource 依赖本机 ffmpeg（Windows/WSL 侧存在）。
"""
import os
import shutil
import sys

import numpy as np
import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "pi"))

import vision_cameras as vc  # noqa: E402


class DummySource(vc.FrameSource):
    """契约测试用假源：返回固定帧序列。"""

    start_retry_delay = 7.0
    run_retry_delay = 2.0

    def __init__(self, profile, frames=3):
        self.p = profile
        self.frames = frames
        self.opened = False
        self.closed = False
        self._i = 0

    def open(self):
        self.opened = True

    def read(self):
        if self._i >= self.frames:
            raise vc.CameraError("假源帧序列耗尽")
        frame = np.zeros((self.p.height, self.p.width, 3), np.uint8)
        self._i += 1
        return frame, 0.0, 0

    def close(self):
        self.closed = True

    def is_healthy(self):
        return self.opened and not self.closed


def test_factory_registry_contains_builtin_sources():
    for name in ("picamera2", "ffmpeg", "v4l2"):
        assert name in vc.CameraFactory._REGISTRY


def test_factory_unknown_source_raises():
    profile = vc.CameraProfile(role="down", source="not_a_kind")
    with pytest.raises(vc.CameraError, match="未知相机来源类型"):
        vc.CameraFactory.create(profile)


def test_factory_register_custom_source():
    vc.CameraFactory.register("dummy", DummySource)
    try:
        profile = vc.CameraProfile(role="forward", source="dummy")
        src = vc.CameraFactory.create(profile)
        assert isinstance(src, DummySource)
    finally:
        vc.CameraFactory._REGISTRY.pop("dummy", None)


def test_picamera2_source_import_safe_without_picamera2():
    # 开发机无 picamera2：构造直接抛 CameraError，模块导入不受影响
    profile = vc.CameraProfile(role="down", source="picamera2")
    if vc.HAVE_PICAMERA2:
        src = vc.CameraFactory.create(profile)
        assert src.h264_supported()
    else:
        with pytest.raises(vc.CameraError, match="picamera2"):
            vc.CameraFactory.create(profile)


def test_v4l2_placeholder_not_implemented():
    profile = vc.CameraProfile(role="forward", source="v4l2")
    src = vc.CameraFactory.create(profile)
    with pytest.raises(vc.CameraError, match="尚未实现"):
        src.open()
    assert not src.h264_supported()


def test_ffmpeg_source_requires_url():
    profile = vc.CameraProfile(role="down", source="ffmpeg")
    src = vc.CameraFactory.create(profile)
    with pytest.raises(vc.CameraError, match="url"):
        src.open()


@pytest.mark.skipif(shutil.which("ffmpeg") is None,
                    reason="本机 PATH 无 ffmpeg（Pi/CI 上真实执行）")
def test_ffmpeg_source_broken_url_read_raises():
    # 不可达地址：ffmpeg 启动后立即 EOF -> read 抛 CameraError（3s 重试由调用方处理）
    profile = vc.CameraProfile(role="down", source="ffmpeg",
                               url="rtsp://127.0.0.1:1/nothing")
    src = vc.CameraFactory.create(profile)
    try:
        src.open()
        with pytest.raises(vc.CameraError):
            src.read()
    finally:
        src.close()
    assert not src.is_healthy()


def test_dummy_source_contract_roundtrip():
    profile = vc.CameraProfile(role="down", source="dummy", width=8, height=6)
    src = DummySource(profile)
    src.open()
    assert src.is_healthy()
    count = 0
    try:
        while True:
            frame, ts, ns = src.read()
            assert frame.shape == (6, 8, 3)
            count += 1
    except vc.CameraError:
        pass
    assert count == 3
    src.close()
    assert src.closed


def test_camera_manager_builds_sources():
    vc.CameraFactory.register("dummy", DummySource)
    try:
        mgr = vc.CameraManager([
            vc.CameraProfile(role="down", source="dummy"),
            vc.CameraProfile(role="forward", source="dummy"),
        ])
        srcs = mgr.build()
        assert [s.p.role for s in srcs] == ["down", "forward"]
    finally:
        vc.CameraFactory._REGISTRY.pop("dummy", None)


def test_service_still_importable_after_camera_module():
    # 解耦后 vision_service 仍可导入（无 picamera2 环境），旧契约不破坏
    import vision_service as vs  # noqa: F401
    assert callable(vs.capture_loop)


def test_picamera_source_stores_pre_callback():
    profile = vc.CameraProfile(role="down", source="picamera2")
    if not vc.HAVE_PICAMERA2:
        pytest.skip("无 picamera2 环境")
    src = vc.CameraFactory.create(profile)
    src.set_pre_callback(lambda img: None)
    assert src._pre_cb is not None


def _fake_result(cx=320, cy=180, tid=0):
    """假 AprilTag 角点（4,2）与检测结果元组。"""
    corners = np.array([[cx - 50, cy - 50], [cx + 50, cy - 50],
                        [cx + 50, cy + 50], [cx - 50, cy + 50]],
                       np.float32)
    return [(corners, tid, None, None)]


def test_yuv_annotate_draws_when_detected():
    import time
    import vision_service as vs
    arr = np.zeros((vs.H * 3 // 2, vs.W), np.uint8)
    with vs.LOCK_RES:
        vs.STATE["result"] = (_fake_result(), time.monotonic())
    vs.yuv_annotate(arr)
    # Y 平面出现绿色亮度值（框/ID/十字），UV 平面出现对应色度
    assert arr[:vs.H].max() >= 150
    assert (arr[vs.H:] == 43).any() and (arr[vs.H:] == 21).any()


def test_yuv_annotate_no_result_is_noop():
    import vision_service as vs
    arr = np.zeros((vs.H * 3 // 2, vs.W), np.uint8)
    with vs.LOCK_RES:
        vs.STATE["result"] = ([], 0.0)
    vs.yuv_annotate(arr)
    assert arr.max() == 0  # 搜索态画面干净，零开销


def test_yuv_annotate_stale_result_is_noop():
    import time
    import vision_service as vs
    arr = np.zeros((vs.H * 3 // 2, vs.W), np.uint8)
    with vs.LOCK_RES:
        vs.STATE["result"] = (_fake_result(),
                              time.monotonic() - vs.STALE_S - 1.0)
    vs.yuv_annotate(arr)
    assert arr.max() == 0  # 检测停滞不画过期框（STALE 由 PlanMap 告警承载）


def test_yuv_annotate_tolerates_bad_input():
    import vision_service as vs
    bad = np.zeros((10, 10), np.uint8)  # 尺寸不符不应抛异常拖垮采集线程
    vs.yuv_annotate(bad)
