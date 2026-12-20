# LTC2308 ADC controller

Reads the DE10-Nano's on-board LTC2308 (12-bit, 8-channel, 0–4.096 V) over
its SPI-style interface and outputs one sample per period with a `valid`
strobe (milestone B step 2), plus the register block and interrupt that
Linux uses (step 4). See `docs/milestone-b.md`.

## Theory

The LTC2308 converts when CONVST rises, takes up to 1.6 µs, then shifts the
12-bit result out on SDO, MSB first, one bit per SCK pulse. During the
first 6 pulses the FPGA sends a 6-bit word on SDI that picks the channel
for the **next** conversion (pipelining), so each result belongs to the
channel sent one frame earlier. Both sides sample on SCK rising edges and
change their output on falling edges (SPI mode 0).

The controller runs entirely on the 50 MHz clock. SCK is a register output
toggled every 2 cycles (12.5 MHz), not a clock inside the FPGA: one clock
domain, and Quartus can time every path.

## Blocks

Built bottom-up: each block has its own testbench, and the top file only
wires them together. Listed so that each block comes after what it uses.

| # | Module | Where | What it is | Builds on |
|:--|:-------|:------|:-----------|:----------|
| 1 | `tick_gen_var` | `hw/ip/common/rtl/` | Counter that pulses `tick` every `div` cycles, `div` an input: the sample rate (step 4; was `tick_gen`, a fixed N) | — |
| 2 | `sck_gen` | `hw/ip/common/rtl/` | Makes SCK (clk/4) and `rise`/`fall` enables for the shift registers | — |
| 3 | `sipo_reg` | `hw/ip/common/rtl/` | Serial-in, parallel-out shift register: SDO bits → 12-bit word | — |
| 4 | `piso_reg` | `hw/ip/common/rtl/` | Parallel-load, serial-out shift register: channel word → SDI | — |
| 5 | `hold_reg` | `hw/ip/common/rtl/` | Output register with `valid`: holds the last result | — |
| 6 | `ltc2308_fsm` | `rtl/` | Sequencer: when to pulse CONVST, wait, run SCK, publish | 2 (tested with it) |
| 7 | `ltc2308_ctrl` | `rtl/` | Top level: instantiates 1–6 and wires them | 1–6 |
| 8 | `ltc2308_regs` | `rtl/` | Register block for Linux: Avalon-MM slave, `irq`, and a conduit to 7's `enable`, `sample_div` and outputs. A Platform Designer component (`ltc2308_regs_hw.tcl`) | 7 (beside it, not inside) |
| 9 | `sync_fifo` | `hw/ip/common/rtl/` | Single-clock FIFO, 1024 × 32 in block RAM, with `level`, `full`, `empty` (milestone C, C1) | — |
| 10 | `dma_writer` | `hw/ip/common/rtl/` | DMA write master (milestone C, C3): pops FIFO words and writes them into a ring buffer in DDR through the FPGA-to-HPS bridge; WPTR and the block interrupt move only on write responses | 9 (its FIFO) |
| 11 | `adc_stream` | `rtl/` | Keeps every sample: sequence counter, FIFO, and two ways out (`docs/milestone-c.md`). FIFO mode (C1): the CPU reads FIFO_DATA, `irq` when the FIFO reaches THRESH. DMA mode (C3): instantiates 10, whose Avalon-MM write master `m0` goes to the FPGA-to-HPS bridge, `irq` per block landed. Avalon-MM slave with read latency 2. Testbenches `tb_adc_stream` (registers, FIFO mode), `tb_adc_stream_bus` (with 7 and the chip model), `tb_adc_stream_dma` (DMA mode against a memory model) | 7 (beside it, like 8), 9, 10 |

Used next to it in `hw/adc` (milestone B step 3): `reset_sync` (power-on
reset, released on a clock edge) and `bar_graph` (12-bit value as 8 LEDs),
both in `hw/ip/common/rtl/`.

```
tick_gen_var ─tick─> ltc2308_fsm ──convst──────────────────────> CONVST
                         │  ──sck_run──> sck_gen ──sck───────────> SCK
                         │                 │rise   │fall
                         │  ──word──> piso_reg <───┘ ────────────> SDI
                         │                 │
 SDO ──────────────────────────────> sipo_reg <── rise
                         │                 │ data[11:0]
                         └──publish──> hold_reg ──> sample, sample_ch, valid
                                                              │
   HPS (LW bridge) <── Avalon-MM, irq ──> ltc2308_regs <──────┘
                                              │ run, sample_div
                                              └──> enable, sample_div of the above
```

### Figure 1: RTL Viewer

![Quartus RTL Viewer of ltc2308_ctrl: the six blocks and their wiring](doc/rtl-viewer.png)

