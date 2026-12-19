#!/bin/sh
# dma-bringup.sh: milestone C3/C4 bring-up on the board. Run as root from
# a directory that holds adc.rbf, adc.dtbo, ltc2308_ctrl.ko and seqcheck:
#
#   sudo sh dma-bringup.sh
#
# Installs the adc design with the DMA master (adc_stream 1.1), reloads the
# overlay, loads the C4 driver by hand, and runs short seqcheck runs:
# DMA with PATTERN data (the C3 pattern test), DMA with ADC data, and the
# old FIFO path for comparison. The driver's "DMA stream stopped" line in
# dmesg reports the guard check (0 = nothing written outside the ring).
# To go back to C1: the old files are saved as *.c1 next to the new ones.
set -eu
cd "$(dirname "$0")"
sync		# first DMA run: if it goes wrong, the disk is clean
echo "== install adc.rbf and adc.dtbo (the old ones saved as *.c1)"
fw=/usr/lib/firmware
[ -f $fw/adc.rbf.c1 ] || cp $fw/adc.rbf $fw/adc.rbf.c1
[ -f $fw/overlays/adc.dtbo.c1 ] || cp $fw/overlays/adc.dtbo $fw/overlays/adc.dtbo.c1
install -m 0644 adc.rbf $fw/adc.rbf
install -m 0644 adc.dtbo $fw/overlays/adc.dtbo
echo "== reload the overlay"
rmmod ltc2308_ctrl 2>/dev/null || true
de10-overlay remove adc 2>/dev/null || true
de10-overlay remove base 2>/dev/null || true
de10-overlay apply adc
echo "== bridges"
for b in /sys/class/fpga_bridge/br*; do echo "$(cat "$b/name") $(cat "$b/state")"; done
echo "== driver"
modprobe kfifo_buf
insmod ./ltc2308_ctrl.ko
sleep 1
dmesg | grep -E 'ltc2308' | tail -4
echo "== C3 pattern test: DMA, PATTERN, 100 kHz, 10 s"
./seqcheck -p -r 100000 -t 10 || true
dmesg | grep -E 'ltc2308' | tail -1
echo "== DMA, ADC data, 10 kHz, 10 s"
./seqcheck -r 10000 -t 10 || true
dmesg | grep -E 'ltc2308' | tail -1
echo "== FIFO path still works: PATTERN, 100 kHz, 10 s"
./seqcheck -f -p -r 100000 -t 10 || true
dmesg | grep -E 'ltc2308' | tail -1
