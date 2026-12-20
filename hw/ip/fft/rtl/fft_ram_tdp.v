// SPDX-License-Identifier: GPL-2.0-only
// fft_ram_tdp: a true dual-port RAM, one clock (milestone E3). The FFT's
// work memory: a stage reads two words a clock from one of these (ports A
// and B both reading) and writes two into the other (both writing).
//
// Each port either writes (we = 1: the word at addr becomes d) or reads
// (q is the word at addr one clock later). Written in Intel's template
// for a true dual-port RAM, so Quartus builds it from M10K blocks.
`timescale 1ns / 1ps
`default_nettype none

module fft_ram_tdp #(
	parameter integer AW = 10,
	parameter integer DW = 48
) (
	input  wire          clk,
	input  wire          we_a,
	input  wire [AW-1:0] addr_a,
	input  wire [DW-1:0] d_a,
	output reg  [DW-1:0] q_a,
	input  wire          we_b,
	input  wire [AW-1:0] addr_b,
	input  wire [DW-1:0] d_b,
	output reg  [DW-1:0] q_b
);
	reg [DW-1:0] ram [0:(1 << AW) - 1];

	always @(posedge clk) begin
		if (we_a) begin
			ram[addr_a] <= d_a;
			q_a <= d_a;
		end else begin
			q_a <= ram[addr_a];
		end
	end

	always @(posedge clk) begin
		if (we_b) begin
			ram[addr_b] <= d_b;
			q_b <= d_b;
		end else begin
			q_b <= ram[addr_b];
		end
	end
endmodule

`default_nettype wire
