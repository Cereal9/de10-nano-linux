// SPDX-License-Identifier: GPL-2.0-only
// ltc2308_regs: the ADC's register block, as Linux sees it (milestone B
// step 4). An Avalon-MM slave behind the lightweight HPS-to-FPGA bridge,
// plus the interrupt line to the HPS.
//
// It doesn't talk to the ADC chip. It sits between the bus and
// ltc2308_ctrl: software writes CTRL and DIV, which drive the controller's
// `enable` and `sample_div` inputs, and every `valid` from the controller
// lands in DATA0 and sets STATUS.DRDY.
//
//   Linux ── LW bridge ── Avalon-MM ──>┌──────────────┐── run, sample_div ──> ltc2308_ctrl
//                                       │ ltc2308_regs │<── sample, sample_ch, valid ──┘
//   GIC SPI 40 <──────────────── irq ───└──────────────┘
//
// Register map (byte offsets; 32-bit registers, 32-bit accesses only):
//
//   0x00 ID      RO  0x2308_0100: part 2308, version 1.0 (major.minor bytes)
//   0x04 CTRL    RW  [0] RUN     1: the ADC samples continuously (reset: 1,
//                                so the LED bar works with no software)
//                    [1] IRQ_EN  1: STATUS.DRDY raises the interrupt (reset: 0)
//   0x08 STATUS  W1C [0] DRDY    a new sample is in DATA0
//                    [1] OVR     a sample arrived while DRDY was still set
//                                (software missed one)
//                    Write 1 to a bit to clear it; writing 0 leaves it.
//   0x0C DIV     RW  [23:0] sample period in clk cycles (reset: 5000 =
//                    10 kHz at 50 MHz). Writes below MIN_DIV are raised to
//                    MIN_DIV; read back to see the value in use.
//   0x10 DATA0   RO  [11:0] latest ADC_IN0 sample, 1 mV per LSB
//   0x14-0x2C        DATA1-DATA7: reserved for the other channels, read 0
//   0x30-0x3C        reserved, read 0
//
// irq = DRDY & IRQ_EN, a level: it stays high until software clears DRDY
// (or IRQ_EN). Level, not a pulse, so the GIC can't miss it.
//
// Hardware: a handful of D flip-flops (CTRL, STATUS, DIV, DATA0), each
// with a load enable decoded from the address; a read mux that picks one
// register by address into the registered `readdata` (read latency 1 in
// ltc2308_regs_hw.tcl). Bus timing, one clk per row:
//
//   clk        _/‾\_/‾\_/‾\_/‾\_
//   address    =X A X=========     (from the bridge)
//   read       _/‾‾‾\_________
//   readdata   =====X D(A) X===    one cycle later (read latency 1)
//   write      _____/‾‾‾\_____     writedata taken on this edge
//
// No waitrequest: every access takes exactly one cycle.
`timescale 1ns / 1ps
`default_nettype none

module ltc2308_regs #(
	// Shortest sample period: one full ADC frame, see ltc2308_ctrl.v.
	parameter integer MIN_DIV = 134,
	parameter integer RST_DIV = 5000	// 10 kHz with the 50 MHz clk
) (
	input  wire        clk,
	input  wire        rst_n,		// synchronous reset, active low

	// Avalon-MM slave (word addresses: address 1 = byte offset 0x04)
	input  wire [3:0]  address,
	input  wire        read,
	input  wire        write,
	input  wire [31:0] writedata,
	output reg  [31:0] readdata,

	// Interrupt to the HPS (f2h_irq0[0])
	output wire        irq,

	// To and from ltc2308_ctrl (exported conduit)
	output wire        run,
	output wire [23:0] sample_div,
	input  wire [11:0] sample,
	input  wire [2:0]  sample_ch,
	input  wire        valid
);
	// ---- Constants --------------------------------------------------------
	localparam [31:0] ID = 32'h2308_0100;

	localparam [3:0] A_ID     = 4'h0,	// 0x00
			 A_CTRL   = 4'h1,	// 0x04
			 A_STATUS = 4'h2,	// 0x08
			 A_DIV    = 4'h3,	// 0x0C
			 A_DATA0  = 4'h4;	// 0x10

	localparam [23:0] MIN_DIV_W = MIN_DIV[23:0];
	localparam [23:0] RST_DIV_W = RST_DIV[23:0];

	// ---- Registers --------------------------------------------------------
	reg        ctrl_run;
	reg        ctrl_irq_en;
	reg        drdy;
	reg        ovr;
	reg [23:0] div;
	reg [11:0] data0;

	// Write strobes: one per register, from the address decoder.
	wire wr_ctrl   = write && (address == A_CTRL);
	wire wr_status = write && (address == A_STATUS);
	wire wr_div    = write && (address == A_DIV);

	// A new ADC_IN0 result from the controller.
	wire new_sample = valid && (sample_ch == 3'd0);

	always @(posedge clk) begin
		if (!rst_n) begin
			ctrl_run    <= 1'b1;
			ctrl_irq_en <= 1'b0;
			drdy        <= 1'b0;
			ovr         <= 1'b0;
			div         <= RST_DIV_W;
			data0       <= 12'd0;
		end else begin
			if (wr_ctrl) begin
				ctrl_run    <= writedata[0];
				ctrl_irq_en <= writedata[1];
			end

			// DIV: clamp too-small values (a comparator and a mux).
			if (wr_div)
				div <= (writedata[23:0] < MIN_DIV_W) ? MIN_DIV_W : writedata[23:0];

			if (new_sample)
				data0 <= sample;

			// STATUS bits: set by hardware, cleared by writing 1. If both
			// happen on the same edge, the set wins, so a sample that
			// arrives just as software clears the old one isn't lost.
			if (new_sample) begin
				drdy <= 1'b1;
				ovr  <= ovr | drdy;	// previous one never cleared
			end else if (wr_status) begin
				if (writedata[0]) drdy <= 1'b0;
				if (writedata[1]) ovr  <= 1'b0;
			end
		end
	end

	// ---- Read mux (registered: read latency 1) -----------------------------
	always @(posedge clk) begin
		if (!rst_n) begin
			readdata <= 32'd0;
		end else if (read) begin
			case (address)
			A_ID:     readdata <= ID;
			A_CTRL:   readdata <= {30'd0, ctrl_irq_en, ctrl_run};
			A_STATUS: readdata <= {30'd0, ovr, drdy};
			A_DIV:    readdata <= {8'd0, div};
			A_DATA0:  readdata <= {20'd0, data0};
			default:  readdata <= 32'd0;	// reserved
			endcase
		end
	end

	// ---- Outputs ----------------------------------------------------------
	assign irq        = drdy & ctrl_irq_en;
	assign run        = ctrl_run;
	assign sample_div = div;

	// Bits 31:24 of writedata are unused by every register.
	wire unused_ok = &{1'b0, writedata[31:24]};
endmodule

`default_nettype wire
