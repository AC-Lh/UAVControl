#!/bin/bash
# =============================================================================
# start_sim.sh —— ArduPilot 仿真启动器（唯一入口）
#
# 运行位置：Ubuntu 虚拟机 192.168.150.101（用户 yxh）
# 与 Windows 的关系：Windows 通过 Samba 共享 Z: = \\192.168.150.101\myshare
#   = /home/yxh 读取本脚本与全部日志；仿真数据经 UDP 送 Windows：
#     14550 遥测（MAVLink）   5600 视频（Gazebo 相机 GStreamer 推流）
#
# 用法：
#   ~/start_sim.sh                                  # 纯 SITL，北京 39.9042,116.4074,50,0
#   ~/start_sim.sh gazebo                           # Gazebo Harmonic(无头) + iris + 相机推流
#   ~/start_sim.sh gazebo iris_runway gazebo-iris   # 指定 world / frame
#
# 环境变量：
#   HOST_IP   转发目标（默认 192.168.150.1 = Windows 的 VMware VMnet8 地址）
#   VEHICLE   机型（默认 ArduCopter）
#   SITL_LOC  sitl 模式位置（默认 39.9042,116.4074,50,0，与 PlanMap 默认地图中心一致）
#   WORLD / FRAME / HEADLESS   gazebo 模式参数
#   REBUILD   置 1 则先执行 waf 编译（默认 0，使用 --no-rebuild）
#
# -----------------------------------------------------------------------------
# 四个必须保留的坑（2026-09-30 整条链路静默失败就是踩了前两个）：
#
# 坑 1  mavproxy 必须带 --daemon。
#       不带 --daemon 时 mavproxy 进入交互式控制台（日志里出现 "MAV>"）。
#       在非交互式 SSH 下 stdin 是管道，EOF 后 mavproxy 立即退出，表现为
#       console.log 里 "SIM_VEHICLE: MAVProxy exited" 且 mav.tlog 为 0 字节——
#       仿真看起来"起来了"，实际一个 MAVLink 包都没转发出去。
#
# 坑 2  必须 nohup + 重定向 + `< /dev/null`。
#       否则 mavproxy 拿到的是会随 SSH 会话关闭的 stdin/stdout。
#
# 坑 3  非交互式 SSH 的 PATH 不含 ~/.local/bin（那是 .bashrc 加的，只对交互式
#       shell 生效），而 sim_vehicle.py 需要调 mavproxy.py 才能转发 MAVLink。
#       漏了这句 → SITL 能起来，但一条 MAVLink 都送不出去，且几乎没有输出。
#
# 坑 4  车辆自身控制台由 Tools/autotest/run_in_terminal_window.sh 写往
#       ${TMPDIR:-/tmp}/$name.log。无 X（非交互式 SSH 没有 DISPLAY）时就是
#       /tmp/ArduCopter.log——**不在 Samba 共享内**，从 Windows 侧永远看不到。
#       把 TMPDIR 指到共享目录下即可消除这个盲区。
# =============================================================================
set -u

MODE="${1:-sitl}"
WORLD="${2:-${WORLD:-iris_runway}}"
FRAME="${3:-${FRAME:-gazebo-iris}}"

HOST_IP="${HOST_IP:-192.168.150.1}"
VEHICLE="${VEHICLE:-ArduCopter}"
SITL_LOC="${SITL_LOC:-39.9042,116.4074,50,0}"
HEADLESS="${HEADLESS:-1}"
REBUILD="${REBUILD:-0}"

APDIR="$HOME/ardupilot"
LOG_ROOT="$HOME/logs"
RUN_TS="$(date +%Y%m%d-%H%M%S)"
RUN_DIR="$LOG_ROOT/$RUN_TS"
TMP_DIR="$RUN_DIR/tmp"

case "$MODE" in
    sitl|gazebo) ;;
    *) echo "未知模式: $MODE（可选 sitl | gazebo）" >&2; exit 2 ;;
esac

# ---- 坑 3 ----
export PATH="$HOME/.local/bin:$PATH"
# ---- 坑 4 ----
mkdir -p "$TMP_DIR"
export TMPDIR="$TMP_DIR"

CONSOLE_LOG="$RUN_DIR/console.log"          # sim_vehicle.py + mavproxy 输出
VEHICLE_LOG="$TMP_DIR/$VEHICLE.log"         # 车辆自身控制台（RiTW 回退路径写入）
# ---- 坑 1 ----
MAVPROXY_ARGS="--daemon --out=udp:${HOST_IP}:14550"
NOBUILD="--no-rebuild"
[ "$REBUILD" = "1" ] && NOBUILD=""

RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; RST=$'\033[0m'
ok()   { echo "      ${GRN}✓${RST} $*"; }
bad()  { echo "      ${RED}✗${RST} $*"; }
warn() { echo "      ${YEL}!${RST} $*"; }

