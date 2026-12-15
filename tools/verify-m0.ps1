<#
.SYNOPSIS
    M0 测试重构验收脚本（用例拆分 + 负向守卫全库扫描 + 计数参数化）。

.DESCRIPTION
    两层验收，先静态后动态：

      第一层（不依赖 Qt，秒级）：直接读 tests\tst_mapqml.cpp / .h 做结构自检——
        断言形态计数、守卫宏与计数表规模、mainSrc 残留、头/源函数集合一致、
        lineage 登记区是否包含 main.qml。这一层能在没装 Qt 的机器上先挡住
        "生成器跑歪了"的低级错误。

      第二层（需要 Qt 5.12 + MinGW）：全新构建 planmap_tests，跑全量，再逐类
        用 -o 落盘取 Totals（本环境 stdout 会被吞，只能落盘），最后核对失败数。
        构建目录用 build-tests-m0，不碰已有 build-tests。

    预期输出（样例）：
        [1/5] 环境检查 ............ OK
        [2/5] 静态自检 ............ OK（断言 685 / 守卫 32 / 计数 28 / 函数 91）
        [3/5] 构建 ................ OK
        [4/5] 全量运行 ............ exit=0
        [5/5] 逐类 Totals ......... 16 类，failed=0
        ============================================
        M0 验收：PASS

    通过判据（全部满足才算 PASS）：
        1) 静态自检所有项为 OK；
        2) 全量运行的进程退出码为 0；
        3) 逐类 Totals 里每一类的 failed 均为 0；
        4) TestMapQml 的 Totals 项数与静态推导值一致（默认 119；不一致只告警，
           因为 QtTest 的 Totals 会把数据驱动行算成独立项，口径以首次实测为准）。

.PARAMETER Incremental
    复用 build-tests-m0 已有目标文件（默认全新构建，避免陈旧 qrc 造成假绿）。

.PARAMETER NegativeControl
    额外做一次"守卫有效性"反向验证：临时往一个组件里塞入禁用字面量，重建后
    期望测试变红，然后还原文件。默认关闭（会多一次构建 + 一次运行，约 30 秒）。

.PARAMETER QtBin
    Qt 的 bin 目录，默认 D:\Qt\5.12.12\mingw73_64\bin。

.PARAMETER MingwBin
    MinGW 的 bin 目录，默认 D:\Qt\Tools\mingw730_64\bin。

.EXAMPLE
    pwsh -NoProfile -File tools\verify-m0.ps1

.EXAMPLE
    pwsh -NoProfile -File tools\verify-m0.ps1 -Incremental -NegativeControl
#>
[CmdletBinding()]
param(
    [switch]$Incremental,
    [switch]$NegativeControl,
    [string]$QtBin    = 'D:\Qt\5.12.12\mingw73_64\bin',
    [string]$MingwBin = 'D:\Qt\Tools\mingw730_64\bin'
)

$ErrorActionPreference = 'Stop'
$script:Failures = New-Object System.Collections.Generic.List[string]

function Step($n, $text) { Write-Host ("[{0}/5] {1} " -f $n, $text) -NoNewline }
function Ok($detail = 'OK') { Write-Host $detail -ForegroundColor Green }
function Bad($detail) {
    Write-Host $detail -ForegroundColor Red
    $script:Failures.Add($detail)
}

function Get-Totals($path) {
    # QtTest 输出行形如：Totals: 119 passed, 0 failed, 0 skipped, 0 blacklisted
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $line = Select-String -LiteralPath $path -Pattern '^Totals:\s*(.+)$' |
            Select-Object -Last 1
    if (-not $line) { return $null }
    $text = $line.Matches[0].Groups[1].Value
    $passed = 0; $failed = 0; $skipped = 0
    if ($text -match '(\d+)\s+passed')  { $passed  = [int]$Matches[1] }
    if ($text -match '(\d+)\s+failed')  { $failed  = [int]$Matches[1] }
    if ($text -match '(\d+)\s+skipped') { $skipped = [int]$Matches[1] }
    [pscustomobject]@{ Passed = $passed; Failed = $failed; Skipped = $skipped; Raw = $text }
}

Write-Host '=== M0 测试重构验收 ===' -ForegroundColor Cyan
Write-Host ("仓库：{0}" -f (Split-Path -Parent $PSScriptRoot))

# ---------------------------------------------------------------- 1. 环境检查
Step 1 '环境检查'
$problems = @()
if ($PSVersionTable.PSVersion.Major -lt 7) { $problems += '需要 pwsh 7（PowerShell 5.1 按 GBK 读 UTF-8 脚本会解析失败）' }
if (-not (Test-Path -LiteralPath $QtBin))    { $problems += "缺少 Qt bin 目录：$QtBin" }
if (-not (Test-Path -LiteralPath $MingwBin)) { $problems += "缺少 MinGW bin 目录：$MingwBin" }

