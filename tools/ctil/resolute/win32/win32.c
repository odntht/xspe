/* win32.c - the win32 resolute's out-of-line host functions and start-up.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Implements the Win32 host surface required by full emulator builds and
 * hardware tests: demand-committed VirtualAlloc + VEH guest memory, SRWLOCK
 * and stripe atomics, Win32 CRITICAL_SECTION / CONDITION_VARIABLE host thread
 * scheduling, RWX VirtualAlloc code cache, QPC/epoch clocks, host/guest file
 * systems, console/TTY/CLI settings, and RSX program/audio dumps.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <direct.h>
#include <errno.h>
#include <fcntl.h>
#include <io.h>
#include <inttypes.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <wchar.h>

#if defined(__x86_64__) || defined(__i386__)
#include <cpuid.h>
#include <x86intrin.h>
#endif
#ifdef CTIL_WIN32_9X
#include <mmsystem.h>
#endif
#include "win9x.h" /* Windows 98's forms of the NT 6 calls (a build for Windows 9x alone) */

#include "ctilrt.h"
#include "cpuidrt.h"   /* host_cpuid, host_auxv/a64 features (src/lib/hosts.lisp) */
#include "cputoport.h" /* host_cputopo_* runtime cluster probe */
#include "win32.h"
#include "nt_raw.h"    /* raw ntdll.dll sync/wait (XSPE_SYNC_HOST=nt_raw, #3645) */
#include "setting.h"   /* the settings the run was given: CTIL_N(setting)("FS_ROOT") */
#include "blobcache.h" /* host_blobcache_* shared persistent blob cache */
#include "utf8argv.h"
#include "../dirent_cache.h"
#if !defined(CTIL_AUDIO_HOST) && defined(CTIL_HAVE_SDL3)
#define CTIL_AUDIO_SDL3 1 /* a build that names no audio host (a test's): SDL 3's, as before the option */
#endif
#ifdef CTIL_HAVE_SDL3
#include "sdl3.h"
#endif
#ifdef CTIL_AUDIO_ASIO
#include "asio.h"
#endif

uint8_t *CTIL_N(mem);
uint8_t *CTIL_N(wmem);
#if CTIL_SOFT_ALIAS
uint8_t **CTIL_N(fmem_soft);
uint8_t ***CTIL_N(wmem_soft);
size_t CTIL_N(wmem_soft_n);
#endif

#ifndef MEM_RESERVE_PLACEHOLDER
#define MEM_RESERVE_PLACEHOLDER 0x00040000u
#endif
#ifndef MEM_REPLACE_PLACEHOLDER
#define MEM_REPLACE_PLACEHOLDER 0x00004000u
#endif
#ifndef MEM_PRESERVE_PLACEHOLDER
#define MEM_PRESERVE_PLACEHOLDER 0x00000002u
#endif
#ifndef SEC_RESERVE
#define SEC_RESERVE 0x04000000u
#endif

typedef PVOID (WINAPI *win32_va2_fn)(HANDLE, PVOID, SIZE_T, ULONG, ULONG, void *, ULONG);
typedef PVOID (WINAPI *win32_mv3_fn)(HANDLE, HANDLE, PVOID, ULONG64, SIZE_T, ULONG, ULONG, void *, ULONG);
typedef BOOL (WINAPI *win32_uvex_fn)(PVOID, ULONG);

static uint64_t wmem_size;
static uint64_t mem_alloc_bytes;
static uint64_t wmem_alloc_bytes;
static int mem_has_ph;
static int wmem_has_ph;
static win32_va2_fn p_va2;
static win32_mv3_fn p_mv3;
static win32_uvex_fn p_uvex;
static int ph_init_done;
static SRWLOCK mem_commit_lock = SRWLOCK_INIT;
static int CTIL_N(argc);
static char **CTIL_N(argv);
static int exit_status;

#if CTIL_KIT_EBCDIC != CTIL_EXEC_EBCDIC
void CTIL_N(trap_host)(const char *what, const char *where)
{
	fflush(stdout);
	fprintf(stderr, CTIL_NAME ": trap: %s at %s\n", what, where);
	abort();
}
#endif

void CTIL_N(trap)(const char *what, const char *where)
{
	char wbuf[256], lbuf[256];
	fflush(stdout);
	fprintf(stderr, CTIL_NAME ": trap: %s at %s\n", ctil_kit_str(what, wbuf, sizeof wbuf),
		ctil_kit_str(where, lbuf, sizeof lbuf));
	abort();
}

static char *win32_strdup(const char *s)
{
	size_t n = strlen(s) + 1;
	char *p = (char *)malloc(n);
	if (p)
		memcpy(p, s, n);
	return p;
}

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

static void guest_put_host_bytes(uint32_t ea, const char *s, uint32_t n)
{
#if !CTIL_EXEC_EBCDIC
	CTIL_N(mem_copy_to)(ea, (const uint8_t *)s, n);
#else
	for (uint32_t i = 0; i < n; i++)
		*CTIL_N(mem_at)((uint32_t)(ea + i)) = ctil_host_to_guest_byte((uint8_t)s[i]);
#endif
}

/* ---- console (src/core/console.lisp) ---- */

static int console_error;
#define CONSOLE (console_error ? stderr : stdout)
static int console_mid;

static void console_ends(int c)
{
	if (!console_error)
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

void CTIL_N(host_write_dec)(int64_t x)
{
	fprintf(CONSOLE, "%" PRId64, x);
	console_ends(0);
}

void CTIL_N(host_write_udec)(uint64_t x)
{
	fprintf(CONSOLE, "%" PRIu64, x);
	console_ends(0);
}

void CTIL_N(host_write_hex)(uint64_t x, uint8_t digits)
{
	fprintf(CONSOLE, "%0*" PRIX64, (int)digits, x);
	console_ends(0);
}

void CTIL_N(host_newline)(void)
{
	putc('\n', CONSOLE);
	console_ends('\n');
}

void CTIL_N(host_fresh_line)(void)
{
	if (console_mid) {
		putc('\n', stdout);
		console_mid = 0;
	}
}

void CTIL_N(host_write_char)(uint32_t c)
{
	int hc = (int)ctil_guest_to_host_byte((uint8_t)c);
	putc(hc, CONSOLE);
	console_ends(hc);
}

void CTIL_N(host_console_error)(uint8_t on)
{
	fflush(CONSOLE);
	console_error = on != 0;
}

void CTIL_N(host_write_bytes)(uint32_t ea, uint32_t len)
{
	uint32_t i;
	static int stdout_binary = 0;
	if (!console_error && !stdout_binary) {
		fflush(stdout);
		_setmode(_fileno(stdout), _O_BINARY);
		stdout_binary = 1;
	}
	/* the console's stream, as host_write_string's: an error's text (host_console_error) goes to stderr */
	for (i = 0; i < len; i++)
		putc((int)ctil_guest_to_host_byte(*CTIL_N(mem_at)((uint32_t)(ea + i))), CONSOLE);
	if (len)
		console_ends((int)ctil_guest_to_host_byte(*CTIL_N(mem_at)((uint32_t)(ea + len - 1))));
}

#ifdef CTIL_WIN32_9X
/* Windows 98 takes no flag with CP_UTF8 (MB_ERR_INVALID_CHARS is ERROR_INVALID_FLAGS) and drops a byte that is not
   UTF-8 with no error: S is UTF-8 when the wide string gives S back; else it is the ANSI code page's, as below */
static int win32_utf8_valid(const char *s)
{
	int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0), m, ok = 0;
	wchar_t *w;
	char *back;
	if (n <= 0)
		return 0;
	w = (wchar_t *)malloc((size_t)n * sizeof *w);
	if (!w)
		return 0;
	MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n);
	m = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL);
	back = m > 0 ? (char *)malloc((size_t)m) : NULL;
	if (back) {
		WideCharToMultiByte(CP_UTF8, 0, w, -1, back, m, NULL, NULL);
		ok = strcmp(back, s) == 0;
		free(back);
	}
	free(w);
	return ok;
}

static int win32_utf8_to_wide(const char *s, wchar_t *buf, int cap)
{
	return MultiByteToWideChar(win32_utf8_valid(s) ? CP_UTF8 : CP_ACP, 0, s, -1, buf, cap);
}
#else
static int win32_utf8_to_wide(const char *s, wchar_t *buf, int cap)
{
	int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, -1, buf, cap);
	if (n == 0 && GetLastError() == ERROR_NO_UNICODE_TRANSLATION)
		n = MultiByteToWideChar(CP_ACP, 0, s, -1, buf, cap);
	return n;
}
#endif

/* Convert UTF-8 (fallback: ACP) host path P to UTF-16 for *W APIs, adding \\?\
 * (or \\?\UNC\) when the resolved path meets or exceeds 240 wchars so Win32
 * MAX_PATH (260) never truncates deep FS_ROOT / guest trees. */
static const wchar_t *win32_wide_path(const char *p, wchar_t *stack_buf, size_t stack_cap, wchar_t **heap_out)
{
	wchar_t raw_stack[512], full_stack[512];
	wchar_t *raw = raw_stack, *full = full_stack, *raw_heap = NULL, *full_heap = NULL;
	size_t raw_cap = sizeof raw_stack / sizeof raw_stack[0];
	size_t full_cap = sizeof full_stack / sizeof full_stack[0];
	int wn;
	DWORD fn;
	const wchar_t *res = NULL;

	*heap_out = NULL;
	if (!p || !*p)
		return NULL;
	wn = win32_utf8_to_wide(p, raw, (int)raw_cap);
	if (wn == 0 && GetLastError() == ERROR_INSUFFICIENT_BUFFER) {
		int need = win32_utf8_to_wide(p, NULL, 0);
		if (need <= 0)
			return NULL;
		raw_heap = (wchar_t *)malloc((size_t)need * sizeof(wchar_t));
		if (!raw_heap)
			return NULL;
		raw = raw_heap;
		raw_cap = (size_t)need;
		wn = win32_utf8_to_wide(p, raw, (int)raw_cap);
	}
	if (wn <= 0)
		goto out;
	if (raw[0] == L'\\' && raw[1] == L'\\' && (raw[2] == L'?' || raw[2] == L'.') && raw[3] == L'\\') {
		size_t rlen = (size_t)wn;
		if (rlen <= stack_cap) {
			memcpy(stack_buf, raw, rlen * sizeof(wchar_t));
			res = stack_buf;
		} else if (raw_heap) {
			*heap_out = raw_heap;
			raw_heap = NULL;
			res = *heap_out;
		} else {
			*heap_out = (wchar_t *)malloc(rlen * sizeof(wchar_t));
			if (*heap_out) {
				memcpy(*heap_out, raw, rlen * sizeof(wchar_t));
				res = *heap_out;
			}
		}
		goto out;
	}
	fn = GetFullPathNameW(raw, (DWORD)full_cap, full, NULL);
	if (fn == 0)
		goto out;
	if (fn >= full_cap) {
		full_heap = (wchar_t *)malloc((size_t)fn * sizeof(wchar_t));
		if (!full_heap)
			goto out;
		full = full_heap;
		full_cap = (size_t)fn;
		fn = GetFullPathNameW(raw, (DWORD)full_cap, full, NULL);
		if (fn == 0 || fn >= full_cap)
			goto out;
	}
	if (fn >= 240u) {
		size_t need = (size_t)fn + 9u;
		wchar_t *dst;
		if (need <= stack_cap) {
			dst = stack_buf;
		} else {
			*heap_out = (wchar_t *)malloc(need * sizeof(wchar_t));
			if (!*heap_out)
				goto out;
			dst = *heap_out;
		}
		if (full[0] == L'\\' && full[1] == L'\\') {
			memcpy(dst, L"\\\\?\\UNC\\", 8 * sizeof(wchar_t));
			memcpy(dst + 8, full + 2, ((size_t)fn - 1u) * sizeof(wchar_t));
		} else if (((full[0] >= L'A' && full[0] <= L'Z') || (full[0] >= L'a' && full[0] <= L'z')) &&
			   full[1] == L':' && full[2] == L'\\') {
			memcpy(dst, L"\\\\?\\", 4 * sizeof(wchar_t));
			memcpy(dst + 4, full, ((size_t)fn + 1u) * sizeof(wchar_t));
		} else {
			memcpy(dst, full, ((size_t)fn + 1u) * sizeof(wchar_t));
		}
		res = dst;
	} else {
		size_t need = (size_t)fn + 1u;
		if (need <= stack_cap) {
			memcpy(stack_buf, full, need * sizeof(wchar_t));
			res = stack_buf;
		} else if (full_heap) {
			*heap_out = full_heap;
			full_heap = NULL;
			res = *heap_out;
		} else {
			*heap_out = (wchar_t *)malloc(need * sizeof(wchar_t));
			if (*heap_out) {
				memcpy(*heap_out, full, need * sizeof(wchar_t));
				res = *heap_out;
			}
		}
	}
out:
	free(raw_heap);
	free(full_heap);
	return res;
}

static int win32_stat(const char *p, struct _stat64 *st)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	int r;
	if (!wp) {
		errno = ENOENT;
		return -1;
	}
	r = _wstat64(wp, st);
	free(hb);
	return r;
}

static int win32_mkdir(const char *p)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	int r;
	if (!wp) {
		errno = ENOENT;
		return -1;
	}
	r = _wmkdir(wp);
	free(hb);
	return r;
}

static int win32_unlink(const char *p)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	int r;
	if (!wp) {
		errno = ENOENT;
		return -1;
	}
	r = _wunlink(wp);
	free(hb);
	return r;
}

static int win32_rmdir(const char *p)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	int r;
	if (!wp) {
		errno = ENOENT;
		return -1;
	}
	r = _wrmdir(wp);
	free(hb);
	return r;
}

static int win32_rename(const char *from, const char *to)
{
	wchar_t sb1[512], sb2[512], *hb1 = NULL, *hb2 = NULL;
	const wchar_t *wf = win32_wide_path(from, sb1, sizeof sb1 / sizeof sb1[0], &hb1);
	const wchar_t *wt = win32_wide_path(to, sb2, sizeof sb2 / sizeof sb2[0], &hb2);
	int r;
	if (!wf || !wt) {
		free(hb1);
		free(hb2);
		errno = ENOENT;
		return -1;
	}
	r = _wrename(wf, wt);
	free(hb1);
	free(hb2);
	return r;
}

static int win32_open_crt(const char *p, int flags, int mode)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	int r;
	if (!wp) {
		errno = ENOENT;
		return -1;
	}
	r = _wopen(wp, flags, mode);
	free(hb);
	return r;
}

static FILE *win32_fopen(const char *p, const char *mode)
{
	wchar_t sb[512], wm[16], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	size_t i;
	FILE *f;
	if (!wp) {
		errno = ENOENT;
		return NULL;
	}
	for (i = 0; i < (sizeof wm / sizeof wm[0]) - 1u && mode[i]; i++)
		wm[i] = (wchar_t)(unsigned char)mode[i];
	wm[i] = 0;
	f = _wfopen(wp, wm);
	free(hb);
	return f;
}

static HANDLE win32_create_file(const char *p, DWORD access, DWORD share, LPSECURITY_ATTRIBUTES sa, DWORD disp,
				DWORD flags, HANDLE tmpl)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	HANDLE h;
	if (!wp) {
		SetLastError(ERROR_PATH_NOT_FOUND);
		return INVALID_HANDLE_VALUE;
	}
	h = CreateFileW(wp, access, share, sa, disp, flags, tmpl);
	free(hb);
	return h;
}

static DWORD win32_get_file_attributes(const char *p)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	DWORD a;
	if (!wp) {
		SetLastError(ERROR_PATH_NOT_FOUND);
		return INVALID_FILE_ATTRIBUTES;
	}
	a = GetFileAttributesW(wp);
	free(hb);
	return a;
}

static BOOL win32_get_file_attributes_ex(const char *p, GET_FILEEX_INFO_LEVELS lvl, LPVOID info)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	BOOL ok;
	if (!wp) {
		SetLastError(ERROR_PATH_NOT_FOUND);
		return FALSE;
	}
	ok = GetFileAttributesExW(wp, lvl, info);
	free(hb);
	return ok;
}

static HANDLE win32_find_first(const char *pat, WIN32_FIND_DATAW *fd)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(pat, sb, sizeof sb / sizeof sb[0], &hb);
	HANDLE h;
	if (!wp) {
		SetLastError(ERROR_PATH_NOT_FOUND);
		return INVALID_HANDLE_VALUE;
	}
	h = FindFirstFileW(wp, fd);
	free(hb);
	return h;
}

static BOOL win32_move_file_ex(const char *from, const char *to, DWORD flags)
{
	wchar_t sb1[512], sb2[512], *hb1 = NULL, *hb2 = NULL;
	const wchar_t *wf = win32_wide_path(from, sb1, sizeof sb1 / sizeof sb1[0], &hb1);
	const wchar_t *wt = win32_wide_path(to, sb2, sizeof sb2 / sizeof sb2[0], &hb2);
	BOOL ok;
	if (!wf || !wt) {
		free(hb1);
		free(hb2);
		SetLastError(ERROR_PATH_NOT_FOUND);
		return FALSE;
	}
	ok = MoveFileExW(wf, wt, flags);
	free(hb1);
	free(hb2);
	return ok;
}

static BOOL win32_create_directory(const char *p, LPSECURITY_ATTRIBUTES sa)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	BOOL ok;
	if (!wp) {
		SetLastError(ERROR_PATH_NOT_FOUND);
		return FALSE;
	}
	ok = CreateDirectoryW(wp, sa);
	free(hb);
	return ok;
}

static BOOL win32_delete_file(const char *p)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	BOOL ok;
	if (!wp) {
		SetLastError(ERROR_PATH_NOT_FOUND);
		return FALSE;
	}
	ok = DeleteFileW(wp);
	free(hb);
	return ok;
}

static DWORD win32_module_file_name(char *out, size_t cap)
{
#ifdef CTIL_WIN32_9X
	return GetModuleFileNameA(NULL, out, (DWORD)cap);
#else
	wchar_t wbuf[4096];
	DWORD wlen = GetModuleFileNameW(NULL, wbuf, (DWORD)(sizeof wbuf / sizeof wbuf[0]));
	int n;
	if (wlen == 0 || wlen >= (DWORD)(sizeof wbuf / sizeof wbuf[0]))
		return 0;
	n = WideCharToMultiByte(CP_UTF8, 0, wbuf, -1, out, (int)cap, NULL, NULL);
	return n > 1 ? (DWORD)(n - 1) : 0;
#endif
}

static DWORD win32_temp_path(char *out, size_t cap)
{
#ifdef CTIL_WIN32_9X
	return GetTempPathA((DWORD)cap, out);
#else
	wchar_t wbuf[4096];
	DWORD wlen = GetTempPathW((DWORD)(sizeof wbuf / sizeof wbuf[0]), wbuf);
	int n;
	if (wlen == 0 || wlen >= (DWORD)(sizeof wbuf / sizeof wbuf[0]))
		return 0;
	n = WideCharToMultiByte(CP_UTF8, 0, wbuf, -1, out, (int)cap, NULL, NULL);
	return n > 1 ? (DWORD)(n - 1) : 0;
#endif
}

static BOOL win32_remove_directory(const char *p)
{
	wchar_t sb[512], *hb = NULL;
	const wchar_t *wp = win32_wide_path(p, sb, sizeof sb / sizeof sb[0], &hb);
	BOOL ok;
	if (!wp) {
		SetLastError(ERROR_PATH_NOT_FOUND);
		return FALSE;
	}
	ok = RemoveDirectoryW(wp);
	free(hb);
	return ok;
}

/* the file the setting SETTING names (PATH), opened: one that does not open is said, with the option that gave it,
 * the path, why, and what the run does WITHOUT it */
static FILE *setting_file(const char *setting, const char *path, const char *mode, const char *without)
{
	FILE *f = win32_fopen(path, mode);
	if (!f)
		fprintf(stderr, CTIL_NAME ": %s %s: cannot open it (%s): %s\n", CTIL_N(setting_said)(setting), path,
			strerror(errno), without);
	return f;
}

/* V, the value of the setting NAME, when it is the one word WORD it takes: 1. Another word is said once, with what
 * the run does WITH it as it is */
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

/* ---- clocks & sleep ---- */

static int64_t guest_clock_shift_ns;

static uint64_t mono_ns(void)
{
	static LARGE_INTEGER freq;
	LARGE_INTEGER now;
	if (freq.QuadPart == 0)
		QueryPerformanceFrequency(&freq);
	QueryPerformanceCounter(&now);
	return (uint64_t)(now.QuadPart / freq.QuadPart) * UINT64_C(1000000000) +
	       (uint64_t)(now.QuadPart % freq.QuadPart) * UINT64_C(1000000000) / (uint64_t)freq.QuadPart;
}

static uint64_t guest_clock_ns(void)
{
	return mono_ns() + (uint64_t)guest_clock_shift_ns;
}

uint64_t CTIL_N(host_dev_now_ns)(void)
{
	return mono_ns();
}

static uint64_t epoch_usec(void)
{
	FILETIME ft;
	ULARGE_INTEGER ui;
	GetSystemTimeAsFileTime(&ft);
	ui.LowPart = ft.dwLowDateTime;
	ui.HighPart = ft.dwHighDateTime;
	return (ui.QuadPart - UINT64_C(116444736000000000)) / UINT64_C(10);
}

static uint64_t guest_clock_ticks(uint32_t hz)
{
	uint64_t ns = guest_clock_ns();
	return ns / UINT64_C(1000000000) * hz + ns % UINT64_C(1000000000) * hz / UINT64_C(1000000000);
}

#if defined(__x86_64__) && defined(__SIZEOF_INT128__)
static INIT_ONCE host_tsc_once = INIT_ONCE_STATIC_INIT;
static uint64_t host_tsc_hz;

static BOOL CALLBACK host_tsc_calibrate_cb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	unsigned a, b, c, d;
	uint64_t t0, k0, t1, k1, dt;
	(void)once; (void)param; (void)ctx;
	if (!__get_cpuid(0x80000007u, &a, &b, &c, &d) || !(d & (1u << 8)))
		return TRUE;
	t0 = guest_clock_ns();
	k0 = __rdtsc();
	Sleep(5);
	t1 = guest_clock_ns();
	k1 = __rdtsc();
	dt = t1 - t0;
	if (dt >= UINT64_C(1000000) && k1 > k0) {
		__extension__ unsigned __int128 num = (unsigned __int128)(k1 - k0) * UINT64_C(1000000000);
		host_tsc_hz = (uint64_t)(num / dt);
	}
	return TRUE;
}
#endif

uint64_t CTIL_N(host_tsc)(void)
{
#if defined(__x86_64__)
	return __rdtsc();
#else
	return guest_clock_ns();
#endif
}

uint64_t CTIL_N(host_tsc_scale)(uint32_t hz)
{
#if defined(__x86_64__) && defined(__SIZEOF_INT128__)
	InitOnceExecuteOnce(&host_tsc_once, host_tsc_calibrate_cb, NULL, NULL);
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
	return guest_clock_ticks(79800000u);
}

uint64_t CTIL_N(host_a64_counter)(uint32_t hz)
{
	return guest_clock_ticks(hz);
}

uint64_t CTIL_N(host_a32_counter)(void)
{
	return CTIL_N(host_a64_counter)(19200000u);
}

uint64_t CTIL_N(host_time_usec)(uint32_t clock)
{
	static uint64_t start;
	static int started;
	uint64_t us;
	if (clock != 0)
		return epoch_usec();
	us = mono_ns() / UINT64_C(1000);
	if (!started) {
		start = us;
		started = 1;
	}
	return us - start;
}

uint64_t CTIL_N(host_real_usec)(void)
{
	static uint64_t start;
	uint64_t us = mono_ns() / UINT64_C(1000);
	if (!start)
		start = us - 1u;
	return us - start;
}

void CTIL_N(host_sleep_usec)(uint64_t us)
{
	fflush(stdout);
	if (us > 0)
		Sleep((DWORD)((us + 999u) / 1000u));
}

uint64_t CTIL_N(host_sched_usec)(void)
{
	return mono_ns() / UINT64_C(1000);
}

/* ---- guest memory: demand-committed VirtualAlloc / placeholders via VEH ---- */

static int mem_ph_ready(void)
{
	if (!ph_init_done) {
		HMODULE kb = GetModuleHandleA("kernelbase.dll");
		if (kb) {
			FARPROC f1 = GetProcAddress(kb, "VirtualAlloc2");
			FARPROC f2 = GetProcAddress(kb, "MapViewOfFile3");
			FARPROC f3 = GetProcAddress(kb, "UnmapViewOfFileEx");
			if (f1 && f2 && f3) {
				memcpy(&p_va2, &f1, sizeof p_va2);
				memcpy(&p_mv3, &f2, sizeof p_mv3);
				memcpy(&p_uvex, &f3, sizeof p_uvex);
			}
		}
		ph_init_done = 1;
	}
	return p_va2 != NULL && p_mv3 != NULL && p_uvex != NULL;
}

static int placeholder_needs_split(const MEMORY_BASIC_INFORMATION *mbi, uintptr_t page, SIZE_T chunk)
{
	return mbi->AllocationBase != (void *)page || mbi->BaseAddress != (void *)page ||
	       mbi->RegionSize != chunk;
}

static int try_commit_in(uintptr_t addr, uint8_t *base, uint64_t size, int has_ph)
{
	uintptr_t lo, hi, pg4, page;
	SIZE_T chunk;
	MEMORY_BASIC_INFORMATION mbi;
	int ok = 0;
	if (!base || size == 0)
		return 0;
	lo = (uintptr_t)base;
	hi = lo + (uintptr_t)size;
	if (addr < lo || addr >= hi)
		return 0;
	pg4 = addr & ~(uintptr_t)0xFFFu;
	page = addr & ~(uintptr_t)0xFFFFu;
	chunk = 0x10000u;
	if (!has_ph && (page < lo || page + chunk > hi)) {
		page = pg4;
		chunk = 0x1000u;
	}
	AcquireSRWLockExclusive(&mem_commit_lock);
	if (VirtualQuery((void *)pg4, &mbi, sizeof mbi)) {
		if (mbi.State == MEM_COMMIT) {
			ok = (mbi.Protect & 0xFFu) == PAGE_NOACCESS ? -1 : 1;
		} else if (!has_ph || mbi.Type == MEM_MAPPED || mbi.AllocationProtect == PAGE_READWRITE) {
			ok = VirtualAlloc((void *)pg4, 0x1000u, MEM_COMMIT, PAGE_READWRITE) != NULL;
		} else if (mbi.Type == MEM_PRIVATE && mbi.State == MEM_RESERVE && page >= lo && page + chunk <= hi) {
			if (placeholder_needs_split(&mbi, page, chunk))
				VirtualFree((void *)page, chunk, MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER);
			ok = p_va2(NULL, (void *)page, chunk, MEM_RESERVE | MEM_COMMIT | MEM_REPLACE_PLACEHOLDER,
				   PAGE_READWRITE, NULL, 0) != NULL;
		}
	}
	ReleaseSRWLockExclusive(&mem_commit_lock);
	return ok;
}

