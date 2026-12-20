// SPDX-License-Identifier: GPL-2.0-only
// Testbench for spec_render: video_timing drives it, a model of the frame
// buffer's read port (one clock of latency) holds 512 levels, and every
// visible pixel of two whole frames is checked against a reference model of
// the bottom half from spec_render's header: black above row Y0 and in
// the margins, the trace with the joining rule, border, dotted grid.
//
// Levels: random 0 to 255 (above 191 spec_mag never sends, but anything
// over 152 must clip to the top row), plus fixed ones at the edges:
//   bin 0     152 (0 dB, the top row), while bin 511, read for column 63
//             just before it, is 0 (row 228): joining bin 0 to it would
//             draw a whole column
//   bin 1     0, the lowest row, after bin 0's top: a joined full column
//   bin 100   151 (row 1), bin 101 153 (clipped to row 0)
//   bin 200   76 (row 114), bin 201 75 (row 115, d odd: d / 2 rounds down)
//   bin 511   the last column, on the right border; in the second frame
//             152 (row 0) while bin 0 is 10 (row 213): bin 0 joined to it
//             would reach up to row 0
// The second frame uses different levels, loaded in vertical blanking.
//
// Also checked: lower is 1 exactly for rows Y0 and down, three clocks
// after video_timing's y, and rgb is black outside DE.
//
// The size is parameters: this file runs 640x480 (plot 512 x 240 from
// (64, 240)); tb_spec_render_720 includes it and runs hw/adc's case since
// F6: 1280x720, each bin 2 columns wide, plot 1024 x 360 from (128, 360),
// 2.25 rows a level.
`timescale 1ns / 1ps
`default_nettype none

