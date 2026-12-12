# Boot flow

```
Boot ROM ──► SPL ──► U-Boot ──► (FPGA from soc_system.rbf) ──► Linux ──► systemd
 on-chip    p3 (0xA2)  p3          p1 FAT                       p1 FAT     p2 ext4
```

## 1. Boot ROM

The Cyclone V boot ROM reads the BSEL pins (SD/MMC on the DE10-Nano),
looks in the MBR for a partition of type `0xA2`, and loads the first
64 KiB SPL image from it into on-chip RAM. The partition number doesn't
matter, only the type. `u-boot-with-spl.sfp` holds four copies of the SPL
(the ROM tries each one in turn) followed by U-Boot proper.

## 2. SPL

U-Boot SPL brings up clocks, pin mux, and the DDR3 controller using the
handoff settings compiled into U-Boot (`board/terasic/de10-nano/qts/`,
from Terasic's reference design). It then loads U-Boot proper from the
same `0xA2` partition into DDR: partition start + 0x200 sectors (after the
four 64 KiB SPL copies).

Two upstream problems in v2026.10 are worked around here:

- `socfpga_de10_nano_defconfig` leaves SPL loading U-Boot from absolute
  sector 0x200, which is before the first partition on this layout.
  `bsp/uboot/de10-nano.config` switches it to "by partition type" (as
  `socfpga_de0_nano_soc_defconfig` already does).
- The function that adds the 0x200-sector offset
  (`board_spl_mmc_get_uboot_raw_sector()` in
  `arch/arm/mach-socfpga/board.c`) is guarded by Kconfig symbols that no
  longer exist, so it's compiled out and SPL reads its own image instead.
  `bsp/uboot/patches/0001-*` fixes the guard. Symptom without it:
  `mmc_load_image_raw_sector: mmc block read error` and `Error: -38`
  after "Trying to boot from MMC1".

If an FPGA design changes the HPS pin mux, clocks, or SDRAM settings,
these handoff files must be regenerated from that design. A design that
only uses the default HPS settings doesn't need this.

## 3. U-Boot

U-Boot loads its environment from the SD card at offset `0x4400`
(`CONFIG_ENV_IS_IN_MMC`). A new card has no saved environment, so the
compiled-in defaults apply (U-Boot prints a "bad CRC" warning; that's
expected).

Before the normal boot, `preboot` (from `bsp/uboot/de10-nano.config`) runs:

1. If `soc_system.rbf` exists on partition 1 (FAT), load it into RAM.
2. `fpga load 0` programs the FPGA through the FPGA manager.
3. `bridge enable` releases the HPS-to-FPGA, lightweight HPS-to-FPGA, and
   FPGA-to-HPS bridges from reset.

No file: nothing happens. Programming fails: U-Boot prints a message and
boots anyway.

The FPGA manager clock ratio comes from the MSEL switches (SW10), in both
U-Boot (`drivers/fpga/socfpga_gen5.c`) and Linux (`drivers/fpga/socfpga.c`).
The `.rbf` must match: MSEL[1:0]=00 for a plain bitstream, 01 for AES, 10
for compressed.

After a 2-second autoboot countdown, `bootcmd` (`run distro_bootcmd`) runs.
The upstream defconfig sets no `bootcmd` at all, so U-Boot would stop at
its prompt; the fragment sets it. Distro boot finds `extlinux/extlinux.conf` on the bootable FAT
partition, loads `zImage` and `socfpga_cyclone5_de10nano.dtb`, and starts
the kernel with:

```
root=/dev/mmcblk0p2 rootfstype=ext4 rootwait ro console=ttyS0,115200n8 net.ifnames=0
```

`net.ifnames=0` keeps the Ethernet interface named `eth0`.

If you run `saveenv`, the saved environment replaces the defaults,
including `preboot`. To go back to the defaults:
`env default -a; saveenv`.

## 4. Linux

Kernel: mainline stable 6.18 with one patch (configfs overlay interface).
Device tree: mainline `socfpga_cyclone5_de10nano.dts` plus
`bsp/dts/socfpga_cyclone5_de10nano-bsp.dts`, which enables the FPGA bridge
controllers. The DTB is built with `-@` so overlays can use its labels.

FPGA-related interfaces after boot:

| Path | What |
|---|---|
| `/sys/class/fpga_manager/fpga0` | FPGA manager (`state` is `operating` if U-Boot programmed it) |
| `/sys/class/fpga_bridge/br*` | bridges; `name` is `lwhps2fpga`, `hps2fpga` or `fpga2hps`, `state` is `enabled`/`disabled` |
| `/sys/class/fpga_region/region0` | `base_fpga_region`, target for FPGA overlays |
| `/sys/kernel/config/device-tree/overlays/` | apply overlays at runtime |

The bridge driver only changes a bridge's state if its node has a
`bridge-enable` property. The BSP DTS doesn't set it, so bridges stay as
U-Boot left them.

### Loading an FPGA design from Linux

`/usr/lib/firmware/overlays/soc_system.dtbo` (from
`bsp/dts/overlays/soc_system.dtso`) is a template FPGA region overlay. It
programs `/lib/firmware/soc_system.rbf`, with the bridges disabled while the
FPGA is being configured:

```
sudo mkdir /sys/kernel/config/device-tree/overlays/soc
echo overlays/soc_system.dtbo | sudo tee /sys/kernel/config/device-tree/overlays/soc/path
cat /sys/kernel/config/device-tree/overlays/soc/status   # applied
```

Add nodes for the IP in your design to the overlay source. Remove it with
`sudo rmdir /sys/kernel/config/device-tree/overlays/soc`.

## 5. Userspace

systemd starts:

- `serial-getty@ttyS0`: login on the UART at 115200.
- `systemd-networkd`: DHCP on `eth0`. `systemd-resolved` handles DNS and
  `systemd-timesyncd` sets the clock. The board has no RTC; until then the
  clock starts at the image build time (`/usr/lib/clock-epoch`).
- `ssh`: OpenSSH. Root login with a password is off, and root is locked.

First boot only:

- systemd generates `/etc/machine-id` (the image ships it empty).
- Debian's `sshd-keygen.service` runs `ssh-keygen -A` before `ssh`. The
  image contains no host keys, so every board gets its own. Debian only
  runs it when systemd detects a first boot, which an empty
  `/etc/machine-id` doesn't trigger, so a drop-in
  (`sshd-keygen.service.d/10-de10.conf`) runs it whenever the ed25519 host
  key is missing. RSA key generation takes several seconds on this CPU.
- `systemd-firstboot.service` is masked. Locale (`C.UTF-8`), timezone (UTC)
  and the root account are set in the image, and its interactive prompt
  would otherwise stop the boot on the serial console.
- `de10-growroot.service` runs `/usr/local/sbin/de10-growroot`. It extends
  p2 to the end of the card (`sfdisk -N 2`, `partx -u`), grows ext4 online
  with `resize2fs`, and then writes `/var/lib/de10-growroot.done`, which
  stops it from running again. If it fails, there's no marker and it tries
  again at the next boot. Delete the marker and reboot to run it again (for
  example after copying the image to a bigger card).

## SD card layout

| Partition | Start | Size | Type | Contents |
|---|---|---|---|---|
| (none) | 0 | 1 MiB | | MBR, U-Boot environment at 0x4400 |
| p3 | 1 MiB | 3 MiB | `0xA2` | `u-boot-with-spl.sfp` |
| p1 | 4 MiB | 64 MiB | `0x0C` FAT32, bootable | `zImage`, `.dtb`, `extlinux/`, optional `soc_system.rbf` |
| p2 | 68 MiB | rest | `0x83` ext4 | root filesystem, grown on first boot |

p3 is placed first so p2 can be the last partition and grow. p1 is
mounted at `/boot`. To change the FPGA image, replace
`/boot/soc_system.rbf` and reboot.
