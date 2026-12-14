# ADC bring-up: checks before and after wiring the pot

Milestone B: a 10 kΩ pot on `ADC_IN0`, first shown on the LEDs (step 3,
sections A–E), then read from Linux through the registers (step 5,
section F) and the kernel driver (step 6, section G), with the numbers
measured in H. Do the sections in order and stop at the first check that
fails.
Header: manual Figures 3-22 (signals) and 5-4 (orientation on the board).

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

## Result (2026-12-13)

Passed on the board (rev E): stage 2 wiring, with the 2.2 kΩ at the header
end. C1 read 12.2 kΩ between pin 1 and pin 10. `hw/adc` applied with
`de10-overlay apply adc`. With SW0 up the LED bar follows the knob, and
with SW0 down the heartbeat returns. The ADC input survived the earlier
smoke incident.

## A. Board alone (nothing on the header)

| # | Power | Measure | Expect | Result |
|:--|:------|:--------|:-------|:-------|
| A1 | on | V between pin 1 and pin 10 | 5 V (4.75–5.25) | 5 V, 2026-12-13 |
| A2 | off | Look and smell around J15 and the LTC2308 (reference designator U32, manual Figure 3-23) | no scorch, bulge or burnt smell | |
| A3 | on | V between pin 2 and pin 10 | well under 1 V. The input floats, so a small reading is normal | |
| A4 | on | Board boots, SSH works | as before the smoke | |

## B. Pot alone (not connected to anything)

| # | Measure | Expect |
|:--|:--------|:-------|
| B1 | Ω between the two outer legs (A–B) | about 10 kΩ (8–12 kΩ), the same at every knob position |
| B2 | Ω from wiper (middle) to A, and wiper to B, at a few knob positions | the two add up to B1; each one changes smoothly as you turn |
| B3 | With the 2.2 kΩ resistor, if you use it: Ω end to end | 2.0–2.4 kΩ |

## Staged wiring (recommended)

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

## C. Pot wired to the header, power OFF

This is the check that catches a 5 V-to-GND short before power goes on.

| # | Measure | Expect | If not |
|:--|:--------|:-------|:-------|
| C1 | Ω between pin 1 and pin 10 | about 10 kΩ (12.2 kΩ with the 2.2 kΩ), **never near 0** | Near 0 Ω: wired across 5 V and GND. Do not power on |
| C2 | Ω between pin 2 and pin 10 while turning the knob | sweeps between about 0 and the B1 value | Constant: the wiper isn't on pin 2 |
| C3 | Ω between pin 2 and pins 3–9 | nothing below about 1 kΩ | A bridge to another channel |
| C4 | Visually: no bare wire or leg touching another pin or the board | | |

## D. Power on, before loading the design

| # | Measure | Expect |
|:--|:--------|:-------|
| D1 | V between pin 1 and pin 10 | 5 V. If it drops well below, unplug: something draws too much current |
| D2 | V between pin 2 and pin 10 while turning the knob | 0 to 5 V (0 to about 4.1 V with the 2.2 kΩ). Note a reading or two for E3 |
| D3 | Feel the pot and the wires after a minute | not warm (0.5 mA flows) |

The ADC reads up to 4.096 V. Above that it reads full scale (4095). Up to
5.3 V is within its absolute maximum rating, so the 5 V end of the pot is safe.

## E. Load `hw/adc` and test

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

## F. Registers from Linux: `lwpio adc` (step 5)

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

## G. Kernel driver (step 6)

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

## H. Numbers (step 7)

**Result (2026-12-14):** one read takes 136 µs at the fastest sample rate
and 213 µs at 10 kHz (bash `read`, no new process); with `cat` it is
6.75 ms either way. Table and what it means:
[milestone-b.md](milestone-b.md#7-tests-and-docs).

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
