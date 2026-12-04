"""pi/vision_service.py 的纯函数级测试（QUAL-07）。

约束：Pi 上的 picamera2/libcamera/fcntl 在本机不存在，模块必须在缺少这些
依赖时也能 import（代码里用 try/except 兜底），否则本测试无法运行。
"""
import os
import sys
import time
import types

import numpy as np
import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "pi"))

import vision_service as vs  # noqa: E402


class FakeHandler:
    """最小化替身：只记录 handler 写回的 JSON 与状态码。"""

    def __init__(self):
        self.payload = None
        self.code = None

    def _json(self, obj, code=200):
        self.payload = obj
        self.code = code

    def _text(self, code, body, ctype="text/plain"):
        self.payload = body
        self.code = code


def test_import_without_picamera2():
    # 开发机/单测环境没有 picamera2，模块仍应可导入并保留占位 Output 基类
    assert vs.HAVE_PICAMERA2 is False or vs.HAVE_PICAMERA2 is True
    assert issubclass(vs.StreamAOutput, vs.Output)


def test_routes_cover_expected_endpoints():
    expected = {
        ("GET", "/"),
        ("GET", "/mode"),
        ("GET", "/profile"),
        ("POST", "/profile"),
        ("GET", "/watch"),
        ("GET", "/status"),
        ("GET", "/health"),
        ("GET", "/stream"),
        ("GET", "/raw"),
    }
    assert expected.issubset(set(vs.ROUTES))
    for handler in vs.ROUTES.values():
        assert callable(handler)


def test_log_has_monotonic_stamp(capsys):
    vs.log("guard-test")
    out = capsys.readouterr().out
    assert "m=" in out and "guard-test" in out


def test_profile_mapping_and_mode_compat(monkeypatch):
    monkeypatch.setitem(vs.STATE, "profile", "vision")
    monkeypatch.setitem(vs.STATE, "mode", "vision")
    # task ⇒ 识别模式（检测开）
    old_profile, old_mode = vs.set_profile("task")
    assert (old_profile, old_mode) == ("vision", "vision")
    assert vs.STATE["profile"] == "task"
    assert vs.get_mode() == "vision"
    # observe ⇒ 观测模式
    vs.set_profile("observe")
    assert vs.STATE["profile"] == "observe"
    assert vs.get_mode() == "observe"
    # /mode 仍向后兼容，并同步 profile
    vs.set_mode("vision")
    assert vs.get_mode() == "vision"
    assert vs.STATE["profile"] == "vision"
    # 非法档
    assert vs.set_profile("bogus") is None


def test_profile_handler_sets_mode_and_rejects_bad_value():
    h = FakeHandler()
    vs._h_profile(h, {"value": ["task"]})
    assert h.code == 200 and h.payload["ok"] is True
    assert h.payload["profile"] == "task" and h.payload["mode"] == "vision"

    h2 = FakeHandler()
    vs._h_profile(h2, {"value": ["bogus"]})
    assert h2.code == 400 and h2.payload["ok"] is False


def test_watch_handler_marks_client(monkeypatch):
    monkeypatch.setitem(vs.STATE, "last_watch_client", 0.0)
    monkeypatch.setattr(vs, "B_ON_DEMAND", True)
    h = FakeHandler()
    vs._h_watch(h, {})
    assert h.payload["ok"] is True
    assert vs.STATE["last_watch_client"] > 0.0
    assert vs.watch_active() is True


def test_b_on_demand_gate(monkeypatch):
    monkeypatch.setattr(vs, "STREAM_B_ENABLE", True)
    monkeypatch.setattr(vs, "B_ON_DEMAND", True)
    monkeypatch.setitem(vs.STATE, "last_watch_client", 0.0)
    monkeypatch.setitem(vs.STATE, "last_stream_client", 0.0)
    now = time.monotonic()
    # 无 /watch、无 /stream → 不需要编码/发送（省带宽）
    assert vs.stream_b_needed(now) is False
    # 刚有 /watch → 需要
    monkeypatch.setitem(vs.STATE, "last_watch_client", now)
    assert vs.stream_b_needed(now) is True
    # /watch 过期但 /stream 在连 → 仍需要
    monkeypatch.setitem(vs.STATE, "last_watch_client",
                        now - vs.WATCH_GRACE_S - 1)
    monkeypatch.setitem(vs.STATE, "last_stream_client", now)
    assert vs.stream_b_needed(now) is True
    # 默认（on_demand=0）不受 /watch 影响，保持现状
    monkeypatch.setattr(vs, "B_ON_DEMAND", False)
    monkeypatch.setitem(vs.STATE, "last_stream_client", 0.0)
    assert vs.stream_b_needed(now) is True


