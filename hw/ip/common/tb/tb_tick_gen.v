// SPDX-License-Identifier: GPL-2.0-only
// Tests tick_gen: tick is one cycle wide, exactly DIV cycles apart, comes
// one cycle after enable rises, and stops while enable is low.
`timescale 1ns / 1ps

module tb_tick_gen;
	`include "sim.vh"

	localparam integer DIV = 7;

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg  rst_n = 1'b0, enable = 1'b0;
	wire tick;

	tick_gen #(.DIV(DIV)) dut (.clk(clk), .rst_n(rst_n), .enable(enable), .tick(tick));

	// Count clocks and remember when the last tick was.
	integer cycle = 0, last = -1, ticks = 0;
	reg     tick_d = 1'b0;
	always @(posedge clk) begin
		cycle  <= cycle + 1;
		tick_d <= tick;
		if (rst_n && tick === 1'bx)
			`CHECK(0, "tick is X")
		if (tick) begin
			`CHECK(!tick_d, "tick longer than one cycle")
			if (last >= 0)
				`CHECK(cycle - last == DIV, "ticks not DIV cycles apart")
			last  <= cycle;
			ticks <= ticks + 1;
		end
	end

	integer t0;
	initial begin
		repeat (3) @(posedge clk);
		rst_n = 1'b1;
		repeat (3) @(posedge clk);
		`CHECK(ticks == 0, "tick while disabled")

		// First tick one clock after enable.
		@(negedge clk) enable = 1'b1;
		@(posedge clk); #1;
		`CHECK(tick == 1'b1, "first tick not one cycle after enable")

		// Ticks at +0, +DIV, ... +10*DIV; the monitor counts each one
		// on the edge after it, so wait one more edge.
		repeat (10 * DIV + 1) @(posedge clk);
		#1;				// after the monitor has updated
		`CHECK(ticks == 11, "wrong number of ticks in 10 periods")

		// Disabled: no ticks; re-enabled: starts again at once.
		@(negedge clk) enable = 1'b0;
		@(posedge clk) #1 t0 = ticks;	// let a tick in flight be counted
		repeat (3 * DIV) @(posedge clk);
		`CHECK(ticks == t0, "tick while disabled")
		last = -1;			// new period starts on re-enable
		@(negedge clk) enable = 1'b1;
		@(posedge clk); #1;
		`CHECK(tick == 1'b1, "no tick right after re-enable")
		repeat (3 * DIV) @(posedge clk);
		sim_finish;
	end
endmodule
