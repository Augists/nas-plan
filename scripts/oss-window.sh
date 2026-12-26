#!/usr/bin/env bash
# ============================================================
# OSS "危险窗口" 管理：按需建仓 / 校验 / 删仓
#
#   oss-window.sh start    建仓 + 全量备份 + 校验 + 通知（危险操作前跑）
#   oss-window.sh status   看仓库大小、快照、剩余
#   oss-window.sh stop     确认双网盘新鲜后删仓（省钱）
#   oss-window.sh stop --force   跳过双网盘检查，强制删
#
# 配置来源：/etc/restic/env 或 ~/.config/cachyos/nas-plan/oss.env
# 依赖：restic、rclone、nas-notify.sh
# ============================================================
set -uo pipefail

MODE="${1:-status}"
FORCE="${2:-}"
STATE_DIR="${STATE_DIR:-/var/lib/nas}"
NOTIFY="${NOTIFY:-/usr/local/bin/nas-notify.sh}"

# ── 载入配置 ─────────────────────────────────────────────
for f in /etc/restic/env "$HOME/.config/cachyos/nas-plan/oss.env"; do
    [[ -r $f ]] && . "$f" && break
done
: "${RESTIC_REPOSITORY:?缺少 RESTIC_REPOSITORY}"
: "${RESTIC_PASSWORD:?缺少 RESTIC_PASSWORD}"
export RESTIC_REPOSITORY RESTIC_PASSWORD
export AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:?缺少 AK}"
export AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:?缺少 SK}"

# OSS 桶与前缀（从仓库地址里拆）
BUCKET=$(sed -E 's#^s3:https://[^/]+/##; s#/.*$##' <<<"$RESTIC_REPOSITORY")
PREFIX=$(sed -E 's#^s3:https://[^/]+/[^/]+/##' <<<"$RESTIC_REPOSITORY")
[[ $PREFIX == "$RESTIC_REPOSITORY" ]] && PREFIX=""

notice() {
    if [[ -x $NOTIFY ]]; then "$NOTIFY" "$1" "$2" "${3:-active}"; else echo "$1: $2" >&2; fi
}

# rclone 走环境变量配置，不写死配置文件
export RCLONE_CONFIG_OSS_TYPE=s3
export RCLONE_CONFIG_OSS_PROVIDER=Alibaba
export RCLONE_CONFIG_OSS_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID"
export RCLONE_CONFIG_OSS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY"
export RCLONE_CONFIG_OSS_ENDPOINT="${OSS_ENDPOINT:-oss-cn-hangzhou.aliyuncs.com}"
export RCLONE_CONFIG_OSS_ACL=private

target="oss:${BUCKET}${PREFIX:+/$PREFIX}"

require() { command -v "$1" >/dev/null || { echo "缺少 $1"; exit 1; }; }
require restic; require rclone

case "$MODE" in

start)
    echo "== 1/4 建仓（已存在则复用）=="
    restic init 2>&1 | tail -1

    echo "== 2/4 全量备份（819G 约 20h，可挂后台）=="
    if ! restic backup /mnt/pool/photos /mnt/pool/docs /mnt/pool/backups \
            --tag window --exclude-file=/etc/restic/excludes.txt; then
        notice "⚠️ OSS 窗口备份失败" "危险操作请勿开始" timeSensitive
        exit 1
    fi

    echo "== 3/4 校验（3% 抽样）=="
    if ! restic check --read-data-subset=3%; then
        notice "⚠️ OSS 窗口校验失败" "仓库可能损坏，危险操作请勿开始" timeSensitive
        exit 1
    fi

    echo "== 4/4 完成 =="
    restic stats --mode raw-data 2>&1 | tail -3
    notice "✅ OSS 窗口已就绪" "备份+校验通过，可以开始危险操作。
完成后记得：oss-window.sh stop"
    ;;

status)
    echo "仓库: $RESTIC_REPOSITORY"
    restic snapshots --compact 2>&1 | tail -5
    restic stats --mode raw-data 2>&1 | tail -4
    echo "-- 云端占用 --"
    rclone size "$target" 2>&1 | tail -2
    ;;

stop)
    if [[ $FORCE != "--force" ]]; then
        echo "== 检查双网盘新鲜度 =="
        stale=0
        for f in last-sync-aliyun-ok last-sync-baidu-ok; do
            p="$STATE_DIR/$f"
            if [[ -f $p ]]; then
                age=$(( ( $(date +%s) - $(stat -c %Y "$p") ) / 3600 ))
                echo "  $f: ${age}h 前"
                (( age > 72 )) && { echo "    ⚠️ 超过 72h"; stale=1; }
            else
                echo "  $f: 不存在"; stale=1
            fi
        done
        if (( stale )); then
            echo "双网盘副本不新鲜，拒绝删仓。确认无误可加 --force" >&2
            exit 1
        fi
    fi

    echo "== 删除仓库 =="
    rclone purge "$target" 2>&1 | tail -2
    notice "💰 OSS 窗口已关闭" "仓库已删除，常驻成本归零。
下次危险操作前记得：oss-window.sh start"
    ;;

*)
    echo "用法: $0 {start|status|stop [--force]}" >&2
    exit 2
    ;;
esac
