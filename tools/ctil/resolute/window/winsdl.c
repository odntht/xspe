/* winsdl.c - the sdl3 window back end (XSPE_WINDOW_HOST=sdl3, or sdl): the abstract window state (window.h) on
 * SDL 3's window.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Compiled only in a build whose window host is sdl3 (cmake/kit.cmake, CTIL_WINDOW_SDL3), beside the sdl3
 * resolute (sdl3.c: audio, and the input back end's events). [SDL3]
 *
 * The pump: SDL_PumpEvents, never SDL_WaitEvent, then sdl3.c's poll, which drains SDL's queue for the input back
 * end. The window's own events reach the state through an event watch (SDL_AddEventWatch): SDL calls it as each
 * event enters the queue, on the thread that pumps, with the event's own SDL_GetTicksNS stamp, so the state sees
 * every window event whichever reader drains the queue, and copies none.
 *
 * Present paths (docs/window.md): Vulkan, SDL_Vulkan_CreateSurface (the platform's own surface underneath: xlib
 * or xcb, win32, wayland); a picture in memory, a streaming texture that the screen resolute's stores go into in
 * place (SDL_LockTexture), then SDL's renderer: the texture's upload (one copy, SDL's or the driver's) and the
 * scale to the window (a draw). On Windows SDL's own window procedure runs DefWindowProc's modal move and size
 * loop, during which the pump does not return (the win_raw back end's pump thread avoids that).
 */
#ifdef __APPLE__
#include <pthread.h>
#endif
#include <stdint.h>
#include <stdio.h>
#ifndef _WIN32
#include <unistd.h>
#endif
#include <stdlib.h>

/* no Vulkan surface in a build whose GPU host is not Vulkan (either resolute's word for it) */
#if defined(CTIL_SDL3_NO_VULKAN) && !defined(CTIL_WINDOW_NO_VULKAN)
#define CTIL_WINDOW_NO_VULKAN 1
#endif
#ifndef CTIL_WINDOW_NO_VULKAN
#include <vulkan/vulkan.h>
#endif
#include <SDL3/SDL.h>
#if defined(__APPLE__)
#include <SDL3/SDL_metal.h>
#endif
#ifndef CTIL_WINDOW_NO_VULKAN
#include <SDL3/SDL_vulkan.h>
#endif

#include "window.h"
#include "sdl3.h"

static SDL_Window *window[CTIL_WIN_N];
static SDL_Renderer *renderer[CTIL_WIN_N];
static SDL_Texture *picture[CTIL_WIN_N];
static uint32_t picture_w[CTIL_WIN_N], picture_h[CTIL_WIN_N];
static int locked[CTIL_WIN_N], watching;
#if defined(__APPLE__)
static SDL_MetalView metal_view[CTIL_WIN_N];   /* a CAMetalLayer-backed view, with CTIL_WIN_OPEN_METAL [SDL3MTL] */
#endif
static uint32_t asked_mode[CTIL_WIN_N];   /* the full-screen mode last asked for: SDL says only full screen or not */

uint64_t CTIL_N(win_now_ns)(void)
{
	return SDL_GetTicksNS();
}

int CTIL_N(win_available)(void)
{
	return CTIL_N(sdl3_available)();
}

uint32_t CTIL_N(win_display)(void)
{
	SDL_Rect r;
	uint32_t d = 0;
	SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");
	SDL_SetHint(SDL_HINT_VIDEO_X11_NET_WM_BYPASS_COMPOSITOR, "0");
	if (!SDL_InitSubSystem(SDL_INIT_VIDEO))
		return CTIL_N(win).display;
	if (SDL_GetDisplayUsableBounds(SDL_GetPrimaryDisplay(), &r) && r.w > 0 && r.h > 0)
		d = (uint32_t)(r.w & 0xFFFF) | (uint32_t)(r.h & 0xFFFF) << 16;
	SDL_QuitSubSystem(SDL_INIT_VIDEO);
	CTIL_N(win).display = d;
	return d;
}

/* window I's display's refresh, mHz; 0 unknown */
static uint32_t refresh_mhz(uint32_t i)
{
	const SDL_DisplayMode *m = SDL_GetCurrentDisplayMode(SDL_GetDisplayForWindow(window[i]));
	return m && m->refresh_rate > 0 ? (uint32_t)(m->refresh_rate * 1000.0f + 0.5f) : 0;
}

static uint32_t pixels_now(uint32_t i)
{
	int w = 0, h = 0;
	SDL_GetWindowSizeInPixels(window[i], &w, &h);
	return (uint32_t)(w & 0xFFFF) | (uint32_t)(h & 0xFFFF) << 16;
}

