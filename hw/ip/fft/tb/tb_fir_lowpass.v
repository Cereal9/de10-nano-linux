// SPDX-License-Identifier: GPL-2.0-only
// tb_fir_lowpass: every output of fir_lowpass against the C model
// (sw/fftref/fftref.c), bit for bit.
//
// make sim runs `fftref golden` first, which writes into the simulation
// directory (+outdir): fir_coef.hex, and for each vector fir_<v>_in.hex
// (1024 samples) and fir_<v>_out.hex (what the model's filter gives).
//
// Checks:
//   - the ROM: all 31 coefficients equal fftref's, address 31 reads 0,
//     and they add up to 65536 (DC gain exactly 1);
//   - every vector at the ADC's fastest rate (a sample every 134 clocks):
//     each output equals the model's, one output a sample, each 36
//     clocks after its input, and busy is low whenever a sample arrives
//     (a new sample never catches the MAC mid-sum), and high from just after
//     it until the output;
//   - the same at the closest spacing the block allows (37 clocks);
//   - by definition, without the C model: an impulse (one sample of
//     4095, the rest 0) gives back round(c[i] * 4095 / 65536) for the
//     positive taps, 0 for the negative ones (clamped); DC settles to
//     itself;
//   - reset in the middle of a vector clears the history.
`timescale 1ns / 1ps
`default_nettype none

