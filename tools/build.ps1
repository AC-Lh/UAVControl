<#
.SYNOPSIS
    构建 PlanMap（qmake + mingw32-make）。

.DESCRIPTION
    先把 MinGW 与 Qt 的 bin 放进 PATH。这一步不是可选项：
    MinGW 的 cc1plus.exe 依赖同目录下的运行库 DLL，缺了它 g++ 会以
    "退出码 1 + 零输出" 的方式静默失败，看起来像代码有错，实际是环境问题。

    ⚠ -Clean 只删除**构建产物**，绝不动已部署的运行时。
    build-release\<config>\ 同时是 windeployqt 的部署目录：里面有 Qt 运行时 DLL、
    QML 插件目录（platforms\、QtQuick\ …）、opengl32sw.dll 与两个手工拷入的 OpenSSL DLL。
    qmake/make 只重建 .o 与 exe，**永远不会重建它们**。曾经因为 -Clean 整目录删除，
    把部署连同应用一起删掉，导致程序再也打不开 —— 所以这里按文件类型删，不按目录删。
    要连部署一起清空，用 -Purge（必须显式加 -Force）。

.EXAMPLE
    .\build.ps1                    # release 构建
    .\build.ps1 -Clean             # 只清构建产物（部署保留）
    .\build.ps1 -Deploy            # 构建后顺带部署（windeployqt + OpenSSL）
    .\build.ps1 -Config debug
    .\build.ps1 -Purge -Force      # 连部署一起清空（之后必须重新 deploy.ps1）
#>
[CmdletBinding()]
param(
    [ValidateSet('release', 'debug')][string]$Config = 'release',
    [switch]$Clean,
    [switch]$Purge,
    [switch]$Force,
    [switch]$Deploy,
    [int]$Jobs = 0
)

$ErrorActionPreference = 'Stop'

# E-2：工具链路径可用环境变量覆盖，默认保持本机原路径。
# 新机器/CI 只需设置 PLANMAP_QT_BIN、PLANMAP_MINGW_BIN，不再改脚本。
$QtBin = $env:PLANMAP_QT_BIN
if (-not $QtBin) { $QtBin = 'D:\Qt\5.12.12\mingw73_64\bin' }
$MingwBin = $env:PLANMAP_MINGW_BIN
if (-not $MingwBin) { $MingwBin = 'D:\Qt\Tools\mingw730_64\bin' }
foreach ($p in @($MingwBin, $QtBin)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少工具链目录：$p（可用 PLANMAP_QT_BIN / PLANMAP_MINGW_BIN 覆盖）" }
}
$env:PATH = "$MingwBin;$QtBin;$env:PATH"

$root    = Split-Path -Parent $PSScriptRoot
$projDir = Join-Path $root 'PlanMap'
$build   = Join-Path $root 'build-release'
$sub     = if ($Config -eq 'debug') { 'debug' } else { 'release' }

# E-5（2026-12-04）：qmake 只在 qml.qrc 本身 mtime 变化时重跑 rcc。
# 只改 .qml 内容时增量构建会继续嵌入旧 QML（release 冒烟假绿）。
# 构建前若发现 qml/js 比 qml.qrc 新，就刷新 qml.qrc 时间戳，强制 rcc 重编。
function Sync-QmlQrcStamp {
    $qmlRoot = Join-Path $projDir 'qml'
    $qrc = Join-Path $projDir 'qml.qrc'
    if (-not (Test-Path -LiteralPath $qmlRoot) -or -not (Test-Path -LiteralPath $qrc)) {
        return
    }
    $newest = Get-ChildItem -LiteralPath $qmlRoot -Recurse -File -Include *.qml,*.js -ErrorAction SilentlyContinue |
              Sort-Object LastWriteTimeUtc -Descending |
              Select-Object -First 1
    if ($newest -and (Get-Item -LiteralPath $qrc).LastWriteTimeUtc -lt $newest.LastWriteTimeUtc) {
        (Get-Item -LiteralPath $qrc).LastWriteTime = Get-Date
        Write-Host "qml.qrc 时间戳已刷新（$($newest.Name) 比 qrc 新），强制 rcc 重编"
    }
}

