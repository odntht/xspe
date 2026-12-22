/* SPDX-License-Identifier: GPL-3.0-or-later
 * marks.c - runs a kit and writes down each write of up to four of its variables: guest_cost.py's tracer (Linux, x86-64).
 *
 *   marks OUT.marks OUT.threads MAIN WATCH... -- READ... -- KIT ARGS...
 *
 * MAIN is main's place in the program. A WATCH or a READ is PLACE:BYTES, PLACE a hexadecimal place in the program, or t and a
 * signed decimal place from the thread pointer; BYTES is 1, 4 or 8. Every thread gets a debug register a WATCH (ptrace;
 * the program runs its own code, none of it changed), and each write stops it for as long as it takes to read the READs:
 * a record of the thread (4 bytes), which WATCHes (1, bit i the i-th) and the READs, packed. OUT.threads gets a line a thread
 * as it starts, its number and thread pointer, and first the program's number and base. The exit status is the program's.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/uio.h>
#include <sys/user.h>
#include <sys/wait.h>
#include <unistd.h>

enum { WATCHES = 4, READS = 8, THREADS = 1 << 16 };
struct place { int tls, bytes; int64_t at; };
static struct place watch[WATCHES], reads[READS];
static int nwatch, nread;
static uint64_t base;
static uint64_t tp[THREADS]; /* a thread's pointer, by its number's low bits; 0: not armed */
static pid_t owner[THREADS];

static void fail(const char *what)
{
	fprintf(stderr, "marks: %s: %s\n", what, strerror(errno));
	exit(125);
}

static struct place parse(const char *s)
{
	struct place p = {0};
	const char *c = strchr(s, ':');
	p.tls = s[0] == 't';
	p.at = p.tls ? strtoll(s + 1, NULL, 10) : (int64_t)strtoull(s, NULL, 16);
	p.bytes = c ? atoi(c + 1) : 0;
	if (p.bytes != 1 && p.bytes != 4 && p.bytes != 8) {
		fprintf(stderr, "marks: %s: 1, 4 or 8 bytes\n", s);
		exit(125);
	}
	return p;
}

static uint64_t address(struct place p, uint64_t fs) { return (p.tls ? fs : base) + (uint64_t)p.at; }

static long debug_register(pid_t t, int i, uint64_t v)
{
	return ptrace(PTRACE_POKEUSER, t, offsetof(struct user, u_debugreg) + 8 * (size_t)i, v);
}

/* the watches of a thread that has its thread pointer */
static void arm(pid_t t, FILE *threads)
{
	struct user_regs_struct r;
	uint64_t on = 0;
	if (ptrace(PTRACE_GETREGS, t, 0, &r) != 0 || r.fs_base == 0)
		return;
	owner[t % THREADS] = t;
	tp[t % THREADS] = r.fs_base;
	fprintf(threads, "%d %llx\n", (int)t, (unsigned long long)r.fs_base);
	fflush(threads);
	debug_register(t, 7, 0);
	for (int i = 0; i < nwatch; i++) {
		int len = watch[i].bytes == 8 ? 2 : watch[i].bytes - 1;
		if (debug_register(t, i, address(watch[i], r.fs_base)) != 0)
			fail("a watch");
		on |= (uint64_t)1 << (2 * i) | (uint64_t)(1 | len << 2) << (16 + 4 * i);
	}
	if (debug_register(t, 7, on) != 0)
		fail("the watches of a thread");
}

