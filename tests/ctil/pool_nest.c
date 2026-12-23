/* pool_nest.c - loops inside loops on ctil's pool (tools/ctil/resolute/common/ctilpool.h).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 *   claim   a slot's first loop, its job half written while another loop is open: no thread takes from it
 *   deep    loops three deep: each iteration runs once, and its loop is not back before it
 *   slots   more loops open at once than the pool has slots: the rest run in their callers
 *   own     what a thread keeps for its iteration while it waits for a loop inside: no iteration of another
 *           branch runs on it meanwhile
 *   hosts   two threads that are not the pool's, each with loops of its own: a part for each worker, read when
 *           an iteration starts and written when it ends, loses nothing
 *   sleep   a caller that waits for a long iteration takes no CPU time
 *   fresh   all of deep again on new pools (ctil_pool_forget in a child of a fork)
 *
 * pool_nest [NAME...]: those alone. Exit 0: all held.
 */
#if !defined(__FreeBSD__)
#define _DEFAULT_SOURCE
#endif
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static void claimed(void);
#define CTIL_POOL_CLAIMED(s) claimed()
/* the moment between the choice of a slot and the taking from it, stretched: the slot may be another loop's then */
static uint32_t chosen_slow;
#define CTIL_POOL_CHOSEN(s) do { if (__atomic_load_n(&chosen_slow, __ATOMIC_RELAXED)) sched_yield(); } while (0)
#include "ctilpool.h"

#define W 8u

static int bad;
#define CHECK(c, ...) do { if (!(c)) { fprintf(stderr, "pool_nest: " __VA_ARGS__); fputc('\n', stderr); bad = 1; } } while (0)

static void nap(long us)
{
	struct timespec t;
	t.tv_sec = us / 1000000;
	t.tv_nsec = us % 1000000 * 1000;
	nanosleep(&t, NULL);
}

static uint32_t claim_us; /* how long a claimed slot stays half written */
static void claimed(void)
{
	if (claim_us)
		nap((long)claim_us);
}

/* ---- claim ---- */
static uint32_t claim_hits[W][4];
static void claim_leaf(void *ctx, uint32_t i) { __atomic_fetch_add(&((uint32_t *)ctx)[i], 1, __ATOMIC_RELAXED); }
static void claim_outer(void *ctx, uint32_t i)
{
	(void)ctx;
	ctil_pool_for(claim_leaf, claim_hits[i], 4, W);
	CHECK(claim_hits[i][0] + claim_hits[i][1] + claim_hits[i][2] + claim_hits[i][3] == 4, "claim: loop %u is back early", i);
}
static void t_claim(void)
{
	uint32_t i, k;
	claim_us = 2000;
	ctil_pool_for(claim_outer, NULL, W, W); /* the pool's first loops: each slot's first use */
	claim_us = 0;
	for (i = 0; i < W; i++)
		for (k = 0; k < 4; k++)
			CHECK(claim_hits[i][k] == 1, "claim: iteration %u of loop %u ran %u times", k, i, claim_hits[i][k]);
}

/* ---- deep ---- */
#define A 5u
#define B 7u
#define C 9u
static uint32_t deep_hits[A][B][C];
struct at { uint32_t a, b; };
static void deep3(void *ctx, uint32_t i) { struct at *x = ctx; __atomic_fetch_add(&deep_hits[x->a][x->b][i], 1, __ATOMIC_RELAXED); }
static void deep2(void *ctx, uint32_t i)
{
	struct at x;
	uint32_t k;
	x.a = *(uint32_t *)ctx, x.b = i;
	ctil_pool_for(deep3, &x, C, W);
	for (k = 0; k < C; k++)
		CHECK(__atomic_load_n(&deep_hits[x.a][i][k], __ATOMIC_RELAXED) == 1, "deep: %u %u %u is not done once", x.a, i, k);
}
static void deep1(void *ctx, uint32_t i) { (void)ctx; ctil_pool_for(deep2, &i, B, W); }
static void t_deep(void)
{
	uint32_t round;
	for (round = 0; round < 400 && !bad; round++) {
		memset(deep_hits, 0, sizeof deep_hits);
		ctil_pool_for(deep1, NULL, A, W);
	}
}

/* ---- slots ---- */
static uint32_t slots_leaves;
static void slots_item(void *ctx, uint32_t i)
{
	uint32_t depth = *(uint32_t *)ctx + 1;
	(void)i;
	if (depth == 90 || i) {
		__atomic_fetch_add(&slots_leaves, 1, __ATOMIC_RELAXED);
		return;
	}
	ctil_pool_for(slots_item, &depth, 2, W);
}
static void t_slots(void)
{
	uint32_t round, z = 0;
	for (round = 0; round < 50; round++) {
		slots_leaves = 0;
		ctil_pool_for(slots_item, &z, 2, W);
		CHECK(slots_leaves == 90 + 1, "slots: %u leaves of 91", slots_leaves);
	}
}

