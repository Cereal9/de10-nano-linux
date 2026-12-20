#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build and run HDL testbenches with Icarus Verilog. Run by `make sim`.
#
#   run-sim.sh BUILD_DIR TB...
#
# Each TB is hw/ip/<ip>/tb/tb_<name>.v. It is compiled with every file in
# hw/ip/<ip>/rtl/ and hw/ip/common/rtl/ (shared building blocks), the other
# (non-tb_*) files in its tb/ directory, such as chip models, plus hw/sim/ on
# the include path, and its own tb/ directory too (so a testbench such as
# tb_scope_render_720.v can include tb_scope_render.v and run it with other
# parameters). The top module is the file's
# name. A testbench passes if it prints a line "PASS" and no line starting
# with "FAIL" (see hw/sim/sim.vh). Output per testbench, in BUILD_DIR:
# <name>.vvp, <name>.log and <name>.vcd (the waveform, for `make wave`).
# +outdir=BUILD_DIR tells a testbench where to put other output files (such
# as tb_scope_frame's picture).
set -euo pipefail

top=$(cd "$(dirname "$0")/../.." && pwd)
die() { echo "sim: $*" >&2; exit 1; }

(($# >= 2)) || die "usage: $0 BUILD_DIR TB..."
build=$1; shift
for cmd in iverilog vvp; do
	command -v "$cmd" >/dev/null || die "missing '$cmd' (run: make deps-hdl)"
done
mkdir -p "$build"

passed=0 failed=()
for tb in "$@"; do
	name=$(basename "$tb" .v)
	tbdir=$(dirname "$tb")
	ipdir=$(dirname "$tbdir")

	srcs=("$tb")
	shopt -s nullglob
	rtl=("$ipdir"/rtl/*.v)
	[[ $(cd "$ipdir" && pwd) == "$top/hw/ip/common" ]] || rtl+=("$top"/hw/ip/common/rtl/*.v)
	for f in "${rtl[@]}" "$tbdir"/*.v; do
		[[ $(basename "$f") == tb_* ]] || srcs+=("$f")
	done
	shopt -u nullglob

	log=$build/$name.log
	if ! iverilog -g2012 -Wall -I "$top/hw/sim" -I "$tbdir" -s "$name" -o "$build/$name.vvp" "${srcs[@]}" \
		>"$log" 2>&1; then
		cat "$log" >&2
		echo "FAIL  $name (compile)"
		failed+=("$name")
		continue
	fi
	# vvp's exit status isn't reliable for $fatal or a hung testbench that
	# reaches $finish some other way, so judge by the output.
	vvp -n "$build/$name.vvp" "+vcd=$build/$name.vcd" "+outdir=$build" >>"$log" 2>&1 || true
	if grep -qx PASS "$log" && ! grep -q '^FAIL' "$log"; then
		echo "PASS  $name"
		passed=$((passed + 1))
	else
		grep '^FAIL' "$log" >&2 || tail -n 20 "$log" >&2
		echo "FAIL  $name (log: $log)"
		failed+=("$name")
	fi
done

echo "sim: $passed passed, ${#failed[@]} failed"
((${#failed[@]} == 0))
