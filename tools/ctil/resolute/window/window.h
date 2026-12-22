/* window.h - the window resolute: the abstract window state (src/lib/window.lisp, docs/window.md), read in place.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * One back end a build (XSPE_WINDOW_HOST, cmake/switch.cmake), chosen when the kit is built and never at run time:
 * CTIL_WINDOW_SDL winsdl.c, CTIL_WINDOW_X11 winx11.c, CTIL_WINDOW_WIN winwin.c, else none (window.c's own). Only
 * that back end's file is compiled; the GPU host's device layer (vulkan/present.c, screen/screen.c) and the input
 * back end (tools/ctil/resolute/hid) call it with no indirection.
 *
 * The state is a structure the back end writes and everything else reads in place: the description's reads are
 * the inline loads below (host-win-get, host-win-stamp, the ring's), its writes inline stores into the WANT
 * fields (host-win-want, host-win-title), which the next pump applies with the window system's calls. The pump
 * (host-win-pump, CTIL_N(win_pump)) is the one call: it drains the window system without waiting, updates the
 * state through window.c's transitions (win_note) and hands what it does not use to the input back end.
 *
 * The event ring: CTIL_WIN_RING entries (kind, arg, the host's monotonic nanoseconds), HEAD counting every event
 * ever noted. A reader keeps its own count, reads entries HEAD - its count back, and knows it lost the oldest when
 * that is more than CTIL_WIN_RING. On the win back end the pump thread writes the ring and HEAD is stored with
 * release order, read with acquire order: an entry is whole before HEAD counts it.
 */
#ifndef CTIL_WINDOW_H
#define CTIL_WINDOW_H

#include <stdint.h>

#include "ctilrt.h"

enum {
	CTIL_WIN_RING = 64,
	CTIL_WIN_TITLE = 384,

	/* host-win-get's WHAT (src/lib/window.lisp: win-flags ...) */
	CTIL_WIN_GET_FLAGS = 0, CTIL_WIN_GET_SIZE = 1, CTIL_WIN_GET_PIXELS = 2, CTIL_WIN_GET_SCALE = 3,
	CTIL_WIN_GET_DPI = 4, CTIL_WIN_GET_REFRESH = 5, CTIL_WIN_GET_MODE = 6, CTIL_WIN_GET_PRESENT = 7,
	CTIL_WIN_GET_RESIZES = 8, CTIL_WIN_GET_HEAD = 9, CTIL_WIN_GET_HOST = 10, CTIL_WIN_GET_WINDOWS = 11,

	/* the flags */
	CTIL_WIN_OPEN = 1, CTIL_WIN_FOCUS = 2, CTIL_WIN_MINIMISED = 4, CTIL_WIN_CLOSE = 8, CTIL_WIN_OFFSCREEN = 16,
	CTIL_WIN_CURSOR_HIDDEN = 32, CTIL_WIN_CURSOR_CAPTURED = 64,

	/* the modes */
	CTIL_WIN_WINDOWED = 0, CTIL_WIN_FULLSCREEN = 1, CTIL_WIN_BORDERLESS = 2,

	/* the present modes (the GPU host's swapchain, the picture's show): wait for the display's refresh with a
	   queue, with the newest only, or not at all */
	CTIL_WIN_FIFO = 0, CTIL_WIN_MAILBOX = 1, CTIL_WIN_IMMEDIATE = 2,

	/* the event kinds; ARG: RESIZE the pixels, w | h << 16; FOCUS and MINIMISE 0 or 1; MODE the mode; SCALE the
	   scale (q16); REFRESH mHz */
	CTIL_WIN_EV_RESIZE = 1, CTIL_WIN_EV_CLOSE = 2, CTIL_WIN_EV_FOCUS = 3, CTIL_WIN_EV_MINIMISE = 4,
	CTIL_WIN_EV_MODE = 5, CTIL_WIN_EV_SCALE = 6, CTIL_WIN_EV_REFRESH = 7,

	/* host-win-want's WHAT: the mode, the present mode, the cursor (1 hidden, 2 captured: relative motion), a
	   logical size to fit (w | h << 16: that size, or the largest of its shape the display takes) */
	CTIL_WIN_WANT_MODE = 0, CTIL_WIN_WANT_PRESENT = 1, CTIL_WIN_WANT_CURSOR = 2, CTIL_WIN_WANT_FIT = 3,

