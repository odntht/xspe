/* window.c - the window resolute's common part: the state, its transitions, the injected events; and the none back
 * end (XSPE_WINDOW_HOST=none: no window system), with its direct display (window.h).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Compiled in every build, the back end's file beside it (winsdl.c, winx11.c, winwin.c), or alone for none. Its
 * transitions are src/lib/window.lisp's reference, kept equal by tests/window (the same script evaluated and
 * lowered against one golden). It includes nothing beyond window.h: the dos resolute compiles it freestanding.
 */
#include "window.h"
#if !defined(_WIN32) && !CTIL_WIN_SYSTEM
#include <unistd.h> /* the none back end's close */
#endif

/* every window at scale 1 and 96 DPI until its back end says otherwise */
#if CTIL_WIN_N == 1
struct ctil_window_state CTIL_N(win) = { .scale_q16 = { 65536 }, .dpi = { 96 } };
#elif CTIL_WIN_N == 2
struct ctil_window_state CTIL_N(win) = { .scale_q16 = { 65536, 65536 }, .dpi = { 96, 96 } };
#else
#error "CTIL_WIN_N: one or two windows (a machine with more screens: add its initialiser here)"
#endif

/* the platform's clock (unix.c, win32.c, dos.c): microseconds from the start, 1 the first */
uint64_t CTIL_N(host_real_usec)(void);

void CTIL_N(win_reset)(uint32_t w)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t i = CTIL_WIN_I(w);
	s->flags[i] = s->mode[i] = s->size[i] = s->pixels[i] = s->refresh_mhz[i] = s->present[i] = s->resizes[i] = 0;
	s->close_ns[i] = s->resize_ns[i] = s->focus_ns[i] = s->vsync_ns[i] = s->vsync_msc[i] = 0;
	s->scale_q16[i] = 65536;
	s->dpi[i] = 96;
}

void CTIL_N(win_vsync)(uint32_t w, uint64_t ust_ns, uint64_t msc)
{
	uint32_t i = CTIL_WIN_I(w);
	CTIL_N(win).vsync_ns[i] = ust_ns;
	CTIL_N(win).vsync_msc[i] = msc;
}

/* ---- the screens' layout (window.h; docs/window.md, "Layout") ---- */
#if CTIL_SCREENS > 1
const struct ctil_win_rect CTIL_N(win_screens)[CTIL_SCREENS] = { CTIL_SCREEN_RECTS };

void CTIL_N(win_native_size)(uint32_t *w, uint32_t *h)
{
	uint32_t k;
	*w = *h = 0;
	for (k = 0; k < CTIL_SCREENS; k++) {
		const struct ctil_win_rect *r = &CTIL_N(win_screens)[k];
		if (r->x + r->w > *w)
			*w = r->x + r->w;
		if (r->y + r->h > *h)
			*h = r->y + r->h;
	}
}

/* the screens in a layout of KIND */
static void layout_make(uint32_t kind, struct ctil_win_layout *l)
{
	uint32_t k, along = 0, across = 0;
	l->kind = kind;
	if (kind == CTIL_LAYOUT_NATIVE) {
		for (k = 0; k < CTIL_SCREENS; k++)
			l->at[k] = CTIL_N(win_screens)[k];
		CTIL_N(win_native_size)(&l->w, &l->h);
		return;
	}
	for (k = 0; k < CTIL_SCREENS; k++) {
		const struct ctil_win_rect *r = &CTIL_N(win_screens)[k];
		uint32_t a = kind == CTIL_LAYOUT_ROW ? r->h : r->w;
		if (a > across)
			across = a;
	}
	for (k = 0; k < CTIL_SCREENS; k++) {
		const struct ctil_win_rect *r = &CTIL_N(win_screens)[k];
		l->at[k].w = r->w;
		l->at[k].h = r->h;
		if (kind == CTIL_LAYOUT_ROW) {
			l->at[k].x = along;
			l->at[k].y = (across - r->h) / 2;
			along += r->w;
		} else {
			l->at[k].x = (across - r->w) / 2;
			l->at[k].y = along;
			along += r->h;
		}
	}
	l->w = kind == CTIL_LAYOUT_ROW ? along : across;
	l->h = kind == CTIL_LAYOUT_ROW ? across : along;
}

static struct ctil_win_layout layout_now;
static int layout_picked;

