/* spurtask.c - a whole task of the N64's RSP run by an SPU, from its first instruction to its last, as a script says
 * (spurtaskcode.lisp): the words that the PPU changes before each run, then the run, then the sum of what came back. All of
 * it TIMES times; the times are of the SPU's decrementer, for the runs alone and with both DMAs.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "spujob.h"
#include "spurtaskcode.h"

#define TIMES 20u

static uint32_t sum(void)
{
	uint32_t p, at, w, s = 0;

	for (p = 0; p < sizeof seen / sizeof seen[0]; p++)
		for (at = seen[p][0]; at < seen[p][1]; at += 4) {
			__builtin_memcpy(&w, out + at, 4);
			s += w * ((2 * (at >> 2) + 1) * 0x9E3779B1u);
		}
	return s;
}

/* the task once -> how many runs came back wrong; *RUN and *ALL grow by its ticks */
static uint32_t once(uint64_t *run, uint64_t *all)
{
	const uint32_t *s = script;
	uint32_t i, n, program, now = ~0u, bad = 0, ok = 1;

	for (i = 0; i < PAGES; i++)
		in[i] = 0;
	for (i = 0; i < SCRIPT_RUNS; i++) {
		program = *s++;
		if (program != now) {
			if (now != ~0u)
				job_end(1);
			now = program;
			if (!job_begin(&programs[program]))
				return 1;
		}
		for (n = *s++; n; n--, s += 2)
			__builtin_memcpy(in + 4 * s[0], &s[1], 4);
		ok = job(RUN);
		CHECK(ok, i);
		if (!ok)
			break;
		*run += line[33];
		*all += line[34];
		if (sum() != *s++ && !bad++) {
			lv2_puts("the first wrong run: ");
			CTIL_N(host_write_udec)(i);
			lv2_putc('\n');
		}
		for (n = 0; n < sizeof seen / sizeof seen[0]; n++)
			__builtin_memcpy(in + seen[n][0], out + seen[n][0], seen[n][1] - seen[n][0]);
	}
	job_end(ok);
	return bad + !ok;
}

static void say(const char *what, uint64_t ticks, const char *unit)
{
	lv2_puts(what);
	CTIL_N(host_write_udec)(ticks);
	lv2_puts(unit);
}

void CTIL_N(main)(void)
{
	uint64_t run, all, least = ~0ull, sum_run = 0, sum_all = 0;
	uint32_t i, bad = 0;

	if (LV2_CALL(0, "rsp", sys_spu_initialize, 1, 0))
		check_failed++;
	else
		for (i = 0; i < TIMES && !bad; i++) {
			run = all = 0;
			bad = once(&run, &all);
			CHECK(!bad, bad);
			sum_run += run;
			sum_all += all;
			if (run < least)
				least = run;
		}
	if (!check_failed) {
		say("task: ", TASK_INSNS, " instructions of the RSP");
		say(" in ", SCRIPT_RUNS, " runs");
		say(", ", sum_run * 1000000u / lv2_tick_hz / TIMES, " us of the SPU");
		say(" (least ", least * 1000000u / lv2_tick_hz, ")");
		say(", ", sum_all * 1000000u / lv2_tick_hz / TIMES, " us with both DMAs\n");
	}
	check_end("spurtask");
}
