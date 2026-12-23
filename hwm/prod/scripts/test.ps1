param(
    [string]$TestDSN = "host=127.0.0.1 port=55432 user=postgres dbname=hwm_test sslmode=disable"
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
$env:HWM_TEST_DSN = $TestDSN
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
