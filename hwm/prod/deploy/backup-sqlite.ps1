param(
    [string]$BackupDir = "C:\HWM\backups",
    [int]$KeepDays = 14,
    [string]$DatabaseFile = "C:\HWM\data\hwm.db",
    [string]$ServerBin = "C:\HWM\bin\hwm-server.exe"
)
# SQLite 在线一致性备份（Windows）；建议通过任务计划程序每日执行。
# 调用 hwm-server 内置 --backup（VACUUM INTO），无需停止服务或安装额外工具。
$ErrorActionPreference = "Stop"
if (-not (Test-Path $ServerBin)) { throw "找不到服务端二进制: $ServerBin" }
if (-not (Test-Path $DatabaseFile)) { throw "找不到数据库文件: $DatabaseFile" }
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$file = Join-Path $BackupDir "hwm-$stamp.db"
& $ServerBin --dsn $DatabaseFile --backup $file
if ($LASTEXITCODE -ne 0) { throw "SQLite 备份失败（exit=$LASTEXITCODE）" }
Get-ChildItem $BackupDir -Filter "hwm-*.db" | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$KeepDays) } | Remove-Item -Force
Write-Host "backup ok: $file"
