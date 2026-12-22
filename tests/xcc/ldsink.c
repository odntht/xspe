/* SPDX-License-Identifier: GPL-3.0-or-later */
/* opt-pass-ld-sink moves words from below a load's address chain to above it. A moved word whose register the
   chain also writes loses its value: here a bound of 64 became what the chain left there, and an index in
   bounds was counted out. ldsink.cmake compares -O1 and -O2 with the host's compiler. */
#include <stdio.h>
static unsigned long bad, m[128], H;
static void miss(void) { bad++; }
static void hit(int k) { H = H * 31 + k; }
static inline long idx(long i, unsigned long n) { if (!(i >= 0 && (unsigned long)i < n)) { miss(); return 0; } return i; }

static unsigned long f1(signed char a0, unsigned char a1, unsigned long a2)
{
	signed char l0 = 1;
	long l1 = 0;
	unsigned l3 = 0;
	{ int q; if (((short)l0 >= (short)0x7fffffffu ? l1 : a1) <= 256) q = 0; else q = 2; if (q == 0) a0 = (unsigned)m[idx(m[idx(l3, 64)], 64)] + (unsigned)0x7fffffffu; else hit(97); }
	if (1) {
		if ((long)(unsigned)(l3 & l0) - (unsigned)m[idx(16, 64)] > 00) {
		}
	}
	return a0 + a2;
}

int main(void)
{
	f1(0, 0, 0);
	printf("%lx %lx\n", bad, H);
	return 0;
}
