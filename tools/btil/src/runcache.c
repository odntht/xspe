/* ctil: a whole run kept in a cache outside the tree, as ccache keeps a compilation.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 *   ctil --eval --cache DIR [--cache-max MIB] ...
 *   ctil --emit OUT.c --cache DIR [--cache-max MIB] ...
 *
 * What a run gives (what it prints on both streams, and the file --emit writes) follows from ctil
 * itself, the mode and its options, the bytes of the files it was started with, the environment values
 * ctil's own C reads (ctil --gc-stats, ctil --gc-stress), and whatever the Lisp reads besides: an environment
 * value, a file it opens, loads or probes. All but the last are known before anything is evaluated, and
 * their digest is the run's key. DIR holds:
 *
 *   <key>.inputs     for each run kept under the key, what that run read besides (a line for each: its
 *                    kind, how it read, its name) and the name of its result
 *   <result>.run     a result: the file --emit wrote, then what the run printed on stdout and on stderr
 *
 * A run whose key has a kept run that read besides what reads the same now takes its result: it writes the
 * file, prints both streams, says on stderr where they came from, and evaluates nothing. Any other run goes
 * on as without a cache, its streams copied on their way out, and is kept once it ended well. Not kept: a
 * run that failed, one whose Lisp opened a file for writing (the cache would not write it again), one
 * that read something two ways, one whose files changed while it ran; each says so on stderr, with why.
 * Two runs with the same inputs give the same bytes: a result that differs from the one kept under its
 * name (the file, or stdout) is an error that names both.
 *
 * The options in the key are those main.c's take_options keeps (ctil_opt.keyed: each with its last value, in one
 * order): every option but the ones whose values the output does not show, so an option added there is in the
 * key by itself. Each
 * run of a list ends with how it was started, to run it again: "cmd TAB us TAB N" (its microseconds), "cmd TAB
 * search TAB N" (the plan searches it took from their cache, %CACHE-READ), "cmd TAB cwd TAB PATH" and a "cmd TAB
 * arg TAB A" line for each argument, @FILEs read (none when one holds a newline). They are no input.
 *
 * --cache-verify: a run whose key has a kept run that reads the same now is run again all the same, with no plan
 * search taken from its cache, and what it gives is held to the kept result: the emitted file and stdout byte
 * for byte (stderr is not held, as between two kept runs), and what it read besides line for line. Either one that
 * differs is an error that names both (this run's bytes in <result>.differs): an input the run reads is not in its
 * key. A run with no kept run to hold it to exits 3 before it evaluates anything, and one whose inputs changed
 * while it ran (another tree's checkout) exits 3 at its end. Such a run keeps nothing.
 *
 * Of the path of a file ctil was started with, only the name after the last '/' or '\' is an input (the
 * emitted C says "name:line" where a check may fail), with its bytes: a tree elsewhere whose files hold the
 * same bytes takes the same result. A run that names a folder of its files in what it gives (a warning's
 * "path:line") is kept for the runs started with the same paths alone. ctil --workers is no input, nor what
 * %CACHE-READ reads.
 *
 * --cache-max: the most DIR's results may take, in MiB (0: no limit), counted in what they take on the disk
 * (their blocks, a fraction of their size where the file system compresses); a file written in the last minute
 * counts its size. Past it, a run that keeps a result removes the ones taken or kept longest ago. Needs fork
 * or Win32 threads (the copy of the streams): where there is neither (MS-DOS) --cache is refused.
 */
#define _POSIX_C_SOURCE 200809L /* fork, pipe, poll, dup2, opendir, futimens: ctil is C99 */
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#include "lisp.h"

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if (defined(__unix__) || defined(__APPLE__)) && !defined(__DJGPP__) && !defined(__MSDOS__)
#define CTIL_HAVE_FORK 1 /* as worker.c */
#define CTIL_HAVE_RUNCACHE 1
#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#elif defined(_WIN32) && !defined(__xspe_cc__)
#define CTIL_HAVE_WIN32 1
#define CTIL_HAVE_RUNCACHE 1
#define WIN32_LEAN_AND_MEAN
#include <fcntl.h>
#include <io.h>
#include <direct.h>
#include <process.h>
#include <sys/stat.h>
#include <windows.h>
#endif

#define RUN_MAGIC "ctil run 1"
#define INPUTS_MAGIC "ctil runs 1\n"

#ifndef CTIL_HAVE_RUNCACHE

int runcache_take(const char *dir, long max_mib, const char *mode, const char *out, const char *resolutes,
		  const char *prefix, int nfiles, char **files)
{
	(void)max_mib, (void)mode, (void)out, (void)resolutes, (void)prefix, (void)nfiles, (void)files;
	fprintf(stderr, "ctil: --cache %s: this ctil keeps no runs (it has no fork: MS-DOS); run it without --cache\n",
		dir);
	exit(2);
}
void runcache_keep(void) {}
void runcache_static_load(void) {}
int runcache_notes(void) { return 0; }
void runcache_note_load(const char *path, const void *bytes, size_t n, const char *hex)
{
	(void)path, (void)bytes, (void)n, (void)hex;
}
void runcache_note(const char *kind, const char *name, const char *state) { (void)kind, (void)name, (void)state; }
void runcache_wrote(const char *path) { (void)path; }
void runcache_command(int argc, char **argv) { (void)argc, (void)argv; }
void runcache_search_hit(const char *path) { (void)path; }
const char *runcache_notes_path(void) { return NULL; }
void runcache_attach_notes(const char *path) { (void)path; }

#else

#ifdef CTIL_HAVE_WIN32
typedef struct {
	HANDLE in_h, orig_h;
	int file_fd, bad;
} tee_arg;
#endif

static struct {
	int on;                 /* this run's inputs are noted, to keep it */
	long owner;             /* the ctil that keeps it (a forked worker only notes) */
	const char *dir, *out;  /* the cache's folder; --emit's file (NULL: --eval) */
	long max_mib;
	unsigned char key[32];  /* the run's key, from the files as they read before the run */
	char key_hex[65];
	ctil_sha256 loaded;     /* the same digest over the files as the run loaded them */
	int static_next;        /* the next load is of a file ctil was started with */
	int notes_fd;           /* what the Lisp read besides, a line each: shared with workers */
	int out_fd, err_fd;     /* the streams ctil was started with */
#ifdef CTIL_HAVE_FORK
	pid_t tee;              /* the copy of the streams */
#else
	int tee_on;
	HANDLE tee_th[2];
	tee_arg tee_out, tee_err;
#endif
	char *notes_path, *stdout_path, *stderr_path;
	char **files;           /* the files ctil was started with */
	int nfiles;
	char paths_hex[65];     /* the digest of their paths */
	uint64_t t0;            /* when the run began (ctil_now_us), for its "cmd" lines */
	char verify_name[65];   /* --cache-verify: the kept result this run is held to */
	char *verify_notes;     /* ... and its list of what it read besides ("kind TAB state TAB name" lines) */
	int cmd_argc;           /* the command line (runcache_command), for its "cmd" lines */
	char **cmd_argv;
	long searches;          /* the plan searches this run took from their cache */
} rc;

static void die(const char *fmt, const char *a, const char *b)
{
	fputs("ctil: ", stderr);
	fprintf(stderr, fmt, a, b);
	fputc('\n', stderr);
	exit(1);
}

static long ctil_pid(void)
{
#ifdef CTIL_HAVE_FORK
	return (long)getpid();
#else
	return (long)_getpid();
#endif
}

static int close_fd(int fd)
{
#ifdef CTIL_HAVE_FORK
	return close(fd);
#else
	return _close(fd);
#endif
}

static void unlink_file(const char *path)
{
#ifdef CTIL_HAVE_FORK
	unlink(path);
#else
	_unlink(path);
#endif
}

static int replace_file(const char *tmp, const char *dst)
{
#ifdef CTIL_HAVE_FORK
	return rename(tmp, dst);
#else
	return MoveFileExA(tmp, dst, MOVEFILE_REPLACE_EXISTING) ? 0 : -1;
#endif
}