	/* host-win-stamp's WHAT: VSYNC the last shown picture's vblank (the window system's completion: X Present's
	   CompleteNotify UST, on the host's CLOCK_MONOTONIC), MSC that vblank's count (0 for none) */
	CTIL_WIN_STAMP_CLOSE = 0, CTIL_WIN_STAMP_RESIZE = 1, CTIL_WIN_STAMP_FOCUS = 2, CTIL_WIN_STAMP_VSYNC = 3,
	CTIL_WIN_STAMP_MSC = 4,

	/* win_open's flags */
	CTIL_WIN_OPEN_FULLSCREEN = 1, CTIL_WIN_OPEN_VULKAN = 2, CTIL_WIN_OPEN_PICTURE = 4, CTIL_WIN_OPEN_METAL = 8,
	CTIL_WIN_OPEN_SCANOUT = 16,

	/* the back ends, host-win-get 10 */
	CTIL_WIN_HOST_NONE = 0, CTIL_WIN_HOST_SDL = 1, CTIL_WIN_HOST_X11 = 2, CTIL_WIN_HOST_WIN = 3,
	CTIL_WIN_HOST_ANDROID = 4, CTIL_WIN_HOST_WAYLAND = 5, CTIL_WIN_HOST_LV2 = 6
};

/* the X11 family (CTIL_WINDOW_X11): x11_xcb (winx11.c, CTIL_WINDOW_X11_XCB), x11_xlib (winxlib.c, which is winx11.c on
   Xlib's connection, CTIL_WINDOW_X11_XLIB), x11_raw (winxraw.c, the wire protocol of our own, CTIL_WINDOW_X11_RAW),
   x11_raw_iouring (winxraw.c + unix/uring.h, the same wire protocol on io_uring, CTIL_WINDOW_X11_RAW_IOURING) */
#if defined(CTIL_WINDOW_SDL)
#define CTIL_WIN_HOST CTIL_WIN_HOST_SDL
#elif defined(CTIL_WINDOW_X11)
#define CTIL_WIN_HOST CTIL_WIN_HOST_X11
#elif defined(CTIL_WINDOW_WIN)
#define CTIL_WIN_HOST CTIL_WIN_HOST_WIN
#elif defined(CTIL_WINDOW_ANDROID)
#define CTIL_WIN_HOST CTIL_WIN_HOST_ANDROID
#elif defined(CTIL_WINDOW_WAYLAND)
#define CTIL_WIN_HOST CTIL_WIN_HOST_WAYLAND
#elif defined(CTIL_WINDOW_LV2)
#define CTIL_WIN_HOST CTIL_WIN_HOST_LV2
#else
#define CTIL_WIN_HOST CTIL_WIN_HOST_NONE
#endif
/* 1 in a build with a window system, for the preprocessor (CTIL_WIN_HOST names an enumerator, which #if reads as 0) */
#if defined(CTIL_WINDOW_SDL) || defined(CTIL_WINDOW_X11) || defined(CTIL_WINDOW_WIN) || defined(CTIL_WINDOW_ANDROID) || \
    defined(CTIL_WINDOW_WAYLAND) || defined(CTIL_WINDOW_LV2)
#define CTIL_WIN_SYSTEM 1
#else
#define CTIL_WIN_SYSTEM 0
#endif

/* A picture in memory (the screen resolute's, a GPU host with no window of its own: XSPE_GPU=sw ...) is stored in
 * the back end's own memory in the back end's pixel order, fixed at build time: B G R X bytes (X11's 24-bit
 * TrueColor, a Win32 DIB and Wayland's wl_shm XRGB8888 on a little-endian host) or R G B A (SDL's RGBA32 texture, the none back end's, read
 * back for a shot). CTIL_WIN_PIC_BGRX says which; CTIL_WIN_PIC(c) turns the description's R-low pixel into it,
 * one shuffle at the store, no pass of its own. */
#if defined(CTIL_WINDOW_X11) || defined(CTIL_WINDOW_WIN) || defined(CTIL_WINDOW_WAYLAND) || defined(CTIL_WINDOW_LV2)
#define CTIL_WIN_PIC_BGRX 1
#define CTIL_WIN_PIC(c) (((c) & 0xFF00FF00u) | ((c) & 0xFFu) << 16 | ((c) >> 16 & 0xFFu))
#else
#define CTIL_WIN_PIC_BGRX 0
#define CTIL_WIN_PIC(c) (c)
#endif

