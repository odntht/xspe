/* SPDX-License-Identifier: GPL-3.0-or-later */
/* a loop's bound of 64, moved above the chain, is lost before the compare below it (ldsink.cmake) */
#include <stdio.h>
static unsigned long bad, m[128], H;
static void miss(void) { bad++; }
static inline long idx(long i, unsigned long n) { if (!(i >= 0 && (unsigned long)i < n)) { miss(); return 0; } return i; }
static unsigned long f0(unsigned char a0, unsigned short a1, unsigned a2)
{
}
static unsigned long f2(unsigned short a0, short a1, long a2)
{
	unsigned short l0 = ((unsigned long)64 + (unsigned long)((unsigned long)a1 << 4));
	signed char l1 = a2;
	short l2 = (((0xfffffffffffffffful > 63) || ((short)3 >= (short)a0)) ? (((long)127 > (long)128)) : 0x100000000ul);
	unsigned char l3 = ((long)l2);
	for (unsigned i7 = 2; i7 <= 33; i7 += 3) {
		m[idx(i7, 34 & 127)] ^= ((a0 > 15) ? ((unsigned long)a2 + (unsigned long)l0) : ((a0 > 1) ? l2 : l2));
			m[idx(((unsigned)m[idx(m[idx(i7, 64)], 64)] + (unsigned)l1), 16)] += l0;
			m[idx(i7, 64 & 127)] ^= m[idx(((a2 < 65535) ? 8 : 32), 64)];
		}
	return ((unsigned long)a0 * 3ul) ^ ((unsigned long)a1 * 5ul) ^ ((unsigned long)a2 * 7ul) ^ ((unsigned long)l0 * 9ul) ^ ((unsigned long)l1 * 11ul) ^ ((unsigned long)l2 * 13ul) ^ ((unsigned long)l3 * 15ul);
}
int main(void)
{
	static const unsigned long in[] = {0,1,2,5,7,8,31,32,63,64,100,127,128,255,256,511,512,65535,65536,0x7ffffffful,0x80000000ul,0xfffffffful,0x100000000ul,0x7ffffffffffffffful,0x8000000000000000ul,0xfffffffffffffffful,0xfffffffffffffffeul,0x123456789abcdeful};
	unsigned long r = 0;
	for (int i = 0; i < 28; i++) for (int j = 0; j < 28; j += 3) {
		r = r * 1000003ul + f2(in[i], in[j], in[(i * 7 + j) % 28]);
	}
	printf("%lx %lx %lx\n", r, bad, H);
	return 0;
}