static int write_all_fd(int fd, const void *data, size_t n)
{
	const char *p = data;
	while (n) {
#ifdef CTIL_HAVE_FORK
		ssize_t k = write(fd, p, n);
		if (k < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
#else
		unsigned chunk = n > 0x40000000U ? 0x40000000U : (unsigned)n;
		int k = _write(fd, p, chunk);
		if (k < 0)
			return -1;
#endif
		p += k;
		n -= (size_t)k;
	}
	return 0;
}

#ifdef CTIL_HAVE_WIN32
static int write_all_handle(HANDLE h, const void *data, size_t n)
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
#endif

/* a line about the cache on the stream ctil was started with: never in a kept result */
static void say(const char *what, const char *a, const char *b)
{
	char line[8192];
	int n = snprintf(line, sizeof line, what, a, b);
	if (n < 0)
		return;
	if ((size_t)n >= sizeof line)
		n = (int)sizeof line - 1;
	fflush(stderr);
#ifdef CTIL_HAVE_FORK
	if (write(rc.on ? rc.err_fd : 2, line, (size_t)n) < 0)
		return; /* stderr is gone: nobody to tell */
#else
	{
		HANDLE h = (HANDLE)(intptr_t)_get_osfhandle((rc.on && rc.tee_on) ? rc.err_fd : 2);
		if (h != INVALID_HANDLE_VALUE)
			(void)write_all_handle(h, line, (size_t)n);
	}
#endif
}

static char *path_of(const char *dir, const char *name, const char *ext)
{
	char *p = malloc(strlen(dir) + strlen(name) + strlen(ext) + 2);
	if (!p)
		die("--cache %s: no memory for the name of %s", dir, name);
	sprintf(p, "%s/%s%s", dir, name, ext);
	return p;
}

static char *tmp_of(const char *dir, const char *name, const char *ext)
{
	char pid[64];
	snprintf(pid, sizeof pid, ".%ld%s.tmp", ctil_pid(), ext);
	return path_of(dir, name, pid);
}

static void hex_of(const void *p, size_t n, char hex[65])
{
	ctil_sha256 s;
	unsigned char d[32];
	ctil_sha_init(&s);
	ctil_sha_add(&s, p, n);
	ctil_sha_end(&s, d);
	ctil_sha_hex(d, hex);
}

static void add_bytes(ctil_sha256 *s, const void *p, size_t n)
{
	uint64_t len = n;
	ctil_sha_add(s, &len, sizeof len);
	ctil_sha_add(s, p, n);
}

static const char *last_sep(const char *path)
{
	const char *a = strrchr(path, '/'), *b = strrchr(path, '\\');
	if (!a)
		return b;
	if (!b)
		return a;
	return a > b ? a : b;
}

/* a file ctil was started with, as the key has it: its name without the folders, then its bytes */
static void add_file(ctil_sha256 *s, const char *path, const void *bytes, size_t n)
{
	const char *name = last_sep(path);
	name = name ? name + 1 : path;
	add_bytes(s, name, strlen(name));
	add_bytes(s, bytes, n);
}

/* whether the N bytes at P hold WHAT */
static int holds(const unsigned char *p, size_t n, const char *what, size_t m)
{
	const unsigned char *q = p, *end = p + n;
	if (!m || m > n)
		return 0;
	while ((q = memchr(q, what[0], (size_t)(end - q) - (m - 1)))) {
		if (!memcmp(q, what, m))
			return 1;
		if ((size_t)(end - ++q) < m)
			break;
	}
	return 0;
}

/* whether the N bytes at P name a folder of a file ctil was started with: what the run gave then follows
 * from where its files are */
static int names_a_folder(const unsigned char *p, size_t n)
{
	int i, j;
	for (i = 0; i < rc.nfiles; i++) {
		const char *path = rc.files[i], *cut = last_sep(path);
		size_t m = cut ? (size_t)(cut - path) + 1 : 0;
		if (!m)
			continue;
		for (j = 0; j < i; j++) /* a folder looked for already */
			if (!strncmp(rc.files[j], path, m) && !last_sep(rc.files[j] + m))
				break;
		if (j == i && holds(p, n, path, m))
			return 1;
	}
	return 0;
}

/* ---- what the Lisp read besides the files ctil was started with ---- */

typedef struct {
	char *kind, *state, *name; /* into the text they were read from */
} note;

/* how NAME reads now, as runcache_note's callers say it */
static void state_now(const char *kind, const char *name, char state[65])
{
	if (!strcmp(kind, "set")) {
		const char *v = ctil_setting(name);
		if (!strcmp(name, "search-cache")) {
			const char *mode = (v && *v) ? "on" : "off";
			hex_of(mode, strlen(mode), state);
		} else if (v) {
			char cbuf[CTIL_LISP_PATH_MAX];
			const char *canon = ctil_canon_path(v, cbuf, sizeof cbuf);
			hex_of(canon, strlen(canon), state);
		} else
			strcpy(state, "none");
	} else if (!strcmp(kind, "file")) {
		char pbuf[CTIL_LISP_PATH_MAX];
		const char *real = ctil_uncanon_path(name, pbuf, sizeof pbuf);
		size_t n;
		unsigned char *p = ctil_read_whole(real, &n);
		if (p)
			hex_of(p, n, state);
		else
			strcpy(state, "none");
		free(p);
	} else if (!strcmp(kind, "paths")) {
		strcpy(state, rc.paths_hex);
	} else if (!strcmp(kind, "probe")) {
		char pbuf[CTIL_LISP_PATH_MAX];
		const char *real = ctil_uncanon_path(name, pbuf, sizeof pbuf);
		FILE *f = fopen(real, "rb");
		strcpy(state, f ? "there" : "missing");
		if (f)
			fclose(f);
	} else
		strcpy(state, "?"); /* a kind this ctil does not know reads as no kept state */
}

/* TEXT's lines "kind TAB state TAB name" up to END (not included) as notes, in place; -1: a line that is none */
static long notes_of(char *text, char *end, note **out)
{
	long n = 0, cap = 0;
	note *v = NULL;
	char *p = text;
	while (p < end) {
		char *nl = memchr(p, '\n', (size_t)(end - p)), *t1, *t2;
		if (!nl)
			break;
		*nl = 0;
		t1 = strchr(p, '\t');
		t2 = t1 ? strchr(t1 + 1, '\t') : NULL;
		if (!t2) {
			free(v);
			return -1;
		}
		*t1 = *t2 = 0;
		if (n == cap) {
			note *w = realloc(v, (size_t)(cap = cap ? 2 * cap : 64) * sizeof *v);
			if (!w) {
				free(v);
				return -1;
			}
			v = w;
		}
		v[n].kind = p, v[n].state = t1 + 1, v[n].name = t2 + 1;
		n++;
		p = nl + 1;
	}
	*out = v;
	return n;
}

static int note_cmp(const void *a, const void *b)
{
	const note *x = a, *y = b;
	int c = strcmp(x->kind, y->kind);
	if (!c)
		c = strcmp(x->name, y->name);
	if (!c)
		c = strcmp(x->state, y->state);
	return c;
}

int runcache_notes(void) { return rc.on; }

void runcache_note(const char *kind, const char *name, const char *state)
{
	size_t n;
	char *line;
	if (!rc.on)
		return;
	if (strchr(name, '\n')) { /* a name that is no line: the run reads something the cache cannot ask again */
		kind = "unkept", state = "-", name = "it read a name with a newline in it";
	}
	n = strlen(kind) + strlen(state) + strlen(name) + 3;
	line = malloc(n + 1);
	if (!line || (snprintf(line, n + 1, "%s\t%s\t%s\n", kind, state, name), write_all_fd(rc.notes_fd, line, n)) < 0)
		die("--cache %s: cannot write %s", rc.dir, rc.notes_path);
	free(line);
}

void runcache_static_load(void) { rc.static_next = 1; }

void runcache_note_load(const char *path, const void *bytes, size_t n, const char *hex)
{
	if (!rc.on)
		return;
	if (rc.static_next) {
		rc.static_next = 0;
		add_file(&rc.loaded, path, bytes, n);
	} else {
		char cbuf[CTIL_LISP_PATH_MAX];
		runcache_note("file", ctil_canon_file_path(path, cbuf, sizeof cbuf), hex); /* a LOAD of the Lisp's own */
	}
}

void runcache_wrote(const char *path) { runcache_note("wrote", path, "-"); }

/* a plan search taken from its cache: no input, counted in the run's "cmd" lines (a check of it searches again) */
void runcache_search_hit(const char *path) { runcache_note("search", path, "-"); }

void runcache_command(int argc, char **argv)
{
	rc.cmd_argv = malloc((size_t)argc * sizeof *rc.cmd_argv);
	if (rc.cmd_argv) {
		memcpy(rc.cmd_argv, argv, (size_t)argc * sizeof *rc.cmd_argv);
		rc.cmd_argc = argc;
	}
}

const char *runcache_notes_path(void) { return rc.on ? rc.notes_path : NULL; }

void runcache_attach_notes(const char *path)
{
#ifdef CTIL_HAVE_WIN32
	HANDLE h;
	int fd;
	size_t n;
	char *copy;
	if (!path || !*path || rc.on)
		return;
	n = strlen(path) + 1;
	copy = malloc(n);
	if (!copy)
		return;
	memcpy(copy, path, n);
	h = CreateFileA(path, FILE_APPEND_DATA | SYNCHRONIZE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING,
			FILE_ATTRIBUTE_NORMAL, NULL);
	if (h == INVALID_HANDLE_VALUE) {
		free(copy);
		return;
	}
	fd = _open_osfhandle((intptr_t)h, _O_WRONLY | _O_BINARY);
	if (fd < 0) {
		CloseHandle(h);
		free(copy);
		return;
	}
	rc.dir = "(worker)";
	rc.notes_path = copy;
	rc.notes_fd = fd;
	rc.owner = 0;
	rc.tee_on = 0;
	rc.on = 1;
#else
	(void)path;
#endif
}

/* ---- a kept result ---- */

static void touch(const char *path)
{
#ifdef CTIL_HAVE_FORK
	int fd = open(path, O_RDONLY);
	if (fd >= 0) {
		futimens(fd, NULL); /* taken now: the last to go when the cache is over its limit */
		close(fd);
	}
#else
	HANDLE h = CreateFileA(path, FILE_WRITE_ATTRIBUTES,
			       FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
			       FILE_ATTRIBUTE_NORMAL, NULL);
	if (h != INVALID_HANDLE_VALUE) {
		FILETIME ft;
		GetSystemTimeAsFileTime(&ft);
		SetFileTime(h, NULL, NULL, &ft);
		CloseHandle(h);
	}
#endif
}

/* the three parts of the result file P of N bytes (PATH, for the error): the emitted file (*no: -1 when
 * the run emitted none), stdout, stderr */
static void run_parts(const char *path, unsigned char *p, size_t n, long long *no, size_t *at, size_t *ns, size_t *ne)
{
	long long a = 0, b = 0, c = 0; /* die does not come back, which the compiler cannot know */
	int used = 0;
	unsigned char *nl = memchr(p, '\n', n < 128 ? n : 128);
	char head[129], num[128];
	if (nl) {
		memcpy(head, p, (size_t)(nl - p));
		head[nl - p] = 0;
	}
	if (!nl || sscanf(head, RUN_MAGIC " %lld %lld %lld%n", &a, &b, &c, &used) != 3 || head[used] || a < -1 || b < 0 ||
	    c < 0)
		die("the run cache's %s does not start as a result of this ctil's cache (\"" RUN_MAGIC
		    " N N N\"): remove it%s", path, "");
	*at = (size_t)(nl - p) + 1;
	if ((unsigned long long)(a < 0 ? 0 : a) + (unsigned long long)b + (unsigned long long)c != n - *at) {
		snprintf(num, sizeof num, "%llu bytes, where its first line promises %lld", (unsigned long long)n,
			 (a < 0 ? 0 : a) + b + c + (long long)*at);
		die("the run cache's %s is not whole (%s): remove it", path, num);
	}
	*no = a, *ns = (size_t)b, *ne = (size_t)c;
}

static void write_stream(int std_fd, FILE *f, const unsigned char *p, size_t n, const char *what, const char *path)
{
#ifdef CTIL_HAVE_FORK
	(void)std_fd;
	if (fwrite(p, 1, n, f) != n || fflush(f) != 0)
		die("cannot write %s as the run cache's %s has it", what, path);
#else
	HANDLE h;
	fflush(f);
	if (!n)
		return;
	h = (HANDLE)(intptr_t)_get_osfhandle(std_fd);
	if (h == INVALID_HANDLE_VALUE || write_all_handle(h, p, n) < 0)
		die("cannot write %s as the run cache's %s has it", what, path);
#endif
}

/* whether the cache still has the result NAME (the limit, or a hand, may have removed it since its list) */
static int result_there(const char *dir, const char *name)
{
	char *path = path_of(dir, name, ".run");
	FILE *f = fopen(path, "rb");
	free(path);
	if (!f)
		return 0;
	fclose(f);
	return 1;
}

static void put_le64(unsigned char *d, uint64_t v)
{
	int i;
	for (i = 0; i < 8; i++)
		d[i] = (unsigned char)((v >> (i * 8)) & 0xffu);
}

static uint64_t get_le64(const unsigned char *s)
{
	uint64_t v = 0;
	int i;
	for (i = 0; i < 8; i++)
		v |= (uint64_t)s[i] << (i * 8);
	return v;
}

static unsigned char *pack_emitted(const char *out, size_t *out_len)
{
	int nparts = (int)ctil_opt.emit_parts;
	int has_host_h = ctil_opt.emit_host_h != NULL;
	int nfiles, i, base;
	unsigned char **bufs, *res, *w;
	size_t *lens, total = 8;
	char pbuf[4096];
	if (nparts <= 1 && !has_host_h)
		return ctil_read_whole(out, out_len);
	nfiles = (nparts > 1 ? nparts + 1 : 1) + (has_host_h ? 1 : 0);
	bufs = calloc((size_t)nfiles, sizeof *bufs);
	lens = calloc((size_t)nfiles, sizeof *lens);
	if (!bufs || !lens)
		die("--cache %s: no memory to pack %s", rc.dir, out);
	base = 0;
	if (has_host_h) {
		bufs[0] = ctil_read_whole(ctil_opt.emit_host_h, &lens[0]);
		if (!bufs[0])
			die("--cache %s: cannot read %s back to keep it", rc.dir, ctil_opt.emit_host_h);
		total += 8 + lens[0];
		base = 1;
	}
	if (nparts <= 1) {
		bufs[base] = ctil_read_whole(out, &lens[base]);
		if (!bufs[base])
			die("--cache %s: cannot read %s back to keep it", rc.dir, out);
		total += 8 + lens[base];
	} else {
		for (i = 0; i < nparts + 1; i++) {
			int part = i - 1;
			ctil_part_path(out, part, pbuf, sizeof pbuf);
			bufs[base + i] = ctil_read_whole(pbuf, &lens[base + i]);
			if (!bufs[base + i])
				die("--cache %s: cannot read %s back to keep it", rc.dir, pbuf);
			total += 8 + lens[base + i];
		}
	}
	res = malloc(total);
	if (!res)
		die("--cache %s: no memory to pack %s", rc.dir, out);
	put_le64(res, (uint64_t)nfiles);
	w = res + 8;
	for (i = 0; i < nfiles; i++) {
		put_le64(w, (uint64_t)lens[i]);
		w += 8;
		if (lens[i])
			memcpy(w, bufs[i], lens[i]);
		w += lens[i];
		free(bufs[i]);
	}
	free(bufs);
	free(lens);
	*out_len = total;
	return res;
}

static void unpack_emitted(const char *out, const unsigned char *p, size_t n, const char *run_path)
{
	int nparts = (int)ctil_opt.emit_parts;
	int has_host_h = ctil_opt.emit_host_h != NULL;
	if (nparts <= 1 && !has_host_h) {
		FILE *f = fopen(out, "wb");
		if (!f || fwrite(p, 1, n, f) != n || fclose(f) != 0)
			die("cannot write %s as the run cache's %s has it", out, run_path);
		return;
	}
	{
		int nfiles = (nparts > 1 ? nparts + 1 : 1) + (has_host_h ? 1 : 0), i;
		size_t off = 8;
		char pbuf[4096];
		if (n < 8 || get_le64(p) != (uint64_t)nfiles)
			die("the run cache's %s does not match --emit-parts/--emit-host-h: remove it%s", run_path, "");
		for (i = 0; i < nfiles; i++) {
			uint64_t flen;
			const char *dst;
			FILE *f;
			if (off + 8 > n)
				die("the run cache's %s is truncated: remove it%s", run_path, "");
			flen = get_le64(p + off);
			off += 8;
			if (flen > (uint64_t)(n - off))
				die("the run cache's %s is truncated: remove it%s", run_path, "");
			if (has_host_h && i == 0) {
				dst = ctil_opt.emit_host_h;
			} else if (nparts <= 1) {
				dst = out;
			} else {
				ctil_part_path(out, i - (has_host_h ? 1 : 0) - 1, pbuf, sizeof pbuf);
				dst = pbuf;
			}
			f = fopen(dst, "wb");
			if (!f || (flen && fwrite(p + off, 1, (size_t)flen, f) != (size_t)flen) || fclose(f) != 0)
				die("cannot write %s as the run cache's %s has it", dst, run_path);
			off += (size_t)flen;
		}
		if (off != n)
			die("the run cache's %s has trailing bytes: remove it%s", run_path, "");
	}
}

/* the kept result NAME, when the cache still has it, as this run's: 1, else 0 */
static int take_result(const char *dir, const char *name, const char *mode, const char *out, const char *inputs)
{
	char *path = path_of(dir, name, ".run");
	size_t n, at, ns, ne;
	long long no;
	unsigned char *p = ctil_read_whole(path, &n);
	if (!p) {
		free(path);
		return 0; /* removed since (the cache's limit, or by hand) */
	}
	run_parts(path, p, n, &no, &at, &ns, &ne);
	if ((no >= 0) != (out != NULL))
		die("the run cache's %s is not the result of a run of --%s: remove it", path, mode);
	if (out) {
		unpack_emitted(out, p + at, (size_t)no, path);
		at += (size_t)no;
	}
	write_stream(1, stdout, p + at, ns, "stdout", path);
	write_stream(2, stderr, p + at + ns, ne, "stderr", path);
	touch(path);
	touch(inputs);
	say("ctil: the run cache had this run: %s%s\n", path, "");
	free(p);
	free(path);
	return 1;
}

/* Over the limit, the cache loses the results and the inputs' lists touched longest ago, and what a run that
 * died left a day ago or more. Another run may remove the same files at once: one that is gone is gone.
 *
 * A file counts what it takes on the disk, its blocks, not its size: a result is C text, which a file system
 * that compresses (ZFS, btrfs, NTFS) keeps in a fraction of it (ZFS's zstd: an eighth), and a sparse file's
 * holes take nothing. One written less than FRESH_SECONDS ago counts its size: such a file system gives a
 * file's blocks once they reach the disk (ZFS: at its next transaction group, seconds after the write), and
 * until then says it takes next to none. */
#define FRESH_SECONDS 60

typedef struct {
	char *name;
	unsigned long long size;
	uint64_t at;
} kept_file;

static int kept_cmp(const void *a, const void *b)
{
	const kept_file *x = a, *y = b;
	if (x->at != y->at)
		return x->at < y->at ? -1 : 1;
	return strcmp(x->name, y->name);
}

static int ends_with(const char *s, const char *end)
{
	size_t n = strlen(s), m = strlen(end);
	return n >= m && !strcmp(s + n - m, end);
}

/* a name the cache gave: 64 hex digits, then .run, .inputs or a run's .<pid>...tmp */
static int cache_name(const char *s)
{
	int i;
	for (i = 0; i < 64; i++)
		if (!((s[i] >= '0' && s[i] <= '9') || (s[i] >= 'a' && s[i] <= 'f')))
			return 0;
	return !strcmp(s + 64, ".run") || !strcmp(s + 64, ".inputs") || (s[64] == '.' && ends_with(s, ".tmp"));
}

static void sweep_push(const char *dir, kept_file **vp, long *np, long *cap, char *path, unsigned long long sz,
		       uint64_t at, unsigned long long *total)
{
	if (*np == *cap) {
		long ncap = *cap ? 2 * *cap : 256;
		kept_file *w = realloc(*vp, (size_t)ncap * sizeof *w);
		if (!w)
			die("--cache %s: no memory to list the folder%s", dir, "");
		*vp = w;
		*cap = ncap;
	}
	(*vp)[*np].name = path, (*vp)[*np].size = sz, (*vp)[*np].at = at;
	*total += sz;
	(*np)++;
}

/* -> 1 when the result MINE went too (the limit is under its own size) */
static int sweep(const char *dir, long max_mib, const char *mine)
{
	kept_file *v = NULL;
	long n = 0, cap = 0, i;
	unsigned long long total = 0, max = (unsigned long long)max_mib << 20;
	int gone = 0;
#ifdef CTIL_HAVE_FORK
	DIR *d = opendir(dir);
	struct dirent *e;
	time_t now = time(NULL);
	if (!d)
		die("--cache %s: cannot list the folder (%s)", dir, strerror(errno));
	while ((e = readdir(d))) {
		struct stat st;
		char *path;
		long ns;
		if (!cache_name(e->d_name))
			continue;
		path = path_of(dir, e->d_name, "");
		if (stat(path, &st) != 0 || !S_ISREG(st.st_mode)) {
			free(path);
			continue;
		}
		if (ends_with(path, ".tmp")) {
			if (now - st.st_mtime >= 24 * 60 * 60)
				unlink(path);
			free(path);
			continue;
		}
#ifdef __APPLE__
		ns = st.st_mtimespec.tv_nsec;
#else
		ns = st.st_mtim.tv_nsec;
#endif
		/* st_blocks: in 512 bytes on Linux, the BSDs and macOS */
		sweep_push(dir, &v, &n, &cap, path,
			   now - st.st_mtime < FRESH_SECONDS ? (unsigned long long)st.st_size
							      : (unsigned long long)st.st_blocks * 512ULL,
			   (uint64_t)st.st_mtime * 1000000000ULL + (uint64_t)ns, &total);
	}
	closedir(d);
#else
	char *pat = path_of(dir, "*", "");
	WIN32_FIND_DATAA fd;
	HANDLE h = FindFirstFileA(pat, &fd);
	FILETIME now_ft;
	uint64_t now_100ns;
	free(pat);
	if (h == INVALID_HANDLE_VALUE) {
		if (GetLastError() != ERROR_FILE_NOT_FOUND)
			die("--cache %s: cannot list the folder%s", dir, "");
	} else {
		GetSystemTimeAsFileTime(&now_ft);
		now_100ns = ((uint64_t)now_ft.dwHighDateTime << 32) | now_ft.dwLowDateTime;
		do {
			char *path;
			uint64_t at;
			unsigned long long sz;
			if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) || !cache_name(fd.cFileName))
				continue;
			path = path_of(dir, fd.cFileName, "");
			at = ((uint64_t)fd.ftLastWriteTime.dwHighDateTime << 32) | fd.ftLastWriteTime.dwLowDateTime;
			sz = ((unsigned long long)fd.nFileSizeHigh << 32) | fd.nFileSizeLow;
			if (ends_with(path, ".tmp")) {
				if (now_100ns > at && (now_100ns - at) >= 24ULL * 60 * 60 * 10000000ULL)
					_unlink(path);
				free(path);
				continue;
			}
			if (now_100ns > at && now_100ns - at >= FRESH_SECONDS * 10000000ULL) {
				/* what it takes on the disk, compressed or sparse */
				DWORD hi = 0, lo = GetCompressedFileSizeA(path, &hi);
				if (lo == INVALID_FILE_SIZE && GetLastError() != NO_ERROR) {
					free(path); /* gone since the listing */
					continue;
				}
				sz = ((unsigned long long)hi << 32) | lo;
			}
			sweep_push(dir, &v, &n, &cap, path, sz, at, &total);
		} while (FindNextFileA(h, &fd));
		FindClose(h);
	}
