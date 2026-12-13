// SPDX-License-Identifier: GPL-2.0-only
// Tests ltc2308_fsm on its own (no ADC model): tick is driven by hand and a
// real sck_gen provides the SCK strobes. Checks, per frame:
//   - CONVST is high for exactly 2 cycles
//   - SCK starts no earlier than 1.6 us after CONVST rose, and 12 pulses run
//   - word_load is one cycle and cfg_word is the Table 1 word for `channel`
//   - publish is one cycle, never on the first frame after reset/enable,
//     and ch_conv is the channel sent in the PREVIOUS frame
`timescale 1ns / 1ps

module tb_ltc2308_fsm;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg        rst_n = 1'b0, enable = 1'b0, tick = 1'b0;
	reg  [2:0] channel = 3'd0;
	wire       convst, sck_run, word_load, publish;
	wire [5:0] cfg_word;
	wire [2:0] ch_conv;
	wire       sck, sck_rise, sck_fall;

	ltc2308_fsm dut (
		.clk(clk), .rst_n(rst_n), .enable(enable), .channel(channel),
		.tick(tick), .sck_fall(sck_fall),
		.adc_convst(convst), .sck_run(sck_run), .word_load(word_load),
		.cfg_word(cfg_word), .publish(publish), .ch_conv(ch_conv)
	);

	sck_gen #(.HALF(2)) u_sck (.clk(clk), .rst_n(rst_n), .run(sck_run),
				   .sck(sck), .rise(sck_rise), .fall(sck_fall));

	// ---- Per-frame measurements ----------------------------------------
	integer cycle = 0, convst_rise = 0, convst_len = 0, rises = 0;
	integer loads = 0, publishes = 0;
	reg     convst_d = 0, sck_d = 0;
	always @(posedge clk) begin
		cycle    <= cycle + 1;
		convst_d <= convst;
		sck_d    <= sck;
		if (convst && !convst_d) begin
			convst_rise = cycle;
			convst_len  = 0;
			rises       = 0;
		end
		if (convst)
			convst_len = convst_len + 1;
		if (!convst && convst_d)
			`CHECK(convst_len == 2, "CONVST not high for 2 cycles")
		if (sck && !sck_d) begin
			rises = rises + 1;
			`CHECK((cycle - convst_rise) * 20 >= 1600, "SCK before tCONV max (1.6 us)")
		end
		if (word_load) begin
			loads = loads + 1;
			`CHECK(cfg_word == {1'b1, channel[0], channel[2], channel[1], 2'b10},
			       "cfg_word is not the Table 1 word for channel")
		end
		if (publish)
			publishes = publishes + 1;
	end

	// One frame: tick, then wait for the FSM to go back to idle.
	task frame;
		begin
			@(negedge clk) tick = 1'b1;
			@(negedge clk) tick = 1'b0;
			repeat (150) @(negedge clk);
			`CHECK(rises == 12, "not 12 SCK pulses in the frame")
		end
	endtask

	integer p0;
	initial begin
		repeat (3) @(posedge clk);
		rst_n = 1'b1; enable = 1'b1;

		// Frame 1 after reset: word sent, nothing published.
		channel = 3'd5;
		frame;
		`CHECK(publishes == 0, "published the first frame after reset")
		`CHECK(loads == 1, "word_load not once per frame")

		// Frame 2: result belongs to channel 5 (sent in frame 1).
		channel = 3'd2;
		p0 = publishes;
		frame;
		`CHECK(publishes == p0 + 1, "frame 2 not published")
		`CHECK(ch_conv == 3'd5, "ch_conv is not the channel sent last frame")

		// Frame 3: channel 2.
		channel = 3'd7;
		frame;
		`CHECK(ch_conv == 3'd2, "ch_conv did not follow the pipeline")

		// Pause and re-enable: first frame dropped again.
		enable = 1'b0;
		repeat (5) @(negedge clk);
		enable = 1'b1;
		p0 = publishes;
		frame;
		`CHECK(publishes == p0, "published the first frame after re-enable")
		frame;
		`CHECK(publishes == p0 + 1, "not publishing after re-enable")
		sim_finish;
	end

	// publish is a one-cycle strobe.
	reg publish_d = 0, load_d = 0;
	always @(posedge clk) begin
		publish_d <= publish;
		load_d    <= word_load;
		if (publish && publish_d) `CHECK(0, "publish longer than one cycle")
		if (word_load && load_d)  `CHECK(0, "word_load longer than one cycle")
	end
endmodule
