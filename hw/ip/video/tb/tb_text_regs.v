// SPDX-License-Identifier: GPL-2.0-only
// Tests text_regs on its own, through the bus (hw/sim/avalon.vh), with the
// write port to text_buf watched by a small model of the RAM. Checks:
//
//   - ID (version 1.1), GEOM (COLS x ROWS) and the reset values of CTRL (ENABLE = 1) and
//     ADDR (0);
//   - CTRL.ENABLE writes, reads back and drives `enable`;
//   - ADDR writes and reads back, all 13 bits and no more; each DATA write lands in that cell, with
//     char = writedata[6:0] and colour = writedata[10:8], one buf_we pulse a
//     write, and ADDR steps by one;
//   - ADDR wraps from the last cell (COLS * ROWS - 1) to 0;
//   - other bits of writedata (7, 11 and up) don't reach the cell;
//   - DATA and reserved addresses read 0; reads write nothing;
//   - reset puts CTRL and ADDR back.
//
// This file runs 80 x 30 (640x480); tb_text_regs_720 includes it and runs
// hw/adc's 160 x 45 since F6.
`timescale 1ns / 1ps
`default_nettype none

module tb_text_regs #(
	parameter integer COLS = 80,
	parameter integer ROWS = 30
);
	`include "sim.vh"

	localparam integer LAST = COLS * ROWS - 1;

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg         rst_n = 1'b0;
	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	wire        buf_we, enable;
	wire [12:0] buf_waddr;
	wire [9:0]  buf_wdata;

	`include "avalon.vh"

	text_regs #(.COLS(COLS), .ROWS(ROWS)) dut (
		.clk(clk), .rst_n(rst_n),
		.address(av_address), .read(av_read), .write(av_write),
		.writedata(av_writedata), .readdata(av_readdata),
		.buf_we(buf_we), .buf_waddr(buf_waddr), .buf_wdata(buf_wdata),
		.enable(enable)
	);

	// The RAM as text_buf would hold it, and a count of write pulses.
	reg [9:0] cells [0:8191];
	integer   n_we = 0;
	always @(posedge clk) begin
		if (buf_we) begin
			cells[buf_waddr] <= buf_wdata;
			n_we = n_we + 1;
		end
	end

	reg [31:0] v;
	integer    i, n0;
	initial begin
		for (i = 0; i < 8192; i = i + 1)
			cells[i] = 10'h3FF;		// not anything the test writes
		repeat (3) @(posedge clk);
		rst_n = 1'b1;

		// ---- Reset values, ID, GEOM ----
		bus_read(8'h00, v); `CHECK(v == 32'h5458_0101, "ID");
		bus_read(8'h04, v); `CHECK(v == 32'd1, "CTRL reset value");
		`CHECK(enable === 1'b1, "enable not 1 after reset");
		bus_read(8'h08, v); `CHECK(v == ROWS * 256 + COLS, "GEOM: rows, columns");
		bus_read(8'h0C, v); `CHECK(v == 32'd0, "ADDR reset value");

		// ---- CTRL ----
		bus_write(8'h04, 32'hFFFF_FFFE);
		bus_read(8'h04, v); `CHECK(v == 32'd0, "CTRL.ENABLE not cleared");
		`CHECK(enable === 1'b0, "enable still 1");
		bus_write(8'h04, 32'd1);
		bus_read(8'h04, v); `CHECK(v == 32'd1, "CTRL.ENABLE not set");
		`CHECK(enable === 1'b1, "enable not back to 1");

		// ---- ADDR is 13 bits: bit 12 kept, bits 13 and up dropped ----
		bus_write(8'h0C, 32'hFFFF_F0A5);
		bus_read(8'h0C, v); `CHECK(v == 32'h0000_10A5, "ADDR not 13 bits");

		// ---- A string at row 2, column 5 (cell 165) ----
		bus_write(8'h0C, 32'd165);
		bus_read(8'h0C, v); `CHECK(v == 32'd165, "ADDR read back");
		n0 = n_we;
		bus_write(8'h10, 32'h0000_0048);		// 'H', white
		bus_write(8'h10, 32'h0000_0169);		// 'i', yellow
		bus_write(8'h10, 32'hFFFF_F7A1);		// '!' (0x21), grey; bit 7, 11+ set
		bus_write(8'h10, 32'h0000_0221);		// '!', cyan
		repeat (2) @(posedge clk);
		`CHECK(n_we - n0 == 4, "one buf_we pulse per DATA write");
		`CHECK(cells[165] === 10'h048, "cell 165");
		`CHECK(cells[166] === {3'd1, 7'h69}, "cell 166: colour from bits 10:8");
		`CHECK(cells[167] === {3'd7, 7'h21}, "cell 167: bits 7 and 11+ must not leak");
		`CHECK(cells[168] === {3'd2, 7'h21}, "cell 168");
		`CHECK(cells[164] === 10'h3FF && cells[169] === 10'h3FF, "neighbours written");
		bus_read(8'h0C, v); `CHECK(v == 32'd169, "ADDR did not step once a write");

		// ---- Wrap: the last two cells, then 0 ----
		bus_write(8'h0C, LAST - 1);
		bus_write(8'h10, 32'h0000_0031);
		bus_write(8'h10, 32'h0000_0032);
		bus_read(8'h0C, v); `CHECK(v == 32'd0, "ADDR did not wrap after the last cell");
		bus_write(8'h10, 32'h0000_0033);
		repeat (2) @(posedge clk);
		`CHECK(cells[LAST-1] === 10'h031 && cells[LAST] === 10'h032, "last two cells");
		`CHECK(cells[0] === 10'h033, "write after the wrap not in cell 0");
		`CHECK(cells[LAST+1] === 10'h3FF, "a write landed past the last cell");
		bus_read(8'h0C, v); `CHECK(v == 32'd1, "ADDR after the wrap");

		// ---- Reads: DATA and reserved read 0 and write nothing ----
		n0 = n_we;
		bus_read(8'h10, v); `CHECK(v == 32'd0, "DATA reads 0");
		for (i = 8'h14; i < 8'h40; i = i + 4) begin
			bus_read(i[7:0], v);
			`CHECK(v == 32'd0, "reserved register not 0");
		end
		bus_write(8'h14, 32'h41);			// reserved: ignored
		repeat (2) @(posedge clk);
		`CHECK(n_we == n0, "a read or reserved write wrote the RAM");
		bus_read(8'h0C, v); `CHECK(v == 32'd1, "ADDR moved without a DATA write");

		// ---- Reset puts it back ----
		bus_write(8'h04, 32'd0);
		@(negedge clk) rst_n = 1'b0;
		repeat (2) @(posedge clk);
		@(negedge clk) rst_n = 1'b1;
		bus_read(8'h04, v); `CHECK(v == 32'd1, "CTRL after reset");
		bus_read(8'h0C, v); `CHECK(v == 32'd0, "ADDR after reset");
		sim_finish;
	end
endmodule

`default_nettype wire
