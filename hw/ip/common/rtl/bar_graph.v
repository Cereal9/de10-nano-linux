// SPDX-License-Identifier: GPL-2.0-only
// bar_graph: shows a W-bit value as a bar of 8 LEDs (thermometer code).
//
// The range 0 .. 2^W-1 is split into 8 equal steps. LED i is on when the
// value is at least (i + 1/2) steps, so the bar rounds to the nearest LED:
//
//   12-bit value   0..255  256..767  768..1279  ...  3840..4095
//   LEDs on          0        1          2      ...       8
//   (ADC_IN0, mV)  (1 LSB = 1 mV: 0.512 V per LED)
//
// Hardware: 8 comparators against constants, then 8 flip-flops that load
// only when `load` is 1 (a new sample), so the LEDs hold between samples
// and come straight from registers.
`timescale 1ns / 1ps
`default_nettype none

module bar_graph #(
	parameter integer W = 12		// width of the value, >= 4
) (
	input  wire         clk,
	input  wire         rst_n,		// synchronous reset, active low
	input  wire         load,		// 1: show `value` from now on
	input  wire [W-1:0] value,
	output reg  [7:0]   led			// led[0] is the bottom of the bar
);
	localparam integer STEP = (1 << W) / 8;

	// One comparator per LED. The generate loop builds 8 copies of the
	// same hardware, each with its own constant threshold.
	wire [7:0] bar;
	genvar i;
	generate
		for (i = 0; i < 8; i = i + 1) begin : g_led
			localparam integer  T_I = i * STEP + STEP / 2;
			localparam [W-1:0]  T   = T_I[W-1:0];
			assign bar[i] = (value >= T);
		end
	endgenerate

	always @(posedge clk) begin
		if (!rst_n)
			led <= 8'd0;
		else if (load)
			led <= bar;
	end
endmodule

`default_nettype wire
