/* lv2.c - the lv2 resolute's core: the PS3's own operating system as a kit's host, by LV2's syscalls alone.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * What the console cannot give is refused, said once by name, and answers as "not there", as dos.c does.
 *
 * The program's folder (argv[0]'s: /dev_hdd0/game/<id>/USRDIR for one installed) holds what is the user's:
 *   xspe.txt      options, for the XMB passes none: each line one option, its value after the first blank
 *                 ("--scale 2"), or a file's name; a line that starts with # is a comment. The options that LV2
 *                 gives come after them
 *   xspe.log      the run's text, line by line as it is said, each with the seconds since the start before it; the run
 *                 before is xspe.old.log. Its last line is "exit status N", or "starts PATH" where another program
 *                 came in its place: a log without either is of a program that LV2 ended (an exception of the CPU)
 *   fs/           the guest's files (saves), unless --fs-root names another folder
 *
 * A folder can have more programs than EBOOT.BIN, which is the one that the system starts: a menu, bar.self, and the
 * programs that it starts. Each has options and a log of its own name (kit.gba: kit.gba.txt, kit.gba.log). When one that
 * the menu started ends, the menu is started again, but where the system asked for the end. L3 and R3 held for a second
 * end it. Such a program is a plain signed one, not a store's (NPDRM) as EBOOT.BIN is: a console of 4.92 starts the
 * first from a running program and not the second, so nobody comes back to EBOOT.BIN (tests/lv2/spawn.c).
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
#include "lv2prx.h"
#include "lv2core.h"
#include "lv2parts.h" /* CTIL_LV2_PARTS, the build's (cmake/lv2plat.cmake) */

uint8_t *CTIL_N(mem);
#ifndef CTIL_HAVE_HOST_VAR_STOP_SIGNAL
volatile int32_t lv2_stop;
#endif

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

/* the program is one that the folder's menu starts; what its own files are called */
int32_t lv2_second;
static char self_name[64] = "xspe";

static int path_own(char *buf, const char *dir, const char *end)
{
	char name[sizeof self_name + 16];
	size_t n = strlen(self_name);
	memcpy(name, self_name, n);
	strcpy(name + n, end);
	return path_join(buf, dir, name);
}

/* ---- LV2's files: the calls the rest is made of. Each answers 0 or more, or LV2's error, negative ---- */

/* CellFsStat (src/sys/ps3/lv2/fs.lisp, cell-fs-stat): 52 bytes, its 64-bit words on 4 */
struct __attribute__((packed, aligned(4))) lv2_stat {
	uint32_t mode;
	int32_t uid, gid;
	int64_t atime, mtime, ctime;
	uint64_t size, blksize;
};
#define S_FMT 0170000u
#define S_DIR 0040000u

/* the flags of sys_fs_open, which are the guest's of host_fs_open too */
#define O_ACC 3u
#define O_CREATE 0100u
#define O_EXCLUDE 0200u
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

static int64_t file_seek(int32_t fd, int64_t off, uint32_t whence)
{
	uint64_t pos = 0;
	int64_t r = LV2_CALL(0, "a file's position", sys_fs_lseek, fd, off, whence, lv2_ptr(&pos));
	return r ? r : (int64_t)pos;
}

static int64_t file_size(int32_t fd)
{
	struct lv2_stat st = { 0 };
	int64_t r = LV2_CALL(0, "a file's size", sys_fs_fstat, fd, lv2_ptr(&st));
	return r ? r : (int64_t)st.size;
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
static int log_mid; /* its last line has not ended: what comes next goes on with it */
static uint64_t usec_start;

/* "[   75.312] ", the seconds since the start, before a line of the log alone: a console's TTY goes nowhere, and an
 * emulator's shows its own time */
static int64_t log_time(int32_t fd)
{
	char t[] = "[     .   ] ";
	uint32_t ms = (uint32_t)((lv2_usec() - usec_start) / 1000u), s = ms / 1000u;
	unsigned i;
	for (i = 9, ms %= 1000u; i > 6; i--, ms /= 10u)
		t[i] = (char)('0' + ms % 10u);
	/* (after 99999 s, more than a day, its first digits are left out) */
	for (i = 5; i > 0 && (s || i == 5); i--, s /= 10u)
		t[i] = (char)('0' + s % 10u);
	return file_write(fd, t, sizeof t - 1);
}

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
		if ((!log_mid && log_time(fd) < 0) || file_write(fd, con_buf, n) < 0) {
			file_close(fd);
			return;
		}
		log_mid = con_buf[n - 1] != '\n';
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
		lv2_putc((int)ctil_guest_to_host_byte(*CTIL_N(mem_at)((uint32_t)(ea + i))));
}

/* the log of this run in DIR, the one before kept: somebody who starts the program again to look has not lost it
 * -> 0 or LV2's error */
static int64_t log_open_in(const char *dir)
{
	char now[PATH_BYTES], old[PATH_BYTES];
	int64_t fd;
	if (path_own(now, dir, ".log") || path_own(old, dir, ".old.log"))
		return (int32_t)LV2_EINVAL;
	/* LV2 renames onto no file that is there [RPCS3] (lv2/sys_fs.cpp, facts only) */
	LV2_CALL(LV2_ENOENT, old, sys_fs_unlink, lv2_ptr(old));
	LV2_CALL(LV2_ENOENT, now, sys_fs_rename, lv2_ptr(now), lv2_ptr(old));
	fd = file_open(now, 1 | O_CREATE | O_EMPTY);
	if (fd < 0)
		return fd;
	log_fd = (int32_t)fd;
	return 0;
}

#define DIR_TMP "/dev_hdd0/tmp"
static void log_open(void)
{
	int64_t r = log_open_in(self_dir);
	if (!r)
		return;
	LV2_CALL(LV2_EEXIST, DIR_TMP, sys_fs_mkdir, lv2_ptr(DIR_TMP), 0777);
	if (log_open_in(DIR_TMP) == 0) {
		lv2_puts(CTIL_NAME ": the log is in " DIR_TMP ", for ");
		lv2_puts(self_dir);
		lv2_puts(" takes none: ");
		put_num((uint32_t)r, 16, 8);
		lv2_putc('\n');
	}
}

