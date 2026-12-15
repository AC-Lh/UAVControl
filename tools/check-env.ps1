<#
.SYNOPSIS
    PlanMap 开发环境预检（Windows）：逐项 PASS / WARN / FAIL，并给出修复建议。

.DESCRIPTION
    用途：新成员拿到仓库后，先跑这一条命令把"本机环境是不是齐的"讲清楚，
    避免把环境问题误判成代码问题（本项目历史上最常见的两类假故障：
    MinGW 没进 PATH 导致 g++ 退出码 1 且零输出；缺 OpenSSL 导致地图全白且无报错）。

    它检查什么：
      A 主机：Windows x64、系统版本、pwsh 7
      B 工具链：按 tools\common.ps1 的解析规则定位（参数 > PLANMAP_QT_ROOT/PLANMAP_MINGW_ROOT
        > QTDIR > 历史默认 D:\Qt\...），再核对 qmake 版本 5.12.12、kit 是否 MinGW（win32-g++）、
        g++ 7.3、mingw32-make、windeployqt
      C 依赖：用 `qmake -E` 复用 PlanMap\planmap_deps.pri 的结论（FFmpeg / MAVLink / QtSerialPort / 平台）
      D OpenSSL：两个 DLL 是否就位、版本是否 >= 1.1.1h
      E 资源一致性：qml.qrc 引用的文件是否存在、qml 目录下的文件是否都已登记
      F 关键文件：构建/门禁脚本与 .pro 工程是否齐备

    判定口径：
      FAIL  修不好就别往下走（构建/运行必然出问题，或功能集不符合基线）
      WARN  可以继续，但要知道后果（FFmpeg 未装 = 无视频解码；OpenSSL 版本读不出 = deploy 会拒绝）
      PASS  符合基线
    退出码 = FAIL 数（加 -Strict 时 = FAIL + WARN 数）；0 即可用。

    ⚠ 边界：本脚本只做**只读探测**，不改环境、不装东西、不构建。

.EXAMPLE
    pwsh -NoProfile -File tools\check-env.ps1
    pwsh -NoProfile -File tools\check-env.ps1 -RequireFFmpeg      # FFmpeg 缺失算 FAIL
    pwsh -NoProfile -File tools\check-env.ps1 -Strict             # WARN 也算失败（CI 预检口径）
    pwsh -NoProfile -File tools\check-env.ps1 -QtRoot 'E:\Qt\5.12.12\mingw73_64' -JsonPath env.json
#>
[CmdletBinding()]
param(
    [string]$QtRoot = '',
    [string]$MingwRoot = '',
    [string]$OpenSslDir = '',
    [string]$RepoRoot = '',
    [switch]$RequireFFmpeg,
    [switch]$Strict,
    # 仅供非 Windows 环境自测脚本逻辑（沙箱/CI），真实开发机不要加
    [switch]$SkipHostCheck,
    [string]$JsonPath = ''
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
$RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path

$results = New-Object System.Collections.Generic.List[object]

function Add-Result {
    param(
        [string]$Id,
        [string]$Title,
        [ValidateSet('PASS', 'WARN', 'FAIL', 'SKIP')][string]$Status,
        [string]$Detail = '',
        [string]$Fix = ''
    )
    $tag = switch ($Status) {
        'PASS' { '[PASS]' }
        'WARN' { '[WARN]' }
        'FAIL' { '[FAIL]' }
        'SKIP' { '[SKIP]' }
    }
    Write-Host ("{0} {1} {2}" -f $tag, $Id, $Title)
    if ($Detail) { Write-Host "       现状：$Detail" }
    if ($Fix -and $Status -ne 'PASS' -and $Status -ne 'SKIP') {
        ($Fix -split "`r?`n") | ForEach-Object { Write-Host "       修复：$_" }
    }
    $script:results.Add([pscustomobject]@{
        Id = $Id; Title = $Title; Status = $Status; Detail = $Detail; Fix = $Fix
    })
}

function Invoke-Quiet {
    # 跑外部命令并取回 stdout（用于 qmake -query / g++ -dumpversion 这类只读查询）。
    # 失败不抛异常，交给调用方判定，避免"环境缺失"变成"脚本崩溃"。
    param([string]$Exe, [string[]]$ExeArgs)
    try {
        $out = & $Exe @ExeArgs 2>&1 | Out-String
        return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = ($out -replace "`r", '').Trim() }
    } catch {
        return [pscustomobject]@{ Exit = -1; Text = "$_" }
    }
}

