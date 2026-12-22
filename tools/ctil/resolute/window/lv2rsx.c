/* lv2rsx.c - the RSX of winlv2.c by LV2's syscalls alone (XSPE_WINDOW_HOST=lv2_rsx): no library between.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The processor writes the pictures into the RSX's memory itself, so the RSX draws nothing and no thread takes its
 * interrupts. The calls, their order and their arguments are those the firmware's own libgcm_sys makes, system
 * software 4.93 ([PS3GCMSYS], docs/refs.md).
 *
 * A flip is the RSX's own work, by the commands libgcm_sys writes for one, the wait for the display among them: a word
 * of the device area is given 0 and the display gives it 1. LV2 has a syscall that flips too (package 0x102), but a
 * console shows nothing, whatever it counts, before a context's second flip with that wait (src/isa/rsx/README.md,
 * "When a flip is shown").
 */
#include "winlv2.h"

#include "../lv2/lv2.h"
#include "../lv2/lv2core.h"

/* sys_rsx_context_attribute's packages, and sys_rsx_attribute's */
enum {
	CONTEXT_VSYNC = 0x101, CONTEXT_BUFFER = 0x104, CONTEXT_FLIP_STATUS = 0x10A,
	CONTEXT_FIFO = 0x001, DEVICE_FLIP_MODE = 2
};
/* A command: its count and its method. The memory of a label is named before the label is written: a console hung on a
 * program that did not. */
#define COMMAND(method) (1u << 18 | (method))
#define JUMP(offset) (0x20000000u | (offset))
enum {
	SET_LABELS = 0x60, LABEL_OFFSET = 0x64, LABEL_ACQUIRE = 0x68, LABEL_WRITE = 0x6C,
	SET_DRIVER = 0xE000, DRIVER_FLIP = 0xE920, DRIVER_QUEUE = 0xE940, /* + 4 x head */
	LABELS = 0x66616661, DISPLAY = 0x56616661, DISPLAY_LABEL = 0x30
};
#define DRIVER 0xCAFEBABEu

enum {
	DEVICE = 8,
	/* what libgcm_sys asks for a program of this SDK word (start.c, 1.92): the RSX's memory, the context's mode.
	   A program of SDK 2.2 or later is given 0xF900000 bytes */
	LOCAL_BYTES = 0xEA00000,
	SYSTEM_MODE = 0x200,
	HEAD = 1,                       /* the video output's */
	MODE_VSYNC = 2,
	DRIVER_VERSION = 0x211,
	IO_BYTES = 0x100000, PAGE_1M = 0x400,   /* main memory is mapped for the RSX by the MiB */
	COMMANDS = 0x1000,                      /* where the commands start in it, as libgcm_sys's do */
	SLOT_BYTES = 0x100                      /* a flip's commands, and the jump to the other slot */
};
#define IO_FLAGS 0xE000000000000800ull
#define FLIP_DONE 0x80000000u

/* the context's words that LV2 keeps for the program (src/sys/ps3/lv2/gcmsys.lisp, RsxDriverInfo) */
enum { INFO_VERSION = 0, INFO_CHANNEL = 0x0C, INFO_HEADS = 0x10B8, INFO_HEAD_BYTES = 0x40, INFO_FLIP_FLAGS = 8 };

static uint32_t context, info, control, io, slot;

static uint32_t word(uint32_t at) { return *(const volatile uint32_t *)(uintptr_t)at; }

static int attribute(const char *what, uint32_t package, uint64_t a, uint64_t b, uint64_t c)
{
	return LV2_CALL(0, what, sys_rsx_context_attribute, context, package, a, b, c, 0) == 0 ? 0 : -1;
}

