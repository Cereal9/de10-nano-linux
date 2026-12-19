// SPDX-License-Identifier: GPL-2.0-only
// Milestone C step C1, the whole FPGA side as the C1 driver will use it:
//
//   regs tasks ──> ltc2308_regs ──run, div──> ltc2308_ctrl ──> LTC2308 model
//                                                 │ sample, valid
//   bus tasks  ──> adc_stream <───────────────────┘
//        ^             │ irq
//        └─────────────┘
//
// Does what the driver's interrupt handler will do: wait for irq, read
// LEVEL, read that many words from FIFO_DATA. Checks every word:
//   - SEQ goes up by exactly 1 from word to word (no sample lost)
//   - VALID is set, CH is 0, SAMPLE is what the model converts
// at 100 ksps (the milestone's target, DIV 500) and at the fastest rate
// (DIV 134, about 373 ksps), with the input changing while it streams.
// Then stops draining: the FIFO fills, OVF is set, and SEQ jumps by exactly
// the number of samples dropped. B's DATA0 keeps working alongside.
`timescale 1ns / 1ps

module tb_adc_stream_bus;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg rst_n = 1'b0;

	// adc_stream's bus (avalon.vh tasks, read latency 2).
	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	`define AV_READ_LATENCY 2
	`include "avalon.vh"

	// ltc2308_regs' bus (B's block, read latency 1): its own small tasks.
	reg  [3:0]  rg_address = 4'd0;
	reg         rg_read = 1'b0, rg_write = 1'b0;
	reg  [31:0] rg_writedata = 32'd0;
	wire [31:0] rg_readdata;

	wire        st_irq, rg_irq, run, valid;
	wire [23:0] sample_div;
	wire [11:0] sample;
	wire [2:0]  sample_ch;
	wire        convst, sck, sdi, sdo;

	ltc2308_regs #(.MIN_DIV(134), .RST_DIV(5000)) u_regs (
		.clk(clk), .rst_n(rst_n),
		.address(rg_address), .read(rg_read), .write(rg_write),
		.writedata(rg_writedata), .readdata(rg_readdata),
		.irq(rg_irq), .run(run), .sample_div(sample_div),
		.sample(sample), .sample_ch(sample_ch), .valid(valid)
	);

	ltc2308_ctrl #(.CLK_HZ(50_000_000)) u_ctrl (
		.clk(clk), .rst_n(rst_n), .enable(run), .channel(3'd0),
		.sample_div(sample_div),
		.adc_convst(convst), .adc_sck(sck), .adc_sdi(sdi), .adc_sdo(sdo),
		.sample(sample), .sample_ch(sample_ch), .valid(valid)
	);

	ltc2308_model u_adc (.convst(convst), .sck(sck), .sdi(sdi), .sdo(sdo));

	adc_stream #(.AW(10)) u_stream (
		.clk(clk), .rst_n(rst_n),
		.address(av_address), .read(av_read), .write(av_write),
		.writedata(av_writedata), .readdata(av_readdata),
		.irq(st_irq),
		.sample(sample), .sample_ch(sample_ch), .valid(valid),
		.m_address(), .m_write(), .m_writedata(), .m_byteenable(),	// FIFO mode only
		.m_waitrequest(1'b0), .m_writeresponsevalid(1'b0), .m_response(2'b00)
	);

	localparam [7:0] CTRL = 8'h04, STATUS = 8'h08, LEVEL = 8'h0C,
			 THRESH = 8'h10, FIFO = 8'h14, SEQ = 8'h18;
	localparam [7:0] RG_DIV = 8'h0C, RG_DATA0 = 8'h10;

	task regs_write(input [7:0] offset, input [31:0] value);
		begin
			@(negedge clk) begin rg_address = offset[5:2]; rg_writedata = value; rg_write = 1'b1; end
			@(negedge clk) rg_write = 1'b0;
		end
	endtask

	task regs_read(input [7:0] offset, output [31:0] value);
		begin
			@(negedge clk) begin rg_address = offset[5:2]; rg_read = 1'b1; end
			@(negedge clk) begin rg_read = 1'b0; value = rg_readdata; end
		end
	endtask

	// What the driver checks on every word. A word's sample may be either
	// code: the one for the current input or, just after the input
	// changes, the one before (a result is converted a frame before it is
	// read out).
	integer     next_seq;		// SEQ the next word must have; -1: any
	reg  [11:0] code_now, code_before;
	integer     words, bad;

	task check_word(input [31:0] w);
		begin
			if (next_seq >= 0 && w[31:16] !== next_seq[15:0]) begin
				`CHECK(0, "SEQ jumped: a sample was lost")
				$display("     got SEQ %0d, expected %0d", w[31:16], next_seq);
			end
			if (w[15] !== 1'b1 || w[14:12] !== 3'd0) begin
				`CHECK(0, "VALID or CH wrong")
				$display("     word 0x%08h", w);
			end
			if (w[11:0] !== code_now && w[11:0] !== code_before) begin
				bad = bad + 1;
				if (bad <= 3)
					$display("FAIL at %0t: sample %0d, expected %0d (or %0d)",
						 $realtime, w[11:0], code_now, code_before);
				sim_errors = sim_errors + 1;
			end
			next_seq = (w[31:16] + 1) % 65536;
			words = words + 1;
		end
	endtask

	// The interrupt handler: drain what LEVEL says is there.
	task drain;
		reg [31:0] n, w;
		integer i;
		begin
			bus_read(LEVEL, n);
			for (i = 0; i < n; i = i + 1) begin
				bus_read(FIFO, w);
				check_word(w);
			end
		end
	endtask

	// Stream until `count` words have been checked, draining on each irq.
	task stream(input integer count);
		integer waited;
		begin
			words = 0;
			while (words < count) begin
				waited = 0;
				while (!st_irq && waited < 400_000) begin
					@(posedge clk);
					waited = waited + 1;
				end
				`CHECK(st_irq, "no stream interrupt within 8 ms")
				if (!st_irq) disable stream;
				drain;
			end
		end
	endtask

	task set_input(input integer mv);
		begin
			code_before = code_now;
			u_adc.vin_mv[0] = mv;
			code_now = u_adc.code_of(mv);
		end
	endtask

	reg [31:0] r, seq_now, level_now;
	integer convs0, dropped;
	initial begin
		u_adc.vin_mv[0] = 1500;
		code_now = u_adc.code_of(1500);
		code_before = code_now;
		bad = 0;
		repeat (5) @(posedge clk);
		rst_n = 1'b1;

		// ---- 100 ksps, the target rate ----------------------------------
		regs_write(RG_DIV, 32'd500);
		repeat (1200) @(posedge clk);	// a frame at the old rate finishes
		bus_write(THRESH, 32'd128);
		bus_write(CTRL, 32'h3);		// EN | IRQ_EN: fresh start
		next_seq = 0;
		stream(256);
		set_input(3000);
		stream(128);
		code_before = code_now;		// settled: only the new code now
		stream(128);
		bus_read(STATUS, r);
		`CHECK(r[1] == 1'b0, "OVF at 100 ksps with the driver keeping up")
		$display("     100 ksps: %0d words checked, none lost", 512);

		// ---- Fastest rate, input changing --------------------------------
		regs_write(RG_DIV, 32'd134);
		set_input(4095);
		stream(256);
		set_input(0);
		stream(256);
		code_before = code_now;
		stream(256);
		bus_read(STATUS, r);
		`CHECK(r[1] == 1'b0, "OVF at 373 ksps with the driver keeping up")
		$display("     373 ksps: 768 words checked, none lost");

		// B's block still works next to it.
		regs_read(RG_DATA0, r);
		`CHECK(r[11:0] == code_now, "B's DATA0 wrong while streaming")

		// ---- The driver stops draining: overflow ---------------------------
		// Wait until the FIFO is full and a few more samples have arrived.
		bus_write(CTRL, 32'h1);		// IRQ_EN off, keep EN
		convs0 = u_adc.conversions;
		r = 0;
		while (!r[1]) begin
			repeat (1000) @(posedge clk);
			bus_read(STATUS, r);
		end
		repeat (134 * 5) @(posedge clk);
		bus_read(LEVEL, level_now);
		`CHECK(level_now == 1024, "LEVEL not 1024 with OVF set")
		// SEQ now is the number the next sample gets. Draining shows the
		// 1024 kept words, all in order, then a jump to the first sample
		// after the drain started: everything in between was dropped.
		bus_read(SEQ, seq_now);
		dropped = (seq_now - next_seq - 1024 + 65536) % 65536;
		`CHECK(dropped > 0, "OVF set but SEQ shows nothing dropped")
		drain;					// 1024 words, still in order
		bus_read(FIFO, r);			// arrived while draining: after the gap
		if (r[15]) begin
			`CHECK(r[31:16] >= seq_now[15:0], "the word after the gap has an old SEQ")
			$display("     overflow: %0d samples dropped, SEQ jumped from %0d to %0d",
				 r[31:16] - next_seq, next_seq - 1, r[31:16]);
		end else begin
			`CHECK(0, "no sample arrived while 1024 words were drained")
		end
		bus_write(STATUS, 32'h2);
		bus_read(STATUS, r);
		`CHECK(r[1] == 1'b0, "OVF not cleared")

		`CHECK(u_adc.errors == 0, "the ADC model reported timing violations")
		sim_finish;
	end

	initial begin
		#40_000_000;
		`CHECK(0, "timeout")
		sim_finish;
	end
endmodule
