#!/usr/bin/env bash
# 树莓派设备配置/单元/代码与仓库基线的 SHA-256 一致性巡检（只读，不修改设备）
#
# 用途：部署后/巡检时发现"仓库快照 vs 设备实际"的漂移（AR-03）。
# 用法：
#   bash tools/pi-config-audit.sh
#   bash tools/pi-config-audit.sh --quiet     # 仅输出不一致项
# 退出码：0 = 全部一致；1 = 存在缺失/不一致；2 = SSH 不通
set -u

PI_HOST=${PI_HOST:-192.168.1.20}
PI_USER=${PI_USER:-zf}
QUIET=0
for arg in "$@"; do
  case "$arg" in
    --quiet|-q) QUIET=1 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
  esac
done

ROOT=$(cd "$(dirname "$0")/.." && pwd)

# 仓库相对路径|设备绝对路径
PAIRS=(
  "deploy/pi/etc/default/vision|/etc/default/vision"
  "deploy/pi/etc/default/srt-relay|/etc/default/srt-relay"
  "deploy/pi/etc/systemd/system/srt-relay.service|/etc/systemd/system/srt-relay.service"
  "deploy/pi/etc/systemd/system/mediamtx.service|/etc/systemd/system/mediamtx.service"
  "deploy/pi/etc/systemd/system/mavlink-router.service|/etc/systemd/system/mavlink-router.service"
  "pi/vision.service|/etc/systemd/system/vision.service"
  "deploy/pi/etc/systemd/system/vision.service.d/network-online.conf|/etc/systemd/system/vision.service.d/network-online.conf"
  "deploy/pi/etc/systemd/system/mavlink-router.service.d/override.conf|/etc/systemd/system/mavlink-router.service.d/override.conf"
  "deploy/pi/etc/mavlink-router/main.conf|/etc/mavlink-router/main.conf"
  "deploy/pi/home/zf/mediamtx.yml|/home/zf/mediamtx.yml"
  "tools/logrotate-vision.conf|/etc/logrotate.d/vision"
  "pi/vision_service.py|/home/zf/uavcontrol/pi/vision_service.py"
  "pi/vision_cameras.py|/home/zf/uavcontrol/pi/vision_cameras.py"
  "pi/requirements.txt|/home/zf/uavcontrol/pi/requirements.txt"
  "pi/env.example|/home/zf/uavcontrol/pi/env.example"
)

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=6)
if ! ssh "${SSH_OPTS[@]}" "${PI_USER}@${PI_HOST}" true 2>/dev/null; then
  echo "!! SSH 不通: ${PI_USER}@${PI_HOST}"
  exit 2
fi

# 一次 SSH 批量取设备端哈希
REMOTE_LIST=""
for pair in "${PAIRS[@]}"; do
  REMOTE_LIST+="${pair##*|}"$'\n'
done
REMOTE_OUT=$(printf '%s' "$REMOTE_LIST" | ssh "${SSH_OPTS[@]}" "${PI_USER}@${PI_HOST}" \
  'while IFS= read -r f; do
     [ -z "$f" ] && continue
     if [ -f "$f" ]; then
       printf "%s %s\n" "$(sha256sum "$f" | cut -d" " -f1)" "$f"
     else
       printf "MISSING %s\n" "$f"
     fi
   done')

FAILS=0
OKS=0
for pair in "${PAIRS[@]}"; do
  rel=${pair%%|*}
  dst=${pair##*|}
  local_file="${ROOT}/${rel}"
  if [ ! -f "$local_file" ]; then
    echo "MISS  ${rel}（仓库文件缺失）"
    FAILS=$((FAILS + 1))
    continue
  fi
  lh=$(sha256sum "$local_file" | cut -d' ' -f1)
  line=$(printf '%s\n' "$REMOTE_OUT" | grep -F " ${dst}" | head -n 1)
  rh=${line%% *}
  if [ "$rh" = "$lh" ]; then
    [ "$QUIET" -eq 1 ] || echo "PASS  ${dst}"
    OKS=$((OKS + 1))
  elif [ "$rh" = "MISSING" ] || [ -z "$rh" ]; then
    echo "MISS  ${dst}（设备不存在）"
    FAILS=$((FAILS + 1))
  else
    echo "DRIFT ${dst}（设备 $(printf '%s' "$rh" | cut -c1-12) != 仓库 $(printf '%s' "$lh" | cut -c1-12)）"
    FAILS=$((FAILS + 1))
  fi
done

echo "----"
echo "RESULT: OK=${OKS} DRIFT=${FAILS}"
[ "$FAILS" -eq 0 ]
