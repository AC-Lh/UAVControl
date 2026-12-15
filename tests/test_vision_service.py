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


def test_mode_and_profile_downgrade_rejected_while_mission_running(monkeypatch):
    # COM-03：任务运行中禁止把检测降到 observe，否则视觉环会丢标。
    monkeypatch.setitem(vs.MISSION, "running", True)
    h_mode = FakeHandler()
    vs._h_mode(h_mode, {"value": ["observe"]})
    assert h_mode.code == 409 and h_mode.payload["ok"] is False

    h_profile = FakeHandler()
    vs._h_profile(h_profile, {"value": ["observe"]})
    assert h_profile.code == 409 and h_profile.payload["ok"] is False

    monkeypatch.setitem(vs.MISSION, "running", False)


def test_jpeg_needed_only_by_stream_client(monkeypatch):    # B 路组播与 /watch 门禁已于 2026-12-07 删除：JPEG 只在 /stream 有客户端时编码
    monkeypatch.setitem(vs.STATE, "last_stream_client", 0.0)
    now = time.monotonic()
    assert vs.jpeg_needed(now) is False
    monkeypatch.setitem(vs.STATE, "last_stream_client", now)
    assert vs.jpeg_needed(now) is True
    # 客户端超过宽限期后停止编码
    monkeypatch.setitem(vs.STATE, "last_stream_client",
                        now - vs.CLIENT_GRACE_S - 1)
    assert vs.jpeg_needed(now) is False
    # 退役接口必须不复存在，防止 B 路门禁被误恢复
    assert not hasattr(vs, "stream_b_needed")
    assert not hasattr(vs, "watch_active")
    assert not hasattr(vs, "stream_b_worker")


class _FakeSock:
    def __init__(self):
        self.sent = []

    def sendto(self, data, addr):
        self.sent.append((data, addr))


def test_sei_nalu_carries_uuid_and_ascii_ts():
    nalu = vs._sei_nalu(123456789)
    assert nalu[0] == 0x06 and nalu[1] == 0x05      # SEI + user_data
    assert vs.SEI_UUID in nalu
    assert b"123456789" in nalu
    # 全部字节非 0x00：不会产生 0x000001/0x000000 竞争序列，无需去转义
    assert all(b != 0 for b in nalu)


def test_send_frame_prepends_sei_before_vcl(monkeypatch):
    monkeypatch.setattr(vs, "SEI_TS_ENABLE", True)
    vs.A_TS_Q.clear()
    vs.A_TS_Q.append(987654321)
    sock = _FakeSock()
    assert vs._send_frame(sock, [b"\x65abc"], "239.255.42.22", 57008) is True
    payload, addr = sock.sent[0]
    assert addr == ("239.255.42.22", 57008)
    # 4 字节起始码 + SEI 在 IDR slice 之前
    assert payload.startswith(b"\x00\x00\x00\x01\x06\x05")
    assert payload.index(b"987654321") < payload.index(b"\x65abc")
    assert len(vs.A_TS_Q) == 0


def test_send_frame_without_ts_has_no_sei(monkeypatch):
    monkeypatch.setattr(vs, "SEI_TS_ENABLE", True)
    vs.A_TS_Q.clear()
    sock = _FakeSock()
    assert vs._send_frame(sock, [b"\x65abc"], "239.255.42.22", 57008) is True
    payload, _ = sock.sent[0]
    assert b"\x06\x05" not in payload


