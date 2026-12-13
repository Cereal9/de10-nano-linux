// SPDX-License-Identifier: GPL-2.0-only
// sck_gen: serial clock (SCK) for an SPI-style bus, made as a DATA signal.
//
// SCK is the output of an ordinary flip-flop that this block sets and
// clears; it is not a clock inside the FPGA. Everything stays on the one
// system clock, which is the standard way to drive a slow serial bus: no
// gated or divided clocks, so no clock-domain crossings and Quartus can
// check all the timing.
//
// SCK period = 2 * HALF clk cycles (HALF = 2 at 50 MHz -> 12.5 MHz SCK).
//
//   clk    _/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_/‾\_
//   run    _/‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
//   phase    | 0 | 1 | 2 | 3 | 0 | 1 | 2 | 3 |
//   rise     ____/‾‾‾\___________/‾‾‾\________   "SCK rises at the next edge"
//   sck      ________/‾‾‾‾‾‾‾\_______/‾‾‾‾‾‾‾\_
//   fall     ____________/‾‾‾\___________/‾‾‾\   "SCK falls at the next edge"
//
// rise and fall are clock ENABLES for other registers: a register gated by
// `rise` updates on the same clk edge that SCK goes high, and one gated by
// `fall` on the edge that SCK goes low. That is how the shift registers
// stay in step with SCK without using SCK as a clock.
//
// run low: SCK is held low (SPI mode 0 idle level) and the phase restarts.
`timescale 1ns / 1ps
`default_nettype none

module sck_gen #(
	parameter integer HALF = 2		// clk cycles per SCK half period, >= 1
) (
	input  wire clk,
	input  wire rst_n,			// synchronous reset, active low
	input  wire run,			// 1: toggle SCK
	output reg  sck,			// to the pin
	output wire rise,			// enable: SCK goes high at the next edge
	output wire fall			// enable: SCK goes low at the next edge
);
	localparam integer PW = (2 * HALF > 1) ? $clog2(2 * HALF) : 1;
	localparam integer  RISE_I  = HALF - 1;		// end of the low half
	localparam integer  FALL_I  = 2 * HALF - 1;	// end of the high half
	localparam [PW-1:0] RISE_AT = RISE_I[PW-1:0];
	localparam [PW-1:0] FALL_AT = FALL_I[PW-1:0];

	reg [PW-1:0] phase;			// position inside one SCK period

	// Decoded from the phase counter: two comparators, no extra flip-flops.
	assign rise = run && (phase == RISE_AT);
	assign fall = run && (phase == FALL_AT);

	always @(posedge clk) begin
		if (!rst_n || !run) begin
			phase <= {PW{1'b0}};
			sck   <= 1'b0;
		end else begin
			phase <= (phase == FALL_AT) ? {PW{1'b0}} : phase + 1'b1;
			if (rise)
				sck <= 1'b1;
			else if (fall)
				sck <= 1'b0;
		end
	end
endmodule

`default_nettype wire
