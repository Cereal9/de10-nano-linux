#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# fake-adc.py: test scope-stream on the build machine, without the board.
#
#   python3 sw/scope-stream/fake-adc.py DIR &      # makes DIR, then feeds it
#   gcc -O2 -o /tmp/ss sw/scope-stream/scope-stream.c
#   SCOPE_TEST_ROOT=DIR /tmp/ss -P 8091            # open http://127.0.0.1:8091/
#
# Builds in DIR the few sysfs files scope-stream touches (as plain files)
# and a named pipe in place of /dev/iio:device0, then writes adc_stream
# words into it (SEQ in bits 31:16, VALID bit 15, the 12-bit sample) at the
# rate scope-stream writes to sampling_frequency: a 1 kHz sine with noise,
# a one-sample spike now and then, and 7 samples skipped every 5 s so the
# "lost" counter has something to show.
#
# Build scope-stream with -DSCOPE_SELFCHECK as well to have it recompute
# every column of every frame by a full scan and stop on a difference.
import math, os, random, struct, sys, time

root = sys.argv[1]
dev = root + "/sys/bus/iio/devices/iio:device0"
for d in ("/dev", "/buffer", "/scan_elements"):
    os.makedirs((root if d == "/dev" else dev) + d, exist_ok=True)
for path, text in ((root + "/pattern", "0"), (dev + "/name", "ltc2308"),
                   (dev + "/sampling_frequency", "100000"),
                   (dev + "/buffer/enable", "0"), (dev + "/buffer/length", "262144"),
                   (dev + "/scan_elements/in_voltage0_en", "1")):
    if not os.path.exists(path):
        with open(path, "w") as f:
            f.write(text + "\n")
fifo = root + "/dev/iio:device0"
if not os.path.exists(fifo):
    os.mkfifo(fifo)

out = open(fifo, "wb", buffering=0)        # waits here for scope-stream
seq, t0, n, phase = 0, time.monotonic(), 0, 0.0
gap_at = time.monotonic() + 5
while True:
    with open(dev + "/sampling_frequency") as f:
        rate = int(f.read() or 100000)
    chunk = rate // 100                       # 10 ms of samples
    words = bytearray()
    for _ in range(chunk):
        phase += 2 * math.pi * 1000 / rate    # 1 kHz sine
        v = 2048 + 1500 * math.sin(phase) + random.gauss(0, 4)
        if random.random() < 1e-4:
            v = 4000                          # a rare spike, one sample wide
        s = max(0, min(4095, int(v)))
        words += struct.pack("<I", (seq & 0xffff) << 16 | 0x8000 | s)
        seq += 1
    if time.monotonic() > gap_at:             # lose 7 samples every 5 s
        seq += 7
        gap_at += 5
    try:
        out.write(words)
    except BrokenPipeError:
        break
    n += chunk
    sleep = t0 + n / rate - time.monotonic()
    if sleep > 0:
        time.sleep(sleep)
