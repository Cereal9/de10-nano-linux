// SPDX-License-Identifier: GPL-2.0-only
// colour_bars: a test picture, eight vertical bars across the screen, in
// the order of the classic test card:
//
//   | white | yellow | cyan | green | magenta | red | blue | black |
//     x = 0 .. WIDTH/8-1, WIDTH/8 .. 2*WIDTH/8-1, ...
//
// Each colour is a corner of the RGB cube: every channel is either full
// (0xFF) or off. Bar k's channels are the bits of 7-k, so white = 7 (all
// on) down to black = 0, and in each bar R is bit 1, G bit 2, B bit 0 of
// that number, which gives the order above.
//
// Hardware: a comparator chain on x picks the bar, a small lookup turns it
// into 24 bits, and one rank of flip-flops registers the colour together
// with DE, HSYNC and VSYNC. So the block is one pipeline stage: its sync
// outputs are its sync inputs delayed by one clock, lined up with the
// colour. Outside DE the colour is black, as the HDMI spec wants in
// blanking.
//
// Typical use: between video_timing and the pins, as the first picture.
`timescale 1ns / 1ps
`default_nettype none

module colour_bars #(
	parameter integer WIDTH = 640,		// visible pixels per line, a multiple of 8
	parameter integer XW    = 12
) (
	input  wire          clk,		// pixel clock
	input  wire          rst_n,		// synchronous reset, active low
	input  wire [XW-1:0] x,			// from video_timing
	input  wire          de_in,
	input  wire          hsync_in,
	input  wire          vsync_in,
	output reg  [23:0]   rgb,		// {R, G, B}, 8 bits each
	output reg           de,		// the inputs, one clock later
	output reg           hsync,
	output reg           vsync
);
	localparam integer BAR = WIDTH / 8;

	// Which bar x is in: the count of bar edges at or left of x. With
	// constant edges this is eight comparators and an adder tree, no
	// divider.
	integer k;
	reg [2:0] bar;
	always @(*) begin
		bar = 3'd0;
		for (k = 1; k < 8; k = k + 1)
			if ({{(32-XW){1'b0}}, x} >= k * BAR)
				bar = bar + 3'd1;
	end

	// Bar 0 is white (7), bar 7 black (0).
	wire [2:0] c = 3'd7 - bar;

	always @(posedge clk) begin
		if (!rst_n) begin
			rgb   <= 24'h000000;
			de    <= 1'b0;
			hsync <= hsync_in;
			vsync <= vsync_in;
		end else begin
			rgb   <= de_in ? {{8{c[1]}}, {8{c[2]}}, {8{c[0]}}} : 24'h000000;
			de    <= de_in;
			hsync <= hsync_in;
			vsync <= vsync_in;
		end
	end
endmodule

`default_nettype wire
