#!/bin/bash
# 树莓派数传/图传接入地面（CX577X 电台 IP 透传，192.168.1.x）
# 用法：sudo bash setup_radio_gcs.sh
# 作用：
#   1) mavlink-router 出口加 gcs-radio -> 地面 192.168.1.100:14550
#      （当前配置指向旧的手机热点 192.168.43.159，地面收不到遥测）
#   2) 图传转推注册为 systemd 服务（MJPEG 8000 -> mediamtx RTSP 8554/stream）
#      PlanMap 图传填 rtsp://192.168.1.20:8554/stream（传输模式 tcp）
set -e
[ "$(id -u)" -eq 0 ] || { echo "请用 sudo 运行"; exit 1; }

CONF=/etc/mavlink-router/main.conf
cp -n "$CONF" "$CONF.bak.$(date +%Y%m%d%H%M)" 2>/dev/null || true
cat > "$CONF" <<'EOF'
[General]
TcpServerPort=0

[UartEndpoint fc]
Device=/dev/serial0
Baud=57600

[UdpEndpoint gcs-radio]
Mode=Normal
Address=192.168.1.100
Port=14550

[UdpEndpoint local_probe]
Mode=Normal
Address=127.0.0.1
Port=14560

# 旧热点网段出口（保留作记录，不再启用）
#[UdpEndpoint gcs-wifi]
#Mode=Normal
#Address=192.168.137.1
#Port=14550
EOF
systemctl restart mavlink-router
sleep 2
systemctl is-active mavlink-router
journalctl -u mavlink-router -n 5 --no-pager | tail -5

# ---- 图传转推服务（重启后自动拉起）----
cat > /etc/systemd/system/cam-push.service <<'EOF'
[Unit]
Description=Vision MJPEG -> mediamtx RTSP (for PlanMap)
After=network.target mediamtx.service

[Service]
User=zf
ExecStart=/usr/bin/ffmpeg -hide_banner -loglevel warning -f mjpeg \
  -i http://127.0.0.1:8000/stream \
  -c:v libx264 -preset ultrafast -tune zerolatency -b:v 1500k -g 25 \
  -pix_fmt yuv420p -f rtsp rtsp://127.0.0.1:8554/stream
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now cam-push
sleep 3
systemctl is-active cam-push
echo "完成：数传出口 192.168.1.100:14550；图传 rtsp://192.168.1.20:8554/stream"
