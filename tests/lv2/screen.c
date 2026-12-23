/* screen.c - a machine's whole screen drawn by the RSX out of the machine's own rules: the MC6847's (screencode.lisp has
 * how a pixel's program becomes a fragment program).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * For each setting of the chip's pins the RSX makes its 256 x 192 pixels from 64 KiB of random memory, beginning at a random
 * place, and copies them to main memory, where each is compared with the pixel that the processor makes by the same rules
 * (screenhost.lisp). Then two of the programs draw all pixels of the display several times, which gives the time of a
 * full-screen draw. At last the RSX draws into the display's own buffer: the last setting large, beside it the same picture
 * made by the processor, below them the other settings. That picture is compared as well and stays SURFACE_MS long; the
 * log's lines come before it, so that it is the last thing on the screen.
 *
 * SCREEN_PICTURE names a C file with what the memory holds then (screen_memory[65536]) and where each picture begins
 * (screen_begin[]); without it, it is the random memory.
 */
#include "screencode.h"
#define PICTURE_BYTES (512 * 384 * 4)
#include "rsxprobe.h"
#ifdef DRAW_LIBRARY
#include DRAW_LIBRARY
#endif
#ifdef SCREEN_PICTURE
#include SCREEN_PICTURE
#endif

#define UNTOUCHED 0xFF804000u /* what the processor leaves in the surface */

/* screenhost.lisp */
uint32_t CTIL_N(screen_byte)(uint32_t at, uint32_t byte);
uint32_t CTIL_N(screen_start)(uint32_t pins, uint32_t base);
uint32_t CTIL_N(screen_pixel)(uint32_t x, uint32_t y);

static const struct {
	uint32_t pins, slots, registers;
	const uint32_t *program;
	uint32_t program_n;
	const uint32_t *state;
	uint32_t state_n;
	const uint32_t *base; /* the program's words that are the start of the picture */
	uint32_t base_n;
} settings[SCREEN_PROGRAMS] = { SCREEN_TABLE };

static const struct {
	const uint32_t *state;
	uint32_t n;
	const struct rsx_item *items;
	uint32_t items_n;
	const uint32_t *corners;
	uint32_t corners_n;
} shown[SCREEN_PROGRAMS + 1] = { SCREEN_SHOWN };

static uint32_t count = 0x2000;

static uint32_t random_word(void)
{
	static uint32_t x = 0x6847A5C3u;
	x ^= x << 13;
	x ^= x >> 17;
	x ^= x << 5;
	return x;
}

static uint32_t memory_word[16384]; /* the machine's memory, as the RSX has it */
static void memory_byte(uint32_t at, uint32_t byte)
{
	const uint32_t down = 24 - 8 * (at & 3);
	memory_word[at >> 2] = (memory_word[at >> 2] & ~(255u << down)) | byte << down;
	CTIL_N(screen_byte)(at, byte);
}
static void memory_given(void)
{
	uint32_t i;
	for (i = 0; i < 16384; i++)
		at_local(SCREEN_MEMORY)[i] = memory_word[i];
	for (i = 0; i < 16; i++)
		at_local(SCREEN_COLOURS)[i] = 0xFF000000u | screen_colours[i];
}

/* a whole number below 2^24 as a float */
static uint32_t float_of(uint32_t n)
{
	uint32_t e = 23;
	if (!n)
		return 0;
	while (!(n >> e))
		e--;
	return (127 + e) << 23 | ((n << (23 - e)) & 0x7FFFFF);
}

/* program K where its state looks for it, its picture beginning at BASE */
static void program_given(uint32_t k, uint32_t base)
{
	volatile uint32_t *to = at_local(DRAW_FRAGMENT + 0x4000 * k);
	const uint32_t f = float_of(base);
	uint32_t i;
	put(to, settings[k].program, settings[k].program_n);
	/* a fragment program's words have their halves swapped */
	for (i = 0; i < settings[k].base_n; i++)
		to[settings[k].base[i]] = f << 16 | f >> 16;
	__asm__ __volatile__("sync" : : : "memory");
}

static int64_t library(void)
{
#ifdef DRAW_LIBRARY
	return run(library_state, sizeof library_state / 4, ++count);
#else
	return 0;
#endif
}

