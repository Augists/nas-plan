#!/usr/bin/env bash
# ============================================================
# restic 备份包装脚本
# 放在 /usr/local/bin/restic-backup.sh
# 环境：/etc/restic/env 里放 RESTIC_REPOSITORY / RESTIC_PASSWORD_FILE
# ============================================================
set -uo pipefail

ENV_FILE=/etc/restic/env
LOG=/var/log/nas/restic.log
STATE_DIR=/var/lib/nas
mkdir -p "$STATE_DIR" "$(dirname "$LOG")"

log() { echo "[$(date -Is)] $*" | tee -a "$LOG"; }

if [[ ! -r $ENV_FILE ]]; then
    log "错误：$ENV_FILE 不存在或不可读"
    exit 1
fi
# shellcheck disable=SC1090
. "$ENV_FILE"

# ── 前置检查：pool 必须是挂载点，且有实际容量 ─────────────────
# 否则会"成功地"备份一个空目录 —— 最阴险的失败模式
if ! mountpoint -q /mnt/pool; then
    log "错误：/mnt/pool 未挂载，中止（防止备份空目录）"
    exit 1
fi

USED_KB=$(df -Pk /mnt/pool | awk 'NR==2{print $3}')
if [[ ${USED_KB:-0} -lt 1048576 ]]; then      # < 1GiB 视为异常
    log "错误：/mnt/pool 用量异常（${USED_KB}KB），中止"
    exit 1
fi

log "===== 备份开始（pool 已用 ${USED_KB}KB）====="

if ! restic backup /mnt/pool \
        --tag daily \
        --exclude-file=/etc/restic/excludes.txt \
        --exclude-caches \
        --retry-lock 30m \
        >>"$LOG" 2>&1; then
    log "错误：restic backup 失败"
    exit 1
fi

# 保留策略：只对 daily 标签生效
if ! restic forget --tag daily \
        --keep-daily 7 --keep-weekly 5 --keep-monthly 12 --keep-yearly 3 \
        >>"$LOG" 2>&1; then
    log "警告：restic forget 失败（备份本身已成功）"
fi

date +%s > "$STATE_DIR/last-restic-ok"
restic snapshots --latest 1 >>"$LOG" 2>&1
log "===== 备份完成 ====="
