// SPDX-License-Identifier: GPL-2.0-only
// tb_spec_render at hw/adc's size since F6: 1280x720 timing (CEA-861 VIC
// 4), the plot 1024 x 360 from (128, 360), each bin 2 columns wide, 2.25
// rows a level. The checks are tb_spec_render's; see there.
`timescale 1ns / 1ps
`default_nettype none

`include "tb_spec_render.v"

module tb_spec_render_720;
	tb_spec_render #(
		.HA(1280), .VA(720),
		.Y0(360), .ROWS(360), .X0(128), .CS(1), .RQ(9),
		.H_FP(110), .H_SYNC(40), .H_BP(220),
		.V_FP(5), .V_SYNC(5), .V_BP(20), .SPOS(1'b1)
	) t ();
endmodule

`default_nettype wire