module tb_fir_lowpass;
	`include "sim.vh"

	localparam integer N = 1024;
	localparam integer TAPS = 31;
	localparam integer LAT = 36;		// in_valid to out_valid

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg         rst_n = 1'b0;
	reg         in_valid = 1'b0;
	reg  [11:0] in_sample = 12'd0;
	wire        out_valid;
	wire [11:0] out_sample;
	wire        busy;

	fir_lowpass dut (
		.clk        (clk),
		.rst_n      (rst_n),
		.in_valid   (in_valid),
		.in_sample  (in_sample),
		.out_valid  (out_valid),
		.out_sample (out_sample),
		.busy       (busy)
	);

	reg [8*512-1:0] dir, fname;
	reg [11:0] xin  [0:N-1];
	reg [11:0] xout [0:N-1];
	reg [15:0] coef [0:TAPS-1];

	// --- Output checker: compares against xout[] in order -------------------
	integer got = 0;		// outputs seen in this run
	integer cyc = 0;
	integer in_cyc [0:N-1];		// when each input was given
	integer bad_lat = 0;
	reg     checking = 1'b0;
	reg [8*16-1:0] vec;

	always @(posedge clk) cyc <= cyc + 1;

	// busy must cover the whole sum, up to the clock before out_valid.
	reg busy_d = 1'b0;

	always @(posedge clk) begin
		busy_d <= busy;
		if (checking && out_valid)
			`CHECK(busy_d, $sformatf("%0s: busy low the clock before output %0d", vec, got))
	end

	always @(posedge clk) begin
		if (checking && out_valid) begin
			if (got < N) begin
				`CHECK(out_sample === xout[got],
				       $sformatf("%0s: output %0d is %0d, model %0d", vec, got, out_sample, xout[got]))
				if (cyc - in_cyc[got] != LAT)
					bad_lat = bad_lat + 1;
			end
			got = got + 1;
		end
	end

	// Give one sample, then wait so samples are `gap` clocks apart.
	task give(input [11:0] s, input integer idx, input integer gap);
		begin
			`CHECK(!busy, $sformatf("%0s: sample %0d arrives while busy", vec, idx))
			in_valid <= 1'b1;
			in_sample <= s;
			in_cyc[idx] = cyc;
			@(posedge clk);
			in_valid <= 1'b0;
			#1 `CHECK(busy, $sformatf("%0s: busy low just after sample %0d", vec, idx))
			repeat (gap - 1) @(posedge clk);
		end
	endtask

	task reset;
		begin
			rst_n <= 1'b0;
			repeat (3) @(posedge clk);
			rst_n <= 1'b1;
			@(posedge clk);
		end
	endtask

	task run_vector(input [8*16-1:0] name, input integer gap);
		integer n;
		begin
			vec = name;
			$sformat(fname, "%0s/fir_%0s_in.hex", dir, name);
			$readmemh(fname, xin);
			$sformat(fname, "%0s/fir_%0s_out.hex", dir, name);
			$readmemh(fname, xout);
			reset;
			got = 0;
			bad_lat = 0;
			checking = 1'b1;
			for (n = 0; n < N; n = n + 1)
				give(xin[n], n, gap);
			repeat (LAT + 5) @(posedge clk);
			checking = 1'b0;
			`CHECK(got == N, $sformatf("%0s: %0d outputs for %0d samples", name, got, N))
			`CHECK(bad_lat == 0, $sformatf("%0s: %0d outputs not %0d clocks after their input",
						       name, bad_lat, LAT))
		end
	endtask

	integer a, sum, n, expect_v, outs;
	reg signed [15:0] c;

	initial begin
		if (!$value$plusargs("outdir=%s", dir))
			dir = ".";
		$sformat(fname, "%0s/fir_coef.hex", dir);
		$readmemh(fname, coef);

		// --- The ROM ------------------------------------------------------
		// Read through the DUT's own ROM instance, by hierarchy: the
		// sequencer is idle in reset, so drive its address directly.
		sum = 0;
		for (a = 0; a < 32; a = a + 1) begin
			force dut.i = a[4:0];
			@(posedge clk); #1;
			if (a < TAPS) begin
				`CHECK(dut.coef === coef[a],
				       $sformatf("ROM[%0d] is %0d, fftref %0d", a, dut.coef, $signed(coef[a])))
				sum = sum + dut.coef;
			end else begin
				`CHECK(dut.coef === 16'sd0, "ROM[31] is not 0")
			end
		end
		release dut.i;
		`CHECK(sum == 65536, $sformatf("coefficients add up to %0d, not 65536", sum))

		// --- Every vector at the top rate, against the model -------------
		run_vector("impulse", 134);
		run_vector("dc", 134);
		run_vector("tone", 134);
		run_vector("between", 134);
		run_vector("two", 134);
		run_vector("alt", 134);
		run_vector("noise", 134);
		run_vector("ramp0", 134);
		run_vector("extreme", 134);

		// --- The closest spacing the block allows -------------------------
		run_vector("noise", LAT + 1);
		run_vector("extreme", LAT + 1);

		// --- Impulse by definition: y[i] = c[i] * 4095, rounded, clamped -
		vec = "def-impulse";
		reset;
		outs = 0;
		for (n = 0; n < TAPS + 3; n = n + 1) begin
			give(n == 0 ? 12'd4095 : 12'd0, 0, 40);
			// the output for sample n has come out by now
			c = (n < TAPS) ? coef[n] : 16'sd0;
			expect_v = (c * 4095 + 32768) >>> 16;
			if (expect_v < 0)
				expect_v = 0;
			`CHECK(out_sample == expect_v,
			       $sformatf("impulse: y[%0d] = %0d, c[%0d] * 4095 / 65536 = %0d", n, out_sample, n, expect_v))
		end

		// --- DC settles to itself ------------------------------------------
		vec = "def-dc";
		reset;
		for (n = 0; n < 40; n = n + 1)
			give(12'd3000, 0, 40);
		`CHECK(out_sample == 12'd3000, $sformatf("DC 3000 settles to %0d", out_sample))

		// --- Reset in mid-stream clears the history -----------------------
		vec = "def-reset";
		for (n = 0; n < 10; n = n + 1)
			give(12'd4095, 0, 40);
		reset;
		give(12'd0, 0, 40);
		`CHECK(out_sample == 12'd0, $sformatf("after reset, a 0 gives %0d (history not cleared)", out_sample))

		sim_finish;
	end

	initial begin
		#200_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