static uint32_t scale_now(uint32_t i)
{
	return (uint32_t)(SDL_GetWindowDisplayScale(window[i]) * 65536.0f + 0.5f);
}

/* the window of SDL's ID -> its index, or -1 for none of ours */
static int window_of(SDL_WindowID id)
{
	uint32_t i;
	for (i = 0; i < CTIL_WIN_N; i++)
		if (window[i] && SDL_GetWindowID(window[i]) == id)
			return (int)i;
	return -1;
}

/* the windows' events as SDL queues them (an event watch: the pumping thread, in order) */
static bool SDLCALL watch(void *userdata, SDL_Event *e)
{
	uint64_t ns = e->common.timestamp;
	int k;
	uint32_t i;
	(void)userdata;
	if (e->type == SDL_EVENT_QUIT) {
		CTIL_N(win_note)(0, CTIL_WIN_EV_CLOSE, 0, ns);
		return true;
	}
	if (e->type < SDL_EVENT_WINDOW_FIRST || e->type > SDL_EVENT_WINDOW_LAST || (k = window_of(e->window.windowID)) < 0)
		return true;
	i = (uint32_t)k;
	switch (e->type) {
	case SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
		CTIL_N(win_note)(i, CTIL_WIN_EV_RESIZE, (uint32_t)(e->window.data1 & 0xFFFF) |
				 (uint32_t)(e->window.data2 & 0xFFFF) << 16, ns);
		break;
	case SDL_EVENT_WINDOW_CLOSE_REQUESTED:
		CTIL_N(win_note)(i, CTIL_WIN_EV_CLOSE, 0, ns);
		break;
	case SDL_EVENT_WINDOW_FOCUS_GAINED:
	case SDL_EVENT_WINDOW_FOCUS_LOST:
		CTIL_N(win_note)(i, CTIL_WIN_EV_FOCUS, e->type == SDL_EVENT_WINDOW_FOCUS_GAINED, ns);
		break;
	case SDL_EVENT_WINDOW_MINIMIZED:
	case SDL_EVENT_WINDOW_RESTORED:
		CTIL_N(win_note)(i, CTIL_WIN_EV_MINIMISE, e->type == SDL_EVENT_WINDOW_MINIMIZED, ns);
		break;
	case SDL_EVENT_WINDOW_ENTER_FULLSCREEN:
		CTIL_N(win_note)(i, CTIL_WIN_EV_MODE, asked_mode[i] ? asked_mode[i] : CTIL_WIN_BORDERLESS, ns);
		break;
	case SDL_EVENT_WINDOW_LEAVE_FULLSCREEN:
		CTIL_N(win_note)(i, CTIL_WIN_EV_MODE, CTIL_WIN_WINDOWED, ns);
		break;
	case SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED:
		CTIL_N(win_note)(i, CTIL_WIN_EV_SCALE, scale_now(i), ns);
		break;
	case SDL_EVENT_WINDOW_DISPLAY_CHANGED:
		CTIL_N(win_note)(i, CTIL_WIN_EV_REFRESH, refresh_mhz(i), ns);
		break;
	default:
		break;
	}
	return true;
}

