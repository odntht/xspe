/* worker.c - worker processes, so that a long search at build time runs on all cores.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The evaluator keeps its state in globals with no locks (eval.c, lower.c, egraph.c, the heap), so the
 * work goes to copies of the process, not to threads. src/core/worker.lisp (WORKER-MAP) starts the workers
 * after the setup:
 *
 *   (%WORKER-COUNT)         the workers ctil may start: ctil --workers (1 when it is not set), and 0 where
 *                           there is neither fork nor Win32 worker spawning (MS-DOS) and inside a worker
 *                           (a map inside a map runs in the worker itself)
 *   (%WORKER-FORK N ITEMS)  starts N workers for the items 0 to ITEMS-1; returns NIL in ctil, and K (0 to
 *                           N-1) in the worker K
 *   (%WORKER-NEXT [LIMIT])  in a worker: the next item that no worker took yet, or NIL when there is none.
 *                           The items wait in one pipe that all the workers read, so a worker that ends
 *                           an item early takes the next one. LIMIT (seconds, 0 or none: no limit): the
 *                           item fails, as an error in it does, when it runs past LIMIT seconds by the
 *                           clock (SIGALRM; not on Win32, where an item has no limit). When ctil itself ends, the system ends
 *                           each worker at once (SIGKILL: Linux's PR_SET_PDEATHSIG, FreeBSD's
 *                           PROC_PDEATHSIG_CTL), whatever it was doing; where it cannot (macOS) the
 *                           worker takes no item after: it says so on stderr and ends (status 3)
 *   (%WORKER-DONE STRING)   in a worker: writes STRING to its pipe and ends the worker (status 0)
 *   (%WORKER-RESULTS [ON])  in ctil: reads each worker's pipe to its end and waits for it; returns
 *                           ((status item . text) ...) in worker order. Status 0: TEXT is what the worker
 *                           sent. A number other than 0: the worker failed, with that exit status (an
 *                           error sends its message as TEXT and exits with 1), or minus the signal that
 *                           stopped it; ITEM is the item it was on (NIL: none). NIL: ctil stopped the
 *                           worker, because another worker failed. ON true: a worker that fails stops no
 *                           other, which take the items left (WORKER-MAP's :failed).
 *   (%WORKER-RUN-ERRORS ON) while ON is true an error in this worker is not its item's but the run's: it exits
 *                           with 4 in place of 1, and WORKER-MAP stops there though it was given :failed
 *                           (WITH-RUN-ERRORS). Returns what it was; each item starts with it off
 *
 * An error in a worker comes to main.c's handler, which calls worker_fail: the item and the message go to
 * the pipe (the item's number, a newline, the message), not to the terminal, and the worker ends.
 */
/* fork, pipe, poll, kill: ctil is C99. Not on FreeBSD: there _POSIX_C_SOURCE hides the BSD types (u_int) that
   sys/procctl.h needs, and the default environment has all of POSIX 2008 */
#if !defined(__FreeBSD__)
#define _POSIX_C_SOURCE 200809L
#endif
#include "gpudisp.h"
#include "lisp.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if (defined(__unix__) || defined(__APPLE__)) && !defined(__DJGPP__) && !defined(__MSDOS__)
#define CTIL_HAVE_FORK 1
#define CTIL_HAVE_WORKERS 1
#include <poll.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#if defined(__linux__)
#include <sys/prctl.h>
#elif defined(__FreeBSD__)
#include <sys/procctl.h>
#endif
#elif defined(_WIN32) && !defined(__xspe_cc__)
#define CTIL_HAVE_WIN32 1
#define CTIL_HAVE_WORKERS 1
#define WIN32_LEAN_AND_MEAN
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <windows.h>
#endif

#define DEF(name) static L name(L args, L form)

static int run_errors; /* in a worker: an error now is the run's, not its item's (%WORKER-RUN-ERRORS) */
#define CTIL_MAX_WORKERS 256

#ifdef CTIL_HAVE_FORK
static int worker_fd = -1;          /* in a worker: the write end of its pipe */
static int worker_jobs = -1;        /* in a worker: the read end of the items' pipe */
static long worker_item = -1;       /* in a worker: the item under way (-1: none) */
static pid_t worker_ctil;           /* in a worker: the ctil that started it */
static pid_t worker_pid[CTIL_MAX_WORKERS];
static int worker_in[CTIL_MAX_WORKERS]; /* in ctil: the read end of each worker's pipe */
static int workers;                 /* in ctil: how many run */
static int worker_share = 1;        /* in a worker: how many were started with it (pool.c's size) */
#elif defined(CTIL_HAVE_WIN32)
static int win_argc;
static char **win_argv;
static long win_seq;                /* %worker-fork calls reached in this process */
static long win_target_seq;         /* > 0 in a worker child: target %worker-fork call */
static long win_id;
static int win_in_map;              /* 1 once worker child entered target_seq's worker-run */
static int win_saved_out = -1;
static int win_saved_err = -1;
static HANDLE win_jobs_h = INVALID_HANDLE_VALUE;
static HANDLE win_out_h = INVALID_HANDLE_VALUE;
static HANDLE win_parent_h = INVALID_HANDLE_VALUE;
static long win_parent_pid;
static long worker_item = -1;
static HANDLE win_job;
static HANDLE win_proc[CTIL_MAX_WORKERS];
static HANDLE win_in[CTIL_MAX_WORKERS];
static int workers;
static int win_share = 1;           /* in a worker: how many were started with it (pool.c's size) */
static char win_hist_path[MAX_PATH];
static char win_cache_path[MAX_PATH];
static char win_notes_path[MAX_PATH];
static FILE *win_hist_f;
static FILE *win_cache_f;
static FILE *win_cache_log;
static int win_atexit_set;
#endif

