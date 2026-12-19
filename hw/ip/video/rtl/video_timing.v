// SPDX-License-Identifier: GPL-2.0-only
// video_timing: the sync and blanking signals of one video mode, plus the
// coordinates of the pixel being sent. Default: 640x480 at 60 Hz (VESA,
// CEA-861 VIC 1), 25.175 MHz pixel clock.
//
// Hardware: two counters. h counts pixel clocks along a line (0 to
// H_TOTAL-1), v counts lines (0 to V_TOTAL-1) and steps when h wraps.
// Comparators on the two counters make DE, HSYNC and VSYNC, and one rank of
// flip-flops registers all outputs together, so they leave the block on
// the same clock edge and straight from flip-flops.
//
// One line (and, with lines in place of pixels, one frame). The counters
// start at the first visible pixel, so x and y are screen coordinates:
//
//   h      0 ........ 639 | 640 .. 655 | 656 ...... 751 | 752 ...... 799
//          active (DE=1)  | front porch| sync (HS low)  | back porch
//   DE     ‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾\__________________________________________/‾
//   HSYNC  ‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾\_______________/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
//
//   v      0 ... 479 | 480 ... 489 | 490 491 | 492 ...... 524
//          active    | front porch | sync    | back porch
//
// The sync polarity is a parameter: 640x480 uses negative (active low)
// pulses on both, most higher modes positive ones.
//
// Outputs refer to the pixel on the same clock: when de is 1, x and y say
// which pixel the downstream logic must send now. frame_start is 1 for the
// one clock of pixel (0, 0): a place to swap buffers or latch settings.
`timescale 1ns / 1ps
`default_nettype none

module video_timing #(
	parameter integer H_ACTIVE = 640,	// visible pixels per line
	parameter integer H_FP     = 16,	// front porch, pixels
	parameter integer H_SYNC   = 96,	// sync pulse, pixels
	parameter integer H_BP     = 48,	// back porch, pixels
	parameter integer V_ACTIVE = 480,	// visible lines per frame
	parameter integer V_FP     = 10,	// front porch, lines
	parameter integer V_SYNC   = 2,		// sync pulse, lines
	parameter integer V_BP     = 33,	// back porch, lines
	parameter [0:0]   HS_POS   = 1'b0,	// 1: HSYNC pulse is high
	parameter [0:0]   VS_POS   = 1'b0,	// 1: VSYNC pulse is high
	parameter integer XW       = 12,	// width of x (enough for H_TOTAL-1)
	parameter integer YW       = 12		// width of y (enough for V_TOTAL-1)
) (
	input  wire          clk,		// pixel clock
	input  wire          rst_n,		// synchronous reset, active low
	output reg  [XW-1:0] x,			// pixel column, valid while de
	output reg  [YW-1:0] y,			// pixel row, valid while de
	output reg           de,		// 1: visible pixel, send its colour
	output reg           hsync,
	output reg           vsync,
	output reg           frame_start	// 1 for the clock of pixel (0, 0)
);
	localparam integer H_TOTAL = H_ACTIVE + H_FP + H_SYNC + H_BP;
	localparam integer V_TOTAL = V_ACTIVE + V_FP + V_SYNC + V_BP;

	// Comparator constants, cut to the counter widths.
	localparam integer HL_I  = H_TOTAL - 1;
	localparam integer VL_I  = V_TOTAL - 1;
	localparam integer HA_I  = H_ACTIVE;
	localparam integer HS0_I = H_ACTIVE + H_FP;
	localparam integer HS1_I = H_ACTIVE + H_FP + H_SYNC;
	localparam integer VA_I  = V_ACTIVE;
	localparam integer VS0_I = V_ACTIVE + V_FP;
	localparam integer VS1_I = V_ACTIVE + V_FP + V_SYNC;
	localparam [XW-1:0] H_LAST = HL_I[XW-1:0];
	localparam [YW-1:0] V_LAST = VL_I[YW-1:0];
	localparam [XW-1:0] H_A    = HA_I[XW-1:0];
	localparam [XW-1:0] H_S0   = HS0_I[XW-1:0];
	localparam [XW-1:0] H_S1   = HS1_I[XW-1:0];
	localparam [YW-1:0] V_A    = VA_I[YW-1:0];
	localparam [YW-1:0] V_S0   = VS0_I[YW-1:0];
	localparam [YW-1:0] V_S1   = VS1_I[YW-1:0];

	reg [XW-1:0] h;
	reg [YW-1:0] v;

	// Line and frame counters.
	always @(posedge clk) begin
		if (!rst_n) begin
			h <= {XW{1'b0}};
			v <= {YW{1'b0}};
		end else if (h == H_LAST) begin
			h <= {XW{1'b0}};
			v <= (v == V_LAST) ? {YW{1'b0}} : v + 1'b1;
		end else begin
			h <= h + 1'b1;
		end
	end

	// Decode the counters and register everything together. In reset the
	// outputs are blank with the syncs inactive.
	wire h_vis  = (h < H_A);
	wire v_vis  = (v < V_A);
	wire h_sync = (h >= H_S0) && (h < H_S1);
	wire v_sync = (v >= V_S0) && (v < V_S1);

	always @(posedge clk) begin
		if (!rst_n) begin
			x           <= {XW{1'b0}};
			y           <= {YW{1'b0}};
			de          <= 1'b0;
			hsync       <= ~HS_POS;
			vsync       <= ~VS_POS;
			frame_start <= 1'b0;
		end else begin
			x           <= h;
			y           <= v;
			de          <= h_vis && v_vis;
			hsync       <= h_sync ? HS_POS : ~HS_POS;
			vsync       <= v_sync ? VS_POS : ~VS_POS;
			frame_start <= (h == {XW{1'b0}}) && (v == {YW{1'b0}});
		end
	end
endmodule

`default_nettype wire