/* ---- the clock: the time base ---- */

uint64_t lv2_tick_hz;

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
#ifndef CTIL_HOST_BODY_HOST_STOP_REQUESTED
int32_t CTIL_N(host_stop_requested)(void) { return lv2_stop; }
#endif

/* ---- another program in the place of this one ---- */

/* sysPrxForUser's: ARGV and ENVP are arrays of 32-bit addresses with a 0 at their end; the new program has PATH before
 * ARGV's. Only an error comes back, and it does not say which. The priority and the stack (1 MiB) are what the
 * console's homebrew gives [PSL1GHT] (samples/network/ps3load/source/main.c) */
LV2_PRX(void, sys_game_process_exitspawn2, uint32_t path, uint32_t argv, uint32_t envp, uint32_t data, uint32_t size, int32_t priority, uint64_t flags);
enum { START_PRIORITY = 1001, START_STACK_1M = 0x70, LEAVE_US = 5000000 };

static const char menu_name[] = "bar.self";

static void (*closers[4])(void);
static uint32_t closers_n;

void lv2_closer(void (*close)(void))
{
	uint32_t i;
	for (i = 0; i < closers_n; i++)
		if (closers[i] == close)
			return;
	if (closers_n == sizeof closers / sizeof closers[0])
		lv2_fatal("more than 4 parts of the host are to be closed", "lv2_closer");
	closers[closers_n++] = close;
}

static void log_sync(void)
{
	lv2_flush();
	if (log_fd >= 0)
		LV2_SC(sys_fs_fsync, log_fd);
}

void lv2_step(const char *what)
{
	lv2_puts(CTIL_NAME ": ");
	lv2_puts(what);
	lv2_putc('\n');
	log_sync();
}

/* the menu's path in BUF -> 1 when this program's end starts it again */
static int menu_again(char *buf)
{
	struct lv2_stat st = { 0 };
	return lv2_second && lv2_stop != LV2_STOP_SYSTEM && path_join(buf, self_dir, menu_name) == 0 &&
	       LV2_CALL(LV2_ENOENT, buf, sys_fs_stat, lv2_ptr(buf), lv2_ptr(&st)) == 0;
}

/* the log's last line, and the log closed */
static void log_end(int32_t status)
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
}

/* the end of a run that cannot go on: LV2's own exit, for liblv2's runs functions of the modules first */
static __attribute__((noreturn)) void die(void)
{
	log_end(70);
	lv2_exit(70);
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
		die();
	CTIL_N(host_console_error)(1);
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": ");
	lv2_puts(what);
	lv2_puts(" at ");
	lv2_puts(where);
	lv2_putc('\n');
	say_calls((uint64_t)(uintptr_t)__builtin_frame_address(0));
	say_when();
	/* the guest's files are left as they are: a save being replaced keeps its old contents (host_fs_close) */
	die();
}

#if CTIL_KIT_EBCDIC != CTIL_EXEC_EBCDIC
void CTIL_N(trap_host)(const char *what, const char *where)
{
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": trap:\n");
	lv2_fatal(what, where);
}
#endif

