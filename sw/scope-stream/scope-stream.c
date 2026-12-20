// SPDX-License-Identifier: GPL-2.0-only
// scope-stream: the board side of the live scope (milestone C, steps C5
// and C6). Streams the ADC through the IIO buffer, keeps the last samples
// in memory, and serves a web page plus a WebSocket that sends one frame
// per screen update.
//
//   scope-stream [-P PORT] [-r HZ] [-f FPS] [-p] [-q]
//
//     -P PORT   TCP port for the page and the WebSocket (default 8080)
//     -r HZ     sample rate to start with (default 100000)
//     -f FPS    frames a second sent to the browser (default 30)
//     -p        PATTERN mode: the FPGA sends the sequence number, a sawtooth
//     -q        no per-second status line
//
// Then open http://<board>:PORT/ in a browser. Needs root (it writes the
// IIO sysfs files) and the hw/adc overlay with the milestone C driver.
//
// Testing without the board: SCOPE_TEST_ROOT=DIR makes it look for
// DIR/sys/bus/iio/devices/iio:deviceN/ (plain files), DIR/pattern and the
// sample words in DIR/dev/iio:deviceN (a named pipe a generator writes).
// sw/scope-stream/fake-adc.py builds that directory and is the generator.
//
//   /dev/iio:deviceN ──read──> check SEQ ──> ring of the last 2^21 samples
//                                                    │ every 1/FPS s
//                                                    v
//   browser <──WebSocket, binary frame── min/max per column of the last
//          ──text: "tb N", "rate N",       screen (from the trigger point)
//            "trig 0|1", "level N",
//            "cols N"──>
//
// One program, one thread, one poll() loop: the IIO buffer, the listening
// socket and the one browser connection (a new one replaces the old,
// docs/milestone-c.md choice 11). Reading the ADC never waits for the
// network: if the browser hasn't taken the last frame yet, the next one is
// skipped and counted.
//
// Frame sent to the browser (binary, little endian): a header of 16 u32,
// then COLS pairs of u16 {min, max}, 12-bit ADC codes (1 mV each):
//
//   [0] magic "SCP1"        [1] frame number       [2] measured rate, Hz
//   [3] samples per screen  [4] COLS               [5] flags: 1 triggered,
//                                                      2 PATTERN, 4 trigger on
//   [6] trigger level       [7] lost samples (SEQ jumps, since start)
//   [8] samples, low 32     [9] samples, high 32   [10] this program's CPU,
//                                                      0.1% of one core
//   [11] whole CPU busy, 0.1%  [12] frames skipped  [13] sample rate set, Hz
//   [14] samples before the trigger point  [15] 0
//
// The display data is min/max per screen column, as real scopes do, so a
// spike one sample wide still shows when 100 000 samples become 1000
// columns (choice 9).
//
// Spectrum (milestone E4). If the IIO device "ltc2308-fft" is there (the
// FPGA's FFT, 1024 points), its frames are read too, and the newest whole
// one goes to the browser after a screen frame, as a second binary message:
//
//   [0] magic "SPC1"   [1] frames received   [2] sample rate set, Hz
//   [3] bins (512)     [4] flags: 1 Hann, 2 FIR, 4 PATTERN
//   [5] frame number gaps   [6] torn frames   [7] FRAME_DIV
//   then 512 pairs of i32 {re, im}: the FPGA's bins as they are
//
// FRAME_DIV is set so the FPGA sends about as many spectra as screen
// frames (rate / 1024 / FPS); it changes with the sample rate. The page
// turns the bins into dB. Text commands "win 0|1" and "fir 0|1" set the
// window (rectangular, Hann) and the FPGA's low-pass filter.

#define _GNU_SOURCE
#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/timerfd.h>
#include <time.h>
#include <unistd.h>

// ---- The page, built into the binary (sw/scope-stream/index.html) ---------
// .incbin's path is relative to where the compiler runs: the repository
// root, as the Makefile does.
__asm__(".section .rodata\n"
	".global page_html\n"
	"page_html:\n"
	".incbin \"sw/scope-stream/index.html\"\n"
	".global page_html_end\n"
	"page_html_end:\n"
	".byte 0\n"
	".previous\n");
extern const char page_html[], page_html_end[];

static char SYS_IIO[300] = "/sys/bus/iio/devices";
static char PATTERN_PARAM[300] = "/sys/module/ltc2308_ctrl/parameters/pattern";
static char DEV_DIR[300] = "/dev";
#define KBUF_SAMPLES	"262144"	// kernel buffer: 2.6 s at 100 ksps
#define READ_WORDS	16384

#define RING_BITS	21		// 2M samples: 21 s at 100 ksps
#define RING_LEN	(1u << RING_BITS)
#define RING_MASK	(RING_LEN - 1)

#define MAX_COLS	4096
#define HDR_WORDS	16
#define MAGIC		0x31504353	// "SCP1"
#define SPC_MAGIC	0x31435053	// "SPC1": a spectrum (E4)
#define SPC_HDR		8
#define BINS		512
#define FFT_WORDS	(2 * BINS)	// an FFT frame: re, im per bin
#define MIN_RATE	1000
#define MAX_RATE	373134		// DIV 134 at 50 MHz
#define TRIG_HYST	20		// codes: the input must go this far below the level first

