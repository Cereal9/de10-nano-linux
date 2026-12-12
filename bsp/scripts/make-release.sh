#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Check a freshly built image is safe to publish, then collect it with its
# package list, build info and checksums. Run by `make release` after it has
# built the image with default settings and no SSH key.
#
# Usage: make-release.sh <image> <rootfs.packages> <release-dir> <name>
#
# Checks, reading the image's root filesystem with debugfs (no mounting, no
# root needed):
#   - no authorized_keys for any user or root (no one's key on every board)
#   - no SSH host keys (each board must generate its own at first boot)
#   - the user's password is expired (the default must be changed at login)
set -euo pipefail

die() { echo "release: $*" >&2; exit 1; }
log() { echo ">> $*"; }

[[ $# -eq 4 ]] || die "usage: $0 <image> <rootfs.packages> <release-dir> <name>"
image=$1
packages=$2
dir=$3
name=$4
top=$(cd "$(dirname "$0")/../.." && pwd)

[[ -f $image && -f $image.xz ]] || die "missing $image or $image.xz"
[[ -f $packages ]] || die "missing $packages (rebuild the rootfs)"

# Root filesystem: the Linux (type 83) partition.
start=$(sfdisk -d "$image" | awk -F'[=,]' '/type=83/ { gsub(/ /, "", $2); print $2 }')
[[ $start =~ ^[0-9]+$ ]] || die "no Linux partition in $image"
fs="$image?offset=$((start * 512))"

dbg() { debugfs -R "$1" "$fs" 2>/dev/null; }
exists() { dbg "stat $1" | grep -q '^Inode:'; }

log "Checking $image"
mapfile -t users < <(dbg 'ls -p /home' | awk -F/ '$6 != "." && $6 != ".." && $6 != "" { print $6 }')
for home in /root "${users[@]/#//home/}"; do
	! exists "$home/.ssh/authorized_keys" || die "$home/.ssh/authorized_keys is in the image"
done
for key in rsa ecdsa ed25519; do
	! exists "/etc/ssh/ssh_host_${key}_key" || die "SSH host key ssh_host_${key}_key is in the image"
done
for user in "${users[@]}"; do
	# /etc/shadow field 3 (last change) is 0 when the password must be changed.
	last=$(dbg 'cat /etc/shadow' | awk -F: -v u="$user" '$1 == u { print $3 }')
	[[ $last == 0 ]] || die "password of $user is not expired (built with USER_PASSWORD?)"
done
log "No SSH keys, default password expires at first login"

rm -rf "$dir"
mkdir -p "$dir"
cp "$image.xz" "$dir/$name.img.xz"
cp "$packages" "$dir/$name.packages.txt"
{
	echo "name: $name"
	echo "commit: $(git -C "$top" rev-parse HEAD)"
	echo "built: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "toolchain: $("${CROSS_COMPILE:-arm-linux-gnueabihf-}gcc" --version | head -1)"
	echo
	echo "# versions.conf"
	grep -v '^#' "$top/versions.conf" | sed '/^$/d'
} >"$dir/$name.buildinfo.txt"
(cd "$dir" && sha256sum -- * >SHA256SUMS)

log "Release in $dir:"
(cd "$dir" && du -h --apparent-size -- *)
