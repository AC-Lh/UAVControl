#!/usr/bin/env bash
# 树莓派热更：rsync pi/ → Pi → 重启 systemd → 健康检查
#
# 用法（WSL 内，仓库根目录）：
#   PI_HOST=192.168.1.20 PI_USER=zf bash tools/pi-deploy.sh
#   PI_HOST=192.168.1.20 PI_USER=zf bash tools/pi-deploy.sh --no-restart
#
# 只用于验证未提交改动；正式同步请用 Pi 侧 git pull（见 pi/README.md）。
set -euo pipefail

PI_HOST=${PI_HOST:-192.168.1.20}
PI_USER=${PI_USER:-zf}
PI_DIR=${PI_DIR:-/home/zf/uavcontrol}
SERVICE=${SERVICE:-vision.service}
HEALTH=${HEALTH:-http://127.0.0.1:8000/health}
RESTART=1

for arg in "$@"; do
  case "$arg" in
    --no-restart) RESTART=0 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
  esac
done

ROOT=$(cd "$(dirname "$0")/.." && pwd)

echo "==> 检查 SSH: ${PI_USER}@${PI_HOST}"
if ! ssh -o BatchMode=yes -o ConnectTimeout=6 "${PI_USER}@${PI_HOST}" true 2>/dev/null; then
  echo "!! SSH 不通。先在 Windows 侧确认: ping ${PI_HOST}; 并配好免密（ssh-keygen + ssh-copy-id）"
  exit 1
fi

echo "==> 同步 pi/ -> ${PI_DIR}/pi/"
rsync -az --delete \
  --exclude '__pycache__' --exclude '*.log' \
  "${ROOT}/pi/" "${PI_USER}@${PI_HOST}:${PI_DIR}/pi/"

if [ "$RESTART" -eq 1 ]; then
  echo "==> 重启 ${SERVICE}"
  # 需要 zf 对 systemctl restart 有免密权限：
  #   echo 'zf ALL=(ALL) NOPASSWD: /bin/systemctl restart vision.service, /bin/systemctl status vision.service' | sudo tee /etc/sudoers.d/vision
  ssh -t "${PI_USER}@${PI_HOST}" "sudo systemctl restart ${SERVICE}"
  sleep 1
fi

echo "==> 健康检查 ${HEALTH}"
ssh "${PI_USER}@${PI_HOST}" "curl -s --max-time 4 ${HEALTH} || echo '!! /health 无响应，看日志: /home/zf/uavcontrol/logs/vision_service.log'"
