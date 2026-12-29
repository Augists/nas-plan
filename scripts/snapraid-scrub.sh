#!/usr/bin/env bash
# ============================================================
# snapraid 巡检包装脚本
# 放在 /usr/local/bin/snapraid-scrub.sh
# 每周读一部分数据校验，低负载、可长期跑
#   -p 8  → 每次检查 8% 的数据
#   -o 2  → 2 天内改过的文件不查（避免和刚写入的数据打架）
# ============================================================
set -uo pipefail

STATE_DIR=/var/lib/nas
LOG=/var/log/nas/snapraid.log
mkdir -p "$STATE_DIR" "$(dirname "$LOG")"

log() { echo "[$(date -Is)] $*" | tee -a "$LOG"; }

log "===== scrub 开始 ====="

for p in /mnt/disk1 /mnt/parity; do
    if ! mountpoint -q "$p"; then
        log "错误：$p 不是挂载点，中止"
        exit 1
    fi
done

# ionice/idle 优先级：别抢 SMB 的 IO
if ! ionice -c3 snapraid scrub -p 8 -o 2 2>&1 | tee -a "$LOG"; then
    log "错误：snapraid scrub 失败（可能发现校验错误，见上方输出）"
    exit 1
fi

if ! snapraid status 2>&1 | tee -a "$LOG"; then
    log "错误：snapraid status 失败，保留上次成功时间"
    exit 1
fi
if ! date +%s > "$STATE_DIR/last-scrub-ok"; then
    log "错误：无法记录 scrub 成功时间"
    exit 1
fi
log "===== scrub 完成 ====="