void CTIL_N(trap)(const char *what, const char *where)
{
	char wbuf[256], lbuf[256];
	CTIL_N(host_fresh_line)();
	lv2_puts(CTIL_NAME ": trap:\n");
	lv2_fatal(ctil_kit_str(what, wbuf, sizeof wbuf), ctil_kit_str(where, lbuf, sizeof lbuf));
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

/* liblv2 makes a thread, starts it and ends it: a thread's storage has an area of the firmware's own in front (its
 * modules keep the thread's id and errno there), which it alone lays out. The rest is LV2's */
LV2_PRX(int32_t, sys_ppu_thread_create, uint32_t id, uint32_t entry, uint64_t arg, int32_t prio, uint64_t stack, uint64_t flags, uint32_t name);
LV2_PRX(void, sys_ppu_thread_exit, uint64_t status);

/* a thread's floating point as C has it: round to nearest, no exceptions, and denormals kept in the vector unit
 * too, whose NJ bit (VSCR) flushes them when it is set */
static void fp_init(void)
{
	double zero = 0.0;
	__asm__ __volatile__("mtfsf 0xFF, %0" : : "f"(zero));
	__asm__ __volatile__("vspltisw 0, 0\n\tmtvscr 0" : : : "v0");
}

/* what a thread's entry takes: one word, and the descriptor is the same for all */
struct thread_start {
	void (*fn)(void *);
	void *arg;
};
#define THREADS_MAX 16u
static struct thread_start thread_starts[THREADS_MAX];
static uint32_t thread_count;

__attribute__((used)) static void thread_enter(uint64_t start)
{
	const struct thread_start *s = (const struct thread_start *)(uintptr_t)start;
	fp_init();
	s->fn(s->arg);
	sys_ppu_thread_exit(0);
}
LV2_OPD(lv2_thread_opd, thread_enter);

int64_t lv2_thread_start(uint64_t *id, void (*fn)(void *), void *arg, int32_t prio, uint32_t stack, const char *name)
{
	struct thread_start *s;
	uint32_t slot = __atomic_fetch_add(&thread_count, 1, __ATOMIC_RELAXED);
	if (slot >= THREADS_MAX)
		lv2_fatal("more than 16 threads were started: the last is", name);
	s = &thread_starts[slot];
	s->fn = fn;
	s->arg = arg;
	return lv2_answer("sys_ppu_thread_create", 0, name, 0,
			  sys_ppu_thread_create(lv2_ptr(id), lv2_ptr(&lv2_thread_opd), lv2_ptr(s), prio, stack,
						1 /* joinable */, lv2_ptr(name)));
}

int64_t lv2_thread_join(uint64_t id)
{
	uint64_t status = 0;
	return LV2_CALL(0, "a thread's end", sys_ppu_thread_join, id, lv2_ptr(&status));
}

/* the way out: a program that is still there LEAVE_US after it was to go ends, and the system's menu comes back */
static volatile uint32_t leaving; /* the number of the start that goes on, 0 for none */
static void leave_watch(void *start)
{
	LV2_SC(sys_timer_usleep, LEAVE_US);
	if (leaving != (uint32_t)(uintptr_t)start)
		return;
	lv2_step("the next program did not come in 5 seconds: this one ends");
	lv2_exit(70);
}

/* the program at PATH in the place of this one, with ARGV (sys_game_process_exitspawn2's); it comes back when that did
 * not start. A kit with a port of cellAudio open went into the call and never ended (a console of 4.92), so all that
 * the modules have open is closed first, each step with a line before it: the log's last one names what hangs */
static void start_other(const char *path, uint32_t argv)
{
	static uint32_t starts;
	uint64_t id = 0;
	leaving = ++starts;
	lv2_thread_start(&id, leave_watch, (void *)(uintptr_t)starts, 500, 0x4000, "leave");
	while (closers_n)
		closers[--closers_n]();
	lv2_puts(CTIL_NAME ": starts ");
	lv2_puts(path);
	lv2_putc('\n');
	log_sync();
	sys_game_process_exitspawn2(lv2_ptr(path), argv, 0, 0, 0, START_PRIORITY, START_STACK_1M);
	leaving = 0;
	lv2_puts(CTIL_NAME ": it did not start\n");
}

/* the thread machinery's host mode: none yet (XSPE_THREADS_HOST off). The guest's threads take turns on this one, so its
 * lock keeps nobody out; its other functions are in no kit without host threads */
void CTIL_N(host_sched_lock)(void) {}
void CTIL_N(host_sched_unlock)(void) {}
void CTIL_N(host_sched_wait)(uint32_t who, uint64_t usec)
{
	(void)who;
	CTIL_N(host_sleep_usec)(usec);
}
void CTIL_N(host_sched_signal)(uint32_t who) { (void)who; }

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
/* SPU threads may cause page faults too: LV2 watches no area that they may enter and that does not say so (a PS3 of 4.92,
 * tests/lv2/fault.c). They may enter this one, so that a kit's SPU programs can read guest memory */
#define FAULTS_SPU 0x10000u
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
	if (LV2_CALL(0, "guest memory's addresses", sys_mmapper_allocate_address, size,
		     page | ACCESS_ANY | FAULTS_SPU, AREA_UNIT, lv2_ptr(&area)))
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
	say_free();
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
	die();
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
	if (path_own(path, self_dir, ".txt"))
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

/* a kit that recompiles (codelv2.c is in it) on a system that keeps its code from being written: it interprets, and says why */
extern int lv2_code_kept(void) __attribute__((weak));
static void args_interpret(void)
{
	uint32_t i;
	for (i = 0; i < args_n; i++)
		if (!strcmp(args[i], "--interp"))
			return;
	if (!lv2_code_kept || !lv2_code_kept())
		return;
	lv2_puts(CTIL_NAME ": this system lets no program write code (with PS3HEN a console does), so the recompiler cannot run: "
			   "--interp, the guest's program is interpreted\n");
	arg_add("--interp");
}

static int self_unknown;
static void self_find(int argc, char **argv)
{
	const char *slash = NULL;
	if (argc > 0 && argv[0]) {
#ifdef LV2_PROGRAM
		program = LV2_PROGRAM; /* a test's: the PS3's kit calls every program EBOOT.BIN */
#else
		program = argv[0];
#endif
		slash = strrchr(program, '/');
	}
	if (slash && slash != program && (size_t)(slash - program) < sizeof self_dir) {
		size_t n = strlen(slash + 1);
		memcpy(self_dir, program, (size_t)(slash - program));
		self_dir[slash - program] = 0;
		if (strcmp(slash + 1, "EBOOT.BIN") && n && n < sizeof self_name) {
			lv2_second = strcmp(slash + 1, menu_name) != 0;
			strcpy(self_name, slash + 1);
			if (n > 5 && !strcmp(self_name + n - 5, ".self"))
				self_name[n - 5] = 0;
		}
		return;
	}
	strcpy(self_dir, DIR_TMP);
	self_unknown = 1;
}

int32_t CTIL_N(host_arg_byte)(uint32_t i, uint32_t k)
{
	if (i >= args_n)
		return -2;
	return k < strlen(args[i]) ? (int32_t)ctil_host_to_guest_byte((uint8_t)args[i][k]) : -1;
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
	char kname[SETTING_NAME_MAX];
	if (i >= args_n)
		return -1;
	return CTIL_N(setting_put)(ctil_kit_name(name, kname, sizeof kname), i ? args[i - 1] : NULL, args[i]);
}

/* an N64's RDP lists are not recorded here (--rdp-record): said once, when asked for */
uint32_t CTIL_N(host_n64_rdp_recorded)(uint32_t frame)
{
	static uint8_t said;
	const char *path = said ? NULL : CTIL_N(setting)("N64_RDP_RECORD");
	(void)frame;
	said = 1;
	if (path && *path)
		lv2_puts(CTIL_NAME ": --rdp-record: LV2 records none\n");
	return 0;
}
void CTIL_N(host_n64_rdp_record)(uint32_t kind, uint32_t a, uint32_t b) { (void)kind, (void)a, (void)b; }

/* nor the words that a PS1's program gives its GPU (--gpu-record) */
void CTIL_N(host_ps1_gpu_record)(uint32_t port, uint32_t w)
{
	static uint8_t said;
	const char *path = said ? NULL : CTIL_N(setting)("PS1_GPU_RECORD");
	(void)port, (void)w;
	said = 1;
	if (path && *path)
		lv2_puts(CTIL_NAME ": --gpu-record: LV2 records none\n");
}

/* no library routine has machine code of its own here (src/os/lv2/host.lisp), so none has to be made again */
#ifndef CTIL_HOST_BODY_HOST_CODE_EPOCH_KERN
uint32_t CTIL_N(host_code_epoch_kern)(void) { return 0; }
#endif

/* a fresh, empty directory for a setting: LV2 has no temporary directory that is emptied, so the run asks for
 * --fs-root */
int32_t CTIL_N(host_setting_fresh_dir)(const char *name)
{
	(void)name;
	REFUSE("a fresh directory for one run (host_setting_fresh_dir)");
	return -1;
}

/* LV2 runs one program of the user's at a time: the root is always this run's */
#ifndef CTIL_HOST_BODY_HOST_FS_ROOT_HOLD
int32_t CTIL_N(host_fs_root_hold)(uint32_t alone)
{
	(void)alone;
	return 0;
}
#endif

/* the N bytes of guest memory at EA as a string in BUF of PATH_BYTES bytes -> 0, or -1 when they do not fit */
static int guest_string(uint32_t ea, uint32_t n, char *buf)
{
	if (n >= PATH_BYTES || n > CTIL_N(mem_room)(ea))
		return -1;
	CTIL_N(host_mem_get)((uint8_t *)buf, ea, n);
	buf[n] = 0;
	return 0;
}

/* ---- host files (src/lib/hosts.lisp): the cartridge, a disc's image. A name that does not start with / is one of
 * the program's folder ---- */

#ifdef CTIL_LV2_LISP_HOST
/* what src/os/lv2/host.lisp, which has these functions in Lisp, calls */

/* the argument block (src/core/kmd.lisp): an argument that LV2 writes through points into it */
static _Alignas(16) uint8_t arg_block[4096];

static uint8_t *arg_at(uint32_t off, uint32_t bytes)
{
	if (off > sizeof arg_block || bytes > sizeof arg_block - off)
		lv2_fatal("an argument block access past its end", "arg_at");
	return arg_block + off;
}

void CTIL_N(host_dev_arg_set64)(uint32_t off, uint64_t v) { memcpy(arg_at(off, 8), &v, 8); }

uint32_t CTIL_N(host_dev_arg_get32)(uint32_t off)
{
	uint32_t v;
	memcpy(&v, arg_at(off, 4), 4);
	return v;
}

uint64_t CTIL_N(host_dev_arg_get64)(uint32_t off)
{
	uint64_t v;
	memcpy(&v, arg_at(off, 8), 8);
	return v;
}

uint64_t CTIL_N(host_dev_arg_addr)(uint32_t off) { return lv2_ptr(arg_at(off, 0)); }

uint64_t CTIL_N(host_dev_guest_addr)(uint32_t ea, uint32_t n)
{
	if (n > CTIL_N(mem_room)(ea))
		CTIL_N(host_mem_outside)(ea);
	return lv2_ptr(CTIL_MEM_PTR(ea));
}

int64_t CTIL_N(host_lv2_answer)(const char *call, uint32_t nr, const char *what, uint32_t expected, int64_t r)
{
	return lv2_answer(call, nr, what, expected, r);
}

static char file_path[PATH_BYTES];

uint32_t CTIL_N(host_lv2_file_path)(uint32_t name, uint32_t len)
{
	char given[PATH_BYTES];
	if (guest_string(name, len, given))
		return 0;
	if (given[0] == '/')
		memcpy(file_path, given, sizeof file_path);
	else if (path_join(file_path, self_dir, given))
		return 0;
	return lv2_ptr(file_path);
}

int32_t CTIL_N(host_lv2_start)(uint32_t path, uint64_t argv)
{
	static char to[PATH_BYTES];
	(void)path; /* FILE_PATH's address */
	memcpy(to, file_path, sizeof to);
	start_other(to, (uint32_t)argv);
	return -1;
}

int32_t CTIL_N(host_self_dir)(uint32_t ea, uint32_t max)
{
	size_t n = strlen(self_dir);
	if (n > max || n > CTIL_N(mem_room)(ea))
		return -1;
	CTIL_N(host_mem_put)((const uint8_t *)self_dir, ea, (uint32_t)n);
	return (int32_t)n;
}

int64_t CTIL_N(host_lv2_file_answer)(const char *call, uint32_t nr, uint32_t expected, int64_t r)
{
	return lv2_answer(call, nr, file_path, expected, r);
}
#else
#define HOST_FILE_MAX 16u
static int32_t host_fd[HOST_FILE_MAX]; /* LV2's descriptor + 1, 0: none */

int32_t CTIL_N(host_file_open)(uint32_t path, uint32_t len)
{
	char name[PATH_BYTES], full[PATH_BYTES];
	const char *p = name;
	uint32_t h;
	int64_t fd;
	if (guest_string(path, len, name))
		return -1;
	if (name[0] != '/') {
		if (path_join(full, self_dir, name))
			return -1;
		p = full;
	}
	for (h = 0; h < HOST_FILE_MAX && host_fd[h]; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fd = file_open(p, 0);
	if (fd < 0)
		return -1;
	host_fd[h] = (int32_t)fd + 1;
	return (int32_t)h;
}

static int32_t host_file_fd(uint32_t h) { return h < HOST_FILE_MAX ? host_fd[h] - 1 : -1; }

int64_t CTIL_N(host_file_size)(uint32_t h)
{
	int32_t fd = host_file_fd(h);
	int64_t n;
	if (fd < 0)
		return -4;
	n = file_size(fd);
	return n < 0 ? -5 : n;
}

int64_t CTIL_N(host_file_read)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	int32_t fd = host_file_fd(h);
	uint64_t room = CTIL_N(mem_room)(ea);
	int64_t r;
	if (fd < 0)
		return -4;
	if (n > room)
		n = (uint32_t)room;
	r = file_seek(fd, (int64_t)off, 0);
	if (r >= 0)
		r = file_read(fd, CTIL_MEM_PTR(ea), n);
	return r < 0 ? -5 : r;
}

int32_t CTIL_N(host_file_close)(uint32_t h)
{
	int32_t fd = host_file_fd(h);
	if (fd < 0)
		return -4;
	file_close(fd);
	host_fd[h] = 0;
	return 0;
}
#endif

/* ---- the guest's files, below --fs-root or fs/ in the program's folder ----
 *
 * A file opened to be made anew (created and emptied: a save) is written beside the old one, as <name>.part, and
 * takes its place at the close: written to the disk and renamed <name>.new, which is so always a whole file, then the
 * old one removed and the new one renamed (LV2 renames onto no file that is there). The power can go at any point:
 * until the old one is removed it is there, and from then on <name>.new is, which an open that finds no <name>
 * renames first. A write that failed (a full disk) leaves the old file. */

enum { FS_ENOENT = -1, FS_EEXIST = -2, FS_EISDIR = -3, FS_EBADF = -4, FS_EIO = -5, FS_EMFILE = -6, FS_EINVAL = -7,
       FS_ENOTDIR = -8, FS_ENOTEMPTY = -9 };

static int32_t fs_error(int64_t r)
{
	switch ((uint32_t)r) {
	case LV2_ENOENT: return FS_ENOENT;
	case LV2_EEXIST: return FS_EEXIST;
	case LV2_EISDIR: return FS_EISDIR;
	case LV2_EBADF: return FS_EBADF;
	case LV2_ENFILE:
	case LV2_EMFILE: return FS_EMFILE;
	case LV2_EINVAL: return FS_EINVAL;
	case LV2_ENOTDIR: return FS_ENOTDIR;
	case LV2_ENOTEMPTY: return FS_ENOTEMPTY;
	}
	return FS_EIO;
}

#define FS_PART ".part"
#define FS_NEW ".new"
#define FS_MAX 32u
static struct {
	int32_t fd;            /* LV2's descriptor + 1, 0: not open */
	uint32_t anew;         /* written as PATH.part */
	int64_t failed;        /* the first write's error */
	char path[PATH_BYTES]; /* of a file made anew */
} fs_files[FS_MAX];

static char fs_root[PATH_BYTES];
static uint32_t fs_changes; /* a listing kept from before the last one is read again (fs_list) */

/* the folder PATH and each above it that is not there made; that one cannot be is the first use's to say */
static void make_folders(const char *path)
{
	char p[PATH_BYTES];
	size_t i, n = strlen(path);
	memcpy(p, path, n + 1);
	/* the first name is a drive's (/dev_hdd0), which nobody makes */
	for (i = 1; i < n && p[i] != '/'; i++)
		;
	for (i++; i <= n; i++)
		if (i == n || p[i] == '/') {
			p[i] = 0;
			LV2_CALL(LV2_EEXIST, p, sys_fs_mkdir, lv2_ptr(p), 0777);
			p[i] = i == n ? 0 : '/';
		}
}

/* the host's path of the guest's LEN bytes at EA, in BUF -> 0, or -1: too long, or one that climbs (..) */
static int fs_path(uint32_t ea, uint32_t len, char *buf)
{
	char g[PATH_BYTES];
	const char *p;
	if (!fs_root[0]) {
		const char *given = CTIL_N(setting)("FS_ROOT");
		if (given && given[0] == '/' && strlen(given) < sizeof fs_root)
			strcpy(fs_root, given);
		else if (path_join(fs_root, self_dir, given ? given : "fs"))
			lv2_fatal("the folder of the guest's files has too long a path:", given ? given : "fs");
		make_folders(fs_root);
	}
	if (guest_string(ea, len, g))
		return -1;
	for (p = g; p; p = strchr(p, '/')) {
		while (*p == '/')
			p++;
		if (p[0] == '.' && p[1] == '.' && (p[2] == '/' || !p[2]))
			return -1;
	}
	for (p = g; *p == '/'; p++)
		;
	return path_join(buf, fs_root, p);
}

/* PATH with the ending END in BUF -> 0, or -1 when it does not fit */
static int fs_beside(char *buf, const char *path, const char *end)
{
	size_t n = strlen(path), k = strlen(end);
	if (n + k + 1 > PATH_BYTES)
		return -1;
	memcpy(buf, path, n);
	memcpy(buf + n, end, k + 1);
	return 0;
}

/* no file PATH is there: PATH.new, when it is, is the one of a close that the power cut -> 1 when it took its
 * name now */
static int fs_recover(const char *path)
{
	char p[PATH_BYTES];
	if (fs_beside(p, path, FS_NEW) || LV2_CALL(LV2_ENOENT, p, sys_fs_rename, lv2_ptr(p), lv2_ptr(path)))
		return 0;
	lv2_puts(CTIL_NAME ": ");
	lv2_puts(path);
	lv2_puts(": taken from its " FS_NEW ", which the last run wrote whole and did not get to rename\n");
	fs_changes++;
	return 1;
}

int32_t CTIL_N(host_fs_open)(uint32_t path, uint32_t len, uint32_t flags)
{
	char p[PATH_BYTES], part[PATH_BYTES];
	uint32_t h, k, anew;
	int64_t fd;
	if (fs_path(path, len, p))
		return FS_EINVAL;
	for (h = 0; h < FS_MAX && fs_files[h].fd; h++)
		;
	if (h == FS_MAX)
		return FS_EMFILE;
	anew = (flags & (O_CREATE | O_EXCLUDE | O_EMPTY)) == (O_CREATE | O_EMPTY) && (flags & O_ACC) != 0;
	if (anew) {
		struct lv2_stat st = { 0 };
		for (k = 0; k < FS_MAX; k++)
			if (fs_files[k].fd && fs_files[k].anew && !strcmp(fs_files[k].path, p))
				{
				lv2_puts(CTIL_NAME ": ");
				lv2_puts(p);
				lv2_puts(": being written already, and opened to be made anew once more: refused\n");
				return FS_EIO;
			}
		if (LV2_CALL(LV2_ENOENT, p, sys_fs_stat, lv2_ptr(p), lv2_ptr(&st)) == 0 && (st.mode & S_FMT) == S_DIR)
			return FS_EISDIR;
		if (fs_beside(part, p, FS_PART))
			return FS_EINVAL;
		fd = file_open(part, flags);
	} else {
		int must_be_new = (flags & O_CREATE) && (flags & O_EXCLUDE);
		fd = file_open(p, must_be_new ? 0 : flags & ~(O_CREATE | O_EXCLUDE));
		if (fd >= 0 && must_be_new) {
			file_close((int32_t)fd);
			return FS_EEXIST;
		}
		if ((uint32_t)fd == LV2_ENOENT && fs_recover(p)) {
			if (must_be_new)
				return FS_EEXIST;
			fd = file_open(p, flags);
		} else if ((uint32_t)fd == LV2_ENOENT && (flags & O_CREATE))
			fd = file_open(p, flags);
	}
	if (fd < 0)
		return fs_error(fd);
	if (flags & O_CREATE)
		fs_changes++;
	fs_files[h].fd = (int32_t)fd + 1;
	fs_files[h].anew = anew;
	fs_files[h].failed = 0;
	if (anew)
		strcpy(fs_files[h].path, p);
	return (int32_t)h;
}

static int32_t fs_fd(uint32_t h) { return h < FS_MAX ? fs_files[h].fd - 1 : -1; }

int32_t CTIL_N(host_fs_close)(uint32_t h)
{
	int32_t fd = fs_fd(h);
	const char *path;
	char part[PATH_BYTES], whole[PATH_BYTES];
	int64_t r, c;
	if (fd < 0)
		return FS_EBADF;
	fs_files[h].fd = 0;
	if (!fs_files[h].anew)
		return file_close(fd) ? FS_EIO : 0;
	fs_changes++;
	path = fs_files[h].path;
	fs_beside(part, path, FS_PART); /* (these fitted at the open) */
	fs_beside(whole, path, FS_NEW);
	r = fs_files[h].failed;
	if (!r)
		r = LV2_CALL(0, part, sys_fs_fsync, fd);
	c = file_close(fd);
	if (!r)
		r = c;
	if (!r) {
		/* (one is there when the power went before the old file was removed) */
		LV2_CALL(LV2_ENOENT, whole, sys_fs_unlink, lv2_ptr(whole));
		r = LV2_CALL(0, part, sys_fs_rename, lv2_ptr(part), lv2_ptr(whole));
	}
	if (r) {
		LV2_CALL(0, part, sys_fs_unlink, lv2_ptr(part));
		lv2_puts(CTIL_NAME ": ");
		lv2_puts(path);
		lv2_puts(": not written, and as it was before\n");
		return FS_EIO;
	}
	r = LV2_CALL(LV2_ENOENT, path, sys_fs_unlink, lv2_ptr(path));
	if (!r || (uint32_t)r == LV2_ENOENT)
		r = LV2_CALL(0, whole, sys_fs_rename, lv2_ptr(whole), lv2_ptr(path));
	return r ? FS_EIO : 0; /* (the new one is kept as PATH.new) */
}

static void fs_close_all(void)
{
	uint32_t h;
	for (h = 0; h < FS_MAX; h++)
		if (fs_files[h].fd)
			CTIL_N(host_fs_close)(h);
}

int64_t CTIL_N(host_fs_read)(uint32_t h, uint32_t ea, uint64_t n)
{
	int32_t fd = fs_fd(h);
	uint64_t room = CTIL_N(mem_room)(ea);
	int64_t r;
	if (fd < 0)
		return FS_EBADF;
	r = file_read(fd, CTIL_MEM_PTR(ea), n > room ? room : n);
	return r < 0 ? fs_error(r) : r;
}

int64_t CTIL_N(host_fs_write)(uint32_t h, uint32_t ea, uint64_t n)
{
	int32_t fd = fs_fd(h);
	uint64_t room = CTIL_N(mem_room)(ea);
	int64_t r;
	if (fd < 0)
		return FS_EBADF;
	r = file_write(fd, CTIL_MEM_PTR(ea), n > room ? room : n);
	if (r >= 0)
		return r;
	if (!fs_files[h].failed)
		fs_files[h].failed = r;
	return fs_error(r);
}

int64_t CTIL_N(host_fs_seek)(uint32_t h, int64_t off, uint32_t whence)
{
	int32_t fd = fs_fd(h);
	int64_t r;
	if (fd < 0)
		return FS_EBADF;
	r = file_seek(fd, off, whence);
	return r < 0 ? fs_error(r) : r;
}

int64_t CTIL_N(host_fs_size)(uint32_t h)
{
	int32_t fd = fs_fd(h);
	int64_t r;
	if (fd < 0)
		return FS_EBADF;
	r = file_size(fd);
	return r < 0 ? fs_error(r) : r;
}

int64_t CTIL_N(host_fs_stat)(uint32_t path, uint32_t len)
{
	char p[PATH_BYTES];
	struct lv2_stat st = { 0 };
	int64_t r;
	if (fs_path(path, len, p))
		return FS_EINVAL;
	r = LV2_CALL(LV2_ENOENT, p, sys_fs_stat, lv2_ptr(p), lv2_ptr(&st));
	if ((uint32_t)r == LV2_ENOENT && fs_recover(p))
		r = LV2_CALL(0, p, sys_fs_stat, lv2_ptr(p), lv2_ptr(&st));
	if (r)
		return fs_error(r);
	return (st.mode & S_FMT) == S_DIR ? FS_EISDIR : (int64_t)st.size;
}

int32_t CTIL_N(host_fs_mkdir)(uint32_t path, uint32_t len)
{
	char p[PATH_BYTES];
	int64_t r;
	if (fs_path(path, len, p))
		return FS_EINVAL;
	r = LV2_CALL(LV2_EEXIST, p, sys_fs_mkdir, lv2_ptr(p), 0777);
	fs_changes++;
	return r ? fs_error(r) : 0;
}

int32_t CTIL_N(host_fs_unlink)(uint32_t path, uint32_t len)
{
	char p[PATH_BYTES], whole[PATH_BYTES];
	int64_t r;
	if (fs_path(path, len, p))
		return FS_EINVAL;
	r = LV2_CALL(LV2_ENOENT, p, sys_fs_unlink, lv2_ptr(p));
	/* nor is it found again (fs_recover) */
	if (!fs_beside(whole, p, FS_NEW))
		LV2_CALL(LV2_ENOENT, whole, sys_fs_unlink, lv2_ptr(whole));
	fs_changes++;
	return r ? fs_error(r) : 0;
}

/* FROM takes the name TO, and the place of a file that has it. LV2 renames onto no file that is there (EEXIST, on a PS3 of
 * 4.92): one that does has done it all at the first call. Else by the steps of a close: FROM becomes TO.new, the old file is removed, TO.new takes its name. The power can go at any
 * point: TO is the old file, or the next open finds TO.new. A folder takes no other folder's place */
int32_t CTIL_N(host_fs_rename)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	char f[PATH_BYTES], t[PATH_BYTES], whole[PATH_BYTES], left[PATH_BYTES];
	struct lv2_stat sf = { 0 }, st = { 0 };
	int is_whole; /* FROM is TO.new already */
	int64_t r;
	if (fs_path(from, flen, f) || fs_path(to, tlen, t) || fs_beside(whole, t, FS_NEW) || fs_beside(left, f, FS_NEW))
		return FS_EINVAL;
	is_whole = !strcmp(f, whole);
	r = LV2_CALL(LV2_ENOENT, f, sys_fs_stat, lv2_ptr(f), lv2_ptr(&sf));
	if ((uint32_t)r == LV2_ENOENT && fs_recover(f))
		r = LV2_CALL(0, f, sys_fs_stat, lv2_ptr(f), lv2_ptr(&sf));
	if (r)
		return fs_error(r);
	if (!strcmp(f, t))
		return 0;
	fs_changes++;
	r = LV2_CALL(LV2_EEXIST, f, sys_fs_rename, lv2_ptr(f), lv2_ptr(t));
	if ((uint32_t)r == LV2_EEXIST) {
		r = LV2_CALL(0, t, sys_fs_stat, lv2_ptr(t), lv2_ptr(&st));
		if (r)
			return fs_error(r);
		if ((st.mode & S_FMT) == S_DIR)
			return (sf.mode & S_FMT) == S_DIR ? FS_ENOTEMPTY : FS_EISDIR;
		if ((sf.mode & S_FMT) == S_DIR)
			return FS_ENOTDIR;
		if (!is_whole) {
			LV2_CALL(LV2_ENOENT, whole, sys_fs_unlink, lv2_ptr(whole));
			r = LV2_CALL(0, f, sys_fs_rename, lv2_ptr(f), lv2_ptr(whole));
			if (r)
				return fs_error(r);
		}
		r = LV2_CALL(0, t, sys_fs_unlink, lv2_ptr(t));
		if (r) { /* the old one stays, and the new one under the name it had */
			if (!is_whole)
				LV2_CALL(0, whole, sys_fs_rename, lv2_ptr(whole), lv2_ptr(f));
			return fs_error(r);
		}
		/* from here on TO.new is the only one, and whole: an open of TO finds it, so this went, whatever LV2 says. An
		 * error would have a caller remove the file it wrote, which may be that one (src/lib/savefile.lisp) */
		LV2_CALL(0, whole, sys_fs_rename, lv2_ptr(whole), lv2_ptr(t));
		r = 0;
	}
	if (r)
		return fs_error(r);
	/* nor is a file FROM found again (fs_recover) */
	LV2_CALL(LV2_ENOENT, left, sys_fs_unlink, lv2_ptr(left));
	return 0;
}

