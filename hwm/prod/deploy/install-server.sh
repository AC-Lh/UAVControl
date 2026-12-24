#!/usr/bin/env bash
set -euo pipefail
# 安装 HWM 服务端（Linux / systemd）
# 前置：已构建 Linux 二进制（GOOS=linux GOARCH=amd64 go build -o bin/hwm-server ./cmd/hwm-server）
# 用法：sudo ./install-server.sh [--bin ./bin/hwm-server] [--db-url postgres://...]

BIN_SRC="./bin/hwm-server"
DB_URL="postgres://hwm:CHANGE_ME@127.0.0.1:5432/hwm?sslmode=require"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin) BIN_SRC="$2"; shift 2 ;;
    --db-url) DB_URL="$2"; shift 2 ;;
    *) echo "未知参数: $1"; exit 1 ;;
  esac
done
if [[ $EUID -ne 0 ]]; then echo "请使用 root 运行"; exit 1; fi
if [[ ! -f "$BIN_SRC" ]]; then echo "找不到二进制: $BIN_SRC"; exit 1; fi

id hwm >/dev/null 2>&1 || useradd --system --home-dir /var/lib/hwm --shell /usr/sbin/nologin hwm
install -d -o hwm -g hwm -m 0750 /opt/hwm/bin /var/lib/hwm /var/log/hwm /etc/hwm
install -m 0755 "$BIN_SRC" /opt/hwm/bin/hwm-server
if [[ ! -f /etc/hwm/hwm-server.env ]]; then
  # 2026-12-23 审查：不再落盘固定默认口令，改为安装时随机生成
  rand_pw() { openssl rand -hex 8 2>/dev/null || head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
  ADMIN_PW="$(rand_pw)"
  OPERATOR_PW="$(rand_pw)"
  VIEWER_PW="$(rand_pw)"
  cat >/etc/hwm/hwm-server.env <<EOF
HWM_HOST=127.0.0.1
HWM_PORT=18443
HWM_DATABASE_URL=$DB_URL
HWM_ADMIN_PASSWORD=$ADMIN_PW
HWM_OPERATOR_PASSWORD=$OPERATOR_PW
HWM_VIEWER_PASSWORD=$VIEWER_PW
# 配置 TLS 后由 Nginx/本进程提供 HTTPS；未配置时仅允许回环明文监听
HWM_TLS_CERT=
HWM_TLS_KEY=
HWM_ALLOW_PLAINTEXT=0
HWM_LOG_FILE=/var/log/hwm/hwm-server.log
HWM_LOG_LEVEL=INFO
EOF
  chown root:hwm /etc/hwm/hwm-server.env
  chmod 0640 /etc/hwm/hwm-server.env
  echo "已生成 /etc/hwm/hwm-server.env（初始账号口令为随机值，见文件；请修改数据库口令并配置 TLS）"
  echo "  账号 admin / 口令 $ADMIN_PW（请登录后立即修改）"
fi
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
install -m 0644 "$SCRIPT_DIR/hwm-server.service" /etc/systemd/system/hwm-server.service
systemctl daemon-reload
systemctl enable --now hwm-server
sleep 1
systemctl --no-pager --full status hwm-server || true
echo "HWM 服务端已安装。请配置 Nginx/防火墙，并在管理端登录后立即修改默认口令。"
