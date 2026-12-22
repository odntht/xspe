/* winlv2.c - the window back end of a PS3 (XSPE_WINDOW_HOST=lv2_rsx; docs/window.md, docs/ps3-host.md): the
 * video output as window 0, full screen.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The output's mode is asked of and set by the system software (cellSysutil's cellVideoOut functions): 720p where
 * the display takes it, else 480p, else 576p, else the mode it is in. Two display buffers of that size are in the
 * RSX's memory. A picture is stored in main memory, since the processor reads the RSX's memory very slowly, and
 * its show scales it into the buffer that is not on the screen, by the largest whole number that fits (a picture
 * larger than the mode is fitted in its aspect), centred on black, and flips to that buffer at the vertical blank.
 *
 * The RSX is brought up, given its buffers and asked for a flip and for the scaling by lv2rsx.c (winlv2.h). All the
 * rest is here.
 *
 * The command ISA (docs/hostisa.md): issue = the flip (no wait); poll = lv2win_flipped; wait = the show, for the flip
 * before it, its one blocking point.
 *
 * The XMB talks through cellSysutil's callback, which cellSysutilCheckCallback calls in the pump, on this thread:
 * the end of the program is a CLOSE event, the XMB's menu a FOCUS one. The menu is drawn over the flips, so the run
 * goes on under it.
 */
#include "../lv2/lv2.h"
#include "../lv2/lv2prx.h"
#include "winfit.h"
#include "winlv2.h"

/* cellSysutil's video output (the structures: src/sys/ps3/lv2/vidout.lisp; the numbers [PSL1GHT]) */
LV2_PRX(int32_t, cellVideoOutGetState, uint32_t output, uint32_t device, uint32_t state);
LV2_PRX(int32_t, cellVideoOutGetResolution, uint32_t id, uint32_t resolution);
LV2_PRX(int32_t, cellVideoOutGetResolutionAvailability, uint32_t output, uint32_t id, uint32_t aspect, uint32_t option);
LV2_PRX(int32_t, cellVideoOutConfigure, uint32_t output, uint32_t configuration, uint32_t option, uint32_t wait);
LV2_PRX(int32_t, cellSysutilRegisterCallback, uint32_t slot, uint32_t function, uint32_t data);
LV2_PRX(int32_t, cellSysutilUnregisterCallback, uint32_t slot);
LV2_PRX(int32_t, cellSysutilCheckCallback, void);

struct lw_mode {
	uint8_t resolution, scan, conversion, aspect, reserved[2];
	uint16_t refresh;
};
struct lw_state {
	uint8_t state, colour, reserved[6];
	struct lw_mode mode;
};
struct lw_resolution {
	uint16_t width, height;
};
struct lw_configuration {
	uint8_t resolution, format, aspect, reserved[9];
	uint32_t pitch;
};

enum {
	LW_BUFFERS = 2,
	LW_RES_720 = 2, LW_RES_480 = 4, LW_RES_576 = 5,
	LW_ASPECT_AUTO = 0,
	LW_OUTPUT_ON = 0,               /* cellVideoOut's state of an output that shows a picture; 2: on its way */
	LW_FORMAT_XRGB = 0,             /* a pixel's word is 0x00RRGGBB: CTIL_WIN_PIC's */
	LW_LOCAL_ALIGN = 0x10000,
	LW_WAIT_US = 200, LW_WAITS = 5000,             /* a flip or a mode is waited for a second at most */
	/* the XMB's events */
	LW_XMB_EXIT = 0x0101, LW_XMB_MENU_OPEN = 0x0131, LW_XMB_MENU_CLOSE = 0x0132
};

