/* lv2.c - the lv2 resolute's core: the PS3's own operating system as a kit's host, by LV2's syscalls alone.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * What the console cannot give is refused, said once by name, and answers as "not there", as dos.c does.
 *
 * The program's folder (argv[0]'s: /dev_hdd0/game/<id>/USRDIR for one installed) holds what is the user's:
 *   xspe.txt      options, for the XMB passes none: each line one option, its value after the first blank
 *                 ("--scale 2"), or a file's name; a line that starts with # is a comment. The options that LV2
 *                 gives come after them
 *   xspe.log      the run's text, line by line as it is said; the run before is xspe.old.log. Its last line is
 *                 "exit status N": a log without one is of a program that LV2 ended (an exception of the CPU)
 *
 * Guest memory is one area of CTIL_MEM_WINDOW bytes of addresses. LV2 has no pages that come when touched, so only
 * the parts that the build names have memory behind them: CTIL_LV2_PARTS, a list of { offset, MiB }. An access
 * anywhere else in the window ends the run with its offset (mem_watch).
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "ctilrt.h"
#include "lv2.h"
#include "lv2sc.h"
#include "lv2core.h"

uint8_t *CTIL_N(mem);
volatile int32_t lv2_stop;

#define SELF_BYTES 512u  /* the program's folder */
#define PATH_BYTES 1024u /* a path LV2 takes, its 0 included (CELL_FS_MAX_FS_PATH_LENGTH) */

static char self_dir[SELF_BYTES];

/* DIR and NAME with one / between them, in BUF of PATH_BYTES bytes -> 0, or -1 when they do not fit */
static int path_join(char *buf, const char *dir, const char *name)
{
	size_t d = strlen(dir), n = strlen(name);
	if (d + n + 2 > PATH_BYTES)
		return -1;
	memcpy(buf, dir, d);
	if (d == 0 || buf[d - 1] != '/')
		buf[d++] = '/';
	memcpy(buf + d, name, n + 1);
	return 0;
}

/* ---- LV2's files: the calls the rest is made of. Each answers 0 or more, or LV2's error, negative ---- */

/* the flags of sys_fs_open */
#define O_CREATE 0100u
#define O_EMPTY 01000u

static int64_t file_open(const char *path, uint32_t flags)
{
	int32_t fd = -1;
	/* that a file is not there is for the caller to say */
	int64_t r = LV2_CALL(LV2_ENOENT, path, sys_fs_open, lv2_ptr(path), flags, lv2_ptr(&fd),
			     flags & O_CREATE ? 0666 : 0, 0, 0);
	if (r)
		return r;
	/* a new file is everybody's to read (the FTP server's): the mode given to the open is not enough for LV2
	   [PSL1GHT] (ppu/librt/open.c). A FAT drive has no modes, so what this answers does not matter */
	if (flags & O_CREATE)
		LV2_SC(sys_fs_chmod, lv2_ptr(path), 0666);
	return fd;
}

/* up to N bytes -> the bytes read, fewer at the file's end only */
static int64_t file_read(int32_t fd, void *p, uint64_t n)
{
	uint64_t done = 0;
	while (done < n) {
		uint64_t k = 0;
		int64_t r = LV2_CALL(0, "a file's bytes", sys_fs_read, fd, lv2_ptr((uint8_t *)p + done), n - done,
				     lv2_ptr(&k));
		if (r)
			return r;
		if (k == 0)
			break;
		done += k;
	}
	return (int64_t)done;
}

/* all N bytes -> N; a call that takes none and gives no error is LV2_EINVAL here */
static int64_t file_write(int32_t fd, const void *p, uint64_t n)
{
	uint64_t done = 0;
	while (done < n) {
		uint64_t k = 0;
		int64_t r = LV2_CALL(0, "a file's bytes", sys_fs_write, fd, lv2_ptr((const uint8_t *)p + done), n - done,
				     lv2_ptr(&k));
		if (r)
			return r;
		if (k == 0)
			return (int32_t)LV2_EINVAL;
		done += k;
	}
	return (int64_t)done;
}

static int64_t file_close(int32_t fd) { return LV2_CALL(0, "a file", sys_fs_close, fd); }

