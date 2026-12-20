// SPDX-License-Identifier: GPL-2.0-only
// tb_fft_roms: the twiddle and Hann ROMs (generated Verilog) against the
// files `fftref golden` writes (+outdir) and against the formulas here,
// computed with $cos and $sin:
//   - every twiddle within half an LSB of (cos, -sin)(2 pi k / 1024) x 65536;
//     W(0) = 1 and W(256) = -j exactly;
//   - every window value within half an LSB of 0.5 (1 - cos(2 pi n / 1024))
//     x 65536, except n = 512 (65536 doesn't fit 16 bits: 65535);
//   - the registered read: data is the word at addr one clock later.
`timescale 1ns / 1ps
`default_nettype none

module tb_fft_roms;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg  [8:0]  ta = 9'd0;
	wire [35:0] td;
	reg  [9:0]  ha = 10'd0;
	wire [15:0] hd;

	fft_twiddle_rom u_tw (.clk(clk), .addr(ta), .data(td));
	fft_hann_rom    u_hn (.clk(clk), .addr(ha), .data(hd));

	reg [8*512-1:0] dir, fname;
	reg [35:0] gtw [0:511];
	reg [15:0] ghn [0:1023];

	integer i;
	real pi, er, ei, eh;
	reg signed [17:0] wr, wi;

	initial begin
		pi = 3.14159265358979323846;
		if (!$value$plusargs("outdir=%s", dir))
			dir = ".";
		$sformat(fname, "%0s/fft_twiddle.hex", dir);
		$readmemh(fname, gtw);
		$sformat(fname, "%0s/fft_hann.hex", dir);
		$readmemh(fname, ghn);

		for (i = 0; i < 512; i = i + 1) begin
			ta <= i[8:0];
			@(posedge clk); #1;
			wr = td[35:18];
			wi = td[17:0];
			er = $cos(2.0 * pi * i / 1024.0) * 65536.0;
			ei = -$sin(2.0 * pi * i / 1024.0) * 65536.0;
			`CHECK(td === gtw[i], $sformatf("twiddle %0d: %h, fftref %h", i, td, gtw[i]))
			`CHECK((wr - er) <= 0.5 && (er - wr) <= 0.5 && (wi - ei) <= 0.5 && (ei - wi) <= 0.5,
			       $sformatf("twiddle %0d: (%0d, %0d), formula (%f, %f)", i, wr, wi, er, ei))
			if (i == 0)
				`CHECK(wr == 18'sd65536 && wi == 18'sd0, "W(0) is not 1")
			if (i == 256)
				`CHECK(wr == 18'sd0 && wi == -18'sd65536, "W(256) is not -j")
		end

		for (i = 0; i < 1024; i = i + 1) begin
			ha <= i[9:0];
			@(posedge clk); #1;
			eh = 0.5 * (1.0 - $cos(2.0 * pi * i / 1024.0)) * 65536.0;
			`CHECK(hd === ghn[i], $sformatf("hann %0d: %h, fftref %h", i, hd, ghn[i]))
			if (i == 512)
				`CHECK(hd == 16'd65535, "hann(512) is not 65535")
			else
				`CHECK((hd - eh) <= 0.5 && (eh - hd) <= 0.5,
				       $sformatf("hann %0d: %0d, formula %f", i, hd, eh))
		end
		sim_finish;
	end
endmodule

`default_nettype wire
