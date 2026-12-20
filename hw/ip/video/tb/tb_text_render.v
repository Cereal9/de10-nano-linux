// SPDX-License-Identifier: GPL-2.0-only
// Testbench for text_render, driven by video_timing (640 x 480), with a
// real text_buf (filled on its own 50 MHz clock) and a stand-in for
// scope_render: a background colour from x and y, delayed three clocks as
// scope_render's outputs are.
//
// Every cell holds a different glyph and colour: char (a * 5 + 3) % 128
// and colour (a / 7) % 8 for cell a, so all 128 glyphs and all 8 palette
// colours are on screen, and cells of the next row sit in columns 0..19
// (what the address points at during horizontal blanking).
//
// The font model is read out of a second font_rom at the start
// (tb_font_rom checks the ROM itself against the kernel's font). Checked,
// every pixel:
//
//   - two frames with ENABLE = 1: ink pixels in the cell's colour, the
//     rest of the cell the background (transparent), against a model of
//     the cell address, glyph row and bit order;
//   - one frame with ENABLE = 0: the background only;
//   - in blanking rgb is black (no ink outside DE);
//   - rgb, DE, HSYNC and VSYNC are video_timing's outputs four clocks
//     late, and the background's DE and syncs one clock late.
//
// The waveform dump stops after 1.5 ms (the first lines); the run is
// about four frames.
//
// The size is parameters: this file runs 640x480 (80 x 30 cells);
// tb_text_render_720 includes it and runs hw/adc's case since F6, 1280x720
// with 160 x 45 cells and 13-bit cell addresses.
`timescale 1ns / 1ps
`default_nettype none

