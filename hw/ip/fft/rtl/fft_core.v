// SPDX-License-Identifier: GPL-2.0-only
// fft_core: a 1024-point FFT on the ADC's sample stream (milestone E3).
// Every 1024 samples in, 512 complex bins out, the same numbers as
// sw/fftref's fixed-point model, bit for bit.
//
//            fill one bank          load pass             10 stages              output pass
//   sample ─> input banks ─bitrev─> fft_window ─> RAM 0 ─> butterfly ─> RAM 1 ─> ... ─> RAM 0 ─> bins 0..511
//            (2 x 1024 x 12)        (centre, Hann)        (ping-pong: read one RAM, write the other)
//
// Input: samples fill bank A; when it holds 1024 the engine starts on it
// and samples fill bank B. If the engine is still busy when a bank fills
// (only possible with samples faster than one every ~7 clocks), that
// frame is dropped and counted; the bank fills again.
//
// The engine, one state after another:
//
//   LOAD    1024 clocks: RAM 0 word i = window(sample bitrev(i)), im 0.
//           Bit reversal is the address wires in reverse order.
//   STAGE   10 times 512 clocks: butterfly j of stage s reads words top
//           and bottom (fft_addr_gen) from one RAM, both ports, and
//           writes a + bW, a - bW to the other RAM, both ports. Stage 0
//           reads RAM 0, stage 1 RAM 1, ...; stage 9 writes RAM 0.
//   DRAIN   after each pass, until its last write has landed (the next
//           pass reads what it wrote).
//   OUTPUT  512 clocks: RAM 0 words 0..511 out as bins, one a clock.
//
// About 6,750 clocks a frame (CYCLES, measured by the testbench); a frame
// of samples takes 137,216 clocks to arrive at the ADC's top rate.
//
// Hardware: 2 + 2 x 5 M10K blocks of RAM (input banks, two work RAMs of
// 1024 x 48 bits), the twiddle and Hann ROMs, 5 DSP multipliers (four in
// the butterfly, one in the window), counters and delay lines.
`timescale 1ns / 1ps
`default_nettype none

