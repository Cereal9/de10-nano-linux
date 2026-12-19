// SPDX-License-Identifier: GPL-2.0-only
// adc_stream: keeps every ADC sample in a FIFO and hands them to Linux in
// blocks (milestone C). Sits beside ltc2308_regs, listening to the same
// `sample`/`valid` outputs of ltc2308_ctrl; it never drives the ADC.
//
//   ltc2308_ctrl ─ sample, sample_ch, valid ─┬─> ltc2308_regs   (B: single reads)
//                                            └─> adc_stream     (C: every sample)
//
// Two ways out of the FIFO, chosen by CTRL.DMA:
//   FIFO mode (C1, DMA = 0): the CPU reads FIFO_DATA, one bus read per word.
//   DMA mode  (C3, DMA = 1): dma_writer pops the words itself and writes them
//                            into a ring buffer in DDR through the
//                            FPGA-to-HPS bridge (master m0); the CPU gets an
//                            interrupt per block and reads memory.
//
//   inside adc_stream:
//
//   valid ──> seq counter ──> word = {seq, VALID, ch, sample} ──wr──> sync_fifo
//                                     (or the PATTERN word)              │ q, empty, level
//                                                   ┌────────────────────┴───────────┐
//                                       DMA = 0     v                    DMA = 1     v
//                                  rd <── FIFO_DATA (CPU)          rd <── dma_writer ──m0──> bridge ──> DDR ring
//                                                                         │ block_done, wptr, err, idle
//                                                                         v
//   THR = (level >= THRESH), live (DMA = 0)  or  BLK, a block landed, sticky (DMA = 1)
//                                                                   │
//                                                                   └──> irq (if IRQ_EN)
//
// Sample word (32 bits), the unit everything above this block sees:
//
//   [31:16] SEQ     sequence number: counts every sample while EN is 1,
//                   kept or dropped, so a lost sample shows as a jump
//   [15]    VALID   1 in every stored word. Reading an empty FIFO returns 0,
//                   so software can't mistake "nothing" for a sample
//   [14:12] CH      ADC channel
//   [11:0]  SAMPLE  ADC code, 1 mV per LSB. With CTRL.PATTERN set: SEQ[11:0]
//                   instead, test data that software can predict
//
// Register map (byte offsets; 32-bit registers, 32-bit accesses only):
//
//   0x00 ID        RO  0x5354_0101: "ST", version 1.1 (1.1 adds DMA mode)
//   0x04 CTRL      RW  [0] EN       1: store samples. Writing 1 while it is 0
//                                   is a fresh start: empties the FIFO,
//                                   restarts SEQ at 0, and in DMA mode sets
//                                   WPTR and RPTR to 0. Ignored (EN stays 0)
//                                   while STATUS.IDLE is 0
//                      [1] IRQ_EN   1: STATUS.THR raises the interrupt
//                      [2] DMA      0: FIFO mode, 1: DMA mode. Can't change
//                                   while the stream runs: a write that
//                                   leaves EN at 1 keeps the old mode
//                      [3] PATTERN  1: store SEQ[11:0] instead of the sample
//   0x08 STATUS    [0] THR   R/W1C  FIFO mode: FIFO level >= THRESH (live,
//                                   not latched; writing 1 does nothing).
//                                   DMA mode: a block landed (sticky: set
//                                   each time DMA_BLOCK more bytes have their
//                                   write response, cleared by writing 1)
//                  [1] OVF   R/W1C  a sample was dropped because the FIFO was
//                                   full. Stays set until software writes 1
//                  [2] ERR   RO     a DMA write got an error response. Stays
//                                   set until the next fresh start
//                  [3] IDLE  RO     no DMA write issued or waiting for its
//                                   response: safe to free the ring
//   0x0C LEVEL     RO  words in the FIFO, 0 to 1024 (both modes)
//   0x10 THRESH    RW  level that sets THR in FIFO mode, 1 to 1024 (reset
//                      512). Writes outside that range are clamped
//   0x14 FIFO_DATA RO  reading pops the oldest word (0 if the FIFO is empty).
//                      In DMA mode the FIFO belongs to the DMA: reads return
//                      0 and pop nothing
//   0x18 SEQ       RO  [15:0] the sequence number the next sample will get
//   0x20 DMA_BASE  RW  physical address of the ring, bits [1:0] read 0
//   0x24 DMA_SIZE  RW  ring size in bytes, a multiple of DMA_BLOCK; [1:0] 0
//   0x28 DMA_BLOCK RW  bytes per block (per THR in DMA mode); [1:0] 0
//   0x2C DMA_WPTR  RO  offset below which every word has landed in memory
//   0x30 DMA_RPTR  RW  offset the driver has read up to; [1:0] 0
//
// DMA_BASE, DMA_SIZE and DMA_BLOCK only take writes while EN is 0 and
// STATUS.IDLE is 1, so the ring can't move under a running DMA; read them
// back to check. A fresh start in DMA mode sets RPTR to 0 with WPTR.
//
// irq = THR & IRQ_EN, a level, as in ltc2308_regs.
//
// Driver sequence for DMA mode (C4):
//   start: write BASE, SIZE, BLOCK; CTRL = EN | IRQ_EN | DMA
//   block: write STATUS = 1 (clear THR) first, then read WPTR, copy
//          [RPTR, WPTR) from the ring, write RPTR = WPTR. In that order a
//          block that lands while the driver works sets THR again; cleared
//          last, it could be lost with no interrupt
//   stop:  CTRL = 0, then wait for STATUS.IDLE before freeing the ring
//
// Bus timing: read latency 2, one more than ltc2308_regs. A FIFO_DATA read
// pops the FIFO on the first edge, and the popped word only reaches the
// FIFO's output register then; the second edge copies it into readdata.
// Every register uses the same two-stage path so the latency is fixed:
//
//   clk        _/‾\_/‾\_/‾\_/‾\_
//   read       _/‾‾‾\_________     (address held with it)
//   pop, rd_q  _____X(addr) X===   edge 1: FIFO pops; the address is kept
//   readdata   =========X D X==    edge 2: the answer, two cycles after read
//
// Back-to-back reads work: each one moves through the two stages a cycle
// behind the one before.
`timescale 1ns / 1ps
`default_nettype none

