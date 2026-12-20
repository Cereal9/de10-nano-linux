// SPDX-License-Identifier: GPL-2.0-only
// tb_text_render at hw/adc's size since F6: 1280x720 timing (CEA-861 VIC
// 4, positive syncs), 160 x 45 cells, 13-bit cell addresses. The checks
// are tb_text_render's; see there.
`timescale 1ns / 1ps
`default_nettype none

`include "tb_text_render.v"

module tb_text_render_720;
	tb_text_render #(
		.HA(1280), .VA(720), .AW(13),
		.H_FP(110), .H_SYNC(40), .H_BP(220),
		.V_FP(5), .V_SYNC(5), .V_BP(20), .SPOS(1'b1)
	) t ();
endmodule

`default_nettype wire
