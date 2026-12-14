// SPDX-License-Identifier: GPL-2.0-only
// Tests ltc2308_regs on its own, with the controller replaced by a few
// lines that pulse `valid` with a chosen sample. Checks, through the bus:
//   - ID and the reset values of CTRL, STATUS, DIV
//   - CTRL and DIV write and read back; DIV below MIN_DIV is clamped
//   - each valid for channel 0 lands in DATA0 and sets DRDY; other channels
//     don't
//   - a second sample before DRDY is cleared sets OVR
//   - writing 1 clears DRDY / OVR, writing 0 doesn't
//   - a sample on the same edge as the clear wins (DRDY stays set)
//   - irq = DRDY & IRQ_EN, as a level
//   - reserved addresses read 0
`timescale 1ns / 1ps

module tb_ltc2308_regs;
	`include "sim.vh"

	reg clk = 1'b0;
	always #10 clk = ~clk;			// 50 MHz

	reg         rst_n = 1'b0;
	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	wire        irq, run;
	wire [23:0] sample_div;
	reg  [11:0] sample = 12'd0;
	reg  [2:0]  sample_ch = 3'd0;
	reg         valid = 1'b0;

	`include "avalon.vh"

	ltc2308_regs #(.MIN_DIV(134), .RST_DIV(5000)) dut (
		.clk        (clk),
		.rst_n      (rst_n),
		.address    (av_address),
		.read       (av_read),
		.write      (av_write),
		.writedata  (av_writedata),
		.readdata   (av_readdata),
		.irq        (irq),
		.run        (run),
		.sample_div (sample_div),
		.sample     (sample),
		.sample_ch  (sample_ch),
		.valid      (valid)
	);

	// The controller's output: one valid pulse carrying a sample.
	task push(input [2:0] ch, input [11:0] value);
		begin
			@(negedge clk);
			sample    = value;
			sample_ch = ch;
			valid     = 1'b1;
			@(negedge clk);
			valid     = 1'b0;
		end
	endtask

	task expect_reg(input [7:0] offset, input [31:0] want, input [8*48-1:0] what);
		reg [31:0] got;
		begin
			bus_read(offset, got);
			if (got !== want) begin
				`CHECK(0, what)
				$display("     reg 0x%02x = 0x%08x, expected 0x%08x", offset, got, want);
			end
		end
	endtask

	integer a;
	initial begin
		repeat (3) @(posedge clk);
		rst_n = 1'b1;

		// Reset values.
		expect_reg(8'h00, 32'h2308_0100, "ID");
		expect_reg(8'h04, 32'h1, "CTRL reset: RUN=1, IRQ_EN=0");
		expect_reg(8'h08, 32'h0, "STATUS reset");
		expect_reg(8'h0C, 32'd5000, "DIV reset");
		`CHECK(run === 1'b1 && sample_div === 24'd5000, "conduit reset values")
		`CHECK(irq === 1'b0, "irq at reset")

		// CTRL and DIV.
		bus_write(8'h04, 32'h0);
		expect_reg(8'h04, 32'h0, "CTRL write 0");
		`CHECK(run === 1'b0, "run follows CTRL.RUN")
		bus_write(8'h04, 32'h3);
		expect_reg(8'h04, 32'h3, "CTRL write 3");
		bus_write(8'h04, 32'h1);
		bus_write(8'h0C, 32'd250);
		expect_reg(8'h0C, 32'd250, "DIV write 250");
		`CHECK(sample_div === 24'd250, "sample_div follows DIV")
		bus_write(8'h0C, 32'd10);
		expect_reg(8'h0C, 32'd134, "DIV below MIN_DIV is clamped");
		bus_write(8'h0C, 32'hFF_FF_FFFF);
		expect_reg(8'h0C, 32'h00_FF_FFFF, "DIV keeps 24 bits");
		bus_write(8'h0C, 32'd5000);

		// A sample sets DRDY and lands in DATA0.
		push(3'd0, 12'd1234);
		expect_reg(8'h10, 32'd1234, "DATA0 after a sample");
		expect_reg(8'h08, 32'h1, "DRDY after a sample");
		`CHECK(irq === 1'b0, "irq with IRQ_EN = 0")

		// IRQ_EN turns the level on; clearing DRDY turns it off.
		bus_write(8'h04, 32'h3);
		@(posedge clk) #1;
		`CHECK(irq === 1'b1, "irq = DRDY & IRQ_EN")
		bus_write(8'h08, 32'h0);		// writing 0 changes nothing
		expect_reg(8'h08, 32'h1, "STATUS write 0 cleared a bit");
		bus_write(8'h08, 32'h1);
		expect_reg(8'h08, 32'h0, "DRDY not cleared by writing 1");
		`CHECK(irq === 1'b0, "irq still high after clearing DRDY")

		// Other channels don't touch DATA0 or DRDY.
		push(3'd5, 12'd4000);
		expect_reg(8'h10, 32'd1234, "DATA0 changed by channel 5");
		expect_reg(8'h08, 32'h0, "DRDY set by channel 5");

		// Two samples without a clear: OVR.
		push(3'd0, 12'd10);
		push(3'd0, 12'd20);
		expect_reg(8'h10, 32'd20, "DATA0 holds the newest sample");
		expect_reg(8'h08, 32'h3, "OVR after a missed sample");
		bus_write(8'h08, 32'h2);
		expect_reg(8'h08, 32'h1, "OVR clear left DRDY alone?");
		bus_write(8'h08, 32'h1);

		// Set wins over clear on the same edge.
		@(negedge clk);
		av_address = 4'h2; av_writedata = 32'h1; av_write = 1'b1;
		sample = 12'd77; sample_ch = 3'd0; valid = 1'b1;
		@(negedge clk);
		av_write = 1'b0; valid = 1'b0;
		expect_reg(8'h08, 32'h1, "a sample on the clear edge was lost");
		expect_reg(8'h10, 32'd77, "DATA0 on the clear edge");

		// Reserved addresses read 0.
		for (a = 8'h14; a < 8'h40; a = a + 4)
			expect_reg(a[7:0], 32'h0, "reserved register not 0");

		sim_finish;
	end

	initial begin
		#100_000;
		`CHECK(0, "timeout")
		sim_finish;
	end
endmodule
