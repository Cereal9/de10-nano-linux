# Building

Host: Ubuntu 26.04 x86_64. Needs about 6 GB of disk and network access.

## One-time setup

```
make deps
```

This installs the cross compiler, debootstrap, `qemu-user` and
`qemu-user-binfmt`, mtools, and the other tools listed in `DEPS_PKGS` in the
Makefile. It then runs `bsp/scripts/check-host.sh`. That check needs the
`qemu-arm` binfmt handler registered with the `F` flag, so armhf programs run
in the rootfs chroot without copying qemu into it.

Ubuntu 26.04 has no `qemu-user-static` package. `qemu-user` is statically
linked, and `qemu-user-binfmt` registers it.

## Build

```
make image
```

Output in `out/`:

| File | What |
|---|---|
| `de10-nano.img`, `de10-nano.img.xz` | SD card image |
| `u-boot-with-spl.sfp` | SPL + U-Boot (raw, partition 3) |
| `zImage`, `socfpga_cyclone5_de10nano.dtb` | kernel and device tree |
| `overlays/*.dtbo` | compiled overlays from `bsp/dts/overlays/` |
| `kernel.release` | kernel version string |

`make rootfs` and `make image` call `sudo`. They need it for debootstrap,
chroot, and reading root-owned files into the ext4 image. Nothing touches a
block device: the image is assembled from regular files with mtools,
`mke2fs -d`, `sfdisk` and `dd`.

### Settings

Set on the command line or in `local.mk` (untracked):

| Variable | Default | |
|---|---|---|
| `USER_NAME` | `de10` | login user, in groups `sudo`, `adm`, `systemd-journal` |
| `USER_PASSWORD` | `de10nano` | if left at the default, it must be changed at first login |
| `BOARD_HOSTNAME` | `de10-nano` | |
| `SSH_KEY_ONLY` | off | `1`: SSH accepts keys only, no passwords. Needs `authorized_keys` (below) |
| `RBF` | (none) | FPGA image, copied to the boot partition as `soc_system.rbf` and to `/lib/firmware/` |
| `JOBS` | `nproc` | |

Example `local.mk`:

```
USER_NAME = alice
USER_PASSWORD = something-long
```

SSH key login: put a public key file at `bsp/rootfs/overlay/authorized_keys`.
It's installed as `~USER_NAME/.ssh/authorized_keys` and is ignored by git.
For example:

```
cp ~/.ssh/id_ed25519.pub bsp/rootfs/overlay/authorized_keys
```

With `SSH_KEY_ONLY = 1` as well, the image gets
`/etc/ssh/sshd_config.d/10-de10-key-only.conf`, which turns off password
login over SSH. The password still works on the serial console, so you can
always get back in. The build stops if `SSH_KEY_ONLY=1` is set without an
`authorized_keys` file.

The password is hashed (`openssl passwd -6`) before it's used, and only the
hash goes into the image.

## Targets

| Target | Does | Rebuilds when |
|---|---|---|
| `uboot` | `out/u-boot-with-spl.sfp` | `UBOOT_*` in versions.env, `bsp/uboot/` changes (kbuild handles the rest) |
| `kernel` | `out/zImage`, modules | `LINUX_*`, `bsp/kernel/` changes |
| `dtbs` | DTB and overlays | `bsp/dts/` changes, kernel tag changes |
| `rootfs` | `out/build/rootfs/` | `DEBIAN_*`, `bsp/rootfs/{packages.txt,setup.sh,overlay/}` changes |
| `image` | all of the above, then the image | always (about a minute) |
| `lint` | shellcheck on all scripts | |
| `clean` | removes `out/` except the download cache; keeps `src/` | |
| `distclean` | removes `out/` and `src/` | |

User, password, hostname, `authorized_keys`, and `RBF` are applied at the
image stage on a copy of the rootfs. Changing them doesn't rebuild the rootfs.

