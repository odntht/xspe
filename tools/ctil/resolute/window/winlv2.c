/* winlv2.c - the window back end of a PS3 (XSPE_WINDOW_HOST=lv2_gcm; docs/window.md, docs/ps3-host.md): the video
 * output as window 0, full screen.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The output's mode is asked of and set by the system software (cellSysutil's cellVideoOut functions): 720p where
 * the display takes it, else 480p, else 576p, else the mode it is in. Two display buffers of that size are in the
 * RSX's memory. A picture is stored in main memory, since the processor reads the RSX's memory very slowly, and
 * its show scales it into the buffer that is not on the screen, by the largest whole number that fits (a picture
 * larger than the mode is fitted in its aspect), centred on black, and flips to that buffer at the vertical blank.
 *
 * lv2_gcm brings the RSX up with the firmware's cellGcmSys, in the order that Amberlith's PS3 screen has on a console
 * [PSL1GHT]: the driver over 1 MiB of main memory, the video mode, the flip mode, the display buffers. A flip is a
 * command in the RSX's command buffer.
 *
 * The command ISA (docs/hostisa.md): issue = the flip (no wait); poll = cellGcmGetFlipStatus; wait = the show, for
 * the flip before it, its one blocking point.
 *
 * The XMB talks through cellSysutil's callback, which cellSysutilCheckCallback calls in the pump, on this thread:
 * the end of the program is a CLOSE event, the XMB's menu a FOCUS one. The menu is drawn over the flips, so the run
 * goes on under it.
 */
#include "window.h"

#include "winfit.h"
#include "../lv2/lv2prx.h"

/* cellSysutil's video output (the structures: src/sys/ps3/lv2/vidout.lisp; the numbers [PSL1GHT]) */
LV2_PRX(int32_t, cellVideoOutGetState, uint32_t output, uint32_t device, uint32_t state);
LV2_PRX(int32_t, cellVideoOutGetResolution, uint32_t id, uint32_t resolution);
LV2_PRX(int32_t, cellVideoOutGetResolutionAvailability, uint32_t output, uint32_t id, uint32_t aspect, uint32_t option);
LV2_PRX(int32_t, cellVideoOutConfigure, uint32_t output, uint32_t configuration, uint32_t option, uint32_t wait);
LV2_PRX(int32_t, cellSysutilRegisterCallback, uint32_t slot, uint32_t function, uint32_t data);
LV2_PRX(int32_t, cellSysutilUnregisterCallback, uint32_t slot);
LV2_PRX(int32_t, cellSysutilCheckCallback, void);
/* cellGcmSys */
LV2_PRX(int32_t, _cellGcmInitBody, uint32_t context, uint32_t command_bytes, uint32_t io_bytes, uint32_t io);
LV2_PRX(void, cellGcmGetConfiguration, uint32_t configuration);
LV2_PRX(uint32_t, cellGcmGetControlRegister, void);
LV2_PRX(int32_t, cellGcmAddressToOffset, uint32_t address, uint32_t offset);
LV2_PRX(void, cellGcmSetFlipMode, uint32_t mode);
LV2_PRX(int32_t, cellGcmSetDisplayBuffer, uint32_t id, uint32_t offset, uint32_t pitch, uint32_t w, uint32_t h);
LV2_PRX(int32_t, cellGcmSetFlip, uint32_t context, uint32_t id);
LV2_PRX(void, cellGcmSetWaitFlip, uint32_t context);
LV2_PRX(uint32_t, cellGcmGetFlipStatus, void);
LV2_PRX(void, cellGcmResetFlipStatus, void);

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
struct lw_gcm_context {
	uint32_t begin, end, current, callback;
};
struct lw_gcm_configuration {
	uint32_t local, io, local_bytes, io_bytes, memory_hz, core_hz;
};
struct lw_gcm_control {
	uint32_t put, get, ref;
};

