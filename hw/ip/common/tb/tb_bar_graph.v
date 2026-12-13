// SPDX-License-Identifier: GPL-2.0-only
// Tests bar_graph: every 12-bit value gives the right number of LEDs, as a
// solid bar from led[0]; LEDs change only when load is 1.
`timescale 1ns / 1ps

module tb_bar_graph;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg         rst_n = 1'b0, load = 1'b0;
	reg  [11:0] value = 12'd0;
	wire [7:0]  led;

	bar_graph #(.W(12)) dut (.clk(clk), .rst_n(rst_n), .load(load), .value(value), .led(led));

	// Expected: round(value / 512), as a thermometer code.
	function [7:0] expect_bar(input integer v);
		integer n;
		begin
			n = (v + 256) / 512;
			expect_bar = (n >= 8) ? 8'hFF : ((8'd1 << n) - 8'd1);
		end
	endfunction

	integer v, bad = 0;
	initial begin
		repeat (2) @(posedge clk);
		rst_n = 1'b1;
		#1 `CHECK(led == 8'd0, "LEDs not off after reset")

		// All 4096 values.
		for (v = 0; v < 4096; v = v + 1) begin
			@(negedge clk) begin value = v[11:0]; load = 1'b1; end
			@(negedge clk) load = 1'b0;
			if (led !== expect_bar(v)) begin
				if (bad < 5) $display("value %0d: led %b, expected %b", v, led, expect_bar(v));
				bad = bad + 1;
			end
		end
		`CHECK(bad == 0, "wrong bar for some values")

		// Spot checks at the edges of each step.
		@(negedge clk) begin value = 12'd255; load = 1'b1; end
		@(negedge clk) begin load = 1'b0; value = 12'd4095; end
		`CHECK(led == 8'b0000_0000, "255 should light nothing")
		repeat (3) @(negedge clk);
		`CHECK(led == 8'b0000_0000, "LEDs changed without load")
		@(negedge clk) load = 1'b1;
		@(negedge clk) load = 1'b0;
		`CHECK(led == 8'b1111_1111, "4095 should light all 8")
		sim_finish;
	end
endmodule
