// SPDX-License-Identifier: GPL-2.0-only
// fft_window: an ADC sample into the FFT's input format (milestone E3).
//
//   x = sample - 2048                 centred: 0 V AC is mid-scale
//   y = (x * hann[n] + 2^15) >>> 16   windowed, rounded (enable = 1)
//   y = x                             rectangular (enable = 0)
//
// n is the sample's position in the frame, 0..1023. Hann tapers the
// frame's ends to 0, so a tone that doesn't fit the frame a whole number
// of times doesn't smear across the spectrum. The result is signed, at
// most +-2048, carried in 24 bits (the FFT's width). sw/fftref does the
// same (fft_fixed's load pass).
//
// Hardware: the Hann ROM (1024 x 16, block RAM), one 13 x 17-bit signed
// multiplier (a DSP block), an adder for the rounding. Two clocks:
//
//   clock 1  ROM read of hann[n]; x registered beside it
//   clock 2  product, rounded and registered: out_valid, y
`timescale 1ns / 1ps
`default_nettype none

module fft_window (
	input  wire               clk,
	input  wire               rst_n,	// synchronous, active low
	input  wire               enable,	// 1: Hann, 0: rectangular

	input  wire               in_valid,
	input  wire [9:0]         n,		// position in the frame
	input  wire [11:0]        sample,

	output reg                out_valid,	// two clocks after in_valid
	output reg  signed [23:0] y
);
	wire [15:0] w;
	reg  signed [12:0] x1;
	reg         v1, en1;		// enable travels with its sample

	fft_hann_rom u_hann (
		.clk  (clk),
		.addr (n),
		.data (w)
	);

	// 13-bit signed x times 17-bit signed (0, w): 30 bits
	wire signed [29:0] prod = x1 * $signed({1'b0, w});
	/* verilator lint_off UNUSEDSIGNAL */	// the 16 fraction bits go
	wire signed [29:0] prod_r = prod + 30'sd32768;
	/* verilator lint_on UNUSEDSIGNAL */

	always @(posedge clk) begin
		if (!rst_n) begin
			x1 <= 13'sd0;
			v1 <= 1'b0;
			en1 <= 1'b0;
			out_valid <= 1'b0;
			y <= 24'sd0;
		end else begin
			x1 <= $signed({1'b0, sample}) - 13'sd2048;
			v1 <= in_valid;
			en1 <= enable;
			out_valid <= v1;
			if (en1)
				y <= {{10{prod_r[29]}}, prod_r[29:16]};
			else
				y <= {{11{x1[12]}}, x1};
		end
	end
endmodule

`default_nettype wire
