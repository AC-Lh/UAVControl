param()
$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
$QtDir = "D:\Qt\5.12.12\mingw73_64"
$MingwBin = "D:\Qt\Tools\mingw730_64\bin"
if (-not (Test-Path "$QtDir\bin\qmake.exe")) { throw "未找到 Qt 5.12: $QtDir" }
if (-not (Test-Path "$MingwBin\mingw32-make.exe")) { throw "未找到 MinGW: $MingwBin" }
$env:PATH = "$QtDir\bin;$MingwBin;" + $env:PATH
$BuildDir = Join-Path $Root "console\build"
New-Item -ItemType Directory -Force -Path $BuildDir | Out-Null
Push-Location $BuildDir
try {
    & "$QtDir\bin\qmake.exe" "..\console.pro"
    if ($LASTEXITCODE -ne 0) { throw "qmake 失败" }
    & "$MingwBin\mingw32-make.exe" "-j4"
    if ($LASTEXITCODE -ne 0) { throw "mingw32-make 失败" }
    Write-Host "console built: $(Join-Path $BuildDir 'hwm-console.exe')"
} finally {
    Pop-Location
}