def test_detect_tier_switches_with_tag(monkeypatch):
    monkeypatch.setattr(vs, "DETECT_HZ_IDLE", 20.0)
    monkeypatch.setattr(vs, "DETECT_HZ_TAG", 30.0)
    monkeypatch.setitem(vs.THERMAL_STATE, "hot", False)
    monkeypatch.setitem(vs.MISSION, "running", False)
    assert vs.detect_hz_now(has_tag=False) == 20.0
    assert vs.detect_hz_now(has_tag=True) == 30.0


def test_detect_tier_thermal_downgrade_and_terminal_lock(monkeypatch):
    monkeypatch.setattr(vs, "DETECT_HZ_IDLE", 20.0)
    monkeypatch.setattr(vs, "DETECT_HZ_TAG", 30.0)
    monkeypatch.setitem(vs.THERMAL_STATE, "hot", True)
    monkeypatch.setitem(vs.MISSION, "running", False)
    # 过温：有 tag 时从 30 降到 20；无 tag 时已是最低档但不得低于红线
    assert vs.detect_hz_now(has_tag=True) == 20.0
    assert vs.detect_hz_now(has_tag=False) == 20.0
    # 末端阶段禁止降档
    monkeypatch.setitem(vs.MISSION, "running", True)
    monkeypatch.setitem(vs.MISSION, "phase", "DESCEND")
    assert vs.detect_hz_now(has_tag=True) == 30.0


def test_detect_hz_floor_is_20(monkeypatch):
    monkeypatch.setattr(vs, "DETECT_HZ_IDLE", 10.0)
    monkeypatch.setattr(vs, "DETECT_HZ_TAG", 12.0)
    monkeypatch.setitem(vs.THERMAL_STATE, "hot", False)
    monkeypatch.setitem(vs.MISSION, "running", False)
    assert vs.detect_hz_now(has_tag=False) == vs.DETECT_HZ_FLOOR


def test_terminal_phase_uses_alt_fallback(monkeypatch):
    monkeypatch.setitem(vs.MISSION, "phase", "ALIGN")
    monkeypatch.setitem(vs.STATE, "alt", 0.0)
    assert vs.terminal_phase() is False
    monkeypatch.setitem(vs.STATE, "alt", 3.0)
    assert vs.terminal_phase() is True
    # 下降/着陆阶段直接判末端（与 alt 无关）
    monkeypatch.setitem(vs.MISSION, "phase", "DESCEND")
    monkeypatch.setitem(vs.STATE, "alt", 30.0)
    assert vs.terminal_phase() is True
    # 任务收尾后 alt 属历史值，不再判末端
    monkeypatch.setitem(vs.MISSION, "phase", "DONE")
    monkeypatch.setitem(vs.STATE, "alt", 3.0)
    assert vs.terminal_phase() is False


def test_ctrl_allow_parsing(monkeypatch):
    nets = vs._parse_allow("192.168.1.0/24, 10.0.0.5 ,,bogus")
    assert len(nets) == 2
    monkeypatch.setattr(vs, "CTRL_ALLOW", nets)
    assert vs.ctrl_allowed("192.168.1.20") is True
    assert vs.ctrl_allowed("10.0.0.5") is True
    assert vs.ctrl_allowed("10.0.0.6") is False
    # 回环始终允许（部署脚本本机 curl /health）
    assert vs.ctrl_allowed("127.0.0.1") is True
    # 空白名单 = 不限制（默认，保持现状）
    monkeypatch.setattr(vs, "CTRL_ALLOW", [])
    assert vs.ctrl_allowed("8.8.8.8") is True