#define WORD_SEQ(w)	((w) >> 16)
#define WORD_VALID(w)	(((w) >> 15) & 1)
#define WORD_SAMPLE(w)	((w) & 0xfff)

static volatile sig_atomic_t stop;
static char devdir[600];
static int pattern_on;

// ---- Small helpers (as in sw/seqcheck) --------------------------------------

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

static int write_file(const char *path, const char *value)
{
	int fd = open(path, O_WRONLY | O_TRUNC);	// O_TRUNC: for the plain files of SCOPE_TEST_ROOT
	ssize_t n;

	if (fd < 0) {
		fprintf(stderr, "scope-stream: %s: %s\n", path, strerror(errno));
		return -1;
	}
	n = write(fd, value, strlen(value));
	close(fd);
	if (n < 0) {
		fprintf(stderr, "scope-stream: writing '%s' to %s: %s\n", value,
			path, strerror(errno));
		return -1;
	}
	return 0;
}

static int write_dev(const char *name, const char *value)
{
	char path[700];

	snprintf(path, sizeof(path), "%s/%s", devdir, name);
	return write_file(path, value);
}

static long read_dev_long(const char *name)
{
	char path[700], buf[64];
	FILE *f;
	long v = -1;

	snprintf(path, sizeof(path), "%s/%s", devdir, name);
	f = fopen(path, "r");
	if (f) {
		if (fgets(buf, sizeof(buf), f))
			v = strtol(buf, NULL, 10);
		fclose(f);
	}
	return v;
}

// The IIO device called `want` ("ltc2308\n"): its number, and its sysfs
// directory in `dir`; -1 if there is none.
static int find_named(const char *want, char *dir, size_t len)
{
	DIR *d = opendir(SYS_IIO);
	struct dirent *e;
	int found = -1;

	if (!d)
		return -1;
	while ((e = readdir(d))) {
		char path[600], name[64];
		FILE *f;

		if (strncmp(e->d_name, "iio:device", 10))
			continue;
		snprintf(path, sizeof(path), "%s/%s/name", SYS_IIO, e->d_name);
		f = fopen(path, "r");
		if (!f)
			continue;
		if (fgets(name, sizeof(name), f) && !strcmp(name, want)) {
			snprintf(dir, len, "%s/%s", SYS_IIO, e->d_name);
			found = atoi(e->d_name + 10);
		}
		fclose(f);
		if (found >= 0)
			break;
	}
	closedir(d);
	return found;
}

static int find_device(void)
{
	return find_named("ltc2308\n", devdir, sizeof(devdir));
}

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
	*busy = *total - v[3] - v[4];
	return 0;
}

static double clock_s(clockid_t id)
{
	struct timespec ts;

	clock_gettime(id, &ts);
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

// ---- SHA-1 and base64, for the WebSocket handshake (RFC 6455 4.2.2) --------
// The key the browser sends, plus a fixed GUID, hashed with SHA-1 (FIPS
// 180-4), base64 encoded, goes back in Sec-WebSocket-Accept.

static uint32_t rol(uint32_t x, int n)
{
	return (x << n) | (x >> (32 - n));
}

static void sha1(const uint8_t *msg, size_t len, uint8_t out[20])
{
	uint32_t h[5] = { 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476,
			  0xc3d2e1f0 };
	uint8_t block[64];
	uint64_t bits = (uint64_t)len * 8;
	size_t total = ((len + 8) / 64 + 1) * 64;	// padded length

	for (size_t off = 0; off < total; off += 64) {
		uint32_t w[80], a, b, c, d, e, f, k, t;

		// Message bytes, then 0x80, zeros, and the bit length at the end.
		for (int i = 0; i < 64; i++) {
			size_t p = off + i;

			if (p < len)
				block[i] = msg[p];
			else if (p == len)
				block[i] = 0x80;
			else if (p >= total - 8)
				block[i] = (uint8_t)(bits >> (8 * (total - 1 - p)));
			else
				block[i] = 0;
		}
		for (int i = 0; i < 16; i++)
			w[i] = (uint32_t)block[4 * i] << 24 | (uint32_t)block[4 * i + 1] << 16 |
			       (uint32_t)block[4 * i + 2] << 8 | block[4 * i + 3];
		for (int i = 16; i < 80; i++)
			w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);

		a = h[0]; b = h[1]; c = h[2]; d = h[3]; e = h[4];
		for (int i = 0; i < 80; i++) {
			if (i < 20) {
				f = (b & c) | (~b & d);
				k = 0x5a827999;
			} else if (i < 40) {
				f = b ^ c ^ d;
				k = 0x6ed9eba1;
			} else if (i < 60) {
				f = (b & c) | (b & d) | (c & d);
				k = 0x8f1bbcdc;
			} else {
				f = b ^ c ^ d;
				k = 0xca62c1d6;
			}
			t = rol(a, 5) + f + e + k + w[i];
			e = d; d = c; c = rol(b, 30); b = a; a = t;
		}
		h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
	}
	for (int i = 0; i < 5; i++) {
		out[4 * i] = (uint8_t)(h[i] >> 24);
		out[4 * i + 1] = (uint8_t)(h[i] >> 16);
		out[4 * i + 2] = (uint8_t)(h[i] >> 8);
		out[4 * i + 3] = (uint8_t)h[i];
	}
}

