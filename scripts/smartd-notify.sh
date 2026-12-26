#!/usr/bin/env bash
# smartd -M exec 调用的告警脚本：把 smartd 的消息转成 Bark 推送
# smartd 会把详情写到 stdin
set -uo pipefail
MSG=$(cat 2>/dev/null | head -20)
DEV="${2:-unknown}"
TYPE="${1:-smartd}"
if [ -x /usr/local/bin/nas-notify.sh ]; then
    /usr/local/bin/nas-notify.sh "🩺 SMART 告警: $DEV" "$TYPE
$MSG" timeSensitive || true
fi
logger -t smartd-notify "SMART[$TYPE] $DEV: $MSG"
exit 0
