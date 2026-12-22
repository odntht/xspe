/* lv2gcm.c - the RSX of winlv2.c by the firmware's cellGcmSys (XSPE_WINDOW_HOST=lv2_gcm).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The way of Amberlith's PS3 screen, which runs on a console: the driver over 1 MiB of main memory, which holds the
 * RSX's command buffer. A flip is a command in it, and the RSX runs what is before the control register's put.
 */
#include "winlv2.h"

#include "../lv2/lv2prx.h"

LV2_PRX(int32_t, _cellGcmInitBody, uint32_t context, uint32_t command_bytes, uint32_t io_bytes, uint32_t io);
LV2_PRX(void, cellGcmGetConfiguration, uint32_t configuration);
LV2_PRX(uint32_t, cellGcmGetControlRegister, void);
LV2_PRX(int32_t, cellGcmAddressToOffset, uint32_t address, uint32_t offset);
LV2_PRX(void, cellGcmSetFlipMode, uint32_t mode);
LV2_PRX(int32_t, cellGcmSetDisplayBuffer, uint32_t id, uint32_t offset, uint32_t pitch, uint32_t w, uint32_t h);
LV2_PRX(int32_t, cellGcmSetFlip, uint32_t context, uint32_t id);
LV2_PRX(void, cellGcmSetWaitFlip, uint32_t context);
LV2_PRX(uint32_t, cellGcmGetFlipStatus, void);
LV2_PRX(void, cellGcmResetFlipStatus, void);

/* [PSL1GHT] (ppu/include/rsx/gcm_sys.h): the command buffer, the driver's configuration, the control registers */
struct gcm_context {
	uint32_t begin, end, current, callback;
};
struct gcm_configuration {
	uint32_t local, io, local_bytes, io_bytes, memory_hz, core_hz;
};
struct gcm_control {
	uint32_t put, get, ref;
};

enum {
	COMMAND_BYTES = 0x10000,        /* the command buffer: a flip a picture is all it carries */
	IO_BYTES = 0x100000,            /* main memory is mapped for the RSX by the MiB */
	PAGE_1M = 0x400,
	FLIP_VSYNC = 2,
	FLIP_DONE = 0
};

static uint32_t context, control;

uint32_t lv2win_open(uint32_t *bytes)
{
	struct gcm_configuration c = { 0 };
	uint32_t io = 0;
	if (LV2_CALL(0, "the RSX's main memory", sys_memory_allocate, IO_BYTES, PAGE_1M, lv2_ptr(&io)) != 0 ||
	    LV2_PRX_CALL("the RSX", _cellGcmInitBody, lv2_ptr(&context), COMMAND_BYTES, IO_BYTES, io) != 0)
		return 0;
	control = cellGcmGetControlRegister();
	cellGcmGetConfiguration(lv2_ptr(&c));
	*bytes = c.local_bytes;
	return c.local;
}

int lv2win_vsync(void)
{
	cellGcmSetFlipMode(FLIP_VSYNC);
	return 0;
}

int lv2win_buffer(uint32_t k, uint32_t offset, uint32_t pitch, uint32_t w, uint32_t h)
{
	return LV2_PRX_CALL("a display buffer", cellGcmSetDisplayBuffer, k, offset, pitch, w, h) == 0 ? 0 : -1;
}

int lv2win_flip(uint32_t k)
{
	const volatile struct gcm_context *c = (const volatile struct gcm_context *)(uintptr_t)context;
	uint32_t offset = 0;
	cellGcmResetFlipStatus();
	if (LV2_PRX_CALL("a flip", cellGcmSetFlip, context, k) != 0)
		return -1;
	/* the commands are in memory before the RSX is told of them */
	__asm__ __volatile__("sync" : : : "memory");
	if (LV2_PRX_CALL("the command buffer's end", cellGcmAddressToOffset, c->current, lv2_ptr(&offset)) != 0)
		return -1;
	((volatile struct gcm_control *)(uintptr_t)control)->put = offset;
	/* what comes after it in the command buffer waits for the flip */
	cellGcmSetWaitFlip(context);
	return 0;
}

int lv2win_flipped(void)
{
	return cellGcmGetFlipStatus() == FLIP_DONE;
}
