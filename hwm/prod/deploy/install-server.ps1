param(
    [string]$InstallDir = "C:\HWM",
    [string]$DatabaseFile = "",
    [string]$AgentHost = "127.0.0.1",
    [int]$AgentPort = 18443,
    [string]$MgmtHost = "127.0.0.1",
    [int]$MgmtPort = 18444,
    [string]$TlsCert = "",
    [string]$TlsKey = "",
    [switch]$AllowPlaintext,
    [string]$BinSource = ""
)
# 安装 HWM 服务端（Windows，内嵌 SQLite + 双端口）：复制二进制、写入环境文件、注册开机计划任务。
# 默认管理口 127.0.0.1:18444（本机免登录，不开防火墙），Agent 口 127.0.0.1:18443。
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
if (-not $DatabaseFile) { $DatabaseFile = Join-Path $InstallDir "data\hwm.db" }
if (-not $BinSource) { $BinSource = Join-Path $Root "bin\hwm-server.exe" }
if (-not (Test-Path $BinSource)) { throw "找不到二进制: $BinSource" }
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw "请以管理员身份运行" }

function Test-Loopback([string]$h) {
    return ($h -eq "localhost" -or $h -eq "::1" -or $h.StartsWith("127."))
}
function New-RandomHex([int]$bytesLen) {
    $bytes = New-Object byte[] $bytesLen
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    return (-join ($bytes | ForEach-Object { $_.ToString("x2") }))
}

if (($TlsCert -eq "") -ne ($TlsKey -eq "")) { throw "-TlsCert 与 -TlsKey 必须同时指定" }
$plainFlag = if ($AllowPlaintext) { "1" } else { "0" }
if (-not $AllowPlaintext -and $TlsCert -eq "") {
    if (-not (Test-Loopback $AgentHost)) { throw "Agent 口监听非回环地址 $AgentHost 需要 TLS，或内网调试显式加 -AllowPlaintext" }
    if (-not (Test-Loopback $MgmtHost)) { throw "管理口监听非回环地址 $MgmtHost 禁止明文 HTTP（需要 TLS）" }
}

New-Item -ItemType Directory -Force -Path "$InstallDir\bin", "$InstallDir\data", "$InstallDir\logs", "$InstallDir\etc" | Out-Null
Copy-Item $BinSource "$InstallDir\bin\hwm-server.exe" -Force
$envFile = "$InstallDir\etc\hwm-server.env"
if (-not (Test-Path $envFile)) {
    $mgmtToken = ""
    if (-not (Test-Loopback $MgmtHost)) { $mgmtToken = New-RandomHex 24 }
    $hmacKey = New-RandomHex 32
    @"
# Agent 接口（只提供 /api/v1/agent/*，校验节点令牌）
HWM_HOST=$AgentHost
HWM_PORT=$AgentPort
# 管理接口（只提供管理 API，非回环必须设 HWM_MGMT_TOKEN）
HWM_MGMT_HOST=$MgmtHost
HWM_MGMT_PORT=$MgmtPort
HWM_MGMT_TOKEN=$mgmtToken
# SQLite 单文件路径（不是 PostgreSQL DSN）
HWM_DATABASE_URL=$DatabaseFile
HWM_TLS_CERT=$TlsCert
HWM_TLS_KEY=$TlsKey
HWM_ALLOW_PLAINTEXT=$plainFlag
HWM_AUDIT_HMAC_KEY=$hmacKey
HWM_TRUSTED_PROXIES=
HWM_LOG_FILE=$InstallDir\logs\hwm-server.log
HWM_LOG_LEVEL=INFO
"@ | Set-Content -Path $envFile -Encoding UTF8
    Write-Host "已生成环境文件：$envFile（含随机审计 HMAC 密钥，请勿删除）"
    if ($mgmtToken) { Write-Host "非回环管理口共享令牌：$mgmtToken" }
} else {
    Write-Host "保留已有 $envFile（如需修改请编辑后重启计划任务）"
}
# 限制环境文件 ACL（内含令牌与审计密钥）
icacls $envFile /inheritance:r /grant:r "SYSTEM:(R)" "Administrators:(F)" | Out-Null

$action = New-ScheduledTaskAction -Execute "$InstallDir\bin\hwm-server.exe" -Argument "--env-file `"$envFile`"" -WorkingDirectory "$InstallDir\data"
$trigger = New-ScheduledTaskTrigger -AtStartup
$taskPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
Register-ScheduledTask -TaskName "HWM Server" -Action $action -Trigger $trigger -Principal $taskPrincipal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName "HWM Server"

# 只有 Agent 口监听非回环地址时才放行防火墙；管理口默认不开放
if (-not (Test-Loopback $AgentHost)) {
    New-NetFirewallRule -DisplayName "HWM Server Agent API $AgentPort" -Direction Inbound -Protocol TCP -LocalPort $AgentPort -Profile Domain,Private -Action Allow -ErrorAction SilentlyContinue | Out-Null
}
Write-Host "HWM 服务端已注册为开机计划任务 'HWM Server'。管理口 $MgmtHost`:$MgmtPort，Agent 口 $AgentHost`:$AgentPort。"
