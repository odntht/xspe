/* screen.c - the screen resolute: a picture in memory, in a window or offscreen (screen.h).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * A machine of several screens (CTIL_SCREENS > 1: the DS, the 3DS) puts its picture in its native layout. In a
 * window the screens go where the window's memory has them (screen.h, SPLIT): with the multiplexer (CTIL_WIN_N
 * windows) screen K into window K's own memory; without it into the one window's picture in the layout picked for
 * the display (window.c win_layout_pick; docs/window.md, "Layout"). Both are stores in place: no picture between the
 * presenter's pixels and the window system's. The native layout in one window, and offscreen, store as before.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "screen.h"
#include "../common/setting.h" /* --dump-frames: the platform's store */
/* the kit's table: the window's `guest' choice (a display buffer of guest memory shown in place) */
#ifdef CTIL_HOSTISA_TABLE
#include CTIL_HOSTISA_TABLE
#endif

/* a display buffer shown in place (host_scr_guest): a build of one window on Linux whose window host has the
   `guest' choice, and chose its dmabuf way or leaves it to the run (0) */
#if defined(__linux__) && CTIL_WIN_SYSTEM && CTIL_WIN_N == 1 && defined(HOSTISA_WINDOW_GUEST)
#if HOSTISA_WINDOW_GUEST == 0 || HOSTISA_WINDOW_GUEST == HC_WINDOW_GUEST_DMABUF
#define SCR_GUEST 1
#endif
#endif
#ifndef SCR_GUEST
#define SCR_GUEST 0
#endif
#if SCR_GUEST
#include <unistd.h>
#endif
#define FOURCC_XR24 0x34325258u /* DRM_FORMAT_XRGB8888: B G R X in memory [DRMFOURCC] */
#define FOURCC_XB24 0x34324258u /* DRM_FORMAT_XBGR8888: R G B X in memory [DRMFOURCC] */
#define FOURCC_BX24 0x34325842u /* DRM_FORMAT_BGRX8888: X R G B in memory (the PS3's X8R8G8B8) [DRMFOURCC] */

/* a display buffer of guest memory as the window has it: imported once (until it moves or guest memory is mapped
   again), its pixels in this process for a shot */
enum { SCR_GUESTS = 8 };
struct scr_guest {
	uint32_t ea, w, h, pitch, fourcc, gen, tried, ok;
	const uint8_t *host;
};
#if SCR_GUEST
uint32_t CTIL_N(host_fmem_gen)(void);
int CTIL_N(host_fmem_dmabuf)(uint32_t ea, uint32_t size, uint32_t *offset, uint8_t **host);
static struct scr_guest G[SCR_GUESTS];
static uint64_t n_inplace, n_held, n_unimported;
static uint32_t g_said;
#endif

struct ctil_screen CTIL_N(scr);

static struct {
	int open, window;
	uint32_t *own[2];           /* offscreen: two pictures, the one shown last kept whole while the next is put */
	uint32_t own_cap[2], at;    /* their pixels; the one being put */
	const uint32_t *shown;      /* the last picture shown, in its order (shown_bgrx) */
	const struct scr_guest *guest;  /* or the display buffer shown in place last */
	uint32_t shown_bgrx, width, height;
	uint32_t frames;
#if CTIL_SCREENS > 1
	/* the window's memory as the screens' layout has it: the windows' sizes (the multiplexer's, one a screen),
	   or the one picture's (the layout's at the picture's scale); the spans shown last, for a shot */
	uint32_t win_w[CTIL_WIN_N], win_h[CTIL_WIN_N];
	struct ctil_scr_span shown_span[CTIL_SCREENS];
	int shown_split;
#endif
} S;

/* the windows the screen has: the multiplexer's, else one */
#define SCR_WINDOWS CTIL_WIN_N