static struct {
	uint32_t opened, asked;         /* ASKED: the mode is known (or that there is none: WIDTH 0) */
	uint32_t resolution, width, height, pitch, refresh_mhz;
	uint32_t *buffer[LW_BUFFERS];
	uint32_t next, flipping, late_said;
	uint32_t *picture;              /* main memory: PICTURE_CAP pixels, with RSX as many for each display buffer */
	uint32_t picture_cap;
	uint32_t rsx;                   /* 1: the RSX reads the picture and scales it (lv2win_scale), 0: the processor does */
	uint32_t shown_width, shown_height;     /* the picture's size in each buffer's black: 0 before the first */
	uint32_t clear;                 /* the buffers still to blacken, a bit each */
	uint32_t *line, line_bytes;     /* a row of the display, scaled */
} lw;

/* a line of the log: A, the number X, B, the number Y, C */
static void lw_say(const char *a, uint32_t x, const char *b, uint32_t y, const char *c)
{
	lv2_puts(a);
	CTIL_N(host_write_udec)(x);
	lv2_puts(b);
	CTIL_N(host_write_udec)(y);
	lv2_puts(c);
	lv2_putc('\n');
}

/* N bytes for the back end's own use -> their memory, or NULL said */
static uint32_t *lw_memory(uint32_t n)
{
	int64_t r = 0;
	uint32_t *p = lv2_alloc(n, &r);
	if (!p)
		lv2_answer("lv2_alloc", 0, "the memory of a picture", 0, r);
	return p;
}

uint64_t CTIL_N(win_now_ns)(void)
{
	return CTIL_N(host_real_usec)() * 1000u;
}

/* ---- the output's mode ---- */

/* the mode the output will have, asked once -> 0, or -1 said */
static int lw_mode(void)
{
	static const uint8_t wanted[3] = { LW_RES_720, LW_RES_480, LW_RES_576 };
	struct lw_state state = { 0 };
	struct lw_resolution size = { 0 };
	uint32_t k;
	if (lw.asked)
		return lw.width ? 0 : -1;
	lw.asked = 1;
	if (LV2_PRX_CALL("the video output's mode", cellVideoOutGetState, 0, 0, lv2_ptr(&state)) != 0)
		return -1;
	lw.resolution = state.mode.resolution;
	for (k = 0; k < sizeof wanted; k++)
		if (cellVideoOutGetResolutionAvailability(0, wanted[k], LW_ASPECT_AUTO, 0) == 1) {
			lw.resolution = wanted[k];
			break;
		}
	if (LV2_PRX_CALL("a mode's size", cellVideoOutGetResolution, lw.resolution, lv2_ptr(&size)) != 0) {
		lw_say("window: the resolution asked for is ", lw.resolution, ", the output's own ", state.mode.resolution, "");
		return -1;
	}
	lw.width = size.width;
	lw.height = size.height;
	lw.pitch = lw.width * 4;
	return 0;
}

uint32_t CTIL_N(win_display)(void)
{
	if (lw_mode() == 0)
		CTIL_N(win).display = lw.width | lw.height << 16;
	return CTIL_N(win).display;
}

int CTIL_N(win_available)(void)
{
	return lw_mode() == 0;
}

/* the refresh rate the output has, in mHz, from the state's bits ([PSL1GHT]: 59.94, 50, 60 and 30 Hz) */
static uint32_t lw_refresh(uint32_t bits)
{
	return bits & 1 ? 59940 : bits & 2 ? 50000 : bits & 4 ? 60000 : bits & 8 ? 30000 : 0;
}

/* the output in the mode, its buffers' rows PITCH apart, waited for -> 0, or -1 said */
static int lw_configure(void)
{
	struct lw_configuration c = { .resolution = (uint8_t)lw.resolution, .format = LW_FORMAT_XRGB,
				      .aspect = LW_ASPECT_AUTO, .pitch = lw.pitch };
	struct lw_state state = { 0 };
	uint32_t k;
	if (LV2_PRX_CALL("the video output's mode", cellVideoOutConfigure, 0, lv2_ptr(&c), 0, 0) != 0)
		return -1;
	for (k = 0; k < LW_WAITS; k++) {
		if (LV2_PRX_CALL("the video output after its mode", cellVideoOutGetState, 0, 0, lv2_ptr(&state)) != 0)
			return -1;
		if (state.state == LW_OUTPUT_ON) {
			lw.refresh_mhz = lw_refresh(state.mode.refresh);
			return 0;
		}
		LV2_SC(sys_timer_usleep, LW_WAIT_US);
	}
	lw_say("window: the video output is not on a second after its configuration: its state is ", state.state,
	       ", awaited ", LW_OUTPUT_ON, "");
	return -1;
}

