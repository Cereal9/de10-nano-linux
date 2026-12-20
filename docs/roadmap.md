# Roadmap

**The product:** a small standalone oscilloscope and spectrum analyser
built on the DE10-Nano. Plug a signal into the ADC header and a monitor
into the HDMI port: the board draws the live waveform and its spectrum on
the screen, with nothing else attached. Open a web page on a laptop for
the same view plus controls. The board's buttons and switches set the
timebase and trigger.

It combines three systems that each use hardware already on the board,
so there's nothing to buy beyond a pot and jumper wires:

| Part | Role in the product | Milestones |
|---|---|---|
| Live data acquisition | the signal path: ADC, FPGA, DMA, driver, web view. Uses every layer, from Verilog to the browser, so it comes first and the others reuse it | B, C |
| Accelerator | an FFT and filter in the FPGA that turn samples into a spectrum, with one headline number against the ARM cores | E |
| HDMI display | the FPGA draws the scope screen directly (ADV7513 transmitter), so it works without a laptop | F |

**Finished means** (targets, to be confirmed in each milestone's plan):

- `ADC_IN0` sampled continuously at **≥ 100 ksps** for 10 minutes with
  **zero dropped samples**
- a stable, triggered waveform and a spectrum on an HDMI monitor at
  60 fps, and the same in a browser at **≥ 20 fps**
- the FPGA FFT measured against the same FFT on the ARM cores (speed
  and CPU load), with the number in the README
- a stranger can build it, wire it and run it from the docs alone

Each milestone ends with something you can run and a number or a check
that says it worked. Each step is small enough to walk through and
understand before the next one starts. Every milestone from C on starts
with a plan document, with facts checked against datasheets, the TRM
and the kernel source, before any code.

| | Milestone | Goal in one line | Status |
|---|---|---|---|
| A | Platform | Reproducible Linux image and an FPGA base design loaded from Linux | Done, v0.1.0 |
| B | Custom peripheral | Read the pot from Linux through your own Verilog block and kernel driver | Done 2026-12-14 (not yet released: that's D) |
| C | Streaming | Continuous samples into memory by DMA, shown as a live web plot | Done 2026-12-20: every sample to memory by DMA with none lost, a live plot in the browser at 30 frames/s; the knob-to-screen video dropped ([milestone-c.md](milestone-c.md)) |
| E | Accelerator | FFT and filter in the FPGA on the live stream; spectrum view; benchmark against the ARM | Done 2026-12-20: the FFT runs in the FPGA at 134.5 µs a frame (2.2× our C FFT on the ARM), its spectra reach Linux by DMA and the web page, nothing lost; a screen's worth costs about 1 % of the CPU against 15 % on the ARM ([milestone-e.md](milestone-e.md)) |
| F | HDMI display | The FPGA draws the waveform and spectrum on a monitor | Done 2026-12-20: the live waveform and its spectrum with text on a monitor at 1280×720, drawn by the FPGA alone ([milestone-f.md](milestone-f.md)) |
| D | Release v0.2.0 | The scope so far as a documented release: web plot, FPGA spectrum and HDMI screen | In progress: slim release, the image boots into the scope ([milestone-d.md](milestone-d.md)) |
| G | Product v1.0 | Everything together: trigger, controls, analog front end, polish, release | Not started |
| H | Camera (after v1.0) | A second front end: camera frames through the same DMA, driver and HDMI path | Later |

Each milestone's signal chain: pink blocks are new in that milestone,
white blocks are reused from earlier ones, blue blocks are board hardware.

![Milestone progression: one row per milestone A to H with its status, showing the blocks of its signal chain, new ones in pink and reused ones in white, from the platform's PIOs through the ADC controller and IIO driver, DMA streaming and web plot, FFT, HDMI output, to the camera front end](progression.svg)

## The flow: scope first, camera later

The scope and a camera are the same system with a different front end.
Everything after the capture block is built once, for the scope, and
reused:

```
  SCOPE (B–G)                          CAMERA (H, later)
  signal ─► ADC chip                   image sensor
              │                             │
              ▼                             ▼
  FPGA: ADC controller (B)             FPGA: pixel capture (H)   ◄── only new block
              │                             │
              └──────────────┬──────────────┘
                             ▼
              FPGA → memory by DMA (C)                ◄── reused
                             ▼
              Linux driver: registers, interrupt,     ◄── reused pattern
              buffers (B, C)
                             ▼
              HDMI screen (F) and web page (C)        ◄── reused
```

**Why the scope goes first.** Its parts are cheap and easy to get (a
potentiometer and jumper wires), and its data rate is low, so each layer
can be debugged on its own. At 100 ksps × 2 bytes the scope moves about
200 KB/s. A camera at 640×480, 2 bytes per pixel and 30 frames a second
moves about 18 MB/s, around 90 times more. That rate is much easier to
reach once the DMA path and the display already work.

**Why the camera takes longer.** On top of the faster data path, it
needs a sensor configured over I2C, a pixel-capture block with its own
clock, whole frames in memory, and a Linux video driver (V4L2, the
kernel's camera interface) where the scope uses IIO.

## A. Platform (done)

Mainline U-Boot, LTS kernel, Debian 13, CI-built signed releases;
`hw/base` with LEDs, switches and buttons bound to mainline drivers.
Steps, decisions and results: [milestone-a.md](milestone-a.md).

## B. Custom peripheral and driver (done)

The LTC2308 ADC controller in Verilog, a register block with an
interrupt, and an IIO driver: `in_voltage0_raw` follows the pot from 0 to
4095 mV, and one read takes 136 µs, about 2% of what the ADC can
produce. Steps, facts and results: [milestone-b.md](milestone-b.md).

## C. Streaming and live plot

**Goal:** every sample from `ADC_IN0` reaches Linux at **≥ 100 ksps with
none dropped**, the FPGA writes them into memory itself (DMA), and a
browser shows them as a live plot. Design choices and details:
[milestone-c.md](milestone-c.md) (draft).

| Step | What | Done when |
|---|---|---|
| C0 | Plan | `milestone-c.md` reviewed, open facts checked against the Cyclone V TRM |
| C1 | FIFO and buffered IIO, no DMA | 10 minutes at 10 ksps through `/dev/iio:deviceN` with no gap in the sequence numbers |
| C2 | FIFO path at its limit | Highest gap-free rate and CPU load written down: the number DMA must beat |
| C3 | DMA write master in the FPGA | Counting test pattern written into a ring buffer in memory, every word checked on the board |
| C4 | DMA driver | 10 minutes at ≥ 100 ksps with no gaps |
| C5 | Streamer on the board | Browser receives min/max frames at ≥ 20 fps |
| C6 | Web page | The pot moves a live trace |
| C7 | Measure | Sample rate, CPU load (C2 against C4), knob-to-screen delay written down |

## E. Accelerator: FFT and filter

**Goal:** the FPGA turns the sample stream into a spectrum, and you can
show by how much it beats the ARM cores doing the same work.

| Step | What | Done when |
|---|---|---|
| E0 | Plan | `milestone-e.md`: FFT size (1024 points suggested), fixed-point format, own FFT or Intel's FFT IP (licence in Quartus Lite to check), where it sits in the data path |
| E1 | Software reference | The same FFT on the ARM (C, with NEON if the compiler uses it) on recorded samples; its time per frame and CPU load measured. This is the number to beat and the golden output for simulation |
| E2 | FIR filter block | A small low-pass filter on the stream, as a warm-up in fixed-point maths; simulated against the software output |
| E3 | FFT block | Simulated against E1's output within a stated error; timing met |
| E4 | In the data path | Spectrum frames go to memory by C's DMA path next to the raw samples; the web page gets a spectrum view |
| E5 | Benchmark | FPGA against ARM: frames per second, latency, CPU load, written into the README as one headline number |

## F. HDMI display

**Goal:** a monitor plugged into the board shows the scope screen: grid,
waveform, spectrum and text, drawn by the FPGA.

Checked so far (Terasic `HDMI_TX` demo, system CD): the ADV7513's I2C
lines go to FPGA pins (`HDMI_I2C_SCL` `PIN_U10`, `HDMI_I2C_SDA`
`PIN_AA4`), not to the HPS, so the chip is configured from the fabric
(the demo does it in Verilog) or through an I2C controller in the FPGA
that Linux drives. The demo's video modes include 640×480 at 25 MHz and
1920×1080 at 148.5 MHz.

**Approach (recommended):** the FPGA draws the screen itself from small
on-chip buffers, like a hardware sprite engine, instead of going through
Linux's graphics stack (DRM). It is simpler, it keeps the display
running even if Linux is busy, and it is the more visual FPGA work. DRM
stays an option for later: the pinned kernel already has an ADV7513
driver (`drivers/gpu/drm/bridge/adv7511/`, compatible `adi,adv7513`).

| Step | What | Done when |
|---|---|---|
| F0 | Plan | `milestone-f.md`: video mode (start at 640×480, move up later), pixel clock PLL, ADV7513 init sequence from its programming guide, how Linux feeds the display |
| F1 | Video timing and test pattern | Colour bars on a real monitor |
| F2 | ADV7513 setup | Configured from a register sequence you can read and change; monitor reports the right mode |
| F3 | Grid and waveform | Graticule plus a live trace from a line buffer the FPGA fills from the stream |
| F4 | Spectrum view | E's spectrum drawn as bars or a line under the waveform |
| F5 | Text layer | A character layer (font ROM plus a text buffer Linux writes through registers) for timebase, trigger level, frequency readout |
| F6 | Higher resolution | 1280×720 or 1920×1080, timing met |

## D. Release v0.2.0 (after E and F)

Moved after E and F on 2026-12-19: v0.2.0 ships the scope with its
spectrum and its HDMI screen, a release that already looks like the
product, rather than a checkpoint of the web plot alone. G then adds
the controls, the analog front end and the polish for v1.0. The letter
stays D so links to it keep working.

**Goal:** someone else can build the image, load the design, wire a pot
and a monitor, and see the waveform and spectrum on the screen and in a
browser, from the docs alone.

| Step | What | Done when |
|---|---|---|
| D1 | Image includes the scope | The release image ships the bitstream, overlay, drivers and web app; `board-test.sh` covers them, the stream included |
| D2 | Docs | `getting-started.md` ends at the live scope; `fpga.md` and `background.md` cover the ADC, IIO, DMA, the FFT and HDMI |
| D3 | Results | A results section with the C7 and E numbers, a screenshot, a photo of the monitor and a short video |
| D4 | Tag | `make release` from a clean tree, CHANGELOG entry, v0.2.0 tagged |

## G. Product v1.0

**Goal:** one design and one image that does all of the above, looks
good, and is safe to plug real signals into.

| Step | What | Done when |
|---|---|---|
| G1 | Trigger | A rising or falling edge trigger at a set level, in the FPGA, so the waveform stands still on both screens |
| G2 | Controls | Buttons and switches set timebase, trigger and view; the web page can set them too; both screens show the same state |
| G3 | Analog front end | A small input board: offset to mid-scale (2.048 V) and clamping, so AC signals like audio or a function generator can be measured without going outside 0 to 4.096 V. Schematic and test in the docs |
| G4 | Look and feel | One colour scheme and layout shared by the HDMI screen and the web page; screenshots reviewed on a real monitor |
| G5 | Boot to scope | The board boots straight into the scope: design loaded, driver and web server started, screen live, with a boot-time number written down |
| G6 | Release v1.0 | Image, docs, results (sample rate, FFT benchmark, latency), photos and a demo video; tagged with `make release` |

## H. Camera (after v1.0)

**Goal:** live camera video on the HDMI monitor and in Linux, through
the same DMA, driver and display path the scope built. Not planned in
detail yet: the sensor, pins and rates below are to be checked against
datasheets in H0, like every other milestone.

| Step | What | Done when |
|---|---|---|
| H0 | Plan | `milestone-h.md`: pick the sensor (a cheap OV7670 or OV5640 module on jumper wires, or Terasic's D8M-GPIO, about $175, which plugs into the 2×20 GPIO header), check its pins and I/O voltage against the header, work out the data rate |
| H1 | Sensor setup | The sensor is configured over I2C and outputs its built-in test pattern |
| H2 | Pixel capture | A capture block turns the sensor's pixel bus into lines; `make sim` passes against a sensor model |
| H3 | Frames to memory | Whole frames land in memory by DMA at the full frame rate, no dropped frames |
| H4 | Live view | The camera image on the HDMI monitor, through F's display path |
| H5 | Linux video driver | A V4L2 driver, so standard tools can grab frames (for example `ffmpeg` saving a picture) |
| H6 | Image processing | One filter in the FPGA on the live video (for example edge detection), benchmarked against the ARM cores like E |

Also on the list, not blocking: send the U-Boot fix upstream.

## Reference documents

Vendor PDFs go in `ref/`, which git ignores: they're copyrighted and
aren't redistributed with this repo. `ref/` can be a real folder or a
link to one outside the repo (`ln -s ~/Documents/hardware/de10-nano ref`),
which keeps the files safe from `git clean -fdx` and a fresh clone.

| Document | Needed for | Where |
|---|---|---|
| DE10-Nano System CD v1.1.0 for hardware revision E (Terasic) | All | [Terasic DE10-Nano downloads](https://download.terasic.com/downloads/cd-rom/de10-nano/); other board revisions have their own zip |
| LTC2308 datasheet, rev C (Analog Devices) | B, C: ADC timing and serial protocol | [Product page](https://www.analog.com/en/products/ltc2308.html). The System CD has the older rev B |
| Cyclone V HPS Technical Reference Manual (Intel, ID 683126) | C, E, F: HPS–FPGA bridges, interrupts, SDRAM ports | [Online](https://www.intel.com/content/www/us/en/docs/programmable/683126/current/introduction.html) |
| Avalon Interface Specifications (Intel, ID 683091) | B onward: the bus the FPGA blocks sit on | [Online](https://www.intel.com/content/www/us/en/docs/programmable/683091/current/introduction-to-the-interface-specifications.html) |
| DE10-Nano schematic (Terasic) | Exact wiring, if the manual isn't enough | Terasic's DE10-Nano product page |

On the System CD, extracted under `ref/systemcd/extracted/`:

- `Manual/DE10-Nano_User_manual.pdf`: pin assignments (ADC: section
  3.6.4, HDMI: 3.6.5)
- `Demonstrations/FPGA/ADC/`: Terasic's ADC design, used to cross-check
  the chip model in B
- `Demonstrations/SoC_FPGA/DE10_NANO_SoC_GHRD/`: the reference design
  U-Boot's handoff files match
- `Demonstrations/FPGA/HDMI_TX/` and `Datasheet/HDMI/`: HDMI output
  design and the ADV7513 documents (F)
- `Datasheet/FPGA/`: Cyclone V handbook and pin-out

Checked against `DE10-Nano_v.1.1.0_HWrevE_SystemCD.zip`, 258,322,769
bytes, SHA-256
`1b149ad81c11ee24730da294557029e59a531ba751b349c1e6103ccc1bda6ca0`.

Kernel documentation for the pinned kernel is in `src/linux/` after
`make fetch`: IIO in `Documentation/driver-api/iio/`, DMA in
`Documentation/core-api/dma-api.rst`, DRM in
`Documentation/gpu/drm-kms.rst`.
