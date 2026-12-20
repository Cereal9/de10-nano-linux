// SPDX-License-Identifier: GPL-2.0-only
// dma_writer: takes sample words out of the FIFO and writes them into a ring
// buffer in the HPS's DDR by itself, through the FPGA-to-HPS bridge
// (milestone C step C3). The CPU then reads memory instead of the bus, and
// gets one interrupt per block instead of one per FIFO threshold.
//
//   sync_fifo ──q──> dma_writer ──Avalon-MM write master──> FPGA-to-HPS bridge ──> DDR
//      ^ rd             │  ^ waitrequest, writeresponsevalid, response
//      └────────────────┘  │
//                          └── block_done (one clock per BLOCK bytes landed) ──> irq
//
// The ring, all offsets in bytes from BASE (set by the driver):
//
//   BASE                                               BASE + SIZE
//   │ read by Linux │ landed, unread  │ in flight │  free  │
//                   ^ rptr            ^ wptr      ^ iptr
//
//   iptr  next offset to write to (issued on the bus)
//   wptr  everything below it has its write response: the data is in
//         memory. Linux reads [rptr, wptr). This is DMA_WPTR
//   rptr  how far Linux has read (DMA_RPTR, an input from the driver)
//
// Three rules keep memory safe:
//   1. Addresses are BASE + iptr, and iptr wraps to 0 at SIZE, so no write
//      can leave the ring, whatever the bus or software does.
//   2. A word is only written if the slot after it is not rptr: the ring is
//      full one word early, so full and empty can't look the same, and
//      unread data is never overwritten. If the ring is full this block
//      stops popping; the FIFO fills and adc_stream drops samples and sets
//      OVF, so the loss shows as a SEQ jump, never as silent corruption.
//   3. wptr and block_done move only on a write response. On this SoC a
//      response means a later CPU read of that address sees the data (TRM
//      12.6.1, see docs/milestone-c.md), so the interrupt can't beat the
//      data to the CPU.
//
// Per word, two clocks (pop, then the write; more if waitrequest holds it):
//
//   clk          _/‾\_/‾\_/‾\_/‾\_/‾\_
//   state        IDLE X WR  X IDLE X WR ...
//   fifo_rd      _/‾‾‾\_______/‾‾‾\___     pop the next word
//   av_write     _____/‾‾‾\_______/‾‾‾     fifo_q is the word, address BASE+iptr
//   waitrequest  ___________               low: accepted, iptr += 4
//   resp_valid   ______..._/‾‾‾\______     later, in order: wptr += 4
//
// Up to MAX_OUT writes can wait for their responses at once (the bridge
// accepts 16), so the bus latency doesn't limit the rate. One word per two
// clocks is 25 M words/s, far above the ADC's 373 k.
//
// BASE must be 4-byte aligned, SIZE a multiple of BLOCK, BLOCK a multiple of
// 4. The driver sets them while `en` is 0, then pulses `start` and sets `en`.
`timescale 1ns / 1ps
`default_nettype none