/* The windows: CTIL_WIN_N, the machine's screens in a build with XSPE_WINDOW_MUX (cmake/kit.cmake: one window a
 * screen, each with its own slot of the state), else 1. Every per-window field is an array of CTIL_WIN_N (a structure
 * of arrays: a field of all the windows together); with 1, CTIL_WIN_I folds every index to 0 and nothing of the
 * multiplexing is left in the code. The ring is the windows' one: an event's kind carries its window (bits 8-15). */
#ifndef CTIL_WIN_N
#define CTIL_WIN_N 1
#endif
#define CTIL_WIN_I(w) (CTIL_WIN_N == 1 ? 0u : (uint32_t)(w) < CTIL_WIN_N ? (uint32_t)(w) : 0u)

/* The machine's screens (XSPE_MACHINE_SCREENS, XSPE_MACHINE_SCREEN_RECTS in its machine.cmake; cmake/window.cmake):
 * CTIL_SCREENS, and each screen's place in the machine's picture (its native layout: the DS's top screen above the
 * bottom one in 256 x 384), in every build of a machine with several, multiplexed or not. 1 and no table for the
 * rest: nothing below is compiled for them. */
#ifndef CTIL_SCREENS
#define CTIL_SCREENS 1
#endif
struct ctil_win_rect {
	uint32_t x, y, w, h;
};

/* A layout (docs/window.md, "Layout"): the screens arranged for one display, W x H unscaled, AT each screen's place
 * in it; SCALE the largest whole scale it takes on the display (0: less than 1, or the display unknown). With the
 * multiplexer the windows are placed so (when no window manager places them); without it, or where the window
 * system honours none (one framebuffer: MS-DOS VBE), one picture stitches the screens so. */
enum { CTIL_LAYOUT_NATIVE = 0, CTIL_LAYOUT_ROW = 1, CTIL_LAYOUT_COLUMN = 2 };
struct ctil_win_layout {
	uint32_t kind, w, h, scale;
	struct ctil_win_rect at[CTIL_SCREENS];
};

struct ctil_window_state {
	/* the display a window is on: its usable area, w | h << 16 (0 unknown: the native layout), the back end's */
	uint32_t display;
	/* what each window is: the back end's (through win_note) */
	uint32_t flags[CTIL_WIN_N], mode[CTIL_WIN_N], size[CTIL_WIN_N], pixels[CTIL_WIN_N], scale_q16[CTIL_WIN_N];
	uint32_t dpi[CTIL_WIN_N], refresh_mhz[CTIL_WIN_N], present[CTIL_WIN_N], resizes[CTIL_WIN_N];
	uint64_t close_ns[CTIL_WIN_N], resize_ns[CTIL_WIN_N], focus_ns[CTIL_WIN_N];
	/* the vsync stamp: the last completed show's vblank (UST, ns) and its count (MSC), where the window system says
	   them (x11_raw, x11_xcb with Present); no ring entry (one a frame) */
	uint64_t vsync_ns[CTIL_WIN_N], vsync_msc[CTIL_WIN_N];
	/* the ring: kind | window << 8, the argument, the stamp; HEAD the events noted ever */
	uint32_t head;
	uint16_t kind[CTIL_WIN_RING];
	uint32_t arg[CTIL_WIN_RING];
	uint64_t ns[CTIL_WIN_RING];
	/* what the run wants of each window: the description's and the device layer's, applied at the next pump.
	   WANT_SERIAL counts the stores, APPLIED the serial the pump last applied: one compare a pump when nothing
	   changed */
	uint32_t want[4][CTIL_WIN_N];
	uint32_t want_serial, applied;
	char title[CTIL_WIN_N][CTIL_WIN_TITLE];
	uint32_t title_n[CTIL_WIN_N], title_serial[CTIL_WIN_N], title_applied[CTIL_WIN_N];
};
extern struct ctil_window_state CTIL_N(win);

/* ---- the description's side (src/lib/window.lisp's defhosts) ---- */

static inline uint32_t CTIL_N(win_load32)(const uint32_t *p)
{
#if defined(CTIL_WINDOW_WIN)
	return __atomic_load_n(p, __ATOMIC_ACQUIRE);
#else
	return *p;
#endif
}