/* A Win32 worker is ctil started again with its state first, before the mode: --win-worker
 * SEQ,ID,JOBS,OUT,PARENT,PPID,SHARE (the map's step, the worker's number, the handles of the items'
 * pipe, of its own pipe and of ctil, ctil's process id, and how many workers share the CPUs), then
 * --win-worker-hist, --win-worker-cache and --win-worker-notes PATH (each may be empty). worker_boot
 * takes them out of ARGV */
#ifdef CTIL_HAVE_WIN32
static const char *win_boot_arg(int *argc, char **argv, const char *name)
{
	int i;
	for (i = 1; i + 1 < *argc; i++)
		if (!strcmp(argv[i], name)) {
			const char *v = argv[i + 1];
			int k;
			for (k = i; k + 2 <= *argc; k++)
				argv[k] = argv[k + 2];
			*argc -= 2;
			return v;
		}
	return NULL;
}
#endif

void worker_boot(int *argc, char **argv)
{
#ifdef CTIL_HAVE_WIN32
	const char *state = win_boot_arg(argc, argv, "--win-worker");
	const char *hist = win_boot_arg(argc, argv, "--win-worker-hist");
	const char *cpath = win_boot_arg(argc, argv, "--win-worker-cache");
	const char *npath = win_boot_arg(argc, argv, "--win-worker-notes");
	unsigned long long jobs = 0, out = 0, parent = 0;
	long seq = 0, id = 0, ppid = 0, share = 0;
	int nul;
	{
		char **copy = malloc((size_t)(*argc + 1) * sizeof *copy);
		if (copy) {
			memcpy(copy, argv, (size_t)(*argc + 1) * sizeof *copy);
			win_argc = *argc;
			win_argv = copy;
		} else {
			win_argc = *argc;
			win_argv = argv;
		}
	}
	if (!state)
		return;
	if (sscanf(state, "%ld,%ld,%llu,%llu,%llu,%ld,%ld", &seq, &id, &jobs, &out, &parent, &ppid, &share) != 7 ||
	    seq <= 0 || share < 1 || share > CTIL_MAX_WORKERS) {
		fprintf(stderr, "ctil: --win-worker %s is not SEQ,ID,JOBS,OUT,PARENT,PPID,SHARE\n", state);
		_exit(2);
	}
	win_target_seq = seq;
	win_id = id;
	win_jobs_h = (HANDLE)(uintptr_t)jobs;
	win_out_h = (HANDLE)(uintptr_t)out;
	win_parent_h = (HANDLE)(uintptr_t)parent;
	win_parent_pid = ppid;
	win_share = (int)share;
	if (hist && *hist && win_target_seq > 1) {
		win_hist_f = fopen(hist, "rb");
		if (!win_hist_f) {
			fprintf(stderr, "ctil: worker cannot open %s\n", hist);
			_exit(2);
		}
	}
	if (cpath && *cpath) {
		win_cache_f = fopen(cpath, "rb");
		if (!win_cache_f) {
			fprintf(stderr, "ctil: worker cannot open %s\n", cpath);
			_exit(2);
		}
	}
	if (npath && *npath)
		snprintf(win_notes_path, sizeof win_notes_path, "%s", npath);
	fflush(stdout);
	fflush(stderr);
	win_saved_out = _dup(1);
	win_saved_err = _dup(2);
	nul = _open("nul", _O_WRONLY);
	if (nul >= 0) {
		if (win_saved_out >= 0)
			_dup2(nul, 1);
		if (win_saved_err >= 0)
			_dup2(nul, 2);
		_close(nul);
	}
#else
	(void)argc, (void)argv;
#endif
}

int worker_is_child(void)
{
#ifdef CTIL_HAVE_WIN32
	return win_target_seq > 0;
#else
	return 0;
#endif
}

int worker_in_replay(void)
{
#ifdef CTIL_HAVE_WIN32
	return win_target_seq > 0 && !win_in_map;
#else
	return 0;
#endif
}

int worker_replay_cache_read(unsigned char **out, size_t *n)
{
#ifdef CTIL_HAVE_WIN32
	uint8_t hit = 0;
	uint64_t len = 0;
	unsigned char *buf = NULL;
	if (!worker_in_replay() || !win_cache_f)
		return 0;
	if (fread(&hit, sizeof hit, 1, win_cache_f) != 1 || fread(&len, sizeof len, 1, win_cache_f) != 1)
		return 0;
	if (hit) {
		buf = malloc((size_t)len + 1);
		if (!buf || (len && fread(buf, 1, (size_t)len, win_cache_f) != (size_t)len)) {
			free(buf);
			return 0;
		}
	}
	*out = buf;
	*n = (size_t)len;
	return 1;
#else
	(void)out, (void)n;
	return 0;
#endif
}

#ifdef CTIL_HAVE_WIN32
static void win_cleanup_hist(void);
#endif

void worker_record_cache_read(const unsigned char *p, size_t n)
{
#ifdef CTIL_HAVE_WIN32
	uint8_t hit;
	uint64_t len;
	if (win_target_seq > 0)
		return;
	if (ctil_opt.workers <= 1)
		return;
	if (!win_cache_log) {
		char tmp[MAX_PATH];
		DWORD dlen = GetTempPathA(sizeof tmp, tmp);
		if (!dlen || dlen >= sizeof tmp)
			return;
		snprintf(win_cache_path, sizeof win_cache_path, "%sctil_wc_%ld.bin", tmp, (long)_getpid());
		_unlink(win_cache_path);
		win_cache_log = fopen(win_cache_path, "wb");
		if (!win_cache_log)
			return;
		if (!win_atexit_set) {
			atexit(win_cleanup_hist);
			win_atexit_set = 1;
		}
	}
	hit = p ? 1 : 0;
	len = p ? (uint64_t)n : 0;
	fwrite(&hit, sizeof hit, 1, win_cache_log);
	fwrite(&len, sizeof len, 1, win_cache_log);
	if (p && n)
		fwrite(p, 1, n, win_cache_log);
#else
	(void)p, (void)n;
#endif
}

