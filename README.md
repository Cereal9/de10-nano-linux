# de10-nano-linux

[![build](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml/badge.svg)](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml)
[![license: GPL-2.0](https://img.shields.io/badge/license-GPL--2.0-blue)](LICENSE)

A reproducible Linux platform for the Terasic DE10-Nano (Intel/Altera
Cyclone V SoC: dual Cortex-A9 plus FPGA), built entirely from mainline
sources: U-Boot, an LTS kernel and Debian 13. One `make` builds a bootable
SD card image; another builds an FPGA design that Linux loads at runtime
and drives with stock kernel drivers. Every input is pinned, every build is
checked, and everything here has been run on the board.

![Block diagram: the dev host builds the SD image and reaches the board over UART, Ethernet and microSD; on the Cyclone V, the HPS runs U-Boot, Linux and Debian and connects to the FPGA fabric through three bridges and the FPGA manager](docs/architecture.svg)

## Highlights

- **Mainline, not a vendor fork.** Upstream U-Boot v2026.10 and Linux
  6.18 LTS. Getting there meant finding and fixing an upstream U-Boot bug:
  a stale Kconfig guard that made SPL load itself instead of U-Boot
  ([debugging notes](docs/debugging-notes.md#1-spl-loads-itself-instead-of-u-boot)).
- **Reproducible.** U-Boot and kernel are pinned by tag *and* commit, and
  the build stops if a tag moves. Debian packages come from
  snapshot.debian.org at a fixed date, and the exact 139 package versions
  are committed in a lockfile that CI enforces.
- **Verifiable.** GitHub Actions builds the image from scratch on every
  push. Releases are built by CI, not on a laptop, and each file carries a
  signed build-provenance attestation (`gh attestation verify`).
- **Safe to publish.** `make release` reads the finished image and
  refuses to ship it with an SSH key, a pre-generated host key or a
  non-expiring default password.
- **FPGA the Linux way.** The Platform Designer system is a script, not GUI
  state; Quartus runs from `make fpga`. A device tree overlay programs the
  FPGA from Linux and turns its LEDs, buttons and switches into
  `/sys/class/leds`, an input device and named GPIO lines, using mainline
  drivers only. A `/dev/mem` tool remains for bare-register bring-up.
- **Tested on hardware**, with a self-test that proves it
  ([below](#tested-on-hardware)).

## What's inside

| Component | Version |
|---|---|
| U-Boot | v2026.10, `socfpga_de10_nano_defconfig` + 1 fix |
| Kernel | v6.18.67 (mainline stable, LTS) + configfs overlay patch |
| Rootfs | Debian 13 trixie armhf, minbase + systemd, networkd, OpenSSH |
| Toolchain | Ubuntu 26.04 `gcc-arm-linux-gnueabihf` 15.2 |
| FPGA | Quartus Prime Lite 25.1std, `hw/base` design |

All pins are in [versions.conf](versions.conf). See
[Reproducibility](docs/building.md#reproducibility).

## Tested on hardware

`bsp/scripts/board-test.sh` checks a running board over SSH. On a
freshly flashed release image:

```
PASS  kernel                 6.18.67 (pinned 6.18.67)
PASS  memory (DDR3)          1000 MiB visible to Linux
PASS  systemd                running, no failed units
INFO  boot time              1.712s (kernel) + 8.290s (userspace) = 10.002s
PASS  rootfs resized         29331 MiB on a 29819 MiB card (/dev/mmcblk0p2)
PASS  SSH host key           SHA256:qojx6TJGdizip/zinxFzB9tGHz8XBC6elufQ9pkttbI
PASS  time sync (NTP)        synchronized: yes
PASS  packages               139 match packages.lock
...
14 passed, 0 warnings, 0 failed
```

With `hw/base` loaded from Linux by its overlay, the test adds:

```
PASS  FPGA                   configured (fpga0: operating)
PASS  bridge lwhps2fpga      enabled
PASS  hw/base LEDs           8 LEDs in /sys/class/leds (overlay loaded)
19 passed, 0 warnings, 0 failed
```

Also verified by hand: UART console, first-boot password change, DHCP and
SSH, LED0 blinking its heartbeat trigger, the buttons as `KEY_PROG1` and
`KEY_PROG2` events in `evtest`, and `hw/base` through raw registers with
`lwpio`.

## Quick start

Download a release image, or build one:

```
make deps     # once: host packages (sudo)
make image    # -> out/de10-nano.img and .img.xz
```

Find the card reader's device name. Run `lsblk -d -o NAME,SIZE,MODEL,TRAN`
before and after inserting the card; the new entry is the one to use:

```
bsp/scripts/flash.sh /dev/sda    # your device name, not this example
```

`flash.sh` refuses non-removable disks and the disk holding `/`, shows the
device's model and size, and writes only after you type `yes`. See
[docs/flashing.md](docs/flashing.md).

The board boots to a login on the UART (115200 8N1, mini-USB J4) and on
SSH. User `de10`, password `de10nano`, which must be changed at first
login. The root filesystem grows to fill the card, and the board generates
its own SSH host keys.

FPGA: `make fpga` builds `hw/base` (needs Quartus), then
`sudo de10-overlay apply base` on the board loads it. See
[docs/fpga.md](docs/fpga.md).

## Requirements

- An x86_64 Debian or Ubuntu host, tested on Ubuntu 26.04. `make deps`
  installs the packages with `apt`; other hosts need them by hand
  (`DEPS_PKGS` in the Makefile).
- sudo: the rootfs build (debootstrap, chroot) and the image step need
  root. Nothing writes to a block device except `flash.sh`.
- Internet access, and about 4 GB of disk for `src/` and `out/`.
- A microSD card of 1 GB or more and a card reader.
- For FPGA designs only: Quartus Prime Lite with Cyclone V support
  ([docs/fpga.md](docs/fpga.md#install-quartus)).

`bsp/scripts/check-host.sh` runs before every build and stops with a clear
message if a tool, the Debian keyring or the qemu-arm binfmt handler is
missing.

## Your image vs. a published one

`make image` builds *your* image: it includes your SSH key
(`bsp/rootfs/overlay/authorized_keys`) and anything you set in `local.mk`,
such as a password. Git ignores both files, but the image contains them, so
don't share `out/de10-nano.img`. To publish, use `make release`
([Releases](docs/building.md#releases)).

## Roadmap

- [x] **Platform**: mainline U-Boot, LTS kernel, Debian 13; first-boot
  resize and host keys; reproducible, CI-built, signed releases
- [x] **FPGA base design**: HPS + lightweight bridge + PIOs, built from
  `make`; loaded by U-Boot or by a Linux overlay with mainline drivers
- [ ] **Custom peripheral and driver** (next): an FPGA block of my own
  with registers and an interrupt, its device tree binding, a Linux
  platform driver and a userspace tool
- [ ] **FPGA to memory data path**: stream data from the fabric into
  DDR through the FPGA-to-SDRAM bridge with DMA
- [ ] Send the U-Boot fix upstream

## Docs

- [docs/building.md](docs/building.md): build targets, settings,
  reproducibility, releases, board self-test
- [docs/flashing.md](docs/flashing.md): writing the card, first boot
- [docs/boot-flow.md](docs/boot-flow.md): boot ROM to login, SD layout,
  FPGA loading
- [docs/fpga.md](docs/fpga.md): Quartus, building and loading FPGA
  designs, `hw/base`
- [docs/debugging-notes.md](docs/debugging-notes.md): the problems hit
  bringing this up, and how each was found and fixed

## Layout

```
Makefile          build entry point; targets are listed at the top
versions.conf     pinned versions (public: no settings or secrets)
bsp/uboot/        U-Boot config fragment, patches
bsp/kernel/       kernel config fragment, patches
bsp/dts/          board DTS, generic overlays
bsp/rootfs/       packages.txt, packages.lock, setup.sh, overlay/ (files
                  copied into the image)
bsp/scripts/      build, release, flash and board-test scripts
hw/base/          FPGA design: Platform Designer script, top level, pins,
                  timing, device tree overlay
sw/lwpio/         register-level test tool for hw/base
.github/          CI build and release workflows
docs/
local.mk          your settings, e.g. password (optional, not in git)
out/, src/        build output and fetched sources (not in git)
```

## Licence

GPL-2.0-only, the same as the Linux kernel, so the kernel and U-Boot
patches can live in the repo under the repo's own licence. Every source
file carries an `SPDX-License-Identifier` line. Upstream sources fetched
into `src/` keep their own licences. Quartus Prime Lite, used to build the
FPGA designs, is Altera's software under Altera's licence and isn't part
of this repo.
