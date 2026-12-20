// SPDX-License-Identifier: GPL-2.0-only
// spec_render: draws the spectrum in the bottom half of the screen, pixel
// by pixel, from video_timing's coordinates and the levels in a
// scope_frame_buf of 512 bins (milestone F4).
//
// The bottom half of the screen. With the defaults (640 x 480):
//
//   rows   0 ... 239   not ours: scope_render's waveform (lower = 0)
//   rows 240 ... 479   the spectrum (lower = 1)
//
//   x  0 ... 63    | x 64 ......................... 575 | 576 ... 639
//   left margin,   | the plot: bin b in column 64 + b,  | right margin,
//   black (room    | 0 to fs/2 left to right, 8 divisions| black
//   for dB labels  | of 64 bins (fs/16 each)             |
//   from the text  |                                     |
//   layer)         |                                     |
//
// hw/adc at 1280 x 720 (F6) sets Y0 360, ROWS 360, X0 128 and CS 1: each
// bin is 2 columns wide (2^CS columns a bin), so the plot is 1024 columns,
// x 128 to 1151, with divisions every 128 columns.
//
// Vertically 0 dB at the plot's top row and -120 dB at its bottom, ROWS /
// 120 rows a dB, 6 divisions of 20 dB (ROWS / 6 rows). 0 dB is a
// full-scale sine with the Hann window: |X| = 2048 * 512 * 0.5 = 2^19,
// level 19 * 8 = 152. A level is 0.75 dB; RQ is the rows a level in
// quarters (6 for 1.5 rows at 240 rows, 9 for 2.25 at 360):
//
//   row = 0                              for level >= 152 (0 dB or more)
//   row = (d * RQ) / 4, d = 152 - level  otherwise (rounded down)
//
// Level 0 (|X| <= 1, -114 dB) is row 228 of 240 (342 of 360); the rows
// under it stay empty.
//
// Like scope_render, each column joins the previous one, so the trace is
// a line from bin to bin and a peak one bin wide is drawn whole:
//
//   lo = min(this row, previous row)     hi = max(this row, previous row)
//
// Column 64 (bin 0, DC) has no previous column and draws just its row.
//
// Colours: trace cyan; the plot's border mid grey; division lines dotted
// dark grey (every 4th pixel); the margins and the rest black. The plot
// lies inside the visible area, so outside it (blanking included) is
// black, and DE isn't needed here: scope_render carries it to the pins.
//
// Pipeline, one pixel a clock, the same depth as scope_render's:
//
//   stage 0  video_timing's x, y; rd_addr = x - 64
//   stage 1  the frame buffer's registered read: rd_data is bin x - 64
//   stage 2  that bin's row; the previous column's kept
//   stage 3  the colour and lower, registered (the outputs)
//
// So rgb and lower come three clocks after x and y, in step with
// scope_render's rgb and syncs; the top level picks one of the two by
// lower and gives the result to text_render as its background.
//
// Hardware: a subtractor and a constant multiply (shifts and adds) for the
// row, two subtractors for the plot coordinates, comparators for the trace
// span, the plot's edges and the grid lines, and three ranks of
// flip-flops. No multiplier block.
`timescale 1ns / 1ps
`default_nettype none