/* how well a W x H arrangement fits DW x DH: the whole scale, and the fraction (q16) */
static void layout_fit(uint32_t w, uint32_t h, uint32_t dw, uint32_t dh, uint32_t *scale, uint64_t *q16)
{
	uint64_t a = ((uint64_t)dw << 16) / w, b = ((uint64_t)dh << 16) / h;
	*q16 = a < b ? a : b;
	*scale = (uint32_t)(*q16 >> 16);
}

void CTIL_N(win_layout_pick)(uint32_t dw, uint32_t dh, struct ctil_win_layout *out)
{
	struct ctil_win_layout c;
	uint32_t kind, best_s = 0;
	uint64_t best_q = 0;
	layout_make(CTIL_LAYOUT_NATIVE, out);
	out->scale = 0;
	if (dw && dh) {
		layout_fit(out->w, out->h, dw, dh, &best_s, &best_q);
		out->scale = best_s;
		for (kind = CTIL_LAYOUT_ROW; kind <= CTIL_LAYOUT_COLUMN; kind++) {
			uint32_t s;
			uint64_t q;
			layout_make(kind, &c);
			layout_fit(c.w, c.h, dw, dh, &s, &q);
			/* a larger whole scale; with none of 1 or more, a larger fraction; a tie keeps the earlier (native) */
			if (s > best_s || (s == 0 && best_s == 0 && q > best_q)) {
				best_s = s;
				best_q = q;
				*out = c;
				out->scale = s;
			}
		}
	}
	layout_now = *out;
	layout_picked = 1;
}

void CTIL_N(win_layout_set)(uint32_t kind, struct ctil_win_layout *out)
{
	layout_make(kind <= CTIL_LAYOUT_COLUMN ? kind : CTIL_LAYOUT_NATIVE, out);
	out->scale = 0;
	layout_now = *out;
	layout_picked = 1;
}

const struct ctil_win_layout *CTIL_N(win_layout_now)(void)
{
	if (!layout_picked)
		CTIL_N(win_layout_pick)(0, 0, &layout_now);
	return &layout_now;
}

#if CTIL_WIN_SYSTEM
#include <stdio.h>
void CTIL_N(win_layout_say)(void)
{
	static const char *const kinds[3] = { "native", "row", "column" };
	const struct ctil_win_layout *l = CTIL_N(win_layout_now)();
	uint32_t k, d = CTIL_N(win).display;
	fprintf(stderr, "window: %u screens in %u window%s, layout %s %ux%u (display %ux%u, scale %u):", CTIL_SCREENS,
		CTIL_WIN_N, CTIL_WIN_N > 1 ? "s" : "", kinds[l->kind], l->w, l->h, d & 0xFFFF, d >> 16, l->scale);
	for (k = 0; k < CTIL_SCREENS; k++)
		fprintf(stderr, " %u at %u,%u %ux%u", k, l->at[k].x, l->at[k].y, l->at[k].w, l->at[k].h);
	fputc('\n', stderr);
}
#endif

void CTIL_N(win_screen_size)(uint32_t w, uint32_t width, uint32_t height, uint32_t *ww, uint32_t *wh)
{
	const struct ctil_win_layout *l = CTIL_N(win_layout_now)();
	uint32_t nw, nh, lw = l->w, lh = l->h;
	CTIL_N(win_native_size)(&nw, &nh);
#if CTIL_WIN_N > 1
	lw = l->at[w < CTIL_SCREENS ? w : 0].w;
	lh = l->at[w < CTIL_SCREENS ? w : 0].h;
#else
	(void)w;
#endif
	*ww = (uint32_t)((uint64_t)lw * width / nw);
	*wh = (uint32_t)((uint64_t)lh * height / nh);
	if (*ww == 0)
		*ww = 1;
	if (*wh == 0)
		*wh = 1;
}

void CTIL_N(win_place)(uint32_t w, uint32_t width, uint32_t height, int32_t *x, int32_t *y)
{
	const struct ctil_win_layout *l = CTIL_N(win_layout_now)();
	const struct ctil_win_rect *r = &l->at[w < CTIL_SCREENS ? w : 0];
	uint32_t d = CTIL_N(win).display, dw = d & 0xFFFF, dh = d >> 16;
	/* the arrangement at this window's scale: WIDTH / r->w across, HEIGHT / r->h down */
	int64_t tw = (int64_t)l->w * width / r->w, th = (int64_t)l->h * height / r->h, ox = 0, oy = 0;
	if (dw && dh) {
		ox = ((int64_t)dw - tw) / 2;
		oy = ((int64_t)dh - th) / 2;
		if (ox < 0)
			ox = 0;
		if (oy < 0)
			oy = 0;
	}
	*x = (int32_t)(ox + (int64_t)r->x * width / r->w);
	*y = (int32_t)(oy + (int64_t)r->y * height / r->h);
}
#endif