module tb_spec_render #(
	parameter integer HA = 640, VA = 480,
	parameter integer Y0 = 240, ROWS = 240, X0 = 64, CS = 0, RQ = 6,
	parameter integer H_FP = 16, H_SYNC = 96, H_BP = 48,
	parameter integer V_FP = 10, V_SYNC = 2, V_BP = 33,
	parameter [0:0]   SPOS = 1'b0
);
	`include "sim.vh"

	localparam integer WIDTH = 512 << CS;
	localparam integer HT = HA + H_FP + H_SYNC + H_BP;

	reg clk = 1'b0, rst_n = 1'b0;
	always #19.859 clk = ~clk;

	wire [11:0] x, y;
	wire        de_t, hs_t, vs_t, fs;
	wire [8:0]  rd_addr;
	reg  [7:0]  rd_data;
	wire [23:0] rgb;
	wire        lower;

	video_timing #(
		.H_ACTIVE(HA), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
		.V_ACTIVE(VA), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP),
		.HS_POS(SPOS), .VS_POS(SPOS)
	) u_t (
		.clk(clk), .rst_n(rst_n), .x(x), .y(y), .de(de_t),
		.hsync(hs_t), .vsync(vs_t), .frame_start(fs)
	);

	spec_render #(.Y0(Y0), .ROWS(ROWS), .X0(X0), .CS(CS), .RQ(RQ)) dut (
		.clk(clk), .rst_n(rst_n), .x(x), .y(y),
		.rd_addr(rd_addr), .rd_data(rd_data), .rgb(rgb), .lower(lower)
	);

	reg [7:0] lv [0:511];
	always @(posedge clk)
		rd_data <= lv[rd_addr];

	// --- Reference model ----------------------------------------------------------
	function integer row;
		input integer l;
		row = (l >= 152) ? 0 : ((152 - l) * RQ) / 4;
	endfunction

	function [23:0] expect_rgb;
		input integer sx, sy;
		integer px, py, r, pr, lo, hi;
		begin
			px = sx - X0;
			py = sy - Y0;
			if (px < 0 || px >= WIDTH || py < 0 || py >= ROWS) begin
				expect_rgb = 24'h000000;
			end else begin
				// Column px shows bin px / 2^CS; its neighbour to the
				// left, column px - 1, may show the same bin.
				r = row(lv[px >> CS]);
				if (px == 0) begin
					lo = r; hi = r;
				end else begin
					pr = row(lv[(px - 1) >> CS]);
					lo = (r < pr) ? r : pr;
					hi = (r > pr) ? r : pr;
				end
				if (py >= lo && py <= hi)
					expect_rgb = 24'h00FFFF;
				else if (px == 0 || px == WIDTH - 1 || py == 0 || py == ROWS - 1)
					expect_rgb = 24'h808080;
				else if ((px % (64 << CS) == 0 && py % 4 == 0) ||
					 (py % (ROWS / 6) == 0 && px % 4 == 0))
					expect_rgb = 24'h404040;
				else
					expect_rgb = 24'h000000;
			end
		end
	endfunction

	integer seed = 5;
	task load;
		input integer which;
		integer b;
		begin
			for (b = 0; b < 512; b = b + 1)
				lv[b] = (which == 0) ? $unsigned($random(seed)) % 256 :
					// a smooth bump, to see the joining
					60 + ((b * 7) % 90);
			lv[0]   = 152;
			lv[1]   = 0;
			lv[100] = 151;
			lv[101] = 153;
			lv[200] = 76;
			lv[201] = 75;
			// Frame 2: bin 0 low (row 213) and bin 511 high (row
			// 0): joined, bin 0 would reach up to row 0.
			lv[511] = (which == 1) ? 152 : 0;
			if (which == 1) lv[0] = 10;
		end
	endtask

	// --- Checker ----------------------------------------------------------------
	reg [11:0] xd [0:2];
	reg [11:0] yd [0:2];
	reg [2:0]  ded;
	integer pix = 0, errs = 0, low_errs = 0, blank_errs = 0;
	integer cyan = 0;
	reg checking = 1'b0;
	reg [23:0] want;
	always @(posedge clk) begin
		xd[0] <= x; xd[1] <= xd[0]; xd[2] <= xd[1];
		yd[0] <= y; yd[1] <= yd[0]; yd[2] <= yd[1];
		ded <= {ded[1:0], de_t};
		if (checking) begin
			if (lower !== (yd[2] >= Y0))	// every clock, blanking too
				low_errs = low_errs + 1;
			if (ded[2]) begin
				want = expect_rgb(xd[2], yd[2]);
				if (rgb !== want) begin
					if (errs < 5)
						$display("  pixel (%0d, %0d): %h, want %h",
							 xd[2], yd[2], rgb, want);
					errs = errs + 1;
				end
				if (want == 24'h00FFFF) cyan = cyan + 1;
				pix = pix + 1;
			end else if (rgb !== 24'h000000) begin
				blank_errs = blank_errs + 1;
			end
		end
	end

	initial begin
		load(0);
		repeat (4) @(posedge clk);
		rst_n = 1'b1;
		@(posedge fs); @(posedge clk);
		checking = 1'b1;
		wait (y == VA && x == 0);
		repeat (4) @(posedge clk);
		load(1);
		@(posedge fs); @(posedge clk);
		wait (y == VA && x == 0);
		repeat (4) @(posedge clk);
		checking = 1'b0;
		`CHECK(pix == 2 * HA * VA, "not every pixel of two frames was checked");
		`CHECK(cyan > 2 * 512, "the model drew too little trace to test");
		`CHECK(errs == 0, "pixels differ from the model");
		`CHECK(low_errs == 0, "lower not 1 exactly from row Y0, 3 clocks late");
		`CHECK(blank_errs == 0, "colour outside DE");
		$display("spec_render: %0d pixels checked (%0d trace), %0d wrong",
			 pix, cyan, errs);
		sim_finish;
	end

	initial begin
		#(5.0 * HT * (VA + V_FP + V_SYNC + V_BP) * 40.0);	// five frames
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
