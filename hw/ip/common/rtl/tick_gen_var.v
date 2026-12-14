// SPDX-License-Identifier: GPL-2.0-only
// tick_gen_var: periodic one-cycle pulse ("tick") every `div` clock cycles,
// where `div` is an input that can change while running.
//
// Same hardware as tick_gen (an up-counter, a comparator, a registered tick),
// but the comparator compares against the `div` input instead of a constant.
// Use it when software sets the rate, e.g. a sample-period register.
//
//   enable  ____/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
//   count   0   |0 |1 |2 | ... |div-1|0 |1 | ...
//   tick    ________/‾‾\_______________/‾‾\________     one cycle wide
//
// Changing `div`: the counter wraps when it reaches div-1 OR anything above
// it (a >= comparator, not ==). So if `div` shrinks below the current count,
// the period in progress ends on the next clock instead of running on for
// 2^W cycles until the counter overflows. The new period applies from the
// next wrap.
//
// div = 0 or 1 behaves as 1 (a tick every cycle is the fastest possible).
`timescale 1ns / 1ps
`default_nettype none

module tick_gen_var #(
	parameter integer W = 24		// width of div and the counter
) (
	input  wire         clk,
	input  wire         rst_n,		// synchronous reset, active low
	input  wire         enable,		// 0: stop and restart the period
	input  wire [W-1:0] div,		// tick period in clk cycles
	output reg          tick		// 1 for one cycle every div cycles
);
	reg  [W-1:0] count;
	// Last count of the period: div-1, but never below 0 (div = 0 acts as 1).
	wire [W-1:0] last = (div == {W{1'b0}}) ? {W{1'b0}} : div - 1'b1;
	wire         wrap = (count >= last);

	always @(posedge clk) begin
		if (!rst_n || !enable) begin
			count <= {W{1'b0}};
			tick  <= 1'b0;
		end else begin
			// As in tick_gen: tick is high for the one cycle after the
			// counter has been 0, so ticks are exactly div cycles apart.
			tick  <= (count == {W{1'b0}});
			count <= wrap ? {W{1'b0}} : count + 1'b1;
		end
	end
endmodule

`default_nettype wire
