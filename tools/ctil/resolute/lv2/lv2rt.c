/* lv2rt.c - the C library functions of the lv2 resolute that the Cell's PPU does in its own way: memcpy and memset
 * by its vector unit, sqrt and fma, one instruction each. The rest is ../common/plainc.h's. No libc and no
 * compiler-rt is linked.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Compiled with -fno-builtin, else the compiler makes a call of memset out of memset's loop.
 */
#include <altivec.h>
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "lv2core.h"
#define PLAINC_NO_LOG /* no log2, exp2 or scalbn here: a kit that calls powf or ldexp does not link */
#define CTIL_UDIVTI3
#include "plainc.h"

/* upward, each 16 bytes read before they are written: memmove takes it for a move down over an overlap */
void *memcpy(void *restrict d, const void *restrict s, size_t n)
{
	uint8_t *a = d;
	const uint8_t *b = s;
	if (n >= 32) {
		__vector unsigned char shift;
		for (; (uintptr_t)a & 15; n--)
			*a++ = *b++;
		/* the 16 bytes at B lie in the aligned 16 of B and of B + 15, the same ones when B is aligned */
		shift = vec_lvsl(0, b);
		for (; n >= 16; n -= 16, a += 16, b += 16)
			vec_st(vec_perm(vec_ld(0, b), vec_ld(15, b), shift), 0, a);
	}
	while (n--)
		*a++ = *b++;
	return d;
}

void *memset(void *d, int c, size_t n)
{
	uint8_t *a = d;
	if (n >= 32) {
		__vector unsigned char v = vec_splats((unsigned char)c);
		for (; (uintptr_t)a & 15; n--)
			*a++ = (uint8_t)c;
		for (; n >= 16; n -= 16, a += 16)
			vec_st(v, 0, a);
	}
	while (n--)
		*a++ = (uint8_t)c;
	return d;
}

double sqrt(double x)
{
	double r;
	__asm__("fsqrt %0, %1" : "=f"(r) : "f"(x));
	return r;
}
float sqrtf(float x)
{
	float r;
	__asm__("fsqrts %0, %1" : "=f"(r) : "f"(x));
	return r;
}
double fma(double x, double y, double z)
{
	double r;
	__asm__("fmadd %0, %1, %2, %3" : "=f"(r) : "f"(x), "f"(y), "f"(z));
	return r;
}
float fmaf(float x, float y, float z)
{
	float r;
	__asm__("fmadds %0, %1, %2, %3" : "=f"(r) : "f"(x), "f"(y), "f"(z));
	return r;
}

void abort(void);
void abort(void) { lv2_fatal("abort", "a resolute"); }
