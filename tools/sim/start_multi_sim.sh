#!/bin/bash
# =============================================================================
# start_multi_sim.sh —— 多实例 SITL 启动器（多机编队仿真）
#
# 运行位置：Ubuntu 虚拟机 192.168.150.101（用户 yxh）
# 与 start_sim.sh 的关系：单机链路请用 start_sim.sh（默认入口）；本脚本用于
#   同一台 VM 上并行跑 N 架独立的 SITL。每架机有独立的：
#     - SYSID          MAV_SYSID = i+1（实例 0 仍是 1，与单机链路兼容）
#     - TCP 端口       5760 + 10*i（sim_vehicle.py -I i 自动偏移）
#     - 遥测 UDP       TOPO=split（默认）：14550+i，每架独立端口；
#                      TOPO=shared：全部发 14550 混流，按 SYSID 区分。
#                      PlanMap 机群面板按 sysid 建档（VehicleRegistry），
#                      shared 模式一个端口即可显示全部飞机。
#     - mavproxy       独立进程（各自转发，互不影响）
#     - 工作目录       ~/logs/<时间戳>/inst<i>/（eeprom.bin、mav.tlog 隔离）
#     - TMPDIR         inst<i>/tmp/（车辆控制台 ArduCopter.log 不互相覆盖）
#
# 用法：
#   ~/start_multi_sim.sh               # 默认 3 架，split 拓扑
#   N=5 ~/start_multi_sim.sh           # 5 架（上限 8）
#   TOPO=shared ~/start_multi_sim.sh   # 三架混流到 14550（PlanMap 多机显示）
#
# 环境变量：
#   N          实例数（默认 3）
#   TOPO       链路拓扑：split=每架独立遥测端口（默认）| shared=全部混流到 14550
#   HOST_IP    遥测转发目标（默认 192.168.150.1 = Windows 的 VMware VMnet8 地址）
#   VEHICLE    机型（默认 ArduCopter；只编译了 arducopter，换机型需先编译）
#   SITL_LOC   实例 0 的位置（默认 39.9042,116.4074,50,0，与 PlanMap 默认地图中心一致）
#   SPACING    相邻实例间距，米（默认 50）
#   BEARING    排列方位角，度（默认 0 = 正北，实例依次向排开）
#   REBUILD    置 1 则先串行执行 waf 编译（默认 0；多实例绝不能并发构建）
#
# 端口速查（N=3 时）：
#   实例   SYSID   SITL-TCP   遥测UDP(→Windows)
#   0      1       5760       14550
#   1      2       5770       14551
#   2      3       5780       14552
#
# -----------------------------------------------------------------------------
# start_sim.sh 的四个坑（1 --daemon / 2 nohup+重定向+</dev/null / 3 PATH /
# 4 TMPDIR）在本脚本全部继承，且坑 4 升级为"每实例独立 TMPDIR"——否则 N 个
# arducopter 会写同一个 /tmp/ArduCopter.log，日志互相踩。
#
# 坑 5（本脚本特有）：每个实例必须独立 cwd。
#   SITL 把 eeprom.bin 等运行时文件写在启动目录；上游 sim_vehicle.py 的
#   多实例模式也是给每个实例单独建目录（见其 start_vehicle 中 instance_dir
#   的处理）。若 N 个实例共用 ardupilot/ 作为 cwd，参数/日志文件会互相覆盖。
#   因此本脚本 cd 到 ~/logs/<ts>/inst<i>/ 再拉起 sim_vehicle.py。
#
# 坑 6（本脚本特有）：多实例绝不能让 sim_vehicle.py 并发构建。
#   -i 多实例模式上游会先串行 build 再 spawn；本脚本按实例循环启动，若不传
#   --no-rebuild，N 个进程会同时调 waf，锁与产物互相破坏。REBUILD=1 时先
#   单独同步执行一次 waf，成功后再全部 --no-rebuild 启动。
# =============================================================================
set -u

N="${N:-3}"
HOST_IP="${HOST_IP:-192.168.150.1}"
VEHICLE="${VEHICLE:-ArduCopter}"
SITL_LOC="${SITL_LOC:-39.9042,116.4074,50,0}"
SPACING="${SPACING:-50}"
BEARING="${BEARING:-0}"
REBUILD="${REBUILD:-0}"

BASE_TCP=5760          # 实例 i 的 SITL TCP = BASE_TCP + 10*i（sim_vehicle.py 的固定规则）
BASE_UDP=14550         # 实例 i 的遥测 UDP（split 拓扑 = BASE_UDP + i，发给 Windows）
TOPO="${TOPO:-split}"  # split=每架独立端口（14550+i）| shared=全部混流到 14550
MAX_N=8

APDIR="$HOME/ardupilot"
LOG_ROOT="$HOME/logs"
RUN_TS="$(date +%Y%m%d-%H%M%S)"
RUN_DIR="$LOG_ROOT/$RUN_TS"

RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; RST=$'\033[0m'
ok()   { echo "      ${GRN}✓${RST} $*"; }
bad()  { echo "      ${RED}✗${RST} $*"; }
warn() { echo "      ${YEL}!${RST} $*"; }

