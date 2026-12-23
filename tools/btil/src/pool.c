/* pool.c - ctil's own threads, for the independent loops of the engines (docs/ctil.md, "Engines" and
 * "Independent loops").
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * An engine's lowered C runs a loop of the workers plan as CTIL_PAR_FOR (engine.h): here, the pool of
 * resolute/common/ctilpool.h, the one the unix resolute gives the kit. Only the engines' C runs on its
 * threads: it reads and writes the engine's store, never the evaluator's objects.
 *
 * Its size: the online CPUs over the processes that share them. ctil's own worker processes
 * (worker.c, ctil --workers) are such processes: in a worker, the pool has CPUs / ctil --workers threads
 * (with the worker itself), so that the workers' pools together are not more threads than CPUs; in
 * ctil, which waits while its workers run, all of them. At most CTIL_PAR_WORKERS_MAX (32), at least 1
 * (the caller alone: a loop of the workers plan runs as a C loop). A fork (a worker, the run cache's
 * copy of the streams) has none of the parent's threads: its pool is made again at its first loop.
 *
 * A trap of the lowered code in an iteration (engine.c's ctil_engine_trap) cannot be ctil's error on a
 * thread that is not ctil's: the iteration ends there, the iterations not started are not run, and the
 * loop's caller signals the first trap when every worker is back.
 *
 * On Windows the pool is an older one, on the system's threads, locks and condition variables (Vista and
 * later, as the win32 resolute's pool), with setjmp in place of sigsetjmp: one loop at a time, and a loop met
 * inside an iteration runs there as a C loop, where ctilpool.h's shares it with the free threads. The results
 * are the same. Its size is the processors of GetSystemInfo over the processes that share them. Where there are no threads (MS-DOS, the xcc
 * build: CTIL_NO_POOL), a loop is a C loop.
 */
#if !defined(__FreeBSD__)
#define _POSIX_C_SOURCE 200809L
#endif
#include "engine.h"

#include <stddef.h>
#include <stdint.h>

#if (defined(__unix__) || defined(__APPLE__)) && !defined(__DJGPP__) && !defined(__MSDOS__) && !defined(CTIL_NO_POOL)
#define POOL_POSIX 1
#elif defined(_WIN32) && !defined(CTIL_NO_POOL) && !defined(__xspe_cc__)
#define POOL_WIN32 1
#endif

#if defined(POOL_POSIX) || defined(POOL_WIN32)
#include <setjmp.h>

int ctil_worker_share(void); /* worker.c: the processes that share the CPUs with this one */

#define POOL_MAX 32 /* CTIL_PAR_WORKERS_MAX (ctilrt.h) */

#ifdef POOL_POSIX
#include <unistd.h>

#include "ctilpool.h"

#define POOL_JMP sigjmp_buf
#define POOL_SETJMP(jb) sigsetjmp(jb, 0)
#define POOL_LONGJMP(jb) siglongjmp(jb, 1)

static uint32_t pool_size(void)
{
	static int forks;
	long cpus = 1;
	int share = ctil_worker_share();
	if (!forks) {
		pthread_atfork(NULL, NULL, ctil_pool_forget);
		forks = 1;
	}
#ifdef _SC_NPROCESSORS_ONLN
	cpus = sysconf(_SC_NPROCESSORS_ONLN);
#endif
	if (share < 1)
		share = 1;
	cpus /= share;
	if (cpus < 1)
		cpus = 1;
	if (cpus > POOL_MAX)
		cpus = POOL_MAX;
	return (uint32_t)cpus;
}

#else /* POOL_WIN32: ctilpool.h's pool on Windows' threads */
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600 /* SRW locks and condition variables: Vista */
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

#define CTIL_POOL_OWN __thread
#define POOL_JMP jmp_buf
#define POOL_SETJMP(jb) setjmp(jb)
#define POOL_LONGJMP(jb) longjmp(jb, 1)

typedef void (*ctil_pool_fn)(void *ctx, uint32_t i);

static SRWLOCK ctil_pool_lock = SRWLOCK_INIT;
static SRWLOCK ctil_pool_mu = SRWLOCK_INIT;
static CONDITION_VARIABLE ctil_pool_go = CONDITION_VARIABLE_INIT, ctil_pool_idle = CONDITION_VARIABLE_INIT;
static uint32_t ctil_pool_workers;   /* 0 until the pool is made */
static uint64_t ctil_pool_gen;       /* the job's generation: a worker runs each once */
static uint32_t ctil_pool_busy;      /* helpers still in the job */
static ctil_pool_fn ctil_pool_job_fn;
static void *ctil_pool_job_ctx;
static uint32_t ctil_pool_job_n, ctil_pool_next;
static CTIL_POOL_OWN uint32_t ctil_pool_me;      /* this thread's worker number */
static CTIL_POOL_OWN uint32_t ctil_pool_inside;  /* 1 while this thread runs a job's iterations */

static void ctil_pool_run(ctil_pool_fn fn, void *ctx, uint32_t n)
{
	uint32_t i;
	ctil_pool_inside = 1;
	while ((i = __atomic_fetch_add(&ctil_pool_next, 1, __ATOMIC_RELAXED)) < n)
		fn(ctx, i);
	ctil_pool_inside = 0;
}

