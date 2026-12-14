// SPDX-License-Identifier: GPL-2.0-only
// Tests ltc2308_ctrl (milestone B step 2) against the LTC2308 model.
//
// The model checks every datasheet timing rule on the pins and prints a
// FAIL line for each one broken. This testbench checks the controller's
// outputs:
//   - each `valid` carries exactly the result the chip shifted out for that
//     frame, and the channel that conversion really used
//   - valid is a one-cycle pulse, one per SAMPLE_DIV cycles
//   - the first conversion after reset or re-enable is dropped (never X)
//   - changing `channel` takes effect, with the one-frame pipeline delay
//   - enable = 0 stops conversions
`timescale 1ns / 1ps

module tb_ltc2308_ctrl;
	`include "sim.vh"

	localparam integer SAMPLE_DIV = 200;	// 4 us at 50 MHz: fast sim

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg        rst_n   = 1'b0;
	reg        enable  = 1'b0;
	reg  [2:0] channel = 3'd0;
	wire       convst, sck, sdi, sdo;
	wire [11:0] sample;
	wire [2:0]  sample_ch;
	wire        valid;

	ltc2308_ctrl #(
		.CLK_HZ     (50_000_000)
	) dut (
		.clk        (clk),
		.rst_n      (rst_n),
		.enable     (enable),
		.channel    (channel),
		.sample_div (SAMPLE_DIV[23:0]),
		.adc_convst (convst),
		.adc_sck    (sck),
		.adc_sdi    (sdi),
		.adc_sdo    (sdo),
		.sample     (sample),
		.sample_ch  (sample_ch),
		.valid      (valid)
	);

	ltc2308_model u_adc (
		.convst (convst),
		.sck    (sck),
		.sdi    (sdi),
		.sdo    (sdo)
	);

	// ---- What the chip actually sent in each frame ----------------------
	// Taken from the model when its SDO turns on: the result being read out
	// and the channel it was converted from.
	reg [11:0] chip_result;
	reg [2:0]  chip_channel;
	reg        chip_known = 1'b0;
	always @(posedge u_adc.reading) begin
		chip_result  = u_adc.result;
		chip_channel = u_adc.last_channel;
		chip_known   = (^u_adc.result !== 1'bx);
	end

	// ---- Output checks on every clock ------------------------------------
	integer cycle = 0, valids = 0, last_valid_cycle = 0;
	reg     check_period = 1'b0;
	reg     valid_d = 1'b0;
	always @(posedge clk) begin
		cycle   <= cycle + 1;
		valid_d <= valid;
		if (valid === 1'bx && rst_n)
			`CHECK(0, "valid is X after reset")
		if (valid && valid_d)
			`CHECK(0, "valid high for more than one cycle")
		if (valid) begin
			valids <= valids + 1;
			if (^sample === 1'bx || ^sample_ch === 1'bx)
				`CHECK(0, "valid with X in sample or sample_ch")
			else if (!chip_known)
				`CHECK(0, "valid for a conversion that had no channel (should be dropped)")
			else if (sample !== chip_result || sample_ch !== chip_channel) begin
				`CHECK(0, "sample/sample_ch differ from what the chip sent")
				$display("     got ch %0d = %0d, chip sent ch %0d = %0d",
					 sample_ch, sample, chip_channel, chip_result);
			end
			if (check_period && cycle - last_valid_cycle != SAMPLE_DIV) begin
				`CHECK(0, "valid not exactly SAMPLE_DIV cycles after the last one")
				$display("     %0d cycles, expected %0d", cycle - last_valid_cycle,
					 SAMPLE_DIV);
			end
			last_valid_cycle <= cycle;
			check_period     <= 1'b1;
		end
	end

	task wait_valids(input integer n);
		integer target;
		begin
			target = valids + n;
			while (valids < target)
				@(posedge clk);
		end
	endtask

	// Settled on `ch`: the latest sample is that channel at its input.
	task expect_channel(input [2:0] ch);
		begin
			if (sample_ch !== ch || sample !== u_adc.code_of(u_adc.vin_mv[ch])) begin
				`CHECK(0, "channel change did not take effect within 3 samples")
				$display("     wanted ch %0d = %0d, got ch %0d = %0d", ch,
					 u_adc.code_of(u_adc.vin_mv[ch]), sample_ch, sample);
			end
		end
	endtask

	integer ch, convs;
	initial begin
		u_adc.vin_mv[0] = 1000;
		u_adc.vin_mv[1] = 1;
		u_adc.vin_mv[2] = 2048;
		u_adc.vin_mv[3] = 4095;
		u_adc.vin_mv[4] = 5000;		// clamps to 4095
		u_adc.vin_mv[5] = 0;
		u_adc.vin_mv[6] = 1234;
		u_adc.vin_mv[7] = 3000;

		repeat (10) @(posedge clk);
		rst_n <= 1'b1;
		repeat (10) @(posedge clk);

		// Steady sampling on channel 0.
		enable <= 1'b1;
		wait_valids(5);
		expect_channel(3'd0);

		// Every channel, in turn.
		for (ch = 1; ch < 8; ch = ch + 1) begin
			channel <= ch[2:0];
			wait_valids(3);
			expect_channel(ch[2:0]);
		end

		// The input changes while sampling.
		u_adc.vin_mv[7] = 2222;
		wait_valids(3);
		expect_channel(3'd7);

		// enable = 0 stops conversions.
		@(posedge clk);
		enable <= 1'b0;
		check_period <= 1'b0;
		#(4 * SAMPLE_DIV * 20);		// let a frame in progress finish
		convs = u_adc.conversions;
		#(10 * SAMPLE_DIV * 20);
		`CHECK(u_adc.conversions == convs, "conversions continued with enable = 0")

		// Re-enable on another channel: first conversion dropped, then data.
		channel <= 3'd2;
		enable  <= 1'b1;
		wait_valids(3);
		expect_channel(3'd2);

		`CHECK(valids >= 30, "too few samples: is the controller running?")
		`CHECK(u_adc.errors == 0, "the ADC model reported timing violations")
		sim_finish;
	end

	initial begin
		#5_000_000;
		`CHECK(0, "timeout: the test didn't finish in 5 ms")
		$display("     %0d samples so far", valids);
		sim_finish;
	end
endmodule