fail() {
    echo
    echo "${RED}✗ $1${RST}" >&2
    echo "--- 各实例最近日志（都在 Samba 共享内，Windows 可直接打开）---" >&2
    local i f
    for i in $(seq 0 $((N - 1))); do
        for f in "$RUN_DIR/inst$i/console.log" "$RUN_DIR/inst$i/tmp/$VEHICLE.log"; do
            if [ -s "$f" ]; then echo "### $f" >&2; tail -n 15 "$f" >&2; echo >&2; fi
        done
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

cleanup() {
    pkill -f 'sim_vehicle\.py' 2>/dev/null
    pkill -f 'bin/arducopter'  2>/dev/null
    pkill -f 'mavproxy\.py'    2>/dev/null
    local i
    for i in $(seq 1 20); do
        if ! pgrep -f 'sim_vehicle\.py|bin/arducopter|mavproxy\.py' >/dev/null 2>&1; then
            ok "残留已清理（${i}s）"
            return 0
        fi
        sleep 1
    done
    warn "清理后仍检测到残留进程"
    return 1
}

# -----------------------------------------------------------------------------
echo "=============================================================="
echo " PlanMap 多实例仿真启动器"
echo "--------------------------------------------------------------"
echo " 实例数   : $N（SYSID 1..$N）"
echo " 机型     : $VEHICLE"
echo " 基准位置 : $SITL_LOC（实例 0）"
echo " 排列     : 方位角 ${BEARING}°，间距 ${SPACING}m"
if [ "$TOPO" = "shared" ]; then
    echo " 遥测转发 : udp:${HOST_IP}:${BASE_UDP}（shared：全部混流，按 SYSID 区分）"
else
    echo " 遥测转发 : udp:${HOST_IP}:${BASE_UDP}..$((BASE_UDP + N - 1))（split：每架独立端口）"
fi
echo " 日志目录 : $RUN_DIR"
echo " 共享路径 : Z:\\${RUN_TS}\\  （Windows 侧）"
echo "=============================================================="
echo

if ! [ "$N" -ge 1 ] 2>/dev/null || [ "$N" -gt "$MAX_N" ]; then
    echo "${RED}✗ 实例数 N=$N 不合法（1..${MAX_N}）${RST}" >&2
    exit 2
fi

case "$TOPO" in
    split|shared) ;;
    *) echo "${RED}✗ 未知拓扑 TOPO=$TOPO（可选 split | shared）${RST}" >&2; exit 2 ;;
esac

if [ ! -d "$APDIR" ]; then fail "找不到 $APDIR"; fi
if [ ! -x "$APDIR/build/sitl/bin/arducopter" ]; then
    fail "仿真二进制不存在：$APDIR/build/sitl/bin/arducopter（先 REBUILD=1 ~/start_sim.sh 或手动 waf 编译）"
fi

echo "[1/5] 清理上一轮残留"
cleanup

echo
echo "[2/5] 计算各实例起始位置"

# 由 SITL_LOC（实例 0）沿 BEARING 方向每 SPACING 米排开一架。
# 纬度 1° ≈ 111320 m；经度 1° ≈ 111320·cos(lat) m。
eval "$(python3 - "$SITL_LOC" "$BEARING" "$SPACING" "$N" <<'PYEOF'
import math, sys
loc, bearing, spacing, n = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), int(sys.argv[4])
lat0, lon0, alt, hdg = (loc.split(',') + ['0', '0', '0'])[:4]
lat0, lon0 = float(lat0), float(lon0)
b = math.radians(bearing)
for i in range(n):
    d = i * spacing
    lat = lat0 + d * math.cos(b) / 111320.0
    lon = lon0 + d * math.sin(b) / (111320.0 * math.cos(math.radians(lat0)))
    print('LOC_%d=%.7f,%.7f,%s,%s' % (i, lat, lon, alt, hdg))
PYEOF
)" || fail "位置计算失败（python3 不可用？）"

for i in $(seq 0 $((N - 1))); do
    eval "loc=\$LOC_$i"
    echo "      实例 $i: HOME=$loc"
done

if [ "$REBUILD" = "1" ]; then
    echo
    echo "[2b] REBUILD=1：先串行编译（多实例绝不并发构建 —— 坑 6）"
    ( cd "$APDIR" && ./waf copter ) > "$RUN_DIR/waf-build.log" 2>&1 \
        || fail "waf 编译失败，见 $RUN_DIR/waf-build.log"
    ok "编译完成（$RUN_DIR/waf-build.log）"
fi

echo
echo "[3/5] 启动 $N 个实例"

# ---- 坑 3：非交互式 SSH 的 PATH 不含 ~/.local/bin ----
export PATH="$HOME/.local/bin:$PATH"

