// SPDX-License-Identifier: GPL-2.0-only
/*
 * IIO driver for the LTC2308 ADC controller in the hw/adc FPGA design
 * (de10-nano-linux, milestone B step 6; streaming added in milestone C,
 * step C1).
 *
 * The ADC chip itself is driven by Verilog in the FPGA
 * (hw/ip/ltc2308/rtl/ltc2308_ctrl.v), which samples ADC_IN0 continuously.
 * This driver talks only to the register block in front of it
 * (hw/ip/ltc2308/rtl/ltc2308_regs.v), on the lightweight HPS-to-FPGA bridge:
 *
 *   0x00 ID      0x2308_0100: part 2308, version 1.0
 *   0x04 CTRL    [0] RUN, [1] IRQ_EN
 *   0x08 STATUS  [0] DRDY, [1] OVR; write 1 to clear
 *   0x0C DIV     sample period in 50 MHz cycles (FPGA clamps to >= 134)
 *   0x10 DATA0   latest ADC_IN0 sample, 12 bits, 1 mV per count
 *
 * The interrupt is a level: high while STATUS.DRDY and CTRL.IRQ_EN are both
 * set. Device tree: hw/adc/adc.dtso.
 *
 * What userspace sees, in /sys/bus/iio/devices/iio:deviceN/:
 *   name                       "ltc2308"
 *   in_voltage0_raw            one fresh sample (0..4095)
 *   in_voltage_scale           1: raw * scale = millivolts
 *   sampling_frequency         the FPGA's sample rate in Hz (read/write)
 *
 * One read of in_voltage0_raw:
 *
 *   read_raw()                         FPGA                    IRQ handler
 *   ----------                         ----                    -----------
 *   clear STATUS (stale DRDY)
 *   CTRL = RUN | IRQ_EN
 *   sleep on a completion ...          next sample: DRDY=1,
 *                                      irq line goes high -->  read DATA0
 *                                                              CTRL = RUN (IRQ_EN off)
 *                                                              clear DRDY: line low
 *   ... woken  <-------------------------------------------- complete()
 *   return the sample
 *
 * So each read costs exactly one interrupt, and the sample is newer than the
 * read call. Because the chip is pipelined, it can still have been converted
 * up to two sample periods before the read returns.
 *
 * Streaming (milestone C1). The device tree node's second register range
 * and interrupt are adc_stream (hw/ip/ltc2308/rtl/adc_stream.v), which keeps
 * every sample in a 1024-word FIFO:
 *
 *   0x00 ID        0x5354_0100: "ST", version 1.0 (1.1 adds DMA mode, below)
 *   0x04 CTRL      [0] EN (0 -> 1: empty the FIFO, SEQ = 0), [1] IRQ_EN,
 *                  [3] PATTERN (store SEQ[11:0] instead of the sample)
 *   0x08 STATUS    [0] THR (LEVEL >= THRESH, live), [1] OVF (write 1 to clear)
 *   0x0C LEVEL     words in the FIFO
 *   0x10 THRESH    LEVEL that raises the interrupt
 *   0x14 FIFO_DATA reading pops one word (0 if empty)
 *   0x18 SEQ       sequence number of the next sample
 *
 * Each word: [31:16] SEQ, [15] VALID, [14:12] channel, [11:0] sample.
 *
 * Userspace sees the standard IIO buffer:
 *   scan_elements/in_voltage0_en     1 to include the channel
 *   buffer/length, buffer/enable     size of the kernel FIFO, start/stop
 *   /dev/iio:deviceN                 the words, 4 bytes each
 *
 * The channel is 12 bits stored in 32 ("le:u12/32>>0"), so standard IIO
 * tools mask the sample out of each word. The upper bits are the sequence
 * number: sw/seqcheck reads them to prove no sample was lost.
 *
 *   buffer/enable = 1    THRESH = 512, CTRL = EN | IRQ_EN (fresh start)
 *   every 512 samples    FPGA: THR, irq line high --> threaded handler:
 *                                                     n = LEVEL
 *                                                     read n words (readsl)
 *                                                     push them to the buffer
 *                        LEVEL < THRESH: line low <-- (drained)
 *   buffer/enable = 0    CTRL = 0, then wait for a running drain to end
 *
 * DMA mode (milestone C step C4, adc_stream version 1.1 and later). The
 * FPGA writes the words itself into a ring buffer in DDR, through the
 * FPGA-to-HPS bridge, and interrupts once per block that has landed:
 *
 *   0x08 STATUS    [0] THR: a block landed (sticky, write 1 to clear),
 *                  [2] ERR: a write got an error response, [3] IDLE: no
 *                  write in flight
 *   0x20 DMA_BASE, 0x24 DMA_SIZE, 0x28 DMA_BLOCK   the ring (set while stopped)
 *   0x2C DMA_WPTR  offset below which every word has landed
 *   0x30 DMA_RPTR  offset this driver has read up to
 *
 *   probe                dma_alloc_coherent: guard | ring (256 KiB) | guard;
 *                        the guards are filled with a pattern
 *   buffer/enable = 1    BASE, SIZE, BLOCK (4 KiB); CTRL = EN | IRQ_EN | DMA
 *   every 4 KiB landed   irq --> threaded handler: clear THR, read WPTR,
 *                                push [RPTR, WPTR) to the buffer, write RPTR
 *   buffer/enable = 0    CTRL = 0, wait for IDLE, push the tail, check the
 *                        guards are untouched
 *
 * THR is cleared before WPTR is read, so a block that lands while the
 * handler works raises the line again. The ring is uncached
 * (dma_alloc_coherent on this CPU), so what the CPU reads is what the FPGA
 * wrote; the FPGA raises THR only after the write responses are back (see
 * docs/milestone-c.md, choice 7). The module parameter `dma` (default 1)
 * chooses DMA or FIFO mode at each buffer start.
 *
 * While the buffer runs, in_voltage0_raw returns -EBUSY (standard IIO).
 * Without a second range in the device tree (milestone B's overlay), the
 * driver works as before, with no buffer.
 *
 * Spectrum (milestone E4). The node's third register range and interrupt
 * are fft_regs (hw/ip/fft/rtl/fft_regs.v, version 1.1), the FFT in the
 * FPGA and its own DMA into a second ring. The driver registers a second
 * IIO device for it, named "ltc2308-fft":
 *
 *   0x04 CTRL      [0] EN, [1] WINDOW (Hann), [2] PATTERN, [3] FIR,
 *                  [4] IRQ_EN, [5] DMA (0 -> 1: fresh start; needs EN)
 *   0x18 STATUS    [0] BLK (a block landed, write 1 to clear), [1] OVF (a
 *                  frame skipped for lack of room), [2] ERR, [3] IDLE
 *   0x1C FRAME_DIV one frame in N goes to the ring
 *   0x20..0x30     DMA_BASE, SIZE, BLOCK, WPTR, RPTR as adc_stream's
 *   0x34 SENT, 0x38 LOST   frames put in the ring, frames skipped
 *
 * A frame is 512 bins x (re, im), 1024 words, 4 KiB: one block, one
 * interrupt. Each word: [31:24] the frame's number mod 256, [23:0] re or im
 * (signed). The buffer gives userspace these words as they are, frame after
 * frame (scan element "in_voltage0", 24 bits signed in 32), and sysfs:
 *
 *   window      hann | rect          fir         0 | 1 (31-tap low-pass)
 *   pattern     0 | 1 (test ramp)    frame_div   1..65535
 *   frames, cycles, lost             read only: frames computed, clocks
 *                                    the last one took, frames skipped
 *
 *   buffer/enable = 1    CTRL = 0, ring, FRAME_DIV, then CTRL = EN | DMA |
 *                        IRQ_EN | options: the FFT and the DMA start
 *                        together, so the first frame is number 0
 *   every frame landed   irq --> threaded handler: clear BLK, read WPTR,
 *                                push [RPTR, WPTR), write RPTR
 *   buffer/enable = 0    DMA off (the FFT keeps running), wait for IDLE,
 *                        push the tail, check the guards
 *
 * The handler checks every frame: the same number in all its 1024 words
 * (else "torn"), and the number FRAME_DIV after the last one (else a gap:
 * frames skipped, which LOST counts too). It logs the totals at stop.
 */

