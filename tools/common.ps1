<#
.SYNOPSIS
    PlanMap 构建脚本的共享工具（由 build.ps1 / deploy.ps1 / run-tests.ps1 dot-source）。

.DESCRIPTION
    这里只放"三个脚本必须一致"的两件事，别把业务逻辑塞进来：

    1. 工具链解析 Resolve-PlanMapToolchain
       改造前三份脚本各自硬编码 `D:\Qt\5.12.12\mingw73_64\bin` 与
       `D:\Qt\Tools\mingw730_64\bin`，换台机器/换个 Qt 安装目录就要同时改三处，
       漏改的症状是"脚本第一道检查抛 缺少工具链目录"或者更糟——MinGW 没进 PATH，
       g++ 以「退出码 1 + 零输出」静默失败（cc1plus 依赖同目录运行库 DLL）。
       现在的优先级（高 → 低）：
         1) 脚本参数 -QtRoot / -MingwRoot
         2) 环境变量 PLANMAP_QT_ROOT / PLANMAP_MINGW_ROOT
         3) 环境变量 QTDIR（长期存在的 Qt 约定）
         4) 由 QtRoot 推导同级 Tools\mingw*（Qt 安装器默认布局）
         5) 历史默认 D:\Qt\5.12.12\mingw73_64 与 D:\Qt\Tools\mingw730_64
       一条都没命中时抛错，错误信息里列出所有尝试过的路径与设置方法。

    2. qmake 调用与依赖报告 Invoke-PlanMapQmake / Read-PlanMapDepReport
       qmake 会打印 `PLANMAP-DEP|名字|状态|细节`（见 PlanMap/planmap_deps.pri）。
       这里负责：捕获输出 → 解析成对象 → 汇总打印 → 落盘 build-info.txt。
       build-info.txt 是 B0 基线证据：同一 commit 在同一机器上重建，依赖行必须一致；
       不一致就说明功能集发生了漂移（缺 FFmpeg 时测试会少 3 项）。

.NOTES
    必须在 pwsh 7 下运行（PowerShell 5.1 会按 GBK 解析 UTF-8 脚本）。
#>

