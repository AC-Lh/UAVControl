#!/usr/bin/env bash
set -euo pipefail
# 安装 HWM 服务端（Linux / systemd，内嵌 SQLite + 双端口，无需 PostgreSQL）。
# 默认：管理口 127.0.0.1:18444（本机免登录），Agent 口 127.0.0.1:18443（本机 Agent 或本机 Nginx 反代）。
# 局域网 Agent 直连示例：
#   sudo ./install-server.sh --bin ./bin/hwm-server-linux-amd64 --agent-host 0.0.0.0 \
#     --tls-cert /etc/hwm/certs/server.crt --tls-key /etc/hwm/certs/server.key

BIN_SRC=""
if [[ -f "./bin/hwm-server-linux-amd64" ]]; then BIN_SRC="./bin/hwm-server-linux-amd64"; else BIN_SRC="./bin/hwm-server"; fi
DB_FILE="/var/lib/hwm/hwm.db"
AGENT_HOST="127.0.0.1"
AGENT_PORT="18443"
MGMT_HOST="127.0.0.1"
MGMT_PORT="18444"
TLS_CERT=""
TLS_KEY=""
ALLOW_PLAINTEXT="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin) BIN_SRC="$2"; shift 2 ;;
    --db-file) DB_FILE="$2"; shift 2 ;;
    --agent-host) AGENT_HOST="$2"; shift 2 ;;
    --agent-port) AGENT_PORT="$2"; shift 2 ;;
    --mgmt-host) MGMT_HOST="$2"; shift 2 ;;
    --mgmt-port) MGMT_PORT="$2"; shift 2 ;;
    --tls-cert) TLS_CERT="$2"; shift 2 ;;
    --tls-key) TLS_KEY="$2"; shift 2 ;;
    --allow-plaintext) ALLOW_PLAINTEXT="1"; shift ;;
    *) echo "未知参数: $1"; exit 1 ;;
  esac
done

is_loopback() {
  case "$1" in
    localhost|127.*|::1) return 0 ;;
    *) return 1 ;;
  esac
}

if [[ $EUID -ne 0 ]]; then echo "请使用 root 运行"; exit 1; fi
if [[ ! -f "$BIN_SRC" ]]; then echo "找不到二进制: $BIN_SRC"; exit 1; fi
if [[ ( -n "$TLS_CERT" && -z "$TLS_KEY" ) || ( -z "$TLS_CERT" && -n "$TLS_KEY" ) ]]; then
  echo "--tls-cert 与 --tls-key 必须同时提供"; exit 1
fi
if [[ "$ALLOW_PLAINTEXT" != "1" && -z "$TLS_CERT" ]]; then
  if ! is_loopback "$AGENT_HOST"; then echo "Agent 口监听非回环地址 $AGENT_HOST 需要 TLS（--tls-cert/--tls-key），或内网调试显式加 --allow-plaintext"; exit 1; fi
  if ! is_loopback "$MGMT_HOST" ; then echo "管理口监听非回环地址 $MGMT_HOST 禁止明文 HTTP（需要 TLS）"; exit 1; fi
fi

MGMT_TOKEN=""
if ! is_loopback "$MGMT_HOST"; then
  MGMT_TOKEN="$(openssl rand -hex 24 2>/dev/null || head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')"
fi
HMAC_KEY="$(openssl rand -hex 32 2>/dev/null || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"

id hwm >/dev/null 2>&1 || useradd --system --home-dir /var/lib/hwm --shell /usr/sbin/nologin hwm
install -d -o hwm -g hwm -m 0750 /opt/hwm/bin /var/lib/hwm /var/log/hwm
install -d -m 0750 /etc/hwm
install -m 0755 "$BIN_SRC" /opt/hwm/bin/hwm-server

if [[ ! -f /etc/hwm/hwm-server.env ]]; then
  cat >/etc/hwm/hwm-server.env <<EOF
# Agent 接口（只提供 /api/v1/agent/*，校验节点令牌）
HWM_HOST=$AGENT_HOST
HWM_PORT=$AGENT_PORT
# 管理接口（只提供管理 API，非回环必须设 HWM_MGMT_TOKEN）
HWM_MGMT_HOST=$MGMT_HOST
HWM_MGMT_PORT=$MGMT_PORT
HWM_MGMT_TOKEN=$MGMT_TOKEN
# SQLite 单文件路径（不是 PostgreSQL DSN）
HWM_DATABASE_URL=$DB_FILE
HWM_TLS_CERT=$TLS_CERT
HWM_TLS_KEY=$TLS_KEY
HWM_ALLOW_PLAINTEXT=$ALLOW_PLAINTEXT
HWM_AUDIT_HMAC_KEY=$HMAC_KEY
HWM_TRUSTED_PROXIES=
HWM_LOG_FILE=/var/log/hwm/hwm-server.log
HWM_LOG_LEVEL=INFO
EOF
  chown root:hwm /etc/hwm/hwm-server.env
  chmod 0640 /etc/hwm/hwm-server.env
  echo "已生成 /etc/hwm/hwm-server.env（含随机审计 HMAC 密钥，请勿删除或重置）"
  if [[ -n "$MGMT_TOKEN" ]]; then
    echo "已为非回环管理口生成共享令牌：$MGMT_TOKEN"
  fi
else
  echo "保留已有 /etc/hwm/hwm-server.env（如需修改监听地址/证书请编辑该文件后重启服务）"
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
install -m 0644 "$SCRIPT_DIR/hwm-server.service" /etc/systemd/system/hwm-server.service
systemctl daemon-reload
systemctl enable --now hwm-server
sleep 1
systemctl --no-pager --full status hwm-server || true
echo "HWM 服务端已安装。管理口 $MGMT_HOST:$MGMT_PORT（本机管理端），Agent 口 $AGENT_HOST:$AGENT_PORT。"