static inline void CTIL_N(win_store32)(uint32_t *p, uint32_t v)
{
#if defined(CTIL_WINDOW_WIN)
	__atomic_store_n(p, v, __ATOMIC_RELEASE);
#else
	*p = v;
#endif
}

/* window W's WHAT (CTIL_WIN_GET_*) */
static inline uint32_t CTIL_N(host_win_get)(uint32_t w, uint32_t what)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t i = CTIL_WIN_I(w);
	switch (what) {
	case CTIL_WIN_GET_FLAGS: return CTIL_N(win_load32)(&s->flags[i]);
	case CTIL_WIN_GET_SIZE: return s->size[i];
	case CTIL_WIN_GET_PIXELS: return s->pixels[i];
	case CTIL_WIN_GET_SCALE: return s->scale_q16[i];
	case CTIL_WIN_GET_DPI: return s->dpi[i];
	case CTIL_WIN_GET_REFRESH: return s->refresh_mhz[i];
	case CTIL_WIN_GET_MODE: return s->mode[i];
	case CTIL_WIN_GET_PRESENT: return s->present[i];
	case CTIL_WIN_GET_RESIZES: return CTIL_N(win_load32)(&s->resizes[i]);
	case CTIL_WIN_GET_HEAD: return CTIL_N(win_load32)(&s->head);
	case CTIL_WIN_GET_HOST: return CTIL_WIN_HOST;
	case CTIL_WIN_GET_WINDOWS: return CTIL_WIN_N;
	default: return 0;
	}
}

/* the stamp of window W's last close, resize or focus change (CTIL_WIN_STAMP_*), 0 for none */
static inline uint64_t CTIL_N(host_win_stamp)(uint32_t w, uint32_t what)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t i = CTIL_WIN_I(w);
	return what == CTIL_WIN_STAMP_CLOSE ? s->close_ns[i] : what == CTIL_WIN_STAMP_RESIZE ? s->resize_ns[i]
	     : what == CTIL_WIN_STAMP_FOCUS ? s->focus_ns[i] : what == CTIL_WIN_STAMP_VSYNC ? s->vsync_ns[i]
	     : what == CTIL_WIN_STAMP_MSC ? s->vsync_msc[i] : 0;
}

/* the back end's monotonic clock now, nanoseconds (its stamps') */
uint64_t CTIL_N(win_now_ns)(void);
static inline uint64_t CTIL_N(host_win_now)(void) { return CTIL_N(win_now_ns)(); }

/* the ring's event number I (counted from the first, its entry I mod CTIL_WIN_RING): its kind | window << 8 */
static inline uint32_t CTIL_N(host_win_ring_kind)(uint32_t i) { return CTIL_N(win).kind[i % CTIL_WIN_RING]; }
static inline uint32_t CTIL_N(host_win_ring_arg)(uint32_t i) { return CTIL_N(win).arg[i % CTIL_WIN_RING]; }
static inline uint64_t CTIL_N(host_win_ring_ns)(uint32_t i) { return CTIL_N(win).ns[i % CTIL_WIN_RING]; }

/* window W's WHAT (CTIL_WIN_WANT_*) is VALUE from the next pump on */
static inline void CTIL_N(host_win_want)(uint32_t w, uint32_t what, uint32_t value)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t i = CTIL_WIN_I(w);
	if (what < 4 && s->want[what][i] != value) {
		s->want[what][i] = value;
		CTIL_N(win_store32)(&s->want_serial, s->want_serial + 1);
	}
}

/* window W's title, a character a call: 0 ends it, and the next pump gives it to the window */
static inline void CTIL_N(host_win_title)(uint32_t w, uint32_t c)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t i = CTIL_WIN_I(w);
	if (c) {
		if (s->title_n[i] + 1 < CTIL_WIN_TITLE)
			s->title[i][s->title_n[i]++] = (char)c;
		return;
	}
	s->title[i][s->title_n[i]] = 0;
	s->title_n[i] = 0;
	CTIL_N(win_store32)(&s->title_serial[i], s->title_serial[i] + 1);
}

/* the window system's events now, without waiting -> the events noted (window.c, the back end) */
uint32_t CTIL_N(host_win_pump)(void);