int32_t CTIL_N(host_scr_open)(uint32_t width, uint32_t height, uint32_t mode)
{
	if (S.open)
		return 0;
	memset(&S, 0, sizeof S);
	memset(&CTIL_N(scr), 0, sizeof CTIL_N(scr));
#if CTIL_WIN_SYSTEM
	if (mode == 1 || (mode == 0 && CTIL_N(win_available)())) {
		uint32_t w;
#if CTIL_SCREENS > 1
		{
			uint32_t d = CTIL_N(win_display_now)();
			struct ctil_win_layout l;
			const char *ask = CTIL_N(setting)("SCREENS");
			if (CTIL_N(win_layout_ask)(ask))
				fprintf(stderr, "window: --screens %s is none of native, row and column: the layout that "
					"fits the display best is taken\n", ask);
			CTIL_N(win_layout_pick)(d & 0xFFFF, d >> 16, &l);
			CTIL_N(win_layout_say)();
		}
#endif
		for (w = 0; w < SCR_WINDOWS; w++) {
			uint32_t ww = width, wh = height;
#if CTIL_SCREENS > 1
			CTIL_N(win_screen_size)(w, width, height, &ww, &wh);
#endif
			if (CTIL_N(win_open)(w, ww, wh, CTIL_WIN_OPEN_PICTURE)) {
				while (w--)
					CTIL_N(win_close)(w);
				return -2;
			}
		}
		S.window = 1;
		if (CTIL_N(setting)("PRESENT_DUMP"))
			fprintf(stderr, "present: --dump-frames %s writes the frames of a headless "
				"run, and this one shows them in a window: none is written (give --headless)\n",
				CTIL_N(setting)("PRESENT_DUMP"));
	}
#else
	(void)width;
	(void)height;
	if (mode == 1) {
		fprintf(stderr, "present: no window (built with no window host, XSPE_WINDOW_HOST=none)\n");
		return -2;
	}
	if (mode == 0 && (getenv("DISPLAY") != NULL || getenv("WAYLAND_DISPLAY") != NULL))
		return -5;
#endif
	S.open = 1;
	return 0;
}

/* own picture K grown to N pixels -> 0, or -1 (no memory: the picture is dropped) */
static int own_room(uint32_t k, uint32_t n)
{
	uint32_t cap = S.own_cap[k] ? S.own_cap[k] : 65536;
	uint32_t *p;
	if (n <= S.own_cap[k])
		return 0;
	while (cap < n)
		cap *= 2;
	p = realloc(S.own[k], (size_t)cap * 4);
	if (!p)
		return -1;
	S.own[k] = p;
	S.own_cap[k] = cap;
	return 0;
}

/* the screen's own picture not shown last, of N pixels at least, as where the pixels go */
static void own_begin(uint32_t n)
{
	uint32_t k = S.shown == S.own[0] && S.own[0] ? 1 : 0;
	S.at = k;
#if CTIL_SCREENS > 1
	CTIL_N(scr).split = 0;
#endif
	if (own_room(k, n)) {
		CTIL_N(scr).cap = 0;
		return;
	}
	CTIL_N(scr).pix = S.own[k];
	CTIL_N(scr).cap = S.own_cap[k];
	CTIL_N(scr).bgrx = 0;
}

#if CTIL_SCREENS > 1 && CTIL_WIN_SYSTEM
#if CTIL_WIN_N == 1
/* the pixels of the window's picture that no screen covers, black (a layout's gaps: the 3DS's bottom screen
   centred under the top one); a multiplexer's windows have none */
static void fill_gaps(uint32_t *pix, uint32_t pw, uint32_t ph)
{
	const struct ctil_scr_span *sp = CTIL_N(scr).span;
	uint32_t black = CTIL_WIN_PIC_BGRX ? CTIL_WIN_PIC(0xFF000000u) : 0xFF000000u, x, y, k;
	uint32_t dx[CTIL_SCREENS], dy[CTIL_SCREENS];
	for (k = 0; k < CTIL_SCREENS; k++) {
		size_t off = (size_t)(sp[k].dst - (uint8_t *)pix) / 4;
		dx[k] = (uint32_t)(off % pw);
		dy[k] = (uint32_t)(off / pw);
	}
	for (y = 0; y < ph; y++)
		for (x = 0; x < pw; x++) {
			for (k = 0; k < CTIL_SCREENS; k++)
				if (x - dx[k] < sp[k].w && y - dy[k] < sp[k].h)
					break;
			if (k == CTIL_SCREENS)
				pix[(size_t)y * pw + x] = black;
		}
}
#endif

/* the window's memory for a WIDTH x HEIGHT picture of the native layout, the spans set -> 0, or -1 (a window gave
   none: the screen's own memory, scattered at the show) */
