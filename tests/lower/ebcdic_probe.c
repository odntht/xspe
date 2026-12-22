/* ebcdic_probe.c - compiled with -fexec-charset=IBM1047 alongside the lowered test C.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "ebcdic_probe.h"

/* Returns raw bytes of C string literals compiled in the kit's execution charset so the
 * test verifies IBM-1047 EBCDIC literals are genuinely active ('A'=0xC1, 'J'=0xD1,
 * 'S'=0xE2, '0'=0xF0, '\t'=0x05) while guest memory remains pure ASCII. */
uint32_t CTIL_N(host_ebcdic_lit_byte)(uint32_t idx)
{
	static const unsigned char probe[] = "AJS0\t";
	return idx < 5u ? (uint32_t)probe[idx] : (uint32_t)CTIL_EXEC_EBCDIC;
}
