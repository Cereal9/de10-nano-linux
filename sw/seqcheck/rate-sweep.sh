#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# rate-sweep.sh: milestone C step C2. Stream through the C1 path (FIFO,
# CPU reads every word) at rising sample rates and record, for each, the
# samples lost and the CPU load. The result is the number DMA (C3, C4)
# has to beat. Run on the board, as root, from the directory that holds
# seqcheck:
#
#   sudo sh rate-sweep.sh [SECONDS]      (default: 30 s per rate)
#
# Prints the idle CPU load first (nothing streaming), then one line per
# rate. Copy the table into docs/milestone-c.md, step C2.
set -eu
cd "$(dirname "$0")"
secs=${1:-30}

# 373134 Hz is the fastest the controller runs: DIV 134 at 50 MHz.
rates="10000 50000 100000 200000 300000 373134"

cpu() { awk '/^cpu /{ b = $2+$3+$4+$7+$8+$9; t = b+$5+$6; print b, t }' /proc/stat; }

# cpu prints two numbers; split them into $1 and $2 on purpose.
# shellcheck disable=SC2046
set -- $(cpu); b0=$1 t0=$2
sleep 10
# shellcheck disable=SC2046
set -- $(cpu); b1=$1 t1=$2
idle=$(awk -v b="$((b1 - b0))" -v t="$((t1 - t0))" 'BEGIN { printf "%.1f", 100 * b / t }')
echo "idle (nothing streaming, 10 s): CPU ${idle}% busy"
echo

printf '%8s  %10s  %6s  %8s  %s\n' "rate Hz" "samples" "lost" "CPU" "result"
for r in $rates; do
	out=$(./seqcheck -q -r "$r" -t "$secs" 2>&1 | tail -2) || true
	line=$(echo "$out" | head -1)
	result=$(echo "$out" | tail -1)
	samples=$(echo "$line" | sed -n 's/^seqcheck: \([0-9]*\) samples.*/\1/p')
	lost=$(echo "$line" | sed -n 's/.*gaps (\([0-9]*\) lost).*/\1/p')
	busy=$(echo "$line" | sed -n 's/.*CPU \([0-9.]*%\) busy.*/\1/p')
	printf '%8s  %10s  %6s  %8s  %s\n' "$r" "${samples:-?}" "${lost:-?}" "${busy:-?}" "$result"
done
