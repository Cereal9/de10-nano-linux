// SPDX-License-Identifier: GPL-2.0-only
// fftref: the software reference for milestone E (step E1). The FFT and the
// FIR filter, written the way the FPGA will do them, so the testbenches
// have exact answers and the ARM has numbers to beat.
//
//   fftref golden DIR   write the test vectors for the testbenches into DIR
//                       (make sim does this, into out/build/sim)
//   fftref check        each FFT vector: the fixed-point model against the
//                       double-precision DFT; prints the error
//   fftref fir-rom      print the FIR coefficient ROM as Verilog
//                       (hw/ip/fft/rtl/fir_coef_rom.v is this output)
//   fftref twiddle-rom  the same for the FFT's twiddle factors
//                       (hw/ip/fft/rtl/fft_twiddle_rom.v)
//   fftref hann-rom     and for the Hann window (hw/ip/fft/rtl/fft_hann_rom.v)
//   fftref pattern-check
//                       CHECK for the four PATTERN frames, both windows
//                       (what `lwpio fft` must read on the board)
//   fftref bench [N]    time N frames (default 10000) of the float FFT and
//                       of the fixed-point model
//   fftref stream [SECONDS]
//                       on the board (milestone E4): read spectrum frames
//                       from the FPGA through the IIO device "ltc2308-fft"
//                       for SECONDS (default 10; 0: until Ctrl-C). Checks
//                       every frame is whole and numbered FRAME_DIV after
//                       the last; with PATTERN on (and the FIR off), that
//                       every word equals this model's. Prints a line a
//                       second; exits 1 if anything was wrong
//
// Three FFTs, one size (1024 points, real samples in, bins 0 to 511 out):
//
//   - fixed: the hardware model. Integers only, in the order the FPGA does
//     them (milestone-e.md, "Design choices" 3 and 4): centre the 12-bit
//     sample, window it (Q0.16), store it in bit-reversed order, then 10
//     stages of 512 radix-2 butterflies with Q1.16 twiddles, each product
//     rounded by adding 1 << 15 and shifting right by 16. The RTL must
//     match this bit for bit.
//   - float: an ordinary radix-2 FFT in float; the ARM's "plain C" number.
//   - dft: each bin as a sum of 1024 terms in double, the textbook formula.
//     Slow and obviously right: the truth the other two are measured
//     against.
//
// And one filter: fir, a 31-tap low-pass with its cutoff at a tenth of the
// sample rate (windowed sinc), on the unsigned 12-bit samples, one output
// per input, as hw/ip/fft/rtl/fir_lowpass.v does it.
//
// Hex files from `golden` (one value a line, as $readmemh reads them):
//   fft_<v>_<w>_in.hex       1024 samples, 3 hex digits (12 bits, unsigned)
//   fft_<v>_<w>_s<k>.hex     1024 values after the load pass (k = 0) and
//                            after stage k (1 to 10): 12 hex digits,
//                            {re[23:0], im[23:0]}
//   fft_<v>_<w>_bins.hex     the 512 bins out (same format as s10, first half)
//   fir_<v>_in.hex, fir_<v>_out.hex   samples in and out, 3 hex digits
//   fir_coef.hex             the 31 coefficients, 4 hex digits (signed 16)
//   fft_twiddle.hex          the 512 twiddles, 9 hex digits, {re[17:0], im[17:0]}
//   fft_hann.hex             the 1024 window values, 4 hex digits
// The FIR vectors are the FFT ones up to ramp0, and "extreme": the largest
// and the most negative sum the accumulator can see.
// <v> is the vector (impulse, dc, tone, between, two, alt, noise, ramp0 to
// ramp3, firnoise: noise through the FIR), <w> the window (rect or hann).
//   fft_check.hex            CHECK (fft_regs) for ramp0..3 rect, then
//                            ramp0..3 hann: the sum of re + im over the 512
//                            bins, mod 2^32, 8 hex digits

#include <errno.h>
#include <fcntl.h>
#include <glob.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define N       1024		// FFT points
#define LOG2N   10		// stages
#define HALF    (N / 2)		// bins out, butterflies a stage, twiddles
#define MID     2048		// mid-scale: the sample that means 0 V AC

#define FIR_TAPS 31
#define FIR_CUT  0.1		// cutoff as a fraction of the sample rate

// ---------------------------------------------------------------------------
// Tables, made once. The hardware ROMs hold the same numbers.

// Twiddle k: W = e^(-2 pi i k / N) = cos - i sin, in Q1.16 (1.0 = 65536),
// so 18 bits signed. k = 0 to 511.
static int32_t tw_re[HALF], tw_im[HALF];