class _FakeFc:
    def __init__(self, armed=True, land_ok=True, rtl_ok=True):
        self._armed = armed
        self._land_ok = land_ok
        self._rtl_ok = rtl_ok
        self.modes = []
        self.texts = []

    def armed(self, timeout=1.0):
        return self._armed

    def set_mode(self, name, retries=5):
        self.modes.append(name)
        if name == "LAND":
            return self._land_ok
        if name == "RTL":
            return self._rtl_ok
        return False

    def statustext(self, text, sev=6):
        self.texts.append(text)


class _FakeCtrl:
    def __init__(self):
        self.messages = []

    def broadcast(self, text):
        self.messages.append(text)


def test_safe_land_unarmed_does_not_switch_mode():
    fc, ctrl = _FakeFc(armed=False), _FakeCtrl()
    assert vs.safe_land(fc, ctrl, "测试") is True
    assert fc.modes == []
    assert ctrl.messages == []


def test_safe_land_falls_back_to_rtl():
    fc, ctrl = _FakeFc(armed=True, land_ok=False, rtl_ok=True), _FakeCtrl()
    assert vs.safe_land(fc, ctrl, "操作员中止") is True
    assert fc.modes == ["LAND", "RTL"]
    assert any("LAND 失败，已切 RTL" in m for m in ctrl.messages)


def test_safe_land_both_fail_reports_manual():
    fc, ctrl = _FakeFc(armed=True, land_ok=False, rtl_ok=False), _FakeCtrl()
    assert vs.safe_land(fc, ctrl, "任务异常") is False
    assert fc.modes == ["LAND", "RTL"]
    assert any("需人工接管" in m for m in ctrl.messages)


def test_stamp_jpeg_inserts_com_segment():
    data = b"\xff\xd8\xff\xd9"
    stamped = vs._stamp_jpeg(data, 123456789)
    assert stamped[:2] == b"\xff\xd8"
    assert b"PLMAP_TS=123456789" in stamped
    assert stamped.endswith(b"\xff\xd9")
    # 非 JPEG / 无时间戳原样返回
    assert vs._stamp_jpeg(b"abc", 1) == b"abc"
    assert vs._stamp_jpeg(data, 0) == data


def test_reproj_rmse_helper(monkeypatch):
    import numpy as np

    k = np.array([[300.0, 0.0, 320.0],
                  [0.0, 300.0, 180.0],
                  [0.0, 0.0, 1.0]])
    monkeypatch.setattr(vs, "K", k)
    monkeypatch.setattr(vs, "DIST", np.zeros(5))
    objp = vs._objp(0.08)
    rv = np.zeros((3, 1))
    tv = np.array([[0.0], [0.0], [1.0]])
    proj, _ = vs.cv2.projectPoints(objp, rv, tv, k, np.zeros(5))
    assert vs._reproj_rmse(objp, proj, rv, tv) < 1e-6
    bad = proj.copy()
    bad[0, 0, 0] += 5.0
    assert vs._reproj_rmse(objp, bad, rv, tv) > 1.0


def test_pose_gate_confirm_and_jump(monkeypatch):
    import numpy as np

    monkeypatch.setattr(vs, "TAG_CONFIRM", 3)
    monkeypatch.setattr(vs, "REPROJ_MAX", 0.0)
    monkeypatch.setattr(vs, "POSE_JUMP_M", 0.3)
    monkeypatch.setattr(vs, "POSE_JUMP_DEG", 20.0)
    vs.POSE_STATE.clear()
    pos = np.array([0.0, 0.0, 1.0])
    assert vs._pose_gate(0, pos, 0.0, 0.2, 100.0) == (False, "confirm")
    assert vs._pose_gate(0, pos, 0.0, 0.2, 100.1) == (False, "confirm")
    assert vs._pose_gate(0, pos, 0.0, 0.2, 100.2) == (True, "ok")
    ok, reason = vs._pose_gate(0, pos + np.array([1.0, 0, 0]), 0.0, 0.2, 100.3)
    assert ok is False and reason == "jump"
    vs.POSE_STATE.clear()
    monkeypatch.setattr(vs, "TAG_CONFIRM", 1)
    assert vs._pose_gate(0, pos, 0.0, 5.0, 101.0)[0] is True  # REPROJ_MAX=0 不拦
    monkeypatch.setattr(vs, "REPROJ_MAX", 1.0)
    assert vs._pose_gate(0, pos, 0.0, 5.0, 102.0) == (False, "reproj")