/* a window system's event of KIND | window << 8, as a test or a script makes one (the none back end's only
   events; every back end takes them, noted at the next pump); NS 0: the pump's now */
void CTIL_N(host_win_inject)(uint32_t kind, uint32_t arg, uint64_t ns);

/* window W opened for a program (src/lib/window.lisp, HOST-WIN-OPEN: win_open below) -> 0, or -1 said; closed */
int32_t CTIL_N(host_win_open)(uint32_t w, uint32_t width, uint32_t height, uint32_t flags);
void CTIL_N(host_win_close)(uint32_t w);

/* a program's scanout buffers (src/lib/window.lisp, HOST-WIN-SCANOUT-*, over win_scanout_get and _show below):
   buffer I of window W laid out as MODIFIER asks -> its dma-buf, or -1 said; what the back end gave by WHAT
   (CTIL_WIN_SCANOUT_STRIDE ... _SIZE: its stride, offset, layout and bytes); the show -> the release fence */
enum { CTIL_WIN_SCANOUT_STRIDE, CTIL_WIN_SCANOUT_OFFSET, CTIL_WIN_SCANOUT_MODIFIER, CTIL_WIN_SCANOUT_SIZE };
int32_t CTIL_N(host_win_scanout_get)(uint32_t w, uint32_t i, uint32_t width, uint32_t height, uint32_t fourcc,
				     uint64_t modifier);
uint64_t CTIL_N(host_win_scanout_info)(uint32_t w, uint32_t i, uint32_t what);
int32_t CTIL_N(host_win_scanout_show)(uint32_t w, uint32_t i, int32_t acquire_fence_fd);
int32_t CTIL_N(host_win_scanout_release)(uint32_t w, uint32_t i);

/* ---- the back end's side ---- */

/* the transitions (window.c): the back end's events into the state, with their stamps; a change is a ring entry,
   an event that changes nothing (a ConfigureNotify of a move) none -> 1 when noted */
int CTIL_N(win_note)(uint32_t w, uint32_t kind, uint32_t arg, uint64_t ns);
/* window W's slot as a window just opened, before its first event: 0, scale 1, 96 DPI; its wants and its title
   kept (a run may say them before the window opens), the ring as it is */
void CTIL_N(win_reset)(uint32_t w);
/* the injected events (host_win_inject) noted, in order -> how many changed the state; each back end's pump
   calls it first */
uint32_t CTIL_N(win_note_injected)(void);
/* (win_now_ns, above: the back end's monotonic clock, its stamps' and the input back end's, hidb_now) */

/* the usable area of the display a window opens on, w | h << 16 (0 unknown), noted in the state's DISPLAY too; it may
 * connect to the window system, and is asked before the first window opens (its layout: win_layout_pick). The Android
 * back ends and wayland_raw (its output's current mode) keep it in the state alone */
#if defined(CTIL_WINDOW_ANDROID) || defined(CTIL_WINDOW_WAYLAND)
static inline uint32_t CTIL_N(win_display_now)(void) { return CTIL_N(win).display; }
#else
uint32_t CTIL_N(win_display)(void);
static inline uint32_t CTIL_N(win_display_now)(void) { return CTIL_N(win_display)(); }
#endif

/* the machine's screens in its picture (CTIL_SCREEN_RECTS), and the picture's size: the rectangles' bound */
extern const struct ctil_win_rect CTIL_N(win_screens)[CTIL_SCREENS];
void CTIL_N(win_native_size)(uint32_t *w, uint32_t *h);
/* the layout for a display of DW x DH (0: unknown): of the native one, a row and a column of the screens (each
 * centred across the other axis), the one with the largest whole scale on the display, the native one on a tie;
 * when none takes scale 1, the largest fraction; written to *OUT and kept as the run's (win_layout_now) */
void CTIL_N(win_layout_pick)(uint32_t dw, uint32_t dh, struct ctil_win_layout *out);
/* the layout of KIND (CTIL_LAYOUT_*) to *OUT, kept as the run's: a platform that picks its own (MS-DOS's VBE: the
 * arrangement whose smallest mode it fills most) */
void CTIL_N(win_layout_set)(uint32_t kind, struct ctil_win_layout *out);
/* the layout picked last (the native one before any) */
const struct ctil_win_layout *CTIL_N(win_layout_now)(void);
/* window W's pixel (X, Y) of its WW x WH as a place in the machine's picture, 0..65535 across it each way (the
 * description's host-pointer: the DS's touch screen is its lower half) -> 0, or -1 off every screen; the input back
 * ends' mouse as a touch panel */
