/* dos.c - the dos resolute's host functions and start-up, over the loader XSPE.COM.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each function of ../unix/unix.h is here, parallel to unix.c. What MS-DOS under the loader
 * cannot give is refused, said once on the console with its reason, and answers as "not
 * there" (-1, 0 or nothing), as unix.c does for a missing input:
 *   - host threads (XSPE_THREADS_HOST: a DOS build has the deterministic scheduler only)
 *   - save states (host_state_save, _load), audio out, the media layer (no FFmpeg), pads
 *     and the pad script, the PS3's disc key and licences, RSX dumps
 *   - the guest file system's directories moved to another directory, a file's time set to the
 *     guest's (its times are the DOS clock's)
 * Memory: guest memory is a region of zeros at DOS_MEM_BASE (CTIL_MEM_WINDOW bytes, paged in
 * when touched), or with CTIL_MEM_REGIONS one such region for each 256 MiB of offsets the mask
 * holds, at the offset itself (dos.h); the wide space at DOS_WMEM_BASE (not beside
 * the regions); the code cache at DOS_CODE_BASE. A host
 * file read into guest memory on whole pages is mapped (X_MAPFILE: its pages read from the
 * file when touched, dropped when clean and frames run out), not copied.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "ctilrt.h"
#include "cpuidrt.h"   /* host_cpuid, host_auxv/a64 features (src/lib/hosts.lisp) */
#include "cputoport.h" /* host_cputopo_* runtime cluster probe */
#include "dos.h"
#include "blobcache.h" /* host_blobcache_* freestanding no-op stubs */
#include "chainrec.h"
#include "setting.h"   /* the settings the command line gave: CTIL_N(setting), over the table below */

uint8_t *CTIL_N(mem);
uint8_t *CTIL_N(wmem);

/* ---- system calls ---- */

int32_t dos_sys(uint32_t n, uint32_t a0, uint32_t a1, uint32_t a2, uint32_t a3)
{
	int32_t r;
	uint32_t d;
	__asm__ __volatile__("pushl %%edi\n\tpushl %%esi\n\tpushl %%ecx\n\tpushl %%ebx\n\tpushl $0\n\t"
			     "int $0x80\n\taddl $20, %%esp"
			     : "=a"(r), "=d"(d)
			     : "a"(n), "b"(a0), "c"(a1), "S"(a2), "D"(a3)
			     : "memory", "cc");
	(void)d;
	return r;
}

uint64_t dos_clock(void)
{
	uint32_t lo, hi;
	__asm__ __volatile__("pushl $0\n\tint $0x80\n\taddl $4, %%esp" : "=a"(lo), "=d"(hi) : "a"(DOS_X_CLOCK)
			     : "memory", "cc");
	return (uint64_t)hi << 32 | lo;
}

/* ---- the console ---- */

static char con_buf[512];
static unsigned con_n;

void dos_flush(void)
{
	if (con_n)
		dos_sys(DOS_SYS_WRITE, 1, (uint32_t)(uintptr_t)con_buf, con_n, 0);
	con_n = 0;
}

/* 1 while the console's text has not ended its line (host_fresh_line) */
static int con_mid;

void dos_putc(int c)
{
	con_mid = c != '\n';
	if (c == '\n')
		con_buf[con_n++] = '\r';
	con_buf[con_n++] = (char)c;
	if (c == '\n' || con_n >= sizeof con_buf - 2)
		dos_flush();
}

#define TEXT_PUTC dos_putc
#define text_mid con_mid
#include "textout.h"
void dos_puts(const char *s) { text_puts(s); }
/* DOS has one console: an error's text goes where the rest does */
#ifndef CTIL_HOST_BODY_HOST_CONSOLE_ERROR
void CTIL_N(host_console_error)(uint8_t on) { (void)on; }
#endif

#define REFUSE(what)                                                                                                   \
	do {                                                                                                           \
		static unsigned said_;                                                                                 \
		text_refuse("DOS", what, &said_);                                                                              \
	} while (0)

/* ---- exit and the fatal-error path ---- */

static int exit_status;

void dos_exit(int status)
{
	dos_flush();
	dos_sys(DOS_SYS_EXIT, (uint32_t)status, 0, 0, 0);
	for (;;)
		;
}

void dos_fatal(const char *what, const char *where)
{
	dos_putc('\n');
	dos_puts(CTIL_NAME ": ");
	dos_puts(what);
	dos_puts(" at ");
	dos_puts(where);
	dos_putc('\n');
	dos_exit(70);
}

#if CTIL_KIT_EBCDIC != CTIL_EXEC_EBCDIC
void CTIL_N(trap_host)(const char *what, const char *where)
{
	dos_puts(CTIL_NAME ": trap: ");
	dos_fatal(what, where);
}
#endif

void CTIL_N(trap)(const char *what, const char *where)
{
	char wbuf[256], lbuf[256];
	dos_puts(CTIL_NAME ": trap: ");
	dos_fatal(ctil_kit_str(what, wbuf, sizeof wbuf), ctil_kit_str(where, lbuf, sizeof lbuf));
}

void CTIL_N(host_mem_outside)(uint32_t ea)
{
	dos_puts(CTIL_NAME ": guest memory offset ");
	put_num(ea, 16, 8);
	dos_puts(" is past the window\n");
	dos_exit(70);
}

void CTIL_N(host_mem_alias)(uint64_t ea)
{
	dos_puts(CTIL_NAME ": guest address ");
	put_num(ea, 16, 16);
	dos_puts(": its bits 59:28 are dropped by the {4:28} host map\n");
	dos_exit(70);
}

void CTIL_N(host_exit_status)(int32_t status) { exit_status = status; }
#ifndef CTIL_HOST_BODY_HOST_STOP_REQUESTED
int32_t CTIL_N(host_stop_requested)(void) { return 0; }
#endif

/* ---- the clock ---- */

static uint32_t clock_hz;

static uint64_t usec_now(void)
{
	uint64_t t = dos_clock();
	/* units * 10^6 / Hz in two parts: no overflow for 2^64 / 10^6 units */
	return t / clock_hz * 1000000u + t % clock_hz * 1000000u / clock_hz;
}

static uint64_t usec_start;

uint64_t CTIL_N(host_real_usec)(void) { return usec_now() - usec_start + 1; }

void CTIL_N(host_sleep_usec)(uint64_t us)
{
	uint64_t end = usec_now() + us;
	dos_flush();
	while (usec_now() < end)
		;
}

/* the waits (src/core/wait.lisp): MS-DOS has nobody to give the CPU to, so
   every way is the same loop on the clock, late by nothing a sleep adds */
#ifndef CTIL_HOST_BODY_HOST_WAIT_LATE
uint64_t CTIL_N(host_wait_late)(void) { return 0; }
#endif

void CTIL_N(host_wait_run)(uint64_t ns, uint8_t way, uint32_t mhz)
{
	uint64_t end = usec_now() + (ns + 999u) / 1000u;
	(void)way;
	(void)mhz;
	while (usec_now() < end)
		;
}

uint64_t CTIL_N(host_time_usec)(uint32_t clock)
{
	if (clock != 0)
		REFUSE("the date (host_time_usec 1): the epoch's microseconds are 0");
	return clock != 0 ? 0 : usec_now() - usec_start;
}

uint64_t CTIL_N(host_sched_usec)(void) { return usec_now(); }

static uint64_t guest_clock_ns(void) { return (usec_now() - usec_start) * 1000u; }

uint64_t CTIL_N(host_tsc)(void) { return guest_clock_ns(); }
#ifndef CTIL_HOST_BODY_HOST_TSC_SCALE
uint64_t CTIL_N(host_tsc_scale)(uint32_t hz) { (void)hz; return 0; }
#endif
#ifndef CTIL_HOST_BODY_HOST_TSC_OFFSET
uint64_t CTIL_N(host_tsc_offset)(uint32_t hz) { (void)hz; return 0; }
#endif

uint64_t CTIL_N(host_timebase)(void)
{
	uint64_t ns = guest_clock_ns();
	return ns / 1000000000u * 79800000u + ns % 1000000000u * 798u / 10000u;
}

uint64_t CTIL_N(host_a64_counter)(uint32_t hz)
{
	uint64_t ns = guest_clock_ns();
	return ns / 1000000000u * hz + ns % 1000000000u * hz / 1000000000u;
}

uint64_t CTIL_N(host_a32_counter)(void) { return CTIL_N(host_a64_counter)(19200000u); }

/* ---- the command line and the settings ---- */

#define ARGS_MAX 32
static int CTIL_N(argc);
static char *CTIL_N(argv)[ARGS_MAX + 1];
static char args_copy[128];

/* the loader's argument string split at blanks; argv[0] is the program */
static void args_split(void)
{
	char *p = args_copy;
	/* (copied by the loader: its own pages are supervisor-only) */
	if (dos_sys(DOS_X_ARGS, (uint32_t)(uintptr_t)args_copy, sizeof args_copy, 0, 0) < 0)
		args_copy[0] = 0;
	CTIL_N(argv)[0] = (char *)CTIL_NAME;
	CTIL_N(argc) = 1;
	for (;;) {
		while (*p == ' ' || *p == '\t')
			*p++ = 0;
		if (!*p || CTIL_N(argc) == ARGS_MAX)
			break;
		CTIL_N(argv)[CTIL_N(argc)++] = p;
		while (*p && *p != ' ' && *p != '\t')
			p++;
	}
	CTIL_N(argv)[CTIL_N(argc)] = NULL;
}

/* the settings the command line gave (host_arg_setting) or the run set (host_setting_set): setting.h's store on
 * MS-DOS. The DOS environment is the platform's alone (BLASTER, ULTRASND; a bitcode program's own getenv) */
#define SET_MAX 16
static struct {
	char name[40];
	const char *value;
	char own[256];
} settings[SET_MAX];
static unsigned settings_n;

const char *dos_getenv(const char *name)
{
	const char *e = (const char *)(uintptr_t)(uint32_t)dos_sys(DOS_X_ENV, 0, 0, 0, 0);
	size_t n = strlen(name);
	/* the block: NAME=value strings, an empty one last; DOS keeps names upper case */
	while (*e) {
		size_t k = strlen(e);
		if (k > n && e[n] == '=' && !strncmp(e, name, n))
			return e + n + 1;
		e += k + 1;
	}
	return NULL;
}

int32_t CTIL_N(host_arg_byte)(uint32_t i, uint32_t k)
{
	const char *a;
	if ((int64_t)i + 1 >= CTIL_N(argc))
		return -2;
	a = CTIL_N(argv)[i + 1];
	return k < strlen(a) ? (int32_t)ctil_host_to_guest_byte((uint8_t)a[k]) : -1;
}

int32_t CTIL_N(host_arg_setting)(const char *name, uint32_t i)
{
	char kname[sizeof settings[0].name];
	const char *hn = ctil_kit_name(name, kname, sizeof kname);
	size_t p = strlen(CTIL_ENV_PREFIX), n = strlen(hn);
	if ((int64_t)i + 1 >= CTIL_N(argc) || settings_n == SET_MAX || !n || p + n >= sizeof settings[0].name)
		return -1;
	memcpy(settings[settings_n].name, CTIL_ENV_PREFIX, p);
	memcpy(settings[settings_n].name + p, hn, n + 1);
	settings[settings_n].value = CTIL_N(argv)[i + 1];
	settings_n++;
	return 0;
}

/* the value the run gave the setting NAME (host_arg_setting, host_setting_set), or NULL: the DOS environment
 * is not read for it */
static const char *setting_given(const char *name)
{
	size_t p = strlen(CTIL_ENV_PREFIX);
	unsigned i;
	for (i = 0; i < settings_n; i++)
		if (!strcmp(settings[i].name + p, name))
			return settings[i].value && *settings[i].value ? settings[i].value : NULL;
	return NULL;
}

uint8_t CTIL_N(host_setting_given)(const char *name)
{
	char kname[sizeof settings[0].name];
	return setting_given(ctil_kit_name(name, kname, sizeof kname)) != NULL;
}

/* setting.h's read over this table: the resolutes' settings (--pad-script, --fs-root, --joy, ...) */
const char *CTIL_N(setting)(const char *name)
{
	return setting_given(name);
}

/* a fresh, empty directory for a setting: not made on MS-DOS (no temporary directory of its own, and a
 * removal at exit is not written): -1, so that the run asks for --fs-root */
#ifndef CTIL_HOST_BODY_HOST_SETTING_FRESH_DIR
int32_t CTIL_N(host_setting_fresh_dir)(const char *name)
{
	(void)name;
	return -1;
}
#endif

