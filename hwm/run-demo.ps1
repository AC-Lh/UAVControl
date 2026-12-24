param(
    [int]$Port = 18443,
    [switch]$NoConsole,
    [switch]$Smoke,
    [int]$ShotMs = 3000
)
$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
$QtBin = "D:\Qt\5.12.12\mingw73_64\bin"
$MingwBin = "D:\Qt\Tools\mingw730_64\bin"
$env:PATH = "$QtBin;$MingwBin;" + $env:PATH
$logDir = Join-Path $Root "logs"
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$agents = @()
$server = $null
try {
    if (-not $Smoke) {
        & (Join-Path $Root "build-console.ps1")
    }
    $server = Start-Process -FilePath "python" `
        -ArgumentList @("server\hwm_server.py", "--port", $Port, "--db", "server\hwm-demo.db", "--reset", "--demo") `
        -WorkingDirectory $Root -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $logDir "server.log") `
        -RedirectStandardError (Join-Path $logDir "server.err.log")
    $api = "http://127.0.0.1:$Port"
    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        try {
            $h = Invoke-RestMethod -Uri "$api/healthz" -TimeoutSec 1
            if ($h.status -eq "ok") { $ready = $true; break }
        } catch { Start-Sleep -Milliseconds 250 }
    }
    if (-not $ready) { throw "Demo 服务端启动失败，查看 logs\server.err.log" }

    $login = Invoke-RestMethod -Method Post -Uri "$api/api/v1/auth/login" `
        -ContentType "application/json" `
        -Body (@{ username = "admin"; password = "admin123" } | ConvertTo-Json)
    $auth = @{ Authorization = "Bearer $($login.token)" }

    $specs = @(
        @{ Name = "ws-01"; Type = "workstation"; Group = "地面站"; Labels = "os=Windows11;site=lab-a;role=console"; Spike = $true },
        @{ Name = "pi-vision-01"; Type = "host"; Group = "树莓派机群"; Labels = "board=rpi4;role=vision"; Spike = $false },
        @{ Name = "pi-vision-02"; Type = "host"; Group = "树莓派机群"; Labels = "board=rpi5;role=relay"; Spike = $false }
    )
    foreach ($spec in $specs) {
        $tok = Invoke-RestMethod -Method Post -Uri "$api/api/v1/enrollment-tokens" `
            -Headers $auth -ContentType "application/json" `
            -Body (@{ group = $spec.Group; node_type = $spec.Type; ttl_minutes = 30; auto_approve = $true } | ConvertTo-Json)
        $aArgs = @("agent\demo_agent.py", "--server", $api, "--token", $tok.token, "--name", $spec.Name,
                   "--type", $spec.Type, "--group", $spec.Group, "--labels", $spec.Labels)
        if ($spec.Spike) { $aArgs += "--spike" }
        $p = Start-Process -FilePath "python" -ArgumentList $aArgs `
            -WorkingDirectory $Root -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput (Join-Path $logDir ("agent-" + $spec.Name + ".log")) `
            -RedirectStandardError (Join-Path $logDir ("agent-" + $spec.Name + ".err.log"))
        $agents += $p
    }
    Start-Sleep -Seconds 2

    if ($Smoke) {
        $env:HWM_DEMO_API = $api
        $env:HWM_DEMO_AUTOCLOSE_MS = "13000"
        $env:HWM_DEMO_SMOKE = "1"
        $env:HWM_DEMO_SHOT = (Join-Path $logDir "console-smoke.png")
        $env:HWM_DEMO_SHOT_MS = "$ShotMs"
        $env:QT_QPA_PLATFORM = "windows"
        $env:QT_FORCE_STDERR_LOGGING = "1"
        & (Join-Path $Root "build-console.ps1")
        $consoleOut = Join-Path $logDir "console.out.log"
        $consoleErr = Join-Path $logDir "console.err.log"
        $cp = Start-Process -FilePath (Join-Path $Root "console\build\hwm-console.exe") `
            -PassThru -Wait -RedirectStandardOutput $consoleOut -RedirectStandardError $consoleErr
        if ($cp.ExitCode -ne 0) {
            Get-Content $consoleErr -ErrorAction SilentlyContinue | Write-Host
            throw "管理端冒烟退出码 $($cp.ExitCode)"
        }
        Write-Host "console smoke ok"
    } elseif ($NoConsole) {
        Write-Host "Demo 服务端运行中：$api （Ctrl+C 停止）"
        while ($true) { Start-Sleep -Seconds 1 }
    } else {
        $env:HWM_DEMO_API = $api
        $cp = Start-Process -FilePath (Join-Path $Root "console\build\hwm-console.exe") -PassThru -Wait
    }
} finally {
    foreach ($p in $agents) {
        if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    }
    if ($server -and -not $server.HasExited) {
        Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
    }
}
