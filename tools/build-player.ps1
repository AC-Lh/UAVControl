<#
.SYNOPSIS
    构建 PlanMapPlayer（独立飞行复盘播放器，qmake + mingw32-make）。
.DESCRIPTION
    与 build.ps1 同一套工具链；产物独立放在 build-player\release\。
    运行前需有 Qt 运行时（可与 PlanMap 共用 windeployqt 部署目录）。
.EXAMPLE
    .\build-player.ps1
    .\build-player.ps1 -Clean
#>
[CmdletBinding()]
param(
    [ValidateSet('release', 'debug')][string]$Config = 'release',
    [switch]$Clean,
    [switch]$NoDeploy,
    [int]$Jobs = 0
)

$ErrorActionPreference = 'Stop'

$QtBin = $env:PLANMAP_QT_BIN
if (-not $QtBin) { $QtBin = 'D:\Qt\5.12.12\mingw73_64\bin' }
$MingwBin = $env:PLANMAP_MINGW_BIN
if (-not $MingwBin) { $MingwBin = 'D:\Qt\Tools\mingw730_64\bin' }
foreach ($p in @($MingwBin, $QtBin)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少工具链目录：$p" }
}
$env:PATH = "$MingwBin;$QtBin;$env:PATH"

$root    = Split-Path -Parent $PSScriptRoot
$projDir = Join-Path $root 'PlanMapPlayer'
$build   = Join-Path $root 'build-player'
$sub     = if ($Config -eq 'debug') { 'debug' } else { 'release' }

if ($Clean -and (Test-Path -LiteralPath $build)) {
    $patterns = @('*.o', 'moc_*.cpp', 'moc_*.o', 'qrc_*.cpp', 'qrc_*.o', '*_res.o',
                  '*.exe', 'Makefile', 'Makefile.Debug', 'Makefile.Release', '.qmake.stash')
    $removed = 0
    foreach ($pat in $patterns) {
        Get-ChildItem -LiteralPath $build -Recurse -Force -File -Filter $pat -ErrorAction SilentlyContinue |
            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue; $removed++ }
    }
    Write-Host "-Clean：删除 $removed 个构建产物"
}

New-Item -ItemType Directory -Force -Path $build | Out-Null
if ($Jobs -le 0) { $Jobs = [Environment]::ProcessorCount }

Push-Location $build
try {
    Write-Host "[1/2] qmake（$Config）"
    & qmake.exe (Join-Path $projDir 'PlanMapPlayer.pro') "CONFIG+=$Config"
    if ($LASTEXITCODE -ne 0) { throw "qmake 失败（退出码 $LASTEXITCODE）" }

    Write-Host "[2/2] mingw32-make -j$Jobs"
    & mingw32-make.exe "-j$Jobs"
    if ($LASTEXITCODE -ne 0) { throw "构建失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

$exe = Join-Path $build "$sub\PlanMapPlayer.exe"
if (-not (Test-Path -LiteralPath $exe)) { throw "构建结束但没有产物：$exe" }
Write-Host ""
Write-Host "构建成功：$exe"

# ---- 运行时部署（缺了会"双击无反应"）----
# 只拷 exe 不够：Qt Quick 控件库、QML 模块目录、平台插件、FFmpeg DLL
# 任意一项缺失，windows 子系统程序会静默闪退，看不到任何错误。
function Deploy-PlayerRuntime {
    param([string]$Exe, [string]$OutDir, [string]$QtBinDir, [string]$QmlSrc, [string]$FfmpegBin)

    Write-Host "部署 Qt 运行时与 QML 模块..."
    & windeployqt.exe --release --qmldir $QmlSrc $Exe 2>&1 | Out-Null

    # windeployqt 在部分环境下不会带 QML 模块目录，这里按需补齐
    $qtQml = Join-Path (Split-Path -Parent $QtBinDir) 'qml'
    foreach ($m in @('QtQuick', 'QtQuick.2', 'QtQml', 'QtQmlModels',
                     'QtGraphicalEffects', 'QtPositioning', 'Qt')) {
        $s = Join-Path $qtQml $m
        $d = Join-Path $OutDir $m
        if ((Test-Path -LiteralPath $s) -and -not (Test-Path -LiteralPath $d)) {
            robocopy $s $d /E /NFL /NDL /NJH /NJS /NP | Out-Null
        }
    }
    # 控件库 DLL（QML 插件依赖，windeployqt 有时漏拷）
    foreach ($dll in @('Qt5QuickControls2.dll', 'Qt5QuickTemplates2.dll',
                       'Qt5QuickShapes.dll', 'Qt5Positioning.dll',
                       'Qt5PositioningQuick.dll')) {
        $s = Join-Path $QtBinDir $dll
        if ((Test-Path -LiteralPath $s) -and -not (Test-Path -LiteralPath (Join-Path $OutDir $dll))) {
            Copy-Item $s $OutDir -Force
        }
    }
    # FFmpeg 解码 DLL
    if (Test-Path -LiteralPath $FfmpegBin) {
        Copy-Item (Join-Path $FfmpegBin '*.dll') $OutDir -Force -ErrorAction SilentlyContinue
    }

    $checks = @{
        'platforms/qwindows.dll'   = Join-Path $OutDir 'platforms\qwindows.dll'
        'QtQuick/Controls.2'       = Join-Path $OutDir 'QtQuick\Controls.2'
        'Qt5QuickControls2.dll'    = Join-Path $OutDir 'Qt5QuickControls2.dll'
        'Qt5QuickTemplates2.dll'   = Join-Path $OutDir 'Qt5QuickTemplates2.dll'
    }
    foreach ($k in $checks.Keys) {
        $ok = Test-Path -LiteralPath $checks[$k]
        Write-Host ("  {0,-26} {1}" -f $k, $(if ($ok) { 'OK' } else { '缺失' }))
    }
}

if (-not $NoDeploy) {
    Deploy-PlayerRuntime -Exe $exe `
        -OutDir (Join-Path $build $sub) `
        -QtBinDir $QtBin `
        -QmlSrc (Join-Path $projDir 'qml') `
        -FfmpegBin (Join-Path $root 'PlanMap\third_party\ffmpeg\bin')
    Write-Host ""
    Write-Host "部署完成，可直接双击：$exe"
} else {
    Write-Host ""
    Write-Host "已跳过部署（-NoDeploy）；缺少 Qt 运行库时双击会闪退。"
}

# robocopy 成功时退出码为 1，会污染本脚本退出码；显式归零
exit 0
