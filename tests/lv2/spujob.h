/* spujob.h - an SPU thread that runs a program of the N64's RSP as often as the PPU asks (spujob.lisp): its image is two
 * segments, the program and the code that takes jobs; IN goes to its local store and OUT comes back by DMA.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#pragma once
#include "check.h"

#define PAGES 8192u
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

/* a program: its words and where they go in the local store, the code that takes jobs the same */
struct program {
	const char *name;
	const uint32_t *jobs, *code;
	uint32_t jobs_ls, jobs_bytes, code_ls, code_bytes;
};

/* start P's thread -> 0 when LV2 refuses */
static int job_begin(const struct program *p)
{
	segments[0].type = segments[1].type = 1; /* copies */
	segments[0].ls = p->code_ls;
	segments[0].size = p->code_bytes;
	segments[0].from = lv2_ptr(p->code);
	segments[1].ls = p->jobs_ls;
	segments[1].size = p->jobs_bytes;
	segments[1].from = lv2_ptr(p->jobs);
	image.entry = p->jobs_ls;
	image.segments = lv2_ptr(segments);
	image.count = 2;
	line[0] = line[32] = jobs = 0;
	group_attr[0] = thread_attr[1] = 4;
	group_attr[1] = thread_attr[0] = lv2_ptr("rsp");
	args[0] = lv2_ptr(in);
	args[1] = lv2_ptr(out);
	args[2] = lv2_ptr(line);
	if (LV2_CALL(0, "rsp", sys_spu_thread_group_create, lv2_ptr(&group), 1, 100, lv2_ptr(group_attr)) ||
	    LV2_CALL(0, "rsp", sys_spu_thread_initialize, lv2_ptr(&thread), group, 0, lv2_ptr(&image), lv2_ptr(thread_attr),
		     lv2_ptr(args)) ||
	    LV2_CALL(0, "rsp", sys_spu_thread_group_start, group)) {
		check_failed++;
		return 0;
	}
	return 1;
}

/* end the thread; ALIVE: it has answered so far, so it is asked to */
static void job_end(int alive)
{
	uint32_t cause = 0, status = 0, got = 0, word = ++jobs << 2 | END;

	if (!alive) {
		LV2_CALL(0, "rsp", sys_spu_thread_group_terminate, group, 1);
	} else {
		__asm__ __volatile__("sync" : : : "memory");
		line[0] = word;
		LV2_CALL(0, "the end", sys_spu_thread_group_join, group, lv2_ptr(&cause), lv2_ptr(&status));
		LV2_CALL(0, "the end", sys_spu_thread_get_exit_status, thread, lv2_ptr(&got));
		CHECK(got == word, got);
	}
	LV2_CALL(0, "rsp", sys_spu_thread_group_destroy, group);
}
