/* check.h - the lv2 resolute's test programs: each is the machine of a kit of its own (kit_main), linked with
 * tools/ctil/resolute/lv2 and run in the PS3's kit. A check that fails says its line and what was there.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef XSPE_TESTS_LV2_CHECK_H
#define XSPE_TESTS_LV2_CHECK_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "lv2.h"
#include "lv2core.h"

static __attribute__((unused)) uint32_t check_failed;

#define CHECK(ok, got)                                                                                                 \
	do {                                                                                                           \
		if (!(ok)) {                                                                                           \
			check_failed++;                                                                                \
			lv2_puts("line ");                                                                             \
			CTIL_N(host_write_udec)(__LINE__);                                                             \
			lv2_puts(": not " #ok ": ");                                                                   \
			CTIL_N(host_write_hex)((uint64_t)(got), 16);                                                   \
			lv2_putc('\n');                                                                                \
		}                                                                                                      \
	} while (0)

static inline void check_end(const char *name)
{
	lv2_puts(name);
	lv2_puts(check_failed ? ": FAIL\n" : ": PASS\n");
	CTIL_N(host_exit_status)(check_failed ? 1 : 0);
}

/* S at guest EA -> its length */
static inline uint32_t guest_put(uint32_t ea, const char *s)
{
	uint32_t n = (uint32_t)strlen(s);
	CTIL_N(host_mem_put)((const uint8_t *)s, ea, n);
	return n;
}

#endif
