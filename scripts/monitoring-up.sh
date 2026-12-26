#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
envfile="$HOME/.config/cachyos/nas-plan/apps.env"

device_at_mount() {
    local device parent
    device=$(findmnt -n -o SOURCE --mountpoint "$1") || {
        printf '未挂载: %s\n' "$1" >&2
        return 1
    }
    parent=$(lsblk -dn -o PKNAME "$device")
    if [[ -n $parent ]]; then
        device="/dev/$parent"
    fi
    if [[ ! -b $device ]]; then
        printf '不是块设备: %s\n' "$device" >&2
        return 1
    fi
    printf '%s\n' "$device"
}

# Docker 需要实际设备节点。每次启动从真实挂载反查，盘符变动时重新映射。
SCRUTINY_DATA_DEVICE=$(device_at_mount /mnt/disk1)
SCRUTINY_PARITY_DEVICE=$(device_at_mount /mnt/parity)
if [[ $SCRUTINY_DATA_DEVICE -ef $SCRUTINY_PARITY_DEVICE ]]; then
    echo '数据盘和校验盘指向同一设备' >&2
    exit 1
fi
export SCRUTINY_DATA_DEVICE SCRUTINY_PARITY_DEVICE
exec docker-compose --env-file "$envfile" --env-file "$HOME/.config/cachyos/nas-plan/networks.env" -f "$project/deploy/monitoring/docker-compose.yml" \
    up -d --wait --wait-timeout 180