/* MS-DOS runs one program: the root is always this run's */
#ifndef CTIL_HOST_BODY_HOST_FS_ROOT_HOLD
int32_t CTIL_N(host_fs_root_hold)(uint32_t alone)
{
	(void)alone;
	return 0;
}
#endif

int32_t CTIL_N(host_setting_byte)(const char *name, uint32_t k)
{
	char kname[sizeof settings[0].name];
	const char *v = setting_given(ctil_kit_name(name, kname, sizeof kname));
	if (v == NULL)
		return -2;
	return k < strlen(v) ? (int32_t)ctil_host_to_guest_byte((uint8_t)v[k]) : -1;
}

static char *guest_string(uint32_t ea, uint32_t len, char *buf, size_t size);
static int32_t dos_call(uint32_t ax, uint32_t bx, uint32_t cx, const char *p1, const char *p2);

int32_t CTIL_N(host_setting_set)(const char *name, uint32_t ea, uint32_t len)
{
	char kname[sizeof settings[0].name], var[sizeof settings[0].name];
	const char *hn = ctil_kit_name(name, kname, sizeof kname);
	size_t p = strlen(CTIL_ENV_PREFIX), n = strlen(hn);
	unsigned i;
	if (!n || p + n >= sizeof var || len >= sizeof settings[0].own)
		return -1;
	memcpy(var, CTIL_ENV_PREFIX, p);
	memcpy(var + p, hn, n + 1);
	for (i = 0; i < settings_n; i++)
		if (!strcmp(settings[i].name, var))
			break;
	if (i == settings_n) {
		if (settings_n == SET_MAX)
			return -1;
		memcpy(settings[i].name, var, p + n + 1);
		settings_n++;
	}
	if (!guest_string(ea, len, settings[i].own, sizeof settings[i].own))
		return -1;
	settings[i].value = settings[i].own;
	return 0;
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
	memcpy(CTIL_N(mem_at)(ea), CTIL_N(argv)[i + 1], n);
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
	memcpy(CTIL_N(mem_at)(ea), CTIL_N(argv)[0], n);
	return (int32_t)n;
}

/* C's strtod (src/lib/hosts.lisp): dosrt.c has no correctly rounded decimal conversion, which needs big
 * integers; refused, said once, and a quiet NaN */
uint64_t CTIL_N(host_strtod)(uint32_t ea, uint32_t len, uint32_t single)
{
	(void)ea, (void)len, (void)single;
	REFUSE("strtod and strtof (dosrt.c has no decimal conversion)");
	return 0x7FF8000000000000ull;
}

/* ---- host files (src/lib/hosts.lisp) ---- */

#define HOST_FILE_MAX 16
static int32_t host_fd[HOST_FILE_MAX] = {-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1};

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

int32_t CTIL_N(host_file_open)(uint32_t path, uint32_t len)
{
	char name[128];
	int h;
	int32_t fd;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_fd[h] >= 0; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)name, 0, 0, 0);
	if (fd < 0)
		return -1;
	host_fd[h] = fd;
	return h;
}

static int32_t host_file_fd(uint32_t h) { return h < HOST_FILE_MAX ? host_fd[h] : -1; }

int64_t CTIL_N(host_file_size)(uint32_t h)
{
	int32_t fd = host_file_fd(h), n;
	if (fd < 0)
		return -4;
	n = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 2, 0);
	return n < 0 ? -5 : (int64_t)(uint32_t)n;
}

/* N bytes from OFF to guest memory at EA: the whole pages mapped (X_MAPFILE) when EA's host
 * address and OFF are both on page boundaries, the rest read */
int64_t CTIL_N(host_file_read)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	int32_t fd = host_file_fd(h);
	uint64_t room = CTIL_N(mem_room)(ea), done = 0;
	uint32_t at = (uint32_t)(uintptr_t)(CTIL_MEM_PTR(ea));
	int64_t size;
	if (fd < 0)
		return -4;
	if (n > room)
		n = (uint32_t)room;
	size = CTIL_N(host_file_size)(h);
	if (size < 0)
		return -5;
	if ((uint64_t)size <= off)
		return 0;
	if (n > (uint64_t)size - off)
		n = (uint32_t)((uint64_t)size - off);
	if (!(at & 0xFFF) && !(off & 0xFFF) && n >= 0x10000 && off < 0x80000000u) {
		uint32_t whole = n & ~0xFFFu;
		if (dos_sys(DOS_X_MAPFILE, at, (uint32_t)fd, (uint32_t)off, whole) == 0)
			done = whole;
	}
	if (done < n) {
		if (dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)(off + done), 0, 0) < 0)
			return -5;
		while (done < n) {
			int32_t k = dos_sys(DOS_SYS_READ, (uint32_t)fd, at + (uint32_t)done, (uint32_t)(n - done), 0);
			if (k < 0)
				return -5;
			if (k == 0)
				break;
			done += (uint32_t)k;
		}
	}
	return (int64_t)done;
}

int32_t CTIL_N(host_file_mkdir)(uint32_t path, uint32_t len)
{
	char name[128];
	int32_t attr;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	if (dos_call(0x3900, 0, 0, name, NULL) >= 0)
		return 0;
	attr = dos_call(0x4300, 0, 0, name, NULL);
	return (attr >= 0 && (attr & 0x10)) ? 0 : -1;
}

int32_t CTIL_N(host_file_close)(uint32_t h)
{
	int32_t fd = host_file_fd(h);
	if (fd < 0)
		return -4;
	dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
	host_fd[h] = -1;
	return 0;
}


/* the file named by the LEN bytes at PATH made, or emptied (int 21h 3Ch), then opened for reading and writing
 * -> a handle, -1 when it cannot be, -6 with every handle taken */
int32_t CTIL_N(host_file_create)(uint32_t path, uint32_t len)
{
	char name[128];
	int h;
	int32_t fd;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_fd[h] >= 0; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fd = dos_call(0x3C00, 0, 0, name, NULL);
	if (fd < 0)
		return -1;
	dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
	fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)name, 2, 0, 0);
	if (fd < 0)
		return -1;
	host_fd[h] = fd;
	return h;
}

/* N guest bytes at EA written at OFF of file H (DOS's offsets are 32 bits; a gap DOS leaves is not zeroed)
 * -> the bytes written, -4 for a handle not open, -5 when DOS refuses them */
int64_t CTIL_N(host_file_write)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	int32_t fd = host_file_fd(h);
	uint64_t room = CTIL_N(mem_room)(ea), done = 0;
	uint32_t at = (uint32_t)(uintptr_t)(CTIL_MEM_PTR(ea));
	if (fd < 0)
		return -4;
	if (n > room)
		return -5;
	if (off + n > 0xFFFFFFFFu || dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)off, 0, 0) < 0)
		return -5;
	while (done < n) {
		int32_t k = dos_sys(DOS_SYS_WRITE, (uint32_t)fd, at + (uint32_t)done, (uint32_t)(n - done), 0);
		if (k <= 0)
			return -5;
		done += (uint32_t)k;
	}
	return (int64_t)done;
}

/* the existing file named by the LEN bytes at PATH opened for reading and writing (int 21h 3Dh, mode 2), its bytes
 * kept -> a handle, -1 when there is none or it cannot be written, -6 with every handle taken */
int32_t CTIL_N(host_file_open_rw)(uint32_t path, uint32_t len)
{
	char name[128];
	int h;
	int32_t fd;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_fd[h] >= 0; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)name, 2, 0, 0);
	if (fd < 0)
		return -1;
	host_fd[h] = fd;
	return h;
}

/* the file named by the LEN bytes at PATH removed (int 21h 41h) -> 0, -1 when there is none or it cannot be */
int32_t CTIL_N(host_file_remove)(uint32_t path, uint32_t len)
{
	char name[128];
	if (!guest_string(path, len, name, sizeof name) || dos_call(0x4100, 0, 0, name, NULL) < 0)
		return -1;
	return 0;
}

/* the directory of the running binary (from argv[0]) at EA, at most MAX bytes -> length, or -1 */
int32_t CTIL_N(host_self_dir)(uint32_t ea, uint32_t max)
{
	const char *a0, *s1, *s2, *s;
	size_t n;
	if (CTIL_N(argc) < 1 || CTIL_N(argv)[0] == NULL)
		return -1;
	a0 = CTIL_N(argv)[0];
	s1 = strrchr(a0, '\\');
	s2 = strrchr(a0, '/');
	s = s1 && s2 ? (s1 > s2 ? s1 : s2) : (s1 ? s1 : s2);
	if (!s || s == a0)
		return -1;
	n = (size_t)(s - a0);
	if (n > max || n > CTIL_N(mem_room)(ea))
		return -1;
	memcpy(CTIL_N(mem_at)(ea), a0, n);
	return (int32_t)n;
}

/* 1 when the host file of LEN bytes at PATH can be opened read-only, 0 else (src/lib/hosts.lisp) */
uint32_t CTIL_N(host_file_exec_p)(uint32_t path, uint32_t len)
{
	char name[128];
	int32_t fd;
	if (!guest_string(path, len, name, sizeof name))
		return 0;
	fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)name, 0, 0, 0);
	if (fd < 0)
		return 0;
	(void)dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
	return 1u;
}

/* starting a child program is not implemented on MS-DOS yet -> -3 (src/lib/hosts.lisp) */
#ifndef CTIL_HOST_BODY_HOST_EXEC_RUN
int32_t CTIL_N(host_exec_run)(uint32_t ea, uint32_t len)
{
	(void)ea;
	(void)len;
	return -3;
}
#endif

/* MS-DOS runs one program at a time (src/lib/hosts.lisp) */
int32_t CTIL_N(host_child_start)(uint32_t slot, uint32_t ea, uint32_t len) { return (void)slot, (void)ea, (void)len, -3; }
int32_t CTIL_N(host_child_read)(uint32_t slot, uint32_t ea, uint32_t max) { return (void)slot, (void)ea, (void)max, -1; }
int32_t CTIL_N(host_child_end)(uint32_t slot) { return (void)slot, -1; }
void CTIL_N(host_child_stop)(uint32_t slot) { (void)slot; }

/* chmod is a no-op on MS-DOS (src/lib/hosts.lisp) */
#ifndef CTIL_HOST_BODY_HOST_FILE_CHMOD_EXEC
int32_t CTIL_N(host_file_chmod_exec)(uint32_t path, uint32_t len)
{
	(void)path;
	(void)len;
	return 0;
}
#endif

int64_t CTIL_N(host_file_dirent_size)(uint32_t path, uint32_t len, uint32_t index)
{
	(void)path, (void)len, (void)index;
	REFUSE("directory entry sizes (host_file_dirent_size)");
	return -1;
}

void CTIL_N(host_write_bytes)(uint32_t ea, uint32_t len)
{
	uint32_t i;
	for (i = 0; i < len; i++)
		dos_putc((int)ctil_guest_to_host_byte(*CTIL_N(mem_at)((uint32_t)(ea + i))));
}

#ifndef CTIL_HOST_BODY_HOST_DISC_KEY
int32_t CTIL_N(host_disc_key)(uint32_t ea)
{
	(void)ea;
	return -1;
}
#endif

#ifndef CTIL_HOST_BODY_HOST_NPDRM_LICENSE
int32_t CTIL_N(host_npdrm_license)(uint32_t cid, uint32_t ea)
{
	(void)cid, (void)ea;
	return -1;
}
#endif

/* ---- the guest file system below FS_ROOT (default KITFS) ----
 *
 * Names. FreeDOS without a long-name driver takes 8.3 names in one case; the guest's file systems
 * take long names and tell cases apart. Each component of a guest path has a DOS name in its DOS
 * directory:
 *   - a valid 8.3 name with no lower-case letter: itself;
 *   - a valid 8.3 name with lower-case letters: its upper-case form, recorded;
 *   - any other name, or one whose upper-case form is another recorded name's (case told apart),
 *     or XSPENAME.LST: an alias, recorded: up to 3 of its letters (upper case, '_' for a byte that
 *     8.3 does not take), '~', 4 base-32 digits of a hash of its exact bytes and a salt, and its
 *     extension when that is 1 to 3 letters 8.3 takes. The salt counts up while the alias is
 *     another's.
 * Recorded: the DOS directory's file XSPENAME.LST holds a line "ALIAS real-name" for it, so the
 * directory's entries give the real names (the file itself is hidden) and the names stay from run
 * to run. A name that is not recorded but whose upper-case form is an entry that no line names is
 * that entry (marked choice: a file that DOS tools put there has no case; such a name and its other
 * cases are one file). tools/dosload/dos86.py --fs makes and reads the same lists.
 */