// Hann window, periodic (denominator N, as for an FFT), Q0.16 unsigned:
// 0.5 (1 - cos(2 pi n / N)) * 65536, at most 65535 so it fits 16 bits.
static uint32_t hann[N];

static int16_t fir_coef[FIR_TAPS];

static unsigned int bitrev(unsigned int i)
{
	unsigned int r = 0;

	for (int b = 0; b < LOG2N; b++)
		r |= ((i >> b) & 1u) << (LOG2N - 1 - b);
	return r;
}

static int32_t q16(double v)
{
	return (int32_t)lround(v * 65536.0);
}

// Windowed sinc, Hamming window, scaled to Q0.16 and then adjusted so the
// taps add up to exactly 65536: a DC input comes out unchanged.
static void make_fir(void)
{
	const int m = FIR_TAPS / 2;
	double h[FIR_TAPS];
	int32_t sum = 0;

	for (int i = 0; i < FIR_TAPS; i++) {
		int n = i - m;
		double s = n ? sin(2 * M_PI * FIR_CUT * n) / (M_PI * n) : 2 * FIR_CUT;
		double w = 0.54 - 0.46 * cos(2 * M_PI * i / (FIR_TAPS - 1));

		h[i] = s * w;
	}
	double total = 0;

	for (int i = 0; i < FIR_TAPS; i++)
		total += h[i];
	for (int i = 0; i < FIR_TAPS; i++) {
		fir_coef[i] = (int16_t)q16(h[i] / total);
		sum += fir_coef[i];
	}
	fir_coef[m] += (int16_t)(65536 - sum);	// the rounding error into the centre tap
}

static void make_tables(void)
{
	for (int k = 0; k < HALF; k++) {
		tw_re[k] = q16(cos(2 * M_PI * k / N));
		tw_im[k] = q16(-sin(2 * M_PI * k / N));
	}
	for (int n = 0; n < N; n++) {
		int32_t v = q16(0.5 * (1 - cos(2 * M_PI * n / N)));

		hann[n] = v > 65535 ? 65535u : (uint32_t)v;
	}
	make_fir();
}

// ---------------------------------------------------------------------------
// The fixed-point model of the FPGA's FFT

// Add half, shift right arithmetically: the one rounding used everywhere.
// (Right shift of a negative int64_t is arithmetic with GCC, as in Verilog's
// >>> on a signed value.)
static int64_t rnd16(int64_t v)
{
	return (v + (1 << 15)) >> 16;
}

static int over;	// a value outside 24 bits signed (must never happen)

static int32_t chk24(int64_t v)
{
	if (v < -(1 << 23) || v >= (1 << 23))
		over++;
	return (int32_t)v;
}

// One frame. sample[] are the 12-bit ADC values in arrival order. If
// stages is not NULL, stages[k] gets the RAM contents after the load pass
// (k = 0) and after each stage k = 1 to 10, re then im. bins[] gets X[0]
// to X[511].
static void fft_fixed(const uint16_t sample[N], int window,
		      int32_t stages[LOG2N + 1][2][N], int32_t bins[2][HALF])
{
	static int32_t re[2][N], im[2][N];	// the two work RAMs (ping-pong)
	int cur = 0;

	// Load pass: RAM address i holds sample bitrev(i), centred and windowed.
	for (int i = 0; i < N; i++) {
		int n = (int)bitrev((unsigned int)i);
		int32_t x = (int32_t)sample[n] - MID;

		re[0][i] = window ? chk24(rnd16((int64_t)x * hann[n])) : x;
		im[0][i] = 0;
	}
	if (stages) {
		memcpy(stages[0][0], re[0], sizeof(re[0]));
		memcpy(stages[0][1], im[0], sizeof(im[0]));
	}

	// Stage s, butterfly j: the address generator of milestone-e.md.
	for (int s = 0; s < LOG2N; s++) {
		int span = 1 << s, nxt = cur ^ 1;

		for (int j = 0; j < HALF; j++) {
			int top = ((j >> s) << (s + 1)) + (j & (span - 1));
			int bot = top + span;
			int k = (j & (span - 1)) << (LOG2N - 1 - s);
			int64_t br = re[cur][bot], bi = im[cur][bot];
			// t = b * W: four multiplies, two sums, each sum rounded once
			int64_t tr = rnd16(br * tw_re[k] - bi * tw_im[k]);
			int64_t ti = rnd16(br * tw_im[k] + bi * tw_re[k]);

			re[nxt][top] = chk24(re[cur][top] + tr);
			im[nxt][top] = chk24(im[cur][top] + ti);
			re[nxt][bot] = chk24(re[cur][top] - tr);
			im[nxt][bot] = chk24(im[cur][top] - ti);
		}
		cur = nxt;
		if (stages) {
			memcpy(stages[s + 1][0], re[cur], sizeof(re[0]));
			memcpy(stages[s + 1][1], im[cur], sizeof(im[0]));
		}
	}
	memcpy(bins[0], re[cur], sizeof(bins[0]));
	memcpy(bins[1], im[cur], sizeof(bins[1]));
}