/* ---- the console: LV2's TTY (a debugger's, an emulator's; a console alone drops it) and the log ---- */

static char con_buf[1024];
static unsigned con_n;
static int con_mid, con_error;
static int32_t log_fd = -1;
/* the log's first lines go to the disk one by one: when the screen stays black and the power goes, they are all there
 * is to read */
#define LOG_SYNCED 256u
static uint32_t log_synced;

void lv2_flush(void)
{
	uint32_t done = 0;
	unsigned n = con_n;
	con_n = 0;
	if (!n)
		return;
	LV2_SC(sys_tty_write, con_error ? 1 : 0, lv2_ptr(con_buf), n, lv2_ptr(&done));
	if (log_fd >= 0) {
		int32_t fd = log_fd;
		/* (a failure is said with no log to say it in: the TTY has it) */
		log_fd = -1;
		if (file_write(fd, con_buf, n) < 0) {
			file_close(fd);
			return;
		}
		if (log_synced < LOG_SYNCED) {
			log_synced++;
			LV2_CALL(0, "the log", sys_fs_fsync, fd);
		}
		log_fd = fd;
	}
}

void lv2_putc(int c)
{
	con_mid = c != '\n';
	con_buf[con_n++] = (char)c;
	if (c == '\n' || con_n == sizeof con_buf)
		lv2_flush();
}

#define TEXT_PUTC lv2_putc
#define text_mid con_mid
#include "textout.h"

void lv2_puts(const char *s) { text_puts(s); }

/* the TTY has a channel for errors; the log takes both */
void CTIL_N(host_console_error)(uint8_t on)
{
	if (con_error == on)
		return;
	lv2_flush();
	con_error = on;
}

#define REFUSE(what)                                                                                                   \
	do {                                                                                                           \
		static unsigned said_;                                                                                 \
		text_refuse("LV2", what, &said_);                                                                      \
	} while (0)

int64_t lv2_answer(const char *call, uint32_t nr, const char *what, uint32_t expected, int64_t r)
{
	if ((int32_t)r >= 0 || (uint32_t)r == expected)
		return r;
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": ");
	lv2_puts(call);
	if (nr) {
		lv2_puts(" (");
		put_num(nr, 10, 1);
		lv2_putc(')');
	}
	lv2_puts(" answered ");
	put_num((uint32_t)r, 16, 8);
	lv2_puts(": ");
	lv2_puts(what);
	lv2_putc('\n');
	return r;
}

void CTIL_N(host_write_bytes)(uint32_t ea, uint32_t len)
{
	uint32_t i;
	for (i = 0; i < len; i++)
		lv2_putc(*CTIL_N(mem_at)((uint32_t)(ea + i)));
}

/* the log of this run, the one before kept: somebody who starts the program again to look has not lost it */
static void log_open(void)
{
	char now[PATH_BYTES], old[PATH_BYTES];
	int64_t fd;
	if (path_join(now, self_dir, "xspe.log") || path_join(old, self_dir, "xspe.old.log"))
		return;
	/* LV2 renames onto no file that is there [RPCS3] (lv2/sys_fs.cpp, facts only) */
	LV2_CALL(LV2_ENOENT, old, sys_fs_unlink, lv2_ptr(old));
	LV2_CALL(LV2_ENOENT, now, sys_fs_rename, lv2_ptr(now), lv2_ptr(old));
	fd = file_open(now, 1 | O_CREATE | O_EMPTY);
	if (fd >= 0)
		log_fd = (int32_t)fd;
}

/* ---- the clock: the time base ---- */

uint64_t lv2_tick_hz;
static uint64_t usec_start;

uint64_t lv2_ticks(void)
{
	uint64_t t;
	/* a time base whose low half reads 0 is read again [PSL1GHT] (ppu/include/ppu-asm.h, __gettime) */
	do
		__asm__ __volatile__("mftb %0" : "=r"(t));
	while ((uint32_t)t == 0);
	return t;
}

/* ticks * 10^6 / Hz in two parts: no overflow for 2^64 / 10^6 ticks */
uint64_t lv2_usec(void)
{
	uint64_t t = lv2_ticks();
	return t / lv2_tick_hz * 1000000u + t % lv2_tick_hz * 1000000u / lv2_tick_hz;
}

