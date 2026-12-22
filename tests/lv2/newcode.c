/* newcode.c - a program that writes its own code while other threads run it: the writer makes a function anew, a block
 * store, sync, icbi, sync and isync after it, and then says which one it is. No caller may get an older one than it was
 * told of, and the function beside it, in the same cache line and called all the time, stays what it was. Every few
 * turns the writer also flushes lines that hold no code, as a program does that writes much of it.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"

#define TURNS 2000u
#define CALLERS 2u
#define LINE 128u
#define LI_R3 0x38600000u
#define BLR 0x4E800020u
#define BESIDE 0x1111u

static uint32_t code[2 * LINE / 4] __attribute__((aligned(128)));
static uint8_t plain[32 * LINE] __attribute__((aligned(128)));
static volatile uint32_t told, over, calls[CALLERS];
static uint32_t old[CALLERS], beside[CALLERS], given[CALLERS];

static void flush(const void *p)
{
	__asm__ __volatile__("dcbst 0,%0\n\tsync\n\ticbi 0,%0\n\tsync\n\tisync" : : "r"(p) : "memory");
}

static uint32_t call(const uint32_t *at)
{
	uint32_t v;

	__asm__ __volatile__("mtctr %1\n\tbctrl\n\tmr %0,3" : "=r"(v) : "r"(at) : "r3", "ctr", "lr", "memory");
	return v;
}

static void caller(void *arg)
{
	uint32_t id = *(const uint32_t *)arg, last = 0;

	while (!over) {
		uint32_t least = told, v;

		/* what was told is read before the code is fetched */
		__asm__ __volatile__("cmpw %0,%0\n\tbne- 1f\n1:\tisync" : : "r"(least) : "cr0", "memory");
		v = call(code);
		old[id] += v < least || v > TURNS;
		given[id] += v != last;
		last = v;
		beside[id] += call(code + 8) != BESIDE;
		if (++calls[id] % 64 == 0) /* threads of one priority take no turns by themselves */
			LV2_SC(sys_timer_usleep, 20);
	}
}

static void writer(void *arg)
{
	uint32_t k, i;

	(void)arg;
	for (k = 1; k <= TURNS; k++) {
		code[0] = LI_R3 | k;
		flush(code);
		told = k;
		if (k % 8 == 0)
			for (i = 0; i < sizeof plain; i += LINE)
				flush(plain + i);
		if (k % 16 == 0) { /* every caller comes by */
			uint32_t was[CALLERS];

			for (i = 0; i < CALLERS; i++)
				was[i] = calls[i];
			for (i = 0; i < CALLERS; i++)
				while (calls[i] - was[i] < 2)
					LV2_SC(sys_timer_usleep, 50);
		}
	}
	over = 1;
}

void CTIL_N(main)(void)
{
	static uint32_t arg[CALLERS];
	uint64_t id[CALLERS + 1];
	uint32_t i;
	int64_t r;

	code[0] = LI_R3;
	code[1] = BLR;
	code[8] = LI_R3 | BESIDE;
	code[9] = BLR;
	flush(code);
	for (i = 0; i < CALLERS; i++) {
		arg[i] = i;
		r = lv2_thread_start(&id[i], caller, &arg[i], 1000, 0x10000, "caller");
		CHECK(r == 0, r);
	}
	r = lv2_thread_start(&id[CALLERS], writer, NULL, 900, 0x10000, "writer");
	CHECK(r == 0, r);
	for (i = 0; i <= CALLERS; i++) {
		r = lv2_thread_join(id[i]);
		CHECK(r == 0, r);
	}
	for (i = 0; i < CALLERS; i++) {
		CHECK(old[i] == 0, old[i]);
		CHECK(beside[i] == 0, beside[i]);
		CHECK(given[i] >= TURNS / 16, given[i]);
	}
	check_end("newcode");
}
