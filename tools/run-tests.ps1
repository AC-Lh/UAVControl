<#
.SYNOPSIS
    构建并运行 PlanMap 的单元测试。

.DESCRIPTION
    与 build.ps1 同样必须先补 PATH，否则 cc1plus 无法启动且 g++ 静默退出 1。
    测试产物放在 build-tests\，不污染 build-release\。

.EXAMPLE
    .\run-tests.ps1
    .\run-tests.ps1 -Filter tst_mavlinklink
#>
[CmdletBinding()]
param(
    [switch]$Clean,
    [string]$Filter = ''
)

$ErrorActionPreference = 'Stop'

$QtBin    = 'D:\Qt\5.12.12\mingw73_64\bin'
$MingwBin = 'D:\Qt\Tools\mingw730_64\bin'
$env:PATH = "$MingwBin;$QtBin;$env:PATH"

$root  = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'build-tests'

if ($Clean -and (Test-Path -LiteralPath $build)) {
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

$exe = Join-Path $build 'release\planmap_tests.exe'
if (-not (Test-Path -LiteralPath $exe)) { $exe = Join-Path $build 'debug\planmap_tests.exe' }
if (-not (Test-Path -LiteralPath $exe)) { throw "找不到测试可执行文件" }

$exeArgs = @()
if ($Filter) { $exeArgs += $Filter }

Write-Host ""
Write-Host "运行：$exe $($exeArgs -join ' ')"
& $exe @exeArgs
exit $LASTEXITCODE
