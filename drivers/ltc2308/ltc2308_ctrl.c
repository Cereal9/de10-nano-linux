// SPDX-License-Identifier: GPL-2.0-only
/*
 * IIO driver for the LTC2308 ADC controller in the hw/adc FPGA design
 * (de10-nano-linux, milestone B step 6).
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
 */

#include <linux/bits.h>
#include <linux/completion.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/jiffies.h>
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>

#include <linux/iio/iio.h>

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

struct ltc2308 {
	void __iomem *base;
	struct completion done;	/* the IRQ handler took a sample */
	struct mutex lock;	/* one read (or rate change) at a time */
	u32 sample;		/* written by the IRQ handler */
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
		mutex_lock(&st->lock);
		ret = ltc2308_read_sample(st, val);
		mutex_unlock(&st->lock);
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
	},
};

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

	ret = devm_iio_device_register(dev, indio_dev);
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
