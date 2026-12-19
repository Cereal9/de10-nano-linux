// SPDX-License-Identifier: GPL-2.0-only
// Tests colour_bars driven by video_timing at 640x480: every visible pixel
// has the colour of its bar (from a table written out by hand, not from the
// block's bit trick), each bar is 80 pixels wide on every line, blanking is
// black, and DE, HSYNC and VSYNC come out exactly one clock after they go
// in, lined up with the colour.
`timescale 1ns / 1ps

module tb_colour_bars;
	`include "sim.vh"

	reg clk = 1'b0;
	always #20 clk = ~clk;
	reg rst_n = 1'b0;

	wire [11:0] x, y;
	wire        de_t, hs_t, vs_t, fs_t;
	video_timing vt (
		.clk(clk), .rst_n(rst_n), .x(x), .y(y), .de(de_t),
		.hsync(hs_t), .vsync(vs_t), .frame_start(fs_t)
	);

	wire [23:0] rgb;
	wire        de, hs, vs;
	colour_bars dut (
		.clk(clk), .rst_n(rst_n), .x(x), .de_in(de_t), .hsync_in(hs_t),
		.vsync_in(vs_t), .rgb(rgb), .de(de), .hsync(hs), .vsync(vs)
	);

	// The test card, left to right.
	reg [23:0] card [0:7];
	initial begin
		card[0] = 24'hFFFFFF;	// white
		card[1] = 24'hFFFF00;	// yellow
		card[2] = 24'h00FFFF;	// cyan
		card[3] = 24'h00FF00;	// green
		card[4] = 24'hFF00FF;	// magenta
		card[5] = 24'hFF0000;	// red
		card[6] = 24'h0000FF;	// blue
		card[7] = 24'h000000;	// black
	end

	// What went in one clock ago must come out now.
	reg [11:0] x_d;
	reg        de_d, hs_d, vs_d, run = 1'b0;
	integer    per_bar [0:7];
	integer    i, b, pixels = 0, lines = 0;
	always @(posedge clk) begin
		x_d  <= x;
		de_d <= de_t;
		hs_d <= hs_t;
		vs_d <= vs_t;
		run  <= rst_n;
		if (run && rst_n) begin
			`CHECK(de == de_d, "DE not one clock behind")
			`CHECK(hs == hs_d, "HSYNC not one clock behind")
			`CHECK(vs == vs_d, "VSYNC not one clock behind")
			if (de) begin
				b = x_d / 80;
				`CHECK(rgb == card[b], "wrong colour")
				per_bar[b] = per_bar[b] + 1;
				pixels = pixels + 1;
				if (x_d == 639) begin
					for (i = 0; i < 8; i = i + 1) begin
						`CHECK(per_bar[i] == 80, "bar not 80 pixels wide")
						per_bar[i] = 0;
					end
					lines = lines + 1;
				end
			end else begin
				`CHECK(rgb == 24'h000000, "colour in blanking")
			end
		end
	end

	initial begin
		for (i = 0; i < 8; i = i + 1)
			per_bar[i] = 0;
		repeat (3) @(posedge clk);
		rst_n = 1'b1;
		repeat (2 * 800 * 525) @(posedge clk);	// two frames
		#1;
		`CHECK(lines >= 960, "fewer than two frames of visible lines")
		`CHECK(pixels >= 2 * 640 * 480, "fewer than two frames of pixels")
		$display("%0d lines, %0d pixels checked", lines, pixels);
		sim_finish;
	end
endmodule
