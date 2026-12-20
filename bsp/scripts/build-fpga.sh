#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build an FPGA design from hw/<name>/ into a .rbf for U-Boot / Linux.
#
# Usage: build-fpga.sh <design-dir> <build-dir> <out.rbf>
#
# The design directory holds soc_system.tcl (Platform Designer script),
# <top>.v, <top>.qsf and <top>.sdc, where <top> is the directory's single .qsf.
# Sources are copied to <build-dir>, so nothing generated lands in hw/. The
# shared IP in hw/ip/<ip>/rtl/ is copied to <build-dir>/ip/<ip>/rtl/, where the
# .qsf can list it (VERILOG_FILE ip/common/rtl/tick_gen.v), and where
# Platform Designer finds custom components (*_hw.tcl).
#
# Environment:
#   QUARTUS_ROOTDIR   Quartus install (the directory holding bin/quartus_sh)
#   RBF_COMPRESS      1: compressed bitstream, 0: plain. Must match the board's
#                     MSEL switches (SW10), or the FPGA rejects the image.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
die() { echo "fpga: $*" >&2; exit 1; }
log() { echo ">> $*"; }

[[ $# -eq 3 ]] || die "usage: $0 <design-dir> <build-dir> <out.rbf>"
design=$(cd "$1" && pwd)
build=$2
out=$3
: "${QUARTUS_ROOTDIR:?set QUARTUS_ROOTDIR to the Quartus install}"
: "${RBF_COMPRESS:?set RBF_COMPRESS to 0 or 1}"
[[ $RBF_COMPRESS == 0 || $RBF_COMPRESS == 1 ]] || die "RBF_COMPRESS must be 0 or 1"

bin=$QUARTUS_ROOTDIR/bin
qsys=$QUARTUS_ROOTDIR/sopc_builder/bin
[[ -x $bin/quartus_sh ]] || die "no Quartus at $QUARTUS_ROOTDIR (set QUARTUS_ROOTDIR)"

shopt -s nullglob
qsfs=("$design"/*.qsf)
shopt -u nullglob
[[ ${#qsfs[@]} -eq 1 ]] || die "expected exactly one .qsf in $design"
top=$(basename "${qsfs[0]}" .qsf)

log "Design $top from $design"
mkdir -p "$build"
cd "$build"
# Fresh copy of the sources; generated files (soc_system/, db/, output_files/)
# stay between runs. qsys-generate is cheap, and Quartus decides what to redo.
# Files only: hw/<design>/prebuilt/ holds the committed bitstream, not sources.
for f in "$design"/*; do
	[[ -f $f ]] && cp "$f" .
done
rm -rf ip
for rtl in "$repo"/hw/ip/*/rtl; do
	[[ -d $rtl ]] || continue # no shared IP yet
	ipname=$(basename "$(dirname "$rtl")")
	mkdir -p "ip/$ipname"
	cp -r "$rtl" "ip/$ipname/"
done

# Custom components (<name>_hw.tcl, e.g. hw/ip/<ip>/rtl/<block>_hw.tcl)
# are found in the copied ip/ tree; '$' keeps the default IP library.
search="$PWD/ip/**/*,\$"

log "Platform Designer: soc_system.tcl -> soc_system.qsys"
"$qsys/qsys-script" --search-path="$search" --script=soc_system.tcl >qsys-script.log 2>&1 ||
	{ tail -20 qsys-script.log; die "qsys-script failed (see $build/qsys-script.log)"; }

log "Platform Designer: generate HDL"
"$qsys/qsys-generate" soc_system.qsys --synthesis=VERILOG --search-path="$search" \
	--output-directory=soc_system --part=5CSEBA6U23I7 >qsys-generate.log 2>&1 ||
	{ grep -E 'Error' qsys-generate.log | tail -20; die "qsys-generate failed (see $build/qsys-generate.log)"; }

log "Synthesis"
"$bin/quartus_map" "$top" >map.log 2>&1 ||
	{ grep -E '^Error' map.log | tail -20; die "synthesis failed (see $build/map.log)"; }

# Sets I/O standards (and termination) on the HPS DDR3 pins. Needs the
# synthesized netlist, so it runs between synthesis and fitting.
log "HPS DDR3 pin assignments"
"$bin/quartus_sh" -t soc_system/synthesis/submodules/hps_sdram_p0_pin_assignments.tcl "$top" \
	>pins.log 2>&1 || { tail -20 pins.log; die "pin assignment script failed"; }

log "Fit"
"$bin/quartus_fit" "$top" >fit.log 2>&1 ||
	{ grep -E '^Error' fit.log | tail -20; die "fitter failed (see $build/fit.log)"; }

log "Assemble"
"$bin/quartus_asm" "$top" >asm.log 2>&1 ||
	{ grep -E '^Error' asm.log | tail -20; die "assembler failed (see $build/asm.log)"; }

log "Timing analysis"
"$bin/quartus_sta" "$top" >sta.log 2>&1 ||
	{ grep -E '^Error' sta.log | tail -20; die "timing analysis failed (see $build/sta.log)"; }
# quartus_sta succeeds even when timing fails; check for negative slack.
if grep -qE 'Critical Warning.*(Timing requirements not met|not fully constrained)' sta.log; then
	grep -E 'Critical Warning' sta.log | sort -u | head -10
	die "timing not met (see $build/sta.log and output_files/$top.sta.rpt)"
fi
# A constraint in our own .sdc that matches nothing (a wrong clock or pin
# name) is only a warning to Quartus: it drops the constraint and those
# paths go unchecked, yet the build passes. Treat any warning about it as
# an error. Generated IP .sdc files (hps_sdram_p0.sdc) have known ones.
if grep -E "^Warning \([0-9]+\): .* at $top\.sdc\(" sta.log >sdc-warnings.log; then
	cat sdc-warnings.log
	die "$top.sdc has constraints Quartus ignored (see $build/sdc-warnings.log)"
fi

log "Convert to .rbf (compression: $RBF_COMPRESS)"
opt=()
[[ $RBF_COMPRESS == 1 ]] && opt=(-o bitstream_compression=on)
"$bin/quartus_cpf" -c "${opt[@]}" "output_files/$top.sof" "$top.rbf" >cpf.log 2>&1 ||
	{ tail -20 cpf.log; die "quartus_cpf failed (see $build/cpf.log)"; }

install -D -m 0644 "$top.rbf" "$out"
log "Done: $out ($(du -h "$out" | cut -f1))"