module tb_text_render #(
	parameter integer HA = 640, VA = 480,
	parameter integer AW = 12,		// cell address width
	parameter integer H_FP = 16, H_SYNC = 96, H_BP = 48,
	parameter integer V_FP = 10, V_SYNC = 2, V_BP = 33,
	parameter [0:0]   SPOS = 1'b0
);
	`include "sim.vh"

	localparam integer COLS = HA / 8, CELLS = COLS * (VA / 16);
	localparam integer HT = HA + H_FP + H_SYNC + H_BP;

	reg pclk = 1'b0, wclk = 1'b0;
	reg rst_n = 1'b0;
	reg enable = 1'b1;
	always #19.859 pclk = ~pclk;		// 25.175 MHz
	always #10 wclk = ~wclk;		// 50 MHz

	// --- video_timing --------------------------------------------------------
	wire [11:0] x, y;
	wire        de_t, hs_t, vs_t, fs;
	video_timing #(
		.H_ACTIVE(HA), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
		.V_ACTIVE(VA), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP),
		.HS_POS(SPOS), .VS_POS(SPOS)
	) u_t (
		.clk(pclk), .rst_n(rst_n), .x(x), .y(y), .de(de_t),
		.hsync(hs_t), .vsync(vs_t), .frame_start(fs)
	);

	// --- Delay line: what each stage should be working on ----------------------
	reg [11:0] sx [1:4];
	reg [11:0] sy [1:4];
	reg [4:1]  sde = 4'd0, shs = {4{!SPOS}}, svs = {4{!SPOS}};
	integer d;
	always @(posedge pclk) begin
		sx[1] <= x;  sy[1] <= y;
		// video_timing holds its syncs idle in reset.
		sde[1] <= rst_n && de_t;  shs[1] <= hs_t;  svs[1] <= vs_t;
		for (d = 2; d <= 4; d = d + 1) begin
			sx[d] <= sx[d-1];  sy[d] <= sy[d-1];
			sde[d] <= sde[d-1];  shs[d] <= shs[d-1];  svs[d] <= svs[d-1];
		end
	end

	// Background stand-in, stage 3.
	function [23:0] bg(input [11:0] bx, input [11:0] by, input bde);
		bg = bde ? {bx[7:0], by[7:0], 8'h40} : 24'h0;
	endfunction
	wire [23:0] bg_rgb = bg(sx[3], sy[3], sde[3]);

	// --- DUT and its buffer ------------------------------------------------------
	reg         we = 1'b0;
	reg  [AW-1:0] waddr = {AW{1'b0}};
	reg  [9:0]  wdata = 10'd0;
	wire [AW-1:0] buf_addr;
	wire [9:0]  buf_data;
	wire [23:0] rgb;
	wire        de, hs, vs;

	text_buf #(.AW(AW)) u_buf (
		.wclk(wclk), .we(we), .waddr(waddr), .wdata(wdata),
		.rclk(pclk), .raddr(buf_addr), .rdata(buf_data)
	);

	text_render #(.COLS(COLS), .AW(AW)) dut (
		.clk(pclk), .rst_n(rst_n), .enable(enable),
		.x(x), .y(y), .de_in(de_t),
		.buf_addr(buf_addr), .buf_data(buf_data),
		.bg_rgb(bg_rgb), .bg_de(sde[3]), .bg_hsync(shs[3]), .bg_vsync(svs[3]),
		.rgb(rgb), .de(de), .hsync(hs), .vsync(vs)
	);

	// --- Models ------------------------------------------------------------------
	reg  [10:0] fm_addr = 11'd0;
	wire [7:0]  fm_data;
	reg  [7:0]  font [0:2047];
	font_rom u_fm (.clk(pclk), .addr(fm_addr), .data(fm_data));

	reg [9:0] cells [0:(1 << AW) - 1];

	function [23:0] pal(input [2:0] c);
		case (c)
		3'd0: pal = 24'hFFFFFF;
		3'd1: pal = 24'hFFFF00;
		3'd2: pal = 24'h00FFFF;
		3'd3: pal = 24'h00FF00;
		3'd4: pal = 24'hFF00FF;
		3'd5: pal = 24'hFF0000;
		3'd6: pal = 24'h4080FF;
		default: pal = 24'h808080;
		endcase
	endfunction

	reg       model_en = 1'b1;		// what enable is, as seen in frames checked
	reg [9:0] mc;
	reg [7:0] mg;
	function [23:0] want(input [11:0] px, input [11:0] py, input pde);
		begin
			mc = cells[(py / 16) * COLS + px / 8];
			mg = font[{mc[6:0], py[3:0]}];
			if (pde && model_en && mg[7 - px[2:0]])
				want = pal(mc[9:7]);
			else
				want = bg(px, py, pde);
		end
	endfunction

	// --- Checker: every output pixel against the model --------------------------------
	reg     checking = 1'b0;
	integer errs = 0, n_pix = 0, n_ink = 0, n_blank = 0;
	always @(negedge pclk) begin
		if (checking) begin
			if (rgb !== want(sx[4], sy[4], sde[4]) || de !== sde[4] ||
			    hs !== shs[4] || vs !== svs[4]) begin
				if (errs < 5)
					$display("  (%0d, %0d) de %b: rgb %06h want %06h; de/hs/vs %b%b%b want %b%b%b",
						 sx[4], sy[4], sde[4], rgb, want(sx[4], sy[4], sde[4]),
						 de, hs, vs, sde[4], shs[4], svs[4]);
				errs = errs + 1;
			end
			if (sde[4]) begin
				n_pix = n_pix + 1;
				if (rgb !== bg(sx[4], sy[4], 1'b1))
					n_ink = n_ink + 1;
			end else if (rgb === 24'h0) begin
				n_blank = n_blank + 1;
			end
		end
	end

	integer a;
	initial begin
		// Font model: read the whole ROM (registered: data one clock late).
		for (a = 0; a <= 2048; a = a + 1) begin
			@(negedge pclk);
			if (a > 0)
				font[a - 1] = fm_data;
			fm_addr = a[10:0];
		end

		// Fill the buffer.
		for (a = 0; a < (1 << AW); a = a + 1)
			cells[a] = 10'h020;
		for (a = 0; a < CELLS; a = a + 1) begin
			@(negedge wclk);
			we = 1'b1;
			waddr = a[AW-1:0];
			wdata = ((a / 7) % 8) * 128 + (a * 5 + 3) % 128;
			cells[a] = wdata;
		end
		@(negedge wclk) we = 1'b0;

		repeat (3) @(posedge pclk);
		rst_n = 1'b1;
		// Start checking once the delay line is past reset: from the first
		// frame_start, every clock (blanking too) for two whole frames.
		@(posedge fs);
		@(negedge pclk) checking = 1'b1;
		@(posedge fs); @(posedge fs);
		`CHECK(n_pix == 2 * HA * VA, "not two frames of pixels");
		$display("text_render: %0d pixels, %0d ink, %0d errors (enabled)", n_pix, n_ink, errs);
		`CHECK(n_ink > 50_000, "too little ink: the text is not drawn");

		// ENABLE = 0, changed in a frame's first pixels: the next whole
		// frame must be background only.
		checking = 1'b0;
		enable = 1'b0;
		@(posedge fs);
		model_en = 1'b0;
		n_pix = 0; n_ink = 0;
		@(negedge pclk) checking = 1'b1;
		@(posedge fs);
		`CHECK(n_ink == 0, "ink with ENABLE = 0");
		$display("text_render: %0d pixels, %0d ink (disabled)", n_pix, n_ink);
		`CHECK(errs == 0, "pixels differ from the model");
		`CHECK(n_blank > 0, "no blanking checked");
		`CHECK(rst_clks > 100 && rst_errs == 0, "syncs not idle (or DE not 0) in reset");
		sim_finish;
	end

	// In reset (held through the font read-out and the fill) the syncs
	// must sit at their idle level, whatever the mode's polarity.
	integer rst_clks = 0, rst_errs = 0;
	always @(posedge pclk)
		if (!rst_n) begin
			rst_clks = rst_clks + 1;
			if (rst_clks > 5 && (hs !== !SPOS || vs !== !SPOS || de !== 1'b0))
				rst_errs = rst_errs + 1;
		end

	// Waveform: the font read-out, the fill and the first lines only.
	initial #1_500_000 $dumpoff;

	initial begin
		#(1_000_000.0 + 6.0 * HT * (VA + V_FP + V_SYNC + V_BP) * 40.0);	// six frames
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
