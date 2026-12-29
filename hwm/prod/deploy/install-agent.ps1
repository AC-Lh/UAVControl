param(
    [Parameter(Mandatory = $true)][string]$Server,
    [Parameter(Mandatory = $true)][string]$Token,
    [string]$Name = $env:COMPUTERNAME,
    [ValidateSet("host", "workstation")][string]$Type = "workstation",
    [string]$Group = "未分组",
    [string]$Labels = "",
    [string]$AllowedRoots = "",
    [string]$CaCert = "",
    [string]$InstallDir = "",
    [string]$BinSource = "",
    [string]$DownlinkSource = "",
    [switch]$Background,
    [switch]$AllowInsecureHttp
)
# 安装 HWM Windows 节点 Agent。-Server 指向服务端【Agent 口】（默认 18443；Nginx TLS 终止时为 https://域名），不是管理口 18444。
# 默认：安装为当前用户的系统托盘程序（开机自启、普通权限；挂载程序启停与电源控制需右键托盘图标“以管理员身份重启”手动 UAC 授权）。
# -AllowedRoots 指定挂载 .exe 程序与配置文件允许的根目录，多个目录用分号 ";" 分隔（如 "C:\HWM\apps;C:\UAV\bin"）。
# 可选：-Background 安装为 SYSTEM 后台计划任务（无托盘，需要管理员）。
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
if (-not $InstallDir) { $InstallDir = Join-Path $env:LOCALAPPDATA "HWM Agent" }
if (-not $AllowedRoots) { $AllowedRoots = Join-Path $InstallDir "files" }
if (-not $BinSource) { $BinSource = Join-Path $Root "bin\hwm-agent.exe" }
if (-not $DownlinkSource) { $DownlinkSource = Join-Path $Root "bin\hwm-downlink.exe" }
if (-not (Test-Path $BinSource)) { throw "找不到二进制: $BinSource" }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# 清理旧版 SYSTEM 计划任务，避免与托盘实例重复运行
$oldTask = Get-ScheduledTask -TaskName "HWM Agent" -ErrorAction SilentlyContinue
if ($oldTask) {
    if (-not $isAdmin) { throw "检测到旧版 HWM Agent 计划任务，请以管理员身份运行本脚本完成升级迁移" }
    Stop-ScheduledTask -TaskName "HWM Agent" -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName "HWM Agent" -Confirm:$false
}
Get-Process hwm-agent -ErrorAction SilentlyContinue | ForEach-Object {
    try { Stop-Process -Id $_.Id -Force -ErrorAction Stop } catch {}
}

if ($Background -and -not $isAdmin) { throw "-Background 模式需要管理员权限" }
if ($InstallDir -like "C:\Program Files*" -and -not $isAdmin) { throw "安装到 Program Files 需要管理员权限" }

New-Item -ItemType Directory -Force -Path "$InstallDir\bin", "$InstallDir\data", "$InstallDir\logs", "$InstallDir\etc", $AllowedRoots | Out-Null
Copy-Item $BinSource "$InstallDir\bin\hwm-agent.exe" -Force
$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
if ($userPath -notlike "*$InstallDir\bin*") {
    $newPath = if ($userPath) { "$userPath;$InstallDir\bin" } else { "$InstallDir\bin" }
    [Environment]::SetEnvironmentVariable("Path", $newPath, "User")
}
$env:Path = "$InstallDir\bin;" + $env:Path
if (Test-Path $DownlinkSource) {
    Copy-Item $DownlinkSource "$InstallDir\bin\hwm-downlink.exe" -Force
} else {
    Write-Host "未找到 hwm-downlink.exe（$DownlinkSource），跳过；可在策略中填写自定义 start_command/stop_command。"
}

$insecureFlag = if ($AllowInsecureHttp) { "1" } else { "0" }
$envFile = "$InstallDir\etc\hwm-agent.env"
@"
HWM_SERVER=$Server
HWM_AGENT_TOKEN=$Token
HWM_AGENT_NAME=$Name
HWM_AGENT_TYPE=$Type
HWM_AGENT_GROUP=$Group
HWM_AGENT_LABELS=$Labels
HWM_AGENT_DATA_DIR=$InstallDir\data
HWM_ALLOWED_ROOTS=$AllowedRoots
HWM_AGENT_ALLOW_INSECURE_HTTP=$insecureFlag
HWM_CA_CERT=$CaCert
HWM_AGENT_LOG=$InstallDir\logs\hwm-agent.log
HWM_LOG_LEVEL=INFO
"@ | Set-Content -Path $envFile -Encoding UTF8
icacls $envFile /inheritance:r /grant:r "$($env:USERNAME):(F)" "*S-1-5-32-544:(F)" "*S-1-5-18:(F)" | Out-Null

$startup = [Environment]::GetFolderPath("Startup")
$shortcutPath = Join-Path $startup "HWM Agent.lnk"

if ($Background) {
    if (Test-Path $shortcutPath) { Remove-Item $shortcutPath -Force }
    $action = New-ScheduledTaskAction -Execute "$InstallDir\bin\hwm-agent.exe" -Argument "--env-file `"$envFile`" --no-tray" -WorkingDirectory $InstallDir
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $taskPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName "HWM Agent" -Action $action -Trigger $trigger -Principal $taskPrincipal -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskName "HWM Agent"
    Write-Host "Agent 已注册为后台计划任务 'HWM Agent'（SYSTEM，无托盘）。"
} else {
    $ws = New-Object -ComObject WScript.Shell
    $sc = $ws.CreateShortcut($shortcutPath)
    $sc.TargetPath = "$InstallDir\bin\hwm-agent.exe"
    $sc.Arguments = "--env-file `"$envFile`""
    $sc.WorkingDirectory = $InstallDir
    $sc.Description = "HWM Agent（系统托盘）"
    $sc.Save()
    Start-Process -FilePath "$InstallDir\bin\hwm-agent.exe" -ArgumentList "--env-file", "`"$envFile`"" -WorkingDirectory $InstallDir
    Write-Host "Agent 已安装为系统托盘程序，并加入当前用户启动项：$shortcutPath"
    Write-Host "默认以普通用户权限运行；需要启停服务/结束受保护进程时，右键托盘图标选择“以管理员身份重启（授权服务控制）”，在 UAC 弹窗中手动授权。"
}
Write-Host "日志：$InstallDir\logs\hwm-agent.log"
Write-Host "首次上线需在管理端「节点纳管」批准（除非令牌开启了自动批准）。"