#include <linux/bits.h>
#include <linux/completion.h>
#include <linux/dma-mapping.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/jiffies.h>
#include <linux/ktime.h>
#include <linux/math64.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/sizes.h>

#include <linux/iio/buffer.h>
#include <linux/iio/iio.h>
#include <linux/iio/kfifo_buf.h>
#include <linux/iio/sysfs.h>

#define LTC2308_REG_ID		0x00
#define LTC2308_REG_CTRL	0x04
#define LTC2308_REG_STATUS	0x08
#define LTC2308_REG_DIV		0x0c
#define LTC2308_REG_DATA0	0x10

#define LTC2308_ID_PART		0x2308	/* ID[31:16] */
#define LTC2308_CTRL_RUN	BIT(0)
#define LTC2308_CTRL_IRQ_EN	BIT(1)
#define LTC2308_STATUS_DRDY	BIT(0)
#define LTC2308_STATUS_OVR	BIT(1)
#define LTC2308_DIV_MASK	GENMASK(23, 0)
#define LTC2308_DATA_MASK	GENMASK(11, 0)

/* The FPGA design clocks the controller from FPGA_CLK1_50. */
#define LTC2308_CLK_HZ		50000000U

/* adc_stream, the second register range. */
#define STREAM_REG_ID		0x00
#define STREAM_REG_CTRL		0x04
#define STREAM_REG_STATUS	0x08
#define STREAM_REG_LEVEL	0x0c
#define STREAM_REG_THRESH	0x10
#define STREAM_REG_FIFO		0x14
#define STREAM_REG_SEQ		0x18
#define STREAM_REG_DMA_BASE	0x20
#define STREAM_REG_DMA_SIZE	0x24
#define STREAM_REG_DMA_BLOCK	0x28
#define STREAM_REG_DMA_WPTR	0x2c
#define STREAM_REG_DMA_RPTR	0x30

#define STREAM_ID_PART		0x5354	/* "ST", ID[31:16] */
#define STREAM_CTRL_EN		BIT(0)
#define STREAM_CTRL_IRQ_EN	BIT(1)
#define STREAM_CTRL_DMA		BIT(2)
#define STREAM_CTRL_PATTERN	BIT(3)
#define STREAM_STATUS_THR	BIT(0)
#define STREAM_STATUS_OVF	BIT(1)
#define STREAM_STATUS_ERR	BIT(2)
#define STREAM_STATUS_IDLE	BIT(3)
#define STREAM_LEVEL_MASK	GENMASK(10, 0)
#define STREAM_WORD_VALID	BIT(15)
#define STREAM_FIFO_WORDS	1024
#define STREAM_THRESH		512	/* half the FIFO: 5 ms at 100 ksps */
#define STREAM_SEQ(w)		((w) >> 16)

/* DMA mode (docs/milestone-c.md, choice 3). */
#define DMA_RING_BYTES		SZ_256K	/* 2.6 s at 100 ksps */
#define DMA_BLOCK_BYTES		SZ_4K	/* 1024 samples: one interrupt */
#define DMA_GUARD_BYTES		SZ_4K	/* before and after the ring */
#define DMA_GUARD_WORD		0xa5c3a5c3	/* never a sample: VALID clear */
#define DMA_IDLE_TIMEOUT_US	10000

/* fft_regs (milestone E4), the third register range */
#define FFT_REG_ID		0x00
#define FFT_REG_CTRL		0x04
#define FFT_REG_FRAMES		0x08
#define FFT_REG_CYCLES		0x0c
#define FFT_REG_STATUS		0x18
#define FFT_REG_DIV		0x1c
#define FFT_REG_DMA_BASE	0x20
#define FFT_REG_DMA_SIZE	0x24
#define FFT_REG_DMA_BLOCK	0x28
#define FFT_REG_DMA_WPTR	0x2c
#define FFT_REG_DMA_RPTR	0x30
#define FFT_REG_SENT		0x34
#define FFT_REG_LOST		0x38

#define FFT_ID_PART		0x4646	/* "FF", ID[31:16] */
#define FFT_ID_DMA		0x0101	/* version 1.1 added the DMA */
#define FFT_CTRL_EN		BIT(0)
#define FFT_CTRL_WINDOW		BIT(1)
#define FFT_CTRL_PATTERN	BIT(2)
#define FFT_CTRL_FIR		BIT(3)
#define FFT_CTRL_IRQ_EN		BIT(4)
#define FFT_CTRL_DMA		BIT(5)
#define FFT_CTRL_OPTS		(FFT_CTRL_WINDOW | FFT_CTRL_PATTERN | FFT_CTRL_FIR)
#define FFT_STATUS_BLK		BIT(0)
#define FFT_STATUS_OVF		BIT(1)
#define FFT_STATUS_ERR		BIT(2)
#define FFT_STATUS_IDLE		BIT(3)
#define FFT_DIV_MASK		GENMASK(15, 0)

#define FFT_FRAME_WORDS		1024	/* 512 bins x (re, im) */
#define FFT_FRAME_BYTES		(FFT_FRAME_WORDS * 4)
#define FFT_RING_BYTES		(16 * FFT_FRAME_BYTES)	/* 64 KiB */
#define FFT_TAG(w)		((w) >> 24)

static bool pattern;
module_param(pattern, bool, 0644);
MODULE_PARM_DESC(pattern,
		 "Stream test data (the sequence number) instead of ADC samples; read when the buffer starts");

static bool bounce = true;
module_param(bounce, bool, 0644);
MODULE_PARM_DESC(bounce,
		 "DMA mode: memcpy each stretch of the uncached ring to a cached buffer before reading it word by word (C7 measurement)");

static bool dma = true;
module_param(dma, bool, 0644);
MODULE_PARM_DESC(dma,
		 "Stream by DMA into a ring in memory (1) or through the FIFO (0), if the FPGA has DMA; read when the buffer starts");

