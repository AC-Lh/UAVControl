param(
    [int]$Port = 18443,
    [int]$MgmtPort = 18444,
    [string]$DatabaseUrl = "hwm.db",
    [string]$QtDir = "D:\Qt6\6.8.3\mingw_64",
    [string]$TlsCert = "",
    [string]$TlsKey = "",
    [string]$CaCert = "",
    [switch]$Smoke,
    [switch]$NoConsole,
    [switch]$Web,
    [int]$ShotMs = 3000
)
# 本地联调启动器：Go 服务端（内嵌 console-web Web 管理端）+ Go 真实 Agent + 管理端。
# 默认启动 Qt 6.8 桌面管理端（console，方案 A）；-Web 改用默认浏览器打开内嵌 Web 管理端（console-web，方案 B）。
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$env:Path = "$QtDir\bin;" + $env:Path
# 让本机 Agent 执行的 shell 能找到 hwm-downlink 等工具
$env:Path = (Join-Path $Root "bin") + ";" + $env:Path
$LogDir = Join-Path $Root "logs"
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$needQtConsole = $Smoke -or (-not $Web -and -not $NoConsole)
if (-not (Test-Path (Join-Path $Root "bin\hwm-server.exe")) -or ($needQtConsole -and -not (Test-Path (Join-Path $Root "console\build\hwm-console.exe")))) {
    & (Join-Path $PSScriptRoot "build.ps1")
}
$server = $null
$agent = $null
try {
    $env:HWM_DATABASE_URL = $DatabaseUrl
    $env:HWM_HOST = "127.0.0.1"
    $env:HWM_PORT = "$Port"
    $env:HWM_MGMT_HOST = "127.0.0.1"
    $env:HWM_MGMT_PORT = "$MgmtPort"
    $serverArgs = @("--host", "127.0.0.1", "--port", "$Port", "--mgmt-host", "127.0.0.1", "--mgmt-port", "$MgmtPort", "--log-file", (Join-Path $LogDir "hwm-server.log"))
    $useTls = ($TlsCert -ne "" -and $TlsKey -ne "")
    if ($useTls) {
        $serverArgs += @("--tls-cert", $TlsCert, "--tls-key", $TlsKey)
    }
    $server = Start-Process -FilePath (Join-Path $Root "bin\hwm-server.exe") `
        -ArgumentList $serverArgs `
        -WorkingDirectory $Root -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $LogDir "hwm-server.out.log") `
        -RedirectStandardError (Join-Path $LogDir "hwm-server.err.log")
    # 本机回环管理口始终为明文 HTTP 免登录；Agent 口按配置使用 HTTP/HTTPS
    $mgmtApi = "http://127.0.0.1:$MgmtPort"
    $agentApi = if ($useTls) { "https://127.0.0.1:$Port" } else { "http://127.0.0.1:$Port" }
    $skip = if ($useTls) { @{ SkipCertificateCheck = $true } } else { @{} }
    $ready = $false
    for ($i = 0; $i -lt 50; $i++) {
        try {
            $h = Invoke-RestMethod -Uri "$mgmtApi/healthz" -TimeoutSec 1
            if ($h.status -eq "ok") { $ready = $true; break }
        } catch { Start-Sleep -Milliseconds 200 }
    }
    if (-not $ready) { throw "Go 服务端启动失败，查看 logs\hwm-server.err.log" }

    # 本地信任模式：管理接口无需登录
    $auth = @{}
    $hostName = $env:COMPUTERNAME
    if (-not $hostName) { $hostName = "hwm-local" }
    # 本地重复运行：先清理同名旧节点，模拟重新纳管
    $existing = Invoke-RestMethod -Uri "$mgmtApi/api/v1/nodes" -Headers $auth
    foreach ($n in $existing.nodes) {
        if ($n.name -eq $hostName) {
            Invoke-RestMethod -Method Delete -Uri "$mgmtApi/api/v1/nodes/$($n.id)" -Headers $auth | Out-Null
        }
    }
    $tok = Invoke-RestMethod -Method Post -Uri "$mgmtApi/api/v1/enrollment-tokens" -Headers $auth -ContentType "application/json" `
        -Body (@{ group = "本机"; node_type = "workstation"; ttl_minutes = 30; auto_approve = $true } | ConvertTo-Json)
    $allowed = Join-Path $Root "dev-files"
    $agentData = Join-Path $Root "dev-agent-data"
    $agentArgs = @("--server", $agentApi, "--token", $tok.token, "--name", $hostName, "--type", "workstation",
                   "--group", "本机", "--labels", "os=Windows;role=local", "--allowed-root", $allowed,
                   "--data-dir", $agentData, "--interval", "2s", "--log-file", (Join-Path $LogDir "hwm-agent.log"),
                   "--no-tray")
    if ($CaCert -ne "") { $agentArgs += @("--ca-cert", $CaCert) }
    $agent = Start-Process -FilePath (Join-Path $Root "bin\hwm-agent.exe") -ArgumentList $agentArgs `
        -WorkingDirectory $Root -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $LogDir "hwm-agent.out.log") `
        -RedirectStandardError (Join-Path $LogDir "hwm-agent.err.log")
    Start-Sleep -Seconds 2
    Write-Host "管理接口（仅本机）：$mgmtApi"
    Write-Host "Web 管理端（内嵌 console-web）：$mgmtApi/"
    Write-Host "Agent 接口：$agentApi"
    Write-Host "本机 Go Agent：$hostName（允许配置根目录：$allowed）"

    if ($Smoke) {
        $env:HWM_API_BASE = $mgmtApi
        $env:HWM_DEMO_API = $mgmtApi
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
    } elseif ($Web) {
        Start-Process $mgmtApi
        Write-Host "已用默认浏览器打开 Web 管理端；按 Ctrl+C 停止服务"
        while ($true) { Start-Sleep -Seconds 1 }
    } else {
        $env:HWM_API_BASE = $mgmtApi
        $env:HWM_DEMO_API = $mgmtApi
        if ($CaCert -ne "") { $env:HWM_CA_CERT = $CaCert }
        $cp = Start-Process -FilePath (Join-Path $Root "console\build\hwm-console.exe") -PassThru -Wait
    }
} finally {
    foreach ($p in @($agent, $server)) {
        if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    }
}