/* W x H pixels at the offset FROM, PITCH bytes a row, into main memory, their rows together */
static int64_t copied(uint32_t from, uint32_t pitch, uint32_t w, uint32_t h)
{
	uint32_t words[sizeof draw_copy / 4];
	memcpy(words, draw_copy, sizeof words);
	words[DRAW_COPY_TO - 1] = from;
	words[DRAW_COPY_TO] = offset + LIST_BYTES;
	words[DRAW_COPY_TO + 1] = pitch;
	words[DRAW_COPY_TO + 2] = words[DRAW_COPY_TO + 3] = 4 * w;
	words[DRAW_COPY_TO + 4] = h;
	return run(words, sizeof words / 4, ++count);
}
static const uint32_t *picture(void)
{
	return (const uint32_t *)(uintptr_t)(list + LIST_BYTES);
}

/* the picture in main memory, TIMES as large as the machine's, against the processor's -> the pixels that differ */
static uint32_t differ(uint32_t pins, uint32_t base, uint32_t times)
{
	const uint32_t w = 256 * times, h = 192 * times;
	uint32_t x, y, n = 0;
	CTIL_N(screen_start)(pins, base);
	for (y = 0; y < h; y++)
		for (x = 0; x < w; x++) {
			const uint32_t p = picture()[y * w + x], want = 0xFF000000u | CTIL_N(screen_pixel)(x / times, y / times);
			if (p == want || n++)
				continue;
			lv2_puts("screen: OTHER, FIRST AT ");
			CTIL_N(host_write_udec)(x);
			lv2_putc(' ');
			CTIL_N(host_write_udec)(y);
			lv2_puts(": ");
			CTIL_N(host_write_hex)(p, 8);
			lv2_puts(", RIGHT IS ");
			CTIL_N(host_write_hex)(want, 8);
			lv2_putc('\n');
		}
	return n;
}

static int64_t setting(uint32_t k, uint32_t *bad)
{
	const uint32_t base = random_word() & 65535;
	uint32_t i;
	int64_t r;
	for (i = 0; i < 256 * 192; i++)
		at_local(DRAW_SURFACE)[i] = UNTOUCHED;
	program_given(k, base);
	if ((r = library()) != 0 || (r = run(settings[k].state, settings[k].state_n, ++count)) != 0 ||
	    (r = run(screen_corners, sizeof screen_corners / 4, ++count)) != 0 || (r = copied(DRAW_SURFACE, 1024, 256, 192)) != 0)
		return r;
	*bad = differ(settings[k].pins, base, 1);
	return 0;
}

/* the time of a draw of all of the display's pixels by program K, in microseconds: of TURNS of them in one list */
static int64_t timed(uint32_t k, const uint32_t *state, uint32_t n, uint32_t *usec)
{
	enum { TURNS = 4, CORNERS = sizeof screen_full_corners / 4 };
	static uint32_t words[TURNS * CORNERS];
	uint32_t i;
	uint64_t from;
	int64_t r;
	for (i = 0; i < TURNS; i++)
		memcpy(words + i * CORNERS, screen_full_corners, sizeof screen_full_corners);
	program_given(k, 0);
	if ((r = library()) != 0 || (r = run(state, n, ++count)) != 0)
		return r;
	from = lv2_usec();
	if ((r = run(words, TURNS * CORNERS, ++count)) != 0)
		return r;
	*usec = (uint32_t)((lv2_usec() - from) / TURNS);
	return 0;
}

/* the N words of a state, its surface the display's buffer 0 */
static uint32_t state_words[2048];
static int64_t state_shown(const uint32_t *words, uint32_t n, const struct rsx_item *items, uint32_t items_n)
{
	uint32_t i;
	if (n > sizeof state_words / 4)
		return WRONG;
	memcpy(state_words, words, n * 4);
	for (i = 0; i < items_n; i++) {
		if (!strcmp(items[i].name, "NV4097_SET_SURFACE_PITCH_A"))
			state_words[items[i].at + 1] = buffer[0].pitch;
		if (!strcmp(items[i].name, "NV4097_SET_SURFACE_COLOR_AOFFSET"))
			state_words[items[i].at + 1] = buffer[0].offset;
	}
	return run(state_words, n, ++count);
}