#endif
	qsort(v, (size_t)n, sizeof *v, kept_cmp);
	for (i = 0; i < n; i++) {
		if (total > max) {
			unlink_file(v[i].name);
			total -= v[i].size;
			if (!strcmp(v[i].name, mine))
				gone = 1;
		}
		free(v[i].name);
	}
	free(v);
	return gone;
}

/* ---- a run that goes on: its streams copied, its end ---- */

#ifdef CTIL_HAVE_FORK
/* the copy: what comes down each pipe goes to the stream ctil was started with and to a file */
static void tee_run(int in_out, int in_err, int file_out, int file_err)
{
	struct pollfd fds[2];
	int to[2], file[2], open_n = 2, bad = 0, k;
	char buf[65536];
	signal(SIGPIPE, SIG_IGN); /* a reader that left takes no more; the file still does */
	fds[0].fd = in_out, fds[1].fd = in_err;
	to[0] = 1, to[1] = 2;
	file[0] = file_out, file[1] = file_err;
	fds[0].events = fds[1].events = POLLIN;
	while (open_n) {
		if (poll(fds, 2, -1) < 0) {
			if (errno == EINTR)
				continue;
			_exit(3);
		}
		for (k = 0; k < 2; k++) {
			ssize_t got;
			if (fds[k].fd < 0 || !(fds[k].revents & (POLLIN | POLLHUP | POLLERR)))
				continue;
			got = read(fds[k].fd, buf, sizeof buf);
			if (got < 0 && errno == EINTR)
				continue;
			if (got <= 0) {
				close(fds[k].fd);
				fds[k].fd = -1; /* poll skips it */
				open_n--;
				continue;
			}
			if (to[k] >= 0 && write_all_fd(to[k], buf, (size_t)got) < 0)
				to[k] = -1;
			if (write_all_fd(file[k], buf, (size_t)got) < 0)
				bad = 1;
		}
	}
	if (close(file_out) != 0 || close(file_err) != 0)
		bad = 1;
	_exit(bad ? 4 : 0);
}
#else
static DWORD WINAPI tee_thread(LPVOID arg)
{
	tee_arg *t = arg;
	char buf[65536];
	for (;;) {
		DWORD got = 0;
		if (!ReadFile(t->in_h, buf, sizeof buf, &got, NULL) || got == 0)
			break;
		if (t->orig_h != INVALID_HANDLE_VALUE && write_all_handle(t->orig_h, buf, got) < 0)
			t->orig_h = INVALID_HANDLE_VALUE;
		if (write_all_fd(t->file_fd, buf, got) < 0)
			t->bad = 1;
	}
	CloseHandle(t->in_h);
	if (_close(t->file_fd) != 0)
		t->bad = 1;
	return 0;
}
#endif

