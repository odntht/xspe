/* threads.c - the core's threads on LV2: each its own argument, stack and thread-local storage, a mutex that keeps
 * every increment, a condition that hands items over in order and one that ends by its time.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"

#define N 4u
#define ADDS 2000u
#define ITEMS 500u

static uint32_t mutex, cond, sum, slot, full, wrong;
static volatile __thread uint32_t own = 77;
static volatile __thread uint32_t own_zero;
static uint32_t seen[N];

static void adder(void *arg)
{
	uint32_t id = *(const uint32_t *)arg, i;
	uint64_t r13;

	__asm__ __volatile__("mr %0, 13" : "=r"(r13));
	/* the firmware's own 30h bytes of the thread, in front of the storage: a module's errno is there */
	*(volatile uint32_t *)(uintptr_t)(r13 - 0x7030u + 0x2Cu) = id;
	seen[id] = own == 77 && own_zero == 0;
	own = id;
	for (i = 0; i < ADDS; i++) {
		uint32_t v;
		lv2_mutex_lock(mutex);
		v = sum;
		if (i % 64 == 0)
			lv2_ticks();
		sum = v + 1;
		lv2_mutex_unlock(mutex);
	}
	seen[id] &= own == id && *(volatile uint32_t *)(uintptr_t)(r13 - 0x7030u + 0x2Cu) == id;
}

static void consumer(void *arg)
{
	uint32_t i;
	(void)arg;
	for (i = 1; i <= ITEMS; i++) {
		lv2_mutex_lock(mutex);
		while (!full)
			lv2_cond_wait(cond, 0);
		wrong += slot != i;
		full = 0;
		lv2_cond_signal(cond);
		lv2_mutex_unlock(mutex);
	}
}

void CTIL_N(main)(void)
{
	static uint32_t arg[N];
	uint64_t id[N], a, b;
	uint32_t i;
	int64_t r;
	r = lv2_mutex_make(&mutex, "tests");
	CHECK(r == 0, r);
	r = lv2_cond_make(&cond, mutex, "tests");
	CHECK(r == 0, r);
	for (i = 0; i < N; i++) {
		arg[i] = i;
		r = lv2_thread_start(&id[i], adder, &arg[i], 1000, 0x10000, "adder");
		CHECK(r == 0, r);
	}
	for (i = 0; i < N; i++) {
		r = lv2_thread_join(id[i]);
		CHECK(r == 0, r);
		CHECK(seen[i] == 1, i);
	}
	CHECK(sum == N * ADDS, sum);
	CHECK(own == 77, own);
	r = lv2_thread_start(&id[0], consumer, NULL, 900, 0x10000, "consumer");
	CHECK(r == 0, r);
	for (i = 1; i <= ITEMS; i++) {
		lv2_mutex_lock(mutex);
		while (full)
			lv2_cond_wait(cond, 0);
		slot = i;
		full = 1;
		lv2_cond_signal(cond);
		lv2_mutex_unlock(mutex);
	}
	r = lv2_thread_join(id[0]);
	CHECK(r == 0, r);
	CHECK(wrong == 0, wrong);
	lv2_mutex_lock(mutex);
	a = lv2_usec();
	r = lv2_cond_wait(cond, 5000);
	b = lv2_usec();
	CHECK((uint32_t)r == LV2_ETIMEDOUT, r);
	CHECK(b - a >= 5000 && b - a < 50000, b - a);
	r = lv2_mutex_unlock(mutex); /* (held again after the wait) */
	CHECK(r == 0, r);
	r = lv2_cond_free(cond);
	CHECK(r == 0, r);
	r = lv2_mutex_free(mutex);
	CHECK(r == 0, r);
	check_end("threads");
}
