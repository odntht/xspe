/* plainc.c - the freestanding resolutes' plain C library functions (tools/ctil/resolute/common/plainc.h) against
 * the building system's own: the same answers over edge cases and pseudo-random ones, powf within one ulp.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* what plainc.h takes from its includer: a memcpy that copies upward (sqrt, scalbn, log2 and exp2 are the system's) */
static void *up_memcpy(void *restrict d, const void *restrict s, size_t n)
{
	volatile unsigned char *a = d;
	const unsigned char *b = s;
	while (n--)
		*a++ = *b++;
	return d;
}

/* plainc.h's functions under names of their own, beside the system's */
#define memcpy up_memcpy
#define memmove pc_memmove
#define memcmp pc_memcmp
#define bcmp pc_bcmp
#define strlen pc_strlen
#define strcmp pc_strcmp
#define strncmp pc_strncmp
#define strcpy pc_strcpy
#define strchr pc_strchr
#define strrchr pc_strrchr
#define memchr pc_memchr
#define fabs pc_fabs
#define fabsf pc_fabsf
#define copysign pc_copysign
#define copysignf pc_copysignf
#define trunc pc_trunc
#define truncf pc_truncf
#define floor pc_floor
#define floorf pc_floorf
#define ldexp pc_ldexp
#define modf pc_modf
#define powf pc_powf
#define __udivti3 pc_udivti3
#ifdef __SIZEOF_INT128__
#define CTIL_UDIVTI3
#endif
#include "plainc.h"
#undef memcpy
#undef memmove
#undef memcmp
#undef bcmp
#undef strlen
#undef strcmp
#undef strncmp
#undef strcpy
#undef strchr
#undef strrchr
#undef memchr
#undef fabs
#undef fabsf
#undef copysign
#undef copysignf
#undef trunc
#undef truncf
#undef floor
#undef floorf
#undef ldexp
#undef modf
#undef powf
#undef __udivti3

static int fails;
static void check(int ok, const char *what, uint64_t a, uint64_t b)
{
	if (!ok && fails++ < 20)
		printf("plainc: %s differs at %llx, %llx\n", what, (unsigned long long)a, (unsigned long long)b);
}

static uint64_t seed = 0x9E3779B97F4A7C15ull;
static uint64_t rnd(void)
{
	seed ^= seed << 13;
	seed ^= seed >> 7;
	seed ^= seed << 17;
	return seed;
}

static int sign(int x) { return (x > 0) - (x < 0); }
static int same(double a, double b) { return (a != a && b != b) || dbits(a) == dbits(b); }
static int samef(float a, float b) { return (a != a && b != b) || fbits(a) == fbits(b); }

/* the floats between A and B, 0 for two NaNs or equal ones (a zero of either sign) */
static uint32_t ulps(float a, float b)
{
	int32_t x = (int32_t)fbits(a), y = (int32_t)fbits(b);
	if ((a != a && b != b) || a == b)
		return 0;
	if (a != a || b != b || (x ^ y) < 0)
		return UINT32_MAX;
	return x > y ? (uint32_t)(x - y) : (uint32_t)(y - x);
}

static void memory(void)
{
	unsigned char a[96], b[96], c[96];
	unsigned k, i;
	for (k = 0; k < 20000; k++) {
		size_t n = rnd() % 40, d = rnd() % 50, s = rnd() % 50;
		int ch = (int)(rnd() % 3);
		for (i = 0; i < sizeof a; i++)
			a[i] = b[i] = c[i] = (unsigned char)(rnd() % 3);
		check(pc_memmove(a + d, a + s, n) == a + d, "memmove's answer", d, s);
		memmove(b + d, b + s, n);
		check(!memcmp(a, b, sizeof a), "memmove", d << 32 | s, n);
		check(sign(pc_memcmp(a + d, c + s, n)) == sign(memcmp(a + d, c + s, n)), "memcmp", d << 32 | s, n);
		check(!pc_bcmp(a + d, c + s, n) == !memcmp(a + d, c + s, n), "bcmp", d << 32 | s, n);
		check(pc_memchr(a + d, ch, n) == memchr(a + d, ch, n), "memchr", d, n);
	}
}

