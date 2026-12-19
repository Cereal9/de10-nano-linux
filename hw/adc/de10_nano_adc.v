// SPDX-License-Identifier: GPL-2.0-only
// Top level of the adc design: hw/base plus the LTC2308 controller, its
// register block for Linux (milestone B step 4), an LED bar graph (step 3),
// and adc_stream, which keeps every sample in a FIFO and writes them into a
// ring buffer in DDR by DMA, through the FPGA-to-HPS bridge (milestone C).
//
//   SW0 up:   LED[7:0] show ADC_IN0 as a bar, 0.512 V per LED
//             (0 V: all off, >= 3.84 V: all 8 on)
//   SW0 down: LED[7:0] belong to led_pio, exactly as in hw/base
//
// The ADC samples ADC_IN0 from power-up at 10 kHz (CTRL.RUN and DIV reset
// to that), so the bar works with no software. Linux can change the rate or
// stop it through the registers; SW0 only picks what the LEDs show.
// Everything is on FPGA_CLK1_50.
//
//   FPGA_CLK1_50 ─┬─> reset_sync ──rst_n──┐
//                 │                       v
//   ADC pins <────┼──────────────> ltc2308_ctrl ──sample, valid──┬──> bar_graph ──bar──┐
//                 │                   ^ run, sample_div          │                     │
//                 │                   │                          v                     │
//                 └─> soc_system: HPS, PIOs, adc_regs (0xFF200040, IRQ 0),             │
//                          │        adc_stream (0xFF200080, IRQ 1) <── sample, valid  │
//                          │ led_pio                                                   v
//                          └──────────────────────────────────────────────────────> SW0 mux ──> LED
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
	wire        adc_run;			// CTRL.RUN, from adc_regs
	wire [23:0] adc_div;			// DIV, from adc_regs
	wire [7:0]  bar;

	soc_system u0 (
		.clk_clk            (clk),
		.reset_reset_n      (1'b1),        // PIOs are reset by the HPS (h2f_reset)
		.led_export         (led_pio),
		.sw_export          (SW),
		.key_export         (KEY),

		// adc_regs conduit: registers out, results in
		.adc_run            (adc_run),
		.adc_sample_div     (adc_div),
		.adc_sample         (sample),
		.adc_sample_ch      (sample_ch),
		.adc_valid          (valid),

		// adc_stream conduit: the same results, every one kept
		.stream_sample      (sample),
		.stream_sample_ch   (sample_ch),
		.stream_valid       (valid),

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
		.CLK_HZ     (50_000_000)
	) u_adc (
		.clk        (clk),
		.rst_n      (rst_n),
		.enable     (adc_run),
		.channel    (3'd0),		// ADC_IN0, header pin 2
		.sample_div (adc_div),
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

endmodule
