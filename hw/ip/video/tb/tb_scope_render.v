// SPDX-License-Identifier: GPL-2.0-only
// Testbench for scope_render: video_timing drives it, a model of the frame
// buffer's read port (one clock of latency) holds the columns, and every
// pixel of two whole frames is checked against a reference model of the
// screen from scope_render's header.
//
// Columns: random {max, min} pairs, plus fixed ones that test the edges:
// full scale (0..4095), a step from bottom to top between neighbours (the
// joining rule), a flat line, and column 0 (no previous column: the word
// read in blanking before it is set to the top, so joining would show). The
// second frame uses different columns, loaded in vertical blanking.
//
// Also checked: DE, HSYNC and VSYNC come out exactly three clocks after
// video_timing's, and the colour is black outside DE.
//
// The screen size is parameters: this file runs 640x480; tb_scope_render_720
// includes it and runs hw/adc's case since F6, 1280x720 timing with the
// plot in the top 360 rows (VR). Rows from VR down are not checked there:
// the top level shows spec_render's pixels in them.
`timescale 1ns / 1ps
`default_nettype none

module tb_scope_render #(
	parameter integer HA = 640,		// visible pixels a line
	parameter integer VA = 480,		// visible lines
	parameter integer VR = 480,		// the plot's rows (scope_render's V_ACTIVE)
	parameter integer CW = 10,		// column address width
	parameter integer H_FP = 16, H_SYNC = 96, H_BP = 48,
	parameter integer V_FP = 10, V_SYNC = 2, V_BP = 33,
	parameter [0:0]   SPOS = 1'b0		// syncs positive
);
	`include "sim.vh"

	localparam integer HT = HA + H_FP + H_SYNC + H_BP;	// clocks a line

	reg clk = 1'b0, rst_n = 1'b0;
	always #19.859 clk = ~clk;

	wire [11:0] x, y;
	wire        de_t, hs_t, vs_t, fs;
	wire [CW-1:0] rd_addr;
	reg  [23:0] rd_data;
	wire [23:0] rgb;
	wire        de, hs, vs;

	video_timing #(
		.H_ACTIVE(HA), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
		.V_ACTIVE(VA), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP),
		.HS_POS(SPOS), .VS_POS(SPOS)
	) u_t (
		.clk(clk), .rst_n(rst_n), .x(x), .y(y), .de(de_t),
		.hsync(hs_t), .vsync(vs_t), .frame_start(fs)
	);

	scope_render #(.H_ACTIVE(HA), .V_ACTIVE(VR), .CW(CW)) dut (
		.clk(clk), .rst_n(rst_n), .x(x), .y(y), .de_in(de_t),
		.hsync_in(hs_t), .vsync_in(vs_t), .rd_addr(rd_addr),
		.rd_data(rd_data), .rgb(rgb), .de(de), .hsync(hs), .vsync(vs)
	);

	// Frame buffer read port model
	reg [23:0] cols [0:(1 << CW) - 1];
	always @(posedge clk)
		rd_data <= cols[rd_addr];

	// --- Reference model ----------------------------------------------------------
	function integer row;
		input integer s;
		row = VR - 1 - (s * VR) / 4096;
	endfunction

	function [23:0] expect_rgb;
		input integer px, py;
		integer top, bot, ptop, pbot, lo, hi, k;
		reg vdiv, hdiv;
		begin
			top = row(cols[px][23:12]);
			bot = row(cols[px][11:0]);
			if (px == 0) begin
				lo = top; hi = bot;
			end else begin
				ptop = row(cols[px-1][23:12]);
				pbot = row(cols[px-1][11:0]);
				lo = (top < pbot) ? top : pbot;
				hi = (bot > ptop) ? bot : ptop;
			end
			vdiv = 0; hdiv = 0;
			for (k = 0; k < 10; k = k + 1) if (px == k * (HA / 10)) vdiv = 1;
			for (k = 0; k < 8; k = k + 1)  if (py == k * (VR / 8)) hdiv = 1;
			if (py >= lo && py <= hi)
				expect_rgb = 24'hFFFF00;
			else if (px == 0 || px == HA - 1 || py == 0 || py == VR - 1 ||
				 px == HA / 2 || py == VR / 2)
				expect_rgb = 24'h808080;
			else if ((vdiv && py % 4 == 0) || (hdiv && px % 4 == 0))
				expect_rgb = 24'h404040;
			else
				expect_rgb = 24'h000000;
		end
	endfunction

	// --- Column contents -------------------------------------------------------------
	integer seed = 7;
	task load_cols;
		input integer which;
		integer c, a, b;
		begin
			for (c = 0; c < (1 << CW); c = c + 1) begin
				a = $unsigned($random(seed)) % 4096;
				b = $unsigned($random(seed)) % 4096;
				if (which == 1 && c < HA)	// a smooth sine-like ramp
					a = 2048 + ((c * 37) % 1600) - 800;
				if (which == 1) b = a;
				cols[c] = (a > b) ? {a[11:0], b[11:0]} : {b[11:0], a[11:0]};
			end
			cols[0]   = {12'd3000, 12'd1000};
			cols[1]   = {12'd4095, 12'd0};	// full scale
			cols[100] = {12'd10, 12'd0};	// bottom ...
			cols[101] = {12'd4095, 12'd4090};	// ... then top: a joined edge
			cols[102] = {12'd2048, 12'd2048};	// flat
			cols[HA-1] = {12'd5, 12'd5};
			// Read in blanking just before x = 0 (x = HT - 1 then, as an
			// address mod 2^CW): full top, so a column 0 joined to it
			// would reach row 0.
			cols[(HT - 1) % (1 << CW)] = {12'd4095, 12'd4095};
		end
	endtask

	// --- Checker: three-clock-delayed timing, then every pixel ----------------------
	reg [11:0] xd [0:2];
	reg [11:0] yd [0:2];
	reg [2:0]  ded, hsd, vsd;
	integer pix = 0, errs = 0, sync_errs = 0, blank_errs = 0, frames = 0;
	reg checking = 1'b0;
	reg [23:0] want;
	always @(posedge clk) begin
		xd[0] <= x; xd[1] <= xd[0]; xd[2] <= xd[1];
		yd[0] <= y; yd[1] <= yd[0]; yd[2] <= yd[1];
		ded <= {ded[1:0], de_t};
		hsd <= {hsd[1:0], hs_t};
		vsd <= {vsd[1:0], vs_t};
		if (checking) begin
			if (de !== ded[2] || hs !== hsd[2] || vs !== vsd[2]) begin
				if (sync_errs < 3)
					$display("  sync at %0t: de %b hs %b vs %b, want %b %b %b",
						 $realtime, de, hs, vs, ded[2], hsd[2], vsd[2]);
				sync_errs = sync_errs + 1;
			end
			if (de && yd[2] < VR) begin
				want = expect_rgb(xd[2], yd[2]);
				if (rgb !== want) begin
					if (errs < 5)
						$display("  pixel (%0d, %0d): %h, want %h",
							 xd[2], yd[2], rgb, want);
					errs = errs + 1;
				end
				pix = pix + 1;
			end else if (!de && rgb !== 24'h000000) begin
				blank_errs = blank_errs + 1;
			end
		end
	end

	// In reset the syncs must sit at their idle level (not 1 for every
	// mode: 720p's are positive), once video_timing's have passed through.
	integer rst_clks = 0, rst_errs = 0;
	always @(posedge clk)
		if (!rst_n) begin
			rst_clks = rst_clks + 1;
			if (rst_clks > 4 && (hs !== !SPOS || vs !== !SPOS || de !== 1'b0))
				rst_errs = rst_errs + 1;
		end

	initial begin
		load_cols(0);
		repeat (10) @(posedge clk);
		rst_n = 1'b1;
		// Start checking once the pipeline holds real values (frame 0
		// starts at reset release, so from pixel (0, 0) of frame 1).
		@(posedge fs); @(posedge clk);
		checking = 1'b1;
		// Frame 1 with random columns; the next set loads in blanking.
		wait (y == VA && x == 0);
		@(posedge clk); @(posedge clk); @(posedge clk); @(posedge clk);
		load_cols(1);
		@(posedge fs); @(posedge clk);
		wait (y == VA && x == 0);
		repeat (4) @(posedge clk);
		checking = 1'b0;
		`CHECK(pix == 2 * HA * VR, "not every pixel of two frames was checked");
		`CHECK(errs == 0, "pixels differ from the model");
		`CHECK(sync_errs == 0, "DE/HSYNC/VSYNC not delayed by exactly 3 clocks");
		`CHECK(blank_errs == 0, "colour outside DE");
		`CHECK(rst_clks >= 10 && rst_errs == 0, "syncs not idle (or DE not 0) in reset");
		$display("scope_render: %0d pixels checked, %0d wrong", pix, errs);
		sim_finish;
	end

	initial begin
		#(5.0 * HT * (VA + V_FP + V_SYNC + V_BP) * 40.0);	// five frames
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
