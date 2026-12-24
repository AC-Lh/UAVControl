param()
$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
Push-Location $Root
try {
    python -m unittest discover -s tests -v
    if ($LASTEXITCODE -ne 0) { throw "Python API 测试失败" }
    & (Join-Path $Root "build-console.ps1")
} finally {
    Pop-Location
}