#ifdef CTIL_MEM_REGIONS
/* the regions layout (CTIL_MEM_REGIONS, cmake/i386host.cmake): each 256 MiB region of offsets that is memory
 * reserved at its host place, its own address or, with CTIL_MEM_PLACE, the place the build gives it
 * (XSPE_HOST_MEM_PLACE: 32-bit Windows has no room at the PS3's own addresses, docs/design.md); CTIL_N(mem) is
 * NULL, and an offset's host address is CTIL_MEM_PTR's. Pages are committed when first touched (mem_veh) */
static uint8_t *region_at[16];
static uint32_t region_bytes[16];

/* region R's host place and its bytes */
static uint32_t region_host(unsigned r)
{
#ifdef CTIL_MEM_PLACE
	return CTIL_N(mem_places)[r].base;
#else
	return (uint32_t)r << 28;
#endif
}

static uint32_t region_size(unsigned r)
{
#ifdef CTIL_MEM_PLACE
	return CTIL_N(mem_places)[r].mask + 1u;
#else
	(void)r;
	return UINT32_C(1) << 28;
#endif
}
#endif

#ifdef CTIL_MEM_REGIONS
/* what holds the host bytes [AT, AT+SIZE): the first blocks that are not free, for the refusal */
static void region_say_used(uint32_t at, uint32_t size)
{
	uint64_t a = at, end = (uint64_t)at + size;
	unsigned shown = 0;
	while (a < end && shown < 4) {
		MEMORY_BASIC_INFORMATION m;
		uint64_t b, e;
		if (!VirtualQuery((void *)(uintptr_t)a, &m, sizeof m))
			break;
		b = (uintptr_t)m.BaseAddress;
		e = b + m.RegionSize;
		if (e <= a)
			break;
		if (m.State != MEM_FREE) {
			fprintf(stderr, CTIL_NAME ":   used %08llX..%08llX (%s, %s, allocated at %08lX)\n",
				(unsigned long long)b, (unsigned long long)(e - 1),
				m.State == MEM_COMMIT ? "committed" : "reserved",
				m.Type == MEM_IMAGE ? "an image" : m.Type == MEM_MAPPED ? "a mapping" : "private",
				(unsigned long)(uintptr_t)m.AllocationBase);
			shown++;
		}
		a = e;
	}
}
#endif

#ifdef CTIL_MEM_REGIONS
/* Windows 9x keeps a reservation in its shared arena (80000000h-BFFFFFFFh, where XSPE_HOST_MEM_PLACE may put a
 * region) past the process that made it, for the whole system until something releases it (on the D600 a place
 * at 90000000h held by a run that had ended made the next run's refusal). So the kit releases its places there
 * however it ends: a refusal, its exit, an abort, an exception nothing handles. NT frees them with the process */
static void regions_release(void)
{
	unsigned r;
	for (r = 0; r < 16; r++)
		if (region_at[r] && (uintptr_t)region_at[r] >= 0x80000000u) {
			VirtualFree(region_at[r], 0, MEM_RELEASE);
			region_at[r] = NULL;
		}
}

#ifdef CTIL_WIN32_9X
/* added last of the vectored handlers, which on Windows 9x are the unhandled exception's filter (win9x.h):
   an exception reaches it only when nothing handles it, and the process ends after it */
static LONG CALLBACK regions_unhandled(EXCEPTION_POINTERS *ep)
{
	(void)ep;
	regions_release();
	return EXCEPTION_CONTINUE_SEARCH;
}

static void regions_abort(int sig)
{
	regions_release();
	signal(sig, SIG_DFL);
	raise(sig);
}
#endif
#endif

/* the host address of offset AT, and in *STEP the bytes from it (at most *STEP) that are one run of host
 * memory: in the placed regions a run ends at its place's end; NULL for a region that is not memory */
static uint8_t *mem_run(uint32_t at, uint32_t *step)
{
#ifdef CTIL_MEM_PLACE
	const struct CTIL_N(mem_place) *pl = &CTIL_N(mem_places)[at >> 28];
	uint32_t off = at & pl->mask, room = pl->mask - off + 1u;
	if (pl->base == 0)
		return NULL;
	if (*step > room)
		*step = room;
	return (uint8_t *)(uintptr_t)(pl->base + off);
#else
	(void)step;
	return CTIL_MEM_PTR(at);
#endif
}

static int mem_xform_commit_page(uintptr_t pg4)
{
	MEMORY_BASIC_INFORMATION mbi;
	int ok = 0;
	AcquireSRWLockExclusive(&mem_commit_lock);
	if (VirtualQuery((void *)pg4, &mbi, sizeof mbi)) {
		if (mbi.State == MEM_COMMIT) {
			DWORD old_prot = 0;
			ok = ((mbi.Protect & 0xFFu) == PAGE_READWRITE) ||
			     VirtualProtect((void *)pg4, 0x1000u, PAGE_READWRITE, &old_prot) != 0;
		} else if (mbi.State == MEM_RESERVE) {
			int in_ph = (mem_has_ph && CTIL_N(mem) && pg4 >= (uintptr_t)CTIL_N(mem) &&
				     pg4 < (uintptr_t)CTIL_N(mem) + (uintptr_t)mem_alloc_bytes) ||
				    (wmem_has_ph && CTIL_N(wmem) && pg4 >= (uintptr_t)CTIL_N(wmem) &&
				     pg4 < (uintptr_t)CTIL_N(wmem) + (uintptr_t)wmem_alloc_bytes);
			if (in_ph && mbi.Type == MEM_PRIVATE && mbi.AllocationProtect == PAGE_NOACCESS) {
				uintptr_t chunk = pg4 & ~(uintptr_t)0xFFFFu;
				MEMORY_BASIC_INFORMATION cmbi;
				int ready = 1;
				if (VirtualQuery((void *)chunk, &cmbi, sizeof cmbi) &&
				    cmbi.State == MEM_RESERVE &&
				    placeholder_needs_split(&cmbi, chunk, 0x10000u))
					ready = VirtualFree((void *)chunk, 0x10000u,
							    MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER) != 0;
				if (ready)
					(void)p_va2(NULL, (void *)chunk, 0x10000u,
						    MEM_RESERVE | MEM_REPLACE_PLACEHOLDER, PAGE_NOACCESS, NULL, 0);
			}
			ok = VirtualAlloc((void *)pg4, 0x1000u, MEM_COMMIT, PAGE_READWRITE) != NULL;
		}
	}
	ReleaseSRWLockExclusive(&mem_commit_lock);
	return ok;
}

#define FILERD_XFORM_EXTERNAL_VEH 1
#define FILERD_XFORM_COMMIT_PAGE(pg) mem_xform_commit_page((pg))
#include "filerd_xform.h"
#include "chainrec.h"

static PVOID guard_veh;
static int guard_on;
static __thread int guard_declined;
static LONG CALLBACK guard_fault(EXCEPTION_POINTERS *ep);

static int mem_veh_try(EXCEPTION_POINTERS *ep, uintptr_t addr, uint8_t *base, uint64_t size, int has_ph, LONG *out)
{
	int rc = try_commit_in(addr, base, size, has_ph);
	if (rc > 0) {
		*out = EXCEPTION_CONTINUE_EXECUTION;
		return 1;
	}
	if (rc < 0) {
		/* Committed PAGE_NOACCESS page: either guard_fault already declined it (propagate),
		 * or another thread armed a guard between guard_fault and mem_veh (dispatch once). */
		if (guard_declined) {
			guard_declined = 0;
			*out = EXCEPTION_CONTINUE_SEARCH;
		} else if (guard_on) {
			*out = guard_fault(ep);
		} else {
			*out = EXCEPTION_CONTINUE_SEARCH;
		}
		return 1;
	}
	return 0;
}

static LONG CALLBACK mem_veh(EXCEPTION_POINTERS *ep)
{
	if (filerd_xform_veh_try(ep))
		return EXCEPTION_CONTINUE_EXECUTION;
	if (ep->ExceptionRecord->ExceptionCode == EXCEPTION_ACCESS_VIOLATION &&
	    ep->ExceptionRecord->NumberParameters >= 2) {
		uintptr_t addr = (uintptr_t)ep->ExceptionRecord->ExceptionInformation[1];
		LONG res = EXCEPTION_CONTINUE_SEARCH;
#ifdef CTIL_MEM_REGIONS
		unsigned r;
		for (r = 0; r < 16; r++)
			if (region_at[r] && mem_veh_try(ep, addr, region_at[r], region_bytes[r], 0, &res))
				return res;
#endif
		if (mem_veh_try(ep, addr, CTIL_N(mem), mem_alloc_bytes, mem_has_ph, &res))
			return res;
		if (mem_veh_try(ep, addr, CTIL_N(wmem), wmem_alloc_bytes, wmem_has_ph, &res))
			return res;
	}
	return EXCEPTION_CONTINUE_SEARCH;
}

static void mem_ensure_committed_in(uintptr_t p, uintptr_t end, uint8_t *base, uint64_t size, int has_ph)
{
	uintptr_t cur = p & ~(uintptr_t)0xFFFu;
	while (cur < end) {
		MEMORY_BASIC_INFORMATION mbi;
		if (VirtualQuery((void *)cur, &mbi, sizeof mbi) && mbi.State == MEM_COMMIT) {
			uintptr_t next = (uintptr_t)mbi.BaseAddress + mbi.RegionSize;
			cur = next > cur ? next : cur + 0x1000u;
			continue;
		}
		try_commit_in(cur, base, size, has_ph);
		cur += 0x1000u;
	}
}

static void mem_ensure_committed(const void *ptr, uint32_t bytes)
{
	uintptr_t p = (uintptr_t)ptr, end = p + bytes;
	if (bytes == 0)
		return;
#ifdef CTIL_MEM_REGIONS
	{
		unsigned r;
		for (r = 0; r < 16; r++)
			if (region_at[r] && p >= (uintptr_t)region_at[r] && end <= (uintptr_t)region_at[r] + region_bytes[r]) {
				mem_ensure_committed_in(p, end, region_at[r], region_bytes[r], 0);
				return;
			}
	}
#endif
	if (CTIL_N(mem) && p >= (uintptr_t)CTIL_N(mem) && end <= (uintptr_t)CTIL_N(mem) + (uintptr_t)mem_alloc_bytes)
		mem_ensure_committed_in(p, end, CTIL_N(mem), mem_alloc_bytes, mem_has_ph);
	else if (CTIL_N(wmem) && p >= (uintptr_t)CTIL_N(wmem) &&
		 end <= (uintptr_t)CTIL_N(wmem) + (uintptr_t)wmem_alloc_bytes)
		mem_ensure_committed_in(p, end, CTIL_N(wmem), wmem_alloc_bytes, wmem_has_ph);
}

static uint8_t *reserve_guest_space(uint64_t space_bytes, uint64_t *alloc_out, int *ph_out)
{
	uint64_t guard = mem_ph_ready() && space_bytes >= 0x10000u ? 0x10000u : 4096u;
	uint64_t total = space_bytes + guard;
	void *m = NULL;
	int ph = 0;
	if (mem_ph_ready() && (total & 0xFFFFu) == 0) {
		m = p_va2(NULL, NULL, (SIZE_T)total, MEM_RESERVE | MEM_RESERVE_PLACEHOLDER, PAGE_NOACCESS, NULL, 0);
		if (m)
			ph = 1;
	}
	if (!m)
		m = VirtualAlloc(NULL, (SIZE_T)total, MEM_RESERVE, PAGE_NOACCESS);
	if (!m)
		return NULL;
	*alloc_out = total;
	*ph_out = ph;
	return (uint8_t *)m;
}

static int mem_map(void)
{
	uint8_t *m;
	if (!AddVectoredExceptionHandler(1, mem_veh))
		return -1;
#ifdef CTIL_MEM_REGIONS
	{
		unsigned r;
		(void)m;
		for (r = 0; r < 16; r++) {
			uint32_t at = region_host(r), size = region_size(r);
			void *got;
			if (!(CTIL_MEM_REGIONS & (1u << r)))
				continue;
			got = VirtualAlloc((void *)(uintptr_t)at, size, MEM_RESERVE, PAGE_NOACCESS);
			if (got != (void *)(uintptr_t)at) {
				unsigned long e = GetLastError();
				if (got)
					VirtualFree(got, 0, MEM_RELEASE);
				fprintf(stderr, CTIL_NAME ": guest memory region %X (%08X..%08X) has no room at host %08X..%08X in "
						"this process (error %lu)\n",
					r, r << 28, (r << 28) | 0x0FFFFFFFu, at, at + (size - 1u), e);
				region_say_used(at, size);
				regions_release();
				return -1;
			}
			region_at[r] = (uint8_t *)got;
			region_bytes[r] = size;
		}
		CTIL_N(mem) = NULL;
#ifdef CTIL_WIN32_9X
		atexit(regions_release);
		signal(SIGABRT, regions_abort);
		AddVectoredExceptionHandler(0, regions_unhandled);
#endif
		return 0;
	}
#endif
	m = reserve_guest_space((uint64_t)CTIL_MEM_SIZE, &mem_alloc_bytes, &mem_has_ph);
	if (!m)
		return -1;
	CTIL_N(mem) = m;
	return 0;
}

void CTIL_N(host_mem_outside)(uint32_t ea)
{
	fflush(stdout);
	fprintf(stderr, CTIL_NAME ": guest address 0x%08" PRIX32 " is outside the mapped window (top 0x%08" PRIX32 ")\n",
		ea, (uint32_t)CTIL_MEM_TOP);
	abort();
}

void CTIL_N(host_mem_alias)(uint64_t ea)
{
	fprintf(stderr, CTIL_NAME ": guest address %016llx: its bits 59:28 are dropped by the {4:28} host map\n",
		(unsigned long long)ea);
	abort();
}

