// SPDX-License-Identifier: GPL-2.0-only
// Tests sync_fifo with a small depth (8 words) so every edge case is quick to
// reach: reset, fill to full, a write while full is dropped, drain in order,
// a read while empty is ignored, push and pop on the same edge, the pointers
// wrapping around the RAM many times, and a random run against a model.
`timescale 1ns / 1ps

module tb_sync_fifo;
	`include "sim.vh"

	localparam integer W = 16, AW = 3, DEPTH = 1 << AW;

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg          rst_n = 1'b0, wr = 1'b0, rd = 1'b0;
	reg  [W-1:0] d = 0;
	wire [W-1:0] q;
	wire [AW:0]  level;
	wire         full, empty;

	sync_fifo #(.W(W), .AW(AW)) dut (
		.clk(clk), .rst_n(rst_n), .wr(wr), .d(d), .rd(rd),
		.q(q), .level(level), .full(full), .empty(empty)
	);

	// Model: what the FIFO should hold, oldest first.
	reg [W-1:0] model [0:4*DEPTH-1];
	integer head = 0, tail = 0;	// model holds model[head..tail-1]
	reg [W-1:0] expect_q = 0;
	integer i, n;

	// One clock cycle with the given inputs, set on the falling edge. After
	// it, updates the model the way the FIFO should have.
	task cycle(input do_wr, input [W-1:0] data, input do_rd);
		reg will_wr, will_rd;
		begin
			@(negedge clk) begin wr = do_wr; d = data; rd = do_rd; end
			will_wr = do_wr && (tail - head) < DEPTH;
			will_rd = do_rd && (tail - head) > 0;
			if (will_rd) begin
				expect_q = model[head % (4*DEPTH)];
				head = head + 1;
			end
			if (will_wr) begin
				model[tail % (4*DEPTH)] = data;
				tail = tail + 1;
			end
			@(negedge clk) begin wr = 1'b0; rd = 1'b0; end
			`CHECK(level == tail - head, "level differs from the model")
			`CHECK(full == (tail - head == DEPTH), "full flag wrong")
			`CHECK(empty == (tail == head), "empty flag wrong")
			`CHECK(q == expect_q, "q is not the oldest word")
		end
	endtask

	initial begin
		repeat (2) @(posedge clk);
		#1 `CHECK(level == 0 && empty && !full, "not empty after reset")
		rst_n = 1'b1;

		// Fill to full, then one write too many: it must be dropped.
		for (i = 0; i < DEPTH; i = i + 1)
			cycle(1, 16'h100 + i, 0);
		`CHECK(full && level == DEPTH, "not full after DEPTH writes")
		cycle(1, 16'hDEAD, 0);
		`CHECK(level == DEPTH, "write while full changed the level")

		// Drain: words come out in the order they went in, never 0xDEAD.
		for (i = 0; i < DEPTH; i = i + 1) begin
			cycle(0, 0, 1);
			`CHECK(q == 16'h100 + i, "drained out of order")
		end
		`CHECK(empty, "not empty after draining")

		// Read while empty: q keeps the last word, level stays 0.
		cycle(0, 0, 1);
		`CHECK(q == 16'h100 + DEPTH - 1 && level == 0, "read while empty changed q or level")

		// Push and pop on the same edge with words stored: level unchanged.
		cycle(1, 16'hA1, 0);
		cycle(1, 16'hA2, 0);
		cycle(1, 16'hA3, 1);
		`CHECK(q == 16'hA1 && level == 2, "simultaneous push and pop")

		// Push and pop on the same edge when empty: only the push happens.
		cycle(0, 0, 1);
		cycle(0, 0, 1);
		`CHECK(empty, "not empty before the empty push+pop test")
		cycle(1, 16'hB0, 1);
		`CHECK(level == 1, "pop happened on an empty FIFO")
		cycle(0, 0, 1);
		`CHECK(q == 16'hB0, "word pushed while empty was lost")

		// Push and pop on the same edge when full: only the pop happens.
		for (i = 0; i < DEPTH; i = i + 1)
			cycle(1, 16'hC0 + i, 0);
		cycle(1, 16'hEEEE, 1);
		`CHECK(level == DEPTH - 1 && q == 16'hC0, "push+pop when full")
		while (tail != head)
			cycle(0, 0, 1);

		// Random traffic: the pointers wrap the 8-word RAM many times. The
		// model checks every cycle.
		n = 0;
		for (i = 0; i < 2000; i = i + 1) begin
			cycle($urandom % 3 != 0, n[W-1:0], $urandom % 2);
			n = n + 1;
		end

		// Reset in the middle empties it.
		cycle(1, 16'h1234, 0);
		@(negedge clk) rst_n = 1'b0;
		@(negedge clk) rst_n = 1'b1;
		`CHECK(empty && level == 0, "reset did not empty the FIFO")
		sim_finish;
	end
endmodule
