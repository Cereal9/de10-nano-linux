#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Write the SD card image to a removable disk.
#
# Usage: flash.sh <device> [image]
#   device  whole disk, e.g. /dev/sdX or /dev/mmcblkN (not a partition)
#   image   default: out/de10-nano.img, else out/de10-nano.img.xz
#
# Refuses: anything that isn't a whole disk; non-removable disks (except SD
# cards in a built-in mmc slot); the disk holding /; disks with partitions
# mounted outside /media, /run/media or /mnt; images larger than the disk.
# Shows the device and requires typing "yes". Runs dd through sudo.
set -euo pipefail

die() { echo "flash: $*" >&2; exit 1; }

top=$(cd "$(dirname "$0")/../.." && pwd)

if [[ $# -lt 1 || $# -gt 2 ]]; then
	echo "usage: $0 <device> [image]" >&2
	exit 2
fi

if [[ $# -eq 2 ]]; then
	img=$2
elif [[ -f $top/out/de10-nano.img ]]; then
	img=$top/out/de10-nano.img
else
	img=$top/out/de10-nano.img.xz
fi
[[ -f $img ]] || die "image not found: $img (run: make image)"
[[ -t 0 ]] || die "needs an interactive terminal for confirmation"

[[ -b $1 ]] || die "$1 is not a block device"
dev=$(readlink -f "$1") # resolve /dev/disk/by-id/... links
name=$(basename "$dev")

[[ $(lsblk -dno TYPE "$dev") == disk ]] ||
	die "$dev is not a whole disk; give the disk (e.g. /dev/sdX), not a partition"

# --- Never the disk holding / --------------------------------------------------
root_src=$(findmnt -nvo SOURCE /)
[[ -b $root_src ]] || die "cannot tell which disk holds / ($root_src); refusing"
while read -r n t; do
	[[ $t == disk && $n == "$name" ]] && die "$dev holds the root filesystem"
done < <(lsblk -lnso NAME,TYPE "$root_src")

# --- Removable only --------------------------------------------------------------
removable=$(cat "/sys/block/$name/removable")
# SD cards in a built-in reader (mmcblkN) report removable=0; accept them by
# card type. eMMC reports "MMC" and is refused.
sd_card=0
if [[ $name == mmcblk* && $(cat "/sys/block/$name/device/type" 2>/dev/null) == SD ]]; then
	sd_card=1
fi
[[ $removable == 1 || $sd_card == 1 ]] || die "$dev is not a removable disk"

# --- Mounted partitions ---------------------------------------------------------
to_unmount=()
while read -r part; do
	while read -r mnt; do
		[[ -n $mnt ]] || continue
		case $mnt in
		/media/* | /run/media/* | /mnt/*) to_unmount+=("$mnt") ;;
		*) die "$part is mounted at $mnt; refusing" ;;
		esac
	done < <(findmnt -rn -o TARGET -S "$part" || true)
done < <(lsblk -lnpo NAME "$dev")

# --- Size --------------------------------------------------------------------------
if [[ $img == *.xz ]]; then
	img_bytes=$(xz --robot --list "$img" | awk '$1 == "totals" { print $5 }')
else
	img_bytes=$(stat -c %s "$img")
fi
dev_bytes=$(lsblk -dbno SIZE "$dev")
((img_bytes <= dev_bytes)) || die "image ($img_bytes bytes) is larger than $dev ($dev_bytes bytes)"

# --- Confirm -----------------------------------------------------------------------
model=$(lsblk -dno VENDOR,MODEL "$dev" | xargs)
size=$(lsblk -dno SIZE "$dev" | xargs)
tran=$(lsblk -dno TRAN "$dev" | xargs)
echo
echo "  Device: $dev"
echo "  Model:  ${model:-unknown}"
echo "  Size:   $size"
echo "  Bus:    ${tran:-unknown}"
echo
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT "$dev"
echo
echo "  Image:  $img"
echo
echo "ALL DATA ON $dev WILL BE DESTROYED."
read -r -p "Type 'yes' to write the image: " answer
[[ $answer == yes ]] || die "aborted"

sudo=()
[[ $EUID -eq 0 ]] || sudo=(sudo)

for mnt in "${to_unmount[@]}"; do
	echo ">> Unmounting $mnt"
	"${sudo[@]}" umount "$mnt"
done

echo ">> Writing $img to $dev"
if [[ $img == *.xz ]]; then
	xz -dc "$img" | "${sudo[@]}" dd of="$dev" bs=4M iflag=fullblock oflag=direct conv=fsync status=progress
else
	"${sudo[@]}" dd if="$img" of="$dev" bs=4M oflag=direct conv=fsync status=progress
fi
sync
"${sudo[@]}" blockdev --rereadpt "$dev" 2>/dev/null || true

echo ">> Done. Remove the card and put it in the DE10-Nano."