static int split_begin(uint32_t width, uint32_t height)
{
	struct ctil_screen *s = &CTIL_N(scr);
	const struct ctil_win_layout *l = CTIL_N(win_layout_now)();
	uint32_t nw, nh, k, w;
	uint32_t *mem[CTIL_WIN_N];
	CTIL_N(win_native_size)(&nw, &nh);
	for (w = 0; w < SCR_WINDOWS; w++) {
		CTIL_N(win_screen_size)(w, width, height, &S.win_w[w], &S.win_h[w]);
		mem[w] = CTIL_N(win_pic_begin)(w, S.win_w[w], S.win_h[w]);
		if (!mem[w])
			return -1;
	}
	for (k = 0; k < CTIL_SCREENS; k++) {
		const struct ctil_win_rect *r = &CTIL_N(win_screens)[k];
		struct ctil_scr_span *p = &s->span[k];
		p->x = (uint32_t)((uint64_t)r->x * width / nw);
		p->y = (uint32_t)((uint64_t)r->y * height / nh);
		p->w = (uint32_t)((uint64_t)r->w * width / nw);
		p->h = (uint32_t)((uint64_t)r->h * height / nh);
#if CTIL_WIN_N > 1
		(void)l;
		p->pitch = S.win_w[k] * 4;
		p->dst = (uint8_t *)mem[k];
#else
		p->pitch = S.win_w[0] * 4;
		p->dst = (uint8_t *)(mem[0] + (size_t)((uint64_t)l->at[k].y * height / nh) * S.win_w[0] +
				     (uint64_t)l->at[k].x * width / nw);
#endif
	}
	s->width = width;
	s->height = height;
	/* exact when i * (ceil(2^32 / W) - 2^32 / W) < 1 for every pixel i: i < 2^32 / W covers it */
	s->recip = (uint64_t)width * width * height < (1ull << 32) ? (uint32_t)(((1ull << 32) + width - 1) / width) : 0;
	s->bgrx = CTIL_WIN_PIC_BGRX;
	s->bpp = 32;
	s->pix = mem[0];
	s->cap = 0;
	s->split = 1;
#if CTIL_WIN_N == 1
	if (l->kind != CTIL_LAYOUT_NATIVE)
		fill_gaps(mem[0], S.win_w[0], S.win_h[0]);
#endif
	return 0;
}
#endif

void CTIL_N(host_scr_begin)(uint32_t width, uint32_t height)
{
	uint32_t n = width * height;
	if (!S.open || n == 0)
		return;
	if (S.window) {
#if CTIL_SCREENS > 1
		/* one window in the native layout stores as a machine of one screen does */
		if (CTIL_WIN_N > 1 || CTIL_N(win_layout_now)()->kind != CTIL_LAYOUT_NATIVE) {
			if (split_begin(width, height) == 0)
				return;
			own_begin(n);
			return;
		}
#endif
		{
			uint32_t *p = CTIL_N(win_pic_begin)(0, width, height);
			if (p) {
				CTIL_N(scr).pix = p;
				CTIL_N(scr).cap = n;
				CTIL_N(scr).bgrx = CTIL_WIN_PIC_BGRX;
				return;
			}
		}
	}
	own_begin(n);
}

uint64_t CTIL_N(host_scr_pix)(uint32_t n)
{
	const struct ctil_screen *s = &CTIL_N(scr);
#if CTIL_SCR_SPLIT
	if (s->split)
		return 0;
#endif
	if (!S.open || !s->pix || n == 0 || n > s->cap)
		return 0;
	return (uint64_t)(uintptr_t)s->pix;
}

uint32_t CTIL_N(host_scr_bgrx)(void)
{
	if (CTIL_N(scr).pix)
		return CTIL_N(scr).bgrx;
	return S.window ? CTIL_WIN_PIC_BGRX : 0;
}

void CTIL_N(scr_put_far)(uint32_t i, uint32_t rgba)
{
	/* a presenter that began no picture, or a pixel past its size: the screen's own memory, grown */
	if (!S.open || i >= 0x10000000u)
		return;
	if (CTIL_N(scr).pix != S.own[S.at] || CTIL_N(scr).pix == NULL)
		own_begin(i + 1);
	if (own_room(S.at, i + 1))
		return;
	CTIL_N(scr).pix = S.own[S.at];
	CTIL_N(scr).cap = S.own_cap[S.at];
	CTIL_N(scr).bgrx = 0;
	CTIL_N(scr).pix[i] = rgba;
}

/* pixel I of the picture shown last, R-low (the native layout's, put back together from the windows' memory when
   it was split) */
