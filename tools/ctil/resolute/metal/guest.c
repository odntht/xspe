/* guest.c - Metal presenter guest-memory upload helper.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Kept separate from present.m so standalone Metal resolute tests
 * (tests/isa/mtl/resolute.cmake) can link without mem.lisp / unix.h.
 */
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

#include "metal.h"
#include "../vulkan/swapcopy.h"
#include "unix.h"

/* 1 when guest memory is one flat host mapping with no software alias page table: its pages are contiguous
   and cannot move independently, so a Metal buffer may import a range where it is */
uint32_t CTIL_N(host_mtlp_guest_pinned)(void)
{
#if CTIL_SOFT_ALIAS
	if (__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE) != NULL)
		return 0;
#endif
	return CTIL_N(mem) != NULL ? 1u : 0u;
}

/* the largest page-multiple guest window a 32-bit byte count can import */
uint32_t CTIL_N(host_mtlp_guest_size)(void)
{
	return CTIL_MEM_SIZE >= 0x100000000ull ? 0xFFFFF000u : (uint32_t)CTIL_MEM_SIZE;
}

/* the host page size a no-copy Metal buffer's range is aligned to */
uint32_t CTIL_N(host_mtlp_guest_page)(void)
{
	long pg = sysconf(_SC_PAGESIZE);
	return pg > 0 ? (uint32_t)pg : 4096u;
}

/* the host address of EA..EA+BYTES in a flat unaliased guest memory, else 0 */
uint64_t CTIL_N(host_mtlp_guest_flat)(uint32_t ea, uint32_t bytes)
{
#if CTIL_SOFT_ALIAS
	if (__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_ACQUIRE) != NULL)
		return 0;
#endif
	if (!CTIL_N(mem) || bytes == 0 || (uint64_t)ea + bytes > CTIL_MEM_SIZE)
		return 0;
	return (uint64_t)(uintptr_t)(CTIL_N(mem) + ea);
}

/* the generation of the guest memory mapping: a state load maps it again */
uint32_t CTIL_N(host_mtlp_guest_gen)(void)
{
	return CTIL_N(host_fmem_gen)();
}

void CTIL_N(host_mtlp_put_guest)(uint32_t offset, uint32_t ea, uint32_t bytes, uint32_t swap)
{
	uint32_t size = CTIL_N(host_mtlp_upload_size)();
	uint8_t *src;
	uint32_t i;
	if (bytes == 0 || (uint64_t)offset + bytes > size || (uint64_t)ea + bytes > 0x100000000ull)
		return;
	src = CTIL_N(mem_span)(ea, bytes);
	if (src != NULL) {
		if (swap <= 1) {
			for (i = 0; i + 4u <= bytes; i += 4u) {
				uint32_t v;
				memcpy(&v, src + i, 4);
				CTIL_N(host_mtlp_put32)(offset + i, v);
			}
			for (; i < bytes; i++)
				CTIL_N(host_mtlp_put8)(offset + i, src[i]);
			return;
		}
	}
	{
		uint8_t *tmp = (uint8_t *)malloc(bytes);
		uint8_t *sw = tmp;
		if (!tmp)
			return;
		CTIL_N(mem_copy_from)(tmp, ea, bytes);
		if (swap > 1) {
			sw = (uint8_t *)malloc(bytes);
			if (!sw) {
				free(tmp);
				return;
			}
			swap_copy(sw, tmp, bytes, swap);
			free(tmp);
		}
		for (i = 0; i + 4u <= bytes; i += 4u) {
			uint32_t v;
			memcpy(&v, sw + i, 4);
			CTIL_N(host_mtlp_put32)(offset + i, v);
		}
		for (; i < bytes; i++)
			CTIL_N(host_mtlp_put8)(offset + i, sw[i]);
		free(sw);
	}
}

/* BYTES from the upload buffer at OFFSET into guest memory at EA, every SWAP bytes reversed, in 4 KiB
   chunks: a span is swapped in place, else swap_copy on a stack buffer per chunk (mirrors
   tools/ctil/resolute/vulkan/present.c's host_vkp_get_guest) */
static void get_guest(uint32_t ea, uint32_t offset, uint32_t bytes, uint32_t swap)
{
	const uint8_t *src;
	uint8_t *dst;
	if (bytes == 0)
		return;
	src = CTIL_N(host_mtlp_upload_ptr)() + offset;
	dst = CTIL_N(mem_span)(ea, bytes);
	if (dst != NULL) {
		swap_copy(dst, src, bytes, swap);
		return;
	}
	if (swap <= 1) {
		CTIL_N(mem_copy_to)(ea, src, bytes);
		return;
	}
	if (swap <= 4096) {
		uint8_t buf[4096];
		uint32_t step = (4096u / swap) * swap;
		while (bytes >= swap) {
			uint32_t n = bytes < step ? (bytes / swap) * swap : step;
			swap_copy(buf, src, n, swap);
			CTIL_N(mem_copy_to)(ea, buf, n);
			src += n;
			ea += n;
			bytes -= n;
		}
		return;
	}
	{
		uint8_t *tmp = (uint8_t *)malloc(bytes);
		if (!tmp)
			return;
		swap_copy(tmp, src, bytes, swap);
		CTIL_N(mem_copy_to)(ea, tmp, bytes);
		free(tmp);
	}
}

/* HEIGHT packed rows of ROW_BYTES from the upload buffer at OFFSET into guest memory at EA with
   stride DST_PITCH, every SWAP bytes reversed, in one call */
void CTIL_N(host_mtlp_get_guest_rect)(uint32_t ea, uint32_t offset, uint32_t row_bytes, uint32_t height,
	uint32_t dst_pitch, uint32_t swap)
{
	uint32_t y;
	uint64_t total_src, total_dst;
	uint8_t *dst_span;
	if (!CTIL_N(host_mtlp_upload_ptr)() || row_bytes == 0 || height == 0)
		return;
	if (dst_pitch < row_bytes)
		dst_pitch = row_bytes;
	total_src = (uint64_t)offset + (uint64_t)row_bytes * height;
	total_dst = (uint64_t)ea + (uint64_t)(height - 1u) * dst_pitch + row_bytes;
	if (total_src > CTIL_N(host_mtlp_upload_size)() || total_dst > 0x100000000ull)
		return;
	dst_span = CTIL_N(mem_span)(ea, (uint32_t)(total_dst - ea));
	if (dst_span != NULL) {
		const uint8_t *src = CTIL_N(host_mtlp_upload_ptr)() + offset;
		if (dst_pitch == row_bytes) {
			swap_copy(dst_span, src, row_bytes * height, swap);
			return;
		}
		for (y = 0; y < height; y++)
			swap_copy(dst_span + (size_t)y * dst_pitch, src + (size_t)y * row_bytes, row_bytes, swap);
		return;
	}
	for (y = 0; y < height; y++)
		get_guest((uint32_t)(ea + (uint64_t)y * dst_pitch), offset + y * row_bytes, row_bytes, swap);
}
