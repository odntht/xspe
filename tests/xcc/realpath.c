/* SPDX-License-Identifier: GPL-3.0-or-later */
/* realpath of tools/xcc/libc/proc.c, against the system's: this program, built by xcc and by the system's compiler,
 * prints the same lines in the tree that realpath.cmake makes. Each name is given both ways, into a buffer and with
 * NULL. The directory it runs in is printed as "@". A name past PATH_MAX is not here: POSIX's answer is ENAMETOOLONG,
 * and glibc follows it. */
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char root[PATH_MAX];

static void
show(const char *said, const char *p)
{
	char buf[PATH_MAX], *a, *b;
	size_t n = strlen(root);
	int ea, eb;

	errno = 0;
	a = realpath(p, buf);
	ea = a == NULL ? errno : 0;
	errno = 0;
	b = realpath(p, NULL);
	eb = b == NULL ? errno : 0;
	printf("%s: ", said);
	if (a == NULL)
		printf("errno %d", ea);
	else if (strncmp(a, root, n) == 0)
		printf("@%s", a + n);
	else
		printf("%s", a);
	printf("%s%s\n", a == NULL || a == buf ? "" : " NOT THE BUFFER",
	    ea == eb && (a == NULL || strcmp(a, b) == 0) ? "" : " NULL GIVES ANOTHER");
	free(b);
}

int
main(void)
{
	static const char *const names[] = {
		".", "d/e/f", "./d//e/./f", "d/e/", "d/e/../e/f",	/* no link */
		"d/lf", "up", "up/", "up/e/f", "up/lf", "d/la/f",	/* a link to a file, in the middle, to a whole path */
		"up/..", "up/../d", "d/la/..", "in/f", "in/../lf",	/* .. after a link is the target's parent */
		"/", "//", "/..", "/../.",
		"nothing", "d/nothing", "d/nothing/x", "gone", "gone/x", "",
		"d/e/f/", "d/e/f/.", "d/e/f/..", "d/e/f/x", "d/lf/", "d/lf/x",
		"loop", "loop/x", "self", "a0", "b0"			/* 20 links, and 60 */
	};
	static char big[301];
	size_t i;

	if (realpath(".", root) == NULL)
		return 1;
	for (i = 0; i < sizeof names / sizeof *names; i++)
		show(names[i], names[i]);
	memset(big, 'n', sizeof big - 1);
	show("a name of 300", big);
	show("NULL", NULL);
	return 0;
}
