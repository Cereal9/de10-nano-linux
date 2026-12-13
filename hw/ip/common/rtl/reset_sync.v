// SPDX-License-Identifier: GPL-2.0-only
// reset_sync: reset synchronizer, "asynchronous assert, synchronous release".
//
// Hardware: a chain of STAGES flip-flops with a constant 1 at the input. All
// of them are cleared at once by arst_n (asynchronous clear) and also start
// at 0 when the FPGA is configured (power-up value). Once arst_n is high,
// the 1 walks down the chain one clock at a time, so rst_n goes high
// STAGES clocks later and always exactly on a clock edge.
//
//   arst_n ‾‾‾\____/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
//   clk    _/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_
//   rst_n  ‾‾‾\______________/‾‾‾‾‾‾‾‾‾   low at once, high on a clk edge
//
// Why: if reset were released at a random moment relative to clk, some
// flip-flops could leave reset one cycle before others (or go metastable)
// and a state machine could start in a nonsense state. Releasing on a clock
// edge means every register that uses rst_n leaves reset on the same cycle.
// The extra stages give a flip-flop that caught arst_n changing mid-edge
// time to settle before anything uses it.
//
// Tie arst_n to 1'b1 for a power-on reset only.
`timescale 1ns / 1ps
`default_nettype none

module reset_sync #(
	parameter integer STAGES = 3		// >= 2
) (
	input  wire clk,
	input  wire arst_n,			// asynchronous reset in, active low
	output wire rst_n			// synchronous reset out, active low
);
	// Initial value = the registers' power-up state after configuration.
	reg [STAGES-1:0] sync = {STAGES{1'b0}};

	always @(posedge clk or negedge arst_n) begin
		if (!arst_n)
			sync <= {STAGES{1'b0}};
		else
			sync <= {sync[STAGES-2:0], 1'b1};
	end

	assign rst_n = sync[STAGES-1];
endmodule

`default_nettype wire
