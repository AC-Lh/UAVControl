param(
    [string]$OutDir = "certs",
    [string]$CommonName = "hwm.example.com",
    [string[]]$San = @("DNS:hwm.example.com", "IP:127.0.0.1"),
    [string]$OpenSSL = "openssl.exe"
)
# 生成私有 CA 与服务端证书（用于服务端 TLS 或反向代理）
$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Push-Location $OutDir
try {
    if (-not (Test-Path "ca.key")) {
        & $OpenSSL genrsa -out ca.key 4096
        if ($LASTEXITCODE -ne 0) { throw "生成 CA 私钥失败" }
    }
    if (-not (Test-Path "ca.crt")) {
        @"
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
"@ | Set-Content -Path ca.cnf -Encoding ASCII
        & $OpenSSL req -x509 -new -nodes -key ca.key -sha256 -days 3650 -config ca.cnf -out ca.crt
        if ($LASTEXITCODE -ne 0) { throw "生成 CA 证书失败" }
    }
    $sanLine = ($San -join ",")
    @"
[req]
distinguished_name = dn
req_extensions = v3_req
prompt = no
[dn]
CN = $CommonName
[v3_req]
subjectAltName = $sanLine
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
"@ | Set-Content -Path server.cnf -Encoding ASCII
    & $OpenSSL genrsa -out server.key 2048
    if ($LASTEXITCODE -ne 0) { throw "生成服务端私钥失败" }
    & $OpenSSL req -new -key server.key -config server.cnf -out server.csr
    if ($LASTEXITCODE -ne 0) { throw "生成 CSR 失败" }
    & $OpenSSL x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out server.crt -days 825 -sha256 -extensions v3_req -extfile server.cnf
    if ($LASTEXITCODE -ne 0) { throw "签发服务端证书失败" }
    Remove-Item server.csr -ErrorAction SilentlyContinue
    # 私钥只允许当前用户与 Administrators 读取（2026-12-23 审查）
    foreach ($k in @("ca.key", "server.key")) {
        if (Test-Path $k) {
            icacls $k /inheritance:r /grant:r "$($env:USERNAME):(R,W)" "Administrators:(F)" | Out-Null
        }
    }
    Write-Host "已生成: $OutDir\ca.crt, server.crt, server.key（私钥已限制 ACL）"
    Write-Host "服务端 Agent 口（或 Nginx）配置 HWM_TLS_CERT=$OutDir\server.crt HWM_TLS_KEY=$OutDir\server.key"
    Write-Host "Agent 连接 HTTPS 时配置 HWM_CA_CERT=$OutDir\ca.crt；管理端仅在远程 HTTPS 管理口时需要 HWM_CA_CERT"
} finally {
    Pop-Location
}
