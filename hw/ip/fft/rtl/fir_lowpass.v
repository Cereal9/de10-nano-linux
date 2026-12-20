// SPDX-License-Identifier: GPL-2.0-only
// fir_lowpass: a 31-tap FIR low-pass filter on the ADC's sample stream
// (milestone E2). One filtered sample out for every sample in.
//
//   y[n] = sum over i = 0..30 of c[i] * x[n - i]
//
// x are the unsigned 12-bit samples, c the coefficients in fir_coef_rom
// (signed, 65536 = 1.0, adding up to exactly 65536 so DC passes
// unchanged). The sum is rounded like everything in milestone E: add
// 1 << 15, shift right by 16 (arithmetic). Then it is clamped to 0..4095,
// because a low-pass overshoots on a sharp step. Before the first sample
// after reset the history is 0. sw/fftref/fftref.c does exactly the same
// sums in C (the golden model); the testbench checks every output.
//
// Hardware: one multiplier and one adder, used 31 times a sample (a
// multiply-accumulate, MAC). Samples come at most every 134 clocks (the
// ADC's fastest rate), so there is time for all 31 in turn, and one DSP
// block does the work of 31.
//
//   in_sample ─> history (32 x 12 flip-flops, a ring; wp = the next slot)
//                   │ hist[base - i]
//                   v
//   i (0..30) ──> coef ROM ──> c[i] ──> × ──> prod ──> acc += prod ──> round, clamp ──> out_sample
//
// Pipeline, after in_valid stores the sample (clock 0):
//
//   clocks 1..31   run: i = 0..30 addresses the ROM and the history
//   +1             s1: c[i] and x[n - i] registered
//   +2             s2: their product registered
//   +3             acc holds the full sum
//   clock 36       out_sample and out_valid (one clock; the testbench
//                  measures it)
//
// So in_valid must come at least 37 clocks apart (busy shows when it
// can't). A sample arriving while busy would be stored but its sum would
// mix with the previous one; the ADC can't do that (DIV >= 134).
//
// Widths: c[i] x x is 16 x 13 bits signed (the sample gets a 0 sign bit),
// 29 bits. The largest sum is every positive tap times 4095 (75,166 x
// 4095, under 2^29) and the most negative every negative tap times 4095,
// so the accumulator needs 30 bits signed. fftref's "extreme" vector
// drives both.
`timescale 1ns / 1ps
`default_nettype none

module fir_lowpass #(
	parameter integer TAPS  = 31,
	parameter integer ACC_W = 30		// accumulator bits, signed
) (
	input  wire        clk,		// 50 MHz
	input  wire        rst_n,		// synchronous reset, active low

	input  wire        in_valid,	// one clock a sample
	input  wire [11:0] in_sample,

	output reg         out_valid,	// one clock, 36 clocks after in_valid
	output reg  [11:0] out_sample,
	output wire        busy		// a sum in progress
);

	// --- History: the last 32 samples, a ring of flip-flops -------------
	reg [11:0] hist [0:31];
	reg [4:0]  wp;			// where the next sample goes
	reg [4:0]  base;		// where this sum's newest sample is

	// --- Sequencer --------------------------------------------------------
	reg        run;
	reg [4:0]  i;			// tap
	localparam integer LAST_I = TAPS - 1;
	localparam [4:0] LAST = LAST_I[4:0];
	wire       last = (i == LAST);

	// Stage 1: coefficient (ROM, registered inside) and sample
	wire signed [15:0] coef;
	reg  [11:0] s1_x;
	reg         s1_v, s1_last;

	// Stage 2: the product
	reg  signed [28:0] prod;
	reg         s2_v, s2_last;

	// Stage 3: the sum
	reg  signed [ACC_W-1:0] acc;
	reg         s3_last;

	fir_coef_rom u_coef (
		.clk  (clk),
		.addr (i),
		.data (coef)
	);

	assign busy = run | s1_v | s2_v | s3_last;

	// Round and clamp the finished sum.
	/* verilator lint_off UNUSEDSIGNAL */	// the 16 fraction bits go
	wire signed [ACC_W-1:0] acc_rnd = acc + (1 << 15);
	/* verilator lint_on UNUSEDSIGNAL */
	wire signed [ACC_W-17:0] y = acc_rnd[ACC_W-1:16];
	wire [11:0] y_clamped = y[ACC_W-17] ? 12'd0 :		// negative
				(y > 4095)  ? 12'd4095 : y[11:0];

	integer k;

	always @(posedge clk) begin
		if (!rst_n) begin
			for (k = 0; k < 32; k = k + 1)
				hist[k] <= 12'd0;
			wp <= 5'd0;
			base <= 5'd0;
			run <= 1'b0;
			i <= 5'd0;
			s1_x <= 12'd0;
			s1_v <= 1'b0;
			s1_last <= 1'b0;
			prod <= 29'sd0;
			s2_v <= 1'b0;
			s2_last <= 1'b0;
			acc <= {ACC_W{1'b0}};
			s3_last <= 1'b0;
			out_valid <= 1'b0;
			out_sample <= 12'd0;
		end else begin
			// A new sample: store it, start a sum from it backwards.
			if (in_valid) begin
				hist[wp] <= in_sample;
				base <= wp;
				wp <= wp + 5'd1;
				run <= 1'b1;
				i <= 5'd0;
			end else if (run) begin
				i <= i + 5'd1;
				if (last)
					run <= 1'b0;
			end

			// Stage 1: x[n - i] beside the ROM's c[i]
			s1_x <= hist[base - i];
			s1_v <= run & ~in_valid;
			s1_last <= run & ~in_valid & last;

			// Stage 2
			prod <= coef * $signed({1'b0, s1_x});
			s2_v <= s1_v;
			s2_last <= s1_last;

			// Stage 3: a new sum starts from 0
			if (in_valid)
				acc <= {ACC_W{1'b0}};
			else if (s2_v)
				acc <= acc + {{(ACC_W - 29){prod[28]}}, prod};
			s3_last <= s2_v & s2_last;

			// Out
			out_valid <= s3_last;
			if (s3_last)
				out_sample <= y_clamped;
		end
	end

endmodule

`default_nettype wire
