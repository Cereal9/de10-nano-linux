#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Synthesize one HDL block on its own in Quartus, to look at it in the RTL
# Viewer / State Machine Viewer. Run by `make hdl-view BLOCK=<module>`.
#
#   hdl-view.sh BUILD_DIR TOP [--gui]
#
# Finds the file hw/ip/*/rtl/TOP.v, makes a throwaway Quartus project in
# BUILD_DIR/TOP/ with that IP's rtl/ and hw/ip/common/rtl/ (the files point
# at the repo, so edits in Quartus land in the repo), and runs Analysis &
# Synthesis. --gui then opens the project in Quartus.
set -euo pipefail

top=$(cd "$(dirname "$0")/../.." && pwd)
die() { echo "hdl-view: $*" >&2; exit 1; }

(($# >= 2)) || die "usage: $0 BUILD_DIR TOP [--gui]"
build=$1 mod=$2 gui=${3:-}

: "${QUARTUS_ROOTDIR:=$HOME/altera_lite/25.1std/quartus}"
qbin=$QUARTUS_ROOTDIR/bin
[[ -x $qbin/quartus_sh ]] || die "no Quartus at $QUARTUS_ROOTDIR (set QUARTUS_ROOTDIR)"

shopt -s nullglob
src=("$top"/hw/ip/*/rtl/"$mod".v)
((${#src[@]} == 1)) || die "expected one hw/ip/*/rtl/$mod.v, found ${#src[@]}"
ipdir=$(dirname "$(dirname "${src[0]}")")
files=("$ipdir"/rtl/*.v)
[[ $ipdir == "$top/hw/ip/common" ]] || files+=("$top"/hw/ip/common/rtl/*.v)
shopt -u nullglob

proj=$build/$mod
mkdir -p "$proj"
{
	echo "project_new $mod -overwrite"
	echo 'set_global_assignment -name FAMILY "Cyclone V"'
	echo "set_global_assignment -name DEVICE 5CSEBA6U23I7"	# DE10-Nano
	echo "set_global_assignment -name TOP_LEVEL_ENTITY $mod"
	for f in "${files[@]}"; do
		echo "set_global_assignment -name VERILOG_FILE {$f}"
	done
	echo "project_close"
} >"$proj/project.tcl"

cd "$proj"
"$qbin/quartus_sh" -t project.tcl >project.log 2>&1 || { cat project.log >&2; die "project setup failed"; }
if ! "$qbin/quartus_map" "$mod" >map.log 2>&1; then
	grep -E '^Error' map.log >&2 || tail -n 20 map.log >&2
	die "synthesis failed (log: $proj/map.log)"
fi
grep -E '^Info: Quartus Prime Analysis & Synthesis was successful' map.log || true
echo "project: $proj/$mod.qpf"

if [[ $gui == --gui ]]; then
	setsid "$qbin/quartus" "$mod.qpf" >/dev/null 2>&1 </dev/null &
	echo "In Quartus: Tools > Netlist Viewers > RTL Viewer (or State Machine Viewer)"
fi
