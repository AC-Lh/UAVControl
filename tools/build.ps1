<#
.SYNOPSIS
    构建 PlanMap（qmake + mingw32-make）。

.DESCRIPTION
    先把 MinGW 与 Qt 的 bin 放进 PATH。这一步不是可选项：
    MinGW 的 cc1plus.exe 依赖同目录下的运行库 DLL，缺了它 g++ 会以
    "退出码 1 + 零输出" 的方式静默失败，看起来像代码有错，实际是环境问题。

.EXAMPLE
    .\build.ps1                # release 构建
    .\build.ps1 -Clean         # 先清干净再构建
    .\build.ps1 -Config debug
#>
[CmdletBinding()]
param(
    [ValidateSet('release', 'debug')][string]$Config = 'release',
    [switch]$Clean,
    [int]$Jobs = 0
)

$ErrorActionPreference = 'Stop'

$QtBin    = 'D:\Qt\5.12.12\mingw73_64\bin'
$MingwBin = 'D:\Qt\Tools\mingw730_64\bin'
foreach ($p in @($MingwBin, $QtBin)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少工具链目录：$p" }
}
$env:PATH = "$MingwBin;$QtBin;$env:PATH"

$root    = Split-Path -Parent $PSScriptRoot
$projDir = Join-Path $root 'PlanMap'
$build   = Join-Path $root 'build-release'

if ($Clean -and (Test-Path -LiteralPath $build)) {
    Write-Host "清理 $build"
    Remove-Item -LiteralPath $build -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $build | Out-Null

if ($Jobs -le 0) { $Jobs = [Environment]::ProcessorCount }

Push-Location $build
try {
    Write-Host "[1/2] qmake（$Config）"
    & qmake.exe (Join-Path $projDir 'PlanMap.pro') "CONFIG+=$Config"
    if ($LASTEXITCODE -ne 0) { throw "qmake 失败（退出码 $LASTEXITCODE）" }

    Write-Host "[2/2] mingw32-make -j$Jobs"
    & mingw32-make.exe "-j$Jobs"
    if ($LASTEXITCODE -ne 0) { throw "构建失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

# 产物目录随配置变化：CONFIG+=debug 时 qmake 把 OBJECTS_DIR 与 DESTDIR 设为 debug\
$sub = if ($Config -eq 'debug') { 'debug' } else { 'release' }
$exe = Join-Path $build "$sub\PlanMap.exe"
if (-not (Test-Path -LiteralPath $exe)) { throw "构建结束但没有产物：$exe" }
Write-Host ""
Write-Host "构建成功：$exe"