// ---------------------------------------------------------------------------
// The float FFT: the same algorithm, as anyone would write it in C.

static float ftw_re[HALF], ftw_im[HALF], fhann[N];

static void make_float_tables(void)
{
	for (int k = 0; k < HALF; k++) {
		ftw_re[k] = (float)cos(2 * M_PI * k / N);
		ftw_im[k] = (float)-sin(2 * M_PI * k / N);
	}
	for (int n = 0; n < N; n++)
		fhann[n] = (float)(0.5 * (1 - cos(2 * M_PI * n / N)));
}

static void fft_float(const uint16_t sample[N], int window, float out_re[N], float out_im[N])
{
	for (int i = 0; i < N; i++) {
		int n = (int)bitrev((unsigned int)i);
		float x = (float)((int)sample[n] - MID);

		out_re[i] = window ? x * fhann[n] : x;
		out_im[i] = 0;
	}
	for (int s = 0; s < LOG2N; s++) {
		int span = 1 << s;

		for (int base = 0; base < N; base += 2 * span) {
			for (int m = 0; m < span; m++) {
				int top = base + m, bot = top + span;
				int k = m << (LOG2N - 1 - s);
				float tr = out_re[bot] * ftw_re[k] - out_im[bot] * ftw_im[k];
				float ti = out_re[bot] * ftw_im[k] + out_im[bot] * ftw_re[k];

				out_re[bot] = out_re[top] - tr;
				out_im[bot] = out_im[top] - ti;
				out_re[top] += tr;
				out_im[top] += ti;
			}
		}
	}
}

// ---------------------------------------------------------------------------
// The truth: X[k] = sum over n of x[n] e^(-2 pi i k n / N), in double, with
// the exact window.

static void dft(const uint16_t sample[N], int window, double out_re[HALF], double out_im[HALF])
{
	for (int k = 0; k < HALF; k++) {
		double sr = 0, si = 0;

		for (int n = 0; n < N; n++) {
			double x = (double)((int)sample[n] - MID);
			double a = 2 * M_PI * (double)((k * n) % N) / N;

			if (window)
				x *= 0.5 * (1 - cos(2 * M_PI * n / N));
			sr += x * cos(a);
			si -= x * sin(a);
		}
		out_re[k] = sr;
		out_im[k] = si;
	}
}

// ---------------------------------------------------------------------------
// The FIR model: y[n] = sum of c[i] x[n - i], rounded as everywhere, then
// clamped to 0..4095 (a sharp step overshoots). Before the first sample
// the history is 0.

static void fir(const uint16_t *in, uint16_t *out, int len)
{
	for (int n = 0; n < len; n++) {
		int64_t acc = 0;

		for (int i = 0; i < FIR_TAPS; i++)
			if (n - i >= 0)
				acc += (int64_t)fir_coef[i] * in[n - i];
		int64_t y = rnd16(acc);

		out[n] = (uint16_t)(y < 0 ? 0 : y > 4095 ? 4095 : y);
	}
}

// ---------------------------------------------------------------------------
// Test vectors

enum { V_IMPULSE, V_DC, V_TONE, V_BETWEEN, V_TWO, V_ALT, V_NOISE,
       V_RAMP0, V_RAMP1, V_RAMP2, V_RAMP3, V_FIRNOISE, V_COUNT };

static const char *const vname[V_COUNT] = {
	"impulse", "dc", "tone", "between", "two", "alt", "noise",
	"ramp0", "ramp1", "ramp2", "ramp3", "firnoise",
};

static uint32_t lcg = 12345;	// fixed seed: the same noise every run

static uint32_t rnd(void)
{
	lcg = lcg * 1664525u + 1013904223u;
	return lcg >> 8;
}

static uint16_t clamp12(double v)
{
	long r = lround(v);

	return (uint16_t)(r < 0 ? 0 : r > 4095 ? 4095 : r);
}

static void fir(const uint16_t *in, uint16_t *out, int len);

