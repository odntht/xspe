/* pool_fork.c - regression test for ctil_pool_forget() across fork() (issue #3004).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * A child of fork() has the parent's slots and none of its threads. A slot still in use, a
 * thread counted as asleep or a caller counted as waiting would be the parent's: the child's
 * threads would run the parent's job, or a loop would wait for a thread that is not there.
 */
#if !defined(__FreeBSD__)
#define _POSIX_C_SOURCE 200809L
#endif
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "ctilpool.h"

static volatile int in_child;

static void parent_job(void *ctx, uint32_t i)
{
	uint32_t *hits = (uint32_t *)ctx;
	if (in_child) {
		fprintf(stderr, "pool_fork: child worker ran stale parent job (i=%u)\n", i);
		_exit(2);
	}
	__atomic_fetch_add(&hits[i], 1, __ATOMIC_RELAXED);
}

static void child_job(void *ctx, uint32_t i)
{
	uint32_t *hits = (uint32_t *)ctx;
	__atomic_fetch_add(&hits[i], 1, __ATOMIC_RELAXED);
}

int main(void)
{
	uint32_t hits[64] = {0};
	uint32_t i, round;
	pid_t pid;
	int status = 0;

	if (pthread_atfork(NULL, NULL, ctil_pool_forget) != 0) {
		fprintf(stderr, "pool_fork: pthread_atfork failed\n");
		return 1;
	}

	/* Run a parent pool job, so that a slot has been used and its job is written. */
	ctil_pool_for(parent_job, hits, 32, 4);
	for (i = 0; i < 32; i++) {
		if (hits[i] != 1) {
			fprintf(stderr, "pool_fork: parent hit[%u] = %u\n", i, hits[i]);
			return 1;
		}
	}

	pid = fork();
	if (pid < 0) {
		perror("fork");
		return 1;
	}
	if (pid == 0) {
		in_child = 1;
		alarm(5);
		for (i = 0; i < CTIL_POOL_SLOTS; i++) {
			if (ctil_pool_jobs[i].used != 0 || ctil_pool_jobs[i].word != 0) {
				fprintf(stderr, "pool_fork: ctil_pool_forget left slot %u (used=%u word=%llx)\n", i,
					ctil_pool_jobs[i].used, (unsigned long long)ctil_pool_jobs[i].word);
				_exit(2);
			}
		}
		if (ctil_pool_workers || ctil_pool_open || ctil_pool_sleepers || ctil_pool_waiting) {
			fprintf(stderr, "pool_fork: ctil_pool_forget left workers=%u open=%u sleepers=%u waiting=%u\n",
				ctil_pool_workers, ctil_pool_open, ctil_pool_sleepers, ctil_pool_waiting);
			_exit(2);
		}
		/* Start the child's pool before submitting a child job, so that a job of the
		 * parent's that is still there runs now, and not after child_job. */
		ctil_pool_make(4);
		{
			struct timespec ts = { 0, 20000000L };
			nanosleep(&ts, NULL);
		}
		for (round = 0; round < 8; round++) {
			uint32_t chits[64] = {0};
			ctil_pool_for(child_job, chits, 64, 4);
			for (i = 0; i < 64; i++) {
				if (chits[i] != 1) {
					fprintf(stderr, "pool_fork: round %u child hit[%u] = %u\n",
						round, i, chits[i]);
					_exit(3);
				}
			}
		}
		_exit(0);
	}

	if (waitpid(pid, &status, 0) != pid) {
		perror("waitpid");
		return 1;
	}
	if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
		fprintf(stderr, "pool_fork: child failed (status=0x%x)\n", status);
		return 1;
	}
	return 0;
}
