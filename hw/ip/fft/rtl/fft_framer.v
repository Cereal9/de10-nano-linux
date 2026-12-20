// SPDX-License-Identifier: GPL-2.0-only
// fft_framer: chooses which FFT frames go to Linux and turns them into the
// 32-bit words dma_writer writes to the ring (milestone E4).
//
//   fft_core bins ──> frame gate ──wr──> sync_fifo 512 x 56 ──> word splitter ──> dma_writer
//   (bin_valid, bin,   │ FRAME_DIV,           {tag, re, im}       re word, then im word
//    re, im, tag)      │ whole frames only
//                      └──> sent, lost
//
// The FFT gives one bin a clock, 512 in a row, every 1024 samples. Linux
// needs about 30 frames a second, not all of them (choice 7 in
// docs/milestone-e.md), so:
//
//   FRAME_DIV  one frame in FRAME_DIV is offered (0 counts as 1). The count
//              restarts with the framer, so the first frame after a start is
//              always offered.
//   whole      an offered frame is taken only if the FIFO is empty when its
//              bin 0 arrives: then all 512 bins fit (the FIFO holds exactly
//              one frame). Otherwise the whole frame is skipped and `lost`
//              counts it. A frame is never cut in the middle, so the ring
//              holds whole frames: bins 0 to 511, re then im.
//
// The FIFO only empties as fast as dma_writer can write, and dma_writer
// stops when the ring is full (Linux behind), so "FIFO not empty" means
// "the ring has no room": the frame is lost here, counted, instead of being
// half written.
//
// Ring word (32 bits), two per bin, re first:
//
//   [31:24] TAG    the frame's number mod 256 (fft_core's `frames` at its
//                  bin 0: 0 for the first frame after EN). A jump other than
//                  FRAME_DIV shows a lost frame; PATTERN frame n is fftref's
//                  ramp(n mod 4)
//   [23:0]  value  re or im, signed (choice 8: 512 bins x 2 x 4 bytes =
//                  4096 bytes, one block a frame)
//
// The splitter: dma_writer pops 32-bit words from a FIFO whose output is
// registered (sync_fifo's timing). Here one FIFO entry is two words, so
// every second pop doesn't touch the FIFO and only switches the output from
// re to im:
//
//   pop          _/‾\___/‾\___/‾\___/‾\_
//   FIFO rd      _/‾\_______/‾\_________     only on the re word
//   half         ___/‾‾‾‾‾‾\___/‾‾‾‾‾‾\_     1: the im word of q is still due
//   q            ===X {t,re0}X{t,im0}X{t,re1}X{t,im1}
//
// Hardware: a 56-bit-wide FIFO (3 M10K blocks), a 16-bit down-counter for
// FRAME_DIV, two 32-bit counters, and a few flip-flops.
`timescale 1ns / 1ps
`default_nettype none

module fft_framer (
	input  wire        clk,
	input  wire        rst_n,		// synchronous, active low: empties everything

	input  wire        en,		// 1: offer frames (0: finish the frame being taken)
	input  wire [15:0] frame_div,	// offer one frame in frame_div (0 = 1)

	// From fft_core (through fft_stream), one bin a clock
	input  wire        bin_valid,
	input  wire [8:0]  bin,
	input  wire [23:0] re,
	input  wire [23:0] im,
	input  wire [7:0]  tag,		// fft_core's frames[7:0]: read at bin 0

	// To dma_writer: a FIFO of 32-bit words, q valid the clock after rd
	input  wire        rd,
	output wire [31:0] q,
	output wire        empty,

	output reg  [31:0] sent,	// frames put in the FIFO
	output reg  [31:0] lost,	// offered frames skipped: no room
	output wire        skip		// one clock: lost goes up on this edge
);
	// --- Frame gate ------------------------------------------------------
	wire        first = bin_valid && (bin == 9'd0);
	reg  [15:0] div_cnt;		// frames to skip before the next offer
	reg         taking;		// bins 1..511 of a taken frame
	reg  [7:0]  tag_r;

	wire        fifo_empty;

	wire offer  = first && en && (div_cnt == 16'd0);
	wire accept = offer && fifo_empty;
	wire take   = bin_valid && (first ? accept : taking);

	assign skip = offer && !fifo_empty;

	always @(posedge clk) begin
		if (!rst_n) begin
			div_cnt <= 16'd0;
			taking  <= 1'b0;
			tag_r   <= 8'd0;
			sent    <= 32'd0;
			lost    <= 32'd0;
		end else begin
			if (first) begin
				// Count frames whether or not en, so the offered ones
				// stay one in frame_div.
				if (div_cnt == 16'd0)
					div_cnt <= (frame_div == 16'd0) ? 16'd0 : frame_div - 16'd1;
				else
					div_cnt <= div_cnt - 16'd1;
				taking <= accept;
				tag_r  <= tag;
				if (accept)
					sent <= sent + 32'd1;
				else if (skip)
					lost <= lost + 32'd1;
			end else if (bin_valid && bin == 9'd511) begin
				taking <= 1'b0;
			end
		end
	end

	// --- FIFO: one entry a bin --------------------------------------------
	wire [55:0] fifo_q;
	wire        fifo_rd;

	sync_fifo #(.W(56), .AW(9)) u_fifo (
		.clk   (clk),
		.rst_n (rst_n),
		.wr    (take),
		.d     ({first ? tag : tag_r, re, im}),
		.rd    (fifo_rd),
		.q     (fifo_q),
		/* verilator lint_off PINCONNECTEMPTY */
		.level (),
		.full  (),
		/* verilator lint_on PINCONNECTEMPTY */
		.empty (fifo_empty)
	);

	// --- Splitter: entry -> re word, im word -------------------------------
	reg half;			// 1: q's entry still owes its im word
	reg sel_im;			// what q shows: 0 re, 1 im

	assign empty   = !half && fifo_empty;
	assign fifo_rd = rd && !half;
	assign q       = {fifo_q[55:48], sel_im ? fifo_q[23:0] : fifo_q[47:24]};

	always @(posedge clk) begin
		if (!rst_n) begin
			half   <= 1'b0;
			sel_im <= 1'b0;
		end else if (rd && !empty) begin
			half   <= !half;
			sel_im <= half;
		end
	end
endmodule

`default_nettype wire
