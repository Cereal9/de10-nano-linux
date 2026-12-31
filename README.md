# de10-nano-linux

[![build](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml/badge.svg)](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml)
[![latest release](https://img.shields.io/github/v/release/Cereal9/de10-nano-linux)](https://github.com/Cereal9/de10-nano-linux/releases/latest)
[![license: GPL-2.0](https://img.shields.io/badge/license-GPL--2.0-blue)](LICENSE)

**Linux and custom FPGA logic on the Terasic DE10-Nano**, built one layer
at a time (Intel/Altera Cyclone V SoC: dual Cortex-A9 plus FPGA). One
`make` builds a bootable SD card image from mainline sources; another
builds an FPGA design that Linux loads at runtime.

Ideas for larger projects, such as an oscilloscope and a maze solver, are
kept in the [issues](https://github.com/Cereal9/de10-nano-linux/issues).

## Contents

Read it in order.

- [Getting started](docs/getting-started.md): new board to a login
  prompt, step by step
- [Background](docs/background.md): SoCs, boot stages, device trees,
  FPGA terms, in plain words
- [Milestone A](docs/milestone-a.md): the platform (v0.1.0)
- [Boot flow](docs/boot-flow.md): boot ROM to login, SD card layout
- [Building](docs/building.md): targets, settings, reproducibility,
  releases, deploying to a board, self-test
- [FPGA](docs/fpga.md): Quartus, `hw/base`, loading designs from Linux
- [Debugging notes](docs/debugging-notes.md): problems hit along the way
- [ELEC 499 report (PDF)](docs/report/de10-nano-linux-fpga-report.pdf): the independent study
  behind this project, a living document
- [Changelog](CHANGELOG.md)

## The platform underneath

Everything runs on a Linux platform built entirely from mainline
sources: U-Boot, an LTS kernel and Debian 13. Every input is pinned, every
build is checked, and everything here has been run on the board.

![Block diagram: the dev host builds the SD image and the FPGA design and reaches the board over UART, Ethernet and microSD; on the Cyclone V, the HPS runs U-Boot, Linux and Debian and connects through three bridges to the FPGA fabric, where hw/base puts the LEDs, switches and buttons on the lightweight bridge](docs/architecture.svg)

### From power-on to login

The board starts from the SD card and is ready about ten seconds after the
kernel starts. If the card holds an FPGA design, U-Boot can load it on the
way ([boot flow](docs/boot-flow.md)).

![Boot sequence: boot ROM, U-Boot SPL, U-Boot, Linux, then Debian and the login prompt; U-Boot can also program the FPGA](docs/boot-sequence.svg)

### From design files to a running FPGA

A new design reaches the board over the network. Linux programs the FPGA
while it runs, with no JTAG cable and no reboot ([FPGA](docs/fpga.md)).

![Pipeline: design files go through make fpga and make dtbs on your computer, make deploy copies them over SSH, and de10-overlay programs the FPGA on the board](docs/fpga-pipeline.svg)

### Hardware that Linux understands

Once the design is loaded, the board's LEDs, switches and buttons are normal
Linux devices. No custom driver is needed.

![The base design connects LEDs, switches and buttons to blocks in the FPGA, and mainline drivers turn them into LED files, named GPIO lines and an input device](docs/linux-devices.svg)

### Highlights

- **Mainline, not a vendor fork.** Upstream U-Boot and Linux 6.18 LTS.
  Getting there meant finding and fixing an upstream U-Boot bug that made
  SPL load itself instead of U-Boot
  ([debugging notes](docs/debugging-notes.md#1-spl-loads-itself-instead-of-u-boot)).
- **Reproducible.** Sources pinned by tag *and* commit; Debian packages
  from a fixed snapshot date, with every version in a lockfile that CI
  enforces.
- **Verifiable.** CI builds the image from scratch on every change to
  it, and once a month. Releases are built by CI and carry signed build
  provenance.
- **FPGA the Linux way.** `make fpga` runs Quartus from scripts. A device
  tree overlay programs the FPGA from Linux and turns its LEDs, buttons
  and switches into normal Linux devices with mainline drivers.
- **Tested on hardware**, with a [self-test](docs/building.md#board-self-test) that
  proves it.

## What's inside

| Component | Version |
|---|---|
| U-Boot | v2026.10 + 1 fix |
| Kernel | v6.18.67 (mainline stable, LTS) + configfs overlay patch |
| Rootfs | Debian 13 trixie armhf: systemd, networkd, OpenSSH |
| Toolchain | Ubuntu 26.04 `gcc-arm-linux-gnueabihf` 15.2 |
| FPGA | Quartus Prime Lite 25.1std; the `hw/base` design |

Exact pins, including commits and the Debian snapshot date, are in
[versions.conf](versions.conf). See
[Reproducibility](docs/building.md#reproducibility).

## Layout

```
Makefile          build entry point; targets are listed at the top
versions.conf     pinned versions
bsp/uboot/        U-Boot config fragment, patches
bsp/kernel/       kernel config fragment, patches
bsp/dts/          board device tree, generic overlays
bsp/rootfs/       package list and lockfile, setup script, files copied
                  into the image
bsp/scripts/      build, release, flash, deploy and board-test scripts
bsp/dev/          dev-board only: the sudoers rule for passwordless deploys
hw/base/          FPGA base design (LEDs, switches, buttons) and its overlay
hw/*/prebuilt/    each design's bitstream, its checksum and build note
.github/          CI build and release workflows
docs/
```

## Licence

GPL-2.0-only, like the Linux kernel. Every source file carries an
`SPDX-License-Identifier` line. Sources fetched into `src/` keep their own
licences. Quartus Prime Lite is Altera's software and isn't part of this
repo.
