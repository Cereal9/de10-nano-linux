// SPDX-License-Identifier: GPL-2.0-only
// Testbench for scope_frame_buf, on its two real clocks: 50 MHz writes,
// 25.175 MHz reads.
//
// The reader scans all columns over and over (as the display does) and
// checks each word against what should be on screen; the writer fills
// banks with numbered patterns. Checked:
//
//   - before the first swap the screen shows bank 1, all zero;
//   - after done and before swap, the screen keeps the old picture and
//     ready stays 0 (however long the swap takes);
//   - swap with a full bank waiting: the next scan shows the new pattern,
//     every column of it; ready comes back within a few clocks;
//   - swap with nothing waiting changes nothing;
//   - the writer's next bank is the other one: writing it doesn't touch
//     the screen;
//   - read latency is one clock;
//   - a write on the first clock ready is back goes to the back bank
//     (ready must not rise before the bank flips).
`timescale 1ns / 1ps
`default_nettype none

module tb_scope_frame_buf;
	`include "sim.vh"

	localparam integer CW = 10, COLS = 640;

	reg         wclk = 1'b0, rclk = 1'b0;
	reg         wrst_n = 1'b0, rrst_n = 1'b0;
	reg         we = 1'b0, done = 1'b0, swap = 1'b0;
	reg  [9:0]  waddr = 10'd0, raddr = 10'd0;
	reg  [23:0] wdata = 24'd0;
	wire        ready;
	wire [23:0] rdata;

	always #10 wclk = ~wclk;		// 50 MHz
	always #19.859 rclk = ~rclk;		// 25.175 MHz

	scope_frame_buf #(.CW(CW)) dut (
		.wclk(wclk), .wrst_n(wrst_n), .we(we), .waddr(waddr), .wdata(wdata),
		.done(done), .ready(ready),
		.rclk(rclk), .rrst_n(rrst_n), .raddr(raddr), .rdata(rdata), .swap(swap)
	);

	// What the screen should show: pattern number (0 = all zero) and the
	// word for column c of pattern p.
	integer shown = 0;
	function [23:0] word;
		input integer p, c;
		word = (p == 0) ? 24'd0 : (p * 24'h1000 + c);
	endfunction

	// --- Reader: scan columns continuously, check the word 1 clock later ----
	reg        scanning = 1'b0;
	reg [9:0]  prev_addr;
	reg        prev_ok = 1'b0;
	integer    rd_errs = 0, scans = 0;
	always @(posedge rclk) begin
		if (prev_ok && rdata !== word(shown, prev_addr)) begin
			if (rd_errs < 3)
				$display("  read col %0d: %h, want %h (pattern %0d)",
					 prev_addr, rdata, word(shown, prev_addr), shown);
			rd_errs = rd_errs + 1;
		end
		prev_ok   <= scanning;
		prev_addr <= raddr;
		if (scanning) begin
			raddr <= (raddr == COLS - 1) ? 10'd0 : raddr + 1'b1;
			if (raddr == COLS - 1)
				scans = scans + 1;
		end
	end

	// --- Writer ----------------------------------------------------------------
	integer c;
	task fill;			// write pattern p into the back bank, then done
		input integer p;
		begin
			for (c = 0; c < COLS; c = c + 1) begin
				@(negedge wclk);
				we = 1'b1; waddr = c[9:0]; wdata = word(p, c);
			end
			@(negedge wclk); we = 1'b0; done = 1'b1;
			@(negedge wclk); done = 1'b0;
		end
	endtask

	// One swap pulse, between reads of a whole scan (as vertical blanking
	// is): the reader stops, swap, the reader starts again from column 0.
	task do_swap;
		input integer expect_new;	// pattern on screen after it
		begin
			@(negedge rclk); scanning = 1'b0;
			@(negedge rclk); @(negedge rclk);
			swap = 1'b1;
			@(negedge rclk); swap = 1'b0;
			shown = expect_new;
			raddr = 10'd0;
			@(negedge rclk); scanning = 1'b1;
		end
	endtask

	integer t, n;
	initial begin
		repeat (4) @(posedge wclk);
		wrst_n = 1'b1;
		rrst_n = 1'b1;
		@(negedge rclk); scanning = 1'b1;

		// Before any swap: bank 1, zeros. ready is 1.
		n = scans; wait (scans == n + 2);
		`CHECK(ready === 1'b1, "ready not 1 at start");

		// Pattern 1 written: screen unchanged, ready 0 for a long time.
		fill(1);
		@(posedge wclk); #1;
		`CHECK(ready === 1'b0, "ready still 1 after done");
		n = scans; wait (scans == n + 3);
		`CHECK(ready === 1'b0, "ready came back without a swap");

		// Swap: pattern 1 on screen; ready back within 10 write clocks.
		// A write on the very first clock ready is 1 must already go to
		// the other bank: the screen keeps pattern 1 (the reader checks).
		t = 0;
		fork
			do_swap(1);
			begin		// the writer, from the edge ready rises
				@(posedge ready);
				@(negedge wclk);
				we = 1'b1; waddr = 10'd5; wdata = word(9, 5);
				@(negedge wclk); we = 1'b0;
			end
			begin		// ready back soon after the swap
				@(negedge swap);
				while (ready !== 1'b1 && t < 50) begin
					@(posedge wclk); t = t + 1;
				end
			end
		join
		`CHECK(ready === 1'b1 && t <= 10, "ready did not come back after the swap");
		n = scans; wait (scans == n + 2);

		// Swap with nothing waiting: no change
		do_swap(1);
		n = scans; wait (scans == n + 2);

		// Pattern 2 goes into the other bank: screen keeps pattern 1
		fill(2);
		n = scans; wait (scans == n + 2);
		do_swap(2);
		n = scans; wait (scans == n + 2);

		// And back: pattern 3, the screen keeps 2 until the swap
		fill(3);
		n = scans; wait (scans == n + 1);
		do_swap(3);
		n = scans; wait (scans == n + 2);

		`CHECK(rd_errs == 0, "the screen showed a wrong word");
		$display("scope_frame_buf: %0d scans of %0d columns, 3 patterns, %0d read errors",
			 scans, COLS, rd_errs);
		sim_finish;
	end

	initial begin
		#20_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