enum { FS_ENOENT = -1, FS_EEXIST = -2, FS_EISDIR = -3, FS_EBADF = -4, FS_EIO = -5, FS_EMFILE = -6,
       FS_EINVAL = -7, FS_ENOTDIR = -8, FS_ENOTEMPTY = -9 };

#define FS_LST "XSPENAME.LST"
#define FS_PATH 128 /* the loader's paths: at most 127 bytes */

static const char *fs_root(void)
{
	const char *root = CTIL_N(setting)("FS_ROOT");
	return root && *root ? root : "KITFS";
}

/* X_DOS's buffer: DS:DX and DS:SI at 0, ES:DI at 128, the DTA at 256 (find first and next) */
static char dos_io[512];

/* int 21h AX with BX, CX, DS:DX = DS:SI = P1, ES:DI = P2 (NULL: as they are) -> AX, or -(the DOS error) */
static int32_t dos_call(uint32_t ax, uint32_t bx, uint32_t cx, const char *p1, const char *p2)
{
	if (p1)
		strcpy(dos_io, p1);
	if (p2)
		strcpy(dos_io + 128, p2);
	return dos_sys(DOS_X_DOS, ax | cx << 16, bx, (uint32_t)(uintptr_t)dos_io, sizeof dos_io);
}

/* ---- the C bitcode's system calls (src/isa/cbc/sys.lisp), as unix.c answers them ----
 * Through DOS handles (0 to 2 the console's): the loader's read, write, open, close and lseek, int 21h for
 * the rest. Paths are DOS's as given (no FS_ROOT, no long names: the guest file system's are a machine's).
 * A result is a value or minus one of the bitcode's error numbers (tools/xcc's <errno.h>, Linux's). */

/* a DOS error (the loader's -AX) as the bitcode's */
static int64_t cbc_dos_err(int32_t r)
{
	switch (-r) {
	case 2: case 3: return -2;              /* file or path not found: ENOENT */
	case 4: return -24;                     /* too many open files: EMFILE */
	case 5: return -13;                     /* access denied: EACCES */
	case 6: return -9;                      /* invalid handle: EBADF */
	case 80: return -17;                    /* file exists: EEXIST */
	}
	dos_puts(CTIL_NAME ": cbc sys: DOS error ");
	CTIL_N(host_write_dec)(-r);
	dos_puts(" has no number in the bitcode's <errno.h>: EIO (5) in its place\n");
	return -5;
}

/* a program xcc made with --native keeps its errno here (unix.h): DOS has no C library with one */
int *__xcc_errno(void)
{
	static int e;

	return &e;
}

int64_t CTIL_N(host_cbc_sys)(uint32_t k, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4,
                             uint64_t a5)
{
	char p0[128], p1[128];
	uint8_t *p;
	uint32_t m;
	int32_t r;

	(void)a3, (void)a4, (void)a5;
	switch (k) {
	case 1: /* read */
		m = CTIL_N(cbc_span)(a1, a2, &p);
		r = dos_sys(DOS_SYS_READ, (uint32_t)a0, (uint32_t)(uintptr_t)p, m, 0);
		return r < 0 ? cbc_dos_err(r) : r;
	case 2: /* write: the console's own text first, in order */
		if (a0 == 1 || a0 == 2)
			dos_flush();
		m = CTIL_N(cbc_span)(a1, a2, &p);
		r = dos_sys(DOS_SYS_WRITE, (uint32_t)a0, (uint32_t)(uintptr_t)p, m, 0);
		return r < 0 ? cbc_dos_err(r) : r;
	case 3: /* open: O_CREAT and O_TRUNC by int 21h 3Ch (create, or truncate), then the access asked;
		 * O_APPEND by a seek to the end */
		if (!CTIL_N(cbc_open_flags_ok)(a1))
			return -22;                     /* EINVAL */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return -36;
		if (a1 & 0x200 || a1 & 0x40) {
			r = (a1 & 0x200) ? -2 : dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)p0, 0, 0, 0);
			if (r >= 0)
				dos_sys(DOS_SYS_CLOSE, (uint32_t)r, 0, 0, 0);
			else if ((r = dos_call(0x3C00, 0, 0, p0, NULL)) >= 0)
				dos_sys(DOS_SYS_CLOSE, (uint32_t)r, 0, 0, 0);
			else
				return cbc_dos_err(r);
		}
		r = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)p0, (uint32_t)(a1 & 3), 0, 0);
		if (r >= 0 && (a1 & 0x400))
			dos_sys(DOS_SYS_LSEEK, (uint32_t)r, 0, 2, 0);
		return r < 0 ? cbc_dos_err(r) : r;
	case 4: /* close */
		r = dos_sys(DOS_SYS_CLOSE, (uint32_t)a0, 0, 0, 0);
		return r < 0 ? cbc_dos_err(r) : 0;
	case 5: /* seek: DOS's offsets are 32 bits */
		if (a2 > 2)
			return -22;                     /* EINVAL */
		if ((int64_t)a1 != (int32_t)a1)
			return -75;                     /* EOVERFLOW */
		r = dos_sys(DOS_SYS_LSEEK, (uint32_t)a0, (uint32_t)a1, (uint32_t)a2, 0);
		return r < 0 ? cbc_dos_err(r) : (int64_t)(uint32_t)r;
	case 6: /* unlink */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return -36;
		r = dos_call(0x4100, 0, 0, p0, NULL);
		return r < 0 ? cbc_dos_err(r) : 0;
	case 7: /* rename: DOS's refuses an existing target, the bitcode's replaces it */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0) || !CTIL_N(cbc_path)(a1, p1, sizeof p1))
			return -36;
		dos_call(0x4100, 0, 0, p1, NULL);
		r = dos_call(0x5600, 0, 0, p0, p1);
		return r < 0 ? cbc_dos_err(r) : 0;
	case 8: { /* clock: two 64-bit words, seconds then nanoseconds; DOS has no date (host_time_usec) */
		uint64_t ns = usec_now() * 1000u;
		uint64_t two[2];

		if (a0 == 0) {
			REFUSE("the date (the bitcode's sys clock 0): its seconds are 0");
			ns = 0;
		}
		two[0] = ns / 1000000000u, two[1] = ns % 1000000000u;
		if (CTIL_N(mem_room)((uint32_t)a1) < 16)
			return -14;
		CTIL_N(mem_copy_to)((uint32_t)a1, (const uint8_t *)two, 16);
		return 0;
	}
	case 9: /* getpid: one program */
		return 1;
	case 10: { /* map */
		uint64_t at = CTIL_N(cbc_map)(a0);

		return at ? (int64_t)at : -12;
	}
	case 11: /* unmap: map never gives the pages again, so they stay as they are */
		return 0;
	case 12: /* arg: the command line's argument a0 after the kit's name (host_arg's) */
		if (a0 + 1 >= (uint64_t)CTIL_N(argc))
			return -2;
		return CTIL_N(cbc_string_out)(CTIL_N(argv)[a0 + 1], a1, a2);
	case 13: { /* env: the environment's a0 */
		const char *v;

		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return -36;
		v = dos_getenv(p0);
		return v == NULL ? -2 : CTIL_N(cbc_string_out)(v, a1, a2);
	}
	}
	dos_puts(CTIL_NAME ": cbc sys ");
	CTIL_N(host_write_udec)(k);
	dos_puts(": no such call (src/isa/cbc/sys.lisp: 1 to 13 reach the host, 0 ends the program in the bitcode): "
		 "-ENOSYS\n");
	return -38;
}

int64_t CTIL_N(host_cbc_hcall)(uint32_t k)
{
	dos_puts(CTIL_NAME ": cbc hcall ");
	CTIL_N(host_write_udec)(k);
	dos_puts(": this machine calls no host function (an ahead-of-time object does): -ENOSYS\n");
	return -38;
}

/* a find's entry (the DTA of int 21h 4Eh and 4Fh: the attribute at 21, the time at 22, the date
 * at 24, the size at 26, the name at 30) *(unverified: the layout from memory of Ralf Brown's
 * Interrupt List; FreeDOS keeps the search's state in the DTA's first 21 bytes, so a copy of
 * the DTA goes on with it)* */
struct fs_find {
	uint8_t attr;
	uint16_t time, date;
	uint32_t size;
	char name[13];
};

static int fs_found(int32_t r, struct fs_find *f)
{
	const uint8_t *d = (const uint8_t *)dos_io + 256;
	if (r < 0)
		return 0;
	f->attr = d[21];
	f->time = (uint16_t)(d[22] | d[23] << 8);
	f->date = (uint16_t)(d[24] | d[25] << 8);
	f->size = (uint32_t)d[26] | (uint32_t)d[27] << 8 | (uint32_t)d[28] << 16 | (uint32_t)d[29] << 24;
	memcpy(f->name, d + 30, 13);
	f->name[12] = 0;
	return 1;
}

/* the first entry PATTERN names, directories, hidden and system files too -> 1, or 0 for none */
static int fs_first(const char *pattern, struct fs_find *f) { return fs_found(dos_call(0x4E00, 0, 0x16, pattern, NULL), f); }
static int fs_next(struct fs_find *f) { return fs_found(dos_call(0x4F00, 0, 0, NULL, NULL), f); }

static int fs_isdir(const struct fs_find *f) { return (f->attr & 0x10) != 0; }

/* DIR '\' NAME in BUF -> 0, -1 when it does not fit */
static int fs_join(char *buf, const char *dir, const char *name)
{
	size_t d = strlen(dir), n = strlen(name);
	if (d + 1 + n >= FS_PATH)
		return -1;
	memcpy(buf, dir, d);
	buf[d] = '\\';
	memcpy(buf + d + 1, name, n + 1);
	return 0;
}

static int fs_exists(const char *dir, const char *name)
{
	char p[FS_PATH];
	struct fs_find f;
	return fs_join(p, dir, name) == 0 && fs_first(p, &f);
}

/* ---- the lists (XSPENAME.LST): the last LST_SLOTS directories' kept ---- */

#define LST_SLOTS 4
#define LST_SIZE 8192
static struct {
	char dir[FS_PATH]; /* the DOS directory ("": a free slot) */
	uint32_t n, age;
	char text[LST_SIZE];
} lst[LST_SLOTS];
static uint32_t lst_clock;

/* a directory renamed or removed: the kept lists forgotten */
static void lst_forget(void)
{
	unsigned s;
	for (s = 0; s < LST_SLOTS; s++)
		lst[s].dir[0] = 0;
}

static unsigned lst_load(const char *dir)
{
	char p[FS_PATH];
	unsigned s, old = 0;
	int32_t fd, k;
	for (s = 0; s < LST_SLOTS; s++) {
		if (lst[s].dir[0] && !strcmp(lst[s].dir, dir)) {
			lst[s].age = ++lst_clock;
			return s;
		}
		if (lst[old].dir[0] && (!lst[s].dir[0] || lst[s].age < lst[old].age))
			old = s;
	}
	s = old;
	strcpy(lst[s].dir, dir);
	lst[s].age = ++lst_clock;
	lst[s].n = 0;
	if (fs_join(p, dir, FS_LST) == 0 && (fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)p, 0, 0, 0)) >= 0) {
		k = dos_sys(DOS_SYS_READ, (uint32_t)fd, (uint32_t)(uintptr_t)lst[s].text, LST_SIZE, 0);
		dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
		if (k == LST_SIZE)
			REFUSE("a list of names (XSPENAME.LST) past 8 KiB: the rest is not read");
		lst[s].n = k > 0 ? (uint32_t)k : 0;
	}
	return s;
}

/* the line of slot S whose alias (REAL 0) or real name (REAL 1) is NAME: its alias copied to ALIAS
 * (NULL: not) -> its offset, or -1 */
static int32_t lst_find(unsigned s, int real, const char *name, char *alias)
{
	const char *t = lst[s].text, *end = t + lst[s].n, *p = t;
	size_t k = strlen(name);
	while (p < end) {
		const char *e = memchr(p, '\n', (size_t)(end - p)), *sp, *le;
		if (!e)
			e = end;
		le = e > p && e[-1] == '\r' ? e - 1 : e;
		sp = memchr(p, ' ', (size_t)(le - p));
		if (sp && sp - p <= 12) {
			const char *w = real ? sp + 1 : p;
			size_t wn = real ? (size_t)(le - sp - 1) : (size_t)(sp - p);
			if (wn == k && !memcmp(w, name, k)) {
				if (alias) {
					memcpy(alias, p, (size_t)(sp - p));
					alias[sp - p] = 0;
				}
				return (int32_t)(p - t);
			}
		}
		p = e + (e < end);
	}
	return -1;
}