$root  = Split-Path -Parent $PSScriptRoot
$pro   = Join-Path $root 'PlanMap\tests\tests.pro'
$cpp   = Join-Path $root 'PlanMap\tests\tst_mapqml.cpp'
$hdr   = Join-Path $root 'PlanMap\tests\tst_mapqml.h'
foreach ($f in @($pro, $cpp, $hdr)) {
    if (-not (Test-Path -LiteralPath $f)) { $problems += "缺少文件：$f" }
}
if ($problems.Count -gt 0) {
    Bad ''
    $problems | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    Write-Host "M0 验收：FAIL（环境未就绪）" -ForegroundColor Red
    exit 1
}
Ok 'OK'

# ---------------------------------------------------------------- 2. 静态自检
Step 2 '静态自检'
$src = Get-Content -LiteralPath $cpp -Raw -Encoding UTF8
$hdrSrc = Get-Content -LiteralPath $hdr -Raw -Encoding UTF8

$guardCount  = ([regex]::Matches($src, 'PLANMAP_NO_OCCURRENCE\(QStringLiteral')).Count
$assertCount = ([regex]::Matches($src, 'QVERIFY2?\(')).Count
if ($guardCount -gt 0) { $assertCount -= 1 }   # 守卫宏体内那一处 QVERIFY2 不算断言
$rowCount    = ([regex]::Matches($src, '\{\s*"(?:[^"\\]|\\.)*"\s*,\s*-?\d+\s*,\s*-?\d+\s*\}')).Count
$defCount    = ([regex]::Matches($src, 'void TestMapQml::\w+\(\)')).Count
$declCount   = ([regex]::Matches($hdrSrc, '(?m)^\s+void \w+\(')).Count

$staticProblems = @()
if ($src -match 'mainSrc\.') {
    $staticProblems += '仍残留 mainSrc. 变量名（拆分后统一为 source）'
}
if ($guardCount -lt 30) {
    $staticProblems += "守卫宏只有 $guardCount 处，期望 >= 30"
}
if ($rowCount -lt 25) {
    $staticProblems += "计数表只有 $rowCount 行，期望 >= 25"
}
if ($defCount -ne $declCount) {
    $staticProblems += "定义 $defCount 个 / 声明 $declCount 个，不一致"
}
if ($src -notmatch 'paths\s*<<\s*QStringLiteral\(":/qml/main\.qml"\)') {
    $staticProblems += 'mainLineagePaths() 未包含 main.qml'
}
if ($src -notmatch 'QDirIterator') {
    $staticProblems += '缺少 QDirIterator（全库扫描无法枚举文件）'
}
if ($src -notmatch 'void TestMapQml::sourceScannerContract') {
    $staticProblems += '缺少 sourceScannerContract（扫描器自检）'
}

if ($staticProblems.Count -gt 0) {
    Bad ''
    $staticProblems | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    Write-Host "M0 验收：FAIL（静态自检）" -ForegroundColor Red
    exit 1
}
Ok ("OK（断言 {0} / 守卫 {1} / 计数 {2} / 函数 {3}）" -f $assertCount, $guardCount, $rowCount, $defCount)

# ---------------------------------------------------------------- 3. 构建
Step 3 '构建'
$env:PATH = "$MingwBin;$QtBin;$env:PATH"
$build = Join-Path $root 'build-tests-m0'
if (-not $Incremental -and (Test-Path -LiteralPath $build)) {
    Remove-Item -LiteralPath $build -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $build | Out-Null
try {
    Push-Location $build
    & qmake.exe $pro | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "qmake 失败（退出码 $LASTEXITCODE）" }
    & mingw32-make.exe "-j$([Environment]::ProcessorCount)" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "make 失败（退出码 $LASTEXITCODE）" }
} catch {
    Bad ''
    Write-Host ("      " + $_.Exception.Message) -ForegroundColor Red
    Write-Host '提示：手工拷入的 ffmpeg DLL 在全新构建后会被清掉，需从 PlanMap\third_party\ffmpeg\bin 重拷 7 个 DLL。' -ForegroundColor Yellow
    Write-Host "M0 验收：FAIL（构建）" -ForegroundColor Red
    exit 1
} finally {
    Pop-Location
}
$exe = Join-Path $build 'release\planmap_tests.exe'
if (-not (Test-Path -LiteralPath $exe)) {
    Bad ''
    Write-Host "      找不到 $exe" -ForegroundColor Red
    Write-Host "M0 验收：FAIL（构建产物缺失）" -ForegroundColor Red
    exit 1
}
Ok 'OK'

