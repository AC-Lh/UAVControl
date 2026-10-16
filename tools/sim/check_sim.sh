#!/bin/bash
# =============================================================================
# check_sim.sh —— 仿真链路一键诊断
#
# 仿真跑在虚拟机里，Windows 只能通过 Samba 共享看到文件、通过 UDP 看到数据。
# 出问题时"是哪一段断了"必须能在一条命令里看出来，否则只能反复 SSH 乱猜。
# 本脚本按数据流向逐段检查，并对四个已知坑直接给出结论。
# =============================================================================
set -u

GRN=$'\033[32m'; RED=$'\033[31m'; YEL=$'\033[33m'; RST=$'\033[0m'
section() { echo; echo "=== $* ==="; }
yes_() { echo "  ${GRN}✓${RST} $*"; }
no_()  { echo "  ${RED}✗${RST} $*"; }
warn_(){ echo "  ${YEL}!${RST} $*"; }
info_(){ echo "  · $*"; }

HOST_IP="${HOST_IP:-192.168.150.1}"
APDIR="$HOME/ardupilot"

# ---------------------------------------------------------------------------
# 排除"本诊断自身及其父进程链"再匹配进程。
# 原因：pgrep -f 是按整条命令行做子串匹配，而本脚本自身、调用它的 SSH 包装
# shell、以及任何命令行里恰好出现 'arducopter'/'mavproxy.py'/'gz sim' 字样的
# 进程都会被命中 —— 2026-09-30 实测到"明明没有仿真在跑，却报 arducopter 在跑"。
# ---------------------------------------------------------------------------
ANCESTORS="$(p=$$; while [ -n "$p" ] && [ "$p" != "0" ] && [ "$p" != "1" ]; do
                 echo "$p"; p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
             done)"

# $1=pgrep 模式；输出匹配到的 PID（已排除本诊断进程链）
pids_external() {
    local pid
    pgrep -f "$1" 2>/dev/null | while IFS= read -r pid; do
        printf '%s\n' "$ANCESTORS" | grep -qx -- "$pid" && continue
        printf '%s\n' "$pid"
    done
}
running() { [ -n "$(pids_external "$1")" ]; }

echo "############################################################"
echo "# 仿真链路诊断  $(date '+%Y-%m-%d %H:%M:%S')"
echo "############################################################"

section "1. 进程"
if running 'sim_vehicle\.py'; then yes_ "sim_vehicle.py 在跑"; else no_ "sim_vehicle.py 不在"; fi
# arducopter 用 -x 精确匹配进程名，彻底避免命令行子串误报；多实例时数量应等于实例数
NACCAR="$(pgrep -xc arducopter 2>/dev/null || true)"
if [ -n "$NACCAR" ] && [ "$NACCAR" -ge 1 ]; then yes_ "arducopter 在跑 × $NACCAR"; else no_ "arducopter 不在"; fi
NMPROXY="$(pids_external 'mavproxy\.py' | wc -l)"
if [ "$NMPROXY" -ge 1 ]; then yes_ "mavproxy.py 在跑 × $NMPROXY"; else no_ "mavproxy.py 不在"; fi
if command -v gz >/dev/null 2>&1; then
    if running 'gz sim'; then yes_ "gz sim 在跑"; else info_ "gz sim 未运行（已安装 Gazebo）"; fi
else
    info_ "gz 未安装 —— Gazebo 已卸载，gazebo 模式与视频通道 5600 不可用"
fi

section "2. mavproxy 启动参数（坑 1：必须 --daemon）"
MP=""
MP_PIDS="$(pids_external 'mavproxy\.py')"
if [ -n "$MP_PIDS" ]; then
    MP="$(ps -o args= -p $(echo "$MP_PIDS" | tr '\n' ' ') 2>/dev/null || true)"
fi
if [ -n "$MP" ]; then
    echo "$MP" | sed 's/^/  /'
    case "$MP" in
        *--daemon*) yes_ "带 --daemon，非交互式 SSH 下不会因 stdin EOF 退出" ;;
        *)          no_   "缺 --daemon —— 这正是 2026-09-30 静默失败的原因" ;;
    esac
    case "$MP" in
        *"$HOST_IP"*) yes_ "转发目标含 $HOST_IP" ;;
        *)            warn_ "转发目标里没看到 $HOST_IP，确认 --out=udp:$HOST_IP:14550" ;;
    esac
else
    no_ "mavproxy 未运行，无法检查转发参数"
fi

section "3. 端口"
if ss -tln 2>/dev/null | grep -q ':5760\b'; then
    yes_ "tcp:5760 LISTEN（SITL 串口，mavproxy / 地面站从这里接入）"
else
    no_ "tcp:5760 未监听 —— SITL 没起来"
fi
if ss -tn 2>/dev/null | grep ':5760\b' | grep -q ESTAB; then
    yes_ "tcp:5760 已 ESTABLISHED（mavproxy ⇄ 飞控 链路成立）"
else
    no_ "tcp:5760 无 ESTABLISHED 连接 —— 转发链路没有建立"
fi

# 9002 只有 Gazebo 模式才需要；Gazebo 已卸载时不该报红
if ! command -v gz >/dev/null 2>&1; then
    info_ "Gazebo 已卸载，跳过 9002 检查"
elif running 'gz sim'; then
    if ss -uln 2>/dev/null | grep -q ':9002\b'; then
        yes_ "udp:9002 LISTEN（Gazebo JSON 通道）"
    else
        no_ "udp:9002 未监听（Gazebo JSON 通道）"
    fi
else
    info_ "Gazebo 已安装但未启动（纯 SITL 模式不需要 9002）"