/* the clock of a device's waits: any origin */
uint64_t CTIL_N(host_dev_now_ns)(void) { return lv2_usec() * 1000u; }

uint64_t CTIL_N(host_real_usec)(void) { return lv2_usec() - usec_start + 1; }

uint64_t CTIL_N(host_time_usec)(uint32_t clock)
{
	uint64_t sec = 0, nsec = 0;
	if (clock == 0)
		return lv2_usec() - usec_start;
	if (LV2_CALL(0, "the date", sys_time_get_current_time, lv2_ptr(&sec), lv2_ptr(&nsec)))
		lv2_fatal("the date: sys_time_get_current_time failed", "host_time_usec");
	return sec * 1000000u + nsec / 1000u;
}

void CTIL_N(host_sleep_usec)(uint64_t us)
{
	lv2_flush();
	/* 32 bits of microseconds a call, about 71 minutes */
	while (us > 0) {
		uint64_t step = us > 0xFFFFFFFFu ? 0xFFFFFFFFu : us;
		if (LV2_CALL(0, "a sleep", sys_timer_usleep, step))
			return;
		us -= step;
	}
}

/* ---- the end ---- */

static int32_t exit_status;

void CTIL_N(host_exit_status)(int32_t status) { exit_status = status; }
int32_t CTIL_N(host_stop_requested)(void) { return lv2_stop; }

static __attribute__((noreturn)) void log_end(int32_t status)
{
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": exit status ");
	CTIL_N(host_write_dec)(status);
	lv2_putc('\n');
	if (log_fd >= 0) {
		int32_t fd = log_fd;
		log_fd = -1;
		LV2_CALL(0, "the log", sys_fs_fsync, fd);
		file_close(fd);
	}
	lv2_exit(status);
}

void lv2_end(int32_t status)
{
	lv2_flush();
	log_end(status);
}

/* the return addresses from the frame at SP up: a frame's first word is the frame above, whose third is where the
 * code that made this one goes on (the ELFv2 ABI, "The Stack Frame"). llvm-symbolizer names them from the kit */
static void say_calls(uint64_t sp)
{
	unsigned n;
	lv2_puts(CTIL_NAME ": called from");
	for (n = 0; n < 24 && sp && !(sp & 15) && sp < 0xFFFFFFF0u; n++) {
		uint64_t up = *(const uint64_t *)(uintptr_t)sp;
		if (up <= sp || up >= 0xFFFFFFE0u)
			break;
		lv2_putc(' ');
		put_num(*(const uint64_t *)(uintptr_t)(up + 16), 16, 8);
		sp = up;
	}
	lv2_putc('\n');
}

static void say_when(void)
{
	lv2_puts(CTIL_NAME ": after ");
	put_num((lv2_usec() - usec_start) / 1000u, 10, 1);
	lv2_puts(" ms\n");
}

void lv2_fatal(const char *what, const char *where)
{
	static int dying;
	/* a fault while the last words are said: what is said by now is in the log */
	if (dying++)
		log_end(70);
	CTIL_N(host_console_error)(1);
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": ");
	lv2_puts(what);
	lv2_puts(" at ");
	lv2_puts(where);
	lv2_putc('\n');
	say_calls((uint64_t)(uintptr_t)__builtin_frame_address(0));
	say_when();
	log_end(70);
}

void CTIL_N(trap)(const char *what, const char *where)
{
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": trap:\n");
	lv2_fatal(what, where);
}

void CTIL_N(host_mem_outside)(uint32_t ea)
{
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": guest memory offset ");
	put_num(ea, 16, 8);
	lv2_puts(" is past the window\n");
	lv2_fatal("an access outside guest memory", "host_mem_outside");
}

/* ---- threads and their locks ---- */

/* what a thread's entry takes: LV2 gives a new thread one word, and the descriptor is the same for all */
struct thread_start {
	void (*fn)(void *);
	void *arg;
};
#define THREADS_MAX 16u
static struct thread_start thread_starts[THREADS_MAX];
static uint32_t thread_count;

/* a thread's floating point as C has it: round to nearest, no exceptions, and denormals kept in the vector unit
 * too, whose NJ bit (VSCR) flushes them when it is set */
