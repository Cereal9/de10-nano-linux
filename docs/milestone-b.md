# Milestone B plan: ADC controller and single-sample driver

Goal: turn the 10 kΩ pot on `ADC_IN0` and read the voltage from Linux
with `cat /sys/bus/iio/devices/iio:device*/in_voltage0_raw`, through a
Verilog ADC controller, a register block with an interrupt, and a kernel
driver you wrote. On the way, the 8 FPGA LEDs show the pot as a bar
graph with no Linux involved.

Part of [end-goals.md](end-goals.md), option 1. Milestone C (DMA and the
live web plot) builds on this.

Wiring: [pot-wiring.svg](pot-wiring.svg). Board test:
[adc-bringup.md](adc-bringup.md). Blocks and results:
[hw/ip/ltc2308/README.md](../hw/ip/ltc2308/README.md).

## Status

| Step | | Done | Evidence |
|---|---|---|---|
| 0 | Simulation setup | 2026-12-12 | `make sim`, `make wave`, `make hdl-lint` |
| 1 | LTC2308 model | 2026-12-12 | `tb_ltc2308_model`; cross-checked against Terasic's controller |
| 2 | ADC controller | 2026-12-13 | `tb_ltc2308_ctrl` and one testbench per block |
| 3 | LED bar graph on the board | 2026-12-13 | `hw/adc` timing met; LED bar follows the pot on the board |
| 4 | Register block and interrupt | | |
| 5 | `lwpio adc` | | |
| 6 | Overlay and IIO driver | | |
| 7 | Tests and docs | | |

## Facts this plan relies on

Checked against the LTC2308 datasheet (rev B, system CD
`Datasheet/ADC/2308fb.pdf`) and the DE10-Nano user manual (v2.6, August
2023):

| Item | Value | Source |
|---|---|---|
| SCK | up to 40 MHz | datasheet, fSCK |
| CONVST high | ≥ 20 ns | tWHCONV |
| Conversion | 1.3 µs typ, **1.6 µs max** | tCONV |
| Acquisition | ≥ 240 ns, 7th SCK↑ to next CONVST↑ | tACQ |
| SDO valid after SCK↓ | ≤ 12.5 ns | tdDO |
| SDO hold after SCK↓ | ≥ 4 ns | thDO |
| SDI setup / hold around SCK↑ | ≥ 0 ns / ≥ 2.5 ns | tSUDI, tHD |
| Input absolute maximum | AVDD + 0.3 V (5.3 V on this board) | absolute maximum ratings |
| SDI | sampled on SCK↑, 6 bits: S/D, O/S, S1, S0, UNI, SLP | Figure 8, Table 1 |
| SDO | 12 bits, MSB first, straight binary in unipolar mode | Figures 8, 11 |
| Pipelining | the SDI word sets up the **next** conversion; SDO returns the **previous** one | pin description, SDO |
| `ADC_IN0` single-ended, unipolar | SDI = `1 0 0 0 1 0` | Table 1 |
| Input range | 0 to 4.096 V, 1 mV per LSB | manual 2.2, datasheet |
| FPGA pins | CONVST `PIN_U9`, SCK `PIN_V10`, SDI `PIN_AC4`, SDO `PIN_AD4`, 3.3 V | manual Table 3-12; same in Terasic's ADC demo `.qsf` |
| ADC chip on the board | U32 | manual Figure 3-23 |
| Shared inputs | `ADC_IN0`–`ADC_IN5` are also Arduino A0–A5 | manual 3.6.4 |
| Header | J15, lies sideways on the board: pin 1 VCC5 (top right, "1 ▼"), pin 2 `ADC_IN0` (below it), pin 10 GND (bottom left) | manual Figures 3-22, 5-4 |

Not checked yet (checked in the step that needs it):
- The GIC number of the first FPGA-to-HPS interrupt (`f2h_irq0[0]`), for
  the overlay. Source: Cyclone V HPS TRM, interrupt controller chapter.
- Whether `CONFIG_IIO` is already `y` or `m` in the built kernel (the
  ADXL345 driver needs it, so probably).

## Design choices

- **Clock:** everything runs on the 50 MHz `FPGA_CLK1_50`. SCK is
  50 MHz / 4 = 12.5 MHz, made as a registered output, not by gating the
  clock. Terasic's demo gates its clock (`ADC_SCK = enable ? clk : 0`),
  which works but is bad practice in an FPGA. At 12.5 MHz, SDO has 40 ns
  per half-cycle to arrive, so its 12.5 ns output delay plus board delay
  is easily met. A faster SCK is a later optimisation if C needs it.
- **Timing margin:** the controller waits the 1.6 µs **maximum** tCONV
  (80 cycles) plus 2 cycles of margin, not the typical 1.3 µs.
- **Sample rate:** a programmable divider, default 10 kHz. One sample
  takes about 3 µs, so the hardware limit with this SCK is around
  300 ksps. The pot doesn't need more; milestone C will.
- **Source impedance:** the pot's worst-case output impedance is 2.5 kΩ
  (at mid travel). The datasheet asks the input to settle within tACQ,
  which a slow sample rate gives plenty of slack for. This is why
  Terasic's demo also runs slow (100 kHz).
- **One channel to start:** `ADC_IN0` only, but the register map leaves
  room for all 8.

## Steps

Each step ends with something you can run. Steps 1–4 need no board.

### 0. Simulation setup

- `hw/ip/ltc2308/rtl/` for the controller, `hw/ip/ltc2308/tb/` for its
  testbenches. Shared IP goes under `hw/ip/`, so `hw/base` and later
  designs can both use it.
