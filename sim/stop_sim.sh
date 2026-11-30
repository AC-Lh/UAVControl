#!/bin/bash
# 一键停止 Gazebo + SITL + mavlink-router
echo "停止 ArduPilot + Gazebo 仿真..."

pkill -f "mavlink-routerd" 2>/dev/null && echo "  mavlink-router 已停止"
pkill -f "arducopter" 2>/dev/null && echo "  SITL 已停止"
pkill -f "sim_vehicle" 2>/dev/null
pkill -f "gz sim" 2>/dev/null && echo "  Gazebo 已停止"

# 等待自然退出，超时则强杀
for i in 1 2 3 4 5; do
    if ! pgrep -f "gz sim|bin/arducopter|mavlink-routerd" > /dev/null 2>&1; then
        break
    fi
    sleep 1
done

if pgrep -f "gz sim" > /dev/null 2>&1; then
    echo "  Gazebo 未响应 SIGTERM，强制结束"
    pkill -9 -f "gz sim" 2>/dev/null
fi
if pgrep -f "bin/arducopter" > /dev/null 2>&1; then
    pkill -9 -f "bin/arducopter" 2>/dev/null
fi
sleep 1

remain=$(pgrep -af "gz sim|bin/arducopter|mavlink-routerd" 2>/dev/null | grep -v pgrep | wc -l)
if [ "$remain" -eq 0 ]; then
    echo "全部已停止"
else
    echo "仍有残留进程:"
    pgrep -af "gz sim|bin/arducopter|mavlink-routerd" | grep -v pgrep
fi