/* the streams back as ctil was started with them, and the copy at its end: 0 when it copied all */
static int streams_back(void)
{
#ifdef CTIL_HAVE_FORK
	int st = 0;
	if (rc.tee <= 0)
		return 0;
	fflush(stdout);
	fflush(stderr);
	dup2(rc.out_fd, 1);
	dup2(rc.err_fd, 2);
	while (waitpid(rc.tee, &st, 0) < 0)
		if (errno != EINTR) {
			st = -1;
			break;
		}
	rc.tee = 0;
	return WIFEXITED(st) && WEXITSTATUS(st) == 0 ? 0 : -1;
#else
	if (!rc.tee_on)
		return 0;
	fflush(stdout);
	fflush(stderr);
	_dup2(rc.out_fd, 1);
	_dup2(rc.err_fd, 2);
	WaitForMultipleObjects(2, rc.tee_th, TRUE, INFINITE);
	CloseHandle(rc.tee_th[0]);
	CloseHandle(rc.tee_th[1]);
	rc.tee_on = 0;
	return (rc.tee_out.bad || rc.tee_err.bad) ? -1 : 0;
#endif
}

static void close_notes_fd(void)
{
	if (rc.notes_fd >= 0) {
		close_fd(rc.notes_fd);
		rc.notes_fd = -1;
	}
}