static void make_vector(int v, uint16_t x[N])
{
	if (v == V_FIRNOISE) {	// "noise" through the FIR, as fft_stream does
		uint32_t saved = lcg;
		uint16_t raw[N];

		lcg = 12345;		// the same noise as V_NOISE
		make_vector(V_NOISE, raw);
		lcg = saved;
		fir(raw, x, N);
		return;
	}
	for (int n = 0; n < N; n++) {
		switch (v) {
		case V_IMPULSE:		// one sample at full scale, the rest at mid;
					// at n = 5, not 0, so its bins turn through
					// every phase and Hann doesn't zero it
			x[n] = n == 5 ? 4095 : MID;
			break;
		case V_DC:		// 1 V above mid-scale
			x[n] = MID + 1000;
			break;
		case V_TONE:		// exactly bin 64
			x[n] = clamp12(MID + 2000 * sin(2 * M_PI * 64 * n / N));
			break;
		case V_BETWEEN:		// half way between bins 100 and 101
			x[n] = clamp12(MID + 2000 * sin(2 * M_PI * 100.5 * n / N));
			break;
		case V_TWO:		// a big and a small tone, 40 dB apart
			x[n] = clamp12(MID + 1500 * sin(2 * M_PI * 37 * n / N)
				       + 15 * sin(2 * M_PI * 300.25 * n / N));
			break;
		case V_ALT:		// 0, 4095, 0, ...: all of it in the Nyquist bin
			x[n] = (n & 1) ? 4095 : 0;
			break;
		case V_NOISE:
			x[n] = (uint16_t)(rnd() & 0xfffu);
			break;
		default:		// PATTERN: a 12-bit counter, frame r of four
			x[n] = (uint16_t)(((v - V_RAMP0) * N + n) & 0xfffu);
			break;
		}
	}
}

// ---------------------------------------------------------------------------
// Commands

static FILE *open_out(const char *dir, const char *name)
{
	char path[4096];
	FILE *f;

	snprintf(path, sizeof(path), "%s/%s", dir, name);
	f = fopen(path, "w");
	if (!f) {
		fprintf(stderr, "fftref: %s: %s\n", path, strerror(errno));
		exit(1);
	}
	return f;
}

static void write_pairs(const char *dir, const char *name, const int32_t *re,
			const int32_t *im, int len)
{
	FILE *f = open_out(dir, name);

	for (int i = 0; i < len; i++)
		fprintf(f, "%06x%06x\n", (unsigned int)re[i] & 0xffffffu,
			(unsigned int)im[i] & 0xffffffu);
	fclose(f);
}

static void write_samples(const char *dir, const char *name, const uint16_t *x, int len)
{
	FILE *f = open_out(dir, name);

	for (int i = 0; i < len; i++)
		fprintf(f, "%03x\n", x[i]);
	fclose(f);
}

// CHECK for PATTERN frame r (0..3): sum of re + im over the bins, mod 2^32.
static uint32_t pattern_check(int r, int window)
{
	static int32_t bins[2][HALF];
	uint16_t x[N];
	uint32_t sum = 0;

	make_vector(V_RAMP0 + r, x);
	fft_fixed(x, window, NULL, bins);
	for (int k = 0; k < HALF; k++)
		sum += (uint32_t)bins[0][k] + (uint32_t)bins[1][k];
	return sum;
}

