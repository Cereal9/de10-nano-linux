// SPDX-License-Identifier: GPL-2.0-only
// Cross-check of ltc2308_model.v against an independent, hardware-proven
// controller: Terasic's adc_ltc2308.v from the DE10-Nano system CD
// (Demonstrations/FPGA/ADC/ip/ADC_LTC2308_FIFO/), used unmodified. It is
// Terasic's code, so it isn't in this repo; see README.md here for how to
// run this. Passes if Terasic's controller reads every channel's voltage
// back exactly and the model reports no timing violations.
`timescale 1ns / 1ps
module tb_terasic;
	`include "sim.vh"

	reg clk = 1'b0;
	always #12.5 clk = ~clk;		// 40 MHz, Terasic's stated clock

	reg        start = 1'b0;
	reg  [2:0] ch = 3'd0;
	wire       done;
	wire [11:0] data;
	wire convst, sck, sdi, sdo;

	adc_ltc2308 u_ter (.clk(clk), .measure_start(start), .measure_ch(ch),
		.measure_done(done), .measure_dataread(data),
		.ADC_CONVST(convst), .ADC_SCK(sck), .ADC_SDI(sdi), .ADC_SDO(sdo));

	ltc2308_model u_adc (.convst(convst), .sck(sck), .sdi(sdi), .sdo(sdo));

	// One Terasic measurement: rising edge on measure_start, wait for done.
	task measure(input [2:0] c);
		begin
			@(posedge clk) begin start = 1'b0; ch = c; end
			@(posedge clk) start = 1'b1;
			@(posedge clk);
			wait (done);
			@(posedge clk);
		end
	endtask

	integer i, prev, mv [0:7];
	initial begin
		mv[0] = 1822; mv[1] = 0; mv[2] = 4095; mv[3] = 2048;
		mv[4] = 1;    mv[5] = 3000; mv[6] = 4094; mv[7] = 777;
		for (i = 0; i < 8; i = i + 1) u_adc.vin_mv[i] = mv[i];
		u_adc.print_errors = 1'b0;	// quiet until Terasic's logic starts (below)

		repeat (4) @(posedge clk);
		// Terasic's SCK gate and SDI register have no reset, so they are X
		// until the first measurement starts, and the model flags that
		// once. That's an artefact of their design, not of the chip
		// interface, so start counting violations from here.
		u_adc.errors = 0;
		u_adc.print_errors = 1'b1;
		measure(0);			// first result: no config loaded yet
		prev = 0;
		// Each read returns the conversion configured by the previous one.
		for (i = 1; i < 8; i = i + 1) begin
			measure(i[2:0]);
			$display("terasic: asked ch%0d, got %0d (expect ch%0d = %0d)", i, data, prev, mv[prev]);
			`CHECK(data == mv[prev], "Terasic read differs from the model's input")
			prev = i;
		end
		measure(0);
		$display("terasic: got %0d (expect ch7 = %0d)", data, mv[7]);
		`CHECK(data == mv[7], "Terasic read differs (ch7)")
		$display("model timing violations: %0d, conversions: %0d", u_adc.errors, u_adc.conversions);
		`CHECK(u_adc.errors == 0, "model reported timing violations")
		sim_finish;
	end
	initial begin #5_000_000; `CHECK(0, "timeout"); sim_finish; end
endmodule
