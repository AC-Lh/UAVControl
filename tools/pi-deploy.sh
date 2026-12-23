#!/usr/bin/env bash
# 树莓派热更：rsync pi/ → Pi → 重启 systemd → 健康检查
#
# 用法（WSL 内，仓库根目录）：
#   PI_HOST=192.168.1.20 PI_USER=zf bash tools/pi-deploy.sh
#   PI_HOST=192.168.1.20 PI_USER=zf bash tools/pi-deploy.sh --no-restart
#   PI_HOST=192.168.1.20 PI_USER=zf bash tools/pi-deploy.sh --install-defaults
#   PI_HOST=192.168.1.20 PI_USER=zf bash tools/pi-deploy.sh --install-logrotate
#
# 只用于验证未提交改动；正式同步请用 Pi 侧 git pull（见 pi/README.md）。
set -euo pipefail

PI_HOST=${PI_HOST:-192.168.1.20}
PI_USER=${PI_USER:-zf}
PI_DIR=${PI_DIR:-/home/zf/uavcontrol}
SERVICE=${SERVICE:-vision.service}
# HEALTH 默认取远端 /etc/default/vision 的 UAV_HTTP_PORT（见下），避免用本地 WSL 环境变量误判
RESTART=1
INSTALL_DEFAULTS=0
INSTALL_LOGROTATE=0

for arg in "$@"; do
  case "$arg" in
    --no-restart) RESTART=0 ;;
    --install-defaults) INSTALL_DEFAULTS=1 ;;
    --install-logrotate) INSTALL_LOGROTATE=1 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
  esac
done

ROOT=$(cd "$(dirname "$0")/.." && pwd)

echo "==> 检查 SSH: ${PI_USER}@${PI_HOST}"
if ! ssh -o BatchMode=yes -o ConnectTimeout=6 "${PI_USER}@${PI_HOST}" true 2>/dev/null; then
  echo "!! SSH 不通。先在 Windows 侧确认: ping ${PI_HOST}; 并配好免密（ssh-keygen + ssh-copy-id）"
  exit 1
fi

REMOTE_HTTP_PORT=$(ssh -o BatchMode=yes "${PI_USER}@${PI_HOST}" \
  "grep -E '^UAV_HTTP_PORT=' /etc/default/vision 2>/dev/null | tail -n1 | cut -d= -f2 | cut -d'#' -f1 | tr -d ' '" 2>/dev/null || true)
HEALTH=${HEALTH:-http://127.0.0.1:${REMOTE_HTTP_PORT:-8000}/health}

echo "==> 同步 pi/ -> ${PI_DIR}/pi/"
rsync -az --delete \
  --exclude '__pycache__' --exclude '*.log' \
  "${ROOT}/pi/" "${PI_USER}@${PI_HOST}:${PI_DIR}/pi/"

# MAINT-01：/etc/default/vision 只首次生成，绝不覆盖现场标定（标签尺寸/网卡/IP）。
if [ "$INSTALL_DEFAULTS" -eq 1 ]; then
  echo "==> 安装 /etc/default/vision（已存在则保留）"
  ssh "${PI_USER}@${PI_HOST}" "
    if [ -f /etc/default/vision ]; then
      echo '    已存在，保留现场参数（需要重置请手动 cp pi/env.example）'
    else
      sudo install -m 644 ${PI_DIR}/pi/env.example /etc/default/vision &&
        echo '    已按 pi/env.example 生成，请按现场修改 UAV_IFACE / UAV_TAG_*'
    fi"
fi

# MAINT-02：日志轮转（P4 已备配置文件），安装后 dry-run 校验。
if [ "$INSTALL_LOGROTATE" -eq 1 ]; then
  echo "==> 安装日志轮转 /etc/logrotate.d/vision"
  scp -q "${ROOT}/tools/logrotate-vision.conf" \
    "${PI_USER}@${PI_HOST}:/tmp/logrotate-vision.conf"
  ssh "${PI_USER}@${PI_HOST}" "
    sudo install -m 644 /tmp/logrotate-vision.conf /etc/logrotate.d/vision &&
    rm -f /tmp/logrotate-vision.conf &&
    sudo logrotate -d /etc/logrotate.d/vision >/dev/null &&
    echo '    已安装（dry-run 通过）'"
fi

if [ "$RESTART" -eq 1 ]; then
  echo "==> 重启 ${SERVICE}"
  # 需要 zf 对 systemctl restart 有免密权限：
  #   echo 'zf ALL=(ALL) NOPASSWD: /bin/systemctl restart vision.service, /bin/systemctl status vision.service' | sudo tee /etc/sudoers.d/vision
  ssh -t "${PI_USER}@${PI_HOST}" "sudo systemctl restart ${SERVICE}"
  sleep 1
fi

echo "==> 健康检查 ${HEALTH}"
ssh "${PI_USER}@${PI_HOST}" "curl -s --max-time 4 ${HEALTH} || echo '!! /health 无响应，看日志: /home/zf/uavcontrol/logs/vision_service.log'"

# 部署后巡检：配置/单元/代码与仓库基线（deploy/pi 快照、pi/、tools/）的 SHA-256 一致性
AUDIT="$(cd "$(dirname "$0")" && pwd)/pi-config-audit.sh"
if [ -f "$AUDIT" ]; then
  echo
  PI_HOST="$PI_HOST" PI_USER="$PI_USER" bash "$AUDIT" || echo "!! 配置与仓库基线存在漂移（见上），请按 deploy/pi/README.md 恢复"
fi
