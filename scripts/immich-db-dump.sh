#!/usr/bin/env bash
# Immich 数据库每日导出（照片在磁盘/云盘，但相册、人脸、标签只在 PG 里）
set -euo pipefail
umask 077
DIR=/mnt/disk1/backups/immich
STATE_DIR="${NAS_BACKUP_STATE_DIR:-$HOME/.local/state/nas-backup}"
mountpoint -q /mnt/disk1 || { echo "数据盘未挂载" >&2; exit 1; }
mkdir -p "$DIR" "$STATE_DIR"
STAMP=$(date +%F)
OUT="$DIR/immich-$STAMP.sql.gz"
TEMP=$(mktemp "$DIR/.immich-$STAMP.XXXXXXXX")
trap 'rm -f -- "$TEMP"' EXIT
if docker exec immich_postgres pg_dumpall --clean --if-exists --username=immich | gzip > "$TEMP" &&
   gzip -t "$TEMP" && mv -- "$TEMP" "$OUT"; then
    touch "$STATE_DIR/immich-db-dump.ok"
    echo "[$(date -Is)] OK $OUT $(stat -c %s "$OUT") bytes"
else
    echo "[$(date -Is)] FAILED" >&2
    [ -x /usr/local/bin/nas-notify.sh ] && /usr/local/bin/nas-notify.sh "⚠️ Immich DB 导出失败" "见 journalctl -u immich-db-dump" timeSensitive
    exit 1
fi
# 保留 14 份
ls -1t "$DIR"/immich-*.sql.gz | tail -n +15 | while IFS= read -r old; do
    rm -f -- "$old"
done
