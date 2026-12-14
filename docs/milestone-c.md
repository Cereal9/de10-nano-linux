# Milestone C plan: streaming by DMA and a live web plot

**Status: draft.** Facts marked "to check" are still open, and no code is
written until they are checked and the decisions below are agreed.

Goal: every sample from `ADC_IN0` reaches Linux at **≥ 100 ksps with
none dropped**, the FPGA writes the samples into memory itself (DMA),
and a browser on the network shows them as a live plot at ≥ 20 fps.

Builds on [milestone-b.md](milestone-b.md). Part of the scope product in
[roadmap.md](roadmap.md).

## Why: what B left

In B, Linux asks for each sample: one read is 136 µs, about 7 350 reads a
second, 2% of the 373 ksps the controller can already produce. Every
sample costs an interrupt, several bus cycles across the bridge and a
trip through sysfs. To stream, the FPGA has to keep every sample and
hand them over in blocks: first through a FIFO the CPU drains (C1), then
by writing them into memory itself (C3, C4).

```
B (now)     ADC ─► ctrl ─► DATA0 ◄───── CPU: 1 interrupt + 4 bus cycles per sample

C1, C2      ADC ─► ctrl ─► FIFO ◄────── CPU: 1 interrupt per 512 samples,
                                        1 bus read per sample
                                              │
                                              ▼
                                        IIO buffer ─► /dev/iio:deviceN

C3, C4      ADC ─► ctrl ─► FIFO ─► DMA ──► ring buffer in DDR
                                    │                │ CPU: 1 interrupt per block,
                                    │ irq per block  │ reads memory, no bus cycles
                                    ▼                ▼
                                   GIC ─────────► IIO buffer ─► /dev/iio:deviceN

C5, C6      /dev/iio:deviceN ─► scope-stream (C) ─► WebSocket ─► browser canvas
```

The data rate is small: 100 ksps × 4 bytes is 400 KB/s. The hard part
is never losing a sample, and proving it, not the bandwidth.

## Status

| Step | | Done | Evidence |
|---|---|---|---|
| C0 | Plan | | this file reviewed, "to check" facts checked |
| C1 | FIFO and buffered IIO | | |
| C2 | FIFO path at its limit | | |
| C3 | DMA write master | | |
| C4 | DMA driver | | |
| C5 | Streamer | | |
| C6 | Web page | | |
| C7 | Measure | | |

## Facts this plan relies on

Checked against the sources in this repository (`src/` is the pinned
U-Boot and kernel):

