// SPDX-License-Identifier: GPL-2.0-only
// Testbench for the split screen as the top level wires it (milestone F4),
// at 1280x720 since F6:
//
//   frame model ─bins─> spec_mag ─> scope_frame_buf ──> spec_render ─rgb, lower─┐ (50 MHz | pixel clock)
//   (50 MHz)                        (CW 9, DW 8)                                v
//   video_timing ─┬─> scope_render (1280 x 360) ─rgb───────────────────> mux by lower ─> picture
//                 └─> spec_render
//   column model ─> scope_render's read port (a sine, as in tb_text_frame)
//
// The frame model stands in for fft_stream: bursts of 512 bins, one a
// clock, a frame every 3000 clocks (about the rate at 373 kHz). Frames
// alternate between two spectra, each a Hann-shaped peak on a noise floor:
//
//   A: peak at bin 100;  B: peak at bin 400
//   peak bin |X| = 2^19 (0 dB, the top row), its neighbours 2^18 (-6 dB),
//   every other bin noise with re and im in -64 .. 64 (about -78 dB)
//
// Each bin is 2 columns wide from x = 128 (bin b in columns 128 + 2b and
// 129 + 2b), the plot rows 360 to 719 at 3 rows a dB.
//
// It writes the third frame to <outdir>/spec_frame.ppm and checks it:
//
//   - the top half has the yellow trace and no cyan; the bottom half cyan
//     and no yellow (the mux and both halves' extents);
//   - exactly one of the two peaks is on screen, reaching the top row of
//     the plot (360): a picture never mixes frame A and frame B;
//   - that peak's neighbour reaches row 378 (-6 dB, 18 rows down);
//   - in the noise columns no trace above row 582 (-74 dB);
//   - every plot column (128 to 1151) has trace, the margins none.
`timescale 1ns / 1ps
`default_nettype none

