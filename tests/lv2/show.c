/* show.c - a test picture for a kit's screen on a PS3: the machine of a kit of its own (kit_main), linked with
 * tools/ctil/resolute/lv2 and the window's files.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * 320 x 240: a bar of eight colours, a box that crosses the picture by itself, a pixel at each corner of the picture
 * and the count of the pictures shown, in decimal digits. It ends when the XMB ends it, or after SHOW_PICTURES
 * pictures (0: never).
 */
#include "check.h"
#include "../../tools/ctil/resolute/screen/screen.h"

#ifndef SHOW_PICTURES
#define SHOW_PICTURES 0
#endif

enum { W = 320, H = 240, BOX = 24 };

/* a pixel as the presenter gives one: R in the low byte */
#define RGB(r, g, b) (0xFF000000u | (uint32_t)(b) << 16 | (uint32_t)(g) << 8 | (uint32_t)(r))

static void fill(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t rgba)
{
	uint32_t i, j;
	for (j = y; j < y + h && j < H; j++)
		for (i = x; i < x + w && i < W; i++)
			CTIL_N(host_scr_put)(j * W + i, rgba);
}

/* digit D at X, Y: 3 x 5 cells of 4 pixels, a cell a bit from the top left */
static void digit(uint32_t x, uint32_t y, uint32_t d)
{
	static const uint16_t cells[10] = { 075557, 026227, 071747, 071717, 055711, 074717, 074757, 071111, 075757, 075717 };
	uint32_t i;
	for (i = 0; i < 15; i++)
		if (cells[d] >> (14 - i) & 1)
			fill(x + i % 3 * 4, y + i / 3 * 4, 4, 4, RGB(255, 255, 255));
}

static void draw(uint32_t picture, uint32_t bx, uint32_t by)
{
	static const uint32_t bar[8] = { RGB(255, 255, 255), RGB(255, 255, 0), RGB(0, 255, 255), RGB(0, 255, 0),
					 RGB(255, 0, 255), RGB(255, 0, 0), RGB(0, 0, 255), RGB(0, 0, 0) };
	uint32_t i, n = picture;
	fill(0, 0, W, H, RGB(32, 32, 48));
	for (i = 0; i < 8; i++)
		fill(i * (W / 8), 0, W / 8, 48, bar[i]);
	for (i = 0; i < 6; i++, n /= 10)
		digit(W - 24 - i * 16, H - 32, n % 10);
	fill(bx, by, BOX, BOX, RGB(255, 128, 0));
	fill(0, 0, 1, 1, RGB(255, 0, 0));
	fill(W - 1, 0, 1, 1, RGB(0, 255, 0));
	fill(0, H - 1, 1, 1, RGB(0, 0, 255));
	fill(W - 1, H - 1, 1, 1, RGB(255, 255, 0));
}

void CTIL_N(main)(void)
{
	uint32_t picture = 0;
	int32_t r = CTIL_N(host_scr_open)(W, H, 1);
	CHECK(r == 0, r);
	while (r == 0 && (SHOW_PICTURES == 0 || picture < SHOW_PICTURES)) {
		uint32_t x = picture * 2 % (2 * (W - BOX));
		if (CTIL_N(host_scr_poll)()) {
			lv2_puts("show: the XMB ends the program\n");
			break;
		}
		CTIL_N(host_scr_begin)(W, H);
		draw(++picture, x < W - BOX ? x : 2 * (W - BOX) - x, 108);
		r = CTIL_N(host_scr_show)(W, H);
		CHECK(r == 0, picture);
	}
	CTIL_N(host_scr_close)();
	lv2_puts("show: pictures ");
	CTIL_N(host_write_udec)(picture);
	lv2_putc('\n');
	check_end("show");
}
