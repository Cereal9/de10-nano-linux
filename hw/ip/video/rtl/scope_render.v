// SPDX-License-Identifier: GPL-2.0-only
// scope_render: draws the scope screen, pixel by pixel, from video_timing's
// coordinates and the waveform columns in scope_frame_buf (milestone F3).
//
// The screen, 640 x 480 by default:
//
//   - the plot fills the screen: 10 divisions across (64 pixels each),
//     8 down (60 lines each);
//   - the border and the two centre lines are solid mid grey, the other
//     division lines dotted dark grey (every 4th pixel);
//   - the trace is yellow. Sample 0 (0 V) is the bottom row, 4095
//     (4.095 V) the top row: row = (V_ACTIVE-1) - sample * V_ACTIVE / 4096.
//
// Each column covers rows from its max to its min. To keep a steep edge
// a line and not two dots, the column also reaches to the nearest end of
// the previous column (it adds the gap between them, nothing more):
//
//   lo = min(this top,    previous bottom)     rows grow downwards
//   hi = max(this bottom, previous top)
//
// Column 0 has no previous column and draws just its own range.
//
// Pipeline, one pixel a clock:
//
//   stage 0  video_timing's x, y, DE, syncs; rd_addr = x
//   stage 1  the frame buffer's registered read: rd_data is column x
//   stage 2  rows of this column's max and min; the previous column's kept
//   stage 3  the colour, registered with DE and the syncs (the outputs)
//
// So rgb, de, hsync and vsync are the inputs delayed by three clocks, in
// step with each other.
//
// Hardware: two constant multipliers (sample * 480 is shifts and adds),
// comparators for the trace span and the grid lines, and three ranks of
// flip-flops.
`timescale 1ns / 1ps
`default_nettype none

module scope_render #(
	parameter integer H_ACTIVE = 640,
	parameter integer V_ACTIVE = 480,
	parameter integer XW = 12,
	parameter integer YW = 12,
	parameter integer CW = 10,		// column address width
	parameter integer W  = 12		// sample width
) (
	input  wire          clk,		// pixel clock
	input  wire          rst_n,		// synchronous reset, active low
	input  wire [XW-1:0] x,			// from video_timing
	input  wire [YW-1:0] y,
	input  wire          de_in,
	input  wire          hsync_in,
	input  wire          vsync_in,
	output wire [CW-1:0] rd_addr,		// to scope_frame_buf
	input  wire [2*W-1:0] rd_data,		// {max, min} of column rd_addr, 1 clock later
	output reg  [23:0]   rgb,		// {R, G, B}
	output reg           de,
	output reg           hsync,
	output reg           vsync
);
	localparam [23:0] C_TRACE  = 24'hFFFF00;	// yellow
	localparam [23:0] C_AXIS   = 24'h808080;	// border, centre lines
	localparam [23:0] C_GRID   = 24'h404040;	// dotted division lines
	localparam [23:0] C_BLACK  = 24'h000000;
	localparam integer DIV_X = H_ACTIVE / 10;
	localparam integer DIV_Y = V_ACTIVE / 8;

	// Sample to screen row: 0 at the top for the largest sample. The
	// product's low W bits are the fraction of a row, dropped.
	localparam [YW-1:0] V_LAST = V_ACTIVE[YW-1:0] - 1'b1;
	/* verilator lint_off UNUSEDSIGNAL */
	wire [W+YW-1:0] p_max = rd_data[2*W-1:W] * V_ACTIVE[YW-1:0];
	wire [W+YW-1:0] p_min = rd_data[W-1:0]   * V_ACTIVE[YW-1:0];
	/* verilator lint_on UNUSEDSIGNAL */

	assign rd_addr = x[CW-1:0];

	// --- Stage 1 ------------------------------------------------------------
	reg [XW-1:0] x1;
	reg [YW-1:0] y1;
	reg          de1, hs1, vs1;

	// --- Stage 2 ------------------------------------------------------------
	reg [XW-1:0] x2;
	reg [YW-1:0] y2;
	reg          de2, hs2, vs2;
	reg [YW-1:0] top2, bot2;		// this column: rows of max, min
	reg [YW-1:0] ptop, pbot;		// the previous column's

	// The syncs are not reset: they follow video_timing's, which hold
	// their idle level in reset, so either polarity comes out right
	// (640x480's syncs are negative, 1280x720's positive).
	always @(posedge clk) begin
		if (!rst_n) begin
			de1 <= 1'b0;
			de2 <= 1'b0;
		end else begin
			de1 <= de_in;
			de2 <= de1;
		end
		hs1  <= hsync_in;
		vs1  <= vsync_in;
		hs2  <= hs1;
		vs2  <= vs1;
		x1   <= x;
		y1   <= y;
		x2   <= x1;
		y2   <= y1;
		top2 <= V_LAST - p_max[W+YW-1:W];
		bot2 <= V_LAST - p_min[W+YW-1:W];
		ptop <= top2;
		pbot <= bot2;
	end

	// --- Stage 3: colour ---------------------------------------------------------
	wire [YW-1:0] lo = (x2 == {XW{1'b0}} || top2 < pbot) ? top2 : pbot;
	wire [YW-1:0] hi = (x2 == {XW{1'b0}} || bot2 > ptop) ? bot2 : ptop;
	wire trace = (y2 >= lo) && (y2 <= hi);

	integer k;
	reg on_vdiv, on_hdiv;			// on a division line
	always @(*) begin
		on_vdiv = 1'b0;
		on_hdiv = 1'b0;
		for (k = 0; k < 10; k = k + 1)
			if ({{(32-XW){1'b0}}, x2} == k * DIV_X)
				on_vdiv = 1'b1;
		for (k = 0; k < 8; k = k + 1)
			if ({{(32-YW){1'b0}}, y2} == k * DIV_Y)
				on_hdiv = 1'b1;
	end

	wire border = (x2 == {XW{1'b0}}) || ({{(32-XW){1'b0}}, x2} == H_ACTIVE - 1) ||
		      (y2 == {YW{1'b0}}) || ({{(32-YW){1'b0}}, y2} == V_ACTIVE - 1);
	wire centre = ({{(32-XW){1'b0}}, x2} == H_ACTIVE / 2) ||
		      ({{(32-YW){1'b0}}, y2} == V_ACTIVE / 2);
	wire dotted = (on_vdiv && y2[1:0] == 2'd0) || (on_hdiv && x2[1:0] == 2'd0);

	always @(posedge clk) begin
		hsync <= hs2;
		vsync <= vs2;
		if (!rst_n) begin
			rgb   <= C_BLACK;
			de    <= 1'b0;
		end else begin
			de    <= de2;
			if (!de2)
				rgb <= C_BLACK;
			else if (trace)
				rgb <= C_TRACE;
			else if (border || centre)
				rgb <= C_AXIS;
			else if (dotted)
				rgb <= C_GRID;
			else
				rgb <= C_BLACK;
		end
	end
endmodule

`default_nettype wire