uint32_t lv2win_open(uint32_t *bytes)
{
	uint64_t device = 0, unused = 0, local = 0, dma = 0, driver = 0, report = 0;
	uint32_t memory = 0;
	/* sys_rsx_memory_allocate's 15 is libgcm_sys 4.93's; [RPCS3] notes 16 there (lv2/sys_rsx.cpp) */
	if (LV2_CALL(0, "the RSX", sys_rsx_device_map, lv2_ptr(&device), lv2_ptr(&unused), DEVICE) != 0 ||
	    LV2_CALL(0, "the RSX's memory", sys_rsx_memory_allocate, lv2_ptr(&memory), lv2_ptr(&local), LOCAL_BYTES, 0x80000,
		     0x300000, 15, 8) != 0 ||
	    LV2_CALL(0, "the RSX's context", sys_rsx_context_allocate, lv2_ptr(&context), lv2_ptr(&dma), lv2_ptr(&driver),
		     lv2_ptr(&report), memory, SYSTEM_MODE) != 0)
		return 0;
	info = (uint32_t)driver;
	control = (uint32_t)dma + 0x40; /* put, get, the reference */
	if (word(info + INFO_VERSION) != DRIVER_VERSION) {
		lv2_puts("window: the RSX driver's version is ");
		CTIL_N(host_write_udec)(word(info + INFO_VERSION));
		lv2_puts(", and this way knows ");
		CTIL_N(host_write_udec)(DRIVER_VERSION);
		lv2_puts(" alone\n");
		return 0;
	}
	/* no flip is owed at the start, on either head */
	if (attribute("the first head's flip status", CONTEXT_FLIP_STATUS, 0, 0, FLIP_DONE) != 0 ||
	    attribute("the second head's flip status", CONTEXT_FLIP_STATUS, HEAD, 0, FLIP_DONE) != 0)
		return 0;
	if (LV2_CALL(0, "the RSX's main memory", sys_memory_allocate, IO_BYTES, PAGE_1M, lv2_ptr(&io)) != 0 ||
	    LV2_CALL(0, "the RSX's main memory", sys_rsx_context_iomap, context, 0, io, IO_BYTES, IO_FLAGS) != 0 ||
	    attribute("the command buffer", CONTEXT_FIFO, COMMANDS, COMMANDS, 0) != 0)
		return 0;
	*bytes = LOCAL_BYTES;
	return (uint32_t)local;
}

int lv2win_vsync(void)
{
	if (LV2_CALL(0, "the flip mode", sys_rsx_attribute, DEVICE_FLIP_MODE, HEAD, 0, 0, 0) != 0)
		return -1;
	return attribute("the flip mode", CONTEXT_VSYNC, HEAD, MODE_VSYNC, 0);
}

int lv2win_buffer(uint32_t k, uint32_t offset, uint32_t pitch, uint32_t w, uint32_t h)
{
	return attribute("a display buffer", CONTEXT_BUFFER, k, (uint64_t)w << 32 | h, (uint64_t)pitch << 32 | offset);
}

/* Two slots of commands, one flip each, that end with a jump to each other: PUT at the start of the next slot lets the
 * RSX run this one. The caller asks for a flip when the last one is done, so the RSX waits at this slot's start. */
int lv2win_flip(uint32_t k)
{
	const uint32_t next = COMMANDS + (slot ^ 1) * SLOT_BYTES, commands[] = {
		COMMAND(SET_LABELS), LABELS, COMMAND(SET_DRIVER), DRIVER,
		COMMAND(DRIVER_QUEUE + 4 * HEAD), k,
		COMMAND(SET_LABELS), DISPLAY, COMMAND(LABEL_OFFSET), DISPLAY_LABEL, COMMAND(LABEL_WRITE), 0,
		COMMAND(LABEL_ACQUIRE), 1, COMMAND(SET_LABELS), LABELS,
		COMMAND(LABEL_OFFSET), 16 * HEAD, COMMAND(LABEL_WRITE), 0xFFFFFFFFu,
		COMMAND(DRIVER_FLIP + 4 * HEAD), 0x80000000u | word(info + INFO_CHANNEL) << 8 | k,
		JUMP(next),
	};
	volatile uint32_t *to = (volatile uint32_t *)(uintptr_t)(io + COMMANDS + slot * SLOT_BYTES);
	uint32_t i;
	_Static_assert(sizeof commands <= SLOT_BYTES, "a flip's commands fit its slot");
	/* the head's flip bit cleared: LV2 sets it when the flip is done */
	if (attribute("the flip status", CONTEXT_FLIP_STATUS, HEAD, ~FLIP_DONE, 0) != 0)
		return -1;
	for (i = 0; i < sizeof commands / sizeof commands[0]; i++)
		to[i] = commands[i];
	__asm__ __volatile__("sync" : : : "memory");
	*(volatile uint32_t *)(uintptr_t)control = next;
	slot ^= 1;
	return 0;
}

int lv2win_flipped(void)
{
	return (word(info + INFO_HEADS + HEAD * INFO_HEAD_BYTES + INFO_FLIP_FLAGS) & FLIP_DONE) != 0;
}
