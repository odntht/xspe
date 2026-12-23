/* scrguest.h - host_scr_put_guest: pixels of guest memory into the picture begun, screen.h's for a program with guest
 * memory.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The room is asked once and the memory once for each stretch that lies together, so a pixel is a load, a turn of its
 * bytes and a store. In a loop of host_scr_put the compiler has to read the screen's struct again after each store.
 */
#ifndef CTIL_SCRGUEST_H
#define CTIL_SCRGUEST_H

#include <string.h>

#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
#define CTIL_SCR_BE 1
#else
#define CTIL_SCR_BE 0
#endif

/* M pixels at P, four bytes R G B A each, into the window's words at TO: B G R X from the low byte, or R G B X. A loop for
 * each order, so that no pixel asks for it */
static inline void CTIL_N(scr_from_bytes)(uint32_t *to, const uint8_t *p, size_t m, uint32_t bgrx)
{
	size_t j = 0; /* as wide as an address: one that wraps at 32 bits is worked out anew for each pixel */
	uint32_t v;
	if (bgrx) {
#if CTIL_SCR_BE && UINTPTR_MAX > 0xFFFFFFFFu
		/* two a store, and it lies on 8 bytes, which a PS3's video memory wants. A turn of both by a byte is each one's
		   turn but for X, where the other's A comes */
		uint64_t w;
		for (; j < m && ((uintptr_t)(to + j) & 7); j++) {
			memcpy(&v, p + 4 * j, 4);
			to[j] = v >> 8 | v << 24;
		}
		for (; j + 2 <= m; j += 2) {
			memcpy(&w, p + 4 * j, 8);
			w = w >> 8 | w << 56;
			memcpy(to + j, &w, 8);
		}
#endif
		for (; j < m; j++) {
			memcpy(&v, p + 4 * j, 4);
			to[j] = CTIL_SCR_BE ? v >> 8 | v << 24 : CTIL_WIN_PIC(v);
		}
	} else
		for (; j < m; j++) {
			memcpy(&v, p + 4 * j, 4);
			to[j] = CTIL_SCR_BE ? __builtin_bswap32(v) : v;
		}
}

/* N pixels from pixel I on, out of guest memory at EA */
static inline void CTIL_N(host_scr_put_guest)(uint32_t i, uint32_t ea, uint32_t n)
{
	const struct ctil_screen *s = &CTIL_N(scr);
	uint32_t k = 0, m, bgrx = s->bgrx;
#if CTIL_SCR_SPLIT
	int span = !s->split;
#else
	int span = 1;
#endif
	if (span && i <= s->cap && n <= s->cap - i) {
		while (k < n) {
			uint32_t at = ea + 4 * k;
			const uint8_t *p;
			/* to the end of the page, which a table of aliased pages has in one piece; all of it with no table */
			m = CTIL_SOFT_ALIAS ? (4096u - (at & 4095u)) / 4 : n - k;
			m = m < n - k ? m : n - k;
			if (m == 0 || m > 0x3FFFFFFFu || !CTIL_MEM_FITS(at, 4 * m))
				break;
			p = CTIL_N(mem_span)(at, 4 * m);
			if (!CTIL_MEM_SPAN_OK(p))
				break;
			CTIL_N(scr_from_bytes)(s->pix + i + k, p, m, bgrx);
			k += m;
		}
	}
	/* what is left lies in no one piece, there or here */
	for (; k < n; k++) {
		uint32_t v = CTIL_N(host_mem_read32)(ea + 4 * k);
		CTIL_N(host_scr_put)(i + k, __builtin_bswap32(v));
	}
}

#endif
