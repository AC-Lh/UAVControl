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

    不要用 QtTest 的位置参数挑类：多类可执行文件里，第一个不拥有该函数名的类会
    直接终止进程。请用 -Class / -Function。

.EXAMPLE
    .\run-tests.ps1
    .\run-tests.ps1 -Class TestSmoke
    .\run-tests.ps1 -Class TestSmoke -Function heartbeatRoundTrips
    .\run-tests.ps1 -Incremental
#>
[CmdletBinding()]
param(
    [string]$Class = '',
    [string]$Function = '',
    [switch]$Incremental
)

$ErrorActionPreference = 'Stop'

if ($Function -and -not $Class) {
    throw "-Function 必须与 -Class 同时使用：QtTest 的位置过滤在多类可执行文件里会终止进程。"
}

# E-2：工具链路径可用环境变量覆盖，默认保持本机原路径。
$QtBin = $env:PLANMAP_QT_BIN
if (-not $QtBin) { $QtBin = 'D:\Qt\5.12.12\mingw73_64\bin' }
$MingwBin = $env:PLANMAP_MINGW_BIN
if (-not $MingwBin) { $MingwBin = 'D:\Qt\Tools\mingw730_64\bin' }
foreach ($p in @($MingwBin, $QtBin)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少工具链目录：$p（可用 PLANMAP_QT_BIN / PLANMAP_MINGW_BIN 覆盖）" }
}
$env:PATH = "$MingwBin;$QtBin;$env:PATH"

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
    & qmake.exe (Join-Path $root 'PlanMap\tests\tests.pro')
    if ($LASTEXITCODE -ne 0) { throw "qmake 失败（退出码 $LASTEXITCODE）" }

    & mingw32-make.exe "-j$([Environment]::ProcessorCount)"
    if ($LASTEXITCODE -ne 0) { throw "测试构建失败（退出码 $LASTEXITCODE）" }
} finally {
    Pop-Location
}

# ffmpeg 运行时 DLL：tests.pro 链接的是 import 库，运行期仍需要对应共享库。
# 默认全新构建会清空 build-tests\，手动拷入的 DLL 随之消失（实测 0xC0000135、
# 无任何输出）——这里在每次构建后自动从 PlanMap\third_party\ffmpeg\bin 重拷，
# 不再需要人工补拷。
# 2026-11-12 起目录缺失不再硬性中止：与 tests.pro 的探测语义一致（缺失时
# AvDecoder 走桩分支、解码用例自动 QSKIP），只警告继续跑。
$ffmpegBin  = Join-Path $root 'PlanMap\third_party\ffmpeg\bin'
$releaseDir = Join-Path $build 'release'
New-Item -ItemType Directory -Force -Path $releaseDir | Out-Null
if (Test-Path -LiteralPath $ffmpegBin) {
    # 注意 -Path（非 -LiteralPath）：要拷的是 *.dll 通配符集合，LiteralPath
    # 不展开通配符会报"找不到路径"（2026-10-24 实测）。
    Copy-Item -Path (Join-Path $ffmpegBin '*.dll') -Destination $releaseDir -Force
    Write-Host "已重拷 ffmpeg 运行时 DLL 到 $releaseDir"
} else {
    Write-Warning "未找到 $ffmpegBin —— 解码用例将 QSKIP（与 tests.pro 降级语义一致）"
}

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
