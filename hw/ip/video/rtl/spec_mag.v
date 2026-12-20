// SPDX-License-Identifier: GPL-2.0-only
// spec_mag: the FFT's bins as levels for the screen (milestone F4). It
// sits between fft_stream (50 MHz) and a scope_frame_buf of 512 levels,
// and writes one whole frame of bins into the back bank when that bank is
// free.
//
// For each bin X = re + j im:
//
//   1. a = |re|, b = |im|
//   2. m = max(a, b) + 3/8 min(a, b)       ("alpha max plus beta min")
//   3. level = log2(m) in 5.3 fixed point  (8 bits: 0 to 191)
//
// Step 2 estimates |X| = sqrt(a^2 + b^2) without a multiplier or a square
// root: it is exact on the axes, 0.24 dB low at 45 degrees and at most
// 0.57 dB high in between. 3/8 is two shifts and an add.
//
// Step 3: if the leading one of m is bit p, then m = 2^p * (1 + f) with
// f in [0, 1), and log2(m) = p + log2(1 + f). The whole part is p; for the
// fraction we take the three bits after the leading one, which is f
// rounded down to eighths, and use f in place of log2(1 + f) (the two
// agree at 0 and 1 and differ by at most 0.086). So level / 8 is log2(m)
// rounded down by at most 0.21: 1.3 dB. One level is 6.02 / 8 = 0.75 dB.
// With step 2, level / 8 * 6.02 is within -1.55 and +0.6 dB of 20 log10 |X|
// (for |X| from 64 up; below that the shifts in 3/8 min lose bits).
// m = 0 and m = 1 both give level 0.
//
// m < 2^24 (at most 1.375 * 2^23), so p is 0 to 23 and level at most 191.
//
// Frames: the bins of one frame come in order, bin 0 to 511. At bin 0 the
// frame is taken if the frame buffer's back bank is free (ready); if not,
// the whole frame is skipped, so a bank never holds parts of two frames.
// done comes with the write of bin 511 and hands the bank to the display.
// A frame cut short (the FFT stopped mid-frame) is overwritten by the
// next one from bin 0, and only a whole frame gives done.
//
// Pipeline, one bin a clock, three clocks from in_valid to wr_en:
//
//   stage 1  a, b (registered), with the bin number and valid
//   stage 2  m (registered)
//   stage 3  level (registered); wr_en, wr_addr, wr_data, done from
//            stage 3 and ready
//
// Hardware: two 24-bit negators, a comparator and two multiplexers for
// max and min, two adders for m, a 24-input priority encoder for p and a
// 24-to-3 shifter for the fraction, and three ranks of flip-flops.
`timescale 1ns / 1ps
`default_nettype none

module spec_mag (
	input  wire               clk,		// 50 MHz
	input  wire               rst_n,	// synchronous reset, active low

	// From fft_stream
	input  wire               in_valid,
	input  wire [8:0]         in_bin,
	input  wire signed [23:0] re,
	input  wire signed [23:0] im,

	// To scope_frame_buf (CW 9, DW 8)
	input  wire               ready,	// 1: the back bank may be written
	output wire               wr_en,
	output wire [8:0]         wr_addr,
	output wire [7:0]         wr_data,
	output wire               done		// 1 clock, with the write of bin 511
);
	// --- Stage 1: magnitudes of re and im ------------------------------------
	// -(-2^23) is 2^23, which fits in 24 bits read as unsigned.
	reg [23:0] a1, b1;
	reg [8:0]  bin1;
	reg        v1;

	// --- Stage 2: m = max + 3/8 min -----------------------------------------
	reg [23:0] m2;
	reg [8:0]  bin2;
	reg        v2;

	// mn's two low bits fall off in the shifts.
	wire [23:0] mx = (a1 >= b1) ? a1 : b1;
	/* verilator lint_off UNUSEDSIGNAL */
	wire [23:0] mn = (a1 >= b1) ? b1 : a1;
	/* verilator lint_on UNUSEDSIGNAL */

	// --- Stage 3: log2(m) ----------------------------------------------------
	reg [7:0]  lvl3;
	reg [8:0]  bin3;
	reg        v3;

	// p: the position of m2's leading one (0 if m2 is 0 or 1). frac: the
	// three bits after it, from m2 shifted so its leading one is bit 23.
	integer   k;
	reg [4:0] p;
	always @(*) begin
		p = 5'd0;
		for (k = 1; k < 24; k = k + 1)
			if (m2[k])
				p = k[4:0];
	end
	/* verilator lint_off UNUSEDSIGNAL */	// only bits 22 to 20 are needed
	wire [23:0] norm = m2 << (5'd23 - p);
	/* verilator lint_on UNUSEDSIGNAL */
	wire [2:0]  frac = norm[22:20];

	always @(posedge clk) begin
		if (!rst_n) begin
			v1 <= 1'b0;
			v2 <= 1'b0;
			v3 <= 1'b0;
		end else begin
			v1 <= in_valid;
			v2 <= v1;
			v3 <= v2;
		end
		a1   <= re[23] ? -re : re;
		b1   <= im[23] ? -im : im;
		bin1 <= in_bin;
		m2   <= mx + {3'b000, mn[23:3]} + {2'b00, mn[23:2]};
		bin2 <= bin1;
		lvl3 <= {p, frac};
		bin3 <= bin2;
	end

	// --- Frames: all of one or none ------------------------------------------
	reg  taking;				// this frame is being written
	wire first = v3 && bin3 == 9'd0;

	always @(posedge clk) begin
		if (!rst_n)
			taking <= 1'b0;
		else if (first)
			taking <= ready;
	end

	assign wr_en   = v3 && (first ? ready : taking);
	assign wr_addr = bin3;
	assign wr_data = lvl3;
	assign done    = wr_en && bin3 == 9'd511;
endmodule

`default_nettype wire
