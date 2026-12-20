// SPDX-License-Identifier: GPL-2.0-only
// text_regs: the text layer's register block, as Linux sees it (milestone
// F5). An Avalon-MM slave behind the lightweight HPS-to-FPGA bridge, on the
// 50 MHz clock; no interrupt.
//
// Linux writes characters through it into text_buf; text_render draws
// them over the scope screen. It is an address/data pair: set ADDR to a
// cell, then write characters to DATA, and ADDR steps to the next cell
// after each one, so a string is one ADDR write and one DATA write a
// character. 2400 cells fit in a 64-byte span this way; a cell per word
// mapped directly would need 16 KB.
//
//   Linux ── LW bridge ── Avalon-MM ──>┌───────────┐── buf_we, buf_waddr, buf_wdata ──> text_buf
//                                       │ text_regs │── enable ──> text_render (pixel clock)
//                                       └───────────┘
//
// Register map (byte offsets; 32-bit registers, 32-bit accesses only):
//
//   0x00 ID     RO  0x5458_0100: "TX", version 1.0 (major.minor bytes)
//   0x04 CTRL   RW  [0] ENABLE  1: the text layer is drawn (reset: 1)
//   0x08 GEOM   RO  [7:0] columns (80), [15:8] rows (30)
//   0x0C ADDR   RW  [11:0] the next cell: row * 80 + column (reset: 0).
//                   Cells 2400..4095 exist in the RAM but are never drawn
//   0x10 DATA   WO  [6:0] char, [10:8] colour (0 white, 1 yellow, 2 cyan,
//                   3 green, 4 magenta, 5 red, 6 blue, 7 grey). Writes
//                   cell ADDR, then ADDR = ADDR + 1, or 0 after the last
//                   cell (2399). Reads 0
//   0x14-0x3C       reserved, read 0
//
// The cell is written one clock after the bus write (buf_we, buf_waddr and
// buf_wdata are registered), into text_buf's write port, on this clock.
// ENABLE crosses to the pixel clock in text_render (two flip-flops).
//
// Hardware: CTRL and ADDR flip-flops, an incrementer with a compare for the
// wrap, the registered write port to the RAM, and a read mux into the
// registered readdata (read latency 1 in text_regs_hw.tcl). One cycle an
// access, no waitrequest, as in ltc2308_regs.
`timescale 1ns / 1ps
`default_nettype none

module text_regs #(
	parameter integer COLS = 80,
	parameter integer ROWS = 30
) (
	input  wire        clk,
	input  wire        rst_n,		// synchronous reset, active low

	// Avalon-MM slave (word addresses: address 1 = byte offset 0x04)
	input  wire [3:0]  address,
	input  wire        read,
	input  wire        write,
	input  wire [31:0] writedata,
	output reg  [31:0] readdata,

	// To text_buf and text_render (exported conduit)
	output reg         buf_we,
	output reg  [11:0] buf_waddr,
	output reg  [9:0]  buf_wdata,		// {colour[2:0], char[6:0]}
	output wire        enable
);
	// ---- Constants --------------------------------------------------------
	localparam [31:0] ID = 32'h5458_0100;

	localparam [3:0] A_ID   = 4'h0,		// 0x00
			 A_CTRL = 4'h1,		// 0x04
			 A_GEOM = 4'h2,		// 0x08
			 A_ADDR = 4'h3,		// 0x0C
			 A_DATA = 4'h4;		// 0x10

	localparam integer LAST_I = COLS * ROWS - 1;
	localparam [11:0] LAST = LAST_I[11:0];
	localparam [7:0]  COLS_B = COLS[7:0];
	localparam [7:0]  ROWS_B = ROWS[7:0];

	// ---- Registers --------------------------------------------------------
	reg        ctrl_en;
	reg [11:0] addr;

	wire wr_ctrl = write && (address == A_CTRL);
	wire wr_addr = write && (address == A_ADDR);
	wire wr_data = write && (address == A_DATA);

	always @(posedge clk) begin
		if (!rst_n) begin
			ctrl_en <= 1'b1;
			addr    <= 12'd0;
			buf_we  <= 1'b0;
		end else begin
			buf_we <= wr_data;
			if (wr_ctrl)
				ctrl_en <= writedata[0];
			if (wr_addr)
				addr <= writedata[11:0];
			else if (wr_data)	// next cell, wrapping after the last
				addr <= (addr >= LAST) ? 12'd0 : addr + 12'd1;
		end
	end

	// The RAM's write port: address and data need no reset.
	always @(posedge clk) begin
		buf_waddr <= addr;
		buf_wdata <= {writedata[10:8], writedata[6:0]};
	end

	// ---- Read mux (registered: read latency 1) -----------------------------
	always @(posedge clk) begin
		if (!rst_n) begin
			readdata <= 32'd0;
		end else if (read) begin
			case (address)
			A_ID:    readdata <= ID;
			A_CTRL:  readdata <= {31'd0, ctrl_en};
			A_GEOM:  readdata <= {16'd0, ROWS_B, COLS_B};
			A_ADDR:  readdata <= {20'd0, addr};
			default: readdata <= 32'd0;	// DATA and reserved
			endcase
		end
	end

	assign enable = ctrl_en;

	// Bits of writedata no register uses.
	wire unused_ok = &{1'b0, writedata[31:12]};
endmodule

`default_nettype wire