The debootstrap result is cached in `out/cache/` (and so are downloaded
.debs), so a rootfs rebuild after editing `packages.txt` or `setup.sh` skips
debootstrap. Delete `out/cache/` to start fresh.

## How each piece is built

**U-Boot**: `socfpga_de10_nano_defconfig`, then `bsp/uboot/de10-nano.config`
is merged with `scripts/kconfig/merge_config.sh`, then `olddefconfig`.
Patches in `bsp/uboot/patches/` are applied after the clone (see
[boot-flow.md](boot-flow.md) for what they fix).

`make UBOOT_DEBUG=1 ...` also applies any patches in
`bsp/uboot/debug-patches/` (empty by default; put temporary `debug()` or
`printf()` patches there). SPL's console works from "U-Boot SPL ..."
onward, so this is enough for anything after that line.
`CONFIG_DEBUG_UART` together with `CONFIG_LOGLEVEL=7` gave no output at
all (likely early output while UART0 is still in reset); without the log
level change it wasn't reliably tested.

**Kernel**: `socfpga_defconfig` plus `bsp/kernel/de10-nano.config`, the same
way. Patches in `bsp/kernel/patches/` are applied after the clone.

For both, `bsp/scripts/check-config.sh` fails the build if any line of the
fragment is missing from the final `.config`. That happens when Kconfig
drops an option because of an unmet dependency, which merge_config.sh only
warns about.

**Device tree**: `bsp/scripts/build-dtb.sh` runs cpp and dtc with the
kernel's include paths and warning flags, plus `-@`. The board file
`#include`s the mainline DTS.

**Rootfs**: `bsp/scripts/build-rootfs.sh`. debootstrap minbase → copy
`bsp/rootfs/overlay/` → `apt-get install` from `packages.txt` in a chroot →
`setup.sh` in the chroot → clean up. dpkg path excludes
(`overlay/etc/dpkg/dpkg.cfg.d/90-de10-minimal`) keep docs, man pages, and
locales out. They stay in place on the board too.

**Image**: `bsp/scripts/build-image.sh`. See [boot-flow.md](boot-flow.md)
for the layout.

## Changing versions

Edit `versions.env` and run `make image`. The affected source tree is
re-cloned (shallow, at the new tag), and patches are re-applied. If a patch
no longer applies, `git apply` fails and the build stops.

To find current versions:

```
git ls-remote --tags --refs https://source.denx.de/u-boot/u-boot.git 'v20*' | grep -v rc | tail -3
curl -s https://www.kernel.org/releases.json | python3 -c 'import json,sys; [print(r["moniker"], r["version"]) for r in json.load(sys.stdin)["releases"]]'
```

## Kernel patch

`bsp/kernel/patches/0001-of-configfs-overlay-interface.patch` adds
`CONFIG_OF_CONFIGFS`, the `/sys/kernel/config/device-tree/overlays/`
interface. Mainline doesn't have it, and Altera's linux-socfpga
`socfpga-6.18.53-lts` doesn't either. `drivers/of/configfs.c` is taken
unchanged from the Raspberry Pi kernel (`rpi-6.18.y`, commit in the patch
header). The Kconfig and Makefile hunks were written for mainline.

## Why mainline and not linux-socfpga

Mainline v6.18 has `socfpga_cyclone5_de10nano.dts` covering the board, and
the FPGA manager, bridge, and region drivers. The one feature mainline
lacks (configfs overlays) is missing from linux-socfpga too, so using
Altera's tree would add a vendor fork without removing the patch.

## U-Boot patch

`bsp/uboot/patches/0001-arm-socfpga-fix-stale-kconfig-symbols-raw-sector.patch`
changes `CONFIG_TARGET_SOCFPGA_{ARRIA10,GEN5}` to
`CONFIG_ARCH_SOCFPGA_{ARRIA10,GEN5}` in `arch/arm/mach-socfpga/board.c`.
Without it, SPL can't load U-Boot proper from the `0xA2` partition. Not
sent upstream yet.