static int golden(const char *dir)
{
	static int32_t stages[LOG2N + 1][2][N];
	static int32_t bins[2][HALF];
	uint16_t x[N], y[N];
	char name[128];
	int files = 0;

	lcg = 12345;
	for (int v = 0; v < V_COUNT; v++) {
		make_vector(v, x);
		for (int w = 0; w < 2; w++) {
			const char *wn = w ? "hann" : "rect";

			snprintf(name, sizeof(name), "fft_%s_%s_in.hex", vname[v], wn);
			write_samples(dir, name, x, N);
			fft_fixed(x, w, stages, bins);
			for (int s = 0; s <= LOG2N; s++) {
				snprintf(name, sizeof(name), "fft_%s_%s_s%d.hex", vname[v], wn, s);
				write_pairs(dir, name, stages[s][0], stages[s][1], N);
			}
			snprintf(name, sizeof(name), "fft_%s_%s_bins.hex", vname[v], wn);
			write_pairs(dir, name, bins[0], bins[1], HALF);
			files += LOG2N + 3;
		}
		// The same samples through the FIR (the PATTERN ramps say nothing
		// more than one of them does).
		if (v <= V_RAMP0) {
			fir(x, y, N);
			snprintf(name, sizeof(name), "fir_%s_in.hex", vname[v]);
			write_samples(dir, name, x, N);
			snprintf(name, sizeof(name), "fir_%s_out.hex", vname[v]);
			write_samples(dir, name, y, N);
			files += 2;
		}
	}

	// The accumulator's worst cases: at sample 100 every positive tap sees
	// 4095 and every negative one 0 (the largest sum), at 400 the other
	// way round (the most negative). The FIR's accumulator width is set by
	// these.
	for (int n = 0; n < N; n++)
		x[n] = 0;
	for (int i = 0; i < FIR_TAPS; i++) {
		x[100 - i] = fir_coef[i] > 0 ? 4095 : 0;
		x[400 - i] = fir_coef[i] < 0 ? 4095 : 0;
	}
	fir(x, y, N);
	write_samples(dir, "fir_extreme_in.hex", x, N);
	write_samples(dir, "fir_extreme_out.hex", y, N);
	files += 2;

	FILE *f = open_out(dir, "fft_check.hex");

	for (int w = 0; w < 2; w++)
		for (int r = 0; r < 4; r++)
			fprintf(f, "%08x\n", pattern_check(r, w));
	fclose(f);
	files++;

	f = open_out(dir, "fft_twiddle.hex");

	for (int k = 0; k < HALF; k++)
		fprintf(f, "%09llx\n", ((unsigned long long)(tw_re[k] & 0x3ffff) << 18) |
			(unsigned long long)(tw_im[k] & 0x3ffff));
	fclose(f);
	f = open_out(dir, "fft_hann.hex");
	for (int n = 0; n < N; n++)
		fprintf(f, "%04x\n", hann[n]);
	fclose(f);
	files += 2;

	f = open_out(dir, "fir_coef.hex");

	for (int i = 0; i < FIR_TAPS; i++)
		fprintf(f, "%04x\n", (unsigned int)(uint16_t)fir_coef[i]);
	fclose(f);
	files++;

	if (over) {
		fprintf(stderr, "fftref: %d values outside 24 bits\n", over);
		return 1;
	}
	printf("fftref: %d files in %s\n", files, dir);
	return 0;
}

// For each vector and window: the largest difference between a fixed-point
// bin and the DFT's, in counts (re or im), and the largest bin, for scale.
static int check(void)
{
	static int32_t bins[2][HALF];
	static double tr[HALF], ti[HALF];
	static float fr[N], fi[N];
	uint16_t x[N];
	double worst = 0;

	lcg = 12345;
	printf("%-8s %-4s %12s %14s %14s\n", "vector", "win", "largest bin",
	       "fixed err", "float err");
	for (int v = 0; v < V_COUNT; v++) {
		make_vector(v, x);
		for (int w = 0; w < 2; w++) {
			double big = 0, ex = 0, ef = 0;

			fft_fixed(x, w, NULL, bins);
			fft_float(x, w, fr, fi);
			dft(x, w, tr, ti);
			for (int k = 0; k < HALF; k++) {
				big = fmax(big, hypot(tr[k], ti[k]));
				ex = fmax(ex, fmax(fabs(bins[0][k] - tr[k]), fabs(bins[1][k] - ti[k])));
				ef = fmax(ef, fmax(fabs(fr[k] - tr[k]), fabs(fi[k] - ti[k])));
			}
			printf("%-8s %-4s %12.1f %14.3f %14.3f\n", vname[v],
			       w ? "hann" : "rect", big, ex, ef);
			worst = fmax(worst, ex);
		}
	}
	printf("worst fixed-point error: %.3f counts (full scale 2^21 = 2097152)\n", worst);
	if (over) {
		printf("FAIL: %d values outside 24 bits\n", over);
		return 1;
	}
	return 0;
}

// A ROM as a Verilog module: an array filled in an initial block (Quartus
// makes a ROM in block RAM from it), registered read.
static void rom_module(const char *name, const char *what, int aw, int dw,
		       int depth, const unsigned long long *v)
{
	printf("// SPDX-License-Identifier: GPL-2.0-only\n"
	       "// Generated by `fftref %s` (sw/fftref/fftref.c): do not edit.\n"
	       "%s"
	       "//\n"
	       "// Hardware: a ROM in block RAM (%d x %d bits), registered read, one\n"
	       "// clock.\n"
	       "`timescale 1ns / 1ps\n"
	       "`default_nettype none\n"
	       "\n"
	       "module %s (\n"
	       "\tinput  wire          clk,\n"
	       "\tinput  wire [%d:0]    addr,\n"
	       "\toutput reg  [%d:0]   data\n"
	       ");\n"
	       "\treg [%d:0] rom [0:%d];\n"
	       "\n"
	       "\tinitial begin\n",
	       strcmp(name, "fft_twiddle_rom") == 0 ? "twiddle-rom" : "hann-rom",
	       what, depth, dw, name, aw - 1, dw - 1, dw - 1, depth - 1);
	for (int i = 0; i < depth; i++)
		printf("\t\trom[%d] = %d'h%0*llx;\n", i, dw, (dw + 3) / 4, v[i]);
	printf("\tend\n"
	       "\n"
	       "\talways @(posedge clk)\n"
	       "\t\tdata <= rom[addr];\n"
	       "endmodule\n"
	       "\n"
	       "`default_nettype wire\n");
}

