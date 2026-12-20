// SPDX-License-Identifier: GPL-2.0-only
// lwpio: drive the LEDs and read the switches and buttons of the hw/base
// FPGA design, and the ADC registers of hw/adc, through the lightweight
// HPS-to-FPGA bridge.
//
//   lwpio led <0-255>   set LED[7:0]
//   lwpio led           show the LED value
//   lwpio sw            show SW[3:0]
//   lwpio key           show KEY[1:0] (1 = pressed)
//   lwpio watch         mirror SW onto LED[3:0] and KEY onto LED[7:6]
//                       until Ctrl-C
//   lwpio msel          show the FPGA's MSEL setting (SW10) and which .rbf
//                       format it needs; works with no FPGA design loaded
//   lwpio adc           hw/adc only: check the ADC's ID register, then print
//                       ADC_IN0 ten times a second until Ctrl-C
//   lwpio adc div <n>   set the sample period to n cycles of 50 MHz
//                       (5000 = 10 kHz; the FPGA raises it to at least 134)
//   lwpio text          hw/adc only: show the text layer's ID, size and state
//   lwpio text on|off   draw the text layer or hide it
//   lwpio text clear    blank every cell
//   lwpio text <row> <col> <colour> <string>
//                       write a string from that cell on (colour 0-7: white,
//                       yellow, cyan, green, magenta, red, light blue, grey)
//   lwpio fft           hw/adc only: the FFT's registers (ID, CTRL, FRAMES,
//                       CYCLES, CHECK, DROPPED; since E4 the DMA's STATUS,
//                       FRAME_DIV, ring, SENT, LOST)
//   lwpio fft ctrl <n>  write CTRL ([0] EN, [1] WINDOW, [2] PATTERN, [3] FIR,
//                       [4] IRQ_EN, [5] DMA). The driver owns the DMA bits
//                       while the ltc2308-fft buffer runs
//   lwpio fft pattern hann|rect
//                       restart the FFT on its PATTERN input and print
//                       CHECK for the next 8 frames, with which ramp each
//                       is (compare with `fftref pattern-check`)
//
// `lwpio adc` is for bring-up before the kernel driver exists (milestone B
// step 5). Don't run it while the ltc2308 driver is bound: both would
// clear STATUS, and the driver would lose its interrupt.
//
// Needs root (/dev/mem), a programmed FPGA, and the lightweight bridge
// enabled (U-Boot's "bridge enable" does this when it loads the .rbf). Reading
// the bridge while the FPGA is empty or the bridge is in reset hangs the CPU,
// so this checks both first.
//
// Register map (hw/base/soc_system.tcl), each an Avalon PIO, data at +0:
//   0xFF200000 led_pio, 0xFF200010 sw_pio, 0xFF200020 key_pio
// hw/adc adds the ADC registers (hw/ip/ltc2308/rtl/ltc2308_regs.v):
//   0xFF200040 ID, +0x04 CTRL, +0x08 STATUS, +0x0C DIV, +0x10 DATA0
// and the text layer over the HDMI screen (hw/ip/video/rtl/text_regs.v):
//   0xFF200100 ID, +0x04 CTRL, +0x08 GEOM, +0x0C ADDR, +0x10 DATA
// and the FFT (hw/ip/fft/rtl/fft_regs.v):
//   0xFF200140 ID, +0x04 CTRL, +0x08 FRAMES, +0x0C CYCLES, +0x10 CHECK,
//   +0x14 DROPPED

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#define LW_BRIDGE_BASE 0xFF200000u
#define LW_SPAN        0x1000u
#define LED_OFF        0x00u
#define SW_OFF         0x10u
#define KEY_OFF        0x20u

// ADC registers, offsets from LW_BRIDGE_BASE
#define ADC_OFF        0x40u
#define ADC_ID         (ADC_OFF + 0x00u)
#define ADC_CTRL       (ADC_OFF + 0x04u)
#define ADC_STATUS     (ADC_OFF + 0x08u)
#define ADC_DIV        (ADC_OFF + 0x0Cu)
#define ADC_DATA0      (ADC_OFF + 0x10u)
#define ADC_ID_PART    0x2308u		// ID[31:16]
#define ADC_CTRL_RUN   0x1u
#define ADC_STATUS_DRDY 0x1u
#define ADC_STATUS_OVR 0x2u
#define ADC_CLK_HZ     50000000u