int CTIL_N(win_open)(uint32_t w, uint32_t width, uint32_t height, uint32_t flags)
{
	SDL_WindowFlags wf = SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY;
	uint32_t i = CTIL_WIN_I(w);
	uint64_t ns;
	if (window[i])
		return 0;
	/* SIGTERM and SIGINT are the binary's (unix.c's stop_handlers), not an event to poll;
	   no _NET_WM_BYPASS_COMPOSITOR on X11, which makes KWin suspend compositing and flash black on close */
	SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1");
	SDL_SetHint(SDL_HINT_VIDEO_X11_NET_WM_BYPASS_COMPOSITOR, "0");
	if (!SDL_InitSubSystem(SDL_INIT_VIDEO)) {
		SDL_Log(CTIL_NAME ": SDL_Init: %s", SDL_GetError());
		return -1;
	}
	if (flags & CTIL_WIN_OPEN_VULKAN)
		wf |= SDL_WINDOW_VULKAN;
	if (flags & CTIL_WIN_OPEN_METAL)
		wf |= SDL_WINDOW_METAL;
	/* full screen is the desktop's mode, borderless over the display (SDL's default full screen) */
	if (flags & CTIL_WIN_OPEN_FULLSCREEN) {
		wf |= SDL_WINDOW_FULLSCREEN;
		asked_mode[i] = CTIL_WIN_BORDERLESS;
	}
	/* its title is the run's to write (host-win-title), right after it opens */
	window[i] = SDL_CreateWindow("", (int)width, (int)height, wf);
	if (!window[i]) {
		SDL_Log(CTIL_NAME ": SDL_CreateWindow: %s", SDL_GetError());
		SDL_QuitSubSystem(SDL_INIT_VIDEO);
		return -1;
	}
#if CTIL_WIN_N > 1 && CTIL_SCREENS > 1
	/* a multiplexer's windows where the layout puts them (window.c win_place); a window manager may move them */
	if (!(flags & CTIL_WIN_OPEN_FULLSCREEN)) {
		int32_t x, y;
		SDL_Rect r;
		CTIL_N(win_place)(i, width, height, &x, &y);
		if (SDL_GetDisplayUsableBounds(SDL_GetPrimaryDisplay(), &r)) {
			x += r.x;
			y += r.y;
		}
		SDL_SetWindowPosition(window[i], x, y);
	}
#endif
#ifdef CTIL_SDL3_ICON
	{
		SDL_Surface *icon = CTIL_N(sdl3_icon)();
		if (icon) {
			SDL_SetWindowIcon(window[i], icon);
			SDL_DestroySurface(icon);
		}
	}
#endif
#if defined(__APPLE__)
	if (flags & CTIL_WIN_OPEN_METAL) {
		metal_view[i] = SDL_Metal_CreateView(window[i]);
		if (!metal_view[i]) {
			SDL_Log(CTIL_NAME ": SDL_Metal_CreateView: %s", SDL_GetError());
			SDL_DestroyWindow(window[i]);
			window[i] = NULL;
			SDL_QuitSubSystem(SDL_INIT_VIDEO);
			return -1;
		}
	}
#endif
	if (flags & CTIL_WIN_OPEN_PICTURE) {
		renderer[i] = SDL_CreateRenderer(window[i], NULL);
		if (!renderer[i]) {
			SDL_Log(CTIL_NAME ": SDL_CreateRenderer: %s", SDL_GetError());
			SDL_DestroyWindow(window[i]);
			window[i] = NULL;
			SDL_QuitSubSystem(SDL_INIT_VIDEO);
			return -1;
		}
		SDL_SetRenderVSync(renderer[i], 1);
	}
	CTIL_N(win_reset)(i);
	ns = SDL_GetTicksNS();
	CTIL_N(win_note)(i, CTIL_WIN_EV_SCALE, scale_now(i), ns);
	CTIL_N(win_note)(i, CTIL_WIN_EV_RESIZE, pixels_now(i), ns);
	CTIL_N(win_note)(i, CTIL_WIN_EV_REFRESH, refresh_mhz(i), ns);
	if (flags & CTIL_WIN_OPEN_FULLSCREEN)
		CTIL_N(win_note)(i, CTIL_WIN_EV_MODE, CTIL_WIN_BORDERLESS, ns);
	if (SDL_GetWindowFlags(window[i]) & SDL_WINDOW_INPUT_FOCUS)
		CTIL_N(win_note)(i, CTIL_WIN_EV_FOCUS, 1, ns);
	CTIL_N(win_store32)(&CTIL_N(win).flags[i], CTIL_N(win).flags[i] | CTIL_WIN_OPEN);
	if (!watching++)
		SDL_AddEventWatch(watch, NULL);
	return 0;
}

void CTIL_N(win_close)(uint32_t w)
{
	uint32_t i = CTIL_WIN_I(w);
	if (!window[i])
		return;
	if (!--watching)
		SDL_RemoveEventWatch(watch, NULL);
	if (picture[i])
		SDL_DestroyTexture(picture[i]);
	picture[i] = NULL;
	picture_w[i] = picture_h[i] = 0;
	locked[i] = 0;
	if (renderer[i])
		SDL_DestroyRenderer(renderer[i]);
	renderer[i] = NULL;
#if defined(__APPLE__)
	if (metal_view[i])
		SDL_Metal_DestroyView(metal_view[i]);
	metal_view[i] = NULL;
#endif
	SDL_DestroyWindow(window[i]);
	window[i] = NULL;
	CTIL_N(win_store32)(&CTIL_N(win).flags[i], CTIL_N(win).flags[i] & ~(uint32_t)CTIL_WIN_OPEN);
	SDL_QuitSubSystem(SDL_INIT_VIDEO);
}

