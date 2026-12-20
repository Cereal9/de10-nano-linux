# Debugging notes

Problems found while bringing this image up on real hardware, and how each
was tracked down. Each one is fixed in the repo; the notes say where.
Notes about the scope (the ADC, `hw/adc`, `lwpio`) name files that are
now on the `scope` branch.

## 1. SPL loads itself instead of U-Boot

**Symptom.** With mainline U-Boot v2026.10, the board stopped in SPL:

```
Trying to boot from MMC1
mmc_load_image_raw_sector: mmc block read error
Error: -38
```

**Investigation.** The Cyclone V boot ROM loads SPL from the start of the
`0xA2` partition. SPL should then load U-Boot proper from the same
partition, `0x40000` bytes further in: `u-boot-with-spl.sfp` holds four
64 KiB copies of SPL before U-Boot. A debug patch printing the header SPL
read showed `ea00001f e59ff054 ...`: ARM exception vectors, the start of
SPL itself, not U-Boot's image magic `0x27051956`. So SPL was reading at
offset 0.

The offset is added by `board_spl_mmc_get_uboot_raw_sector()` in
`arch/arm/mach-socfpga/board.c`, which returns `SPL_PAD_TO * 4 / 512 +
raw_sect`. The function exists in the source, but isn't in the SPL
binary. Its guard is:

```c
#if (defined(CONFIG_TARGET_SOCFPGA_ARRIA10) || \
     defined(CONFIG_TARGET_SOCFPGA_GEN5)) && defined(CONFIG_XPL_BUILD)
```

Neither symbol exists any more: they were renamed to
`CONFIG_ARCH_SOCFPGA_*`. The preprocessor silently drops the function,
and SPL falls back to the weak default, which adds no offset.

**Root cause.** A Kconfig rename upstream that missed this file.

**Fix.** `bsp/uboot/patches/0001-arm-socfpga-fix-stale-kconfig-symbols-raw-sector.patch`
corrects the guard. It affects every Cyclone V and Arria 10 board that
boots U-Boot from an `0xA2` partition.

## 2. U-Boot stops at its prompt

**Symptom.** After SPL worked, U-Boot counted down and then sat at
`=>` instead of booting.

**Root cause.** `socfpga_de10_nano_defconfig` has
`# CONFIG_USE_BOOTCOMMAND is not set`, so there is no `bootcmd` and
autoboot has nothing to run.

**Fix.** `bsp/uboot/de10-nano.config` sets `CONFIG_USE_BOOTCOMMAND=y` and
`CONFIG_BOOTCOMMAND="run distro_bootcmd"`. `bsp/scripts/check-config.sh`
fails the build if any line of the fragment is missing from the final
`.config`, so this can't be silently dropped.

## 3. No SSH on first boot

**Symptom.** `ssh.service` failed at every boot: no host keys.

**Investigation.** The image deliberately ships without host keys, so
every board makes its own. Debian's `sshd-keygen.service` creates them,
but only under `ConditionFirstBoot=yes`. systemd decides "first boot" from
`/etc/machine-id`. The image ships that file empty, which systemd fills in
but doesn't count as a first boot. So the key generator never ran.

**Fix.** A drop-in,
`bsp/rootfs/overlay/etc/systemd/system/sshd-keygen.service.d/10-de10.conf`,
clears `ConditionFirstBoot` and uses
`ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key` instead: generate keys
whenever they're missing. `make release` checks the published image
contains no host keys. On hardware, the board's key fingerprint differs
from the one the openssh package generated during the build.

## 4. "Unit file changed on disk"

**Symptom.** After first boot, `systemctl` warned that unit files had
changed on disk and suggested `daemon-reload`.

**Investigation.** The board has no RTC, so the clock starts at 1970
until NTP syncs. The first suspect was image files with build-time
timestamps "in the future". Stamping `/usr/lib/clock-epoch` at build time
makes systemd start the clock at the build date, but the warning stayed.
The actual cause: the first-boot resize service disabled itself with
`systemctl disable`, which edits `/etc/systemd/system` while systemd is
running.

**Fix.** `de10-growroot.service` no longer changes its own unit. It writes
a marker, `/var/lib/de10-growroot.done`, and has
`ConditionPathExists=!` on it. Verified: no warning, and on the next boot
the unit reports "start condition unmet". The `clock-epoch` stamp was kept,
because logs from before NTP sync now have sensible dates.

## 5. FPGA bitstream format: read it, don't guess it

The FPGA only accepts the bitstream format its MSEL pins select: plain,
compressed or encrypted. On the DE10-Nano those are DIP switches (SW10),
and their ON/OFF polarity isn't obvious from the board.