// FPGA manager registers (socfpga.dtsi: fpgamgr@ff706000). STAT bits [7:3]
// are MSEL[4:0] (Linux drivers/fpga/socfpga.c, SOCFPGA_FPGMGR_STAT_MSEL_*).
#define FPGAMGR_BASE   0xFF706000u
#define FPGAMGR_STAT   0x00u

static volatile sig_atomic_t stop;

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

static int read_sysfs(const char *path, char *buf, size_t len)
{
	FILE *f = fopen(path, "r");

	if (!f)
		return -1;
	if (!fgets(buf, (int)len, f)) {
		fclose(f);
		return -1;
	}
	fclose(f);
	buf[strcspn(buf, "\n")] = '\0';
	return 0;
}

// Refuse to touch the bridge unless the FPGA is configured and the
// lightweight bridge is enabled.
static int check_ready(void)
{
	char state[64], name[64], path[128];
	int lw_ok = 0;

	if (read_sysfs("/sys/class/fpga_manager/fpga0/state", state, sizeof(state)) == 0 &&
	    strcmp(state, "operating") != 0) {
		fprintf(stderr, "lwpio: FPGA not configured (fpga0 state: %s)\n", state);
		return -1;
	}
	for (int i = 0; i < 8; i++) {
		snprintf(path, sizeof(path), "/sys/class/fpga_bridge/br%d/name", i);
		if (read_sysfs(path, name, sizeof(name)) != 0)
			continue;
		if (strcmp(name, "lwhps2fpga") != 0)
			continue;
		snprintf(path, sizeof(path), "/sys/class/fpga_bridge/br%d/state", i);
		if (read_sysfs(path, state, sizeof(state)) == 0 && strcmp(state, "enabled") == 0)
			lw_ok = 1;
		else
			fprintf(stderr, "lwpio: lwhps2fpga bridge is %s\n", state);
	}
	if (!lw_ok) {
		fprintf(stderr, "lwpio: lightweight bridge not enabled\n");
		return -1;
	}
	return 0;
}

// Text layer registers, offsets from LW_BRIDGE_BASE
#define TXT_OFF        0x100u
#define TXT_ID         (TXT_OFF + 0x00u)
#define TXT_CTRL       (TXT_OFF + 0x04u)	// [0] ENABLE
#define TXT_GEOM       (TXT_OFF + 0x08u)	// [7:0] columns, [15:8] rows
#define TXT_ADDR       (TXT_OFF + 0x0Cu)	// next cell, row * columns + column
#define TXT_DATA       (TXT_OFF + 0x10u)	// [6:0] char, [10:8] colour; ADDR += 1
#define TXT_ID_MAGIC   0x5458u			// "TX", ID[31:16]

// FFT registers, offsets from LW_BRIDGE_BASE
#define FFT_OFF        0x140u
#define FFT_ID         (FFT_OFF + 0x00u)
#define FFT_CTRL       (FFT_OFF + 0x04u)	// [0] EN [1] WINDOW [2] PATTERN [3] FIR
#define FFT_FRAMES     (FFT_OFF + 0x08u)
#define FFT_CYCLES     (FFT_OFF + 0x0Cu)	// [15:0] clocks of 50 MHz a frame
#define FFT_CHECK      (FFT_OFF + 0x10u)	// sum of re + im over the bins
#define FFT_DROPPED    (FFT_OFF + 0x14u)
#define FFT_STATUS     (FFT_OFF + 0x18u)	// E4: [0] BLK [1] OVF [2] ERR [3] IDLE
#define FFT_DIV        (FFT_OFF + 0x1Cu)	// E4: one frame in FRAME_DIV to the ring
#define FFT_DMA_BASE   (FFT_OFF + 0x20u)
#define FFT_DMA_SIZE   (FFT_OFF + 0x24u)
#define FFT_DMA_WPTR   (FFT_OFF + 0x2Cu)
#define FFT_DMA_RPTR   (FFT_OFF + 0x30u)
#define FFT_SENT       (FFT_OFF + 0x34u)
#define FFT_LOST       (FFT_OFF + 0x38u)
#define FFT_ID_MAGIC   0x4646u			// "FF", ID[31:16]
#define FFT_EN         0x1u
#define FFT_WINDOW     0x2u
#define FFT_PATTERN    0x4u

