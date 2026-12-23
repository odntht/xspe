/* whole.c - what the floats of the RSX's fragment program are worth: whole numbers to 2^24 and past it, rounding, small
 * and odd numbers, and what a number becomes between the vertex and the fragment program (wholecode.lisp has the
 * questions and what is right).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each draw covers a surface of 64 x 64 pixels of four 32-bit floats; the RSX copies it to main memory, and its exact bits
 * are compared here. Each question is a line of the log with the answer, and with what is right where that differs; a
 * group is a line of the screen. The arithmetic has to be right for a PASS. What becomes of a number between the vertex and
 * the fragment program is told alone: our own rasterizer loses its last bit there from some 2^18 on.
 */
#include "wholecode.h"
#define PICTURE_BYTES (DRAW_SIZE * DRAW_SIZE * 16)
#include "rsxprobe.h"
#ifdef DRAW_LIBRARY
#include DRAW_LIBRARY
#endif

#define UNTOUCHED 0x7FC0DEADu /* what the processor leaves in the surface */

static const struct {
	const char *group;
	uint32_t at; /* the fragment program's place */
	const uint32_t *words[3]; /* it, the state, the triangle */
	uint32_t n[3];
	const char *text[4];
	uint32_t want[4]; /* the bits of a component where they are the same in each pixel */
	uint32_t base[4], axis[4]; /* else BASE + the pixel's column (AXIS 1) or row (2) */
} draws[] = {
#define WORDS(f, s, t) { f, s, t }, { sizeof f / 4, sizeof s / 4, sizeof t / 4 }
	WHOLE_DRAWS
};

static uint32_t order[4] = { 0, 1, 2, 3 }; /* where component K is in a pixel */
static uint32_t asked, differ, wrong_sums, failed;

/* the bits of a whole number below 2^31 as a float, rounded toward zero */
static uint32_t float_of(uint32_t n)
{
	uint32_t e = 31;
	if (!n)
		return 0;
	while (!(n >> e))
		e--;
	return (127 + e) << 23 | ((e > 23 ? n >> (e - 23) : n << (23 - e)) & 0x7FFFFF);
}

static const uint32_t *picture(void)
{
	return (const uint32_t *)(uintptr_t)(list + LIST_BYTES);
}

/* draw K run, and its picture in main memory -> 0, or what RUN gave. Its whole state is given anew, as a flip may have been
 * since the last one */
static int64_t draw(uint32_t k)
{
	static uint32_t count = 0x2000;
	uint32_t i, words[sizeof draw_copy / 4];
	int64_t r;
	lv2_puts("whole: TRYING DRAW ");
	CTIL_N(host_write_udec)(k);
	lv2_putc('\n');
	for (i = 0; i < DRAW_SIZE * DRAW_SIZE * 4; i++)
		at_local(DRAW_SURFACE)[i] = UNTOUCHED;
	put(at_local(draws[k].at), draws[k].words[0], draws[k].n[0]);
	__asm__ __volatile__("sync" : : : "memory");
	memcpy(words, draw_copy, sizeof words);
	words[DRAW_COPY_TO] = offset + LIST_BYTES;
#ifdef DRAW_LIBRARY
	if ((r = run(library_state, sizeof library_state / 4, ++count)) != 0)
		return r;
#endif
	if ((r = run(draws[k].words[1], draws[k].n[1], ++count)) != 0 || (r = run(draws[k].words[2], draws[k].n[2], ++count)) != 0)
		return r;
	return run(words, sizeof words / 4, ++count);
}

/* the answers of draw K; what is right for a component that changes from pixel to pixel is worked out here */
static void answers(uint32_t k)
{
	uint32_t c, x, y;
	for (c = 0; c < 4; c++) {
		const uint32_t axis = draws[k].axis[c];
		uint32_t wrong = 0, first = 0, got = picture()[order[c]], had = 0;
		for (y = 0; y < DRAW_SIZE; y++)
			for (x = 0; x < DRAW_SIZE; x++) {
				const uint32_t p = picture()[(y * DRAW_SIZE + x) * 4 + order[c]];
				const uint32_t want = axis ? float_of(draws[k].base[c] + (axis == 1 ? x : y)) : draws[k].want[c];
				if (p == want)
					continue;
				wrong++;
				if (!had) {
					had = 1;
					first = y * DRAW_SIZE + x;
					got = p;
				}
			}
		asked++;
		differ += wrong != 0;
		wrong_sums += wrong && !(draws[k].base[0] | draws[k].base[1] | draws[k].base[2] | draws[k].base[3]);
		lv2_puts(wrong ? "whole: OTHER " : "whole: SAME  ");
		lv2_puts(draws[k].text[c]);
		lv2_puts(" = ");
		CTIL_N(host_write_hex)(got, 8);
		if (wrong) {
			lv2_puts(axis ? ", FIRST AT PIXEL " : ", RIGHT IS ");
			if (axis)
				CTIL_N(host_write_udec)(first);
			else
				CTIL_N(host_write_hex)(draws[k].want[c], 8);
			lv2_puts(", PIXELS ");
			CTIL_N(host_write_udec)(wrong);
		}
		lv2_putc('\n');
		/* a row of it, or a column: what it is instead */
		for (x = 0; wrong && axis && x < DRAW_SIZE; x++) {
			lv2_puts(x % 8 ? " " : "whole: ");
			CTIL_N(host_write_hex)(picture()[(axis == 1 ? 32 * DRAW_SIZE + x : x * DRAW_SIZE + 32) * 4 + order[c]], 8);
			if (x % 8 == 7)
				lv2_putc('\n');
		}
	}
}

void CTIL_N(main)(void)
{
	const uint32_t n = sizeof draws / sizeof draws[0];
	uint32_t k = 0, c, i;
	uint64_t id = 0;
	int64_t r = lv2_thread_start(&id, limit, 0, 500, 0x4000, "limit");
	CHECK(r == 0, r);
	probe_begin("WHOLE NUMBERS IN THE FLOATS OF THE RSX");
	CHECK(local != 0, local);
	r = local ? tried("A LIST OF ITS OWN, THE COUNTER ALONE", 0, 0) : WRONG;
	/* a group is of draws that follow each other */
	while (r == 0 && k < n) {
		const char *group = draws[k].group;
		const uint32_t before = asked, other = differ;
		step(group);
		for (; r == 0 && k < n && !strcmp(draws[k].group, group); k++) {
			r = draw(k);
			if (k == 0) /* 1, 2, 3 and 4 say where a component is */
				for (c = 0; r == 0 && c < 4; c++)
					for (i = 0; i < 4; i++)
						if (picture()[i] == draws[0].want[c])
							order[c] = i;
			if (r == 0)
				answers(k);
		}
		if (k == 1) {
			note(" ", order[0], "");
			note("", order[1], "");
			note("", order[2], "");
			note("", order[3], "");
		} else {
			note(" ", asked - before - (differ - other), " OF ");
			note("", asked - before, "");
		}
		done(r ? r : 0);
	}
	failed = r != 0;
	if (failed)
		give_back();
	CHECK(!failed && wrong_sums == 0, wrong_sums);
	step("ALL ANSWERS AS THEY ARE WORKED OUT");
	note(" ", asked - differ, " OF ");
	note("", asked, "");
	done(0);
	probe_end();
	check_end("whole");
}