static int twiddle_rom(void)
{
	static unsigned long long v[HALF];

	for (int k = 0; k < HALF; k++)
		v[k] = ((unsigned long long)(tw_re[k] & 0x3ffff) << 18) |
		       (unsigned long long)(tw_im[k] & 0x3ffff);
	rom_module("fft_twiddle_rom",
		   "// The FFT's twiddle factors W(k) = e^(-2 pi i k / 1024), k = 0..511:\n"
		   "// data = {re[17:0], im[17:0]} = {cos, -sin}, each signed Q1.16\n"
		   "// (65536 = 1.0, so W(0) = {65536, 0}).\n", 9, 36, HALF, v);
	return 0;
}

static int hann_rom(void)
{
	static unsigned long long v[N];

	for (int n = 0; n < N; n++)
		v[n] = hann[n];
	rom_module("fft_hann_rom",
		   "// The Hann window, periodic: 0.5 (1 - cos(2 pi n / 1024)) for\n"
		   "// n = 0..1023, unsigned Q0.16 (65535 at the top, so it fits 16 bits).\n",
		   10, 16, N, v);
	return 0;
}

static int fir_rom(void)
{
	printf("// SPDX-License-Identifier: GPL-2.0-only\n"
	       "// Generated by `fftref fir-rom` (sw/fftref/fftref.c): do not edit.\n"
	       "// The %d coefficients of the FIR low-pass, cutoff %.2f of the sample\n"
	       "// rate (windowed sinc, Hamming window), signed, 65536 = 1.0. They add\n"
	       "// up to exactly 65536, so DC passes unchanged.\n"
	       "//\n"
	       "// Hardware: a small ROM; Quartus makes it logic or a block RAM, as\n"
	       "// it sees fit. Registered read, one clock. Address 31 reads 0.\n"
	       "`timescale 1ns / 1ps\n"
	       "`default_nettype none\n"
	       "\n"
	       "module fir_coef_rom (\n"
	       "\tinput  wire        clk,\n"
	       "\tinput  wire [4:0]  addr,\n"
	       "\toutput reg  signed [15:0] data\n"
	       ");\n"
	       "\treg signed [15:0] rom [0:31];\n"
	       "\n"
	       "\tinitial begin\n", FIR_TAPS, FIR_CUT);
	for (int i = 0; i < FIR_TAPS; i++)
		printf("\t\trom[%2d] = %s16'sd%d;\n", i, fir_coef[i] < 0 ? "-" : " ",
		       abs(fir_coef[i]));
	for (int i = FIR_TAPS; i < 32; i++)
		printf("\t\trom[%2d] =  16'sd0;\n", i);
	printf("\tend\n"
	       "\n"
	       "\talways @(posedge clk)\n"
	       "\t\tdata <= rom[addr];\n"
	       "endmodule\n"
	       "\n"
	       "`default_nettype wire\n");
	return 0;
}

static double now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return (double)t.tv_sec + (double)t.tv_nsec * 1e-9;
}

static int bench(int frames)
{
	static int32_t bins[2][HALF];
	static float fr[N], fi[N];
	uint16_t x[N];
	volatile float sink = 0;
	double t0, tf, tx;

	lcg = 12345;
	make_vector(V_NOISE, x);

	t0 = now();
	for (int i = 0; i < frames; i++) {
		x[i & (N - 1)] ^= 1;		// a different frame each time
		fft_float(x, 1, fr, fi);
		sink += fr[1];
	}
	tf = (now() - t0) / frames;

	t0 = now();
	for (int i = 0; i < frames; i++) {
		x[i & (N - 1)] ^= 1;
		fft_fixed(x, 1, NULL, bins);
		sink += (float)bins[0][1];
	}
	tx = (now() - t0) / frames;

	printf("%d frames of 1024 points, Hann window\n", frames);
	printf("float FFT:   %8.1f us a frame (%6.0f frames/s on one core)\n", tf * 1e6, 1 / tf);
	printf("fixed model: %8.1f us a frame (%6.0f frames/s on one core)\n", tx * 1e6, 1 / tx);
	(void)sink;
	return 0;
}

