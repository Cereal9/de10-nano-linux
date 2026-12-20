# Milestone E plan: FFT and filter in the FPGA

**Status: done 2026-12-20.** Plan accepted 2026-12-19
([decisions](#decisions)). E1's model, golden data and frame benchmark
are done ([E1 results](#e1-results)); its board recording and live CPU
run were dropped, E5 works the load out from measured parts. E2, the FIR block, passes simulation and fits
([E2 results](#e2-results)). E3, the FFT block, runs on the board and
matches the model ([E3 results](#e3-results)). E4, spectra to Linux by
DMA next to the raw samples, passes 10 minutes on the board with nothing
lost and every frame equal to the model, and the web page shows the
spectrum ([E4 results](#e4-results)). E5 compares it with the ARM, without
FFTW (dropped 2026-12-20): the FPGA frees the CPU and answers sooner, but
is not shown to beat the ARM's best code per frame
([E5 results](#e5-results)).

Goal: the FPGA turns the live ADC stream into a spectrum, 1024 points at
a time, and sends it to Linux next to the raw samples (and, in F4, to the
HDMI screen). A small FIR low-pass filter comes first, as a warm-up in
fixed-point maths. At the end one number says by how much the FPGA beats
the ARM cores at the same work.

Builds on [milestone-c.md](milestone-c.md) (the sample stream, the DMA
ring, `scope-stream`) and [milestone-f.md](milestone-f.md) (F3's blocks on
the same `sample, valid` wires; F4 draws this milestone's spectrum). Part
of the scope product in [roadmap.md](roadmap.md#e-accelerator-fft-and-filter).

## Why: what C and F left

Today every sample goes two ways, both without any maths on it: to Linux
by DMA (C) and to the monitor as a waveform (F3). A spectrum needs a
Fourier transform of each block of samples. The ARM can do that in
software, but then it pays for every frame in CPU time. The FPGA can do
it beside the stream, at the rate the samples arrive, and hand Linux the
finished result.

```
50 MHz domain                                                          │ pixel clock
                                                                       │
ltc2308_ctrl ─sample,valid─┬─> adc_stream ──DMA──> ring 1: samples (C) │
                           │                                           │
                           ├─> scope_capture ─> scope_frame_buf ───────┼─> scope_render ─> HDMI
                           │                                           │        ^
                           │   (E2)     (E3)                (E4)       │        │ (F4)
                           └─> [FIR] ─> fft_core ──bins──┬─> fft_stream ──DMA──> ring 2: spectra
                   PATTERN ─┘  optional               │               │
                   (test ramp)                        └──magnitude────┼─> spectrum buffer (F4)
                                                                       │
ring 2 ─> ltc2308 driver ─> /dev/iio:deviceM ─> scope-stream ─> browser: spectrum view
```

New in this milestone: the FIR, the FFT core and `fft_stream`. The
samples to Linux (ring 1) and the waveform on the monitor stay exactly as
they are.

## Status

| Step | | Done | Evidence |
|---|---|---|---|
| E0 | Plan | 2026-12-19 | This file; the open questions decided ([decisions](#decisions)) |
| E1 | Software reference | 2026-12-19 | Fixed model within 48 counts of the DFT (of 2²¹); float FFT 294 µs a frame on the board with NEON; golden files from `make sim`. The board recording and the live load run were dropped (2026-12-20); E5 uses measured parts instead ([E1 results](#e1-results)) |
| E2 | FIR filter block | 2026-12-19 | `tb_fir_lowpass` bit for bit against the model, 16 of 16 mutations caught; alone in Quartus: 1 DSP, 271 ALMs, 10.7 ns slack at 50 MHz ([E2 results](#e2-results)) |
| E3 | FFT block | 2026-12-19 | On the board: 16 PATTERN frames, both windows, CHECK equal to `fftref`'s; CYCLES 6,725 (134.5 µs a frame); 37 of 37 mutations caught; timing met ([E3 results](#e3-results)) |
| E4 | In the data path | 2026-12-20 | 10 minutes with both rings at the top rate: 218,630 spectra, all equal to the model, and 227.6 M samples, 0 lost on either; the page shows the spectrum, the pot moves the DC bin, the FIR removes a 31 kHz peak; 29 of 29 mutations caught ([E4 results](#e4-results)) |
| E5 | Benchmark | 2026-12-20 | 134.5 µs a frame in the FPGA against 294 µs for our C FFT on the ARM; at 30 spectra a second about 1 % of the board's CPU against about 15 %, and 0 % for the HDMI screen. FFTW dropped, so no claim against tuned ARM code ([E5 results](#e5-results)) |

## Facts this plan relies on

Checked on 2026-12-19 against the local Quartus install
(`~/altera_lite/25.1std`), this repository and the DE10-Nano user manual
(system CD, `manual.txt`).

| Fact | Source |
|---|---|
| Quartus Lite 25.1std ships Intel's FFT IP: `altera_fft_ii`, "FFT II", version 25.1, Cyclone V in its supported families | `ip/altera/dsp/altera_fft_ii/altera_fft_ii_hw.tcl` (`SUPPORTED_DEVICE_FAMILIES`), `altera_fft_ii.properties` |
| Its core RTL comes with OpenCore Plus files (`src/rtl/ocp/*.ocp`, 14 of them); FIR Compiler II's directory has none (not compiled, so not proven free) | `find ip/altera/dsp -name '*.ocp'` |
| **In Lite, FFT II runs only in evaluation mode.** A test synthesis (1024 points, variable streaming, fixed point, 16-bit input and twiddles, for the 5CSEBA6) reported: "Intel FPGA IP Evaluation Mode feature is turned on" for "FFT/IFFT" (warnings 12188, 12190); "will stop functioning in 1 hour after device is programmed" (265069); "The output signals source_real, source_imag will go low when the evaluation time expires" (265074); "can be extended indefinitely by using tethered operation" (265071, a JTAG cable kept connected). The IP cores summary lists its licence type as "OpenCore Plus" | `qsys-generate` and `quartus_map` run in a scratch directory, `map.log` and `fft_sys.map.rpt` |
| The install holds no IP licence file: `licenses/` has only the third-party licences of the tools Quartus bundles | `ls ~/altera_lite/25.1std/licenses/*` |
| Quartus can't write netlists of a design with a time-limited core (error 204012), and the programmer must stay connected for tethered mode (209059) | `quartus/common/misc/msg_index.xml` |
| FFT II at 1024 points, variable streaming, 16-bit: 11 DSP blocks (9 "Independent 27x27", 2 "Sum of two 18x18"), 104,548 block memory bits, 4,020 ALUTs, 7,776 registers. Synthesis numbers, with the evaluation logic and its JTAG hub included | same test synthesis, `fft_sys.map.rpt` |
| The 5CSEBA6 has 41,910 ALMs, 112 DSP blocks, 553 RAM blocks (M10K), 5,662,720 block memory bits. `hw/adc` today (after F3) uses 1,965 ALMs (5 %), 11 RAM blocks, 81,992 bits, **0 DSP blocks**, 1 PLL of 6 | `out/build/fpga/adc/output_files/de10_nano_adc.fit.summary` |
| The DSP blocks have an 18x18 mode and a 27x27 mode | DSP usage summary of the FFT II test synthesis |
| Sample rate: `DIV` 50 MHz cycles per sample, reset 5,000 (10 kHz), clamped to ≥ 134 (373,134 Hz, about 373 ksps). The driver's `sampling_frequency` is 50 MHz / DIV | `hw/ip/ltc2308/rtl/ltc2308_regs.v` (`MIN_DIV`, `RST_DIV`), `ltc2308_ctrl.v` (why 134), `hw/adc/soc_system.tcl`, `drivers/ltc2308/ltc2308_ctrl.c` |
| `scope-stream` runs at 100 kHz by default | `docs/milestone-c.md` (C5) |
| ADC: LTC2308, 12 bits, input 0 to 4.096 V; `sample` is 0 to 4095 at 1 mV a count | Manual ("12-Bit Resolution, 500Ksps … Input Range: 0V ~ 4.096V"); driver `in_voltage_scale` = 1 |
| `sample` (12 bits) and a one-clock `valid` leave `ltc2308_ctrl` on the 50 MHz clock; `adc_stream`, `bar_graph` and `scope_capture` all tap them there | `hw/adc/de10_nano_adc.v` |
| Lightweight bridge map: PIOs at 0x00–0x30, `adc_regs` 0x40, `adc_stream` 0x80, `hdmi_i2c` 0xC0. FPGA interrupts `f2h_irq0[0..3]` used; `f2h_irq0[n]` is GIC SPI 40 + n | `hw/adc/soc_system.tcl`; `docs/milestone-c.md` (facts) |
| `dma_writer` takes words from a `sync_fifo` and writes them to a ring in DDR, one word per two clocks (25 M words/s), with the three safety rules of C (wrap in hardware, never overwrite unread data, interrupt only after the write responses) | `hw/ip/common/rtl/dma_writer.v`, header |
| Pushing words into the IIO buffer costs about 405 ns a word in the driver (C7). 373 k words/s is about 15 % of the board's CPU | `docs/milestone-c.md`, C7 results |
| The pinned kernel (6.18.67) supports more than one IIO buffer per device (`iio_device_attach_buffer`, `IIO_BUFFER_GET_FD_IOCTL`) | `src/linux/include/linux/iio/buffer.h`, `include/uapi/linux/iio/buffer.h` |
| CPU: dual-core Cortex-A9 at 800 MHz | Manual ("800MHz Dual-core ARM Cortex-A9 processor") |
| Kernel: `CONFIG_VFPv3=y`, `CONFIG_NEON=y` | `out/build/linux/.config` |
| Cross compiler: GCC 15.2, defaults `--with-arch=armv7-a+fp --with-float=hard`, so no NEON unless asked for | `arm-linux-gnueabihf-gcc -v` |
| `sw/` tools are built `-O2 -static`, one C file each, no extra libraries | `Makefile`, rule for `$(SW_TOOLS)` |
| No FFT library in the board image; no Python either | `bsp/rootfs/packages.txt`, `packages.lock` |
| Build host: `libfftw3` runtime for amd64 only, no `fftw3.h`, no armhf packages (`dpkg --print-foreign-architectures` is empty); `python3` without numpy; `iverilog` 12 and `verilator` 5.032 | `dpkg -l`, host checks |
| `seqcheck` can't save samples (options `-r -t -p -f -q` only) | `sw/seqcheck/seqcheck.c` |
| Testbenches pass by printing `PASS`; `+outdir=` tells them where to write files | `bsp/scripts/run-sim.sh` |

Still to check (written here so they don't get lost):

- which flags make GCC use NEON for `float` loops (the board reports
  `neon vfpv3 vfpd32` in `/proc/cpuinfo`, checked 2026-12-19) (GCC's manual says
  NEON isn't fully IEEE, so it may need `-funsafe-math-optimizations`);
- the M10K width modes, to turn the bit counts below into block counts.
  E3's fit report gives the real number;
- how a testbench finds its golden data files: `$readmemh` paths are
  relative to where `vvp` runs; `run-sim.sh` may need a `+datadir=`
  argument like `+outdir=`;
- with two DMA masters on the FPGA-to-HPS bridge, what Platform
  Designer puts between them, and that `AWCACHE` and `AWPROT` are still
  as C3 checked them (E4, in the generated interconnect, as in C3);
- whether the ADC input has any anti-alias filter (not looked for in
  the schematic). Without one, anything above half the sample rate
  folds back into the spectrum.

## Numbers for 1024 points

One spectrum frame is 1024 samples. It gives 512 useful bins (0 to 511),
each `fs / 1024` wide.

| Sample rate | Bin width | One frame lasts | Frames a second |
|---|---|---|---|
| 10 kHz (reset default) | 9.77 Hz | 102.4 ms | 9.8 |
| 100 kHz (`scope-stream` default) | 97.7 Hz | 10.24 ms | 97.7 |
| 373,134 Hz (DIV 134, the top) | 364.4 Hz | 2.744 ms | 364.4 |

At the top rate a new sample comes every 134 clocks of 50 MHz, so a
frame takes 137,216 clocks to arrive. The FFT below needs roughly 6,800
clocks for one frame (estimate; E3 measures it). So even a simple, slow
FFT has about 20 times more time than it needs. That is why this plan
picks the simplest architecture, not the fastest.

## Design choices

1. **Our own FFT, built from small blocks, not Intel's FFT II.**
   FFT II in Lite is evaluation-only (facts above): one hour after the
   board is programmed its outputs go low, unless a JTAG cable stays
   connected. The scope must run alone, so that rules it out for the
   product without a paid licence. It would also be a black box: the
   point of this milestone is to understand the FFT, as B was for the
   ADC. Our own needs a few hundred lines of Verilog in five small
   blocks, each with a testbench, and fits easily (estimate below).

   For the record, the FFT II path would be: generate it in Platform
   Designer (variable streaming, fixed point), feed it 1024-sample
   packets on Avalon-ST, take bins out, compare against E1 in
   simulation with Intel's simulation model, then build and accept the
   one-hour limit or buy a licence. Not planned further.

2. **1024 points, real input fed as complex with the imaginary part 0.**
   1024 is what the roadmap suggests and what the screen can show (512
   bins against 640 pixel columns). The size is a parameter, so 4096
   (finer bins, four times the memory) is a rebuild, not a redesign.
   Rejected: the "real FFT" trick (a 512-point complex FFT plus a
   post-processing pass) halves the work, but adds a stage that is hard
   to test, and the FPGA has 20 times the time it needs anyway.

3. **Iterative radix-2, decimation in time, one butterfly per clock.**
   A radix-2 FFT of 1024 points is 10 stages of 512 butterflies. A
   butterfly takes two values `a`, `b` and a twiddle factor `W` (a point
   on the unit circle) and gives `a + b·W` and `a − b·W`. One butterfly
   block does all 5,120 of them in turn, reading from one RAM and
   writing to the other, then the two RAMs swap roles for the next stage
   (ping-pong). Each RAM uses both of its ports in the same direction
   (two reads, or two writes), so one butterfly a clock never needs a
   third port.
   - Decimation in time takes its input in bit-reversed order and gives
     its output in natural order. Bit reversal of an address is just its
     10 wires in reverse order: no logic. Natural order out suits the
     DMA and the screen.
   - Rejected: a pipelined streaming FFT (one butterfly a stage, 10 in
     all, a new frame every 1024 clocks). Ten times the multipliers for
     speed we can't use. Radix-4: fewer stages, but a butterfly with
     four inputs and three twiddles, harder to understand and test.

4. **No overflow by construction: 24-bit data, no scaling.** Each stage
   can at most double a value, so the worst case after 10 stages is
   1024 times the largest input: all 1024 samples at −2048 give
   bin 0 = −2²¹. Every value inside the FFT is a partial sum of the same
   kind, so 23 bits are always enough; 24 leave a guard bit for
   rounding. Nothing can overflow, so no saturation logic and nothing to
   test for it.

   | Signal | Format | Range |
   |---|---|---|
   | ADC sample | unsigned 12 bits | 0 to 4095 (1 mV a count) |
   | Centred sample | signed 12 bits, sample − 2048 | −2048 to 2047 |
   | Window coefficient | unsigned 16 bits, fraction (Q0.16) | 0 to 65535/65536 |
   | Windowed sample, FFT input (real) | signed 24 bits | within ±2048 |
   | Twiddle `W` | two signed 18 bits, Q1.16 (cos, −sin) | −1.0 to +1.0 (1.0 = 65536) |
   | Inside the FFT, each of re and im | signed 24 bits | within ±2²¹ |
   | Bin out, each of re and im | signed 24 bits | within ±2²¹ |

   Rounding is the same everywhere: add half (1 << 15), then shift right
   arithmetically by 16. The C model does exactly this on integers, so
   hardware and model must match bit for bit. Rejected: scaling by ½
   each stage (16-bit data, cheaper) loses small signals in the
   rounding; block floating point (FFT II's option) needs an exponent
   per frame and makes bit-exact checking harder.

5. **Hann window from a ROM, switchable off.** Without a window, a tone
   that doesn't fall exactly on a bin smears across the whole spectrum.
   Hann is the common default for a scope. A `CTRL` bit turns it off
   (rectangular), which tests need: a tone exactly on a bin then gives
   one clean bin. Hann halves the amplitude (coherent gain 0.5); the
   display corrects for it, not the FPGA. Other windows (flat-top,
   Blackman-Harris) are just another ROM, later.

6. **The FFT sits beside the stream in the FPGA, with its own DMA ring.**
   It taps `sample, valid` like `scope_capture` does. A new block,
   `fft_stream`, at `0xFF200140` (F5's text registers took `0x100`) with interrupt `f2h_irq0[4]` (GIC SPI
   44), holds its registers and a second `dma_writer` that writes
   spectrum frames into a second ring in DDR. Platform Designer puts
   both DMA masters on the FPGA-to-HPS bridge.
   - Rejected: spectrum words in `adc_stream`'s ring. It mixes two kinds
     of data, breaks the SEQ check that proves no sample is lost, and
     ties the spectrum to the sample ring's pace.
   - Rejected: a memory-to-memory accelerator the CPU feeds. The CPU
     would move every sample twice, and it isn't "on the live stream".
   - Rejected: Linux reading bins over the lightweight bridge: C2
     measured what one bus read per word costs.

7. **Send only the frames Linux needs; count all of them.** The FFT
   computes every frame. A register `FRAME_DIV` sends one frame in N to
   the ring (reset: a value for about 30 frames/s, set by the driver).
   At C7's 405 ns a word, sending every frame at the top rate would
   cost as much CPU as the raw samples (about 15 %); 30 frames/s is
   about 1 %. `FRAME_DIV` = 1 sends every frame, for E5 and tests.

8. **One frame = one 4 KiB block.** 512 bins × (re, im) × 4 bytes =
   4096 bytes, exactly C's block size, so one block interrupt is one
   frame. Each 32-bit word: `[23:0]` the value (re or im, signed),
   `[31:24]` the frame number mod 256, so a lost or torn frame shows,
   like SEQ in C. Bin 512 (Nyquist) is dropped; for real input the
   imaginary parts of bins 0 and 512 are always 0.

9. **A test input in the FPGA: PATTERN.** The pot only gives DC, and
   there is no signal generator at hand (C6). A `CTRL` bit replaces the
   ADC sample with a 12-bit counter that steps on each `valid`, like
   `adc_stream`'s PATTERN. A ramp has a known spectrum, and the C model
   computes each frame exactly, so the board can check every PATTERN
   frame bit for bit, the way `seqcheck -p` checks every sample.

10. **The golden reference is a C model of the hardware.** E1 writes the
    FFT twice in C: a fixed-point model doing the same integer steps as
    the RTL (the golden data, which E3 must match exactly), and a
    `double` DFT computed the slow, obvious way (the truth, to measure
    how close the model is). The same C file runs on the host (golden
    data for simulation) and on the board (the benchmark).

11. **Linux sees spectra as a second IIO device, from the same driver.**
    `ltc2308_ctrl.c` already has the ring, the block interrupt, the
    `RPTR`/`WPTR` handshake and a clean stop. A second `iio_dev` named
    `ltc2308-fft` reuses them; the DT node gets a third `reg` and
    `interrupts` entry. `scope-stream` finds it by name, as it finds the
    first. Alternatives: a second buffer on the same IIO device (the
    kernel supports it, but userspace needs an extra ioctl), or a
    character device with `mmap` (C's fallback). Decided: the second IIO device ([decisions](#decisions)).

12. **The FIR is a single multiplier used in turn.** At the top rate
    there are 134 clocks between samples, so one multiply-accumulate
    (MAC) unit can do up to about 130 taps a sample. Symmetric low-pass,
    tap count and cutoff chosen in E2 (31 or 63 taps), coefficients from
    a generator into a ROM. A `CTRL` bit puts it in front of the FFT;
    the samples to Linux and to the monitor are not filtered. Its effect
    shows in the spectrum: noise above the cutoff drops.

13. **Small blocks with their own testbenches, then the structural
    top**, as in B, C and F. New IP directory `hw/ip/fft/`.

## Resource estimate

| Part | DSP blocks | Block memory bits |
|---|---|---|
| Butterfly: complex multiply, 24 × 18 bits, 4 multipliers in 27x27 mode | 4 | |
| Window multiply, 12 × 16 bits | 1 | |
| FIR MAC, 12 × 16 bits | 1 | up to 64 taps × 12 + coefficients |
| Input banks, two × 1024 × 12 | | 24,576 |
| Work RAMs, two × 1024 × 48 (re, im) | | 98,304 |
| Twiddle ROM, 512 × 36 | | 18,432 |
| Window ROM, 1024 × 16 (512 with symmetry) | | 16,384 |
| Output FIFO for the DMA, 1024 × 32 | | 32,768 |
| **Total, own FFT and FIR** | **about 6 of 112** | **about 192,000 of 5,662,720 (3.4 %)** |
| For comparison: FFT II alone (synthesis) | 11 | 104,548 |

Estimates. The work RAMs are the most; FFT II uses less memory because
its streaming design doesn't keep two whole frames. F4 adds |X|² (two
more multipliers) and the spectrum display buffer. Logic: a few hundred
ALMs for counters and control.

## The FFT core

```
             (bit-reversed read, window)         stage 0..9: read one RAM, write the other
sample ─> input bank A ─┐                     ┌────────────────────────────────────────┐
          input bank B ─┴─> window ─> RAM X ──┤ 2 reads  ─> butterfly ─> 2 writes      │
          (ping-pong:            ^            │ RAM X ────────^──────────────> RAM Y   │
           one fills,            │            │ RAM Y <───────┼──────────────  RAM X   │
           one is read)    window ROM         └───────────────┼────────────────────────┘
                                                  twiddle ROM ┘ ^ address generator
                                                                     (top, bottom, k)
```

Per frame: a load pass (1024 clocks: read the input bank in bit-reversed
order, centre, window, write RAM X), then 10 stages (512 clocks each plus
the butterfly's pipeline delay, so a stage's last write lands before the
next stage reads), then an output pass (bins 0 to 511, 512 clocks, into
the output FIFO and, in F4, the display). Total about 6,800 clocks,
136 µs at 50 MHz.

The address generator for stage `s` (0 to 9) and butterfly `j` (0 to
511): span = 2^s, top = (j >> s) · 2^(s+1) + (j mod 2^s), bottom = top +
span, twiddle index k = (j mod 2^s) · 2^(9−s). These four lines are
the whole of the FFT's "shape", and they get their own testbench.

## Steps

### E0. Plan

This file. **Done when** reviewed, the open questions decided, and the
"still to check" list answered or moved into the step that needs it.

### E1. Software reference

`sw/fftref/fftref.c`, one C file, built for the host and for the board:

- **Fixed-point model**: the RTL's FFT step by step on integers (load
  pass, 10 stages, rounding as in choice 4). Also the FIR model for E2.
- **Float FFT**: an ordinary radix-2 FFT in `float`, the ARM's "plain C"
  baseline.
- **Double DFT** (host only): each bin as a sum of 1024 terms, the
  textbook formula, slow and obviously right.
- `fftref record`: reads the IIO buffer like `seqcheck` and saves the raw
  words to a file (with the SEQ check, so a recording has no gaps).
- `fftref golden`: writes test vectors as hex files for the testbenches:
  an impulse, DC, a tone exactly on a bin, a tone between bins,
  two tones, full-scale ±2048 alternating (the overflow worst case),
  random noise, PATTERN frames, and one recording from the board. For
  each: input, windowed input, the output of every stage, final bins.
  Per-stage outputs make a mismatch easy to find.
- `fftref bench`: time per frame (`clock_gettime` over 10,000 frames)
  for the float FFT and the fixed model, built `-O2` and with NEON
  flags; and live: the float FFT on every frame of the stream at
  100 kHz and 373 kHz, with the CPU load from `/proc/stat` as in
  `seqcheck`.

The Makefile rule for `sw/` needs `-lm` and, for the NEON build, its
own flags.

**Done when** the fixed model is within a stated error of the double DFT
on every vector (the error measured and written here, which sets E3's
expectations); the board numbers are written down (time per frame for
each build, CPU load to keep up at 100 kHz and 373 kHz: the numbers to
beat); the golden files are generated by `make` and one board recording
is in the repository.

#### E1 results

Done on 2026-12-19: `sw/fftref/fftref.c` with `golden`, `check`,
`fir-rom` and `bench`; built for the host (`make sim` uses it) and for
the board (`make sw`: `fftref`, and `fftref-neon` built
`-O3 -mfpu=neon -ffast-math`).

**Accuracy** (`fftref check`): the largest difference between a bin of
the fixed-point model and the DFT's, in counts of the re or im part,
over the 11 vectors × 2 windows:

| | Worst error | Largest bin in the same frame |
|---|---|---|
| Fixed-point model, rectangular window | 22 counts | 1,573,376 (ramp) |
| Fixed-point model, Hann window | 48 counts | 512,000 (DC) |
| Float FFT | 0.04 counts | |

So the model, and E3's hardware which must match it exactly, is within
48 counts of 2²¹ full scale (2.3 × 10⁻⁵, −93 dB). Most of it is the
window: Hann in 16 bits, rounded. No value goes outside 24 bits
(`fftref` counts them and fails), which checks design choice 4 on every
vector, the alternating full-scale one included.

**Time per frame on the board** (`fftref bench 10000`, 1024 points, Hann,
one core of the Cortex-A9):

| Build | Float FFT | Fixed-point model |
|---|---|---|
| `-O2` | 366 µs | 850 µs |
| `-O3 -mfpu=neon -ffast-math` | 294 µs | 630 µs |
| PC (for scale, `-O2`) | 12.5 µs | 36 µs |

The board's CPU reports `neon vfpv3 vfpd32`. NEON buys 20 %: the
butterfly loop's strides don't vectorise well. FFTW (to build from
source, see [decisions](#decisions)) is the stronger opponent; not done
yet.

What that means for the FPGA: at the top rate (364 frames/s) the float
FFT needs 364 × 294 µs = 10.7 % of one core, so **the ARM can keep up**.
The FPGA's estimate is 136 µs a frame (E3 measures it): about 2× faster
per frame, and it costs the CPU nothing. The win E5 can claim is the CPU
freed and the frame delay halved, not "the ARM can't do it".

**Golden data**: `fftref golden DIR` writes 305 files: for each FFT
vector and window, the input, the RAM after the load pass and after each
of the 10 stages, and the bins; the FIR's vectors in and out; the
coefficients. The board writes the same files byte for byte as the PC
(compared with `cmp`, both builds), so the model's integer maths doesn't
depend on the machine.

Not done, moved to E4 (they need the FFT on the stream or the driver):
`fftref record` (a board recording into the repository) and the live
benchmark (the float FFT on every frame of the stream with the CPU load
from `/proc/stat`).

### E2. FIR filter block

`hw/ip/fft/rtl/fir_lowpass.v`: a sample memory of the last N samples,
the coefficient ROM, one MAC that runs N times per `valid`, rounding,
one output `valid` per input `valid`. Coefficients made by a small
generator (windowed sinc), written as a hex file and as the C model's
table, so both use the same numbers.

`tb_fir_lowpass.v`: the E1 vectors through the block, every output
against the C model bit for bit; an impulse gives back the coefficients
(the definition of a FIR); DC gives the sum of the coefficients; a new
sample arriving at the top rate never catches the MAC mid-sum.

**Done when** `make sim` passes, a mutation check catches every planted
bug (a tap skipped, coefficients reversed, rounding off by one, the
accumulator one bit short, ...), and `hw/adc` builds with timing met. Its
board check comes in E4, through the spectrum.

#### E2 results

Done on 2026-12-19.

| What | Result |
|---|---|
| Block | `hw/ip/fft/rtl/fir_lowpass.v`: a 32-sample history in flip-flops, one MAC used 31 times a sample, rounding and a clamp to 0..4095. Output 36 clocks after the input; samples at least 37 clocks apart (the ADC's are 134) |
| Coefficients | `fir_coef_rom.v`, generated by `fftref fir-rom`: windowed sinc, Hamming window, cutoff 0.1 fs, adjusted to add up to exactly 65536 so DC passes unchanged. Taps 0 and 30 are 0 (the sinc's zeros fall on multiples of 5 taps at this cutoff), so 29 do the work |
| Simulation | `tb_fir_lowpass`: the ROM against `fftref`; nine vectors at a sample every 134 clocks and two at 37, every output equal to the model's; latency; `busy` from the sample to the output; the accumulator's two extremes ("extreme": every positive tap at 4095, then every negative one); impulse, DC and reset checked without the model |
| Mutations | **16 of 16 caught** (scratch copy, one at a time): a tap skipped, coefficients one address off, rounding with half = 1 << 14, the accumulator one bit short, history not cleared at reset, no clamp at 0, no clamp at 4095, accumulator not cleared, sample taken as signed, history read forwards, product not sign-extended, output one clock early, write pointer stuck, `busy` never high, `busy` a stage short, the last product not added |
| Quartus, block alone | 271 ALMs, 476 registers, **1 DSP block**, no block RAM; 50 MHz setup slack 10.7 ns, hold 0.13 ns (slow and fast corners) |

Two things the plan's list didn't hold:

- **Coefficients reversed** isn't a bug here: a linear-phase low-pass is
  symmetric, so reversed is the same filter. "One address off" replaced
  it.
- **A tap skipped** happens to drop tap 30, which is 0; the outputs
  stay right and only the latency check catches it. The block isn't in
  `hw/adc` yet: E4 puts it in the data path, and its build there is
  the timing check the plan asks for.

### E3. FFT block

One block at a time, each with a self-checking testbench in
`hw/ip/fft/tb/`:

| Block | What it does | Its testbench checks |
|---|---|---|
| `fft_addr_gen.v` | Stage and butterfly counters; top, bottom, twiddle index, `last` | Every stage, every `j`, against the formula; each of the 1024 addresses used exactly once a stage |
| `fft_twiddle_rom.v` | 512 × (cos, −sin), Q1.16, from a generated hex file | Every entry against the formula within half an LSB; `W(0)` = 1; `W(256)` = −j |
| `fft_butterfly.v` | Complex multiply `b·W`, round, then `a ± b·W`; pipelined, latency a parameter | Random inputs against a reference in the testbench; corner cases: largest inputs, `W` = 1, −1, ±j; the latency it states |
| `fft_window.v` | Centre (−2048), multiply by the Hann ROM, round; bypass bit | Every entry against the C model's table; bypass gives the centred sample |
| `fft_core.v` | Structural: input banks, load pass, stages, ping-pong, output pass, `CYCLES` counter, PATTERN source | Every E1 vector against the golden files bit for bit, every stage; a new frame arriving while one is computed; reset mid-frame |

Then a minimal `fft_stream` register block (no DMA yet), as C1 came
before C3: `ID`, `CTRL` (EN, WINDOW, PATTERN, FIR), `FRAMES` (frames
computed), `CYCLES` (clocks the last frame took) and `CHECK` (a sum of
the last frame's output words). This keeps the core from being removed
by synthesis, so its timing is real, and gives a first board check: in
PATTERN mode `CHECK` must equal what `fftref` computes.

**Done when** `make sim` passes with every block's mutations caught;
`hw/adc` builds with timing met at 50 MHz; on the board, `lwpio` reads
`CYCLES` (the measured compute time) and a `CHECK` that matches the
model in PATTERN mode.

#### E3 results

Done on 2026-12-19.

| What | Result |
|---|---|
| Blocks | `fft_addr_gen`, `fft_twiddle_rom` and `fft_hann_rom` (generated by `fftref`), `fft_window`, `fft_butterfly`, `fft_ram_tdp`, `fft_ram_sdp`, `fft_core`; then `fft_regs` (0xFF200140) and `fft_stream` (PATTERN, FIR, CHECK) in `hw/adc`. Listed in [hw/ip/fft/README.md](../hw/ip/fft/README.md) |
| Simulation | `make sim`: 37 passed. `tb_fft_core`: 22 golden frames, the RAM after the load pass and after each of the 10 stages and every bin equal to `fftref`'s; overrun, a frame filling while one is computed, reset mid-stage, the ADC's top rate. `tb_fft_stream`: through the bus, PATTERN CHECK for 16 frames, the ADC and FIR paths' bins |
| Mutations | **37 of 37 caught** (scratch copy, one at a time, the six E3 testbenches): three in the address generator, a twiddle and a window entry, four in the window, five in the butterfly, fourteen in the core (bit reversal, drain, stage count, ping-pong, delays, banks, counters, busy), three in the registers, six in `fft_stream` |
| Compute time | **6,725 clocks a frame, 134.5 µs** at 50 MHz (CYCLES, the same in simulation and on the board): load 1,024, 10 stages of 512, output 512, plus pipeline drains. The ARM's float FFT takes 294 µs with NEON ([E1 results](#e1-results)) |
| `fft_core` alone in Quartus | 443 ALMs, 5 DSP blocks, 17 RAM blocks; 50 MHz setup slack 10.3 ns |
| `hw/adc` build | Timing met: 50 MHz setup slack 1.014 ns (as before), pixel clock 29.3 ns, HDMI bus unchanged; no ignored `.sdc` constraints. 3,003 ALMs (7 %), 6 of 112 DSP blocks, 35 of 553 RAM blocks |
| Board | `lwpio fft`: ID `0x46460100`, CYCLES 6,725, DROPPED 0 on the live ADC. `lwpio fft pattern hann` and `rect`: 8 frames each, CHECK equal to `fftref pattern-check` on all 16 (ramp0 to ramp3, twice). The scope screen and text still run beside it |

What the tests found:

- **`busy` dropped two clocks early**: it followed the state machine,
  which goes idle while the last bins are still in the output pipeline.
  A frame's FRAMES and CHECK weren't updated yet when it fell. Now it
  covers the output pass.
- **The FIR needs 37 clocks between samples.** Feeding it every 8 (to
  make the testbench quick) gave no output at all, since each sample
  restarts the sum. The ADC's samples are at least 134 clocks apart, so
  the board is fine; the testbench feeds the FIR path at 40.
- **Two mutations were wrong, not missed**: prepending a digit to a ROM
  word changes nothing when the word is already full width. Rewritten to
  change the value.
- **The first board run said FAIL** because the board had an old
  `fftref` without `pattern-check`; the 16 CHECK values it printed were
  all right. Rerun with the new `fftref`: all OK.

Not in E3: PATTERN frames are checked by a 32-bit sum, not word for
word; E4's DMA brings every bin to Linux, and `fftref` checks them all.

### E4. In the data path

- `fft_stream`: adds `FRAME_DIV`, the output FIFO and a `dma_writer`
  (reused from milestone C), with C's register layout for the
  ring (`DMA_BASE`, `SIZE`, `BLOCK`, `WPTR`, `RPTR`, `STATUS` with OVF,
  ERR, IDLE) and the same rules: a frame that doesn't fit is dropped
  whole and counted, never half written.
- Platform Designer: `fft_stream` at `0x140`, its interrupt on
  `f2h_irq0[4]`, its master on the FPGA-to-HPS bridge.
- Overlay: third `reg` and `interrupts` entry (SPI 44) in the
  `ltc2308` node.
- Driver: the second IIO device `ltc2308-fft` (choice 11), sysfs
  attributes for window, FIR, PATTERN and frame rate.
- `fftref check`: reads frames, checks the frame numbers, and in PATTERN
  mode compares every frame with the model.
- `scope-stream` and the page: a spectrum view under the waveform, in
  dB, bins scaled to the sample rate.

**Done when** 10 minutes in PATTERN mode at the top rate with
`FRAME_DIV` = 1: every frame matches the model, none lost; C's
`seqcheck` still shows 0 lost samples on ring 1 while ring 2 runs; the
page shows the spectrum, the pot moves the DC bin, and turning the FIR
on visibly lowers the noise above its cutoff.

#### E4 as built

Where the build differs from the plan above, and why:

- **The DMA is in `fft_regs`, not `fft_stream`.** `fft_regs` is the
  Platform Designer component, so it is the one that can have a bus
  master and an interrupt, as `adc_stream` has in C. The bins go out of
  `fft_stream` in the top level and back into `fft_regs` through its
  conduit. Inside: a new block, `fft_framer`, then C's `dma_writer`
  (moved to `hw/ip/common/rtl/`, since two IPs use it now).
- **Whole frames by one rule.** `fft_framer`'s FIFO holds exactly one
  frame (512 entries of {number, re, im}, 3 M10K blocks). A frame is
  taken only if that FIFO is empty when its bin 0 arrives; otherwise all
  of it is skipped and LOST counts it. The FIFO only empties as fast as
  the ring has room, so "FIFO not empty" means "the ring is full".
- **Frame number.** Bits 31:24 of each word are `fft_core`'s FRAMES at
  the frame's bin 0. The driver starts the FFT and the DMA with one CTRL
  write after a CTRL = 0, so the first frame in the ring is number 0
  and PATTERN frame n is `fftref`'s ramp(n mod 4).
- **The DMA needs the FFT.** A CTRL write with EN = 0 clears DMA too, so
  the FFT can't be reset under a running DMA (which would leave a frame
  half in the FIFO).
- **Registers** (`fft_regs` 1.1, ID `0x46460101`): the E3 six, then
  STATUS (BLK, OVF, ERR, IDLE) at 0x18, FRAME_DIV at 0x1C (reset 12:
  about 30 frames a second at the top rate), DMA_BASE, SIZE, BLOCK,
  WPTR, RPTR at 0x20 to 0x30 as in `adc_stream`, SENT and LOST at 0x34
  and 0x38. The map is at the top of `hw/ip/fft/rtl/fft_regs.v`.
- **Driver**: `ltc2308-fft` comes from the same `ltc2308_ctrl.ko`, from
  the node's third `reg` and `interrupts` entries. Its ring is 64 KiB
  (16 frames) between two guard blocks, one block (4 KiB) a frame. The
  handler pushes only whole frames whose 1024 words carry one number,
  and counts gaps in the numbers. Sysfs: `window` (hann, rect), `fir`,
  `pattern`, `frame_div` (only while the buffer is off), and read-only
  `frames`, `cycles`, `lost`. With the buffer off the FFT keeps running
  without the DMA, as in E3.
- **`fftref stream [SECONDS]`** rather than `fftref check` (that name was
  taken by E1's model check): reads the frames from `/dev/iio:deviceN`,
  checks each is whole and numbered FRAME_DIV after the last, and in
  PATTERN mode compares every word with the model.
- **`scope-stream`** finds `ltc2308-fft` next to `ltc2308`, sets
  FRAME_DIV to about one spectrum per screen frame at the current
  sample rate, and sends the newest whole frame after each screen frame
  as a second WebSocket message (`SPC1`, the raw bins). The page turns
  them into dB of full scale (a full-scale sine at 0 dB, corrected for
  the window's gain) and draws them under the waveform, 0 to fs/2, with
  the window and FIR as controls and the highest peak above DC shown.

#### E4 results

Board test on 2026-12-19 (`e4-test.sh`, the overlay applied after
removing `base`):

| What | Result |
|---|---|
| Simulation | `make sim`: 39 passed. `tb_fft_framer` (the framer alone) and `tb_fft_dma` (the whole path against a memory model; every PATTERN frame in the ring equal to `fftref`'s) |
| Mutations | **29 of 29 caught**: 14 in `fft_framer`, 15 in `fft_regs`. A first run missed one (FRAME_DIV's count pausing while `en` is 0); `tb_fft_framer` got a case for it |
| `hw/adc` build | Timing met: 50 MHz setup slack 1.014 ns (as before). 3,449 ALMs (8 %, +446), 6 DSP blocks, 38 RAM blocks (+3) |
| Probe | `FFT v1.1, ring 64 KiB, IRQ 52` beside the ADC device; `ltc2308-fft` is `iio:device2` |
| PATTERN, Hann, 373 kHz, FRAME_DIV 1, 30 s | 10,931 frames at 365 a second, every word equal to `fftref`'s; 0 gaps, 0 torn, LOST 0 |
| PATTERN, rectangular, 15 s | 5,465 frames, all equal to the model |
| FRAME_DIV 12, 10 s | 305 frames (about 30 a second), numbered 12 apart, all right |
| Both rings at the top rate, 30 s | `seqcheck -p`: 11.9 M samples, 0 lost, 0 wrong; FFT: 10,931 frames, all right. CPU 28.9 % busy |
| Live ADC, 5 s | 152 frames, whole and in order |
| Every stop | guard words changed: 0 (neither DMA wrote outside its ring) |
| The page (`scope-stream -r 100000`) | The spectrum under the waveform, 30 a second, 0 gaps; `scope-stream` 6 % of a core. **The pot moves the DC bin**: about 0 dB at 3.75 V, −36 dB at 2.04 V (mid-scale, the FFT's zero). **The FIR removes what is above its cutoff**: an interference peak at 30.8 kHz, −62 dB, gone with the FIR on (cutoff 10 kHz at 100 kHz); the highest peak left 5.7 kHz, −75 dB. The noise floor (about −100 dB, the ADC's own) stays |

| 10 minutes, both rings at the top rate (`e4-test.sh long`) | FFT: 218,630 frames at 365 a second, every one equal to the model; 0 gaps, 0 torn, LOST 0. `seqcheck -p`: 227.6 M samples, 0 lost, 0 wrong, CPU 29.7 % busy. Guard words changed: 0 on both rings |

What the board found: the test script applied `adc` while `base` (applied
at boot) still held the FPGA region; the kernel refused it ("I/O error")
and the board hung in the next step. The script now removes `base` first
and stops if the overlay doesn't apply.

### E5. Benchmark

The same work on both sides: window plus 1024-point FFT on real data.

- **Compute time per frame**: FPGA `CYCLES` / 50 MHz against the ARM's
  best E1 build and FFTW, built from source ([decisions](#decisions)).
- **CPU load to get every spectrum** at 373 kHz: the ARM computing them
  (E1 live) against the ARM only reading them from the FPGA
  (`FRAME_DIV` = 1).
- **Latency**: last sample of a frame to the frame in memory (FPGA
  cycles plus DMA, from the counters), against the ARM's time per frame.

**Done when** the three numbers are in this file, and one headline
number with what exactly it compares is in the README.

Honest framing: the FPGA can't make frames faster than the ADC makes
samples, so the live comparison is about CPU freed, and the compute
comparison is about speed. Both go in, and the ARM side gets its best
code (NEON, and FFTW if available), not a slow one.

#### E5 results

Done 2026-12-20, from numbers measured in E1, C7, E3 and E4; no new
board run. **FFTW was dropped** (decided 2026-12-20: it needed a download
and a cross build for one number). So the ARM's side is our own C FFT,
and the per-frame speed is not claimed against tuned ARM code: a library
such as FFTW would likely do a 1024-point FFT on this core in less than
the FPGA's 134.5 µs.

Measured (M) or worked out from measured parts (W):

| | FPGA | ARM (one Cortex-A9 core) |
|---|---|---|
| Time per frame, window + 1024-point FFT | **134.5 µs** (M: `CYCLES` 6,725 at 50 MHz, E3) | 294 µs float, NEON build (M: `fftref bench`, E1); 630 µs for the fixed-point model |
| CPU for every spectrum at 373 kHz (365 a second), whole board | about 14 % (W: 28.9 % with both rings in E4's test 4, less 14.9 % for the raw stream alone in C7) | about 20 % (W: the raw stream, 14.9 %, plus 365 × 294 µs = 10.7 % of one core, 5.4 % of the board) |
| CPU for 30 spectra a second (a screen's worth), whole board | about 1 % (W: 1/12 of the above, `FRAME_DIV` 12) | about 15 % (W: it still reads the whole raw stream to have the samples, 14.9 %, plus 0.45 %) |
| CPU for the spectrum on the HDMI screen | **0 %** (M: F4 draws it with `scope-stream` stopped and the DMA off) | — |
| Delay, last sample of a frame to its spectrum | about 0.16 ms (W: 134.5 µs of FFT plus 1,024 words of DMA, at least 20 µs) | at least 0.29 ms of FFT after the samples arrive, and they arrive in 4 KiB blocks |

What it says:

- The FPGA's FFT is **2.2× faster than our C FFT** per frame, and costs
  the CPU nothing to compute.
- At every frame, the CPU saving is small (about 20 % against 14 % of the
  board): handing 1,024 words a frame to Linux costs about what reading
  the samples does, because the driver pushes one word at a time (C7:
  400 ns a word in `iio_push_to_buffers()`). A bulk push or `mmap` would
  cut that for both paths.
- What a scope needs is a screen's worth, and there the FPGA wins
  clearly: about **1 % of the CPU against 15 %**, because the ARM has to
  read every sample to compute even a few spectra. On the HDMI screen
  it is 0 %.

Headline (README): *the FPGA computes every 1024-point spectrum of the
373 kHz stream in 134.5 µs, 2.2× faster than our C FFT on the ARM, and
shows it on HDMI with no CPU at all; a screen's worth of spectra costs
Linux about 1 % of the CPU against about 15 % to compute them.*

## Risks

| Risk | What happens | Guard |
|---|---|---|
| Model and RTL disagree in the last bit | E3 never passes, or passes by luck | Rounding defined once (choice 4); C's `>>` on negative numbers is implementation-defined, so the model uses one helper function, and the testbench checks every stage, not only the end |
| No AC signal to show | The spectrum is a dull DC spike on the board | PATTERN (choice 9) for checking; a phone or laptop audio output needs a bias to mid-scale, which is G3's front end |
| A benchmark that flatters the FPGA | A headline number that isn't true | Best ARM code; state what is compared (choice in E5) |
| Spectra cost CPU like samples | No CPU saved, E5 says nothing | `FRAME_DIV` (choice 7); E5 measures both ways |
| Two DMA masters disturb each other | Lost samples on ring 1 | `seqcheck` on ring 1 during E4's soak (Done when) |
| Aliasing | False peaks in the spectrum | Not checked yet (still to check); documented, and the FIR doesn't help (it runs after the ADC) |

## Decisions

Made on 2026-12-19 (these were the open questions; each went the recommended way):

| Question | Decision |
|---|---|
| Own FFT or FFT II | **Own** radix-2 FFT from small tested blocks. FFT II runs in OpenCore Plus evaluation mode in Quartus Lite (stops an hour after programming unless tethered by JTAG) |
| ARM opponent in E5 | ~~FFTW built from source into `out/`~~ dropped 2026-12-20 (a download and a cross build for one number); our own C (float, NEON build) only |
| Signal source | **None**: E4 and E5 use the FPGA's PATTERN input and the pot until an analog front end (G3) |
| Spectra in Linux | A **second IIO device**, `ltc2308-fft`, from the same driver |
| Frame rate to Linux | **About 30 frames/s** by default (`FRAME_DIV`), every frame on request |
| FIR (E2) | **31 taps**, low-pass, cutoff **a tenth of the sample rate** |
| Window | **Hann on** by default, a register bit turns it off |
