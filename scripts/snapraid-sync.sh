#!/usr/bin/env bash
# ============================================================
# snapraid 同步包装脚本
# 放在 /usr/local/bin/snapraid-sync.sh
# 作用：记录差异 → 同步 → 成功后打时间戳（供 health-check 判断新鲜度）
# ============================================================
set -uo pipefail

STATE_DIR=/var/lib/nas
LOG=/var/log/nas/snapraid.log
mkdir -p "$STATE_DIR" "$(dirname "$LOG")"

log() { echo "[$(date -Is)] $*" | tee -a "$LOG"; }

log "===== sync 开始 ====="

# 前置检查：挂载点必须在，否则 snapraid 会把"空目录"当数据盘
for p in /mnt/disk1 /mnt/parity; do
    if ! mountpoint -q "$p"; then
        log "错误：$p 不是挂载点，中止（避免对空目录做 sync）"
        exit 1
    fi
done

if ! command -v snapraid >/dev/null; then
    log "错误：snapraid 未安装"
    exit 1
fi

# 注意：这里不预先跑 `snapraid status` 做门禁——首次 sync 之前还没有
# content 文件，status 会返回非零，反而会把第一次 sync 挡在门外。
# 真正的错误由下面的 diff/sync 自己报出来。

# 先看差异（不写盘，很快），日志留档便于回溯
snapraid diff 2>&1 | tail -n 30 | tee -a "$LOG"

if ! snapraid sync 2>&1 | tee -a "$LOG"; then
    log "错误：snapraid sync 失败"
    exit 1
fi

if ! snapraid status 2>&1 | tee -a "$LOG"; then
    log "错误：snapraid status 失败，保留上次成功时间"
    exit 1
fi
# 同目录临时文件，只有完整写入后才替换上次成功记录。
marker="$STATE_DIR/last-sync-ok"
if ! tmp=$(mktemp "$marker.XXXXXX"); then
    log "错误：无法创建 sync 成功时间临时文件"
    exit 1
fi
trap 'rm -f -- "$tmp"' EXIT
if ! date +%s > "$tmp" || ! chmod 0644 "$tmp" || ! mv -fT -- "$tmp" "$marker"; then
    log "错误：无法记录 sync 成功时间，保留上次成功时间"
    exit 1
fi
trap - EXIT
log "===== sync 完成 ====="
