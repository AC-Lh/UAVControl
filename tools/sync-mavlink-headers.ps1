<#
.SYNOPSIS
    从仿真机同步 MAVLink v2 C 库到 PlanMap/src/link/mavlink/。

.DESCRIPTION
    头文件来自 ArduPilot 构建 SITL 时的产物，与飞控二进制严格同版本，
    无需联网、无需自行运行 mavgen。

    只需"裁剪闭包"而非整棵树：
      - 顶层 7 个 .h（mavlink_types.h / mavlink_helpers.h / checksum.h / protocol.h 等）
      - ardupilotmega（我们使用的顶层方言）
      - $dialects 里的其余方言：ardupilotmega 级联引用的兄弟方言，
        以及它们自己再级联引用到的（如 common -> standard -> minimal）
    $dialects 是方言清单的唯一来源，README 不再复述，以免两处漂移。

    同步后会扫描目标树里的 "../<方言>/" include，若引用了没同步的方言目录，
    直接报错并列出名字，不再依赖人工核对。届时把方言名加进 $dialects，
    或改用 -Full 同步整棵树。

    $Target 会被递归清空后重填，因此只接受仓库内最后一级名为 mavlink 的目录；
    本目录下人工维护的文件（$preserve）不在清空范围内，会在同步结束时校验其存活。

.PARAMETER Source
    仿真机上的 v2.0 头文件目录。优先级：-Source 参数 > 环境变量 PLANMAP_MAVLINK_SOURCE >
    本机既有的 Z: 盘映射（开发期默认）。都没有时直接报错并说明怎么给，不再把某台机器的
    盘符写死在参数默认值里（B1：构建/工具脚本不得硬编码机器专属路径）。

.PARAMETER Target
    目标目录。最后一级必须恰好是 mavlink，且必须位于仓库根之内。

.PARAMETER Full
    同步整棵树，而不是裁剪闭包。

.EXAMPLE
    .\sync-mavlink-headers.ps1
    .\sync-mavlink-headers.ps1 -Full
    .\sync-mavlink-headers.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Source = '',
    [string]$Target = (Join-Path (Split-Path -Parent $PSScriptRoot) 'PlanMap\src\link\mavlink'),
    [switch]$Full
)

$ErrorActionPreference = 'Stop'

# 来源目录解析：参数 > 环境变量 > 本机开发期 Z: 映射 > 报错。
# 写死默认值会让"换台机器"直接撞上一句与本机无关的提示，见 .PARAMETER Source。
if (-not $Source) {
    if ($env:PLANMAP_MAVLINK_SOURCE) {
        $Source = $env:PLANMAP_MAVLINK_SOURCE
    } elseif (Test-Path -LiteralPath 'Z:\ardupilot\build\sitl\libraries\GCS_MAVLink\include\mavlink\v2.0') {
        $Source = 'Z:\ardupilot\build\sitl\libraries\GCS_MAVLink\include\mavlink\v2.0'
    } else {
        throw @"
没有找到 MAVLink 头文件来源目录。请用以下任一方式指定仿真机上的 v2.0 目录：
  · 参数：     -Source '\\<仿真机>\<共享>\...\mavlink\v2.0'
  · 环境变量： PLANMAP_MAVLINK_SOURCE=<同一目录>
该目录下应能直接看到 common\、ardupilotmega\ 等方言子目录（ArduPilot 构建 SITL 的产物）。
"@
    }
}

# 方言清单：唯一的权威来源
$dialects = @('minimal', 'standard', 'common', 'ardupilotmega',
              'uAvionix', 'csAirLink', 'cubepilot', 'icarous', 'loweheiser')

# 人工维护的文件：不是生成物，清空时必须排除，否则重新同步会静默删掉它们
$preserve = @('README.md', 'COPYING')

if (-not (Test-Path -LiteralPath $Source)) {
    throw "找不到头文件来源：$Source`n该路径应指向仿真机上 ArduPilot 构建产物 …\mavlink\v2.0（可用 -Source 或 PLANMAP_MAVLINK_SOURCE 指定）。"
}

