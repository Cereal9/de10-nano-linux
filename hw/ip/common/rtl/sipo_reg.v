// SPDX-License-Identifier: GPL-2.0-only
// sipo_reg: serial-in, parallel-out shift register, MSB first.
//
// Hardware: W D flip-flops in a chain. Each one has a 2-to-1 mux in front:
// hold (feed back its own Q) or shift (take the neighbour's Q). The mux
// select is shift_en, so the chain only moves on cycles where shift_en is 1.
//
//   din -> [q0] -> [q1] -> ... -> [q(W-1)]      q = {q(W-1) ... q1, q0}
//
// After W shifts the first bit received (the MSB) is in q[W-1] and the last
// one in q[0], so q reads as the word that was sent MSB first.
//
// Typical use: receiving SPI data (MISO/SDO), UART RX, deserialisers.
`timescale 1ns / 1ps
`default_nettype none

module sipo_reg #(
	parameter integer W = 12		// width in bits
) (
	input  wire         clk,
	input  wire         rst_n,		// synchronous reset, active low
	input  wire         shift_en,	// 1: shift din in on this edge
	input  wire         din,		// serial input
	output reg  [W-1:0] q			// parallel output
);
	always @(posedge clk) begin
		if (!rst_n)
			q <= {W{1'b0}};
		else if (shift_en)
			q <= {q[W-2:0], din};	// move every bit up one, din in at 0
	end
endmodule

`default_nettype wire
