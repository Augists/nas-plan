#!/usr/bin/env bash
# ============================================================
# restic 全链路演练（本地仓库，不碰云、不碰生产数据）
#   用途：验证 restic 二进制、权限、备份、恢复、校验 都能正常工作
#   可以随时跑，安全：只读 /tmp 下自己造的测试数据
# 用法：bash restic-drill.sh
# ============================================================
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"
DRILL=$(mktemp -d /tmp/restic-drill.XXXXXX)
REPO="$DRILL/repo"
SRC="$DRILL/src"
OUT="$DRILL/out"

cleanup() { rm -rf "$DRILL"; }
trap cleanup EXIT

echo "== 1. 造测试数据 =="
mkdir -p "$SRC/sub"
echo "hello $(date -Is)" > "$SRC/a.txt"
head -c 8M /dev/urandom > "$SRC/big.bin"
echo "nested" > "$SRC/sub/n.txt"
( cd "$SRC" && find . -type f -exec sha256sum {} \; | sort -k2 ) > "$DRILL/before.sha"
echo "   文件数: $(wc -l < "$DRILL/before.sha")"

echo "== 2. init + backup =="
export RESTIC_REPOSITORY="$REPO"
export RESTIC_PASSWORD="drill-$RANDOM$RANDOM"
restic init -q
restic backup -q "$SRC"

echo "== 3. 删掉源数据，模拟灾难 =="
rm -rf "$SRC"

echo "== 4. 恢复 =="
restic restore latest --target "$OUT" -q

echo "== 5. 内容比对 =="
RESTORED="$OUT$SRC"
( cd "$RESTORED" && find . -type f -exec sha256sum {} \; | sort -k2 ) > "$DRILL/after.sha"
if diff -q "$DRILL/before.sha" "$DRILL/after.sha" >/dev/null; then
    echo "   ✅ hash 全部一致"
else
    echo "   ❌ 内容不一致："; diff "$DRILL/before.sha" "$DRILL/after.sha"; exit 1
fi

echo "== 6. 仓库完整性 =="
restic check -q && echo "   ✅ restic check 通过"

echo "== 7. 统计 =="
restic stats --mode restore-size 2>/dev/null | head -3

echo
echo "✅ 演练通过：restic 可正常备份、恢复、校验。"