# ---------------------------------------------------------------- 4. 全量运行
Step 4 '全量运行'
Remove-Item Env:\PLANMAP_TEST_CLASS -ErrorAction SilentlyContinue
$results = Join-Path $root 'build-tests-m0\results'
New-Item -ItemType Directory -Force -Path $results | Out-Null
$fullTxt = Join-Path $results 'all.txt'
& $exe -o "$fullTxt,txt" | Out-Null
$fullExit = $LASTEXITCODE
if ($fullExit -eq 0) { Ok 'exit=0' } else { Bad "exit=$fullExit（失败数按位或，非 0 即失败）" }

# ---------------------------------------------------------------- 5. 逐类 Totals
Step 5 '逐类 Totals'
$classes = @(
    'TestSmoke', 'TestMavlinkLink', 'TestVehicleState', 'TestVehicleRegistry',
    'TestMapQml', 'TestFlightControl', 'TestMissionControl', 'TestParameterControl',
    'TestTileDownloader', 'TestChartExporter', 'TestRtspClient', 'TestRtpSession',
    'TestRtpDepacketizer', 'TestAvDecoder', 'TestVideoController', 'TestSrtReceiver'
)
$totalFailed = 0
$rows = @()
foreach ($c in $classes) {
    $env:PLANMAP_TEST_CLASS = $c
    $file = Join-Path $results ("{0}.txt" -f $c)
    & $exe -o "$file,txt" | Out-Null
    $t = Get-Totals $file
    if ($null -eq $t) {
        $rows += [pscustomobject]@{ Class = $c; Passed = 0; Failed = 0; Skipped = 0; Note = '没有 Totals（进程可能崩溃）' }
        $totalFailed += 1
        continue
    }
    $totalFailed += $t.Failed
    $rows += [pscustomobject]@{ Class = $c; Passed = $t.Passed; Failed = $t.Failed; Skipped = $t.Skipped; Note = '' }
}
Remove-Item Env:\PLANMAP_TEST_CLASS -ErrorAction SilentlyContinue
$rows | Format-Table -AutoSize | Out-String | Write-Host

$mapRow = $rows | Where-Object { $_.Class -eq 'TestMapQml' }
$expectedMapItems = 119   # 89 普通用例 + 28 数据行 + initTestCase/cleanupTestCase
if ($mapRow -and $mapRow.Passed -ne $expectedMapItems) {
    Write-Host ("      [告警] TestMapQml 项数 {0}，静态推导预期 {1}（口径以实测为准，若稳定可更新本脚本）"
                -f $mapRow.Passed, $expectedMapItems) -ForegroundColor Yellow
}
if ($totalFailed -eq 0) { Ok ("{0} 类 / failed=0" -f $classes.Count) }
else { Bad ("{0} 类 / failed={1}" -f $classes.Count, $totalFailed) }

# ------------------------------------------------- 6.（可选）守卫有效性反向验证
if ($NegativeControl) {
    Write-Host ''
    Write-Host '[附加] 守卫有效性反向验证' -NoNewline
    $probe = Join-Path $root 'PlanMap\qml\components\ThemeComboBox.qml'
    $backup = "$probe.m0bak"
    try {
        Copy-Item -LiteralPath $probe -Destination $backup -Force
        Add-Content -LiteralPath $probe -Value "`n// M0 negative control`n// spacing: 6" -Encoding UTF8
        Push-Location $build
        & mingw32-make.exe "-j$([Environment]::ProcessorCount)" | Out-Null
        Pop-Location
        & $exe -o "$results\negative-control.txt,txt" | Out-Null
        $negExit = $LASTEXITCODE
        if ($negExit -ne 0) {
            Write-Host ' 通过（注入禁用字面量后测试如期变红）' -ForegroundColor Green
        } else {
            Write-Host ' 失败（注入禁用字面量后仍全绿 → 守卫没覆盖到组件文件）' -ForegroundColor Red
            $script:Failures.Add('negative control 未变红：全库扫描未生效')
        }
    } finally {
        if (Test-Path -LiteralPath $backup) {
            Move-Item -LiteralPath $backup -Destination $probe -Force
        }
        Push-Location $build
        & mingw32-make.exe "-j$([Environment]::ProcessorCount)" | Out-Null
        Pop-Location
    }
}

# ---------------------------------------------------------------- 汇总
Write-Host ''
Write-Host '============================================'
if ($script:Failures.Count -eq 0) {
    Write-Host 'M0 验收：PASS' -ForegroundColor Green
    Write-Host ("逐类结果目录：{0}" -f $results)
    Write-Host '下一步：把 baseline（all.txt + 逐类 txt 的 Totals）提交到 PlanMap\tests\baseline\。'
    exit 0
}
Write-Host 'M0 验收：FAIL' -ForegroundColor Red
$script:Failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
Write-Host ("逐类结果目录：{0}" -f $results)
exit 1
