// SPDX-License-Identifier: GPL-2.0-only
// tb_fft_dma: the E4 data path. fft_stream and fft_regs together, the
// write master answered by a memory model standing in for the FPGA-to-HPS
// bridge and DDR, and a "CPU" that services the block interrupt the way
// the driver will:
//
//   samples (PATTERN) ─> fft_stream ─bins─> fft_regs ──m0──> memory model (ring 2)
//                                            ^  │ irq          │ random waitrequest,
//                              bus tasks ────┘  v              │ random response delay
//                              "CPU": clear BLK, read WPTR, check frames, write RPTR
//
// With PATTERN on, frame n is fftref's ramp(n mod 4) (+outdir golden
// files), so every word that lands is checked against the model. The
// memory model stores a word only when it sends its response, and fails the
// test on a write outside the ring or onto a word the CPU hasn't read. The
// ring is 4 frames (16 KiB), one block a frame. Covered:
//   - FRAME_DIV 1, Hann: every frame in the ring, bit for bit fftref's, its
//     tag the frame number; one block interrupt per frame; SENT counts them
//   - rectangular window: the same with fftref's rect frames
//   - FRAME_DIV 3: frames 0, 3, 6, ... only
//   - a CPU that stops reading: frames that don't fit are skipped whole,
//     LOST and OVF say so, nothing unread is overwritten, and when the CPU
//     catches up every frame it gets is whole and right
//   - the guards: the ring registers ignore writes while DMA is on; a start
//     is refused while writes are still out (STATUS.IDLE 0); CTRL with
//     EN = 0 turns the DMA off too
//   - an error response sets STATUS.ERR; a fresh start clears it
//   - irq = BLK & IRQ_EN, BLK write-1-to-clear
`timescale 1ns / 1ps
`default_nettype none