/* window W's pixel (X, Y), its size WW x WH, as a place in the machine's picture: 0..65535 across it each way (the
   description's host-pointer) -> 0, or -1 off every screen. The screens as the presenters show them: the window's
   arrangement (screen W alone with the multiplexer, the layout without it) at the largest whole scale the window
   takes, else the largest fraction, centred (vulkan/present.c show_screens) */
int CTIL_N(win_point)(uint32_t w, uint32_t x, uint32_t y, uint32_t ww, uint32_t wh, uint32_t *nx, uint32_t *ny)
{
	if (ww == 0 || wh == 0 || x >= ww || y >= wh)
		return -1;
#if CTIL_SCREENS > 1
	{
		const struct ctil_win_layout *l = CTIL_N(win_layout_now)();
		uint32_t nw, nh, lw, lh, tw, th, k, k0 = 0, k1 = CTIL_SCREENS;
		struct ctil_win_rect at[CTIL_SCREENS];
		CTIL_N(win_native_size)(&nw, &nh);
#if CTIL_WIN_N > 1
		k0 = w < CTIL_SCREENS ? w : 0;
		k1 = k0 + 1;
		at[k0].x = at[k0].y = 0;
		at[k0].w = lw = l->at[k0].w;
		at[k0].h = lh = l->at[k0].h;
#else
		(void)w;
		for (k = 0; k < CTIL_SCREENS; k++)
			at[k] = l->at[k];
		lw = l->w;
		lh = l->h;
#endif
		if (ww >= lw && wh >= lh) {
			uint32_t s = ww / lw < wh / lh ? ww / lw : wh / lh;
			tw = lw * s;
			th = lh * s;
		} else if ((uint64_t)ww * lh <= (uint64_t)wh * lw) {
			tw = ww;
			th = (uint32_t)((uint64_t)lh * ww / lw);
		} else {
			th = wh;
			tw = (uint32_t)((uint64_t)lw * wh / lh);
		}
		for (k = k0; k < k1; k++) {
			/* the screen's place in the window, then the same place in its native rectangle */
			uint64_t x0 = (ww - tw) / 2 + (uint64_t)at[k].x * tw / lw, y0 = (wh - th) / 2 + (uint64_t)at[k].y * th / lh;
			uint64_t sw = (uint64_t)at[k].w * tw / lw, sh = (uint64_t)at[k].h * th / lh;
			const struct ctil_win_rect *r = &CTIL_N(win_screens)[k];
			if (x >= x0 && x < x0 + sw && y >= y0 && y < y0 + sh) {
				uint64_t px = r->x * sw + (x - x0) * r->w, py = r->y * sh + (y - y0) * r->h;
				*nx = (uint32_t)(px * 65535 / (sw * nw));
				*ny = (uint32_t)(py * 65535 / (sh * nh));
				return 0;
			}
		}
		return -1;
	}
#else
	(void)w;
	*nx = (uint32_t)((uint64_t)x * 65535 / (ww - (ww > 1)));
	*ny = (uint32_t)((uint64_t)y * 65535 / (wh - (wh > 1)));
	return 0;
#endif
}

static void ring_push(uint32_t kind, uint32_t arg, uint64_t ns)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t i = s->head % CTIL_WIN_RING;
	s->kind[i] = (uint16_t)kind;
	s->arg[i] = arg;
	s->ns[i] = ns;
	CTIL_N(win_store32)(&s->head, s->head + 1);
}

static void set_flag(uint32_t i, uint32_t flag, int on)
{
	struct ctil_window_state *s = &CTIL_N(win);
	CTIL_N(win_store32)(&s->flags[i], on ? s->flags[i] | flag : s->flags[i] & ~flag);
}

/* the logical size of PIXELS at the scale Q16: rounded to the nearest */
static uint32_t logical_of(uint32_t pixels, uint32_t q16)
{
	uint64_t w = pixels & 0xFFFF, h = pixels >> 16;
	if (q16 == 0 || q16 == 65536)
		return pixels;
	w = (w * 65536 + q16 / 2) / q16;
	h = (h * 65536 + q16 / 2) / q16;
	return (uint32_t)(w & 0xFFFF) | (uint32_t)(h & 0xFFFF) << 16;
}