struct ltc2308 {
	void __iomem *base;
	struct completion done;	/* the IRQ handler took a sample */
	struct mutex lock;	/* one read (or rate change) at a time */
	u32 sample;		/* written by the IRQ handler */

	struct platform_device *pdev;
	void __iomem *stream;	/* adc_stream, or NULL (no buffer) */
	int stream_irq;
	u64 words;		/* pushed since the buffer started */
	u32 overflows;		/* times OVF was found set */
	u64 work_ns;		/* time in the handlers' copy loops (C7) */
	u32 fifo[STREAM_FIFO_WORDS];	/* one drain, read by readsl() */

	/* DMA mode: only if the FPGA has it (adc_stream 1.1 and later). */
	bool dma_hw;		/* the FPGA has DMA (STATUS.IDLE exists) */
	bool has_dma;		/* ...and the ring is allocated */
	bool dma_on;		/* this buffer run uses DMA */
	void *dma_buf;		/* guard | ring | guard, uncached */
	dma_addr_t dma_buf_addr;
	u32 *ring;		/* dma_buf + DMA_GUARD_BYTES */
	u32 rptr;		/* byte offset read up to */
	u16 next_seq;		/* SEQ the next word should have */
	u64 blocks;		/* interrupts that found data */
	u32 seq_gaps;		/* jumps in SEQ (lost samples) */
	u64 seq_lost;		/* samples missing across those jumps */
	u32 invalid;		/* ring words with VALID clear */
	bool err_seen;
};

/* The second IIO device, "ltc2308-fft" (milestone E4). */
struct ltc2308_fft {
	struct device *dev;	/* the platform device */
	void __iomem *regs;	/* fft_regs */
	int irq;
	struct mutex lock;	/* CTRL read-modify-write */
	u32 opts;		/* WINDOW, PATTERN, FIR: kept while stopped too */
	u32 frame_div;

	void *dma_buf;		/* guard | ring | guard, uncached */
	dma_addr_t dma_buf_addr;
	u32 *ring;
	u32 rptr;
	u32 frame[FFT_FRAME_WORDS];	/* one frame, copied out of the ring */
	u32 fw;			/* words of the frame gathered so far */
	int last_tag;		/* -1: no frame yet */
	u64 frames;		/* whole frames pushed since the start */
	u32 gaps;		/* frame numbers that jumped */
	u32 torn;		/* frames whose words disagree on the number */
	u32 overflows;		/* times OVF was found set */
	bool err_seen;
};

static irqreturn_t ltc2308_irq(int irq, void *data)
{
	struct ltc2308 *st = data;

	if (!(readl(st->base + LTC2308_REG_STATUS) & LTC2308_STATUS_DRDY))
		return IRQ_NONE;

	st->sample = readl(st->base + LTC2308_REG_DATA0) & LTC2308_DATA_MASK;
	/* Drop the level: IRQ_EN off, so the next samples don't interrupt... */
	writel(LTC2308_CTRL_RUN, st->base + LTC2308_REG_CTRL);
	/* ...and DRDY cleared, which lowers the line now. */
	writel(LTC2308_STATUS_DRDY | LTC2308_STATUS_OVR,
	       st->base + LTC2308_REG_STATUS);
	complete(&st->done);
	return IRQ_HANDLED;
}

/* Sample period in 50 MHz cycles (never 0: the FPGA keeps it >= 134). */
static u32 ltc2308_div(struct ltc2308 *st)
{
	return readl(st->base + LTC2308_REG_DIV) & LTC2308_DIV_MASK;
}

/* Twice the sample period plus 10 ms of slack for scheduling. */
static unsigned long ltc2308_timeout(struct ltc2308 *st)
{
	u32 div = ltc2308_div(st);
	unsigned int period_us = div / (LTC2308_CLK_HZ / 1000000);

	return usecs_to_jiffies(2 * period_us) + msecs_to_jiffies(10);
}

static int ltc2308_read_sample(struct ltc2308 *st, int *val)
{
	long left;

	reinit_completion(&st->done);
	/* Forget a sample that came before this read, then arm the IRQ. */
	writel(LTC2308_STATUS_DRDY | LTC2308_STATUS_OVR,
	       st->base + LTC2308_REG_STATUS);
	writel(LTC2308_CTRL_RUN | LTC2308_CTRL_IRQ_EN,
	       st->base + LTC2308_REG_CTRL);

	left = wait_for_completion_interruptible_timeout(&st->done,
							 ltc2308_timeout(st));
	if (left <= 0) {
		/* No interrupt: disarm it, so it can't fire after we return. */
		writel(LTC2308_CTRL_RUN, st->base + LTC2308_REG_CTRL);
		return left ? left : -ETIMEDOUT;
	}
	*val = st->sample;
	return 0;
}

static int ltc2308_read_raw(struct iio_dev *indio_dev,
			    struct iio_chan_spec const *chan,
			    int *val, int *val2, long mask)
{
	struct ltc2308 *st = iio_priv(indio_dev);
	int ret;

	switch (mask) {
	case IIO_CHAN_INFO_RAW:
		/* Not while the buffer runs: -EBUSY, as IIO drivers do. */
		if (!iio_device_claim_direct(indio_dev))
			return -EBUSY;
		mutex_lock(&st->lock);
		ret = ltc2308_read_sample(st, val);
		mutex_unlock(&st->lock);
		iio_device_release_direct(indio_dev);
		return ret ? ret : IIO_VAL_INT;

	case IIO_CHAN_INFO_SCALE:
		/* IIO voltages are in millivolts: 4.096 V / 4096 = 1 mV. */
		*val = 1;
		return IIO_VAL_INT;

	case IIO_CHAN_INFO_SAMP_FREQ:
		*val = LTC2308_CLK_HZ / ltc2308_div(st);
		return IIO_VAL_INT;

	default:
		return -EINVAL;
	}
}

static int ltc2308_write_raw(struct iio_dev *indio_dev,
			     struct iio_chan_spec const *chan,
			     int val, int val2, long mask)
{
	struct ltc2308 *st = iio_priv(indio_dev);

	if (mask != IIO_CHAN_INFO_SAMP_FREQ)
		return -EINVAL;
	if (val <= 0 || val2 != 0)
		return -EINVAL;

	/*
	 * The FPGA raises a too-small period to its minimum (about 373 kHz);
	 * the slowest is 2^24 - 1 cycles (about 3 Hz).
	 */
	mutex_lock(&st->lock);
	writel(min_t(u32, LTC2308_CLK_HZ / val, LTC2308_DIV_MASK),
	       st->base + LTC2308_REG_DIV);
	mutex_unlock(&st->lock);
	return 0;
}

static const struct iio_info ltc2308_info = {
	.read_raw = ltc2308_read_raw,
	.write_raw = ltc2308_write_raw,
};

