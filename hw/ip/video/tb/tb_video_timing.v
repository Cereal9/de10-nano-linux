// SPDX-License-Identifier: GPL-2.0-only
// Tests video_timing by measuring its outputs, not by copying its counters:
// for 640x480 at 60 Hz (negative syncs), 1280x720 at 60 Hz (CEA-861 VIC 4,
// positive syncs, hw/adc's mode since F6) and a tiny mode, every line and frame must have the lengths, porches and pulse
// widths of the mode, x and y must count the visible pixels in order, and
// frame_start must mark pixel (0, 0) and nothing else.
`timescale 1ns / 1ps

module tb_video_timing;
	`include "sim.vh"

	reg clk = 1'b0;
	always #20 clk = ~clk;			// 25 MHz, close to 25.175

	reg rst_n = 1'b0;

	// 640x480 at 60 Hz, the defaults.
	wire [11:0] x0, y0;
	wire        de0, hs0, vs0, fs0;
	video_timing dut0 (
		.clk(clk), .rst_n(rst_n), .x(x0), .y(y0), .de(de0),
		.hsync(hs0), .vsync(vs0), .frame_start(fs0)
	);
	video_check #(.NAME("640x480")) chk0 (
		.clk(clk), .rst_n(rst_n), .x(x0), .y(y0), .de(de0),
		.hsync(hs0), .vsync(vs0), .frame_start(fs0)
	);

	// 1280x720 at 60 Hz, as hw/adc sets it (F6).
	wire [11:0] x2, y2;
	wire        de2, hs2, vs2, fs2;
	video_timing #(
		.H_ACTIVE(1280), .H_FP(110), .H_SYNC(40), .H_BP(220),
		.V_ACTIVE(720),  .V_FP(5),   .V_SYNC(5),  .V_BP(20),
		.HS_POS(1'b1), .VS_POS(1'b1)
	) dut2 (
		.clk(clk), .rst_n(rst_n), .x(x2), .y(y2), .de(de2),
		.hsync(hs2), .vsync(vs2), .frame_start(fs2)
	);
	video_check #(
		.H_ACTIVE(1280), .H_FP(110), .H_SYNC(40), .H_BP(220),
		.V_ACTIVE(720),  .V_FP(5),   .V_SYNC(5),  .V_BP(20),
		.HS_POS(1'b1), .VS_POS(1'b1), .NAME("1280x720")
	) chk2 (
		.clk(clk), .rst_n(rst_n), .x(x2), .y(y2), .de(de2),
		.hsync(hs2), .vsync(vs2), .frame_start(fs2)
	);

	// A tiny mode with positive syncs, to test the parameters and run
	// many frames quickly.
	wire [11:0] x1, y1;
	wire        de1, hs1, vs1, fs1;
	video_timing #(
		.H_ACTIVE(8), .H_FP(2), .H_SYNC(3), .H_BP(4),
		.V_ACTIVE(5), .V_FP(1), .V_SYNC(2), .V_BP(3),
		.HS_POS(1'b1), .VS_POS(1'b1)
	) dut1 (
		.clk(clk), .rst_n(rst_n), .x(x1), .y(y1), .de(de1),
		.hsync(hs1), .vsync(vs1), .frame_start(fs1)
	);
	video_check #(
		.H_ACTIVE(8), .H_FP(2), .H_SYNC(3), .H_BP(4),
		.V_ACTIVE(5), .V_FP(1), .V_SYNC(2), .V_BP(3),
		.HS_POS(1'b1), .VS_POS(1'b1), .NAME("tiny")
	) chk1 (
		.clk(clk), .rst_n(rst_n), .x(x1), .y(y1), .de(de1),
		.hsync(hs1), .vsync(vs1), .frame_start(fs1)
	);

	initial begin
		repeat (5) @(posedge clk);
		rst_n = 1'b1;
		// Three whole 1280x720 frames (1650 x 750 clocks each), so
		// several 640x480 ones; the tiny mode runs thousands.
		repeat (3 * 1650 * 750 + 10) @(posedge clk);
		#1;
		`CHECK(chk0.frames >= 2, "640x480: fewer than 2 whole frames measured")
		`CHECK(chk2.frames >= 2, "1280x720: fewer than 2 whole frames measured")
		`CHECK(chk1.frames >= 100, "tiny: fewer than 100 whole frames measured")
		$display("640x480: %0d frames, %0d lines; 1280x720: %0d frames, %0d lines; tiny: %0d frames",
			chk0.frames, chk0.lines_seen, chk2.frames, chk2.lines_seen, chk1.frames);

		// Reset in the middle of a frame: outputs go idle, and it starts
		// again at pixel (0, 0).
		@(negedge clk) rst_n = 1'b0;
		repeat (3) @(posedge clk);
		@(negedge clk) rst_n = 1'b1;
		@(posedge clk); #1;
		`CHECK(fs0 && de0 && x0 == 0 && y0 == 0, "640x480: no restart at (0, 0) after reset")
		`CHECK(fs2 && de2 && x2 == 0 && y2 == 0, "1280x720: no restart at (0, 0) after reset")
		sim_errors = sim_errors + chk0.sim_errors + chk1.sim_errors + chk2.sim_errors;
		sim_finish;
	end
endmodule

// Checks one video_timing instance. All counts are in pixel clocks; a
// "line" is H_TOTAL clocks, measured from one sync pulse to the next.
module video_check #(
	parameter integer H_ACTIVE = 640, H_FP = 16, H_SYNC = 96, H_BP = 48,
	parameter integer V_ACTIVE = 480, V_FP = 10, V_SYNC = 2,  V_BP = 33,
	parameter [0:0]   HS_POS = 1'b0, VS_POS = 1'b0,
	parameter         NAME = "dut"
) (
	input wire        clk,
	input wire        rst_n,
	input wire [11:0] x,
	input wire [11:0] y,
	input wire        de,
	input wire        hsync,
	input wire        vsync,
	input wire        frame_start
);
	// Like sim.vh's `CHECK, with the instance name in the message; errors
	// go into this module's sim_errors, which the testbench adds up.
	integer sim_errors = 0;