int CTIL_N(win_note)(uint32_t w, uint32_t kind, uint32_t arg, uint64_t ns)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t i = CTIL_WIN_I(w);
	switch (kind) {
	case CTIL_WIN_EV_RESIZE:
		if (arg == s->pixels[i] || (arg & 0xFFFF) == 0 || (arg >> 16) == 0)
			return 0;
		s->pixels[i] = arg;
		s->size[i] = logical_of(arg, s->scale_q16[i]);
		s->resize_ns[i] = ns;
		CTIL_N(win_store32)(&s->resizes[i], s->resizes[i] + 1);
		break;
	case CTIL_WIN_EV_CLOSE:
		if (s->flags[i] & CTIL_WIN_CLOSE)
			return 0;
		s->close_ns[i] = ns;
		set_flag(i, CTIL_WIN_CLOSE, 1);
		break;
	case CTIL_WIN_EV_FOCUS:
		if (!(s->flags[i] & CTIL_WIN_FOCUS) == !arg)
			return 0;
		s->focus_ns[i] = ns;
		set_flag(i, CTIL_WIN_FOCUS, arg != 0);
		break;
	case CTIL_WIN_EV_MINIMISE:
		if (!(s->flags[i] & CTIL_WIN_MINIMISED) == !arg)
			return 0;
		set_flag(i, CTIL_WIN_MINIMISED, arg != 0);
		break;
	case CTIL_WIN_EV_MODE:
		if (arg == s->mode[i] || arg > CTIL_WIN_BORDERLESS)
			return 0;
		s->mode[i] = arg;
		break;
	case CTIL_WIN_EV_SCALE:
		if (arg == s->scale_q16[i] || arg == 0)
			return 0;
		s->scale_q16[i] = arg;
		s->dpi[i] = (uint32_t)(((uint64_t)arg * 96 + 32768) >> 16);
		s->size[i] = logical_of(s->pixels[i], arg);
		break;
	case CTIL_WIN_EV_REFRESH:
		if (arg == s->refresh_mhz[i])
			return 0;
		s->refresh_mhz[i] = arg;
		break;
	default:
		return 0;
	}
	ring_push(kind | i << 8, arg, ns);
	return 1;
}

/* ---- injected events: a test's, a script's ---- */

enum { INJECT = 64 };
static struct { uint32_t kind[INJECT], arg[INJECT]; uint64_t ns[INJECT]; uint32_t n; } injected;

void CTIL_N(host_win_inject)(uint32_t kind, uint32_t arg, uint64_t ns)
{
	if (injected.n < INJECT) {
		injected.kind[injected.n] = kind;
		injected.arg[injected.n] = arg;
		injected.ns[injected.n] = ns;
		injected.n++;
	}
}

/* the injected events noted, in order -> how many changed the state */
uint32_t CTIL_N(win_note_injected)(void)
{
	uint32_t i, n = 0;
	for (i = 0; i < injected.n; i++)
		n += (uint32_t)CTIL_N(win_note)(injected.kind[i] >> 8, injected.kind[i] & 0xFF, injected.arg[i],
						injected.ns[i] ? injected.ns[i] : CTIL_N(win_now_ns)());
	injected.n = 0;
	return n;
}

uint32_t CTIL_N(host_win_pump)(void)
{
	return CTIL_N(win_pump)();
}

int32_t CTIL_N(host_win_open)(uint32_t w, uint32_t width, uint32_t height, uint32_t flags)
{
	return CTIL_N(win_open)(w, width, height, flags);
}

void CTIL_N(host_win_close)(uint32_t w)
{
	CTIL_N(win_close)(w);
}

#if CTIL_WIN_SYSTEM
#include <stdio.h>
#endif

/* what each scanout buffer's last get gave: its stride, offset, layout and bytes */
static uint64_t scanout_info[CTIL_WIN_N][3][4];

