// SPDX-License-Identifier: GPL-2.0-only
// tb_fft_stream: fft_regs and fft_stream together, driven through the bus
// as Linux will (hw/sim/avalon.vh), with sw/fftref's numbers (+outdir):
//   - ID, the reset values (CTRL 0x3, STATUS IDLE, FRAME_DIV 12, the ring
//     registers 0), the reserved address reads 0;
//   - PATTERN with Hann, then rectangular: eight frames each; after every
//     frame, FRAMES counts it and CHECK equals fftref's for that ramp
//     (fft_check.hex: ramp0, 1, 2, 3, ramp0, ...), CYCLES as the core's;
//   - EN = 0 clears FRAMES, CHECK and the pattern counter (samples keep
//     coming while it is 0, as the ADC's do);
//   - the ADC path: "tone" samples give fftref's bins, one by one;
//   - the FIR path: "noise" samples through the FIR give fftref's bins for
//     "firnoise" (the FIR's output as an FFT frame).
`timescale 1ns / 1ps
`default_nettype none

module tb_fft_stream;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	`include "avalon.vh"

	reg         rst_n = 1'b0;
	reg         valid = 1'b0;
	reg  [11:0] sample = 12'd0;

	wire        en, window, pattern, fir;
	wire [31:0] frames, check, dropped;
	wire [15:0] cycles;
	wire        bin_valid;
	wire [8:0]  bin;
	wire signed [23:0] re, im;

	fft_regs u_regs (
		.clk(clk), .rst_n(rst_n),
		.address(av_address), .read(av_read), .write(av_write),
		.writedata(av_writedata), .readdata(av_readdata),
		.en(en), .window(window), .pattern(pattern), .fir(fir),
		.irq(),
		.frames(frames), .cycles(cycles), .check(check), .dropped(dropped),
		.bin_valid(bin_valid), .bin(bin), .re(re), .im(im),
		.m_address(), .m_write(), .m_writedata(), .m_byteenable(),
		.m_waitrequest(1'b0), .m_writeresponsevalid(1'b0), .m_response(2'b00)
	);

	fft_stream dut (
		.clk(clk), .rst_n(rst_n),
		.en(en), .window(window), .pattern(pattern), .fir(fir),
		.valid(valid), .sample(sample),
		.frames(frames), .cycles(cycles), .check(check), .dropped(dropped),
		.bin_valid(bin_valid), .bin(bin), .re(re), .im(im)
	);

	reg [8*512-1:0] dir, fname;
	reg [31:0] gcheck [0:7];
	reg [11:0] xin [0:1023];
	reg [47:0] gbin [0:511];
	reg [8*16-1:0] vec;

	// Bin checker (on while bins_on)
	reg     bins_on = 1'b0;
	integer nbins = 0, bad = 0;

	always @(posedge clk) begin
		if (bins_on && bin_valid) begin
			if (nbins < 512 && (bin != nbins[8:0] || {re, im} !== gbin[nbins])) begin
				if (bad < 5)
					$display("FAIL %0s: bin %0d is (%0d, %0d), model (%0d, %0d)", vec, nbins, re, im,
						 $signed(gbin[nbins][47:24]), $signed(gbin[nbins][23:0]));
				bad = bad + 1;
			end
			nbins = nbins + 1;
		end
	end

	// The ADC: a sample every `gap` clocks, from xin[] or anything
	task samples(input integer count, input integer gap, input integer from_xin);
		integer n;
		begin
			for (n = 0; n < count; n = n + 1) begin
				valid <= 1'b1;
				sample <= from_xin ? xin[n % 1024] : $random;
				@(posedge clk);
				valid <= 1'b0;
				repeat (gap - 1) @(posedge clk);
			end
		end
	endtask

	task wait_frames(input [31:0] target);
		integer t;
		begin
			t = 0;
			while (frames < target && t < 100000) begin
				@(posedge clk);
				t = t + 1;
			end
			repeat (3) @(posedge clk);
		end
	endtask

	// PATTERN: n frames, each checked through the bus when it is done.
	task pattern_frames(input integer hann, input integer n);
		integer f;
		reg [31:0] v, fr;
		begin
			bus_write(8'h04, 32'h0);			// EN = 0: clear
			samples(100, 8, 0);			// the ADC goes on meanwhile
			bus_write(8'h04, hann ? 32'h7 : 32'h5);		// EN, PATTERN (+ WINDOW)
			for (f = 1; f <= n; f = f + 1) begin
				samples(1024, 8, 0);
				wait_frames(f);
				bus_read(8'h08, fr);
				bus_read(8'h10, v);
				`CHECK(fr == f, $sformatf("PATTERN %0s: FRAMES %0d after %0d frames",
							  hann ? "hann" : "rect", fr, f))
				`CHECK(v == gcheck[(hann ? 4 : 0) + (f - 1) % 4],
				       $sformatf("PATTERN %0s frame %0d: CHECK %h, fftref %h", hann ? "hann" : "rect",
						 f, v, gcheck[(hann ? 4 : 0) + (f - 1) % 4]))
			end
		end
	endtask

	task adc_frame(input [8*16-1:0] in_name, input [8*16-1:0] gold_name, input [31:0] ctrl,
		       input integer gap);
		begin
			vec = gold_name;
			$sformat(fname, "%0s/fft_%0s_hann_in.hex", dir, in_name);
			$readmemh(fname, xin);
			$sformat(fname, "%0s/fft_%0s_hann_bins.hex", dir, gold_name);
			$readmemh(fname, gbin);
			bus_write(8'h04, 32'h0);
			bus_write(8'h04, ctrl);
			nbins = 0;
			bad = 0;
			bins_on = 1'b1;
			samples(1024, gap, 1);
			wait_frames(1);
			bins_on = 1'b0;
			`CHECK(nbins == 512 && bad == 0, $sformatf("%0s: %0d bins, %0d wrong", gold_name, nbins, bad))
		end
	endtask

	reg [31:0] v;
	integer a;

	initial begin
		if (!$value$plusargs("outdir=%s", dir))
			dir = ".";
		$sformat(fname, "%0s/fft_check.hex", dir);
		$readmemh(fname, gcheck);
		repeat (3) @(posedge clk);
		rst_n <= 1'b1;
		@(posedge clk);

		bus_read(8'h00, v);
		`CHECK(v == 32'h4646_0101, $sformatf("ID %h", v))
		bus_read(8'h04, v);
		`CHECK(v == 32'h3, $sformatf("CTRL resets to %h, not 3", v))
		bus_read(8'h18, v);
		`CHECK(v == 32'h8, $sformatf("STATUS resets to %h, not IDLE (8)", v))
		bus_read(8'h1C, v);
		`CHECK(v == 32'd12, $sformatf("FRAME_DIV resets to %0d, not 12", v))
		for (a = 8; a < 16; a = a + 1) begin
			bus_read(a * 4, v);
			`CHECK(v == 32'h0, $sformatf("0x%h resets to %h, not 0", a * 4, v))
		end

		pattern_frames(1, 8);
		bus_read(8'h0C, v);
		`CHECK(v == cycles && v > 6000 && v < 7000, $sformatf("CYCLES %0d", v))
		bus_read(8'h14, v);
		`CHECK(v == 0, $sformatf("DROPPED %0d", v))
		pattern_frames(0, 8);

		bus_write(8'h04, 32'h0);
		bus_read(8'h08, v);
		`CHECK(v == 0, "EN = 0 did not clear FRAMES")
		bus_read(8'h10, v);
		`CHECK(v == 0, "EN = 0 did not clear CHECK")

		adc_frame("tone", "tone", 32'h3, 8);		// EN, WINDOW
		// The FIR needs 37 clocks a sample (the ADC gives 134)
		adc_frame("noise", "firnoise", 32'hB, 40);	// EN, WINDOW, FIR

		sim_finish;
	end

	initial begin
		#2_000_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
