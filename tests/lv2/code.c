/* code.c - the recompiler's code cache on LV2 (codelv2.c): a block written into the program's own code segment runs, and
 * so does one written over it; a stub outlives a reset; the region fills and says so. The blocks here are PowerPC
 * words, called as a recompiled block is: (cpu, memory, chain) -> r3.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"
#include "lv2parts.h" /* CTIL_LV2_CODE_MIB, the region that this program is built with */

/* li r3,N; blr */
static uint32_t commit(uint32_t n, uint32_t pad)
{
	uint32_t w[256] = { 0 }, i;
	for (i = 0; i < pad; i++)
		w[i] = 0x60000000u;     /* nop */
	w[pad] = 0x38600000u | n;
	w[pad + 1] = 0x4E800020u;
	return CTIL_N(host_code_commit)((const uint8_t *)w, (pad + 2) * 4);
}

static uint32_t run(uint32_t at) { return CTIL_N(host_code_run_chain)(at, 0, 100); }

void CTIL_N(main)(void)
{
	/* std r5,0(r3): the chain's address to where CPU points; lwz r3,4(r5): its budget; blr */
	static const uint32_t chain[] = { 0xF8A30000u, 0x80650004u, 0x4E800020u };
	uint32_t a, b, c, i, n = 0;
	uint64_t at = 0, stub, (*fn)(void);
	a = commit(11, 0);
	b = commit(22, 1);              /* over the end of a's 16 bytes, in the same cache line */
	c = commit(33, 40);             /* over two lines */
	CHECK(a == 0 && b == 16 && c == 32, b);
	CHECK(CTIL_N(host_code_used)() == 208, CTIL_N(host_code_used)()); /* 32 + 168 bytes, up to the next 16 */
	CHECK(run(a) == 11, run(a));
	CHECK(run(b) == 22, run(b));
	CHECK(run(c) == 33, run(c));
	CHECK(run(a) == 11, run(a));
	stub = CTIL_N(host_code_stub)((const uint8_t *)(const uint32_t[]){ 0x38600055u, 0x4E800020u }, 8);
	CTIL_N(host_code_reset)();
	CHECK(CTIL_N(host_code_used)() == 0 && CTIL_N(host_code_resets)() == 1, CTIL_N(host_code_used)());
	/* written over what has just run */
	for (i = 0; i < 100; i++) {
		CTIL_N(host_code_reset)();
		a = commit(1000 + i, i % 40);
		n += run(a) != 1000 + i;
	}
	CHECK(n == 0, n);
	fn = (uint64_t (*)(void))(uintptr_t)stub;
	CHECK(fn() == 0x55, 0);
	/* the chain record, and a cell */
	a = CTIL_N(host_code_commit)((const uint8_t *)chain, sizeof chain);
	CHECK(CTIL_N(host_code_run_chain)(a, &at, 77) == 77, 77);
	CHECK(at != 0 && CTIL_N(host_code_last_cell)() == 0xFFFFFFFFu, CTIL_N(host_code_last_cell)());
	CTIL_N(host_code_link)(5, a, 0x123456789ull, 9);
	CHECK(*(uint64_t *)(uintptr_t)CTIL_N(host_code_link_at)(5) == CTIL_N(host_code_base)() + a, a);
	CHECK(CTIL_N(host_code_link_at)(6) - CTIL_N(host_code_link_at)(5) == 32, 32);
	CTIL_N(host_code_link)(5, 0xFFFFFFFFu, 0, 0);
	CHECK(*(uint64_t *)(uintptr_t)CTIL_N(host_code_link_at)(5) == 0, 0);
	/* the whole region, 1 KiB a block, to the last byte: what the recompiler lets in goes in, the last one runs, and the
	 * stub behind it too. The first block goes to the last through a cell, as blocks do: from 32 MiB on no relative
	 * branch gets there */
	CTIL_N(host_code_reset)();
	at = CTIL_N(host_code_link_at)(7);
	CHECK(at >> 32 == 0, at);
	{
		/* lis r4,hi; ori r4,r4,lo; ld r4,0(r4); mtctr r4; bctr */
		uint32_t w[256] = { 0x3C800000u | (uint32_t)at >> 16, 0x60840000u | ((uint32_t)at & 0xFFFFu), 0xE8840000u, 0x7C8903A6u,
				    0x4E800420u };
		c = CTIL_N(host_code_commit)((const uint8_t *)w, sizeof w);
	}
	for (n = 1; (b = commit(n & 0x7FFF, 254)) != 0xFFFFFFFFu; n++)
		a = b;
	CHECK(n == CTIL_LV2_CODE_MIB * 1024u && CTIL_N(host_code_used)() == CTIL_LV2_CODE_MIB * 1048576u, n);
	CHECK(run(a) == ((n - 1) & 0x7FFF), run(a));
	CTIL_N(host_code_link)(7, a, 0, 0);
	CHECK(c == 0 && a == (n - 1) * 1024u && run(c) == ((n - 1) & 0x7FFF), run(c));
	CHECK(fn() == 0x55, 0);
	check_end("code");
}