static void fp_init(void)
{
	double zero = 0.0;
	__asm__ __volatile__("mtfsf 0xFF, %0" : : "f"(zero));
	__asm__ __volatile__("vspltisw 0, 0\n\tmtvscr 0" : : : "v0");
}

__attribute__((used)) static void thread_enter(uint64_t start)
{
	const struct thread_start *s = (const struct thread_start *)(uintptr_t)start;
	fp_init();
	s->fn(s->arg);
	for (;;)
		LV2_SC(_sys_ppu_thread_exit, 0);
}
LV2_OPD(lv2_thread_opd, thread_enter);

/* the program's ELF header, which its first segment starts with (lv2.ld), for the thread-local storage's image */
struct elf_head {
	uint8_t ident[16];
	uint16_t type, machine;
	uint32_t version;
	uint64_t entry, phoff, shoff;
	uint32_t flags;
	uint16_t ehsize, phentsize, phnum;
};
struct elf_segment {
	uint32_t type, flags;
	uint64_t offset, vaddr, paddr, filesz, memsz, align;
};
extern const struct elf_head __ehdr_start __attribute__((visibility("hidden")));

/* a new thread's r13 in *R13: its own copy of the program's thread-local storage, 7000h past its start (the ELFv2
 * ABI, "TLS"), as liblv2 makes the main thread's; 0 in a program with none -> 0 or LV2's error */
static int64_t thread_storage(uint32_t *r13)
{
	const struct elf_segment *s =
		(const struct elf_segment *)((const uint8_t *)&__ehdr_start + __ehdr_start.phoff);
	uint32_t i;
	*r13 = 0;
	for (i = 0; i < __ehdr_start.phnum; i++)
		if (s[i].type == 7 && s[i].memsz) { /* PT_TLS */
			int64_t r;
			uint8_t *p = lv2_alloc((uint32_t)s[i].memsz, &r);
			if (!p)
				return r;
			memcpy(p, (const void *)(uintptr_t)s[i].vaddr, s[i].filesz);
			*r13 = lv2_ptr(p) + 0x7000u;
		}
	return 0;
}

int64_t lv2_thread_start(uint64_t *id, void (*fn)(void *), void *arg, int32_t prio, uint32_t stack, const char *name)
{
	/* ppu_thread_param_t (src/sys/ps3/lv2/thread.lisp): the entry's descriptor, the thread's r13 */
	struct {
		uint32_t entry, tls;
	} param = { lv2_ptr(&lv2_thread_opd), 0 };
	struct thread_start *s;
	uint32_t slot = __atomic_fetch_add(&thread_count, 1, __ATOMIC_RELAXED);
	int64_t r;
	if (slot >= THREADS_MAX)
		lv2_fatal("more than 16 threads were started: the last is", name);
	s = &thread_starts[slot];
	s->fn = fn;
	s->arg = arg;
	r = thread_storage(&param.tls);
	if (!r)
		r = LV2_CALL(0, name, _sys_ppu_thread_create, lv2_ptr(id), lv2_ptr(&param), lv2_ptr(s), 0, prio, stack,
			     1 /* joinable */, lv2_ptr(name));
	return r ? r : LV2_CALL(0, name, sys_ppu_thread_start, *id);
}

int64_t lv2_thread_join(uint64_t id)
{
	uint64_t status = 0;
	return LV2_CALL(0, "a thread's end", sys_ppu_thread_join, id, lv2_ptr(&status));
}

/* a name's letters in LV2's 8 bytes, the last one 0 */
static void name8(char out[8], const char *name)
{
	unsigned i;
	for (i = 0; i < 8; i++)
		out[i] = i < 7 && *name ? *name++ : 0;
}

/* the attributes (src/sys/ps3/lv2/sync.lisp, sys-mutex-attribute and sys-cond-attribute): the waiter of the highest
 * priority first (2), not recursive (20h), this process's own (200h), not adaptive (2000h) */
