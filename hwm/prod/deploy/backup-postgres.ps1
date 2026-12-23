param(
    [string]$BackupDir = "C:\HWM\backups",
    [int]$KeepDays = 14,
    [string]$PgHost = "127.0.0.1",
    [int]$PgPort = 5432,
    [string]$PgUser = "hwm",
    [string]$PgDatabase = "hwm",
    [string]$PgDump = "pg_dump.exe"
)
# PostgreSQL 备份脚本（Windows）；建议通过任务计划程序每日执行。
$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$file = Join-Path $BackupDir "hwm-$stamp.dump"
& $PgDump -h $PgHost -p $PgPort -U $PgUser -d $PgDatabase -Fc -f $file
if ($LASTEXITCODE -ne 0) { throw "pg_dump 失败" }
Get-ChildItem $BackupDir -Filter "hwm-*.dump" | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$KeepDays) } | Remove-Item -Force
Write-Host "backup ok: $file"