/* slot S back to its file: removed when the list is empty */
static int lst_save(unsigned s)
{
	char p[FS_PATH];
	int32_t fd, k;
	if (fs_join(p, lst[s].dir, FS_LST) < 0)
		return -1;
	if (lst[s].n == 0) {
		dos_call(0x4100, 0, 0, p, NULL);
		return 0;
	}
	fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)p, 1, 0, 0);
	if (fd < 0)
		return -1;
	k = dos_sys(DOS_SYS_WRITE, (uint32_t)fd, (uint32_t)(uintptr_t)lst[s].text, lst[s].n, 0);
	dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
	return k == (int32_t)lst[s].n ? 0 : -1;
}

/* ---- guest names to DOS names ---- */

/* a byte an 8.3 name takes ('~' is the aliases') */
static int fs_char83(unsigned c)
{
	return ctil_is_alpha((int)c) || ctil_is_digit((int)c) ||
	       (c && c < 0x80 && strchr("_-!#$%&'(){}@^`", (int)c));
}

static char fs_upper(char c) { return ctil_to_upper(c); }

/* NAME a valid 8.3 name and not a device's */
static int fs_valid83(const char *name)
{
	static const char *const dev[] = {"CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4",
					   "LPT1", "LPT2", "LPT3", "CLOCK$"};
	char base[9];
	size_t i = 0, b, e = 0;
	unsigned d;
	while (name[i] && name[i] != '.') {
		if (i == 8 || !fs_char83((unsigned char)name[i]))
			return 0;
		base[i] = fs_upper(name[i]);
		i++;
	}
	b = i;
	if (b == 0)
		return 0;
	base[b] = 0;
	if (name[i] == '.') {
		for (i++; name[i]; i++, e++)
			if (e == 3 || !fs_char83((unsigned char)name[i]))
				return 0;
		if (e == 0)
			return 0;
	}
	for (d = 0; d < sizeof dev / sizeof dev[0]; d++)
		if (!strcmp(base, dev[d]))
			return 0;
	return 1;
}

/* the alias of NAME for SALT in ALIAS (13 bytes): FNV-1a of the salt's byte and the name's */
static void fs_alias(const char *name, unsigned salt, char *alias)
{
	static const char digit[] = "0123456789ABCDEFGHIJKLMNOPQRSTUV";
	const char *dot = strrchr(name, '.');
	uint32_t h = (2166136261u ^ (salt & 0xFFu)) * 16777619u;
	size_t i, k = 0, e;
	for (i = 0; name[i]; i++)
		h = (h ^ (unsigned char)name[i]) * 16777619u;
	for (i = 0; name[i] && &name[i] != dot && k < 3; i++)
		if (name[i] != '.')
			alias[k++] = fs_char83((unsigned char)name[i]) ? fs_upper(name[i]) : '_';
	alias[k++] = '~';
	for (i = 0; i < 4; i++)
		alias[k++] = digit[h >> (5 * i) & 31];
	if (dot && dot != name && (e = strlen(dot + 1)) >= 1 && e <= 3) {
		for (i = 1; i <= e && fs_char83((unsigned char)dot[i]); i++)
			;
		if (i > e) {
			alias[k++] = '.';
			for (i = 1; i <= e; i++)
				alias[k++] = fs_upper(dot[i]);
		}
	}
	alias[k] = 0;
}

/* Far directories. DOS takes a path of at most DOS_PATH_MAX bytes with its drive *(measured in
 * FreeDOS 1.4: a mkdir of 67 failed, of 59 worked; MS-DOS's current directory is 67 bytes with
 * its NUL (unverified))*, and a PS3 path is deep: a directory whose entries could pass that is
 * made far, ROOT\~FAR\<8 base-32 digits of a hash of its parent's DOS path and its name>, its
 * parent's list naming it by the line "*DIGITS real-name". A far directory is moved by its lines
 * alone (to any directory) */
#define DOS_PATH_MAX 66
static size_t fs_root_abs; /* the length of the root's whole DOS path (int 21h 60h) */

/* the whole DOS path's length of P, a path below the root */
static size_t fs_abs(const char *p) { return fs_root_abs + strlen(p) - strlen(fs_root()); }

/* the far directory ID's DOS path in P (ID "": the folder of them, with its '\\') */
static void fs_far_path(const char *id, char *p)
{
	const char *root = fs_root();
	size_t r = strlen(root);
	memcpy(p, root, r);
	memcpy(p + r, "\\~FAR\\", 6);
	strcpy(p + r + 6, id);
}

/* a far name for NAME in the DOS directory DIR and SALT in ID (9 bytes) */
static void fs_far_name(const char *dir, const char *name, uint32_t salt, char *id)
{
	static const char digit[] = "0123456789ABCDEFGHIJKLMNOPQRSTUV";
	uint32_t h = (2166136261u ^ (salt & 0xFFu)) * 16777619u, g;
	const char *p;
	unsigned i;
	for (p = dir; *p; p++)
		h = (h ^ (unsigned char)*p) * 16777619u;
	h = (h ^ '\\') * 16777619u;
	for (p = name; *p; p++)
		h = (h ^ (unsigned char)*p) * 16777619u;
	g = (h ^ 0x5Au) * 16777619u;
	for (i = 0; i < 4; i++) {
		id[i] = digit[h >> (5 * i) & 31];
		id[4 + i] = digit[g >> (5 * i + 7) & 31];
	}
	id[8] = 0;
}

/* a guest path resolved: its DOS path, and its last component */
struct fs_name {
	char path[FS_PATH];
	char dir[FS_PATH]; /* the DOS directory whose list names it */
	char real[256];    /* the last component as the guest gave it */
	char alias[13];    /* its DOS name, or '*' and a far directory's (fs_far) */
	uint8_t recorded;  /* the directory's list has its line */
	uint8_t record;    /* a new entry of that name needs a line */
};

/* the DOS name of the component NAME in the DOS directory DIR -> 0, or -1 when none is free */
static int fs_lookup(const char *dir, const char *name, struct fs_name *n)
{
	unsigned s = lst_load(dir), salt;
	size_t i;
	n->recorded = n->record = 0;
	if (!strcmp(name, ".") || !strcmp(name, "..")) {
		strcpy(n->alias, name);
		return 0;
	}
	if (lst_find(s, 1, name, n->alias) >= 0) {
		n->recorded = 1;
		return 0;
	}
	if (fs_valid83(name)) {
		for (i = 0; name[i]; i++)
			n->alias[i] = fs_upper(name[i]);
		n->alias[i] = 0;
		if (strcmp(n->alias, FS_LST) && lst_find(s, 0, n->alias, NULL) < 0) {
			n->record = strcmp(name, n->alias) && !fs_exists(dir, n->alias);
			return 0;
		}
	}
	for (salt = 0; salt < 256; salt++) {
		fs_alias(name, salt, n->alias);
		if (lst_find(s, 0, n->alias, NULL) < 0 && !fs_exists(dir, n->alias)) {
			n->record = 1;
			return 0;
		}
	}
	return -1;
}

static int fs_record(const struct fs_name *n);

/* the LEN-byte guest path G in N -> 0, or -1 (too long, a byte below 0x20, no alias free) */
static int fs_resolve_name(const char *g, size_t len, struct fs_name *n)
{
	const char *root = fs_root();
	size_t at = strlen(root), i = 0, k, a;
	if (at >= FS_PATH)
		return -1;
	memcpy(n->path, root, at + 1);
	memcpy(n->dir, root, at + 1);
	n->real[0] = n->alias[0] = 0;
	n->recorded = n->record = 0;
	while (i < len) {
		while (i < len && g[i] == '/')
			i++;
		if (i == len)
			break;
		for (k = 0; i < len && g[i] != '/'; i++, k++) {
			if (k + 1 >= sizeof n->real || (unsigned char)g[i] < 0x20)
				return -1;
			n->real[k] = g[i];
		}
		n->real[k] = 0;
		memcpy(n->dir, n->path, at + 1);
		if (fs_lookup(n->path, n->real, n) < 0)
			return -1;
		if (n->alias[0] == '*') {
			fs_far_path(n->alias + 1, n->path);
			at = strlen(n->path);
			continue;
		}
		a = strlen(n->alias);
		if (at + 1 + a >= FS_PATH)
			return -1;
		n->path[at] = '\\';
		memcpy(n->path + at + 1, n->alias, a + 1);
		at += 1 + a;
	}
	return 0;
}

/* a new directory N where it is: when its entries' DOS paths could pass DOS_PATH_MAX, far (its
 * alias '*' and a far name) -> 0, or -1 */
static int fs_mkdir_name(struct fs_name *n)
{
	char p[FS_PATH];
	struct fs_find f;
	uint32_t salt;
	if (fs_abs(n->path) + 13 > DOS_PATH_MAX) {
		for (salt = 0;; salt++) {
			if (salt == 256)
				return -1;
			n->alias[0] = '*';
			fs_far_name(n->dir, n->real, salt, n->alias + 1);
			fs_far_path(n->alias + 1, p);
			if (!fs_first(p, &f))
				break;
		}
		fs_far_path("", p);
		p[strlen(p) - 1] = 0;
		dos_sys(DOS_SYS_MKDIR, (uint32_t)(uintptr_t)p, 0, 0, 0);
		fs_far_path(n->alias + 1, n->path);
		n->record = 1;
	}
	if (dos_sys(DOS_SYS_MKDIR, (uint32_t)(uintptr_t)n->path, 0, 0, 0) < 0)
		return -1;
	if (fs_record(n) < 0) {
		dos_call(0x3A00, 0, 0, n->path, NULL);
		return -2;
	}
	return 0;
}

/* the LEN-byte guest path at EA in N, as fs_resolve_name; the first time, the root and the
 * mounts' folders are made (as unix.c's fs_root) */
static int fs_resolve(uint32_t ea, uint32_t len, struct fs_name *n)
{
	static const char *const mounts[] = {"/dev_hdd0", "/dev_hdd1", "/dev_usb000", "/dev_bdvd", "/app_home"};
	static int made;
	char g[1024];
	uint32_t i;
	if (!made) {
		struct fs_find f;
		made = 1;
		dos_sys(DOS_SYS_MKDIR, (uint32_t)(uintptr_t)fs_root(), 0, 0, 0);
		/* the root's whole DOS path (int 21h 60h, truename), for DOS_PATH_MAX */
		fs_root_abs = dos_call(0x6000, 0, 0, fs_root(), NULL) >= 0 ? strlen(dos_io + 128) : strlen(fs_root()) + 3;
		for (i = 0; i < sizeof mounts / sizeof mounts[0]; i++)
			if (fs_resolve_name(mounts[i], strlen(mounts[i]), n) == 0 && !fs_first(n->path, &f))
				fs_mkdir_name(n);
	}
	if (len >= sizeof g)
		return -1;
	for (i = 0; i < len; i++)
		g[i] = (char)*CTIL_N(mem_at)((uint32_t)(ea + i));
	return fs_resolve_name(g, len, n);
}


/* N's line added to its directory's list (when it needs one) -> 0, or -1 */
static int fs_record(const struct fs_name *n)
{
	size_t a = strlen(n->alias), r = strlen(n->real);
	unsigned s;
	if (!n->record)
		return 0;
	s = lst_load(n->dir);
	if (lst[s].n + a + r + 3 > LST_SIZE) {
		REFUSE("a list of names (XSPENAME.LST) past 8 KiB: a new long name");
		return -1;
	}
	memcpy(lst[s].text + lst[s].n, n->alias, a);
	lst[s].text[lst[s].n + a] = ' ';
	memcpy(lst[s].text + lst[s].n + a + 1, n->real, r);
	memcpy(lst[s].text + lst[s].n + a + 1 + r, "\r\n", 2);
	lst[s].n += (uint32_t)(a + r + 3);
	return lst_save(s);
}

/* N's line taken out of its directory's list (when it has one) */
static void fs_unrecord(const struct fs_name *n)
{
	unsigned s;
	int32_t at;
	const char *t, *e;
	if (!n->recorded)
		return;
	s = lst_load(n->dir);
	at = lst_find(s, 0, n->alias, NULL);
	if (at < 0)
		return;
	t = lst[s].text + at;
	e = memchr(t, '\n', lst[s].n - (uint32_t)at);
	e = e ? e + 1 : lst[s].text + lst[s].n;
	memmove(lst[s].text + at, e, (size_t)(lst[s].text + lst[s].n - e));
	lst[s].n -= (uint32_t)(e - t);
	lst_save(s);
}

