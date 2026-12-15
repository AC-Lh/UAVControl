<#
.SYNOPSIS
    把 PlanMap 部署成一个能直接双击运行的目录（windeployqt + OpenSSL）。

.DESCRIPTION
    qmake/make 只往 build-release\<config>\ 填 .o 与 exe；Qt 运行时 DLL、QML 插件目录
    （platforms\、QtQuick\ 等）以及 OpenSSL 都需要另外放进去。缺了它们，exe 一启动就会
    因找不到 Qt5Core.dll 以 0xC0000135 退出，**而且没有任何输出** —— 很难排查。

    本脚本把这一步变成可复现的一条命令，并且最后**真的启动一次应用**，断言：
      · 进程 8 秒后仍存活（缺 DLL 会立刻退出；QML 加载失败会让 main.cpp 返回 -1）
      · stderr 含 [SSL] supportsSsl = true
      · stderr 不含 TLS initialization failed
    也就是说，它验证的是"用户能不能打开"，而不是"构建是否通过"。

    OpenSSL 版本要求：**>= 1.1.1h**。更早的补丁版缺 CVE-2022-0778 等修复，
    而我们是拿 TLS 拉远程瓦片的，正落在攻击面上；1.1.1w 是 1.1.1 的最终版。
    来源按以下优先级确定（-OpenSslSource 显式指定最优先）：
      1) -OpenSslSource 参数
      2) 环境变量 PLANMAP_OPENSSL_DIR
      3) 仓库内 PlanMap\third_party\openssl\bin（推荐：版本可控、随仓库分发）
      4) 开发期本机副本 D:\BaiduNetdisk\module\ImageViewer（**仅开发解封**，会告警）
    前三个都没有时直接报错，并说明该放哪两个 DLL —— 不猜、不静默跳过。
    **发布版本必须用可信来源并记录版本与 SHA256**。

.EXAMPLE
    .\deploy.ps1
    .\deploy.ps1 -Config debug
    .\deploy.ps1 -OpenSslSource D:\some\trusted\openssl\bin
    .\deploy.ps1 -SkipLaunchCheck
