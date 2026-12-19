#!/bin/sh
# cpu-compare.sh: milestone C7, the CPU cost of the FIFO path against DMA
# at the same rates, ADC data.
# Run as root from the directory with seqcheck and ltc2308_ctrl.ko:
#
#   sudo sh cpu-compare.sh [SECONDS]      (default 30 s per run)
#
# Reloads ./ltc2308_ctrl.ko (it reports handler time and has the
# `bounce` parameter). Per run: seqcheck's summary (whole-CPU busy) and the
# driver's stop line (time in its copy loop, ns per sample).
set -u
cd "$(dirname "$0")" || exit 1
secs=${1:-30}
rmmod ltc2308_ctrl 2>/dev/null || true
insmod ./ltc2308_ctrl.ko
sleep 1
p=/sys/module/ltc2308_ctrl/parameters
run() {  # label, seqcheck flags, bounce
	echo "$3" > $p/bounce
	# shellcheck disable=SC2086 # $2 is a list of flags
	out=$(./seqcheck -q $2 -t "$secs" | tail -2 | head -1)
	busy=$(echo "$out" | sed -n 's/.*CPU \([0-9.]*%\) busy.*/\1/p')
	lost=$(echo "$out" | sed -n 's/.*gaps (\([0-9]*\) lost).*/\1/p')
	ns=$(dmesg | grep ltc2308 | tail -1 | sed -n 's/.*handler \([0-9]*\) ns\/sample.*/\1/p')
	printf '%-26s %8s  lost %-4s  handler %5s ns/sample\n' "$1" "$busy" "$lost" "$ns"
}
for r in 100000 373134; do
	echo "== $r Hz, ${secs} s each"
	run "FIFO"                 "-f -r $r" 0
	run "DMA, word reads"      "-r $r"    0
	run "DMA, memcpy bounce"   "-r $r"    1
done
echo 1 > $p/bounce