/* ---- directory entries: the last directory listed is kept until a change ---- */

#define LS_MAX 256
static struct {
	char dir[FS_PATH]; /* "": none kept */
	uint32_t n, used, host;
	uint16_t at[LS_MAX];
	uint8_t isdir[LS_MAX];
	char pool[16384];
} ls;

static void fs_changed(void) { ls.dir[0] = 0; }

/* the real name of the line at AT of slot S in REAL (256 bytes) */
static void lst_real(unsigned s, int32_t at, char *real)
{
	const char *t = lst[s].text + at, *end = lst[s].text + lst[s].n, *sp = memchr(t, ' ', (size_t)(end - t)), *e = sp;
	size_t k;
	while (e < end && *e != '\r' && *e != '\n')
		e++;
	k = (size_t)(e - sp - 1);
	memcpy(real, sp + 1, k < 255 ? k : 255);
	real[k < 255 ? k : 255] = 0;
}

static int ls_add(const char *real, int isdir)
{
	size_t k = strlen(real);
	if (ls.n == LS_MAX || ls.used + k + 1 > sizeof ls.pool) {
		REFUSE("a directory of more than 256 entries or 16 KiB of names: the rest is not listed");
		return -1;
	}
	memcpy(ls.pool + ls.used, real, k + 1);
	ls.at[ls.n] = (uint16_t)ls.used;
	ls.isdir[ls.n] = (uint8_t)isdir;
	ls.used += (uint32_t)(k + 1);
	ls.n++;
	return 0;
}

static void ls_sort(void)
{
	uint32_t i, j;
	/* by name (an insertion sort: a directory is small) */
	for (i = 1; i < ls.n; i++) {
		uint16_t a = ls.at[i];
		uint8_t d = ls.isdir[i];
		for (j = i; j > 0 && strcmp(ls.pool + ls.at[j - 1], ls.pool + a) > 0; j--) {
			ls.at[j] = ls.at[j - 1];
			ls.isdir[j] = ls.isdir[j - 1];
		}
		ls.at[j] = a;
		ls.isdir[j] = d;
	}
}

/* the DOS directory DIR's entries, by their guest names in byte order, kept in ls: what is in
 * it (not the list, nor the root's ~FAR) and its far directories */
static void ls_build(const char *dir)
{
	char p[FS_PATH], real[256];
	struct fs_find f;
	unsigned s = lst_load(dir);
	uint32_t i;
	int ok, root = !strcmp(dir, fs_root());
	int32_t at;
	ls.n = ls.used = 0;
	ls.host = 0;
	strcpy(ls.dir, dir);
	if (fs_join(p, dir, "*.*") < 0)
		return;
	for (ok = fs_first(p, &f); ok; ok = fs_next(&f)) {
		if (!strcmp(f.name, ".") || !strcmp(f.name, "..") || !strcmp(f.name, FS_LST) ||
		    (root && !strcmp(f.name, "~FAR")))
			continue;
		at = lst_find(s, 0, f.name, NULL);
		if (at >= 0)
			lst_real(s, at, real);
		else
			strcpy(real, f.name);
		if (ls_add(real, fs_isdir(&f)) < 0)
			break;
	}
	for (at = 0; at < (int32_t)lst[s].n;) {
		const char *e = memchr(lst[s].text + at, '\n', lst[s].n - (uint32_t)at);
		if (lst[s].text[at] == '*') {
			lst_real(s, at, real);
			if (ls_add(real, 1) < 0)
				break;
		}
		at = e ? (int32_t)(e - lst[s].text) + 1 : (int32_t)lst[s].n;
	}
	ls_sort();
}

/* the DOS directory P empty (no entry, no far directory), but for its list (which goes) -> 1 */
static int fs_dir_empty(const char *p)
{
	char q[FS_PATH];
	struct fs_find f;
	int lst_there = 0, ok;
	if (fs_join(q, p, "*.*") < 0)
		return 0;
	for (ok = fs_first(q, &f); ok; ok = fs_next(&f)) {
		if (!strcmp(f.name, FS_LST))
			lst_there = 1;
		else if (strcmp(f.name, ".") && strcmp(f.name, ".."))
			return 0;
	}
	if (lst_there) {
		unsigned s = lst_load(p);
		uint32_t i;
		for (i = 0; i < lst[s].n; i++)
			if (lst[s].text[i] == '*' && (i == 0 || lst[s].text[i - 1] == '\n'))
				return 0;
		lst[s].n = 0;
		lst_save(s);
	}
	return 1;
}

/* ---- the calls ---- */

#define FS_MAX 16
static int32_t fs_fd[FS_MAX];
static uint32_t fs_flags[FS_MAX];
static uint8_t fs_used[FS_MAX];
static char fs_hpath[FS_MAX][FS_PATH]; /* the DOS path each was opened by */
static struct fs_name fs_a, fs_b;

static int32_t fs_handle(uint32_t h) { return h < FS_MAX && fs_used[h] ? fs_fd[h] : -1; }

int32_t CTIL_N(host_fs_open)(uint32_t path, uint32_t len, uint32_t flags)
{
	struct fs_name *n = &fs_a;
	struct fs_find f;
	int h, had;
	int32_t fd;
	if (fs_resolve(path, len, n) < 0)
		return FS_EINVAL;
	for (h = 0; h < FS_MAX && fs_used[h]; h++)
		;
	if (h == FS_MAX)
		return FS_EMFILE;
	had = fs_first(n->path, &f);
	if (had && fs_isdir(&f))
		return FS_EISDIR;
	if (had && (flags & 0100) && (flags & 0200))
		return FS_EEXIST;
	if (!had && !(flags & 0100))
		return FS_ENOENT;
	/* a new file, or O_TRUNC on a write: made (empty); else opened as it is */
	if (!had || ((flags & 3) != 0 && (flags & 01000)))
		fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)n->path, 1, 0, 0);
	else
		fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)n->path, (flags & 3) ? 2 : 0, 0, 0);
	if (fd < 0)
		return FS_ENOENT;
	if (!had) {
		fs_changed();
		if (fs_record(n) < 0) {
			dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
			dos_call(0x4100, 0, 0, n->path, NULL);
			return FS_EIO;
		}
	}
	if (flags & 02000)
		dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 2, 0);
	fs_fd[h] = fd;
	fs_flags[h] = flags;
	fs_used[h] = 1;
	strcpy(fs_hpath[h], n->path);
	return h;
}

int32_t CTIL_N(host_fs_close)(uint32_t h)
{
	int32_t fd = fs_handle(h);
	if (fd < 0)
		return FS_EBADF;
	fs_used[h] = 0;
	/* (a network folder or a quota may say only here that the bytes had no room) */
	return dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0) < 0 ? FS_EIO : 0;
}

int64_t CTIL_N(host_fs_read)(uint32_t h, uint32_t ea, uint64_t n)
{
	int32_t fd = fs_handle(h), k;
	uint64_t room = CTIL_N(mem_room)(ea);
	if (fd < 0)
		return FS_EBADF;
	if (n > room)
		n = room;
	k = dos_sys(DOS_SYS_READ, (uint32_t)fd, (uint32_t)(uintptr_t)CTIL_N(mem_at)(ea), (uint32_t)n, 0);
	return k < 0 ? FS_EIO : (int64_t)k;
}

int64_t CTIL_N(host_fs_write)(uint32_t h, uint32_t ea, uint64_t n)
{
	int32_t fd = fs_handle(h), k;
	uint64_t room = CTIL_N(mem_room)(ea);
	if (fd < 0)
		return FS_EBADF;
	if (n > room)
		n = room;
	k = dos_sys(DOS_SYS_WRITE, (uint32_t)fd, (uint32_t)(uintptr_t)CTIL_N(mem_at)(ea), (uint32_t)n, 0);
	/* committed (int 21h 68h *(unverified)*: the buffers written and the directory entry's size set),
	 * so that what was written is there when the machine stops with the file open, as on unix */
	dos_call(0x6800, (uint32_t)fd, 0, NULL, NULL);
	return k < 0 || (uint64_t)k != n ? FS_EIO : (int64_t)k;
}

int64_t CTIL_N(host_fs_seek)(uint32_t h, int64_t off, uint32_t whence)
{
	int32_t fd = fs_handle(h), r;
	if (fd < 0)
		return FS_EBADF;
	r = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)off, whence > 2 ? 0 : whence, 0);
	return r < 0 ? FS_EINVAL : (int64_t)(uint32_t)r;
}

int64_t CTIL_N(host_fs_size)(uint32_t h)
{
	int32_t fd = fs_handle(h), here, end;
	if (fd < 0)
		return FS_EBADF;
	here = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 1, 0);
	end = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 2, 0);
	dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)here, 0, 0);
	return end < 0 ? FS_EIO : (int64_t)(uint32_t)end;
}

int64_t CTIL_N(host_fs_stat)(uint32_t path, uint32_t len)
{
	struct fs_find f;
	uint32_t h;
	if (fs_resolve(path, len, &fs_a) < 0)
		return FS_EINVAL;
	if (!fs_first(fs_a.path, &f))
		return FS_ENOENT;
	if (fs_isdir(&f))
		return FS_EISDIR;
	/* DOS writes a file's size to its directory entry at the close: an open file's is its handle's */
	for (h = 0; h < FS_MAX; h++)
		if (fs_used[h] && !strcmp(fs_hpath[h], fs_a.path))
			return CTIL_N(host_fs_size)(h);
	return (int64_t)f.size;
}

int32_t CTIL_N(host_fs_mkdir)(uint32_t path, uint32_t len)
{
	struct fs_name *n = &fs_a;
	struct fs_find f;
	if (fs_resolve(path, len, n) < 0)
		return FS_EINVAL;
	if (fs_first(n->path, &f))
		return FS_EEXIST;
	fs_changed();
	switch (fs_mkdir_name(n)) {
	case 0: return 0;
	case -1: return FS_ENOENT;
	default: return FS_EIO;
	}
}

int32_t CTIL_N(host_fs_unlink)(uint32_t path, uint32_t len)
{
	struct fs_name *n = &fs_a;
	struct fs_find f;
	if (fs_resolve(path, len, n) < 0)
		return FS_EINVAL;
	if (!fs_first(n->path, &f))
		return FS_ENOENT;
	if (fs_isdir(&f))
		return FS_EISDIR;
	if (dos_call(0x4100, 0, 0, n->path, NULL) < 0)
		return FS_EIO;
	fs_changed();
	fs_unrecord(n);
	return 0;
}

int32_t CTIL_N(host_fs_rmdir)(uint32_t path, uint32_t len)
{
	struct fs_name *n = &fs_a;
	struct fs_find f;
	if (fs_resolve(path, len, n) < 0)
		return FS_EINVAL;
	if (!fs_first(n->path, &f))
		return FS_ENOENT;
	if (!fs_isdir(&f))
		return FS_ENOTDIR;
	if (!fs_dir_empty(n->path))
		return FS_ENOTEMPTY;
	if (dos_call(0x3A00, 0, 0, n->path, NULL) < 0)
		return FS_EIO;
	fs_changed();
	lst_forget();
	fs_unrecord(n);
	return 0;
}

int32_t CTIL_N(host_fs_rename)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	struct fs_name *a = &fs_a, *b = &fs_b;
	struct fs_find f, t;
	if (fs_resolve(from, flen, a) < 0 || fs_resolve(to, tlen, b) < 0)
		return FS_EINVAL;
	if (!fs_first(a->path, &f))
		return FS_ENOENT;
	if (!strcmp(a->path, b->path))
		return 0;
	/* int 21h 56h does not replace *(unverified)*: the target goes first (a file a file, an empty directory a directory) */
	if (fs_first(b->path, &t)) {
		if (fs_isdir(&f) && !fs_isdir(&t))
			return FS_ENOTDIR;
		if (!fs_isdir(&f) && fs_isdir(&t))
			return FS_EISDIR;
		if (fs_isdir(&t) ? !fs_dir_empty(b->path) || dos_call(0x3A00, 0, 0, b->path, NULL) < 0
				 : dos_call(0x4100, 0, 0, b->path, NULL) < 0)
			return FS_ENOTEMPTY;
		fs_changed();
		fs_unrecord(b);
		if (fs_resolve(to, tlen, b) < 0)
			return FS_EIO;
	}
	fs_changed();
	if (a->alias[0] == '*') {
		/* a far directory: its lines move, its entries stay */
		fs_unrecord(a);
		strcpy(b->alias, a->alias);
		b->record = 1;
		return fs_record(b) < 0 ? FS_EIO : 0;
	}
	if (dos_call(0x5600, 0, 0, a->path, b->path) < 0) {
		/* MS-DOS renames a directory in its own parent only (int 21h 56h) *(unverified)* */
		if (fs_isdir(&f))
			REFUSE("a directory moved to another directory (int 21h 56h)");
		return fs_isdir(&f) ? FS_EIO : FS_ENOENT;
	}
	if (fs_isdir(&f))
		lst_forget();
	fs_unrecord(a);
	return fs_record(b) < 0 ? FS_EIO : 0;
}

