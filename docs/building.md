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
| `overlays/*.dtbo` | compiled overlays from `bsp/dts/overlays/` and `hw/<design>/` |
| `kernel.release` | kernel version string |

`make rootfs` and `make image` call `sudo`. They need it for debootstrap,
chroot, and reading root-owned files into the ext4 image. Nothing touches a
block device: the image is assembled from regular files with mtools,
`mke2fs -d`, `sfdisk` and `dd`.

Run the build directly in a terminal, not piped (`make image | tee log`):
with a pipe, the rootfs build has hung inside the chroot's `apt-get`. See
[debugging-notes.md](debugging-notes.md#6-the-build-froze-and-left-mounts-behind).

### Settings

Set on the command line or in `local.mk`. Git ignores `local.mk`, so a
password set there stays on your machine. Don't put settings in
`versions.conf`: it's public and holds only version pins.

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
| `uboot` | `out/u-boot-with-spl.sfp` | `UBOOT_*` in versions.conf, `bsp/uboot/` changes (kbuild handles the rest) |
| `kernel` | `out/zImage`, modules | `LINUX_*`, `bsp/kernel/` changes |
| `dtbs` | DTB and overlays | `bsp/dts/` changes, kernel tag changes |
| `rootfs` | `out/build/rootfs/` | `DEBIAN_*`, `bsp/rootfs/{packages.txt,setup.sh,overlay/}` changes |
| `image` | all of the above, then the image | always (about a minute) |
| `release` | an image safe to publish, in `out/release/` (below) | always |
| `fpga` | `out/fpga/<design>.rbf`, see [fpga.md](fpga.md) | `hw/<design>/` changes |
| `deploy` | installs the build on a running board for good (below) | always |
| `bdt` | checks, build, deploy and board test in one go, into one log (below) | always |
| `lint` | shellcheck on all scripts | |
| `clean` | removes `out/` except the download cache; keeps `src/` | |
| `distclean` | removes `out/` and `src/` | |

Every image also gets each design's committed bitstream,
`hw/<design>/prebuilt/<design>.rbf` (checked against its `.sha256`), in
`/usr/lib/firmware/`. To refresh a bitstream after changing a design: commit
the change, `make fpga FPGA_DESIGN=<design>`, then `make prebuilt
FPGA_DESIGN=<design>` and commit the three files it writes.

User, password, hostname, `authorized_keys`, and `RBF` are applied at the
image stage on a copy of the rootfs. Changing them doesn't rebuild the rootfs.

The debootstrap result is cached in `out/cache/` (and so are downloaded
.debs), so a rootfs rebuild after editing `packages.txt` or `setup.sh` skips
debootstrap. Delete `out/cache/` to start fresh.

## Reproducibility

Everything that goes into the image is pinned in `versions.conf`:

- **U-Boot and kernel**: a tag and the commit it points to
  (`UBOOT_COMMIT`, `LINUX_COMMIT`). `fetch-src.sh` stops the build if the
  fetched tag resolves to any other commit, so a tag moved upstream can't
  silently change the source.
- **Debian packages**: `DEBIAN_SNAPSHOT`. debootstrap and apt install from
  [snapshot.debian.org](https://snapshot.debian.org) as it was at that
  time, so a build next year installs the same package versions as one
  today. The rootfs build writes the exact list to
  `out/build/rootfs.packages`. snapshot.debian.org is slower than the normal
  mirrors and limits heavy use, so the first rootfs build takes longer.
- **Toolchain**: the build warns if the cross compiler's version differs
  from `TOOLCHAIN_GCC_VERSION`.
- **Quartus**: `QUARTUS_VERSION`, with installer checksums in
  [fpga.md](fpga.md).

The image on the board points apt at the normal Debian mirrors, not the
snapshot, so `apt upgrade` gets security fixes. The package lists from the
build are removed from the image, so run `sudo apt update` before the first
`apt install`.

The same inputs give an image that behaves the same, but not a
byte-identical one: file timestamps, filesystem UUIDs and the U-Boot build
date differ between builds.

## Deploy to a running board

```
make deploy BOARD=<board-ip> [DESIGN=base]
```

Installs the current build on the board so it survives a reboot, and makes
the board boot `DESIGN` (`BOARD` can go in `local.mk`). It builds the
kernel and `dtbs`, collects everything in `out/deploy/stage/` laid out
like the root filesystem, copies that to `~/.deploy/stage/` on the board,
and runs `de10-deploy install` there as root:

- bitstreams: each design's `out/fpga/<design>.rbf` if it is newer than
  the prebuilt one, else the prebuilt one; all overlays;
- kernel modules into `/usr/lib/modules/<release>/updates/` (depmod
  prefers that directory), where the board's copy differs or is missing;
- the `de10-*` scripts and units from `bsp/rootfs/overlay/`.

`de10-deploy` stops the design's services and removes the applied design
before it copies anything, so a bitstream is never loaded under a running
one; then `depmod`, and it enables and starts `de10-overlay@<design>` and
the services that require it (and disables the other designs'). It
installs nothing outside those paths and refuses symlinks.
`de10-deploy status` shows the result; the log is
`/var/log/de10-deploy.log`.

One FPGA design at a time: `de10-overlay apply` refuses a design while
another one is applied. Applying one design over another used to hang the
board.

**The password.** The first deploy stops and prints the command to type
with your password. For later deploys without one, the dev board can get
the rule in `bsp/dev/de10-deploy.sudoers` (the command is printed too).
It lets `de10` run exactly `de10-deploy install`, `status` and `reboot`
as root, which makes anyone who can log in as `de10` root, since
`install` copies kernel modules from a directory `de10` writes. It is
never part of an image.

## Build, deploy, test: `make bdt`

```
make bdt BOARD=<board-ip> [DESIGN=base] [FPGA=1] [REBOOT=1]
```

Runs, stopping at the first failure: `make lint`; `make kernel dtbs` (and
`make fpga` for the design with `FPGA=1`, which fails if timing isn't
met); `make deploy` (and a reboot with `REBOOT=1`, waiting for the board
to finish booting); then `board-test.sh` and the design's own
`hw/<design>/bdt-test.sh` if it has one. Everything goes to
`out/bdt/<date>-<time>.log`, with `out/bdt/latest.log` pointing at the
newest; the last lines are a short summary and `BDT PASS` or `BDT FAIL at
<stage>`.

## Board self-test

```
bsp/scripts/board-test.sh <board-ip>
```

Checks a running board over SSH and prints PASS, WARN or FAIL per item:
kernel version against `versions.conf`, CPU and memory, systemd state,
first boot (rootfs resized, host keys, machine-id), clock and NTP, network
and DNS, apt sources, the installed packages against `packages.lock`, and
the FPGA (state, bridges, `hw/base` LEDs if the overlay is applied). It's
read-only and uses no sudo; with password login it asks for the password
once. Exit status is non-zero if anything failed.

On a freshly flashed release image:

```
PASS  kernel                 6.18.67 (pinned 6.18.67)
PASS  CPU                    armv7l, 2 cores
PASS  memory (DDR3)          1000 MiB visible to Linux
PASS  systemd                running, no failed units
INFO  boot time              1.712s (kernel) + 8.290s (userspace) = 10.002s
PASS  rootfs resized         29331 MiB on a 29819 MiB card (/dev/mmcblk0p2)
PASS  rootfs writable        rw
PASS  SSH host key           SHA256:qojx6TJGdizip/zinxFzB9tGHz8XBC6elufQ9pkttbI
PASS  machine-id             set
PASS  clock                  year 2026
PASS  time sync (NTP)        synchronized: yes
PASS  network                eth0 192.168.1.78/24, gateway 192.168.1.254
PASS  DNS                    deb.debian.org -> 2a04:4e42:22::644
PASS  apt sources            http://deb.debian.org/debian http://security.debian.org/debian-security
PASS  packages               139 match packages.lock
INFO  FPGA                   not configured (fpga0: power off); no .rbf on /boot

14 passed, 0 warnings, 0 failed
```

## Releases

For the maintainer: you don't need this to build or use the image.

Releases are published by CI: pushing a version tag (`git tag v0.2.0 &&
git push origin v0.2.0`) runs `.github/workflows/release.yml`, which runs
`make release`, signs build provenance for each file and creates the
GitHub Release. Running `make release` locally does the same build and
checks without publishing, which is a way to test before tagging.

`make release` builds an image that's safe for anyone to download, in
`out/release/`:

| File | |
|---|---|
| `de10-nano-<version>.img.xz` | the image |
| `de10-nano-<version>.packages.txt` | every Debian package and version in it |
| `de10-nano-<version>.buildinfo.txt` | git commit, build date, toolchain, `versions.conf` |
| `SHA256SUMS` | checksums of the three files |

`<version>` is `git describe --tags --always` (a tag such as `v1.0` if
the commit has one, otherwise the short commit id).

It refuses to build unless:

- the git tree is clean, so the release matches a commit exactly
- none of `USER_NAME`, `USER_PASSWORD`, `BOARD_HOSTNAME`, `SSH_KEY_ONLY`,
  `RBF`, `AUTHORIZED_KEYS`, `UBOOT_DEBUG` is set (`local.mk` is not read
  for a release)

It builds without `authorized_keys`, then reads the finished image (with
`debugfs`, no mounting) and stops if it finds any `authorized_keys`, any
SSH host key, or a password that isn't expired. So the published image has
the default user `de10` / `de10nano`, the password must be changed at first
login, and every board generates its own SSH host keys.

Your own image (`make image`) does contain your key and settings: never
upload `out/de10-nano.img` itself.

Downloaders check an image with:

```
sha256sum -c SHA256SUMS
```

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

Edit `versions.conf` and run `make image`. The affected source tree is
re-cloned (shallow, at the new tag), and patches are re-applied. If a patch
no longer applies, `git apply` fails and the build stops.

To find current versions:

```
git ls-remote --tags --refs https://source.denx.de/u-boot/u-boot.git 'v20*' | grep -v rc | tail -3
curl -s https://www.kernel.org/releases.json | python3 -c 'import json,sys; [print(r["moniker"], r["version"]) for r in json.load(sys.stdin)["releases"]]'
```

When you change a tag, set its `*_COMMIT` too. `^{}` gives the commit an
annotated tag points to:

```
git ls-remote https://source.denx.de/u-boot/u-boot.git 'refs/tags/v2026.10^{}'
git ls-remote https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git 'refs/tags/v6.18.67^{}'
```

To move to newer Debian packages, set `DEBIAN_SNAPSHOT` to a newer time
(format `20261211T000000Z`, UTC; any time works, snapshot.debian.org serves
the latest state at or before it). Empty `DEBIAN_SNAPSHOT` installs from
`DEBIAN_MIRROR` directly, which is not reproducible.

## Kernel patches

`bsp/kernel/patches/0001-of-configfs-overlay-interface.patch` adds
`CONFIG_OF_CONFIGFS`, the `/sys/kernel/config/device-tree/overlays/`
interface. Mainline doesn't have it, and Altera's linux-socfpga
`socfpga-6.18.53-lts` doesn't either. `drivers/of/configfs.c` is taken
unchanged from the Raspberry Pi kernel (`rpi-6.18.y`, commit in the patch
header). The Kconfig and Makefile hunks were written for mainline.

`bsp/kernel/patches/0002-i2c-altera-repeated-start-between-messages.patch`
fixes mainline's `i2c-altera`, the driver for the FPGA's I2C core: it
ended every message with a STOP, so a register read (write the register
number, then read) became two transactions. The ADV7513 HDMI transmitter
resets its register pointer on STOP, so every read returned register 0.
With the patch, a write followed by another message ends with a repeated
START instead. The scope's HDMI output needed it; the maze's will too.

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