#>
[CmdletBinding()]
param(
    [ValidateSet('release', 'debug')][string]$Config = 'release',
    [string]$OpenSslSource = '',
    [switch]$SkipLaunchCheck,
    [string]$QtRoot = '',
    [string]$MingwRoot = ''
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$toolchain = Resolve-PlanMapToolchain -QtRoot $QtRoot -MingwRoot $MingwRoot
Use-PlanMapToolchain -Toolchain $toolchain
$QtBin    = $toolchain.QtBin
Write-Host "工具链：Qt=$($toolchain.QtRoot)"
Write-Host "        MinGW=$($toolchain.MingwRoot)"

$root   = Split-Path -Parent $PSScriptRoot
$sub    = if ($Config -eq 'debug') { 'debug' } else { 'release' }
$outDir = Join-Path $root "build-release\$sub"
$exe    = Join-Path $outDir 'PlanMap.exe'

if (-not (Test-Path -LiteralPath $exe)) {
    throw "找不到 $exe`n请先执行： tools\build.ps1 -Config $Config"
}

# ---- 1/3 windeployqt ----
Write-Host "[1/3] windeployqt（$Config）"
& (Join-Path $QtBin 'windeployqt.exe') "--$Config" '--qmldir' (Join-Path $root 'PlanMap\qml') $exe
if ($LASTEXITCODE -ne 0) { throw "windeployqt 失败（退出码 $LASTEXITCODE）" }

# ---- 2/3 OpenSSL（windeployqt 不负责拷贝）----
# 来源解析：显式参数 > 环境变量 > 仓库内 third_party\openssl\bin > 开发期本机副本。
# 前三个都没有时才回落到开发期副本，并且**明确告警**：那是解封自用，不能进发布包。
if (-not $OpenSslSource) {
    if ($env:PLANMAP_OPENSSL_DIR) {
        $OpenSslSource = $env:PLANMAP_OPENSSL_DIR
    } else {
        $repoOpenSsl = Join-Path $root 'PlanMap\third_party\openssl\bin'
        if (Test-Path -LiteralPath (Join-Path $repoOpenSsl 'libssl-1_1-x64.dll')) {
            $OpenSslSource = $repoOpenSsl
        } elseif (Test-Path -LiteralPath 'D:\BaiduNetdisk\module\ImageViewer') {
            $OpenSslSource = 'D:\BaiduNetdisk\module\ImageViewer'
            Write-Warning ("OpenSSL 来源回落到开发期本机副本 $OpenSslSource：" +
                           "仅供开发解封，发布前必须换成可信来源并把版本 + SHA256 记入发布清单。")
        } else {
            throw @"
没有找到 OpenSSL 1.1.1 的 libssl-1_1-x64.dll / libcrypto-1_1-x64.dll。
把它们放进 PlanMap\third_party\openssl\bin\（推荐，随仓库分发），或用以下任一方式指定目录：
  · 参数：     -OpenSslSource <目录>
  · 环境变量： PLANMAP_OPENSSL_DIR=<目录>
缺这两个 DLL 时构建仍然成功，但应用一启动在线地图就全白（TLS 不可用）。
"@
        }
    }
}

Write-Host "[2/3] 拷贝 OpenSSL 1.1.1（来源：$OpenSslSource）"
$pair = @('libssl-1_1-x64.dll', 'libcrypto-1_1-x64.dll')

# 先**整体**校验，再统一拷贝：否则第一个拷完、第二个校验失败时，会留下
# "只换了一个"的半成品部署（两个 DLL 必须同版本配对，混用是未定义行为）。
$verified = @()
foreach ($n in $pair) {
    $src = Join-Path $OpenSslSource $n
    if (-not (Test-Path -LiteralPath $src)) {
        throw "缺少 $src`n用 -OpenSslSource 指定存放这两个 DLL 的目录。"
    }

    $ver = (Get-Item -LiteralPath $src).VersionInfo.ProductVersion
    if ($ver -notmatch '^1\.1\.1([a-z]?)$') {
        throw "$n 的版本无法识别或不是 1.1.1 系列：'$ver'（本项目的 Qt 5.12 只认 1.1.1.x）"
    }
    $letter = $Matches[1]
    if ([string]::IsNullOrEmpty($letter) -or $letter -lt 'h') {
        throw ("$n 版本为 1.1.1$letter，**早于 1.1.1h**。" +
               "这些补丁版缺 CVE-2022-0778 等修复，不能用于本项目（我们用 TLS 拉远程瓦片）。")
    }
    if ($letter -ne 'w') {
        Write-Warning "$n 版本为 1.1.1$letter；开发基线是 1.1.1w（1.1.1 的最终版），请确认这是有意的。"
    }

    $verified += [pscustomobject]@{ Name = $n; Src = $src; Letter = $letter }
}

foreach ($v in $verified) {
    $dst = Join-Path $outDir $v.Name
    Copy-Item -LiteralPath $v.Src -Destination $dst -Force
    $h = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
    Write-Host ("       {0,-24} 1.1.1{1}  SHA256={2}" -f $v.Name, $v.Letter, $h)
}

# ---- 3/3 后置断言 + 启动自检 ----
Write-Host "[3/3] 校验"
foreach ($n in @('Qt5Core.dll', 'platforms\qwindows.dll') + $pair) {
    if (-not (Test-Path -LiteralPath (Join-Path $outDir $n))) { throw "部署后缺少：$n" }
}
Write-Host "       运行时文件齐全"

if ($SkipLaunchCheck) {
    Write-Host "       已跳过启动自检（-SkipLaunchCheck）"
    exit 0
}

# 启动一次。这是唯一能证明"用户打得开"的检查。
# QT_ASSUME_STDERR_HAS_CONSOLE 是必须的：GUI 子系统应用的 qInfo 默认走
# OutputDebugString，不设它做重定向会什么都抓不到（看起来像"没输出"）。
$tmp  = Join-Path $env:TEMP ('planmap-deploy-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$outF = Join-Path $tmp 'stdout.log'
$errF = Join-Path $tmp 'stderr.log'

$env:QT_ASSUME_STDERR_HAS_CONSOLE = '1'
$proc = Start-Process -FilePath $exe -PassThru -RedirectStandardOutput $outF -RedirectStandardError $errF
Start-Sleep -Seconds 8
$alive = -not $proc.HasExited
$exitCode = if ($alive) { $null } else { $proc.ExitCode }
if ($alive) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }

$text = ''
foreach ($f in @($errF, $outF)) {
    if (Test-Path -LiteralPath $f) { $text += (Get-Content -LiteralPath $f -Raw) }
}
($text -split "`r?`n") | Where-Object { $_ -match '\[SSL\]' } | ForEach-Object { Write-Host "       $_" }

if (-not $alive) {
    throw "启动自检失败：应用启动后立即退出（退出码 $exitCode，0xC0000135 = 缺 DLL）。日志：$errF"
}
if ($text -notmatch '\[SSL\] supportsSsl\s*=\s*true') {
    throw "启动自检失败：supportsSsl 不是 true —— 在线瓦片会全白。日志：$errF"
}
if ($text -match 'TLS initialization failed') {
    throw "启动自检失败：出现 TLS initialization failed。日志：$errF"
}

Write-Host ""
Write-Host "部署完成：$exe"
Write-Host "  启动自检通过：进程存活、supportsSsl=true、无 TLS 失败"
Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