static uint32_t shown_pixel(uint32_t i)
{
	uint32_t c;
#if CTIL_SCREENS > 1
	if (S.shown_split) {
		uint32_t x = i % S.width, y = i / S.width, k;
		c = 0xFF000000u;
		for (k = 0; k < CTIL_SCREENS; k++) {
			const struct ctil_scr_span *p = &S.shown_span[k];
			if (x - p->x < p->w && y - p->y < p->h) {
				c = *(const uint32_t *)(p->dst + (y - p->y) * p->pitch + (x - p->x) * 4);
				break;
			}
		}
		if (k == CTIL_SCREENS)
			return c;
	} else
#endif
	if (S.guest) {
		/* a display buffer shown in place: its pixels where guest memory has them */
		const uint8_t *p = S.guest->host + (size_t)(i / S.width) * S.guest->pitch + (size_t)(i % S.width) * 4;
		return S.guest->fourcc == FOURCC_BX24 ? 0xFF000000u | p[1] | (uint32_t)p[2] << 8 | (uint32_t)p[3] << 16
		     : S.guest->fourcc == FOURCC_XB24 ? 0xFF000000u | p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16
						      : 0xFF000000u | p[2] | (uint32_t)p[1] << 8 | (uint32_t)p[0] << 16;
	} else
		c = S.shown[i];
	if (S.shown_bgrx)
		c = CTIL_WIN_PIC(c);   /* the swap is its own inverse */
	return c;
}

static int write_ppm(const char *path)
{
	FILE *f;
	uint32_t i, n = S.width * S.height;
	if ((!S.shown && !S.guest) || n == 0)
		return -1;
	f = fopen(path, "wb");
	if (!f)
		return -1;
#if !CTIL_EXEC_EBCDIC
	fprintf(f, "P6\n%u %u\n255\n", S.width, S.height);
#else
	{
		char hdr[64];
		int hn = snprintf(hdr, sizeof hdr, "P6\n%u %u\n255\n", S.width, S.height);
		int k;
		for (k = 0; k < hn && k < (int)sizeof hdr; k++)
			putc((int)ctil_host_to_guest_byte((uint8_t)hdr[k]), f);
	}
#endif
	for (i = 0; i < n; i++) {
		uint32_t c = shown_pixel(i);
		putc((int)(c & 0xFF), f);
		putc((int)((c >> 8) & 0xFF), f);
		putc((int)((c >> 16) & 0xFF), f);
	}
	fclose(f);
	return 0;
}

int32_t CTIL_N(host_scr_show)(uint32_t width, uint32_t height)
{
	uint32_t n = width * height;
	if (!S.open || n == 0 || !CTIL_N(scr).pix)
		return -1;
#if CTIL_SCREENS > 1
	S.shown_split = CTIL_N(scr).split;
	if (S.shown_split) {
		uint32_t w;
		int r = 0;
		memcpy(S.shown_span, CTIL_N(scr).span, sizeof S.shown_span);
		S.shown = CTIL_N(scr).pix;
		S.guest = NULL;
		S.shown_bgrx = CTIL_N(scr).bgrx;
		S.width = width;
		S.height = height;
		S.frames++;
		for (w = 0; w < SCR_WINDOWS; w++)
			r |= CTIL_N(win_pic_show)(w, S.win_w[w], S.win_h[w]);
		return r ? -1 : 0;
	}
#endif
	if (n > CTIL_N(scr).cap)
		return -1;
	S.shown = CTIL_N(scr).pix;
	S.guest = NULL;
	S.shown_bgrx = CTIL_N(scr).bgrx;
	S.width = width;
	S.height = height;
	S.frames++;
	if (S.window) {
		if (CTIL_N(scr).pix == S.own[S.at]) {
#if CTIL_SCREENS > 1
			/* put in the screen's own memory (a window gave none): into the windows' memory as the layout has
			   it, once */
			if (CTIL_WIN_N > 1 || CTIL_N(win_layout_now)()->kind != CTIL_LAYOUT_NATIVE) {
				const uint32_t *src = S.shown;
				uint32_t i, w;
				int r = 0;
				if (split_begin(width, height))
					return -1;
				for (i = 0; i < n; i++)
					CTIL_N(host_scr_put)(i, src[i]);
				CTIL_N(scr).split = 0;
				for (w = 0; w < SCR_WINDOWS; w++)
					r |= CTIL_N(win_pic_show)(w, S.win_w[w], S.win_h[w]);
				return r ? -1 : 0;
			}
#endif
			{
				/* put in the screen's own memory (the window gave none): into the window's, once */
				uint32_t *p = CTIL_N(win_pic_begin)(0, width, height), i;
				if (!p)
					return -1;
				for (i = 0; i < n; i++)
					p[i] = CTIL_WIN_PIC_BGRX ? CTIL_WIN_PIC(S.shown[i]) : S.shown[i];
			}
		}
		{
			/* the window's show (x11_xcb: CopyArea and a reply's round trip) blocks: the frame's statistics, on
			   the window's clock (win_now_ns: every platform's, Windows 98's too, which has no clock_gettime) */
			uint64_t a = CTIL_N(win_now_ns)();
			int32_t r = CTIL_N(win_pic_show)(0, width, height);
			CTIL_N(frame_blocked)(CTIL_N(win_now_ns)() - a);
			CTIL_N(frame_shown)();
			return r;
		}
	}
	{
		const char *dir = CTIL_N(setting)("PRESENT_DUMP");
		if (dir) {
			char path[1024];
			snprintf(path, sizeof path, "%s/frame-%05u.ppm", dir, S.frames);
			write_ppm(path);
		}
	}
	return 0;
}

