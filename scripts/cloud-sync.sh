#!/usr/bin/env bash
# ============================================================
# 云盘同步：photos + Immich 上传原图 → 阿里云盘 / 百度
#   照片走 --size-only（WebDAV 不保留 mtime）
#   Immich 排除衍生文件和数据库备份（DB 走 age 核心归档）
# 由 cloud-sync@{aliyun,baidu}.timer 分别调用。只复制，绝不镜像删除。
# ============================================================
set -euo pipefail
export PATH="$HOME/.local/bin:/usr/bin:/bin"
export RCLONE_CONFIG="${RCLONE_CONFIG:-$HOME/.config/rclone/rclone.conf}"

LOG_DIR="$HOME/logs"
cloud=${1:-}
case "$cloud" in aliyun|baidu) ;; *) echo 'usage: cloud-sync.sh aliyun|baidu' >&2; exit 2;; esac
umask 077
LOG="$LOG_DIR/cloud-sync-$cloud.log"
STATE_DIR="${NAS_BACKUP_STATE_DIR:-$HOME/.local/state/nas-backup}"
mkdir -p "$LOG_DIR" "$STATE_DIR"

log() { echo "[$(date -Is)] $*" >> "$LOG"; }

prefix="$STATE_DIR/cloud-sync-$cloud"
if [[ ${2:-} == --notify ]]; then
    if [[ ${SERVICE_RESULT:-success} != success ]]; then
        /usr/local/bin/nas-notify.sh "⚠️ $cloud 照片备份失败" \
            "结果 $SERVICE_RESULT，阶段 $(head -c 160 "$prefix.status" 2>/dev/null || true)，详见 $LOG" timeSensitive
    fi
    exit 0
fi
exec 9>"$prefix.lock"
flock -n 9 || exit 75
phase() {
    echo "$(date -Is) $*" > "$prefix.status"
    log "$*"
}
phase "开始"

if ! mountpoint -q /mnt/disk1; then
    log "数据盘未挂载"
    exit 1
fi

failed=()
common=(--size-only --checkers 3 --timeout 3m --contimeout 20s
        --low-level-retries 2 --retries 2 --retries-sleep 30s
        --log-file "$LOG" --log-level INFO --stats 2m)
exclude=(--exclude 'thumbs/**' --exclude 'encoded-video/**' --exclude 'profile/**' --exclude 'backups/**')
immich=(/mnt/disk1/apps/immich "$cloud:cachynas/apps/immich" "${exclude[@]}")
photos=(/mnt/disk1/photos "$cloud:cachynas/photos" --exclude '*.lrtpreview')

copy_phase() {
    local name=$1 limit=$2 workers=$3
    shift 3
    phase "$name 上传"
    if ! timeout -k 45s "$limit" rclone copy "$@" "${common[@]}" --transfers "$workers" \
        --check-first --order-by modtime,descending; then
        failed+=("$name")
        log "$name 未完成，继续其他队列"
    fi
}

verify() {
    local name=$1 report="$prefix.$1.check" rc=0
    shift
    phase "$name 核对"
    timeout -k 30s 90m rclone check "$@" "${common[@]}" --one-way --combined "$report.tmp" || rc=$?
    if [[ ! -s $report.tmp ]]; then
        failed+=("$name 无核对结果")
        return
    fi
    mv -f "$report.tmp" "$report"
    log "$name $(awk '/^= /{ok++;next} {bad++} END {print "匹配",ok+0,"待处理",bad+0}' "$report") rc=$rc"
    if (( rc )) || grep -qv '^= ' "$report"; then
        failed+=("$name 核对未通过")
    else
        touch "$prefix.$name.ok"
    fi
}

copy_phase mobile 6h 2 "${immich[@]}" --exclude '*.xmp' --max-size 104857599B
copy_phase metadata 3h 2 "${immich[@]:0:2}" --filter '- thumbs/**' --filter '- encoded-video/**' \
    --filter '- profile/**' --filter '- backups/**' --filter '+ *.xmp' --filter '- **'
copy_phase history 2h 2 "${photos[@]}"
copy_phase large 7h 1 "${immich[@]}" --exclude '*.xmp' --min-size 100M
verify immich "${immich[@]}"
verify history "${photos[@]}"

if (( ${#failed[@]} )); then
    phase "未完成 ${failed[*]}"
    exit 1
fi

touch "$prefix.ok"
phase "上传和大小核对成功"
