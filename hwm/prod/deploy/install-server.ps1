param(
    [string]$InstallDir = "C:\HWM",
    [string]$DatabaseUrl = "postgres://hwm:CHANGE_ME@127.0.0.1:5432/hwm?sslmode=require",
    [string]$BinSource = ""
)
# 安装 HWM 服务端（Windows）：复制二进制、写入环境文件、注册开机计划任务。
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
if (-not $BinSource) { $BinSource = Join-Path $Root "bin\hwm-server.exe" }
if (-not (Test-Path $BinSource)) { throw "找不到二进制: $BinSource" }
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw "请以管理员身份运行" }
New-Item -ItemType Directory -Force -Path "$InstallDir\bin", "$InstallDir\data", "$InstallDir\logs", "$InstallDir\etc" | Out-Null
Copy-Item $BinSource "$InstallDir\bin\hwm-server.exe" -Force
$envFile = "$InstallDir\etc\hwm-server.env"
if (-not (Test-Path $envFile)) {
    # 2026-12-23 审查：不再落盘固定默认口令，改为安装时随机生成
    function New-RandPassword { -join ((48..57) + (97..102) | Get-Random -Count 16 | ForEach-Object { [char]$_ }) }
    $adminPw = New-RandPassword
    $operatorPw = New-RandPassword
    $viewerPw = New-RandPassword
    @"
HWM_HOST=127.0.0.1
HWM_PORT=18443
HWM_DATABASE_URL=$DatabaseUrl
HWM_ADMIN_PASSWORD=$adminPw
HWM_OPERATOR_PASSWORD=$operatorPw
HWM_VIEWER_PASSWORD=$viewerPw
HWM_TLS_CERT=
HWM_TLS_KEY=
HWM_ALLOW_PLAINTEXT=0
HWM_LOG_FILE=$InstallDir\logs\hwm-server.log
HWM_LOG_LEVEL=INFO
"@ | Set-Content -Path $envFile -Encoding UTF8
    Write-Host "已生成环境文件：$envFile（初始账号口令为随机值；请修改数据库口令并配置 TLS）"
    Write-Host "  账号 admin / 口令 $adminPw（请登录后立即修改）"
}
# 限制环境文件 ACL
icacls $envFile /inheritance:r /grant:r "SYSTEM:(R)" "Administrators:(F)" | Out-Null
$action = New-ScheduledTaskAction -Execute "$InstallDir\bin\hwm-server.exe" -Argument "--env-file `"$envFile`"" -WorkingDirectory $InstallDir
$trigger = New-ScheduledTaskTrigger -AtStartup
$taskPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
Register-ScheduledTask -TaskName "HWM Server" -Action $action -Trigger $trigger -Principal $taskPrincipal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName "HWM Server"
New-NetFirewallRule -DisplayName "HWM Server 18443" -Direction Inbound -Protocol TCP -LocalPort 18443 -Profile Domain,Private -Action Allow -ErrorAction SilentlyContinue | Out-Null
Write-Host "HWM 服务端已注册为开机计划任务 'HWM Server'，监听 18443。"