enum {
	LW_BUFFERS = 2,
	LW_RES_720 = 2, LW_RES_480 = 4, LW_RES_576 = 5,
	LW_ASPECT_AUTO = 0,
	LW_OUTPUT_ON = 0,               /* cellVideoOut's state of an output that shows a picture; 2: on its way */
	LW_FORMAT_XRGB = 0,             /* a pixel's word is 0x00RRGGBB: CTIL_WIN_PIC's */
	LW_FLIP_VSYNC = 2,
	LW_FLIP_DONE = 0,
	LW_COMMAND_BYTES = 0x10000,     /* the RSX's command buffer: a flip a picture is all it carries */
	LW_IO_BYTES = 0x100000,         /* the main memory it is in, mapped for the RSX by the MiB */
	LW_LOCAL_ALIGN = 0x10000,
	LW_PAGE_1M = 0x400, LW_PAGE_64K = 0x200,       /* sys_memory_allocate's page sizes */
	LW_WAIT_US = 200, LW_WAITS = 5000,             /* a flip or a mode is waited for a second at most */
	/* the XMB's events */
	LW_XMB_EXIT = 0x0101, LW_XMB_MENU_OPEN = 0x0131, LW_XMB_MENU_CLOSE = 0x0132
};

static struct {
	uint32_t opened, asked;         /* ASKED: the mode is known (or that there is none: WIDTH 0) */
	uint32_t resolution, width, height, pitch, refresh_mhz;
	uint32_t context, control;      /* cellGcmSys's context and control registers */
	uint32_t *buffer[LW_BUFFERS];
	uint32_t next, flipping, late_said;
	uint32_t *picture;              /* main memory: PICTURE_CAP pixels */
	uint32_t picture_cap;
	uint32_t shown_width, shown_height;     /* the picture's size in each buffer's black: 0 before the first */
	uint32_t clear;                 /* the buffers still to blacken, a bit each */
	uint32_t *line;                 /* a row of the display, scaled */
} lw;

/* a line of the log: WHAT, then the values with a %x (32 bits, hexadecimal) or a %u (decimal) */
static void lw_say(const char *what, uint32_t a, uint32_t b)
{
	char line[192];
	uint32_t n = 0, value[2] = { a, b }, k = 0, done = 0;
	while (*what && n < sizeof line - 12) {
		if (what[0] == '%' && (what[1] == 'x' || what[1] == 'u')) {
			uint32_t v = value[k++ & 1], base = what[1] == 'x' ? 16 : 10, d = 0;
			char digit[10];
			do
				digit[d++] = "0123456789abcdef"[v % base];
			while ((v /= base) != 0);
			while (d)
				line[n++] = digit[--d];
			what += 2;
		} else
			line[n++] = *what++;
	}
	line[n++] = '\n';
	LV2_SC(sys_tty_write, 0, lv2_ptr(line), n, lv2_ptr(&done));
}

static int lw_fail(const char *what, int32_t answer)
{
	lw_say(what, (uint32_t)answer, 0);
	return -1;
}

uint64_t CTIL_N(host_real_usec)(void);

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
	int32_t r;
	if (lw.asked)
		return lw.width ? 0 : -1;
	lw.asked = 1;
	if ((r = cellVideoOutGetState(0, 0, lv2_ptr(&state))) != 0)
		return lw_fail("window: cellVideoOutGetState answered 0x%x", r);
	lw.resolution = state.mode.resolution;
	for (k = 0; k < sizeof wanted; k++)
		if (cellVideoOutGetResolutionAvailability(0, wanted[k], LW_ASPECT_AUTO, 0) == 1) {
			lw.resolution = wanted[k];
			break;
		}
	if ((r = cellVideoOutGetResolution(lw.resolution, lv2_ptr(&size))) != 0) {
		lw_say("window: cellVideoOutGetResolution of mode %u answered 0x%x", lw.resolution, (uint32_t)r);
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
	int32_t r = cellVideoOutConfigure(0, lv2_ptr(&c), 0, 0);
	if (r != 0)
		return lw_fail("window: cellVideoOutConfigure answered 0x%x", r);
	for (k = 0; k < LW_WAITS; k++) {
		if ((r = cellVideoOutGetState(0, 0, lv2_ptr(&state))) != 0)
			return lw_fail("window: cellVideoOutGetState answered 0x%x after the configuration", r);
		if (state.state == LW_OUTPUT_ON) {
			lw.refresh_mhz = lw_refresh(state.mode.refresh);
			return 0;
		}
		LV2_SC(sys_timer_usleep, LW_WAIT_US);
	}
	return lw_fail("window: the video output is not on a second after its configuration: its state is %u", state.state);
}