for i in $(seq 0 $((N - 1))); do
    eval "loc=\$LOC_$i"
    INST_DIR="$RUN_DIR/inst$i"
    TMP_DIR="$INST_DIR/tmp"
    mkdir -p "$TMP_DIR"
    export TMPDIR="$TMP_DIR"          # ---- 坑 4（每实例独立），车辆控制台落共享内
    if [ "$TOPO" = "shared" ]; then udp="$BASE_UDP"; else udp=$((BASE_UDP + i)); fi
    tcp=$((BASE_TCP + 10 * i))
    # ---- 坑 2：nohup + 重定向 + < /dev/null；坑 5：cd 到实例独立 cwd
    ( cd "$INST_DIR" && nohup python3 "$APDIR/Tools/autotest/sim_vehicle.py" \
        -v "$VEHICLE" -I "$i" --sysid $((i + 1)) \
        --custom-location="$loc" \
        --no-rebuild \
        --mavproxy-args="--daemon --out=udp:${HOST_IP}:${udp}" \
        > "$INST_DIR/console.log" 2>&1 < /dev/null & )
    ok "实例 $i 已拉起（SYSID=$((i+1)) tcp:${tcp} → udp:${HOST_IP}:${udp}）"
done

echo
echo "[4/5] 等待各实例就绪"
for i in $(seq 0 $((N - 1))); do
    tcp=$((BASE_TCP + 10 * i))
    wait_tcp "$tcp" 60 "实例 $i SITL 串口" || fail "实例 $i 未在 60s 内监听 tcp:${tcp}（查 $RUN_DIR/inst$i/console.log）"
done

echo
echo "[5/5] 自检"

# 车辆进程数（-x 精确匹配进程名，避免 pgrep -f 子串误报）
NCAR="$(pgrep -xc arducopter 2>/dev/null || echo 0)"
if [ "$NCAR" -eq "$N" ]; then
    ok "车辆进程 arducopter × $NCAR"
else
    fail "arducopter 进程数为 $NCAR，期望 $N"
fi

# 每个实例的 mavproxy 必须真的连上了各自飞控（TCP ESTABLISHED）
for i in $(seq 0 $((N - 1))); do
    tcp=$((BASE_TCP + 10 * i))
    ATTACHED=0
    for t in $(seq 1 20); do
        if ss -tn 2>/dev/null | grep ":${tcp}\b" | grep -q 'ESTAB'; then ATTACHED=1; break; fi
        sleep 1
    done
    if [ "$ATTACHED" = "1" ]; then
        ok "实例 $i mavproxy 已连上飞控（tcp:${tcp} ESTABLISHED）"
    else
        fail "实例 $i mavproxy 未连上飞控——检查 --daemon 是否生效（坑 1）"
    fi
done

NMP="$(pgrep -fc 'mavproxy\.py' 2>/dev/null || echo 0)"
if [ "$NMP" -ge "$N" ]; then
    ok "mavproxy 进程 × $NMP（--daemon）"
else
    fail "mavproxy 进程数为 $NMP，期望至少 $N（坑 1 / 坑 2）"
fi

# 记录本次运行的日志入口，方便从 Windows 侧直接打开
{
    echo "run_time   = $(date '+%Y-%m-%d %H:%M:%S')"
    echo "mode       = multi"
    echo "instances  = $N"
    echo "vehicle    = $VEHICLE"
    echo "host_ip    = $HOST_IP"
    echo "run_dir    = $RUN_DIR"
    for i in $(seq 0 $((N - 1))); do
        eval "loc=\$LOC_$i"
        if [ "$TOPO" = "shared" ]; then udp="$BASE_UDP"; else udp=$((BASE_UDP + i)); fi
        tcp=$((BASE_TCP + 10 * i))
        echo "inst$i      = SYSID=$((i+1)) tcp:${tcp} -> udp:${HOST_IP}:${udp} HOME=$loc dir=$RUN_DIR/inst$i"
    done
    echo "stop       = ~/stop_sim.sh"
    echo "check      = ~/check_sim.sh"
} > "$LOG_ROOT/last-run.txt"
ok "已写入 $LOG_ROOT/last-run.txt"

echo
echo "=============================================================="
echo " 多实例仿真已就绪（$N 架）"
echo
echo " 实例  SYSID  SITL-TCP  遥测UDP(→${HOST_IP})"
for i in $(seq 0 $((N - 1))); do
    if [ "$TOPO" = "shared" ]; then udp="$BASE_UDP"; else udp=$((BASE_UDP + i)); fi
    printf " %-5s %-5s %-9s %s\n" "$i" "$((i+1))" "$((BASE_TCP + 10*i))" "$udp"
done
echo
echo " Windows 侧验证收包（在 D:\\UAVControl 下执行）："
if [ "$TOPO" = "shared" ]; then
    echo "   python tools\\udp_probe.py --seconds 15 --port 14550"
    echo "   （探针输出 sysids 应为 1,2,3 —— 三架混流在同一端口）"
else
    echo "   python tools\\udp_probe.py --seconds 15 --port 14550   # 实例 0"
    echo "   python tools\\udp_probe.py --seconds 15 --port 14551   # 实例 1"
    echo "   （探针输出里的 sysid 应分别为 1 / 2 / ...）"
fi
echo
echo " 日志（Z: 盘可直接打开）：Z:\\${RUN_TS}\\inst<i>\\{console.log,tmp\\${VEHICLE}.log}"
echo " 停止： ~/stop_sim.sh"
echo "=============================================================="

exit 0
