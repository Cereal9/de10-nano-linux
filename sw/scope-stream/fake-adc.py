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
#
# It also fakes the spectrum device "ltc2308-fft" (milestone E4): a second
# pipe, /dev/iio:device1, gets 1024-word frames as the FPGA writes them
# ({frame number, re} then {frame number, im} for 512 bins), one every
# FRAME_DIV x 1024 samples, from an FFT of the samples above (Hann or
# rectangular, as scope-stream sets `window`). Float here, not the FPGA's
# fixed point: enough to look at the page.
import cmath, math, os, random, struct, sys, time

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
fdev = root + "/sys/bus/iio/devices/iio:device1"
for d in ("/buffer", "/scan_elements"):
    os.makedirs(fdev + d, exist_ok=True)
for path, text in ((fdev + "/name", "ltc2308-fft"), (fdev + "/window", "hann"),
                   (fdev + "/fir", "0"), (fdev + "/pattern", "0"), (fdev + "/frame_div", "12"),
                   (fdev + "/buffer/enable", "0"), (fdev + "/buffer/length", "65536"),
                   (fdev + "/scan_elements/in_voltage0_en", "1")):
    if not os.path.exists(path):
        with open(path, "w") as f:
            f.write(text + "\n")
fifo = root + "/dev/iio:device0"
ffifo = root + "/dev/iio:device1"
for p in (fifo, ffifo):
    if not os.path.exists(p):
        os.mkfifo(p)


def fft(x):
    """Iterative radix-2 FFT of a list of complex numbers (len a power of 2)."""
    n = len(x)
    j = 0
    a = list(x)
    for i in range(1, n):                     # bit-reversed order
        bit = n >> 1
        while j & bit:
            j ^= bit
            bit >>= 1
        j |= bit
        if i < j:
            a[i], a[j] = a[j], a[i]
    size = 2
    while size <= n:
        w = cmath.exp(-2j * math.pi / size)
        for start in range(0, n, size):
            wk = 1
            for k in range(size // 2):
                t = a[start + k + size // 2] * wk
                a[start + k + size // 2] = a[start + k] - t
                a[start + k] += t
                wk *= w
        size *= 2
    return a


def read(path, default):
    try:
        with open(path) as f:
            return f.read().strip() or default
    except OSError:
        return default


hann = [0.5 - 0.5 * math.cos(2 * math.pi * i / 1024) for i in range(1024)]
recent = []                                   # the last samples, for the FFT
fcount, fnum = 0, 0

out = open(fifo, "wb", buffering=0)        # waits here for scope-stream
fout = open(ffifo, "wb", buffering=0)      # scope-stream opens this one next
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
        recent.append(s)
    del recent[:-1024]
    # Spectrum frames: one every FRAME_DIV x 1024 samples, while enabled.
    fcount += chunk
    div = int(read(fdev + "/frame_div", "12"))
    if fcount >= 1024 * div and len(recent) == 1024:
        fcount = 0
        if read(fdev + "/buffer/enable", "0") == "1":
            win = hann if read(fdev + "/window", "hann") == "hann" else [1.0] * 1024
            bins = fft([(recent[i] - 2048) * win[i] for i in range(1024)])
            frame = bytearray()
            for k in range(512):
                for v in (bins[k].real, bins[k].imag):
                    frame += struct.pack("<I", (fnum & 0xff) << 24 | (int(v) & 0xffffff))
            try:
                fout.write(frame)
            except BrokenPipeError:
                pass
        fnum += div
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
