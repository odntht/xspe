/* ctilpool.h - a pool of threads for the independent loops' workers (docs/ctil.md, "Independent loops").
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * One pool for two users: the unix resolute's host_par_for (unix.c, the kit's workers) and ctil's own
 * pool (tools/btil/src/pool.c, the engines' workers). Include it once, in one C file, after <pthread.h>:
 * all of it is static.
 *
 * A pool of W - 1 threads, made at the first loop; the caller is worker 0. A loop is a job in a slot of a
 * table: its iterations are taken one at a time by whoever is free, so a long iteration does not hold the
 * others back. A loop met inside an iteration (a nested loop) is a job too, at a depth one more than the
 * iteration's: the pool's other threads take its iterations as they come free, so a loop inside the one
 * busy iteration of an outer loop still gets the pool. A thread that is free takes the deepest job that has
 * iterations left. With no slot free (CTIL_POOL_SLOTS loops at once), a loop runs serially in its caller.
 *
 * A loop's caller runs iterations of it. While those that others took are not done, it helps only with loops
 * that these iterations met (a job's UP says which slots' loops it lies in), looks CTIL_POOL_SPIN times, then
 * sleeps. It is in the middle of an iteration of its own, or in a host's code, and what the lowered C keeps for a
 * thread is that iteration's: the scope of a function called once for each page (lower.c, %PAGED-SCOPE), what a
 * body keeps under its worker's number. The work of its own loop would have run on it without a pool too;
 * another's could store under an open scope, or use the same worker's place.
 *
 * Every thread that is not the pool's is worker 0. So a loop from outside, met in no iteration, waits until the
 * one before it is done (ctil_pool_lock): two at once would both use worker 0's place.
 *
 * A slot's word holds its generation (the high half) and its next iteration (the low half): an iteration is
 * taken by a compare-and-swap of that word, so a thread that read a slot as it was being given to another
 * loop takes nothing from it. A loop gives its slot back with the word a generation on and its next at
 * 0xFFFFFFFF, past any loop's last, and the next loop's word is a generation on again.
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

#if defined(__x86_64__) || defined(__i386__)
#define CTIL_POOL_PAUSE() __builtin_ia32_pause()
#elif defined(__aarch64__)
#define CTIL_POOL_PAUSE() __asm__ __volatile__("yield")
#else
#define CTIL_POOL_PAUSE() ((void)0)
#endif

#define CTIL_POOL_SLOTS 64
#define CTIL_POOL_SPIN 4096 /* a free thread's looks for work before it sleeps */

typedef void (*ctil_pool_fn)(void *ctx, uint32_t i);

typedef struct ctil_pool_job {
	uint64_t word;      /* generation << 32 | the next iteration */
	uint32_t used;      /* 0 free, 2 claimed and its job not yet whole, 1 while its loop runs */
	uint32_t n;         /* the iterations */
	uint32_t left;      /* the iterations not yet done */
	uint32_t depth;     /* 0: a loop outside any; 1 + the depth of the iteration that met it */
	uint64_t up;        /* the slots of the loops that it lies in, a bit each */
	ctil_pool_fn fn;
	void *ctx;
} ctil_pool_job;

#ifndef CTIL_POOL_CLAIMED
#define CTIL_POOL_CLAIMED(s) ((void)0) /* tests/ctil/pool_nest.c: a slot claimed, its job half written */
#endif
#ifndef CTIL_POOL_CHOSEN
#define CTIL_POOL_CHOSEN(s) ((void)0) /* the same: a slot chosen, nothing taken from it yet */
#endif

static pthread_mutex_t ctil_pool_lock = PTHREAD_MUTEX_INITIALIZER; /* the loop from outside, and the pool's making */
static pthread_mutex_t ctil_pool_mu = PTHREAD_MUTEX_INITIALIZER;   /* the sleepers' */
static pthread_cond_t ctil_pool_go = PTHREAD_COND_INITIALIZER;     /* a loop given out */
static pthread_cond_t ctil_pool_back = PTHREAD_COND_INITIALIZER;   /* a loop's last iteration done */
static uint32_t ctil_pool_workers;   /* 0 until the pool is made */
static uint64_t ctil_pool_ver;       /* one more at each loop given out while a thread sleeps */
static uint32_t ctil_pool_sleepers;  /* the threads asleep (or going to sleep) on ctil_pool_go */
static uint32_t ctil_pool_waiting;   /* the callers asleep (or going to sleep) on ctil_pool_back */
static uint32_t ctil_pool_open;      /* the slots in use */
static ctil_pool_job ctil_pool_jobs[CTIL_POOL_SLOTS];
static CTIL_POOL_OWN uint32_t ctil_pool_me;      /* this thread's worker number */
static CTIL_POOL_OWN uint32_t ctil_pool_inside;  /* 1 + the depth of the job whose iteration this thread runs, 0: none */
static CTIL_POOL_OWN uint64_t ctil_pool_up;      /* that job's slot and the slots of the loops it lies in */