module fft_core (
	input  wire               clk,		// 50 MHz
	input  wire               rst_n,	// synchronous, active low
	input  wire               window_en,	// 1: Hann, 0: rectangular (taken at each frame's start)

	input  wire               in_valid,
	input  wire [11:0]        in_sample,

	output reg                out_valid,	// one bin a clock, 512 a frame
	output reg  [8:0]         out_bin,
	output reg  signed [23:0] out_re,
	output reg  signed [23:0] out_im,
	output reg                frame_done,	// one clock, after the last bin

	output wire               busy,
	output reg  [15:0]        cycles,	// clocks the last frame took, start to done
	output reg  [31:0]        frames,	// frames computed
	output reg  [31:0]        dropped	// frames dropped (engine busy when a bank filled)
);
	localparam [2:0] IDLE = 3'd0, LOAD = 3'd1, STAGE = 3'd2, DRAIN = 3'd3, OUTPUT = 3'd4;
	localparam [2:0] DRAIN_CLKS = 3'd6;	// > the deepest pipeline (RAM + butterfly, 5)

	// --- Input banks --------------------------------------------------
	reg        wbank;			// bank being filled
	reg  [9:0] wcount;
	reg        rbank;			// bank the engine reads
	reg        start;
	wire [11:0] bank_q;
	reg  [10:0] bank_raddr;

	fft_ram_sdp #(.AW(11), .DW(12)) u_banks (
		.clk   (clk),
		.we    (in_valid),
		.waddr ({wbank, wcount}),
		.wdata (in_sample),
		.raddr (bank_raddr),
		.rdata (bank_q)
	);

	// --- Engine state ---------------------------------------------------
	reg [2:0]  state;
	reg [3:0]  s;				// stage
	reg [9:0]  cnt;				// i (load), j (stage), bin (output)
	reg [2:0]  drain;
	reg        after_load;		// DRAIN goes to stage 0 (else to s + 1 or OUTPUT)
	reg        win;			// window_en for this frame
	reg [15:0] clocks;


	// --- Load pass: bank -> window -> RAM 0 -------------------------------
	function [9:0] bitrev(input [9:0] v);
		integer b;
		begin
			for (b = 0; b < 10; b = b + 1)
				bitrev[b] = v[9 - b];
		end
	endfunction

	reg        ld_v1;
	reg  [9:0] ld_n1;			// bitrev(i), beside the bank's word
	reg  [9:0] ld_i1, ld_i2, ld_i3;		// RAM address, beside the window's pipeline
	wire       win_v;
	wire signed [23:0] win_y;

	fft_window u_window (
		.clk       (clk),
		.rst_n     (rst_n),
		.enable    (win),
		.in_valid  (ld_v1),
		.n         (ld_n1),
		.sample    (bank_q),
		.out_valid (win_v),
		.y         (win_y)
	);

	// --- Stages: addresses, twiddles, butterfly -------------------------
	wire [9:0] ag_top, ag_bot;
	wire [8:0] ag_k;

	fft_addr_gen u_addr (
		.s   (s),
		.j   (cnt[8:0]),
		.top (ag_top),
		.bot (ag_bot),
		.k   (ag_k)
	);

	wire [35:0] tw;

	fft_twiddle_rom u_tw (
		.clk  (clk),
		.addr (ag_k),
		.data (tw)
	);

	wire        st_issue = (state == STAGE);
	wire        src1 = s[0];		// stage reads RAM 1 when s is odd
	reg         bf_in_v;
	reg  [19:0] wa_d [0:3];			// {top, bottom}, delayed to the butterfly's output
	reg         dst1_d [0:3];		// which RAM they go to

	wire [47:0] r0_qa, r0_qb, r1_qa, r1_qb;
	wire [47:0] src_a = src1 ? r1_qa : r0_qa;
	wire [47:0] src_b = src1 ? r1_qb : r0_qb;

	wire        bf_v;
	wire signed [23:0] x_re, x_im, y_re, y_im;

	fft_butterfly u_bf (
		.clk       (clk),
		.rst_n     (rst_n),
		.in_valid  (bf_in_v),
		.a_re      (src_a[47:24]),
		.a_im      (src_a[23:0]),
		.b_re      (src_b[47:24]),
		.b_im      (src_b[23:0]),
		.w_re      (tw[35:18]),
		.w_im      (tw[17:0]),
		.out_valid (bf_v),
		.x_re      (x_re),
		.x_im      (x_im),
		.y_re      (y_re),
		.y_im      (y_im)
	);

	// --- The two work RAMs and who drives their ports ---------------------
	wire [9:0] wtop = wa_d[3][19:10], wbot = wa_d[3][9:0];
	wire       bf_w0 = bf_v & ~dst1_d[3];	// butterfly writes RAM 0
	wire       bf_w1 = bf_v & dst1_d[3];
	wire       out_rd = (state == OUTPUT);

	// RAM 0: written by the load pass (port A) or a stage; read by a
	// stage (src 0) or the output pass (port A).
	wire        r0_we_a = win_v | bf_w0;
	wire [9:0]  r0_addr_a = win_v ? ld_i3 : bf_w0 ? wtop : out_rd ? cnt : ag_top;
	wire [47:0] r0_d_a = win_v ? {win_y, 24'sd0} : {x_re, x_im};

	fft_ram_tdp u_ram0 (
		.clk    (clk),
		.we_a   (r0_we_a),
		.addr_a (r0_addr_a),
		.d_a    (r0_d_a),
		.q_a    (r0_qa),
		.we_b   (bf_w0),
		.addr_b (bf_w0 ? wbot : ag_bot),
		.d_b    ({y_re, y_im}),
		.q_b    (r0_qb)
	);

	fft_ram_tdp u_ram1 (
		.clk    (clk),
		.we_a   (bf_w1),
		.addr_a (bf_w1 ? wtop : ag_top),
		.d_a    ({x_re, x_im}),
		.q_a    (r1_qa),
		.we_b   (bf_w1),
		.addr_b (bf_w1 ? wbot : ag_bot),
		.d_b    ({y_re, y_im}),
		.q_b    (r1_qb)
	);

	// --- Output pass --------------------------------------------------------
	reg       out_v1, out_last1;
	reg [8:0] out_bin1;

	// Busy from a full bank until the last bin is out and FRAMES counts it
	// (the output pass reads RAM one clock before the bin leaves).
	assign busy = (state != IDLE) | start | out_v1;

	integer d;

	always @(posedge clk) begin
		if (!rst_n) begin
			wbank <= 1'b0;
			wcount <= 10'd0;
			rbank <= 1'b0;
			start <= 1'b0;
			state <= IDLE;
			s <= 4'd0;
			cnt <= 10'd0;
			drain <= 3'd0;
			after_load <= 1'b0;
			win <= 1'b0;
			clocks <= 16'd0;
			cycles <= 16'd0;
			frames <= 32'd0;
			dropped <= 32'd0;
			ld_v1 <= 1'b0;
			bf_in_v <= 1'b0;
			out_v1 <= 1'b0;
			out_last1 <= 1'b0;
			out_valid <= 1'b0;
			frame_done <= 1'b0;
			for (d = 0; d < 4; d = d + 1) begin
				wa_d[d] <= 20'd0;
				dst1_d[d] <= 1'b0;
			end
		end else begin
			// Input: count samples into the bank; a full bank goes to
			// the engine if it is free, else the frame is dropped.
			start <= 1'b0;
			if (in_valid) begin
				wcount <= wcount + 10'd1;
				if (wcount == 10'd1023) begin
					if (state == IDLE && !start) begin
						start <= 1'b1;
						rbank <= wbank;
						wbank <= ~wbank;
					end else begin
						dropped <= dropped + 32'd1;
					end
				end
			end

			// Delay lines (load pass: RAM address beside the window)
			ld_v1 <= (state == LOAD);
			ld_n1 <= bitrev(cnt);
			ld_i1 <= cnt;
			ld_i2 <= ld_i1;
			ld_i3 <= ld_i2;

			// (stages: write addresses beside the butterfly)
			bf_in_v <= st_issue;
			wa_d[0] <= {ag_top, ag_bot};
			dst1_d[0] <= ~src1;
			for (d = 1; d < 4; d = d + 1) begin
				wa_d[d] <= wa_d[d - 1];
				dst1_d[d] <= dst1_d[d - 1];
			end

			// (output pass)
			out_v1 <= out_rd;
			out_last1 <= out_rd && cnt == 10'd511;
			out_bin1 <= cnt[8:0];
			out_valid <= out_v1;
			out_bin <= out_bin1;
			out_re <= r0_qa[47:24];
			out_im <= r0_qa[23:0];
			frame_done <= out_last1;
			if (out_last1) begin
				frames <= frames + 32'd1;
				cycles <= clocks + 16'd2;
			end

			if (state != IDLE)
				clocks <= clocks + 16'd1;

			case (state)
			IDLE:
				if (start) begin
					state <= LOAD;
					cnt <= 10'd0;
					win <= window_en;
					clocks <= 16'd1;
				end
			LOAD: begin
				cnt <= cnt + 10'd1;
				if (cnt == 10'd1023) begin
					state <= DRAIN;
					drain <= DRAIN_CLKS;
					after_load <= 1'b1;
				end
			end
			STAGE: begin
				cnt <= cnt + 10'd1;
				if (cnt == 10'd511) begin
					state <= DRAIN;
					drain <= DRAIN_CLKS;
					after_load <= 1'b0;
				end
			end
			DRAIN: begin
				drain <= drain - 3'd1;
				if (drain == 3'd1) begin
					cnt <= 10'd0;
					if (after_load) begin
						state <= STAGE;
						s <= 4'd0;
					end else if (s == 4'd9) begin
						state <= OUTPUT;
					end else begin
						state <= STAGE;
						s <= s + 4'd1;
					end
				end
			end
			OUTPUT: begin
				cnt <= cnt + 10'd1;
				if (cnt == 10'd511)
					state <= IDLE;
			end
			default:
				state <= IDLE;
			endcase
		end
	end

	always @(*) bank_raddr = {rbank, bitrev(cnt)};
endmodule

`default_nettype wire