// ---- stream: frames from the FPGA (milestone E4) ---------------------------

static char iio_dir[256];	// /sys/bus/iio/devices/iio:deviceN
static volatile sig_atomic_t stop;

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

// Find the IIO device named `name`; fills iio_dir. 0 if found.
static int iio_find(const char *name)
{
	glob_t g;
	int found = -1;

	if (glob("/sys/bus/iio/devices/iio:device*", 0, NULL, &g))
		return -1;
	for (size_t i = 0; i < g.gl_pathc && found; i++) {
		char path[300], buf[64] = "";
		FILE *f;

		snprintf(path, sizeof(path), "%s/name", g.gl_pathv[i]);
		f = fopen(path, "r");
		if (!f)
			continue;
		if (fgets(buf, sizeof(buf), f)) {
			buf[strcspn(buf, "\n")] = '\0';
			if (strcmp(buf, name) != 0) {
				fclose(f);
				continue;
			}
			snprintf(iio_dir, sizeof(iio_dir), "%s", g.gl_pathv[i]);
			found = 0;
		}
		fclose(f);
	}
	globfree(&g);
	return found;
}

static int sysfs_write(const char *attr, const char *val)
{
	char path[320];
	FILE *f;
	int ret;

	snprintf(path, sizeof(path), "%s/%s", iio_dir, attr);
	f = fopen(path, "w");
	if (!f) {
		fprintf(stderr, "fftref: %s: %s\n", path, strerror(errno));
		return -1;
	}
	ret = fputs(val, f) < 0;
	ret |= fclose(f) != 0;
	if (ret)
		fprintf(stderr, "fftref: writing %s to %s: %s\n", val, path, strerror(errno));
	return ret ? -1 : 0;
}

static int sysfs_read(const char *attr, char *buf, size_t len)
{
	char path[320];
	FILE *f;

	snprintf(path, sizeof(path), "%s/%s", iio_dir, attr);
	f = fopen(path, "r");
	if (!f || !fgets(buf, (int)len, f)) {
		fprintf(stderr, "fftref: %s: %s\n", path, strerror(errno));
		if (f)
			fclose(f);
		return -1;
	}
	fclose(f);
	buf[strcspn(buf, "\n")] = '\0';
	return 0;
}

