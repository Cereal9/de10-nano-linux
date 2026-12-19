# Milestone F plan: HDMI display

**Status: in progress.** F1 is done in simulation and in the build
([F1 results](#f1-results)); next is F2, first light on a monitor.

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
| F0 | Plan | | This file, to review |
| F1 | Video timing and colour bars | 2026-12-19 | `make sim` 21 passed, 13 of 13 mutations caught, timing met with the HDMI bus constrained ([F1 results](#f1-results)) |
| F2 | I2C controller and `adv7513` driver | | |
| F3 | Grid and waveform | | |
| F4 | Spectrum view (needs E) | | |
| F5 | Text layer | | |
| F6 | Higher resolution | | |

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
| Mainline driver for that core: `i2c-altera`, compatible `altr,softip-i2c-v1.0`; needs `reg`, `interrupts`, `clocks`; optional `clock-frequency`. **Not enabled** in our kernel config (`# CONFIG_I2C_ALTERA is not set`) | `drivers/i2c/busses/i2c-altera.c`; binding `i2c-altera.txt`; `out/build/linux/.config` |
| Mainline also has a DRM driver for this chip (`adv7511`, compatible `adi,adv7513`). It expects a DRM display pipeline we don't have, so we use our own compatible and don't build it | `drivers/gpu/drm/bridge/adv7511/` |
| 640×480 at 60 Hz (VESA, CEA VIC 1): pixel clock 25.175 MHz (25.2 also used), 800×525 total, HS 96 px after a 16 px front porch, VS 2 lines after 10, both sync pulses active low | VESA DMT / CEA-861; Terasic's `vpg.v` uses the same numbers (it counts sync first, so its offsets differ) |

Still to check before F1/F2 (written here so they don't get lost):

- ~~the PLL settings for 25.175 MHz~~: answered in F1, a fractional PLL
  gives a 39.718 ns period, 25.177 MHz (Terasic's demo uses 25.000);
- the exact `0x15`/`0x16`/`0x18` values for RGB 4:4:4, 8 bits a colour,
  separate syncs, from PG 4.3.2 tables 15 and 16, not just the demo's;
- whether the board has a pull-up on `HDMI_TX_INT` or the FPGA's weak
  pull-up is needed (schematic);
- the `altera_avalon_i2c` core's parameters (FIFO depth, its open-drain
  outputs: the top level needs the tri-state buffers).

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
   and C: `video_timing.v`, `colour_bars.v`, later `trace_buffer.v` and
   `draw.v`.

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
- Bring-up order on the board: `i2cdetect` sees 0x39 before the driver
  exists, then the driver.

**Done when** colour bars show on the monitor; unplugging and plugging
the cable back brings them back with no command; sysfs reports the
monitor and VIC 1.

**This is when the monitor is needed.**

### F3. Grid and waveform

A line buffer the FPGA fills from the sample stream (min/max per
column, as `scope-stream` does), drawn over a graticule. Details planned
after F2.

### F4 to F6

As in [roadmap.md](roadmap.md#f-hdmi-display): spectrum view (after E),
text layer, higher resolution.

## Risks

- **No picture and no clue why.** Mitigation: the steps are ordered so
  each half can be checked alone. F1's timing is proven in simulation;
  in F2 `i2cdetect` and the chip's own registers (`0x42` HPD, `0x3E`
  detected VIC) say whether the chip sees the monitor and our video
  before we look at the screen.
- **I2C pins are shared or need a pull-up we don't have.** Checked in
  the schematic before F2.
- **The monitor doesn't take 640×480 over HDMI.** Rare; most do. A
  second monitor or a TV as a fallback.

## Open questions

- Your monitor: HDMI input or DVI through an adapter (DVI needs
  `0xAF[1]` = 0), and its native resolution (sets the F6 target).
