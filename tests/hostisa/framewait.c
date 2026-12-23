/* framewait.c - the kit's frame wait (tools/ctil/resolute/unix/framewait.h) in the wait host the build gives it
 * (CTIL_WAIT_IO_URING, CTIL_WAIT_EPOLL, CTIL_WAIT_KEVENT, CTIL_WAIT_SELECT, CTIL_WAIT_POLL), with a table of its own
 * (framekit.h: the table on, a frame's start the virtual clock's due time).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each check is a line, "ok" or "FAIL", and the program exits 1 when one failed:
 *   - the table drives the run (host_frame_on), a pipe's read end watched (frame_watch_fd, given before it opened);
 *   - 200 frames due 4.7 ms apart: none starts before its due time (the microsecond clock's 2 us aside), the
 *     lateness's median under 2 ms (a loose bound: the machine may be loaded), median and p99 said;
 *   - 20 frames due 20 ms apart, the pipe written by another thread 2 ms in: the back ends' poll (frame_on_wake)
 *     reads the byte, its median latency from the write under 2 ms, and the frame still starts at its due time;
 *   - 20 frames due 20 ms apart, each with a file of its own that is watched once (host_dev_watch), as a GPU batch's
 *     sync file is: the kit's look (present_look) runs within 2 ms of its end (median), a file that stays readable
 *     does not keep waking the wait, and its place is free for the next one; a file no longer watched before it is
 *     closed wakes nothing, and more files at once than there are places are refused;
 *   - io_uring: an fd that is not open, watched: its poll fails, is said and left out (no spin: at most 3 kernel
 *     waits for the frame), and the pipe still wakes the wait;
 *   - io_uring: under a seccomp filter that refuses io_uring_setup with EPERM (a child of its own), the run refuses
 *     the build's wait host by name, says the table off and pace-wait, and host_frame_on gives 0.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#if defined(__linux__)
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#endif

/* what unix.c gives framewait.h: the names (common/ctilrt.h's, the test's prefix), the run's real clock */
#define CTIL_N(name) t_##name
#define CTIL_ENV(name) "KIT_" name
uint64_t t_host_real_usec(void);
/* the settings the run was given (common/setting.h's read): none, so the table is on, its phase automatic, no
 * statistics */
static const char *t_setting(const char *name)
{
	(void)name;
	return NULL;
}

#include "framewait.h"

uint64_t t_host_real_usec(void)
{
	static uint64_t start;
	struct timespec ts;
	uint64_t us;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	us = (uint64_t)ts.tv_sec * 1000000u + (uint64_t)ts.tv_nsec / 1000u;
	if (!start)
		start = us - 1;
	return us - start;
}

#ifdef CTIL_WAIT_IO_URING
#define FW_HOST "io_uring"
#elif defined(CTIL_WAIT_EPOLL)
#define FW_HOST "epoll"
#elif defined(CTIL_WAIT_KEVENT)
#define FW_HOST "kevent"
#elif defined(CTIL_WAIT_SELECT)
#define FW_HOST "select"
#else
#define FW_HOST "poll"
#endif

static int failed;

static void check(const char *what, int ok, const char *detail)
{
	printf("%s %s: %s\n", ok ? "ok" : "FAIL", what, detail);
	if (!ok)
		failed = 1;
}

static int cmp(const void *a, const void *b)
{
	uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
	return x < y ? -1 : x > y;
}

static int pfd[2];
static volatile uint64_t wrote_at, read_at;

/* the back ends' poll: the byte read, its time kept */
static void drain(void)
{
	char c;
	while (read(pfd[0], &c, 1) == 1)
		if (!read_at && wrote_at)
			read_at = hf_now();
}

/* the kit's look at what its GPU has done: what the wait calls at each wake */
static volatile uint64_t look_at;
static int once_fd = -1;
void t_present_look(void)
{
	/* the file is asked, as the presenter does it, and not read: it stays readable */
	struct pollfd p = { once_fd, POLLIN, 0 };
	if (once_fd >= 0 && !look_at && poll(&p, 1, 0) == 1)
		look_at = hf_now();
}

static int once_w;
static void *ender(void *a)
{
	struct timespec ts = { 0, 2000000 };
	(void)a;
	nanosleep(&ts, NULL);
	wrote_at = hf_now();
	if (write(once_w, "x", 1) != 1)
		abort();
	return NULL;
}

static void *writer(void *a)
{
	struct timespec ts = { 0, 2000000 };
	(void)a;
	nanosleep(&ts, NULL);
	wrote_at = hf_now();
	if (write(pfd[1], "x", 1) != 1)
		abort();
	return NULL;
}

/* a frame due US microseconds from now, waited for -> its start less its due time, ns (the run's real clock counts
   microseconds: within 2 us of it is on time) */