static void close_saved_fds(void)
{
	if (rc.out_fd >= 0) {
		close_fd(rc.out_fd);
		rc.out_fd = -1;
	}
	if (rc.err_fd >= 0) {
		close_fd(rc.err_fd);
		rc.err_fd = -1;
	}
}

static void drop_tmp(void)
{
	close_notes_fd();
	unlink_file(rc.notes_path);
	unlink_file(rc.stdout_path);
	unlink_file(rc.stderr_path);
}

/* any way out of a run that was not kept (an error, exit): the streams whole, nothing left behind */
static void at_exit(void)
{
	if (!rc.on || ctil_pid() != rc.owner)
		return;
	streams_back();
	close_saved_fds();
	drop_tmp();
	rc.on = 0;
}

static int open_tmp(const char *path, int append)
{
#ifdef CTIL_HAVE_FORK
	int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | (append ? O_APPEND : 0), 0666);
#else
	int fd = _open(path, _O_WRONLY | _O_CREAT | _O_TRUNC | _O_BINARY | (append ? _O_APPEND : 0), _S_IREAD | _S_IWRITE);
#endif
	if (fd < 0)
		die("--cache %s: cannot write %s", rc.dir, path);
	return fd;
}

int runcache_take(const char *dir, long max_mib, const char *mode, const char *out, const char *resolutes,
		  const char *prefix, int nfiles, char **files)
{
	ctil_sha256 s, paths;
	unsigned char self[32];
	char *inputs, *text, *p, *end;
	size_t n;
	int i, fout, ferr;
#ifdef CTIL_HAVE_FORK
	DIR *d = opendir(dir);
	int pout[2], perr[2];
	if (!d)
		die("--cache %s: cannot list the folder (%s)", dir, strerror(errno));
	closedir(d);
#else
	DWORD attr = GetFileAttributesA(dir);
	HANDLE h_out_r = NULL, h_out_w = NULL, h_err_r = NULL, h_err_w = NULL;
	int wout, werr;
	if (attr == INVALID_FILE_ATTRIBUTES || !(attr & FILE_ATTRIBUTE_DIRECTORY))
		die("--cache %s: cannot list the folder (%s)", dir,
		    attr == INVALID_FILE_ATTRIBUTES ? "no such folder" : "not a folder");
#endif
	rc.t0 = ctil_now_us();
	if (!ctil_self_digest(self))
		die("--cache %s: ctil cannot read its own binary (/proc/self/exe, nor %s): no key for this run", dir,
		    ctil_argv0 ? ctil_argv0 : "a path it was started by");
	ctil_sha_init(&s);
	add_bytes(&s, RUN_MAGIC, sizeof RUN_MAGIC);
	add_bytes(&s, self, sizeof self);
	add_bytes(&s, mode, strlen(mode));
	add_bytes(&s, resolutes, strlen(resolutes));
	add_bytes(&s, prefix, strlen(prefix));
	/* the options a run's output may show, with their last values (main.c's key_option: --gc-stats, --gc-stress,
	 * --independent, --indep-debug, --plan-debug and any option added later); --workers is none, the output is the
	 * same with any count. The --set values are keyed by the Lisp's reads of them (%SETTING: ctil_note_setting) */
	add_bytes(&s, ctil_opt.keyed ? ctil_opt.keyed : "", ctil_opt.keyed ? strlen(ctil_opt.keyed) : 0);
	if (out && ctil_opt.emit_parts > 1) {
		char sh[4096];
		const char *base = sh;
		size_t j;
		ctil_part_path(out, -1, sh, sizeof sh);
		for (j = 0; sh[j]; j++)
			if (sh[j] == '/' || sh[j] == '\\')
				base = sh + j + 1;
		add_bytes(&s, base, strlen(base));
	}
	rc.loaded = s;
	ctil_sha_init(&paths);
	rc.files = malloc((size_t)nfiles * sizeof *rc.files);
	if (!rc.files)
		die("--cache %s: no memory for the list of the files ctil was started with%s", dir, "");
	for (i = 0; i < nfiles; i++) {
		unsigned char *bytes = ctil_read_whole(files[i], &n);
		if (!bytes && ctil_cache_verify) {
			say("ctil: --cache-verify: cannot read %s: nothing to verify\n", files[i], "");
			exit(3);
		}
		if (!bytes)
			return 0; /* the load says what it cannot read: a run that fails, not kept */
		add_file(&s, files[i], bytes, n);
		add_bytes(&paths, files[i], strlen(files[i]));
		rc.files[i] = files[i];
		free(bytes);
	}
	rc.nfiles = nfiles;
	ctil_sha_end(&s, rc.key);
	ctil_sha_hex(rc.key, rc.key_hex);
	ctil_sha_end(&paths, self);
	ctil_sha_hex(self, rc.paths_hex);
	rc.dir = dir, rc.out = out, rc.max_mib = max_mib;

	/* a kept run of this key whose every other input reads now as it read then */
	inputs = path_of(dir, rc.key_hex, ".inputs");
	text = (char *)ctil_read_whole(inputs, &n);
	if (text) {
		const size_t magic = strlen(INPUTS_MAGIC);
		if (n < magic || memcmp(text, INPUTS_MAGIC, magic))
			die("the run cache's %s does not start as a list of this ctil's cache (\"ctil runs 1\"): remove it%s",
			    inputs, "");
		for (p = text + magic, end = text + n; p < end;) {
			char *stop, name[65], state[65];
			note *v = NULL;
			long k, count = 0;
			int same = 1;
			if (end - p < 4 + 64 + 1 || memcmp(p, "run ", 4) || p[4 + 64] != '\n')
				die("the run cache's %s holds a line that is none of a list's (\"run\" and a result's name): "
				    "remove it%s", inputs, "");
			memcpy(name, p + 4, 64);
			name[64] = 0;
			p += 4 + 64 + 1;
			for (stop = p; stop < end && (stop + 4 > end || memcmp(stop, "end\n", 4));) {
				char *nl = memchr(stop, '\n', (size_t)(end - stop));
				stop = nl ? nl + 1 : end;
			}
			if (ctil_cache_verify && !rc.verify_name[0]) { /* the lines, before notes_of cuts them */
				free(rc.verify_notes);
				rc.verify_notes = malloc((size_t)(stop - p) + 1);
				if (!rc.verify_notes)
					die("--cache %s: no memory for the list of %s", dir, name);
				memcpy(rc.verify_notes, p, (size_t)(stop - p));
				rc.verify_notes[stop - p] = 0;
			}
			if (stop >= end || (count = notes_of(p, stop, &v)) < 0)
				die("the run cache's %s holds a run's inputs that do not end, or a line that is none of "
				    "\"kind TAB state TAB name\": remove it%s", inputs, "");
			for (k = 0; k < count && same; k++) {
				if (!strcmp(v[k].kind, "cmd"))
					continue; /* how the run was started: no input */
				state_now(v[k].kind, v[k].name, state);
				same = !strcmp(state, v[k].state);
			}
			free(v);
			if (same && ctil_cache_verify && !rc.verify_name[0] && result_there(dir, name))
				memcpy(rc.verify_name, name, 65); /* the result this run is held to */
			else if (same && !ctil_cache_verify && take_result(dir, name, mode, out, inputs))
				return 1;
			p = stop + 4;
		}
		free(text);
	}
	free(inputs);
	if (ctil_cache_verify && !rc.verify_name[0]) {
		say("ctil: --cache-verify: %s keeps no run of these inputs that reads as it read then: "
		    "nothing to verify%s\n", dir, "");
		exit(3);
	}

	/* none: this run goes on, noted and copied */
	rc.notes_path = tmp_of(dir, rc.key_hex, ".notes");
	rc.stdout_path = tmp_of(dir, rc.key_hex, ".stdout");
	rc.stderr_path = tmp_of(dir, rc.key_hex, ".stderr");
	rc.notes_fd = open_tmp(rc.notes_path, 1);
	fout = open_tmp(rc.stdout_path, 0);
	ferr = open_tmp(rc.stderr_path, 0);
	fflush(stdout);
	fflush(stderr);
#ifdef CTIL_HAVE_FORK
	rc.out_fd = dup(1);
	rc.err_fd = dup(2);
	if (rc.out_fd < 0 || rc.err_fd < 0 || pipe(pout) != 0 || pipe(perr) != 0)
		die("--cache %s: no pipes for the copy of the streams (%s)", dir, strerror(errno));
	rc.tee = fork();
	if (rc.tee < 0)
		die("--cache %s: no process for the copy of the streams (%s)", dir, strerror(errno));
	if (rc.tee == 0) {
		close(pout[1]);
		close(perr[1]);
		close(rc.notes_fd);
		close(rc.out_fd);
		close(rc.err_fd);
		tee_run(pout[0], perr[0], fout, ferr);
	}
	close(pout[0]);
	close(perr[0]);
	close(fout);
	close(ferr);
	dup2(pout[1], 1);
	dup2(perr[1], 2);
	close(pout[1]);
	close(perr[1]);
#else
	rc.out_fd = _dup(1);
	rc.err_fd = _dup(2);
	if (rc.out_fd < 0 || rc.err_fd < 0 || !CreatePipe(&h_out_r, &h_out_w, NULL, 65536) ||
	    !CreatePipe(&h_err_r, &h_err_w, NULL, 65536))
		die("--cache %s: no pipes for the copy of the streams%s", dir, "");
	wout = _open_osfhandle((intptr_t)h_out_w, _O_WRONLY | _O_TEXT);
	werr = _open_osfhandle((intptr_t)h_err_w, _O_WRONLY | _O_TEXT);
	if (wout < 0 || werr < 0)
		die("--cache %s: no pipes for the copy of the streams%s", dir, "");
	_dup2(wout, 1);
	_dup2(werr, 2);
	_close(wout);
	_close(werr);
	rc.tee_out.in_h = h_out_r;
	rc.tee_out.orig_h = (HANDLE)(intptr_t)_get_osfhandle(rc.out_fd);
	rc.tee_out.file_fd = fout;
	rc.tee_out.bad = 0;
	rc.tee_err.in_h = h_err_r;
	rc.tee_err.orig_h = (HANDLE)(intptr_t)_get_osfhandle(rc.err_fd);
	rc.tee_err.file_fd = ferr;
	rc.tee_err.bad = 0;
	rc.tee_th[0] = CreateThread(NULL, 0, tee_thread, &rc.tee_out, 0, NULL);
	rc.tee_th[1] = CreateThread(NULL, 0, tee_thread, &rc.tee_err, 0, NULL);
	if (!rc.tee_th[0] || !rc.tee_th[1]) {
		_dup2(rc.out_fd, 1);
		_dup2(rc.err_fd, 2);
		die("--cache %s: no thread for the copy of the streams%s", dir, "");
	}
	rc.tee_on = 1;
#endif
	rc.owner = ctil_pid();
	rc.on = 1;
	atexit(at_exit);
	return 0;
}

