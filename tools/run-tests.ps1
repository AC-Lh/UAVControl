<#
.SYNOPSIS
    构建并运行 PlanMap 的单元测试。

.DESCRIPTION
    先把 MinGW 与 Qt 的 bin 放进 PATH —— 编译与**运行**都需要它：
    编译期缺了它 cc1plus 起不来且 g++ 会静默退出 1；运行期缺了它，测试 exe 会因为
    找不到 Qt5Core.dll 直接以 0xC0000135 退出，而且没有任何输出。

    默认**先清空 build-tests\ 再全新构建**。这是刻意的：若源文件的 mtime 因
    "保持时间戳的还原"而倒退，make 会认为无需重编，于是跑的是旧目标文件、报出假绿
    （已实测）。本项目全新构建仅约 11 秒，不值得为省几秒冒这个风险。
    需要复用目标文件时用 -Incremental。

    工具链路径不再硬编码（见 tools/common.ps1）：-QtRoot / -MingwRoot 参数 >
    PLANMAP_QT_ROOT / PLANMAP_MINGW_ROOT / QTDIR > 历史默认 D:\Qt\...。

    用例总数随依赖变化（缺 FFmpeg 时 AvDecoder 6 → 3，全量 -3）。build-tests\build-info.txt
    记录本次的依赖快照；要断言"测的必须是完整功能集"，加 -RequireFFmpeg ——
    缺 FFmpeg 时 qmake 直接报错，而不是悄悄少跑 3 项。

    不要用 QtTest 的位置参数挑类：多类可执行文件里，第一个不拥有该函数名的类会
    直接终止进程。请用 -Class / -Function。

.EXAMPLE
    .\run-tests.ps1
    .\run-tests.ps1 -Class TestSmoke
    .\run-tests.ps1 -Class TestSmoke -Function heartbeatRoundTrips
    .\run-tests.ps1 -Incremental
    .\run-tests.ps1 -RequireFFmpeg      # 门禁口径：功能集必须完整
#>
[CmdletBinding()]
param(
    [string]$Class = '',
    [string]$Function = '',
    [switch]$Incremental,
    [string]$QtRoot = '',
    [string]$MingwRoot = '',
    [switch]$RequireFFmpeg
)

$ErrorActionPreference = 'Stop'

if ($Function -and -not $Class) {
    throw "-Function 必须与 -Class 同时使用：QtTest 的位置过滤在多类可执行文件里会终止进程。"
}

. (Join-Path $PSScriptRoot 'common.ps1')

$toolchain = Resolve-PlanMapToolchain -QtRoot $QtRoot -MingwRoot $MingwRoot
Use-PlanMapToolchain -Toolchain $toolchain
Write-Host "工具链：Qt=$($toolchain.QtRoot)"
Write-Host "        MinGW=$($toolchain.MingwRoot)"

$root  = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'build-tests'

# 默认全新构建，避免陈旧目标文件造成假绿
if (-not $Incremental -and (Test-Path -LiteralPath $build)) {
    Write-Host "清空 $build（默认全新构建；-Incremental 可复用目标文件）"
    Remove-Item -LiteralPath $build -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $build | Out-Null

Push-Location $build
try {
    $qmake = Invoke-PlanMapQmake -Toolchain $toolchain `
                                 -ProFile (Join-Path $root 'PlanMap\tests\tests.pro') `
                                 -WorkDir $build `
                                 -RequireFFmpeg:$RequireFFmpeg
    if ($qmake.ExitCode -ne 0) {
        $qmake.Output | ForEach-Object { Write-Host "      $_" }
        throw "qmake 失败（退出码 $($qmake.ExitCode)），完整日志：$($qmake.LogPath)"
    }

    $infoPath = Join-Path $build 'build-info.txt'
    Write-PlanMapBuildInfo -Path $infoPath -Toolchain $toolchain `
                           -ProFile 'PlanMap/tests/tests.pro' -Config 'tests' -Deps $qmake.Deps

    & $toolchain.Make "-j$([Environment]::ProcessorCount)"
    if ($LASTEXITCODE -ne 0) { throw "测试构建失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

Write-Host ""
Write-PlanMapDepSummary -Deps $qmake.Deps
Write-Host "依赖快照：$infoPath"

$exe = Join-Path $build 'release\planmap_tests.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "找不到测试可执行文件：$exe" }

if ($Class) {
    $env:PLANMAP_TEST_CLASS = $Class
} else {
    Remove-Item Env:\PLANMAP_TEST_CLASS -ErrorAction SilentlyContinue
}

$exeArgs = @()
if ($Function) { $exeArgs += $Function }

Write-Host ""
Write-Host "运行：$exe $($exeArgs -join ' ')   (PLANMAP_TEST_CLASS=$($Class))"
& $exe @exeArgs
exit $LASTEXITCODE
