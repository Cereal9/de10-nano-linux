# Flashing and first boot

## Write the card

Put the microSD card in a reader and find its device:

```
lsblk -o NAME,SIZE,TRAN,RM,MODEL
```

Run it before and after inserting the card: the new entry, with the card's
size, is the one to use (for example `sda`, or `mmcblk0` for a built-in
reader). Then, using that name:

```
bsp/scripts/flash.sh /dev/sda
```

`/dev/sda` is only an example. Typing a placeholder like `/dev/sdX`
literally fails with "is not a block device".

The script writes `out/de10-nano.img`, or `out/de10-nano.img.xz` if the
`.img` isn't there. Give a second argument to write a different file.

Before writing, it refuses if:

- the device isn't a whole disk (it rejects a partition like `/dev/sdX1`)
- the disk isn't removable (`/sys/block/*/removable`). SD cards in a built-in
  `mmcblk` slot are accepted by card type `SD`. eMMC is refused.
- the disk holds `/`
- a partition is mounted anywhere other than `/media`, `/run/media` or
  `/mnt`. Partitions mounted under those are unmounted after you confirm.
- the image is larger than the disk

It then shows the model, size, bus, and current partitions, and writes only
after you type `yes`. It calls `sudo` for `umount` and `dd`.

## Board setup

- Boot select: the DE10-Nano boots from the microSD slot by default.
- MSEL switches (SW10): they set how the HPS programs the FPGA. Leave them
  as they are, but if you provide an `.rbf`, its compression setting must
  match them. See [boot-flow.md](boot-flow.md#3-u-boot).
- UART: the mini-USB connector J4 (FT232R). Open it at 115200 8N1, e.g.
  `picocom -b 115200 /dev/ttyUSB0`.
- Ethernet: connect to a network with a DHCP server.

## First boot

Expected on the UART:

1. `U-Boot SPL 2026.10 ...`, then `U-Boot 2026.10 ...`
2. `*** Warning - bad CRC, using default environment`. This is normal on a
   fresh card.
3. If `soc_system.rbf` is present: `Programming FPGA from soc_system.rbf`
4. `Retrieving file: /zImage` and the dtb, then kernel messages
5. `Growing /dev/mmcblk0p2 ...` from `de10-growroot`
6. `de10-nano login:`

Log in as `de10` (or your `USER_NAME`). With the default password you're
asked to set a new one right away. It asks for the password twice before
the new one: at `Password:` and again at `Current password:`, type
`de10nano` both times. A wrong current password gives "Authentication
token manipulation error" and drops you back to the login prompt.

On the first boot only, `systemctl status ssh` may print a warning that
the unit "changed on disk". It's harmless and gone after the next boot.

## What to check

```
ip a
networkctl status eth0
ls /sys/class/fpga_manager /sys/class/fpga_bridge
cat /sys/class/fpga_manager/fpga0/state
grep . /sys/class/fpga_bridge/*/name /sys/class/fpga_bridge/*/state
df -h /
lsblk
systemctl --failed
ls /sys/kernel/config/device-tree/overlays
```

Expect:

- `eth0` with an address
- `fpga0` present
- three bridges, one named `lwhps2fpga`
- `/` about the size of the card
- no failed units

Then SSH from another machine: `ssh de10@<address>`.

## Changing the FPGA image without reflashing

The boot partition is mounted at `/boot`:

```
sudo cp my_design.rbf /boot/soc_system.rbf && sudo reboot
```

To boot with no FPGA image, remove `/boot/soc_system.rbf`.
