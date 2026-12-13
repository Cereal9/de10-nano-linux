// SPDX-License-Identifier: GPL-2.0-only
// Tests the LTC2308 model itself (milestone B step 1), before any controller
// uses it. The testbench drives the ADC pins directly with tasks, like a
// slow, careful controller, and checks:
//   1. correct frames return the right codes, with the one-frame pipeline
//      (the word sent in frame N selects the channel read back in N+1)
//   2. every timing rule the model claims to check really is caught
`timescale 1ns / 1ps

module tb_ltc2308_model;
	`include "sim.vh"

	reg  convst = 1'b0;
	reg  sck    = 1'b0;
	reg  sdi    = 1'b0;
	wire sdo;

	ltc2308_model u_adc (
		.convst (convst),
		.sck    (sck),
		.sdi    (sdi),
		.sdo    (sdo)
	);

	// SDI word for channel ch, single-ended, unipolar, no sleep (Table 1):
	// {S/D, O/S, S1, S0, UNI, SLP} with ch = {S1, S0, O/S}.
	function [5:0] cfg(input [2:0] ch);
		cfg = {1'b1, ch[0], ch[2], ch[1], 1'b1, 1'b0};
	endfunction

	function [11:0] expect_code(input integer mv);
		if (mv < 0)
			expect_code = 12'd0;
		else if (mv > 4095)
			expect_code = 12'd4095;
		else
			expect_code = mv[11:0];
	endfunction

	// One conversion and read-back frame.
	//   convst_ns  CONVST high time
	//   wait_ns    from CONVST falling to the first SCK rising edge
	//   half_ns    SCK half period (40 = 12.5 MHz)
	//   gap_ns     after the last SCK falling edge
	//   sdi_late   change SDI 1 ns after SCK rises (hold violation)
	// SDI changes after each SCK falling edge; SDO is read just before each
	// rising edge, by which time it has settled (tdDO 12.5 ns < half period).
	reg [11:0] dout;
	task frame(input [5:0] din, input real convst_ns, input real wait_ns,
		   input real half_ns, input real gap_ns, input sdi_late);
		integer k;
		begin
			convst = 1'b1;
			#(convst_ns);
			convst = 1'b0;
			#(wait_ns - half_ns);
			for (k = 1; k <= 12; k = k + 1) begin
				if (!sdi_late)
					sdi = (k <= 6) ? din[6 - k] : 1'b0;
				#(half_ns);
				dout[12 - k] = sdo;
				sck = 1'b1;
				if (sdi_late) begin
					#1;
					sdi = (k <= 6) ? din[6 - k] : 1'b0;
					#(half_ns - 1);
				end else begin
					#(half_ns);
				end
				sck = 1'b0;
			end
			#(gap_ns);
		end
	endtask

	// A frame with datasheet-safe timing.
	task good_frame(input [5:0] din);
		frame(din, 40, 1600, 40, 100, 1'b0);
	endtask

	// Run a frame that must trigger at least one violation in the model.
	integer errs_before;
	task expect_violation(input [8*60-1:0] what);
		begin
			`CHECK(u_adc.errors > errs_before, what)
			#3000;	// let any conversion in progress finish
			u_adc.errors = errs_before;
		end
	endtask

	integer ch;
	reg [2:0] prev;
	initial begin
		u_adc.vin_mv[0] = 0;
		u_adc.vin_mv[1] = 1;
		u_adc.vin_mv[2] = 2048;
		u_adc.vin_mv[3] = 4095;
		u_adc.vin_mv[4] = 5000;	// above full scale: clamps to 4095
		u_adc.vin_mv[5] = -20;	// below zero: clamps to 0
		u_adc.vin_mv[6] = 1234;
		u_adc.vin_mv[7] = 3000;
		#100;

		// ---- 1. Correct frames ------------------------------------------
		// First conversion after power-up has no configuration: X.
		good_frame(cfg(3'd0));
		`CHECK(^dout === 1'bx, "first conversion after power-up should read X")

		// Each frame reads the channel requested by the frame before.
		prev = 3'd0;
		for (ch = 1; ch <= 9; ch = ch + 1) begin
			good_frame(cfg(ch[2:0]));
			if (dout !== expect_code(u_adc.vin_mv[prev])) begin
				`CHECK(0, "wrong code for the previous frame's channel")
				$display("     channel %0d: got %0d, expected %0d", prev, dout,
					 expect_code(u_adc.vin_mv[prev]));
			end
			prev = ch[2:0];
		end

		// The input is sampled at CONVST rising, not when it's read.
		good_frame(cfg(3'd6));		// converts channel 1 (from last loop)
		u_adc.vin_mv[6] = 777;
		good_frame(cfg(3'd6));		// converts channel 6 at 777 mV
		good_frame(cfg(3'd6));
		`CHECK(dout === 12'd777, "input should be sampled at CONVST rising edge")

		// Nap mode: CONVST held high past the conversion (datasheet Fig. 8).
		frame(cfg(3'd6), 2000, 100, 40, 100, 1'b0);
		`CHECK(dout === 12'd777, "CONVST held high: data after CONVST falls")

		`CHECK(u_adc.errors == 0, "model reported violations on correct frames")

		// ---- 2. Each timing rule is caught ------------------------------
		u_adc.print_errors = 1'b0;
		errs_before = u_adc.errors;

		frame(cfg(3'd0), 10, 1600, 40, 100, 1'b0);
		expect_violation("tWHCONV: CONVST high 10 ns");

		frame(cfg(3'd0), 40, 1200, 40, 100, 1'b0);	// typical tCONV is not enough
		expect_violation("tCONV: SCK 1.24 us after CONVST");

		frame(cfg(3'd0), 40, 1600, 10, 0, 1'b0);	// 7th SCK rise to CONVST: 110 ns
		good_frame(cfg(3'd0));
		expect_violation("tACQ: next CONVST 110 ns after 7th SCK");

		frame(cfg(3'd0), 40, 1600, 5, 100, 1'b0);	// 100 MHz SCK
		expect_violation("tWHCLK/tWLCLK: SCK half period 5 ns");

		frame(cfg(3'd0), 40, 1600, 40, 100, 1'b1);
		expect_violation("tHD: SDI changes 1 ns after SCK rises");

		frame(6'b100000, 40, 1600, 40, 100, 1'b0);	// UNI = 0
		expect_violation("SDI word: bipolar");

		frame(6'b000010, 40, 1600, 40, 100, 1'b0);	// S/D = 0
		expect_violation("SDI word: differential");

		frame(6'b100011, 40, 1600, 40, 100, 1'b0);	// SLP = 1
		expect_violation("SDI word: sleep");

		// Reading SDO right after an SCK falling edge sees X (thDO..tdDO).
		good_frame(cfg(3'd0));
		convst = 1'b1; #40; convst = 1'b0; #1600;
		sck = 1'b1; #40; sck = 1'b0; #8;
		`CHECK(sdo === 1'bx, "SDO should be X between thDO and tdDO")
		#100;

		sim_finish;
	end

	initial begin
		#1_000_000;
		`CHECK(0, "timeout")
		sim_finish;
	end
endmodule
