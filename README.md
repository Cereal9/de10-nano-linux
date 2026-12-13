# de10-nano-linux

[![build](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml/badge.svg)](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml)
[![license: GPL-2.0](https://img.shields.io/badge/license-GPL--2.0-blue)](LICENSE)

A reproducible Linux platform for the Terasic DE10-Nano (Intel/Altera
Cyclone V SoC: dual Cortex-A9 plus FPGA), built entirely from mainline
sources: U-Boot, an LTS kernel and Debian 13. One `make` builds a bootable
SD card image; another builds an FPGA design that Linux loads at runtime
and drives with stock kernel drivers. Every input is pinned, every build is
checked, and everything here has been run on the board.

![Block diagram: the dev host builds the SD image and the FPGA design and reaches the board over UART, Ethernet and microSD; on the Cyclone V, the HPS runs U-Boot, Linux and Debian and connects through three bridges to the FPGA fabric, where hw/base puts the LEDs, switches and buttons on the lightweight bridge](docs/architecture.svg)

## Highlights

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

## Get started

**New to the board?** Follow the
[step-by-step guide](docs/getting-started.md): the hardware you need,
building or downloading the image, wiring, first login, and loading the
FPGA design. New terms are explained in
[background.md](docs/background.md). The short version:

There are two ways to get an image. Both boot the same system.

### Option 1: download a release

No build needed. Download `de10-nano-<version>.img.xz` and `SHA256SUMS`
from the [latest release](https://github.com/Cereal9/de10-nano-linux/releases/latest),
then check them:

```
sha256sum -c SHA256SUMS --ignore-missing
gh attestation verify de10-nano-*.img.xz --repo Cereal9/de10-nano-linux   # optional
```

The second check proves the file was built by this repo's CI at that
release tag. It needs `gh` 2.49 or newer (Ubuntu's own `gh` package is
older; GitHub's [install page](https://github.com/cli/cli#installation)
has current builds). Write the image with `bsp/scripts/flash.sh` (below) or any SD
card writer.

### Option 2: build it yourself

Needs an x86_64 Debian or Ubuntu host (tested on Ubuntu 26.04), sudo,
internet access and about 4 GB of disk.

```
make deps     # once: host packages (sudo)
make image    # -> out/de10-nano.img and .img.xz
```

The first build takes a while; later builds only redo what changed.

You can personalise your image. Both files are ignored by git:

- `local.mk`: settings such as `USER_PASSWORD = something-long` or
  `BOARD_HOSTNAME = mynano`
  ([all settings](docs/building.md#settings))
- `bsp/rootfs/overlay/authorized_keys`: your SSH public key, for key login

Your image then contains your password and key, so keep it to yourself.

### Flash and boot

Run `lsblk -d -o NAME,SIZE,MODEL,TRAN` before and after inserting the
card; the new entry is the card reader. Then:

```
bsp/scripts/flash.sh /dev/sda                        # your image from make image
bsp/scripts/flash.sh /dev/sda de10-nano-v0.1.0.img.xz   # or a downloaded one
```

Use your device name, not `/dev/sda`. `flash.sh` refuses the system disk
and non-removable disks, and writes only after you type `yes`.

Log in on the UART (115200 8N1, mini-USB J4) or over SSH: user `de10`,
password `de10nano` (or yours), changed at first login. On first boot the
root filesystem grows to fill the card and the board generates its own SSH
host keys. More in [docs/flashing.md](docs/flashing.md).

### Load the FPGA design (optional)

Building `hw/base` needs Quartus Prime Lite
([install](docs/fpga.md#install-quartus)). Then copy the bitstream to the
board and apply its overlay:

```
make fpga                                   # -> out/fpga/base.rbf
scp out/fpga/base.rbf de10@<board>:
ssh -t de10@<board> 'sudo install -m 0644 base.rbf /usr/lib/firmware/ && sudo de10-overlay apply base'
```

LED0 starts a heartbeat blink; the LEDs, buttons and switches are now
Linux devices. See [docs/fpga.md](docs/fpga.md).

## What's inside

| Component | Version |
|---|---|
| U-Boot | v2026.10 + 1 fix |
| Kernel | v6.18.67 (mainline stable, LTS) + configfs overlay patch |
| Rootfs | Debian 13 trixie armhf: systemd, networkd, OpenSSH |
| Toolchain | Ubuntu 26.04 `gcc-arm-linux-gnueabihf` 15.2 |
| FPGA | Quartus Prime Lite 25.1std, `hw/base` design |

Exact pins, including commits and the Debian snapshot date, are in
[versions.conf](versions.conf). See
[Reproducibility](docs/building.md#reproducibility).

## Tested on hardware

`bsp/scripts/board-test.sh <board-ip>` checks a running board over SSH.
With `hw/base` loaded:

```
PASS  kernel                 6.18.67 (pinned 6.18.67)
PASS  memory (DDR3)          1000 MiB visible to Linux
PASS  systemd                running, no failed units
PASS  rootfs resized         29324 MiB on a 29819 MiB card (/dev/mmcblk0p2)
PASS  time sync (NTP)        synchronized: yes
PASS  packages               142 match packages.lock
PASS  FPGA                   configured (fpga0: operating)
PASS  bridge lwhps2fpga      enabled
PASS  hw/base LEDs           8 LEDs in /sys/class/leds (overlay loaded)
...
19 passed, 0 warnings, 0 failed
```

Also checked by hand: the UART console, the first-login password change,
the buttons as input events in `evtest`, and the raw registers with
`lwpio`.

## Roadmap

- [x] **Platform**: mainline U-Boot, LTS kernel, Debian 13; reproducible,
  CI-built, signed releases
- [x] **FPGA base design**: LEDs, switches and buttons on the lightweight
  bridge, loaded from Linux with mainline drivers
- [ ] **Custom peripheral and driver** (next): an FPGA block with
  registers and an interrupt, its device tree binding, a Linux platform
  driver and a userspace tool. In progress: the LTC2308 ADC controller
  runs on the board (`hw/adc`, LED bar graph); see
  [milestone-b.md](docs/milestone-b.md)
- [ ] **FPGA to memory data path**: stream data from the fabric into DDR
  with DMA
- [ ] Send the U-Boot fix upstream

Where these lead: [end-goals.md](docs/end-goals.md) (live data
acquisition, an FPGA accelerator, HDMI output).

## Docs

- [getting-started.md](docs/getting-started.md): step by step from a new
  board to an SSH login
- [background.md](docs/background.md): the concepts behind the project
  (SoC, boot stages, device tree, cross-compiling, FPGA terms) in plain
  terms
- [building.md](docs/building.md): targets, settings, reproducibility,
  releases, board self-test
- [flashing.md](docs/flashing.md): writing the card, first boot
- [boot-flow.md](docs/boot-flow.md): boot ROM to login, SD layout
- [fpga.md](docs/fpga.md): Quartus, building and loading FPGA designs,
  HDL simulation
- [milestone-b.md](docs/milestone-b.md): ADC controller and driver plan,
  with status
- [adc-bringup.md](docs/adc-bringup.md): wiring the pot to the ADC header
  safely, with meter checks, and the board test
- [end-goals.md](docs/end-goals.md): three finished systems the roadmap
  could build toward, and the datasheets each one needs
- [debugging-notes.md](docs/debugging-notes.md): problems hit during
  bring-up, and how each was found and fixed

## Layout

```
Makefile          build entry point; targets are listed at the top
versions.conf     pinned versions
bsp/uboot/        U-Boot config fragment, patches
bsp/kernel/       kernel config fragment, patches
bsp/dts/          board device tree, generic overlays
bsp/rootfs/       package list and lockfile, setup script, files copied
                  into the image
bsp/scripts/      build, release, flash and board-test scripts
hw/base/          FPGA design and its device tree overlay
sw/lwpio/         register-level test tool for hw/base
.github/          CI build and release workflows
docs/
```

## Licence

GPL-2.0-only, like the Linux kernel. Every source file carries an
`SPDX-License-Identifier` line. Sources fetched into `src/` keep their own
licences. Quartus Prime Lite is Altera's software and isn't part of this
repo.
