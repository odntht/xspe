/* SPDX-License-Identifier: GPL-3.0-or-later
 * loads and stores of 8 to 64 bits at constant offsets each way and at an index, an acquire and a release of each
 * width and three atomic changes: what cbcaot_a64 has to write as AArch64's own (tests/xcc/a64native.cmake) */
#include <xcc/sys.h>

struct rec {
	signed char b;
	unsigned char ub;
	short h;
	unsigned short uh;
	int w;
	unsigned int uw;
	long long d;
	long long far[600];
};

#if defined(ORDER)
static long long work(struct rec *p, long long *a, int n)
{
	long long s = __atomic_load_n(&p[n - 1].ub, __ATOMIC_ACQUIRE);

	s += __atomic_load_n(&p[n - 1].uh, __ATOMIC_ACQUIRE);
	s += __atomic_load_n(&p[n - 1].uw, __ATOMIC_ACQUIRE);
	s += __atomic_load_n(&a[n - 1], __ATOMIC_ACQUIRE);
	__atomic_store_n(&p[0].ub, (unsigned char)s, __ATOMIC_RELEASE);
	__atomic_store_n(&p[0].uh, (unsigned short)s, __ATOMIC_RELEASE);
	__atomic_store_n(&p[0].uw, (unsigned int)s, __ATOMIC_RELEASE);
	__atomic_store_n(&a[0], s, __ATOMIC_RELEASE);
	s += __atomic_fetch_add(&a[1], s, __ATOMIC_SEQ_CST) + __atomic_exchange_n(&p[1].w, n, __ATOMIC_SEQ_CST);
	return s + __atomic_compare_exchange_n(&a[2], &a[3], s, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
}
#else
static long long work(struct rec *p, long long *a, int n)
{
	long long s = 0;
	int i;

	for (i = 0; i < n; i++) {
		p[i].b = (signed char)i;
		p[i].ub = (unsigned char)(i * 3);
		p[i].h = (short)(i * 5);
		p[i].uh = (unsigned short)(i * 7);
		p[i].w = i * 11;
		p[i].uw = (unsigned int)i * 13u;
		p[i].d = i * 17LL;
		p[i].far[599] = i;
		s += p[i].b + p[i].ub + p[i].h + p[i].uh + p[i].w + p[i].uw + p[i].d + p[i].far[599];
		a[i] = s;
		if (i > 0)
			a[i - 1] += a[i];
	}
	return s + a[0];
}
#endif

static struct rec r[4];
static long long a[4];

void __xcc_start(void)
{
	__xcc_sys(XCC_SYS_EXIT, work(r, a, 4) & 127, 0, 0, 0, 0, 0);
}
