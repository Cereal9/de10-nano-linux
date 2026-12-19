// SPDX-License-Identifier: GPL-2.0-only
// Testbench for the whole scope screen path, as hw/adc wires it:
//
//   sine source (50 MHz) -> scope_capture -> scope_frame_buf -> scope_render
//                                                    ^ swap        ^
//                                                 video_timing (25.175 MHz)
//
// The source stands in for ltc2308_ctrl: a 12-bit sine around mid-scale,
// one sample every 4 clocks, 160 samples a period. With N = 1 a sweep is
// 640 samples, so the screen shows four periods.
//
// It writes the third frame to <outdir>/scope_frame.ppm (a binary PPM
// picture, 640 x 480; image viewers open it), and checks:
//
//   - a sweep reached the screen (frame 3 is not the empty start screen);
//   - every column has trace pixels (the joining rule leaves no gaps);
//   - the trace spans the sine's height: 2048 +- 1500 is rows 64..415;
//   - column 0 starts at the trigger: trace near row 240 (mid-scale).
//
// The waveform dump is limited to the first 300 us (the first sweep and
// its handoff); the whole run is about 3 frames.
`timescale 1ns / 1ps
`default_nettype none

module tb_scope_frame;
	`include "sim.vh"

	localparam integer HA = 640, VA = 480;

	reg wclk = 1'b0, pclk = 1'b0;
	reg rst_n = 1'b0;
	always #10 wclk = ~wclk;		// 50 MHz
	always #19.859 pclk = ~pclk;		// 25.175 MHz

	// --- Sample source ----------------------------------------------------------------
	reg  [11:0] sample = 12'd2048;
	reg         valid = 1'b0;
	integer     k = 0, div = 0;
	always @(posedge wclk) begin
		valid <= 1'b0;
		div = div + 1;
		if (div == 4) begin
			div = 0;
			sample <= 2048 + $rtoi(1500.0 * $sin(6.283185307 * k / 160.0));
			valid  <= 1'b1;
			k = k + 1;
		end
	end

	// --- The chain --------------------------------------------------------------------
	wire        wr_en, done, ready;
	wire [9:0]  wr_col, rd_addr;
	wire [23:0] wr_data, rd_data, rgb;
	wire [11:0] x, y;
	wire        de_t, hs_t, vs_t, fs, de, hs, vs;

	scope_capture u_cap (
		.clk(wclk), .rst_n(rst_n), .sample(sample), .valid(valid),
		.shift(3'd0), .ready(ready), .wr_en(wr_en), .wr_col(wr_col),
		.wr_data(wr_data), .sweep_done(done)
	);

	scope_frame_buf u_buf (
		.wclk(wclk), .wrst_n(rst_n), .we(wr_en), .waddr(wr_col),
		.wdata(wr_data), .done(done), .ready(ready),
		.rclk(pclk), .rrst_n(rst_n), .raddr(rd_addr), .rdata(rd_data),
		.swap(y == VA && x == 0)
	);

	video_timing u_t (
		.clk(pclk), .rst_n(rst_n), .x(x), .y(y), .de(de_t),
		.hsync(hs_t), .vsync(vs_t), .frame_start(fs)
	);

	scope_render u_r (
		.clk(pclk), .rst_n(rst_n), .x(x), .y(y), .de_in(de_t),
		.hsync_in(hs_t), .vsync_in(vs_t), .rd_addr(rd_addr),
		.rd_data(rd_data), .rgb(rgb), .de(de), .hsync(hs), .vsync(vs)
	);

	// --- Capture one frame of output pixels ---------------------------------------------
	reg [23:0] img [0:HA*VA-1];
	integer    px = 0, py = 0;
	reg        grab = 1'b0;
	integer    n_px = 0;
	always @(posedge pclk) begin
		if (grab && de) begin
			img[py * HA + px] = rgb;
			n_px = n_px + 1;
			if (px == HA - 1) begin
				px = 0;
				py = py + 1;
			end else begin
				px = px + 1;
			end
		end
	end

	// --- Checks and the picture --------------------------------------------------------------
	reg [8*512-1:0] outdir, fname;
	integer f, c, r, yel, ymin_all, ymax_all, gaps, mid;
	initial begin
		if (!$value$plusargs("outdir=%s", outdir))
			outdir = ".";
		#300_000 $dumpoff;
	end

	initial begin
		repeat (4) @(posedge wclk);
		rst_n = 1'b1;
		// Frames 1 and 2 pass; grab frame 3, which starts at the third
		// frame_start after reset (output pixels lag by 3 clocks, but the
		// grabber only counts DE).
		@(posedge fs); @(posedge fs); @(posedge fs);
		grab = 1'b1;
		wait (n_px == HA * VA);
		grab = 1'b0;

		gaps = 0; ymin_all = VA; ymax_all = -1; mid = 0;
		for (c = 0; c < HA; c = c + 1) begin
			yel = 0;
			for (r = 0; r < VA; r = r + 1)
				if (img[r * HA + c] == 24'hFFFF00) begin
					yel = yel + 1;
					if (r < ymin_all) ymin_all = r;
					if (r > ymax_all) ymax_all = r;
					if (c == 0 && r >= 228 && r <= 240) mid = 1;
				end
			if (yel == 0) gaps = gaps + 1;
		end
		`CHECK(gaps == 0, "columns with no trace");
		// Peak 3548 and trough 548: rows 479 - s * 480 / 4096 = 64, 415
		// (the samples nearest the peak may miss it by a count or two).
		`CHECK(ymin_all >= 64 && ymin_all <= 65, "trace top not at the sine's peak");
		`CHECK(ymax_all >= 414 && ymax_all <= 415, "trace bottom not at the sine's trough");
		`CHECK(mid == 1, "column 0 is not at the trigger level");
		$display("scope_frame: trace rows %0d..%0d, %0d empty columns", ymin_all, ymax_all, gaps);

		$sformat(fname, "%0s/scope_frame.ppm", outdir);
		f = $fopen(fname, "wb");
		$fwrite(f, "P6\n%0d %0d\n255\n", HA, VA);
		for (r = 0; r < HA * VA; r = r + 1)
			$fwrite(f, "%c%c%c", img[r][23:16], img[r][15:8], img[r][7:0]);
		$fclose(f);
		$display("scope_frame: picture in %0s", fname);
		sim_finish;
	end

	initial begin
		#80_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
