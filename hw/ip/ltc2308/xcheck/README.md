# Cross-check: Terasic's controller against our LTC2308 model

`tb/ltc2308_model.v` is our reading of the LTC2308 datasheet, and the
controller is tested against it. To check the model independently, this
testbench runs Terasic's own controller, which works on real DE10-Nano
boards, against the same model. If our reading of the datasheet were
wrong, the model would reject Terasic's controller or give it wrong data.

Terasic's `adc_ltc2308.v` is on the DE10-Nano system CD and is not
redistributed here. It isn't part of `make sim`, so that `make sim` runs
without the CD.

```
CD=~/Documents/hardware/de10-nano/systemcd/extracted   # where the CD is unpacked
iverilog -g2012 -I hw/sim -s tb_terasic -o out/build/sim/tb_terasic.vvp \
    hw/ip/ltc2308/xcheck/tb_terasic.v \
    "$CD/Demonstrations/FPGA/ADC/ip/ADC_LTC2308_FIFO/adc_ltc2308.v" \
    hw/ip/ltc2308/tb/ltc2308_model.v
vvp -n out/build/sim/tb_terasic.vvp
```

## Result (2026-12-13)

```
terasic: asked ch1, got 1822 (expect ch0 = 1822)
...
terasic: got 777 (expect ch7 = 777)
model timing violations: 0, conversions: 9
PASS
```

- All 8 channels read back exactly, including 0 and 4095.
- No timing violations once Terasic's controller starts measuring. Before
  its first measurement, its SDI is X because its logic has no reset; the
  testbench starts checking from its first measurement.
- Terasic's channel table matches ours bit for bit (for example channel 1
  is `1100`, channel 4 is `1010`).
- Terasic samples SDO on the SCK falling edge and relies on the chip's
  4 ns hold time (thDO). Our controller samples on the rising edge, for
  more margin. The model accepts both.
