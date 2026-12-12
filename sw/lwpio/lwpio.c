// SPDX-License-Identifier: GPL-2.0-only
// lwpio: drive the LEDs and read the switches and buttons of the hw/base
// FPGA design, through the lightweight HPS-to-FPGA bridge.
//
//   lwpio led <0-255>   set LED[7:0]
//   lwpio led           show the LED value
//   lwpio sw            show SW[3:0]
//   lwpio key           show KEY[1:0] (1 = pressed)
//   lwpio watch         mirror SW onto LED[3:0] and KEY onto LED[7:6]
//                       until Ctrl-C
//   lwpio msel          show the FPGA's MSEL setting (SW10) and which .rbf
//                       format it needs; works with no FPGA design loaded
//
// Needs root (/dev/mem), a programmed FPGA, and the lightweight bridge
// enabled (U-Boot's "bridge enable" does this when it loads the .rbf). Reading
// the bridge while the FPGA is empty or the bridge is in reset hangs the CPU,
// so this checks both first.
//
// Register map (hw/base/soc_system.tcl), each an Avalon PIO, data at +0:
//   0xFF200000 led_pio, 0xFF200010 sw_pio, 0xFF200020 key_pio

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

static void usage(void)
{
	fprintf(stderr,
		"usage: lwpio led [0-255] | sw | key | watch | msel\n");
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