function Resolve-PlanMapToolchain {
    <#
    .SYNOPSIS
        解析 Qt / MinGW 工具链目录，返回可复用的对象。
    .PARAMETER QtRoot
        Qt kit 根目录（含 bin\qmake.exe），例如 D:\Qt\5.12.12\mingw73_64。
    .PARAMETER MingwRoot
        MinGW 根目录（含 bin\mingw32-make.exe），例如 D:\Qt\Tools\mingw730_64。
    #>
    [CmdletBinding()]
    param(
        [string]$QtRoot = '',
        [string]$MingwRoot = ''
    )

    $tried = New-Object System.Collections.Generic.List[string]
    $qtSource = '参数 -QtRoot'
    $mingwSource = '参数 -MingwRoot'

    # ---- Qt kit 根目录 ----
    if ($QtRoot) {
        $tried.Add("参数 -QtRoot = $QtRoot")
    } elseif ($env:PLANMAP_QT_ROOT) {
        $QtRoot = $env:PLANMAP_QT_ROOT
        $qtSource = '环境变量 PLANMAP_QT_ROOT'
        $tried.Add("环境变量 PLANMAP_QT_ROOT = $QtRoot")
    } elseif ($env:QTDIR) {
        $QtRoot = $env:QTDIR
        $qtSource = '环境变量 QTDIR'
        $tried.Add("环境变量 QTDIR = $QtRoot")
    } else {
        $QtRoot = 'D:\Qt\5.12.12\mingw73_64'
        $qtSource = '历史默认路径'
        $tried.Add("历史默认 = $QtRoot")
    }

    $qtBin = Join-Path $QtRoot 'bin'
    $qmake = Join-Path $qtBin 'qmake.exe'
    if (-not (Test-Path -LiteralPath $qmake)) {
        throw @"
找不到 qmake.exe：$qmake
请用以下任一方式指定 Qt 5.12.12 mingw73_64 的安装位置（该目录下应有 bin\qmake.exe）：
  · 脚本参数： -QtRoot 'D:\Qt\5.12.12\mingw73_64'
  · 环境变量： PLANMAP_QT_ROOT=D:\Qt\5.12.12\mingw73_64
  · 或设置 QTDIR 指向同一目录
本次尝试过的来源： $($tried -join ' | ')
"@
    }

    # ---- MinGW 根目录 ----
    if ($MingwRoot) {
        $tried.Add("参数 -MingwRoot = $MingwRoot")
    } elseif ($env:PLANMAP_MINGW_ROOT) {
        $MingwRoot = $env:PLANMAP_MINGW_ROOT
        $mingwSource = '环境变量 PLANMAP_MINGW_ROOT'
        $tried.Add("环境变量 PLANMAP_MINGW_ROOT = $MingwRoot")
    } else {
        # Qt 安装器默认布局：<QtBase>\5.12.12\mingw73_64 与 <QtBase>\Tools\mingw730_64 同级
        $derived = Join-Path (Join-Path (Split-Path -Parent (Split-Path -Parent $QtRoot)) 'Tools') 'mingw730_64'
        if (Test-Path -LiteralPath (Join-Path (Join-Path $derived 'bin') 'mingw32-make.exe')) {
            $MingwRoot = $derived
            $mingwSource = '由 QtRoot 推导（<QtBase>\Tools\mingw730_64）'
            $tried.Add("由 QtRoot 推导 = $MingwRoot")
        } else {
            $MingwRoot = 'D:\Qt\Tools\mingw730_64'
            $mingwSource = '历史默认路径'
            $tried.Add("历史默认 = $MingwRoot")
        }
    }

    $mingwBin = Join-Path $MingwRoot 'bin'
    $make = Join-Path $mingwBin 'mingw32-make.exe'
    if (-not (Test-Path -LiteralPath $make)) {
        throw @"
找不到 mingw32-make.exe：$make
请用以下任一方式指定 MinGW 7.3.0 64-bit 的安装位置（该目录下应有 bin\mingw32-make.exe）：
  · 脚本参数： -MingwRoot 'D:\Qt\Tools\mingw730_64'
  · 环境变量： PLANMAP_MINGW_ROOT=D:\Qt\Tools\mingw730_64
本次尝试过的来源： $($tried -join ' | ')
"@
    }

    [pscustomobject]@{
        QtRoot      = $QtRoot
        QtBin       = $qtBin
        QtSource    = $qtSource
        Qmake       = $qmake
        Windeployqt = (Join-Path $qtBin 'windeployqt.exe')
        MingwRoot   = $MingwRoot
        MingwBin    = $mingwBin
        MingwSource = $mingwSource
        Make        = $make
    }
}

function Use-PlanMapToolchain {
    <#
    .SYNOPSIS
        把 MinGW 与 Qt 的 bin 放到 PATH 最前（MinGW 必须在 Qt 之前）。
    .DESCRIPTION
        这一步不是可选项：MinGW 的 cc1plus.exe 依赖同目录下的运行库 DLL，
        缺了它 g++ 会以「退出码 1 + 零输出」静默失败，看起来像代码有错。
        另外测试 exe 运行期也要能从 PATH 找到 Qt5Core.dll。
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Toolchain)

    $env:PATH = "$($Toolchain.MingwBin);$($Toolchain.QtBin);$env:PATH"
}