/* ---- the XMB ---- */

__attribute__((used)) static void lw_xmb(uint64_t status, uint64_t param, uint64_t data)
{
	uint64_t ns = CTIL_N(win_now_ns)();
	(void)param, (void)data;
	if (status == LW_XMB_EXIT) {
		lv2_stop = LV2_STOP_SYSTEM;
		CTIL_N(win_note)(0, CTIL_WIN_EV_CLOSE, 0, ns);
	}
	else if (status == LW_XMB_MENU_OPEN || status == LW_XMB_MENU_CLOSE)
		CTIL_N(win_note)(0, CTIL_WIN_EV_FOCUS, status == LW_XMB_MENU_CLOSE, ns);
}
LV2_OPD(lw_xmb_opd, lw_xmb);

/* ---- the window ---- */

/* before another program starts (lv2.c) */
static void close_window(void)
{
	if (lw.opened)
		lv2_step("closes the window");
	CTIL_N(win_close)(0);
}

int CTIL_N(win_open)(uint32_t w, uint32_t width, uint32_t height, uint32_t flags)
{
	/* the RSX stays with the process when the window closes: one opened again goes on with it */
	static uint32_t local, local_bytes;
	uint32_t k, bytes;
	uint64_t ns;
	(void)width, (void)height, (void)flags;
	if (w != 0) {
		lw_say("window: window ", w, " asked for, and the display is window ", 0, " alone");
		return -1;
	}
	if (lw.opened)
		return 0;
	if (lw_mode() != 0 || (!local && !(local = lv2win_open(&local_bytes))) || lw_configure() != 0 || lv2win_vsync() != 0)
		return -1;
	bytes = (lw.pitch * lw.height + LW_LOCAL_ALIGN - 1) & ~(uint32_t)(LW_LOCAL_ALIGN - 1);
	if (local_bytes < bytes * LW_BUFFERS) {
		lw_say("window: the display buffers take ", bytes * LW_BUFFERS, " bytes of the RSX's memory, and it has ",
		       local_bytes, "");
		return -1;
	}
	for (k = 0; k < LW_BUFFERS; k++) {
		lw.buffer[k] = (uint32_t *)(uintptr_t)(local + k * bytes);
		if (lv2win_buffer(k, k * bytes, lw.pitch, lw.width, lw.height) != 0)
			return -1;
	}
	if (lw.pitch > lw.line_bytes) { /* the first opening, or one in a wider mode */
		if (!(lw.line = lw_memory(lw.pitch)))
			return -1;
		lw.line_bytes = lw.pitch;
	}
	if (LV2_PRX_CALL("the XMB's end of the program", cellSysutilRegisterCallback, 0, lv2_ptr(&lw_xmb_opd), 0) != 0)
		return -1;
	ns = CTIL_N(win_now_ns)();
	CTIL_N(win_reset)(0);
	CTIL_N(win_note)(0, CTIL_WIN_EV_RESIZE, lw.width | lw.height << 16, ns);
	CTIL_N(win_note)(0, CTIL_WIN_EV_REFRESH, lw.refresh_mhz, ns);
	CTIL_N(win_note)(0, CTIL_WIN_EV_MODE, CTIL_WIN_FULLSCREEN, ns);
	CTIL_N(win_note)(0, CTIL_WIN_EV_FOCUS, 1, ns);
	CTIL_N(win_store32)(&CTIL_N(win).flags[0], CTIL_N(win).flags[0] | CTIL_WIN_OPEN);
	lw_say("window: the video output is ", lw.width, "x", lw.height, "");
	lw.opened = 1;
	lv2_closer(close_window);
	return 0;
}

