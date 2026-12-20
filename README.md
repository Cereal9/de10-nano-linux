# de10-nano-linux

[![build](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml/badge.svg)](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml)
[![license: GPL-2.0](https://img.shields.io/badge/license-GPL--2.0-blue)](LICENSE)

**Linux and custom FPGA logic on the Terasic DE10-Nano**, built one layer
at a time (Intel/Altera Cyclone V SoC: dual Cortex-A9 plus FPGA). One
`make` builds a bootable SD card image from mainline sources; another
builds an FPGA design that Linux loads at runtime.

**Next: a maze that solves itself.** The project this repo was always
heading for, from the ELEC 499 independent study: a grid of cells, an
entry and an exit, and hardware that finds the shortest path between
them, with every cell working in parallel. The plan comes first, in its
own milestone document.

The earlier scope work (ADC streaming by DMA, an FFT in the FPGA, a live
HDMI and web scope, release v0.2.0) is kept on the
`scope` branch and the `scope-v0.2` tag.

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
- [Changelog](CHANGELOG.md)

## The platform underneath

Everything runs on a Linux platform built entirely from mainline
sources: U-Boot, an LTS kernel and Debian 13. One `make` builds a
bootable SD card image; another builds an FPGA design that Linux loads
at runtime. Every input is pinned, every build is checked, and
everything here has been run on the board.

![Block diagram: the dev host builds the SD image and the FPGA design and reaches the board over UART, Ethernet and microSD; on the Cyclone V, the HPS runs U-Boot, Linux and Debian and connects through three bridges to the FPGA fabric, where hw/base puts the LEDs, switches and buttons on the lightweight bridge](docs/architecture.svg)

### Highlights

- **Mainline, not a vendor fork.** Upstream U-Boot and Linux 6.18 LTS.
  Getting there meant finding and fixing an upstream U-Boot bug that made
  SPL load itself instead of U-Boot
  ([debugging notes](docs/debugging-notes.md#1-spl-loads-itself-instead-of-u-boot)).
- **Reproducible.** Sources pinned by tag *and* commit; Debian packages
  from a fixed snapshot date, with every version in a lockfile that CI
  enforces.
- **Verifiable.** CI builds the image from scratch on every push.
  Releases are built by CI and carry signed build provenance.
- **FPGA the Linux way.** `make fpga` runs Quartus from scripts. A device
  tree overlay programs the FPGA from Linux and turns its LEDs, buttons
  and switches into normal Linux devices with mainline drivers.
- **Tested on hardware**, with a [self-test](#tested-on-hardware) that
  proves it.

## Quick start

[getting-started.md](docs/getting-started.md) goes from a new board to a
login prompt, step by step: hardware, downloading or building the image,
flashing and first boot. The short version, on an x86_64 Debian or Ubuntu
host:

```
make deps && make image                 # or download a release image
bsp/scripts/flash.sh /dev/sdX           # your card reader's device
```

Log in on the UART (115200 8N1, mini-USB J4) or over SSH as `de10`,
password `de10nano`, changed at first login. FPGA designs:
[fpga.md](docs/fpga.md). On a running board, `make deploy BOARD=<ip>`
installs a new build and `make bdt BOARD=<ip>` builds, deploys and tests
in one go ([building.md](docs/building.md)).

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

## Tested on hardware

Everything here has been run on a rev E board.
`bsp/scripts/board-test.sh <board-ip>` checks a running board over SSH,
read-only: kernel, memory, services, packages against the lockfile, the
FPGA and its bridges ([building.md](docs/building.md#board-self-test)).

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
hw/*/prebuilt/    each design's bitstream checksum and build note
.github/          CI build and release workflows
docs/
```

## Licence

GPL-2.0-only, like the Linux kernel. Every source file carries an
`SPDX-License-Identifier` line. Sources fetched into `src/` keep their own
licences. Quartus Prime Lite is Altera's software and isn't part of this
repo.
