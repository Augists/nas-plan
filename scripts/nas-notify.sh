#!/usr/bin/env bash
# ============================================================
# 统一通知脚本：Bark（iOS）/ ntfy（跨平台）/ 自定义 Webhook
# 用法：
#   nas-notify.sh "标题" "正文" [level]
#   level: active | timeSensitive | passive | critical
# 配置：~/.config/cachyos/nas-plan/notify.env 或 /etc/nas/notify.env
#   BARK_KEY=xxxxxxxx        # Bark App 首页那串 key
#   BARK_SERVER=https://api.day.app   # 可自建
#   NTFY_URL=https://ntfy.sh/topic
# ============================================================
set -uo pipefail

TITLE="${1:-NAS}"
BODY="${2:-无内容}"
LEVEL="${3:-active}"

for f in "${HOME:-/nonexistent}/.config/cachyos/nas-plan/notify.env" /etc/nas/notify.env; do
    [[ -r $f ]] && . "$f" && break
done

sent=0

# ── Bark ────────────────────────────────────────────────
if [[ -n "${BARK_KEY:-}" ]]; then
    server="${BARK_SERVER:-https://api.day.app}"
    # 用 POST JSON，避免中文/空格在路径里被编码搞坏
    payload=$(python3 - "$TITLE" "$BODY" "$LEVEL" "${BARK_GROUP:-NAS}" "$BARK_KEY" <<'PY'
import json,sys
t,b,l,g,k=sys.argv[1:6]
print(json.dumps({"device_key":k,"title":t,"body":b,"level":l,"group":g,
                  "icon":"https://cdn.oplist.org/gh/OpenListTeam/Logo@main/logo/64x64.png"},
                 ensure_ascii=False))
PY
)
    if curl -fsS -m 15 -X POST "$server/push" -H 'Content-Type: application/json' \
            -d "$payload" >/dev/null; then
        echo "bark: ok"; sent=$((sent+1))
    else
        echo "bark: FAILED" >&2
    fi
fi

# ── ntfy ────────────────────────────────────────────────
if [[ -n "${NTFY_URL:-}" ]]; then
    if curl -fsS -m 15 -H "Title: $TITLE" -H "Priority: default" \
            -d "$BODY" "$NTFY_URL" >/dev/null; then
        echo "ntfy: ok"; sent=$((sent+1))
    else
        echo "ntfy: FAILED" >&2
    fi
fi

if (( sent == 0 )); then
    echo "没有配置任何通知通道（BARK_KEY / NTFY_URL 都为空）" >&2
    exit 1
fi