int32_t CTIL_N(host_scr_guest)(uint32_t ea, uint32_t width, uint32_t height, uint32_t pitch, uint32_t fourcc,
			       uint32_t buf)
{
#if SCR_GUEST
	struct scr_guest *g = &G[buf < SCR_GUESTS ? buf : 0];
	uint32_t gen = CTIL_N(host_fmem_gen)();
	uint64_t a;
	int r;
	if (!S.open || !S.window || buf >= SCR_GUESTS || !width || !height || pitch < width * 4 ||
	    (fourcc != FOURCC_BX24 && fourcc != FOURCC_XR24 && fourcc != FOURCC_XB24))
		return 0;
	if (!g->tried || g->ea != ea || g->w != width || g->h != height || g->pitch != pitch || g->fourcc != fourcc ||
	    g->gen != gen) {
		/* the buffer's pages as a dma-buf, given to the window once: until it moves or memory is mapped again */
		uint32_t off = 0;
		uint8_t *host = NULL;
		int fd = CTIL_N(host_fmem_dmabuf)(ea, pitch * (height - 1) + width * 4, &off, &host);
		g->ea = ea;
		g->w = width;
		g->h = height;
		g->pitch = pitch;
		g->fourcc = fourcc;
		g->gen = gen;
		g->tried = 1;
		g->host = host;
		g->ok = fd >= 0 && CTIL_N(win_dmabuf_import)(0, buf, fd, width, height, pitch, off, fourcc, 0) == 0;
		if (fd >= 0)
			close(fd);
		if (!g->ok) {
			n_unimported++;
			if (!(g_said & 1)) {
				g_said |= 1;
				fprintf(stderr, "screen: display buffer %u (%ux%u at %08x, rows of %u bytes) is not shown in place "
					"(%s): it is copied\n", buf, width, height, ea, pitch,
					fd < 0 ? "its memory is no dma-buf: display memory not shared, or no udmabuf"
					       : "the window refused its dma-buf");
			}
		}
	}
	if (!g->ok)
		return 0;
	if (!CTIL_N(win_dmabuf_idle)(0, buf)) {
		/* the window holds it still: the guest wrote it while the window could read it; this frame is copied */
		n_held++;
		if (!(g_said & 2)) {
			g_said |= 2;
			fprintf(stderr, "screen: the window held display buffer %u when it was shown again (the guest wrote it "
				"while the window could read it): that frame is copied, counted\n", buf);
		}
		return 0;
	}
	a = CTIL_N(win_now_ns)();
	r = CTIL_N(win_dmabuf_show)(0, buf, -1);
	if (r) {
		g->ok = 0;
		return 0;
	}
	CTIL_N(frame_blocked)(CTIL_N(win_now_ns)() - a);
	CTIL_N(frame_shown)();
	n_inplace++;
	S.shown = NULL;
	S.guest = g;
	S.width = width;
	S.height = height;
	S.frames++;
	return 1;
#else
	(void)ea;
	(void)width;
	(void)height;
	(void)pitch;
	(void)fourcc;
	(void)buf;
	return 0;
#endif
}