/* window I at W x H (logical), or the largest of its shape the display's usable area takes */
static void fit(uint32_t i, uint32_t width, uint32_t height)
{
	SDL_Rect r;
	uint64_t w = width, h = height;
	if (SDL_GetDisplayUsableBounds(SDL_GetDisplayForWindow(window[i]), &r) && r.w > 0 && r.h > 0 &&
	    (w > (uint64_t)r.w || h > (uint64_t)r.h)) {
		if (w * (uint64_t)r.h > h * (uint64_t)r.w) {
			h = h * (uint64_t)r.w / w;
			w = (uint64_t)r.w;
		} else {
			w = w * (uint64_t)r.h / h;
			h = (uint64_t)r.h;
		}
	}
	if (!SDL_SetWindowSize(window[i], (int)w, (int)h))
		SDL_Log(CTIL_NAME ": SDL_SetWindowSize(%d, %d): %s", (int)w, (int)h, SDL_GetError());
}

/* window I's wants; the window system's answers come back as events */
static void apply_wants(uint32_t i)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t m = s->want[CTIL_WIN_WANT_MODE][i], c = s->want[CTIL_WIN_WANT_CURSOR][i];
	uint32_t f = s->want[CTIL_WIN_WANT_FIT][i], p = s->want[CTIL_WIN_WANT_PRESENT][i];
	if (m <= CTIL_WIN_BORDERLESS && m != s->mode[i]) {
		asked_mode[i] = m;
		if (m == CTIL_WIN_FULLSCREEN)
			/* exclusive: the display's own mode, set */
			SDL_SetWindowFullscreenMode(window[i], SDL_GetDesktopDisplayMode(SDL_GetDisplayForWindow(window[i])));
		else if (m == CTIL_WIN_BORDERLESS)
			SDL_SetWindowFullscreenMode(window[i], NULL);
		SDL_SetWindowFullscreen(window[i], m != CTIL_WIN_WINDOWED);
	}
	if (f && s->mode[i] == CTIL_WIN_WINDOWED) {
		fit(i, f & 0xFFFF, f >> 16);
		s->want[CTIL_WIN_WANT_FIT][i] = 0;
	}
	if (c & 1)
		SDL_HideCursor();
	else
		SDL_ShowCursor();
	SDL_SetWindowRelativeMouseMode(window[i], (c & 2) != 0);
	CTIL_N(win_store32)(&s->flags[i], (s->flags[i] & ~(uint32_t)(CTIL_WIN_CURSOR_HIDDEN | CTIL_WIN_CURSOR_CAPTURED)) |
			    (c & 1 ? CTIL_WIN_CURSOR_HIDDEN : 0) | (c & 2 ? CTIL_WIN_CURSOR_CAPTURED : 0));
	/* SDL's renderer has vsync or none: the picture's present mode (the Vulkan presenter sets its own) */
	if (renderer[i] && p <= CTIL_WIN_IMMEDIATE && SDL_SetRenderVSync(renderer[i], p == CTIL_WIN_IMMEDIATE ? 0 : 1))
		s->present[i] = p == CTIL_WIN_IMMEDIATE ? CTIL_WIN_IMMEDIATE : CTIL_WIN_FIFO;
}

uint32_t CTIL_N(win_pump)(void)
{
#ifdef __APPLE__
	if (!pthread_main_np()) /* AppKit takes events on the main thread alone */
		return 0;
#endif
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t head = s->head, i;
	CTIL_N(win_note_injected)();
	if (!watching)
		return s->head - head;
	SDL_PumpEvents();
	/* the queue drained for the input back end (sdl3.c's handle); the windows' events were noted as they came */
	CTIL_N(sdl3_poll)();
	if (s->want_serial != s->applied) {
		s->applied = s->want_serial;
		for (i = 0; i < CTIL_WIN_N; i++)
			if (window[i])
				apply_wants(i);
	}
	for (i = 0; i < CTIL_WIN_N; i++)
		if (window[i] && s->title_serial[i] != s->title_applied[i]) {
			s->title_applied[i] = s->title_serial[i];
			if (!SDL_SetWindowTitle(window[i], s->title[i]))
				SDL_Log(CTIL_NAME ": SDL_SetWindowTitle(\"%s\"): %s", s->title[i], SDL_GetError());
		}
	return s->head - head;
}

#ifdef __APPLE__
void CTIL_N(host_main_pump)(void)
{
	CTIL_N(win_pump)();
}
#endif