/* a save's new file FROM over the save TO: the same, as LV2 has no links that a user makes and that would have to stay */
int32_t CTIL_N(host_fs_replace)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	return CTIL_N(host_fs_rename)(from, flen, to, tlen);
}

/* -- listing: one folder's names kept, in order, so that a walk by index reads the folder once -- */

#define LIST_MAX 4096u
#define LIST_TEXT 65536u
static struct {
	char dir[PATH_BYTES];
	uint32_t changes, n, used;
	uint32_t at[LIST_MAX]; /* a name's offset in TEXT; the byte before it is 1 for a folder */
	char text[LIST_TEXT];
} list;

static int list_below(uint32_t i, uint32_t k) { return strcmp(list.text + list.at[i], list.text + list.at[k]) < 0; }

static void list_swap(uint32_t i, uint32_t k)
{
	uint32_t t = list.at[i];
	list.at[i] = list.at[k];
	list.at[k] = t;
}

/* the heap of the first N names below I put right (the greatest first) */
static void list_sift(uint32_t i, uint32_t n)
{
	uint32_t k;
	for (; (k = 2 * i + 1) < n; i = k) {
		if (k + 1 < n && list_below(k, k + 1))
			k++;
		if (!list_below(i, k))
			return;
		list_swap(i, k);
	}
}