int32_t CTIL_N(host_win_scanout_get)(uint32_t w, uint32_t i, uint32_t width, uint32_t height, uint32_t fourcc,
				     uint64_t modifier)
{
	int fd = -1;
	uint32_t stride = 0, offset = 0;
	uint64_t size = 0;
	if (w >= CTIL_WIN_N || i > 2) {
		/* (the none back end alone, freestanding on DOS, has no stdio and no scanout buffers to name) */
#if CTIL_WIN_SYSTEM
		fprintf(stderr, "window: scanout buffer %u of window %u: the windows are 0 .. %u, the buffers 0 .. 2\n",
			i, w, CTIL_WIN_N - 1);
#endif
		return -1;
	}
	if (CTIL_N(win_scanout_get)(w, i, width, height, fourcc, &fd, &stride, &offset, &modifier, &size) != 0)
		return -1;
	scanout_info[w][i][CTIL_WIN_SCANOUT_STRIDE] = stride;
	scanout_info[w][i][CTIL_WIN_SCANOUT_OFFSET] = offset;
	scanout_info[w][i][CTIL_WIN_SCANOUT_MODIFIER] = modifier;
	scanout_info[w][i][CTIL_WIN_SCANOUT_SIZE] = size;
	return fd;
}

uint64_t CTIL_N(host_win_scanout_info)(uint32_t w, uint32_t i, uint32_t what)
{
	return w < CTIL_WIN_N && i < 3 && what < 4 ? scanout_info[w][i][what] : 0;
}

int32_t CTIL_N(host_win_scanout_show)(uint32_t w, uint32_t i, int32_t acquire_fence_fd)
{
	return CTIL_N(win_scanout_show)(w, i, acquire_fence_fd);
}

int32_t CTIL_N(host_win_scanout_release)(uint32_t w, uint32_t i)
{
	return CTIL_N(win_scanout_release)(w, i);
}

/* ---- the none back end ---- */
#if !CTIL_WIN_SYSTEM

/* No window system: a window is never opened, the state is the "window" of a run with none, and the wants are
 * applied by the state alone, as a window system that does at once what it is asked would (the reference of
 * src/lib/window.lisp). The screen is the platform's direct display (window.h, CTIL_WIN_DIRECT), else nothing:
 * the screen resolute keeps the picture in its own memory (--headless, --shot, --dump-frames). */

uint64_t CTIL_N(win_now_ns)(void)
{
	return CTIL_N(host_real_usec)() * 1000u;
}

int CTIL_N(win_available)(void)
{
	return 0;
}

/* no display a window opens on: the platform's direct display picks its own layout (dos.c's VBE) */
uint32_t CTIL_N(win_display)(void)
{
	return CTIL_N(win).display;
}

/* the display a mode asks for, when it is not a window's: the reference's (src/lib/window.lisp) */
enum { DISPLAY_W = 1920, DISPLAY_H = 1080 };
static uint32_t windowed_pixels[CTIL_WIN_N];

int CTIL_N(win_open)(uint32_t w, uint32_t width, uint32_t height, uint32_t flags)
{
	(void)w;
	(void)width;
	(void)height;
	(void)flags;
	return -1;
}

void CTIL_N(win_close)(uint32_t w)
{
	(void)w;
}

/* window I's wants applied as a window system that obeys at once would: a mode a MODE and a RESIZE (the display's
 * size, or the windowed size again), a fit a RESIZE, the cursor's flags set, the present mode taken */
static void apply_wants(uint32_t i, uint64_t ns)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t m = s->want[CTIL_WIN_WANT_MODE][i], fit = s->want[CTIL_WIN_WANT_FIT][i];
	if (m <= CTIL_WIN_BORDERLESS && m != s->mode[i]) {
		if (s->mode[i] == CTIL_WIN_WINDOWED)
			windowed_pixels[i] = s->pixels[i];
		CTIL_N(win_note)(i, CTIL_WIN_EV_MODE, m, ns);
		CTIL_N(win_note)(i, CTIL_WIN_EV_RESIZE, m == CTIL_WIN_WINDOWED ? windowed_pixels[i]
					: (uint32_t)DISPLAY_W | (uint32_t)DISPLAY_H << 16, ns);
	}
	if (fit && s->mode[i] == CTIL_WIN_WINDOWED) {
		/* a logical size: its pixels at the scale */
		uint64_t w = ((uint64_t)(fit & 0xFFFF) * s->scale_q16[i] + 32768) >> 16;
		uint64_t h = ((uint64_t)(fit >> 16) * s->scale_q16[i] + 32768) >> 16;
		CTIL_N(win_note)(i, CTIL_WIN_EV_RESIZE, (uint32_t)(w & 0xFFFF) | (uint32_t)(h & 0xFFFF) << 16, ns);
		s->want[CTIL_WIN_WANT_FIT][i] = 0;
	}
	set_flag(i, CTIL_WIN_CURSOR_HIDDEN, s->want[CTIL_WIN_WANT_CURSOR][i] & 1);
	set_flag(i, CTIL_WIN_CURSOR_CAPTURED, s->want[CTIL_WIN_WANT_CURSOR][i] & 2);
	if (s->want[CTIL_WIN_WANT_PRESENT][i] <= CTIL_WIN_IMMEDIATE)
		s->present[i] = s->want[CTIL_WIN_WANT_PRESENT][i];
}

