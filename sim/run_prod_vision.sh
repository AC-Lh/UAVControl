#!/usr/bin/env bash
# 档 1：在 WSL 仿真里跑“生产版” vision_service
#
# 只替换摄像头来源，其余（Mission/门限/8765/8000/8770/参数）全部是
# pi/vision_service.py 本体。飞控接 SITL，控制链路真实可验。
#
# 用法（在 WSL 里执行）：
#   bash sim/run_prod_vision.sh                # 自动起图像源 + 生产服务
#   bash sim/run_prod_vision.sh --no-source    # 图像源已手动起好
#   bash sim/run_prod_vision.sh --check-only   # 只做预检，不启动
#   bash sim/run_prod_vision.sh --skip-mav-check
#
# 前置：Gazebo + SITL 已由 start_sim.sh 起好，SITL 遥测在 127.0.0.1:14560。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PY="${PYTHON:-python3}"
SVC="$ROOT/pi/vision_service.py"

SRC_PORT="${SRC_PORT:-5020}"
CTRL_PORT="${CTRL_PORT:-8765}"
HTTP_PORT="${HTTP_PORT:-8000}"

START_SOURCE=1
CHECK_ONLY=0
MAV_CHECK=1

while [ $# -gt 0 ]; do
  case "$1" in
    --no-source) START_SOURCE=0 ;;
    --check-only) CHECK_ONLY=1 ;;
    --skip-mav-check) MAV_CHECK=0 ;;
    --port) shift; SRC_PORT="$1" ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "未知参数: $1"; exit 2 ;;
  esac
  shift
done

say()  { printf '\033[36m[preflight]\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m  OK\033[0m %s\n' "$*"; }
bad()  { printf '\033[31m  FAIL\033[0m %s\n' "$*"; }
warn() { printf '\033[33m  WARN\033[0m %s\n' "$*"; }

fails=0

# ---------- 1. 依赖 ----------
command -v ffmpeg >/dev/null 2>&1 && ok "ffmpeg $(ffmpeg -version 2>/dev/null | head -1 | awk '{print $3}')" \
  || { bad "缺少 ffmpeg（apt install ffmpeg）"; fails=$((fails+1)); }

if "$PY" -c "import cv2, numpy" >/dev/null 2>&1; then
  ok "python 依赖 cv2 / numpy 可用"
else
  bad "缺少 python3-opencv 或 numpy"
  fails=$((fails+1))
fi

if "$PY" -c "import pymavlink" >/dev/null 2>&1; then
  ok "pymavlink 可用"
else
  bad "缺少 python3-pymavlink"
  fails=$((fails+1))
fi

[ -f "$SVC" ] && ok "生产服务存在：$SVC" || { bad "找不到 $SVC"; fails=$((fails+1)); }

# ---------- 2. 端口不能被占 ----------
port_free() {
  "$PY" - "$1" <<'PY'
import socket, sys
p = int(sys.argv[1])
s = socket.socket()
# TIME-WAIT 残留不应算“被占用”：PlanMap 反复重连后 8765/8000 会留大量
# TIME-WAIT，不设 SO_REUSEADDR 会让预检误报，挡住正常重启。
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    s.bind(("0.0.0.0", p))
except OSError:
    sys.exit(1)
finally:
    s.close()
PY
}

for p in "$CTRL_PORT" "$HTTP_PORT"; do
  if port_free "$p"; then
    ok "端口 $p 空闲"
  else
    bad "端口 $p 已被占用（生产服务已在跑？或 sim/vision_service.py 未停）"
    fails=$((fails+1))
  fi
done

# ---------- 3. 没有别的进程抢 8765 ----------
if pgrep -af "sim/vision_service.py|sim/control_node.py" >/dev/null 2>&1; then
  bad "检测到 sim/vision_service.py 或 control_node.py 正在运行"
  pgrep -af "sim/vision_service.py|sim/control_node.py" | sed 's/^/       /'
  echo "       请先停掉它们：两者都占 8765，会与本脚本冲突"
  fails=$((fails+1))
else
  ok "没有其它 8765 占用进程"
fi

# ---------- 4. 标定文件 ----------
CALIB="$HOME/vision/calib.yaml"
if [ -f "$CALIB" ]; then
  ok "标定文件已存在：$CALIB"
  warn "确认它是仿真标定（2304 基准 fx≈1757 → K640 fx≈693.6），不是旧仿真/真机混用文件"
else
  say "未找到 $CALIB，按 Gazebo HFOV 生成"
  "$PY" "$ROOT/sim/gen_sim_calib.py"
fi

# ---------- 5. SITL 心跳 ----------
if [ "$MAV_CHECK" = "1" ]; then
  if "$PY" - <<'PY'
from pymavlink import mavutil
m = mavutil.mavlink_connection("udp:127.0.0.1:14560")
raise SystemExit(0 if m.wait_heartbeat(timeout=3) else 1)
PY
  then
    ok "SITL 心跳正常（127.0.0.1:14560）"
  else
    bad "3 秒内没收到 SITL 心跳；先跑 start_sim.sh"
    fails=$((fails+1))
  fi
fi

