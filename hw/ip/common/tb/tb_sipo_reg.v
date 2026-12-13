// SPDX-License-Identifier: GPL-2.0-only
// Tests sipo_reg: a word sent MSB first appears in q after W shifts, and q
// holds while shift_en is low.
`timescale 1ns / 1ps

module tb_sipo_reg;
	`include "sim.vh"

	localparam integer W = 12;

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg          rst_n = 1'b0, shift_en = 1'b0, din = 1'b0;
	wire [W-1:0] q;

	sipo_reg #(.W(W)) dut (.clk(clk), .rst_n(rst_n), .shift_en(shift_en), .din(din), .q(q));

	// Send a word MSB first, with `gap` idle cycles between bits.
	task send(input [W-1:0] word, input integer gap);
		integer i;
		begin
			for (i = W - 1; i >= 0; i = i - 1) begin
				@(negedge clk) begin din = word[i]; shift_en = 1'b1; end
				@(negedge clk) shift_en = 1'b0;
				repeat (gap) @(negedge clk) din = ~din;	// noise on din: must be ignored
			end
		end
	endtask

	initial begin
		repeat (2) @(posedge clk);
		#1 `CHECK(q == 0, "q not cleared by reset")
		rst_n = 1'b1;

		send(12'hA5C, 0);
		#1 `CHECK(q == 12'hA5C, "back-to-back shifts: wrong word")
		send(12'h3F0, 3);
		#1 `CHECK(q == 12'h3F0, "shifts with gaps: wrong word")

		repeat (5) @(negedge clk) din = ~din;
		`CHECK(q == 12'h3F0, "q changed while shift_en low")
		sim_finish;
	end
endmodule
