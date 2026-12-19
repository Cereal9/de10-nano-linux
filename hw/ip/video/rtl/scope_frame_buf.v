// SPDX-License-Identifier: GPL-2.0-only
// scope_frame_buf: two banks of waveform columns between scope_capture
// (written on the 50 MHz clock) and scope_render (read on the pixel clock),
// milestone F3.
//
// The display always reads the front bank while the capture fills the back
// one. When a sweep is complete the banks swap, but only when the display
// says so (swap, in vertical blanking), so one picture never shows half
// of one sweep and half of the next (tearing).
//
//   write side (wclk)                         read side (rclk)
//   ---------------------------------         -------------------------------
//   done: req <= ~req  ──2 flip-flops──>      req_s
//   ready = (req == ack_s)                    on swap, if req_s != ack:
//   ack_s changes: wbank <= ~wbank            rbank <= ~rbank, ack <= req_s
//                     ack_s <──2 flip-flops── ack
//
// req and ack are toggles: each change is one event, and a single bit
// crosses the clock domains safely through two flip-flops (it can't be
// half-old, half-new as a bus could). After done, ready stays 0 until the
// display has swapped and the acknowledge has come back, so the capture
// never writes the bank on screen. Start: write bank 0, show bank 1.
//
// Hardware: block RAM of 2 x 2^CW words of 2*W bits with one write port
// (wclk) and one registered read port (rclk), a simple dual-port,
// dual-clock memory; plus four flip-flops of synchroniser and the two bank
// bits. rdata is the word at raddr one rclk later.
`timescale 1ns / 1ps
`default_nettype none

module scope_frame_buf #(
	parameter integer CW = 10,		// column address width
	parameter integer DW = 24		// word width, {max, min}
) (
	// Write side: scope_capture
	input  wire          wclk,
	input  wire          wrst_n,
	input  wire          we,
	input  wire [CW-1:0] waddr,
	input  wire [DW-1:0] wdata,
	input  wire          done,		// 1 clock: the back bank is full
	output wire          ready,		// 1: the back bank may be written

	// Read side: scope_render
	input  wire          rclk,
	input  wire          rrst_n,
	input  wire [CW-1:0] raddr,
	output reg  [DW-1:0] rdata,
	input  wire          swap		// 1 clock in vertical blanking
);
	reg [DW-1:0] mem [0:(2 << CW) - 1];

	integer i;
	initial begin				// a flat line at 0 V until the first sweep
		for (i = 0; i < (2 << CW); i = i + 1)
			mem[i] = {DW{1'b0}};
	end

	// --- Write side ------------------------------------------------------------
	reg       req;				// toggles on each done
	reg       wbank;
	reg [1:0] ack_sync;			// ack, two flip-flops into wclk
	reg       ack_prev;

	always @(posedge wclk) begin
		if (we)
			mem[{wbank, waddr}] <= wdata;
	end

	always @(posedge wclk) begin
		if (!wrst_n) begin
			req      <= 1'b0;
			wbank    <= 1'b0;
			ack_sync <= 2'b00;
			ack_prev <= 1'b0;
		end else begin
			ack_sync <= {ack_sync[0], ack};
			ack_prev <= ack_sync[1];
			if (done)
				req <= ~req;
			if (ack_sync[1] != ack_prev)	// the display took our bank
				wbank <= ~wbank;
		end
	end

	// ack_prev, not ack_sync[1]: wbank flips on the clock after ack_sync[1]
	// changes, and ready must not be 1 before it has.
	assign ready = (req == ack_prev);

	// --- Read side -------------------------------------------------------------
	reg       ack;
	reg       rbank;
	reg [1:0] req_sync;			// req, two flip-flops into rclk

	always @(posedge rclk) begin
		if (!rrst_n) begin
			ack      <= 1'b0;
			rbank    <= 1'b1;
			req_sync <= 2'b00;
		end else begin
			req_sync <= {req_sync[0], req};
			if (swap && req_sync[1] != ack) begin
				rbank <= ~rbank;
				ack   <= req_sync[1];
			end
		end
	end

	always @(posedge rclk)
		rdata <= mem[{rbank, raddr}];
endmodule

`default_nettype wire