static void strings(void)
{
	char a[24], b[24], c[24];
	unsigned k, i;
	for (k = 0; k < 20000; k++) {
		size_t n = rnd() % sizeof a;
		int ch = (int)(rnd() % 4);
		for (i = 0; i < sizeof a; i++) {
			a[i] = (char)(rnd() % 8 ? 0x7F + rnd() % 3 : 0);
			b[i] = rnd() % 4 ? a[i] : (char)(0x7F + rnd() % 3);
		}
		a[sizeof a - 1] = b[sizeof b - 1] = 0;
		ch = ch ? 0x7E + ch : 0;
		check(pc_strlen(a) == strlen(a), "strlen", k, 0);
		check(sign(pc_strcmp(a, b)) == sign(strcmp(a, b)), "strcmp", k, 0);
		check(sign(pc_strncmp(a, b, n)) == sign(strncmp(a, b, n)), "strncmp", k, n);
		check(pc_strchr(a, ch) == strchr(a, ch), "strchr", k, (uint64_t)ch);
		check(pc_strrchr(a, ch) == strrchr(a, ch), "strrchr", k, (uint64_t)ch);
		check(pc_strcpy(c, a) == c && !strcmp(c, a), "strcpy", k, 0);
	}
}

static void one(double x, double y, int n)
{
	double i, j;
	float f = (float)x, g = (float)y;
	check(same(pc_fabs(x), fabs(x)), "fabs", dbits(x), 0);
	check(same(pc_copysign(x, y), copysign(x, y)), "copysign", dbits(x), dbits(y));
	check(same(pc_trunc(x), trunc(x)), "trunc", dbits(x), 0);
	check(same(pc_floor(x), floor(x)), "floor", dbits(x), 0);
	check(same(pc_ldexp(x, n), ldexp(x, n)), "ldexp", dbits(x), (uint64_t)(int64_t)n);
	check(same(pc_modf(x, &i), modf(x, &j)) && same(i, j), "modf", dbits(x), 0);
	check(samef(pc_fabsf(f), fabsf(f)), "fabsf", fbits(f), 0);
	check(samef(pc_copysignf(f, g), copysignf(f, g)), "copysignf", fbits(f), fbits(g));
	check(samef(pc_truncf(f), truncf(f)), "truncf", fbits(f), 0);
	check(samef(pc_floorf(f), floorf(f)), "floorf", fbits(f), 0);
	check(ulps(pc_powf(f, g), powf(f, g)) <= 1, "powf", fbits(f), fbits(g));
}

static void numbers(void)
{
	static const uint64_t edge[] = {
		0, 1, 0x000FFFFFFFFFFFFFull, 0x0010000000000000ull, 0x3FE0000000000000ull, 0x3FEFFFFFFFFFFFFFull,
		0x3FF0000000000000ull, 0x3FF8000000000000ull, 0x4000000000000000ull, 0x4008000000000000ull,
		0x4330000000000000ull, 0x432FFFFFFFFFFFFFull, 0x41E0000000000000ull, 0x7FEFFFFFFFFFFFFFull,
		0x7FF0000000000000ull, 0x7FF8000000000000ull };
	enum { N = sizeof edge / sizeof edge[0] };
	unsigned i, j, k;
	for (i = 0; i < 2 * N; i++)
		for (j = 0; j < 2 * N; j++)
			one(bitsd(edge[i / 2] | (uint64_t)(i & 1) << 63), bitsd(edge[j / 2] | (uint64_t)(j & 1) << 63), (int)j - N);
	for (k = 0; k < 200000; k++) {
		/* half the numbers from all there are, half near 1, where trunc, floor and powf have most to do */
		double x = bitsd(rnd()), y = bitsd(rnd());
		if (k & 1) {
			x = (double)(int64_t)rnd() / 0x1p56;
			y = (double)(int64_t)rnd() / 0x1p59;
		}
		one(x, k & 2 ? floor(y) : y, (int)(rnd() % 200) - 100);
	}
}

/* the 128-bit division against the compiler's own */
static void wide(void)
{
#ifdef __SIZEOF_INT128__
	unsigned k;
	for (k = 0; k < 200000; k++) {
		unsigned i = rnd() % 128, j = rnd() % 128;
		plainc_u128 a = ((plainc_u128)rnd() << 64 | rnd()) >> i, b = ((plainc_u128)rnd() << 64 | rnd()) >> j;
		if (k % 16 == 0)
			b = a;
		if (b)
			check(pc_udivti3(a, b) == a / b, "the 128-bit division", (uint64_t)(a >> 64), (uint64_t)(b >> 64));
	}
#endif
}

int main(void)
{
	memory();
	strings();
	numbers();
	wide();
	printf("dos_plainc: %s\n", fails ? "FAIL" : "PASS");
	return fails != 0;
}