Write-Host '=============================================================='
Write-Host ' PlanMap 开发环境预检（只读，不修改任何配置）'
Write-Host " 仓库根：$RepoRoot"
Write-Host '=============================================================='
Write-Host ''

# ============ A 主机 ============
Write-Host '── A 主机环境 ────────────────────────────────────────────'

$isWin = $false
if ($SkipHostCheck) {
    Add-Result 'A1' '主机平台（Windows x64）' 'SKIP' '已用 -SkipHostCheck 跳过（仅用于非 Windows 自测）'
} elseif ($IsWindows) {
    $isWin = $true
    $arch = $env:PROCESSOR_ARCHITECTURE
    $is64 = [Environment]::Is64BitOperatingSystem
    if ($is64 -and $arch -match '^(AMD64|x86_64|ARM64)$') {
        Add-Result 'A1' '主机平台（Windows x64）' 'PASS' "架构=$arch，64 位系统=$is64"
    } else {
        Add-Result 'A1' '主机平台（Windows x64）' 'FAIL' "架构=$arch，64 位系统=$is64" `
            '本工程的 Qt 套件是 64 位 mingw73_64，必须用 64 位 Windows。请换机器或换 64 位系统。'
    }
    $ver = [Environment]::OSVersion.Version
    if ($ver.Major -ge 10) {
        Add-Result 'A2' '系统版本（Windows 10/11）' 'PASS' "版本=$ver"
    } else {
        Add-Result 'A2' '系统版本（Windows 10/11）' 'WARN' "版本=$ver" `
            'Qt 5.12 官方二进制按 Win7+ 构建，但本项目只在 Win10/11 上验证过（DWM 无边框、DPI 行为差异）。建议升级到 Win10/11。'
    }
} else {
    Add-Result 'A1' '主机平台（Windows x64）' 'FAIL' "当前不是 Windows（$([System.Environment]::OSVersion.Platform)）" `
        "本脚本面向 Windows 开发机。若只是自测脚本逻辑，可加 -SkipHostCheck。"
}

$psMajor = $PSVersionTable.PSVersion.Major
if ($psMajor -ge 7) {
    Add-Result 'A3' 'PowerShell 版本（pwsh 7+）' 'PASS' "版本=$($PSVersionTable.PSVersion)"
} else {
    Add-Result 'A3' 'PowerShell 版本（pwsh 7+）' 'FAIL' "版本=$($PSVersionTable.PSVersion)" `
        '所有 .ps1 都是 UTF-8 无 BOM，PowerShell 5.1 会按 GBK 解析并报语法错误（不是脚本坏了）。请安装 pwsh 7 并用 pwsh 运行。'
}

# ============ B 工具链 ============
Write-Host ''
Write-Host '── B 工具链 ──────────────────────────────────────────────'

