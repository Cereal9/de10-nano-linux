// SPDX-License-Identifier: GPL-2.0-only
// Testbench for scope_capture: feeds sample streams and checks every column
// it writes against a reference model, plus directed checks on the trigger.
//
// The model works on whole samples, not clocks: it keeps a list position in
// the stream, waits for the trigger by the rules in scope_capture's header
// (rise through LEVEL after a sample below LEVEL - HYST, or the auto
// timeout), then takes N samples a column and works out min and max.
// Samples come every GAP clocks (GAP >= 3), so none falls in the one clock
// the DUT spends in WAIT between sweeps while ready is 1.
//
// Cases:
//   1. sine, N = 1: columns are the samples, trigger point checked
//   2. sine, N = 4 and N = 32: min/max per column
//   3. DC level: no trigger, auto after (COLS-1)*N samples
//   4. noise around LEVEL (+-20 counts): hysteresis stops any trigger
//   5. ready dropped one clock after sweep_done, as scope_frame_buf
//      does: no writes, samples dropped, then a new sweep once ready
//      returns
//   6. shift changed mid-sweep: the sweep keeps its N
//   7. reset mid-sweep: back to WAIT, no stray writes
`timescale 1ns / 1ps
`default_nettype none

module tb_scope_capture;
	`include "sim.vh"

	localparam integer COLS  = 40;		// short sweeps, same logic
	localparam integer LEVEL = 2048;
	localparam integer HYST  = 64;
	localparam integer GAP   = 3;

	reg         clk = 1'b0;
	reg         rst_n = 1'b0;
	reg  [11:0] sample = 12'd0;
	reg         valid = 1'b0;
	reg  [2:0]  shift = 3'd0;
	reg         ready = 1'b1;
	wire        wr_en, sweep_done;
	wire [9:0]  wr_col;
	wire [23:0] wr_data;

	always #10 clk = ~clk;			// 50 MHz

	scope_capture #(.COLS(COLS), .LEVEL(LEVEL), .HYST(HYST)) dut (
		.clk(clk), .rst_n(rst_n), .sample(sample), .valid(valid),
		.shift(shift), .ready(ready), .wr_en(wr_en), .wr_col(wr_col),
		.wr_data(wr_data), .sweep_done(sweep_done)
	);

	// --- The stream: kind and parameters, sample k --------------------------
	localparam integer K_SINE = 0, K_DC = 1, K_NOISE = 2;
	integer kind = K_SINE;
	integer period = 50, amp = 1500, dc = 1000;
	integer seed = 1;
	integer stream [0:200000];
	integer n_stream;

	task make_stream;
		input integer n;
		integer k, v;
		begin
			for (k = 0; k < n; k = k + 1) begin
				case (kind)
				K_SINE:  v = LEVEL + $rtoi(amp * $sin(6.283185307 * k / period));
				K_DC:    v = dc;
				default: v = LEVEL - 20 + ($unsigned($random(seed)) % 41);
				endcase
				stream[k] = v;
			end
			n_stream = n;
		end
	endtask

	// --- Model -----------------------------------------------------------------
	// From stream position pos, where does the sweep start, and what are its
	// columns? Returns the start index (or -1 if the stream runs out).
	integer exp_min [0:COLS-1];
	integer exp_max [0:COLS-1];
	integer exp_start;

	task model_sweep;
		input integer pos;		// first sample the DUT sees in ARM
		input integer n;		// samples a column
		integer k, waited, was_low, c, j, v;
		begin
			exp_start = -1;
			was_low = 0;
			waited = 0;
			for (k = pos; k < n_stream && exp_start < 0; k = k + 1) begin
				if ((was_low && stream[k] >= LEVEL) || waited == (COLS - 1) * n)
					exp_start = k;
				if (stream[k] < LEVEL - HYST)
					was_low = 1;
				waited = waited + 1;
			end
			for (c = 0; c < COLS; c = c + 1) begin
				exp_min[c] = 4096;
				exp_max[c] = -1;
				for (j = 0; j < n; j = j + 1) begin
					v = stream[exp_start + c * n + j];
					if (v < exp_min[c]) exp_min[c] = v;
					if (v > exp_max[c]) exp_max[c] = v;
				end
			end
		end
	endtask

	// --- Driver: one sample every GAP clocks, counted ------------------------
	integer pos = 0;			// index of the next sample to send
	reg     run = 1'b0;
	integer g = 0;
	always @(posedge clk) begin
		valid <= 1'b0;
		if (run && pos < n_stream) begin
			g = g + 1;
			if (g == GAP) begin
				g = 0;
				sample <= stream[pos][11:0];
				valid  <= 1'b1;
				pos    <= pos + 1;
			end
		end
	end

	// ready as scope_frame_buf makes it, when hold is set: it drops on the
	// clock after sweep_done (its req toggles then), and the test raises
	// it again.
	reg hold = 1'b0;
	always @(posedge clk)
		if (hold && sweep_done)
			ready <= 1'b0;

	// --- Monitor: collect the writes of one sweep -------------------------------
	integer got_min [0:COLS-1];
	integer got_max [0:COLS-1];
	integer n_writes = 0, bad_order = 0;
	integer done_seen = 0;
	always @(posedge clk) begin
		if (wr_en) begin
			if (wr_col != n_writes)
				bad_order = bad_order + 1;
			if (n_writes < COLS) begin
				got_max[n_writes] = wr_data[23:12];
				got_min[n_writes] = wr_data[11:0];
			end
			n_writes = n_writes + 1;
		end
		if (sweep_done)
			done_seen = done_seen + 1;
	end

	// --- One sweep, checked -------------------------------------------------------
	// The DUT is in ARM (or about to be) when the next sample is pos.
	integer c, errs, first;
	task check_sweep;
		input integer n;
		input [8*24-1:0] what;
		begin
			first = pos;
			model_sweep(first, n);
			n_writes = 0;
			bad_order = 0;
			done_seen = 0;
			wait (done_seen == 1);
			@(posedge clk);
			errs = 0;
			for (c = 0; c < COLS; c = c + 1)
				if (got_min[c] != exp_min[c] || got_max[c] != exp_max[c]) begin
					if (errs < 3)
						$display("  %0s col %0d: got %0d..%0d, want %0d..%0d",
							 what, c, got_min[c], got_max[c],
							 exp_min[c], exp_max[c]);
					errs = errs + 1;
				end
			`CHECK(errs == 0, {what, ": columns differ from the model"});
			`CHECK(n_writes == COLS, {what, ": wrong number of writes"});
			`CHECK(bad_order == 0, {what, ": columns written out of order"});
		end
	endtask

	integer t0, w;
	initial begin
		// 1. Sine, N = 1
		kind = K_SINE; period = 30; amp = 1500;
		make_stream(20000);
		repeat (3) @(posedge clk);
		rst_n = 1'b1;
		run = 1'b1;
		check_sweep(1, "sine N=1");
		// Trigger point: the first column's sample is at or above LEVEL,
		// the one before it below.
		`CHECK(exp_start > 0 && stream[exp_start] >= LEVEL && stream[exp_start-1] < LEVEL,
		       "model: trigger not on a rising crossing");
		`CHECK(got_min[0] >= LEVEL && got_max[0] == got_min[0],
		       "sine N=1: column 0 is not the trigger sample");
		check_sweep(1, "sine N=1, 2nd sweep");

		// 2. Sine, N = 4 and N = 32 (shift is taken in WAIT, which the
		// DUT passes through right after sweep_done)
		shift = 3'd2;
		check_sweep(1, "sine N=1, before N=4");	// this sweep had shift 0
		check_sweep(4, "sine N=4");
		shift = 3'd5;
		check_sweep(4, "sine N=4, before N=32");
		check_sweep(32, "sine N=32");

		// 3. DC: auto after (COLS-1)*N samples, N = 4
		shift = 3'd2;
		check_sweep(32, "sine N=32, before DC");
		rst_n = 1'b0; run = 1'b0;
		repeat (3) @(posedge clk);
		kind = K_DC; dc = 1000;
		make_stream(20000);
		pos = 0;
		rst_n = 1'b1; run = 1'b1;
		check_sweep(4, "DC N=4 (auto)");
		`CHECK(exp_start == (COLS - 1) * 4, "model: DC auto start");
		`CHECK(got_min[0] == 1000 && got_max[COLS-1] == 1000, "DC: level wrong");

		// 4. Noise around LEVEL: never below LEVEL - HYST, so only auto
		rst_n = 1'b0; run = 1'b0;
		repeat (3) @(posedge clk);
		kind = K_NOISE;
		make_stream(20000);
		pos = 0;
		rst_n = 1'b1; run = 1'b1;
		check_sweep(4, "noise N=4");
		`CHECK(exp_start == (COLS - 1) * 4, "noise: started before the auto timeout (hysteresis)");

		// 5. ready low after a sweep: nothing happens until it returns
		rst_n = 1'b0; run = 1'b0;
		repeat (3) @(posedge clk);
		kind = K_SINE; shift = 3'd0;
		make_stream(20000);
		pos = 0;
		rst_n = 1'b1; run = 1'b1;
		hold = 1'b1;
		check_sweep(1, "sine before hold");
		hold = 1'b0;
		n_writes = 0; done_seen = 0;
		t0 = pos;
		repeat (GAP * 200) @(posedge clk);
		`CHECK(n_writes == 0 && done_seen == 0, "wrote while ready was low");
		`CHECK(pos > t0 + 150, "hold: the stream did not run on (test)");
		@(negedge clk); ready = 1'b1;
		check_sweep(1, "sine after hold");

		// 6. shift changed during a sweep: that sweep keeps N = 1
		n_writes = 0; done_seen = 0;
		first = pos;
		model_sweep(first, 1);
		wait (n_writes == 5);
		shift = 3'd3;
		wait (done_seen == 1);
		@(posedge clk);
		errs = 0;
		for (c = 0; c < COLS; c = c + 1)
			if (got_min[c] != exp_min[c] || got_max[c] != exp_max[c])
				errs = errs + 1;
		`CHECK(errs == 0 && n_writes == COLS, "shift changed mid-sweep altered the sweep");
		check_sweep(8, "sine N=8 after the change");

		// 7. Reset in the middle of a sweep: no writes while in reset,
		// then a clean sweep.
		n_writes = 0;
		wait (n_writes == 10);
		@(negedge clk); rst_n = 1'b0;
		w = n_writes;
		repeat (20) @(posedge clk);
		`CHECK(n_writes == w || n_writes == w + 1, "writes while in reset");
		run = 1'b0;
		@(negedge clk); rst_n = 1'b1;
		repeat (2) @(posedge clk);
		run = 1'b1;
		check_sweep(8, "sine after reset");

		$display("scope_capture: sweeps of %0d columns, N = 1, 4, 8, 32; DC, noise, hold, reset", COLS);
		sim_finish;
	end

	initial begin
		#50_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
