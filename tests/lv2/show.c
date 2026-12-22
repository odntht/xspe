/* show.c - a test picture for a kit's window, pad and sound on a PS3: the back ends of the lv2 resolute, no kit.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * 320 x 240: a bar of eight colours, a box that crosses the picture by itself, a pixel at each corner of the picture
 * and the count of the pictures shown, in decimal digits. It ends when the XMB ends it, or after SHOW_PICTURES
 * pictures (0: never). Its log goes to LV2's TTY.
 */
#include <stdarg.h>
#include <stdio.h>

#include "../../tools/ctil/resolute/window/window.h"
#include "lv2sc.h"

#ifndef SHOW_PICTURES
#define SHOW_PICTURES 0
#endif

enum { W = 320, H = 240, BOX = 24 };

/* ---- what a kit's platform gives the back ends ---- */

static uint64_t timebase_hz;

uint64_t CTIL_N(host_real_usec)(void)
{
	uint64_t t;
	__asm__ __volatile__("mftb %0" : "=r"(t));
	return t / (timebase_hz / 1000000u);
}

static void say(const char *s)
{
	uint32_t n = 0, done = 0;
	while (s[n])
		n++;
	LV2_SC(sys_tty_write, 0, lv2_ptr(s), n, lv2_ptr(&done));
}

/* window.c's one message is of scanout buffers, which this program does not ask for */
FILE *const stderr;
int fprintf(FILE *f, const char *format, ...)
{
	(void)f;
	say(format);
	return 0;
}

/* ---- the picture: a pixel is R in the low byte, stored in the window's order ---- */

#define RGB(r, g, b) (0xFF000000u | (uint32_t)(b) << 16 | (uint32_t)(g) << 8 | (uint32_t)(r))

static void fill(uint32_t *p, uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t rgba)
{
	uint32_t i, j, c = CTIL_WIN_PIC(rgba);
	for (j = y; j < y + h && j < H; j++)
		for (i = x; i < x + w && i < W; i++)
			p[j * W + i] = c;
}

/* digit D at X, Y: 3 x 5 cells of 4 pixels, a cell a bit from the top left */
static void digit(uint32_t *p, uint32_t x, uint32_t y, uint32_t d)
{
	static const uint16_t cells[10] = { 075557, 026227, 071747, 071717, 055711, 074717, 074757, 071111, 075757, 075717 };
	uint32_t i;
	for (i = 0; i < 15; i++)
		if (cells[d] >> (14 - i) & 1)
			fill(p, x + i % 3 * 4, y + i / 3 * 4, 4, 4, RGB(255, 255, 255));
}

static void draw(uint32_t *p, uint32_t picture, uint32_t bx, uint32_t by)
{
	static const uint32_t bar[8] = { RGB(255, 255, 255), RGB(255, 255, 0), RGB(0, 255, 255), RGB(0, 255, 0),
					 RGB(255, 0, 255), RGB(255, 0, 0), RGB(0, 0, 255), RGB(0, 0, 0) };
	uint32_t i, n = picture;
	fill(p, 0, 0, W, H, RGB(32, 32, 48));
	for (i = 0; i < 8; i++)
		fill(p, i * (W / 8), 0, W / 8, 48, bar[i]);
	for (i = 0; i < 6; i++, n /= 10)
		digit(p, W - 24 - i * 16, H - 32, n % 10);
	fill(p, bx, by, BOX, BOX, RGB(255, 128, 0));
	fill(p, 0, 0, 1, 1, RGB(255, 0, 0));
	fill(p, W - 1, 0, 1, 1, RGB(0, 255, 0));
	fill(p, 0, H - 1, 1, 1, RGB(0, 0, 255));
	fill(p, W - 1, H - 1, 1, 1, RGB(255, 255, 0));
}

int main(void)
{
	uint32_t picture = 0;
	timebase_hz = (uint64_t)LV2_SC(sys_time_get_timebase_frequency, 0);
	say("show: start\n");
	if (CTIL_N(win_open)(0, W, H, CTIL_WIN_OPEN_PICTURE) != 0) {
		say("show: no window\n");
		return 1;
	}
	while (SHOW_PICTURES == 0 || picture < SHOW_PICTURES) {
		uint32_t *p, x = picture * 2 % (2 * (W - BOX));
		CTIL_N(win_pump)();
		if (CTIL_N(host_win_get)(0, CTIL_WIN_GET_FLAGS) & CTIL_WIN_CLOSE) {
			say("show: the XMB ends the program\n");
			break;
		}
		if (!(p = CTIL_N(win_pic_begin)(0, W, H))) {
			say("show: no memory for a picture\n");
			return 1;
		}
		draw(p, ++picture, x < W - BOX ? x : 2 * (W - BOX) - x, 108);
		if (CTIL_N(win_pic_show)(0, W, H) != 0) {
			say("show: a picture was not shown\n");
			return 1;
		}
	}
	CTIL_N(win_close)(0);
	say("show: end\n");
	return 0;
}
