/* pool_outside.c - two outside callers racing on worker 0 for n == 1 and 1-worker pools (#4242).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Outside callers of ctil_pool_for() run as worker 0 (ctil_pool_self() == 0), so
 * ctil_pool_lock must serialise them even when n == 1 or ctil_pool_workers == 1,
 * while nested calls from inside a loop body (ctil_pool_inside != 0) must not take
 * it again. A nested loop is shared with the pool (pool_nest.c).
 */
#if !defined(__FreeBSD__)
#define _POSIX_C_SOURCE 200809L
#endif
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#include "ctilpool.h"

#define MAX_WORKERS 8u

static int failed;
static uint32_t active[MAX_WORKERS];
static uint64_t slot_val[MAX_WORKERS];
static pthread_barrier_t start_gate;

static void record_fail(const char *what, uint32_t w, uint32_t iter)
{
	if (!__atomic_exchange_n(&failed, 1, __ATOMIC_ACQ_REL))
		fprintf(stderr, "pool_outside: FAIL %s (worker=%u iter=%u)\n", what, w, iter);
}

struct nested_ctx {
	uint32_t outer_worker;
	uint32_t hits;
};

static void nested_body(void *p, uint32_t i)
{
	struct nested_ctx *nc = (struct nested_ctx *)p;
	uint32_t me = ctil_pool_self();
	(void)i;
	if (me >= MAX_WORKERS) /* any worker of the pool may take it (a nested loop is shared) */
		record_fail("nested_worker", me, i);
	__atomic_fetch_add(&nc->hits, 1u, __ATOMIC_RELAXED);
}

struct job_ctx {
	uint32_t tid;
	uint32_t round;
	uint32_t nested_n;
	uint32_t w;
	uint32_t iters_done;
};

static void job_body(void *p, uint32_t i)
{
	struct job_ctx *jc = (struct job_ctx *)p;
	uint32_t me = ctil_pool_self();
	uint64_t tag = ((uint64_t)(jc->tid + 1u) << 40) | ((uint64_t)jc->round << 12) | i | 1u;
	struct nested_ctx nc;
	uint32_t k;

	if (me >= MAX_WORKERS) {
		record_fail("worker_oob", me, i);
		return;
	}
	if (__atomic_exchange_n(&active[me], 1u, __ATOMIC_ACQ_REL) != 0u) {
		record_fail("worker_overlap", me, jc->round);
		return;
	}
	/* Non-atomic read/write on this worker's private slot: TSan and value check both catch races. */
	slot_val[me] = tag;
	if (jc->round % 16u == 0u) /* a place for the other caller to come in between */
		sched_yield();
	for (k = 0; k < 32u; k++) {
		if (slot_val[me] != tag) {
			record_fail("slot_clobbered", me, jc->round);
			break;
		}
	}
	/* Nested ctil_pool_for inside the callback must not deadlock, and runs each iteration once. */
	nc.outer_worker = me;
	nc.hits = 0;
	ctil_pool_for(nested_body, &nc, jc->nested_n, jc->w);
	if (nc.hits != jc->nested_n)
		record_fail("nested_hits", me, nc.hits);
	if (slot_val[me] != tag)
		record_fail("slot_after_nested", me, jc->round);

	__atomic_store_n(&active[me], 0u, __ATOMIC_RELEASE);
	__atomic_fetch_add(&jc->iters_done, 1u, __ATOMIC_RELAXED);
}

struct runner_arg {
	uint32_t tid;
	uint32_t rounds;
	uint32_t n;
	uint32_t nested_n;
	uint32_t w;
};

static void *runner(void *p)
{
	struct runner_arg *a = (struct runner_arg *)p;
	uint32_t r;
	pthread_barrier_wait(&start_gate);
	for (r = 0; r < a->rounds && !__atomic_load_n(&failed, __ATOMIC_ACQUIRE); r++) {
		struct job_ctx jc;
		jc.tid = a->tid;
		jc.round = r;
		jc.nested_n = a->nested_n;
		jc.w = a->w;
		jc.iters_done = 0;
		ctil_pool_for(job_body, &jc, a->n, a->w);
		if (jc.iters_done != a->n)
			record_fail("iters_done", a->tid, r);
	}
	return NULL;
}

static int run_pair(const char *name, struct runner_arg a0, struct runner_arg a1)
{
	pthread_t t0, t1;
	failed = 0;
	pthread_barrier_init(&start_gate, NULL, 2);
	if (pthread_create(&t0, NULL, runner, &a0) != 0 ||
	    pthread_create(&t1, NULL, runner, &a1) != 0) {
		fprintf(stderr, "pool_outside: pthread_create failed (%s)\n", name);
		return 1;
	}
	pthread_join(t0, NULL);
	pthread_join(t1, NULL);
	pthread_barrier_destroy(&start_gate);
	if (failed) {
		fprintf(stderr, "pool_outside: case %s failed\n", name);
		return 1;
	}
	return 0;
}

int main(void)
{
	pid_t pid;
	int status = 0;

	alarm(20);

	/* Case 1: two outside threads calling n == 1 (before pool creation, nested n == 1 and n == 3). */
	{
		struct runner_arg a0 = { 0, 8000u, 1u, 1u, 4u };
		struct runner_arg a1 = { 1, 8000u, 1u, 3u, 4u };
		if (run_pair("n==1", a0, a1) != 0)
			return 1;
	}

	/* Case 2: two outside threads on a 1-worker pool (ctil_pool_workers == 1) with nested loops. */
	{
		struct runner_arg a0 = { 0, 3000u, 8u, 2u, 1u };
		struct runner_arg a1 = { 1, 3000u, 8u, 1u, 1u };
		if (run_pair("w==1", a0, a1) != 0)
			return 1;
	}

	/* Case 3: in a fresh child with a 4-worker pool, outside n == 1 races against outside n == 16. */
	pid = fork();
	if (pid < 0) {
		perror("fork");
		return 1;
	}
	if (pid == 0) {
		struct runner_arg a0 = { 0, 4000u, 1u, 2u, 4u };
		struct runner_arg a1 = { 1, 1500u, 16u, 2u, 4u };
		alarm(20);
		ctil_pool_forget();
		if (run_pair("n==1_vs_w==4", a0, a1) != 0)
			_exit(2);
		_exit(0);
	}
	if (waitpid(pid, &status, 0) != pid) {
		perror("waitpid");
		return 1;
	}
	if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
		fprintf(stderr, "pool_outside: child failed (status=0x%x)\n", status);
		return 1;
	}
	return 0;
}
