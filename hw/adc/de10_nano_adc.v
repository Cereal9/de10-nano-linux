// SPDX-License-Identifier: GPL-2.0-only
// Top level of the adc design (milestone B step 3): hw/base plus the LTC2308
// controller and an LED bar graph, the first test of the ADC on the board.
//
//   SW0 up:   LED[7:0] show ADC_IN0 as a bar, 0.512 V per LED
//             (0 V: all off, >= 3.84 V: all 8 on)
//   SW0 down: LED[7:0] belong to led_pio, exactly as in hw/base
//
// The ADC samples ADC_IN0 at 10 kHz all the time; SW0 only picks what the
// LEDs show. Everything is on FPGA_CLK1_50.
//
//   FPGA_CLK1_50 ─┬─> reset_sync ──rst_n──┐
//                 │                       v
//   ADC pins <────┼──────────────> ltc2308_ctrl ──sample, valid──> bar_graph ──bar──┐
//                 │                                                                 v
//                 └─> soc_system (HPS, PIOs) ──led_pio─────────────────────────> SW0 mux ──> LED
//
// The HPS_DDR3_* pins are dedicated HPS pins, as in hw/base.
module de10_nano_adc (
	input  wire        FPGA_CLK1_50,
	input  wire [1:0]  KEY,          // push buttons, low when pressed
	input  wire [3:0]  SW,           // slide switches
	output wire [7:0]  LED,

	// LTC2308 ADC (DE10-Nano manual Table 3-12)
	output wire        ADC_CONVST,
	output wire        ADC_SCK,
	output wire        ADC_SDI,
	input  wire        ADC_SDO,

	output wire [14:0] HPS_DDR3_ADDR,
	output wire [2:0]  HPS_DDR3_BA,
	output wire        HPS_DDR3_CAS_N,
	output wire        HPS_DDR3_CK_N,
	output wire        HPS_DDR3_CK_P,
	output wire        HPS_DDR3_CKE,
	output wire        HPS_DDR3_CS_N,
	output wire [3:0]  HPS_DDR3_DM,
	inout  wire [31:0] HPS_DDR3_DQ,
	inout  wire [3:0]  HPS_DDR3_DQS_N,
	inout  wire [3:0]  HPS_DDR3_DQS_P,
	output wire        HPS_DDR3_ODT,
	output wire        HPS_DDR3_RAS_N,
	output wire        HPS_DDR3_RESET_N,
	input  wire        HPS_DDR3_RZQ,
	output wire        HPS_DDR3_WE_N
);
	wire        clk = FPGA_CLK1_50;
	wire        rst_n;			// power-on reset, released on a clk edge
	wire [7:0]  led_pio;			// LED register written by Linux
	wire [11:0] sample;
	wire [2:0]  sample_ch;
	wire        valid;
	wire [7:0]  bar;

	soc_system u0 (
		.clk_clk            (clk),
		.reset_reset_n      (1'b1),        // PIOs are reset by the HPS (h2f_reset)
		.led_export         (led_pio),
		.sw_export          (SW),
		.key_export         (KEY),

		.memory_mem_a       (HPS_DDR3_ADDR),
		.memory_mem_ba      (HPS_DDR3_BA),
		.memory_mem_ck      (HPS_DDR3_CK_P),
		.memory_mem_ck_n    (HPS_DDR3_CK_N),
		.memory_mem_cke     (HPS_DDR3_CKE),
		.memory_mem_cs_n    (HPS_DDR3_CS_N),
		.memory_mem_ras_n   (HPS_DDR3_RAS_N),
		.memory_mem_cas_n   (HPS_DDR3_CAS_N),
		.memory_mem_we_n    (HPS_DDR3_WE_N),
		.memory_mem_reset_n (HPS_DDR3_RESET_N),
		.memory_mem_dq      (HPS_DDR3_DQ),
		.memory_mem_dqs     (HPS_DDR3_DQS_P),
		.memory_mem_dqs_n   (HPS_DDR3_DQS_N),
		.memory_mem_odt     (HPS_DDR3_ODT),
		.memory_mem_dm      (HPS_DDR3_DM),
		.memory_oct_rzqin   (HPS_DDR3_RZQ)
	);

	// Power-on reset only: the registers start at 0 after configuration,
	// which holds the ADC logic in reset for 3 clocks.
	reset_sync #(.STAGES(3)) u_rst (
		.clk    (clk),
		.arst_n (1'b1),
		.rst_n  (rst_n)
	);

	ltc2308_ctrl #(
		.CLK_HZ     (50_000_000),
		.SAMPLE_DIV (5000)		// 10 kHz
	) u_adc (
		.clk        (clk),
		.rst_n      (rst_n),
		.enable     (1'b1),
		.channel    (3'd0),		// ADC_IN0, header pin 2
		.adc_convst (ADC_CONVST),
		.adc_sck    (ADC_SCK),
		.adc_sdi    (ADC_SDI),
		.adc_sdo    (ADC_SDO),
		.sample     (sample),
		.sample_ch  (sample_ch),
		.valid      (valid)
	);

	bar_graph #(.W(12)) u_bar (
		.clk   (clk),
		.rst_n (rst_n),
		.load  (valid),
		.value (sample),
		.led   (bar)
	);

	// SW0 is an asynchronous switch, but it only selects what drives the
	// LEDs (no register uses it), so a glitch while it moves is invisible.
	assign LED = SW[0] ? bar : led_pio;

	wire unused_ok = &{1'b0, sample_ch};	// only channel 0 is used here
endmodule