/* the flip asked last waited for, a second at most */
static void lw_wait(void)
{
	uint32_t k;
	if (!lw.flipping)
		return;
	for (k = 0; k < LW_WAITS && !lv2win_flipped(); k++)
		LV2_SC(sys_timer_usleep, LW_WAIT_US);
	if (k == LW_WAITS && !lw.late_said) {
		lw.late_said = 1;
		lv2_puts("window: a flip was not done after a second: the next picture is drawn over a buffer that may be "
			 "shown\n");
	}
	lw.flipping = 0;
}

void CTIL_N(win_close)(uint32_t w)
{
	(void)w;
	if (!lw.opened)
		return;
	/* the RSX's memory and the driver's go with the process: LV2 takes them back */
	lw_wait();
	LV2_PRX_CALL("the XMB", cellSysutilUnregisterCallback, 0);
	lw.opened = 0;
}

uint32_t CTIL_N(win_pump)(void)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t head = s->head;
	CTIL_N(win_note_injected)();
	if (lw.opened)
		LV2_PRX_CALL("the XMB's events", cellSysutilCheckCallback);
	return s->head - head;
}

/* the picture for the next flip. The RSX may still read the one of the last flip, which is the other buffer's */
static uint32_t *lw_picture(void)
{
	return lw.picture + (lw.rsx ? lw.next * lw.picture_cap : 0);
}

uint32_t *CTIL_N(win_pic_begin)(uint32_t w, uint32_t width, uint32_t height)
{
	uint64_t n = (uint64_t)width * height;
	(void)w;
	if (!lw.opened || n == 0 || n > 0x400000)
		return 0;
	if (n > lw.picture_cap) {
		/* the memory before stays: a shot may still read the picture shown last. Doubled, so its sum is bounded */
		uint32_t cap = lw.picture_cap ? lw.picture_cap : 0x10000, *p;
		while (cap < n)
			cap *= 2;
		p = (uint32_t *)(uintptr_t)lv2win_picture(cap * 4 * LW_BUFFERS);
		lw.rsx = p != 0;
		if (!p && !(p = lw_memory(cap * 4)))
			return 0;
		lw.picture = p;
		lw.picture_cap = cap;
	}
	return lw_picture();
}

/* N pixels (an even number) at TO in the RSX's memory, two a store: volatile, so that no memcpy or memset is made
 * of it, whose dcbz that memory does not take */
static void lw_store(uint32_t *to, const uint32_t *from, uint32_t n)
{
	volatile uint64_t *d = (volatile uint64_t *)(uintptr_t)to;
	uint32_t i;
	for (i = 0; i < n / 2; i++)
		d[i] = (uint64_t)from[2 * i] << 32 | from[2 * i + 1];
}

/* the picture into buffer K, by the RSX with the flip or by the processor now */
static void lw_draw(uint32_t k, uint32_t width, uint32_t height)
{
	uint32_t r[4], x, y, from = ~0u, scale = lw.width / width < lw.height / height ? lw.width / width : lw.height / height;
	uint32_t *line = lw.line;
	if (scale) {
		r[2] = width * scale;
		r[3] = height * scale;
		r[0] = (lw.width - r[2]) / 2;
		r[1] = (lw.height - r[3]) / 2;
	} else
		win_fit_rect(lw.width, lw.height, width, height, r);
	/* the processor stores whole rows of the display, so only those above and below the picture need black */
	for (x = 0; x < lw.width; x++)
		line[x] = 0;
	if (lw.clear & 1u << k) {
		for (y = 0; y < lw.height; y++)
			if (lw.rsx || y - r[1] >= r[3])
				lw_store(lw.buffer[k] + (uint64_t)y * lw.width, line, lw.width);
		lw.clear &= ~(1u << k);
	}
	if (lw.rsx) {
		lv2win_scale((uint32_t)(uintptr_t)lw_picture(), width, height, r);
		return;
	}
	for (y = 0; y < r[3]; y++) {
		uint32_t row = (uint32_t)((uint64_t)y * height / r[3]);
		if (row != from) {
			const uint32_t *p = lw.picture + (uint64_t)row * width;
			uint32_t at = 0, rest = 0;
			for (x = 0; x < r[2]; x++) {
				line[r[0] + x] = p[at];
				for (rest += width; rest >= r[2]; rest -= r[2])
					at++;
			}
			from = row;
		}
		lw_store(lw.buffer[k] + (uint64_t)(r[1] + y) * lw.width, line, lw.width);
	}
}