fail() {
    echo
    echo "${RED}✗ $1${RST}" >&2
    echo "--- 最近日志（这些路径都在 Samba 共享内，Windows 可直接打开）---" >&2
    for f in "$CONSOLE_LOG" "$VEHICLE_LOG"; do
        if [ -s "$f" ]; then echo "### $f" >&2; tail -n 25 "$f" >&2; echo >&2; fi
    done
    echo "更多诊断： ssh yxh@192.168.150.101 '~/check_sim.sh'" >&2
    exit 1
}

# 等待某个 TCP 端口进入 LISTEN
wait_tcp() { # $1=port $2=timeout_s $3=label
    local port="$1" t="$2" label="$3" i
    for i in $(seq 1 "$t"); do
        if ss -tln 2>/dev/null | grep -q ":${port}\b"; then ok "$label tcp:${port} 就绪（${i}s）"; return 0; fi
        sleep 1
    done
    return 1
}

# 等待某个 UDP 端口进入 LISTEN
wait_udp() { # $1=port $2=timeout_s $3=label
    local port="$1" t="$2" label="$3" i
    for i in $(seq 1 "$t"); do
        if ss -uln 2>/dev/null | grep -q ":${port}\b"; then ok "$label udp:${port} 就绪（${i}s）"; return 0; fi
        sleep 1
    done
    return 1
}

cleanup() {
    pkill -f 'sim_vehicle\.py' 2>/dev/null
    pkill -f 'bin/arducopter'  2>/dev/null
    pkill -f 'mavproxy\.py'    2>/dev/null
    [ "$MODE" = "gazebo" ] && pkill -f 'gz sim' 2>/dev/null
    local i
    for i in $(seq 1 20); do
        if ! pgrep -f 'sim_vehicle\.py|bin/arducopter|mavproxy\.py' >/dev/null 2>&1 \
           && ! ss -tln 2>/dev/null | grep -q ':5760\b'; then
            ok "残留已清理（${i}s）"
            return 0
        fi
        sleep 1
    done
    warn "清理后仍检测到残留进程或 5760 端口占用"
    return 1
}

# -----------------------------------------------------------------------------
echo "=============================================================="
echo " PlanMap 仿真启动器"
echo "--------------------------------------------------------------"
echo " 模式     : $MODE"
echo " 机型     : $VEHICLE"
[ "$MODE" = "gazebo" ] && echo " world/frame: $WORLD / $FRAME   headless=$HEADLESS"
[ "$MODE" = "sitl" ]   && echo " 位置     : $SITL_LOC"
echo " 遥测转发 : udp:${HOST_IP}:14550"
[ "$MODE" = "gazebo" ] && echo " 视频转发 : udp:${HOST_IP}:5600"
echo " 日志目录 : $RUN_DIR"
echo " 共享路径 : Z:\\${RUN_TS}\\  （Windows 侧）"
echo "=============================================================="
echo

if [ ! -d "$APDIR" ]; then fail "找不到 $APDIR"; fi
cd "$APDIR" || fail "无法进入 $APDIR"
if [ ! -x "$APDIR/build/sitl/bin/arducopter" ] && [ "$REBUILD" != "1" ]; then
    fail "仿真二进制不存在：$APDIR/build/sitl/bin/arducopter（用 REBUILD=1 重新编译）"
fi

# Gazebo 模式的前置检查：装了才跑，否则给出可操作的提示而不是一堆看不懂的报错
if [ "$MODE" = "gazebo" ] && ! command -v gz >/dev/null 2>&1; then
    echo "${RED}✗ 未找到 gz 命令${RST}：Gazebo 未安装或已被卸载。" >&2
    echo "  纯 SITL 模式不受影响：  ~/start_sim.sh sitl" >&2
    echo "  如需重装 Gazebo Harmonic，见 ~/sim-README.md 第 6 节（OSRF apt 源）。" >&2
    exit 3
fi

echo "[1/4] 清理上一轮残留"
cleanup

echo
echo "[2/4] 启动仿真"

if [ "$MODE" = "sitl" ]; then
    # ---- 坑 2 ----
    nohup python3 Tools/autotest/sim_vehicle.py -v "$VEHICLE" $NOBUILD \
        --custom-location="$SITL_LOC" \
        --mavproxy-args="$MAVPROXY_ARGS" \
        > "$CONSOLE_LOG" 2>&1 < /dev/null &
    ok "sim_vehicle.py 已拉起（pid $!）"

    echo
    echo "[3/4] 等待就绪"
    wait_tcp 5760 45 "SITL 串口" || fail "SITL 未在 45s 内监听 5760"
