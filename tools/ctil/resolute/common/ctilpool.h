/* ctilpool.h - a pool of threads for the independent loops' workers (docs/ctil.md, "Independent loops").
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * One pool for two users: the unix resolute's host_par_for (unix.c, the kit's workers) and ctil's own
 * pool (tools/btil/src/pool.c, the engines' workers). Include it once, in one C file, after <pthread.h>:
 * all of it is static.
 *
 * A pool of W - 1 threads, made at the first loop; the caller is worker 0. A loop is a job: its
 * iterations taken one at a time from a shared counter by whoever is free, so a long iteration does
 * not hold the others back. One loop at a time (ctil_pool_lock); a loop met inside a worker runs there,
 * serially.
 *
 *   ctil_pool_for(fn, ctx, n, w)  fn(ctx, i) for i from 0 to n - 1, back when all are done; W is the
 *                                 size of the pool when this loop makes it (1: the caller alone)
 *   ctil_pool_self()              the number of the worker that runs the caller: 0 outside a loop
 *   ctil_pool_forget()            in the child of a fork: the parent's threads are not here, so the
 *                                 next loop makes a pool again
 */
#ifndef CTIL_POOL_H
#define CTIL_POOL_H

#include <pthread.h>
#include <stdint.h>

#if defined(__GNUC__)
#define CTIL_POOL_OWN __thread
#define CTIL_POOL_FN static __attribute__((unused)) /* a user may take only some */
#else
#define CTIL_POOL_OWN
#define CTIL_POOL_FN static
#endif

typedef void (*ctil_pool_fn)(void *ctx, uint32_t i);

static pthread_mutex_t ctil_pool_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t ctil_pool_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t ctil_pool_go = PTHREAD_COND_INITIALIZER, ctil_pool_idle = PTHREAD_COND_INITIALIZER;
static uint32_t ctil_pool_workers;   /* 0 until the pool is made */
static uint64_t ctil_pool_gen;       /* the job's generation: a worker runs each once */
static uint32_t ctil_pool_busy;      /* helpers still in the job */
static ctil_pool_fn ctil_pool_job_fn;
static void *ctil_pool_job_ctx;
static uint32_t ctil_pool_job_n, ctil_pool_next;
static CTIL_POOL_OWN uint32_t ctil_pool_me;      /* this thread's worker number */
static CTIL_POOL_OWN uint32_t ctil_pool_inside;  /* 1 while this thread runs a job's iterations */

CTIL_POOL_FN void ctil_pool_run(ctil_pool_fn fn, void *ctx, uint32_t n)
{
	uint32_t i;
	ctil_pool_inside = 1;
	while ((i = __atomic_fetch_add(&ctil_pool_next, 1, __ATOMIC_RELAXED)) < n)
		fn(ctx, i);
	ctil_pool_inside = 0;
}

CTIL_POOL_FN void *ctil_pool_main(void *arg)
{
	uint64_t seen = 0;
	ctil_pool_me = (uint32_t)(uintptr_t)arg;
	pthread_mutex_lock(&ctil_pool_mu);
	for (;;) {
		while (ctil_pool_gen == seen)
			pthread_cond_wait(&ctil_pool_go, &ctil_pool_mu);
		seen = ctil_pool_gen;
		pthread_mutex_unlock(&ctil_pool_mu);
		ctil_pool_run(ctil_pool_job_fn, ctil_pool_job_ctx, ctil_pool_job_n);
		pthread_mutex_lock(&ctil_pool_mu);
		if (--ctil_pool_busy == 0)
			pthread_cond_signal(&ctil_pool_idle);
	}
	return NULL;
}

CTIL_POOL_FN void ctil_pool_make(uint32_t w)
{
	uint32_t k;
	ctil_pool_workers = 1;
	for (k = 1; k < w; k++) {
		pthread_t t;
		pthread_attr_t at;
		pthread_attr_init(&at);
		pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
		if (pthread_create(&t, &at, ctil_pool_main, (void *)(uintptr_t)k) == 0)
			ctil_pool_workers++;
		pthread_attr_destroy(&at);
	}
}

CTIL_POOL_FN void ctil_pool_for(ctil_pool_fn fn, void *ctx, uint32_t n, uint32_t w)
{
	uint32_t i;
	if (n == 0)
		return;
	if (ctil_pool_inside) {
		for (i = 0; i < n; i++)
			fn(ctx, i);
		return;
	}
	/* Every outside caller runs as worker 0, so hold ctil_pool_lock across n == 1 and 1-worker loops too (#4242). */
	pthread_mutex_lock(&ctil_pool_lock);
	if (n > 1 && ctil_pool_workers == 0)
		ctil_pool_make(w < 1 ? 1 : w);
	if (n == 1 || ctil_pool_workers == 1) {
		ctil_pool_inside = 1;
		for (i = 0; i < n; i++)
			fn(ctx, i);
		ctil_pool_inside = 0;
		pthread_mutex_unlock(&ctil_pool_lock);
		return;
	}
	pthread_mutex_lock(&ctil_pool_mu);
	ctil_pool_job_fn = fn;
	ctil_pool_job_ctx = ctx;
	ctil_pool_job_n = n;
	ctil_pool_next = 0;
	ctil_pool_busy = ctil_pool_workers - 1;
	ctil_pool_gen++;
	pthread_cond_broadcast(&ctil_pool_go);
	pthread_mutex_unlock(&ctil_pool_mu);
	ctil_pool_run(fn, ctx, n);
	pthread_mutex_lock(&ctil_pool_mu);
	while (ctil_pool_busy != 0)
		pthread_cond_wait(&ctil_pool_idle, &ctil_pool_mu);
	pthread_mutex_unlock(&ctil_pool_mu);
	pthread_mutex_unlock(&ctil_pool_lock);
}

CTIL_POOL_FN uint32_t ctil_pool_self(void) { return ctil_pool_me; }

CTIL_POOL_FN void ctil_pool_forget(void)
{
	static const pthread_mutex_t m0 = PTHREAD_MUTEX_INITIALIZER;
	static const pthread_cond_t c0 = PTHREAD_COND_INITIALIZER;
	ctil_pool_lock = m0;
	ctil_pool_mu = m0;
	ctil_pool_go = c0;
	ctil_pool_idle = c0;
	ctil_pool_workers = 0;
	ctil_pool_gen = 0;
	ctil_pool_busy = 0;
	ctil_pool_job_fn = NULL;
	ctil_pool_job_ctx = NULL;
	ctil_pool_job_n = 0;
	ctil_pool_next = 0;
	ctil_pool_inside = 0;
	ctil_pool_me = 0;
}

#endif
