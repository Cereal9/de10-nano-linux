// SPDX-License-Identifier: GPL-2.0-only
// fft_butterfly: one radix-2 butterfly (milestone E3).
//
//   t = b * W        complex multiply, each part rounded once:
//                    t_re = (b_re W_re - b_im W_im + 2^15) >>> 16
//                    t_im = (b_re W_im + b_im W_re + 2^15) >>> 16
//   x = a + t        goes back to a's address (top)
//   y = a - t        goes back to b's address (bottom)
//
// a, b and the results are signed 24 bits (re and im each); W is signed
// Q1.16 in 18 bits (65536 = 1.0). Nothing can overflow: milestone-e.md,
// design choice 4. sw/fftref's fft_fixed does exactly these steps.
//
// Hardware: four 24 x 18-bit multipliers (DSP blocks), two adders for the
// products, two for a + t and a - t, and registers between them. One
// butterfly a clock goes in, 3 clocks later it comes out:
//
//   clock 1  the four products; a delayed
//   clock 2  the two sums, rounded: t; a delayed
//   clock 3  a + t, a - t
`timescale 1ns / 1ps
`default_nettype none

module fft_butterfly (
	input  wire               clk,
	input  wire               rst_n,	// synchronous, active low (valid bits only)
	input  wire               in_valid,
	input  wire signed [23:0] a_re, a_im,
	input  wire signed [23:0] b_re, b_im,
	input  wire signed [17:0] w_re, w_im,

	output reg                out_valid,
	output reg  signed [23:0] x_re, x_im,	// a + b W
	output reg  signed [23:0] y_re, y_im	// a - b W
);
	// Clock 1
	reg signed [41:0] p_rr, p_ii, p_ri, p_ir;
	reg signed [23:0] a1_re, a1_im;
	reg v1;

	// Clock 2
	/* verilator lint_off UNUSEDSIGNAL */	// fraction bits and the top guard
	wire signed [42:0] r_re = (p_rr - p_ii) + 43'sd32768;
	wire signed [42:0] r_im = (p_ri + p_ir) + 43'sd32768;
	/* verilator lint_on UNUSEDSIGNAL */
	reg signed [23:0] t_re, t_im;
	reg signed [23:0] a2_re, a2_im;
	reg v2;

	always @(posedge clk) begin
		// Clock 1: products
		p_rr <= b_re * w_re;
		p_ii <= b_im * w_im;
		p_ri <= b_re * w_im;
		p_ir <= b_im * w_re;
		a1_re <= a_re;
		a1_im <= a_im;
		v1 <= rst_n & in_valid;

		// Clock 2: t = b W, rounded (bits 39:16 hold it: |t| < 2^23)
		t_re <= r_re[39:16];
		t_im <= r_im[39:16];
		a2_re <= a1_re;
		a2_im <= a1_im;
		v2 <= rst_n & v1;

		// Clock 3
		x_re <= a2_re + t_re;
		x_im <= a2_im + t_im;
		y_re <= a2_re - t_re;
		y_im <= a2_im - t_im;
		out_valid <= rst_n & v2;
	end
endmodule

`default_nettype wire
