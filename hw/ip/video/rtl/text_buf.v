// SPDX-License-Identifier: GPL-2.0-only
// text_buf: the text layer's character cells, between text_regs (written
// on the 50 MHz bus clock) and text_render (read on the pixel clock),
// milestone F5.
//
// One cell a character position, in raster order: cell = row * COLS +
// column, with 8 x 16 glyphs. 640 x 480 has 80 x 30 = 2400 cells (AW 12);
// 1280 x 720, what hw/adc shows since F6, has 160 x 45 = 7200 (AW 13). A cell
// is 10 bits:
//
//   [9:7] colour  index into text_render's palette (0 = white)
//   [6:0] char    glyph code, 0x00..0x7F (font_rom); 0x20 (space) and
//                 0x00 draw nothing
//
// Why a colour per cell: a cell of 7 + 3 bits costs no more block RAM
// than a plain byte. Quartus builds the memory from M10K blocks in their
// 2048 x 5 shape: two blocks across for 10 bits, so four blocks for 4096
// cells, eight for 8192.
//
// No swap or handshake, unlike scope_frame_buf: a character changes
// whenever Linux writes it, and the worst a write in mid-frame can do is
// show the old character above the new one for one frame (16 ms).
//
// Hardware: a simple dual-port, dual-clock block RAM, 2^AW words of DW
// bits: one write port (wclk), one registered read port (rclk). rdata is
// the word at raddr one rclk later. Every cell starts as a white space,
// so the layer is empty until software writes it.
`timescale 1ns / 1ps
`default_nettype none

module text_buf #(
	parameter integer AW = 12,		// cell address width (2400 < 4096)
	parameter integer DW = 10		// {colour[2:0], char[6:0]}
) (
	// Write side: text_regs
	input  wire          wclk,
	input  wire          we,
	input  wire [AW-1:0] waddr,
	input  wire [DW-1:0] wdata,

	// Read side: text_render
	input  wire          rclk,
	input  wire [AW-1:0] raddr,
	output reg  [DW-1:0] rdata
);
	localparam [DW-1:0] BLANK = 'h20;	// white space

	reg [DW-1:0] mem [0:(1 << AW) - 1];

	integer i;
	initial begin
		for (i = 0; i < (1 << AW); i = i + 1)
			mem[i] = BLANK;
	end

	always @(posedge wclk) begin
		if (we)
			mem[waddr] <= wdata;
	end

	always @(posedge rclk)
		rdata <= mem[raddr];
endmodule

`default_nettype wire
