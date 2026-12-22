/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Quotients and remainders of 8 to 64 bits, with a sign and without, of the values at each width's ends and some between: a line
 * for each width with a sum over all pairs. The smallest number by -1 is left out, C gives it no value (divwidths.cmake). */
#include <stdint.h>
#include <stdio.h>

static const uint64_t v[] = {0, 1, 2, 3, 7, 10, 100, 127, 128, 129, 200, 255, 256, 1000, 32767, 32768, 32769, 65535, 65536, 1000003,
	0x7FFFFFFF, 0x80000000, 0x80000001, 0xFFFFFFFE, 0xFFFFFFFF, 0x100000000, 0x123456789ABCDEF0, 0x7FFFFFFFFFFFFFFF,
	0x8000000000000000, 0x8000000000000001, 0xFFFFFFFFFFFFFF80, 0xFFFFFFFFFFFFFFFE, 0xFFFFFFFFFFFFFFFF};
#define N ((int)(sizeof v / sizeof *v))
#define MIX(x) (h = (h ^ (uint64_t)(x)) * 0x100000001B3u + (h >> 29))
#define WIDTH(name, U, I, least)                                                                                        \
	static __attribute__((noinline)) void name(void)                                                                \
	{                                                                                                              \
		uint64_t h = 1;                                                                                        \
		for (int i = 0; i < N; i++)                                                                            \
			for (int k = 0; k < N; k++) {                                                                  \
				volatile U a = (U)v[i], b = (U)v[k];                                                   \
				volatile I c = (I)v[i], d = (I)v[k];                                                   \
				if (b == 0)                                                                            \
					continue;                                                                      \
				U q = a / b, r = a % b;                                                                \
				MIX(q);                                                                                \
				MIX(r);                                                                                \
				if (d == -1 && c == (I)(least))                                                        \
					continue;                                                                      \
				I s = c / d, t = c % d;                                                                \
				MIX(s);                                                                                \
				MIX(t);                                                                                \
			}                                                                                              \
		printf(#name " %016llx\n", (unsigned long long)h);                                                     \
	}
WIDTH(d8, uint8_t, int8_t, INT8_MIN)
WIDTH(d16, uint16_t, int16_t, INT16_MIN)
WIDTH(d32, uint32_t, int32_t, INT32_MIN)
WIDTH(d64, uint64_t, int64_t, INT64_MIN)

int main(void)
{
	d8();
	d16();
	d32();
	d64();
	return 0;
}