/* ---- the RSX, by cellGcmSys ---- */

/* N bytes of main memory in pages of PAGE -> its address, or 0 said */
static uint32_t lw_memory(uint32_t n, uint32_t page)
{
	uint32_t at = 0;
	int64_t r = LV2_SC(sys_memory_allocate, n, page, lv2_ptr(&at));
	if (r != 0) {
		lw_say("window: sys_memory_allocate of %u bytes answered 0x%x", n, (uint32_t)r);
		return 0;
	}
	return at;
}

/* the driver up, before the mode is set -> the RSX's memory, *BYTES of it, or 0 said */
static uint32_t lw_rsx_open(uint32_t *bytes)
{
	struct lw_gcm_configuration c = { 0 };
	uint32_t io = lw_memory(LW_IO_BYTES, LW_PAGE_1M);
	int32_t r;
	if (!io)
		return 0;
	if ((r = _cellGcmInitBody(lv2_ptr(&lw.context), LW_COMMAND_BYTES, LW_IO_BYTES, io)) != 0) {
		lw_fail("window: cellGcmInit answered 0x%x", r);
		return 0;
	}
	lw.control = cellGcmGetControlRegister();
	cellGcmGetConfiguration(lv2_ptr(&c));
	*bytes = c.local_bytes;
	return c.local;
}

/* display buffer K at OFFSET in the RSX's memory -> 0, or -1 said */
static int lw_rsx_buffer(uint32_t k, uint32_t offset)
{
	int32_t r = cellGcmSetDisplayBuffer(k, offset, lw.pitch, lw.width, lw.height);
	return r == 0 ? 0 : lw_fail("window: cellGcmSetDisplayBuffer answered 0x%x", r);
}

/* the flip to buffer K at the next vertical blank -> 0, or -1 said */
static int lw_rsx_flip(uint32_t k)
{
	const volatile struct lw_gcm_context *context = (const volatile struct lw_gcm_context *)(uintptr_t)lw.context;
	volatile struct lw_gcm_control *control = (volatile struct lw_gcm_control *)(uintptr_t)lw.control;
	uint32_t offset = 0;
	int32_t r;
	cellGcmResetFlipStatus();
	if ((r = cellGcmSetFlip(lw.context, k)) < 0)
		return lw_fail("window: cellGcmSetFlip answered 0x%x", r);
	/* the commands are in memory before the RSX is told of them */
	__asm__ __volatile__("sync" : : : "memory");
	if ((r = cellGcmAddressToOffset(context->current, lv2_ptr(&offset))) != 0)
		return lw_fail("window: cellGcmAddressToOffset of the command buffer answered 0x%x", r);
	control->put = offset;
	/* what comes after it in the command buffer waits for the flip */
	cellGcmSetWaitFlip(lw.context);
	return 0;
}

/* 1 once the flip asked last is done */
static int lw_rsx_flipped(void)
{
	return cellGcmGetFlipStatus() == LW_FLIP_DONE;
}

/* ---- the XMB ---- */

__attribute__((used)) static void lw_xmb(uint64_t status, uint64_t param, uint64_t data)
{
	uint64_t ns = CTIL_N(win_now_ns)();
	(void)param, (void)data;
	if (status == LW_XMB_EXIT)
		CTIL_N(win_note)(0, CTIL_WIN_EV_CLOSE, 0, ns);
	else if (status == LW_XMB_MENU_OPEN || status == LW_XMB_MENU_CLOSE)
		CTIL_N(win_note)(0, CTIL_WIN_EV_FOCUS, status == LW_XMB_MENU_CLOSE, ns);
}
LV2_OPD(lw_xmb_opd, lw_xmb);

/* ---- the window ---- */

