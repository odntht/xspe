/* path.c - the ways of a real picture's draws on the RSX: vertices and indices from both memories, constants changed between
 * two draws, blending, depth, and whose colour a flat primitive has (pathcode.lisp has the draws).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each draw goes into 128 x 128 pixels that the RSX has cleared before; the RSX copies them to main memory, and what each
 * pixel has to be is worked out here. A blended channel may be 1 away from the exact one, and the log says how far it is at
 * most. The flat primitives are asked and not judged: the log says which vertex's colour each piece has.
 */
#include "pathcode.h"
#define PICTURE_BYTES (DRAW_SIZE * DRAW_SIZE * 4 + 0x1000) /* and the vertices in main memory behind it */
#include "rsxprobe.h"
#ifdef DRAW_LIBRARY
#include DRAW_LIBRARY
#endif

#define UNTOUCHED 0xFF804000u /* what the processor leaves in the surface */

enum { RECTANGLES, HALVES, NEARER, FLAT };

static const struct {
	const char *name;
	uint32_t rule, main_memory, depth;
	const uint32_t *state;
	uint32_t state_n;
	const uint32_t *words;
	uint32_t n;
	const struct rsx_item *items;
	uint32_t items_n;
} draws[] = {
#define LISTS(k) path_state_##k, sizeof path_state_##k / 4, path_list_##k, sizeof path_list_##k / 4, path_list_##k##_items, \
		 sizeof path_list_##k##_items / sizeof path_list_##k##_items[0]
	PATH_DRAWS
};
enum { DRAWS = sizeof draws / sizeof draws[0], SURFACE_BYTES = DRAW_SIZE * DRAW_SIZE * 4 };

static uint32_t copied[DRAWS][DRAW_SIZE * DRAW_SIZE];
static uint32_t count = 0x2000;

/* the rectangle of pixel X, Y, or 4 */
static uint32_t rectangle(uint32_t x, uint32_t y)
{
	uint32_t r;
	for (r = 0; r < 4; r++)
		if (x - path_rectangles[r][0] < 32 && y - path_rectangles[r][1] < 40)
			break;
	return r;
}

static uint32_t want(uint32_t rule, uint32_t x, uint32_t y)
{
	/* pathcode.lisp's, in the order in which they lie before one another */
	static const uint32_t near[4][5] = { { 24, 24, 40, 40, 2 }, { 8, 8, 80, 80, 0 }, { 0, 64, 128, 24, 3 }, { 40, 40, 80, 80, 1 } };
	uint32_t r = rectangle(x, y), c, w = 0;
	if (rule == NEARER) {
		for (r = 0; r < 4; r++)
			if (x - near[r][0] < near[r][2] && y - near[r][1] < near[r][3])
				return path_colours[near[r][4]];
		return DRAW_GROUND;
	}
	if (r == 4)
		return DRAW_GROUND;
	if (rule == RECTANGLES)
		return path_colours[r];
	/* a half of each: the source's alpha is 0.5, so the alpha is a half of that and of the ground's */
	for (c = 0; c < 24; c += 8)
		w |= ((path_colours[r] >> c & 255) + (DRAW_GROUND >> c & 255) + 1) / 2 << c;
	return w | 191u << 24;
}

/* the list K with the places of what is in main memory written in */
static const uint32_t *list_words(uint32_t k)
{
	static uint32_t words[1024];
	const uint32_t in_main = 0x80000000u | (offset + LIST_BYTES + SURFACE_BYTES);
	uint32_t i;
	if (!draws[k].main_memory || draws[k].n > sizeof words / 4)
		return draws[k].words;
	memcpy(words, draws[k].words, draws[k].n * 4);
	for (i = 0; i < draws[k].items_n; i++) {
		uint32_t *to = words + draws[k].items[i].at + 1;
		if (!strncmp(draws[k].items[i].name, "NV4097_SET_VERTEX_DATA_ARRAY_OFFSET", 35))
			*to = *to - PATH_DATA + in_main;
		if (draws[k].main_memory == 2 && !strcmp(draws[k].items[i].name, "NV4097_SET_INDEX_ARRAY_ADDRESS"))
			*to = *to - PATH_DATA + (in_main & 0x7FFFFFFF);
	}
	return words;
}

static int64_t draw(uint32_t k)
{
	uint32_t i, words[sizeof draw_copy / 4];
	int64_t r;
	for (i = 0; i < DRAW_SIZE * DRAW_SIZE; i++)
		at_local(DRAW_SURFACE)[i] = UNTOUCHED;
	put(at_local(PATH_PROGRAM_COLOUR), path_program_colour, sizeof path_program_colour / 4);
	put(at_local(PATH_PROGRAM_CONSTANTS), path_program_constants, sizeof path_program_constants / 4);
	put(at_local(PATH_PROGRAM_HALF), path_program_half, sizeof path_program_half / 4);
	put(at_local(PATH_DATA), path_data, sizeof path_data / 4);
	put((volatile uint32_t *)(uintptr_t)(list + LIST_BYTES + SURFACE_BYTES), path_data, sizeof path_data / 4);
	__asm__ __volatile__("sync" : : : "memory");
	memcpy(words, draw_copy, sizeof words);
	words[DRAW_COPY_TO] = offset + LIST_BYTES;
	/* (each list is a line of the log before it is tried) */
#ifdef DRAW_LIBRARY
	lv2_puts("path: TRYING THE LIBRARY'S FIRST STATE\n");
	if ((r = run(library_state, sizeof library_state / 4, ++count)) != 0)
		return r;
#endif
	lv2_puts("path: TRYING THE STATE\n");
	if ((r = run(draws[k].state, draws[k].state_n, ++count)) != 0)
		return r;
	lv2_puts("path: TRYING THE CLEAR\n");
	r = draws[k].depth ? run(draw_clear_all, sizeof draw_clear_all / 4, ++count) : run(draw_clear, sizeof draw_clear / 4, ++count);
	if (r != 0)
		return r;
	lv2_puts("path: TRYING THE DRAW\n");
	if ((r = run(list_words(k), draws[k].n, ++count)) != 0)
		return r;
	lv2_puts("path: TRYING THE COPY\n");
	if ((r = run(words, sizeof words / 4, ++count)) != 0)
		return r;
	memcpy(copied[k], (const void *)(uintptr_t)(list + LIST_BYTES), SURFACE_BYTES);
	return 0;
}