int64_t lv2_mutex_make(uint32_t *m, const char *name)
{
	struct {
		uint32_t protocol, recursive, pshared, adaptive;
		uint64_t key;
		uint32_t flags, pad;
		char name[8];
	} a = { .protocol = 2, .recursive = 0x20, .pshared = 0x200, .adaptive = 0x2000 };
	name8(a.name, name);
	return LV2_CALL(0, name, sys_mutex_create, lv2_ptr(m), lv2_ptr(&a));
}
int64_t lv2_mutex_lock(uint32_t m) { return LV2_CALL(0, "a mutex", sys_mutex_lock, m, 0); }
int64_t lv2_mutex_unlock(uint32_t m) { return LV2_CALL(0, "a mutex", sys_mutex_unlock, m); }
int64_t lv2_mutex_free(uint32_t m) { return LV2_CALL(0, "a mutex", sys_mutex_destroy, m); }

int64_t lv2_cond_make(uint32_t *c, uint32_t m, const char *name)
{
	struct {
		uint32_t pshared, flags;
		uint64_t key;
		char name[8];
	} a = { .pshared = 0x200 };
	name8(a.name, name);
	return LV2_CALL(0, name, sys_cond_create, lv2_ptr(c), m, lv2_ptr(&a));
}
int64_t lv2_cond_wait(uint32_t c, uint64_t usec) { return LV2_CALL(LV2_ETIMEDOUT, "a condition", sys_cond_wait, c, usec); }
int64_t lv2_cond_signal(uint32_t c) { return LV2_CALL(0, "a condition", sys_cond_signal, c); }
int64_t lv2_cond_free(uint32_t c) { return LV2_CALL(0, "a condition", sys_cond_destroy, c); }

/* ---- memory ---- */

#define PAGE_1M 0x400u  /* SYS_MEMORY_PAGE_SIZE_1M and _64K (src/sys/ps3/lv2/lv2.lisp) */
#define PAGE_64K 0x200u
#define ACCESS_ANY 0xFu /* SYS_MEMORY_ACCESS_RIGHT_ANY */
#define PROT_RW 0x40000u
#define NO_SHM_KEY 0xFFFF000000000000ull
#define AREA_UNIT 0x10000000u /* an area's size and place are whole 256 MiB */
#define MIB 0x100000u

void *lv2_alloc(uint32_t bytes, int64_t *error)
{
	uint32_t at = 0;
	*error = LV2_CALL(0, "the resolute's own memory", sys_memory_allocate,
			  ((uint64_t)bytes + 0xFFFFu) & ~(uint64_t)0xFFFFu, PAGE_64K, lv2_ptr(&at));
	if (*error)
		return NULL;
	return memset((void *)(uintptr_t)at, 0, bytes);
}

static const struct mem_part {
	uint32_t at, mib;
} mem_parts[] = { CTIL_LV2_PARTS };
#define MEM_PARTS (sizeof mem_parts / sizeof mem_parts[0])

static void say_free(void)
{
	struct {
		uint32_t total, free;
	} info = { 0, 0 };
	if (LV2_CALL(0, "how much memory is free", sys_memory_get_user_memory_size, lv2_ptr(&info)))
		return;
	lv2_puts(CTIL_NAME ": LV2 has ");
	put_num(info.free >> 10, 10, 1);
	lv2_puts(" KiB free of ");
	put_num(info.total >> 10, 10, 1);
	lv2_putc('\n');
}

/* the window's area, in pages of PAGE, and memory behind each part -> its address, or 0 with all of it given back.
 * The memory is mapped with 334, which takes the address: 337, PSL1GHT's, looks for a free one itself */