module adc_stream #(
	parameter integer AW = 10		// FIFO address bits: 1024 words
) (
	input  wire        clk,
	input  wire        rst_n,		// synchronous reset, active low

	// Avalon-MM slave, read latency 2 (word addresses: 1 = byte offset 0x04)
	input  wire [3:0]  address,
	input  wire        read,
	input  wire        write,
	input  wire [31:0] writedata,
	output reg  [31:0] readdata,

	// Interrupt to the HPS (f2h_irq0[1])
	output wire        irq,

	// From ltc2308_ctrl (exported conduit)
	input  wire [11:0] sample,
	input  wire [2:0]  sample_ch,
	input  wire        valid,

	// Avalon-MM write master m0, to the FPGA-to-HPS bridge (dma_writer)
	output wire [31:0] m_address,		// byte address
	output wire        m_write,
	output wire [31:0] m_writedata,
	output wire [3:0]  m_byteenable,
	input  wire        m_waitrequest,
	input  wire        m_writeresponsevalid,
	input  wire [1:0]  m_response
);
	// ---- Constants --------------------------------------------------------
	localparam [31:0] ID = 32'h5354_0101;
	localparam integer DEPTH = 1 << AW;

	localparam [3:0] A_ID     = 4'h0,	// 0x00
			 A_CTRL   = 4'h1,	// 0x04
			 A_STATUS = 4'h2,	// 0x08
			 A_LEVEL  = 4'h3,	// 0x0C
			 A_THRESH = 4'h4,	// 0x10
			 A_FIFO   = 4'h5,	// 0x14
			 A_SEQ    = 4'h6,	// 0x18
			 A_BASE   = 4'h8,	// 0x20
			 A_SIZE   = 4'h9,	// 0x24
			 A_BLOCK  = 4'hA,	// 0x28
			 A_WPTR   = 4'hB,	// 0x2C
			 A_RPTR   = 4'hC;	// 0x30

	localparam [AW:0] DEPTH_W  = DEPTH[AW:0];
	localparam [AW:0] RST_THR  = DEPTH_W >> 1;	// 512 for 1024 words

	// ---- Registers --------------------------------------------------------
	reg          ctrl_en;
	reg          ctrl_irq_en;
	reg          ctrl_dma;
	reg          ctrl_pattern;
	reg          ovf;
	reg          blk;			// DMA mode THR: a block landed
	reg [AW:0]   thresh;
	reg [15:0]   seq;
	reg [31:2]   dma_base, dma_size, dma_block, dma_rptr;	// [1:0] always 0

	// From dma_writer, declared here because the decoder uses them.
	wire         dma_idle;
	wire [31:0]  dma_wptr;
	wire         dma_block_done;
	wire         dma_err;

	// Write strobes, from the address decoder.
	wire wr_ctrl   = write && (address == A_CTRL);
	wire wr_status = write && (address == A_STATUS);
	wire wr_thresh = write && (address == A_THRESH);
	wire wr_rptr   = write && (address == A_RPTR);

	// EN going from 0 to 1: a fresh start (empty FIFO, SEQ 0, DMA offsets 0).
	// Refused while the DMA still has writes out: their responses would
	// move the new WPTR.
	wire start = wr_ctrl && writedata[0] && !ctrl_en && dma_idle;

	// The ring's shape is fixed while anything could use it.
	wire cfg_ok = !ctrl_en && dma_idle;

	// ---- FIFO -------------------------------------------------------------
	wire [31:0] fifo_q;
	wire [AW:0] level;
	wire        full, empty;
	wire        dma_rd;

	wire        take   = valid && ctrl_en;		// a sample to keep
	wire [11:0] data   = ctrl_pattern ? seq[11:0] : sample;
	wire [31:0] word   = {seq, 1'b1, sample_ch, data};
	// The CPU pops only in FIFO mode, and never while a DMA write holds
	// fifo_q on the bus (m_write: only after a mode change with EN 0).
	wire        pop    = read && (address == A_FIFO) && !empty && !ctrl_dma && !m_write;

	sync_fifo #(.W(32), .AW(AW)) u_fifo (
		.clk   (clk),
		.rst_n (rst_n && !start),
		.wr    (take),
		.d     (word),
		.rd    (pop || dma_rd),		// never both: one needs DMA = 0, the other DMA = 1
		.q     (fifo_q),
		.level (level),
		.full  (full),
		.empty (empty)
	);

	wire thr_fifo = (level >= thresh);
	wire thr      = ctrl_dma ? blk : thr_fifo;

	// ---- DMA write master -------------------------------------------------
	dma_writer u_dma (
		.clk                   (clk),
		.rst_n                 (rst_n),
		.en                    (ctrl_en && ctrl_dma),
		.start                 (start),
		.base                  ({dma_base,  2'b00}),
		.size                  ({dma_size,  2'b00}),
		.block                 ({dma_block, 2'b00}),
		.rptr                  ({dma_rptr,  2'b00}),
		.wptr                  (dma_wptr),
		.block_done            (dma_block_done),
		.err                   (dma_err),
		.idle                  (dma_idle),
		.fifo_empty            (empty),
		.fifo_q                (fifo_q),
		.fifo_rd               (dma_rd),
		.av_address            (m_address),
		.av_write              (m_write),
		.av_writedata          (m_writedata),
		.av_byteenable         (m_byteenable),
		.av_waitrequest        (m_waitrequest),
		.av_writeresponsevalid (m_writeresponsevalid),
		.av_response           (m_response)
	);

	// ---- Control and status -----------------------------------------------
	always @(posedge clk) begin
		if (!rst_n) begin
			ctrl_en      <= 1'b0;
			ctrl_irq_en  <= 1'b0;
			ctrl_dma     <= 1'b0;
			ctrl_pattern <= 1'b0;
			ovf          <= 1'b0;
			blk          <= 1'b0;
			thresh       <= RST_THR;
			seq          <= 16'd0;
			dma_base     <= 30'd0;
			dma_size     <= 30'd0;
			dma_block    <= 30'd0;
			dma_rptr     <= 30'd0;
		end else begin
			if (wr_ctrl) begin
				// EN may rise only on a start (DMA idle); it may
				// always fall.
				ctrl_en      <= writedata[0] && (ctrl_en || start);
				ctrl_irq_en  <= writedata[1];
				ctrl_pattern <= writedata[3];
				if (!(ctrl_en && writedata[0]))	// not mid-stream
					ctrl_dma <= writedata[2];
			end

			// THRESH: clamp to 1..DEPTH (two comparators and a mux).
			if (wr_thresh) begin
				if (writedata[31:0] == 32'd0)
					thresh <= {{AW{1'b0}}, 1'b1};
				else if (writedata[31:0] > DEPTH)
					thresh <= DEPTH_W;
				else
					thresh <= writedata[AW:0];
			end

			// The ring: only while nothing runs (cfg_ok).
			if (write && cfg_ok) begin
				if (address == A_BASE)  dma_base  <= writedata[31:2];
				if (address == A_SIZE)  dma_size  <= writedata[31:2];
				if (address == A_BLOCK) dma_block <= writedata[31:2];
			end

			// RPTR: the driver moves it as it reads; a start resets it
			// with WPTR (the start wins).
			if (start)
				dma_rptr <= 30'd0;
			else if (wr_rptr)
				dma_rptr <= writedata[31:2];

			// SEQ: +1 for every sample while EN, stored or not. Restarts
			// at 0 on a fresh start (the start write wins over a sample
			// arriving on the same edge; that sample is not stored either,
			// since the FIFO is in reset on that edge).
			if (start)
				seq <= 16'd0;
			else if (take)
				seq <= seq + 1'b1;

			// OVF: set by a sample that found the FIFO full; cleared by
			// writing 1. Set wins over clear on the same edge.
			if (take && full)
				ovf <= 1'b1;
			else if (start || (wr_status && writedata[1]))
				ovf <= 1'b0;

			// BLK (DMA mode THR): set by each block_done, cleared by
			// writing 1 to STATUS[0] or by a start. Set wins.
			if (dma_block_done)
				blk <= 1'b1;
			else if (start || (wr_status && writedata[0]))
				blk <= 1'b0;
		end
	end

	// ---- Read path (two stages: read latency 2) ----------------------------
	// Stage 1: remember which register was read. The FIFO pops on this
	// same edge, and whether a word really came out.
	reg       rd_q;
	reg [3:0] rd_addr;
	reg       rd_popped;

	always @(posedge clk) begin
		if (!rst_n) begin
			rd_q      <= 1'b0;
			rd_addr   <= 4'd0;
			rd_popped <= 1'b0;
		end else begin
			rd_q      <= read;
			rd_addr   <= address;
			rd_popped <= pop;
		end
	end

	// Stage 2: the answer. Registers are sampled here, a cycle after the
	// read; nothing software can see changes meaning in that cycle.
	always @(posedge clk) begin
		if (!rst_n) begin
			readdata <= 32'd0;
		end else if (rd_q) begin
			case (rd_addr)
			A_ID:     readdata <= ID;
			A_CTRL:   readdata <= {28'd0, ctrl_pattern, ctrl_dma, ctrl_irq_en, ctrl_en};
			A_STATUS: readdata <= {28'd0, dma_idle, dma_err, ovf, thr};
			A_LEVEL:  readdata <= {{(31-AW){1'b0}}, level};
			A_THRESH: readdata <= {{(31-AW){1'b0}}, thresh};
			A_FIFO:   readdata <= rd_popped ? fifo_q : 32'd0;
			A_SEQ:    readdata <= {16'd0, seq};
			A_BASE:   readdata <= {dma_base,  2'b00};
			A_SIZE:   readdata <= {dma_size,  2'b00};
			A_BLOCK:  readdata <= {dma_block, 2'b00};
			A_WPTR:   readdata <= dma_wptr;
			A_RPTR:   readdata <= {dma_rptr,  2'b00};
			default:  readdata <= 32'd0;	// 0x1C, 0x34-0x3C: reserved
			endcase
		end
	end

	// ---- Outputs ----------------------------------------------------------
	assign irq = thr & ctrl_irq_en;
endmodule

`default_nettype wire
