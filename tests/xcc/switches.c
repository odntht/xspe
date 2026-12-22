/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Switches that become a jump by a table and some that do not (switches.cmake, switches.py): dense ones of either sign, at both
 * widths and off 0, with holes, with ranges, at the ends of their type; one a loop goes on from, one inside another, one with a
 * case that a goto reaches too, chains of ifs; and a few cases far apart, which stay a tree. Each is asked for every value near
 * its cases and for the ends of its type. */
#include <limits.h>
#include <stdio.h>

#define NI __attribute__((noinline))
typedef unsigned long long u64;

static int calls;
NI static u64 note(u64 x) { calls++; return x * 7 + 3; }

NI u64 dense(unsigned x, u64 r)
{
	switch (x) {
	case 0: return r + 1; case 1: return r * 3; case 2: return r - 7; case 3: return r ^ 5; case 4: return note(r);
	case 5: return r << 2; case 6: return r >> 1; case 7: return -r; case 8: return ~r; case 9: return r * r;
	case 11: return r | 8; case 12: return r & 60; case 13: return r + 13; case 15: return note(r + 1) - 1;
	}
	return 0;
}

/* around 0, signed */
NI u64 around(int x, u64 r)
{
	switch (x) {
	case -6: r += 6; break; case -5: r *= 5; break; case -4: r -= 44; break; case -3: r ^= 33; break;
	case -1: r = note(r); break; case 0: r = 1000 - r; break; case 1: r += 17; /* on into the next */
	case 2: r *= 2; break; case 4: r -= 1; break; case 5: r = r * 5 + 5; break;
	default: r = -r; break;
	}
	return r + (u64)x;
}

/* the type's two ends: a window over the place where the signed values wrap */
NI u64 ends(int x)
{
	switch (x) {
	case INT_MIN: return 1; case INT_MIN + 1: return 2; case INT_MIN + 2: return 3; case INT_MIN + 3: return 4;
	case INT_MAX: return 5; case INT_MAX - 1: return 6; case INT_MAX - 2: return 7; case INT_MAX - 3: return 8;
	}
	return 9;
}

NI u64 wide(u64 x)
{
	switch (x) {
	case 0x700000000ull: return 11; case 0x700000001ull: return 12; case 0x700000002ull: return 13;
	case 0x700000003ull: return 14; case 0x700000005ull: return 15; case 0x700000006ull: return 16;
	case 0x700000007ull: return 17; case 0x700000009ull: return 18; case 0x70000000Aull: return note(19);
	}
	return 20;
}

NI u64 letters(signed char c)
{
	switch (c) {
	case 'a': case 'b': case 'c': case 'd': case 'e': case 'f': return (u64)(c - 'a' + 10); case 'g': return note(1); case 'h': case 'j': return 77; case 'i': return 78;
	case 'k': case 'l': case 'm': return 79; case 'n': return (u64)-1; case 'p': return (u64)-2; case 'q': return (u64)-3; case 'r': return note((u64)c);
	case 's': return 80; case 't': return 81;
	}
	return 0;
}

/* cases that go round a loop, one switch in another, and a way into a case from outside */
NI u64 steps(const unsigned char *p, int n, u64 r)
{
	int i;

	if (n > 40) { i = 3; goto three; }
	for (i = 0; i < n; i++) {
		switch (p[i]) {
		case 0: continue;
		case 1: r += (u64)i; break;
		case 2: r ^= (u64)i << 3; continue;
		three:
		case 3: r = note(r & 1023); break;
		case 4: if (r & 1) goto out; break;
		case 5:
			switch (p[(i + 1) % n]) {
			case 0: r += 100; break; case 1: r += 101; break; case 2: r -= 102; break; case 3: r += 103; break;
			case 4: r -= 104; break; case 5: r += 105; break; case 6: r *= 3; break; case 7: r += 107; break;
			}
			break;
		case 6: r = r * 5 + 1; break;
		case 7: r--; continue;
		case 8: r &= 0xFFFFF; break;
		case 9: r ^= 0x55; break;
		case 10: r += 3; continue;
		default: r += 1000; break;
		}
		r++;
	}
out:
	return r;
}

