# FPGA

The FPGA side is built separately from the SD card image, with Quartus
Prime Lite. `make image` doesn't need Quartus.

## Install Quartus

Quartus Prime Lite 25.1std with Cyclone V support (pinned as
`QUARTUS_VERSION` in `versions.conf`). From Altera's download page for
Quartus Prime Lite 25.1std on Linux, get the installer
(`qinst-lite-linux-25.1std-1129.run`) and the Cyclone V device file
(`cyclonev-25.1std.0.1129.qdz`) into one folder, then:

```
./qinst-lite-linux-25.1std-1129.run --nox11 -- --cli --accept-eula \
    --download-dir "$PWD" --install-dir "$HOME/altera_lite/25.1std" \
    --components quartus,cyclonev
```

These are the files this repo was built and tested with. Check yours
before installing:

```
sha256sum qinst-lite-linux-25.1std-1129.run cyclonev-25.1std.0.1129.qdz
```

| File | Size | SHA-256 |
|---|---|---|
| `qinst-lite-linux-25.1std-1129.run` | 126,095,050 | `5c422347f33929cd85d7c99a0adf9925ee743834a05bdfe5ffe3e27fdcb01342` |
| `cyclonev-25.1std.0.1129.qdz` | 1,443,834,466 | `d6e484fd1b0a47785bc8bcd318e427d4c9798f9276e9ef92985235865f6bcb6f` |

Altera's download page lists its own checksums for each file; those are
the authoritative ones if they differ.

`--accept-eula` accepts Altera's license (use `--view-eula` to read it).
Without `--nox11` the wrapper fails with `exec: -e: not found`. The
installer downloads the Quartus core itself; the `.qdz` is picked up from
the download folder.

The build looks for Quartus at `~/altera_lite/$QUARTUS_VERSION/quartus`.
Set `QUARTUS_ROOTDIR` (command line or `local.mk`) if it's elsewhere.

## Build

```
make fpga          # hw/base -> out/fpga/base.rbf  (about 5 minutes)
make sw            # board tools -> out/sw/
```

