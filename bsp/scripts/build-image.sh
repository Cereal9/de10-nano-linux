#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Assemble the SD card image. Runs as root (sudo) from `make image`.
#
# Works only on regular files: no loop devices, no mounts, nothing is written
# to a block device. The FAT partition is filled with mtools, the ext4
# partition with `mke2fs -d`, and both are copied into the image with dd.
#
# Layout (MBR, 512-byte sectors). p3 is first on the card but third in the
# table; the boot ROM finds it by type 0xA2. p2 is last so it can grow.
#
#   0 - 1 MiB      MBR, U-Boot environment (at 0x4400, CONFIG_ENV_OFFSET)
#   p3 1 - 4 MiB   type 0xA2, u-boot-with-spl.sfp (raw)
#   p1 4 - 68 MiB  FAT32 "BOOT", bootable flag: zImage, dtb, extlinux, rbf
#   p2 68 MiB -    ext4 "rootfs", sized to content + headroom
#
# Environment (all required; set by the Makefile):
#   ROOTFS_DIR STAGE_DIR OUT_DIR IMAGE MODULES_DIR ZIMAGE DTB OVERLAYS_DIR
#   UBOOT_SFP USER_NAME PASSWORD_HASH_FILE PASSWORD_EXPIRE BOARD_HOSTNAME
#   AUTHORIZED_KEYS (may be empty or not exist)  RBF (may be empty)
#   SSH_KEY_ONLY (empty, 0 or 1)
#   FPGA_PREBUILT, SW_BIN (space-separated files; may be empty)
set -euo pipefail

die() { echo "image: $*" >&2; exit 1; }
log() { echo ">> $*"; }

: "${ROOTFS_DIR:?}" "${STAGE_DIR:?}" "${OUT_DIR:?}" "${IMAGE:?}" "${MODULES_DIR:?}"
: "${ZIMAGE:?}" "${DTB:?}" "${OVERLAYS_DIR:?}" "${UBOOT_SFP:?}" "${USER_NAME:?}"
: "${PASSWORD_HASH_FILE:?}" "${PASSWORD_EXPIRE:?}" "${BOARD_HOSTNAME:?}"
: "${AUTHORIZED_KEYS=}" "${RBF=}" "${SSH_KEY_ONLY=}" "${FPGA_PREBUILT=}" "${SW_BIN=}"