static void unkept(const char *why, const char *a)
{
	if (ctil_cache_verify) { /* the kept run was kept: this one would not be */
		char text[1200];
		snprintf(text, sizeof text, why, a);
		close_saved_fds();
		drop_tmp();
		rc.on = 0;
		die("--cache-verify: the run cache keeps %s for these inputs, and this run would not be kept: %s",
		    rc.verify_name, text);
	}
	say("ctil: this run is not kept in the run cache: ", "", "");
	say(why, a, "");
	say("\n", "", "");
	close_saved_fds();
	drop_tmp();
	rc.on = 0;
}

/* how this run was started, as the lines that end its run in the key's list (F): its time, the searches it took
 * from their cache, the folder and each argument. None when ctil has no command line, or an argument or the
 * folder holds a newline: a line could not say it */
static void cmd_lines(FILE *f)
{
	char cwd[CTIL_LISP_PATH_MAX];
	int i;
#ifdef CTIL_HAVE_FORK
	if (!getcwd(cwd, sizeof cwd))
#else
	if (!_getcwd(cwd, (int)sizeof cwd))
#endif
		return;
	if (!rc.cmd_argv || strchr(cwd, '\n'))
		return;
	for (i = 0; i < rc.cmd_argc; i++)
		if (strchr(rc.cmd_argv[i], '\n'))
			return;
	fprintf(f, "cmd\tus\t%llu\ncmd\tsearch\t%ld\ncmd\tcwd\t%s\n", (unsigned long long)(ctil_now_us() - rc.t0),
		rc.searches, cwd);
	for (i = 0; i < rc.cmd_argc; i++)
		fprintf(f, "cmd\targ\t%s\n", rc.cmd_argv[i]);
}

