// SPDX-License-Identifier: GPL-2.0-only
// System test of the hw/adc data path, minus the HPS: power-on reset ->
// ltc2308_ctrl -> LTC2308 model -> bar_graph, wired exactly as in
// hw/adc/de10_nano_adc.v (channel 0, enable tied high). Sweeps the pot
// voltage on ADC_IN0 and checks the LED bar after each step, including the
// clamp above 4.096 V (pot at the 5 V end).
`timescale 1ns / 1ps

module tb_adc_bar;
	`include "sim.vh"

	localparam integer SAMPLE_DIV = 200;	// 250 kHz: fast sim (board: 5000)

	reg clk = 1'b0;
	always #10 clk = ~clk;

	wire        rst_n, convst, sck, sdi, sdo, valid;
	wire [11:0] sample;
	wire [2:0]  sample_ch;
	wire [7:0]  led;

	reset_sync #(.STAGES(3)) u_rst (.clk(clk), .arst_n(1'b1), .rst_n(rst_n));

	ltc2308_ctrl #(.CLK_HZ(50_000_000), .SAMPLE_DIV(SAMPLE_DIV)) u_ctrl (
		.clk(clk), .rst_n(rst_n), .enable(1'b1), .channel(3'd0),
		.adc_convst(convst), .adc_sck(sck), .adc_sdi(sdi), .adc_sdo(sdo),
		.sample(sample), .sample_ch(sample_ch), .valid(valid));

	ltc2308_model u_adc (.convst(convst), .sck(sck), .sdi(sdi), .sdo(sdo));

	bar_graph #(.W(12)) u_bar (.clk(clk), .rst_n(rst_n), .load(valid), .value(sample), .led(led));

	// Expected LEDs for a pot voltage: ADC clamps at 4095, then round(code/512).
	function [7:0] expect_led(input integer mv);
		integer code, n;
		begin
			code = (mv > 4095) ? 4095 : (mv < 0 ? 0 : mv);
			n = (code + 256) / 512;
			expect_led = (n >= 8) ? 8'hFF : ((8'd1 << n) - 8'd1);
		end
	endfunction

	// Set the voltage, wait for two fresh samples (the first may have been
	// taken before the change), then compare.
	task step(input integer mv);
		begin
			u_adc.vin_mv[0] = mv;
			@(posedge valid); @(posedge valid);
			@(posedge clk); #1;
			`CHECK(led == expect_led(mv), "LED bar wrong for this voltage")
			if (led != expect_led(mv))
				$display("  %0d mV: led %b, expected %b", mv, led, expect_led(mv));
			`CHECK(sample_ch == 3'd0, "sample not from ADC_IN0")
		end
	endtask

	integer mv;
	initial begin
		// Other channels at full scale: a channel mix-up would light LEDs.
		for (mv = 1; mv < 8; mv = mv + 1) u_adc.vin_mv[mv] = 4095;
		#1 `CHECK(rst_n === 1'b0, "not in reset at power-up")
		// LEDs are cleared by the first clock edge in reset (on the FPGA
		// the registers already power up at 0).
		@(posedge clk) #1 `CHECK(rst_n === 1'b0 && led === 8'd0, "LEDs not off during reset")

		// Knob sweep, 0 V to 5 V and back, 100 mV steps.
		for (mv = 0; mv <= 5000; mv = mv + 100) step(mv);
		for (mv = 5000; mv >= 0; mv = mv - 100) step(mv);
		// Exact step edges: 255/256 mV and 3839/3840 mV.
		step(255); step(256); step(3839); step(3840);

		`CHECK(u_adc.errors == 0, "ADC model reported timing violations")
		sim_finish;
	end
	initial begin #20_000_000; `CHECK(0, "timeout"); sim_finish; end
endmodule
