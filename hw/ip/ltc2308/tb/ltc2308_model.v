// SPDX-License-Identifier: GPL-2.0-only
// Behavioural model of the LTC2308 ADC, for simulation only. Written from the
// LTC2308 datasheet (rev B, System CD Datasheet/ADC/2308fb.pdf); section and
// symbol names below are the datasheet's.
//
// What it does:
//   - CONVST rising edge samples the input voltage and starts a conversion
//     lasting tCONV. The model uses the 1.6 us maximum, so a controller that
//     only waits the 1.3 us typical fails here instead of on some boards.
//   - After the conversion, SDO shifts out the 12-bit result MSB first:
//     B11 is valid when the bus is enabled, each SCK falling edge moves to
//     the next bit. Between thDO and tdDO after that edge SDO is X, so
//     sampling SDO too soon after a falling edge reads X.
//   - SDI is sampled on the first 6 SCK rising edges: S/D, O/S, S1, S0, UNI,
//     SLP (Table 1). That word configures the NEXT conversion; SDO always
//     returns the conversion that just finished. The first conversion after
//     power-up has no configuration, and the model returns X for it.
//   - Input voltages are set from the testbench in millivolts, per channel:
//     u_adc.vin_mv[0] = 1234. Unipolar 0 to 4.096 V is 1 mV per LSB, so the
//     code is the millivolts, clamped to 0..4095.
//
// What it checks (each violation prints a "FAIL" line and counts in
// `errors`; set print_errors = 0 for tests that expect violations):
//   tWHCONV  CONVST high >= 20 ns
//   tCONV    no SCK edge and no new CONVST during a conversion
//   tACQ     >= 240 ns from the 7th SCK rising edge (or the end of the
//            conversion, if the frame had fewer) to the next CONVST rise
//   tWHCLK/tWLCLK  SCK high and low >= 10 ns (fSCK max 40 MHz)
//   tHD      SDI held >= 2.5 ns after SCK rises
//   SDI      driven (not X or Z) when sampled; the word is single-ended,
//            unipolar, no sleep: the only mode this project uses
//   frame    at least 6 SCK rising edges per frame, so the word is complete
`timescale 1ns / 1ps

module ltc2308_model (
	input  wire convst,
	input  wire sck,
	input  wire sdi,
	output reg  sdo
);
	// Datasheet timing, in ns: Timing Characteristics table.
	localparam real T_CONV   = 1600.0;	// tCONV max
	localparam real T_WHCONV = 20.0;	// CONVST high time, min
	localparam real T_ACQ    = 240.0;	// acquisition time, min
	localparam real T_WHCLK  = 10.0;	// SCK high time, min
	localparam real T_WLCLK  = 10.0;	// SCK low time, min
	localparam real T_HD     = 2.5;	// SDI hold after SCK rise, min
	localparam real T_DDO    = 12.5;	// SDO valid after SCK fall, max
	localparam real T_HDO    = 4.0;	// SDO hold after SCK fall, min
	localparam real T_EN     = 15.0;	// SDO valid after CONVST fall, max

	// ---- Testbench interface -------------------------------------------
	integer vin_mv [0:7];	// input voltage per channel, mV
	integer errors       = 0;
	reg     print_errors = 1'b1;
	integer conversions  = 0;
	reg [2:0] last_channel;	// channel of the conversion just started

	// ---- State ---------------------------------------------------------
	reg        converting = 1'b0;
	reg        reading    = 1'b0;	// SDO enabled for the current frame
	integer    bit_idx    = -1;	// result bit on SDO, -1 = done
	reg [11:0] result;

	reg [5:0]  sdi_word;
	integer    sdi_count  = 0;
	integer    sck_rises  = 0;
	reg [5:0]  cfg_next;		// loaded by this frame, for the next conversion
	reg        cfg_next_ok = 1'b0;

	realtime t_convst_rise = -1.0e9;
	realtime t_sck_rise    = -1.0e9;
	realtime t_sck_fall    = -1.0e9;
	realtime t_acq_start   = -1.0e9;

	integer i;
	initial begin
		sdo = 1'bz;
		for (i = 0; i < 8; i = i + 1)
			vin_mv[i] = 0;
	end

	task violation(input [8*100-1:0] msg);
		begin
			errors = errors + 1;
			if (print_errors)
				$display("FAIL at %0t: ltc2308_model: %0s", $realtime, msg);
		end
	endtask

	// Table 1, single-ended: channel = {S1, S0, O/S}.
	function [2:0] cfg_channel(input [5:0] cfg);
		cfg_channel = {cfg[3], cfg[2], cfg[4]};
	endfunction

	function [11:0] code_of(input integer mv);
		if (mv < 0)
			code_of = 12'd0;
		else if (mv > 4095)
			code_of = 12'd4095;
		else
			code_of = mv[11:0];
	endfunction

	// ---- CONVST: start a conversion --------------------------------------
	event conv_started;

	always @(posedge convst) begin
		if (converting) begin
			violation("CONVST rose during a conversion (tCONV); ignored");
		end else begin
			if ($realtime - t_acq_start < T_ACQ)
				violation("tACQ too short (< 240 ns before CONVST)");
			if (conversions > 0 && sdi_count < 6 && sck_rises > 0)
				violation("frame ended after fewer than 6 SCK rising edges");

			// Sample the input with the configuration loaded last frame.
			if (cfg_next_ok) begin
				last_channel = cfg_channel(cfg_next);
				result = code_of(vin_mv[last_channel]);
			end else begin
				result = 12'bx;
			end
			cfg_next_ok   = 1'b0;	// each frame must load a new word
			conversions   = conversions + 1;
			t_convst_rise = $realtime;
			converting    = 1'b1;
			reading       = 1'b0;
			bit_idx       = -1;
			sdi_count     = 0;
			sck_rises     = 0;
			sdo           = 1'bz;
			-> conv_started;
		end
	end

	// The conversion ends tCONV later. If CONVST is already low the bus is
	// enabled at once (datasheet Figure 9), otherwise on CONVST falling.
	always @(conv_started) begin
		#(T_CONV);
		converting  = 1'b0;
		t_acq_start = $realtime;
		if (!convst)
			start_output;
	end

	always @(negedge convst) begin
		if ($realtime - t_convst_rise < T_WHCONV)
			violation("CONVST high time < 20 ns (tWHCONV)");
		if (!converting && !reading) begin
			#(T_EN);
			if (!convst && !converting && !reading)
				start_output;
		end
	end

	task start_output;
		begin
			reading = 1'b1;
			bit_idx = 11;
			sdo     = result[11];
		end
	endtask

	// ---- SCK ------------------------------------------------------------
	always @(posedge sck) begin
		if (converting)
			violation("SCK rose during a conversion");
		if (t_sck_fall > t_sck_rise && $realtime - t_sck_fall < T_WLCLK)
			violation("SCK low time < 10 ns (tWLCLK)");
		t_sck_rise = $realtime;

		if (!converting) begin
			sck_rises = sck_rises + 1;
			if (sck_rises == 7)
				t_acq_start = $realtime;
			if (sdi_count < 6) begin
				if (sdi !== 1'b0 && sdi !== 1'b1)
					violation("SDI not driven when sampled");
				sdi_word  = {sdi_word[4:0], sdi};
				sdi_count = sdi_count + 1;
				if (sdi_count == 6)
					load_config(sdi_word);
			end
		end
	end

	task load_config(input [5:0] cfg);
		begin
			// cfg = {S/D, O/S, S1, S0, UNI, SLP}
			if (cfg[5] !== 1'b1)
				violation("SDI word is differential (S/D = 0); expected single-ended");
			else if (cfg[1] !== 1'b1)
				violation("SDI word is bipolar (UNI = 0); expected unipolar");
			else if (cfg[0] !== 1'b0)
				violation("SDI word sets SLP = 1 (sleep); expected 0");
			else begin
				cfg_next    = cfg;
				cfg_next_ok = 1'b1;
			end
		end
	endtask

	always @(negedge sck) begin
		if (t_sck_rise > t_sck_fall && $realtime - t_sck_rise < T_WHCLK)
			violation("SCK high time < 10 ns (tWHCLK)");
		t_sck_fall = $realtime;

		if (reading && bit_idx >= 0) begin
			bit_idx = bit_idx - 1;
			// Old bit held for thDO, unknown until tdDO, then the new bit.
			// After the LSB, SDO goes back to high impedance.
			sdo <= #(T_HDO) 1'bx;
			if (bit_idx >= 0)
				sdo <= #(T_DDO) result[bit_idx];
			else
				sdo <= #(T_DDO) 1'bz;
		end
	end

	// ---- SDI hold ---------------------------------------------------------
	always @(sdi) begin
		if (!converting && $realtime - t_sck_rise < T_HD)
			violation("SDI changed < 2.5 ns after SCK rose (tHD)");
	end
endmodule
