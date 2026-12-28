param(
    # 默认不传：测试自动使用临时目录中的独立 SQLite 库。如需指定固定测试库路径（文件名需含 _test）可显式传入。
    [string]$TestDSN = ""
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
if ($TestDSN -ne "") { $env:HWM_TEST_DSN = $TestDSN }
Push-Location $Root
try {
    Write-Host "==> go vet"
    go vet ./...
    if ($LASTEXITCODE -ne 0) { throw "go vet failed" }
    Write-Host "==> go test"
    go test ./... -count=1
    if ($LASTEXITCODE -ne 0) { throw "go test failed" }
} finally {
    Pop-Location
}
Write-Host "All Go tests passed."
