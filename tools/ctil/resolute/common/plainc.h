/* plainc.h - the C library functions a freestanding resolute needs, those that are plain C (C99 7.21 and
 * 7.12): the same on every host. Included once, by the host's own file, which has what a host does better or
 * in its own way (../dos/dosrt.c: MS-DOS's).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * From the includer: memcpy, which copies upward (memmove calls it for a move down over an overlap), memset,
 * sqrt, scalbn, log2 and exp2; one that has no scalbn, log2 and exp2 says so (PLAINC_NO_LOG), and there is no ldexp
 * and no powf. The includer is compiled with -fno-builtin, or the compiler makes calls of these functions out of
 * their own loops.
 */
#ifndef CTIL_PLAINC_H
#define CTIL_PLAINC_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

void *memmove(void *d, const void *s, size_t n)
{
	unsigned char *a = d;
	const unsigned char *b = s;
	if (a == b || n == 0)
		return d;
	if (a < b || a >= b + n)
		return memcpy(d, s, n);
	while (n--)
		a[n] = b[n];
	return d;
}

int memcmp(const void *x, const void *y, size_t n)
{
	const unsigned char *a = x, *b = y;
	for (; n; n--, a++, b++)
		if (*a != *b)
			return *a - *b;
	return 0;
}

size_t strlen(const char *s)
{
	const char *p = s;
	while (*p)
		p++;
	return (size_t)(p - s);
}

int strcmp(const char *a, const char *b)
{
	while (*a && *a == *b)
		a++, b++;
	return (unsigned char)*a - (unsigned char)*b;
}

int strncmp(const char *a, const char *b, size_t n)
{
	for (; n; n--, a++, b++) {
		if (*a != *b)
			return (unsigned char)*a - (unsigned char)*b;
		if (!*a)
			return 0;
	}
	return 0;
}

char *strcpy(char *restrict d, const char *restrict s)
{
	char *r = d;
	while ((*d++ = *s++) != 0)
		;
	return r;
}

char *strchr(const char *s, int c)
{
	for (;; s++) {
		if (*s == (char)c)
			return (char *)s;
		if (!*s)
			return NULL;
	}
}

char *strrchr(const char *s, int c)
{
	const char *r = NULL;
	for (;; s++) {
		if (*s == (char)c)
			r = s;
		if (!*s)
			return (char *)r;
	}
}

void *memchr(const void *s, int c, size_t n)
{
	const unsigned char *p = s;
	for (; n; n--, p++)
		if (*p == (unsigned char)c)
			return (void *)p;
	return NULL;
}

/* ---- math.h, by bit operations ---- */

static uint64_t dbits(double x)
{
	uint64_t b;
	memcpy(&b, &x, 8);
	return b;
}
static double bitsd(uint64_t b)
{
	double x;
	memcpy(&x, &b, 8);
	return x;
}
static uint32_t fbits(float x)
{
	uint32_t b;
	memcpy(&b, &x, 4);
	return b;
}
static float bitsf(uint32_t b)
{
	float x;
	memcpy(&x, &b, 4);
	return x;
}

/* 7.12.7.2: |x|, the sign bit cleared */
double fabs(double x) { return bitsd(dbits(x) & ~(1ull << 63)); }
float fabsf(float x) { return bitsf(fbits(x) & 0x7FFFFFFFu); }

/* 7.12.11.1: x's magnitude, y's sign */
double copysign(double x, double y) { return bitsd((dbits(x) & ~(1ull << 63)) | (dbits(y) & 1ull << 63)); }
float copysignf(float x, float y) { return bitsf((fbits(x) & 0x7FFFFFFFu) | (fbits(y) & 0x80000000u)); }