static uint32_t mem_map(uint32_t page)
{
	uint32_t area = 0, id[MEM_PARTS], got, i;
	uint64_t size = (CTIL_MEM_SIZE + AREA_UNIT - 1) / AREA_UNIT * AREA_UNIT;
	if (LV2_CALL(0, "guest memory's addresses", sys_mmapper_allocate_address, size, page | ACCESS_ANY, AREA_UNIT,
		     lv2_ptr(&area)))
		return 0;
	for (got = 0; got < MEM_PARTS; got++) {
		const struct mem_part *p = &mem_parts[got];
		if (LV2_CALL(0, "a part of guest memory", sys_mmapper_allocate_shared_memory, NO_SHM_KEY,
			     (uint64_t)p->mib * MIB, page, lv2_ptr(&id[got])))
			break;
		if (LV2_CALL(0, "a part of guest memory", sys_mmapper_map_shared_memory, area + p->at, id[got],
			     PROT_RW)) {
			LV2_CALL(0, "a part of guest memory", sys_mmapper_free_shared_memory, id[got]);
			break;
		}
	}
	if (got == MEM_PARTS)
		return area;
	lv2_puts(CTIL_NAME ": that is the part of ");
	put_num(mem_parts[got].mib, 10, 1);
	lv2_puts(" MiB at offset ");
	put_num(mem_parts[got].at, 16, 8);
	lv2_putc('\n');
	say_free();
	for (i = 0; i < got; i++) {
		uint32_t gone = 0;
		LV2_CALL(0, "a part of guest memory", sys_mmapper_unmap_shared_memory, area + mem_parts[i].at,
			 lv2_ptr(&gone));
		LV2_CALL(0, "a part of guest memory", sys_mmapper_free_shared_memory, id[i]);
	}
	LV2_CALL(0, "guest memory's addresses", sys_mmapper_free_address, area);
	return 0;
}

static void mem_watch_start(uint32_t area);

static void mem_init(void)
{
	const char *page = " in pages of 1 MiB";
	uint32_t area = mem_map(PAGE_1M), i;
	if (!area) {
		page = " in pages of 64 KiB, for LV2 gave none of 1 MiB";
		area = mem_map(PAGE_64K);
		if (!area)
			lv2_fatal("LV2 gives no guest memory, neither in pages of 1 MiB nor of 64 KiB", "mem_init");
	}
	lv2_puts(CTIL_NAME ": guest memory is at ");
	put_num(area, 16, 8);
	lv2_puts(page);
	lv2_putc('\n');
	CTIL_N(mem) = (uint8_t *)(uintptr_t)area;
	for (i = 0; i < MEM_PARTS; i++)
		memset(CTIL_N(mem) + mem_parts[i].at, 0, (size_t)mem_parts[i].mib * MIB);
	mem_watch_start(area);
}

/* -- the watch: LV2 stops a thread that touches an address of the area with no memory behind it and sends an event;
 * the watching thread takes it and says the last words. The event (its key, the address, the thread, the cause) and
 * a stopped thread's registers are [RPCS3]'s, lv2/sys_mmapper.h and lv2/sys_ppu_thread.h (facts only) -- */

#define FAULT_KEY 0xFFFE000000000000ull
static uint32_t watch_queue;

struct fault_context { /* sys_ppu_thread_icontext_t */
	uint64_t gpr[32];
	uint32_t cr, pad;
	uint64_t xer, lr, ctr, pc;
};

static void mem_watch(void *arg)
{
	static struct fault_context ctx;
	struct lv2_regs e;
	(void)arg;
	do {
		e = (struct lv2_regs){ .r3 = watch_queue };
		lv2_sc_regs(LV2_NR_sys_event_queue_receive, &e);
		if (e.r3)
			return; /* the queue is gone: the process ends */
	} while (e.r4 != FAULT_KEY);
	/* the thread that touched it is stopped, so the console is this one's */
	CTIL_N(host_console_error)(1);
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": guest memory offset ");
	put_num((uint32_t)e.r5 - lv2_ptr(CTIL_N(mem)), 16, 8);
	lv2_puts(" has no memory behind it (address ");
	put_num((uint32_t)e.r5, 16, 8);
	lv2_puts(")\n");
	if (!LV2_CALL(0, "the stopped thread's registers", sys_ppu_thread_get_page_fault_context, (uint32_t)e.r6,
		      lv2_ptr(&ctx))) {
		lv2_puts(CTIL_NAME ": the access is at ");
		put_num(ctx.pc, 16, 8);
		lv2_puts(", its return address ");
		put_num(ctx.lr, 16, 8);
		lv2_putc('\n');
		say_calls(ctx.gpr[1]);
	}
	say_when();
	log_end(70);
}

