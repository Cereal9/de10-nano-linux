# de10-nano-linux

[![build](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml/badge.svg)](https://github.com/Cereal9/de10-nano-linux/actions/workflows/build.yml)
[![license: GPL-2.0](https://img.shields.io/badge/license-GPL--2.0-blue)](LICENSE)

**A small oscilloscope and spectrum analyser, built one layer at a time
on the Terasic DE10-Nano** (Intel/Altera Cyclone V SoC: dual Cortex-A9
plus FPGA). The goal: plug a signal into the ADC header, and the FPGA
samples it, streams it into memory, computes its spectrum and draws both
on an HDMI monitor, while Linux serves the same view to a browser. Every
layer is
written here, from the Verilog that drives the ADC chip to the kernel
driver and the web page, and each one is tested on the board before the
next starts.

```
signal ─► ADC chip ─► FPGA: ADC controller ─► DMA to memory ─► Linux driver ─► web plot
                                  │
                                  └─► FPGA: FFT ─► FPGA: HDMI screen
```

![The live scope in a browser, served by the board: 5 seconds of the potentiometer on ADC_IN0 at 100 ksps, turned from 1.6 V down to near 0 V, with the sample rate, 30 frames/s, 0 lost samples and the CPU load shown underneath](docs/scope.jpg)

*The web scope today (milestone C): the board streams the pot at
100 ksps by DMA and serves this page itself. 500 ms/div, 0 samples lost.*

## Contents

Read it in order: each milestone is one document, from its goal and the
facts it relies on to the board tests and the numbers.

### Getting started

- [Getting started](docs/getting-started.md): new board to the live
  scope on a monitor and in a browser, step by step
- [Background](docs/background.md): SoCs, boot stages, device trees,
  FPGA terms, in plain words

### Milestone A: the platform (done, v0.1.0)

- [Milestone A](docs/milestone-a.md): what was built, decisions, results
- [Boot flow](docs/boot-flow.md): boot ROM to login, SD card layout
- [Building](docs/building.md): targets, settings, reproducibility,
  releases, self-test
- [FPGA](docs/fpga.md): Quartus, simulation, `hw/base` and `hw/adc`,
  loading designs from Linux

### Milestone B: your own peripheral, the LTC2308 ADC (done)

- [Milestone B](docs/milestone-b.md): ADC controller in Verilog, register
  block and interrupt, IIO driver; wiring the pot, board tests, results
- [LTC2308 blocks](hw/ip/ltc2308/README.md): the Verilog blocks, their
  testbenches and figures

### Milestone C: streaming by DMA and a live web plot (done)

- [Milestone C](docs/milestone-c.md): a FIFO, then a DMA write master
  that puts every sample into a ring buffer in DDR, the DMA driver, the
  streamer and the web page; board tests and results

Numbers so far, on the board, ADC_IN0 at 100 ksps
([C4](docs/milestone-c.md#c4-results), [C7](docs/milestone-c.md#c7-results)):

| | |
|---|---|
| Samples lost | 0 of 60 000 270 in 10 minutes by DMA, checked by sequence number |
| CPU, FIFO path / DMA | 4.4% / 4.0% at 100 ksps; 17.1% / 14.9% at 373 ksps (whole board) |
| Browser | 30 frames/s, 0 lost; `scope-stream` 6–8% of one core at any timebase |

### Milestone F: HDMI display (done)

- [Milestone F](docs/milestone-f.md): the FPGA draws the scope screen on
  an HDMI monitor: video timing, the ADV7513 set up by Linux (with a fix
  to mainline `i2c-altera`), the live waveform over a grid, and a text
  layer Linux writes, and the spectrum under the waveform, all at
  1280×720; board tests and results for F1–F6
- [Video blocks](hw/ip/video/README.md): timing generator, test bars,
  the scope's capture, frame buffer and renderer, the text layer, and
  the spectrum's levels and renderer, with their testbenches

### Milestone E: FFT and filter (done)

- [Milestone E](docs/milestone-e.md): the FPGA turns the sample stream
  into a spectrum; plan and decisions, the C reference model and its
  board benchmark (E1), the FIR low-pass block (E2), the FFT in the
  FPGA, checked on the board (E3), its spectra to Linux by DMA and on
  the web page (E4), the benchmark against the ARM (E5). Headline: the
  FPGA computes every 1024-point spectrum of the 373 kHz stream in
  134.5 µs, 2.2× faster than our C FFT on the ARM (not compared with
  tuned libraries such as FFTW), and a screen's worth of spectra costs
  Linux about 1 % of the CPU against about 15 % to compute them
- [FFT and filter blocks](hw/ip/fft/README.md): the blocks and their
  testbenches, checked bit for bit against `sw/fftref`

### Milestone D: release v0.2.0

- [Milestone D](docs/milestone-d.md): the image boots straight into the
  scope: the `hw/adc` design and its bitstream, the drivers, the tools
  and a service for the labels and the web scope; the board test covers
  them. [Changelog](CHANGELOG.md#v020-2026-12-20)

### Appendix

- [Roadmap](docs/roadmap.md): milestones A–H toward the scope, with a
  "done when" for each step, and the reference documents
- [Debugging notes](docs/debugging-notes.md): problems hit along the way
  and how each was found and fixed
- [Changelog](CHANGELOG.md)

## The platform underneath

Everything runs on a Linux platform built entirely from mainline
sources: U-Boot, an LTS kernel and Debian 13. One `make` builds a
bootable SD card image; another builds an FPGA design that Linux loads
at runtime. Every input is pinned, every build is checked, and
everything here has been run on the board.

![Block diagram: the dev host builds the SD image and the FPGA design and reaches the board over UART, Ethernet and microSD; on the Cyclone V, the HPS runs U-Boot, Linux and Debian and connects through three bridges to the FPGA fabric, where hw/base puts the LEDs, switches and buttons on the lightweight bridge](docs/architecture.svg)

### Highlights

- **Mainline, not a vendor fork.** Upstream U-Boot and Linux 6.18 LTS.
  Getting there meant finding and fixing an upstream U-Boot bug that made
  SPL load itself instead of U-Boot
  ([debugging notes](docs/debugging-notes.md#1-spl-loads-itself-instead-of-u-boot)).
- **Reproducible.** Sources pinned by tag *and* commit; Debian packages
  from a fixed snapshot date, with every version in a lockfile that CI
  enforces.
- **Verifiable.** CI builds the image from scratch on every push.
  Releases are built by CI and carry signed build provenance.
- **FPGA the Linux way.** `make fpga` runs Quartus from scripts. A device
  tree overlay programs the FPGA from Linux and turns its LEDs, buttons
  and switches into normal Linux devices with mainline drivers.
- **Tested on hardware**, with a [self-test](#tested-on-hardware) that
  proves it.

## Quick start

[getting-started.md](docs/getting-started.md) goes from a new board to the
live scope, step by step: hardware, downloading or building the image,
flashing, first boot, wiring a pot and plugging in a monitor. The short version, on an x86_64 Debian or Ubuntu
host:

```
make deps && make image                 # or download a release image
bsp/scripts/flash.sh /dev/sdX           # your card reader's device
```

Log in on the UART (115200 8N1, mini-USB J4) or over SSH as `de10`,
password `de10nano`, changed at first login. The scope is on the HDMI
monitor and at `http://<board>:8080/`. FPGA designs:
[fpga.md](docs/fpga.md). The ADC and pot: [milestone B](docs/milestone-b.md#on-the-board-wiring-and-tests).

## What's inside

| Component | Version |
|---|---|
| U-Boot | v2026.10 + 1 fix |
| Kernel | v6.18.67 (mainline stable, LTS) + configfs overlay patch |
| Rootfs | Debian 13 trixie armhf: systemd, networkd, OpenSSH |
| Toolchain | Ubuntu 26.04 `gcc-arm-linux-gnueabihf` 15.2 |
| FPGA | Quartus Prime Lite 25.1std; `hw/base` and `hw/adc` designs |

Exact pins, including commits and the Debian snapshot date, are in
[versions.conf](versions.conf). See
[Reproducibility](docs/building.md#reproducibility).

## Tested on hardware

Everything here has been run on a rev E board.
`bsp/scripts/board-test.sh <board-ip>` checks a running board over SSH,
read-only: kernel, memory, services, packages against the lockfile, the
FPGA and, with `hw/adc` applied, the ADC, the FFT, the HDMI monitor and
the web scope ([building.md](docs/building.md#board-self-test)).

## Layout

```
Makefile          build entry point; targets are listed at the top
versions.conf     pinned versions
bsp/uboot/        U-Boot config fragment, patches
bsp/kernel/       kernel config fragment, patches
bsp/dts/          board device tree, generic overlays
bsp/rootfs/       package list and lockfile, setup script, files copied
                  into the image
bsp/scripts/      build, release, flash and board-test scripts
hw/base/          FPGA base design (LEDs, switches, buttons) and its overlay
hw/adc/           FPGA design: ADC controller, DMA stream, FFT, HDMI scope
                  screen, and its overlay
hw/*/prebuilt/    each design's bitstream, built and checked here (CI has
                  no Quartus)
hw/ip/            Verilog blocks shared by the designs, with testbenches
hw/sim/           simulation helpers
drivers/          out-of-tree kernel drivers (ltc2308, adv7513)
sw/lwpio/         register-level test tool for hw/base and hw/adc
sw/seqcheck/      streams the ADC and proves no sample was lost
sw/scope-stream/  live scope: serves the web page and the WebSocket
.github/          CI build and release workflows
docs/
```

## Licence

GPL-2.0-only, like the Linux kernel. Every source file carries an
`SPDX-License-Identifier` line. Sources fetched into `src/` keep their own
licences. Quartus Prime Lite is Altera's software and isn't part of this
repo.
