# Milestone C plan: streaming by DMA and a live web plot

**Status: done 2026-12-20.** C0 to C5 are done ([C1 results](#c1-results),
[C2 results](#c2-results), [C3 progress](#c3-progress),
[C4 results](#c4-results)), and so is C6: the pot moves the trace live
in a browser; C7's numbers are in ([C7 results](#c7-results)). The
knob-to-screen video was dropped on 2026-12-20: not needed for the scope
to work.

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
| C0 | Plan | 2026-12-19 | TRM facts checked, open questions decided (choices 3, 10, 11) |
| C1 | FIFO and buffered IIO | 2026-12-19 | 10 minutes at 10 kHz, 6 000 128 samples, 0 lost: [C1 results](#c1-results) |
| C2 | FIFO path at its limit | 2026-12-19 | No loss up to 373 ksps, 16.9% CPU at the top: [C2 results](#c2-results) |
| C3 | DMA write master | 2026-12-19 | Simulation, timing, `AWCACHE` checked; on the board 10 minutes of PATTERN by DMA at 100 kHz, 60 000 270 samples, 0 lost, 0 wrong, nothing written outside the ring ([C3 progress](#c3-progress)) |
| C4 | DMA driver | 2026-12-19 | 10 minutes from the pot at 100 kHz, 60 000 270 samples, 0 lost, 0 OVF; `rmmod` and overlay removal mid-stream clean ([C4 results](#c4-results)) |
| C5 | Streamer | 2026-12-19 | On the board: 30 frames/s to a browser at 100 ksps, 0 lost, 4.5% CPU ([how it's built](#how-c5-and-c6-are-built)) |
| C6 | Web page | 2026-12-19 | The pot moves the trace live, 0 lost (no function generator at hand for the sine) |
| C7 | Measure | 2026-12-20 | CPU, FIFO against DMA: done ([C7 results](#c7-results)); the knob-to-screen video dropped |

## Facts this plan relies on

Checked against the sources in this repository (`src/` is the pinned
U-Boot and kernel):

| Item | Value | Source |
|---|---|---|
| FPGA-to-SDRAM ports from Linux | The kernel driver only enables or disables ports; it **cannot configure them**. They are configured before Linux, by code running from on-chip RAM, because no SDRAM traffic may happen during the change | `src/linux/drivers/fpga/altera-fpga2sdram.c`, comment at the top |
| Who configures them | U-Boot SPL, from the board's Quartus handoff: `FPGAPORTRST` = `0x1FF`, saved in system manager handoff register 3; the ports are only taken out of reset if the FPGA is already programmed when SPL runs | `src/u-boot/drivers/ddr/altera/sdram_gen5.c` (writes after `sdr_load_regs`), `board/terasic/de10-nano/qts/sdram_config.h` |
| What that handoff matches | Terasic's GHRD: one 256-bit FPGA-to-SDRAM port, FPGA-to-HPS bridge `F2S_Width` 2 | system CD, `DE10_NANO_SoC_GHRD/soc_system.qsys` |
| Our designs today | No FPGA-to-SDRAM port. FPGA-to-HPS bridge: none in `hw/base` (`F2S_Width 0`); in `hw/adc` since C3, `F2S_Width 2` for the DMA | `hw/adc/soc_system.tcl`, `hw/base/soc_system.tcl` |
| FPGA-to-HPS bridge in Linux | `fpga_bridge2` is enabled in the board device tree, and the `adc` overlay already lists it in `fpga-bridges`, so it is held in reset while the FPGA is programmed and released after | `bsp/dts/socfpga_cyclone5_de10nano-bsp.dts`, `hw/adc/adc.dtso` |
| FPGA-to-SDRAM bridge in Linux | `fpga_bridge3` left disabled on purpose | `bsp/dts/socfpga_cyclone5_de10nano-bsp.dts` |
| Memory | 1 GiB at physical address 0 | `socfpga_cyclone5_de10nano.dts`, `memory@0` |
| DMA addresses | No `dma-ranges` in the SoC device tree, so the address the kernel's DMA API returns is the physical address | `socfpga.dtsi` (searched) |
| Contiguous memory | `CONFIG_CMA` is off. With 4 KiB pages and `ARCH_FORCE_MAX_ORDER` 10, the largest contiguous allocation is 2¹⁰ pages = 4 MiB | `out/build/linux/.config` |
| IIO buffers | `IIO_BUFFER=y`, `IIO_KFIFO_BUF=m` built; `IIO_BUFFER_DMA` and `IIO_BUFFER_DMAENGINE` off. The DMAENGINE buffer is for converters behind a separate DMA controller, which this design doesn't have | `.config`, `drivers/iio/buffer/Kconfig` |
| FPGA interrupt numbers | `f2h_irq0[n]` is GIC SPI 40 + n: the GHRD's irqNumbers 0, 1, 2 appear as SPI 40, 41, 42 in its device tree | GHRD `soc_system.qsys` and `soc_system.dts` |
| ADC rate | Controller already samples at up to 373 ksps (DIV 134); 100 ksps is DIV 500 | milestone B, step 7 |
| Python on the board | Not in the image | `bsp/rootfs/packages.txt` |

Checked in C0 against the Cyclone V Hard Processor System Technical
Reference Manual (document 683126, version 21.2, read online at
<https://docs.altera.com/r/docs/683126/current>; Altera no longer
offers it as a PDF). Section numbers are from that version.

| Item | Value | Source |
|---|---|---|
| What an FPGA master sees at low addresses | The L3 address space: an SDRAM window at `0x00000000`–`0xBFFFFFFF`, as long as `remap.nonmpuzero` is clear (otherwise the first 64 KiB is on-chip RAM). So the physical address the kernel's DMA API returns is the address the FPGA writes to, with no offset | TRM 8.3.2.2 "L3 Address Space", Table 34 |
| Does U-Boot leave `nonmpuzero` clear? | Yes: it writes `remap` = `0x1` (`mpuzero` only) | `src/u-boot/arch/arm/mach-socfpga/misc_gen5.c`, `socfpga_sdram_remap_zero()` |
| ACP (cache-coherent) window | `0x80000000`–`0xBFFFFFFF`, always visible; by default a view of the bottom 1 GiB of SDRAM, so physical address `p` is at `0x80000000 + p` coherently. Cacheable access needed (`AxCACHE[1]` = 1). Not used in C (choice 2) | TRM 8.3.2.2, 10.4.2.7 "Memory Region Remap", 10.3.15.3.1 |
| Security | Every interconnect slave is secure after reset, and a nonsecure access to a secure slave gets `DECERR`. U-Boot makes the SDRAM data port (`sdrdata`) and the ACP nonsecure, so a nonsecure FPGA master reaches them. C3's master is nonsecure (`AWPROT[1]` = 1, below), so this setting is needed | TRM 8.3.4; `socfpga_nic301_slave_ns()` in `misc_gen5.c` |
| `F2S_Width` values | `0` unused, `1` 32-bit, `2` 64-bit, `3` 128-bit. 64 bits matches the bridge's fixed 64-bit side, so no width conversion | `ip/altera/hps/altera_hps/altera_hps_hw.tcl` in Quartus 25.1std; TRM 9.3.2, Table 40 |
| Bridge limits | AXI3, 8-bit IDs, up to 16 writes outstanding. The path to SDRAM is the 32-bit L3 data port at `l3_main_clk`, far above 400 KB/s | TRM 9.3.2, Table 38 |
| When does a write response come back? | The SDRAM controller acknowledges a write "as soon as the transaction order is guaranteed": any later access to that address, from any port, runs after the write. So once the response is back, a CPU read that starts later sees the data. Choice 7 holds | TRM 12.6.1 "MPFE Operation Ordering" |
| Avalon masters and write responses | Avalon-MM has no write response unless the master has the optional `response`/`writeresponsevalid` signals. The TRM notes this for the SDRAM ports. The C3 master must have them, or be a native AXI master, or there is nothing to count | TRM 12.6.1; Avalon Interface Specifications |
| Bridge reset | Held in reset after a cold or warm reset until software releases it | TRM 9.3.5.4 |

Checked on the board (2026-12-19): after `de10-overlay apply adc`,
`/sys/class/fpga_bridge/br2` (`fpga2hps`) is `enabled`, so the overlay
releases the FPGA-to-HPS bridge.

Checked in C3 in the RTL Platform Designer generated for `hw/adc`
(`out/build/fpga/adc/soc_system/synthesis/submodules/`, Quartus 25.1std,
2026-12-19). The path from `adc_stream.m0` to the bridge is: master
translator, master agent, width adapter (32 to 64 bits), AXI slave agent
(`altera_merlin_axi_slave_ni`) on `hps_0.f2h_axi_slave`.

| Item | Value | Source |
|---|---|---|
| `AWCACHE` | `0b0000`: non-bufferable, non-cacheable, so AXI requires the write response to come from the destination, not from a buffer on the way. Choice 7 holds | The master agent puts its parameter `CACHE_VALUE` (0 in `soc_system_mm_interconnect_1.v`) into the packet's cache field; the width adapter doesn't touch it; `altera_merlin_axi_slave_ni.sv` drives `awcache` straight from that field |
| `AWPROT` | `0b010`: data, **non-secure**, unprivileged. So the U-Boot setting that makes `sdrdata` non-secure (above) is what lets these writes reach SDRAM; a secure SDRAM port would answer `DECERR`, which the block would show as STATUS.ERR | Master agent: `[0]` = `av_debugaccess` (tied 0, `m0` has no such port), `[1]` = `SECURE_ACCESS_BIT` = 1, `[2]` = 0 |
| Is the write response real? | Yes: with `USE_WRITERESPONSE` = 1 the agent marks writes non-posted, and the response it returns is the one the AXI B channel carries back | `altera_merlin_master_agent.sv`, `PKT_TRANS_POSTED = av_write & !USE_WRITERESPONSE` |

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
   10 ms at 100 ksps). Decided in C0: smaller blocks would lower the
   knob-to-screen delay but raise the interrupt rate. One interrupt per block: 100 a second. 256 KiB
   holds 2.6 s of samples, so Linux can be late by that much before
   anything is lost. No CMA or `reserved-memory` needed (limit 4 MiB).
4. **Sample word: 32 bits**, `[31:16]` sequence number, `[15]` VALID
   (1 in every stored word, so an empty read, which returns 0, can't
   look like a sample), `[14:12]` channel, `[11:0]` sample. The sequence number counts every sample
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
   write response for the block has come back. The TRM confirms a
   response means later reads see the data (see the checked facts
   above), provided the write is non-bufferable.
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
10. **PATTERN mode stays in the final design.** It costs a few registers
    and makes the board test always possible, with no special build.
11. **One WebSocket client in C.** Several browsers at once wait for G.

## Register map: `adc_stream` at `0xFF200080`

| Offset | Name | Access | Step | Meaning |
|---|---|---|---|---|
| 0x00 | ID | R | C1 | `0x53540101`: "ST", version 1.1 (C1 shipped 1.0; 1.1 adds DMA mode) |
| 0x04 | CTRL | RW | C1 | [0] EN, [1] IRQ_EN, [2] DMA (0 = FIFO mode, 1 = DMA mode; a write that leaves EN at 1 keeps the old mode), [3] PATTERN (counting test data instead of ADC) |
| 0x08 | STATUS | see bits | C1 | [0] THR, R/W1C: FIFO mode, FIFO level ≥ THRESH (live); DMA mode, a block landed (sticky, cleared by writing 1). [1] OVF, R/W1C: a sample was lost. [2] ERR, R (C3): a DMA write got an error response, until the next fresh start. [3] IDLE, R (C3): no DMA write issued or waiting for its response |
| 0x0C | LEVEL | R | C1 | Words in the FIFO (both modes) |
| 0x10 | THRESH | RW | C1 | FIFO level that raises THR in FIFO mode (reset 512) |
| 0x14 | FIFO_DATA | R | C1 | Reading pops one sample word; 0 if the FIFO is empty. In DMA mode always 0, pops nothing |
| 0x18 | SEQ | R | C1 | Sequence number the next sample will get |
| 0x20 | DMA_BASE | RW | C3 | Physical address of the ring (4 KiB aligned; bits [1:0] read 0) |
| 0x24 | DMA_SIZE | RW | C3 | Ring size in bytes (a multiple of DMA_BLOCK) |
| 0x28 | DMA_BLOCK | RW | C3 | Bytes per block interrupt |
| 0x2C | DMA_WPTR | R | C3 | Offset below which every word has its write response (has landed) |
| 0x30 | DMA_RPTR | RW | C3 | Offset the driver has read up to |

Interrupt: `irq = THR & IRQ_EN`, a level, as in B. In FIFO mode THR is
live (level ≥ THRESH), not latched; in DMA mode it is a sticky "block
landed" bit, set by each block and cleared by writing 1 (a block landing
on the same edge as the clear wins). OVF is cleared by writing 1.
Writing CTRL.EN from 0 to 1 is a fresh start: it empties the FIFO,
restarts SEQ at 0 and sets DMA_WPTR and DMA_RPTR to 0. Read latency is
2, one more than B's block: a FIFO_DATA read pops on the first edge and
the word reaches `readdata` on the second.

Guards in DMA mode (choice 6): DMA_BASE, DMA_SIZE and DMA_BLOCK take
writes only while EN is 0 and IDLE is 1, so the ring can't move under a
running DMA; a fresh start is refused (EN stays 0) while IDLE is 0, since
late write responses would move the new WPTR. The driver's order per
block interrupt is: clear THR, read DMA_WPTR, copy `[RPTR, WPTR)`, write
DMA_RPTR. Clearing first means a block that lands meanwhile raises THR
again; clearing last could lose its interrupt. To stop: CTRL = 0, then
wait for IDLE before freeing the ring.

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
  without the driver. Not written yet; bring-up used the driver.

What userspace sees, in `/sys/bus/iio/devices/iio:deviceN/`:

| File | Use |
|---|---|
| `scan_elements/in_voltage0_en` | 1 to include the channel (the only one) |
| `buffer/length` | size of the kernel buffer, in samples |
| `buffer/enable` | 1 starts the stream (THRESH 512, fresh SEQ), 0 stops it |
| `/dev/iio:deviceN` | the sample words, 4 bytes each, little endian |
| `in_voltage0_raw` | `-EBUSY` while the buffer runs |

The channel type is `le:u12/32>>0`: 12 bits stored in 32, so standard
IIO tools mask out the sample, and the upper bits still carry SEQ and
VALID for `seqcheck`. The module parameter `pattern`
(`/sys/module/ltc2308_ctrl/parameters/pattern`, read when the buffer
starts) sets CTRL.PATTERN, so the stream carries SEQ[11:0] instead of
the ADC sample.

**Done when** `make sim` passes, timing is met, and on the board 10
minutes at 10 ksps through `/dev/iio:deviceN` show no jump in the
sequence number (checked by a small program, `sw/seqcheck`).

### C2. Push the FIFO path to its limit

Raise the rate (DIV) until sequence jumps or `OVF` appear. Record CPU
load at 10, 50 and 100 ksps and the highest rate with no gaps. One bus
read per sample was expected to cost a lot at 100 ksps, but the first
data point from C1 (100 kHz, about 4.5% CPU) suggests the FIFO path
costs less than that.

Tool: `sw/seqcheck/rate-sweep.sh`, run on the board from the directory
that holds `seqcheck`:

```
sudo sh rate-sweep.sh [SECONDS]       # default 30 s per rate
```

It prints the idle CPU load, then one line per rate.

#### C2 results

2026-12-19, 30 s per rate, ADC data, CPU load of both cores from
`/proc/stat` (idle with nothing streaming: 0.1%):

| Rate (Hz) | Samples | Lost | CPU |
|---|---|---|---|
| 10 000 | 300 032 | 0 | 0.3% |
| 50 000 | 1 500 172 | 0 | 2.3% |
| 100 000 | 3 000 159 | 0 | 4.4% |
| 200 000 | 6 000 171 | 0 | 8.7% |
| 300 000 | 9 036 379 | 0 | 14.3% |
| 373 134 | 11 194 121 | 0 | 16.9% |

The FIFO path never lost a sample, even at the controller's top rate
(DIV 134). Its cost grows in step with the rate: about 4.4% of the CPU
per 100 ksps. The percentage is of both cores together, so that is
about 0.088 core-seconds every second, roughly 880 ns of one core per
sample (bus read, push into the IIO buffer, and the interrupt and copy
to userspace shared out per sample). So DMA is not needed to keep up with this ADC. What it buys is
that CPU time back (one interrupt per 4 KiB block and no bus read per
sample), and the path the camera (H) will need: 18 MB/s is about 4.5
million words a second, which this path could not carry. C7 compares the
two at 100 ksps.

**Done when** the table is in this file. This is the number DMA must
beat.

### C3. DMA write master in the FPGA

- Turn on the FPGA-to-HPS bridge in `hw/adc/soc_system.tcl`
  (`F2S_Width 2`, 64 bits) and connect an Avalon-MM write master in
  `adc_stream` to it (Platform Designer converts Avalon to the bridge's
  AXI). The master needs `response` and `writeresponsevalid`, so the
  write responses reach it; check the translator's `AWCACHE` in the
  generated RTL.
- Master logic: takes words from the FIFO, writes them at
  `BASE + offset`, counts write responses, advances WPTR, raises THR per
  block, stops at RPTR (choices 6 and 7).
- A memory model for testbenches that stalls at random (`waitrequest`)
  and answers writes late, so the master is tested against a slow,
  uneven bus. Written into `tb_dma_writer.v` and `tb_adc_stream_dma.v`
  rather than as a shared `hw/sim/avalon_mem.v`: each checks its own
  view of "landed" against its CPU model.
- On the board, PATTERN mode first: a test program allocates the ring
  through the driver, lets the FPGA fill it with counting words, and
  checks every word, the block interrupts and that nothing outside the
  ring changed.

**Done when** simulation passes against the memory model and the
pattern test passes for 10 minutes on the board.

#### C3 progress

2026-12-19. First the FPGA side, in simulation; then on the board with
the C4 driver: 10 minutes of PATTERN data by DMA at 100 kHz, every word
checked, nothing written outside the ring (the board runs are in
[C4 results](#c4-results)).

| File | What |
|---|---|
| `hw/ip/common/rtl/dma_writer.v`, `tb/tb_dma_writer.v` (in `hw/ip/ltc2308/` until E4 moved them to `common/`) | The write master alone, behind a FIFO, against a memory model |
| `hw/ip/ltc2308/rtl/adc_stream.v` | Version 1.1: DMA mode, the C3 registers and guards ([register map](#register-map-adc_stream-at-0xff200080)), `dma_writer` inside, its master exported as `m0` |
| `hw/ip/ltc2308/tb/tb_adc_stream.v` | Adds the C3 registers in FIFO mode, and DMA mode with no ring (FIFO_DATA returns 0, the FIFO fills, OVF) |
| `hw/ip/ltc2308/tb/tb_adc_stream_dma.v` | DMA mode against a memory model, with a CPU model that services the block interrupt in the driver's order |
| `hw/ip/ltc2308/rtl/adc_stream_hw.tcl` | `m0`: Avalon-MM write master with `writeresponsevalid` and `response`; `dma_writer.v` in the fileset |
| `hw/adc/soc_system.tcl` | FPGA-to-HPS bridge on (`F2S_Width 2`), clocked by `clk_0`; `adc_stream.m0` on `hps_0.f2h_axi_slave` at base 0 |

Simulation (`make sim`, 19 testbenches pass; `make hdl-lint` clean).
`tb_adc_stream_dma` uses a 16-word FIFO, a 64-word ring and 16-word
blocks; the memory model holds `waitrequest` high 30% of the time and
answers each write 1 to 12 clocks late:

| Case | Result |
|---|---|
| Steady, 1 sample per 8 clocks | 2000 samples, 2000 words in the ring, SEQ continuous over 31 wraps; 125 block interrupts (2000 × 4 / 64); up to 5 writes in flight; WPTR never ahead of the words landed |
| CPU stops reading | Ring full one word short of RPTR, FIFO full, OVF. After catching up: 626 samples, 328 in the ring, 298 dropped, one SEQ jump of exactly 298 |
| Stop with responses held | IDLE 0; a start and a DMA_BASE write are both refused until the responses are back |
| Error response | STATUS.ERR set, read-only, cleared by the next fresh start |
| THR clear on the same edge as a block landing | One-word blocks, swept over 8 alignments: the same-edge case occurs once and THR stays set |
| Back to FIFO mode | FIFO_DATA words right; the master never writes |

Mutation check (scratch copy, one change at a time, the three
`adc_stream` testbenches): all 12 caught. THR ignoring DMA mode, the CPU
popping in DMA mode, a start not waiting for IDLE, ring registers
writable while running, a THR clear winning over a new block, DMA running
in FIFO mode, a start keeping RPTR, CTRL.DMA changing mid-stream, IDLE
stuck at 1, `irq` from `block_done` instead of THR, `dma_writer` moving
WPTR on accept instead of response, and the `next_off` bug below.

Bug found on the way: `dma_writer`'s `next_off()` read `size` from the
module rather than as an argument. A continuous assign that calls a
function is only re-evaluated when the function's arguments change, so in
Icarus a SIZE written after reset never reached `iptr_next` and the DMA
never started. Synthesis would have been right; `tb_dma_writer` missed it
because its SIZE is a constant. Now an argument.

Build (`make fpga FPGA_DESIGN=adc`, Quartus 25.1std): timing met, no
critical warnings; every slack in the summary is positive (worst setup
1.014 ns on `FPGA_CLK1_50`: B's ADC output pins, 10 ns I/O budget; worst
hold 0.064 ns). The worst internal path is new: `dma_writer.iptr`
through the wrap compare and `fifo_rd` to the FIFO level, 7.98 ns of slack
in the 20 ns period. The 292 negative rows in the report are all in the
DDR "Before Calibration (Negative slacks are OK)" panels, as before.
1 245 ALMs (3%), 1 782 registers, 32 768 block memory bits.

### C4. DMA driver

`dma_alloc_coherent` for the ring, program BASE/SIZE/BLOCK, then per
block interrupt: copy from RPTR to WPTR into the IIO buffer, check the
sequence numbers, write RPTR. On unload, stop the DMA and wait for it to
go idle before freeing the ring.

**Done when** 10 minutes at ≥ 100 ksps from the pot show no sequence
jump and no OVF, and unloading the driver mid-stream is clean.

#### C4 results

2026-12-19. `drivers/ltc2308/ltc2308_ctrl.c` gained DMA mode (the
comment at its top has the sequence); `seqcheck -f` forces the old FIFO
path for comparison.

- The ring is one `dma_alloc_coherent` of 264 KiB: a 4 KiB guard block,
  the 256 KiB ring, another guard. The guards are filled with a pattern
  at probe and checked at every stop, so a write outside the ring shows
  as "guard words changed" in `dmesg`.
- Per block interrupt: clear THR, read WPTR, copy each stretch of
  `[RPTR, WPTR)` to a cached buffer with one `memcpy`, check VALID and
  SEQ, push to the IIO buffer, write RPTR.
- Stop (buffer off, `rmmod`, overlay removal): CTRL = 0, wait for IDLE,
  push the tail, check the guards. The devm action that waits for IDLE is
  registered after the ring, so it runs before the ring is freed.
- Module parameters: `dma` (default 1; 0 is C1's FIFO path), `pattern`
  as before, and `bounce` (default 1; 0 reads the uncached ring word by
  word, kept for the C7 comparison).
- FPGA version 1.0 (no DMA) still works: the driver checks ID ≥ 1.1
  before using DMA.

On the board (`sw/seqcheck/dma-bringup.sh`, then `dma-soak.sh` for the
10-minute runs and the unload tests; the ring landed at physical
0x02E00000 and, after an overlay reload, 0x02F00000). To run them, copy
`adc.rbf`, `adc.dtbo`, `ltc2308_ctrl.ko`, `seqcheck` and the scripts to
one directory on the board, as in [C1's how to run it](#how-to-run-it),
then `sudo sh dma-bringup.sh`. It saves the old firmware files as `*.c1`.

| Run | Samples | Lost | Other |
|---|---|---|---|
| DMA, PATTERN, 100 kHz, 10 s | 1 000 463 | 0 | 977 blocks, 0 wrong values, guard 0 |
| DMA, ADC, 10 kHz, 10 s | 100 353 | 0 | 98 blocks, guard 0 |
| FIFO (`-f`), PATTERN, 100 kHz, 10 s | 1 000 414 | 0 | the C1 path still works on the new FPGA |
| DMA, PATTERN, 100 kHz, 600 s (C3) | 60 000 270 | 0 | 58 594 blocks, 0 wrong values, guard 0, CPU 5.4% |
| DMA, ADC from the pot, 100 kHz, 600 s (C4) | 60 000 270 | 0 | 58 594 blocks, 0 OVF, guard 0, CPU 5.2% |
| `rmmod` with the DMA running, no reader | 301 598 | 0 | stopped at IDLE, guard 0; reload and 5 s PATTERN pass |
| Overlay removed while `seqcheck` reads | 510 825 | 0 | reader gets "No such device"; driver stopped cleanly, guard 0; re-apply and 5 s PATTERN pass |

The two 600 s runs used the first C4 driver (word-by-word reads); the
`memcpy` change came out of C7 and was used for the C5 and C7 runs.

### C5. Streamer on the board

`sw/scope-stream/`: enables the IIO buffer, reads it, checks sequence
numbers, reduces each frame to min/max per column, and serves the page
plus a WebSocket that sends one binary frame per screen update. Counts
lost samples and reports them to the page.

**Done when** a browser receives frames at ≥ 20 fps with the stream at
100 ksps.

#### How C5 and C6 are built

`sw/scope-stream/scope-stream.c` (one file, one thread, a `poll()`
loop) and `sw/scope-stream/index.html` (the page, built into the binary
with `.incbin`, so the board gets one static file). `make sw` builds
`out/sw/scope-stream`. The frame format is described at the top of the
C file.

- Reads `/dev/iio:deviceN` into a ring of the last 2²¹ samples (21 s at
  100 ksps), checking SEQ like `seqcheck`. The kernel buffer is set to
  262 144 samples (2.6 s), so a slow network moment never costs samples.
- Every 1/30 s: finds the screen's start (rising-edge trigger with 20 mV
  of hysteresis, at a tenth of the screen; "auto" when there is no edge),
  reduces the screen to min/max per column, and sends one binary
  WebSocket frame. If the browser hasn't taken the last frame, the next
  one is skipped and counted, never queued: reading the ADC never waits
  for the network.
- The page sends `tb`, `cols`, `trig`, `level` and `rate` commands; a
  new browser replaces the old one (choice 11). The WebSocket handshake
  (SHA-1, base64) is checked against RFC 6455's example at start-up.

On the board (root, the adc overlay and the C4 driver loaded):

```
sudo ./scope-stream                  # 100 kHz, port 8080
sudo ./scope-stream -r 50000 -p      # 50 kHz, PATTERN (a sawtooth)
```

then open `http://<board>:8080/`.

Tested on the build machine first, with `SCOPE_TEST_ROOT` pointing it at
a fake sysfs tree and a named pipe fed by `sw/scope-stream/fake-adc.py`
(1 kHz sine, rare one-sample spikes, 7 samples dropped every 5 s; the
commands are at the top of that file): the page shows the sine
triggered and steady at 30 frames/s, the spikes at 200 ms/div (min/max
per column), the dropped samples in the lost counter, and follows rate
and timebase changes (10 kHz to 373 kHz) with no frame skipped.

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

#### C7 results

CPU, 2026-12-19, 30 s per run, ADC data (`sw/seqcheck/cpu-compare.sh`). "CPU" is the
whole board (both cores, `seqcheck` included), as in C2; "driver" is the
time the interrupt handler spends per sample in its copy loop, measured
with `ktime_get_ns()` and printed when the stream stops.

| Path | 100 kHz CPU | 373 kHz CPU | Driver per sample |
|---|---|---|---|
| FIFO (C1): one bus read per word | 4.4% | 17.1% | 495 ns |
| DMA, reading the uncached ring word by word | 5.2% | 19.5% | 536 ns |
| DMA, `memcpy` to a cached buffer first | **4.0%** | **14.9%** | **405 ns** |
| `scope-stream` serving a browser, 100 kHz (DMA, `memcpy`) | 4.5% | | |

What this says:

- Reading the ring word by word was slower than the bus reads it
  replaced: each load from uncached memory waits on its own. One
  `memcpy` per stretch (burst loads) saves about 130 ns a sample; DMA is
  then the cheapest path, 13% less CPU than FIFO at the top rate.
- The 400 ns a sample that remain are almost all `iio_push_to_buffers()`:
  one call per word, each storing 4 bytes in the kfifo and waking the
  reader. The transfer itself is no longer the cost. Going further means
  not copying per word: the character device with `mmap` from choice 8
  (no copy at all), or a kernel with a bulk push. At this ADC's 373 ksps
  there is no need; it matters for the camera (H).

Found while checking C6: at long timebases `scope-stream` itself gets
expensive. At 500 ms/div (500 000 samples a screen) it took 33% of a core
and the board 18.8%, because every frame scans the whole screen for its
min/max: 15 million samples a second at 30 frames/s. At 1 ms/div it is
under 1%.

Fix: `scope-stream` now keeps the min and max of every 64 samples as
they arrive, and a frame reads whole 64-sample blocks from that table,
with single samples only at the two ends of each column. Same picture:
a test build (`-DSCOPE_SELFCHECK`) recomputes every column by a full
scan and stops on any difference; across all 16 timebases, trigger on
and off, 1 006 078 columns matched.

Then columns 4 blocks wide or more (256 samples) have their boundaries
rounded down to a block, so a frame reads only the block table (7 800
values at 500 ms/div) and no single samples. A column moves by under 64
samples, a quarter of its width at most; the self-check build passed
again (679 963 columns). The cutoff was 512 samples at first, which a
1000-column browser window at 500 ms/div (500 samples a column) just
missed: 11.8% instead of 7.5%. On the board, 100 kHz, 30 frames/s,
0 lost, 1000 columns:

| Time/div | Before | Blocks | Blocks, snapped columns |
|---|---|---|---|
| 500 ms, free run | 33% of a core (board 18.8%) | 11.8% (board 10.8%) | 7.5% (board 4–7%) |
| 1 s, free run | | 11.7% | 7.4% |
| 1 ms, triggered | under 1% to 6% | 6.2% | 6.2% |

What is left, about 6% of a core at any timebase, is taking the samples
in: the `read()` calls that copy them out of the kernel buffer and the
SEQ check. The frames themselves now cost about 1%.

Knob-to-screen delay: not filmed (dropped 2026-12-20). From the parts it
should be about one sweep plus one 16.7 ms refresh on the HDMI monitor
(F), and one 33 ms web frame plus the network and the browser on the
page; neither was measured.

## C1 results

**Result (2026-12-19):** streaming works at 10 and 100 kHz with no lost
sample. The 10-minute run at 10 kHz (the done-criterion) is still running.
`dmesg`:

```
ltc2308-ctrl ff200040.adc: stream v1.0, 1024-word FIFO, IRQ 50
ltc2308-ctrl ff200040.adc: LTC2308 controller v1.0, 10000 Hz, IRQ 49
```

What was built:

| File | What |
|---|---|
| `hw/ip/common/rtl/sync_fifo.v`, `tb/tb_sync_fifo.v` | 1024 × 32 single-clock FIFO and its testbench |
| `hw/ip/ltc2308/rtl/adc_stream.v`, `adc_stream_hw.tcl` | sequence counter, FIFO, C1 registers; Platform Designer component |
| `hw/ip/ltc2308/tb/tb_adc_stream.v`, `tb_adc_stream_bus.v` | the block alone, then with the controller and chip model |
| `hw/adc/` | `adc_stream` at 0x80 on `f2h_irq0[1]`; second `reg` and interrupt in `adc.dtso` |
| `drivers/ltc2308/ltc2308_ctrl.c` | IIO buffer, threaded handler that drains the FIFO, `pattern` parameter |
| `sw/seqcheck/seqcheck.c` | reads `/dev/iio:deviceN`, checks every SEQ, prints CPU load |

### How to run it

On the build machine:

```
make fpga FPGA_DESIGN=adc        # -> out/fpga/adc.rbf
make dtbs                        # -> out/overlays/adc.dtbo
make modules                     # -> out/modules/ltc2308_ctrl.ko
make sw                          # -> out/sw/seqcheck
scp out/fpga/adc.rbf out/overlays/adc.dtbo out/modules/ltc2308_ctrl.ko \
    out/sw/seqcheck sw/seqcheck/rate-sweep.sh de10@<board>:
```

On the board, install `adc.rbf` and `adc.dtbo` as in
[milestone B, section E](milestone-b.md#e-load-hwadc-and-test), then:

```
sudo de10-overlay remove base
sudo de10-overlay apply adc
sudo insmod ltc2308_ctrl.ko                # add pattern=1 for PATTERN mode
dmesg | grep ltc2308
sudo ./seqcheck -p -r 100000 -t 10         # PATTERN, 100 kHz, 10 s
sudo ./seqcheck -r 10000 -t 10             # ADC data, 10 kHz, 10 s
sudo ./seqcheck -q -r 10000 -t 600         # the 10-minute run
```

The driver is loaded by hand: the current board image has no copy in
`updates/` until it is reflashed with `make image`. The `pattern`
parameter can also be changed while loaded, through
`/sys/module/ltc2308_ctrl/parameters/pattern`; it takes effect at the
next buffer start.

### Measurements

| Run | Rate | Time | Samples | Gaps | Other |
|---|---|---|---|---|---|
| PATTERN, first driver | 100 kHz | 10 s | 999 898 | 0 | 0 wrong values; CPU about 4.5% busy (3.5–5.5% per second) |
| ADC, first driver | 10 kHz | 10 s | 99 866 | 0 | CPU about 0% |
| First driver, stopped by hand | 10 kHz | 130 s | 1 299 493 | 0 | |
| PATTERN, fixed driver | 100 kHz | 10 s | 1 000 388 (493 read after stopping) | 0 | driver: 1 000 388 pushed; 0 overflows |
| ADC, fixed driver | 10 kHz | 10 s | 100 352 (486 read after stopping) | 0 | driver: 100 352 pushed; 0 overflows |
| ADC, fixed driver (done-criterion) | 10 kHz | 600 s | 6 000 128 (485 read after stopping) | 0 | driver: 6 000 128 pushed; 0 overflows; 0 invalid |

### What went wrong: the stop count

The first driver printed a "stream stopped" count 21 and 26 samples
lower than `seqcheck` had read. Its `predisable` printed the count while
a threaded-interrupt drain was still pushing samples. Worse than a wrong
count: `iio_push_to_buffers()` walks the buffer list without a lock,
and the IIO core unlinks and frees the buffer after `predisable`, so a
late push could touch freed memory.

Fix: `predisable` writes CTRL = 0, then calls `synchronize_irq()`, then
prints. `seqcheck` now also reads what is left in the kernel buffer after
stopping. After the fix the driver's count and `seqcheck`'s match
exactly (the two "fixed driver" rows above).

## Risks

| Risk | What happens | Guard |
|---|---|---|
| DMA writes to the wrong address | Kernel memory corrupted, crash | Address wraps inside the ring in hardware; PATTERN test before real data; the driver enables DMA only after BASE and SIZE are set |
| Interrupt before data | Rare stale samples, hard to see | Write responses counted before THR (choice 7); sequence check catches it |
| Driver unloaded while DMA runs | FPGA writes into freed memory | Stop and wait for idle before `dma_free_coherent`; overlay removal tested mid-stream |
| CPU falls behind | Lost samples | RPTR stops the FPGA, OVF tells the driver; never silent |
| Lightweight bridge reads slow in C1 | C1 can't reach 10 ksps | Unlikely at 10 ksps; measured in C2 anyway |

## Open questions

None. The three from the draft were decided in C0: PATTERN stays
(choice 10), 4 KiB blocks (choice 3), one WebSocket client (choice 11).
