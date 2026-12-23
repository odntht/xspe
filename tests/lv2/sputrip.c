/* sputrip.c - an SPU that takes jobs from the PPU: 4 KiB in by DMA, eight lanes of 16 bits added, 4 KiB back, and what a
 * trip there and back costs by each way a job can come (sputripcode.lisp): the mailbox, a signal, a line of main memory.
 * The PPU waits by reading the SPU's line, for two seconds at most: then the group is ended and the program says where it
 * was. The times are the host's: only a console's say something about a console. Last, the same program from a segment of
 * the executable that no SPU may read: what a PS3 of 4.92 does with it (2026-12-22).
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"
#include "sputripcode.h"

#define BYTES 4096u
#define NOTHING 0u
#define ADD 1u
#define END 2u
#define COPY 3u

struct segment {
	uint32_t type, ls, size, pad;
	uint32_t from, pad2;
};
struct image {
	uint32_t type, entry, segments;
	int32_t count;
};

static struct segment segment;
static struct image image;
static uint32_t group_attr[4], thread_attr[3], group, thread;
static uint64_t args[4];
static uint8_t in[BYTES] __attribute__((aligned(128))), out[BYTES] __attribute__((aligned(128)));
static volatile uint32_t line[64] __attribute__((aligned(128))); /* the PPU's, then the SPU's */
static uint32_t jobs;
static const char *const ways[] = { "mailbox", "signal", "line" };

static void say_time(const char *what, uint64_t ticks, uint32_t n)
{
	lv2_puts(what);
	CTIL_N(host_write_udec)(ticks * 1000000000u / lv2_tick_hz / n);
	lv2_puts(" ns");
}

/* the job WORD on its way -> LV2's answer */
static int64_t send(uint32_t way, uint32_t word)
{
	__asm__ __volatile__("sync" : : : "memory");
	if (way == 0)
		return LV2_SC(sys_spu_thread_write_spu_mb, thread, word);
	if (way == 1)
		return LV2_SC(sys_spu_thread_write_snr, thread, 0, word);
	line[0] = word;
	return 0;
}

/* one job of KIND by WAY -> the ticks until its answer was there, 0 when none came */
static uint64_t trip(uint32_t way, uint32_t kind)
{
	uint32_t word = ++jobs << 2 | kind;
	uint64_t start = lv2_ticks(), now;

	if (send(way, word))
		return 0;
	while (line[32] != word)
		if (lv2_ticks() - start > 2 * lv2_tick_hz)
			return 0;
	now = lv2_ticks();
	__asm__ __volatile__("lwsync" : : : "memory"); /* the output and the ticks are read after the word */
	return now - start + 1;
}

/* N jobs of KIND: the mean and the least, and the SPU's own time for the work */
static int trips(uint32_t way, uint32_t kind, const char *what, uint32_t n)
{
	uint64_t all = 0, least = ~0ull, work = 0;
	uint32_t i;

	for (i = 0; i < n; i++) {
		uint64_t t = trip(way, kind);

		if (!t)
			return 1;
		all += t;
		work += line[33];
		if (t < least)
			least = t;
	}
	lv2_puts(ways[way]);
	say_time(what, all, n);
	say_time(", least ", least, 1);
	if (kind != NOTHING)
		say_time(", on the SPU ", work, n);
	lv2_putc('\n');
	return 0;
}

/* how many of the lanes of 16 bits are not the input's plus ADD */
static uint32_t wrong(uint32_t add)
{
	uint32_t i, bad = 0;

	for (i = 0; i < BYTES; i += 2)
		bad += (uint16_t)((in[i] << 8 | in[i + 1]) + add) != (uint16_t)(out[i] << 8 | out[i + 1]);
	return bad;
}

