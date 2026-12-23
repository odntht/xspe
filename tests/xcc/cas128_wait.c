/* SPDX-License-Identifier: GPL-3.0-or-later */
/* cas128_wait.c: end-to-end test of __builtin_cbc_cas128 (single-thread match/mismatch
 * and 4-thread contended 128-bit atomic counter), __builtin_cbc_wait, __rdtsc,
 * _mm_lfence, _mm_pause and the other names of that hint under xcc -o (cbcaot --exec). */
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <x86intrin.h>

#define NTHREADS 4
#define NITERS 500

static uint64_t g_pair[2] __attribute__((aligned(16)));
static volatile uint64_t g_line[8] __attribute__((aligned(64)));

static void *
cas128_worker(void *arg)
{
	uint64_t id = (uint64_t)(uintptr_t)arg;
	int i;

	for (i = 0; i < NITERS; i++) {
		uint64_t exp[2];

		exp[0] = __atomic_load_n(&g_pair[0], __ATOMIC_RELAXED);
		exp[1] = __atomic_load_n(&g_pair[1], __ATOMIC_RELAXED);
		while (!__builtin_cbc_cas128(g_pair, exp, exp[0] + 1, exp[1] + id)) {
			/* exp[] was updated with current value by cas128 */
		}
	}
	return NULL;
}

int
main(void)
{
	uint64_t target[2] __attribute__((aligned(16))) = { 0x1122334455667788ULL, 0x99AABBCCDDEEFF00ULL };
	uint64_t exp[2];
	pthread_t th[NTHREADS];
	uint64_t t0, t1;
	int i;

	/* 1. Single-thread cas128 match */
	exp[0] = 0x1122334455667788ULL;
	exp[1] = 0x99AABBCCDDEEFF00ULL;
	if (__builtin_cbc_cas128(target, exp, 0xCAFEBABE00000001ULL, 0xDEADBEEF00000002ULL) != 1) {
		fprintf(stderr, "cas128 match failed\n");
		return 1;
	}
	if (target[0] != 0xCAFEBABE00000001ULL || target[1] != 0xDEADBEEF00000002ULL) {
		fprintf(stderr, "cas128 target wrong after match\n");
		return 2;
	}

	/* 2. Single-thread cas128 mismatch updates exp[] and leaves target intact */
	exp[0] = 1;
	exp[1] = 2;
	if (__builtin_cbc_cas128(target, exp, 3, 4) != 0) {
		fprintf(stderr, "cas128 mismatch returned 1\n");
		return 3;
	}
	if (exp[0] != 0xCAFEBABE00000001ULL || exp[1] != 0xDEADBEEF00000002ULL) {
		fprintf(stderr, "cas128 mismatch did not update exp\n");
		return 4;
	}
	if (target[0] != 0xCAFEBABE00000001ULL || target[1] != 0xDEADBEEF00000002ULL) {
		fprintf(stderr, "cas128 mismatch clobbered target\n");
		return 5;
	}

	/* 3. Unaligned address rejected with negative error */
	if (__builtin_cbc_cas128((char *)target + 8, exp, 0, 0) >= 0) {
		fprintf(stderr, "cas128 accepted unaligned pointer\n");
		return 6;
	}

	/* 4. Multi-threaded contended 128-bit atomic increment (lock cmpxchg16b / A64 128-bit CAS) */
	g_pair[0] = 0;
	g_pair[1] = 0;
	for (i = 0; i < NTHREADS; i++) {
		if (pthread_create(&th[i], NULL, cas128_worker, (void *)(uintptr_t)(i + 1)) != 0)
			return 7;
	}
	for (i = 0; i < NTHREADS; i++) {
		if (pthread_join(th[i], NULL) != 0)
			return 8;
	}
	if (g_pair[0] != (uint64_t)NTHREADS * NITERS || g_pair[1] != (uint64_t)(1 + 2 + 3 + 4) * NITERS) {
		fprintf(stderr, "MT cas128 lost update: got (%llu, %llu)\n",
		    (unsigned long long)g_pair[0], (unsigned long long)g_pair[1]);
		return 9;
	}

	/* 5. Timed cache-line wait, pause, lfence, and monotonic rdtsc */
	_mm_lfence();
	t0 = __rdtsc();
	for (i = 0; i < 8; i++) {
		__builtin_cbc_wait(g_line, 256);
		_mm_pause();
		__builtin_ia32_pause();
		__asm__ __volatile__("yield");	/* a hint of a loop that waits, by any target's name */
		__asm__ __volatile__("pause");
	}
	_mm_lfence();
	t1 = __rdtsc();
	if (t1 < t0) {
		fprintf(stderr, "rdtsc went backwards: %llu -> %llu\n",
		    (unsigned long long)t0, (unsigned long long)t1);
		return 10;
	}

	puts("cas128_wait ok");
	return 0;
}
