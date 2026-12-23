#!/usr/bin/env bash
set -euo pipefail
# 生成私有 CA 与服务端证书：./gen-certs.sh hwm.example.com "DNS:hwm.example.com,IP:127.0.0.1"
CN="${1:-hwm.example.com}"
SAN="${2:-DNS:hwm.example.com,IP:127.0.0.1}"
OUT="${3:-certs}"
# 私钥只允许属主读写（2026-12-23 审查）
umask 077
mkdir -p "$OUT"
cd "$OUT"
if [[ ! -f ca.key ]]; then
  openssl genrsa -out ca.key 4096
fi
if [[ ! -f ca.crt ]]; then
  cat >ca.cnf <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3_ca
prompt = no
[dn]
CN = HWM Internal CA
[v3_ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
EOF
  openssl req -x509 -new -nodes -key ca.key -sha256 -days 3650 -config ca.cnf -out ca.crt
fi
cat >server.cnf <<EOF
[req]
distinguished_name = dn
req_extensions = v3_req
prompt = no
[dn]
CN = $CN
[v3_req]
subjectAltName = $SAN
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
EOF
openssl genrsa -out server.key 2048
openssl req -new -key server.key -config server.cnf -out server.csr
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out server.crt -days 825 -sha256 -extensions v3_req -extfile server.cnf
rm -f server.csr
chmod 600 ca.key server.key
echo "已生成 $OUT/ca.crt server.crt server.key（私钥权限 600）"
