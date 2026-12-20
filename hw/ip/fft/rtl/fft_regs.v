// SPDX-License-Identifier: GPL-2.0-only
// fft_regs: the FFT's registers on the lightweight bridge (milestone E3),
// and since E4 the DMA that writes spectrum frames into a ring in DDR, the
// way adc_stream writes samples (milestone C).
//
//   top level: fft_stream ── conduit `fft` ──┐ bins, frames, cycles, check, dropped
//                  ^ en, window, pattern, fir │
//                  │                          v
//   inside fft_regs:  CTRL ...   fft_framer ──> dma_writer ──m0──> FPGA-to-HPS bridge ──> DDR ring 2
//                                (FRAME_DIV,     │ block_done, wptr, err, idle
//                                 whole frames)  v
//                                         BLK (sticky) ──> irq (if IRQ_EN), f2h_irq0[4]
//
// Register map (byte offsets; 32-bit registers, 32-bit accesses), at
// 0xFF200140 in hw/adc:
//
//   0x00 ID        RO  0x4646_0101: "FF", version 1.1 (1.1 adds the DMA)
//   0x04 CTRL      RW  [0] EN       1: the FFT runs (0: held in reset,
//                                   counters cleared)
//                      [1] WINDOW   1: Hann, 0: rectangular
//                      [2] PATTERN  1: a 12-bit counter replaces the ADC
//                                   sample (steps on each sample), so
//                                   frames are known: fftref computes them
//                      [3] FIR      1: the 31-tap low-pass in front of the FFT
//                      [4] IRQ_EN   1: STATUS.BLK raises the interrupt
//                      [5] DMA      1: frames go to the ring. Writing 1 while
//                                   it is 0 is a fresh start: empties the
//                                   frame FIFO, sets WPTR, RPTR, SENT, LOST
//                                   to 0, clears BLK, OVF and ERR. Refused
//                                   (stays 0) while STATUS.IDLE is 0. Needs
//                                   EN: a write with EN = 0 clears DMA too,
//                                   so the FFT never stops under a running
//                                   DMA
//                      reset: 0x3 (on, Hann, ADC, no FIR, no DMA)
//   0x08 FRAMES    RO  frames computed since EN
//   0x0C CYCLES    RO  [15:0] clocks of 50 MHz the last frame took
//   0x10 CHECK     RO  the last frame's sum of re + im over its 512 bins,
//                      mod 2^32 (sw/fftref computes the same)
//   0x14 DROPPED   RO  frames the FFT dropped, the engine busy when they
//                      filled
//   0x18 STATUS    [0] BLK   R/W1C  a block landed (sticky: set each time
//                                   DMA_BLOCK more bytes have their write
//                                   response, cleared by writing 1)
//                  [1] OVF   R/W1C  a frame was skipped for lack of room
//                                   (LOST went up). Cleared by writing 1
//                  [2] ERR   RO     a DMA write got an error response;
//                                   cleared by the next fresh start
//                  [3] IDLE  RO     no DMA write issued or waiting for its
//                                   response: safe to free the ring
//   0x1C FRAME_DIV RW  [15:0] one frame in FRAME_DIV goes to the ring (0
//                      acts as 1). Reset 12: about 30 frames/s at the top
//                      sample rate (373 kHz / 1024 / 12)
//   0x20 DMA_BASE  RW  physical address of the ring, bits [1:0] read 0
//   0x24 DMA_SIZE  RW  ring size in bytes, a multiple of DMA_BLOCK; [1:0] 0
//   0x28 DMA_BLOCK RW  bytes per block; 4096 makes one block one frame
//   0x2C DMA_WPTR  RO  offset below which every word has landed in memory
//   0x30 DMA_RPTR  RW  offset the driver has read up to; [1:0] 0
//   0x34 SENT      RO  frames put in the ring since the fresh start
//   0x38 LOST      RO  frames offered (FRAME_DIV) but skipped: no room
//   0x3C               reserved, reads 0
//
// DMA_BASE, DMA_SIZE and DMA_BLOCK only take writes while DMA is 0 and
// STATUS.IDLE is 1, as in adc_stream. Ring word format: see fft_framer.v.
//
// irq = BLK & IRQ_EN, a level.
//
// Driver sequence (E4, the second IIO device):
//   start: CTRL = 0 (FFT and DMA off, counters cleared); write BASE, SIZE,
//          BLOCK, FRAME_DIV; CTRL = EN | DMA | IRQ_EN | the options. The FFT
//          and the DMA start together, so the first frame has tag 0
//   block: write STATUS = 1 (clear BLK) first, then read WPTR, copy
//          [RPTR, WPTR), write RPTR = WPTR (same order as adc_stream)
//   stop:  CTRL with DMA = 0, then wait for STATUS.IDLE before freeing the
//          ring
//
// Bus: read latency 1, no waitrequest.
`timescale 1ns / 1ps
`default_nettype none