/* the display's picture, not shown yet */
static int64_t display(uint32_t *bad)
{
	const uint32_t last = SCREEN_PROGRAMS - 1;
	uint32_t begin[SCREEN_PROGRAMS], i, k;
	int64_t r;
	if (buffer[0].pitch != 1280 * 4)
		return WRONG; /* the states are for 1280 x 720 */
	for (k = 0; k < SCREEN_PROGRAMS; k++)
#ifdef SCREEN_PICTURE
		begin[k] = screen_begin[k];
	for (i = 0; i < 65536; i++)
		memory_byte(i, screen_memory[i]);
#else
		begin[k] = random_word() & 65535;
#endif
	memory_given();
	for (k = 0; k < SCREEN_PROGRAMS; k++)
		program_given(k, begin[k]);
	put(at_local(DRAW_FRAGMENT + 0x4000 * SCREEN_PROGRAMS), screen_program_other, sizeof screen_program_other / 4);
	CTIL_N(screen_start)(settings[last].pins, begin[last]);
	for (i = 0; i < 256 * 192; i++)
		at_local(SCREEN_OTHER)[i] = 0xFF000000u | CTIL_N(screen_pixel)(i % 256, i / 256);
	__asm__ __volatile__("sync" : : : "memory");
	if ((r = library()) != 0 ||
	    (r = state_shown(screen_full_dots, sizeof screen_full_dots / 4, screen_full_dots_items,
			     sizeof screen_full_dots_items / sizeof screen_full_dots_items[0])) != 0 ||
	    (r = run(screen_clear, sizeof screen_clear / 4, ++count)) != 0)
		return r;
	for (k = 0; k <= SCREEN_PROGRAMS; k++)
		if ((r = state_shown(shown[k].state, shown[k].n, shown[k].items, shown[k].items_n)) != 0 ||
		    (r = run(shown[k].corners, shown[k].corners_n, ++count)) != 0)
			return r;
	/* the large one, and the processor's beside it */
	for (i = 0; i < 2; i++) {
		if ((r = copied(buffer[0].offset + 48 * buffer[0].pitch + (i ? 672 : 96) * 4, buffer[0].pitch, 512, 384)) != 0)
			return r;
		*bad += differ(settings[last].pins, begin[last], 2);
	}
	return 0;
}

void CTIL_N(main)(void)
{
	uint32_t k, i, wrong = 0, usec = 0;
	uint64_t id = 0, end;
	int64_t r = lv2_thread_start(&id, limit, 0, 500, 0x4000, "limit");
	CHECK(r == 0, r);
	probe_begin("A MACHINE'S SCREEN BY THE RSX, FROM ITS RULES");
	CHECK(local != 0, local);
	r = local ? tried("A LIST OF ITS OWN, THE COUNTER ALONE", 0, 0) : WRONG;
	for (i = 0; i < 65536; i++)
		memory_byte(i, random_word() >> 24);
	if (r == 0)
		memory_given();
	for (k = 0; r == 0 && k < SCREEN_PROGRAMS; k++) {
		uint32_t bad = 0;
		char name[] = "THE PINS 00";
		name[9] = "0123456789ABCDEF"[settings[k].pins >> 4];
		name[10] = "0123456789ABCDEF"[settings[k].pins & 15];
		step(name);
		r = setting(k, &bad);
		note(", ", settings[k].slots, " SLOTS");
		if (r == 0 && bad)
			note(", ", bad, " PIXELS ARE OTHER");
		done(r ? r : bad);
		wrong += bad != 0;
	}
	for (k = 0; r == 0 && k < 2; k++) {
		step(k ? "ALL OF THE DISPLAY'S PIXELS, DOTS" : "ALL OF THE DISPLAY'S PIXELS, TEXT");
		r = k ? timed(SCREEN_PROGRAMS - 1, screen_full_dots, sizeof screen_full_dots / 4, &usec)
		      : timed(0, screen_full_text, sizeof screen_full_text / 4, &usec);
		note(" ", usec, " US");
		done(r);
	}
	if (r == 0) {
		uint32_t bad = 0;
		step("INTO THE DISPLAY'S BUFFER");
		no_flips();
		r = display(&bad);
		if (r == 0 && bad)
			note(", ", bad, " PIXELS ARE OTHER");
		screen = shown_after;
		wrong += bad != 0;
		/* the line in the log alone: a flip of the window's would draw over it */
		no_flips();
		done(r ? r : bad);
		if (r == 0) {
			r = lv2win_flip(0);
			for (end = lv2_usec() + SURFACE_MS * 1000ull; r == 0 && lv2_usec() < end && !lv2_stop;)
				CTIL_N(host_sleep_usec)(16000);
		}
		screen = shown_after;
	}
	if (r)
		give_back();
	CHECK(r == 0 && wrong == 0, wrong);
	if (r)
		probe_end();
	else
		CTIL_N(host_scr_close)();
	check_end("screen");
}
