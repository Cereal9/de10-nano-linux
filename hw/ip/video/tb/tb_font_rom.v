// SPDX-License-Identifier: GPL-2.0-only
// Testbench for font_rom, the generated glyph ROM.
//
// The expected values are copied from the kernel's lib/fonts/font_8x16.c,
// not from font_rom.v, so they check the generator as well:
//
//   - five glyphs byte for byte: 'A', '0', 'g' (a descender), '~' (ink in
//     row 1) and 0x7F (CP437's house, the last glyph);
//   - space and NUL are blank;
//   - all 2048 bytes: number of ink pixels (3951) and a position-weighted
//     sum, sum of (addr + 1) * byte (128405533), both computed from the C
//     file. A byte moved, dropped or changed changes one of them;
//   - the read is registered: data changes on the clock after addr, and
//     holds when addr is held.
`timescale 1ns / 1ps
`default_nettype none

module tb_font_rom;
	`include "sim.vh"

	reg        clk = 1'b0;
	reg [10:0] addr = 11'd0;
	wire [7:0] data;
	always #20 clk = ~clk;

	font_rom dut (.clk(clk), .addr(addr), .data(data));

	// Read one byte: present addr, one clock, sample.
	task rd(input [10:0] a, output [7:0] v);
		begin
			@(negedge clk) addr = a;
			@(negedge clk) v = data;
		end
	endtask

	task glyph(input [6:0] c, input [127:0] rows);
		integer r;
		reg [7:0] v;
		begin
			for (r = 0; r < 16; r = r + 1) begin
				rd({c, r[3:0]}, v);
				`CHECK(v === rows[127 - 8 * r -: 8], "glyph row differs from font_8x16.c");
				if (v !== rows[127 - 8 * r -: 8])
					$display("  char 0x%02h row %0d: got %02h", c, r, v);
			end
		end
	endtask

	integer a, ink, b;
	reg [31:0] wsum;
	reg [7:0]  v;
	initial begin
		glyph(7'h41, 128'h0000_1038_6cc6_c6fe_c6c6_c6c6_0000_0000);	// 'A'
		glyph(7'h30, 128'h0000_386c_c6c6_d6d6_c6c6_6c38_0000_0000);	// '0'
		glyph(7'h67, 128'h0000_0000_0076_cccc_cccc_cc7c_0ccc_7800);	// 'g'
		glyph(7'h7e, 128'h0076_dc00_0000_0000_0000_0000_0000_0000);	// '~'
		glyph(7'h7f, 128'h0000_0000_1038_6cc6_c6c6_fe00_0000_0000);	// house
		glyph(7'h20, 128'h0);						// space
		glyph(7'h00, 128'h0);						// NUL

		ink = 0;
		wsum = 32'd0;
		for (a = 0; a < 2048; a = a + 1) begin
			rd(a[10:0], v);
			for (b = 0; b < 8; b = b + 1)
				ink = ink + v[b];
			wsum = wsum + (a + 1) * v;
		end
		`CHECK(ink == 3951, "ink pixel count differs from font_8x16.c");
		`CHECK(wsum == 32'd128405533, "weighted sum differs from font_8x16.c");
		$display("font_rom: %0d ink pixels, weighted sum %0d", ink, wsum);

		// Registered read: 'A' row 7 (0xFE) appears only after the edge.
		@(negedge clk) addr = 11'h417;
		#1 `CHECK(data !== 8'hFE, "data changed before the clock edge");
		@(negedge clk) `CHECK(data === 8'hFE, "data not there one clock later");
		@(negedge clk) `CHECK(data === 8'hFE, "data did not hold");
		sim_finish;
	end
endmodule

`default_nettype wire
