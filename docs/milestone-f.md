# Milestone F plan: HDMI display

**Status: done 2026-12-20.** Done on the board: F2, first light
([F2 results](#f2-results)); F3, the live waveform over a grid
([F3 results](#f3-results)); F5, text over the screen
([F5 results](#f5-results)); F4, the spectrum under the waveform, straight
from the FPGA's FFT ([F4 results](#f4-results)); F6, all of it at
1280×720 ([F6 results](#f6-results)). F1 is in simulation and the build
([F1 results](#f1-results)).

Goal: a monitor plugged into the board's HDMI port shows the scope
screen, drawn by the FPGA: first colour bars, then a grid and the live
waveform, later the spectrum (after E) and text.

Builds on [milestone-c.md](milestone-c.md) (the sample stream) and on
B's pattern of a Verilog block, an overlay and a kernel driver. Part of
the scope product in [roadmap.md](roadmap.md). E (the FFT) only feeds
F4, so F starts first.

## Why: what the board gives us

The DE10-Nano has no video output of its own. Its HDMI port is driven by
an ADV7513, an HDMI transmitter chip: it takes pixels in parallel (24-bit
RGB, a pixel clock, HSYNC, VSYNC and DE) from FPGA pins and turns them
into the HDMI signal. Two things have to work at once before the monitor
shows anything:

```
                 FPGA                                    ADV7513        monitor
  ┌──────────────────────────────────────────┐         ┌─────────┐
  │ PLL ─► pixel clock ─► video timing ──────┼─ RGB ──►│         │
  │                       (HS, VS, DE, x, y) │  HS/VS  │  HDMI   │──► HDMI
  │                            │             │  DE,CLK │   Tx    │
  │                       colour bars (F1),  │         │         │
  │                       grid + trace (F3)  │         │         │
  │                                          │         │         │
  │ I2C controller ◄─ LW bridge ◄─ Linux ────┼─ I2C ──►│ setup   │
  │ irq ◄────────────────────────────────────┼◄─ INT ──│ hot-plug│
  └──────────────────────────────────────────┘         └─────────┘
```

1. **Video:** the FPGA must produce a valid video mode, a pixel every
   clock with the sync pulses in the right places (F1).
2. **Setup:** the ADV7513 starts powered down. Something must power it
   up over I2C, write a list of required registers, and do it again
   every time a monitor is plugged in (F2).

## Status

| Step | | Done | Evidence |
|---|---|---|---|
| F0 | Plan | 2026-12-19 | This file; accepted when F1 started |
| F1 | Video timing and colour bars | 2026-12-19 | `make sim` 21 passed, 13 of 13 mutations caught, timing met with the HDMI bus constrained ([F1 results](#f1-results)) |
| F2 | I2C controller and `adv7513-scope` driver | 2026-12-19 | Colour bars on the monitor in the right order; replugging brings them back with no command; sysfs `connected 1`, `vic 1`. Needed a fix to mainline `i2c-altera` ([F2 results](#f2-results)) |
| F3 | Grid and waveform | 2026-12-19 | The trace follows the pot on the monitor over the grid; `make sim` 25 passed, 18 of 18 mutations caught; timing met ([F3 results](#f3-results)) |
| F4 | Spectrum view | 2026-12-20 | Waveform and spectrum split on the monitor, drawn with no Linux in the path; the pot moves the DC bin, the FIR removes the interference peak; `make sim` 42 passed, 30 of 30 mutations caught; timing met; E4's and C's stream checks still pass ([F4 results](#f4-results)) |
| F5 | Text layer | 2026-12-19 | Text from Linux (`lwpio text`) over the live trace on the monitor, all 8 colours; `make sim` 30 passed, 20 of 20 mutations caught; timing met ([F5 results](#f5-results)) |
| F6 | 1280×720 | 2026-12-20 | The scope screen at 720p on the monitor, sysfs `vic` 4, text 160 × 45; `make sim` 46 passed (the size-dependent blocks at both sizes), 16 of 16 mutations caught; timing met at 74.25 MHz; E4's and C's stream checks still pass ([F6 results](#f6-results)) |

## Facts this plan relies on

Sources: Terasic's DE10-Nano user manual and `HDMI_TX` demo (system
CD), Analog Devices' *ADV7513 Programming Guide* Rev. 0 (PG) and
*Hardware User's Guide* Rev. 0 (HUG), both on the system CD, and the
pinned kernel source.

| Fact | Source |
|---|---|
| Pixel data `HDMI_TX_D[23:0]`, `HDMI_TX_CLK` (AG5), `HDMI_TX_HS` (T8), `HDMI_TX_VS` (V13), `HDMI_TX_DE` (AD19), all 3.3 V FPGA pins | Manual table 3-13; demo `.qsf` |
| The ADV7513's I2C goes to FPGA pins, not the HPS: SCL `PIN_U10`, SDA `PIN_AA4` (the manual calls them `I2C_SCL`/`I2C_SDA`) | Manual table 3-13; demo `.qsf` |
| Its interrupt goes to an FPGA pin: `HDMI_TX_INT` `PIN_AF11`. Open drain, active low, needs a pull-up | Manual; HUG 6.2.4 |
| I2C address 0x72 (8-bit; 0x39 as Linux writes it): PD/AD low at power-on. The demo uses 0x72 | PG 4.1; HUG 6.1.5; demo `I2C_HDMI_Config.v` |
| The chip is powered down until `0x41[6]` = 0, and that write only works while HPD (monitor present) is high | PG 3, 4.2.1 |
| When HPD goes low the chip powers down and **many registers reset**: everything must be written again on the next plug-in | PG 4.2.1, 4.2.9 |
| Fixed registers to write after every power-up: `0x98`=0x03, `0x9A[7:5]`=0b111, `0x9C`=0x30, `0x9D[1:0]`=0b01, `0xA2`=0xA4, `0xA3`=0xA4, `0xE0`=0xD0, `0xF9`=0x00 | PG table 14 |
| The demo's table does **not** write `0xE0` or `0xF9`, and writes others the PG doesn't list (`0xAB`, `0xD1`, `0xDE`, `0xE4`, `0xFA`). We follow the PG and note each difference | Demo vs PG table 14 |
| Input format: `0x15[3:0]` selects the input ID (0 = 24-bit RGB/YCbCr 4:4:4, separate syncs); `0x16` sets output format, colour depth and input style; `0x18[7]` enables the colour space converter. The demo writes `0x15`=0x20, `0x16`=0x30, `0x18`=0x46 (CSC off) | PG 3, 4.3; demo |
| HDMI rather than DVI: `0xAF[1]`=1 | PG 3, 4.2.2 |
| HPD state in `0x42[6]`, monitor sense in `0x42[5]`; HPD interrupt enable `0x94[7]`, flag `0x96[7]` (write 1 to clear) | PG 4.2.1, table 2 |
| Detected input mode (CEA VIC) in `0x3E[7:2]`: 1 for 640×480 at 60 Hz. A cheap check that our timing is right | PG 4.3, `0x3E` |
| The demo resets its whole sequence whenever INT goes low, which is how it handles plug-in | Demo `I2C_HDMI_Config.v` |
| Quartus Lite 25.1 has Intel's Avalon I2C (Master) core, `altera_avalon_i2c` | `~/altera_lite/25.1std/ip/altera/altera_avalon_i2c` |
| Mainline driver for that core: `i2c-altera`, compatible `altr,softip-i2c-v1.0`; needs `reg`, `interrupts`, `clocks`; optional `clock-frequency`. Was not enabled in our kernel config; F2 builds it as a module | `drivers/i2c/busses/i2c-altera.c`; binding `i2c-altera.txt`; `out/build/linux/.config` |
| Mainline also has a DRM driver for this chip (`adv7511`, compatible `adi,adv7513`). It expects a DRM display pipeline we don't have, so we use our own compatible and don't build it | `drivers/gpu/drm/bridge/adv7511/` |
| 640×480 at 60 Hz (VESA, CEA VIC 1): pixel clock 25.175 MHz (25.2 also used), 800×525 total, HS 96 px after a 16 px front porch, VS 2 lines after 10, both sync pulses active low | VESA DMT / CEA-861; Terasic's `vpg.v` uses the same numbers (it counts sync first, so its offsets differ) |

Still to check before F1/F2 (written here so they don't get lost):

- ~~the PLL settings for 25.175 MHz~~: answered in F1, a fractional PLL
  gives a 39.718 ns period, 25.177 MHz (Terasic's demo uses 25.000);
- ~~the exact `0x15`/`0x16`/`0x18` values~~: answered in F2 from PG
  tables 15 and 16: `0x15[3:0]` = 0 (input ID 0, R on `D[23:16]`, G on
  `D[15:8]`, B on `D[7:0]`), `0x16` = 0x30, `0x18[7]` = 0. The demo's
  `0x15` = 0x20 differs only in `[7:4]`, the I2S sample rate;
- ~~pull-ups on I2C and `HDMI_TX_INT`~~: not checked in the schematic.
  F2 turns on the FPGA's weak pull-ups on all three pins, and the bus
  and interrupt work with them;
- ~~the `altera_avalon_i2c` core's parameters~~: answered in F2, 4-entry
  FIFOs and `sda_in`/`scl_in`/`sda_oe`/`scl_oe` ports, so the top level
  makes the pins open drain.

## Design choices

1. **The FPGA draws the screen** (roadmap choice): no Linux graphics
   stack. The display keeps running if Linux is busy, and drawing is the
   FPGA work this milestone is for.
2. **Start at 640×480, 60 Hz.** The lowest pixel clock (25 MHz), easy
   timing, every monitor takes it. Higher modes come in F6.
3. **Linux sets up the ADV7513, through a driver** (decided 2026-12-19).
   An I2C controller in the FPGA (`altera_avalon_i2c` on the lightweight
   bridge, mainline `i2c-altera` driver) and our own small I2C device
   driver, `adv7513-scope`:
   - writes the power-up sequence at probe, from a table in C you can
     read and change without rebuilding the FPGA;
   - takes the ADV7513's INT as an interrupt, and on plug-in powers the
     chip up and writes the table again;
   - shows in sysfs whether a monitor is connected and which mode the
     chip detects (`0x3E`).

   The other way, a Verilog state machine that writes the table (what
   Terasic's demo does), works without Linux, but every change means a
   new bitstream, and it is the demo again.
4. **One design: extend `hw/adc`** instead of a new `hw/hdmi`. F3 needs
   the sample stream and the display in one bitstream anyway; adding the
   video now avoids a merge later. The ADC parts stay as they are and C's
   tests (`seqcheck`, `dma-bringup.sh`) are rerun after each build to
   prove nothing broke.
5. **Small blocks with their own testbenches, then the top**, as in B
   and C: `video_timing.v`, `colour_bars.v`, then (F3)
   `scope_capture.v`, `scope_frame_buf.v` and `scope_render.v`.

## Steps

### F0. Plan

This file. **Done when** reviewed, and the "still to check" list is
answered or moved into the step that needs it.

### F1. Video timing and colour bars

- `hw/ip/video/rtl/video_timing.v`: counters for x and y, HS, VS, DE,
  parameters for the mode (so F6 only changes numbers).
- `hw/ip/video/rtl/colour_bars.v`: eight vertical bars from x.
- Testbenches that count: 800 clocks a line, 525 lines a frame, HS low
  for 96 clocks at the right place, DE high for exactly 640×480 pixels a
  frame.
- PLL for the pixel clock in the `hw/adc` top level.

**Done when** `make sim` and `make hdl-lint` pass and `hw/adc` builds
with timing met. Nothing on the board yet.

#### F1 results

2026-12-19. Blocks in `hw/ip/video/` (its README has the table and what
each testbench checks); wired into `hw/adc/de10_nano_adc.v`.

- `video_timing.v`: x and y count from the first visible pixel, so they
  are screen coordinates; all outputs leave from one rank of flip-flops.
  The mode is parameters, sync polarity included.
- `colour_bars.v`: the eight test-card bars, one pipeline stage that
  delays DE and the syncs with the colour.
- Testbenches measure the outputs rather than copy the counters:
  640×480 for three frames and a tiny 8×5 mode with positive syncs for
  6 737 frames; every pixel of two frames against a hand-written colour
  table. `make sim`: 21 passed. `make hdl-lint`: clean.
- Mutation check (scratch copy, 13 bugs: porches one pixel off, an
  inverted sync, a frame one line short, x off by one, a late
  `frame_start`, R and G swapped, colour in blanking, a sync not passed
  through, a dropped first pixel, ...): **13 of 13 caught**.

In `hw/adc`:

- Pixel clock from a fractional PLL (`altera_pll`) on the 50 MHz
  input: 39.718 ns, 25.177 MHz, 0.01% from 25.175. Its own reset,
  released when the PLL locks.
- The ADV7513 samples the bus on the rising edge of `HDMI_TX_CLK`, which
  is the pixel clock **inverted**, sent out through a DDIO register, so
  the edge falls in the middle of each pixel. Constrained in the `.sdc`
  as a generated clock with the chip's 1 ns setup / 0.7 ns hold
  (Hardware User's Guide AC table).
- Build: timing met. HDMI bus setup slack 17.6 ns, hold 18.3 ns (about
  half a pixel each, as intended); pixel-clock internal paths 33.9 ns;
  the rest unchanged (worst setup still 1.01 ns on `FPGA_CLK1_50`, B's
  ADC pins). 1 266 ALMs (3%), 1 PLL of 6.
- The fitter's "72 pins without location" critical warning is the HPS
  DDR3 pins, whose places are fixed by the HPS; not new.
- First try at the constraint named the PLL clock with a wildcard that
  matched nothing, so Quartus dropped the HDMI timing without failing
  the build. Fixed with the exact clock name, and `build-fpga.sh` now
  stops the build when Quartus ignores any constraint in the design's
  own `.sdc` (checked against this first run's log: 4 warnings, fails;
  the fixed run and `hw/base`: none, pass).

Nothing loaded on the board: with the ADV7513 still powered down the
screen would stay dark until F2.

### F2. I2C controller and `adv7513-scope` driver: first light

- Platform Designer: `altera_avalon_i2c` on the lightweight bridge,
  its interrupt and the ADV7513's INT (inverted, so active high) on
  `f2h_irq0`. Tri-state buffers for SCL/SDA in the top level.
- Kernel: `CONFIG_I2C_ALTERA=m` in the config fragment.
- Overlay: the I2C controller node, and the ADV7513 under it at 0x39.
- `drivers/adv7513/`: probe, interrupt, sysfs, the register table.
- Bring-up order on the board: the bus first (the driver's probe
  reads the chip ID, since the rootfs has no `i2c-tools`), then the
  driver.

**Done when** colour bars show on the monitor; unplugging and plugging
the cable back brings them back with no command; sysfs reports the
monitor and VIC 1.

**This is when the monitor is needed.**

#### F2 results

Done on the board on 2026-12-19, with the monitor on the board's HDMI
port (HDMI, not DVI: `dvi=0` worked).

| What | Result |
|---|---|
| Build | Timing met: HDMI bus setup slack 17.6 ns, hold 18.3 ns; no ignored `.sdc` constraints. 1,802 ALMs (4 %), 122 pins |
| Chip | `ADV7513, chip ID 0x7511, revision 0x13` |
| First light | Colour bars, the eight in the right order (white to black) |
| sysfs | `connected 1`, `powered 1`, `vic 1` (the chip sees 640×480 at 60 Hz, so the F1 timing is right), `setups 1` |
| Replug | The picture came back with no command. Six interrupts; `setups` went to 4 because the plug's contacts bounce (HPD low, high, low, high), and each setup writes the same values |

What it took, besides the plan's steps:

- **A fix to mainline `i2c-altera`.** The first try read the chip ID as
  `0x1313` and every register as `0x13`. Writes landed (`12 34` to
  `0x01..0x02` read back as `02 34`; only `0x01[3:0]` is writable) and a
  missing device got a NACK, so the bus was fine. The ADV7513 resets
  its register pointer on a STOP (HUG 6.6.2), so a register read needs
  a repeated START between writing the register number and reading.
  `i2c-altera` ended every message with a STOP and disabled the core
  in between, so every read came from register 0x00.
  [`bsp/kernel/patches/0002-i2c-altera-repeated-start-between-messages.patch`](../bsp/kernel/patches/0002-i2c-altera-repeated-start-between-messages.patch)
  ends a write with a STOP only when it is the last message and keeps
  the core enabled for the repeated START. Reads end with a STOP as
  before.
- **The ADV7513's INT as a PIO interrupt.** A 1-bit input PIO at
  `0xFF200030` with its own level interrupt (`f2h_irq0[3]`, SPI 43).
  The top level inverts INT so that 1 means "interrupt", and
  `gpio-altera` makes it an interrupt controller the driver uses
  through `interrupts-extended`.

What the FPGA design and Linux now have, for reference:

| Address | Block | Interrupt | Linux |
|---|---|---|---|
| `0xFF200030` | `hdmi_int_pio`, 1 input (INT, inverted) | `f2h_irq0[3]`, SPI 43 | `gpio-altera` |
| `0xFF2000C0` | `hdmi_i2c`, Intel's Avalon I2C master, 100 kHz | `f2h_irq0[2]`, SPI 42 | `i2c-altera` (module, patched) |
| I2C 0x39 | ADV7513 | through `hdmi_int_pio` | [`drivers/adv7513/adv7513_scope.c`](../drivers/adv7513/adv7513_scope.c) |

### F3. Grid and waveform

The FPGA draws the ADC's live waveform over a graticule, with no
software in the path: from the ADC pins to the screen is Verilog only.
Linux is untouched; it can still change the sample rate through the
`ltc2308` driver's `sampling_frequency`, which also sets the timebase.

```
50 MHz domain                                   │  pixel clock domain
                                                │
ltc2308_ctrl ─sample,valid─> scope_capture ─────┼─> scope_frame_buf ──> scope_render ─> HDMI pins
                SW[3:1] ──> (samples a column)  │   (two banks of      ^
                                                │    640 columns)      │ x, y, DE, syncs
                                                │                  video_timing
```

The blocks, each with a self-checking testbench in `hw/ip/video/tb/`:

| Block | Clock | What it does |
|---|---|---|
| `scope_capture.v` | 50 MHz | Waits for a trigger, then reduces every N samples to one column, `{max, min}`, and writes 640 of them. N = 2^SW[3:1] (1 to 128). Trigger: rising through mid-scale (2048) after the signal was at least 64 counts below it; if none comes within one sweep's worth of samples it starts anyway (auto), so a DC level such as the pot still draws |
| `scope_frame_buf.v` | both | Two banks of 640 × 24 bits in block RAM (written at 50 MHz, read at the pixel clock). The capture side fills the back bank; the display side swaps banks only at the start of a frame, so a picture never mixes two sweeps (no tearing). A request/acknowledge toggle pair, each through two flip-flops, carries the swap across the clock domains |
| `scope_render.v` | pixel | For each pixel: reads its column, turns `{max, min}` into screen rows (0 V at the bottom, 4.095 V at the top), joins it to the previous column so a steep edge is a line and not dots, and picks the colour: trace yellow, centre lines mid grey, the 10 × 8 grid (64 × 60 pixel divisions) dotted dark grey, else black. Three pipeline stages, syncs delayed to match |

Simulation also draws one frame of a test sine wave to an image
(`out/build/sim/scope_frame.ppm`), so the picture can be looked at
before the board.

**Not in F3:** settable trigger level and edge (G1), pre-trigger,
registers for Linux, text (F5). The trigger here is fixed so a periodic
signal stands still; G1 makes it settable.

**Done when** the testbenches pass with their mutations caught, timing
is met, and on the board the trace follows the pot on the monitor with
SW[3:1] changing the timebase.

#### F3 results

Done on 2026-12-19.

| What | Result |
|---|---|
| Simulation | `make sim`: 25 passed. `tb_scope_render` checks all 614,400 pixels of two frames against its model; `tb_scope_frame` draws the whole chain's frame (below) |
| Mutations | 18 of 18 caught (trigger edge, hysteresis, auto timeout, min/max order, timebase held, sweep length, bank handshake, joining rule, row scale, pipeline delay, grid) |
| Build | Timing met: 50 MHz setup slack 1.014 ns (as before), pixel clock 24.458 ns, HDMI bus 17.604 / 18.302 ns; no ignored `.sdc` constraints. 1,965 ALMs (5 %); the two banks are 49,152 bits in 5 M10K blocks |
| Board | After reloading the overlay the ADV7513 driver set the chip up again by itself (`vic 1`). The trace follows the pot; grid, centre lines and border as drawn in simulation. SW[3:1] all up: one screen sweeps in about 8 s, as expected at 10 kHz |

![One frame from tb_scope_frame: a triggered test sine over the grid](f3-scope-frame.png)

What the tests found:

- **A real bug in `scope_capture`.** On the clock after `sweep_done`
  the capture was in WAIT, but `scope_frame_buf`'s `ready` only drops on
  the clock after `done` (its `req` toggles then), so the capture saw
  the old `ready = 1` and re-armed into the bank about to go on screen.
  Fix: WAIT is never left on the `sweep_done` clock. The testbench's
  `ready` now behaves as the buffer's, which is how it was found.
- **Two tests that were too kind** (mutations they missed at first):
  `tb_scope_frame_buf` now writes on the very first clock `ready` rises
  after a swap, which fails if `ready` rose before the bank flipped; and
  `tb_scope_render` puts a full-scale word in the column read during
  blanking just before x = 0, so a column 0 joined to it would show.

### F5. Text layer

Letters and numbers over the scope screen (timebase, trigger level,
frequency), written by Linux and drawn by the FPGA. The screen is a grid
of 80 × 30 character cells, 8 × 16 pixels each (640 / 8, 480 / 16); each
cell holds a character and a colour. Text is drawn over the trace and
the grid, and the rest of a cell is transparent, so the waveform shows
between the letters.

```
50 MHz domain                                     │  pixel clock domain
                                                  │
Linux ─ LW bridge ─> text_regs ─we, addr, data────┼─> text_buf ──cell──┐
                     (0x100)  ─enable─────────────┼────────────────┐   │
                                                  │                v   v
video_timing ─x, y, DE──┬─> scope_render ─rgb, syncs (3 clocks)─> text_render ─> HDMI pins
                        └─────────────────────────────────────────^  (font_rom inside)
```

The blocks, each with a self-checking testbench in `hw/ip/video/tb/`:

| Block | Clock | What it does |
|---|---|---|
| `font_rom.v` | pixel | 128 glyphs of 8 × 16 pixels (ASCII, and CP437's symbols in 0x01..0x1F, 0x7F), one byte a row, from the kernel's `lib/fonts/font_8x16.c` (GPL-2.0, the VGA ROM font). Generated by `hw/ip/video/gen_font_rom.py` into an initialised array, so simulation and Quartus need no data file. 2048 × 8, registered read |
| `text_buf.v` | both | 2400 cells of 10 bits, `{colour[2:0], char[6:0]}`, in block RAM written at 50 MHz and read at the pixel clock (as `scope_frame_buf`, without the banks: a character simply changes when written). Starts as all spaces |
| `text_regs.v` | 50 MHz | Avalon-MM slave on the lightweight bridge, 64 bytes: ID, CTRL.ENABLE, GEOM (80 × 30), ADDR, DATA. Set ADDR once, then each DATA write fills a cell and steps ADDR, so a string is one write a character. Platform Designer component in `text_regs_hw.tcl` |
| `text_render.v` | pixel | For each pixel: the cell (row × 80 + column), the glyph row from `font_rom`, the pixel's bit, and the mix: ink takes the cell's colour, else `scope_render`'s pixel. Four stages; its output flip-flops drive the HDMI pins |

Choices:

- **A colour a cell.** 7 bits of character (the font has 128 glyphs) and
  3 of colour make 10 bits, which costs no more block RAM than a plain
  byte: a 4096-deep memory is four M10K blocks either way (2048 × 5
  shape, two across and two deep). The palette is fixed: white, yellow,
  cyan, green, magenta, red, light blue, grey.
- **Address and data registers, not a mapped window.** A window of one
  word a cell needs 16 KB of the bridge; the address/data pair fits in
  64 bytes, like the other blocks, with `hw/sim/avalon.vh` as it is.
  Auto-increment keeps a string at one bus write a character (80 for a
  full row).
- **Aligned to `scope_render`.** `text_render` takes the same x, y and DE
  from `video_timing`, and needs three clocks to know whether a pixel is
  ink (cell read, font read, bit); `scope_render` also needs three. So
  the ink and `scope_render`'s outputs meet in step, and one more stage
  mixes them and drives the pins (they keep their fast output registers).
  The whole picture moves one clock later than in F3, syncs included,
  which the monitor can't see.
- **No double buffer.** A write in the middle of a frame can at worst
  show a character half old, half new for one frame (16 ms).

Register map (byte offsets; 32-bit registers, 32-bit accesses):

| Offset | Name | | Bits |
|---|---|---|---|
| `0x00` | ID | RO | `0x5458_0100`: "TX", version 1.0 |
| `0x04` | CTRL | RW | `[0]` ENABLE, 1: the text is drawn (reset 1) |
| `0x08` | GEOM | RO | `[7:0]` columns (80), `[15:8]` rows (30) |
| `0x0C` | ADDR | RW | `[11:0]` next cell, row × 80 + column (reset 0) |
| `0x10` | DATA | WO | `[6:0]` character, `[10:8]` colour. Writes cell ADDR, then ADDR + 1, back to 0 after 2399. Reads 0 |
| `0x14`–`0x3C` | | | reserved, read 0 |

Pipeline of `text_render`, one pixel a clock:

| Stage | |
|---|---|
| 0 | `video_timing`'s x, y, DE; cell address = (y / 16) × 80 + x / 8 |
| 1 | `text_buf`'s registered read: the cell; font address = {char, y % 16} |
| 2 | `font_rom`'s registered read: the glyph row; colour and x % 8 carried along |
| 3 | ink = DE & ENABLE & row[7 − x % 8], and its colour; `scope_render`'s outputs arrive |
| 4 | rgb = ink ? colour : `scope_render`'s rgb; DE and syncs from `scope_render` (the outputs) |

So the HDMI outputs are `video_timing`'s four clocks late. ENABLE comes
from the 50 MHz side through two flip-flops.

Simulation also draws one frame of the whole chain with text over a test
sine (`out/build/sim/text_frame.ppm`).

**Not in F5:** a Linux driver for the text (`lwpio text` writes the
registers for now), automatic readouts (the FPGA measuring
frequency or Vpp itself), text sizes other than 8 × 16, a cursor,
blinking, scrolling, background colours.

**Done when** the testbenches pass with their mutations caught, timing
is met, and on the board text written to the registers from Linux shows
over the trace in the right place and colour, and CTRL.ENABLE = 0 hides
it.

On the board, with no driver yet, `lwpio text` writes the registers
(the board has no `devmem`):

```sh
sudo lwpio text                          # ID 0x54580100, 80 x 30 cells, on
sudo lwpio text clear                    # every cell a space
sudo lwpio text 0 1 1 "DE10-Nano scope"  # row 0, column 1, yellow
sudo lwpio text off                      # CTRL.ENABLE = 0: the text goes
```

#### F5 results

Done on 2026-12-19.

| What | Result |
|---|---|
| Simulation | `make sim`: 30 passed (25 before, plus 5). `make hdl-lint`: clean |
| `tb_font_rom` | Five glyphs byte for byte against `font_8x16.c` ('A', '0', 'g', '~', 0x7F), space and NUL blank, and all 2048 bytes by ink count (3951) and a position-weighted sum, both computed from the C file; registered read |
| `tb_text_buf` | Two real clocks: all 4096 cells blank at start, a pattern in all 2400 cells read back, no write without `we`, one-cell writes, read latency one clock |
| `tb_text_regs` | Through the bus: ID, GEOM, reset values, ENABLE, ADDR read back and stepping, char and colour bits into the cell and nothing else, one RAM write a DATA write, the wrap from 2399 to 0, reads and reserved addresses write nothing |
| `tb_text_render` | `video_timing` drives it; every cell a different glyph and colour (all 128 and all 8). Every pixel of two frames against a model (cell address, glyph row, bit order, palette, transparency), black in blanking, outputs four clocks late; a frame with ENABLE = 0 is background only |
| `tb_text_frame` | The whole chain on its two clocks: strings in four colours written through `text_regs` with `avalon.vh`, a wrap at the last cell, `scope_render` with a sine column model. Every pixel of a frame is ink in its colour or exactly `scope_render`'s pixel; each of the 71 characters has ink; the picture below |
| Mutations | **20 of 20 caught** (scratch copy, one bug at a time, the five text testbenches): a font byte, font rows shifted, a write without `we`, the buffer starting as 'A', no auto-increment, the wrap one cell late, colour from the wrong bits (in the registers and in the renderer), ENABLE reset 0, any bus write strobing the RAM, a wrong ID, a mirrored glyph, x % 8 not delayed, rows of 64 cells, glyph row from y / 2, ENABLE ignored, ink in blanking, a wrong palette entry, DE one clock early, opaque cells |
| Build | Timing met: 50 MHz setup slack 1.014 ns (as before), pixel clock 29.643 ns, HDMI bus 17.584 / 18.302 ns; no ignored `.sdc` constraints. 2,143 ALMs (5 %, F3: 1,965). Quartus made `font_rom` a ROM in 2 M10K (16,384 bits), not logic; `text_buf` is 5 M10K; 18 of 553 RAM blocks in all |
| Board | `lwpio text` finds ID `0x54580100`, 80 × 30 cells. Strings in six colours over the live trace in the right cells, including the last one (row 29, column 79); the trace shows between the letters and is drawn under them where they cross; the ADV7513 still sees VIC 1 with the extra pipeline stage |

![One frame from tb_text_frame: text in four colours over a test sine](f5-text-frame.png)

What the tests found:

- **Simulation speed.** The first `font_rom` was a 1,100-entry case
  statement; Icarus evaluated it every clock and `tb_text_render` took
  2 min 20 s. The same ROM as an array filled in an initial block takes
  17 s, and the build report confirms Quartus still makes it a ROM in
  block RAM.

### F4. Spectrum view

The monitor shows the waveform in the top half and its spectrum in the
bottom half, like the web page (layout decided 2026-12-20). The spectrum
comes straight from `fft_stream`'s bins inside the FPGA: no Linux, no
DMA, no ring. Linux still picks the window and the FIR (`fft_regs` CTRL,
the IIO device's `window` and `fir`), and the screen shows whatever the
FFT computes.

```
50 MHz domain                                          │  pixel clock domain
                                                       │
fft_stream ─bin_valid, bin, re, im─> spec_mag ─────────┼─> scope_frame_buf ──> spec_render ─┐
            (every frame, 365/s      (log2 |X|, 8 bits) │   (CW 9, DW 8:       ^             │ mux by half
             at 373 kHz)                               │    512 bins)         │ x, y, DE   v
                                                       │                     video_timing  scope_render ─> text_render ─> HDMI
                                                       │                                  (V_ACTIVE 240)
```

The blocks, each with a self-checking testbench in `hw/ip/video/tb/`:

| Block | Clock | What it does |
|---|---|---|
| `spec_mag.v` (new) | 50 MHz | For each bin: the magnitude by "alpha max plus beta min", `max(|re|,|im|) + 3/8 min(|re|,|im|)` (−0.24 to +0.57 dB, no multiplier), then its base-2 logarithm as 5.3 fixed point: the leading one's position is the whole part, the three bits after it the fraction (rounded down, at most 1.3 dB). Together within −1.55 and +0.6 dB of the true |X| in dB. Out: bin number, 8-bit level, valid; a frame is written only when the back bank is free (`ready` at bin 0), so a picture never mixes two frames |
| `scope_frame_buf.v` (F3, reused) | both | A second copy, CW 9 and DW 8: 512 levels a bank, the same tear-free swap in vertical blanking |
| `spec_render.v` (new) | pixel | The bottom half, rows 240 to 479. The plot is 512 pixels wide, x 64 to 575: one bin a column, none dropped, 8 divisions of 64 pixels (each fs/16). The left 64 pixels hold dB labels from the text layer. Vertically 0 dB at the top to −120 dB at the bottom, 2 rows a dB (12 rows an octave of magnitude); 0 dB is a full-scale sine with the Hann window. The trace is cyan and joined column to column like the waveform, over the same grid style. Three stages, like `scope_render`, so the two meet in step. No DE: the plot is inside the visible area, so outside it is black |
| `scope_render.v` (F3, unchanged) | pixel | Instantiated with V_ACTIVE 240: the waveform, its grid and its scale fit the top half by parameter |

In the top level a 2-to-1 multiplexer takes `scope_render`'s pixel for
rows 0–239 and `spec_render`'s for rows 240–479, and that goes into
`text_render` as its background, as `scope_render`'s did in F5. The text
layer stays on top of both halves (rows 0–14 and 15–29 of cells).

Simulation draws one frame with a test spectrum (a sine and the noise
floor) to `out/build/sim/spec_frame.ppm`, to look at before the board.

**Not in F4:** averaging or peak hold, a settable dB range or zoom,
markers, the rectangular window's reference (its 0 dB sits 6 dB higher;
the label can say which window). These are G work.

**Done when** the testbenches pass with their mutations caught, timing
is met, C's and E's board tests still pass, and on the monitor: the
spectrum under the waveform; the pot moves the DC bin; the FIR (sysfs
`fir`) removes the 31 kHz interference; and the spectrum keeps drawing
with `scope-stream` stopped and the FFT's DMA off.

#### F4 results

| What | Result |
|---|---|
| Simulation | `make sim`: 42 passed. `tb_spec_mag` (levels exact to the model and within −1.45 to +0.56 dB of the true magnitude; frames whole or skipped), `tb_spec_render` (every pixel of two frames), `tb_spec_frame` (the split screen, picture in `out/build/sim/spec_frame.ppm`: never two spectra mixed) |
| Mutations | **30 of 30 caught** (17 in `spec_mag`, 13 in `spec_render`). The first run missed 7: four were logic that could not change the picture (a DE check and two range checks inside a plot that lies in the visible area; `>=` and `>` at the 0 dB clip, which give the same row), now removed or left as they are; three were gaps in the tests (reset with bin 0 in the pipeline, bin 0 joined to bin 511, `lower` outside DE), now covered |
| `hw/adc` build | Timing met: 50 MHz setup slack 1.014 ns, pixel clock 28.6 ns. 3,625 ALMs (9 %, +176), 39 RAM blocks (+1), 6 DSP blocks (none added: no multiplier) |
| Nothing broke | `e4-test.sh` on the F4 bitstream: every PATTERN spectrum equal to the model at 365 frames/s; both rings at once, `seqcheck` 11.9 M samples, 0 lost; guard words unchanged |
| The monitor | The waveform in the top half, the spectrum in the bottom half with the dB labels from `lwpio text` in the left margin; drawn with `scope-stream` stopped and the FFT's DMA off (no Linux in the path). **The pot moves the DC bin** with the waveform's level; **the FIR** (sysfs `fir` 1) **removes the interference peak** above its cutoff, and it comes back with `fir` 0 |

### F6. 1280×720

**One fixed mode, 1280×720 at 60 Hz (720p)** (decided 2026-12-20). Every
monitor has its own native resolution, so F6 doesn't aim at one: 720p
(CEA-861 VIC 4) is a mode every HDMI monitor and TV takes and scales to
its panel, as they take 640×480 now. A prototype doesn't need more.
Asking the monitor (EDID) and switching modes at run time needs a pixel
clock that can change and the layout in registers: several times the
work, left for after the release.

720p, CEA-861 timing: 1280 visible + 110 front porch + 40 sync + 220
back porch = 1650 clocks a line; 720 + 5 + 5 + 20 = 750 lines; both
syncs positive; **74.25 MHz** pixel clock (60.00 frames a second).

What changes (the blocks already take the screen size as parameters,
F1's design choice; F6 is mostly numbers):

| Part | 640×480 now | 720p |
|---|---|---|
| Pixel clock | 25.175 MHz, `altera_pll` | 74.25 MHz, same PLL (fractional) |
| `video_timing` | defaults | the 720p numbers above |
| Waveform, top half | `scope_capture` 640 columns, buffer CW 10; `scope_render` 640 × 240, divisions 64 × 30 | 1280 columns, CW 11; 1280 × 360, divisions 128 × 45. A sweep covers twice the samples at the same SW[3:1] |
| Spectrum, bottom half | `spec_render` 512 bins in 512 columns from x = 64; 240 rows, 2 rows a dB | each bin 2 columns wide, 1024 columns from x = 128; 360 rows, 3 rows a dB (a level is 2.25 rows), 20 dB lines every 60 rows. `spec_render` gets parameters for these instead of fixed numbers |
| Text layer | 80 × 30 cells of 8 × 16 | 160 × 45 cells (7,200; `text_buf` and its address grow to 13 bits through `text_regs` and the Platform Designer conduit). GEOM reports it, so `lwpio text` follows |
| Constraints | | the same clock relations; HDMI_TX_CLK's half period is now 6.7 ns against the chip's 1 ns setup and 0.7 ns hold |
| `adv7513-scope` | | no change expected (no mode-specific register); sysfs `vic` should read 4 |

Block RAM grows from 39 to about 55 of 553 blocks (the waveform's two
banks of 2,048 × 24 bits and the text's 8,192 cells). The risk is timing:
the pixel paths have 13.5 ns instead of 39.7 ns. The renderers are
already three or four registered stages; if a path fails, it gets one
more stage, with the syncs delayed to match.

Tests: every block testbench keeps its 640×480 run and gets a 720p one
where the size matters (`video_timing`, `scope_render`, `spec_render`,
`text_render`, `text_regs`); the three frame testbenches draw at 720p
and write their pictures at that size. Mutations as before.

**Done when** the testbenches pass at 720p with their mutations caught,
timing is met at 74.25 MHz, C's and E's stream checks still pass, and on
the monitor: 1280×720 (sysfs `vic` 4), the waveform and spectrum with
text, the pot moving both, the FIR clearing the interference peak.

#### F6 results

| What | Result |
|---|---|
| Simulation | `make sim`: 46 passed. `video_timing`, `scope_render`, `spec_render`, `text_render` and `text_regs` run at 640×480 and at 720p (`_720` wrappers include the same testbench with other parameters); `tb_spec_frame` draws the 720p split screen (`out/build/sim/spec_frame.ppm`) |
| A bug the 720p runs found | `scope_render` and `text_render` reset HSYNC and VSYNC to 1, right for 640×480's negative syncs but a false sync pulse for 720p's positive ones until the first frame. The syncs are no longer reset: they follow `video_timing`, which holds them idle in reset for either polarity (as `colour_bars` already did). Both testbenches now check the syncs during reset |
| Mutations | **16 of 16 caught** in what F6 changed (`spec_render`'s bin width, offset, rows a level, 20 dB lines and divisions; the sync reset in both renderers; `text_regs`' 13-bit ADDR, wrap and ID). The first run missed 2, sync resets nothing checked in reset; now covered |
| `hw/adc` build | Timing met: pixel clock setup slack 3.811 ns of 13.47 ns, hold 0.430 ns; HDMI_TX_CLK 4.442 ns; 50 MHz 1.014 ns. 3,572 ALMs (9 %), 51 RAM blocks (+12), 8 DSP blocks (+2). `text_buf`'s 8,192-cell start-up loop needs `VERILOG_CONSTANT_LOOP_LIMIT` raised in the `.qsf` |
| Nothing broke | `f6-test.sh` (runs `e4-test.sh`): every PATTERN spectrum equal to the model at 365 frames/s; both rings at once, `seqcheck` 11.9 M samples, 0 lost; guard words unchanged |
| The monitor | 1280×720: `adv7513-scope` sysfs `connected 1`, `vic 4`, with no driver change; `lwpio text` reports version 1.1, 160 × 45 cells. The waveform on top, the spectrum below, the dB labels level with the grid lines; confirmed on the monitor |

## Risks

- **No picture and no clue why.** Mitigation: the steps are ordered so
  each half can be checked alone. F1's timing is proven in simulation;
  in F2 the chip's own registers (`0x42` HPD, `0x3E` detected VIC) say
  whether the chip sees the monitor and our video before we look at the
  screen. (It worked: F2 found its fault, in `i2c-altera`, this way.)
- **I2C pins are shared or need a pull-up we don't have.** Not shared
  (manual table 3-13); the FPGA's weak pull-ups are on and the bus
  works.
- **The monitor doesn't take 640×480 over HDMI.** Rare; most do. A
  second monitor or a TV as a fallback.

## Open questions

- ~~HDMI or DVI~~: HDMI (F2).
- ~~The monitor's native resolution~~: not needed; F6 is fixed 720p (2026-12-20).
