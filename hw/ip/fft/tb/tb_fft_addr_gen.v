// SPDX-License-Identifier: GPL-2.0-only
// tb_fft_addr_gen: fft_addr_gen for every stage and every butterfly,
// against the formula written out with ordinary integer arithmetic
// (multiply, divide, modulo: not the masks and shifts the block uses), and
// each of the 1024 addresses used exactly once a stage.
`timescale 1ns / 1ps
`default_nettype none

module tb_fft_addr_gen;
	`include "sim.vh"

	reg  [3:0] s;
	reg  [8:0] j;
	wire [9:0] top, bot;
	wire [8:0] k;

	fft_addr_gen dut (.s(s), .j(j), .top(top), .bot(bot), .k(k));

	integer si, ji, span, et, eb, ek, a;
	integer used [0:1023];

	initial begin
		for (si = 0; si < 10; si = si + 1) begin
			for (a = 0; a < 1024; a = a + 1)
				used[a] = 0;
			span = 1;
			for (a = 0; a < si; a = a + 1)
				span = span * 2;
			for (ji = 0; ji < 512; ji = ji + 1) begin
				s = si[3:0];
				j = ji[8:0];
				#1;
				et = (ji / span) * (2 * span) + (ji % span);
				eb = et + span;
				ek = (ji % span) * (512 / span);
				`CHECK(top == et && bot == eb && k == ek,
				       $sformatf("s %0d j %0d: top %0d bot %0d k %0d, formula %0d %0d %0d",
						 si, ji, top, bot, k, et, eb, ek))
				used[top] = used[top] + 1;
				used[bot] = used[bot] + 1;
			end
			for (a = 0; a < 1024; a = a + 1)
				`CHECK(used[a] == 1, $sformatf("stage %0d: address %0d used %0d times", si, a, used[a]))
		end
		sim_finish;
	end
endmodule

`default_nettype wire
