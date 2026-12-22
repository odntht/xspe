/* probe.h - what the programs that ask a console have in common (probe.c, fault.c): one step after the other, each a line
 * of the log (xspe.log) and of the screen, there before it is tried, so that a hang names itself; then what it gave: green
 * where it went, red where not, with the answer.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef XSPE_TESTS_LV2_PROBE_H
#define XSPE_TESTS_LV2_PROBE_H

#include "check.h"
#include "lv2prx.h"
#include "../../tools/ctil/resolute/screen/screen.h"

#ifndef PROBE_WAIT_MS
#define PROBE_WAIT_MS 20000u /* how long the last picture stays */
#endif

/* ---- the screen: letters of 5 x 7 in cells of 6 x 9; 320 x 200 is shown three times as large on 1280 x 720, with a
 * border that a television's overscan can take ---- */

enum { W = 320, H = 200, ROWS = 22, COLUMNS = 53 };
#define RGB(r, g, b) (0xFF000000u | (uint32_t)(b) << 16 | (uint32_t)(g) << 8 | (uint32_t)(r))
#define GREEN RGB(96, 255, 96)
#define RED RGB(255, 96, 96)
#define YELLOW RGB(255, 255, 96)
#define WHITE RGB(255, 255, 255)

/* a letter's rows from the top, five bits each, the left one highest */
static const struct {
	char c;
	uint8_t row[7];
} letters[] = {
	{ '0', { 14, 17, 19, 21, 25, 17, 14 } }, { '1', { 4, 12, 4, 4, 4, 4, 14 } },
	{ '2', { 14, 17, 1, 2, 4, 8, 31 } },     { '3', { 31, 2, 4, 2, 1, 17, 14 } },
	{ '4', { 2, 6, 10, 18, 31, 2, 2 } },     { '5', { 31, 16, 30, 1, 1, 17, 14 } },
	{ '6', { 6, 8, 16, 30, 17, 17, 14 } },   { '7', { 31, 1, 2, 4, 8, 8, 8 } },
	{ '8', { 14, 17, 17, 14, 17, 17, 14 } }, { '9', { 14, 17, 17, 15, 1, 2, 12 } },
	{ 'A', { 14, 17, 17, 31, 17, 17, 17 } }, { 'B', { 30, 17, 17, 30, 17, 17, 30 } },
	{ 'C', { 14, 17, 16, 16, 16, 17, 14 } }, { 'D', { 28, 18, 17, 17, 17, 18, 28 } },
	{ 'E', { 31, 16, 16, 30, 16, 16, 31 } }, { 'F', { 31, 16, 16, 30, 16, 16, 16 } },
	{ 'G', { 14, 17, 16, 23, 17, 17, 15 } }, { 'H', { 17, 17, 17, 31, 17, 17, 17 } },
	{ 'I', { 14, 4, 4, 4, 4, 4, 14 } },      { 'J', { 7, 2, 2, 2, 2, 18, 12 } },
	{ 'K', { 17, 18, 20, 24, 20, 18, 17 } }, { 'L', { 16, 16, 16, 16, 16, 16, 31 } },
	{ 'M', { 17, 27, 21, 21, 17, 17, 17 } }, { 'N', { 17, 17, 25, 21, 19, 17, 17 } },
	{ 'O', { 14, 17, 17, 17, 17, 17, 14 } }, { 'P', { 30, 17, 17, 30, 16, 16, 16 } },
	{ 'Q', { 14, 17, 17, 17, 21, 18, 13 } }, { 'R', { 30, 17, 17, 30, 20, 18, 17 } },
	{ 'S', { 15, 16, 16, 14, 1, 1, 30 } },   { 'T', { 31, 4, 4, 4, 4, 4, 4 } },
	{ 'U', { 17, 17, 17, 17, 17, 17, 14 } }, { 'V', { 17, 17, 17, 17, 17, 10, 4 } },
	{ 'W', { 17, 17, 17, 21, 21, 21, 10 } }, { 'X', { 17, 17, 10, 4, 10, 17, 17 } },
	{ 'Y', { 17, 17, 17, 10, 4, 4, 4 } },    { 'Z', { 31, 1, 2, 4, 8, 16, 31 } },
	{ ',', { 0, 0, 0, 0, 6, 4, 8 } },        { '.', { 0, 0, 0, 0, 0, 12, 12 } },
	{ ':', { 0, 12, 12, 0, 12, 12, 0 } },    { '-', { 0, 0, 0, 31, 0, 0, 0 } },
};

