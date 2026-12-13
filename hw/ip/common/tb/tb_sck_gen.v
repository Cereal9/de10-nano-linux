// SPDX-License-Identifier: GPL-2.0-only
// Tests sck_gen: SCK idles low, has a 50 % duty cycle of 2*HALF clk cycles,
// and `rise`/`fall` are high in exactly the cycle before SCK changes.
// Run with two HALF values (fastest and a slower one).
`timescale 1ns / 1ps

module tb_sck_gen;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg rst_n = 1'b0, run = 1'b0;
	wire sck1, rise1, fall1, sck3, rise3, fall3;

	sck_gen #(.HALF(1)) dut1 (.clk(clk), .rst_n(rst_n), .run(run), .sck(sck1), .rise(rise1), .fall(fall1));
	sck_gen #(.HALF(3)) dut3 (.clk(clk), .rst_n(rst_n), .run(run), .sck(sck3), .rise(rise3), .fall(fall3));

	// Generic checker, one per instance: the strobe seen before an edge must
	// match what SCK did on that edge, and SCK must stay at each level for
	// HALF cycles.
	task automatic check_edge(input integer half, input sck_before, input sck_now,
				  input rise_before, input fall_before, inout integer level_cycles);
		begin
			`CHECK(rise_before == (!sck_before && sck_now), "rise does not predict SCK going high")
			`CHECK(fall_before == (sck_before && !sck_now), "fall does not predict SCK going low")
			if (sck_now != sck_before) begin
				if (level_cycles != 0)	// skip the first level after run
					`CHECK(level_cycles == half, "SCK level not HALF cycles long")
				level_cycles = 1;
			end else if (level_cycles != 0)
				level_cycles = level_cycles + 1;
		end
	endtask

	reg     s1, r1, f1, s3, r3, f3;
	integer n1 = 0, n3 = 0, rises1 = 0;
	always @(posedge clk) begin
		s1 = sck1; r1 = rise1; f1 = fall1;	// values before this edge
		s3 = sck3; r3 = rise3; f3 = fall3;
		#1;
		if (rst_n && run) begin
			check_edge(1, s1, sck1, r1, f1, n1);
			check_edge(3, s3, sck3, r3, f3, n3);
			if (r1) rises1 = rises1 + 1;
		end
		if (!run) begin
			`CHECK(!rise1 && !fall1 && !rise3 && !fall3, "strobes while stopped")
			n1 = 0; n3 = 0;
		end
	end

	initial begin
		repeat (3) @(posedge clk);
		rst_n = 1'b1;
		repeat (3) @(posedge clk); #1;
		`CHECK(sck1 == 0 && sck3 == 0, "SCK not low at idle")

		@(negedge clk) run = 1'b1;
		repeat (24) @(posedge clk);	// 4 periods of the slow one
		`CHECK(rises1 == 12, "HALF=1: wrong number of SCK pulses")

		// Stop mid-pulse: SCK must return low at once.
		@(negedge clk) run = 1'b0;
		@(posedge clk); #1;
		`CHECK(sck1 == 0 && sck3 == 0, "SCK not low after run drops")
		repeat (5) @(posedge clk);
		sim_finish;
	end
endmodule
