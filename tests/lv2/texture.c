/* texture.c - kills and texture samples by the RSX itself: their programs are grv's, by the RSX's back end (texturecode.lisp
 * has the draws and their order).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each draw covers a surface of 64 x 64 pixels that the RSX has cleared before; the RSX copies it to main memory, and
 * what each pixel has to be is worked out here from the texture that the processor wrote. Between two texels the chip's own
 * steps are not known: a channel may be 2 away from the exact mean, and how far it is at most is in the log. One row of
 * each picture and a hash of all are in the log too, and the pictures are shown side by side at the end.
 */
#include "texturecode.h"
#define PICTURE_BYTES (DRAW_SIZE * DRAW_SIZE * 4)
#include "rsxprobe.h"
#ifdef DRAW_LIBRARY
#include DRAW_LIBRARY
#endif

#ifndef DRAW_FIRST
#define DRAW_FIRST 0 /* the draws before it are left out: a console that stood still at one is asked for the others */
#endif
#define UNTOUCHED 0xFF804000u /* what the processor leaves in the surface */

enum { LEFT_HALF_KILLED, TEXEL, MIRRORED, ALPHA_KILLED, SECOND_LEVEL, BETWEEN };

static const struct {
	const char *name;
	uint32_t rule, at; /* what is right, and where the fragment program goes */
	const uint32_t *words[3]; /* it, the state, the triangle */
	uint32_t n[3];
} draws[] = {
#define WORDS(k) { texture_fragment_##k, texture_state_##k, texture_triangle_##k }, \
		 { sizeof texture_fragment_##k / 4, sizeof texture_state_##k / 4, sizeof texture_triangle_##k / 4 }
	TEXTURE_DRAWS
};
enum { DRAWS = sizeof draws / sizeof draws[0] };

static uint32_t copied[DRAWS][DRAW_SIZE * DRAW_SIZE]; /* each surface, as the RSX gave it to main memory */

/* texel X, Y of the texture: each has a colour of its own, and every second one the alpha 0 */
static uint32_t texel(uint32_t x, uint32_t y)
{
	return ((x + y) & 1 ? 0 : 0xFF000000u) | (30 + 32 * x) << 16 | (20 + 32 * y) << 8 | (10 + 32 * (x ^ y));
}

/* and of its second level, 4 x 4 */
static uint32_t second(uint32_t x, uint32_t y)
{
	return 0xFF000000u | (200 - 48 * x) << 16 | (40 + 48 * y) << 8 | 255;
}

/* the mean of four texels at pixel X, Y, channel C: the pixel's centre is a whole number of 16ths of a texel away */
static uint32_t mean(uint32_t x, uint32_t y, uint32_t c)
{
	const int32_t sx = 2 * (int32_t)x - 7, sy = 2 * (int32_t)y - 7; /* in 16ths, from the first texel's centre */
	const int32_t x0 = sx >> 4, y0 = sy >> 4, fx = sx & 15, fy = sy & 15;
	uint32_t i, sum = 128;
	for (i = 0; i < 4; i++) {
		int32_t tx = x0 + (int32_t)(i & 1), ty = y0 + (int32_t)(i >> 1);
		tx = tx < 0 ? 0 : tx > 7 ? 7 : tx;
		ty = ty < 0 ? 0 : ty > 7 ? 7 : ty;
		sum += (texel((uint32_t)tx, (uint32_t)ty) >> c & 255) * (uint32_t)((i & 1 ? fx : 16 - fx) * (i >> 1 ? fy : 16 - fy));
	}
	return sum >> 8;
}

static uint32_t want(uint32_t rule, uint32_t x, uint32_t y)
{
	const uint32_t t = texel(x / 8, y / 8);
	switch (rule) {
	case LEFT_HALF_KILLED:
		return x < DRAW_SIZE / 2 ? DRAW_GROUND : DRAW_COLOUR;
	case MIRRORED:
		return texel(7 - x / 8, y / 8);
	case ALPHA_KILLED:
		return t >> 24 ? t : DRAW_GROUND;
	case SECOND_LEVEL:
		return second(x / 16, y / 16);
	case BETWEEN:
		return mean(x, y, 24) << 24 | mean(x, y, 16) << 16 | mean(x, y, 8) << 8 | mean(x, y, 0);
	default:
		return t;
	}
}

/* the texture into the RSX's memory, both ways */
static void write_texture(void)
{
	uint32_t x, y, b;
	for (y = 0; y < 8; y++)
		for (x = 0; x < 8; x++) {
			uint32_t at = 0;
			for (b = 0; b < 3; b++)
				at |= (x >> b & 1) << (2 * b) | (y >> b & 1) << (2 * b + 1);
			at_local(TEXTURE_ROWS)[y * (TEXTURE_PITCH / 4) + x] = texel(x, y);
			at_local(TEXTURE_MORTON)[at] = texel(x, y);
			if (x < 4 && y < 4)
				at_local(TEXTURE_ROWS)[(8 + y) * (TEXTURE_PITCH / 4) + x] = second(x, y);
		}
}

static int64_t draw(uint32_t k)
{
	static uint32_t count = 0x2000;
	uint32_t i, words[sizeof draw_copy / 4];
	int64_t r;
	for (i = 0; i < DRAW_SIZE * DRAW_SIZE; i++)
		at_local(DRAW_SURFACE)[i] = UNTOUCHED;
	put(at_local(draws[k].at), draws[k].words[0], draws[k].n[0]);
	__asm__ __volatile__("sync" : : : "memory");
	memcpy(words, draw_copy, sizeof words);
	words[DRAW_COPY_TO] = offset + LIST_BYTES;
	/* (each list is a line of the log before it is tried) */
#ifdef DRAW_LIBRARY
	lv2_puts("texture: TRYING THE LIBRARY'S FIRST STATE\n");
	if ((r = run(library_state, sizeof library_state / 4, ++count)) != 0)
		return r;
#endif
	lv2_puts("texture: TRYING THE STATE\n");
	if ((r = run(draws[k].words[1], draws[k].n[1], ++count)) != 0)
		return r;
	lv2_puts("texture: TRYING THE CLEAR\n");
	if ((r = run(draw_clear, sizeof draw_clear / 4, ++count)) != 0)
		return r;
	lv2_puts("texture: TRYING THE DRAW\n");
	if ((r = run(draws[k].words[2], draws[k].n[2], ++count)) != 0)
		return r;
	lv2_puts("texture: TRYING THE COPY\n");
	if ((r = run(words, sizeof words / 4, ++count)) != 0)
		return r;
	memcpy(copied[k], (const void *)(uintptr_t)(list + LIST_BYTES), sizeof copied[k]);
	return 0;
}

/* picture K against what is right -> how many pixels are not */
static uint32_t wrong(uint32_t k)
{
	const uint32_t rule = draws[k].rule, slack = rule == BETWEEN ? 2 : 0;
	uint32_t x, y, c, n = 0, most = 0, hash = 0x811C9DC5u;
	for (y = 0; y < DRAW_SIZE; y++)
		for (x = 0; x < DRAW_SIZE; x++) {
			const uint32_t p = copied[k][y * DRAW_SIZE + x], w = want(rule, x, y);
			uint32_t far = 0;
			hash = (hash ^ p) * 0x01000193u;
			for (c = 0; c < 32; c += 8) {
				const int32_t d = (int32_t)(p >> c & 255) - (int32_t)(w >> c & 255);
				const uint32_t away = (uint32_t)(d < 0 ? -d : d);
				far = away > far ? away : far;
			}
			most = far > most ? far : most;
			if (far <= slack)
				continue;
			if (!n++) {
				lv2_puts("texture: OTHER, FIRST AT ");
				CTIL_N(host_write_udec)(x);
				lv2_putc(' ');
				CTIL_N(host_write_udec)(y);
				lv2_puts(", RIGHT IS ");
				CTIL_N(host_write_hex)(w, 8);
				lv2_putc('\n');
			}
		}
	lv2_puts("texture: hash ");
	CTIL_N(host_write_hex)(hash, 8);
	lv2_puts(", at most ");
	CTIL_N(host_write_udec)(most);
	lv2_puts(" away; row 20:");
	for (x = 0; x < DRAW_SIZE; x++) {
		lv2_puts(x % 8 ? " " : "\ntexture: ");
		CTIL_N(host_write_hex)(copied[k][20 * DRAW_SIZE + x], 8);
	}
	lv2_putc('\n');
	return n;
}

/* the pictures side by side, four in a row */
static void show_pictures(void)
{
	uint32_t x, y;
	if (!screen)
		return;
	CTIL_N(host_scr_begin)(W, H);
	for (y = 0; y < H; y++)
		for (x = 0; x < W; x++) {
			const uint32_t cell = DRAW_SIZE + 12, cx = x / cell, cy = y / cell, sx = x % cell, sy = y % cell;
			const uint32_t k = cy * 4 + cx, p = cx < 4 && k < DRAWS && sx < DRAW_SIZE && sy < DRAW_SIZE ? copied[k][sy * DRAW_SIZE + sx] : 0;
			CTIL_N(host_scr_put)(y * W + x, RGB(p >> 16 & 255, p >> 8 & 255, p & 255));
		}
	CTIL_N(host_scr_show)(W, H);
	LV2_SC(sys_timer_usleep, SURFACE_MS * 1000ull);
}

void CTIL_N(main)(void)
{
	uint32_t k, bad = 0;
	uint64_t id = 0;
	int64_t r = lv2_thread_start(&id, limit, 0, 500, 0x4000, "limit");
	CHECK(r == 0, r);
	probe_begin("KILLS AND TEXTURES BY THE RSX");
	CHECK(local != 0, local);
	r = local ? tried("A LIST OF ITS OWN, THE COUNTER ALONE", 0, 0) : WRONG;
	if (r == 0)
		write_texture();
	for (k = DRAW_FIRST; r == 0 && k < DRAWS; k++) {
		uint32_t n;
		step(draws[k].name);
		r = draw(k);
		n = r ? 0 : wrong(k);
		if (n)
			note(" ", n, " PIXELS ARE OTHER");
		done(r ? r : n);
		bad += n != 0;
	}
	if (r)
		give_back();
	else
		show_pictures();
	CHECK(r == 0 && bad == 0, bad);
	probe_end();
	check_end("texture");
}
