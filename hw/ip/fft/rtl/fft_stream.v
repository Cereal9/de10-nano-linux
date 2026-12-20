// SPDX-License-Identifier: GPL-2.0-only
// fft_stream: the FFT on the ADC's sample stream (milestone E3), between
// the samples and fft_regs. Structural, plus a pattern counter and the
// CHECK sum.
//
//   ADC sample ─┐
//               ├─PATTERN─> (FIR if fir) ─> fft_core ─bins─> CHECK sum
//   counter ────┘                              │
//                                              └─> FRAMES, CYCLES, DROPPED
//
// EN = 0 holds everything in reset: the counters, the FIR's history, the
// pattern counter. So with PATTERN on, the first frame after EN is the
// counter 0..1023, the next 1024..2047, and so on (fftref's ramp0 to
// ramp3, then ramp0 again).
//
// CHECK is the sum of re + im over the 512 bins of the last frame, mod
// 2^32, latched when the frame ends: one number Linux can compare with
// fftref's for the same frame, until E4 brings the whole spectrum.
//
// The bins also leave on bin_valid, bin, re, im, for E4's DMA and F4's
// display.
`timescale 1ns / 1ps
`default_nettype none

module fft_stream (
	input  wire        clk,		// 50 MHz
	input  wire        rst_n,		// synchronous, active low

	// From fft_regs
	input  wire        en,
	input  wire        window,
	input  wire        pattern,
	input  wire        fir,

	// The ADC's samples
	input  wire        valid,
	input  wire [11:0] sample,

	// To fft_regs
	output wire [31:0] frames,
	output wire [15:0] cycles,
	output reg  [31:0] check,
	output wire [31:0] dropped,

	// The spectrum
	output wire        bin_valid,
	output wire [8:0]  bin,
	output wire signed [23:0] re,
	output wire signed [23:0] im
);
	wire run_n = rst_n & en;		// reset for everything below

	// --- Source: ADC or the pattern counter ---------------------------------
	reg  [11:0] count;
	wire [11:0] src = pattern ? count : sample;

	always @(posedge clk) begin
		if (!run_n)
			count <= 12'd0;
		else if (valid)
			count <= count + 12'd1;
	end

	// --- Optional FIR in front ----------------------------------------------
	wire        fir_valid;
	wire [11:0] fir_sample;

	fir_lowpass u_fir (
		.clk        (clk),
		.rst_n      (run_n),
		.in_valid   (valid),
		.in_sample  (src),
		.out_valid  (fir_valid),
		.out_sample (fir_sample),
		/* verilator lint_off PINCONNECTEMPTY */
		.busy       ()
		/* verilator lint_on PINCONNECTEMPTY */
	);

	// --- The FFT ----------------------------------------------------------
	wire frame_done;

	fft_core u_core (
		.clk        (clk),
		.rst_n      (run_n),
		.window_en  (window),
		.in_valid   (fir ? fir_valid : valid),
		.in_sample  (fir ? fir_sample : src),
		.out_valid  (bin_valid),
		.out_bin    (bin),
		.out_re     (re),
		.out_im     (im),
		.frame_done (frame_done),
		/* verilator lint_off PINCONNECTEMPTY */
		.busy       (),
		/* verilator lint_on PINCONNECTEMPTY */
		.cycles     (cycles),
		.frames     (frames),
		.dropped    (dropped)
	);

	// --- CHECK ------------------------------------------------------------
	reg [31:0] sum;
	wire [31:0] term = {{8{re[23]}}, re} + {{8{im[23]}}, im};

	always @(posedge clk) begin
		if (!run_n) begin
			sum <= 32'd0;
			check <= 32'd0;
		end else if (frame_done) begin
			// frame_done comes with the last bin
			check <= sum + (bin_valid ? term : 32'd0);
			sum <= 32'd0;
		end else if (bin_valid) begin
			sum <= sum + term;
		end
	end
endmodule

`default_nettype wire
