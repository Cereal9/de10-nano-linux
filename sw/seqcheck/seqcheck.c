// SPDX-License-Identifier: GPL-2.0-only
// seqcheck: stream the ADC through the IIO buffer and prove no sample was
// lost (milestone C, steps C1, C2 and C4).
//
//   seqcheck [-r HZ] [-t SECONDS] [-p] [-f] [-q]
//
//     -r HZ       set the sample rate first (sampling_frequency)
//     -t SECONDS  stop after this long (default: run until Ctrl-C)
//     -p          PATTERN mode: the FPGA stores the sequence number instead
//                 of the ADC sample, so every sample value is checked too
//     -f          FIFO mode: the CPU reads every word over the bus (C1), even
//                 if the FPGA and driver can stream by DMA (C4, the default)
//     -q          no per-second lines, only the summary
//
// Every word from adc_stream (hw/ip/ltc2308/rtl/adc_stream.v) carries
//   [31:16] SEQ, [15] VALID, [14:12] channel, [11:0] sample
// and SEQ counts every sample the FPGA produces, kept or dropped. So a lost
// sample anywhere between the ADC and this program (FPGA FIFO full, kernel
// buffer full, a driver bug) shows up as a jump in SEQ. This program checks
// every word, prints a line a second, and a summary at the end. Exit status
// 0 means no jump, no invalid word, and (with -p) no wrong value.
//
// Needs root (it writes the IIO sysfs files) and the hw/adc overlay with the
// milestone C driver. It finds the device by its name, "ltc2308", and
// leaves the buffer stopped when it ends.
//
// The busy column is the whole CPU's (both cores) non-idle time over the
// last second, from /proc/stat: the cost of the transfer for C2.

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define SYS_IIO		"/sys/bus/iio/devices"
#define PATTERN_PARAM	"/sys/module/ltc2308_ctrl/parameters/pattern"
#define DMA_PARAM	"/sys/module/ltc2308_ctrl/parameters/dma"	// C4 driver only
#define KBUF_SAMPLES	"65536"		// kernel buffer: 0.65 s at 100 ksps
#define READ_WORDS	4096

#define WORD_SEQ(w)	((w) >> 16)
#define WORD_VALID(w)	(((w) >> 15) & 1)
#define WORD_CH(w)	(((w) >> 12) & 7)
#define WORD_SAMPLE(w)	((w) & 0xfff)

static volatile sig_atomic_t stop;
static char devdir[300];		// /sys/bus/iio/devices/iio:deviceN

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

static int write_file(const char *path, const char *value)
{
	int fd = open(path, O_WRONLY);
	ssize_t n;

	if (fd < 0) {
		fprintf(stderr, "seqcheck: %s: %s\n", path, strerror(errno));
		return -1;
	}
	n = write(fd, value, strlen(value));
	close(fd);
	if (n < 0) {
		fprintf(stderr, "seqcheck: writing '%s' to %s: %s\n", value, path,
			strerror(errno));
		return -1;
	}
	return 0;
}

static int write_dev(const char *name, const char *value)
{
	char path[400];

	snprintf(path, sizeof(path), "%s/%s", devdir, name);
	return write_file(path, value);
}

static int read_dev(const char *name, char *buf, size_t len)
{
	char path[400];
	FILE *f;

	snprintf(path, sizeof(path), "%s/%s", devdir, name);
	f = fopen(path, "r");
	if (!f || !fgets(buf, (int)len, f)) {
		if (f)
			fclose(f);
		return -1;
	}
	fclose(f);
	buf[strcspn(buf, "\n")] = '\0';
	return 0;
}

// Find the IIO device named "ltc2308"; fills devdir, returns N or -1.
static int find_device(void)
{
	DIR *d = opendir(SYS_IIO);
	struct dirent *e;
	int found = -1;

	if (!d) {
		perror("seqcheck: " SYS_IIO);
		return -1;
	}
	while ((e = readdir(d))) {
		char path[300], name[64];
		FILE *f;

		if (strncmp(e->d_name, "iio:device", 10))
			continue;
		snprintf(path, sizeof(path), SYS_IIO "/%s/name", e->d_name);
		f = fopen(path, "r");
		if (!f)
			continue;
		if (fgets(name, sizeof(name), f) && !strcmp(name, "ltc2308\n")) {
			snprintf(devdir, sizeof(devdir), SYS_IIO "/%s", e->d_name);
			found = atoi(e->d_name + 10);
		}
		fclose(f);
		if (found >= 0)
			break;
	}
	closedir(d);
	return found;
}

