/* lv2sc.h - LV2's calls and what the kit and LV2 say to each other: syscalls, descriptors, the process parameters.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The kit is ELFv2 code (cmake/lv2plat.cmake), and LV2 and the firmware's modules are ELFv1 code of 32-bit
 * addresses, so the two meet only here:
 *   - a syscall: the number in r11, the arguments in r3 to r10, sc, the results from r3 on (LV2_SC, lv2_sc_regs).
 *     The numbers are LV2_NR_<name> of <build>/gen/lv2nums.h, made from src/os/lv2/svc.lisp
 *     (tools/lv2/lv2nums.lisp): a call that it does not declare does not compile, nor one with another number of
 *     arguments than its declaration's
 *   - a function LV2 or a module calls (the entry, a thread's, a callback) is given as a descriptor in memory, its
 *     code's address and its TOC, 32 bits each (LV2_OPD)
 *   - an address LV2 writes to memory is 32 bits (lv2_ptr)
 * A module's function (a descriptor of theirs) is called with a frame of ELFv1's: 48 bytes of links and the 64 of
 * the parameters' save area below them, which ELFv2 callers do not leave.
 * What a syscall keeps is [PSL1GHT]'s list, ppu/include/ppu-lv2.h.
 */
#ifndef CTIL_LV2SC_H
#define CTIL_LV2SC_H

#include <stdint.h>

#include "lv2nums.h"

#if !defined(__powerpc64__) || !defined(_CALL_ELF) || _CALL_ELF != 2 || __BYTE_ORDER__ != __ORDER_BIG_ENDIAN__
#error "the lv2 resolute is big-endian 64-bit PowerPC code of the ELFv2 ABI (cmake/lv2plat.cmake)"
#endif

/* LV2's calls answer 0 or an error, 0x8001xxxx in the low 32 bits, sign-extended; some a value of 64 bits */
struct lv2_regs {
	uint64_t r3, r4, r5, r6, r7, r8, r9, r10;
};

/* syscall NR with R's registers, the results in R: sys_event_queue_receive gives an event's words in r4 to r7 */
static inline __attribute__((always_inline)) void lv2_sc_regs(uint64_t nr, struct lv2_regs *r)
{
	register uint64_t n __asm__("r11") = nr;
	register uint64_t a __asm__("r3") = r->r3;
	register uint64_t b __asm__("r4") = r->r4;
	register uint64_t c __asm__("r5") = r->r5;
	register uint64_t d __asm__("r6") = r->r6;
	register uint64_t e __asm__("r7") = r->r7;
	register uint64_t f __asm__("r8") = r->r8;
	register uint64_t g __asm__("r9") = r->r9;
	register uint64_t h __asm__("r10") = r->r10;
	__asm__ __volatile__("sc"
			     : "+r"(n), "+r"(a), "+r"(b), "+r"(c), "+r"(d), "+r"(e), "+r"(f), "+r"(g), "+r"(h)
			     :
			     : "r0", "r12", "lr", "ctr", "xer", "cr0", "cr1", "cr5", "cr6", "cr7", "memory");
	r->r3 = a;
	r->r4 = b;
	r->r5 = c;
	r->r6 = d;
	r->r7 = e;
	r->r8 = f;
	r->r9 = g;
	r->r10 = h;
}

static inline __attribute__((always_inline)) int64_t lv2_sc(uint64_t nr, uint64_t a, uint64_t b, uint64_t c, uint64_t d,
							     uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{
	struct lv2_regs r = { a, b, c, d, e, f, g, h };

	lv2_sc_regs(nr, &r);
	return (int64_t)r.r3;
}

/* LV2_SC(sys_tty_write, 0, lv2_ptr(s), n, lv2_ptr(&done)): the call by its name and all its arguments, none to
 * 8, each an integer; a pointer goes through lv2_ptr */
#define LV2_SC(...) LV2_SC_(LV2_COUNT(__VA_ARGS__, 8, 7, 6, 5, 4, 3, 2, 1, 0, 0), __VA_ARGS__, 0, 0, 0, 0, 0, 0, 0, 0)
#define LV2_COUNT(name, a, b, c, d, e, f, g, h, n, ...) n
#define LV2_SC_(n, name, a, b, c, d, e, f, g, h, ...)                                                           \
	__extension__({                                                                                         \
		_Static_assert(LV2_ARGS_##name == (n),                                                          \
			       #name " takes another number of arguments (src/os/lv2/svc.lisp)");               \
		lv2_sc(LV2_NR_##name, (uint64_t)(a), (uint64_t)(b), (uint64_t)(c), (uint64_t)(d), (uint64_t)(e), \
		       (uint64_t)(f), (uint64_t)(g), (uint64_t)(h));                                            \
	})

/* the 32-bit address of P: every address of an LV2 process is below 4 GiB */
static inline uint32_t lv2_ptr(const volatile void *p) { return (uint32_t)(uintptr_t)p; }

/* a descriptor as LV2 and its modules read one */
struct lv2_opd {
	uint32_t code, toc;
};

/* LV2_OPD(opd, fn): the descriptor OPD of the kit's function FN, for LV2 or a module to call. Its code is a branch
 * to FN: an ELFv2 function's address is an entry that takes its own address in r12, which these callers do not
 * give; the linker takes the branch to the entry after that one, whose r2 is the descriptor's. FN is a global
 * name, or a static one marked used */
#define LV2_OPD(opd, fn)                                                                                         \
	__asm__(".pushsection .text.lv2opd,\"ax\",@progbits\n"                                                   \
		".balign 4\n"                                                                                    \
		".L" #opd "_code:\n"                                                                             \
		"b " #fn "\n"                                                                                    \
		".popsection\n"                                                                                  \
		".pushsection .rodata.lv2opd,\"a\",@progbits\n"                                                  \
		".balign 8\n"                                                                                    \
		".globl " #opd "\n"                                                                              \
		".type " #opd ",@object\n"                                                                       \
		".size " #opd ",8\n" #opd ":\n"                                                                  \
		".long .L" #opd "_code\n"                                                                        \
		".long .TOC.\n"                                                                                  \
		".popsection\n");                                                                                \
	extern const struct lv2_opd opd

/* the process parameters LV2 reads before it starts the process (src/sys/ps3/loader/elf.lisp has the reader) */
struct lv2_proc_param {
	uint32_t size, magic, version, sdk_version;
	int32_t prio;
	uint32_t stack, malloc_page, ppc_seg;
};

/* the process ends with STATUS, every thread with it */
static inline __attribute__((noreturn)) void lv2_exit(int32_t status)
{
	for (;;)
		LV2_SC(_sys_process_exit, status, 0, 0);
}

#endif
