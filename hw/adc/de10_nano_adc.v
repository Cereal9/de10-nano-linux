// SPDX-License-Identifier: GPL-2.0-only
// Top level of the adc design: hw/base plus the LTC2308 controller, its
// register block for Linux (milestone B step 4), an LED bar graph (step 3),
// and adc_stream, which keeps every sample in a FIFO and writes them into a
// ring buffer in DDR by DMA, through the FPGA-to-HPS bridge (milestone C),
// and the HDMI scope screen at 1280x720 (720p, F6): the live ADC_IN0
// waveform drawn by the FPGA over a graticule, its spectrum and a text
// layer (milestone F).
//
//   SW0 up:   LED[7:0] show ADC_IN0 as a bar, 0.512 V per LED
//             (0 V: all off, >= 3.84 V: all 8 on)
//   SW0 down: LED[7:0] belong to led_pio, exactly as in hw/base
//   SW[3:1]:  scope timebase, 2^SW[3:1] samples a screen column (1 to 128);
//             at the 10 kHz default one screen (1280 columns) is 128 ms
//             to 16.4 s
//
// The ADC samples ADC_IN0 from power-up at 10 kHz (CTRL.RUN and DIV reset
// to that), so the bar works with no software. Linux can change the rate or
// stop it through the registers; SW0 only picks what the LEDs show.
// Everything is on FPGA_CLK1_50 except the video, on its own pixel clock.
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
// Video (milestone F), on its own pixel clock. The scope screen (F3): the
// same sample stream goes to scope_capture, which keeps one screen of
// {max, min} columns, and scope_frame_buf carries them across to the
// pixel clock, where scope_render draws them (hw/ip/video/README.md):
//
//   50 MHz                                          │ pix_clk 74.25 MHz
//   sample, valid ─> scope_capture ─columns─> scope_frame_buf ─> scope_render ─> (text_render) ─> HDMI_TX_D/DE/HS/VS
//   SW[3:1] ─2 FFs─> ^ (timebase)                   │   ^ swap         ^ x, y, DE, syncs
//                                                   │   └──────── video_timing
//
// Text (F5) is drawn over that picture: Linux writes characters through
// hdmi_text (0xFF200100) into text_buf, and text_render puts them over
// scope_render's pixels on their way to the pins:
//
//   hdmi_text ─we, addr, data─> text_buf ─cell─> text_render ─> HDMI_TX_D/DE/HS/VS
//                                                 ^ scope_render's rgb, DE, syncs
//
// The spectrum (F4) takes the bottom half of the screen; the waveform fits
// the top half (scope_render with V_ACTIVE 360 at 720p). fft_stream's bins go to
// spec_mag, which turns each into a log level and writes whole frames into
// a second scope_frame_buf; spec_render draws them, and a multiplexer picks
// its pixel or scope_render's by row, as text_render's background:
//
//   fft_stream ─bins─> spec_mag ─levels─> scope_frame_buf ─> spec_render ─rgb, lower─┐
//                                         (512 x 8 bits)                             v
//                                                           scope_render ─rgb─> mux ─> text_render
//
//   FPGA_CLK1_50 ─> PLL ─> pix_clk ─┬─> video_timing, scope_render, spec_render, text_render, read sides
//                    │ locked       │
//                    └──> reset_sync ─pix_rst_n     DDIO, inverted ─> HDMI_TX_CLK
//
// The ADV7513 samples the pixel bus on the rising edge of HDMI_TX_CLK. The
// bus changes on pix_clk's rising edge, so HDMI_TX_CLK is pix_clk inverted
// (made by a DDIO output register, so it leaves the chip like the data):
// the chip samples in the middle of each pixel, half a period (6.7 ns at
// 74.25 MHz) from either change, against the 1 ns setup and 0.7 ns hold it
// needs.
// The ADV7513 is powered down until Linux sets it up (F2, driver
// adv7513-scope), so the screen stays dark until then.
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

	// ADV7513 HDMI transmitter, pixel side (DE10-Nano manual Table 3-13)
	output wire        HDMI_TX_CLK,
	output wire [23:0] HDMI_TX_D,    // {R, G, B}
	output wire        HDMI_TX_DE,
	output wire        HDMI_TX_HS,
	output wire        HDMI_TX_VS,
	// ADV7513 control side: I2C to its registers, and its interrupt
	inout  wire        HDMI_I2C_SCL,
	inout  wire        HDMI_I2C_SDA,
	input  wire        HDMI_TX_INT,  // open drain, low = interrupt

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
	wire        i2c_sda_in, i2c_scl_in, i2c_sda_oe, i2c_scl_oe;
	reg  [1:0]  int_sync = 2'b00;		// HDMI_TX_INT, two flip-flops
	reg  [2:0]  tbase_s0 = 3'd0;		// SW[3:1], two flip-flops
	reg  [2:0]  tbase_s1 = 3'd0;
	wire        txt_we, txt_en;		// text layer (F5)
	wire [12:0] txt_waddr, txt_raddr;	// 160 x 45 cells (F6)
	wire [9:0]  txt_wdata, txt_rdata;
	wire        fft_en, fft_window, fft_pattern, fft_fir;	// FFT (E3)
	wire [31:0] fft_frames, fft_check, fft_dropped;
	wire [15:0] fft_cycles;
	wire        fft_bin_valid;			// the spectrum, to fft_regs' DMA (E4) and spec_mag (F4)
	wire [8:0]  fft_bin;
	wire [23:0] fft_re, fft_im;
	wire        hdmi_int = int_sync[1];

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

		// HDMI control (milestone F2): I2C to the ADV7513, and its INT
		.hdmi_i2c_sda_in    (i2c_sda_in),
		.hdmi_i2c_scl_in    (i2c_scl_in),
		.hdmi_i2c_sda_oe    (i2c_sda_oe),
		.hdmi_i2c_scl_oe    (i2c_scl_oe),
		.hdmi_int_export    (hdmi_int),

		// Text layer registers (milestone F5): writes into text_buf
		.text_buf_we        (txt_we),
		.text_buf_waddr     (txt_waddr),
		.text_buf_wdata     (txt_wdata),
		.text_enable        (txt_en),

		// FFT registers (milestone E3): control out, status in
		.fft_en             (fft_en),
		.fft_window         (fft_window),
		.fft_pattern        (fft_pattern),
		.fft_fir            (fft_fir),
		.fft_frames         (fft_frames),
		.fft_cycles         (fft_cycles),
		.fft_check          (fft_check),
		.fft_dropped        (fft_dropped),
		.fft_bin_valid      (fft_bin_valid),
		.fft_bin            (fft_bin),
		.fft_re             (fft_re),
		.fft_im             (fft_im),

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

	// --- HDMI control (milestone F2) ----------------------------------------

	// I2C is open drain: the core never drives a 1. When it wants a 0 it
	// turns the pin's output on (oe = 1) with a 0 on it; otherwise the pin
	// floats and the pull-up resistors make it 1. The core reads the pins
	// back, which is how it sees the ADV7513's ACK and data, and its own
	// SCL (so a slave holding SCL low would stretch the clock).
	assign HDMI_I2C_SDA = i2c_sda_oe ? 1'b0 : 1'bz;
	assign HDMI_I2C_SCL = i2c_scl_oe ? 1'b0 : 1'bz;
	assign i2c_sda_in   = HDMI_I2C_SDA;
	assign i2c_scl_in   = HDMI_I2C_SCL;

	// INT is low while the ADV7513 has an interrupt pending. It comes from
	// outside the clock domain, so two flip-flops take it in before the
	// PIO sees it, inverted so that 1 means "interrupt" (a level-high
	// interrupt is what the PIO and gpio-altera handle).
	always @(posedge clk)
		int_sync <= {int_sync[0], ~HDMI_TX_INT};

	// --- Video -------------------------------------------------------------

	// Pixel clock: 74.25 MHz from 50 MHz for 1280x720 at 60 Hz (F6;
	// 25.175 MHz for 640x480 before). Fractional PLL: 74.25 = 50 x 1.485.
	wire pix_clk, pix_locked, pix_rst_n;

	altera_pll #(
		.fractional_vco_multiplier ("true"),
		.reference_clock_frequency ("50.0 MHz"),
		.operation_mode            ("direct"),
		.number_of_clocks          (1),
		.output_clock_frequency0   ("74.250000 MHz"),
		.phase_shift0              ("0 ps"),
		.duty_cycle0               (50),
		.pll_type                  ("General"),
		.pll_subtype               ("General")
	) u_pix_pll (
		.refclk   (clk),
		.rst      (1'b0),
		.outclk   (pix_clk),
		.locked   (pix_locked),
		.fboutclk (),
		.fbclk    (1'b0)
	);

	// Held in reset until the PLL has locked, released on a pix_clk edge.
	reset_sync #(.STAGES(3)) u_pix_rst (
		.clk    (pix_clk),
		.arst_n (pix_locked),
		.rst_n  (pix_rst_n)
	);

	wire [11:0] vx, vy;
	wire        v_de, v_hs, v_vs;

	// 1280x720 at 60 Hz, CEA-861 VIC 4: 1650 clocks a line, 750 lines,
	// both syncs positive (F6).
	video_timing #(
		.H_ACTIVE (1280), .H_FP (110), .H_SYNC (40), .H_BP (220),
		.V_ACTIVE (720),  .V_FP (5),   .V_SYNC (5),  .V_BP (20),
		.HS_POS   (1'b1), .VS_POS (1'b1)
	) u_timing (
		.clk         (pix_clk),
		.rst_n       (pix_rst_n),
		.x           (vx),
		.y           (vy),
		.de          (v_de),
		.hsync       (v_hs),
		.vsync       (v_vs),
		.frame_start ()
	);

	// --- Scope screen (milestone F3) ----------------------------------------

	// Timebase switches: asynchronous, so two flip-flops before use. A
	// switch caught mid-move gives one odd value for one sweep at most
	// (scope_capture takes shift once a sweep).
	always @(posedge clk) begin
		tbase_s0 <= SW[3:1];
		tbase_s1 <= tbase_s0;
	end

	wire        col_we, sweep_done, buf_ready;
	wire [10:0] col_w, col_r;		// 1280 columns (F6)
	wire [23:0] col_wdata, col_rdata;

	scope_capture #(.COLS(1280), .CW(11)) u_capture (	// trigger: rising through 2048
		.clk        (clk),
		.rst_n      (rst_n),
		.sample     (sample),
		.valid      (valid),
		.shift      (tbase_s1),
		.ready      (buf_ready),
		.wr_en      (col_we),
		.wr_col     (col_w),
		.wr_data    (col_wdata),
		.sweep_done (sweep_done)
	);

	// Banks swap on the first line of vertical blanking, after the last
	// visible pixel has been read.
	scope_frame_buf #(.CW(11)) u_frame (
		.wclk   (clk),
		.wrst_n (rst_n),
		.we     (col_we),
		.waddr  (col_w),
		.wdata  (col_wdata),
		.done   (sweep_done),
		.ready  (buf_ready),
		.rclk   (pix_clk),
		.rrst_n (pix_rst_n),
		.raddr  (col_r),
		.rdata  (col_rdata),
		.swap   (vy == 12'd720 && vx == 12'd0)
	);

	wire [23:0] scope_rgb;
	wire        scope_de, scope_hs, scope_vs;

	// The top half: 1280 x 360 (F4, F6).
	scope_render #(.H_ACTIVE(1280), .V_ACTIVE(360), .CW(11)) u_render (
		.clk      (pix_clk),
		.rst_n    (pix_rst_n),
		.x        (vx),
		.y        (vy),
		.de_in    (v_de),
		.hsync_in (v_hs),
		.vsync_in (v_vs),
		.rd_addr  (col_r),
		.rd_data  (col_rdata),
		.rgb      (scope_rgb),
		.de       (scope_de),
		.hsync    (scope_hs),
		.vsync    (scope_vs)
	);

	// --- FFT (milestones E3, E4) ---------------------------------------------

	// 1024-point FFT on the same samples as the scope, controlled and
	// watched through fft_regs (0xFF200140). The bins go back to fft_regs,
	// whose DMA writes the frames Linux wants into a ring in DDR (E4).
	fft_stream u_fft (
		.clk       (clk),
		.rst_n     (rst_n),
		.en        (fft_en),
		.window    (fft_window),
		.pattern   (fft_pattern),
		.fir       (fft_fir),
		.valid     (valid),
		.sample    (sample),
		.frames    (fft_frames),
		.cycles    (fft_cycles),
		.check     (fft_check),
		.dropped   (fft_dropped),
		.bin_valid (fft_bin_valid),
		.bin       (fft_bin),
		.re        (fft_re),
		.im        (fft_im)
	);

	// --- Spectrum screen (milestone F4) -----------------------------------

	// Every FFT frame's bins as log levels; a whole frame goes into the
	// back bank whenever it is free, so the screen shows the newest whole
	// spectrum each video frame. No Linux in the path: the window and FIR
	// are whatever fft_regs' CTRL says (Hann, no FIR from reset).
	wire       lvl_we, spec_done, spec_ready;
	wire [8:0] lvl_w, lvl_r;
	wire [7:0] lvl_wdata, lvl_rdata;

	spec_mag u_spec_mag (
		.clk      (clk),
		.rst_n    (rst_n),
		.in_valid (fft_bin_valid),
		.in_bin   (fft_bin),
		.re       (fft_re),
		.im       (fft_im),
		.ready    (spec_ready),
		.wr_en    (lvl_we),
		.wr_addr  (lvl_w),
		.wr_data  (lvl_wdata),
		.done     (spec_done)
	);

	scope_frame_buf #(.CW(9), .DW(8)) u_spec_frame (	// swaps with the scope's
		.wclk   (clk),
		.wrst_n (rst_n),
		.we     (lvl_we),
		.waddr  (lvl_w),
		.wdata  (lvl_wdata),
		.done   (spec_done),
		.ready  (spec_ready),
		.rclk   (pix_clk),
		.rrst_n (pix_rst_n),
		.raddr  (lvl_r),
		.rdata  (lvl_rdata),
		.swap   (vy == 12'd720 && vx == 12'd0)
	);

	wire [23:0] spec_rgb;
	wire        spec_lower;

	// The bottom half, rows 360 to 719: bins 2 columns wide from x = 128,
	// 3 rows a dB (F6).
	spec_render #(
		.Y0 (360), .ROWS (360), .X0 (128), .CS (1), .RQ (9)
	) u_spec (
		.clk     (pix_clk),
		.rst_n   (pix_rst_n),
		.x       (vx),
		.y       (vy),
		.rd_addr (lvl_r),
		.rd_data (lvl_rdata),
		.rgb     (spec_rgb),
		.lower   (spec_lower)
	);

	// Both renderers are three clocks behind video_timing, so their pixels
	// meet in step; DE and the syncs come from scope_render.
	wire [23:0] screen_rgb = spec_lower ? spec_rgb : scope_rgb;

	// --- Text layer (milestone F5) ----------------------------------------

	// 80 x 30 cells of {colour, character}, written by Linux through
	// hdmi_text (0xFF200100) on the 50 MHz clock, read on the pixel clock.
	text_buf #(.AW(13)) u_text_buf (
		.wclk  (clk),
		.we    (txt_we),
		.waddr (txt_waddr),
		.wdata (txt_wdata),
		.rclk  (pix_clk),
		.raddr (txt_raddr),
		.rdata (txt_rdata)
	);

	// Draws the characters over scope_render's picture (text wins, the
	// rest of each cell is the scope). One more stage: video_timing to
	// the pins is four clocks. Its output registers drive the pins
	// directly (FAST_OUTPUT_REGISTER in the .qsf puts them in the I/O
	// cells).
	text_render #(.COLS(160), .AW(13)) u_text (
		.clk      (pix_clk),
		.rst_n    (pix_rst_n),
		.enable   (txt_en),
		.x        (vx),
		.y        (vy),
		.de_in    (v_de),
		.buf_addr (txt_raddr),
		.buf_data (txt_rdata),
		.bg_rgb   (screen_rgb),
		.bg_de    (scope_de),
		.bg_hsync (scope_hs),
		.bg_vsync (scope_vs),
		.rgb      (HDMI_TX_D),
		.de       (HDMI_TX_DE),
		.hsync    (HDMI_TX_HS),
		.vsync    (HDMI_TX_VS)
	);

	// HDMI_TX_CLK = pix_clk inverted: 0 in the first half of each pixel,
	// 1 in the second, so its rising edge is mid-pixel.
	altddio_out #(
		.width                  (1),
		.intended_device_family ("Cyclone V")
	) u_tx_clk (
		.outclock   (pix_clk),
		.datain_h   (1'b0),
		.datain_l   (1'b1),
		.dataout    (HDMI_TX_CLK),
		.aclr       (1'b0),
		.aset       (1'b0),
		.oe         (1'b1),
		.outclocken (1'b1),
		.sclr       (1'b0),
		.sset       (1'b0),
		.oe_out     ()
	);

endmodule