// Non-idle and total jiffies of all CPUs, from the first line of /proc/stat.
static int cpu_times(unsigned long long *busy, unsigned long long *total)
{
	unsigned long long v[8] = { 0 };
	FILE *f = fopen("/proc/stat", "r");
	int n;

	if (!f)
		return -1;
	n = fscanf(f, "cpu %llu %llu %llu %llu %llu %llu %llu %llu", &v[0],
		   &v[1], &v[2], &v[3], &v[4], &v[5], &v[6], &v[7]);
	fclose(f);
	if (n < 5)
		return -1;
	*total = v[0] + v[1] + v[2] + v[3] + v[4] + v[5] + v[6] + v[7];
	*busy = *total - v[3] - v[4];	// minus idle and iowait
	return 0;
}

static double now(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

// Totals for the whole run, and for the current one-second line.
static uint64_t total, lost, invalid, wrong, gaps, sec_words, sec_lost;
static unsigned int min = 4095, max;
static long expect = -1;		// SEQ of the next word; -1 before the first
static int use_pattern;

static void check_words(const uint32_t *words, size_t count)
{
	for (size_t i = 0; i < count; i++) {
		uint32_t w = words[i];
		unsigned int s = WORD_SAMPLE(w);

		if (!WORD_VALID(w) || WORD_CH(w) != 0) {
			invalid++;
			continue;
		}
		if (expect >= 0 && WORD_SEQ(w) != (uint32_t)expect) {
			unsigned int jump = (WORD_SEQ(w) - expect) & 0xffff;

			gaps++;
			lost += jump;
			sec_lost += jump;
			if (gaps <= 10)
				printf("  gap: SEQ %ld expected, got %u: %u lost\n",
				       expect, WORD_SEQ(w), jump);
		}
		if (use_pattern && s != (WORD_SEQ(w) & 0xfff))
			wrong++;
		if (s < min)
			min = s;
		if (s > max)
			max = s;
		expect = (WORD_SEQ(w) + 1) & 0xffff;
	}
	total += count;
	sec_words += count;
}

static void usage(void)
{
	fprintf(stderr, "usage: seqcheck [-r HZ] [-t SECONDS] [-p] [-f] [-q]\n");
	exit(2);
}

int main(int argc, char **argv)
{
	const char *rate = NULL;
	double seconds = 0;
	int quiet = 0, fifo_mode = 0, has_dma_param, opt, devnum, fd, ret = 1;
	uint64_t leftover;
	char path[64], buf[64], old_pattern[8] = "N", old_dma[8] = "Y";
	static uint32_t words[READ_WORDS];

	unsigned long long b0, t0, b1, t1, bs, ts;
	double start, last;

	while ((opt = getopt(argc, argv, "r:t:pfq")) != -1) {
		switch (opt) {
		case 'r': rate = optarg; break;
		case 't': seconds = atof(optarg); break;
		case 'p': use_pattern = 1; break;
		case 'f': fifo_mode = 1; break;
		case 'q': quiet = 1; break;
		default: usage();
		}
	}
	if (optind != argc)
		usage();

	devnum = find_device();
	if (devnum < 0) {
		fprintf(stderr, "seqcheck: no IIO device named ltc2308 "
			"(is the adc overlay applied?)\n");
		return 1;
	}
	if (access(PATTERN_PARAM, F_OK) == 0) {
		FILE *f = fopen(PATTERN_PARAM, "r");

		if (f) {
			if (!fgets(old_pattern, sizeof(old_pattern), f))
				strcpy(old_pattern, "N");
			fclose(f);
			old_pattern[strcspn(old_pattern, "\n")] = '\0';
		}
	}

	has_dma_param = access(DMA_PARAM, F_OK) == 0;
	if (has_dma_param) {
		FILE *f = fopen(DMA_PARAM, "r");

		if (f) {
			if (!fgets(old_dma, sizeof(old_dma), f))
				strcpy(old_dma, "Y");
			fclose(f);
			old_dma[strcspn(old_dma, "\n")] = '\0';
		}
	} else if (fifo_mode) {
		fprintf(stderr, "seqcheck: -f: driver has no dma parameter (FIFO mode already)\n");
	}

	// Stopped first, in case an earlier run was killed.
	write_dev("buffer/enable", "0");
	if (rate && write_dev("sampling_frequency", rate))
		return 1;
	if ((has_dma_param && write_file(DMA_PARAM, fifo_mode ? "0" : "1")) ||
	    write_file(PATTERN_PARAM, use_pattern ? "1" : "0") ||
	    write_dev("scan_elements/in_voltage0_en", "1") ||
	    write_dev("buffer/length", KBUF_SAMPLES))
		return 1;

	snprintf(path, sizeof(path), "/dev/iio:device%d", devnum);
	fd = open(path, O_RDONLY);
	if (fd < 0) {
		fprintf(stderr, "seqcheck: %s: %s\n", path, strerror(errno));
		return 1;
	}

	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	if (read_dev("sampling_frequency", buf, sizeof(buf)))
		strcpy(buf, "?");
	printf("seqcheck: %s, %s Hz, %s, %s%s\n", path, buf,
	       use_pattern ? "PATTERN data" : "ADC data",
	       has_dma_param && !fifo_mode ? "DMA if the FPGA has it (see dmesg)" : "FIFO",
	       seconds > 0 ? "" : ", Ctrl-C to stop");
	if (!quiet)
		printf("%6s %10s %8s %6s %5s %5s %6s\n", "time", "samples",
		       "rate", "lost", "min", "max", "busy");

	if (cpu_times(&b0, &t0))
		b0 = t0 = 0;
	bs = b0;			// for the whole-run average
	ts = t0;
	if (write_dev("buffer/enable", "1")) {
		close(fd);
		goto restore;
	}
	start = last = now();

	while (!stop) {
		ssize_t n = read(fd, words, sizeof(words));
		double t;

		if (n < 0) {
			if (errno == EINTR)
				continue;
			perror("seqcheck: read");
			break;
		}
		check_words(words, (size_t)n / 4);

		t = now();
		if (t - last >= 1.0) {
			double busy = 0;

			if (!cpu_times(&b1, &t1) && t1 > t0)
				busy = 100.0 * (double)(b1 - b0) / (double)(t1 - t0);
			b0 = b1;
			t0 = t1;
			if (!quiet)
				printf("%5.0fs %10" PRIu64 " %8.0f %6" PRIu64
				       " %5u %5u %5.1f%%\n", t - start, total,
				       (double)sec_words / (t - last), sec_lost,
				       min, max, busy);
			fflush(stdout);
			sec_words = sec_lost = 0;
			last = t;
		}
		if (seconds > 0 && t - start >= seconds)
			break;
	}

	// Stop, then read what is still in the kernel buffer, so the total
	// is every sample the driver pushed (its "stream stopped" line in
	// dmesg gives the same number).
	write_dev("buffer/enable", "0");
	leftover = total;
	if (fcntl(fd, F_SETFL, O_NONBLOCK) == 0) {
		ssize_t n;

		while ((n = read(fd, words, sizeof(words))) > 0)
			check_words(words, (size_t)n / 4);
	}
	leftover = total - leftover;
	close(fd);

	printf("seqcheck: %" PRIu64 " samples (%" PRIu64 " read after stopping)"
	       " in %.1f s, %" PRIu64
	       " gaps (%" PRIu64 " lost), %" PRIu64 " invalid",
	       total, leftover, now() - start, gaps, lost, invalid);
	if (use_pattern)
		printf(", %" PRIu64 " wrong values", wrong);
	if (!cpu_times(&b1, &t1) && t1 > ts)
		printf(", CPU %.1f%% busy", 100.0 * (double)(b1 - bs) / (double)(t1 - ts));
	printf("\n");
	ret = (total > 0 && gaps == 0 && invalid == 0 && wrong == 0) ? 0 : 1;
	printf("%s\n", ret ? "FAIL" : "PASS");

restore:
	write_file(PATTERN_PARAM, old_pattern[0] == 'Y' ? "1" : "0");
	if (has_dma_param)
		write_file(DMA_PARAM, old_dma[0] == 'Y' ? "1" : "0");
	return ret;
}
