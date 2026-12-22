/* djgpp.c - minimal hosted C99/DJGPP resolute for standalone CLI tools (xcc).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Unlike tools/ctil/resolute/dos/dos.c (which runs freestanding under XSPE.COM),
 * dist.sh builds DOS XCC.EXE with DJGPP's hosted DPMI runtime (crt0/libc.a and
 * main()). This file provides the CLI host surface xcc imports over standard C99
 * stdio/stdlib plus DJGPP's spawnvp when __DJGPP__ is defined.
 */
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifdef __DJGPP__
#include <process.h>
#endif

#include "ctilrt.h"
#include "cpuidrt.h"
#include "unix.h"

#ifndef CTIL_MEM_SIZE
#define CTIL_MEM_SIZE (256u * 1024u * 1024u)
#endif

uint8_t *CTIL_N(mem);
uint8_t *CTIL_N(wmem);
struct CTIL_N(rec_counts) CTIL_N(rec_counts_mine);
struct CTIL_N(lcode_thread) CTIL_N(lcode_mine);

static int saved_argc;
static char **saved_argv;
static int exit_code;
static int console_err;

#define DJGPP_FILE_MAX 64
static FILE *open_files[DJGPP_FILE_MAX];

static int guest_path(uint32_t ea, uint32_t len, char *out, size_t cap)
{
	if (len == 0 || (size_t)len >= cap || (uint64_t)ea + len > (uint64_t)CTIL_MEM_SIZE)
		return 0;
	memcpy(out, CTIL_N(mem) + ea, len);
	out[len] = '\0';
	return 1;
}

#if CTIL_KIT_EBCDIC != CTIL_EXEC_EBCDIC
void CTIL_N(trap_host)(const char *what, const char *where)
{
	fprintf(stderr, "trap: %s (%s)\n", what ? what : "error", where ? where : "?");
	exit(1);
}
#endif

void CTIL_N(trap)(const char *what, const char *where)
{
	char wbuf[256], lbuf[256];
	fprintf(stderr, "trap: %s (%s)\n", what ? ctil_kit_str(what, wbuf, sizeof wbuf) : "error",
		where ? ctil_kit_str(where, lbuf, sizeof lbuf) : "?");
	exit(1);
}

void CTIL_N(host_mem_outside)(uint32_t ea)
{
	fprintf(stderr, "trap: guest memory access 0x%08x outside window (0x%08x)\n",
		(unsigned)ea, (unsigned)CTIL_MEM_SIZE);
	exit(1);
}

void CTIL_N(host_mem_get_wrapped)(uint8_t *dst, uint32_t ea, uint32_t n)
{
	uint32_t i;
	for (i = 0; i < n; i++) {
		uint32_t a = (uint32_t)(ea + i);
		if (a >= (uint32_t)CTIL_MEM_SIZE)
			CTIL_N(host_mem_outside)(a);
		dst[i] = CTIL_N(mem)[a];
	}
}

void CTIL_N(host_mem_put_wrapped)(const uint8_t *src, uint32_t ea, uint32_t n)
{
	uint32_t i;
	for (i = 0; i < n; i++) {
		uint32_t a = (uint32_t)(ea + i);
		if (a >= (uint32_t)CTIL_MEM_SIZE)
			CTIL_N(host_mem_outside)(a);
		CTIL_N(mem)[a] = src[i];
	}
}

#ifndef CTIL_HOST_BODY_HOST_CONSOLE_ERROR
void CTIL_N(host_console_error)(uint8_t on) { console_err = on ? 1 : 0; }
#endif

void CTIL_N(host_exit_status)(int32_t status) { exit_code = (int)status; }

void CTIL_N(host_write_host_string)(const char *s)
{
	fputs(s, console_err ? stderr : stdout);
}

void CTIL_N(host_write_buf)(const char *s, uint32_t n)
{
	FILE *out = console_err ? stderr : stdout;
	if (n == 0)
		return;
#if CTIL_KIT_EBCDIC == CTIL_EXEC_EBCDIC
	(void)fwrite(s, 1, n, out);
#else
	for (uint32_t i = 0; i < n; i++)
		putc((int)ctil_kit_to_host_byte((uint8_t)s[i]), out);
#endif
}