static void note(pid_t t, FILE *out)
{
	uint8_t rec[5 + 8 * READS];
	uint32_t who = (uint32_t)t;
	size_t n = 5;
	struct iovec to[READS], from[READS];
	uint64_t hit = (uint64_t)ptrace(PTRACE_PEEKUSER, t, offsetof(struct user, u_debugreg) + 8 * 6, 0);
	debug_register(t, 6, 0);
	memcpy(rec, &who, 4);
	rec[4] = (uint8_t)(hit & 15);
	for (int i = 0; i < nread; i++) {
		to[i].iov_base = rec + n;
		n += (size_t)reads[i].bytes;
		from[i].iov_base = (void *)(uintptr_t)address(reads[i], tp[t % THREADS]);
		to[i].iov_len = from[i].iov_len = (size_t)reads[i].bytes;
	}
	if (process_vm_readv(t, to, (unsigned long)nread, from, (unsigned long)nread, 0) >= 0)
		fwrite(rec, 1, n, out);
}

static uint64_t program_base(pid_t t)
{
	char path[64], line[512];
	unsigned long long at = 0;
	FILE *f;
	snprintf(path, sizeof path, "/proc/%d/maps", (int)t);
	if (!(f = fopen(path, "r")) || !fgets(line, sizeof line, f) || sscanf(line, "%llx", &at) != 1)
		fail(path);
	fclose(f);
	return at;
}

int main(int argc, char **argv)
{
	int a = 4, st, code = 125;
	FILE *out, *threads;
	uint64_t start;
	pid_t kit, t;
	if (argc < 7 || !(out = fopen(argv[1], "wb")) || !(threads = fopen(argv[2], "w"))) {
		fprintf(stderr, "usage: marks OUT.marks OUT.threads MAIN WATCH... -- READ... -- KIT ARGS...\n");
		return 125;
	}
	fcntl(fileno(out), F_SETFD, FD_CLOEXEC);
	fcntl(fileno(threads), F_SETFD, FD_CLOEXEC);
	setvbuf(out, NULL, _IOFBF, 1 << 20);
	start = strtoull(argv[3], NULL, 16);
	for (; a < argc && strcmp(argv[a], "--") != 0 && nwatch < WATCHES; a++)
		watch[nwatch++] = parse(argv[a]);
	for (a++; a < argc && strcmp(argv[a], "--") != 0 && nread < READS; a++)
		reads[nread++] = parse(argv[a]);
	if (++a >= argc)
		fail("no kit after the second --");
	if ((kit = fork()) == 0) {
		raise(SIGSTOP);
		execv(argv[a], argv + a);
		_exit(127);
	}
	if (kit < 0 || waitpid(kit, &st, WUNTRACED) != kit)
		fail("fork");
	if (ptrace(PTRACE_SEIZE, kit, 0, PTRACE_O_TRACECLONE | PTRACE_O_TRACEEXEC | PTRACE_O_EXITKILL) != 0)
		fail("ptrace");
	kill(kit, SIGCONT);
	while ((t = waitpid(-1, &st, __WALL)) > 0 || errno == EINTR) {
		int sig, event, give = 0;
		if (t <= 0)
			continue;
		if (WIFEXITED(st) || WIFSIGNALED(st)) {
			owner[t % THREADS] = 0;
			if (t == kit) {
				code = WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
				break;
			}
			continue;
		}
		sig = WSTOPSIG(st);
		event = st >> 16;
		if (event == PTRACE_EVENT_EXEC) { /* the loader gives the first thread its pointer before main */
			base = program_base(kit);
			fprintf(threads, "%d %llx\n", (int)kit, (unsigned long long)base);
			debug_register(kit, 0, base + start);
			debug_register(kit, 7, 1);
		} else if (event == PTRACE_EVENT_STOP) {
			if (sig != SIGTRAP) {
				ptrace(PTRACE_LISTEN, t, 0, 0);
				continue;
			}
			if (base && owner[t % THREADS] != t)
				arm(t, threads);
		} else if (!event && sig == SIGTRAP) {
			if (owner[t % THREADS] == t)
				note(t, out);
			else
				arm(t, threads);
		} else if (!event)
			give = sig;
		ptrace(PTRACE_CONT, t, 0, give);
	}
	if (fclose(out) != 0)
		fail(argv[1]);
	return code;
}
