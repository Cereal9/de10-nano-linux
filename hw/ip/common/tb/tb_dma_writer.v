// SPDX-License-Identifier: GPL-2.0-only
// Tests dma_writer with a sync_fifo in front and a memory model behind it,
// standing in for the FPGA-to-HPS bridge and DDR:
//
//   feeder ──> sync_fifo ──> dma_writer ──Avalon write──> memory model
//                                │ block_done, wptr          │ random waitrequest,
//                                v                           │ random response delay
//                           "CPU": reads [rptr, wptr), moves rptr
//
// The memory model only stores a word when it sends that write's response,
// so "landed" means what the TRM says a response means. It fails the test
// if a write falls outside the ring, or lands on a word the CPU hasn't read
// yet. The CPU checks every word it reads: landed, and the next number in
// order. Covered:
//   - every word arrives once, in order, through many wraps of the ring
//   - block_done only when wptr is on a block boundary, once per block
//   - a slow CPU: the ring fills, the writer stops one word short of rptr,
//     and continues when the CPU catches up, with nothing overwritten
//   - in-flight writes never exceed MAX_OUT
//   - an error response sets err; start clears it
//   - en = 0: the writer finishes what it started and goes idle
`timescale 1ns / 1ps

module tb_dma_writer;
	`include "sim.vh"

	localparam integer MAX_OUT = 8;
	localparam [31:0] BASE  = 32'h2000_0000;
	localparam integer WORDS = 64;			// ring: 64 words = 256 bytes
	localparam [31:0] SIZE  = WORDS * 4;
	localparam [31:0] BLOCK = 64;			// 16 words per block

	reg clk = 1'b0;
	always #10 clk = ~clk;

	reg rst_n = 1'b0;

	// ---- Feeder and FIFO ------------------------------------------------
	reg         feed_en = 1'b0;
	reg  [31:0] feed_next = 0;		// value of the next word pushed
	wire        f_full, f_empty, f_rd;
	wire [31:0] f_q;
	wire [6:0]  f_level;
	wire        f_wr = feed_en && !f_full;

	sync_fifo #(.W(32), .AW(6)) u_fifo (
		.clk(clk), .rst_n(rst_n), .wr(f_wr), .d(feed_next), .rd(f_rd),
		.q(f_q), .level(f_level), .full(f_full), .empty(f_empty)
	);
	always @(posedge clk)
		if (f_wr)
			feed_next <= feed_next + 1;

	// ---- DUT ----------------------------------------------------------------
	reg         en = 1'b0, start = 1'b0;
	reg  [31:0] rptr = 0;
	wire [31:0] wptr, av_address, av_writedata;
	wire        block_done, err, idle, av_write;
	wire [3:0]  av_byteenable;
	reg         av_waitrequest = 1'b0, av_writeresponsevalid = 1'b0;
	reg  [1:0]  av_response = 2'b00;

	dma_writer #(.MAX_OUT(MAX_OUT)) dut (
		.clk(clk), .rst_n(rst_n),
		.en(en), .start(start), .base(BASE), .size(SIZE), .block(BLOCK), .rptr(rptr),
		.wptr(wptr), .block_done(block_done), .err(err), .idle(idle),
		.fifo_empty(f_empty), .fifo_q(f_q), .fifo_rd(f_rd),
		.av_address(av_address), .av_write(av_write), .av_writedata(av_writedata),
		.av_byteenable(av_byteenable), .av_waitrequest(av_waitrequest),
		.av_writeresponsevalid(av_writeresponsevalid), .av_response(av_response)
	);

	// ---- Memory model ---------------------------------------------------------
	// Accepted writes wait in a queue for a random 1..12 clocks, then get
	// their response in order; the word lands in mem[] on that clock.
	reg  [31:0] mem    [0:WORDS-1];
	reg         unread [0:WORDS-1];	// landed, CPU hasn't read it yet
	reg  [31:0] q_addr [0:63];
	reg  [31:0] q_data [0:63];
	integer     q_head = 0, q_tail = 0, q_wait = 0, max_inflight = 0;
	integer     stall_pct = 30;		// % of clocks waitrequest is high
	reg         inject_err = 1'b0;	// next response is SLVERR
	integer     slot;

	always @(negedge clk) begin
		av_waitrequest <= ($urandom % 100) < stall_pct;
	end

	always @(posedge clk) begin
		av_writeresponsevalid <= 1'b0;
		av_response           <= 2'b00;
		if (rst_n && av_write && !av_waitrequest) begin
			if (av_address < BASE || av_address >= BASE + SIZE || av_address[1:0] != 2'b00) begin
				`CHECK(0, "write outside the ring or misaligned")
				$display("     address 0x%08h", av_address);
			end
			`CHECK(av_byteenable == 4'hF, "byteenable not all ones")
			q_addr[q_tail % 64] = av_address;
			q_data[q_tail % 64] = av_writedata;
			q_tail = q_tail + 1;
			if (q_tail - q_head > max_inflight)
				max_inflight = q_tail - q_head;
		end
		// Respond to the oldest write after a random wait.
		if (q_head != q_tail) begin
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
				av_writeresponsevalid <= 1'b1;
				if (inject_err) begin
					av_response <= 2'b10;	// SLVERR
					inject_err  = 1'b0;
				end
			end
		end
	end

	// ---- The CPU ----------------------------------------------------------------
	// On block_done (or when asked), read every word in [rptr, wptr): it
	// must have landed and be the next number. Then move rptr.
	reg  [31:0] expect_val = 0;
	integer     blocks = 0, cpu_reads = 0;
	reg         cpu_on = 1'b1;		// 0: a slow CPU that doesn't read

	task cpu_read_all;
		integer s;
		begin
			while (rptr != wptr) begin
				s = rptr / 4;
				`CHECK(unread[s] === 1'b1, "CPU read a word that hadn't landed")
				if (mem[s] !== expect_val) begin
					`CHECK(0, "word out of order or lost")
					$display("     at offset %0d: 0x%08h, expected 0x%08h", rptr, mem[s], expect_val);
					expect_val = mem[s];	// resync, one error per loss
				end
				unread[s] = 1'b0;
				expect_val = expect_val + 1;
				cpu_reads = cpu_reads + 1;
				rptr = (rptr + 4 >= SIZE) ? 0 : rptr + 4;
			end
		end
	endtask

	// Sampled on the falling edge, while block_done and the wptr it was
	// raised with are both stable (on the next rising edge another
	// response may already move wptr on).
	always @(negedge clk) begin
		if (block_done) begin
			blocks = blocks + 1;
			`CHECK(wptr % BLOCK == 0, "block_done with wptr off a block boundary")
			if (cpu_on)
				cpu_read_all;
		end
	end

	// The writer must never go past the word before rptr.
	always @(posedge clk) begin
		if (rst_n && av_write && !av_waitrequest &&
		    ((av_address - BASE + 4) % SIZE) == rptr) begin
			`CHECK(0, "wrote the last free word: the ring would look empty")
		end
	end

	task wait_idle;
		integer n;
		begin
			n = 0;
			while (!(idle && f_empty) && n < 20000) begin
				@(posedge clk);
				n = n + 1;
			end
		end
	endtask

	integer i, stop_iptr, words_before;
	initial begin
		for (i = 0; i < WORDS; i = i + 1) begin
			mem[i] = 32'hX;
			unread[i] = 1'b0;
		end
		repeat (3) @(posedge clk);
		rst_n = 1'b1;
		`CHECK(idle && wptr == 0 && !err && !block_done, "reset state")

		// ---- Steady streaming: 2000 words, many wraps ------------------
		@(negedge clk) start = 1'b1;
		@(negedge clk) begin start = 1'b0; en = 1'b1; feed_en = 1'b1; end
		while (feed_next < 2000) @(posedge clk);
		@(negedge clk) feed_en = 1'b0;
		wait_idle;
		cpu_read_all;			// the tail that didn't fill a block
		`CHECK(expect_val == 2000, "not every word arrived")
		$display("     steady: %0d words, %0d blocks, %0d in flight at most",
			 cpu_reads, blocks, max_inflight);
		`CHECK(blocks == (2000 * 4) / BLOCK, "wrong number of block_done pulses")
		`CHECK(max_inflight <= MAX_OUT, "more writes in flight than MAX_OUT")
		`CHECK(max_inflight >= 2, "writes never overlapped (the test isn't testing that)")

		// ---- A slow CPU: the ring fills and the writer waits --------------
		cpu_on = 1'b0;
		@(negedge clk) feed_en = 1'b1;
		repeat (3000) @(posedge clk);
		// Full: one word short of rptr, nothing in flight, FIFO backed up.
		`CHECK(idle, "writer not idle with the ring full")
		`CHECK((wptr + 4) % SIZE == rptr, "ring full but not one word short of rptr")
		`CHECK(f_full, "FIFO didn't back up behind a full ring")
		words_before = expect_val;
		cpu_on = 1'b1;
		cpu_read_all;			// the CPU catches up; writing resumes
		repeat (500) @(posedge clk);
		@(negedge clk) feed_en = 1'b0;
		wait_idle;
		cpu_read_all;
		`CHECK(expect_val == feed_next, "words lost or repeated after the ring was full")
		$display("     slow CPU: ring filled at %0d words, %0d in total, none lost",
			 WORDS - 1, expect_val);

		// ---- Error response ------------------------------------------------
		inject_err = 1'b1;
		@(negedge clk) feed_en = 1'b1;
		repeat (50) @(posedge clk);
		@(negedge clk) feed_en = 1'b0;
		wait_idle;
		cpu_read_all;
		`CHECK(err, "error response did not set err")

		// ---- en = 0 stops it; start clears err and the offsets --------------
		@(negedge clk) begin en = 1'b0; feed_en = 1'b1; end
		repeat (200) @(posedge clk);
		`CHECK(idle && wptr == rptr, "wrote with en = 0")
		`CHECK(f_full, "popped the FIFO with en = 0")
		@(negedge clk) begin feed_en = 1'b0; start = 1'b1; end
		@(negedge clk) start = 1'b0;
		rptr = 0;
		`CHECK(!err && wptr == 0, "start did not clear err and wptr")
		// The FIFO still holds the words pushed while en was 0.
		@(negedge clk) en = 1'b1;
		wait_idle;
		cpu_read_all;
		`CHECK(expect_val == feed_next, "words lost across stop and start")
		`CHECK(!err, "err set without an error response")

		sim_finish;
	end

	initial begin
		#5_000_000;
		`CHECK(0, "timeout")
		sim_finish;
	end
endmodule
