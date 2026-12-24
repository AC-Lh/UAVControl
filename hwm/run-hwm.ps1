param(
    [int]$Port = 18443,
    [switch]$NoConsole,
    [switch]$NoAgent,
    [switch]$Smoke
)
# HWM 可用版启动器：持久化数据库 + 本机真实 Agent + Qt 管理端。
# 首次启动会使用默认账号 admin/admin123（请尽快在后续版本中修改口令）。
$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
$QtBin = "D:\Qt\5.12.12\mingw73_64\bin"
$MingwBin = "D:\Qt\Tools\mingw730_64\bin"
$env:PATH = "$QtBin;$MingwBin;" + $env:PATH
$logDir = Join-Path $Root "logs"
$dataDir = Join-Path $Root "data"
New-Item -ItemType Directory -Force -Path $logDir, $dataDir | Out-Null
$server = $null
$agent = $null
try {
    if (-not $NoConsole) {
        & (Join-Path $Root "build-console.ps1")
    }
    $server = Start-Process -FilePath "python" `
        -ArgumentList @("server\hwm_server.py", "--host", "0.0.0.0", "--port", $Port, "--db", "data\hwm.db") `
        -WorkingDirectory $Root -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $logDir "hwm-server.log") `
        -RedirectStandardError (Join-Path $logDir "hwm-server.err.log")
    $api = "http://127.0.0.1:$Port"
    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        try {
            $h = Invoke-RestMethod -Uri "$api/healthz" -TimeoutSec 1
            if ($h.status -eq "ok") { $ready = $true; break }
        } catch { Start-Sleep -Milliseconds 250 }
    }
    if (-not $ready) { throw "服务端启动失败，查看 logs\hwm-server.err.log" }

    $login = Invoke-RestMethod -Method Post -Uri "$api/api/v1/auth/login" `
        -ContentType "application/json" `
        -Body (@{ username = "admin"; password = "admin123" } | ConvertTo-Json)
    $auth = @{ Authorization = "Bearer $($login.token)" }

    if (-not $NoAgent) {
        $hostName = $env:COMPUTERNAME
        if (-not $hostName) { $hostName = "hwm-local" }
        $tok = Invoke-RestMethod -Method Post -Uri "$api/api/v1/enrollment-tokens" `
            -Headers $auth -ContentType "application/json" `
            -Body (@{ group = "本机"; node_type = "workstation"; ttl_minutes = 30; auto_approve = $true } | ConvertTo-Json)
        $allowedRoot = Join-Path $Root "agent-files"
        $agentData = Join-Path $Root "agent-data"
        $agent = Start-Process -FilePath "python" `
            -ArgumentList @("agent\hwm_agent.py", "--server", $api, "--token", $tok.token,
                            "--name", $hostName, "--type", "workstation", "--group", "本机",
                            "--labels", "os=Windows;role=local", "--allowed-root", $allowedRoot,
                            "--data-dir", $agentData, "--interval", "2") `
            -WorkingDirectory $Root -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput (Join-Path $logDir "hwm-agent.log") `
            -RedirectStandardError (Join-Path $logDir "hwm-agent.err.log")
        Start-Sleep -Seconds 2
        Write-Host "本机 Agent 已启动：$hostName（允许配置根目录：$allowedRoot）"
    }
    Write-Host "HWM 服务端：$api"
    Write-Host "初始账号：admin/admin123（管理员）、operator/operator123（操作员）、viewer/viewer123（只读）"
    Write-Host "其他主机接入：python agent\\hwm_agent.py --server http://<本机IP>:$Port --token <在管理端生成的令牌> --name <节点名> --type host|workstation --allowed-root <允许目录>"

    if ($Smoke) {
        $env:HWM_DEMO_API = $api
        $env:HWM_DEMO_AUTOCLOSE_MS = "9000"
        $env:HWM_DEMO_SMOKE = "1"
        $env:HWM_DEMO_SHOT = (Join-Path $logDir "hwm-smoke.png")
        $env:HWM_DEMO_SHOT_MS = "3000"
        $env:QT_QPA_PLATFORM = "windows"
        $env:QT_FORCE_STDERR_LOGGING = "1"
        $cp = Start-Process -FilePath (Join-Path $Root "console\build\hwm-console.exe") `
            -PassThru -Wait -RedirectStandardOutput (Join-Path $logDir "hwm-console.out.log") `
            -RedirectStandardError (Join-Path $logDir "hwm-console.err.log")
        if ($cp.ExitCode -ne 0) { throw "管理端冒烟退出码 $($cp.ExitCode)" }
        Write-Host "hwm smoke ok"
    } elseif ($NoConsole) {
        Write-Host "按 Ctrl+C 停止服务"
        while ($true) { Start-Sleep -Seconds 1 }
    } else {
        $env:HWM_DEMO_API = $api
        $cp = Start-Process -FilePath (Join-Path $Root "console\build\hwm-console.exe") -PassThru -Wait
    }
} finally {
    foreach ($p in @($agent, $server)) {
        if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    }
}
