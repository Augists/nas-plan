#!/usr/bin/env bash
# ============================================================
# 核心数据加密包（替代 OSS 关键信息仓）
#   1. 打包：配置 / 密钥 / 清单 / 文档（不含照片）
#   2. age 加密（公钥在 ~/.config/cachyos/nas-plan/age.key）
#   3. 上传到 阿里云盘 + 百度网盘 的 cachynas/core/
#   4. 本地保留最近 6 份
#
# 用法：core-archive.sh [--no-upload] | --verify FILE | --publish FILE
# 恢复： age -d -i ~/.config/cachyos/nas-plan/age.key FILE | tar -x --zstd -C /restore
# ============================================================
set -euo pipefail
umask 077
export PATH="$HOME/.local/bin:$PATH"

PROJECT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
WORK="$HOME/backups/core"
KEY="$HOME/.config/cachyos/nas-plan/age.key"
STATE_DIR="${NAS_BACKUP_STATE_DIR:-$HOME/.local/state/nas-backup}"

notice() {
    if [ -x "$PROJECT/scripts/nas-notify.sh" ]; then
        "$PROJECT/scripts/nas-notify.sh" "$1" "$2" "${3:-active}" || true
    fi
}

usage() { echo "用法: $0 [--no-upload] | --verify FILE | --publish FILE"; exit 2; }

verify_archive() {
    if age -d -i "$KEY" "$1" | tar -t --zstd | sed -n '1,20p'; then
        echo "OK"
    else
        echo "损坏或无法解密: $1" >&2
        return 1
    fi
}

write_checksum() {
    (cd "$(dirname "$1")" && sha256sum -- "$(basename "$1")") > "$1.sha256"
}

publish_archive() {
    local archive=$1 remote target name readback="$STAGE/readback.tar.zst.age" result=0
    local -a download_options
    name=$(basename "$archive")
    for remote in aliyun baidu; do
        target="$remote:cachynas/core/$name"
        case "$remote" in
            aliyun) download_options=(--multi-thread-streams 8 --multi-thread-chunk-size 2Mi) ;;
            baidu)
                # 较大分段和高并发曾在百度读回中反复断流。
                download_options=(--multi-thread-streams 2 --multi-thread-chunk-size 512Ki
                    --user-agent pan.baidu.com --timeout 50s --low-level-retries 4)
                ;;
        esac
        echo "== 上传并读回验证 $remote =="
        # 归档读回通过后才发布校验文件。重试时强制传输，避免同大小的旧校验文件被跳过。
        if rclone copyto --ignore-times "$archive" "$target" >>"$LOG" 2>&1 \
           && rclone copyto --ignore-times --multi-thread-cutoff 8Mi \
               "${download_options[@]}" \
               "$target" "$readback" >>"$LOG" 2>&1 \
           && cmp -s -- "$archive" "$readback" \
           && rclone copyto --ignore-times "$archive.sha256" "$target.sha256" >>"$LOG" 2>&1 \
           && rclone cat "$target.sha256" 2>>"$LOG" | cmp -s -- "$archive.sha256" -; then
            echo "  $remote 上传和读回验证通过"
        else
            echo "  $remote 上传或读回验证失败" >&2
            notice "⚠️ 核心包发布失败: $remote" "归档 $name，请查看核心归档日志" timeSensitive
            result=1
        fi
    done
    return "$result"
}

case "${1:-}" in
    --verify)
        [ "$#" -eq 2 ] && [ -n "$2" ] || usage
        verify_archive "$2"
        exit 0
        ;;
    --publish)
        [ "$#" -eq 2 ] && [[ $2 == *.tar.zst.age ]] && [ -f "$2" ] || usage
        # 手动补发也用独立的归档名，保留原来的本地和云端副本。
        SOURCE=$(realpath -- "$2")
        ;;
    --no-upload) [ "$#" -eq 1 ] || usage ;;
    '') [ "$#" -eq 0 ] || usage ;;
    *) usage ;;
esac

