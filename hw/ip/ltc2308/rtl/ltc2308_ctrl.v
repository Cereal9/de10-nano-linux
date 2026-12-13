// SPDX-License-Identifier: GPL-2.0-only
// ltc2308_ctrl: LTC2308 ADC controller, top level (milestone B step 2).
//
// Structural only: this file instantiates the blocks and connects them with
// wires. All logic lives in the blocks, each with its own testbench.
//
//                        ┌────────────┐
//   enable ─────────────>│  tick_gen  │── tick ──┐
//                        └────────────┘          │
//                        ┌────────────┐          v
//   enable, channel ────>│ltc2308_fsm │<── sck_fall ──────────┐
//                        │ (sequencer)│── adc_convst ─────────────────> CONVST pin
//                        │            │── sck_run ──>┌─────────┐        │
//                        │            │              │ sck_gen │── sck ────> SCK pin
//                        │            │              └─────────┘        │
//                        │            │                 rise │   fall ──┘
//                        │            │── word_load,         │      │
//                        │            │   cfg_word ──>┌──────┼──────v─┐
//                        │            │               │   piso_reg    │── SDI pin
//                        │            │               └──────┼────────┘
//                        │            │                      v
//   SDO pin ─────────────┼────────────┼──────────────>┌──────────────┐
//                        │            │               │   sipo_reg   │── data[11:0]
//                        │            │               └──────────────┘        │
//                        │            │── publish, ch_conv ──>┌──────────┐<──┘
//                        └────────────┘                       │ hold_reg │──> sample,
//                                                             └──────────┘    sample_ch,
//                                                                             valid
//
// What each block does, in one line:
//   tick_gen    sample-rate timer: one tick every SAMPLE_DIV cycles
//   ltc2308_fsm when to pulse CONVST, wait, clock 12 bits, publish
//   sck_gen     makes SCK (clk/4) and the rise/fall enables
//   piso_reg    sends the 6-bit channel word on SDI, MSB first, on SCK falls
//   sipo_reg    collects 12 SDO bits, MSB first, on SCK rises
//   hold_reg    holds the last result and pulses valid
//
// SPI timing (mode 0): the chip samples SDI and we sample SDO on SCK rising
// edges; both sides change their output on falling edges. Everything runs on
// the single clk; SCK is a data signal (see sck_gen.v).
//
// Tested by hw/ip/ltc2308/tb/tb_ltc2308_ctrl.v against the LTC2308 model.
`timescale 1ns / 1ps
`default_nettype none

module ltc2308_ctrl #(
	parameter integer CLK_HZ     = 50_000_000,
	// Cycles from one CONVST to the next. 5000 = 10 kHz at 50 MHz. Must be
	// at least FRAME_CYCLES (below), or frames would overlap.
	parameter integer SAMPLE_DIV = 5000
) (
	input  wire        clk,
	input  wire        rst_n,		// synchronous reset, active low

	// Control
	input  wire        enable,		// 1: sample continuously
	input  wire [2:0]  channel,		// ADC_IN0..7 to convert next

	// ADC pins (DE10-Nano manual Table 3-12)
	output wire        adc_convst,
	output wire        adc_sck,
	output wire        adc_sdi,
	input  wire        adc_sdo,

	// Result: one-cycle pulse on `valid`, with the sample and the channel it
	// came from. Both hold their value until the next valid.
	output wire [11:0] sample,
	output wire [2:0]  sample_ch,
	output wire        valid
);
	localparam integer SCK_HALF = 2;	// SCK = clk / 4 = 12.5 MHz

	// ---- Wires between the blocks ---------------------------------------
	wire        tick;			// tick_gen -> fsm
	wire        sck_run;		// fsm -> sck_gen
	wire        sck_rise, sck_fall;	// sck_gen -> shift registers, fsm
	wire        word_load;		// fsm -> piso_reg
	wire [5:0]  cfg_word;		// fsm -> piso_reg
	wire [11:0] sdo_data;		// sipo_reg -> hold_reg
	wire        publish;		// fsm -> hold_reg
	wire [2:0]  ch_conv;		// fsm -> hold_reg

	tick_gen #(.DIV(SAMPLE_DIV)) u_tick (
		.clk    (clk),
		.rst_n  (rst_n),
		.enable (enable),
		.tick   (tick)
	);

	ltc2308_fsm #(.CLK_HZ(CLK_HZ)) u_fsm (
		.clk        (clk),
		.rst_n      (rst_n),
		.enable     (enable),
		.channel    (channel),
		.tick       (tick),
		.sck_fall   (sck_fall),
		.adc_convst (adc_convst),
		.sck_run    (sck_run),
		.word_load  (word_load),
		.cfg_word   (cfg_word),
		.publish    (publish),
		.ch_conv    (ch_conv)
	);

	sck_gen #(.HALF(SCK_HALF)) u_sck (
		.clk   (clk),
		.rst_n (rst_n),
		.run   (sck_run),
		.sck   (adc_sck),
		.rise  (sck_rise),
		.fall  (sck_fall)
	);

	// SDI: the chip samples on SCK rising edges, so change it on falls.
	piso_reg #(.W(6)) u_sdi (
		.clk      (clk),
		.rst_n    (rst_n),
		.load     (word_load),
		.d        (cfg_word),
		.shift_en (sck_fall),
		.dout     (adc_sdi)
	);

	// SDO: the chip changes it after SCK falls (valid <= 12.5 ns, tdDO),
	// so take it on the clk edge where SCK rises, 40 ns later.
	sipo_reg #(.W(12)) u_sdo (
		.clk      (clk),
		.rst_n    (rst_n),
		.shift_en (sck_rise),
		.din      (adc_sdo),
		.q        (sdo_data)
	);

	hold_reg #(.W(15)) u_out (
		.clk   (clk),
		.rst_n (rst_n),
		.load  (publish),
		.d     ({ch_conv, sdo_data}),
		.q     ({sample_ch, sample}),
		.valid (valid)
	);

	// ---- Build-time check (simulation only) -------------------------------
	// One frame: CONVST + conversion + 12 SCK periods + a few cycles of slack.
	localparam integer NS_PER_CLK   = 1_000_000_000 / CLK_HZ;
	localparam integer FRAME_CYCLES = (1600 + NS_PER_CLK - 1) / NS_PER_CLK + 2
					  + 12 * 2 * SCK_HALF + 4;
	// synthesis translate_off
	initial begin
		if (SAMPLE_DIV < FRAME_CYCLES) begin
			$display("FAIL: ltc2308_ctrl SAMPLE_DIV %0d < frame length %0d cycles",
				 SAMPLE_DIV, FRAME_CYCLES);
			$finish;
		end
	end
	// synthesis translate_on
endmodule

`default_nettype wire
