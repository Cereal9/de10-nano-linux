// SPDX-License-Identifier: GPL-2.0-only
// Tests hold_reg: q takes d only on load, holds otherwise, and valid is high
// for exactly the cycle the new q appears.
`timescale 1ns / 1ps

module tb_hold_reg;
	`include "sim.vh"

	localparam integer W = 8;

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg          rst_n = 1'b0, load = 1'b0;
	reg  [W-1:0] d = 0;
	wire [W-1:0] q;
	wire         valid;

	hold_reg #(.W(W)) dut (.clk(clk), .rst_n(rst_n), .load(load), .d(d), .q(q), .valid(valid));

	initial begin
		repeat (2) @(posedge clk);
		#1 `CHECK(q == 0 && valid == 0, "not cleared by reset")
		rst_n = 1'b1;

		@(negedge clk) begin d = 8'h5A; load = 1'b1; end
		@(negedge clk) begin load = 1'b0; d = 8'hFF; end
		`CHECK(q == 8'h5A && valid == 1'b1, "q/valid wrong the cycle after load")
		@(negedge clk);
		`CHECK(q == 8'h5A && valid == 1'b0, "q did not hold, or valid longer than one cycle")
		repeat (3) @(negedge clk) d = d + 1'b1;
		`CHECK(q == 8'h5A && valid == 1'b0, "q changed without load")

		// Back-to-back loads: valid stays high, q follows.
		@(negedge clk) begin d = 8'h01; load = 1'b1; end
		@(negedge clk) d = 8'h02;
		`CHECK(q == 8'h01 && valid, "first of two loads")
		@(negedge clk) load = 1'b0;
		`CHECK(q == 8'h02 && valid, "second of two loads")
		@(negedge clk);
		`CHECK(!valid, "valid stuck high")
		sim_finish;
	end
endmodule