static void mem_watch_start(uint32_t area)
{
	struct {
		uint32_t protocol;
		int32_t type;
		char name[8];
	} a = { .protocol = 2, .type = 1 /* a PPU thread receives */, .name = "memhole" };
	uint64_t id = 0;
	/* LV2 may refuse it: the run goes on without */
	if (LV2_CALL(0, "the watch on guest memory", sys_event_queue_create, lv2_ptr(&watch_queue), lv2_ptr(&a), 0, 4) ||
	    LV2_CALL(0, "the watch on guest memory", sys_mmapper_enable_page_fault_notification, area, watch_queue) ||
	    lv2_thread_start(&id, mem_watch, NULL, 0, 0x4000, "memhole"))
		lv2_puts(CTIL_NAME ": no watch: an access where guest memory has no part ends the run with no word\n");
}

/* -- the guest memory calls of src/core/mem.lisp -- */

void CTIL_N(host_mem_zero)(uint32_t ea, uint32_t bytes)
{
	if (bytes == 0)
		return;
	if (bytes - 1u > CTIL_MEM_TOP || !CTIL_MEM_FITS(ea, bytes)) {
		while (bytes-- > 0)
			*CTIL_N(mem_at)(ea++) = 0;
		return;
	}
	memset(CTIL_MEM_PTR(ea), 0, bytes);
}

void CTIL_N(host_mem_move)(uint32_t dst, uint32_t src, uint32_t bytes)
{
	uint32_t i;
	if (bytes == 0 || dst == src)
		return;
	if (bytes - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(dst, bytes) && CTIL_MEM_FITS(src, bytes)) {
		memmove(CTIL_MEM_PTR(dst), CTIL_MEM_PTR(src), bytes);
		return;
	}
	if (dst > src && (uint32_t)(dst - src) < bytes) {
		while (bytes-- > 0)
			*CTIL_N(mem_at)((uint32_t)(dst + bytes)) = *CTIL_N(mem_at)((uint32_t)(src + bytes));
	} else {
		for (i = 0; i < bytes; i++)
			*CTIL_N(mem_at)((uint32_t)(dst + i)) = *CTIL_N(mem_at)((uint32_t)(src + i));
	}
}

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

/* ---- the command line: xspe.txt's options, then LV2's ---- */

#define ARGS_MAX 64u
#define ARGS_TEXT 4096
static const char *args[ARGS_MAX];
static uint32_t args_n;
static char args_text[ARGS_TEXT];
static const char *program = "";

static void arg_add(const char *a)
{
	if (args_n == ARGS_MAX)
		lv2_fatal("more than 64 words of options: the next is", a);
	args[args_n++] = a;
}

static int blank(char c) { return c == ' ' || c == '\t'; }

/* the line P: an option and its value, or a file's name, blanks and all */
static void args_line(char *p)
{
	char *end = p + strlen(p);
	while (blank(*p))
		p++;
	while (end > p && (blank(end[-1]) || end[-1] == '\r'))
		*--end = 0;
	if (!*p || *p == '#')
		return;
	arg_add(p);
	if (*p != '-')
		return;
	while (*p && !blank(*p))
		p++;
	if (!*p)
		return;
	*p++ = 0;
	while (blank(*p))
		p++;
	arg_add(p);
}

static void args_file(void)
{
	char path[PATH_BYTES];
	int64_t fd, n;
	char *p, *next;
	if (path_join(path, self_dir, "xspe.txt"))
		return;
	fd = file_open(path, 0);
	if (fd < 0)
		return; /* to have none is a choice */
	n = file_read((int32_t)fd, args_text, ARGS_TEXT);
	file_close((int32_t)fd);
	if (n < 0)
		return;
	if (n == ARGS_TEXT)
		lv2_fatal("the file of options has 4096 bytes or more, and 4095 fit:", path);
	args_text[n] = 0;
	for (p = args_text; *p; p = next) {
		next = strchr(p, '\n');
		if (next)
			*next++ = 0;
		else
			next = p + strlen(p);
		args_line(p);
	}
	lv2_puts(CTIL_NAME ": ");
	put_num(args_n, 10, 1);
	lv2_puts(" words of options from ");
	lv2_puts(path);
	lv2_putc('\n');
}

