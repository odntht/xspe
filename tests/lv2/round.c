/* round.c - trunc and truncf as a program for LV2 has them (lv2math.h) are plainc.h's, bit for bit: at each power of two,
 * beside it and beside each half, on random numbers, for the zeros, what is no number and what has no end.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include <math.h>
#include "check.h"

/* the library's, called by their names, not the header's */
static double lib_trunc(double x) { return (trunc)(x); }
static float lib_truncf(float x) { return (truncf)(x); }

static uint64_t bits(double x) { uint64_t v; memcpy(&v, &x, 8); return v; }
static uint32_t bitsf(float x) { uint32_t v; memcpy(&v, &x, 4); return v; }
static double num(uint64_t v) { double x; memcpy(&x, &v, 8); return x; }
static float numf(uint32_t v) { float x; memcpy(&x, &v, 4); return x; }

static void both(uint64_t v)
{
	double x = num(v);
	float f = numf((uint32_t)(v >> 32));
	CHECK(bits(trunc(x)) == bits(lib_trunc(x)), v);
	/* (a signalling NaN is quiet once it was in a register of the processor) */
	if (f == f)
		CHECK(bitsf(truncf(f)) == bitsf(lib_truncf(f)), v >> 32);
}

void CTIL_N(main)(void)
{
	uint64_t v = 1, k;
	uint32_t i, j;
	for (i = 0; i < 2048; i++) /* each exponent, both signs: the power, its neighbours, one half more */
		for (j = 0; j < 8; j++) {
			k = (uint64_t)i << 52 | (j & 3 ? (j & 3) == 1 ? 1ull : (j & 3) == 2 ? 0xFFFFFFFFFFFFFull : 1ull << 51 : 0);
			if (i == 2047 && (k & 0xFFFFFFFFFFFFFull))
				k |= 1ull << 51;
			both(k | (uint64_t)(j >> 2) << 63);
		}
	for (i = 0; i < 4000; i++) { /* whole numbers and a half, and beside them */
		double h = (double)i + (i & 1 ? 0.5 : 0);
		both(bits(h));
		both(bits(h) + 1);
		both(bits(-h));
		both(bits(-h) - 1);
	}
	for (i = 0; i < 100000; i++) {
		v = v * 6364136223846793005ull + 1442695040888963407ull;
		k = v ^ v >> 29;
		if ((k >> 52 & 0x7FF) != 0x7FF)
			both(k);
		both((k & 0x800FFFFFFFFFFFFFull) | (uint64_t)(1010 + (v >> 40) % 60) << 52);
	}
	check_end("round");
}
