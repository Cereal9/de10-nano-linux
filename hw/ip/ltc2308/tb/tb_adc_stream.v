// SPDX-License-Identifier: GPL-2.0-only
// Tests adc_stream on its own: samples are injected on `valid` by the
// testbench instead of coming from ltc2308_ctrl, and a small FIFO (16 words)
// makes full and overflow quick to reach. Checks, over the bus:
//   - ID and reset values; nothing is stored while EN is 0
//   - words come out in order, with SEQ, VALID, CH and SAMPLE right
//   - LEVEL, THR and the interrupt follow the FIFO; THRESH is clamped
//   - reading an empty FIFO returns 0
//   - a full FIFO drops samples, sets OVF, and SEQ jumps by the number lost
//   - PATTERN mode, a fresh start (EN 0 -> 1), and back-to-back FIFO reads
//     with read latency 2
//   - the C3 registers in FIFO mode: DMA_BASE/SIZE/BLOCK/RPTR read back with
//     bits [1:0] clear, take writes only while EN is 0, WPTR is read-only,
//     CTRL.DMA only changes while EN is 0, STATUS.IDLE is 1, and the write
//     master never writes
//   - DMA mode with no ring (SIZE 0): FIFO_DATA reads return 0 and pop
//     nothing, the FIFO fills and OVF is set
// DMA mode with a ring and a memory model is tb_adc_stream_dma.
`timescale 1ns / 1ps

module tb_adc_stream;
	`include "sim.vh"

	localparam integer AW = 4, DEPTH = 1 << AW;

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg         rst_n = 1'b0;
	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	wire        irq;
	reg  [11:0] sample = 12'd0;
	reg  [2:0]  sample_ch = 3'd0;
	reg         valid = 1'b0;

	// The write master: nothing answers. It must never write here, since
	// no test gives it a ring (SIZE stays 0 whenever DMA is set).
	wire [31:0] m_address, m_writedata;
	wire        m_write;
	wire [3:0]  m_byteenable;
	always @(posedge clk)
		if (rst_n && m_write !== 1'b0)
			`CHECK(0, "write master wrote with no ring")

	`define AV_READ_LATENCY 2
	`include "avalon.vh"

	adc_stream #(.AW(AW)) dut (
		.clk(clk), .rst_n(rst_n),
		.address(av_address), .read(av_read), .write(av_write),
		.writedata(av_writedata), .readdata(av_readdata),
		.irq(irq),
		.sample(sample), .sample_ch(sample_ch), .valid(valid),
		.m_address(m_address), .m_write(m_write), .m_writedata(m_writedata),
		.m_byteenable(m_byteenable), .m_waitrequest(1'b0),
		.m_writeresponsevalid(1'b0), .m_response(2'b00)
	);

	localparam [7:0] ID = 8'h00, CTRL = 8'h04, STATUS = 8'h08, LEVEL = 8'h0C,
			 THRESH = 8'h10, FIFO = 8'h14, SEQ = 8'h18, DMA_BASE = 8'h20,
			 DMA_SIZE = 8'h24, DMA_BLOCK = 8'h28, DMA_WPTR = 8'h2C,
			 DMA_RPTR = 8'h30;
	localparam [31:0] EN = 32'h1, IRQ_EN = 32'h2, DMA = 32'h4, PATTERN = 32'h8;
	// STATUS.IDLE (bit 3): always 1 here, the master never has a write out.
	localparam [31:0] IDLE = 32'h8;

	// One sample from the "controller": valid for one cycle.
	task push(input [2:0] ch, input [11:0] value);
		begin
			@(negedge clk) begin sample_ch = ch; sample = value; valid = 1'b1; end
			@(negedge clk) valid = 1'b0;
		end
	endtask

	task expect_reg(input [7:0] off, input [31:0] want, input [8*48-1:0] what);
		reg [31:0] r;
		begin
			bus_read(off, r);
			if (r !== want) begin
				`CHECK(0, what)
				$display("     offset 0x%02h: read 0x%08h, expected 0x%08h", off, r, want);
			end
		end
	endtask

	// Pop one word and check every field.
	task expect_word(input [15:0] seq, input [2:0] ch, input [11:0] value);
		expect_reg(FIFO, {seq, 1'b1, ch, value}, "FIFO word");
	endtask

	reg  [31:0] r, got [0:3];
	integer i;
	initial begin
		repeat (3) @(posedge clk);
		rst_n = 1'b1;

		// ---- Reset values; nothing stored while EN is 0 ---------------
		expect_reg(ID, 32'h5354_0101, "ID");
		expect_reg(CTRL, 0, "CTRL reset");
		expect_reg(STATUS, IDLE, "STATUS reset (IDLE only)");
		expect_reg(LEVEL, 0, "LEVEL reset");
		expect_reg(THRESH, DEPTH / 2, "THRESH reset (half the FIFO)");
		expect_reg(SEQ, 0, "SEQ reset");
		expect_reg(DMA_BASE, 0, "DMA_BASE reset");
		expect_reg(DMA_SIZE, 0, "DMA_SIZE reset");
		expect_reg(DMA_BLOCK, 0, "DMA_BLOCK reset");
		expect_reg(DMA_WPTR, 0, "DMA_WPTR reset");
		expect_reg(DMA_RPTR, 0, "DMA_RPTR reset");
		push(0, 12'h123);
		expect_reg(LEVEL, 0, "stored a sample while EN was 0");
		expect_reg(SEQ, 0, "SEQ counted while EN was 0");

		// ---- Words come out in order with every field right ------------
		bus_write(CTRL, EN);
		push(0, 12'd100);
		push(3, 12'd4095);
		push(7, 12'd0);
		expect_reg(LEVEL, 3, "LEVEL after 3 samples");
		expect_reg(SEQ, 3, "SEQ after 3 samples");
		expect_word(0, 0, 12'd100);
		expect_word(1, 3, 12'd4095);
		expect_word(2, 7, 12'd0);
		expect_reg(LEVEL, 0, "LEVEL after reading everything");
		expect_reg(FIFO, 0, "reading an empty FIFO must return 0");
		expect_reg(LEVEL, 0, "empty read changed LEVEL");

		// ---- THR and the interrupt --------------------------------------
		bus_write(THRESH, 4);
		expect_reg(THRESH, 4, "THRESH write");
		bus_write(CTRL, EN | IRQ_EN);
		for (i = 0; i < 3; i = i + 1) push(0, i[11:0]);
		`CHECK(!irq, "irq before LEVEL reached THRESH")
		expect_reg(STATUS, IDLE, "THR before LEVEL reached THRESH");
		push(0, 12'd3);
		@(posedge clk) #1;
		`CHECK(irq, "no irq at LEVEL == THRESH")
		expect_reg(STATUS, IDLE | 1, "THR at LEVEL == THRESH");
		bus_write(STATUS, 32'h1);		// THR is live: writing 1 does nothing
		`CHECK(irq, "writing STATUS cleared a live THR")
		expect_word(3, 0, 12'd0);		// draining clears it
		@(posedge clk) #1;
		`CHECK(!irq, "irq still high below THRESH")
		bus_write(CTRL, EN);			// IRQ_EN off masks it
		push(0, 12'd4);
		@(posedge clk) #1;
		`CHECK(!irq, "irq high with IRQ_EN off")
		for (i = 0; i < 4; i = i + 1) bus_read(FIFO, r);

		// THRESH is clamped to 1..DEPTH.
		bus_write(THRESH, 0);
		expect_reg(THRESH, 1, "THRESH 0 not raised to 1");
		bus_write(THRESH, 32'h1_0000);
		expect_reg(THRESH, DEPTH, "THRESH above DEPTH not clamped");

		// ---- Overflow: drop, OVF, SEQ jumps ------------------------------
		// SEQ is 8 here (samples 0..7 stored since EN).
		for (i = 0; i < DEPTH + 3; i = i + 1) push(1, i[11:0]);
		expect_reg(LEVEL, DEPTH, "LEVEL when full");
		expect_reg(STATUS, IDLE | 32'h3, "OVF (and THR) after overflow");
		expect_reg(SEQ, 8 + DEPTH + 3, "SEQ must count dropped samples too");
		for (i = 0; i < DEPTH; i = i + 1) expect_word(8 + i, 1, i[11:0]);
		push(2, 12'd77);
		expect_word(8 + DEPTH + 3, 2, 12'd77);	// the jump: 3 numbers missing
		expect_reg(STATUS, IDLE | 32'h2, "OVF must stay until cleared");
		bus_write(STATUS, 32'h2);
		expect_reg(STATUS, IDLE, "OVF not cleared by writing 1");

		// ---- PATTERN: SAMPLE is SEQ[11:0] --------------------------------
		bus_write(CTRL, EN | PATTERN);
		push(0, 12'hABC);
		push(0, 12'hABC);
		expect_word(8 + DEPTH + 4, 0, 12'(8 + DEPTH + 4));
		expect_word(8 + DEPTH + 5, 0, 12'(8 + DEPTH + 5));

		// ---- Fresh start: EN 0 -> 1 empties the FIFO and restarts SEQ ----
		push(0, 12'd1);
		push(0, 12'd2);
		bus_write(CTRL, 0);
		push(0, 12'd3);				// ignored: EN is 0
		expect_reg(LEVEL, 2, "EN 1 -> 0 must keep what is stored");
		bus_write(CTRL, EN);
		expect_reg(LEVEL, 0, "fresh start did not empty the FIFO");
		expect_reg(SEQ, 0, "fresh start did not restart SEQ");
		push(0, 12'd9);
		expect_word(0, 0, 12'd9);

		// ---- Back-to-back FIFO reads (pipelined, latency 2) --------------
		for (i = 0; i < 4; i = i + 1) push(5, 12'd500 + i[11:0]);
		@(negedge clk) begin av_address = FIFO[5:2]; av_read = 1'b1; end
		@(negedge clk);			// read 2 issued; nothing back yet
		@(negedge clk) got[0] = av_readdata;	// answer to read 1 (2 cycles)
		@(negedge clk) got[1] = av_readdata;
		@(negedge clk) begin got[2] = av_readdata; av_read = 1'b0; end
		@(negedge clk) got[3] = av_readdata;
		for (i = 0; i < 4; i = i + 1)
			`CHECK(got[i] === {16'(1 + i), 1'b1, 3'd5, 12'(500 + i)},
			       "back-to-back FIFO reads out of order or wrong")
		expect_reg(LEVEL, 0, "back-to-back reads did not pop 4 words");

		// ---- C3 registers, in FIFO mode ------------------------------------
		// EN is 1 here: the ring registers ignore writes, RPTR doesn't.
		bus_write(DMA_BASE, 32'h1234_5678);
		bus_write(DMA_SIZE, 32'h4000);
		bus_write(DMA_BLOCK, 32'h400);
		expect_reg(DMA_BASE, 0, "DMA_BASE written while EN was 1");
		expect_reg(DMA_SIZE, 0, "DMA_SIZE written while EN was 1");
		expect_reg(DMA_BLOCK, 0, "DMA_BLOCK written while EN was 1");
		bus_write(DMA_RPTR, 32'h0000_0103);
		expect_reg(DMA_RPTR, 32'h0000_0100, "DMA_RPTR write while EN (bits [1:0] read 0)");
		bus_write(CTRL, EN | DMA);
		expect_reg(CTRL, EN, "CTRL.DMA changed while EN was 1");
		// EN 0: they take writes, with bits [1:0] cleared.
		bus_write(CTRL, 0);
		bus_write(DMA_BASE, 32'h1234_5677);
		bus_write(DMA_SIZE, 32'h0004_0003);
		bus_write(DMA_BLOCK, 32'h0000_1001);
		bus_write(DMA_WPTR, 32'h0000_0040);	// read-only
		expect_reg(DMA_BASE, 32'h1234_5674, "DMA_BASE write");
		expect_reg(DMA_SIZE, 32'h0004_0000, "DMA_SIZE write");
		expect_reg(DMA_BLOCK, 32'h0000_1000, "DMA_BLOCK write");
		expect_reg(DMA_WPTR, 0, "DMA_WPTR took a write");
		expect_reg(8'h1C, 0, "reserved 0x1C not 0");
		expect_reg(8'h34, 0, "reserved 0x34 not 0");
		// A fresh start (in FIFO mode too) sets RPTR to 0.
		bus_write(CTRL, EN);
		expect_reg(DMA_RPTR, 0, "fresh start did not clear DMA_RPTR");

		// ---- DMA mode with no ring: the CPU can't pop ------------------------
		// SIZE 0 means the master never writes (checked by the always
		// block above); the FIFO fills and drops, as with a full ring.
		bus_write(CTRL, 0);
		bus_write(DMA_SIZE, 0);
		bus_write(CTRL, EN | DMA);
		expect_reg(CTRL, EN | DMA, "CTRL.DMA not set with EN");
		for (i = 0; i < 3; i = i + 1) push(0, i[11:0]);
		expect_reg(FIFO, 0, "FIFO_DATA read in DMA mode returned a word");
		expect_reg(LEVEL, 3, "FIFO_DATA read in DMA mode popped");
		expect_reg(STATUS, IDLE, "THR set in DMA mode with no block landed");
		for (i = 0; i < DEPTH; i = i + 1) push(0, i[11:0]);
		expect_reg(STATUS, IDLE | 32'h2, "no OVF with the DMA stuck");
		expect_reg(SEQ, 3 + DEPTH, "SEQ in DMA mode");
		// Back to FIFO mode: the words are still there, in order.
		bus_write(CTRL, 0);			// stops and leaves DMA mode
		expect_reg(CTRL, 0, "CTRL.DMA not cleared by the stop write");
		expect_word(0, 0, 12'd0);
		sim_finish;
	end
endmodule
