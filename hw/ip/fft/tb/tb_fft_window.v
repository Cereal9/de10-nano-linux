// SPDX-License-Identifier: GPL-2.0-only
// tb_fft_window: fft_window on a sample a clock, every n from 0 to 1023
// with random samples, then mid-scale, 0 and 4095 at every n, against
//   x = sample - 2048,  y = enable ? (x * hann[n] + 2^15) >>> 16 : x
// computed here from fftref's window table (fft_hann.hex, +outdir). Also:
// out_valid exactly two clocks after in_valid, and nothing out without it.
`timescale 1ns / 1ps
`default_nettype none

module tb_fft_window;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg         rst_n = 1'b0;
	reg         enable = 1'b1;
	reg         in_valid = 1'b0;
	reg  [9:0]  n = 10'd0;
	reg  [11:0] sample = 12'd0;
	wire        out_valid;
	wire signed [23:0] y;

	fft_window dut (
		.clk(clk), .rst_n(rst_n), .enable(enable),
		.in_valid(in_valid), .n(n), .sample(sample),
		.out_valid(out_valid), .y(y)
	);

	reg [8*512-1:0] dir, fname;
	reg [15:0] hann [0:1023];

	// Expected values, in a queue two deep
	reg signed [23:0] exp_q [0:2];
	reg               val_q [0:2];
	integer outs = 0;

	function signed [23:0] model(input [11:0] smp, input [9:0] nn, input en);
		reg signed [63:0] x, p;
		begin
			x = $signed({52'd0, smp}) - 2048;
			p = (x * $signed({48'd0, hann[nn]}) + 32768) >>> 16;
			model = en ? p[23:0] : x[23:0];
		end
	endfunction

	always @(posedge clk) begin
		if (rst_n) begin
			`CHECK(out_valid === val_q[1], $sformatf("out_valid %b, expected %b", out_valid, val_q[1]))
			if (out_valid && val_q[1]) begin
				`CHECK(y === exp_q[1], $sformatf("y %0d, model %0d", y, exp_q[1]))
				outs = outs + 1;
			end
		end
		exp_q[1] <= exp_q[0];
		val_q[1] <= val_q[0];
		exp_q[0] <= model(sample, n, enable);
		val_q[0] <= in_valid;
	end

	task feed(input [11:0] smp, input [9:0] nn, input v);
		begin
			sample <= smp;
			n <= nn;
			in_valid <= v;
			@(posedge clk);
		end
	endtask

	integer i, pass;

	initial begin
		if (!$value$plusargs("outdir=%s", dir))
			dir = ".";
		$sformat(fname, "%0s/fft_hann.hex", dir);
		$readmemh(fname, hann);
		val_q[0] = 1'b0;
		val_q[1] = 1'b0;
		repeat (3) @(posedge clk);
		rst_n <= 1'b1;
		@(posedge clk);

		for (pass = 0; pass < 2; pass = pass + 1) begin
			enable <= (pass == 0);
			for (i = 0; i < 1024; i = i + 1)
				feed($random, i[9:0], 1'b1);
			for (i = 0; i < 1024; i = i + 1)
				feed(12'd2048, i[9:0], 1'b1);
			for (i = 0; i < 1024; i = i + 1)
				feed(12'd0, i[9:0], 1'b1);
			for (i = 0; i < 1024; i = i + 1)
				feed(12'd4095, i[9:0], 1'b1);
			for (i = 0; i < 100; i = i + 1)		// gaps: nothing out
				feed($random, $random, i[0]);
		end
		feed(12'd0, 10'd0, 1'b0);
		repeat (4) @(posedge clk);
		`CHECK(outs == 2 * (4096 + 50), $sformatf("%0d outputs, expected %0d", outs, 2 * (4096 + 50)))
		sim_finish;
	end
endmodule

`default_nettype wire