module tb_fft_dma;
	`include "sim.vh"

	localparam [31:0] BASE  = 32'h3000_0000;
	localparam integer WORDS = 4 * 1024;		// 4 frames
	localparam [31:0] SIZE  = WORDS * 4;
	localparam [31:0] BLOCK = 4096;			// one frame

	localparam [7:0] CTRL = 8'h04, FRAMES = 8'h08, STATUS = 8'h18, DIV = 8'h1C,
			 DMA_BASE = 8'h20, DMA_SIZE = 8'h24, DMA_BLOCK = 8'h28,
			 DMA_WPTR = 8'h2C, DMA_RPTR = 8'h30, SENT = 8'h34, LOST = 8'h38;
	localparam [31:0] EN = 32'h1, WINDOW = 32'h2, PATTERN = 32'h4,
			  IRQ_EN = 32'h10, DMA = 32'h20;
	localparam [31:0] BLK = 32'h1, OVF = 32'h2, ERR = 32'h4, IDLE = 32'h8;

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	`include "avalon.vh"

	reg         rst_n = 1'b0;
	reg         valid = 1'b0;
	reg  [11:0] sample = 12'd0;

	wire        en, window, pattern, fir, irq;
	wire [31:0] frames, check, dropped;
	wire [15:0] cycles;
	wire        bin_valid;
	wire [8:0]  bin;
	wire signed [23:0] re, im;

	wire [31:0] m_address, m_writedata;
	wire        m_write;
	wire [3:0]  m_byteenable;
	reg         m_waitrequest = 1'b0, m_writeresponsevalid = 1'b0;
	reg  [1:0]  m_response = 2'b00;

	fft_regs dut (
		.clk(clk), .rst_n(rst_n),
		.address(av_address), .read(av_read), .write(av_write),
		.writedata(av_writedata), .readdata(av_readdata),
		.irq(irq),
		.en(en), .window(window), .pattern(pattern), .fir(fir),
		.frames(frames), .cycles(cycles), .check(check), .dropped(dropped),
		.bin_valid(bin_valid), .bin(bin), .re(re), .im(im),
		.m_address(m_address), .m_write(m_write), .m_writedata(m_writedata),
		.m_byteenable(m_byteenable), .m_waitrequest(m_waitrequest),
		.m_writeresponsevalid(m_writeresponsevalid), .m_response(m_response)
	);

	fft_stream u_fft (
		.clk(clk), .rst_n(rst_n),
		.en(en), .window(window), .pattern(pattern), .fir(fir),
		.valid(valid), .sample(sample),
		.frames(frames), .cycles(cycles), .check(check), .dropped(dropped),
		.bin_valid(bin_valid), .bin(bin), .re(re), .im(im)
	);

	// ---- Golden frames: gold[w][r] = ramp r, Hann (w 1) or rect (w 0) ------
	reg [47:0] gbin [0:8*512-1];		// (w * 4 + r) * 512 + bin
	reg [47:0] tmp [0:511];
	reg [8*512-1:0] dir, fname;
	integer gw, gr, gb;

	// ---- Samples: one every 8 clocks while feeding --------------------------
	reg feeding = 1'b0;
	integer feed_cnt = 0;
	always @(posedge clk) begin
		valid <= 1'b0;
		if (feeding) begin
			feed_cnt = feed_cnt + 1;
			if (feed_cnt >= 8) begin
				feed_cnt = 0;
				valid  <= 1'b1;
				sample <= $random;	// PATTERN replaces it
			end
		end
	end

	// ---- Memory model (as tb_adc_stream_dma) ---------------------------------
	reg  [31:0] mem    [0:WORDS-1];
	reg         unread [0:WORDS-1];
	reg  [31:0] q_addr [0:63];
	reg  [31:0] q_data [0:63];
	integer     q_head = 0, q_tail = 0, q_wait = 0;
	integer     stall_pct = 30;
	reg         hold_resp = 1'b0;
	reg         inject_err = 1'b0;
	integer     slot;

	always @(negedge clk)
		m_waitrequest <= ($urandom % 100) < stall_pct;

	always @(posedge clk) begin
		m_writeresponsevalid <= 1'b0;
		m_response           <= 2'b00;
		if (rst_n && m_write && !m_waitrequest) begin
			if (m_address < BASE || m_address >= BASE + SIZE || m_address[1:0] != 2'b00) begin
				`CHECK(0, "write outside the ring or misaligned")
				$display("     address 0x%08h", m_address);
			end
			`CHECK(m_byteenable == 4'hF, "byteenable not all ones")
			q_addr[q_tail % 64] = m_address;
			q_data[q_tail % 64] = m_writedata;
			q_tail = q_tail + 1;
		end
		if (q_head != q_tail && !hold_resp) begin
			if (q_wait == 0)
				q_wait = 1 + $urandom % 12;
			q_wait = q_wait - 1;
			if (q_wait == 0) begin
				slot = (q_addr[q_head % 64] - BASE) / 4;
				if (unread[slot]) begin
					`CHECK(0, "a write landed on a word the CPU hadn't read")
					$display("     slot %0d", slot);
				end
				mem[slot]    = q_data[q_head % 64];
				unread[slot] = 1'b1;
				q_head = q_head + 1;
				m_writeresponsevalid <= 1'b1;
				if (inject_err) begin
					m_response <= 2'b10;	// SLVERR
					inject_err  = 1'b0;
				end
			end
		end
	end

	// ---- The CPU ------------------------------------------------------------------
	// Per interrupt: clear BLK, read WPTR, take [rptr, wptr) word by word,
	// write RPTR. Words are gathered into frames; each whole frame is
	// checked against the model for its tag.
	reg         cpu_on = 1'b0;
	reg         hann = 1'b1;
	reg  [31:0] rptr = 32'd0, wptr, v;
	integer     fw = 0;				// words of the current frame
	integer     ftag;
	integer     got_frames = 0, bad = 0, irqs = 0;
	integer     tags [0:255];
	reg  [47:0] want;
	reg  [23:0] wv;

	task take_word(input [31:0] w);
		begin
			if (fw == 0)
				ftag = w[31:24];
			want = gbin[((hann ? 4 : 0) + ftag % 4) * 512 + fw / 2];
			wv = (fw % 2) ? want[23:0] : want[47:24];
			if (w[31:24] != ftag[7:0] || w[23:0] != wv) begin
				if (bad < 5)
					$display("FAIL frame %0d (tag %0d) word %0d: %h, model %h", got_frames, ftag,
						 fw, w, {ftag[7:0], wv});
				bad = bad + 1;
			end
			fw = fw + 1;
			if (fw == 1024) begin
				tags[got_frames % 256] = ftag;
				got_frames = got_frames + 1;
				fw = 0;
			end
		end
	endtask

	// The bus tasks are shared, so the CPU and the main test take turns:
	// the test sets cpu_hold and waits for cpu_busy to fall (rd, wr below).
	reg cpu_hold = 1'b0, cpu_busy = 1'b0;

	always begin
		@(posedge clk);
		if (cpu_on && !cpu_hold && irq) begin
			cpu_busy = 1'b1;
			irqs = irqs + 1;
			bus_write(STATUS, BLK);
			bus_read(DMA_WPTR, wptr);
			while (rptr != wptr) begin
				`CHECK(unread[rptr / 4] === 1'b1, "WPTR ahead of the data in memory")
				take_word(mem[rptr / 4]);
				unread[rptr / 4] = 1'b0;
				rptr = (rptr + 4) % SIZE;
			end
			bus_write(DMA_RPTR, rptr);
			cpu_busy = 1'b0;
		end
	end

	// ---- Helpers ------------------------------------------------------------------
	task wr(input [7:0] a, input [31:0] d);
		begin
			cpu_hold = 1'b1;
			wait (!cpu_busy);
			bus_write(a, d);
			cpu_hold = 1'b0;
		end
	endtask

	task rd(input [7:0] a, output [31:0] d);
		begin
			cpu_hold = 1'b1;
			wait (!cpu_busy);
			bus_read(a, d);
			cpu_hold = 1'b0;
		end
	endtask

	task ring_reset;
		integer i;
		begin
			for (i = 0; i < WORDS; i = i + 1)
				unread[i] = 1'b0;
			rptr = 0;
			fw = 0;
			got_frames = 0;
			irqs = 0;
		end
	endtask

	// Fresh start with the given options; the FFT and the DMA together.
	task start(input [31:0] opts, input [15:0] div);
		begin
			feeding = 1'b0;
			wr(CTRL, 32'h0);
			wait_idle;
			ring_reset;
			wr(DIV, {16'd0, div});
			wr(CTRL, EN | DMA | IRQ_EN | PATTERN | opts);
			feeding = 1'b1;
		end
	endtask

	task wait_idle;
		integer t;
		begin
			t = 0;
			v = 32'd0;
			while (!(v & IDLE) && t < 1000) begin
				rd(STATUS, v);
				t = t + 1;
			end
			`CHECK(v & IDLE, "STATUS.IDLE never came back")
		end
	endtask

	task wait_got(input integer n);
		integer t;
		begin
			t = 0;
			while (got_frames < n && t < 2_000_000) begin
				@(posedge clk);
				t = t + 1;
			end
			`CHECK(got_frames >= n, $sformatf("only %0d of %0d frames arrived", got_frames, n))
		end
	endtask

	integer i, n;
	reg [31:0] lost_n, sent_n;

	initial begin
		if (!$value$plusargs("outdir=%s", dir))
			dir = ".";
		for (gw = 0; gw < 2; gw = gw + 1)
			for (gr = 0; gr < 4; gr = gr + 1) begin
				$sformat(fname, "%0s/fft_ramp%0d_%0s_bins.hex", dir, gr, gw ? "hann" : "rect");
				$readmemh(fname, tmp);
				for (gb = 0; gb < 512; gb = gb + 1)
					gbin[(gw * 4 + gr) * 512 + gb] = tmp[gb];
			end
		for (i = 0; i < WORDS; i = i + 1)
			unread[i] = 1'b0;

		repeat (3) @(posedge clk);
		rst_n <= 1'b1;
		@(posedge clk);

		// Ring registers, while the DMA is off
		wr(DMA_BASE, BASE);
		wr(DMA_SIZE, SIZE);
		wr(DMA_BLOCK, BLOCK);
		rd(DMA_SIZE, v);
		`CHECK(v == SIZE, "DMA_SIZE not written while the DMA is off")

		// 1. FRAME_DIV 1, Hann: 10 frames, all checked
		cpu_on = 1'b1;
		hann = 1'b1;
		start(WINDOW, 16'd1);
		wait_got(10);
		for (i = 0; i < 10; i = i + 1)
			`CHECK(tags[i] == i, $sformatf("Hann: frame %0d has tag %0d", i, tags[i]))
		`CHECK(irqs >= 1 && irqs <= 10, $sformatf("%0d interrupts for 10 frames", irqs))

		// The guards, while it runs
		wr(DMA_SIZE, 32'h40);
		rd(DMA_SIZE, v);
		`CHECK(v == SIZE, "DMA_SIZE changed while the DMA runs")
		rd(LOST, v);
		`CHECK(v == 0, $sformatf("LOST %0d with a CPU that keeps up", v))
		rd(STATUS, v);
		`CHECK(!(v & OVF), "OVF set with a CPU that keeps up")

		// 2. Rectangular
		hann = 1'b0;
		start(32'h0, 16'd1);
		wait_got(6);
		for (i = 0; i < 6; i = i + 1)
			`CHECK(tags[i] == i, $sformatf("rect: frame %0d has tag %0d", i, tags[i]))
		rd(SENT, v);
		`CHECK(v >= 6 && v <= 7, $sformatf("SENT %0d after 6 frames read", v))

		// 3. FRAME_DIV 3
		hann = 1'b1;
		start(WINDOW, 16'd3);
		wait_got(4);
		for (i = 0; i < 4; i = i + 1)
			`CHECK(tags[i] == 3 * i, $sformatf("FRAME_DIV 3: frame %0d has tag %0d", i, tags[i]))

		// 4. The CPU stops reading for 10 frames: the ring holds frames 0
		// to 2 and all but the last word of 3 (one word is kept free);
		// that word waits in dma_writer, frame 4 waits whole in the FIFO,
		// and the frames after it are skipped
		start(WINDOW, 16'd1);
		cpu_on = 1'b0;
		repeat (10 * 8192) @(posedge clk);
		rd(LOST, lost_n);
		rd(STATUS, v);
		`CHECK(lost_n >= 4 && (v & OVF), $sformatf("stalled CPU: LOST %0d, STATUS %h", lost_n, v))
		wr(STATUS, OVF);
		rd(STATUS, v);
		`CHECK(!(v & OVF), "OVF not cleared by writing 1")
		cpu_on = 1'b1;
		repeat (3 * 8192) @(posedge clk);
		feeding = 1'b0;
		repeat (30000) @(posedge clk);		// the last frame: compute + DMA
		rd(SENT, sent_n);
		rd(LOST, lost_n);
		`CHECK(got_frames == sent_n, $sformatf("got %0d frames, SENT %0d", got_frames, sent_n))
		rd(FRAMES, v);
		`CHECK(sent_n + lost_n == v, $sformatf("SENT %0d + LOST %0d != FRAMES %0d", sent_n, lost_n, v))
		for (i = 1; i < got_frames; i = i + 1)
			`CHECK(tags[i] > tags[i - 1], "frames out of order after the stall")
		`CHECK(tags[0] == 0 && tags[4] == 4 && tags[5] > 5,
		       $sformatf("after the stall: tags %0d %0d %0d %0d %0d %0d", tags[0], tags[1], tags[2],
				 tags[3], tags[4], tags[5]))

		// 5. Start refused while a write waits for its response
		start(WINDOW, 16'd1);
		hold_resp = 1'b1;
		while (q_tail == q_head)
			@(posedge clk);
		wr(CTRL, EN);			// DMA off; a write still out
		rd(STATUS, v);
		`CHECK(!(v & IDLE), "IDLE with a write out")
		wr(CTRL, EN | DMA);
		rd(CTRL, v);
		`CHECK(!(v & DMA), "a start was taken with a write out")
		hold_resp = 1'b0;
		wait_idle;

		// 6. EN = 0 turns the DMA off
		start(WINDOW, 16'd1);
		wr(CTRL, DMA | IRQ_EN);		// EN 0
		rd(CTRL, v);
		`CHECK(!(v & DMA), "DMA stayed on with EN = 0")

		// 7. Error response: ERR; a fresh start clears it
		start(WINDOW, 16'd1);
		inject_err = 1'b1;
		wait_got(1);
		rd(STATUS, v);
		`CHECK(v & ERR, "an error response did not set ERR")
		start(WINDOW, 16'd1);
		rd(STATUS, v);
		`CHECK(!(v & ERR), "a fresh start did not clear ERR")

		// 8. irq needs IRQ_EN; BLK is sticky and write-1-to-clear
		cpu_on = 1'b0;
		feeding = 1'b0;
		wr(CTRL, 32'h0);
		wait_idle;
		ring_reset;
		wr(CTRL, EN | DMA | PATTERN | WINDOW);	// no IRQ_EN
		feeding = 1'b1;
		n = 0;
		while (!(dut.blk) && n < 60000) begin
			@(posedge clk);
			n = n + 1;
		end
		`CHECK(dut.blk && !irq, "BLK not set, or irq without IRQ_EN")
		wr(CTRL, EN | DMA | PATTERN | WINDOW | IRQ_EN);
		@(posedge clk);
		`CHECK(irq, "no irq with BLK and IRQ_EN")
		wr(STATUS, BLK);
		`CHECK(!irq, "writing 1 to BLK did not clear it")
		feeding = 1'b0;

		`CHECK(bad == 0, $sformatf("%0d ring words wrong", bad))
		sim_finish;
	end

	initial begin
		#500_000_000;
		$display("FAIL: timeout");
		$finish;
	end
endmodule

`default_nettype wire
