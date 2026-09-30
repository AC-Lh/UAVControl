# MAVLink UDP 探针 —— 验证"VM 里的 SITL 能把包送到宿主机"这条链路。
#
# 用途：在写任何 M3（MAVLink 接收）代码之前，先用它把"仿真侧发得出 / Windows 侧
#       收得到"这件事单独确认掉。否则一旦 PlanMap 收不到数据，就无法区分是仿真没
#       转发、链路被拦，还是自己的解析代码有问题。
#
# 判定依据：MAVLink 报文首字节 v2 = 0xFD，v1 = 0xFE；并用长度自洽性做二次校验
#       （v2：10 字节头 + payload + 2 字节 CRC = payload_len + 12）。
#
# 用法：
#   python tools\udp_probe.py                          # 一直监听 14550
#   python tools\udp_probe.py --seconds 20             # 跑 20 秒后自动结束
#   python tools\udp_probe.py --seconds 20 --log tools\sim\logs\verify.log
#   python tools\udp_probe.py --port 5600              # 也可以看视频流
#
# 输出一律 ASCII：Windows 控制台默认按 GBK 解码，中文会变乱码，而这段输出恰恰
# 是现场排障时最需要看清的东西。
#
# 退出码：0 = 收包达标（默认 >=1 个 MAVLink 包）；1 = 未达标；2 = 端口绑定失败。

from __future__ import annotations

import argparse
import datetime
import socket
import sys
import time

# v2 头 10 字节 + 2 字节 CRC；v1 头 6 字节 + 2 字节 CRC
V2_OVERHEAD = 12
V1_OVERHEAD = 8

# 只列与地面站相关的部分，便于一眼看出"要的报文在不在"
MSG_NAMES = {
    0: "HEARTBEAT",
    1: "SYS_STATUS",
    2: "SYSTEM_TIME",
    21: "PARAM_REQUEST_LIST",
    22: "PARAM_VALUE",
    23: "PARAM_SET",
    24: "GPS_RAW_INT",
    30: "ATTITUDE",
    31: "ATTITUDE_QUATERNION",
    32: "LOCAL_POSITION_NED",
    33: "GLOBAL_POSITION_INT",
    35: "RC_CHANNELS_RAW",
    36: "SERVO_OUTPUT_RAW",
    39: "MISSION_ITEM_INT",
    42: "MISSION_CURRENT",
    44: "MISSION_COUNT",
    46: "MISSION_ITEM_REACHED",
    47: "MISSION_ACK",
    51: "MISSION_REQUEST_INT",
    65: "RC_CHANNELS",
    66: "REQUEST_DATA_STREAM",
    73: "MISSION_ITEM",
    74: "VFR_HUD",
    75: "COMMAND_INT",
    76: "COMMAND_LONG",
    77: "COMMAND_ACK",
    147: "BATTERY_STATUS",
    148: "AUTOPILOT_VERSION",
    242: "HOME_POSITION",
    253: "STATUSTEXT",
}

# M3 遥测面板/仪表将直接消费的报文
M3_NEEDED = (0, 30, 33, 74)


def now() -> str:
    return datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")


def parse_mavlink(data: bytes):
    """返回 (version, msgid, sysid, compid)；不像 MAVLink 则返回 None。

    注意：首字节判定必须用 data[0]，不要用 data[:2].hex() 去比对 "fd"——
    那样得到的是 4 个十六进制字符（如 "fd09"），永远匹配不上（原始版本即此缺陷）。
    """
    if len(data) < 8:
        return None
    stx = data[0]
    payload_len = data[1]
    if stx == 0xFD:
        if len(data) < V2_OVERHEAD + payload_len:
            return None
        msgid = data[7] | (data[8] << 8) | (data[9] << 16)
        return ("v2", msgid, data[5], data[6])
    if stx == 0xFE:
        if len(data) < V1_OVERHEAD + payload_len:
            return None
        return ("v1", data[5], data[3], data[4])
    return None


class Logger:
    """同时写 stdout 和（可选的）日志文件，行首带时间戳。"""

    def __init__(self, path: str | None, quiet: bool = False) -> None:
        self.quiet = quiet
        self.fh = open(path, "a", encoding="utf-8") if path else None
        if self.fh:
            self.fh.write(f"\n===== probe start {now()} =====\n")
            self.fh.flush()

    def __call__(self, msg: str, echo: bool = True) -> None:
        line = f"[{now()}] {msg}"
        if self.fh:
            self.fh.write(line + "\n")
            self.fh.flush()
        if echo and not self.quiet:
            print(line, flush=True)

    def close(self) -> None:
        if self.fh:
            self.fh.close()


