/* unix.c - the unix resolute's out-of-line host functions and start-up.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE  /* Darwin: mincore, MAP_ANON, mkdtemp, pthread_cond_timedwait_relative_np under -std=c99 */
#endif
#if defined(__FreeBSD__)
/* FreeBSD: _XOPEN_SOURCE leaves __BSD_VISIBLE 0 (sys/_visible.h), which hides mincore, MAP_ANON,
 * memfd_create and MFD_CLOEXEC; the program asks for the BSD environment as well */
#define __BSD_VISIBLE 1
#endif
#define _XOPEN_SOURCE 700 /* glibc: nftw / FTW_DEPTH / FTW_PHYS under -std=c99 */
#define _DEFAULT_SOURCE   /* glibc: mmap flags and clock_gettime under -std=c99 */
#define _FILE_OFFSET_BITS 64
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <inttypes.h>
#include <limits.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <setjmp.h>
#include <signal.h>
#if !defined(__xspe_cc__) && (defined(__linux__) || defined(__APPLE__) || defined(__FreeBSD__)) && \
    (defined(__x86_64__) || defined(__aarch64__)) && (!defined(__ANDROID__) || __ANDROID_API__ >= 21)
#include <sys/ucontext.h>
#endif
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/resource.h>
#ifndef __ANDROID__
#include <sys/shm.h>
#endif
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#ifndef __xspe_cc__
#include <sys/un.h>
#include <sys/utsname.h>
#endif
#include <sys/wait.h>
#if defined(__linux__)
#include <sys/prctl.h>
#include <sys/syscall.h>
#ifndef __xspe_cc__
#include <sys/auxv.h>
#endif
#endif
#if defined(__FreeBSD__) || defined(__DragonFly__)
#include <sys/sysctl.h>
#endif
#if defined(__FreeBSD__)
#include <sys/param.h>
#include <sys/cpuset.h>
#include <sys/thr.h>
#endif
#if defined(__APPLE__) || (defined(__ANDROID__) && (!defined(__ANDROID_API__) || __ANDROID_API__ >= 21))
#include <dlfcn.h>
#endif
#if defined(__ANDROID__) && (!defined(__ANDROID_API__) || __ANDROID_API__ >= 21)
/* Weak-reference dladdr so static Android CLI binaries (xcc, cbcaot_a64 linked with -static,
   where Bionic omits dladdr) link cleanly and fall through to /proc/self/exe. */
#pragma weak dladdr
#endif
#if defined(__APPLE__)
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld.h>
#include <pthread/qos.h>
#endif
#include <time.h>
#include <unistd.h>
#if defined(__x86_64__) || defined(__i386__)
#include <cpuid.h>       /* the waits: MONITORX */
#include <x86intrin.h>   /* the waits: rdtsc, lfence, pause */
#endif

#include "ctilrt.h"
#include "cpuidrt.h"   /* host_cpuid, host_auxv/a64 features (src/lib/hosts.lisp) */
#include "cputoport.h" /* host_cputopo_* runtime sysfs cluster probe */
#include "unix.h"
#include "../common/wmem_watch.h"
#include "../common/async_wmem_watch.h"
#if !CTIL_WMEM_NATIVE
/* a guarded page lies past the bit sets: host_wmem_valid cannot answer for such a range from them */
static uint32_t wmem_guard_hi_active = 0u;
#endif
#include "../common/page_watch.h"
static size_t wmem_page_size = 0u; /* cached once; fault handler reads in one access */
static pthread_mutex_t wmem_watch_lock = PTHREAD_MUTEX_INITIALIZER;
static struct async_wmem_watch unix_wmem_rearm;
static int unix_wmem_rearm_init;

static inline uint64_t unix_wmem_page_size(void)
{
	size_t p = __atomic_load_n(&wmem_page_size, __ATOMIC_ACQUIRE);
	if (!p) {
		long sp = sysconf(_SC_PAGESIZE);
		p = (sp >= 4096L && (((size_t)sp & ((size_t)sp - 1u)) == 0u)) ? (size_t)sp : 4096u;
		__atomic_store_n(&wmem_page_size, p, __ATOMIC_RELEASE);
	}
	return (uint64_t)p;
}

static void unix_wmem_rearm_shutdown(void)
{
	if (__atomic_load_n(&unix_wmem_rearm_init, __ATOMIC_ACQUIRE))
		async_wmem_watch_stop(&unix_wmem_rearm);
}
#include "ntsync.h"    /* host_ntsync_* /dev/ntsync multi-object syncpoint wait */
#define CTIL_DARWINW_USYNC_IMPL 1
#include "darwinw.h"   /* Darwin Mach waits & XNU __ulock_wait/__ulock_wake syncpoints */
#include "setting.h" /* the settings the run was given: CTIL_N(setting)("FS_ROOT") */
#include "blobcache.h" /* host_blobcache_* shared persistent blob cache */
#include "gfx_cache.h" /* host_gfxcache_* unified growable DOA graphics cache & retire queues */
#include "chainrec.h"  /* the offsets of the record that recompiled blocks are given */
#include "../dirent_cache.h"
#include "../statedir.h"
#if !defined(CTIL_AUDIO_HOST) && defined(CTIL_HAVE_SDL3)
#define CTIL_AUDIO_SDL3 1   /* a build that names no audio host (a test's): SDL 3's, as before the option */
#endif
#include "pcmhost.h"   /* the build's audio device host, if any (XSPE_AUDIO_HOST) */
#include "audstretch.h"
#ifdef CTIL_HAVE_SDL3
#include "sdl3.h"
#endif
/* the kit's table (cmake/hostisa.cmake): the window's `guest' choice decides whether display memory is shared
   (host_fmem_display); framewait.h reads its frame rows */
#ifdef CTIL_HOSTISA_TABLE
#include CTIL_HOSTISA_TABLE
#endif
#if defined(__linux__)
#include <linux/udmabuf.h>
#endif
/* FreeBSD has no MAP_NORESERVE (it removed the flag; its anonymous mappings take memory when touched anyway) */
#ifndef MAP_NORESERVE
#define MAP_NORESERVE 0
#endif
#include "ctilvalloc.h"

uint8_t *CTIL_N(mem);
uint32_t CTIL_N(sched_wait_bucket_cnt)[64];
uint64_t CTIL_N(sched_epoch);
#if CTIL_SOFT_ALIAS
uint8_t **CTIL_N(fmem_soft);
uint8_t ***CTIL_N(wmem_soft);
size_t CTIL_N(wmem_soft_n);
#endif

/* a program's entry named on_trap (define-entry NAME "on_trap" ()): run once by a trap before the abort, so the program
   closes what the kernel's teardown of a dead process does not settle (a GPU's work in flight before its device: the
   i915 presenter's present-close). Weak: a program without one has nothing to close. A trap inside it aborts at once;
   one of another thread waits meanwhile, for the first one's abort ends it too */
__attribute__((weak)) void CTIL_N(on_trap)(void) {}
static void trap_cleanup(void)
{
	static int in_trap;
	static CTIL_TLS int mine;
	if (mine)
		return;
	if (__atomic_exchange_n(&in_trap, 1, __ATOMIC_ACQ_REL))
		for (;;)
			pause();
	mine = 1;
	fflush(stdout);
	CTIL_N(on_trap)();
	fflush(stdout);
}

#if CTIL_KIT_EBCDIC != CTIL_EXEC_EBCDIC
void CTIL_N(trap_host)(const char *what, const char *where)
{
	fflush(stdout);
	fprintf(stderr, CTIL_NAME ": trap: %s at %s\n", what, where);
	trap_cleanup();
	abort();
}
#endif

void CTIL_N(trap)(const char *what, const char *where)
{
	char wbuf[256], lbuf[256];
	fflush(stdout);
	fprintf(stderr, CTIL_NAME ": trap: %s at %s\n", ctil_kit_str(what, wbuf, sizeof wbuf),
		ctil_kit_str(where, lbuf, sizeof lbuf));
	trap_cleanup();
	abort();
}

/* where the console text goes: stdout, or stderr while it is an error's (host_console_error) */
static int console_error;
/* or the file a setting names (host_console_file) */
static FILE *console_file;
#define CONSOLE (console_error ? stderr : console_file ? console_file : stdout)
/* 1 while the text on stdout has not ended its line (a guest's console text that ends mid-line): host_fresh_line
   starts the next answer on a line of its own */
static int console_mid;

static void console_ends(int c)
{
	if (!console_error && !console_file)
		console_mid = c != '\n';
}

void CTIL_N(host_write_host_string)(const char *s)
{
	fputs(s, CONSOLE);
	if (*s)
		console_ends((unsigned char)s[strlen(s) - 1]);
}
void CTIL_N(host_write_string)(const char *s)
{
#if CTIL_KIT_EBCDIC == CTIL_EXEC_EBCDIC
	CTIL_N(host_write_host_string)(s);
#else
	int last = -1;
	while (*s) {
		last = (int)ctil_kit_to_host_byte((uint8_t)*s++);
		putc(last, CONSOLE);
	}
	if (last >= 0)
		console_ends(last);
#endif
}
void CTIL_N(host_write_buf)(const char *s, uint32_t n)
{
	if (n == 0)
		return;
#if CTIL_KIT_EBCDIC == CTIL_EXEC_EBCDIC
	fwrite(s, 1, n, CONSOLE);
	console_ends((unsigned char)s[n - 1]);
#else
	int last = 0;
	for (uint32_t i = 0; i < n; i++) {
		last = (int)ctil_kit_to_host_byte((uint8_t)s[i]);
		putc(last, CONSOLE);
	}
	console_ends(last);
#endif
}

void CTIL_N(host_fresh_line)(void)
{
	if (console_mid) {
		putc('\n', stdout);
		console_mid = 0;
	}
}

/* The file the setting SETTING names (PATH), opened: one that does not open is said, with the option that gave
 * it, the path, why, and what the run does WITHOUT it */
static FILE *setting_file(const char *setting, const char *path, const char *mode, const char *without)
{
	FILE *f = fopen(path, mode);
	if (!f)
		fprintf(stderr, CTIL_NAME ": %s %s: cannot open it (%s): %s\n", CTIL_N(setting_said)(setting), path,
			strerror(errno), without);
	return f;
}

#if defined(CTIL_HAVE_SDL3) && defined(CTIL_AUDIO_SDL3)
/* V, the value of the setting NAME, whose one word is WORD -> 1 when it says WORD. Another word is said once,
 * with what the run does WITH it as it is */
static int setting_word(const char *name, const char *v, const char *word, int *said, const char *with)
{
	if (!v)
		return 0;
	if (!strcmp(v, word))
		return 1;
	if (!*said) {
		*said = 1;
		fprintf(stderr, CTIL_NAME ": %s %s: the one value it takes is %s: %s\n", CTIL_N(setting_said)(name), v,
			word, with);
	}
	return 0;
}
#endif

/* what a save state's load adds to the host's monotonic clock, so the guest's clock goes on from the saved one
 * on another boot (where the host's starts again from 0) */
#ifdef CTIL_ONE_THREAD
static int64_t guest_clock_shift_ns;

static inline int64_t guest_clock_shift_load(void)
{
	return guest_clock_shift_ns;
}

static inline void guest_clock_shift_store(int64_t v)
{
	guest_clock_shift_ns = v;
}
#elif UINTPTR_MAX > 0xFFFFFFFFu
static int64_t guest_clock_shift_ns;

static inline int64_t guest_clock_shift_load(void)
{
	return __atomic_load_n(&guest_clock_shift_ns, __ATOMIC_ACQUIRE);
}

static inline void guest_clock_shift_store(int64_t v)
{
	__atomic_store_n(&guest_clock_shift_ns, v, __ATOMIC_RELEASE);
}
#else
/* 32-bit hosts (including i486 without 8-byte lock-free atomics and ABIs with 4-byte-aligned int64_t):
 * use a 32-bit seqlock so reads stay lock-free without 8-byte atomic ops; writers serialize via 32-bit
 * CAS on the odd/even sequence counter, and readers must be non-signal-handler threads */
static uint32_t guest_clock_shift_seq;
static uint32_t guest_clock_shift_lo;
static uint32_t guest_clock_shift_hi;

static inline int64_t guest_clock_shift_load(void)
{
	uint32_t s1, s2, lo, hi;
	for (;;) {
		s1 = __atomic_load_n(&guest_clock_shift_seq, __ATOMIC_ACQUIRE);
		if (s1 & 1u)
			continue;
		lo = __atomic_load_n(&guest_clock_shift_lo, __ATOMIC_RELAXED);
		hi = __atomic_load_n(&guest_clock_shift_hi, __ATOMIC_RELAXED);
		__atomic_thread_fence(__ATOMIC_ACQUIRE);
		s2 = __atomic_load_n(&guest_clock_shift_seq, __ATOMIC_RELAXED);
		if (s1 == s2)
			return (int64_t)(((uint64_t)hi << 32) | (uint64_t)lo);
	}
}

static inline void guest_clock_shift_store(int64_t v)
{
	uint64_t u = (uint64_t)v;
	uint32_t s = __atomic_load_n(&guest_clock_shift_seq, __ATOMIC_RELAXED);
	for (;;) {
		s &= ~1u;
		if (__atomic_compare_exchange_n(&guest_clock_shift_seq, &s, s + 1u,
		                                1, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED))
			break;
	}
	__atomic_thread_fence(__ATOMIC_RELEASE);
	__atomic_store_n(&guest_clock_shift_lo, (uint32_t)u, __ATOMIC_RELAXED);
	__atomic_store_n(&guest_clock_shift_hi, (uint32_t)(u >> 32), __ATOMIC_RELAXED);
	__atomic_store_n(&guest_clock_shift_seq, s + 2u, __ATOMIC_RELEASE);
}
#endif

/* the guest's clock: the host's monotonic nanoseconds, shifted */
static uint64_t guest_clock_ns(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec +
	       (uint64_t)guest_clock_shift_load();
}

static uint64_t guest_clock_ticks(uint32_t hz)
{
	uint64_t ns = guest_clock_ns();
	return ns / 1000000000u * hz + ns % 1000000000u * hz / 1000000000u;
}

#if defined(__x86_64__) && defined(__SIZEOF_INT128__)
static pthread_once_t host_tsc_once = PTHREAD_ONCE_INIT;
static uint64_t host_tsc_hz;

static void host_tsc_calibrate(void)
{
	unsigned a, b, c, d;
	uint64_t t0, k0, t1, k1, dt;
	struct timespec sl;
	if (!__get_cpuid(0x80000007u, &a, &b, &c, &d) || !(d & (1u << 8)))
		return;
	t0 = guest_clock_ns();
	k0 = __rdtsc();
	sl.tv_sec = 0;
	sl.tv_nsec = 5000000;
	nanosleep(&sl, NULL);
	t1 = guest_clock_ns();
	k1 = __rdtsc();
	dt = t1 - t0;
	if (dt >= 1000000u && k1 > k0) {
		__extension__ unsigned __int128 num = (unsigned __int128)(k1 - k0) * 1000000000u;
		host_tsc_hz = (uint64_t)(num / dt);
	}
}
#endif

uint64_t CTIL_N(host_tsc)(void)
{
#if defined(__x86_64__)
	return __rdtsc();
#elif defined(__aarch64__) && !defined(__xspe_cc__)
	uint64_t v;
	__asm__ volatile("mrs %0, cntvct_el0" : "=r"(v));
	return v;
#else
	return guest_clock_ns();
#endif
}

uint64_t CTIL_N(host_tsc_scale)(uint32_t hz)
{
#if defined(__x86_64__) && defined(__SIZEOF_INT128__)
	pthread_once(&host_tsc_once, host_tsc_calibrate);
	if (hz == 0 || host_tsc_hz <= (uint64_t)hz)
		return 0;
	__extension__ unsigned __int128 num = (unsigned __int128)hz << 64;
	return (uint64_t)(num / host_tsc_hz);
#else
	(void)hz;
	return 0;
#endif
}

uint64_t CTIL_N(host_tsc_offset)(uint32_t hz)
{
#if defined(__x86_64__) && defined(__SIZEOF_INT128__)
	uint64_t scale = CTIL_N(host_tsc_scale)(hz);
	uint64_t tb, tsc, scaled;
	if (scale == 0)
		return 0;
	tb = guest_clock_ticks(hz);
	tsc = __rdtsc();
	__extension__ scaled = (uint64_t)(((unsigned __int128)tsc * scale) >> 64);
	return tb - scaled;
#else
	(void)hz;
	return 0;
#endif
}

uint64_t CTIL_N(host_timebase)(void)
{
#if defined(__x86_64__) && defined(__SIZEOF_INT128__)
	if (host_tsc_hz > 79800000u) {
		static uint64_t tb_scale, tb_off;
		static int64_t tb_shift;
		static int tb_ready;
		int64_t shift = guest_clock_shift_load();
		if (!tb_ready || tb_shift != shift) {
			tb_scale = CTIL_N(host_tsc_scale)(79800000u);
			tb_off = CTIL_N(host_tsc_offset)(79800000u);
			tb_shift = shift;
			tb_ready = 1;
		}
		if (tb_scale != 0) {
			__extension__ uint64_t scaled = (uint64_t)(((unsigned __int128)__rdtsc() * tb_scale) >> 64);
			return scaled + tb_off;
		}
	}
#endif
	return guest_clock_ticks(79800000u);
}

#if defined(__x86_64__) && defined(__SIZEOF_INT128__)
static pthread_once_t host_a64_tsc_once = PTHREAD_ONCE_INIT;
static uint64_t host_a64_tsc_scale;
static uint64_t host_a64_tsc_off;
static int64_t host_a64_tsc_shift;
static int host_a64_tsc_state;

static void host_a64_tsc_init(void)
{
	int64_t shift = guest_clock_shift_load();
	uint64_t scale = CTIL_N(host_tsc_scale)(19200000u);
	if (scale != 0) {
		host_a64_tsc_scale = scale;
		host_a64_tsc_off = CTIL_N(host_tsc_offset)(19200000u);
		host_a64_tsc_shift = shift;
		__atomic_store_n(&host_a64_tsc_state, 1, __ATOMIC_RELEASE);
	} else {
		__atomic_store_n(&host_a64_tsc_state, 2, __ATOMIC_RELEASE);
	}
}
#endif

uint64_t CTIL_N(host_a64_counter)(uint32_t hz)
{
#if defined(__x86_64__) && defined(__SIZEOF_INT128__)
	if (__builtin_expect(hz == 19200000u, 1)) {
		int st = __atomic_load_n(&host_a64_tsc_state, __ATOMIC_ACQUIRE);
		if (__builtin_expect(st == 0, 0)) {
			pthread_once(&host_a64_tsc_once, host_a64_tsc_init);
			st = __atomic_load_n(&host_a64_tsc_state, __ATOMIC_ACQUIRE);
		}
		if (__builtin_expect(st == 1 &&
				guest_clock_shift_load() == host_a64_tsc_shift, 1)) {
			uint64_t tsc;
			__asm__ volatile("lfence" ::: "memory");
			tsc = __rdtsc();
			__extension__ uint64_t scaled = (uint64_t)(((unsigned __int128)tsc * host_a64_tsc_scale) >> 64);
			return scaled + host_a64_tsc_off;
		}
	}
#endif
	return guest_clock_ticks(hz);
}

/* the a57 model's 19.2 MHz (src/isa/a32/model/a57.lisp) */
uint64_t CTIL_N(host_a32_counter)(void) { return CTIL_N(host_a64_counter)(19200000u); }

/* ---- host files (src/lib/hosts.lisp) ---- */

/* the files a guest holds open at once: a PS5 game (Unity's asset bundles) holds more than 16 */
#define HOST_FILE_MAX 64
static int host_fd[HOST_FILE_MAX]; /* each the host descriptor + 1, 0 when free */
static int CTIL_N(argc);
static char **CTIL_N(argv);
static char last_opened[4096]; /* the host file opened last: the image a disc key is for */
#if defined(CTIL_FILE_MMAP)
static int filerd_cow_ok(const void *dst, uint64_t len);
#define FILERD_COW_OK(dst, len) filerd_cow_ok((dst), (len))
#endif
static void mem_watch_let(struct page_watch_call *c, const void *at, uint64_t bytes);
static void mem_watch_mapped(const void *at, uint64_t bytes);
#define FILERD_CALL struct page_watch_call
#define FILERD_LET(call, at, len) mem_watch_let((call), (at), (len))
#define FILERD_DONE(call) page_watch_done(call)
#define FILERD_MAPPED(dst, len) mem_watch_mapped((dst), (len))
#include "filerd.h"             /* the reads' form (XSPE_FILE_HOST) */
#include "filerd_xform.h"       /* lazy fault-handler page-transform & OS eviction */

/* the LEN guest bytes at EA (ASCII) as a NUL-terminated host string in BUF; 0 if too long */
static char *guest_string(uint32_t ea, uint32_t len, char *buf, size_t size)
{
	uint32_t i;
	if (len >= size)
		return NULL;
	for (i = 0; i < len; i++)
		buf[i] = (char)ctil_guest_to_host_byte(*CTIL_N(mem_at)((uint32_t)(ea + i)));
	buf[len] = 0;
	return buf;
}

/* copy N host-charset bytes from S into guest memory at EA (ASCII) */
static void guest_put_host_bytes(uint32_t ea, const char *s, uint32_t n)
{
#if !CTIL_EXEC_EBCDIC
	CTIL_N(mem_copy_to)(ea, (const uint8_t *)s, n);
#else
	for (uint32_t i = 0; i < n; i++)
		*CTIL_N(mem_at)((uint32_t)(ea + i)) = ctil_host_to_guest_byte((uint8_t)s[i]);
#endif
}

int32_t CTIL_N(host_file_open)(uint32_t path, uint32_t len)
{
	char name[4096];
	int h, fd;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_fd[h] != 0; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fd = open(name, O_RDONLY);
	if (fd < 0)
		return -1;
	host_fd[h] = fd + 1;
	snprintf(last_opened, sizeof last_opened, "%s", name);
	return h;
}

static int host_file_fd(uint32_t h) { return h < HOST_FILE_MAX ? host_fd[h] - 1 : -1; }

/* the file named by the LEN bytes at PATH made, or emptied, and opened for reading and writing -> a handle, -1
 * when it cannot be, -6 with every handle taken */
int32_t CTIL_N(host_file_create)(uint32_t path, uint32_t len)
{
	char name[4096];
	int h, fd;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_fd[h] != 0; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fd = open(name, O_RDWR | O_CREAT | O_TRUNC, 0666);
	if (fd < 0)
		return -1;
	host_fd[h] = fd + 1;
	dir_cache_bump();
	return h;
}

/* N guest bytes at EA written at OFF of file H, through a buffer -> the bytes written, -4 for a handle not open
 * for writing, -5 when the host refuses them */
int64_t CTIL_N(host_file_write)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	uint8_t buf[65536];
	uint32_t done = 0;
	int fd = host_file_fd(h);
	if (fd < 0)
		return -4;
	while (done < n) {
		uint32_t chunk = n - done > sizeof buf ? (uint32_t)sizeof buf : n - done, at = 0;
		CTIL_N(mem_copy_from)(buf, ea + done, chunk);
		while (at < chunk) {
			ssize_t w = pwrite(fd, buf + at, chunk - at, (off_t)(off + done + at));
			if (w < 0 && errno == EINTR)
				continue;
			if (w < 0 && errno == EBADF)
				return -4;
			if (w <= 0)
				return -5;
			at += (uint32_t)w;
		}
		done += chunk;
	}
	if (done > 0) {
		dir_cache_bump();
		filerd_forget(h); /* a map of the file holds its old bytes past its old end */
	}
	return (int64_t)done;
}

/* the existing file named by the LEN bytes at PATH opened for reading and writing, its bytes kept -> a handle, -1
 * when there is none or it cannot be written, -6 with every handle taken */
int32_t CTIL_N(host_file_open_rw)(uint32_t path, uint32_t len)
{
	char name[4096];
	int h, fd;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_fd[h] != 0; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fd = open(name, O_RDWR);
	if (fd < 0)
		return -1;
	host_fd[h] = fd + 1;
	return h;
}

/* the file named by the LEN bytes at PATH removed -> 0, -1 when there is none or it cannot be */
int32_t CTIL_N(host_file_remove)(uint32_t path, uint32_t len)
{
	char name[4096];
	if (!guest_string(path, len, name, sizeof name) || unlink(name) != 0)
		return -1;
	dir_cache_bump();
	return 0;
}

static int path_within_root(const char *root, const char *p)
{
	size_t rl = strlen(root);
	if (rl == 0)
		return 0;
	if (strcmp(root, p) == 0)
		return 1;
	if (strncmp(p, root, rl) != 0)
		return 0;
	return (root[rl - 1] == '/' || p[rl] == '/') ? 1 : 0;
}

/* 1 when host path PATH (PLEN bytes) resolves strictly inside host directory ROOT (RLEN bytes),
 * rejecting '..' escapes, intermediate directory symlinks, leaf symlinks escaping ROOT, and
 * dangling symlinks (src/lib/hosts.lisp) */
uint32_t CTIL_N(host_file_confined_p)(uint32_t root, uint32_t rlen, uint32_t path, uint32_t plen)
{
	char r[4096], p[4096];
	char *rr = NULL, *rp = NULL;
	struct stat st;
	uint32_t ok = 0u;
	if (rlen == 0 || plen == 0 || !guest_string(root, rlen, r, sizeof r) ||
	    !guest_string(path, plen, p, sizeof p))
		return 0u;
	if (memchr(r, '\0', rlen) != NULL || memchr(p, '\0', plen) != NULL)
		return 0u;
	rr = realpath(r, NULL);
	if (!rr)
		return 0u;
	if (lstat(p, &st) == 0) {
		rp = realpath(p, NULL);
		if (rp && path_within_root(rr, rp))
			ok = 1u;
		free(rp);
	} else if (errno == ENOENT) {
		char cur[4096];
		int first = 1;
		memcpy(cur, p, plen + 1);
		for (;;) {
			char *slash = strrchr(cur, '/');
			const char *leaf;
			size_t dl, curlen;
			if (!slash)
				break;
			leaf = slash + 1;
			if (strcmp(leaf, "..") == 0)
				break;
			if (first && (leaf[0] == '\0' || strcmp(leaf, ".") == 0))
				break;
			first = 0;
			curlen = strlen(cur);
			dl = (slash == cur) ? 1u : (size_t)(slash - cur);
			if (dl >= curlen)
				break;
			cur[dl] = '\0';
			if (lstat(cur, &st) == 0) {
				rp = realpath(cur, NULL);
				if (rp && path_within_root(rr, rp)) {
					struct stat dst;
					if (stat(rp, &dst) == 0 && S_ISDIR(dst.st_mode))
						ok = 1u;
				}
				free(rp);
				break;
			}
			if (errno != ENOENT)
				break;
		}
	}
	free(rr);
	return ok;
}

/* a file with the N bytes at EA in one step (src/lib/hosts.lisp): written beside it, then renamed over it */
int32_t CTIL_N(host_file_replace)(uint32_t path, uint32_t len, uint32_t ea, uint32_t n)
{
	char name[4096], beside[4096 + 8], *real = NULL;
	uint8_t buf[65536];
	struct stat st;
	uint32_t done = 0;
	int fd, old, r = 0;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	old = stat(name, &st) == 0;
	if (old && access(name, W_OK) != 0)
		return -2;
	if (old)
		real = realpath(name, NULL); /* (a link to it stays a link) */
	snprintf(beside, sizeof beside, "%s.new", real && strlen(real) < sizeof name ? real : name);
	fd = open(beside, O_WRONLY | O_CREAT | O_TRUNC, 0666);
	if (fd < 0)
		r = -1;
	while (r == 0 && done < n) {
		uint32_t chunk = n - done > sizeof buf ? (uint32_t)sizeof buf : n - done;
		ssize_t w;
		CTIL_N(mem_copy_from)(buf, ea + done, chunk);
		w = write(fd, buf, chunk);
		if (w < 0 && errno == EINTR)
			continue;
		if (w <= 0)
			r = -5;
		else
			done += (uint32_t)w;
	}
	if (r == 0 && old && fchmod(fd, st.st_mode & 0777) != 0)
		r = -2;
	if (fd >= 0 && close(fd) != 0 && r == 0)
		r = -5;
	if (r == 0 && rename(beside, real && strlen(real) < sizeof name ? real : name) != 0)
		r = -2;
	if (r != 0 && fd >= 0)
		unlink(beside);
	free(real);
	dir_cache_bump();
	return r;
}

/* the time of a file's last change in seconds since 1970, -1 when it is not there */
int64_t CTIL_N(host_file_time)(uint32_t path, uint32_t len)
{
	char name[4096];
	struct stat st;
	return guest_string(path, len, name, sizeof name) && stat(name, &st) == 0 ? (int64_t)st.st_mtime : -1;
}

int32_t CTIL_N(host_file_mkdir)(uint32_t path, uint32_t len)
{
	char name[4096];
	struct stat st;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	if (mkdir(name, 0777) == 0) {
		dir_cache_bump();
		return 0;
	}
	if (errno == EEXIST && stat(name, &st) == 0 && S_ISDIR(st.st_mode))
		return 0;
	return -1;
}

/* ---- the C bitcode's system calls (src/isa/cbc/sys.lisp) ----
 * Its own numbers, the same on every host; a result is a value, or minus one of the error numbers of
 * tools/xcc's <errno.h>, which are Linux's. A pointer is a guest address in the flat memory. */

/* the host's error number as the bitcode's: Linux's are the same; elsewhere those <errno.h> names */
static int64_t cbc_err(int e)
{
#ifdef __linux__
	return -(int64_t)e;
#else
	static const struct { int host, cbc; } t[] = {
		{EPERM, 1}, {ENOENT, 2}, {ESRCH, 3}, {EINTR, 4}, {EIO, 5}, {EBADF, 9}, {ECHILD, 10}, {EAGAIN, 11},
		{E2BIG, 7}, {ENOMEM, 12}, {EACCES, 13}, {EFAULT, 14}, {EBUSY, 16}, {EEXIST, 17}, {ENOTDIR, 20},
		{EISDIR, 21}, {EINVAL, 22}, {ENFILE, 23}, {EMFILE, 24}, {ENOSPC, 28}, {ESPIPE, 29}, {EROFS, 30},
		{EPIPE, 32}, {EDOM, 33}, {ERANGE, 34}, {ENXIO, 6}, {ENOEXEC, 8}, {EXDEV, 18}, {ENODEV, 19},
		{ENOTTY, 25}, {ELOOP, 40},
#ifdef EDEADLK
		{EDEADLK, 35},
#endif
		{ENAMETOOLONG, 36}, {ENOSYS, 38}, {ENOTEMPTY, 39},
		{EOVERFLOW, 75}, {ENOTSOCK, 88}, {EDESTADDRREQ, 89}, {EMSGSIZE, 90}, {EPROTOTYPE, 91},
		{ENOPROTOOPT, 92}, {EPROTONOSUPPORT, 93}, {ESOCKTNOSUPPORT, 94}, {EOPNOTSUPP, 95}, {EPFNOSUPPORT, 96},
		{EAFNOSUPPORT, 97}, {EADDRINUSE, 98}, {EADDRNOTAVAIL, 99}, {ENETDOWN, 100}, {ENETUNREACH, 101},
		{ENETRESET, 102}, {ECONNABORTED, 103}, {ECONNRESET, 104}, {ENOBUFS, 105}, {EISCONN, 106},
		{ENOTCONN, 107}, {ESHUTDOWN, 108}, {ETIMEDOUT, 110}, {ECONNREFUSED, 111}, {EHOSTDOWN, 112},
		{EHOSTUNREACH, 113}, {EALREADY, 114}, {EINPROGRESS, 115},
	};
	size_t i;

	if (e == EWOULDBLOCK)
		return -11;
	for (i = 0; i < sizeof t / sizeof t[0]; i++)
		if (t[i].host == e)
			return -(int64_t)t[i].cbc;
	fprintf(stderr, "cbc sys: host error %d has no number in the bitcode's <errno.h>: EIO (5) in its place\n", e);
	return -5;
#endif
}

#if CTIL_WMEM_NATIVE
#include "cbc_map_pool.h"
/* map in the native memory mode: 64 KiB-aligned pages from one reservation, recycling freed ranges
 * via a coalescing free-list so cumulative allocations past CBC_MAP_ROOM never exhaust addresses */
#define CBC_MAP_ROOM ((uint64_t)1 << 36)
static struct cbc_map_pool cbc_map_state;
static pthread_mutex_t cbc_map_mu = PTHREAD_MUTEX_INITIALIZER;
uint64_t CTIL_N(cbc_map)(uint64_t n)
{
	uint64_t size = cbc_map_round(n), at;
	uint32_t idx = 0;
	void *m;

	if (size == 0)
		return 0;
	pthread_mutex_lock(&cbc_map_mu);
	if (cbc_map_state.base == 0) {
		m = mmap(NULL, (size_t)(CBC_MAP_ROOM + CBC_MAP_ALIGN), PROT_READ | PROT_WRITE,
			 MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
		if (m == MAP_FAILED) {
			pthread_mutex_unlock(&cbc_map_mu);
			fprintf(stderr, "cbc sys map: the reservation of 0x%" PRIx64 " bytes for the pages map gives "
			    "failed: %s\n", CBC_MAP_ROOM, strerror(errno));
			return 0;
		}
		cbc_map_state.base = ((uint64_t)(uintptr_t)m + (CBC_MAP_ALIGN - 1u)) & ~(CBC_MAP_ALIGN - 1u);
		cbc_map_state.next = cbc_map_state.base;
		cbc_map_state.room = CBC_MAP_ROOM;
	}
	at = cbc_map_pool_find(&cbc_map_state, size, &idx);
	if (at != 0)
		cbc_map_pool_take(&cbc_map_state, size, idx);
	pthread_mutex_unlock(&cbc_map_mu);
	return at;
}

static int64_t cbc_unmap(uint64_t addr, uint64_t n)
{
	uint64_t size = cbc_map_round(n);
	uint32_t pos = 0;
	int err = 0;

	if (size == 0 || (addr & (CBC_MAP_ALIGN - 1u)) != 0)
		return cbc_err(EINVAL);
	pthread_mutex_lock(&cbc_map_mu);
	if (!cbc_map_pool_check_free(&cbc_map_state, addr, size, &pos)) {
		pthread_mutex_unlock(&cbc_map_mu);
		return cbc_err(EINVAL);
	}
#if defined(__linux__) && defined(MADV_DONTNEED)
	if (madvise((void *)(uintptr_t)addr, (size_t)size, MADV_DONTNEED) != 0)
		err = errno;
#else
	if (mmap((void *)(uintptr_t)addr, (size_t)size, PROT_READ | PROT_WRITE,
		 MAP_PRIVATE | MAP_ANON | MAP_FIXED | MAP_NORESERVE, -1, 0) == MAP_FAILED)
		err = errno;
#endif
	if (err == 0)
		cbc_map_pool_insert_free(&cbc_map_state, addr, size, pos);
	pthread_mutex_unlock(&cbc_map_mu);
	return err == 0 ? 0 : cbc_err(err);
}

int *__xcc_errno(void)
{
	return &errno;
}
#endif

/* N bytes at the bitcode's EA into DST -> 1, or 0 when they run past its memory */
static int cbc_get(uint64_t ea, void *dst, uint32_t n)
{
	uint8_t *p, *d = dst;
	uint32_t m;

	while (n > 0) {
		m = CTIL_N(cbc_span)(ea, n, &p);
		if (m == 0)
			return 0;
		memcpy(d, p, m);
		d += m, ea += m, n -= m;
	}
	return 1;
}

/* The bitcode's signal numbers are Linux's (tools/xcc's <signal.h>); a host's are its own. Only those that
 * <signal.h> names are taken: another is EINVAL */
static const int cbc_sig_host[32] = {
	0, SIGHUP, SIGINT, SIGQUIT, SIGILL, SIGTRAP, SIGABRT, SIGBUS, SIGFPE, SIGKILL, SIGUSR1, SIGSEGV, SIGUSR2,
	SIGPIPE, SIGALRM, SIGTERM, 0, SIGCHLD, 0, 0, 0, 0, 0, 0, SIGXCPU, SIGXFSZ,
#ifdef SIGVTALRM
	SIGVTALRM,
#else
	0,
#endif
	SIGPROF, 0, 0, 0, 0,
};

static int cbc_sig_of_host(int h)
{
	int s;

	for (s = 1; s < 32; s++)
		if (cbc_sig_host[s] == h)
			return s;
	return 0;
}

/* The handler of a signal, a function of the image (sys 22 signal, sys 53 sigaction_ex): the runtime that runs
 * the image's blocks sets the hooks (tools/cbcaot/runtime.c), which run the function on a state of its own;
 * where none is set (the interpreter of src/sys/cbc) only SIG_DFL and SIG_IGN are taken */
void (*CTIL_N(cbc_signal_hook))(uint64_t pc, int sig);
void (*CTIL_N(cbc_siginfo_hook))(uint64_t pc, int sig, uint64_t info, uint64_t uctx);
int64_t (*CTIL_N(cbc_thread_create_hook))(uint64_t fn, uint64_t arg, int detached);
int64_t (*CTIL_N(cbc_thread_join_hook))(uint64_t tid, uint64_t *retval);
int64_t (*CTIL_N(cbc_thread_detach_hook))(uint64_t tid);
uint64_t (*CTIL_N(cbc_thread_self_hook))(void);
static uint64_t cbc_sig_fn[32];
static uint8_t cbc_sig_is_info[32];

/* a handler starts in the host's FP mode, not in the one that the guest's code had set: AArch64's kernel leaves FPCR as
   it was. xcc writes no FPCR, so a kit by it for AArch64 handles a signal in the guest's mode */
static void cbc_on_signal(int h)
{
#if defined(__aarch64__) && !defined(__xspe_cc__)
	__asm__ __volatile__("msr fpcr, xzr" ::: "memory");
#endif
	int s = cbc_sig_of_host(h), e = errno;

	if (s != 0 && cbc_sig_fn[s] > 1 && CTIL_N(cbc_signal_hook))
		CTIL_N(cbc_signal_hook)(cbc_sig_fn[s], s);
	errno = e;
}

static void cbc_on_siginfo(int h, siginfo_t *info, void *uctx)
{
#if defined(__aarch64__) && !defined(__xspe_cc__)
	__asm__ __volatile__("msr fpcr, xzr" ::: "memory");
#endif
	int s = cbc_sig_of_host(h), e = errno;
	uint8_t si[128];

	(void)uctx;
	if (s != 0 && cbc_sig_fn[s] > 1 && CTIL_N(cbc_siginfo_hook)) {
		int32_t v;
		uint64_t addr = 0;

		memset(si, 0, sizeof si);
		v = s;
		memcpy(si + 0, &v, 4);
		v = info ? (int32_t)info->si_errno : 0;
		memcpy(si + 4, &v, 4);
		v = info ? (int32_t)info->si_code : 0;
		memcpy(si + 8, &v, 4);
		if (info)
			addr = (uint64_t)(uintptr_t)info->si_addr;
		memcpy(si + 16, &addr, 8);
		CTIL_N(cbc_siginfo_hook)(cbc_sig_fn[s], s, (uint64_t)(uintptr_t)si, 0);
	}
	errno = e;
}

/* Pack host struct stat into tools/xcc's 144-byte Linux x86-64 struct stat layout */
static void cbc_fill_stat(const struct stat *sb, uint8_t b[144])
{
	uint64_t w;
	uint32_t mode, uid, gid;

	memset(b, 0, 144);
#define CBC_PUT8(at, v) (w = (uint64_t)(v), memcpy(b + (at), &w, 8))
	CBC_PUT8(0, sb->st_dev);
	CBC_PUT8(8, sb->st_ino);
	CBC_PUT8(16, sb->st_nlink);
	mode = (uint32_t)(sb->st_mode & 07777) | (S_ISDIR(sb->st_mode) ? 0040000u : S_ISREG(sb->st_mode) ? 0100000u
	       : S_ISLNK(sb->st_mode) ? 0120000u : S_ISFIFO(sb->st_mode) ? 0010000u : S_ISCHR(sb->st_mode) ? 0020000u
	       : S_ISBLK(sb->st_mode) ? 0060000u : S_ISSOCK(sb->st_mode) ? 0140000u : 0u);
	uid = (uint32_t)sb->st_uid;
	gid = (uint32_t)sb->st_gid;
	memcpy(b + 24, &mode, 4);
	memcpy(b + 28, &uid, 4);
	memcpy(b + 32, &gid, 4);
	CBC_PUT8(40, sb->st_rdev);
	CBC_PUT8(48, sb->st_size);
	CBC_PUT8(56, sb->st_blksize);
	CBC_PUT8(64, sb->st_blocks);
#if defined(__APPLE__)
	CBC_PUT8(72, sb->st_atimespec.tv_sec);
	CBC_PUT8(80, sb->st_atimespec.tv_nsec);
	CBC_PUT8(88, sb->st_mtimespec.tv_sec);
	CBC_PUT8(96, sb->st_mtimespec.tv_nsec);
	CBC_PUT8(104, sb->st_ctimespec.tv_sec);
	CBC_PUT8(112, sb->st_ctimespec.tv_nsec);
#else
	CBC_PUT8(72, sb->st_atim.tv_sec);
	CBC_PUT8(80, sb->st_atim.tv_nsec);
	CBC_PUT8(88, sb->st_mtim.tv_sec);
	CBC_PUT8(96, sb->st_mtim.tv_nsec);
	CBC_PUT8(104, sb->st_ctim.tv_sec);
	CBC_PUT8(112, sb->st_ctim.tv_nsec);
#endif
#undef CBC_PUT8
}

/* Translate host dirent d_type to Linux/portable DT_* (0=DT_UNKNOWN..14=DT_WHT) */
static uint8_t cbc_dtype_from_host(const struct dirent *de)
{
#if defined(DT_DIR) && defined(DT_REG)
	switch (de->d_type) {
#ifdef DT_FIFO
	case DT_FIFO: return 1;
#endif
#ifdef DT_CHR
	case DT_CHR: return 2;
#endif
	case DT_DIR: return 4;
#ifdef DT_BLK
	case DT_BLK: return 6;
#endif
	case DT_REG: return 8;
#ifdef DT_LNK
	case DT_LNK: return 10;
#endif
#ifdef DT_SOCK
	case DT_SOCK: return 12;
#endif
#ifdef DT_WHT
	case DT_WHT: return 14;
#endif
	default: return 0;
	}
#else
	(void)de;
	return 0;
#endif
}

/* poll's events: the bitcode's (Linux's) to the host's, and back */
static short cbc_poll_host(int v)
{
	return (short)((v & 1 ? POLLIN : 0) | (v & 2 ? POLLPRI : 0) | (v & 4 ? POLLOUT : 0) | (v & 8 ? POLLERR : 0) |
		       (v & 16 ? POLLHUP : 0) | (v & 32 ? POLLNVAL : 0));
}

static int cbc_poll_cbc(short v)
{
	return (v & POLLIN ? 1 : 0) | (v & POLLPRI ? 2 : 0) | (v & POLLOUT ? 4 : 0) | (v & POLLERR ? 8 : 0) |
	       (v & POLLHUP ? 16 : 0) | (v & POLLNVAL ? 32 : 0);
}

/* the system calls of a process, 14 to 32 (src/isa/cbc/sys.lisp), with POSIX's meaning ([POSIX]) */
static int64_t cbc_sys_process(uint32_t k, uint64_t a0, uint64_t a1, uint64_t a2)
{
	char p0[4096];
	pid_t pid;
	int st, fd[2];

	switch (k) {
	case 14: /* fork */
		fflush(stdout);
		fflush(stderr);
		pid = fork();
		return pid < 0 ? cbc_err(errno) : (int64_t)pid;
	case 15: { /* wait (pid, status, options): the status in Linux's form, the options' bit 0 WNOHANG */
		int32_t cs;

		pid = waitpid((pid_t)(int64_t)a0, &st, (a2 & 1) ? WNOHANG : 0);
		if (pid < 0)
			return cbc_err(errno);
		if (pid > 0 && a1 != 0) {
			cs = WIFEXITED(st) ? (WEXITSTATUS(st) & 0xff) << 8
			     : WIFSIGNALED(st) ? (cbc_sig_of_host(WTERMSIG(st)) & 0x7f) : 0x7f;
			if (!CTIL_N(cbc_put)(a1, &cs, 4))
				return cbc_err(EFAULT);
		}
		return (int64_t)pid;
	}
	case 16: { /* pipe (fds): two 32-bit descriptors */
		int32_t two[2];

		if (pipe(fd) != 0)
			return cbc_err(errno);
		two[0] = fd[0], two[1] = fd[1];
		return CTIL_N(cbc_put)(a0, two, 8) ? 0 : cbc_err(EFAULT);
	}
	case 17: /* dup */
		st = dup((int)a0);
		return st < 0 ? cbc_err(errno) : st;
	case 18: /* dup2 */
		st = dup2((int)a0, (int)a1);
		return st < 0 ? cbc_err(errno) : st;
	case 19: /* kill (pid, signal) */
		if (a1 >= 32 || (a1 != 0 && cbc_sig_host[a1] == 0))
			return cbc_err(EINVAL);
		return kill((pid_t)(int64_t)a0, a1 ? cbc_sig_host[a1] : 0) == 0 ? 0 : cbc_err(errno);
	case 20: /* getppid */
		return (int64_t)getppid();
	case 21: { /* poll (fds, n, timeout in ms): each entry a 32-bit descriptor, then the events asked and the
		    * events that came, 16 bits each */
		struct pollfd f[256];
		uint8_t e[8];
		uint64_t i;
		int n;

		if (a1 > 256)
			return cbc_err(EINVAL);
		for (i = 0; i < a1; i++) {
			if (!cbc_get(a0 + 8 * i, e, 8))
				return cbc_err(EFAULT);
			f[i].fd = (int)((uint32_t)e[0] | (uint32_t)e[1] << 8 | (uint32_t)e[2] << 16 | (uint32_t)e[3] << 24);
			f[i].events = cbc_poll_host(e[4] | e[5] << 8);
			f[i].revents = 0;
		}
		n = poll(f, (nfds_t)a1, (int)(int64_t)a2);
		if (n < 0)
			return cbc_err(errno);
		for (i = 0; i < a1; i++) {
			int v = cbc_poll_cbc(f[i].revents);

			e[0] = (uint8_t)v, e[1] = (uint8_t)(v >> 8);
			if (!CTIL_N(cbc_put)(a0 + 8 * i + 6, e, 2))
				return cbc_err(EFAULT);
		}
		return n;
	}
	case 22: { /* signal (signal, handler): 0 the default, 1 ignored, else a function of the image -> the
		    * handler before */
		struct sigaction sa;
		uint64_t old;

		if (a0 == 0 || a0 >= 32 || cbc_sig_host[a0] == 0 || a0 == 9)
			return cbc_err(EINVAL);
		if (a1 > 1 && !CTIL_N(cbc_signal_hook)) {
			fprintf(stderr, "cbc sys signal: a handler of signal %" PRIu64 " that is a function of the image, "
			    "and this machine runs none (only cbcaot's runtime does): -ENOSYS\n", a0);
			return cbc_err(ENOSYS);
		}
		memset(&sa, 0, sizeof sa);
		sigemptyset(&sa.sa_mask);
		sa.sa_flags = SA_RESTART;
		sa.sa_handler = a1 == 0 ? SIG_DFL : a1 == 1 ? SIG_IGN : cbc_on_signal;
		old = cbc_sig_fn[a0];
		cbc_sig_fn[a0] = a1;
		if (sigaction(cbc_sig_host[a0], &sa, NULL) != 0) {
			cbc_sig_fn[a0] = old;
			return cbc_err(errno);
		}
		return (int64_t)old;
	}
	case 23: /* alarm (seconds) -> the seconds left of the one before */
		return (int64_t)alarm((unsigned)a0);
	case 24: /* parent-death (signal): the signal this process gets when its parent ends */
#if defined(__linux__)
		if (a0 >= 32 || (a0 != 0 && cbc_sig_host[a0] == 0))
			return cbc_err(EINVAL);
		return prctl(PR_SET_PDEATHSIG, (unsigned long)(a0 ? cbc_sig_host[a0] : 0), 0UL, 0UL, 0UL) == 0
			? 0 : cbc_err(errno);
#else
		return cbc_err(ENOSYS);
#endif
	case 25: { /* cpus: the processors on line */
		long n = sysconf(_SC_NPROCESSORS_ONLN);

		return n < 1 ? 1 : n;
	}
	case 26: { /* stat (path, buf): tools/xcc's struct stat of 144 bytes */
		struct stat sb;
		uint8_t b[144];

		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		if (stat(p0, &sb) != 0)
			return cbc_err(errno);
		cbc_fill_stat(&sb, b);
		return CTIL_N(cbc_put)(a1, b, sizeof b) ? 0 : cbc_err(EFAULT);
	}
	case 27: { /* dir (path, buf, max): packed entries (8-byte LE d_ino, 1-byte DT_* d_type, NUL-terminated
		    * d_name) at buf when they fit max -> total bytes */
		DIR *d;
		struct dirent *de;
		uint64_t at = 0;

		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		d = opendir(p0);
		if (!d)
			return cbc_err(errno);
		while ((de = readdir(d)) != NULL) {
			uint8_t hdr[9];
			uint64_t ino = (uint64_t)de->d_ino;
			size_t nlen = strlen(de->d_name) + 1;
			size_t rec = sizeof hdr + nlen;

			memcpy(hdr, &ino, 8);
			hdr[8] = cbc_dtype_from_host(de);
			if (at + rec <= a2) {
				if (!CTIL_N(cbc_put)(a1 + at, hdr, (uint32_t)sizeof hdr) ||
				    !CTIL_N(cbc_put)(a1 + at + sizeof hdr, de->d_name, (uint32_t)nlen)) {
					closedir(d);
					return cbc_err(EFAULT);
				}
			}
			at += rec;
		}
		closedir(d);
		return (int64_t)at;
	}
	case 28: /* touch (fd): its times now */
		return futimens((int)a0, NULL) == 0 ? 0 : cbc_err(errno);
	case 29: { /* exec (path, argv): argv the bitcode's array of 64-bit string addresses, ended by 0; at most
		    * 255 arguments of 4095 bytes each. The environment is this process's */
		static char arg[256][4096];
		char *av[257];
		uint64_t ea;
		int i;

		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		for (i = 0;; i++) {
			if (!cbc_get(a1 + 8 * (uint64_t)i, &ea, 8))
				return cbc_err(EFAULT);
			if (ea == 0)
				break;
			if (i == 255)
				return cbc_err(E2BIG);
			if (!CTIL_N(cbc_path)(ea, arg[i], sizeof arg[i]))
				return cbc_err(E2BIG);
			av[i] = arg[i];
		}
		av[i] = NULL;
		fflush(stdout);
		fflush(stderr);
		execv(p0, av);
		return cbc_err(errno);
	}
	case 30: /* umask (mask) -> the mask before */
		return (int64_t)umask((mode_t)(a0 & 0777));
	case 31: /* chmod (path, mode) */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		return chmod(p0, (mode_t)(a1 & 07777)) == 0 ? 0 : cbc_err(errno);
	case 32: { /* getcwd (buf, max) -> the path's bytes with its zero, at buf */
		size_t n;

		if (!getcwd(p0, sizeof p0))
			return cbc_err(errno);
		n = strlen(p0) + 1;
		if (n > a1)
			return cbc_err(ERANGE);
		return CTIL_N(cbc_put)(a0, p0, (uint32_t)n) ? (int64_t)n : cbc_err(EFAULT);
	}
	}
	return cbc_err(ENOSYS);
}

/* extended portable system calls 33 to 56 (B1, B2, B4, B5 in src/isa/cbc/sys.lisp) */
static int64_t cbc_sys_ext(uint32_t k, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4, uint64_t a5)
{
	char p0[4096];
	uint8_t *p;
	uint32_t m;
	ssize_t n;
	int r;
	(void)a4;
	(void)a5;

	switch (k) {
	case 33: /* pread (fd, buf, n, off) */
		m = CTIL_N(cbc_span)(a1, a2, &p);
		n = pread((int)a0, p, m, (off_t)(int64_t)a3);
		return n < 0 ? cbc_err(errno) : (int64_t)n;
	case 34: /* pwrite (fd, buf, n, off) */
		m = CTIL_N(cbc_span)(a1, a2, &p);
		n = pwrite((int)a0, p, m, (off_t)(int64_t)a3);
		return n < 0 ? cbc_err(errno) : (int64_t)n;
	case 35: { /* fstat (fd, buf) */
		struct stat sb;
		uint8_t b[144];

		if (fstat((int)a0, &sb) != 0)
			return cbc_err(errno);
		cbc_fill_stat(&sb, b);
		return CTIL_N(cbc_put)(a1, b, sizeof b) ? 0 : cbc_err(EFAULT);
	}
	case 36: { /* lstat (path, buf) */
		struct stat sb;
		uint8_t b[144];

		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		if (lstat(p0, &sb) != 0)
			return cbc_err(errno);
		cbc_fill_stat(&sb, b);
		return CTIL_N(cbc_put)(a1, b, sizeof b) ? 0 : cbc_err(EFAULT);
	}
	case 37: /* ftruncate (fd, len) */
		return ftruncate((int)a0, (off_t)(int64_t)a1) == 0 ? 0 : cbc_err(errno);
	case 38: { /* fcntl (fd, cmd, arg) */
		int fd = (int)a0;

		switch (a1) {
		case 0: /* F_DUPFD */
			r = fcntl(fd, F_DUPFD, (int)a2);
			return r < 0 ? cbc_err(errno) : r;
		case 1: /* F_GETFD */
			r = fcntl(fd, F_GETFD);
			return r < 0 ? cbc_err(errno) : ((r & FD_CLOEXEC) ? 1 : 0);
		case 2: /* F_SETFD */
			r = fcntl(fd, F_SETFD, (a2 & 1) ? FD_CLOEXEC : 0);
			return r < 0 ? cbc_err(errno) : 0;
		case 3: { /* F_GETFL */
			int fl = fcntl(fd, F_GETFL), out = 0;

			if (fl < 0)
				return cbc_err(errno);
			out = (fl & O_ACCMODE) == O_WRONLY ? 1 : (fl & O_ACCMODE) == O_RDWR ? 2 : 0;
			if (fl & O_APPEND)
				out |= 02000;
			if (fl & O_NONBLOCK)
				out |= 04000;
			return out;
		}
		case 4: { /* F_SETFL */
			int hfl = ((a2 & 02000) ? O_APPEND : 0) | ((a2 & 04000) ? O_NONBLOCK : 0);

			r = fcntl(fd, F_SETFL, hfl);
			return r < 0 ? cbc_err(errno) : 0;
		}
		case 1030: /* F_DUPFD_CLOEXEC */
			r = fcntl(fd, F_DUPFD_CLOEXEC, (int)a2);
			return r < 0 ? cbc_err(errno) : r;
#if defined(__linux__)
		case 1033: /* F_ADD_SEALS */
			r = fcntl(fd, 1033, (int)a2);
			return r < 0 ? cbc_err(errno) : r;
		case 1034: /* F_GET_SEALS */
			r = fcntl(fd, 1034);
			return r < 0 ? cbc_err(errno) : r;
#endif
		default:
			return cbc_err(EINVAL);
		}
	}
	case 39: /* mkdir (path, mode) */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		return mkdir(p0, (mode_t)(a1 & 07777)) == 0 ? 0 : cbc_err(errno);
	case 40: /* rmdir (path) */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		return rmdir(p0) == 0 ? 0 : cbc_err(errno);
	case 41: { /* readlink (path, buf, max) -> bytes stored (no NUL) */
		char tmp[4096];
		size_t lim = a2 < sizeof tmp ? (size_t)a2 : sizeof tmp;

		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		n = readlink(p0, tmp, lim);
		if (n < 0)
			return cbc_err(errno);
		if (n > 0 && !CTIL_N(cbc_put)(a1, tmp, (uint32_t)n))
			return cbc_err(EFAULT);
		return (int64_t)n;
	}
	case 42: { /* access (path, mode) */
		int hm = F_OK;

		if (a1 & ~7ull)
			return cbc_err(EINVAL);
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		if (a1 & 1)
			hm |= X_OK;
		if (a1 & 2)
			hm |= W_OK;
		if (a1 & 4)
			hm |= R_OK;
		return access(p0, hm) == 0 ? 0 : cbc_err(errno);
	}
	case 43: { /* pathconf (path, name) */
		int hname;
		long v;

		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		if (a1 == 3)
			hname = _PC_NAME_MAX;
		else if (a1 == 4)
			hname = _PC_PATH_MAX;
		else
			return cbc_err(EINVAL);
		errno = 0;
		v = pathconf(p0, hname);
		if (v < 0 && errno != 0)
			return cbc_err(errno);
		return (int64_t)v;
	}
	case 44: { /* utimensat (dirfd, path, times, flags); path 0 -> futimens(dirfd, times) */
		struct timespec ts[2];
		const struct timespec *tp = NULL;
		int dfd = (int64_t)a0 == -100 ? AT_FDCWD : (int)a0;
		int hfl = (a3 & 0x100) ? AT_SYMLINK_NOFOLLOW : 0;

		if (a3 & ~(uint64_t)0x100)
			return cbc_err(EINVAL);
		if (a2 != 0) {
			uint64_t raw[4];
			int i;

			if (!cbc_get(a2, raw, 32))
				return cbc_err(EFAULT);
			for (i = 0; i < 2; i++) {
				ts[i].tv_sec = (time_t)(int64_t)raw[2 * i];
				if (raw[2 * i + 1] == 0x3fffffffull)
					ts[i].tv_nsec = UTIME_NOW;
				else if (raw[2 * i + 1] == 0x3ffffffeull)
					ts[i].tv_nsec = UTIME_OMIT;
				else
					ts[i].tv_nsec = (long)(int64_t)raw[2 * i + 1];
			}
			tp = ts;
		}
		if (a1 == 0)
			return futimens(dfd, tp) == 0 ? 0 : cbc_err(errno);
		if (!CTIL_N(cbc_path)(a1, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		return utimensat(dfd, p0, tp, hfl) == 0 ? 0 : cbc_err(errno);
	}
	case 45: /* fsync (fd, datasync) */
		if (a1 == 0)
			return fsync((int)a0) == 0 ? 0 : cbc_err(errno);
		if (a1 == 1)
#if defined(__APPLE__)
			return fsync((int)a0) == 0 ? 0 : cbc_err(errno);
#else
			return fdatasync((int)a0) == 0 ? 0 : cbc_err(errno);
#endif
		return cbc_err(EINVAL);
	case 46: { /* mmap_ex (addr, len, prot, flags, fd, off) */
		if (a1 == 0)
			return cbc_err(EINVAL);
#if CTIL_WMEM_NATIVE
		{
			int hp = PROT_NONE, hf = 0;
			void *res;

			if (a2 & 1)
				hp |= PROT_READ;
			if (a2 & 2)
				hp |= PROT_WRITE;
			if (a2 & 4)
				hp |= PROT_EXEC;
			if (a3 & 1)
				hf |= MAP_SHARED;
			if (a3 & 2)
				hf |= MAP_PRIVATE;
			if (a3 & 0x10)
				hf |= MAP_FIXED;
			if (a3 & 0x20)
				hf |= MAP_ANON;
			if (a3 & 0x4000)
				hf |= MAP_NORESERVE;
#if defined(MAP_FIXED_NOREPLACE)
			if (a3 & 0x100000)
				hf |= MAP_FIXED_NOREPLACE;
#endif
			res = mmap((void *)(uintptr_t)a0, (size_t)a1, hp, hf, (int)(int64_t)a4, (off_t)(int64_t)a5);
			return res == MAP_FAILED ? cbc_err(errno) : (int64_t)(uintptr_t)res;
		}
#else
		if ((a3 & 0x20) && !(a3 & 0x10)) {
			uint64_t at = CTIL_N(cbc_map)(a1);
			return at ? (int64_t)at : cbc_err(ENOMEM);
		}
		return cbc_err(ENOSYS);
#endif
	}
	case 47: /* munmap_ex (addr, len) */
		if (a1 == 0)
			return cbc_err(EINVAL);
#if CTIL_WMEM_NATIVE
		return munmap((void *)(uintptr_t)a0, (size_t)a1) == 0 ? 0 : cbc_err(errno);
#else
		return 0;
#endif
	case 48: { /* mprotect (addr, len, prot) */
#if CTIL_WMEM_NATIVE
		int hp = PROT_NONE;

		if (a2 & 1)
			hp |= PROT_READ;
		if (a2 & 2)
			hp |= PROT_WRITE;
		if (a2 & 4)
			hp |= PROT_EXEC;
		return mprotect((void *)(uintptr_t)a0, (size_t)a1, hp) == 0 ? 0 : cbc_err(errno);
#else
		return 0;
#endif
	}
	case 49: /* mincore (addr, len, vec) */
#if CTIL_WMEM_NATIVE
		return mincore((void *)(uintptr_t)a0, (size_t)a1, (void *)(uintptr_t)a2) == 0 ? 0 : cbc_err(errno);
#else
		return cbc_err(ENOSYS);
#endif
	case 50: { /* memfd_create (name, flags) */
		unsigned int hf = 0;

		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		if (a1 & 1)
			hf |= 1u; /* MFD_CLOEXEC */
		if (a1 & 2)
			hf |= 2u; /* MFD_ALLOW_SEALING */
		(void)hf;
#if defined(__linux__) && defined(SYS_memfd_create)
		r = (int)syscall(SYS_memfd_create, p0, hf);
		return r < 0 ? cbc_err(errno) : r;
#elif defined(__FreeBSD__)
		r = memfd_create(p0, hf);
		return r < 0 ? cbc_err(errno) : r;
#else
		return cbc_err(ENOSYS);
#endif
	}
	case 51: { /* nanosleep (req, rem) */
		struct timespec rq, rm;
		uint64_t raw[2];

		if (!cbc_get(a0, raw, 16))
			return cbc_err(EFAULT);
		rq.tv_sec = (time_t)(int64_t)raw[0];
		rq.tv_nsec = (long)(int64_t)raw[1];
		if (nanosleep(&rq, a1 ? &rm : NULL) != 0) {
			int e = errno;

			if (e == EINTR && a1 != 0) {
				raw[0] = (uint64_t)rm.tv_sec;
				raw[1] = (uint64_t)rm.tv_nsec;
				(void)CTIL_N(cbc_put)(a1, raw, 16);
			}
			return cbc_err(e);
		}
		return 0;
	}
	case 52: { /* sigprocmask (how, set, oldset) */
#ifndef SIG_BLOCK
#define SIG_BLOCK 0
#define SIG_UNBLOCK 1
#define SIG_SETMASK 2
		extern int sigprocmask(int how, const sigset_t *restrict set, sigset_t *restrict oldset);
#endif
		sigset_t hs, ho;
		int hhow, s;
		uint64_t mask = 0, omask = 0;

		if (a0 == 0)
			hhow = SIG_BLOCK;
		else if (a0 == 1)
			hhow = SIG_UNBLOCK;
		else if (a0 == 2)
			hhow = SIG_SETMASK;
		else
			return cbc_err(EINVAL);
		if (a1 != 0) {
			if (!cbc_get(a1, &mask, 8))
				return cbc_err(EFAULT);
			sigemptyset(&hs);
			for (s = 1; s < 32; s++)
				if ((mask & (1ull << (s - 1))) && cbc_sig_host[s] != 0)
					sigaddset(&hs, cbc_sig_host[s]);
		}
		if (sigprocmask(hhow, a1 ? &hs : NULL, a2 ? &ho : NULL) != 0)
			return cbc_err(errno);
		if (a2 != 0) {
			for (s = 1; s < 32; s++)
				if (cbc_sig_host[s] != 0 && sigismember(&ho, cbc_sig_host[s]) == 1)
					omask |= 1ull << (s - 1);
			if (!CTIL_N(cbc_put)(a2, &omask, 8))
				return cbc_err(EFAULT);
		}
		return 0;
	}
	case 53: { /* sigaction_ex (sig, handler, flags, mask) -> previous handler */
		struct sigaction sa;
		uint64_t old;
		int want_info = (a2 & 4) != 0, s;

		if (a0 == 0 || a0 >= 32 || cbc_sig_host[a0] == 0 || a0 == 9)
			return cbc_err(EINVAL);
		if (a1 > 1 && (want_info ? !CTIL_N(cbc_siginfo_hook) : !CTIL_N(cbc_signal_hook)))
			return cbc_err(ENOSYS);
		memset(&sa, 0, sizeof sa);
		sigemptyset(&sa.sa_mask);
		for (s = 1; s < 32; s++)
			if ((a3 & (1ull << (s - 1))) && cbc_sig_host[s] != 0)
				sigaddset(&sa.sa_mask, cbc_sig_host[s]);
		if (a2 & 0x10000000u)
			sa.sa_flags |= SA_RESTART;
		if (a2 & 0x40000000u)
			sa.sa_flags |= SA_NODEFER;
		if (a2 & 0x80000000u)
			sa.sa_flags |= SA_RESETHAND;
		if (want_info && a1 > 1) {
			sa.sa_flags |= SA_SIGINFO;
			sa.sa_sigaction = cbc_on_siginfo;
		} else {
			sa.sa_handler = a1 == 0 ? SIG_DFL : a1 == 1 ? SIG_IGN : cbc_on_signal;
		}
		old = cbc_sig_fn[a0];
		cbc_sig_fn[a0] = a1;
		cbc_sig_is_info[a0] = (uint8_t)(want_info && a1 > 1);
		if (sigaction(cbc_sig_host[a0], &sa, NULL) != 0) {
			cbc_sig_fn[a0] = old;
			return cbc_err(errno);
		}
		return (int64_t)old;
	}
	case 54: /* ioctl (fd, req, arg) */
#if CTIL_WMEM_NATIVE
	{
		unsigned long req = (unsigned long)a1;
#ifdef FIONREAD
		if (req == 0x541bUL)
			req = (unsigned long)FIONREAD;
#endif
#ifdef FIONBIO
		if (req == 0x5421UL)
			req = (unsigned long)FIONBIO;
#endif
		r = ioctl((int)a0, req, (uintptr_t)a2);
		return r < 0 ? cbc_err(errno) : r;
	}
#else
		return cbc_err(ENOSYS);
#endif
	case 55: /* syscall (nr, a0..a4): portable Linux x86-64 __NR_* translated to host kernel numbers */
		/* those that every unix host has, with the same constants */
#if !defined(__ANDROID__)
		if (a0 == 29) { /* shmget */
			int hf = (int)(a3 & 0777);
			if (a3 & 01000) hf |= IPC_CREAT;
			if (a3 & 02000) hf |= IPC_EXCL;
			r = shmget((key_t)a1, (size_t)a2, hf);
			return r < 0 ? cbc_err(errno) : r;
		}
#if CTIL_WMEM_NATIVE
		if (a0 == 30) { /* shmat */
			int hf = (a3 & 010000) ? SHM_RDONLY : 0;
			void *p = shmat((int)a1, (const void *)(uintptr_t)a2, hf);
			return p == (void *)-1 ? cbc_err(errno) : (int64_t)(uintptr_t)p;
		}
		if (a0 == 67) /* shmdt */
			return shmdt((const void *)(uintptr_t)a1) < 0 ? cbc_err(errno) : 0;
#endif
		if (a0 == 31) { /* shmctl (IPC_RMID) */
			if (a2 != 0)
				return cbc_err(ENOSYS);
			return shmctl((int)a1, IPC_RMID, NULL) < 0 ? cbc_err(errno) : 0;
		}
#endif
#if CTIL_WMEM_NATIVE
		if (a0 == 63) { /* uname -> Linux 6x65-byte struct utsname */
			char (*dst)[65] = (char (*)[65])(uintptr_t)a1;
			memset(dst, 0, 6 * 65);
#ifndef __xspe_cc__
			{
				struct utsname u;
				if (uname(&u) < 0)
					return cbc_err(errno);
				snprintf(dst[0], 65, "%s", u.sysname);
				snprintf(dst[1], 65, "%s", u.nodename);
				snprintf(dst[2], 65, "%s", u.release);
				snprintf(dst[3], 65, "%s", u.version);
				snprintf(dst[4], 65, "%s", u.machine);
			}
#else
			if (gethostname(dst[1], 65) < 0)
				return cbc_err(errno);
			dst[1][64] = 0;
#endif
			return 0;
		}
#endif
		if (a0 == 73)
			return flock((int)a1, (int)a2) < 0 ? cbc_err(errno) : 0;
		if (a0 == 91)
			return fchmod((int)a1, (mode_t)(a2 & 07777)) < 0 ? cbc_err(errno) : 0;
		if (a0 == 102)
			return (int64_t)getuid();
		if (a0 == 109)
			return setpgid((pid_t)a1, (pid_t)a2) < 0 ? cbc_err(errno) : 0;
#if defined(__FreeBSD__)
		if (a0 == 186) { /* gettid */
			long tid = 0;
			return thr_self(&tid) < 0 ? cbc_err(errno) : (int64_t)tid;
		}
#elif defined(__APPLE__)
		if (a0 == 186) { /* gettid */
			uint64_t tid = 0;
			return pthread_threadid_np(NULL, &tid) == 0 ? (int64_t)tid : (int64_t)getpid();
		}
#endif
#if defined(__linux__) && CTIL_WMEM_NATIVE
		{
			long hnr = -1, sr;

			switch (a0) {
#ifdef SYS_madvise
			case 28: hnr = SYS_madvise; break;
#endif
#ifdef SYS_gettid
			case 186: hnr = SYS_gettid; break;
#endif
#ifdef SYS_futex
			case 202: hnr = SYS_futex; break;
#endif
#ifdef SYS_sched_setaffinity
			case 203: hnr = SYS_sched_setaffinity; break;
#endif
#ifdef SYS_sched_getaffinity
			case 204: hnr = SYS_sched_getaffinity; break;
#endif
#ifdef SYS_epoll_ctl
			case 233: hnr = SYS_epoll_ctl; break;
#endif
#ifdef SYS_epoll_pwait
			case 281: hnr = SYS_epoll_pwait; break;
#endif
#ifdef SYS_eventfd2
			case 290: hnr = SYS_eventfd2; break;
#endif
#ifdef SYS_epoll_create1
			case 291: hnr = SYS_epoll_create1; break;
#endif
#ifdef SYS_memfd_create
			case 319: hnr = SYS_memfd_create; break;
#endif
#ifdef SYS_io_uring_setup
			case 425: hnr = SYS_io_uring_setup; break;
#endif
#ifdef SYS_io_uring_enter
			case 426: hnr = SYS_io_uring_enter; break;
#endif
#ifdef SYS_epoll_pwait2
			case 441: hnr = SYS_epoll_pwait2; break;
#endif
			default:
				return cbc_err(ENOSYS);
			}
			/* the sixth is the size of a signal mask, the kernel's eight bytes, where there is one */
			sr = syscall(hnr, (long)a1, (long)a2, (long)a3, (long)a4, (long)a5, a5 ? 8L : 0L);
			return sr < 0 ? cbc_err(errno) : (int64_t)sr;
		}
#else
		return cbc_err(ENOSYS);
#endif
	case 56: { /* pagesize () */
		long pg = sysconf(_SC_PAGESIZE);

		return pg < 4096 ? 4096 : (int64_t)pg;
	}
	}
	return cbc_err(ENOSYS);
}

#ifdef __xspe_cc__
struct cbc_sockaddr_un {
	sa_family_t sun_family;
	char sun_path[108];
};
#define CBC_SOCKADDR_UN struct cbc_sockaddr_un
#else
#define CBC_SOCKADDR_UN struct sockaddr_un
#endif

#if !defined(__linux__) && !defined(__APPLE__) && CTIL_WMEM_NATIVE
/* Portable futex fallback on non-Linux/non-Darwin POSIX hosts (FreeBSD, etc.) via hashed condvar buckets */
#define CBC_FUTEX_BUCKETS 64u
static struct {
	pthread_mutex_t mu;
	pthread_cond_t cv;
} cbc_futex_tbl[CBC_FUTEX_BUCKETS];
static pthread_once_t cbc_futex_once = PTHREAD_ONCE_INIT;

static void cbc_futex_init(void)
{
	uint32_t i;

	for (i = 0; i < CBC_FUTEX_BUCKETS; i++) {
		pthread_mutex_init(&cbc_futex_tbl[i].mu, NULL);
		pthread_cond_init(&cbc_futex_tbl[i].cv, NULL);
	}
}

static uint32_t cbc_futex_hash(uint64_t addr)
{
	return (uint32_t)(((addr >> 2) ^ (addr >> 10)) & (CBC_FUTEX_BUCKETS - 1u));
}
#endif

static int cbc_sock_domain(uint64_t d)
{
	switch (d) {
	case 0: return AF_UNSPEC;
	case 1: return AF_UNIX;
	case 2: return AF_INET;
	case 10: return AF_INET6;
	default: return -1;
	}
}

static int cbc_sock_domain_from_host(int d)
{
	if (d == AF_UNSPEC) return 0;
	if (d == AF_UNIX) return 1;
	if (d == AF_INET) return 2;
	if (d == AF_INET6) return 10;
	return -1;
}

static int cbc_sock_type(uint64_t t, int *nonblock, int *cloexec)
{
	*nonblock = (t & 0x800u) != 0;
	*cloexec = (t & 0x80000u) != 0;
	switch (t & 0xffu) {
	case 1: return SOCK_STREAM;
	case 2: return SOCK_DGRAM;
	case 3: return SOCK_RAW;
	case 5: return SOCK_SEQPACKET;
	default: return -1;
	}
}

static int cbc_sock_type_from_host(int t)
{
	if (t == SOCK_STREAM) return 1;
	if (t == SOCK_DGRAM) return 2;
	if (t == SOCK_RAW) return 3;
	if (t == SOCK_SEQPACKET) return 5;
	return 0;
}

static void cbc_sock_apply_flags(int fd, int nonblock, int cloexec)
{
	if (nonblock) {
		int fl = fcntl(fd, F_GETFL, 0);

		if (fl >= 0)
			(void)fcntl(fd, F_SETFL, fl | O_NONBLOCK);
	}
	if (cloexec) {
		int fl = fcntl(fd, F_GETFD, 0);

		if (fl >= 0)
			(void)fcntl(fd, F_SETFD, fl | FD_CLOEXEC);
	}
#ifdef SO_NOSIGPIPE
	{
		int on = 1;

		(void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
	}
#endif
}

static int cbc_sock_msgflags(uint64_t f)
{
	int out = 0;

	if (f & 0x1u) out |= MSG_OOB;
	if (f & 0x2u) out |= MSG_PEEK;
	if (f & 0x4u) out |= MSG_DONTROUTE;
	if (f & 0x40u) out |= MSG_DONTWAIT;
	if (f & 0x100u) out |= MSG_WAITALL;
#ifdef MSG_NOSIGNAL
	if (f & 0x4000u) out |= MSG_NOSIGNAL;
#endif
#ifdef MSG_CMSG_CLOEXEC
	if (f & 0x40000000u) out |= MSG_CMSG_CLOEXEC;
#endif
	return out;
}

static int cbc_sock_opt(uint64_t level, uint64_t opt, int *hlvl, int *hopt)
{
	if (level == 1) { /* SOL_SOCKET */
		*hlvl = SOL_SOCKET;
		switch (opt) {
		case 1: *hopt = SO_DEBUG; return 1;
		case 2: *hopt = SO_REUSEADDR; return 1;
		case 3: *hopt = SO_TYPE; return 1;
		case 4: *hopt = SO_ERROR; return 1;
		case 5: *hopt = SO_DONTROUTE; return 1;
		case 6: *hopt = SO_BROADCAST; return 1;
		case 7: *hopt = SO_SNDBUF; return 1;
		case 8: *hopt = SO_RCVBUF; return 1;
		case 9: *hopt = SO_KEEPALIVE; return 1;
		case 10: *hopt = SO_OOBINLINE; return 1;
		case 13: *hopt = SO_LINGER; return 1;
#ifdef SO_REUSEPORT
		case 15: *hopt = SO_REUSEPORT; return 1;
#endif
		case 18: *hopt = SO_RCVLOWAT; return 1;
		case 19: *hopt = SO_SNDLOWAT; return 1;
		case 20: *hopt = SO_RCVTIMEO; return 1;
		case 21: *hopt = SO_SNDTIMEO; return 1;
		default: return 0;
		}
	}
	if (level == 6) { /* IPPROTO_TCP */
		*hlvl = IPPROTO_TCP;
		if (opt == 1) {
			*hopt = TCP_NODELAY;
			return 1;
		}
		return 0;
	}
	if (level == 0) { /* IPPROTO_IP */
		*hlvl = IPPROTO_IP;
		switch (opt) {
		case 1: *hopt = IP_TOS; return 1;
		case 2: *hopt = IP_TTL; return 1;
		case 32: *hopt = IP_MULTICAST_IF; return 1;
		case 33: *hopt = IP_MULTICAST_TTL; return 1;
		case 34: *hopt = IP_MULTICAST_LOOP; return 1;
		case 35: *hopt = IP_ADD_MEMBERSHIP; return 1;
		case 36: *hopt = IP_DROP_MEMBERSHIP; return 1;
		default: return 0;
		}
	}
	if (level == 41) { /* IPPROTO_IPV6 */
		*hlvl = IPPROTO_IPV6;
		switch (opt) {
		case 16: *hopt = IPV6_UNICAST_HOPS; return 1;
		case 18: *hopt = IPV6_MULTICAST_HOPS; return 1;
		case 19: *hopt = IPV6_MULTICAST_LOOP; return 1;
		case 26: *hopt = IPV6_V6ONLY; return 1;
		default: return 0;
		}
	}
	return 0;
}

static socklen_t cbc_sockaddr_in(uint64_t ea, uint64_t len, struct sockaddr_storage *ss)
{
	uint8_t raw[128];
	uint16_t fam;

	if (len < 2 || len > sizeof raw)
		return 0;
	if (!cbc_get(ea, raw, (uint32_t)len))
		return 0;
	memset(ss, 0, sizeof *ss);
	memcpy(&fam, raw, 2);
	if (fam == 2 && len >= 16) { /* AF_INET */
		struct sockaddr_in sin;

		memset(&sin, 0, sizeof sin);
		sin.sin_family = AF_INET;
		memcpy(&sin.sin_port, raw + 2, 2);
		memcpy(&sin.sin_addr, raw + 4, 4);
		memcpy(ss, &sin, sizeof sin);
		return (socklen_t)sizeof sin;
	}
	if (fam == 10 && len >= 28) { /* AF_INET6 */
		struct sockaddr_in6 sin6;

		memset(&sin6, 0, sizeof sin6);
		sin6.sin6_family = AF_INET6;
		memcpy(&sin6.sin6_port, raw + 2, 2);
		memcpy(&sin6.sin6_flowinfo, raw + 4, 4);
		memcpy(&sin6.sin6_addr, raw + 8, 16);
		memcpy(&sin6.sin6_scope_id, raw + 24, 4);
		memcpy(ss, &sin6, sizeof sin6);
		return (socklen_t)sizeof sin6;
	}
	if (fam == 1) { /* AF_UNIX */
		CBC_SOCKADDR_UN sun;
		size_t plen = (size_t)(len - 2);

		memset(&sun, 0, sizeof sun);
		sun.sun_family = AF_UNIX;
		if (plen > sizeof sun.sun_path)
			plen = sizeof sun.sun_path;
		memcpy(sun.sun_path, raw + 2, plen);
		memcpy(ss, &sun, sizeof sun);
		return (socklen_t)(offsetof(CBC_SOCKADDR_UN, sun_path) + plen);
	}
	if (fam == 0) { /* AF_UNSPEC */
		ss->ss_family = AF_UNSPEC;
		return (socklen_t)sizeof(struct sockaddr);
	}
	return 0;
}

static uint32_t cbc_sockaddr_pack(const struct sockaddr *sa, socklen_t hlen, uint8_t out[128])
{
	uint16_t fam;

	memset(out, 0, 128);
	if (sa->sa_family == AF_INET) {
		struct sockaddr_in sin;

		memcpy(&sin, sa, sizeof sin);
		fam = 2;
		memcpy(out + 0, &fam, 2);
		memcpy(out + 2, &sin.sin_port, 2);
		memcpy(out + 4, &sin.sin_addr, 4);
		return 16;
	}
	if (sa->sa_family == AF_INET6) {
		struct sockaddr_in6 sin6;

		memcpy(&sin6, sa, sizeof sin6);
		fam = 10;
		memcpy(out + 0, &fam, 2);
		memcpy(out + 2, &sin6.sin6_port, 2);
		memcpy(out + 4, &sin6.sin6_flowinfo, 4);
		memcpy(out + 8, &sin6.sin6_addr, 16);
		memcpy(out + 24, &sin6.sin6_scope_id, 4);
		return 28;
	}
	if (sa->sa_family == AF_UNIX) {
		CBC_SOCKADDR_UN sun;
		size_t off = offsetof(CBC_SOCKADDR_UN, sun_path), plen = 0;

		memset(&sun, 0, sizeof sun);
		memcpy(&sun, sa, hlen < sizeof sun ? (size_t)hlen : sizeof sun);
		fam = 1;
		memcpy(out + 0, &fam, 2);
		if ((size_t)hlen > off)
			plen = (size_t)hlen - off;
		if (plen > 108)
			plen = 108;
		memcpy(out + 2, sun.sun_path, plen);
		return (uint32_t)(2 + plen);
	}
	return 0;
}

static int cbc_sockaddr_out(uint64_t ea, uint64_t len_ea, const struct sockaddr_storage *ss, socklen_t hlen)
{
	uint8_t out[128];
	uint32_t need, cap, putn;

	if (ea == 0 || len_ea == 0)
		return 1;
	if (!cbc_get(len_ea, &cap, 4))
		return 0;
	need = cbc_sockaddr_pack((const struct sockaddr *)ss, hlen, out);
	putn = need < cap ? need : cap;
	if (putn > 0 && !CTIL_N(cbc_put)(ea, out, putn))
		return 0;
	return CTIL_N(cbc_put)(len_ea, &need, 4);
}

static int64_t cbc_gai_err(int e)
{
	switch (e) {
	case EAI_BADFLAGS: return -1;
	case EAI_NONAME: return -2;
	case EAI_AGAIN: return -3;
	case EAI_FAIL: return -4;
	case EAI_FAMILY: return -6;
	case EAI_SOCKTYPE: return -7;
	case EAI_SERVICE: return -8;
	case EAI_MEMORY: return -10;
	case EAI_SYSTEM: return -11;
#ifdef EAI_OVERFLOW
	case EAI_OVERFLOW: return -12;
#endif
	default: return -4; /* EAI_FAIL */
	}
}

/* Extended B3 (threads, futex, auxv) and B8 (BSD sockets, addrinfo) system calls 57..79 */
static int64_t cbc_sys_mt_sock(uint32_t k, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4,
                               uint64_t a5)
{
	switch (k) {
	case 57: /* thread-create (fn, arg, detached) */
		if (!CTIL_N(cbc_thread_create_hook))
			return cbc_err(ENOSYS);
		return CTIL_N(cbc_thread_create_hook)(a0, a1, (int)a2);
	case 58: { /* thread-join (tid, retval_ptr) */
		uint64_t rv = 0;
		int64_t r;

		if (!CTIL_N(cbc_thread_join_hook))
			return cbc_err(ENOSYS);
		r = CTIL_N(cbc_thread_join_hook)(a0, &rv);
		if (r == 0 && a1 != 0 && !CTIL_N(cbc_put)(a1, &rv, 8))
			return cbc_err(EFAULT);
		return r;
	}
	case 59: /* thread-detach (tid) */
		if (!CTIL_N(cbc_thread_detach_hook))
			return cbc_err(ENOSYS);
		return CTIL_N(cbc_thread_detach_hook)(a0);
	case 60: /* thread-self () */
		return CTIL_N(cbc_thread_self_hook) ? (int64_t)CTIL_N(cbc_thread_self_hook)() : 1;
	case 61: { /* futex-wait (addr, expected, timeout_ts, flags) */
#if CTIL_WMEM_NATIVE
		struct timespec ts, *tsp = NULL;
		uint64_t tw[2];

		if (a2 != 0) {
			if (!cbc_get(a2, tw, 16))
				return cbc_err(EFAULT);
			if ((int64_t)tw[0] < 0 || tw[1] >= 1000000000ull)
				return cbc_err(EINVAL);
			ts.tv_sec = (time_t)(int64_t)tw[0];
			ts.tv_nsec = (long)tw[1];
			tsp = &ts;
		}
#if defined(__linux__) && defined(SYS_futex)
		{
			long sr;

			if (!tsp || a3 == 0)
				sr = syscall(SYS_futex, (void *)(uintptr_t)a0, 128, (uint32_t)a1, tsp, NULL, 0);
			else if (a3 == 1)
				sr = syscall(SYS_futex, (void *)(uintptr_t)a0, 9 | 128 | 256, (uint32_t)a1, tsp, NULL,
					     0xffffffffu);
			else if (a3 == 2)
				sr = syscall(SYS_futex, (void *)(uintptr_t)a0, 9 | 128, (uint32_t)a1, tsp, NULL,
					     0xffffffffu);
			else
				return cbc_err(EINVAL);
			return sr < 0 ? cbc_err(errno) : 0;
		}
#elif defined(__APPLE__)
		{
			uint32_t *uaddr = (uint32_t *)(uintptr_t)a0;
			uint32_t timeout_us = 0u;
			int r;
			if (__atomic_load_n(uaddr, __ATOMIC_SEQ_CST) != (uint32_t)a1)
				return cbc_err(EAGAIN);
			if (tsp) {
				uint64_t sec_diff;
				int64_t nsec_diff;
				if (a3 == 0) {
					if (ts.tv_sec == 0 && ts.tv_nsec == 0)
						return cbc_err(ETIMEDOUT);
					sec_diff = (uint64_t)ts.tv_sec;
					nsec_diff = (int64_t)ts.tv_nsec;
				} else if (a3 == 1 || a3 == 2) {
					struct timespec now;
					clock_gettime(a3 == 2 ? CLOCK_MONOTONIC : CLOCK_REALTIME, &now);
					if ((int64_t)ts.tv_sec < (int64_t)now.tv_sec ||
					    ((int64_t)ts.tv_sec == (int64_t)now.tv_sec &&
					     (int64_t)ts.tv_nsec <= (int64_t)now.tv_nsec))
						return cbc_err(ETIMEDOUT);
					sec_diff = (uint64_t)(int64_t)ts.tv_sec - (uint64_t)(int64_t)now.tv_sec;
					nsec_diff = (int64_t)ts.tv_nsec - (int64_t)now.tv_nsec;
					if (nsec_diff < 0) {
						sec_diff--;
						nsec_diff += 1000000000LL;
					}
				} else {
					return cbc_err(EINVAL);
				}
				if (sec_diff > (uint64_t)(UINT32_MAX / 1000000u)) {
					timeout_us = UINT32_MAX;
				} else {
					uint64_t rem_us = sec_diff * 1000000ull + ((uint64_t)nsec_diff + 999ull) / 1000ull;
					timeout_us = rem_us > UINT32_MAX ? UINT32_MAX : (uint32_t)rem_us;
					if (timeout_us == 0u)
						timeout_us = 1u;
				}
			}
			/* __ulock_wait returns >= 0 both on wake and on *uaddr != a1 mismatch; returning 0 on a
			 * concurrent value race between the check above and the syscall is a benign spurious wake. */
			r = ctil_ulock_wait32(uaddr, (uint32_t)a1, timeout_us);
			return r < 0 ? cbc_err(-r) : 0;
		}
#else
		{
			uint32_t b = cbc_futex_hash(a0);
			uint32_t *uaddr = (uint32_t *)(uintptr_t)a0;
			int err = 0;

			pthread_once(&cbc_futex_once, cbc_futex_init);
			pthread_mutex_lock(&cbc_futex_tbl[b].mu);
			if (__atomic_load_n(uaddr, __ATOMIC_SEQ_CST) != (uint32_t)a1) {
				pthread_mutex_unlock(&cbc_futex_tbl[b].mu);
				return cbc_err(EAGAIN);
			}
			if (!tsp) {
				err = pthread_cond_wait(&cbc_futex_tbl[b].cv, &cbc_futex_tbl[b].mu);
			} else {
				struct timespec absts = ts;

				if (a3 == 0) {
					struct timespec now;

					clock_gettime(CLOCK_REALTIME, &now);
					absts.tv_sec = now.tv_sec + ts.tv_sec;
					absts.tv_nsec = now.tv_nsec + ts.tv_nsec;
				} else if (a3 == 2) {
					struct timespec now_m, now_r;

					clock_gettime(CLOCK_MONOTONIC, &now_m);
					clock_gettime(CLOCK_REALTIME, &now_r);
					absts.tv_sec = now_r.tv_sec + (ts.tv_sec - now_m.tv_sec);
					absts.tv_nsec = now_r.tv_nsec + (ts.tv_nsec - now_m.tv_nsec);
				}
				while (absts.tv_nsec >= 1000000000L) {
					absts.tv_sec++;
					absts.tv_nsec -= 1000000000L;
				}
				while (absts.tv_nsec < 0) {
					absts.tv_sec--;
					absts.tv_nsec += 1000000000L;
				}
				err = pthread_cond_timedwait(&cbc_futex_tbl[b].cv, &cbc_futex_tbl[b].mu, &absts);
			}
			pthread_mutex_unlock(&cbc_futex_tbl[b].mu);
			return err == 0 ? 0 : cbc_err(err);
		}
#endif
#else
		return cbc_err(ENOSYS);
#endif
	}
	case 62: { /* futex-wake (addr, count) */
#if CTIL_WMEM_NATIVE
#if defined(__linux__) && defined(SYS_futex)
		long sr = syscall(SYS_futex, (void *)(uintptr_t)a0, 1 | 128, (int)a1, NULL, NULL, 0);

		return sr < 0 ? cbc_err(errno) : (int64_t)sr;
#elif defined(__APPLE__)
		if ((int32_t)a1 <= 0)
			return 0;
		{
			int r = ctil_ulock_wake32((uint32_t *)(uintptr_t)a0, (int32_t)a1 > 1);
			return r < 0 ? cbc_err(-r) : (int64_t)(int32_t)a1;
		}
#else
		uint32_t b = cbc_futex_hash(a0);

		pthread_once(&cbc_futex_once, cbc_futex_init);
		pthread_mutex_lock(&cbc_futex_tbl[b].mu);
		/* all of them, whatever a1 says: a bucket holds the waiters of several addresses, and one signal
		 * may go to another address's. A futex wait may return with no wake, so its caller looks again. */
		pthread_cond_broadcast(&cbc_futex_tbl[b].cv);
		pthread_mutex_unlock(&cbc_futex_tbl[b].mu);
		return (int64_t)a1;
#endif
#else
		return cbc_err(ENOSYS);
#endif
	}
	case 63: { /* getauxval (type) */
		if (a0 == 6) { /* AT_PAGESZ */
			long pg = sysconf(_SC_PAGESIZE);

			return pg > 0 ? (int64_t)pg : 4096;
		}
#if defined(__linux__) && !defined(__xspe_cc__)
		if (a0 == 16) /* AT_HWCAP */
			return (int64_t)getauxval(AT_HWCAP);
		if (a0 == 26) /* AT_HWCAP2 */
			return (int64_t)getauxval(AT_HWCAP2);
#endif
		return 0;
	}
	case 64: { /* socket (domain, type, protocol) */
		int nb = 0, ce = 0, d = cbc_sock_domain(a0), t = cbc_sock_type(a1, &nb, &ce), fd;

		if (d < 0)
			return cbc_err(EAFNOSUPPORT);
		if (t < 0)
			return cbc_err(ESOCKTNOSUPPORT);
		fd = socket(d, t, (int)a2);
		if (fd < 0)
			return cbc_err(errno);
		cbc_sock_apply_flags(fd, nb, ce);
		return fd;
	}
	case 65: { /* bind (fd, addr, addrlen) */
		struct sockaddr_storage ss;
		socklen_t hlen = cbc_sockaddr_in(a1, a2, &ss);

		if (hlen == 0)
			return cbc_err(EINVAL);
		return bind((int)a0, (struct sockaddr *)&ss, hlen) < 0 ? cbc_err(errno) : 0;
	}
	case 66: /* listen (fd, backlog) */
		return listen((int)a0, (int)a1) < 0 ? cbc_err(errno) : 0;
	case 67: { /* accept (fd, addr, addrlen_ptr) */
		struct sockaddr_storage ss;
		socklen_t hlen = sizeof ss;
		int fd = accept((int)a0, a1 ? (struct sockaddr *)&ss : NULL, a1 ? &hlen : NULL);

		if (fd < 0)
			return cbc_err(errno);
		cbc_sock_apply_flags(fd, 0, 0);
		if (a1 && !cbc_sockaddr_out(a1, a2, &ss, hlen)) {
			close(fd);
			return cbc_err(EFAULT);
		}
		return fd;
	}
	case 68: { /* connect (fd, addr, addrlen) */
		struct sockaddr_storage ss;
		socklen_t hlen = cbc_sockaddr_in(a1, a2, &ss);

		if (hlen == 0)
			return cbc_err(EINVAL);
		return connect((int)a0, (struct sockaddr *)&ss, hlen) < 0 ? cbc_err(errno) : 0;
	}
	case 69: { /* sendto (fd, buf, len, flags, addr, addrlen) */
		uint8_t *p;
		uint32_t m = CTIL_N(cbc_span)(a1, a2, &p);
		int hfl = cbc_sock_msgflags(a3);
		ssize_t n;

		if (a4 == 0) {
			n = send((int)a0, p, m, hfl);
		} else {
			struct sockaddr_storage ss;
			socklen_t hlen = cbc_sockaddr_in(a4, a5, &ss);

			if (hlen == 0)
				return cbc_err(EINVAL);
			n = sendto((int)a0, p, m, hfl, (struct sockaddr *)&ss, hlen);
		}
		return n < 0 ? cbc_err(errno) : (int64_t)n;
	}
	case 70: { /* recvfrom (fd, buf, len, flags, addr, addrlen_ptr) */
		uint8_t *p;
		uint32_t m = CTIL_N(cbc_span)(a1, a2, &p);
		int hfl = cbc_sock_msgflags(a3);
		struct sockaddr_storage ss;
		socklen_t hlen = sizeof ss;
		ssize_t n;

		if (a4 == 0)
			n = recv((int)a0, p, m, hfl);
		else
			n = recvfrom((int)a0, p, m, hfl, (struct sockaddr *)&ss, &hlen);
		if (n < 0)
			return cbc_err(errno);
		if (a4 && !cbc_sockaddr_out(a4, a5, &ss, hlen))
			return cbc_err(EFAULT);
		return (int64_t)n;
	}
	case 71: /* sendmsg (fd, msghdr, flags) */
	case 72: { /* recvmsg (fd, msghdr, flags) */
#if CTIL_WMEM_NATIVE
		uint8_t raw[56];
		uint64_t name_ea, iov_ea, iovlen, ctrl_ea, ctrllen;
		uint32_t namelen;
		int32_t mflags;
		struct msghdr hm;
		struct sockaddr_storage ss;
		ssize_t n;

#ifndef MSG_CMSG_CLOEXEC
		if (a2 & 0x40000000u)    /* the descriptors would stay open in a program that this one starts */
			return cbc_err(EOPNOTSUPP);
#endif
		if (!cbc_get(a1, raw, sizeof raw))
			return cbc_err(EFAULT);
		memcpy(&name_ea, raw + 0, 8);
		memcpy(&namelen, raw + 8, 4);
		memcpy(&iov_ea, raw + 16, 8);
		memcpy(&iovlen, raw + 24, 8);
		memcpy(&ctrl_ea, raw + 32, 8);
		memcpy(&ctrllen, raw + 40, 8);
		memcpy(&mflags, raw + 48, 4);
		memset(&hm, 0, sizeof hm);
		if (name_ea) {
			if (k == 71) {
				socklen_t hlen = cbc_sockaddr_in(name_ea, namelen, &ss);

				if (hlen == 0)
					return cbc_err(EINVAL);
				hm.msg_name = &ss;
				hm.msg_namelen = hlen;
			} else {
				hm.msg_name = &ss;
				hm.msg_namelen = sizeof ss;
			}
		}
		hm.msg_iov = (struct iovec *)(uintptr_t)iov_ea;
		hm.msg_iovlen = (int)iovlen;
#if !defined(__linux__)
		{
			union { struct cmsghdr hdr; uint8_t b[1024]; } hctrl;
			if (ctrl_ea && ctrllen > 0) {
				if (k == 71) {
					const uint8_t *gbuf = (const uint8_t *)(uintptr_t)ctrl_ea;
					size_t off = 0, hlen = 0;

					while (off + 16 <= ctrllen) {
						uint64_t glen;
						int32_t glvl, gtype;
						size_t dlen, sp;
						struct cmsghdr *cm;

						memcpy(&glen, gbuf + off, 8);
						memcpy(&glvl, gbuf + off + 8, 4);
						memcpy(&gtype, gbuf + off + 12, 4);
						if (glen < 16 || off + glen > ctrllen)
							return cbc_err(EINVAL);
						dlen = (size_t)(glen - 16);
						sp = CMSG_SPACE(dlen);
						if (hlen + sp > sizeof hctrl.b)
							return cbc_err(EINVAL);
						cm = (struct cmsghdr *)(void *)(hctrl.b + hlen);
						memset(cm, 0, sp);
						cm->cmsg_len = (socklen_t)CMSG_LEN(dlen);
						cm->cmsg_level = (glvl == 1) ? SOL_SOCKET : glvl;
						cm->cmsg_type = (glvl == 1 && gtype == 1) ? SCM_RIGHTS : gtype;
						if (dlen > 0)
							memcpy(CMSG_DATA(cm), gbuf + off + 16, dlen);
						hlen += sp;
						off += (size_t)((glen + 7u) & ~(uint64_t)7u);
					}
					hm.msg_control = hlen ? hctrl.b : NULL;
					hm.msg_controllen = (socklen_t)hlen;
				} else {
					hm.msg_control = hctrl.b;
					hm.msg_controllen = (socklen_t)sizeof hctrl.b;
				}
			}
			hm.msg_flags = mflags;
			n = k == 71 ? sendmsg((int)a0, &hm, cbc_sock_msgflags(a2))
				    : recvmsg((int)a0, &hm, cbc_sock_msgflags(a2));
			if (n < 0)
				return cbc_err(errno);
			if (k == 72) {
				uint64_t cl = 0;
				int32_t mf = hm.msg_flags;

				if (ctrl_ea && ctrllen > 0 && hm.msg_controllen > 0) {
					uint8_t *gbuf = (uint8_t *)(uintptr_t)ctrl_ea;
					struct cmsghdr *cm;

					for (cm = CMSG_FIRSTHDR(&hm); cm; cm = CMSG_NXTHDR(&hm, cm)) {
						size_t hdr = (size_t)((const uint8_t *)CMSG_DATA(cm) - (const uint8_t *)cm);
						size_t dlen = (size_t)cm->cmsg_len > hdr ? (size_t)cm->cmsg_len - hdr : 0;
						uint64_t glen = 16u + (uint64_t)dlen;
						uint64_t gsp = (glen + 7u) & ~(uint64_t)7u;
						int32_t glvl = (cm->cmsg_level == SOL_SOCKET) ? 1 : cm->cmsg_level;
						int32_t gtype = (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS)
								? 1 : cm->cmsg_type;

						if (cl + glen > ctrllen) {
							mf |= 8; /* MSG_CTRUNC */
							break;
						}
						memcpy(gbuf + cl, &glen, 8);
						memcpy(gbuf + cl + 8, &glvl, 4);
						memcpy(gbuf + cl + 12, &gtype, 4);
						if (dlen > 0)
							memcpy(gbuf + cl + 16, CMSG_DATA(cm), dlen);
						if (cl + gsp <= ctrllen) {
							if (gsp > glen)
								memset(gbuf + cl + glen, 0, (size_t)(gsp - glen));
							cl += gsp;
						} else {
							cl += glen;
						}
					}
				}
				if (name_ea && hm.msg_namelen > 0) {
					uint8_t out[128];
					uint32_t need = cbc_sockaddr_pack((const struct sockaddr *)&ss, hm.msg_namelen, out);
					uint32_t putn = need < namelen ? need : namelen;

					if (putn > 0)
						(void)CTIL_N(cbc_put)(name_ea, out, putn);
					(void)CTIL_N(cbc_put)(a1 + 8, &need, 4);
				}
				(void)CTIL_N(cbc_put)(a1 + 40, &cl, 8);
				(void)CTIL_N(cbc_put)(a1 + 48, &mf, 4);
			}
			return (int64_t)n;
		}
#else
		hm.msg_control = (void *)(uintptr_t)ctrl_ea;
		hm.msg_controllen = (socklen_t)ctrllen;
		hm.msg_flags = mflags;
		n = k == 71 ? sendmsg((int)a0, &hm, cbc_sock_msgflags(a2))
			    : recvmsg((int)a0, &hm, cbc_sock_msgflags(a2));
		if (n < 0)
			return cbc_err(errno);
		if (k == 72) {
			uint64_t cl = (uint64_t)hm.msg_controllen;
			int32_t mf = hm.msg_flags;

			if (name_ea && hm.msg_namelen > 0) {
				uint8_t out[128];
				uint32_t need = cbc_sockaddr_pack((const struct sockaddr *)&ss, hm.msg_namelen, out);
				uint32_t putn = need < namelen ? need : namelen;

				if (putn > 0)
					(void)CTIL_N(cbc_put)(name_ea, out, putn);
				(void)CTIL_N(cbc_put)(a1 + 8, &need, 4);
			}
			(void)CTIL_N(cbc_put)(a1 + 40, &cl, 8);
			(void)CTIL_N(cbc_put)(a1 + 48, &mf, 4);
		}
		return (int64_t)n;
#endif
#else
		return cbc_err(ENOSYS);
#endif
	}
	case 73: { /* setsockopt (fd, level, optname, optval, optlen) */
		int hlvl, hopt;
		uint8_t val[128];

		if (!cbc_sock_opt(a1, a2, &hlvl, &hopt))
			return cbc_err(ENOPROTOOPT);
		if (a4 > sizeof val)
			return cbc_err(EINVAL);
		if (a4 > 0 && !cbc_get(a3, val, (uint32_t)a4))
			return cbc_err(EFAULT);
		if (a1 == 1 && (a2 == 20 || a2 == 21) && a4 == 16) {
			int64_t tv_in[2];
			struct timeval tv;

			memcpy(tv_in, val, 16);
			tv.tv_sec = (time_t)tv_in[0];
			tv.tv_usec = (suseconds_t)tv_in[1];
			return setsockopt((int)a0, hlvl, hopt, &tv, sizeof tv) < 0 ? cbc_err(errno) : 0;
		}
		return setsockopt((int)a0, hlvl, hopt, a4 ? (void *)val : NULL, (socklen_t)a4) < 0 ? cbc_err(errno) : 0;
	}
	case 74: { /* getsockopt (fd, level, optname, optval, optlen_ptr) */
		int hlvl, hopt;
		uint32_t cap = 0;
		socklen_t hlen;
		uint8_t val[128];

		if (!cbc_sock_opt(a1, a2, &hlvl, &hopt))
			return cbc_err(ENOPROTOOPT);
		if (!cbc_get(a4, &cap, 4))
			return cbc_err(EFAULT);
		if (a1 == 1 && (a2 == 20 || a2 == 21) && cap >= 16) {
			struct timeval tv;
			socklen_t tvl = sizeof tv;
			int64_t tv_out[2];
			uint32_t outlen = 16;

			if (getsockopt((int)a0, hlvl, hopt, &tv, &tvl) < 0)
				return cbc_err(errno);
			tv_out[0] = (int64_t)tv.tv_sec;
			tv_out[1] = (int64_t)tv.tv_usec;
			if (!CTIL_N(cbc_put)(a3, tv_out, 16) || !CTIL_N(cbc_put)(a4, &outlen, 4))
				return cbc_err(EFAULT);
			return 0;
		}
		hlen = cap < sizeof val ? (socklen_t)cap : (socklen_t)sizeof val;
		if (getsockopt((int)a0, hlvl, hopt, val, &hlen) < 0)
			return cbc_err(errno);
		if (a1 == 1 && a2 == 4 && hlen == 4) { /* SO_ERROR */
			int32_t se;

			memcpy(&se, val, 4);
			if (se != 0)
				se = (int32_t)-cbc_err(se);
			memcpy(val, &se, 4);
		}
		{
			uint32_t outlen = (uint32_t)hlen;

			if (outlen > 0 && !CTIL_N(cbc_put)(a3, val, outlen < cap ? outlen : cap))
				return cbc_err(EFAULT);
			if (!CTIL_N(cbc_put)(a4, &outlen, 4))
				return cbc_err(EFAULT);
		}
		return 0;
	}
	case 75: /* shutdown (fd, how) */
		if (a1 > 2)
			return cbc_err(EINVAL);
		return shutdown((int)a0, a1 == 0 ? SHUT_RD : a1 == 1 ? SHUT_WR : SHUT_RDWR) < 0 ? cbc_err(errno) : 0;
	case 76: /* getsockname (fd, addr, addrlen_ptr) */
	case 77: { /* getpeername (fd, addr, addrlen_ptr) */
		struct sockaddr_storage ss;
		socklen_t hlen = sizeof ss;
		int r = k == 76 ? getsockname((int)a0, (struct sockaddr *)&ss, &hlen)
				: getpeername((int)a0, (struct sockaddr *)&ss, &hlen);

		if (r < 0)
			return cbc_err(errno);
		if (!cbc_sockaddr_out(a1, a2, &ss, hlen))
			return cbc_err(EFAULT);
		return 0;
	}
	case 78: { /* socketpair (domain, type, protocol, sv_ptr) */
		int nb = 0, ce = 0, d = cbc_sock_domain(a0), t = cbc_sock_type(a1, &nb, &ce);
		int sv[2];
		int32_t out[2];

		if (d < 0)
			return cbc_err(EAFNOSUPPORT);
		if (t < 0)
			return cbc_err(ESOCKTNOSUPPORT);
		if (socketpair(d, t, (int)a2, sv) < 0)
			return cbc_err(errno);
		cbc_sock_apply_flags(sv[0], nb, ce);
		cbc_sock_apply_flags(sv[1], nb, ce);
		out[0] = (int32_t)sv[0];
		out[1] = (int32_t)sv[1];
		if (!CTIL_N(cbc_put)(a3, out, 8)) {
			close(sv[0]);
			close(sv[1]);
			return cbc_err(EFAULT);
		}
		return 0;
	}
	case 79: { /* getaddrinfo (node, service, hints_ptr, out_buf, out_max) */
		char node[256], serv[64];
		const char *np = NULL, *sp = NULL;
		struct addrinfo hints, *res = NULL, *cur;
		int32_t hbuf[4];
		uint32_t count = 0, maxn = (uint32_t)a4;
		int rc;

		if (a0 != 0) {
			if (!CTIL_N(cbc_path)(a0, node, sizeof node))
				return -2; /* EAI_NONAME */
			np = node;
		}
		if (a1 != 0) {
			if (!CTIL_N(cbc_path)(a1, serv, sizeof serv))
				return -8; /* EAI_SERVICE */
			sp = serv;
		}
		memset(&hints, 0, sizeof hints);
		if (a2 != 0) {
			int d, nb = 0, ce = 0;

			if (!cbc_get(a2, hbuf, 16))
				return -11; /* EAI_SYSTEM */
			if (hbuf[0] & 0x1) hints.ai_flags |= AI_PASSIVE;
			if (hbuf[0] & 0x2) hints.ai_flags |= AI_CANONNAME;
			if (hbuf[0] & 0x4) hints.ai_flags |= AI_NUMERICHOST;
			if (hbuf[0] & 0x400) hints.ai_flags |= AI_NUMERICSERV;
			d = cbc_sock_domain((uint64_t)(uint32_t)hbuf[1]);
			if (d < 0)
				return -6; /* EAI_FAMILY */
			hints.ai_family = d;
			if (hbuf[2] != 0) {
				int t = cbc_sock_type((uint64_t)(uint32_t)hbuf[2], &nb, &ce);

				if (t < 0)
					return -7; /* EAI_SOCKTYPE */
				hints.ai_socktype = t;
			}
			hints.ai_protocol = hbuf[3];
		}
		/* Fast path for numeric IPv4/IPv6 + numeric/NULL service (works in static binaries without NSS) */
		{
			struct in_addr a4b;
			struct in6_addr a6b;
			unsigned long port = 0;
			int port_ok = 1;

			if (sp && *sp) {
				char *end = NULL;

				port = strtoul(sp, &end, 10);
				if (!end || *end != '\0' || port > 65535ul)
					port_ok = 0;
			}
			if (port_ok && np && (hints.ai_family == AF_UNSPEC || hints.ai_family == AF_INET) &&
			    inet_pton(AF_INET, np, &a4b) == 1) {
				uint8_t rec[152];
				struct sockaddr_in sin;
				int32_t flds[4];
				uint32_t alen;

				if (maxn > 0) {
					memset(rec, 0, sizeof rec);
					memset(&sin, 0, sizeof sin);
					sin.sin_family = AF_INET;
					sin.sin_port = htons((uint16_t)port);
					sin.sin_addr = a4b;
					flds[0] = 0;
					flds[1] = 2;
					flds[2] = hints.ai_socktype ? cbc_sock_type_from_host(hints.ai_socktype) : 1;
					flds[3] = hints.ai_protocol ? hints.ai_protocol
								    : (flds[2] == 2 ? IPPROTO_UDP : IPPROTO_TCP);
					alen = cbc_sockaddr_pack((const struct sockaddr *)&sin, sizeof sin, rec + 24);
					memcpy(rec + 0, flds, 16);
					memcpy(rec + 16, &alen, 4);
					if (!CTIL_N(cbc_put)(a3, rec, sizeof rec))
						return -11;
					count = 1;
				}
				return (int64_t)count;
			}
			if (port_ok && np && (hints.ai_family == AF_UNSPEC || hints.ai_family == AF_INET6) &&
			    inet_pton(AF_INET6, np, &a6b) == 1) {
				uint8_t rec[152];
				struct sockaddr_in6 sin6;
				int32_t flds[4];
				uint32_t alen;

				if (maxn > 0) {
					memset(rec, 0, sizeof rec);
					memset(&sin6, 0, sizeof sin6);
					sin6.sin6_family = AF_INET6;
					sin6.sin6_port = htons((uint16_t)port);
					sin6.sin6_addr = a6b;
					flds[0] = 0;
					flds[1] = 10;
					flds[2] = hints.ai_socktype ? cbc_sock_type_from_host(hints.ai_socktype) : 1;
					flds[3] = hints.ai_protocol ? hints.ai_protocol
								    : (flds[2] == 2 ? IPPROTO_UDP : IPPROTO_TCP);
					alen = cbc_sockaddr_pack((const struct sockaddr *)&sin6, sizeof sin6, rec + 24);
					memcpy(rec + 0, flds, 16);
					memcpy(rec + 16, &alen, 4);
					if (!CTIL_N(cbc_put)(a3, rec, sizeof rec))
						return -11;
					count = 1;
				}
				return (int64_t)count;
			}
		}
		rc = getaddrinfo(np, sp, a2 ? &hints : NULL, &res);
		if (rc != 0)
			return cbc_gai_err(rc);
		for (cur = res; cur && count < maxn; cur = cur->ai_next) {
			uint8_t rec[152];
			int lf = cbc_sock_domain_from_host(cur->ai_family);
			uint32_t alen;
			int32_t flds[4];

			if (lf < 0 || !cur->ai_addr)
				continue;
			memset(rec, 0, sizeof rec);
			alen = cbc_sockaddr_pack(cur->ai_addr, cur->ai_addrlen, rec + 24);
			if (alen == 0)
				continue;
			flds[0] = 0;
			flds[1] = lf;
			flds[2] = cbc_sock_type_from_host(cur->ai_socktype);
			flds[3] = cur->ai_protocol;
			memcpy(rec + 0, flds, 16);
			memcpy(rec + 16, &alen, 4);
			if (!CTIL_N(cbc_put)(a3 + (uint64_t)count * sizeof rec, rec, sizeof rec)) {
				freeaddrinfo(res);
				return -11;
			}
			count++;
		}
		freeaddrinfo(res);
		return (int64_t)count;
	}
	case 80: { /* cas128 (addr, exp_ptr, new_lo, new_hi) -> 1 swapped, 0 mismatch */
		uint64_t exp[2];

		if ((a0 & 15u) != 0)
			return cbc_err(EINVAL);
		if (!cbc_get(a1, exp, 16))
			return cbc_err(EFAULT);
#if CTIL_WMEM_NATIVE
#if defined(__x86_64__) && !defined(__xspe_cc__) && \
    !(defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
		{
			uint64_t lo = exp[0], hi = exp[1];
			uint8_t ok;

			__asm__ __volatile__("lock cmpxchg16b %1\n\tsete %0"
					     : "=q"(ok), "+m"(*(volatile uint64_t(*)[2])(uintptr_t)a0),
					       "+a"(lo), "+d"(hi)
					     : "b"(a2), "c"(a3)
					     : "cc", "memory");
			if (!ok) {
				exp[0] = lo;
				exp[1] = hi;
				if (!CTIL_N(cbc_put)(a1, exp, 16))
					return cbc_err(EFAULT);
			}
			return ok ? 1 : 0;
		}
#elif defined(__aarch64__) && !defined(__xspe_cc__)
		{
			unsigned __int128 expect = ((unsigned __int128)exp[1] << 64) | exp[0];
			unsigned __int128 desire = ((unsigned __int128)a3 << 64) | a2;
			int ok = __atomic_compare_exchange_n((unsigned __int128 *)(uintptr_t)a0, &expect, desire, 0,
							     __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);

			if (!ok) {
				exp[0] = (uint64_t)expect;
				exp[1] = (uint64_t)(expect >> 64);
				if (!CTIL_N(cbc_put)(a1, exp, 16))
					return cbc_err(EFAULT);
			}
			return ok ? 1 : 0;
		}
#else
		{
			static pthread_mutex_t cbc_cas128_mu = PTHREAD_MUTEX_INITIALIZER;
			volatile uint64_t *slot = (volatile uint64_t *)(uintptr_t)a0;
			int ok;

			pthread_mutex_lock(&cbc_cas128_mu);
			ok = slot[0] == exp[0] && slot[1] == exp[1];
			if (ok) {
				slot[0] = a2;
				slot[1] = a3;
			} else {
				exp[0] = slot[0];
				exp[1] = slot[1];
			}
			pthread_mutex_unlock(&cbc_cas128_mu);
			if (!ok && !CTIL_N(cbc_put)(a1, exp, 16))
				return cbc_err(EFAULT);
			return ok ? 1 : 0;
		}
#endif
#else
		{
			uint64_t cur[2], desire[2] = {a2, a3};

			if (!cbc_get(a0, cur, 16))
				return cbc_err(EFAULT);
			if (cur[0] == exp[0] && cur[1] == exp[1]) {
				if (!CTIL_N(cbc_put)(a0, desire, 16))
					return cbc_err(EFAULT);
				return 1;
			}
			if (!CTIL_N(cbc_put)(a1, cur, 16))
				return cbc_err(EFAULT);
			return 0;
		}
#endif
	}
	case 81: { /* wait-line (addr, ticks) -> 0 */
#if defined(__x86_64__) && !defined(__xspe_cc__)
		if (a0 != 0) {
#if CTIL_WMEM_NATIVE
			static int cbc_mwaitx_state; /* 0 unknown, 1 no, 2 yes */
			int st = __atomic_load_n(&cbc_mwaitx_state, __ATOMIC_RELAXED);

			if (st == 0) {
				unsigned ca = 0, cb = 0, cc = 0, cd = 0;

				st = (__get_cpuid(0x80000001u, &ca, &cb, &cc, &cd) && ((cc >> 29) & 1u)) ? 2 : 1;
				__atomic_store_n(&cbc_mwaitx_state, st, __ATOMIC_RELAXED);
			}
			if (st == 2) {
				uint32_t t = (uint32_t)a1;

				__asm__ __volatile__("monitorx" : : "a"((const volatile void *)(uintptr_t)a0),
						     "c"(0), "d"(0));
				__asm__ __volatile__("mwaitx" : : "a"(0xf0), "b"(t), "c"(2));
				return 0;
			}
#endif
		}
		_mm_pause();
#elif defined(__aarch64__) && !defined(__xspe_cc__)
		__asm__ __volatile__("yield" ::: "memory");
#else
		(void)a0;
		(void)a1;
#endif
		return 0;
	}
	case 82: { /* rdtsc () -> 64-bit monotonic cycle/timestamp counter */
#if (defined(__x86_64__) || defined(__i386__)) && !defined(__xspe_cc__)
		return (int64_t)__rdtsc();
#elif defined(__aarch64__) && !defined(__xspe_cc__)
		uint64_t v;

		__asm__ __volatile__("mrs %0, cntvct_el0" : "=r"(v));
		return (int64_t)v;
#else
		struct timespec ts;

		clock_gettime(CLOCK_MONOTONIC, &ts);
		return (int64_t)((uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec);
#endif
	}
	case 83: { /* setitimer (which, new_ptr, old_ptr): ITIMER_REAL 0, ITIMER_VIRTUAL 1, ITIMER_PROF 2 */
		int hw;
		struct itimerval nv, ov;
		int64_t w4[4];

		if (a0 == 0)
			hw = ITIMER_REAL;
		else if (a0 == 1)
			hw = ITIMER_VIRTUAL;
		else if (a0 == 2)
			hw = ITIMER_PROF;
		else
			return cbc_err(EINVAL);
		memset(&ov, 0, sizeof ov);
		if (a1 != 0) {
			if (!cbc_get(a1, w4, 32))
				return cbc_err(EFAULT);
			if (w4[0] < 0 || w4[1] < 0 || w4[1] >= 1000000 || w4[2] < 0 || w4[3] < 0 || w4[3] >= 1000000)
				return cbc_err(EINVAL);
			nv.it_interval.tv_sec = (time_t)w4[0];
			nv.it_interval.tv_usec = (suseconds_t)w4[1];
			nv.it_value.tv_sec = (time_t)w4[2];
			nv.it_value.tv_usec = (suseconds_t)w4[3];
			if (setitimer(hw, &nv, a2 ? &ov : NULL) != 0)
				return cbc_err(errno);
		} else if (a2 != 0) {
			if (getitimer(hw, &ov) != 0)
				return cbc_err(errno);
		} else {
			return cbc_err(EFAULT);
		}
		if (a2 != 0) {
			w4[0] = (int64_t)ov.it_interval.tv_sec;
			w4[1] = (int64_t)ov.it_interval.tv_usec;
			w4[2] = (int64_t)ov.it_value.tv_sec;
			w4[3] = (int64_t)ov.it_value.tv_usec;
			if (!CTIL_N(cbc_put)(a2, w4, 32))
				return cbc_err(EFAULT);
		}
		return 0;
	}
	}
	return cbc_err(ENOSYS);
}

/* rlimit (which, new, old): Linux's numbers; 0 to 4 are the same on the other unix hosts, which number the open files (7)
 * and the address space (9) in their own way */
static int64_t cbc_sys_rlimit(uint64_t which, uint64_t new_ea, uint64_t old_ea)
{
	struct rlimit l;
	uint64_t w[2];

#ifdef __linux__
	if (which > 15)
		return cbc_err(EINVAL);
#else
	if (which == 7)
		which = RLIMIT_NOFILE;
	else if (which == 9)
		which = RLIMIT_AS;
	else if (which > 4)
		return cbc_err(EINVAL);
#endif
	if (old_ea != 0) {
		if (getrlimit((int)which, &l) != 0)
			return cbc_err(errno);
		w[0] = l.rlim_cur == RLIM_INFINITY ? UINT64_MAX : (uint64_t)l.rlim_cur;
		w[1] = l.rlim_max == RLIM_INFINITY ? UINT64_MAX : (uint64_t)l.rlim_max;
	}
	if (new_ea != 0) {
		uint64_t n[2];

		if (!cbc_get(new_ea, n, sizeof n))
			return cbc_err(EFAULT);
		l.rlim_cur = n[0] == UINT64_MAX ? RLIM_INFINITY : (rlim_t)n[0];
		l.rlim_max = n[1] == UINT64_MAX ? RLIM_INFINITY : (rlim_t)n[1];
		if (setrlimit((int)which, &l) != 0)
			return cbc_err(errno);
	}
	if (old_ea != 0 && !CTIL_N(cbc_put)(old_ea, w, sizeof w))
		return cbc_err(EFAULT);
	return 0;
}

int64_t CTIL_N(host_cbc_sys)(uint32_t k, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4,
                             uint64_t a5)
{
	char p0[4096], p1[4096];
	uint8_t *p;
	uint32_t m;
	int flags;
	ssize_t n;
	off_t off;
	struct timespec ts;

	(void)a3;
	(void)a4;
	(void)a5;
	switch (k) {
	case 1: /* read */
		m = CTIL_N(cbc_span)(a1, a2, &p);
		n = read((int)a0, p, m);
		return n < 0 ? cbc_err(errno) : n;
	case 2: /* write: what the resolute's own streams hold on fd 1 and 2 first, in order */
		if (a0 == 1)
			fflush(stdout);
		else if (a0 == 2)
			fflush(stderr);
		m = CTIL_N(cbc_span)(a1, a2, &p);
		n = write((int)a0, p, m);
		return n < 0 ? cbc_err(errno) : n;
	case 3: /* open: the bitcode's flags are Linux's */
		if (!CTIL_N(cbc_open_flags_ok)(a1))
			return cbc_err(EINVAL);
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		flags = (a1 & 3) == 0 ? O_RDONLY : (a1 & 3) == 1 ? O_WRONLY : O_RDWR;
		flags |= (a1 & 0x40 ? O_CREAT : 0) | (a1 & 0x80 ? O_EXCL : 0) | (a1 & 0x200 ? O_TRUNC : 0) | (a1 & 0x400 ? O_APPEND : 0);
		n = open(p0, flags | O_CLOEXEC, (mode_t)a2);
		return n < 0 ? cbc_err(errno) : n;
	case 4: /* close */
		return close((int)a0) < 0 ? cbc_err(errno) : 0;
	case 5: /* seek */
		if (a2 <= 2)
			off = lseek((int)a0, (off_t)(int64_t)a1, a2 == 0 ? SEEK_SET : a2 == 1 ? SEEK_CUR : SEEK_END);
#ifdef SEEK_DATA
		else if (a2 == 3)
			off = lseek((int)a0, (off_t)(int64_t)a1, SEEK_DATA);
#endif
#ifdef SEEK_HOLE
		else if (a2 == 4)
			off = lseek((int)a0, (off_t)(int64_t)a1, SEEK_HOLE);
#endif
		else
			return cbc_err(EINVAL);
		return off < 0 ? cbc_err(errno) : (int64_t)off;
	case 6: /* unlink */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		return unlink(p0) < 0 ? cbc_err(errno) : 0;
	case 7: /* rename */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0) || !CTIL_N(cbc_path)(a1, p1, sizeof p1))
			return cbc_err(ENAMETOOLONG);
		return rename(p0, p1) < 0 ? cbc_err(errno) : 0;
	case 8: { /* clock: two 64-bit words, seconds then nanoseconds; 0 realtime, 1 monotonic, 2 process CPU */
		clockid_t cid = a0 == 0 ? CLOCK_REALTIME
#ifdef CLOCK_PROCESS_CPUTIME_ID
			: a0 == 2 ? CLOCK_PROCESS_CPUTIME_ID
#endif
			: CLOCK_MONOTONIC;
		if (clock_gettime(cid, &ts) < 0)
			return cbc_err(errno);
		{
			uint64_t two[2] = {(uint64_t)ts.tv_sec, (uint64_t)ts.tv_nsec};

			if (!CTIL_N(cbc_put)(a1, two, 16))
				return cbc_err(EFAULT);
		}
		return 0;
	}
	case 9: /* getpid */
		return (int64_t)getpid();
	case 10: { /* map */
		uint64_t at = CTIL_N(cbc_map)(a0);

		return at ? (int64_t)at : cbc_err(ENOMEM);
	}
	case 11: /* unmap: release physical pages and recycle addresses in native mode */
#if CTIL_WMEM_NATIVE
		return cbc_unmap(a0, a1);
#else
		return 0;
#endif
	case 12: /* arg: the command line's argument a0 after the kit's name (host_arg's; the bitcode's
		  * sys maps the program's index to it: src/isa/cbc/sys.lisp) */
	case 13: { /* env: the environment's a0 */
		const char *v;

		if (k == 12) {
			/* 0xFFFFFFFE (sys.lisp's +cbc-arg-self+): the binary's own name, an ahead-of-time
			 * program's argument 0 */
			v = a0 == 0xFFFFFFFEu ? CTIL_N(argv)[0]
			    : a0 + 1 < (uint64_t)CTIL_N(argc) ? CTIL_N(argv)[a0 + 1] : NULL;
		} else {
			if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
				return cbc_err(ENAMETOOLONG);
			v = getenv(p0);
		}
		return v == NULL ? cbc_err(ENOENT) : CTIL_N(cbc_string_out)(v, a1, a2);
	}
	}
	if (k >= 14 && k <= 32)
		return cbc_sys_process(k, a0, a1, a2);
	if (k >= 33 && k <= 56)
		return cbc_sys_ext(k, a0, a1, a2, a3, a4, a5);
	if (k >= 57 && k <= 83)
		return cbc_sys_mt_sock(k, a0, a1, a2, a3, a4, a5);
	if (k == 84)
		return cbc_sys_rlimit(a0, a1, a2);
	fprintf(stderr, "cbc sys %" PRIu32 ": no such call (src/isa/cbc/sys.lisp: 1 to 84 reach the host, 0 ends "
	    "the program in the bitcode): -ENOSYS\n", k);
	return -38;
}

int64_t CTIL_N(host_cbc_hcall)(uint32_t k)
{
	fprintf(stderr, "cbc hcall %" PRIu32 ": this machine calls no host function (an ahead-of-time object does): "
	    "-ENOSYS\n", k);
	return -38;
}

int64_t CTIL_N(host_file_size)(uint32_t h)
{
	struct stat st;
	int fd = host_file_fd(h);
	if (fd < 0)
		return -4;
	if (fstat(fd, &st) != 0)
		return -5;
	return (int64_t)st.st_size;
}

int64_t CTIL_N(host_file_read)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	int fd = host_file_fd(h);
	uint64_t done = 0, room = CTIL_N(mem_room)(ea);
	if (fd < 0)
		return -4;
	if (n > room)
		n = (uint32_t)room;
	/* the read as a batch of pieces (filerd.h): one, or one a page where guest memory is mapped page by page */
	while (done < n) {
		struct filerd_piece piece[FILERD_BATCH];
		unsigned count = 0;
		uint64_t want = 0;
		int64_t got;
		while (count < FILERD_BATCH && done + want < n) {
			uint32_t at = (uint32_t)(ea + done + want), step = (uint32_t)(n - done - want);
#if CTIL_SOFT_ALIAS
			if (__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE) != NULL) {
				uint32_t page_rem = 4096u - (at & 4095u);
				if (step > page_rem)
					step = page_rem;
				piece[count].dst = CTIL_N(mem_at)(at);
			} else
#endif
				piece[count].dst = CTIL_MEM_PTR(at);
			piece[count].off = off + done + want;
			piece[count].len = step;
			want += step;
			count++;
		}
		got = filerd_batch(h, fd, piece, count);
		if (got < 0)
			return -5;
		if (got == 0)
			break;
		done += (uint64_t)got;
	}
	return (int64_t)done;
}

static uint64_t wmem_size;
static int wmem_reserved;
static uint8_t wmem_identity;
static uint8_t *wmem_res_base;
static uint64_t wmem_res_bytes;
static uint64_t wmem_usable_bytes;

static inline uint8_t *wmem_ptr(uint64_t ea)
{
	return (uint8_t *)((uintptr_t)CTIL_N(wmem) + (uintptr_t)ea);
}

static inline int wmem_fault_in_range(uintptr_t fault)
{
	return wmem_reserved && wmem_res_base &&
	       fault >= (uintptr_t)wmem_res_base &&
	       (uint64_t)(fault - (uintptr_t)wmem_res_base) < wmem_res_bytes;
}

static inline int wmem_ea_in_reserved(uint64_t ea, uint64_t len)
{
	uintptr_t p;
	if (!wmem_reserved || !wmem_res_base || ea >= wmem_size || len > wmem_size - ea)
		return 0;
	p = (uintptr_t)CTIL_N(wmem) + (uintptr_t)ea;
	return p >= (uintptr_t)wmem_res_base &&
	       (uint64_t)(p - (uintptr_t)wmem_res_base) <= wmem_usable_bytes &&
	       len <= wmem_usable_bytes - (uint64_t)(p - (uintptr_t)wmem_res_base);
}

int64_t CTIL_N(host_file_read_wide)(uint32_t h, uint64_t off, uint64_t ea, uint32_t n)
{
	int fd = host_file_fd(h);
	uint64_t done = 0;
	if (fd < 0)
		return -4;
	if (n == 0)
		return 0;
#if !CTIL_WMEM_NATIVE
	if (!wmem_ea_in_reserved(ea, 1))
		return -5;
	{
		uint64_t max_len = wmem_usable_bytes - (uint64_t)((uintptr_t)wmem_ptr(ea) - (uintptr_t)wmem_res_base);
		if ((uint64_t)n > max_len)
			n = (uint32_t)max_len;
	}
#endif
	{
		uint8_t *pw = CTIL_N(wmem_span)(ea, n);
		if (CTIL_WMEM_SPAN_OK(pw)) {
			struct filerd_piece piece[1];
			int64_t got;
			piece[0].dst = pw;
			piece[0].off = off;
			piece[0].len = n;
			got = filerd_batch(h, fd, piece, 1);
			if (got < 0)
				return -5;
			return got;
		}
	}
	while (done < n) {
		struct filerd_piece piece[FILERD_BATCH];
		unsigned count = 0;
		uint64_t want = 0;
		int64_t got;
		while (count < FILERD_BATCH && done + want < n) {
			uint64_t at = ea + done + want;
			uint32_t step = (uint32_t)(n - done - want);
			uint32_t page_rem = 4096u - (uint32_t)(at & 4095u);
			if (step > page_rem)
				step = page_rem;
			piece[count].dst = CTIL_N(wmem_at)(at);
			if (!piece[count].dst)
				break;
			piece[count].off = off + done + want;
			piece[count].len = step;
			want += step;
			count++;
		}
		if (count == 0)
			return done ? (int64_t)done : -5;
		got = filerd_batch(h, fd, piece, count);
		if (got < 0)
			return -5;
		if (got == 0)
			break;
		done += (uint64_t)got;
	}
	return (int64_t)done;
}

int32_t CTIL_N(host_file_close)(uint32_t h)
{
	int fd = host_file_fd(h);
	if (fd < 0)
		return -4;
	filerd_forget(h);
	close(fd);
	host_fd[h] = 0;
	return 0;
}

void CTIL_N(host_write_bytes)(uint32_t ea, uint32_t len)
{
	uint32_t i;
	int last = 0;
	/* the console's stream, as host_write_string's: an error's text (host_console_error) goes to stderr */
	for (i = 0; i < len; i++) {
		last = (int)ctil_guest_to_host_byte(*CTIL_N(mem_at)((uint32_t)(ea + i)));
		putc(last, CONSOLE);
	}
	if (len)
		console_ends(last);
}

int32_t CTIL_N(host_arg)(uint32_t i, uint32_t ea, uint32_t max)
{
	size_t n;
	if ((int64_t)i + 1 >= CTIL_N(argc))
		return -1;
	n = strlen(CTIL_N(argv)[i + 1]);
	if (n > max)
		n = max;
	if (n > CTIL_N(mem_room)(ea))
		n = (size_t)CTIL_N(mem_room)(ea);
	guest_put_host_bytes(ea, CTIL_N(argv)[i + 1], (uint32_t)n);
	return (int32_t)n;
}

/* the program's own name (argv[0]) at EA, at most MAX bytes -> its length, or -1 (src/lib/hosts.lisp) */
int32_t CTIL_N(host_program)(uint32_t ea, uint32_t max)
{
	size_t n;
	if (CTIL_N(argc) < 1 || CTIL_N(argv)[0] == NULL)
		return -1;
	n = strlen(CTIL_N(argv)[0]);
	if (n > max)
		n = max;
	if (n > CTIL_N(mem_room)(ea))
		n = (size_t)CTIL_N(mem_room)(ea);
	guest_put_host_bytes(ea, CTIL_N(argv)[0], (uint32_t)n);
	return (int32_t)n;
}

/* C's strtod of the LEN bytes at EA, strtof widened for SINGLE -> the double's bits (src/lib/hosts.lisp) */
uint64_t CTIL_N(host_strtod)(uint32_t ea, uint32_t len, uint32_t single)
{
	char buf[512];
	double d;
	uint64_t u;
	if (!guest_string(ea, len, buf, sizeof buf))
		return 0;
	d = single ? (double)strtof(buf, NULL) : strtod(buf, NULL);
	memcpy(&u, &d, sizeof u);
	return u;
}

/* 32 hex digits -> 16 bytes at guest EA; 0, or -1 when S is not that */
static int32_t put_hex_key(const char *s, uint32_t ea)
{
	int i;
	if (!s || strlen(s) != 32)
		return -1;
	for (i = 0; i < 16; i++) {
		unsigned v;
		if (sscanf(s + 2 * i, "%2x", &v) != 1)
			return -1;
		*CTIL_N(mem_at)((uint32_t)(ea + i)) = (uint8_t)v;
	}
	return 0;
}

/* ---- the PS3 loader's host interfaces (src/sys/ps3/loader/hosts.lisp) ---- */

/* the first 32 characters of the file PATH (a .dkey holds the key as hex) */
static int read_key_file(const char *path, char *hex)
{
	FILE *f = fopen(path, "rb");
	size_t k;
	if (!f)
		return -1;
	k = fread(hex, 1, 32, f);
	fclose(f);
	hex[k] = 0;
	return k == 32 ? 0 : -1;
}

/* the disc key, in this order: --dkey as 32 hex digits, or the name of
 * a .dkey file; else <dir>/<image name>.dkey, the image being the host file
 * opened last (the loader asks right after opening it), <dir> --keys
 * or else the directory "keys" beside the image. The key is never printed. */
int32_t CTIL_N(host_disc_key)(uint32_t ea)
{
	const char *k = CTIL_N(setting)("DISC_KEY"), *dir = CTIL_N(setting)("KEYS_DIR");
	char hex[33], path[8192], image[4096], *base, *dot;
	int n;
	if (k && *k)
		return put_hex_key(k, ea) == 0 || (read_key_file(k, hex) == 0 && put_hex_key(hex, ea) == 0) ? 0 : -1;
	if (!last_opened[0])
		return -1;
	snprintf(image, sizeof image, "%s", last_opened);
	base = strrchr(image, '/');
	if (base)
		*base++ = 0;
	else
		base = image;
	dot = strrchr(base, '.');
	if (dot)
		*dot = 0;
	if (dir && *dir)
		n = snprintf(path, sizeof path, "%s/%s.dkey", dir, base);
	else
		n = snprintf(path, sizeof path, "%s/keys/%s.dkey", base == image ? "." : image, base);
	/* a path cut short would name another file: no key, not that file's */
	if (n < 0 || (size_t)n >= sizeof path)
		return -1;
	return read_key_file(path, hex) == 0 && put_hex_key(hex, ea) == 0 ? 0 : -1;
}

/* an NPDRM license: <--rap-dir>/<content id>.rap, else --klicensee
 * (32 hex digits) */
int32_t CTIL_N(host_npdrm_license)(uint32_t cid, uint32_t ea)
{
	const char *dir = CTIL_N(setting)("RAP_DIR");
	char id[49], path[4096];
	if (dir && guest_string(cid, 48, id, sizeof id)) {
		FILE *f;
		snprintf(path, sizeof path, "%s/%s.rap", dir, id);
		f = fopen(path, "rb");
		if (f) {
			uint8_t rap[16];
			size_t k = fread(rap, 1, 16, f);
			fclose(f);
			if (k == 16) {
				memcpy(CTIL_N(mem_at)(ea + 15) - 15, rap, 16);
				return 1;
			}
		}
	}
	return put_hex_key(CTIL_N(setting)("KLICENSEE"), ea) == 0 ? 2 : -1;
}

/* where ScarletNX reads the Switch's keys files ([SCARLETNX] setup.c, snx_keys_found, and common.c,
 * snx_user_data_dir): its data folder ($XDG_DATA_HOME/scarletnx when that is absolute, else
 * ~/.local/share/scarletnx; ~/Library/Application Support/scarletnx on macOS: ST_DATA's), then ~/.switch. WHICH 0 is
 * prod.keys, 1 title.keys -> the length of the first path that is a file, written at EA (at most MAX bytes), or
 * -1 (src/os/horizon/loader/keys.lisp) */
int32_t CTIL_N(host_nx_keys_path)(uint32_t which, uint32_t ea, uint32_t max)
{
	const char *name = which == 0 ? "prod.keys" : "title.keys";
	const char *home = getenv("HOME");
	char path[4096], base[4096];
	struct stat st;
	int k;
	for (k = 0; k < 2; k++) {
		int n = -1;
		if (k == 1) {
			if (home && *home)
				n = snprintf(path, sizeof path, "%s/.switch/%s", home, name);
		} else if (state_base(ST_DATA, base, sizeof base) == 0) {
			n = snprintf(path, sizeof path, "%s/scarletnx/%s", base, name);
		}
		/* a path cut short would name another file */
		if (n < 0 || (size_t)n >= sizeof path || (uint32_t)n > max || stat(path, &st) != 0 || !S_ISREG(st.st_mode))
			continue;
		guest_put_host_bytes(ea, path, (uint32_t)n);
		return n;
	}
	return -1;
}

static int asset_dir_from_self(char *out, size_t size)
{
	char exe[4096];
	const char *a0 = CTIL_N(argv) ? CTIL_N(argv)[0] : NULL;
	const char *slash;
	size_t dlen;
	exe[0] = 0;
#if defined(__ANDROID__) && (!defined(__ANDROID_API__) || __ANDROID_API__ >= 21)
	/* In a NativeActivity app this code is a shared library loaded into app_process, so
	   /proc/self/exe points to /system/bin/app_process64. dladdr gives the APK's nativeLibraryDir
	   where sibling executables such as libxspe_cli.so live (matching tools/gui/front.c). */
	{
		Dl_info di;
		if (dladdr && dladdr((void *)(uintptr_t)asset_dir_from_self, &di) && di.dli_fname && di.dli_fname[0] == '/')
			snprintf(exe, sizeof exe, "%s", di.dli_fname);
	}
#endif
#if defined(__FreeBSD__) || defined(__DragonFly__)
	{
		int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PATHNAME, -1};
		size_t n = sizeof exe;
		if (sysctl(mib, 4, exe, &n, NULL, 0) != 0)
			exe[0] = 0;
	}
#elif defined(__linux__)
	if (!exe[0]) {
		ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1);
		if (n > 0)
			exe[n] = 0;
	}
#elif defined(__APPLE__)
	{
		uint32_t n = (uint32_t)sizeof exe;
		char tmp[4096];
		if (_NSGetExecutablePath(tmp, &n) == 0 && !realpath(tmp, exe))
			snprintf(exe, sizeof exe, "%s", tmp);
	}
#endif
	if (!exe[0] && a0 && *a0) {
		if (strchr(a0, '/')) {
			snprintf(exe, sizeof exe, "%s", a0);
		} else {
			const char *path = getenv("PATH");
			if (path && *path) {
				const char *p = path;
				while (*p) {
					const char *colon = strchr(p, ':');
					size_t len = colon ? (size_t)(colon - p) : strlen(p);
					size_t alen = strlen(a0);
					if (len > 0 && len + 1 + alen + 1 <= sizeof exe) {
						/* DIR/A0 with its terminator: at most sizeof exe bytes, as checked
						 * (snprintf's %.*s let gcc 16 see 8190, -Werror=format-truncation) */
						char cand[sizeof exe];
						memcpy(cand, p, len);
						cand[len] = '/';
						memcpy(cand + len + 1, a0, alen + 1);
						if (access(cand, X_OK) == 0) {
							snprintf(exe, sizeof exe, "%s", cand);
							break;
						}
					}
					if (!colon)
						break;
					p = colon + 1;
				}
			}
		}
	}
	slash = strrchr(exe, '/');
	if (!slash)
		return 0;
	dlen = (size_t)(slash - exe);
	if (dlen == 0) {
		if (size < 2)
			return 0;
		out[0] = '/';
		out[1] = 0;
		return 1;
	}
	if (dlen >= size)
		return 0;
	memcpy(out, exe, dlen);
	out[dlen] = 0;
	return 1;
}

/* a build-tree or installed asset named by RLEN bytes at REL -> the resolved host path written at EA (at most
 * MAX bytes) and its length, or -1 when no candidate exists. Checks next to the running binary, ScarletNX's data
 * folder ($XDG_DATA_HOME/scarletnx, else ~/.local/share/scarletnx; ~/Library/Application Support/scarletnx on
 * macOS), then REL itself against the current folder. */
int32_t CTIL_N(host_asset_path)(uint32_t rel, uint32_t rlen, uint32_t ea, uint32_t max)
{
	char name[4096], dir[4096], base[4096], path[4096];
	struct stat st;
	int has_dir, k;
	if (rlen == 0 || !guest_string(rel, rlen, name, sizeof name))
		return -1;
	has_dir = asset_dir_from_self(dir, sizeof dir);
	for (k = 0; k < 3; k++) {
		int n = -1;
		if (k == 0) {
			if (has_dir)
				n = snprintf(path, sizeof path, "%s%s%s", dir,
					     dir[0] == '/' && dir[1] == 0 ? "" : "/", name);
		} else if (k == 1) {
			if (state_base(ST_DATA, base, sizeof base) == 0)
				n = snprintf(path, sizeof path, "%s/scarletnx/%s", base, name);
		} else {
			n = snprintf(path, sizeof path, "%s", name);
		}
		/* a path cut short would name another file */
		if (n <= 0 || (size_t)n >= sizeof path || (uint32_t)n > max || stat(path, &st) != 0 ||
		    !S_ISREG(st.st_mode))
			continue;
		guest_put_host_bytes(ea, path, (uint32_t)n);
		return n;
	}
	return -1;
}

/* the directory of the running binary at EA, at most MAX bytes -> its length, or -1 (src/lib/hosts.lisp) */
/* the calling (main) thread's stack in bytes, raised towards WANT where the host lets a running process */
uint64_t CTIL_N(host_stack_reserve)(uint64_t want)
{
#if defined(__APPLE__)
	/* the main thread's is the link's (-stack_size) */
	(void)want;
	return pthread_get_stacksize_np(pthread_self());
#else
	struct rlimit l; /* FreeBSD's rlim_t is signed */
	if (getrlimit(RLIMIT_STACK, &l) != 0)
		return 0;
	if (l.rlim_cur != RLIM_INFINITY && (uint64_t)l.rlim_cur < want) {
		struct rlimit up = l;
		up.rlim_cur = l.rlim_max != RLIM_INFINITY && (uint64_t)l.rlim_max < want ? l.rlim_max : (rlim_t)want;
		if (setrlimit(RLIMIT_STACK, &up) == 0)
			l = up;
	}
	return l.rlim_cur == RLIM_INFINITY || (uint64_t)l.rlim_cur > want ? want : (uint64_t)l.rlim_cur;
#endif
}

int32_t CTIL_N(host_self_dir)(uint32_t ea, uint32_t max)
{
	char dir[4096];
	size_t n;
	if (!asset_dir_from_self(dir, sizeof dir))
		return -1;
	n = strlen(dir);
	if (n == 0 || n > max || n > CTIL_N(mem_room)(ea))
		return -1;
	guest_put_host_bytes(ea, dir, (uint32_t)n);
	return (int32_t)n;
}

/* a folder of the user's (src/lib/hosts.lisp): 0 their own, 1 the settings of xspe's menus, which is made. The menu in C has
 * the same rule (tools/gui/front.c, fe_conf_path) */
int32_t CTIL_N(host_user_dir)(uint32_t which, uint32_t ea, uint32_t max)
{
	const char *home = getenv("HOME"), *xdg = getenv("XDG_CONFIG_HOME");
	char dir[4096];
	int n;
	if (which == 0)
		n = snprintf(dir, sizeof dir, "%s", home ? home : "");
	else if (xdg && xdg[0])
		n = snprintf(dir, sizeof dir, "%s", xdg);
	else
		n = snprintf(dir, sizeof dir, "%s", home && home[0] ? home : "");
	if (n <= 0)
		return -1;
	if ((size_t)n + sizeof "/.config/xspe" > sizeof dir)
		return -2;
	if (which != 0) {
		size_t need = (size_t)n + ((!xdg || !xdg[0]) ? sizeof "/.config/xspe" - 1 : sizeof "/xspe" - 1);
		if (need > max || need > CTIL_N(mem_room)(ea))
			return -2;
		if (!xdg || !xdg[0])
			n += snprintf(dir + n, sizeof dir - (size_t)n, "/.config");
		mkdir(dir, 0777);
		n += snprintf(dir + n, sizeof dir - (size_t)n, "/xspe");
		mkdir(dir, 0777);
	}
	if ((uint32_t)n > max || (uint32_t)n > CTIL_N(mem_room)(ea))
		return -2;
	guest_put_host_bytes(ea, dir, (uint32_t)n);
	return n;
}

/* OS UI preferences bitmask (src/lib/hosts.lisp):
 * bit 0 = dark mode, bit 1 = high contrast, bit 2 = reduced motion, bits 8..15 = text scale % (0 = 100%).
 * Probed from native OS settings without external library dependencies. */
#if !defined(__APPLE__) && !defined(__ANDROID__)
static int ui_ci_contains(const char *hay, const char *needle)
{
	size_t nl = strlen(needle);
	if (nl == 0)
		return 1;
	for (; *hay; hay++) {
		size_t i = 0;
		while (i < nl && hay[i]) {
			char a = hay[i], b = needle[i];
			if (a >= 'A' && a <= 'Z') a = (char)(a + 32);
			if (b >= 'A' && b <= 'Z') b = (char)(b + 32);
			if (a != b) break;
			i++;
		}
		if (i == nl)
			return 1;
	}
	return 0;
}

static void ui_scan_ini(const char *path, uint32_t *flags, uint32_t *scale)
{
	FILE *f = fopen(path, "r");
	char line[512];
	if (!f)
		return;
	while (fgets(line, sizeof line, f)) {
		char *p = line;
		char *eq, *val;
		while (*p == ' ' || *p == '\t')
			p++;
		if (*p == '#' || *p == ';' || *p == '[' || *p == '\0' || *p == '\n' || *p == '\r')
			continue;
		eq = strchr(p, '=');
		if (!eq)
			continue;
		*eq = 0;
		val = eq + 1;
		while (*val == ' ' || *val == '\t')
			val++;
		if (ui_ci_contains(p, "gtk-application-prefer-dark-theme")) {
			if (val[0] == '1' || ui_ci_contains(val, "true"))
				*flags |= 1u;
		} else if (ui_ci_contains(p, "gtk-theme-name") || ui_ci_contains(p, "colorscheme")) {
			if (ui_ci_contains(val, "highcontrast") || ui_ci_contains(val, "high-contrast"))
				*flags |= 2u;
			if (ui_ci_contains(val, "dark"))
				*flags |= 1u;
		} else if (ui_ci_contains(p, "gtk-enable-animations")) {
			if (val[0] == '0' || ui_ci_contains(val, "false"))
				*flags |= 4u;
		} else if (ui_ci_contains(p, "animationdurationfactor")) {
			if (val[0] == '0' && (val[1] == '\0' || val[1] == '\n' || val[1] == '\r' ||
			                      (val[1] == '.' && val[2] == '0')))
				*flags |= 4u;
		} else if (ui_ci_contains(p, "gtk-xft-dpi")) {
			int64_t dpi = (int64_t)strtoll(val, NULL, 10);
			if (dpi > 98304) {
				uint64_t pct = ((uint64_t)dpi * 100ULL) / 98304ULL;
				if (pct > 200ULL) pct = 200ULL;
				if ((uint32_t)pct > *scale) *scale = (uint32_t)pct;
			}
		}
	}
	fclose(f);
}
#endif

#if defined(__ANDROID__)
static uint32_t unix_ui_prefs_val = 0u;
void ctil_unix_set_ui_prefs(uint32_t v)
{
	__atomic_store_n(&unix_ui_prefs_val, v, __ATOMIC_RELEASE);
}
#endif

uint32_t CTIL_N(host_ui_prefs)(void)
{
#if defined(__ANDROID__)
	return __atomic_load_n(&unix_ui_prefs_val, __ATOMIC_ACQUIRE);
#elif defined(__APPLE__)
	/* macOS / iOS: query CFPreferences dynamically so CLI targets need no CoreFoundation link flag. */
	uint32_t flags = 0u;
	void *cf = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_LAZY);
	if (cf) {
		typedef unsigned long cf_tid_t;
		typedef const void *(*cf_str_fn)(const void *, const char *, uint32_t);
		typedef const void *(*cf_pref_fn)(const void *, const void *);
		typedef cf_tid_t (*cf_get_tid_fn)(const void *);
		typedef cf_tid_t (*cf_type_id_fn)(void);
		typedef uint8_t (*cf_bool_fn)(const void *);
		typedef uint8_t (*cf_num_fn)(const void *, long, void *);
		typedef uint8_t (*cf_cstr_fn)(const void *, char *, long, uint32_t);
		typedef void (*cf_rel_fn)(const void *);
		cf_str_fn mkstr = NULL;
		cf_pref_fn getpref = NULL;
		cf_get_tid_fn get_tid = NULL;
		cf_type_id_fn str_tid = NULL, bool_tid = NULL, num_tid = NULL;
		cf_bool_fn getbool = NULL;
		cf_num_fn getnum = NULL;
		cf_cstr_fn getcstr = NULL;
		cf_rel_fn rel = NULL;
		const void **any_app = (const void **)dlsym(cf, "kCFPreferencesAnyApplication");
#define CF_LOAD(dst, sym) do { void *_s = dlsym(cf, sym); memcpy(&(dst), &_s, sizeof (dst)); } while (0)
		CF_LOAD(mkstr, "CFStringCreateWithCString");
		CF_LOAD(getpref, "CFPreferencesCopyAppValue");
		CF_LOAD(get_tid, "CFGetTypeID");
		CF_LOAD(str_tid, "CFStringGetTypeID");
		CF_LOAD(bool_tid, "CFBooleanGetTypeID");
		CF_LOAD(num_tid, "CFNumberGetTypeID");
		CF_LOAD(getbool, "CFBooleanGetValue");
		CF_LOAD(getnum, "CFNumberGetValue");
		CF_LOAD(getcstr, "CFStringGetCString");
		CF_LOAD(rel, "CFRelease");
#undef CF_LOAD
		if (mkstr && getpref && get_tid && str_tid && bool_tid && num_tid &&
		    getbool && getnum && getcstr && rel && any_app) {
			cf_tid_t tid_str = str_tid(), tid_bool = bool_tid(), tid_num = num_tid();
			const void *k_style = mkstr(NULL, "AppleInterfaceStyle", 0x08000100u);
			const void *v_style = k_style ? getpref(k_style, *any_app) : NULL;
			if (v_style) {
				char buf[32] = {0};
				if (get_tid(v_style) == tid_str &&
				    getcstr(v_style, buf, (long)sizeof buf, 0x08000100u) && strcmp(buf, "Dark") == 0)
					flags |= 1u;
				rel(v_style);
			}
			if (k_style) rel(k_style);
			const void *dom = mkstr(NULL, "com.apple.universalaccess", 0x08000100u);
			const void *k_hc = mkstr(NULL, "increaseContrast", 0x08000100u);
			const void *k_rm = mkstr(NULL, "reduceMotion", 0x08000100u);
			if (dom && k_hc) {
				const void *v = getpref(k_hc, dom);
				if (v) {
					cf_tid_t vt = get_tid(v);
					int nv = 0;
					if ((vt == tid_bool && getbool(v)) || (vt == tid_num && getnum(v, 9L, &nv) && nv != 0))
						flags |= 2u;
					rel(v);
				}
			}
			if (dom && k_rm) {
				const void *v = getpref(k_rm, dom);
				if (v) {
					cf_tid_t vt = get_tid(v);
					int nv = 0;
					if ((vt == tid_bool && getbool(v)) || (vt == tid_num && getnum(v, 9L, &nv) && nv != 0))
						flags |= 4u;
					rel(v);
				}
			}
			if (k_rm) rel(k_rm);
			if (k_hc) rel(k_hc);
			if (dom) rel(dom);
		}
		dlclose(cf);
	}
	return flags;
#else
	const char *home = getenv("HOME"), *xdg = getenv("XDG_CONFIG_HOME");
	char path[4096];
	uint32_t flags = 0u, scale = 0u;
	int n;
	if (xdg && xdg[0]) {
		n = snprintf(path, sizeof path, "%s/gtk-4.0/settings.ini", xdg);
		if (n > 0 && n < (int)sizeof path) ui_scan_ini(path, &flags, &scale);
		n = snprintf(path, sizeof path, "%s/gtk-3.0/settings.ini", xdg);
		if (n > 0 && n < (int)sizeof path) ui_scan_ini(path, &flags, &scale);
		n = snprintf(path, sizeof path, "%s/kdeglobals", xdg);
		if (n > 0 && n < (int)sizeof path) ui_scan_ini(path, &flags, &scale);
	} else if (home && home[0]) {
		n = snprintf(path, sizeof path, "%s/.config/gtk-4.0/settings.ini", home);
		if (n > 0 && n < (int)sizeof path) ui_scan_ini(path, &flags, &scale);
		n = snprintf(path, sizeof path, "%s/.config/gtk-3.0/settings.ini", home);
		if (n > 0 && n < (int)sizeof path) ui_scan_ini(path, &flags, &scale);
		n = snprintf(path, sizeof path, "%s/.config/kdeglobals", home);
		if (n > 0 && n < (int)sizeof path) ui_scan_ini(path, &flags, &scale);
	}
	return flags | ((scale & 0xFFu) << 8);
#endif
}

/* 1 when the host path of LEN bytes at PATH is a regular file with an execute bit, 0 else (src/lib/hosts.lisp) */
uint32_t CTIL_N(host_file_exec_p)(uint32_t path, uint32_t len)
{
	char name[4096];
	struct stat st;
	if (!guest_string(path, len, name, sizeof name))
		return 0;
	return stat(name, &st) == 0 && S_ISREG(st.st_mode) && (st.st_mode & 0111) != 0 ? 1u : 0u;
}

/* the command packed in the LEN bytes at EA, NUL-terminated strings, into BUF and ARGS (their list, a NULL behind it)
 * -> 1, or 0 when it is none */
enum { EXEC_BYTES = 16384, EXEC_ARGS = 32 };
static int exec_args(uint32_t ea, uint32_t len, char buf[EXEC_BYTES], char *args[EXEC_ARGS])
{
	uint32_t pos = 0;
	int argc = 0;
	if (len == 0 || len > EXEC_BYTES || len > CTIL_N(mem_room)(ea))
		return 0;
	CTIL_N(mem_copy_from)((uint8_t *)buf, ea, len);
#if CTIL_EXEC_EBCDIC
	for (uint32_t k = 0; k < len; k++)
		buf[k] = (char)ctil_guest_to_host_byte((uint8_t)buf[k]);
#endif
	if (buf[len - 1] != 0)
		return 0;
	while (pos < len) {
		if (argc >= EXEC_ARGS - 1)
			return 0;
		args[argc++] = buf + pos;
		while (pos < len && buf[pos] != 0)
			pos++;
		pos++;
	}
	args[argc] = NULL;
	return args[0][0] != 0;
}

/* ARGS started -> its pid, or -1 when it did not start. OUT not -1: a child of its own, in a process group of its own,
 * that prints into OUT and reads nothing */
static pid_t exec_start(char *args[EXEC_ARGS], int out)
{
	int pfd[2], none;
	pid_t pid;
	char errb = 0;
	ssize_t nr;
	if (pipe(pfd) != 0)
		return -1;
	(void)fcntl(pfd[0], F_SETFD, FD_CLOEXEC);
	(void)fcntl(pfd[1], F_SETFD, FD_CLOEXEC);
	fflush(stdout);
	fflush(stderr);
	pid = fork();
	if (pid == 0) {
		if (out >= 0) {
			(void)setpgid(0, 0);
			none = open("/dev/null", O_RDONLY);
			if (none >= 0)
				(void)dup2(none, 0);
			(void)dup2(out, 1);
			(void)dup2(out, 2);
		}
		execv(args[0], args);
		errb = 1;
		(void)!write(pfd[1], &errb, 1);
		_exit(127);
	}
	close(pfd[1]);
	/* the pipe ends when the program has started, and has a byte when it did not */
	do {
		nr = pid < 0 ? 1 : read(pfd[0], &errb, 1);
	} while (nr < 0 && errno == EINTR);
	close(pfd[0]);
	if (nr > 0 && pid > 0)
		while (waitpid(pid, NULL, 0) < 0 && errno == EINTR)
			;
	return nr > 0 ? -1 : pid;
}

/* the end of the child PID -> its exit status, 128 + the signal that ended it, or -1 */
static int32_t exec_end(pid_t pid)
{
	int st = 0;
	while (waitpid(pid, &st, 0) < 0)
		if (errno != EINTR)
			return -1;
	return WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
}

/* run a child program whose NUL-terminated argv strings are packed consecutively in the LEN bytes at EA ->
 * exit status (>= 0, or 128 + signal), or -1 when starting or waiting fails (src/lib/hosts.lisp) */
int32_t CTIL_N(host_exec_run)(uint32_t ea, uint32_t len)
{
	char buf[EXEC_BYTES], *args[EXEC_ARGS];
	pid_t pid = exec_args(ea, len, buf, args) ? exec_start(args, -1) : -1;
	return pid < 0 ? -1 : exec_end(pid);
}

/* children beside this program (src/lib/hosts.lisp): a slot's pid, 0 for none, and the end of its pipe */
enum { CHILD_SLOTS = 4 }; /* hosts.lisp's child-slots */
static struct {
	pid_t pid;
	int fd;
} children[CHILD_SLOTS];

int32_t CTIL_N(host_child_start)(uint32_t slot, uint32_t ea, uint32_t len)
{
	char buf[EXEC_BYTES], *args[EXEC_ARGS];
	int pfd[2];
	pid_t pid;
	if (slot >= CHILD_SLOTS || !exec_args(ea, len, buf, args))
		return -1;
	if (children[slot].pid)
		return -2;
	if (pipe(pfd) != 0)
		return -1;
	/* no other child holds this pipe open */
	(void)fcntl(pfd[0], F_SETFD, FD_CLOEXEC);
	(void)fcntl(pfd[1], F_SETFD, FD_CLOEXEC);
	(void)fcntl(pfd[0], F_SETFL, O_NONBLOCK);
	pid = exec_start(args, pfd[1]);
	close(pfd[1]);
	if (pid < 0) {
		close(pfd[0]);
		return -1;
	}
	children[slot].pid = pid;
	children[slot].fd = pfd[0];
	return 0;
}

int32_t CTIL_N(host_child_read)(uint32_t slot, uint32_t ea, uint32_t max)
{
	uint8_t buf[4096];
	ssize_t n;
	if (slot >= CHILD_SLOTS || !children[slot].pid || max == 0 || max > CTIL_N(mem_room)(ea))
		return -1;
	do {
		n = read(children[slot].fd, buf, max < sizeof buf ? max : sizeof buf);
	} while (n < 0 && errno == EINTR);
	if (n < 0)
		return errno == EAGAIN || errno == EWOULDBLOCK ? 0 : -1;
	if (n == 0)
		return -1;
	CTIL_N(mem_copy_to)(ea, buf, (uint32_t)n);
	return (int32_t)n;
}

int32_t CTIL_N(host_child_end)(uint32_t slot)
{
	int32_t st;
	if (slot >= CHILD_SLOTS || !children[slot].pid)
		return -1;
	close(children[slot].fd);
	st = exec_end(children[slot].pid);
	children[slot].pid = 0;
	return st;
}

void CTIL_N(host_child_stop)(uint32_t slot)
{
	if (slot < CHILD_SLOTS && children[slot].pid)
		(void)kill(-children[slot].pid, SIGTERM);
}

/* make the host file of LEN bytes at PATH executable (0777 & ~umask) -> 0, or -1 (src/lib/hosts.lisp) */
int32_t CTIL_N(host_file_chmod_exec)(uint32_t path, uint32_t len)
{
	char name[4096];
	mode_t m;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	m = umask(0);
	umask(m);
	return chmod(name, 0777 & ~m) == 0 ? 0 : -1;
}

/* where ScarletNX reads the 3DS keys ([SCARLETNX] setup.c, snx_ctr_keys_path): ~/.3ds/aes_keys.txt (%USERPROFILE%
 * where there is no HOME, as on Windows), as the Switch's are in ~/.switch -> the length of the path written at EA (at most MAX bytes) when it is a file, or -1
 * (src/sys/ctr/loader/crypt.lisp) */
int32_t CTIL_N(host_ctr_keys_path)(uint32_t ea, uint32_t max)
{
	const char *home = getenv("HOME");
	char path[4096];
	struct stat st;
	int n;
	if (!home || !*home)
		home = getenv("USERPROFILE");
	if (!home || !*home)
		return -1;
	n = snprintf(path, sizeof path, "%s/.3ds/aes_keys.txt", home);
	/* a path cut short would name another file */
	if (n < 0 || (size_t)n >= sizeof path || (uint32_t)n > max || stat(path, &st) != 0 || !S_ISREG(st.st_mode))
		return -1;
	guest_put_host_bytes(ea, path, (uint32_t)n);
	return n;
}

/* the text a console's on-screen keyboard answers in the player's place, --swkbd-text: its bytes
 * (UTF-8, as given) at EA, MAX at most -> how many it has, more than MAX when it is longer, or -1 when it is not set
 * (src/lib/swkbd.lisp) */
int32_t CTIL_N(host_swkbd_text)(uint32_t ea, uint32_t max)
{
	const char *t = CTIL_N(setting)("SWKBD_TEXT");
	size_t n;
	if (!t)
		return -1;
	n = strlen(t);
	if (n > 0x7FFFFFFF)
		n = 0x7FFFFFFF;
	guest_put_host_bytes(ea, t, (uint32_t)(n < max ? n : max));
	return (int32_t)n;
}

/* ---- the host interfaces of src/sys/ps3/lv2 (hosts.lisp, fsdir.lisp, audio.lisp) ---- */

void CTIL_N(host_hle_log)(uint32_t what, const char *module, const char *name, uint32_t id)
{
	char mbuf[128], nbuf[128];
	const char *m = ctil_kit_str(module, mbuf, sizeof mbuf);
	const char *nm = ctil_kit_str(name, nbuf, sizeof nbuf);
	switch (what) {
	case 0: printf("hle: unknown NID %s 0x%08" PRIX32 "\n", m, id); break;
	case 1: printf("hle: TODO %s::%s (0x%08" PRIX32 ")\n", m, nm, id); break;
	case 2: printf("lv2: unknown syscall %" PRIu32 "\n", id); break;
	default: printf("lv2: TODO syscall %" PRIu32 " %s\n", id, nm); break;
	}
}

/* the TTY on stdout, or appended to the file --tty when it is set */
uint32_t CTIL_N(host_tty_write)(uint32_t ch, uint32_t ea, uint32_t len)
{
	static FILE *tty;
	static int opened;
	uint32_t i;
	(void)ch;
	if (!opened) {
		const char *path = CTIL_N(setting)("TTY_OUT");
		opened = 1;
		tty = path && *path ? setting_file("TTY_OUT", path, "ab", "the guest's TTY goes to stdout") : NULL;
	}
	for (i = 0; i < len; i++) {
		uint8_t b = *CTIL_N(mem_at)((uint32_t)(ea + i));
		putc(tty ? (int)b : (int)ctil_guest_to_host_byte(b), tty ? tty : stdout);
	}
	if (tty)
		fflush(tty);
	return len;
}

/* clock 0: monotonic microseconds since the first query; 1: since the epoch */
uint64_t CTIL_N(host_time_usec)(uint32_t clock)
{
	static uint64_t start;
	static int started;
	struct timespec ts;
	uint64_t us;
	if (clock != 0) {
		clock_gettime(CLOCK_REALTIME, &ts);
		return (ts.tv_sec > 0 ? (uint64_t)ts.tv_sec : UINT64_C(0)) * 1000000u + (uint64_t)ts.tv_nsec / 1000u;
	}
	clock_gettime(CLOCK_MONOTONIC, &ts);
	us = (uint64_t)ts.tv_sec * 1000000u + (uint64_t)ts.tv_nsec / 1000u;
	if (!started) {
		start = us;
		started = 1;
	}
	return us - start;
}

uint64_t CTIL_N(host_universal_time)(void)
{
	return (CTIL_N(host_time_usec)(1) / UINT64_C(1000000)) + UINT64_C(2208988800);
}

#ifndef CTIL_HOST_BODY_HOST_LOCAL_OFFSET
int64_t CTIL_N(host_local_offset)(int64_t utc_sec)
{
	(void)utc_sec;
	return 0;
}
#endif

const char *CTIL_N(host_homedir)(void)
{
	const char *h = getenv("HOME");
	return (h && h[0]) ? h : "/";
}

/* the run loop stops on *hle-stop*; the line matches the reference */
void CTIL_N(host_process_exit)(int32_t status)
{
	printf("process exit %" PRId32 "\n", status);
	fflush(stdout);
}

/* -- the abstract HID state, its back end, a pad script and the live input over it (tools/ctil/resolute/hid) -- */

/* the platform's monotonic clock for the abstract HID state (hid.h) */
uint64_t CTIL_N(hid_clock_ns)(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}

#define CTIL_HID_SCRIPT
#include "../hid/hid.c"

/* the control mode's next command from stdin. Pad commands are applied here
   and logged with FRAME (the log, --control-log's, is a pad script).
   -> 0 quit (or the end of input), 1 run ARG frames, 2 a pad command done,
   3 shot, 4 status, 5 not a command, 6 save, 7 load (a state: the file in
   control_path), 8 trace ARG frames' draws */
#ifdef CTIL_HAVE_HOST_VAR_CONTROL_ARG
#define control_arg CTIL_N(control_arg)
#else
static uint64_t control_arg;
#endif
static char control_path[4096]; /* the last save or load command's file */

/* 1 once the next command can be read without waiting (a line, or the input's end or an error, which the read
   says), 0 after USEC microseconds with none or on a signal (the caller looks at the stop). stdin is read
   unbuffered from here on, so what poll says of its descriptor is all there is to read. The hand's lines due by
   FRAME apply meanwhile, its close among them. */
uint32_t CTIL_N(host_control_wait)(uint64_t frame, uint32_t usec)
{
	static int unbuffered;
	struct pollfd in;
	if (!unbuffered) {
		setvbuf(stdin, NULL, _IONBF, 0);
		unbuffered = 1;
	}
	pad_scripted = pad_scripted ? pad_scripted : 1;
	live_script_apply(frame);
	fflush(stdout);
	in.fd = 0;
	in.events = POLLIN;
	in.revents = 0;
	return poll(&in, 1, (int)(usec / 1000u)) > 0 ? 1u : 0u;
}

/* 1 once the tests' hand closed the window (--pad-live's "close") */
uint8_t CTIL_N(host_hand_close)(void)
{
	return (uint8_t)hand_closed;
}

uint32_t CTIL_N(host_control_read)(uint64_t frame)
{
	char line[512];
	pad_scripted = pad_scripted ? pad_scripted : 1;
	if (!fgets(line, sizeof line, stdin))
		return 0;
	line[strcspn(line, "\r\n")] = 0;
	if (!strncmp(line, "run", 3)) {
		control_arg = strtoull(line + 3, NULL, 10);
		if (control_arg == 0)
			control_arg = 1;
		return 1;
	}
	if (!strncmp(line, "trace", 5)) {
		control_arg = strtoull(line + 5, NULL, 10);
		return 8;
	}
	if (!strcmp(line, "quit"))
		return 0;
	if (!strcmp(line, "shot"))
		return 3;
	if (!strcmp(line, "status"))
		return 4;
	if ((!strncmp(line, "save ", 5) || !strncmp(line, "load ", 5)) && line[5]) {
		snprintf(control_path, sizeof control_path, "%s", line + 5);
		return line[0] == 's' ? 6 : 7;
	}
	if (pad_command(line) == 0) {
		pad_logged(frame, line);
		return 2;
	}
	return 5;
}

#ifndef CTIL_HOST_BODY_HOST_CONTROL_ARG
uint64_t CTIL_N(host_control_arg)(void)
{
	return control_arg;
}
#endif

/* -- the guest file system -- */

enum { FS_ENOENT = -1, FS_EEXIST = -2, FS_EISDIR = -3, FS_EBADF = -4, FS_EIO = -5, FS_EMFILE = -6,
       FS_EINVAL = -7, FS_ENOTDIR = -8, FS_ENOTEMPTY = -9 };

static int fs_error(int e)
{
	switch (e) {
	case ENOENT: return FS_ENOENT;
	case EEXIST: return FS_EEXIST;
	case EISDIR: return FS_EISDIR;
	case EBADF: return FS_EBADF;
	case EMFILE: case ENFILE: return FS_EMFILE;
	case EINVAL: return FS_EINVAL;
	case ENOTDIR: return FS_ENOTDIR;
	case ENOTEMPTY: return FS_ENOTEMPTY;
	default:
		/* the guests' codes have no room for it: said once for each errno, so the cause is not lost */
		if (e > 0 && e < 128) {
			static uint8_t said[16];
			if (!(said[e >> 3] & (1u << (e & 7)))) {
				said[e >> 3] |= (uint8_t)(1u << (e & 7));
				/* the host's text, not its number: errno numbers differ between hosts (ENAMETOOLONG is 36
				   on Linux, 63 on the BSDs), and a test's output must not */
				fprintf(stderr, CTIL_NAME ": fs: the host's %s is given to the guest as EIO\n", strerror(e));
			}
		}
		return FS_EIO;
	}
}

static const char *fs_root(void)
{
	static int made;
	const char *root = CTIL_N(setting)("FS_ROOT");
	char p[4096];
	if (!root || !*root)
		root = CTIL_NAME "-fs";
	if (!made) {
		static const char *mounts[] = {"/dev_hdd0", "/dev_hdd1", "/dev_usb000", "/dev_bdvd", "/app_home"};
		unsigned i;
		made = 1;
		if (mkdir(root, 0777) != 0 && errno != EEXIST)
			fprintf(stderr, CTIL_NAME ": fs: the root %s cannot be made: %s\n", root, strerror(errno));
		for (i = 0; i < sizeof mounts / sizeof *mounts; i++) {
			snprintf(p, sizeof p, "%s%s", root, mounts[i]);
			if (mkdir(p, 0777) != 0 && errno != EEXIST)
				fprintf(stderr, CTIL_NAME ": fs: %s (%s) cannot be made: %s\n", p, mounts[i], strerror(errno));
		}
	}
	return root;
}

/* the root's directory locked until the process ends (flock: the kernel lets it go however the run ends), ALONE or
   beside others -> 0, or -1 when another run's lock excludes it. The root the run was given is made here, to be held;
   the default one is not (fs_root makes it once the guest asks for a file) */
#ifdef __xspe_cc__
int32_t CTIL_N(host_fs_root_hold)(uint32_t alone)	/* its C library has no O_DIRECTORY */
{
	if (alone)
		fprintf(stderr, CTIL_NAME ": fs: this build (xcc's) holds no root: another run on it is not noticed\n");
	return 0;
}
#else
int32_t CTIL_N(host_fs_root_hold)(uint32_t alone)
{
	const char *root = CTIL_N(setting)("FS_ROOT");
	int fd;
	if (root && *root)
		mkdir(root, 0777);
	else
		root = CTIL_NAME "-fs";
	fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (fd < 0)
		return 0;	/* fs_root says why, when the guest asks for it */
	if (flock(fd, (alone ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0)
		return 0;
	if (errno == EWOULDBLOCK) {
		close(fd);
		return -1;
	}
	fprintf(stderr, CTIL_NAME ": fs: the root %s cannot be locked (%s): another run on it is not noticed\n", root,
		strerror(errno));
	close(fd);
	return 0;
}
#endif

/* /dev_flash's host directory DIR, from --flash or by default FS-ROOT/dev_flash: said
 * once, the first time the guest looks at the flash, with the setting in effect and whether DIR is a
 * firmware dump (a directory) */
static void fs_flash_said(const char *flash, const char *dir)
{
	static int said;
	struct stat st;
	int dump;
	if (said)
		return;
	said = 1;
	dump = !stat(dir, &st) && S_ISDIR(st.st_mode);
	if (flash && *flash)
		fprintf(stderr, CTIL_NAME ": --flash %s: %s\n", flash,
			dump ? "/dev_flash is this firmware dump, read-only"
			     : "not a directory, so /dev_flash has no firmware dump: only the HLE's own files of it open");
	else
		fprintf(stderr, CTIL_NAME ": /dev_flash: --flash is not given, so its default "
			"FS-ROOT/dev_flash, %s, is in effect: %s\n", dir,
			dump ? "a firmware dump, read-only"
			     : "not a directory, so no firmware dump: only the HLE's own files of it open");
}

/* the host path of guest path G in BUF: under the disc's, app_home's, the
 * flash's or the fs root, as they are now; NULL when it does not fit */
static char *fs_host_path(const char *g, char *buf, size_t size)
{
	const char *bdvd = CTIL_N(setting)("BDVD"), *home = CTIL_N(setting)("APP_HOME"),
	           *save = CTIL_N(setting)("SAVE");
	int n;
	if (bdvd && *bdvd && !strncmp(g, "/dev_bdvd", 9) && (g[9] == 0 || g[9] == '/'))
		n = snprintf(buf, size, "%s%s", bdvd, g + 9);
	else if (home && *home && !strncmp(g, "/app_home", 9) && (g[9] == 0 || g[9] == '/'))
		n = snprintf(buf, size, "%s%s", home, g + 9);
	else if (save && *save && !strncmp(g, "/nx/save", 8) && (g[8] == 0 || g[8] == '/'))
		n = snprintf(buf, size, "%s%s", save, g + 8);
	else if (!strncmp(g, "/dev_flash", 10) && (g[10] == 0 || g[10] == '/')) {
		const char *flash = CTIL_N(setting)("FLASH");
		char dir[4096];
		int d = flash && *flash ? snprintf(dir, sizeof dir, "%s", flash)
		                        : snprintf(dir, sizeof dir, "%s/dev_flash", fs_root());
		if (d < 0 || (size_t)d >= sizeof dir)
			return NULL;
		fs_flash_said(flash, dir);
		n = snprintf(buf, size, "%s%s", dir, g + 10);
	} else
		n = snprintf(buf, size, "%s%s", fs_root(), g);
	return n < 0 || (size_t)n >= size ? NULL : buf;
}

/* the host path of the LEN-byte guest path at EA (checked by fs.lisp) in
 * BUF; NULL when it does not fit */
static char *fs_path(uint32_t ea, uint32_t len, char *buf, size_t size)
{
	char g[1024];
	return guest_string(ea, len, g, sizeof g) ? fs_host_path(g, buf, size) : NULL;
}

#define FS_MAX 64
static int fs_fd[FS_MAX];
static int fs_fd_used[FS_MAX];
static uint32_t fs_fd_flags[FS_MAX];
static char *fs_fd_path[FS_MAX];  /* the host path */
static char *fs_fd_guest[FS_MAX]; /* the guest path it was opened by: a save state names the file by it */

static int fs_handle(uint32_t h) { return h < FS_MAX && fs_fd_used[h] ? fs_fd[h] : -1; }

/* The time of the files and directories the guest changes. A system whose clock is virtual (LV2 on the
 * deterministic scheduler) defines the entry fs_clock, which gives the guest's date through
 * host_fs_guest_time, so that a file's time reads the same in every run; with no entry, or a date below 0
 * (host threads), the host's own times stand. */
#if defined(__APPLE__)
__attribute__((weak)) void CTIL_N(fs_clock)(void) {}
#elif defined(__GNUC__) || defined(__xspe_cc__)
__attribute__((weak))
void CTIL_N(fs_clock)(void);
#else
void CTIL_N(fs_clock)(void);
#endif
static int64_t fs_guest_seconds = -1;

void CTIL_N(host_fs_guest_time)(int64_t seconds) { fs_guest_seconds = seconds; }

static int fs_guest_now(struct timespec ts[2])
{
	if (!CTIL_N(fs_clock))
		return 0;
	fs_guest_seconds = -1;
	CTIL_N(fs_clock)();
	if (fs_guest_seconds < 0)
		return 0;
	ts[0].tv_sec = ts[1].tv_sec = (time_t)fs_guest_seconds;
	ts[0].tv_nsec = ts[1].tv_nsec = 0;
	return 1;
}

static void fs_stamp_fd(int fd)
{
	struct timespec ts[2];
	if (fs_guest_now(ts))
		futimens(fd, ts);
}

static void fs_stamp_path(const char *p)
{
	struct timespec ts[2];
	if (fs_guest_now(ts))
		utimensat(AT_FDCWD, p, ts, 0);
}

/* the directory that holds P, whose entries changed */
static void fs_stamp_parent(const char *p)
{
	char d[4096];
	char *slash;
	size_t n = strlen(p);
	if (n >= sizeof d)
		return;
	memcpy(d, p, n + 1);
	slash = strrchr(d, '/');
	if (!slash || slash == d)
		return;
	*slash = 0;
	fs_stamp_path(d);
}

int32_t CTIL_N(host_fs_open)(uint32_t path, uint32_t len, uint32_t flags)
{
	char g[1024], p[4096];
	struct stat st;
	int h, fd, of;
	if (!guest_string(path, len, g, sizeof g) || !fs_host_path(g, p, sizeof p))
		return FS_EINVAL;
	for (h = 0; h < FS_MAX && fs_fd_used[h]; h++)
		;
	if (h == FS_MAX)
		return FS_EMFILE;
	switch (flags & 3) {
	case 0: of = O_RDONLY; break;
	case 1: of = O_WRONLY; break;
	default: of = O_RDWR; break;
	}
	if (flags & 0100) of |= O_CREAT;
	if (flags & 0200) of |= O_EXCL;
	if (flags & 01000) of |= O_TRUNC;
	if (flags & 02000) of |= O_APPEND;
	{
		int existed = stat(p, &st) == 0;
		if (existed && S_ISDIR(st.st_mode))
			return FS_EISDIR;
		fd = open(p, of, 0666);
		if (fd < 0)
			return fs_error(errno);
		if (!existed)
			fs_stamp_parent(p);
		if (of & (O_CREAT | O_TRUNC))
			dir_cache_bump();
		if (!existed || (of & O_TRUNC))
			fs_stamp_fd(fd);
	}
	fs_fd[h] = fd;
	fs_fd_used[h] = 1;
	fs_fd_flags[h] = flags;
	free(fs_fd_path[h]);
	fs_fd_path[h] = strdup(p);
	free(fs_fd_guest[h]);
	fs_fd_guest[h] = strdup(g);
	return h;
}

int32_t CTIL_N(host_fs_close)(uint32_t h)
{
	int fd = fs_handle(h);
	if (fd < 0)
		return FS_EBADF;
	fs_fd_used[h] = 0;
	/* (a network folder or a quota may say only here that the bytes had no room) */
	return close(fd) == 0 || errno == EINTR ? 0 : fs_error(errno);
}

int64_t CTIL_N(host_fs_read)(uint32_t h, uint32_t ea, uint64_t n)
{
	int fd = fs_handle(h);
	uint64_t done = 0, room = CTIL_N(mem_room)(ea);
	if (fd < 0)
		return FS_EBADF;
	if (n > room)
		n = room;
	while (done < n) {
		uint32_t at = (uint32_t)(ea + done);
		size_t step = (size_t)(n - done);
		uint8_t *dst;
		ssize_t k;
#if CTIL_SOFT_ALIAS
		if (__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE) != NULL) {
			size_t page_rem = 4096u - (at & 4095u);
			if (step > page_rem)
				step = page_rem;
			dst = CTIL_N(mem_at)(at);
		} else
#endif
			dst = CTIL_MEM_PTR(at);
		k = filerd_read(fd, dst, step, FILERD_HERE);
		if (k < 0)
			return FS_EIO;
		if (k == 0)
			break;
		done += (uint64_t)k;
	}
	return (int64_t)done;
}

int64_t CTIL_N(host_fs_write)(uint32_t h, uint32_t ea, uint64_t n)
{
	int fd = fs_handle(h);
	uint64_t done = 0, room = CTIL_N(mem_room)(ea);
	if (fd < 0)
		return FS_EBADF;
	if (n > room)
		n = room;
	while (done < n) {
		uint32_t at = (uint32_t)(ea + done);
		size_t step = (size_t)(n - done);
		const uint8_t *src;
		ssize_t k;
#if CTIL_SOFT_ALIAS
		if (__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE) != NULL) {
			size_t page_rem = 4096u - (at & 4095u);
			if (step > page_rem)
				step = page_rem;
			src = CTIL_N(mem_at)(at);
		} else
#endif
			src = CTIL_MEM_PTR(at);
		k = write(fd, src, step);
		if (k <= 0)
			return FS_EIO;
		done += (uint64_t)k;
	}
	fs_stamp_fd(fd);
	if (done > 0)
		dir_cache_bump();
	return (int64_t)done;
}

int64_t CTIL_N(host_fs_seek)(uint32_t h, int64_t off, uint32_t whence)
{
	int fd = fs_handle(h);
	off_t r;
	if (fd < 0)
		return FS_EBADF;
	r = lseek(fd, (off_t)off, whence == 0 ? SEEK_SET : whence == 1 ? SEEK_CUR : SEEK_END);
	return r < 0 ? FS_EINVAL : (int64_t)r;
}

int64_t CTIL_N(host_fs_size)(uint32_t h)
{
	int fd = fs_handle(h);
	struct stat st;
	if (fd < 0)
		return FS_EBADF;
	return fstat(fd, &st) == 0 ? (int64_t)st.st_size : FS_EIO;
}

int64_t CTIL_N(host_fs_stat)(uint32_t path, uint32_t len)
{
	char p[4096];
	struct stat st;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	if (stat(p, &st) != 0)
		return fs_error(errno);
	return S_ISDIR(st.st_mode) ? FS_EISDIR : (int64_t)st.st_size;
}

int32_t CTIL_N(host_fs_mkdir)(uint32_t path, uint32_t len)
{
	char p[4096];
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	if (mkdir(p, 0777) != 0)
		return fs_error(errno);
	fs_stamp_path(p);
	fs_stamp_parent(p);
	dir_cache_bump();
	return 0;
}

int32_t CTIL_N(host_fs_unlink)(uint32_t path, uint32_t len)
{
	char p[4096];
	struct stat st;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	if (stat(p, &st) != 0)
		return fs_error(errno);
	if (S_ISDIR(st.st_mode))
		return FS_EISDIR;
	if (unlink(p) != 0)
		return fs_error(errno);
	fs_stamp_parent(p);
	dir_cache_bump();
	return 0;
}

int32_t CTIL_N(host_fs_rmdir)(uint32_t path, uint32_t len)
{
	char p[4096];
	struct stat st;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	if (stat(p, &st) != 0)
		return fs_error(errno);
	if (!S_ISDIR(st.st_mode))
		return FS_ENOTDIR;
	if (rmdir(p) == 0) {
		fs_stamp_parent(p);
		dir_cache_bump();
		return 0;
	}
	return errno == EEXIST ? FS_ENOTEMPTY : fs_error(errno);   /* POSIX allows either */
}

/* the bytes of the file F as the file T, made anew -> 0, or -1 with errno */
static int fs_copy_file(const char *f, const char *t)
{
	char b[65536];
	ssize_t n = 0, k, w;
	int e, in = open(f, O_RDONLY), out = in < 0 ? -1 : open(t, O_WRONLY | O_CREAT | O_TRUNC, 0666);
	while (out >= 0 && (n = read(in, b, sizeof b)) > 0)
		for (k = 0; k < n; k += w)
			if ((w = write(out, b + k, (size_t)(n - k))) <= 0) {
				if (!w)
					errno = ENOSPC;
				n = -1;
				goto end;
			}
end:
	e = errno;
	if (in >= 0)
		close(in);
	if (out >= 0 && close(out) != 0 && n == 0) {
		e = errno;
		n = -1;
	}
	errno = e;
	return out < 0 || n < 0 ? -1 : 0;
}

/* the file F takes the name T. Where T is the user's symbolic link, the link stays and the file it names is the one
 * replaced: from beside it, when it lies on another file system than F. A link to a file that is not there makes it
 * there, or fails: its folder may be on a drive that is away */
static int fs_rename_onto(const char *f, const char *t)
{
	struct stat a, b;
	char real[PATH_MAX], part[PATH_MAX + 8];
	int e, made = 0;
	if (stat(t, &b) == 0) {
		/* a save that may not be written stays: a rename asks for the right on its folder alone */
		if (access(t, W_OK) != 0)
			return -1;
		/* who may read the old save may read the new one, no one else */
		if (S_ISREG(b.st_mode))
			(void)!chmod(f, b.st_mode & 0777);
	}
	if (lstat(f, &a) != 0 || !S_ISREG(a.st_mode) || lstat(t, &b) != 0 || !S_ISLNK(b.st_mode))
		return rename(f, t);
	if (stat(t, &b) != 0) {
		int fd = open(t, O_WRONLY | O_CREAT, 0666);
		if (fd < 0)
			return -1;
		close(fd);
		made = 1;
	}
	if (!realpath(t, real) || stat(real, &b) != 0)
		return -1;
	if (!S_ISREG(b.st_mode)) {
		if (fs_copy_file(f, real) != 0)
			return -1;
		unlink(f);
		return 0;
	}
	if (rename(f, real) == 0)
		return 0;
	e = errno;
	if (e == EXDEV) {
		snprintf(part, sizeof part, "%s.new", real);
		if (fs_copy_file(f, part) == 0 && chmod(part, b.st_mode & 0777) == 0 && rename(part, real) == 0) {
			unlink(f);
			return 0;
		}
		e = errno;
		unlink(part);
	}
	if (made)
		unlink(real);
	errno = e;
	return -1;
}

int32_t CTIL_N(host_fs_rename)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	char f[4096], t[4096];
	if (!fs_path(from, flen, f, sizeof f) || !fs_path(to, tlen, t, sizeof t))
		return FS_EINVAL;
	if (rename(f, t) == 0) {
		fs_stamp_parent(f);
		fs_stamp_parent(t);
		dir_cache_bump();
		return 0;
	}
	return errno == EEXIST ? FS_ENOTEMPTY : fs_error(errno);
}

/* a save's new file FROM over the save TO (src/lib/savefile.lisp): host_fs_rename, but a link the user made stays */
int32_t CTIL_N(host_fs_replace)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	char f[4096], t[4096];
	if (!fs_path(from, flen, f, sizeof f) || !fs_path(to, tlen, t, sizeof t))
		return FS_EINVAL;
	if (fs_rename_onto(f, t) != 0)
		return fs_error(errno);
	fs_stamp_parent(f);
	dir_cache_bump();
	return 0;
}

static uint64_t dir_unix_nsec(const struct stat *st)
{
#if defined(__APPLE__)
	return (uint64_t)st->st_mtimespec.tv_nsec;
#elif defined(__linux__) || defined(__FreeBSD__)
	return (uint64_t)st->st_mtim.tv_nsec;
#else
	(void)st;
	return 0u;
#endif
}

/* entry INDEX of the directory, sorted by name, without . and .. */
/* entry INDEX of the host directory P, by name in byte order: its name (at
   most MAX bytes) at guest NAME -> its length, | 0x10000 for a directory */
static int dir_scan(const char *p, size_t plen, struct dir_cache_build *b)
{
	char q[4096];
	const char *sep;
	struct dirent *e;
	DIR *d;
	d = opendir(p);
	if (!d)
		return fs_error(errno);
	sep = (plen > 0u && p[plen - 1u] == '/') ? "" : "/";
	while ((e = readdir(d)) != NULL) {
		int is_dir = 0, has_size = 0;
		uint64_t fsize = 0u;
		size_t flen;
		if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, ".."))
			continue;
#ifdef DT_DIR
		if (e->d_type != DT_UNKNOWN && e->d_type != DT_LNK) {
			is_dir = (e->d_type == DT_DIR);
		} else
#endif
		{
			/* a path cut short would name another entry: not asked about */
			struct stat est;
			int stat_ok = 0;
#if !defined(__xspe_cc__) && (!defined(__ANDROID__) || __ANDROID_API__ >= 8) && \
	(defined(_ATFILE_SOURCE) || (defined(_POSIX_C_SOURCE) && _POSIX_C_SOURCE >= 200809L) || defined(__APPLE__) || \
	 defined(__FreeBSD__))
			int dfd = dirfd(d);
			if (dfd >= 0) {
				stat_ok = (fstatat(dfd, e->d_name, &est, 0) == 0);
			} else
#endif
			{
				int m = snprintf(q, sizeof q, "%s%s%s", p, sep, e->d_name);
				if (m >= 0 && (size_t)m < sizeof q)
					stat_ok = (stat(q, &est) == 0);
			}
			if (stat_ok) {
				is_dir = S_ISDIR(est.st_mode);
				if (!is_dir && est.st_size >= 0) {
					has_size = 1;
					fsize = (uint64_t)est.st_size;
				}
			}
		}
		flen = strlen(e->d_name);
		if (!dir_cache_push(b, e->d_name, flen, is_dir, has_size, fsize)) {
			closedir(d);
			dir_cache_build_free(b);
			return FS_EIO;
		}
	}
	closedir(d);
	dir_cache_sort(b->entries, b->count, b->arena);
	return 0;
}

static int32_t dir_entry(const char *p, uint32_t index, uint32_t name, uint32_t max)
{
	char sbuf[4096];
	char *hbuf = NULL;
	size_t plen = strlen(p), out_k = 0u;
	uint64_t stamp_sec = 0u, stamp_nsec = 0u, gen_snap = 0u;
	struct stat st;
	int32_t r = FS_ENOENT;
	int rc;
	struct dir_cache_build b = {0};
	if (index > 0u &&
	    dir_cache_lookup_fast(p, plen, index, max, sbuf, sizeof sbuf, &hbuf, &out_k, &r, &gen_snap)) {
		if (out_k > 0u)
			guest_put_host_bytes(name, hbuf ? hbuf : sbuf, (uint32_t)out_k);
		free(hbuf);
		return r;
	}
	if (stat(p, &st) != 0)
		return fs_error(errno);
	if (!S_ISDIR(st.st_mode))
		return FS_ENOTDIR;
	stamp_sec = (uint64_t)st.st_mtime;
	stamp_nsec = dir_unix_nsec(&st);
	if (dir_cache_lookup(p, plen, stamp_sec, stamp_nsec, index, max, sbuf, sizeof sbuf, &hbuf, &out_k, &r,
			     &gen_snap)) {
		if (out_k > 0u)
			guest_put_host_bytes(name, hbuf ? hbuf : sbuf, (uint32_t)out_k);
		free(hbuf);
		return r;
	}
	rc = dir_scan(p, plen, &b);
	if (rc != 0)
		return rc;
	r = dir_cache_store(p, plen, gen_snap, stamp_sec, stamp_nsec, &b, index, max, sbuf, sizeof sbuf, &hbuf,
			    &out_k);
	if (out_k > 0u)
		guest_put_host_bytes(name, hbuf ? hbuf : sbuf, (uint32_t)out_k);
	free(hbuf);
	return r;
}

static int64_t dir_entry_size(const char *p, uint32_t index)
{
	char q[4096], sbuf[4096];
	char *hbuf = NULL;
	const char *sep, *nm;
	size_t plen = strlen(p), out_k = 0u;
	uint64_t stamp_sec = 0u, stamp_nsec = 0u, gen_snap = 0u, fsize = 0u;
	struct stat st;
	int32_t r = DIR_CACHE_ENOENT;
	int rc, is_dir = 0, has_size = 0;
	struct dir_cache_build b = {0};
	if (index == 0u ||
	    !dir_cache_lookup_size_fast(p, plen, index, &is_dir, &has_size, &fsize, sbuf, sizeof sbuf, &hbuf, &out_k,
					&r, &gen_snap, &stamp_sec, &stamp_nsec)) {
		if (stat(p, &st) != 0)
			return fs_error(errno);
		if (!S_ISDIR(st.st_mode))
			return FS_ENOTDIR;
		stamp_sec = (uint64_t)st.st_mtime;
		stamp_nsec = dir_unix_nsec(&st);
		if (!dir_cache_lookup_size(p, plen, stamp_sec, stamp_nsec, index, &is_dir, &has_size, &fsize, sbuf,
					   sizeof sbuf, &hbuf, &out_k, &r, &gen_snap)) {
			rc = dir_scan(p, plen, &b);
			if (rc != 0)
				return rc;
			r = dir_cache_store_size(p, plen, gen_snap, stamp_sec, stamp_nsec, &b, index, &is_dir,
						 &has_size, &fsize, sbuf, sizeof sbuf, &hbuf, &out_k);
		}
	}
	if (r < 0) {
		free(hbuf);
		return FS_ENOENT;
	}
	if (is_dir) {
		free(hbuf);
		return FS_EISDIR;
	}
	if (has_size) {
		free(hbuf);
		return fsize <= (uint64_t)INT64_MAX ? (int64_t)fsize : FS_EIO;
	}
	sep = (plen > 0u && p[plen - 1u] == '/') ? "" : "/";
	nm = hbuf ? hbuf : sbuf;
	if (out_k >= sizeof q || snprintf(q, sizeof q, "%s%s%.*s", p, sep, (int)out_k, nm) >= (int)sizeof q) {
		free(hbuf);
		return FS_EINVAL;
	}
	free(hbuf);
	if (stat(q, &st) != 0)
		return fs_error(errno);
	if (S_ISDIR(st.st_mode))
		return FS_EISDIR;
	if (st.st_size < 0)
		return FS_EIO;
	dir_cache_set_size(p, plen, stamp_sec, stamp_nsec, gen_snap, index, (uint64_t)st.st_size);
	return (int64_t)st.st_size;
}

int32_t CTIL_N(host_fs_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max)
{
	char p[4096];
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	return dir_entry(p, index, name, max);
}

/* the same, of a host directory named by its own path (a game's folder) */
int32_t CTIL_N(host_file_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max)
{
	char p[4096];
	if (!guest_string(path, len, p, sizeof p))
		return FS_EINVAL;
	return dir_entry(p, index, name, max);
}

int64_t CTIL_N(host_file_dirent_size)(uint32_t path, uint32_t len, uint32_t index)
{
	char p[4096];
	if (!guest_string(path, len, p, sizeof p))
		return FS_EINVAL;
	return dir_entry_size(p, index);
}

uint32_t CTIL_N(host_file_drives)(void)
{
	return 0u;
}

int64_t CTIL_N(host_fs_mtime)(uint32_t path, uint32_t len)
{
	char p[4096];
	struct stat st;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	return stat(p, &st) == 0 ? (int64_t)st.st_mtime : fs_error(errno);
}

/* the longest name that a folder of the guest file system takes: NAME_MAX
 * of its root (255 when the host does not say) */
uint32_t CTIL_N(host_fs_name_max)(void)
{
	long n = pathconf(fs_root(), _PC_NAME_MAX);
	return n > 0 && n < 65536 ? (uint32_t)n : 255;
}

int32_t CTIL_N(host_fs_ftruncate)(uint32_t h, uint64_t size)
{
	int fd = fs_handle(h);
	if (fd < 0 || (fs_fd_flags[h] & 3) == 0)
		return FS_EBADF;
	if (ftruncate(fd, (off_t)size) != 0)
		return fs_error(errno);
	fs_stamp_fd(fd);
	dir_cache_bump();
	return 0;
}

/* -- audio: the ports' blocks are mixed to stereo 48 kHz s16le, then
 * written raw to --audio-out when it is set; otherwise played by the
 * build's audio host (XSPE_AUDIO_HOST: SDL 3, or a device host of
 * pcmhost.h), or dropped. --audio none drops it. -- */

#ifdef CTIL_AUDIO_SDL3
#define AUDIO_MAX_QUEUED_MS 200 /* the emulator may run ahead of real time */
#endif

static float audio_mix[256][2];
static FILE *audio_out;
static int audio_opened;
#ifdef CTIL_AUDIO_SDL3
static int audio_sdl;
#endif
#ifdef CTIL_AUDIO_DEVICE
static int audio_pcm;              /* the device host: 0 not opened, 2 open, -1 refused (said) */
static pcm_out audio_dev;
#endif

#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
/* --audio-stretch: auto (default: smooth WSOLA underrun stretch on live host_audio_period output, and
 * auto-engaged on first underrun for zero-copy host_audio_commit output), on (always active for live playback),
 * or off (legacy direct writes, no stretch). Never alters --audio-out file output or emulation timing. */
static int audio_stretch_mode(void)
{
	static int cached = -1;
	const char *v;
	if (cached >= 0)
		return cached;
	v = CTIL_N(setting)("AUDIO_STRETCH");
	if (!v || !*v || !strcmp(v, "auto"))
		return (cached = 1);
	if (!strcmp(v, "off") || !strcmp(v, "0"))
		return (cached = 0);
	if (!strcmp(v, "on") || !strcmp(v, "1"))
		return (cached = 2);
	fprintf(stderr, CTIL_NAME ": %s %s: auto, on or off is wanted: auto is taken\n",
		CTIL_N(setting_said)("AUDIO_STRETCH"), v);
	return (cached = 1);
}

static struct aud_stretch audio_st;
static pthread_t audio_pump_thr;
static pthread_mutex_t audio_pump_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t audio_pump_cv = PTHREAD_COND_INITIALIZER;
static int audio_pump_run;         /* atomic: 1 while pump thread is running */
static int audio_pump_stop;        /* atomic: 1 to request pump shutdown */
static int audio_pump_waiters;     /* atomic: threads waiting in host_audio_wait */
static int audio_pump_active;      /* 1 once pump owns live output */
static int audio_pump_use_dev;     /* 1 -> PCM(write)(&audio_dev), 0 -> sdl3_audio_push */
static uint32_t audio_pump_rate;
static uint32_t audio_pump_period;
static uint32_t audio_pump_fmt;
static uint32_t audio_pump_fbytes;
static int audio_pump_atexit;
static uint64_t aout_pump_base;    /* committed frame base when host_audio_commit hands off to pump */

static uint64_t audio_pump_now_ns(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static void audio_pump_sleep_ns(uint64_t ns)
{
	struct timespec ts;
	ts.tv_sec = (time_t)(ns / 1000000000ull);
	ts.tv_nsec = (long)(ns % 1000000000ull);
	nanosleep(&ts, NULL);
}

static void *audio_pump_main(void *arg)
{
	static uint8_t buf[8192 * 4];
	uint32_t period = audio_pump_period;
	uint32_t fbytes = audio_pump_fbytes;
	uint32_t bytes, prebuf, waited_ms = 0u;
	uint64_t next_ns = 0u;
	uint64_t period_ns;
	(void)arg;
	if (period > 8192u)
		period = 8192u;
	bytes = period * fbytes;
	period_ns = (uint64_t)period * 1000000000ull / (audio_pump_rate ? audio_pump_rate : 48000u);
	/* Prebuffer up to 2 periods (at most 25 ms) so 1.0x streams stay in exact bit-identical passthrough */
	prebuf = period * 2u;
	if (prebuf > audio_st.max_buf)
		prebuf = audio_st.max_buf;
	while (!__atomic_load_n(&audio_pump_stop, __ATOMIC_ACQUIRE)) {
		uint64_t av = aud_stretch_avail(&audio_st);
		if (av >= prebuf || (av >= period && waited_ms >= 15u) || waited_ms >= 25u)
			break;
		audio_pump_sleep_ns(1000000ull);
		waited_ms++;
	}
	next_ns = audio_pump_now_ns();
	while (!__atomic_load_n(&audio_pump_stop, __ATOMIC_ACQUIRE)) {
		aud_stretch_pull_fmt(&audio_st, buf, period, audio_pump_fmt);
		__atomic_thread_fence(__ATOMIC_SEQ_CST);
		if (__atomic_load_n(&audio_pump_waiters, __ATOMIC_RELAXED) > 0) {
			pthread_mutex_lock(&audio_pump_mu);
			pthread_cond_broadcast(&audio_pump_cv);
			pthread_mutex_unlock(&audio_pump_mu);
		}
#ifdef CTIL_AUDIO_DEVICE
		if (audio_pump_use_dev) {
			if (PCM(write)(&audio_dev, buf, bytes) != 0) {
				fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST ": %s: the audio is no longer played\n",
					audio_dev.why);
				audio_dev.stalled = 1;
				break;
			}
			continue;
		}
#else
		(void)audio_pump_use_dev;
#endif
#ifdef CTIL_AUDIO_SDL3
		if (audio_sdl) {
			uint64_t now;
			CTIL_N(sdl3_audio_push)(buf, bytes, AUDIO_MAX_QUEUED_MS);
			next_ns += period_ns;
			now = audio_pump_now_ns();
			if (next_ns > now)
				audio_pump_sleep_ns(next_ns - now);
			else if (now - next_ns > 50000000ull)
				next_ns = now;
			continue;
		}
#endif
		(void)next_ns;
		(void)period_ns;
		break;
	}
	__atomic_store_n(&audio_pump_run, 0, __ATOMIC_RELEASE);
	pthread_mutex_lock(&audio_pump_mu);
	pthread_cond_broadcast(&audio_pump_cv);
	pthread_mutex_unlock(&audio_pump_mu);
	return NULL;
}

static void audio_pump_shutdown(void)
{
	if (!audio_pump_active)
		return;
	__atomic_store_n(&audio_pump_stop, 1, __ATOMIC_RELEASE);
	pthread_join(audio_pump_thr, NULL);
	audio_pump_active = 0;
}

static int audio_pump_start(int use_dev, uint32_t rate, uint32_t period, uint32_t fmt, uint32_t max_buf)
{
	if (audio_pump_active)
		return 1;
	if (!rate)
		rate = 48000u;
	if (!period)
		period = 256u;
	aud_stretch_init(&audio_st, rate, period, max_buf);
	audio_pump_use_dev = use_dev;
	audio_pump_rate = rate;
	audio_pump_period = period;
	audio_pump_fmt = fmt;
	audio_pump_fbytes = fmt >= 2u ? 2u : 4u;
	__atomic_store_n(&audio_pump_stop, 0, __ATOMIC_RELAXED);
	__atomic_store_n(&audio_pump_run, 1, __ATOMIC_RELEASE);
	if (pthread_create(&audio_pump_thr, NULL, audio_pump_main, NULL) != 0) {
		__atomic_store_n(&audio_pump_run, 0, __ATOMIC_RELEASE);
		return 0;
	}
	audio_pump_active = 1;
	if (!audio_pump_atexit) {
		audio_pump_atexit = 1;
		atexit(audio_pump_shutdown);
	}
	return 1;
}
#endif

/* --audio: none (no sound), or the build's host by its name (XSPE_AUDIO_HOST: sdl, oss, alsa, pulse,
 * pipewire), which plays even with --audio-out -> 0 the default (the host, unless --audio-out writes a file
 * instead), 1 none, 2 the host asked by name. The host is the build's: another's name is said and the default
 * taken */
static int audio_host(void)
{
	static int said;
#ifdef PCM_HOST
	static const char host[] = PCM_HOST;
#elif defined(CTIL_AUDIO_SDL3)
	static const char host[] = "sdl";
#else
	static const char host[] = "none";
#endif
	const char *v = CTIL_N(setting)("AUDIO");
	if (!v || !*v)
		return 0;
	if (!strcmp(v, "none"))
		return 1;
	if (!strcmp(v, host) || (!strcmp(v, "sdl3") && !strcmp(host, "sdl")))
		return 2;
	if (!said) {
		said = 1;
		fprintf(stderr, CTIL_NAME ": %s %s: this build's audio host is %s (XSPE_AUDIO_HOST): "
			"none or %s is wanted: the default is taken\n", CTIL_N(setting_said)("AUDIO"), v, host, host);
	}
	return 0;
}

#ifdef CTIL_AUDIO_DEVICE
/* the device host plays: --audio names it, or --audio-out is not set; in a build with no wait
 * (XSPE_AUDIO_PACE=free: the tests' kits) only when --audio names it */
static int audio_dev_wanted(void)
{
	int host = audio_host();
#ifdef CTIL_AUDIO_PACE_FREE
	return host == 2;
#else
	const char *path = CTIL_N(setting)("AUDIO_OUT");
	return host == 2 || (host == 0 && !(path && *path));
#endif
}

/* the device, once: FMT (a code of AUD-FORMAT), RATE (0: the device's own), PERIOD frames x PERIODS -> 0, or -1
 * (said) */
static int audio_pcm_open(unsigned fmt, unsigned rate, unsigned period, unsigned periods)
{
	const char *dev = CTIL_N(setting)("AUDIO_DEV");
	if (audio_pcm)
		return audio_pcm == 2 ? 0 : -1;
	if (PCM(open)(&audio_dev, dev, fmt, rate, period, periods) != 0) {
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " %s: %s: the audio is not played\n",
			dev && *dev ? dev : "(the default)", audio_dev.why);
		audio_pcm = -1;
		return -1;
	}
	audio_pcm = 2;
	return 0;
}
#endif

static void audio_open_rate(uint32_t rate, uint32_t format);

static void audio_open(void)
{
	audio_open_rate(48000, 0);
}

/* the sink, once, for frames at RATE in FORMAT (a code of AUD-FORMAT; 0 s16le): the device host, else the file,
 * else SDL's device stream */
static void audio_open_rate(uint32_t rate, uint32_t format)
{
	const char *path = CTIL_N(setting)("AUDIO_OUT");
	int none = audio_host() == 1;
	audio_opened = 1;
#ifdef CTIL_AUDIO_DEVICE
	if (!none && audio_dev_wanted()) {
		/* the blocks of the machines not on the audio state: written to the device at RATE */
		if (audio_pcm_open(format, rate, 256, 8) == 0 && audio_dev.rate != rate) {
			fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " took %u Hz for %u: the audio is not played\n",
				audio_dev.rate, (unsigned)rate);
			PCM(close)(&audio_dev);
			audio_pcm = -1;
		}
		return;
	}
#endif
	if (path && *path) {
		audio_out = setting_file("AUDIO_OUT", path, "wb", "the audio is neither written nor played");
		return;
	}
#ifdef CTIL_AUDIO_SDL3
	if (!none) {
		static int said_queue;
		int adaptive = setting_word("AUDIO_QUEUE", CTIL_N(setting)("AUDIO_QUEUE"), "adaptive", &said_queue,
		                            "the queue stays as deep as it filled while the device opened");
		audio_sdl = CTIL_N(sdl3_audio_open_rate)(adaptive, rate, format) == 0;
	}
#else
	(void)none;
	(void)rate;
	(void)format;
#endif
}

/* a sink is open: the file, SDL's stream or the device */
static int audio_sink(void)
{
#ifdef CTIL_AUDIO_SDL3
	if (audio_sdl)
		return 1;
#endif
#ifdef CTIL_AUDIO_DEVICE
	if (audio_pcm == 2)
		return 1;
#endif
	return audio_out != NULL;
}

static float audio_sample(uint32_t ea)
{
	uint32_t u = CTIL_N(host_mem_read32)(ea);
	float f;
	memcpy(&f, &u, sizeof f);
	return f;
}

void CTIL_N(host_audio_block)(uint32_t port, uint32_t ea, uint32_t channels, uint32_t level)
{
	float lv;
	uint32_t i;
	(void)port;
	if (!audio_opened)
		audio_open();
	if (!audio_sink())
		return;
	memcpy(&lv, &level, sizeof lv);
	for (i = 0; i < 256; i++) {
		uint32_t s = ea + i * channels * 4;
		float l = audio_sample(s), r = channels > 1 ? audio_sample(s + 4) : l;
		if (channels >= 6) {
			/* L R C LFE Ls Rs (Lb Rb): fold the centre and surrounds in */
			float c = audio_sample(s + 8) * 0.7071f;
			l += c + audio_sample(s + 16) * 0.7071f;
			r += c + audio_sample(s + 20) * 0.7071f;
			if (channels >= 8) {
				l += audio_sample(s + 24) * 0.7071f;
				r += audio_sample(s + 28) * 0.7071f;
			}
		}
		audio_mix[i][0] += l * lv;
		audio_mix[i][1] += r * lv;
	}
}

void CTIL_N(host_audio_period)(uint64_t counter)
{
	unsigned char out[256 * 4];
#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
	int16_t pcm[256 * 2];
#endif
	int i, c;
	(void)counter;
	if (!audio_sink())
		return;
	for (i = 0; i < 256; i++)
		for (c = 0; c < 2; c++) {
			float x = audio_mix[i][c] * 32767.0f;
			long v = x > 32767.0f ? 32767 : x < -32768.0f ? -32768 : (long)x;
#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
			pcm[2 * i + c] = (int16_t)v;
#endif
			out[4 * i + 2 * c] = (unsigned char)(v & 0xFF);
			out[4 * i + 2 * c + 1] = (unsigned char)((v >> 8) & 0xFF);
			audio_mix[i][c] = 0;
		}
	if (audio_out) {
		fwrite(out, 1, sizeof out, audio_out);
		fflush(audio_out);
	}
#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
	{
		int have_dev = 0, have_sdl = 0;
#ifdef CTIL_AUDIO_DEVICE
		have_dev = audio_pcm == 2;
#endif
#ifdef CTIL_AUDIO_SDL3
		have_sdl = audio_sdl != 0;
#endif
		if ((have_dev || have_sdl) && audio_stretch_mode() != 0) {
			if (!audio_pump_active) {
				uint32_t rate = 48000u, period = 256u, fmt = 0u;
#ifdef CTIL_AUDIO_DEVICE
				if (have_dev) {
					rate = audio_dev.rate;
					period = audio_dev.bpf ? audio_dev.frag / audio_dev.bpf : 256u;
					fmt = audio_dev.fmt;
				}
#endif
				audio_pump_start(have_dev, rate, period, fmt, 0u);
			}
			if (audio_pump_active) {
				if (!__atomic_load_n(&audio_pump_run, __ATOMIC_ACQUIRE)) {
					audio_pump_shutdown();
#ifdef CTIL_AUDIO_DEVICE
					if (have_dev) {
						PCM(close)(&audio_dev);
						audio_pcm = -1;
					}
#endif
				} else {
					aud_stretch_push(&audio_st, pcm, 256u);
				}
				return;
			}
		}
	}
#endif
#ifdef CTIL_AUDIO_DEVICE
	if (audio_pcm == 2 && PCM(write)(&audio_dev, out, sizeof out) != 0) {
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST ": %s: the audio is no longer played\n", audio_dev.why);
		PCM(close)(&audio_dev);
		audio_pcm = -1;
	}
#endif
#ifdef CTIL_AUDIO_SDL3
	if (audio_sdl)
		CTIL_N(sdl3_audio_push)(out, sizeof out, AUDIO_MAX_QUEUED_MS);
#endif
}

/* -- the audio state's output (src/lib/audout.lisp, docs/audio.md): the mixer writes stereo frames in place into a
 * ring in guest memory, in the host's format, and commits it a period at a time. The file sink writes the period
 * from the ring itself (no copy of ours). The build's audio host (XSPE_AUDIO_HOST) plays it:
 *
 * - SDL 3 (CTIL_AUDIO_SDL3): SDL's queue takes each period by reference (SDL_PutAudioStreamDataNoCopy) until its
 *   callback gives it back, and SDL converts it to the device's format and rate. Behind SDL's mixer the resolute
 *   does not pace the machine (HOST-AUDIO-INFO 6 is 0): a period that finds the ring full is dropped.
 * - a device host (pcmhost.h): the ring as the device granted it. OSS's is in guest memory, the device's buffer
 *   mapped over it; ALSA's, PulseAudio's and PipeWire's is the host's own (PCM_STORE, the switch audio-store): at
 *   each period's start HOST-AUDIO-BEGIN takes the device's buffer for it (snd_pcm_mmap_begin's area,
 *   pa_stream_begin_write's memory, a dequeued pw_buffer), the mixer stores each frame there (HOST-AUDIO-STORE,
 *   inline: pcmput.h), and HOST-AUDIO-COMMIT hands it over: no copy of ours on any of them. The device paces the
 *   machine (6 is 1: the mixer waits in HOST-AUDIO-WAIT) and nothing is dropped; in a build with no wait
 *   (XSPE_AUDIO_PACE=free, CTIL_AUDIO_PACE_FREE) 6 is 0, and the device plays only when --audio names it.
 *
 * Settings: --audio-rate (the ring's rate, 8000 to 192000, default 48000; a device host's own rate when
 * unset), --audio-period (frames, 16 to 8192, default 256), --audio-periods (2 to 64, default 8: the ring, or
 * a device host's buffer), --audio-resample (the rule from the mixer's rate to the ring's: hold, nearest, linear,
 * gauss-spu, sinc; default hold), --audio-mix (ref, the default: the reference resamples; os: the ring is at the
 * mixer's own rate and the host's mixer resamples: SDL's stream, the kernel's feeder, ALSA's plug or the server;
 * with --audio-out and SDL 3 in the build, SDL's conversion to --audio-rate in the file), --audio-format
 * (the ring's samples, and so the file's: s16le, the default, s16be, s8, u8), --audio-dev (a device host's
 * device: OSS's /dev/dsp, ALSA's PCM, PulseAudio's sink, PipeWire's target). -- */

static uint32_t aout_rate = 48000, aout_period = 256, aout_periods = 8, aout_interp, aout_ring_rate;
static uint32_t aout_format, aout_fbytes = 4;   /* the ring's sample format (AUD-FORMAT), its bytes a frame */
#if defined(CTIL_AUDIO_SDL3) || defined(CTIL_AUDIO_DEVICE)
static uint32_t aout_os;        /* --audio-mix os: the host's mixer resamples */
#endif
#ifdef CTIL_HAVE_SDL3
static int aout_conv;           /* os with a file: SDL's conversion to --audio-rate */
#endif
static int aout_read;
#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
static uint64_t aout_committed; /* frames the mixer gave the live host */
#endif
#ifdef CTIL_AUDIO_DEVICE
static int aout_pcm;            /* the ring is the device host's (played where it is, or written) */
#ifndef PCM_STORE
static uint32_t aout_pcm_ea;    /* the ring's guest address */
#endif
#endif
#ifdef PCM_STORE
struct pcm_put CTIL_N(pcm_put);  /* the period begun: HOST-AUDIO-STORE's place (unix.h) */
static uint8_t *aout_own;        /* a period of the resolute's own: no device, or the device handed none */
static int aout_cur_dev;         /* the period begun is the device's buffer */
static uint64_t aout_host_dropped;  /* frames the device had no room for in a build with no wait */
#endif

/* V, the value of the setting SETTING: a number of LO to HI, else DFLT (said when it is another) */
static uint32_t aout_number(const char *setting, const char *v, uint32_t lo, uint32_t hi, uint32_t dflt)
{
	char *end;
	unsigned long n;
	if (!v || !*v)
		return dflt;
	n = strtoul(v, &end, 10);
	if (*end || n < lo || n > hi) {
		fprintf(stderr, CTIL_NAME ": %s %s: a number of %u to %u is wanted: %u is taken\n",
			CTIL_N(setting_said)(setting), v, (unsigned)lo, (unsigned)hi, (unsigned)dflt);
		return dflt;
	}
	return (uint32_t)n;
}

static void aout_settings(void)
{
	static const char *const rules[] = { "hold", "nearest", "linear", "gauss-spu", "sinc" };
	const char *v;
	unsigned i;
	if (aout_read)
		return;
	aout_read = 1;
	aout_interp = 255;      /* none asked: the machine's own default (AOUT-RULE) */
	aout_rate = aout_number("AUDIO_RATE", CTIL_N(setting)("AUDIO_RATE"), 8000, 192000, 48000);
	aout_period = aout_number("AUDIO_PERIOD", CTIL_N(setting)("AUDIO_PERIOD"), 16, 8192, 256);
	aout_periods = aout_number("AUDIO_PERIODS", CTIL_N(setting)("AUDIO_PERIODS"), 2, 64, 8);
	v = CTIL_N(setting)("AUDIO_RESAMPLE");
	if (v && *v) {
		for (i = 0; i < 5 && strcmp(v, rules[i]); i++)
			;
		if (i < 5)
			aout_interp = i;
		else
			fprintf(stderr, CTIL_NAME ": %s %s: hold, nearest, linear, gauss-spu or "
				"sinc is wanted: the machine's own is taken\n", CTIL_N(setting_said)("AUDIO_RESAMPLE"), v);
	}
	v = CTIL_N(setting)("AUDIO_FORMAT");
	if (v && *v) {
		static const char *const formats[] = { "s16le", "s16be", "s8", "u8" };
		for (i = 0; i < 4 && strcmp(v, formats[i]); i++)
			;
		if (i < 4)
			aout_format = i;
		else
			fprintf(stderr, CTIL_NAME ": %s %s: s16le, s16be, s8 or u8 is wanted: "
				"s16le is taken\n", CTIL_N(setting_said)("AUDIO_FORMAT"), v);
	}
	aout_fbytes = aout_format >= 2 ? 2 : 4;
	v = CTIL_N(setting)("AUDIO_MIX");
	if (v && *v) {
		if (!strcmp(v, "os"))
#if defined(CTIL_AUDIO_SDL3) || defined(CTIL_AUDIO_DEVICE)
			aout_os = 1;
#else
			fprintf(stderr, CTIL_NAME ": %s os: this build's audio host has no mixer: "
				"ref is taken\n", CTIL_N(setting_said)("AUDIO_MIX"));
#endif
		else if (strcmp(v, "ref"))
			fprintf(stderr, CTIL_NAME ": %s %s: ref or os is wanted: ref is taken\n",
				CTIL_N(setting_said)("AUDIO_MIX"), v);
	}
	aout_ring_rate = aout_rate;
#ifdef CTIL_AUDIO_DEVICE
	/* the device host: the ring as the device granted it. --audio-rate asks a rate; without it, the device's
	   own (FreeBSD's OSS: its vchans' rate, so the driver does not convert); a rate it does not take, it answers
	   another, and the mixer resamples to that */
	if (audio_host() != 1 && audio_dev_wanted()) {
		const char *r = CTIL_N(setting)("AUDIO_RATE");
		/* the ring's format: --audio-format asked (the AUD-FORMAT codes are the hosts'), the device's answer
		   taken */
		if (audio_pcm_open(aout_format, r && *r ? aout_rate : 0, aout_period, aout_periods) == 0) {
			aout_pcm = 1;
			aout_ring_rate = aout_rate = audio_dev.rate;
			aout_period = audio_dev.frag / audio_dev.bpf;
			aout_periods = audio_dev.frags;
		}
	}
#endif
}

#ifdef CTIL_AUDIO_DEVICE
/* at the exit: what the device did, said once */
static void aout_pcm_say(void)
{
	int d = PCM(driver_underruns)(&audio_dev);
	if (audio_dev.underruns || d > 0)
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " ran out of frames %llu times (the machine was slower "
			"than the device; the host counted %d)\n", (unsigned long long)audio_dev.underruns, d);
	if (audio_dev.stalled)
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " stopped: %s\n", audio_dev.why);
#ifdef PCM_STORE
	if (aout_host_dropped)
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " had no room for %llu frames, dropped (the build does not "
			"wait for the device: XSPE_AUDIO_PACE=free)\n", (unsigned long long)aout_host_dropped);
#endif
}

/* the ring at guest EA: played where it is, else written a period at a time */
static void aout_pcm_open(uint32_t ea, uint32_t rate)
{
	const char *path = CTIL_N(setting)("AUDIO_OUT");
	int changed = 0;
	if (aout_os && rate) {
		/* --audio-mix os: the ring at the machine's own rate, and the host's mixer converts it */
		changed = PCM(set_rate)(&audio_dev, rate);
		aout_ring_rate = audio_dev.rate;
	}
#ifdef PCM_STORE
	/* the host keeps the ring: each period begun in the device's buffer; a period of our own for one it does not
	   hand out */
	(void)ea;
	if (changed < 0) {
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " at the rate %u: %s: the audio stops\n", (unsigned)rate,
			audio_dev.why);
		audio_dev.stalled = 1;
	}
	CTIL_N(pcm_put).fmt = audio_dev.fmt;
	aout_own = calloc(1, audio_dev.frag);
	CTIL_N(pcm_put).cur = aout_own;
	if (!aout_own) {
		fprintf(stderr, CTIL_NAME ": audio: no memory for a period: the audio stops\n");
		audio_dev.stalled = 1;
	}
#else
	if (changed != 0)
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST "'s ring changed with the rate %u: whole periods are "
			"written (one copy, into " PCM_WRITTEN_INTO ")\n", (unsigned)audio_dev.rate);
	else if (aout_pcm_ea = ea, PCM(map)(&audio_dev, CTIL_MEM_PTR(ea)) != 0)
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " does not play the ring where it is (%s): whole periods "
			"are written (one copy, into " PCM_WRITTEN_INTO ")\n", audio_dev.why);
#endif
	{
		char line[320];
		PCM(describe)(&audio_dev, line, sizeof line);
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " granted %s\n", line);
	}
	/* --audio-out with the device: each period as the ring holds it, a copy for a check */
	if (path && *path)
		audio_out = setting_file("AUDIO_OUT", path, "wb", "the frames are played, not written");
	audio_opened = 1;
	atexit(aout_pcm_say);
}

/* the wait's limit: the device takes nothing for this long, and it is called stopped */
static unsigned aout_pcm_timeout(void)
{
	unsigned ms = (unsigned)(4000ull * audio_dev.bytes / audio_dev.bpf / audio_dev.rate);
	return ms < 1000 ? 1000 : ms;
}
#endif

/* a state load mapped guest memory again, over the ring: the device host told (OSS, ALSA's hw: its buffer mapped
 * there once more; the device's place and the mixer's restored count meet again in its taken) */
static void aout_remap(void)
{
#if defined(CTIL_AUDIO_DEVICE) && !defined(PCM_STORE)
	if (aout_pcm && audio_dev.mapped && PCM(remap)(&audio_dev, CTIL_MEM_PTR(aout_pcm_ea)) != 0)
		fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST ": %s after the state load: the audio stops\n",
			audio_dev.why);
#endif
}

uint32_t CTIL_N(host_audio_info)(uint32_t what)
{
	aout_settings();
	switch (what) {
	case 0: return aout_ring_rate;
	case 1: return aout_period * aout_periods;
	case 2: return aout_period;
	case 3: return 2;
	case 4: return aout_interp;
#if defined(CTIL_AUDIO_PACE_FREE)
	case 5: return aout_format;
	case 6: return 0;                  /* a build with no wait: nothing paces the machine */
#elif defined(CTIL_AUDIO_DEVICE)
	case 5: return aout_pcm ? audio_dev.fmt : aout_format;
	case 6: return aout_pcm ? 1 : 0;   /* the device paces the machine: the mixer waits for it; SDL does not */
#else
	case 5: return aout_format;
	case 6: return 0;
#endif
	default: return 0;
	}
}

#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
static int aout_pump_can_use(void)
{
	if (audio_stretch_mode() == 0)
		return 0;
#ifdef CTIL_AUDIO_DEVICE
	if (aout_pcm) {
		if (audio_dev.stalled)
			return 0;
#ifdef PCM_STORE
		return 1;
#else
		/* mapped OSS/TinyALSA/AAudio/OpenSLES rings cannot switch to blocking write() mid-stream */
		return !audio_dev.mapped;
#endif
	}
#endif
#ifdef CTIL_AUDIO_SDL3
	if (audio_sdl && !audio_out)
		return 1;
#endif
	return 0;
}

static void aout_pump_engage(uint64_t base_committed)
{
	uint32_t rate = aout_ring_rate, period = aout_period, fmt = aout_format;
	uint32_t max_buf = aout_period * aout_periods;
	int use_dev = 0;
	if (audio_pump_active || !aout_pump_can_use())
		return;
#ifdef CTIL_AUDIO_DEVICE
	if (aout_pcm) {
		use_dev = 1;
		rate = audio_dev.rate;
		period = audio_dev.bpf ? audio_dev.frag / audio_dev.bpf : aout_period;
		fmt = audio_dev.fmt;
		max_buf = audio_dev.bpf ? audio_dev.bytes / audio_dev.bpf : aout_period * aout_periods;
	}
#endif
	if (audio_pump_start(use_dev, rate, period, fmt, max_buf))
		aout_pump_base = base_committed;
}
#endif

uint32_t CTIL_N(host_audio_open)(uint32_t ea, uint32_t rate)
{
	aout_settings();
#ifdef CTIL_AUDIO_DEVICE
	if (aout_pcm) {
		aout_pcm_open(ea, rate);
		if (audio_stretch_mode() == 2)
			aout_pump_engage(0u);
#ifdef PCM_STORE
		return 1;       /* the host keeps the ring: offered none, 1 for output */
#else
		return ea;
#endif
	}
#endif
#ifdef CTIL_AUDIO_SDL3
	/* the OS mixer: the ring at the mixer's own rate, SDL's stream resamples */
	if (aout_os && rate)
		aout_ring_rate = rate;
#elif defined(CTIL_HAVE_SDL3) && defined(CTIL_AUDIO_DEVICE)
	/* the device host not playing (a file): SDL's conversion stands for the host's mixer */
	if (aout_os && rate)
		aout_ring_rate = rate;
#else
	(void)rate; /* only the OS mixer runs the ring at the caller's rate */
#endif
	if (!audio_opened)
		audio_open_rate(aout_ring_rate, aout_format);
	if (!audio_sink())
		return 0;
#ifdef CTIL_HAVE_SDL3
	if (audio_out && aout_ring_rate != aout_rate)
		aout_conv = CTIL_N(sdl3_audio_convert_open)(aout_ring_rate, aout_rate, aout_format) == 0;
#endif
#ifdef CTIL_AUDIO_SDL3
	if (audio_stretch_mode() == 2)
		aout_pump_engage(0u);
#endif
#ifdef PCM_STORE
	/* no device: the build's host keeps the ring, so the period is ours, written to the file from there */
	CTIL_N(pcm_put).fmt = aout_format;
	aout_own = calloc(aout_period, aout_fbytes);
	CTIL_N(pcm_put).cur = aout_own;
	return aout_own ? 1 : 0;
#else
	return ea;
#endif
}

static uint64_t aout_played;     /* frames given back to the mixer: written, played or dropped */
#ifdef CTIL_AUDIO_DEVICE
/* the device plays the ring (OSS: mapped; a host that keeps the ring: begun and committed) and has not stopped */
static int aout_dev_live(void)
{
#ifdef PCM_STORE
	return !audio_dev.stalled;
#else
	return audio_dev.mapped && !audio_dev.stalled;
#endif
}
#endif
#ifdef CTIL_AUDIO_SDL3
static uint32_t aout_released;   /* sdl3_audio_released at the last look */
#endif

uint64_t CTIL_N(host_audio_played)(void)
{
#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
	if (audio_pump_active) {
		if (!__atomic_load_n(&audio_pump_run, __ATOMIC_ACQUIRE))
			return aout_committed;
		return aout_pump_base + aud_stretch_consumed(&audio_st);
	}
#endif
#ifdef CTIL_AUDIO_DEVICE
	if (aout_pcm)
		return aout_dev_live() ? PCM(taken)(&audio_dev, aout_committed * audio_dev.bpf) / audio_dev.bpf
				       : aout_committed;
#endif
#ifdef CTIL_AUDIO_SDL3
	if (audio_sdl && !audio_out) {
		uint32_t r = CTIL_N(sdl3_audio_released)();
		aout_played += (uint32_t)(r - aout_released) / aout_fbytes;
		aout_released = r;
	}
#endif
	return aout_played;
}

/* a host that paces (HOST-AUDIO-INFO 6: a device host; SDL does not, so the mixer never asks it) is waited for
 * here until it has given back FRAMES frames in all -> the frames given back */
uint64_t CTIL_N(host_audio_wait)(uint64_t frames)
{
#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
	if (audio_pump_active) {
		pthread_mutex_lock(&audio_pump_mu);
		__atomic_fetch_add(&audio_pump_waiters, 1, __ATOMIC_SEQ_CST);
		while (CTIL_N(host_audio_played)() < frames &&
		       __atomic_load_n(&audio_pump_run, __ATOMIC_ACQUIRE))
			pthread_cond_wait(&audio_pump_cv, &audio_pump_mu);
		__atomic_fetch_sub(&audio_pump_waiters, 1, __ATOMIC_RELEASE);
		pthread_mutex_unlock(&audio_pump_mu);
		return CTIL_N(host_audio_played)();
	}
#endif
#ifdef CTIL_AUDIO_DEVICE
	if (aout_pcm && aout_dev_live()) {
		uint64_t at = PCM(wait)(&audio_dev, frames * audio_dev.bpf, aout_committed * audio_dev.bpf,
				       aout_pcm_timeout()) / audio_dev.bpf;
		return audio_dev.stalled ? aout_committed : at;
	}
	if (aout_pcm)
		return aout_committed;
#else
	(void)frames;
#endif
	return CTIL_N(host_audio_played)();
}

#ifdef PCM_STORE
/* the period whose first frame in the ring is AT, FRAMES frames, starts: the device's buffer for it taken (waited
 * for, a stall's time at most; not in a build with no wait), else a period of our own */
void CTIL_N(host_audio_begin)(uint32_t at, uint32_t frames)
{
	uint8_t *p = NULL;
	(void)at;
	if (audio_pump_active) {
		aout_cur_dev = 0;
		CTIL_N(pcm_put).cur = aout_own;
		return;
	}
	if (aout_pcm && !audio_dev.stalled) {
		/* never blocks: the wait for room was HOST-AUDIO-WAIT's (none in a build with no wait) */
		p = PCM(begin)(&audio_dev, frames * audio_dev.bpf);
#ifndef CTIL_AUDIO_PACE_FREE
		static int said;
		if (!p && !audio_dev.stalled && !said) {
			said = 1;
			fprintf(stderr, CTIL_NAME ": audio: " PCM_HOST " handed out no buffer for a period after the wait "
				"(%s): such a period is written (one copy, into " PCM_WRITTEN_INTO ", blocking)\n",
				audio_dev.why);
		}
#endif
	}
	aout_cur_dev = p != NULL;
	CTIL_N(pcm_put).cur = p ? p : aout_own;
}
#endif

uint64_t CTIL_N(host_audio_commit)(uint32_t ea, uint32_t frames, uint64_t end)
{
#ifdef PCM_STORE
	const uint8_t *p = CTIL_N(pcm_put).cur;   /* the period begun: the device's buffer, or our own */
	(void)ea;
#else
	const uint8_t *p = CTIL_MEM_PTR(ea);
#endif
	(void)end;
#if defined(CTIL_AUDIO_DEVICE) || defined(CTIL_AUDIO_SDL3)
	if (audio_pump_active) {
		aout_committed = end;
		if (audio_out)
			fwrite(p, 1, (size_t)frames * audio_pump_fbytes, audio_out);
		if (!__atomic_load_n(&audio_pump_run, __ATOMIC_ACQUIRE))
			return end;
		aud_stretch_push_fmt(&audio_st, p, frames, audio_pump_fmt);
		return CTIL_N(host_audio_played)();
	}
#endif
#ifdef CTIL_AUDIO_DEVICE
	if (aout_pcm) {
		aout_committed = end;
		if (audio_out)
			fwrite(p, 1, (size_t)frames * audio_dev.bpf, audio_out);
		if (audio_dev.stalled)
			return end;
#ifdef PCM_STORE
		if (aout_cur_dev) {
			/* the device's buffer handed over: no byte moved */
			aout_cur_dev = 0;
			if (PCM(commit)(&audio_dev, frames * audio_dev.bpf) != 0 && audio_dev.stalled)
				return end;
		} else {
#ifdef CTIL_AUDIO_PACE_FREE
			aout_host_dropped += frames;   /* no room, and the build does not wait */
#else
			PCM(write)(&audio_dev, p, (size_t)frames * audio_dev.bpf);   /* blocking: one copy */
#endif
		}
		if (!audio_dev.started && end * audio_dev.bpf >= audio_dev.bytes && PCM(start)(&audio_dev) != 0)
			audio_dev.stalled = 1;
		if (audio_dev.started && !audio_dev.stalled && audio_stretch_mode() == 1 &&
		    (audio_dev.underruns > 0u || PCM(driver_underruns)(&audio_dev) > 0))
			aout_pump_engage(end);
		return CTIL_N(host_audio_played)();
#else
		if (!audio_dev.mapped) {
			/* blocking: the device paces; a failure is said at the exit, and the frames given back */
			PCM(write)(&audio_dev, p, (size_t)frames * audio_dev.bpf);
			if (!audio_dev.stalled && audio_stretch_mode() == 1 &&
			    (audio_dev.underruns > 0u || PCM(driver_underruns)(&audio_dev) > 0))
				aout_pump_engage(end);
			return end;
		}
		/* the device starts when the ring is full */
		if (!audio_dev.started && end * audio_dev.bpf >= audio_dev.bytes && PCM(start)(&audio_dev) != 0)
			audio_dev.stalled = 1;
		return CTIL_N(host_audio_played)();
#endif
	}
#endif
	if (audio_out) {
#ifdef CTIL_HAVE_SDL3
		if (aout_conv) {
			static unsigned char buf[8192 * 4 * 8];
			int n = CTIL_N(sdl3_audio_convert)(p, frames * aout_fbytes, buf, sizeof buf);
			if (n > 0)
				fwrite(buf, 1, (size_t)n, audio_out);
			aout_played += frames;
			return aout_played;
		}
#endif
		fwrite(p, 1, (size_t)frames * aout_fbytes, audio_out);
		fflush(audio_out);
		aout_played += frames;
		return aout_played;
	}
#ifdef CTIL_AUDIO_SDL3
	/* by reference: the period stays SDL's until its callback gives it back */
	if (audio_sdl && CTIL_N(sdl3_audio_push_ref)(p, frames * aout_fbytes, aout_period * aout_periods * 1000 / aout_ring_rate))
		return CTIL_N(host_audio_played)();
#endif
	aout_played += frames;
	return CTIL_N(host_audio_played)();
}

/* a real FM chip (src/lib/audout.lisp host-synth-*): none here, the OPL is the reference's */
#ifndef CTIL_HOST_BODY_HOST_SYNTH_OPEN
uint32_t CTIL_N(host_synth_open)(uint32_t model) { (void)model; return 0; }
#endif
#ifndef CTIL_HOST_BODY_HOST_SYNTH_WRITE
void CTIL_N(host_synth_write)(uint32_t reg, uint32_t val, uint64_t frame) { (void)reg, (void)val, (void)frame; }
#endif
#ifndef CTIL_HOST_BODY_HOST_SYNTH_PENDING
uint32_t CTIL_N(host_synth_pending)(void) { return 0; }
#endif

/* ---- save states (src/run/hosts.lisp; docs/run.md, "Save states") ----
 *
 * A state file holds the description's state globals (CTIL_N(state)[],
 * which ctil generates from core's define-state, empty without one), the
 * platform's share of the machine (pad 0, the guest's open host files) and
 * the guest memory's pages that may hold data (state_pages_held: those in
 * memory and those in swap) and are not all zero. Layout, host byte order (a
 * state is for the building system, like the binary):
 *
 *   "KITSTAT6" | the kit's name: length u32, bytes (statefile.h) | pad digital
 *   u32, axes u32 | guest clock u64 | files u32, each: handle u32, flags u32, position s64, kind u32, path length u32, path |
 *   globals u32, each: name length u32, name, size u64, bytes | pages: index
 *   u32 and 4096 bytes each, then index 0xFFFFFFFF | "WIDE" | the wide
 *   space's size u64 | its pages: offset u64 and 4096 bytes each, then
 *   offset 0xFFFFFFFFFFFFFFFF
 *
 * The wide section (src/core/mem.lisp's wide space: a machine's RAM there,
 * xpsh266's and q35's) is the same: its pages that may hold data and are not
 * all zero, asked for a GiB at a time. A state is refused, said, while the wide
 * space has aliases or is the host's own (CTIL_WMEM_NATIVE): its pages could
 * not be told from their views. A state with no wide section (saved before
 * it was added) loads the same; a kit that reserved a wide space then says
 * that its wide space is not the state's.
 *
 * The guest clock is the nanoseconds the timebase and the counters read at
 * the save; loading shifts the host's monotonic clock so they go on from it,
 * on another boot too.
 *
 * A file's path is the guest's (kind 1), which loading maps again as an open
 * does, under the fs, disc, app_home and flash roots it runs with; kind 0, a host
 * path, is reopened as it is.
 *
 * A state of another version, or of another kit (statefile.h), is refused,
 * naming both: before KITSTAT6 a state did not name its kit; before KITSTAT5 it
 * may lack pages that were in swap, and nothing in it tells; before KITSTAT4 the
 * PS3's and the Switch's held none of the thread machinery's globals
 * (src/core/sched: the threads, their waits, the clock).
 *
 * Loading checks the globals first (a size that differs is an error: the
 * build's machine changed; a global missing on either side is reported and
 * keeps its value), then replaces guest memory with a fresh zero mapping
 * and the saved pages. */

#define STATE_PAGE 4096u

static const char *state_path(void)
{
	const char *p = CTIL_N(setting)("LOAD_STATE");
	return control_path[0] ? control_path : p && *p ? p : NULL;
}

static int state_put(FILE *f, const void *p, size_t n) { return fwrite(p, 1, n, f) == n ? 0 : -1; }
static int state_get(FILE *f, void *p, size_t n) { return fread(p, 1, n, f) == n ? 0 : -1; }
#include "statefile.h" /* the head, and what is said of a state not loaded */

static int sched_live; /* the guest's threads that run on host threads now (host_sched_start) */

extern const struct ctil_state_var CTIL_N(state)[];

/* MAP_FIXED that is refused where there is a mapping: FreeBSD's MAP_EXCL, Linux's MAP_FIXED_NOREPLACE */
#if defined(MAP_EXCL)
#define MAP_EXCL_IF_ANY MAP_EXCL
#elif defined(MAP_FIXED_NOREPLACE)
#define MAP_EXCL_IF_ANY MAP_FIXED_NOREPLACE
#else
#define MAP_EXCL_IF_ANY 0
#endif

/* ---- which pages may hold data ----
 *
 * mincore answers for the pages in memory. What it says of a page in swap is the host's:
 *   Linux: 0 once the page has left the swap cache, as for a page never written (mm/mincore.c, mincore_swap). The
 *     process's page map has a word for each page, bit 62 set for one in swap and 63 for one in memory
 *     (proc_pid_pagemap(5)), for private memory; a shared page that is in memory but not in this mapping has neither,
 *     and mincore's answer. So a page either names is held. Without the map a save is refused, said.
 *   Darwin: MINCORE_PAGED_OUT.
 *   Elsewhere (FreeBSD's kern_mincore looks at mapped pages only and has no answer for the rest): every page is held,
 *     so the save reads them all. A read gives each its memory there, so of a wide space of more than STATE_READS_MAX
 *     bytes only the pages mincore names are held, and the save says so.
 * A page of a shared range (alias_share) that is in swap is in no host's answer: fmem_shared_held. */
#if defined(__linux__)
static int state_pagemap = -1;
#elif !defined(MINCORE_PAGED_OUT)
#define STATE_READS_ALL 1
#endif
#ifndef STATE_READS_ALL
#define STATE_READS_ALL 0
#endif
#define STATE_READS_MAX ((uint64_t)1 << 32) /* the largest space read whole */

/* before a save writes its file -> 0, or -1 after saying why this host cannot tell which pages hold data */
static int state_pages_open(void)
{
#if defined(__linux__)
	state_pagemap = open("/proc/self/pagemap", O_RDONLY | O_CLOEXEC);
	if (state_pagemap < 0) {
		fprintf(stderr, "state: cannot open /proc/self/pagemap: %s: a page of guest memory in swap could not be told "
				"from one never written, not saved\n", strerror(errno));
		return -1;
	}
#endif
	return 0;
}

static void state_pages_close(void)
{
#if defined(__linux__)
	close(state_pagemap);
	state_pagemap = -1;
#endif
}

/* the host pages of the SIZE bytes at P, a part of a space of SPACE bytes, that may hold data: bit 0 of each one's byte
   of HELD -> 0, or -1 after saying why it is not known */
static int state_pages_held(uint8_t *p, uint64_t size, uint64_t space, unsigned char *held)
{
	size_t host_page = (size_t)sysconf(_SC_PAGESIZE), n = (size_t)(size / host_page), i;
	if (STATE_READS_ALL && space <= STATE_READS_MAX) {
		memset(held, 1, n);
		return 0;
	}
	if (mincore(p, (size_t)size, (void *)held) != 0) {
		fprintf(stderr, "state: mincore of guest memory: %s: not saved\n", strerror(errno));
		return -1;
	}
#if defined(__linux__)
	for (i = 0; i < n; ) {
		uint64_t map[4096];
		size_t want = n - i < 4096 ? n - i : 4096, k;
		ssize_t got = pread(state_pagemap, map, want * 8, (off_t)(((uintptr_t)p / host_page + i) * 8));
		if (got < 8) {
			fprintf(stderr, "state: cannot read /proc/self/pagemap: %s: not saved\n",
				got < 0 ? strerror(errno) : "it ends early");
			return -1;
		}
		for (k = 0; k < (size_t)got / 8; k++)
			held[i + k] = (unsigned char)((held[i + k] & 1) | (map[k] >> 62 != 0));
		i += k;
	}
#else
	for (i = 0; i < n; i++)
#ifdef MINCORE_PAGED_OUT
		held[i] = (held[i] & (1 | MINCORE_PAGED_OUT)) != 0;
#else
		held[i] &= 1;
#endif
#endif
	return 0;
}

/* the pages of the flat memory's shared ranges are held: defined with them, below */
static void fmem_shared_held(unsigned char *held, size_t host_page);

#ifdef CTIL_MEM_LINED
static const struct CTIL_N(mem_line) mem_lines[] = { CTIL_MEM_LINES };
#define MEM_NLINES (sizeof mem_lines / sizeof mem_lines[0])
static int guard_install(void);
#endif

/* whether the SIZE bytes at offset EA are memory in this layout, all of them: a region of the mask, a declared line
   (or lines with nothing between them, which come in the order of their addresses) */
static int mem_has(uint32_t ea, uint64_t size)
{
#if defined(CTIL_MEM_LINED)
	uint64_t at = ea, end = at + size;
	size_t i;
	for (i = 0; i < MEM_NLINES && at < end; i++)
		if (at >= mem_lines[i].at && at - mem_lines[i].at < mem_lines[i].size)
			at = (uint64_t)mem_lines[i].at + mem_lines[i].size;
	return at >= end;
#elif defined(CTIL_MEM_REGIONS)
	uint32_t r;
	for (r = ea >> 28; r <= (uint32_t)((ea + size - 1) >> 28); r++)
		if (r > 15 || !(CTIL_MEM_REGIONS & (1u << r)))
			return 0;
	return 1;
#else
	return (uint64_t)ea + size <= CTIL_MEM_SIZE;
#endif
}

/* each host page of guest memory that may hold data (state_pages_held), a region or an address not mapped
   (XSPE_HOST_MEM=regions, =lines) none */
static int mem_held(unsigned char *held)
{
	size_t host_page = (size_t)sysconf(_SC_PAGESIZE);
#if defined(CTIL_MEM_LINED)
	size_t i;
	memset(held, 0, (size_t)(CTIL_MEM_SIZE / host_page));
	for (i = 0; i < MEM_NLINES; i++)
		if (state_pages_held(CTIL_MEM_PTR(mem_lines[i].at), mem_lines[i].size, CTIL_MEM_SIZE,
				     held + mem_lines[i].at / host_page) != 0)
			return -1;
#elif defined(CTIL_MEM_REGIONS)
	size_t per = ((size_t)1 << 28) / host_page;
	unsigned r;
	for (r = 0; r < 16; r++) {
		if (!(CTIL_MEM_REGIONS & (1u << r)))
			memset(held + r * per, 0, per);
		else if (state_pages_held(CTIL_N(mem) + ((size_t)r << 28), (uint64_t)1 << 28, CTIL_MEM_SIZE,
					  held + r * per) != 0)
			return -1;
	}
#else
	if (state_pages_held(CTIL_N(mem), CTIL_MEM_SIZE, CTIL_MEM_SIZE, held) != 0)
		return -1;
#endif
	fmem_shared_held(held, host_page);
	return 0;
}

/* the flat memory's aliases are gone (a state load mapped guest memory again): defined with them, below */
static void fmem_forget(void);

/* (re)map guest memory, zero: the window or 4 GiB at CTIL_N(mem), or each region or line; FIXED: over the
   mapping there is (a state load) -> 0, or -1 */
static int mem_map(int fixed)
{
#if defined(CTIL_MEM_IN_WMEM)
	/* the wide space, 2^CTIL_MEM_IN_WMEM bytes and a page past it, no memory until a page is touched: the flat 4 GiB
	   its start (unix.h). A state load maps the flat part again, zero; the wide pages come back with the state's
	   wide section (state_wide_load) */
	void *m;
	if (fixed) {
		m = mmap(CTIL_N(mem), (size_t)CTIL_MEM_SIZE, PROT_READ | PROT_WRITE,
			 MAP_PRIVATE | MAP_ANON | MAP_FIXED | MAP_NORESERVE, -1, 0);
		return m == MAP_FAILED ? -1 : 0;
	}
	{
		long pg = sysconf(_SC_PAGESIZE);
		uint64_t host_page = pg > 0 ? (uint64_t)pg : 4096u;
		wmem_size = (uint64_t)1 << CTIL_MEM_IN_WMEM;
		CTIL_N(wmem_mask) = wmem_size - 1u;
		m = mmap(NULL, (size_t)(wmem_size + host_page), PROT_READ | PROT_WRITE,
			 MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
		if (m == MAP_FAILED)
			return -1;
		CTIL_N(wmem) = m;
		wmem_reserved = 1;
		wmem_identity = 0;
		wmem_res_base = (uint8_t *)m;
		wmem_usable_bytes = wmem_size;
		wmem_res_bytes = wmem_size + host_page;
		CTIL_N(mem) = m;
		return 0;
	}
#elif defined(CTIL_MEM_LINED)
	extern char _end[];
	uint32_t image = (uint32_t)(uintptr_t)_end - CTIL_HOST_IMAGE;
	size_t i;
	/* the plan has room for an image of CTIL_HOST_IMAGE_MAX bytes: src/hostisa/space.lisp, the host's line IMAGE */
	if (image > CTIL_HOST_IMAGE_MAX) {
		fprintf(stderr, CTIL_NAME ": this kit's image is %u bytes, and the plan of " CTIL_MEM_SPACE
			" has room for %u at %08x\n", image, CTIL_HOST_IMAGE_MAX, CTIL_HOST_IMAGE);
		return -1;
	}
	for (i = 0; i < MEM_NLINES; i++) {
		const struct CTIL_N(mem_line) *l = &mem_lines[i];
		void *at = CTIL_MEM_PTR(l->at), *m;
		m = mmap(at, l->size, PROT_READ | PROT_WRITE,
			 MAP_PRIVATE | MAP_ANON | MAP_FIXED | (fixed ? 0 : MAP_EXCL_IF_ANY), -1, 0);
		if (m != at) {
			uint32_t h = (uint32_t)(uintptr_t)at;
			fprintf(stderr, CTIL_NAME ": " CTIL_MEM_SPACE ": guest memory's %s, %08x..%08x, has no room at the "
				"host's %08x..%08x: %s\n", l->name, l->at, l->at + l->size - 1, h, h + l->size - 1,
				m == MAP_FAILED ? strerror(errno) : "the system gave another place");
			return -1;
		}
	}
	CTIL_N(mem) = CTIL_MEM_PTR(0);
	return fixed ? 0 : guard_install(); /* for mem_stray */
#elif defined(CTIL_MEM_REGIONS)
	unsigned r;
	for (r = 0; r < 16; r++) {
		void *at = (void *)((uintptr_t)r << 28), *m;
		if (!(CTIL_MEM_REGIONS & (1u << r)))
			continue;
		/* MAP_EXCL: refused where the host has a mapping, the first time */
		m = mmap(at, (size_t)1 << 28, PROT_READ | PROT_WRITE,
			 MAP_PRIVATE | MAP_ANON | MAP_FIXED | (fixed ? 0 : MAP_EXCL_IF_ANY), -1, 0);
		if (m != at) {
			fprintf(stderr, CTIL_NAME ": guest memory region %u (%08x..%08x) is not free in this process\n",
				r, r << 28, (r << 28) | 0x0FFFFFFFu);
			return -1;
		}
	}
	CTIL_N(mem) = NULL;
	return 0;
#else
	void *m = mmap(fixed ? CTIL_N(mem) : NULL, (size_t)CTIL_MEM_SIZE, PROT_READ | PROT_WRITE,
		       MAP_PRIVATE | MAP_ANON | (fixed ? MAP_FIXED : 0), -1, 0);
	if (m == MAP_FAILED)
		return -1;
	CTIL_N(mem) = m;
	return 0;
#endif
}

void CTIL_N(host_mem_outside)(uint32_t ea)
{
	fprintf(stderr, CTIL_NAME ": guest memory offset %08x is past the window of %llu bytes (XSPE_HOST_MEM)\n", ea,
		(unsigned long long)CTIL_MEM_SIZE);
	abort();
}

uint8_t CTIL_N(host_state_given)(void) { return state_path() ? 1 : 0; }

/* the wide space in a state (above): defined with it, below */
static int state_wide_refused(void);
static int state_wide_save(FILE *f);
static void state_wide_load(FILE *f, const char *path);

int32_t CTIL_N(host_state_save)(void)
{
	const char *path = state_path();
	const struct ctil_state_var *v;
	uint32_t n, h, page, end = 0xFFFFFFFFu;
	size_t host_page = (size_t)sysconf(_SC_PAGESIZE), i;
	unsigned char *held;
	FILE *f;
	uint64_t clock_ns;
	int err = 0;
	if (!path || !CTIL_N(state)[0].name)
		return -1;
	if (state_threads_refused(__atomic_load_n(&sched_live, __ATOMIC_ACQUIRE), "saved") || state_wide_refused() ||
	    state_pages_open() != 0)
		return -4;
	held = malloc((size_t)(CTIL_MEM_SIZE / host_page));
	if (!held || mem_held(held) != 0) {
		free(held);
		state_pages_close();
		return -3;
	}
	f = fopen(path, "wb");
	if (!f) {
		free(held);
		state_pages_close();
		return -2;
	}
	setvbuf(f, NULL, _IOFBF, (size_t)1 << 20);
	clock_ns = guest_clock_ns();
	err |= state_head_put(f);
	err |= state_put(f, &pad_digital, 4);
	err |= state_put(f, &pad_axes, 4);
	err |= state_put(f, &clock_ns, 8);
	for (n = 0, h = 0; h < FS_MAX; h++)
		n += (uint32_t)fs_fd_used[h];
	err |= state_put(f, &n, 4);
	for (h = 0; h < FS_MAX; h++)
		if (fs_fd_used[h]) {
			int64_t pos = (int64_t)lseek(fs_fd[h], 0, SEEK_CUR);
			uint32_t kind = fs_fd_guest[h] ? 1 : 0;
			const char *name = kind ? fs_fd_guest[h] : fs_fd_path[h];
			uint32_t len = (uint32_t)strlen(name);
			err |= state_put(f, &h, 4);
			err |= state_put(f, &fs_fd_flags[h], 4);
			err |= state_put(f, &pos, 8);
			err |= state_put(f, &kind, 4);
			err |= state_put(f, &len, 4);
			err |= state_put(f, name, len);
		}
	for (n = 0, v = CTIL_N(state); v->name; v++)
		n++;
	err |= state_put(f, &n, 4);
	for (v = CTIL_N(state); v->name; v++) {
		char vnbuf[256];
		const char *vn = ctil_kit_name(v->name, vnbuf, sizeof vnbuf);
		uint32_t len = (uint32_t)strlen(vn);
		uint64_t size = v->size;
		err |= state_put(f, &len, 4);
		err |= state_put(f, vn, len);
		err |= state_put(f, &size, 8);
		err |= state_put(f, v->at, v->size);
	}
	/* the pages that may hold data and are not all zero */
	{
#if CTIL_SOFT_ALIAS
		uint8_t **soft = __atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE);
#endif
		for (i = 0; i < (size_t)(CTIL_MEM_SIZE / host_page); i++) {
			int host_res = held[i] & 1;
#if CTIL_SOFT_ALIAS
			if (!host_res && !soft)
				continue;
#else
			if (!host_res)
				continue;
#endif
			for (page = (uint32_t)(i * host_page / STATE_PAGE); page < (i + 1) * host_page / STATE_PAGE;
			     page++) {
				const uint64_t *w = NULL;
				size_t k;
#if CTIL_SOFT_ALIAS
				if (soft && soft[page])
					w = (const uint64_t *)(const void *)soft[page];
				else
#endif
				if (host_res)
					w = (const uint64_t *)(const void *)CTIL_MEM_PTR(page * STATE_PAGE);
				if (!w)
					continue;
				for (k = 0; k < STATE_PAGE / 8 && !w[k]; k++)
					;
				if (k == STATE_PAGE / 8)
					continue;
				err |= state_put(f, &page, 4);
				err |= state_put(f, w, STATE_PAGE);
			}
		}
	}
	free(held);
	err |= state_put(f, &end, 4);
	{
		static const uint8_t wide_tag[4] = { 0x57, 0x49, 0x44, 0x45 }; /* "WIDE" ASCII */
		err |= state_put(f, wide_tag, 4);
	}
	err |= state_wide_save(f);
	state_pages_close();
	if (fclose(f) != 0 || err)
		return -2;
	return 0;
}

/* the N open files a state lists at F's place -> 0, or -1 for a list that is not one. REOPEN 0: read and checked alone;
   1: the guest's open files are closed, and these take their handles */
static int state_files(FILE *f, uint32_t n, int reopen)
{
	uint32_t i, h;
	for (h = 0; reopen && h < FS_MAX; h++)
		if (fs_fd_used[h]) {
			close(fs_fd[h]);
			fs_fd_used[h] = 0;
		}
	for (i = 0; i < n; i++) {
		uint32_t flags, len, kind = 0;
		int64_t pos;
		char saved_name[1024], p[4096];
		int of, fd;
		if (state_get(f, &h, 4) || state_get(f, &flags, 4) || state_get(f, &pos, 8) ||
		    state_get(f, &kind, 4) || state_get(f, &len, 4) || h >= FS_MAX || kind > 1 ||
		    len >= sizeof saved_name || state_get(f, saved_name, len))
			return -1;
		saved_name[len] = 0;
		if (!reopen)
			continue;
		if (kind ? !fs_host_path(saved_name, p, sizeof p) : snprintf(p, sizeof p, "%s", saved_name) < 0) {
			fprintf(stderr, "state: cannot reopen %s: its host path does not fit in %zu bytes\n", saved_name,
				sizeof p);
			continue;
		}
		of = (flags & 3) == 0 ? O_RDONLY : (flags & 3) == 1 ? O_WRONLY : O_RDWR;
		fd = open(p, of | ((flags & 02000) ? O_APPEND : 0));
		if (fd < 0) {
			if (kind)
				fprintf(stderr, "state: cannot reopen %s, saved as the guest's %s: %s\n", p, saved_name,
					strerror(errno));
			else
				fprintf(stderr, "state: cannot reopen %s, saved as that host path: %s\n", p, strerror(errno));
			continue;
		}
		lseek(fd, (off_t)pos, SEEK_SET);
		fs_fd[h] = fd;
		fs_fd_used[h] = 1;
		fs_fd_flags[h] = flags;
		free(fs_fd_path[h]);
		fs_fd_path[h] = strdup(p);
		free(fs_fd_guest[h]);
		fs_fd_guest[h] = kind ? strdup(saved_name) : NULL;
	}
	return 0;
}

int32_t CTIL_N(host_state_load)(void)
{
	const char *path = state_path();
	const struct ctil_state_var *v;
	char name[256];
	uint32_t n, i, page, files, digital, axes;
	long files_at, pages_at;
	uint8_t *saved;
	size_t at, cap, k;
	FILE *f;
	uint64_t clock_ns = 0;
	struct timespec ts;
	if (!path)
		return 1;
	if (!CTIL_N(state)[0].name)
		return -1;
	if (state_threads_refused(__atomic_load_n(&sched_live, __ATOMIC_ACQUIRE), "loaded"))
		return -3;
	f = fopen(path, "rb");
	if (!f)
		return -2;
	setvbuf(f, NULL, _IOFBF, (size_t)1 << 20);
	/* all but the pages is read and checked before anything changes: a run whose load is refused goes on as it was */
	if (state_head_get(f, path) || state_get(f, &digital, 4) || state_get(f, &axes, 4) || state_get(f, &clock_ns, 8) ||
	    state_get(f, &files, 4) || (files_at = ftell(f)) < 0 || state_files(f, files, 0))
		goto bad;
	if (state_get(f, &n, 4))
		goto bad;
	saved = NULL;
	at = cap = 0;
	for (i = 0; i < n; i++) {
		uint32_t len;
		uint64_t size;
		if (state_get(f, &len, 4) || len >= sizeof name || state_get(f, name, len) || state_get(f, &size, 8))
			goto bad_saved;
		name[len] = 0;
		if (cap < at + len + 1 + 8 + size) {
			cap = (at + len + 1 + 8 + size) * 2;
			uint8_t *grown = realloc(saved, cap);
			if (!grown)
				goto bad_saved;
			saved = grown;
		}
		memcpy(saved + at, name, len + 1);
		memcpy(saved + at + len + 1, &size, 8);
		if (state_get(f, saved + at + len + 1 + 8, size))
			goto bad_saved;
		for (v = CTIL_N(state); v->name; v++) {
			char vnbuf[256];
			if (!strcmp(ctil_kit_name(v->name, vnbuf, sizeof vnbuf), name))
				break;
		}
		if (v->name && v->size != size) {
			state_size_said(path, name, size, v->size);
			goto bad_saved;
		}
		at += len + 1 + 8 + size;
	}
	if ((pages_at = ftell(f)) < 0 || fseek(f, files_at, SEEK_SET))
		goto bad_saved;
	if (state_files(f, files, 1) || fseek(f, pages_at, SEEK_SET))
		CTIL_TRAP_HOST("the state file's open files cannot be read again", "CTIL_N(host_state_load)");
	pad_digital = digital;
	pad_axes = axes;
	for (v = CTIL_N(state); v->name; v++) {
		char vnbuf[256];
		const char *vn = ctil_kit_name(v->name, vnbuf, sizeof vnbuf);
		for (k = 0; k < at; ) {
			size_t len = strlen((char *)saved + k);
			uint64_t size;
			memcpy(&size, saved + k + len + 1, 8);
			if (!strcmp((char *)saved + k, vn))
				break;
			k += len + 1 + 8 + size;
		}
		if (k < at)
			memcpy(v->at, saved + k + strlen(vn) + 1 + 8, v->size);
		else
			fprintf(stderr, "state: %s is not in the file: it keeps its value\n", vn);
	}
	for (k = 0; k < at; ) {
		size_t len = strlen((char *)saved + k);
		uint64_t size;
		memcpy(&size, saved + k + len + 1, 8);
		for (v = CTIL_N(state); v->name; v++) {
			char vnbuf[256];
			if (!strcmp(ctil_kit_name(v->name, vnbuf, sizeof vnbuf), (char *)saved + k))
				break;
		}
		if (!v->name)
			fprintf(stderr, "state: %s is not in this build: dropped\n", (char *)saved + k);
		k += len + 1 + 8 + size;
	}
	free(saved);
	/* guest memory: a fresh zero mapping, with no alias (the machine makes its own again), then the saved
	   pages */
	if (mem_map(1) != 0)
		CTIL_TRAP_HOST("mmap of guest memory failed", "CTIL_N(host_state_load)");
	fmem_forget();
	if (__atomic_load_n(&unix_wmem_rearm_init, __ATOMIC_ACQUIRE))
		async_wmem_watch_drain(&unix_wmem_rearm);
	pthread_mutex_lock(&wmem_watch_lock);
	wmem_watch_clear_all_bits();
	wmem_watch_reset_all();
	pthread_mutex_unlock(&wmem_watch_lock);
	aout_remap();
	for (;;) {
		/* the globals are in: a short file now leaves a machine that cannot go on */
		if (state_get(f, &page, 4))
			CTIL_TRAP_HOST("the state file ends early", "CTIL_N(host_state_load)");
		if (page == 0xFFFFFFFFu)
			break;
		if (page < CTIL_MEM_SIZE / STATE_PAGE && !mem_has(page * STATE_PAGE, STATE_PAGE)) {
			fprintf(stderr, "state: it holds guest memory at %08x, which is not memory in this kit\n",
				page * STATE_PAGE);
			CTIL_TRAP_HOST("the state is of a kit with another layout of guest memory (XSPE_HOST_MEM)",
				       "CTIL_N(host_state_load)");
		}
		if (page >= CTIL_MEM_SIZE / STATE_PAGE || state_get(f, CTIL_MEM_PTR(page * STATE_PAGE), STATE_PAGE))
			CTIL_TRAP_HOST("the state file ends early", "CTIL_N(host_state_load)");
	}
	state_wide_load(f, path);
	fclose(f);
	clock_gettime(CLOCK_MONOTONIC, &ts);
	guest_clock_shift_store(
		(int64_t)(clock_ns - ((uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec)));
	control_path[0] = 0;
	return 0;
bad_saved:
	free(saved);
bad:
	fclose(f);
	return -3;
}

/* ---- the recompiler's code cache (src/rec/hosts.lisp) ---- */

#if UINTPTR_MAX > 0xFFFFFFFFu
#define CODE_SIZE ((size_t)512 << 20) /* +code-size+ (64-bit) */
#else
#define CODE_SIZE ((size_t)256 << 20) /* +code-size+ (32-bit) */
#endif
#define CODE_FULL 0xFFFFFFFFu        /* +code-full+ */

static uint8_t *code_base; /* the region where code runs: read-execute */
static uint8_t *code_view; /* the same memory, where blocks are written: read-write */
static size_t code_used;
static uint32_t code_resets; /* the resets so far: a cache of code in the region (grv's) drops its entries when it changes */

/* a reset fills the code it drops with a trap (int3 on x86-64; zeros are an undefined instruction on
 * AArch64 and RISC-V): a host thread still running there, with no stop around the reset, faults at once
 * rather than running the blocks written over it next */
static inline void host_icache_flush(void *lo, void *hi)
{
#if defined(__APPLE__)
	sys_icache_invalidate(lo, (size_t)((const char *)hi - (const char *)lo));
#else
	__builtin___clear_cache((char *)lo, (char *)hi);
#endif
}

static void code_link_jmps_reset(void);

void CTIL_N(host_code_reset)(void)
{
	if (code_view && code_used) {
#if defined(__x86_64__) || defined(__i386__)
		memset(code_view, 0xCC, code_used);
#else
		memset(code_view, 0, code_used);
#endif
		host_icache_flush(code_base, code_base + code_used);
	}
	code_used = 0;
	code_link_jmps_reset();
	__atomic_add_fetch(&code_resets, 1, __ATOMIC_RELEASE);
}

uint32_t CTIL_N(host_code_used)(void) { return (uint32_t)code_used; }
uint32_t CTIL_N(host_code_resets)(void) { return __atomic_load_n(&code_resets, __ATOMIC_ACQUIRE); }

static int anon_fd(const char *tag)
{
#if defined(__linux__)
	/* sealable: a shared range of display memory is sealed against shrinking, which a udmabuf of it needs */
	return (int)syscall(SYS_memfd_create, tag, 1u /* MFD_CLOEXEC */ | 2u /* MFD_ALLOW_SEALING */);
#elif defined(__APPLE__)
	const char *tmp = getenv("TMPDIR");
	char path[512];
	int fd;
	if (!tmp || !tmp[0])
		tmp = "/tmp";
	snprintf(path, sizeof path, "%s/%s-XXXXXX", tmp, tag);
	fd = mkstemp(path);
	if (fd >= 0) {
		unlink(path);
		fcntl(fd, F_SETFD, FD_CLOEXEC);
	}
	return fd;
#else
	return memfd_create(tag, MFD_CLOEXEC);
#endif
}

/* one memory with no file behind it, mapped twice: a page of code is never
 * writable where it runs, and writing a block never takes the execute right
 * from a page another thread runs (as an mprotect of it would) */
static pthread_once_t code_map_once = PTHREAD_ONCE_INIT;

/* the view code runs from. macOS refuses PROT_EXEC in the mmap of a file, but takes it from mprotect */
static void *map_rx(int fd, size_t n)
{
	void *p = mmap(NULL, n, PROT_READ, MAP_SHARED, fd, 0);
	if (p != MAP_FAILED && mprotect(p, n, PROT_READ | PROT_EXEC) != 0) {
		munmap(p, n);
		return MAP_FAILED;
	}
	return p;
}

static void code_map_do(void)
{
	int fd = anon_fd("xspe-code");
	void *rw, *rx;
	if (fd < 0)
		CTIL_TRAP_HOST("memfd_create of the code cache failed", "code_map");
	if (ftruncate(fd, (off_t)CODE_SIZE) != 0)
		CTIL_TRAP_HOST("ftruncate of the code cache failed", "code_map");
	rw = mmap(NULL, CODE_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	rx = map_rx(fd, CODE_SIZE);
	if (rw == MAP_FAILED || rx == MAP_FAILED)
		CTIL_TRAP_HOST("mmap of the code cache failed", "code_map");
	close(fd);
	code_view = rw;
	__atomic_store_n(&code_base, (uint8_t *)rx, __ATOMIC_RELEASE);
}

static void code_map(void)
{
	if (!__atomic_load_n(&code_base, __ATOMIC_ACQUIRE))
		pthread_once(&code_map_once, code_map_do);
}

/* the stubs blocks call (src/rec/hosts.lisp, the table probe's): one small memory mapped twice as the region is,
 * written once per process under the translation lock and never reset, so a stub outlives every drop of blocks */
#define CODE_STUB_SIZE ((size_t)4096)
static uint8_t *stub_view, *stub_base;
static size_t stub_used;

uint64_t CTIL_N(host_code_stub)(const uint8_t *buf, uint32_t len)
{
	size_t at = (stub_used + 15u) & ~(size_t)15u;
	if (!stub_base) {
		int fd = anon_fd("xspe-stub");
		void *rw, *rx;
		if (fd < 0)
			CTIL_TRAP_HOST("memfd_create of the code stubs failed", "host_code_stub");
		if (ftruncate(fd, (off_t)CODE_STUB_SIZE) != 0)
			CTIL_TRAP_HOST("ftruncate of the code stubs failed", "host_code_stub");
		rw = mmap(NULL, CODE_STUB_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
		rx = map_rx(fd, CODE_STUB_SIZE);
		if (rw == MAP_FAILED || rx == MAP_FAILED)
			CTIL_TRAP_HOST("mmap of the code stubs failed", "host_code_stub");
		close(fd);
		stub_view = rw;
		stub_base = rx;
	}
	if (at + len > CODE_STUB_SIZE)
		CTIL_TRAP_HOST("the code stubs are full", "host_code_stub");
	memcpy(stub_view + at, buf, len);
	host_icache_flush(stub_base + at, stub_base + at + len);
	stub_used = at + len;
	return (uint64_t)(uintptr_t)(stub_base + at);
}

/* the host address of the region's offset 0, where code runs (src/rec/hosts.lisp, the table probe): mapped on the
 * first ask, before any block is committed, and never moved */
uint64_t CTIL_N(host_code_base)(void)
{
	if (!code_base)
		code_map();
	return (uint64_t)(uintptr_t)code_base;
}

/* copy LEN bytes into the region at a 16-byte boundary (the translation lock
 * held, src/rec/hosts.lisp) */
static uint32_t host_code_commit_aligned(const uint8_t *buf, uint32_t len, size_t align)
{
	size_t mask = align > 1 ? align - 1u : 0u;
	size_t at = (code_used + mask) & ~mask;
	if (!code_base)
		code_map();
	if (at + len > CODE_SIZE)
		return CODE_FULL;
	memcpy(code_view + at, buf, len);
	/* hosts whose instruction cache does not snoop stores (AArch64, RISC-V)
	 * must see the new code: nothing on x86-64 (docs/isa.md, "The code cache") */
	host_icache_flush(code_base + at, code_base + at + len);
	code_used = (at + len + 15) & ~(size_t)15;
	return (uint32_t)at;
}

uint32_t CTIL_N(host_code_commit)(const uint8_t *buf, uint32_t len)
{
	return host_code_commit_aligned(buf, len, 16);
}

/* the host address of guest memory's offset 0, for an IA-32 host's blocks
 * (src/rec/hosts.lisp); a 64-bit host's is not 32 bits and is not used */
uint32_t CTIL_N(host_mem_base)(void) { return (uint32_t)(uintptr_t)CTIL_N(mem); }

/* ---- blocks run by several host threads (src/rec/hosts.lisp) ---- */

/* what several host threads read and write; a 32-bit host (IA-32) runs its blocks on one host thread,
 * and its uint64_t is only 4-aligned */
#if UINTPTR_MAX > 0xFFFFFFFFu
#define REC_ATOMIC_LOAD(p, o) __atomic_load_n((p), (o))
#define REC_ATOMIC_STORE(p, v, o) __atomic_store_n((p), (v), (o))
#else
#define REC_ATOMIC_LOAD(p, o) (*(p))
#define REC_ATOMIC_STORE(p, v, o) ((void)(*(p) = (v)))
#endif

static pthread_mutex_t rec_lock = PTHREAD_MUTEX_INITIALIZER;

uint8_t CTIL_N(host_rec_lock)(void)
{
	if (pthread_mutex_trylock(&rec_lock) == 0)
		return 0;
	pthread_mutex_lock(&rec_lock);
	return 1;
}

void CTIL_N(host_rec_unlock)(void) { pthread_mutex_unlock(&rec_lock); }

__thread struct CTIL_N(rec_counts) CTIL_N(rec_counts_mine);
__thread struct CTIL_N(lcode_thread) CTIL_N(lcode_mine);
static struct CTIL_N(rec_counts) *rec_counts_all; /* every thread's that counted and runs */
static uint64_t rec_counts_gone[REC_COUNTS];       /* those of the threads that ended */
static pthread_mutex_t rec_counts_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_key_t rec_counts_key;
static pthread_once_t rec_counts_once = PTHREAD_ONCE_INIT;

/* a thread that counted ends: its counts stay in the sum */
static void rec_counts_leave(void *p)
{
	struct CTIL_N(rec_counts) *c = p, **q;
	int k;
	pthread_mutex_lock(&rec_counts_lock);
	for (k = 0; k < REC_COUNTS; k++)
		rec_counts_gone[k] += c->n[k];
	for (q = &rec_counts_all; *q; q = &(*q)->next)
		if (*q == c) {
			*q = c->next;
			break;
		}
	pthread_mutex_unlock(&rec_counts_lock);
}

static void rec_counts_key_make(void)
{
	if (pthread_key_create(&rec_counts_key, rec_counts_leave) != 0)
		CTIL_TRAP_HOST("pthread_key_create for the rec counters failed", "rec_counts_key_make");
}

void CTIL_N(rec_counts_join)(void)
{
	struct CTIL_N(rec_counts) *c = &CTIL_N(rec_counts_mine);
	pthread_once(&rec_counts_once, rec_counts_key_make);
	pthread_mutex_lock(&rec_counts_lock);
	c->next = rec_counts_all;
	rec_counts_all = c;
	c->joined = 1;
	pthread_mutex_unlock(&rec_counts_lock);
	if (pthread_setspecific(rec_counts_key, c) != 0)
		CTIL_TRAP_HOST("pthread_setspecific for the rec counters failed", "CTIL_N(rec_counts_join)");
}

struct CTIL_N(rec_counts) *CTIL_N(rec_counts_here)(void)
{
	if (!CTIL_N(rec_counts_mine).joined)
		CTIL_N(rec_counts_join)();
	return &CTIL_N(rec_counts_mine);
}

uint64_t CTIL_N(host_rec_count)(uint32_t k)
{
	struct CTIL_N(rec_counts) *c;
	uint64_t n;
	CTIL_CHECK(k < REC_COUNTS, "rec counter out of range", "CTIL_N(host_rec_count)");
	pthread_mutex_lock(&rec_counts_lock);
	n = rec_counts_gone[k];
	for (c = rec_counts_all; c; c = c->next)
		n += REC_ATOMIC_LOAD(&c->n[k], __ATOMIC_RELAXED);
	pthread_mutex_unlock(&rec_counts_lock);
	return n;
}

/* the guest's blocks this host thread is in the middle of: a fault that waits (guard_fault) returns into them */
static __thread uint32_t code_inside;

/* host PC offset into code_base and host GPR/SIMD snapshot captured in guard_fault for mid-block fault context.
 * UNVERIFIED on Linux/macOS (FastMem sigsetjmp/siglongjmp bailout path). */
typedef struct {
	uint32_t valid;
	uint32_t host_off;
	uint32_t retired;
	uint64_t gpr[32];
	uint64_t vreg_lo[32];
	uint64_t vreg_hi[32];
} code_fault_t;
static __thread code_fault_t code_fault;
static int fastmem_enabled;
static __thread int fastmem_armed;
static __thread sigjmp_buf fastmem_env;
static void fastmem_unblock_signals(void)
{
	sigset_t ss;
	sigemptyset(&ss);
	sigaddset(&ss, SIGSEGV);
	sigaddset(&ss, SIGBUS);
	pthread_sigmask(SIG_UNBLOCK, &ss, NULL);
}
static int guard_on; /* the handlers are there: set once, under guard_lock */
static pthread_mutex_t guard_lock = PTHREAD_MUTEX_INITIALIZER;
static int guard_install(void);

uint32_t CTIL_N(host_code_fault_off)(void)
{
	return code_fault.valid ? code_fault.host_off : CODE_FULL;
}

uint64_t CTIL_N(host_code_fault_reg)(uint32_t r)
{
	return (code_fault.valid && r < 32u) ? code_fault.gpr[r] : 0u;
}

uint32_t CTIL_N(host_code_fault_retired)(void)
{
	return code_fault.valid ? code_fault.retired : 0u;
}

uint64_t CTIL_N(host_code_fault_vreg_lo)(uint32_t r)
{
	return (code_fault.valid && r < 32u) ? code_fault.vreg_lo[r] : 0u;
}

uint64_t CTIL_N(host_code_fault_vreg_hi)(uint32_t r)
{
	return (code_fault.valid && r < 32u) ? code_fault.vreg_hi[r] : 0u;
}

void CTIL_N(host_code_fastmem_set)(uint8_t on)
{
	if (on && !__atomic_load_n(&guard_on, __ATOMIC_ACQUIRE)) {
		if (guard_install() != 0)
			return;
	}
	__atomic_store_n(&fastmem_enabled, (on && __atomic_load_n(&guard_on, __ATOMIC_ACQUIRE)) ? 1 : 0, __ATOMIC_RELEASE);
}

static void code_fault_capture(const void *uc_raw)
{
	code_fault.valid = 0;
	code_fault.host_off = CODE_FULL;
	code_fault.retired = 0;
#if !defined(__xspe_cc__) && (defined(__linux__) || defined(__APPLE__) || defined(__FreeBSD__)) && \
    (defined(__x86_64__) || defined(__aarch64__)) && (!defined(__ANDROID__) || __ANDROID_API__ >= 21)
	if (!uc_raw)
		return;
	{
		uint8_t *cb = __atomic_load_n(&code_base, __ATOMIC_ACQUIRE);
		const ucontext_t *uc = (const ucontext_t *)uc_raw;
		uintptr_t pc = 0;
		if (!cb)
			return;
#if defined(__linux__) && defined(__x86_64__)
		{
			/* Linux x86-64 gregset_t ABI order (sys/ucontext.h):
			 * 0..7=R8..R15, 8=RDI, 9=RSI, 10=RBP, 11=RBX, 12=RDX, 13=RAX, 14=RCX, 15=RSP, 16=RIP */
			const greg_t *g = uc->uc_mcontext.gregs;
			int i;
			pc = (uintptr_t)g[16];
			if (pc < (uintptr_t)cb || (size_t)(pc - (uintptr_t)cb) >= CODE_SIZE)
				return;
			code_fault.host_off = (uint32_t)(pc - (uintptr_t)cb);
			/* x86-64 host GPR order (src/isa/x86/state.lisp):
			 * 0=RAX, 1=RCX, 2=RDX, 3=RBX, 4=RSP, 5=RBP, 6=RSI, 7=RDI, 8..15=R8..R15 */
			code_fault.gpr[0] = (uint64_t)g[13];
			code_fault.gpr[1] = (uint64_t)g[14];
			code_fault.gpr[2] = (uint64_t)g[12];
			code_fault.gpr[3] = (uint64_t)g[11];
			code_fault.gpr[4] = (uint64_t)g[15];
			code_fault.gpr[5] = (uint64_t)g[10];
			code_fault.gpr[6] = (uint64_t)g[9];
			code_fault.gpr[7] = (uint64_t)g[8];
			for (i = 0; i < 8; i++)
				code_fault.gpr[8 + i] = (uint64_t)g[i];
			if (uc->uc_mcontext.fpregs) {
				for (i = 0; i < 16; i++) {
					uint64_t lo = 0, hi = 0;
					memcpy(&lo, &uc->uc_mcontext.fpregs->_xmm[i].element[0], 8);
					memcpy(&hi, &uc->uc_mcontext.fpregs->_xmm[i].element[2], 8);
					code_fault.vreg_lo[i] = lo;
					code_fault.vreg_hi[i] = hi;
				}
			}
			code_fault.valid = 1;
		}
#elif defined(__linux__) && defined(__aarch64__)
		{
			int i;
			pc = (uintptr_t)uc->uc_mcontext.pc;
			if (pc < (uintptr_t)cb || (size_t)(pc - (uintptr_t)cb) >= CODE_SIZE)
				return;
			code_fault.host_off = (uint32_t)(pc - (uintptr_t)cb);
			for (i = 0; i < 31; i++)
				code_fault.gpr[i] = (uint64_t)uc->uc_mcontext.regs[i];
			code_fault.valid = 1;
		}
#elif defined(__APPLE__) && defined(__x86_64__)
		if (!uc->uc_mcontext)
			return;
		pc = (uintptr_t)uc->uc_mcontext->__ss.__rip;
		if (pc < (uintptr_t)cb || (size_t)(pc - (uintptr_t)cb) >= CODE_SIZE)
			return;
		code_fault.host_off = (uint32_t)(pc - (uintptr_t)cb);
		code_fault.gpr[0] = (uint64_t)uc->uc_mcontext->__ss.__rax;
		code_fault.gpr[1] = (uint64_t)uc->uc_mcontext->__ss.__rcx;
		code_fault.gpr[2] = (uint64_t)uc->uc_mcontext->__ss.__rdx;
		code_fault.gpr[3] = (uint64_t)uc->uc_mcontext->__ss.__rbx;
		code_fault.gpr[4] = (uint64_t)uc->uc_mcontext->__ss.__rsp;
		code_fault.gpr[5] = (uint64_t)uc->uc_mcontext->__ss.__rbp;
		code_fault.gpr[6] = (uint64_t)uc->uc_mcontext->__ss.__rsi;
		code_fault.gpr[7] = (uint64_t)uc->uc_mcontext->__ss.__rdi;
		code_fault.gpr[8] = (uint64_t)uc->uc_mcontext->__ss.__r8;
		code_fault.gpr[9] = (uint64_t)uc->uc_mcontext->__ss.__r9;
		code_fault.gpr[10] = (uint64_t)uc->uc_mcontext->__ss.__r10;
		code_fault.gpr[11] = (uint64_t)uc->uc_mcontext->__ss.__r11;
		code_fault.gpr[12] = (uint64_t)uc->uc_mcontext->__ss.__r12;
		code_fault.gpr[13] = (uint64_t)uc->uc_mcontext->__ss.__r13;
		code_fault.gpr[14] = (uint64_t)uc->uc_mcontext->__ss.__r14;
		code_fault.gpr[15] = (uint64_t)uc->uc_mcontext->__ss.__r15;
		code_fault.valid = 1;
#elif defined(__APPLE__) && defined(__aarch64__)
		if (!uc->uc_mcontext)
			return;
		{
			int i;
			pc = (uintptr_t)uc->uc_mcontext->__ss.__pc;
			if (pc < (uintptr_t)cb || (size_t)(pc - (uintptr_t)cb) >= CODE_SIZE)
				return;
			code_fault.host_off = (uint32_t)(pc - (uintptr_t)cb);
			for (i = 0; i < 29; i++)
				code_fault.gpr[i] = (uint64_t)uc->uc_mcontext->__ss.__x[i];
			code_fault.gpr[29] = (uint64_t)uc->uc_mcontext->__ss.__fp;
			code_fault.gpr[30] = (uint64_t)uc->uc_mcontext->__ss.__lr;
			code_fault.valid = 1;
		}
#elif defined(__FreeBSD__) && defined(__x86_64__)
		pc = (uintptr_t)uc->uc_mcontext.mc_rip;
		if (pc < (uintptr_t)cb || (size_t)(pc - (uintptr_t)cb) >= CODE_SIZE)
			return;
		code_fault.host_off = (uint32_t)(pc - (uintptr_t)cb);
		code_fault.gpr[0] = (uint64_t)uc->uc_mcontext.mc_rax;
		code_fault.gpr[1] = (uint64_t)uc->uc_mcontext.mc_rcx;
		code_fault.gpr[2] = (uint64_t)uc->uc_mcontext.mc_rdx;
		code_fault.gpr[3] = (uint64_t)uc->uc_mcontext.mc_rbx;
		code_fault.gpr[4] = (uint64_t)uc->uc_mcontext.mc_rsp;
		code_fault.gpr[5] = (uint64_t)uc->uc_mcontext.mc_rbp;
		code_fault.gpr[6] = (uint64_t)uc->uc_mcontext.mc_rsi;
		code_fault.gpr[7] = (uint64_t)uc->uc_mcontext.mc_rdi;
		code_fault.gpr[8] = (uint64_t)uc->uc_mcontext.mc_r8;
		code_fault.gpr[9] = (uint64_t)uc->uc_mcontext.mc_r9;
		code_fault.gpr[10] = (uint64_t)uc->uc_mcontext.mc_r10;
		code_fault.gpr[11] = (uint64_t)uc->uc_mcontext.mc_r11;
		code_fault.gpr[12] = (uint64_t)uc->uc_mcontext.mc_r12;
		code_fault.gpr[13] = (uint64_t)uc->uc_mcontext.mc_r13;
		code_fault.gpr[14] = (uint64_t)uc->uc_mcontext.mc_r14;
		code_fault.gpr[15] = (uint64_t)uc->uc_mcontext.mc_r15;
		code_fault.valid = 1;
#elif defined(__FreeBSD__) && defined(__aarch64__)
		{
			int i;
			pc = (uintptr_t)uc->uc_mcontext.mc_gpregs.gp_elr;
			if (pc < (uintptr_t)cb || (size_t)(pc - (uintptr_t)cb) >= CODE_SIZE)
				return;
			code_fault.host_off = (uint32_t)(pc - (uintptr_t)cb);
			for (i = 0; i < 30; i++)
				code_fault.gpr[i] = (uint64_t)uc->uc_mcontext.mc_gpregs.gp_x[i];
			code_fault.gpr[30] = (uint64_t)uc->uc_mcontext.mc_gpregs.gp_lr;
			code_fault.valid = 1;
		}
#else
		(void)uc;
		(void)pc;
#endif
	}
#else
	(void)uc_raw;
#endif
}

static void code_chain_zero_total(void);

/* a block: uint32_t block(state *cpu, uint8_t *mem) -> instructions run;
 * the same for every guest, whose state type its Lisp declaration gives */
static uint32_t code_run(uint32_t entry, void *cpu, uint8_t *mem)
{
	uint32_t ran;
	uint32_t (*fn)(void *, uint8_t *);
	void *p = code_base + entry;
	memcpy(&fn, &p, sizeof fn);
	if (__atomic_load_n(&fastmem_enabled, __ATOMIC_ACQUIRE)) {
		volatile int prev_armed = fastmem_armed;
		sigjmp_buf prev_env;
		if (prev_armed)
			memcpy(&prev_env, &fastmem_env, sizeof prev_env);
		code_chain_zero_total();
		fastmem_armed = 1;
		code_inside++;
		if (sigsetjmp(fastmem_env, 0) != 0) { /* hot entry avoids rt_sigprocmask; cold bailout unblocks SIGSEGV/SIGBUS */
			fastmem_unblock_signals();
			code_inside--;
			fastmem_armed = prev_armed;
			if (prev_armed)
				memcpy(&fastmem_env, &prev_env, sizeof prev_env);
			return CODE_FULL;
		}
		ran = fn(cpu, mem);
		code_inside--;
		fastmem_armed = prev_armed;
		if (prev_armed)
			memcpy(&fastmem_env, &prev_env, sizeof prev_env);
		return ran;
	}
	code_inside++;
	ran = fn(cpu, mem);
	code_inside--;
	return ran;
}

uint32_t CTIL_N(host_code_run)(uint32_t entry, void *cpu)
{
	return code_run(entry, cpu, CTIL_N(mem));
}

/* a block with prefix exits (src/rec/block.lisp): uint32_t block(state *cpu, uint8_t *mem, uint32_t fit), FIT the
 * most instructions it may run -> those it ran */
uint32_t CTIL_N(host_code_run_upto)(uint32_t entry, void *cpu, uint32_t fit)
{
	uint32_t ran;
	uint32_t (*fn)(void *, uint8_t *, uint32_t);
	void *p = code_base + entry;
	memcpy(&fn, &p, sizeof fn);
	code_inside++;
	ran = fn(cpu, CTIL_N(mem), fit);
	code_inside--;
	return ran;
}

uint32_t CTIL_N(host_code_run_spu)(uint32_t entry, void *cpu)
{
	return CTIL_N(host_code_run)(entry, cpu);
}

/* the wide space's base for a block's membase (define-rec-wide-space, src/rec/space.lisp): a block reads the
 * space at [membase + address], so the space must be reserved and its pages the host's own (no 4 KiB
 * software page table of aliases, which only wmem_at reads, so its presence stops the run) */
static uint8_t *code_wide_base(const char *who)
{
#if CTIL_SOFT_ALIAS
	/* a block reads the base, not the table. A late stop for a wrong configuration: XSPE_SHM_ALIAS=OFF and
	 * XSPE_CODEMEM_ALIAS=OFF make no alias, and a thread already in a chain sees this only at its next entry */
	if (__atomic_load_n(&CTIL_N(wmem_soft), __ATOMIC_ACQUIRE) != NULL)
		CTIL_TRAP_HOST("recompiled code cannot read an aliased page of the wide space: build with -DXSPE_SHM_ALIAS=OFF "
			       "-DXSPE_CODEMEM_ALIAS=OFF", who);
#endif
	if (!wmem_reserved)
		CTIL_TRAP_HOST("a block of the wide space run before host_wmem_reserve", who);
	return CTIL_N(wmem);
}

uint32_t CTIL_N(host_code_run_wide)(uint32_t entry, void *cpu)
{
	return code_run(entry, cpu, code_wide_base("CTIL_N(host_code_run_wide)"));
}

/* the PS2 VU1's blocks (src/rec/ps2x86.lisp): its Lisp reference is its own, its blocks as any */
uint32_t CTIL_N(host_code_run_vu)(uint32_t entry, void *cpu)
{
	return CTIL_N(host_code_run)(entry, cpu);
}

/* the N64 RSP's blocks (src/rec/n64x86.lisp): its Lisp reference is its own, its blocks as any */
uint32_t CTIL_N(host_code_run_rsp)(uint32_t entry, void *cpu)
{
	return CTIL_N(host_code_run)(entry, cpu);
}

/* a grv graph's kernel (src/isel/grvx64.lisp): the code region is shared with the recompiler's blocks, so
 * a commit takes the translation lock; the kernel is uint32_t kernel(uint32_t *frame, const uint32_t *banks,
 * uint32_t resume), the System V ABI's (it keeps rbx, rbp, r12-r15 and writes no stack) */
uint32_t CTIL_N(host_code_commit_grv)(const uint8_t *buf, uint32_t len)
{
	uint32_t at;
	pthread_mutex_lock(&rec_lock);
	at = CTIL_N(host_code_commit)(buf, len);
	pthread_mutex_unlock(&rec_lock);
	return at;
}

/* the region's resets so far: grv's code in it is gone when this changes (src/present/swlanes.lisp) */
uint32_t CTIL_N(host_code_epoch_grv)(void) { return __atomic_load_n(&code_resets, __ATOMIC_ACQUIRE); }

uint32_t CTIL_N(host_code_run_grv)(uint32_t entry, uint32_t *frame, const uint32_t *banks, uint32_t resume)
{
	uint32_t (*fn)(uint32_t *, const uint32_t *, uint32_t);
	void *p = code_base + entry;
	memcpy(&fn, &p, sizeof fn);
	return fn(frame, banks, resume);
}

/* a compiled native kernel over a contiguous guest-memory span (src/lib/hosts.lisp):
 * void kernel(uint8_t *buf, uint32_t blocks, const uint8_t *rk, uint8_t *iv)
 * Aligned to 64-byte L1i cache-line boundaries (core:hot-section-placement). */
uint32_t CTIL_N(host_code_commit_kern)(const uint8_t *buf, uint32_t len)
{
	uint32_t at;
	pthread_mutex_lock(&rec_lock);
	at = host_code_commit_aligned(buf, len, 64);
	pthread_mutex_unlock(&rec_lock);
	return at;
}

uint32_t CTIL_N(host_code_epoch_kern)(void) { return __atomic_load_n(&code_resets, __ATOMIC_ACQUIRE); }

uint32_t CTIL_N(host_code_run_mem)(uint32_t entry, uint32_t ea, uint32_t blocks, const uint8_t *rk, uint8_t *iv)
{
	uint32_t bytes;
	uint8_t *p;
	if (!code_base || blocks == 0 || blocks > (UINT32_MAX >> 4))
		return 0;
	bytes = blocks << 4;
	if (bytes - 1u > CTIL_MEM_TOP || !CTIL_MEM_FITS(ea, bytes))
		return 0;
	p = CTIL_N(mem_span)(ea, bytes);
	if (!p)
		return 0;
	{
		void (*fn)(uint8_t *, uint32_t, const uint8_t *, uint8_t *);
		void *cp = code_base + entry;
		memcpy(&fn, &cp, sizeof fn);
		fn(p, blocks, rk, iv);
	}
	return 1;
}

uint32_t CTIL_N(host_code_run_wmem)(uint32_t entry, uint64_t ea, uint32_t blocks, const uint8_t *rk, uint8_t *iv)
{
	uint32_t bytes;
	uint8_t *p;
	if (!code_base || blocks == 0 || blocks > (UINT32_MAX >> 4))
		return 0;
	bytes = blocks << 4;
#if !CTIL_WMEM_NATIVE
	if (!wmem_ea_in_reserved(ea, bytes))
		return 0;
#endif
	p = CTIL_N(wmem_span)(ea, bytes);
	if (!CTIL_WMEM_SPAN_OK(p))
		return 0;
	{
		void (*fn)(uint8_t *, uint32_t, const uint8_t *, uint8_t *);
		void *cp = code_base + entry;
		memcpy(&fn, &cp, sizeof fn);
		fn(p, blocks, rk, iv);
	}
	return 1;
}

uint32_t CTIL_N(host_code_run_spans)(uint32_t entry, uint32_t src_ea, uint32_t src_len,
                                     uint32_t dst_ea, uint32_t dst_len,
                                     uint32_t aux_ea, uint32_t aux_len,
                                     const uint8_t *tbl, uint64_t *state)
{
	uint8_t *ps, *pd, *pa = NULL;
	if (!code_base || src_len == 0 || dst_len == 0)
		return 0;
	if (src_len - 1u > CTIL_MEM_TOP || !CTIL_MEM_FITS(src_ea, src_len))
		return 0;
	if (dst_len - 1u > CTIL_MEM_TOP || !CTIL_MEM_FITS(dst_ea, dst_len))
		return 0;
	ps = CTIL_N(mem_span)(src_ea, src_len);
	pd = CTIL_N(mem_span)(dst_ea, dst_len);
	if (!ps || !pd)
		return 0;
	if (aux_len != 0) {
		if (aux_len - 1u > CTIL_MEM_TOP || !CTIL_MEM_FITS(aux_ea, aux_len))
			return 0;
		pa = CTIL_N(mem_span)(aux_ea, aux_len);
		if (!pa)
			return 0;
	}
	{
		void (*fn)(const uint8_t *, uint8_t *, const uint8_t *, const uint8_t *, uint64_t *);
		void *cp = code_base + entry;
		memcpy(&fn, &cp, sizeof fn);
		fn(ps, pd, pa, tbl, state);
	}
	return 1;
}

/* ---- links between blocks (src/rec/hosts.lisp): a block's normal exit jumps through its cell
 * straight to the next block's entry when the cell names it, the guest's pc is the cell's and
 * what is left of the budget covers the block; the chain record keeps the instructions run so
 * far (each block's exit adds its own; the exit sequence adds them all to what it returns), the
 * budget left, and the cell of the exit that returned ---- */

#define CODE_LINKS (1u << 22) /* hosts.lisp's +code-links+ (64-bit: 2-way cells + local instances) */

struct code_link {
	uint64_t entry; /* the next block's entry (an address in the region), 0 for none */
	uint64_t pc;    /* its guest address */
	uint32_t len;   /* its guest instructions */
	uint32_t taken; /* global table: 1 when filled; local table: target block's pages p0 | (p1 << 8) */
	uint64_t epoch; /* a local table's: the instance's epoch it was filled in (src/rec/lcode.lisp) */
};
/* a block's cells, one per instance, are 32 bytes apart (emit.lisp, rec-emit-link) */
typedef char code_link_is_32_bytes[sizeof(struct code_link) == 32 ? 1 : -1];
static struct code_link *code_links_mem;
static struct code_link *code_links_get(void)
{
	struct code_link *t = __atomic_load_n(&code_links_mem, __ATOMIC_ACQUIRE);
	if (!t) {
		void *m = mmap(NULL, (size_t)CODE_LINKS * sizeof(struct code_link), PROT_READ | PROT_WRITE,
			MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
		if (m == MAP_FAILED)
			CTIL_TRAP_HOST("the code link table has no room (mmap)", "code_links_get");
		struct code_link *n = (struct code_link *)m;
		if (__atomic_compare_exchange_n(&code_links_mem, &t, n, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
			t = n;
		else
			munmap(m, (size_t)CODE_LINKS * sizeof(struct code_link));
	}
	return t;
}
#define code_links (code_links_get())
/* the host threads that ran blocks: with more than one, a filled cell names its block until it is emptied (a
 * thread could read an exit's new pc with its old entry); with one, an exit whose next pc varies is filled again
 * (code_link_lock: a thread counts itself under it, and a refill happens under it) */
static pthread_mutex_t code_link_lock = PTHREAD_MUTEX_INITIALIZER;
static uint32_t code_runners;
static __thread int code_runner;
/* each host thread's: its blocks get its address as their third argument */
#ifdef CTIL_HAVE_HOST_VAR_CODE_CHAIN
#define code_chain CTIL_N(code_chain)
typedef struct CTIL_N(code_chain_s) code_chain_t;
CTIL_CHAIN_LAYOUT(code_chain_t);
#else
typedef struct code_chain {
	uint32_t total, left;
	uint64_t last;   /* the address of the cell the run returned from, 0 for an early exit */
	uint32_t native; /* of the instructions run, those run natively */
	uint32_t pending_cell; /* the exit to fill at the next lookup (src/rec/ppcx86.lisp), CODE_FULL: none */
	uint64_t pending_pc;
	uint32_t pending_gen;
	uint32_t probed;   /* exits that went on through the table probe (at 36: src/rec/emitx86.lisp) */
	uint32_t inst;   /* a local table's run: its instance, whose cell of a block its exit takes (at 40) */
	uint32_t unused2;
	uint64_t stamps; /* &stamps[inst * 256]: the stamps of this instance's pages and images (at 48) */
} code_chain_t;
static __thread code_chain_t code_chain = {0, 0, 0, 0, CODE_FULL, 0, 0, 0, 0, 0, 0};
#endif

static void code_chain_zero_total(void)
{
	code_chain.total = 0;
}

uint64_t CTIL_N(host_code_link_at)(uint32_t cell)
{
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link_at)");
	return (uint64_t)(uintptr_t)&code_links[cell];
}

static void *code_link_jmps_alloc_unix(size_t bytes)
{
	void *m = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	return m == MAP_FAILED ? NULL : m;
}
#define CODE_LINK_JMPS_ALLOC(bytes)       code_link_jmps_alloc_unix(bytes)
#define CODE_LINK_JMPS_FREE(ptr, bytes)   munmap((ptr), (bytes))
#define CODE_LINK_JMPS_VIEW               code_view
#define CODE_LINK_JMPS_ICACHE_FLUSH(a, b) host_icache_flush((a), (b))
#define CODE_LINK_JMPS_LOAD(p)            REC_ATOMIC_LOAD((p), __ATOMIC_ACQUIRE)
#define CODE_LINK_JMPS_STORE(p, v)        REC_ATOMIC_STORE((p), (v), __ATOMIC_RELEASE)
#define CODE_LINK_JMPS_CAS(p, exp, des)   __atomic_compare_exchange_n((p), (exp), (des), 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)
#include "../common/code_link_jmp.h"

/* cell CELL names the block at ENTRY (CODE_FULL: none) for guest address PC, LEN instructions.
 * The exit reads the entry first: emptied, it goes first; filled, it goes last, after the pc and
 * length it vouches for. Once another host thread runs blocks (code_runners > 1), a filled cell
 * keeps its block until rec-reset, so the 0 -> 1 transition claims l->taken lock-free via CAS
 * without taking code_link_lock. */
void CTIL_N(host_code_link)(uint32_t cell, uint32_t entry, uint64_t pc, uint32_t len)
{
	struct code_link *l;
	uint64_t e;
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link)");
	l = &code_links[cell];
	if (entry == CODE_FULL) {
		/* unlink any direct jmp back to its inline miss stub before clearing the cell */
		code_link_unpatch_direct(cell);
		/* a new block's cell (the translation lock held): no thread reads it yet */
		REC_ATOMIC_STORE(&l->entry, 0, __ATOMIC_RELEASE);
		REC_ATOMIC_STORE(&l->pc, pc, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->len, len, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->taken, 0, __ATOMIC_RELEASE);
		return;
	}
	e = (uint64_t)(uintptr_t)(code_base + entry);
	if (REC_ATOMIC_LOAD(&l->entry, __ATOMIC_ACQUIRE) == e)
		return;
#if UINTPTR_MAX > 0xFFFFFFFFu
	if (REC_ATOMIC_LOAD(&code_runners, __ATOMIC_ACQUIRE) > 1) {
		uint32_t expected = 0;
		if (REC_ATOMIC_LOAD(&l->taken, __ATOMIC_ACQUIRE))
			return;
		if (!__atomic_compare_exchange_n(&l->taken, &expected, 1u, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
			return;
		REC_ATOMIC_STORE(&l->pc, pc, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->len, len, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->entry, e, __ATOMIC_RELEASE);
		code_link_patch_direct(cell, entry, len);
		return;
	}
#endif
	if (REC_ATOMIC_LOAD(&l->taken, __ATOMIC_ACQUIRE) && REC_ATOMIC_LOAD(&code_runners, __ATOMIC_ACQUIRE) > 1)
		return;
	pthread_mutex_lock(&code_link_lock);
#if UINTPTR_MAX > 0xFFFFFFFFu
	if (code_runners > 1) {
		uint32_t expected = 0;
		pthread_mutex_unlock(&code_link_lock);
		if (!__atomic_compare_exchange_n(&l->taken, &expected, 1u, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
			return;
		REC_ATOMIC_STORE(&l->pc, pc, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->len, len, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->entry, e, __ATOMIC_RELEASE);
		code_link_patch_direct(cell, entry, len);
		return;
	}
#endif
	if (!(l->taken && code_runners > 1)) {
		REC_ATOMIC_STORE(&l->taken, 1, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->pc, pc, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->len, len, __ATOMIC_RELAXED);
		REC_ATOMIC_STORE(&l->entry, e, __ATOMIC_RELEASE);
		code_link_patch_direct(cell, entry, len);
	}
	pthread_mutex_unlock(&code_link_lock);
}

/* of the first N cells, those that name a block at a guest address in [LO, HI) emptied -> how many (no other
 * thread runs blocks meanwhile: rec-drop-stale) */
uint32_t CTIL_N(host_code_unlink)(uint64_t lo, uint64_t hi, uint32_t n)
{
	uint32_t c, k = 0;
	CTIL_CHECK(n <= CODE_LINKS, "link cells out of range", "CTIL_N(host_code_unlink)");
	for (c = 0; c < n; c++)
		if (code_links[c].entry && code_links[c].pc >= lo && code_links[c].pc < hi) {
			CTIL_N(host_code_link)(c, CODE_FULL, 0, 0);
			k++;
		}
	return k;
}

#ifndef CTIL_HOST_BODY_HOST_REC_PENDING_SET
void CTIL_N(host_rec_pending_set)(uint32_t cell, uint64_t pc, uint32_t gen)
{
	code_chain.pending_cell = cell;
	code_chain.pending_pc = pc;
	code_chain.pending_gen = gen;
}
#endif
#ifndef CTIL_HOST_BODY_HOST_REC_PENDING_CELL
uint32_t CTIL_N(host_rec_pending_cell)(void) { return code_chain.pending_cell; }
#endif
#ifndef CTIL_HOST_BODY_HOST_REC_PENDING_PC
uint64_t CTIL_N(host_rec_pending_pc)(void) { return code_chain.pending_pc; }
#endif
#ifndef CTIL_HOST_BODY_HOST_REC_PENDING_GEN
uint32_t CTIL_N(host_rec_pending_gen)(void) { return code_chain.pending_gen; }
#endif

static CTIL_COLD_FN void code_runner_register(void)
{
	pthread_mutex_lock(&code_link_lock);
	REC_ATOMIC_STORE(&code_runners, code_runners + 1, __ATOMIC_RELEASE);
	pthread_mutex_unlock(&code_link_lock);
	code_runner = 1;
}

static __attribute__((noinline)) uint32_t code_run_chain_fastmem(uint32_t (*fn)(void *, uint8_t *, void *), void *cpu, uint8_t *mem)
{
	volatile int prev_armed = fastmem_armed;
	sigjmp_buf prev_env;
	uint32_t ran;
	if (prev_armed)
		memcpy(&prev_env, &fastmem_env, sizeof prev_env);
	fastmem_armed = 1;
	code_inside++;
	if (sigsetjmp(fastmem_env, 0) != 0) { /* hot entry avoids rt_sigprocmask; cold bailout unblocks SIGSEGV/SIGBUS */
		fastmem_unblock_signals();
		code_inside--;
		fastmem_armed = prev_armed;
		if (prev_armed)
			memcpy(&fastmem_env, &prev_env, sizeof prev_env);
		return CODE_FULL;
	}
	ran = fn(cpu, mem, &code_chain);
	code_inside--;
	fastmem_armed = prev_armed;
	if (prev_armed)
		memcpy(&fastmem_env, &prev_env, sizeof prev_env);
	return ran;
}

/* the block at ENTRY and the blocks its exits link to, within LEFT instructions, MEM their membase -> those run */
static uint32_t code_run_chain(uint32_t entry, void *cpu, uint32_t left, uint8_t *mem)
{
	uint32_t ran;
	uint32_t (*fn)(void *, uint8_t *, void *);
	void *p = code_base + entry;
	if (__builtin_expect(!code_runner, 0))
		code_runner_register();
	code_chain.total = 0;
	code_chain.left = left;
	code_chain.last = 0;
	code_chain.native = 0;
	code_chain.probed = 0;
	memcpy(&fn, &p, sizeof fn);
	if (__builtin_expect(__atomic_load_n(&fastmem_enabled, __ATOMIC_ACQUIRE) != 0, 0))
		return code_run_chain_fastmem(fn, cpu, mem);
	code_inside++;
	ran = fn(cpu, mem, &code_chain);
	code_inside--;
	return ran;
}

uint32_t CTIL_N(host_code_run_chain)(uint32_t entry, void *cpu, uint32_t left)
{
	return code_run_chain(entry, cpu, left, CTIL_N(mem));
}

uint32_t CTIL_N(host_code_run_chain_wide)(uint32_t entry, void *cpu, uint32_t left)
{
	return code_run_chain(entry, cpu, left, code_wide_base("CTIL_N(host_code_run_chain_wide)"));
}

/* a local table's run (src/rec/spux86.lisp): the instance it runs and the stamps of its pages and images */
void CTIL_N(host_code_chain_ctx)(uint32_t inst, const uint64_t *stamps)
{
	code_chain.inst = inst;
	code_chain.stamps = (uint64_t)(uintptr_t)(stamps + (size_t)inst * 256);
}

/* cell CELL of a local table's block names the block at ENTRY for address PC, LEN instructions,
 * filled in EPOCH on code pages PAGES (p0 | (p1 << 8)). The cell is one instance's, and only the
 * host thread that runs that instance reads or fills it, so it is filled again whenever it changes
 * (no code_runners rule); the entry goes last, after what it vouches for */
void CTIL_N(host_code_link_own)(uint32_t cell, uint32_t entry, uint64_t pc, uint32_t len, uint64_t epoch, uint32_t pages)
{
	struct code_link *l;
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link_own)");
	l = &code_links[cell];
	REC_ATOMIC_STORE(&l->entry, 0, __ATOMIC_RELEASE);
	REC_ATOMIC_STORE(&l->epoch, epoch, __ATOMIC_RELAXED);
	REC_ATOMIC_STORE(&l->taken, pages, __ATOMIC_RELAXED);
	REC_ATOMIC_STORE(&l->pc, pc, __ATOMIC_RELAXED);
	REC_ATOMIC_STORE(&l->len, len, __ATOMIC_RELAXED);
	if (entry != CODE_FULL)
		REC_ATOMIC_STORE(&l->entry, (uint64_t)(uintptr_t)(code_base + entry), __ATOMIC_RELEASE);
}

uint32_t CTIL_N(host_code_run_chain_spu)(uint32_t entry, void *cpu, uint32_t left)
{
	return CTIL_N(host_code_run_chain)(entry, cpu, left);
}

/* of the instructions the last run ran, those its blocks ran natively */
/* of the exits the last run went through, those the table probe took (src/rec/hosts.lisp) */
#ifndef CTIL_HOST_BODY_HOST_CODE_CHAIN_PROBED
uint32_t CTIL_N(host_code_chain_probed)(void) { return code_chain.probed; }
#endif
/* the reference's mark of a cell whose exit probes: nothing to keep here */
#ifndef CTIL_HOST_BODY_HOST_CODE_LINK_PROBE_SET
void CTIL_N(host_code_link_probe_set)(uint32_t cell, uint8_t v)
{
	(void)cell;
	(void)v;
}
#endif

#ifndef CTIL_HOST_BODY_HOST_CODE_CHAIN_NATIVE
uint32_t CTIL_N(host_code_chain_native)(void) { return code_chain.native; }
#endif

/* the cell of the exit the last run returned from, or CODE_FULL when it left early */
uint32_t CTIL_N(host_code_last_cell)(void)
{
	return code_chain.last ? (uint32_t)((struct code_link *)(uintptr_t)code_chain.last - code_links) : CODE_FULL;
}

/* ---- dumping RSX programs (src/sys/ps3/present.lisp): <--dump-programs>/vp-NNNN.txt, fp-NNNN.txt ---- */

static FILE *dump_file;
static unsigned dump_words, dump_count[4];

/* --gpu-record FILE: every GPU port word as a Lisp form (w PORT WORD) */
static FILE *gpu_record;
static int gpu_record_state;            /* 0 not yet opened, 1 open, 2 off */

void CTIL_N(host_ps1_gpu_record)(uint32_t port, uint32_t w)
{
	if (gpu_record_state == 0) {
		const char *path = CTIL_N(setting)("PS1_GPU_RECORD");
		gpu_record = path && *path ? setting_file("PS1_GPU_RECORD", path, "w", "the GPU's words are not recorded") : NULL;
		gpu_record_state = gpu_record ? 1 : 2;
	}
	if (gpu_record_state == 1) {
		fprintf(gpu_record, "(w %u %u)\n", (unsigned)port, (unsigned)w);
		if (port == 2)
			fflush(gpu_record);
	}
}

/* --serial FILE (the Game Boy's): each byte its link port sends */
void CTIL_N(host_gb_serial_out)(uint32_t b)
{
	static FILE *out;
	static int state;               /* 0 not yet opened, 1 open, 2 off */
	if (state == 0) {
		const char *path = CTIL_N(setting)("GB_SERIAL_OUT");
		out = path && *path ? setting_file("GB_SERIAL_OUT", path, "wb", "the link port's bytes are not written") : NULL;
		state = out ? 1 : 2;
	}
	if (state == 1) {
		putc((int)(b & 0xFF), out);
		fflush(out);
	}
}

static FILE *rdp_record;
static int rdp_record_state;            /* 0 not yet opened, 1 open, 2 off */
static uint32_t rdp_record_from, rdp_record_to;

/* the N64 RDP's lists for a replay (src/sys/n64/dp.lisp): --rdp-record FILE,
   --rdp-frames A-B the frames recorded (default 0-0) */
static void rdp_record_open(void)
{
	const char *path = CTIL_N(setting)("N64_RDP_RECORD");
	const char *frames = CTIL_N(setting)("N64_RDP_FRAMES");
	unsigned long from = 0, to = 0;
	if (frames && *frames) {
		int n = sscanf(frames, "%lu-%lu", &from, &to);
		if (n < 1) {
			from = to = 0;
			fprintf(stderr, CTIL_NAME ": %s %s is not A-B or A (frame numbers): the frames recorded are 0-0\n",
				CTIL_N(setting_said)("N64_RDP_FRAMES"), frames);
		} else if (n < 2)
			to = from;
	}
	rdp_record_from = (uint32_t)from;
	rdp_record_to = (uint32_t)to;
	rdp_record = path && *path ? setting_file("N64_RDP_RECORD", path, "w", "the RDP's lists are not recorded") : NULL;
	rdp_record_state = rdp_record ? 1 : 2;
}

uint32_t CTIL_N(host_n64_rdp_recorded)(uint32_t frame)
{
	if (rdp_record_state == 0)
		rdp_record_open();
	return rdp_record_state == 1 && frame >= rdp_record_from && frame <= rdp_record_to;
}

void CTIL_N(host_n64_rdp_record)(uint32_t kind, uint32_t a, uint32_t b)
{
	if (rdp_record_state == 0)
		rdp_record_open();
	if (rdp_record_state != 1)
		return;
	fprintf(rdp_record, "(r %u %u %u)\n", (unsigned)kind, (unsigned)a, (unsigned)b);
	if (kind == 3 || kind == 5)
		fflush(rdp_record);
}

int32_t CTIL_N(host_rsx_dump_open)(uint32_t kind, uint64_t id)
{
	const char *dir = CTIL_N(setting)("RSX_DUMP");
	char path[4096];
	if (!dir || !*dir)
		return -1;
	if (kind == 2 || kind > 3)
		return 0;
	mkdir(dir, 0777);
	snprintf(path, sizeof path, "%s/%s-%04u.txt", dir, kind == 3 ? "tx" : kind ? "fp" : "vp", dump_count[kind]++);
	dump_file = fopen(path, "w");
	if (!dump_file)
		return -1;
	if (kind == 3)
		fprintf(dump_file, "tx unit %u address %08" PRIX64 "\n", (unsigned)(id >> 32), id & 0xFFFFFFFFu);
	else if (kind)
		fprintf(dump_file, "fp address %08" PRIX64 "\n", id);
	else
		fprintf(dump_file, "vp id %016" PRIX64 " start %u uploads %u\n", id, (unsigned)(id & 0xFFFF),
			(unsigned)(id >> 16));
	dump_words = 0;
	return 0;
}

void CTIL_N(host_rsx_dump_word)(uint32_t w)
{
	if (dump_file)
		fprintf(dump_file, "%08" PRIX32 "%c", w, ++dump_words % 4 ? ' ' : '\n');
}

void CTIL_N(host_rsx_dump_close)(void)
{
	if (dump_file)
		fclose(dump_file);
	dump_file = NULL;
}

/* ---- an emulator binary's host interfaces (src/run/hosts.lisp) ---- */

static int exit_status;

int32_t CTIL_N(host_arg_byte)(uint32_t i, uint32_t k)
{
	const char *a;
	if ((int64_t)i + 1 >= CTIL_N(argc))
		return -2;
	a = CTIL_N(argv)[i + 1];
	return k < strlen(a) ? (int32_t)ctil_host_to_guest_byte((uint8_t)a[k]) : -1;
}

/* the file named by argument I read into BUF, at most MAX bytes (--explore FILE, src/run/explore.lisp) ->
 * its length; -1 when it cannot be read, -2 when it is longer than MAX */
int32_t CTIL_N(host_arg_file_read)(uint32_t i, uint8_t *buf, uint32_t max)
{
	FILE *f;
	size_t n;
	if ((int64_t)i + 1 >= CTIL_N(argc))
		return -1;
	f = fopen(CTIL_N(argv)[i + 1], "rb");
	if (!f)
		return -1;
	n = fread(buf, 1, max, f);
	if (ferror(f) || (n == max && fgetc(f) != EOF)) {
		int longer = !ferror(f);
		fclose(f);
		return longer ? -2 : -1;
	}
	fclose(f);
	return (int32_t)n;
}

/* the settings the run was given (setting.h): host_setting_given and host_setting_byte read them */
#include "../common/setstore.h"

/* the setting NAME becomes VALUE, OPTION's (NULL: the run's): the store alone, which every resolute on unix reads */
static int32_t setting_keep(const char *name, const char *option, const char *value)
{
	return CTIL_N(setting_put)(name, option, value) != 0 ? -1 : 0;
}

/* the setting NAME becomes command-line argument I, the value of the option before it */
int32_t CTIL_N(host_arg_setting)(const char *name, uint32_t i)
{
	char kname[SETTING_NAME_MAX];
	if ((int64_t)i + 1 >= CTIL_N(argc))
		return -1;
	return setting_keep(ctil_kit_name(name, kname, sizeof kname), CTIL_N(argv)[i], CTIL_N(argv)[i + 1]);
}

void CTIL_N(host_write_char)(uint32_t c)
{
	int hc = (int)ctil_guest_to_host_byte((uint8_t)c);
	putc(hc, CONSOLE);
	console_ends(hc);
}

/* an error's text follows what stdout holds, so that a terminal and a file that takes both show it last */
void CTIL_N(host_console_error)(uint8_t on)
{
	fflush(console_error ? stderr : stdout);
	console_error = on != 0;
}

/* the console text that follows goes to the file the setting NAME gives (ON 1), or to the run's again (ON 0) -> 1 when
 * it goes to the file. The first time empties the file, the next ones add to it */
uint8_t CTIL_N(host_console_file)(const char *name, uint8_t on)
{
	static int made;
	char kname[SETTING_NAME_MAX];
	const char *path;
	name = ctil_kit_name(name, kname, sizeof kname);
	path = on ? CTIL_N(setting)(name) : NULL;
	if (console_file)
		fclose(console_file);
	console_file = path && *path ? setting_file(name, path, made ? "a" : "w", "it is not written") : NULL;
	made |= console_file != NULL;
	return console_file != NULL;
}

/* the fresh directory host_setting_fresh_dir made, removed with what is in it at exit */
static char fresh_dir[512];

static int fresh_remove_one(const char *path, const struct stat *st, int flag, struct FTW *ftw)
{
	(void)st; (void)flag; (void)ftw;
	remove(path);
	return 0;
}

static void fresh_remove(void)
{
	if (fresh_dir[0])
		nftw(fresh_dir, fresh_remove_one, 16, FTW_DEPTH | FTW_PHYS);
}

int32_t CTIL_N(host_setting_fresh_dir)(const char *name)
{
	char kname[SETTING_NAME_MAX];
	const char *tmp = getenv("TMPDIR");
	if (fresh_dir[0])
		return -1;
	snprintf(fresh_dir, sizeof fresh_dir, "%s/%s-fs-XXXXXX", tmp && *tmp ? tmp : "/tmp", CTIL_NAME);
	if (!mkdtemp(fresh_dir)) {
		fresh_dir[0] = 0;
		return -1;
	}
	atexit(fresh_remove);
	return setting_keep(ctil_kit_name(name, kname, sizeof kname), NULL, fresh_dir);
}

int32_t CTIL_N(host_setting_set)(const char *name, uint32_t ea, uint32_t len)
{
	char kname[SETTING_NAME_MAX], val[4096];
	if (!guest_string(ea, len, val, sizeof val))
		return -1;
	return setting_keep(ctil_kit_name(name, kname, sizeof kname), NULL, val);
}

uint64_t CTIL_N(host_real_usec)(void)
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

void CTIL_N(host_sleep_usec)(uint64_t us)
{
	struct timespec ts;
	fflush(stdout);
	ts.tv_sec = (time_t)(us / 1000000u);
	ts.tv_nsec = (long)(us % 1000000u) * 1000;
	nanosleep(&ts, NULL);
}

void CTIL_N(host_exit_status)(int32_t status) { exit_status = status; }

void CTIL_N(host_mem_alias)(uint64_t ea)
{
	fprintf(stderr, CTIL_NAME ": guest address %016llx: its bits 59:28 are dropped by the {4:28} host map\n",
	        (unsigned long long)ea);
	abort();
}

/* SIGTERM and SIGINT ask the run to stop (host_stop_requested), whatever
   SDL does with them (its handlers only queue an event, which nobody reads
   while the guest does not flip). If the run has not ended STOP_GRACE
   seconds later, the binary ends anyway, and a second signal ends it at once.
   One within STOP_SAME_MS of the first is the same request: coreutils'
   timeout signals the program, then its process group. */
#define STOP_GRACE 5
#define STOP_SAME_MS 200
#define STOP_STR(x) #x
#define STOP_XSTR(x) STOP_STR(x)
#ifdef CTIL_HAVE_HOST_VAR_STOP_SIGNAL
#define stop_signal CTIL_N(stop_signal)
#else
static volatile sig_atomic_t stop_signal;
#endif

/* CTIL_NO_MAIN: a resolute linked into a program that has its own main (the ahead-of-time runtime's library,
 * tools/cbcaot) leaves out main and the stop signals' handlers it sets. CTIL_NO_STOP_GRACE: a main whose entry
 * never asks host_stop_requested (a C program built ahead of time, tools/cbcaot's runtime) sets none either, so
 * that the signals end it at once, as they end the same program built by a C compiler */
#if !defined(CTIL_NO_MAIN) && !defined(CTIL_NO_STOP_GRACE)
static volatile sig_atomic_t stop_ms;   /* the first signal's monotonic clock in ms, its low 31 bits */

static void stop_late(int s)
{
	static const char m[] = CTIL_NAME ": still running " STOP_XSTR(STOP_GRACE) " s after the stop signal: ended\n";
	ssize_t r;
	(void)s;
	r = write(2, m, sizeof m - 1);
	(void)r;
	_exit(128 + stop_signal);
}

/* V in decimal, written back from END (async-signal-safe) -> its first character */
static char *stop_dec(char *end, uint32_t v)
{
	do
		*--end = (char)('0' + v % 10);
	while (v /= 10);
	return end;
}

static void stop_asked(int s)
{
	static const char m1[] = CTIL_NAME ": a second stop signal (", m2[] = "), ", m3[] = " ms after the first: ended at once\n";
	struct timespec t;
	uint32_t now, gap;
	char sig[12], ms[12];
	char *a, *b;
	ssize_t r;
	clock_gettime(CLOCK_MONOTONIC, &t);
	now = (uint32_t)(((uint64_t)t.tv_sec * 1000u + (uint64_t)t.tv_nsec / 1000000u) & 0x7FFFFFFFu);
	if (!__atomic_load_n(&stop_signal, __ATOMIC_ACQUIRE)) {
		__atomic_store_n(&stop_ms, (sig_atomic_t)now, __ATOMIC_RELAXED);
		__atomic_store_n(&stop_signal, s, __ATOMIC_RELEASE);
		alarm(STOP_GRACE);
		return;
	}
	gap = (now - (uint32_t)__atomic_load_n(&stop_ms, __ATOMIC_RELAXED)) & 0x7FFFFFFFu;
	if (gap < STOP_SAME_MS)
		return;
	a = stop_dec(sig + sizeof sig, (uint32_t)s);
	b = stop_dec(ms + sizeof ms, gap);
	r = write(2, m1, sizeof m1 - 1);
	r = write(2, a, (size_t)(sig + sizeof sig - a));
	r = write(2, m2, sizeof m2 - 1);
	r = write(2, b, (size_t)(ms + sizeof ms - b));
	r = write(2, m3, sizeof m3 - 1);
	(void)r;
	_exit(128 + s);
}

static void stop_handlers(void)
{
	struct sigaction sa;
	memset(&sa, 0, sizeof sa);
	sigemptyset(&sa.sa_mask);
	sa.sa_handler = stop_late;
	sigaction(SIGALRM, &sa, NULL);
	sa.sa_handler = stop_asked;
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);
}
#endif

#ifndef CTIL_HOST_BODY_HOST_STOP_REQUESTED
int32_t CTIL_N(host_stop_requested)(void) { return stop_signal; }
#endif

/* the entry the description defines with (define-entry ... "main" ...) */
void CTIL_N(main)(void);

#ifndef CTIL_NO_MAIN
int main(int argc, char **argv)
{
	if (mem_map(0) != 0) {
		perror(CTIL_NAME ": mmap of guest memory");
		return 1;
	}
	CTIL_N(argc) = argc;
	CTIL_N(argv) = argv;
#if defined(__linux__)
	/* A timed wait of a Linux thread may end its timer slack late, 50 us unless set, and a guest asks for
	   its sleeps to the microsecond (a guest's nanosleep ended 58 us late, 9 on the console). 1 ns is the
	   least there is (0 asks for the default again); the threads started from here on inherit it. */
	prctl(PR_SET_TIMERSLACK, 1UL, 0UL, 0UL, 0UL);
#endif
#ifndef CTIL_NO_STOP_GRACE
	stop_handlers();
#endif
	CTIL_N(main)();
	fflush(stdout);
	return exit_status;
}
#endif

/* ---- the wide space (src/core/mem.lisp) ---- */

uint8_t *CTIL_N(wmem);
uint64_t CTIL_N(wmem_mask) = UINT64_MAX;
static int wmem_native_used; /* CTIL_WMEM_NATIVE: host_wmem_reserve was called */

/* the guest's address space of 2^BITS bytes, which the host did not give: what it was, and the most the host does give */
static void wmem_refused(uint8_t bits)
{
	const char *why = strerror(errno);
	unsigned n = bits < sizeof(size_t) * 8 ? bits : (unsigned)sizeof(size_t) * 8;
	while (--n > 20) {
		size_t size = ((size_t)1 << n) + 4096;
		void *m = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
		if (m != MAP_FAILED) {
			munmap(m, size);
			break;
		}
	}
	fflush(stdout);
	fprintf(stderr,
		CTIL_NAME ": the guest's address space takes %u bits (%g GiB) in one piece, and this host refused it (%s); "
			  "the most it gives is %u bits (%g GiB)\n",
		bits, (double)((uint64_t)1 << bits) / (1 << 30), why, n, (double)((uint64_t)1 << n) / (1 << 30));
	CTIL_TRAP_HOST("no room for the guest's address space: a build with a smaller one takes less (XSPE_GUEST_SPACE_BITS, "
		       "cmake/guestspace.cmake)",
		       "CTIL_N(host_wmem_reserve)");
}

uint8_t CTIL_N(host_wmem_is_identity)(void)
{
	return wmem_identity;
}

uint8_t CTIL_N(host_mem_is_identity)(void)
{
	return 0;
}

void CTIL_N(host_wmem_reserve)(uint8_t bits)
{
	void *m;
#if CTIL_WMEM_NATIVE
	/* the host's own memory whole: nothing to reserve */
	if (bits == 64) {
		wmem_native_used = 1;
		return;
	}
	CTIL_TRAP_HOST("a wide space narrower than 64 bits in the native memory mode, whose space is the host's whole",
		     "CTIL_N(host_wmem_reserve)");
#endif
	if (wmem_reserved) {
#ifdef CTIL_MEM_IN_WMEM
		/* mapped at the start (mem_map): the description's space is the build's */
		if (bits != CTIL_MEM_IN_WMEM)
			CTIL_TRAP_HOST("a wide space of other bits than the build's (CTIL_MEM_IN_WMEM)", "CTIL_N(host_wmem_reserve)");
#endif
		return;
	}
	if (bits >= 64)
		CTIL_TRAP_HOST("wide guest space is too large", "CTIL_N(host_wmem_reserve)");
	wmem_size = (uint64_t)1 << bits;
	CTIL_N(wmem_mask) = wmem_size - 1u;
	{
		long pg = sysconf(_SC_PAGESIZE);
		uint64_t host_page = pg > 0 ? (uint64_t)pg : 4096u;
#if defined(CTIL_WMEM_IDENTITY_LO) && defined(CTIL_WMEM_IDENTITY_HI)
		{
			uint64_t id_lo = (uint64_t)(CTIL_WMEM_IDENTITY_LO);
			uint64_t id_hi = (uint64_t)(CTIL_WMEM_IDENTITY_HI);
			if (id_lo >= 0x10000u && id_hi > id_lo && id_hi <= wmem_size &&
			    (id_lo & (host_page - 1u)) == 0 && (id_hi & (host_page - 1u)) == 0) {
				uint64_t usable = id_hi - id_lo;
				size_t req = (size_t)(usable + host_page);
				int flags = MAP_PRIVATE | MAP_ANON | MAP_NORESERVE;
#ifdef MAP_FIXED_NOREPLACE
				flags |= MAP_FIXED_NOREPLACE;
#endif
				m = mmap((void *)(uintptr_t)id_lo, req, PROT_READ | PROT_WRITE, flags, -1, 0);
				if (m == (void *)(uintptr_t)id_lo) {
					wmem_reserved = 1;
					wmem_identity = 1;
					wmem_res_base = (uint8_t *)m;
					wmem_usable_bytes = usable;
					wmem_res_bytes = (uint64_t)req;
					CTIL_N(wmem) = NULL;
					return;
				}
				if (m != MAP_FAILED)
					munmap(m, req);
			}
		}
#endif
		/* the space and a host guard page past it, no memory until a page is touched */
		m = mmap(NULL, (size_t)(wmem_size + host_page), PROT_READ | PROT_WRITE,
			 MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
		if (m == MAP_FAILED)
			wmem_refused(bits);
		wmem_reserved = 1;
		wmem_identity = 0;
		wmem_res_base = (uint8_t *)m;
		wmem_usable_bytes = wmem_size;
		wmem_res_bytes = wmem_size + host_page;
		CTIL_N(wmem) = m;
	}
}

/* ---- the pages of guest memory that were written (src/core/gfx/memwritten.lisp, HOST-MEM-WRITTEN) ----
 * One table for all who ask, under its lock. Memory that is mapped twice is marked where the second mapping is made,
 * before or after the watch is opened: a store through one mapping is not told of the other. */
static struct page_watch mem_watch;
static pthread_mutex_t mem_watch_lock = PTHREAD_MUTEX_INITIALIZER;
static int mem_watch_works; /* 0: not tried yet, 1: the host tells, -1: it does not */

/* the table, made at its first use -> 0 or -1. Under mem_watch_lock */
static int mem_watch_table(void)
{
#if UINTPTR_MAX > 0xFFFFFFFFu && !defined(CTIL_MEM_PLACE)
	return page_watch_table(&mem_watch, CTIL_MEM_PTR(0), CTIL_MEM_SIZE, (uint64_t)sysconf(_SC_PAGESIZE));
#else
	return -1; /* the layouts of a 32-bit host: not one mapping */
#endif
}

/* the system call C is to write the BYTES at AT, a place in guest memory or anywhere else, until page_watch_done */
static void mem_watch_let(struct page_watch_call *c, const void *at, uint64_t bytes)
{
	page_watch_let(&mem_watch, c, at, bytes);
}

/* other memory is mapped at AT now */
static void mem_watch_mapped(const void *at, uint64_t bytes)
{
	uint64_t off = (uint64_t)((uintptr_t)at - (uintptr_t)CTIL_MEM_PTR(0));
	if (PAGE_WATCH_LOAD(&mem_watch.shut) && (uintptr_t)at >= (uintptr_t)CTIL_MEM_PTR(0) && off < CTIL_MEM_SIZE)
		page_watch_note(&mem_watch, off, bytes > CTIL_MEM_SIZE - off ? CTIL_MEM_SIZE - off : bytes);
}

/* the SIZE bytes at EA are mapped at a second place too (ON), or no longer */
static void mem_watch_twice(uint32_t ea, uint32_t size, int on)
{
	pthread_mutex_lock(&mem_watch_lock);
	if ((mem_watch.gen || (on && mem_watch_works >= 0)) && mem_watch_table() == 0)
		page_watch_twice(&mem_watch, ea, size, on);
	pthread_mutex_unlock(&mem_watch_lock);
}

/* once, at the first question about memory that is mapped twice (its pages alone hold PAGE_WATCH_UNKNOWN). A program that
 * maps memory twice and never asks which pages were written loses nothing by it, and is told nothing. Under mem_watch_lock */
static int mem_watch_said_twice;
static void mem_watch_say_twice(uint32_t ea, uint32_t bytes)
{
	uint64_t first, last;
	if (mem_watch_said_twice || !page_watch_span(&mem_watch, ea, bytes, &first, &last))
		return;
	while (first <= last && mem_watch.gen[first] != PAGE_WATCH_UNKNOWN)
		first++;
	if (first > last)
		return;
	PAGE_WATCH_STORE(&mem_watch_said_twice, 1);
	fprintf(stderr, CTIL_NAME ": guest memory that is mapped twice is taken as written at each look (the first asked about: "
		"%08x, %x bytes)\n", ea, bytes);
}

#ifdef CTIL_MEM_IN_WMEM
/* the flat memory is the wide space's first 4 GiB: the part of a wide alias that lies in it */
static void mem_watch_wide_twice(uint64_t pa, uint64_t size, int on)
{
	if (pa < CTIL_MEM_SIZE && size)
		mem_watch_twice((uint32_t)pa, (uint32_t)(size > CTIL_MEM_TOP - pa ? CTIL_MEM_TOP - pa : size), on);
}
#else
#define mem_watch_wide_twice(pa, size, on) ((void)0)
#endif

/* under mem_watch_lock */
static int mem_watch_ready(void)
{
	if (mem_watch_works == 0) {
		const char *why = mem_watch_table() == 0 ? page_watch_open(&mem_watch, guard_install() == 0)
							 : "it is not one mapping of a 64-bit host";
		mem_watch_works = why ? -1 : 1;
		if (why)
			fprintf(stderr, CTIL_NAME ": guest memory's written pages: not known, all count as written: %s\n", why);
		else
			fprintf(stderr, CTIL_NAME ": guest memory's written pages: %s first, %s (ns: a question %u, a look at shut "
				"pages %u, shutting a page %u, the fault of a store to it %u, reading it %u)\n",
				mem_watch.form == PAGE_WATCH_ASKS ? "the kernel is asked" : "a store's fault tells",
				mem_watch.uffd >= 0 && mem_watch.trap >= 0 ? "and what costs less from then on" : "the one form this host has" PAGE_WATCH_ALSO,
				(unsigned)mem_watch.ns_ask, (unsigned)mem_watch.ns_look, (unsigned)mem_watch.ns_shut,
				(unsigned)mem_watch.ns_fault, (unsigned)mem_watch.ns_read);
	}
	return mem_watch_works > 0;
}

uint32_t CTIL_N(host_mem_written_known)(void)
{
	int r;
	pthread_mutex_lock(&mem_watch_lock);
	r = mem_watch_ready();
	pthread_mutex_unlock(&mem_watch_lock);
	return r ? 1u : 0u;
}

uint64_t CTIL_N(host_mem_written)(uint32_t ea, uint32_t bytes, uint32_t point)
{
	uint64_t gen = PAGE_WATCH_UNKNOWN, was, first, last;
	/* pages that are shut: a look, and no lock (but for the one line that mem_watch_say_twice has to say) */
	if (PAGE_WATCH_LOAD(&mem_watch.form) == PAGE_WATCH_FAULTS && PAGE_WATCH_LOAD(&mem_watch.wish) == PAGE_WATCH_NONE &&
	    page_watch_span(&mem_watch, ea, bytes, &first, &last)) {
		gen = page_watch_look(&mem_watch, first, last);
		if (gen != PAGE_WATCH_UNKNOWN || PAGE_WATCH_LOAD(&mem_watch_said_twice))
			return gen;
	}
	pthread_mutex_lock(&mem_watch_lock);
	if (mem_watch_ready()) {
		was = mem_watch.changes;
		gen = page_watch_ask(&mem_watch, ea, bytes, point);
		if (mem_watch.changes != was && mem_watch.changes <= 8)
			fprintf(stderr, CTIL_NAME ": guest memory's written pages: from now on %s%s\n",
				mem_watch.form == PAGE_WATCH_ASKS ? "the kernel is asked" : "a store's fault tells",
				mem_watch.changes == 8 ? " (the next changes are not said)" : "");
		if (gen == PAGE_WATCH_UNKNOWN)
			mem_watch_say_twice(ea, bytes);
	}
	pthread_mutex_unlock(&mem_watch_lock);
	return gen;
}

uint32_t CTIL_N(host_mem_written_form)(uint32_t form)
{
	int r = PAGE_WATCH_NONE;
	pthread_mutex_lock(&mem_watch_lock);
	if (form <= PAGE_WATCH_FAULTS && mem_watch_ready())
		r = page_watch_only(&mem_watch, (int)form);
	pthread_mutex_unlock(&mem_watch_lock);
	return (uint32_t)r;
}

uint64_t CTIL_N(host_mem_written_clock)(void)
{
	uint64_t now;
	pthread_mutex_lock(&mem_watch_lock);
	now = ++mem_watch.clock;
	pthread_mutex_unlock(&mem_watch_lock);
	return now;
}

void CTIL_N(host_mem_written_note)(uint32_t ea, uint32_t bytes)
{
	pthread_mutex_lock(&mem_watch_lock);
	if (mem_watch.gen)
		page_watch_note(&mem_watch, ea, bytes);
	pthread_mutex_unlock(&mem_watch_lock);
}

/* ---- two views of the same pages: aliases (src/core/mem.lisp) ---- */

#if CTIL_SOFT_ALIAS
#define SOFT_SLAB_PAGES 64u

/* 64-byte-aligned 4 KiB page followed by slab free-list / refcount metadata */
struct soft_page {
	uint8_t data[4096];
	union {
		struct {
			struct soft_page *next_free;
			uint32_t refs;
		} m;
		uint8_t pad[64];
	} u;
};

struct soft_slab {
	struct soft_page pages[SOFT_SLAB_PAGES];
	struct soft_slab *next;
	size_t map_bytes;
};

struct soft_pool {
	struct soft_slab *slabs;
	struct soft_page *free_list;
	unsigned shared;   /* pages seen at two places or more: the aliases live now (a state refuses the wide space's) */
};

static pthread_mutex_t alias_lock = PTHREAD_MUTEX_INITIALIZER;
static struct soft_pool fmem_pool;
static struct soft_pool wmem_pool;

static int alias_use_soft(void)
{
#if CTIL_FORCE_SOFT_ALIAS
	return 1;
#else
	static int cached = -1;
	int v = __atomic_load_n(&cached, __ATOMIC_RELAXED);
	if (v < 0) {
		v = sysconf(_SC_PAGESIZE) > 4096 ? 1 : 0;
		__atomic_store_n(&cached, v, __ATOMIC_RELAXED);
	}
	return v;
#endif
}

static int soft_page_is_zero(const uint8_t *p)
{
	const uint64_t *w = (const uint64_t *)(const void *)p;
	size_t k;
	for (k = 0; k < 4096 / sizeof(uint64_t); k++)
		if (w[k] != 0)
			return 0;
	return 1;
}

static uint8_t *soft_page_alloc(struct soft_pool *pool, const uint8_t *src, const char *who)
{
	struct soft_page *sp;
	int reused = 0;
	if (pool->free_list) {
		sp = pool->free_list;
		pool->free_list = sp->u.m.next_free;
		reused = 1;
	} else {
		size_t host_page = (size_t)sysconf(_SC_PAGESIZE);
		size_t bytes = (sizeof(struct soft_slab) + host_page - 1) & ~(host_page - 1);
		struct soft_slab *slab = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
		unsigned k;
		if (slab == MAP_FAILED)
			CTIL_TRAP_HOST("mmap of a soft alias slab failed", who);
		slab->next = pool->slabs;
		slab->map_bytes = bytes;
		pool->slabs = slab;
		for (k = SOFT_SLAB_PAGES - 1; k >= 1; k--) {
			slab->pages[k].u.m.next_free = pool->free_list;
			pool->free_list = &slab->pages[k];
		}
		sp = &slab->pages[0];
	}
	if (!soft_page_is_zero(src))
		memcpy(sp->data, src, 4096);
	else if (reused)
		memset(sp->data, 0, 4096);
	sp->u.m.refs = 1;
	sp->u.m.next_free = NULL;
	return sp->data;
}

/* PG seen at one place more */
static void soft_page_ref(struct soft_pool *pool, uint8_t *pg)
{
	if (++((struct soft_page *)(void *)pg)->u.m.refs == 2)
		pool->shared++;
}

static void soft_page_release(struct soft_pool *pool, uint8_t *pg)
{
	struct soft_page *sp = (struct soft_page *)(void *)pg;
	if (--sp->u.m.refs == 0) {
		sp->u.m.next_free = pool->free_list;
		pool->free_list = sp;
	} else if (sp->u.m.refs == 1) {
		pool->shared--;
	}
}

static void soft_pool_reset(struct soft_pool *pool)
{
	struct soft_slab *s = pool->slabs;
	while (s) {
		struct soft_slab *next = s->next;
		size_t bytes = s->map_bytes;
		munmap(s, bytes);
		s = next;
	}
	pool->slabs = NULL;
	pool->free_list = NULL;
	pool->shared = 0;
}

static uint8_t **fmem_soft_ensure(const char *who)
{
	uint8_t **tab = CTIL_N(fmem_soft);
	if (!tab) {
		size_t host_page = (size_t)sysconf(_SC_PAGESIZE);
		size_t bytes = (((size_t)(CTIL_MEM_SIZE >> 12) * sizeof(uint8_t *)) + host_page - 1) & ~(host_page - 1);
		void *m = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
		if (m == MAP_FAILED)
			CTIL_TRAP_HOST("mmap of the flat alias table failed", who);
		tab = m;
		__atomic_store_n(&CTIL_N(fmem_soft), tab, __ATOMIC_RELEASE);
	}
	return tab;
}

static void fmem_soft_alias(uint32_t to, uint32_t from, uint32_t size, const char *who)
{
	uint8_t **tab;
	uint64_t npages = (uint64_t)size >> 12, k;
	uint64_t tp0 = (uint64_t)to >> 12, fp0 = (uint64_t)from >> 12;
	pthread_mutex_lock(&alias_lock);
	tab = fmem_soft_ensure(who);
	for (k = 0; k < npages; k++) {
		uint64_t tp = tp0 + k, fp = fp0 + k;
		uint8_t *pg, *old_pg;
		if (tp == fp)
			continue;
		pg = tab[fp];
		if (!pg) {
			pg = soft_page_alloc(&fmem_pool, CTIL_N(mem) + (fp << 12), who);
			__atomic_store_n(&tab[fp], pg, __ATOMIC_RELEASE);
		}
		old_pg = tab[tp];
		if (old_pg == pg)
			continue;
		soft_page_ref(&fmem_pool, pg);
		__atomic_store_n(&tab[tp], pg, __ATOMIC_RELEASE);
		if (old_pg)
			soft_page_release(&fmem_pool, old_pg);
	}
	pthread_mutex_unlock(&alias_lock);
}

static void fmem_soft_unalias(uint32_t to, uint32_t size)
{
	uint8_t **tab;
	uint64_t npages = (uint64_t)size >> 12, k;
	uint64_t tp0 = (uint64_t)to >> 12;
	pthread_mutex_lock(&alias_lock);
	tab = CTIL_N(fmem_soft);
	for (k = 0; k < npages; k++) {
		uint64_t tp = tp0 + k;
		uint8_t *dst = CTIL_N(mem) + (tp << 12);
		uint8_t *old_pg = tab ? tab[tp] : NULL;
		if (!soft_page_is_zero(dst))
			memset(dst, 0, 4096);
		if (old_pg) {
			__atomic_store_n(&tab[tp], NULL, __ATOMIC_RELEASE);
			soft_page_release(&fmem_pool, old_pg);
		}
	}
	pthread_mutex_unlock(&alias_lock);
}

static uint8_t ***wmem_soft_ensure_l1(const char *who)
{
	uint8_t ***l1 = CTIL_N(wmem_soft);
	if (!l1) {
		size_t host_page = (size_t)sysconf(_SC_PAGESIZE);
		size_t n1 = (size_t)((wmem_size + ((1ull << 24) - 1)) >> 24);
		size_t bytes = ((n1 * sizeof(uint8_t **)) + host_page - 1) & ~(host_page - 1);
		void *m = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
		if (m == MAP_FAILED)
			CTIL_TRAP_HOST("mmap of the wide alias directory failed", who);
		CTIL_N(wmem_soft_n) = n1;
		l1 = m;
		__atomic_store_n(&CTIL_N(wmem_soft), l1, __ATOMIC_RELEASE);
	}
	return l1;
}

static uint8_t **wmem_soft_slot_create(uint8_t ***l1, uint64_t pn, const char *who)
{
	size_t i1 = (size_t)(pn >> 12);
	uint8_t **l2 = l1[i1];
	if (!l2) {
		size_t host_page = (size_t)sysconf(_SC_PAGESIZE);
		size_t bytes = (4096u * sizeof(uint8_t *) + host_page - 1) & ~(host_page - 1);
		void *m = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
		if (m == MAP_FAILED)
			CTIL_TRAP_HOST("mmap of a wide alias page table failed", who);
		l2 = m;
		__atomic_store_n(&l1[i1], l2, __ATOMIC_RELEASE);
	}
	return &l2[pn & 4095u];
}

static uint8_t **wmem_soft_slot_find(uint8_t ***l1, uint64_t pn)
{
	size_t i1 = (size_t)(pn >> 12);
	uint8_t **l2;
	if (!l1 || i1 >= CTIL_N(wmem_soft_n))
		return NULL;
	l2 = l1[i1];
	return l2 ? &l2[pn & 4095u] : NULL;
}

static void wmem_soft_alias(uint64_t to, uint64_t from, uint64_t size, const char *who)
{
	uint8_t ***l1;
	uint64_t npages = size >> 12, k;
	uint64_t tp0 = to >> 12, fp0 = from >> 12;
	pthread_mutex_lock(&alias_lock);
	l1 = wmem_soft_ensure_l1(who);
	for (k = 0; k < npages; k++) {
		uint64_t tp = tp0 + k, fp = fp0 + k;
		uint8_t **fslot, **tslot, *pg, *old_pg;
		if (tp == fp)
			continue;
		fslot = wmem_soft_slot_create(l1, fp, who);
		pg = *fslot;
		if (!pg) {
			pg = soft_page_alloc(&wmem_pool, wmem_ptr(fp << 12), who);
			__atomic_store_n(fslot, pg, __ATOMIC_RELEASE);
		}
		tslot = wmem_soft_slot_create(l1, tp, who);
		old_pg = *tslot;
		if (old_pg == pg)
			continue;
		soft_page_ref(&wmem_pool, pg);
		__atomic_store_n(tslot, pg, __ATOMIC_RELEASE);
		if (old_pg)
			soft_page_release(&wmem_pool, old_pg);
	}
	pthread_mutex_unlock(&alias_lock);
}

static void wmem_soft_unalias(uint64_t to, uint64_t size)
{
	uint8_t ***l1;
	uint64_t npages = size >> 12, k;
	uint64_t tp0 = to >> 12;
	pthread_mutex_lock(&alias_lock);
	l1 = CTIL_N(wmem_soft);
	for (k = 0; k < npages; k++) {
		uint64_t tp = tp0 + k;
		uint8_t *dst = wmem_ptr(tp << 12);
		uint8_t **tslot = wmem_soft_slot_find(l1, tp);
		uint8_t *old_pg = tslot ? *tslot : NULL;
		if (!soft_page_is_zero(dst))
			memset(dst, 0, 4096);
		if (old_pg) {
			__atomic_store_n(tslot, NULL, __ATOMIC_RELEASE);
			soft_page_release(&wmem_pool, old_pg);
		}
	}
	pthread_mutex_unlock(&alias_lock);
}
#endif

/* a range that is from of an alias (unix.h): one memory with no file behind it, mapped at from */
struct alias_range {
	uint64_t from, size;
	int fd;
};

/* byte OFF of the space at BASE: a sum of addresses, which may wrap (unix.h, CTIL_MEM_PTR) */
static uint8_t *alias_at(uint8_t *base, uint64_t off)
{
	return (uint8_t *)((uintptr_t)base + (uintptr_t)off);
}

/* the memory behind the SIZE bytes at FROM of the space at BASE: the part of a shared range that holds them (its
   offset in *OFF), else a new range of them, which takes the place of a smaller one at FROM. TABLE has MAX entries,
   *N of them used. -> its fd */
static int alias_share(struct alias_range *table, unsigned *n, unsigned max, uint8_t *base, uint64_t from,
		       uint64_t size, uint64_t *off, const char *who, int lock_watch)
{
	unsigned i;
	int fd;
	uint8_t *view;
	uint64_t k;
	for (;;) {
		if (lock_watch)
			pthread_mutex_lock(&wmem_watch_lock);
		for (i = 0; i < *n; i++)
			if (table[i].from <= from && size <= table[i].size && from - table[i].from <= table[i].size - size) {
				*off = from - table[i].from;
				if (lock_watch)
					wmem_watch_fault_begin();
				return table[i].fd;
			}
		for (i = 0; i < *n; i++)
			if (table[i].from == from)
				break;
		if (i == max) {
			if (lock_watch)
				pthread_mutex_unlock(&wmem_watch_lock);
			CTIL_TRAP_HOST("more ranges are from of an alias than the resolute's table holds (unix.h)", who);
		}
		/* Release wmem_watch_lock (and keep wmem_watch_in_flight == 0) while copying guest pages so any
		 * PROT_NONE fault on a GPU-owned page can land via guard_fault -> gpuown_mbox without deadlocking. */
		if (lock_watch)
			pthread_mutex_unlock(&wmem_watch_lock);
		fd = anon_fd("xspe-alias");
		if (fd < 0 || ftruncate(fd, (off_t)size) != 0)
			CTIL_TRAP_HOST("memfd_create of an alias failed", who);
#if defined(__linux__)
		/* its size is fixed: a udmabuf of display memory in it wants F_SEAL_SHRINK [UDMABUF] [LNXFCNTL] */
		fcntl(fd, 1033 /* F_ADD_SEALS */, 2 /* F_SEAL_SHRINK */);
#endif
		/* the bytes at from now, then the memory in their place. A page of zeros is not copied: the memory has
		   zeros there already, and a page the guest never touched gets no memory */
		view = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
		if (view == MAP_FAILED)
			CTIL_TRAP_HOST("mmap of an alias failed", who);
		for (k = 0; k < size; k += 4096) {
			const uint8_t *p = alias_at(base, from + k);
			unsigned j;
			for (j = 0; j < 4096 && p[j] == 0; j++)
				;
			if (j < 4096)
				memcpy(view + k, p, 4096);
		}
		munmap(view, size);
		if (lock_watch) {
			pthread_mutex_lock(&wmem_watch_lock);
			for (i = 0; i < *n; i++)
				if (table[i].from <= from && size <= table[i].size &&
				    from - table[i].from <= table[i].size - size) {
					close(fd);
					*off = from - table[i].from;
					wmem_watch_fault_begin();
					return table[i].fd;
				}
			for (i = 0; i < *n; i++)
				if (table[i].from == from)
					break;
			if (i == max) {
				close(fd);
				pthread_mutex_unlock(&wmem_watch_lock);
				CTIL_TRAP_HOST("more ranges are from of an alias than the resolute's table holds (unix.h)", who);
			}
			wmem_watch_fault_begin();
			/* Close TOCTOU: if a page in [from, from + size) was re-guarded while copying,
			 * drop watch lock/fault_begin and retry so the newly guarded page faults and lands cleanly. */
			if (wmem_noaccess_any(from >> 12, (from + size - 1u) >> 12)) {
				wmem_watch_fault_end();
				pthread_mutex_unlock(&wmem_watch_lock);
				close(fd);
				continue;
			}
			wmem_watch_clear_range(from, size);
		}
		break;
	}
	if (mmap(alias_at(base, from), size, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, 0) == MAP_FAILED)
		CTIL_TRAP_HOST("mmap of an alias failed", who);
	if (i < *n)
		close(table[i].fd); /* a smaller memory at from before: its bytes are in the new one */
	else
		(*n)++;
	table[i].from = from;
	table[i].size = size;
	table[i].fd = fd;
	*off = 0;
	return fd;
}

/* the SIZE bytes at TO of the space at BASE show the memory FD from OFF */
static void alias_map(uint8_t *base, uint64_t to, uint64_t size, int fd, uint64_t off, const char *who)
{
	if (mmap(alias_at(base, to), size, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, (off_t)off) == MAP_FAILED)
		CTIL_TRAP_HOST("mmap of an alias failed", who);
}

static struct alias_range wmem_shared[CTIL_WMEM_ALIASES];
static unsigned wmem_nshared;

static void wmem_check(uint64_t ea, uint64_t size, const char *who)
{
	uint64_t host_page = (uint64_t)sysconf(_SC_PAGESIZE);
	if (CTIL_WMEM_NATIVE)
		CTIL_TRAP_HOST("an alias in the native memory mode, whose space is the host's own", who);
	if (!wmem_reserved)
		CTIL_TRAP_HOST("an alias of the wide space before host_wmem_reserve", who);
	if ((ea | size) & 4095u || !wmem_ea_in_reserved(ea, size))
		CTIL_TRAP_HOST("an alias of the wide space is not whole pages of it", who);
#if CTIL_SOFT_ALIAS
	if (!alias_use_soft() && ((ea | size) & (host_page - 1)))
		CTIL_TRAP_HOST("an alias of the wide space is not on the host's pages, which are larger than 4 KiB", who);
#else
	if ((ea | size) & (host_page - 1))
		CTIL_TRAP_HOST("an alias of the wide space is not on the host's pages, which are larger than 4 KiB", who);
#endif
}

void CTIL_N(host_wmem_alias)(uint64_t to, uint64_t from, uint64_t size)
{
	uint64_t off;
	int fd;
	if (size == 0)
		return;
	wmem_check(to, size, "CTIL_N(host_wmem_alias)");
	wmem_check(from, size, "CTIL_N(host_wmem_alias)");
	mem_watch_wide_twice(to, size, 1);
	mem_watch_wide_twice(from, size, 1);
#if CTIL_SOFT_ALIAS
	if (alias_use_soft()) {
		wmem_soft_alias(to, from, size, "CTIL_N(host_wmem_alias)");
		if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u) {
			wmem_watch_note_write(to, size);
			if (from != to)
				wmem_watch_note_write(from, size);
		}
		return;
	}
#endif
	fd = alias_share(wmem_shared, &wmem_nshared, CTIL_WMEM_ALIASES, CTIL_N(wmem), from, size, &off,
			 "CTIL_N(host_wmem_alias)", 1);
	wmem_watch_clear_range(to, size);
	if (from != to)
		wmem_watch_clear_range(from, size);
	alias_map(CTIL_N(wmem), to, size, fd, off, "CTIL_N(host_wmem_alias)");
	if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u) {
		wmem_watch_note_write(to, size);
		if (from != to)
			wmem_watch_note_write(from, size);
	}
	wmem_watch_fault_end();
	pthread_mutex_unlock(&wmem_watch_lock);
}

void CTIL_N(host_wmem_unalias)(uint64_t to, uint64_t size)
{
	if (size == 0)
		return;
	wmem_check(to, size, "CTIL_N(host_wmem_unalias)");
#if CTIL_SOFT_ALIAS
	if (alias_use_soft()) {
		wmem_soft_unalias(to, size);
		mem_watch_wide_twice(to, size, 0);
		if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u)
			wmem_watch_note_write(to, size);
		return;
	}
#endif
	pthread_mutex_lock(&wmem_watch_lock);
	wmem_watch_fault_begin();
	wmem_watch_clear_range(to, size);
	if (mmap(wmem_ptr(to), size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED | MAP_NORESERVE,
		 -1, 0) == MAP_FAILED) {
		wmem_watch_fault_end();
		pthread_mutex_unlock(&wmem_watch_lock);
		CTIL_TRAP_HOST("mmap of an unalias failed", "CTIL_N(host_wmem_unalias)");
	}
	mem_watch_wide_twice(to, size, 0);
	if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u)
		wmem_watch_note_write(to, size);
	wmem_watch_fault_end();
	pthread_mutex_unlock(&wmem_watch_lock);
}

void CTIL_N(host_wmem_zero)(uint64_t to, uint64_t size)
{
	uint64_t host_page = (uint64_t)sysconf(_SC_PAGESIZE), first, end;
	char why[160];
	if (size == 0)
		return;
	/* as wmem_check, but any bytes: the range is in the reserved space, so MAP_FIXED maps over nothing else */
	if (CTIL_WMEM_NATIVE)
		CTIL_TRAP_HOST("a zeroing in the native memory mode, whose space is the host's own", "CTIL_N(host_wmem_zero)");
	if (!wmem_reserved)
		CTIL_TRAP_HOST("a zeroing of the wide space before host_wmem_reserve", "CTIL_N(host_wmem_zero)");
	if (!wmem_ea_in_reserved(to, size)) {
		snprintf(why, sizeof why, "a zeroing of 0x%" PRIx64 " bytes at 0x%" PRIx64 " is outside the wide space", size,
			 to);
		CTIL_TRAP_HOST(why, "CTIL_N(host_wmem_zero)");
	}
	first = (to + host_page - 1) & ~(host_page - 1);
	end = (to + size) & ~(host_page - 1);
	if (first >= end) {
		memset(wmem_ptr(to), 0, size);
		if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u)
			wmem_watch_note_write(to, size);
		return;
	}
	memset(wmem_ptr(to), 0, first - to);
	pthread_mutex_lock(&wmem_watch_lock);
	wmem_watch_fault_begin();
	wmem_watch_clear_range(first, end - first);
	if (mmap(wmem_ptr(first), end - first, PROT_READ | PROT_WRITE,
		 MAP_PRIVATE | MAP_ANON | MAP_FIXED | MAP_NORESERVE, -1, 0) == MAP_FAILED) {
		wmem_watch_fault_end();
		pthread_mutex_unlock(&wmem_watch_lock);
		snprintf(why, sizeof why, "mmap of 0x%" PRIx64 " bytes of zero pages at 0x%" PRIx64 " failed: %s",
			 end - first, first, strerror(errno));
		CTIL_TRAP_HOST(why, "CTIL_N(host_wmem_zero)");
	}
	mem_watch_mapped(wmem_ptr(first), end - first);
	if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u)
		wmem_watch_note_write(first, end - first);
	wmem_watch_fault_end();
	pthread_mutex_unlock(&wmem_watch_lock);
	memset(wmem_ptr(end), 0, to + size - end);
	if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u)
		wmem_watch_note_write(to, size);
}

uint32_t CTIL_N(host_wmem_copy_from_flat)(uint64_t dst, uint32_t src, uint32_t n)
{
	uint32_t i;
	if (n == 0)
		return 0;
#if !CTIL_WMEM_NATIVE
	if (!wmem_reserved)
		CTIL_TRAP_HOST("a copy of the wide space before host_wmem_reserve", "CTIL_N(host_wmem_copy_from_flat)");
	if (!wmem_ea_in_reserved(dst, n)) {
		char why[160];
		snprintf(why, sizeof why, "a copy of 0x%" PRIx32 " bytes at 0x%" PRIx64 " is outside the wide space", n, dst);
		CTIL_TRAP_HOST(why, "CTIL_N(host_wmem_copy_from_flat)");
	}
#endif
	if (n - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(src, n)) {
		uint8_t *pf = CTIL_N(mem_span)(src, n);
		uint8_t *pw = CTIL_N(wmem_span)(dst, n);
		if (CTIL_MEM_SPAN_OK(pf) && CTIL_WMEM_SPAN_OK(pw)) {
			memcpy(pw, pf, n);
			return n;
		}
		{
			uint32_t left = n;
			while (left > 0) {
				uint32_t cf = 4096u - (src & 4095u);
				uint32_t cw = 4096u - (uint32_t)(dst & 4095u);
				uint32_t chunk = cf < cw ? cf : cw;
				if (chunk > left)
					chunk = left;
				memcpy(CTIL_N(wmem_at)(dst), CTIL_N(mem_at)(src), chunk);
				dst += chunk;
				src += chunk;
				left -= chunk;
			}
		}
		return n;
	}
	for (i = 0; i < n; i++)
		*CTIL_N(wmem_at)(dst + i) = *CTIL_N(mem_at)((uint32_t)(src + i));
	return n;
}

uint32_t CTIL_N(host_wmem_copy_to_flat)(uint32_t dst, uint64_t src, uint32_t n)
{
	uint32_t i;
	if (n == 0)
		return 0;
#if !CTIL_WMEM_NATIVE
	if (!wmem_reserved)
		CTIL_TRAP_HOST("a copy of the wide space before host_wmem_reserve", "CTIL_N(host_wmem_copy_to_flat)");
	if (!wmem_ea_in_reserved(src, n)) {
		char why[160];
		snprintf(why, sizeof why, "a copy of 0x%" PRIx32 " bytes at 0x%" PRIx64 " is outside the wide space", n, src);
		CTIL_TRAP_HOST(why, "CTIL_N(host_wmem_copy_to_flat)");
	}
#endif
	if (n - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(dst, n)) {
		uint8_t *pf = CTIL_N(mem_span)(dst, n);
		uint8_t *pw = CTIL_N(wmem_span)(src, n);
		if (CTIL_MEM_SPAN_OK(pf) && CTIL_WMEM_SPAN_OK(pw)) {
			memcpy(pf, pw, n);
			return n;
		}
		{
			uint32_t left = n;
			while (left > 0) {
				uint32_t cf = 4096u - (dst & 4095u);
				uint32_t cw = 4096u - (uint32_t)(src & 4095u);
				uint32_t chunk = cf < cw ? cf : cw;
				if (chunk > left)
					chunk = left;
				memcpy(CTIL_N(mem_at)(dst), CTIL_N(wmem_at)(src), chunk);
				dst += chunk;
				src += chunk;
				left -= chunk;
			}
		}
		return n;
	}
	for (i = 0; i < n; i++)
		*CTIL_N(mem_at)((uint32_t)(dst + i)) = *CTIL_N(wmem_at)(src + i);
	return n;
}

/* ---- the wide space in a state (host_state_save, host_state_load) ---- */

/* 1 after saying why a state cannot hold the wide space as it is now */
static int state_wide_refused(void)
{
	if (CTIL_WMEM_NATIVE && wmem_native_used) {
		fprintf(stderr, "state: the wide space is the host's own memory (CTIL_WMEM_NATIVE): a state cannot hold it, "
				"not saved\n");
		return 1;
	}
#if CTIL_SOFT_ALIAS
	/* a page of the soft table seen at two places: an alias that lives now. The table itself outlives the
	   aliases (a page that was from of one keeps its soft page), and the save reads those pages there */
	if (wmem_reserved && wmem_pool.shared) {
		fprintf(stderr, "state: the wide space has aliases (%u pages seen at two places or more), whose pages a "
				"state cannot tell from their views: not saved\n", wmem_pool.shared);
		return 1;
	}
#endif
	if (wmem_reserved && wmem_nshared) {
		fprintf(stderr, "state: the wide space has aliases, whose pages a state cannot tell from their views: "
				"not saved\n");
		return 1;
	}
	return 0;
}

/* the page at OFF of the wide space, W, into the state unless it is all zero */
static int state_wide_page(FILE *f, uint64_t off, const uint64_t *w)
{
	size_t k;
	for (k = 0; k < STATE_PAGE / 8 && !w[k]; k++)
		;
	if (k == STATE_PAGE / 8)
		return 0;
	return state_put(f, &off, 8) | state_put(f, w, STATE_PAGE);
}

/* the wide space's pages that may hold data and are not all zero; with soft aliases (CTIL_SOFT_ALIAS) a page the table
   holds is the table's (the space's own bytes there are stale), each at one place only (state_wide_refused) */
static int state_wide_save(FILE *f)
{
	const uint64_t chunk = (uint64_t)1 << 30, end = ~(uint64_t)0;
	size_t host_page = (size_t)sysconf(_SC_PAGESIZE);
	uint64_t size = wmem_reserved ? wmem_size : 0, at, off;
	unsigned char *res;
	int err = state_put(f, &size, 8);
#if CTIL_SOFT_ALIAS
	uint8_t ***l1 = size ? __atomic_load_n(&CTIL_N(wmem_soft), __ATOMIC_ACQUIRE) : NULL;
#endif
	if (size) {
		res = malloc((size_t)(chunk / host_page));
		if (!res)
			return -1;
		if (STATE_READS_ALL && size > STATE_READS_MAX)
			fprintf(stderr, "state: this host does not say which pages of the wide space's %" PRIu64 " bytes are in "
					"swap, and at most %" PRIu64 " are read whole: such a page is not in the state\n", size,
				STATE_READS_MAX);
		for (at = wmem_identity ? (uint64_t)(uintptr_t)wmem_res_base : 0;
		     at < (wmem_identity ? (uint64_t)(uintptr_t)wmem_res_base + wmem_usable_bytes : size);
		     at += chunk) {
			uint64_t limit_end = wmem_identity ? (uint64_t)(uintptr_t)wmem_res_base + wmem_usable_bytes : size;
			uint64_t n = limit_end - at < chunk ? limit_end - at : chunk;
			size_t i;
			if (state_pages_held(wmem_ptr(at), n, size, res) != 0) {
				free(res);
				return -1;
			}
			for (i = 0; i < (size_t)(n / host_page); i++) {
				if (!(res[i] & 1))
					continue;
				for (off = at + (uint64_t)i * host_page; off < at + (uint64_t)(i + 1) * host_page;
				     off += STATE_PAGE) {
#if CTIL_SOFT_ALIAS
					uint8_t **slot = wmem_soft_slot_find(l1, off >> 12);
					if (slot && *slot)
						continue;   /* the table's page, below */
#endif
					err |= state_wide_page(f, off, (const uint64_t *)(const void *)wmem_ptr(off));
				}
			}
		}
		free(res);
#if CTIL_SOFT_ALIAS
		if (l1) {
			size_t i1, i2;
			for (i1 = 0; i1 < CTIL_N(wmem_soft_n); i1++)
				for (i2 = 0; l1[i1] && i2 < 4096u; i2++)
					if (l1[i1][i2])
						err |= state_wide_page(f, ((uint64_t)i1 << 24) | ((uint64_t)i2 << 12),
								       (const uint64_t *)(const void *)l1[i1][i2]);
		}
#endif
	}
	err |= state_put(f, &end, 8);
	return err;
}

/* the wide space mapped again (a state load): no range is shared, and no alias is left (as fmem_forget) */
static void wmem_forget(void)
{
	unsigned i;
#if CTIL_SOFT_ALIAS
	pthread_mutex_lock(&alias_lock);
	if (CTIL_N(wmem_soft)) {
		uint8_t ***l1 = CTIL_N(wmem_soft);
		size_t host_page = (size_t)sysconf(_SC_PAGESIZE), n1 = CTIL_N(wmem_soft_n), i1;
		size_t l2_bytes = (4096u * sizeof(uint8_t *) + host_page - 1) & ~(host_page - 1);
		size_t l1_bytes = ((n1 * sizeof(uint8_t **)) + host_page - 1) & ~(host_page - 1);
		__atomic_store_n(&CTIL_N(wmem_soft), (uint8_t ***)NULL, __ATOMIC_RELEASE);
		for (i1 = 0; i1 < n1; i1++)
			if (l1[i1])
				munmap(l1[i1], l2_bytes);
		munmap(l1, l1_bytes);
		CTIL_N(wmem_soft_n) = 0;
	}
	soft_pool_reset(&wmem_pool);
	pthread_mutex_unlock(&alias_lock);
#endif
	for (i = 0; i < wmem_nshared; i++)
		close(wmem_shared[i].fd);
	wmem_nshared = 0;
}

static void state_wide_load(FILE *f, const char *path)
{
	char tag[4];
	uint64_t size, off;
	if (state_get(f, tag, 4)) {
		if (wmem_reserved || wmem_native_used)
			fprintf(stderr, "state: %s holds no wide space (saved before states held it): the wide space keeps "
					"this run's pages, not the state's\n", path);
		return;
	}
	{
		static const uint8_t wide_tag[4] = { 0x57, 0x49, 0x44, 0x45 }; /* "WIDE" ASCII */
		if (memcmp(tag, wide_tag, 4) || state_get(f, &size, 8))
			CTIL_TRAP_HOST("the state file's wide section is not one", "CTIL_N(host_state_load)");
	}
	if (size) {
		uint8_t bits = 0;
		while (bits < 63 && ((uint64_t)1 << bits) < size)
			bits++;
		if (CTIL_WMEM_NATIVE || ((uint64_t)1 << bits) != size)
			CTIL_TRAP_HOST("the state's wide space cannot be reserved in this kit", "CTIL_N(host_state_load)");
		if (!wmem_reserved)
			CTIL_N(host_wmem_reserve)(bits);
		if (size > wmem_size)
			CTIL_TRAP_HOST("the state's wide space is larger than this run's", "CTIL_N(host_state_load)");
		/* a fresh zero space, then the saved pages */
		if (mmap(wmem_res_base, (size_t)wmem_usable_bytes, PROT_READ | PROT_WRITE,
			 MAP_PRIVATE | MAP_ANON | MAP_FIXED | MAP_NORESERVE, -1, 0) == MAP_FAILED)
			CTIL_TRAP_HOST("mmap of the wide guest space failed", "CTIL_N(host_state_load)");
		mem_watch_mapped(wmem_res_base, wmem_usable_bytes);
		wmem_forget();
		if (__atomic_load_n(&unix_wmem_rearm_init, __ATOMIC_ACQUIRE))
			async_wmem_watch_drain(&unix_wmem_rearm);
		pthread_mutex_lock(&wmem_watch_lock);
		wmem_watch_clear_all_bits();
		wmem_watch_reset_all();
		pthread_mutex_unlock(&wmem_watch_lock);
	} else if (wmem_reserved) {
		fprintf(stderr, "state: %s holds no wide space, and this run has one: it keeps this run's pages\n", path);
	}
	for (;;) {
		if (state_get(f, &off, 8))
			CTIL_TRAP_HOST("the state file ends early", "CTIL_N(host_state_load)");
		if (off == ~(uint64_t)0)
			break;
		if (!size || (off & (STATE_PAGE - 1)) || !wmem_ea_in_reserved(off, STATE_PAGE) ||
		    state_get(f, wmem_ptr(off), STATE_PAGE))
			CTIL_TRAP_HOST("the state file ends early", "CTIL_N(host_state_load)");
	}
}

/* the flat memory's: the window or the regions bound each range (unix.h), and so does the host's page */
static struct alias_range fmem_shared[CTIL_FMEM_ALIASES];
static unsigned fmem_nshared;

/* a state's pages (mem_held): every one of a shared range, at from; its views are made again from there */
static void fmem_shared_held(unsigned char *held, size_t host_page)
{
	unsigned i;
	for (i = 0; i < fmem_nshared; i++)
		memset(held + fmem_shared[i].from / host_page, 1, (size_t)(fmem_shared[i].size / host_page));
}

#if defined(CTIL_FILE_MMAP)
static int filerd_cow_ok(const void *dst, uint64_t len)
{
	uintptr_t off = (uintptr_t)dst - (uintptr_t)CTIL_N(mem);
	if (!CTIL_N(mem) || fmem_nshared != 0)
		return 0;
#if CTIL_SOFT_ALIAS
	if (__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE) != NULL)
		return 0;
#endif
	/* a pointer below the base is an offset past the top, or, where the base wraps, one that mem_has knows */
	return off <= CTIL_MEM_TOP && len <= CTIL_MEM_SIZE && mem_has((uint32_t)off, len);
}
#endif

static void fmem_check(uint32_t ea, uint32_t size, const char *who)
{
	uint64_t host_page = (uint64_t)sysconf(_SC_PAGESIZE);
	if ((ea | size) & 4095u || (uint64_t)ea + size - 1 > CTIL_MEM_TOP)
		CTIL_TRAP_HOST("an alias of guest memory is not whole pages of it", who);
#if CTIL_SOFT_ALIAS
	if (!alias_use_soft() && ((ea | size) & (host_page - 1)))
		CTIL_TRAP_HOST("an alias of guest memory is not on the host's pages, which are larger than 4 KiB", who);
#else
	if ((ea | size) & (host_page - 1))
		CTIL_TRAP_HOST("an alias of guest memory is not on the host's pages, which are larger than 4 KiB", who);
#endif
	if (!mem_has(ea, size))
		CTIL_TRAP_HOST("an alias of guest memory is in a region that is not mapped (XSPE_HOST_MEM)", who);
}

void CTIL_N(host_fmem_share)(uint32_t from, uint32_t size)
{
	uint64_t off;
	if (size == 0)
		return;
	fmem_check(from, size, "CTIL_N(host_fmem_share)");
#if CTIL_SOFT_ALIAS
	if (alias_use_soft())
		return;
#endif
	(void)alias_share(fmem_shared, &fmem_nshared, CTIL_FMEM_ALIASES, CTIL_N(mem), from, size, &off,
			  "CTIL_N(host_fmem_share)", 0);
}

/* Display memory (src/core/mem.lisp, HOST-FMEM-DISPLAY): shared where the window shows a display buffer in place,
   the window host's `guest' choice (HOSTISA_WINDOW_GUEST): its dmabuf way, a constant of the build; or, where the run
   chooses (0), when /dev/udmabuf can be opened. A window host with no such choice, or its copy way: nothing. */
#if defined(__linux__) && defined(HOSTISA_WINDOW_GUEST)
#define FMEM_DISPLAY 1
#else
#define FMEM_DISPLAY 0
#endif
/* guest memory's mapping: a new one at each state load, after which a window imports a display buffer again */
static uint32_t fmem_gen = 1;

void CTIL_N(host_fmem_display)(uint32_t from, uint32_t size)
{
#if FMEM_DISPLAY
	if (HOSTISA_WINDOW_GUEST != HC_WINDOW_GUEST_DMABUF &&
	    (HOSTISA_WINDOW_GUEST != 0 || access("/dev/udmabuf", R_OK | W_OK) != 0))
		return;
	CTIL_N(host_fmem_share)(from, size);
#else
	(void)from;
	(void)size;
#endif
}

int CTIL_N(host_fmem_dmabuf)(uint32_t ea, uint32_t size, uint32_t *offset, uint8_t **host)
{
#if FMEM_DISPLAY
	uint64_t page = (uint64_t)sysconf(_SC_PAGESIZE), start = ea & ~(page - 1), end;
	struct udmabuf_create c;
	unsigned i;
	int u, d;
	end = ((uint64_t)ea + size + page - 1) & ~(page - 1);
	for (i = 0; i < fmem_nshared; i++)
		if (fmem_shared[i].from <= start && end <= fmem_shared[i].from + fmem_shared[i].size)
			break;
	if (size == 0 || i == fmem_nshared)
		return -1;
	u = open("/dev/udmabuf", O_RDWR | O_CLOEXEC);
	if (u < 0)
		return -1;
	memset(&c, 0, sizeof c);
	c.memfd = (uint32_t)fmem_shared[i].fd;
	c.flags = UDMABUF_FLAGS_CLOEXEC;
	c.offset = start - fmem_shared[i].from;
	c.size = end - start;
	d = ioctl(u, UDMABUF_CREATE, &c);
	close(u);
	*offset = (uint32_t)(ea - start);
	*host = CTIL_N(mem_at)(ea);
	return d;
#else
	(void)ea;
	(void)size;
	(void)offset;
	(void)host;
	return -1;
#endif
}

uint32_t CTIL_N(host_fmem_gen)(void) { return fmem_gen; }

void CTIL_N(host_fmem_alias)(uint32_t to, uint32_t from, uint32_t size)
{
	uint64_t off;
	int fd;
	if (size == 0)
		return;
	fmem_check(to, size, "CTIL_N(host_fmem_alias)");
	fmem_check(from, size, "CTIL_N(host_fmem_alias)");
	mem_watch_twice(to, size, 1);
	mem_watch_twice(from, size, 1);
#if CTIL_SOFT_ALIAS
	if (alias_use_soft()) {
		fmem_soft_alias(to, from, size, "CTIL_N(host_fmem_alias)");
		return;
	}
#endif
	fd = alias_share(fmem_shared, &fmem_nshared, CTIL_FMEM_ALIASES, CTIL_N(mem), from, size, &off,
			 "CTIL_N(host_fmem_alias)", 0);
	alias_map(CTIL_N(mem), to, size, fd, off, "CTIL_N(host_fmem_alias)");
}

void CTIL_N(host_fmem_unalias)(uint32_t to, uint32_t size)
{
	if (size == 0)
		return;
	fmem_check(to, size, "CTIL_N(host_fmem_unalias)");
#if CTIL_SOFT_ALIAS
	if (alias_use_soft()) {
		fmem_soft_unalias(to, size);
		mem_watch_twice(to, size, 0);
		return;
	}
#endif
	/* the flags of guest memory's own mapping (mem_map) */
	if (mmap(CTIL_MEM_PTR(to), size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0) ==
	    MAP_FAILED)
		CTIL_TRAP_HOST("mmap of an unalias failed", "CTIL_N(host_fmem_unalias)");
	mem_watch_twice(to, size, 0);
}

/* ---- guest memory with nothing behind it (src/core/mem.lisp, HOST-MEM-GUARD) ---- */

/* the entries that an access to a guarded page runs; weak: a program that guards nothing has none */
#if defined(__APPLE__)
__attribute__((weak)) uint32_t CTIL_N(mem_fault)(uint32_t ea) { (void)ea; return 0; }
__attribute__((weak)) uint32_t CTIL_N(wmem_fault)(uint64_t ea) { (void)ea; return 0; }
#elif defined(__GNUC__) || defined(__xspe_cc__)
__attribute__((weak))
uint32_t CTIL_N(mem_fault)(uint32_t ea);
__attribute__((weak))
uint32_t CTIL_N(wmem_fault)(uint64_t ea);
#else
uint32_t CTIL_N(mem_fault)(uint32_t ea);
uint32_t CTIL_N(wmem_fault)(uint64_t ea);
#endif

#ifdef CTIL_MEM_LINED
/* An access in none of the declared lines, where the host has nothing: a 64-bit host's window has zeros there and keeps
 * what is written (mem_map), so the page is made here, and said by the guest's address. Where the host has a page of its
 * own, the access reaches that one, or faults for good. -> 1 to make the access again */
static int mem_stray(uintptr_t fault)
{
	enum { SAY = 16 };
	static uint32_t strays;
	uintptr_t page = (uintptr_t)sysconf(_SC_PAGESIZE);
	uint32_t n;
	if (mmap((void *)(fault & ~(page - 1)), page, PROT_READ | PROT_WRITE,
		 MAP_PRIVATE | MAP_ANON | MAP_FIXED | MAP_EXCL_IF_ANY, -1, 0) == MAP_FAILED)
		return errno == EEXIST; /* another thread's access was first */
	n = __atomic_add_fetch(&strays, 1, __ATOMIC_RELAXED);
	if (n <= SAY)
		fprintf(stderr, CTIL_NAME ": guest memory offset %08x is in no line of " CTIL_MEM_SPACE
			": a page of zeros is there now%s\n", (uint32_t)fault - CTIL_MEM_BASE,
			n == SAY ? " (the next such pages are not said)" : "");
	return 1;
}
#endif

static struct sigaction guard_old_segv, guard_old_bus;

/* A synchronous fault of guest code, or of a call the guest made: no lock of this process is held in the middle of
 * the access but, in a call, the machine's (the entry answers 0 then), so the entry may lock and wait. While it
 * waits, others run: blocks on this very host thread (core/sched, SCHED-WAIT-INSIDE), whose runs write over the record
 * of the chain that made the access, so it is put back; and whoever empties the code region takes away the block that
 * the handler returns into, which ends the run here. Any other fault goes to the handler there was; with none, the
 * default comes back and the access faults again, for good */
static void guard_fault(int sig, siginfo_t *si, void *uc)
{
#if defined(__aarch64__) && !defined(__xspe_cc__)
	/* Linux A64 enters signal handlers with the interrupted thread's FPCR (unlike x86-64 MXCSR);
	 * reset to default before calling kit C code; sigreturn restores the guest's FPCR. */
	__asm__ __volatile__("msr fpcr, xzr" ::: "memory");
#endif
	struct sigaction *old = sig == SIGBUS ? &guard_old_bus : &guard_old_segv;
	uintptr_t fault = (uintptr_t)si->si_addr;
	int e = errno;
	code_chain_t chain = code_chain;
	code_fault_t saved_fault = code_fault;
	uint32_t resets = CTIL_N(host_code_resets)();
	int handled = 0;
	/* the first store to a page that is watched (HOST-MEM-WRITTEN): told, opened, and made again */
	if (sig == SIGBUS && page_watch_fault(&mem_watch, si->si_addr)) {
		errno = e;
		return;
	}
#if defined(PAGE_WATCH_IOC_SCAN)
	{
		struct page_watch *tried = PAGE_WATCH_LOAD(&page_watch_tried);
		if (sig == SIGBUS && tried && page_watch_fault(tried, si->si_addr)) {
			errno = e;
			return;
		}
	}
#endif
	code_fault_capture(uc);
	if (wmem_fault_in_range(fault)) {
		uint64_t woff = (uint64_t)(fault - (uintptr_t)CTIL_N(wmem));
		if (woff < wmem_size &&
		    si && (
#ifdef SEGV_ACCERR
			   (sig == SIGSEGV && si->si_code == SEGV_ACCERR)
#else
			   (sig == SIGSEGV)
#endif
#if defined(__APPLE__)
#ifdef BUS_ADRERR
			   || (sig == SIGBUS && si->si_code == BUS_ADRERR)
#else
			   || (sig == SIGBUS)
#endif
#endif
			  ) &&
		    __atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u) {
			uint64_t page = (uint64_t)__atomic_load_n(&wmem_page_size, __ATOMIC_ACQUIRE);
			uint64_t pg_off, sp0, sp1;
			if (page < 4096u || (page & (page - 1u)) != 0u)
				page = 4096u;
			pg_off = woff & ~(page - 1u);
			sp0 = pg_off >> 12;
			sp1 = (pg_off + page - 1u) >> 12;
			if (pg_off + page <= wmem_size &&
			    pg_off + page <= WMEM_WATCH_BITSET_MAX_PA) {
				/* Dekker ordering with host_wmem_guard(on=1): publish in-flight before checking bitsets. */
				wmem_watch_fault_begin();
				__atomic_thread_fence(__ATOMIC_SEQ_CST);
				if ((wmem_bit_test(wmem_armed_bits, sp0) || wmem_bit_test(wmem_was_armed_bits, sp0)) &&
				    !wmem_noaccess_any(sp0, sp1)) {
					if (mprotect(wmem_ptr(pg_off), (size_t)page, PROT_READ | PROT_WRITE) == 0) {
						__atomic_thread_fence(__ATOMIC_SEQ_CST);
						if (wmem_noaccess_any(sp0, sp1)) {
							/* Raced with gpuown PROT_NONE: host_wmem_guard drains in-flight faults before mprotect(PROT_NONE). */
							wmem_watch_fault_end();
						} else {
							uint64_t sp;
							for (sp = sp0; sp <= sp1; sp++)
								wmem_bit_clear(wmem_armed_bits, sp);
							wmem_rearm_hint_set(pg_off);
							wmem_watch_note_write(pg_off, page);
							wmem_watch_fault_end();
							handled = 1;
						}
					} else {
						wmem_watch_fault_end();
					}
				} else {
					wmem_watch_fault_end();
				}
			}
		}
	}
	if (!handled && CTIL_N(mem)) {
		uintptr_t off = fault - (uintptr_t)CTIL_N(mem);   /* below the base: past the top, or no memory of it */
		if (off <= (uintptr_t)CTIL_MEM_TOP && mem_has((uint32_t)off, 1) && CTIL_N(mem_fault))
			handled = CTIL_N(mem_fault)((uint32_t)off) != 0;
	}
	if (!handled && wmem_fault_in_range(fault)) {
		uint64_t woff = (uint64_t)(fault - (uintptr_t)CTIL_N(wmem));
		if (woff < wmem_size && CTIL_N(wmem_fault))
			handled = CTIL_N(wmem_fault)(woff) != 0;
	}
#ifdef CTIL_MEM_LINED
	if (!handled && sig == SIGSEGV && si->si_code == SEGV_MAPERR)
		handled = mem_stray(fault);
#endif
	if (handled) {
		if (code_inside && CTIL_N(host_code_resets)() != resets)
			CTIL_N(trap)("the recompiled code was dropped while its block waited in the middle of an access",
				     "the page fault");
		code_fault = saved_fault;
		code_chain = chain;
		errno = e;
		return;
	}
	if (fastmem_armed && code_inside > 0 && code_fault.valid) {
		code_fault.retired = code_chain.total;
		errno = e;
		siglongjmp(fastmem_env, 1);
	}
	code_fault = saved_fault;
	code_chain = chain;
	errno = e;
	if (old->sa_flags & SA_SIGINFO)
		old->sa_sigaction(sig, si, uc);
	else if (old->sa_handler != SIG_DFL && old->sa_handler != SIG_IGN)
		old->sa_handler(sig);
	else {
		fflush(stdout); /* what the entry said of it */
		signal(sig, SIG_DFL);
	}
}

static int guard_install(void)
{
	struct sigaction sa;
	pthread_mutex_lock(&guard_lock);
	if (__atomic_load_n(&guard_on, __ATOMIC_ACQUIRE)) {
		pthread_mutex_unlock(&guard_lock);
		return 0;
	}
	memset(&sa, 0, sizeof sa);
	sa.sa_sigaction = guard_fault;
	sigemptyset(&sa.sa_mask);
	sa.sa_flags = SA_SIGINFO | SA_NODEFER; /* a wait in the handler is long, and a fault in it is not ours */
	if (sigaction(SIGSEGV, &sa, &guard_old_segv) != 0) {
		pthread_mutex_unlock(&guard_lock);
		return -1;
	}
	if (sigaction(SIGBUS, &sa, &guard_old_bus) != 0) {
		(void)sigaction(SIGSEGV, &guard_old_segv, NULL);
		pthread_mutex_unlock(&guard_lock);
		return -1;
	}
	__atomic_store_n(&guard_on, 1, __ATOMIC_RELEASE);
	pthread_mutex_unlock(&guard_lock);
	return 0;
}

static pthread_mutex_t mem_guard_lock = PTHREAD_MUTEX_INITIALIZER;
static uint32_t mem_guard_active;
static wmem_watch_word mem_guard_bits[(UINT64_C(1) << 20) / WMEM_WATCH_WORD_BITS];

static inline int mem_guard_bit_test(uint64_t p)
{
	if (p >= (UINT64_C(1) << 20))
		return 0;
	return (__atomic_load_n(&mem_guard_bits[p / WMEM_WATCH_WORD_BITS], __ATOMIC_ACQUIRE) & wmem_bit_mask(p)) != 0u;
}

static inline int mem_guard_any(uint64_t p0, uint64_t p1)
{
	uint64_t w0, w1, w;
	if (p0 > p1 || p0 >= (UINT64_C(1) << 20))
		return 0;
	if (p1 >= (UINT64_C(1) << 20))
		p1 = (UINT64_C(1) << 20) - 1u;
	w0 = p0 / WMEM_WATCH_WORD_BITS;
	w1 = p1 / WMEM_WATCH_WORD_BITS;
	for (w = w0; w <= w1; w++) {
		unsigned lo = (w == w0) ? (unsigned)(p0 % WMEM_WATCH_WORD_BITS) : 0u;
		unsigned hi = (w == w1) ? (unsigned)(p1 % WMEM_WATCH_WORD_BITS) : (WMEM_WATCH_WORD_BITS - 1u);
		wmem_watch_word mask = wmem_word_range_mask(lo, hi);
		if ((__atomic_load_n(&mem_guard_bits[w], __ATOMIC_ACQUIRE) & mask) != 0u)
			return 1;
	}
	return 0;
}

int32_t CTIL_N(host_mem_guard)(uint32_t ea, uint32_t size, uint8_t on)
{
	uint32_t page = (uint32_t)sysconf(_SC_PAGESIZE);
	int alias_wmem;
	uint64_t p0, p1, k, n4k, w4k;
	uint64_t stack_newly_mg[64];
	uint64_t *newly_mg = stack_newly_mg;
	uint64_t stack_newly_na[64];
	uint64_t *newly_na = stack_newly_na;
	if (size == 0)
		return 0;
	if (!CTIL_N(mem) || !CTIL_N(mem_fault) || ((ea | size) & (page - 1u)) ||
	    (uint64_t)ea + (uint64_t)size - 1u > (uint64_t)CTIL_MEM_TOP || !mem_has(ea, size))
		return -1;
	if (on && !__atomic_load_n(&guard_on, __ATOMIC_ACQUIRE) && guard_install() != 0)
		return -1;
	alias_wmem = (CTIL_N(wmem) && CTIL_N(mem) == CTIL_N(wmem));
	p0 = (uint64_t)ea >> 12;
	p1 = ((uint64_t)ea + (uint64_t)size - 1u) >> 12;
	n4k = (p1 - p0) + 1u;
	w4k = (n4k + 63u) >> 6;
	if (on) {
		if (w4k <= 64u) {
			memset(stack_newly_mg, 0, (size_t)w4k * sizeof(uint64_t));
		} else {
			newly_mg = (uint64_t *)calloc((size_t)w4k, sizeof(uint64_t));
			if (!newly_mg)
				return -1;
		}
		if (alias_wmem) {
			if (w4k <= 64u) {
				memset(stack_newly_na, 0, (size_t)w4k * sizeof(uint64_t));
			} else {
				newly_na = (uint64_t *)calloc((size_t)w4k, sizeof(uint64_t));
				if (!newly_na) {
					if (newly_mg != stack_newly_mg)
						free(newly_mg);
					return -1;
				}
			}
		}
	}
	pthread_mutex_lock(&mem_guard_lock);
	if (alias_wmem)
		pthread_mutex_lock(&wmem_watch_lock);
	if (on) {
		for (k = p0; k <= p1; k++) {
			if (!mem_guard_bit_test(k)) {
				uint64_t rel = k - p0;
				newly_mg[rel >> 6] |= UINT64_C(1) << (rel & 63u);
				__atomic_fetch_or(&mem_guard_bits[k / WMEM_WATCH_WORD_BITS], wmem_bit_mask(k), __ATOMIC_RELEASE);
			}
		}
		__atomic_store_n(&mem_guard_active, 1u, __ATOMIC_RELEASE);
		if (alias_wmem) {
			for (k = p0; k <= p1; k++) {
				if (!wmem_bit_test(wmem_noaccess_bits, k)) {
					uint64_t rel = k - p0;
					newly_na[rel >> 6] |= UINT64_C(1) << (rel & 63u);
					wmem_bit_set(wmem_noaccess_bits, k);
				}
				wmem_bit_clear(wmem_armed_bits, k);
				wmem_bit_clear(wmem_was_armed_bits, k);
			}
		}
		__atomic_thread_fence(__ATOMIC_SEQ_CST);
		if (alias_wmem)
			wmem_watch_wait_no_faults();
	}
	if (mprotect(CTIL_MEM_PTR(ea), size, on ? PROT_NONE : PROT_READ | PROT_WRITE) != 0) {
		if (on) {
			for (k = p0; k <= p1; k++) {
				uint64_t rel = k - p0;
				if (newly_mg[rel >> 6] & (UINT64_C(1) << (rel & 63u)))
					__atomic_fetch_and(&mem_guard_bits[k / WMEM_WATCH_WORD_BITS], ~wmem_bit_mask(k), __ATOMIC_RELEASE);
				if (alias_wmem && (newly_na[rel >> 6] & (UINT64_C(1) << (rel & 63u))))
					wmem_bit_clear(wmem_noaccess_bits, k);
			}
		}
		if (alias_wmem)
			pthread_mutex_unlock(&wmem_watch_lock);
		pthread_mutex_unlock(&mem_guard_lock);
		if (newly_mg != stack_newly_mg)
			free(newly_mg);
		if (newly_na != stack_newly_na)
			free(newly_na);
		return -1;
	}
	if (!on) {
		for (k = p0; k <= p1; k++) {
			__atomic_fetch_and(&mem_guard_bits[k / WMEM_WATCH_WORD_BITS], ~wmem_bit_mask(k), __ATOMIC_RELEASE);
			if (alias_wmem) {
				wmem_bit_clear(wmem_noaccess_bits, k);
				wmem_bit_clear(wmem_armed_bits, k);
			}
		}
		if (alias_wmem && __atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u)
			wmem_watch_note_write((uint64_t)ea, (uint64_t)size);
	}
	if (alias_wmem)
		pthread_mutex_unlock(&wmem_watch_lock);
	pthread_mutex_unlock(&mem_guard_lock);
	if (newly_mg != stack_newly_mg)
		free(newly_mg);
	if (newly_na != stack_newly_na)
		free(newly_na);
	return 0;
}

int32_t CTIL_N(host_wmem_guard)(uint64_t ea, uint64_t size, uint8_t on)
{
	uint64_t page = (uint64_t)sysconf(_SC_PAGESIZE);
	uint64_t p0, p1, k;
	if (size == 0)
		return 0;
	if (!wmem_ea_in_reserved(ea, size) || !CTIL_N(wmem_fault) || ((ea | size) & (page - 1)))
		return -1;
	if (on && !__atomic_load_n(&guard_on, __ATOMIC_ACQUIRE) && guard_install() != 0)
		return -1;
	p0 = ea >> 12;
	p1 = (ea + size - 1u) >> 12;
	pthread_mutex_lock(&wmem_watch_lock);
	if (on) {
#if !CTIL_WMEM_NATIVE
		if (p1 >= WMEM_WATCH_BITSET_PAGES)
			__atomic_store_n(&wmem_guard_hi_active, 1u, __ATOMIC_RELEASE);
#endif
		for (k = p0; k <= p1; k++) {
			wmem_bit_set(wmem_noaccess_bits, k);
			wmem_bit_clear(wmem_armed_bits, k);
			wmem_bit_clear(wmem_was_armed_bits, k);
		}
		__atomic_thread_fence(__ATOMIC_SEQ_CST);
		wmem_watch_wait_no_faults();
	}
	if (mprotect(wmem_ptr(ea), (size_t)size, on ? PROT_NONE : PROT_READ | PROT_WRITE) != 0) {
		if (on) {
			for (k = p0; k <= p1; k++)
				wmem_bit_clear(wmem_noaccess_bits, k);
		}
		pthread_mutex_unlock(&wmem_watch_lock);
		return -1;
	}
	if (!on) {
		for (k = p0; k <= p1; k++) {
			wmem_bit_clear(wmem_noaccess_bits, k);
			wmem_bit_clear(wmem_armed_bits, k);
		}
		if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u)
			wmem_watch_note_write(ea, size);
	}
	pthread_mutex_unlock(&wmem_watch_lock);
	return 0;
}

uint8_t CTIL_N(host_mem_plain_p)(uint32_t ea, uint32_t len, uint8_t write)
{
	uint64_t p0, p1;
	if (len == 0u)
		return 1u;
#if !defined(CTIL_MEM_REGIONS) && !defined(CTIL_MEM_PLACE)
	if (!CTIL_N(mem))
		return 0u;
#endif
	if ((uint64_t)ea + (uint64_t)len - 1u > (uint64_t)CTIL_MEM_TOP || !mem_has(ea, len))
		return 0u;
#if defined(CTIL_MEM_PLACE)
	{
		const struct CTIL_N(mem_place) *pl = &CTIL_N(mem_places)[ea >> 28];
		uint32_t off = ea & 0x0FFFFFFFu;
		if (pl->base == 0 || (uint64_t)off + (uint64_t)len - 1u > (uint64_t)pl->mask)
			return 0u;
	}
#endif
	p0 = (uint64_t)ea >> 12;
	p1 = ((uint64_t)ea + (uint64_t)len - 1u) >> 12;
#if CTIL_SOFT_ALIAS
	{
		uint8_t **tab = __atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE);
		if (tab != NULL) {
			uint64_t k;
			for (k = p0; k <= p1; k++) {
				if (__atomic_load_n(&tab[k], __ATOMIC_ACQUIRE) != NULL)
					return 0u;
			}
		}
	}
#endif
	if (__atomic_load_n(&mem_guard_active, __ATOMIC_ACQUIRE) != 0u && mem_guard_any(p0, p1))
		return 0u;
	if (CTIL_N(wmem) && CTIL_N(mem) == CTIL_N(wmem)) {
		if (wmem_noaccess_any(p0, p1))
			return 0u;
		if (write != 0u && __atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u &&
		    wmem_any_armed_or_arming(p0, p1))
			return 0u;
	}
	if (write != 0u) {
		uint8_t *shut = PAGE_WATCH_LOAD(&mem_watch.shut);
		if (shut != NULL) {
			uint64_t first, last, pg;
			if (page_watch_span(&mem_watch, ea, len, &first, &last)) {
				for (pg = first; pg <= last; pg++) {
					if (PAGE_WATCH_LOAD(&shut[pg]) != 0u)
						return 0u;
				}
			}
		}
	}
	return 1u;
}

uint8_t CTIL_N(host_wmem_plain_p)(uint64_t ea, uint64_t len, uint8_t write)
{
	uint64_t p0, p1;
	if (len == 0u)
		return 1u;
#if CTIL_WMEM_NATIVE
	(void)write;
	return (ea != 0u && len <= UINT64_MAX - ea) ? 1u : 0u;
#else
	if (!wmem_ea_in_reserved(ea, len))
		return 0u;
	p0 = ea >> 12;
	p1 = (ea + len - 1u) >> 12;
#if CTIL_SOFT_ALIAS
	{
		uint8_t ***l1 = __atomic_load_n(&CTIL_N(wmem_soft), __ATOMIC_ACQUIRE);
		if (l1 != NULL) {
			uint64_t k;
			for (k = p0; k <= p1; k++) {
				size_t i1 = (size_t)(k >> 12);
				if (i1 < CTIL_N(wmem_soft_n)) {
					uint8_t **l2 = __atomic_load_n(&l1[i1], __ATOMIC_ACQUIRE);
					if (l2 != NULL && __atomic_load_n(&l2[k & 4095u], __ATOMIC_ACQUIRE) != NULL)
						return 0u;
				}
			}
		}
	}
#endif
	if (p1 >= WMEM_WATCH_BITSET_PAGES && __atomic_load_n(&wmem_guard_hi_active, __ATOMIC_ACQUIRE) != 0u)
		return 0u;
	if (wmem_noaccess_any(p0, p1))
		return 0u;
	if (write != 0u && __atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u &&
	    wmem_any_armed_or_arming(p0, p1))
		return 0u;
	return 1u;
#endif
}

uint32_t CTIL_N(host_wmem_watch_supported)(void)
{
	return (wmem_reserved && wmem_size > 0) ? 1u : 0u;
}

static int unix_wmem_watch_arm_runs_locked(uint64_t pg_start, uint64_t pg_end, uint64_t page, int is_rearm)
{
	uint64_t sp0 = pg_start >> 12;
	uint64_t sp1 = (pg_end - 1u) >> 12;
	int attempt;

	for (attempt = 0; attempt < (is_rearm ? 1 : 3); attempt++) {
		uint64_t cur = pg_start;
		int rolled_back = 0;

		if (!is_rearm && wmem_noaccess_any(sp0, sp1))
			return -1;

		while (cur < pg_end) {
			uint64_t run_start, run_end, run_sp0, run_sp1, sp;
			wmem_watch_word c0;
			while (cur < pg_end) {
				uint64_t c_sp0 = cur >> 12;
				uint64_t c_sp1 = (cur + page - 1u) >> 12;
				if (wmem_bits_all_armed_and_accessible(c_sp0, c_sp1)) {
					cur += page;
					continue;
				}
				if (is_rearm && wmem_noaccess_any(c_sp0, c_sp1)) {
					cur += page;
					continue;
				}
				break;
			}
			if (cur >= pg_end)
				break;
			run_start = cur;
			while (cur < pg_end) {
				uint64_t c_sp0 = cur >> 12;
				uint64_t c_sp1 = (cur + page - 1u) >> 12;
				if (wmem_bits_all_armed_and_accessible(c_sp0, c_sp1))
					break;
				if (wmem_noaccess_any(c_sp0, c_sp1)) {
					if (!is_rearm)
						return -1;
					break;
				}
				cur += page;
			}
			run_end = cur;
			if (run_end <= run_start)
				continue;
			run_sp0 = run_start >> 12;
			run_sp1 = (run_end - 1u) >> 12;
			c0 = __atomic_load_n(&wmem_watch_clock, __ATOMIC_SEQ_CST);
			if (!is_rearm) {
				for (sp = run_sp0; sp <= run_sp1; sp++)
					wmem_bit_set(wmem_was_armed_bits, sp);
				__atomic_thread_fence(__ATOMIC_SEQ_CST);
			}
			if (mprotect(wmem_ptr(run_start), (size_t)(run_end - run_start), PROT_READ) != 0)
				return is_rearm ? 0 : -1;
			/* Set wmem_armed_bits with RELEASE strictly AFTER mprotect succeeds.
			 * Gate lock-free fast-path readers with wmem_arming_seq across rollback. */
			wmem_arming_begin();
			for (sp = run_sp0; sp <= run_sp1; sp++)
				wmem_bit_set(wmem_armed_bits, sp);
			__atomic_thread_fence(__ATOMIC_SEQ_CST);
			wmem_watch_wait_no_faults();
			if (wmem_watch_written_since(run_start, run_end - run_start, c0) != 0u) {
				for (sp = run_sp0; sp <= run_sp1; sp++) {
					if (wmem_watch_written_since(sp << 12, 4096u, c0) != 0u) {
						wmem_bit_clear(wmem_armed_bits, sp);
						wmem_rearm_hint_set(sp << 12);
						rolled_back = 1;
					}
				}
			}
			wmem_arming_end();
		}
		if (!rolled_back || is_rearm)
			return 0;
	}
	return -1;
}

static int unix_wmem_rearm_cb(void *ctx, uint64_t pa, uint64_t bytes)
{
	uint64_t page = unix_wmem_page_size();
	uint64_t pg_start, pg_end;
	int rc;
	(void)ctx;
	if (bytes == 0u || !wmem_reserved || !__atomic_load_n(&guard_on, __ATOMIC_ACQUIRE))
		return 0;
	if (pa >= wmem_size || bytes > wmem_size - pa)
		return 0;
	pg_start = pa & ~(page - 1u);
	pg_end = (pa + bytes + page - 1u) & ~(page - 1u);
	if (pg_end < pg_start || !wmem_ea_in_reserved(pg_start, pg_end - pg_start) || pg_end > WMEM_WATCH_BITSET_MAX_PA)
		return 0;
	pthread_mutex_lock(&wmem_watch_lock);
	rc = unix_wmem_watch_arm_runs_locked(pg_start, pg_end, page, 1);
	pthread_mutex_unlock(&wmem_watch_lock);
	return rc;
}

static uint32_t unix_wmem_rearm_mode(void)
{
	int i;
	if (CTIL_N(argv)) {
		for (i = 1; i < CTIL_N(argc) && CTIL_N(argv)[i]; i++) {
			if (strcmp(CTIL_N(argv)[i], "--") == 0)
				break;
			if (strcmp(CTIL_N(argv)[i], "--deterministic") == 0)
				return ASYNC_SUBMIT_MODE_DETERMINISTIC;
		}
	}
	return 0u;
}

int32_t CTIL_N(host_wmem_watch_arm)(uint64_t pa, uint64_t bytes)
{
	uint64_t page = unix_wmem_page_size();
	uint64_t pg_start, pg_end, sp0, sp1;
	int rc;
	if (bytes == 0)
		return 0;
	if (!wmem_reserved || pa >= wmem_size || bytes > wmem_size - pa)
		return -1;
	pg_start = pa & ~(page - 1u);
	pg_end = (pa + bytes + page - 1u) & ~(page - 1u);
	if (pg_end < pg_start || !wmem_ea_in_reserved(pg_start, pg_end - pg_start) || pg_end > WMEM_WATCH_BITSET_MAX_PA)
		return -1;
	sp0 = pg_start >> 12;
	sp1 = (pg_end - 1u) >> 12;
	/* Lock-free fast path: already armed, accessible, and no arming rollback in flight. */
	if (__atomic_load_n(&guard_on, __ATOMIC_ACQUIRE) &&
	    wmem_fast_armed_check(sp0, sp1)) {
		if (__atomic_load_n(&unix_wmem_rearm_init, __ATOMIC_ACQUIRE))
			async_wmem_watch_poke(&unix_wmem_rearm);
		return 0;
	}
	if (!__atomic_load_n(&guard_on, __ATOMIC_ACQUIRE) && guard_install() != 0)
		return -1;
	pthread_mutex_lock(&wmem_watch_lock);
	if (!__atomic_load_n(&unix_wmem_rearm_init, __ATOMIC_ACQUIRE)) {
		(void)async_wmem_watch_start(&unix_wmem_rearm, unix_wmem_rearm_cb, NULL, NULL,
					     page, wmem_size, unix_wmem_rearm_mode());
		atexit(unix_wmem_rearm_shutdown);
		__atomic_store_n(&unix_wmem_rearm_init, 1, __ATOMIC_RELEASE);
	}
	__atomic_store_n(&wmem_watch_active, 1u, __ATOMIC_RELEASE);
	rc = unix_wmem_watch_arm_runs_locked(pg_start, pg_end, page, 0);
	pthread_mutex_unlock(&wmem_watch_lock);
	if (__atomic_load_n(&unix_wmem_rearm.running, __ATOMIC_ACQUIRE)) {
		uint32_t cur_mode = unix_wmem_rearm_mode();
		if (cur_mode != 0u)
			async_wmem_watch_set_mode(&unix_wmem_rearm, cur_mode);
	}
	if (rc == 0)
		async_wmem_watch_poke(&unix_wmem_rearm);
	return rc;
}

uint64_t CTIL_N(host_wmem_watch_clock)(void)
{
	return wmem_watch_clock_read();
}

uint32_t CTIL_N(host_wmem_watch_written_since_p)(uint64_t pa, uint64_t bytes, uint64_t since)
{
	return wmem_watch_written_since(pa, bytes, since);
}

void CTIL_N(host_wmem_watch_note_write)(uint64_t pa, uint64_t bytes)
{
	if (__atomic_load_n(&wmem_watch_active, __ATOMIC_ACQUIRE) != 0u)
		wmem_watch_note_write(pa, bytes);
}

void CTIL_N(host_wmem_watch_reset)(void)
{
	wmem_watch_reset_all();
}

uint64_t CTIL_N(host_page_size)(void)
{
	long ps = sysconf(_SC_PAGESIZE);
	if (ps >= 4096 && (ps & (ps - 1)) == 0)
		return (uint64_t)ps;
	fprintf(stderr, "host: sysconf(_SC_PAGESIZE) returned %ld, using 4096 bytes\n", ps);
	return 4096u;
}

/* guest memory is mapped again (a state load): no range is shared, and no alias is left */
static void fmem_forget(void)
{
	unsigned i;
#if CTIL_SOFT_ALIAS
	pthread_mutex_lock(&alias_lock);
	if (CTIL_N(fmem_soft)) {
		uint8_t **tab = CTIL_N(fmem_soft);
		size_t host_page = (size_t)sysconf(_SC_PAGESIZE);
		size_t bytes = (((size_t)(CTIL_MEM_SIZE >> 12) * sizeof(uint8_t *)) + host_page - 1) & ~(host_page - 1);
		__atomic_store_n(&CTIL_N(fmem_soft), (uint8_t **)NULL, __ATOMIC_RELEASE);
		munmap(tab, bytes);
	}
	soft_pool_reset(&fmem_pool);
	pthread_mutex_unlock(&alias_lock);
#endif
	for (i = 0; i < fmem_nshared; i++)
		close(fmem_shared[i].fd);
	fmem_nshared = 0;
	fmem_gen++;
	mem_watch_twice(0, 0xFFFFFFFFu, 0);
}

/* the compare-and-swaps the host cannot do in one instruction (unix.h) */
static pthread_mutex_t cas_lock = PTHREAD_MUTEX_INITIALIZER;
void CTIL_N(host_cas_lock)(void) { pthread_mutex_lock(&cas_lock); }
void CTIL_N(host_cas_unlock)(void) { pthread_mutex_unlock(&cas_lock); }

/* the lines' stripes: 4096 cache-line-padded spin locks + atomic 64-bit generation counters */
#include "../common/linestripe.h"

uint8_t CTIL_N(host_wmem_cas128)(uint64_t ea, uint64_t oldlo, uint64_t oldhi, uint64_t newlo, uint64_t newhi)
{
	uint8_t r;
#if !defined(CTIL_FORCE_CAS128_FALLBACK) && defined(__xspe_cc__)
	if (!(ea & 15)) {
		uint64_t exp[2] = { oldlo, oldhi };
		return (uint8_t)__builtin_cbc_cas128((void *)CTIL_N(wmem_at)(ea), exp, newlo, newhi);
	}
#elif !defined(CTIL_FORCE_CAS128_FALLBACK) && defined(__x86_64__) && !(defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
	if (!(ea & 15)) {
		/* cmpxchg16b: RDX:RAX the old value, RCX:RBX the new, ZF on success */
		uint64_t lo = oldlo, hi = oldhi;
		__asm__ __volatile__("lock cmpxchg16b %1\n\tsete %0"
				     : "=q"(r), "+m"(*(volatile uint64_t(*)[2])(void *)CTIL_N(wmem_at)(ea)), "+a"(lo), "+d"(hi)
				     : "b"(newlo), "c"(newhi)
				     : "cc", "memory");
		return r;
	}
#elif !defined(CTIL_FORCE_CAS128_FALLBACK) && defined(__GCC_HAVE_SYNC_COMPARE_AND_SWAP_16) && !(defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
	if (!(ea & 15)) {
		unsigned __int128 exp = ((unsigned __int128)oldhi << 64) | (unsigned __int128)oldlo;
		unsigned __int128 des = ((unsigned __int128)newhi << 64) | (unsigned __int128)newlo;
		return __sync_bool_compare_and_swap((unsigned __int128 *)(void *)CTIL_N(wmem_at)(ea), exp, des) ? 1u : 0u;
	}
#endif
	CTIL_N(host_cas_lock)();
	r = CTIL_N(host_wmem_read64)(ea) == oldlo && CTIL_N(host_wmem_read64)(ea + 8) == oldhi;
	if (r) {
		CTIL_N(host_wmem_write64)(ea, newlo);
		CTIL_N(host_wmem_write64)(ea + 8, newhi);
	}
	CTIL_N(host_cas_unlock)();
	return r;
}

CTIL_N(u128) CTIL_N(host_wmem_cmpxchg128)(uint64_t ea, CTIL_N(u128) v, CTIL_N(u128) c)
{
	CTIL_N(u128) old;
#if !defined(CTIL_FORCE_CAS128_FALLBACK) && defined(__xspe_cc__)
	if (!(ea & 15)) {
		uint64_t exp[2] = { c.lo, c.hi };
		(void)__builtin_cbc_cas128((void *)CTIL_N(wmem_at)(ea), exp, v.lo, v.hi);
		return CTIL_N(mk128)(exp[1], exp[0]);
	}
#elif !defined(CTIL_FORCE_CAS128_FALLBACK) && defined(__x86_64__) && !(defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
	if (!(ea & 15)) {
		/* cmpxchg16b: RDX:RAX the compare value, RCX:RBX the new; RDX:RAX what the bytes held after it */
		uint64_t lo = c.lo, hi = c.hi;
		__asm__ __volatile__("lock cmpxchg16b %0"
				     : "+m"(*(volatile uint64_t(*)[2])(void *)CTIL_N(wmem_at)(ea)), "+a"(lo), "+d"(hi)
				     : "b"(v.lo), "c"(v.hi)
				     : "cc", "memory");
		return CTIL_N(mk128)(hi, lo);
	}
#elif !defined(CTIL_FORCE_CAS128_FALLBACK) && defined(__GCC_HAVE_SYNC_COMPARE_AND_SWAP_16) && !(defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__)
	if (!(ea & 15)) {
		unsigned __int128 exp = ((unsigned __int128)c.hi << 64) | (unsigned __int128)c.lo;
		unsigned __int128 des = ((unsigned __int128)v.hi << 64) | (unsigned __int128)v.lo;
		unsigned __int128 got = __sync_val_compare_and_swap((unsigned __int128 *)(void *)CTIL_N(wmem_at)(ea), exp, des);
		return CTIL_N(mk128)((uint64_t)(got >> 64), (uint64_t)got);
	}
#endif
	CTIL_N(host_cas_lock)();
	old = CTIL_N(host_wmem_read128)(ea);
	if (old.lo == c.lo && old.hi == c.hi)
		CTIL_N(host_wmem_write128)(ea, v);
	CTIL_N(host_cas_unlock)();
	return old;
}

void CTIL_N(host_wmem_cmpxchg128_at)(uint64_t ea, const void *v, const void *c, void *old)
{
	CTIL_N(u128) value, expected, previous;
	memcpy(&value, v, sizeof value);
	memcpy(&expected, c, sizeof expected);
	previous = CTIL_N(host_wmem_cmpxchg128)(ea, value, expected);
	memcpy(old, &previous, sizeof previous);
}

/* N bytes at EA, a range that runs past the top: a byte at a time, as the reference does (past a window's
 * top the first byte stops the program; the whole 32-bit space wraps to offset 0) */
void CTIL_N(host_mem_get_wrapped)(uint8_t *dst, uint32_t ea, uint32_t n)
{
	uint32_t k;
	for (k = 0; k < n; k++)
		dst[k] = CTIL_N(host_mem_read8)((uint32_t)(ea + k));
}

void CTIL_N(host_mem_put_wrapped)(const uint8_t *src, uint32_t ea, uint32_t n)
{
	uint32_t k;
	for (k = 0; k < n; k++)
		CTIL_N(host_mem_write8)((uint32_t)(ea + k), src[k]);
}

uint64_t CTIL_N(host_mem_hash)(uint32_t ea, uint32_t bytes)
{
	/* eight bytes a step (the first byte lowest), then the bytes past the last group (FNV-1a), as
	   the description's reference: one load a step where the range does not run past the top */
	uint64_t h = 0xCBF29CE484222325ull, w;
	uint32_t i = 0, k;
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
	if (CTIL_MEM_RANGE_FITS(ea, bytes)) {
		const uint8_t *p = CTIL_N(mem_span)(ea, bytes);
		if (p) {
			for (; i + 8 <= bytes; i += 8) {
				memcpy(&w, p + i, 8);
				h = (h ^ w) * 0x9E3779B97F4A7C15ull;
				h ^= h >> 32;
			}
		}
	}
#endif
	for (; i + 8 <= bytes; i += 8) {
		w = 0;
		for (k = 0; k < 8; k++)
			w |= (uint64_t)*CTIL_N(mem_at)((uint32_t)(ea + i + k)) << (8 * k);
		h = (h ^ w) * 0x9E3779B97F4A7C15ull;
		h ^= h >> 32;
	}
	for (; i < bytes; i++)
		h = (h ^ *CTIL_N(mem_at)((uint32_t)(ea + i))) * 0x100000001B3ull;
	return h;
}

void CTIL_N(host_mem_zero)(uint32_t ea, uint32_t bytes)
{
	/* memset where it fits in the memory, else a byte at a time (the wrap, a window's top) */
	if (bytes != 0 && bytes - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(ea, bytes)) {
		uint8_t *p = CTIL_N(mem_span)(ea, bytes);
		if (__builtin_expect(p != NULL, 1)) {
			memset(p, 0, bytes);
			return;
		}
		while (bytes > 0) {
			uint32_t chunk = 4096u - (ea & 4095u);
			if (chunk > bytes)
				chunk = bytes;
			memset(CTIL_N(mem_at)(ea), 0, chunk);
			ea += chunk;
			bytes -= chunk;
		}
		return;
	}
	while (bytes-- > 0)
		*CTIL_N(mem_at)(ea++) = 0;
}

void CTIL_N(host_mem_move)(uint32_t dst, uint32_t src, uint32_t bytes)
{
	/* memmove where both spans fit in guest memory, page-chunked on soft aliases, else byte loop */
	if (bytes == 0 || dst == src)
		return;
	if (bytes - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(dst, bytes) && CTIL_MEM_FITS(src, bytes)) {
		uint8_t *pd = CTIL_N(mem_span)(dst, bytes);
		uint8_t *ps = CTIL_N(mem_span)(src, bytes);
		if (__builtin_expect(pd != NULL && ps != NULL, 1)) {
			memmove(pd, ps, bytes);
			return;
		}
		if (dst > src && (uint32_t)(dst - src) < bytes) {
			uint32_t de = (uint32_t)(dst + bytes), se = (uint32_t)(src + bytes);
			while (bytes > 0) {
				uint32_t cd = (de & 4095u) ? (de & 4095u) : 4096u;
				uint32_t cs = (se & 4095u) ? (se & 4095u) : 4096u;
				uint32_t chunk = cd < cs ? cd : cs;
				if (chunk > bytes)
					chunk = bytes;
				de -= chunk;
				se -= chunk;
				memmove(CTIL_N(mem_at)(de), CTIL_N(mem_at)(se), chunk);
				bytes -= chunk;
			}
			return;
		}
		while (bytes > 0) {
			uint32_t cd = 4096u - (dst & 4095u);
			uint32_t cs = 4096u - (src & 4095u);
			uint32_t chunk = cd < cs ? cd : cs;
			if (chunk > bytes)
				chunk = bytes;
			memmove(CTIL_N(mem_at)(dst), CTIL_N(mem_at)(src), chunk);
			dst += chunk;
			src += chunk;
			bytes -= chunk;
		}
		return;
	}
	if (dst > src && (uint32_t)(dst - src) < bytes) {
		while (bytes-- > 0)
			*CTIL_N(mem_at)((uint32_t)(dst + bytes)) = *CTIL_N(mem_at)((uint32_t)(src + bytes));
	} else {
		uint32_t i;
		for (i = 0; i < bytes; i++)
			*CTIL_N(mem_at)((uint32_t)(dst + i)) = *CTIL_N(mem_at)((uint32_t)(src + i));
	}
}

/* ---- the thread machinery's host mode (src/core/sched/host.lisp) ---- */

/* the slots (src/core/sched/table.lisp, THREAD-MAX), the run loop, then the units
   (UNIT-MAX: what runs without a guest thread, the PS3's SPUs) */
#define SCHED_SLOTS 256
#define SCHED_UNITS 24
#define SCHED_WHO (SCHED_SLOTS + 1 + SCHED_UNITS)

/* the entry of a guest thread's host thread; weak: a program without the
   machinery has none, and never starts a thread */
#if defined(__APPLE__)
__attribute__((weak)) void CTIL_N(sched_thread)(uint32_t slot) { (void)slot; }
#elif defined(__GNUC__) || defined(__xspe_cc__)
__attribute__((weak))
void CTIL_N(sched_thread)(uint32_t slot);
#else
void CTIL_N(sched_thread)(uint32_t slot);
#endif

static pthread_mutex_t sched_lock = PTHREAD_MUTEX_INITIALIZER;
/* the wait and the wakes below are here for a host with no sleep on a word: elsewhere src/hostisa/wait/wordbody.lisp has
 * them, on words of its own */
#ifndef CTIL_HOST_BODY_HOST_SCHED_WAIT
static pthread_cond_t sched_cond[SCHED_WHO];
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
static uint32_t sched_ulock_seq[SCHED_WHO];
#endif
#define SCHED_WAIT_WORDS ((SCHED_WHO + 63) / 64)
static uint32_t sched_waiters[SCHED_WHO];
static uint64_t sched_wait_mask[SCHED_WAIT_WORDS];
static pthread_once_t sched_once = PTHREAD_ONCE_INIT;

static unsigned sched_ctz64(uint64_t x)
{
#if defined(__GNUC__) || defined(__clang__)
	return (unsigned)__builtin_ctzll(x);
#else
	unsigned n = 0;
	while ((x & 1u) == 0u) {
		x >>= 1;
		n++;
	}
	return n;
#endif
}

static void sched_waiter_enter(uint32_t who)
{
	if (sched_waiters[who]++ == 0)
		sched_wait_mask[who >> 6] |= (uint64_t)1u << (who & 63u);
}

static void sched_waiter_leave(uint32_t who)
{
	if (sched_waiters[who] > 0 && --sched_waiters[who] == 0)
		sched_wait_mask[who >> 6] &= ~((uint64_t)1u << (who & 63u));
}

/* the condition variables wait on the monotonic clock */
static void sched_init(void)
{
	pthread_condattr_t a;
	int i;
	pthread_condattr_init(&a);
#if !defined(__APPLE__)
	pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
#endif
	for (i = 0; i < SCHED_WHO; i++)
		pthread_cond_init(&sched_cond[i], &a);
	pthread_condattr_destroy(&a);
}
#endif /* CTIL_HOST_BODY_HOST_SCHED_WAIT */

/* the who of this host thread: its slot, a unit's, or the run loop's (SCHED_SLOTS) for the binary's own thread */
static __thread uint32_t sched_self_1; /* the who + 1, 0: the run loop */

static void *sched_main(void *arg)
{
	sched_self_1 = (uint32_t)(uintptr_t)arg + 1u;
	/* the x87's precision control is per thread (ctilrt.h) */
	CTIL_N(fpu_init)();
	CTIL_N(sched_thread)((uint32_t)(uintptr_t)arg);
	if ((uint32_t)(uintptr_t)arg < SCHED_SLOTS)
		__atomic_sub_fetch(&sched_live, 1, __ATOMIC_RELEASE);
	return NULL;
}

uint32_t CTIL_N(host_sched_self)(void) { return sched_self_1 ? sched_self_1 - 1u : SCHED_SLOTS; }

int32_t CTIL_N(host_sched_start)(uint32_t slot)
{
	pthread_t t;
	pthread_attr_t a;
	int r;
	/* a guest thread's slot, or a unit's (after the run loop's) */
	if (slot == SCHED_SLOTS || slot >= SCHED_WHO || !CTIL_N(sched_thread))
		return -1;
#ifndef CTIL_HOST_BODY_HOST_SCHED_WAIT
	pthread_once(&sched_once, sched_init);
#endif
	pthread_attr_init(&a);
	pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
	pthread_attr_setstacksize(&a, (size_t)8 << 20);   /* the interpreter recurses little, the HLE some */
	/* a unit's host thread (after SCHED_SLOTS) rests while a state is made, and has no place in the guest's code */
	if (slot < SCHED_SLOTS)
		__atomic_add_fetch(&sched_live, 1, __ATOMIC_ACQ_REL);
	r = pthread_create(&t, &a, sched_main, (void *)(uintptr_t)slot);
	if (r != 0 && slot < SCHED_SLOTS)
		__atomic_sub_fetch(&sched_live, 1, __ATOMIC_RELEASE);
	pthread_attr_destroy(&a);
	return r == 0 ? 0 : -1;
}

/* the calling thread's CPUs: bit n of LO (n < 64) or of HI (n - 64), the placement's of src/core/cputopo.lisp.
   Linux: sched_setaffinity (pid 0 = calling thread); FreeBSD: cpuset_setaffinity;
   macOS/iOS: pthread_set_qos_class_self_np mapped from probed perflevel cluster masks;
   -1 where the system has no affinity or refuses the set */
int32_t CTIL_N(host_sched_affinity)(uint64_t lo, uint64_t hi)
{
#if defined(__linux__)
	unsigned long m[128 / (8 * sizeof(unsigned long))];
	size_t k;
	for (k = 0; k < sizeof m / sizeof *m; k++) {
		unsigned bit = (unsigned)(k * 8 * sizeof(unsigned long));
		m[k] = (unsigned long)(bit < 64 ? lo >> bit : hi >> (bit - 64));
	}
	return syscall(SYS_sched_setaffinity, 0, sizeof m, m) == 0 ? 0 : -1;
#elif defined(__FreeBSD__)
	cpuset_t set;
	int n;
	CPU_ZERO(&set);
	for (n = 0; n < 128 && n < CPU_SETSIZE; n++)
		if (n < 64 ? (lo >> n) & 1 : (hi >> (n - 64)) & 1)
			CPU_SET(n, &set);
	return cpuset_setaffinity(CPU_LEVEL_WHICH, CPU_WHICH_TID, -1, sizeof set, &set) == 0 ? 0 : -1;
#elif defined(__APPLE__)
	int tier;
	if ((lo | hi) == 0)
		return -1;
	(void)CTIL_N(host_cputopo_probe)();
	tier = ctil_apple_qos_tier_for_mask(lo, hi);
	if (tier == 2)
		return pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0) == 0 ? 0 : -1;
	if (tier == 1)
		return pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0) == 0 ? 0 : -1;
	if (tier == 3)
		return pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0) == 0 ? 0 : -1;
	return 0;
#else
	(void)lo, (void)hi;
	return -1;
#endif
}

/* runnable host threads for this process: respects the OS affinity mask (sched_getaffinity /
 * cpuset_getaffinity), falling back to sysconf(_SC_NPROCESSORS_ONLN); 1 under CTIL_ONE_THREAD */
uint32_t CTIL_N(host_sched_threads)(void)
{
#ifdef CTIL_ONE_THREAD
	return 1u;
#else
#if defined(__linux__) && defined(SYS_sched_getaffinity)
	unsigned long m[1024 / (8 * sizeof(unsigned long))];
	long r;
	memset(m, 0, sizeof m);
	r = syscall(SYS_sched_getaffinity, 0, sizeof m, m);
	if (r > 0) {
		size_t words = (size_t)r / sizeof(unsigned long), k;
		uint32_t n = 0;
		if (words > sizeof m / sizeof *m)
			words = sizeof m / sizeof *m;
		for (k = 0; k < words; k++) {
			unsigned long v = m[k];
			for (; v; v &= v - 1u)
				n++;
		}
		if (n > 0)
			return n;
	}
#elif defined(__FreeBSD__)
	cpuset_t set;
	CPU_ZERO(&set);
	if (cpuset_getaffinity(CPU_LEVEL_WHICH, CPU_WHICH_PID, -1, sizeof set, &set) == 0) {
		int n = CPU_COUNT(&set);
		if (n > 0)
			return (uint32_t)n;
	}
#endif
#ifdef _SC_NPROCESSORS_ONLN
	{
		long n = sysconf(_SC_NPROCESSORS_ONLN);
		if (n > 0)
			return (uint32_t)n;
	}
#endif
	return 1u;
#endif
}

/* 1 while this host thread holds the machine lock; a wait gives the lock up and
   has it again when it returns, so it leaves this alone */
#ifdef CTIL_HAVE_HOST_VAR_SCHED_HELD
#define sched_held CTIL_N(sched_held)
#else
static __thread uint8_t sched_held;
#endif

void CTIL_N(host_sched_lock)(void)
{
#ifndef CTIL_HOST_BODY_HOST_SCHED_WAIT
	pthread_once(&sched_once, sched_init);
#endif
	pthread_mutex_lock(&sched_lock);
	sched_held = 1;
}

void CTIL_N(host_sched_unlock)(void)
{
	sched_held = 0;
	pthread_mutex_unlock(&sched_lock);
}

#ifndef CTIL_HOST_BODY_HOST_SCHED_HELD
uint8_t CTIL_N(host_sched_held)(void) { return sched_held; }
#endif

/* CTIL_MAIN_PUMP: the main thread takes the window's events, because macOS gives them to no other thread. Another host
 * has it only in tests/lower/mainpump.c, on Linux */
#if defined(__APPLE__)
#define CTIL_MAIN_PUMP 1
#define sched_on_main() pthread_main_np()
#elif defined(CTIL_MAIN_PUMP)
#define sched_on_main() (getpid() == (pid_t)syscall(SYS_gettid))
#endif

#ifdef CTIL_MAIN_PUMP
/* for a build with no SDL window; winsdl.c's definition replaces this one */
__attribute__((weak)) void CTIL_N(host_main_pump)(void)
{
}
#endif

#ifndef CTIL_HOST_BODY_HOST_SCHED_WAIT
void CTIL_N(host_sched_wait)(uint32_t who, uint64_t usec)
{
#if !(defined(__APPLE__) && defined(CTIL_SYNC_ULOCK))
	struct timespec ts;
#endif
	if (who >= SCHED_WHO)
		return;
#ifdef CTIL_MAIN_PUMP
	/* the main thread pumps the window's events after its wait, so that wait stays short */
	const int pump = sched_on_main();
	if (pump && (!usec || usec > 16000u))
		usec = 16000u;
#endif
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	{
		uint32_t seq = __atomic_load_n(&sched_ulock_seq[who], __ATOMIC_ACQUIRE);
		uint32_t wait_us = 0u;
		if (usec)
			wait_us = usec > UINT32_MAX ? UINT32_MAX : (uint32_t)usec;
		sched_waiter_enter(who);
		sched_held = 0;
		pthread_mutex_unlock(&sched_lock);
		(void)ctil_ulock_wait32(&sched_ulock_seq[who], seq, wait_us);
		pthread_mutex_lock(&sched_lock);
		sched_held = 1;
		sched_waiter_leave(who);
	}
#ifdef CTIL_MAIN_PUMP
	if (pump) {
		CTIL_N(host_sched_unlock)();
		CTIL_N(host_main_pump)();
		CTIL_N(host_sched_lock)();
	}
#endif
#else
	if (!usec) {
		sched_waiter_enter(who);
		pthread_cond_wait(&sched_cond[who], &sched_lock);
		sched_waiter_leave(who);
		return;
	}
#if defined(__APPLE__)
	ts.tv_sec = (time_t)(usec / 1000000u);
	ts.tv_nsec = (long)(usec % 1000000u) * 1000L;
	sched_waiter_enter(who);
	pthread_cond_timedwait_relative_np(&sched_cond[who], &sched_lock, &ts);
	sched_waiter_leave(who);
#else
	clock_gettime(CLOCK_MONOTONIC, &ts);
	ts.tv_sec += (time_t)(usec / 1000000u);
	ts.tv_nsec += (long)(usec % 1000000u) * 1000;
	if (ts.tv_nsec >= 1000000000L) {
		ts.tv_sec++;
		ts.tv_nsec -= 1000000000L;
	}
	sched_waiter_enter(who);
	pthread_cond_timedwait(&sched_cond[who], &sched_lock, &ts);
	sched_waiter_leave(who);
#endif
#ifdef CTIL_MAIN_PUMP
	/* with the machine lock let go: the pump lasts as long as a window is dragged or a menu is open. A signal that
	 * comes meanwhile finds nobody asleep; the caller looks again at what it waits for before it sleeps again */
	if (pump) {
		CTIL_N(host_sched_unlock)();
		CTIL_N(host_main_pump)();
		CTIL_N(host_sched_lock)();
	}
#endif
#endif
}

#endif

#ifdef CTIL_HOST_BODY_HOST_SCHED_SIGNAL
void CTIL_N(host_sched_signal)(uint32_t who); /* for gpuown_mbox.h */
#endif
#ifndef CTIL_HOST_BODY_HOST_SCHED_SIGNAL
void CTIL_N(host_sched_signal)(uint32_t who)
{
	if (who < SCHED_WHO) {
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
		__atomic_add_fetch(&sched_ulock_seq[who], 1u, __ATOMIC_RELEASE);
		if (sched_waiters[who] > 0)
			(void)ctil_ulock_wake32(&sched_ulock_seq[who], 0);
#else
		if (sched_waiters[who] > 0)
			pthread_cond_signal(&sched_cond[who]);
#endif
	}
}

#endif

#include "../common/gpuown_mbox.h"

#ifndef CTIL_HOST_BODY_HOST_SCHED_BROADCAST
void CTIL_N(host_sched_broadcast)(void)
{
	unsigned w;
	for (w = 0; w < SCHED_WAIT_WORDS; w++) {
		uint64_t m = sched_wait_mask[w];
		while (m) {
			unsigned bit = sched_ctz64(m);
			uint32_t who = (uint32_t)(w * 64u + bit);
			m &= m - 1u;
			if (who < SCHED_WHO) {
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
				__atomic_add_fetch(&sched_ulock_seq[who], 1u, __ATOMIC_RELEASE);
				(void)ctil_ulock_wake32(&sched_ulock_seq[who], 1);
#else
				pthread_cond_broadcast(&sched_cond[who]);
#endif
			}
		}
	}
}
#endif

uint64_t CTIL_N(host_sched_usec)(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000u + (uint64_t)ts.tv_nsec / 1000u;
}

/* ---- /dev/ntsync multi-object syncpoints (src/core/sched/hosts.lisp) ---------------- */

#if !(defined(__APPLE__) && defined(CTIL_SYNC_ULOCK))
enum { NTSYNC_SLOTS = 256 };
static int ntsync_dev = -1;
static int ntsync_fds[NTSYNC_SLOTS];
static pthread_mutex_t ntsync_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t ntsync_once = PTHREAD_ONCE_INIT;

static uint32_t ntsync_refs[NTSYNC_SLOTS];
static uint8_t ntsync_closing[NTSYNC_SLOTS];

static void ntsync_init(void)
{
	int i, dev, probe;
	for (i = 0; i < NTSYNC_SLOTS; i++) {
		ntsync_fds[i] = -1;
		ntsync_refs[i] = 0;
		ntsync_closing[i] = 0;
	}
	dev = ctil_ntsync_open();
	if (dev < 0)
		return;
	/* Only report available when the kernel really creates an event object (rejects
	 * partial Linux 6.10..6.13 /dev/ntsync lacking CREATE_EVENT or mismatched ABIs). */
	probe = ctil_ntsync_create_event(dev, 0, 0);
	if (probe < 0) {
		close(dev);
		return;
	}
	close(probe);
	ntsync_dev = dev;
}

static int32_t ntsync_alloc_slot(int fd)
{
	int i;
	int32_t slot = -1;
	pthread_mutex_lock(&ntsync_lock);
	for (i = 0; i < NTSYNC_SLOTS; i++) {
		if (ntsync_fds[i] < 0 && ntsync_refs[i] == 0) {
			ntsync_fds[i] = fd;
			ntsync_closing[i] = 0;
			slot = (int32_t)i;
			break;
		}
	}
	pthread_mutex_unlock(&ntsync_lock);
	if (slot < 0)
		close(fd);
	return slot;
}

static int ntsync_acquire_fd(int32_t handle)
{
	int fd = -1;
	pthread_mutex_lock(&ntsync_lock);
	if (handle >= 0 && handle < NTSYNC_SLOTS && ntsync_fds[handle] >= 0 && !ntsync_closing[handle]) {
		ntsync_refs[handle]++;
		fd = ntsync_fds[handle];
	}
	pthread_mutex_unlock(&ntsync_lock);
	return fd;
}

static void ntsync_release_fd(int32_t handle)
{
	int close_fd = -1;
	pthread_mutex_lock(&ntsync_lock);
	if (handle >= 0 && handle < NTSYNC_SLOTS && ntsync_refs[handle] > 0) {
		ntsync_refs[handle]--;
		if (ntsync_refs[handle] == 0 && ntsync_closing[handle]) {
			close_fd = ntsync_fds[handle];
			ntsync_fds[handle] = -1;
			ntsync_closing[handle] = 0;
		}
	}
	pthread_mutex_unlock(&ntsync_lock);
	if (close_fd >= 0)
		close(close_fd);
}
#endif /* !(defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)) */

uint8_t CTIL_N(host_ntsync_avail)(void)
{
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	return 1u;
#else
	pthread_once(&ntsync_once, ntsync_init);
	return ntsync_dev >= 0 ? 1u : 0u;
#endif
}

int32_t CTIL_N(host_ntsync_event_create)(uint8_t manual, uint8_t signaled)
{
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	return ctil_usync_create_event(manual, signaled);
#else
	int fd;
	pthread_once(&ntsync_once, ntsync_init);
	if (ntsync_dev < 0)
		return -1;
	fd = ctil_ntsync_create_event(ntsync_dev, manual, signaled);
	if (fd < 0)
		return -1;
	return ntsync_alloc_slot(fd);
#endif
}

int32_t CTIL_N(host_ntsync_sem_create)(uint32_t count, uint32_t max_count)
{
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	return ctil_usync_create_sem(count, max_count);
#else
	int fd;
	pthread_once(&ntsync_once, ntsync_init);
	if (ntsync_dev < 0)
		return -1;
	fd = ctil_ntsync_create_sem(ntsync_dev, count, max_count);
	if (fd < 0)
		return -1;
	return ntsync_alloc_slot(fd);
#endif
}

int32_t CTIL_N(host_ntsync_close)(int32_t handle)
{
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	return ctil_usync_close(handle);
#else
	int close_fd = -1;
	int found = 0;
	pthread_once(&ntsync_once, ntsync_init);
	pthread_mutex_lock(&ntsync_lock);
	if (handle >= 0 && handle < NTSYNC_SLOTS && ntsync_fds[handle] >= 0 && !ntsync_closing[handle]) {
		found = 1;
		if (ntsync_refs[handle] == 0) {
			close_fd = ntsync_fds[handle];
			ntsync_fds[handle] = -1;
		} else {
			/* Defer close(fd) until the last active ioctl releases its ref. */
			ntsync_closing[handle] = 1;
		}
	}
	pthread_mutex_unlock(&ntsync_lock);
	if (!found)
		return -1;
	if (close_fd >= 0)
		close(close_fd);
	return 0;
#endif
}

int32_t CTIL_N(host_ntsync_event_set)(int32_t handle)
{
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	return ctil_usync_event_set(handle);
#else
	int fd, r;
	pthread_once(&ntsync_once, ntsync_init);
	fd = ntsync_acquire_fd(handle);
	if (fd < 0)
		return -1;
	r = ctil_ntsync_event_set(fd);
	ntsync_release_fd(handle);
	return r;
#endif
}

int32_t CTIL_N(host_ntsync_event_reset)(int32_t handle)
{
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	return ctil_usync_event_reset(handle);
#else
	int fd, r;
	pthread_once(&ntsync_once, ntsync_init);
	fd = ntsync_acquire_fd(handle);
	if (fd < 0)
		return -1;
	r = ctil_ntsync_event_reset(fd);
	ntsync_release_fd(handle);
	return r;
#endif
}

int32_t CTIL_N(host_ntsync_sem_release)(int32_t handle, uint32_t count)
{
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	return ctil_usync_sem_release(handle, count);
#else
	int fd, r;
	pthread_once(&ntsync_once, ntsync_init);
	fd = ntsync_acquire_fd(handle);
	if (fd < 0)
		return -1;
	r = ctil_ntsync_sem_release(fd, count);
	ntsync_release_fd(handle);
	return r;
#endif
}

int32_t CTIL_N(host_ntsync_wait)(uint8_t wait_all, int32_t h0, int32_t h1,
				 int32_t h2, int32_t h3, uint32_t count,
				 uint64_t timeout_us)
{
#if defined(__APPLE__) && defined(CTIL_SYNC_ULOCK)
	int32_t hs[4];
	hs[0] = h0;
	hs[1] = h1;
	hs[2] = h2;
	hs[3] = h3;
	return ctil_usync_wait(wait_all, hs, count, timeout_us);
#else
	int32_t hs[4];
	int fds[4];
	uint32_t i, acquired = 0, idx = 0;
	uint64_t timeout_ns;
	int r, ok = 1;

	pthread_once(&ntsync_once, ntsync_init);
	if (ntsync_dev < 0 || count == 0 || count > 4)
		return -2;
	hs[0] = h0;
	hs[1] = h1;
	hs[2] = h2;
	hs[3] = h3;
	pthread_mutex_lock(&ntsync_lock);
	for (i = 0; i < count; i++) {
		if (hs[i] < 0 || hs[i] >= NTSYNC_SLOTS ||
		    ntsync_fds[hs[i]] < 0 || ntsync_closing[hs[i]]) {
			ok = 0;
			break;
		}
		ntsync_refs[hs[i]]++;
		fds[i] = ntsync_fds[hs[i]];
		acquired++;
	}
	pthread_mutex_unlock(&ntsync_lock);
	if (!ok) {
		for (i = 0; i < acquired; i++)
			ntsync_release_fd(hs[i]);
		return -2;
	}
	if (timeout_us == 0)
		timeout_ns = 0;
	else if (timeout_us == UINT64_MAX)
		timeout_ns = UINT64_MAX;
	else
		timeout_ns = (timeout_us > CTIL_NTSYNC_DEADLINE_MAX / 1000u)
			? CTIL_NTSYNC_DEADLINE_MAX : (timeout_us * 1000u);
	r = ctil_ntsync_wait(ntsync_dev, fds, count, wait_all ? 1u : 0u, timeout_ns, 1u, &idx);
	for (i = 0; i < count; i++)
		ntsync_release_fd(hs[i]);
	if (r == 0 || r == CTIL_NTSYNC_OWNERDEAD)
		return (int32_t)idx;
	return (int32_t)r;
#endif
}

/* ---- the waits (src/core/wait.lisp) ------------------------------------------------- */

#include "waitspin.h"

/* ---- a device node's driver: open, ioctl, mmap over the argument block (unix.h) ------------------------- */

#include "devioc.h" /* a request in Linux's encoding as this OS takes it */

#define DEV_ARG_BYTES 4096
#define DEV_MAPS 32

/* aligned for every struct an ioctl takes (their widest member is 8 bytes) */
static union {
    unsigned char b[DEV_ARG_BYTES];
    uint64_t align;
} dev_block;
#ifdef CTIL_HAVE_HOST_VAR_DEV_LAST_ERRNO
#define dev_last_errno CTIL_N(dev_last_errno)
#else
static int dev_last_errno;
#endif
static struct {
    void *p;
    uint64_t size;
} dev_maps[DEV_MAPS];

static unsigned char *dev_arg_at(uint32_t off, uint32_t bytes)
{
    if (off > DEV_ARG_BYTES || bytes > DEV_ARG_BYTES - off) {
        CTIL_TRAP_HOST("an argument block access past its 4096 bytes", "dev");
        return dev_block.b;
    }
    return dev_block.b + off;
}

void CTIL_N(host_dev_arg_clear)(void) { memset(dev_block.b, 0, DEV_ARG_BYTES); }
void CTIL_N(host_dev_arg_set32)(uint32_t off, uint32_t v) { memcpy(dev_arg_at(off, 4), &v, 4); }
void CTIL_N(host_dev_arg_set64)(uint32_t off, uint64_t v) { memcpy(dev_arg_at(off, 8), &v, 8); }

uint32_t CTIL_N(host_dev_arg_get32)(uint32_t off)
{
    uint32_t v;
    memcpy(&v, dev_arg_at(off, 4), 4);
    return v;
}

uint64_t CTIL_N(host_dev_arg_get64)(uint32_t off)
{
    uint64_t v;
    memcpy(&v, dev_arg_at(off, 8), 8);
    return v;
}

uint64_t CTIL_N(host_dev_arg_addr)(uint32_t off) { return (uint64_t)(uintptr_t)dev_arg_at(off, 0); }

uint32_t CTIL_N(host_dev_arg_is)(uint32_t off, const char *text)
{
    char tbuf[256];
    const char *ht = ctil_kit_name(text, tbuf, sizeof tbuf);
    size_t n = strlen(ht);
    unsigned char *p = dev_arg_at(off, (uint32_t)n + 1);
    return memcmp(p, ht, n) == 0 && p[n] == 0;
}

#ifndef CTIL_HOST_BODY_HOST_DEV_ERRNO
int32_t CTIL_N(host_dev_errno)(void) { return dev_last_errno; }
#endif

uint64_t CTIL_N(host_dev_now_ns)(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}
void CTIL_N(host_dev_say_errno)(int32_t e) { CTIL_N(host_write_host_string)(strerror(e)); }

#if defined(__FreeBSD__)
/* FreeBSD drm-kmod (i915kms) can triple-fault when multiple concurrent processes
 * open/submit/close /dev/dri/renderD* simultaneously or are interrupted mid-ioctl.
 * Serialize render-node access per node via flock, mask SIGINT/SIGTERM during ioctl,
 * and release flock strictly after close(fd). Zero effect on other OSes. */
#define FBSD_DRI_MAX 8
static struct {
    int fd;
    int lock_fd;
} fbsd_dri_tab[FBSD_DRI_MAX] = {
    {-1, -1}, {-1, -1}, {-1, -1}, {-1, -1}, {-1, -1}, {-1, -1}, {-1, -1}, {-1, -1}
};
static int fbsd_dri_open_count = 0;
static int fbsd_dri_atexit_reg = 0;
static volatile sig_atomic_t fbsd_dri_sig = 0;
static struct sigaction fbsd_dri_old_int;
static struct sigaction fbsd_dri_old_term;

static void fbsd_dri_sig_handler(int sig)
{
    if (fbsd_dri_sig == 0)
        fbsd_dri_sig = sig;
}

static void fbsd_dri_atexit(void)
{
    for (int i = 0; i < FBSD_DRI_MAX; i++) {
        if (fbsd_dri_tab[i].fd >= 0) {
            close(fbsd_dri_tab[i].fd);
            fbsd_dri_tab[i].fd = -1;
        }
        if (fbsd_dri_tab[i].lock_fd >= 0) {
            (void)flock(fbsd_dri_tab[i].lock_fd, LOCK_UN);
            close(fbsd_dri_tab[i].lock_fd);
            fbsd_dri_tab[i].lock_fd = -1;
        }
    }
    fbsd_dri_open_count = 0;
}

static int fbsd_dri_find(int fd)
{
    for (int i = 0; i < FBSD_DRI_MAX; i++)
        if (fbsd_dri_tab[i].fd == fd)
            return i;
    return -1;
}

static int fbsd_dri_lock_node(const char *name)
{
    char lpath[128];
    int lfd;
    if (strncmp(name, "/dev/dri/renderD", 16) != 0)
        return -1;
    snprintf(lpath, sizeof lpath, "/tmp/xspe-fbsd-dri-renderD%s.lock", name + 16);
    lfd = open(lpath, O_CREAT | O_RDWR | O_CLOEXEC, 0666);
    if (lfd < 0)
        return -1;
    while (flock(lfd, LOCK_EX) < 0) {
        if (errno != EINTR) {
            close(lfd);
            return -1;
        }
    }
    return lfd;
}

static void fbsd_dri_track(int fd, int lfd)
{
    if (lfd < 0)
        return;
    for (int i = 0; i < FBSD_DRI_MAX; i++) {
        if (fbsd_dri_tab[i].fd < 0) {
            fbsd_dri_tab[i].fd = fd;
            fbsd_dri_tab[i].lock_fd = lfd;
            if (fbsd_dri_open_count == 0) {
                struct sigaction sa;
                memset(&sa, 0, sizeof sa);
                sa.sa_handler = fbsd_dri_sig_handler;
                sigemptyset(&sa.sa_mask);
                sa.sa_flags = 0;
                sigaction(SIGINT, &sa, &fbsd_dri_old_int);
                sigaction(SIGTERM, &sa, &fbsd_dri_old_term);
                if (!fbsd_dri_atexit_reg) {
                    atexit(fbsd_dri_atexit);
                    fbsd_dri_atexit_reg = 1;
                }
            }
            fbsd_dri_open_count++;
            return;
        }
    }
    (void)flock(lfd, LOCK_UN);
    close(lfd);
}

static void fbsd_dri_release(int fd)
{
    int idx = fbsd_dri_find(fd);
    if (idx < 0)
        return;
    fbsd_dri_tab[idx].fd = -1;
    if (fbsd_dri_tab[idx].lock_fd >= 0) {
        (void)flock(fbsd_dri_tab[idx].lock_fd, LOCK_UN);
        close(fbsd_dri_tab[idx].lock_fd);
        fbsd_dri_tab[idx].lock_fd = -1;
    }
    if (fbsd_dri_open_count > 0)
        fbsd_dri_open_count--;
    if (fbsd_dri_open_count == 0) {
        int sig = (int)fbsd_dri_sig;
        fbsd_dri_sig = 0;
        sigaction(SIGINT, &fbsd_dri_old_int, NULL);
        sigaction(SIGTERM, &fbsd_dri_old_term, NULL);
        if (sig != 0)
            raise(sig);
    }
}
#endif

int32_t CTIL_N(host_dev_open)(const char *path, int32_t n)
{
    char pbuf[256], name[272];
    const char *hp = ctil_kit_name(path, pbuf, sizeof pbuf);
    int fd;
#if defined(__FreeBSD__)
    int lfd = -1;
#endif
    if (n >= 0)
        snprintf(name, sizeof name, "%s%d", hp, (int)n);
    else
        snprintf(name, sizeof name, "%s", hp);
#if defined(__FreeBSD__)
    lfd = fbsd_dri_lock_node(name);
#endif
    fd = open(name, O_RDWR);
    if (fd < 0) {
        dev_last_errno = errno;
#if defined(__FreeBSD__)
        if (lfd >= 0) {
            (void)flock(lfd, LOCK_UN);
            close(lfd);
        }
#endif
        return -errno;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
#if defined(__FreeBSD__)
    fbsd_dri_track(fd, lfd);
#endif
    return fd;
}

void CTIL_N(host_dev_close)(int32_t fd)
{
    close(fd);
#if defined(__FreeBSD__)
    fbsd_dri_release(fd);
#endif
}

int32_t CTIL_N(host_dev_ioctl)(int32_t fd, uint64_t request)
{
    unsigned long req;
    int rc = devioc_host(request, &req);
    if (rc != 0) {
        if (rc == EINVAL && request > 0xffffffffu)
            fprintf(stderr, CTIL_NAME ": the ioctl request %llx is wider than a request's 32 bits: refused\n",
                    (unsigned long long)request);
        else if (rc == EINVAL)
            fprintf(stderr, CTIL_NAME ": the ioctl request %llx has an argument of %u bytes, over the %u that " DEVIOC_OS
                    "'s encoding holds (IOCPARM_MASK): refused\n", (unsigned long long)request,
                    (unsigned)devioc_size(request), (unsigned)DEVIOC_BSD_SIZE_MAX);
        else
            fprintf(stderr, CTIL_NAME ": the ioctl request %llx is in Linux's encoding, and " DEVIOC_OS
                    "'s is neither Linux's nor the BSDs' (devioc.h): refused\n", (unsigned long long)request);
        dev_last_errno = rc;
        return -rc;
    }
#if defined(__FreeBSD__)
    if (fbsd_dri_find(fd) >= 0) {
        sigset_t mask, oldmask;
        sigemptyset(&mask);
        sigaddset(&mask, SIGINT);
        sigaddset(&mask, SIGTERM);
        sigprocmask(SIG_BLOCK, &mask, &oldmask);
        do
            rc = ioctl(fd, req, dev_block.b);
        while (rc == -1 && (errno == EINTR || errno == EAGAIN));
        sigprocmask(SIG_SETMASK, &oldmask, NULL);
    } else
#endif
    do
        rc = ioctl(fd, req, dev_block.b);
    while (rc == -1 && (errno == EINTR || errno == EAGAIN));
    if (rc == -1) {
        dev_last_errno = errno;
        return -errno;
    }
    return 0;
}

uint32_t CTIL_N(host_dev_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    for (uint32_t i = 0; i < DEV_MAPS; i++)
        if (!dev_maps[i].p) {
            void *p = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)offset);
            if (p == MAP_FAILED) {
                dev_last_errno = errno;
                return 0;
            }
            dev_maps[i].p = p;
            dev_maps[i].size = size;
            return i + 1;
        }
    dev_last_errno = ENOMEM;
    return 0;
}

static unsigned char *dev_map_at(uint32_t map, uint64_t off, uint64_t n)
{
    static uint64_t none[2];
    if (map < 1 || map > DEV_MAPS || !dev_maps[map - 1].p || off > dev_maps[map - 1].size ||
        dev_maps[map - 1].size - off < n) {
        CTIL_TRAP_HOST("a map access outside its mapping", "dev");
        return (unsigned char *)none;
    }
    return (unsigned char *)dev_maps[map - 1].p + off;
}

void CTIL_N(host_dev_unmap)(uint32_t map)
{
    if (map >= 1 && map <= DEV_MAPS && dev_maps[map - 1].p) {
        munmap(dev_maps[map - 1].p, (size_t)dev_maps[map - 1].size);
        dev_maps[map - 1].p = NULL;
    }
}

void CTIL_N(host_dev_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    CTIL_CHECK(off % 4 == 0, "a map access not 4-aligned", "dev");
    *(volatile uint32_t *)dev_map_at(map, off, 4) = v;
}

uint32_t CTIL_N(host_dev_map_read32)(uint32_t map, uint64_t off)
{
    CTIL_CHECK(off % 4 == 0, "a map access not 4-aligned", "dev");
    return *(volatile uint32_t *)dev_map_at(map, off, 4);
}

uint64_t CTIL_N(host_dev_map_addr)(uint32_t map, uint64_t off, uint64_t n)
{
    return (uint64_t)(uintptr_t)dev_map_at(map, off, n);
}

void CTIL_N(host_dev_map_to_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n)
{
    if ((uint64_t)ea + n - 1 > (uint64_t)CTIL_MEM_TOP && n > 0) {
        CTIL_TRAP_HOST("a copy to guest memory past its top", "dev");
        return;
    }
    memcpy(CTIL_MEM_PTR(ea), dev_map_at(map, off, n), n);
}

int32_t CTIL_N(host_dev_fence_wait)(int32_t fd, uint64_t deadline)
{
    for (;;) {
        struct pollfd p = {fd, POLLIN, 0};
        uint64_t now = CTIL_N(host_dev_now_ns)();
        /* poll takes milliseconds: rounded up, so that it is not called again and again in the last one */
        uint64_t ms = deadline > now ? (deadline - now + 999999u) / 1000000u : 0;
        int n = poll(&p, 1, ms > INT32_MAX ? INT32_MAX : (int)ms);
        if (n < 0 && (errno == EINTR || errno == EAGAIN))
            continue;
        if (n < 0) {
            dev_last_errno = errno;
            return -errno;
        }
        if (n > 0 && (p.revents & POLLNVAL)) {
            dev_last_errno = EBADF;
            return -EBADF;
        }
        /* a fence of a batch that failed is signalled too (POLLERR with POLLIN): its end is what is waited for */
        return n > 0 ? 1 : 0;
    }
}

int32_t CTIL_N(host_dev_fence_ready)(int32_t fd) { return CTIL_N(host_dev_fence_wait)(fd, 0); }

#if defined(__linux__)
/* <linux/sync_file.h>'s SYNC_IOC_MERGE, a frozen ABI, under names of our own as ntsync.h does: xcc's C library has not that
   header, and xcc compiles this file for a kit */
struct ctil_sync_merge {
    char name[32];
    int32_t fd2, fence;
    uint32_t flags, pad;
};
#define CTIL_SYNC_IOC_MERGE _IOWR('>', 3, struct ctil_sync_merge)
_Static_assert(sizeof(struct ctil_sync_merge) == 48, "struct sync_merge_data");
#endif

int32_t CTIL_N(host_dev_fence_merge)(int32_t a, int32_t b)
{
#if defined(__linux__)
    struct ctil_sync_merge m;
    int rc;
    memset(&m, 0, sizeof m);
    memcpy(m.name, "ctil", 5);
    m.fd2 = b;
    do
        rc = ioctl(a, CTIL_SYNC_IOC_MERGE, &m);
    while (rc == -1 && (errno == EINTR || errno == EAGAIN));
    if (rc == -1) {
        dev_last_errno = errno;
        return -errno;
    }
    return m.fence;
#else
    (void)a;
    (void)b;
    dev_last_errno = ENOSYS;
    return -ENOSYS;
#endif
}

int64_t CTIL_N(host_dev_fd_size)(int32_t fd)
{
    /* a dma-buf takes a seek to its end and back to its start, no other */
    off_t n = lseek(fd, 0, SEEK_END);
    if (n < 0) {
        dev_last_errno = errno;
        return -errno;
    }
    lseek(fd, 0, SEEK_SET);
    return (int64_t)n;
}

uint64_t CTIL_N(host_dev_guest_addr)(uint32_t ea, uint32_t n)
{
    if (n == 0 || (uint64_t)ea + n - 1 > (uint64_t)CTIL_MEM_TOP) {
        CTIL_TRAP_HOST("guest memory for a device past its top", "dev");
        return 0;
    }
    return (uint64_t)(uintptr_t)CTIL_MEM_PTR(ea);
}

/* ---- independent loops' workers (unix.h) ---------------------------------------------------------
 * The pool of ctilpool.h (shared with ctil's own, tools/ctil/c/pool.c), of <PREFIX>_PAR_WORKERS
 * threads with the caller (default: the online CPUs, at most CTIL_PAR_WORKERS_MAX). */
#include "ctilpool.h"

static uint32_t par_size(void)
{
	static uint32_t size;
	const char *e;
	long w = 0;
	if (size)
		return size;
	e = CTIL_N(setting)("PAR_WORKERS");
	if (e && *e)
		w = strtol(e, NULL, 10);
	if (w <= 0) {
#ifdef _SC_NPROCESSORS_ONLN
		w = sysconf(_SC_NPROCESSORS_ONLN);
#endif
		if (w <= 0)
			w = 1;
	}
	if (w > CTIL_PAR_WORKERS_MAX)
		w = CTIL_PAR_WORKERS_MAX;
	size = (uint32_t)w;
	return size;
}

void CTIL_N(host_par_for)(ctil_par_fn fn, void *ctx, uint32_t n)
{
	ctil_pool_for(fn, ctx, n, n > 1 ? par_size() : 1);
}

uint32_t CTIL_N(host_par_worker)(void) { return ctil_pool_self(); }

/* the abstract window state: its transitions and the none back end (the others in their own file) */
#include "../window/window.c"

/* the frame's one deadline wait, driven by the build's command-ISA table (docs/hostisa.md) */
#include "hostframe.h"
#include "framewait.h"
