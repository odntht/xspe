/* codelv2.c - the recompiler's code cache on LV2 (src/rec/hosts.lisp), in a build that recompiles.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * LV2 gives a program no memory that may run. The code is written into the program's own code segment, whose end the
 * linker script leaves free (lv2.ld, .codecache): PS3HEN maps every program's code segment writable as well (its
 * payload/modulespatch.c, pre_map_process_memory), and a console runs what is written there, and what is written over it
 * (system software 4.92, 2026-12-22). Without that a kit would end at its first block, by LV2's hand: LV2 says of a page
 * whether it may be written, so a kit asks at its start (lv2_code_kept) and interprets where it may not.
 *
 * Code is written where it runs. After each write it is made visible: dcbst on its lines, sync, icbi on its lines, sync,
 * isync, the last for this thread alone: the one that runs blocks here (CTIL_ONE_THREAD). A link between blocks changes
 * data only. The PC's cache, whose rules these functions keep, is unix.c's.
 */
#include "chainrec.h"
#include "lv2.h"
#include "lv2core.h"
#include "lv2parts.h" /* CTIL_LV2_CODE_MIB, the build's (cmake/lv2mem.cmake) */

enum {
	CODE_BYTES = CTIL_LV2_CODE_MIB << 20, /* the Lisp's +code-size+: all of it is the blocks' (rec-full-cause counts so) */
	CODE_LINKS = 1 << 16,           /* +code-links+ with rec-small */
	STUB_BYTES = 4096,              /* the stubs, behind the blocks: no reset takes them */
	LINE = 128
};
#define CODE_FULL 0xFFFFFFFFu

/* the size of .codecache: CODE_BYTES and STUB_BYTES */
#define TEXT_OF(x) #x
#define TEXT(x) TEXT_OF(x)
__asm__(".globl lv2_code_bytes\n.set lv2_code_bytes, (" TEXT(CTIL_LV2_CODE_MIB) " << 20) + 4096\n");
_Static_assert(STUB_BYTES == 4096, "lv2_code_bytes is the region and the stubs");
extern uint8_t lv2_codecache[], lv2_codecache_end[];

static uint32_t used, resets, stubs;

/* whether the system keeps the region from being written: LV2's own word for its page. A console with PS3HEN calls the code
 * writable and a program's constants not (4.92, 2026-12-23); no console without it was asked. An answer that is an error
 * is said, and counts as no. LV2_CODE_ASKED: a test asks about a constant, which every console keeps */
#ifndef LV2_CODE_ASKED
#define LV2_CODE_ASKED lv2_codecache
#endif
#define PROT_READ_ONLY 0x80000u
int lv2_code_kept(void)
{
	struct {
		uint64_t prot, right;
		uint32_t page, pad;
	} a = { 0, 0, 0, 0 };
	LV2_CALL(0, "whether code may be written", sys_memory_get_page_attribute, (uint32_t)(uintptr_t)LV2_CODE_ASKED,
		 lv2_ptr(&a));
	return (a.prot & PROT_READ_ONLY) != 0;
}

/* the N bytes of BUF at region offset AT, ready to run */
static void put(uint32_t at, const uint8_t *buf, uint32_t n)
{
	uint8_t *to = lv2_codecache + at, *p;
	uint32_t i;
	for (i = 0; i < n; i++)
		to[i] = buf[i];
	for (p = to - (at % LINE); p < to + n; p += LINE)
		__asm__ __volatile__("dcbst 0,%0" : : "r"(p) : "memory");
	__asm__ __volatile__("sync" : : : "memory");
	for (p = to - (at % LINE); p < to + n; p += LINE)
		__asm__ __volatile__("icbi 0,%0" : : "r"(p) : "memory");
	__asm__ __volatile__("sync\n\tisync" : : : "memory");
}

void CTIL_N(host_code_reset)(void)
{
	used = 0;
	resets++;
}

uint32_t CTIL_N(host_code_used)(void) { return used; }
uint32_t CTIL_N(host_code_resets)(void) { return resets; }
uint64_t CTIL_N(host_code_base)(void) { return (uint64_t)(uintptr_t)lv2_codecache; }

uint32_t CTIL_N(host_code_commit)(const uint8_t *buf, uint32_t len)
{
	uint32_t at = used; /* on 16 bytes, as unix.c counts it: the recompiler asks USED + LEN before it gives a block */
	if ((uint64_t)at + len > CODE_BYTES)
		return CODE_FULL;
	put(at, buf, len);
	used = (at + len + 15u) & ~15u;
	return at;
}

uint64_t CTIL_N(host_code_stub)(const uint8_t *buf, uint32_t len)
{
	uint32_t at = CODE_BYTES + ((stubs + 15u) & ~15u);
	if ((uint64_t)at + len > CODE_BYTES + STUB_BYTES)
		CTIL_N(trap)("the code stubs are full", "host_code_stub");
	put(at, buf, len);
	stubs = at + len - CODE_BYTES;
	return (uint64_t)(uintptr_t)(lv2_codecache + at);
}