module spec_render #(
	parameter integer XW = 12,
	parameter integer YW = 12,
	parameter integer Y0 = 240,		// the plot's top row
	parameter integer ROWS = 240,		// the plot's height (a multiple of 120)
	parameter integer X0 = 64,		// the plot's left column (bin 0)
	parameter integer CS = 0,		// each bin 2^CS columns wide
	parameter integer RQ = 6		// rows a level, in quarters (ROWS / 40)
) (
	input  wire          clk,		// pixel clock
	input  wire          rst_n,		// synchronous reset, active low
	input  wire [XW-1:0] x,			// from video_timing
	input  wire [YW-1:0] y,
	output wire [8:0]    rd_addr,		// to scope_frame_buf (CW 9)
	input  wire [7:0]    rd_data,		// level of bin rd_addr, 1 clock later
	output reg  [23:0]   rgb,		// {R, G, B}, black outside the plot
	output reg           lower		// 1: this pixel is ours (row >= Y0)
);
	localparam [23:0] C_TRACE = 24'h00FFFF;	// cyan
	localparam [23:0] C_AXIS  = 24'h808080;	// border
	localparam [23:0] C_GRID  = 24'h404040;	// dotted division lines
	localparam [23:0] C_BLACK = 24'h000000;
	localparam integer WIDTH = 512 << CS;	// the plot's columns
	localparam integer HDIV  = ROWS / 6;	// rows between 20 dB lines
	localparam [7:0]   L_TOP = 8'd152;	// level of 0 dB

	// The bin under column x: (x - X0) / 2^CS. Outside the plot it is
	// read but not drawn.
	/* verilator lint_off UNUSEDSIGNAL */
	wire [XW-1:0] xr = x - X0[XW-1:0];
	/* verilator lint_on UNUSEDSIGNAL */
	assign rd_addr = xr[8+CS:CS];

	// --- Stage 1 ------------------------------------------------------------
	reg [XW-1:0] x1;
	reg [YW-1:0] y1;

	// --- Stage 2: the bin's row ----------------------------------------------
	reg [XW-1:0] x2;
	reg [YW-1:0] y2;
	reg [9:0]    row2, prow;		// this column's row, the previous one's

	wire [7:0]  d = L_TOP - rd_data;	// valid when rd_data < 152
	/* verilator lint_off UNUSEDSIGNAL */	// the low 2 bits are the quarter
	wire [11:0] dq = {4'd0, d} * RQ[3:0];
	/* verilator lint_on UNUSEDSIGNAL */
	wire [9:0]  row1 = (rd_data >= L_TOP) ? 10'd0 : dq[11:2];

	always @(posedge clk) begin
		x1   <= x;
		y1   <= y;
		x2   <= x1;
		y2   <= y1;
		row2 <= row1;
		prow <= row2;
	end

	// --- Stage 3: colour ---------------------------------------------------------
	// Plot coordinates: px = x - X0, py = y - Y0. Left of or above the plot
	// they wrap round to large numbers, so one compare each is enough.
	wire [XW-1:0] px = x2 - X0[XW-1:0];
	wire [YW-1:0] py = y2 - Y0[YW-1:0];
	wire in_plot = (px < WIDTH[XW-1:0]) && (py < ROWS[YW-1:0]);

	wire       first = (px == {XW{1'b0}});
	wire [9:0] lo = (first || row2 < prow) ? row2 : prow;
	wire [9:0] hi = (first || row2 > prow) ? row2 : prow;
	wire trace = ({{(YW-10){1'b0}}, lo} <= py) && (py <= {{(YW-10){1'b0}}, hi});

	wire border = first || (px == WIDTH[XW-1:0] - 1'b1) ||
		      (py == {YW{1'b0}}) || (py == ROWS[YW-1:0] - 1'b1);

	integer k;
	reg on_hdiv;				// on a 20 dB line
	always @(*) begin
		on_hdiv = 1'b0;
		for (k = 1; k < 6; k = k + 1)
			if ({{(32-YW){1'b0}}, py} == k * HDIV)
				on_hdiv = 1'b1;
	end
	wire on_vdiv = (px[5+CS:0] == {(6+CS){1'b0}});	// every 64 bins
	wire dotted  = (on_vdiv && py[1:0] == 2'd0) || (on_hdiv && px[1:0] == 2'd0);

	always @(posedge clk) begin
		if (!rst_n) begin
			rgb   <= C_BLACK;
			lower <= 1'b0;
		end else begin
			lower <= (y2 >= Y0[YW-1:0]);
			if (!in_plot)
				rgb <= C_BLACK;
			else if (trace)
				rgb <= C_TRACE;
			else if (border)
				rgb <= C_AXIS;
			else if (dotted)
				rgb <= C_GRID;
			else
				rgb <= C_BLACK;
		end
	end
endmodule

`default_nettype wire
