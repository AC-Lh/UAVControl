# PlanMap CI 入口（Windows）
#
# 自托管 runner 需要：
#   - Qt 5.12.12 mingw73_64 + MinGW 7.3.0（或设置 PLANMAP_QT_BIN / PLANMAP_MINGW_BIN）
#   - Python 3（pytest、numpy、opencv-python）
#   - FFmpeg 运行时已放到 PlanMap/third_party/ffmpeg（或允许 QSKIP 解码用例）
#
# 用法：
#   pwsh -NoProfile -File tools/ci.ps1
#   pwsh -NoProfile -File tools/ci.ps1 -SkipBuild
#   pwsh -NoProfile -File tools/ci.ps1 -SkipTests

[CmdletBinding()]
param(
    [switch]$SkipBuild,
    [switch]$SkipTests,
    [switch]$SkipQmlLint
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

$QtBin = $env:PLANMAP_QT_BIN
if (-not $QtBin) { $QtBin = 'D:\Qt\5.12.12\mingw73_64\bin' }
$MingwBin = $env:PLANMAP_MINGW_BIN
if (-not $MingwBin) { $MingwBin = 'D:\Qt\Tools\mingw730_64\bin' }
foreach ($p in @($MingwBin, $QtBin)) {
    if (-not (Test-Path -LiteralPath $p)) {
        throw "缺少工具链目录：$p（可用 PLANMAP_QT_BIN / PLANMAP_MINGW_BIN 覆盖）"
    }
}
$env:PATH = "$MingwBin;$QtBin;$env:PATH"

if (-not $SkipQmlLint) {
    Write-Host "== qmllint =="
    $qml = Get-ChildItem -LiteralPath (Join-Path $root 'PlanMap\qml') -Recurse -File -Include *.qml,*.js |
           ForEach-Object { $_.FullName }
    if ($qml.Count -eq 0) { throw "没有找到 QML 文件" }
    & (Join-Path $QtBin 'qmllint.exe') @qml
    if ($LASTEXITCODE -ne 0) { throw "qmllint 失败（退出码 $LASTEXITCODE）" }
}

if (-not $SkipBuild) {
    Write-Host "== build =="
    & (Join-Path $PSScriptRoot 'build.ps1')
    if ($LASTEXITCODE -ne 0) { throw "build.ps1 失败（退出码 $LASTEXITCODE）" }
}

if (-not $SkipTests) {
    Write-Host "== C++ tests =="
    & (Join-Path $PSScriptRoot 'run-tests.ps1')
    if ($LASTEXITCODE -ne 0) { throw "C++ 测试失败（退出码 $LASTEXITCODE）" }

    Write-Host "== Python tests =="
    & python -m py_compile (Join-Path $root 'pi\vision_service.py')
    if ($LASTEXITCODE -ne 0) { throw "py_compile 失败" }
    & python -m pytest (Join-Path $root 'tests') -q
    if ($LASTEXITCODE -ne 0) { throw "pytest 失败（退出码 $LASTEXITCODE）" }
}

Write-Host "CI OK"
