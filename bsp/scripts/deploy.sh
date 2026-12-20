#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Install the current build on a running board, for good (it survives a
# reboot), and make the board boot the given FPGA design.
#
# Usage: deploy.sh [user@]host design      (make deploy BOARD=... DESIGN=...)
#
# Builds a stage in out/deploy/stage/ laid out like the root filesystem,
# copies it to ~/.deploy/stage/ on the board, and runs
# `sudo -n de10-deploy install` there (bsp/rootfs/overlay/usr/local/sbin/
# de10-deploy has the details). Needs `make kernel dtbs` first; the
# Makefile's deploy target does that.
#
# The stage holds:
#   - every design's bitstream: out/fpga/<d>.rbf when it is newer than the
#     committed hw/<d>/prebuilt/<d>.rbf, otherwise the prebuilt one
#   - out/overlays/*.dtbo
#   - the kernel's own modules that differ from the board's copies (e.g. the
#     patched i2c-altera), into lib/modules/<release>/updates/; depmod
#     prefers updates/ over the image's copies
#   - the de10-* scripts, units and drop-ins from bsp/rootfs/overlay
#
# First time on a board (no de10-deploy installed yet, or no sudoers rule),
# it prints the one command to type with your password.
set -euo pipefail

[[ $# -eq 2 ]] || { echo "usage: $0 [user@]host design" >&2; exit 2; }
target=$1 design=$2
[[ $target == *@* ]] || target=de10@$target
top=$(cd "$(dirname "$0")/../.." && pwd)
out=$top/out
stage=$out/deploy/stage
overlay=$top/bsp/rootfs/overlay

die() { echo "deploy: $*" >&2; exit 1; }
say() { echo "deploy: $*"; }

[[ -f $top/hw/$design/$design.dtso ]] || die "no design hw/$design"
kver=$(cat "$out/kernel.release" 2>/dev/null) || die "no out/kernel.release: run make kernel"
mods=$out/build/modules/lib/modules/$kver
[[ -d $mods ]] || die "no $mods: run make kernel"
[[ -f $out/overlays/$design.dtbo ]] || die "no out/overlays/$design.dtbo: run make dtbs"

ssh_opts=(-o ConnectTimeout=10 -o BatchMode=yes)
board_kver=$(ssh "${ssh_opts[@]}" "$target" uname -r) || die "cannot reach $target over SSH (key login)"
[[ $board_kver == "$kver" ]] || die "the board runs $board_kver, out/ has modules for $kver"
# Same release, but maybe another build of it: the modules still load if
# the core kernel didn't change (CONFIG_MODVERSIONS is off). Say so.
board_build=$(ssh "${ssh_opts[@]}" "$target" uname -v)
here_build=$(sed -n 's/^#define UTS_VERSION "\(.*\)"/\1/p' "$out/build/linux/include/generated/utsversion.h" 2>/dev/null || true)
[[ $board_build == "$here_build" ]] ||
	say "note: the board's kernel is build '$board_build', out/ is '$here_build'; modules are built against out/"

rm -rf "$stage"
mkdir -p "$stage/usr/lib/firmware/overlays" "$stage/usr/lib/modules/$kver/updates" \
	"$stage/usr/local/bin" "$stage/usr/local/sbin" "$stage/etc/systemd/system"
echo "$design" >"$stage/design"

for pre in "$top"/hw/*/prebuilt/*.rbf; do
	d=$(basename "$pre" .rbf)
	rbf=$pre
	if [[ -f $out/fpga/$d.rbf && $out/fpga/$d.rbf -nt $pre ]]; then
		rbf=$out/fpga/$d.rbf
	fi
	say "bitstream $d: ${rbf#"$top"/}"
	install -m 0644 "$rbf" "$stage/usr/lib/firmware/$d.rbf"
done
install -m 0644 "$out"/overlays/*.dtbo "$stage/usr/lib/firmware/overlays/"
# Kernel modules only where the board's copy differs or is missing (an
# image older than CONFIG_I2C_ALTERA=m and its patch), so de10-deploy
# doesn't unload drivers that don't change.
# $kver is meant to expand here, on the PC (the same on both sides).
# shellcheck disable=SC2029
board_sums=$(ssh "${ssh_opts[@]}" "$target" \
	"cd /usr/lib/modules/$kver && find kernel -name '*.ko' -exec md5sum {} +" || true)
while read -r sum path; do
	grep -qxF "$sum  $path" <<<"$board_sums" && continue
	say "kernel module ${path##*/}: not on the board, or different there"
	install -m 0644 "$mods/$path" "$stage/usr/lib/modules/$kver/updates/"
done < <(cd "$mods" && find kernel -name '*.ko' -exec md5sum {} +)
install -m 0755 "$overlay"/usr/local/sbin/de10-* "$stage/usr/local/sbin/"
cp -r "$overlay"/etc/systemd/system/de10-* "$stage/etc/systemd/system/"

say "stage: $(find "$stage" -type f | wc -l) files, $(du -sh "$stage" | cut -f1)"

# Copy: replace the board's stage as a whole, so nothing old is left in it.
tar -C "$stage" -cf - . |
	ssh "${ssh_opts[@]}" "$target" 'rm -rf ~/.deploy/stage && mkdir -p ~/.deploy/stage && tar -C ~/.deploy/stage -xf -'
say "copied to $target:~/.deploy/stage"

# The sudoers rule for the dev board goes along, outside the stage (the
# stage only holds what de10-deploy may install).
scp -q "${ssh_opts[@]}" "$top/bsp/dev/de10-deploy.sudoers" "$target:.deploy/de10-deploy.sudoers"

if ssh "${ssh_opts[@]}" "$target" sudo -n -l /usr/local/sbin/de10-deploy install >/dev/null 2>&1; then
	ssh "${ssh_opts[@]}" "$target" sudo -n /usr/local/sbin/de10-deploy install
	say "installed; $design boots from now on"
	exit 0
fi
cat >&2 <<EOF

deploy: the board doesn't let de10-deploy run without a password yet.
In a terminal, with the board's password:

  1. install from the stage just copied:

     ssh -t $target sudo sh /home/de10/.deploy/stage/usr/local/sbin/de10-deploy install

  2. only if you want deploys without a password from now on, the rule
     in bsp/dev/de10-deploy.sudoers (read it first):

     ssh -t $target 'sudo visudo -cf .deploy/de10-deploy.sudoers && sudo install -m 0440 -o root -g root .deploy/de10-deploy.sudoers /etc/sudoers.d/de10-deploy'

EOF
exit 3