uint32_t CTIL_N(host_mem_base)(void)
{
	return (uint32_t)(uintptr_t)CTIL_N(mem);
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

uint64_t CTIL_N(host_mem_hash)(uint32_t ea, uint32_t bytes)
{
	uint64_t h = UINT64_C(0xCBF29CE484222325), w;
	uint32_t i = 0, k;
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
	if (CTIL_MEM_RANGE_FITS(ea, bytes)) {
		const uint8_t *p = CTIL_N(mem_span)(ea, bytes);
		if (p) {
			for (; i + 8 <= bytes; i += 8) {
				memcpy(&w, p + i, 8);
				h = (h ^ w) * UINT64_C(0x9E3779B97F4A7C15);
				h ^= h >> 32;
			}
		}
	}
#endif
	for (; i + 8 <= bytes; i += 8) {
		w = 0;
		for (k = 0; k < 8; k++)
			w |= (uint64_t)*CTIL_N(mem_at)((uint32_t)(ea + i + k)) << (8 * k);
		h = (h ^ w) * UINT64_C(0x9E3779B97F4A7C15);
		h ^= h >> 32;
	}
	for (; i < bytes; i++)
		h = (h ^ *CTIL_N(mem_at)((uint32_t)(ea + i))) * UINT64_C(0x100000001B3);
	return h;
}

void CTIL_N(host_mem_zero)(uint32_t ea, uint32_t bytes)
{
	uint32_t i;
	if (bytes != 0 && bytes - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(ea, bytes)) {
		uint8_t *p = CTIL_N(mem_span)(ea, bytes);
		if (p) {
			memset(p, 0, bytes);
			return;
		}
	}
	for (i = 0; i < bytes; i++)
		*CTIL_N(mem_at)((uint32_t)(ea + i)) = 0;
}

void CTIL_N(host_mem_move)(uint32_t dst, uint32_t src, uint32_t bytes)
{
	uint32_t i;
	if (bytes == 0 || dst == src)
		return;
	if (bytes - 1u <= CTIL_MEM_TOP && CTIL_MEM_FITS(dst, bytes) && CTIL_MEM_FITS(src, bytes)) {
		uint8_t *pd = CTIL_N(mem_span)(dst, bytes);
		uint8_t *ps = CTIL_N(mem_span)(src, bytes);
		if (pd && ps) {
			memmove(pd, ps, bytes);
			return;
		}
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
	uint8_t *m;
	if (CTIL_N(wmem))
		return;
	if (bits >= 64)
		CTIL_TRAP_HOST("wide guest space is too large", "CTIL_N(host_wmem_reserve)");
	wmem_size = UINT64_C(1) << bits;
	m = reserve_guest_space(wmem_size, &wmem_alloc_bytes, &wmem_has_ph);
	if (!m)
		CTIL_TRAP_HOST("VirtualAlloc of the wide guest space failed", "CTIL_N(host_wmem_reserve)");
	CTIL_N(wmem) = m;
}

void CTIL_N(host_wmem_zero)(uint64_t to, uint64_t size)
{
	char why[160];
	uint64_t off, end;
	if (size == 0)
		return;
	if (CTIL_WMEM_NATIVE)
		CTIL_TRAP_HOST("a zeroing in the native memory mode, whose space is the host's own", "CTIL_N(host_wmem_zero)");
	if (!CTIL_N(wmem))
		CTIL_TRAP_HOST("a zeroing of the wide space before host_wmem_reserve", "CTIL_N(host_wmem_zero)");
	if (to >= wmem_size || size > wmem_size - to) {
		snprintf(why, sizeof why, "a zeroing of 0x%" PRIx64 " bytes at 0x%" PRIx64 " is outside the wide space", size,
			 to);
		CTIL_TRAP_HOST(why, "CTIL_N(host_wmem_zero)");
	}
#if CTIL_SOFT_ALIAS
	if (CTIL_N(wmem_soft)) {
		uint64_t k = 0;
		while (k < size) {
			uint64_t addr = to + k;
			uint64_t left = 4096u - (addr & 4095u);
			uint64_t n = size - k < left ? size - k : left;
			memset(CTIL_N(wmem_at)(addr), 0, (size_t)n);
			k += n;
		}
		return;
	}
#endif
	off = to;
	end = to + size;
	while (off < end) {
		MEMORY_BASIC_INFORMATION mbi;
		uint64_t avail, step, stop;
		if (!VirtualQuery(CTIL_N(wmem) + off, &mbi, sizeof mbi)) {
			memset(CTIL_N(wmem) + off, 0, (size_t)(end - off));
			break;
		}
		avail = (uint64_t)((uintptr_t)mbi.BaseAddress + mbi.RegionSize - (uintptr_t)(CTIL_N(wmem) + off));
		step = avail < end - off ? avail : end - off;
		stop = off + step;
		if (mbi.State == MEM_COMMIT) {
			if (mbi.Type == MEM_PRIVATE) {
				uint64_t pfirst = (off + 4095u) & ~UINT64_C(4095);
				uint64_t pend = stop & ~UINT64_C(4095);
				if (pfirst < pend) {
					if (pfirst > off)
						memset(CTIL_N(wmem) + off, 0, (size_t)(pfirst - off));
					VirtualFree(CTIL_N(wmem) + pfirst, (SIZE_T)(pend - pfirst), MEM_DECOMMIT);
					if (stop > pend)
						memset(CTIL_N(wmem) + pend, 0, (size_t)(stop - pend));
				} else {
					memset(CTIL_N(wmem) + off, 0, (size_t)step);
				}
			} else {
				memset(CTIL_N(wmem) + off, 0, (size_t)step);
			}
		}
		off = stop;
	}
}

uint32_t CTIL_N(host_wmem_copy_from_flat)(uint64_t dst, uint32_t src, uint32_t n)
{
	uint32_t i;
	if (n == 0)
		return 0;
#if !CTIL_WMEM_NATIVE
	if (!CTIL_N(wmem))
		CTIL_TRAP_HOST("a copy of the wide space before host_wmem_reserve", "CTIL_N(host_wmem_copy_from_flat)");
	if (dst >= wmem_size || (uint64_t)n > wmem_size - dst) {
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
	if (!CTIL_N(wmem))
		CTIL_TRAP_HOST("a copy of the wide space before host_wmem_reserve", "CTIL_N(host_wmem_copy_to_flat)");
	if (src >= wmem_size || (uint64_t)n > wmem_size - src) {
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

static int page_is_committed_nonzero(const uint8_t *p)
{
	MEMORY_BASIC_INFORMATION mbi;
	const uint64_t *w;
	size_t k;
	if (!VirtualQuery(p, &mbi, sizeof mbi) || mbi.State != MEM_COMMIT)
		return 0;
	w = (const uint64_t *)(const void *)p;
	for (k = 0; k < 4096 / sizeof(uint64_t); k++)
		if (w[k] != 0)
			return 1;
	return 0;
}

#if CTIL_SOFT_ALIAS
#define SOFT_SLAB_PAGES 64u
static SRWLOCK alias_lock = SRWLOCK_INIT;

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
};

struct soft_pool {
	struct soft_slab *slabs;
	struct soft_page *free_list;
};

static struct soft_pool fmem_pool;
static struct soft_pool wmem_pool;

static int alias_use_soft(void)
{
#if CTIL_FORCE_SOFT_ALIAS
	return 1;
#else
	return 0;
#endif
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
		struct soft_slab *slab = (struct soft_slab *)VirtualAlloc(NULL, sizeof(struct soft_slab),
									   MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
		unsigned k;
		if (!slab)
			CTIL_TRAP_HOST("VirtualAlloc of a soft alias slab failed", who);
		slab->next = pool->slabs;
		pool->slabs = slab;
		for (k = SOFT_SLAB_PAGES - 1; k >= 1; k--) {
			slab->pages[k].u.m.next_free = pool->free_list;
			pool->free_list = &slab->pages[k];
		}
		sp = &slab->pages[0];
	}
	if (page_is_committed_nonzero(src))
		memcpy(sp->data, src, 4096);
	else if (reused)
		memset(sp->data, 0, 4096);
	sp->u.m.refs = 1;
	sp->u.m.next_free = NULL;
	return sp->data;
}

static void soft_page_release(struct soft_pool *pool, uint8_t *pg)
{
	struct soft_page *sp = (struct soft_page *)(void *)pg;
	if (--sp->u.m.refs == 0) {
		sp->u.m.next_free = pool->free_list;
		pool->free_list = sp;
	}
}

static void soft_pool_reset(struct soft_pool *pool)
{
	struct soft_slab *s = pool->slabs;
	while (s) {
		struct soft_slab *next = s->next;
		VirtualFree(s, 0, MEM_RELEASE);
		s = next;
	}
	pool->slabs = NULL;
	pool->free_list = NULL;
}

static uint8_t **fmem_soft_ensure(const char *who)
{
	uint8_t **tab = CTIL_N(fmem_soft);
	if (!tab) {
		size_t bytes = (size_t)(CTIL_MEM_SIZE >> 12) * sizeof(uint8_t *);
		void *m = VirtualAlloc(NULL, bytes, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
		if (!m)
			CTIL_TRAP_HOST("VirtualAlloc of the flat alias table failed", who);
		tab = (uint8_t **)m;
		__atomic_store_n(&CTIL_N(fmem_soft), tab, __ATOMIC_RELEASE);
	}
	return tab;
}

static void fmem_soft_alias(uint32_t to, uint32_t from, uint32_t size, const char *who)
{
	uint8_t **tab;
	uint64_t npages = (uint64_t)size >> 12, k;
	uint64_t tp0 = (uint64_t)to >> 12, fp0 = (uint64_t)from >> 12;
	AcquireSRWLockExclusive(&alias_lock);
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
		((struct soft_page *)(void *)pg)->u.m.refs++;
		__atomic_store_n(&tab[tp], pg, __ATOMIC_RELEASE);
		if (old_pg)
			soft_page_release(&fmem_pool, old_pg);
	}
	ReleaseSRWLockExclusive(&alias_lock);
}

static void fmem_soft_unalias(uint32_t to, uint32_t size)
{
	uint8_t **tab;
	uint64_t npages = (uint64_t)size >> 12, k;
	uint64_t tp0 = (uint64_t)to >> 12;
	AcquireSRWLockExclusive(&alias_lock);
	tab = CTIL_N(fmem_soft);
	for (k = 0; k < npages; k++) {
		uint64_t tp = tp0 + k;
		uint8_t *dst = CTIL_N(mem) + (tp << 12);
		uint8_t *old_pg = tab ? tab[tp] : NULL;
		if (page_is_committed_nonzero(dst))
			memset(dst, 0, 4096);
		if (old_pg) {
			__atomic_store_n(&tab[tp], NULL, __ATOMIC_RELEASE);
			soft_page_release(&fmem_pool, old_pg);
		}
	}
	ReleaseSRWLockExclusive(&alias_lock);
}

static uint8_t ***wmem_soft_ensure_l1(const char *who)
{
	uint8_t ***l1 = CTIL_N(wmem_soft);
	if (!l1) {
		size_t n1 = (size_t)((wmem_size + ((1ull << 24) - 1)) >> 24);
		size_t bytes = n1 * sizeof(uint8_t **);
		void *m = VirtualAlloc(NULL, bytes, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
		if (!m)
			CTIL_TRAP_HOST("VirtualAlloc of the wide alias directory failed", who);
		CTIL_N(wmem_soft_n) = n1;
		l1 = (uint8_t ***)m;
		__atomic_store_n(&CTIL_N(wmem_soft), l1, __ATOMIC_RELEASE);
	}
	return l1;
}

static uint8_t **wmem_soft_slot_create(uint8_t ***l1, uint64_t pn, const char *who)
{
	size_t i1 = (size_t)(pn >> 12);
	uint8_t **l2 = l1[i1];
	if (!l2) {
		void *m = VirtualAlloc(NULL, 4096u * sizeof(uint8_t *), MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
		if (!m)
			CTIL_TRAP_HOST("VirtualAlloc of a wide alias page table failed", who);
		l2 = (uint8_t **)m;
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
	AcquireSRWLockExclusive(&alias_lock);
	l1 = wmem_soft_ensure_l1(who);
	for (k = 0; k < npages; k++) {
		uint64_t tp = tp0 + k, fp = fp0 + k;
		uint8_t **fslot, **tslot, *pg, *old_pg;
		if (tp == fp)
			continue;
		fslot = wmem_soft_slot_create(l1, fp, who);
		pg = *fslot;
		if (!pg) {
			pg = soft_page_alloc(&wmem_pool, CTIL_N(wmem) + (fp << 12), who);
			__atomic_store_n(fslot, pg, __ATOMIC_RELEASE);
		}
		tslot = wmem_soft_slot_create(l1, tp, who);
		old_pg = *tslot;
		if (old_pg == pg)
			continue;
		((struct soft_page *)(void *)pg)->u.m.refs++;
		__atomic_store_n(tslot, pg, __ATOMIC_RELEASE);
		if (old_pg)
			soft_page_release(&wmem_pool, old_pg);
	}
	ReleaseSRWLockExclusive(&alias_lock);
}

static void wmem_soft_unalias(uint64_t to, uint64_t size)
{
	uint8_t ***l1;
	uint64_t npages = size >> 12, k;
	uint64_t tp0 = to >> 12;
	AcquireSRWLockExclusive(&alias_lock);
	l1 = CTIL_N(wmem_soft);
	for (k = 0; k < npages; k++) {
		uint64_t tp = tp0 + k;
		uint8_t *dst = CTIL_N(wmem) + (tp << 12);
		uint8_t **tslot = wmem_soft_slot_find(l1, tp);
		uint8_t *old_pg = tslot ? *tslot : NULL;
		if (page_is_committed_nonzero(dst))
			memset(dst, 0, 4096);
		if (old_pg) {
			__atomic_store_n(tslot, NULL, __ATOMIC_RELEASE);
			soft_page_release(&wmem_pool, old_pg);
		}
	}
	ReleaseSRWLockExclusive(&alias_lock);
}
#endif

struct alias_range {
	uint64_t from, size;
	HANDLE sec;
};

static struct alias_range fmem_shared[CTIL_FMEM_ALIASES];
static unsigned fmem_nshared;
static struct alias_range wmem_shared[CTIL_WMEM_ALIASES];
static unsigned wmem_nshared;

static void alias_clear_chunk(uint8_t *dst, const char *who)
{
	MEMORY_BASIC_INFORMATION mbi;
	if (!VirtualQuery(dst, &mbi, sizeof mbi))
		CTIL_TRAP_HOST("VirtualQuery of an alias chunk failed", who);
	if (mbi.Type == MEM_MAPPED) {
		if (!p_uvex(mbi.AllocationBase, MEM_PRESERVE_PLACEHOLDER))
			CTIL_TRAP_HOST("UnmapViewOfFileEx of an alias chunk failed", who);
	} else if (mbi.Type == MEM_PRIVATE && (mbi.State == MEM_COMMIT || mbi.AllocationProtect == PAGE_READWRITE)) {
		if (!VirtualFree(mbi.AllocationBase, 0x10000u, MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER))
			CTIL_TRAP_HOST("VirtualFree of a private chunk for aliasing failed", who);
	} else if (mbi.Type == MEM_PRIVATE && mbi.State == MEM_RESERVE) {
		if (placeholder_needs_split(&mbi, (uintptr_t)dst, 0x10000u)) {
			if (!VirtualFree(dst, 0x10000u, MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER))
				CTIL_TRAP_HOST("VirtualFree split placeholder failed", who);
		}
	}
}

static void alias_map_chunks(uint8_t *base, uint64_t to, uint64_t size, HANDLE sec, uint64_t off, const char *who)
{
	uint64_t chunk;
	AcquireSRWLockExclusive(&mem_commit_lock);
	for (chunk = 0; chunk < size; chunk += 0x10000u) {
		uint8_t *dst = base + to + chunk;
		alias_clear_chunk(dst, who);
		if (!p_mv3(sec, NULL, dst, off + chunk, 0x10000u, MEM_REPLACE_PLACEHOLDER, PAGE_READWRITE, NULL, 0))
			CTIL_TRAP_HOST("MapViewOfFile3 of an alias failed", who);
	}
	ReleaseSRWLockExclusive(&mem_commit_lock);
}

static void alias_unmap_chunks(uint8_t *base, uint64_t to, uint64_t size, const char *who)
{
	uint64_t chunk;
	AcquireSRWLockExclusive(&mem_commit_lock);
	for (chunk = 0; chunk < size; chunk += 0x10000u)
		alias_clear_chunk(base + to + chunk, who);
	ReleaseSRWLockExclusive(&mem_commit_lock);
}

static HANDLE alias_share(struct alias_range *table, unsigned *n, unsigned max, uint8_t *base, int has_ph,
			  uint64_t from, uint64_t size, uint64_t *off, const char *who)
{
	unsigned i;
	HANDLE sec;
	uint8_t *tmp;
	uint64_t k;
	if (!has_ph)
		CTIL_TRAP_HOST("hardware aliasing requires Windows 10 1803+ placeholder support", who);
	for (i = 0; i < *n; i++)
		if (table[i].from <= from && size <= table[i].size && from - table[i].from <= table[i].size - size) {
			*off = from - table[i].from;
			return table[i].sec;
		}
	for (i = 0; i < *n; i++)
		if (table[i].from == from)
			break;
	if (i == max)
		CTIL_TRAP_HOST("more ranges are from of an alias than the resolute's table holds (unix.h)", who);
	sec = CreateFileMappingA(INVALID_HANDLE_VALUE, NULL, PAGE_READWRITE | SEC_RESERVE, (DWORD)(size >> 32),
				 (DWORD)(size & 0xFFFFFFFFu), NULL);
	if (!sec)
		CTIL_TRAP_HOST("CreateFileMappingA of an alias failed", who);
	tmp = (uint8_t *)MapViewOfFile(sec, FILE_MAP_WRITE, 0, 0, (SIZE_T)size);
	if (!tmp) {
		CloseHandle(sec);
		CTIL_TRAP_HOST("MapViewOfFile of an alias failed", who);
	}
	for (k = 0; k < size; k += 4096u) {
		const uint8_t *p = base + from + k;
		if (page_is_committed_nonzero(p)) {
			if (!VirtualAlloc(tmp + k, 4096u, MEM_COMMIT, PAGE_READWRITE)) {
				UnmapViewOfFile(tmp);
				CloseHandle(sec);
				CTIL_TRAP_HOST("VirtualAlloc of an alias page failed", who);
			}
			memcpy(tmp + k, p, 4096u);
		}
	}
	UnmapViewOfFile(tmp);
	alias_map_chunks(base, from, size, sec, 0, who);
	if (i < *n)
		CloseHandle(table[i].sec);
	else
		(*n)++;
	table[i].from = from;
	table[i].size = size;
	table[i].sec = sec;
	*off = 0;
	return sec;
}

static void fmem_forget(void)
{
	unsigned i;
#if CTIL_SOFT_ALIAS
	AcquireSRWLockExclusive(&alias_lock);
	if (CTIL_N(fmem_soft)) {
		uint8_t **tab = CTIL_N(fmem_soft);
		__atomic_store_n(&CTIL_N(fmem_soft), (uint8_t **)NULL, __ATOMIC_RELEASE);
		VirtualFree(tab, 0, MEM_RELEASE);
	}
	soft_pool_reset(&fmem_pool);
	ReleaseSRWLockExclusive(&alias_lock);
#endif
	for (i = 0; i < fmem_nshared; i++)
		CloseHandle(fmem_shared[i].sec);
	fmem_nshared = 0;
}

static void wmem_check(uint64_t ea, uint64_t size, const char *who)
{
	if (CTIL_WMEM_NATIVE)
		CTIL_TRAP_HOST("an alias in the native memory mode, whose space is the host's own", who);
	if (!CTIL_N(wmem))
		CTIL_TRAP_HOST("an alias of the wide space before host_wmem_reserve", who);
	if ((ea | size) & 4095u || ea >= wmem_size || size > wmem_size - ea)
		CTIL_TRAP_HOST("an alias of the wide space is not whole pages of it", who);
#if CTIL_SOFT_ALIAS
	if (!alias_use_soft() && ((ea | size) & 0xFFFFu))
		CTIL_TRAP_HOST("an alias of the wide space is not on the host's 64 KiB allocation granularity", who);
#else
	if ((ea | size) & 0xFFFFu)
		CTIL_TRAP_HOST("an alias of the wide space is not on the host's 64 KiB allocation granularity", who);
#endif
}

static void fmem_check(uint32_t ea, uint32_t size, const char *who)
{
	if ((ea | size) & 4095u || (uint64_t)ea + size - 1 > CTIL_MEM_TOP)
		CTIL_TRAP_HOST("an alias of guest memory is not whole pages of it", who);
#if CTIL_SOFT_ALIAS
	if (!alias_use_soft() && ((ea | size) & 0xFFFFu))
		CTIL_TRAP_HOST("an alias of guest memory is not on the host's 64 KiB allocation granularity", who);
#else
	if ((ea | size) & 0xFFFFu)
		CTIL_TRAP_HOST("an alias of guest memory is not on the host's 64 KiB allocation granularity", who);
#endif
#ifdef CTIL_MEM_REGIONS
	{
		uint32_t r;
		for (r = ea >> 28; r <= (uint32_t)(((uint64_t)ea + size - 1) >> 28); r++)
			if (!(CTIL_MEM_REGIONS & (1u << r)))
				CTIL_TRAP_HOST("an alias of guest memory is in a region that is not mapped (XSPE_HOST_MEM)", who);
	}
#endif
}

void CTIL_N(host_wmem_alias)(uint64_t to, uint64_t from, uint64_t size)
{
	uint64_t off;
	HANDLE sec;
	if (size == 0)
		return;
	wmem_check(to, size, "CTIL_N(host_wmem_alias)");
	wmem_check(from, size, "CTIL_N(host_wmem_alias)");
#if CTIL_SOFT_ALIAS
	if (alias_use_soft()) {
		wmem_soft_alias(to, from, size, "CTIL_N(host_wmem_alias)");
		return;
	}
#endif
	sec = alias_share(wmem_shared, &wmem_nshared, CTIL_WMEM_ALIASES, CTIL_N(wmem), wmem_has_ph, from, size, &off,
			  "CTIL_N(host_wmem_alias)");
	if (to != from)
		alias_map_chunks(CTIL_N(wmem), to, size, sec, off, "CTIL_N(host_wmem_alias)");
}

void CTIL_N(host_wmem_unalias)(uint64_t to, uint64_t size)
{
	if (size == 0)
		return;
	wmem_check(to, size, "CTIL_N(host_wmem_unalias)");
#if CTIL_SOFT_ALIAS
	if (alias_use_soft()) {
		wmem_soft_unalias(to, size);
		return;
	}
#endif
	alias_unmap_chunks(CTIL_N(wmem), to, size, "CTIL_N(host_wmem_unalias)");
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
	(void)alias_share(fmem_shared, &fmem_nshared, CTIL_FMEM_ALIASES, CTIL_N(mem), mem_has_ph, from, size, &off,
			  "CTIL_N(host_fmem_share)");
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
	uint64_t off;
	HANDLE sec;
	if (size == 0)
		return;
	fmem_check(to, size, "CTIL_N(host_fmem_alias)");
	fmem_check(from, size, "CTIL_N(host_fmem_alias)");
#if CTIL_SOFT_ALIAS
	if (alias_use_soft()) {
		fmem_soft_alias(to, from, size, "CTIL_N(host_fmem_alias)");
		return;
	}
#endif
	sec = alias_share(fmem_shared, &fmem_nshared, CTIL_FMEM_ALIASES, CTIL_N(mem), mem_has_ph, from, size, &off,
			  "CTIL_N(host_fmem_alias)");
	if (to != from)
		alias_map_chunks(CTIL_N(mem), to, size, sec, off, "CTIL_N(host_fmem_alias)");
}

void CTIL_N(host_fmem_unalias)(uint32_t to, uint32_t size)
{
	if (size == 0)
		return;
	fmem_check(to, size, "CTIL_N(host_fmem_unalias)");
#if CTIL_SOFT_ALIAS
	if (alias_use_soft()) {
		fmem_soft_unalias(to, size);
		return;
	}
#endif
	alias_unmap_chunks(CTIL_N(mem), to, size, "CTIL_N(host_fmem_unalias)");
}

/* host_mem_guard is defined below code_chain so the VEH handler can save/restore code_chain. */

/* ---- atomics ---- */

static SRWLOCK cas_lock = SRWLOCK_INIT;

void CTIL_N(host_cas_lock)(void)
{
	AcquireSRWLockExclusive(&cas_lock);
}

void CTIL_N(host_cas_unlock)(void)
{
	ReleaseSRWLockExclusive(&cas_lock);
}

#define LINE_STRIPES 4096
static unsigned char line_stripe[LINE_STRIPES];

void CTIL_N(host_line_lock)(uint64_t ea)
{
	unsigned char *l = &line_stripe[(ea >> 7) & (LINE_STRIPES - 1)];
	while (__atomic_test_and_set(l, __ATOMIC_ACQUIRE)) {
		while (__atomic_load_n(l, __ATOMIC_RELAXED))
			YieldProcessor();
	}
}

void CTIL_N(host_line_unlock)(uint64_t ea)
{
	__atomic_clear(&line_stripe[(ea >> 7) & (LINE_STRIPES - 1)], __ATOMIC_RELEASE);
}

uint8_t CTIL_N(host_wmem_cas128)(uint64_t ea, uint64_t oldlo, uint64_t oldhi, uint64_t newlo, uint64_t newhi)
{
	uint8_t r;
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
	CTIL_N(u128) o;
	CTIL_N(host_cas_lock)();
	o.lo = CTIL_N(host_wmem_read64)(ea);
	o.hi = CTIL_N(host_wmem_read64)(ea + 8);
	if (o.lo == c.lo && o.hi == c.hi) {
		CTIL_N(host_wmem_write64)(ea, v.lo);
		CTIL_N(host_wmem_write64)(ea + 8, v.hi);
	}
	CTIL_N(host_cas_unlock)();
	return o;
}

void CTIL_N(host_wmem_cmpxchg128_at)(uint64_t ea, const CTIL_N(u128) *v, const CTIL_N(u128) *c, CTIL_N(u128) *old)
{
	*old = CTIL_N(host_wmem_cmpxchg128)(ea, *v, *c);
}

/* ---- host files (src/lib/hosts.lisp) ---- */

#define HOST_FILE_MAX 16
static HANDLE host_handles[HOST_FILE_MAX] = {
	INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE,
	INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE,
	INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE,
	INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE
};
static char last_opened[4096];
#if defined(CTIL_FILE_MMAP)
static int mem_cow_in_arena(const void *ptr, uint64_t bytes)
{
	uintptr_t p = (uintptr_t)ptr;
	if (!mem_ph_ready() || bytes == 0)
		return 0;
	if (mem_has_ph && CTIL_N(mem) && p >= (uintptr_t)CTIL_N(mem) &&
	    (uint64_t)(p - (uintptr_t)CTIL_N(mem)) <= mem_alloc_bytes &&
	    bytes <= mem_alloc_bytes - (uint64_t)(p - (uintptr_t)CTIL_N(mem)))
		return 1;
	if (wmem_has_ph && CTIL_N(wmem) && p >= (uintptr_t)CTIL_N(wmem) &&
	    (uint64_t)(p - (uintptr_t)CTIL_N(wmem)) <= wmem_alloc_bytes &&
	    bytes <= wmem_alloc_bytes - (uint64_t)(p - (uintptr_t)CTIL_N(wmem)))
		return 1;
	return 0;
}

static int mem_try_map_cow_chunk(HANDLE sec, uint8_t *dst, uint64_t off)
{
	MEMORY_BASIC_INFORMATION mbi;
	int ok = 0;
	AcquireSRWLockExclusive(&mem_commit_lock);
	if (VirtualQuery(dst, &mbi, sizeof mbi)) {
		if (mbi.Type == MEM_PRIVATE && mbi.State == MEM_RESERVE && mbi.AllocationProtect == PAGE_NOACCESS) {
			int ready = 1;
			if (placeholder_needs_split(&mbi, (uintptr_t)dst, 0x10000u))
				ready = VirtualFree(dst, 0x10000u, MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER) != 0;
			if (ready)
				ok = p_mv3(sec, NULL, dst, off, 0x10000u, MEM_REPLACE_PLACEHOLDER, PAGE_WRITECOPY, NULL,
					   0) != NULL;
		} else if (mbi.Type == MEM_MAPPED && mbi.AllocationProtect == PAGE_WRITECOPY &&
			   mbi.AllocationBase == (void *)dst) {
			if (p_uvex(dst, MEM_PRESERVE_PLACEHOLDER))
				ok = p_mv3(sec, NULL, dst, off, 0x10000u, MEM_REPLACE_PLACEHOLDER, PAGE_WRITECOPY, NULL,
					   0) != NULL;
		}
	}
	ReleaseSRWLockExclusive(&mem_commit_lock);
	return ok;
}

#define FILERD_COMMIT(dst, len) mem_ensure_committed((dst), (uint32_t)(len))
#define FILERD_COW_IN_ARENA(dst, len) mem_cow_in_arena((dst), (len))
#define FILERD_MAP_COW_CHUNK(sec, dst, off) mem_try_map_cow_chunk((sec), (dst), (off))
#endif
#include "filerd.h" /* the reads' form (XSPE_FILE_HOST) */

int32_t CTIL_N(host_file_open)(uint32_t path, uint32_t len)
{
	char name[4096];
	int h;
	HANDLE fh;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_handles[h] != INVALID_HANDLE_VALUE; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fh = win32_create_file(name, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING,
			       FILE_ATTRIBUTE_NORMAL | FILERD_OPEN_FLAGS, NULL);
	if (fh == INVALID_HANDLE_VALUE)
		return -1;
	if (filerd_opened((uint32_t)h, fh) != 0) {
		CloseHandle(fh);
		return -1;
	}
	host_handles[h] = fh;
	snprintf(last_opened, sizeof last_opened, "%s", name);
	return h;
}

int32_t CTIL_N(host_asset_path)(uint32_t rel, uint32_t rlen, uint32_t ea, uint32_t max)
{
	char name[4096], exe[4096], path[4096];
	const char *local = getenv("LOCALAPPDATA"), *prof = getenv("USERPROFILE");
	DWORD elen;
	int k;
	if (rlen == 0 || !guest_string(rel, rlen, name, sizeof name))
		return -1;
	elen = win32_module_file_name(exe, sizeof exe);
	if (elen == 0 || elen >= sizeof exe)
		exe[0] = 0;
	else {
		char *s1 = strrchr(exe, '\\'), *s2 = strrchr(exe, '/');
		char *s = s1 && s2 ? (s1 > s2 ? s1 : s2) : (s1 ? s1 : s2);
		if (s)
			*s = 0;
		else
			exe[0] = 0;
	}
	for (k = 0; k < 3; k++) {
		int n = -1;
		DWORD attr;
		if (k == 0) {
			if (exe[0])
				n = snprintf(path, sizeof path, "%s/%s", exe, name);
		} else if (k == 1) {
			if (local && *local)
				n = snprintf(path, sizeof path, "%s/scarletnx/%s", local, name);
			else if (prof && *prof)
				n = snprintf(path, sizeof path, "%s/.local/share/scarletnx/%s", prof, name);
		} else {
			n = snprintf(path, sizeof path, "%s", name);
		}
		/* a path cut short would name another file */
		if (n <= 0 || (size_t)n >= sizeof path || (uint32_t)n > max)
			continue;
		attr = win32_get_file_attributes(path);
		if (attr == INVALID_FILE_ATTRIBUTES || (attr & FILE_ATTRIBUTE_DIRECTORY))
			continue;
		CTIL_N(mem_copy_to)(ea, (const uint8_t *)path, (uint32_t)n);
		return n;
	}
	return -1;
}

static HANDLE host_file_handle(uint32_t h)
{
	return h < HOST_FILE_MAX ? host_handles[h] : INVALID_HANDLE_VALUE;
}

int64_t CTIL_N(host_file_size)(uint32_t h)
{
	LARGE_INTEGER sz;
	HANDLE fh = host_file_handle(h);
	if (fh == INVALID_HANDLE_VALUE)
		return -4;
	if (!GetFileSizeEx(fh, &sz))
		return -5;
	return (int64_t)sz.QuadPart;
}

int64_t CTIL_N(host_file_read)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	HANDLE fh = host_file_handle(h);
	uint64_t done = 0, room = CTIL_N(mem_room)(ea);
	if (fh == INVALID_HANDLE_VALUE)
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
				piece[count].dst = mem_run(at, &step);
			if (!piece[count].dst)
				break;
#if !defined(CTIL_FILE_MMAP)
			mem_ensure_committed(piece[count].dst, step);
#endif
			piece[count].off = off + done + want;
			piece[count].len = step;
			want += step;
			count++;
		}
		if (count == 0) /* the first piece is in a region that is not memory (mem_run) */
			return done ? (int64_t)done : -5;
		got = filerd_batch(h, fh, piece, count);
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
	HANDLE fh = host_file_handle(h);
	if (fh == INVALID_HANDLE_VALUE)
		return -4;
	filerd_forget(h);
	CloseHandle(fh);
	host_handles[h] = INVALID_HANDLE_VALUE;
	return 0;
}

/* the file named by the LEN bytes at PATH made, or emptied, and opened for reading and writing -> a handle, -1
 * when it cannot be, -6 with every handle taken */
int32_t CTIL_N(host_file_create)(uint32_t path, uint32_t len)
{
	char name[4096];
	int h;
	HANDLE fh;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_handles[h] != INVALID_HANDLE_VALUE; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fh = win32_create_file(name, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS,
			       FILE_ATTRIBUTE_NORMAL, NULL);
	if (fh == INVALID_HANDLE_VALUE)
		return -1;
	host_handles[h] = fh;
	dir_cache_bump();
	return h;
}

/* N guest bytes at EA written at OFF of file H -> the bytes written, -4 for a handle not open for writing, -5
 * when the host refuses them; through a buffer, as a guest page is committed only when the resolute touches it */
int64_t CTIL_N(host_file_write)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	static uint8_t buf[65536];
	uint32_t done = 0;
	HANDLE fh = host_file_handle(h);
	if (fh == INVALID_HANDLE_VALUE)
		return -4;
	while (done < n) {
		uint32_t chunk = n - done > sizeof buf ? (uint32_t)sizeof buf : n - done, i;
		uint64_t at = off + done;
		OVERLAPPED ov;
		DWORD put = 0;
		for (i = 0; i < chunk; i++)
			buf[i] = *CTIL_N(mem_at)(ea + done + i);
		memset(&ov, 0, sizeof ov);
		ov.Offset = (DWORD)(at & 0xFFFFFFFFu);
		ov.OffsetHigh = (DWORD)(at >> 32);
		if (!WriteFile(fh, buf, chunk, &put, &ov))
			return GetLastError() == ERROR_ACCESS_DENIED ? -4 : -5;
		if (put != chunk)
			return -5;
		done += chunk;
	}
	if (done > 0) {
		dir_cache_bump();
		filerd_forget(h); /* a map of the file holds its old bytes past its old end */
	}
	return (int64_t)done;
}

/* the existing file named by the LEN bytes at PATH opened for reading and writing, its bytes kept -> a handle, -1
 * when there is none or it cannot be written, -6 with every handle taken; read as a made file is (filerd.h) */
int32_t CTIL_N(host_file_open_rw)(uint32_t path, uint32_t len)
{
	char name[4096];
	int h;
	HANDLE fh;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_handles[h] != INVALID_HANDLE_VALUE; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fh = win32_create_file(name, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ, NULL, OPEN_EXISTING,
			       FILE_ATTRIBUTE_NORMAL, NULL);
	if (fh == INVALID_HANDLE_VALUE)
		return -1;
	host_handles[h] = fh;
	return h;
}

/* the file named by the LEN bytes at PATH removed -> 0, -1 when there is none or it cannot be */
int32_t CTIL_N(host_file_remove)(uint32_t path, uint32_t len)
{
	char name[4096];
	if (!guest_string(path, len, name, sizeof name) || !win32_delete_file(name))
		return -1;
	dir_cache_bump();
	return 0;
}

/* a file with the N bytes at EA in one step (src/lib/hosts.lisp): written beside it, then moved over it */
int32_t CTIL_N(host_file_replace)(uint32_t path, uint32_t len, uint32_t ea, uint32_t n)
{
	static uint8_t buf[65536];
	char name[4096], beside[4096 + 8];
	uint32_t done = 0;
	int r = 0;
	HANDLE fh;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	snprintf(beside, sizeof beside, "%s.new", name);
	fh = win32_create_file(beside, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
	if (fh == INVALID_HANDLE_VALUE)
		return -1;
	while (r == 0 && done < n) {
		uint32_t chunk = n - done > sizeof buf ? (uint32_t)sizeof buf : n - done, i;
		DWORD put = 0;
		for (i = 0; i < chunk; i++)
			buf[i] = *CTIL_N(mem_at)(ea + done + i);
		if (!WriteFile(fh, buf, chunk, &put, NULL) || put != chunk)
			r = -5;
		done += chunk;
	}
	if (!CloseHandle(fh) && r == 0)
		r = -5;
	if (r == 0 && !win32_move_file_ex(beside, name, MOVEFILE_REPLACE_EXISTING))
		r = -2;
	if (r != 0)
		win32_delete_file(beside);
	dir_cache_bump();
	return r;
}

/* the time of a file's last change in seconds since 1970, -1 when it is not there */
int64_t CTIL_N(host_file_time)(uint32_t path, uint32_t len)
{
	char name[4096];
	struct _stat64 st;
	return guest_string(path, len, name, sizeof name) && win32_stat(name, &st) == 0 ? (int64_t)st.st_mtime : -1;
}

int32_t CTIL_N(host_file_mkdir)(uint32_t path, uint32_t len)
{
	char name[4096];
	struct _stat64 st;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	if (win32_create_directory(name, NULL)) {
		dir_cache_bump();
		return 0;
	}
	if (GetLastError() == ERROR_ALREADY_EXISTS && win32_stat(name, &st) == 0 && (st.st_mode & _S_IFMT) == _S_IFDIR)
		return 0;
	return -1;
}

/* ---- the C bitcode's system calls (src/isa/cbc/sys.lisp), as unix.c answers them ----
 * Through the C runtime's descriptors (fds 0 to 2 its standard streams). Guest pages are committed when the
 * resolute touches them (the VEH), which a kernel read or write into them does not do: the bytes go through a
 * buffer here. A result is a value or minus one of the bitcode's error numbers (tools/xcc's <errno.h>, Linux's),
 * which the runtime's <errno.h> names map to. */

#ifndef CTIL_NO_MAIN
/* the C runtime's errno, for a program xcc made with --native (unix.h) */
int *__xcc_errno(void)
{
	return &errno;
}
#endif

static int64_t cbc_err(int e)
{
	static const struct { int host, cbc; } t[] = {
		{ENOENT, 2}, {EINTR, 4}, {EIO, 5}, {EBADF, 9}, {EAGAIN, 11}, {ENOMEM, 12}, {EACCES, 13},
		{EFAULT, 14}, {EEXIST, 17}, {ENOTDIR, 20}, {EISDIR, 21}, {EINVAL, 22}, {EMFILE, 24}, {ENOSPC, 28},
		{ESPIPE, 29}, {EROFS, 30}, {EPIPE, 32}, {EDOM, 33}, {ERANGE, 34}, {ENAMETOOLONG, 36},
		{ENOSYS, 38},
	};
	size_t i;

	for (i = 0; i < sizeof t / sizeof t[0]; i++)
		if (t[i].host == e)
			return -(int64_t)t[i].cbc;
	fprintf(stderr, "cbc sys: host error %d has no number in the bitcode's <errno.h>: EIO (5) in its place\n", e);
	return -5;
}

/* a rename that replaces its target, as the bitcode's (POSIX's) does, and the runtime's does not */
static int64_t cbc_rename(const char *from, const char *to)
{
	DWORD e;

	if (win32_move_file_ex(from, to, MOVEFILE_REPLACE_EXISTING))
		return 0;
	e = GetLastError();
	if (e == ERROR_FILE_NOT_FOUND || e == ERROR_PATH_NOT_FOUND)
		return cbc_err(ENOENT);
	if (e == ERROR_ACCESS_DENIED || e == ERROR_SHARING_VIOLATION)
		return cbc_err(EACCES);
	fprintf(stderr, "cbc sys rename %s to %s: Windows error %lu: EIO (5) in its place\n", from, to, (unsigned long)e);
	return -5;
}

#if CTIL_WMEM_NATIVE
/* map in the native memory mode (cbcaot_exe on Windows): 64 KiB-aligned committed pages from a
 * reserved region, matching unix.c's cbc_map */
#define CBC_MAP_ROOM ((uint64_t)1 << 34)
static uint64_t cbc_map_base, cbc_map_next;

uint64_t CTIL_N(cbc_map)(uint64_t n)
{
	uint64_t size = (n + 0xFFFFu) & ~(uint64_t)0xFFFFu, at;
	void *m;

	if (size < n)
		return 0;
	if (cbc_map_base == 0) {
		m = VirtualAlloc(NULL, (SIZE_T)CBC_MAP_ROOM, MEM_RESERVE, PAGE_NOACCESS);
		if (m != NULL) {
			cbc_map_base = (uint64_t)(uintptr_t)m;
			cbc_map_next = cbc_map_base;
		}
	}
	if (cbc_map_base != 0 && size <= cbc_map_base + CBC_MAP_ROOM - cbc_map_next) {
		at = cbc_map_next;
		if (VirtualAlloc((void *)(uintptr_t)at, (SIZE_T)size, MEM_COMMIT, PAGE_READWRITE) == NULL)
			return 0;
		cbc_map_next += size;
		return at;
	}
	m = VirtualAlloc(NULL, (SIZE_T)size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
	return m == NULL ? 0 : (uint64_t)(uintptr_t)m;
}
#endif

int64_t CTIL_N(host_cbc_sys)(uint32_t k, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4,
                             uint64_t a5)
{
	static uint8_t buf[65536];
	char p0[4096], p1[4096];
	uint8_t *p;
	uint32_t m;
	int n, flags;
	int64_t off;

	(void)a3;
	(void)a4;
	(void)a5;
	switch (k) {
	case 1: /* read */
		m = CTIL_N(cbc_span)(a1, a2, &p);
		n = _read((int)a0, buf, m < sizeof buf ? m : (unsigned)sizeof buf);
		if (n < 0)
			return cbc_err(errno);
		memcpy(p, buf, (size_t)n);
		return n;
	case 2: /* write: what the resolute's own streams hold on fd 1 and 2 first, in order */
		if (a0 == 1)
			fflush(stdout);
		else if (a0 == 2)
			fflush(stderr);
		m = CTIL_N(cbc_span)(a1, a2, &p);
		if (m > sizeof buf)
			m = (uint32_t)sizeof buf;
		memcpy(buf, p, m);
		n = _write((int)a0, buf, m);
		return n < 0 ? cbc_err(errno) : n;
	case 3: /* open: the bitcode's flags are Linux's; binary, as unix's files are */
		if (!CTIL_N(cbc_open_flags_ok)(a1))
			return cbc_err(EINVAL);
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		flags = (a1 & 3) == 0 ? _O_RDONLY : (a1 & 3) == 1 ? _O_WRONLY : _O_RDWR;
		flags |= (a1 & 0x40 ? _O_CREAT : 0) | (a1 & 0x200 ? _O_TRUNC : 0) | (a1 & 0x400 ? _O_APPEND : 0);
		n = win32_open_crt(p0, flags | _O_BINARY | _O_NOINHERIT, (a2 & 0200) ? _S_IREAD | _S_IWRITE : _S_IREAD);
		return n < 0 ? cbc_err(errno) : n;
	case 4: /* close */
		return _close((int)a0) < 0 ? cbc_err(errno) : 0;
	case 5: /* seek */
		if (a2 > 2)
			return cbc_err(EINVAL);
		off = _lseeki64((int)a0, (int64_t)a1, a2 == 0 ? SEEK_SET : a2 == 1 ? SEEK_CUR : SEEK_END);
		return off < 0 ? cbc_err(errno) : off;
	case 6: /* unlink */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0))
			return cbc_err(ENAMETOOLONG);
		return win32_unlink(p0) < 0 ? cbc_err(errno) : 0;
	case 7: /* rename */
		if (!CTIL_N(cbc_path)(a0, p0, sizeof p0) || !CTIL_N(cbc_path)(a1, p1, sizeof p1))
			return cbc_err(ENAMETOOLONG);
		return cbc_rename(p0, p1);
	case 8: { /* clock: two 64-bit words, seconds then nanoseconds; 0 the real time, 1 monotonic */
		uint64_t ns = a0 == 0 ? epoch_usec() * 1000u : mono_ns();
		uint64_t two[2] = {ns / 1000000000u, ns % 1000000000u};

		if (CTIL_N(mem_room)((uint32_t)a1) < 16)
			return cbc_err(EFAULT);
		CTIL_N(mem_copy_to)((uint32_t)a1, (const uint8_t *)two, 16);
		return 0;
	}
	case 9: /* getpid */
		return (int64_t)GetCurrentProcessId();
	case 10: { /* map */
		uint64_t at = CTIL_N(cbc_map)(a0);

		return at ? (int64_t)at : cbc_err(ENOMEM);
	}
	case 11: /* unmap: map never gives the pages again, so they stay as they are */
		return 0;
	case 12: /* arg: the command line's argument a0 after the kit's name (host_arg's) */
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
	fprintf(stderr, "cbc sys %" PRIu32 ": no such call (src/isa/cbc/sys.lisp: 1 to 13 reach the host, 0 ends "
	    "the program in the bitcode): -ENOSYS\n", k);
	return -38;
}

int64_t CTIL_N(host_cbc_hcall)(uint32_t k)
{
	fprintf(stderr, "cbc hcall %" PRIu32 ": this machine calls no host function (an ahead-of-time object does): "
	    "-ENOSYS\n", k);
	return -38;
}

/* ---- guest file system (src/sys/ps3/lv2) ---- */

enum {
	FS_ENOENT = -1,
	FS_EEXIST = -2,
	FS_EISDIR = -3,
	FS_EBADF = -4,
	FS_EIO = -5,
	FS_EMFILE = -6,
	FS_EINVAL = -7,
	FS_ENOTDIR = -8,
	FS_ENOTEMPTY = -9
};

static int fs_error(int e)
{
	switch (e) {
	case ENOENT: return FS_ENOENT;
	case EEXIST: return FS_EEXIST;
	case EISDIR: return FS_EISDIR;
	case EBADF: return FS_EBADF;
	case EMFILE:
	case ENFILE: return FS_EMFILE;
	case EINVAL: return FS_EINVAL;
	case ENOTDIR: return FS_ENOTDIR;
	case ENOTEMPTY: return FS_ENOTEMPTY;
	default: return FS_EIO;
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
		static const char *const mounts[] = {"/dev_hdd0", "/dev_hdd1", "/dev_usb000", "/dev_bdvd", "/app_home"};
		unsigned i;
		made = 1;
		win32_mkdir(root);
		for (i = 0; i < sizeof mounts / sizeof *mounts; i++) {
			snprintf(p, sizeof p, "%s%s", root, mounts[i]);
			win32_mkdir(p);
		}
	}
	return root;
}

/* the file system root held until the process ends, ALONE or beside others -> 0, or -1 when another run's hold excludes
   it: ROOT/run.lock open, shared with nobody or with all (unix locks the directory itself; here a directory's open
   without sharing would stop its listing). The system closes it however the run ends */
int32_t CTIL_N(host_fs_root_hold)(uint32_t alone)
{
	const char *root = CTIL_N(setting)("FS_ROOT");
	char p[4096];
	if (root && *root)
		win32_mkdir(root);
	else
		root = CTIL_NAME "-fs";
	snprintf(p, sizeof p, "%s/run.lock", root);
	if (win32_create_file(p, GENERIC_READ, alone ? 0 : FILE_SHARE_READ, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL)
	    != INVALID_HANDLE_VALUE)
		return 0;
	if (GetLastError() == ERROR_SHARING_VIOLATION)
		return -1;
	if (GetLastError() != ERROR_PATH_NOT_FOUND)     /* no root yet: nobody on it */
		fprintf(stderr, CTIL_NAME ": fs: %s cannot be opened (error %lu): another run on the root is not noticed\n", p,
			(unsigned long)GetLastError());
	return 0;
}

static void fs_flash_said(const char *flash, const char *dir)
{
	static int said;
	struct _stat64 st;
	int dump;
	if (said)
		return;
	said = 1;
	dump = !win32_stat(dir, &st) && ((st.st_mode & _S_IFMT) == _S_IFDIR);
	if (flash && *flash)
		fprintf(stderr, CTIL_NAME ": --flash %s: %s\n", flash,
			dump ? "/dev_flash is this firmware dump, read-only"
			     : "not a directory, so /dev_flash has no firmware dump: only the HLE's own files of it open");
	else
		fprintf(stderr, CTIL_NAME ": /dev_flash: --flash is not given, so its default "
			"FS-ROOT/dev_flash, %s, is in effect: %s\n",
			dir,
			dump ? "a firmware dump, read-only"
			     : "not a directory, so no firmware dump: only the HLE's own files of it open");
}

static char *fs_host_path(const char *g, char *buf, size_t size)
{
	const char *bdvd = CTIL_N(setting)("BDVD"), *home = CTIL_N(setting)("APP_HOME");
	int n;
	if (bdvd && *bdvd && !strncmp(g, "/dev_bdvd", 9) && (g[9] == 0 || g[9] == '/'))
		n = snprintf(buf, size, "%s%s", bdvd, g + 9);
	else if (home && *home && !strncmp(g, "/app_home", 9) && (g[9] == 0 || g[9] == '/'))
		n = snprintf(buf, size, "%s%s", home, g + 9);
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

static char *fs_path(uint32_t ea, uint32_t len, char *buf, size_t size)
{
	char g[1024];
	return guest_string(ea, len, g, sizeof g) ? fs_host_path(g, buf, size) : NULL;
}

#define FS_MAX 64
static int fs_fd[FS_MAX];
static int fs_fd_used[FS_MAX];
static uint32_t fs_fd_flags[FS_MAX];
static char *fs_fd_path[FS_MAX];
static char *fs_fd_guest[FS_MAX];

static int fs_handle(uint32_t h)
{
	return h < FS_MAX && fs_fd_used[h] ? fs_fd[h] : -1;
}

__attribute__((weak)) void CTIL_N(fs_clock)(void)
{
}

static int64_t fs_guest_seconds = -1;

void CTIL_N(host_fs_guest_time)(int64_t seconds)
{
	fs_guest_seconds = seconds;
}

static int fs_guest_filetime(FILETIME *ft)
{
	ULARGE_INTEGER ui;
	fs_guest_seconds = -1;
	CTIL_N(fs_clock)();
	if (fs_guest_seconds < 0)
		return 0;
	ui.QuadPart = (uint64_t)fs_guest_seconds * UINT64_C(10000000) + UINT64_C(116444736000000000);
	ft->dwLowDateTime = ui.LowPart;
	ft->dwHighDateTime = ui.HighPart;
	return 1;
}

static void fs_stamp_fd(int fd)
{
	FILETIME ft;
	HANDLE h;
	if (fs_guest_filetime(&ft)) {
		h = (HANDLE)_get_osfhandle(fd);
		if (h != INVALID_HANDLE_VALUE)
			SetFileTime(h, NULL, &ft, &ft);
	}
}

static void fs_stamp_path(const char *p)
{
	FILETIME ft;
	HANDLE h;
	if (fs_guest_filetime(&ft)) {
		h = win32_create_file(p, FILE_WRITE_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING,
				      FILE_FLAG_BACKUP_SEMANTICS, NULL);
		if (h != INVALID_HANDLE_VALUE) {
			SetFileTime(h, NULL, &ft, &ft);
			CloseHandle(h);
		}
	}
}

static void fs_stamp_parent(const char *p)
{
	char d[4096];
	char *slash;
	size_t n = strlen(p);
	if (n >= sizeof d)
		return;
	memcpy(d, p, n + 1);
	slash = strrchr(d, '/');
	if (!slash)
		slash = strrchr(d, '\\');
	if (!slash || slash == d)
		return;
	*slash = 0;
	fs_stamp_path(d);
}

static int fs_open_fd(const char *p, int of)
{
	DWORD access = 0, disp = OPEN_EXISTING;
	HANDLE fh;
	int fd;
	switch (of & (_O_RDONLY | _O_WRONLY | _O_RDWR)) {
	case _O_RDONLY: access = GENERIC_READ; break;
	case _O_WRONLY: access = GENERIC_WRITE; break;
	default: access = GENERIC_READ | GENERIC_WRITE; break;
	}
	if ((of & (_O_CREAT | _O_EXCL)) == (_O_CREAT | _O_EXCL))
		disp = CREATE_NEW;
	else if ((of & (_O_CREAT | _O_TRUNC)) == (_O_CREAT | _O_TRUNC))
		disp = CREATE_ALWAYS;
	else if (of & _O_CREAT)
		disp = OPEN_ALWAYS;
	else if (of & _O_TRUNC)
		disp = TRUNCATE_EXISTING;
	/* share delete so remove()/unlink() works while the guest holds an open handle */
	fh = win32_create_file(p, access, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, disp,
			       FILE_ATTRIBUTE_NORMAL, NULL);
	if (fh == INVALID_HANDLE_VALUE) {
		switch (GetLastError()) {
		case ERROR_FILE_NOT_FOUND:
		case ERROR_PATH_NOT_FOUND: errno = ENOENT; break;
		case ERROR_FILE_EXISTS:
		case ERROR_ALREADY_EXISTS: errno = EEXIST; break;
		case ERROR_TOO_MANY_OPEN_FILES: errno = EMFILE; break;
		default: errno = EACCES; break;
		}
		return -1;
	}
	fd = _open_osfhandle((intptr_t)fh, of);
	if (fd < 0) {
		CloseHandle(fh);
		return -1;
	}
	return fd;
}

int32_t CTIL_N(host_fs_open)(uint32_t path, uint32_t len, uint32_t flags)
{
	char g[1024], p[4096];
	struct _stat64 st;
	int h, fd, of = _O_BINARY;
	if (!guest_string(path, len, g, sizeof g) || !fs_host_path(g, p, sizeof p))
		return FS_EINVAL;
	for (h = 0; h < FS_MAX && fs_fd_used[h]; h++)
		;
	if (h == FS_MAX)
		return FS_EMFILE;
	switch (flags & 3u) {
	case 0: of |= _O_RDONLY; break;
	case 1: of |= _O_WRONLY; break;
	default: of |= _O_RDWR; break;
	}
	if (flags & 0100u)
		of |= _O_CREAT;
	if (flags & 0200u)
		of |= _O_EXCL;
	if (flags & 01000u)
		of |= _O_TRUNC;
	if (flags & 02000u)
		of |= _O_APPEND;
	{
		int existed = win32_stat(p, &st) == 0;
		if (existed && ((st.st_mode & _S_IFMT) == _S_IFDIR))
			return FS_EISDIR;
		fd = fs_open_fd(p, of);
		if (fd < 0)
			return fs_error(errno);
		if (!existed)
			fs_stamp_parent(p);
		if (of & (_O_CREAT | _O_TRUNC))
			dir_cache_bump();
		if (!existed || (of & _O_TRUNC))
			fs_stamp_fd(fd);
	}
	fs_fd[h] = fd;
	fs_fd_used[h] = 1;
	fs_fd_flags[h] = flags;
	free(fs_fd_path[h]);
	fs_fd_path[h] = win32_strdup(p);
	free(fs_fd_guest[h]);
	fs_fd_guest[h] = win32_strdup(g);
	return h;
}

int32_t CTIL_N(host_fs_close)(uint32_t h)
{
	int fd = fs_handle(h);
	if (fd < 0)
		return FS_EBADF;
	fs_fd_used[h] = 0;
	/* (a network folder or a quota may say only here that the bytes had no room) */
	return _close(fd) == 0 ? 0 : fs_error(errno);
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
		uint64_t rem = n - done;
		unsigned int step = rem > UINT32_C(0x40000000) ? 0x40000000u : (unsigned int)rem;
		uint8_t *dst;
		int k;
#if CTIL_SOFT_ALIAS
		if (__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE) != NULL) {
			unsigned int page_rem = 4096u - (at & 4095u);
			if (step > page_rem)
				step = page_rem;
			dst = CTIL_N(mem_at)(at);
		} else
#endif
			dst = mem_run(at, &step);
		if (!dst)
			return done ? (int64_t)done : FS_EIO;
		mem_ensure_committed(dst, step);
		k = _read(fd, dst, step);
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
		uint64_t rem = n - done;
		unsigned int step = rem > UINT32_C(0x40000000) ? 0x40000000u : (unsigned int)rem;
		const uint8_t *src;
		int k;
#if CTIL_SOFT_ALIAS
		if (__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE) != NULL) {
			unsigned int page_rem = 4096u - (at & 4095u);
			if (step > page_rem)
				step = page_rem;
			src = CTIL_N(mem_at)(at);
		} else
#endif
			src = (const uint8_t *)mem_run(at, &step);
		if (!src)
			return done ? (int64_t)done : FS_EIO;
		mem_ensure_committed(src, step);
		k = _write(fd, src, step);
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
	__int64 r;
	if (fd < 0)
		return FS_EBADF;
	r = _lseeki64(fd, off, whence == 0 ? SEEK_SET : whence == 1 ? SEEK_CUR : SEEK_END);
	return r < 0 ? FS_EINVAL : (int64_t)r;
}

int64_t CTIL_N(host_fs_size)(uint32_t h)
{
	int fd = fs_handle(h);
	struct _stat64 st;
	if (fd < 0)
		return FS_EBADF;
	return _fstat64(fd, &st) == 0 ? (int64_t)st.st_size : FS_EIO;
}

int64_t CTIL_N(host_fs_stat)(uint32_t path, uint32_t len)
{
	char p[4096];
	struct _stat64 st;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	if (win32_stat(p, &st) != 0)
		return fs_error(errno);
	return ((st.st_mode & _S_IFMT) == _S_IFDIR) ? FS_EISDIR : (int64_t)st.st_size;
}

int32_t CTIL_N(host_fs_mkdir)(uint32_t path, uint32_t len)
{
	char p[4096];
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	if (win32_mkdir(p) != 0)
		return fs_error(errno);
	fs_stamp_path(p);
	fs_stamp_parent(p);
	dir_cache_bump();
	return 0;
}

int32_t CTIL_N(host_fs_unlink)(uint32_t path, uint32_t len)
{
	char p[4096];
	struct _stat64 st;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	if (win32_stat(p, &st) != 0)
		return fs_error(errno);
	if ((st.st_mode & _S_IFMT) == _S_IFDIR)
		return FS_EISDIR;
	if (win32_unlink(p) != 0)
		return fs_error(errno);
	fs_stamp_parent(p);
	dir_cache_bump();
	return 0;
}

int32_t CTIL_N(host_fs_rmdir)(uint32_t path, uint32_t len)
{
	char p[4096];
	struct _stat64 st;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	if (win32_stat(p, &st) != 0)
		return fs_error(errno);
	if ((st.st_mode & _S_IFMT) != _S_IFDIR)
		return FS_ENOTDIR;
	if (win32_rmdir(p) != 0)
		return errno == EEXIST ? FS_ENOTEMPTY : fs_error(errno);
	fs_stamp_parent(p);
	dir_cache_bump();
	return 0;
}

int32_t CTIL_N(host_fs_rename)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	char f[4096], t[4096];
	if (!fs_path(from, flen, f, sizeof f) || !fs_path(to, tlen, t, sizeof t))
		return FS_EINVAL;
	if (win32_rename(f, t) == 0) {
		fs_stamp_parent(f);
		fs_stamp_parent(t);
		dir_cache_bump();
		return 0;
	}
	return errno == EEXIST ? FS_ENOTEMPTY : fs_error(errno);
}

/* a save's new file FROM over the save TO (src/lib/savefile.lisp): _wrename refuses a file that is there */
int32_t CTIL_N(host_fs_replace)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	char f[4096], t[4096];
	DWORD attr;
	if (!fs_path(from, flen, f, sizeof f) || !fs_path(to, tlen, t, sizeof t))
		return FS_EINVAL;
	/* a save that is read-only stays: MoveFileEx's page does not say that it refuses one */
	attr = win32_get_file_attributes(t);
	if (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_READONLY))
		return FS_EIO;
	if (!win32_move_file_ex(f, t, MOVEFILE_REPLACE_EXISTING))
		return FS_EIO;
	fs_stamp_parent(f);
	dir_cache_bump();
	return 0;
}

static int dir_win32_stamp(const char *p, uint64_t *sec, uint64_t *nsec)
{
	WIN32_FILE_ATTRIBUTE_DATA fad;
	struct _stat64 st;
	if (!win32_get_file_attributes_ex(p, GetFileExInfoStandard, &fad)) {
		if (win32_stat(p, &st) != 0)
			return fs_error(errno);
		return FS_ENOENT;
	}
	if (fad.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		if (win32_stat(p, &st) != 0)
			return fs_error(errno);
		if ((st.st_mode & _S_IFMT) != _S_IFDIR)
			return FS_ENOTDIR;
	} else if ((fad.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
		return FS_ENOTDIR;
	}
	*sec = ((uint64_t)fad.ftLastWriteTime.dwHighDateTime << 32) | fad.ftLastWriteTime.dwLowDateTime;
	*nsec = 0u;
	return 0;
}

static int dir_scan(const char *p, size_t plen, struct dir_cache_build *b)
{
	char pat[4096], q[4096], fname[1024];
	const char *sep;
	int pn;
	WIN32_FIND_DATAW fd;
	HANDLE h;
	sep = (plen > 0u && (p[plen - 1u] == '/' || p[plen - 1u] == '\\')) ? "" : "/";
	pn = snprintf(pat, sizeof pat, "%s%s*", p, sep);
	if (pn < 0 || (size_t)pn >= sizeof pat)
		return FS_EINVAL;
	h = win32_find_first(pat, &fd);
	if (h == INVALID_HANDLE_VALUE)
		return GetLastError() == ERROR_FILE_NOT_FOUND ? FS_ENOENT : FS_EIO;
	do {
		int is_dir, has_size = 0, fn;
		uint64_t fsize = 0u;
		size_t flen;
		fn = WideCharToMultiByte(CP_UTF8, 0, fd.cFileName, -1, fname, sizeof fname, NULL, NULL);
		if (fn <= 0) {
			FindClose(h);
			dir_cache_build_free(b);
			return FS_EIO;
		}
		if (!strcmp(fname, ".") || !strcmp(fname, ".."))
			continue;
		if (fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
			struct _stat64 est;
			int m = snprintf(q, sizeof q, "%s%s%s", p, sep, fname);
			if (m >= 0 && (size_t)m < sizeof q && win32_stat(q, &est) == 0) {
				is_dir = (est.st_mode & _S_IFMT) == _S_IFDIR;
				if (!is_dir && est.st_size >= 0) {
					has_size = 1;
					fsize = (uint64_t)est.st_size;
				}
			} else {
				is_dir = 0;
			}
		} else {
			is_dir = (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
			if (!is_dir) {
				uint64_t sz = ((uint64_t)fd.nFileSizeHigh << 32) | (uint64_t)fd.nFileSizeLow;
				if (sz <= (uint64_t)INT64_MAX) {
					has_size = 1;
					fsize = sz;
				}
			}
		}
		flen = (size_t)(fn - 1);
		if (!dir_cache_push(b, fname, flen, is_dir, has_size, fsize)) {
			FindClose(h);
			dir_cache_build_free(b);
			return FS_EIO;
		}
	} while (FindNextFileW(h, &fd));
	FindClose(h);
	dir_cache_sort(b->entries, b->count, b->arena);
	return 0;
}

static int32_t dir_entry(const char *p, uint32_t index, uint32_t name, uint32_t max)
{
	char sbuf[4096];
	char *hbuf = NULL;
	size_t plen = strlen(p), out_k = 0u;
	uint64_t stamp_sec = 0u, stamp_nsec = 0u, gen_snap = 0u;
	int32_t r = FS_ENOENT;
	int rc;
	struct dir_cache_build b = {0};
	rc = dir_win32_stamp(p, &stamp_sec, &stamp_nsec);
	if (rc != 0)
		return rc;
	if (dir_cache_lookup(p, plen, stamp_sec, stamp_nsec, index, max, sbuf, sizeof sbuf, &hbuf, &out_k, &r,
			     &gen_snap)) {
		if (out_k > 0u)
			memcpy(CTIL_N(mem_at)((uint32_t)(name + out_k - 1u)) - (out_k - 1u), hbuf ? hbuf : sbuf, out_k);
		free(hbuf);
		return r;
	}
	rc = dir_scan(p, plen, &b);
	if (rc != 0)
		return rc;
	r = dir_cache_store(p, plen, gen_snap, stamp_sec, stamp_nsec, &b, index, max, sbuf, sizeof sbuf, &hbuf,
			    &out_k);
	if (out_k > 0u)
		memcpy(CTIL_N(mem_at)((uint32_t)(name + out_k - 1u)) - (out_k - 1u), hbuf ? hbuf : sbuf, out_k);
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
	int32_t r = DIR_CACHE_ENOENT;
	int rc, is_dir = 0, has_size = 0;
	struct _stat64 st;
	struct dir_cache_build b = {0};
	rc = dir_win32_stamp(p, &stamp_sec, &stamp_nsec);
	if (rc != 0)
		return rc;
	if (!dir_cache_lookup_size(p, plen, stamp_sec, stamp_nsec, index, &is_dir, &has_size, &fsize, sbuf, sizeof sbuf,
				   &hbuf, &out_k, &r, &gen_snap)) {
		rc = dir_scan(p, plen, &b);
		if (rc != 0)
			return rc;
		r = dir_cache_store_size(p, plen, gen_snap, stamp_sec, stamp_nsec, &b, index, &is_dir, &has_size,
					 &fsize, sbuf, sizeof sbuf, &hbuf, &out_k);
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
	sep = (plen > 0u && (p[plen - 1u] == '/' || p[plen - 1u] == '\\')) ? "" : "/";
	nm = hbuf ? hbuf : sbuf;
	if (out_k >= sizeof q || snprintf(q, sizeof q, "%s%s%.*s", p, sep, (int)out_k, nm) >= (int)sizeof q) {
		free(hbuf);
		return FS_EINVAL;
	}
	free(hbuf);
	if (win32_stat(q, &st) != 0)
		return fs_error(errno);
	if ((st.st_mode & _S_IFMT) == _S_IFDIR)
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

int64_t CTIL_N(host_fs_mtime)(uint32_t path, uint32_t len)
{
	char p[4096];
	struct _stat64 st;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	return win32_stat(p, &st) == 0 ? (int64_t)st.st_mtime : fs_error(errno);
}

#ifndef CTIL_HOST_BODY_HOST_FS_NAME_MAX
uint32_t CTIL_N(host_fs_name_max)(void)
{
	return 255u;
}
#endif

int32_t CTIL_N(host_fs_ftruncate)(uint32_t h, uint64_t size)
{
	int fd = fs_handle(h);
	if (fd < 0 || (fs_fd_flags[h] & 3u) == 0)
		return FS_EBADF;
	if (_chsize_s(fd, (__int64)size) != 0)
		return fs_error(errno);
	fs_stamp_fd(fd);
	dir_cache_bump();
	return 0;
}

/* ---- PS3 loader & LV2 interfaces ---- */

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

static int read_key_file(const char *path, char *hex)
{
	FILE *f = win32_fopen(path, "rb");
	size_t k;
	if (!f)
		return -1;
	k = fread(hex, 1, 32, f);
	fclose(f);
	hex[k] = 0;
	return k == 32 ? 0 : -1;
}

int32_t CTIL_N(host_disc_key)(uint32_t ea)
{
	const char *k = CTIL_N(setting)("DISC_KEY"), *dir = CTIL_N(setting)("KEYS_DIR");
	char hex[33], path[8192], image[4096], *base, *bslash, *dot;
	int n;
	if (k && *k)
		return put_hex_key(k, ea) == 0 || (read_key_file(k, hex) == 0 && put_hex_key(hex, ea) == 0) ? 0 : -1;
	if (!last_opened[0])
		return -1;
	snprintf(image, sizeof image, "%s", last_opened);
	base = strrchr(image, '/');
	bslash = strrchr(image, '\\');
	if (!base || (bslash && bslash > base))
		base = bslash;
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
	if (n < 0 || (size_t)n >= sizeof path)
		return -1;
	return read_key_file(path, hex) == 0 && put_hex_key(hex, ea) == 0 ? 0 : -1;
}

int32_t CTIL_N(host_npdrm_license)(uint32_t cid, uint32_t ea)
{
	const char *dir = CTIL_N(setting)("RAP_DIR");
	char id[49], path[4096];
	if (dir && guest_string(cid, 48, id, sizeof id)) {
		FILE *f;
		snprintf(path, sizeof path, "%s/%s.rap", dir, id);
		f = win32_fopen(path, "rb");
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

static int win32_abs_path(const char *p)
{
	if (!p || !*p)
		return 0;
	if (p[0] == '/' || p[0] == '\\')
		return 1;
	return ctil_is_alpha((unsigned char)p[0]) &&
	       p[1] == ':' && (p[2] == '/' || p[2] == '\\');
}

static int32_t win32_copy_if_file(const char *path, size_t cap, int n, uint32_t ea, uint32_t max)
{
	DWORD attr;
	/* a path cut short would name another file */
	if (n < 0 || (size_t)n >= cap || (uint32_t)n > max)
		return -1;
	attr = win32_get_file_attributes(path);
	if (attr == INVALID_FILE_ATTRIBUTES || (attr & FILE_ATTRIBUTE_DIRECTORY))
		return -1;
	guest_put_host_bytes(ea, path, (uint32_t)n);
	return n;
}

/* where ScarletNX reads the Switch's keys files on Windows ([SCARLETNX] common.c snx_user_data_dir,
 * setup.c keys_home): its data folder ($XDG_DATA_HOME/scarletnx when set and absolute, else
 * %APPDATA%\scarletnx, else ~/.local/share/scarletnx), then ~/.switch (%USERPROFILE%\.switch when
 * $HOME is unset). WHICH 0 is prod.keys, 1 title.keys -> the length of the first path that is a
 * regular file, written at EA (at most MAX bytes), or -1 (src/os/horizon/loader/keys.lisp) */
int32_t CTIL_N(host_nx_keys_path)(uint32_t which, uint32_t ea, uint32_t max)
{
	const char *name = which == 0 ? "prod.keys" : "title.keys";
	const char *xdg = getenv("XDG_DATA_HOME");
	const char *appdata = getenv("APPDATA");
	const char *home = getenv("HOME");
	char path[4096];
	int k;
	if (!home || !*home)
		home = getenv("USERPROFILE");
	for (k = 0; k < 2; k++) {
		int n = -1;
		int32_t r;
		if (k == 1) {
			if (home && *home)
				n = snprintf(path, sizeof path, "%s\\.switch\\%s", home, name);
		} else if (win32_abs_path(xdg)) {
			n = snprintf(path, sizeof path, "%s\\scarletnx\\%s", xdg, name);
		} else if (appdata && *appdata) {
			n = snprintf(path, sizeof path, "%s\\scarletnx\\%s", appdata, name);
		} else if (home && *home) {
			n = snprintf(path, sizeof path, "%s\\.local\\share\\scarletnx\\%s", home, name);
		}
		r = win32_copy_if_file(path, sizeof path, n, ea, max);
		if (r >= 0)
			return r;
	}
	return -1;
}

/* where ScarletNX reads the 3DS keys: ~/.3ds/aes_keys.txt (%USERPROFILE% when $HOME is unset),
 * as the Switch's are in ~/.switch -> length written at EA (at most MAX bytes), or -1
 * (src/sys/ctr/loader/crypt.lisp) */
int32_t CTIL_N(host_ctr_keys_path)(uint32_t ea, uint32_t max)
{
	const char *home = getenv("HOME");
	char path[4096];
	if (!home || !*home)
		home = getenv("USERPROFILE");
	if (!home || !*home)
		return -1;
	return win32_copy_if_file(path, sizeof path,
				  snprintf(path, sizeof path, "%s\\.3ds\\aes_keys.txt", home), ea, max);
}

/* the text a console's on-screen keyboard answers in the player's place, --swkbd-text:
 * its bytes (UTF-8, as given) at EA, MAX at most -> how many it has, more than MAX when it is
 * longer, or -1 when it is not set (src/lib/swkbd.lisp) */
int32_t CTIL_N(host_swkbd_text)(uint32_t ea, uint32_t max)
{
	const char *t = CTIL_N(setting)("SWKBD_TEXT");
	size_t n;
	if (!t)
		return -1;
	n = strlen(t);
	if (n > 0x7FFFFFFFu)
		n = 0x7FFFFFFFu;
	guest_put_host_bytes(ea, t, (uint32_t)(n < max ? n : max));
	return (int32_t)n;
}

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
	for (i = 0; i < len; i++)
		putc((int)ctil_guest_to_host_byte(*CTIL_N(mem_at)((uint32_t)(ea + i))), tty ? tty : stdout);
	if (tty)
		fflush(tty);
	return len;
}

void CTIL_N(host_process_exit)(int32_t status)
{
	printf("process exit %" PRId32 "\n", status);
	fflush(stdout);
}

/* ---- the PS1 GPU's words (--gpu-record) and the Game Boy's link port (--serial), as unix.c ---- */

/* --gpu-record FILE: every GPU port word as a Lisp form (w PORT WORD) */
void CTIL_N(host_ps1_gpu_record)(uint32_t port, uint32_t w)
{
	static FILE *out;
	static int state; /* 0 not yet opened, 1 open, 2 off */
	if (state == 0) {
		const char *path = CTIL_N(setting)("PS1_GPU_RECORD");
		out = path && *path ? setting_file("PS1_GPU_RECORD", path, "w", "the GPU's words are not recorded") : NULL;
		state = out ? 1 : 2;
	}
	if (state == 1) {
		fprintf(out, "(w %u %u)\n", (unsigned)port, (unsigned)w);
		if (port == 2)
			fflush(out);
	}
}

/* --serial FILE (the Game Boy's): each byte its link port sends */
void CTIL_N(host_gb_serial_out)(uint32_t b)
{
	static FILE *out;
	static int state; /* 0 not yet opened, 1 open, 2 off */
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

/* ---- the N64's RDP lists recorded (src/sys/n64: --rdp-record, --rdp-frames), as unix.c records them ---- */

static FILE *rdp_record;
static int rdp_record_state; /* 0 not yet opened, 1 open, 2 off */
static uint32_t rdp_record_from, rdp_record_to;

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

/* ---- RSX program dumps ---- */

static FILE *dump_file;
static unsigned dump_words, dump_count[4];

int32_t CTIL_N(host_rsx_dump_open)(uint32_t kind, uint64_t id)
{
	const char *dir = CTIL_N(setting)("RSX_DUMP");
	char path[4096];
	if (!dir || !*dir)
		return -1;
	if (kind == 2 || kind > 3)
		return 0;
	win32_mkdir(dir);
	snprintf(path, sizeof path, "%s/%s-%04u.txt", dir, kind == 3 ? "tx" : kind ? "fp" : "vp", dump_count[kind]++);
	dump_file = win32_fopen(path, "w");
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

/* ---- the abstract HID state, its back end, a pad script over it (tools/ctil/resolute/hid) ---- */

/* the platform's monotonic clock for the abstract HID state (hid.h) */
uint64_t CTIL_N(hid_clock_ns)(void)
{
	return mono_ns();
}

#define CTIL_HID_SCRIPT
#include "../hid/hid.c"

/* ---- pad, control, audio, save state ---- */

#ifdef CTIL_HAVE_HOST_VAR_CONTROL_ARG
#define control_arg CTIL_N(control_arg)
#else
static uint64_t control_arg;
#endif
static char control_path[4096];

uint32_t CTIL_N(host_control_wait)(uint64_t frame, uint32_t usec)
{
	HANDLE h = GetStdHandle(STD_INPUT_HANDLE);
	(void)frame;
	fflush(stdout);
	if (h == INVALID_HANDLE_VALUE || h == NULL)
		return 0;
	return WaitForSingleObject(h, (DWORD)(usec / 1000u)) == WAIT_OBJECT_0 ? 1u : 0u;
}

#ifndef CTIL_HOST_BODY_HOST_HAND_CLOSE
uint8_t CTIL_N(host_hand_close)(void)
{
	return 0;
}
#endif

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
	/* a pad or key command onto the script's layer (hid.c), logged as unix.c logs it */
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


#define AUDIO_MAX_QUEUED_MS 240u

static float audio_mix[256][2];
static FILE *audio_out;
static int audio_sdl;
static int audio_opened;

static void audio_open(void)
{
	static int said;
	const char *path = CTIL_N(setting)("AUDIO_OUT");
	int none = setting_word("AUDIO", CTIL_N(setting)("AUDIO"), "none", &said, "the audio plays");
	audio_opened = 1;
	if (path && *path) {
		audio_out = setting_file("AUDIO_OUT", path, "wb", "the audio is neither written nor played");
		return;
	}
#ifdef CTIL_AUDIO_ASIO
	/* the build's audio host is ASIO's, which plays the audio state's ring; the f32 blocks of the machines not on
	   the state yet are not sent to it */
	if (!none)
		fprintf(stderr, CTIL_NAME ": audio: this machine gives f32 blocks, which the ASIO host does not play (only "
			"the audio state's ring): no audio\n");
#elif defined(CTIL_AUDIO_SDL3)
	if (!none) {
		static int said_queue;
		int adaptive = setting_word("AUDIO_QUEUE", CTIL_N(setting)("AUDIO_QUEUE"), "adaptive", &said_queue,
					    "the queue stays as deep as it filled while the device opened");
		audio_sdl = CTIL_N(sdl3_audio_open)(adaptive) == 0;
	}
#else
	(void)none;
#endif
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
	if (!audio_out && !audio_sdl)
		return;
	memcpy(&lv, &level, sizeof lv);
	for (i = 0; i < 256; i++) {
		uint32_t s = ea + i * channels * 4;
		float l = audio_sample(s), r = channels > 1 ? audio_sample(s + 4) : l;
		if (channels >= 6) {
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
	int i, c;
	(void)counter;
	if (!audio_out && !audio_sdl)
		return;
	for (i = 0; i < 256; i++)
		for (c = 0; c < 2; c++) {
			float x = audio_mix[i][c] * 32767.0f;
			long v = x > 32767.0f ? 32767 : x < -32768.0f ? -32768 : (long)x;
			out[4 * i + 2 * c] = (unsigned char)(v & 0xFF);
			out[4 * i + 2 * c + 1] = (unsigned char)((v >> 8) & 0xFF);
			audio_mix[i][c] = 0;
		}
	if (audio_out) {
		fwrite(out, 1, sizeof out, audio_out);
		fflush(audio_out);
	}
#ifdef CTIL_AUDIO_SDL3
	if (audio_sdl)
		CTIL_N(sdl3_audio_push)(out, sizeof out, AUDIO_MAX_QUEUED_MS);
#endif
}

#ifndef CTIL_AUDIO_ASIO
/* the audio state's output (src/lib/audout.lisp): a ring at 48 kHz written to --audio-out's file a period at a time (a
 * copy through host_mem_read8: the resolute has no pointer into guest memory); no device */
uint32_t CTIL_N(host_audio_info)(uint32_t what)
{
	return what == 0 ? 48000 : what == 1 ? 2048 : what == 2 ? 256 : what == 3 ? 2 : what == 4 ? 255 : 0;
}

uint32_t CTIL_N(host_audio_open)(uint32_t ea, uint32_t rate)
{
	(void)rate;
	if (!audio_opened)
		audio_open();
	return (audio_out || audio_sdl) ? ea : 0;
}

static uint64_t audio_played;

uint64_t CTIL_N(host_audio_commit)(uint32_t ea, uint32_t frames, uint64_t end)
{
	(void)end;
	unsigned char b[1024];
	uint32_t i, n = frames * 4;
	while ((audio_out || audio_sdl) && n) {
		uint32_t k = n < sizeof b ? n : (uint32_t)sizeof b;
		for (i = 0; i < k; i++)
			b[i] = CTIL_N(host_mem_read8)(ea + i);
		if (audio_out)
			fwrite(b, 1, k, audio_out);
#ifdef CTIL_AUDIO_SDL3
		if (audio_sdl)
			CTIL_N(sdl3_audio_push)(b, k, AUDIO_MAX_QUEUED_MS);
#endif
		ea += k;
		n -= k;
	}
	audio_played += frames;
	return audio_played;
}

uint64_t CTIL_N(host_audio_played)(void) { return audio_played; }
/* no pacing (HOST-AUDIO-INFO 6 is 0): the mixer never asks */
uint64_t CTIL_N(host_audio_wait)(uint64_t frames) { (void)frames; return audio_played; }

#else /* CTIL_AUDIO_ASIO */

/* The audio state's output on an ASIO driver (asio.c; docs/audio.md, "Hosts"): the ring is the driver's double
 * buffers, kept by the host (the switch audio-store): the mixer stores each frame into them (HOST-AUDIO-STORE, win32.h)
 * in the driver's format, and the driver's buffer switches pace the machine (6). The mixer's ring is one period, the
 * buffer size; the driver is --asio-driver's (default: the first registered), at --audio-rate when it takes it
 * (else its own), with buffers of --audio-period frames (else its preferred). */
struct asio_ring CTIL_N(asio_ring);
static struct asio_out aout_asio;
static int aout_asio_state;     /* 0 not opened, 1 open, 2 no output */
static uint64_t aout_asio_shift;        /* the mixer's count of frames less the host's (a state load moves it) */

/* V, the value of the setting SETTING: a number of LO to HI, else 0 (the driver's own) */
static unsigned aout_asio_number(const char *setting, const char *v, unsigned lo, unsigned hi)
{
	char *end;
	unsigned long n;
	if (!v || !*v)
		return 0;
	n = strtoul(v, &end, 10);
	if (*end || n < lo || n > hi) {
		fprintf(stderr, CTIL_NAME ": %s %s: a number of %u to %u is wanted: the driver's own is taken\n",
			CTIL_N(setting_said)(setting), v, lo, hi);
		return 0;
	}
	return (unsigned)n;
}

/* at the exit: what the driver did, said once; the driver stopped and released */
static void aout_asio_say(void)
{
	if (aout_asio.underruns || aout_asio.overloads)
		fprintf(stderr, CTIL_NAME ": audio: the ASIO driver's buffer sounded before its period was complete %llu "
			"times (the machine was slower than the device); it said it was overloaded %ld times\n",
			(unsigned long long)aout_asio.underruns, (long)aout_asio.overloads);
	if (aout_asio.parity)
		fprintf(stderr, CTIL_NAME ": audio: the ASIO driver switched to a half out of turn %ld times\n",
			(long)aout_asio.parity);
	if (aout_asio.stalled)
		fprintf(stderr, CTIL_NAME ": audio: the ASIO driver stopped: %s\n", aout_asio.why);
	asio_close(&aout_asio);
}

static void aout_asio_open(void)
{
	static int said;
	const char *name = CTIL_N(setting)("ASIO_DRIVER"), *out = CTIL_N(setting)("AUDIO_OUT");
	char line[512];
	const char *host = CTIL_N(setting)("AUDIO");
	if (aout_asio_state)
		return;
	aout_asio_state = 2;
	/* --audio: none, or the build's host by its name */
	if (host && !strcmp(host, "none"))
		return;
	if (host && *host && strcmp(host, "asio") && !said) {
		said = 1;
		fprintf(stderr, CTIL_NAME ": %s %s: this build's audio host is asio "
			"(XSPE_AUDIO_HOST): none or asio is wanted: the default is taken\n", CTIL_N(setting_said)("AUDIO"),
			host);
	}
	if (out && *out)
		fprintf(stderr, CTIL_NAME ": %s: the ASIO host plays the audio state's ring and "
			"writes no file\n", CTIL_N(setting_said)("AUDIO_OUT"));
	aout_asio.ring = &CTIL_N(asio_ring);
	if (asio_open(&aout_asio, name,
		      aout_asio_number("AUDIO_RATE", CTIL_N(setting)("AUDIO_RATE"), 8000, 384000),
		      aout_asio_number("AUDIO_PERIOD", CTIL_N(setting)("AUDIO_PERIOD"), 16, 8192)) != 0) {
		fprintf(stderr, CTIL_NAME ": audio: ASIO: %s: no audio\n", aout_asio.why);
		return;
	}
	asio_describe(&aout_asio, line, sizeof line);
	fprintf(stderr, CTIL_NAME ": audio: ASIO granted %s\n", line);
	aout_asio_state = 1;
	atexit(aout_asio_say);
}

/* the driver's messages, taken on the mixer's thread */
static void aout_asio_poll(void)
{
	char line[384];
	asio_poll(&aout_asio, line, sizeof line);
	if (line[0])
		fprintf(stderr, CTIL_NAME ": audio: ASIO: %s\n", line);
}

uint32_t CTIL_N(host_audio_info)(uint32_t what)
{
	aout_asio_open();
	switch (what) {
	case 0: return aout_asio_state == 1 ? (uint32_t)aout_asio.rate : 48000;
	case 1:
	case 2: return aout_asio_state == 1 ? (uint32_t)aout_asio.size : 0;     /* 0: no output */
	case 3: return 2;
	case 4: return 255;
	case 6: return 1;       /* the buffer switches pace the machine */
	default: return 0;
	}
}

uint32_t CTIL_N(host_audio_open)(uint32_t ea, uint32_t rate)
{
	(void)ea;
	(void)rate;     /* the driver's rate is the ring's; the mixer resamples to it */
	aout_asio_open();
	return aout_asio_state == 1;
}

static uint64_t aout_asio_given(void)
{
	return asio_given(&aout_asio) * (uint64_t)aout_asio.size + aout_asio_shift;
}

uint64_t CTIL_N(host_audio_commit)(uint32_t ea, uint32_t frames, uint64_t end)
{
	(void)ea;
	(void)frames;   /* a period: the buffer size */
	asio_commit(&aout_asio);
	aout_asio_shift = end - aout_asio.commits * (uint64_t)aout_asio.size;
	aout_asio_poll();
	return aout_asio_given();
}

uint64_t CTIL_N(host_audio_played)(void)
{
	return aout_asio_given();
}

/* wait until the driver has asked for the period after FRAMES frames: its buffer switch */
uint64_t CTIL_N(host_audio_wait)(uint64_t frames)
{
	uint64_t size = (uint64_t)aout_asio.size, want = (frames - aout_asio_shift + size - 1) / size;
	unsigned ms = (unsigned)(4000.0 * aout_asio.size / aout_asio.rate);
	asio_wait(&aout_asio, want, ms < 1000 ? 1000 : ms);
	aout_asio_poll();
	return aout_asio_given();
}
#endif /* CTIL_AUDIO_ASIO */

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

#define STATE_PAGE 4096u

static int state_put(FILE *f, const void *p, size_t n) { return fwrite(p, 1, n, f) == n ? 0 : -1; }
static int state_get(FILE *f, void *p, size_t n) { return fread(p, 1, n, f) == n ? 0 : -1; }
#include "statefile.h" /* the head, and what is said of a state not loaded */

static volatile LONG sched_live; /* the guest's threads that run on host threads now (host_sched_start) */

extern const struct ctil_state_var CTIL_N(state)[];

static void mem_reset_zero(void)
{
	if (!CTIL_N(mem))
		return;
	if (!mem_has_ph) {
		VirtualFree(CTIL_N(mem), (SIZE_T)CTIL_MEM_SIZE, MEM_DECOMMIT);
		return;
	}
	AcquireSRWLockExclusive(&mem_commit_lock);
	{
		uint64_t off = 0;
		while (off < (uint64_t)CTIL_MEM_SIZE) {
			MEMORY_BASIC_INFORMATION mbi;
			if (!VirtualQuery(CTIL_N(mem) + off, &mbi, sizeof mbi))
				break;
			if (mbi.Type == MEM_MAPPED) {
				p_uvex(mbi.AllocationBase, MEM_PRESERVE_PLACEHOLDER);
				off = (uint64_t)((uintptr_t)mbi.AllocationBase - (uintptr_t)CTIL_N(mem)) + 0x10000u;
			} else if (mbi.Type == MEM_PRIVATE &&
				   (mbi.State == MEM_COMMIT || mbi.AllocationProtect == PAGE_READWRITE)) {
				VirtualFree(mbi.AllocationBase, 0x10000u, MEM_RELEASE | MEM_PRESERVE_PLACEHOLDER);
				off = (uint64_t)((uintptr_t)mbi.AllocationBase - (uintptr_t)CTIL_N(mem)) + 0x10000u;
			} else {
				off = (uint64_t)((uintptr_t)mbi.BaseAddress + mbi.RegionSize -
						 (uintptr_t)CTIL_N(mem));
			}
		}
	}
	ReleaseSRWLockExclusive(&mem_commit_lock);
}

static const char *state_path(void)
{
	const char *p = CTIL_N(setting)("LOAD_STATE");
	return control_path[0] ? control_path : p && *p ? p : NULL;
}

uint8_t CTIL_N(host_state_given)(void)
{
	return state_path() ? 1 : 0;
}

int32_t CTIL_N(host_state_save)(void)
{
	const char *path = state_path();
	const struct ctil_state_var *v;
	uint32_t n, h, end = 0xFFFFFFFFu;
	uint32_t pad_digital = 0, pad_axes = 0x80808080u;
	FILE *f;
	uint64_t clock_ns, off = 0;
	int err = 0;
	if (!path || !CTIL_N(state)[0].name)
		return -1;
	if (state_threads_refused((int)InterlockedCompareExchange(&sched_live, 0, 0), "saved"))
		return -4;
	if (CTIL_N(wmem)) {
		/* the unix resolute saves the wide space's pages (its "WIDE" section); this one does not yet */
		fprintf(stderr, "state: this run has a wide space, which a state on Windows does not hold yet: not saved\n");
		return -4;
	}
#ifdef CTIL_MEM_REGIONS
	fprintf(stderr, "state: guest memory is the regions layout (XSPE_HOST_MEM=regions), which a state on Windows "
			"does not hold yet: not saved\n");
	return -4;
#endif
	f = win32_fopen(path, "wb");
	if (!f)
		return -2;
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
			int64_t pos = (int64_t)_lseeki64(fs_fd[h], 0, SEEK_CUR);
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
		uint32_t len = (uint32_t)strlen(v->name);
		uint64_t size = v->size;
		err |= state_put(f, &len, 4);
		err |= state_put(f, v->name, len);
		err |= state_put(f, &size, 8);
		err |= state_put(f, v->at, v->size);
	}
	/* the committed pages that are not all zero */
	{
#if CTIL_SOFT_ALIAS
		uint8_t **soft = __atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE);
#endif
		while (off < (uint64_t)CTIL_MEM_SIZE) {
			MEMORY_BASIC_INFORMATION mbi;
			uint64_t avail, step, stop, page_at;
			int committed;
			if (!VirtualQuery(CTIL_N(mem) + off, &mbi, sizeof mbi))
				break;
			avail = (uint64_t)((uintptr_t)mbi.BaseAddress + mbi.RegionSize -
					   (uintptr_t)(CTIL_N(mem) + off));
			step = avail < (uint64_t)CTIL_MEM_SIZE - off ? avail : (uint64_t)CTIL_MEM_SIZE - off;
			stop = off + step;
			committed = (mbi.State == MEM_COMMIT);
			for (page_at = off; page_at + STATE_PAGE <= stop; page_at += STATE_PAGE) {
				uint32_t page = (uint32_t)(page_at / STATE_PAGE);
				const uint64_t *w = NULL;
				size_t k;
#if CTIL_SOFT_ALIAS
				if (soft && soft[page])
					w = (const uint64_t *)(const void *)soft[page];
				else
#endif
				if (committed)
					w = (const uint64_t *)(const void *)(CTIL_N(mem) + page_at);
				if (!w)
					continue;
				for (k = 0; k < STATE_PAGE / 8 && !w[k]; k++)
					;
				if (k == STATE_PAGE / 8)
					continue;
				err |= state_put(f, &page, 4);
				err |= state_put(f, w, STATE_PAGE);
			}
			off = stop;
		}
	}
	err |= state_put(f, &end, 4);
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
			_close(fs_fd[h]);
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
		of = _O_BINARY | ((flags & 3u) == 0 ? _O_RDONLY : (flags & 3u) == 1 ? _O_WRONLY : _O_RDWR);
		if (flags & 02000u)
			of |= _O_APPEND;
		fd = fs_open_fd(p, of);
		if (fd < 0) {
			if (kind)
				fprintf(stderr, "state: cannot reopen %s, saved as the guest's %s: %s\n", p, saved_name,
					strerror(errno));
			else
				fprintf(stderr, "state: cannot reopen %s, saved as that host path: %s\n", p, strerror(errno));
			continue;
		}
		_lseeki64(fd, pos, SEEK_SET);
		fs_fd[h] = fd;
		fs_fd_used[h] = 1;
		fs_fd_flags[h] = flags;
		free(fs_fd_path[h]);
		fs_fd_path[h] = win32_strdup(p);
		free(fs_fd_guest[h]);
		fs_fd_guest[h] = kind ? win32_strdup(saved_name) : NULL;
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
	if (!path)
		return 1;
	if (!CTIL_N(state)[0].name)
		return -1;
#ifdef CTIL_MEM_REGIONS
	fprintf(stderr, "state: guest memory is the regions layout (XSPE_HOST_MEM=regions), which a state on Windows "
			"does not hold yet: not loaded\n");
	return -4;
#endif
	if (state_threads_refused((int)InterlockedCompareExchange(&sched_live, 0, 0), "loaded"))
		return -3;
	f = win32_fopen(path, "rb");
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
			uint8_t *grown;
			cap = (at + len + 1 + 8 + size) * 2;
			grown = (uint8_t *)realloc(saved, cap);
			if (!grown)
				goto bad_saved;
			saved = grown;
		}
		memcpy(saved + at, name, len + 1);
		memcpy(saved + at + len + 1, &size, 8);
		if (state_get(f, saved + at + len + 1 + 8, size))
			goto bad_saved;
		for (v = CTIL_N(state); v->name && strcmp(v->name, name); v++)
			;
		if (v->name && v->size != size) {
			state_size_said(path, name, size, v->size);
			goto bad_saved;
		}
		at += len + 1 + 8 + size;
	}
	if ((pages_at = ftell(f)) < 0 || fseek(f, files_at, SEEK_SET))
		goto bad_saved;
	if (state_files(f, files, 1) || fseek(f, pages_at, SEEK_SET))
		CTIL_N(trap)("the state file's open files cannot be read again", "CTIL_N(host_state_load)");
	(void)digital, (void)axes; /* the pad is read afresh here */
	for (v = CTIL_N(state); v->name; v++) {
		for (k = 0; k < at; ) {
			size_t len = strlen((char *)saved + k);
			uint64_t size;
			memcpy(&size, saved + k + len + 1, 8);
			if (!strcmp((char *)saved + k, v->name))
				break;
			k += len + 1 + 8 + size;
		}
		if (k < at)
			memcpy(v->at, saved + k + strlen(v->name) + 1 + 8, v->size);
		else
			fprintf(stderr, "state: %s is not in the file: it keeps its value\n", v->name);
	}
	for (k = 0; k < at; ) {
		size_t len = strlen((char *)saved + k);
		uint64_t size;
		memcpy(&size, saved + k + len + 1, 8);
		for (v = CTIL_N(state); v->name && strcmp(v->name, (char *)saved + k); v++)
			;
		if (!v->name)
			fprintf(stderr, "state: %s is not in this build: dropped\n", (char *)saved + k);
		k += len + 1 + 8 + size;
	}
	free(saved);
	/* guest memory: a fresh zero mapping, with no alias, then the saved pages */
	mem_reset_zero();
	fmem_forget();
	for (;;) {
		/* the globals are in: a short file now leaves a machine that cannot go on */
		if (state_get(f, &page, 4))
			CTIL_TRAP_HOST("the state file ends early", "CTIL_N(host_state_load)");
		if (page == 0xFFFFFFFFu)
			break;
		if (page >= CTIL_MEM_SIZE / STATE_PAGE)
			CTIL_TRAP_HOST("the state file ends early", "CTIL_N(host_state_load)");
		mem_ensure_committed(CTIL_N(mem) + (size_t)page * STATE_PAGE, STATE_PAGE);
		if (state_get(f, CTIL_N(mem) + (size_t)page * STATE_PAGE, STATE_PAGE))
			CTIL_TRAP_HOST("the state file ends early", "CTIL_N(host_state_load)");
	}
	fclose(f);
	guest_clock_shift_ns = (int64_t)(clock_ns - mono_ns());
	control_path[0] = 0;
	return 0;
bad_saved:
	free(saved);
bad:
	fclose(f);
	return -3;
}

/* ---- recompiler code cache & linking ---- */

#if UINTPTR_MAX > 0xFFFFFFFFu
#define CODE_SIZE ((size_t)512 << 20)
#else
#define CODE_SIZE ((size_t)256 << 20)
#endif
#define CODE_FULL 0xFFFFFFFFu
static uint8_t *code_base;
static size_t code_used;
static uint32_t code_resets;

void CTIL_N(host_code_reset)(void)
{
	if (code_base && code_used) {
#if defined(__x86_64__) || defined(__i386__)
		memset(code_base, 0xCC, code_used);
#else
		memset(code_base, 0, code_used);
#endif
		FlushInstructionCache(GetCurrentProcess(), code_base, code_used);
	}
	code_used = 0;
	__atomic_add_fetch(&code_resets, 1, __ATOMIC_RELEASE);
}

uint32_t CTIL_N(host_code_used)(void)
{
	return (uint32_t)code_used;
}

uint32_t CTIL_N(host_code_resets)(void)
{
	return __atomic_load_n(&code_resets, __ATOMIC_ACQUIRE);
}

#ifndef CTIL_WIN32_9X
static INIT_ONCE code_map_once = INIT_ONCE_STATIC_INIT;

static BOOL CALLBACK code_map_cb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	void *p;
	(void)once;
	(void)param;
	(void)ctx;
	p = VirtualAlloc(NULL, CODE_SIZE, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE);
	if (!p)
		CTIL_TRAP_HOST("VirtualAlloc of the code cache failed", "code_map");
	__atomic_store_n(&code_base, (uint8_t *)p, __ATOMIC_RELEASE);
	return TRUE;
}

static void code_map(void)
{
	if (!__atomic_load_n(&code_base, __ATOMIC_ACQUIRE))
		InitOnceExecuteOnce(&code_map_once, code_map_cb, NULL, NULL);
}
#else
static void code_map(void)
{
	if (!code_base) {
		void *p = VirtualAlloc(NULL, CODE_SIZE, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE);
		if (!p)
			CTIL_TRAP_HOST("VirtualAlloc of the code cache failed", "code_map");
		code_base = (uint8_t *)p;
	}
}
#endif

/* the stubs blocks call (src/rec/hosts.lisp, the table probe's): one small memory, written once per process under
 * the translation lock and never reset */
#define CODE_STUB_SIZE ((size_t)4096)
static uint8_t *stub_base;
static size_t stub_used;

uint64_t CTIL_N(host_code_stub)(const uint8_t *buf, uint32_t len)
{
	size_t at = (stub_used + 15u) & ~(size_t)15u;
	if (!stub_base) {
		stub_base = (uint8_t *)VirtualAlloc(NULL, CODE_STUB_SIZE, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE);
		if (!stub_base)
			CTIL_TRAP_HOST("VirtualAlloc of the code stubs failed", "host_code_stub");
	}
	if (at + len > CODE_STUB_SIZE)
		CTIL_TRAP_HOST("the code stubs are full", "host_code_stub");
	memcpy(stub_base + at, buf, len);
	FlushInstructionCache(GetCurrentProcess(), stub_base + at, len);
	stub_used = at + len;
	return (uint64_t)(uintptr_t)(stub_base + at);
}

/* the host address of the region's offset 0 (src/rec/hosts.lisp, the table probe): mapped on the first ask */
uint64_t CTIL_N(host_code_base)(void)
{
	if (!code_base)
		code_map();
	return (uint64_t)(uintptr_t)code_base;
}

static uint32_t host_code_commit_aligned(const uint8_t *buf, uint32_t len, size_t align)
{
	size_t mask = align > 1 ? align - 1u : 0u;
	size_t at = (code_used + mask) & ~mask;
	if (!code_base)
		code_map();
	if (at + len > CODE_SIZE)
		return CODE_FULL;
	memcpy(code_base + at, buf, len);
	FlushInstructionCache(GetCurrentProcess(), code_base + at, len);
	code_used = (at + len + 15u) & ~(size_t)15u;
	return (uint32_t)at;
}

uint32_t CTIL_N(host_code_commit)(const uint8_t *buf, uint32_t len)
{
	return host_code_commit_aligned(buf, len, 16);
}

static SRWLOCK rec_lock = SRWLOCK_INIT;

uint8_t CTIL_N(host_rec_lock)(void)
{
	if (TryAcquireSRWLockExclusive(&rec_lock))
		return 0;
	AcquireSRWLockExclusive(&rec_lock);
	return 1;
}

void CTIL_N(host_rec_unlock)(void)
{
	ReleaseSRWLockExclusive(&rec_lock);
}

__thread struct CTIL_N(rec_counts) CTIL_N(rec_counts_mine);
__thread struct CTIL_N(lcode_thread) CTIL_N(lcode_mine);
static struct CTIL_N(rec_counts) *rec_counts_all;
static uint64_t rec_counts_gone[REC_COUNTS];
static SRWLOCK rec_counts_lock = SRWLOCK_INIT;

#ifndef CTIL_WIN32_9X
typedef VOID (WINAPI *rec_fls_cb_fn)(PVOID);
typedef DWORD (WINAPI *rec_fls_alloc_fn)(rec_fls_cb_fn);
typedef BOOL (WINAPI *rec_fls_set_fn)(DWORD, PVOID);
#define REC_FLS_NONE ((DWORD)0xFFFFFFFFu)
static INIT_ONCE rec_counts_fls_once = INIT_ONCE_STATIC_INIT;
static DWORD rec_counts_fls = REC_FLS_NONE;
static rec_fls_set_fn rec_counts_fls_set;
#endif

/* a thread that counted ends: fold its counts into rec_counts_gone and unlink it
 * before Windows frees its TLS block */
static void rec_counts_leave(struct CTIL_N(rec_counts) *c)
{
	struct CTIL_N(rec_counts) **q;
	int k;
	if (!c)
		return;
	AcquireSRWLockExclusive(&rec_counts_lock);
	if (c->joined) {
		for (k = 0; k < REC_COUNTS; k++) {
			rec_counts_gone[k] += __atomic_load_n(&c->n[k], __ATOMIC_RELAXED);
			c->n[k] = 0;
		}
		for (q = &rec_counts_all; *q; q = &(*q)->next)
			if (*q == c) {
				*q = c->next;
				break;
			}
		c->next = NULL;
		c->joined = 0;
	}
	ReleaseSRWLockExclusive(&rec_counts_lock);
}

#ifndef CTIL_WIN32_9X
static VOID WINAPI rec_counts_leave_fls(PVOID p)
{
	if (p)
		rec_counts_leave((struct CTIL_N(rec_counts) *)p);
}

static BOOL CALLBACK rec_counts_fls_init_cb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	HMODULE k32;
	rec_fls_alloc_fn p_alloc;
	rec_fls_set_fn p_set;
	DWORD idx;
	(void)once;
	(void)param;
	(void)ctx;
	k32 = GetModuleHandleA("kernel32.dll");
	if (!k32)
		return TRUE;
	p_alloc = (rec_fls_alloc_fn)(void *)GetProcAddress(k32, "FlsAlloc");
	p_set = (rec_fls_set_fn)(void *)GetProcAddress(k32, "FlsSetValue");
	if (!p_alloc || !p_set)
		return TRUE;
	idx = p_alloc(rec_counts_leave_fls);
	if (idx != REC_FLS_NONE) {
		rec_counts_fls = idx;
		rec_counts_fls_set = p_set;
	}
	return TRUE;
}
#endif

void CTIL_N(rec_counts_join)(void)
{
	struct CTIL_N(rec_counts) *c = &CTIL_N(rec_counts_mine);
	int joined_now = 0;
#ifndef CTIL_WIN32_9X
	InitOnceExecuteOnce(&rec_counts_fls_once, rec_counts_fls_init_cb, NULL, NULL);
#endif
	AcquireSRWLockExclusive(&rec_counts_lock);
	if (!c->joined) {
		c->next = rec_counts_all;
		rec_counts_all = c;
		c->joined = 1;
		joined_now = 1;
	}
	ReleaseSRWLockExclusive(&rec_counts_lock);
#ifndef CTIL_WIN32_9X
	if (joined_now && rec_counts_fls != REC_FLS_NONE && rec_counts_fls_set)
		if (!rec_counts_fls_set(rec_counts_fls, c))
			CTIL_TRAP_HOST("FlsSetValue for the rec counters failed", "CTIL_N(rec_counts_join)");
#else
	(void)joined_now;
#endif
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
	AcquireSRWLockExclusive(&rec_counts_lock);
	n = rec_counts_gone[k];
	for (c = rec_counts_all; c; c = c->next)
		n += __atomic_load_n(&c->n[k], __ATOMIC_RELAXED);
	ReleaseSRWLockExclusive(&rec_counts_lock);
	return n;
}

static uint8_t *code_wide_base(const char *who)
{
#if CTIL_SOFT_ALIAS
	CTIL_TRAP_HOST("recompiled code reads the wide space at its base, which a host of soft aliases (CTIL_SOFT_ALIAS) cannot give", who);
#endif
	if (!CTIL_N(wmem))
		CTIL_TRAP_HOST("a block of the wide space run before host_wmem_reserve", who);
	return CTIL_N(wmem);
}

static __thread uint32_t code_inside;

static uint32_t code_run(uint32_t entry, void *cpu, uint8_t *mem)
{
#if defined(__x86_64__)
	uint32_t (__attribute__((sysv_abi)) *fn)(void *, uint8_t *);
#else
	uint32_t (*fn)(void *, uint8_t *);
#endif
	void *p = code_base + entry;
	uint32_t r;
	memcpy(&fn, &p, sizeof fn);
	code_inside++;
	r = fn(cpu, mem);
	code_inside--;
	return r;
}

uint32_t CTIL_N(host_code_run)(uint32_t entry, void *cpu)
{
	return code_run(entry, cpu, CTIL_N(mem));
}

/* a block with prefix exits (src/rec/block.lisp): FIT, the most instructions it may run, its third argument */
uint32_t CTIL_N(host_code_run_upto)(uint32_t entry, void *cpu, uint32_t fit)
{
#if defined(__x86_64__)
	uint32_t (__attribute__((sysv_abi)) *fn)(void *, uint8_t *, uint32_t);
#else
	uint32_t (*fn)(void *, uint8_t *, uint32_t);
#endif
	void *p = code_base + entry;
	uint32_t r;
	memcpy(&fn, &p, sizeof fn);
	code_inside++;
	r = fn(cpu, CTIL_N(mem), fit);
	code_inside--;
	return r;
}

uint32_t CTIL_N(host_code_run_spu)(uint32_t entry, void *cpu)
{
	return CTIL_N(host_code_run)(entry, cpu);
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

uint32_t CTIL_N(host_code_run_wide)(uint32_t entry, void *cpu)
{
	return code_run(entry, cpu, code_wide_base("CTIL_N(host_code_run_wide)"));
}

/* a grv graph's kernel (src/isel/grvx64.lisp): shares the code region with recompiled blocks */
uint32_t CTIL_N(host_code_commit_grv)(const uint8_t *buf, uint32_t len)
{
	uint32_t at;
	AcquireSRWLockExclusive(&rec_lock);
	at = CTIL_N(host_code_commit)(buf, len);
	ReleaseSRWLockExclusive(&rec_lock);
	return at;
}

uint32_t CTIL_N(host_code_epoch_grv)(void)
{
	return __atomic_load_n(&code_resets, __ATOMIC_ACQUIRE);
}

uint32_t CTIL_N(host_code_run_grv)(uint32_t entry, uint32_t *frame, const uint32_t *banks, uint32_t resume)
{
#if defined(__x86_64__)
	uint32_t (__attribute__((sysv_abi)) *fn)(uint32_t *, const uint32_t *, uint32_t);
#else
	uint32_t (*fn)(uint32_t *, const uint32_t *, uint32_t);
#endif
	void *p = code_base + entry;
	memcpy(&fn, &p, sizeof fn);
	return fn(frame, banks, resume);
}

/* a compiled native kernel over a contiguous guest-memory span (src/lib/hosts.lisp),
 * aligned to 64-byte L1i cache-line boundaries (core:hot-section-placement). */
uint32_t CTIL_N(host_code_commit_kern)(const uint8_t *buf, uint32_t len)
{
	uint32_t at;
	AcquireSRWLockExclusive(&rec_lock);
	at = host_code_commit_aligned(buf, len, 64);
	ReleaseSRWLockExclusive(&rec_lock);
	return at;
}

uint32_t CTIL_N(host_code_epoch_kern)(void)
{
	return __atomic_load_n(&code_resets, __ATOMIC_ACQUIRE);
}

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
#if defined(__x86_64__)
		void (__attribute__((sysv_abi)) *fn)(uint8_t *, uint32_t, const uint8_t *, uint8_t *);
#else
		void (*fn)(uint8_t *, uint32_t, const uint8_t *, uint8_t *);
#endif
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
#if defined(__x86_64__)
		void (__attribute__((sysv_abi)) *fn)(const uint8_t *, uint8_t *, const uint8_t *, const uint8_t *, uint64_t *);
#else
		void (*fn)(const uint8_t *, uint8_t *, const uint8_t *, const uint8_t *, uint64_t *);
#endif
		void *cp = code_base + entry;
		memcpy(&fn, &cp, sizeof fn);
		fn(ps, pd, pa, tbl, state);
	}
	return 1;
}

#define CODE_LINKS (1u << 22)

struct code_link {
	uint64_t entry;
	uint64_t pc;
	uint32_t len;
	uint32_t taken;
	uint64_t epoch;
};
typedef char code_link_is_32_bytes[sizeof(struct code_link) == 32 ? 1 : -1];
/* the table, reserved and committed on first use: a kit whose guests are all interpreted never takes its
   128 MiB. Static, it filled the 32-bit process's first 256 MiB with the rest of .bss, and on Windows 98 the
   heap went on into the regions of guest memory (XSPE_HOST_MEM_PLACE) */
static struct code_link *code_links_mem;
static struct code_link *code_links_get(void)
{
	struct code_link *t = __atomic_load_n(&code_links_mem, __ATOMIC_ACQUIRE);
	if (!t) {
		struct code_link *n = (struct code_link *)VirtualAlloc(NULL, (SIZE_T)CODE_LINKS * sizeof *n,
								       MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
		if (!n)
			CTIL_TRAP_HOST("the code link table has no room (VirtualAlloc)", "code_links_get");
		if (__atomic_compare_exchange_n(&code_links_mem, &t, n, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
			t = n;
		else
			VirtualFree(n, 0, MEM_RELEASE);
	}
	return t;
}
#define code_links (code_links_get())
static SRWLOCK code_link_lock = SRWLOCK_INIT;
static uint32_t code_runners;
static __thread int code_runner;
#ifdef CTIL_HAVE_HOST_VAR_CODE_CHAIN
#define code_chain CTIL_N(code_chain)
typedef struct CTIL_N(code_chain_s) code_chain_t;
CTIL_CHAIN_LAYOUT(code_chain_t);
#else
typedef struct code_chain {
	uint32_t total, left;
	uint64_t last;
	uint32_t native;
	uint32_t pending_cell;
	uint64_t pending_pc;
	uint32_t pending_gen;
	uint32_t probed;   /* exits that went on through the table probe (at 36: src/rec/emitx86.lisp) */
	uint32_t inst;
	uint32_t unused2;
	uint64_t stamps;
} code_chain_t;
static __thread code_chain_t code_chain = {0, 0, 0, 0, CODE_FULL, 0, 0, 0, 0, 0, 0};
#endif

uint64_t CTIL_N(host_code_link_at)(uint32_t cell)
{
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link_at)");
	return (uint64_t)(uintptr_t)&code_links[cell];
}

void CTIL_N(host_code_link)(uint32_t cell, uint32_t entry, uint64_t pc, uint32_t len)
{
	struct code_link *l;
	uint64_t e;
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link)");
	l = &code_links[cell];
	if (entry == CODE_FULL) {
		__atomic_store_n(&l->entry, 0, __ATOMIC_RELEASE);
		__atomic_store_n(&l->pc, pc, __ATOMIC_RELAXED);
		__atomic_store_n(&l->len, len, __ATOMIC_RELAXED);
		__atomic_store_n(&l->taken, 0, __ATOMIC_RELEASE);
		return;
	}
	e = (uint64_t)(uintptr_t)(code_base + entry);
	if (__atomic_load_n(&l->entry, __ATOMIC_ACQUIRE) == e)
		return;
	if (__atomic_load_n(&code_runners, __ATOMIC_ACQUIRE) > 1) {
		uint32_t expected = 0;
		if (__atomic_load_n(&l->taken, __ATOMIC_ACQUIRE))
			return;
		if (!__atomic_compare_exchange_n(&l->taken, &expected, 1u, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
			return;
		__atomic_store_n(&l->pc, pc, __ATOMIC_RELAXED);
		__atomic_store_n(&l->len, len, __ATOMIC_RELAXED);
		__atomic_store_n(&l->entry, e, __ATOMIC_RELEASE);
		return;
	}
	if (__atomic_load_n(&l->taken, __ATOMIC_ACQUIRE) && __atomic_load_n(&code_runners, __ATOMIC_ACQUIRE) > 1)
		return;
	AcquireSRWLockExclusive(&code_link_lock);
	if (code_runners > 1) {
		uint32_t expected = 0;
		ReleaseSRWLockExclusive(&code_link_lock);
		if (!__atomic_compare_exchange_n(&l->taken, &expected, 1u, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
			return;
		__atomic_store_n(&l->pc, pc, __ATOMIC_RELAXED);
		__atomic_store_n(&l->len, len, __ATOMIC_RELAXED);
		__atomic_store_n(&l->entry, e, __ATOMIC_RELEASE);
		return;
	}
	if (!(l->taken && code_runners > 1)) {
		__atomic_store_n(&l->taken, 1, __ATOMIC_RELAXED);
		__atomic_store_n(&l->pc, pc, __ATOMIC_RELAXED);
		__atomic_store_n(&l->len, len, __ATOMIC_RELAXED);
		__atomic_store_n(&l->entry, e, __ATOMIC_RELEASE);
	}
	ReleaseSRWLockExclusive(&code_link_lock);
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

static uint32_t code_run_chain(uint32_t entry, void *cpu, uint32_t left, uint8_t *mem)
{
#if defined(__x86_64__)
	uint32_t (__attribute__((sysv_abi)) *fn)(void *, uint8_t *, void *);
#else
	uint32_t (*fn)(void *, uint8_t *, void *);
#endif
	void *p = code_base + entry;
	if (!code_runner) {
		AcquireSRWLockExclusive(&code_link_lock);
		__atomic_store_n(&code_runners, code_runners + 1, __ATOMIC_RELEASE);
		ReleaseSRWLockExclusive(&code_link_lock);
		code_runner = 1;
	}
	code_chain.total = 0;
	code_chain.left = left;
	code_chain.last = 0;
	code_chain.native = 0;
	code_chain.probed = 0;
	memcpy(&fn, &p, sizeof fn);
	code_inside++;
	{
		uint32_t r = fn(cpu, mem, &code_chain);
		code_inside--;
		return r;
	}
}

/* ---- guest memory with nothing behind it (src/core/mem.lisp, HOST-MEM-GUARD / HOST-WMEM-GUARD) ---- */
/* the entries that an access to a guarded page runs; weak: a program that guards nothing has none */
__attribute__((weak)) uint32_t CTIL_N(mem_fault)(uint32_t ea)
{
	(void)ea;
	return 0;
}

__attribute__((weak)) uint32_t CTIL_N(wmem_fault)(uint64_t ea)
{
	(void)ea;
	return 0;
}

static LONG CALLBACK guard_fault(EXCEPTION_POINTERS *ep)
{
	DWORD last_err;
	uintptr_t fault_addr, base;
	MEMORY_BASIC_INFORMATION mbi;
	uint32_t resets;
	code_chain_t chain;
	int is_flat = 0, is_wide = 0;
	uint64_t off = 0;
	guard_declined = 0;
	if (!ep || !ep->ExceptionRecord ||
	    ep->ExceptionRecord->ExceptionCode != EXCEPTION_ACCESS_VIOLATION ||
	    ep->ExceptionRecord->NumberParameters < 2)
		return EXCEPTION_CONTINUE_SEARCH;
	fault_addr = (uintptr_t)ep->ExceptionRecord->ExceptionInformation[1];
	base = (uintptr_t)CTIL_N(mem);
	if (base && fault_addr >= base && (fault_addr - base) <= (uintptr_t)CTIL_MEM_TOP) {
		is_flat = 1;
		off = (uint64_t)(fault_addr - base);
	} else if (CTIL_N(wmem) && fault_addr >= (uintptr_t)CTIL_N(wmem) &&
		   (uint64_t)(fault_addr - (uintptr_t)CTIL_N(wmem)) < wmem_alloc_bytes) {
		is_wide = 1;
		off = (uint64_t)(fault_addr - (uintptr_t)CTIL_N(wmem));
	} else {
		return EXCEPTION_CONTINUE_SEARCH;
	}
	/* Only handle committed PAGE_NOACCESS pages; let uncommitted pages fall through to mem_veh. */
	if (!VirtualQuery((LPCVOID)fault_addr, &mbi, sizeof mbi) ||
	    mbi.State != MEM_COMMIT || (mbi.Protect & 0xFFu) != PAGE_NOACCESS)
		return EXCEPTION_CONTINUE_SEARCH;
	last_err = GetLastError();
	chain = code_chain;
	resets = CTIL_N(host_code_resets)();
	if ((is_flat && CTIL_N(mem_fault)((uint32_t)off)) ||
	    (is_wide && CTIL_N(wmem_fault)(off))) {
		if (code_inside && CTIL_N(host_code_resets)() != resets)
			CTIL_N(trap)("the recompiled code was dropped while its block waited in the middle of an access",
				     "the page fault");
		code_chain = chain;
		SetLastError(last_err);
		return EXCEPTION_CONTINUE_EXECUTION;
	}
	guard_declined = 1;
	code_chain = chain;
	SetLastError(last_err);
	return EXCEPTION_CONTINUE_SEARCH;
}

static int guard_restore_rw(uintptr_t start, uintptr_t end, uint32_t page)
{
	uintptr_t cur = start;
	while (cur < end) {
		MEMORY_BASIC_INFORMATION mbi;
		uintptr_t next;
		DWORD old_prot = 0;
		if (!VirtualQuery((void *)cur, &mbi, sizeof mbi))
			return -1;
		next = (uintptr_t)mbi.BaseAddress + mbi.RegionSize;
		if (next > end)
			next = end;
		if (next <= cur)
			next = cur + page;
		if (mbi.State == MEM_COMMIT) {
			if (!VirtualProtect((void *)cur, (SIZE_T)(next - cur), PAGE_READWRITE, &old_prot))
				return -1;
		}
		cur = next;
	}
	return 0;
}

static int32_t guard_range(uint8_t *base, uint64_t alloc_bytes, int has_ph, uint64_t ea, uint64_t size, uint8_t on)
{
	SYSTEM_INFO si;
	uint32_t page;
	uintptr_t start, end, cur;
	uint64_t changed[64];
	uint32_t nchunks = 0;
	if (size == 0)
		return 0;
	GetSystemInfo(&si);
	page = (uint32_t)si.dwPageSize;
	if (!base || ((ea | size) & (uint64_t)(page - 1)) || ea >= alloc_bytes || size > alloc_bytes - ea)
		return -1;
	start = (uintptr_t)base + (uintptr_t)ea;
	end = start + (uintptr_t)size;
	if (!on)
		return guard_restore_rw(start, end, page);
	/* Install the VEH before protecting so there is zero unprotected window across multi-chunk guards. */
	AcquireSRWLockExclusive(&mem_commit_lock);
	if (!guard_on) {
		guard_veh = AddVectoredExceptionHandler(1, guard_fault);
		if (!guard_veh) {
			ReleaseSRWLockExclusive(&mem_commit_lock);
			return -1;
		}
		guard_on = 1;
	}
	ReleaseSRWLockExclusive(&mem_commit_lock);
	memset(changed, 0, sizeof changed);
	/* Windows commits guest memory in 64 KiB placeholder chunks; commit and protect per chunk. */
	cur = start;
	while (cur < end) {
		uintptr_t chunk_end = (cur & ~(uintptr_t)0xFFFFu) + 0x10000u;
		uintptr_t next = chunk_end < end ? chunk_end : end;
		DWORD old_prot = 0;
		mem_ensure_committed_in(cur, next, base, alloc_bytes, has_ph);
		if (!VirtualProtect((void *)cur, (SIZE_T)(next - cur), PAGE_NOACCESS, &old_prot)) {
			/* Restore only chunks that were not already PAGE_NOACCESS before this call. */
			uintptr_t rcur = start;
			uint32_t k = 0;
			while (rcur < cur) {
				uintptr_t rce = (rcur & ~(uintptr_t)0xFFFFu) + 0x10000u;
				uintptr_t rnext = rce < cur ? rce : cur;
				if (k >= 4096 || (changed[k >> 6] & (UINT64_C(1) << (k & 63))))
					guard_restore_rw(rcur, rnext, page);
				rcur = rnext;
				k++;
			}
			return -1;
		}
		if (nchunks < 4096 && (old_prot & 0xFFu) != PAGE_NOACCESS)
			changed[nchunks >> 6] |= UINT64_C(1) << (nchunks & 63);
		nchunks++;
		cur = next;
	}
	return 0;
}

#ifndef CTIL_HOST_BODY_HOST_MEM_GUARD
int32_t CTIL_N(host_mem_guard)(uint32_t ea, uint32_t size, uint8_t on)
{
	if (size == 0)
		return 0;
	if ((uint64_t)ea + size - 1 > CTIL_MEM_TOP)
		return -1;
	return guard_range(CTIL_N(mem), mem_alloc_bytes, mem_has_ph, ea, size, on);
}
#endif

#ifndef CTIL_HOST_BODY_HOST_WMEM_GUARD
int32_t CTIL_N(host_wmem_guard)(uint64_t ea, uint64_t size, uint8_t on)
{
	return guard_range(CTIL_N(wmem), wmem_alloc_bytes, wmem_has_ph, ea, size, on);
}
#endif

uint32_t CTIL_N(host_code_run_chain)(uint32_t entry, void *cpu, uint32_t left)
{
	return code_run_chain(entry, cpu, left, CTIL_N(mem));
}

uint32_t CTIL_N(host_code_run_chain_wide)(uint32_t entry, void *cpu, uint32_t left)
{
	return code_run_chain(entry, cpu, left, code_wide_base("CTIL_N(host_code_run_chain_wide)"));
}

void CTIL_N(host_code_chain_ctx)(uint32_t inst, const uint64_t *stamps)
{
	code_chain.inst = inst;
	code_chain.stamps = (uint64_t)(uintptr_t)(stamps + (size_t)inst * 64);
}

void CTIL_N(host_code_link_own)(uint32_t cell, uint32_t entry, uint64_t pc, uint32_t len, uint64_t epoch, uint32_t pages)
{
	struct code_link *l;
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link_own)");
	l = &code_links[cell];
	__atomic_store_n(&l->entry, 0, __ATOMIC_RELEASE);
	__atomic_store_n(&l->epoch, epoch, __ATOMIC_RELAXED);
	__atomic_store_n(&l->taken, pages, __ATOMIC_RELAXED);
	__atomic_store_n(&l->pc, pc, __ATOMIC_RELAXED);
	__atomic_store_n(&l->len, len, __ATOMIC_RELAXED);
	if (entry != CODE_FULL)
		__atomic_store_n(&l->entry, (uint64_t)(uintptr_t)(code_base + entry), __ATOMIC_RELEASE);
}

uint32_t CTIL_N(host_code_run_chain_spu)(uint32_t entry, void *cpu, uint32_t left)
{
	return CTIL_N(host_code_run_chain)(entry, cpu, left);
}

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
uint32_t CTIL_N(host_code_chain_native)(void)
{
	return code_chain.native;
}
#endif

uint32_t CTIL_N(host_code_last_cell)(void)
{
	return code_chain.last ? (uint32_t)((struct code_link *)(uintptr_t)code_chain.last - code_links) : CODE_FULL;
}

/* ---- host threads (src/core/sched/host.lisp) ---- */

#define SCHED_SLOTS 256
#define SCHED_UNITS 16
#define SCHED_WHO (SCHED_SLOTS + 1 + SCHED_UNITS)

__attribute__((weak)) void CTIL_N(sched_thread)(uint32_t slot)
{
	(void)slot;
}

static CRITICAL_SECTION sched_cs;
static CONDITION_VARIABLE sched_cv[SCHED_WHO];
#ifdef CTIL_SYNC_NT_RAW
/* Per-slot kernel semaphores waited directly via ntdll.dll!NtWaitForMultipleObjects.
 * Windows 8+ CRITICAL_SECTION / CONDITION_VARIABLE internally share the single per-thread
 * KTHREAD.AlertByThreadId bit, so NtAlertThreadByThreadId cannot be mixed with EnterCriticalSection
 * on the same thread; per-slot semaphores avoid that collision while keeping multi-waiter broadcast exact. */
static HANDLE sched_nt_sem[SCHED_WHO];
static uint32_t sched_nt_waiters[SCHED_WHO];
static int sched_nt_raw_ok;
#endif
static INIT_ONCE sched_once = INIT_ONCE_STATIC_INIT;
static __thread uint32_t sched_self_1;
#ifdef CTIL_HAVE_HOST_VAR_SCHED_HELD
#define sched_held CTIL_N(sched_held)
#else
static __thread uint8_t sched_held;
#endif

static BOOL CALLBACK sched_init_cb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	int i;
	(void)once;
	(void)param;
	(void)ctx;
	InitializeCriticalSection(&sched_cs);
	for (i = 0; i < SCHED_WHO; i++)
		InitializeConditionVariable(&sched_cv[i]);
#ifdef CTIL_SYNC_NT_RAW
	if (ctil_nt_raw_wait_multi_avail(ctil_nt_raw_get())) {
		int all_ok = 1;
		for (i = 0; i < SCHED_WHO; i++) {
			sched_nt_sem[i] = CreateSemaphoreW(NULL, 0, 1024, NULL);
			if (!sched_nt_sem[i]) {
				all_ok = 0;
				break;
			}
		}
		if (all_ok) {
			sched_nt_raw_ok = 1;
		} else {
			for (i = 0; i < SCHED_WHO; i++) {
				if (sched_nt_sem[i]) {
					CloseHandle(sched_nt_sem[i]);
					sched_nt_sem[i] = NULL;
				}
			}
			fprintf(stderr, CTIL_NAME ": sync: XSPE_SYNC_HOST is nt_raw, CreateSemaphoreW failed (error %lu): falling back to CONDITION_VARIABLE\n",
				(unsigned long)GetLastError());
		}
	} else {
		fprintf(stderr, CTIL_NAME ": sync: XSPE_SYNC_HOST is nt_raw, and ntdll.dll lacks "
			"NtWaitForMultipleObjects: falling back to CONDITION_VARIABLE\n");
	}
#endif
	return TRUE;
}

static void sched_ensure(void)
{
	InitOnceExecuteOnce(&sched_once, sched_init_cb, NULL, NULL);
}

static DWORD WINAPI sched_main(LPVOID arg)
{
	uint32_t slot = (uint32_t)(uintptr_t)arg;
	sched_self_1 = slot + 1u;
	CTIL_N(fpu_init)();
	CTIL_N(sched_thread)(slot);
	rec_counts_leave(&CTIL_N(rec_counts_mine));
#ifndef CTIL_WIN32_9X
	if (rec_counts_fls != REC_FLS_NONE && rec_counts_fls_set)
		rec_counts_fls_set(rec_counts_fls, NULL);
#endif
	InterlockedDecrement(&sched_live);
	return 0;
}

/* the calling thread's CPUs (src/core/cputopo.lisp's placement): SetThreadGroupAffinity for single-group
   128-bit masks (groups 0..1 on 64-bit Windows), falling back to SetThreadAffinityMask for group 0;
   a mask spanning both groups (or empty) returns -1 so Windows keeps cross-group scheduling */
int32_t CTIL_N(host_sched_affinity)(uint64_t lo, uint64_t hi)
{
	if ((lo | hi) == 0)
		return -1;
	if (sizeof(DWORD_PTR) < 8) {
		if (hi != 0 || (lo >> 32) != 0)
			return -1;
		return SetThreadAffinityMask(GetCurrentThread(), (DWORD_PTR)lo) != 0 ? 0 : -1;
	}
	if (lo != 0 && hi != 0)
		return -1;
#ifndef CTIL_WIN32_9X
	{
		typedef BOOL (WINAPI *stga_fn)(HANDLE, const GROUP_AFFINITY *, PGROUP_AFFINITY);
		static stga_fn p_stga;
		static int stga_done;
		if (!stga_done) {
			HMODULE k32 = GetModuleHandleA("kernel32.dll");
			p_stga = k32 ? (stga_fn)(void *)GetProcAddress(k32, "SetThreadGroupAffinity") : NULL;
			stga_done = 1;
		}
		if (p_stga) {
			GROUP_AFFINITY ga;
			memset(&ga, 0, sizeof ga);
			ga.Group = hi != 0 ? 1 : 0;
			ga.Mask = (KAFFINITY)(hi != 0 ? hi : lo);
			return p_stga(GetCurrentThread(), &ga, NULL) != 0 ? 0 : -1;
		}
	}
#endif
	if (hi != 0)
		return -1;
	return SetThreadAffinityMask(GetCurrentThread(), (DWORD_PTR)lo) != 0 ? 0 : -1;
}

uint32_t CTIL_N(host_sched_self)(void)
{
	return sched_self_1 ? sched_self_1 - 1u : SCHED_SLOTS;
}

int32_t CTIL_N(host_sched_start)(uint32_t slot)
{
	HANDLE th;
	if (slot == SCHED_SLOTS || slot >= SCHED_WHO)
		return -1;
	sched_ensure();
	InterlockedIncrement(&sched_live);
	th = CreateThread(NULL, (SIZE_T)8 << 20, sched_main, (LPVOID)(uintptr_t)slot, 0, NULL);
	if (!th) {
		InterlockedDecrement(&sched_live);
		/* the scheduler tries again at its next turn: said once, so that a host that never starts one is named */
		static volatile LONG said;
		if (InterlockedExchange(&said, 1) == 0)
			fprintf(stderr, CTIL_NAME ": sched: CreateThread failed (error %lu); the scheduler tries again\n",
				(unsigned long)GetLastError());
		return -1;
	}
	CloseHandle(th);
	return 0;
}

void CTIL_N(host_sched_lock)(void)
{
	sched_ensure();
	EnterCriticalSection(&sched_cs);
	sched_held = 1;
}

void CTIL_N(host_sched_unlock)(void)
{
	sched_held = 0;
	LeaveCriticalSection(&sched_cs);
}

#ifndef CTIL_HOST_BODY_HOST_SCHED_HELD
uint8_t CTIL_N(host_sched_held)(void)
{
	return sched_held;
}
#endif

void CTIL_N(host_sched_wait)(uint32_t who, uint64_t usec)
{
	DWORD ms;
	if (who >= SCHED_WHO)
		return;
#ifdef CTIL_SYNC_NT_RAW
	if (sched_nt_raw_ok && sched_nt_sem[who]) {
		const struct ctil_nt_raw_api *api = ctil_nt_raw_get();
		ctil_ntstatus_t st = 0;
		uint32_t idx = 0;
		int rc;
		sched_nt_waiters[who]++;
		sched_held = 0;
		LeaveCriticalSection(&sched_cs);
		rc = ctil_nt_raw_wait_multiple_status(api, &sched_nt_sem[who], 1, 0,
						      usec ? usec : UINT64_MAX, &idx, &st);
		EnterCriticalSection(&sched_cs);
		sched_held = 1;
		if (rc != 0 && sched_nt_waiters[who] > 0)
			sched_nt_waiters[who]--;
		if (rc != -2)
			return;
		{
			static volatile LONG said;
			int i;
			if (InterlockedExchange(&said, 1) == 0)
				fprintf(stderr,
					CTIL_NAME ": sched: NtWaitForMultipleObjects failed (NTSTATUS 0x%08lX); falling back to CONDITION_VARIABLE\n",
					(unsigned long)st);
			/* Wake every thread already parked on a semaphore before disabling nt_raw
			 * so none can hang forever once signals switch to CONDITION_VARIABLE. */
			for (i = 0; i < SCHED_WHO; i++) {
				if (sched_nt_waiters[i] > 0 && sched_nt_sem[i]) {
					LONG n = (LONG)sched_nt_waiters[i];
					sched_nt_waiters[i] = 0;
					ReleaseSemaphore(sched_nt_sem[i], n, NULL);
				}
			}
		}
		sched_nt_raw_ok = 0;
		/* Return to caller so it re-checks its condition before sleeping on CONDITION_VARIABLE;
		 * a concurrent signaller may have already consumed our waiter count during the failed wait. */
		return;
	}
#endif
	if (!usec) {
		SleepConditionVariableCS(&sched_cv[who], &sched_cs, INFINITE);
		return;
	}
	ms = (DWORD)((usec + 999u) / 1000u);
	if (ms == 0)
		ms = 1;
	SleepConditionVariableCS(&sched_cv[who], &sched_cs, ms);
}

void CTIL_N(host_sched_signal)(uint32_t who)
{
	if (who >= SCHED_WHO)
		return;
#ifdef CTIL_SYNC_NT_RAW
	if (sched_nt_raw_ok && sched_nt_sem[who]) {
		if (sched_nt_waiters[who] > 0) {
			sched_nt_waiters[who]--;
			ReleaseSemaphore(sched_nt_sem[who], 1, NULL);
		}
		return;
	}
#endif
	WakeConditionVariable(&sched_cv[who]);
}

void CTIL_N(host_sched_broadcast)(void)
{
	int i;
#ifdef CTIL_SYNC_NT_RAW
	if (sched_nt_raw_ok) {
		for (i = 0; i < SCHED_WHO; i++) {
			if (sched_nt_waiters[i] > 0 && sched_nt_sem[i]) {
				LONG n = (LONG)sched_nt_waiters[i];
				sched_nt_waiters[i] = 0;
				ReleaseSemaphore(sched_nt_sem[i], n, NULL);
			}
		}
		return;
	}
#endif
	for (i = 0; i < SCHED_WHO; i++)
		WakeAllConditionVariable(&sched_cv[i]);
}

/* ---- Kernel multi-object syncpoint wait via ntdll.dll!NtWaitForMultipleObjects (XSPE_SYNC_HOST=nt_raw) ---- */

#ifndef CTIL_WIN32_9X
#define WIN_NTSYNC_SLOTS 256
static CRITICAL_SECTION win_ntsync_cs;
static INIT_ONCE win_ntsync_once = INIT_ONCE_STATIC_INIT;
static HANDLE win_ntsync_hs[WIN_NTSYNC_SLOTS];
static uint32_t win_ntsync_refs[WIN_NTSYNC_SLOTS];
static uint8_t win_ntsync_closing[WIN_NTSYNC_SLOTS];

static BOOL CALLBACK win_ntsync_init_cb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	(void)once;
	(void)param;
	(void)ctx;
	InitializeCriticalSection(&win_ntsync_cs);
	return TRUE;
}

static void win_ntsync_ensure(void)
{
	InitOnceExecuteOnce(&win_ntsync_once, win_ntsync_init_cb, NULL, NULL);
}

static int32_t win_ntsync_alloc_slot(HANDLE h)
{
	int32_t i, slot = -1;
	win_ntsync_ensure();
	EnterCriticalSection(&win_ntsync_cs);
	for (i = 0; i < WIN_NTSYNC_SLOTS; i++) {
		if (!win_ntsync_hs[i] && win_ntsync_refs[i] == 0) {
			win_ntsync_hs[i] = h;
			win_ntsync_closing[i] = 0;
			slot = i;
			break;
		}
	}
	LeaveCriticalSection(&win_ntsync_cs);
	if (slot < 0)
		CloseHandle(h);
	return slot;
}

static HANDLE win_ntsync_acquire(int32_t handle)
{
	HANDLE h = NULL;
	if (handle < 0 || handle >= WIN_NTSYNC_SLOTS)
		return NULL;
	win_ntsync_ensure();
	EnterCriticalSection(&win_ntsync_cs);
	if (win_ntsync_hs[handle] && !win_ntsync_closing[handle]) {
		win_ntsync_refs[handle]++;
		h = win_ntsync_hs[handle];
	}
	LeaveCriticalSection(&win_ntsync_cs);
	return h;
}

static void win_ntsync_release(int32_t handle)
{
	HANDLE close_h = NULL;
	EnterCriticalSection(&win_ntsync_cs);
	if (handle >= 0 && handle < WIN_NTSYNC_SLOTS && win_ntsync_refs[handle] > 0) {
		win_ntsync_refs[handle]--;
		if (win_ntsync_refs[handle] == 0 && win_ntsync_closing[handle]) {
			close_h = win_ntsync_hs[handle];
			win_ntsync_hs[handle] = NULL;
			win_ntsync_closing[handle] = 0;
		}
	}
	LeaveCriticalSection(&win_ntsync_cs);
	if (close_h)
		CloseHandle(close_h);
}
#endif

uint8_t CTIL_N(host_ntsync_avail)(void)
{
#ifndef CTIL_WIN32_9X
	return ctil_nt_raw_wait_multi_avail(ctil_nt_raw_get()) ? 1u : 0u;
#else
	return 0;
#endif
}

int32_t CTIL_N(host_ntsync_event_create)(uint8_t manual, uint8_t signaled)
{
#ifndef CTIL_WIN32_9X
	HANDLE h;
	if (!ctil_nt_raw_wait_multi_avail(ctil_nt_raw_get()))
		return -1;
	h = CreateEventW(NULL, manual ? TRUE : FALSE, signaled ? TRUE : FALSE, NULL);
	if (!h)
		return -1;
	return win_ntsync_alloc_slot(h);
#else
	(void)manual; (void)signaled;
	return -1;
#endif
}

int32_t CTIL_N(host_ntsync_sem_create)(uint32_t count, uint32_t max_count)
{
#ifndef CTIL_WIN32_9X
	HANDLE h;
	if (!ctil_nt_raw_wait_multi_avail(ctil_nt_raw_get()) ||
	    max_count == 0 || count > max_count || max_count > 0x7FFFFFFFu)
		return -1;
	h = CreateSemaphoreW(NULL, (LONG)count, (LONG)max_count, NULL);
	if (!h)
		return -1;
	return win_ntsync_alloc_slot(h);
#else
	(void)count; (void)max_count;
	return -1;
#endif
}

int32_t CTIL_N(host_ntsync_close)(int32_t handle)
{
#ifndef CTIL_WIN32_9X
	HANDLE close_h = NULL;
	int found = 0;
	win_ntsync_ensure();
	EnterCriticalSection(&win_ntsync_cs);
	if (handle >= 0 && handle < WIN_NTSYNC_SLOTS && win_ntsync_hs[handle] && !win_ntsync_closing[handle]) {
		found = 1;
		if (win_ntsync_refs[handle] == 0) {
			close_h = win_ntsync_hs[handle];
			win_ntsync_hs[handle] = NULL;
		} else {
			win_ntsync_closing[handle] = 1;
		}
	}
	LeaveCriticalSection(&win_ntsync_cs);
	if (!found)
		return -1;
	if (close_h)
		CloseHandle(close_h);
	return 0;
#else
	(void)handle;
	return -1;
#endif
}

int32_t CTIL_N(host_ntsync_event_set)(int32_t handle)
{
#ifndef CTIL_WIN32_9X
	HANDLE h = win_ntsync_acquire(handle);
	int32_t r;
	if (!h)
		return -1;
	r = SetEvent(h) ? 0 : -1;
	win_ntsync_release(handle);
	return r;
#else
	(void)handle;
	return -1;
#endif
}

int32_t CTIL_N(host_ntsync_event_reset)(int32_t handle)
{
#ifndef CTIL_WIN32_9X
	HANDLE h = win_ntsync_acquire(handle);
	int32_t r;
	if (!h)
		return -1;
	r = ResetEvent(h) ? 0 : -1;
	win_ntsync_release(handle);
	return r;
#else
	(void)handle;
	return -1;
#endif
}

int32_t CTIL_N(host_ntsync_sem_release)(int32_t handle, uint32_t count)
{
#ifndef CTIL_WIN32_9X
	HANDLE h;
	int32_t r;
	if (count == 0)
		return 0;
	if (count > 0x7FFFFFFFu)
		return -1;
	h = win_ntsync_acquire(handle);
	if (!h)
		return -1;
	r = ReleaseSemaphore(h, (LONG)count, NULL) ? 0 : -1;
	win_ntsync_release(handle);
	return r;
#else
	(void)handle; (void)count;
	return -1;
#endif
}

int32_t CTIL_N(host_ntsync_wait)(uint8_t wait_all, int32_t h0, int32_t h1,
				 int32_t h2, int32_t h3, uint32_t count,
				 uint64_t timeout_us)
{
#ifndef CTIL_WIN32_9X
	const struct ctil_nt_raw_api *api = ctil_nt_raw_get();
	int32_t hs[4];
	HANDLE objs[4];
	uint32_t i, acquired = 0, idx = 0;
	int r, ok = 1;
	if (!ctil_nt_raw_wait_multi_avail(api) || count == 0 || count > 4)
		return -2;
	hs[0] = h0;
	hs[1] = h1;
	hs[2] = h2;
	hs[3] = h3;
	win_ntsync_ensure();
	EnterCriticalSection(&win_ntsync_cs);
	for (i = 0; i < count; i++) {
		if (hs[i] < 0 || hs[i] >= WIN_NTSYNC_SLOTS ||
		    !win_ntsync_hs[hs[i]] || win_ntsync_closing[hs[i]]) {
			ok = 0;
			break;
		}
		win_ntsync_refs[hs[i]]++;
		objs[i] = win_ntsync_hs[hs[i]];
		acquired++;
	}
	LeaveCriticalSection(&win_ntsync_cs);
	if (!ok) {
		for (i = 0; i < acquired; i++)
			win_ntsync_release(hs[i]);
		return -2;
	}
	r = ctil_nt_raw_wait_multiple(api, objs, count, wait_all ? 1u : 0u, timeout_us, &idx);
	for (i = 0; i < count; i++)
		win_ntsync_release(hs[i]);
	if (r == 0)
		return (int32_t)idx;
	return r;
#else
	(void)wait_all; (void)h0; (void)h1; (void)h2; (void)h3;
	(void)count; (void)timeout_us;
	return -2;
#endif
}

/* ---- waits (src/core/wait.lisp) ---- */

enum { WAY_SLEEP = 1, WAY_SPIN_PAUSE, WAY_SPIN_MWAITX, WAY_SLEEP_PAUSE, WAY_SLEEP_MWAITX };

static int cmp_u64(const void *a, const void *b)
{
	uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
	return x < y ? -1 : x > y;
}

static uint64_t wait_late_ns;
static INIT_ONCE wait_late_once = INIT_ONCE_STATIC_INIT;

static BOOL CALLBACK wait_measure_late_cb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	uint64_t late[15];
	int i;
	(void)once;
	(void)param;
	(void)ctx;
	for (i = 0; i < 15; i++) {
		uint64_t t0 = mono_ns(), dt;
		Sleep(1);
		dt = mono_ns() - t0;
		late[i] = dt > UINT64_C(1000000) ? dt - UINT64_C(1000000) : 0;
	}
	qsort(late, 15, sizeof late[0], cmp_u64);
	wait_late_ns = late[7];
	return TRUE;
}

uint64_t CTIL_N(host_wait_late)(void)
{
	InitOnceExecuteOnce(&wait_late_once, wait_measure_late_cb, NULL, NULL);
	return wait_late_ns;
}

/* the spins read the time-stamp counter in order, RDTSC after LFENCE: x86-64, and IA-32 with SSE2. An older
   IA-32 target (a Windows 98 build for a Pentium III) has no LFENCE: its waits sleep, as unix.c's do */
#if defined(__x86_64__) || (defined(__i386__) && defined(__SSE2__))
#define WAIT_SPIN 1
#else
#define WAIT_SPIN 0
#endif

#if WAIT_SPIN
static uint32_t wait_declared;
static uint32_t wait_tsc_mhz;
static int wait_mwaitx;
static INIT_ONCE wait_tsc_once = INIT_ONCE_STATIC_INIT;

static BOOL CALLBACK wait_check_tsc_cb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	unsigned a, b, c, d;
	uint64_t t0 = mono_ns(), k0 = __rdtsc(), t1, k1, mhz;
	(void)once;
	(void)param;
	(void)ctx;
	Sleep(2);
	t1 = mono_ns();
	k1 = __rdtsc();
	mhz = (t1 > t0) ? (k1 - k0) * 1000u / (t1 - t0) : wait_declared;
	wait_tsc_mhz = wait_declared;
	if (mhz * 50 < (uint64_t)wait_declared * 49 || mhz * 50 > (uint64_t)wait_declared * 51)
		wait_tsc_mhz = (uint32_t)mhz;
	wait_mwaitx = __get_cpuid(0x80000001u, &a, &b, &c, &d) && ((c >> 29) & 1u);
	return TRUE;
}

static void spin_until(uint64_t end_ns, int mwaitx)
{
	uint64_t now = mono_ns(), k0, ticks;
	(void)mwaitx;
	if (now >= end_ns)
		return;
	ticks = (end_ns - now) * wait_tsc_mhz / 1000u;
	k0 = __rdtsc();
	for (;;) {
		_mm_lfence();
		if (__rdtsc() - k0 >= ticks)
			return;
		_mm_pause();
	}
}
#endif

void CTIL_N(host_wait_run)(uint64_t ns, uint8_t way, uint32_t mhz)
{
	uint64_t end = mono_ns() + ns;
	if (way == WAY_SLEEP || way < WAY_SLEEP || way > WAY_SLEEP_MWAITX || mhz == 0) {
		if (ns > 0)
			Sleep((DWORD)((ns + UINT64_C(999999)) / UINT64_C(1000000)));
		return;
	}
#if WAIT_SPIN
	{
		int mwaitx = way == WAY_SPIN_MWAITX || way == WAY_SLEEP_MWAITX;
		wait_declared = mhz;
		InitOnceExecuteOnce(&wait_tsc_once, wait_check_tsc_cb, NULL, NULL);
		if (way == WAY_SLEEP_PAUSE || way == WAY_SLEEP_MWAITX) {
			uint64_t late = CTIL_N(host_wait_late)();
			if (ns > late + UINT64_C(1000000))
				Sleep((DWORD)((ns - late) / UINT64_C(1000000)));
		}
		spin_until(end, mwaitx && wait_mwaitx);
	}
#else
	{
		static uint8_t said_spin;
		if (!said_spin) {
			said_spin = 1;
			fprintf(stderr, CTIL_NAME ": a wait priced a spin (way %u), which this build's target cannot do (no "
				"LFENCE to order RDTSC): it sleeps\n", (unsigned)way);
		}
	}
	(void)end;
	if (ns > 0)
		Sleep((DWORD)((ns + UINT64_C(999999)) / UINT64_C(1000000)));
#endif
}

/* ---- CLI, settings, process, start-up ---- */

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

/* the directory of the running binary at EA, at most MAX bytes -> its length, or -1 (src/lib/hosts.lisp) */
int32_t CTIL_N(host_self_dir)(uint32_t ea, uint32_t max)
{
	char exe[4096];
	DWORD elen = win32_module_file_name(exe, sizeof exe);
	char *s1, *s2, *s;
	size_t n;
	if (elen == 0 || elen >= sizeof exe)
		return -1;
	s1 = strrchr(exe, '\\');
	s2 = strrchr(exe, '/');
	s = s1 && s2 ? (s1 > s2 ? s1 : s2) : (s1 ? s1 : s2);
	if (!s)
		return -1;
	*s = 0;
	n = strlen(exe);
	if (n == 0 || n > max || n > CTIL_N(mem_room)(ea))
		return -1;
	CTIL_N(mem_copy_to)(ea, (const uint8_t *)exe, (uint32_t)n);
	return (int32_t)n;
}

/* a folder of the user's (src/lib/hosts.lisp): 0 their own, 1 the settings of xspe's menus, which is made. By the wide names,
 * as a user's name may have letters that the code page has not */
int32_t CTIL_N(host_user_dir)(uint32_t which, uint32_t ea, uint32_t max)
{
	const wchar_t *home = _wgetenv(L"HOME"), *xdg = _wgetenv(L"XDG_CONFIG_HOME"), *from;
	const wchar_t *appdata = _wgetenv(L"APPDATA"), *profile = _wgetenv(L"USERPROFILE");
	int under = 0; /* 1: .config comes in between */
	char dir[4096], *p;
	int n;
	if (which == 0) {
		from = home && home[0] ? home : profile;
	} else if (xdg && xdg[0]) {
		from = xdg;
	} else if (home && home[0]) {
		from = home;
		under = 1;
	} else {
		from = appdata;
	}
	n = from && from[0] ? WideCharToMultiByte(CP_UTF8, 0, from, -1, dir, (int)(sizeof dir - sizeof "/.config/xspe"), NULL, NULL) - 1 : -1;
	if (n <= 0)
		return -1;
	if (which != 0) {
		if (under)
			n += snprintf(dir + n, sizeof dir - (size_t)n, "/.config");
		win32_create_directory(dir, NULL);
		n += snprintf(dir + n, sizeof dir - (size_t)n, "/xspe");
		win32_create_directory(dir, NULL);
	}
	for (p = dir; *p; p++)
		if (*p == '\\')
			*p = '/';
	if ((uint32_t)n > max || (uint32_t)n > CTIL_N(mem_room)(ea))
		return -1;
	CTIL_N(mem_copy_to)(ea, (const uint8_t *)dir, (uint32_t)n);
	return n;
}

/* 1 when the host path of LEN bytes at PATH is an existing non-directory file, 0 else (src/lib/hosts.lisp) */
uint32_t CTIL_N(host_file_exec_p)(uint32_t path, uint32_t len)
{
	char name[4096];
	DWORD attr;
	if (!guest_string(path, len, name, sizeof name))
		return 0;
	attr = win32_get_file_attributes(name);
	return attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY) ? 1u : 0u;
}

/* Append one argument to a Win32 command line with MSVCRT quoting -> 1 on fit, 0 on overflow */
static int win32_append_arg(char *out, size_t cap, size_t *pos, const char *arg, int need_space)
{
	int quote = (*arg == 0);
	const char *p;
	size_t n = *pos;
	for (p = arg; *p; p++) {
		if (*p == ' ' || *p == '\t' || *p == '"') {
			quote = 1;
			break;
		}
	}
	if (need_space) {
		if (n + 1 >= cap)
			return 0;
		out[n++] = ' ';
	}
	if (!quote) {
		for (p = arg; *p; p++) {
			if (n + 1 >= cap)
				return 0;
			out[n++] = *p;
		}
		*pos = n;
		return 1;
	}
	if (n + 1 >= cap)
		return 0;
	out[n++] = '"';
	for (p = arg; *p;) {
		size_t bs = 0;
		while (*p == '\\') {
			bs++;
			p++;
		}
		if (*p == 0) {
			if (n + 2 * bs + 1 >= cap)
				return 0;
			while (bs--) {
				out[n++] = '\\';
				out[n++] = '\\';
			}
			break;
		} else if (*p == '"') {
			if (n + 2 * bs + 2 >= cap)
				return 0;
			while (bs--) {
				out[n++] = '\\';
				out[n++] = '\\';
			}
			out[n++] = '\\';
			out[n++] = '"';
			p++;
		} else {
			if (n + bs + 1 >= cap)
				return 0;
			while (bs--)
				out[n++] = '\\';
			out[n++] = *p++;
		}
	}
	if (n + 2 > cap)
		return 0;
	out[n++] = '"';
	*pos = n;
	return 1;
}

/* the command packed in the LEN bytes at EA, NUL-terminated strings: its program into NAME, all of it as a command line
 * into LINE -> 1, or 0 when it is none */
enum { EXEC_BYTES = 16384, EXEC_LINE = 32768, EXEC_ARGS = 31 };
static int exec_args(uint32_t ea, uint32_t len, char name[EXEC_BYTES], char line[EXEC_LINE])
{
	uint32_t pos = 0;
	size_t n = 0;
	int argc = 0;
	if (len == 0 || len > EXEC_BYTES || len > CTIL_N(mem_room)(ea))
		return 0;
	CTIL_N(mem_copy_from)((uint8_t *)name, ea, len);
	if (name[len - 1] != 0 || name[0] == 0)
		return 0;
	for (; pos < len; pos += (uint32_t)strlen(name + pos) + 1)
		if (argc++ >= EXEC_ARGS || !win32_append_arg(line, EXEC_LINE, &n, name + pos, pos > 0))
			return 0;
	line[n] = 0;
	return 1;
}

/* the program NAME started with the command line LINE and the handles of SI. Both are UTF-8, as each path here is: the
 * child takes its words from GetCommandLineW (utf8argv.h), and CreateProcessA would have read ours in the code page */
static BOOL win32_create_process(const char *name, char *line, DWORD flags, STARTUPINFOA *si, PROCESS_INFORMATION *pi)
{
#ifdef CTIL_WIN32_9X
	return CreateProcessA(name, line, NULL, NULL, TRUE, flags, NULL, NULL, si, pi);
#else
	wchar_t stack[512], *heap = NULL, *wide;
	const wchar_t *program = win32_wide_path(name, stack, sizeof stack / sizeof stack[0], &heap);
	int n = win32_utf8_to_wide(line, NULL, 0);
	STARTUPINFOW with;
	BOOL ok = FALSE;
	memset(&with, 0, sizeof with);
	with.cb = (DWORD)sizeof with;
	with.dwFlags = si->dwFlags;
	with.hStdInput = si->hStdInput;
	with.hStdOutput = si->hStdOutput;
	with.hStdError = si->hStdError;
	wide = n > 0 ? (wchar_t *)malloc((size_t)n * sizeof *wide) : NULL;
	if (program && wide && win32_utf8_to_wide(line, wide, n) > 0)
		ok = CreateProcessW(program, wide, NULL, NULL, TRUE, flags, NULL, NULL, &with, pi);
	free(wide);
	free(heap);
	return ok;
#endif
}

/* run the child program whose NUL-separated argv sits in LEN bytes at EA -> exit status (>= 0), or -1 on failure */
int32_t CTIL_N(host_exec_run)(uint32_t ea, uint32_t len)
{
	char name[EXEC_BYTES], line[EXEC_LINE];
	STARTUPINFOA si;
	PROCESS_INFORMATION pi;
	DWORD code = 1;
	int ended;
	if (!exec_args(ea, len, name, line))
		return -1;
	fflush(stdout);
	fflush(stderr);
	memset(&si, 0, sizeof si);
	si.cb = (DWORD)sizeof si;
	memset(&pi, 0, sizeof pi);
	if (!win32_create_process(name, line, 0, &si, &pi))
		return -1;
	ended = WaitForSingleObject(pi.hProcess, INFINITE) == WAIT_OBJECT_0 && GetExitCodeProcess(pi.hProcess, &code);
	CloseHandle(pi.hThread);
	CloseHandle(pi.hProcess);
	return ended ? (int32_t)(code & 0x7FFFFFFFu) : -1;
}

/* children beside this program (src/lib/hosts.lisp): a slot's process, NULL for none, the end of its pipe, and the job
 * that holds what it starts too (Windows 2000 and on: without jobs the child alone is stopped) */
enum { CHILD_SLOTS = 4 }; /* hosts.lisp's child-slots */
static struct {
	HANDLE process, pipe, job;
} children[CHILD_SLOTS];

static FARPROC job_call(const char *name) { return GetProcAddress(GetModuleHandleA("kernel32.dll"), name); }

int32_t CTIL_N(host_child_start)(uint32_t slot, uint32_t ea, uint32_t len)
{
	char name[EXEC_BYTES], line[EXEC_LINE];
	SECURITY_ATTRIBUTES sa = {sizeof sa, NULL, TRUE};
	STARTUPINFOA si;
	PROCESS_INFORMATION pi;
	HANDLE out, in, none;
	BOOL ok;
	HANDLE(WINAPI * make)(LPSECURITY_ATTRIBUTES, LPCSTR);
	BOOL(WINAPI * assign)(HANDLE, HANDLE);
	FARPROC f;
	if (slot >= CHILD_SLOTS || !exec_args(ea, len, name, line))
		return -1;
	if (children[slot].process)
		return -2;
	if (!CreatePipe(&in, &out, &sa, 0))
		return -1;
	SetHandleInformation(in, HANDLE_FLAG_INHERIT, 0);
	none = CreateFileA("NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
	memset(&si, 0, sizeof si);
	si.cb = (DWORD)sizeof si;
	si.dwFlags = STARTF_USESTDHANDLES;
	si.hStdInput = none;
	si.hStdOutput = si.hStdError = out;
	memset(&pi, 0, sizeof pi);
	fflush(stdout);
	fflush(stderr);
	ok = win32_create_process(name, line, CREATE_SUSPENDED | CREATE_NO_WINDOW, &si, &pi);
	CloseHandle(out);
	if (none != INVALID_HANDLE_VALUE)
		CloseHandle(none);
	if (!ok) {
		CloseHandle(in);
		return -1;
	}
	children[slot].job = NULL;
	f = job_call("CreateJobObjectA");
	memcpy(&make, &f, sizeof make);
	f = job_call("AssignProcessToJobObject");
	memcpy(&assign, &f, sizeof assign);
	if (make && assign && (children[slot].job = make(NULL, NULL)) != NULL && !assign(children[slot].job, pi.hProcess)) {
		CloseHandle(children[slot].job);
		children[slot].job = NULL;
	}
	ResumeThread(pi.hThread);
	CloseHandle(pi.hThread);
	children[slot].process = pi.hProcess;
	children[slot].pipe = in;
	return 0;
}

int32_t CTIL_N(host_child_read)(uint32_t slot, uint32_t ea, uint32_t max)
{
	uint8_t buf[4096];
	DWORD there = 0, n = 0;
	if (slot >= CHILD_SLOTS || !children[slot].process || max == 0 || max > CTIL_N(mem_room)(ea))
		return -1;
	if (!PeekNamedPipe(children[slot].pipe, NULL, 0, NULL, &there, NULL))
		return -1; /* every writer has closed it */
	if (there == 0)
		return 0;
	there = there < max ? there : max;
	if (!ReadFile(children[slot].pipe, buf, there < sizeof buf ? there : (DWORD)sizeof buf, &n, NULL) || n == 0)
		return -1;
	CTIL_N(mem_copy_to)(ea, buf, n);
	return (int32_t)n;
}

int32_t CTIL_N(host_child_end)(uint32_t slot)
{
	DWORD code = 0;
	int ended;
	if (slot >= CHILD_SLOTS || !children[slot].process)
		return -1;
	CloseHandle(children[slot].pipe);
	ended = WaitForSingleObject(children[slot].process, INFINITE) == WAIT_OBJECT_0 &&
		GetExitCodeProcess(children[slot].process, &code);
	CloseHandle(children[slot].process);
	if (children[slot].job)
		CloseHandle(children[slot].job);
	children[slot].process = NULL;
	return ended ? (int32_t)(code & 0x7FFFFFFFu) : -1;
}

void CTIL_N(host_child_stop)(uint32_t slot)
{
	BOOL(WINAPI * end)(HANDLE, UINT);
	FARPROC f;
	if (slot >= CHILD_SLOTS || !children[slot].process)
		return;
	f = job_call("TerminateJobObject");
	memcpy(&end, &f, sizeof end);
	/* 128 + SIGTERM, as a shell says it */
	if (children[slot].job && end)
		end(children[slot].job, 143);
	else
		TerminateProcess(children[slot].process, 143);
}

/* chmod is a no-op on Windows (src/lib/hosts.lisp) */
#ifndef CTIL_HOST_BODY_HOST_FILE_CHMOD_EXEC
int32_t CTIL_N(host_file_chmod_exec)(uint32_t path, uint32_t len)
{
	(void)path;
	(void)len;
	return 0;
}
#endif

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
	f = win32_fopen(CTIL_N(argv)[i + 1], "rb");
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

/* the setting NAME becomes VALUE, OPTION's (NULL: the run's): the store alone, which every resolute on Windows reads */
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

static char fresh_dir[1024];

static void fresh_remove_tree(const char *dir)
{
	size_t dlen = strlen(dir);
	char *pat = (char *)malloc(dlen + 3u);
	char fname[1024];
	WIN32_FIND_DATAW fd;
	HANDLE h;
	if (!pat)
		return;
	memcpy(pat, dir, dlen);
	memcpy(pat + dlen, "/*", 3u);
	h = win32_find_first(pat, &fd);
	free(pat);
	if (h != INVALID_HANDLE_VALUE) {
		do {
			int fn = WideCharToMultiByte(CP_UTF8, 0, fd.cFileName, -1, fname, sizeof fname, NULL, NULL);
			size_t nlen;
			char *sub;
			if (fn <= 0 || !strcmp(fname, ".") || !strcmp(fname, ".."))
				continue;
			nlen = (size_t)(fn - 1);
			sub = (char *)malloc(dlen + 1u + nlen + 1u);
			if (!sub)
				continue;
			memcpy(sub, dir, dlen);
			sub[dlen] = '/';
			memcpy(sub + dlen + 1u, fname, nlen + 1u);
			if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
				fresh_remove_tree(sub);
			else
				win32_delete_file(sub);
			free(sub);
		} while (FindNextFileW(h, &fd));
		FindClose(h);
	}
	win32_remove_directory(dir);
}

static void fresh_remove(void)
{
	if (fresh_dir[0])
		fresh_remove_tree(fresh_dir);
}

int32_t CTIL_N(host_setting_fresh_dir)(const char *name)
{
	char kname[SETTING_NAME_MAX], tmp[768];
	DWORD n;
	unsigned k;
	if (fresh_dir[0])
		return -1;
	n = win32_temp_path(tmp, sizeof tmp);
	if (n == 0 || n >= sizeof tmp)
		snprintf(tmp, sizeof tmp, ".");
	while (n > 0 && (tmp[n - 1] == '\\' || tmp[n - 1] == '/'))
		tmp[--n] = 0;
	for (k = 0; k < 64; k++) {
		snprintf(fresh_dir, sizeof fresh_dir, "%s/%s-fs-%lu-%lu-%u", tmp, CTIL_NAME,
			 (unsigned long)GetCurrentProcessId(), (unsigned long)GetTickCount(), k);
		if (win32_create_directory(fresh_dir, NULL)) {
			atexit(fresh_remove);
			return setting_keep(ctil_kit_name(name, kname, sizeof kname), NULL, fresh_dir);
		}
	}
	fresh_dir[0] = 0;
	return -1;
}

int32_t CTIL_N(host_setting_set)(const char *name, uint32_t ea, uint32_t len)
{
	char kname[SETTING_NAME_MAX], val[4096];
	if (!guest_string(ea, len, val, sizeof val))
		return -1;
	return setting_keep(ctil_kit_name(name, kname, sizeof kname), NULL, val);
}

void CTIL_N(host_exit_status)(int32_t status)
{
	exit_status = (int)status;
}

#ifndef CTIL_HOST_BODY_HOST_STOP_REQUESTED
int32_t CTIL_N(host_stop_requested)(void)
{
	return 0;
}
#endif

#ifndef CTIL_NO_MAIN
/* the entry the description defines with (define-entry ... "main" ...) */
void CTIL_N(main)(void);

int main(int argc, char **argv)
{
	/* a drive with no disk in it answers with an error, and not with a box of the system's that waits for a press */
	SetErrorMode(SEM_FAILCRITICALERRORS);
	if (mem_map() != 0) {
		fprintf(stderr, CTIL_NAME ": VirtualAlloc of guest memory failed (error %lu)\n",
			(unsigned long)GetLastError());
		return 1;
	}
	win32_utf8_argv(&argc, &argv);
	CTIL_N(argc) = argc;
	CTIL_N(argv) = argv;
#ifdef CTIL_WIN32_9X
	/* the timer at 1 ms, which host_sleep_usec's Sleep and the deadline wait's price (src/hostisa/platform/win32.lisp)
	   are measured at: on the D600 (Windows 98 SE) Sleep(1) took up to 1.43 ms without it, 1.01 ms with it */
	timeBeginPeriod(1);
#endif
	CTIL_N(fpu_init)();
	CTIL_N(main)();
	fflush(stdout);
	return exit_status;
}
#endif

/* ---- independent loops' workers (unix.h: host_par_for / host_par_worker) ---- */
static SRWLOCK par_lock = SRWLOCK_INIT;
static SRWLOCK par_mu = SRWLOCK_INIT;
static CONDITION_VARIABLE par_go = CONDITION_VARIABLE_INIT;
static CONDITION_VARIABLE par_idle = CONDITION_VARIABLE_INIT;
static uint32_t par_workers;
static uint64_t par_gen;
static uint32_t par_busy;
static ctil_par_fn par_job_fn;
static void *par_job_ctx;
static uint32_t par_job_n, par_next;
static __thread uint32_t par_me;
static __thread uint32_t par_inside;

static void par_run(ctil_par_fn fn, void *ctx, uint32_t n)
{
	uint32_t i;
	par_inside = 1;
	while ((i = __atomic_fetch_add(&par_next, 1, __ATOMIC_RELAXED)) < n)
		fn(ctx, i);
	par_inside = 0;
}

static DWORD WINAPI par_worker_main(LPVOID arg)
{
	uint64_t seen = 0;
	par_me = (uint32_t)(uintptr_t)arg;
	AcquireSRWLockExclusive(&par_mu);
	for (;;) {
		while (par_gen == seen)
			SleepConditionVariableSRW(&par_go, &par_mu, INFINITE, 0);
		seen = par_gen;
		ReleaseSRWLockExclusive(&par_mu);
		par_run(par_job_fn, par_job_ctx, par_job_n);
		AcquireSRWLockExclusive(&par_mu);
		if (--par_busy == 0)
			WakeConditionVariable(&par_idle);
	}
	return 0;
}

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
		SYSTEM_INFO si;
		GetSystemInfo(&si);
		w = (long)si.dwNumberOfProcessors;
		if (w <= 0)
			w = 1;
	}
	if (w > CTIL_PAR_WORKERS_MAX)
		w = CTIL_PAR_WORKERS_MAX;
	size = (uint32_t)w;
	return size;
}

static void par_make(uint32_t w)
{
	uint32_t k;
	par_workers = 1;
	for (k = 1; k < w; k++) {
		HANDLE h = CreateThread(NULL, 0, par_worker_main, (LPVOID)(uintptr_t)k, 0, NULL);
		if (h) {
			CloseHandle(h);
			par_workers++;
		}
	}
}

void CTIL_N(host_par_for)(ctil_par_fn fn, void *ctx, uint32_t n)
{
	uint32_t i;
	if (n == 0)
		return;
	if (par_inside || n == 1) {
		uint32_t was = par_inside;
		par_inside = 1;
		for (i = 0; i < n; i++)
			fn(ctx, i);
		par_inside = was;
		return;
	}
	AcquireSRWLockExclusive(&par_lock);
	if (par_workers == 0)
		par_make(par_size());
	if (par_workers == 1) {
		ReleaseSRWLockExclusive(&par_lock);
		par_next = 0;
		par_run(fn, ctx, n);
		return;
	}
	AcquireSRWLockExclusive(&par_mu);
	par_job_fn = fn;
	par_job_ctx = ctx;
	par_job_n = n;
	par_next = 0;
	par_busy = par_workers - 1;
	par_gen++;
	WakeAllConditionVariable(&par_go);
	ReleaseSRWLockExclusive(&par_mu);
	par_run(fn, ctx, n);
	AcquireSRWLockExclusive(&par_mu);
	while (par_busy != 0)
		SleepConditionVariableSRW(&par_idle, &par_mu, INFINITE, 0);
	ReleaseSRWLockExclusive(&par_mu);
	ReleaseSRWLockExclusive(&par_lock);
}

uint32_t CTIL_N(host_par_worker)(void)
{
	return par_me;
}

/* the abstract window state: its transitions and the none back end (the others in their own file) */
#include "../window/window.c"

/* the frame's one deadline wait, driven by the build's command-ISA table (docs/hostisa.md) */
#include "../common/hostframe.h"
#include "framewait.h"
