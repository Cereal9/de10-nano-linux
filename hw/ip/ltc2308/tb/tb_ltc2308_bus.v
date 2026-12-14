// SPDX-License-Identifier: GPL-2.0-only
// Milestone B step 4, the whole FPGA side as Linux will use it:
//
//   bus tasks (stand-in for the HPS) ─> ltc2308_regs ─> ltc2308_ctrl ─> LTC2308 model
//                    ^                       │ irq
//                    └───────────────────────┘
//
// Does what the driver does for one read, and checks the answer:
//   clear STATUS, set IRQ_EN, wait for irq, read DATA0, clear DRDY
// Also:
//   - DATA0 equals what the model converts for the input voltage, and
//     follows the input when it changes
//   - DIV sets the sample rate (counted from the model's conversions),
//     including the fastest one, MIN_DIV, with every datasheet timing rule
//     still met (the model checks them)
//   - CTRL.RUN = 0 stops conversions
`timescale 1ns / 1ps

module tb_ltc2308_bus;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg         rst_n = 1'b0;
	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	wire        irq, run, valid;
	wire [23:0] sample_div;
	wire [11:0] sample;
	wire [2:0]  sample_ch;
	wire        convst, sck, sdi, sdo;

	`include "avalon.vh"

	ltc2308_regs #(.MIN_DIV(134), .RST_DIV(5000)) u_regs (
		.clk(clk), .rst_n(rst_n),
		.address(av_address), .read(av_read), .write(av_write),
		.writedata(av_writedata), .readdata(av_readdata),
		.irq(irq), .run(run), .sample_div(sample_div),
		.sample(sample), .sample_ch(sample_ch), .valid(valid)
	);

	ltc2308_ctrl #(.CLK_HZ(50_000_000)) u_ctrl (
		.clk(clk), .rst_n(rst_n), .enable(run), .channel(3'd0),
		.sample_div(sample_div),
		.adc_convst(convst), .adc_sck(sck), .adc_sdi(sdi), .adc_sdo(sdo),
		.sample(sample), .sample_ch(sample_ch), .valid(valid)
	);

	ltc2308_model u_adc (.convst(convst), .sck(sck), .sdi(sdi), .sdo(sdo));

	// One read, the way the driver does it. Returns DATA0.
	task driver_read(output [11:0] value);
		reg [31:0] r;
		integer waited;
		begin
			bus_write(8'h08, 32'h3);	// clear stale DRDY/OVR
			bus_write(8'h04, 32'h3);	// RUN | IRQ_EN
			waited = 0;
			while (!irq && waited < 200_000) begin
				@(posedge clk);
				waited = waited + 1;
			end
			`CHECK(irq, "no interrupt within 4 ms")
			bus_read(8'h10, r);
			value = r[11:0];
			bus_write(8'h04, 32'h1);	// IRQ_EN off (what the IRQ handler does)
			bus_write(8'h08, 32'h1);	// clear DRDY
			@(posedge clk) #1;
			`CHECK(!irq, "irq still high after the handler")
		end
	endtask

	task expect_read(input integer mv);
		reg [11:0] v;
		begin
			driver_read(v);
			if (v !== u_adc.code_of(mv)) begin
				`CHECK(0, "DATA0 doesn't match the input")
				$display("     input %0d mV: read %0d, expected %0d", mv, v,
					 u_adc.code_of(mv));
			end
		end
	endtask

	// After the input changes, the first read may still return a sample
	// converted before the change (the result read out in a frame was
	// converted one frame earlier), so throw one read away.
	task settle;
		reg [11:0] v;
		driver_read(v);
	endtask

	// Conversions in a window of n clocks, from the model's counter.
	task count_convs(input integer n, output integer convs);
		integer c0;
		begin
			c0 = u_adc.conversions;
			repeat (n) @(posedge clk);
			convs = u_adc.conversions - c0;
		end
	endtask

	reg [31:0] id;
	integer convs;
	initial begin
		u_adc.vin_mv[0] = 1500;
		repeat (5) @(posedge clk);
		rst_n = 1'b1;

		bus_read(8'h00, id);
		`CHECK(id === 32'h2308_0100, "ID")

		// Default 10 kHz: a few reads, the input moving in between.
		expect_read(1500);
		u_adc.vin_mv[0] = 0;
		settle;
		expect_read(0);
		u_adc.vin_mv[0] = 4095;
		settle;
		expect_read(4095);
		expect_read(4095);
		u_adc.vin_mv[0] = 2048;
		settle;
		expect_read(2048);

		// The rate follows DIV: 10 kHz = 5000 cycles, 20 conversions in
		// 100_000 cycles (2 ms), give or take the window edges.
		count_convs(100_000, convs);
		`CHECK(convs >= 19 && convs <= 21, "not 10 kHz at DIV = 5000")
		$display("     DIV 5000: %0d conversions in 2 ms", convs);

		// Fastest: MIN_DIV = 134 cycles, about 373 ksps.
		bus_write(8'h0C, 32'd134);
		count_convs(13_400, convs);	// 100 periods
		`CHECK(convs >= 99 && convs <= 101, "not 1 conversion per 134 cycles at MIN_DIV")
		$display("     DIV 134: %0d conversions in 13400 cycles", convs);
		u_adc.vin_mv[0] = 3333;
		settle;
		expect_read(3333);
		expect_read(3333);

		// RUN = 0 stops the ADC.
		bus_write(8'h04, 32'h0);
		repeat (200) @(posedge clk);	// a frame in flight finishes
		count_convs(10_000, convs);
		`CHECK(convs == 0, "conversions continued with RUN = 0")
		bus_write(8'h0C, 32'd5000);
		bus_write(8'h04, 32'h1);

		`CHECK(u_adc.errors == 0, "the ADC model reported timing violations")
		sim_finish;
	end

	initial begin
		#20_000_000;
		`CHECK(0, "timeout")
		sim_finish;
	end
endmodule
