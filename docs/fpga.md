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
```

`FPGA_DESIGN=<name>` builds `hw/<name>/` instead. Each design directory
holds:

- `soc_system.tcl`: Platform Designer system, built with `qsys-script`
- `<top>.v`, `<top>.qsf`, `<top>.sdc`: top level, pins, timing

Shared IP, when a design uses it, lives in `hw/ip/<ip>/rtl/` and is
copied along to `ip/<ip>/rtl/` in the build directory; the `.qsf` lists the files it uses from there. A block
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

## MSEL (SW10) and compression

The FPGA only accepts the bitstream format selected by its MSEL pins, which
are the SW10 DIP switches (ON = 0). `RBF_COMPRESS` must match: `0` (the
default) for a plain bitstream, `1` for a compressed one. A mismatch shows
up as `FPGA programming failed` from U-Boot. U-Boot and Linux both read
MSEL to set up the FPGA manager, so nothing else needs changing.

SW10 all ON (MSEL 00000, as the board ships) means FPP x16, plain
bitstream: `RBF_COMPRESS=0`. MSEL[1:0] selects the format: 0 plain, 1 AES-encrypted (not supported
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

`make dtbs` builds the overlay into `out/overlays/base.dtbo`, and the image
installs it in `/usr/lib/firmware/overlays/`. The bitstream goes in
`/usr/lib/firmware/base.rbf`: `make deploy BOARD=<board>` installs both,
and the kernel modules, so they survive a reboot
([building.md](building.md)). By hand:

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
and enables the bridges. No devices are created.

```
scp out/fpga/base.rbf de10@<board>:
ssh -t de10@<board> 'sudo cp base.rbf /boot/soc_system.rbf && sudo reboot'
```

To build the image with the design included this way: `make image
RBF=out/fpga/base.rbf`. To remove it, delete `/boot/soc_system.rbf`.

## Board self-test

`bsp/scripts/board-test.sh <board-ip>` also checks the FPGA and its
bridges. Details:
[building.md](building.md#board-self-test).
