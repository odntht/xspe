/* screen.h - the screen resolute: a picture in memory shown on the platform (screen.c).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * src/present/vdhosts.lisp's defhosts: the output of a build whose GPU host has no window of its
 * own (XSPE_GPU=sw, i915, sgx, pica; voodoo with no card). The picture is stored in place: HOST-SCR-BEGIN takes
 * the window's own memory for it from the build's window host (tools/ctil/resolute/window: an X11 MIT-SHM
 * segment, a Win32 DIB section, an SDL streaming texture, the platform's direct display), and HOST-SCR-PUT,
 * inline here, is one store into it in the window's pixel order (CTIL_WIN_PIC): no copy between the presenter's
 * pixels and the window system (docs/window.md, "Present paths"). Offscreen (--headless, a build with no window
 * host) the memory is the screen's own: the last picture kept for a shot, and each one written as a PPM to
 * <PREFIX>_PRESENT_DUMP=<dir> (frame-NNNNN.ppm), as the vulkan resolute's device layer does.
 */
#ifndef CTIL_SCREEN_H
#define CTIL_SCREEN_H

#include <stdint.h>

#include "ctilrt.h"
#include "../window/window.h"
#include "hostframe.h"      /* the frame's deadline wait: its stamps, the way it shows (docs/hostisa.md) */
#if defined(CTIL_DOS_VBE)
#include "../dos/dosvbe.h"
#endif

/* A machine of several screens (CTIL_SCREENS, window.h) puts one picture in its native layout (the DS: 256 x 384,
 * the top screen above). Where the window's memory is laid out otherwise, SPLIT is on and each screen K's pixels
 * go to SPAN[K]: its rectangle of the picture (X, Y, W, H) stored at DST, PITCH bytes a row (window K's memory with
 * the multiplexer; its place in the layout's one picture without it). A pixel of no screen (the 3DS's black sides)
 * is stored nowhere. The row of pixel I is (I * RECIP) >> 32 (RECIP = ceil(2^32 / WIDTH), exact for the pictures
 * it is set for; 0: a division). The platform's direct display (CTIL_DOS_VBE: MS-DOS's VBE linear framebuffer,
 * dos/dosscr.c) is split always, one screen or several: the framebuffer's rows are its own pitch apart, and its
 * pixels BPP bits (packed using the mode's ModeInfoBlock RGB mask sizes and field positions). A machine of one
 * screen in a window has none of this. */
#if CTIL_SCREENS > 1 || defined(CTIL_DOS_VBE)
#define CTIL_SCR_SPLIT 1
struct ctil_scr_span {
	uint8_t *dst;
	uint32_t x, y, w, h, pitch;
};
#else
#define CTIL_SCR_SPLIT 0
#endif

/* where the picture being put goes: PIX, CAP pixels of it, BGRX 1 when it is in B G R X order (the window's) */
struct ctil_screen {
	uint32_t *pix;
	uint32_t cap, bgrx;
#if CTIL_SCR_SPLIT
	uint32_t split, width, height, recip, bpp;
#if defined(CTIL_DOS_VBE)
	struct dosvbe_fmt vbe;
#endif
	struct ctil_scr_span span[CTIL_SCREENS];
#endif
};
extern struct ctil_screen CTIL_N(scr);

#if CTIL_SCR_SPLIT
/* the split memory's bytes a pixel */
#if defined(CTIL_DOS_VBE)
#define CTIL_SCR_BYTES(s) ((s)->vbe.bytes)
#else
#define CTIL_SCR_BYTES(s) 4u
#endif
/* RGBA (R low) stored at Q in the split memory's pixel format */
static inline void CTIL_N(scr_store)(uint8_t *q, uint32_t rgba, const struct ctil_screen *s)
{
#if defined(CTIL_DOS_VBE)
	dosvbe_store(q, &s->vbe, rgba);
#else
	*(uint32_t *)q = s->bgrx ? CTIL_WIN_PIC(rgba) : rgba;
#endif
}
#endif

/* MODE 0 a window when a display is there, else offscreen; 1 a window; 2 offscreen -> 0, -2 no
 * window could be opened, -5 a display is there and this build has no window (XSPE_WINDOW_HOST=none) */