static void base64(const uint8_t *in, size_t len, char *out)
{
	static const char tbl[] =
		"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
	size_t i, o = 0;

	for (i = 0; i + 2 < len; i += 3) {
		uint32_t v = (uint32_t)in[i] << 16 | (uint32_t)in[i + 1] << 8 | in[i + 2];

		out[o++] = tbl[v >> 18];
		out[o++] = tbl[(v >> 12) & 63];
		out[o++] = tbl[(v >> 6) & 63];
		out[o++] = tbl[v & 63];
	}
	if (i < len) {
		uint32_t v = (uint32_t)in[i] << 16 | (i + 1 < len ? (uint32_t)in[i + 1] << 8 : 0);

		out[o++] = tbl[v >> 18];
		out[o++] = tbl[(v >> 12) & 63];
		out[o++] = i + 1 < len ? tbl[(v >> 6) & 63] : '=';
		out[o++] = '=';
	}
	out[o] = '\0';
}

// Known answer from RFC 6455 section 1.3, checked at start-up.
static int ws_selftest(void)
{
	const char *key = "dGhlIHNhbXBsZSBub25jZQ==258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
	uint8_t d[20];
	char b64[32];

	sha1((const uint8_t *)key, strlen(key), d);
	base64(d, 20, b64);
	return strcmp(b64, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") ? -1 : 0;
}

// ---- Samples -------------------------------------------------------------------

static uint16_t ring[RING_LEN];		// sample codes, by count mod RING_LEN
static uint64_t head;			// samples stored since start

// Min and max of every 64 samples, kept as they arrive, so a frame at a
// long timebase reads 64 times fewer values (500 000 samples a screen:
// 7 800 blocks instead of every sample, 30 times a second).
#define BLK_BITS	6
#define BLK		(1u << BLK_BITS)
#define NBLK		(RING_LEN / BLK)
static uint16_t blk_min[NBLK], blk_max[NBLK];	// block k/BLK at (k/BLK) % NBLK
static uint64_t lost, sec_count, invalid;
static long expect = -1;

static void take_words(const uint32_t *w, size_t n)
{
	for (size_t i = 0; i < n; i++) {
		if (!WORD_VALID(w[i])) {
			invalid++;
			continue;
		}
		if (expect >= 0 && WORD_SEQ(w[i]) != (uint32_t)expect)
			lost += (WORD_SEQ(w[i]) - expect) & 0xffff;
		expect = (WORD_SEQ(w[i]) + 1) & 0xffff;
		uint16_t v = (uint16_t)WORD_SAMPLE(w[i]);
		uint32_t b = (uint32_t)(head >> BLK_BITS) % NBLK;

		ring[head & RING_MASK] = v;
		if ((head & (BLK - 1)) == 0) {
			blk_min[b] = v;
			blk_max[b] = v;
		} else {
			if (v < blk_min[b]) blk_min[b] = v;
			if (v > blk_max[b]) blk_max[b] = v;
		}
		head++;
		sec_count++;
	}
}

// ---- Display settings, changed by the page ------------------------------------

static uint32_t spp = 10000;		// samples per screen
static uint32_t cols = 1000;
static int trig_on = 1;
static uint32_t trig_level = 2048;
static uint64_t last_start;		// first sample of the last frame shown

// Where the screen starts. With the trigger on: the latest rising crossing
// of the level (after being TRIG_HYST below it) that still has a whole
// screen after it, placed a tenth of the way in; never earlier than the
// last frame, so the picture doesn't go backwards. Without one (or with
// the trigger off): the latest screen ("auto").
static uint64_t frame_start(int *triggered)
{
	uint64_t pre = spp / 10, end, lo, t;
	uint64_t newest = head - spp;	// the latest whole screen

	*triggered = 0;
	if (!trig_on || head < (uint64_t)spp + 2)
		return newest;
	end = head - (spp - pre);	// a crossing at t needs samples to t - pre + spp
	// Search back at most one more screen (2 * spp <= RING_LEN / 2: all
	// still in the ring), and only after the last frame's crossing.
	lo = head > 2 * (uint64_t)spp + pre + 1 ? head - 2 * (uint64_t)spp : pre + 1;
	if (lo < last_start + pre + 1)
		lo = last_start + pre + 1;
	for (t = end; t > lo; t--) {
		if (ring[t & RING_MASK] >= trig_level &&
		    ring[(t - 1) & RING_MASK] < trig_level) {
			// Armed: somewhere in the 256 samples before, it was well below.
			uint64_t k, from = t > 256 ? t - 256 : 0;

			for (k = t - 1; k > from; k--)
				if ((uint32_t)ring[k & RING_MASK] + TRIG_HYST < trig_level)
					break;
			if (k > from) {
				*triggered = 1;
				return t - pre;
			}
		}
	}
	return newest;
}

// ---- WebSocket connection ----------------------------------------------------------

static int client = -1;			// the browser's WebSocket, or -1
static uint8_t out_buf[HDR_WORDS * 4 + MAX_COLS * 4 + 16 + 8 + SPC_HDR * 4 + BINS * 8];
static size_t out_len, out_off;		// a frame still being sent
static uint8_t in_buf[4096];
static size_t in_len;
static uint32_t frames, skipped;
#ifdef SCOPE_SELFCHECK
static uint64_t selfchecked;	// columns checked against a full scan
#endif

// ---- Spectrum (milestone E4) ------------------------------------------------------

static char fftdir[600];		// sysfs directory, "" if no FFT device
static int fft_fd = -1;
static uint32_t fft_frame[FFT_WORDS];	// the frame being read
static size_t fft_fill;			// bytes of it so far
static uint32_t spec[FFT_WORDS];	// the newest whole frame
static int spec_new, fft_hann = 1, fft_fir;
static uint32_t spec_frames, spec_gaps, spec_torn, fft_div = 1, spec_sec;
static long spec_tag = -1;
static int fps_set = 30;

static int write_fft(const char *name, const char *value)
{
	char path[700];

	snprintf(path, sizeof(path), "%s/%s", fftdir, name);
	return write_file(path, value);
}

// (Re)start the FFT stream: FRAME_DIV for about one spectrum a screen
// frame at this sample rate (FRAME_DIV only changes while stopped).
static void fft_start(long rate)
{
	char num[24];
	long div = (rate + 1024L * fps_set / 2) / (1024L * fps_set);

	if (!fftdir[0])
		return;
	fft_div = (uint32_t)(div < 1 ? 1 : div);
	snprintf(num, sizeof(num), "%u", fft_div);
	write_fft("buffer/enable", "0");
	write_fft("frame_div", num);
	write_fft("window", fft_hann ? "hann" : "rect");
	write_fft("fir", fft_fir ? "1" : "0");
	write_fft("pattern", pattern_on ? "1" : "0");
	write_fft("scan_elements/in_voltage0_en", "1");
	write_fft("buffer/length", "65536");
	fft_fill = 0;
	spec_tag = -1;
	write_fft("buffer/enable", "1");
}

// Whole frames only; check each one's number, keep the newest.
static void fft_read(void)
{
	ssize_t n;

	while ((n = read(fft_fd, (uint8_t *)fft_frame + fft_fill,
			 sizeof(fft_frame) - fft_fill)) > 0) {
		uint32_t tag, i;

		fft_fill += (size_t)n;
		if (fft_fill < sizeof(fft_frame))
			continue;
		fft_fill = 0;
		tag = fft_frame[0] >> 24;
		for (i = 1; i < FFT_WORDS && fft_frame[i] >> 24 == tag; i++)
			;
		if (i < FFT_WORDS) {
			spec_torn++;
			continue;
		}
		if (spec_tag >= 0 && tag != ((uint32_t)spec_tag + fft_div) % 256)
			spec_gaps++;
		spec_tag = tag;
		memcpy(spec, fft_frame, sizeof(spec));
		spec_new = 1;
		spec_frames++;
		spec_sec++;
	}
}

// Append the newest spectrum to out_buf as a second WebSocket message.
static void put32(uint8_t *p, uint32_t v);
static uint32_t rate_set;

static void append_spectrum(void)
{
	size_t plen = SPC_HDR * 4 + BINS * 8;
	uint8_t *p = out_buf + out_len;
	uint32_t i, flags = 0;

	if (!spec_new)
		return;
	spec_new = 0;
	p[0] = 0x82;			// FIN, binary
	p[1] = 126;
	p[2] = (uint8_t)(plen >> 8);
	p[3] = (uint8_t)plen;
	p += 4;
	if (fft_hann) flags |= 1;
	if (fft_fir) flags |= 2;
	if (pattern_on) flags |= 4;
	put32(p + 0, SPC_MAGIC);
	put32(p + 4, spec_frames);
	put32(p + 8, rate_set);
	put32(p + 12, BINS);
	put32(p + 16, flags);
	put32(p + 20, spec_gaps);
	put32(p + 24, spec_torn);
	put32(p + 28, fft_div);
	p += SPC_HDR * 4;
	// The 24-bit values, sign-extended to 32.
	for (i = 0; i < FFT_WORDS; i++)
		put32(p + 4 * i, (uint32_t)((int32_t)(spec[i] << 8) >> 8));
	out_len += 4 + plen;
}

static void client_close(void)
{
	if (client >= 0)
		close(client);
	client = -1;
	out_len = out_off = 0;
	in_len = 0;
}

// Send what we can without blocking; the rest goes when poll says writable.
static void client_flush(void)
{
	while (client >= 0 && out_off < out_len) {
		ssize_t n = send(client, out_buf + out_off, out_len - out_off,
				 MSG_NOSIGNAL | MSG_DONTWAIT);

		if (n < 0) {
			if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
				client_close();
			return;
		}
		out_off += (size_t)n;
	}
	if (out_off >= out_len)
		out_len = out_off = 0;
}

// Text command from the page: "<name> <number>".
static void command(const char *s)
{
	char name[16];
	long v;
	char num[24];

	if (sscanf(s, "%15s %ld", name, &v) != 2)
		return;
	if (!strcmp(name, "tb")) {
		if (v < 16) v = 16;
		if (v > (long)(RING_LEN / 4)) v = RING_LEN / 4;
		spp = (uint32_t)v;
		last_start = 0;
	} else if (!strcmp(name, "cols")) {
		if (v < 16) v = 16;
		if (v > MAX_COLS) v = MAX_COLS;
		cols = (uint32_t)v;
	} else if (!strcmp(name, "trig")) {
		trig_on = v != 0;
	} else if (!strcmp(name, "level")) {
		if (v < 0) v = 0;
		if (v > 4095) v = 4095;
		trig_level = (uint32_t)v;
	} else if (!strcmp(name, "rate")) {
		// sampling_frequency can change while the buffer runs: the FPGA
		// takes the new period at its next sample.
		if (v < MIN_RATE) v = MIN_RATE;
		if (v > MAX_RATE) v = MAX_RATE;
		snprintf(num, sizeof(num), "%ld", v);
		write_dev("sampling_frequency", num);
		fft_start(v);		// FRAME_DIV follows the rate
	} else if (!strcmp(name, "win") && fftdir[0]) {
		fft_hann = v != 0;
		write_fft("window", fft_hann ? "hann" : "rect");
	} else if (!strcmp(name, "fir") && fftdir[0]) {
		fft_fir = v != 0;
		write_fft("fir", fft_fir ? "1" : "0");
	}
}

// Messages from the browser: masked frames (RFC 6455 5.2). Text is a
// command; close ends the connection; ping is answered; others ignored.
static void client_read(void)
{
	ssize_t n = recv(client, in_buf + in_len, sizeof(in_buf) - in_len, MSG_DONTWAIT);

	if (n <= 0) {
		if (n == 0 || (errno != EAGAIN && errno != EINTR))
			client_close();
		return;
	}
	in_len += (size_t)n;
	for (;;) {
		size_t hdr = 2, plen, i;
		uint8_t op, *mask, *p;

		if (in_len < 2)
			return;
		op = in_buf[0] & 0x0f;
		plen = in_buf[1] & 0x7f;
		if (plen == 126) {
			if (in_len < 4)
				return;
			plen = (size_t)in_buf[2] << 8 | in_buf[3];
			hdr = 4;
		} else if (plen == 127 || !(in_buf[1] & 0x80)) {
			client_close();		// too big for us, or unmasked
			return;
		}
		if (hdr + 4 + plen > sizeof(in_buf)) {
			client_close();
			return;
		}
		if (in_len < hdr + 4 + plen)
			return;
		mask = in_buf + hdr;
		p = mask + 4;
		for (i = 0; i < plen; i++)
			p[i] ^= mask[i & 3];
		if (op == 1) {
			char cmd[128];
			size_t m = plen < sizeof(cmd) - 1 ? plen : sizeof(cmd) - 1;

			memcpy(cmd, p, m);
			cmd[m] = '\0';
			command(cmd);
		} else if (op == 8) {
			client_close();
			return;
		} else if (op == 9 && out_len == 0 && plen <= 125) {
			out_buf[0] = 0x8a;	// pong, same payload
			out_buf[1] = (uint8_t)plen;
			memcpy(out_buf + 2, p, plen);
			out_len = 2 + plen;
			client_flush();
		}
		memmove(in_buf, in_buf + hdr + 4 + plen, in_len - (hdr + 4 + plen));
		in_len -= hdr + 4 + plen;
	}
}

static void put32(uint8_t *p, uint32_t v)
{
	p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8);
	p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}

