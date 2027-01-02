#!/usr/bin/env bash
# ============================================================
# 每日健康检查 —— 只在异常时推送（Bark），正常时完全静默
#   放在 /usr/local/bin/health-check.sh
#
# 设计原则：
#   1. 没配置的东西不检查（否则盘还没到就天天告警）
#   2. 正常 = 不打扰；异常 = 一条消息说清所有问题
#   3. 检查"任务有没有跑"，而不只是"任务失败没"
#
# 用法:
#   health-check.sh          正常检查
#   health-check.sh --test   发一条测试告警，验证通道
# 环境变量（都有默认值）:
#   STATE_DIR   /var/lib/nas
#   NOTIFY      /usr/local/bin/nas-notify.sh
# ============================================================
set -uo pipefail

STATE_DIR="${STATE_DIR:-/var/lib/nas}"
BACKUP_STATE_DIR="${NAS_BACKUP_STATE_DIR:-/home/nas/.local/state/nas-backup}"
NOTIFY="${NOTIFY:-/usr/local/bin/nas-notify.sh}"
HOST=$(hostname -s)

DISK_WARN_PCT="${DISK_WARN_PCT:-85}"
POOL_WARN_PCT="${POOL_WARN_PCT:-90}"
SYNC_MAX_HOURS="${SYNC_MAX_HOURS:-48}"

PROBLEMS=()
note() { PROBLEMS+=("$1"); }

send() {
    local title="$1" body="$2" level="${3:-active}"
    if [[ -x $NOTIFY ]]; then
        "$NOTIFY" "$title" "$body" "$level"
    else
        echo "（通知脚本 $NOTIFY 不可执行，仅打印）" >&2
        printf '%s\n%s\n' "$title" "$body" >&2
    fi
}

# ── 测试模式：验证通道，不改任何状态 ─────────────────────
if [[ "${1:-}" == "--test" ]]; then
    send "$HOST · 测试告警" "这是一条测试消息，用于验证 Bark 通道。
如果收到，说明告警通路正常。" timeSensitive
    exit 0
fi

# ── 1. 挂载点：只检查 fstab 里真的写了的 ──────────────────
while read -r _dev mp _fstype _rest; do
    case "$mp" in
        /mnt/disk*|/mnt/parity*|/mnt/pool) ;;
        *) continue ;;
    esac
    mountpoint -q "$mp" 2>/dev/null || note "挂载点未挂载: $mp"
done < <(grep -vE '^[[:space:]]*#' /etc/fstab 2>/dev/null)

# ── 2. snapraid：只在装了且配置了才检查 ──────────────────
if [[ -r /etc/snapraid.conf ]] && command -v snapraid >/dev/null 2>&1; then
    if st=$(snapraid status 2>&1); then
        grep -q "DANGER" <<<"$st" && note "snapraid 处于 DANGER 状态"
        grep -qE "WARNING! Disk .* is at 9[0-9]%" <<<"$st" && note "有数据盘使用率 >90%"
    else
        note "snapraid status 执行失败（配置或挂载异常）"
    fi
fi

# ── 4. SMART：只查真实存在的盘 ───────────────────────────
if compgen -G "/dev/sd?" >/dev/null 2>&1; then
    for dev in /dev/sd?; do
        [[ -b $dev ]] || continue
        # 可配置一个不支持 SMART 的设备，按稳定路径匹配。
        [[ -n ${NAS_SMART_SKIP:-} && $dev -ef ${NAS_SMART_SKIP:-} ]] && continue
        # 跳过空盘位（USB 硬盘柜的空槽会冒出来，容量为 0）
        sz=$(blockdev --getsize64 "$dev" 2>/dev/null || echo 0)
        (( sz < 1000000000 )) && continue
        out=$(smartctl -H -A -d sat "$dev" 2>&1) || { note "SMART 读取失败: $dev"; continue; }
        grep -qE "PASSED|OK" <<<"$out" || note "SMART 健康检查未通过: $dev"
        for attr in Reallocated_Sector_Ct Current_Pending_Sector Offline_Uncorrectable; do
            raw=$(awk -v a="$attr" '$2==a {print $10}' <<<"$out")
            [[ -n ${raw:-} && ${raw:-0} -gt 0 ]] && note "$(basename "$dev") $attr = $raw"
        done
        raw=$(awk '$2=="UDMA_CRC_Error_Count" {print $10}' <<<"$out")
        [[ -n ${raw:-} && ${raw:-0} -gt 0 ]] && note "$(basename "$dev") UDMA_CRC 错误 = $raw（查线材/供电）"
    done
fi

# ── 5. 容量：只统计真实挂载的 ────────────────────────────
while read -r pct mp; do
    pct=${pct%\%}
    (( pct >= DISK_WARN_PCT )) && note "容量告警: $mp 已用 ${pct}%"
done < <(df -P /mnt/disk* /mnt/parity* 2>/dev/null | awk 'NR>1{print $5, $6}')

if mountpoint -q /mnt/pool 2>/dev/null; then
    pool_pct=$(df -P /mnt/pool | awk 'NR==2{gsub("%","",$5); print $5}')
    [[ -n ${pool_pct:-} ]] && (( pool_pct >= POOL_WARN_PCT )) && note "pool 已用 ${pool_pct}%"