static DWORD WINAPI ctil_pool_main(LPVOID arg)
{
	uint64_t seen = 0;
	ctil_pool_me = (uint32_t)(uintptr_t)arg;
	AcquireSRWLockExclusive(&ctil_pool_mu);
	for (;;) {
		while (ctil_pool_gen == seen)
			SleepConditionVariableSRW(&ctil_pool_go, &ctil_pool_mu, INFINITE, 0);
		seen = ctil_pool_gen;
		ReleaseSRWLockExclusive(&ctil_pool_mu);
		ctil_pool_run(ctil_pool_job_fn, ctil_pool_job_ctx, ctil_pool_job_n);
		AcquireSRWLockExclusive(&ctil_pool_mu);
		if (--ctil_pool_busy == 0)
			WakeConditionVariable(&ctil_pool_idle);
	}
	return 0;
}

static void ctil_pool_make(uint32_t w)
{
	uint32_t k;
	ctil_pool_workers = 1;
	for (k = 1; k < w; k++) {
		HANDLE h = CreateThread(NULL, 0, ctil_pool_main, (LPVOID)(uintptr_t)k, 0, NULL);
		if (h) {
			CloseHandle(h);
			ctil_pool_workers++;
		}
	}
}

static void ctil_pool_for(ctil_pool_fn fn, void *ctx, uint32_t n, uint32_t w)
{
	uint32_t i;
	if (n == 0)
		return;
	if (ctil_pool_inside || n == 1) {
		uint32_t was = ctil_pool_inside;
		ctil_pool_inside = 1;
		for (i = 0; i < n; i++)
			fn(ctx, i);
		ctil_pool_inside = was;
		return;
	}
	AcquireSRWLockExclusive(&ctil_pool_lock);
	if (ctil_pool_workers == 0)
		ctil_pool_make(w < 1 ? 1 : w);
	if (ctil_pool_workers == 1) {
		ReleaseSRWLockExclusive(&ctil_pool_lock);
		ctil_pool_next = 0;
		ctil_pool_run(fn, ctx, n);
		return;
	}
	AcquireSRWLockExclusive(&ctil_pool_mu);
	ctil_pool_job_fn = fn;
	ctil_pool_job_ctx = ctx;
	ctil_pool_job_n = n;
	ctil_pool_next = 0;
	ctil_pool_busy = ctil_pool_workers - 1;
	ctil_pool_gen++;
	WakeAllConditionVariable(&ctil_pool_go);
	ReleaseSRWLockExclusive(&ctil_pool_mu);
	ctil_pool_run(fn, ctx, n);
	AcquireSRWLockExclusive(&ctil_pool_mu);
	while (ctil_pool_busy != 0)
		SleepConditionVariableSRW(&ctil_pool_idle, &ctil_pool_mu, INFINITE, 0);
	ReleaseSRWLockExclusive(&ctil_pool_mu);
	ReleaseSRWLockExclusive(&ctil_pool_lock);
}

static uint32_t ctil_pool_self(void) { return ctil_pool_me; }

/* Windows has no fork: a worker (worker.c) is a process of its own, which makes its pool afresh */
static uint32_t pool_size(void)
{
	SYSTEM_INFO si;
	long cpus;
	int share = ctil_worker_share();
	GetSystemInfo(&si);
	cpus = (long)si.dwNumberOfProcessors;
	if (share < 1)
		share = 1;
	cpus /= share;
	if (cpus < 1)
		cpus = 1;
	if (cpus > POOL_MAX)
		cpus = POOL_MAX;
	return (uint32_t)cpus;
}
#endif

struct pool_job {
	void (*fn)(void *, uint32_t);
	void *ctx;
};

static int pool_trapped; /* a trap in this loop: no iteration starts after it */
static const char *trap_engine, *trap_what, *trap_where;
static CTIL_POOL_OWN POOL_JMP *pool_jb; /* the iteration that runs on this thread, while one does */

static void pool_item(void *p, uint32_t i)
{
	struct pool_job *j = p;
	POOL_JMP jb, *outer = pool_jb;
	if (__atomic_load_n(&pool_trapped, __ATOMIC_ACQUIRE))
		return;
	if (POOL_SETJMP(jb) == 0) {
		pool_jb = &jb;
		j->fn(j->ctx, i);
	}
	pool_jb = outer;
}

int ctil_engine_pool_trap(const char *engine, const char *what, const char *where)
{
	int no = 0;
	if (!pool_jb)
		return 0;
	if (__atomic_compare_exchange_n(&pool_trapped, &no, 2, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
		trap_engine = engine, trap_what = what, trap_where = where;
		__atomic_store_n(&pool_trapped, 1, __ATOMIC_RELEASE);
	}
	POOL_LONGJMP(*pool_jb);
}

void ctil_engine_par_for(void (*fn)(void *, uint32_t), void *ctx, uint32_t n)
{
	struct pool_job j;
	int outer = pool_jb == NULL;
	j.fn = fn;
	j.ctx = ctx;
	if (outer)
		pool_trapped = 0;
	ctil_pool_for(pool_item, &j, n, n > 1 ? pool_size() : 1);
	if (outer && pool_trapped) {
		/* the thread that trapped wrote the strings before it set 1: wait for that */
		while (__atomic_load_n(&pool_trapped, __ATOMIC_ACQUIRE) != 1)
			;
		pool_trapped = 0;
		ctil_engine_trap(trap_engine, trap_what, trap_where);
	}
}

uint32_t ctil_engine_par_worker(void) { return ctil_pool_self(); }

#else

int ctil_engine_pool_trap(const char *engine, const char *what, const char *where)
{
	(void)engine, (void)what, (void)where;
	return 0;
}

void ctil_engine_par_for(void (*fn)(void *, uint32_t), void *ctx, uint32_t n)
{
	uint32_t i;
	for (i = 0; i < n; i++)
		fn(ctx, i);
}

uint32_t ctil_engine_par_worker(void) { return 0; }

#endif