static void usage(void)
{
	fprintf(stderr,
		"usage: lwpio led [0-255] | sw | key | watch | msel | adc [div <n>]\n"
		"       lwpio text [on | off | clear | <row> <col> <colour 0-7> <string>]\n"
		"       lwpio fft [ctrl <n> | pattern hann|rect]\n");
	exit(2);
}

static volatile uint32_t *map_regs(uint32_t phys)
{
	volatile uint32_t *p;
	int fd = open("/dev/mem", O_RDWR | O_SYNC);

	if (fd < 0) {
		fprintf(stderr, "lwpio: /dev/mem: %s (run as root)\n", strerror(errno));
		exit(1);
	}
	p = mmap(NULL, LW_SPAN, PROT_READ | PROT_WRITE, MAP_SHARED, fd, phys);
	close(fd);
	if (p == MAP_FAILED) {
		fprintf(stderr, "lwpio: mmap: %s\n", strerror(errno));
		exit(1);
	}
	return p;
}

// MSEL[3]: 32-bit (1) or 16-bit (0) FPP. MSEL[1:0]: 0 plain, 1 AES,
// 2 compressed (AES optional). MSEL[2]: slow (1) or fast (0) power-on reset.
static int show_msel(void)
{
	volatile uint32_t *mgr = map_regs(FPGAMGR_BASE);
	uint32_t msel = (mgr[FPGAMGR_STAT / 4] >> 3) & 0x1fu;
	const char *fmt;

	switch (msel & 0x3u) {
	case 0: fmt = "plain (RBF_COMPRESS=0)"; break;
	case 1: fmt = "AES-encrypted (not supported by this build)"; break;
	case 2: fmt = "compressed (RBF_COMPRESS=1)"; break;
	default: fmt = "invalid"; break;
	}
	printf("msel 0x%02x: FPP x%d, %s POR, %s\n", msel,
	       (msel & 0x8u) ? 32 : 16, (msel & 0x4u) ? "slow" : "fast", fmt);
	if (msel & 0x10u)
		printf("msel[4] is set: not a fast passive parallel mode the HPS can program\n");
	munmap((void *)mgr, LW_SPAN);
	return 0;
}

// hw/adc: poll DATA0 and print it. Waits for STATUS.DRDY (a fresh sample),
// reads DATA0, then clears DRDY by writing 1 to it.
static int adc(volatile uint32_t *base, int argc, char **argv)
{
	volatile uint32_t *r = base;
	uint32_t id = r[ADC_ID / 4];

	if ((id >> 16) != ADC_ID_PART) {
		fprintf(stderr, "lwpio: no ADC at 0x%08x (ID 0x%08x): is hw/adc loaded?\n",
			LW_BRIDGE_BASE + ADC_ID, id);
		return 1;
	}
	if (argc == 4 && strcmp(argv[2], "div") == 0) {
		char *end;
		unsigned long v = strtoul(argv[3], &end, 0);

		if (*end != '\0' || v == 0 || v > 0xffffffu)
			usage();
		r[ADC_DIV / 4] = (uint32_t)v;
	} else if (argc != 2) {
		usage();
	}

	uint32_t div = r[ADC_DIV / 4] & 0xffffffu;

	printf("adc: ID 0x%08x (version %u.%u), DIV %u (%.1f Hz), CTRL 0x%x\n",
	       id, (id >> 8) & 0xffu, id & 0xffu, div, (double)ADC_CLK_HZ / div,
	       r[ADC_CTRL / 4]);
	if (argc == 4)
		return 0;

	r[ADC_CTRL / 4] = ADC_CTRL_RUN;		// sampling on, interrupt off
	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	printf("ADC_IN0, 1 mV per count; Ctrl-C to stop\n");
	while (!stop) {
		int tries = 0;

		r[ADC_STATUS / 4] = ADC_STATUS_DRDY | ADC_STATUS_OVR;
		while (!(r[ADC_STATUS / 4] & ADC_STATUS_DRDY) && !stop) {
			if (++tries > 1000) {		// > 1 s even at the slowest DIV
				fprintf(stderr, "lwpio: no sample for 1 s (STATUS 0x%x, CTRL 0x%x)\n",
					r[ADC_STATUS / 4], r[ADC_CTRL / 4]);
				return 1;
			}
			usleep(1000);
		}
		if (stop)
			break;
		uint32_t raw = r[ADC_DATA0 / 4] & 0xfffu;

		printf("\rraw %4u  %4u mV ", raw, raw);
		fflush(stdout);
		usleep(100000);
	}
	printf("\n");
	return 0;
}