// Status figures, updated once a second.
static uint32_t rate_meas, cpu_self10, cpu_all10;

static void send_frame(void)
{
	uint32_t n = cols, i, flags = 0;
	uint8_t *p;
	size_t plen;
	uint64_t start;
	int triggered;

	if (client < 0 || head < spp)
		return;
	if (out_len) {			// the last one hasn't gone yet
		skipped++;
		return;
	}
	start = frame_start(&triggered);
	last_start = start;
	if (n > spp)
		n = spp;		// fewer samples than columns: one each

	plen = HDR_WORDS * 4 + (size_t)n * 4;
	out_buf[0] = 0x82;		// FIN, binary
	if (plen < 126) {
		out_buf[1] = (uint8_t)plen;
		p = out_buf + 2;
	} else {
		out_buf[1] = 126;
		out_buf[2] = (uint8_t)(plen >> 8);
		out_buf[3] = (uint8_t)plen;
		p = out_buf + 4;
	}
	out_len = (size_t)(p - out_buf) + plen;

	if (triggered) flags |= 1;
	if (pattern_on) flags |= 2;
	if (trig_on) flags |= 4;
	put32(p + 0, MAGIC);
	put32(p + 4, ++frames);
	put32(p + 8, rate_meas);
	put32(p + 12, spp);
	put32(p + 16, n);
	put32(p + 20, flags);
	put32(p + 24, trig_level);
	put32(p + 28, (uint32_t)lost);
	put32(p + 32, (uint32_t)head);
	put32(p + 36, (uint32_t)(head >> 32));
	put32(p + 40, cpu_self10);
	put32(p + 44, cpu_all10);
	put32(p + 48, skipped);
	put32(p + 52, rate_set);
	put32(p + 56, spp / 10);
	put32(p + 60, 0);
	p += HDR_WORDS * 4;

	// Column i covers samples [start + i*spp/n, start + (i+1)*spp/n).
	for (i = 0; i < n; i++) {
		uint64_t a = start + (uint64_t)i * spp / n;
		uint64_t b = start + (uint64_t)(i + 1) * spp / n;

		// Wide columns (4 blocks or more): boundaries rounded down to a
		// block, so the column is whole blocks and no single samples. It
		// moves by under 64 samples, a quarter of a column at most, and
		// neighbours still share their boundary. Down, not to nearest, so
		// the last column never reaches past head. (500 ms/div on a
		// 1000-column canvas is 500 samples a column.)
		if (spp / n >= 4 * BLK) {
			a &= ~(uint64_t)(BLK - 1);
			b &= ~(uint64_t)(BLK - 1);
		}
		uint16_t mn = 4095, mx = 0;

		uint64_t k = a;

		// Whole 64-sample blocks from the block table (they are complete:
		// b <= head), single samples at the two ends.
		if (b - a >= 2 * BLK) {
			uint64_t ba = (a + BLK - 1) & ~(uint64_t)(BLK - 1);
			uint64_t bb = b & ~(uint64_t)(BLK - 1);

			for (; k < ba; k++) {
				uint16_t s = ring[k & RING_MASK];

				if (s < mn) mn = s;
				if (s > mx) mx = s;
			}
			for (; k < bb; k += BLK) {
				uint32_t j = (uint32_t)(k >> BLK_BITS) % NBLK;

				if (blk_min[j] < mn) mn = blk_min[j];
				if (blk_max[j] > mx) mx = blk_max[j];
			}
		}
		for (; k < b; k++) {
			uint16_t s = ring[k & RING_MASK];

			if (s < mn) mn = s;
			if (s > mx) mx = s;
		}
#ifdef SCOPE_SELFCHECK
		// Test build only: the block table must give what a scan gives.
		{
			uint16_t cmn = 4095, cmx = 0;

			for (uint64_t c = a; c < b; c++) {
				uint16_t s = ring[c & RING_MASK];

				if (s < cmn) cmn = s;
				if (s > cmx) cmx = s;
			}
			if (cmn != mn || cmx != mx) {
				fprintf(stderr, "selfcheck: column %u [%llu, %llu): %u/%u, scan %u/%u\n",
					i, (unsigned long long)a, (unsigned long long)b, mn, mx, cmn, cmx);
				abort();
			}
			selfchecked++;
		}
#endif
		p[0] = (uint8_t)mn; p[1] = (uint8_t)(mn >> 8);
		p[2] = (uint8_t)mx; p[3] = (uint8_t)(mx >> 8);
		p += 4;
	}
	append_spectrum();
	out_off = 0;
	client_flush();
}