int32_t CTIL_N(host_scr_guest_held)(uint32_t buf)
{
#if SCR_GUEST
	if (!S.open || !S.window || buf >= SCR_GUESTS || !G[buf].ok)
		return 0;
	CTIL_N(win_pump)();
	return !CTIL_N(win_dmabuf_idle)(0, buf);
#else
	(void)buf;
	return 0;
#endif
}

uint32_t CTIL_N(host_scr_has_window)(void)
{
	return (S.open && S.window) ? 1u : 0u;
}

int32_t CTIL_N(host_scr_scanout_get)(uint32_t i, uint32_t width, uint32_t height, uint32_t fourcc, uint64_t modifier)
{
	if (!S.open || !S.window || i > 2 || !width || !height)
		return -1;
	return CTIL_N(host_win_scanout_get)(0, i, width, height, fourcc, modifier);
}

uint64_t CTIL_N(host_scr_scanout_info)(uint32_t i, uint32_t what)
{
	if (!S.open || !S.window || i > 2)
		return 0;
	return CTIL_N(host_win_scanout_info)(0, i, what);
}

int32_t CTIL_N(host_scr_scanout_show)(uint32_t i, int32_t acquire_fence_fd)
{
	int32_t r;
	if (!S.open || !S.window || i > 2)
		return -1;
	r = CTIL_N(host_win_scanout_show)(0, i, acquire_fence_fd);
	if (r != -2) {
		S.frames++;
		CTIL_N(frame_shown)();
	}
	return r;
}

int32_t CTIL_N(host_scr_dmabuf_import)(uint32_t i, int32_t fd, uint32_t width, uint32_t height, uint32_t stride,
				       uint32_t offset, uint32_t fourcc, uint64_t modifier)
{
	if (!S.open || !S.window || fd < 0 || !width || !height || stride < width * 4 ||
	    (fourcc != FOURCC_XR24 && fourcc != FOURCC_XB24 && fourcc != FOURCC_BX24))
		return -1;
	return CTIL_N(win_dmabuf_import)(0, i, fd, width, height, stride, offset, fourcc, modifier);
}

int32_t CTIL_N(host_scr_dmabuf_show)(uint32_t i, int32_t acquire_fence_fd)
{
	int32_t r;
	if (!S.open || !S.window)
		return -1;
	r = CTIL_N(win_dmabuf_show)(0, i, acquire_fence_fd);
	if (r == 0) {
		S.frames++;
		CTIL_N(frame_shown)();
	}
	return r;
}

int32_t CTIL_N(host_scr_dmabuf_idle)(uint32_t i)
{
	if (!S.open || !S.window)
		return 1;
	return CTIL_N(win_dmabuf_idle)(0, i);
}

int32_t CTIL_N(host_scr_poll)(void)
{
	uint32_t w, closed = 0;
	/* every back end's pump, none's too: a script's injected close (host-win-inject) ends a run offscreen; any
	   window's close ends the run (docs/window.md, "Several screens") */
	CTIL_N(win_pump)();
	for (w = 0; w < SCR_WINDOWS; w++)
		closed |= CTIL_N(host_win_get)(w, CTIL_WIN_GET_FLAGS) & CTIL_WIN_CLOSE;
	return closed != 0;
}

void CTIL_N(host_scr_title)(uint32_t c)
{
	uint32_t w;
	if (S.window)
		for (w = 0; w < SCR_WINDOWS; w++)
			CTIL_N(host_win_title)(w, c);
}

int32_t CTIL_N(host_scr_dump)(const char *path)
{
	char pbuf[1024];
	return write_ppm(ctil_kit_name(path, pbuf, sizeof pbuf));
}

void CTIL_N(host_scr_close)(void)
{
	uint32_t w;
#if SCR_GUEST
	if (n_inplace + n_held + n_unimported)
		fprintf(stderr, "screen: display buffers shown in place %llu (no copy), copied %llu (the window held them) "
			"and %llu (not imported)\n", (unsigned long long)n_inplace, (unsigned long long)n_held,
			(unsigned long long)n_unimported);
	memset(G, 0, sizeof G);
	n_inplace = n_held = n_unimported = 0;
	g_said = 0;
#endif
	if (S.window)
		for (w = 0; w < SCR_WINDOWS; w++)
			CTIL_N(win_close)(w);
	free(S.own[0]);
	free(S.own[1]);
	memset(&S, 0, sizeof S);
	memset(&CTIL_N(scr), 0, sizeof CTIL_N(scr));
}
