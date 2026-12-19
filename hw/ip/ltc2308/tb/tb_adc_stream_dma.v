// SPDX-License-Identifier: GPL-2.0-only
// Tests adc_stream in DMA mode (milestone C step C3): samples injected on
// `valid`, the write master m0 answered by a memory model standing in for
// the FPGA-to-HPS bridge and DDR, and a "CPU" that services the block
// interrupt over the bus the way the C4 driver will:
//
//   feeder ─valid─> adc_stream ──m0 (Avalon write)──> memory model (the ring)
//                    ^  │ irq                              │ random waitrequest,
//      bus tasks ────┘  v                                  │ random response delay
//                    "CPU": clear THR, read WPTR, check [RPTR, WPTR), write RPTR
//
// The memory model stores a word only when it sends that write's response,
// as on the SoC (TRM 12.6.1), and fails the test on a write outside the
// ring or onto a word the CPU hasn't read. Small sizes make every case
// quick: a 16-word FIFO, a 64-word ring, 16-word blocks. Covered:
//   - every word in the ring: landed, VALID, PATTERN sample = SEQ[11:0], and
//     SEQ continuous across many wraps of the ring
//   - block interrupt: each block_done only on a block boundary, with every
//     word of that block already landed; irq one clock after it; one
//     block_done per BLOCK bytes
//   - a CPU that stops reading: the ring fills one word short of RPTR, the
//     FIFO fills, OVF is set, and when the CPU catches up the stream
//     resumes with exactly one SEQ jump, as large as the samples dropped
//   - stop: EN 0 lets the writes out finish; a start is refused while
//     STATUS.IDLE is 0 and works after it; a start sets WPTR and RPTR to 0
//   - an error response sets STATUS.ERR; a fresh start clears it
//   - a block that lands on the same edge as the driver's THR clear keeps
//     THR set (swept over every alignment, with one-word blocks)
//   - back to FIFO mode afterwards: FIFO_DATA works, the master stays quiet
`timescale 1ns / 1ps

module tb_adc_stream_dma;
	`include "sim.vh"

	localparam integer AW = 4;			// FIFO: 16 words
	localparam [31:0] BASE  = 32'h2000_0000;
	localparam integer WORDS = 64;			// ring: 64 words = 256 bytes
	localparam [31:0] SIZE  = WORDS * 4;
	localparam [31:0] BLOCK = 64;			// 16 words per block

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg         rst_n = 1'b0;
	reg  [3:0]  av_address = 4'd0;
	reg         av_read = 1'b0, av_write = 1'b0;
	reg  [31:0] av_writedata = 32'd0;
	wire [31:0] av_readdata;
	wire        irq;
	reg  [11:0] sample = 12'd0;
	reg         valid = 1'b0;

	`define AV_READ_LATENCY 2
	`include "avalon.vh"

	wire [31:0] m_address, m_writedata;
	wire        m_write;
	wire [3:0]  m_byteenable;
	reg         m_waitrequest = 1'b0, m_writeresponsevalid = 1'b0;
	reg  [1:0]  m_response = 2'b00;

	adc_stream #(.AW(AW)) dut (
		.clk(clk), .rst_n(rst_n),
		.address(av_address), .read(av_read), .write(av_write),
		.writedata(av_writedata), .readdata(av_readdata),
		.irq(irq),
		.sample(sample), .sample_ch(3'd5), .valid(valid),
		.m_address(m_address), .m_write(m_write), .m_writedata(m_writedata),
		.m_byteenable(m_byteenable), .m_waitrequest(m_waitrequest),
		.m_writeresponsevalid(m_writeresponsevalid), .m_response(m_response)
	);

	localparam [7:0] CTRL = 8'h04, STATUS = 8'h08, LEVEL = 8'h0C,
			 FIFO = 8'h14, SEQ = 8'h18, DMA_BASE = 8'h20,
			 DMA_SIZE = 8'h24, DMA_BLOCK = 8'h28, DMA_WPTR = 8'h2C,
			 DMA_RPTR = 8'h30;
	localparam [31:0] EN = 32'h1, IRQ_EN = 32'h2, DMA = 32'h4, PATTERN = 32'h8;
	localparam [31:0] THR = 32'h1, OVF = 32'h2, ERR = 32'h4, IDLE = 32'h8;

	// ---- Feeder: one sample every feed_div clocks, until fed reaches feed_to --
	integer feed_div = 8, feed_cnt = 0, fed = 0, feed_to = 0;
	always @(negedge clk) begin
		valid  <= 1'b0;
		sample <= $urandom;			// PATTERN replaces it
		if (fed < feed_to) begin
			feed_cnt = feed_cnt + 1;
			if (feed_cnt >= feed_div) begin
				feed_cnt = 0;
				valid <= 1'b1;
				fed = fed + 1;
			end
		end
	end

	// ---- Memory model --------------------------------------------------------
	// Accepted writes wait in a queue for a random 1..12 clocks, then get
	// their response in order; the word lands in mem[] on that clock.
	reg  [31:0] mem    [0:WORDS-1];
	reg         unread [0:WORDS-1];		// landed, CPU hasn't read it yet
	reg  [31:0] q_addr [0:63];
	reg  [31:0] q_data [0:63];
	integer     q_head = 0, q_tail = 0, q_wait = 0, max_inflight = 0;
	integer     landed = 0, landed0 = 0;	// responses sent; count at the last start
	integer     stall_pct = 30;			// % of clocks waitrequest is high
	reg         hold_resp = 1'b0;		// 1: responses wait...
	reg         resp_one = 1'b0;		// ...except one, on the next edge
	reg         inject_err = 1'b0;		// next response is SLVERR
	reg         fifo_mode = 1'b0;		// 1: the master must stay quiet
	integer     slot;

	always @(negedge clk)
		m_waitrequest <= ($urandom % 100) < stall_pct;

	always @(posedge clk) begin
		m_writeresponsevalid <= 1'b0;
		m_response           <= 2'b00;
		if (rst_n && m_write && fifo_mode)
			`CHECK(0, "the write master wrote in FIFO mode")
		if (rst_n && m_write && !m_waitrequest) begin
			if (m_address < BASE || m_address >= BASE + SIZE || m_address[1:0] != 2'b00) begin
				`CHECK(0, "write outside the ring or misaligned")
				$display("     address 0x%08h", m_address);
			end
			`CHECK(m_byteenable == 4'hF, "byteenable not all ones")
			q_addr[q_tail % 64] = m_address;
			q_data[q_tail % 64] = m_writedata;
			q_tail = q_tail + 1;
			if (q_tail - q_head > max_inflight)
				max_inflight = q_tail - q_head;
		end
		if (q_head != q_tail && (!hold_resp || resp_one)) begin
			if (resp_one) begin
				q_wait   = 1;
				resp_one = 1'b0;
			end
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
				landed = landed + 1;
				m_writeresponsevalid <= 1'b1;
				if (inject_err) begin
					m_response <= 2'b10;	// SLVERR
					inject_err  = 1'b0;
				end
			end
		end
	end

	// ---- Block interrupt monitor -----------------------------------------------
	// Sampled on the falling edge, while block_done and the wptr it moved
	// with are stable. WPTR must never be ahead of the data in memory: it
	// equals the bytes landed since the start, or one word less (the model
	// lands a word on the edge it sends the response; the DUT sees that
	// response an edge later). The block's last word, which the CPU can't
	// have read yet, must be there.
	integer blocks = 0, lag, same_edge = 0;
	always @(posedge clk)
		if (dut.dma_block_done && dut.wr_status && dut.writedata[0])
			same_edge = same_edge + 1;
	always @(posedge clk)
		if (dut.start)			// WPTR back to 0 (the DMA is idle then)
			landed0 = landed;
	reg     bd_prev = 1'b0;
	always @(negedge clk) begin
		if (rst_n) begin
			lag = ((landed - landed0) * 4 - dut.dma_wptr) % SIZE;
			if (lag < 0) lag = lag + SIZE;
			if (lag != 0 && lag != 4) begin
				`CHECK(0, "WPTR does not match the words landed")
				$display("     WPTR %0d, %0d words landed since start", dut.dma_wptr, landed - landed0);
			end
		end
		if (bd_prev)
			`CHECK(irq || !dut.ctrl_irq_en, "irq not raised the clock after block_done")
		bd_prev = dut.dma_block_done;
		if (dut.dma_block_done) begin
			blocks = blocks + 1;
			`CHECK(dut.dma_wptr % {dut.dma_block, 2'b00} == 0, "block_done with WPTR off a block boundary")
			`CHECK(unread[((dut.dma_wptr + SIZE - 4) % SIZE) / 4] === 1'b1,
			       "block_done before the block's last word landed")
		end
	end

	// ---- The CPU ------------------------------------------------------------------
	// What the C4 driver does per interrupt: clear THR first (a block that
	// lands from here on sets it again), read WPTR, take [rptr, wptr), write
	// RPTR. Each word is checked; a SEQ jump is counted, not failed, so the
	// overflow test can measure it.
	reg  [15:0] expect_seq = 0;
	integer     received = 0, jumps = 0, jumped = 0, services = 0;
	reg  [31:0] rptr = 0;

	task service;
		reg [31:0] wp, word;
		integer s;
		begin
			bus_write(STATUS, THR);
			bus_read(DMA_WPTR, wp);
			`CHECK(wp % 4 == 0 && wp < SIZE, "DMA_WPTR out of the ring")
			while (rptr != wp) begin
				s = rptr / 4;
				word = mem[s];
				`CHECK(unread[s] === 1'b1, "CPU read a word that hadn't landed")
				`CHECK(word[15] === 1'b1, "VALID clear in a ring word")
				`CHECK(word[14:12] === 3'd5, "CH wrong in a ring word")
				`CHECK(word[11:0] === word[27:16], "PATTERN sample is not SEQ[11:0]")
				if (word[31:16] !== expect_seq) begin
					jumps  = jumps + 1;
					jumped = jumped + ((word[31:16] - expect_seq) & 16'hFFFF);
					$display("     SEQ jump at offset %0d: %0d -> %0d",
						 rptr, expect_seq, word[31:16]);
				end
				expect_seq = word[31:16] + 1'b1;
				unread[s] = 1'b0;
				received = received + 1;
				rptr = (rptr + 4 >= SIZE) ? 0 : rptr + 4;
			end
			bus_write(DMA_RPTR, rptr);
			services = services + 1;
		end
	endtask

	// Run the CPU for `n` clocks: service whenever irq is high.
	task run_cpu(input integer n);
		realtime t_end;
		begin
			t_end = $realtime + n * 20;
			while ($realtime < t_end) begin
				@(negedge clk);
				if (irq)
					service;
			end
		end
	endtask

	// Feeding stopped: keep servicing until the FIFO is empty and the DMA
	// idle, then take the last partial block.
	task drain_all;
		reg [31:0] lv, st;
		integer n;
		begin
			n = 0;
			lv = 1; st = 0;
			while ((lv != 0 || !st[3]) && n < 2000) begin
				if (irq) service;
				bus_read(LEVEL, lv);
				bus_read(STATUS, st);
				n = n + 1;
			end
			`CHECK(n < 2000, "FIFO never emptied / DMA never idle")
			service;
		end
	endtask

	task expect_reg(input [7:0] off, input [31:0] want, input [8*56-1:0] what);
		reg [31:0] r;
		begin
			bus_read(off, r);
			if (r !== want) begin
				`CHECK(0, what)
				$display("     offset 0x%02h: read 0x%08h, expected 0x%08h", off, r, want);
			end
		end
	endtask

	reg  [31:0] r, seq_now;
	integer     i, received0, dropped, blocks0;
	initial begin
		for (i = 0; i < WORDS; i = i + 1) begin
			mem[i] = 32'hX;
			unread[i] = 1'b0;
		end
		repeat (3) @(posedge clk);
		rst_n = 1'b1;

		// ---- Set up the ring, start in DMA mode ------------------------------
		bus_write(DMA_BASE, BASE);
		bus_write(DMA_SIZE, SIZE);
		bus_write(DMA_BLOCK, BLOCK);
		bus_write(CTRL, EN | IRQ_EN | DMA | PATTERN);
		expect_reg(CTRL, EN | IRQ_EN | DMA | PATTERN, "CTRL in DMA mode");

		// ---- Steady streaming: 2000 samples, many wraps --------------------
		feed_to = 2000;
		while (fed < 2000) run_cpu(100);
		drain_all;
		expect_reg(STATUS, IDLE, "STATUS after steady streaming (OVF, ERR?)");
		$display("     steady: %0d words, %0d blocks, %0d interrupts serviced, %0d writes in flight at most",
			 received, blocks, services, max_inflight);
		`CHECK(received == 2000, "not every sample reached the ring")
		`CHECK(jumps == 0, "SEQ jumped with the CPU keeping up")
		`CHECK(blocks == (2000 * 4) / BLOCK, "wrong number of block_done pulses")
		`CHECK(max_inflight >= 2, "writes never overlapped (the test isn't testing that)")
		`CHECK(max_inflight <= 8, "more writes in flight than MAX_OUT")
		expect_reg(SEQ, 2000, "SEQ after 2000 samples");

		// ---- The CPU stops: ring full, FIFO full, OVF -------------------------
		received0 = received;
		feed_to = 1_000_000;
		repeat (3000) @(posedge clk);		// no service: 375 samples
		bus_read(DMA_WPTR, r);
		`CHECK((r + 4) % SIZE == rptr, "ring full but WPTR not one word short of RPTR")
		expect_reg(STATUS, THR | OVF | IDLE, "full ring: THR, OVF, nothing in flight");
		expect_reg(LEVEL, 1 << AW, "FIFO not full behind a full ring");
		// The CPU catches up and keeps up; then everything is drained.
		run_cpu(2000);
		feed_to = fed;
		drain_all;
		bus_read(SEQ, seq_now);
		dropped = seq_now - 2000 - (received - received0);
		$display("     slow CPU: %0d samples, %0d reached the ring, %0d dropped, %0d SEQ jump(s) totalling %0d",
			 seq_now - 2000, received - received0, dropped, jumps, jumped);
		`CHECK(dropped > 0, "the overflow test dropped nothing")
		`CHECK(jumps == 1, "expected exactly one SEQ jump")
		`CHECK(jumped == dropped, "the SEQ jump doesn't match the samples dropped")
		expect_reg(STATUS, OVF | IDLE, "OVF must stay set until cleared");
		bus_write(STATUS, OVF);
		expect_reg(STATUS, IDLE, "OVF not cleared");

		// ---- Stop with writes out: a start must wait for IDLE ---------------
		hold_resp = 1'b1;
		feed_to = fed + 12;
		repeat (100) @(posedge clk);
		bus_write(CTRL, DMA);			// stop (EN 0), stay in DMA mode
		repeat (20) @(posedge clk);
		bus_read(STATUS, r);
		`CHECK(r[3] == 1'b0, "IDLE with responses held (the test isn't testing that)")
		bus_write(CTRL, EN | DMA);		// refused: not idle
		expect_reg(CTRL, DMA, "EN set while writes were still out");
		bus_write(DMA_BASE, 32'h3000_0000);	// refused too
		expect_reg(DMA_BASE, BASE, "DMA_BASE changed while writes were out");
		hold_resp = 1'b0;
		repeat (200) @(posedge clk);
		bus_read(STATUS, r);
		`CHECK(r[3] == 1'b1, "not idle after the responses came back")
		service;				// what landed before the stop
		`CHECK(jumps == 1, "SEQ jump across the held responses")

		// ---- Error response; a fresh start clears ERR, WPTR and RPTR -----------
		inject_err = 1'b1;
		bus_write(CTRL, EN | IRQ_EN | DMA | PATTERN);	// fresh start
		expect_reg(DMA_WPTR, 0, "fresh start did not clear WPTR");
		expect_reg(DMA_RPTR, 0, "fresh start did not clear RPTR");
		rptr = 0;
		expect_seq = 0;
		feed_to = fed + 100;
		run_cpu(1000);
		drain_all;
		bus_read(STATUS, r);
		`CHECK(r[2] == 1'b1, "error response did not set STATUS.ERR")
		`CHECK(jumps == 1, "SEQ jump after the fresh start")
		bus_write(STATUS, ERR);			// read-only: stays
		expect_reg(STATUS, ERR | IDLE, "STATUS.ERR cleared by a write");
		bus_write(CTRL, 0);
		bus_write(CTRL, EN | DMA | PATTERN);
		expect_reg(STATUS, IDLE, "fresh start did not clear STATUS.ERR");

		// ---- THR clear on the same edge as a block landing ---------------------------
		// One-word blocks; one write held, released, and the clear sent i
		// clocks later, for several i: one of them lands block_done on
		// the very edge that sees the STATUS write. The monitor checks irq
		// the clock after every block_done, so a clear that wins over the
		// new block fails there.
		bus_write(CTRL, 0);
		bus_write(DMA_BLOCK, 4);
		bus_write(CTRL, EN | IRQ_EN | DMA | PATTERN);
		received0 = received;
		rptr = 0;
		expect_seq = 0;
		hold_resp = 1'b1;
		for (i = 0; i < 8; i = i + 1) begin
			feed_to = fed + 1;
			repeat (50) @(posedge clk);	// the write is out, its response held
			#1 resp_one = 1'b1;
			repeat (i) @(posedge clk);
			bus_write(STATUS, THR);
			repeat (10) @(posedge clk);
			service;
		end
		hold_resp = 1'b0;
		`CHECK(received - received0 == 8, "one-word blocks: not 8 words")
		`CHECK(jumps == 1, "SEQ jump with one-word blocks")
		`CHECK(same_edge > 0, "no THR clear met a block_done (the sweep isn't testing that)")
		$display("     THR clear vs block landing: %0d same-edge case(s), THR kept", same_edge);
		bus_write(CTRL, 0);
		bus_write(DMA_BLOCK, BLOCK);

		// ---- Back to FIFO mode -------------------------------------------------------
		bus_write(CTRL, 0);
		repeat (50) @(posedge clk);
		fifo_mode = 1'b1;
		blocks0 = blocks;
		bus_write(CTRL, EN | PATTERN);
		feed_to = fed + 4;
		repeat (8 * 6) @(posedge clk);
		for (i = 0; i < 4; i = i + 1) begin
			bus_read(FIFO, r);
			`CHECK(r === {16'(i), 1'b1, 3'd5, 12'(i)}, "FIFO mode word wrong after DMA mode")
		end
		`CHECK(blocks == blocks0, "block_done in FIFO mode")

		sim_finish;
	end

	initial begin
		#5_000_000;
		`CHECK(0, "timeout")
		sim_finish;
	end
endmodule
