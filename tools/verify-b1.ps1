<#
.SYNOPSIS
    B1 改动的一键验证脚本：把这一批改动里"可以自动判定"的结论逐条断言，给出 PASS/FAIL 与退出码。

.DESCRIPTION
    **运行前提**
      1. Windows x64 + **pwsh 7**（PowerShell 5.1 会按 GBK 解析 UTF-8 脚本，必失败）；
      2. 已装 Qt 5.12.12 mingw73_64 与 MinGW 7.3.0，且能被以下任一方式找到：
         `-QtRoot/-MingwRoot` > `PLANMAP_QT_ROOT`/`PLANMAP_MINGW_ROOT` > `QTDIR` > 默认 `D:\Qt\...`；
      3. 不带 -SkipBuild/-SkipTests 时需要能正常构建：`third_party\ffmpeg` 建议就位
         （缺失也能跑，只是降级口径；要断言"功能集必须完整"就加 -RequireFFmpeg）；
      4. 在仓库根执行（脚本按自身位置推导仓库根）。

    **检查项**（每条打印 `[PASS]/[FAIL]`，FAIL 附原始输出片段）
      A 环境：pwsh 版本、仓库结构、工具链可解析
      B 静态：`-ldwmapi` 带 `win32:` 守卫；各脚本无硬编码 Qt 路径；OpenSSL 开发期兜底唯一且带告警
      C 资源：`PlanMap\qml.qrc` 登记集合 == `PlanMap\qml` 实际文件集合
      D 依赖矩阵：`qmake -E` 下应用与测试的依赖状态一致（SERIALPORT 除外）；`-RequireFFmpeg` 行为与状态相符
      E QML：`tools\qmllint.ps1` 全绿
      F 构建：`build-release\build-info.txt` 存在，依赖结论与 D 一致（-SkipBuild 可跳过）
      G 测试：`tools\run-tests.ps1` 退出码 0（-SkipTests 可跳过）

    **预期输出**：逐行 `[PASS]/[FAIL]`，末尾 `结果：PASS=n FAIL=m`；
    **通过判据**：退出码 0（= FAIL 数为 0）。

.EXAMPLE
    pwsh -NoProfile -File tools\verify-b1.ps1
    pwsh -NoProfile -File tools\verify-b1.ps1 -RequireFFmpeg
    pwsh -NoProfile -File tools\verify-b1.ps1 -SkipBuild -SkipTests
    pwsh -NoProfile -File tools\verify-b1.ps1 -QtRoot 'E:\Qt\5.12.12\mingw73_64'
