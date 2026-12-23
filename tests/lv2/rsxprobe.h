/* rsxprobe.h - what the programs that give a console's RSX lists of their own have in common (draw.c, whole.c, texture.c): the
 * window's context, mapped memory and command slots (tools/ctil/resolute/window/lv2rsx.c, taken in here), a list run
 * between two flips, and a time after which the program ends. The includer says how many bytes of picture come back to
 * main memory (PICTURE_BYTES), and its generated header the reference counter's method (DRAW_REFERENCE).
 * SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef XSPE_TESTS_LV2_RSXPROBE_H
#define XSPE_TESTS_LV2_RSXPROBE_H

#include "probe.h"

#define lv2win_open lv2win_open_window
#define step rsx_step
#include "../../tools/ctil/resolute/window/lv2rsx.c"
#undef step
#undef lv2win_open

enum { WAIT_MS = 1000, LIST_BYTES = 0x4000 };

static uint32_t local; /* the RSX's memory, for the processor */
uint32_t lv2win_open(uint32_t *bytes)
{
	return local = lv2win_open_window(bytes);
}

static volatile uint32_t *at_local(uint32_t offset)
{
	return (volatile uint32_t *)(uintptr_t)(local + offset);
}

/* until the RSX has read what it was given -> 0, or 1: WAIT_MS are over */
static int64_t idle(void)
{
	uint32_t ms;
	for (ms = 0; ms < WAIT_MS; ms++) {
		if (word(control) == word(control + 4) && lv2win_flipped())
			return 0;
		LV2_SC(sys_timer_usleep, 1000);
	}
	return 1;
}

static void pointers(void)
{
	note(" PUT ", word(control), "");
	note(" GET ", word(control + 4), "");
	note(" REF ", word(control + 8), "");
}

/* the N words, then the reference counter to COUNT, by a list of its own that the window's next slot jumps to -> 0 when
 * the RSX has written COUNT, else WRONG */
static uint32_t list, offset; /* the list, and the picture behind it, for the processor and for the RSX */
static int64_t run(const uint32_t *words, uint32_t n, uint32_t count)
{
	const uint32_t next = COMMANDS + (slot ^ 1) * SLOT_BYTES, tail[] = { COMMAND(DRAW_REFERENCE), count, JUMP(next) };
	volatile uint32_t *to;
	uint32_t ms;
	if (idle()) {
		pointers();
		return WRONG;
	}
	if (!list) {
		list = lv2win_picture(LIST_BYTES + PICTURE_BYTES);
		offset = area[areas - 1].offset + (list - area[areas - 1].address);
	}
	if (!list || n * 4 + sizeof tail > LIST_BYTES)
		return WRONG;
	to = (volatile uint32_t *)(uintptr_t)list;
	to = put(to, words, n);
	PUT(to, tail);
	*(volatile uint32_t *)(uintptr_t)(io + COMMANDS + slot * SLOT_BYTES) = JUMP(offset);
	__asm__ __volatile__("sync" : : : "memory");
	*(volatile uint32_t *)(uintptr_t)control = next;
	slot ^= 1;
	for (ms = 0; ms < WAIT_MS; ms++) {
		if (word(control + 8) == count)
			return 0;
		LV2_SC(sys_timer_usleep, 1000);
	}
	pointers();
	return WRONG;
}

/* one step of RUN's */
static int64_t tried(const char *name, const uint32_t *words, uint32_t n)
{
	static uint32_t count = 0x1000;
	int64_t r;
	step(name);
	r = run(words, n, ++count);
	done(r);
	CHECK(r == 0, r);
	return r;
}

/* ---- what the driver says: LV2 writes the RSX's errors somewhere into its page for the program (INFO), where nobody has
 * described; so each word of it that has changed is said, but those that count the display's pictures ---- */
enum { INFO_WORDS = 0x1300 / 4, INFO_HEAD_WORDS = 0x200 / 4, INFO_QUEUE = 0x12D0 };
static uint32_t info_before[INFO_WORDS];

