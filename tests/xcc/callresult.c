/* SPDX-License-Identifier: GPL-3.0-or-later */
/* How a call gives back its result (callresult.cmake): in a host register at every return, whoever called. Results used at
 * once, kept over calls, handed on, dropped; by name, by a pointer, from the library's sort; of every type; out of frames that
 * were dropped and made again; and functions without one between those that have one. */
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NI __attribute__((noinline))

NI static long three(long a, long b, long c) { return a * 100 + b * 10 + c; }
NI static long first(long a) { return a; }                        /* its result is where it came */
NI static long constant(void) { return 77; }
NI static long second(long a, long b) { (void)a; return b; }
NI static long either(long a, long b) { if (a > b) return a; if (a == b) return three(a, a, a); return b * 2; }
static long noted;
NI static void note(long a) { noted = noted * 3 + a; }
NI static void nothing(void) { }

/* used at once, kept over another call, handed on, dropped */
NI static long uses(long n) { long s = 0, i; for (i = 0; i < n; i++) s += three(i, s, n); return s; }
NI static long keeps(long a) { long x = three(a, 1, 2), y = either(a, 5), z = first(a + 9); return x * 3 + y * 2 + z; }
NI static long hands_on(long a) { return either(three(a, a, 1), first(a)); }
NI static long drops(long a) { three(a, a, a); first(1); note(a); return a + 1; }
NI static long tail(long a, long b) { return either(b, a); }
/* a call without a result comes between, and last */
NI static long between(long a) { long r = first(a * 3); note(r); nothing(); return r; }
NI static void last_is_void(long a) { noted += first(a); note(a); }
NI static void last_has_one(long a) { note(a); three(a, a, a); }

/* no register left for r0 */
NI static long
crowded(const long *t, long n)
{
	unsigned long a = 1, b = 2, c = 3, d = 4, e = 5, f = 6, g = 7, h = 8, m = 9, o = 10, p = 11;
	long i;

	for (i = 0; i < n; i++) {
		a += b ^ (unsigned long)i; b += c + a; c ^= d + b; d += e ^ c; e += f + d; f ^= g + e;
		g += h ^ f; h += m + g; m ^= o + h; o += p ^ m; p += a + o;
		if ((i & 3) == 3) a += (unsigned long)three((long)(b & 7), t[i & 3], (long)(c & 7));
	}
	return (long)(a ^ b ^ c ^ d ^ e ^ f ^ g ^ h ^ m ^ o ^ p ^ (unsigned long)first(n));
}

/* by a pointer: small functions that call nothing, one after the other and by turns, and larger ones */
typedef long (*fn2)(long, long);
NI static long add(long a, long b) { return a + b; }
NI static long less(long a, long b) { return a - b; }
NI static void store_sum(long *p, long a) { *p += a; }
static fn2 volatile table[4] = {add, less, either, tail};
NI static long
by_pointer(long n)
{
	long s = 5, i, k = 3;
	fn2 same = table[0];

	for (i = 0; i < n; i++) {
		s = same(s, i) * 3 & 0xFFFFF;
		k ^= table[i & 3](s & 1023, i);
		s ^= same(k, s) & 0xFFFFF;
	}
	return s + k;
}
NI static double half(double x) { return x * 0.5; }
NI static double pick(const double *p, long i) { return p[i]; }  /* a double, and no operation on one */
NI static double
floats(long n)
{
	static const double t[4] = {1.5, -2.25, 1e10, 3.0};
	double (*volatile get)(const double *, long) = pick, (*f)(const double *, long) = get, s = 0.25;
	long i;

	for (i = 0; i < n; i++)
		s = half(s) + f(t, i & 3) * 1.25 - (double)i;
	return s;
}
NI static float narrow(float x) { return x * 3.0f; }
NI static signed char schar(int x) { return (signed char)x; }
NI static unsigned short ushrt(int x) { return (unsigned short)(x * 3); }
NI static _Bool truth(long x) { return x; }
NI static const char *text(int k) { return k ? "one" : "zero"; }
struct big { long x[4]; };
NI static struct big make(long a) { struct big b = {{a, a + 1, a * 2, 9}}; return b; }

static int compare(const void *x, const void *y) { int a = *(const int *)x, b = *(const int *)y; return a < b ? -1 : a > b; }

/* deeper than the native stack, a result all the way back; and out of it by a jump */
NI static long deep(long n) { return n == 0 ? 1 : (deep(n - 1) * 3 + n) & 0xFFFFFF; }
NI static void deep_void(long n) { if (n) { deep_void(n - 1); noted = (noted * 5 + first(n)) & 0xFFFFFF; } }
static jmp_buf env;
NI static long throws(long n) { if (n == 0) longjmp(env, 42); return throws(n - 1) + 1; }
NI static long
catches(long n)
{
	volatile long tries = 0;
	int r = setjmp(env);

	if (r == 0)
		return throws(n) + 1000;
	if (tries++ < 2)
		return throws(tries) + 2000;
	return r * 10 + tries + first(3);
}

int
main(void)
{
	static const long t[4] = {11, 22, 33, 44};
	int v[9] = {5, 3, 9, 1, 7, 2, 8, 4, 6}, i;
	struct big b = make(7);
	long s = 0;

	printf("%ld %ld %ld %ld %ld\n", uses(9), keeps(4), keeps(5), hands_on(3), drops(6));
	printf("%ld %ld %ld %ld %ld\n", tail(3, 8), tail(8, 3), between(5), constant(), second(1, 2));
	last_is_void(3); last_has_one(4);
	printf("%ld %ld %ld\n", noted, crowded(t, 37), by_pointer(50));
	store_sum(&s, first(5)); store_sum(&s, constant());
	printf("%ld %.17g %.9g %d %d %d %s %s\n", s, floats(11), (double)narrow(1.1f), schar(200), ushrt(30000), truth(256), text(0), text(1));
	qsort(v, 9, sizeof *v, compare);
	for (i = 0; i < 9; i++) printf("%d ", v[i]);
	deep_void(40000);
	printf("%ld %ld %ld %ld %ld\n", b.x[0] + b.x[1] * b.x[2] + b.x[3], deep(50000), noted, catches(5), (long)strlen(text(1)) + first(2));
	return 0;
}
