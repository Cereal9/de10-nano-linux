# Getting started

From an unopened DE10-Nano to a Linux login over SSH, step by step. Allow
about 15 minutes with a downloaded image, or 30 to 60 minutes if you build
it yourself.

1. [Prerequisites](#1-prerequisites): knowledge, tools, hardware
2. [Get the image](#2-get-the-image): download it, or build it
3. [Write the SD card](#3-write-the-sd-card)
4. [Connect the board](#4-connect-the-board)
5. [First boot and login](#5-first-boot-and-login)
6. [Log in over SSH](#6-log-in-over-ssh)
7. [Check the board](#7-check-the-board)
8. [Optional: load the FPGA design](#8-optional-load-the-fpga-design)

[Troubleshooting](#troubleshooting) is at the end.

## 1. Prerequisites

Like a course's prerequisites: **required** means you'll need it to follow
this guide; **recommended** means it helps you understand what's happening
or change the project, but every step explains itself without it.

### Knowledge

**Required**

- Basic Linux command-line use: running commands, moving between folders
  (`cd`, `ls`), using `sudo`, and reading an error message.
- Editing a text file with any editor (`nano` is the simplest).

**Recommended**

| Area | Why it helps | Where it's used |
|---|---|---|
| Bash scripting | read and change the build, flash and test scripts | `bsp/scripts/`, `bsp/rootfs/setup.sh` |
| C | board tools now, Linux kernel drivers next | `sw/lwpio/`, kernel and U-Boot patches |
| Make | see what each build step does and what rebuilds | `Makefile` |
| Computer architecture: memory-mapped registers, buses, interrupts | how Linux talks to the FPGA | `sw/lwpio/`, `hw/base/` |
| Embedded Linux: bootloader, kernel configuration, device tree | change kernel options, add hardware, debug boot | `bsp/uboot/`, `bsp/kernel/`, `bsp/dts/` |
| Linux administration: apt, systemd, networking (IP, DHCP, SSH) | manage the board, add packages and services | `bsp/rootfs/`, using the board |
| Digital logic | understand the FPGA design | `hw/base/` |
| Verilog | change or write FPGA designs | `hw/base/de10_nano_base.v` |
| Git | get the code, track your changes | the whole repository |

The repository has no Python or C++ code. Python is only a tool the U-Boot
build uses, installed for you by `make deps`.

New terms (SPL, device tree, chroot, MSEL, bridge ...) are explained in a
few lines each in [background.md](background.md).

### Tools

You don't need to know these beforehand; the guide gives every command.
Knowing what each one is for makes the output easier to follow.

**On your PC**

| Tool | What it's for | Step |
|---|---|---|
| `git` | download the repository | 2 |
| `make` | run the build (`make deps`, `make image` ...) | 2b |
| `apt`, `sudo` | install packages; run a command as administrator | 2b |
| `sha256sum`, `gh` | check a download is intact and built by this repo's CI | 2a |
| `lsblk` | list disks, to find the SD card | 3 |
| `flash.sh` (uses `dd`, `xz`) | write the image to the card | 3 |
| `picocom` | serial terminal for the board's console | 4, 5 |
| `ssh`, `scp`, `ssh-copy-id`, `ssh-keygen` | log in to the board, copy files, set up key login | 6, 8 |
| `board-test.sh` | check a running board | 7 |
| Quartus Prime Lite | compile the FPGA design (optional) | 8 |

**On the board**

| Tool | What it's for |
|---|---|
| `ip`, `networkctl` | show the network address and link |
| `systemctl`, `journalctl` | services and logs |
| `dmesg` | kernel messages: drivers, FPGA loading |
| `apt` | install software (run `sudo apt update` first) |
| `de10-overlay` | load or remove an FPGA design and its devices |
| `gpioget`, `evtest` | read the switches and buttons once the FPGA design is loaded |
| `lwpio` | read and write the FPGA's registers directly (testing) |

**Used by the build, behind the scenes**: the ARM cross compiler
(`arm-linux-gnueabihf-gcc`), `debootstrap`, `chroot` and `qemu` (to
assemble Debian for ARM on a PC), `dtc` (device tree compiler), and the
file system tools that assemble the image. `make deps` installs them all.

### Hardware and equipment

**Required**

| Item | Notes |
|---|---|
| Terasic DE10-Nano | Any revision. |
| 5 V DC power adapter | The one in the DE10-Nano kit. The board starts as soon as it has power. |
| microSD card, 1 GB or more | Writing the image erases the whole card, including the Terasic image the kit's card ships with. Use a spare card to keep that. |
| microSD card reader | USB or built into the PC. |
| USB cable, mini-B to your PC | For the serial console on the board's UART connector (J4). |
| Ethernet cable and a router or switch | The board gets its address from the network (DHCP), as almost every home or office network provides. |
| A PC running Linux | See below. |

**The PC**

| To | You need |
|---|---|
| Download a ready image | Any Linux PC with internet access. |
| Build the image | x86_64, Ubuntu 26.04 (tested) or a recent Debian, sudo rights, internet access, about 4 GB of free disk. More CPU cores make the kernel build faster. |
| Build FPGA designs (optional) | The same, plus about 12 GB for Quartus Prime Lite and its downloads. |

**Board switches.** Leave them as they are. The DE10-Nano always boots from
the microSD card. The MSEL switches (SW10) only matter for loading an FPGA
design: see [step 8](#8-optional-load-the-fpga-design).

## 2. Get the image

Pick one: **2a** is quicker, **2b** builds everything from source.

First, get the repository. You need it either way, for the flash script
and the board test:

```
sudo apt install git make
git clone https://github.com/Cereal9/de10-nano-linux.git
cd de10-nano-linux
```

### 2a. Download a release

From the [latest release](https://github.com/Cereal9/de10-nano-linux/releases/latest),
download `de10-nano-<version>.img.xz` and `SHA256SUMS` into the
`de10-nano-linux` folder. Then check the download isn't damaged:

```
sha256sum -c SHA256SUMS --ignore-missing
```

You should see `de10-nano-<version>.img.xz: OK`.

Optionally, prove the file was built by this repository's CI and not
changed since (needs `gh` 2.49 or newer, from
[GitHub's install page](https://github.com/cli/cli#installation)):

```
gh attestation verify de10-nano-*.img.xz --repo Cereal9/de10-nano-linux
```

Go on to [step 3](#3-write-the-sd-card).

### 2b. Build it yourself

Each step below is one `make` target, in order. `make image` on its own
runs steps 3 to 7 for you; running them one at a time shows what each
does. Every target is incremental: running it again redoes only what
changed.

Don't pipe the build into `tee` or another command. Run it directly in the
terminal (see [debugging notes](debugging-notes.md#6-the-build-froze-and-left-mounts-behind)).

**Step 1. Install the host packages** (once):

```
make deps
```

This installs the cross compiler, debootstrap, qemu and the other tools
with `apt` (it asks for your sudo password), then checks the host. If the
check finds a problem, it says what's missing; no output means all good.

**Step 2 (optional). Personalise your image.**

Skip this to get the defaults: user `de10`, password `de10nano` (changed
at first login), hostname `de10-nano`. Otherwise create `local.mk` in the
repository folder:

```
USER_PASSWORD = choose-a-long-password
BOARD_HOSTNAME = mynano
```

To log in over SSH with your key instead of a password, copy your public
key into the image:

```
cp ~/.ssh/id_ed25519.pub bsp/rootfs/overlay/authorized_keys
```

Git ignores both files, but your image contains them: don't share an image
built this way. [All settings](building.md#settings).

**Step 3. U-Boot** (about a minute):

```
make uboot
```

Clones U-Boot, checks it's exactly the pinned commit, applies the fix in
`bsp/uboot/patches/`, and builds the bootloader. Look for:

```
>> u-boot v2026.10 is 5508406582f6f7120dce0c4b3059819a41788db2, as pinned
>> u-boot config matches fragment
```

**Step 4. Kernel** (the longest step, 5 to 20 minutes):

```
make kernel
```

Clones Linux 6.18 (a shallow copy: about 280 MB to download, 1.7 GB on
disk), checks the pinned
commit, applies the overlay patch, and compiles the kernel and modules.
Look for `>> linux v6.18.67 is ..., as pinned` near the start.

**Step 5. Device trees** (seconds):

```
make dtbs
```

Builds the board's device tree and the overlays, including `base.dtbo`
for the FPGA design.

**Step 6. Root filesystem** (5 to 15 minutes, asks for sudo):

```
make rootfs
```

Builds the Debian system: debootstrap and apt install the packages from
`snapshot.debian.org` at the date pinned in `versions.conf`, inside an ARM
chroot run through qemu. It ends with:

```
>> rootfs ready: ... in .../out/build/rootfs
check-lock: 142 packages match bsp/rootfs/packages.lock
```

The second line confirms you got exactly the package versions everyone
else gets.

**Step 7. The SD card image** (about a minute, asks for sudo):

```
make image
```

Puts it all together: bootloader, kernel, root filesystem, your settings.
It ends with:

```
>> Done: .../out/de10-nano.img (292M), .../out/de10-nano.img.xz (36M)
```

## 3. Write the SD card

Find the card reader's device name. Run this, insert the card, and run it
again:

```
lsblk -d -o NAME,SIZE,MODEL,TRAN
```

The new line, with your card's size, is the card: for example `sda`, or
`mmcblk0` for a built-in reader. Then write the image, using that name:

```
bsp/scripts/flash.sh /dev/sda                            # an image you built
bsp/scripts/flash.sh /dev/sda de10-nano-v0.1.0.img.xz    # a downloaded one
```

`/dev/sda` is an example: use your own device name (a placeholder like
`/dev/sdX` fails with "is not a block device"). With no file given,
`flash.sh` writes `out/de10-nano.img`, or the `.img.xz` if there's no
`.img`. It refuses a partition instead of a whole disk, a disk that isn't
removable (eMMC included), the disk holding `/`, a disk with partitions
mounted outside `/media`, `/run/media` or `/mnt`, and an image larger
than the disk. It shows the device's model and size and writes only
after you type `yes`:

```
  Device: /dev/sda
  Model:  Generic MassStorageClass
  Size:   29.1G
  Bus:    usb
...
Type 'yes' to write the image: yes
>> Done. Remove the card and put it in the DE10-Nano.
```

To change only the FPGA design later, there's no need to reflash: see
[fpga.md](fpga.md#load-and-test-on-the-board).

## 4. Connect the board

In this order, with the power unplugged:

1. **microSD card** into the board's microSD slot.
2. **Ethernet cable** from the board's RJ45 jack to your router or switch.
3. **USB cable** from the board's mini-USB UART connector (J4) to your PC.
4. On the PC, open the serial console. Install `picocom` and allow your
   user to use serial ports (log out and back in once after `usermod`):

   ```
   sudo apt install picocom
   sudo usermod -aG dialout $USER
   ```

   Then:

   ```
   picocom -b 115200 /dev/ttyUSB0
   ```

   `/dev/ttyUSB0` is the usual name; `ls /dev/ttyUSB*` lists the
   candidates. To leave picocom later: Ctrl-A, then Ctrl-X.
5. **Power** last: plug in the 5 V adapter. The power LED lights and boot
   messages start in picocom.

## 5. First boot and login

In picocom you'll see, within about 20 seconds:

1. `U-Boot SPL 2026.10`, then `U-Boot 2026.10`
2. `Warning - bad CRC, using default environment`: normal on a new card
3. Kernel messages
4. On the first boot only: the root filesystem grows to fill the card,
   and the board generates its own SSH keys
5. `de10-nano login:`

Log in as `de10` with password `de10nano` (or the password you set in
`local.mk`). With the default password, you must set a new one right
away. It asks for the old password **twice**, at `Password:` and again at
`Current password:`, then the new one twice.

Find the board's network address:

```
ip -4 addr show eth0
```

The address is on the `inet` line, for example `192.168.1.79`.

## 6. Log in over SSH

From your PC, with the address from step 5:

```
ssh de10@192.168.1.79
```

The first time, SSH shows the board's key fingerprint and asks to
continue: type `yes`. Then enter your new password.

To log in with your SSH key instead of a password (if you didn't build it
into the image):

```
ssh-copy-id de10@192.168.1.79
```

You can unplug the USB serial cable now; SSH is all you need from here.

## 7. Check the board

From the repository folder on your PC:

```
bsp/scripts/board-test.sh 192.168.1.79
```

It connects over SSH, changes nothing, and checks the kernel, memory,
services, first-boot setup, clock, network, apt and the installed
packages. A healthy board ends with:

```
14 passed, 0 warnings, 0 failed
```

Packages show a warning after you `apt upgrade` or install anything;
that's expected. Before your first `apt install`, run `sudo apt update`:
the image ships without package lists.

## 8. Optional: load the FPGA design

The image is a complete Linux system without this. `hw/base` is a small
FPGA design that puts the board's 8 LEDs, 4 slide switches and 2 push
buttons under Linux's control.

1. **Install Quartus Prime Lite** with Cyclone V support (free from
   Altera, several GB): see [fpga.md](fpga.md#install-quartus).
2. **Check the MSEL switches.** The FPGA only accepts the bitstream format
   its SW10 switches select. Copy the test tool to the board and ask it:

   ```
   make sw
   scp out/sw/lwpio de10@192.168.1.79:
   ssh -t de10@192.168.1.79 sudo ./lwpio msel
   ```

   `plain (RBF_COMPRESS=0)` is what the build makes by default, and what
   SW10 set to all ON selects. If it says `compressed`, build with
   `make fpga RBF_COMPRESS=1` in the next step instead.
3. **Build the design** (about 5 minutes):

   ```
   make fpga
   ```

   It ends with `>> Done: .../out/fpga/base.rbf`.
4. **Load it** on the board:

   ```
   scp out/fpga/base.rbf de10@192.168.1.79:
   ssh -t de10@192.168.1.79 'sudo install -m 0644 base.rbf /usr/lib/firmware/ && sudo de10-overlay apply base'
   ```

   LED0 starts blinking a heartbeat. The LEDs are in `/sys/class/leds`,
   the buttons are an input device (`sudo evtest`), and the switches are
   GPIO lines (`sudo gpioget SW0 SW1 SW2 SW3`).
5. **Load it at every boot**:

   ```
   ssh -t de10@192.168.1.79 sudo systemctl enable de10-overlay@base
   ```

The board test now also checks the FPGA, its bridges and the LEDs. More
in [fpga.md](fpga.md).

## Troubleshooting

**Nothing appears in picocom.** Check `ls /dev/ttyUSB*` shows a device
while the USB cable is plugged in, and that you logged out and back in
after `usermod -aG dialout`. Press Enter: the login prompt may already
have scrolled past.

**`flash.sh` says "is not a block device".** The card reader isn't
plugged in, or the device name is wrong. Run `lsblk` again.

**"Authentication token manipulation error" at first login.** The
current password was typed wrong. It's asked twice, at `Password:` and at
`Current password:`; type `de10nano` both times.

**No address on `eth0`.** Check the cable and that the network gives out
addresses (DHCP). `networkctl status eth0` shows the link state.

**SSH warns "REMOTE HOST IDENTIFICATION HAS CHANGED".** Expected after
reflashing: each new image generates new keys. Remove the old entry, then
connect again:

```
ssh-keygen -R 192.168.1.79
```

**The board got a different address after reflashing.** Also expected: a
new image has a new machine ID, so the router sees a new device.

**`de10-overlay apply base` fails.** `sudo dmesg | tail` shows why.
Usually `base.rbf` isn't in `/usr/lib/firmware/`, or the bitstream format
doesn't match the MSEL switches (step 8.2).

**The build stops with a message from `check-host`.** It names the
missing tool or setting; `make deps` installs everything it checks for.
