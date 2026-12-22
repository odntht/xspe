/* statethreads.c - tests/lower/statethreads.lisp: a save and a load while a guest's thread runs on a host thread */
#define _POSIX_C_SOURCE 200809L
#include <fcntl.h>
#include <stdio.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "unix.h"
#include "setting.h" /* the run's settings: LOAD_STATE set here as the run sets one */

#define THREADS_PATH "statethreads.st"

int32_t CTIL_N(host_sched_start)(uint32_t slot);
void CTIL_N(sched_thread)(uint32_t slot);

static int threads_end; /* 1: the guest's thread may end */

static void threads_sleep(void)
{
	const struct timespec ms = {0, 1000000};
	nanosleep(&ms, NULL);
}

/* the guest's thread: what host_sched_start runs on its host thread */
void CTIL_N(sched_thread)(uint32_t slot)
{
	(void)slot;
	while (!__atomic_load_n(&threads_end, __ATOMIC_ACQUIRE))
		threads_sleep();
}

static long long threads_size(void)
{
	struct stat st;
	return stat(THREADS_PATH, &st) == 0 ? (long long)st.st_size : -1;
}

void CTIL_N(host_test_statethreads)(void)
{
	long long size;
	int i, said, quiet;
	int32_t r;
	CTIL_N(setting_put)("LOAD_STATE", NULL, THREADS_PATH);
	r = CTIL_N(host_state_save)();
	printf("no thread: saved %d, loaded %d\n", r, CTIL_N(host_state_load)());
	size = threads_size();
	printf("a thread started: %d\n", CTIL_N(host_sched_start)(0));
	r = CTIL_N(host_state_save)();
	printf("it runs: saved %d, loaded %d, the file %s\n", r, CTIL_N(host_state_load)(),
	       size > 0 && threads_size() == size ? "as it was" : "changed");
	fflush(stdout);
	/* it ends: asked till it is gone, 20 s at most, without the refusals in between */
	__atomic_store_n(&threads_end, 1, __ATOMIC_RELEASE);
	said = dup(2);
	quiet = open("/dev/null", O_WRONLY);
	dup2(quiet, 2);
	for (i = 0; i < 20000 && (r = CTIL_N(host_state_save)()) == -4; i++)
		threads_sleep();
	dup2(said, 2);
	printf("it ended: saved %d, loaded %d\n", r, CTIL_N(host_state_load)());
}
