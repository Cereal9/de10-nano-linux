// SPDX-License-Identifier: GPL-2.0-only
// Tests reset_sync: rst_n starts low at power-up, goes high STAGES clocks
// later on a clock edge, drops at once (no clock needed) when arst_n goes
// low, and is released on a clock edge again.
`timescale 1ns / 1ps

module tb_reset_sync;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg  arst_n = 1'b1;
	wire rst_n;

	reset_sync #(.STAGES(3)) dut (.clk(clk), .arst_n(arst_n), .rst_n(rst_n));

	// Every change of rst_n from 0 to 1 must happen right at a clock edge.
	always @(posedge rst_n)
		`CHECK(clk === 1'b1 && $realtime - $floor($realtime / 20) * 20 == 10,
		       "rst_n released between clock edges")

	initial begin
		#1 `CHECK(rst_n === 1'b0, "not in reset at power-up")
		repeat (2) @(posedge clk); #1;
		`CHECK(rst_n === 1'b0, "released before STAGES clocks")
		@(posedge clk); #1;
		`CHECK(rst_n === 1'b1, "not released after STAGES clocks")

		// Assert between clock edges: rst_n must follow without a clock.
		@(negedge clk) #3 arst_n = 1'b0;
		#1 `CHECK(rst_n === 1'b0, "reset not asserted asynchronously")
		#4 arst_n = 1'b1;		// release mid-cycle
		repeat (2) @(posedge clk); #1;
		`CHECK(rst_n === 1'b0, "released early after arst_n")
		@(posedge clk); #1;
		`CHECK(rst_n === 1'b1, "not released after arst_n")
		sim_finish;
	end
endmodule
