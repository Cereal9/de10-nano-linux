// SPDX-License-Identifier: GPL-2.0-only
// Testbench for the scope screen with the text layer, as the top level
// will wire it (milestone F5):
//
//   bus tasks ─> text_regs ─> text_buf ──────────────┐   (50 MHz | pixel clock)
//                                                    v
//   video_timing ─┬─> scope_render ─rgb, syncs─> text_render ─> picture
//                 └──────────────────────────────────^
//   column model ─> scope_render's read port
//
// The column model stands in for scope_frame_buf: column c holds a sine,
// {s + 24, s - 24} around s = 2048 + 1500 sin(2 pi c / 160), returned one
// clock after the address as the block RAM does.
//
// Linux's part is played through hw/sim/avalon.vh: strings written to
// ADDR and DATA in four colours, at the top and bottom rows, and two
// characters at the last cell (2399), whose second one wraps to cell 0.
//
// It writes the third frame to <outdir>/text_frame.ppm (a binary PPM, 640 x
// 480) and checks every pixel: where the cell's glyph has ink, the cell's
// colour; elsewhere exactly what scope_render drew (the text background
// is transparent). Each written character must have ink on screen, and
// the trace must show between the text rows.
//
// The waveform dump stops after 1 ms (the bus writes).
`timescale 1ns / 1ps
`default_nettype none