Instead of guessing, `lwpio msel` reads the FPGA manager's status register
(`0xFF706000`, MSEL in bits 7:3, decoded the same way as Linux's
`drivers/fpga/socfpga.c`). With SW10 all ON:

```
msel 0x00: FPP x16, fast POR, plain (RBF_COMPRESS=0)
```

So `make fpga` defaults to a plain bitstream. The first build was
compressed, which this board would have rejected.

## 6. The build froze, and left mounts behind

**Symptom.** `make image | tee build.log` stopped partway through the
rootfs build, during `apt-get` in the chroot. After Ctrl-C, `/proc`,
`/sys` and `/dev` were still mounted inside the rootfs tree.

**Investigation.** Without the pipe, the same build ran to completion.
The likely cause is sudo's `use_pty` (on by default in Ubuntu), which
runs the command on its own pseudo-terminal; with the pipe as well,
apt in the chroot stopped making progress. The exact mechanism wasn't
pinned down: running unpiped was enough.

**Fix.**
- Don't pipe `make image`. `docs/building.md` says so.
- The cleanup problem was general: Ctrl-C killed the script before its
  `EXIT` trap could unmount. `build-rootfs.sh` and `build-image.sh` now
  also trap `INT`, `TERM` and `HUP` and turn them into a normal exit, so
  cleanup always runs.
- `build-rootfs.sh` refuses to delete a tree that still has anything
  mounted inside it, rather than risk deleting through a bind mount into
  the host's `/dev`.

## 7. Same packages, "different" list

**Symptom.** The board self-test reported 7 packages differing from
`bsp/rootfs/packages.lock` on a freshly flashed board.

**Root cause.** Both lists had identical lines in a different order. The
build sorted with the host's locale (`en_US`), the board with `C`, and the
two orderings disagree on names like `libc-bin` and `libcap-ng0`.

**Fix.** Every package list is sorted with `LC_ALL=C` (byte order). The
board test now reports all 139 packages matching.

## 8. The overlay that passed every offline check

**Symptom.** Applying the `hw/base` overlay on the board programmed the
FPGA (`writing base.rbf to Altera SOCFPGA FPGA Manager`), then failed:

```
OF: overlay: ERROR: changing value of #address-cells is not allowed in /soc/base_fpga_region
```

**Investigation.** The overlay had compiled, and `fdtoverlay` had applied
it cleanly to the board's DTB on the host. The message comes from
`drivers/of/overlay.c`, which refuses an overlay that changes
`#address-cells` or `#size-cells` on a node that already exists. The
region in `socfpga.dtsi` has 1 address cell; the overlay used 2, so its
children could be addressed as `<bridge offset>`. `fdtoverlay` doesn't
apply that rule, so the offline check couldn't catch it.

**Fix.** The overlay keeps the region's cell sizes and addresses the PIOs
by physical address, with `ranges` limited to the two bridge windows. The
template overlay in `bsp/dts/overlays/` had the same problem and was fixed
too. On the board the overlay now applies, and the self-test reports the
FPGA, bridges and all 8 LEDs.

**Lesson.** An offline merge proves the references resolve, not that the
kernel will accept the overlay. The board is the test.


## 9. Smoke from the ADC header

**Symptom.** While wiring the 10 kΩ pot to the ADC header (J15) with the
board powered, connecting the GND and ADC wires produced smoke. The board
was unplugged at once.

**Investigation.** The cause wasn't confirmed. The most likely one is a
wire on the wrong pin: J15 lies sideways on the board (2 rows of 5), but
the manual's Figure 3-22 draws it upright, and pin 1 (5 V) and pin 10
(GND) sit at opposite corners. Reading the upright drawing onto the
sideways header can put a wire across 5 V and GND. Figure 5-4 and the
silkscreen ("1 ▼" top right, "10" bottom left) show the real orientation.
Before going further:
- The pot was tested on a separate board (an STM32 Nucleo-L432KC ADC) and
  read correctly, so it wasn't damaged.
- With the board powered and nothing on J15, pin 1 to pin 10 read 5 V,
  so the 5 V rail wasn't shorted or damaged.

**Fix.** `docs/milestone-b.md` now draws J15 as it sits on the board and
brings the pot up in stages:
1. GND and wiper only, so no supply is connected.
2. 5 V through a 2.2 kΩ resistor at the header end, so a wire on the
   wrong pin draws at most 2.3 mA.

Each stage is checked with a meter, power off, before power goes on: pin 1
to pin 10 read 12.2 kΩ (2.2 kΩ + 10 kΩ), not a short. The `hw/adc` LED bar
then followed the pot, which shows the ADC input survived.

**Lesson.** Wire with the power off, find pin 1 on the board rather than
in a drawing, and measure the resistance between the supply pins before
power goes on. A series resistor in the supply wire costs nothing here,
because the ADC reads only up to 4.096 V anyway.
