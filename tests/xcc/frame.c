/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Locals in the frame (frame.cmake): dead() holds two bytes in one frame word, A read back after the branch
 * and B only right after the call of bank, where the store is forwarded. No store to a frame byte that no load
 * reads stays, and every answer is -O0's. */
#include <stdint.h>
#include <stdio.h>

struct s {
	uint64_t gpr[8];
};

/* lowered in place, but long enough to count as a call for the caller's registers */
static uint64_t *
bank(struct s *p)
{
	uint64_t *a, *b, *c, *d, *e;

	a = p->gpr;
	b = a;
	c = b;
	d = c;
	e = d;
	return e;
}

__attribute__((noinline)) uint64_t
dead(struct s *p, uint32_t x)
{
	uint8_t a = x >> 3;
	uint8_t b = x >> 11;
	uint64_t m = bank(p)[b & 7];

	if (m > 4)
		return m + a;
	return m;
}

int
main(void)
{
	struct s v;
	uint32_t x, i;

	for (i = 0; i < 8; i++)
		v.gpr[i] = i * 3u;
	for (x = 0; x < 100000; x += 977)
		printf("%llu\n", (unsigned long long)dead(&v, x));
	return 0;
}