static const struct iio_chan_spec ltc2308_channels[] = {
	{
		.type = IIO_VOLTAGE,
		.indexed = 1,
		.channel = 0,
		.info_mask_separate = BIT(IIO_CHAN_INFO_RAW),
		.info_mask_shared_by_type = BIT(IIO_CHAN_INFO_SCALE),
		.info_mask_shared_by_all = BIT(IIO_CHAN_INFO_SAMP_FREQ),
		/* In the buffer: the whole FPGA word, the sample in [11:0]. */
		.scan_index = 0,
		.scan_type = {
			.sign = 'u',
			.realbits = 12,
			.storagebits = 32,
			.shift = 0,
			.endianness = IIO_CPU,
		},
	},
};

static const unsigned long ltc2308_scan_masks[] = { BIT(0), 0 };

/* ---- Streaming (adc_stream) ------------------------------------------- */

/*
 * Threaded handler: the line is a level that stays high until the FIFO is
 * below THRESH, so IRQF_ONESHOT keeps it masked while this drains it.
 * Samples keep arriving meanwhile; LEVEL is read once, and anything that
 * comes in after that waits for the next interrupt.
 */
static void ltc2308_check_ovf(struct iio_dev *indio_dev, u32 status)
{
	struct ltc2308 *st = iio_priv(indio_dev);

	if (status & STREAM_STATUS_OVF) {
		st->overflows++;
		dev_warn_ratelimited(indio_dev->dev.parent,
				     "stream FIFO overflowed: samples lost\n");
		writel(STREAM_STATUS_OVF, st->stream + STREAM_REG_STATUS);
	}
}

/*
 * Push the ring words in [rptr, wptr) and hand them back to the FPGA by
 * moving RPTR. Every word is checked: VALID set and SEQ one more than the
 * last. A jump is counted (the FPGA dropped samples, OVF says so too), not
 * fatal: the stream goes on.
 */
static void ltc2308_dma_take(struct iio_dev *indio_dev, u32 wptr)
{
	struct ltc2308 *st = iio_priv(indio_dev);
	u64 t0 = ktime_get_ns();
	const u32 *src;
	u32 w, seq, end, n, i;

	if (wptr >= DMA_RING_BYTES || (wptr & 3)) {
		dev_err_ratelimited(indio_dev->dev.parent,
				    "DMA_WPTR 0x%x outside the ring\n", wptr);
		return;
	}
	while (st->rptr != wptr) {
		/* One stretch: up to the wrap, at most a bounce buffer's worth. */
		end = wptr > st->rptr ? wptr : DMA_RING_BYTES;
		n = min_t(u32, (end - st->rptr) / 4, STREAM_FIFO_WORDS);
		src = &st->ring[st->rptr / 4];
		if (bounce) {
			/* Burst loads from uncached memory, then cached reads. */
			memcpy(st->fifo, src, n * 4);
			src = st->fifo;
		}
		st->rptr = (st->rptr + n * 4) % DMA_RING_BYTES;

		for (i = 0; i < n; i++) {
			w = READ_ONCE(src[i]);
			if (!(w & STREAM_WORD_VALID)) {
				st->invalid++;
				continue;
			}
			seq = STREAM_SEQ(w);
			if (seq != st->next_seq) {
				st->seq_gaps++;
				st->seq_lost += (u16)(seq - st->next_seq);
			}
			st->next_seq = seq + 1;
			iio_push_to_buffers(indio_dev, &w);
			st->words++;
		}
	}
	writel(st->rptr, st->stream + STREAM_REG_DMA_RPTR);
	st->work_ns += ktime_get_ns() - t0;
}

static irqreturn_t ltc2308_dma_thread(struct iio_dev *indio_dev)
{
	struct ltc2308 *st = iio_priv(indio_dev);
	u32 status, wptr;

	status = readl(st->stream + STREAM_REG_STATUS);
	if (!(status & STREAM_STATUS_THR))
		return IRQ_NONE;
	/* Clear first: a block landing from here on raises the line again. */
	writel(STREAM_STATUS_THR, st->stream + STREAM_REG_STATUS);
	wptr = readl(st->stream + STREAM_REG_DMA_WPTR);
	ltc2308_dma_take(indio_dev, wptr);
	st->blocks++;

	if ((status & STREAM_STATUS_ERR) && !st->err_seen) {
		st->err_seen = true;
		dev_err(indio_dev->dev.parent,
			"DMA write got an error response (bridge or SDRAM port)\n");
	}
	ltc2308_check_ovf(indio_dev, status);
	return IRQ_HANDLED;
}

static irqreturn_t ltc2308_stream_thread(int irq, void *data)
{
	struct iio_dev *indio_dev = data;
	struct ltc2308 *st = iio_priv(indio_dev);
	u32 status, n, i;
	u64 t0;

	if (st->dma_on)
		return ltc2308_dma_thread(indio_dev);
	t0 = ktime_get_ns();

	status = readl(st->stream + STREAM_REG_STATUS);
	n = readl(st->stream + STREAM_REG_LEVEL) & STREAM_LEVEL_MASK;
	if (!(status & STREAM_STATUS_THR) && n == 0)
		return IRQ_NONE;
	n = min_t(u32, n, STREAM_FIFO_WORDS);

	/*
	 * readsl(): n reads of the same address, no barrier between them.
	 * FIFO_DATA pops on every read, so this is the whole transfer.
	 */
	readsl(st->stream + STREAM_REG_FIFO, st->fifo, n);

	for (i = 0; i < n; i++) {
		if (!(st->fifo[i] & STREAM_WORD_VALID))
			break;	/* can't happen: LEVEL said it was there */
		iio_push_to_buffers(indio_dev, &st->fifo[i]);
	}
	st->words += i;
	st->work_ns += ktime_get_ns() - t0;
	ltc2308_check_ovf(indio_dev, status);
	return IRQ_HANDLED;
}

/* Handler copy time per sample, in ns (C7: where the CPU time goes). */
static u32 ltc2308_ns_per_sample(struct ltc2308 *st)
{
	return st->words ? (u32)div64_u64(st->work_ns, st->words) : 0;
}

/* CTRL = 0 and wait until no DMA write is in flight. */
static int ltc2308_stream_halt(struct ltc2308 *st)
{
	u32 status;

	writel(0, st->stream + STREAM_REG_CTRL);
	if (!st->dma_hw)
		return 0;	/* version 1.0: no DMA, nothing in flight */
	return readl_poll_timeout(st->stream + STREAM_REG_STATUS, status,
				  status & STREAM_STATUS_IDLE, 10,
				  DMA_IDLE_TIMEOUT_US);
}

/* Guard words changed since probe (0: the FPGA stayed inside the ring). */
static unsigned int ltc2308_guard_check(struct ltc2308 *st)
{
	u32 *buf = st->dma_buf;
	unsigned int i, n = DMA_GUARD_BYTES / 4, bad = 0;
	u32 *after = buf + (DMA_GUARD_BYTES + DMA_RING_BYTES) / 4;

	for (i = 0; i < n; i++) {
		bad += READ_ONCE(buf[i]) != DMA_GUARD_WORD;
		bad += READ_ONCE(after[i]) != DMA_GUARD_WORD;
	}
	return bad;
}