static uint32_t wrong(uint32_t k)
{
	const uint32_t slack = draws[k].rule == HALVES;
	uint32_t x, y, c, n = 0, most = 0, hash = 0x811C9DC5u;
	for (y = 0; y < DRAW_SIZE; y++)
		for (x = 0; x < DRAW_SIZE; x++) {
			const uint32_t p = copied[k][y * DRAW_SIZE + x], w = want(draws[k].rule, x, y);
			uint32_t far = 0;
			hash = (hash ^ p) * 0x01000193u;
			for (c = 0; c < 32; c += 8) {
				const int32_t d = (int32_t)(p >> c & 255) - (int32_t)(w >> c & 255);
				far = (uint32_t)(d < 0 ? -d : d) > far ? (uint32_t)(d < 0 ? -d : d) : far;
			}
			most = far > most ? far : most;
			if (far <= slack || n++)
				continue;
			lv2_puts("path: OTHER, FIRST AT ");
			CTIL_N(host_write_udec)(x);
			lv2_putc(' ');
			CTIL_N(host_write_udec)(y);
			lv2_puts(": ");
			CTIL_N(host_write_hex)(p, 8);
			lv2_puts(", RIGHT IS ");
			CTIL_N(host_write_hex)(w, 8);
			lv2_putc('\n');
		}
	lv2_puts("path: hash ");
	CTIL_N(host_write_hex)(hash, 8);
	lv2_puts(", at most ");
	CTIL_N(host_write_udec)(most);
	lv2_puts(" away; the middle of each rectangle:");
	for (c = 0; c < 4; c++) {
		lv2_putc(' ');
		CTIL_N(host_write_hex)(copied[k][(path_rectangles[c][1] + 20) * DRAW_SIZE + path_rectangles[c][0] + 16], 8);
	}
	lv2_putc('\n');
	return n;
}

/* whose colour each piece of draw K's primitive has, the vertices counted from 1; 0: it is not drawn there */
static void flat_told(uint32_t k)
{
	uint32_t f, i;
	for (f = 0; f < sizeof path_flat / sizeof path_flat[0]; f++) {
		if (path_flat[f].draw != k)
			continue;
		lv2_puts("path: ");
		lv2_puts(draws[k].name);
		lv2_puts(": VERTEX");
		for (i = 0; i < path_flat[f].n; i++) {
			const uint32_t p = copied[k][path_flat[f].at[i][1] * DRAW_SIZE + path_flat[f].at[i][0]];
			const uint32_t v = p == DRAW_GROUND ? 0 : ((p >> 16 & 255) + 8) / 16;
			lv2_putc(' ');
			CTIL_N(host_write_udec)(v);
			note(i ? " " : ": ", v, "");
		}
		lv2_puts(" (");
		CTIL_N(host_write_hex)(copied[k][path_flat[f].at[0][1] * DRAW_SIZE + path_flat[f].at[0][0]], 8);
		lv2_puts(")\n");
	}
}

/* the pictures side by side, five in a row, half as large */
static void show_pictures(void)
{
	uint32_t x, y;
	if (!screen)
		return;
	CTIL_N(host_scr_begin)(W, H);
	for (y = 0; y < H; y++)
		for (x = 0; x < W; x++) {
			const uint32_t cell = 64, k = y / cell * 5 + x / cell, sx = x % cell * 2, sy = y % cell * 2;
			const uint32_t p = k < DRAWS && sx < 122 && sy < 122 ? copied[k][sy * DRAW_SIZE + sx] : 0;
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
	probe_begin("THE WAYS OF A REAL PICTURE'S DRAWS");
	CHECK(local != 0, local);
	r = local ? tried("A LIST OF ITS OWN, THE COUNTER ALONE", 0, 0) : WRONG;
	for (k = 0; r == 0 && k < DRAWS; k++) {
		uint32_t n;
		step(draws[k].name);
		r = draw(k);
		n = r || draws[k].rule == FLAT ? 0 : wrong(k);
		if (n)
			note(" ", n, " PIXELS ARE OTHER");
		if (r == 0)
			flat_told(k);
		done(r ? r : n);
		bad += n != 0;
	}
	if (r)
		give_back();
	else
		show_pictures();
	CHECK(r == 0 && bad == 0, bad);
	probe_end();
	check_end("path");
}