def main() -> int:
    ap = argparse.ArgumentParser(
        description="MAVLink UDP probe: confirm the simulator's packets reach the host.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument("--port", type=int, default=14550,
                    help="UDP port to listen on (default: 14550 telemetry; use 5600 for video)")
    ap.add_argument("--bind", default="0.0.0.0", help="local address to bind (default: 0.0.0.0)")
    ap.add_argument("--seconds", type=float, default=0.0,
                    help="stop after N seconds; 0 = run until Ctrl+C (default: 0)")
    ap.add_argument("--log", default=None, help="append results to this file")
    ap.add_argument("--min-packets", type=int, default=1,
                    help="exit non-zero if fewer MAVLink packets were seen (default: 1)")
    ap.add_argument("--quiet", action="store_true", help="only write the log file")
    args = ap.parse_args()

    log = Logger(args.log, args.quiet)

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.bind((args.bind, args.port))
    except OSError as exc:
        log(f"BIND FAILED {args.bind}:{args.port}: {exc}")
        log.close()
        return 2

    log(f"listening on {args.bind}:{args.port}"
        + (f" for {args.seconds:g}s" if args.seconds else " (Ctrl+C to stop)"))
    if args.log:
        log(f"log file: {args.log}")

    sock.settimeout(1.0)
    started = time.monotonic()
    total = 0
    mavlink = 0
    versions: dict[str, int] = {}
    msg_counts: dict[int, int] = {}
    sources: dict[str, int] = {}
    first_src = ""
    sysid_seen = set()

    try:
        while True:
            if args.seconds and (time.monotonic() - started) >= args.seconds:
                break
            try:
                data, addr = sock.recvfrom(4096)
            except socket.timeout:
                continue
            except KeyboardInterrupt:
                break

            total += 1
            key = f"{addr[0]}:{addr[1]}"
            sources[key] = sources.get(key, 0) + 1
            if not first_src:
                first_src = key

            info = parse_mavlink(data)
            if info:
                mavlink += 1
                ver, msgid, sysid, compid = info
                versions[ver] = versions.get(ver, 0) + 1
                msg_counts[msgid] = msg_counts.get(msgid, 0) + 1
                sysid_seen.add(sysid)
                desc = MSG_NAMES.get(msgid, "?")
                # 前 5 个全打，之后每 100 个打一次，避免刷屏
                if mavlink <= 5 or mavlink % 100 == 0:
                    log(f"pkt#{total} from {key} len={len(data)} {ver} "
                        f"msgid={msgid}({desc}) sysid={sysid} compid={compid}")
            elif total <= 5 or total % 100 == 0:
                log(f"pkt#{total} from {key} len={len(data)} magic=0x{data[:2].hex()} "
                    f"-> NOT MAVLink?")
    except KeyboardInterrupt:
        log("interrupted by user")
    finally:
        sock.close()

    elapsed = time.monotonic() - started
    rate = mavlink / elapsed if elapsed > 0 else 0.0

    log("--- summary ---")
    log(f"elapsed      : {elapsed:.1f}s")
    log(f"datagrams    : {total}")
    log(f"mavlink      : {mavlink}  ({rate:.1f} pkt/s)")
    if versions:
        log("versions     : " + ", ".join(f"{k} x{v}" for k, v in sorted(versions.items())))
    if sysid_seen:
        log("sysids       : " + ", ".join(str(s) for s in sorted(sysid_seen)))
    if sources:
        top = sorted(sources.items(), key=lambda kv: -kv[1])[:5]
        log("sources      : " + ", ".join(f"{k} x{v}" for k, v in top))
    else:
        log("sources      : (none)")

    if msg_counts:
        log("top messages :")
        for msgid, count in sorted(msg_counts.items(), key=lambda kv: -kv[1])[:12]:
            log(f"               {count:6d}  {msgid:3d}  {MSG_NAMES.get(msgid, '?')}")
        missing = [m for m in M3_NEEDED if m not in msg_counts]
        if missing:
            log("M3 messages  : MISSING " +
                ", ".join(f"{m}({MSG_NAMES.get(m, '?')})" for m in missing))
        else:
            log("M3 messages  : all present "
                "(HEARTBEAT, ATTITUDE, GLOBAL_POSITION_INT, VFR_HUD)")

    if mavlink >= args.min_packets:
        log(f"VERDICT      : PASS - simulator -> host link works "
            f"(first source {first_src})")
        rc = 0
    elif total > 0:
        log(f"VERDICT      : FAIL - received {total} datagrams but none parse as MAVLink "
            f"(expected first byte 0xfd or 0xfe with a self-consistent length)")
        rc = 1
    else:
        log("VERDICT      : FAIL - nothing received. Check, on the VM:")
        log("               ~/check_sim.sh    (section 2: mavproxy must be started with --daemon)")
        log("               default forward target is udp:192.168.150.1:14550")
        rc = 1

    log.close()
    return rc


if __name__ == "__main__":
    sys.exit(main())
