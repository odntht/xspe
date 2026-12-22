/* SPDX-License-Identifier: GPL-3.0-or-later */
/* A parameter of a body in place that reads its argument's local or constant (param.cmake). Each case below
 * would answer wrong if a parameter that must have its own register read its argument's: one assigned, one
 * whose address is taken, one whose argument the body writes (a body of itself names the same objects), one
 * whose local a later argument writes, and one whose local is dead past the call in a body that calls. What
 * -O2 prints is what -O0 prints. In guard(), the constants that only the cold call reads are not loaded
 * before the test. */
#include <stdint.h>
#include <stdio.h>

__attribute__((noinline)) int
clobber(int a, int b, int c, int d)
{
	volatile int x = a + b + c + d;

	return x;
}

static int
assigned(int p)
{
	p += 5;
	return p * 2;
}

static int
taken(int p)
{
	int *q = &p;

	*q += 7;
	return p;
}

static inline int
self(int p, int depth)
{
	int t = p * 3 + depth;

	if (depth) {
		int u = self(t, depth - 1);

		t = u + 1;
		return t * 100 + p;
	}
	t++;
	return t * 100 + p;
}

static int
two(int p, int q)
{
	return p * 1000 + q;
}

static int
calls(int p)
{
	int r = clobber(1, 2, 3, 4);

	return r + p;
}

__attribute__((noinline)) int
cold(int w)
{
	printf("cold %d\n", w);
	return 0;
}

static inline int
check_index(int i, int n, int where)
{
	if (i < n)
		return i;
	return cold(where);
}

__attribute__((noinline)) int
guard(int i)
{
	return check_index(i, 100000, 424242) + 1;
}

__attribute__((noinline)) int
run(int k)
{
	int a = k * 2 + 1, b, c, d, e, f, g;

	b = assigned(a);
	printf("assigned %d %d\n", b, a);
	c = taken(a);
	printf("taken %d %d\n", c, a);
	d = self(a, 1);
	printf("self %d %d\n", d, a);
	e = a + 9;
	f = two(e, e++);
	printf("two %d %d\n", f, e);
	g = a + 11;
	printf("calls %d\n", calls(g));
	printf("constant %d\n", check_index(k, 5, 77));
	return b + c + d + f;
}

int
main(void)
{
	int k, s = 0;

	for (k = 0; k < 20; k++)
		s += run(k) + guard(k);
	printf("sum %d\n", s);
	return 0;
}