fi

# ── 6. 备份任务的排期、结果与最近一次成功 ──────────────────
# Persistent=true 初始化时也会创建时间戳。只有时间戳从未更新、
# 服务没有启动记录且仍在首次排期内，才作为等待处理。
waiting_first_run() {
    local job=$1 maxh=$2 stamp=$3 born modified started now deadline month
    shift 3
    started=$("$@" show -p ExecMainStartTimestamp --value "$job.service") || return 1
    [[ -z $started || $started == n/a ]] || return 1
    born=$(stat -c %W -- "$stamp") || return 1
    modified=$(stat -c %Y -- "$stamp") || return 1
    now=$(date +%s)
    (( born > 0 && born == modified && born <= now )) || return 1
    deadline=$((born + maxh * 3600))
    if [[ $job == core-archive ]]; then
        # 每月 1 日 05:00，随机延迟最多 30 分钟，另留 1 分钟调度精度。
        month=$(date -d "@$born" +%Y-%m-01) || return 1
        deadline=$(date -d "$month 05:31:00" +%s) || return 1
        if (( born > deadline )); then
            deadline=$(date -d "$month 05:31:00 next month" +%s) || return 1
        fi
    fi
    (( now < deadline ))
}

check_job() {
    local job=$1 label=$2 marker=$3 maxh=$4 scheduled result previous modified age activity
    local stamp="/var/lib/systemd/timers/stamp-$job.timer"
    local -a ctl=(systemctl)
    if [[ -n ${5:-} ]]; then
        stamp="$5/.local/share/systemd/timers/stamp-$job.timer"
        ctl+=(--user --machine="$NAS_PHOTO_USER@.host")
    fi
    if ! "${ctl[@]}" is-active --quiet "$job.timer"; then
        note "$label 的定时任务未运行或无法连接 systemd"
        return
    fi
    activity=$("${ctl[@]}" show -p ActiveState --value "$job.service" 2>/dev/null)
    if [[ -z $activity ]]; then
        note "$label 无法读取服务状态"
        return
    fi
    local running=0
    [[ $activity == activating || $activity == active ]] && running=1
    if (( !running )); then
        scheduled=$("${ctl[@]}" show -p NextElapseUSecRealtime --value "$job.timer" 2>/dev/null)
        if [[ -z $scheduled || $scheduled == "n/a" ]]; then
            note "$label 没有下次排期"
        fi
        result=$("${ctl[@]}" show -p Result --value "$job.service" 2>/dev/null)
        if [[ -z $result ]]; then
            note "$label 无法读取执行结果"
            return
        fi
        if [[ $result != success ]]; then
            note "$label 最近一次执行失败（$result）"
            return
        fi
    fi
    if modified=$(stat -c %Y -- "$marker" 2>/dev/null); then
        age=$(( $(date +%s) - modified ))
        if (( age > maxh * 3600 )); then
            note "$label 已 $((age / 3600)) 小时未成功（阈值 ${maxh} 小时）"
        fi
    elif (( !running )); then
        previous=$("${ctl[@]}" show -p LastTriggerUSec --value "$job.timer" 2>/dev/null)
        if waiting_first_run "$job" "$maxh" "$stamp" "${ctl[@]}"; then
            echo "$label 等待首次执行（$scheduled）"
        elif [[ -n $previous && $previous != "n/a" ]]; then
            note "$label 已触发但没有成功记录"
        else
            note "$label 缺少成功记录，无法确认首次执行"
        fi
    fi
}
check_job snapraid-sync "SnapRAID 同步" "$STATE_DIR/last-sync-ok" "$SYNC_MAX_HOURS"
check_job snapraid-scrub "SnapRAID 抽检" "$STATE_DIR/last-scrub-ok" 192
if [[ -n ${NAS_PHOTO_USER:-} ]]; then
    photo_home=$(getent passwd "$NAS_PHOTO_USER" | cut -d: -f6)
    if [[ $photo_home == /* ]]; then
        check_job nas-photo-archive "Phone 整理" "$photo_home/.local/state/nas-photo-archive/last-ok" 36 "$photo_home"
    else
        note "Phone 整理用户不存在或家目录无效"
    fi
fi
check_job immich-db-dump "Immich 数据库导出" "$BACKUP_STATE_DIR/immich-db-dump.ok" 36
for cloud in aliyun baidu; do
    check_job "cloud-sync@$cloud" "照片备份 $cloud" "$BACKUP_STATE_DIR/cloud-sync-$cloud.ok" 36
done
check_job core-archive "双云盘核心归档" "$BACKUP_STATE_DIR/core-archive.ok" 792

# ── 汇总：正常就静默退出 ─────────────────────────────────
if (( ${#PROBLEMS[@]} == 0 )); then
    echo "[$(date -Is)] 全部正常（不推送）"
    exit 0
fi

msg=""
for p in "${PROBLEMS[@]}"; do msg+="• $p"$'\n'; done
echo "$msg"
send "$HOST · NAS 告警" "$msg" timeSensitive
exit 1
