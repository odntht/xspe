/* cut.h - included before each file of rename.c's second build: the power goes after a number of changes to the disk.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#if !defined(XSPE_TESTS_LV2_CUT_H) && !defined(__ASSEMBLER__) /* (the program has an assembly file too) */
#define XSPE_TESTS_LV2_CUT_H

#include "lv2sc.h"

extern int32_t cut_after; /* the renames and removals that still happen, -1: all */

static inline int64_t cut_sc(uint64_t nr, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f,
			     uint64_t g, uint64_t h)
{
	int change = nr == LV2_NR_sys_fs_rename || nr == LV2_NR_sys_fs_unlink;
	int64_t r;
	if (change && !cut_after)
		return (int32_t)0x8001002B; /* EIO */
	r = lv2_sc(nr, a, b, c, d, e, f, g, h);
	if (change && !r && cut_after > 0)
		cut_after--;
	return r;
}
#define lv2_sc cut_sc

#endif