# ---------- 6. 图像源 ----------
SRC_PID=""
cleanup() {
  if [ -n "$SRC_PID" ] && kill -0 "$SRC_PID" 2>/dev/null; then
    kill "$SRC_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

if [ "$START_SOURCE" = "1" ]; then
  if port_free "$SRC_PORT"; then
    ok "图像源端口 $SRC_PORT 空闲"
    if [ "$CHECK_ONLY" = "0" ]; then
      say "启动 Gazebo 图像源：sim/cam_screen.py --http --port $SRC_PORT"
      "$PY" "$ROOT/sim/cam_screen.py" --http --port "$SRC_PORT" --fps 50 &
      SRC_PID=$!
      ready=0
      for _ in $(seq 1 20); do
        if "$PY" - "$SRC_PORT" <<'PY'
import sys, urllib.request
try:
    urllib.request.urlopen("http://127.0.0.1:%s/" % sys.argv[1], timeout=1).read(64)
except Exception:
    raise SystemExit(1)
PY
        then ready=1; break; fi
        sleep 1
      done
      if [ "$ready" = "1" ]; then
        ok "图像源就绪：http://127.0.0.1:$SRC_PORT/"
      else
        bad "图像源 20 秒内没起来；看上面的输出"
        fails=$((fails+1))
      fi
    fi
  else
    bad "图像源端口 $SRC_PORT 已被占用；用 --no-source 复用，或换 --port"
    fails=$((fails+1))
  fi
else
  say "跳过启动图像源（--no-source）"
  if "$PY" - "$SRC_PORT" <<'PY'
import sys, urllib.request
try:
    urllib.request.urlopen("http://127.0.0.1:%s/" % sys.argv[1], timeout=1).read(64)
except Exception:
    raise SystemExit(1)
PY
  then ok "已有图像源可访问：http://127.0.0.1:$SRC_PORT/"
  else bad "http://127.0.0.1:$SRC_PORT/ 不可访问"; fails=$((fails+1)); fi
fi

if [ "$fails" -gt 0 ]; then
  echo
  bad "预检失败 $fails 项，未启动服务"
  exit 1
fi

if [ "$CHECK_ONLY" = "1" ]; then
  echo
  ok "预检全部通过（--check-only，不启动）"
  exit 0
fi

# ---------- 7. 启动生产服务 ----------
echo
say "启动生产 vision_service（来源=http，仅摄像头与真机不同）"
export UAV_SOURCE=http
export UAV_HTTP_URL="http://127.0.0.1:${SRC_PORT}/"
export UAV_MAV_CONN="udp:127.0.0.1:14560"
# 与真机现场码板一致（2026-12-09 用户确认）：大码 0.75 m / 小码 0.10 m。
# 0.75/0.10 同心时小码的 quiet zone 会遮掉大码中心约 2.9% 面积，标准检测器
# 检不出 ID0；启用嵌套读取器后，漏检时按外圈 32 位补扫大码（中心 2x2 忽略）。
export UAV_TAG_BIG_SIZE=0.75
export UAV_TAG_SMALL_SIZE=0.10
export UAV_TAG_BIG_ID=0
export UAV_TAG_SMALL_ID=1
export UAV_TAG_SWITCH_ALT=5.0
export UAV_NESTED=1                    # 嵌套大码读取器（外圈 32 位匹配）
export UAV_NEST_IDLE_SCAN=1            # 仿真台架：非任务也允许嵌套扫描
export UAV_DETECT_HZ=50               # 仿真相机 50fps，检测固定 50 Hz
# 嵌套读取器角点来自二值轮廓（无标准检测器的亚像素精化），远距 PnP 位姿
# 抖动比标准检测器大；仿真台架放宽跳变门禁，避免候选被 jump 全拒。
# 真机仍用默认 0.3 m / 20°，后续应改角点精化而不是放宽门禁。
export UAV_POSE_JUMP_M=1.5
export UAV_POSE_JUMP_DEG=90
export UAV_CAM_OFFSET_Z=0.13
export UAV_ENABLE_A=0                  # 外部源无硬编，关掉 A 路避免 5s 取网卡重试刷屏
export UAV_ARMED_FILE="${HOME}/vision/armed"
# pi/vision_service.py 的 REQUIRE_AUTH 默认 1（fail-closed）：不配白名单
# 8765 控制通道会拒绝启动。仿真仅放行本机回环（2026-12-23 审查）。
export UAV_CTRL_ALLOW="127.0.0.1/32"
export UAV_HTTP_PORT="${HTTP_PORT}"
export UAV_CTRL_PORT="${CTRL_PORT}"

mkdir -p "$HOME/vision"

cat <<EOF

  服务参数
    控制/状态 : 0.0.0.0:${CTRL_PORT} / 0.0.0.0:${HTTP_PORT}
    图像来源  : http://127.0.0.1:${SRC_PORT}/
    飞控      : udp:127.0.0.1:14560 (SITL)
    码板尺寸  : 大 0.75 m / 小 0.10 m，切换高度 5.0 m
    嵌套读取器: 开（大码漏检时外圈 32 位补扫）
    相机偏移  : (0, 0, 0.13) m

  下一步
    1) PlanMap 视觉伴飞端填：<WSL_IP>:${CTRL_PORT}
    2) curl -s http://127.0.0.1:${HTTP_PORT}/status 应能看到 pose
    3) 点 START，观察 PHASE INIT -> ALIGN -> DESCEND -> LAND -> DONE

  按 Ctrl+C 结束（图像源会一起关闭）

EOF

"$PY" "$SVC"