/* ---- own ---- */
static __thread uint32_t own_branch; /* 1 + the branch whose iteration is in the middle of a loop on this thread */
static void own_leaf(void *ctx, uint32_t i)
{
	uint32_t b = *(uint32_t *)ctx;
	(void)i;
	CHECK(!own_branch || own_branch == b + 1, "own: an iteration of branch %u runs on a thread in the middle of branch %u", b, own_branch - 1);
	nap(b & 1 ? 300 : 20);
}
static void own_mid(void *ctx, uint32_t i) { (void)i; ctil_pool_for(own_leaf, ctx, 6, W); }
static void own_top(void *ctx, uint32_t i)
{
	uint32_t was = own_branch;
	(void)ctx;
	own_branch = i + 1;
	ctil_pool_for(own_mid, &i, 3, W);
	own_branch = was;
}
static void own_rounds(void)
{
	uint32_t round;
	for (round = 0; round < 30 && !bad; round++)
		ctil_pool_for(own_top, NULL, 4, W);
}
static void t_own(void)
{
	own_rounds();
	__atomic_store_n(&chosen_slow, 1u, __ATOMIC_RELAXED);
	own_rounds();
	__atomic_store_n(&chosen_slow, 0u, __ATOMIC_RELAXED);
}

/* ---- hosts ---- */
struct sum { uint64_t red[32]; };
static uint64_t hosts_place[32]; /* what a body keeps under its worker's number, the program's own */
static void hosts_in(void *ctx, uint32_t i)
{
	struct sum *s = ctx;
	uint32_t w = ctil_pool_self();
	uint64_t mine = s->red[w];
	volatile uint32_t k;
	for (k = 0; k < 200; k++)
		;
	s->red[w] = mine + i;
}
static void hosts_out(void *ctx, uint32_t i)
{
	struct sum *s = ctx, in;
	uint32_t w = ctil_pool_self(), k;
	uint64_t mine = s->red[w], sum = 0;
	hosts_place[w] = (uint64_t)(uintptr_t)ctx + i;
	memset(&in, 0, sizeof in);
	ctil_pool_for(hosts_in, &in, 50, W);
	for (k = 0; k < 32; k++)
		sum += in.red[k];
	CHECK(sum == 50 * 49 / 2, "hosts: an inner sum is %llu", (unsigned long long)sum);
	CHECK(hosts_place[w] == (uint64_t)(uintptr_t)ctx + i, "hosts: worker %u's place was another's meanwhile", w);
	s->red[w] = mine + sum;
}
static void *hosts_main(void *arg)
{
	uint32_t round, k;
	(void)arg;
	for (round = 0; round < 300 && !bad; round++) {
		struct sum s;
		uint64_t sum = 0;
		memset(&s, 0, sizeof s);
		ctil_pool_for(hosts_out, &s, 12, W);
		for (k = 0; k < 32; k++)
			sum += s.red[k];
		CHECK(sum == 12 * (50 * 49 / 2), "hosts: a sum is %llu", (unsigned long long)sum);
	}
	return NULL;
}
static void t_hosts(void)
{
	pthread_t t;
	CHECK(!pthread_create(&t, NULL, hosts_main, NULL), "hosts: no thread");
	hosts_main(NULL);
	pthread_join(t, NULL);
}

/* ---- sleep ---- */
static double cpu_s(void)
{
	struct timespec t;
	clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
	return (double)t.tv_sec + (double)t.tv_nsec * 1e-9;
}
static uint32_t sleep_long; /* another thread is in the long iteration */
static void sleep_item(void *ctx, uint32_t i)
{
	uint32_t k;
	(void)ctx, (void)i;
	if (ctil_pool_self() == 0)
		for (k = 0; k < 5000 && !__atomic_load_n(&sleep_long, __ATOMIC_ACQUIRE); k++)
			nap(200);
	else {
		__atomic_store_n(&sleep_long, 1, __ATOMIC_RELEASE);
		nap(400000);
	}
}
static void t_sleep(void)
{
	double t0 = cpu_s();
	ctil_pool_for(sleep_item, NULL, 2, W);
	t0 = cpu_s() - t0;
	CHECK(sleep_long, "sleep: no thread but the caller took an iteration");
	CHECK(t0 < 0.1, "sleep: %.3f s of CPU for a loop that waits 0.4 s", t0);
}

/* ---- fresh ---- */
static void t_fresh(void)
{
	uint32_t round;
	for (round = 0; round < 60 && !bad; round++) {
		int st = 0;
		pid_t p = fork();
		if (p == 0) {
			alarm(20);
			memset(claim_hits, 0, sizeof claim_hits);
			memset(deep_hits, 0, sizeof deep_hits);
			claim_us = round & 1 ? 50 : 0;
			ctil_pool_for(claim_outer, NULL, W, W);
			ctil_pool_for(deep1, NULL, A, W);
			_exit(bad);
		}
		CHECK(p > 0 && waitpid(p, &st, 0) == p && WIFEXITED(st) && WEXITSTATUS(st) == 0, "fresh: child %u ended with 0x%x", round, st);
	}
}

int main(int argc, char **argv)
{
	static const struct { const char *name; void (*fn)(void); } t[] = {
		{"claim", t_claim}, {"deep", t_deep}, {"slots", t_slots}, {"own", t_own}, {"hosts", t_hosts}, {"sleep", t_sleep}, {"fresh", t_fresh}};
	size_t i;
	int k;
	pthread_atfork(NULL, NULL, ctil_pool_forget);
	for (i = 0; i < sizeof t / sizeof *t; i++) {
		int run = argc < 2;
		for (k = 1; k < argc; k++)
			run |= !strcmp(argv[k], t[i].name);
		if (!run)
			continue;
		bad = 0;
		t[i].fn();
		printf("%s %s\n", bad ? "FAIL" : "ok", t[i].name);
		fflush(stdout);
		if (bad)
			return 1;
	}
	return 0;
}
