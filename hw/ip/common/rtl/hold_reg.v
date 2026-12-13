// SPDX-License-Identifier: GPL-2.0-only
// hold_reg: output register with a valid strobe.
//
// Hardware: W D flip-flops with a load enable (a 2-to-1 hold/load mux in
// front of each), plus one flip-flop that delays `load` by a cycle so that
// `valid` is high in exactly the cycle the new q appears.
//
//   load   __/‾‾\______
//   d      ==X D1 X====      (only sampled while load is 1)
//   q      =====X D1 ===     holds D1 until the next load
//   valid  _____/‾‾\___      one cycle, lined up with the new q
//
// This is the usual "data + valid" handshake: a downstream block (a FIFO, a
// bus register, an LED driver) takes q on any cycle where valid is 1.
`timescale 1ns / 1ps
`default_nettype none

module hold_reg #(
	parameter integer W = 15		// width in bits
) (
	input  wire         clk,
	input  wire         rst_n,		// synchronous reset, active low
	input  wire         load,		// 1: capture d on this edge
	input  wire [W-1:0] d,
	output reg  [W-1:0] q,			// last captured value
	output reg          valid		// 1 for the cycle q is new
);
	always @(posedge clk) begin
		if (!rst_n) begin
			q     <= {W{1'b0}};
			valid <= 1'b0;
		end else begin
			valid <= load;
			if (load)
				q <= d;
		end
	end
endmodule

`default_nettype wire