# ---- 目标守卫：必须在任何删除之前通过 ----
# $Target 会被递归强制清空，所以两条都要满足，避免 -Target 指错就毁掉一整棵树。
$repoRoot   = Split-Path -Parent $PSScriptRoot
$targetFull = [System.IO.Path]::GetFullPath($Target).TrimEnd([char[]]@('\', '/'))
$repoFull   = [System.IO.Path]::GetFullPath($repoRoot).TrimEnd([char[]]@('\', '/'))

if ((Split-Path -Leaf $targetFull) -ne 'mavlink') {
    throw "拒绝同步：目标路径的最后一级必须恰好是 mavlink（该目录会被递归清空），实际是 '$targetFull'。"
}
if (-not $targetFull.StartsWith($repoFull + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "拒绝同步：目标路径必须位于仓库根 '$repoFull' 之内，实际是 '$targetFull'。"
}

# 方言源目录先全部确认存在，免得把目标清空后才发现来源缺料
foreach ($d in $dialects) {
    $src = Join-Path $Source $d
    if (-not (Test-Path -LiteralPath $src)) { throw "缺少方言目录：$src" }
}

Write-Host "来源：$Source"
Write-Host "目标：$targetFull"

if ($PSCmdlet.ShouldProcess($targetFull, '清空并重新同步 MAVLink 头文件')) {

    $keptBefore = @()
    if (Test-Path -LiteralPath $Target) {
        # 只对"同步前确实存在"的人工维护文件断言存活；首次同步没有它们可保留
        $keptBefore = @($preserve | Where-Object { Test-Path -LiteralPath (Join-Path $Target $_) -PathType Leaf })
        foreach ($p in $preserve) {
            if ($keptBefore -notcontains $p) {
                Write-Warning "目标里没有人工维护的文件 $p（此前可能已被删除）；本脚本不会创建它。"
            }
        }
        Write-Host "清空旧的头文件目录（保留 $($preserve -join ' / ')）…"
        foreach ($child in Get-ChildItem -LiteralPath $Target -Force) {
            if ($preserve -contains $child.Name -and -not $child.PSIsContainer) {
                Write-Host "  保留人工维护文件：$($child.Name)"
                continue
            }
            Remove-Item -LiteralPath $child.FullName -Recurse -Force
        }
    } else {
        Write-Host "目标不存在，按首次同步创建。"
    }
    New-Item -ItemType Directory -Force -Path $Target | Out-Null

    # 顶层头文件
    Copy-Item -Path (Join-Path $Source '*.h') -Destination $Target -Force

    if ($Full) {
        Copy-Item -Path (Join-Path $Source '*') -Destination $Target -Recurse -Force
        Write-Host "已同步完整树（-Full）"
    } else {
        foreach ($d in $dialects) {
            Copy-Item -LiteralPath (Join-Path $Source $d) -Destination $Target -Recurse -Force
        }
        Write-Host "已同步裁剪闭包：$($dialects -join ', ')"
    }

    $files = Get-ChildItem -LiteralPath $Target -Recurse -File
    $mb = [Math]::Round(($files | Measure-Object -Property Length -Sum).Sum / 1MB, 2)
    Write-Host "完成：$($files.Count) 个文件 / $mb MB"

    # 同步前存在的人工维护文件必须原样还在
    foreach ($p in $keptBefore) {
        $kept = Join-Path $Target $p
        if (-not (Test-Path -LiteralPath $kept)) { throw "同步后人工维护的文件丢失了：$kept" }
        Write-Host "校验通过：$p 仍在"
    }

    # 关键文件校验
    $need = Join-Path $Target 'ardupilotmega\mavlink.h'
    if (-not (Test-Path -LiteralPath $need)) { throw "同步后缺少 $need" }
    Write-Host "校验通过：ardupilotmega/mavlink.h 存在"

    # 闭包完整性校验：目标树里所有 "../<方言>/" 形式的 include 都必须有对应目录
    $have   = @(Get-ChildItem -LiteralPath $Target -Directory | Select-Object -ExpandProperty Name)
    $hFiles = @(Get-ChildItem -LiteralPath $Target -Recurse -File -Filter '*.h' | Select-Object -ExpandProperty FullName)
    $refs   = @()
    if ($hFiles.Count -gt 0) {
        $refs = @(Select-String -Path $hFiles -Pattern '#include\s+"\.\./([A-Za-z0-9_]+)/' -AllMatches |
                    ForEach-Object { $_.Matches } |
                    ForEach-Object { $_.Groups[1].Value } |
                    Sort-Object -Unique)
    }
    $missing = @($refs | Where-Object { $have -notcontains $_ })
    if ($missing.Count -gt 0) {
        throw "闭包不完整：目标树里有头文件引用了这些方言目录，但它们没被同步：$($missing -join ', ')`n请把缺失的方言名加进本脚本的 `$dialects 数组，或改用 -Full 同步整棵树。"
    }
    Write-Host "校验通过：依赖闭包完整（覆盖 $($refs.Count) 个被引用的方言目录）"
}
