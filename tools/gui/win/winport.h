/* SPDX-License-Identifier: GPL-3.0-or-later
   win/winport.h: the POSIX names that the GUIs use and that Windows' C library (MinGW-w64's, the UCRT's) lacks,
   implemented in winport.c. port.h includes it on Windows only; the folder win/ is on the include path there,
   with the POSIX headers that Windows has not (sys/utsname.h, sys/wait.h, fnmatch.h, glob.h, poll.h). */
#ifndef GUI_WINPORT_H
#define GUI_WINPORT_H

#include <io.h>
#include <stddef.h>
#include <stdio.h>
#include <sys/types.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

/* the path's absolute form, with / between its names; NULL when it does not exist */
char *realpath(const char *path, char *resolved);
int setenv(const char *name, const char *value, int overwrite);
int unsetenv(const char *name);
char *strndup(const char *s, size_t n);
/* POSIX's rename takes the place of a file that is there; Windows' own refuses it */
int win_rename(const char *from, const char *to);
#define rename(from, to) win_rename(from, to)
#define fsync(fd) _commit(fd)
/* no symbolic links: a link is not made, and none is read */
int symlink(const char *target, const char *path);
ssize_t readlink(const char *path, char *buf, size_t size);
#define lstat stat
#ifndef S_ISLNK
#define S_ISLNK(m) 0
#endif

enum { _SC_NPROCESSORS_ONLN = 1, _SC_PHYS_PAGES, _SC_PAGESIZE };
long sysconf(int name);

#endif
