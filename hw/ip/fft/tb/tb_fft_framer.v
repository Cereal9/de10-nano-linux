// SPDX-License-Identifier: GPL-2.0-only
// tb_fft_framer: fft_framer alone. Made-up frames go in the way fft_core
// gives them (512 bins on 512 clocks; the tag, fft_core's frame counter,
// goes up on bin 511), and a reader pops words the way dma_writer does (a
// pop, then the word on q the next clock; at most one pop every two
// clocks), sometimes stalling for a long time like a full ring.
//
// Frame k's bins are known: re = {k, 0, bin}, im = ~re, so every word
// read can be checked on its own. Covered:
//   - each frame out whole: bins 0..511 in order, re then im, the tag of
//     its bin 0 in every word (not the counter's next value at bin 511);
//   - FRAME_DIV: frames taken are 0, N, 2N, ... while nothing stalls;
//     FRAME_DIV 0 takes every frame, like 1;
//   - a stalled reader: offered frames that find the FIFO busy are
//     skipped whole and counted in LOST, `skip` pulses once for each;
//     SENT counts exactly the frames that come out;
//   - frames back to back (faster than the reader): alternate frames lost,
//     the rest whole;
//   - en = 0 in the middle of a taken frame: that frame still comes out
//     whole; no frame is offered while en = 0, but the FRAME_DIV count
//     goes on;
//   - reset empties everything: the next frame out is the next one taken.
`timescale 1ns / 1ps
`default_nettype none

