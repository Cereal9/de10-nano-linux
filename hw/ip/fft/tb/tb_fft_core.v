// SPDX-License-Identifier: GPL-2.0-only
// tb_fft_core: the whole FFT against sw/fftref's fixed-point model, bit
// for bit, on every vector `fftref golden` writes (+outdir): 11 signals,
// each with the rectangular and the Hann window. For each frame:
//   - the RAM after the load pass against fft_<v>_<w>_s0.hex, and after
//     every stage k against _s<k>.hex (all 1024 words, re and im), so a
//     mismatch points at the stage that made it;
//   - the 512 bins out, in order, against _bins.hex;
//   - FRAMES counts it, CYCLES is the same for every frame.
// Then:
//   - frames arriving faster than the engine: one computed, the ones that
//     filled while it was busy dropped and counted, the next one right;
//   - a frame filling the other bank while one is computed: both right;
//   - reset in the middle of a stage, then a frame computed right;
//   - samples one every 134 clocks (the ADC's top rate) for one frame.
`timescale 1ns / 1ps
`default_nettype none

module tb_fft_core;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg         rst_n = 1'b0;
	reg         window_en = 1'b0;
	reg         in_valid = 1'b0;
	reg  [11:0] in_sample = 12'd0;
	wire        out_valid, frame_done, busy;
	wire [8:0]  out_bin;
	wire signed [23:0] out_re, out_im;
	wire [15:0] cycles;
	wire [31:0] frames, dropped;

	fft_core dut (
		.clk(clk), .rst_n(rst_n), .window_en(window_en),
		.in_valid(in_valid), .in_sample(in_sample),
		.out_valid(out_valid), .out_bin(out_bin), .out_re(out_re), .out_im(out_im),
		.frame_done(frame_done), .busy(busy),
		.cycles(cycles), .frames(frames), .dropped(dropped)
	);

	reg [8*512-1:0] dir, fname;
	reg [8*16-1:0]  vec, wn;
	reg [11:0] xin  [0:1023];
	reg [47:0] gst  [0:11*1024-1];		// golden RAM after load (0) and stage k, at k * 1024
	reg [47:0] gbin [0:511];
	reg        stage_check = 1'b0;		// compare the RAMs this frame
	integer    bins_seen, stage_errs, bin_errs;
	integer    w, k;

	// --- Stage checker: at the end of each DRAIN, the RAM just written ----
	always @(posedge clk) begin
		if (stage_check && dut.state == 3'd3 && dut.drain == 3'd1) begin
			// after_load: RAM 0 holds s0; after stage s: RAM (s+1)%2 holds s<s+1>
			k = dut.after_load ? 0 : dut.s + 1;
			for (w = 0; w < 1024; w = w + 1) begin
				if (((k % 2) ? dut.u_ram1.ram[w] : dut.u_ram0.ram[w]) !== gst[k * 1024 + w]) begin
					if (stage_errs < 5)
						$display("FAIL %0s %0s: after %0s %0d, word %0d is %h, model %h",
							 vec, wn, k ? "stage" : "load", k, w,
							 (k % 2) ? dut.u_ram1.ram[w] : dut.u_ram0.ram[w], gst[k * 1024 + w]);
					stage_errs = stage_errs + 1;
				end
			end
		end
	end

	// --- Bin checker ------------------------------------------------------
	always @(posedge clk) begin
		if (out_valid) begin
			if (stage_check) begin
				if (out_bin != bins_seen[8:0] || {out_re, out_im} !== gbin[bins_seen % 512]) begin
					if (bin_errs < 5)
						$display("FAIL %0s %0s: bin %0d (index %0d) is (%0d, %0d), model (%0d, %0d)",
							 vec, wn, bins_seen, out_bin, out_re, out_im,
							 $signed(gbin[bins_seen % 512][47:24]), $signed(gbin[bins_seen % 512][23:0]));
					bin_errs = bin_errs + 1;
				end
			end
			bins_seen = bins_seen + 1;
		end
	end

	task load_golden(input [8*16-1:0] v, input integer hann);
		integer st;
		begin
			vec = v;
			wn = hann ? "hann" : "rect";
			$sformat(fname, "%0s/fft_%0s_%0s_in.hex", dir, v, wn);
			$readmemh(fname, xin);
			for (st = 0; st <= 10; st = st + 1) begin
				$sformat(fname, "%0s/fft_%0s_%0s_s%0d.hex", dir, v, wn, st);
				$readmemh(fname, gst, st * 1024, st * 1024 + 1023);
			end
			$sformat(fname, "%0s/fft_%0s_%0s_bins.hex", dir, v, wn);
			$readmemh(fname, gbin);
		end
	endtask

	task feed_frame(input integer gap);
		integer n;
		begin
			for (n = 0; n < 1024; n = n + 1) begin
				in_valid <= 1'b1;
				in_sample <= xin[n];
				@(posedge clk);
				in_valid <= 1'b0;
				repeat (gap - 1) @(posedge clk);
			end
		end
	endtask

	reg [11:0] xin2 [0:1023];

	task feed_frame2(input integer gap);
		integer n;
		begin
			for (n = 0; n < 1024; n = n + 1) begin
				in_valid <= 1'b1;
				in_sample <= xin2[n];
				@(posedge clk);
				in_valid <= 1'b0;
				repeat (gap - 1) @(posedge clk);
			end
		end
	endtask

	task wait_done;
		integer t;
		begin
			t = 0;
			while (!frame_done && t < 20000) begin
				@(posedge clk);
				t = t + 1;
			end
			`CHECK(frame_done, $sformatf("%0s %0s: no frame_done", vec, wn))
			@(posedge clk);
		end
	endtask

	// One golden frame through the core, every stage checked.
	task run_frame(input [8*16-1:0] v, input integer hann, input integer gap);
		begin
			load_golden(v, hann);
			window_en <= hann[0];
			bins_seen = 0;
			stage_errs = 0;
			bin_errs = 0;
			stage_check = 1'b1;
			feed_frame(gap);
			wait_done;
			stage_check = 1'b0;
			`CHECK(stage_errs == 0, $sformatf("%0s %0s: %0d words wrong after load/stages", v, wn, stage_errs))
			`CHECK(bin_errs == 0, $sformatf("%0s %0s: %0d bins wrong", v, wn, bin_errs))
			`CHECK(bins_seen == 512, $sformatf("%0s %0s: %0d bins out", v, wn, bins_seen))
		end
	endtask

	integer hann, f0, d0, cyc0, i;

	initial begin
		if (!$value$plusargs("outdir=%s", dir))
			dir = ".";
		repeat (3) @(posedge clk);
		rst_n <= 1'b1;
		@(posedge clk);

		// --- Every vector, both windows ------------------------------------
		cyc0 = -1;
		for (hann = 0; hann < 2; hann = hann + 1) begin
			run_frame("impulse", hann, 2);
			if (cyc0 < 0) begin
				cyc0 = cycles;
				$display("CYCLES = %0d clocks a frame", cyc0);
			end
			run_frame("dc", hann, 2);
			run_frame("tone", hann, 2);
			run_frame("between", hann, 2);
			run_frame("two", hann, 2);
			run_frame("alt", hann, 2);
			run_frame("noise", hann, 2);
			run_frame("ramp0", hann, 2);
			run_frame("ramp1", hann, 2);
			run_frame("ramp2", hann, 2);
			run_frame("ramp3", hann, 2);
			`CHECK(cycles == cyc0, $sformatf("CYCLES %0d, first frame %0d", cycles, cyc0))
		end
		`CHECK(frames == 22, $sformatf("FRAMES %0d after 22 frames", frames))
		`CHECK(dropped == 0, $sformatf("DROPPED %0d with no overrun", dropped))
		`CHECK(cyc0 > 1024 + 10 * 512 + 512 && cyc0 < 7000, $sformatf("CYCLES %0d out of range", cyc0))

		// --- Frames faster than the engine ----------------------------------
		// Three frames back to back at a sample a clock: the first is
		// computed (as "tone"); the second and third fill while it runs and
		// are dropped. Then "noise" is computed right.
		f0 = frames;
		d0 = dropped;
		load_golden("tone", 1);
		window_en <= 1'b1;
		feed_frame(1);
		feed_frame(1);
		feed_frame(1);
		while (busy) @(posedge clk);
		`CHECK(frames == f0 + 1, $sformatf("overrun: %0d frames computed, expected 1", frames - f0))
		`CHECK(dropped == d0 + 2, $sformatf("overrun: %0d frames dropped, expected 2", dropped - d0))
		run_frame("noise", 1, 1);

		// --- A frame filling while the last one is computed ----------------
		// "two" then "noise", back to back, a sample every 8 clocks: noise
		// fills the other bank during two's whole computation (6,725 clocks
		// against 8,192), then is computed itself. Both checked in full.
		f0 = frames;
		load_golden("noise", 1);
		for (i = 0; i < 1024; i = i + 1)
			xin2[i] = xin[i];
		load_golden("two", 1);
		window_en <= 1'b1;
		bins_seen = 0;
		stage_errs = 0;
		bin_errs = 0;
		stage_check = 1'b1;
		feed_frame(8);
		fork
			feed_frame2(8);
			begin
				wait_done;		// two is out; noise is still filling
				`CHECK(stage_errs == 0 && bin_errs == 0 && bins_seen == 512,
				       $sformatf("two, while noise fills: %0d words, %0d bins wrong, %0d out",
						 stage_errs, bin_errs, bins_seen))
				`CHECK(busy == 1'b0, "noise started before it had filled")
				load_golden("noise", 1);
				bins_seen = 0;
				stage_errs = 0;
				bin_errs = 0;
			end
		join
		wait_done;
		stage_check = 1'b0;
		`CHECK(frames == f0 + 2, $sformatf("two frames back to back: %0d computed", frames - f0))
		`CHECK(stage_errs == 0 && bin_errs == 0 && bins_seen == 512,
		       $sformatf("noise, after two: %0d words, %0d bins wrong, %0d out",
				 stage_errs, bin_errs, bins_seen))

		// --- Reset in the middle of a stage -------------------------------
		load_golden("two", 0);
		window_en <= 1'b0;
		feed_frame(1);
		while (!(dut.state == 3'd2 && dut.s == 4'd3 && dut.cnt == 10'd200)) @(posedge clk);
		rst_n <= 1'b0;
		repeat (2) @(posedge clk);
		rst_n <= 1'b1;
		@(posedge clk);
		`CHECK(!busy && frames == 0 && dropped == 0, "reset did not clear the core")
		run_frame("between", 1, 3);

		// --- The ADC's top rate, one frame --------------------------------
		run_frame("ramp2", 0, 134);
		`CHECK(cycles == cyc0, $sformatf("CYCLES %0d at the top rate, %0d before", cycles, cyc0))

		// No output while idle
		bins_seen = 0;
		for (i = 0; i < 100; i = i + 1)
			@(posedge clk);
		`CHECK(bins_seen == 0, "bins out with no frame")

		sim_finish;
	end

	initial begin
		#400_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