#>
[CmdletBinding()]
param(
    [string]$QtRoot = '',
    [string]$MingwRoot = '',
    [switch]$SkipBuild,
    [switch]$SkipTests,
    [switch]$RequireFFmpeg
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$root = Split-Path -Parent $PSScriptRoot
$probeDir = Join-Path $root 'build-release/verify-b1'
New-Item -ItemType Directory -Force -Path $probeDir | Out-Null

$pass = 0
$fail = 0

function Check {
    param([string]$Title, [bool]$Ok, [string]$Detail = '')
    if ($Ok) {
        $script:pass++
        Write-Host "[PASS] $Title"
    } else {
        $script:fail++
        Write-Host "[FAIL] $Title"
        if ($Detail) {
            ($Detail -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 12 |
                ForEach-Object { Write-Host "       $_" }
        }
    }
}

function Read-Text([string]$Path) {
    if (Test-Path -LiteralPath $Path) { return (Get-Content -LiteralPath $Path -Raw) }
    return ''
}

function Get-DepStatusList([string[]]$Lines) {
    # 只取 "名字=状态"：两个工程的可执行文件与链接库个数本就不同，
    # 需要对齐的是"功能开没开"这件事。
    $pattern = 'PLANMAP-DEP\|([A-Za-z0-9_]+)\|(OK|DEGRADED|ERROR)\|'
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in $Lines) {
        $m = [regex]::Match([string]$l, $pattern)
        if ($m.Success) { $out.Add("$($m.Groups[1].Value)=$($m.Groups[2].Value)") }
    }
    return @($out | Sort-Object -Unique)
}

# 子脚本一律用子进程跑：退出码与输出互不污染，`exit` 也不会把本脚本带走。
$pwshExe = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
if (-not (Test-Path -LiteralPath $pwshExe)) { $pwshExe = 'pwsh' }

function Invoke-ChildScript {
    param([string]$Script, [string[]]$ScriptArgs, [string]$LogName)
    $log = Join-Path $probeDir $LogName
    & $pwshExe -NoProfile -File (Join-Path $PSScriptRoot $Script) @ScriptArgs *> $log
    return [pscustomobject]@{
        Exit = $LASTEXITCODE
        Log  = $log
        Text = (Read-Text $log)
    }
}

# ============ A 环境 ============
Write-Host '== A 环境 =='
Check 'A1 pwsh 主版本 >= 7' ($PSVersionTable.PSVersion.Major -ge 7) `
    "当前版本：$($PSVersionTable.PSVersion)；请用 pwsh 7 运行"

$required = @('PlanMap\PlanMap.pro', 'PlanMap\tests\tests.pro', 'PlanMap\planmap_deps.pri',
              'tools\common.ps1', 'tools\qmllint.ps1', 'tools\gate.ps1', 'tools\verify-b1.ps1',
              'PlanMap\qml.qrc', '.github\workflows\build-gate.yml')
$missing = @($required | Where-Object { -not (Test-Path -LiteralPath (Join-Path $root $_)) })
Check 'A2 仓库结构与新增文件齐备' ($missing.Count -eq 0) ("缺少：`n" + ($missing -join "`n"))

$toolchain = $null
$tcErr = ''
try {
    $toolchain = Resolve-PlanMapToolchain -QtRoot $QtRoot -MingwRoot $MingwRoot
} catch {
    $tcErr = "$_"
}
Check 'A3 工具链可解析（qmake / mingw32-make）' ($null -ne $toolchain) $tcErr
if ($null -eq $toolchain) {
    Write-Host ''
    Write-Host "结果：PASS=$pass FAIL=$fail（工具链不可用，后续检查无法继续）"
    exit 1
}
Use-PlanMapToolchain -Toolchain $toolchain
Write-Host "       Qt=$($toolchain.QtRoot)"
Write-Host "       MinGW=$($toolchain.MingwRoot)"

# ============ B 静态守卫 ============
Write-Host ''
Write-Host '== B 静态守卫 =='

$proText = Read-Text (Join-Path $root 'PlanMap/PlanMap.pro')
$guarded = [regex]::IsMatch($proText, '(?m)^\s*win32:\s*LIBS\s*\+=\s*-ldwmapi\s*$')
$bare = [regex]::IsMatch($proText, '(?m)^\s*LIBS\s*\+=\s*-ldwmapi\s*$')
Check 'B1 PlanMap.pro 的 -ldwmapi 带 win32: 守卫' ($guarded -and -not $bare) `
    '期望出现 "win32: LIBS += -ldwmapi"，且不存在裸 "LIBS += -ldwmapi"'

# 硬编码判据：形如  $Var = 'D:\Qt...'  的**赋值语句**（PowerShell 不处理反斜杠转义，
# 所以正则里写两个反斜杠表示"一个字面反斜杠"；文档注释里的示例路径不会被命中）
$hardPattern = "(?m)^\s*(?<var>\`$[A-Za-z]+)\s*=\s*'D:\\Qt[^']*'"
$strictScripts = @('tools\build.ps1', 'tools\run-tests.ps1', 'tools\deploy.ps1',
                   'tools\qmllint.ps1', 'tools\gate.ps1', 'tools\verify-b1.ps1')
$hard = @()
foreach ($s in $strictScripts) {
    foreach ($m in [regex]::Matches((Read-Text (Join-Path $root $s)), $hardPattern)) {
        $hard += "$s -> $($m.Groups['var'].Value) = 'D:\Qt...'"
    }
}
Check 'B2 各脚本无硬编码 Qt 路径（只允许 common.ps1 的兜底）' ($hard.Count -eq 0) ($hard -join "`n")

$commonHard = @([regex]::Matches((Read-Text (Join-Path $root 'tools/common.ps1')), $hardPattern))
Check 'B3 common.ps1 的 Qt/MinGW 兜底恰为 2 处（QtRoot + MingwRoot）' ($commonHard.Count -eq 2) `
    "实际 $($commonHard.Count) 处；兜底只应有 QtRoot 与 MingwRoot 两条"

$onlyDeploy = $true
# 注意：本脚本自身当然会提到这个路径（它就是判据），所以扫描列表里要排除自己。
foreach ($s in @('tools/build.ps1', 'tools/run-tests.ps1', 'tools/common.ps1', 'tools/qmllint.ps1', 'tools/gate.ps1', 'tools/deploy.ps1')) {
    if ((Read-Text (Join-Path $root $s)) -match 'BaiduNetdisk') { $onlyDeploy = $false }
}
Check 'B4 任何脚本都不得回落到网盘目录（OpenSSL 来源必须可复现）' $onlyDeploy `
    '发布产物必须能由仓库内容 + 显式参数复现；deploy.ps1 只允许 参数 > PLANMAP_OPENSSL_DIR > 仓库内 third_party\openssl\bin'

# 版本号单一来源：planmap_version.h 定义数字，PlanMap.rc 只引用宏
$verHeader = Join-Path $root 'PlanMap/planmap_version.h'
$rcText = Read-Text (Join-Path $root 'PlanMap/PlanMap.rc')
$verText = Get-PlanMapVersion -RepoRoot $root
$rcHasNumbers = [regex]::IsMatch($rcText, 'FILEVERSION\s+\d+\s*,\s*\d+')
Check 'B5 版本号单一来源（planmap_version.h + RC 引用宏，RC 内无数字）' `
    ((Test-Path -LiteralPath $verHeader) -and $verText -and ($rcText -match 'planmap_version\.h') -and (-not $rcHasNumbers)) `
    "版本头：$verHeader（解析值='$verText'）；RC 是否 include：$($rcText -match 'planmap_version\.h')；RC 是否写死数字：$rcHasNumbers"
Write-Host "       版本：$verText"

# ============ C 资源一致性 ============
Write-Host ''
Write-Host '== C 资源一致性 =='
$qrcText = Read-Text (Join-Path $root 'PlanMap/qml.qrc')
$qrcFiles = @([regex]::Matches($qrcText, '<file>([^<]+)</file>') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
$qmlRoot = Join-Path $root 'PlanMap'
$fsFiles = @(Get-ChildItem -LiteralPath (Join-Path $qmlRoot 'qml') -Recurse -File |
             ForEach-Object { ($_.FullName.Substring($qmlRoot.Length).TrimStart('\', '/') -replace '\\', '/') } |
             Sort-Object -Unique)
$onlyQrc = @($qrcFiles | Where-Object { $fsFiles -notcontains $_ })
$onlyFs = @($fsFiles | Where-Object { $qrcFiles -notcontains $_ })
Check "C1 qml.qrc 与 qml 目录一致（$($qrcFiles.Count) 项）" ($onlyQrc.Count -eq 0 -and $onlyFs.Count -eq 0) `
    ("qrc 有但文件不存在：" + ($onlyQrc -join ', ') + "`n文件存在但 qrc 未登记：" + ($onlyFs -join ', '))

# ============ D 依赖矩阵 ============
Write-Host ''
Write-Host '== D 依赖矩阵（qmake -E，不编译） =='
$appLog = Join-Path $probeDir 'qmake-app.log'
$testLog = Join-Path $probeDir 'qmake-tests.log'
Push-Location $probeDir
try {
    & $toolchain.Qmake '-E' (Join-Path $root 'PlanMap/PlanMap.pro') *> $appLog
    $appExit = $LASTEXITCODE
    & $toolchain.Qmake '-E' (Join-Path $root 'PlanMap/tests/tests.pro') *> $testLog
    $testExit = $LASTEXITCODE
} finally {
    Pop-Location
}
$appLines = @(Get-Content -LiteralPath $appLog -ErrorAction SilentlyContinue)
$testLines = @(Get-Content -LiteralPath $testLog -ErrorAction SilentlyContinue)
$appDeps = @(Get-DepStatusList $appLines)
$testDeps = @(Get-DepStatusList $testLines)

Check 'D1 PlanMap.pro 输出了依赖行' ($appDeps.Count -ge 3) `
    ("qmake 退出码=$appExit`n" + ($appLines | Select-Object -First 15 | Out-String))
Check 'D2 tests.pro 输出了依赖行' ($testDeps.Count -ge 3) `
    ("qmake 退出码=$testExit`n" + ($testLines | Select-Object -First 15 | Out-String))

# 比较时剔除两类"工程间本就应该不同"的条目：
#   SERIALPORT —— 只有应用工程带串口链路，测试工程不链 serialport；
#   PLATFORM   —— 平台判定只写在应用工程（非 win32 目标告警）。
function Test-SameProjectDeps([string[]]$A, [string[]]$B) {
    $filter = { $_ -notlike 'SERIALPORT=*' -and $_ -notlike 'PLATFORM=*' }
    $ja = (@($A | Where-Object $filter) -join ',')
    $jb = (@($B | Where-Object $filter) -join ',')
    return ($ja -eq $jb)
}

$appOnly = @($appDeps | Where-Object { ($_ -notlike 'SERIALPORT=*') -and ($_ -notlike 'PLATFORM=*') -and ($testDeps -notcontains $_) })
$testOnly = @($testDeps | Where-Object { ($_ -notlike 'PLATFORM=*') -and ($appDeps -notcontains $_) })
Check 'D3 应用与测试的依赖状态一致（SERIALPORT/PLATFORM 除外）' ($appOnly.Count -eq 0 -and $testOnly.Count -eq 0) `
    ("仅应用有：" + ($appOnly -join ', ') + "；仅测试有：" + ($testOnly -join ', '))
Write-Host ("       应用： " + ($appDeps -join ' '))
Write-Host ("       测试： " + ($testDeps -join ' '))

$ffState = @($appDeps | Where-Object { $_ -like 'FFMPEG=*' })[0]
if ($RequireFFmpeg) {
    $requireLog = Join-Path $probeDir 'qmake-app-require.log'
    $env:PLANMAP_REQUIRE_FFMPEG = '1'
    Push-Location $probeDir
    try { & $toolchain.Qmake '-E' (Join-Path $root 'PlanMap/PlanMap.pro') *> $requireLog; $requireExit = $LASTEXITCODE }
    finally { Pop-Location }
    Remove-Item Env:\PLANMAP_REQUIRE_FFMPEG -ErrorAction SilentlyContinue
    $expectOk = ($ffState -eq 'FFMPEG=OK')
    $ok = if ($expectOk) { $requireExit -eq 0 } else { $requireExit -ne 0 }
    Check 'D4 -RequireFFmpeg 的 qmake 结论与 FFmpeg 实际状态相符' $ok `
        ("FFmpeg 状态=$ffState，PLANMAP_REQUIRE_FFMPEG=1 时 qmake 退出码=$requireExit`n" +
         (Get-Content -LiteralPath $requireLog -ErrorAction SilentlyContinue | Select-Object -First 12 | Out-String))
} else {
    Write-Host '       （未加 -RequireFFmpeg，跳过 D4）'
}

# ============ E qmllint ============
Write-Host ''
Write-Host '== E QML 检查 =='
$lint = Invoke-ChildScript -Script 'qmllint.ps1' `
    -ScriptArgs @('-QtRoot', $toolchain.QtRoot, '-MingwRoot', $toolchain.MingwRoot) `
    -LogName 'qmllint.log'
$lintSummary = @($lint.Text -split "`r?`n" | Where-Object { $_ -match 'qmllint：|qmllint 通过|qmllint 失败' })
Check 'E1 qmllint 全绿（退出码 0）' ($lint.Exit -eq 0) `
    (@($lint.Text -split "`r?`n" | Where-Object { $_ -match '\[FAIL\]|qmllint 失败|找不到|Exception' }) -join "`n")
if ($lintSummary.Count -gt 0) { Write-Host ("       " + ($lintSummary -join ' ')) }

# ============ F 构建产物 ============
Write-Host ''
Write-Host '== F 构建产物 =='
if ($SkipBuild) {
    Write-Host '       （-SkipBuild，跳过）'
} else {
    $buildArgs = @('-Config', 'release', '-QtRoot', $toolchain.QtRoot, '-MingwRoot', $toolchain.MingwRoot)
    if ($RequireFFmpeg) { $buildArgs += '-RequireFFmpeg' }
    $b = Invoke-ChildScript -Script 'build.ps1' -ScriptArgs $buildArgs -LogName 'build.log'
    Check 'F1 构建成功（退出码 0）' ($b.Exit -eq 0) `
        (($b.Text -split "`r?`n") | Select-Object -Last 15 | Out-String)

    $infoPath = Join-Path $root 'build-release/build-info.txt'
    $infoText = Read-Text $infoPath
    Check 'F2 build-info.txt 已生成' (Test-Path -LiteralPath $infoPath) "期望路径：$infoPath"

    $infoDeps = @(Get-DepStatusList ($infoText -split "`r?`n"))
    Check 'F3 build-info 的依赖结论与 qmake -E 一致（功能集未漂移）' (Test-SameProjectDeps $infoDeps $appDeps) `
        ("build-info：" + ($infoDeps -join ' ') + "`nqmake -E ：" + ($appDeps -join ' '))
}

# ============ G 测试 ============
Write-Host ''
Write-Host '== G 测试 =='
if ($SkipTests) {
    Write-Host '       （-SkipTests，跳过）'
} else {
    $runArgs = @('-QtRoot', $toolchain.QtRoot, '-MingwRoot', $toolchain.MingwRoot)
    if ($RequireFFmpeg) { $runArgs += '-RequireFFmpeg' }
    $t = Invoke-ChildScript -Script 'run-tests.ps1' -ScriptArgs $runArgs -LogName 'tests-run.log'
    Check 'G1 全量测试通过（退出码 0 = 失败用例数）' ($t.Exit -eq 0) `
        (($t.Text -split "`r?`n") | Select-Object -Last 15 | Out-String)
}

Write-Host ''
Write-Host "结果：PASS=$pass FAIL=$fail"
if ($fail -gt 0) { exit $fail }
exit 0
