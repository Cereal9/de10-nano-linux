// SPDX-License-Identifier: GPL-2.0-only
// fft_regs: the FFT's registers on the lightweight bridge (milestone E3).
// Linux turns the FFT on and off, chooses the window, the PATTERN test
// input and the FIR filter, and reads what the FFT reports. No spectra
// yet: they go to memory by DMA in E4.
//
// Register map (byte offsets; 32-bit registers, 32-bit accesses), at
// 0xFF200140 in hw/adc:
//
//   0x00 ID       RO  0x4646_0100: "FF", version 1.0
//   0x04 CTRL     RW  [0] EN       1: the FFT runs (0: held in reset,
//                                  counters cleared)
//                     [1] WINDOW   1: Hann, 0: rectangular
//                     [2] PATTERN  1: a 12-bit counter replaces the ADC
//                                  sample (steps on each sample), so
//                                  frames are known: fftref computes them
//                     [3] FIR      1: the 31-tap low-pass in front of the FFT
//                     reset: 0x3 (on, Hann, ADC, no FIR)
//   0x08 FRAMES   RO  frames computed since EN
//   0x0C CYCLES   RO  [15:0] clocks of 50 MHz the last frame took
//   0x10 CHECK    RO  the last frame's sum of re + im over its 512 bins,
//                     mod 2^32 (sw/fftref computes the same)
//   0x14 DROPPED  RO  frames dropped, the engine busy when they filled
//   0x18..0x3C        reserved, read 0
//
// Hardware: the CTRL flip-flops and a read multiplexer. The counters live
// in fft_stream (top level); this block only shows them.
`timescale 1ns / 1ps
`default_nettype none

module fft_regs (
	input  wire        clk,
	input  wire        rst_n,		// synchronous, active low

	// Avalon-MM slave: 16 words, read latency 1
	input  wire [3:0]  address,
	input  wire        read,
	input  wire        write,
	/* verilator lint_off UNUSEDSIGNAL */	// only CTRL's 4 bits are writable
	input  wire [31:0] writedata,
	/* verilator lint_on UNUSEDSIGNAL */
	output reg  [31:0] readdata,

	// To and from fft_stream
	output wire        en,
	output wire        window,
	output wire        pattern,
	output wire        fir,
	input  wire [31:0] frames,
	input  wire [15:0] cycles,
	input  wire [31:0] check,
	input  wire [31:0] dropped
);
	localparam [31:0] ID = 32'h4646_0100;

	localparam [3:0] A_ID      = 4'h0,	// 0x00
			 A_CTRL    = 4'h1,	// 0x04
			 A_FRAMES  = 4'h2,	// 0x08
			 A_CYCLES  = 4'h3,	// 0x0C
			 A_CHECK   = 4'h4,	// 0x10
			 A_DROPPED = 4'h5;	// 0x14

	reg [3:0] ctrl;

	assign en      = ctrl[0];
	assign window  = ctrl[1];
	assign pattern = ctrl[2];
	assign fir     = ctrl[3];

	always @(posedge clk) begin
		if (!rst_n) begin
			ctrl <= 4'b0011;
			readdata <= 32'd0;
		end else begin
			if (write && address == A_CTRL)
				ctrl <= writedata[3:0];
			readdata <= 32'd0;
			if (read) begin
				case (address)
				A_ID:      readdata <= ID;
				A_CTRL:    readdata <= {28'd0, ctrl};
				A_FRAMES:  readdata <= frames;
				A_CYCLES:  readdata <= {16'd0, cycles};
				A_CHECK:   readdata <= check;
				A_DROPPED: readdata <= dropped;
				default:   readdata <= 32'd0;
				endcase
			end
		end
	end
endmodule

`default_nettype wire
