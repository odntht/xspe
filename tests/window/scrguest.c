/* scrguest.c - pixels of guest memory put on the screen in one call (scrguest.h) are those that a put of each one gives:
 * from an odd pixel on, over pages that lie apart, past the picture's room, into a split screen, in both byte orders.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "ctilrt.h"

/* guest memory as unix.h has it: 16 pages, those of AWAY in no one piece with the others */
enum { PAGES = 16, ROOM = 3000 };
static uint8_t memory[PAGES * 4096];
static uint32_t away;
#define CTIL_SOFT_ALIAS 1
#define CTIL_MEM_FITS(ea, n) ((ea) <= sizeof memory - (n))
#define CTIL_MEM_SPAN_OK(p) ((p) != NULL)
static uint8_t *CTIL_N(mem_span)(uint32_t ea, uint32_t n)
{
	return n > 4096u - (ea & 4095u) || away >> (ea >> 12) & 1 ? NULL : memory + ea;
}
/* the four bytes as a big-endian word, which guest memory is read as */
static uint32_t CTIL_N(host_mem_read32)(uint32_t ea)
{
	uint32_t v = 0, k;
	for (k = 0; k < 4; k++)
		v = v << 8 | memory[(ea + k) % sizeof memory];
	return v;
}

#include "screen.h"

struct ctil_screen CTIL_N(scr);
static uint32_t far_at[8192], fars;

void CTIL_N(scr_put_far)(uint32_t i, uint32_t rgba)
{
	if (i < 8192)
		far_at[i] = rgba;
	fars++;
}

int main(void)
{
	struct ctil_screen *s = &CTIL_N(scr);
	static uint32_t one[ROOM + 2], each[ROOM + 2], far_one[8192];
	static const uint32_t starts[] = { 0, 1, 2, 7 }, eas[] = { 0, 4, 4092, 4094, 12289, 40000 }, ns[] = { 0, 1, 2, 3, 1023, 1025, 2500, 4000 };
	static const uint32_t aways[] = { 0, 1u << 1, 1u << 3 | 1u << 10, 0xFFFF };
	uint32_t a, b, c, d, bgrx, split, k, bad = 0, runs = 0, fars_one;
	for (k = 0; k < sizeof memory; k++)
		memory[k] = (uint8_t)(k * 2654435761u >> 24);
	for (split = 0; split < 2; split++)
		for (bgrx = 0; bgrx < 2; bgrx++)
			for (a = 0; a < 4; a++)
				for (b = 0; b < 6; b++)
					for (c = 0; c < 8; c++)
						for (d = 0; d < 4; d++) {
							memset(s, 0, sizeof *s);
							s->cap = ROOM;
							s->bgrx = bgrx;
							s->split = split;
							s->width = 50;
							s->span[0] = (struct ctil_scr_span){ NULL, 0, 0, 50, 20, 200 };
							s->span[1] = (struct ctil_scr_span){ NULL, 10, 25, 30, 20, 120 };
							away = aways[d];
							memset(one, 0xEE, sizeof one);
							memset(each, 0xEE, sizeof each);
							memset(far_at, 0, sizeof far_at);
							fars = 0;
							s->pix = one;
							s->span[0].dst = (uint8_t *)one;
							s->span[1].dst = (uint8_t *)(one + 1500);
							CTIL_N(host_scr_put_guest)(starts[a], eas[b], ns[c]);
							memcpy(far_one, far_at, sizeof far_one);
							fars_one = fars;
							memset(far_at, 0, sizeof far_at);
							fars = 0;
							s->pix = each;
							s->span[0].dst = (uint8_t *)each;
							s->span[1].dst = (uint8_t *)(each + 1500);
							for (k = 0; k < ns[c]; k++)
								CTIL_N(host_scr_put)(starts[a] + k, __builtin_bswap32(CTIL_N(host_mem_read32)(eas[b] + 4 * k)));
							runs++;
							if (memcmp(one, each, sizeof one) || memcmp(far_one, far_at, sizeof far_one) || fars_one != fars) {
								if (bad++ < 5)
									printf("FAIL split %u bgrx %u from %u, memory %u, %u pixels, pages away %X\n",
									       split, bgrx, starts[a], eas[b], ns[c], away);
							}
						}
	printf("%u of %u runs differ\n", bad, runs);
	return bad != 0;
}