function Read-PlanMapDepReport {
    <#
    .SYNOPSIS
        从 qmake 输出里解析 `PLANMAP-DEP|名字|状态|细节` 行。
    .DESCRIPTION
        返回对象的 Name / Status / Detail。Status 只有 OK / DEGRADED / ERROR 三种。
        qmake 的 message()/warning() 会加 "Project MESSAGE: " / "Project WARNING: " 前缀，
        所以这里按子串匹配而不是整行匹配。
    #>
    [CmdletBinding()]
    param([string[]]$Lines = @())

    $pattern = 'PLANMAP-DEP\|([A-Za-z0-9_]+)\|(OK|DEGRADED|ERROR)\|(.*?)\s*$'
    $deps = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($line in $Lines) {
        if ($null -eq $line) { continue }
        $m = [regex]::Match([string]$line, $pattern)
        if (-not $m.Success) { continue }
        $name = $m.Groups[1].Value
        # Windows 上 qmake 默认 debug_and_release，会把同一个工程评估两遍，
        # 依赖行因此重复出现；按名字只保留第一条（结论相同，重复只会让汇总变吵）。
        if ($seen.ContainsKey($name)) { continue }
        $seen[$name] = $true
        $deps.Add([pscustomobject]@{
            Name   = $name
            Status = $m.Groups[2].Value
            Detail = $m.Groups[3].Value
        })
    }
    return $deps.ToArray()
}

function Write-PlanMapDepSummary {
    <#
    .SYNOPSIS
        打印依赖状态汇总；有 DEGRADED/ERROR 时额外给出结论行。
    #>
    [CmdletBinding()]
    param([object[]]$Deps = @())

    if (-not $Deps -or $Deps.Count -eq 0) {
        Write-Host '依赖状态：qmake 没有输出 PLANMAP-DEP 行（.pro 未 include planmap_deps.pri？）'
        return
    }

    Write-Host '依赖状态（planmap_deps.pri 探测结果）：'
    foreach ($d in $Deps) {
        $tag = switch ($d.Status) {
            'OK'       { '[  OK  ]' }
            'DEGRADED' { '[降级中]' }
            'ERROR'    { '[ 错误 ]' }
            default    { '[  ??  ]' }
        }
        Write-Host ("  {0} {1,-10} {2}" -f $tag, $d.Name, $d.Detail)
    }

    $degraded = @($Deps | Where-Object { $_.Status -eq 'DEGRADED' })
    if ($degraded.Count -gt 0) {
        Write-Host ("  注意：{0} 项依赖降级，本次构建的功能集小于完整功能集；" -f $degraded.Count)
        Write-Host '        测试用例数会随之减少（FFmpeg 缺失时 AvDecoder 6→3、SrtReceiver 4→3，全量 232→228）。'
    }
}

function Get-PlanMapVersion {
    <#
    .SYNOPSIS
        读取 PlanMap 的版本号（唯一来源：PlanMap\planmap_version.h）。
    .DESCRIPTION
        只读三行 #define，不引入任何构建命令；解析失败返回空串，由调用方决定是否报错
        （build-info 里缺版本只是信息不全，不应让构建失败；tools\version.ps1 才做严格校验）。
    #>
    [CmdletBinding()]
    param([string]$RepoRoot = '')

    if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
    $header = Join-Path $RepoRoot 'PlanMap/planmap_version.h'
    if (-not (Test-Path -LiteralPath $header)) { return '' }
    $text = Get-Content -LiteralPath $header -Raw
    $get = {
        param($name)
        $m = [regex]::Match($text, "(?m)^\s*#define\s+$name\s+(\d+)\s*$")
        if ($m.Success) { return $m.Groups[1].Value }
        return $null
    }
    $ma = & $get 'PLANMAP_VERSION_MAJOR'
    $mi = & $get 'PLANMAP_VERSION_MINOR'
    $pa = & $get 'PLANMAP_VERSION_PATCH'
    if ($null -eq $ma -or $null -eq $mi -or $null -eq $pa) { return '' }
    return "$ma.$mi.$pa"
}