| Item | Value | Source |
|---|---|---|
| FPGA-to-SDRAM ports from Linux | The kernel driver only enables or disables ports; it **cannot configure them**. They are configured before Linux, by code running from on-chip RAM, because no SDRAM traffic may happen during the change | `src/linux/drivers/fpga/altera-fpga2sdram.c`, comment at the top |
| Who configures them | U-Boot SPL, from the board's Quartus handoff: `FPGAPORTRST` = `0x1FF`, saved in system manager handoff register 3; the ports are only taken out of reset if the FPGA is already programmed when SPL runs | `src/u-boot/drivers/ddr/altera/sdram_gen5.c` (writes after `sdr_load_regs`), `board/terasic/de10-nano/qts/sdram_config.h` |
| What that handoff matches | Terasic's GHRD: one 256-bit FPGA-to-SDRAM port, FPGA-to-HPS bridge `F2S_Width` 2 | system CD, `DE10_NANO_SoC_GHRD/soc_system.qsys` |
| Our designs today | No FPGA-to-HPS bridge (`F2S_Width 0`), no FPGA-to-SDRAM port | `hw/adc/soc_system.tcl`, `hw/base/soc_system.tcl` |
| FPGA-to-HPS bridge in Linux | `fpga_bridge2` is enabled in the board device tree, and the `adc` overlay already lists it in `fpga-bridges`, so it is held in reset while the FPGA is programmed and released after | `bsp/dts/socfpga_cyclone5_de10nano-bsp.dts`, `hw/adc/adc.dtso` |
| FPGA-to-SDRAM bridge in Linux | `fpga_bridge3` left disabled on purpose | `bsp/dts/socfpga_cyclone5_de10nano-bsp.dts` |
| Memory | 1 GiB at physical address 0 | `socfpga_cyclone5_de10nano.dts`, `memory@0` |
| DMA addresses | No `dma-ranges` in the SoC device tree, so the address the kernel's DMA API returns is the physical address | `socfpga.dtsi` (searched) |
| Contiguous memory | `CONFIG_CMA` is off. With 4 KiB pages and `ARCH_FORCE_MAX_ORDER` 10, the largest contiguous allocation is 2¹⁰ pages = 4 MiB | `out/build/linux/.config` |
| IIO buffers | `IIO_BUFFER=y`, `IIO_KFIFO_BUF=m` built; `IIO_BUFFER_DMA` and `IIO_BUFFER_DMAENGINE` off. The DMAENGINE buffer is for converters behind a separate DMA controller, which this design doesn't have | `.config`, `drivers/iio/buffer/Kconfig` |
| FPGA interrupt numbers | `f2h_irq0[n]` is GIC SPI 40 + n: the GHRD's irqNumbers 0, 1, 2 appear as SPI 40, 41, 42 in its device tree | GHRD `soc_system.qsys` and `soc_system.dts` |
| ADC rate | Controller already samples at up to 373 ksps (DIV 134); 100 ksps is DIV 500 | milestone B, step 7 |
| Python on the board | Not in the image | `bsp/rootfs/packages.txt` |

To check in C0, in the Cyclone V Hard Processor System Technical
Reference Manual (not on disk yet):

| Item | Why it matters |
|---|---|
| FPGA-to-HPS bridge address map: which window reaches SDRAM, and where the ACP (cache-coherent) window is | The DMA master's addresses |
| `F2S_Width` values: which number means 32, 64 or 128 bits | Platform Designer setting |
| When the bridge returns a write response, has the data reached SDRAM? | The block IRQ must not arrive before the data (see design choice 7) |
| Bridge reset and `/sys/class/fpga_bridge/br2` state after `de10-overlay apply` | Confirms the overlay releases it |

## Design choices

1. **Route to memory: the FPGA-to-HPS bridge.** It needs no U-Boot
   change: the overlay already releases it. The FPGA-to-SDRAM ports are
   faster but fixed by SPL at boot to the GHRD's 256-bit layout, and
   Linux can't change them; using them means matching that layout
   exactly or changing SPL. 400 KB/s is a tiny fraction of either
   route, so the simpler one wins. The SDRAM ports stay an option for
   the camera (H), which needs about 45 times more.
2. **Coherency: `dma_alloc_coherent`.** On this CPU it gives memory the
   cache doesn't hold, so the CPU always sees what the FPGA wrote. It
   is slower for the CPU to read, but at 400 KB/s that doesn't matter.
   C7 measures it. The ACP (a port that keeps the caches in sync in
   hardware) is the faster alternative, for later.
3. **Ring buffer: 256 KiB, in blocks of 4 KiB** (1024 samples, about
   10 ms at 100 ksps). One interrupt per block: 100 a second. 256 KiB
   holds 2.6 s of samples, so Linux can be late by that much before
   anything is lost. No CMA or `reserved-memory` needed (limit 4 MiB).
4. **Sample word: 32 bits**, `[31:16]` sequence number, `[14:12]`
   channel, `[11:0]` sample. The sequence number counts every sample
   the controller produces, so any lost sample shows as a jump, at every
   layer from the testbench to the browser.
5. **A new block, `adc_stream`, beside `ltc2308_regs`**, at
   `0xFF200080` with its own interrupt (`f2h_irq0[1]`, SPI 41). B's
   registers stay as they are, so `lwpio adc` and single reads keep
   working, and each block can be tested alone. One driver handles both:
   the DT node gets a second `reg` and `interrupts` entry.