[[ $EUID -eq 0 ]] || die "must run as root"
[[ $STAGE_DIR == /*/* ]] || die "STAGE_DIR must be an absolute path: $STAGE_DIR"
[[ $USER_NAME =~ ^[a-z_][a-z0-9_-]*$ ]] || die "invalid USER_NAME: $USER_NAME"
[[ $BOARD_HOSTNAME =~ ^[a-zA-Z0-9][a-zA-Z0-9-]*$ ]] || die "invalid BOARD_HOSTNAME: $BOARD_HOSTNAME"
for f in "$ZIMAGE" "$DTB" "$UBOOT_SFP" "$PASSWORD_HASH_FILE" "$OUT_DIR/kernel.release"; do
	[[ -f $f ]] || die "missing $f"
done
[[ -d $ROOTFS_DIR/usr ]] || die "no rootfs in $ROOTFS_DIR (run: make rootfs)"
[[ -z $RBF || -f $RBF ]] || die "RBF not found: $RBF"
case $SSH_KEY_ONLY in
"" | 0) SSH_KEY_ONLY=0 ;;
1) [[ -s $AUTHORIZED_KEYS ]] ||
	die "SSH_KEY_ONLY=1 needs a public key in $AUTHORIZED_KEYS (no key would lock out SSH)" ;;
*) die "SSH_KEY_ONLY must be 0 or 1, not: $SSH_KEY_ONLY" ;;
esac

# Sizes in 512-byte sectors
MIB=2048
UBOOT_START=$((1 * MIB)); UBOOT_SIZE=$((3 * MIB))
BOOT_START=$((4 * MIB));  BOOT_SIZE=$((64 * MIB))
ROOT_START=$((68 * MIB))
MAX_IMAGE_MIB=512
DISK_ID=0xde10f00d

work="$STAGE_DIR.work"
cleanup() { rm -rf --one-file-system "$work"; }
trap cleanup EXIT
# Turn fatal signals (Ctrl-C, closed terminal) into a normal exit so cleanup
# runs and no mounts are left behind.
trap 'exit 130' INT TERM HUP

if findmnt -rn -o TARGET | grep -q -e "^$STAGE_DIR\$" -e "^$STAGE_DIR/"; then
	die "something is mounted under $STAGE_DIR; unmount it first"
fi
rm -rf --one-file-system "$STAGE_DIR" "$work"
mkdir -p "$work/boot/extlinux"

# --- Root filesystem: copy of the generic tree + this image's settings -------
log "Staging rootfs"
cp -a "$ROOTFS_DIR" "$STAGE_DIR"

kver=$(cat "$OUT_DIR/kernel.release")
moddir=
for d in "$MODULES_DIR/lib/modules/$kver" "$MODULES_DIR/usr/lib/modules/$kver"; do
	[[ -d $d ]] && moddir=$d
done
[[ -n $moddir ]] || die "kernel modules for $kver not found under $MODULES_DIR"
mkdir -p "$STAGE_DIR/usr/lib/modules"
rsync -a --chown=root:root --exclude=/build --exclude=/source \
	"$moddir/" "$STAGE_DIR/usr/lib/modules/$kver/"

mkdir -p "$STAGE_DIR/usr/lib/firmware/overlays"
if compgen -G "$OVERLAYS_DIR/*.dtbo" >/dev/null; then
	install -m 0644 "$OVERLAYS_DIR"/*.dtbo "$STAGE_DIR/usr/lib/firmware/overlays/"
fi
if [[ -n $RBF ]]; then
	# Also in /lib/firmware for loading through an FPGA region overlay.
	install -m 0644 "$RBF" "$STAGE_DIR/usr/lib/firmware/soc_system.rbf"
fi
# The designs' committed bitstreams, checked against their .sha256 (a
# truncated or stale copy would load and do nothing useful).
for f in $FPGA_PREBUILT; do
	(cd "$(dirname "$f")" && sha256sum --quiet -c "$(basename "$f").sha256") ||
		die "$f does not match its .sha256"
	install -m 0644 "$f" "$STAGE_DIR/usr/lib/firmware/"
done
# Board tools: lwpio, seqcheck, scope-stream (static, from make sw).
for f in $SW_BIN; do
	install -m 0755 "$f" "$STAGE_DIR/usr/local/bin/"
done

echo "$BOARD_HOSTNAME" >"$STAGE_DIR/etc/hostname"

# No RTC battery: systemd sets the clock at boot to at least the mtime of
# /usr/lib/clock-epoch. Stamp it with the build time so the clock never starts
# before the files in the image (otherwise systemctl warns that unit files
# "changed on disk"), until timesyncd gets real time from the network.
touch "$STAGE_DIR/usr/lib/clock-epoch"
cat >"$STAGE_DIR/etc/hosts" <<EOF
127.0.0.1	localhost
127.0.1.1	$BOARD_HOSTNAME
::1		localhost ip6-localhost ip6-loopback
ff02::1		ip6-allnodes
ff02::2		ip6-allrouters
EOF

log "Creating user $USER_NAME"
# Runs the target's useradd/chpasswd through qemu-arm. The hash goes in on
# stdin, not on a command line.
chroot "$STAGE_DIR" /usr/sbin/useradd --create-home --shell /bin/bash \
	--groups sudo,adm,systemd-journal "$USER_NAME"
printf '%s:%s\n' "$USER_NAME" "$(cat "$PASSWORD_HASH_FILE")" |
	chroot "$STAGE_DIR" /usr/sbin/chpasswd --encrypted
if [[ $PASSWORD_EXPIRE == 1 ]]; then
	log "Default password: must be changed at first login"
	chroot "$STAGE_DIR" /usr/bin/chage --lastday 0 "$USER_NAME"
fi

if [[ -f $AUTHORIZED_KEYS ]]; then
	log "Installing authorized_keys for $USER_NAME"
	uid=$(awk -F: -v u="$USER_NAME" '$1 == u { print $3 }' "$STAGE_DIR/etc/passwd")
	gid=$(awk -F: -v u="$USER_NAME" '$1 == u { print $4 }' "$STAGE_DIR/etc/passwd")
	home="$STAGE_DIR/home/$USER_NAME"
	install -d -m 0700 -o "$uid" -g "$gid" "$home/.ssh"
	install -m 0600 -o "$uid" -g "$gid" "$AUTHORIZED_KEYS" "$home/.ssh/authorized_keys"
fi

if [[ $SSH_KEY_ONLY == 1 ]]; then
	log "SSH: key login only"
	# Debian's sshd_config includes sshd_config.d/*.conf first, and the first
	# value set for an option wins. KbdInteractiveAuthentication is already
	# "no" in Debian's file; set here too so this file is complete on its own.
	cat >"$STAGE_DIR/etc/ssh/sshd_config.d/10-de10-key-only.conf" <<-'EOF'
		# Written by build-image.sh (SSH_KEY_ONLY=1). Passwords still work on
		# the serial console. Delete this file and restart ssh to allow
		# password login over SSH again.
		PasswordAuthentication no
		KbdInteractiveAuthentication no
	EOF
fi

# --- Boot partition contents -------------------------------------------------
dtb_name=$(basename "$DTB")
cp "$ZIMAGE" "$work/boot/zImage"
cp "$DTB" "$work/boot/$dtb_name"
[[ -z $RBF ]] || cp "$RBF" "$work/boot/soc_system.rbf"
# U-Boot extlinux: timeout is in tenths of a second (boot/pxe_utils.c).
cat >"$work/boot/extlinux/extlinux.conf" <<EOF
# Read by U-Boot distro boot from the first (bootable) FAT partition.
timeout 10
default de10-nano

label de10-nano
	kernel /zImage
	fdt /$dtb_name
	append root=/dev/mmcblk0p2 rootfstype=ext4 rootwait ro console=ttyS0,115200n8 net.ifnames=0
EOF

log "Building FAT boot partition"
export MTOOLS_SKIP_CHECK=1
mkfs.vfat -F 32 -s 1 -n BOOT -C "$work/boot.vfat" $((BOOT_SIZE / 2)) >/dev/null
mcopy -i "$work/boot.vfat" -s -p "$work/boot/"* ::/

# --- ext4 root partition -----------------------------------------------------
# Content + 10% + 48 MiB for journal, inode tables and first-boot writes,
# rounded up to 4 MiB. Just enough to boot: the partition grows to fill the
# card on first boot.
used_mib=$(du -s --one-file-system --block-size=1M "$STAGE_DIR" | cut -f1)
root_mib=$(((used_mib * 11 / 10 + 48 + 3) / 4 * 4))
log "Building ext4 rootfs: ${used_mib} MiB used, ${root_mib} MiB filesystem"
# Block size and inode ratio are set explicitly: mke2fs would otherwise pick
# the "small" profile (1 KiB blocks) for a filesystem this size, which is a
# poor fit once it has grown to the size of the card.
mke2fs -q -F -t ext4 -b 4096 -i 16384 -I 256 -L rootfs \
	-d "$STAGE_DIR" "$work/rootfs.ext4" "${root_mib}M"

# --- Disk image ----------------------------------------------------------------
ROOT_SIZE=$((root_mib * MIB))
total=$((ROOT_START + ROOT_SIZE))
total_mib=$((total / MIB))
((total_mib <= MAX_IMAGE_MIB)) || die "image would be ${total_mib} MiB (limit ${MAX_IMAGE_MIB})"

log "Writing $(basename "$IMAGE") (${total_mib} MiB)"
rm -f "$IMAGE" "$IMAGE.xz"
truncate -s $((total * 512)) "$IMAGE"
sfdisk --quiet "$IMAGE" <<EOF
label: dos
label-id: $DISK_ID
unit: sectors

start=$BOOT_START, size=$BOOT_SIZE, type=c, bootable
start=$ROOT_START, size=$ROOT_SIZE, type=83
start=$UBOOT_START, size=$UBOOT_SIZE, type=a2
EOF

sfp_size=$(stat -c %s "$UBOOT_SFP")
((sfp_size <= UBOOT_SIZE * 512)) || die "u-boot-with-spl.sfp ($sfp_size bytes) does not fit in p3"
dd if="$UBOOT_SFP" of="$IMAGE" bs=512 seek="$UBOOT_START" conv=notrunc status=none
dd if="$work/boot.vfat" of="$IMAGE" bs=1M seek=$((BOOT_START / MIB)) conv=notrunc,sparse status=none
dd if="$work/rootfs.ext4" of="$IMAGE" bs=1M seek=$((ROOT_START / MIB)) conv=notrunc,sparse status=none

log "Compressing"
xz -T0 -6 -k -f "$IMAGE"

if [[ -n ${SUDO_UID:-} ]]; then
	chown "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$IMAGE" "$IMAGE.xz"
fi

sfdisk --list "$IMAGE"
log "Done: $IMAGE ($(du -h --apparent-size "$IMAGE" | cut -f1)), $IMAGE.xz ($(du -h "$IMAGE.xz" | cut -f1))"
