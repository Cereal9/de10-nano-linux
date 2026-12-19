// SPDX-License-Identifier: GPL-2.0-only
// sync_fifo: first-in, first-out buffer, one clock for both sides.
//
// Hardware: a 2^AW x W RAM (Quartus puts it in M10K block RAM: 1024 x 32
// bits is 4 of the Cyclone V's 10-kbit blocks), a write pointer and a read
// pointer, and a counter of how many words are stored.
//
//                 wr_ptr                     rd_ptr
//                   │                          │
//   d ──wr──► [ RAM: 2^AW words of W bits ] ──rd──► q (registered)
//
//   level = words stored, 0 to 2^AW. full = (level == 2^AW), empty = (level == 0).
//
// Both pointers are AW bits wide, so they wrap to 0 after the last word on
// their own: the RAM is used as a ring. The level counter, not the pointers,
// tells full from empty (both have wr_ptr == rd_ptr).
//
// Read timing: q is the RAM's output register, so a word popped with rd on
// one edge appears on q after that edge and stays until the next pop:
//
//   rd     __/‾‾\_______
//   q      =====X W0 ===      W0 = the oldest word, valid from this edge on
//
// The RAM output register is what lets Quartus use block RAM instead of
// thousands of flip-flops.
//
// Writes when full and reads when empty are ignored: the word is lost or q
// keeps its old value. The block that writes is expected to look at `full`
// first and count what it drops (adc_stream sets OVF).
`timescale 1ns / 1ps
`default_nettype none

module sync_fifo #(
	parameter integer W  = 32,		// word width in bits
	parameter integer AW = 10		// address bits: depth is 2^AW words
) (
	input  wire          clk,
	input  wire          rst_n,		// synchronous reset, active low: empties the FIFO
	input  wire          wr,		// 1: store d on this edge (ignored when full)
	input  wire [W-1:0]  d,
	input  wire          rd,		// 1: pop the oldest word to q on this edge (ignored when empty)
	output reg  [W-1:0]  q,			// last popped word
	output reg  [AW:0]   level,		// words stored, 0 to 2^AW
	output wire          full,
	output wire          empty
);
	localparam integer DEPTH = 1 << AW;

	reg [W-1:0]  mem [0:DEPTH-1];
	reg [AW-1:0] wr_ptr, rd_ptr;

	assign full  = (level == DEPTH[AW:0]);
	assign empty = (level == {(AW+1){1'b0}});

	wire do_wr = wr && !full;
	wire do_rd = rd && !empty;

	// The RAM: no reset, so Quartus can map it to block RAM. A read and a
	// write on the same edge never use the same address: a read needs a
	// stored word, and the write pointer is always past every stored word.
	always @(posedge clk) begin
		if (do_wr)
			mem[wr_ptr] <= d;
		if (do_rd)
			q <= mem[rd_ptr];
	end

	always @(posedge clk) begin
		if (!rst_n) begin
			wr_ptr <= {AW{1'b0}};
			rd_ptr <= {AW{1'b0}};
			level  <= {(AW+1){1'b0}};
		end else begin
			if (do_wr)
				wr_ptr <= wr_ptr + 1'b1;
			if (do_rd)
				rd_ptr <= rd_ptr + 1'b1;
			// Push and pop on the same edge leave the level unchanged.
			if (do_wr && !do_rd)
				level <= level + 1'b1;
			else if (do_rd && !do_wr)
				level <= level - 1'b1;
		end
	end
endmodule

`default_nettype wire
