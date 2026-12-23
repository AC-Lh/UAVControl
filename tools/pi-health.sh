#!/usr/bin/env bash
# 树莓派运行态健康检查（只读，不修改任何配置）
#
# 用途：上线前后巡检 / cron 或 systemd timer 周期执行做监控告警入口。
# 判据：核心服务 active、/health 返回 ok、/status 帧率与温度达标、
#       SD 卡余量充足、系统时间已同步（仅告警不影响退出码）。
# 退出码：0 = 全部通过（允许 WARN）；1 = 存在 FAIL（需要立即处理）。
#
# 用法：
#   bash tools/pi-health.sh
#   bash tools/pi-health.sh --quiet     # 仅输出未通过项
set -u

QUIET=0
for arg in "$@"; do
  case "$arg" in
    --quiet|-q) QUIET=1 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
  esac
done

FAILS=0
WARNS=0

ok()   { [ "$QUIET" -eq 1 ] || echo "PASS  $*"; }
warn() { WARNS=$((WARNS + 1)); echo "WARN  $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL  $*"; }

# 1) 核心服务
for svc in vision.service mediamtx.service srt-relay.service mavlink-router.service; do
  if systemctl is-active --quiet "$svc"; then
    ok "service $svc active"
  else
    fail "service $svc inactive ($(systemctl is-active "$svc" 2>/dev/null))"
  fi
done

# 2) HTTP 健康检查（端口与日志路径可经环境变量覆盖，默认与 vision_service 一致）
UAV_HTTP_PORT=${UAV_HTTP_PORT:-8000}
VISION_LOG=${VISION_LOG:-/home/zf/uavcontrol/logs/vision_service.log}
if command -v curl >/dev/null 2>&1; then
  HEALTH=$(curl -s --max-time 4 "http://127.0.0.1:${UAV_HTTP_PORT}/health" || true)
  if [ "$HEALTH" = "ok" ]; then
    ok "vision /health = ok"
  else
    fail "vision /health = '${HEALTH:-<no response>}'"
  fi

  STATUS=$(curl -s --max-time 4 "http://127.0.0.1:${UAV_HTTP_PORT}/status" || true)
  if [ -n "$STATUS" ] && command -v python3 >/dev/null 2>&1; then
    eval "$(printf '%s' "$STATUS" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    print("S_FPS=-1; S_TEMP=")
    raise SystemExit
print("S_FPS=%s; S_TEMP=%s; S_STALE=%s; S_PROFILE=%s; S_DETMS=%s" % (
    d.get("fps", -1), d.get("temp_c", ""), d.get("stale", ""),
    d.get("profile", ""), d.get("det_ms", -1)))
' 2>/dev/null || true)"
    # 默认值兜底
    S_FPS=${S_FPS:--1}; S_TEMP=${S_TEMP:-}; S_STALE=${S_STALE:-}; S_PROFILE=${S_PROFILE:-}; S_DETMS=${S_DETMS:--1}

    # 帧率：采集应 >= 25 fps；启动初期可能略低，给 20 下限
    if awk "BEGIN{exit !($S_FPS >= 20)}"; then
      ok "/status fps=$S_FPS profile=$S_PROFILE det_ms=$S_DETMS"
    else
      fail "/status fps=$S_FPS (<20) profile=$S_PROFILE"
    fi
    if [ "$S_STALE" = "True" ]; then
      warn "/status stale=True（检测结果超时，检查检测线程）"
    fi
    if [ -n "$S_TEMP" ]; then
      if awk "BEGIN{exit !($S_TEMP >= 78)}"; then
        fail "SoC temp=${S_TEMP}C >= 78C（接近/超过软降频线，立即散热或降载）"
      elif awk "BEGIN{exit !($S_TEMP >= 70)}"; then
        warn "SoC temp=${S_TEMP}C >= 70C（目标上限 70C，关注散热）"
      else
        ok "SoC temp=${S_TEMP}C"
      fi
    fi
  else
    warn "/status 无法解析或 curl 不可用"
  fi
else
  warn "curl 不可用，跳过 HTTP 健康检查"
fi

# 3) 磁盘空间
ROOT_USE=$(df -P / | awk 'NR==2 {gsub(/%/,"",$5); print $5}')
if [ -n "$ROOT_USE" ] && [ "$ROOT_USE" -ge 85 ] 2>/dev/null; then
  fail "root disk used ${ROOT_USE}% >= 85%"
elif [ -n "$ROOT_USE" ] && [ "$ROOT_USE" -ge 75 ] 2>/dev/null; then
  warn "root disk used ${ROOT_USE}% >= 75%"
else
  ok "root disk used ${ROOT_USE:-unknown}%"
fi

# 4) 日志体量（未装 logrotate 时防止 SD 写满）
LOG=$VISION_LOG
if [ -f "$LOG" ]; then
  LOG_MB=$(( $(wc -c < "$LOG") / 1048576 ))
  if [ "$LOG_MB" -ge 200 ]; then
    fail "vision_service.log ${LOG_MB} MB >= 200 MB（安装 logrotate 或清理）"
  elif [ "$LOG_MB" -ge 50 ]; then
    warn "vision_service.log ${LOG_MB} MB >= 50 MB"
  else
    ok "vision_service.log ${LOG_MB} MB"
  fi
fi

# 5) 时钟同步（仅告警：离线现场可能用 GPS/手动校时）
if command -v timedatectl >/dev/null 2>&1; then
  if timedatectl show -p NTPSynchronized --value 2>/dev/null | grep -q yes; then
    ok "system clock synchronized"
  else
    warn "system clock NOT synchronized（日志时间跨端对齐会受影响）"
  fi
fi

echo "----"
echo "RESULT: FAIL=$FAILS WARN=$WARNS"
[ "$FAILS" -eq 0 ]
