/* SPDX-License-Identifier: GPL-3.0-or-later
 * start.c - the start of an executable that xcc -o makes (R3, tests/xcc/exec.cmake): argument 0, the
 * environment (HOME, which the test sets, and an XDG_ name it does not set), a thread-local object with its
 * initial value and two of a function's own, the functions of atexit in their order, and exit from a function
 * below main with its status. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static _Thread_local int counter = 40;

static void last(void) { printf("start: atexit 1\n"); }
static void first(void) { printf("start: atexit 2\n"); }

static void leave(int status)
{
	static _Thread_local int one = 1;
	static _Thread_local int calls;

	counter += one + ++calls;
	printf("start: counter %d\n", counter);
	exit(status);
}

int main(int argc, char **argv)
{
	const char *home = getenv("HOME");
	const char *slash = strrchr(argv[0], '/');

	printf("start: argv[0] %s, argc %d, HOME %s, XDG_XCC_START_NONE %s\n", slash ? slash + 1 : argv[0], argc,
	       home ? home : "(none)", getenv("XDG_XCC_START_NONE") ? "set" : "unset");
	atexit(last);
	atexit(first);
	leave(23);
	return 0;
}