[ -r "$KEY" ] || { echo "缺少密钥 $KEY"; exit 1; }
RECIP=$(awk '/^# public key:/ {print $4; exit}' "$KEY")
[ -n "$RECIP" ] || { echo "密钥里没有公钥"; exit 1; }

mkdir -p "$WORK"
exec 9>"$WORK/.lock"
flock -x 9
STAGE=$(mktemp -d "$WORK/.core-$(date -u +%Y-%m-%dT%H%M%SZ)-XXXXXXXX")
trap 'rm -rf -- "$STAGE"' EXIT
NAME=${STAGE##*/.}
ARCHIVE="$WORK/$NAME.tar.zst.age"
TARBALL="$STAGE/$NAME.tar.zst"
LOG="$WORK/$NAME.log"

if [[ -n ${SOURCE:-} ]]; then
    cp -- "$SOURCE" "$STAGE/$NAME.tar.zst.age"
    if ! verify_archive "$STAGE/$NAME.tar.zst.age" >>"$LOG" 2>&1; then
        echo "待发布归档校验失败，见 $LOG" >&2
        exit 1
    fi
else
    # ── 收集要打包的路径（不存在的自动跳过）──────────────────
    PATHS=(
        "${PROJECT#/}"
        "${HOME#/}/.config/systemd/user"
        "${HOME#/}/.local/lib/nas"
        "${HOME#/}/.local/state/nas-photo-archive"
        "${HOME#/}/docker"
        "${HOME#/}/.config/cachyos/nas-plan"
        "${HOME#/}/.config/rclone/rclone.conf"
        "etc/fstab"
        "etc/hostname"
        "etc/hosts"
        "etc/systemd/system"
        "etc/samba/smb.conf"
        "etc/snapraid.conf"
        "mnt/disk1/photos/_manifest"
    )
    shopt -s nullglob dotglob
    backup_paths=(/mnt/disk1/backups/*)
    db_dumps=(/mnt/disk1/backups/immich/immich-????-??-??.sql.gz)
    shopt -u nullglob dotglob
    for p in "${backup_paths[@]}"; do
        if [[ $p != /mnt/disk1/backups/immich ]]; then
            PATHS+=("${p#/}")
        fi
    done
    # ISO 日期文件名按字典序排列，本地保留的历史导出不用在每份云端核心包里重复。
    if (( ${#db_dumps[@]} )); then
        PATHS+=("${db_dumps[-1]#/}")
    fi

    INCLUDE=()
    for p in "${PATHS[@]}"; do
        [ -e "/$p" ] && INCLUDE+=("$p")
    done

    SNAPSHOT_INCLUDE=()
    if [[ -d $HOME/docker ]]; then
        python3 - "$HOME/docker" "$STAGE" <<'PY'
import json
import sqlite3
import sys
from contextlib import closing
from pathlib import Path

docker_root, stage = map(Path, sys.argv[1:])

def snapshot_database(source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(source.absolute().as_uri() + "?mode=ro", uri=True)) as live:
        with closing(sqlite3.connect(destination)) as backup:
            live.backup(backup)
            if backup.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
                raise SystemExit(f"SQLite snapshot failed quick_check: {source.name}")

openlist = docker_root / "openlist/data"
if openlist.is_dir():
    snapshot = stage / "openlist-restore"
    snapshot_database(openlist / "data.db", snapshot / "data.db")
    config = (openlist / "config.json").read_bytes()
    json.loads(config)
    (snapshot / "config.json").write_bytes(config)

for relative in (
    "radarr/config/radarr.db",
    "sonarr/config/sonarr.db",
    "prowlarr/config/prowlarr.db",
    "scrutiny/config/scrutiny.db",
    "uptime-kuma/data/kuma.db",
):
    database = docker_root / relative
    if database.is_file():
        snapshot_database(database, stage / "app-database-restore" / relative)
PY
        for snapshot in openlist-restore app-database-restore; do
            if [[ -d $STAGE/$snapshot ]]; then
                SNAPSHOT_INCLUDE+=(-C "$STAGE" "$snapshot")
            fi
        done
    fi

    echo "== 打包 ${#INCLUDE[@]} 个路径 ==" | tee "$LOG"
    if ! tar --create --zstd -f "$TARBALL" -C / \
        --exclude="${PROJECT#/}/baseline" \
        --exclude="${PROJECT#/}/.git" \
        --exclude='*/__pycache__' \
        --exclude='*/node_modules' \
        --exclude='*.log' \
        --exclude='*/manual-upload' \
        --exclude='*/.config/cachyos/nas-plan/age.key' \
        --exclude='*/.config/cachyos/nas-plan/oss.env' \
        --exclude='*/docker/immich/db' \
        --exclude='*/docker/immich/db19' \
        --exclude='*/docker/immich/model-cache' \
        --exclude='*/docker/immich/cache' \
        --exclude='*/docker/jellyfin/cache' \
        --exclude='*/docker/openlist/data' \
        --exclude='*/docker/scrutiny/influxdb' \
        --exclude='*/docker/scrutiny/config/scrutiny.db*' \
        --exclude='*/docker/radarr/config/*.db*' \
        --exclude='*/docker/sonarr/config/*.db*' \
        --exclude='*/docker/prowlarr/config/*.db*' \
        --exclude='*/docker/uptime-kuma/data/kuma.db*' \
        --exclude='*/docker/radarr/config/MediaCover' \
        --exclude='*/docker/sonarr/config/MediaCover' \
        --exclude='*/docker/jellyfin/config/metadata' \
        --exclude='*/docker/jellyfin/config/cache' \
        --exclude='*/docker/jellyfin/config/transcodes' \
        --exclude='*/docker/jellyfin/config/data/metadata' \
        "${INCLUDE[@]}" "${SNAPSHOT_INCLUDE[@]}" 2>>"$LOG"; then
        echo "打包失败，见 $LOG" >&2
        notice "❌ 核心包打包失败" "见 $LOG" timeSensitive
        exit 1
    fi

    echo "== age 加密 ==" | tee -a "$LOG"
    age -r "$RECIP" -o "$STAGE/$NAME.tar.zst.age" "$TARBALL" || { echo "加密失败"; exit 1; }
    rm -f "$TARBALL"
fi

write_checksum "$STAGE/$NAME.tar.zst.age"
mv -- "$STAGE/$NAME.tar.zst.age.sha256" "$ARCHIVE.sha256"
mv -- "$STAGE/$NAME.tar.zst.age" "$ARCHIVE"
SIZE=$(stat -c %s "$ARCHIVE")
SHA=$(cut -d ' ' -f 1 < "$ARCHIVE.sha256")
echo "加密后: $(awk -v b="$SIZE" 'BEGIN{printf "%.1f MB", b/1048576}')  sha256=$SHA" | tee -a "$LOG"

# 大小守卫：核心包不该超过 2GB
if [ "$SIZE" -gt 2147483648 ]; then
    notice "⚠️ 核心包超过 2GB" "可能误把大文件打进去了，检查 $LOG" timeSensitive
fi

# ── 上传 ─────────────────────────────────────────────────
if [[ ${1:-} == --no-upload ]]; then
    echo "本地归档完成: $ARCHIVE"
elif ! publish_archive "$ARCHIVE" 2>&1 | tee -a "$LOG"; then
    echo "发布失败，本地副本: $ARCHIVE" >&2
    exit 1
else
    if [[ ${1:-} != --publish ]]; then
        mkdir -p "$STATE_DIR"
        touch "$STATE_DIR/core-archive.ok"
    fi
    notice "📦 核心加密包完成" "$(basename "$ARCHIVE") 已在阿里云盘和百度网盘读回校验通过"
fi

# ── 本地保留最近 6 份 ────────────────────────────────────
if [[ ${1:-} != --publish ]]; then
    ls -1t -- "$WORK"/core-*.tar.zst.age | tail -n +7 | while IFS= read -r f; do
        rm -f -- "$f" "$f.sha256"
        echo "清理旧包: $(basename "$f")" | tee -a "$LOG"
    done
fi

echo "完成: $ARCHIVE"