module fft_regs (
	input  wire        clk,
	input  wire        rst_n,		// synchronous, active low

	// Avalon-MM slave: 16 words, read latency 1
	input  wire [3:0]  address,
	input  wire        read,
	input  wire        write,
	input  wire [31:0] writedata,
	output reg  [31:0] readdata,

	// Interrupt to the HPS (f2h_irq0[4])
	output wire        irq,

	// To and from fft_stream (exported conduit)
	output wire        en,
	output wire        window,
	output wire        pattern,
	output wire        fir,
	input  wire [31:0] frames,
	input  wire [15:0] cycles,
	input  wire [31:0] check,
	input  wire [31:0] dropped,
	input  wire        bin_valid,
	input  wire [8:0]  bin,
	input  wire [23:0] re,
	input  wire [23:0] im,

	// Avalon-MM write master m0, to the FPGA-to-HPS bridge (dma_writer)
	output wire [31:0] m_address,		// byte address
	output wire        m_write,
	output wire [31:0] m_writedata,
	output wire [3:0]  m_byteenable,
	input  wire        m_waitrequest,
	input  wire        m_writeresponsevalid,
	input  wire [1:0]  m_response
);
	localparam [31:0] ID = 32'h4646_0101;

	localparam [3:0] A_ID      = 4'h0,	// 0x00
			 A_CTRL    = 4'h1,	// 0x04
			 A_FRAMES  = 4'h2,	// 0x08
			 A_CYCLES  = 4'h3,	// 0x0C
			 A_CHECK   = 4'h4,	// 0x10
			 A_DROPPED = 4'h5,	// 0x14
			 A_STATUS  = 4'h6,	// 0x18
			 A_DIV     = 4'h7,	// 0x1C
			 A_BASE    = 4'h8,	// 0x20
			 A_SIZE    = 4'h9,	// 0x24
			 A_BLOCK   = 4'hA,	// 0x28
			 A_WPTR    = 4'hB,	// 0x2C
			 A_RPTR    = 4'hC,	// 0x30
			 A_SENT    = 4'hD,	// 0x34
			 A_LOST    = 4'hE;	// 0x38

	localparam [15:0] RST_DIV = 16'd12;

	// ---- Registers --------------------------------------------------------
	reg  [3:0]  ctrl;			// EN, WINDOW, PATTERN, FIR
	reg         ctrl_irq_en;
	reg         ctrl_dma;
	reg         blk, ovf;
	reg  [15:0] frame_div;
	reg  [31:2] dma_base, dma_size, dma_block, dma_rptr;

	assign en      = ctrl[0];
	assign window  = ctrl[1];
	assign pattern = ctrl[2];
	assign fir     = ctrl[3];

	wire        dma_idle;
	wire [31:0] dma_wptr;
	wire        dma_block_done;
	wire        dma_err;
	wire [31:0] sent, lost;

	wire wr_ctrl   = write && (address == A_CTRL);
	wire wr_status = write && (address == A_STATUS);

	// DMA after this write: asked for, with EN, and either already running
	// or free to start (nothing in flight).
	wire dma_next = writedata[5] && writedata[0] && (ctrl_dma || dma_idle);
	wire start    = wr_ctrl && dma_next && !ctrl_dma;	// a fresh start
	wire cfg_ok   = !ctrl_dma && dma_idle;

	// ---- Frames to words to the ring ----------------------------------------
	wire        fr_rd, fr_empty;
	wire [31:0] fr_q;

	wire        fr_skip;		// LOST goes up: sets OVF

	fft_framer u_framer (
		.clk       (clk),
		.rst_n     (rst_n && !start),
		.en        (ctrl_dma),
		.frame_div (frame_div),
		.bin_valid (bin_valid),
		.bin       (bin),
		.re        (re),
		.im        (im),
		.tag       (frames[7:0]),
		.rd        (fr_rd),
		.q         (fr_q),
		.empty     (fr_empty),
		.sent      (sent),
		.lost      (lost),
		.skip      (fr_skip)
	);

	dma_writer u_dma (
		.clk                   (clk),
		.rst_n                 (rst_n),
		.en                    (ctrl_dma),
		.start                 (start),
		.base                  ({dma_base,  2'b00}),
		.size                  ({dma_size,  2'b00}),
		.block                 ({dma_block, 2'b00}),
		.rptr                  ({dma_rptr,  2'b00}),
		.wptr                  (dma_wptr),
		.block_done            (dma_block_done),
		.err                   (dma_err),
		.idle                  (dma_idle),
		.fifo_empty            (fr_empty),
		.fifo_q                (fr_q),
		.fifo_rd               (fr_rd),
		.av_address            (m_address),
		.av_write              (m_write),
		.av_writedata          (m_writedata),
		.av_byteenable         (m_byteenable),
		.av_waitrequest        (m_waitrequest),
		.av_writeresponsevalid (m_writeresponsevalid),
		.av_response           (m_response)
	);

	// ---- Control and status -------------------------------------------------
	always @(posedge clk) begin
		if (!rst_n) begin
			ctrl        <= 4'b0011;
			ctrl_irq_en <= 1'b0;
			ctrl_dma    <= 1'b0;
			blk         <= 1'b0;
			ovf         <= 1'b0;
			frame_div   <= RST_DIV;
			dma_base    <= 30'd0;
			dma_size    <= 30'd0;
			dma_block   <= 30'd0;
			dma_rptr    <= 30'd0;
		end else begin
			if (wr_ctrl) begin
				ctrl        <= writedata[3:0];
				ctrl_irq_en <= writedata[4];
				ctrl_dma    <= dma_next;
			end

			if (write && address == A_DIV)
				frame_div <= writedata[15:0];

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
			else if (write && address == A_RPTR)
				dma_rptr <= writedata[31:2];

			// BLK: set by each block_done, cleared by writing 1 to
			// STATUS[0] or by a start. Set wins.
			if (dma_block_done)
				blk <= 1'b1;
			else if (start || (wr_status && writedata[0]))
				blk <= 1'b0;

			// OVF: set when a frame is skipped, cleared by writing 1
			// to STATUS[1] or by a start. Set wins.
			if (fr_skip && !start)
				ovf <= 1'b1;
			else if (start || (wr_status && writedata[1]))
				ovf <= 1'b0;
		end
	end

	// ---- Read path (latency 1) ------------------------------------------------
	always @(posedge clk) begin
		if (!rst_n) begin
			readdata <= 32'd0;
		end else begin
			readdata <= 32'd0;
			if (read) begin
				case (address)
				A_ID:      readdata <= ID;
				A_CTRL:    readdata <= {26'd0, ctrl_dma, ctrl_irq_en, ctrl};
				A_FRAMES:  readdata <= frames;
				A_CYCLES:  readdata <= {16'd0, cycles};
				A_CHECK:   readdata <= check;
				A_DROPPED: readdata <= dropped;
				A_STATUS:  readdata <= {28'd0, dma_idle, dma_err, ovf, blk};
				A_DIV:     readdata <= {16'd0, frame_div};
				A_BASE:    readdata <= {dma_base,  2'b00};
				A_SIZE:    readdata <= {dma_size,  2'b00};
				A_BLOCK:   readdata <= {dma_block, 2'b00};
				A_WPTR:    readdata <= dma_wptr;
				A_RPTR:    readdata <= {dma_rptr,  2'b00};
				A_SENT:    readdata <= sent;
				A_LOST:    readdata <= lost;
				default:   readdata <= 32'd0;
				endcase
			end
		end
	end

	assign irq = blk & ctrl_irq_en;
endmodule

`default_nettype wire