/* a save's new file FROM over the save TO (src/lib/savefile.lisp) */
int32_t CTIL_N(host_fs_replace)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	struct fs_find t;
	/* a save that is read-only (attribute bit 0) stays */
	if (fs_resolve(to, tlen, &fs_b) >= 0 && fs_first(fs_b.path, &t) && (t.attr & 1))
		return FS_EIO;
	return CTIL_N(host_fs_rename)(from, flen, to, tlen);
}

static int32_t ls_entry(uint32_t index, uint32_t name, uint32_t max)
{
	uint32_t k, i;
	const char *e;
	if (index >= ls.n)
		return FS_ENOENT;
	e = ls.pool + ls.at[index];
	k = (uint32_t)strlen(e);
	if (k > max)
		k = max;
	for (i = 0; i < k; i++)
		*CTIL_N(mem_at)((uint32_t)(name + i)) = (uint8_t)e[i];
	return (int32_t)k + (ls.isdir[index] ? 0x10000 : 0);
}

/* Host paths use DOS names directly, outside the guest alias map. A new
 * enumeration refreshes the shared bounded listing even at the same path. */
int32_t CTIL_N(host_file_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max)
{
	char dir[FS_PATH], pattern[FS_PATH];
	struct fs_find f;
	uint32_t i;
	int ok;
	if (!len || !guest_string(path, len, dir, sizeof dir))
		return FS_EINVAL;
	for (i = 0; i < len; i++)
		if (dir[i] == '/')
			dir[i] = '\\';
	if (!index || !ls.host || strcmp(ls.dir, dir)) {
		if (len + 5 > sizeof pattern)
			return FS_EINVAL;
		strcpy(pattern, dir);
		strcpy(pattern + len, dir[len - 1] == '\\' ? "*.*" : "\\*.*");
		ls.n = ls.used = 0;
		ls.host = 1;
		strcpy(ls.dir, dir);
		for (ok = fs_first(pattern, &f); ok; ok = fs_next(&f)) {
			if (!strcmp(f.name, ".") || !strcmp(f.name, ".."))
				continue;
			if (ls_add(f.name, fs_isdir(&f)) < 0)
				break;
		}
		ls_sort();
	}
	return ls_entry(index, name, max);
}

int32_t CTIL_N(host_fs_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max)
{
	struct fs_find f;
	if (fs_resolve(path, len, &fs_a) < 0)
		return FS_EINVAL;
	if (ls.host || !ls.dir[0] || strcmp(ls.dir, fs_a.path)) {
		if (!fs_first(fs_a.path, &f))
			return FS_ENOENT;
		if (!fs_isdir(&f))
			return FS_ENOTDIR;
		ls_build(fs_a.path);
	}
	return ls_entry(index, name, max);
}

/* a DOS date and time (local, taken as UTC) in seconds since the Unix epoch: the days by
 * H. Hinnant's days_from_civil ("chrono-Compatible Low-Level Date Algorithms") *(unverified)* */
static int64_t fs_dos_time(uint16_t date, uint16_t time)
{
	int32_t y = 1980 + (date >> 9), m = date >> 5 & 15, d = date & 31, era, yoe, doy, doe, days;
	if (m < 1 || m > 12)
		m = 1;
	if (d < 1)
		d = 1;
	y -= m <= 2;
	era = y / 400;
	yoe = y - era * 400;
	doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1;
	doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
	days = era * 146097 + doe - 719468;
	return (int64_t)days * 86400 + (time >> 11) * 3600 + (time >> 5 & 63) * 60 + (time & 31) * 2;
}

int64_t CTIL_N(host_fs_mtime)(uint32_t path, uint32_t len)
{
	struct fs_find f;
	if (fs_resolve(path, len, &fs_a) < 0)
		return FS_EINVAL;
	if (!fs_first(fs_a.path, &f))
		return FS_ENOENT;
	return fs_dos_time(f.date, f.time);
}

/* to SIZE: a write of 0 bytes at SIZE cuts the file there (int 21h 40h, CX 0 *(unverified)*);
 * longer, zeros are written; the position stays */
int32_t CTIL_N(host_fs_ftruncate)(uint32_t h, uint64_t size)
{
	static const uint8_t zeros[4096];
	int32_t fd = fs_handle(h), here, end, k, r = 0;
	if (fd < 0 || (fs_flags[h] & 3) == 0)
		return FS_EBADF;
	if (size > 0x7FFFFFFFu)
		return FS_EINVAL;
	here = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 1, 0);
	end = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 2, 0);
	if (here < 0 || end < 0)
		return FS_EIO;
	if ((uint64_t)end < size)
		for (; (uint64_t)end < size; end += k) {
			uint32_t step = size - (uint64_t)end > sizeof zeros ? sizeof zeros : (uint32_t)(size - (uint64_t)end);
			k = dos_sys(DOS_SYS_WRITE, (uint32_t)fd, (uint32_t)(uintptr_t)zeros, step, 0);
			if (k != (int32_t)step) {
				r = FS_EIO;
				break;
			}
		}
	else if (dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)size, 0, 0) < 0 || dos_call(0x4000, (uint32_t)fd, 0, NULL, NULL) < 0)
		r = FS_EIO;
	dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)here, 0, 0);
	return r;
}

#ifndef CTIL_HOST_BODY_HOST_FS_GUEST_TIME
void CTIL_N(host_fs_guest_time)(int64_t seconds) { (void)seconds; }
#endif

/* ---- the HLE's log and TTY, the process ---- */

void CTIL_N(host_hle_log)(uint32_t what, const char *module, const char *name, uint32_t id)
{
	char mbuf[128], nbuf[128];
	const char *m = ctil_kit_str(module, mbuf, sizeof mbuf);
	const char *nm = ctil_kit_str(name, nbuf, sizeof nbuf);
	dos_puts(what < 2 ? "hle: " : "lv2: ");
	dos_puts(what == 0 ? "unknown NID " : what == 1 ? "TODO " : what == 2 ? "unknown syscall " : "TODO syscall ");
	if (what < 2)
		dos_puts(m);
	if (what == 1) {
		dos_puts("::");
		dos_puts(nm);
	}
	dos_putc(' ');
	put_num(id, what < 2 ? 16 : 10, what < 2 ? 8 : 1);
	if (what > 2) {
		dos_putc(' ');
		dos_puts(nm);
	}
	dos_putc('\n');
}

uint32_t CTIL_N(host_tty_write)(uint32_t ch, uint32_t ea, uint32_t len)
{
	(void)ch;
	CTIL_N(host_write_bytes)(ea, len);
	return len;
}

void CTIL_N(host_process_exit)(int32_t status)
{
	dos_puts("process exit ");
	CTIL_N(host_write_dec)(status);
	dos_putc('\n');
	dos_flush();
}

/* ---- the abstract HID state and its back end (tools/ctil/resolute/hid; XSPE_INPUT_HOST): no pad script on
   this host (no files read for it), so neither the hand nor the route ---- */

/* the platform's monotonic clock for the abstract HID state (hid.h) */
uint64_t CTIL_N(hid_clock_ns)(void)
{
	return clock_hz ? usec_now() * 1000u : 0;
}

/* the dos back end (hiddos.c) unless the build names none (XSPE_INPUT_HOST, cmake/kit.cmake) */
#ifndef CTIL_INPUT_NONE
#ifndef CTIL_INPUT_EXTERN
#define CTIL_INPUT_EXTERN
#endif
#include "hiddos.c"
#endif
#include "../hid/hid.c"

/* ---- the control mode: none ---- */
#ifndef CTIL_HOST_BODY_HOST_CONTROL_READ
uint32_t CTIL_N(host_control_read)(uint64_t frame)
{
	(void)frame;
	return 0;
}
#endif
#ifndef CTIL_HOST_BODY_HOST_CONTROL_ARG
uint64_t CTIL_N(host_control_arg)(void) { return 0; }
#endif
/* no control mode: its read is ready at once, and says quit */
#ifndef CTIL_HOST_BODY_HOST_CONTROL_WAIT
uint32_t CTIL_N(host_control_wait)(uint64_t frame, uint32_t usec)
{
	(void)frame;
	(void)usec;
	return 1;
}
#endif
#ifndef CTIL_HOST_BODY_HOST_HAND_CLOSE
uint8_t CTIL_N(host_hand_close)(void) { return 0; }
#endif

/* ---- save states: none ---- */

#ifndef CTIL_HOST_BODY_HOST_STATE_GIVEN
uint8_t CTIL_N(host_state_given)(void) { return 0; }
#endif
int32_t CTIL_N(host_state_save)(void)
{
	REFUSE("save states");
	return -1;
}
/* 1: no state was given (none can be: host_state_given is 0), as unix.c answers then */
#ifndef CTIL_HOST_BODY_HOST_STATE_LOAD
int32_t CTIL_N(host_state_load)(void) { return 1; }
#endif

/* ---- audio and the media layer: none ---- */

#ifndef CTIL_HOST_BODY_HOST_AUDIO_BLOCK
void CTIL_N(host_audio_block)(uint32_t port, uint32_t ea, uint32_t channels, uint32_t level)
{
	(void)port, (void)ea, (void)channels, (void)level;
}
#endif
#ifndef CTIL_HOST_BODY_HOST_AUDIO_PERIOD
void CTIL_N(host_audio_period)(uint64_t counter) { (void)counter; }
#endif
/* the audio state's output (src/lib/audout.lisp): sbhost.c, on a Sound Blaster */

int32_t CTIL_N(host_media_open)(uint32_t codec)
{
	(void)codec;
	REFUSE("the media layer (no FFmpeg)");
	return -1;
}
int32_t CTIL_N(host_media_open_config)(uint32_t codec, uint32_t ea, uint32_t n, uint32_t align,
				       uint32_t channels, uint32_t rate)
{
	(void)ea, (void)n, (void)align, (void)channels, (void)rate;
	return CTIL_N(host_media_open)(codec);
}
void CTIL_N(host_media_close)(uint32_t h) { (void)h; }
void CTIL_N(host_media_put)(uint32_t h, uint32_t i, uint32_t b) { (void)h, (void)i, (void)b; }
int32_t CTIL_N(host_media_decode)(uint32_t h, uint32_t n)
{
	(void)h, (void)n;
	return -1;
}
/* no decoder to drain: refused as unbuilt (HOST-MEDIA-UNBUILT), never "nothing left" */
int32_t CTIL_N(host_media_flush)(uint32_t h)
{
	(void)h;
	REFUSE("the media layer's drain (no FFmpeg)");
	return -1;
}
uint32_t CTIL_N(host_media_channels)(uint32_t h)
{
	(void)h;
	return 0;
}
int32_t CTIL_N(host_media_sample)(uint32_t h, uint32_t ch, uint32_t i)
{
	(void)h, (void)ch, (void)i;
	return 0;
}
int32_t CTIL_N(host_media_input)(uint32_t h, uint32_t ea, uint32_t n)
{
	(void)h, (void)ea, (void)n;
	return -1;
}
uint32_t CTIL_N(host_media_width)(uint32_t h)
{
	(void)h;
	return 0;
}
uint32_t CTIL_N(host_media_height)(uint32_t h)
{
	(void)h;
	return 0;
}
uint32_t CTIL_N(host_media_components)(uint32_t h)
{
	(void)h;
	return 0;
}
uint32_t CTIL_N(host_media_color)(uint32_t h)
{
	(void)h;
	return 0;
}
int32_t CTIL_N(host_media_image)(uint32_t h, uint32_t ea, uint32_t pitch, uint32_t format)
{
	(void)h, (void)ea, (void)pitch, (void)format;
	return -1;
}

/* ---- the recompiler's code cache (src/rec/hosts.lisp): a region of the loader, at
 * DOS_CODE_BASE; an i486 has no execute protection and snoops its own stores (a jump after the
 * copy is enough: Intel486 Programmer's Reference Manual, self-modifying code) ---- */