static int ltc2308_buffer_postenable(struct iio_dev *indio_dev)
{
	struct ltc2308 *st = iio_priv(indio_dev);
	u32 ctrl = STREAM_CTRL_EN | STREAM_CTRL_IRQ_EN;

	if (pattern)
		ctrl |= STREAM_CTRL_PATTERN;
	st->words = 0;
	st->overflows = 0;
	st->work_ns = 0;
	st->dma_on = st->has_dma && dma;
	if (st->dma_on) {
		/* The ring's shape only takes writes while stopped and idle. */
		if (ltc2308_stream_halt(st))
			return -EBUSY;
		st->rptr = 0;
		st->next_seq = 0;
		st->blocks = 0;
		st->seq_gaps = 0;
		st->seq_lost = 0;
		st->invalid = 0;
		st->err_seen = false;
		writel((u32)st->dma_buf_addr + DMA_GUARD_BYTES,
		       st->stream + STREAM_REG_DMA_BASE);
		writel(DMA_RING_BYTES, st->stream + STREAM_REG_DMA_SIZE);
		writel(DMA_BLOCK_BYTES, st->stream + STREAM_REG_DMA_BLOCK);
		ctrl |= STREAM_CTRL_DMA;
	}
	writel(STREAM_THRESH, st->stream + STREAM_REG_THRESH);
	/* EN was 0, so this is a fresh start: empty FIFO, SEQ from 0. */
	writel(ctrl, st->stream + STREAM_REG_CTRL);
	return 0;
}

/*
 * After this returns, the IIO core unlinks the buffer and may free it, and
 * iio_push_to_buffers() walks that list without a lock. So: stop the FPGA
 * (no new interrupt), then wait for a drain that is still running to end.
 * Only then are st->words and st->overflows final.
 */
static int ltc2308_buffer_predisable(struct iio_dev *indio_dev)
{
	struct ltc2308 *st = iio_priv(indio_dev);

	struct device *dev = indio_dev->dev.parent;
	int idle;

	idle = ltc2308_stream_halt(st);
	synchronize_irq(st->stream_irq);
	if (!st->dma_on) {
		dev_info(dev, "stream stopped: %llu samples pushed, %u overflows, handler %u ns/sample\n",
			 st->words, st->overflows, ltc2308_ns_per_sample(st));
		return 0;
	}

	if (idle)
		dev_err(dev, "DMA not idle %u us after stopping\n",
			DMA_IDLE_TIMEOUT_US);
	else	/* the words that landed after the last block */
		ltc2308_dma_take(indio_dev,
				 readl(st->stream + STREAM_REG_DMA_WPTR));
	dev_info(dev,
		 "DMA stream stopped: %llu samples pushed, %llu blocks, %u overflows, %u SEQ gaps (%llu lost), %u invalid, guard words changed: %u, handler %u ns/sample%s\n",
		 st->words, st->blocks, st->overflows, st->seq_gaps,
		 st->seq_lost, st->invalid, ltc2308_guard_check(st),
		 ltc2308_ns_per_sample(st),
		 st->err_seen ? ", WRITE ERRORS" : "");
	return 0;
}

static const struct iio_buffer_setup_ops ltc2308_buffer_ops = {
	.postenable = ltc2308_buffer_postenable,
	.predisable = ltc2308_buffer_predisable,
};

/* Runs before the ring is freed (registered after it was allocated). */
static void ltc2308_stream_stop(void *data)
{
	struct ltc2308 *st = data;

	if (ltc2308_stream_halt(st) && st->has_dma)
		dev_crit(&st->pdev->dev, "DMA still busy while freeing its ring\n");
}

/*
 * DMA ring, with a guard block on each side filled with a pattern, so a
 * write outside the ring shows when the stream stops. 264 KiB: well inside
 * the 4 MiB the page allocator can give without CMA.
 */
static int ltc2308_dma_probe(struct device *dev, struct ltc2308 *st)
{
	size_t len = DMA_RING_BYTES + 2 * DMA_GUARD_BYTES;
	u32 *buf;
	unsigned int i;
	int ret;

	/* The FPGA master's address is 32 bits; SDRAM is the bottom 1 GiB. */
	ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
	if (ret)
		return ret;
	st->dma_buf = dmam_alloc_coherent(dev, len, &st->dma_buf_addr,
					  GFP_KERNEL);
	if (!st->dma_buf)
		return -ENOMEM;
	buf = st->dma_buf;
	for (i = 0; i < len / 4; i++)
		buf[i] = DMA_GUARD_WORD;
	st->ring = buf + DMA_GUARD_BYTES / 4;
	st->has_dma = true;
	return 0;
}

/*
 * Set up the buffer if the device tree gives adc_stream (entry 1). Returns
 * 0 with st->stream NULL if it doesn't: milestone B's overlay.
 */
static int ltc2308_stream_probe(struct platform_device *pdev,
				struct iio_dev *indio_dev)
{
	struct device *dev = &pdev->dev;
	struct ltc2308 *st = iio_priv(indio_dev);
	struct resource *res;
	u32 id;
	int irq, ret;

	res = platform_get_resource(pdev, IORESOURCE_MEM, 1);
	if (!res)
		return 0;
	st->stream = devm_ioremap_resource(dev, res);
	if (IS_ERR(st->stream))
		return PTR_ERR(st->stream);

	id = readl(st->stream + STREAM_REG_ID);
	if ((id >> 16) != STREAM_ID_PART)
		return dev_err_probe(dev, -ENODEV,
				     "unexpected stream ID 0x%08x (wrong FPGA design?)\n", id);

	/* Known state: stopped, OVF clear, no DMA write in flight. */
	st->pdev = pdev;
	st->dma_hw = (id & 0xffff) >= 0x0101;	/* version 1.1 added DMA */
	if (ltc2308_stream_halt(st))
		return dev_err_probe(dev, -EBUSY, "stream DMA not idle\n");
	writel(STREAM_STATUS_OVF | STREAM_STATUS_THR,
	       st->stream + STREAM_REG_STATUS);

	if (st->dma_hw) {
		ret = ltc2308_dma_probe(dev, st);
		if (ret)
			return dev_err_probe(dev, ret, "can't allocate the DMA ring\n");
	}
	/* After the ring: devm runs this first, before freeing it. */
	ret = devm_add_action_or_reset(dev, ltc2308_stream_stop, st);
	if (ret)
		return ret;

	irq = platform_get_irq(pdev, 1);
	if (irq < 0)
		return irq;
	st->stream_irq = irq;
	ret = devm_request_threaded_irq(dev, irq, NULL, ltc2308_stream_thread,
					IRQF_ONESHOT, "ltc2308-stream", indio_dev);
	if (ret)
		return dev_err_probe(dev, ret, "can't request stream IRQ %d\n", irq);

	ret = devm_iio_kfifo_buffer_setup(dev, indio_dev, &ltc2308_buffer_ops);
	if (ret)
		return ret;
	indio_dev->available_scan_masks = ltc2308_scan_masks;