int CTIL_N(win_pic_show)(uint32_t w, uint32_t width, uint32_t height)
{
	uint32_t k = lw.next;
	(void)w;
	if (!lw.opened || !lw.picture || width == 0 || height == 0 || (uint64_t)width * height > lw.picture_cap)
		return -1;
	if (width != lw.shown_width || height != lw.shown_height) {
		lw.shown_width = width;
		lw.shown_height = height;
		lw.clear = (1u << LW_BUFFERS) - 1;
	}
	lw_wait();
	lw_draw(k, width, height);
	__asm__ __volatile__("sync" : : : "memory");
	if (lv2win_flip(k) != 0)
		return -1;
	lw.flipping = 1;
	lw.next = (k + 1) % LW_BUFFERS;
	return 0;
}

/* ---- what this display has not ---- */

void *CTIL_N(win_native)(uint32_t w, uint32_t what)
{
	(void)w, (void)what;
	return 0;
}

int CTIL_N(win_dxgi_hwnd)(uint32_t w, void **out)
{
	(void)w, (void)out;
	return -1;
}

int CTIL_N(win_metal_layer)(uint32_t w, void **out)
{
	(void)w, (void)out;
	return -1;
}

static int lw_no_dmabuf(void)
{
	lv2_puts("window: LV2 has no dma-bufs: the display's buffers are the back end's own\n");
	return -1;
}

int CTIL_N(win_dmabuf_present)(uint32_t w, int fd, uint32_t width, uint32_t height, uint32_t stride, uint32_t fourcc)
{
	(void)w, (void)fd, (void)width, (void)height, (void)stride, (void)fourcc;
	return lw_no_dmabuf();
}

int CTIL_N(win_scanout_get)(uint32_t w, uint32_t i, uint32_t width, uint32_t height, uint32_t fourcc, int *fd,
			    uint32_t *stride, uint32_t *offset, uint64_t *modifier, uint64_t *size)
{
	(void)w, (void)i, (void)width, (void)height, (void)fourcc, (void)fd, (void)stride, (void)offset;
	(void)modifier, (void)size;
	return lw_no_dmabuf();
}

int CTIL_N(win_scanout_show)(uint32_t w, uint32_t i, int acquire_fence_fd)
{
	(void)w, (void)i, (void)acquire_fence_fd;
	return lw_no_dmabuf();
}

int CTIL_N(win_scanout_release)(uint32_t w, uint32_t i)
{
	(void)w, (void)i;
	return -1;
}

int CTIL_N(win_dmabuf_import)(uint32_t w, uint32_t i, int fd, uint32_t width, uint32_t height, uint32_t stride,
			      uint32_t offset, uint32_t fourcc, uint64_t modifier)
{
	(void)w, (void)i, (void)fd, (void)width, (void)height, (void)stride, (void)offset, (void)fourcc, (void)modifier;
	return lw_no_dmabuf();
}

int CTIL_N(win_dmabuf_show)(uint32_t w, uint32_t i, int acquire_fence_fd)
{
	(void)w, (void)i, (void)acquire_fence_fd;
	return lw_no_dmabuf();
}

int CTIL_N(win_dmabuf_idle)(uint32_t w, uint32_t i)
{
	(void)w, (void)i;
	return 1;
}