/* the processes that share the CPUs with this one, for the size of ctil's pool (pool.c): the workers
 * started together, in a worker; 1 in ctil, which waits while they run */
int ctil_worker_share(void)
{
#ifdef CTIL_HAVE_FORK
	if (worker_fd >= 0)
		return worker_share;
#elif defined(CTIL_HAVE_WIN32)
	if (win_target_seq > 0)
		return win_share;
#endif
	return 1;
}

DEF(p_worker_count)
{
	long n = ctil_opt.workers; /* --workers N (main.c's take_options) */
	(void)args;
#ifdef CTIL_HAVE_FORK
	if (worker_fd >= 0)
		return mk_int64(0); /* in a worker: a map inside the map runs in the worker itself */
#elif defined(CTIL_HAVE_WIN32)
	if (win_in_map)
		return mk_int64(0);
#endif
	if (n < 1 || n > CTIL_MAX_WORKERS)
		ctil_error(form, "--workers %ld is not a count of workers from 1 to %d", n, CTIL_MAX_WORKERS);
#ifdef CTIL_HAVE_WORKERS
	return mk_int64(n);
#else
	return mk_int64(0);
#endif
}

#ifdef CTIL_HAVE_WORKERS

static long count_arg(L a, long lo, long hi, const char *what, L form)
{
	if (!INTP(a) || !iv_fits_i64(INT_IV(a)) || iv_to_i64(INT_IV(a)) < lo || iv_to_i64(INT_IV(a)) > hi)
		ctil_error(form, "%%worker-fork: %s from %ld to %ld", what, lo, hi);
	return (long)iv_to_i64(INT_IV(a));
}

/* a failed worker's text: its item (a number, -1 for none), a newline, its message */
static L failure(int status, const char *p, size_t n)
{
	const char *nl = memchr(p, '\n', n);
	long item = -1;
	if (nl && (status == 1 || status == 4)) {
		item = strtol(p, NULL, 10);
		n -= (size_t)(nl + 1 - p);
		p = nl + 1;
	}
	return cons(mk_int64(status), cons(item >= 0 ? mk_int64(item) : NIL, mk_str(p, n)));
}

#endif

#ifdef CTIL_HAVE_FORK

