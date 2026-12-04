<#
.SYNOPSIS
    地面站性能基线采集（PERF-08）：启动耗时、空闲 CPU、工作集内存。

.DESCRIPTION
    只读采样，不改任何配置。默认启动 build-release\release\PlanMap.exe，
    等待主窗口出现后采样 N 秒，输出 Markdown 表格到控制台并可选落盘。
    采样期间请勿操作窗口（保持空闲），否则 CPU 数字不可比。

.EXAMPLE
    .\measure-gcs-baseline.ps1
    .\measure-gcs-baseline.ps1 -Seconds 30 -OutFile baseline.md
#>
[CmdletBinding()]
param(
    [string]$Exe = '',
    [int]$Seconds = 15,
    [string]$OutFile = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if ($Exe -eq '') { $Exe = Join-Path $root 'build-release\release\PlanMap.exe' }
if (-not (Test-Path -LiteralPath $Exe)) { throw "找不到可执行文件：$Exe" }

# 启动耗时：从 Process.Start 到主窗口句柄出现（无窗口/offscreen 时按进程就绪计）。
$sw = [Diagnostics.Stopwatch]::StartNew()
$p = Start-Process -FilePath $Exe -PassThru
$startupMs = -1
for ($i = 0; $i -lt 200; $i++) {
    Start-Sleep -Milliseconds 50
    $p.Refresh()
    if ($p.HasExited) { throw "PlanMap 启动后立即退出（exit=$($p.ExitCode)）" }
    if ($p.MainWindowHandle -ne 0 -or $sw.ElapsedMilliseconds -ge 5000) {
        $startupMs = [int]$sw.ElapsedMilliseconds
        break
    }
}
$sw.Stop()
if ($startupMs -lt 0) { $startupMs = [int]$sw.ElapsedMilliseconds }

# CPU 采样：两次读取 TotalProcessorTime 的差分 / 采样时长 / 逻辑核数。
$p.Refresh()
$cpu0 = $p.TotalProcessorTime.TotalSeconds
$t0 = [Diagnostics.Stopwatch]::StartNew()
$memPeak = $p.WorkingSet64
$deadline = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 250
    $p.Refresh()
    if ($p.HasExited) { break }
    if ($p.WorkingSet64 -gt $memPeak) { $memPeak = $p.WorkingSet64 }
}
$t0.Stop()
$p.Refresh()
$cpu1 = $p.TotalProcessorTime.TotalSeconds
$cores = [Environment]::ProcessorCount
$cpuCorePct = if ($t0.Elapsed.TotalSeconds -gt 0) {
    (($cpu1 - $cpu0) / $t0.Elapsed.TotalSeconds) * 100
} else { 0 }
$cpuTotalPct = $cpuCorePct / $cores
$memMb = [Math]::Round($p.WorkingSet64 / 1MB, 1)
$memPeakMb = [Math]::Round($memPeak / 1MB, 1)

if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force }

$lines = @(
    '# 地面站性能基线（PERF-08）',
    '',
    "- 采集时间：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
    "- 可执行文件：$Exe",
    "- 采样时长：$Seconds s（空闲）",
    "- 逻辑核数：$cores",
    '',
    '| 指标 | 数值 |',
    '|---|---|',
    "| 启动到主窗口 | $startupMs ms |",
    "| 空闲 CPU（占单核） | $([Math]::Round($cpuCorePct, 2))% |",
    "| 空闲 CPU（占总核） | $([Math]::Round($cpuTotalPct, 2))% |",
    "| 工作集内存 | $memMb MB |",
    "| 峰值工作集 | $memPeakMb MB |",
    '',
    '> 解码占用需在接入图传后另采：按同一脚本加 `-Seconds` 复测并对比差值。'
)
$text = $lines -join [Environment]::NewLine
Write-Output $text
if ($OutFile -ne '') {
    $text | Set-Content -LiteralPath $OutFile -Encoding UTF8
    Write-Host "已写入 $OutFile"
}
