// SPDX-License-Identifier: GPL-2.0-only
/*
 * Setup driver for the DE10-Nano's ADV7513 HDMI transmitter, for the
 * de10-nano-linux scope (milestone F2, docs/milestone-f.md).
 *
 * The FPGA makes the picture (hw/ip/video/, 640x480 RGB on parallel pins);
 * the ADV7513 turns it into HDMI. The chip starts powered down and forgets
 * most of its setup whenever no monitor is attached, so something has to
 * write its registers each time a monitor is plugged in. That is all this
 * driver does: it is not a display driver (no DRM, no framebuffer).
 *
 *   ADV7513 --I2C--> hdmi_i2c (FPGA, i2c-altera) --> this driver
 *           --INT--> hdmi_int_pio (FPGA, gpio-altera) --> irq --^
 *
 * Plug-in, from the ADV7513 Programming Guide (PG), Rev. 0:
 *
 *   monitor plugged in -> HPD pin high -> chip raises INT (0x96[7], the
 *   HPD interrupt, enabled from reset in 0x94[7])
 *   irq thread: read and clear 0x96, read HPD state 0x42[6]
 *     HPD high: power up (0x41[6] = 0; only works while HPD is high,
 *               PG 4.2.1), then write adv7513_setup[] below
 *     HPD low:  nothing to do, the chip has powered itself down and reset
 *               0x00-0x97 and 0xAF-0xCC (PG table 80)
 *
 * What userspace sees, in /sys/bus/i2c/devices/<bus>-0039/:
 *   connected   1 while a monitor is attached (HPD, 0x42[6])
 *   powered     1 while the chip is powered up (0x41[6] = 0)
 *   vic         the CEA-861 video mode the chip detects on its input
 *               (0x3E[7:2]): 1 for 640x480 at 60 Hz, 0 if none
 *   setups      how many times the setup sequence has been written
 *
 * Module parameter: dvi=1 sends DVI instead of HDMI (0xAF[1] = 0), for a
 * monitor on an HDMI-to-DVI adapter. Read at each setup.
 *
 * Device tree: hw/adc/adc.dtso, node hdmi-tx@39 under the FPGA's I2C bus.
 */

#include <linux/bits.h>
#include <linux/device.h>
#include <linux/i2c.h>
#include <linux/interrupt.h>
#include <linux/module.h>
#include <linux/mod_devicetable.h>
#include <linux/mutex.h>
#include <linux/regmap.h>
#include <linux/sysfs.h>

/* Main register map (PG section 5). */
#define ADV_REG_REVISION	0x00
#define ADV_REG_INPUT_ID	0x15	/* [3:0] input ID, 0 = 24-bit 4:4:4 */
#define ADV_REG_VIDEO_FMT	0x16	/* output format, colour depth, style */
#define ADV_REG_CSC		0x18	/* [7] colour space converter enable */
#define ADV_REG_VIC_DETECTED	0x3E	/* [7:2] VIC the chip sees */
#define ADV_REG_POWER		0x41	/* [6] power down */
#define ADV_REG_STATE		0x42	/* [6] HPD state, [5] monitor sense */
#define ADV_REG_INT_ENABLE	0x94	/* [7] HPD, [6] monitor sense */
#define ADV_REG_INT_STATUS	0x96	/* same bits; write 1 to clear */
#define ADV_REG_HDMI_MODE	0xAF	/* [1] 1 = HDMI, 0 = DVI */
#define ADV_REG_CHIP_ID_HI	0xF5
#define ADV_REG_CHIP_ID_LO	0xF6

#define ADV_POWER_DOWN		BIT(6)
#define ADV_STATE_HPD		BIT(6)
#define ADV_STATE_SENSE		BIT(5)
#define ADV_INT_HPD		BIT(7)
#define ADV_INT_SENSE		BIT(6)
#define ADV_HDMI_MODE		BIT(1)

#define ADV7513_CHIP_ID		0x7511	/* 0xF5, 0xF6 (PG register map) */

static bool dvi;
module_param(dvi, bool, 0644);
MODULE_PARM_DESC(dvi, "Send DVI instead of HDMI (for an HDMI-to-DVI adapter)");

/*
 * One step of the setup: the bits in mask get the value in val; the other
 * bits of the register are left as they are (read-modify-write when mask
 * is not 0xff).
 */
struct adv_write {
	u8 reg;
	u8 mask;
	u8 val;
	const char *why;
};

/*
 * Written after every power-up, in order. The PG's quick start (section 3)
 * and table 14 for the fixed registers; the comments say where each value
 * comes from. Terasic's HDMI_TX demo (I2C_HDMI_Config.v) differs: it does
 * not write 0xE0 or 0xF9, and it sets up 8-channel audio, which the scope
 * has none of.
 */
