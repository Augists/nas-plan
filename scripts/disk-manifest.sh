#!/usr/bin/env bash
# ============================================================
# 为一块数据盘生成清单：文件名/大小/mtime + 抽样 sha256
# 用途：
#   1) 盘坏/丢失后，知道上面原本有什么（清单同时进 OSS 关键信息仓）
#   2) 迁移/重整前后做对比
#
# 用法: sudo disk-manifest.sh /mnt/disk1 [抽样数量]
# 输出: <盘根>/_manifest/files-YYYYMMDD.tsv
#       <盘根>/_manifest/sha256-sample.txt
# ============================================================
set -uo pipefail

ROOT="${1:-}"
SAMPLE_N="${2:-200}"
[[ -n $ROOT && -d $ROOT ]] || { echo "用法: $0 /mnt/disk1 [抽样数量]"; exit 2; }

OUT="$ROOT/_manifest"
mkdir -p "$OUT"
DATE=$(date +%F)
FILES="$OUT/files-$DATE.tsv"
SHAS="$OUT/sha256-sample.txt"

echo "== 扫描 $ROOT =="
# -xdev：不跨文件系统；排除 _manifest 自身
find "$ROOT" -xdev -type f -not -path "$OUT/*" \
     -printf '%P\t%s\t%T@\n' 2>/dev/null | LC_ALL=C sort > "$FILES"

COUNT=$(wc -l < "$FILES")
BYTES=$(awk -F'\t' '{s+=$2} END{print s+0}' "$FILES")
echo "文件数: $COUNT   总字节: $BYTES"

echo "== 抽样 sha256（$SAMPLE_N 个 >1MB 的文件）=="
: > "$SHAS"
find "$ROOT" -xdev -type f -size +1M -not -path "$OUT/*" -print0 2>/dev/null \
  | shuf -z -n "$SAMPLE_N" \
  | while IFS= read -r -d '' f; do
        printf '%s  %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "${f#"$ROOT"/}"
    done >> "$SHAS" 2>/dev/null

echo "抽样完成: $(wc -l < "$SHAS") 条"
echo
echo "输出:"
echo "  $FILES"
echo "  $SHAS"
echo
echo "★ 把这两个文件同步进 OSS 关键信息仓（restic 会自动带上），"
echo "  并且它们本身就在盘上，拔盘也能一起带走。"
