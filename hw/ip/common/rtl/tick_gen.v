// SPDX-License-Identifier: GPL-2.0-only
// tick_gen: periodic one-cycle pulse ("tick") every DIV clock cycles.
//
// Hardware: a free-running up-counter (PW flip-flops plus an incrementer)
// with a comparator that wraps it back to 0 at DIV-1, and one more flip-flop
// that registers the tick, so the output comes straight from a flip-flop
// (glitch-free, and easy for timing analysis).
//
//   enable  ____/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
//   count   0   |0 |1 |2 | ... |DIV-1|0 |1 | ...
//   tick    ________/‾‾\_______________/‾‾\________     one cycle wide
//
// While enable is low the counter is held at 0, so the first tick comes one
// clock after enable rises and the next ones exactly DIV cycles apart.
//
// Typical use: sample-rate timers, LED blink rates, debounce intervals.
`timescale 1ns / 1ps
`default_nettype none

module tick_gen #(
	parameter integer DIV = 5000		// tick period in clk cycles, >= 2
) (
	input  wire clk,
	input  wire rst_n,			// synchronous reset, active low
	input  wire enable,			// 0: stop and restart the period
	output reg  tick			// 1 for one cycle every DIV cycles
);
	// Counter width: just enough bits to hold DIV-1.
	localparam integer PW = (DIV > 1) ? $clog2(DIV) : 1;
	localparam integer  LAST_I = DIV - 1;
	localparam [PW-1:0] LAST   = LAST_I[PW-1:0];

	reg [PW-1:0] count;

	always @(posedge clk) begin
		if (!rst_n || !enable) begin
			count <= {PW{1'b0}};
			tick  <= 1'b0;
		end else begin
			// The tick flip-flop loads "count is 0" each cycle, so it is
			// high for exactly the one cycle after the counter wraps.
			tick  <= (count == {PW{1'b0}});
			count <= (count == LAST) ? {PW{1'b0}} : count + 1'b1;
		end
	end
endmodule

`default_nettype wire