6. **The FPGA can't run past the driver.** The driver writes how far it
   has read (`RPTR`); if the next block would overwrite unread data, the
   FPGA drops the sample and sets `OVF` instead. The DMA address is
   always `BASE + (offset mod SIZE)`, so a bug can't write outside the
   buffer.
7. **Interrupt only after the data has landed.** The interrupt wire and
   the data take different paths to the CPU, so an interrupt sent as
   the last write leaves the FPGA can arrive before that write reaches
   SDRAM. The DMA block raises its block interrupt only after every
   write response for the block has come back (to confirm against the
   TRM, see above).
8. **Userspace interface: IIO's buffer** (`/dev/iio:deviceN`), in both
   C1 and C4. The C4 driver copies finished blocks from the ring into
   the IIO buffer, so userspace never changes and C1 and C4 can be
   compared directly. A character device with `mmap` (no copy) is the
   fallback if C7 shows the copy costs too much.
9. **Streamer in C, with a small WebSocket server written here** (the
   handshake is SHA-1 plus base64, about 150 lines). The image has no
   Python, and a C program shows its CPU cost honestly. Display data is
   min/max pairs per screen column, as real scopes do, so a short spike
   still shows when 100 000 samples become 1 000 columns.

## Register map: `adc_stream` at `0xFF200080`

| Offset | Name | Access | Step | Meaning |
|---|---|---|---|---|
| 0x00 | ID | R | C1 | `0x53540100`: "ST", version 1.0 |
| 0x04 | CTRL | RW | C1 | [0] EN, [1] IRQ_EN, [2] DMA (0 = FIFO mode, 1 = DMA mode), [3] PATTERN (counting test data instead of ADC) |
| 0x08 | STATUS | R/W1C | C1 | [0] THR (FIFO level ≥ THRESH, or a DMA block done), [1] OVF (a sample was lost) |
| 0x0C | LEVEL | R | C1 | Words in the FIFO |
| 0x10 | THRESH | RW | C1 | FIFO level that raises THR (reset 512) |
| 0x14 | FIFO_DATA | R | C1 | Reading pops one sample word |
| 0x18 | SEQ | R | C1 | Sequence number the next sample will get |
| 0x20 | DMA_BASE | RW | C3 | Physical address of the ring (4 KiB aligned) |
| 0x24 | DMA_SIZE | RW | C3 | Ring size in bytes (a multiple of DMA_BLOCK) |
| 0x28 | DMA_BLOCK | RW | C3 | Bytes per block interrupt |
| 0x2C | DMA_WPTR | R | C3 | Offset of the next byte the FPGA will write |
| 0x30 | DMA_RPTR | RW | C3 | Offset the driver has read up to |

Interrupt: `irq = THR & IRQ_EN`, a level, as in B.

## Steps

### C0. Plan

Check the "to check" facts in the TRM, agree the design choices, then
split C1 into blocks the way B was (FIFO, register block, top).

**Done when** this file has no open "to check" rows and the status says
reviewed.

### C1. FIFO and buffered IIO, no DMA

- `hw/ip/common/rtl/sync_fifo.v`: a single-clock FIFO, 1024 × 32 bits,
  written here (Quartus infers block RAM from it). Testbench: fill,
  empty, simultaneous read and write, full and empty flags, overflow.
- `hw/ip/ltc2308/rtl/adc_stream.v`: sequence counter, FIFO, the C1
  registers. Testbenches: alone with bus tasks, then with the
  controller and the chip model, reading like the driver will.
- `hw/adc`: add the block at 0x80, its interrupt on `f2h_irq0[1]`.
- Driver: second `reg` and interrupt, an IIO buffer (kfifo) with one
  32-bit scan element, and an interrupt handler that drains the FIFO.
  While the buffer runs, single reads return busy (standard IIO).
- `lwpio stream`: reads LEVEL, SEQ and a few words, for bring-up
  without the driver.

