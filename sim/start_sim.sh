#!/bin/bash
# 一键启动 Gazebo + ArduPilot SITL + mavlink-router（全部在 WSL2 内，127.0.0.1 通信）
# 用法: bash /root/start_sim.sh [世界名]
#   世界名可选: iris_vision(默认，带视觉识别靶标) / iris_runway / iris_warehouse / zephyr_runway

WORLD=${1:-iris_vision}
# GUI_MODE=0 时只跑服务器（无界面，WSLg 下更稳定、实时率更高）
GUI_MODE=${GUI_MODE:-1}
# 成都信息工程大学（航空港校区）坐标：纬度,经度,海拔,航向
HOME_POS="30.584506,103.986210,0,0"

echo "=========================================="
echo " ArduPilot + Gazebo 仿真启动"
echo " 世界: $WORLD  (GUI_MODE=$GUI_MODE)"
echo " 起飞点: 成都信息工程大学 $HOME_POS"
echo "=========================================="

# ---------- 清理旧进程 ----------
pkill -f "gz sim" 2>/dev/null
pkill -f "arducopter" 2>/dev/null
pkill -f "mavlink-routerd" 2>/dev/null
sleep 3

export GZ_SIM_SYSTEM_PLUGIN_PATH=/usr/local/lib/ardupilot_gazebo
export GZ_SIM_RESOURCE_PATH=/usr/local/share/ardupilot_gazebo/models:/usr/local/share/ardupilot_gazebo/worlds
export DISPLAY=:0
# 与真机 calib 对齐：树莓派实标 K640 fx≈693.6（deploy/pi/vision/calib.yaml，
# 2304 基准 fx=1757.19 + FX_CORRECT=1.421），对应 640x360 方形像素
# HFOV = 2*atan(320/693.6) ≈ 0.8643 rad。2 m 处大码约 260 px（72% 高度）。
# 重装 ardupilot_gazebo 后该文件会恢复成 1.4，这里每次启动前统一打补丁。
CAM_SDF=/usr/local/share/ardupilot_gazebo/models/iris_with_standoffs/model.sdf
if [ -f "$CAM_SDF" ]; then
  sed -E -i 's|<horizontal_fov>[^<]*</horizontal_fov>|<horizontal_fov>0.8643</horizontal_fov>|' "$CAM_SDF"
  # 相机出图 50 Hz，配合 cam_screen --fps 50 与视觉检测 50 Hz
  sed -i 's|<update_rate>30</update_rate>|<update_rate>50</update_rate>|' "$CAM_SDF"
fi
# 关键：WSLg 默认用 llvmpipe 软件渲染（CPU 跑 3D，非常卡）
# 指定 d3d12 后走 Windows 的 D3D12 -> Radeon 核显硬件加速
export GALLIUM_DRIVER=d3d12
# ArduPilot 依赖装在 venv（install-prereqs 拒绝 root），统一用 venv 的 python/mavproxy
export PATH="/home/uav/venv-ardupilot/bin:$PATH"

# ---------- 1. Gazebo ----------
echo "[1/3] 启动 Gazebo ($WORLD)..."
cd /root
if [ "$GUI_MODE" = "0" ]; then
  setsid nohup gz sim -s -r "$WORLD.sdf" > /root/gz.log 2>&1 < /dev/null &
else
  setsid nohup gz sim -r "$WORLD.sdf" > /root/gz.log 2>&1 < /dev/null &
fi

for i in $(seq 1 30); do
  sleep 1
  if pgrep -f "gz sim (-s )?-r" > /dev/null 2>&1; then
    break
  fi
done
sleep 12

if ! pgrep -f "gz sim (-s )?-r" > /dev/null 2>&1; then
  echo "  !! Gazebo 启动失败，查看 /root/gz.log"
  tail -5 /root/gz.log
  exit 1
fi
echo "  OK (PID $(pgrep -f 'gz sim (-s )?-r' | head -1))"

# ---------- 2. SITL ----------
echo "[2/3] 启动 ArduPilot SITL (gazebo-iris, JSON 后端)..."
cd /root/ardupilot
setsid nohup Tools/autotest/sim_vehicle.py -v ArduCopter -f gazebo-iris \
  --model JSON --no-rebuild -w --no-mavproxy \
  -l "$HOME_POS" \
  > /root/sitl.log 2>&1 < /dev/null &
sleep 22

if ! pgrep -f "bin/arducopter" > /dev/null 2>&1; then
  echo "  !! SITL 启动失败，查看 /root/sitl.log"
  tail -8 /root/sitl.log
  exit 1
fi
echo "  OK (PID $(pgrep -f 'bin/arducopter' | head -1))"

# ---------- 3. mavlink-router ----------
# 2026-11-30 与真机对齐：仿真也用 mavlink-router（真机 Pi 上同一个守护进程），
# 不再用 mavproxy。SITL 的 5760 是 TCP server，router 作 TCP 客户端连入；
# 出口用 UDP normal 主动发：Windows 地面站 14550 + 本机伴飞端 14560。
WIN_GW=$(ip route | awk '/^default/ {print $3; exit}')
echo "[3/3] 启动 mavlink-router，遥测转发到 Windows ${WIN_GW}:14550 ..."
setsid nohup mavlink-routerd \
  -t 0 \
  -p 127.0.0.1:5760 \
  -e "${WIN_GW}:14550" \
  -e 127.0.0.1:14560 \
  -g info \
  > /root/mavrouter.log 2>&1 < /dev/null &
sleep 5

if pgrep -f "mavlink-routerd" > /dev/null 2>&1; then
  echo "  OK (PID $(pgrep -f 'mavlink-routerd' | head -1))"
else
  echo "  !! mavlink-router 未启动，查看 /root/mavrouter.log"
  tail -5 /root/mavrouter.log
fi

echo ""
echo "----------- 就绪 -----------"
echo " QGC 连接:  udp://0.0.0.0:14550"
echo " 日志文件:  /root/gz.log  /root/sitl.log  /root/mavrouter.log"
echo " 停止仿真:  bash /root/stop_sim.sh"
echo " Gazebo 窗口若被遮挡，Alt+Tab 切换"
echo "----------------------------"