module tb_spec_frame;
	`include "sim.vh"

	localparam integer HA = 1280, VA = 720;
	localparam integer Y0 = 360, X0 = 128;	// the spectrum plot's corner

	reg clk = 1'b0, pclk = 1'b0;
	reg rst_n = 1'b0;
	always #10 clk = ~clk;			// 50 MHz
	always #6.734 pclk = ~pclk;		// 74.25 MHz

	// --- Bins (fft_stream's place) ----------------------------------------------------
	reg               in_valid = 1'b0;
	reg  [8:0]        in_bin = 9'd0;
	reg  signed [23:0] re = 24'sd0, im = 24'sd0;
	integer seed = 3, nframe = 0, b;

	task send_frame;
		input integer peak;
		begin
			for (b = 0; b < 512; b = b + 1) begin
				in_valid <= 1'b1;
				in_bin   <= b[8:0];
				if (b == peak) begin
					re <= 24'sd524288;  im <= 24'sd0;
				end else if (b == peak - 1 || b == peak + 1) begin
					re <= 24'sd0;       im <= -24'sd262144;
				end else begin
					re <= $random(seed) % 65;
					im <= $random(seed) % 65;
				end
				@(posedge clk);
			end
			in_valid <= 1'b0;
		end
	endtask

	initial begin
		@(posedge rst_n);
		forever begin
			repeat (2488) @(posedge clk);
			send_frame((nframe % 2) ? 400 : 100);
			nframe = nframe + 1;
		end
	end

	// --- The chain --------------------------------------------------------------------
	wire       wr_en, done, ready;
	wire [8:0] wr_addr, sp_addr;	// 512 bins
	wire [7:0] wr_data, sp_data;

	spec_mag u_mag (
		.clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_bin(in_bin),
		.re(re), .im(im), .ready(ready), .wr_en(wr_en),
		.wr_addr(wr_addr), .wr_data(wr_data), .done(done)
	);

	wire [11:0] x, y;
	wire        de_t, hs_t, vs_t, fs;

	video_timing #(
		.H_ACTIVE(1280), .H_FP(110), .H_SYNC(40), .H_BP(220),
		.V_ACTIVE(720),  .V_FP(5),   .V_SYNC(5),  .V_BP(20),
		.HS_POS(1'b1), .VS_POS(1'b1)
	) u_t (
		.clk(pclk), .rst_n(rst_n), .x(x), .y(y), .de(de_t),
		.hsync(hs_t), .vsync(vs_t), .frame_start(fs)
	);

	scope_frame_buf #(.CW(9), .DW(8)) u_buf (
		.wclk(clk), .wrst_n(rst_n), .we(wr_en), .waddr(wr_addr),
		.wdata(wr_data), .done(done), .ready(ready),
		.rclk(pclk), .rrst_n(rst_n), .raddr(sp_addr), .rdata(sp_data),
		.swap(y == 12'd720 && x == 12'd0)
	);

	wire [23:0] sp_rgb;
	wire        sp_lower;
	spec_render #(.Y0(Y0), .ROWS(360), .X0(X0), .CS(1), .RQ(9)) u_spec (
		.clk(pclk), .rst_n(rst_n), .x(x), .y(y),
		.rd_addr(sp_addr), .rd_data(sp_data), .rgb(sp_rgb), .lower(sp_lower)
	);

	wire [10:0] col_addr;
	reg  [23:0] col_data;
	integer s;
	always @(posedge pclk) begin
		s = 2048 + $rtoi(1500.0 * $sin(6.283185307 * col_addr / 320.0));
		col_data <= {s[11:0] + 12'd24, s[11:0] - 12'd24};
	end

	wire [23:0] s_rgb;
	wire        s_de, s_hs, s_vs;
	scope_render #(.H_ACTIVE(1280), .V_ACTIVE(360), .CW(11)) u_scope (
		.clk(pclk), .rst_n(rst_n), .x(x), .y(y), .de_in(de_t),
		.hsync_in(hs_t), .vsync_in(vs_t), .rd_addr(col_addr),
		.rd_data(col_data), .rgb(s_rgb), .de(s_de), .hsync(s_hs), .vsync(s_vs)
	);

	wire [23:0] rgb = sp_lower ? sp_rgb : s_rgb;

	// --- Grab a frame -------------------------------------------------------------------
	reg [23:0] img [0:HA*VA-1];
	reg        grab = 1'b0;
	integer    n = 0;
	always @(posedge pclk) begin
		if (grab && s_de && n < HA * VA) begin
			img[n] = rgb;
			n = n + 1;
		end
	end

	function [23:0] px(input integer cx, input integer cy);
		px = img[cy * HA + cx];
	endfunction

	// Topmost row with cyan in column cx, or VA if none.
	function integer top_cyan(input integer cx);
		integer cy;
		begin
			top_cyan = VA;
			for (cy = VA - 1; cy >= 0; cy = cy - 1)
				if (px(cx, cy) == 24'h00FFFF)
					top_cyan = cy;
		end
	endfunction

	// --- Checks and the picture ---------------------------------------------------------
	reg [8*512-1:0] outdir, fname;
	integer f, a, cx, cy, yel_low = 0, cyan_high = 0, yel_high = 0, cyan_low = 0;
	integer ta, tb, peak, empty = 0, margin = 0, noisy = 0;
	initial begin
		if (!$value$plusargs("outdir=%s", outdir))
			outdir = ".";
		repeat (4) @(posedge clk);
		rst_n = 1'b1;
		// Frames 0 and 1 settle the buffers; grab frame 2.
		@(posedge fs); @(posedge fs);
		@(posedge fs);
		@(posedge pclk);
		grab = 1'b1;
		wait (n == HA * VA);
		grab = 1'b0;

		for (cy = 0; cy < VA; cy = cy + 1)
			for (cx = 0; cx < HA; cx = cx + 1) begin
				if (px(cx, cy) == 24'hFFFF00) begin
					if (cy < Y0) yel_high = yel_high + 1;
					else          yel_low  = yel_low + 1;
				end
				if (px(cx, cy) == 24'h00FFFF) begin
					if (cy < Y0) cyan_high = cyan_high + 1;
					else          cyan_low  = cyan_low + 1;
				end
			end
		`CHECK(yel_high > 640, "no waveform in the top half");
		`CHECK(yel_low == 0, "waveform in the bottom half");
		`CHECK(cyan_low > 512, "no spectrum in the bottom half");
		`CHECK(cyan_high == 0, "spectrum in the top half");

		// Bin b is drawn in columns X0 + 2b and X0 + 2b + 1.
		ta = top_cyan(X0 + 2 * 100);
		tb = top_cyan(X0 + 2 * 400);
		`CHECK((ta == Y0) != (tb == Y0), "not exactly one peak at 0 dB: frames mixed or missing");
		peak = (ta == Y0) ? 100 : 400;
		`CHECK(top_cyan(X0 + 2 * ((peak == 100) ? 400 : 100)) > 582, "the other frame's peak shows");
		// The neighbour after the peak joins up to it; the one after
		// that comes down from -6 dB: its trace starts at row 378 (18
		// rows under the top: 8 levels of 2.25 rows).
		`CHECK(top_cyan(X0 + 2 * (peak + 2)) == 378, "-6 dB neighbour not at row 378");

		for (cx = 0; cx < HA; cx = cx + 1) begin
			a = top_cyan(cx);
			if (cx >= X0 && cx < X0 + 1024) begin
				if (a == VA) empty = empty + 1;
				if ((cx < X0 + 2 * (peak - 1) || cx > X0 + 2 * (peak + 2)) && a < 582)
					noisy = noisy + 1;
			end else if (a != VA) begin
				margin = margin + 1;
			end
		end
		`CHECK(empty == 0, "plot columns without trace");
		`CHECK(margin == 0, "trace in the margins");
		`CHECK(noisy == 0, "noise columns above -74 dB (row 582)");

		$sformat(fname, "%0s/spec_frame.ppm", outdir);
		f = $fopen(fname, "wb");
		$fwrite(f, "P6\n%0d %0d\n255\n", HA, VA);
		for (a = 0; a < HA * VA; a = a + 1)
			$fwrite(f, "%c%c%c", img[a][23:16], img[a][15:8], img[a][7:0]);
		$fclose(f);
		$display("spec_frame: peak at bin %0d, picture in %0s", peak, fname);
		sim_finish;
	end

	initial begin
		#150_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