fi
# 5501 不是监听端口：它是 mavproxy --sitl 的目标地址（把仿真状态发给 SITL）
info_ "tcp:5501 不参与检查：它是 mavproxy --sitl 的目标地址，正常不 LISTEN"

# 多实例（start_multi_sim.sh）：实例 i 的 SITL TCP = 5760+10*i，遥测 UDP = 14550+i
MULTI_LISTEN=""
MULTI_ESTAB=""
for p in 5760 5770 5780 5790 5800 5810 5820 5830; do
    ss -tln 2>/dev/null | grep -q ":${p}\b" && MULTI_LISTEN="$MULTI_LISTEN $p"
    ss -tn  2>/dev/null | grep ":${p}\b" | grep -q ESTAB && MULTI_ESTAB="$MULTI_ESTAB $p"
done
if [ -n "$MULTI_LISTEN" ]; then
    N_INST=$(( $(echo "$MULTI_LISTEN" | wc -w) ))
    yes_ "多实例 SITL × $N_INST 在监听:${MULTI_LISTEN}（tcp = 5760+10*i）"
    if [ "$(echo "$MULTI_ESTAB" | wc -w)" -eq "$N_INST" ]; then
        yes_ "全部实例 mavproxy 已接入:${MULTI_ESTAB}"
    else
        no_ "有实例未接入（LISTEN:${MULTI_LISTEN} vs ESTAB:${MULTI_ESTAB:-无}）"
    fi
fi

section "4. 环境（坑 3 / 坑 4）"
echo "  DISPLAY = [${DISPLAY:-}]   （非交互式 SSH 为空是正常的）"

# 真正的依赖是 ~/.local/bin/mavproxy.py 存在且可执行；PATH 只决定它能否被找到。
# 本诊断脚本自己也是非交互式 SSH 起的，PATH 里天然没有 ~/.local/bin —— 那是正常
# 现象（start_sim.sh 内部会自己补上），所以这里只作提示，不作失败判定。
if [ -x "$HOME/.local/bin/mavproxy.py" ]; then
    yes_ "mavproxy.py 存在且可执行：$HOME/.local/bin/mavproxy.py"
else
    no_ "缺少 $HOME/.local/bin/mavproxy.py —— MAVLink 无法转发（坑 3）"
fi
case ":$PATH:" in
    *":$HOME/.local/bin:"*) yes_ "当前 shell 的 PATH 含 ~/.local/bin" ;;
    *) warn_ "当前诊断 shell 的 PATH 不含 ~/.local/bin（非交互式 SSH 的正常现象，start_sim.sh 会自行补上）" ;;
esac
python3 -c 'import pymavlink,MAVProxy' 2>/dev/null && yes_ "pymavlink / MAVProxy 可导入" || no_ "pymavlink 或 MAVProxy 缺失"

# TMPDIR 只在仿真正在运行时才有判定意义（它决定车辆控制台落在共享内还是 /tmp）
if running 'sim_vehicle\.py'; then
    yes_ "仿真正在运行；车辆控制台路径见 last-run.txt 的 vehicle_log（由 start_sim.sh 指进共享内）"
fi

section "5. 转发目标可达性"
if ping -c1 -W2 "$HOST_IP" >/dev/null 2>&1; then
    yes_ "$HOST_IP 可 ping 通"
else
    warn_ "$HOST_IP ping 不通（Windows 常禁 ICMP，不代表 UDP 不通）"
fi

section "6. 最近一次运行"
if [ -f "$HOME/logs/last-run.txt" ]; then
    sed 's/^/  /' "$HOME/logs/last-run.txt"
else
    warn_ "没有 $HOME/logs/last-run.txt（还没用 start_sim.sh 启动过）"
fi
LATEST="$(ls -1dt "$HOME"/logs/*/ 2>/dev/null | head -1 || true)"
if [ -n "$LATEST" ]; then
    # 单实例布局：console.log + tmp/*.log；多实例布局：inst*/ 下各有一套
    for f in "$LATEST/console.log" "$LATEST"/tmp/*.log \
             "$LATEST"/inst*/console.log "$LATEST"/inst*/tmp/*.log "$LATEST/gz-sim.log"; do
        [ -s "$f" ] || continue
        echo
        echo "  --- $f （末 8 行）"
        tail -n 8 "$f" | sed 's/^/    /'
    done
fi

section "7. 仿真产物"
for d in "$APDIR/logs" "$APDIR/terrain"; do
    echo "  $d:"
    ls -lh "$d" 2>/dev/null | tail -n +2 | awk '{printf "    %-16s %s\n", $9, $5}' | tail -8
done
for f in "$APDIR/mav.parm" "$APDIR/mav.tlog" "$APDIR/mav.tlog.raw"; do
    if [ -e "$f" ]; then echo "  $(ls -lh "$f" | awk '{print $5"  "$9}')"; fi
done
ZERO="$(find "$APDIR/terrain" -maxdepth 1 -name '*.DAT' -size 0 2>/dev/null || true)"
if [ -n "$ZERO" ]; then
    no_ "存在 0 字节地形文件（下载被中断的残留）："
    echo "$ZERO" | sed 's/^/      /'
    echo "      删除后 AP_Terrain 会重新拉取： rm $ZERO"
fi

section "8. 磁盘 / 系统"
df -h "$HOME" | tail -1 | sed 's/^/  /'
echo "  uptime: $(uptime -p 2>/dev/null || uptime)"

echo
echo "------------------------------------------------------------"
echo "Windows 侧验证收包："
echo "  cd D:\\UAVControl"
echo "  python tools\\udp_probe.py --seconds 20 --log tools\\sim\\logs\\verify.log"
echo "------------------------------------------------------------"
