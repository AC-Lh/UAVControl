param(
    [string]$QtDir = "D:\Qt6\6.8.3\mingw_64",
    [string]$MingwDir = "D:\Qt6\Tools\mingw1310_64",
    [switch]$PackageConsole
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
$env:Path = "$QtDir\bin;$MingwDir\bin;" + $env:Path

Write-Host "==> Building Go server/agent"
New-Item -ItemType Directory -Force -Path (Join-Path $Root "bin") | Out-Null
Push-Location $Root
try {
    go build -trimpath -ldflags "-s -w" -o "bin\hwm-server.exe" ./cmd/hwm-server
    if ($LASTEXITCODE -ne 0) { throw "go build hwm-server failed" }
    go build -trimpath -ldflags "-s -w" -o "bin\hwm-agent.exe" ./cmd/hwm-agent
    if ($LASTEXITCODE -ne 0) { throw "go build hwm-agent failed" }
    go build -trimpath -ldflags "-s -w" -o "bin\hwm-downlink.exe" ./cmd/hwm-downlink
    if ($LASTEXITCODE -ne 0) { throw "go build hwm-downlink failed" }
} finally {
    Pop-Location
}

Write-Host "==> Building Qt 6.8 console"
$ConsoleSrc = Join-Path $Root "console"
$ConsoleBuild = Join-Path $ConsoleSrc "build"
New-Item -ItemType Directory -Force -Path $ConsoleBuild | Out-Null
Push-Location $ConsoleBuild
try {
    & "$QtDir\bin\qmake.exe" "..\console.pro"
    if ($LASTEXITCODE -ne 0) { throw "qmake failed" }
    & "$MingwDir\bin\mingw32-make.exe" "-j4"
    if ($LASTEXITCODE -ne 0) { throw "mingw32-make failed" }
} finally {
    Pop-Location
}

if ($PackageConsole) {
    Write-Host "==> Packaging console (windeployqt)"
    $Dist = Join-Path $Root "dist\console"
    if (Test-Path $Dist) { Remove-Item -Recurse -Force $Dist }
    New-Item -ItemType Directory -Force -Path $Dist | Out-Null
    Copy-Item (Join-Path $ConsoleBuild "hwm-console.exe") $Dist
    & "$QtDir\bin\windeployqt.exe" --release --no-translations --no-system-d3d-compiler --no-opengl-sw --qmldir $ConsoleSrc (Join-Path $Dist "hwm-console.exe")
    if ($LASTEXITCODE -ne 0) { throw "windeployqt failed" }
    Compress-Archive -Path "$Dist\*" -DestinationPath (Join-Path $Root "dist\hwm-console-windows-x64.zip") -Force
}
Write-Host "Build complete: $(Join-Path $Root 'bin')"
