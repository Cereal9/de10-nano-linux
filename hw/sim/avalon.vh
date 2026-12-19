// SPDX-License-Identifier: GPL-2.0-only
// Avalon-MM master tasks for testbenches: a stand-in for the HPS's
// lightweight bridge. `include "avalon.vh" inside the testbench module,
// after declaring these signals, which connect to the slave under test:
//
//   reg  [3:0]  av_address;		// word address
//   reg         av_read, av_write;
//   reg  [31:0] av_writedata;
//   wire [31:0] av_readdata;
//   reg         clk;
//
// The slave's read latency is 1 unless the testbench defines
// AV_READ_LATENCY first (adc_stream uses 2):
//
//   `define AV_READ_LATENCY 2
//   `include "avalon.vh"
//
//   bus_write(offset, value);		// offset in bytes, like the driver
//   bus_read(offset, value);		// value: a reg [31:0] to read into
//
// Each access drives the bus for one clock after a falling edge (so the
// slave samples stable signals on the rising edge), as the bridge does:
// one cycle, no waitrequest.

`ifndef AV_READ_LATENCY
`define AV_READ_LATENCY 1
`endif

task bus_write(input [7:0] offset, input [31:0] value);
	begin
		@(negedge clk);
		av_address   = offset[5:2];
		av_writedata = value;
		av_write     = 1'b1;
		@(negedge clk);
		av_write     = 1'b0;
	end
endtask

task bus_read(input [7:0] offset, output [31:0] value);
	begin
		@(negedge clk);
		av_address = offset[5:2];
		av_read    = 1'b1;
		@(negedge clk);			// the slave saw read on the rising edge
		av_read    = 1'b0;
		repeat (`AV_READ_LATENCY - 1)
			@(negedge clk);		// one more edge per extra cycle of latency
		value      = av_readdata;
	end
endtask
