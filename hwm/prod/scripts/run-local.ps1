param(
    [int]$Port = 18445,
    [string]$DatabaseUrl = "host=127.0.0.1 port=55432 user=postgres dbname=hwm sslmode=disable",
    [string]$QtDir = "D:\Qt6\6.8.3\mingw_64",
    [string]$TlsCert = "",
    [string]$TlsKey = "",
    [string]$CaCert = "",
    [switch]$Smoke,
    [switch]$NoConsole,
    [int]$ShotMs = 3000
)
# 本地联调启动器：Go 服务端 + Go 真实 Agent + Qt 6.8 管理端。
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$env:Path = "$QtDir\bin;" + $env:Path
# 让本机 Agent 执行的 shell 能找到 hwm-downlink 等工具
$env:Path = (Join-Path $Root "bin") + ";" + $env:Path
$LogDir = Join-Path $Root "logs"
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
if (-not (Test-Path (Join-Path $Root "bin\hwm-server.exe")) -or -not (Test-Path (Join-Path $Root "console\build\hwm-console.exe"))) {
    & (Join-Path $PSScriptRoot "build.ps1")
}
$server = $null
$agent = $null
try {
    $env:HWM_DATABASE_URL = $DatabaseUrl
    $env:HWM_HOST = "127.0.0.1"
    $env:HWM_PORT = "$Port"
    # 本地联调显式设定测试口令（生产版未设置时随机生成）
    $env:HWM_ADMIN_PASSWORD = "admin123"
    $env:HWM_OPERATOR_PASSWORD = "operator123"
    $env:HWM_VIEWER_PASSWORD = "viewer123"
    $serverArgs = @("--host", "127.0.0.1", "--port", "$Port", "--log-file", (Join-Path $LogDir "hwm-server.log"))
    $useTls = ($TlsCert -ne "" -and $TlsKey -ne "")
    if ($useTls) {
        $serverArgs += @("--tls-cert", $TlsCert, "--tls-key", $TlsKey)
    }
    $server = Start-Process -FilePath (Join-Path $Root "bin\hwm-server.exe") `
        -ArgumentList $serverArgs `
        -WorkingDirectory $Root -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $LogDir "hwm-server.out.log") `
        -RedirectStandardError (Join-Path $LogDir "hwm-server.err.log")
    $api = if ($useTls) { "https://127.0.0.1:$Port" } else { "http://127.0.0.1:$Port" }
    $skip = if ($useTls) { @{ SkipCertificateCheck = $true } } else { @{} }
    $ready = $false
    for ($i = 0; $i -lt 50; $i++) {
        try {
            $h = Invoke-RestMethod -Uri "$api/healthz" -TimeoutSec 1 @skip
            if ($h.status -eq "ok") { $ready = $true; break }
        } catch { Start-Sleep -Milliseconds 200 }
    }
    if (-not $ready) { throw "Go 服务端启动失败，查看 logs\hwm-server.err.log" }

    $login = Invoke-RestMethod -Method Post -Uri "$api/api/v1/auth/login" -ContentType "application/json" @skip `
        -Body (@{ username = "admin"; password = "admin123" } | ConvertTo-Json)
    $auth = @{ Authorization = "Bearer $($login.token)" }
    $hostName = $env:COMPUTERNAME
    if (-not $hostName) { $hostName = "hwm-local" }
    # 本地重复运行：先清理同名旧节点，模拟重新纳管
    $existing = Invoke-RestMethod -Uri "$api/api/v1/nodes" -Headers $auth @skip
    foreach ($n in $existing.nodes) {
        if ($n.name -eq $hostName) {
            Invoke-RestMethod -Method Delete -Uri "$api/api/v1/nodes/$($n.id)" -Headers $auth @skip | Out-Null
        }
    }
    $tok = Invoke-RestMethod -Method Post -Uri "$api/api/v1/enrollment-tokens" -Headers $auth -ContentType "application/json" @skip `
        -Body (@{ group = "本机"; node_type = "workstation"; ttl_minutes = 30; auto_approve = $true } | ConvertTo-Json)
    $allowed = Join-Path $Root "dev-files"
    $agentData = Join-Path $Root "dev-agent-data"
    $agentArgs = @("--server", $api, "--token", $tok.token, "--name", $hostName, "--type", "workstation",
                   "--group", "本机", "--labels", "os=Windows;role=local", "--allowed-root", $allowed,
                   "--data-dir", $agentData, "--interval", "2s", "--log-file", (Join-Path $LogDir "hwm-agent.log"),
                   "--no-tray")
    if ($CaCert -ne "") { $agentArgs += @("--ca-cert", $CaCert) }
    $agent = Start-Process -FilePath (Join-Path $Root "bin\hwm-agent.exe") -ArgumentList $agentArgs `
        -WorkingDirectory $Root -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $LogDir "hwm-agent.out.log") `
        -RedirectStandardError (Join-Path $LogDir "hwm-agent.err.log")
    Start-Sleep -Seconds 2
    Write-Host "Go 服务端：$api"
    Write-Host "本机 Go Agent：$hostName（允许配置根目录：$allowed）"

    if ($Smoke) {
        $env:HWM_API_BASE = $api
        $env:HWM_DEMO_API = $api
        if ($CaCert -ne "") { $env:HWM_CA_CERT = $CaCert }
        $env:HWM_DEMO_AUTOCLOSE_MS = "13000"
        $env:HWM_DEMO_SMOKE = "1"
        $env:HWM_DEMO_SHOT = (Join-Path $LogDir "qt6-console-smoke.png")
        $env:HWM_DEMO_SHOT_MS = "$ShotMs"
        $env:QT_QPA_PLATFORM = "windows"
        $env:QT_FORCE_STDERR_LOGGING = "1"
        $cp = Start-Process -FilePath (Join-Path $Root "console\build\hwm-console.exe") -PassThru -Wait `
            -RedirectStandardOutput (Join-Path $LogDir "qt6-console.out.log") `
            -RedirectStandardError (Join-Path $LogDir "qt6-console.err.log")
        if ($cp.ExitCode -ne 0) { throw "Qt6 管理端冒烟退出码 $($cp.ExitCode)" }
        Write-Host "qt6 console smoke ok"
    } elseif ($NoConsole) {
        Write-Host "按 Ctrl+C 停止服务"
        while ($true) { Start-Sleep -Seconds 1 }
    } else {
        $env:HWM_API_BASE = $api
        $env:HWM_DEMO_API = $api
        if ($CaCert -ne "") { $env:HWM_CA_CERT = $CaCert }
        $cp = Start-Process -FilePath (Join-Path $Root "console\build\hwm-console.exe") -PassThru -Wait
    }
} finally {
    foreach ($p in @($agent, $server)) {
        if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    }
}
