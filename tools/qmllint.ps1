<#
.SYNOPSIS
    对 PlanMap 的全部 QML 文件跑 qmllint（Qt 5.12 的语法 / 绑定检查），作为 B1 门禁的一环。

.DESCRIPTION
    为什么要有这一步：AGENTS.md 要求"改 QML 后 qmllint 退出码 0"，但这条规矩原先只写在文档里，
    没有可执行入口 —— 靠人记得手动敲，等于没有门禁。这里把它变成一条命令。

    qmllint 的能力边界（务必理解，别把它当编译器）：
      · 能查：QML 语法错误、括号/字符串不平衡、明显的绑定表达式写法错误；
      · 查不出：跨模块的未知类型（import 缺失 / qmldir 没登记 / qrc 漏登记）、
        运行时才报的 TypeError（例如 Qt 5.12 没有 implicitSourceSize）。
    所以"qmllint 全绿 ≠ 能加载"，启动冒烟仍然是最终裁决（AGENTS.md 第 3 节第 4 条）。

    文件清单来源是**文件系统**（PlanMap\qml\**\*.qml），不是 qml.qrc：
    qrc 漏登记的文件更要被 lint 到，否则"没登记"这件事永远不会被发现
    （qrc 一致性由 tools\verify-b1.ps1 单独断言）。

.EXAMPLE
    pwsh -NoProfile -File tools\qmllint.ps1
    pwsh -NoProfile -File tools\qmllint.ps1 -QmlDir PlanMap\qml
    pwsh -NoProfile -File tools\qmllint.ps1 -QtRoot 'E:\Qt\5.12.12\mingw73_64'
#>
[CmdletBinding()]
param(
    [string]$QmlDir = '',
    [string]$QtRoot = '',
    [string]$MingwRoot = ''
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'common.ps1')

$root = Split-Path -Parent $PSScriptRoot
if (-not $QmlDir) { $QmlDir = Join-Path $root 'PlanMap\qml' }

$toolchain = Resolve-PlanMapToolchain -QtRoot $QtRoot -MingwRoot $MingwRoot
$lint = Join-Path $toolchain.QtBin 'qmllint.exe'
if (-not (Test-Path -LiteralPath $lint)) {
    throw @"
找不到 qmllint.exe：$lint
qmllint 随 Qt 的 qtdeclarative 模块分发，正常情况下 <QtKit>\bin\ 里就有。
若确实没有，说明该 Qt 安装不完整（缺 qtdeclarative）—— 此时 QML 应用本身也编译不出来。
"@
}
if (-not (Test-Path -LiteralPath $QmlDir)) {
    throw "找不到 QML 目录：$QmlDir"
}

$files = @(Get-ChildItem -LiteralPath $QmlDir -Recurse -File -Filter '*.qml' | Sort-Object FullName)
if ($files.Count -eq 0) {
    throw "QML 目录下没有 .qml 文件：$QmlDir"
}

Write-Host "工具链：Qt=$($toolchain.QtRoot)"
Write-Host "qmllint：$($files.Count) 个文件（$QmlDir）"

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('planmap-qmllint-' + [guid]::NewGuid().ToString('N') + '.log')
$failed = New-Object System.Collections.Generic.List[object]

foreach ($f in $files) {
    $rel = $f.FullName.Substring($root.Length).TrimStart('\', '/')
    # 用文件重定向而不是 2>&1：$ErrorActionPreference='Stop' 下把原生程序 stderr
    # 合并进管线在部分 PowerShell 版本会抛 NativeCommandError，把"lint 报错"
    # 变成"脚本崩溃"，两者要区分开。
    & $lint $f.FullName *> $tmp
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        $text = if (Test-Path -LiteralPath $tmp) { Get-Content -LiteralPath $tmp -Raw } else { '' }
        Write-Host "  [FAIL] $rel"
        ($text -split "`r?`n") | Where-Object { $_.Trim() } | ForEach-Object { Write-Host "         $_" }
        $failed.Add([pscustomobject]@{ File = $rel; ExitCode = $code })
    } else {
        Write-Host "  [ OK ] $rel"
    }
}
Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue

Write-Host ""
if ($failed.Count -eq 0) {
    Write-Host "qmllint 通过：$($files.Count)/$($files.Count) 个文件"
    exit 0
}
Write-Host "qmllint 失败：$($failed.Count)/$($files.Count) 个文件"
foreach ($x in $failed) { Write-Host "  · $($x.File)（退出码 $($x.ExitCode)）" }
exit $failed.Count
