#!/usr/bin/env bash
#
# Write a kernel image to the Hi3798MV100 kernel partition (p6).
# Run this ON THE BOX as root.
#
set -euo pipefail

IMG="${1:?usage: flash.sh <uImage>   (or DEV=/dev/mmcblk0p6)}"
DEV="${DEV:-/dev/mmcblk0p6}"

[ "$(id -u)" -eq 0 ] || { echo "must run as root" >&2; exit 1; }
[ -f "$IMG" ] || { echo "no such file: $IMG" >&2; exit 1; }
[ -b "$DEV" ] || { echo "not a block device: $DEV" >&2; exit 1; }

IMG_SIZE=$(stat -c %s "$IMG")
DEV_SIZE=$(blockdev --getsize64 "$DEV")

echo "image : $IMG ($IMG_SIZE bytes)"
echo "target: $DEV ($DEV_SIZE bytes)"
[ "$IMG_SIZE" -le "$DEV_SIZE" ] || { echo "image larger than partition" >&2; exit 1; }

if [ ! -f /root/p6-backup.bin ]; then
	echo
	echo "WARNING: /root/p6-backup.bin does not exist."
	echo "Without a serial console a failed boot can only be recovered by"
	echo "opening the box and reflashing over USB."
	echo "Back it up first:  dd if=$DEV of=/root/p6-backup.bin bs=1M"
	echo
fi

printf 'type FLASH to write %s: ' "$DEV"
read -r ans
[ "$ans" = "FLASH" ] || { echo "aborted"; exit 1; }

dd if="$IMG" of="$DEV" bs=1M conv=fsync
sync
echo "done. reboot to apply:  reboot"
