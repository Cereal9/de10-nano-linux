# Changelog

## v0.1.0 (2026-12-12)

First public version: a platform others can build on.

### Platform
- Mainline U-Boot v2026.10 with a fix for SPL loading itself from the
  `0xA2` partition (stale Kconfig guard), and an autoboot `bootcmd`.
- Linux 6.18.67 LTS with the configfs device tree overlay interface.
- Debian 13 trixie armhf: systemd, networkd (DHCP), OpenSSH, sudo.
- First boot: the root filesystem grows to fill the card, the board
  generates its own SSH host keys, the default password must be changed.
- Guarded `flash.sh`: only removable disks, never the system disk, and only
  after typing `yes`.

### FPGA
- `hw/base`: HPS with the lightweight bridge and PIOs for the 8 LEDs, 4
  switches and 2 buttons; `make fpga` runs Platform Designer and Quartus
  from scripts and checks timing.
- Device tree overlay that programs the FPGA from Linux and binds mainline
  drivers: LEDs in `/sys/class/leds`, buttons as an input device, switches
  as named GPIO lines. `de10-overlay` tool and `de10-overlay@` service.
- U-Boot loads `/boot/soc_system.rbf` at boot, for designs without an
  overlay.
- `lwpio`: register-level test tool, including reading the MSEL setting.

### Reproducibility and integrity
- U-Boot and kernel pinned by tag and commit; the build stops if a tag
  moves.
- Debian packages from snapshot.debian.org at a pinned date, with the exact
  versions in `bsp/rootfs/packages.lock` (`make check-lock`).
- `make release`: builds from a clean tree with default settings, checks
  the image has no SSH keys and an expiring password, writes checksums,
  the package list and build info.
- GitHub Actions: full image build on every push; on a version tag, a
  CI-built release with signed build provenance.
- `board-test.sh`: read-only self-test of a running board over SSH.

### Licence
- GPL-2.0-only (was GPL-3.0), matching the kernel and U-Boot that the
  patches apply to. SPDX identifiers in every source file.