void CTIL_N(host_write_bytes)(uint32_t ea, uint32_t len)
{
	FILE *out = console_err ? stderr : stdout;
	if (len == 0 || (uint64_t)ea + len > (uint64_t)CTIL_MEM_SIZE)
		return;
#if !CTIL_EXEC_EBCDIC
	(void)fwrite(CTIL_N(mem) + ea, 1, len, out);
#else
	for (uint32_t i = 0; i < len; i++)
		putc((int)ctil_guest_to_host_byte(CTIL_N(mem)[ea + i]), out);
#endif
}

int32_t CTIL_N(host_arg)(uint32_t i, uint32_t ea, uint32_t max)
{
	size_t n;
	if ((int64_t)i + 1 >= saved_argc || saved_argv[i + 1] == NULL)
		return -1;
	n = strlen(saved_argv[i + 1]);
	if (n > max)
		n = max;
	if ((uint64_t)ea + n > (uint64_t)CTIL_MEM_SIZE)
		n = (size_t)((uint64_t)CTIL_MEM_SIZE - ea);
	memcpy(CTIL_N(mem) + ea, saved_argv[i + 1], n);
	return (int32_t)n;
}

int32_t CTIL_N(host_program)(uint32_t ea, uint32_t max)
{
	size_t n;
	if (saved_argc < 1 || saved_argv[0] == NULL)
		return -1;
	n = strlen(saved_argv[0]);
	if (n > max)
		n = max;
	if ((uint64_t)ea + n > (uint64_t)CTIL_MEM_SIZE)
		n = (size_t)((uint64_t)CTIL_MEM_SIZE - ea);
	memcpy(CTIL_N(mem) + ea, saved_argv[0], n);
	return (int32_t)n;
}

int32_t CTIL_N(host_self_dir)(uint32_t ea, uint32_t max)
{
	const char *p, *slash = NULL;
	size_t n;
	if (saved_argc < 1 || saved_argv[0] == NULL)
		return -1;
	for (p = saved_argv[0]; *p; p++) {
		if (*p == '/' || *p == '\\')
			slash = p;
	}
	if (!slash)
		return -1;
	n = (size_t)(slash - saved_argv[0]);
	if (n == 0)
		n = 1;
	if (n > max || (uint64_t)ea + n > (uint64_t)CTIL_MEM_SIZE)
		return -1;
	memcpy(CTIL_N(mem) + ea, saved_argv[0], n);
	return (int32_t)n;
}

uint64_t CTIL_N(host_strtod)(uint32_t ea, uint32_t len, uint32_t single)
{
	char buf[512];
	double d;
	uint64_t u;
	if (!guest_path(ea, len, buf, sizeof buf))
		return 0;
	d = single ? (double)strtof(buf, NULL) : strtod(buf, NULL);
	memcpy(&u, &d, sizeof u);
	return u;
}

int32_t CTIL_N(host_file_open)(uint32_t path, uint32_t len)
{
	char name[1024];
	int h;
	FILE *f;
	if (!guest_path(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < DJGPP_FILE_MAX && open_files[h] != NULL; h++)
		;
	if (h == DJGPP_FILE_MAX)
		return -6;
	f = fopen(name, "rb");
	if (!f)
		return -1;
	open_files[h] = f;
	return h;
}

int32_t CTIL_N(host_file_create)(uint32_t path, uint32_t len)
{
	char name[1024];
	int h;
	FILE *f;
	if (!guest_path(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < DJGPP_FILE_MAX && open_files[h] != NULL; h++)
		;
	if (h == DJGPP_FILE_MAX)
		return -6;
	f = fopen(name, "w+b");
	if (!f)
		return -1;
	open_files[h] = f;
	return h;
}

int32_t CTIL_N(host_file_close)(uint32_t h)
{
	if (h >= DJGPP_FILE_MAX || !open_files[h])
		return -1;
	fclose(open_files[h]);
	open_files[h] = NULL;
	return 0;
}

int64_t CTIL_N(host_file_size)(uint32_t h)
{
	long pos, end;
	if (h >= DJGPP_FILE_MAX || !open_files[h])
		return -1;
	pos = ftell(open_files[h]);
	if (fseek(open_files[h], 0, SEEK_END) != 0)
		return -1;
	end = ftell(open_files[h]);
	(void)fseek(open_files[h], pos, SEEK_SET);
	return (int64_t)end;
}

int64_t CTIL_N(host_file_read)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	size_t got;
	if (h >= DJGPP_FILE_MAX || !open_files[h])
		return -1;
	if ((uint64_t)ea + n > (uint64_t)CTIL_MEM_SIZE)
		return -1;
	if (fseek(open_files[h], (long)off, SEEK_SET) != 0)
		return -1;
	got = fread(CTIL_N(mem) + ea, 1, n, open_files[h]);
	return (int64_t)got;
}

int64_t CTIL_N(host_file_write)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	size_t put;
	if (h >= DJGPP_FILE_MAX || !open_files[h])
		return -1;
	if ((uint64_t)ea + n > (uint64_t)CTIL_MEM_SIZE)
		return -1;
	if (fseek(open_files[h], (long)off, SEEK_SET) != 0)
		return -1;
	put = fwrite(CTIL_N(mem) + ea, 1, n, open_files[h]);
	return (int64_t)put;
}

