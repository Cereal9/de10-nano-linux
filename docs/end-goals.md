# End goals

The roadmap's next steps (a custom peripheral with an interrupt, then
DMA from the fabric to memory) are building blocks. This page lists the
finished systems they could add up to. All three use hardware already on
the DE10-Nano, so there's nothing extra to buy beyond a few parts for
testing.

The board this was planned for is hardware revision E. Its FPGA part,
5CSEBA6U23I7, is the one `hw/base` already targets. The ADC wiring below
is checked against Terasic's user manual (v2.6, August 2023) and
Terasic's ADC demo design. The HDMI details aren't checked yet.

## 1. Live data acquisition (recommended)

The board has an 8-channel, 12-bit ADC (LTC2308) wired to the FPGA.
Its inputs ADC_IN0 to ADC_IN7 come out on a 2x5 header, and ADC_IN0 to
ADC_IN5 are shared with the Arduino header's analog pins. The FPGA talks
to it over four 3.3 V pins (user manual, Table 3-12):

| Signal | FPGA pin | Direction |
|---|---|---|
| `ADC_CONVST` | `PIN_U9` | FPGA to ADC: start a conversion |
| `ADC_SCK` | `PIN_V10` | FPGA to ADC: serial clock, up to 40 MHz |
| `ADC_SDI` | `PIN_AC4` | FPGA to ADC: channel and mode select |
| `ADC_SDO` | `PIN_AD4` | ADC to FPGA: sample data |

**The finished system.** You connect a signal to the board: a
potentiometer, a light sensor, a microphone, a function generator. You
open a web page on your laptop and watch the signal as a live graph, like
a simple oscilloscope.

The data passes through every layer on the way:

```
knob/sensor ─► ADC chip ─► FPGA ─► memory ─► Linux driver ─► program ─► web page
  (voltage)    (turns it    (your   (DMA:     (your C code)   (reads    (live
               into a       Verilog  copies                   samples)   graph)
               number)      reads    without
                            the ADC) the CPU)
```

- **FPGA block:** Verilog that talks to the ADC over its serial
  interface, samples at a steady rate and raises an interrupt when data
  is ready.
- **DMA:** the FPGA writes samples straight into memory, so the CPU
  doesn't touch each one.
- **Linux driver:** sets up the block, handles the interrupt and hands
  samples to programs through IIO, the kernel's standard sensor
  interface. The pinned kernel has no LTC2308 driver, and on this board
  the ADC sits behind the FPGA anyway, so the driver is yours to write.
- **Web page:** a small server on the board streams samples to the
  browser, which draws the graph.

**Milestones.**
- **B:** an ADC controller in Verilog with registers and an interrupt,
  and a driver that reads single samples.
- **C:** continuous sampling by DMA, and the live plot.

**Why it's the strongest.** It uses every layer, from Verilog through
the device tree, the kernel driver, DMA and userspace to a demo. B and C
fall straight out of it, and the result is measurable: sample rate,
latency and CPU load.

**Parts for testing.** A 10 kΩ potentiometer and jumper wires.

## 2. Hardware accelerator with a benchmark

**The finished system.** A block in the FPGA does one compute task, such
as CRC, a FIR filter or a matrix multiply. A driver feeds it data, and a
benchmark compares it with the same task on the ARM cores.

**Why it's good.** The result is one clear number, like "12× faster than
the CPU". It shows hardware/software co-design, with less real-world I/O
than option 1.

## 3. HDMI display

The HDMI transmitter (ADV7513) is driven from the FPGA.

**The finished system.** The FPGA reads a framebuffer from memory and
sends it out over HDMI, and Linux sees it as a display.

**Why it's good.** It's the most visual demo. It's also the hardest:
video timing, configuring the HDMI chip over I2C, and the Linux graphics
subsystem (DRM). The pinned kernel already has a driver for the ADV7513
(`drivers/gpu/drm/bridge/adv7511/`, compatible `adi,adv7513`), so the
work is the FPGA video pipeline and wiring it into DRM.

## Order

Option 1 first. Options 2 and 3 can follow on the same platform, and
both reuse what option 1 builds: the register interface, the interrupt
and the DMA path.

## Reference documents

Vendor PDFs go in `ref/`, which git ignores: they're copyrighted and
aren't redistributed with this repo. Download them yourself from the
links below. `ref/` can be a real folder or a link to one outside the
repo (`ln -s ~/Documents/hardware/de10-nano ref`), which keeps the files
safe from `git clean -fdx` and a fresh clone.

| Document | Needed for | Where |
|---|---|---|
| DE10-Nano System CD v1.1.0 for hardware revision E (Terasic) | All | [Terasic DE10-Nano downloads](https://download.terasic.com/downloads/cd-rom/de10-nano/); other board revisions have their own zip |
| LTC2308 datasheet, rev C (Analog Devices) | 1: ADC timing and serial protocol | [Product page](https://www.analog.com/en/products/ltc2308.html). The System CD has the older rev B. |
| Cyclone V HPS Technical Reference Manual (Intel, ID 683126) | 1, 2, 3: HPS–FPGA bridges, interrupts, SDRAM ports for DMA | [Online](https://www.intel.com/content/www/us/en/docs/programmable/683126/current/introduction.html) |
| Avalon Interface Specifications (Intel, ID 683091) | 1, 2, 3: the bus your FPGA block's registers sit on | [Online](https://www.intel.com/content/www/us/en/docs/programmable/683091/current/introduction-to-the-interface-specifications.html) |
| DE10-Nano schematic (Terasic) | Exact wiring, if the manual isn't enough | Not on the System CD; Terasic's DE10-Nano product page |

What's on the System CD, extracted under `ref/systemcd/extracted/`:

- `Manual/DE10-Nano_User_manual.pdf`: pin assignments for everything on
  the board (ADC: section 3.6.4, HDMI: section 3.6.5)
- `Demonstrations/FPGA/ADC/`: Terasic's ADC design. Their Verilog
  controller is
  `DE10_NANO_QSYS/synthesis/submodules/adc_ltc2308.v`, a useful
  reference for milestone B.
- `Demonstrations/FPGA/HDMI_TX/`: Terasic's HDMI output design (option 3)
- `Datasheet/HDMI/`: ADV7513 datasheet, Hardware User's Guide and
  Programming Guide (option 3)
- `Datasheet/FPGA/`: Cyclone V handbook and pin-out

The zip this was checked against:

| File | Size | SHA-256 |
|---|---|---|
| `DE10-Nano_v.1.1.0_HWrevE_SystemCD.zip` | 258,322,769 | `1b149ad81c11ee24730da294557029e59a531ba751b349c1e6103ccc1bda6ca0` |

Kernel documentation for the pinned kernel is already in `src/linux/`
after `make fetch`:

- IIO (option 1): `Documentation/driver-api/iio/`
- DMA engine (options 1 and 2): `Documentation/driver-api/dmaengine/`
- DRM display (option 3): `Documentation/gpu/drm-kms.rst`, and the
  ADV7513 binding in
  `Documentation/devicetree/bindings/display/bridge/adi,adv7511.yaml`
