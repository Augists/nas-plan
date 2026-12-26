#!/usr/bin/env bash
# ============================================================
# 新硬盘体检：识别 / SMART / 坏块扫描 / 读写性能
# 需要 root。报告写到 项目的 baseline/
#
# 用法：
#   sudo disk-test.sh /dev/disk/by-id/usb-XXXX
#   sudo disk-test.sh /dev/disk/by-id/usb-XXXX --destructive   # 全盘写测试（空盘才能用）
#
# 默认（安全模式）：
#   1. 识别型号/序列号/容量（字节）
#   2. SMART 信息 + 短测 + 属性
#   3. 只读表面扫描 badblocks -sv（不写盘，约 2~4 小时 / 1TB）
#   4. dd 顺序读写测速（写 1GB 到盘尾临时区，会覆盖该区域！见下）
#
# --destructive：坏块扫描改为 4 模式写测试（约 8~15 小时 / 1TB），
#                会清空整块盘。空盘才用。
# ============================================================
set -uo pipefail

DEV="${1:-}"
MODE="${2:-}"
[[ -n $DEV && -b $DEV ]] || { echo "用法: $0 /dev/disk/by-id/usb-XXXX [--destructive]"; exit 2; }
[[ $EUID -eq 0 ]] || { echo "需要 root"; exit 1; }

STAMP=$(date +%F-%H%M)
BASE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/baseline"
mkdir -p "$BASE"
REPORT="$BASE/disk-test-$STAMP.txt"
exec > >(tee -a "$REPORT") 2>&1

echo "===== 硬盘体检 $(date -Is) ====="
echo "设备: $DEV"
echo "模式: ${MODE:-安全（只读扫描 + 测速）}"

# ── 1. 识别 ──────────────────────────────────────────────
echo
echo "--- 1. 识别 ---"
lsblk -dno NAME,MODEL,SERIAL,SIZE,ROTA,TRAN "$DEV"
BYTES=$(blockdev --getsize64 "$DEV")
echo "容量(字节): $BYTES"
echo "容量(GiB):  $(awk -v b="$BYTES" 'BEGIN{printf "%.2f", b/1024/1024/1024}')"
echo "容量(TB,十进制): $(awk -v b="$BYTES" 'BEGIN{printf "%.2f", b/1000/1000/1000}')"
echo "分区表: $(blkid -o value -s PTTYPE "$DEV" 2>/dev/null || echo '无')"
echo "挂载:   $(findmnt -S "$DEV" -no TARGET 2>/dev/null || echo '未挂载')"

# ── 2. SMART ─────────────────────────────────────────────
echo
echo "--- 2. SMART ---"
for D in "-d sat" "-d auto" ""; do
    if smartctl $D -i "$DEV" >/dev/null 2>&1; then SMART_D="$D"; break; fi
done
echo "使用协议: ${SMART_D:-失败}"
smartctl $SMART_D -i "$DEV" 2>&1 | grep -Ei 'model|serial|firmware|capacity|rotation|sector size|form factor'
smartctl $SMART_D -H "$DEV" 2>&1 | grep -Ei 'result|health'
echo "--- 关键属性 ---"
smartctl $SMART_D -A "$DEV" 2>&1 | awk 'NR<=2 || $2 ~ /Reallocated_Sector_Ct|Current_Pending_Sector|Offline_Uncorrectable|UDMA_CRC|Temperature_Celsius|Power_On_Hours/'
echo "--- 历史自检 ---"
smartctl $SMART_D -l selftest "$DEV" 2>&1 | tail -6

# ── 3. 坏块扫描 ──────────────────────────────────────────
echo
echo "--- 3. 坏块扫描 ---"
if [[ $MODE == "--destructive" ]]; then
    echo "写测试（4 种模式，会清空整盘）—— 1TB 约 8~15 小时"
    echo "开始: $(date -Is)"
    badblocks -wsv -b 4096 "$DEV"
    echo "结束: $(date -Is)  退出码=$?"
else
    echo "只读扫描（不写盘）—— 1TB 约 2~4 小时"
    echo "开始: $(date -Is)"
    badblocks -sv -b 4096 "$DEV"
    echo "结束: $(date -Is)  退出码=$?"
fi

# ── 4. 性能 ──────────────────────────────────────────────
echo
echo "--- 4. 顺序读写（直接 IO，绕缓存）---"
echo "★ 写测试会覆盖盘尾 2GiB，空盘/新盘之上请确认 ---"
START=$((BYTES / 1024 / 1024 - 2048))
echo "写 2GiB:"
dd if=/dev/zero of="$DEV" bs=1M count=2048 seek=$START oflag=direct 2>&1 | tail -1
sync
echo "读 2GiB:"
dd if="$DEV" of=/dev/null bs=1M count=2048 skip=$START iflag=direct 2>&1 | tail -1

# ── 5. 长测（后台）───────────────────────────────────────
echo
echo "--- 5. 启动 SMART 长测（约 4~6 小时，后台）---"
smartctl $SMART_D -t long "$DEV" 2>&1 | tail -2
echo "完成后查看: smartctl $SMART_D -l selftest $DEV"

echo
echo "===== 报告已保存: $REPORT ====="