def test_yuv_annotate_records_capture_ts():
    import numpy as np
    vs.A_TS_Q.clear()
    arr = np.zeros((vs.H * 3 // 2, vs.W), np.uint8)
    with vs.LOCK_RES:
        vs.STATE["result"] = ([], 0.0)
    vs.yuv_annotate(arr, 424242)
    assert list(vs.A_TS_Q) == [424242]   # 无目标也记录采集时刻
    vs.A_TS_Q.clear()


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
    def __init__(self, armed=True, land_ok=True, rtl_ok=True, alt=None):
        self._armed = armed
        self._land_ok = land_ok
        self._rtl_ok = rtl_ok
        self._alt = alt
        self.modes = []
        self.texts = []

    def armed(self, timeout=1.0):
        return self._armed

    def alt(self, timeout=0.4):
        return self._alt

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


def test_safe_land_low_altitude_lands_first():
    fc, ctrl = _FakeFc(armed=True, land_ok=False, rtl_ok=True, alt=1.0), _FakeCtrl()
    assert vs.safe_land(fc, ctrl, "操作员中止") is True
    assert fc.modes == ["LAND", "RTL"]
    assert any("已切 RTL" in m for m in ctrl.messages)


def test_safe_land_high_altitude_prefers_rtl():
    fc, ctrl = _FakeFc(armed=True, rtl_ok=True, alt=15.0), _FakeCtrl()
    assert vs.safe_land(fc, ctrl, "操作员中止") is True
    assert fc.modes == ["RTL"]


def test_safe_land_both_fail_reports_manual():
    fc, ctrl = _FakeFc(armed=True, land_ok=False, rtl_ok=False, alt=1.0), _FakeCtrl()
    assert vs.safe_land(fc, ctrl, "任务异常") is False
    assert fc.modes == ["LAND", "RTL"]
    assert any("需人工接管" in m for m in ctrl.messages)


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
    monkeypatch.setattr(vs, "FUSION_ON", False)   # 本用例验证旧回退路径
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


def test_vision_read_single_code_accepts_any_tag_id(monkeypatch):
    """单码模式（TAG_ID<0 = 任意 ID）不能只认默认 ID 0/1。

    回归：检测侧把任意 ID 的码存入 cands，旧 vision_read 只遍历
    TAG_BIG_ID/TAG_SMALL_ID，导致"检测得到却读不到"、控制持续丢标。
    """
    import time

    monkeypatch.setattr(vs, "DUAL_TAG", False)
    monkeypatch.setattr(vs, "TAG_ID", -1)
    now = time.monotonic()
    cand = (vs.np.array([0.1, 0.2, 1.0]), 1.0, 0.0)
    with vs.LOCK_RES:
        vs.STATE["cands"] = {5: cand}      # 非默认 ID
        vs.STATE["cand_ts"] = now
    with vs.LOCK_POSE:
        vs.CAND_META.clear()
        vs.CAND_META[5] = {"ts": now, "reproj": 0.2}
    pos, rng, _yaw = vs.vision_read(alt=None)
    assert pos is cand[0]
    assert rng == 1.0
    assert vs._USED_TAG[0] == ""          # 单码无 big/small 语义


def test_pose_gate_rebaselines_after_persistent_jump(monkeypatch):
    """连续跳变超过 0.5s 必须重建基线，否则视觉跟踪被永久拒绝。

    回归：旧实现只清 hits 不清 pos，飞机真实移动 >POSE_JUMP_M 后，
    新位置永远和旧基线比较，jump 门禁无限拒绝、再也回不来。
    """
    import numpy as np

    monkeypatch.setattr(vs, "TAG_CONFIRM", 1)
    monkeypatch.setattr(vs, "REPROJ_MAX", 0.0)
    monkeypatch.setattr(vs, "POSE_JUMP_M", 0.3)
    monkeypatch.setattr(vs, "POSE_JUMP_DEG", 20.0)
    vs.POSE_STATE.clear()
    pos = np.array([0.0, 0.0, 1.0])
    assert vs._pose_gate(0, pos, 0.0, 0.2, 100.0)[0] is True
    moved = pos + np.array([1.0, 0.0, 0.0])
    assert vs._pose_gate(0, moved, 0.0, 0.2, 100.2) == (False, "jump")
    # 0.6s 后（>0.5s 无正常检测）：旧基线失效，新位置应被接受
    assert vs._pose_gate(0, moved, 0.0, 0.2, 100.6)[0] is True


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
        monkeypatch.setattr(vs, "JPEG_MIN_DT", 0.0)
        monkeypatch.setattr(vs, "OBSERVE_JPEG_MIN_DT", 0.0)
        monkeypatch.setitem(vs.STATE, "last_stream_client", 0.0)
        monkeypatch.setitem(vs.STATE, "jpeg_ts", 0.0)
        # 无观众：不产出标注帧，也不喂灰度（observe 档）
        assert vs.process_frame(frame, time.time(), 0, mode="observe") is False
        assert vs.STATE["jpeg"] is None
        # /stream 有客户端：产出标注 JPEG 并推进 jpeg_id
        monkeypatch.setitem(vs.STATE, "last_stream_client", time.monotonic())
        assert vs.process_frame(frame, time.time(), 1, mode="observe") is True
        assert vs.STATE["jpeg"] is not None
        assert vs.STATE["jpeg_id"] == snapshot["jpeg_id"] + 1
    finally:
        vs.STATE.update(snapshot)


def test_thermal_read_missing_zone_returns_none():
    assert vs.read_temp_c("/nonexistent/thermal_zone0/temp") is None


# ---------------- 方案 A/B：双码互验、质量评分、EKF ----------------

def test_quality_score_penalizes_bad_pose():
    good = vs._quality_score(0.3, 0.02, 0.0)
    bad = vs._quality_score(2.5, 0.30, 0.4)
    assert 0.0 <= bad < good <= 1.0


def test_cross_tag_consistency_checks_center_and_ratio():
    cb = (np.array([0.02, -0.01, 2.0]), 2.0, 0.0)
    cs = (np.array([0.05, 0.02, 2.0]), 2.0, 0.0)
    mb = {"side": 80.0, "score": 0.8, "reproj": 0.5}
    ms = {"side": 80.0, "score": 0.7, "reproj": 0.6}
    ok, d, ratio = vs._cross_tag_ok(cb, cs, mb, ms)
    assert ok and d < 0.1 and abs(ratio - 1.0) < 1e-6

    far = (np.array([1.5, 1.5, 2.0]), 2.0, 0.0)
    ok2, d2, _ = vs._cross_tag_ok(far, cs, mb, ms)
    assert not ok2 and d2 > 1.0


def test_fuse_measurements_weights_by_quality():
    cb = (np.array([0.0, 0.0, 2.0]), 2.0, 0.0)
    cs = (np.array([0.2, 0.0, 2.0]), 2.0, 0.1)
    mb = {"score": 0.9, "reproj": 0.2}
    ms = {"score": 0.1, "reproj": 1.0}
    pos, _rng, theta, score, sigma = vs._fuse_measurements(cb, cs, mb, ms)
    assert pos[0] < 0.1          # 质量高的大码权重更大
    assert 0.0 < theta < 0.1
    assert 0.0 < score <= 1.0 and sigma > 0.0


def test_vision_ekf_gates_outlier():
    ekf = vs.VisionEKF()
    now = 100.0
    _out, accepted = ekf.update(
        np.array([0.0, 0.0, 2.0]), 0.0, 0.05, 0.08, 0.03, now)
    assert accepted
    _out, accepted = ekf.update(
        np.array([0.0, 0.0, 2.0]), 0.0, 0.05, 0.08, 0.03, now + 0.08)
    assert accepted
    _out, accepted = ekf.update(
        np.array([10.0, 10.0, 2.0]), 0.0, 0.05, 0.08, 0.03, now + 0.16)
    assert not accepted          # 10 m 跳变被新息门限拒绝


def test_vision_ekf_yaw_compensation_direction():
    ekf = vs.VisionEKF()
    now = 10.0
    ekf.update(np.array([1.0, 0.0, 2.0]), 0.0, 0.02, 0.03, 0.01, now)
    # θ 增加 90°：同一静止目标在机体系应转到 (0, 1)
    out, accepted = ekf.update(
        np.array([0.0, 1.0, 2.0]), np.pi / 2.0,
        0.02, 0.03, 0.01, now + 0.05)
    assert accepted
    assert np.allclose(out[0][:2], [0.0, 1.0], atol=0.15)


def test_fusion_read_prefers_higher_quality_tag_on_disagreement():
    vs.TAG_HEALTH.clear()
    now = 200.0
    cands = {
        vs.TAG_BIG_ID: (np.array([0.0, 0.0, 2.0]), 2.0, 0.0),
        vs.TAG_SMALL_ID: (np.array([2.0, 0.0, 2.0]), 2.0, 0.0),
    }
    meta = {
        vs.TAG_BIG_ID: {"ts": now, "score": 0.9, "reproj": 0.2,
                        "side": 100.0},
        vs.TAG_SMALL_ID: {"ts": now, "score": 0.2, "reproj": 1.5,
                          "side": 90.0},
    }
    out = vs._fusion_read(cands, meta, now, prior_trusted=True)
    assert out is not None and out[3] == "big"
    vs.TAG_HEALTH.clear()


def test_fusion_read_uses_ekf_prior_to_pick_healthy_tag():
    vs.TAG_HEALTH.clear()
    now = 300.0
    cands = {
        vs.TAG_BIG_ID: (np.array([0.0, 0.0, 2.0]), 2.0, 0.0),
        vs.TAG_SMALL_ID: (np.array([0.6, 0.0, 2.0]), 2.0, 0.0),
    }
    # 小码质量分略高，但几何上被污染；EKF 先验应选大码
    meta = {
        vs.TAG_BIG_ID: {"ts": now, "score": 0.70, "reproj": 0.6,
                        "side": 100.0},
        vs.TAG_SMALL_ID: {"ts": now, "score": 0.75, "reproj": 0.5,
                          "side": 100.0},
    }
    out = vs._fusion_read(cands, meta, now, ref_pos=np.array([0.02, 0.0, 2.0]),
                          prior_trusted=True)
    assert out is not None and out[3] == "big"
    vs.TAG_HEALTH.clear()


def test_fusion_read_drops_frame_when_cannot_identify_contamination():
    vs.TAG_HEALTH.clear()
    now = 400.0
    cands = {
        vs.TAG_BIG_ID: (np.array([0.0, 0.0, 2.0]), 2.0, 0.0),
        vs.TAG_SMALL_ID: (np.array([0.6, 0.0, 2.0]), 2.0, 0.0),
    }
    meta = {
        vs.TAG_BIG_ID: {"ts": now, "score": 0.70, "reproj": 0.6,
                        "side": 100.0},
        vs.TAG_SMALL_ID: {"ts": now, "score": 0.75, "reproj": 0.5,
                          "side": 100.0},
    }
    # 先验离两码都很远，质量分又接近：本帧丢弃，任务进入短时悬停
    out = vs._fusion_read(cands, meta, now, ref_pos=np.array([5.0, 5.0, 2.0]),
                          prior_trusted=True)
    assert out is None
    vs.TAG_HEALTH.clear()


def test_fusion_read_untrusted_prior_does_not_follow_contaminated_big():
    """大码高空单独漂移后，先验本身被污染；小码出现不一致时不能跟大码走。"""
    vs.TAG_HEALTH.clear()
    now = 500.0
    cands = {
        vs.TAG_BIG_ID: (np.array([0.6, 0.0, 2.0]), 2.0, 0.0),   # 被污染
        vs.TAG_SMALL_ID: (np.array([0.0, 0.0, 2.0]), 2.0, 0.0),  # 健康
    }
    meta = {
        vs.TAG_BIG_ID: {"ts": now, "score": 0.60, "reproj": 0.8,
                        "side": 100.0},
        vs.TAG_SMALL_ID: {"ts": now, "score": 0.65, "reproj": 0.5,
                          "side": 100.0},
    }
    # 先验贴近被污染的大码，但先验未经过双码一致确认：
    # 近地按 range 策略改信小码，不跟被污染的大码走
    out = vs._fusion_read(cands, meta, now,
                          ref_pos=np.array([0.6, 0.0, 2.0]),
                          prior_trusted=False)
    assert out is not None and out[3] == "small"
    vs.TAG_HEALTH.clear()


def test_fusion_read_untrusted_prior_hover_policy(monkeypatch):
    """先验未确认且策略为 hover 时，不一致帧应丢帧而不是猜一个码。"""
    monkeypatch.setattr(vs, "FUSION_TRUST_POLICY", "hover")
    vs.TAG_HEALTH.clear()
    now = 600.0
    cands = {
        vs.TAG_BIG_ID: (np.array([0.6, 0.0, 2.0]), 2.0, 0.0),
        vs.TAG_SMALL_ID: (np.array([0.0, 0.0, 2.0]), 2.0, 0.0),
    }
    meta = {
        vs.TAG_BIG_ID: {"ts": now, "score": 0.60, "reproj": 0.8,
                        "side": 100.0},
        vs.TAG_SMALL_ID: {"ts": now, "score": 0.65, "reproj": 0.5,
                          "side": 100.0},
    }
    out = vs._fusion_read(cands, meta, now,
                          ref_pos=np.array([0.6, 0.0, 2.0]),
                          prior_trusted=False)
    assert out is None
    vs.TAG_HEALTH.clear()


def test_fusion_read_range_policy_uses_mean_range():
    """range 策略远近判定用两码斜距均值，单码尺度污染不会单独带偏。"""
    vs.TAG_HEALTH.clear()
    now = 700.0
    cands = {
        vs.TAG_BIG_ID: (np.array([0.6, 0.0, 6.0]), 6.0, 0.0),
        vs.TAG_SMALL_ID: (np.array([0.0, 0.0, 6.0]), 5.2, 0.0),
    }
    meta = {
        vs.TAG_BIG_ID: {"ts": now, "score": 0.60, "reproj": 0.8,
                        "side": 100.0},
        vs.TAG_SMALL_ID: {"ts": now, "score": 0.65, "reproj": 0.5,
                          "side": 12.0},
    }
    # 小码报 5.2 m、大码报 6.0 m：均值 5.6 > 5.0+0.3 → 远距选大码；
    # 旧逻辑单看小码 5.2 ≤ 5.3 会错误选小码。
    out = vs._fusion_read(cands, meta, now, prior_trusted=False)
    assert out is not None and out[3] == "big"
    vs.TAG_HEALTH.clear()


def test_blind_gate_constants_defaults():
    """盲降门限必须可配且默认值与历史行为一致。"""
    assert vs.BLIND_LAND_ERR == pytest.approx(0.25)
    assert vs.BLIND_DESCEND_ERR == pytest.approx(0.5)


def test_vision_read_resets_ekf_on_tag_switch_without_trusted_prior(monkeypatch):
    """先验未确认时大码→小码换码：EKF 必须重置到新码位置。

    回归（P0）：旧实现 prev_tag 在 STATE["tag_used"] 被覆盖之后才读取，
    prev_tag != tag 恒为假，换码重置是死代码；EKF 带着大码旧状态去检验
    小码测量，新息门限可能连续拒帧，交接瞬间横向跳变放大。
    """
    import time

    monkeypatch.setattr(vs, "DUAL_TAG", True)
    monkeypatch.setattr(vs, "FUSION_ON", True)
    monkeypatch.setattr(vs, "FUSION_EKF", vs.VisionEKF())
    vs.FUSION_STATE["last_meas_ts"] = 0.0
    vs._USED_TAG[0] = ""
    vs.STATE["fusion_trust_ts"] = 0.0
    vs.TAG_HEALTH.clear()
    t1 = time.monotonic()
    big_pos = np.array([0.5, 0.0, 4.0])
    with vs.LOCK_RES:
        vs.STATE["cands"] = {vs.TAG_BIG_ID: (big_pos, 4.0, 0.0)}
        vs.STATE["cand_ts"] = t1
    with vs.LOCK_POSE:
        vs.CAND_META.clear()
        vs.CAND_META[vs.TAG_BIG_ID] = {"ts": t1, "score": 0.8, "reproj": 0.5,
                                       "side": 100.0}
    out1 = vs.vision_read(0.6, 4.0)
    assert out1[0] is not None
    assert vs._USED_TAG[0] == "big"

    # 大码消失、小码出现（位置不同）；先验从未经双码一致确认
    t2 = t1 + 0.05
    small_pos = np.array([0.02, 0.01, 2.4])
    with vs.LOCK_RES:
        vs.STATE["cands"] = {vs.TAG_SMALL_ID: (small_pos, 2.4, 0.0)}
        vs.STATE["cand_ts"] = t2
    with vs.LOCK_POSE:
        vs.CAND_META.clear()
        vs.CAND_META[vs.TAG_SMALL_ID] = {"ts": t2, "score": 0.8,
                                         "reproj": 0.5, "side": 14.0}
    out2 = vs.vision_read(0.6, 2.4)
    assert out2[0] is not None and vs._USED_TAG[0] == "small"
    # 重置后 EKF 状态精确等于小码测量；update 加权或拒绝都不会精确相等
    assert np.allclose(vs.FUSION_EKF.x[:3], small_pos, atol=1e-9)
    vs.TAG_HEALTH.clear()
