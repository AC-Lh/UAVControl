<#
.SYNOPSIS
    树莓派热更入口（Windows 侧）：转调 WSL 里的 tools/pi-deploy.sh。

.DESCRIPTION
    只用于同步未提交改动。正式发布请走 Pi 侧 git pull（见 pi/README.md）。
    前提：Windows 能 ping 通 Pi，WSL 内已配好到 Pi 的 SSH 免密。

.EXAMPLE
    .\pi-deploy.ps1
    .\pi-deploy.ps1 -PiHost 192.168.1.20 -PiUser zf
    .\pi-deploy.ps1 -NoRestart
    .\pi-deploy.ps1 -InstallDefaults -InstallLogrotate
#>
[CmdletBinding()]
param(
    [string]$PiHost = '192.168.1.20',
    [string]$PiUser = 'zf',
    [switch]$NoRestart,
    [switch]$InstallDefaults,
    [switch]$InstallLogrotate
)

$ErrorActionPreference = 'Stop'

$extra = if ($NoRestart) { ' --no-restart' } else { '' }
if ($InstallDefaults) { $extra += ' --install-defaults' }
if ($InstallLogrotate) { $extra += ' --install-logrotate' }
$cmd = "cd /mnt/d/UAVControl && PI_HOST=$PiHost PI_USER=$PiUser bash tools/pi-deploy.sh$extra"

Write-Host "==> wsl: $cmd" -ForegroundColor Cyan
wsl -e bash -lc $cmd
exit $LASTEXITCODE