/* the first line of A that B has not (each a text of whole lines; a "cmd" line of either is none), into OUT with
 * its tabs as spaces: 1, else 0 */
static int line_not_in(const char *a, const char *b, char *out, size_t cap)
{
	size_t nb = strlen(b);
	while (*a) {
		const char *nl = strchr(a, '\n'), *q = b;
		size_t m = nl ? (size_t)(nl - a) + 1 : strlen(a);
		int found = !strncmp(a, "cmd\t", 4);
		while (!found && q && (size_t)(q - b) + m <= nb) {
			found = !memcmp(q, a, m);
			q = strchr(q, '\n');
			q = q ? q + 1 : NULL;
		}
		if (!found && m > 1) {
			snprintf(out, cap, "%.*s", (int)(nl ? m - 1 : m), a);
			for (; *out; out++)
				if (*out == '\t')
					*out = ' ';
			return 1;
		}
		a += m;
	}
	return 0;
}

/* V's N notes (sorted) as the key's list has them: each kind and name once */
static char *notes_text(const note *v, long n)
{
	size_t len = 1;
	long i;
	char *t, *p;
	for (i = 0; i < n; i++)
		len += strlen(v[i].kind) + strlen(v[i].state) + strlen(v[i].name) + 3;
	p = t = malloc(len);
	if (!t)
		die("--cache %s: no memory for the notes of %s", rc.dir, rc.notes_path);
	*p = 0;
	for (i = 0; i < n; i++)
		if (!i || strcmp(v[i].kind, v[i - 1].kind) || strcmp(v[i].name, v[i - 1].name))
			p += sprintf(p, "%s\t%s\t%s\n", v[i].kind, v[i].state, v[i].name);
	return t;
}

/* --cache-verify: the first input of the kept run's list (LIST) that reads another way now than the list says, into
 * OUT: 1, else 0. The run began when each read as the list says (runcache_take): one that reads otherwise now
 * changed while the run ran */
static int input_moved(const char *list, char *out, size_t cap)
{
	const char *p = list;
	while (*p) {
		const char *nl = strchr(p, '\n'), *e = nl ? nl : p + strlen(p), *t1 = memchr(p, '\t', (size_t)(e - p)),
			   *t2 = t1 ? memchr(t1 + 1, '\t', (size_t)(e - t1 - 1)) : NULL;
		if (t2 && strncmp(p, "cmd\t", 4)) {
			char kind[64], state[65], name[CTIL_LISP_PATH_MAX];
			if ((size_t)(t1 - p) < sizeof kind && (size_t)(t2 - t1 - 1) < sizeof state &&
			    (size_t)(e - t2 - 1) < sizeof name) {
				memcpy(kind, p, (size_t)(t1 - p));
				kind[t1 - p] = 0;
				memcpy(state, t1 + 1, (size_t)(t2 - t1 - 1));
				state[t2 - t1 - 1] = 0;
				memcpy(name, t2 + 1, (size_t)(e - t2 - 1));
				name[e - t2 - 1] = 0;
				{
					char now[65];
					state_now(kind, name, now);
					if (strcmp(now, state)) {
						snprintf(out, cap, "%s %s", kind, name);
						return 1;
					}
				}
			}
		}
		p = nl ? nl + 1 : e;
	}
	return 0;
}

/* --cache-verify: this run (its result NAME: EMITTED, NO bytes of the file, SOUT, NS of stdout; V, N what it
 * read besides) held to the kept result rc.verify_name. An input of the kept run that changed while this run ran
 * (another tree's checkout) leaves nothing to verify (exit 3). The same: said on stderr. Another: an error that names
 * the kept result and this run's bytes (<kept>.differs), or an input one read and the other did not */
static void verify_end(const char *name, const unsigned char *emitted, size_t no, const unsigned char *sout,
		       size_t ns, const note *v, long n)
{
	char *kept = path_of(rc.dir, rc.verify_name, ".run"), line[600], what[700];
	size_t nk, at, ks, ke;
	long long ko;
	unsigned char *k = ctil_read_whole(kept, &nk);
	close_saved_fds();
	drop_tmp();
	rc.on = 0;
	if (!k) {
		say("ctil: --cache-verify: %s went while this run ran: nothing to verify\n", kept, "");
		exit(3);
	}
	run_parts(kept, k, nk, &ko, &at, &ks, &ke);
	if (rc.verify_notes && input_moved(rc.verify_notes, line, sizeof line)) {
		say("ctil: --cache-verify: %s reads another way than when this run began: it changed while the run ran, "
		    "nothing to verify%s\n", line, "");
		exit(3);
	}
	if ((ko >= 0) != (rc.out != NULL) || (ko >= 0 && ((size_t)ko != no || memcmp(k + at, emitted, no))) ||
	    ks != ns || memcmp(k + at + (ko < 0 ? 0 : (size_t)ko), sout, ns)) {
		char *mine = path_of(rc.dir, rc.verify_name, ".differs");
		FILE *f = fopen(mine, "wb");
		if (f) {
			if (emitted)
				fwrite(emitted, 1, no, f);
			fwrite(sout, 1, ns, f);
			fclose(f);
		}
		die("--cache-verify: this run gave other bytes than the run cache keeps for its inputs: %s has the "
		    "kept result, %s this run's (the emitted file, then stdout); an input of the run is not in its key",
		    kept, mine);
	}
	if (strcmp(name, rc.verify_name)) {
		char *mine = notes_text(v, n);
		const char *theirs = rc.verify_notes ? rc.verify_notes : "";
		if (line_not_in(theirs, mine, line, sizeof line))
			snprintf(what, sizeof what, "the kept run read \"%s\", this run did not", line);
		else if (line_not_in(mine, theirs, line, sizeof line))
			snprintf(what, sizeof what, "this run read \"%s\", the kept run did not", line);
		else
			snprintf(what, sizeof what, "the paths of the files ctil was started with");
		die("--cache-verify: this run gave the bytes of %s but read other inputs: %s; what a run reads must "
		    "follow from its key", kept, what);
	}
	say("ctil: --cache-verify: this run gave the bytes the run cache keeps: %s\n", kept, "");
	free(k);
	free(kept);
}