	dev_info(dev, "stream v%u.%u, %u-word FIFO, IRQ %d\n",
		 (id >> 8) & 0xff, id & 0xff, STREAM_FIFO_WORDS, irq);
	if (st->has_dma)
		dev_info(dev, "DMA ring %u KiB at %pad, %u KiB blocks\n",
			 DMA_RING_BYTES / SZ_1K, &st->dma_buf_addr,
			 DMA_BLOCK_BYTES / SZ_1K);
	return 0;
}

/* ---- Spectrum: the second IIO device, "ltc2308-fft" (milestone E4) ------ */

/* CTRL as it should be: the FFT always on, the DMA only while streaming. */
static void ltc2308_fft_ctrl(struct ltc2308_fft *f, bool dma_on)
{
	u32 ctrl = FFT_CTRL_EN | f->opts;

	if (dma_on)
		ctrl |= FFT_CTRL_DMA | FFT_CTRL_IRQ_EN;
	writel(ctrl, f->regs + FFT_REG_CTRL);
}

/* DMA off (the FFT keeps running) and wait until no write is in flight. */
static int ltc2308_fft_halt(struct ltc2308_fft *f)
{
	u32 status;

	ltc2308_fft_ctrl(f, false);
	return readl_poll_timeout(f->regs + FFT_REG_STATUS, status,
				  status & FFT_STATUS_IDLE, 10,
				  DMA_IDLE_TIMEOUT_US);
}

/*
 * A whole frame is in f->frame: check it and push its 1024 words. A torn
 * frame (words from two frames) can't happen while the FPGA keeps its
 * rule; it is counted and dropped, not pushed.
 */
static void ltc2308_fft_push(struct iio_dev *indio_dev)
{
	struct ltc2308_fft *f = iio_priv(indio_dev);
	u32 tag = FFT_TAG(f->frame[0]);
	unsigned int i;

	for (i = 1; i < FFT_FRAME_WORDS; i++) {
		if (FFT_TAG(f->frame[i]) != tag) {
			f->torn++;
			return;
		}
	}
	if (f->last_tag >= 0 && tag != ((f->last_tag + f->frame_div) & 0xff))
		f->gaps++;
	f->last_tag = tag;
	for (i = 0; i < FFT_FRAME_WORDS; i++)
		iio_push_to_buffers(indio_dev, &f->frame[i]);
	f->frames++;
}

/* Gather [rptr, wptr) into frames, push each whole one, move RPTR. */
static void ltc2308_fft_take(struct iio_dev *indio_dev, u32 wptr)
{
	struct ltc2308_fft *f = iio_priv(indio_dev);
	u32 end, n;

	if (wptr >= FFT_RING_BYTES || (wptr & 3)) {
		dev_err_ratelimited(f->dev, "FFT DMA_WPTR 0x%x outside the ring\n",
				    wptr);
		return;
	}
	while (f->rptr != wptr) {
		end = wptr > f->rptr ? wptr : FFT_RING_BYTES;
		n = min_t(u32, (end - f->rptr) / 4, FFT_FRAME_WORDS - f->fw);
		/* Burst loads from the uncached ring into a cached frame. */
		memcpy(&f->frame[f->fw], &f->ring[f->rptr / 4], n * 4);
		f->fw += n;
		f->rptr = (f->rptr + n * 4) % FFT_RING_BYTES;
		if (f->fw == FFT_FRAME_WORDS) {
			ltc2308_fft_push(indio_dev);
			f->fw = 0;
		}
	}
	writel(f->rptr, f->regs + FFT_REG_DMA_RPTR);
}

static irqreturn_t ltc2308_fft_thread(int irq, void *data)
{
	struct iio_dev *indio_dev = data;
	struct ltc2308_fft *f = iio_priv(indio_dev);
	u32 status;

	status = readl(f->regs + FFT_REG_STATUS);
	if (!(status & FFT_STATUS_BLK))
		return IRQ_NONE;
	/* Clear first: a frame landing from here on raises the line again. */
	writel(FFT_STATUS_BLK, f->regs + FFT_REG_STATUS);
	ltc2308_fft_take(indio_dev, readl(f->regs + FFT_REG_DMA_WPTR));

	if (status & FFT_STATUS_OVF) {
		f->overflows++;
		writel(FFT_STATUS_OVF, f->regs + FFT_REG_STATUS);
	}
	if ((status & FFT_STATUS_ERR) && !f->err_seen) {
		f->err_seen = true;
		dev_err(f->dev, "FFT DMA write got an error response\n");
	}
	return IRQ_HANDLED;
}

/* Guard words changed since probe (0: the FPGA stayed inside the ring). */
static unsigned int ltc2308_fft_guard_check(struct ltc2308_fft *f)
{
	u32 *buf = f->dma_buf;
	u32 *after = buf + (DMA_GUARD_BYTES + FFT_RING_BYTES) / 4;
	unsigned int i, bad = 0;

	for (i = 0; i < DMA_GUARD_BYTES / 4; i++) {
		bad += READ_ONCE(buf[i]) != DMA_GUARD_WORD;
		bad += READ_ONCE(after[i]) != DMA_GUARD_WORD;
	}
	return bad;
}

static int ltc2308_fft_postenable(struct iio_dev *indio_dev)
{
	struct ltc2308_fft *f = iio_priv(indio_dev);
	int ret = 0;

	mutex_lock(&f->lock);
	if (ltc2308_fft_halt(f)) {
		ret = -EBUSY;
		goto out;
	}
	f->rptr = 0;
	f->fw = 0;
	f->last_tag = -1;
	f->frames = 0;
	f->gaps = 0;
	f->torn = 0;
	f->overflows = 0;
	f->err_seen = false;
	/* EN = 0 resets the FFT: the first frame after the start is number 0. */
	writel(0, f->regs + FFT_REG_CTRL);
	writel((u32)f->dma_buf_addr + DMA_GUARD_BYTES,
	       f->regs + FFT_REG_DMA_BASE);
	writel(FFT_RING_BYTES, f->regs + FFT_REG_DMA_SIZE);
	writel(FFT_FRAME_BYTES, f->regs + FFT_REG_DMA_BLOCK);
	writel(f->frame_div, f->regs + FFT_REG_DIV);
	writel(FFT_STATUS_BLK | FFT_STATUS_OVF, f->regs + FFT_REG_STATUS);
	ltc2308_fft_ctrl(f, true);	/* the fresh start */
out:
	mutex_unlock(&f->lock);
	return ret;
}

static int ltc2308_fft_predisable(struct iio_dev *indio_dev)
{
	struct ltc2308_fft *f = iio_priv(indio_dev);
	int idle;

	mutex_lock(&f->lock);
	idle = ltc2308_fft_halt(f);
	mutex_unlock(&f->lock);
	synchronize_irq(f->irq);
	if (idle)
		dev_err(f->dev, "FFT DMA not idle %u us after stopping\n",
			DMA_IDLE_TIMEOUT_US);
	else	/* frames that landed after the last interrupt */
		ltc2308_fft_take(indio_dev,
				 readl(f->regs + FFT_REG_DMA_WPTR));
	dev_info(f->dev,
		 "FFT stream stopped: %llu frames pushed, %u gaps, %u torn, %u lost (FPGA), %u overflows, guard words changed: %u%s\n",
		 f->frames, f->gaps, f->torn, readl(f->regs + FFT_REG_LOST),
		 f->overflows, ltc2308_fft_guard_check(f),
		 f->err_seen ? ", WRITE ERRORS" : "");
	return 0;
}