int32_t CTIL_N(host_scr_open)(uint32_t width, uint32_t height, uint32_t mode);
/* the next picture is WIDTH x HEIGHT: its memory from here (the window's, or the screen's own) */
void CTIL_N(host_scr_begin)(uint32_t width, uint32_t height);
/* a pixel past the memory taken: the screen's own memory grown to hold it (a presenter that began no picture) */
void CTIL_N(scr_put_far)(uint32_t i, uint32_t rgba);
/* pixel I of the next picture, R in the low byte, alpha in the top: a store, in place */
static inline void CTIL_N(host_scr_put)(uint32_t i, uint32_t rgba)
{
	struct ctil_screen *s = &CTIL_N(scr);
#if CTIL_SCR_SPLIT
	if (s->split) {
		uint32_t y = s->recip ? (uint32_t)(((uint64_t)i * s->recip) >> 32) : i / s->width, x = i - y * s->width, k;
		for (k = 0; k < CTIL_SCREENS; k++) {
			const struct ctil_scr_span *p = &s->span[k];
			if (x - p->x < p->w && y - p->y < p->h) {
				CTIL_N(scr_store)(p->dst + (y - p->y) * p->pitch + (x - p->x) * CTIL_SCR_BYTES(s),
						  rgba, s);
				return;
			}
		}
		return;
	}
#endif
	if (i < s->cap)
		s->pix[i] = s->bgrx ? CTIL_WIN_PIC(rgba) : rgba;
	else
		CTIL_N(scr_put_far)(i, rgba);
}
/* the picture of WIDTH x HEIGHT pixels (rows packed) shown -> 0, or -1 */
int32_t CTIL_N(host_scr_show)(uint32_t width, uint32_t height);
/* the address of the memory of the picture begun when it takes N pixels in one span, rows packed (the window's own,
   or the screen's), for a presenter that copies its pixels there in one pass; 0 when it does not (split between
   windows, smaller, or none) */
uint64_t CTIL_N(host_scr_pix)(uint32_t n);
/* 1 when that memory takes B G R X bytes (CTIL_WIN_PIC_BGRX's window), 0 R G B X; before a picture is begun, the
   order the window takes (0 offscreen) */
uint32_t CTIL_N(host_scr_bgrx)(void);
/* display buffer BUF (0..7) of guest memory, WIDTH x HEIGHT at EA, rows of PITCH bytes, its pixels a DRM FOURCC,
   shown in place: a dma-buf of the display memory's pages, no copy (screen.c) -> 1 shown, 0 not (the caller
   shows it as a picture: the build has no such way, the window refused it, or the window holds it still) */
int32_t CTIL_N(host_scr_guest)(uint32_t ea, uint32_t width, uint32_t height, uint32_t pitch, uint32_t fourcc,
			       uint32_t buf);
/* 1 while the window holds display buffer BUF shown in place (it may read it still: the guest must not write it),
   else 0; the window's events read first */
int32_t CTIL_N(host_scr_guest_held)(uint32_t buf);
/* 1 when a window is open (not offscreen), else 0 */
uint32_t CTIL_N(host_scr_has_window)(void);
/* raw-GPU scanout target buffers (window.h: win_scanout_get / _show) and PRIME dma-buf import (win_dmabuf_import / _show / _idle) */
int32_t CTIL_N(host_scr_scanout_get)(uint32_t i, uint32_t width, uint32_t height, uint32_t fourcc, uint64_t modifier);
uint64_t CTIL_N(host_scr_scanout_info)(uint32_t i, uint32_t what);
int32_t CTIL_N(host_scr_scanout_show)(uint32_t i, int32_t acquire_fence_fd);
int32_t CTIL_N(host_scr_dmabuf_import)(uint32_t i, int32_t fd, uint32_t width, uint32_t height, uint32_t stride,
				       uint32_t offset, uint32_t fourcc, uint64_t modifier);
int32_t CTIL_N(host_scr_dmabuf_show)(uint32_t i, int32_t acquire_fence_fd);
int32_t CTIL_N(host_scr_dmabuf_idle)(uint32_t i);
/* the window's events -> 1 once it was asked to close */
int32_t CTIL_N(host_scr_poll)(void);
/* the window's title, a character a call, 0 ending it (the window state's) */
void CTIL_N(host_scr_title)(uint32_t c);
/* the last picture shown as a PPM at PATH -> 0, or -1 */
int32_t CTIL_N(host_scr_dump)(const char *path);
void CTIL_N(host_scr_close)(void);

/* a program that has guest memory (its resolute's header, unix.h, is before this one) */
#ifdef CTIL_MEM_FITS
#include "scrguest.h"
#endif

#endif
