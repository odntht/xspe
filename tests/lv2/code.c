/* code.c - the recompiler's code cache on LV2 (codelv2.c): a block written into the program's own code segment runs, and
 * so does one written over it; a stub outlives a reset; the region fills and says so. The blocks here are PowerPC
 * words, called as a recompiled block is: (cpu, memory, chain) -> r3.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"

/* li r3,N; blr */
static uint32_t commit(uint32_t n, uint32_t pad)
{
	uint32_t w[64] = { 0 }, i;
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
	/* 16 MiB, 256 bytes a block, to the last byte: what the recompiler lets in goes in, the last one runs, and the stub
	 * behind it too */
	CTIL_N(host_code_reset)();
	for (n = 0; (b = commit(n & 0x7FFF, 62)) != 0xFFFFFFFFu; n++)
		a = b;
	CHECK(n == 65536 && CTIL_N(host_code_used)() == 16u << 20, n);
	CHECK(run(a) == ((n - 1) & 0x7FFF), run(a));
	CHECK(fn() == 0x55, 0);
	check_end("code");
}
