// SPDX-License-Identifier: GPL-2.0-only
// Tests tick_gen_var: ticks are one cycle wide and exactly `div` cycles
// apart for several values of div, a new div applies from the next wrap,
// shrinking div below the running count ends the period at once (no 2^W
// cycle stall), div = 0 and 1 tick every cycle, and enable = 0 stops it.
`timescale 1ns / 1ps

module tb_tick_gen_var;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg        rst_n = 1'b0, enable = 1'b0;
	reg  [7:0] div = 8'd5;
	wire       tick;

	tick_gen_var #(.W(8)) dut (
		.clk(clk), .rst_n(rst_n), .enable(enable), .div(div), .tick(tick)
	);

	// Gap between the last two ticks, and how many there were.
	integer cycle = 0, last = -1, gap = 0, ticks = 0;
	always @(posedge clk) begin
		cycle <= cycle + 1;
		if (rst_n && tick === 1'bx)
			`CHECK(0, "tick is X")
		if (tick) begin
			if (last >= 0)
				gap <= cycle - last;
			last  <= cycle;
			ticks <= ticks + 1;
		end
	end

	// Run n ticks at the current div and check each gap is `want`.
	task expect_period(input integer n, input integer want);
		integer i, t;
		begin
			for (i = 0; i < n; i = i + 1) begin
				t = ticks;
				while (ticks == t)
					@(posedge clk);
				#1;
				if (i > 0 && gap != want) begin
					`CHECK(0, "wrong tick period")
					$display("     div %0d: gap %0d, expected %0d", div, gap, want);
				end
			end
		end
	endtask

	integer t0, i;
	initial begin
		repeat (3) @(posedge clk);
		rst_n = 1'b1;
		@(negedge clk) enable = 1'b1;

		expect_period(5, 5);

		// Grow and shrink the period between ticks.
		div = 8'd12;
		expect_period(1, 0);		// the period in progress may be either
		expect_period(4, 12);
		div = 8'd3;
		expect_period(1, 0);
		expect_period(4, 3);

		// Shrink below the running count: with an == comparator the
		// counter would run on to 255 and wrap; with >= it wraps at once.
		div = 8'd200;
		expect_period(1, 0);
		expect_period(1, 0);		// now in a 200-cycle period
		repeat (100) @(posedge clk);	// count is about 100
		t0 = cycle;
		div = 8'd10;
		expect_period(1, 0);
		`CHECK(cycle - t0 < 12, "shrinking div below the count stalled the counter")
		expect_period(4, 10);

		// div = 1 and div = 0: a tick on every cycle.
		div = 8'd1;
		expect_period(1, 0);
		expect_period(5, 1);
		div = 8'd0;
		expect_period(5, 1);

		// enable = 0 stops the ticks.
		div = 8'd4;
		@(negedge clk) enable = 1'b0;
		@(posedge clk) #1 t0 = ticks;
		repeat (20) @(posedge clk);
		`CHECK(ticks == t0, "tick while disabled")
		sim_finish;
	end

	initial begin
		#200_000;
		`CHECK(0, "timeout")
		sim_finish;
	end
endmodule
