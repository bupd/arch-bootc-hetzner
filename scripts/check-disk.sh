#!/bin/bash
set -euo pipefail

# Check that the ESP of a disk image can boot: bootloader, loader entry, and the
# kernel and initrd the entry names. Reads the image file, needs no root.
#
# Usage:
#   ./scripts/check-disk.sh <disk-image>

IMG="${1:?Usage: $0 <disk-image>}"
ESP_TYPE="C12A7328-F81F-11D2-BA4B-00A0C93EC93B"

START="$(sfdisk --json "$IMG" | jq -r --arg type "$ESP_TYPE" \
    '.partitiontable | .sectorsize as $size | .partitions[] | select(.type == $type) | .start * $size')"
if [ -z "$START" ]; then
    echo "[FAIL] no EFI system partition in $IMG"
    exit 1
fi
ESP="${IMG}@@${START}"

check_file() {
    if [ "$(mtype -i "$ESP" "::$1" 2>/dev/null | head -c 1 | wc -c)" -eq 1 ]; then
        echo "[OK]   $1"
    else
        echo "[FAIL] $1 is missing or empty"
        exit 1
    fi
}

echo "## Checking the ESP of $IMG"
check_file /EFI/BOOT/BOOTX64.EFI

ENTRIES="$(mtype -i "$ESP" '::/loader/entries/*.conf' | tr -d '\r')"
for key in linux initrd; do
    paths="$(awk -v key="$key" '$1 == key {print $2}' <<< "$ENTRIES")"
    if [ -z "$paths" ]; then
        echo "[FAIL] no loader entry with a $key line"
        exit 1
    fi
    while read -r path; do
        check_file "$path"
    done <<< "$paths"
done