static int64_t fs_list(const char *dir)
{
	/* CellFsDirent (src/sys/ps3/lv2/fsdir.lisp, cell-fs-dirent): type 1 is a folder */
	struct {
		uint8_t type, len;
		char name[256];
	} e;
	int32_t fd = -1;
	uint32_t i;
	int64_t r;
	if (list.changes == fs_changes && !strcmp(list.dir, dir))
		return 0;
	list.dir[0] = 0;
	list.n = list.used = 0;
	r = LV2_CALL(LV2_ENOENT, dir, sys_fs_opendir, lv2_ptr(dir), lv2_ptr(&fd));
	if (r)
		return r;
	for (;;) {
		uint64_t got = 0;
		size_t k;
		r = LV2_CALL(0, dir, sys_fs_readdir, fd, lv2_ptr(&e), lv2_ptr(&got));
		if (r || got == 0)
			break;
		e.name[255] = 0;
		if (!strcmp(e.name, ".") || !strcmp(e.name, ".."))
			continue;
		k = strlen(e.name);
		if (list.n == LIST_MAX || list.used + k + 2 > LIST_TEXT) {
			lv2_puts(CTIL_NAME ": ");
			lv2_puts(dir);
			lv2_puts(": its names past the first ");
			put_num(list.n, 10, 1);
			lv2_puts(" are not listed\n");
			break;
		}
		list.text[list.used++] = e.type == 1;
		list.at[list.n++] = list.used;
		memcpy(list.text + list.used, e.name, k + 1);
		list.used += (uint32_t)k + 1;
	}
	LV2_CALL(0, dir, sys_fs_closedir, fd);
	if (r)
		return r;
	/* by their bytes, since LV2 gives them in no order: a heap's sort */
	for (i = list.n / 2; i-- > 0;)
		list_sift(i, list.n);
	for (i = list.n; i-- > 1;) {
		list_swap(0, i);
		list_sift(0, i);
	}
	list.changes = fs_changes;
	strcpy(list.dir, dir);
	return 0;
}