#define CODE_FULL 0xFFFFFFFFu
#ifdef CTIL_HAVE_HOST_VAR_CODE_USED
#define code_used CTIL_N(code_used)
#else
static uint32_t code_used;
#endif
#ifdef CTIL_HAVE_HOST_VAR_CODE_RESETS
#define code_resets CTIL_N(code_resets)
#else
static uint32_t code_resets;
#endif
static uint8_t code_ready;

void CTIL_N(host_code_reset)(void)
{
	code_used = 0;
	code_resets++;
}

#ifndef CTIL_HOST_BODY_HOST_CODE_RESETS
uint32_t CTIL_N(host_code_resets)(void) { return code_resets; }
#endif

uint32_t CTIL_N(host_code_commit)(const uint8_t *buf, uint32_t len)
{
	uint32_t at = code_used;
	if (!code_ready) {
		dos_sys(DOS_X_REGION, DOS_CODE_BASE, DOS_CODE_SIZE, 0, 0);
		code_ready = 1;
	}
	if ((uint64_t)at + len > DOS_CODE_SIZE)
		return CODE_FULL;
	memcpy((uint8_t *)(uintptr_t)(DOS_CODE_BASE + at), buf, len);
	code_used = (at + len + 15) & ~15u;
	return at;
}

/* the host address of guest memory's offset 0, for an IA-32 host's blocks
 * (src/rec/hosts.lisp); a 64-bit host's is not 32 bits and is not used */
uint32_t CTIL_N(host_mem_base)(void) { return (uint32_t)(uintptr_t)CTIL_N(mem); }

uint32_t CTIL_N(host_code_run)(uint32_t entry, void *cpu)
{
	uint32_t (*fn)(void *, uint8_t *);
	void *p = (void *)(uintptr_t)(DOS_CODE_BASE + entry);
	memcpy(&fn, &p, sizeof fn);
	return fn(cpu, CTIL_N(mem));
}

/* the SPU's blocks (src/rec/spui386.lisp): a block as host_code_run's */
uint32_t CTIL_N(host_code_run_spu)(uint32_t entry, void *cpu) { return CTIL_N(host_code_run)(entry, cpu); }
/* the N64 RSP's blocks (src/rec/n64x86.lisp; no IA-32 map of it yet): a block as host_code_run's */
uint32_t CTIL_N(host_code_run_rsp)(uint32_t entry, void *cpu) { return CTIL_N(host_code_run)(entry, cpu); }
/* the PS2 VU1's blocks (src/rec/ps2x86.lisp; no IA-32 map of it): a block as host_code_run's */
uint32_t CTIL_N(host_code_run_vu)(uint32_t entry, void *cpu) { return CTIL_N(host_code_run)(entry, cpu); }

/* 64-bit native memory kernels are not used on IA-32 DOS (caller falls back to software) */
uint32_t CTIL_N(host_code_commit_kern)(const uint8_t *buf, uint32_t len) { (void)buf; (void)len; return CODE_FULL; }
uint32_t CTIL_N(host_code_epoch_kern)(void) { return 0; }
uint32_t CTIL_N(host_code_run_mem)(uint32_t entry, uint32_t ea, uint32_t blocks, const uint8_t *rk, uint8_t *iv)
{
	(void)entry; (void)ea; (void)blocks; (void)rk; (void)iv;
	return 0;
}
uint32_t CTIL_N(host_code_run_spans)(uint32_t entry, uint32_t src_ea, uint32_t src_len,
                                     uint32_t dst_ea, uint32_t dst_len,
                                     uint32_t aux_ea, uint32_t aux_len,
                                     const uint8_t *tbl, uint64_t *state)
{
	(void)entry; (void)src_ea; (void)src_len; (void)dst_ea; (void)dst_len;
	(void)aux_ea; (void)aux_len; (void)tbl; (void)state;
	return 0;
}

/* ---- links between blocks (src/rec/hosts.lisp, emit.lisp's rec-emit-link): a block's normal
 * exit jumps through its cell straight to the next block's entry when the cell names it, the
 * guest's pc is the cell's and what is left of the budget covers the block. The layout is the
 * 64-bit host's (unix.c), an address in the low word of a 64-bit field: the exits' offsets are
 * the same. One host thread runs blocks here, so a cell is filled again whenever its exit's next
 * pc changes ---- */

#define CODE_LINKS (1u << 20) /* hosts.lisp's +code-links+ */

struct code_link {
	uint64_t entry; /* the next block's entry (an address in the code cache), 0 for none */
	uint64_t pc;    /* its guest address */
	uint32_t len;   /* its guest instructions */
	uint32_t taken;
	uint64_t epoch;
};
typedef char code_link_is_32_bytes[sizeof(struct code_link) == 32 ? 1 : -1];
static struct code_link code_links[CODE_LINKS];
/* the chain record, the blocks' third argument: total at 0, left at 4, the cell the run
 * returned from at 8 (0 for an early exit), the native ones at 16 */
#ifdef CTIL_HAVE_HOST_VAR_CODE_CHAIN
#define code_chain CTIL_N(code_chain)
CTIL_CHAIN_LAYOUT(struct CTIL_N(code_chain_s));
#else
static struct {
	uint32_t total, left;
	uint64_t last;
	uint32_t native;
	uint32_t pending_cell; /* the exit to fill at the next lookup, CODE_FULL: none */
	uint64_t pending_pc;
	uint32_t pending_gen;
} code_chain = {0, 0, 0, 0, CODE_FULL, 0, 0};
#endif

uint64_t CTIL_N(host_code_link_at)(uint32_t cell)
{
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link_at)");
	return (uint64_t)(uintptr_t)&code_links[cell];
}

/* cell CELL names the block at ENTRY (CODE_FULL: none) for guest address PC, LEN instructions */
void CTIL_N(host_code_link)(uint32_t cell, uint32_t entry, uint64_t pc, uint32_t len)
{
	struct code_link *l;
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link)");
	l = &code_links[cell];
	l->entry = 0;
	l->pc = pc;
	l->len = len;
	if (entry != CODE_FULL)
		l->entry = (uint64_t)(uintptr_t)(DOS_CODE_BASE + entry);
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

/* the block at ENTRY and the blocks its exits link to, within LEFT instructions -> those run */
uint32_t CTIL_N(host_code_run_chain)(uint32_t entry, void *cpu, uint32_t left)
{
	uint32_t (*fn)(void *, uint8_t *, void *);
	void *p = (void *)(uintptr_t)(DOS_CODE_BASE + entry);
	code_chain.total = 0;
	code_chain.left = left;
	code_chain.last = 0;
	code_chain.native = 0;
	memcpy(&fn, &p, sizeof fn);
	return fn(cpu, CTIL_N(mem), &code_chain);
}

/* of the instructions the last run ran, those its blocks ran natively */
#ifndef CTIL_HOST_BODY_HOST_CODE_CHAIN_NATIVE
uint32_t CTIL_N(host_code_chain_native)(void) { return code_chain.native; }
#endif
/* the table probe (src/rec/hosts.lisp) is x86-64's: an IA-32 exit never takes it */
#ifndef CTIL_HOST_BODY_HOST_CODE_CHAIN_PROBED
uint32_t CTIL_N(host_code_chain_probed)(void) { return 0; }
#endif
#ifndef CTIL_HOST_BODY_HOST_CODE_LINK_PROBE_SET
void CTIL_N(host_code_link_probe_set)(uint32_t cell, uint8_t v)
{
	(void)cell;
	(void)v;
}
#endif

/* the cell of the exit the last run returned from, or CODE_FULL when it left early */
uint32_t CTIL_N(host_code_last_cell)(void)
{
	return code_chain.last ? (uint32_t)((struct code_link *)(uintptr_t)code_chain.last - code_links) : CODE_FULL;
}

#ifndef CTIL_HOST_BODY_HOST_CODE_USED
uint32_t CTIL_N(host_code_used)(void) { return code_used; }
#endif

/* ---- the recompiler's lock and counters (src/rec/hosts.lisp, lcode.lisp): one thread, so the lock
 * is never held by another and the counters are the thread's own ---- */

uint8_t CTIL_N(host_rec_lock)(void) { return 0; }
#ifndef CTIL_HOST_BODY_HOST_REC_UNLOCK
void CTIL_N(host_rec_unlock)(void) {}
#endif

struct CTIL_N(rec_counts) CTIL_N(rec_counts_mine);
struct CTIL_N(lcode_thread) CTIL_N(lcode_mine);

void CTIL_N(rec_counts_join)(void) { CTIL_N(rec_counts_mine).joined = 1; }

uint64_t CTIL_N(host_rec_count)(uint32_t k)
{
	CTIL_CHECK(k < REC_COUNTS, "rec counter out of range", "CTIL_N(host_rec_count)");
	return CTIL_N(rec_counts_mine).n[k];
}

/* ---- dumps and records: none ---- */

int32_t CTIL_N(host_rsx_dump_open)(uint32_t kind, uint64_t id)
{
	(void)kind, (void)id;
	return -1;
}
void CTIL_N(host_rsx_dump_word)(uint32_t w) { (void)w; }
void CTIL_N(host_rsx_dump_close)(void) {}
void CTIL_N(host_ps1_gpu_record)(uint32_t port, uint32_t w) { (void)port, (void)w; }
void CTIL_N(host_gb_serial_out)(uint32_t b) { (void)b; }
uint32_t CTIL_N(host_n64_rdp_recorded)(uint32_t frame) { (void)frame; return 0; }
void CTIL_N(host_n64_rdp_record)(uint32_t kind, uint32_t a, uint32_t b) { (void)kind, (void)a, (void)b; }

/* ---- guest memory, the wide space, compare-and-swap (one thread: no locks) ---- */

/* a range that runs past the window's top (unix.h): a byte at a time, as unix.c's; the first byte
 * past the top stops the program (host_mem_outside) */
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
	   the description's reference */
	uint64_t h = 0xCBF29CE484222325ull, w;
	uint32_t i = 0, k;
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
	/* the whole pages go back to the loader (X_DISCARD): they come again as zero pages when
	 * touched, so memory that is not used takes no frames; the parts of pages at the ends get
	 * zeros written */
	uint32_t head, tail;
	if (bytes == 0)
		return;
	if (bytes - 1u > CTIL_MEM_TOP || !CTIL_MEM_FITS(ea, bytes)) {
		while (bytes-- > 0)
			*CTIL_N(mem_at)(ea++) = 0;
		return;
	}
	head = (uint32_t)(-ea & 0xFFFu);
	if (head >= bytes) {
		memset(CTIL_MEM_PTR(ea), 0, bytes);
		return;
	}
	memset(CTIL_MEM_PTR(ea), 0, head);
	ea += head, bytes -= head;
	tail = bytes & 0xFFFu;
	if (bytes > tail)
		dos_sys(DOS_X_DISCARD, (uint32_t)(uintptr_t)CTIL_MEM_PTR(ea), bytes - tail, 0, 0);
	memset(CTIL_MEM_PTR(ea + (bytes - tail)), 0, tail);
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

void CTIL_N(host_wmem_reserve)(uint8_t bits)
{
	if (CTIL_N(wmem))
		return;
	if (bits > 29 || (1u << bits) + 4096u > DOS_WMEM_MAX)
		dos_fatal("a wide guest space past 768 MiB (0xC0000000 to 0xEFFFFFFF, dos.h)", "CTIL_N(host_wmem_reserve)");
#ifdef CTIL_MEM_REGIONS
	dos_fatal("a wide guest space beside guest memory's regions (dos.h)", "CTIL_N(host_wmem_reserve)");
#endif
	dos_sys(DOS_X_REGION, DOS_WMEM_BASE, (1u << bits) + 4096u, 0, 0);
	CTIL_N(wmem) = (uint8_t *)(uintptr_t)DOS_WMEM_BASE;
}

/* the wide space's second views: refused (no machine of a dos build has a wide space; X_ALIAS could show them, as
 * host_fmem_alias does below) */
void CTIL_N(host_wmem_alias)(uint64_t to, uint64_t from, uint64_t size)
{
	(void)to;
	(void)from;
	(void)size;
	dos_fatal("a second view of the wide space's pages", "CTIL_N(host_wmem_alias)");
}

void CTIL_N(host_wmem_unalias)(uint64_t to, uint64_t size)
{
	(void)to;
	(void)size;
	dos_fatal("a second view of the wide space's pages", "CTIL_N(host_wmem_unalias)");
}

/* as host_mem_zero: the whole pages go back to the loader (X_DISCARD) and come again as zero pages when touched;
 * the parts of pages at the ends get zeros written. The wide space is at most 768 MiB, so each offset fits 32 bits */
