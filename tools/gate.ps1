<#
.SYNOPSIS
    B1 构建门禁：qmllint → 构建 → 全量测试，一条命令跑完并给出可判定的结论。

.DESCRIPTION
    门禁的意义是"失败可判定"，所以这里只做三件事，且每件事都以**子进程退出码**为准：

      1. tools\qmllint.ps1       QML 语法/绑定检查（退出码 = 失败文件数）
      2. tools\build.ps1         构建（qmake + mingw32-make；含依赖状态表 + build-info.txt）
      3. tools\run-tests.ps1     全新构建测试并运行（退出码 = 失败用例数）

    三步各自独立执行：前一步失败**不会**跳过后面两步 —— 一次跑完拿到完整画像，
    比"红了一条就停"更适合交接与 CI。

    依赖口径：默认允许降级（与本地开发一致）；加 -RequireFFmpeg 即变成
    "功能集必须完整"的发布口径（FFmpeg 缺失时 build 与 tests 都会失败）。

    产物（供归档/CI artifact）：
      build-release\gate-summary.txt   三步的退出码汇总
      build-release\gate-1-qmllint.log / gate-2-build.log / gate-3-tests.log
      build-release\build-info.txt     本次构建的依赖快照（B0 基线对照）
      build-tests\build-info.txt       测试工程（两个工程的依赖行必须一致）

.EXAMPLE
    pwsh -NoProfile -File tools\gate.ps1
    pwsh -NoProfile -File tools\gate.ps1 -RequireFFmpeg
    pwsh -NoProfile -File tools\gate.ps1 -SkipTests
    pwsh -NoProfile -File tools\gate.ps1 -QtRoot 'E:\Qt\5.12.12\mingw73_64'
#>
[CmdletBinding()]
param(
    [ValidateSet('release', 'debug')][string]$Config = 'release',
    [switch]$SkipLint,
    [switch]$SkipBuild,
    [switch]$SkipTests,
    [switch]$RequireFFmpeg,
    [string]$QtRoot = '',
    [string]$MingwRoot = ''
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$root = Split-Path -Parent $PSScriptRoot

# 先解析一次工具链：路径错了要立刻说清楚，而不是让三个子步骤各报一遍同样的错。
$toolchain = Resolve-PlanMapToolchain -QtRoot $QtRoot -MingwRoot $MingwRoot
Use-PlanMapToolchain -Toolchain $toolchain
Write-Host "B1 门禁：Qt=$($toolchain.QtRoot)  MinGW=$($toolchain.MingwRoot)  Config=$Config"
Write-Host ""

# 子进程用同一个 pwsh（Windows 上是 pwsh.exe）。用子进程而不是脚本内调用，
# 是为了让每步的退出码与输出互不污染，且与 CI 的行为完全一致。
$pwshExe = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
if (-not (Test-Path -LiteralPath $pwshExe)) { $pwshExe = 'pwsh' }

$outDir = Join-Path $root 'build-release'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$tcArgs = @('-QtRoot', $toolchain.QtRoot, '-MingwRoot', $toolchain.MingwRoot)
$steps = New-Object System.Collections.Generic.List[object]

function Invoke-GateStep {
    param(
        [string]$Name,
        [string]$Script,
        [string[]]$ScriptArgs,
        [string]$LogPath
    )

    Write-Host "── $Name ────────────────────────────────────────"
    & $pwshExe -NoProfile -File (Join-Path $PSScriptRoot $Script) @ScriptArgs *> $LogPath
    $code = $LASTEXITCODE
    $text = if (Test-Path -LiteralPath $LogPath) { Get-Content -LiteralPath $LogPath -Raw } else { '' }
    if ($text) { Write-Host ($text.TrimEnd()) }
    Write-Host ""
    $script:steps.Add([pscustomobject]@{
        Step    = $Name
        Exit    = $code
        Verdict = if ($code -eq 0) { 'PASS' } else { 'FAIL' }
        Log     = $LogPath
    })
}

if ($SkipLint) {
    Write-Host "── qmllint 已跳过（-SkipLint） ──"
    $steps.Add([pscustomobject]@{ Step = 'qmllint'; Exit = $null; Verdict = 'SKIP'; Log = '' })
} else {
    Invoke-GateStep -Name 'qmllint（QML 语法/绑定）' -Script 'qmllint.ps1' `
                    -ScriptArgs $tcArgs -LogPath (Join-Path $outDir 'gate-1-qmllint.log')
}

if ($SkipBuild) {
    Write-Host "── 构建已跳过（-SkipBuild） ──"
    $steps.Add([pscustomobject]@{ Step = 'build'; Exit = $null; Verdict = 'SKIP'; Log = '' })
} else {
    $buildArgs = @('-Config', $Config) + $tcArgs
    if ($RequireFFmpeg) { $buildArgs += '-RequireFFmpeg' }
    Invoke-GateStep -Name 'build（qmake + mingw32-make）' -Script 'build.ps1' `
                    -ScriptArgs $buildArgs -LogPath (Join-Path $outDir 'gate-2-build.log')
}

if ($SkipTests) {
    Write-Host "── 测试已跳过（-SkipTests） ──"
    $steps.Add([pscustomobject]@{ Step = 'tests'; Exit = $null; Verdict = 'SKIP'; Log = '' })
} else {
    $testArgs = @() + $tcArgs
    if ($RequireFFmpeg) { $testArgs += '-RequireFFmpeg' }
    Invoke-GateStep -Name 'tests（全新构建 + 运行）' -Script 'run-tests.ps1' `
                    -ScriptArgs $testArgs -LogPath (Join-Path $outDir 'gate-3-tests.log')
}

# ---- 汇总 ----
$failed = @($steps | Where-Object { $_.Verdict -eq 'FAIL' })

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add('# PlanMap B1 门禁汇总（自动生成）')
$summary.Add("time   = $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')")
$summary.Add("config = $Config")
$summary.Add("requireFFmpeg = $([bool]$RequireFFmpeg)")
$summary.Add("qt     = $($toolchain.QtRoot)")
$summary.Add("mingw  = $($toolchain.MingwRoot)")
$summary.Add('')
foreach ($s in $steps) {
    $summary.Add(("{0,-8} {1,-12} exit={2}  log={3}" -f $s.Verdict, $s.Step.Substring(0, [Math]::Min(12, $s.Step.Length)), $s.Exit, $s.Log))
}

$summaryPath = Join-Path $outDir 'gate-summary.txt'
Set-Content -LiteralPath $summaryPath -Value $summary -Encoding utf8

foreach ($s in $steps) {
    Write-Host ("{0,-8} {1}（exit={2}）" -f $s.Verdict, $s.Step, $s.Exit)
}
Write-Host ""
Write-Host "门禁汇总：$summaryPath"

if ($failed.Count -gt 0) {
    Write-Host "B1 门禁未通过：$($failed.Count) 步失败"
    exit $failed.Count
}
Write-Host "B1 门禁通过"
exit 0
