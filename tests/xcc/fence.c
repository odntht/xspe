/* SPDX-License-Identifier: GPL-3.0-or-later */
/* A full fence between a store and a load (fence.cmake). Two threads each store to a word of their own and then load
 * the other's: with a sequentially consistent fence between the two, they never both read the old value. x86-64 lets
 * them without it (-DNO_FENCE counts how often). With -DCHANGE the store is an atomic change and there is no fence: a
 * change and a load, both sequentially consistent, keep their order by themselves. */
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>

#define ROUNDS 40000

static struct {
	uint32_t word;
	uint32_t pad[31];
} mine[2], at[2];
static uint32_t seen[2];

/* both threads are at round N before either goes on */
static void
meet(int me, uint32_t n)
{
	int spins = 0;

	__atomic_store_n(&at[me].word, n, __ATOMIC_SEQ_CST);
	while (__atomic_load_n(&at[!me].word, __ATOMIC_ACQUIRE) < n)
		if (++spins > 2000)
			sched_yield();
}

static uint32_t
store_then_load(int me)
{
#ifdef CHANGE
	__atomic_fetch_add(&mine[me].word, 1, __ATOMIC_SEQ_CST);
	return __atomic_load_n(&mine[!me].word, __ATOMIC_SEQ_CST);
#else
	__atomic_store_n(&mine[me].word, 1, __ATOMIC_RELAXED);
#ifndef NO_FENCE
	__atomic_thread_fence(__ATOMIC_SEQ_CST);
#endif
	return __atomic_load_n(&mine[!me].word, __ATOMIC_RELAXED);
#endif
}

static void *
run(void *arg)
{
	int me = arg != NULL;
	uintptr_t both = 0;

	for (uint32_t i = 0; i < ROUNDS; i++) {
		__atomic_store_n(&mine[me].word, 0, __ATOMIC_RELAXED);
		meet(me, 3 * i + 1);
		__atomic_store_n(&seen[me], store_then_load(me), __ATOMIC_RELAXED);
		meet(me, 3 * i + 2);
		both += me == 0 && seen[0] == 0 && seen[1] == 0;
		meet(me, 3 * i + 3);
	}
	return (void *)both;
}

int
main(void)
{
	pthread_t other;
	void *both;

	if (pthread_create(&other, NULL, run, (void *)1) != 0)
		return 2;
	both = run(NULL);
	pthread_join(other, NULL);
	printf("both read the old value: %lu\n", (unsigned long)(uintptr_t)both);
	return 0;
}