static void self_find(int argc, char **argv)
{
	const char *slash = NULL;
	if (argc > 0 && argv[0]) {
		program = argv[0];
		slash = strrchr(program, '/');
	}
	if (slash && slash != program && (size_t)(slash - program) < sizeof self_dir) {
		memcpy(self_dir, program, (size_t)(slash - program));
		self_dir[slash - program] = 0;
		return;
	}
	strcpy(self_dir, "/dev_hdd0/tmp");
	lv2_puts(CTIL_NAME ": LV2 gave no path of the program (\"");
	lv2_puts(program);
	lv2_puts("\"): its options, log and files are in /dev_hdd0/tmp\n");
}

int32_t CTIL_N(host_arg_byte)(uint32_t i, uint32_t k)
{
	if (i >= args_n)
		return -2;
	return k < strlen(args[i]) ? (unsigned char)args[i][k] : -1;
}

int32_t CTIL_N(host_arg)(uint32_t i, uint32_t ea, uint32_t max)
{
	size_t n;
	if (i >= args_n)
		return -1;
	n = strlen(args[i]);
	if (n > max)
		n = max;
	if (n > CTIL_N(mem_room)(ea))
		n = (size_t)CTIL_N(mem_room)(ea);
	CTIL_N(host_mem_put)((const uint8_t *)args[i], ea, (uint32_t)n);
	return (int32_t)n;
}

#include "setstore.h"

int32_t CTIL_N(host_arg_setting)(const char *name, uint32_t i)
{
	if (i >= args_n)
		return -1;
	return CTIL_N(setting_put)(name, i ? args[i - 1] : NULL, args[i]);
}

/* a fresh, empty directory for a setting: LV2 has no temporary directory that is emptied, so the run asks for
 * --fs-root */
int32_t CTIL_N(host_setting_fresh_dir)(const char *name)
{
	(void)name;
	REFUSE("a fresh directory for one run (host_setting_fresh_dir)");
	return -1;
}

/* ---- the abstract HID and window states, and what a build with no back end of theirs answers ---- */

uint64_t CTIL_N(hid_clock_ns)(void) { return lv2_tick_hz ? lv2_usec() * 1000u : 0; }

#ifndef CTIL_INPUT_NONE
#define CTIL_INPUT_EXTERN /* padlv2.c's */
#endif
#include "../hid/hid.c"
#include "../window/window.c"
#include "framenone.h"

/* ---- what a run on this host has none of ---- */

/* the control mode (a front end's hand on the run) */
uint32_t CTIL_N(host_control_read)(uint64_t frame) { (void)frame; return 0; }
uint64_t CTIL_N(host_control_arg)(void) { return 0; }
uint32_t CTIL_N(host_control_wait)(uint64_t frame, uint32_t usec) { (void)frame; (void)usec; return 1; }
uint8_t CTIL_N(host_hand_close)(void) { return 0; }

/* the PS3's own audio port (src/sys/ps3/lv2/audio.lisp), which another machine's kit names and does not use */
void CTIL_N(host_audio_block)(uint32_t port, uint32_t ea, uint32_t channels, uint32_t level)
{
	(void)port, (void)ea, (void)channels, (void)level;
}
void CTIL_N(host_audio_period)(uint64_t counter) { (void)counter; }

/* the host network (src/lib/nethost.lisp): no sockets are opened yet, so none is left to close */
void CTIL_N(host_net_reset)(void) {}

uint8_t CTIL_N(host_state_given)(void) { return 0; }
int32_t CTIL_N(host_state_save)(void)
{
	REFUSE("save states");
	return -1;
}
/* 1: no state was given, as unix.c answers then */
int32_t CTIL_N(host_state_load)(void) { return 1; }

/* ---- the start ---- */

int main(int argc, char **argv, char **envp)
{
	int i;
	(void)envp;
	fp_init();
	lv2_tick_hz = (uint64_t)LV2_SC(sys_time_get_timebase_frequency, 0);
	usec_start = lv2_usec();
	self_find(argc, argv);
	log_open();
	lv2_puts(CTIL_NAME ": the program is ");
	lv2_puts(program);
	lv2_putc('\n');
	args_file();
	for (i = 1; i < argc; i++)
		arg_add(argv[i]);
	mem_init();
	CTIL_N(main)();
	lv2_end(exit_status);
}