static const struct adv_write adv7513_setup[] = {
	/* Fixed registers that must be set on power-up (PG table 14). */
	{ 0x98, 0xff, 0x03, "fixed (PG table 14)" },
	{ 0x9A, 0xfe, 0xe0, "fixed, [7:1] = 0b1110000" },
	{ 0x9C, 0xff, 0x30, "fixed" },
	{ 0x9D, 0x03, 0x01, "fixed, [1:0] = 0b01" },
	{ 0xA2, 0xff, 0xA4, "fixed" },
	{ 0xA3, 0xff, 0xA4, "fixed" },
	{ 0xE0, 0xff, 0xD0, "fixed" },
	{ 0xF9, 0xff, 0x00, "fixed" },

	/*
	 * Input: 24-bit RGB 4:4:4 with separate HSYNC, VSYNC and DE (input
	 * ID 0, PG tables 15 and 16): R on D[23:16], G on D[15:8], B on
	 * D[7:0], which is how hw/adc wires colour_bars to the pins.
	 */
	{ ADV_REG_INPUT_ID, 0x0f, 0x00, "input ID 0: RGB 4:4:4, separate syncs" },
	/*
	 * 0x16: [7] output 4:4:4, [5:4] 8 bits a colour (0b11), [3:2] style
	 * (unused for ID 0), [0] output colour space RGB.
	 */
	{ ADV_REG_VIDEO_FMT, 0xff, 0x30, "4:4:4 out, 8-bit, RGB" },
	{ ADV_REG_CSC, 0x80, 0x00, "colour space converter off (RGB in, RGB out)" },
};

struct adv7513 {
	struct i2c_client *client;
	struct regmap *map;
	struct mutex lock;		/* one setup at a time; the counters */
	unsigned int setups;
};

static const struct regmap_config adv7513_regmap = {
	.reg_bits = 8,
	.val_bits = 8,
	.max_register = 0xff,
};

/* Power the chip up and write the setup. Call with HPD high. */
static int adv7513_setup_chip(struct adv7513 *adv)
{
	struct device *dev = &adv->client->dev;
	unsigned int power;
	int i, ret;

	ret = regmap_update_bits(adv->map, ADV_REG_POWER, ADV_POWER_DOWN, 0);
	if (ret)
		return ret;
	/* 0x41[6] only clears while HPD is high: check that it took. */
	ret = regmap_read(adv->map, ADV_REG_POWER, &power);
	if (ret)
		return ret;
	if (power & ADV_POWER_DOWN) {
		dev_warn(dev, "still powered down (monitor unplugged again?)\n");
		return -EAGAIN;
	}

	for (i = 0; i < ARRAY_SIZE(adv7513_setup); i++) {
		const struct adv_write *w = &adv7513_setup[i];

		ret = regmap_update_bits(adv->map, w->reg, w->mask, w->val);
		if (ret) {
			dev_err(dev, "writing 0x%02x (%s): %d\n", w->reg, w->why, ret);
			return ret;
		}
	}

	/* HDMI or DVI (PG 4.2.2); 0xAF is reset while HPD is low. */
	ret = regmap_update_bits(adv->map, ADV_REG_HDMI_MODE, ADV_HDMI_MODE,
				 dvi ? 0 : ADV_HDMI_MODE);
	if (ret)
		return ret;

	adv->setups++;
	dev_info(dev, "monitor connected: powered up, %s, setup #%u\n",
		 dvi ? "DVI" : "HDMI", adv->setups);
	return 0;
}

/* Look at HPD and act on it: set up if a monitor is there. */
static int adv7513_update(struct adv7513 *adv)
{
	unsigned int state;
	int ret;

	mutex_lock(&adv->lock);
	ret = regmap_read(adv->map, ADV_REG_STATE, &state);
	if (!ret) {
		if (state & ADV_STATE_HPD)
			ret = adv7513_setup_chip(adv);
		else
			dev_info(&adv->client->dev, "no monitor (HPD low)\n");
	}
	mutex_unlock(&adv->lock);
	return ret;
}

/*
 * INT handler, in a thread (I2C sleeps). The line is level: it stays
 * active until the status bits are cleared, and IRQF_ONESHOT keeps it
 * masked until this returns.
 */
static irqreturn_t adv7513_irq(int irq, void *data)
{
	struct adv7513 *adv = data;
	unsigned int status;

	if (regmap_read(adv->map, ADV_REG_INT_STATUS, &status))
		return IRQ_NONE;
	if (!status)
		return IRQ_NONE;
	regmap_write(adv->map, ADV_REG_INT_STATUS, status);	/* clear */

	if (status & (ADV_INT_HPD | ADV_INT_SENSE))
		adv7513_update(adv);
	return IRQ_HANDLED;
}

/* --- sysfs ------------------------------------------------------------------ */

static int adv7513_bit(struct device *dev, unsigned int reg, unsigned int bit,
		       char *buf, bool invert)
{
	struct adv7513 *adv = dev_get_drvdata(dev);
	unsigned int v;
	int ret = regmap_read(adv->map, reg, &v);

	if (ret)
		return ret;
	return sysfs_emit(buf, "%d\n", !!(v & bit) != invert);
}

static ssize_t connected_show(struct device *dev, struct device_attribute *attr,
			      char *buf)
{
	return adv7513_bit(dev, ADV_REG_STATE, ADV_STATE_HPD, buf, false);
}
static DEVICE_ATTR_RO(connected);

