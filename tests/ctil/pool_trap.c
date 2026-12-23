/* pool_trap.c - a trap in a loop inside a loop on the engines' threads (tools/btil/src/pool.c).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The trap ends its iteration. No iteration starts after it, each one that started ends, and the outermost loop's
 * caller, and it alone, signals the first trap, once, when every thread is back. The next loop runs as if nothing was.
 */
#include "pool.c" /* first: it names the POSIX that it needs */

#include <stdio.h>
#include <string.h>

static jmp_buf back;
static int signals;
static char said[64];
int ctil_worker_share(void) { return 1; }
void ctil_engine_trap(const char *engine, const char *what, const char *where)
{
	ctil_engine_pool_trap(engine, what, where); /* does not come back from an iteration, as engine.c's */
	signals++;
	snprintf(said, sizeof said, "%s %s %s", engine, what, where);
	longjmp(back, 1);
}

static uint32_t begun, ended, trap_at, after;
static void inner(void *ctx, uint32_t i)
{
	uint32_t k = *(uint32_t *)ctx * 100 + i;
	volatile uint32_t spin;
	__atomic_fetch_add(&begun, 1, __ATOMIC_RELAXED);
	for (spin = 0; spin < 500; spin++)
		;
	if (k == trap_at) {
		__atomic_fetch_add(&ended, 1, __ATOMIC_RELAXED);
		ctil_engine_trap("E", "what", "where");
		__atomic_fetch_add(&after, 1, __ATOMIC_RELAXED); /* never */
	}
	__atomic_fetch_add(&ended, 1, __ATOMIC_RELAXED);
}
static void outer(void *ctx, uint32_t i)
{
	(void)ctx;
	ctil_engine_par_for(inner, &i, 40);
}

int main(void)
{
	volatile uint32_t round;
	for (round = 0; round < 500; round++) {
		begun = ended = after = 0;
		signals = 0;
		trap_at = round & 1 ? 100 * (round % 9) + round % 40 : 100000;
		if (setjmp(back) == 0)
			ctil_engine_par_for(outer, NULL, 9);
		if (begun != ended || after || signals != (int)(round & 1) || (!(round & 1) && begun != 9 * 40)) {
			fprintf(stderr, "pool_trap: round %u: %u begun, %u ended, %u past the trap, %d signals\n", round, begun, ended, after, signals);
			return 1;
		}
		if ((round & 1) && strcmp(said, "E what where")) {
			fprintf(stderr, "pool_trap: the trap said %s\n", said);
			return 1;
		}
	}
	return 0;
}