**Done when** `make sim` passes, timing is met, and on the board 10
minutes at 10 ksps through `/dev/iio:deviceN` show no jump in the
sequence number (checked by a small program, `sw/seqcheck`).

### C2. Push the FIFO path to its limit

Raise the rate (DIV) until sequence jumps or `OVF` appear. Record CPU
load at 10, 50 and 100 ksps and the highest rate with no gaps. One bus
read per sample is expected to cost a lot at 100 ksps.

**Done when** the table is in this file. This is the number DMA must
beat.

### C3. DMA write master in the FPGA

- Turn on the FPGA-to-HPS bridge in `hw/adc/soc_system.tcl` and connect
  an Avalon-MM write master in `adc_stream` to it (Platform Designer
  converts Avalon to the bridge's AXI).
- Master logic: takes words from the FIFO, writes them at
  `BASE + offset`, counts write responses, advances WPTR, raises THR per
  block, stops at RPTR (choices 6 and 7).
- `hw/sim/avalon_mem.v`: a memory model for testbenches that stalls at
  random (`waitrequest`) and answers writes late, so the master is
  tested against a slow, uneven bus.
- On the board, PATTERN mode first: a test program allocates the ring
  through the driver, lets the FPGA fill it with counting words, and
  checks every word, the block interrupts and that nothing outside the
  ring changed.

**Done when** simulation passes against the memory model and the
pattern test passes for 10 minutes on the board.

### C4. DMA driver

`dma_alloc_coherent` for the ring, program BASE/SIZE/BLOCK, then per
block interrupt: copy from RPTR to WPTR into the IIO buffer, check the
sequence numbers, write RPTR. On unload, stop the DMA and wait for it to
go idle before freeing the ring.

**Done when** 10 minutes at ≥ 100 ksps from the pot show no sequence
jump and no OVF, and unloading the driver mid-stream is clean.

### C5. Streamer on the board

`sw/scope-stream/`: enables the IIO buffer, reads it, checks sequence
numbers, reduces each frame to min/max per column, and serves the page
plus a WebSocket that sends one binary frame per screen update. Counts
lost samples and reports them to the page.

**Done when** a browser receives frames at ≥ 20 fps with the stream at
100 ksps.

### C6. Web page

One page, served by the streamer: a canvas plot, sample rate, frame
rate and a lost-sample counter on screen. Timebase chosen on the page.

**Done when** the pot moves the trace live, and a function generator
set to 0 to 4 V (DC offset on) shows a steady sine, if one is at hand.

### C7. Measure

- Sample rate and lost samples over 10 minutes (from the sequence
  numbers).
- CPU load with the FIFO path (C2) and with DMA (C4), same rate.
- Knob-to-screen delay: filmed with a phone in slow motion, knob and
  screen in one shot; compared with the sum of the parts (block time,
  frame time, network).

**Done when** the numbers are in this file and in the README.

## Risks

| Risk | What happens | Guard |
|---|---|---|
| DMA writes to the wrong address | Kernel memory corrupted, crash | Address wraps inside the ring in hardware; PATTERN test before real data; the driver enables DMA only after BASE and SIZE are set |
| Interrupt before data | Rare stale samples, hard to see | Write responses counted before THR (choice 7); sequence check catches it |
| Driver unloaded while DMA runs | FPGA writes into freed memory | Stop and wait for idle before `dma_free_coherent`; overlay removal tested mid-stream |
| CPU falls behind | Lost samples | RPTR stops the FPGA, OVF tells the driver; never silent |
| Lightweight bridge reads slow in C1 | C1 can't reach 10 ksps | Unlikely at 10 ksps; measured in C2 anyway |

## Open questions

1. Keep the `PATTERN` mode in the final design or only in a test build?
   Keeping it costs a few registers and makes the board test always
   possible.
2. 4 KiB blocks (10 ms at 100 ksps) or smaller? Smaller blocks lower
   knob-to-screen delay but raise the interrupt rate.
3. Single WebSocket client, or several browsers at once?
