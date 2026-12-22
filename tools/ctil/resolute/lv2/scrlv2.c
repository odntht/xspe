/* scrlv2.c - the screen resolute on a PS3 (../screen/screen.h): the software presenter's pictures in the window.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * In place of screen.c, which keeps pictures of its own and writes PPMs with stdio. Here the pixels go straight to the
 * window's memory (window/winlv2.c, win_pic_begin), and its show scales them onto the display. A machine of several
 * screens has them in its native layout.
 *
 * Not done: a shot (host_scr_dump refuses). With no window (--headless, XSPE_WINDOW_HOST=none) the pixels go nowhere.
 */
#include "lv2.h"
#include "lv2core.h"
#include "../screen/screen.h"

struct ctil_screen CTIL_N(scr);

static int opened, window;

int32_t CTIL_N(host_scr_open)(uint32_t width, uint32_t height, uint32_t mode)
{
	if (opened)
		return 0;
	if (mode != 2) {
		if (CTIL_N(win_open)(0, width, height, CTIL_WIN_OPEN_PICTURE) != 0)
			return -2;
		window = 1;
	}
	opened = 1;
	return 0;
}

void CTIL_N(host_scr_begin)(uint32_t width, uint32_t height)
{
	struct ctil_screen *s = &CTIL_N(scr);
	s->pix = window ? CTIL_N(win_pic_begin)(0, width, height) : 0;
	s->cap = s->pix ? width * height : 0;
	s->bgrx = CTIL_WIN_PIC_BGRX;
}

/* past the picture that was begun, or none was: nowhere */
void CTIL_N(scr_put_far)(uint32_t i, uint32_t rgba)
{
	(void)i, (void)rgba;
}

int32_t CTIL_N(host_scr_show)(uint32_t width, uint32_t height)
{
	if (!opened)
		return -1;
	return window ? CTIL_N(win_pic_show)(0, width, height) : 0;
}

uint64_t CTIL_N(host_scr_pix)(uint32_t n)
{
	const struct ctil_screen *s = &CTIL_N(scr);
	return s->pix && n != 0 && n <= s->cap ? (uint64_t)(uintptr_t)s->pix : 0;
}

uint32_t CTIL_N(host_scr_bgrx)(void) { return CTIL_WIN_PIC_BGRX; }

/* no display buffer of guest memory is shown in place: the caller shows it as a picture */
#ifndef CTIL_HOST_BODY_HOST_SCR_GUEST
int32_t CTIL_N(host_scr_guest)(uint32_t ea, uint32_t width, uint32_t height, uint32_t pitch, uint32_t fourcc,
			       uint32_t buf)
{
	(void)ea, (void)width, (void)height, (void)pitch, (void)fourcc, (void)buf;
	return 0;
}
#endif

#ifndef CTIL_HOST_BODY_HOST_SCR_GUEST_HELD
int32_t CTIL_N(host_scr_guest_held)(uint32_t buf)
{
	(void)buf;
	return 0;
}
#endif

uint32_t CTIL_N(host_scr_has_window)(void) { return (uint32_t)window; }

int32_t CTIL_N(host_scr_poll)(void)
{
	CTIL_N(win_pump)();
	return (CTIL_N(host_win_get)(0, CTIL_WIN_GET_FLAGS) & CTIL_WIN_CLOSE) != 0;
}

void CTIL_N(host_scr_title)(uint32_t c) { CTIL_N(host_win_title)(0, c); }

int32_t CTIL_N(host_scr_dump)(const char *path)
{
	char pbuf[1024];
	lv2_puts("screen: no shot is written on this host: ");
	lv2_puts(ctil_kit_str(path, pbuf, sizeof pbuf));
	lv2_putc('\n');
	return -1;
}

void CTIL_N(host_scr_close)(void)
{
	if (window)
		CTIL_N(win_close)(0);
	opened = window = 0;
}
