#!/usr/bin/env bash
set -euo pipefail
# SQLite 在线一致性备份（使用 hwm-server 内置 --backup，无需停服、无需 sqlite3/pg_dump）。
# cron 示例：0 2 * * * /opt/hwm/deploy/backup-sqlite.sh >> /var/log/hwm/backup.log 2>&1
BACKUP_DIR="${HWM_BACKUP_DIR:-/var/backups/hwm}"
KEEP_DAYS="${HWM_BACKUP_KEEP_DAYS:-14}"
DB_FILE="${HWM_DB_FILE:-/var/lib/hwm/hwm.db}"
SERVER_BIN="${HWM_SERVER_BIN:-/opt/hwm/bin/hwm-server}"
mkdir -p "$BACKUP_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
FILE="$BACKUP_DIR/hwm-$STAMP.db"
"$SERVER_BIN" --dsn "$DB_FILE" --backup "$FILE"
find "$BACKUP_DIR" -name 'hwm-*.db' -mtime +"$KEEP_DAYS" -delete
echo "backup ok: $FILE"
