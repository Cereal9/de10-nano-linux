#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Check that the host has what the build needs. Run by `make deps` and before
# every build target. Errors are fatal; a toolchain version mismatch only warns.
set -euo pipefail

top=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source-path=SCRIPTDIR/../.. source=versions.conf
source "$top/versions.conf"

fail=0
err() { echo "host: $*" >&2; fail=1; }

for cmd in git make bc bison flex openssl "${CROSS_COMPILE}gcc" debootstrap \
	mkfs.vfat mcopy mmd mke2fs sfdisk xz rsync depmod sudo; do
	command -v "$cmd" >/dev/null || err "missing '$cmd' (run: make deps)"
done

if [[ ! -r /usr/share/keyrings/debian-archive-keyring.gpg ]]; then
	err "missing Debian archive keyring (package debian-archive-keyring)"
fi

# armhf binaries must run transparently in the chroot. The F (fix-binary)
# flag makes the kernel open the interpreter at registration time, so the
# chroot does not need its own copy of qemu.
binfmt=/proc/sys/fs/binfmt_misc/qemu-arm
if [[ ! -r $binfmt ]] || ! grep -qx enabled "$binfmt"; then
	err "qemu-arm binfmt handler not registered (package qemu-user-binfmt)"
elif ! grep -qE '^flags:.*F' "$binfmt"; then
	err "qemu-arm binfmt handler lacks the F flag; chroot builds will fail"
fi

if command -v "${CROSS_COMPILE}gcc" >/dev/null; then
	have=$("${CROSS_COMPILE}gcc" -dumpfullversion | cut -d. -f1,2)
	if [[ $have != "$TOOLCHAIN_GCC_VERSION" ]]; then
		echo "host: warning: ${CROSS_COMPILE}gcc is $have, versions.conf pins $TOOLCHAIN_GCC_VERSION" >&2
	fi
fi

exit "$fail"