// ---- HTTP: the page, or the WebSocket upgrade ------------------------------------------
// Called on a new connection. The request is small and arrives at once on
// a LAN; wait for it at most 300 ms (the kernel buffer holds 2.6 s).

static void send_all(int fd, const void *buf, size_t len)
{
	const char *p = buf;

	while (len) {
		ssize_t n = send(fd, p, len, MSG_NOSIGNAL);

		if (n <= 0)
			return;
		p += n;
		len -= (size_t)n;
	}
}

static const char *header_value(char *req, const char *name)
{
	size_t nl = strlen(name);

	for (char *line = strstr(req, "\r\n"); line; line = strstr(line + 2, "\r\n")) {
		char *l = line + 2;

		if (!strncasecmp(l, name, nl) && l[nl] == ':') {
			char *v = l + nl + 1, *e;

			while (*v == ' ')
				v++;
			e = strstr(v, "\r\n");
			if (e)
				*e = '\0';
			return v;
		}
	}
	return NULL;
}

static void http_accept(int lsock)
{
	char req[4096], resp[512], acc[64];
	struct timeval tv = { 0, 300000 };
	size_t len = 0;
	int fd = accept(lsock, NULL, NULL), one = 1;
	const char *key;

	if (fd < 0)
		return;
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
	while (len < sizeof(req) - 1) {
		ssize_t n = recv(fd, req + len, sizeof(req) - 1 - len, 0);

		if (n <= 0)
			break;
		len += (size_t)n;
		req[len] = '\0';
		if (strstr(req, "\r\n\r\n"))
			break;
	}
	req[len] = '\0';
	if (!strstr(req, "\r\n\r\n")) {
		close(fd);
		return;
	}

	if (!strncmp(req, "GET /ws ", 8) && (key = header_value(req, "Sec-WebSocket-Key"))) {
		char cat[128];
		uint8_t d[20];

		snprintf(cat, sizeof(cat), "%s258EAFA5-E914-47DA-95CA-C5AB0DC85B11", key);
		sha1((const uint8_t *)cat, strlen(cat), d);
		base64(d, 20, acc);
		snprintf(resp, sizeof(resp),
			 "HTTP/1.1 101 Switching Protocols\r\n"
			 "Upgrade: websocket\r\nConnection: Upgrade\r\n"
			 "Sec-WebSocket-Accept: %s\r\n\r\n", acc);
		send_all(fd, resp, strlen(resp));
		client_close();		// one browser: the new one wins
		client = fd;
		fcntl(fd, F_SETFL, O_NONBLOCK);
		setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
		last_start = 0;
		return;
	}
	if (!strncmp(req, "GET / ", 6) || !strncmp(req, "GET /index.html ", 16)) {
		size_t plen = (size_t)(page_html_end - page_html);

		snprintf(resp, sizeof(resp),
			 "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
			 "Content-Length: %zu\r\nCache-Control: no-store\r\n"
			 "Connection: close\r\n\r\n", plen);
		send_all(fd, resp, strlen(resp));
		send_all(fd, page_html, plen);
	} else {
		const char *nf = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n"
				 "Connection: close\r\n\r\n";

		send_all(fd, nf, strlen(nf));
	}
	close(fd);
}