int32_t CTIL_N(host_fs_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max)
{
	char p[PATH_BYTES];
	const char *e;
	uint32_t k;
	int64_t r;
	if (fs_path(path, len, p))
		return FS_EINVAL;
	r = fs_list(p);
	if (r)
		return fs_error(r);
	if (index >= list.n)
		return FS_ENOENT;
	e = list.text + list.at[index];
	k = (uint32_t)strlen(e);
	if (k > max)
		k = max;
	CTIL_N(host_mem_put)((const uint8_t *)e, name, k);
	return (int32_t)k + (e[-1] ? 0x10000 : 0);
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
#ifndef CTIL_HOST_BODY_HOST_CONTROL_READ
uint32_t CTIL_N(host_control_read)(uint64_t frame) { (void)frame; return 0; }
#endif
#ifndef CTIL_HOST_BODY_HOST_CONTROL_ARG
uint64_t CTIL_N(host_control_arg)(void) { return 0; }
#endif
#ifndef CTIL_HOST_BODY_HOST_CONTROL_WAIT
uint32_t CTIL_N(host_control_wait)(uint64_t frame, uint32_t usec) { (void)frame; (void)usec; return 1; }
#endif
#ifndef CTIL_HOST_BODY_HOST_HAND_CLOSE
uint8_t CTIL_N(host_hand_close)(void) { return 0; }
#endif

#ifdef CTIL_AUDIO_NONE
static void lv2_audio_out_refuse(void)
{
	static int said;
	const char *path = CTIL_N(setting)("AUDIO_OUT");
	if (!said && path && *path) {
		said = 1;
		lv2_puts("audio: --audio-out is not on the LV2 host: no file is written\n");
	}
}
/* a build with no audio host drops the sound that a machine gives in blocks (audlv2.c plays it)
 * and opens no audio state ring; aout-start queries host_audio_info first and stops on 0, so
 * refuse --audio-out once from info, open, and block alike (#4196) */
uint32_t CTIL_N(host_audio_info)(uint32_t what) { (void)what; lv2_audio_out_refuse(); return 0; }
uint32_t CTIL_N(host_audio_open)(uint32_t ea, uint32_t rate)
{
	(void)ea, (void)rate;
	lv2_audio_out_refuse();
	return 0;
}
uint64_t CTIL_N(host_audio_commit)(uint32_t ea, uint32_t frames, uint64_t end) { (void)ea, (void)frames; return end; }
uint64_t CTIL_N(host_audio_played)(void) { return 0; }
uint64_t CTIL_N(host_audio_wait)(uint64_t frames) { return frames; }
void CTIL_N(host_audio_block)(uint32_t port, uint32_t ea, uint32_t channels, uint32_t level)
{
	(void)port, (void)ea, (void)channels, (void)level;
	lv2_audio_out_refuse();
}
void CTIL_N(host_audio_period)(uint64_t counter) { (void)counter; }
#endif

/* the host network (src/lib/nethost.lisp): no sockets are opened yet, so none is left to close */
#ifndef CTIL_HOST_BODY_HOST_NET_RESET
void CTIL_N(host_net_reset)(void) {}
#endif

#ifndef CTIL_HOST_BODY_HOST_STATE_GIVEN
uint8_t CTIL_N(host_state_given)(void) { return 0; }
#endif
int32_t CTIL_N(host_state_save)(void)
{
	REFUSE("save states");
	return -1;
}
/* 1: no state was given, as unix.c answers then */
#ifndef CTIL_HOST_BODY_HOST_STATE_LOAD
int32_t CTIL_N(host_state_load)(void) { return 1; }
#endif

/* ---- the start ---- */

/* the generated C's constructors, in their order (lv2.ld): liblv2 runs none */
extern void (*__init_array_start[])(void);
extern void (*__init_array_end[])(void);

int main(int argc, char **argv, char **envp)
{
	void (**f)(void);
	char menu[PATH_BYTES];
	int i;
	(void)envp;
	fp_init();
	for (f = __init_array_start; f < __init_array_end; f++)
		(*f)();
	lv2_tick_hz = (uint64_t)LV2_SC(sys_time_get_timebase_frequency);
	usec_start = lv2_usec();
	self_find(argc, argv);
	log_open();
	lv2_puts(CTIL_NAME ": the program is ");
	lv2_puts(program);
	lv2_putc('\n');
	if (self_unknown)
		lv2_puts(CTIL_NAME ": that is no path of LV2's: the options and the files are in " DIR_TMP "\n");
	args_file();
	for (i = 1; i < argc; i++)
		arg_add(argv[i]);
	args_interpret();
	mem_init();
	CTIL_N(main)();
	lv2_flush();
	fs_close_all();
	/* (a run that was asked to end has the status of a signal, and nothing is wrong with it) */
	if (lv2_stop && exit_status == 128 + lv2_stop)
		exit_status = 0;
	if (menu_again(menu)) {
		lv2_puts(CTIL_NAME ": the run is over, status ");
		CTIL_N(host_write_dec)(exit_status);
		lv2_putc('\n');
		start_other(menu, 0); /* back here, the end is the system's menu */
	}
	log_end(exit_status);
	return exit_status; /* the process's exit is liblv2's (start.c) */
}
