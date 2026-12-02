#!/usr/bin/env bash
#
# Restore the vendor kernel backup to p6.
# Run this ON THE BOX as root.
#
set -euo pipefail

IMG="${1:?usage: rollback.sh <p6-backup.bin>}"
DEV="${DEV:-/dev/mmcblk0p6}"

[ "$(id -u)" -eq 0 ] || { echo "must run as root" >&2; exit 1; }
[ -f "$IMG" ] || { echo "no such file: $IMG" >&2; exit 1; }
[ -b "$DEV" ] || { echo "not a block device: $DEV" >&2; exit 1; }

IMG_SIZE=$(stat -c %s "$IMG")
DEV_SIZE=$(blockdev --getsize64 "$DEV")
echo "restoring $IMG ($IMG_SIZE bytes) to $DEV ($DEV_SIZE bytes)"
[ "$IMG_SIZE" -le "$DEV_SIZE" ] || { echo "backup larger than partition" >&2; exit 1; }

printf 'type ROLLBACK to continue: '
read -r ans
[ "$ans" = "ROLLBACK" ] || { echo "aborted"; exit 1; }

dd if="$IMG" of="$DEV" bs=1M conv=fsync
sync
echo "done. reboot to apply:  reboot"