static const struct iio_buffer_setup_ops ltc2308_fft_buffer_ops = {
	.postenable = ltc2308_fft_postenable,
	.predisable = ltc2308_fft_predisable,
};

/* ---- sysfs: window, fir, pattern, frame_div; frames, cycles, lost ---- */

static ssize_t ltc2308_fft_window_show(struct device *dev,
				       struct device_attribute *attr, char *buf)
{
	struct ltc2308_fft *f = iio_priv(dev_to_iio_dev(dev));

	return sysfs_emit(buf, "%s\n",
			  f->opts & FFT_CTRL_WINDOW ? "hann" : "rect");
}

static ssize_t ltc2308_fft_window_store(struct device *dev,
					struct device_attribute *attr,
					const char *buf, size_t len)
{
	struct iio_dev *indio_dev = dev_to_iio_dev(dev);
	struct ltc2308_fft *f = iio_priv(indio_dev);
	bool hann;

	if (sysfs_streq(buf, "hann"))
		hann = true;
	else if (sysfs_streq(buf, "rect"))
		hann = false;
	else
		return -EINVAL;
	mutex_lock(&f->lock);
	f->opts = hann ? f->opts | FFT_CTRL_WINDOW : f->opts & ~FFT_CTRL_WINDOW;
	ltc2308_fft_ctrl(f, iio_buffer_enabled(indio_dev));
	mutex_unlock(&f->lock);
	return len;
}

/* fir and pattern: one CTRL bit each, in this_attr->address. */
static ssize_t ltc2308_fft_bit_show(struct device *dev,
				    struct device_attribute *attr, char *buf)
{
	struct ltc2308_fft *f = iio_priv(dev_to_iio_dev(dev));
	u32 bit = to_iio_dev_attr(attr)->address;

	return sysfs_emit(buf, "%d\n", !!(f->opts & bit));
}

static ssize_t ltc2308_fft_bit_store(struct device *dev,
				     struct device_attribute *attr,
				     const char *buf, size_t len)
{
	struct iio_dev *indio_dev = dev_to_iio_dev(dev);
	struct ltc2308_fft *f = iio_priv(indio_dev);
	u32 bit = to_iio_dev_attr(attr)->address;
	bool on;
	int ret;

	ret = kstrtobool(buf, &on);
	if (ret)
		return ret;
	mutex_lock(&f->lock);
	f->opts = on ? f->opts | bit : f->opts & ~bit;
	ltc2308_fft_ctrl(f, iio_buffer_enabled(indio_dev));
	mutex_unlock(&f->lock);
	return len;
}

static ssize_t ltc2308_fft_frame_div_show(struct device *dev,
					  struct device_attribute *attr,
					  char *buf)
{
	struct ltc2308_fft *f = iio_priv(dev_to_iio_dev(dev));

	return sysfs_emit(buf, "%u\n", f->frame_div);
}

/* Only while stopped: the gap check needs one FRAME_DIV per run. */
static ssize_t ltc2308_fft_frame_div_store(struct device *dev,
					   struct device_attribute *attr,
					   const char *buf, size_t len)
{
	struct iio_dev *indio_dev = dev_to_iio_dev(dev);
	struct ltc2308_fft *f = iio_priv(indio_dev);
	u32 div;
	int ret;

	ret = kstrtou32(buf, 0, &div);
	if (ret)
		return ret;
	if (div < 1 || div > FFT_DIV_MASK)
		return -EINVAL;
	if (!iio_device_claim_direct(indio_dev))
		return -EBUSY;
	f->frame_div = div;
	iio_device_release_direct(indio_dev);
	return len;
}

/* Read-only counters straight from the FPGA, by register offset. */
static ssize_t ltc2308_fft_reg_show(struct device *dev,
				    struct device_attribute *attr, char *buf)
{
	struct ltc2308_fft *f = iio_priv(dev_to_iio_dev(dev));

	return sysfs_emit(buf, "%u\n",
			  readl(f->regs + to_iio_dev_attr(attr)->address));
}

static IIO_DEVICE_ATTR(window, 0644, ltc2308_fft_window_show,
		       ltc2308_fft_window_store, 0);
static IIO_DEVICE_ATTR(fir, 0644, ltc2308_fft_bit_show,
		       ltc2308_fft_bit_store, FFT_CTRL_FIR);
static IIO_DEVICE_ATTR(pattern, 0644, ltc2308_fft_bit_show,
		       ltc2308_fft_bit_store, FFT_CTRL_PATTERN);
static IIO_DEVICE_ATTR(frame_div, 0644, ltc2308_fft_frame_div_show,
		       ltc2308_fft_frame_div_store, 0);
static IIO_DEVICE_ATTR(frames, 0444, ltc2308_fft_reg_show, NULL,
		       FFT_REG_FRAMES);
static IIO_DEVICE_ATTR(cycles, 0444, ltc2308_fft_reg_show, NULL,
		       FFT_REG_CYCLES);
static IIO_DEVICE_ATTR(lost, 0444, ltc2308_fft_reg_show, NULL,
		       FFT_REG_LOST);

static struct attribute *ltc2308_fft_attrs[] = {
	&iio_dev_attr_window.dev_attr.attr,
	&iio_dev_attr_fir.dev_attr.attr,
	&iio_dev_attr_pattern.dev_attr.attr,
	&iio_dev_attr_frame_div.dev_attr.attr,
	&iio_dev_attr_frames.dev_attr.attr,
	&iio_dev_attr_cycles.dev_attr.attr,
	&iio_dev_attr_lost.dev_attr.attr,
	NULL
};

static const struct attribute_group ltc2308_fft_attr_group = {
	.attrs = ltc2308_fft_attrs,
};

static const struct iio_info ltc2308_fft_info = {
	.attrs = &ltc2308_fft_attr_group,
};

static const struct iio_chan_spec ltc2308_fft_channels[] = {
	{
		.type = IIO_VOLTAGE,
		.indexed = 1,
		.channel = 0,
		/* The whole ring word: re or im in [23:0], the frame number above. */
		.scan_index = 0,
		.scan_type = {
			.sign = 's',
			.realbits = 24,
			.storagebits = 32,
			.shift = 0,
			.endianness = IIO_CPU,
		},
	},
};

/* Runs before the ring is freed (registered after it was allocated). */
static void ltc2308_fft_stop(void *data)
{
	struct ltc2308_fft *f = data;

	if (ltc2308_fft_halt(f))
		dev_crit(f->dev, "FFT DMA still busy while freeing its ring\n");
}

/*
 * The spectrum device, if the device tree gives fft_regs (entry 2) and the
 * FPGA has its DMA (version 1.1). Without either, nothing: the ADC device
 * works as before.
 */
