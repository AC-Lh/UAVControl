#!/bin/bash
# =============================================================================
# stop_sim.sh —— 干净停止仿真并确认端口已释放
#
# 仿真进程是"起来容易停不干净"的典型：sim_vehicle.py 会派生 arducopter 与
# mavproxy.py，Gazebo 模式还有 gz sim。任何一个残留都会占住 5760/5501/14550，
# 让下一次启动静默失败。所以停止后必须验证端口真的空出来了。
# =============================================================================
set -u

PIDS_BEFORE="$(pgrep -af 'sim_vehicle\.py|bin/arducopter|mavproxy\.py|gz sim' 2>/dev/null || true)"

if [ -z "$PIDS_BEFORE" ]; then
    echo "没有正在运行的仿真进程。"
else
    echo "将停止以下进程："
    echo "$PIDS_BEFORE" | sed 's/^/  /'
    echo
fi

pkill -f 'sim_vehicle\.py' 2>/dev/null
pkill -f 'bin/arducopter'  2>/dev/null
pkill -f 'mavproxy\.py'    2>/dev/null
pkill -f 'gz sim'          2>/dev/null

# SIGTERM 给 5 秒，然后 SIGKILL
sleep 5
pkill -9 -f 'sim_vehicle\.py' 2>/dev/null
pkill -9 -f 'bin/arducopter'  2>/dev/null
pkill -9 -f 'mavproxy\.py'    2>/dev/null
pkill -9 -f 'gz sim'          2>/dev/null

# 确认端口释放。多实例 SITL 的 TCP = 5760+10*i（最多 8 实例到 5830），全部纳入
RC=0
for i in $(seq 1 15); do
    BUSY=""
    for p in 5760 5770 5780 5790 5800 5810 5820 5830 5501 9002; do
        ss -tln 2>/dev/null | grep -q ":${p}\b" && BUSY="$BUSY tcp:$p"
        ss -uln 2>/dev/null | grep -q ":${p}\b" && BUSY="$BUSY udp:$p"
    done
    if [ -z "$BUSY" ]; then
        echo "✓ 端口已释放（等待 ${i}s）"
        break
    fi
    [ "$i" = "15" ] && { echo "✗ 端口仍被占用：$BUSY" >&2; RC=1; }
    sleep 1
done

LEFT="$(pgrep -af 'sim_vehicle\.py|bin/arducopter|mavproxy\.py|gz sim' 2>/dev/null || true)"
if [ -n "$LEFT" ]; then
    echo "✗ 仍有残留进程：" >&2
    echo "$LEFT" | sed 's/^/  /' >&2
    RC=1
else
    echo "✓ 无残留进程"
fi

# 记录状态，便于从 Windows 侧确认。
# 必须先判断 ~/logs 是否存在：清理过残留后该目录可能已被删除，此时对
# "$HOME/logs/last-run.txt" 做 >> 重定向会在执行前就报 "No such file or directory"
# —— 而且那条错误由 shell 直接输出，块内的 2>/dev/null 拦不住。
if [ -d "$HOME/logs" ]; then
    {
        echo "stopped_at = $(date '+%Y-%m-%d %H:%M:%S')"
        echo "result     = $([ "$RC" = "0" ] && echo OK || echo FAILED)"
    } >> "$HOME/logs/last-run.txt" 2>/dev/null || true
fi

[ "$RC" = "0" ] && echo "仿真已停止。" || echo "停止不完整，请检查上面的残留。" >&2
exit $RC