`define CHK(cond, msg) \
	begin \
		if (!(cond)) begin \
			sim_errors = sim_errors + 1; \
			$display("FAIL at %0t: %0s: %0s", $realtime, NAME, msg); \
		end \
	end

	localparam integer H_TOTAL = H_ACTIVE + H_FP + H_SYNC + H_BP;
	localparam integer V_TOTAL = V_ACTIVE + V_FP + V_SYNC + V_BP;

	wire hs = (hsync == HS_POS);		// 1 inside the pulse, either polarity
	wire vs = (vsync == VS_POS);

	reg     hs_d = 1'b0, vs_d = 1'b0, de_d = 1'b0;
	integer t = 0;				// clocks since reset ended
	integer hs_rise = -1, de_fall = -1, hs_fall = -1, de_rise = -1;
	integer vs_rise = -1, vs_fall = -1, line_start = -1, last_line = -1;
	integer de_run = 0, de_frame = 0, lines_vis = 0, line_had_de = 0;
	integer exp_x = 0, exp_y = 0, line_y = -1;
	integer frames = 0, lines_seen = 0;

	// The reset is synchronous and the outputs registered, so they are idle
	// from the second clock of a reset on.
	reg rst_d = 1'b1;
	always @(posedge clk) rst_d <= rst_n;

	always @(posedge clk) begin
		if (!rst_n) begin
			if (!rst_d)
				`CHK(!de && !hs && !vs && !frame_start, "not idle in reset")
			// Measure afresh after a reset.
			hs_d <= 1'b0; vs_d <= 1'b0; de_d <= 1'b0;
			hs_rise <= -1; de_fall <= -1; hs_fall <= -1; de_rise <= -1;
			vs_rise <= -1; vs_fall <= -1; last_line <= -1;
			de_run <= 0; de_frame <= 0; lines_vis <= 0;
			line_had_de = 0; exp_x = 0; exp_y = 0;
		end else begin
			t <= t + 1;
			hs_d <= hs;
			vs_d <= vs;
			de_d <= de;

			// HSYNC: period H_TOTAL, width H_SYNC, front porch after DE.
			if (hs && !hs_d) begin
				if (hs_rise >= 0)
					`CHK(t - hs_rise == H_TOTAL, "line length")
				if (de_fall >= 0 && line_had_de)
					`CHK(t - de_fall == H_FP, "front porch")
				hs_rise <= t;
				lines_seen <= lines_seen + 1;
			end
			if (!hs && hs_d) begin
				`CHK(t - hs_rise == H_SYNC, "HSYNC width")
				hs_fall <= t;
			end

			// DE: H_ACTIVE clocks a visible line, back porch before it.
			if (de && !de_d) begin
				if (hs_fall >= 0)
					`CHK(t - hs_fall == H_BP, "back porch")
				de_rise <= t;
				line_had_de = 1;
			end
			if (!de && de_d) begin
				`CHK(de_run == H_ACTIVE, "visible pixels per line")
				de_fall <= t;
				lines_vis <= lines_vis + 1;
			end
			de_run <= de ? de_run + 1 : 0;

			// Coordinates: x counts 0.. along a line, y once per line.
			if (de) begin
				if (!de_d) begin
					`CHK(x == 0, "x not 0 at line start")
					`CHK(y == exp_y, "y not the next line")
					exp_x = 1;
				end else begin
					`CHK(x == exp_x, "x skipped")
					`CHK(y == exp_y, "y changed inside a line")
					exp_x = exp_x + 1;
				end
				if (x == H_ACTIVE - 1)
					exp_y = (y == V_ACTIVE - 1) ? 0 : y + 1;
				de_frame <= de_frame + 1;
			end

			// frame_start: exactly the clock of pixel (0, 0).
			`CHK(frame_start == (de && x == 0 && y == 0), "frame_start")

			// VSYNC: period one frame, width V_SYNC lines, both porches.
			// It moves at the start of a line, where the line counter steps.
			if (vs && !vs_d) begin
				if (vs_rise >= 0) begin
					`CHK(t - vs_rise == V_TOTAL * H_TOTAL, "frame length")
					`CHK(lines_vis == V_ACTIVE, "visible lines per frame")
					`CHK(de_frame == H_ACTIVE * V_ACTIVE, "visible pixels per frame")
					frames <= frames + 1;
				end
				if (last_line >= 0)
					`CHK(t - last_line == (V_FP + 1) * H_TOTAL, "vertical front porch")
				vs_rise <= t;
				lines_vis <= 0;
				de_frame <= 0;
			end
			if (!vs && vs_d) begin
				`CHK(t - vs_rise == V_SYNC * H_TOTAL, "VSYNC width")
				vs_fall <= t;
			end
			if (frame_start && vs_fall >= 0)
				`CHK(t - vs_fall == V_BP * H_TOTAL, "vertical back porch")

			// Remember where the last visible line started.
			if (de && !de_d && y == V_ACTIVE - 1)
				last_line <= t;
			if (!de && de_d)
				line_had_de = 0;
		end
	end
endmodule
