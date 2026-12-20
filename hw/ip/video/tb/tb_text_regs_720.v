// SPDX-License-Identifier: GPL-2.0-only
// tb_text_regs with hw/adc's text grid since F6: 160 x 45 cells (1280x720
// in 8 x 16 glyphs), so the wrap is at cell 7199. The checks are
// tb_text_regs'; see there.
`timescale 1ns / 1ps
`default_nettype none

`include "tb_text_regs.v"

module tb_text_regs_720;
	tb_text_regs #(.COLS(160), .ROWS(45)) t ();
endmodule

`default_nettype wire