static void one_way(uint32_t way)
{
	uint32_t cause = 0, status = 0, got = 0, i;
	int lost;

	for (i = 0; i < BYTES; i++) {
		in[i] = (uint8_t)(i * 167u + (i >> 5) + way);
		out[i] = 0;
	}
	line[0] = line[32] = 0;
	lv2_step(ways[way]);
	args[0] = lv2_ptr(in);
	args[1] = lv2_ptr(out);
	args[2] = lv2_ptr(line);
	args[3] = way;
	if (LV2_CALL(0, ways[way], sys_spu_thread_group_create, lv2_ptr(&group), 1, 100, lv2_ptr(group_attr)) ||
	    LV2_CALL(0, ways[way], sys_spu_thread_initialize, lv2_ptr(&thread), group, 0, lv2_ptr(&image), lv2_ptr(thread_attr),
		     lv2_ptr(args)) ||
	    LV2_CALL(0, ways[way], sys_spu_thread_group_start, group)) {
		check_failed++;
		return;
	}
	lost = !trip(way, ADD);
	CHECK(lost || !wrong(1), wrong(1));
	lost = lost || !trip(way, COPY);
	CHECK(lost || !wrong(0), wrong(0));
	lost = lost || trips(way, NOTHING, ": nothing to do ", 2000) || trips(way, COPY, ": 4 KiB in and back ", 500) ||
	       trips(way, ADD, ": the same and 2048 sums ", 500);
	CHECK(!lost, jobs);
	if (lost) {
		LV2_CALL(0, ways[way], sys_spu_thread_group_terminate, group, 1);
	} else {
		uint32_t word = ++jobs << 2 | END;

		CHECK(!wrong(1), wrong(1));
		CHECK(send(way, word) == 0, word);
		LV2_CALL(0, "the end", sys_spu_thread_group_join, group, lv2_ptr(&cause), lv2_ptr(&status));
		LV2_CALL(0, "the end", sys_spu_thread_get_exit_status, thread, lv2_ptr(&got));
		CHECK(got == word, got);
	}
	LV2_CALL(0, ways[way], sys_spu_thread_group_destroy, group);
}

/* LV2 takes every call; the thread has no exit status, as it never begins; the group ends when it is told to */
static void from_barred(void)
{
	uint32_t cause = 0, status = 0, got = 0;
	uint64_t start = lv2_ticks();
	int64_t r;

	segment.size = sizeof barred_code;
	segment.from = lv2_ptr(barred_code);
	r = LV2_CALL(0, "barred", sys_spu_thread_group_create, lv2_ptr(&group), 1, 100, lv2_ptr(group_attr));
	CHECK(r == 0, r);
	r = LV2_CALL(0, "barred", sys_spu_thread_initialize, lv2_ptr(&thread), group, 0, lv2_ptr(&image), lv2_ptr(thread_attr),
		     lv2_ptr(args));
	CHECK(r == 0, r);
	r = LV2_CALL(0, "barred", sys_spu_thread_group_start, group);
	CHECK(r == 0, r);
	do
		r = LV2_SC(sys_spu_thread_get_exit_status, thread, lv2_ptr(&got));
	while (r && lv2_ticks() - start < lv2_tick_hz / 10);
	CHECK((uint32_t)r == 0x8001000F, r); /* ESTAT */
	r = LV2_CALL(0, "barred", sys_spu_thread_group_terminate, group, 1);
	CHECK(r == 0, r);
	r = LV2_CALL(0, "barred", sys_spu_thread_group_join, group, lv2_ptr(&cause), lv2_ptr(&status));
	CHECK(r == 0 && cause == 4 && status == 1, cause);
	r = LV2_CALL(0, "barred", sys_spu_thread_group_destroy, group);
	CHECK(r == 0, r);
}

void CTIL_N(main)(void)
{
	uint32_t way;

	segment.type = 1; /* a copy */
	segment.size = sizeof spu_code;
	segment.from = lv2_ptr(spu_code);
	image.segments = lv2_ptr(&segment);
	image.count = 1;
	group_attr[0] = 5;
	group_attr[1] = lv2_ptr("trip");
	thread_attr[0] = lv2_ptr("trip");
	thread_attr[1] = 5;
	if (LV2_CALL(0, "one SPU", sys_spu_initialize, 1, 0))
		check_failed++;
	else {
		for (way = 0; way < 3; way++)
			one_way(way);
		from_barred();
	}
	check_end("sputrip");
}
