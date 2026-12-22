/* SPDX-License-Identifier: GPL-3.0-or-later */
/* a moved li r20 is read after the consumer: the loop's j++ then added 3 (ldsink.cmake) */
#include <stdio.h>
static unsigned long m[128];
static unsigned bad;
static void miss(void) { bad++; }
static inline long idx(long i, unsigned long n) { if (!(i >= 0 && (unsigned long)i < n)) { miss(); return 0; } return i; }
static void f(unsigned a)
{
	for (unsigned char i = 0; i < 33; i += 2)
		for (int j = 0; j != 64; j++)
			m[idx(j, 65)] ^= a << 1;
}
int main(void) { f(0); printf("%lu %u\n", m[5], bad); return 0; }
