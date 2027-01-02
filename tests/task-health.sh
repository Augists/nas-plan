#!/usr/bin/env bash
# 隔离验证成功标记与健康检查。不访问阵列、用户总线或通知通道。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export PATH="$work:/usr/bin"
cat > "$work/snapraid" <<'STUB'
#!/usr/bin/env bash
[[ $1 == diff ]] && exit 2
[[ $1 != "$fail" ]]
STUB
cat > "$work/date" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == +%s && $fail == date ]]; then echo partial; exit 1; fi
exec /usr/bin/date "$@"
STUB
cat > "$work/mv" <<'STUB'
#!/usr/bin/env bash
[[ $fail != mv ]] || exit 1
exec /usr/bin/mv "$@"
STUB
ln -s /usr/bin/true "$work/mountpoint"
printf '#!/usr/bin/env bash\nshift; exec "$@"\n' > "$work/ionice"
chmod +x "$work"/{snapraid,date,mv,ionice}
export fail
for job in sync scrub; do
    sed -e "s|^STATE_DIR=.*|STATE_DIR=$work|" -e "s|^LOG=.*|LOG=$work/log|" \
        "scripts/snapraid-$job.sh" > "$work/test.sh"
    marker="$work/last-$job-ok"
    echo previous > "$marker"
    touch -d @1000 "$marker"
    for fail in "$job" status date mv; do
        if bash "$work/test.sh" >/dev/null; then echo "unexpected success: $job $fail"; exit 1; fi
        [[ $(<"$marker") == previous && $(stat -c %Y "$marker") == 1000 ]]
        ! compgen -G "$marker.*" >/dev/null || exit 1
    done
    fail=none
    bash "$work/test.sh" >/dev/null
    [[ $(<"$marker") =~ ^[0-9]+$ && $(stat -c %a "$marker") == 644 ]]
    echo "PASS $job atomic marker"
done

# 只加载任务检查函数和调用，模拟两个 systemd 管理器。
STATE_DIR=$work
BACKUP_STATE_DIR=$work
SYNC_MAX_HOURS=48
NAS_PHOTO_USER=testuser
mkdir -p "$work/.local/state/nas-photo-archive"
phone="$work/.local/state/nas-photo-archive/last-ok"
touch "$phone" "$work"/{cloud-sync-aliyun,cloud-sync-baidu,immich-db-dump,core-archive}.ok
getent() { echo "testuser:x:1000:1000::${work}:/bin/bash"; }
note() { problems+=("$1"); }
systemctl() {
    if [[ ${!#} == nas-photo-archive.* ]]; then
        [[ $1 == --user && $2 == --machine=testuser@.host ]] || return 1
        shift 2
    fi
    local mode=normal
    if [[ ${!#} == "$target".* ]]; then mode=$scenario; fi
    if [[ $1 == is-active ]]; then [[ $mode != disabled ]]; return; fi
    case "$3" in
        ActiveState) if [[ $mode == running ]]; then echo activating; else echo inactive; fi ;;
        Result) if [[ $mode == failed ]]; then echo exit-code; else echo success; fi ;;
        NextElapseUSecRealtime) if [[ $mode == unscheduled ]]; then echo n/a; else echo tomorrow; fi ;;
        LastTriggerUSec|ExecMainStartTimestamp) echo yesterday ;;
    esac
}
sed -n '/^waiting_first_run() {/,/^# .*汇总/p' scripts/health-check.sh > "$work/jobs"
for target in snapraid-scrub nas-photo-archive; do
    marker="$work/last-scrub-ok"; hours=192
    if [[ $target == nas-photo-archive ]]; then marker=$phone; hours=36; fi
    for scenario in normal disabled failed unscheduled missing stale running; do
        touch -d "$((hours-1)) hours ago" "$marker"
        case "$scenario" in
            missing) rm "$marker" ;;
            stale|running) touch -d "$((hours+1)) hours ago" "$marker" ;;
        esac
        problems=()
        source "$work/jobs"
        expected=1
        [[ $scenario != normal ]] || expected=0
        if (( ${#problems[@]} != expected )); then
            echo "FAIL $target $scenario ${problems[*]}"; exit 1
        fi
    done
    touch "$marker"
    echo "PASS $target health checks"
done
