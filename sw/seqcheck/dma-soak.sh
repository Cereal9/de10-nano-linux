#!/bin/sh
# dma-soak.sh: milestone C3/C4 done-criteria on the board. Run as root
# from the directory dma-bringup.sh ran in:
#
#   sudo sh dma-soak.sh
#
# About 21 minutes. Needs dma-bringup.sh to have run (adc overlay with the
# DMA design applied, the C4 driver loaded).
#   1. C3: PATTERN data by DMA, 100 kHz, 10 minutes
#   2. C4: ADC data (the pot) by DMA, 100 kHz, 10 minutes
#   3. C4: unload the driver while the DMA runs (buffer enabled, no reader)
#   4. C4: remove the overlay while seqcheck streams, then put it back
# After each: the driver's "stream stopped" line (guard words, SEQ gaps).
set -u
cd "$(dirname "$0")" || exit 1
dev=$(grep -l '^ltc2308$' /sys/bus/iio/devices/iio:device*/name | head -1 | xargs dirname)
last() { dmesg | grep -E 'ltc2308' | tail -"${1:-1}"; }

echo "== 1. C3: DMA, PATTERN, 100 kHz, 600 s"
./seqcheck -q -p -r 100000 -t 600
last

echo "== 2. C4: DMA, ADC data, 100 kHz, 600 s"
./seqcheck -q -r 100000 -t 600
last

echo "== 3. C4: rmmod with the DMA running (buffer on, nobody reading)"
echo 1 > /sys/module/ltc2308_ctrl/parameters/dma
echo 1 > "$dev/scan_elements/in_voltage0_en"
echo 65536 > "$dev/buffer/length"
echo 1 > "$dev/buffer/enable"
sleep 3
rmmod ltc2308_ctrl && echo "rmmod: ok"
last 2
insmod ./ltc2308_ctrl.ko
sleep 1
./seqcheck -q -p -r 100000 -t 5
last

echo "== 4. C4: remove the overlay while seqcheck streams"
./seqcheck -q -p -r 100000 -t 30 &
pid=$!
sleep 5
de10-overlay remove adc
wait $pid
echo "seqcheck exit: $? (it reports the read error and stops)"
last 2
de10-overlay apply adc
sleep 1
last 3
./seqcheck -q -p -r 100000 -t 5
last
echo "== done"