- Make targets:
  - `make sim`: build and run every testbench with Icarus Verilog,
    exit non-zero if any fails.
  - `make wave TB=<name>`: open that testbench's `.vcd` in GTKWave.
  - `make hdl-lint`: Verilator `--lint-only -Wall` on the RTL (not the
    testbenches).
- Output in `out/build/sim/`, which `make clean` already removes.
- `make deps-hdl` installs the three tools. The sim targets check for
  them, not `check-host.sh`, so `make image` doesn't need them.

**Done when:** `make sim` runs a smoke testbench and passes. (Removed
once the real testbenches existed.)

### 1. LTC2308 model (testbench only)

A behavioural model of the ADC chip, written from the datasheet, used
only in simulation. It:
- checks CONVST high ≥ 20 ns, that nothing clocks SCK during tCONV, and
  tACQ before the next CONVST; any violation fails the test
- captures the 6-bit SDI word and checks it against Table 1
- returns a voltage you set from the testbench, per channel, with the
  datasheet's one-conversion pipelining

Writing the model first means the controller is tested against the
datasheet, not against itself.

### 2. ADC controller RTL

`ltc2308_ctrl.v`: every sample period it pulses CONVST, waits tCONV,
clocks 12 bits in from SDO while sending the SDI word, then outputs
`sample[11:0]`, `channel[2:0]` and a one-cycle `valid`. The first result
after reset is discarded (pipelining). It is structural: a sequencer
(`ltc2308_fsm.v`) and building blocks from `hw/ip/common/` (timer, SCK
generator, shift registers, output register), each with its own
testbench. See `hw/ip/ltc2308/README.md`.

**Done when:** `make sim` passes with the model at 0 V, full scale and
mid-scale, with the timing checks on, and `make hdl-lint` is clean.

### 3. LED bar graph on the board (first hardware test)

A new design `hw/adc/`, copied from `hw/base`, plus the controller. With
**SW0 up**, LED[7:0] show `ADC_IN0` as a bar (0.512 V per LED: 0 V all
off, 3.84 V and up all 8); with SW0 down, the LEDs belong to `led_pio`
as before. Pin assignments and the SDC for the four ADC pins are added
here. New blocks: `reset_sync` (power-on reset) and `bar_graph`, in
`hw/ip/common/`.

Before wiring: Terasic's own controller (system CD,
`Demonstrations/FPGA/ADC`) was run against `ltc2308_model.v` as an
independent check of the model. It read all 8 channels back exactly with
no timing violations. See `hw/ip/ltc2308/xcheck/`.

**Board test:** `docs/adc-bringup.md`. Meter checks, then wiring, then
load, then flip SW0 and turn the knob. **Passed 2026-12-13.**

### 4. Register block and interrupt

An Avalon-MM slave around the controller, added to Platform Designer as
a custom component (`_hw.tcl`) at `0xFF200030` on the lightweight
bridge. Register map (32-bit, draft):

| Offset | Name | Contents |
|---|---|---|
| 0x00 | `ID` | fixed magic and version, so software can check the design |
| 0x04 | `CTRL` | enable, IRQ enable |
| 0x08 | `STATUS` | data-ready (write 1 to clear), overrun |
| 0x0C | `DIV` | sample period in 50 MHz cycles |
| 0x10 | `DATA0` | latest `ADC_IN0` sample, 12 bits |
| 0x14–0x2C | `DATA1`–`DATA7` | reserved for the other channels |

The IRQ line is level high while data-ready and IRQ enable are both set.
In `soc_system.tcl`: `F2SINTERRUPT_Enable true`, IRQ 0 of `f2h_irq0`.
Simulated with a small Avalon bus task set in the testbench.

**Done when:** `make sim` covers register reads and writes and the IRQ.

### 5. Bring-up with lwpio (no driver yet)

`lwpio adc` reads `ID`, enables the block and prints `DATA0` in a
loop. This proves the registers on the real board before any kernel
code, the same way `lwpio` did for `hw/base`.

### 6. Overlay and IIO driver

- `hw/adc/adc.dtso`: the PIOs as in `base.dtso`, plus the ADC node with
  `reg`, `interrupts` (GIC number checked in the TRM) and a
  `compatible` string.
- Driver: an IIO driver with one channel, `in_voltage0_raw` and
  `in_voltage_scale` (1 mV per LSB). A read enables IRQ, waits for
  data-ready with a completion (with a timeout), and returns `DATA0`.
- Kernel config: confirm `CONFIG_IIO`.

**Done when:** on the board, `in_voltage0_raw` tracks the pot from
about 0 to 4095, and `/proc/interrupts` shows the IRQ count rising by
one per read.

### 7. Tests and docs

- `board-test.sh`: if the `hw/adc` overlay is applied, check the IIO
  device exists and reads a value in range.
- `docs/fpga.md`: a `hw/adc` section like the one for `hw/base`.
- Measure and write down: time for one `in_voltage0_raw` read, and the
  maximum single-read rate. These are milestone B's numbers.

## Decisions needed before step 6

1. **Where the driver lives.** (a) An out-of-tree module in the repo,
   e.g. `drivers/de10-adc/`, built by a new `make modules` against the
   pinned kernel and installed into the image. Faster to change. (b) A
   kernel patch in `bsp/kernel/patches/`, built with the kernel. Closer
   to mainline. Recommendation: (a) now, (b) if you ever want to
   upstream it.
2. **`compatible` string.** Something like `"de10,ltc2308-ctrl"`. Any
   vendor prefix works for an overlay you own; only upstreaming needs a
   registered one.
