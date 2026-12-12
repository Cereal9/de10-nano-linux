#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build the generic Debian armhf root filesystem tree. Runs as root (sudo)
# from `make rootfs`.
#
# Environment:
#   ROOTFS_DIR  output tree (deleted and rebuilt)
#   CACHE_DIR   cache for the debootstrap base tarball and .deb files
#
# Steps: debootstrap minbase (or unpack the cached result), copy
# bsp/rootfs/overlay, install bsp/rootfs/packages.txt with apt in a qemu-arm
# chroot, run bsp/rootfs/setup.sh in the chroot, clean up.
#
# With DEBIAN_SNAPSHOT set (versions.conf), all packages come from
# snapshot.debian.org at that time, so rebuilds install the same versions. The
# finished tree's apt sources point at the live mirrors instead, so the board
# gets updates.
set -euo pipefail

top=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source-path=SCRIPTDIR/../.. source=versions.conf
source "$top/versions.conf"

: "${ROOTFS_DIR:?}" "${CACHE_DIR:?}"

die() { echo "rootfs: $*" >&2; exit 1; }
log() { echo ">> $*"; }

[[ $EUID -eq 0 ]] || die "must run as root"
[[ $ROOTFS_DIR == /*/* ]] || die "ROOTFS_DIR must be an absolute path: $ROOTFS_DIR"

mounts=()
cleanup() {
	local i
	for ((i = ${#mounts[@]} - 1; i >= 0; i--)); do
		umount "${mounts[i]}" || umount -l "${mounts[i]}" ||
			echo "rootfs: WARNING: could not unmount ${mounts[i]}" >&2
	done
	mounts=()
	rm -f "$ROOTFS_DIR/usr/sbin/policy-rc.d"
}
trap cleanup EXIT
# Turn fatal signals (Ctrl-C, closed terminal) into a normal exit so cleanup
# runs and no mounts are left behind.
trap 'exit 130' INT TERM HUP

do_mount() {
	local target=$1
	shift
	mount "$@" "$target"
	mounts+=("$target")
}

# Where packages come from during the build.
if [[ -n ${DEBIAN_SNAPSHOT:-} ]]; then
	[[ $DEBIAN_SNAPSHOT =~ ^[0-9]{8}T[0-9]{6}Z$ ]] ||
		die "DEBIAN_SNAPSHOT must look like 20261211T000000Z: $DEBIAN_SNAPSHOT"
	build_mirror=http://snapshot.debian.org/archive/debian/$DEBIAN_SNAPSHOT
	build_security=http://snapshot.debian.org/archive/debian-security/$DEBIAN_SNAPSHOT
	base_id=$DEBIAN_SNAPSHOT
else
	build_mirror=$DEBIAN_MIRROR
	build_security=http://security.debian.org/debian-security
	base_id=live
fi

# apt sources file: write_sources <mirror> <security-mirror>
write_sources() {
	rm -f "$ROOTFS_DIR/etc/apt/sources.list"
	cat >"$ROOTFS_DIR/etc/apt/sources.list.d/debian.sources" <<EOF
Types: deb
URIs: $1
Suites: $DEBIAN_SUITE $DEBIAN_SUITE-updates
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: $2
Suites: $DEBIAN_SUITE-security
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
}

mounted_under() {
	findmnt -rn -o TARGET | grep -q -e "^$1\$" -e "^$1/"
}

# Never delete a tree with host filesystems bind-mounted inside it.
if mounted_under "$ROOTFS_DIR"; then
	die "something is mounted under $ROOTFS_DIR; unmount it first"
fi
rm -rf --one-file-system "$ROOTFS_DIR"
mkdir -p "$ROOTFS_DIR" "$CACHE_DIR/debootstrap" "$CACHE_DIR/apt-archives"

# --- Base system -----------------------------------------------------------
# The minbase result is cached so that changing packages.txt, setup.sh or the
# overlay doesn't repeat debootstrap. apt full-upgrade below brings a stale
# cache up to date.
base_tar="$CACHE_DIR/base-$DEBIAN_SUITE-$DEBIAN_ARCH-$base_id.tar"
if [[ -f $base_tar ]]; then
	log "Unpacking cached $DEBIAN_SUITE base ($(basename "$base_tar"))"
	tar -xpf "$base_tar" -C "$ROOTFS_DIR" --numeric-owner
else
	log "debootstrap $DEBIAN_SUITE $DEBIAN_ARCH minbase from $build_mirror"
	debootstrap --arch="$DEBIAN_ARCH" --variant=minbase \
		--keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
		--cache-dir="$CACHE_DIR/debootstrap" \
		"$DEBIAN_SUITE" "$ROOTFS_DIR" "$build_mirror"
	tar -cpf "$base_tar.tmp" -C "$ROOTFS_DIR" --numeric-owner .
	mv "$base_tar.tmp" "$base_tar"
fi

# --- Overlay and apt sources -------------------------------------------------
log "Copying overlay"
rsync -a --chown=root:root --exclude=/authorized_keys \
	"$top/bsp/rootfs/overlay/" "$ROOTFS_DIR/"

write_sources "$build_mirror" "$build_security"
# A snapshot's Release files are past their Valid-Until date; their
# signatures are still checked. Build-time only: removed below.
build_apt_conf=$ROOTFS_DIR/etc/apt/apt.conf.d/99de10-build-snapshot
if [[ -n ${DEBIAN_SNAPSHOT:-} ]]; then
	echo 'Acquire::Check-Valid-Until "false";' >"$build_apt_conf"
fi

# --- Packages (in the chroot) ------------------------------------------------
do_mount "$ROOTFS_DIR/proc" -t proc proc
do_mount "$ROOTFS_DIR/sys" -t sysfs sysfs
do_mount "$ROOTFS_DIR/dev" --bind /dev
do_mount "$ROOTFS_DIR/dev/pts" --bind /dev/pts
do_mount "$ROOTFS_DIR/var/cache/apt/archives" --bind "$CACHE_DIR/apt-archives"

# Name resolution for apt during the build; replaced at the end.
rm -f "$ROOTFS_DIR/etc/resolv.conf"
cp -L /etc/resolv.conf "$ROOTFS_DIR/etc/resolv.conf"

# Keep package scripts from starting services in the chroot.
printf '#!/bin/sh\nexit 101\n' >"$ROOTFS_DIR/usr/sbin/policy-rc.d"
chmod 0755 "$ROOTFS_DIR/usr/sbin/policy-rc.d"

mapfile -t packages < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' -e '/^$/d' \
	"$top/bsp/rootfs/packages.txt")

in_chroot() {
	chroot "$ROOTFS_DIR" /usr/bin/env -i \
		PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C \
		DEBIAN_FRONTEND=noninteractive "$@"
}

log "Installing ${#packages[@]} packages"
in_chroot apt-get update
in_chroot apt-get -y full-upgrade
in_chroot apt-get -y install --no-install-recommends "${packages[@]}"

log "Running setup.sh"
install -m 0755 "$top/bsp/rootfs/setup.sh" "$ROOTFS_DIR/tmp/setup.sh"
in_chroot /bin/bash /tmp/setup.sh
rm -f "$ROOTFS_DIR/tmp/setup.sh"

# Record exactly what was installed; `make release` publishes this list.
# shellcheck disable=SC2016 # dpkg-query format, not shell variables
in_chroot dpkg-query -W -f '${Package} ${Version} ${Architecture}\n' |
	LC_ALL=C sort >"$ROOTFS_DIR.packages"

# Point the board at the live mirrors. The package lists fetched during the
# build are for the build sources, so drop them: run `apt update` on the
# board before installing anything.
write_sources "$DEBIAN_MIRROR" http://security.debian.org/debian-security
rm -f "$build_apt_conf"
rm -rf "${ROOTFS_DIR:?}/var/lib/apt/lists/"*

cleanup

# --- Final cleanup (after unmount, so the host cache is left alone) ----------
find "$ROOTFS_DIR/var/cache/apt/archives" -name '*.deb' -delete
rm -rf "$ROOTFS_DIR/var/cache/apt/archives/partial"/*
rm -rf "${ROOTFS_DIR:?}/tmp/"* "$ROOTFS_DIR/var/tmp/"*
ln -sf ../run/systemd/resolve/stub-resolv.conf "$ROOTFS_DIR/etc/resolv.conf"

log "rootfs ready: $(du -sh --one-file-system "$ROOTFS_DIR" | cut -f1) in $ROOTFS_DIR"