module dma_writer #(
	parameter integer MAX_OUT = 8		// writes waiting for a response, at most
) (
	input  wire        clk,
	input  wire        rst_n,		// synchronous reset, active low

	// Configuration (registers in adc_stream)
	input  wire        en,			// 1: move words; 0: finish what's started, then idle
	input  wire        start,		// one clock: offsets and counters back to 0
	input  wire [31:0] base,		// physical address of the ring
	input  wire [31:0] size,		// ring size in bytes
	input  wire [31:0] block,		// bytes per block_done
	input  wire [31:0] rptr,		// offset Linux has read up to

	// Status
	output reg  [31:0] wptr,		// offset below which every word has landed
	output reg         block_done,		// one clock each time BLOCK more bytes landed
	output reg         err,			// a write got an error response (sticky until start)
	output wire        idle,		// nothing in flight: safe to free the ring

	// FIFO (sync_fifo, registered output: q is valid the clock after rd)
	input  wire        fifo_empty,
	input  wire [31:0] fifo_q,
	output wire        fifo_rd,

	// Avalon-MM write master, to the FPGA-to-HPS bridge
	output wire [31:0] av_address,		// byte address
	output wire        av_write,
	output wire [31:0] av_writedata,
	output wire [3:0]  av_byteenable,
	input  wire        av_waitrequest,
	input  wire        av_writeresponsevalid,
	input  wire [1:0]  av_response		// 00 OKAY; anything else is an error
);
	localparam S_IDLE = 1'b0, S_WR = 1'b1;

	reg        state;
	reg [31:0] iptr;			// offset of the next write
	reg [31:0] blk_cnt;			// bytes landed in the current block
	reg [4:0]  out_cnt;			// writes issued, response not back yet

	// Next offset after `p`, wrapping at `sz` (an adder, a comparator and a
	// mux). `sz` is an argument, not read from the module: a continuous
	// assign that calls a function is only re-evaluated when its arguments
	// change, so in simulation a SIZE written after reset would never reach
	// iptr_next (synthesis would be right, simulation wrong).
	function [31:0] next_off(input [31:0] p, input [31:0] sz);
		next_off = (p + 32'd4 >= sz) ? 32'd0 : p + 32'd4;
	endfunction

	wire [31:0] iptr_next = next_off(iptr, size);
	wire        room      = (iptr_next != rptr) && (size != 32'd0) && (block != 32'd0);
	wire        can_issue = (out_cnt < MAX_OUT[4:0]);

	// Pop when a word can be written now: it is there, the ring has room,
	// and the bus isn't already holding MAX_OUT writes.
	assign fifo_rd = (state == S_IDLE) && en && !start && !fifo_empty && room && can_issue;

	wire accepted = (state == S_WR) && !av_waitrequest;

	assign av_write      = (state == S_WR);
	assign av_address    = base + iptr;
	assign av_writedata  = fifo_q;		// holds: no pop until this write is accepted
	assign av_byteenable = 4'hF;

	assign idle = (state == S_IDLE) && (out_cnt == 5'd0);

	always @(posedge clk) begin
		if (!rst_n) begin
			state      <= S_IDLE;
			iptr       <= 32'd0;
			wptr       <= 32'd0;
			blk_cnt    <= 32'd0;
			out_cnt    <= 5'd0;
			block_done <= 1'b0;
			err        <= 1'b0;
		end else begin
			block_done <= 1'b0;

			// Issue side: IDLE -> (pop) -> WR -> (accepted) -> IDLE.
			case (state)
			S_IDLE: if (fifo_rd) state <= S_WR;
			S_WR:   if (accepted) begin
					state <= S_IDLE;
					iptr  <= iptr_next;
				end
			endcase

			// Writes in flight: +1 when one is accepted, -1 when a
			// response comes back; both on one edge cancel out.
			if (accepted && !av_writeresponsevalid)
				out_cnt <= out_cnt + 1'b1;
			else if (av_writeresponsevalid && !accepted)
				out_cnt <= out_cnt - 1'b1;

			// Completion side: responses come back in order, one per
			// write, so each one means the next 4 bytes have landed.
			if (av_writeresponsevalid) begin
				wptr <= next_off(wptr, size);
				if (av_response != 2'b00)
					err <= 1'b1;
				if (blk_cnt + 32'd4 >= block) begin
					blk_cnt    <= 32'd0;
					block_done <= 1'b1;
				end else begin
					blk_cnt <= blk_cnt + 32'd4;
				end
			end

			// A fresh start (the driver only does this while idle).
			if (start) begin
				iptr    <= 32'd0;
				wptr    <= 32'd0;
				blk_cnt <= 32'd0;
				err     <= 1'b0;
			end
		end
	end
endmodule

`default_nettype wire