static int64_t frame_after(uint64_t us)
{
	uint64_t real = t_host_real_usec(), due = hf_now() + us * 1000u;
	t_host_frame_wait(real + us);
	return (int64_t)(hf_now() - due);
}

#define EARLY(d) ((d) < -2000)

#if defined(CTIL_WAIT_IO_URING)
/* a child whose io_uring_setup the kernel refuses (EPERM), as a container's seccomp filter does: what it says */
static void refused(void)
{
#if defined(__x86_64__)
#define FW_ARCH AUDIT_ARCH_X86_64
#elif defined(__aarch64__)
#define FW_ARCH AUDIT_ARCH_AARCH64
#elif defined(__riscv) && __riscv_xlen == 64
#define FW_ARCH AUDIT_ARCH_RISCV64
#endif
#ifdef FW_ARCH
	struct sock_filter f[] = {
		BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, arch)),
		BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, FW_ARCH, 1, 0),
		BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
		BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
		BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_io_uring_setup, 0, 1),
		BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM),
		BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
	};
	struct sock_fprog prog = { (unsigned short)(sizeof f / sizeof f[0]), f };
	int err[2], status = 0;
	char buf[1024];
	ssize_t n, got = 0;
	pid_t pid;
	if (pipe(err) != 0) {
		check("refused: a pipe", 0, strerror(errno));
		return;
	}
	pid = fork();
	if (pid == 0) {
		dup2(err[1], 2);
		close(err[0]);
		if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 || prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &prog) != 0) {
			fprintf(stderr, "seccomp: %s\n", strerror(errno));
			_exit(3);
		}
		/* the table refused: host_frame_on 0, and the frame's wait returns at once */
		_exit(t_host_frame_on() == 0 && t_host_frame_wait(t_host_real_usec() + 100000u) == 0 ? 0 : 2);
	}
	close(err[1]);
	while (got < (ssize_t)sizeof buf - 1 && (n = read(err[0], buf + got, sizeof buf - 1 - (size_t)got)) > 0)
		got += n;
	buf[got] = 0;
	close(err[0]);
	waitpid(pid, &status, 0);
	printf("refused: the child said: %s", buf);
	check("refused: the table off, host_frame_on 0", WIFEXITED(status) && WEXITSTATUS(status) == 0,
	      WIFEXITED(status) ? (WEXITSTATUS(status) == 3 ? "seccomp refused" : "exited") : "killed");
	check("refused: names the wait host, the step and the errno",
	      strstr(buf, "XSPE_WAIT_HOST is io_uring, and this host refuses io_uring_setup (-1, ") != NULL, buf);
	check("refused: names what the run does instead",
	      strstr(buf, "the frame table off, the run loop keeps pace-wait") != NULL, buf);
#else
	printf("refused: skipped (no seccomp architecture written for this CPU)\n");
#endif
}
#endif