// ---- Main loop -------------------------------------------------------------------------

static void usage(void)
{
	fprintf(stderr, "usage: scope-stream [-P PORT] [-r HZ] [-f FPS] [-p] [-q]\n");
	exit(2);
}

int main(int argc, char **argv)
{
	int port = 8080, fps = 30, quiet = 0, opt, devnum, fftnum, fd, lsock, tfd, one = 1;
	long rate = 100000;
	char path[400], num[24], old_pattern[8] = "N";
	const char *test_root = getenv("SCOPE_TEST_ROOT");
	static uint32_t words[READ_WORDS];
	struct sockaddr_in addr;
	struct itimerspec its;
	unsigned long long b0 = 0, t0 = 0, b1, t1;
	double last, cpu_last;

	while ((opt = getopt(argc, argv, "P:r:f:pq")) != -1) {
		switch (opt) {
		case 'P': port = atoi(optarg); break;
		case 'r': rate = atol(optarg); break;
		case 'f': fps = atoi(optarg); break;
		case 'p': pattern_on = 1; break;
		case 'q': quiet = 1; break;
		default: usage();
		}
	}
	if (optind != argc || port <= 0 || port > 65535 || fps < 1 || fps > 100 ||
	    rate < MIN_RATE || rate > MAX_RATE)
		usage();
	if (test_root) {
		snprintf(SYS_IIO, sizeof(SYS_IIO), "%s/sys/bus/iio/devices", test_root);
		snprintf(PATTERN_PARAM, sizeof(PATTERN_PARAM), "%s/pattern", test_root);
		snprintf(DEV_DIR, sizeof(DEV_DIR), "%s/dev", test_root);
	}
	if (ws_selftest()) {
		fprintf(stderr, "scope-stream: SHA-1/base64 self-test failed\n");
		return 1;
	}

	devnum = find_device();
	if (devnum < 0) {
		fprintf(stderr, "scope-stream: no IIO device named ltc2308 "
			"(is the adc overlay applied?)\n");
		return 1;
	}
	{
		FILE *f = fopen(PATTERN_PARAM, "r");

		if (f) {
			if (!fgets(old_pattern, sizeof(old_pattern), f))
				strcpy(old_pattern, "N");
			fclose(f);
		}
	}
	snprintf(num, sizeof(num), "%ld", rate);
	write_dev("buffer/enable", "0");
	if (write_dev("sampling_frequency", num) ||
	    write_file(PATTERN_PARAM, pattern_on ? "1" : "0") ||
	    write_dev("scan_elements/in_voltage0_en", "1") ||
	    write_dev("buffer/length", KBUF_SAMPLES))
		return 1;

	lsock = socket(AF_INET, SOCK_STREAM, 0);
	setsockopt(lsock, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
	memset(&addr, 0, sizeof(addr));
	addr.sin_family = AF_INET;
	addr.sin_port = htons((uint16_t)port);
	addr.sin_addr.s_addr = htonl(INADDR_ANY);
	if (lsock < 0 || bind(lsock, (struct sockaddr *)&addr, sizeof(addr)) ||
	    listen(lsock, 4)) {
		fprintf(stderr, "scope-stream: port %d: %s\n", port, strerror(errno));
		return 1;
	}

	snprintf(path, sizeof(path), "%s/iio:device%d", DEV_DIR, devnum);
	fd = open(path, O_RDONLY | O_NONBLOCK);
	if (fd < 0) {
		fprintf(stderr, "scope-stream: %s: %s\n", path, strerror(errno));
		return 1;
	}
	// The spectrum, if the FPGA and driver have it (milestone E4).
	fps_set = fps;
	fftnum = find_named("ltc2308-fft\n", fftdir, sizeof(fftdir));
	if (fftnum >= 0) {
		snprintf(path, sizeof(path), "%s/iio:device%d", DEV_DIR, fftnum);
		fft_fd = open(path, O_RDONLY | O_NONBLOCK);
		if (fft_fd < 0) {
			fprintf(stderr, "scope-stream: %s: %s (no spectrum)\n", path, strerror(errno));
			fftdir[0] = '\0';
		}
	} else {
		fftdir[0] = '\0';
	}
	snprintf(path, sizeof(path), "%s/iio:device%d", DEV_DIR, devnum);

	tfd = timerfd_create(CLOCK_MONOTONIC, TFD_NONBLOCK);
	its.it_interval.tv_sec = 0;
	its.it_interval.tv_nsec = 1000000000L / fps;
	its.it_value = its.it_interval;
	timerfd_settime(tfd, 0, &its, NULL);

	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	signal(SIGPIPE, SIG_IGN);
	if (write_dev("buffer/enable", "1"))
		return 1;
	rate_set = (uint32_t)read_dev_long("sampling_frequency");
	fft_start(rate_set);
	printf("scope-stream: %s at %u Hz%s%s, http://<this board>:%d/\n", path,
	       rate_set, pattern_on ? ", PATTERN" : "",
	       fftdir[0] ? ", with the spectrum" : "", port);
	fflush(stdout);
	cpu_times(&b0, &t0);
	last = clock_s(CLOCK_MONOTONIC);
	cpu_last = clock_s(CLOCK_PROCESS_CPUTIME_ID);

	while (!stop) {
		struct pollfd pf[5] = {
			{ .fd = fd, .events = POLLIN },
			{ .fd = lsock, .events = POLLIN },
			{ .fd = tfd, .events = POLLIN },
			{ .fd = fft_fd, .events = POLLIN },	// -1: ignored
			{ .fd = client, .events = POLLIN | (out_len ? POLLOUT : 0) },
		};
		double t;

		if (poll(pf, client >= 0 ? 5 : 4, 1000) < 0) {
			if (errno == EINTR)
				continue;
			perror("scope-stream: poll");
			break;
		}
		if (pf[0].revents & POLLIN) {
			ssize_t n;

			while ((n = read(fd, words, sizeof(words))) > 0)
				take_words(words, (size_t)n / 4);
			if (n < 0 && errno != EAGAIN && errno != EINTR) {
				perror("scope-stream: read");
				break;
			}
		}
		if (pf[0].revents & (POLLERR | POLLHUP)) {
			fprintf(stderr, "scope-stream: the IIO device went away\n");
			break;
		}
		if (pf[1].revents & POLLIN)
			http_accept(lsock);
		if (fft_fd >= 0 && (pf[3].revents & POLLIN))
			fft_read();
		if (client >= 0 && (pf[4].revents & (POLLERR | POLLHUP)))
			client_close();
		if (client >= 0 && (pf[4].revents & POLLIN))
			client_read();
		if (client >= 0 && (pf[4].revents & POLLOUT))
			client_flush();
		if (pf[2].revents & POLLIN) {
			uint64_t ticks;

			if (read(tfd, &ticks, sizeof(ticks)) > 0)
				send_frame();
		}

		t = clock_s(CLOCK_MONOTONIC);
		if (t - last >= 1.0) {
			double c = clock_s(CLOCK_PROCESS_CPUTIME_ID);

			rate_meas = (uint32_t)((double)sec_count / (t - last) + 0.5);
			cpu_self10 = (uint32_t)(1000.0 * (c - cpu_last) / (t - last));
			if (!cpu_times(&b1, &t1) && t1 > t0)
				cpu_all10 = (uint32_t)(1000.0 * (double)(b1 - b0) / (double)(t1 - t0));
			b0 = b1; t0 = t1;
			rate_set = (uint32_t)read_dev_long("sampling_frequency");
			if (!quiet) {
				printf("%8.0f Hz, %" PRIu64 " lost, %s, %u frames sent, %u skipped, "
				       "self %.1f%%, CPU %.1f%%", rate_meas > 0 ? (double)rate_meas : 0.0,
				       lost, client >= 0 ? "browser connected" : "no browser",
				       frames, skipped, cpu_self10 / 10.0, cpu_all10 / 10.0);
				if (fftdir[0])
					printf(", spectra %u/s (%u gaps, %u torn)", spec_sec,
					       spec_gaps, spec_torn);
				printf("\n");
				fflush(stdout);
			}
			sec_count = 0;
			spec_sec = 0;
			last = t;
			cpu_last = c;
		}
	}

	write_dev("buffer/enable", "0");
	if (fftdir[0]) {
		write_fft("buffer/enable", "0");
		close(fft_fd);
		printf("scope-stream: %u spectra, %u gaps, %u torn\n", spec_frames,
		       spec_gaps, spec_torn);
	}
	client_close();
	close(fd);
	close(lsock);
	write_file(PATTERN_PARAM, old_pattern[0] == 'Y' ? "1" : "0");
	printf("scope-stream: %" PRIu64 " samples, %" PRIu64 " lost, %" PRIu64
	       " invalid, %u frames sent, %u skipped\n", head, lost, invalid, frames, skipped);
#ifdef SCOPE_SELFCHECK
	printf("selfcheck: %llu columns matched a full scan\n", (unsigned long long)selfchecked);
#endif
	return lost || invalid ? 1 : 0;
}