$tc = $null
try {
    $tc = Resolve-PlanMapToolchain -QtRoot $QtRoot -MingwRoot $MingwRoot
} catch {
    Add-Result 'B1' 'Qt / MinGW 定位（按 common.ps1 规则）' 'FAIL' '解析失败' ("$_")
}
if ($tc) {
    Use-PlanMapToolchain -Toolchain $tc
    Add-Result 'B1' 'Qt / MinGW 定位（按 common.ps1 规则）' 'PASS' `
        "Qt=$($tc.QtRoot)（$($tc.QtSource)）；MinGW=$($tc.MingwRoot)（$($tc.MingwSource)）"

    # ---- B2 qmake 版本 ----
    $qv = Invoke-Quiet $tc.Qmake @('-query', 'QT_VERSION')
    $verText = ($qv.Text -split "`n")[0].Trim()
    if ($qv.Exit -eq 0 -and $verText -eq '5.12.12') {
        Add-Result 'B2' 'qmake 版本（5.12.12）' 'PASS' "QT_VERSION=$verText"
    } elseif ($qv.Exit -eq 0 -and $verText -match '^5\.12\.') {
        Add-Result 'B2' 'qmake 版本（5.12.12）' 'WARN' "QT_VERSION=$verText" `
            '基线是 5.12.12。同系列补丁版通常可用，但 qml/Theme 与 qmllint 行为可能与基线不一致，请与团队确认后再用。'
    } else {
        Add-Result 'B2' 'qmake 版本（5.12.12）' 'FAIL' "QT_VERSION=$verText（退出码 $($qv.Exit)）" `
            "请安装 Qt 5.12.12 的 mingw73_64 套件，并用 -QtRoot 或 PLANMAP_QT_ROOT 指向它（当前指向 $($tc.QtRoot)）。"
    }

    # ---- B3 kit 类型：必须是 MinGW 版（win32-g++），不能是 MSVC ----
    $xs = Invoke-Quiet $tc.Qmake @('-query', 'QMAKE_XSPEC')
    $xsText = ($xs.Text -split "`n")[0].Trim()
    if ($xsText -eq 'win32-g++') {
        Add-Result 'B3' 'Qt kit 类型（MinGW / win32-g++）' 'PASS' "QMAKE_XSPEC=$xsText"
    } else {
        Add-Result 'B3' 'Qt kit 类型（MinGW / win32-g++）' 'FAIL' "QMAKE_XSPEC=$xsText" `
            "装错套件（例如选了 MSVC 版 Qt）。本项目依赖 MinGW 7.3 的 cc1plus 与 .dll.a 导入库，MSVC 版无法链接 FFmpeg 的 MinGW 库。请改装 5.12.12 mingw73_64。"
    }

    # ---- B4 g++ 版本 ----
    $gxx = Join-Path $tc.MingwBin 'g++.exe'
    if (-not (Test-Path -LiteralPath $gxx)) {
        Add-Result 'B4' 'MinGW g++（7.3.0）' 'FAIL' "缺少 $gxx" `
            'Qt 安装器的 Tools 组件里勾选 "MinGW 7.3.0 64-bit"，或用 -MingwRoot / PLANMAP_MINGW_ROOT 指向它。'
    } else {
        $gv = Invoke-Quiet $gxx @('-dumpversion')
        $gvText = ($gv.Text -split "`n")[0].Trim()
        if ($gv.Exit -eq 0 -and $gvText -match '^7\.3') {
            Add-Result 'B4' 'MinGW g++（7.3.0）' 'PASS' "g++ -dumpversion=$gvText"
        } elseif ($gv.Exit -eq 0 -and $gvText -match '^7\.') {
            Add-Result 'B4' 'MinGW g++（7.3.0）' 'WARN' "g++ -dumpversion=$gvText" `
                '基线是 7.3.0；7.x 其它小版本一般可用，但 ABI/运行库需与 Qt 包的 MinGW 一致，出问题优先换回 7.3.0。'
        } else {
            Add-Result 'B4' 'MinGW g++（7.3.0）' 'FAIL' "g++ -dumpversion=$gvText（退出码 $($gv.Exit)）" `
                "请安装 Qt 安装器里的 MinGW 7.3.0 64-bit。若命令行里能看到 g++ 但这里失败，通常是 MinGW 的 bin 没进 PATH（cc1plus 依赖同目录运行库 DLL）。"
        }
    }

    # ---- B5 mingw32-make ----
    if (Test-Path -LiteralPath $tc.Make) {
        Add-Result 'B5' 'mingw32-make' 'PASS' $tc.Make
    } else {
        Add-Result 'B5' 'mingw32-make' 'FAIL' "缺少 $($tc.Make)" `
            '同 B4：装 Qt 安装器的 MinGW 7.3.0 64-bit 组件。'
    }

    # ---- B6 windeployqt ----
    if (Test-Path -LiteralPath $tc.Windeployqt) {
        Add-Result 'B6' 'windeployqt（部署用）' 'PASS' $tc.Windeployqt
    } else {
        Add-Result 'B6' 'windeployqt（部署用）' 'FAIL' "缺少 $($tc.Windeployqt)" `
            'windeployqt 随 Qt 套件分发；缺失说明 Qt 安装不完整。没有它 tools\deploy.ps1 无法补齐 Qt 运行时（双击 exe 会以 0xC0000135 退出）。'
    }
}

