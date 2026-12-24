#!/usr/bin/env bash
set -euo pipefail
# PostgreSQL 每日备份（cron 示例：0 2 * * * /opt/hwm/deploy/backup-postgres.sh >> /var/log/hwm/backup.log 2>&1）
BACKUP_DIR="${HWM_BACKUP_DIR:-/var/backups/hwm}"
KEEP_DAYS="${HWM_BACKUP_KEEP_DAYS:-14}"
PGHOST="${PGHOST:-127.0.0.1}"
PGPORT="${PGPORT:-5432}"
PGUSER="${PGUSER:-hwm}"
PGDATABASE="${PGDATABASE:-hwm}"
mkdir -p "$BACKUP_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
FILE="$BACKUP_DIR/hwm-$STAMP.dump"
pg_dump -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -Fc -f "$FILE"
find "$BACKUP_DIR" -name 'hwm-*.dump' -mtime +"$KEEP_DAYS" -delete
echo "backup ok: $FILE"
