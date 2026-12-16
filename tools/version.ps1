<#
.SYNOPSIS
    查询 / 校验 PlanMap 的版本信息：文件头里的唯一来源 vs 发布产物 exe 内嵌的 VERSIONINFO。

.DESCRIPTION
    为什么需要它：发布产物如果查不到版本，"同一份代码打了几个包"就无从区分 ——
    这正是"发布不可复现"的一种表现。版本号只有一个来源（PlanMap\planmap_version.h），
    PlanMap.rc 在编译期把它嵌进 exe 的 VERSIONINFO；本脚本负责把两者摆在一起比对，
    并打印发布时需要记录的信息（版本、SHA256）。

    用法：
      · 发布前校验：  tools\version.ps1
      · 只读源码版本：tools\version.ps1 -SourceOnly
      · 指定产物：    tools\version.ps1 -Path build-release\release\PlanMap.exe
      · 落盘归档：    tools\version.ps1 -JsonPath build-release\version-info.json

    退出码：0 = 版本一致（或 -SourceOnly）；1 = 版本头缺失/格式不对；
            2 = exe 不存在；3 = exe 里读不到版本或与文件头不一致。

.EXAMPLE
    pwsh -NoProfile -File tools\version.ps1
    pwsh -NoProfile -File tools\version.ps1 -SourceOnly
#>
[CmdletBinding()]
param(
    [string]$Path = '',
    [string]$RepoRoot = '',
    [switch]$SourceOnly,
    [string]$JsonPath = ''
)

$ErrorActionPreference = 'Stop'

if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
$RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
$headerPath = Join-Path $RepoRoot 'PlanMap/planmap_version.h'
if (-not $Path) { $Path = Join-Path $RepoRoot 'build-release/release/PlanMap.exe' }

function Get-VersionFromHeader {
    param([string]$HeaderPath)
    if (-not (Test-Path -LiteralPath $HeaderPath)) {
        throw "找不到版本头文件：$HeaderPath（版本号的唯一来源）"
    }
    $text = Get-Content -LiteralPath $HeaderPath -Raw
    $pick = {
        param($name)
        $m = [regex]::Match($text, "(?m)^\s*#define\s+$name\s+(\d+)\s*$")
        if (-not $m.Success) { throw "版本头文件里缺少 $name（格式应为 '#define $name 0'）" }
        return [int]$m.Groups[1].Value
    }
    $major = & $pick 'PLANMAP_VERSION_MAJOR'
    $minor = & $pick 'PLANMAP_VERSION_MINOR'
    $patch = & $pick 'PLANMAP_VERSION_PATCH'
    return [pscustomobject]@{
        Major = $major; Minor = $minor; Patch = $patch
        Text  = "$major.$minor.$patch"
    }
}

$header = $null
try {
    $header = Get-VersionFromHeader -HeaderPath $headerPath
} catch {
    Write-Host "[FAIL] 版本头文件：$_"
    exit 1
}

Write-Host "版本来源：$headerPath"
Write-Host "  版本号：$($header.Text)（VERSIONINFO 第四段固定为 0）"

if ($SourceOnly) {
    exit 0
}

if (-not (Test-Path -LiteralPath $Path)) {
    Write-Host "[FAIL] 找不到发布产物：$Path"
    Write-Host "       请先执行： pwsh -NoProfile -File tools\build.ps1 -Config release"
    exit 2
}

$item = Get-Item -LiteralPath $Path
$vi = $item.VersionInfo
$fileVer = ''
$prodVer = ''
try { $fileVer = [string]$vi.FileVersion } catch { $fileVer = '' }
try { $prodVer = [string]$vi.ProductVersion } catch { $prodVer = '' }

if (-not $fileVer) {
    Write-Host "[FAIL] exe 里读不到 FileVersion：$Path"
    Write-Host '       可能原因：① 该目标没有编入 PlanMap.rc 的 VERSIONINFO；② 当前不是 Windows（非 Windows 无法读取 PE 版本资源）。'
    exit 3
}

# 比对口径：StringFileInfo 的 "0.9.0" 与 FILEVERSION 的 "0.9.0.0" 都算一致
function Test-VersionMatch {
    param([string]$Actual, [string]$Expected)
    if (-not $Actual) { return $false }
    $a = $Actual.Trim()
    return ($a -eq $Expected) -or ($a -eq "$Expected.0")
}

$fileOk = Test-VersionMatch $fileVer $header.Text
$prodOk = Test-VersionMatch $prodVer $header.Text
$sha = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash

Write-Host "产物：$Path"
Write-Host ("  FileVersion    = {0}" -f $fileVer)
Write-Host ("  ProductVersion = {0}" -f $prodVer)
Write-Host ("  ProductName    = {0}" -f ([string]$vi.ProductName))
Write-Host ("  FileDescription= {0}" -f ([string]$vi.FileDescription))
Write-Host ("  大小 / SHA256  = {0} B / {1}" -f $item.Length, $sha)

if ($JsonPath) {
    $payload = [pscustomobject]@{
        sourceVersion  = $header.Text
        exe            = $Path
        fileVersion    = $fileVer
        productVersion = $prodVer
        productName    = [string]$vi.ProductName
        fileDescription = [string]$vi.FileDescription
        sizeBytes      = $item.Length
        sha256         = $sha
        match          = ($fileOk -and $prodOk)
    }
    $dir = Split-Path -Parent $JsonPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $payload | ConvertTo-Json | Set-Content -LiteralPath $JsonPath -Encoding utf8
    Write-Host "  机器可读结果：$JsonPath"
}

if ($fileOk -and $prodOk) {
    Write-Host "[PASS] exe 版本与版本头文件一致（$($header.Text)）"
    exit 0
}
Write-Host "[FAIL] exe 版本与版本头文件不一致：期望 $($header.Text)，实际 FileVersion=$fileVer ProductVersion=$prodVer"
Write-Host '       多半是改完 planmap_version.h 没重新编译（.rc 需要重编才会更新版本资源）。'
exit 3
