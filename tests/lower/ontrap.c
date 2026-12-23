/* ontrap.c - the abort of a trap, said and turned into an ordinary end, so that ontrap.lisp's output can be compared.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include <signal.h>
#include <unistd.h>

static void aborted(int sig)
{
	static const char said[] = "aborted\n";
	(void)sig;
	_exit(write(1, said, sizeof said - 1) == (ssize_t)(sizeof said - 1) ? 0 : 1);
}

__attribute__((constructor)) static void say_aborts(void)
{
	signal(SIGABRT, aborted);
}