int CTIL_N(win_point)(uint32_t w, uint32_t x, uint32_t y, uint32_t ww, uint32_t wh, uint32_t *nx, uint32_t *ny);
/* the layout picked, said once on stderr (a window host's build): the screens' places, for the run's log and the
 * window tests (tests/window/screens.py) */
void CTIL_N(win_layout_say)(void);
/* the size of window W for the machine's picture at WIDTH x HEIGHT (logical): with the multiplexer screen W's
 * share of it, without it the layout picked last at the picture's scale */
void CTIL_N(win_screen_size)(uint32_t w, uint32_t width, uint32_t height, uint32_t *ww, uint32_t *wh);
/* where window W (screen W of a multiplexer) of WIDTH x HEIGHT pixels goes on the display, as the layout picked
 * last places it: the arrangement at that window's scale, centred on the display (state's display); (0, 0) and
 * beside one another when the display is unknown. Back ends call it for a window no window manager places. */
void CTIL_N(win_place)(uint32_t w, uint32_t width, uint32_t height, int32_t *x, int32_t *y);

/* 1 when a display is there (a window makes sense) */
int CTIL_N(win_available)(void);
/* window W (0 .. CTIL_WIN_N - 1) of WIDTH x HEIGHT (logical), with FLAGS (CTIL_WIN_OPEN_*) -> 0, or -1 said */
int CTIL_N(win_open)(uint32_t w, uint32_t width, uint32_t height, uint32_t flags);
void CTIL_N(win_close)(uint32_t w);
/* the window system's events, without waiting; the wants applied -> the events noted */
uint32_t CTIL_N(win_pump)(void);

/* a picture in memory: the back end's memory for the next picture of WIDTH x HEIGHT, rows packed, in its pixel
   order (CTIL_WIN_PIC) -> its pixels, or NULL (too large, no memory); then shown -> 0, or -1. A back end that
   cannot show one (no window) gives NULL; the screen resolute then keeps its own */
uint32_t *CTIL_N(win_pic_begin)(uint32_t w, uint32_t width, uint32_t height);
int CTIL_N(win_pic_show)(uint32_t w, uint32_t width, uint32_t height);

/* the window's native objects for a device layer or an input back end that needs them: WHAT 1 the XCB connection,
   2 the XCB window, 3 the root window, 4 the HWND, 5 the HINSTANCE, 6 the SDL_Window -> the object, or NULL where
   the back end has none */
enum { CTIL_WIN_NATIVE_XCB = 1, CTIL_WIN_NATIVE_XCB_WINDOW = 2, CTIL_WIN_NATIVE_XCB_ROOT = 3,
       CTIL_WIN_NATIVE_HWND = 4, CTIL_WIN_NATIVE_HINSTANCE = 5, CTIL_WIN_NATIVE_SDL = 6,
       CTIL_WIN_NATIVE_ANATIVEWINDOW = 7, CTIL_WIN_NATIVE_ASURFACECONTROL = 8, CTIL_WIN_NATIVE_AINPUTQUEUE = 9,
       CTIL_WIN_NATIVE_FD = 10, CTIL_WIN_NATIVE_XLIB_DISPLAY = 11 };
void *CTIL_N(win_native)(uint32_t w, uint32_t what);

#ifdef VK_VERSION_1_0
/* the instance extensions a surface of the window needs (VK_KHR_surface and the platform's) */
const char *const *CTIL_N(win_vk_extensions)(uint32_t *count);
/* the window's surface -> 0, or -1 said */
int CTIL_N(win_vk_surface)(uint32_t w, VkInstance instance, VkSurfaceKHR *surface);
#endif

/* The other GPU hosts' hooks, declared for each back end, refused where not done (docs/window.md, "GPU hosts"):
 * a DXGI swapchain's window (dx12, XSPE_WINDOW_HOST=win), Metal's CAMetalLayer (sdl), a raw GPU's dma-buf scanned
 * out by the window system (i915) -> 0 with *OUT set, or -1 said */
