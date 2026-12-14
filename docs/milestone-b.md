# Milestone B plan: ADC controller and single-sample driver

Goal: turn the 10 kΩ pot on `ADC_IN0` and read the voltage from Linux
with `cat /sys/bus/iio/devices/iio:device*/in_voltage0_raw`, through a
Verilog ADC controller, a register block with an interrupt, and a kernel
driver you wrote. On the way, the 8 FPGA LEDs show the pot as a bar
graph with no Linux involved.

Part of the scope product in [roadmap.md](roadmap.md). Milestone C (DMA and the
live web plot) builds on this.

Wiring and board test: [On the board](#on-the-board-wiring-and-tests), at the end. Blocks and results:
[hw/ip/ltc2308/README.md](../hw/ip/ltc2308/README.md).

## Status

| Step | | Done | Evidence |
|---|---|---|---|
| 0 | Simulation setup | 2026-12-12 | `make sim`, `make wave`, `make hdl-lint` |
| 1 | LTC2308 model | 2026-12-12 | `tb_ltc2308_model`; cross-checked against Terasic's controller |
| 2 | ADC controller | 2026-12-13 | `tb_ltc2308_ctrl` and one testbench per block |
| 3 | LED bar graph on the board | 2026-12-13 | `hw/adc` timing met; LED bar follows the pot on the board |
| 4 | Register block and interrupt | 2026-12-13 | `tb_ltc2308_regs`, `tb_ltc2308_bus`; `make fpga FPGA_DESIGN=adc` timing met |
| 5 | `lwpio adc` | 2026-12-14 | on the board: ID `0x23080100`, DIV 1 kHz / 10 kHz / clamp to 134 all read back; section F |
| 6 | Overlay and IIO driver | 2026-12-14 | on the board: `in_voltage0_raw` 0 to 4093 across the pot; `/proc/interrupts` +10 for 10 reads; section G |
| 7 | Tests and docs | 2026-12-14 | numbers below; section H |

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

Checked for steps 4–6:

| Item | Value | Source |
|---|---|---|
| `f2h_irq0[0]` in the GIC | SPI 40 (interrupt ID 72), level-high | Terasic GHRD on the system CD: `soc_system.qsys` connects `dipsw_pio` to `f2h_irq0` irqNumber 0, and its `soc_system.dts` gives `dipsw_pio` `interrupts = <0 40 1>` |
| GIC label in the base DTB | `intc` = `/interrupt-controller@fffed000` | `__symbols__` in `out/socfpga_cyclone5_de10nano.dtb` |
| `CONFIG_IIO` | `y` | `out/build/linux/.config` |
| External modules with a separate output directory | `MO=` | kernel v6.18 `Makefile` (`KBUILD_EXTMOD_OUTPUT`) |
| `platform_driver.remove` | returns `void` | `include/linux/platform_device.h` |
| Platform Designer Tcl package in a `_hw.tcl` | `qsys 16.1` (18.0 isn't available to components) | Quartus 25.1std `ip-catalog`; Intel's own components use 12.0–16.1 |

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

**Board test:** [sections A–E](#on-the-board-wiring-and-tests) below. Meter checks, then wiring, then
load, then flip SW0 and turn the knob. **Passed 2026-12-13.**

### 4. Register block and interrupt

`ltc2308_regs.v`, an Avalon-MM slave beside the controller (not around
it: the controller stays in the top level, so the LED bar keeps working
without software). It is a Platform Designer component
(`ltc2308_regs_hw.tcl`) at **`0xFF200040`** on the lightweight bridge,
not 0x30 as first drafted: Platform Designer wants a slave aligned to its
64-byte span. Register map:

| Offset | Name | Contents |
|---|---|---|
| 0x00 | `ID` | `0x2308_0100`: part 2308, version 1.0 |
| 0x04 | `CTRL` | [0] `RUN` (reset 1, so the ADC runs with no software), [1] `IRQ_EN` (reset 0) |
| 0x08 | `STATUS` | [0] `DRDY` new sample, [1] `OVR` missed one; write 1 to clear; a sample on the same edge as the clear wins |
| 0x0C | `DIV` | sample period in 50 MHz cycles, 24 bits, reset 5000 (10 kHz); writes below 134 are raised to 134 (about 373 ksps) |
| 0x10 | `DATA0` | latest `ADC_IN0` sample, 12 bits |
| 0x14–0x3C | | reserved (`DATA1`–`DATA7` later), read 0 |

The IRQ line is level high while `DRDY` and `IRQ_EN` are both set.
`soc_system.tcl`: `F2SINTERRUPT_Enable true`, IRQ 0 of `f2h_irq0`.
`DIV` needed the controller's period to become an input: `tick_gen_var`
(new, in `hw/ip/common/`) replaces `tick_gen` inside `ltc2308_ctrl`.
`build-fpga.sh` passes `--search-path` so Platform Designer finds the
component in the copied `ip/` tree. Bus tasks for testbenches:
`hw/sim/avalon.vh`.

**Done when:** `make sim` covers register reads and writes and the IRQ.
`tb_ltc2308_regs` tests the block alone; `tb_ltc2308_bus` runs regs +
controller + chip model through the driver's read sequence, at 10 kHz and
at the minimum period, with the model's timing checks on.

### 5. Bring-up with lwpio (no driver yet)

`lwpio adc` reads `ID`, enables the block and prints `DATA0` in a
loop. This proves the registers on the real board before any kernel
code, the same way `lwpio` did for `hw/base`. `lwpio adc div <n>` sets
the period. Board test: [section F](#f-registers-from-linux-lwpio-adc-step-5).

### 6. Overlay and IIO driver

- `hw/adc/adc.dtso`: the PIOs as in `base.dtso`, plus `adc@ff200040`
  with `compatible = "de10,ltc2308-ctrl"`, `reg`, and
  `interrupts = <GIC_SPI 40 IRQ_TYPE_LEVEL_HIGH>` (checked above).
- Driver: `drivers/ltc2308/ltc2308_ctrl.c`, an out-of-tree module built
  by `make modules` (decision 1a below) and installed by `make image`.
  One channel: `in_voltage0_raw`, `in_voltage_scale` (1 mV per LSB) and
  `sampling_frequency` (read/write, sets `DIV`). A read clears `STATUS`,
  sets `IRQ_EN`, sleeps on a completion (timeout: two sample periods +
  10 ms); the handler takes `DATA0`, turns `IRQ_EN` off and clears `DRDY`.
- Kernel config: `CONFIG_IIO=y` already.

Board test: [section G](#g-kernel-driver-step-6).

**Done when:** on the board, `in_voltage0_raw` tracks the pot from
about 0 to 4095, and `/proc/interrupts` shows the IRQ count rising by
one per read.

### 7. Tests and docs

- `board-test.sh`: if the `hw/adc` overlay is applied, check the IIO
  device exists and reads a value in range. (Done.)
- `docs/fpga.md`: a `hw/adc` section like the one for `hw/base`. (Done.)
- Measure and write down: time for one `in_voltage0_raw` read, and the
  maximum single-read rate. These are milestone B's numbers. How:
  [section H](#h-numbers-step-7).

**Results (2026-12-14, on the board).** 1000 reads of `in_voltage0_raw`
each:

| How | Sample rate | Total | Per read | Reads per second |
|---|---|---|---|---|
| `read v < in_voltage0_raw` (bash builtin, no new process) | 10 kHz | 0.213 s | 213 µs | about 4 700 |
| same | 373 kHz (the minimum `DIV`, 134) | 0.136 s | **136 µs** | **about 7 350** |
| `cat in_voltage0_raw` (a new process per read) | 10 kHz | 6.749 s | 6.75 ms | about 148 |
| same | 373 kHz | 6.751 s | 6.75 ms | about 148 |

- **136 µs is the cost of one read through Linux:** opening and reading
  the sysfs file, the driver arming the interrupt, the interrupt itself,
  and waking the reader. At 373 kHz the wait for a sample is under 3 µs,
  so almost all of it is software. The bash loop is included, so the
  driver path alone is a little less.
- **At 10 kHz, reads take 77 µs longer:** the average wait for the next
  sample after the driver clears `DRDY` (anywhere from 0 to 100 µs).
- **Starting `cat` costs about 6.6 ms,** fifty times the read itself.
  The sample rate makes no difference there.
- **So single reads top out at about 7 000 per second,** 2% of what the
  ADC can produce. This is why milestone C moves to DMA: the FPGA writes
  samples into memory in blocks, with one interrupt per block instead of
  one per sample.

## Decisions made for step 6

1. **Where the driver lives:** (a), an out-of-tree module,
   `drivers/ltc2308/`, built by `make modules` against the pinned kernel
   and installed into the image. Moving it to a kernel patch (b) is still
   an option if it is ever upstreamed.
2. **`compatible` string:** `"de10,ltc2308-ctrl"`. Fine for an overlay
   this repo owns; upstreaming would need a registered vendor prefix.

## On the board: wiring and tests

Do these in order and stop at the first check that fails. Sections A–E
are step 3 (the LED bar), F is step 5, G is step 6 and H is step 7.
Header: user manual Figures 3-22 (signals) and 5-4 (orientation on the
board).

The header is **J15 "ADC CON"**, at the bottom edge of the board, below the
LED row, between KEY0 and the corner mounting hole. On the board it lies
**sideways** (2 rows of 5), not upright as Figure 3-22 draws it. Seen
from above, with HDMI on the left and the Ethernet jack on the right:

```
        silkscreen:  J15 ADC CON             1 ▼
 KEY0   top row:      9     7     5     3     1      (mounting hole)
                    IN7   IN5   IN3   IN1   VCC5
        bottom row:  10     8     6     4     2
                    GND   IN6   IN4   IN2   IN0
        ───────────────── board edge ─────────────────
```

Pin 1 (5 V) is top right, under the "1 ▼" marking. Pin 2 (ADC_IN0) is
directly below it. Pin 10 (GND) is at the opposite corner, bottom left,
next to the "10" marking. Terasic's demo (manual Figure 5-4) wires it the
same way: red to pin 1, blue to pin 2, black to pin 10. Check the "1" and
"10" markings on your own board before wiring.

### Wiring result (2026-12-13)

Passed on the board (rev E): stage 2 wiring, with the 2.2 kΩ at the header
end. C1 read 12.2 kΩ between pin 1 and pin 10. `hw/adc` applied with
`de10-overlay apply adc`. With SW0 up the LED bar follows the knob, and
with SW0 down the heartbeat returns. The ADC input survived the earlier
smoke incident.

### A. Board alone (nothing on the header)

| # | Power | Measure | Expect | Result |
|:--|:------|:--------|:-------|:-------|
| A1 | on | V between pin 1 and pin 10 | 5 V (4.75–5.25) | 5 V, 2026-12-13 |
| A2 | off | Look and smell around J15 and the LTC2308 (reference designator U32, manual Figure 3-23) | no scorch, bulge or burnt smell | |
| A3 | on | V between pin 2 and pin 10 | well under 1 V. The input floats, so a small reading is normal | |
| A4 | on | Board boots, SSH works | as before the smoke | |

### B. Pot alone (not connected to anything)

| # | Measure | Expect |
|:--|:--------|:-------|
| B1 | Ω between the two outer legs (A–B) | about 10 kΩ (8–12 kΩ), the same at every knob position |
| B2 | Ω from wiper (middle) to A, and wiper to B, at a few knob positions | the two add up to B1; each one changes smoothly as you turn |
| B3 | With the 2.2 kΩ resistor, if you use it: Ω end to end | 2.0–2.4 kΩ |

### Staged wiring (recommended)

Connect GND and the wiper first, and leave the 5 V wire off until the rest
checks out:

| Stage | Wires on J15 | What it proves | Worst case if a wire is on the wrong pin |
|:------|:-------------|:---------------|:-----------------------------------------|
| 1 | pin 10 (GND) and pin 2 (wiper) only. The 5 V wire's free end is taped, so it can't touch anything | the wiring and the design: the ADC should read 0 V at every knob position (LEDs off) | nothing: no supply is connected to the pot |
| 2 | add pin 1 **through the 2.2 kΩ**, with the resistor at the header end of the wire | the full range, 0 to about 4.1 V | 5 V into 2.2 kΩ: at most 2.3 mA, harmless to any pin |
| 3 | optional: pin 1 direct, no resistor | the last ~0.9 V of travel, which only reads 4095 anyway | needs C1 to pass; a mistake here is a 5 V short |

Stage 2 is the normal end state. The 2.2 kΩ costs nothing in range,
because the ADC tops out at 4.096 V anyway, and it turns a wiring mistake on
pin 1 into milliamps instead of a short.

Stage 1 checks: C2, C3, C4 below, then D2 (it should read about 0 V at
every knob position), then E2 and E3 (the LEDs should stay off). Stage 2
checks: all of C, D and E.

### C. Pot wired to the header, power OFF

This is the check that catches a 5 V-to-GND short before power goes on.

| # | Measure | Expect | If not |
|:--|:--------|:-------|:-------|
| C1 | Ω between pin 1 and pin 10 | about 10 kΩ (12.2 kΩ with the 2.2 kΩ), **never near 0** | Near 0 Ω: wired across 5 V and GND. Do not power on |
| C2 | Ω between pin 2 and pin 10 while turning the knob | sweeps between about 0 and the B1 value | Constant: the wiper isn't on pin 2 |
| C3 | Ω between pin 2 and pins 3–9 | nothing below about 1 kΩ | A bridge to another channel |
| C4 | Visually: no bare wire or leg touching another pin or the board | | |

### D. Power on, before loading the design

| # | Measure | Expect |
|:--|:--------|:-------|
| D1 | V between pin 1 and pin 10 | 5 V. If it drops well below, unplug: something draws too much current |
| D2 | V between pin 2 and pin 10 while turning the knob | 0 to 5 V (0 to about 4.1 V with the 2.2 kΩ). Note a reading or two for E3 |
| D3 | Feel the pot and the wires after a minute | not warm (0.5 mA flows) |

The ADC reads up to 4.096 V. Above that it reads full scale (4095). Up to
5.3 V is within its absolute maximum rating, so the 5 V end of the pot is safe.

### E. Load `hw/adc` and test

On the build machine:

```
make fpga FPGA_DESIGN=adc        # -> out/fpga/adc.rbf
make dtbs                        # -> out/overlays/adc.dtbo
scp out/fpga/adc.rbf out/overlays/adc.dtbo de10@<board>:
```

From step 4 on, applying the overlay also adds the ADC node, which needs
the driver (section G). Without it, the LEDs and PIOs still work; the ADC
node just has no driver bound, and `lwpio adc` (section F) still works.

On the board. Remove `base` first, if it's applied: both program the same FPGA.

```
sudo de10-overlay remove base
sudo install -m 0644 adc.rbf /usr/lib/firmware/adc.rbf
sudo install -m 0644 adc.dtbo /usr/lib/firmware/overlays/adc.dtbo
sudo de10-overlay apply adc
cat /sys/class/fpga_manager/fpga0/state     # operating
```

| # | Do | Expect |
|:--|:---|:-------|
| E1 | SW0 down | LED0 blinks the heartbeat: the base design's behaviour, Linux owns the LEDs |
| E2 | SW0 up, knob at the 0 V end | all LEDs off |
| E3 | Turn the knob slowly | the bar grows one LED per 0.512 V: LEDs on ≈ V(D2) / 0.512, rounded |
| E4 | Knob at the 5 V end | all 8 on from about 3.84 V onward |
| E5 | SW0 down again | heartbeat is back |

If the LEDs stay off at every knob position while D2 shows a voltage:
1. Check that `apply adc` succeeded (`dmesg | tail`, `de10-overlay list`).
2. If it did, the ADC input may have been damaged by the earlier smoke.
   Step 5 (`lwpio adc`) reads the raw values to tell a dead chip from a dead
   input.

### F. Registers from Linux: `lwpio adc` (step 5)

**Result (2026-12-14):** passed. ID `0x23080100`, `DIV` read back 50000
(1 kHz) and 5000 (10 kHz), and `div 1` was raised to 134 (373 kHz).
Reading with the knob near the top: 3842.

The register block (`ltc2308_regs.v`) at `0xFF200040`, read directly
through `/dev/mem`. No driver yet: this proves the FPGA side on the real
board. If the driver from section G is loaded, unload it first
(`sudo rmmod ltc2308_ctrl`): both would clear STATUS.

```
make sw                                      # -> out/sw/lwpio
scp out/sw/lwpio de10@<board>:
```

On the board, with `hw/adc` applied (section E):

```
sudo ./lwpio adc
```

| # | Do | Expect |
|:--|:---|:-------|
| F1 | Run it | first line `adc: ID 0x23080100 (version 1.0), DIV 5000 (10000.0 Hz), CTRL 0x1` |
| F2 | Knob at the 0 V end | `raw` near 0 |
| F3 | Turn the knob | `raw` follows, about 1 count per mV of V(D2) |
| F4 | Knob at the 5 V end | `raw 4095` (the input is above 4.096 V) |
| F5 | Ctrl-C, then `sudo ./lwpio adc div 50000` | `DIV 50000 (1000.0 Hz)`; `sudo ./lwpio adc` still reads |
| F6 | `sudo ./lwpio adc div 1` | `DIV 134`: the FPGA raised it to the minimum |
| F7 | `sudo ./lwpio adc div 5000` | back to 10 kHz |

`no ADC at 0xff200040 (ID ...)`: the loaded design isn't the step 4
`hw/adc` (an old `adc.rbf`?). Rebuild it and copy it again.

### G. Kernel driver (step 6)

**Result (2026-12-14):** passed. `dmesg`: `ltc2308-ctrl ff200040.adc:
LTC2308 controller v1.0, 10000 Hz, IRQ 49`. The ADC is `iio:device1`
(`iio:device0` is the ADXL345). Sweeping the knob: 0 at one end, 4048–4093
at the other. That end is just under full scale rather than pinned at
4095 because the 2.2 kΩ series resistor makes it about 5 V × 10 / 12.2 ≈
4.1 V, right at the 4.096 V limit. Noise about ±25 mV at a fixed knob
position. `/proc/interrupts`: `49: 13 → 23  GIC-0  72 Level  ff200040.adc`
for 10 reads, one interrupt per read (13 = the 3 earlier reads + 10).
GIC hardware IRQ 72 = SPI 40 + 32, as the overlay says.

The IIO driver (`drivers/ltc2308/ltc2308_ctrl.c`) binds to the overlay's
`adc@ff200040` node. Each read of `in_voltage0_raw` arms the interrupt,
sleeps until the next sample, and returns it.

**Quick way** (no reflash): build the module and load it by hand.

```
make modules                                 # -> out/modules/ltc2308_ctrl.ko
scp out/modules/ltc2308_ctrl.ko de10@<board>:
```

On the board, with `hw/adc` applied:

```
sudo insmod ltc2308_ctrl.ko
dmesg | grep ltc2308
```

**Permanent way:** `make image` now builds and installs the module
(`/usr/lib/modules/<release>/updates/`), and udev loads it by itself when
the overlay adds the node. Reflash with the new image ([getting-started.md](getting-started.md#3-write-the-sd-card)),
then copy `adc.rbf` and `adc.dtbo` as in section E.

| # | Do | Expect |
|:--|:---|:-------|
| G1 | `dmesg \| grep ltc2308` | `ltc2308-ctrl ff200040.adc: LTC2308 controller v1.0, 10000 Hz, IRQ <n>` |
| G2 | `cat /sys/bus/iio/devices/iio:device*/name` | one of them is `ltc2308` (the accelerometer is `adxl345`) |
| G3 | `cd` to that directory, `cat in_voltage0_raw` | a number from 0 to 4095 that matches V(D2) in mV |
| G4 | Turn the knob, `cat in_voltage0_raw` again | follows the knob, about 0 to 4095 |
| G5 | `cat in_voltage_scale` | `1` (raw × 1 = mV) |
| G6 | `grep ff200040 /proc/interrupts`, read 10 times, grep again | the count went up by exactly 10 |
| G7 | `cat sampling_frequency`, then `echo 1000 \| sudo tee sampling_frequency` | `10000`, then reads still work and `sampling_frequency` says `1000` |
| G8 | `echo 10000 \| sudo tee sampling_frequency` | back to 10 kHz |

G6 in one go:

```
grep ff200040 /proc/interrupts
for i in $(seq 10); do cat in_voltage0_raw; done
grep ff200040 /proc/interrupts
```

The interrupt is listed under the device's name, `ff200040.adc` (the
driver passes `dev_name()` to `devm_request_irq`), not under `ltc2308`.

If G1 says `unexpected ID`: the FPGA has a different design loaded. If
reads hang for a moment and fail with `Connection timed out`: no interrupt
reached the CPU. Check that `/proc/interrupts` has the `ff200040.adc` line, and
that `sudo ./lwpio adc` (section F, after `rmmod`) still sees samples.

### H. Numbers (step 7)

**Result (2026-12-14):** one read takes 136 µs at the fastest sample rate
and 213 µs at 10 kHz (bash `read`, no new process); with `cat` it is
6.75 ms either way. Table and what it means:
[step 7](#7-tests-and-docs).

Milestone B's measurements, with the driver loaded, in the IIO device's
directory:

```
time (for i in $(seq 1000); do cat in_voltage0_raw >/dev/null; done)
```

Write down the real time: divided by 1000, it is the time for one read,
including starting `cat` each time. Then the same at the fastest rate the
FPGA allows:

```
echo 400000 | sudo tee sampling_frequency     # the FPGA clamps to about 373 kHz
time (for i in $(seq 1000); do cat in_voltage0_raw >/dev/null; done)
echo 10000 | sudo tee sampling_frequency
```

At 10 kHz a read waits up to 100 µs for the next sample, so the two times
show how much of a read is the wait for the ADC and how much is Linux
(process start, sysfs, the interrupt). One `cat` per read is the slow part;
milestone C replaces single reads with a DMA stream.

Then run the board self-test from the build machine; with `hw/adc` applied
it reads the ADC too:

```
bsp/scripts/board-test.sh <board>
```
