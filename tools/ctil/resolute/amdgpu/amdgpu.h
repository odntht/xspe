/* amdgpu.h - the amdgpu resolute's functions (amdgpu.c): src/isa/rdna/kmd.lisp's defhosts.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The system calls Linux's amdgpu DRM kernel driver takes, with no Mesa, no libdrm, no ROCm and no HSA:
 * open, close, ioctl, mmap, over an 8 KiB block of bytes this file owns (the argument block). What the
 * ioctls are and what their structs hold is the description's (src/isa/rdna/kmd.lisp). Off Linux every
 * open answers -ENOSYS's value (38) and the description says so.
 */
#ifndef CTIL_AMDGPU_H
#define CTIL_AMDGPU_H

#include <stdint.h>

#include "ctilrt.h"

/* open PATH (followed by N in decimal when N >= 0) read-write, close-on-exec: an fd, or -errno */
int32_t CTIL_N(host_amdgpu_open)(const char *path, int32_t n);
/* open the render node of the card at PLACE on the PCI bus (domain << 16 | bus << 8 | device << 3 | function): an fd or
 * -errno, -ENODEV when no card with a render node is there */
int32_t CTIL_N(host_amdgpu_open_place)(uint32_t place);
/* 1 when the setting AMDGPU_DEVICE names a node; say_env writes that name */
uint32_t CTIL_N(host_amdgpu_env_given)(void);
void CTIL_N(host_amdgpu_say_env)(void);
/* open the node the setting AMDGPU_DEVICE names: an fd or -errno; -ENOENT when unset too (env_given tells them apart) */
int32_t CTIL_N(host_amdgpu_open_env)(void);
void CTIL_N(host_amdgpu_close)(int32_t fd);
/* eventfd, -2 for sync_file only, or -1 to keep DRM_IOCTL_SYNCOBJ_WAIT */
int32_t CTIL_N(host_amdgpu_fence_open)(int32_t fd);
/* Wait to an absolute monotonic deadline. Consume only a private event counter. */
int32_t CTIL_N(host_amdgpu_fence_wait)(int32_t fd, uint32_t consume, uint64_t deadline);
/* ioctl(FD, REQUEST, the argument block): 0, or -errno (EINTR and EAGAIN retried) */
int32_t CTIL_N(host_amdgpu_ioctl)(int32_t fd, uint64_t request);
/* the argument block (8 KiB): cleared, written, read little-endian at a byte offset */
void CTIL_N(host_amdgpu_arg_clear)(void);
void CTIL_N(host_amdgpu_arg_set32)(uint32_t off, uint32_t v);
void CTIL_N(host_amdgpu_arg_set64)(uint32_t off, uint64_t v);
uint32_t CTIL_N(host_amdgpu_arg_get32)(uint32_t off);
uint64_t CTIL_N(host_amdgpu_arg_get64)(uint32_t off);
/* the block's address plus OFF: a pointer an argument struct holds */
uint64_t CTIL_N(host_amdgpu_arg_addr)(uint32_t off);
/* 1 when the block holds TEXT and a 0 at OFF */
uint32_t CTIL_N(host_amdgpu_arg_is)(uint32_t off, const char *text);
/* mmap(FD, OFFSET, SIZE), read-write, shared: a map number from 1, 0 when it fails (see _errno) */
uint32_t CTIL_N(host_amdgpu_map)(int32_t fd, uint64_t offset, uint64_t size);
void CTIL_N(host_amdgpu_unmap)(uint32_t map);
void CTIL_N(host_amdgpu_map_write32)(uint32_t map, uint64_t off, uint32_t v);
void CTIL_N(host_amdgpu_map_write64)(uint32_t map, uint64_t off, uint64_t v);
uint32_t CTIL_N(host_amdgpu_map_read32)(uint32_t map, uint64_t off);
uint64_t CTIL_N(host_amdgpu_map_read64)(uint32_t map, uint64_t off);
/* COUNT u32/u64 words copied by memcpy between a mapped BO at OFF and WORDS[FROM..FROM+COUNT) */
void CTIL_N(host_amdgpu_map_put_span)(uint32_t map, uint64_t off, const uint32_t *words, uint32_t from, uint32_t count);
void CTIL_N(host_amdgpu_map_put_pages)(uint32_t map, uint64_t off, const uint32_t *words, uint32_t from, uint32_t count);
void CTIL_N(host_amdgpu_map_put_span64)(uint32_t map, uint64_t off, const uint64_t *words, uint32_t from, uint32_t count);
void CTIL_N(host_amdgpu_map_get_span)(uint32_t map, uint64_t off, uint32_t *words, uint32_t from, uint32_t count);
/* host virtual address of a 1048576-u32 page array (for DRM_IOCTL_AMDGPU_GEM_USERPTR) */
uint64_t CTIL_N(host_amdgpu_pages_addr)(const uint32_t *words);
/* N bytes of the map at OFF copied to guest memory at EA (a trap outside the map or past guest memory's top) */
void CTIL_N(host_amdgpu_map_to_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n);
void CTIL_N(host_amdgpu_map_from_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n);
/* N pixels of the map at OFF (R G B X, or B G R X with SRC_BGRX) stored at the host address DST (0: nowhere) in the
   order DST_BGRX gives, one pass -> with HASH the 64-bit FNV-1a of each pixel's R << 16 | G << 8 | B, else 0
   (src/isa/rdna/kmd.lisp, HOST-AMDGPU-MAP-TO-HOST) */
uint64_t CTIL_N(host_amdgpu_map_to_host)(uint32_t map, uint64_t off, uint64_t dst, uint32_t n, uint32_t src_bgrx,
                                         uint32_t dst_bgrx, uint32_t hash);
/* the last failure's errno, and an errno's text printed (strerror) */
int32_t CTIL_N(host_amdgpu_errno)(void);
void CTIL_N(host_amdgpu_say_errno)(int32_t e);
/* the N bytes at OFF of the block printed as text */
void CTIL_N(host_amdgpu_say_arg)(uint32_t off, uint32_t n);
/* CLOCK_MONOTONIC in nanoseconds */
uint64_t CTIL_N(host_amdgpu_now_ns)(void);
/* 0 on real hardware/resolute; 1 under the Lisp reference kernel (kmd.lisp) */
uint32_t CTIL_N(host_amdgpu_is_ref)(void);
/* W x H RGBA8 pixels at OFF in map (row stride SRC_PITCH bytes) written to guest EA (row stride DST_PITCH bytes),
   shuffling RGBA bytes per SH0..SH3 (byte index 0..3 into RGBA, 4 = 0x00, 5 = 0xFF) into 32-bit little-endian guest words */
void CTIL_N(host_amdgpu_map_to_guest_rgba32)(uint32_t map, uint64_t off, uint32_t src_pitch, uint32_t ea,
                                             uint32_t dst_pitch, uint32_t w, uint32_t h, uint32_t sh0, uint32_t sh1,
                                             uint32_t sh2, uint32_t sh3);

#endif