# ---- -Purge：整目录删除（会连部署一起删掉），必须显式 -Force ----
if ($Purge) {
    if (-not (Test-Path -LiteralPath $build)) {
        Write-Host "-Purge：$build 不存在，无需清理"
    } elseif (-not $Force) {
        $n = (Get-ChildItem -LiteralPath $build -Recurse -Force -ErrorAction SilentlyContinue |
              Measure-Object).Count
        Write-Host "拒绝执行 -Purge：它会删除整个 $build（当前 $n 项）。"
        Write-Host "  该目录同时是 windeployqt 的部署目录，删掉后应用将无法启动，"
        Write-Host "  必须重新运行 tools\deploy.ps1。确认要删除请加 -Force。"
        exit 1
    } else {
        Write-Host "-Purge：删除整个 $build（含已部署运行时）"
        Remove-Item -LiteralPath $build -Recurse -Force
        Write-Host "已删除。注意：部署已丢失，请运行 tools\deploy.ps1 重建。"
    }
}

# ---- -Clean：只删构建产物，保留已部署运行时 ----
if ($Clean -and (Test-Path -LiteralPath $build)) {
    $patterns = @('*.o', 'moc_*.cpp', 'moc_*.o', 'qrc_*.cpp', 'qrc_*.o', '*_res.o',
                  '*.exe', 'Makefile', 'Makefile.Debug', 'Makefile.Release', '.qmake.stash')
    $removed = 0
    foreach ($pat in $patterns) {
        Get-ChildItem -LiteralPath $build -Recurse -Force -File -Filter $pat -ErrorAction SilentlyContinue |
            ForEach-Object {
                Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
                $removed++
            }
    }
    Write-Host "-Clean：删除 $removed 个构建产物"
    Write-Host "        匹配规则：$($patterns -join ', ')"
    Write-Host "        已部署的运行时（DLL 与插件目录）保持不动。"
}

New-Item -ItemType Directory -Force -Path $build | Out-Null

if ($Jobs -le 0) { $Jobs = [Environment]::ProcessorCount }

Push-Location $build
try {
    Sync-QmlQrcStamp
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
$exe = Join-Path $build "$sub\PlanMap.exe"
if (-not (Test-Path -LiteralPath $exe)) { throw "构建结束但没有产物：$exe" }
Write-Host ""
Write-Host "构建成功：$exe"

if ($Deploy) {
    & (Join-Path $PSScriptRoot 'deploy.ps1') -Config $Config
    if ($LASTEXITCODE -ne 0) { throw "deploy.ps1 失败（退出码 $LASTEXITCODE）" }
    # 独立复盘播放器随发布产物一起交付：与 PlanMap.exe 同目录共享已部署的
    # Qt/FFmpeg 运行时，使设置页「播放器」按钮开箱可用（2026-12-16）。
    $playerScript = Join-Path $PSScriptRoot 'build-player.ps1'
    if (Test-Path -LiteralPath $playerScript) {
        & $playerScript -Config $Config -NoDeploy
        if ($LASTEXITCODE -ne 0) { throw "build-player.ps1 失败（退出码 $LASTEXITCODE）" }
        $playerSrc = Join-Path $root "build-player\$sub\PlanMapPlayer.exe"
        $playerDst = Join-Path $build "$sub\PlanMapPlayer.exe"
        if (-not (Test-Path -LiteralPath $playerSrc)) {
            throw "找不到播放器产物：$playerSrc"
        }
        Copy-Item -LiteralPath $playerSrc -Destination $playerDst -Force
        Write-Host "已部署独立复盘播放器：$playerDst"
    }
} elseif (-not (Test-Path -LiteralPath (Join-Path $build "$sub\Qt5Core.dll"))) {
    Write-Host ""
    Write-Host "提示：该配置下没有部署的 Qt 运行时，直接运行会因缺少 Qt5Core.dll 而无法启动。"
    Write-Host "      请执行： tools\deploy.ps1 -Config $Config"
}
