// SPDX-License-Identifier: GPL-2.0-only
// Testbench for text_buf, on its two real clocks: 50 MHz writes, 25.175
// MHz reads. Checked:
//
//   - every one of the 4096 cells starts as a white space (0x020);
//   - a numbered pattern written to all 2400 visible cells reads back,
//     every cell, and the cells above 2399 stay blank;
//   - we = 0 writes nothing, whatever is on waddr and wdata;
//   - rewriting one cell changes that cell only;
//   - read latency is one clock: rdata follows raddr after one edge.
`timescale 1ns / 1ps
`default_nettype none

module tb_text_buf;
	`include "sim.vh"

	localparam integer CELLS = 2400;

	reg        wclk = 1'b0, rclk = 1'b0;
	reg        we = 1'b0;
	reg [11:0] waddr = 12'd0, raddr = 12'd0;
	reg [9:0]  wdata = 10'd0;
	wire [9:0] rdata;

	always #10 wclk = ~wclk;		// 50 MHz
	always #19.859 rclk = ~rclk;		// 25.175 MHz

	text_buf dut (
		.wclk(wclk), .we(we), .waddr(waddr), .wdata(wdata),
		.rclk(rclk), .raddr(raddr), .rdata(rdata)
	);

	function [9:0] pat(input integer a);
		pat = (a * 37 + 5) % 1024;
	endfunction

	// What cell a should hold now.
	reg [9:0] model [0:4095];

	task wr(input integer a, input [9:0] d);
		begin
			@(negedge wclk);
			waddr = a[11:0];
			wdata = d;
			we    = 1'b1;
			@(negedge wclk);
			we    = 1'b0;
			model[a] = d;
		end
	endtask

	// Scan all cells on the read clock and compare, one clock late.
	integer errs;
	task scan_all;
		integer a;
		begin
			errs = 0;
			for (a = 0; a < 4096; a = a + 1) begin
				@(negedge rclk) raddr = a[11:0];
				@(negedge rclk);
				if (rdata !== model[a]) begin
					if (errs < 3)
						$display("  cell %0d: got %03h, want %03h", a, rdata, model[a]);
					errs = errs + 1;
				end
			end
		end
	endtask

	integer a;
	initial begin
		for (a = 0; a < 4096; a = a + 1)
			model[a] = 10'h020;
		scan_all;
		`CHECK(errs == 0, "cells not blank at start");

		for (a = 0; a < CELLS; a = a + 1)
			wr(a, pat(a));
		scan_all;
		`CHECK(errs == 0, "pattern not read back");

		// we = 0: bus noise must not land.
		@(negedge wclk);
		for (a = 0; a < 200; a = a + 1) begin
			waddr = a[11:0];
			wdata = 10'h3FF;
			@(negedge wclk);
		end
		wr(1234, 10'h155);
		scan_all;
		`CHECK(errs == 0, "write without we, or a one-cell write hit others");

		// Read latency: alternate two cells every clock.
		@(negedge rclk) raddr = 12'd1234;
		@(negedge rclk) raddr = 12'd0;
		`CHECK(rdata === 10'h155, "rdata not one clock after raddr");
		@(negedge rclk) raddr = 12'd1234;
		`CHECK(rdata === pat(0), "rdata did not follow raddr");
		@(negedge rclk);
		`CHECK(rdata === 10'h155, "rdata did not follow raddr back");
		sim_finish;
	end
endmodule

`default_nettype wire