function Write-PlanMapBuildInfo {
    <#
    .SYNOPSIS
        把本次构建的依赖快照写成 build-info.txt（B0 基线证据）。
    .DESCRIPTION
        记录时间、git commit、qmake 版本、工具链目录、依赖行。
        同一 commit 在同一机器重建时，除了时间戳外这些行必须逐字一致。
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Toolchain,
        [string]$ProFile = '',
        [string]$Config = '',
        [object[]]$Deps = @(),
        [string]$QmakeVersion = ''
    )

    $repoRoot = Split-Path -Parent $PSScriptRoot
    $commit = ''
    try {
        $commit = (& git -C $repoRoot rev-parse --short HEAD 2>$null)
        $dirty = (& git -C $repoRoot status --porcelain 2>$null)
        if ($dirty) { $commit = "$commit (dirty)" }
    } catch {
        $commit = '(git unavailable)'
    }

    if (-not $QmakeVersion) {
        try {
            # qmake -query 只读安装信息，不碰工程文件
            $QmakeVersion = (& $Toolchain.Qmake -query QT_VERSION 2>$null | Select-Object -First 1)
        } catch {
            $QmakeVersion = '(unknown)'
        }
        if (-not $QmakeVersion) { $QmakeVersion = '(unknown)' }
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# PlanMap build-info —— 自动生成，勿手改（B0 基线证据）')
    $lines.Add('# 用途：同一 commit 重建时比对这些行，确认功能集没有漂移。')
    $lines.Add("time        = $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')")
    $lines.Add("commit      = $commit")
    $lines.Add("version     = $(Get-PlanMapVersion -RepoRoot $repoRoot)")
    $lines.Add("project     = $ProFile")
    $lines.Add("config      = $Config")
    $lines.Add("qmake       = $QmakeVersion")
    $lines.Add("qt-root     = $($Toolchain.QtRoot)")
    $lines.Add("mingw-root  = $($Toolchain.MingwRoot)")
    $lines.Add('')
    $lines.Add('# 依赖快照（OK / DEGRADED / ERROR 见 planmap_deps.pri）')
    foreach ($d in @($Deps)) {
        $lines.Add(("PLANMAP-DEP|{0}|{1}|{2}" -f $d.Name, $d.Status, $d.Detail))
    }

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    Set-Content -LiteralPath $Path -Value $lines -Encoding utf8
}

function Invoke-PlanMapQmake {
    <#
    .SYNOPSIS
        跑一次 qmake，捕获输出（落盘 qmake.log），返回依赖解析结果。
    .DESCRIPTION
        输出走文件重定向而不是 `2>&1`：$ErrorActionPreference='Stop' 下把原生程序的
        stderr 合并进管线，在某些 PowerShell 版本里会抛 NativeCommandError，
        把"依赖降级告警"变成脚本崩溃——那正是最需要看清楚的告警。
    .PARAMETER RequireFFmpeg
        置 1 时把 PLANMAP_REQUIRE_FFMPEG 传给 qmake：FFmpeg 缺失即让 qmake error()。
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Toolchain,
        [Parameter(Mandatory)][string]$ProFile,
        [Parameter(Mandatory)][string]$WorkDir,
        [string[]]$ExtraArgs = @(),
        [switch]$RequireFFmpeg
    )

    if (-not (Test-Path -LiteralPath $WorkDir)) {
        New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    }
    $logPath = Join-Path $WorkDir 'qmake.log'

    if ($RequireFFmpeg) { $env:PLANMAP_REQUIRE_FFMPEG = '1' }

    $qmakeArgs = @($ProFile) + $ExtraArgs
    Push-Location $WorkDir
    try {
        & $Toolchain.Qmake @qmakeArgs *> $logPath
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
    }

    $logLines = @()
    if (Test-Path -LiteralPath $logPath) {
        $logLines = @(Get-Content -LiteralPath $logPath)
    }
    $deps = @(Read-PlanMapDepReport -Lines $logLines)

    [pscustomobject]@{
        ExitCode   = $code
        LogPath    = $logPath
        Output     = $logLines
        Deps       = $deps
        QmakeExe   = $Toolchain.Qmake
        ProFile    = $ProFile
    }
}
