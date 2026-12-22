/* show.c - a test picture for a kit's screen and pads on a PS3: the machine of a kit of its own (kit_main), linked
 * with tools/ctil/resolute/lv2 and the window's files.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * 320 x 240: a bar of eight colours, a pixel at each corner of the picture, the count of the pictures shown, a light
 * for each of a pad's sixteen buttons, and a box. The box crosses the picture by itself until a pad is touched, then
 * follows the left stick and the arrows of any pad, in the colour of the last of its four buttons pressed. It ends
 * when the XMB ends it, or after SHOW_PICTURES pictures (0: never).
 */
#include "check.h"
#include "../../tools/ctil/resolute/hid/hid.h"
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

static struct {
	int32_t x, y;
	uint32_t colour, touched, buttons;
} box = { 0, 108, RGB(255, 128, 0), 0, 0 };

/* the pads of all players together: the box's move and colour, the buttons' lights */
static void move(uint32_t picture)
{
	static const uint32_t colours[4] = { RGB(0, 200, 120), RGB(230, 40, 40), RGB(60, 120, 255), RGB(240, 120, 200) };
	int32_t dx = 0, dy = 0;
	uint32_t k, i, b = 0;
	for (k = 0; k < CTIL_HID_SLOTS; k++) {
		int32_t lx, ly;
		b |= (uint32_t)CTIL_N(host_hid_sample)(k);
		lx = CTIL_N(host_hid_axis)(k, 0);
		ly = CTIL_N(host_hid_axis)(k, 1);
		/* a stick at rest is not quite at its centre */
		if (lx * lx + ly * ly > 8192 * 8192) {
			dx += lx / 5461;
			dy += ly / 5461;
		}
	}
	dx += (b & CTIL_HID_RIGHT ? 3 : 0) - (b & CTIL_HID_LEFT ? 3 : 0);
	dy += (b & CTIL_HID_DOWN ? 3 : 0) - (b & CTIL_HID_UP ? 3 : 0);
	for (i = 0; i < 4; i++)
		if (b & CTIL_HID_NORTH << i)
			box.colour = colours[i];
	if ((b || dx || dy) && !box.touched) {
		box.touched = 1;
		lv2_puts("show: a pad is touched, the box is its\n");
	}
	box.buttons = b;
	if (!box.touched) /* a crossing each (W - BOX) / 2 pictures, there and back */
		dx = picture / ((W - BOX) / 2) & 1 ? -2 : 2;
	box.x += dx;
	box.y += dy;
	box.x = box.x < 0 ? 0 : box.x > W - BOX ? W - BOX : box.x;
	box.y = box.y < 48 ? 48 : box.y > H - 40 - BOX ? H - 40 - BOX : box.y;
}

static void draw(uint32_t picture)
{
	static const uint32_t bar[8] = { RGB(255, 255, 255), RGB(255, 255, 0), RGB(0, 255, 255), RGB(0, 255, 0),
					 RGB(255, 0, 255), RGB(255, 0, 0), RGB(0, 0, 255), RGB(0, 0, 0) };
	uint32_t i, n = picture;
	fill(0, 0, W, H, RGB(32, 32, 48));
	for (i = 0; i < 8; i++)
		fill(i * (W / 8), 0, W / 8, 48, bar[i]);
	for (i = 0; i < 6; i++, n /= 10)
		digit(W - 24 - i * 16, H - 32, n % 10);
	for (i = 0; i < 16; i++)
		fill(8 + i * 12, H - 26, 8, 8, box.buttons >> i & 1 ? RGB(255, 230, 80) : RGB(64, 64, 80));
	fill((uint32_t)box.x, (uint32_t)box.y, BOX, BOX, box.colour);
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
		if (CTIL_N(host_scr_poll)()) {
			lv2_puts("show: the XMB ends the program\n");
			break;
		}
		CTIL_N(host_scr_begin)(W, H);
		move(picture);
		draw(++picture);
		r = CTIL_N(host_scr_show)(W, H);
		CHECK(r == 0, picture);
	}
	CTIL_N(host_scr_close)();
	lv2_puts("show: pictures ");
	CTIL_N(host_write_udec)(picture);
	lv2_putc('\n');
	check_end("show");
}
