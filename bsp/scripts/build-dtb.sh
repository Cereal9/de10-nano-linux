#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build a .dtb (board) or .dtbo (overlay) the same way the kernel does:
# C preprocessor with the kernel's DT include paths, then the kernel's dtc.
#
# Usage: build-dtb.sh <linux-src> <dtc> <input.dts|.dtso> <output.dtb|.dtbo>
#
# Board DTBs are built with -@ (emit __symbols__) so overlays applied at
# runtime can reference labels such as &fpga_bridge0.
set -euo pipefail

if [[ $# -ne 4 ]]; then
	echo "usage: $0 <linux-src> <dtc> <input> <output>" >&2
	exit 2
fi

linux=$1
dtc=$2
in=$3
out=$4

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

mkdir -p "$(dirname "$out")"

# Same preprocessor flags as scripts/Makefile.dtbs; the socfpga directory is
# on the include path so a board file can #include the mainline DTS by name.
cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
	-I "$(dirname "$in")" \
	-I "$linux/arch/arm/boot/dts/intel/socfpga" \
	-I "$linux/scripts/dtc/include-prefixes" \
	-o "$tmp" "$in"

# Warning set matches scripts/Makefile.dtbs (default W=0).
# In an overlay, dtc doesn't know the target's parent: it assumes
# #address-cells = 2 and flags correct "ranges" (here the parent is /soc,
# with 1 cell). Skip those two checks for overlays only.
extra=()
if [[ $out == *.dtbo ]]; then
	extra=(-Wno-ranges_format -Wno-avoid_default_addr_size)
fi
"$dtc" -@ -b 0 -I dts -O dtb -o "$out" "${extra[@]}" \
	-i "$(dirname "$in")" -i "$linux/scripts/dtc/include-prefixes" \
	-Wno-unique_unit_address -Wno-unit_address_vs_reg \
	-Wno-avoid_unnecessary_addr_size -Wno-alias_paths \
	-Wno-graph_child_address -Wno-interrupt_map -Wno-simple_bus_reg \
	"$tmp"

echo ">> $(basename "$out")"