// hw/adc: the text layer drawn over the HDMI screen (milestone F5).
static int text(volatile uint32_t *base, int argc, char **argv)
{
	volatile uint32_t *r = base;
	uint32_t id = r[TXT_ID / 4];
	uint32_t geom = r[TXT_GEOM / 4];
	unsigned int cols = geom & 0xffu, rows = (geom >> 8) & 0xffu;

	if ((id >> 16) != TXT_ID_MAGIC) {
		fprintf(stderr, "lwpio: no text layer at 0x%08x (ID 0x%08x): is hw/adc with F5 loaded?\n",
			LW_BRIDGE_BASE + TXT_ID, id);
		return 1;
	}
	if (argc == 2) {
		printf("text: ID 0x%08x (version %u.%u), %u x %u cells, %s\n",
		       id, (id >> 8) & 0xffu, id & 0xffu, cols, rows,
		       (r[TXT_CTRL / 4] & 1u) ? "on" : "off");
		return 0;
	}
	if (argc == 3 && strcmp(argv[2], "on") == 0) {
		r[TXT_CTRL / 4] = 1u;
		return 0;
	}
	if (argc == 3 && strcmp(argv[2], "off") == 0) {
		r[TXT_CTRL / 4] = 0u;
		return 0;
	}
	if (argc == 3 && strcmp(argv[2], "clear") == 0) {
		r[TXT_ADDR / 4] = 0u;
		for (unsigned int i = 0; i < cols * rows; i++)
			r[TXT_DATA / 4] = ' ';
		return 0;
	}
	if (argc != 6)
		usage();

	char *end;
	unsigned long row = strtoul(argv[2], &end, 0);

	if (*end != '\0' || row >= rows)
		usage();
	unsigned long col = strtoul(argv[3], &end, 0);

	if (*end != '\0' || col >= cols)
		usage();
	unsigned long colour = strtoul(argv[4], &end, 0);

	if (*end != '\0' || colour > 7)
		usage();
	r[TXT_ADDR / 4] = (uint32_t)(row * cols + col);
	for (const char *c = argv[5]; *c; c++)
		r[TXT_DATA / 4] = ((uint32_t)colour << 8) | ((uint32_t)*c & 0x7fu);
	return 0;
}

