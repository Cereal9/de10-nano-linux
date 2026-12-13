// SPDX-License-Identifier: GPL-2.0-only
// piso_reg: parallel-load, serial-out shift register, MSB first.
//
// Hardware: W D flip-flops, each with a 3-way mux in front: load (take d),
// shift (take the neighbour below), or hold. Load wins if both are set.
// dout is wired straight to the top flip-flop, so the serial output is a
// register output (no logic after it): clean edges on the pin.
//
//   d -> load ->  [q(W-1)] <- [q(W-2)] <- ... <- [q0] <- 0
//                     |
//                    dout
//
// After a load, dout shows bit W-1 at once; each shift_en brings the next
// lower bit to dout. After W shifts the register is empty and sends 0s.
//
// Typical use: transmitting SPI data (MOSI/SDI), UART TX, serialisers.
`timescale 1ns / 1ps
`default_nettype none

module piso_reg #(
	parameter integer W = 6			// width in bits
) (
	input  wire         clk,
	input  wire         rst_n,		// synchronous reset, active low
	input  wire         load,		// 1: q <= d on this edge
	input  wire [W-1:0] d,			// word to send
	input  wire         shift_en,	// 1: move the next bit to dout
	output wire         dout		// serial output = q[W-1]
);
	reg [W-1:0] q;

	assign dout = q[W-1];

	always @(posedge clk) begin
		if (!rst_n)
			q <= {W{1'b0}};
		else if (load)
			q <= d;
		else if (shift_en)
			q <= {q[W-2:0], 1'b0};	// shift up, fill with 0
	end
endmodule

`default_nettype wire
