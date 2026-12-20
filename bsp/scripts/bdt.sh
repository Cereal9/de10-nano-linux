#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build, deploy, test: one command, one log file.
#
# Usage: bdt.sh [user@]host design      (make bdt BOARD=... [DESIGN=base] [FPGA=1] [REBOOT=1])
#
# Stages, in order, stopping at the first that fails:
#   checks  make lint
#   build   make kernel dtbs; with FPGA=1 also make fpga for the design
#           (Quartus, about 10 minutes; it fails if timing isn't met)
#   deploy  bsp/scripts/deploy.sh; with REBOOT=1, de10-deploy reboot and
#           wait for SSH, so the test sees what a cold boot gives
#   test    bsp/scripts/board-test.sh, then the design's own tests
#
# Everything goes to out/bdt/<date>-<time>.log, and out/bdt/latest.log
# points at the newest. The last line is "BDT PASS" or "BDT FAIL at
# <stage>", so a person or a script can read the outcome at a glance.
set -uo pipefail

[[ $# -eq 2 ]] || { echo "usage: $0 [user@]host design" >&2; exit 2; }
target=$1 design=$2
[[ $target == *@* ]] || target=de10@$target
top=$(cd "$(dirname "$0")/../.." && pwd)
scripts=$top/bsp/scripts
dir=$top/out/bdt
mkdir -p "$dir"
log=$dir/$(date +%Y%m%d-%H%M%S).log
ln -sfn "$(basename "$log")" "$dir/latest.log"
: "${FPGA:=}" "${REBOOT:=}"

exec > >(tee "$log") 2>&1
start=$(date +%s)
summary=()

stage() { echo; echo "=== $1 ($(date +%T)) ==="; }
fail() {
	echo
	for s in "${summary[@]}"; do echo "  $s"; done
	echo "BDT FAIL at $1 ($(($(date +%s) - start)) s)"
	exit 1
}

echo "bdt: $target, design $design, FPGA=${FPGA:-0}, REBOOT=${REBOOT:-0}"
echo "bdt: $(git -C "$top" rev-parse --short HEAD), $(git -C "$top" status --porcelain | wc -l) changed files"

stage checks
make -C "$top" -s lint || fail "checks (lint)"
summary+=("lint: clean")

stage build
make -C "$top" kernel dtbs || fail build
if [[ -n $FPGA ]]; then
	make -C "$top" fpga FPGA_DESIGN="$design" || fail "build (fpga)"
	for sta in "$top"/out/build/fpga/"$design"/output_files/*.sta.summary; do
		[[ -f $sta ]] && cat "$sta"
	done
	summary+=("fpga $design: built, timing met")
fi

stage deploy
"$scripts/deploy.sh" "$target" "$design" || fail deploy
if [[ -n $REBOOT ]]; then
	ssh -o BatchMode=yes "$target" sudo -n /usr/local/sbin/de10-deploy reboot || fail "deploy (reboot)"
	sleep 15
	up=
	for _ in $(seq 60); do
		if ssh -o BatchMode=yes -o ConnectTimeout=3 "$target" \
			'systemctl is-system-running --wait >/dev/null 2>&1; true'; then
			up=1
			break
		fi
		sleep 3
	done
	[[ -n $up ]] || fail "deploy (board did not come back)"
	echo "bdt: board back after $(($(date +%s) - start)) s since start"
	ssh -o BatchMode=yes "$target" sudo -n /usr/local/sbin/de10-deploy status
	summary+=("rebooted")
fi
summary+=("deployed $design")

stage test
"$scripts/board-test.sh" "$target" | tee "$dir/.bt"
bt=$?
summary+=("board-test: $(tail -1 "$dir/.bt")")
rm -f "$dir/.bt"
((bt == 0)) || fail test
# The design's own tests, when it has them: hw/<design>/bdt-test.sh runs on
# the PC with the board as its argument.
if [[ -x $top/hw/$design/bdt-test.sh ]]; then
	"$top/hw/$design/bdt-test.sh" "$target" || fail "test ($design)"
	summary+=("$design tests: passed")
fi

echo
for s in "${summary[@]}"; do echo "  $s"; done
echo "BDT PASS ($(($(date +%s) - start)) s)"
