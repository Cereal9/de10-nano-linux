# Milestone A: the platform

Goal: a Linux system for the DE10-Nano built only from mainline sources,
reproducible by anyone, that loads an FPGA design at runtime and drives it
with stock kernel drivers. Larger designs can be built on it, such as
the oscilloscope prototype on the `scope` branch.

Released as **v0.1.0** (2026-12-12): [CHANGELOG](../CHANGELOG.md).

## Status

| Step | | Done | Evidence |
|---|---|---|---|
| 1 | Build skeleton | 2026-12-11 | `Makefile`, pinned `versions.conf`, host checks (`make deps`) |
| 2 | U-Boot | 2026-12-11 | mainline v2026.10 boots from SD after one fix ([debugging note 1](debugging-notes.md#1-spl-loads-itself-instead-of-u-boot)) |
| 3 | Kernel | 2026-12-11 | Linux 6.18 LTS with the configfs overlay patch |
| 4 | Root filesystem and image | 2026-12-11 | Debian 13, `make image`, guarded `flash.sh`; login over UART and SSH |
| 5 | First boot | 2026-12-12 | root filesystem grows to fill the card, own SSH host keys, forced password change |
| 6 | FPGA base design | 2026-12-12 | `hw/base`: LEDs, switches, buttons on the lightweight bridge; loaded from Linux by overlay; `lwpio` (now on the `scope` branch) |
| 7 | Reproducible releases | 2026-12-12 | commit and Debian snapshot pins, package lockfile, CI build on every push, signed release provenance |
| 8 | Board self-test | 2026-12-12 | `board-test.sh`: 14 passed, 0 failed on a freshly flashed release image |

## What was built, and where to read about it

```
SD card ─► Boot ROM ─► SPL ─► U-Boot ─► Linux 6.18 ─► Debian 13 (systemd, SSH)
                                                          │
                              de10-overlay apply base ────┤
                                                          ▼
                          FPGA manager programs the FPGA, bridges open,
                          LEDs / buttons / switches become Linux devices
```

| Part | Doc |
|---|---|
| Boot stages, from the boot ROM to the login prompt, and the SD card layout | [boot-flow.md](boot-flow.md) |
| Build targets, settings, pinning, the lockfile, releases, the self-test | [building.md](building.md) |
| Quartus, `hw/base`, overlays | [fpga.md](fpga.md) |
| Problems hit on the way and how each was found | [debugging-notes.md](debugging-notes.md) |
| The concepts, in plain terms | [background.md](background.md) |

## Decisions

1. **Mainline, not Altera's linux-socfpga.** Mainline 6.18 already has
   the board's device tree and the FPGA manager, bridge and region
   drivers. The one missing piece, configfs overlays, is missing from
   linux-socfpga too, so a vendor tree would add a fork without saving
   the patch. Details: [building.md](building.md#why-mainline-and-not-linux-socfpga).
2. **Load the FPGA from Linux with an overlay**, not only from U-Boot.
   Applying the overlay programs the FPGA and binds the drivers in one
   step, and a design can change without a reboot. U-Boot loading
   `/boot/soc_system.rbf` stays for designs without an overlay.
3. **Pin everything.** Sources by tag and commit (a tag can move, a
   commit can't), Debian packages by snapshot date, and every installed
   version in `bsp/rootfs/packages.lock`, checked on each build.
4. **Two patches, both small.** U-Boot: a stale Kconfig name that made
   SPL load itself (not yet sent upstream). Kernel: the configfs overlay
   interface, taken from the Raspberry Pi kernel.

## Results

- Boots to a login in about 10 s: 1.7 s kernel, 8.3 s userspace (`board-test.sh`).
- `hw/base` applied from Linux: LED0 blinks a heartbeat, the buttons are
  an input device, the switches are named GPIO lines.
- CI builds the whole image from scratch on every push; v0.1.0 was built
  by CI and carries a signed provenance record.

## Left over

- Send the U-Boot fix upstream.
- `SSH_KEY_ONLY` (disable password login over SSH) exists but is
  untested.