/* one iteration of slot S's job, if one is left and the slot is still generation of WORD: 1 if it ran one */
CTIL_POOL_FN int ctil_pool_take(ctil_pool_job *s, uint32_t in)
{
	uint64_t w = __atomic_load_n(&s->word, __ATOMIC_ACQUIRE), up, was_up;
	uint32_t n, d, was;
	ctil_pool_fn fn;
	void *ctx;
	/* 2: the first loop of a slot has the word 0, which says iteration 0 of a job that is not there yet */
	if (__atomic_load_n(&s->used, __ATOMIC_ACQUIRE) != 1)
		return 0;
	n = __atomic_load_n(&s->n, __ATOMIC_RELAXED);
	fn = __atomic_load_n(&s->fn, __ATOMIC_RELAXED);
	ctx = __atomic_load_n(&s->ctx, __ATOMIC_RELAXED);
	d = __atomic_load_n(&s->depth, __ATOMIC_RELAXED);
	up = __atomic_load_n(&s->up, __ATOMIC_RELAXED);
	/* the slot may have changed hands since the caller chose it: UP is of the word's generation, or the swap fails */
	if (in && !(up >> (in - 1) & 1))
		return 0;
	for (;;) {
		uint64_t was_w = w;
		if ((uint32_t)w >= n)
			return 0;
		if (__atomic_compare_exchange_n(&s->word, &w, w + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
			break;
		/* another loop's now: what was read of the slot is not its */
		if ((w >> 32) != (was_w >> 32))
			return 0;
	}
	/* the slot was this loop's when the iteration was taken: N, FN, CTX, DEPTH and UP were read after the word's
	   generation (acquire) and the giver sets them before it (release) */
	was = ctil_pool_inside;
	was_up = ctil_pool_up;
	ctil_pool_inside = d + 1;
	ctil_pool_up = up | UINT64_C(1) << (s - ctil_pool_jobs);
	fn(ctx, (uint32_t)w);
	ctil_pool_inside = was;
	ctil_pool_up = was_up;
	/* the last one done: the slot may be another loop's from here on. Its caller adds to WAITING and then looks at
	   LEFT, this thread the other way round, both SEQ_CST: one of the two sees the other's */
	if (__atomic_fetch_sub(&s->left, 1, __ATOMIC_SEQ_CST) == 1 && __atomic_load_n(&ctil_pool_waiting, __ATOMIC_SEQ_CST)) {
		pthread_mutex_lock(&ctil_pool_mu);
		pthread_cond_broadcast(&ctil_pool_back);
		pthread_mutex_unlock(&ctil_pool_mu);
	}
	return 1;
}

/* an iteration of the deepest job that lies in the loop of slot IN - 1 (IN 0: of any job): 1 if one ran */
CTIL_POOL_FN int ctil_pool_help(uint32_t in)
{
	ctil_pool_job *best;
	uint32_t k, bd;
	for (;;) {
		best = NULL;
		bd = 0;
		/* SEQ_CST: a thread that goes to sleep adds to SLEEPERS before this, and a loop given out adds to OPEN and
		   then looks at SLEEPERS. With ACQUIRE this load may pass the add on Arm, and the thread sleeps the loop out */
		if (!__atomic_load_n(&ctil_pool_open, __ATOMIC_SEQ_CST))
			return 0;
		for (k = 0; k < CTIL_POOL_SLOTS; k++) {
			ctil_pool_job *s = &ctil_pool_jobs[k];
			uint32_t d;
			if (__atomic_load_n(&s->used, __ATOMIC_ACQUIRE) != 1)
				continue;
			if (in && !(__atomic_load_n(&s->up, __ATOMIC_RELAXED) >> (in - 1) & 1))
				continue;
			if ((uint32_t)__atomic_load_n(&s->word, __ATOMIC_RELAXED) >= __atomic_load_n(&s->n, __ATOMIC_RELAXED))
				continue;
			d = __atomic_load_n(&s->depth, __ATOMIC_RELAXED) + 1;
			if (d > bd)
				best = s, bd = d;
		}
		if (!best)
			return 0;
		CTIL_POOL_CHOSEN(best);
		if (ctil_pool_take(best, in))
			return 1;
	}
}

CTIL_POOL_FN void *ctil_pool_main(void *arg)
{
	uint32_t spin = 0;
	ctil_pool_me = (uint32_t)(uintptr_t)arg;
	for (;;) {
		uint64_t ver;
		if (ctil_pool_help(0)) {
			spin = 0;
			continue;
		}
		if (++spin < CTIL_POOL_SPIN) {
			CTIL_POOL_PAUSE();
			continue;
		}
		spin = 0;
		/* to sleep: say so, then look once more, so a loop given out now either is seen or wakes this thread */
		pthread_mutex_lock(&ctil_pool_mu);
		ver = ctil_pool_ver;
		__atomic_fetch_add(&ctil_pool_sleepers, 1, __ATOMIC_SEQ_CST);
		pthread_mutex_unlock(&ctil_pool_mu);
		if (ctil_pool_help(0)) {
			__atomic_fetch_sub(&ctil_pool_sleepers, 1, __ATOMIC_SEQ_CST);
			continue;
		}
		pthread_mutex_lock(&ctil_pool_mu);
		while (ctil_pool_ver == ver)
			pthread_cond_wait(&ctil_pool_go, &ctil_pool_mu);
		__atomic_fetch_sub(&ctil_pool_sleepers, 1, __ATOMIC_SEQ_CST);
		pthread_mutex_unlock(&ctil_pool_mu);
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

/* a loop as a C loop. A loop met in it is met where this one is: outside, or in the same iteration */
CTIL_POOL_FN void ctil_pool_serial(ctil_pool_fn fn, void *ctx, uint32_t n)
{
	uint32_t i;
	for (i = 0; i < n; i++)
		fn(ctx, i);
}

CTIL_POOL_FN void ctil_pool_for(ctil_pool_fn fn, void *ctx, uint32_t n, uint32_t w)
{
	ctil_pool_job *s = NULL;
	uint32_t k, depth, spin = 0, outside = !ctil_pool_inside;
	uint64_t gen, ver;
	if (n == 0)
		return;
	if (outside)
		pthread_mutex_lock(&ctil_pool_lock);
	/* a loop met in the one iteration of a loop from outside makes it too: that thread has the lock */
	if (n > 1 && !ctil_pool_workers)
		ctil_pool_make(w < 1 ? 1 : w);
	if (n == 1 || ctil_pool_workers == 1) {
		/* from outside it is worker 0's as any other, so the lock stays; a loop met in it is met inside, and asks for none */
		if (outside)
			ctil_pool_inside = 1;
		ctil_pool_serial(fn, ctx, n);
		if (outside) {
			ctil_pool_inside = 0;
			pthread_mutex_unlock(&ctil_pool_lock);
		}
		return;
	}
	for (k = 0; k < CTIL_POOL_SLOTS; k++) {
		uint32_t z = 0;
		if (__atomic_compare_exchange_n(&ctil_pool_jobs[k].used, &z, 2, 0, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) {
			s = &ctil_pool_jobs[k];
			break;
		}
	}
	if (!s) { /* never a loop from outside: it is the only one when it starts */
		ctil_pool_serial(fn, ctx, n);
		return;
	}
	/* the slot taken (used 2: ctil_pool_help and ctil_pool_take pass it by): its job, then the word of a new
	   generation, then used 1 */
	depth = ctil_pool_inside;
	__atomic_store_n(&s->n, n, __ATOMIC_RELAXED);
	CTIL_POOL_CLAIMED(s);
	__atomic_store_n(&s->fn, fn, __ATOMIC_RELAXED);
	__atomic_store_n(&s->ctx, ctx, __ATOMIC_RELAXED);
	__atomic_store_n(&s->depth, depth, __ATOMIC_RELAXED);
	__atomic_store_n(&s->up, ctil_pool_up, __ATOMIC_RELAXED);
	__atomic_store_n(&s->left, n, __ATOMIC_RELAXED);
	gen = (__atomic_load_n(&s->word, __ATOMIC_RELAXED) >> 32) + 1;
	__atomic_store_n(&s->word, gen << 32, __ATOMIC_RELEASE);
	__atomic_store_n(&s->used, 1, __ATOMIC_RELEASE);
	__atomic_fetch_add(&ctil_pool_open, 1, __ATOMIC_SEQ_CST);
	if (__atomic_load_n(&ctil_pool_sleepers, __ATOMIC_SEQ_CST) || __atomic_load_n(&ctil_pool_waiting, __ATOMIC_SEQ_CST)) {
		pthread_mutex_lock(&ctil_pool_mu);
		ctil_pool_ver++;
		pthread_cond_broadcast(&ctil_pool_go);
		pthread_cond_broadcast(&ctil_pool_back); /* a caller of a loop that this one lies in may help */
		pthread_mutex_unlock(&ctil_pool_mu);
	}
	while (ctil_pool_take(s, 0))
		;
	/* the iterations the others took: help with the loops they meet; with none for a while, sleep */
	k = (uint32_t)(s - ctil_pool_jobs) + 1;
	while (__atomic_load_n(&s->left, __ATOMIC_ACQUIRE)) {
		if (ctil_pool_help(k)) {
			spin = 0;
			continue;
		}
		if (++spin < CTIL_POOL_SPIN) {
			CTIL_POOL_PAUSE();
			continue;
		}
		spin = 0;
		/* to sleep as ctil_pool_main does: say so, then look once more, so a loop given out now in an iteration of
		   this one either is seen or wakes this thread */
		pthread_mutex_lock(&ctil_pool_mu);
		ver = ctil_pool_ver;
		__atomic_fetch_add(&ctil_pool_waiting, 1, __ATOMIC_SEQ_CST);
		pthread_mutex_unlock(&ctil_pool_mu);
		if (ctil_pool_help(k)) {
			__atomic_fetch_sub(&ctil_pool_waiting, 1, __ATOMIC_SEQ_CST);
			continue;
		}
		pthread_mutex_lock(&ctil_pool_mu);
		if (__atomic_load_n(&s->left, __ATOMIC_SEQ_CST) && ctil_pool_ver == ver)
			pthread_cond_wait(&ctil_pool_back, &ctil_pool_mu);
		__atomic_fetch_sub(&ctil_pool_waiting, 1, __ATOMIC_SEQ_CST);
		pthread_mutex_unlock(&ctil_pool_mu);
	}
	__atomic_fetch_sub(&ctil_pool_open, 1, __ATOMIC_SEQ_CST);
	/* given back: a generation more, its next past any loop's last, so a thread that still holds the word as
	   this loop left it (and may read the next loop's N) takes nothing */
	__atomic_store_n(&s->word, ((gen + 1) << 32) | 0xFFFFFFFFu, __ATOMIC_RELEASE);
	__atomic_store_n(&s->used, 0, __ATOMIC_RELEASE);
	if (outside)
		pthread_mutex_unlock(&ctil_pool_lock);
}

CTIL_POOL_FN uint32_t ctil_pool_self(void) { return ctil_pool_me; }

CTIL_POOL_FN void ctil_pool_forget(void)
{
	static const pthread_mutex_t m0 = PTHREAD_MUTEX_INITIALIZER;
	static const pthread_cond_t c0 = PTHREAD_COND_INITIALIZER;
	uint32_t k;
	ctil_pool_lock = m0;
	ctil_pool_mu = m0;
	ctil_pool_go = c0;
	ctil_pool_back = c0;
	ctil_pool_workers = 0;
	ctil_pool_ver = 0;
	ctil_pool_sleepers = 0;
	ctil_pool_waiting = 0;
	ctil_pool_open = 0;
	for (k = 0; k < CTIL_POOL_SLOTS; k++)
		ctil_pool_jobs[k].used = 0, ctil_pool_jobs[k].word = 0;
	ctil_pool_inside = 0;
	ctil_pool_up = 0;
	ctil_pool_me = 0;
}

#endif
