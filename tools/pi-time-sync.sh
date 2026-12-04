#!/usr/bin/env bash
# Pi 时间源与日志时基（ARCH-08）
#
# 背景：vision_service 的日志行已带墙钟 + monotonic（`m=...`），
#      图传延迟测量（ClockSync + JPEG COM 的 PLMAP_TS）走 monotonic，不受本脚本影响；
#      本脚本只解决"地面与 Pi 日志/录像按墙钟对时"这一件事。
#
# 用法（Pi 上执行）：
#   bash tools/pi-time-sync.sh              # 只读检查（默认）
#   sudo bash tools/pi-time-sync.sh --apply-ntp   # 有网：chrony 走 NTP
#   sudo bash tools/pi-time-sync.sh --apply-gps   # 无网：chrony 回退 GPS（gpsd SHM）
#
# 说明：
#   - 两种模式都写 /etc/chrony/conf.d/ 下的独立 drop-in，不改系统自带 chrony.conf；
#   - --apply-ntp 与 --apply-gps 互斥：后执行的会删除前一个 drop-in；
#   - GPS 回退依赖 gpsd 把 GPS 时间写入 SHM 0（需 GPS 已定位，冷启动可能数分钟）。
set -euo pipefail

NTP_SERVERS=${NTP_SERVERS:-"ntp.aliyun.com time.cloudflare.com"}
CHRONY_CONF_DIR=${CHRONY_CONF_DIR:-/etc/chrony/conf.d}
NTP_FILE="${CHRONY_CONF_DIR}/10-uav-ntp.conf"
GPS_FILE="${CHRONY_CONF_DIR}/20-uav-gps.conf"

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "!! 该操作需要 root：sudo bash $0 $1"
    exit 1
  fi
}

restart_chrony() {
  if systemctl list-unit-files 2>/dev/null | grep -q '^chrony\.service'; then
    systemctl enable chrony.service >/dev/null 2>&1 || true
    systemctl restart chrony.service
  elif systemctl list-unit-files 2>/dev/null | grep -q '^chronyd\.service'; then
    systemctl enable chronyd.service >/dev/null 2>&1 || true
    systemctl restart chronyd.service
  else
    echo "!! 未找到 chrony.service / chronyd.service，请先安装 chrony"
    exit 1
  fi
  sleep 1
}

check() {
  echo "== 系统时间 =="
  if command -v timedatectl >/dev/null 2>&1; then
    timedatectl status || true
  else
    date
  fi
  if command -v chronyc >/dev/null 2>&1; then
    echo "== chrony tracking =="
    chronyc tracking || true
    echo "== chrony sources =="
    chronyc sources -v || true
  else
    echo "!! 未安装 chrony（sudo apt install chrony）"
  fi
  echo "== drop-in =="
  ls -l "$NTP_FILE" "$GPS_FILE" 2>/dev/null || echo "（未配置，使用系统默认时间源）"
  echo "== 日志时基 =="
  echo "vision_service 日志行格式：[HH:MM:SS m=<monotonic>] msg；"
  echo "跨端对时以墙钟为准，进程内事件顺序以 m= 为准。"
}

apply_ntp() {
  need_root --apply-ntp
  if ! command -v chronyc >/dev/null 2>&1; then
    echo "==> 安装 chrony"
    apt-get update -qq
    apt-get install -y chrony
  fi
  mkdir -p "$CHRONY_CONF_DIR"
  {
    echo "# 由 tools/pi-time-sync.sh 生成（ARCH-08，NTP 模式）"
    for s in $NTP_SERVERS; do
      echo "pool $s iburst"
    done
    echo "makestep 1.0 3"
  } > "$NTP_FILE"
  rm -f "$GPS_FILE"
  restart_chrony
  check
}

apply_gps() {
  need_root --apply-gps
  if ! command -v chronyc >/dev/null 2>&1; then
    echo "==> 安装 chrony"
    apt-get update -qq
    apt-get install -y chrony
  fi
  mkdir -p "$CHRONY_CONF_DIR"
  cat > "$GPS_FILE" <<'EOF'
# 由 tools/pi-time-sync.sh 生成（ARCH-08，无网 GPS 回退）
# 依赖 gpsd 把 GPS 时间写入 SHM 0：sudo apt install gpsd gpsd-clients
refclock SHM 0 refid GPS offset 0.0 delay 0.2 precision 1e-3 prefer
# 若 GPS 的 PPS 接入 GPIO（/dev/pps0），取消下面一行可到亚毫秒级：
# refclock PPS /dev/pps0 refid PPS lock GPS
EOF
  rm -f "$NTP_FILE"
  systemctl enable gpsd >/dev/null 2>&1 || true
  systemctl restart gpsd >/dev/null 2>&1 || echo "!! gpsd 未运行（先确认 GPS 已接并定位）"
  restart_chrony
  check
}

case "${1:---check}" in
  --check) check ;;
  --apply-ntp) apply_ntp ;;
  --apply-gps) apply_gps ;;
  -h|--help) sed -n '2,22p' "$0" ;;
  *) echo "未知参数：$1（可用：--check / --apply-ntp / --apply-gps）"; exit 2 ;;
esac