static int stream(int seconds)
{
	static int32_t model[2][4][2][HALF];	// [window][ramp][re/im][bin]
	static uint32_t frame[N];
	char buf[64], dev[300];
	int hann, pat, fir_on, div, fd, ret = 0;
	long frames = 0, gaps = 0, torn = 0, wrong = 0, last_tag = -1;
	long sec_frames = 0;
	size_t fill = 0;
	double t0, tsec;

	if (iio_find("ltc2308-fft")) {
		fprintf(stderr, "fftref: no IIO device ltc2308-fft (overlay applied? FPGA with the FFT DMA?)\n");
		return 1;
	}
	if (sysfs_read("window", buf, sizeof(buf)))
		return 1;
	hann = strcmp(buf, "hann") == 0;
	if (sysfs_read("pattern", buf, sizeof(buf)))
		return 1;
	pat = atoi(buf);
	if (sysfs_read("fir", buf, sizeof(buf)))
		return 1;
	fir_on = atoi(buf);
	if (sysfs_read("frame_div", buf, sizeof(buf)))
		return 1;
	div = atoi(buf);
	for (int w = 0; w < 2; w++) {
		for (int r = 0; r < 4; r++) {
			uint16_t x[N];

			make_vector(V_RAMP0 + r, x);
			fft_fixed(x, w, NULL, model[w][r]);
		}
	}

	sysfs_write("buffer/enable", "0");	// a run left over: stop it
	if (sysfs_write("scan_elements/in_voltage0_en", "1") ||
	    sysfs_write("buffer/length", "65536") ||
	    sysfs_write("buffer/enable", "1"))
		return 1;
	snprintf(dev, sizeof(dev), "/dev/%s", strrchr(iio_dir, '/') + 1);
	fd = open(dev, O_RDONLY);
	if (fd < 0) {
		fprintf(stderr, "fftref: %s: %s\n", dev, strerror(errno));
		sysfs_write("buffer/enable", "0");
		return 1;
	}
	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	printf("%s: window %s, PATTERN %s, FIR %s, FRAME_DIV %d%s\n", dev, hann ? "hann" : "rect",
	       pat ? "on" : "off", fir_on ? "on" : "off", div,
	       pat && !fir_on ? ": checking every word against the model" : "");

	t0 = tsec = now();
	while (!stop && (seconds == 0 || now() - t0 < seconds)) {
		ssize_t n = read(fd, (char *)frame + fill, sizeof(frame) - fill);

		if (n < 0) {
			if (errno == EINTR)
				continue;
			fprintf(stderr, "fftref: read: %s\n", strerror(errno));
			ret = 1;
			break;
		}
		fill += (size_t)n;
		if (fill < sizeof(frame))
			continue;
		fill = 0;

		// A whole frame: one number in all its words...
		long tag = frame[0] >> 24;
		int bad = 0;

		for (int i = 1; i < N; i++)
			bad |= (long)(frame[i] >> 24) != tag;
		if (bad) {
			torn++;
			continue;
		}
		// ...FRAME_DIV after the last one (the first is 0)...
		if (tag != (last_tag < 0 ? 0 : (last_tag + div) & 0xff))
			gaps++;
		last_tag = tag;
		// ...and, in PATTERN mode, the model's ramp(tag mod 4).
		if (pat && !fir_on) {
			const int32_t (*m)[HALF] = model[hann][tag % 4];

			for (int k = 0; k < HALF; k++) {
				if ((frame[2 * k] & 0xffffff) != ((uint32_t)m[0][k] & 0xffffff) ||
				    (frame[2 * k + 1] & 0xffffff) != ((uint32_t)m[1][k] & 0xffffff)) {
					if (wrong < 5)
						fprintf(stderr, "frame %ld (number %ld) bin %d: (0x%06x, 0x%06x), model (0x%06x, 0x%06x)\n",
							frames, tag, k, frame[2 * k] & 0xffffff,
							frame[2 * k + 1] & 0xffffff,
							(uint32_t)m[0][k] & 0xffffff, (uint32_t)m[1][k] & 0xffffff);
					wrong++;
					break;
				}
			}
		}
		frames++;
		sec_frames++;
		if (now() - tsec >= 1.0) {
			printf("%6.0f s  %5ld frames/s  total %ld, gaps %ld, torn %ld, wrong %ld\n",
			       now() - t0, sec_frames, frames, gaps, torn, wrong);
			fflush(stdout);
			sec_frames = 0;
			tsec = now();
		}
	}
	close(fd);
	sysfs_write("buffer/enable", "0");
	if (sysfs_read("lost", buf, sizeof(buf)) == 0)
		printf("lost in the FPGA (no room in the ring): %s\n", buf);
	printf("%ld frames, %ld gaps, %ld torn, %ld wrong: %s\n", frames, gaps, torn, wrong,
	       !ret && frames && !gaps && !torn && !wrong ? "PASS" : "FAIL");
	return ret || !frames || gaps || torn || wrong;
}

static void usage(void)
{
	fprintf(stderr, "usage: fftref golden DIR | check | pattern-check | fir-rom | twiddle-rom |"
		" hann-rom | bench [frames] | stream [seconds]\n");
	exit(2);
}

int main(int argc, char **argv)
{
	if (argc < 2)
		usage();
	make_tables();
	make_float_tables();
	if (strcmp(argv[1], "golden") == 0 && argc == 3)
		return golden(argv[2]);
	if (strcmp(argv[1], "check") == 0 && argc == 2)
		return check();
	if (strcmp(argv[1], "fir-rom") == 0 && argc == 2)
		return fir_rom();
	if (strcmp(argv[1], "pattern-check") == 0 && argc == 2) {
		for (int w = 0; w < 2; w++)
			for (int r = 0; r < 4; r++)
				printf("%s %d 0x%08x\n", w ? "hann" : "rect", r, pattern_check(r, w));
		return 0;
	}
	if (strcmp(argv[1], "twiddle-rom") == 0 && argc == 2)
		return twiddle_rom();
	if (strcmp(argv[1], "hann-rom") == 0 && argc == 2)
		return hann_rom();
	if (strcmp(argv[1], "bench") == 0 && argc <= 3) {
		int n = argc == 3 ? atoi(argv[2]) : 10000;

		if (n <= 0)
			usage();
		return bench(n);
	}
	if (strcmp(argv[1], "stream") == 0 && argc <= 3)
		return stream(argc == 3 ? atoi(argv[2]) : 10);
	usage();
	return 2;
}
