# Background

The ideas behind this project, in plain terms. You don't need all of it to
follow the [getting-started guide](getting-started.md); it explains what
you're looking at, and each part says which step of the guide it helps
with.

Prerequisites (knowledge, tools and hardware) are in
[getting-started.md](getting-started.md#1-prerequisites).

## The board

**The DE10-Nano** is a development board by Terasic built around an
Altera **Cyclone V SoC** (sold under the Intel name for some years). "SoC" (system on a
chip) here means one chip holding two very different things:

- **The HPS** (hard processor system): two ARM Cortex-A9 cores, with
  memory controllers, Ethernet, USB, an SD card controller and so on.
  This is an ordinary computer that runs Linux.
- **The FPGA** (field-programmable gate array): a large block of
  configurable logic. Load a *bitstream* into it and it becomes whatever
  digital circuit you designed, such as a peripheral, a signal processor
  or glue logic. It's empty at power-on.

The two are connected inside the chip by **bridges**: buses that let the
processor read and write the FPGA's registers as if they were memory, and
let the FPGA reach the processor's memory. The board's 8 LEDs, 4 slide
switches and 2 buttons are wired to the FPGA, not the processor, which is
why using them needs an FPGA design (guide step 8).

The board has 1 GB of DDR3 memory for the HPS, a microSD slot it boots
from, Gigabit Ethernet, and a USB-to-serial chip for the console.

## How the board boots

*Helps with guide step 5: what scrolls past in the serial console.*

A PC's firmware finds and starts the operating system. On this board,
boot happens in stages, each loading the next:

1. **Boot ROM**: code fixed in the chip. It finds the microSD card and
   loads the first stage from a special partition (type `0xA2`).
2. **SPL** (secondary program loader): a small U-Boot that fits in the
   chip's on-chip RAM. It sets up clocks, pins and the DDR3 memory, then
   loads the full U-Boot into DDR3.
3. **U-Boot**: the bootloader. It can program the FPGA, then reads the
   kernel and device tree from the FAT partition and starts the kernel.
4. **The Linux kernel**: drivers, memory management, the core OS.
5. **systemd**: the first program the kernel starts. It mounts file
   systems, starts services (network, SSH, the serial login) and brings
   up the login prompt.

[boot-flow.md](boot-flow.md) has every detail.

## The SD card image

*Helps with guide steps 2 and 3.*

The image is an exact copy of a whole SD card, partitions included.
Writing it to a card with `dd` (what `flash.sh` does) replaces everything
on the card. It has three partitions:

| Partition | Holds |
|---|---|
| `0xA2` (3 MB, no file system) | SPL and U-Boot, read by the boot ROM |
| FAT (64 MB) | kernel, device tree, boot configuration, optional FPGA bitstream; mounted at `/boot` |
| ext4 (rest of the card) | the root file system: Debian |

The image is small (about 300 MB) so it writes quickly. On first boot, the
root partition is grown to fill the card.

**Device names.** Linux names disks `/dev/sda`, `/dev/sdb` (USB and SATA)
or `/dev/mmcblk0` (built-in SD readers). Writing to the wrong one erases
it, which is why `flash.sh` checks the device and asks you to confirm.

## Building it

*Helps with guide step 2b.*

- **Cross-compiling.** Your PC is x86_64; the board is 32-bit ARM
  (`armhf`). A cross compiler (`arm-linux-gnueabihf-gcc`) runs on the PC
  and produces ARM programs. U-Boot and the kernel are built this way.
- **Kernel configuration.** The kernel has thousands of options. A
  *defconfig* is a starting set for a family of boards; this project adds
  a small *fragment* (`bsp/kernel/de10-nano.config`) on top. Same idea for
  U-Boot.
- **Device tree.** ARM boards can't discover most of their hardware the
  way a PC does. A device tree is a data file describing it: which
  peripherals exist, at which addresses, on which interrupts. The kernel
  reads it at boot to know which drivers to start. Source is `.dts`,
  compiled to `.dtb`.
- **The root file system** is the whole Debian system: programs,
  libraries, configuration. `debootstrap` downloads and unpacks a minimal
  Debian into a folder. Then `apt` installs more packages inside it, run
  in a **chroot** (a program sees that folder as `/`). Those packages are
  ARM programs, so **qemu** runs them on the x86 PC by emulating an ARM
  CPU, transparently, through the kernel's **binfmt** feature.
- **make** runs the build. Each target (`uboot`, `kernel`, `rootfs`,
  `image` ...) knows its inputs and only rebuilds when they change.

[building.md](building.md) explains each piece.

## Talking to the board

*Helps with guide steps 4 to 6.*

- **Serial console (UART).** A plain text connection over the USB cable,
  at 115200 bits per second. It works before the network does: you see
  every boot message, and you can log in even if networking is broken.
  `picocom` is a small program that shows it in your terminal.
- **DHCP and IP addresses.** When the board connects to your network, it
  asks the router for an address (DHCP), for example `192.168.1.79`. You
  use that address to reach it. A newly flashed image looks like a new
  device to the router, so it may get a different address.
- **SSH.** Logs in to the board over the network, encrypted. It has two
  kinds of keys:
  - **Host keys** identify the *board*. Your PC remembers them, and warns
    if they change, which they do every time you reflash (each image
    makes new ones on first boot).
  - **Your key pair** identifies *you*. `ssh-copy-id` puts your public key
    on the board so you log in without a password. Only the public half
    ever leaves your PC.

## The FPGA side

*Helps with guide step 8, and [fpga.md](fpga.md).*

- **Quartus Prime Lite** is Altera's free tool that turns a hardware
  design into a bitstream. **Platform Designer**, part of Quartus,
  connects ready-made blocks (the HPS, PIOs) with buses; here it runs
  from a script (`hw/base/soc_system.tcl`) rather than the GUI.
- **Verilog** is a hardware description language. The design's top level
  (`hw/base/de10_nano_base.v`) wires the Platform Designer system to the
  board's pins.
- **Constraints**: the `.qsf` file assigns signals to physical pins; the
  `.sdc` file tells the tools the clock speed, so they can check the
  design is fast enough ("timing").
- **Bitstream** (`.rbf`): the file that configures the FPGA. The
  **MSEL** switches on the board (SW10) select which bitstream format the
  FPGA accepts: plain or compressed. They have to agree with how the
  bitstream was built.
- **PIO** (parallel I/O): a simple FPGA block with a register; writing it
  drives pins (the LEDs), reading it samples pins (switches, buttons).
- **Loading from Linux.** The kernel's **FPGA manager** programs the FPGA;
  **FPGA bridges** connect or disconnect it from the processor while that
  happens. A **device tree overlay** is a small add-on to the device tree,
  applied while Linux runs: this project's overlay names the bitstream to
  load and describes the new hardware, so the kernel programs the FPGA and
  then starts the right drivers (LEDs, buttons, GPIO).
- **`/dev/mem`** lets a root program read and write physical addresses
  directly. A test tool can use it to poke the FPGA's registers without
  any driver: useful for testing hardware, but not how real software should
  work, which is why the overlay and drivers exist.

## Reproducibility and checking

*Helps with guide step 2a, and [building.md](building.md#reproducibility).*

- **Pinning.** Every input has a fixed version: a git *tag* plus the
  exact *commit* it must point to (a tag can be moved; a commit id
  can't), and a date for Debian packages, served from
  **snapshot.debian.org**, which keeps every past state of Debian.
- **Lockfile.** `bsp/rootfs/packages.lock` lists every package version
  in the image. If a build installs anything different, the build says
  so.
- **Checksums** (SHA-256). A short fingerprint of a file. If the
  fingerprint of your download matches the published one, the file is
  exactly the one published, with no corruption in transit.
- **Build provenance attestation.** A signed record, made by GitHub's CI
  while building, of which repository, commit and workflow produced a
  file. `gh attestation verify` checks the signature, which proves the
  release image came from this repository's CI rather than from someone's
  computer.

## Further reading

- [Linux and the Devicetree](https://docs.kernel.org/devicetree/usage-model.html),
  kernel documentation
- [FPGA subsystem](https://docs.kernel.org/driver-api/fpga/index.html),
  kernel documentation: FPGA manager, bridges, regions
- [U-Boot documentation](https://docs.u-boot.org/en/latest/)
- Terasic's DE10-Nano User Manual (on Terasic's DE10-Nano product page):
  board layout, connectors, switches and pin tables
