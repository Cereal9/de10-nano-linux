// SPDX-License-Identifier: GPL-2.0-only
// fft_addr_gen: which two RAM words butterfly j of stage s works on, and
// which twiddle it uses (milestone E3). These four lines are the whole
// "shape" of a 1024-point radix-2 decimation-in-time FFT:
//
//   span   = 2^s                              distance between the pair
//   top    = (j >> s) * 2^(s+1) + (j mod 2^s)  first of the pair
//   bottom = top + span                       second of the pair
//   k      = (j mod 2^s) * 2^(9 - s)          twiddle index, 0..511
//
// Stage 0 pairs neighbours (0,1), (2,3), ... with W(0) = 1; stage 9 pairs
// (0,512), (1,513), ... with W(0) to W(511). Across one stage the 512
// butterflies touch each of the 1024 words exactly once.
//
// Hardware: no arithmetic at all. Multiplying and dividing by powers of
// two is wiring, and "mod 2^s" is a mask, so each output is a set of
// 10-to-1 multiplexers picking bits of j by s. Combinational; the core
// registers the outputs.
`timescale 1ns / 1ps
`default_nettype none

module fft_addr_gen (
	input  wire [3:0] s,		// stage, 0..9
	input  wire [8:0] j,		// butterfly, 0..511
	output wire [9:0] top,
	output wire [9:0] bot,
	output wire [8:0] k
);
	// mask = 2^s - 1: the low s bits of j are the position inside a group
	wire [9:0] mask = (10'd1 << s) - 10'd1;
	wire [9:0] jj   = {1'b0, j};
	wire [9:0] low  = jj & mask;
	wire [9:0] high = (jj & ~mask) << 1;	// (j >> s) << (s + 1)

	assign top = high | low;
	assign bot = top | (10'd1 << s);	// the span bit is 0 in top
	assign k   = low[8:0] << (4'd9 - s);
endmodule

`default_nettype wire