static ssize_t powered_show(struct device *dev, struct device_attribute *attr,
			    char *buf)
{
	return adv7513_bit(dev, ADV_REG_POWER, ADV_POWER_DOWN, buf, true);
}
static DEVICE_ATTR_RO(powered);

static ssize_t vic_show(struct device *dev, struct device_attribute *attr,
			char *buf)
{
	struct adv7513 *adv = dev_get_drvdata(dev);
	unsigned int v;
	int ret = regmap_read(adv->map, ADV_REG_VIC_DETECTED, &v);

	if (ret)
		return ret;
	return sysfs_emit(buf, "%u\n", v >> 2);
}
static DEVICE_ATTR_RO(vic);

static ssize_t setups_show(struct device *dev, struct device_attribute *attr,
			   char *buf)
{
	struct adv7513 *adv = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%u\n", adv->setups);
}
static DEVICE_ATTR_RO(setups);

static struct attribute *adv7513_attrs[] = {
	&dev_attr_connected.attr,
	&dev_attr_powered.attr,
	&dev_attr_vic.attr,
	&dev_attr_setups.attr,
	NULL
};
ATTRIBUTE_GROUPS(adv7513);

/* --- probe ------------------------------------------------------------------ */

static void adv7513_power_down(void *data)
{
	struct adv7513 *adv = data;

	regmap_update_bits(adv->map, ADV_REG_POWER, ADV_POWER_DOWN, ADV_POWER_DOWN);
}

static int adv7513_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct adv7513 *adv;
	unsigned int hi, lo, rev;
	int ret;

	adv = devm_kzalloc(dev, sizeof(*adv), GFP_KERNEL);
	if (!adv)
		return -ENOMEM;
	adv->client = client;
	mutex_init(&adv->lock);
	i2c_set_clientdata(client, adv);

	adv->map = devm_regmap_init_i2c(client, &adv7513_regmap);
	if (IS_ERR(adv->map))
		return PTR_ERR(adv->map);

	/* The first I2C transfers: a wrong address or bus fails here. */
	ret = regmap_read(adv->map, ADV_REG_CHIP_ID_HI, &hi);
	if (!ret)
		ret = regmap_read(adv->map, ADV_REG_CHIP_ID_LO, &lo);
	if (!ret)
		ret = regmap_read(adv->map, ADV_REG_REVISION, &rev);
	if (ret)
		return dev_err_probe(dev, ret, "no answer at 0x%02x\n", client->addr);
	if ((hi << 8 | lo) != ADV7513_CHIP_ID)
		return dev_err_probe(dev, -ENODEV, "chip ID 0x%02x%02x, not 0x%04x\n",
				     hi, lo, ADV7513_CHIP_ID);
	dev_info(dev, "ADV7513, chip ID 0x%02x%02x, revision 0x%02x\n", hi, lo, rev);

	/* Leave it powered down when the driver goes away. */
	ret = devm_add_action_or_reset(dev, adv7513_power_down, adv);
	if (ret)
		return ret;

	/*
	 * HPD and monitor sense interrupts are on from reset (0x94 = 0xC0)
	 * and are not reset while HPD is low (PG table 80); set them anyway.
	 * Clear anything pending, then look at HPD once: a monitor that was
	 * plugged in before the driver loaded raises no new interrupt.
	 */
	ret = regmap_update_bits(adv->map, ADV_REG_INT_ENABLE,
				 ADV_INT_HPD | ADV_INT_SENSE, ADV_INT_HPD | ADV_INT_SENSE);
	if (!ret)
		ret = regmap_write(adv->map, ADV_REG_INT_STATUS, 0xff);
	if (ret)
		return ret;

	if (!client->irq)
		return dev_err_probe(dev, -EINVAL, "no interrupt in the device tree\n");
	ret = devm_request_threaded_irq(dev, client->irq, NULL, adv7513_irq,
					IRQF_ONESHOT, dev_name(dev), adv);
	if (ret)
		return dev_err_probe(dev, ret, "interrupt %d\n", client->irq);

	adv7513_update(adv);
	return 0;
}

static const struct of_device_id adv7513_of_match[] = {
	{ .compatible = "de10,adv7513-scope" },
	{ }
};
MODULE_DEVICE_TABLE(of, adv7513_of_match);

static const struct i2c_device_id adv7513_id[] = {
	{ "adv7513-scope" },
	{ }
};
MODULE_DEVICE_TABLE(i2c, adv7513_id);

static struct i2c_driver adv7513_driver = {
	.driver = {
		.name = "adv7513-scope",
		.of_match_table = adv7513_of_match,
		.dev_groups = adv7513_groups,
	},
	.probe = adv7513_probe,
	.id_table = adv7513_id,
};
module_i2c_driver(adv7513_driver);

MODULE_DESCRIPTION("ADV7513 HDMI transmitter setup for the de10-nano-linux scope");
MODULE_LICENSE("GPL");