void runcache_keep(void)
{
	unsigned char now[32], *emitted = NULL, *sout = NULL, *serr = NULL, *old;
	char *text, *result, *tmp, *inputs, name[65], head[160];
	size_t ntext, no = 0, ns, ne, nold;
	ctil_sha256 s;
	note *v = NULL;
	long count, k, j, searches = 0;
	int fd, copied;
	if (!rc.on || ctil_pid() != rc.owner)
		return;
	copied = streams_back();
	close_notes_fd();
	if (copied != 0) {
		unkept("the copy of its streams did not end well (%s)", rc.stdout_path);
		return;
	}
	ctil_sha_end(&rc.loaded, now);
	if (memcmp(now, rc.key, 32)) {
		if (ctil_cache_verify) { /* another tree's checkout, say: no fault of the kept run's */
			close_saved_fds();
			drop_tmp();
			rc.on = 0;
			say("ctil: --cache-verify: a file ctil was started with changed while it ran: nothing to verify%s%s\n",
			    "", "");
			exit(3);
		}
		unkept("a file ctil was started with changed while it ran, or was loaded another number of times%s", "");
		return;
	}
	if (rc.out && !(emitted = pack_emitted(rc.out, &no)))
		die("--cache %s: cannot read %s back to keep it", rc.dir, rc.out);
	sout = ctil_read_whole(rc.stdout_path, &ns);
	serr = ctil_read_whole(rc.stderr_path, &ne);
	if (!sout || !serr)
		die("--cache %s: cannot read the copy of the streams (%s)", rc.dir, rc.stdout_path);
	text = (char *)ctil_read_whole(rc.notes_path, &ntext);
	if (!text)
		die("--cache %s: cannot read %s", rc.dir, rc.notes_path);
	if ((emitted && names_a_folder(emitted, no)) || names_a_folder(sout, ns) || names_a_folder(serr, ne)) {
		/* one more input: where the files are */
		static const char line[] = "paths\t%s\tthe paths of the files ctil was started with\n";
		char *more = realloc(text, ntext + sizeof line + 64);
		if (!more)
			die("--cache %s: no memory for the notes of %s", rc.dir, rc.notes_path);
		text = more;
		ntext += (size_t)sprintf(text + ntext, line, rc.paths_hex);
	}
	count = notes_of(text, text + ntext, &v);
	if (count < 0)
		die("--cache %s: %s holds a line that is no note", rc.dir, rc.notes_path);
	for (k = j = 0; k < count; k++) /* the searches taken from their cache: counted, no input */
		if (!strcmp(v[k].kind, "search"))
			searches++;
		else
			v[j++] = v[k];
	count = j;
	rc.searches = searches;
	qsort(v, (size_t)count, sizeof *v, note_cmp);
	ctil_sha_init(&s);
	add_bytes(&s, rc.key, sizeof rc.key);
	for (k = 0; k < count; k++) {
		if (!strcmp(v[k].kind, "wrote")) {
			unkept("its Lisp opened %s for writing, which a run taken from the cache would not write", v[k].name);
			return;
		}
		if (!strcmp(v[k].kind, "unkept")) {
			unkept("%s", v[k].name);
			return;
		}
		if (k && !strcmp(v[k].kind, v[k - 1].kind) && !strcmp(v[k].name, v[k - 1].name)) {
			if (strcmp(v[k].state, v[k - 1].state)) {
				unkept("%s read two ways in the one run", v[k].name);
				return;
			}
			continue; /* read again, the same */
		}
		add_bytes(&s, v[k].kind, strlen(v[k].kind));
		add_bytes(&s, v[k].state, strlen(v[k].state));
		add_bytes(&s, v[k].name, strlen(v[k].name));
	}
	ctil_sha_end(&s, now);
	ctil_sha_hex(now, name);
	if (ctil_cache_verify) {
		verify_end(name, emitted, no, sout, ns, v, count);
		free(emitted);
		free(sout);
		free(serr);
		free(v);
		free(text);
		return;
	}

	result = path_of(rc.dir, name, ".run");
	old = ctil_read_whole(result, &nold);
	if (old) {
		/* another run with the same inputs got here first: the same bytes, or one of the two is wrong */
		size_t at, os, oe;
		long long oo;
		run_parts(result, old, nold, &oo, &at, &os, &oe);
		if ((oo >= 0) != (rc.out != NULL) || (oo >= 0 && ((size_t)oo != no || memcmp(old + at, emitted, no))) ||
		    os != ns || memcmp(old + at + (oo < 0 ? 0 : (size_t)oo), sout, ns)) {
			char *mine = path_of(rc.dir, name, ".differs");
			FILE *f = fopen(mine, "wb");
			if (f) {
				if (emitted)
					fwrite(emitted, 1, no, f);
				fwrite(sout, 1, ns, f);
				fclose(f);
			}
			close_saved_fds();
			drop_tmp();
			rc.on = 0;
			die("two runs with the same inputs gave different results: the run cache's %s has one, %s holds "
			    "this run's (the emitted file, then stdout); ctil's result must follow from its inputs alone",
			    result, mine);
		}
		free(old);
	} else {
		tmp = tmp_of(rc.dir, name, ".run");
		fd = open_tmp(tmp, 0);
		snprintf(head, sizeof head, RUN_MAGIC " %lld %llu %llu\n", rc.out ? (long long)no : -1LL,
			 (unsigned long long)ns, (unsigned long long)ne);
		if (write_all_fd(fd, head, strlen(head)) < 0 || (emitted && write_all_fd(fd, emitted, no) < 0) ||
		    write_all_fd(fd, sout, ns) < 0 || write_all_fd(fd, serr, ne) < 0 || close_fd(fd) != 0 ||
		    replace_file(tmp, result) != 0) {
			unlink_file(tmp);
			die("--cache %s: cannot write %s", rc.dir, result);
		}
		free(tmp);
	}
	free(emitted);
	free(sout);
	free(serr);

	/* the key's list: the runs it had, without this result's older line, then this run */
	inputs = path_of(rc.dir, rc.key_hex, ".inputs");
	tmp = tmp_of(rc.dir, rc.key_hex, ".inputs");
	{
		size_t nin;
		char *had = (char *)ctil_read_whole(inputs, &nin), *p, *end;
		FILE *f = fopen(tmp, "wb");
		const size_t magic = strlen(INPUTS_MAGIC);
		if (!f)
			die("--cache %s: cannot write %s", rc.dir, tmp);
		fputs(INPUTS_MAGIC, f);
		if (had && nin >= magic && !memcmp(had, INPUTS_MAGIC, magic))
			for (p = had + magic, end = had + nin; p < end;) {
				char *stop = p;
				while (stop < end && (stop + 4 > end || memcmp(stop, "end\n", 4) || (stop > p && stop[-1] != '\n'))) {
					char *nl = memchr(stop, '\n', (size_t)(end - stop));
					stop = nl ? nl + 1 : end;
				}
				if (stop >= end)
					break; /* a list cut short keeps the runs that are whole */
				stop += 4;
				if (!((size_t)(stop - p) > 4 + 64 && !memcmp(p, "run ", 4) && !memcmp(p + 4, name, 64)))
					fwrite(p, 1, (size_t)(stop - p), f);
				p = stop;
			}
		free(had);
		fprintf(f, "run %s\n", name);
		for (k = 0; k < count; k++)
			if (!k || strcmp(v[k].kind, v[k - 1].kind) || strcmp(v[k].name, v[k - 1].name))
				fprintf(f, "%s\t%s\t%s\n", v[k].kind, v[k].state, v[k].name);
		cmd_lines(f);
		fputs("end\n", f);
		if (ferror(f) || fclose(f) != 0 || replace_file(tmp, inputs) != 0) {
			unlink_file(tmp);
			die("--cache %s: cannot write %s", rc.dir, inputs);
		}
	}
	free(tmp);
	free(v);
	free(text);
	drop_tmp();
	if (rc.max_mib > 0 && sweep(rc.dir, rc.max_mib, result)) {
		char lim[64];
		snprintf(lim, sizeof lim, "%ld", rc.max_mib);
		say("ctil: this run is not kept in the run cache: %s alone is over --cache-max %s MiB\n", result, lim);
	} else
		say("ctil: this run is kept in the run cache: %s\n", result, "");
	close_saved_fds();
	rc.on = 0;
	free(result);
	free(inputs);
}

#endif
