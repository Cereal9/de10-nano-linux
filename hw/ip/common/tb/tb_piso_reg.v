// SPDX-License-Identifier: GPL-2.0-only
// Tests piso_reg: after a load, dout gives the word MSB first, one bit per
// shift_en, then 0s; load wins over shift; dout holds between shifts.
`timescale 1ns / 1ps

module tb_piso_reg;
	`include "sim.vh"

	localparam integer W = 6;

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg          rst_n = 1'b0, load = 1'b0, shift_en = 1'b0;
	reg  [W-1:0] d = 0;
	wire         dout;

	piso_reg #(.W(W)) dut (.clk(clk), .rst_n(rst_n), .load(load), .d(d),
			       .shift_en(shift_en), .dout(dout));

	// Load a word, then read it back from dout bit by bit.
	task load_and_check(input [W-1:0] word, input integer gap);
		integer i;
		begin
			@(negedge clk) begin d = word; load = 1'b1; end
			@(negedge clk) begin load = 1'b0; d = ~word; end	// d changes: ignored
			for (i = W - 1; i >= 0; i = i - 1) begin
				`CHECK(dout == word[i], "dout is not the next bit, MSB first")
				repeat (gap) @(negedge clk)
					`CHECK(dout == word[i], "dout changed without shift_en")
				shift_en = 1'b1;
				@(negedge clk) shift_en = 1'b0;
			end
			`CHECK(dout == 1'b0, "dout not 0 after the word ran out")
		end
	endtask

	initial begin
		repeat (2) @(posedge clk);
		#1 `CHECK(dout == 0, "dout not 0 after reset")
		rst_n = 1'b1;

		load_and_check(6'b100010, 0);	// ADC_IN0 word
		load_and_check(6'b011101, 2);

		// load and shift_en together: load wins.
		@(negedge clk) begin d = 6'b100000; load = 1'b1; shift_en = 1'b1; end
		@(negedge clk) begin load = 1'b0; shift_en = 1'b0; end
		`CHECK(dout == 1'b1, "shift won over load")
		sim_finish;
	end
endmodule
