/* spursp.c - a program of the N64's RSP run by an SPU: its state and its DMEM go to the local store by DMA, the RSP's code
 * is there in the SPU's words, and what comes back is compared, byte for byte, with what the RSP's own executor makes of
 * the same start (spurspcode.lisp). It runs RUNS times from the same start; the times are of the SPU's decrementer.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"
#include "spurspcode.h"

#define PAGES 8192u
#define RUNS 500u
#define RUN 1u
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

static struct segment segments[2];
static struct image image;
static uint32_t group_attr[4], thread_attr[3], group, thread;
static uint64_t args[4];
static uint8_t in[PAGES] __attribute__((aligned(128))), out[PAGES] __attribute__((aligned(128)));
static volatile uint32_t line[64] __attribute__((aligned(128))); /* the PPU's, then the SPU's */
static uint32_t jobs;

/* the word of the run's own answer at OFF behind the state: how it ended (src/rec/genspu.lisp) */
static uint32_t said(uint32_t off)
{
	const uint8_t *p = out + 4096 + 0xF80 + off;

	return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

/* one job of KIND -> 0 when no answer came within two seconds */
static int job(uint32_t kind)
{
	uint32_t word = ++jobs << 2 | kind;
	uint64_t start = lv2_ticks();

	__asm__ __volatile__("sync" : : : "memory");
	line[0] = word;
	while (line[32] != word)
		if (lv2_ticks() - start > 2 * lv2_tick_hz)
			return 0;
	__asm__ __volatile__("lwsync" : : : "memory"); /* the pages and the ticks are read after the word */
	return 1;
}

/* how many bytes of OUT that the RSP can see are not WANT's; the first is said */
static uint32_t wrong(const uint8_t *want)
{
	uint32_t p, i, bad = 0;

	for (p = 0; p < sizeof rsp_seen / sizeof rsp_seen[0]; p++)
		for (i = rsp_seen[p][0]; i < rsp_seen[p][1]; i++)
			if (out[i] != want[i] && !bad++) {
				lv2_puts("the first wrong byte: ");
				CTIL_N(host_write_hex)(i, 4);
				lv2_puts(" has ");
				CTIL_N(host_write_hex)(out[i], 2);
				lv2_puts(", not ");
				CTIL_N(host_write_hex)(want[i], 2);
				lv2_putc('\n');
			}
	return bad;
}

static void say_time(const char *what, uint64_t ticks, uint32_t n)
{
	lv2_puts(what);
	CTIL_N(host_write_udec)(ticks * 1000000000u / lv2_tick_hz / n);
	lv2_puts(" ns");
}

/* the program P from its start RUNS times, each result compared */
static void one(uint32_t p)
{
	uint32_t i, k, bad = 0, cause = 0, status = 0, got = 0, word;
	uint64_t run = 0, all = 0, least = ~0ull;

	segments[0].type = segments[1].type = 1; /* copies */
	segments[0].ls = programs[p].code_ls;
	segments[0].size = programs[p].code_bytes;
	segments[0].from = lv2_ptr(programs[p].code);
	segments[1].ls = programs[p].jobs_ls;
	segments[1].size = programs[p].jobs_bytes;
	segments[1].from = lv2_ptr(programs[p].jobs);
	image.entry = programs[p].jobs_ls;
	image.segments = lv2_ptr(segments);
	image.count = 2;
	line[0] = line[32] = jobs = 0;
	if (LV2_CALL(0, "rsp", sys_spu_thread_group_create, lv2_ptr(&group), 1, 100, lv2_ptr(group_attr)) ||
	    LV2_CALL(0, "rsp", sys_spu_thread_initialize, lv2_ptr(&thread), group, 0, lv2_ptr(&image), lv2_ptr(thread_attr),
		     lv2_ptr(args)) ||
	    LV2_CALL(0, "rsp", sys_spu_thread_group_start, group)) {
		check_failed++;
		return;
	}
	lv2_step(programs[p].name);
	k = job(COPY);
	CHECK(k, jobs);
	if (k)
		CHECK(!(bad = wrong(rsp_start)), bad);
	for (i = 0; k && i < RUNS; i++) {
		for (word = 0; word < PAGES; word += 128)
			out[word] = 0xAA;
		k = job(RUN);
		if (k && (i < 4 || i == RUNS - 1)) {
			CHECK(!(bad = wrong(rsp_want)), bad);
			CHECK(said(8) == RSP_INSNS, said(8));
			CHECK(said(4) == 2, said(4)); /* an instruction for the caller: BREAK */
		}
		run += line[33];
		all += line[34];
		if (line[33] < least)
			least = line[33];
	}
	CHECK(k, jobs);
	if (!k) {
		LV2_CALL(0, "rsp", sys_spu_thread_group_terminate, group, 1);
	} else {
		lv2_puts("rsp: ");
		CTIL_N(host_write_udec)(RSP_INSNS);
		say_time(" instructions in ", run, RUNS);
		say_time(", least ", least, 1);
		say_time(", with both DMAs ", all, RUNS);
		lv2_putc('\n');
		word = ++jobs << 2 | END;
		__asm__ __volatile__("sync" : : : "memory");
		line[0] = word;
		LV2_CALL(0, "the end", sys_spu_thread_group_join, group, lv2_ptr(&cause), lv2_ptr(&status));
		LV2_CALL(0, "the end", sys_spu_thread_get_exit_status, thread, lv2_ptr(&got));
		CHECK(got == word, got);
	}
	LV2_CALL(0, "rsp", sys_spu_thread_group_destroy, group);
}

void CTIL_N(main)(void)
{
	uint32_t i;

	group_attr[0] = thread_attr[1] = 4;
	group_attr[1] = thread_attr[0] = lv2_ptr("rsp");
	for (i = 0; i < PAGES; i++)
		in[i] = rsp_start[i];
	args[0] = lv2_ptr(in);
	args[1] = lv2_ptr(out);
	args[2] = lv2_ptr(line);
	if (LV2_CALL(0, "rsp", sys_spu_initialize, 1, 0))
		check_failed++;
	else
		for (i = 0; i < sizeof programs / sizeof programs[0]; i++)
			one(i);
	check_end("spursp");
}
