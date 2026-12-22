/* trap.c - the last words: a trap ends the run with what, where and the calls that led there in the log. With HOLE, an access where guest memory has no part.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"

__attribute__((noinline)) static void deep(uint32_t n)
{
	if (n)
		deep(n - 1);
	else
#ifdef HOLE
		CTIL_N(host_mem_write8)(0x04000123u, 1);
#else
		CTIL_N(trap)("the index is out of range", "a test");
#endif
	lv2_ticks();
}

void CTIL_N(main)(void)
{
	lv2_puts("a line without its end");
	deep(3);
	lv2_puts("went on\n");
	check_end("trap");
}
