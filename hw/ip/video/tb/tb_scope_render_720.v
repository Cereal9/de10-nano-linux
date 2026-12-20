// SPDX-License-Identifier: GPL-2.0-only
// tb_scope_render at hw/adc's size since F6: 1280x720 timing (CEA-861 VIC
// 4), 1280 columns (CW 11) and the plot in the top 360 rows. The checks
// are tb_scope_render's; see there.
`timescale 1ns / 1ps
`default_nettype none

`include "tb_scope_render.v"

module tb_scope_render_720;
	tb_scope_render #(
		.HA(1280), .VA(720), .VR(360), .CW(11),
		.H_FP(110), .H_SYNC(40), .H_BP(220),
		.V_FP(5), .V_SYNC(5), .V_BP(20), .SPOS(1'b1)
	) t ();
endmodule

`default_nettype wire