# ============ C 依赖（复用 planmap_deps.pri 的结论） ============
Write-Host ''
Write-Host '── C 依赖（qmake -E 复用 planmap_deps.pri） ──────────────'

$depLines = @()
if ($tc) {
    $probe = Join-Path ([System.IO.Path]::GetTempPath()) ('planmap-env-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $probe | Out-Null
    try {
        $log = Join-Path $probe 'qmake.log'
        Push-Location $probe
        try {
            & $tc.Qmake '-E' (Join-Path $RepoRoot 'PlanMap/PlanMap.pro') *> $log
            $qmakeExit = $LASTEXITCODE
        } finally {
            Pop-Location
        }
        $depLines = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue)
        $deps = @(Read-PlanMapDepReport -Lines $depLines)
        if ($deps.Count -eq 0) {
            Add-Result 'C1' '依赖探测输出' 'FAIL' "qmake -E 退出码=$qmakeExit，但没有解析到 PLANMAP-DEP 行" `
                ("PlanMap\planmap_deps.pri 可能缺失或 .pro 未 include 它。qmake 输出前几行：`n" +
                 (($depLines | Select-Object -First 8) -join "`n"))
        } else {
            Add-Result 'C1' '依赖探测输出' 'PASS' ("qmake -E 退出码=$qmakeExit；" + (($deps | ForEach-Object { "$($_.Name)=$($_.Status)" }) -join ' '))
        }

        function Get-Dep([string]$Name) { return @($deps | Where-Object { $_.Name -eq $Name })[0] }

        # FFmpeg：可选依赖 —— 缺失只 WARN（除非 -RequireFFmpeg）
        $ff = Get-Dep 'FFMPEG'
        if (-not $ff) {
            Add-Result 'C2' 'FFmpeg（可选，视频解码）' 'WARN' '未得到 FFMPEG 探测结果' '见 C1。'
        } elseif ($ff.Status -eq 'OK') {
            Add-Result 'C2' 'FFmpeg（可选，视频解码）' 'PASS' $ff.Detail
        } elseif ($ff.Status -eq 'ERROR') {
            Add-Result 'C2' 'FFmpeg（可选，视频解码）' 'FAIL' $ff.Detail `
                '这是『半装』状态（有头无库），构建会在链接期炸。按 docs\env-setup.md 第 4 节把 include/lib/bin 三件凑齐，或把整个目录移走（= 明确不使用视频解码）。'
        } elseif ($RequireFFmpeg) {
            Add-Result 'C2' 'FFmpeg（可选，视频解码）' 'FAIL' $ff.Detail `
                '本次要求完整功能集（-RequireFFmpeg）：请安装 FFmpeg win64-shared 到 PlanMap\third_party\ffmpeg（见 docs\env-setup.md）。'
        } else {
            Add-Result 'C2' 'FFmpeg（可选，视频解码）' 'WARN' $ff.Detail `
                '不影响构建与测试，但视频无画面、测试少 4 项（AvDecoder 6→3、SrtReceiver 4→3；全量 232→228）。需要视频就按 docs\env-setup.md 第 4 节安装。'
        }

        # MAVLink：仓库自带，缺失 = checkout 不完整
        $mv = Get-Dep 'MAVLINK'
        if ($mv -and $mv.Status -eq 'OK') {
            Add-Result 'C3' 'MAVLink 头文件（仓库自带）' 'PASS' $mv.Detail
        } else {
            Add-Result 'C3' 'MAVLink 头文件（仓库自带）' 'FAIL' ($(if ($mv) { $mv.Detail } else { '未得到 MAVLINK 探测结果' })) `
                '头文件随仓库分发，缺失说明检出不完整。请重新拉取，或按 PlanMap\src\link\mavlink\README.md 用 tools\sync-mavlink-headers.ps1 同步。'
        }

        # QtSerialPort：属 Qt 安装内容，缺失只影响串口链路
        $sp = Get-Dep 'SERIALPORT'
        if ($sp -and $sp.Status -eq 'OK') {
            Add-Result 'C4' 'QtSerialPort（串口链路）' 'PASS' $sp.Detail
        } else {
            Add-Result 'C4' 'QtSerialPort（串口链路）' 'WARN' ($(if ($sp) { $sp.Detail } else { '未得到 SERIALPORT 探测结果' })) `
                'UDP 是主链路，不用串口可以继续。需要串口就装 Qt 的 QtSerialPort 组件（Qt 5.12 官方包默认自带）。'
        }

        # 平台
        $pf = Get-Dep 'PLATFORM'
        if ($pf) {
            Add-Result 'C5' '目标平台（win32）' 'WARN' $pf.Detail `
                '本工程只支持 Windows 目标（DWM 无边框、硬件解码路径）。请在 Windows 上构建。'
        } else {
            Add-Result 'C5' '目标平台（win32）' 'PASS' 'win32 目标'
        }
    } finally {
        Remove-Item -LiteralPath $probe -Recurse -Force -ErrorAction SilentlyContinue
    }
} else {
    Add-Result 'C1' '依赖探测输出' 'SKIP' '工具链不可用，跳过依赖探测'
}

