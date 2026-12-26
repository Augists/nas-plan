#!/usr/bin/env bash
# Read-only scan. Reports contain counts only. Exit 1 on findings, 2 on scan errors.
set -euo pipefail
umask 077
cd "$(git rev-parse --show-toplevel)"
scanner=${GITLEAKS:-gitleaks}
command -v "$scanner" >/dev/null || { echo '需要 gitleaks' >&2; exit 2; }
tmp=$(mktemp -d)
trap 'find "$tmp" -depth -delete' EXIT
mkdir "$tmp/work" "$tmp/index"
git ls-files --cached --others --exclude-standard -z > "$tmp/files"
while IFS= read -r -d '' file; do
    if [[ -L $file ]]; then
        echo '候选文件含符号链接，请单独检查' >&2
        exit 2
    fi
    if [[ -f $file ]]; then
        cp --parents -- "$file" "$tmp/work/"
    fi
done < "$tmp/files"
git checkout-index --all --prefix="$tmp/index/"
status=0
scan() {
    local label=$1 code=0
    shift
    "$scanner" "$@" --no-banner --redact=100 --exit-code=23 \
        --report-format=json --report-path="$tmp/report.json" >"$tmp/log" 2>&1 || code=$?
    case "$code" in
        0|23) printf '%s  ' "$label"; jq 'length' "$tmp/report.json"
              if [[ $code == 23 ]]; then status=1; fi ;;
        *) echo "$label 扫描失败 ($code)" >&2; exit 2 ;;
    esac
}
scan '工作区候选文件' dir "$tmp/work"
scan 'Git 索引' dir "$tmp/index"
scan 'Git 历史' git --log-opts=--all .
if [[ -d baseline ]]; then scan '本机留档' dir baseline; fi
exit "$status"