`FPGA_DESIGN=<name>` builds `hw/<name>/` instead (`adc`: the LTC2308 ADC,
see [hw/adc](#hwadc) below). Each design directory holds:

- `soc_system.tcl`: Platform Designer system, built with `qsys-script`
- `<top>.v`, `<top>.qsf`, `<top>.sdc`: top level, pins, timing

Shared IP from `hw/ip/<ip>/rtl/` is copied along to `ip/<ip>/rtl/` in the
build directory; the `.qsf` lists the files it uses from there. A block
that is a Platform Designer component has a `<name>_hw.tcl` next to its
Verilog; `build-fpga.sh` points Platform Designer at `ip/` with
`--search-path`, and the component's Verilog then comes in through
`soc_system.qip`, not the `.qsf`.

`bsp/scripts/build-fpga.sh` copies the design to `out/build/fpga/<name>/`,
generates the Platform Designer system, runs synthesis, the HPS DDR3 pin
assignment script, fit, assembly and timing analysis, and converts the
`.sof` to a `.rbf`. It stops if timing isn't met, and if Quartus ignored
any constraint in the design's own `.sdc` (a clock or pin name that
matches nothing): Quartus only warns about those and leaves the paths
unchecked. Logs are in the build directory, one per step.

## Simulate

Verilog is tested in simulation before it goes near the board, with Icarus
Verilog, GTKWave and Verilator. They don't need Quartus or a board:

```
make deps-hdl      # apt install iverilog gtkwave verilator (once)
make sim           # run every testbench, PASS/FAIL per testbench
make wave TB=tb_tick_gen   # open that testbench's waveform in GTKWave
make hdl-lint      # Verilator lint of the synthesizable Verilog
make hdl-view BLOCK=sipo_reg   # synthesize one block, open it in Quartus
```

Reusable blocks live in `hw/ip/<ip>/`: `rtl/` for the Verilog that gets
synthesized, `tb/` for testbenches (`tb_*.v`) and simulation-only models,
such as a model of an external chip. `hw/ip/common/` holds small building
blocks (counters, shift registers) that other IP instantiates. A testbench
is compiled with its IP's `rtl/` files, `hw/ip/common/rtl/`, and the
non-testbench files in `tb/`. If `tb/<tb>.gtkw` exists, `make wave` opens
the waveform with that GTKWave layout.

`make hdl-view` makes a throwaway Quartus project in
`out/build/hdl-view/<module>/`, runs Analysis & Synthesis and opens it, for
the RTL Viewer and State Machine Viewer (Tools > Netlist Viewers). The
project points at the files in the repo, so edits made in Quartus land
there.

A testbench includes `hw/sim/sim.vh`, checks with `` `CHECK(cond, "msg") ``
and ends with `sim_finish`, which prints `PASS` or `FAIL`.
`bsp/scripts/run-sim.sh` judges each testbench by that output. Logs and
waveforms (`<tb>.log`, `<tb>.vcd`) are in `out/build/sim/`.

The tools are checked when these targets run, not by `check-host.sh`, so
`make image` doesn't need them.

## MSEL (SW10) and compression

The FPGA only accepts the bitstream format selected by its MSEL pins, which
are the SW10 DIP switches (ON = 0). `RBF_COMPRESS` must match: `0` (the
default) for a plain bitstream, `1` for a compressed one. A mismatch shows
up as `FPGA programming failed` from U-Boot. U-Boot and Linux both read
MSEL to set up the FPGA manager, so nothing else needs changing.

To see what a board wants, run `sudo ./lwpio msel` on it (works with no
design loaded). With SW10 all ON:

```
msel 0x00: FPP x16, fast POR, plain (RBF_COMPRESS=0)
```

MSEL[1:0] selects the format: 0 plain, 1 AES-encrypted (not supported
here), 2 compressed.

## hw/base

The HPS with only the lightweight HPS-to-FPGA bridge, and three PIOs behind
it:

| Address | Block | Board I/O |
|---|---|---|
| `0xFF200000` | `led_pio`, 8 outputs | `LED[7:0]` |
| `0xFF200010` | `sw_pio`, 4 inputs | `SW[3:0]` |
| `0xFF200020` | `key_pio`, 2 inputs | `KEY[1:0]`, low when pressed |

U-Boot's handoff files (`board/terasic/de10-nano/qts/` in the U-Boot tree)
set up DDR, clocks and the HPS pin mux at boot, not this design. The HPS
memory parameters in `soc_system.tcl` still describe the board's DDR3 (32
bits, 400 MHz, CL 7, 15/10/3 row/column/bank bits); converted to clock
cycles they equal the register values in U-Boot's `sdram_config.h`. HPS
peripherals are left `Unused` in the design for the same reason. A design
that uses the FPGA-to-SDRAM ports, or routes HPS peripherals to FPGA pins,
would need U-Boot's handoff files regenerated from it.

The 72 HPS DDR3 pins have fixed locations, so the `.qsf` doesn't assign them
and the fitter reports a critical warning about "no exact pin location".
That's expected.

Pins: from the DE10-Nano pin tables, cross-checked against a published
DE10-Nano GHRD `.qsf`.

## hw/adc

`hw/base` plus the LTC2308 ADC (milestones B and C) and the HDMI output
(milestone F). Same PIOs at the same addresses, and:

| Address | Block | What |
|---|---|---|
| `0xFF200040` | `adc_regs` (`hw/ip/ltc2308/rtl/ltc2308_regs.v`), 16 registers | ID, CTRL, STATUS, DIV, DATA0; map in [milestone-b.md](milestone-b.md#4-register-block-and-interrupt) |
| GIC SPI 40 | `f2h_irq0[0]` | `adc_regs` interrupt, level-high while a sample is ready and the IRQ is enabled |
| `0xFF200080` | `adc_stream` (`hw/ip/ltc2308/rtl/adc_stream.v`), 16 registers | every sample into a FIFO, and in DMA mode into a ring buffer in DDR; map in [milestone-c.md](milestone-c.md#register-map-adc_stream-at-0xff200080) |
| GIC SPI 41 | `f2h_irq0[1]` | `adc_stream` interrupt: FIFO threshold, or one block written by DMA |
| FPGA-to-HPS bridge | `adc_stream.m0`, 64 bits | the DMA's write master; sees DDR at its physical address from 0 |
| `0xFF200030` | `hdmi_int_pio`, 1 input | the ADV7513's INT, inverted (1 = interrupt pending) |
| GIC SPI 43 | `f2h_irq0[3]` | `hdmi_int_pio` interrupt, level-high |
| `0xFF2000C0` | `hdmi_i2c`, Intel's `altera_avalon_i2c` | I2C to the ADV7513 HDMI transmitter, 100 kHz |
| GIC SPI 42 | `f2h_irq0[2]` | `hdmi_i2c` interrupt |
| `0xFF200100` | `hdmi_text` (`hw/ip/video/rtl/text_regs.v`), 16 registers | the text layer: ID, CTRL, GEOM, ADDR, DATA; map in [milestone-f.md](milestone-f.md#f5-text-layer); `lwpio text` writes it |
| `0xFF200140` | `fft_regs` (`hw/ip/fft/rtl/fft_regs.v`), 16 registers | the FFT: ID, CTRL, FRAMES, CYCLES, CHECK, DROPPED (E3); the spectrum DMA's STATUS, FRAME_DIV, ring, SENT, LOST (E4); map at the top of `fft_regs.v`; `lwpio fft` reads it, the driver's `ltc2308-fft` IIO device uses it |
| GIC SPI 44 | `f2h_irq0[4]` | `fft_regs` interrupt: one spectrum frame (4 KiB block) written by DMA |
| FPGA-to-HPS bridge | `fft_regs.m0` | the spectrum DMA's write master, beside `adc_stream.m0` |

Outside Platform Designer, in the top level: `ltc2308_ctrl` drives the ADC
pins, takes its run bit and sample period from `adc_regs`, and hands each
sample back to it and to an LED bar graph (SW0 up: LEDs show `ADC_IN0`).
The ADC runs at 10 kHz from configuration, before any software. Also in
the top level: a 25.175 MHz pixel clock PLL and the scope screen
(`hw/ip/video/`): `scope_capture` keeps one screen of the same samples as
`{max, min}` columns, `scope_frame_buf` carries them to the pixel clock,
and `video_timing` with `scope_render` draws them over a grid on the
ADV7513's 24-bit RGB input. SW[3:1] set the timebase. `text_buf` and
`text_render` draw text from Linux over that picture. Open-drain buffers
drive the ADV7513's I2C pins ([milestone-f.md](milestone-f.md)).

In Linux, `hw/adc/adc.dtso` adds the PIO devices as in `hw/base` and the
`adc@ff200040` node, which the `ltc2308_ctrl` driver (`drivers/ltc2308/`,
`make modules`) turns into the IIO device `ltc2308`:

```
cat /sys/bus/iio/devices/iio:device*/name       # find "ltc2308"
cat /sys/bus/iio/devices/iio:deviceN/in_voltage0_raw     # 0..4095 = mV
```

Wiring, load and every check: [milestone-b.md](milestone-b.md#on-the-board-wiring-and-tests).

The overlay also adds the HDMI control nodes: the I2C bus (`i2c-altera`,
a module) and the ADV7513 under it at 0x39, which the `adv7513-scope`
driver (`drivers/adv7513/`) powers up and sets up whenever a monitor is
plugged in. Its state is in `/sys/bus/i2c/devices/*-0039/` (`connected`,
`powered`, `vic`, `setups`); details in
[milestone-f.md](milestone-f.md#f2-results).

## Load and test on the board

There are two ways to load a design. The Linux way is the one to use;
the U-Boot way exists for designs without an overlay.

### From Linux, with the overlay (no reboot)

`hw/base/base.dtso` is a device tree overlay. Applying it programs the
FPGA through the kernel's FPGA manager, then adds the design's blocks as
ordinary Linux devices, using mainline drivers (`gpio-altera`, `leds-gpio`,
`gpio-keys-polled`):

| Board I/O | Linux | Try |
|---|---|---|
| `LED[7:0]` | `/sys/class/leds/de10:green:led0..7` | LED0 blinks a heartbeat |
| `KEY[1:0]` | input device `de10-keys`, `KEY_PROG1`/`KEY_PROG2` | `evtest` |
| `SW[3:0]` | GPIO lines `SW0`..`SW3` | `sudo gpioget`, `sudo gpiomon` |

The diagram shows this for `hw/adc`, whose overlay has the same three
PIOs plus the ADC node. Each node is added under `base_fpga_region` in
the base tree, and the kernel binds a driver to it by its `compatible`
string:

![Device tree: the base tree loaded by U-Boot, with the FPGA manager, bridges and base_fpga_region; the hw/adc overlay added under base_fpga_region at runtime with the LED, switch and key PIOs, the ADC registers, leds and keys nodes; and the driver and Linux interface each node produces](device-tree.svg)

`make dtbs` builds the overlay into `out/overlays/base.dtbo`, and the image
installs it in `/usr/lib/firmware/overlays/`. The bitstream isn't in the
image (Quartus isn't part of the image build), so copy it over:

```
scp out/fpga/base.rbf de10@<board>:
ssh de10@<board> sudo install -m 0644 base.rbf /usr/lib/firmware/base.rbf
```

On the board:

```
sudo de10-overlay apply base          # programs the FPGA, adds the devices
cat /sys/class/fpga_manager/fpga0/state
ls /sys/class/leds/
echo 1 | sudo tee /sys/class/leds/de10:green:led7/brightness
sudo gpioget SW0 SW1 SW2 SW3          # by line name; sudo gpioinfo lists all
sudo evtest                           # pick de10-keys, press KEY0/KEY1
sudo de10-overlay remove base         # removes the devices
```

To apply it at every boot:

```
sudo systemctl enable --now de10-overlay@base
```

`de10-overlay` (`/usr/local/sbin`) writes the overlay's path to the
configfs interface in `/sys/kernel/config/device-tree/overlays/` and
checks its status. `de10-overlay list` shows what's applied. If applying
fails, `dmesg | tail` has the reason: usually a missing
`/usr/lib/firmware/base.rbf`, or a bitstream that doesn't match the MSEL
switches.

Don't combine this with `/boot/soc_system.rbf` below: U-Boot would program
the FPGA at boot, and the overlay would program it again.

### From U-Boot, at boot

U-Boot programs `soc_system.rbf` from the boot partition, if there is one,
and enables the bridges. No devices are created; `lwpio` (below) talks to
the hardware directly.

```
scp out/fpga/base.rbf out/sw/lwpio de10@<board>:
ssh -t de10@<board> 'sudo cp base.rbf /boot/soc_system.rbf && sudo reboot'
```

To build the image with the design included this way: `make image
RBF=out/fpga/base.rbf`. To remove it, delete `/boot/soc_system.rbf`.

### lwpio: the registers directly

`sw/lwpio` maps the lightweight bridge through `/dev/mem` and reads and
writes the PIO registers itself. It's the bring-up tool: no drivers or
device tree involved, so it shows whether the hardware works at all.

```
sudo ./lwpio msel                              # bitstream format SW10 wants
sudo ./lwpio led 0xa5                          # LEDs 0,2,5,7 on
sudo ./lwpio sw                                # slide switches
sudo ./lwpio key                               # buttons, 1 = pressed
sudo ./lwpio watch                             # SW -> LED[3:0], KEY -> LED[7:6]
sudo ./lwpio adc                               # hw/adc: print ADC_IN0 until Ctrl-C
sudo ./lwpio adc div 50000                     # hw/adc: sample at 1 kHz
sudo ./lwpio text                              # hw/adc: text layer ID and size
sudo ./lwpio text 0 1 1 "DE10-Nano scope"      # row 0, column 1, yellow, on HDMI
sudo ./lwpio text clear                        # blank the text layer
sudo ./lwpio fft                               # hw/adc: FFT status, compute time
sudo ./lwpio fft pattern hann                  # FFT on its test ramp: CHECK per frame
sudo ./fftref stream 30                        # E4: spectrum frames by DMA, checked
```

`lwpio` refuses to run unless the FPGA is configured and the lightweight
bridge is enabled: reading the bridge with no design behind it hangs the
CPU. With the overlay applied, the kernel drivers own the PIOs; `lwpio`
still works, but the two will overwrite each other's LED values.

## Board self-test

`bsp/scripts/board-test.sh <board-ip>` also checks the FPGA, its bridges
and, with `hw/adc` applied, one ADC reading. Details:
[building.md](building.md#board-self-test).
