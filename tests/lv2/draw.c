/* draw.c - two triangles drawn by the RSX itself, of one colour and of three: their programs are grv's, by the RSX's back
 * end (drawcode.lisp).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The commands go to the RSX between two flips of the window's (rsxprobe.h). They draw into 128 x 128 pixels of the
 * RSX's own memory, which the RSX has cleared before; then it copies them to main memory, and the processor counts them
 * there: a pixel whose centre is inside the three edges has the fragment program's colour, every other one the ground's.
 * A hash of the pixels and one row of them are in the log, so that two runs can be compared without a picture. Each step is
 * a line of the log before it is tried (probe.h), and none waits longer than WAIT_MS: a chip that hangs leaves its command
 * pointers there.
 */
#include "drawcode.h"
#define PICTURE_BYTES (DRAW_SIZE * DRAW_SIZE * 4)
#include "rsxprobe.h"
#ifdef DRAW_LIBRARY
#include DRAW_LIBRARY
#endif

#define UNTOUCHED 0xFF804000u /* what the processor leaves in the surface: neither the ground nor a colour of a triangle */
static uint32_t copied[DRAW_SIZE * DRAW_SIZE]; /* the surface, as the RSX gave it to main memory */

/* twice the area, signed, of the corner C, the next one, and the centre of pixel X, Y, in quarters of a pixel */
static int32_t side(uint32_t c, int32_t x, int32_t y)
{
	const int32_t *a = draw_corners[c], *b = draw_corners[(c + 1) % 3];
	return (b[0] - a[0]) * (4 * y + 2 - a[1]) - (b[1] - a[1]) * (4 * x + 2 - a[0]);
}

static void line_hex(uint32_t x)
{
	CTIL_N(host_write_hex)(x, 8);
	lv2_putc(' ');
}

/* the pixels, whose colour is COLOUR inside, or any but the ground's when that is 0 */
static void count_pixels(uint32_t colour)
{
	uint32_t x, y, inside = 0, missing = 0, outside = 0, other = 0, first = 0, had = 0, hash = 0x811C9DC5u;
	for (y = 0; y < DRAW_SIZE; y++)
		for (x = 0; x < DRAW_SIZE; x++) {
			const uint32_t p = copied[y * DRAW_SIZE + x];
			const int in = side(0, x, y) > 0 && side(1, x, y) > 0 && side(2, x, y) > 0;
			const int wrong = in ? p == DRAW_GROUND || (colour && p != colour) : p != DRAW_GROUND;
			hash = (hash ^ p) * 0x01000193u;
			inside += in;
			missing += in && p == DRAW_GROUND;
			outside += !in && wrong;
			other += in && p != DRAW_GROUND && wrong;
			if (wrong && !had) {
				had = 1;
				first = y * DRAW_SIZE + x;
			}
		}
	lv2_puts("draw: hash ");
	line_hex(hash);
	lv2_puts("row 64:");
	for (x = 0; x < DRAW_SIZE; x++) {
		lv2_puts(x % 8 ? " " : "\ndraw: ");
		CTIL_N(host_write_hex)(copied[64 * DRAW_SIZE + x], 8);
	}
	lv2_putc('\n');
	step("THE PIXELS");
	note(" ", inside, " INSIDE");
	done(0);
	step("NONE OF THEM IS MISSING");
	done(missing);
	step("NONE OUTSIDE IS DRAWN");
	done(outside);
	if (colour) {
		step("EACH HAS ITS COLOUR");
		done(other);
	}
	if (had) {
		step("THE FIRST WRONG ONE");
		note(" X ", first % DRAW_SIZE, "");
		note(" Y ", first / DRAW_SIZE, "");
		done(copied[first]);
	}
	CHECK(missing + outside + other == 0, missing + outside + other);
}

/* the surface as it is, twice as large, for the eye */
static void show_surface(void)
{
	uint32_t x, y;
	if (!screen)
		return;
	CTIL_N(host_scr_begin)(W, H);
	for (y = 0; y < H; y++)
		for (x = 0; x < W; x++) {
			const uint32_t sx = x - (W - DRAW_SIZE) / 2, sy = y - (H - DRAW_SIZE) / 2;
			const uint32_t p = sx < DRAW_SIZE && sy < DRAW_SIZE ? copied[sy * DRAW_SIZE + sx] : 0;
			CTIL_N(host_scr_put)(y * W + x, RGB(p >> 16 & 255, p >> 8 & 255, p & 255));
		}
	CTIL_N(host_scr_show)(W, H);
	LV2_SC(sys_timer_usleep, SURFACE_MS * 1000ull);
}

