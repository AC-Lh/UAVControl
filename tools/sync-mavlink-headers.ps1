<#
.SYNOPSIS
    从仿真机同步 MAVLink v2 C 库到 PlanMap/src/link/mavlink/。

.DESCRIPTION
    头文件来自 ArduPilot 构建 SITL 时的产物，与飞控二进制严格同版本，
    无需联网、无需自行运行 mavgen。

    只需"裁剪闭包"而非整棵树（实测 344 文件 / 7.72 MB，完整树 428 / 9.19 MB）：
      - 顶层 7 个 .h（mavlink_types.h / mavlink_helpers.h / checksum.h / protocol.h 等）
      - ardupilotmega（我们使用的顶层方言）
      - ardupilotmega 级联引用的兄弟方言：common / uAvionix / csAirLink / cubepilot / icarous / loweheiser
      - common 又需要 minimal 与 standard
    依赖闭包是实测得出的；若日后 ArduPilot 升级后编译报缺文件，把缺失的方言名加进
    $dialects 即可，或改用 -Full 同步整棵树。

.EXAMPLE
    .\sync-mavlink-headers.ps1
    .\sync-mavlink-headers.ps1 -Full
#>
[CmdletBinding()]
param(
    [string]$Source = 'Z:\ardupilot\build\sitl\libraries\GCS_MAVLink\include\mavlink\v2.0',
    [string]$Target = (Join-Path (Split-Path -Parent $PSScriptRoot) 'PlanMap\src\link\mavlink'),
    [switch]$Full
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Source)) {
    throw "找不到头文件来源：$Source`n请确认仿真机在运行且 Z: 盘已映射（net use Z: \\192.168.150.101\myshare）。"
}

$dialects = @('minimal', 'standard', 'common', 'ardupilotmega',
              'uAvionix', 'csAirLink', 'cubepilot', 'icarous', 'loweheiser')

Write-Host "来源：$Source"
Write-Host "目标：$Target"

if (Test-Path -LiteralPath $Target) {
    Write-Host "清空旧的头文件目录…"
    Remove-Item -LiteralPath $Target -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $Target | Out-Null

# 顶层头文件
Copy-Item -Path (Join-Path $Source '*.h') -Destination $Target -Force

if ($Full) {
    Copy-Item -Path (Join-Path $Source '*') -Destination $Target -Recurse -Force
    Write-Host "已同步完整树（-Full）"
} else {
    foreach ($d in $dialects) {
        $src = Join-Path $Source $d
        if (-not (Test-Path -LiteralPath $src)) { throw "缺少方言目录：$src" }
        Copy-Item -LiteralPath $src -Destination $Target -Recurse -Force
    }
    Write-Host "已同步裁剪闭包：$($dialects -join ', ')"
}

$files = Get-ChildItem -LiteralPath $Target -Recurse -File
$mb = [Math]::Round(($files | Measure-Object -Property Length -Sum).Sum / 1MB, 2)
Write-Host "完成：$($files.Count) 个文件 / $mb MB"

# 关键文件校验
$need = Join-Path $Target 'ardupilotmega\mavlink.h'
if (-not (Test-Path -LiteralPath $need)) { throw "同步后缺少 $need" }
Write-Host "校验通过：ardupilotmega/mavlink.h 存在"