int CTIL_N(win_open)(uint32_t w, uint32_t width, uint32_t height, uint32_t flags)
{
	uint32_t local, local_bytes = 0, k, bytes;
	uint64_t ns;
	int32_t r;
	(void)width, (void)height, (void)flags;
	if (CTIL_WIN_I(w) != 0)
		return lw_fail("window: the display is one window, not window %u", (int32_t)w);
	if (lw.opened)
		return 0;
	if (lw_mode() != 0 || !(local = lw_rsx_open(&local_bytes)) || lw_configure() != 0)
		return -1;
	cellGcmSetFlipMode(LW_FLIP_VSYNC);
	bytes = (lw.pitch * lw.height + LW_LOCAL_ALIGN - 1) & ~(uint32_t)(LW_LOCAL_ALIGN - 1);
	if (local_bytes < bytes * LW_BUFFERS) {
		lw_say("window: the display buffers take %u bytes of the RSX's memory, and it has %u", bytes * LW_BUFFERS,
		       local_bytes);
		return -1;
	}
	for (k = 0; k < LW_BUFFERS; k++) {
		lw.buffer[k] = (uint32_t *)(uintptr_t)(local + k * bytes);
		if (lw_rsx_buffer(k, k * bytes) != 0)
			return -1;
	}
	if (!(lw.line = (uint32_t *)(uintptr_t)lw_memory(LW_LOCAL_ALIGN, LW_PAGE_64K)))
		return -1;
	if ((r = cellSysutilRegisterCallback(0, lv2_ptr(&lw_xmb_opd), 0)) != 0)
		return lw_fail("window: cellSysutilRegisterCallback answered 0x%x: the XMB could not end the program", r);
	ns = CTIL_N(win_now_ns)();
	CTIL_N(win_reset)(0);
	CTIL_N(win_note)(0, CTIL_WIN_EV_RESIZE, lw.width | lw.height << 16, ns);
	CTIL_N(win_note)(0, CTIL_WIN_EV_REFRESH, lw.refresh_mhz, ns);
	CTIL_N(win_note)(0, CTIL_WIN_EV_MODE, CTIL_WIN_FULLSCREEN, ns);
	CTIL_N(win_note)(0, CTIL_WIN_EV_FOCUS, 1, ns);
	CTIL_N(win_store32)(&CTIL_N(win).flags[0], CTIL_N(win).flags[0] | CTIL_WIN_OPEN);
	lw_say("window: the video output is %ux%u", lw.width, lw.height);
	lw.opened = 1;
	return 0;
}

/* the flip asked last waited for, a second at most */
static void lw_wait(void)
{
	uint32_t k;
	if (!lw.flipping)
		return;
	for (k = 0; k < LW_WAITS && !lw_rsx_flipped(); k++)
		LV2_SC(sys_timer_usleep, LW_WAIT_US);
	if (k == LW_WAITS && !lw.late_said) {
		lw.late_said = 1;
		lw_say("window: a flip was not done after a second: the next picture is drawn over a buffer that may be shown",
		       0, 0);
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
	cellSysutilUnregisterCallback(0);
	lw.opened = 0;
}

uint32_t CTIL_N(win_pump)(void)
{
	struct ctil_window_state *s = &CTIL_N(win);
	uint32_t head = s->head;
	CTIL_N(win_note_injected)();
	if (lw.opened)
		cellSysutilCheckCallback();
	return s->head - head;
}

uint32_t *CTIL_N(win_pic_begin)(uint32_t w, uint32_t width, uint32_t height)
{
	uint64_t n = (uint64_t)width * height;
	(void)w;
	if (!lw.opened || n == 0 || n > 0x400000)
		return 0;
	if (n > lw.picture_cap) {
		/* the memory before stays: a shot may still read the picture shown last. Doubled, so its sum is bounded */
		uint32_t cap = lw.picture_cap ? lw.picture_cap : 0x10000, at;
		while (cap < n)
			cap *= 2;
		if (!(at = lw_memory(cap * 4, LW_PAGE_64K)))
			return 0;
		lw.picture = (uint32_t *)(uintptr_t)at;
		lw.picture_cap = cap;
	}
	return lw.picture;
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

/* the picture into buffer K */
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
	/* whole rows of the display are stored, so the rows above and below the picture alone need black */
	for (x = 0; x < lw.width; x++)
		line[x] = 0;
	if (lw.clear & 1u << k) {
		for (y = 0; y < lw.height; y++)
			if (y - r[1] >= r[3])
				lw_store(lw.buffer[k] + (uint64_t)y * lw.width, line, lw.width);
		lw.clear &= ~(1u << k);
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
	if (lw_rsx_flip(k) != 0)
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
	return lw_fail("window: LV2 has no dma-bufs: the display's buffers are the back end's own", 0);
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