static uint32_t info_changed(uint32_t say_it)
{
	uint32_t k, n = 0;
	for (k = 0; k < INFO_WORDS; k++) {
		const uint32_t now = word(info + 4 * k);
		if (k - INFO_HEADS / 4 < INFO_HEAD_WORDS || now == info_before[k])
			continue;
		n++;
		if (say_it && n <= 64) {
			lv2_puts("driver: ");
			CTIL_N(host_write_hex)(4 * k, 4);
			lv2_puts(" was ");
			CTIL_N(host_write_hex)(info_before[k], 8);
			lv2_puts(" is ");
			CTIL_N(host_write_hex)(now, 8);
			lv2_putc('\n');
		}
		info_before[k] = now;
	}
	return n;
}

/* the events that wait in the driver's queue: who sent them and three words each */
static __attribute__((unused)) void info_events(void)
{
	uint32_t k;
	for (k = 0; k < 16; k++) {
		struct lv2_regs e = { .r3 = word(info + INFO_QUEUE), .r5 = 1000 }; /* the third argument is the time */
		lv2_sc_regs(LV2_NR_sys_event_queue_receive, &e);
		if (e.r3)
			break;
		lv2_puts("driver: event ");
		CTIL_N(host_write_hex)(e.r4, 16);
		lv2_putc(' ');
		CTIL_N(host_write_hex)(e.r5, 16);
		lv2_putc(' ');
		CTIL_N(host_write_hex)(e.r6, 16);
		lv2_putc(' ');
		CTIL_N(host_write_hex)(e.r7, 16);
		lv2_putc('\n');
	}
	lv2_puts("driver: events ");
	CTIL_N(host_write_udec)(k);
	lv2_putc('\n');
}

/* A flip changes the 3D state: after one a console drew over the whole picture of the display, with programs and corners
 * of the last list and neither its surface nor its viewport. So nothing is shown between a state and the last list that
 * needs it: lines go to the log alone */
static int shown_after;
static __attribute__((unused)) void no_flips(void)
{
	shown_after = screen;
	screen = 0;
}
static __attribute__((unused)) void flips_again(void)
{
	screen = shown_after;
	show();
}

/* each method of a list as a list of its own, named in the log before it; the chip gets PAUSE_US to complain. The first
 * that it does not take ends it, with what the driver says. What is between a BEGIN and its END stays in one list: a
 * console drew the triangle and then never came to the counter, which stood behind its third corner */
static __attribute__((unused)) int64_t each(const uint32_t *words, const struct rsx_item *items, uint32_t n)
{
	enum { PAUSE_US = 3000 };
	static uint32_t count = 0x8000;
	uint32_t i, k, m;
	for (i = 0; i < n; i += m) {
		int64_t r;
		uint32_t length = items[i].n;
		m = 1;
		if (!strcmp(items[i].name, "NV4097_SET_BEGIN_END"))
			do
				length += items[i + m].n;
			while (i + ++m < n && strcmp(items[i + m - 1].name, "NV4097_SET_BEGIN_END"));
		lv2_puts("each: TRYING ");
		lv2_puts(items[i].name);
		for (k = 1; k < items[i].n && k < 5; k++) {
			lv2_putc(' ');
			CTIL_N(host_write_hex)(words[items[i].at + k], 8);
		}
		lv2_putc('\n');
		r = run(words + items[i].at, length, ++count);
		LV2_SC(sys_timer_usleep, PAUSE_US);
		if (r == 0 && word(control + 8) == count && !info_changed(1))
			continue;
		lv2_puts(r ? "each: NOT TAKEN: " : "each: THE DRIVER SAYS SOMETHING AFTER ");
		lv2_puts(items[i].name);
		lv2_putc('\n');
		info_changed(1);
		info_events();
		if (r) {
			note(" ", i, " OF ");
			note("", n, "");
			return r;
		}
	}
	return 0;
}

/* after a list that the chip did not take: the context given back to LV2, whether or not that wakes it, and nothing drawn any
 * more, as each flip would wait for it. A console on which this was not tried stayed still until it was switched off */
static __attribute__((unused)) void give_back(void)
{
	int64_t r;
	step("THE CONTEXT GIVEN BACK TO LV2");
	screen = 0;
	r = LV2_SC(sys_rsx_context_free, context);
	done(r);
}

/* a console that is hung in full screen is switched off by hand: the program ends itself after LIMIT_S whatever happens */
LV2_PRX(void, sys_process_exit, int32_t status);
static void limit(void *unused)
{
	(void)unused;
	LV2_SC(sys_timer_usleep, LIMIT_S * 1000000ull);
	lv2_puts("draw: the time is over, the program ends itself\n");
	sys_process_exit(3);
}

#endif