def test_vision_read_falls_back_to_fresh_tag(monkeypatch):
    import time

    monkeypatch.setattr(vs, "DUAL_TAG", True)
    monkeypatch.setattr(vs, "TAG_SWITCH_ALT", 5.0)
    monkeypatch.setattr(vs, "TAG_BIG_ID", 0)
    monkeypatch.setattr(vs, "TAG_SMALL_ID", 1)
    now = time.monotonic()
    big = (vs.np.array([0.1, 0.0, 1.0]), 1.0, 0.0)
    small = (vs.np.array([0.2, 0.0, 0.3]), 0.3, 0.0)
    with vs.LOCK_RES:
        vs.STATE["cands"] = {0: big, 1: small}
        vs.STATE["cand_ts"] = now
    with vs.LOCK_POSE:
        vs.CAND_META.clear()
        vs.CAND_META[0] = {"ts": now, "reproj": 0.2}
        vs.CAND_META[1] = {"ts": now - 1.0, "reproj": 0.2}
    # alt<5 优先小码，但小码已陈旧 >0.2s → 回退大码
    assert vs.vision_read(alt=1.0)[0] is big[0]
    assert vs._USED_TAG[0] == "big"


def test_control_require_auth_blocks_open_channel(monkeypatch):
    monkeypatch.setattr(vs, "REQUIRE_AUTH", True)
    monkeypatch.setattr(vs, "CTRL_ALLOW", [])
    monkeypatch.setattr(vs, "CTRL_TOKEN", "")
    c = vs.Control(port=0)
    assert c.enabled is False
    assert c.srv is None


def test_control_require_auth_allows_explicit_allowlist(monkeypatch):
    monkeypatch.setattr(vs, "REQUIRE_AUTH", True)
    monkeypatch.setattr(vs, "CTRL_ALLOW",
                        [vs.ipaddress.ip_network("127.0.0.0/8")])
    monkeypatch.setattr(vs, "CTRL_TOKEN", "")
    c = vs.Control(port=0)
    try:
        assert c.enabled is True
        assert c.srv is not None
    finally:
        if c.srv is not None:
            c.srv.close()


def test_process_frame_encodes_only_for_consumers(monkeypatch):
    frame = np.zeros((vs.H, vs.W, 3), dtype=np.uint8)
    snapshot = dict(vs.STATE)
    try:
        monkeypatch.setattr(vs, "STREAM_B_ENABLE", True)
        monkeypatch.setattr(vs, "B_ON_DEMAND", True)
        monkeypatch.setattr(vs, "JPEG_MIN_DT", 0.0)
        monkeypatch.setattr(vs, "OBSERVE_JPEG_MIN_DT", 0.0)
        monkeypatch.setitem(vs.STATE, "last_watch_client", 0.0)
        monkeypatch.setitem(vs.STATE, "last_stream_client", 0.0)
        monkeypatch.setitem(vs.STATE, "jpeg_ts", 0.0)
        # 无观众：不产出标注帧，也不喂灰度（observe 档）
        assert vs.process_frame(frame, time.time(), 0, mode="observe") is False
        assert vs.STATE["jpeg"] is None
        # 有 /watch：产出标注 JPEG 并推进 jpeg_id
        monkeypatch.setitem(vs.STATE, "last_watch_client", time.monotonic())
        assert vs.process_frame(frame, time.time(), 1, mode="observe") is True
        assert vs.STATE["jpeg"] is not None
        assert vs.STATE["jpeg_id"] == snapshot["jpeg_id"] + 1
    finally:
        vs.STATE.update(snapshot)


def test_thermal_read_missing_zone_returns_none():
    assert vs.read_temp_c("/nonexistent/thermal_zone0/temp") is None
