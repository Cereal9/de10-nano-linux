// SPDX-License-Identifier: GPL-2.0-only
// Testbench for spec_mag: frames of bins in, every write out checked.
//
// Each level is checked two ways:
//
//   - exactly, against a model of the header's arithmetic (|re|, |im|,
//     max + 3/8 min, the leading one and the three bits after it);
//   - against the true magnitude, sqrt(re^2 + im^2) in real numbers: the
//     level in dB (level * 6.0206 / 8) may be at most 1.55 dB under and
//     0.6 dB over 20 log10 |X|, for |X| >= 64 (36 dB, below the screen's
//     noise floor; under that 3/8 min loses its low bits to the shifts).
//
// Bins: random ones of every size (a random number of bits, so small and
// large are as common), plus the edges: 0, 1, -1, full scale -2^23 on both
// parts, powers of two, re = im, and pure imaginary.
//
// Frames:
//   1. ready all along: 512 writes, addresses 0 to 511 in order, done
//      once, with the write of bin 511.
//   2. ready 0 at bin 0, then 1 from bin 5 on: nothing written (the whole
//      frame is skipped).
//   3. a frame cut short at bin 200, then a whole one from bin 0: 200
//      writes and no done, then 512 writes and done.
//   4. ready falling mid-frame (the buffer's ready never does, but the
//      frame taken at bin 0 must be written whole anyway).
//   5. frames back to back, with ready dropping one clock after done as
//      scope_frame_buf's does: the second frame (bin 0 the clock after
//      done) is skipped, the third taken.
//   6. reset mid-frame: no writes until the next bin 0.
//   7. reset while bin 0 is in the pipeline: that frame is not written.
// Gaps of random length between bins check that only in_valid moves it.
`timescale 1ns / 1ps
`default_nettype none

