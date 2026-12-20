// SPDX-License-Identifier: GPL-2.0-only
// fft_ram_sdp: a simple dual-port RAM, one clock (milestone E3): one write
// port, one registered read port. The FFT's input banks: samples are
// written as they arrive, and read in bit-reversed order by the load pass.
`timescale 1ns / 1ps
`default_nettype none

module fft_ram_sdp #(
	parameter integer AW = 11,
	parameter integer DW = 12
) (
	input  wire          clk,
	input  wire          we,
	input  wire [AW-1:0] waddr,
	input  wire [DW-1:0] wdata,
	input  wire [AW-1:0] raddr,
	output reg  [DW-1:0] rdata
);
	reg [DW-1:0] ram [0:(1 << AW) - 1];

	always @(posedge clk) begin
		if (we)
			ram[waddr] <= wdata;
		rdata <= ram[raddr];
	end
endmodule

`default_nettype wire