int32_t CTIL_N(host_file_remove)(uint32_t path, uint32_t len)
{
	char name[1024];
	if (!guest_path(path, len, name, sizeof name))
		return -1;
	return remove(name) == 0 ? 0 : -1;
}

uint32_t CTIL_N(host_file_exec_p)(uint32_t path, uint32_t len)
{
	char name[1024];
	struct stat st;
	if (!guest_path(path, len, name, sizeof name))
		return 0;
	return stat(name, &st) == 0 && !S_ISDIR(st.st_mode) ? 1u : 0u;
}

#ifndef CTIL_HOST_BODY_HOST_FILE_CHMOD_EXEC
int32_t CTIL_N(host_file_chmod_exec)(uint32_t path, uint32_t len)
{
	(void)path;
	(void)len;
	return 0;
}
#endif

#ifndef CTIL_HOST_BODY_HOST_EXEC_RUN
int32_t CTIL_N(host_exec_run)(uint32_t ea, uint32_t len)
{
#ifdef __DJGPP__
	char buf[4096];
	const char *args[32];
	uint32_t pos = 0;
	int argc = 0;
	if (len == 0 || len > sizeof buf || (uint64_t)ea + len > (uint64_t)CTIL_MEM_SIZE)
		return -1;
	memcpy(buf, CTIL_N(mem) + ea, len);
	if (buf[len - 1] != '\0')
		return -1;
	while (pos < len && argc < 31) {
		args[argc++] = buf + pos;
		while (pos < len && buf[pos] != '\0')
			pos++;
		pos++;
	}
	if (argc == 0)
		return -1;
	args[argc] = NULL;
	return (int32_t)spawnvp(P_WAIT, args[0], (char *const *)args);
#else
	(void)ea;
	(void)len;
	return -1;
#endif
}
#endif

/* MS-DOS runs one program at a time (src/lib/hosts.lisp) */
int32_t CTIL_N(host_child_start)(uint32_t slot, uint32_t ea, uint32_t len) { return (void)slot, (void)ea, (void)len, -3; }
int32_t CTIL_N(host_child_read)(uint32_t slot, uint32_t ea, uint32_t max) { return (void)slot, (void)ea, (void)max, -1; }
int32_t CTIL_N(host_child_end)(uint32_t slot) { return (void)slot, -1; }
void CTIL_N(host_child_stop)(uint32_t slot) { (void)slot; }

void CTIL_N(main)(void);

int main(int argc, char **argv)
{
	saved_argc = argc;
	saved_argv = argv;
	CTIL_N(fpu_init)();
	CTIL_N(mem) = (uint8_t *)calloc(1, (size_t)CTIL_MEM_SIZE);
	if (!CTIL_N(mem)) {
		fprintf(stderr, "xcc: out of memory (%u bytes)\n", (unsigned)CTIL_MEM_SIZE);
		return 1;
	}
	CTIL_N(main)();
	free(CTIL_N(mem));
	return exit_code;
}
