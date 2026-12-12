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

`FPGA_DESIGN=<name>` builds `hw/<name>/` instead. Each design directory
holds:

- `soc_system.tcl`: Platform Designer system, built with `qsys-script`
- `<top>.v`, `<top>.qsf`, `<top>.sdc`: top level, pins, timing

`bsp/scripts/build-fpga.sh` copies the design to `out/build/fpga/<name>/`,
generates the Platform Designer system, runs synthesis, the HPS DDR3 pin
assignment script, fit, assembly and timing analysis, and converts the
`.sof` to a `.rbf`. It stops if timing isn't met. Logs are in the build
directory, one per step.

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

## Load and test on the board

U-Boot programs `soc_system.rbf` from the boot partition and enables the
bridges. On a running board:

```
scp out/fpga/base.rbf out/sw/lwpio de10@<board>:
ssh de10@<board>
sudo cp base.rbf /boot/soc_system.rbf && sudo reboot
```

After the reboot:

```
cat /sys/class/fpga_manager/fpga0/state        # operating
grep . /sys/class/fpga_bridge/*/{name,state}   # lwhps2fpga enabled
sudo ./lwpio led 0xa5                          # LEDs 0,2,5,7 on
sudo ./lwpio sw                                # slide switches
sudo ./lwpio key                               # buttons, 1 = pressed
sudo ./lwpio watch                             # SW -> LED[3:0], KEY -> LED[7:6]
```

`lwpio` refuses to run unless the FPGA is configured and the lightweight
bridge is enabled: reading the bridge with no design behind it hangs the
CPU.

To build the image with the design included instead: `make image
RBF=out/fpga/base.rbf`. To remove it, delete `/boot/soc_system.rbf`.