module tb_spec_mag;
	`include "sim.vh"

	reg clk = 1'b0, rst_n = 1'b0;
	always #10 clk = ~clk;

	reg               in_valid = 1'b0;
	reg  [8:0]        in_bin = 9'd0;
	reg  signed [23:0] re = 24'sd0, im = 24'sd0;
	reg               ready = 1'b1;
	wire              wr_en, done;
	wire [8:0]        wr_addr;
	wire [7:0]        wr_data;

	spec_mag dut (
		.clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_bin(in_bin),
		.re(re), .im(im), .ready(ready), .wr_en(wr_en),
		.wr_addr(wr_addr), .wr_data(wr_data), .done(done)
	);

	// --- Models ----------------------------------------------------------------------
	function [7:0] model_level;
		input signed [23:0] r, i;
		reg [23:0] a, b, mx, mn, m;
		integer p, k;
		reg [2:0] f;
		begin
			a = r[23] ? -r : r;
			b = i[23] ? -i : i;
			mx = (a > b) ? a : b;
			mn = (a > b) ? b : a;
			m = mx + mn / 4 + mn / 8;
			p = 0;
			for (k = 0; k < 24; k = k + 1)
				if (m[k]) p = k;
			f = 0;
			for (k = 1; k <= 3; k = k + 1)
				if (p - k >= 0) f[3-k] = m[p-k];
			model_level = p * 8 + f;
		end
	endfunction

	// The bins sent, by number, to look up what a write should hold.
	reg signed [23:0] sent_re [0:511];
	reg signed [23:0] sent_im [0:511];

	// --- Checker ----------------------------------------------------------------
	integer writes = 0, dones = 0, wrong = 0, inexact = 0, order_errs = 0;
	integer next_addr = 0;
	integer done_addr = -1;
	real    mag, db_true, db_lvl, err, err_min = 0.0, err_max = 0.0;
	always @(posedge clk) begin
		if (wr_en) begin
			if (wr_addr != next_addr[8:0])
				order_errs = order_errs + 1;
			next_addr = wr_addr + 1;
			if (wr_data !== model_level(sent_re[wr_addr], sent_im[wr_addr])) begin
				if (wrong < 5)
					$display("  bin %0d (%0d, %0d): level %0d, want %0d",
						 wr_addr, sent_re[wr_addr], sent_im[wr_addr],
						 wr_data, model_level(sent_re[wr_addr], sent_im[wr_addr]));
				wrong = wrong + 1;
			end
			mag = $sqrt(1.0 * sent_re[wr_addr] * sent_re[wr_addr] +
				    1.0 * sent_im[wr_addr] * sent_im[wr_addr]);
			if (mag >= 64.0) begin
				db_true = 20.0 * $log10(mag);
				db_lvl  = wr_data * 6.0206 / 8.0;
				err = db_lvl - db_true;
				if (err < err_min) err_min = err;
				if (err > err_max) err_max = err;
				if (err < -1.55 || err > 0.6) begin
					if (inexact < 5)
						$display("  bin %0d (%0d, %0d): %f dB, true %f dB",
							 wr_addr, sent_re[wr_addr], sent_im[wr_addr],
							 db_lvl, db_true);
					inexact = inexact + 1;
				end
			end
			writes = writes + 1;
		end
		if (done) begin
			dones = dones + 1;
			done_addr = wr_en ? wr_addr : -1;
		end
	end

	// --- Bins ---------------------------------------------------------------------
	integer seed = 11;

	function signed [23:0] rnd_part;
		input integer dummy;
		integer bits;
		reg signed [23:0] v;
		begin
			bits = $unsigned($random(seed)) % 25;	// 0 to 24 bits
			v = $random(seed);
			if (bits < 24)
				v = v & ((24'sd1 <<< bits) - 1);
			if ($random(seed) & 1)
				v = -v;
			rnd_part = v;
		end
	endfunction

	task pick;
		input integer b;
		begin
			case (b)
			0:   begin sent_re[b] = 0;            sent_im[b] = 0;            end
			1:   begin sent_re[b] = 1;            sent_im[b] = 0;            end
			2:   begin sent_re[b] = -1;           sent_im[b] = -1;           end
			3:   begin sent_re[b] = -24'sd8388608; sent_im[b] = -24'sd8388608; end
			4:   begin sent_re[b] = 24'sd8388607; sent_im[b] = 0;            end
			5:   begin sent_re[b] = 0;            sent_im[b] = -24'sd524288; end
			6:   begin sent_re[b] = 24'sd524288;  sent_im[b] = 24'sd524288;  end
			7:   begin sent_re[b] = 24'sd1000;    sent_im[b] = 24'sd375;     end
			8:   begin sent_re[b] = 24'sd65535;   sent_im[b] = 0;            end
			9:   begin sent_re[b] = 0;            sent_im[b] = 24'sd65536;   end
			default: begin sent_re[b] = rnd_part(0); sent_im[b] = rnd_part(0); end
			endcase
		end
	endtask

	// Sends bins first..last-1 of a frame, a random gap before each.
	// ready_at: ready is set to ready_val when bin ready_at is sent.
	task send;
		input integer first, last;
		input integer ready_at;
		input         ready_val;
		integer b;
		begin
			for (b = first; b < last; b = b + 1) begin
				repeat ($unsigned($random(seed)) % 3) @(posedge clk);
				pick(b);
				if (b == ready_at) ready <= ready_val;
				in_valid <= 1'b1;
				in_bin   <= b[8:0];
				re       <= sent_re[b];
				im       <= sent_im[b];
				@(posedge clk);
				in_valid <= 1'b0;
			end
		end
	endtask

	task settle;
		repeat (6) @(posedge clk);
	endtask

	task expect_n;
		input integer w, d;
		input [8*48-1:0] what;
		begin
			`CHECK(writes == w, what);
			`CHECK(dones == d, what);
			if (writes != w || dones != d)
				$display("  %0s: %0d writes, %0d done; want %0d, %0d",
					 what, writes, dones, w, d);
			writes = 0;
			dones = 0;
			next_addr = 0;
		end
	endtask

	integer n;
	initial begin
		repeat (3) @(posedge clk);
		rst_n = 1'b1;
		@(posedge clk);

		// 1. Ready all along, several frames for many random bins.
		for (n = 0; n < 20; n = n + 1) begin
			send(0, 512, -1, 1'b1);
			settle;
			expect_n(512, 1, "1: a whole frame");
			`CHECK(done_addr == 511, "1: done not with the write of bin 511");
		end

		// 2. Not ready at bin 0: the frame is skipped, even when ready
		// comes back at bin 5.
		ready <= 1'b0;
		send(0, 512, 5, 1'b1);
		settle;
		expect_n(0, 0, "2: frame not ready at bin 0 skipped");

		// 3. Cut short at bin 200, then a whole frame.
		send(0, 200, -1, 1'b1);
		settle;
		expect_n(200, 0, "3: frame cut short, no done");
		send(0, 512, -1, 1'b1);
		settle;
		expect_n(512, 1, "3: whole frame after a cut one");

		// 4. ready falls mid-frame: the frame taken at bin 0 is written
		// whole.
		send(0, 512, 100, 1'b0);
		settle;
		expect_n(512, 1, "4: taken frame written whole");
		ready <= 1'b1;

		// 5. Back to back, no gaps: ready drops the clock after done and
		// comes back later (the display took the bank).
		fork
			begin
				for (n = 0; n < 3 * 512; n = n + 1) begin
					pick(n % 512);
					in_valid <= 1'b1;
					in_bin   <= n % 512;
					re       <= sent_re[n % 512];
					im       <= sent_im[n % 512];
					@(posedge clk);
				end
				in_valid <= 1'b0;
			end
			begin
				wait (done);
				@(posedge clk);
				ready <= 1'b0;		// one clock after done
				repeat (300) @(posedge clk);
				ready <= 1'b1;		// before the third frame's bin 0
			end
		join
		settle;
		expect_n(1024, 2, "5: back to back: first and third frames");

		// 6. Reset mid-frame.
		send(0, 100, -1, 1'b1);
		rst_n <= 1'b0;
		@(posedge clk);
		rst_n <= 1'b1;
		writes = 0;
		next_addr = 0;
		send(100, 300, -1, 1'b1);
		settle;
		expect_n(0, 0, "6: nothing after reset until bin 0");
		send(0, 512, -1, 1'b1);
		settle;
		expect_n(512, 1, "6: a whole frame after reset");

		// 7. Reset with bin 0 just inside (stage 1): it is dropped, so
		// the rest of that frame is not written either.
		in_valid <= 1'b1;
		in_bin   <= 9'd0;
		re       <= 24'sd1000;
		im       <= 24'sd0;
		@(posedge clk);
		in_valid <= 1'b0;
		rst_n    <= 1'b0;
		@(posedge clk);
		rst_n    <= 1'b1;
		send(1, 512, -1, 1'b1);
		settle;
		expect_n(0, 0, "7: bin 0 in the pipeline at reset dropped");

		`CHECK(order_errs == 0, "writes not in bin order");
		`CHECK(wrong == 0, "levels differ from the model");
		`CHECK(inexact == 0, "levels outside -1.55 to +0.6 dB of the true magnitude");
		$display("spec_mag: level - true dB from %f to %f", err_min, err_max);
		sim_finish;
	end

	initial begin
		#20_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
