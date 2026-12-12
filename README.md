# de10-nano-linux

Modern, minimal Debian trixie image for the Terasic DE10-Nano (Cyclone V SoC). Reproducible build of mainline U-Boot, LTS kernel, and rootfs. `hw/` holds FPGA designs built with Quartus Prime Lite (`make fpga`), and `sw/` holds board tools (`make sw`); see [docs/fpga.md](docs/fpga.md).

![Block diagram: the dev host builds the SD image and reaches the board over UART, Ethernet and microSD; on the Cyclone V, the HPS runs U-Boot, Linux and Debian and connects to the FPGA fabric through three bridges and the FPGA manager](docs/architecture.svg)

| Component | Version |
|---|---|
| U-Boot | v2026.10, `socfpga_de10_nano_defconfig` |
| Kernel | v6.18.67 (mainline stable, LTS) + configfs overlay patch |
| Rootfs | Debian 13 trixie armhf, minbase + systemd, networkd, OpenSSH |
| Toolchain | Ubuntu `gcc-arm-linux-gnueabihf` 15.2 |

Exact pins are in [versions.conf](versions.conf): each tag with the commit
it must resolve to, and a [snapshot.debian.org](https://snapshot.debian.org)
date so every build installs the same Debian package versions. See
[Reproducibility](docs/building.md#reproducibility).

## Requirements

- An x86_64 Debian or Ubuntu host. `make deps` installs packages with `apt`.
  Tested on Ubuntu 26.04; other hosts need the same packages installed by
  hand (see `DEPS_PKGS` in the Makefile).
- sudo. `make deps`, the rootfs build (debootstrap and a chroot) and the
  image step need root.
- Internet access: the build clones U-Boot and Linux and downloads Debian
  packages.
- About 4 GB of free disk space for `src/` and `out/`.
- A microSD card (the image is 288 MiB; any card of 1 GB or more works) and
  a USB card reader.

Every build target first runs `bsp/scripts/check-host.sh`. It stops with a
message if a tool is missing, the Debian archive keyring isn't installed,
or the qemu-arm binfmt handler isn't registered with the `F` flag. A
cross-compiler version other than the pinned one only gives a warning.

A first build takes a while: the kernel compiles, and the Debian packages
are installed through qemu. Later builds only redo what changed.

## Quick start

```
make deps     # once: host packages (sudo)
make image    # -> out/de10-nano.img and .img.xz
```

Find the card reader's device name. Run `lsblk -d -o NAME,SIZE,MODEL,TRAN`
before and after inserting the card; the new entry (for example `sda`,
with the card's size) is the one to use:

```
bsp/scripts/flash.sh /dev/sda    # use your device name, not this example
```

`flash.sh` refuses non-removable disks and the disk holding `/`, shows the
device's model and size, and writes only after you type `yes`. See
[docs/flashing.md](docs/flashing.md).

The board boots to a login on the UART (115200 8N1, mini-USB J4). Default
user `de10`, password `de10nano`, which must be changed at first login. Set
`USER_PASSWORD=...` to use your own.

Status: tested on hardware: UART login, first-boot resize, DHCP on
Ethernet, SSH login over the network, the FPGA manager and bridges in
sysfs, and the `hw/base` design (LEDs, switches and buttons from Linux).

The root filesystem grows to fill the card on first boot. Each board
generates its own SSH host keys.

FPGA: put an `.rbf` at `soc_system.rbf` on the boot partition (or build
with `RBF=path/to.rbf`) and U-Boot programs it before Linux starts. From
Linux, the FPGA manager, bridges, and regions are under `/sys/class/fpga_*`,
and device tree overlays can be applied through
`/sys/kernel/config/device-tree/overlays/`.

## Your image vs. a published one

`make image` builds your own image: it includes your SSH key
(`bsp/rootfs/overlay/authorized_keys`) and anything you set in `local.mk`,
such as a password. Git ignores both files, but the image contains them, so
don't share `out/de10-nano.img`.

To publish an image, use `make release`. It builds from a clean checkout
with default settings and no key, checks the result for SSH keys and an
unexpired password, and writes the image with its package list and
`SHA256SUMS` to `out/release/`. See [Releases](docs/building.md#releases).

## Docs

- [docs/building.md](docs/building.md): build targets, settings, how each
  piece is built
- [docs/flashing.md](docs/flashing.md): writing the card, first boot, what
  to check
- [docs/fpga.md](docs/fpga.md): installing Quartus, building and loading
  FPGA designs, the `hw/base` register map
- [docs/boot-flow.md](docs/boot-flow.md): boot ROM to login, SD layout,
  FPGA loading
- [docs/architecture.svg](docs/architecture.svg) (PNG:
  [docs/architecture.png](docs/architecture.png)): block diagram of the
  stack and the host, board and HPS-FPGA links

## Layout

```
Makefile        build entry point
versions.conf   pinned versions (public: no settings or secrets)
bsp/uboot/      U-Boot config fragment, patches
bsp/kernel/     kernel config fragment, patches
bsp/dts/        board DTS, overlays/
bsp/rootfs/     packages.txt, setup.sh (runs in chroot), overlay/
bsp/scripts/    build and flash scripts
hw/             FPGA designs (hw/base: LEDs, switches, buttons on the LW bridge)
sw/             board tools (sw/lwpio: test hw/base from Linux)
docs/
out/, src/      build output and fetched sources (not in git)
local.mk        your settings, e.g. password (optional, not in git)
```