int CTIL_N(win_dxgi_hwnd)(uint32_t w, void **out);
#ifdef CTIL_WINDOW_WIN
/* a DXGI swapchain on window W (win_raw): attaches/detaches IDXGISwapChain *SWAPCHAIN (takes a COM reference via
 * AddRef and Releases it on replacement, NULL detach, or win_close), records a Present with its PRESENT_COUNT
 * tagged via frame_next(), and updates frame_crtc / frame_vblank from DXGI GetFrameStatistics -> 0, or -1 refused
 * by name on stderr */
int CTIL_N(win_dxgi_swapchain)(uint32_t w, void *swapchain);
int CTIL_N(win_dxgi_presented)(uint32_t w, uint32_t present_count);
#endif
int CTIL_N(win_metal_layer)(uint32_t w, void **out);
int CTIL_N(win_dmabuf_present)(uint32_t w, int fd, uint32_t width, uint32_t height, uint32_t stride, uint32_t fourcc);

/* Scanout buffers the back end owns (x11 through DRI3 PixmapFromBuffers + Present, i915, android_kms, the
 * Android SurfaceControl): buffer I (0 .. 2) of window W, WIDTH x HEIGHT in FOURCC (DRM's), as a dma-buf, made at
 * the first call (again when the size, format or layout asked changes) -> 0 with its FD (the back end's: not closed by
 * the caller), STRIDE and OFFSET, its SIZE in bytes, or -1 said (a back end without them refuses). *MODIFIER is the
 * layout asked (DRM's: 0 linear, DRM_FORMAT_MOD_QCOM_COMPRESSED UBWC), then the one given, which the writer follows:
 * a back end that gives another says so. A GPU host renders into it (imported:
 * VK_EXT_external_memory_dma_buf) and shows it: buffer I shown once ACQUIRE_FENCE_FD (a sync file, -1 for none,
 * the back end's to close) signals -> the release fence (a sync file) of the buffer shown before it, the caller's
 * to wait on and close before writing that buffer again, or -1 (free now, or refused), or -2: buffer I is not there
 * (never taken, or gone with the window's surface, as an Android activity's goes behind another): take it again.
 * Then win_scanout_release(w, i) returns slot I's pending release fence (or -1 if already free / not deferred)
 * for the caller to wait on and close before writing buffer I again. No copy: the display
 * scans the buffer out, or the compositor samples it. */
int CTIL_N(win_scanout_get)(uint32_t w, uint32_t i, uint32_t width, uint32_t height, uint32_t fourcc, int *fd,
			    uint32_t *stride, uint32_t *offset, uint64_t *modifier, uint64_t *size);
int CTIL_N(win_scanout_show)(uint32_t w, uint32_t i, int acquire_fence_fd);
int CTIL_N(win_scanout_release)(uint32_t w, uint32_t i);

/* A GPU host's own dma-bufs shown with no WSI (x11_raw: DRI3 PixmapFromBuffers + Present; docs/window.md, "Vulkan on
 * x11_raw"): buffer I (0 .. 2) of window W imported from FD (the caller's: not closed by the back end, which sends
 * a dup) of WIDTH x HEIGHT, plane 0 at OFFSET with STRIDE, FOURCC (DRM's) and the DRM format MODIFIER -> 0, or -1
 * said; again when the buffer changes. Then shown: ACQUIRE_FENCE_FD (a sync file, the back end's to close; -1 for
 * none) waited for (a wait :on :fence where the server takes no syncobj), the buffer presented at the next vblank
 * -> 0, or -1. The buffer is the window system's until its IdleNotify: win_dmabuf_show of a buffer still held
 * waits for it (:on the server), and win_dmabuf_idle says without waiting -> 1 free, 0 held. Refused by every
 * back end but x11_raw. */
int CTIL_N(win_dmabuf_import)(uint32_t w, uint32_t i, int fd, uint32_t width, uint32_t height, uint32_t stride,
			      uint32_t offset, uint32_t fourcc, uint64_t modifier);
int CTIL_N(win_dmabuf_show)(uint32_t w, uint32_t i, int acquire_fence_fd);
int CTIL_N(win_dmabuf_idle)(uint32_t w, uint32_t i);

/* window W's last shown picture completed at UST_NS (CLOCK_MONOTONIC, ns), vblank MSC: the vsync stamp
   (window.c; no ring entry) */
void CTIL_N(win_vsync)(uint32_t w, uint64_t ust_ns, uint64_t msc);

#endif
