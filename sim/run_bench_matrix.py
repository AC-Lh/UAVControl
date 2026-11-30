#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""树莓派注入链路的多轮闭环统计（N 轮 → CSV + P50/P95）。

每轮：等节点空闲 → 发 START → 等 DONE → 解析"入槽偏差 x m"与落点 NED → 记录。
判据（企业流最低口径）：真实落点距槽心 < 0.35 m 为 OK；另行统计视觉入槽
偏差 P50/P95（末端丢标时为空，属正常）、成功率、单轮耗时。

用法：
    python3 run_bench_matrix.py --rounds 10 --out /tmp/bench_rounds.csv
"""
import argparse
import csv
import math
import re
import socket
import statistics
import time

HOST, PORT = "192.168.1.20", 8765
LAND_ERR_MAX = 0.35     # 入槽判据：真实落点距槽心 < 0.35 m


def read_phase(s, wait=2.0):
    """读一条 PHASE 行，返回阶段名（超时/断连返回 None）"""
    s.settimeout(wait)
    buf = b""
    t0 = time.time()
    while time.time() - t0 < wait:
        try:
            d = s.recv(4096)
        except socket.timeout:
            return None
        if not d:
            return None
        buf += d
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            text = line.decode(errors="ignore").strip()
            if text.startswith("PHASE"):
                parts = text.split(" ")
                if len(parts) > 1:
                    return parts[1]
    return None


def wait_idle(s, timeout=90.0):
    """等节点回到空闲再发 START。

    防多客户端/残留任务的干扰：节点在任务进行中收到的 START 会积压，
    等本任务结束才被消费，导致本轮拿到的是上一个任务的 DONE（2026-11-30
    实测三进程并发跑批测，轮次全部错位）。
    """
    t0 = time.time()
    while time.time() - t0 < timeout:
        s.sendall(b"STATUS\n")
        ph = read_phase(s)
        if ph in ("IDLE", "OBSERVE", "DONE"):
            return True
        time.sleep(1.0)
    return False


def one_round(idx, timeout):
    """跑一轮，返回 (成功?, 入槽偏差m, 落点水平距m, 耗时s, 说明)"""
    t0 = time.time()
    try:
        s = socket.create_connection((HOST, PORT), timeout=10)
    except Exception as e:
        return False, None, None, 0.0, "连接失败: %r" % e
    s.settimeout(3)
    if not wait_idle(s):
        s.close()
        return False, None, None, time.time() - t0, "节点一直忙（不是空闲态）"
    s.sendall(b"START\n")
    buf = b""
    done = None
    phases = []
    while time.time() - t0 < timeout and done is None:
        try:
            d = s.recv(4096)
        except socket.timeout:
            continue
        if not d:
            break
        buf += d
        while b"\n" in buf and done is None:
            line, buf = buf.split(b"\n", 1)
            text = line.decode(errors="ignore").strip()
            if text.startswith("PHASE"):
                parts = text.split(" ")
                if len(parts) > 1 and (not phases or parts[1] != phases[-1]):
                    phases.append(parts[1])
            elif text.startswith("DONE"):
                done = text[5:].strip()
    s.close()
    dt = time.time() - t0
    if done is None:
        return False, None, None, dt, "超时无 DONE（阶段: %s）" % ",".join(phases)

    err_m = None
    m = re.search(r"入槽偏差 ([\d.]+) m", done)
    if m:
        err_m = float(m.group(1))
    ned_m = None
    m = re.search(r"ned=\[([-\d.\s]+)\]", done)
    if m:
        nums = [float(x) for x in m.group(1).split()]
        if len(nums) >= 2:
            ned_m = math.hypot(nums[0], nums[1])
    # 判据用"真实落点距"：home = EKF 原点 = 机槽中心，ned 就是落点相对槽心
    # 的实际距离。视觉"入槽偏差"只在切 LAND 那一刻有值，末端丢标时为 None——
    # 拿它当判据会把"视觉丢了但落到 6 cm"判成 FAIL（2026-11-30 实测首轮）。
    # 视觉值照样记录，用于交叉核对视觉链与真实位置是否一致。
    ok = ned_m is not None and ned_m < LAND_ERR_MAX
    return ok, err_m, ned_m, dt, done


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rounds", type=int, default=10)
    ap.add_argument("--timeout", type=float, default=240.0)
    ap.add_argument("--out", default="/tmp/bench_rounds.csv")
    args = ap.parse_args()

    rows = []
    for i in range(1, args.rounds + 1):
        ok, err_m, ned_m, dt, note = one_round(i, args.timeout)
        print("[%d/%d] %s err=%s ned=%s %.1fs | %s"
              % (i, args.rounds, "OK " if ok else "FAIL",
                 "—" if err_m is None else "%.3f" % err_m,
                 "—" if ned_m is None else "%.3f" % ned_m,
                 dt, note[:80]), flush=True)
        rows.append({"round": i, "ok": int(ok),
                     "err_vision_m": err_m, "land_ned_m": ned_m,
                     "duration_s": round(dt, 1), "note": note})
        time.sleep(3)     # 给飞控落地上锁留时间

    with open(args.out, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(rows)

    errs = [r["err_vision_m"] for r in rows if r["err_vision_m"] is not None]
    neds = [r["land_ned_m"] for r in rows if r["land_ned_m"] is not None]
    dts = [r["duration_s"] for r in rows]
    okn = sum(r["ok"] for r in rows)

    def pct(vals, p):
        """线性插值百分位（N=10 时 P95 接近最大值，样本量小，别当严格分位用）"""
        if not vals:
            return None
        vs = sorted(vals)
        if len(vs) == 1:
            return vs[0]
        k = (len(vs) - 1) * p
        lo, hi = int(math.floor(k)), int(math.ceil(k))
        return vs[lo] + (vs[hi] - vs[lo]) * (k - lo)

    print("\n===== 汇总（N=%d）=====" % len(rows))
    print("成功率: %d/%d = %.0f%%" % (okn, len(rows), 100.0 * okn / len(rows)))
    for name, vals in (("视觉入槽偏差", errs), ("真实落点距", neds)):
        if vals:
            print("%s: P50=%.3f  P95=%.3f  max=%.3f  mean=%.3f m"
                  % (name, pct(vals, 0.5), pct(vals, 0.95),
                     max(vals), statistics.mean(vals)))
    print("单轮耗时: mean=%.1fs max=%.1fs" % (statistics.mean(dts), max(dts)))
    print("CSV: %s" % args.out)


if __name__ == "__main__":
    main()
