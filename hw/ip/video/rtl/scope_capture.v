// SPDX-License-Identifier: GPL-2.0-only
// scope_capture: turns the ADC's sample stream into one screen's worth of
// waveform columns (milestone F3).
//
// A sweep is COLS columns. Each column stands for N = 2^shift samples and
// is stored as the largest and smallest of them, {max, min}, so a column
// that covers a fast wiggle draws as a vertical bar, not one random point
// (the same min/max idea as scope-stream's web plot).
//
// Trigger: the sweep starts on the first sample that rises through LEVEL
// after the signal has been at least HYST counts below it. The hysteresis
// stops ADC noise around the level from firing on a slowly falling signal.
// If no trigger comes within one sweep's worth of samples (COLS * N), the
// sweep starts anyway ("auto"), so a DC level such as the pot still draws.
//
//   state     WAIT ──ready──> ARM ──trigger or auto──> FILL ──COLS columns──> WAIT
//   sweep_done                                                     1 clock ^
//
// The trigger sample is the first sample of column 0. Samples that arrive
// in WAIT (while the display has not taken the last sweep yet) and in ARM
// before the trigger are dropped: a scope's dead time.
//
// Hardware: a three-state machine, a column counter, a sample counter
// within the column, two 12-bit registers for the running min and max, a
// trigger-timeout counter and a flag that remembers "was below
// LEVEL - HYST". One column is written per N samples, so the write port is
// far slower than the clock.
//
// shift is taken at the start of each sweep (in WAIT), so a switch moving
// mid-sweep never mixes two timebases in one picture.
`timescale 1ns / 1ps
`default_nettype none

module scope_capture #(
	parameter integer COLS  = 640,		// columns a sweep
	parameter integer W     = 12,		// sample width
	parameter integer CW    = 10,		// column address width
	parameter integer LEVEL = 2048,		// trigger level, counts
	parameter integer HYST  = 64		// trigger hysteresis, counts
) (
	input  wire          clk,
	input  wire          rst_n,		// synchronous reset, active low
	input  wire [W-1:0]  sample,		// from ltc2308_ctrl
	input  wire          valid,		// 1 clock per new sample
	input  wire [2:0]    shift,		// N = 2^shift samples a column
	input  wire          ready,		// 1: the back buffer may be written
	output reg           wr_en,		// write one column
	output reg  [CW-1:0] wr_col,
	output reg  [2*W-1:0] wr_data,		// {max, min}
	output reg           sweep_done	// 1 clock: the sweep is complete
);
	localparam [1:0] WAIT = 2'd0, ARM = 2'd1, FILL = 2'd2;
	localparam integer LAST_I = COLS - 1;
	localparam [CW-1:0] LAST_COL = LAST_I[CW-1:0];
	localparam [W-1:0] LVL  = LEVEL[W-1:0];
	localparam [W-1:0] LOW  = LEVEL[W-1:0] - HYST[W-1:0];
	// Auto timeout: up to COLS * 128 samples.
	localparam integer TW = CW + 8;

	reg [1:0]    state;
	reg [2:0]    n_shift;			// shift for this sweep
	reg [7:0]    n_cnt;			// samples so far in this column
	reg [W-1:0]  mn, mx;			// running min and max
	reg          was_low;			// seen sample < LEVEL - HYST
	reg [TW-1:0] auto_cnt;			// samples waited in ARM
	reg [CW-1:0] col;			// column being built

	wire [TW-1:0] auto_limit = {{(TW-CW){1'b0}}, LAST_COL} << n_shift;
	wire [7:0]    n_last = (8'd1 << n_shift) - 8'd1;
	wire          trigger = was_low && (sample >= LVL);
	wire          timeout = (auto_cnt == auto_limit);

	// Take one sample into the current column: the min and max including
	// it, and whether it is the column's last sample.
	wire [W-1:0] mn_new = (n_cnt == 8'd0 || sample < mn) ? sample : mn;
	wire [W-1:0] mx_new = (n_cnt == 8'd0 || sample > mx) ? sample : mx;
	wire         col_end = (n_cnt == n_last);

	always @(posedge clk) begin
		wr_en      <= 1'b0;
		sweep_done <= 1'b0;
		if (!rst_n) begin
			state    <= WAIT;
			n_shift  <= 3'd0;
			n_cnt    <= 8'd0;
			mn       <= {W{1'b0}};
			mx       <= {W{1'b0}};
			was_low  <= 1'b0;
			auto_cnt <= {TW{1'b0}};
			col      <= {CW{1'b0}};
			wr_col   <= {CW{1'b0}};
			wr_data  <= {2*W{1'b0}};
		end else begin
			case (state)
			// Not on the clock of sweep_done: scope_frame_buf's ready
			// only drops one clock after it, so it still reads 1 here.
			WAIT: if (ready && !sweep_done) begin
				state    <= ARM;
				n_shift  <= shift;
				was_low  <= 1'b0;
				auto_cnt <= {TW{1'b0}};
				n_cnt    <= 8'd0;
				col      <= {CW{1'b0}};
			end
			ARM: if (valid) begin
				if (sample < LOW)
					was_low <= 1'b1;
				auto_cnt <= auto_cnt + 1'b1;
				if (trigger || timeout)
					state <= FILL;
			end
			default: ;			// FILL: below
			endcase

			// A sample goes into the column in FILL, and the trigger
			// sample (the one that leaves ARM) is the column's first.
			if (valid && (state == FILL ||
				      (state == ARM && (trigger || timeout)))) begin
				mn <= mn_new;
				mx <= mx_new;
				if (col_end) begin
					// Column complete: write it. After the last
					// one the sweep is done; sweep_done comes on
					// the same clock as that write.
					wr_en   <= 1'b1;
					wr_col  <= col;
					wr_data <= {mx_new, mn_new};
					n_cnt   <= 8'd0;
					col     <= col + 1'b1;
					if (col == LAST_COL) begin
						state      <= WAIT;
						sweep_done <= 1'b1;
					end
				end else begin
					n_cnt <= n_cnt + 1'b1;
				end
			end
		end
	end
endmodule

`default_nettype wire