# ============ D OpenSSL ============
Write-Host ''
Write-Host '── D OpenSSL（运行时必需，构建不依赖） ────────────────────'

$ossl = $OpenSslDir
if (-not $ossl -and $env:PLANMAP_OPENSSL_DIR) { $ossl = $env:PLANMAP_OPENSSL_DIR }
if (-not $ossl) {
    $repoOssl = Join-Path $RepoRoot 'PlanMap/third_party/openssl/bin'
    if (Test-Path -LiteralPath (Join-Path $repoOssl 'libssl-1_1-x64.dll')) { $ossl = $repoOssl }
}
$osslSource = if ($OpenSslDir) { '参数 -OpenSslDir' } elseif ($env:PLANMAP_OPENSSL_DIR) { '环境变量 PLANMAP_OPENSSL_DIR' } else { '仓库内 PlanMap\third_party\openssl\bin' }

$pair = @('libssl-1_1-x64.dll', 'libcrypto-1_1-x64.dll')
if (-not $ossl) {
    Add-Result 'D1' 'OpenSSL 1.1.1 目录' 'FAIL' '没有找到 OpenSSL DLL（参数/环境变量/仓库内目录均未命中）' `
        ("把 libssl-1_1-x64.dll 与 libcrypto-1_1-x64.dll 放到 PlanMap\third_party\openssl\bin\，或设置 `$env:PLANMAP_OPENSSL_DIR。" +
         "`n缺它们时构建仍成功，但应用启动后在线地图全白且无报错（详见 docs\env-setup.md 第 5 节）。")
} else {
    $missing = @($pair | Where-Object { -not (Test-Path -LiteralPath (Join-Path $ossl $_)) })
    if ($missing.Count -gt 0) {
        Add-Result 'D1' 'OpenSSL 1.1.1 目录' 'FAIL' "目录=$ossl（$osslSource），缺少：$($missing -join ', ')" `
            '两个 DLL 必须同版本配对（只用其中一个无效）。请从可信来源取 1.1.1h+ 的一对，不要用 1.0.2 的 libeay32/ssleay32。'
    } else {
        Add-Result 'D1' 'OpenSSL 1.1.1 目录' 'PASS' "目录=$ossl（$osslSource）"
        $vers = @()
        foreach ($n in $pair) {
            $v = ''
            try { $v = (Get-Item -LiteralPath (Join-Path $ossl $n)).VersionInfo.ProductVersion } catch { $v = '' }
            $vers += [pscustomobject]@{ Name = $n; Ver = $v }
        }
        $bad = @($vers | Where-Object { $_.Ver -notmatch '^1\.1\.1([a-z]?)$' })
        if ($bad.Count -gt 0) {
            Add-Result 'D2' 'OpenSSL 版本（>= 1.1.1h）' 'WARN' `
                (($vers | ForEach-Object { "$($_.Name)='$($_.Ver)'" }) -join '；') `
                ("读不到 1.1.1 系列版本号：若这不是官方构建，tools\deploy.ps1 会拒绝部署（它按版本号强校验）。" +
                 "`n请使用官方 OpenSSL 1.1.1w（1.1.1 系列最终版）并记录版本 + SHA256。")
        } else {
            $letters = @($vers | ForEach-Object { ([regex]::Match($_.Ver, '^1\.1\.1([a-z]?)$')).Groups[1].Value })
            $tooOld = @($letters | Where-Object { [string]::IsNullOrEmpty($_) -or $_ -lt 'h' })
            if ($tooOld.Count -gt 0) {
                Add-Result 'D2' 'OpenSSL 版本（>= 1.1.1h）' 'FAIL' `
                    (($vers | ForEach-Object { "$($_.Name)='$($_.Ver)'" }) -join '；') `
                    '早于 1.1.1h 的补丁版缺 CVE-2022-0778 等修复，而本项目用 TLS 拉远程瓦片，正落在攻击面上。请换 1.1.1h 及以上（基线 1.1.1w）。'
            } elseif (@($letters | Where-Object { $_ -ne 'w' }).Count -gt 0) {
                Add-Result 'D2' 'OpenSSL 版本（>= 1.1.1h）' 'WARN' `
                    (($vers | ForEach-Object { "$($_.Name)='$($_.Ver)'" }) -join '；') `
                    '开发基线是 1.1.1w（1.1.1 最终版）。当前版本可用，但请与团队说明来源与版本。'
            } else {
                Add-Result 'D2' 'OpenSSL 版本（>= 1.1.1h）' 'PASS' `
                    (($vers | ForEach-Object { "$($_.Name)='$($_.Ver)'" }) -join '；')
            }
        }
    }
}

# ============ E 资源一致性 ============
Write-Host ''
Write-Host '── E 资源一致性（qml.qrc ↔ qml 目录） ────────────────────'

$qrcPath = Join-Path $RepoRoot 'PlanMap/qml.qrc'
if (-not (Test-Path -LiteralPath $qrcPath)) {
    Add-Result 'E1' 'qml.qrc 存在' 'FAIL' "缺少 $qrcPath" '检出不完整，请重新拉取仓库。'
} else {
    $qrcText = Get-Content -LiteralPath $qrcPath -Raw
    $qrcFiles = @([regex]::Matches($qrcText, '<file>([^<]+)</file>') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    $pkgRoot = Join-Path $RepoRoot 'PlanMap'
    $fsFiles = @(Get-ChildItem -LiteralPath (Join-Path $pkgRoot 'qml') -Recurse -File |
                 ForEach-Object { ($_.FullName.Substring($pkgRoot.Length).TrimStart('\', '/') -replace '\\', '/') } |
                 Sort-Object -Unique)
    $missingFiles = @($qrcFiles | Where-Object { -not (Test-Path -LiteralPath (Join-Path $pkgRoot $_)) })
    $unregistered = @($fsFiles | Where-Object { $qrcFiles -notcontains $_ })

    if ($missingFiles.Count -eq 0) {
        Add-Result 'E1' 'qml.qrc 引用的文件都存在' 'PASS' "$($qrcFiles.Count) 项"
    } else {
        Add-Result 'E1' 'qml.qrc 引用的文件都存在' 'FAIL' "缺失：$($missingFiles -join ', ')" `
            'qrc 里有、磁盘上没有：要么文件被删了，要么检出不完整。运行时表现为"目录导入找不到类型"。'
    }
    if ($unregistered.Count -eq 0) {
        Add-Result 'E2' 'qml 目录下的文件都已登记到 qrc' 'PASS' "$($fsFiles.Count) 个文件"
    } else {
        Add-Result 'E2' 'qml 目录下的文件都已登记到 qrc' 'WARN' "未登记：$($unregistered -join ', ')" `
            'AGENTS.md 约定：新增 QML 组件必须同时登记 qml\components\qmldir 与 qml.qrc，并重跑 qmake。未登记的文件不会被打包，运行时"找不到类型"。'
    }
}

# ============ F 关键文件 ============
Write-Host ''
Write-Host '── F 关键文件 ────────────────────────────────────────────'

$need = @(
    'PlanMap/PlanMap.pro', 'PlanMap/tests/tests.pro', 'PlanMap/planmap_deps.pri', 'PlanMap/qml.qrc',
    'tools/common.ps1', 'tools/build.ps1', 'tools/run-tests.ps1', 'tools/deploy.ps1',
    'tools/qmllint.ps1', 'tools/gate.ps1', 'tools/verify-b1.ps1', 'tools/check-env.ps1',
    'docs/build-baseline.md', 'docs/env-setup.md'
)
$absent = @($need | Where-Object { -not (Test-Path -LiteralPath (Join-Path $RepoRoot $_)) })
if ($absent.Count -eq 0) {
    Add-Result 'F1' '构建/门禁脚本与工程文件齐备' 'PASS' "$($need.Count) 项"
} else {
    Add-Result 'F1' '构建/门禁脚本与工程文件齐备' 'FAIL' "缺少：$($absent -join ', ')" `
        '请确认在仓库根目录执行，且检出了全部文件（Git 大小写/换行设置不会导致缺文件，缺文件通常是检出中断）。'
}

# ============ 汇总 ============
$fails = @($results | Where-Object { $_.Status -eq 'FAIL' })
$warns = @($results | Where-Object { $_.Status -eq 'WARN' })
$passes = @($results | Where-Object { $_.Status -eq 'PASS' })
$skips = @($results | Where-Object { $_.Status -eq 'SKIP' })

Write-Host ''
Write-Host '=============================================================='
Write-Host (" 结果：PASS={0} WARN={1} FAIL={2} SKIP={3}" -f $passes.Count, $warns.Count, $fails.Count, $skips.Count)
if ($fails.Count -gt 0) {
    Write-Host ' 必须先处理 FAIL 项，否则构建/运行会出问题：'
    $fails | ForEach-Object { Write-Host "   · $($_.Id) $($_.Title)" }
}
if ($warns.Count -gt 0) {
    Write-Host ' WARN 项不阻塞，但会改变能力集（视频/串口/部署），请知悉：'
    $warns | ForEach-Object { Write-Host "   · $($_.Id) $($_.Title)" }
}
Write-Host (" 详细配置步骤：{0}" -f (Join-Path $RepoRoot 'docs/env-setup.md'))
Write-Host '=============================================================='

if ($JsonPath) {
    $payload = [pscustomobject]@{
        time        = (Get-Date -Format 'o')
        repoRoot    = $RepoRoot
        powershell  = $PSVersionTable.PSVersion.ToString()
        qtRoot      = if ($tc) { $tc.QtRoot } else { '' }
        mingwRoot   = if ($tc) { $tc.MingwRoot } else { '' }
        results     = $results
        summary     = [pscustomobject]@{ pass = $passes.Count; warn = $warns.Count; fail = $fails.Count; skip = $skips.Count }
    }
    $payload | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $JsonPath -Encoding utf8
    Write-Host " 机器可读结果：$JsonPath"
}

$exit = $fails.Count
if ($Strict) { $exit += $warns.Count }
exit $exit
