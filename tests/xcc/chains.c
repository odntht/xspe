/* SPDX-License-Identifier: GPL-3.0-or-later */
/* What a block is followed by (chains.cmake, chains.py): the one its end goes on to, where no other has to stand right before
 * that one. Ways that part and meet, by calls, switches and loops, and ends that several of them share. */
#include <stdio.h>

#define NI __attribute__((noinline))

static int calls;
NI static long note(long x) { calls++; return x * 3 + 1; }

/* one arm goes to an end of its own, from behind a call */
NI long own_end(long x)
{
	long r = note(x);

	if (x & 1) {
		r += 3;
		if (x & 2) { r = note(r); goto low; }
		r ^= 5;
	} else if (x & 4) {
		r -= 9;
	}
	return r * 3;
low:
	r = r * 7 + x;
	if (r & 8) r = note(r);
	return r - 1;
}

/* arms that meet, one of them short, an end that all have */
NI long meet(long x, long y)
{
	long r = 0;

	if (x > y) r = note(x - y); else if (x == y) r = 77; else r = y - x;
	if (r & 1) r = note(r) ^ x;
	return r + y;
}

/* a switch whose cases call and share ends */
NI long cases(long x, long n)
{
	long r = n;

	switch (x) {
	case 0: r = note(n); break;
	case 1: r += 2; /* on into the next */
	case 2: r = note(r) - n; break;
	case 5: return r << 2;
	case 6: r = note(r); goto two;
	case 9: r = -r;
	two:	r += 11; break;
	default: r ^= x; break;
	}
	return r & 0xFFFF;
}

/* a long straight run, cut into blocks, with a way into its middle and a call at its end */
#define S4(k) s += t[(k) & 7] ^ s << 1; s ^= s >> 3; s += k; s = s * 5 + t[(k + 3) & 7];
#define S16(k) S4(k) S4(k + 1) S4(k + 2) S4(k + 3)
NI unsigned long_run(const unsigned *t, unsigned n)
{
	unsigned s = n;

	if (n & 1) goto middle;
	S16(1) S16(5) S16(9)
middle:
	S16(2) S16(6) S16(10)
	s += (unsigned)note(s & 1023);
	return s ^ n;
}

/* a loop with a way out, a way on and a call, and one that calls itself */
NI long loop(long n)
{
	long i, s = 0;

	for (i = 0; i < n; i++) {
		if (i % 5 == 4) continue;
		if (s > 4000) { s = note(s); break; }
		s += i & 1 ? note(i) : i;
	}
	return s;
}
NI long again(long n) { return n < 2 ? n : n & 1 ? again(n - 1) + note(n) : again(n / 2) - 1; }

/* arms that share one short return, from behind calls and from inside a loop */
NI long arms(long x, const unsigned *t)
{
	long i;

	switch (x & 7) {
	case 0: return note(x);
	case 1: x ^= 21; return x + note(x);
	case 2: return x * 9 - 4;
	case 3: for (i = 0; i < x; i++) if (t[i & 7] == 9) return i;
		return note(x) >> 1;
	case 5: if (x > 5) return note(x + 2) * 5;
		break;
	}
	return ~x;
}

int main(void)
{
	static const unsigned t[8] = {3, 1, 4, 1, 5, 9, 2, 6};
	unsigned long h = 5381;
	long x, y;

	for (x = -3; x < 12; x++) {
		h = h * 33 + (unsigned long)own_end(x);
		h = h * 33 + (unsigned long)again(x * 7);
		h = h * 33 + long_run(t, (unsigned)x);
		for (y = -2; y < 5; y++)
			h = h * 33 + (unsigned long)(meet(x, y) + cases(x, y) * 3);
		h = h * 33 + (unsigned long)loop(x * x * 2);
		h = h * 33 + (unsigned long)arms(x, t);
	}
	printf("chains %lx %d\n", h & 0xFFFFFFFFFFFul, calls);
	return 0;
}
