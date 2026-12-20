// SPDX-License-Identifier: GPL-2.0-only
// text_render: draws the text layer over the scope screen (milestone F5).
//
// The screen is a grid of COLS x rows character cells, 8 x 16 pixels each
// (80 x 30 at 640 x 480; 160 x 45 at 1280 x 720, hw/adc since F6).
// For pixel (x, y) the cell is column x / 8, row y / 16, read from
// text_buf; its glyph row y % 16 comes from font_rom; and bit 7 - x % 8 of
// that row says whether the pixel is ink. Ink takes the cell's colour; the
// rest of the cell is transparent, so the scope picture shows through.
// Text wins over the trace and the grid.
//
//   video_timing ─x, y, DE─┬─> scope_render ─rgb, DE, syncs (3 clocks)─┐
//                          │                                           v
//                          └─> text_render: cell ─> glyph ─> ink ─> mix ─> HDMI pins
//                                 text_buf ┘     font_rom ┘
//
// It takes the same x, y, DE as scope_render, and scope_render's outputs
// as the background. Both are three clocks behind video_timing, so the
// ink and the background meet in step; the mix adds a fourth stage, whose
// flip-flops drive the HDMI pins as scope_render's do in F3.
//
// Pipeline, one pixel a clock:
//
//   stage 0  video_timing's x, y, DE; buf_addr = (y / 16) * COLS + x / 8
//   stage 1  text_buf's registered read: buf_data is the cell;
//            font_addr = {char, y % 16}
//   stage 2  font_rom's registered read: font_data is the glyph row;
//            the cell's colour and x % 8 carried along
//   stage 3  ink = DE & enable & font_data[7 - x % 8], and its colour
//            (registered); scope_render's rgb, DE, syncs arrive here
//   stage 4  rgb = ink ? colour : background; DE and syncs taken from
//            scope_render (registered: the outputs)
//
// So rgb, de, hsync and vsync are video_timing's outputs delayed by four
// clocks: one more than scope_render alone.
//
// Palette, from the cell's colour bits:
//
//   0 white   1 yellow   2 cyan   3 green   4 magenta   5 red
//   6 blue (light, to read on black)   7 grey
//
// enable comes from text_regs on the 50 MHz clock; two flip-flops bring
// it to the pixel clock. A change shows within a frame.
//
// Hardware: the cell address is two adders (y / 16 * 80 = row * 64 +
// row * 16; * 160 = row * 128 + row * 32), then the two memories' read ports, an 8-to-1 multiplexer
// for the pixel, an 8-entry colour table, a 2-to-1 multiplexer for the
// mix and four ranks of flip-flops. font_rom is inside; text_buf is
// outside (its write port is on the bus clock).
`timescale 1ns / 1ps
`default_nettype none

module text_render #(
	parameter integer COLS = 80,		// cells a row (H_ACTIVE / 8)
	parameter integer XW = 12,
	parameter integer YW = 12,
	parameter integer AW = 12		// cell address width
) (
	input  wire          clk,		// pixel clock
	input  wire          rst_n,		// synchronous reset, active low
	input  wire          enable,		// from text_regs (50 MHz domain)

	// From video_timing (stage 0)
	input  wire [XW-1:0] x,
	input  wire [YW-1:0] y,
	input  wire          de_in,

	// To and from text_buf's read port
	output wire [AW-1:0] buf_addr,
	input  wire [9:0]    buf_data,		// {colour, char}, 1 clock later

	// Background: scope_render's outputs (stage 3)
	input  wire [23:0]   bg_rgb,
	input  wire          bg_de,
	input  wire          bg_hsync,
	input  wire          bg_vsync,

	// To the HDMI pins (stage 4)
	output reg  [23:0]   rgb,
	output reg           de,
	output reg           hsync,
	output reg           vsync
);
	// --- Stage 0: cell address ---------------------------------------------
	wire [YW-5:0] row = y[YW-1:4];		// y / 16
	wire [XW-4:0] col = x[XW-1:3];		// x / 8
	/* verilator lint_off UNUSEDSIGNAL */
	wire [31:0]   cell_n = row * COLS + {{(32-XW+3){1'b0}}, col};
	/* verilator lint_on UNUSEDSIGNAL */
	assign buf_addr = cell_n[AW-1:0];

	// enable into the pixel clock domain.
	reg [1:0] en_sync;

	// --- Stage 1 ------------------------------------------------------------
	reg [2:0] px1;				// x % 8
	reg [3:0] gy1;				// y % 16, the glyph row
	reg       de1;
	wire [10:0] font_addr = {buf_data[6:0], gy1};
	wire [7:0]  font_data;

	font_rom u_font (
		.clk  (clk),
		.addr (font_addr),
		.data (font_data)
	);

	// --- Stage 2 ------------------------------------------------------------
	reg [2:0] px2;
	reg [2:0] col2;				// the cell's colour index
	reg       de2;

	// --- Stage 3 ------------------------------------------------------------
	reg        ink3;
	reg [23:0] ink_rgb3;

	function [23:0] palette(input [2:0] c);
		case (c)
		3'd0: palette = 24'hFFFFFF;	// white
		3'd1: palette = 24'hFFFF00;	// yellow
		3'd2: palette = 24'h00FFFF;	// cyan
		3'd3: palette = 24'h00FF00;	// green
		3'd4: palette = 24'hFF00FF;	// magenta
		3'd5: palette = 24'hFF0000;	// red
		3'd6: palette = 24'h4080FF;	// blue, light
		default: palette = 24'h808080;	// grey
		endcase
	endfunction

	always @(posedge clk) begin
		if (!rst_n) begin
			en_sync <= 2'b00;
			de1     <= 1'b0;
			de2     <= 1'b0;
			ink3    <= 1'b0;
		end else begin
			en_sync <= {en_sync[0], enable};
			de1     <= de_in;
			de2     <= de1;
			ink3    <= de2 && en_sync[1] && font_data[3'd7 - px2];
		end
		px1      <= x[2:0];
		gy1      <= y[3:0];
		px2      <= px1;
		col2     <= buf_data[9:7];
		ink_rgb3 <= palette(col2);
	end

	// --- Stage 4: mix with the scope picture -------------------------------
	// The syncs are not reset: they follow the background's, at their
	// idle level during reset whatever the mode's polarity.
	always @(posedge clk) begin
		hsync <= bg_hsync;
		vsync <= bg_vsync;
		if (!rst_n) begin
			rgb   <= 24'h000000;
			de    <= 1'b0;
		end else begin
			rgb   <= ink3 ? ink_rgb3 : bg_rgb;
			de    <= bg_de;
		end
	end
endmodule

`default_nettype wire