int main(void)
{
	enum { LATE = 200, WAKES = 20 };
	static uint64_t late[LATE], wake[WAKES];
	char line[256];
	uint64_t i, early = 0, waits0;
	int k;
	setvbuf(stdout, NULL, _IONBF, 0);
	printf("wait host: %s\n", FW_HOST);
#if defined(CTIL_WAIT_IO_URING)
	/* first, before this process opens its table: a child inherits none of it */
	refused();
#endif
	if (pipe(pfd) != 0 || fcntl(pfd[0], F_SETFL, O_NONBLOCK) != 0) {
		perror("pipe");
		return 1;
	}
	t_frame_watch_fd(pfd[0]);
	t_frame_on_wake(drain);
	check("the table drives the run", t_host_frame_on() == 1, FW_HOST);

	/* the deadline waits */
	waits0 = HF.wakes;
	for (i = 0; i < LATE; i++) {
		int64_t d = frame_after(4700u);
		early += EARLY(d);
		late[i] = d > 0 ? (uint64_t)d : 0;
	}
	qsort(late, LATE, sizeof late[0], cmp);
	snprintf(line, sizeof line, "median %llu ns, p99 %llu ns, %llu early, %.2f kernel waits a frame",
	         (unsigned long long)late[LATE / 2], (unsigned long long)late[(LATE * 99) / 100],
	         (unsigned long long)early, (double)(HF.wakes - waits0) / LATE);
	check("no frame starts before its due time", early == 0, line);
	check("the lateness's median under 2 ms", late[LATE / 2] < 2000000u, line);

	/* the wakes by the watched fd */
	early = 0;
	for (k = 0; k < WAKES; k++) {
		pthread_t th;
		wrote_at = read_at = 0;
		pthread_create(&th, NULL, writer, NULL);
		early += EARLY(frame_after(20000u));
		pthread_join(th, NULL);
		wake[k] = read_at && read_at >= wrote_at ? read_at - wrote_at : UINT64_MAX;
	}
	qsort(wake, WAKES, sizeof wake[0], cmp);
	snprintf(line, sizeof line, "median %llu ns, slowest %llu ns, %llu frames early", (unsigned long long)wake[WAKES / 2],
	         (unsigned long long)wake[WAKES - 1], (unsigned long long)early);
	check("a write to the watched fd wakes the wait, its median latency under 2 ms", wake[WAKES / 2] < 2000000u, line);
	check("a wake does not start the frame before its due time", early == 0, line);

	/* files watched once */
	{
		uint64_t most = 0, refused_n = 0, taken = 0;
		int f[2], fds[16][2];
		early = 0;
		for (k = 0; k < WAKES; k++) {
			pthread_t th;
			if (pipe(f) != 0)
				return 1;
			once_fd = f[0];
			once_w = f[1];
			wrote_at = look_at = 0;
			taken += t_host_dev_watch(f[0]);
			waits0 = HF.wakes;
			pthread_create(&th, NULL, ender, NULL);
			early += EARLY(frame_after(20000u));
			pthread_join(th, NULL);
			if (HF.wakes - waits0 > most)
				most = HF.wakes - waits0;
			wake[k] = look_at && look_at >= wrote_at ? look_at - wrote_at : UINT64_MAX;
			t_host_dev_unwatch(f[0]);
			once_fd = -1;
			close(f[0]);
			close(f[1]);
		}
		qsort(wake, WAKES, sizeof wake[0], cmp);
		snprintf(line, sizeof line, "%llu of %d taken, median %llu ns, slowest %llu ns, at most %llu kernel waits a frame, "
		         "%llu frames early", (unsigned long long)taken, WAKES, (unsigned long long)wake[WAKES / 2],
		         (unsigned long long)wake[WAKES - 1], (unsigned long long)most, (unsigned long long)early);
		check("a file watched once: the look within 2 ms of its end", taken == WAKES && wake[WAKES / 2] < 2000000u, line);
		check("a file that stays readable wakes once, and no frame is early", most <= 20 && early == 0, line);
		/* watched, then not: its end wakes nothing */
		if (pipe(f) != 0)
			return 1;
		once_fd = f[0];
		look_at = 0;
		taken = t_host_dev_watch(f[0]);
		frame_after(1000u); /* io_uring has its poll in flight now */
		t_host_dev_unwatch(f[0]);
		if (write(f[1], "x", 1) != 1)
			return 1;
		look_at = 0;
		once_fd = -1;
		waits0 = HF.wakes;
		early = EARLY(frame_after(20000u));
		snprintf(line, sizeof line, "taken %llu, %llu kernel waits", (unsigned long long)taken, (unsigned long long)(HF.wakes - waits0));
		check("a file no longer watched: no spin, the frame not early", taken == 1 && HF.wakes - waits0 <= 20 && !early, line);
		close(f[0]);
		close(f[1]);
		/* more than there are places */
		taken = 0;
		for (k = 0; k < 16; k++) {
			if (pipe(fds[k]) != 0)
				return 1;
			if (t_host_dev_watch(fds[k][0]))
				taken++;
			else
				refused_n++;
		}
		for (k = 0; k < 16; k++) {
			t_host_dev_unwatch(fds[k][0]);
			close(fds[k][0]);
			close(fds[k][1]);
		}
		if (pipe(f) != 0)
			return 1;
		snprintf(line, sizeof line, "%llu taken, %llu refused", (unsigned long long)taken, (unsigned long long)refused_n);
		check("sixteen at once: the places are taken, the rest refused, and all are free again",
		      taken >= 6 && taken <= 8 && refused_n == 16 - taken && t_host_dev_watch(f[0]) == 1, line);
		t_host_dev_unwatch(f[0]);
		close(f[0]);
		close(f[1]);
	}

#if defined(CTIL_WAIT_IO_URING)
	{
		/* an fd that is not open: its POLL_ADD completes with -EBADF, said once, left out */
		int bad[2];
		int64_t d;
		pthread_t th;
		if (pipe(bad) != 0)
			return 1;
		close(bad[0]);
		close(bad[1]);
		t_frame_watch_fd(bad[0]);
		waits0 = HF.wakes;
		d = frame_after(10000u);
		snprintf(line, sizeof line, "%llu kernel waits, started %lld ns after its due time, failed mask %#x",
		         (unsigned long long)(HF.wakes - waits0), (long long)d, (unsigned)hf_failed);
		check("an fd not open: left out, no spin, the frame not early",
		      HF.wakes - waits0 <= 3 && !EARLY(d) && (hf_failed & 2u), line);
		wrote_at = read_at = 0;
		pthread_create(&th, NULL, writer, NULL);
		frame_after(20000u);
		pthread_join(th, NULL);
		check("the pipe still wakes the wait", read_at != 0 && read_at >= wrote_at, FW_HOST);
	}
#endif
	return failed;
}
