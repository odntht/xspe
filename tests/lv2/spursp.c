/* spursp.c - a program of the N64's RSP run by an SPU: its state and its DMEM go to the local store by DMA, the RSP's code
 * is there in the SPU's words, and what comes back is compared, byte for byte, with what the RSP's own executor makes of
 * the same start (spurspcode.lisp). It runs RUNS times from the same start; the times are of the SPU's decrementer.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "spujob.h"
#include "spurspcode.h"

#define RUNS 500u

/* the word of the run's own answer at OFF behind the state: how it ended (src/rec/genspu.lisp) */
static uint32_t said(uint32_t off)
{
	const uint8_t *p = out + 4096 + 0xF80 + off;

	return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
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
	uint32_t i, k, bad = 0, word;
	uint64_t run = 0, all = 0, least = ~0ull;

	if (!job_begin(&programs[p]))
		return;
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
	if (k) {
		lv2_puts("rsp: ");
		CTIL_N(host_write_udec)(RSP_INSNS);
		say_time(" instructions in ", run, RUNS);
		say_time(", least ", least, 1);
		say_time(", with both DMAs ", all, RUNS);
		lv2_putc('\n');
	}
	job_end(k);
}

void CTIL_N(main)(void)
{
	uint32_t i;

	for (i = 0; i < PAGES; i++)
		in[i] = rsp_start[i];
	if (LV2_CALL(0, "rsp", sys_spu_initialize, 1, 0))
		check_failed++;
	else
		for (i = 0; i < sizeof programs / sizeof programs[0]; i++)
			one(i);
	check_end("spursp");
}