static const struct {
	const char *state, *draw;
	uint32_t at, colour;
	const uint32_t *words[3]; /* the fragment program, the state, the triangle */
	uint32_t n[3];
	const struct rsx_item *items[3];
	uint32_t items_n[3];
} draws[] = {
#define COUNT(a) (sizeof a / sizeof a[0])
#define WORDS(k) { draw_fragment_##k, draw_state_##k, draw_triangle_##k }, \
		 { COUNT(draw_fragment_##k), COUNT(draw_state_##k), COUNT(draw_triangle_##k) }, \
		 { 0, draw_state_##k##_items, draw_triangle_##k##_items }, \
		 { 0, COUNT(draw_state_##k##_items), COUNT(draw_triangle_##k##_items) }
	{ "ONE COLOUR: THE STATE AND THE PROGRAMS", "ONE COLOUR: THE TRIANGLE", DRAW_FRAGMENT, DRAW_COLOUR, WORDS(0) },
	{ "THREE COLOURS: THE STATE AND THE PROGRAMS", "THREE COLOURS: THE TRIANGLE", DRAW_FRAGMENT + 0x1000, 0, WORDS(1) },
};

/* a list, or each method of it by itself in a build that asks a console which one it does not take */
static int64_t given(const char *name, const uint32_t *words, uint32_t n, const struct rsx_item *items, uint32_t items_n)
{
#if DRAW_EACH
	int64_t r;
	(void)n;
	step(name);
	r = each(words, items, items_n);
	done(r);
	CHECK(r == 0, r);
	return r;
#else
	(void)items;
	(void)items_n;
	return tried(name, words, n);
#endif
}

void CTIL_N(main)(void)
{
	uint32_t i, k, wrong;
	uint64_t id = 0;
	int64_t r = lv2_thread_start(&id, limit, 0, 500, 0x4000, "limit");
	CHECK(r == 0, r);
	probe_begin("TWO TRIANGLES BY THE RSX");
	CHECK(local != 0, local);
	if (!local) {
		check_end("draw");
		return;
	}
	info_changed(0);
	r = tried("A LIST OF ITS OWN, THE COUNTER ALONE", 0, 0);
#ifdef DRAW_STUCK
	/* never for a console: the RSX waits for a label that nobody writes, to see the way out of here */
	if (r == 0) {
		static const uint32_t stuck[] = { COMMAND(SET_LABELS), LABELS, COMMAND(LABEL_OFFSET), 0x200, COMMAND(LABEL_ACQUIRE), 0x12345678 };
		r = tried("A WAIT WITHOUT END", stuck, COUNT(stuck));
		info_events();
	}
#endif
	for (k = 0; r == 0 && k < sizeof draws / sizeof draws[0]; k++) {
		uint32_t words[sizeof draw_copy / 4];
		step("THE FRAGMENT PROGRAM IN THE MEMORY OF THE RSX");
		for (i = 0; i < DRAW_SIZE * DRAW_SIZE; i++)
			at_local(DRAW_SURFACE)[i] = UNTOUCHED;
		put(at_local(draws[k].at), draws[k].words[0], draws[k].n[0]);
		__asm__ __volatile__("sync" : : : "memory");
		for (i = 0, wrong = 0; i < DRAW_SIZE * DRAW_SIZE; i += 97)
			wrong += at_local(DRAW_SURFACE)[i] != UNTOUCHED;
		done(wrong);
		no_flips();
#ifdef DRAW_LIBRARY
		/* the firmware library's own first state, from a file that is not in the tree: a console is known to take it */
		if ((r = tried("THE STATE THAT THE LIBRARY STARTS WITH", library_state, COUNT(library_state))) != 0)
			break;
#endif
		if ((r = given(draws[k].state, draws[k].words[1], draws[k].n[1], draws[k].items[1], draws[k].items_n[1])) != 0 ||
		    (r = given("ITS SURFACE CLEARED", draw_clear, COUNT(draw_clear), draw_clear_items, COUNT(draw_clear_items))) != 0 ||
		    (r = given(draws[k].draw, draws[k].words[2], draws[k].n[2], draws[k].items[2], draws[k].items_n[2])) != 0)
			break;
		memcpy(words, draw_copy, sizeof words);
		words[DRAW_COPY_TO] = offset + LIST_BYTES;
		if ((r = tried("ITS COPY IN MAIN MEMORY", words, sizeof words / 4)) != 0)
			break;
		memcpy(copied, (const void *)(uintptr_t)(list + LIST_BYTES), sizeof copied);
		flips_again();
		count_pixels(draws[k].colour);
		show_surface();
	}
	if (r)
		give_back();
	probe_end();
	check_end("draw");
}
