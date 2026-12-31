# Changelog

## Unreleased

The repo is cut back to the Linux platform and the path from a hardware
design to a running board. The oscilloscope (milestones B to F: ADC, DMA
streaming, FFT, HDMI and web page, with their drivers, tools and
testbenches) is a prototype, kept on the `scope` branch and the
`scope-v0.2` tag.

- The ELEC 499 report is in `docs/report/`, as a PDF.
- `make deploy BOARD=<ip>` installs a build on a running board so it
  survives a reboot; `make bdt BOARD=<ip>` builds, deploys and runs the
  board test, with one log ending in `BDT PASS` or `BDT FAIL`.
- `de10-overlay apply` refuses a design while another is applied
  (applying one over another hung the board).
- The `hw/base` bitstream is now committed, so images built by CI carry it
  (`.gitignore` was hiding it).
- Dependabot proposes monthly updates to the pinned GitHub Actions.
- CI also builds the image once a month, and when an overlay or prebuilt
  bitstream under `hw/` changes.
- `make fpga` no longer fails on a design's `prebuilt/` folder.
- The image no longer loads a design at boot; `hw/base` is one
  `systemctl enable --now de10-overlay@base` away.

## v0.2.0 (2026-12-20)

A working scope: the image boots into it. A signal on `ADC_IN0` shows on
an HDMI monitor as a waveform over its spectrum, drawn by the FPGA, and
in a browser on port 8080.

### The scope at boot
- The image loads the `hw/adc` design at start-up (`de10-overlay@adc`),
  and `de10-scope.service` writes the screen's labels and runs the web
  scope.
- The bitstreams are committed as `hw/<design>/prebuilt/<design>.rbf`
  with a checksum and the commit they were built from (`make prebuilt`),
  so the CI-built image has them without Quartus. The image build checks
  them.
- `lwpio`, `seqcheck` and `scope-stream` are in `/usr/local/bin`.
- `board-test.sh` also checks the FFT device, the HDMI monitor (VIC 4),
  the service and the web page.

### ADC (milestone B)
- `hw/adc`: an LTC2308 controller in Verilog with a programmable sample
  rate and an interrupt; the 8 LEDs show the input as a bar.
- `ltc2308_ctrl`: an IIO driver, `in_voltage0_raw` from Linux.

### Streaming (milestone C)
- Every sample into a ring buffer in DDR by the FPGA's own DMA write
  master, up to 373 ksps; none lost in 10-minute runs, checked by
  sequence number. 4 % of the CPU at 100 ksps.
- The driver delivers it through the IIO buffer (`/dev/iio:device1`).
- `scope-stream`: a live waveform in a browser over a WebSocket, 30
  frames a second, with a trigger and a timebase.

### FFT and filter (milestone E)
- A 31-tap FIR low-pass and a 1024-point FFT in the FPGA, beside the
  stream, with a Hann window: 134.5 µs a frame, 2.2× our C FFT on the ARM.
- Spectra to Linux by a second DMA ring, as a second IIO device
  (`ltc2308-fft`, with a `fir` switch); the web page shows them.

### HDMI display (milestone F)
- The ADV7513 set up from Linux (`adv7513-scope` driver), with a fix to
  mainline `i2c-altera` (repeated START between messages).
- 1280×720 at 60 Hz: the waveform over a grid in the top half, the
  spectrum in dB in the bottom half, and a text layer Linux writes
  (`lwpio text`), all drawn by the FPGA with no Linux in the path.

### Verification
- `make sim`: 46 Icarus Verilog testbenches, each block against a
  reference model; `make hdl-lint` with Verilator. Every block's tests
  were checked with deliberate mutations of its RTL.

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
