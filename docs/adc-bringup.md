# ADC bring-up: checks before and after wiring the pot

Milestone B step 3 (`hw/adc`): a 10 kΩ pot on `ADC_IN0`, shown on the LEDs.
Do the sections in order and stop at the first check that fails.
Wiring: `docs/pot-wiring.svg`. Header: manual Figures 3-22 (signals) and 5-4 (orientation on the board).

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
scp out/fpga/adc.rbf out/overlays/adc.dtbo de10@<board>:
```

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