static int write_all(int fd, const char *p, size_t n)
{
	while (n) {
		ssize_t k = write(fd, p, n);
		if (k < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		p += k;
		n -= (size_t)k;
	}
	return 0;
}

static void worker_end(const char *text, int status)
{
	int bad;
	prof_child_end();
	bad = write_all(worker_fd, text, strlen(text));
	close(worker_fd);
	fflush(stdout);
	fflush(stderr);
	ctil_gpu_stats_say();
	_exit(bad ? 2 : status);
}

void worker_fail(const char *msg)
{
	char head[32];
	if (worker_fd < 0)
		return;
	snprintf(head, sizeof head, "%ld\n", worker_item);
	if (write_all(worker_fd, head, strlen(head)) < 0)
		_exit(2);
	worker_end(msg, run_errors ? 4 : 1);
}

/* SIGALRM in a worker: the item under way ran past %WORKER-NEXT's limit. Its failure as worker_fail
 * writes it, with only what a signal handler may call (write, _exit) */
static long worker_limit;           /* in a worker: the limit of the item under way, seconds (0: none) */

static void worker_alarm(int sig)
{
	char b[160], d[24];
	size_t n = 0, k = 0;
	unsigned long v;
	const char *m1 = "the item ran past its time limit of ", *m2 = " s (WORKER-MAP's :limit)";
	(void)sig;
	v = worker_item < 0 ? 0 : (unsigned long)worker_item;
	do
		d[k++] = (char)('0' + v % 10);
	while ((v /= 10) && k < sizeof d);
	while (k)
		b[n++] = d[--k];
	b[n++] = '\n';
	while (*m1)
		b[n++] = *m1++;
	v = (unsigned long)worker_limit;
	do
		d[k++] = (char)('0' + v % 10);
	while ((v /= 10) && k < sizeof d);
	while (k)
		b[n++] = d[--k];
	while (*m2)
		b[n++] = *m2++;
	(void)write_all(worker_fd, b, n);
	_exit(1);
}

static int wait_for(pid_t pid)
{
	int st;
	while (waitpid(pid, &st, 0) < 0)
		if (errno != EINTR)
			return 127;
	return WIFEXITED(st) ? WEXITSTATUS(st) : WIFSIGNALED(st) ? -WTERMSIG(st) : 127;
}

/* the system ends this worker when its ctil ends, by SIGKILL, so that none is left at work under init (a
 * handler cannot put it off: a program built ahead of time, tools/cbcaot, gives SIGTERM 5 s of grace) ->
 * 0, or the errno of the system's refusal; 0 where the system has no such way (macOS: the worker ends at its
 * next item, p_worker_next) */
static int end_with_ctil(void)
{
#if defined(__linux__)
	return prctl(PR_SET_PDEATHSIG, (unsigned long)SIGKILL, 0UL, 0UL, 0UL) == 0 ? 0 : errno;
#elif defined(__FreeBSD__)
	int sig = SIGKILL;

	return procctl(P_PID, 0, PROC_PDEATHSIG_CTL, &sig) == 0 ? 0 : errno;
#else
	return 0;
#endif
}

/* stop the workers that still run (another worker failed, or a fork failed) */
static void stop_all(void)
{
	int k;
	for (k = 0; k < workers; k++)
		if (worker_pid[k] > 0) {
			kill(worker_pid[k], SIGTERM);
			if (worker_in[k] >= 0)
				close(worker_in[k]);
			wait_for(worker_pid[k]);
			worker_pid[k] = 0;
			worker_in[k] = -1;
		}
	workers = 0;
}

DEF(p_worker_fork)
{
	int n = (int)count_arg(car(args), 1, CTIL_MAX_WORKERS, "a count of workers", form);
	long items = count_arg(car(cdr(args)), 0, 0x7FFFFFFFL, "a count of items", form), i;
	int jobs[2], k;
	pid_t ctil = getpid();
	void (*old_pipe)(int);
	if (worker_fd >= 0 || workers)
		ctil_error(form, "%%worker-fork: workers already run");
	if (pipe(jobs) < 0)
		ctil_error(form, "%%worker-fork: no pipe for the items: %s", strerror(errno));
	fflush(stdout); /* else each worker writes ctil's buffered output again */
	fflush(stderr);
	for (k = 0; k < n; k++) {
		int p[2];
		pid_t pid;
		if (pipe(p) < 0) {
			int e = errno;
			close(jobs[0]);
			close(jobs[1]);
			stop_all();
			ctil_error(form, "%%worker-fork: no pipe for worker %d of %d: %s", k + 1, n, strerror(e));
		}
		pid = fork();
		if (pid < 0) {
			int e = errno;
			close(p[0]);
			close(p[1]);
			close(jobs[0]);
			close(jobs[1]);
			stop_all();
			ctil_error(form, "%%worker-fork: cannot start worker %d of %d: %s", k + 1, n, strerror(e));
		}
		if (pid == 0) {
			int j, e = end_with_ctil();
			if (e) {
				fprintf(stderr, "ctil: worker %d of %d cannot be made to end with ctil (pid %ld): %s\n", k + 1,
					n, (long)ctil, strerror(e));
				_exit(2);
			}
			/* ctil ended before the line above: the system would not end this worker */
			if (getppid() != ctil) {
				fprintf(stderr, "ctil: worker %d of %d stops: the ctil that started it (pid %ld) has ended\n",
					k + 1, n, (long)ctil);
				_exit(3);
			}
			for (j = 0; j < k; j++)
				close(worker_in[j]);
			close(p[0]);
			close(jobs[1]);
			workers = 0;
			worker_share = n;
			worker_fd = p[1];
			worker_jobs = jobs[0];
			worker_ctil = ctil;
			prof_child();
			return mk_int64(k);
		}
		close(p[1]);
		worker_pid[k] = pid;
		worker_in[k] = p[0];
		workers = k + 1;
	}
	close(jobs[0]);
	/* the items, 4 bytes each: a write of 4 bytes and a read of 4 bytes are whole (PIPE_BUF). The pipe
	 * holds fewer than all of them when there are many, so this waits while the workers take them; if
	 * every worker ends before, the write fails (EPIPE) and %WORKER-RESULTS says why */
	old_pipe = signal(SIGPIPE, SIG_IGN);
	for (i = 0; i < items; i++) {
		unsigned char b[4];
		b[0] = (unsigned char)(i & 0xFF);
		b[1] = (unsigned char)((i >> 8) & 0xFF);
		b[2] = (unsigned char)((i >> 16) & 0xFF);
		b[3] = (unsigned char)((i >> 24) & 0xFF);
		if (write_all(jobs[1], (const char *)b, 4) < 0)
			break;
	}
	signal(SIGPIPE, old_pipe);
	close(jobs[1]);
	return NIL;
}

DEF(p_worker_next)
{
	unsigned char b[4];
	ssize_t got;
	long limit = args == NIL || car(args) == NIL ? 0 : count_arg(car(args), 0, 0x7FFFFFFFL, "a limit in seconds", form);
	if (worker_jobs < 0)
		ctil_error(form, "%%worker-next outside a worker");
	/* the last item ended in time */
	alarm(0);
	/* ctil has ended (killed, a timeout): nothing reads this worker's results, and the items that
	 * still wait in the pipe would keep every worker at work to the end of the search */
	if (getppid() != worker_ctil) {
		fprintf(stderr, "ctil: a worker stops with items left: the ctil that started it (pid %ld) has ended\n",
			(long)worker_ctil);
		_exit(3);
	}
	do
		got = read(worker_jobs, b, 4);
	while (got < 0 && errno == EINTR);
	if (got == 0) {
		worker_item = -1;
		return NIL;
	}
	if (got != 4)
		ctil_error(form, "%%worker-next: the items' pipe gave %ld bytes", (long)got);
	run_errors = 0;
	worker_item = (long)b[0] | (long)b[1] << 8 | (long)b[2] << 16 | (long)b[3] << 24;
	if (limit > 0) {
		worker_limit = limit;
		signal(SIGALRM, worker_alarm);
		alarm((unsigned)limit);
	}
	return mk_int64(worker_item);
}

DEF(p_worker_done)
{
	L s = car(args);
	char *text;
	if (worker_fd < 0)
		ctil_error(form, "%%worker-done outside a worker");
	if (!STRP(s))
		ctil_error(form, "%%worker-done: a string");
	worker_item = -1;
	text = malloc(STR_N(s) + 1);
	if (!text)
		ctil_error(form, "%%worker-done: out of memory");
	memcpy(text, STR_P(s), STR_N(s));
	text[STR_N(s)] = 0;
	worker_end(text, 0);
	return NIL;
}

DEF(p_worker_results)
{
	char *buf[CTIL_MAX_WORKERS];
	size_t len[CTIL_MAX_WORKERS], cap[CTIL_MAX_WORKERS];
	int status[CTIL_MAX_WORKERS], done[CTIL_MAX_WORKERS];
	int n = workers, open = workers, failed = -1, k, on = args != NIL && car(args) != NIL;
	L out = NIL;
	if (!workers)
		ctil_error(form, "%%worker-results: no workers run");
	for (k = 0; k < n; k++) {
		buf[k] = NULL;
		len[k] = cap[k] = 0;
		status[k] = 0;
		done[k] = 0;
	}
	/* all the pipes at once, so that a worker that fails stops the others at once (not with ON) */
	while (open && failed < 0) {
		struct pollfd fds[CTIL_MAX_WORKERS];
		int who[CTIL_MAX_WORKERS], m = 0, i;
		for (k = 0; k < n; k++)
			if (!done[k]) {
				fds[m].fd = worker_in[k];
				fds[m].events = POLLIN;
				fds[m].revents = 0;
				who[m++] = k;
			}
		if (poll(fds, (nfds_t)m, -1) < 0) {
			int e = errno;
			if (e == EINTR)
				continue;
			stop_all();
			ctil_error(form, "%%worker-results: poll: %s", strerror(e));
		}
		for (i = 0; i < m && failed < 0; i++) {
			ssize_t got;
			k = who[i];
			if (!fds[i].revents)
				continue;
			if (cap[k] - len[k] < 65536) {
				char *grown;
				cap[k] = cap[k] ? cap[k] * 2 : (size_t)1 << 20;
				grown = realloc(buf[k], cap[k]);
				if (!grown) {
					stop_all();
					ctil_error(form, "%%worker-results: out of memory for worker %d's results", k + 1);
				}
				buf[k] = grown;
			}
			got = read(worker_in[k], buf[k] + len[k], cap[k] - len[k]);
			if (got < 0 && errno == EINTR)
				continue;
			if (got > 0) {
				len[k] += (size_t)got;
				continue;
			}
			/* the end of the pipe (or an error on it): the worker has ended */
			close(worker_in[k]);
			worker_in[k] = -1;
			status[k] = wait_for(worker_pid[k]);
			worker_pid[k] = 0;
			done[k] = 1;
			open--;
			if (status[k] != 0 && !on)
				failed = k;
		}
	}
	stop_all();
	for (k = n - 1; k >= 0; k--) {
		const char *p = buf[k] ? buf[k] : "";
		L r = !done[k]       ? cons(NIL, cons(NIL, mk_str("", 0)))
		      : status[k] == 0 ? cons(mk_int64(0), cons(NIL, mk_str(p, len[k])))
				       : failure(status[k], p, len[k]);
		out = cons(r, out);
		free(buf[k]);
	}
	return out;
}

#elif defined(CTIL_HAVE_WIN32)

static void win_restore_streams(void)
{
	fflush(stdout);
	fflush(stderr);
	if (win_saved_out >= 0) {
		_dup2(win_saved_out, 1);
		_close(win_saved_out);
		win_saved_out = -1;
	}
	if (win_saved_err >= 0) {
		_dup2(win_saved_err, 2);
		_close(win_saved_err);
		win_saved_err = -1;
	}
}

static int win_write_all(HANDLE h, const void *data, size_t n)
{
	const unsigned char *p = data;
	while (n) {
		DWORD chunk = n > 0x40000000U ? 0x40000000U : (DWORD)n, wrote = 0;
		if (!WriteFile(h, p, chunk, &wrote, NULL) || wrote == 0)
			return -1;
		p += wrote;
		n -= wrote;
	}
	return 0;
}

static void worker_end(const char *text, int status)
{
	int bad = win_write_all(win_out_h, text, strlen(text));
	CloseHandle(win_out_h);
	if (win_jobs_h != INVALID_HANDLE_VALUE)
		CloseHandle(win_jobs_h);
	if (win_parent_h != INVALID_HANDLE_VALUE)
		CloseHandle(win_parent_h);
	win_out_h = win_jobs_h = win_parent_h = INVALID_HANDLE_VALUE;
	fflush(stdout);
	fflush(stderr);
	_exit(bad ? 2 : status);
}

void worker_fail(const char *msg)
{
	char head[32];
	if (win_target_seq > 0 && !win_in_map) {
		win_restore_streams();
		return;
	}
	if (!win_in_map || win_out_h == INVALID_HANDLE_VALUE)
		return;
	snprintf(head, sizeof head, "%ld\n", worker_item);
	if (win_write_all(win_out_h, head, strlen(head)) < 0)
		_exit(2);
	worker_end(msg, run_errors ? 4 : 1);
}

static void win_stop_all(void)
{
	int k;
	for (k = 0; k < workers; k++) {
		if (win_proc[k]) {
			TerminateProcess(win_proc[k], 1);
			if (win_in[k] != INVALID_HANDLE_VALUE) {
				CloseHandle(win_in[k]);
				win_in[k] = INVALID_HANDLE_VALUE;
			}
			WaitForSingleObject(win_proc[k], INFINITE);
			CloseHandle(win_proc[k]);
			win_proc[k] = NULL;
		}
	}
	workers = 0;
}

static void win_cleanup_hist(void)
{
	if (win_hist_path[0])
		_unlink(win_hist_path);
	if (win_cache_log) {
		fclose(win_cache_log);
		win_cache_log = NULL;
	}
	if (win_cache_path[0])
		_unlink(win_cache_path);
	if (win_job) {
		CloseHandle(win_job);
		win_job = NULL;
	}
}

static void win_ensure_parent_setup(L form)
{
	if (!win_job) {
		JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli;
		win_job = CreateJobObjectA(NULL, NULL);
		if (win_job) {
			memset(&jeli, 0, sizeof jeli);
			jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
			if (!SetInformationJobObject(win_job, JobObjectExtendedLimitInformation, &jeli, sizeof jeli)) {
				CloseHandle(win_job);
				win_job = NULL;
			}
		}
	}
	if (!win_hist_path[0]) {
		char tmp[MAX_PATH];
		DWORD len = GetTempPathA(sizeof tmp, tmp);
		if (!len || len >= sizeof tmp)
			ctil_error(form, "%%worker-fork: no temporary folder");
		snprintf(win_hist_path, sizeof win_hist_path, "%sctil_wh_%ld.bin", tmp, (long)_getpid());
		_unlink(win_hist_path);
		if (!win_atexit_set) {
			atexit(win_cleanup_hist);
			win_atexit_set = 1;
		}
	}
}

/* the command line of a worker: EXE, its own arguments PRE (NPRE of them), then ctil's */
static char *win_build_cmdline(const char *exe, const char *const *pre, int npre)
{
	size_t cap = 256, len = 0;
	char *cmd = malloc(cap);
	int i;
	if (!cmd)
		return NULL;
	for (i = 0; i < win_argc + npre; i++) {
		const char *arg = i == 0 ? exe : i <= npre ? pre[i - 1] : win_argv[i - npre];
		int need = !*arg || strpbrk(arg, " \t\"") != NULL;
		size_t alen = strlen(arg), j;
		size_t worst = len + 1 + 2 * alen + 4;
		if (worst > cap) {
			while (worst > cap)
				cap *= 2;
			char *grown = realloc(cmd, cap);
			if (!grown) {
				free(cmd);
				return NULL;
			}
			cmd = grown;
		}
		if (i > 0)
			cmd[len++] = ' ';
		if (!need) {
			memcpy(cmd + len, arg, alen);
			len += alen;
			continue;
		}
		cmd[len++] = '"';
		for (j = 0; j < alen; j++) {
			size_t bs = 0;
			while (j < alen && arg[j] == '\\') {
				bs++;
				j++;
			}
			if (j == alen) {
				memset(cmd + len, '\\', bs * 2);
				len += bs * 2;
				break;
			}
			if (arg[j] == '"') {
				memset(cmd + len, '\\', bs * 2 + 1);
				len += bs * 2 + 1;
				cmd[len++] = '"';
			} else {
				memset(cmd + len, '\\', bs);
				len += bs;
				cmd[len++] = arg[j];
			}
		}
		cmd[len++] = '"';
	}
	cmd[len] = 0;
	return cmd;
}

DEF(p_worker_fork)
{
	int n = (int)count_arg(car(args), 1, CTIL_MAX_WORKERS, "a count of workers", form);
	long items = count_arg(car(cdr(args)), 0, 0x7FFFFFFFL, "a count of items", form), i;
	SECURITY_ATTRIBUTES sa;
	HANDLE jobs_r = INVALID_HANDLE_VALUE, jobs_w = INVALID_HANDLE_VALUE, parent_h = INVALID_HANDLE_VALUE;
	char exe[MAX_PATH], *cmdline;
	DWORD pipe_sz;
	int k;

	win_seq++;
	if (win_target_seq > 0) {
		if (win_seq < win_target_seq)
			return NIL;
		if (win_seq == win_target_seq) {
			if (win_hist_f) {
				fclose(win_hist_f);
				win_hist_f = NULL;
			}
			if (win_cache_f) {
				fclose(win_cache_f);
				win_cache_f = NULL;
			}
			win_restore_streams();
			if (win_notes_path[0])
				runcache_attach_notes(win_notes_path);
			win_in_map = 1;
			return mk_int64(win_id);
		}
		ctil_error(form, "%%worker-fork: unexpected replay step %ld", win_seq);
	}
	if (workers)
		ctil_error(form, "%%worker-fork: workers already run");
	win_ensure_parent_setup(form);
	if (win_cache_log)
		fflush(win_cache_log);

	memset(&sa, 0, sizeof sa);
	sa.nLength = sizeof sa;
	sa.bInheritHandle = FALSE;
	pipe_sz = items > 16384 ? (items > 0x400000L ? 0x1000000U : (DWORD)items * 4U) : 65536U;
	if (!CreatePipe(&jobs_r, &jobs_w, &sa, pipe_sz) ||
	    !SetHandleInformation(jobs_r, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT)) {
		if (jobs_r != INVALID_HANDLE_VALUE)
			CloseHandle(jobs_r);
		if (jobs_w != INVALID_HANDLE_VALUE)
			CloseHandle(jobs_w);
		ctil_error(form, "%%worker-fork: no pipe for the items");
	}
	if (!DuplicateHandle(GetCurrentProcess(), GetCurrentProcess(), GetCurrentProcess(), &parent_h,
			     SYNCHRONIZE, TRUE, 0)) {
		CloseHandle(jobs_r);
		CloseHandle(jobs_w);
		ctil_error(form, "%%worker-fork: cannot duplicate process handle");
	}
	cmdline = NULL;
	if (!GetModuleFileNameA(NULL, exe, sizeof exe)) {
		CloseHandle(parent_h);
		CloseHandle(jobs_r);
		CloseHandle(jobs_w);
		ctil_error(form, "%%worker-fork: cannot build worker command line");
	}
	fflush(stdout);
	fflush(stderr);
	for (k = 0; k < n; k++) {
		HANDLE p_r = INVALID_HANDLE_VALUE, p_w = INVALID_HANDLE_VALUE;
		STARTUPINFOA si;
		PROCESS_INFORMATION pi;
		char buf[128];
		if (!CreatePipe(&p_r, &p_w, &sa, 65536) ||
		    !SetHandleInformation(p_w, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT)) {
			if (p_r != INVALID_HANDLE_VALUE)
				CloseHandle(p_r);
			if (p_w != INVALID_HANDLE_VALUE)
				CloseHandle(p_w);
			free(cmdline);
			CloseHandle(parent_h);
			CloseHandle(jobs_r);
			CloseHandle(jobs_w);
			win_stop_all();
			ctil_error(form, "%%worker-fork: no pipe for worker %d of %d", k + 1, n);
		}
		{
			const char *pre[8];
			snprintf(buf, sizeof buf, "%ld,%d,%llu,%llu,%llu,%ld,%d", win_seq, k,
				 (unsigned long long)(uintptr_t)jobs_r, (unsigned long long)(uintptr_t)p_w,
				 (unsigned long long)(uintptr_t)parent_h, (long)_getpid(), n);
			pre[0] = "--win-worker", pre[1] = buf;
			pre[2] = "--win-worker-hist", pre[3] = win_hist_path;
			pre[4] = "--win-worker-cache", pre[5] = win_cache_log ? win_cache_path : "";
			pre[6] = "--win-worker-notes", pre[7] = runcache_notes_path() ? runcache_notes_path() : "";
			free(cmdline);
			cmdline = win_build_cmdline(exe, pre, 8);
			if (!cmdline) {
				CloseHandle(p_r);
				CloseHandle(p_w);
				CloseHandle(parent_h);
				CloseHandle(jobs_r);
				CloseHandle(jobs_w);
				win_stop_all();
				ctil_error(form, "%%worker-fork: cannot build the command line of worker %d of %d", k + 1, n);
			}
		}
		memset(&si, 0, sizeof si);
		si.cb = sizeof si;
		memset(&pi, 0, sizeof pi);
		if (!CreateProcessA(exe, cmdline, NULL, NULL, TRUE, CREATE_SUSPENDED, NULL, NULL, &si, &pi)) {
			DWORD err = GetLastError();
			CloseHandle(p_r);
			CloseHandle(p_w);
			free(cmdline);
			CloseHandle(parent_h);
			CloseHandle(jobs_r);
			CloseHandle(jobs_w);
			win_stop_all();
			ctil_error(form, "%%worker-fork: cannot start worker %d of %d (error %lu)", k + 1, n,
				   (unsigned long)err);
		}
		CloseHandle(p_w);
		if (win_job)
			AssignProcessToJobObject(win_job, pi.hProcess);
		ResumeThread(pi.hThread);
		CloseHandle(pi.hThread);
		win_proc[k] = pi.hProcess;
		win_in[k] = p_r;
		workers = k + 1;
	}
	free(cmdline);
	CloseHandle(parent_h);
	CloseHandle(jobs_r);
	for (i = 0; i < items; i++) {
		unsigned char b[4];
		b[0] = (unsigned char)(i & 0xFF);
		b[1] = (unsigned char)((i >> 8) & 0xFF);
		b[2] = (unsigned char)((i >> 16) & 0xFF);
		b[3] = (unsigned char)((i >> 24) & 0xFF);
		if (win_write_all(jobs_w, b, 4) < 0)
			break;
	}
	CloseHandle(jobs_w);
	return NIL;
}

DEF(p_worker_next)
{
	unsigned char b[4];
	DWORD got = 0;
	BOOL ok;
	(void)args; /* LIMIT: no time limit on Win32 (the file's header) */
	if (!win_in_map || win_jobs_h == INVALID_HANDLE_VALUE)
		ctil_error(form, "%%worker-next outside a worker");
	if (win_parent_h != INVALID_HANDLE_VALUE && WaitForSingleObject(win_parent_h, 0) == WAIT_OBJECT_0) {
		fprintf(stderr, "ctil: a worker stops with items left: the ctil that started it (pid %ld) has ended\n",
			win_parent_pid);
		_exit(3);
	}
	ok = ReadFile(win_jobs_h, b, 4, &got, NULL);
	if (!ok || got == 0) {
		worker_item = -1;
		return NIL;
	}
	if (got != 4)
		ctil_error(form, "%%worker-next: the items' pipe gave %lu bytes", (unsigned long)got);
	run_errors = 0;
	worker_item = (long)b[0] | (long)b[1] << 8 | (long)b[2] << 16 | (long)b[3] << 24;
	return mk_int64(worker_item);
}

DEF(p_worker_done)
{
	L s = car(args);
	char *text;
	if (!win_in_map || win_out_h == INVALID_HANDLE_VALUE)
		ctil_error(form, "%%worker-done outside a worker");
	if (!STRP(s))
		ctil_error(form, "%%worker-done: a string");
	worker_item = -1;
	text = malloc(STR_N(s) + 1);
	if (!text)
		ctil_error(form, "%%worker-done: out of memory");
	memcpy(text, STR_P(s), STR_N(s));
	text[STR_N(s)] = 0;
	worker_end(text, 0);
	return NIL;
}

typedef struct {
	HANDLE pipe_r, proc, ev;
	CRITICAL_SECTION *cs;
	char *buf;
	size_t len, cap;
	int status, done;
} win_reader;

static DWORD WINAPI win_reader_thread(LPVOID arg)
{
	win_reader *w = arg;
	DWORD code = 0;
	for (;;) {
		DWORD got = 0;
		if (w->cap - w->len < 65536) {
			size_t ncap = w->cap ? w->cap * 2 : (size_t)1 << 20;
			char *grown = realloc(w->buf, ncap);
			if (!grown) {
				CloseHandle(w->pipe_r);
				w->status = 127;
				break;
			}
			w->buf = grown;
			w->cap = ncap;
		}
		if (!ReadFile(w->pipe_r, w->buf + w->len, (DWORD)(w->cap - w->len), &got, NULL) || got == 0) {
			CloseHandle(w->pipe_r);
			WaitForSingleObject(w->proc, INFINITE);
			GetExitCodeProcess(w->proc, &code);
			w->status = (int)code;
			break;
		}
		w->len += (size_t)got;
	}
	EnterCriticalSection(w->cs);
	w->done = 1;
	LeaveCriticalSection(w->cs);
	SetEvent(w->ev);
	return 0;
}

static L win_hist_read(L form)
{
	uint32_t count = 0, k;
	L *items_out, out = NIL;
	if (!win_hist_f || fread(&count, sizeof count, 1, win_hist_f) != 1 || count > CTIL_MAX_WORKERS)
		ctil_error(form, "%%worker-results: bad replay history");
	items_out = malloc((size_t)count * sizeof *items_out);
	if (count && !items_out)
		ctil_error(form, "%%worker-results: out of memory");
	for (k = 0; k < count; k++) {
		uint8_t done = 0;
		int32_t st = 0;
		uint64_t len = 0;
		char *buf = NULL;
		if (fread(&done, sizeof done, 1, win_hist_f) != 1 || fread(&st, sizeof st, 1, win_hist_f) != 1 ||
		    fread(&len, sizeof len, 1, win_hist_f) != 1) {
			free(items_out);
			ctil_error(form, "%%worker-results: truncated replay history");
		}
		if (len) {
			buf = malloc((size_t)len);
			if (!buf || fread(buf, 1, (size_t)len, win_hist_f) != (size_t)len) {
				free(buf);
				free(items_out);
				ctil_error(form, "%%worker-results: truncated replay history");
			}
		}
		items_out[k] = !done     ? cons(NIL, cons(NIL, mk_str("", 0)))
			     : st == 0   ? cons(mk_int64(0), cons(NIL, mk_str(buf ? buf : "", (size_t)len)))
					 : failure(st, buf ? buf : "", (size_t)len);
		free(buf);
	}
	for (k = count; k > 0; k--)
		out = cons(items_out[k - 1], out);
	free(items_out);
	return out;
}

static void win_hist_append(int n, const int seen[], const win_reader rd[])
{
	FILE *f = fopen(win_hist_path, "ab");
	uint32_t count = (uint32_t)n;
	int k;
	if (!f)
		return;
	fwrite(&count, sizeof count, 1, f);
	for (k = 0; k < n; k++) {
		uint8_t d = seen[k] ? 1 : 0;
		int32_t st = (int32_t)rd[k].status;
		uint64_t len = (uint64_t)rd[k].len;
		fwrite(&d, sizeof d, 1, f);
		fwrite(&st, sizeof st, 1, f);
		fwrite(&len, sizeof len, 1, f);
		if (rd[k].len)
			fwrite(rd[k].buf, 1, rd[k].len, f);
	}
	fclose(f);
}

DEF(p_worker_results)
{
	win_reader rd[CTIL_MAX_WORKERS];
	HANDLE rth[CTIL_MAX_WORKERS], ev;
	CRITICAL_SECTION cs;
	int seen[CTIL_MAX_WORKERS];
	int n, open, failed = -1, k, on = args != NIL && car(args) != NIL;
	L out = NIL;
	if (win_target_seq > 0 && win_seq < win_target_seq)
		return win_hist_read(form);
	if (!workers)
		ctil_error(form, "%%worker-results: no workers run");
	n = open = workers;
	ev = CreateEventA(NULL, FALSE, FALSE, NULL);
	if (!ev) {
		win_stop_all();
		ctil_error(form, "%%worker-results: cannot create event");
	}
	InitializeCriticalSection(&cs);
	for (k = 0; k < n; k++) {
		memset(&rd[k], 0, sizeof rd[k]);
		rd[k].pipe_r = win_in[k];
		rd[k].proc = win_proc[k];
		rd[k].ev = ev;
		rd[k].cs = &cs;
		seen[k] = 0;
		win_in[k] = INVALID_HANDLE_VALUE;
		rth[k] = CreateThread(NULL, 0, win_reader_thread, &rd[k], 0, NULL);
		if (!rth[k]) {
			int j;
			CloseHandle(rd[k].pipe_r);
			for (j = 0; j < n; j++)
				if (win_proc[j])
					TerminateProcess(win_proc[j], 1);
			for (j = 0; j < k; j++) {
				WaitForSingleObject(rth[j], INFINITE);
				CloseHandle(rth[j]);
				free(rd[j].buf);
			}
			for (j = k + 1; j < n; j++)
				if (win_in[j] != INVALID_HANDLE_VALUE)
					CloseHandle(win_in[j]);
			win_stop_all();
			DeleteCriticalSection(&cs);
			CloseHandle(ev);
			ctil_error(form, "%%worker-results: cannot start reader thread");
		}
	}
	while (open && failed < 0) {
		EnterCriticalSection(&cs);
		for (k = 0; k < n; k++) {
			if (!seen[k] && rd[k].done) {
				seen[k] = 1;
				open--;
				if (rd[k].status != 0 && failed < 0 && !on)
					failed = k;
			}
		}
		LeaveCriticalSection(&cs);
		if (open && failed < 0)
			WaitForSingleObject(ev, INFINITE);
	}
	for (k = 0; k < n; k++)
		if (failed >= 0 && !seen[k] && win_proc[k])
			TerminateProcess(win_proc[k], 1);
	for (k = 0; k < n; k++) {
		WaitForSingleObject(rth[k], INFINITE);
		CloseHandle(rth[k]);
		if (win_proc[k]) {
			CloseHandle(win_proc[k]);
			win_proc[k] = NULL;
		}
	}
	workers = 0;
	DeleteCriticalSection(&cs);
	CloseHandle(ev);
	if (failed < 0)
		win_hist_append(n, seen, rd);
	for (k = n - 1; k >= 0; k--) {
		const char *p = rd[k].buf ? rd[k].buf : "";
		L r = !seen[k]          ? cons(NIL, cons(NIL, mk_str("", 0)))
		      : rd[k].status == 0 ? cons(mk_int64(0), cons(NIL, mk_str(p, rd[k].len)))
					  : failure(rd[k].status, p, rd[k].len);
		out = cons(r, out);
		free(rd[k].buf);
	}
	return out;
}

#else /* no fork or Win32 spawning: %WORKER-COUNT is 0, so WORKER-MAP calls none of these */

void worker_fail(const char *msg) { (void)msg; }

DEF(p_worker_fork) { ctil_error(form, "%%worker-fork: this ctil has no fork"); }
DEF(p_worker_next) { ctil_error(form, "%%worker-next: this ctil has no fork"); }
DEF(p_worker_done) { ctil_error(form, "%%worker-done: this ctil has no fork"); }
DEF(p_worker_results) { ctil_error(form, "%%worker-results: this ctil has no fork"); }

#endif

DEF(p_worker_run_errors)
{
	L was = BOOL(run_errors);
	run_errors = car(args) != NIL;
	return was;
}

void worker_init(void)
{
	defprim("%WORKER-COUNT", p_worker_count, 0, 0);
	defprim("%WORKER-FORK", p_worker_fork, 2, 2);
	defprim("%WORKER-NEXT", p_worker_next, 0, 1);
	defprim("%WORKER-DONE", p_worker_done, 1, 1);
	defprim("%WORKER-RESULTS", p_worker_results, 0, 1);
	defprim("%WORKER-RUN-ERRORS", p_worker_run_errors, 1, 1);
}