/* 7.12.9.8: x rounded toward zero: the fraction bits below the binary point cleared */
double trunc(double x)
{
	uint64_t b = dbits(x);
	int e = (int)(b >> 52 & 0x7FF) - 1023;
	if (e >= 52)
		return x; /* (integral, or an infinity or a NaN) */
	if (e < 0)
		return bitsd(b & 1ull << 63);
	return bitsd(b & ~((1ull << (52 - e)) - 1));
}
float truncf(float x)
{
	uint32_t b = fbits(x);
	int e = (int)(b >> 23 & 0xFF) - 127;
	if (e >= 23)
		return x;
	if (e < 0)
		return bitsf(b & 0x80000000u);
	return bitsf(b & ~((1u << (23 - e)) - 1));
}

#ifndef PLAINC_NO_LOG
double ldexp(double x, int n) { return scalbn(x, n); }
#endif

/* 7.12.6.12: the integral part to *ip (truncated, with x's sign), the fraction returned, x's sign on it too: a zero
 * of that sign for an integral or infinite x (F.9.3.12) */
double modf(double x, double *ip)
{
	double t = trunc(x);
	*ip = t;
	return copysign(t == x ? 0.0 : x - t, x);
}

/* 7.12.9.2: the largest integral value not above x: truncated, less one for a negative x that had
 * a fraction */
float floorf(float x)
{
	float t = truncf(x);
	return t > x ? t - 1.0f : t;
}
double floor(double x)
{
	double t = trunc(x);
	return t > x ? t - 1.0 : t;
}

#ifndef PLAINC_NO_LOG
/* 7.12.7.4: x^y as 2^(y log2 |x|), the special cases of F.9.4.4 first: y 0 or x 1 -> 1, and -1 to an infinity;
 * a finite x below 0 -> NaN unless y is an integer; x 0 -> 0 or an infinity by y's sign. The sign is x's for an
 * odd integer y, else plus */
float powf(float x, float y)
{
	double r;
	int odd = fabsf(y) < 16777216.0f && truncf(y) == y && ((int32_t)y & 1);
	if (y == 0.0f || x == 1.0f || (x == -1.0f && fabsf(y) == bitsf(0x7F800000u)))
		return 1.0f;
	if (x != x || y != y || (x < 0.0f && fabsf(x) != bitsf(0x7F800000u) && truncf(y) != y))
		return bitsf(0x7FC00000u);
	if (x == 0.0f)
		r = y < 0.0f ? bitsd(0x7FF0000000000000ull) : 0.0;
	else
		r = exp2((double)y * log2(fabs((double)x)));
	return (float)(odd ? copysign(r, (double)x) : r);
}
#endif

/* bcmp: memcmp's equality, which compiler-generated comparisons may call; DJGPP's libc provides it */
#ifndef __DJGPP__
int bcmp(const void *x, const void *y, size_t n) { return memcmp(x, y, n); }
#endif

/* the compiler's unsigned 128-bit division and remainder, for a host that links no compiler-rt (CTIL_UDIVTI3): a bit of the
 * quotient a step, from the first that can be 1 */
#ifdef CTIL_UDIVTI3
__extension__ typedef unsigned __int128 plainc_u128;
plainc_u128 __udivti3(plainc_u128 a, plainc_u128 b);
plainc_u128 __udivti3(plainc_u128 a, plainc_u128 b)
{
	uint64_t ah = (uint64_t)(a >> 64), bh = (uint64_t)(b >> 64);
	plainc_u128 q = 0;
	int k;
	if (!ah && !bh)
		return (uint64_t)a / (uint64_t)b;
	if (a < b)
		return 0;
	k = (bh ? __builtin_clzll(bh) : 64 + __builtin_clzll((uint64_t)b)) - (ah ? __builtin_clzll(ah) : 64);
	for (b <<= k; k >= 0; k--, b >>= 1) {
		q <<= 1;
		if (a >= b) {
			a -= b;
			q |= 1;
		}
	}
	return q;
}
plainc_u128 __umodti3(plainc_u128 a, plainc_u128 b);
plainc_u128 __umodti3(plainc_u128 a, plainc_u128 b) { return a - __udivti3(a, b) * b; }
#endif

#endif
