/* start.c - where LV2 starts the kit: the entry's descriptor, the process and module parameters, main, the exit.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * LV2 loads the program's segments, zeroes what they have in memory and not in the file, gives the main thread the
 * stack the process parameters ask for and enters the firmware's liblv2, which sets up the thread's own storage
 * (r13, from PT_TLS) and calls the entry: r3 argc, r4 argv, r5 envp, arrays of 64-bit addresses, r2 the
 * descriptor's TOC (src/sys/ps3/loader/boot.lisp has the same from the other side). Nothing is left to set up here.
 */
#include "lv2prx.h"

int main(int argc, char **argv, char **envp);

/* a stack of 1 MiB, the most LV2 gives ([PS3CON]: in bytes; a size it does not take gives 64 KiB). SDK 1.92's
 * version words and the priority 1001 are [PSL1GHT]'s, ppu/include/sys/process.h */
__attribute__((used, aligned(8), section(".sys_proc_param"))) static const struct lv2_proc_param proc_param = {
	.size = sizeof(struct lv2_proc_param),
	.magic = 0x13BCC5F6u,
	.version = 0x00009000u,
	.sdk_version = 0x00192001u,
	.prio = 1001,
	.stack = 0x00100000u,
	.malloc_page = 0x00100000u,
	.ppc_seg = 0,
};

/* the module parameters: where the tables of what the kit exports (nothing) and imports are (lv2.ld collects the
 * imports' entries in .lib.stub). In assembly: C has no 32-bit address constant on a 64-bit machine */
__asm__(".pushsection .sys_proc_prx_param,\"a\",@progbits\n"
	".balign 8\n"
	".long 0x28, 0x1B434CEC, 2, 0\n"
	".long __libentstart, __libentend, __libstubstart, __libstubend\n"
	".short 0x0101, 0\n"
	".long 0\n"
	".popsection\n");

/* the end is liblv2's, which runs what its modules registered for it. So every program imports a function of liblv2:
 * one with no import at all and the root flag that make_self sets is, to our PS3 kit, a system program that sets
 * itself up, and gets no thread-local storage (ldr-self-managed-p, src/sys/ps3/loader/boot.lisp; what a console does
 * with one is not known) */
LV2_PRX(void, sys_process_exit, int32_t status);

__attribute__((used, noreturn)) static void lv2_enter(uint64_t argc, char **argv, char **envp)
{
	int status = main((int)argc, argv, envp);

	sys_process_exit(status);
	lv2_exit(status);
}

LV2_OPD(lv2_start, lv2_enter); /* lv2.ld's ENTRY */
