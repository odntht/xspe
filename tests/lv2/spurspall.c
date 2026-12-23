/* spurspall.c - every instruction of the N64's RSP on an SPU: sixteen words of each, from eight states each, what comes back
 * against a sum of what the RSP's own executor makes of the same start (spurspallcode.lisp). A line says how many of an
 * instruction's runs ended otherwise, which was the first, and what a run takes.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "spujob.h"

struct insn {
	struct program program;
	const uint32_t *want;
	uint32_t first; /* the state of its first run; the next run has the next */
};
#include "spurspallcode.h"

#define WORDS 16u
#define EACH 8u

static void put(uint32_t at, uint32_t v)
{
	uint8_t *p = in + 4096 + at;

	p[0] = (uint8_t)(v >> 24);
	p[1] = (uint8_t)(v >> 16);
	p[2] = (uint8_t)(v >> 8);
	p[3] = (uint8_t)v;
}

/* the words FROM to TO of what came back, each times its own odd number */
static uint32_t sum(uint32_t from, uint32_t to)
{
	uint32_t at, w, s = 0;

	for (at = from; at < to; at += 4) {
		__builtin_memcpy(&w, out + at, 4);
		s += w * ((2 * (at >> 2) + 1) * 0x9E3779B1u);
	}
	return s;
}

static void one(const struct insn *n)
{
	uint32_t i, k, p, at, pc, got, bad = 0, first = 0;
	uint64_t ticks = 0;

	if (!job_begin(&n->program))
		return;
	for (i = 0; i < WORDS * EACH; i++) {
		const uint8_t *s = all_states[(n->first + i) % STATES];

		for (p = 0; p < sizeof all_seen / sizeof all_seen[0]; p++)
			for (at = all_seen[p][0]; at < all_seen[p][1]; at++)
				in[4096 + at] = *s++;
		pc = 32 * (i / EACH);
		put(AT_PC, pc);
		put(AT_NPC, pc + 4);
		put(AT_NNPC, pc + 4); /* as a step leaves it */
		k = job(RUN);
		CHECK(k, jobs);
		if (!k)
			break;
		ticks += line[33];
		got = sum(0, 4096) + sum(4096 + 0xF84, 4096 + 0xF8C);
		for (p = 0; p < sizeof all_seen / sizeof all_seen[0]; p++)
			got += sum(4096 + all_seen[p][0], 4096 + all_seen[p][1]);
		if (got != n->want[i] && !bad++)
			first = i;
	}
	job_end(i == WORDS * EACH);
	lv2_puts("insn ");
	lv2_puts(n->program.name);
	lv2_puts(" runs ");
	CTIL_N(host_write_udec)(i);
	lv2_puts(" wrong ");
	CTIL_N(host_write_udec)(bad);
	lv2_puts(" ns ");
	CTIL_N(host_write_udec)(i ? ticks * 1000000000u / lv2_tick_hz / i : 0);
	if (bad) {
		lv2_puts(" first word ");
		CTIL_N(host_write_udec)(first / EACH);
		lv2_puts(" state ");
		CTIL_N(host_write_udec)((n->first + first) % STATES);
		check_failed++;
	}
	lv2_putc('\n');
}

void CTIL_N(main)(void)
{
	uint32_t i;

	for (i = 0; i < 4096; i++)
		in[i] = all_dmem[i];
	put(0xF80, 100000); /* as many instructions as it likes */
	if (LV2_CALL(0, "rsp", sys_spu_initialize, 1, 0))
		check_failed++;
	else
		for (i = 0; i < sizeof insns / sizeof insns[0]; i++)
			one(&insns[i]);
	check_end("spurspall");
}
