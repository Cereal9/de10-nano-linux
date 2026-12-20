// SPDX-License-Identifier: GPL-2.0-only
// tb_fft_butterfly: fft_butterfly, one butterfly a clock, against a
// reference here in 64-bit integers:
//   t = ((b_re w_re - b_im w_im + 2^15) >>> 16, (b_re w_im + b_im w_re + 2^15) >>> 16)
//   x = a + t, y = a - t
// Inputs: 20,000 random butterflies with a and b within +-2^21 (the
// largest an FFT value gets) and W from fftref's twiddle table; then the
// corners: W = 1, -1, j, -j, every sign of the largest a and b. Outputs
// exactly 3 clocks after the inputs; out_valid follows in_valid.
`timescale 1ns / 1ps
`default_nettype none

module tb_fft_butterfly;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg rst_n = 1'b0;
	reg in_valid = 1'b0;
	reg signed [23:0] a_re = 0, a_im = 0, b_re = 0, b_im = 0;
	reg signed [17:0] w_re = 0, w_im = 0;
	wire out_valid;
	wire signed [23:0] x_re, x_im, y_re, y_im;

	fft_butterfly dut (
		.clk(clk), .rst_n(rst_n), .in_valid(in_valid),
		.a_re(a_re), .a_im(a_im), .b_re(b_re), .b_im(b_im),
		.w_re(w_re), .w_im(w_im),
		.out_valid(out_valid), .x_re(x_re), .x_im(x_im), .y_re(y_re), .y_im(y_im)
	);

	reg [8*512-1:0] dir, fname;
	reg [35:0] tw [0:511];

	// Expected outputs, a queue three deep
	reg [95:0] q [0:2];
	reg        qv [0:2];
	integer outs = 0, ins = 0;

	function [95:0] model(input signed [23:0] ar, ai, br, bi, input signed [17:0] wr, wi);
		reg signed [63:0] tr, ti;
		reg signed [23:0] xr, xi, yr, yi;
		begin
			tr = ((br * wr) - (bi * wi) + 32768) >>> 16;
			ti = ((br * wi) + (bi * wr) + 32768) >>> 16;
			xr = ar + tr;
			xi = ai + ti;
			yr = ar - tr;
			yi = ai - ti;
			model = {xr, xi, yr, yi};
		end
	endfunction

	always @(posedge clk) begin
		if (rst_n) `CHECK(out_valid === qv[2], $sformatf("out_valid %b, expected %b", out_valid, qv[2]))
		if (qv[2] && out_valid) begin
			`CHECK({x_re, x_im, y_re, y_im} === q[2],
			       $sformatf("butterfly out (%0d %0d) (%0d %0d), model (%0d %0d) (%0d %0d)",
					 x_re, x_im, y_re, y_im, $signed(q[2][95:72]), $signed(q[2][71:48]),
					 $signed(q[2][47:24]), $signed(q[2][23:0])))
			outs = outs + 1;
		end
		q[2] <= q[1]; qv[2] <= qv[1];
		q[1] <= q[0]; qv[1] <= qv[0];
		q[0] <= model(a_re, a_im, b_re, b_im, w_re, w_im);
		qv[0] <= in_valid;
	end

	function signed [23:0] r21(input integer dummy);
		reg signed [31:0] v;
		begin
			v = $random;
			v = v % (1 << 21);		// within +-2^21
			r21 = v[23:0];
		end
	endfunction

	task give(input signed [23:0] ar, ai, br, bi, input signed [17:0] wr, wi);
		begin
			a_re <= ar; a_im <= ai; b_re <= br; b_im <= bi; w_re <= wr; w_im <= wi;
			in_valid <= 1'b1;
			ins = ins + 1;
			@(posedge clk);
		end
	endtask

	integer i, sa, sb, wsel;
	reg signed [23:0] big;
	reg signed [17:0] cr, ci;

	initial begin
		qv[0] = 0; qv[1] = 0; qv[2] = 0;
		if (!$value$plusargs("outdir=%s", dir))
			dir = ".";
		$sformat(fname, "%0s/fft_twiddle.hex", dir);
		$readmemh(fname, tw);
		repeat (4) @(posedge clk);
		rst_n <= 1'b1;

		for (i = 0; i < 20000; i = i + 1) begin
			wsel = {$random} % 512;
			give(r21(0), r21(0), r21(0), r21(0), tw[wsel][35:18], tw[wsel][17:0]);
			if (i % 1000 == 999) begin		// a gap now and then
				in_valid <= 1'b0;
				@(posedge clk);
			end
		end

		big = 24'sd2097152;			// 2^21
		for (wsel = 0; wsel < 4; wsel = wsel + 1) begin
			case (wsel)
			0: begin cr = 18'sd65536;  ci = 18'sd0; end	// 1
			1: begin cr = -18'sd65536; ci = 18'sd0; end	// -1
			2: begin cr = 18'sd0; ci = 18'sd65536; end	// j
			default: begin cr = 18'sd0; ci = -18'sd65536; end	// -j
			endcase
			for (sa = 0; sa < 4; sa = sa + 1)
				for (sb = 0; sb < 4; sb = sb + 1)
					give(sa[0] ? -big : big, sa[1] ? -big : big,
					     sb[0] ? -big : big, sb[1] ? -big : big, cr, ci);
		end
		in_valid <= 1'b0;
		repeat (5) @(posedge clk);
		`CHECK(outs == ins, $sformatf("%0d outputs for %0d inputs", outs, ins))
		sim_finish;
	end
endmodule

`default_nettype wire
