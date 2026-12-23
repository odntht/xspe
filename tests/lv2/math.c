/* math.c - the functions of <math.h> that a kit on LV2 has from xcc's C library (lv2/mathlv2.c): each value within one unit in
 * the last place of Python's, which is worked out in double precision and rounded once.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include <math.h>

#include "check.h"

static const struct { uint32_t fn, x, y, want; } rows[] = {
	{ 0, 0x00000000, 0x00000000, 0x00000000 }, /* sinf(0) */
	{ 0, 0x358637BD, 0x00000000, 0x358637BD }, /* sinf(9.99999997e-07) */
	{ 0, 0x3F000000, 0x00000000, 0x3EF57744 }, /* sinf(0.5) */
	{ 0, 0x3F800000, 0x00000000, 0x3F576AA4 }, /* sinf(1) */
	{ 0, 0xC0000000, 0x00000000, 0xBF68C7B7 }, /* sinf(-2) */
	{ 0, 0x40490FDB, 0x00000000, 0xB3BBBD2E }, /* sinf(3.14159274) */
	{ 0, 0x40E80000, 0x00000000, 0x3F52B56E }, /* sinf(7.25) */
	{ 0, 0x447A2000, 0x00000000, 0x3F7ECA46 }, /* sinf(1000.5) */
	{ 0, 0xC640E6B6, 0x00000000, 0x3F344B08 }, /* sinf(-12345.6777) */
	{ 1, 0x00000000, 0x00000000, 0x3F800000 }, /* cosf(0) */
	{ 1, 0x3F000000, 0x00000000, 0x3F60A940 }, /* cosf(0.5) */
	{ 1, 0x3FC90FDB, 0x00000000, 0xB33BBD2E }, /* cosf(1.57079637) */
	{ 1, 0x40400000, 0x00000000, 0xBF7D7026 }, /* cosf(3) */
	{ 1, 0xC0D00000, 0x00000000, 0x3F7A01A6 }, /* cosf(-6.5) */
	{ 1, 0x42C88000, 0x00000000, 0x3F75F639 }, /* cosf(100.25) */
	{ 1, 0x47543180, 0x00000000, 0xBF79BFF2 }, /* cosf(54321.5) */
	{ 2, 0x3F800000, 0x00000000, 0x00000000 }, /* log2f(1) */
	{ 2, 0x40000000, 0x00000000, 0x3F800000 }, /* log2f(2) */
	{ 2, 0x3DCCCCCD, 0x00000000, 0xC0549A78 }, /* log2f(0.100000001) */
	{ 2, 0x40400000, 0x00000000, 0x3FCAE00D }, /* log2f(3) */
	{ 2, 0x0DA24260, 0x00000000, 0xC2C750D1 }, /* log2f(1e-30) */
	{ 2, 0x47800000, 0x00000000, 0x41800000 }, /* log2f(65536) */
	{ 2, 0x3F7FFFFE, 0x00000000, 0xB438AA3C }, /* log2f(0.999999881) */
	{ 2, 0x6217C9CE, 0x00000000, 0x428A7DE9 }, /* log2f(6.99999979e+20) */
	{ 3, 0x00000000, 0x00000000, 0x3F800000 }, /* exp2f(0) */
	{ 3, 0x3F800000, 0x00000000, 0x40000000 }, /* exp2f(1) */
	{ 3, 0xBF800000, 0x00000000, 0x3F000000 }, /* exp2f(-1) */
	{ 3, 0x3F000000, 0x00000000, 0x3FB504F3 }, /* exp2f(0.5) */
	{ 3, 0xC0500000, 0x00000000, 0x3DD744FD }, /* exp2f(-3.25) */
	{ 3, 0x412B3333, 0x00000000, 0x44CFEFC4 }, /* exp2f(10.6999998) */
	{ 3, 0x42C84000, 0x00000000, 0x718B95C2 }, /* exp2f(100.125) */
	{ 3, 0xC2F10000, 0x00000000, 0x033504F3 }, /* exp2f(-120.5) */
	{ 4, 0x40000000, 0x41200000, 0x44800000 }, /* powf(2, 10) */
	{ 4, 0x40000000, 0x3F000000, 0x3FB504F3 }, /* powf(2, 0.5) */
	{ 4, 0x41200000, 0xC0400000, 0x3A83126F }, /* powf(10, -3) */
	{ 4, 0x3F3C432D, 0x4019999A, 0x3EF4DD6F }, /* powf(0.735400021, 2.4000001) */
	{ 4, 0x3F800347, 0x459C4000, 0x3FD30C6E }, /* powf(1.00010002, 5000) */
	{ 4, 0xC0000000, 0x40400000, 0xC1000000 }, /* powf(-2, 3) */
	{ 4, 0x40400000, 0xBEAA7EFA, 0x3F3190C5 }, /* powf(3, -0.333000004) */
	{ 4, 0x00000000, 0x40000000, 0x00000000 }, /* powf(0, 2) */
	{ 4, 0x40A00000, 0x00000000, 0x3F800000 }, /* powf(5, 0) */
	{ 4, 0x3F000000, 0x3EE8BA2F, 0x3F3AD03E }, /* powf(0.5, 0.454545468) */
};

static float num(uint32_t b)
{
	float f;
	memcpy(&f, &b, sizeof f);
	return f;
}

void CTIL_N(main)(void)
{
	uint32_t i, exact = 0;
	for (i = 0; i < sizeof rows / sizeof rows[0]; i++) {
		volatile float x = num(rows[i].x), y = num(rows[i].y), r;
		uint32_t b, off;
		switch (rows[i].fn) {
		case 0: r = sinf(x); break;
		case 1: r = cosf(x); break;
		case 2: r = log2f(x); break;
		case 3: r = exp2f(x); break;
		default: r = powf(x, y); break;
		}
		{
			float v = r;
			memcpy(&b, &v, sizeof b);
		}
		off = b > rows[i].want ? b - rows[i].want : rows[i].want - b;
		CHECK(off <= 1, (uint64_t)i << 32 | b);
		exact += off == 0;
	}
	CHECK(exact * 10 >= i * 9, exact); /* nearly all of them to the bit */
	CHECK(ldexp(0.75, 10) == 768.0 && ldexp(1.0, -1074) > 0, 0);
	CHECK(log2(8.0) == 3.0 && exp2(-3.0) == 0.125, 0);
	{
		/* the 128-bit remainder, which the compiler calls a function for: (2^100 + 12345) mod 1000003 */
		__extension__ volatile unsigned __int128 n = ((__extension__(unsigned __int128)1) << 100) + 12345, d = 1000003;
		CHECK((uint64_t)(n % d) == 265454u, (uint64_t)(n % d));
	}
	CHECK(isnan(powf(-2.0f, 0.5f)) && isinf(log2f(0.0f)), 0);
	check_end("math");
}