// hw/adc: the FFT's registers (milestone E3).
static int fft(volatile uint32_t *base, int argc, char **argv)
{
	volatile uint32_t *r = base;
	uint32_t id = r[FFT_ID / 4];

	if ((id >> 16) != FFT_ID_MAGIC) {
		fprintf(stderr, "lwpio: no FFT at 0x%08x (ID 0x%08x): is hw/adc with E3 loaded?\n",
			LW_BRIDGE_BASE + FFT_ID, id);
		return 1;
	}
	if (argc == 2) {
		uint32_t ctrl = r[FFT_CTRL / 4], cyc = r[FFT_CYCLES / 4] & 0xffffu;

		printf("fft: ID 0x%08x (version %u.%u), CTRL 0x%x (%s, %s, %s%s)\n",
		       id, (id >> 8) & 0xffu, id & 0xffu, ctrl,
		       (ctrl & 1u) ? "on" : "off", (ctrl & 2u) ? "Hann" : "rectangular",
		       (ctrl & 4u) ? "PATTERN" : "ADC", (ctrl & 8u) ? ", FIR" : "");
		printf("     FRAMES %u, CYCLES %u (%.1f us a frame), CHECK 0x%08x, DROPPED %u\n",
		       r[FFT_FRAMES / 4], cyc, cyc / 50.0, r[FFT_CHECK / 4], r[FFT_DROPPED / 4]);
		if ((id & 0xffffu) >= 0x0101u) {	// 1.1: the DMA (E4)
			uint32_t st = r[FFT_STATUS / 4];

			printf("     DMA %s%s, STATUS 0x%x (%s%s%s%s), FRAME_DIV %u\n",
			       (ctrl & 0x20u) ? "on" : "off", (ctrl & 0x10u) ? " with IRQ" : "", st,
			       (st & 1u) ? "BLK " : "", (st & 2u) ? "OVF " : "",
			       (st & 4u) ? "ERR " : "", (st & 8u) ? "IDLE" : "busy",
			       r[FFT_DIV / 4]);
			printf("     ring 0x%08x + %u, WPTR %u, RPTR %u, SENT %u, LOST %u\n",
			       r[FFT_DMA_BASE / 4], r[FFT_DMA_SIZE / 4], r[FFT_DMA_WPTR / 4],
			       r[FFT_DMA_RPTR / 4], r[FFT_SENT / 4], r[FFT_LOST / 4]);
		}
		return 0;
	}
	if (argc == 4 && strcmp(argv[2], "ctrl") == 0) {
		char *end;
		unsigned long v = strtoul(argv[3], &end, 0);

		if (*end != '\0' || v > 0x3fu)
			usage();
		r[FFT_CTRL / 4] = (uint32_t)v;
		return 0;
	}
	if (argc == 4 && strcmp(argv[2], "pattern") == 0) {
		int hann = strcmp(argv[3], "hann") == 0;
		uint32_t last = 0;

		if (!hann && strcmp(argv[3], "rect") != 0)
			usage();
		r[FFT_CTRL / 4] = 0;				// EN = 0: clear
		r[FFT_CTRL / 4] = FFT_EN | FFT_PATTERN | (hann ? FFT_WINDOW : 0);
		// A frame is 1024 samples: 102 ms at the ADC's reset rate. Read
		// FRAMES and CHECK twice over, so a frame ending in between
		// doesn't pair a count with the wrong CHECK.
		for (int tries = 0; last < 8 && tries < 4000; tries++) {
			uint32_t f1 = r[FFT_FRAMES / 4];
			uint32_t c = r[FFT_CHECK / 4];
			uint32_t f2 = r[FFT_FRAMES / 4];

			if (f1 == f2 && f1 != last && f1 > 0) {
				printf("%s %u 0x%08x (frame %u)\n", hann ? "hann" : "rect",
				       (f1 - 1) % 4, c, f1);
				last = f1;
			}
			usleep(1000);
		}
		if (last < 8) {
			fprintf(stderr, "lwpio: only %u frames in 4 s (is the ADC sampling?)\n", last);
			return 1;
		}
		return 0;
	}
	usage();
	return 2;
}

int main(int argc, char **argv)
{
	volatile uint32_t *base;

	if (argc < 2)
		usage();
	if (strcmp(argv[1], "msel") == 0)
		return show_msel();
	if (check_ready() != 0)
		return 1;

	base = map_regs(LW_BRIDGE_BASE);

	volatile uint32_t *led = base + LED_OFF / 4;
	volatile uint32_t *sw = base + SW_OFF / 4;
	volatile uint32_t *key = base + KEY_OFF / 4;

	if (strcmp(argv[1], "led") == 0) {
		if (argc == 3) {
			char *end;
			unsigned long v = strtoul(argv[2], &end, 0);

			if (*end != '\0' || v > 255)
				usage();
			*led = (uint32_t)v;
		}
		printf("led 0x%02x\n", *led & 0xffu);
	} else if (strcmp(argv[1], "sw") == 0) {
		printf("sw 0x%x\n", *sw & 0xfu);
	} else if (strcmp(argv[1], "key") == 0) {
		// Buttons are active low; report 1 = pressed.
		printf("key 0x%x\n", ~*key & 0x3u);
	} else if (strcmp(argv[1], "adc") == 0) {
		int ret = adc(base, argc, argv);

		munmap((void *)base, LW_SPAN);
		return ret;
	} else if (strcmp(argv[1], "fft") == 0) {
		int ret = fft(base, argc, argv);

		munmap((void *)base, LW_SPAN);
		return ret;
	} else if (strcmp(argv[1], "text") == 0) {
		int ret = text(base, argc, argv);

		munmap((void *)base, LW_SPAN);
		return ret;
	} else if (strcmp(argv[1], "watch") == 0) {
		uint32_t saved = *led;

		signal(SIGINT, on_signal);
		signal(SIGTERM, on_signal);
		printf("Mirroring SW to LED[3:0] and KEY to LED[7:6]; Ctrl-C to stop\n");
		while (!stop) {
			uint32_t s = *sw & 0xfu;
			uint32_t k = ~*key & 0x3u;

			*led = s | (k << 6);
			usleep(20000);
		}
		*led = saved;
	} else {
		usage();
	}

	munmap((void *)base, LW_SPAN);
	return 0;
}