else
    export GZ_SIM_SYSTEM_PLUGIN_PATH=/usr/local/lib/ardupilot_gazebo
    export GZ_SIM_RESOURCE_PATH=/usr/local/share/ardupilot_gazebo/models:/usr/local/share/ardupilot_gazebo/worlds
    export DISPLAY="${DISPLAY:-:0}"

    if [ "$HEADLESS" = "1" ]; then GZ_FLAGS="-s -r"; else GZ_FLAGS="-r"; fi
    nohup gz sim $GZ_FLAGS -v2 "${WORLD}.sdf" > "$RUN_DIR/gz-sim.log" 2>&1 < /dev/null &
    ok "gz sim 已拉起（pid $!，headless=$HEADLESS）"

    echo
    echo "[3/4] 等待就绪"
    wait_udp 9002 60 "Gazebo JSON" || fail "Gazebo JSON 通道 9002 未就绪"

    nohup python3 Tools/autotest/sim_vehicle.py -v "$VEHICLE" -f "$FRAME" --model JSON $NOBUILD \
        --add-param-file="Tools/autotest/default_params/${FRAME}.parm" \
        --mavproxy-args="$MAVPROXY_ARGS" \
        > "$CONSOLE_LOG" 2>&1 < /dev/null &
    ok "sim_vehicle.py 已拉起（pid $!）"

    wait_tcp 5760 45 "SITL 串口" || fail "SITL 未在 45s 内监听 5760"
fi

echo
echo "[4/4] 自检"

# 车辆进程。用 -x 精确匹配进程名，避免 pgrep -f 按命令行子串匹配造成的误报
# （例如调用本脚本的外层 shell 命令行里恰好出现 arducopter 字样）。
if pgrep -x arducopter >/dev/null 2>&1; then
    ok "车辆进程 arducopter 运行中"
else
    fail "arducopter 进程不存在"
fi

# mavproxy 是否真的接上了飞控（ESTABLISHED 到 5760 才算转发链路成立）
ATTACHED=0
for i in $(seq 1 20); do
    if ss -tn 2>/dev/null | grep ':5760\b' | grep -q 'ESTAB'; then ATTACHED=1; break; fi
    sleep 1
done
if [ "$ATTACHED" = "1" ]; then
    ok "mavproxy 已连上飞控（tcp:5760 ESTABLISHED）"
else
    fail "mavproxy 未连上飞控——检查 --daemon 是否生效（坑 1）"
fi

if pgrep -f 'mavproxy\.py' >/dev/null 2>&1; then
    ok "mavproxy 进程运行中（--daemon）"
else
    fail "mavproxy 进程已退出（坑 1 / 坑 2）"
fi

# 记录本次运行的日志入口，方便从 Windows 侧直接打开
cat > "$LOG_ROOT/last-run.txt" <<EOF
run_time   = $(date '+%Y-%m-%d %H:%M:%S')
mode       = $MODE
vehicle    = $VEHICLE
host_ip    = $HOST_IP
run_dir    = $RUN_DIR
console    = $CONSOLE_LOG
vehicle_log= $VEHICLE_LOG
start      = ~/start_sim.sh $MODE
stop       = ~/stop_sim.sh
check      = ~/check_sim.sh
EOF
ok "已写入 $LOG_ROOT/last-run.txt"

echo
echo "=============================================================="
echo " 仿真已就绪"
echo "   遥测 -> ${HOST_IP}:14550${MODE:+}"
[ "$MODE" = "gazebo" ] && echo "   视频 -> ${HOST_IP}:5600"
echo
echo " Windows 侧验证收包（在 D:\\UAVControl 下执行）："
echo "   python tools\\udp_probe.py --seconds 20 --log tools\\sim\\logs\\verify.log"
echo
echo " 日志（Z: 盘可直接打开）："
echo "   Z:\\${RUN_TS}\\console.log        sim_vehicle + mavproxy"
echo "   Z:\\${RUN_TS}\\tmp\\${VEHICLE}.log  车辆控制台（原先丢在 /tmp，现已可见）"
echo "   停止： ~/stop_sim.sh"
echo "=============================================================="

if [ "$MODE" = "gazebo" ]; then
    echo
    echo "开启相机推流 -> ${HOST_IP}:5600"
    T="/world/${WORLD}/model/iris_with_gimbal/model/gimbal/link/pitch_link/sensor/camera/image/enable_streaming"
    for i in $(seq 1 30); do
        if gz topic -i -t "$T" 2>/dev/null | grep -q 'Subscribers'; then
            if ! gz topic -i -t "$T" 2>/dev/null | grep -q 'No publishers on topic'; then break; fi
        fi
        sleep 2
    done
    sleep 3
    STREAM_OK=0
    for attempt in 1 2 3; do
        timeout 15 gz topic -t "$T" -m gz.msgs.Boolean -p 'data: true' >/dev/null 2>&1
        sleep 4
        GZLOG=$(ls -t "$HOME"/.gz/sim/log/*/server_console.log 2>/dev/null | head -1)
        if grep -q 'streaming: started' "$GZLOG" 2>/dev/null; then
            ok "推流已开启（第 $attempt 次尝试）"
            STREAM_OK=1
            break
        fi
        warn "第 $attempt 次未确认，重试..."
    done
    [ "$STREAM_OK" = "1" ] || bad "推流未能确认开启（遥测不受影响），详见 $RUN_DIR/gz-sim.log"
fi

exit 0
