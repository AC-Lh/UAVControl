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
    # windeployqt 不会拷贝 MinGW 运行库 DLL，缺少它们时解压到非开发机无法启动
    foreach ($dll in @("libgcc_s_seh-1.dll", "libstdc++-6.dll", "libwinpthread-1.dll")) {
        $src = Join-Path "$MingwDir\bin" $dll
        if (Test-Path $src) { Copy-Item $src $Dist -Force }
    }
    # 合并部署（sidecar）：打包内嵌服务端与自签证书，console 启动时自动拉起
    # （serversidecar.h 按同目录存在 hwm-server.exe 自动判定）。自签证书仅便于
    # 开箱即用，正式对外部署应替换为站点自有证书。
    $ServerExe = Join-Path $Root "bin\hwm-server.exe"
    if (Test-Path $ServerExe) { Copy-Item $ServerExe $Dist -Force }
    $CertDist = Join-Path $Dist "certs"
    New-Item -ItemType Directory -Force -Path $CertDist | Out-Null
    foreach ($cert in @("server.crt", "server.key", "ca.crt")) {
        $src = Join-Path (Join-Path $Root "certs") $cert
        if (Test-Path $src) { Copy-Item $src $CertDist -Force }
    }
    Compress-Archive -Path "$Dist\*" -DestinationPath (Join-Path $Root "dist\hwm-console-windows-x64.zip") -Force

    # Inno Setup 安装器（console + agent 两个 setup.exe）。未安装 ISCC 时跳过，zip 产物不受影响。
    $IsscCandidates = @(
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
        "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
        "C:\Program Files\Inno Setup 6\ISCC.exe"
    )
    $Issc = $IsscCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if ($Issc) {
        Write-Host "==> Building installers (Inno Setup)"
        & $Issc "/Q" (Join-Path $Root "deploy\installer\hwm-console.iss")
        if ($LASTEXITCODE -ne 0) { throw "ISCC hwm-console.iss failed" }
        & $Issc "/Q" (Join-Path $Root "deploy\installer\hwm-agent.iss")
        if ($LASTEXITCODE -ne 0) { throw "ISCC hwm-agent.iss failed" }
    } else {
        Write-Host "!! 未找到 ISCC.exe，跳过 setup.exe 生成（winget install JRSoftware.InnoSetup）"
    }
}
Write-Host "Build complete: $(Join-Path $Root 'bin')"