module tb_text_frame;
	`include "sim.vh"

	localparam integer HA = 640, VA = 480;

	reg clk = 1'b0, pclk = 1'b0;
	reg rst_n = 1'b0;
	always #10 clk = ~clk;			// 50 MHz
	always #19.859 pclk = ~pclk;		// 25.175 MHz

	// --- Bus master ------------------------------------------------------------------
	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	`include "avalon.vh"

	// --- The chain --------------------------------------------------------------------
	wire        buf_we, enable;
	wire [12:0] buf_waddr, buf_raddr;	// 13 bits since text_regs 1.1 (F6)
	wire [9:0]  buf_wdata, buf_rdata;
	wire [11:0] x, y;
	wire        de_t, hs_t, vs_t, fs;
	wire [9:0]  col_addr;
	reg  [23:0] col_data;
	wire [23:0] s_rgb, rgb;
	wire        s_de, s_hs, s_vs, de, hs, vs;

	text_regs u_regs (
		.clk(clk), .rst_n(rst_n),
		.address(av_address), .read(av_read), .write(av_write),
		.writedata(av_writedata), .readdata(av_readdata),
		.buf_we(buf_we), .buf_waddr(buf_waddr), .buf_wdata(buf_wdata),
		.enable(enable)
	);

	text_buf #(.AW(13)) u_buf (
		.wclk(clk), .we(buf_we), .waddr(buf_waddr), .wdata(buf_wdata),
		.rclk(pclk), .raddr(buf_raddr), .rdata(buf_rdata)
	);

	video_timing u_t (
		.clk(pclk), .rst_n(rst_n), .x(x), .y(y), .de(de_t),
		.hsync(hs_t), .vsync(vs_t), .frame_start(fs)
	);

	integer s;
	always @(posedge pclk) begin
		s = 2048 + $rtoi(1500.0 * $sin(6.283185307 * col_addr / 160.0));
		col_data <= {s[11:0] + 12'd24, s[11:0] - 12'd24};
	end

	scope_render u_r (
		.clk(pclk), .rst_n(rst_n), .x(x), .y(y), .de_in(de_t),
		.hsync_in(hs_t), .vsync_in(vs_t), .rd_addr(col_addr),
		.rd_data(col_data), .rgb(s_rgb), .de(s_de), .hsync(s_hs), .vsync(s_vs)
	);

	text_render #(.AW(13)) u_text (
		.clk(pclk), .rst_n(rst_n), .enable(enable),
		.x(x), .y(y), .de_in(de_t),
		.buf_addr(buf_raddr), .buf_data(buf_rdata),
		.bg_rgb(s_rgb), .bg_de(s_de), .bg_hsync(s_hs), .bg_vsync(s_vs),
		.rgb(rgb), .de(de), .hsync(hs), .vsync(vs)
	);

	// --- Models: the font (read out of a font_rom) and the cells written -----------------
	reg  [10:0] fm_addr = 11'd0;
	wire [7:0]  fm_data;
	reg  [7:0]  font [0:2047];
	font_rom u_fm (.clk(pclk), .addr(fm_addr), .data(fm_data));

	reg [9:0] cells [0:2399];
	integer   wr_at = 0;

	function [23:0] pal(input [2:0] c);
		case (c)
		3'd0: pal = 24'hFFFFFF;
		3'd1: pal = 24'hFFFF00;
		3'd2: pal = 24'h00FFFF;
		3'd3: pal = 24'h00FF00;
		3'd4: pal = 24'hFF00FF;
		3'd5: pal = 24'hFF0000;
		3'd6: pal = 24'h4080FF;
		default: pal = 24'h808080;
		endcase
	endfunction

	// Write a string at (row, col) in a colour, as a driver would: ADDR
	// once, then DATA a character.
	task put(input integer row, input integer col, input [2:0] colour,
		 input [8*40-1:0] str, input integer len);
		integer i;
		reg [7:0] ch;
		begin
			wr_at = row * 80 + col;
			bus_write(8'h0C, wr_at);
			for (i = len - 1; i >= 0; i = i - 1) begin
				ch = str[8 * i +: 8];
				bus_write(8'h10, {21'd0, colour, 1'b0, ch[6:0]});
				cells[wr_at] = {colour, ch[6:0]};
				wr_at = (wr_at == 2399) ? 0 : wr_at + 1;
			end
		end
	endtask

	// --- Grab one frame from both the scope and the final output ----------------------
	reg [23:0] scope_img [0:HA*VA-1];
	reg [23:0] img [0:HA*VA-1];
	reg        grab = 1'b0;
	integer    n_s = 0, n_o = 0;
	always @(posedge pclk) begin
		if (grab && s_de && n_s < HA * VA) begin
			scope_img[n_s] = s_rgb;
			n_s = n_s + 1;
		end
		if (grab && de && n_o < HA * VA) begin
			img[n_o] = rgb;
			n_o = n_o + 1;
		end
	end

	// --- Checks and the picture ---------------------------------------------------------
	reg [8*512-1:0] outdir, fname;
	reg [31:0] v;
	reg [9:0]  c;
	reg [7:0]  g;
	reg [23:0] w;
	integer f, a, px, py, errs, ink, ink_cells, txt_cells, trace;
	integer cell_ink [0:2399];
	initial begin
		if (!$value$plusargs("outdir=%s", outdir))
			outdir = ".";
		#1_000_000 $dumpoff;
	end

	initial begin
		for (a = 0; a <= 2048; a = a + 1) begin
			@(negedge pclk);
			if (a > 0)
				font[a - 1] = fm_data;
			fm_addr = a[10:0];
		end
		for (a = 0; a < 2400; a = a + 1)
			cells[a] = 10'h020;

		repeat (4) @(posedge clk);
		rst_n = 1'b1;
		bus_read(8'h00, v);
		`CHECK(v == 32'h5458_0101, "text_regs ID");

		put(0,  2, 3'd1, "TB 6.4 ms/div", 13);
		put(0, 56, 3'd2, "TRIG 2.048 V rising", 19);
		put(1,  2, 3'd0, "Hello, scope! 0123456789 {|}~", 29);
		put(29, 2, 3'd3, "f = 62.5 Hz  Vpp 3.00 V", 23);
		put(29, 79, 3'd4, "#@", 2);		// cell 2399, then wraps to 0
		bus_read(8'h0C, v);
		`CHECK(v == 32'd1, "ADDR after the wrap");

		// Grab frame 3 (the writes are long done by then).
		@(posedge fs); @(posedge fs); @(posedge fs);
		grab = 1'b1;
		wait (n_s == HA * VA && n_o == HA * VA);
		grab = 1'b0;

		errs = 0; ink = 0; trace = 0;
		for (a = 0; a < 2400; a = a + 1)
			cell_ink[a] = 0;
		for (py = 0; py < VA; py = py + 1)
			for (px = 0; px < HA; px = px + 1) begin
				c = cells[(py / 16) * 80 + px / 8];
				g = font[{c[6:0], py[3:0]}];
				if (g[7 - px % 8]) begin
					w = pal(c[9:7]);
					ink = ink + 1;
					cell_ink[(py / 16) * 80 + px / 8] = 1;
				end else begin
					w = scope_img[py * HA + px];
				end
				if (img[py * HA + px] !== w) begin
					if (errs < 5)
						$display("  (%0d, %0d): %06h, want %06h", px, py,
							 img[py * HA + px], w);
					errs = errs + 1;
				end
				if (py >= 32 && py < 464 && img[py * HA + px] === 24'hFFFF00)
					trace = trace + 1;
			end
		txt_cells = 0; ink_cells = 0;
		for (a = 0; a < 2400; a = a + 1)
			if (cells[a][6:0] != 7'h20) begin
				txt_cells = txt_cells + 1;
				ink_cells = ink_cells + cell_ink[a];
			end
		`CHECK(errs == 0, "pixels differ from scope + text model");
		`CHECK(txt_cells == 11 + 16 + 26 + 16 + 2, "characters written");	// spaces not counted
		`CHECK(ink_cells == txt_cells, "a written character has no ink");
		`CHECK(cells[2399] == {3'd4, 7'h23} && cells[0] == {3'd4, 7'h40}, "wrap model");
		`CHECK(trace > 640, "no trace between the text rows");
		$display("text_frame: %0d characters, %0d ink pixels, %0d trace pixels, %0d errors",
			 txt_cells, ink, trace, errs);

		$sformat(fname, "%0s/text_frame.ppm", outdir);
		f = $fopen(fname, "wb");
		$fwrite(f, "P6\n%0d %0d\n255\n", HA, VA);
		for (a = 0; a < HA * VA; a = a + 1)
			$fwrite(f, "%c%c%c", img[a][23:16], img[a][15:8], img[a][7:0]);
		$fclose(f);
		$display("text_frame: picture in %0s", fname);
		sim_finish;
	end

	initial begin
		#80_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
