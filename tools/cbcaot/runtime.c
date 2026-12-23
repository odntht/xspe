/* runtime.c - the C side of a C bitcode program's ahead-of-time runtime (tools/cbcaot/runtime.lisp).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The object cbcaot wrote (src/rec/aot.lisp) holds the image's words, a descriptor of it, the blocks, a
 * 32-bit word per code word naming the block that starts there, a thunk per exported function and the
 * image's home, a page-aligned block of .bss where its exported objects have their names. Here the words
 * are put at their base (the native memory mode: an address of the bitcode is the host's) in one memory
 * mapped there and over the home, so the host and the bitcode read and write the same bytes, before main (a
 * fork's child gets a copy of its own, fork_prepare);
 * a block is found and run (a function (state, membase), membase 0 as the wide space's base is), each host
 * thread gets a slot (a state of runtime.lisp's), and a thunk's call runs its function there.
 *
 * A host may be given the address of a function of the image (a kit hands its recompiler the steps its blocks
 * call) and call it: load writes `call [rip+slot]` (x86-64), `b stub` (AArch64), or `auipc/jr stub` (RV64)
 * over the first word of each function the object lists (cbc_aot_fns: one whose address the code or the data
 * holds), in pages it maps after
 * the image, the slot or stub holding cbc_aot_enter and the function's descriptor; the code's pages are then
 * executable and no longer writable. The address stays the bitcode's own, so the host and the bitcode compare, store and call the same
 * value; an instruction is read from the object's copy of the words, never from there. */
#ifndef _WIN32
#define _GNU_SOURCE /* memfd_create */
#endif
#include <errno.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#define CBCAOT_EXPORT __declspec(dllexport)
#else
#include <pthread.h>
#include <sched.h>
#include <sys/mman.h>
#include <unistd.h>
#define CBCAOT_EXPORT
#endif
#include "runtime.h"
#define CBCAOT_DISPATCH_API CBCAOT_EXPORT
#include "dispatch.h"
#if defined(_WIN32)
#if defined(_MSC_VER)
#include <intrin.h>
#endif
#elif defined(__APPLE__)
#include <crt_externs.h>
#include <fcntl.h>
#include <libkern/OSCacheControl.h>
#include <sys/sysctl.h>
#elif defined(__FreeBSD__)
#include <sys/auxv.h>
#include <sys/sysctl.h>
#elif (defined(__linux__) || defined(__ANDROID__)) && (defined(__GNUC__) || defined(__clang__)) && !defined(__xspe_cc__)
#include <sys/auxv.h>
#endif
#if !defined(_WIN32) && defined(__ANDROID__) && __ANDROID_API__ < 30
/* bionic declares memfd_create from API 30 on (an app of a lower API level, tools/dist/dist.sh's 28); the kernel's
 * call is Linux 3.17's */
#include <linux/memfd.h>
#include <sys/syscall.h>
static int memfd_create(const char *name, unsigned int flags) { return (int)syscall(__NR_memfd_create, name, flags); }
#endif

#if defined(CBCAOT_EXEC) || defined(CBCAOT_SHARED)
/* The runtime of an executable or shared library that cbcaot writes (cbcaot --exec, src/rec/elfexe.lisp;
 * cbcaot_a64 --shared, tools/cbcaot/elfso.lisp): for --exec this file is linked once into cbcaot_exe and
 * cbcaot fills cbc_aot_link; for --shared (libcbcaot_lib_a64.so) cbc_aot_main passes the shared object's
 * relocated cbc_aot_link_table into cbc_aot_shared_main before running the image's entry. */
struct cbc_aot_link_table {
	uint64_t magic; /* "CBCLINK1" */
	const uint8_t *image;
	const uint64_t *desc;
	uint32_t *table;
	const uint8_t *text;
	uint8_t *home;
	const uint64_t *fns;
};
#if defined(__xspe_cc__)
CBCAOT_EXPORT __attribute__((used)) struct cbc_aot_link_table cbc_aot_link = {0x314B4E494C434243ull};
#elif defined(__APPLE__)
CBCAOT_EXPORT __attribute__((used, section("__DATA,__data"))) struct cbc_aot_link_table cbc_aot_link = {
	0x314B4E494C434243ull
};
#else
CBCAOT_EXPORT __attribute__((used, section(".data"))) struct cbc_aot_link_table cbc_aot_link = {0x314B4E494C434243ull};
#endif
#define cbc_aot_image (cbc_aot_link.image)
#define cbc_aot_desc (cbc_aot_link.desc)
#define cbc_aot_table (cbc_aot_link.table)
#define cbc_aot_text (cbc_aot_link.text)
#define cbc_aot_home (cbc_aot_link.home)
#define cbc_aot_fns (cbc_aot_link.fns)
#else
/* the object's (aot.lisp, aot-run) */
extern const uint8_t cbc_aot_image[];
extern const uint64_t cbc_aot_desc[8]; /* base, entry, words, code words, zeroed bytes, TLS size, init, init size */
extern uint32_t cbc_aot_table[];
extern const uint8_t cbc_aot_text[];
extern uint8_t cbc_aot_home[]; /* the image's words and zeroed bytes in whole pages, page-aligned */
/* their number, then each descriptor: the function's address, its signature (the host table's letters) and
 * its name, each ended by a zero, the whole to a multiple of 8 (aot.lisp, aot-fns) */
extern const uint64_t cbc_aot_fns[];
#endif

/* runtime.lisp's entry for a thunk */
uint64_t CTIL_N(aot_call)(uint32_t slot, uint64_t pc, uint64_t sig, uint64_t regs, uint64_t fault);
uint32_t CTIL_N(aot_tls_reset)(uint32_t slot);

#define CBC_AOT_THREADS 256u /* runtime.lisp's +aot-threads+ */
#define CBC_AOT_SIGNAL_SLOT (CBC_AOT_THREADS - 1) /* the state of a signal's handler (signal_run) */

/* the end of a call into the image (runtime.lisp's aot_call): FAULT 1 a run that ended otherwise than by the
 * function's return (said), 2 + 256 * status the program's own end (exit or _Exit below the call) */
static void call_end(uint64_t fault)
{
	if (fault >= 2)
		exit((int)((fault >> 8) & 0xff));
	if (fault)
		exit(3);
}

static void load(void);
static int32_t load_status = -1;
#ifdef _WIN32
static INIT_ONCE load_once = INIT_ONCE_STATIC_INIT;
static BOOL CALLBACK load_once_cb(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	(void)once;
	(void)param;
	(void)ctx;
	load();
	return TRUE;
}
static void ensure_loaded(void) { (void)InitOnceExecuteOnce(&load_once, load_once_cb, NULL, NULL); }
#else
static void signal_run(uint64_t pc, int sig);
static void signal_run_info(uint64_t pc, int sig, uint64_t info, uint64_t uctx);
static int64_t thread_create_run(uint64_t fn, uint64_t arg, int detached);
static int64_t thread_join_run(uint64_t tid, uint64_t *retval);
static int64_t thread_detach_run(uint64_t tid);
static uint64_t thread_self_run(void);
/* the unix resolute's (unix.c): runners for signal handlers and threads in the image */
extern void (*CTIL_N(cbc_signal_hook))(uint64_t pc, int sig);
extern void (*CTIL_N(cbc_siginfo_hook))(uint64_t pc, int sig, uint64_t info, uint64_t uctx);
extern int64_t (*CTIL_N(cbc_thread_create_hook))(uint64_t fn, uint64_t arg, int detached);
extern int64_t (*CTIL_N(cbc_thread_join_hook))(uint64_t tid, uint64_t *retval);
extern int64_t (*CTIL_N(cbc_thread_detach_hook))(uint64_t tid);
extern uint64_t (*CTIL_N(cbc_thread_self_hook))(void);

static pthread_once_t load_once = PTHREAD_ONCE_INIT;
static int image_fd = -1; /* the image's memory, kept for a fork's child (fork_child) */
static void ensure_loaded(void) { pthread_once(&load_once, load); }
#endif

CBCAOT_EXPORT uint64_t cbc_aot_call(const uint8_t *desc, const uint64_t *regs);

/* the way in from a host's call of a function's address: the call [rip+slot] that load wrote there pushed
 * the word's address + 6, which tells the slot, whose second word is the descriptor; then as a thunk
 * (aot.lisp, aot-thunk): rdi to r9 and xmm0 to xmm7 saved below rsp, cbc_aot_call, r0 in rax and xmm0. The
 * pop leaves the host's return address on top, rsp 8 past a multiple of 16, as at any function's start */
#ifdef __xspe_cc__
/* xcc has no inline or top-level assembler (tools/xcc/README.md, R2): emit the identical cbc_aot_enter
 * trampoline into one executable page on first use, embedding cbc_aot_call's 64-bit address as a literal. */
#if defined(__x86_64__)
#define WAY_BYTES 16u /* a slot: cbc_aot_enter, the descriptor */
#elif defined(__aarch64__) || (defined(__riscv) && __riscv_xlen == 64)
#define WAY_BYTES 32u /* a stub: pc-rel load of cbc_aot_enter and branch, then cbc_aot_enter and the descriptor */
#else
#error "cbcaot's runtime has a way in for x86-64, AArch64, and RISC-V 64 only (tools/xcc/README.md, N2)"
#endif

static uint64_t cbc_aot_enter_page;