module tb_fft_framer;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg         rst_n = 1'b0;
	reg         en = 1'b0;
	reg  [15:0] frame_div = 16'd1;
	reg         bin_valid = 1'b0;
	reg  [8:0]  bin = 9'd0;
	reg  [23:0] re = 24'd0, im = 24'd0;
	reg  [7:0]  tag = 8'd0;
	reg         rd = 1'b0;
	wire [31:0] q;
	wire        empty;
	wire [31:0] sent, lost;
	wire        skip;

	fft_framer dut (
		.clk(clk), .rst_n(rst_n), .en(en), .frame_div(frame_div),
		.bin_valid(bin_valid), .bin(bin), .re(re), .im(im), .tag(tag),
		.rd(rd), .q(q), .empty(empty), .sent(sent), .lost(lost), .skip(skip)
	);

	function [23:0] bin_re(input integer k, input integer b);
		bin_re = {k[7:0], 7'd0, b[8:0]};
	endfunction

	// ---- Source: frame k (fft_core's timing) --------------------------------
	integer next_frame = 0;			// number of the next frame made
	task frame;
		integer b;
		begin
			for (b = 0; b < 512; b = b + 1) begin
				bin_valid <= 1'b1;
				bin <= b[8:0];
				re <= bin_re(next_frame, b);
				im <= ~bin_re(next_frame, b);
				// fft_core's counter goes up with the last bin
				tag <= (b == 511) ? next_frame[7:0] + 8'd1 : next_frame[7:0];
				@(posedge clk);
			end
			bin_valid <= 1'b0;
			next_frame = next_frame + 1;
		end
	endtask

	task frames(input integer n, input integer gap);
		integer i;
		begin
			for (i = 0; i < n; i = i + 1) begin
				frame;
				repeat (gap) @(posedge clk);
			end
		end
	endtask

	// ---- Reader (dma_writer's pace) ---------------------------------------------
	reg     stall = 1'b0;
	reg     got = 1'b0;
	integer words = 0, frames_out = 0, out_tag = -1, bad = 0;
	integer taken [0:255];			// tags of the frames that came out
	reg  [23:0] want;
	integer w_bin, w_im;

	always @(posedge clk) begin
		if (got) begin
			// the word popped on the last edge is on q now
			w_bin = (words % 1024) / 2;
			w_im  = words % 2;
			if (words % 1024 == 0)
				out_tag = q[31:24];
			want = w_im ? ~bin_re(out_tag, w_bin) : bin_re(out_tag, w_bin);
			if (q[31:24] != out_tag || q[23:0] != want) begin
				if (bad < 5)
					$display("FAIL word %0d (bin %0d %0s): %h, expected %h", words, w_bin,
						 w_im ? "im" : "re", q, {out_tag[7:0], want});
				bad = bad + 1;
			end
			words = words + 1;
			if (words % 1024 == 0) begin
				taken[frames_out % 256] = out_tag;
				frames_out = frames_out + 1;
			end
		end
		// a pop happens on this edge if rd is high and there is a word
		got <= rd && !empty && rst_n;
		rd  <= 1'b0;
		if (!rd && !got && !stall && !empty && rst_n)
			rd <= 1'b1;
	end
	// rd on one edge, the word checked on the next, a clock's rest: a pop
	// every three clocks, a little slower than dma_writer's two.

	integer skips = 0;
	always @(posedge clk)
		if (skip)
			skips = skips + 1;

	task drain;
		begin
			stall = 1'b0;
			while (!empty)
				@(posedge clk);
			repeat (4) @(posedge clk);
		end
	endtask

	task restart;
		begin
			rst_n <= 1'b0;
			@(posedge clk);
			rst_n <= 1'b1;
			@(posedge clk);
			`CHECK(empty && sent == 0 && lost == 0, "reset did not empty the framer")
			words = 0;
			frames_out = 0;
			skips = 0;
		end
	endtask

	integer i, n_lost;

	initial begin
		repeat (3) @(posedge clk);
		rst_n <= 1'b1;
		en    <= 1'b1;
		@(posedge clk);

		// 1. Every frame, a reader that keeps up (gap 3200 > 1024 x 3)
		frame_div <= 16'd1;
		frames(5, 3200);
		drain;
		`CHECK(bad == 0, "words wrong (FRAME_DIV 1)")
		`CHECK(frames_out == 5 && sent == 5 && lost == 0,
		       $sformatf("FRAME_DIV 1: %0d out, SENT %0d, LOST %0d", frames_out, sent, lost))
		for (i = 0; i < 5; i = i + 1)
			`CHECK(taken[i] == i, $sformatf("frame %0d out has tag %0d", i, taken[i]))

		// 2. FRAME_DIV 3, from a fresh start: frames 0, 3, 6, 9 of 11
		restart;
		next_frame = 0;
		frame_div <= 16'd3;
		frames(11, 3200);
		drain;
		`CHECK(frames_out == 4 && sent == 4 && lost == 0,
		       $sformatf("FRAME_DIV 3: %0d out, SENT %0d, LOST %0d", frames_out, sent, lost))
		for (i = 0; i < 4; i = i + 1)
			`CHECK(taken[i] == 3 * i, $sformatf("FRAME_DIV 3: frame %0d out has tag %0d", i, taken[i]))

		// 3. FRAME_DIV 0 acts as 1
		restart;
		next_frame = 0;
		frame_div <= 16'd0;
		frames(3, 3200);
		drain;
		`CHECK(frames_out == 3 && taken[2] == 2, "FRAME_DIV 0 does not take every frame")

		// 4. A stalled reader (full ring): the first frame waits in the
		// FIFO, the next four are skipped whole and counted
		restart;
		next_frame = 0;
		frame_div <= 16'd1;
		stall = 1'b1;
		frames(5, 100);
		`CHECK(sent == 1 && lost == 4 && skips == 4,
		       $sformatf("stalled: SENT %0d, LOST %0d, %0d skip pulses", sent, lost, skips))
		drain;
		frames(2, 3200);
		drain;
		`CHECK(frames_out == 3 && taken[0] == 0 && taken[1] == 5 && taken[2] == 6,
		       $sformatf("after the stall: %0d out, tags %0d %0d %0d", frames_out, taken[0], taken[1], taken[2]))
		`CHECK(sent == frames_out, "SENT is not the frames that came out")

		// 5. Back to back, faster than the reader: alternate frames lost
		restart;
		next_frame = 0;
		frames(8, 0);
		drain;
		n_lost = lost;
		`CHECK(sent == frames_out && sent + n_lost == 8 && n_lost > 0,
		       $sformatf("back to back: SENT %0d, LOST %0d, %0d out", sent, n_lost, frames_out))
		for (i = 1; i < frames_out; i = i + 1)
			`CHECK(taken[i] > taken[i - 1], "back to back: frames out of order")

		// 6. en falls in the middle of a taken frame: it still comes out
		// whole; frames while en = 0 are not offered
		restart;
		next_frame = 0;
		fork
			frame;
			begin
				repeat (200) @(posedge clk);
				en <= 1'b0;
			end
		join
		frames(2, 3200);
		drain;
		`CHECK(frames_out == 1 && taken[0] == 0 && sent == 1 && lost == 0,
		       $sformatf("en = 0: %0d out, SENT %0d, LOST %0d", frames_out, sent, lost))
		en <= 1'b1;
		frames(1, 3200);
		drain;
		`CHECK(frames_out == 2 && taken[1] == 3, "en back to 1: the next frame not taken")

		// 6b. Frames go on counting for FRAME_DIV while en = 0: with
		// FRAME_DIV 3 and en off for frames 0 to 4, the first taken is 6
		restart;
		next_frame = 0;
		frame_div <= 16'd3;
		en <= 1'b0;
		frames(5, 100);
		en <= 1'b1;
		frames(4, 3200);
		drain;
		`CHECK(frames_out == 1 && taken[0] == 6,
		       $sformatf("FRAME_DIV 3 after en = 0: %0d out, first tag %0d", frames_out, taken[0]))
		frame_div <= 16'd1;
		next_frame = 4;			// case 7 expects frame 5 next

		// 7. Reset in the middle of a frame going out: the next frame out
		// is whole
		stall = 1'b0;
		fork
			frame;
			begin
				repeat (600) @(posedge clk);
				stall = 1'b1;		// let the last pop finish first
				repeat (4) @(posedge clk);
				rst_n <= 1'b0;
				@(posedge clk);
				rst_n <= 1'b1;
				@(posedge clk);
				stall = 1'b0;
			end
		join
		`CHECK(empty, "reset did not empty the framer")
		words = 0;
		frames_out = 0;
		frames(1, 3200);
		drain;
		`CHECK(frames_out == 1 && taken[0] == 5 && words == 1024,
		       $sformatf("after a reset: %0d out (%0d words), tag %0d", frames_out, words, taken[0]))

		`CHECK(bad == 0, $sformatf("%0d words wrong", bad))
		sim_finish;
	end

	initial begin
		#200_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