static struct {
	char text[COLUMNS + 1];
	uint32_t colour;
} rows[ROWS];
static uint32_t rows_n;
static int screen;

static uint32_t pixel(uint32_t x, uint32_t y)
{
	uint32_t r = y / 9, c = x / 6, k;
	if (r >= rows_n || c >= COLUMNS || x % 6 == 5 || y % 9 >= 7 || strlen(rows[r].text) <= c)
		return RGB(16, 16, 40);
	for (k = 0; k < sizeof letters / sizeof letters[0]; k++)
		if (letters[k].c == rows[r].text[c])
			return letters[k].row[y % 9] >> (4 - x % 6) & 1 ? rows[r].colour : RGB(16, 16, 40);
	return RGB(16, 16, 40);
}

static void show(void)
{
	uint32_t x, y;
	if (!screen)
		return;
	CTIL_N(host_scr_begin)(W, H);
	for (y = 0; y < H; y++)
		for (x = 0; x < W; x++)
			CTIL_N(host_scr_put)(y * W + x, pixel(x, y));
	CTIL_N(host_scr_show)(W, H);
	CTIL_N(host_scr_poll)();
}

static void row_set(uint32_t r, const char *text, uint32_t colour)
{
	uint32_t i;
	if (r >= ROWS)
		return;
	for (i = 0; i < COLUMNS && text[i]; i++)
		rows[r].text[i] = text[i];
	rows[r].text[i] = 0;
	rows[r].colour = colour;
	if (rows_n <= r)
		rows_n = r + 1;
}

/* ---- a line made up, and one step ---- */

static char line[128];
static uint32_t line_n;

static void add(const char *s)
{
	while (*s && line_n < sizeof line - 1)
		line[line_n++] = *s++;
	line[line_n] = 0;
}
static void add_number(uint64_t x, uint32_t base, uint32_t width)
{
	char d[24];
	uint32_t n = sizeof d - 1;
	d[n] = 0;
	do {
		d[--n] = "0123456789ABCDEF"[x % base];
		x /= base;
	} while (x || sizeof d - 1 - n < width);
	add(d + n);
}

static const char *step_name;
static uint32_t step_row, refused;

static void say(uint32_t colour)
{
	lv2_puts("probe: ");
	lv2_puts(line);
	lv2_putc('\n');
	row_set(step_row, line, colour);
	show();
}

static __attribute__((unused)) void step(const char *name)
{
	step_name = name;
	step_row = rows_n;
	line_n = 0;
	add("TRYING ");
	add(name);
	say(YELLOW);
}

/* the step's end: R 0 went; else the answer. What was added since STEP is said with it */
static char more[64];
static __attribute__((unused)) void done(int64_t r)
{
	line_n = 0;
	add(r ? "NO  " : "OK  ");
	add(step_name);
	add(more);
	if (r) {
		add(" ");
		add_number((uint32_t)r, 16, 8);
		refused++;
	}
	more[0] = 0;
	say(r ? RED : GREEN);
}
static __attribute__((unused)) void note(const char *a, uint64_t n, const char *b)
{
	line_n = 0;
	add(more);
	add(a);
	add_number(n, 10, 1);
	add(b);
	line[sizeof more - 1] = 0;
	strcpy(more, line);
}

#define NO_KEY 0xFFFF000000000000ull
#define MIB 0x100000u
#define WRONG ((int64_t)(int32_t)0x80000001) /* a call went and gave something else than it should */

/* the first line and the screen it is on */
static void probe_begin(const char *title)
{
	screen = CTIL_N(host_scr_open)(W, H, 1) == 0;
	row_set(0, title, WHITE);
	show();
}

/* the last picture, PROBE_WAIT_MS long */
static __attribute__((unused)) void probe_end(void)
{
	uint64_t end;
	step_row = 0;
	line_n = 0;
	add("DONE, REFUSED: ");
	add_number(refused, 10, 1);
	add(". IT ENDS BY ITSELF. SEND XSPE.LOG");
	say(WHITE);
	for (end = lv2_usec() + PROBE_WAIT_MS * 1000ull; lv2_usec() < end && !lv2_stop;) {
		CTIL_N(host_sleep_usec)(16000);
		show();
	}
	CTIL_N(host_scr_close)();
}

#endif