static uint64_t cbc_aot_enter_addr(void)
{
	uint64_t target = (uint64_t)(uintptr_t)cbc_aot_call;
	void *p;
	size_t n;
#if defined(_WIN32) && defined(__x86_64__)
	/* Win64 x64: pop r11; movslq -4(r11),rax; mov 8(r11,rax),rax; sub $152,rsp; save rcx..r9,0,0,xmm0..xmm3;
	 * mov rax,rcx; lea 32(rsp),rdx; movabs target,r10; call *r10; movq rax,xmm0; add $152,rsp; ret */
	static const uint8_t code[114] = {
		0x41, 0x5B, 0x49, 0x63, 0x43, 0xFC, 0x49, 0x8B, 0x44, 0x03, 0x08, 0x48, 0x81, 0xEC, 0x98, 0x00,
		0x00, 0x00, 0x48, 0x89, 0x4C, 0x24, 0x20, 0x48, 0x89, 0x54, 0x24, 0x28, 0x4C, 0x89, 0x44, 0x24,
		0x30, 0x4C, 0x89, 0x4C, 0x24, 0x38, 0x48, 0xC7, 0x44, 0x24, 0x40, 0x00, 0x00, 0x00, 0x00, 0x48,
		0xC7, 0x44, 0x24, 0x48, 0x00, 0x00, 0x00, 0x00, 0xF2, 0x0F, 0x11, 0x44, 0x24, 0x50, 0xF2, 0x0F,
		0x11, 0x4C, 0x24, 0x58, 0xF2, 0x0F, 0x11, 0x54, 0x24, 0x60, 0xF2, 0x0F, 0x11, 0x5C, 0x24, 0x68,
		0x48, 0x89, 0xC1, 0x48, 0x8D, 0x54, 0x24, 0x20, 0x49, 0xBA, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0x00, 0x00, 0x41, 0xFF, 0xD2, 0x66, 0x48, 0x0F, 0x6E, 0xC0, 0x48, 0x81, 0xC4, 0x98, 0x00, 0x00,
		0x00, 0xC3};
	const size_t patch_off = 0x5A;
#elif defined(__x86_64__)
	/* SysV x86-64: pop r11; movslq -4(r11),rax; mov 8(r11,rax),rax; sub $120,rsp; save rdi..r9,xmm0..xmm7;
	 * mov rax,rdi; mov rsp,rsi; movabs target,r10; call *r10; movq rax,xmm0; add $120,rsp; ret */
	static const uint8_t code[121] = {
		0x41, 0x5B, 0x49, 0x63, 0x43, 0xFC, 0x49, 0x8B, 0x44, 0x03, 0x08, 0x48, 0x83, 0xEC, 0x78, 0x48,
		0x89, 0x3C, 0x24, 0x48, 0x89, 0x74, 0x24, 0x08, 0x48, 0x89, 0x54, 0x24, 0x10, 0x48, 0x89, 0x4C,
		0x24, 0x18, 0x4C, 0x89, 0x44, 0x24, 0x20, 0x4C, 0x89, 0x4C, 0x24, 0x28, 0xF2, 0x0F, 0x11, 0x44,
		0x24, 0x30, 0xF2, 0x0F, 0x11, 0x4C, 0x24, 0x38, 0xF2, 0x0F, 0x11, 0x54, 0x24, 0x40, 0xF2, 0x0F,
		0x11, 0x5C, 0x24, 0x48, 0xF2, 0x0F, 0x11, 0x64, 0x24, 0x50, 0xF2, 0x0F, 0x11, 0x6C, 0x24, 0x58,
		0xF2, 0x0F, 0x11, 0x74, 0x24, 0x60, 0xF2, 0x0F, 0x11, 0x7C, 0x24, 0x68, 0x48, 0x89, 0xC7, 0x48,
		0x89, 0xE6, 0x49, 0xBA, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x41, 0xFF, 0xD2, 0x66,
		0x48, 0x0F, 0x6E, 0xC0, 0x48, 0x83, 0xC4, 0x78, 0xC3};
	const size_t patch_off = 0x64;
#elif defined(__aarch64__)
	/* AAPCS64: save x29,x30,x0..x5,d0..d7; ldr x0,[x17,#24]; add x1,sp,#16; ldr x16,.+20; blr x16;
	 * fmov d0,x0; ldp x29,x30,[sp],#128; ret; .quad target */
	static const uint32_t code[16] = {
		0xA9B87BFDu, 0x910003FDu, 0xA90107E0u, 0xA9020FE2u, 0xA90317E4u, 0x6D0407E0u, 0x6D050FE2u, 0x6D0617E4u,
		0x6D071FE6u, 0xF9400E20u, 0x910043E1u, 0x580000B0u, 0xD63F0200u, 0x9E670000u, 0xA8C87BFDu, 0xD65F03C0u};
	const size_t patch_off = sizeof code;
#else
	/* RV64 LP64D: save ra,s0,a0..a5,fa0..fa7; ld a0,24(t1); addi a1,sp,16; auipc t0,0; ld t0,32(t0);
	 * jalr t0; fmv.d.x fa0,a0; restore ra,s0,sp; ret; .quad target */
	static const uint32_t code[28] = {
		0xF8010113u, 0x00113023u, 0x00813423u, 0x08010413u, 0x00A13823u, 0x00B13C23u, 0x02C13023u, 0x02D13423u,
		0x02E13823u, 0x02F13C23u, 0x04A13027u, 0x04B13427u, 0x04C13827u, 0x04D13C27u, 0x06E13027u, 0x06F13427u,
		0x07013827u, 0x07113C27u, 0x01833503u, 0x01010593u, 0x00000297u, 0x0202B283u, 0x000280E7u, 0xF2050553u,
		0x00013083u, 0x00813403u, 0x08010113u, 0x00008067u};
	const size_t patch_off = sizeof code;
#endif
	if (cbc_aot_enter_page != 0)
		return cbc_aot_enter_page;
	n = patch_off + 8 > sizeof code ? patch_off + 8 : sizeof code;
#ifdef _WIN32
	p = VirtualAlloc(NULL, 4096, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
	if (p == NULL)
		return 0;
#else
	p = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	if (p == MAP_FAILED)
		return 0;
#endif
	memcpy(p, code, sizeof code);
	memcpy((uint8_t *)p + patch_off, &target, 8);
#ifdef _WIN32
	{
		DWORD oldp = 0;
#if defined(__aarch64__)
		FlushInstructionCache(GetCurrentProcess(), p, n);
#endif
		if (!VirtualProtect(p, 4096, PAGE_EXECUTE_READ, &oldp)) {
			VirtualFree(p, 0, MEM_RELEASE);
			return 0;
		}
	}
#else
#if defined(__aarch64__) || (defined(__riscv) && __riscv_xlen == 64)
	__builtin___clear_cache((char *)p, (char *)p + n);
#endif
	if (mprotect(p, 4096, PROT_READ | PROT_EXEC) != 0) {
		munmap(p, 4096);
		return 0;
	}
#endif
	cbc_aot_enter_page = (uint64_t)(uintptr_t)p;
	return cbc_aot_enter_page;
}
#else /* !__xspe_cc__ */
#ifdef _WIN32
void cbc_aot_enter(void);
#else
__attribute__((visibility("hidden"))) void cbc_aot_enter(void);
#endif
#if defined(_WIN32) && defined(__x86_64__)
/* Win64 x64 ABI: 32B shadow space + 112B regs[14] (rcx, rdx, r8, r9, 0, 0, xmm0..xmm3) + 8B align = 152B */
__asm__(".text\n"
	".p2align 4\n"
	".globl cbc_aot_enter\n"
	"cbc_aot_enter:\n"
	"	pop %r11\n"
	"	movslq -4(%r11), %rax\n"
	"	mov 8(%r11,%rax), %rax\n"
	"	sub $152, %rsp\n"
	"	mov %rcx, 32(%rsp)\n"
	"	mov %rdx, 40(%rsp)\n"
	"	mov %r8, 48(%rsp)\n"
	"	mov %r9, 56(%rsp)\n"
	"	movq $0, 64(%rsp)\n"
	"	movq $0, 72(%rsp)\n"
	"	movsd %xmm0, 80(%rsp)\n"
	"	movsd %xmm1, 88(%rsp)\n"
	"	movsd %xmm2, 96(%rsp)\n"
	"	movsd %xmm3, 104(%rsp)\n"
	"	mov %rax, %rcx\n"
	"	lea 32(%rsp), %rdx\n"
	"	call cbc_aot_call\n"
	"	movq %rax, %xmm0\n"
	"	add $152, %rsp\n"
	"	ret\n");
#define WAY_BYTES 16u /* a slot: cbc_aot_enter, the descriptor */
#elif defined(_WIN32) && defined(__aarch64__)
__asm__(".text\n"
	".p2align 4\n"
	".globl cbc_aot_enter\n"
	"cbc_aot_enter:\n"
	"	stp x29, x30, [sp, #-128]!\n"
	"	mov x29, sp\n"
	"	stp x0, x1, [sp, #16]\n"
	"	stp x2, x3, [sp, #32]\n"
	"	stp x4, x5, [sp, #48]\n"
	"	stp d0, d1, [sp, #64]\n"
	"	stp d2, d3, [sp, #80]\n"
	"	stp d4, d5, [sp, #96]\n"
	"	stp d6, d7, [sp, #112]\n"
	"	ldr x0, [x17, #24]\n"
	"	add x1, sp, #16\n"
	"	bl cbc_aot_call\n"
	"	fmov d0, x0\n"
	"	ldp x29, x30, [sp], #128\n"
	"	ret\n");
#define WAY_BYTES 32u /* a stub: adr x17, .; ldr x16, [x17, #16]; br x16; nop; cbc_aot_enter; the descriptor */
#elif defined(__APPLE__) && defined(__x86_64__)
__asm__(".text\n"
	".p2align 4\n"
	".globl _cbc_aot_enter\n"
	".private_extern _cbc_aot_enter\n"
	"_cbc_aot_enter:\n"
	"	pop %r11\n"
	"	movslq -4(%r11), %rax\n"
	"	mov 8(%r11,%rax), %rax\n"
	"	sub $120, %rsp\n"
	"	mov %rdi, 0(%rsp)\n"
	"	mov %rsi, 8(%rsp)\n"
	"	mov %rdx, 16(%rsp)\n"
	"	mov %rcx, 24(%rsp)\n"
	"	mov %r8, 32(%rsp)\n"
	"	mov %r9, 40(%rsp)\n"
	"	movsd %xmm0, 48(%rsp)\n"
	"	movsd %xmm1, 56(%rsp)\n"
	"	movsd %xmm2, 64(%rsp)\n"
	"	movsd %xmm3, 72(%rsp)\n"
	"	movsd %xmm4, 80(%rsp)\n"
	"	movsd %xmm5, 88(%rsp)\n"
	"	movsd %xmm6, 96(%rsp)\n"
	"	movsd %xmm7, 104(%rsp)\n"
	"	mov %rax, %rdi\n"
	"	mov %rsp, %rsi\n"
	"	call _cbc_aot_call\n"
	"	movq %rax, %xmm0\n"
	"	add $120, %rsp\n"
	"	ret\n");
#define WAY_BYTES 16u /* a slot: cbc_aot_enter, the descriptor */
#elif defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
__asm__(".text\n"
	".p2align 4\n"
	".globl _cbc_aot_enter\n"
	".private_extern _cbc_aot_enter\n"
	"_cbc_aot_enter:\n"
	"	stp x29, x30, [sp, #-128]!\n"
	"	mov x29, sp\n"
	"	stp x0, x1, [sp, #16]\n"
	"	stp x2, x3, [sp, #32]\n"
	"	stp x4, x5, [sp, #48]\n"
	"	stp d0, d1, [sp, #64]\n"
	"	stp d2, d3, [sp, #80]\n"
	"	stp d4, d5, [sp, #96]\n"
	"	stp d6, d7, [sp, #112]\n"
	"	ldr x0, [x17, #24]\n"
	"	add x1, sp, #16\n"
	"	bl _cbc_aot_call\n"
	"	fmov d0, x0\n"
	"	ldp x29, x30, [sp], #128\n"
	"	ret\n");
#define WAY_BYTES 32u /* a stub: adr x17, .; ldr x16, [x17, #16]; br x16; nop; cbc_aot_enter; the descriptor */
#elif defined(__x86_64__)
__asm__(".text\n"
	".p2align 4\n"
	".globl cbc_aot_enter\n"
	".hidden cbc_aot_enter\n"
	".type cbc_aot_enter, @function\n"
	"cbc_aot_enter:\n"
	"	pop %r11\n"
	"	movslq -4(%r11), %rax\n"
	"	mov 8(%r11,%rax), %rax\n"
	"	sub $120, %rsp\n"
	"	mov %rdi, 0(%rsp)\n"
	"	mov %rsi, 8(%rsp)\n"
	"	mov %rdx, 16(%rsp)\n"
	"	mov %rcx, 24(%rsp)\n"
	"	mov %r8, 32(%rsp)\n"
	"	mov %r9, 40(%rsp)\n"
	"	movsd %xmm0, 48(%rsp)\n"
	"	movsd %xmm1, 56(%rsp)\n"
	"	movsd %xmm2, 64(%rsp)\n"
	"	movsd %xmm3, 72(%rsp)\n"
	"	movsd %xmm4, 80(%rsp)\n"
	"	movsd %xmm5, 88(%rsp)\n"
	"	movsd %xmm6, 96(%rsp)\n"
	"	movsd %xmm7, 104(%rsp)\n"
	"	mov %rax, %rdi\n"
	"	mov %rsp, %rsi\n"
	"	call cbc_aot_call@PLT\n"
	"	movq %rax, %xmm0\n"
	"	add $120, %rsp\n"
	"	ret\n"
	".size cbc_aot_enter, .-cbc_aot_enter\n");
#define WAY_BYTES 16u /* a slot: cbc_aot_enter, the descriptor */
#elif defined(__aarch64__)
/* AArch64: the `b stub` that load wrote over the function's first word went to its stub (ways_in), whose adr left
 * the stub's address in x17, its descriptor at x17 + 24; then as a thunk (aot.lisp, aot-thunk): x0 to x5
 * and d0 to d7 saved below sp, cbc_aot_call, r0 in x0 and d0. x30 is still the host's return address */
__asm__(".text\n"
	".p2align 4\n"
	".globl cbc_aot_enter\n"
	".hidden cbc_aot_enter\n"
	".type cbc_aot_enter, %function\n"
	"cbc_aot_enter:\n"
	"	stp x29, x30, [sp, #-128]!\n"
	"	mov x29, sp\n"
	"	stp x0, x1, [sp, #16]\n"
	"	stp x2, x3, [sp, #32]\n"
	"	stp x4, x5, [sp, #48]\n"
	"	stp d0, d1, [sp, #64]\n"
	"	stp d2, d3, [sp, #80]\n"
	"	stp d4, d5, [sp, #96]\n"
	"	stp d6, d7, [sp, #112]\n"
	"	ldr x0, [x17, #24]\n"
	"	add x1, sp, #16\n"
	"	bl cbc_aot_call\n"
	"	fmov d0, x0\n"
	"	ldp x29, x30, [sp], #128\n"
	"	ret\n"
	".size cbc_aot_enter, .-cbc_aot_enter\n");
#define WAY_BYTES 32u /* a stub: adr x17, .; ldr x16, [x17, #16]; br x16; nop; cbc_aot_enter; the descriptor */
#elif defined(__riscv) && __riscv_xlen == 64
/* RISC-V 64 (LP64D): `auipc t1, hi20; jr lo12(t1)` over the function's 8-byte first word jumps to its 32-byte
 * stub (`auipc t1, 0; ld t0, 16(t1); jr t0; nop; cbc_aot_enter; desc`), leaving the stub's address in t1 and
 * ra untouched; save a0..a5 and fa0..fa7 (14 words = 112B) + ra/s0 (16B) = 128B, call cbc_aot_call, return
 * in both a0 and fa0 */
__asm__(".text\n"
	".p2align 4\n"
	".globl cbc_aot_enter\n"
	".hidden cbc_aot_enter\n"
	".type cbc_aot_enter, @function\n"
	"cbc_aot_enter:\n"
	"	addi sp, sp, -128\n"
	"	sd ra, 0(sp)\n"
	"	sd s0, 8(sp)\n"
	"	addi s0, sp, 128\n"
	"	sd a0, 16(sp)\n"
	"	sd a1, 24(sp)\n"
	"	sd a2, 32(sp)\n"
	"	sd a3, 40(sp)\n"
	"	sd a4, 48(sp)\n"
	"	sd a5, 56(sp)\n"
	"	fsd fa0, 64(sp)\n"
	"	fsd fa1, 72(sp)\n"
	"	fsd fa2, 80(sp)\n"
	"	fsd fa3, 88(sp)\n"
	"	fsd fa4, 96(sp)\n"
	"	fsd fa5, 104(sp)\n"
	"	fsd fa6, 112(sp)\n"
	"	fsd fa7, 120(sp)\n"
	"	ld a0, 24(t1)\n"
	"	addi a1, sp, 16\n"
	"	call cbc_aot_call@plt\n"
	"	fmv.d.x fa0, a0\n"
	"	ld ra, 0(sp)\n"
	"	ld s0, 8(sp)\n"
	"	addi sp, sp, 128\n"
	"	ret\n"
	".size cbc_aot_enter, .-cbc_aot_enter\n");
#define WAY_BYTES 32u /* a stub: auipc t1, 0; ld t0, 16(t1); jr t0; nop; cbc_aot_enter; the descriptor */
#else
#error "cbcaot's runtime has a way in for x86-64, AArch64, and RISC-V 64 only (tools/xcc/README.md, N2)"
#endif
static uint64_t cbc_aot_enter_addr(void) { return (uint64_t)(uintptr_t)cbc_aot_enter; }
#endif /* __xspe_cc__ */

/* the descriptor after D (cbc_aot_fns) */
static const uint8_t *desc_next(const uint8_t *d)
{
	size_t n = 8 + strlen((const char *)d + 8) + 1;

	n += strlen((const char *)d + n) + 1;
	return d + ((n + 7) & ~(size_t)7);
}

/* the ways in (the comment at the top), in pages at AFTER, past the image's memory at BASE -> 0, or -1
 * after saying why */
static int ways_in(uint64_t base, uint64_t after, int noreplace)
{
	uint64_t n = cbc_aot_fns[0], code = 8 * cbc_aot_desc[3], room = (WAY_BYTES * n + 4095) & ~(uint64_t)4095, i;
	uint64_t pages = (code + 4095) & ~(uint64_t)4095; /* to the data's page (cbcaot checks the image's flags) */
	const uint8_t *d = (const uint8_t *)&cbc_aot_fns[1];
	void *want = (void *)(uintptr_t)after, *m;
	uint64_t *slot, enter_fn;

	if (n == 0)
		return 0;
	enter_fn = cbc_aot_enter_addr();
	if (enter_fn == 0) {
		fprintf(stderr, "cbcaot: the entry trampoline for %" PRIu64 " host-callable functions could not be mapped\n", n);
		return -1;
	}
#ifdef _WIN32
	(void)noreplace;
	m = VirtualAlloc(want, (SIZE_T)room, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
	if (m != want) {
		fprintf(stderr, "cbcaot: the slots of %" PRIu64 " functions a host may call, 0x%" PRIx64 " bytes, do "
			"not map at 0x%" PRIx64 ", after the image (Win32 error %lu)\n", n, room, after,
			(unsigned long)GetLastError());
		if (m != NULL)
			VirtualFree(m, 0, MEM_RELEASE);
		return -1;
	}
#else
	m = mmap(want, (size_t)room, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | noreplace, -1, 0);
	if (m != want) {
		fprintf(stderr, "cbcaot: the slots of %" PRIu64 " functions a host may call, 0x%" PRIx64 " bytes, do "
			"not map at 0x%" PRIx64 ", after the image: %s\n", n, room, after,
			m == MAP_FAILED ? strerror(errno) : "the host gave another address");
		if (m != MAP_FAILED)
			munmap(m, (size_t)room);
		return -1;
	}
#endif
	slot = m;
	for (i = 0; i < n; i++, d = desc_next(d)) {
		uint64_t pc;
		int64_t disp;
		uint8_t *at;

		memcpy(&pc, d, 8);
#if defined(__x86_64__)
		disp = (int64_t)((uint64_t)(uintptr_t)&slot[2 * i] - (pc + 6));
		if (pc < base || pc - base >= code || (pc & 7) != 0 || disp != (int32_t)disp) {
#elif defined(__riscv) && __riscv_xlen == 64
		disp = (int64_t)((uint64_t)(uintptr_t)&slot[4 * i] - pc);
		if (pc < base || pc - base >= code || (pc & 7) != 0 || disp < -((int64_t)1 << 31) ||
		    disp >= ((int64_t)1 << 31) - 0x800) {
#else
		disp = (int64_t)((uint64_t)(uintptr_t)&slot[4 * i] - pc);
		if (pc < base || pc - base >= code || (pc & 7) != 0 || disp >= (1 << 27) || disp < -(1 << 27)) {
#endif
			fprintf(stderr, "cbcaot: the function %s at 0x%" PRIx64 " is no word of the code from 0x%" PRIx64
				" to 0x%" PRIx64 " within %s of its way in at %p\n", (const char *)d + 8 +
				strlen((const char *)d + 8) + 1, pc, base, base + code,
#if defined(__aarch64__)
				"128 MiB",
#else
				"2 GiB",
#endif
				(void *)&slot[WAY_BYTES / 8 * i]);
			return -1;
		}
		at = (uint8_t *)(uintptr_t)pc;
#if defined(__x86_64__)
		{
			int32_t d32 = (int32_t)disp;

			slot[2 * i] = enter_fn;
			slot[2 * i + 1] = (uint64_t)(uintptr_t)d;
			/* call [rip+disp32]: 6 bytes, inside the function's own first word of 8, so never over the next
			 * function; the blocks and the interpreter never read it (the comment at the top) */
			at[0] = 0xFF;
			at[1] = 0x15;
			memcpy(at + 2, &d32, 4);
		}
#elif defined(__riscv) && __riscv_xlen == 64
		{
			/* stub: auipc t1, 0; ld t0, 16(t1); jr t0; nop; then cbc_aot_enter and desc.
			 * Over the function's 8-byte first word: auipc t1, hi20; jr lo12(t1) (reaches +-2 GiB) */
			uint32_t stub[4] = {0x00000317u, 0x01033283u, 0x00028067u, 0x00000013u};
			uint32_t hi20 = ((uint32_t)(disp + 0x800) >> 12) & 0xFFFFFu;
			uint32_t lo12 = (uint32_t)disp & 0xFFFu;
			uint32_t patch[2] = {0x00000317u | (hi20 << 12), 0x00030067u | (lo12 << 20)};

			memcpy(&slot[4 * i], stub, 16);
			slot[4 * i + 2] = enter_fn;
			slot[4 * i + 3] = (uint64_t)(uintptr_t)d;
			memcpy(at, patch, 8);
		}
#else
		{
			/* the stub: adr x17, .; ldr x16, [x17, #16]; br x16; nop; then its two words. Over the function's
			 * first word, b to it: 4 bytes of the 8, as on x86-64 */
			uint32_t stub[4] = {0x10000011u, 0xF9400A30u, 0xD61F0200u, 0xD503201Fu};
			uint32_t b = 0x14000000u | ((uint32_t)(disp >> 2) & 0x03FFFFFFu);

			memcpy(&slot[4 * i], stub, 16);
			slot[4 * i + 2] = enter_fn;
			slot[4 * i + 3] = (uint64_t)(uintptr_t)d;
			memcpy(at, &b, 4);
		}
#endif
	}
#ifdef _WIN32
	{
		DWORD oldp = 0;
#if defined(__aarch64__)
		FlushInstructionCache(GetCurrentProcess(), m, (SIZE_T)(WAY_BYTES * n));
		FlushInstructionCache(GetCurrentProcess(), (void *)(uintptr_t)base, (SIZE_T)code);
#endif
		if (!VirtualProtect(m, (SIZE_T)room, WAY_BYTES == 16 ? PAGE_READONLY : PAGE_EXECUTE_READ, &oldp)) {
			fprintf(stderr, "cbcaot: the ways in at %p, 0x%" PRIx64 " bytes, do not become read-only "
				"(Win32 error %lu)\n", m, room, (unsigned long)GetLastError());
			return -1;
		}
		if (!VirtualProtect((void *)(uintptr_t)base, (SIZE_T)pages, PAGE_EXECUTE_READ, &oldp)) {
			fprintf(stderr, "cbcaot: the image's code at 0x%" PRIx64 ", 0x%" PRIx64 " bytes, does not become "
				"executable (Win32 error %lu)\n", base, pages, (unsigned long)GetLastError());
			return -1;
		}
	}
	return 0;
#else
#if defined(__aarch64__) || (defined(__riscv) && __riscv_xlen == 64)
	/* the stubs and the words written over are code: the instruction cache must see them */
	__builtin___clear_cache((char *)m, (char *)m + WAY_BYTES * n);
	__builtin___clear_cache((char *)(uintptr_t)base, (char *)(uintptr_t)(base + code));
#endif
	/* x86-64's slots are data, AArch64's stubs code */
	if (mprotect(m, (size_t)room, WAY_BYTES == 16 ? PROT_READ : PROT_READ | PROT_EXEC) != 0) {
		fprintf(stderr, "cbcaot: the ways in at %p, 0x%" PRIx64 " bytes, do not become read-only: %s\n", m, room,
			strerror(errno));
		return -1;
	}
	if (mprotect((void *)(uintptr_t)base, (size_t)pages, PROT_READ | PROT_EXEC) != 0) {
		fprintf(stderr, "cbcaot: the image's code at 0x%" PRIx64 ", 0x%" PRIx64 " bytes, does not become "
			"executable: %s\n", base, pages, strerror(errno));
		return -1;
	}
	return 0;
#endif
}

#ifdef _WIN32
static void load(void)
{
	uint64_t base, words, bss, gran = 65536, size;
	void *want, *m;

#if defined(CBCAOT_EXEC) || defined(CBCAOT_SHARED)
	if (cbc_aot_desc == NULL) {
		fprintf(stderr, "cbcaot: this is cbcaot's runtime with no program: cbcaot --exec or --shared "
			"binds it to one\n");
		return;
	}
#endif
	base = cbc_aot_desc[0], words = cbc_aot_desc[2], bss = cbc_aot_desc[4];
	/* round to Win32 64 KiB allocation granularity so ways_in at base + size is also 64 KiB aligned */
	size = (8 * words + bss + gran - 1) & ~(gran - 1);
	want = (void *)(uintptr_t)base;
	m = VirtualAlloc(want, (SIZE_T)size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
	if (m != want) {
		fprintf(stderr, "cbcaot: the image's 0x%" PRIx64 " bytes at its base 0x%" PRIx64 " do not map there "
			"(Win32 error %lu)\n", size, base, (unsigned long)GetLastError());
		if (m != NULL)
			VirtualFree(m, 0, MEM_RELEASE);
		return;
	}
	memcpy(m, cbc_aot_image, (size_t)(8 * words));
	if (ways_in(base, base + size, 0) != 0)
		return;
	load_status = 0;
}
#else
/* the image's memory, made executable where a host may call into it (load) */
static int image_memfd(void)
{
#if defined(__APPLE__)
	{
		char tmpl[] = "/tmp/cbcaot-image-XXXXXX";
		int fd = mkstemp(tmpl);

		if (fd >= 0) {
			unlink(tmpl);
			(void)fcntl(fd, F_SETFD, FD_CLOEXEC);
		}
		return fd;
	}
#elif defined(MFD_EXEC)
	/* the code's pages become executable when a host may call into them (ways_in); a kernel older than
	 * MFD_EXEC refuses the flag with EINVAL and makes every memfd executable */
	if (cbc_aot_fns[0] != 0) {
		int fd = memfd_create("cbcaot-image", MFD_CLOEXEC | MFD_EXEC);

		if (fd < 0 && errno == EINVAL)
			fd = memfd_create("cbcaot-image", MFD_CLOEXEC);
		return fd;
	}
	return memfd_create("cbcaot-image", MFD_CLOEXEC);
#else
	return memfd_create("cbcaot-image", MFD_CLOEXEC);
#endif
}

static void fork_prepare(void);
static void fork_parent(void);
static void fork_child(void);

static void load(void)
{
	uint64_t base, words, bss, page = 4096, size;
	void *want, *m, *h;
	int flags = MAP_SHARED, fd;

#if defined(CBCAOT_EXEC) || defined(CBCAOT_SHARED)
	if (cbc_aot_desc == NULL) {
		fprintf(stderr, "cbcaot: this is cbcaot's runtime with no program: cbcaot --exec or --shared "
			"binds it to one\n");
		return;
	}
#endif
	base = cbc_aot_desc[0], words = cbc_aot_desc[2], bss = cbc_aot_desc[4];
	size = (8 * words + bss + page - 1) & ~(page - 1);
	want = (void *)(uintptr_t)base;

#if defined(MAP_FIXED_NOREPLACE)
	flags |= MAP_FIXED_NOREPLACE;
#elif defined(MAP_EXCL)
	flags |= MAP_FIXED | MAP_EXCL;
#endif
	fd = image_memfd();
	if (fd < 0 || ftruncate(fd, (off_t)size) != 0) {
		fprintf(stderr, "cbcaot: the image's memory of 0x%" PRIx64 " bytes: %s\n", size, strerror(errno));
		if (fd >= 0)
			close(fd);
		return;
	}
	m = mmap(want, (size_t)size, PROT_READ | PROT_WRITE, flags, fd, 0);
	if (m != want) {
		fprintf(stderr, "cbcaot: the image's 0x%" PRIx64 " bytes at its base 0x%" PRIx64 " do not map there: %s\n",
			size, base, m == MAP_FAILED ? strerror(errno) : "the host gave another address");
		if (m != MAP_FAILED)
			munmap(m, (size_t)size);
		close(fd);
		return;
	}
	/* the same pages over the home, where the host's names for the image's objects are */
	h = mmap(cbc_aot_home, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fd, 0);
	image_fd = fd;
	if (h != (void *)cbc_aot_home) {
		fprintf(stderr, "cbcaot: the image's 0x%" PRIx64 " bytes over its home at %p do not map: %s\n", size,
			(void *)cbc_aot_home, h == MAP_FAILED ? strerror(errno) : "the host gave another address");
		return;
	}
	memcpy(m, cbc_aot_image, (size_t)(8 * words));
	if (ways_in(base, base + size, flags & ~MAP_SHARED) != 0)
		return;
	if (pthread_atfork(fork_prepare, fork_parent, fork_child) != 0) {
		fprintf(stderr, "cbcaot: no handler for a fork's child (pthread_atfork): a child would share the image's "
			"memory with its parent\n");
		return;
	}
	CTIL_N(cbc_signal_hook) = signal_run;
	CTIL_N(cbc_siginfo_hook) = signal_run_info;
	CTIL_N(cbc_thread_create_hook) = thread_create_run;
	CTIL_N(cbc_thread_join_hook) = thread_join_run;
	CTIL_N(cbc_thread_detach_hook) = thread_detach_run;
	CTIL_N(cbc_thread_self_hook) = thread_self_run;
	load_status = 0;
}

/* A fork: the image's memory is one shared mapping, under the base and over the home, so a child and its parent
 * would write the same objects. While the program waits in fork, the parent copies the memory as it is into a
 * memory of its own (fork_prepare); the child maps that copy under both views, the code's pages executable again
 * as ways_in left them (fork_child), and the parent lets it go (fork_parent). The copy is the parent's and made
 * before fork returns: a child that copied for itself would read the memory while its parent went on writing it.
 * Only the pages the memory holds are copied (SEEK_DATA): the zeroed bytes no one wrote stay a hole, a program's
 * large static heap among them. When there is no copy, the child says why and ends, as running on would change
 * its parent's objects. */
static int fork_fd = -1;
static const char *fork_why;
static int fork_errno;

static void fork_prepare(void)
{
	uint64_t base = cbc_aot_desc[0], words = cbc_aot_desc[2], bss = cbc_aot_desc[4];
	uint64_t page = 4096, size = (8 * words + bss + page - 1) & ~(page - 1);
	const char *why = NULL;
	off_t at = 0, end;
	int fd;

	fork_fd = -1;
	fork_why = NULL;
	if (load_status != 0)
		return;
	fd = image_memfd();
	if (fd < 0 || ftruncate(fd, (off_t)size) != 0)
		why = "a memory for the image";
	while (!why && (uint64_t)at < size) {
		off_t prev = at;

		at = lseek(image_fd, at, SEEK_DATA);
		if (at < 0) {
			if (prev == 0 && errno == EINVAL) {
				/* fallback when the host/runtime does not support SEEK_DATA */
				at = 0;
				end = (off_t)size;
				while (!why && at < end) {
					ssize_t n = pwrite(fd, (const uint8_t *)(uintptr_t)base + at,
							   (size_t)(end - at), at);

					if (n < 0 && errno == EINTR)
						continue;
					if (n <= 0)
						why = "the image's bytes copied";
					else
						at += n;
				}
				break;
			}
			if (errno != ENXIO) /* ENXIO: no data past AT */
				why = "the image's written pages (SEEK_DATA)";
			break;
		}
		end = lseek(image_fd, at, SEEK_HOLE);
		if (end < 0) {
			why = "the image's written pages (SEEK_HOLE)";
			break;
		}
		if ((uint64_t)end > size)
			end = (off_t)size;
		while (!why && at < end) {
			ssize_t n = pwrite(fd, (const uint8_t *)(uintptr_t)base + at, (size_t)(end - at), at);

			if (n < 0 && errno == EINTR)
				continue;
			if (n <= 0)
				why = "the image's bytes copied";
			else
				at += n;
		}
	}
	if (why) {
		fork_why = why;
		fork_errno = errno;
		if (fd >= 0)
			close(fd);
		return;
	}
	fork_fd = fd;
}

static void fork_parent(void)
{
	if (fork_fd >= 0)
		close(fork_fd);
	fork_fd = -1;
}

static void fork_child(void)
{
	uint64_t base = cbc_aot_desc[0], words = cbc_aot_desc[2], bss = cbc_aot_desc[4];
	uint64_t page = 4096, size = (8 * words + bss + page - 1) & ~(page - 1);
	uint64_t code = (8 * cbc_aot_desc[3] + page - 1) & ~(page - 1);
	const char *why = fork_why;
	int e = fork_errno;

	if (load_status != 0)
		return;
	if (!why && mmap((void *)(uintptr_t)base, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fork_fd,
			 0) != (void *)(uintptr_t)base)
		why = "the image's own memory at its base", e = errno;
	if (!why && mmap(cbc_aot_home, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, fork_fd, 0) !=
	    (void *)cbc_aot_home)
		why = "the image's own memory over its home", e = errno;
	if (!why && cbc_aot_fns[0] != 0 && mprotect((void *)(uintptr_t)base, (size_t)code, PROT_READ | PROT_EXEC) != 0)
		why = "the image's code executable again", e = errno;
	if (why) {
		fprintf(stderr, "cbcaot: a fork's child, pid %ld, gets no %s (%s): it would share the image's memory "
			"with its parent, and ends\n", (long)getpid(), why, strerror(e));
		_exit(127);
	}
	/* the child's own, for its own children */
	close(image_fd);
	image_fd = fork_fd;
	fork_fd = -1;
}
#endif /* !_WIN32 */

#ifndef CBCAOT_SHARED
/* the image in place before main: the host may read one of its objects before it calls a function */
__attribute__((constructor)) static void load_early(void) { ensure_loaded(); }
#else
/* Entry called by cbcaot_a64 --shared's cbc_aot_main(argc, argv, envp) stub (tools/cbcaot/elfso.lisp, N2c):
 * installs the shared object's relocated CBCLINK1 table, wires argc/argv/envp, and runs the image's entry. */
extern char **environ;
int aot_resolute_main(int argc, char **argv);

int cbc_aot_shared_main(int argc, char **argv, char **envp, const struct cbc_aot_link_table *tbl)
{
	static char *fallback_argv[2] = {"cbcaot", NULL};
	char **saved_env = environ;
	int rc;

	if (!tbl || tbl->magic != 0x314B4E494C434243ull) {
		fprintf(stderr, "cbcaot: shared library has no valid CBCLINK1 link table\n");
		return 2;
	}
	cbc_aot_link = *tbl;
	if (argc <= 0 || !argv) {
		argc = 1;
		argv = fallback_argv;
	}
	cbc_dispatch_set_args(&argc, argv);
	if (envp)
		environ = envp;
	rc = aot_resolute_main(argc, argv);
	if (envp)
		environ = saved_env;
	return rc;
}
#endif

static void ensure_dispatched(void);

#if defined(CTIL_NO_MAIN) && !defined(CBCAOT_EXEC) && !defined(CBCAOT_SHARED) && !defined(_WIN32) && !defined(__xspe_cc__)
/* A library image (kit_xcc, xcc_aotlib) is entered through host thunks rather than tools/xcc/libc/start.c,
 * so run its __attribute__((constructor)) table (__xcc_ctors, e.g. ctil_globals_init) once after load.
 * Built by xcc itself, this runtime is part of an xcc program whose own __xcc_ctors (host addresses, which
 * start.c runs) is the one the name reaches, not the image's: none is run here. */
extern const uint64_t __xcc_ctors[] __attribute__((weak));
static int ctors_state; /* 0: unrun, 1: running, 2: done */
static __thread int ctors_in_thread;

static void ensure_ctors(void)
{
	int st = __atomic_load_n(&ctors_state, __ATOMIC_ACQUIRE);

	if (st == 2 || ctors_in_thread)
		return;
	if (st == 0) {
		int expected = 0;

		if (__atomic_compare_exchange_n(&ctors_state, &expected, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
			ctors_in_thread = 1;
			if (__xcc_ctors) {
				uint32_t slot = CTIL_N(host_aot_slot)();
				static const char letters[] = "v:";
				uint64_t regs[14] = {0};

				if (slot >= CBC_AOT_THREADS)
					exit(3);
				for (size_t i = 0; __xcc_ctors[i] != 0; i++) {
					uint64_t fault = 0;

					(void)CTIL_N(aot_call)(slot, __xcc_ctors[i], (uint64_t)(uintptr_t)letters,
							       (uint64_t)(uintptr_t)regs, (uint64_t)(uintptr_t)&fault);
					call_end(fault);
				}
			}
			ctors_in_thread = 0;
			__atomic_store_n(&ctors_state, 2, __ATOMIC_RELEASE);
			return;
		}
	}
	while (__atomic_load_n(&ctors_state, __ATOMIC_ACQUIRE) != 2)
		sched_yield();
}
#else
static void ensure_ctors(void) {}
#endif

int32_t CTIL_N(host_aot_load)(void)
{
	ensure_loaded();
	if (load_status == 0) {
		ensure_dispatched();
		ensure_ctors();
	}
	return load_status;
}

uint64_t CTIL_N(host_aot_desc)(uint32_t i) { return i < 8 ? cbc_aot_desc[i] : 0; }

uint32_t CTIL_N(host_aot_block)(uint64_t pc)
{
	uint64_t at = pc - cbc_aot_desc[0];

	return pc >= cbc_aot_desc[0] && at / 8 < cbc_aot_desc[3] && (at & 7) == 0 ? cbc_aot_table[at / 8] : 0;
}

uint32_t CTIL_N(host_aot_run)(uint32_t off, void *cpu)
{
	/* x86-64: one stub, .text's first, enters every block, given the table's word - 1 (src/rec/emitx86.lisp);
	 * elsewhere each block of the table is entered at its own first byte */
#if defined(__x86_64__)
#ifdef _WIN32
	uint32_t (__attribute__((sysv_abi)) *fn)(void *, uint8_t *, uint32_t);
#else
	uint32_t (*fn)(void *, uint8_t *, uint32_t);
#endif
	const uint8_t *p = cbc_aot_text;

	memcpy(&fn, &p, sizeof fn);
	return fn(cpu, NULL, off);
#else
	uint32_t (*fn)(void *, uint8_t *);
	const uint8_t *p = cbc_aot_text + off;

	memcpy(&fn, &p, sizeof fn);
	return fn(cpu, NULL);
#endif
}

uint64_t CTIL_N(host_aot_word)(uint64_t pc)
{
	uint64_t at = pc - cbc_aot_desc[0], w;

	if (pc >= cbc_aot_desc[0] && at / 8 < cbc_aot_desc[3])
		memcpy(&w, cbc_aot_image + (at & ~(uint64_t)7), 8);
	else
		memcpy(&w, (const void *)(uintptr_t)pc, 8);
	return w;
}

uint64_t CTIL_N(host_aot_map)(uint64_t n)
{
#ifdef _WIN32
	void *m = VirtualAlloc(NULL, (SIZE_T)n, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);

	return m == NULL ? 0 : (uint64_t)(uintptr_t)m;
#else
	void *m = mmap(NULL, (size_t)n, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);

	return m == MAP_FAILED ? 0 : (uint64_t)(uintptr_t)m;
#endif
}

#ifdef _WIN32
static SRWLOCK cbc_thr_mu = SRWLOCK_INIT;
#define cbc_thr_lock() AcquireSRWLockExclusive(&cbc_thr_mu)
#define cbc_thr_unlock() ReleaseSRWLockExclusive(&cbc_thr_mu)
#else
static pthread_mutex_t cbc_thr_mu = PTHREAD_MUTEX_INITIALIZER;
#define cbc_thr_lock() pthread_mutex_lock(&cbc_thr_mu)
#define cbc_thr_unlock() pthread_mutex_unlock(&cbc_thr_mu)
#endif
static uint8_t slot_used[CBC_AOT_SIGNAL_SLOT];
static uint8_t slot_dirty[CBC_AOT_SIGNAL_SLOT];
static __thread uint32_t slot_1; /* this thread's slot + 1, 0 before its first ask */
#ifndef _WIN32
static __thread uint64_t thr_self_id = 1; /* 1 for main/external host threads, >= 2 for cbc threads */

struct cbc_thread_ent {
	pthread_t host;
	uint64_t tid;
	uint64_t fn;
	uint64_t arg;
	uint64_t retval;
	uint32_t aot_slot;
	int detached;
	int exited;
	int joined;
};

static struct cbc_thread_ent cbc_thrs[CBC_AOT_SIGNAL_SLOT];
static uint64_t cbc_thr_next_id = 2;
#endif

static uint32_t slot_take_locked(int *was_dirty)
{
	uint32_t s;

	for (s = 0; s < CBC_AOT_SIGNAL_SLOT; s++) {
		if (!slot_used[s]) {
			slot_used[s] = 1;
			*was_dirty = slot_dirty[s];
			slot_dirty[s] = 0;
			return s;
		}
	}
	return CBC_AOT_THREADS;
}

uint32_t CTIL_N(host_aot_slot)(void)
{
	if (slot_1 == 0) {
		uint32_t s;
		int dirty = 0;

		cbc_thr_lock();
		s = slot_take_locked(&dirty);
		cbc_thr_unlock();
		if (s >= CBC_AOT_SIGNAL_SLOT) {
			fprintf(stderr, "cbcaot: host thread runs bitcode: the runtime has states for %u\n",
				CBC_AOT_SIGNAL_SLOT);
			return CBC_AOT_THREADS;
		}
		if (dirty)
			(void)CTIL_N(aot_tls_reset)(s);
		slot_1 = s + 1;
	}
	return slot_1 - 1;
}

/* ---- cross-platform load-time CPU feature dispatch patching (CBCDISP1) ---- */
#ifdef _WIN32
static SRWLOCK cbc_disp_mu = SRWLOCK_INIT;
#define cbc_disp_lock() AcquireSRWLockExclusive(&cbc_disp_mu)
#define cbc_disp_unlock() ReleaseSRWLockExclusive(&cbc_disp_mu)
#else
static pthread_mutex_t cbc_disp_mu = PTHREAD_MUTEX_INITIALIZER;
#define cbc_disp_lock() pthread_mutex_lock(&cbc_disp_mu)
#define cbc_disp_unlock() pthread_mutex_unlock(&cbc_disp_mu)
#endif
static int cbc_disp_done;
static __thread int cbc_disp_active;
static int cbc_disp_args_seen;
static uint64_t cbc_disp_mask = ~0ull;
static uint64_t cbc_disp_force_val;
static int cbc_disp_force_set;

static int disp_has_prefix(const char *s, const char *pfx)
{
	while (*pfx) {
		if (*s++ != *pfx++)
			return 0;
	}
	return 1;
}

static int disp_parse_hex_u64(const char *s, uint64_t *out)
{
	uint64_t v = 0;
	int digits = 0;

	if (!s || !*s)
		return 0;
	if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X'))
		s += 2;
	if (!*s)
		return 0;
	while (*s) {
		unsigned d;
		char c = *s++;

		if (c >= '0' && c <= '9')
			d = (unsigned)(c - '0');
		else if (c >= 'a' && c <= 'f')
			d = (unsigned)(c - 'a' + 10);
		else if (c >= 'A' && c <= 'F')
			d = (unsigned)(c - 'A' + 10);
		else
			return 0;
		if (digits >= 16)
			return 0;
		v = (v << 4) | d;
		digits++;
	}
	*out = v;
	return 1;
}

static int disp_apply_arg(const char *a)
{
	uint64_t v = 0;

	if (disp_has_prefix(a, "--cbcaot-cpu-mask=") && disp_parse_hex_u64(a + 18, &v)) {
		cbc_disp_mask = v;
		return 1;
	}
	if (disp_has_prefix(a, "--cbcaot-cpu-force=") && disp_parse_hex_u64(a + 19, &v)) {
		cbc_disp_force_val = v;
		cbc_disp_force_set = 1;
		return 1;
	}
	return 0;
}

CBCAOT_EXPORT void cbc_dispatch_set_args(int *argc, char **argv)
{
	int i, out = 1, stop = 0, n;

	cbc_disp_lock();
	cbc_disp_args_seen = 1;
	if (argc && argv && *argc > 1) {
		n = *argc;
		for (i = 1; i < n; i++) {
			char *a = argv[i];

			if (!stop && a) {
				if (strcmp(a, "--") == 0)
					stop = 1;
				else if (disp_apply_arg(a))
					continue;
			}
			argv[out++] = a;
		}
		argv[out] = NULL;
		*argc = out;
	}
	cbc_disp_unlock();
}

static void disp_scan_proc_cmdline(void)
{
	if (cbc_disp_args_seen)
		return;
	cbc_disp_args_seen = 1;
#if defined(_WIN32)
	{
		const char *cmd = GetCommandLineA();
		int first = 1;

		if (!cmd)
			return;
		while (*cmd) {
			char tok[96];
			size_t len = 0;
			int inq = 0;

			while (*cmd == ' ' || *cmd == '\t')
				cmd++;
			if (!*cmd)
				break;
			while (*cmd && (inq || (*cmd != ' ' && *cmd != '\t'))) {
				if (*cmd == '"') {
					inq = !inq;
					cmd++;
					continue;
				}
				if (len + 1 < sizeof tok)
					tok[len++] = *cmd;
				cmd++;
			}
			tok[len] = '\0';
			if (first) {
				first = 0;
				continue;
			}
			if (strcmp(tok, "--") == 0)
				break;
			(void)disp_apply_arg(tok);
		}
	}
#elif defined(__APPLE__)
	{
		int *pargc = _NSGetArgc();
		char ***pargv = _NSGetArgv();

		if (pargc && pargv && *pargv && *pargc > 1) {
			int i;

			for (i = 1; i < *pargc; i++) {
				const char *a = (*pargv)[i];

				if (!a)
					continue;
				if (strcmp(a, "--") == 0)
					break;
				(void)disp_apply_arg(a);
			}
		}
	}
#elif defined(__FreeBSD__)
	{
		int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ARGS, (int)getpid()};
		char buf[4096];
		size_t sz = sizeof buf;

		if (sysctl(mib, 4, buf, &sz, NULL, 0) == 0 && sz > 0) {
			size_t pos = 0;
			int first = 1;

			buf[sz < sizeof buf ? sz : sizeof buf - 1] = '\0';
			while (pos < sz) {
				const char *a = buf + pos;
				size_t len = strlen(a);

				pos += len + 1;
				if (first) {
					first = 0;
					continue;
				}
				if (strcmp(a, "--") == 0)
					break;
				(void)disp_apply_arg(a);
			}
		}
	}
#elif defined(__linux__) || defined(__ANDROID__)
	{
		FILE *f = fopen("/proc/self/cmdline", "rb");

		if (f) {
			char buf[4096];
			size_t sz = fread(buf, 1, sizeof buf - 1, f);
			size_t pos = 0;
			int first = 1;

			fclose(f);
			buf[sz] = '\0';
			while (pos < sz) {
				const char *a = buf + pos;
				size_t len = strlen(a);

				pos += len + 1;
				if (first) {
					first = 0;
					continue;
				}
				if (strcmp(a, "--") == 0)
					break;
				(void)disp_apply_arg(a);
			}
		}
	}
#endif
}

#if defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
static int disp_apple_sysctl(const char *name)
{
	int val = 0;
	size_t sz = sizeof val;

	return sysctlbyname(name, &val, &sz, NULL, 0) == 0 && val != 0;
}
#endif

static uint64_t disp_probe_cpu_features(void)
{
	uint64_t feat = 0;

#if defined(__x86_64__) || defined(_M_X64)
#if (defined(__GNUC__) || defined(__clang__) || defined(_MSC_VER)) && !defined(__xspe_cc__)
	{
		uint32_t a = 0, b = 0, c = 0, d = 0, max_leaf = 0;
		int ymm_ok = 0, zmm_ok = 0;
#if defined(_MSC_VER)
		int regs[4] = {0, 0, 0, 0};

		__cpuidex(regs, 0, 0);
		max_leaf = (uint32_t)regs[0];
#else
		__asm__ volatile("cpuid" : "=a"(max_leaf), "=b"(b), "=c"(c), "=d"(d) : "a"(0u), "c"(0u));
#endif
		if (max_leaf >= 1u) {
#if defined(_MSC_VER)
			__cpuidex(regs, 1, 0);
			a = (uint32_t)regs[0];
			b = (uint32_t)regs[1];
			c = (uint32_t)regs[2];
			d = (uint32_t)regs[3];
#else
			__asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(1u), "c"(0u));
#endif
			if (d & (1u << 26))
				feat |= CBC_CPU_X86_SSE2;
			if (c & (1u << 0))
				feat |= CBC_CPU_X86_SSE3;
			if (c & (1u << 1))
				feat |= CBC_CPU_X86_PCLMUL;
			if (c & (1u << 9))
				feat |= CBC_CPU_X86_SSSE3;
			if (c & (1u << 19))
				feat |= CBC_CPU_X86_SSE4_1;
			if (c & (1u << 20))
				feat |= CBC_CPU_X86_SSE4_2;
			if (c & (1u << 23))
				feat |= CBC_CPU_X86_POPCNT;
			if (c & (1u << 25))
				feat |= CBC_CPU_X86_AES;
			if (c & (1u << 27)) { /* OSXSAVE */
				uint32_t xlo = 0;
#if defined(_MSC_VER)
				xlo = (uint32_t)_xgetbv(0);
#else
				uint32_t xhi = 0;

				__asm__ volatile("xgetbv" : "=a"(xlo), "=d"(xhi) : "c"(0u));
				(void)xhi;
#endif
				ymm_ok = (xlo & 0x06u) == 0x06u;
				zmm_ok = (xlo & 0xE6u) == 0xE6u;
				if (ymm_ok) {
					if (c & (1u << 28))
						feat |= CBC_CPU_X86_AVX;
					if (c & (1u << 12))
						feat |= CBC_CPU_X86_FMA;
				}
			}
		}
		if (max_leaf >= 7u) {
#if defined(_MSC_VER)
			__cpuidex(regs, 7, 0);
			a = (uint32_t)regs[0];
			b = (uint32_t)regs[1];
			c = (uint32_t)regs[2];
			d = (uint32_t)regs[3];
#else
			__asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(7u), "c"(0u));
#endif
			(void)a;
			(void)d;
			if (b & (1u << 3))
				feat |= CBC_CPU_X86_BMI1;
			if (b & (1u << 8))
				feat |= CBC_CPU_X86_BMI2;
			if (b & (1u << 29))
				feat |= CBC_CPU_X86_SHA;
			if (ymm_ok) {
				if (b & (1u << 5))
					feat |= CBC_CPU_X86_AVX2;
				if (c & (1u << 9))
					feat |= CBC_CPU_X86_VAES;
				if (c & (1u << 10))
					feat |= CBC_CPU_X86_VPCLMUL;
			}
			if (zmm_ok) {
				if (b & (1u << 16))
					feat |= CBC_CPU_X86_AVX512F;
				if (b & (1u << 17))
					feat |= CBC_CPU_X86_AVX512DQ;
				if (b & (1u << 30))
					feat |= CBC_CPU_X86_AVX512BW;
				if (b & (1u << 31))
					feat |= CBC_CPU_X86_AVX512VL;
			}
		}
	}
#endif
#elif defined(__aarch64__) || defined(_M_ARM64)
#if defined(_WIN32)
#ifndef PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE
#define PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE 30
#endif
#ifndef PF_ARM_V8_CRC32_INSTRUCTIONS_AVAILABLE
#define PF_ARM_V8_CRC32_INSTRUCTIONS_AVAILABLE 31
#endif
#ifndef PF_ARM_V81_ATOMIC_INSTRUCTIONS_AVAILABLE
#define PF_ARM_V81_ATOMIC_INSTRUCTIONS_AVAILABLE 34
#endif
#ifndef PF_ARM_V82_DP_INSTRUCTIONS_AVAILABLE
#define PF_ARM_V82_DP_INSTRUCTIONS_AVAILABLE 43
#endif
	feat |= CBC_CPU_A64_ASIMD;
	if (IsProcessorFeaturePresent(PF_ARM_V8_CRYPTO_INSTRUCTIONS_AVAILABLE))
		feat |= CBC_CPU_A64_AES | CBC_CPU_A64_PMULL | CBC_CPU_A64_SHA1 | CBC_CPU_A64_SHA2;
	if (IsProcessorFeaturePresent(PF_ARM_V8_CRC32_INSTRUCTIONS_AVAILABLE))
		feat |= CBC_CPU_A64_CRC32;
	if (IsProcessorFeaturePresent(PF_ARM_V81_ATOMIC_INSTRUCTIONS_AVAILABLE))
		feat |= CBC_CPU_A64_ATOMICS;
	if (IsProcessorFeaturePresent(PF_ARM_V82_DP_INSTRUCTIONS_AVAILABLE))
		feat |= CBC_CPU_A64_DOTPROD;
#elif defined(__APPLE__)
	feat |= CBC_CPU_A64_ASIMD;
	if (disp_apple_sysctl("hw.optional.arm.FEAT_AES"))
		feat |= CBC_CPU_A64_AES;
	if (disp_apple_sysctl("hw.optional.arm.FEAT_PMULL"))
		feat |= CBC_CPU_A64_PMULL;
	if (disp_apple_sysctl("hw.optional.arm.FEAT_SHA1"))
		feat |= CBC_CPU_A64_SHA1;
	if (disp_apple_sysctl("hw.optional.arm.FEAT_SHA256"))
		feat |= CBC_CPU_A64_SHA2;
	if (disp_apple_sysctl("hw.optional.armv8_crc32"))
		feat |= CBC_CPU_A64_CRC32;
	if (disp_apple_sysctl("hw.optional.arm.FEAT_LSE"))
		feat |= CBC_CPU_A64_ATOMICS;
	if (disp_apple_sysctl("hw.optional.arm.FEAT_SHA3"))
		feat |= CBC_CPU_A64_SHA3;
	if (disp_apple_sysctl("hw.optional.arm.FEAT_DotProd"))
		feat |= CBC_CPU_A64_DOTPROD;
	if (disp_apple_sysctl("hw.optional.arm.FEAT_I8MM"))
		feat |= CBC_CPU_A64_I8MM;
#elif (defined(__linux__) || defined(__ANDROID__) || defined(__FreeBSD__)) && (defined(__GNUC__) || defined(__clang__)) && !defined(__xspe_cc__)
	{
		unsigned long hc = 0, hc2 = 0;
#ifndef AT_HWCAP
#define AT_HWCAP 16
#endif
#ifndef AT_HWCAP2
#define AT_HWCAP2 26
#endif
#if defined(__FreeBSD__)
		(void)elf_aux_info(AT_HWCAP, &hc, (int)sizeof hc);
		(void)elf_aux_info(AT_HWCAP2, &hc2, (int)sizeof hc2);
#else
		hc = getauxval(AT_HWCAP);
		hc2 = getauxval(AT_HWCAP2);
#endif
		if (hc & (1ul << 1))
			feat |= CBC_CPU_A64_ASIMD;
		if (hc & (1ul << 3))
			feat |= CBC_CPU_A64_AES;
		if (hc & (1ul << 4))
			feat |= CBC_CPU_A64_PMULL;
		if (hc & (1ul << 5))
			feat |= CBC_CPU_A64_SHA1;
		if (hc & (1ul << 6))
			feat |= CBC_CPU_A64_SHA2;
		if (hc & (1ul << 7))
			feat |= CBC_CPU_A64_CRC32;
		if (hc & (1ul << 8))
			feat |= CBC_CPU_A64_ATOMICS;
		if (hc & (1ul << 17))
			feat |= CBC_CPU_A64_SHA3;
		if (hc & (1ul << 20))
			feat |= CBC_CPU_A64_DOTPROD;
		if (hc & (1ul << 22))
			feat |= CBC_CPU_A64_SVE;
		if (hc2 & (1ul << 1))
			feat |= CBC_CPU_A64_SVE2;
		if (hc2 & (1ul << 13))
			feat |= CBC_CPU_A64_I8MM;
	}
#endif
#elif defined(__riscv) && __riscv_xlen == 64
#if (defined(__linux__) || defined(__ANDROID__) || defined(__FreeBSD__)) && (defined(__GNUC__) || defined(__clang__)) && !defined(__xspe_cc__)
	{
		unsigned long hc = 0;
#ifndef AT_HWCAP
#define AT_HWCAP 16
#endif
#if defined(__FreeBSD__)
		(void)elf_aux_info(AT_HWCAP, &hc, (int)sizeof hc);
#else
		hc = getauxval(AT_HWCAP);
#endif
		if (hc & (1ul << 2))
			feat |= CBC_CPU_RV64_C;
		if (hc & (1ul << 21))
			feat |= CBC_CPU_RV64_V;
	}
#endif
#endif
	if (cbc_disp_force_set)
		return cbc_disp_force_val;
	return feat & cbc_disp_mask;
}

CBCAOT_EXPORT uint64_t cbc_dispatch_host_features(void)
{
	uint64_t f;

	cbc_disp_lock();
	disp_scan_proc_cmdline();
	f = disp_probe_cpu_features();
	cbc_disp_unlock();
	return f;
}

static int disp_patch_text_jump(uint32_t target_off, uint32_t winner_off)
{
	uint8_t patch[8];
	size_t patch_len;
	uintptr_t at;
	size_t i;

	if (target_off == winner_off)
		return 0;
#if defined(__x86_64__) || defined(_M_X64)
	{
		int64_t disp = (int64_t)winner_off - ((int64_t)target_off + 5);
		int32_t d32;

		if (disp != (int32_t)disp)
			return -1;
		d32 = (int32_t)disp;
		patch[0] = 0xE9u;
		memcpy(patch + 1, &d32, 4);
		patch_len = 5u;
	}
#elif defined(__aarch64__) || defined(_M_ARM64)
	{
		int64_t disp = (int64_t)winner_off - (int64_t)target_off;
		uint32_t b;

		if ((disp & 3) != 0 || disp >= ((int64_t)1 << 27) || disp < -((int64_t)1 << 27))
			return -1;
		b = 0x14000000u | ((uint32_t)(disp >> 2) & 0x03FFFFFFu);
		memcpy(patch, &b, 4);
		patch_len = 4u;
	}
#elif defined(__riscv) && __riscv_xlen == 64
	{
		int64_t disp = (int64_t)winner_off - (int64_t)target_off;
		uint32_t hi20, lo12, insn[2];

		if (disp < -((int64_t)1 << 31) || disp >= ((int64_t)1 << 31) - 0x800)
			return -1;
		hi20 = ((uint32_t)(disp + 0x800) >> 12) & 0xFFFFFu;
		lo12 = (uint32_t)disp & 0xFFFu;
		insn[0] = 0x00000317u | (hi20 << 12); /* auipc t1, hi20 */
		insn[1] = 0x00030067u | (lo12 << 20); /* jr lo12(t1) */
		memcpy(patch, insn, 8);
		patch_len = 8u;
	}
#else
	return -1;
#endif
	at = (uintptr_t)(cbc_aot_text + target_off);
#ifdef _WIN32
	{
		DWORD oldp = 0, dummy = 0;

		if (!VirtualProtect((void *)at, patch_len, PAGE_EXECUTE_READWRITE, &oldp))
			return -1;
		for (i = 0; i < patch_len; i++)
			((volatile uint8_t *)at)[i] = patch[i];
		FlushInstructionCache(GetCurrentProcess(), (const void *)at, patch_len);
		if (!VirtualProtect((void *)at, patch_len, oldp, &dummy))
			return -1;
		return 0;
	}
#else
	{
#if !defined(__xspe_cc__) && defined(_SC_PAGESIZE)
		long ps_raw = sysconf(_SC_PAGESIZE);
		uintptr_t pagesz = (ps_raw >= 4096 && (ps_raw & (ps_raw - 1)) == 0) ? (uintptr_t)ps_raw : 4096u;
#else
		uintptr_t pagesz = 4096u;
#endif
		uintptr_t pstart = at & ~(pagesz - 1u);
		uintptr_t pend = (at + patch_len + pagesz - 1u) & ~(pagesz - 1u);
		size_t plen = (size_t)(pend - pstart);
		int (*self_fn)(uint32_t, uint32_t) = disp_patch_text_jump;
		uintptr_t self_at = 0;
		int self_overlap;
		int prot_wr;

		memcpy(&self_at, &self_fn, sizeof self_at);
		/* Keep PROT_EXEC only when linked .text shares the same page as this patch helper. */
		self_overlap = (self_at + pagesz >= pstart) && (self_at <= pend + pagesz);
		prot_wr = self_overlap ? (PROT_READ | PROT_WRITE | PROT_EXEC) : (PROT_READ | PROT_WRITE);
		if (mprotect((void *)pstart, plen, prot_wr) != 0) {
#if defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
			pthread_jit_write_protect_np(0);
			for (i = 0; i < patch_len; i++)
				((volatile uint8_t *)at)[i] = patch[i];
			sys_icache_invalidate((void *)at, patch_len);
			pthread_jit_write_protect_np(1);
			return 0;
#else
			return -1;
#endif
		}
		for (i = 0; i < patch_len; i++)
			((volatile uint8_t *)at)[i] = patch[i];
#if defined(__APPLE__)
		sys_icache_invalidate((void *)at, patch_len);
#elif (defined(__aarch64__) || (defined(__riscv) && __riscv_xlen == 64)) && (defined(__GNUC__) || defined(__clang__))
		__builtin___clear_cache((char *)at, (char *)at + patch_len);
#endif
		if (mprotect((void *)pstart, plen, PROT_READ | PROT_EXEC) != 0)
			return -1;
		return 0;
	}
#endif
}

static int disp_resolve_all(void)
{
	uint64_t base, words, ncode, bss, img_end, code_end, data_end, addr, features;

#if defined(CBCAOT_EXEC) || defined(CBCAOT_SHARED)
	if (!cbc_aot_desc || !cbc_aot_table || !cbc_aot_text)
		return 0;
#endif
	disp_scan_proc_cmdline();
	features = disp_probe_cpu_features();
	base = cbc_aot_desc[0];
	words = cbc_aot_desc[2];
	ncode = cbc_aot_desc[3];
	bss = cbc_aot_desc[4];
	code_end = base + 8u * ncode;
	data_end = base + 8u * words;
	img_end = base + ((8u * words + bss + 4095u) & ~(uint64_t)4095u);
	if (data_end <= code_end || data_end - code_end < sizeof(struct cbc_dispatch_desc))
		return 0;

	for (addr = code_end; addr + sizeof(struct cbc_dispatch_desc) <= data_end; addr += 8u) {
		uint64_t m0, m1;
		struct cbc_dispatch_desc *d;
		uint64_t target_pc, resolver_pc, winner_pc = 0;
		uint64_t tidx, widx;
		uint32_t target_ent, winner_ent;

		memcpy(&m0, (const void *)(uintptr_t)addr, 8);
		if (m0 != CBC_DISPATCH_MAGIC0)
			continue;
		memcpy(&m1, (const void *)(uintptr_t)(addr + 8u), 8);
		if (m1 != CBC_DISPATCH_MAGIC1)
			continue;
		d = (struct cbc_dispatch_desc *)(uintptr_t)addr;
		if (d->version != CBC_DISPATCH_VERSION || d->reserved != 0)
			continue;

		target_pc = (uint64_t)(uintptr_t)d->target_fn;
		resolver_pc = (uint64_t)(uintptr_t)d->resolver_fn;
		if (target_pc < base || target_pc >= code_end || ((target_pc - base) & 7u) != 0) {
			fprintf(stderr, "cbcaot: dispatch target_fn outside code range\n");
			return -1;
		}
		tidx = (target_pc - base) / 8u;
		target_ent = cbc_aot_table[tidx];
		if (target_ent == 0) {
			fprintf(stderr, "cbcaot: dispatch target_fn has no compiled block\n");
			return -1;
		}

		if (resolver_pc != 0) {
			static const char sig[] = "i:i";
			uint64_t regs[14];
			uint64_t fault = 0;
			uint32_t s;

			if (resolver_pc < base || resolver_pc >= code_end || ((resolver_pc - base) & 7u) != 0 ||
			    cbc_aot_table[(resolver_pc - base) / 8u] == 0) {
				fprintf(stderr, "cbcaot: dispatch resolver_fn invalid\n");
				return -1;
			}
			s = CTIL_N(host_aot_slot)();
			if (s >= CBC_AOT_SIGNAL_SLOT)
				return -1;
			memset(regs, 0, sizeof regs);
			regs[0] = features;
			winner_pc = CTIL_N(aot_call)(s, resolver_pc, (uint64_t)(uintptr_t)sig,
						     (uint64_t)(uintptr_t)regs, (uint64_t)(uintptr_t)&fault);
			if (fault != 0) {
				fprintf(stderr, "cbcaot: dispatch resolver faulted\n");
				return -1;
			}
		} else if (d->tiers != NULL && d->ntiers > 0) {
			uint64_t taddr = (uint64_t)(uintptr_t)d->tiers;
			uint64_t tbytes = d->ntiers * sizeof(struct cbc_dispatch_tier);
			uint64_t i;

			if (d->ntiers > 1024u || taddr < base || taddr + tbytes < taddr || taddr + tbytes > img_end) {
				fprintf(stderr, "cbcaot: dispatch tier table out of bounds\n");
				return -1;
			}
			for (i = 0; i < d->ntiers; i++) {
				uint64_t req = d->tiers[i].req_features;
				uint64_t impl = (uint64_t)(uintptr_t)d->tiers[i].impl_fn;

				if ((features & req) == req && impl != 0) {
					winner_pc = impl;
					break;
				}
			}
		}

		if (winner_pc == 0)
			winner_pc = target_pc;
		if (winner_pc < base || winner_pc >= code_end || ((winner_pc - base) & 7u) != 0) {
			fprintf(stderr, "cbcaot: dispatch resolved function outside code range\n");
			return -1;
		}
		widx = (winner_pc - base) / 8u;
		winner_ent = cbc_aot_table[widx];
		if (winner_ent == 0) {
			fprintf(stderr, "cbcaot: dispatch resolved function has no compiled block\n");
			return -1;
		}

		if (winner_ent != target_ent) {
			if (disp_patch_text_jump(target_ent - 1u, winner_ent - 1u) != 0) {
				fprintf(stderr, "cbcaot: dispatch failed to patch target jump\n");
				return -1;
			}
			cbc_aot_table[tidx] = winner_ent;
		}
		if (d->slot_ptr != NULL)
			memcpy(d->slot_ptr, &winner_pc, 8);
		d->resolved_fn = (cbc_dispatch_fn_t)(uintptr_t)winner_pc;
		d->resolved_features = features;
		d->flags |= CBC_DISPATCH_FLAG_RESOLVED;
		addr += sizeof(struct cbc_dispatch_desc) - 8u;
	}
	return 0;
}

static void ensure_dispatched(void)
{
	/* each call from the host asks: once it is done, no lock */
	if (__atomic_load_n(&cbc_disp_done, __ATOMIC_ACQUIRE) || cbc_disp_active)
		return;
	cbc_disp_lock();
	if (!cbc_disp_done) {
		cbc_disp_active = 1;
		if (disp_resolve_all() != 0)
			load_status = -1;
		cbc_disp_active = 0;
		__atomic_store_n(&cbc_disp_done, 1, __ATOMIC_RELEASE);
	}
	cbc_disp_unlock();
}

#ifndef _WIN32
static void *cbc_thread_start(void *vp)
{
	static const char letters[] = "i:i";
	struct cbc_thread_ent *e = vp;
	uint64_t fn, arg, tid, r, fault = 0;
	uint64_t regs[14];
	uint32_t s;
	int dirty;

	pthread_mutex_lock(&cbc_thr_mu);
	fn = e->fn;
	arg = e->arg;
	tid = e->tid;
	s = e->aot_slot;
	dirty = slot_dirty[s];
	slot_dirty[s] = 0;
	pthread_mutex_unlock(&cbc_thr_mu);

	slot_1 = s + 1;
	thr_self_id = tid;
	if (dirty)
		(void)CTIL_N(aot_tls_reset)(s);
	memset(regs, 0, sizeof regs);
	regs[0] = arg;
	r = CTIL_N(aot_call)(s, fn, (uint64_t)(uintptr_t)letters, (uint64_t)(uintptr_t)regs,
			     (uint64_t)(uintptr_t)&fault);

	pthread_mutex_lock(&cbc_thr_mu);
	slot_1 = 0;
	slot_dirty[s] = 1;
	slot_used[s] = 0;
	e->retval = r;
	e->exited = 1;
	if (e->detached)
		e->tid = 0;
	pthread_mutex_unlock(&cbc_thr_mu);

	call_end(fault);
	return NULL;
}

static int64_t thread_create_run(uint64_t fn, uint64_t arg, int detached)
{
	pthread_attr_t pattr;
	uint32_t i, s;
	int dirty = 0, err;
	struct cbc_thread_ent *e = NULL;
	uint64_t tid;

	if (pthread_attr_init(&pattr) != 0)
		return -12; /* ENOMEM */
	if (detached)
		(void)pthread_attr_setdetachstate(&pattr, PTHREAD_CREATE_DETACHED);

	pthread_mutex_lock(&cbc_thr_mu);
	for (i = 0; i < CBC_AOT_SIGNAL_SLOT; i++) {
		if (cbc_thrs[i].tid == 0) {
			e = &cbc_thrs[i];
			break;
		}
	}
	if (!e) {
		pthread_mutex_unlock(&cbc_thr_mu);
		pthread_attr_destroy(&pattr);
		return -11; /* EAGAIN */
	}
	s = slot_take_locked(&dirty);
	if (s >= CBC_AOT_SIGNAL_SLOT) {
		pthread_mutex_unlock(&cbc_thr_mu);
		pthread_attr_destroy(&pattr);
		return -11; /* EAGAIN */
	}
	/* preserve dirty flag for cbc_thread_start to reset TLS on the new thread */
	slot_dirty[s] = (uint8_t)dirty;
	tid = cbc_thr_next_id++;
	e->tid = tid;
	e->fn = fn;
	e->arg = arg;
	e->retval = 0;
	e->aot_slot = s;
	e->detached = detached ? 1 : 0;
	e->exited = 0;
	e->joined = 0;
	err = pthread_create(&e->host, &pattr, cbc_thread_start, e);
	if (err != 0) {
		e->tid = 0;
		slot_used[s] = 0;
		pthread_mutex_unlock(&cbc_thr_mu);
		pthread_attr_destroy(&pattr);
		return err == ENOMEM ? -12 : err == EINVAL ? -22 : -11;
	}
	pthread_mutex_unlock(&cbc_thr_mu);
	pthread_attr_destroy(&pattr);
	return (int64_t)tid;
}

static int64_t thread_join_run(uint64_t tid, uint64_t *retval)
{
	uint32_t i;
	struct cbc_thread_ent *e = NULL;
	pthread_t h;

	if (tid == thr_self_id)
		return -35; /* EDEADLK */
	pthread_mutex_lock(&cbc_thr_mu);
	for (i = 0; i < CBC_AOT_SIGNAL_SLOT; i++) {
		if (cbc_thrs[i].tid == tid) {
			e = &cbc_thrs[i];
			break;
		}
	}
	if (!e) {
		pthread_mutex_unlock(&cbc_thr_mu);
		return -3; /* ESRCH */
	}
	if (e->detached || e->joined) {
		pthread_mutex_unlock(&cbc_thr_mu);
		return -22; /* EINVAL */
	}
	e->joined = 1;
	h = e->host;
	pthread_mutex_unlock(&cbc_thr_mu);

	(void)pthread_join(h, NULL);

	pthread_mutex_lock(&cbc_thr_mu);
	if (retval)
		*retval = e->retval;
	e->tid = 0;
	pthread_mutex_unlock(&cbc_thr_mu);
	return 0;
}

static int64_t thread_detach_run(uint64_t tid)
{
	uint32_t i;
	struct cbc_thread_ent *e = NULL;
	pthread_t h;

	pthread_mutex_lock(&cbc_thr_mu);
	for (i = 0; i < CBC_AOT_SIGNAL_SLOT; i++) {
		if (cbc_thrs[i].tid == tid) {
			e = &cbc_thrs[i];
			break;
		}
	}
	if (!e) {
		pthread_mutex_unlock(&cbc_thr_mu);
		return -3; /* ESRCH */
	}
	if (e->detached || e->joined) {
		pthread_mutex_unlock(&cbc_thr_mu);
		return -22; /* EINVAL */
	}
	e->detached = 1;
	h = e->host;
	if (e->exited)
		e->tid = 0;
	pthread_mutex_unlock(&cbc_thr_mu);

	(void)pthread_detach(h);
	return 0;
}

static uint64_t thread_self_run(void)
{
	return thr_self_id;
}
#endif /* !_WIN32 */

/* a thunk's call, or cbc_aot_enter's: DESC the function's descriptor (cbc_aot_fns); REGS rdi to r9, then
 * xmm0 to xmm7, as the thunk saved them -> r0, which the thunk gives as rax and xmm0. A function whose
 * arguments the registers do not carry, or a run that ends otherwise than by the function's return, is said:
 * the process ends with status 3 */
CBCAOT_EXPORT uint64_t cbc_aot_call(const uint8_t *desc, const uint64_t *regs)
{
	const char *sig = (const char *)desc + 8, *c;
	uint64_t pc, r, fault = 0;
	uint32_t slot, ni = 0;
#if defined(_WIN32) && defined(__x86_64__)
	const uint32_t max_int_args = 4;
	uint64_t packed[14];
#else
	const uint32_t max_int_args = 6;
#endif

	memcpy(&pc, desc, 8);
	for (c = sig + 1; *c; c++)
		ni += *c == 'i';
	if (sig[0] == 0 || ni > max_int_args) {
		fprintf(stderr, "cbcaot: the host called %s at 0x%" PRIx64 ", whose ", sig + strlen(sig) + 1, pc);
		if (sig[0] == 0)
			fprintf(stderr, "arguments or result have no letters in the host table (variable arguments, more "
				"than 8, or one that is no integer, pointer or floating value)\n");
		else
			fprintf(stderr, "signature %s passes the seventh of its %" PRIu32 " integer arguments on the "
				"stack, which no way in reads\n", sig, ni);
		exit(3);
	}
	if (CTIL_N(host_aot_load)() != 0)
		exit(2);
	slot = CTIL_N(host_aot_slot)();
	if (slot >= CBC_AOT_THREADS)
		exit(3);
#if defined(_WIN32) && defined(__x86_64__)
	{
		/* Win64 x64 ABI uses shared positional slots (RCX/XMM0 .. R9/XMM3); repack into SysV order for aot_call. */
		uint32_t pi = 0, pf = 0, pos = 0;
		memset(packed, 0, sizeof packed);
		for (c = sig + 2; *c && pos < 4; c++, pos++) {
			if (*c == 'i')
				packed[pi++] = regs[pos];
			else if (*c == 'd' || *c == 'f')
				packed[6 + pf++] = regs[6 + pos];
		}
		regs = packed;
	}
#endif
	r = CTIL_N(aot_call)(slot, pc, (uint64_t)(uintptr_t)(desc + 8), (uint64_t)(uintptr_t)regs,
			     (uint64_t)(uintptr_t)&fault);
	call_end(fault);
	return r;
}

#ifndef _WIN32
/* A signal's handler, a function of the image that the program gave the bitcode's sys signal (the unix
 * resolute's cbc_signal_hook, set at load): it runs on a state of its own, the last slot, with its own stack and
 * TLS block, as a thread would, while the state it came on waits where the signal found it. One handler at a
 * time: a signal that comes while one runs is said, and its handler does not run. A handler that ends the
 * program (exit, _exit) ends the process with its status */
static int sig_busy;

static void signal_run(uint64_t pc, int sig)
{
	static const char letters[] = "v:i";
	uint64_t regs[14] = {(uint64_t)sig}, fault = 0;

	if (__atomic_exchange_n(&sig_busy, 1, __ATOMIC_ACQUIRE)) {
		static const char m[] = "cbcaot: a signal came while a handler ran: its handler does not run\n";

		(void)!write(2, m, sizeof m - 1);
		return;
	}
	(void)CTIL_N(aot_call)(CBC_AOT_SIGNAL_SLOT, pc, (uint64_t)(uintptr_t)letters, (uint64_t)(uintptr_t)regs,
			       (uint64_t)(uintptr_t)&fault);
	__atomic_store_n(&sig_busy, 0, __ATOMIC_RELEASE);
	call_end(fault);
}

static void signal_run_info(uint64_t pc, int sig, uint64_t info, uint64_t uctx)
{
	static const char letters[] = "v:iii";
	uint64_t regs[14] = {(uint64_t)sig, info, uctx}, fault = 0;

	if (__atomic_exchange_n(&sig_busy, 1, __ATOMIC_ACQUIRE)) {
		static const char m[] = "cbcaot: a signal came while a handler ran: its handler does not run\n";

		(void)!write(2, m, sizeof m - 1);
		return;
	}
	(void)CTIL_N(aot_call)(CBC_AOT_SIGNAL_SLOT, pc, (uint64_t)(uintptr_t)letters, (uint64_t)(uintptr_t)regs,
			       (uint64_t)(uintptr_t)&fault);
	__atomic_store_n(&sig_busy, 0, __ATOMIC_RELEASE);
	call_end(fault);
}
#endif /* !_WIN32 */
