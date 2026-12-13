// SPDX-License-Identifier: GPL-2.0-only
// ltc2308_fsm: the sequencer of the LTC2308 controller.
//
// It moves no data itself. It decides WHEN things happen and drives the
// control inputs of the other blocks in ltc2308_ctrl:
//
//   tick (from tick_gen) ──> start a frame
//   adc_convst ─────────────> ADC pin: start a conversion
//   sck_run ────────────────> sck_gen: make 12 SCK pulses
//   sck_fall <─────────────── sck_gen: counts the pulses
//   word_load, cfg_word ────> piso_reg: the 6-bit channel word for SDI
//   publish, ch_conv ───────> hold_reg: store the result + its channel
//
// One frame, in clk cycles at 50 MHz (20 ns):
//
//   state   IDLE |CONVST|  CONV (82 cycles, 1.64 us)  | SHIFT (48)  |DONE| IDLE
//   convst  ____/‾‾‾‾‾‾\___________________________________________________
//   sck_run ____________________________________/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾\__________
//   sck     ______________________________________/‾\_/‾\ ... /‾\__________
//   publish __________________________________________________________/‾\__
//
// LTC2308 datasheet (rev B) rules this follows:
//   - CONVST high >= 20 ns (tWHCONV): held 2 cycles = 40 ns.
//   - Conversion <= 1.6 us (tCONV max): wait 82 cycles before any SCK.
//   - The SDI word sets up the NEXT conversion and SDO returns the one just
//     finished (pipelining). So the channel of the data read in this frame
//     is the channel sent in the PREVIOUS frame: ch_sent -> ch_conv.
//   - The first conversion after reset or enable ran with no word sent, so
//     its data is meaningless: `primed` stops it being published.
//
// State is held in a 3-bit register; the case statement below is the
// next-state logic (comparators and muxes). Quartus recognises this as a
// state machine and shows it in Tools > Netlist Viewers > State Machine Viewer.
`timescale 1ns / 1ps
`default_nettype none

module ltc2308_fsm #(
	parameter integer CLK_HZ = 50_000_000
) (
	input  wire       clk,
	input  wire       rst_n,		// synchronous reset, active low

	input  wire       enable,		// 0: finish the frame, then stop
	input  wire [2:0] channel,		// channel requested by the user
	input  wire       tick,			// start a frame (tick_gen)
	input  wire       sck_fall,		// SCK falls at the next edge (sck_gen)

	output reg        adc_convst,		// ADC pin
	output reg        sck_run,		// to sck_gen
	output reg        word_load,		// to piso_reg: load cfg_word
	output reg  [5:0] cfg_word,		// SDI word for `channel`
	output reg        publish,		// to hold_reg: result is ready
	output reg  [2:0] ch_conv		// channel of the result being read
);
	// ---- Timing, in clk cycles -----------------------------------------
	localparam integer NS_PER_CLK    = 1_000_000_000 / CLK_HZ;
	localparam integer CONVST_CYCLES = 2;	// 40 ns >= tWHCONV 20 ns
	// tCONV max 1.6 us rounded up to whole cycles, +2 margin: 82 at 50 MHz.
	localparam integer CONV_CYCLES   = (1600 + NS_PER_CLK - 1) / NS_PER_CLK + 2;
	localparam integer BITS          = 12;	// SCK pulses per frame

	// ---- States --------------------------------------------------------
	localparam [2:0] S_IDLE   = 3'd0,	// wait for tick
			 S_CONVST = 3'd1,	// CONVST high
			 S_CONV   = 3'd2,	// chip converting: wait tCONV
			 S_SHIFT  = 3'd3,	// 12 SCK pulses: SDO in, SDI out
			 S_DONE   = 3'd4;	// hand the result to hold_reg

	reg [2:0] state;
	reg [7:0] cnt;			// cycles since CONVST rose (to 82)
	reg [3:0] bit_cnt;		// SCK pulses finished (0..11)
	reg [2:0] ch_sent;		// channel word sent in this frame
	reg       sent_ok;		// a word was sent in the last frame
	reg       primed;		// the conversion being read has a known channel

	// LTC2308 Table 1, single-ended, unipolar, sleep off:
	//   {S/D, O/S, S1, S0, UNI, SLP} with channel = {S1, S0, O/S}.
	// Pure wiring: no gates, just bits in a different order.
	function [5:0] sdi_word_for(input [2:0] ch);
		sdi_word_for = {1'b1, ch[0], ch[2], ch[1], 1'b1, 1'b0};
	endfunction

	always @(posedge clk) begin
		if (!rst_n) begin
			state      <= S_IDLE;
			adc_convst <= 1'b0;
			sck_run    <= 1'b0;
			word_load  <= 1'b0;
			cfg_word   <= 6'd0;
			publish    <= 1'b0;
			ch_conv    <= 3'd0;
			cnt        <= 8'd0;
			bit_cnt    <= 4'd0;
			ch_sent    <= 3'd0;
			sent_ok    <= 1'b0;
			primed     <= 1'b0;
		end else begin
			// One-cycle strobes: low unless a state below raises them.
			word_load <= 1'b0;
			publish   <= 1'b0;

			// After a pause the chip's next channel is unknown again.
			if (!enable)
				sent_ok <= 1'b0;

			case (state)
			S_IDLE:
				if (tick) begin
					adc_convst <= 1'b1;
					cnt        <= 8'd1;
					// This conversion uses the word sent last frame.
					ch_conv    <= ch_sent;
					primed     <= sent_ok;
					state      <= S_CONVST;
				end

			S_CONVST: begin
				cnt <= cnt + 8'd1;
				if (cnt == CONVST_CYCLES[7:0]) begin
					adc_convst <= 1'b0;
					state      <= S_CONV;
				end
			end

			S_CONV: begin
				cnt <= cnt + 8'd1;
				if (cnt == CONV_CYCLES[7:0]) begin
					// Conversion is done. Latch the channel word here, so a
					// change on `channel` mid-frame can't split the word
					// and ch_sent; piso_reg loads it on the next edge,
					// 20 ns before the first SCK rise (tSUDI is 0 ns).
					cfg_word  <= sdi_word_for(channel);
					ch_sent   <= channel;
					word_load <= 1'b1;
					sck_run   <= 1'b1;
					bit_cnt   <= 4'd0;
					state     <= S_SHIFT;
				end
			end

			S_SHIFT:
				if (sck_fall) begin
					bit_cnt <= bit_cnt + 4'd1;
					if (bit_cnt == BITS[3:0] - 4'd1) begin
						// 12th SCK falls on this edge: stop the clock.
						sck_run <= 1'b0;
						state   <= S_DONE;
					end
				end

			S_DONE: begin
				publish <= primed;
				sent_ok <= enable;
				state   <= S_IDLE;
			end

			default: state <= S_IDLE;	// unused codes 5-7: recover
			endcase
		end
	end
endmodule

`default_nettype wire
