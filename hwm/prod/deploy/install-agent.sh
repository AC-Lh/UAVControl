#!/usr/bin/env bash
set -euo pipefail
echo "[hwm-agent] 需求已收敛为仅管理 Windows 主机，不再提供 Linux/ARM Agent 安装；请在 Windows 主机使用 deploy/install-agent.ps1" >&2
exit 2
# 以下为历史 Linux Agent 安装脚本，保留供参考，不再执行
# 安装 HWM 节点 Agent（Linux / 树莓派）
# --server 指向服务端【Agent 口】（默认 18443；Nginx TLS 终止时为 https://域名），不是管理口 18444。
# 用法：sudo ./install-agent.sh --server https://hwm.example.com:18443 --token <注册令牌> --name pi-vision-01 --type host --group 树莓派机群 --allowed-root /home/zf/uavcontrol
BIN_SRC="./bin/hwm-agent-linux"
DOWNLINK_SRC="./bin/hwm-downlink-linux-amd64"
SERVER=""
TOKEN=""
NAME="$(hostname)"
TYPE="host"
GROUP="未分组"
LABELS=""
# 默认只允许业务配置子目录，避免把 Agent 自身 env/CA 所在目录开放给配置下发
ALLOWED_ROOTS="/etc/hwm/conf"
CA_CERT=""
INSECURE_HTTP="0"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin) BIN_SRC="$2"; shift 2 ;;
    --downlink-bin) DOWNLINK_SRC="$2"; shift 2 ;;
    --server) SERVER="$2"; shift 2 ;;
    --allow-insecure-http) INSECURE_HTTP="1"; shift ;;
    --token) TOKEN="$2"; shift 2 ;;
    --name) NAME="$2"; shift 2 ;;
    --type) TYPE="$2"; shift 2 ;;
    --group) GROUP="$2"; shift 2 ;;
    --labels) LABELS="$2"; shift 2 ;;
    --allowed-root) ALLOWED_ROOTS="$2"; shift 2 ;;
    --ca-cert) CA_CERT="$2"; shift 2 ;;
    *) echo "未知参数: $1"; exit 1 ;;
  esac
done
if [[ $EUID -ne 0 ]]; then echo "请使用 root 运行"; exit 1; fi
if [[ -z "$SERVER" || -z "$TOKEN" ]]; then echo "必须提供 --server 与 --token"; exit 1; fi
if [[ ! -f "$BIN_SRC" ]]; then echo "找不到二进制: $BIN_SRC"; exit 1; fi

install -d -m 0755 /opt/hwm/bin /etc/hwm /etc/hwm/conf /var/lib/hwm-agent /var/log/hwm
install -m 0755 "$BIN_SRC" /opt/hwm/bin/hwm-agent
if [[ -f "$DOWNLINK_SRC" ]]; then
  install -m 0755 "$DOWNLINK_SRC" /opt/hwm/bin/hwm-downlink
  ln -sf /opt/hwm/bin/hwm-downlink /usr/local/bin/hwm-downlink
else
  echo "未找到 hwm-downlink 二进制（$DOWNLINK_SRC），跳过；可在策略中填写自定义 start_command/stop_command。"
fi
cat >/etc/hwm/hwm-agent.env <<EOF
HWM_SERVER=$SERVER
HWM_AGENT_TOKEN=$TOKEN
HWM_AGENT_NAME=$NAME
HWM_AGENT_TYPE=$TYPE
HWM_AGENT_GROUP=$GROUP
HWM_AGENT_LABELS=$LABELS
HWM_AGENT_DATA_DIR=/var/lib/hwm-agent
HWM_ALLOWED_ROOTS=$ALLOWED_ROOTS
HWM_AGENT_ALLOW_INSECURE_HTTP=$INSECURE_HTTP
HWM_CA_CERT=$CA_CERT
HWM_AGENT_LOG=/var/log/hwm/hwm-agent.log
EOF
chmod 0600 /etc/hwm/hwm-agent.env
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
install -m 0644 "$SCRIPT_DIR/hwm-agent.service" /etc/systemd/system/hwm-agent.service
# 提示：service 的 ReadWritePaths 默认只含 /etc/hwm/conf /var/lib/hwm-agent /var/log/hwm；
# 若 --allowed-root 指向其他目录，需手动把该目录加入 /etc/systemd/system/hwm-agent.service
if [[ "$ALLOWED_ROOTS" != "/etc/hwm/conf" ]]; then
  echo "注意：ALLOWED_ROOTS=$ALLOWED_ROOTS 超出默认沙箱写路径（多个路径用冒号 : 分隔），请把该目录加入 hwm-agent.service 的 ReadWritePaths 后 daemon-reload"
fi
if [[ "$INSECURE_HTTP" == "1" ]]; then
  echo "注意：已开启 HWM_AGENT_ALLOW_INSECURE_HTTP=1（明文 HTTP 仅适用于封闭内网调试）"
fi
systemctl daemon-reload
systemctl enable --now hwm-agent
sleep 1
systemctl --no-pager --full status hwm-agent || true
echo "Agent 已安装。首次启动需在管理端「节点纳管」批准（除非令牌开启了自动批准）。"
