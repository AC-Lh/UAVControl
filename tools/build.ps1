<#
.SYNOPSIS
    构建 PlanMap（qmake + mingw32-make）。

.DESCRIPTION
    先把 MinGW 与 Qt 的 bin 放进 PATH。这一步不是可选项：
    MinGW 的 cc1plus.exe 依赖同目录下的运行库 DLL，缺了它 g++ 会以
    "退出码 1 + 零输出" 的方式静默失败，看起来像代码有错，实际是环境问题。

    工具链路径不再硬编码：优先取 -QtRoot / -MingwRoot 参数，其次
    PLANMAP_QT_ROOT / PLANMAP_MINGW_ROOT / QTDIR 环境变量，最后才回落到
    历史默认 D:\Qt\...（详见 tools/common.ps1 的注释）。

    依赖（FFmpeg / MAVLink / OpenSSL / QtSerialPort）的探测结论由
    PlanMap/planmap_deps.pri 统一给出，构建时打印成"依赖状态"表，
    并落盘到 build-release\build-info.txt —— 这是 B0 基线证据：
    同一 commit 换机器重建，比对这一份文件即可发现功能集是否漂移。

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
    .\build.ps1 -QtRoot 'E:\Qt\5.12.12\mingw73_64' -MingwRoot 'E:\Qt\Tools\mingw730_64'
    .\build.ps1 -RequireFFmpeg     # 门禁口径：FFmpeg 缺失即失败，而不是降级
#>
[CmdletBinding()]
param(
    [ValidateSet('release', 'debug')][string]$Config = 'release',
    [switch]$Clean,
    [switch]$Purge,
    [switch]$Force,
    [switch]$Deploy,
    [int]$Jobs = 0,
    [string]$QtRoot = '',
    [string]$MingwRoot = '',
    [switch]$RequireFFmpeg
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$toolchain = Resolve-PlanMapToolchain -QtRoot $QtRoot -MingwRoot $MingwRoot
Use-PlanMapToolchain -Toolchain $toolchain
Write-Host "工具链：Qt=$($toolchain.QtRoot)"
Write-Host "        MinGW=$($toolchain.MingwRoot)"

$root    = Split-Path -Parent $PSScriptRoot
$projDir = Join-Path $root 'PlanMap'
$build   = Join-Path $root 'build-release'
$sub     = if ($Config -eq 'debug') { 'debug' } else { 'release' }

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
                  '*.exe', 'Makefile', 'Makefile.Debug', 'Makefile.Release', '.qmake.stash',
                  'qmake.log', 'build-info.txt')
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
    Write-Host "[1/2] qmake（$Config）"
    $qmake = Invoke-PlanMapQmake -Toolchain $toolchain `
                                 -ProFile (Join-Path $projDir 'PlanMap.pro') `
                                 -WorkDir $build `
                                 -ExtraArgs @("CONFIG+=$Config") `
                                 -RequireFFmpeg:$RequireFFmpeg
    if ($qmake.ExitCode -ne 0) {
        # qmake 失败时把完整输出打出来：依赖 ERROR 行（PLANMAP-DEP|...）就在这里，
        # 藏起来的话用户只看到一个退出码。
        $qmake.Output | ForEach-Object { Write-Host "      $_" }
        throw "qmake 失败（退出码 $($qmake.ExitCode)），完整日志：$($qmake.LogPath)"
    }

    $infoPath = Join-Path $build 'build-info.txt'
    Write-PlanMapBuildInfo -Path $infoPath -Toolchain $toolchain `
                           -ProFile 'PlanMap/PlanMap.pro' -Config $Config -Deps $qmake.Deps

    Write-Host "[2/2] mingw32-make -j$Jobs"
    & $toolchain.Make "-j$Jobs"
    if ($LASTEXITCODE -ne 0) { throw "构建失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

Write-Host ""
Write-PlanMapDepSummary -Deps $qmake.Deps
Write-Host "依赖快照：$infoPath（本次构建的功能集以此为准）"

# 产物目录随配置变化：CONFIG+=debug 时 qmake 把 OBJECTS_DIR 与 DESTDIR 设为 debug\
$exe = Join-Path $build "$sub\PlanMap.exe"
if (-not (Test-Path -LiteralPath $exe)) { throw "构建结束但没有产物：$exe" }
Write-Host ""
Write-Host "构建成功：$exe"

if ($Deploy) {
    # 把已解析出的工具链显式传下去：否则 deploy.ps1 会各自再解析一次，
    # 用户用 -QtRoot 指定了非默认 Qt 时两边会指向不同的 Qt。
    & (Join-Path $PSScriptRoot 'deploy.ps1') -Config $Config `
        -QtRoot $toolchain.QtRoot -MingwRoot $toolchain.MingwRoot
    if ($LASTEXITCODE -ne 0) { throw "deploy.ps1 失败（退出码 $LASTEXITCODE）" }
} elseif (-not (Test-Path -LiteralPath (Join-Path $build "$sub\Qt5Core.dll"))) {
    Write-Host ""
    Write-Host "提示：该配置下没有部署的 Qt 运行时，直接运行会因缺少 Qt5Core.dll 而无法启动。"
    Write-Host "      请执行： tools\deploy.ps1 -Config $Config"
}