static int ltc2308_fft_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	size_t len = FFT_RING_BYTES + 2 * DMA_GUARD_BYTES;
	struct iio_dev *indio_dev;
	struct ltc2308_fft *f;
	struct resource *res;
	unsigned int i;
	u32 id, *buf;
	int irq, ret;

	res = platform_get_resource(pdev, IORESOURCE_MEM, 2);
	if (!res)
		return 0;
	indio_dev = devm_iio_device_alloc(dev, sizeof(*f));
	if (!indio_dev)
		return -ENOMEM;
	f = iio_priv(indio_dev);
	f->dev = dev;
	mutex_init(&f->lock);
	f->regs = devm_ioremap_resource(dev, res);
	if (IS_ERR(f->regs))
		return PTR_ERR(f->regs);

	id = readl(f->regs + FFT_REG_ID);
	if ((id >> 16) != FFT_ID_PART)
		return dev_err_probe(dev, -ENODEV,
				     "unexpected FFT ID 0x%08x (wrong FPGA design?)\n", id);
	if ((id & 0xffff) < FFT_ID_DMA) {
		dev_info(dev, "FFT v%u.%u has no DMA: no ltc2308-fft device\n",
			 (id >> 8) & 0xff, id & 0xff);
		return 0;
	}

	/* Known state: FFT on with Hann, DMA off and idle, flags clear. */
	f->opts = FFT_CTRL_WINDOW;
	f->frame_div = 12;	/* about 30 frames/s at the top sample rate */
	if (ltc2308_fft_halt(f))
		return dev_err_probe(dev, -EBUSY, "FFT DMA not idle\n");
	writel(FFT_STATUS_BLK | FFT_STATUS_OVF, f->regs + FFT_REG_STATUS);

	ret = dma_set_mask_and_coherent(dev, DMA_BIT_MASK(32));
	if (ret)
		return ret;
	f->dma_buf = dmam_alloc_coherent(dev, len, &f->dma_buf_addr,
					 GFP_KERNEL);
	if (!f->dma_buf)
		return dev_err_probe(dev, -ENOMEM, "can't allocate the FFT ring\n");
	buf = f->dma_buf;
	for (i = 0; i < len / 4; i++)
		buf[i] = DMA_GUARD_WORD;
	f->ring = buf + DMA_GUARD_BYTES / 4;
	/* After the ring: devm runs this first, before freeing it. */
	ret = devm_add_action_or_reset(dev, ltc2308_fft_stop, f);
	if (ret)
		return ret;

	irq = platform_get_irq(pdev, 2);
	if (irq < 0)
		return irq;
	f->irq = irq;
	ret = devm_request_threaded_irq(dev, irq, NULL, ltc2308_fft_thread,
					IRQF_ONESHOT, "ltc2308-fft", indio_dev);
	if (ret)
		return dev_err_probe(dev, ret, "can't request FFT IRQ %d\n", irq);

	indio_dev->name = "ltc2308-fft";
	indio_dev->info = &ltc2308_fft_info;
	indio_dev->modes = INDIO_DIRECT_MODE;
	indio_dev->channels = ltc2308_fft_channels;
	indio_dev->num_channels = ARRAY_SIZE(ltc2308_fft_channels);
	ret = devm_iio_kfifo_buffer_setup(dev, indio_dev,
					  &ltc2308_fft_buffer_ops);
	if (ret)
		return ret;
	indio_dev->available_scan_masks = ltc2308_scan_masks;
	ret = devm_iio_device_register(dev, indio_dev);
	if (ret)
		return ret;

	dev_info(dev, "FFT v%u.%u, ring %u KiB at %pad, IRQ %d\n",
		 (id >> 8) & 0xff, id & 0xff, FFT_RING_BYTES / SZ_1K,
		 &f->dma_buf_addr, irq);
	return 0;
}

/* On unbind or overlay removal: leave the IRQ disarmed. */
static void ltc2308_disarm(void *data)
{
	struct ltc2308 *st = data;

	writel(LTC2308_CTRL_RUN, st->base + LTC2308_REG_CTRL);
}

static int ltc2308_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct iio_dev *indio_dev;
	struct ltc2308 *st;
	u32 id;
	int irq, ret;

	indio_dev = devm_iio_device_alloc(dev, sizeof(*st));
	if (!indio_dev)
		return -ENOMEM;
	st = iio_priv(indio_dev);
	mutex_init(&st->lock);
	init_completion(&st->done);

	st->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(st->base))
		return PTR_ERR(st->base);

	/* Wrong or no FPGA design behind the bridge? */
	id = readl(st->base + LTC2308_REG_ID);
	if ((id >> 16) != LTC2308_ID_PART)
		return dev_err_probe(dev, -ENODEV,
				     "unexpected ID 0x%08x (wrong FPGA design?)\n", id);

	/* Known state: sampling, IRQ off, nothing pending. */
	writel(LTC2308_CTRL_RUN, st->base + LTC2308_REG_CTRL);
	writel(LTC2308_STATUS_DRDY | LTC2308_STATUS_OVR,
	       st->base + LTC2308_REG_STATUS);
	ret = devm_add_action_or_reset(dev, ltc2308_disarm, st);
	if (ret)
		return ret;

	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;
	ret = devm_request_irq(dev, irq, ltc2308_irq, 0, dev_name(dev), st);
	if (ret)
		return dev_err_probe(dev, ret, "can't request IRQ %d\n", irq);

	indio_dev->name = "ltc2308";
	indio_dev->info = &ltc2308_info;
	indio_dev->modes = INDIO_DIRECT_MODE;
	indio_dev->channels = ltc2308_channels;
	indio_dev->num_channels = ARRAY_SIZE(ltc2308_channels);

	/* After modes is set: the buffer setup adds INDIO_BUFFER_SOFTWARE. */
	ret = ltc2308_stream_probe(pdev, indio_dev);
	if (ret)
		return ret;

	ret = devm_iio_device_register(dev, indio_dev);
	if (ret)
		return ret;

	/* The spectrum device (E4), if the device tree and the FPGA have it. */
	ret = ltc2308_fft_probe(pdev);
	if (ret)
		return ret;

	dev_info(dev, "LTC2308 controller v%u.%u, %u Hz, IRQ %d\n",
		 (id >> 8) & 0xff, id & 0xff,
		 LTC2308_CLK_HZ / ltc2308_div(st),
		 irq);
	return 0;
}

static const struct of_device_id ltc2308_of_match[] = {
	{ .compatible = "de10,ltc2308-ctrl" },
	{ }
};
MODULE_DEVICE_TABLE(of, ltc2308_of_match);

static struct platform_driver ltc2308_driver = {
	.probe = ltc2308_probe,
	.driver = {
		.name = "ltc2308-ctrl",
		.of_match_table = ltc2308_of_match,
	},
};
module_platform_driver(ltc2308_driver);

MODULE_DESCRIPTION("LTC2308 ADC controller in the de10-nano-linux FPGA design");
MODULE_LICENSE("GPL");
