/* SPDX-License-Identifier: GPL-3.0-or-later
   port.h: the system's names beside C99's, included first. The GUI uses POSIX.1-2008 and the counts of the CPUs
   and of the memory (sysconf), which the BSDs give by default and glibc with _GNU_SOURCE. */
#ifndef GUI_PORT_H
#define GUI_PORT_H
/* a disk's image is over 2 GiB: stat and fopen for it also where a long has 32 bits (glibc, bionic, MinGW-w64) */
#ifndef _FILE_OFFSET_BITS
#define _FILE_OFFSET_BITS 64
#endif
#if defined(__linux__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#elif !defined(__FreeBSD__) && !defined(__NetBSD__) && !defined(__OpenBSD__) && !defined(__DragonFly__) && \
	!defined(__APPLE__)
#ifndef _XOPEN_SOURCE
#define _XOPEN_SOURCE 700
#endif
#endif
/* Windows: the POSIX names its C library lacks (win/winport.h; win/ is on the include path there) */
#ifdef _WIN32
#include "winport.h"
#endif

#include <stddef.h>

/* a path's syntax (front.c, sync.c): '/' separates; on Windows and MS-DOS '\' too, and a root may start with a
   drive's "X:". DOS says which: GUI_PATH_DOS on this system, either in tests/pathtest.c */
#if defined(_WIN32) || defined(__DJGPP__)
#define GUI_PATH_DOS 1
#else
#define GUI_PATH_DOS 0
#endif
static inline int path_sep(char c, int dos)
{
	return c == '/' || (dos && c == '\\');
}
/* the length of P's root: "/", and with DOS "\", "X:", "X:/" or "X:\"; 0 when P is relative */
static inline size_t path_root(const char *p, int dos)
{
	size_t n = 0;
	if (dos && ((p[0] >= 'A' && p[0] <= 'Z') || (p[0] >= 'a' && p[0] <= 'z')) && p[1] == ':')
		n = 2;
	if (path_sep(p[n], dos))
		n++;
	return n;
}
/* P split at its last name: *PARENT the length of its folder (its root kept, as "/" of "/a" or "C:\" of "C:\a";
   0 for a name alone, the current folder), *NAME where the last name starts -> where it ends, the separators
   after it (past the root) left out */
static inline size_t path_split(const char *p, int dos, size_t *parent, size_t *name)
{
	size_t root = path_root(p, dos), end = root;
	while (p[end])
		end++;
	while (end > root && path_sep(p[end - 1], dos))
		end--;
	size_t s = end;
	while (s > root && !path_sep(p[s - 1], dos))
		s--;
	*name = s;
	while (s > root && path_sep(p[s - 1], dos))
		s--;
	*parent = s;
	return end;
}
#endif