uint32_t *CTIL_N(win_pic_begin)(uint32_t w, uint32_t width, uint32_t height)
{
	uint32_t i = CTIL_WIN_I(w);
	void *pixels;
	int pitch;
	if (!renderer[i] || width == 0 || height == 0)
		return NULL;
	if (locked[i]) {
		SDL_UnlockTexture(picture[i]);
		locked[i] = 0;
	}
	if (!picture[i] || picture_w[i] != width || picture_h[i] != height) {
		if (picture[i])
			SDL_DestroyTexture(picture[i]);
		/* R G B A bytes in memory: SDL's ABGR8888 on a little-endian host, the description's order */
		picture[i] = SDL_CreateTexture(renderer[i], SDL_PIXELFORMAT_RGBA32, SDL_TEXTUREACCESS_STREAMING,
					       (int)width, (int)height);
		if (!picture[i])
			return NULL;
		SDL_SetTextureScaleMode(picture[i], SDL_SCALEMODE_NEAREST);
		picture_w[i] = width;
		picture_h[i] = height;
	}
	if (!SDL_LockTexture(picture[i], NULL, &pixels, &pitch))
		return NULL;
	locked[i] = 1;
	/* rows packed, as the stores have them; a texture with padded rows takes the screen's copy instead */
	if ((uint32_t)pitch != width * 4) {
		SDL_UnlockTexture(picture[i]);
		locked[i] = 0;
		return NULL;
	}
	return pixels;
}

int CTIL_N(win_pic_show)(uint32_t w, uint32_t width, uint32_t height)
{
	uint32_t i = CTIL_WIN_I(w);
	if (!renderer[i] || !picture[i] || width != picture_w[i] || height != picture_h[i])
		return -1;
	if (locked[i]) {
		SDL_UnlockTexture(picture[i]);
		locked[i] = 0;
	}
	SDL_RenderClear(renderer[i]);
	SDL_RenderTexture(renderer[i], picture[i], NULL, NULL);
	SDL_RenderPresent(renderer[i]);
	return 0;
}

void *CTIL_N(win_native)(uint32_t w, uint32_t what)
{
	return what == CTIL_WIN_NATIVE_SDL ? (void *)window[CTIL_WIN_I(w)] : NULL;
}

#ifndef CTIL_WINDOW_NO_VULKAN
const char *const *CTIL_N(win_vk_extensions)(uint32_t *count)
{
	Uint32 n = 0;
	const char *const *e = SDL_Vulkan_GetInstanceExtensions(&n);
	*count = n;
	return e;
}

int CTIL_N(win_vk_surface)(uint32_t w, VkInstance instance, VkSurfaceKHR *surface)
{
	if (!SDL_Vulkan_CreateSurface(window[CTIL_WIN_I(w)], instance, NULL, surface)) {
		SDL_Log(CTIL_NAME ": SDL_Vulkan_CreateSurface: %s", SDL_GetError());
		return -1;
	}
	return 0;
}
#endif

int CTIL_N(win_dxgi_hwnd)(uint32_t w, void **out)
{
	(void)w;
	(void)out;
	fprintf(stderr, "window: a DXGI swapchain's window is the win_raw back end's (XSPE_WINDOW_HOST=win)\n");
	return -1;
}

int CTIL_N(win_metal_layer)(uint32_t w, void **out)
{
#if defined(__APPLE__)
	uint32_t i = CTIL_WIN_I(w);
	*out = metal_view[i] ? SDL_Metal_GetLayer(metal_view[i]) : NULL;
	return *out ? 0 : -1;
#else
	(void)w;
	(void)out;
	fprintf(stderr, "window: a Metal layer is Apple's (SDL_Metal_CreateView)\n");
	return -1;
#endif
}

int CTIL_N(win_dmabuf_present)(uint32_t w, int fd, uint32_t width, uint32_t height, uint32_t stride, uint32_t fourcc)
{
	(void)w;
	(void)fd;
	(void)width;
	(void)height;
	(void)stride;
	(void)fourcc;
	fprintf(stderr, "window: a dma-buf's present is not done on SDL 3\n");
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
	fprintf(stderr, "window: scanout buffers are not done on the sdl3 window host\n");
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
	(void)w, (void)i;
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
	fprintf(stderr, "window: a GPU host's dma-bufs shown with no WSI are x11_raw's (DRI3 + Present)\n");
	return -1;
}

int CTIL_N(win_dmabuf_show)(uint32_t w, uint32_t i, int acquire_fence_fd)
{
	(void)w;
	(void)i;
#ifndef _WIN32
	if (acquire_fence_fd >= 0)
		close(acquire_fence_fd);  /* the back end's to close, refused or not (window.h) */
#else
	(void)acquire_fence_fd;  /* no sync files there */
#endif
	return -1;
}

int CTIL_N(win_dmabuf_idle)(uint32_t w, uint32_t i)
{
	(void)w;
	(void)i;
	return 1;
}