/* ---- links between blocks: unix.c has the words of both structures, which the blocks' code reads ---- */

struct code_link {
	uint64_t entry, pc;
	uint32_t len, taken;
	uint64_t epoch;
};
_Static_assert(sizeof(struct code_link) == 32, "a link cell is 32 bytes");
static struct code_link links[CODE_LINKS];

static struct {
	uint32_t total, left;
	uint64_t last;
	uint32_t native, pending_cell;
	uint64_t pending_pc;
	uint32_t pending_gen, probed, inst, unused;
	uint64_t stamps;
} chain = { .pending_cell = CODE_FULL };
CTIL_CHAIN_LAYOUT(__typeof__(chain));

uint64_t CTIL_N(host_code_link_at)(uint32_t cell)
{
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link_at)");
	return (uint64_t)(uintptr_t)&links[cell];
}

void CTIL_N(host_code_link)(uint32_t cell, uint32_t entry, uint64_t pc, uint32_t len)
{
	struct code_link *l;
	CTIL_CHECK(cell < CODE_LINKS, "link cell out of range", "CTIL_N(host_code_link)");
	l = &links[cell];
	l->entry = entry == CODE_FULL ? 0 : (uint64_t)(uintptr_t)(lv2_codecache + entry);
	l->pc = pc;
	l->len = len;
	l->taken = entry != CODE_FULL;
}

/* the reference's mark of a cell whose exit probes: nothing to keep here */
void CTIL_N(host_code_link_probe_set)(uint32_t cell, uint8_t v) { (void)cell, (void)v; }

uint32_t CTIL_N(host_code_unlink)(uint64_t lo, uint64_t hi, uint32_t n)
{
	uint32_t c, k = 0;
	CTIL_CHECK(n <= CODE_LINKS, "link cells out of range", "CTIL_N(host_code_unlink)");
	for (c = 0; c < n; c++)
		if (links[c].entry && links[c].pc >= lo && links[c].pc < hi) {
			CTIL_N(host_code_link)(c, CODE_FULL, 0, 0);
			k++;
		}
	return k;
}

uint32_t CTIL_N(host_code_run)(uint32_t entry, void *cpu)
{
	uint32_t (*block)(void *, uint8_t *) = (uint32_t (*)(void *, uint8_t *))(uintptr_t)(lv2_codecache + entry);
	return block(cpu, CTIL_N(mem));
}

uint32_t CTIL_N(host_code_run_rsp)(uint32_t entry, void *cpu)
{
	return CTIL_N(host_code_run)(entry, cpu);
}

uint32_t CTIL_N(host_code_run_vu)(uint32_t entry, void *cpu)
{
	return CTIL_N(host_code_run)(entry, cpu);
}

uint32_t CTIL_N(host_code_run_chain)(uint32_t entry, void *cpu, uint32_t left)
{
	uint32_t (*block)(void *, uint8_t *, void *) = (uint32_t (*)(void *, uint8_t *, void *))(uintptr_t)(lv2_codecache + entry);
	chain.total = chain.native = chain.probed = 0;
	chain.left = left;
	chain.last = 0;
	return block(cpu, CTIL_N(mem), &chain);
}

uint32_t CTIL_N(host_code_chain_probed)(void) { return chain.probed; }
uint32_t CTIL_N(host_code_chain_native)(void) { return chain.native; }

uint32_t CTIL_N(host_code_last_cell)(void)
{
	return chain.last ? (uint32_t)((struct code_link *)(uintptr_t)chain.last - links) : CODE_FULL;
}

void CTIL_N(host_rec_pending_set)(uint32_t cell, uint64_t pc, uint32_t gen)
{
	chain.pending_cell = cell;
	chain.pending_pc = pc;
	chain.pending_gen = gen;
}
uint32_t CTIL_N(host_rec_pending_cell)(void) { return chain.pending_cell; }
uint64_t CTIL_N(host_rec_pending_pc)(void) { return chain.pending_pc; }
uint32_t CTIL_N(host_rec_pending_gen)(void) { return chain.pending_gen; }

/* ---- one thread: no lock, and its counters are the sum ---- */

struct CTIL_N(rec_counts) CTIL_N(rec_counts_mine);
struct CTIL_N(lcode_thread) CTIL_N(lcode_mine);
uint8_t CTIL_N(host_rec_lock)(void) { return 0; }
void CTIL_N(host_rec_unlock)(void) { }
void CTIL_N(rec_counts_join)(void) { CTIL_N(rec_counts_mine).joined = 1; }
struct CTIL_N(rec_counts) *CTIL_N(rec_counts_here)(void) { return &CTIL_N(rec_counts_mine); }
uint64_t CTIL_N(host_rec_count)(uint32_t k)
{
	CTIL_CHECK(k < REC_COUNTS, "counter out of range", "CTIL_N(host_rec_count)");
	return CTIL_N(rec_counts_mine).n[k];
}