/* no switch, but the same tree of compares, and x read after it */
NI u64 chain(unsigned x, u64 r)
{
	if (x == 40) r += 3; else if (x == 41) r *= 7; else if (x == 42) r -= 9; else if (x == 43) r ^= 11;
	else if (x == 44) r = note(r); else if (x == 45) r += 21; else if (x == 46) r = ~r; else r = 5;
	return r + x;
}

/* far apart: a tree still, but for the part that is dense */
NI u64 apart(unsigned x)
{
	switch (x) {
	case 3: return 1; case 900: return 2; case 70001: return 3; case 1u << 30: return 4; case 0xFFFFFFFFu: return 5;
	case 0x80000000u: return 6;
	}
	return 7;
}
NI u64 mixed(unsigned x)
{
	switch (x) {
	case 100: return 1; case 101: return 2; case 102: return 3; case 103: return 4; case 104: return 5; case 105: return 6;
	case 106: return 7; case 107: return 8; case 108: return 9; case 109: return 20; case 110: return 21; case 111: return 22;
	case 112: return 23; case 113: return 24; case 114: return 25; case 115: return 26; case 50000: return 10; case 60000: return 11;
	case 70001: return 12; case 80001: return 13;
	}
	return 14;
}

/* floats made right before the switch: some arms read one of them, some another, and the default none */
NI double floats(unsigned x, double a, float b)
{
	double sum = a + 0.5, twice = a * 2;
	float half = b / 2;

	switch (x) {
	case 0: return sum; case 1: return twice; case 2: return half; case 3: return sum * twice; case 4: return 1.25;
	case 5: return twice - half; case 6: return sum + twice + half; case 7: return -half; case 8: return -sum;
	}
	return 7.5;
}

/* the same over a tree: the cases lie too far apart for a table */
NI double floats_apart(unsigned x, double a, float b)
{
	double sum = a + 0.5, twice = a * 2;
	float half = b / 2;

	switch (x) {
	case 3: return sum; case 900: return twice; case 50000: return half; case 60000: return sum * twice;
	case 70001: return twice - half; case 80001: return -half;
	}
	return 7.5;
}

/* arms that go on behind the switch, where every float is read again; two leave the function */
NI double floats_go_on(unsigned x, double a, float b)
{
	double sum = a + 0.5, twice = a * 2, r = 0;
	float half = b / 2;

	switch (x) {
	case 0: r = sum; break; case 1: r = twice; break; case 2: r = half; break; case 3: return sum - twice;
	case 4: r = 1.25; break; case 5: half = 9; break; case 6: sum = half; break; case 7: return (double)note(x);
	case 8: twice = sum; break; case 9: r = sum + half; break;
	}
	return r * 8 + sum * 4 + twice * 2 + half;
}

int main(void)
{
	static const long far[] = {0, 3, 100, 900, 50000, 60000, 70001, 80001, INT_MAX, 1l << 30, INT_MIN, -1, LONG_MAX, LONG_MIN};
	unsigned char b[48];
	u64 h = 5381;
	long k, x;
	int i, n;

	for (k = 0; k < (long)(sizeof far / sizeof *far); k++)
		for (x = far[k] == LONG_MIN ? 0 : -9; x < (far[k] == LONG_MAX ? 1 : 70); x++) {
			long v = far[k] + x;

			h = h * 33 + dense((unsigned)v, (u64)v ^ 9);
			h = h * 33 + around((int)v, (u64)x);
			h = h * 33 + ends((int)v);
			h = h * 33 + wide((u64)v) + wide(0x700000000ull + (u64)v);
			h = h * 33 + letters((signed char)((u64)v + 'd'));
			h = h * 33 + chain((unsigned)v, (u64)x);
			h = h * 33 + apart((unsigned)v);
			h = h * 33 + mixed((unsigned)v);
			h = h * 33 + (u64)(long)(floats((unsigned)v, (double)x, 3.0f) * 4);
			h = h * 33 + (u64)(long)(floats_apart((unsigned)v, (double)x, 5.0f) * 4);
			h = h * 33 + (u64)(long)(floats_go_on((unsigned)v, (double)x, 7.0f) * 4);
		}
	for (n = 1; n < 48; n++) {
		for (i = 0; i < n; i++) b[i] = (unsigned char)((unsigned)(i * n + i / 3) % 12);
		h = h * 33 + steps(b, n, (u64)n * 5);
	}
	printf("switches %llx %d\n", h & 0xFFFFFFFFFFFull, calls);
	return 0;
}