Quartus's drawing of `ltc2308_ctrl.v` after synthesis
(`make hdl-view BLOCK=ltc2308_ctrl`, then Tools > Netlist Viewers > RTL
Viewer). Each green box is one instance from the table above, and thick
lines are buses. `hold_reg` stores `{ch_conv, data}` as one 15-bit word;
the taps `11:0` and `14:12` split it back into `sample` and `sample_ch`.

### Figure 2: State Machine Viewer

![Quartus State Machine Viewer of ltc2308_fsm: five states and transition table](doc/state-machine.png)

The sequencer's states, as Quartus extracted them from `ltc2308_fsm.v`
(Tools > Netlist Viewers > State Machine Viewer):

```
IDLE ──tick──> CONVST ──cnt = 2──> CONV ──cnt = 82──> SHIFT ──12 SCK pulses──> DONE ──> IDLE
```

- The loop on each state means "stay here this clock", for example while
  `cnt` counts.
- The arcs back to IDLE are reset: every state returns to IDLE while
  `rst_n` is low.
- The table writes each condition as bits of `cnt`. Row 5,
  `CONVST → CONV`, is `cnt = 0000 0010` = 2 (`CONVST_CYCLES`: 40 ns of
  CONVST high). Row 2, `CONV → SHIFT`, is `cnt = 0101 0010` = 82
  (`CONV_CYCLES`: the 1.6 µs maximum tCONV plus 2 cycles of margin).

## Procedure

| Step | Command |
|:-----|:--------|
| Run every testbench | `make sim` |
| Build the `hw/adc` design | `make fpga FPGA_DESIGN=adc` |
| Waveform of one testbench (layout preloaded) | `make wave TB=tb_sipo_reg` |
| Lint | `make hdl-lint` |
| RTL / State Machine Viewer of one block | `make hdl-view BLOCK=sipo_reg` |

Testbenches: `tb_tick_gen`, `tb_tick_gen_var`, `tb_sck_gen`, `tb_sipo_reg`, `tb_piso_reg`,
`tb_hold_reg`, `tb_reset_sync`, `tb_bar_graph` (in `hw/ip/common/tb/`),
`tb_ltc2308_fsm`, `tb_ltc2308_ctrl`, which runs the whole controller
against `tb/ltc2308_model.v` (a model of the chip that reports every
datasheet timing violation), and `tb_adc_bar`, the `hw/adc` data path from
power-on reset to LEDs while the pot is swept from 0 to 5 V and back.
Step 4 adds `tb_ltc2308_regs` (the register block alone, driven by bus
tasks from `hw/sim/avalon.vh`) and `tb_ltc2308_bus` (registers +
controller + chip model, read the way the driver reads, at 10 kHz and at
the 134-cycle minimum period).

## Results

- `make sim`: all testbenches pass; `make hdl-lint`: clean.
- Quartus Analysis & Synthesis (Cyclone V 5CSEBA6U23I7): 0 errors,
  80 registers, `ltc2308_fsm:u_fsm|state` recognised as a state machine.
- Mutation check of the top: swapping SDI to change on SCK rises, reporting
  the requested instead of the converted channel, or ignoring `enable` all
  make `tb_ltc2308_ctrl` fail. Sampling SDO on SCK falls passes in
  simulation (the chip holds the old bit >= 4 ns, thDO) but has far less
  margin on the board, so the design samples on rises.
- Independent check of the model: Terasic's own controller (DE10-Nano
  system CD, run unmodified) reads all 8 channels back exactly through
  `ltc2308_model.v` with no timing violations. Testbench and how to run
  it: `xcheck/`.
- `hw/adc` full compile (`make fpga FPGA_DESIGN=adc`): fit, assembly and
  timing analysis pass. ADC pins in all four corners: clk to pin
  <= 9.0 ns, SDO pin to register <= 2.2 ns, so the SDO round trip is about
  26 ns of the 40 ns window. All four ADC registers sit in the I/O cells.
- On the board (2026-12-13): `hw/adc` loaded through `de10-overlay`; the
  LED bar follows the pot on ADC_IN0. See `docs/milestone-b.md`.
- Step 4 mutation checks: `irq` ignoring `IRQ_EN`, no `DIV` clamp, and a
  `STATUS` clear that wins over a new sample each make `tb_ltc2308_regs`
  fail; allowing a `DIV` shorter than a frame makes `tb_ltc2308_bus` fail
  its rate check; an `==` wrap in `tick_gen_var` makes `tb_tick_gen_var`
  fail. `tb_ltc2308_bus`: 20 conversions in 2 ms at `DIV` 5000, 100 in
  13 400 cycles at `DIV` 134, no model timing violations.