uint32_t CTIL_N(win_pump)(void)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t head = s->head, i;
	CTIL_N(win_note_injected)();
	if (s->want_serial != s->applied) {
		uint64_t ns = CTIL_N(win_now_ns)();
		s->applied = s->want_serial;
		for (i = 0; i < CTIL_WIN_N; i++)
			apply_wants(i, ns);
	}
	for (i = 0; i < CTIL_WIN_N; i++)
		s->title_applied[i] = s->title_serial[i];
	return s->head - head;
}

#if defined(CTIL_WIN_DIRECT)
/* the platform's direct display (window.h): the dos resolute's VBE linear framebuffer */
uint32_t *CTIL_N(win_pic_begin)(uint32_t w, uint32_t width, uint32_t height)
{
	return CTIL_N(win_direct_begin)(w, width, height);
}

int CTIL_N(win_pic_show)(uint32_t w, uint32_t width, uint32_t height)
{
	return CTIL_N(win_direct_show)(w, width, height);
}
#else
uint32_t *CTIL_N(win_pic_begin)(uint32_t w, uint32_t width, uint32_t height)
{
	(void)w;
	(void)width;
	(void)height;
	return 0;
}

int CTIL_N(win_pic_show)(uint32_t w, uint32_t width, uint32_t height)
{
	(void)w;
	(void)width;
	(void)height;
	return -1;
}
#endif

void *CTIL_N(win_native)(uint32_t w, uint32_t what)
{
	(void)w;
	(void)what;
	return 0;
}

int CTIL_N(win_dxgi_hwnd)(uint32_t w, void **out)
{
	(void)w;
	(void)out;
	return -1;
}

int CTIL_N(win_metal_layer)(uint32_t w, void **out)
{
	(void)w;
	(void)out;
	return -1;
}

int CTIL_N(win_dmabuf_present)(uint32_t w, int fd, uint32_t width, uint32_t height, uint32_t stride, uint32_t fourcc)
{
	(void)w;
	(void)fd;
	(void)width;
	(void)height;
	(void)stride;
	(void)fourcc;
	return -1;
}

int CTIL_N(win_scanout_get)(uint32_t w, uint32_t i, uint32_t width, uint32_t height, uint32_t fourcc, int *fd,
			    uint32_t *stride, uint32_t *offset, uint64_t *modifier, uint64_t *size)
{
	(void)w;
	(void)i;
	(void)width;
	(void)height;
	(void)fourcc;
	(void)fd;
	(void)stride;
	(void)offset, (void)modifier, (void)size;
	return -1;
}

int CTIL_N(win_scanout_show)(uint32_t w, uint32_t i, int acquire_fence_fd)
{
	(void)w;
	(void)i;
	(void)acquire_fence_fd;
	return -1;
}

int CTIL_N(win_scanout_release)(uint32_t w, uint32_t i)
{
	(void)w;
	(void)i;
	return -1;
}

int CTIL_N(win_dmabuf_import)(uint32_t w, uint32_t i, int fd, uint32_t width, uint32_t height, uint32_t stride,
			      uint32_t offset, uint32_t fourcc, uint64_t modifier)
{
	(void)w;
	(void)i;
	(void)fd;
	(void)width;
	(void)height;
	(void)stride;
	(void)offset;
	(void)fourcc;
	(void)modifier;
	return -1;
}

int CTIL_N(win_dmabuf_show)(uint32_t w, uint32_t i, int acquire_fence_fd)
{
	(void)w;
	(void)i;
#if !defined(_WIN32) && !defined(CTIL_DOS_H)
	if (acquire_fence_fd >= 0)
		close(acquire_fence_fd);  /* the back end's to close, refused or not (window.h) */
#else
	(void)acquire_fence_fd;  /* no sync files there (win32, dos: dos.c includes this file after dos.h) */
#endif
	return -1;
}

int CTIL_N(win_dmabuf_idle)(uint32_t w, uint32_t i)
{
	(void)w;
	(void)i;
	return 1;
}

#endif