void CTIL_N(host_wmem_zero)(uint64_t to, uint64_t size)
{
	uint32_t at = (uint32_t)to, bytes = (uint32_t)size, head, tail;
	if (bytes == 0)
		return;
	head = (uint32_t)(-at & 0xFFFu);
	if (head >= bytes) {
		memset(CTIL_N(wmem) + at, 0, bytes);
		return;
	}
	memset(CTIL_N(wmem) + at, 0, head);
	at += head, bytes -= head;
	tail = bytes & 0xFFFu;
	if (bytes > tail)
		dos_sys(DOS_X_DISCARD, DOS_WMEM_BASE + at, bytes - tail, 0, 0);
	memset(CTIL_N(wmem) + at + (bytes - tail), 0, tail);
}

uint32_t CTIL_N(host_wmem_copy_from_flat)(uint64_t dst, uint32_t src, uint32_t n)
{
	uint32_t i;
	if (n == 0)
		return 0;
	if (!CTIL_N(wmem))
		dos_fatal("a copy of the wide space before host_wmem_reserve", "CTIL_N(host_wmem_copy_from_flat)");
	if (dst >= DOS_WMEM_MAX || (uint64_t)n > (uint64_t)DOS_WMEM_MAX - dst)
		dos_fatal("a copy is outside the wide space", "CTIL_N(host_wmem_copy_from_flat)");
	if (n - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(src, n)) {
		memcpy(CTIL_N(wmem) + (uint32_t)dst, CTIL_MEM_PTR(src), n);
		return n;
	}
	for (i = 0; i < n; i++)
		CTIL_N(wmem)[(uint32_t)dst + i] = *CTIL_N(mem_at)((uint32_t)(src + i));
	return n;
}

uint32_t CTIL_N(host_wmem_copy_to_flat)(uint32_t dst, uint64_t src, uint32_t n)
{
	uint32_t i;
	if (n == 0)
		return 0;
	if (!CTIL_N(wmem))
		dos_fatal("a copy of the wide space before host_wmem_reserve", "CTIL_N(host_wmem_copy_to_flat)");
	if (src >= DOS_WMEM_MAX || (uint64_t)n > (uint64_t)DOS_WMEM_MAX - src)
		dos_fatal("a copy is outside the wide space", "CTIL_N(host_wmem_copy_to_flat)");
	if (n - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(dst, n)) {
		memcpy(CTIL_MEM_PTR(dst), CTIL_N(wmem) + (uint32_t)src, n);
		return n;
	}
	for (i = 0; i < n; i++)
		*CTIL_N(mem_at)((uint32_t)(dst + i)) = CTIL_N(wmem)[(uint32_t)src + i];
	return n;
}

/* two views of guest memory's pages (unix.h, src/core/mem.lisp HOST-FMEM-ALIAS): the loader's page tables show
 * the frames of the pages at FROM at TO as well (X_ALIAS), and give TO pages of its own again (X_UNALIAS). A frame
 * is one memory already, so a share needs nothing more than the checks, and there is no table of shared ranges
 * (CTIL_FMEM_ALIASES is no limit here). A zeroed range (host_mem_zero, X_DISCARD) reads zeros at both views */
static void fmem_check(uint32_t ea, uint32_t size, const char *who)
{
	if ((ea | size) & 4095u || (uint64_t)ea + size - 1 > CTIL_MEM_TOP)
		CTIL_TRAP_HOST("an alias of guest memory is not whole pages of it", who);
#ifdef CTIL_MEM_REGIONS
	{
		uint32_t r;
		for (r = ea >> 28; r <= (uint32_t)(((uint64_t)ea + size - 1) >> 28); r++)
			if (!(CTIL_MEM_REGIONS & (1u << r)))
				CTIL_TRAP_HOST("an alias of guest memory is in a region that is not mapped (XSPE_HOST_MEM)", who);
	}
#endif
}

void CTIL_N(host_fmem_share)(uint32_t from, uint32_t size)
{
	if (size == 0)
		return;
	fmem_check(from, size, "CTIL_N(host_fmem_share)");
}

/* display memory (src/core/mem.lisp, HOST-FMEM-DISPLAY): no window here shows a display buffer in place */
#ifndef CTIL_HOST_BODY_HOST_FMEM_DISPLAY
void CTIL_N(host_fmem_display)(uint32_t from, uint32_t size)
{
	(void)from;
	(void)size;
}
#endif

void CTIL_N(host_fmem_alias)(uint32_t to, uint32_t from, uint32_t size)
{
	if (size == 0)
		return;
	fmem_check(to, size, "CTIL_N(host_fmem_alias)");
	fmem_check(from, size, "CTIL_N(host_fmem_alias)");
	if (dos_sys(DOS_X_ALIAS, (uint32_t)(uintptr_t)CTIL_MEM_PTR(to), (uint32_t)(uintptr_t)CTIL_MEM_PTR(from), size, 0))
		dos_fatal("an alias the loader refused (X_ALIAS: the ranges meet, a page of FROM has no region, or no "
			  "frame for a page table)",
			  "CTIL_N(host_fmem_alias)");
}

void CTIL_N(host_fmem_unalias)(uint32_t to, uint32_t size)
{
	if (size == 0)
		return;
	fmem_check(to, size, "CTIL_N(host_fmem_unalias)");
	if (dos_sys(DOS_X_UNALIAS, (uint32_t)(uintptr_t)CTIL_MEM_PTR(to), size, 0, 0))
		dos_fatal("an unalias the loader refused (X_UNALIAS)", "CTIL_N(host_fmem_unalias)");
}

/* guest memory with nothing behind it (src/core/mem.lisp, HOST-MEM-GUARD): one host thread: nobody could give the page back */
int32_t CTIL_N(host_mem_guard)(uint32_t ea, uint32_t size, uint8_t on)
{
	(void)ea, (void)size, (void)on;
	return -1;
}

int32_t CTIL_N(host_wmem_guard)(uint64_t ea, uint64_t size, uint8_t on)
{
	(void)ea, (void)size, (void)on;
	return -1;
}

#ifndef CTIL_HOST_BODY_HOST_CAS_LOCK
void CTIL_N(host_cas_lock)(void) {}
#endif
#ifndef CTIL_HOST_BODY_HOST_CAS_UNLOCK
void CTIL_N(host_cas_unlock)(void) {}
#endif
void CTIL_N(host_line_lock)(uint64_t ea) { (void)ea; }
void CTIL_N(host_line_unlock)(uint64_t ea) { (void)ea; }

uint8_t CTIL_N(host_wmem_cas128)(uint64_t ea, uint64_t oldlo, uint64_t oldhi, uint64_t newlo, uint64_t newhi)
{
	uint8_t r = CTIL_N(host_wmem_read64)(ea) == oldlo && CTIL_N(host_wmem_read64)(ea + 8) == oldhi;
	if (r) {
		CTIL_N(host_wmem_write64)(ea, newlo);
		CTIL_N(host_wmem_write64)(ea + 8, newhi);
	}
	return r;
}

CTIL_N(u128) CTIL_N(host_wmem_cmpxchg128)(uint64_t ea, CTIL_N(u128) v, CTIL_N(u128) c)
{
	CTIL_N(u128) old = CTIL_N(host_wmem_read128)(ea);
	if (old.lo == c.lo && old.hi == c.hi)
		CTIL_N(host_wmem_write128)(ea, v);
	return old;
}

/* ---- the thread machinery's host mode: none (a DOS build runs its guests' threads in turn,
 * XSPE_THREADS_HOST off) ---- */

int32_t CTIL_N(host_sched_start)(uint32_t slot)
{
	(void)slot;
	REFUSE("host threads");
	return -1;
}
#ifndef CTIL_HOST_BODY_HOST_SCHED_LOCK
void CTIL_N(host_sched_lock)(void) {}
#endif
#ifndef CTIL_HOST_BODY_HOST_SCHED_UNLOCK
void CTIL_N(host_sched_unlock)(void) {}
#endif
void CTIL_N(host_sched_wait)(uint32_t who, uint64_t usec)
{
	(void)who;
	CTIL_N(host_sleep_usec)(usec);
}
#ifndef CTIL_HOST_BODY_HOST_SCHED_SIGNAL
void CTIL_N(host_sched_signal)(uint32_t who) { (void)who; }
#endif
#ifndef CTIL_HOST_BODY_HOST_SCHED_BROADCAST
void CTIL_N(host_sched_broadcast)(void) {}
#endif
uint32_t CTIL_N(host_sched_self)(void) { return 256; }

/* one CPU (an i486's): no affinity, -1; the placement makes the threads fibers (src/core/cputopo.lisp) */
int32_t CTIL_N(host_sched_affinity)(uint64_t lo, uint64_t hi) { (void)lo, (void)hi; return -1; }
#ifndef CTIL_HOST_BODY_HOST_SCHED_HELD
uint8_t CTIL_N(host_sched_held)(void) { return 1; }
#endif

/* no /dev/ntsync on DOS */
uint8_t CTIL_N(host_ntsync_avail)(void) { return 0; }
int32_t CTIL_N(host_ntsync_event_create)(uint8_t manual, uint8_t signaled)
{
	(void)manual; (void)signaled;
	return -1;
}
int32_t CTIL_N(host_ntsync_sem_create)(uint32_t count, uint32_t max_count)
{
	(void)count; (void)max_count;
	return -1;
}
int32_t CTIL_N(host_ntsync_close)(int32_t handle) { (void)handle; return -1; }
int32_t CTIL_N(host_ntsync_event_set)(int32_t handle) { (void)handle; return -1; }
int32_t CTIL_N(host_ntsync_event_reset)(int32_t handle) { (void)handle; return -1; }
int32_t CTIL_N(host_ntsync_sem_release)(int32_t handle, uint32_t count)
{
	(void)handle; (void)count;
	return -1;
}
int32_t CTIL_N(host_ntsync_wait)(uint8_t wait_all, int32_t h0, int32_t h1,
				 int32_t h2, int32_t h3, uint32_t count,
				 uint64_t timeout_us)
{
	(void)wait_all; (void)h0; (void)h1; (void)h2; (void)h3;
	(void)count; (void)timeout_us;
	return -2;
}

/* ---- start-up ---- */

/* the entry the description defines with (define-entry ... "main" ...) */
void CTIL_N(main)(void);

/* the ELF's constructors (ctilrt.h's x87 set-up is one), in their order */
extern void (*__init_array_start[])(void);
extern void (*__init_array_end[])(void);

/* guest memory (dos.h): the window, or the mask's regions, zero pages when first touched */
static void mem_reserve(void)
{
#ifdef CTIL_MEM_REGIONS
	uint32_t r;
	if ((CTIL_MEM_REGIONS) & ~DOS_REGIONS_ALLOWED)
		dos_fatal("a region of guest memory where the loader or the resolute is (8 to 11, 15)", "mem_reserve");
	for (r = 0; r < 16; r++)
		if ((CTIL_MEM_REGIONS) >> r & 1)
			dos_sys(DOS_X_REGION, r << 28, 0x10000000u, 0, 0);
	CTIL_N(mem) = NULL; /* guest address = host address */
#else
	dos_sys(DOS_X_REGION, DOS_MEM_BASE, (uint32_t)CTIL_MEM_SIZE, 0, 0);
	CTIL_N(mem) = (uint8_t *)(uintptr_t)DOS_MEM_BASE;
#endif
}

void dos_start(void);
void dos_start(void)
{
	void (**f)(void);
	/* the x87 at 53 bits of precision (the loader's FNINIT leaves 64): ctilrt.h's rounding
	 * needs it before any double operation */
	CTIL_N(fpu_init)();
	for (f = __init_array_start; f < __init_array_end; f++)
		(*f)();
	clock_hz = (uint32_t)dos_sys(DOS_X_CLOCKHZ, 0, 0, 0, 0);
	if (!clock_hz)
		clock_hz = 1193182;
	usec_start = usec_now();
	args_split();
	mem_reserve();
	CTIL_N(main)();
	dos_exit(exit_status);
}

/* the ELF's entry: the loader leaves the stack 16 bytes below its top */
__asm__(".text\n"
	".globl _start\n"
	"_start:\n"
	"\tandl $-16, %esp\n"
	"\tcall dos_start\n"
	"\thlt\n");

/* the abstract window state: its transitions and the none back end (the others in their own file) */
#include "../window/window.c"

#if defined(CTIL_DOS_VBE)
/* the screen: the VBE linear framebuffer, the presenter's stores in place */
#include "dosscr.c"
#endif

/* the frame's deadline wait: not yet on this platform (the table off) */
#include "../common/framenone.h"
