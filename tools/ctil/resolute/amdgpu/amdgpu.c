/* amdgpu.c - the amdgpu resolute: open, ioctl and mmap on Linux's amdgpu DRM driver (amdgpu.h).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * src/isa/rdna/kmd.lisp says which render node, which ioctl and what its struct holds; this file makes
 * the calls on Linux (/dev/dri/renderD*). The argument block (8 KiB) is aligned for any struct the
 * ioctls take. A bad offset into the block or a map is a trap, never a write elsewhere.
 * It goes with the unix resolute (a derivative of it: the console, the trap and main are unix's).
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "amdgpu.h"
#include "unix.h"
#include "../common/setting.h" /* --amdgpu-device: the platform's store */

#define AMDGPU_ARG_BYTES 8192
#define AMDGPU_MAPS 32

/* aligned for every struct the ioctls take (their widest member is 8 bytes). Each thread has its own: it fills the
 * block and makes the call itself, and two cards may be at work on two threads */
static CTIL_TLS union {
    unsigned char b[AMDGPU_ARG_BYTES];
    uint64_t align;
} block;
#define arg block.b
static CTIL_TLS int last_errno;

static unsigned char *arg_at(uint32_t off, uint32_t bytes)
{
    if (off > AMDGPU_ARG_BYTES || bytes > AMDGPU_ARG_BYTES - off) {
        CTIL_TRAP_HOST("an argument block access past its 8192 bytes", "amdgpu");
        return arg;
    }
    return arg + off;
}

void CTIL_N(host_amdgpu_arg_clear)(void) { memset(arg, 0, AMDGPU_ARG_BYTES); }

void CTIL_N(host_amdgpu_arg_set32)(uint32_t off, uint32_t v) { memcpy(arg_at(off, 4), &v, 4); }

void CTIL_N(host_amdgpu_arg_set64)(uint32_t off, uint64_t v) { memcpy(arg_at(off, 8), &v, 8); }

uint32_t CTIL_N(host_amdgpu_arg_get32)(uint32_t off)
{
    uint32_t v;
    memcpy(&v, arg_at(off, 4), 4);
    return v;
}

uint64_t CTIL_N(host_amdgpu_arg_get64)(uint32_t off)
{
    uint64_t v;
    memcpy(&v, arg_at(off, 8), 8);
    return v;
}

uint64_t CTIL_N(host_amdgpu_arg_addr)(uint32_t off) { return (uint64_t)(uintptr_t)arg_at(off, 0); }

uint32_t CTIL_N(host_amdgpu_arg_is)(uint32_t off, const char *text)
{
    char tbuf[256];
    const char *ht = ctil_kit_name(text, tbuf, sizeof tbuf);
    size_t n = strlen(ht);
    unsigned char *p = arg_at(off, (uint32_t)n + 1);
    return memcmp(p, ht, n) == 0 && p[n] == 0;
}

void CTIL_N(host_amdgpu_say_arg)(uint32_t off, uint32_t n)
{
    unsigned char *p = arg_at(off, n);
    uint32_t len = 0;
    char text[AMDGPU_ARG_BYTES + 1];
    while (len < n && p[len])
        len++;
    memcpy(text, p, len);
    text[len] = 0;
    CTIL_N(host_write_host_string)(text);
}

int32_t CTIL_N(host_amdgpu_errno)(void) { return last_errno; }

void CTIL_N(host_amdgpu_say_errno)(int32_t e) { CTIL_N(host_write_host_string)(strerror(e)); }

uint32_t CTIL_N(host_amdgpu_env_given)(void)
{
    const char *p = CTIL_N(setting)("AMDGPU_DEVICE");
    return p && *p;
}

void CTIL_N(host_amdgpu_say_env)(void)
{
    const char *p = CTIL_N(setting)("AMDGPU_DEVICE");
    CTIL_N(host_write_host_string)(p ? p : "");
}

/* Availability is a property of the target, headers and runtime. Keep the
 * wait ring with the render node, separate from the frame pump's live CQEs. */
#if defined(__linux__) && defined(CTIL_WAIT_IO_URING)
#define CTIL_DRM_WAIT 1
#include "../unix/uring.h"
#ifdef CTIL_URING_COMPLETIONS
#include <sys/eventfd.h>
/* Each thread keeps its own single-issuer completion ring (uring.h) so two cards on two threads do not share one. */
static CTIL_TLS struct uring_completion completion;
static CTIL_TLS int completion_owner = -1;
#endif
#endif

int32_t CTIL_N(host_amdgpu_fence_open)(int32_t fd)
{
#ifdef CTIL_URING_COMPLETIONS
    if (completion_owner != fd) {
        uring_completion_close(&completion);
        completion_owner = fd;
    }
    if (uring_completion_open(&completion) == 1) {
#if CTIL_LINUX_AT_LEAST(6, 6)
        int e = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
        if (e >= 0)
            return e;
#endif
        return -2;
    }
#else
    (void)fd;
#endif
    return -1;
}

int32_t CTIL_N(host_amdgpu_fence_wait)(int32_t fd, uint32_t consume, uint64_t deadline)
{
#ifdef CTIL_URING_COMPLETIONS
    return uring_wait_fd(&completion, fd, consume != 0, deadline);
#else
    (void)fd;
    (void)consume;
    (void)deadline;
    return -ENOSYS;
#endif
}

#if defined(__linux__) || defined(_WIN32)
static struct {
    void *p;
    uint64_t size;
} maps[AMDGPU_MAPS];
#endif

#if defined(__linux__)
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static int32_t amdgpu_open_host(const char *path, int32_t n)
{
    char name[272];
    int fd;
    if (n >= 0)
        snprintf(name, sizeof name, "%s%d", path, (int)n);
    else
        snprintf(name, sizeof name, "%s", path);
    fd = open(name, O_RDWR);
    if (fd < 0) {
        last_errno = errno;
        return -errno;
    }
    /* FD_CLOEXEC, not O_CLOEXEC: the file may be compiled after a header that fixed the feature macros */
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    return fd;
}

int32_t CTIL_N(host_amdgpu_open)(const char *path, int32_t n)
{
    char pbuf[256];
    return amdgpu_open_host(ctil_kit_name(path, pbuf, sizeof pbuf), n);
}

int32_t CTIL_N(host_amdgpu_open_env)(void)
{
    const char *p = CTIL_N(setting)("AMDGPU_DEVICE");
    if (!p || !*p) {
        last_errno = ENOENT;
        return -ENOENT;
    }
    return amdgpu_open_host(p, -1);
}

int32_t CTIL_N(host_amdgpu_open_place)(uint32_t place)
{
    char name[96];
    for (int n = 128; n < 192; n++) {
        snprintf(name, sizeof name, "/sys/bus/pci/devices/%04x:%02x:%02x.%x/drm/renderD%d", (unsigned)(place >> 16),
                 (unsigned)(place >> 8 & 0xFF), (unsigned)(place >> 3 & 31), (unsigned)(place & 7), n);
        if (access(name, F_OK) == 0)
            return amdgpu_open_host("/dev/dri/renderD", n);
    }
    last_errno = ENODEV;
    return -ENODEV;
}

void CTIL_N(host_amdgpu_close)(int32_t fd)
{
#ifdef CTIL_URING_COMPLETIONS
    if (fd == completion_owner) {
        uring_completion_close(&completion);
        completion_owner = -1;
    }
#endif
    close(fd);
}

int32_t CTIL_N(host_amdgpu_ioctl)(int32_t fd, uint64_t request)
{
    int rc;
    do
        rc = ioctl(fd, (unsigned long)request, arg);
    while (rc == -1 && (errno == EINTR || errno == EAGAIN));
    if (rc == -1) {
        last_errno = errno;
        return -errno;
    }
    return 0;
}

uint32_t CTIL_N(host_amdgpu_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    void *p = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)offset);
    if (p == MAP_FAILED) {
        last_errno = errno;
        return 0;
    }
    for (uint32_t i = 0; i < AMDGPU_MAPS; i++) {
        void *none = NULL; /* another thread may take the place first */
        if (__atomic_compare_exchange_n(&maps[i].p, &none, p, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
            maps[i].size = size;
            return i + 1;
        }
    }
    munmap(p, (size_t)size);
    last_errno = ENOMEM;
    return 0;
}

void CTIL_N(host_amdgpu_unmap)(uint32_t map)
{
    void *p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_ACQUIRE) : NULL;
    if (p) {
        munmap(p, (size_t)maps[map - 1].size);
        maps[map - 1].size = 0;
        __atomic_store_n(&maps[map - 1].p, NULL, __ATOMIC_RELEASE); /* last: from here on it is another's */
    }
}

uint64_t CTIL_N(host_amdgpu_now_ns)(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}
#elif defined(_WIN32)
#include "amdgpu_wddm.inc"
#endif

#if defined(__linux__) || defined(_WIN32)
static unsigned char *map_at(uint32_t map, uint64_t off, uint64_t bytes)
{
    static CTIL_TLS uint64_t none;
    void *p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_RELAXED) : NULL;
    if (!p || off > maps[map - 1].size || maps[map - 1].size - off < bytes || off % bytes) {
        CTIL_TRAP_HOST("a map access outside its mapping", "amdgpu");
        return (unsigned char *)&none;
    }
    return (unsigned char *)p + off;
}

void CTIL_N(host_amdgpu_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    *(volatile uint32_t *)map_at(map, off, 4) = v;
}

void CTIL_N(host_amdgpu_map_write64)(uint32_t map, uint64_t off, uint64_t v)
{
    *(volatile uint64_t *)map_at(map, off, 8) = v;
}

uint32_t CTIL_N(host_amdgpu_map_read32)(uint32_t map, uint64_t off)
{
    return *(volatile uint32_t *)map_at(map, off, 4);
}

uint64_t CTIL_N(host_amdgpu_map_read64)(uint32_t map, uint64_t off)
{
    return *(volatile uint64_t *)map_at(map, off, 8);
}

void CTIL_N(host_amdgpu_map_put_span)(uint32_t map, uint64_t off, const uint32_t *words, uint32_t from, uint32_t count)
{
    uint64_t bytes = (uint64_t)count * 4u;
    void *p;
    if (count == 0)
        return;
    p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_RELAXED) : NULL;
    if (!p || off > maps[map - 1].size || maps[map - 1].size - off < bytes) {
        CTIL_TRAP_HOST("a map span put outside its mapping", "amdgpu");
        return;
    }
    memcpy((unsigned char *)p + off, words + from, (size_t)bytes);
}

void CTIL_N(host_amdgpu_map_put_pages)(uint32_t map, uint64_t off, const uint32_t *words, uint32_t from, uint32_t count)
{
    CTIL_N(host_amdgpu_map_put_span)(map, off, words, from, count);
}

void CTIL_N(host_amdgpu_map_put_span64)(uint32_t map, uint64_t off, const uint64_t *words, uint32_t from, uint32_t count)
{
    uint64_t bytes = (uint64_t)count * 8u;
    void *p;
    if (count == 0)
        return;
    p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_RELAXED) : NULL;
    if (!p || off > maps[map - 1].size || maps[map - 1].size - off < bytes) {
        CTIL_TRAP_HOST("a map span64 put outside its mapping", "amdgpu");
        return;
    }
    memcpy((unsigned char *)p + off, words + from, (size_t)bytes);
}

void CTIL_N(host_amdgpu_map_get_span)(uint32_t map, uint64_t off, uint32_t *words, uint32_t from, uint32_t count)
{
    uint64_t bytes = (uint64_t)count * 4u;
    void *p;
    if (count == 0)
        return;
    p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_RELAXED) : NULL;
    if (!p || off > maps[map - 1].size || maps[map - 1].size - off < bytes) {
        CTIL_TRAP_HOST("a map span get outside its mapping", "amdgpu");
        return;
    }
    memcpy(words + from, (const unsigned char *)p + off, (size_t)bytes);
}

uint64_t CTIL_N(host_amdgpu_pages_addr)(const uint32_t *words)
{
    return (uint64_t)(uintptr_t)words;
}

void CTIL_N(host_amdgpu_map_to_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n)
{
    void *p;
    if (n == 0)
        return;
    p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_RELAXED) : NULL;
    if (!p || off > maps[map - 1].size || maps[map - 1].size - off < n) {
        CTIL_TRAP_HOST("a map access outside its mapping", "amdgpu");
        return;
    }
    if ((uint64_t)ea + n - 1 > (uint64_t)CTIL_MEM_TOP) {
        CTIL_TRAP_HOST("a copy to guest memory past its top", "amdgpu");
        return;
    }
    memcpy(CTIL_MEM_PTR(ea), (unsigned char *)p + off, n);
}

void CTIL_N(host_amdgpu_map_from_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n)
{
    void *p;
    if (n == 0)
        return;
    p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_RELAXED) : NULL;
    if (!p || off > maps[map - 1].size || maps[map - 1].size - off < n) {
        CTIL_TRAP_HOST("a map access outside its mapping", "amdgpu");
        return;
    }
    if ((uint64_t)ea + n - 1 > (uint64_t)CTIL_MEM_TOP) {
        CTIL_TRAP_HOST("a copy from guest memory past its top", "amdgpu");
        return;
    }
    memcpy((unsigned char *)p + off, CTIL_MEM_PTR(ea), n);
}

/* a pixel's R and B bytes exchanged (R G B X and B G R X are each other's) */
#define AMDGPU_SWAP_RB(c) (((c) & 0xFF00FF00u) | ((c) & 0xFFu) << 16 | ((c) >> 16 & 0xFFu))

uint64_t CTIL_N(host_amdgpu_map_to_host)(uint32_t map, uint64_t off, uint64_t dst, uint32_t n, uint32_t src_bgrx,
                                         uint32_t dst_bgrx, uint32_t hash)
{
    const uint32_t *s;
    uint32_t *d = (uint32_t *)(uintptr_t)dst;
    uint32_t i, swap = (src_bgrx != 0) != (dst_bgrx != 0);
    uint64_t h = 0xCBF29CE484222325ull;
    void *p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_RELAXED) : NULL;
    if (!p || off > maps[map - 1].size || maps[map - 1].size - off < (uint64_t)n * 4 || off % 4) {
        CTIL_TRAP_HOST("a map access outside its mapping", "amdgpu");
        return 0;
    }
    s = (const uint32_t *)((const unsigned char *)p + off);
    if (!hash) {
        if (d && !swap)
            memcpy(d, s, (size_t)n * 4);
        else if (d)
            for (i = 0; i < n; i++)
                d[i] = AMDGPU_SWAP_RB(s[i]);
        return 0;
    }
    /* one read of each pixel: stored (as it is, or swapped) and hashed as R << 16 | G << 8 | B */
    for (i = 0; i < n; i++) {
        uint32_t c = s[i];
        if (d)
            d[i] = swap ? AMDGPU_SWAP_RB(c) : c;
        h = (h ^ (src_bgrx ? (c & 0xFFFFFFu) : ((c & 0xFFu) << 16 | (c & 0xFF00u) | (c >> 16 & 0xFFu)))) *
            0x100000001B3ull;
    }
    return h;
}

uint32_t CTIL_N(host_amdgpu_is_ref)(void) { return 0; }

static inline uint8_t rgba_pick(uint32_t rgba, uint32_t sel)
{
    if (sel < 4u)
        return (uint8_t)((rgba >> (sel * 8u)) & 0xFFu);
    return sel == 5u ? 0xFFu : 0x00u;
}

void CTIL_N(host_amdgpu_map_to_guest_rgba32)(uint32_t map, uint64_t off, uint32_t src_pitch, uint32_t ea,
                                             uint32_t dst_pitch, uint32_t w, uint32_t h, uint32_t sh0, uint32_t sh1,
                                             uint32_t sh2, uint32_t sh3)
{
    if (w == 0 || h == 0)
        return;
    void *p = (map >= 1 && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1].p, __ATOMIC_RELAXED) : NULL;
    uint64_t src_end = off + (uint64_t)(h - 1u) * src_pitch + (uint64_t)w * 4u;
    if (!p || off > maps[map - 1].size || src_end > maps[map - 1].size) {
        CTIL_TRAP_HOST("a map rgba32 guest copy outside its mapping", "amdgpu");
        return;
    }
    uint64_t dst_end = (uint64_t)ea + (uint64_t)(h - 1u) * dst_pitch + (uint64_t)w * 4u - 1u;
    if (dst_end > (uint64_t)CTIL_MEM_TOP) {
        CTIL_TRAP_HOST("a map rgba32 copy past guest memory's top", "amdgpu");
        return;
    }
    const unsigned char *src_base = (const unsigned char *)p + off;
    /* Fast path: PS3 RSX A8R8G8B8 big-endian guest memory = bytes [A, R, G, B] -> (3, 0, 1, 2) or [FF, R, G, B] -> (5, 0, 1, 2) */
    if (sh0 == 3u && sh1 == 0u && sh2 == 1u && sh3 == 2u) {
        for (uint32_t y = 0; y < h; y++) {
            const uint32_t *s = (const uint32_t *)(src_base + (uint64_t)y * src_pitch);
            uint32_t *d = (uint32_t *)CTIL_MEM_PTR((uint32_t)(ea + y * dst_pitch));
            for (uint32_t x = 0; x < w; x++) {
                uint32_t v = s[x];
                d[x] = (v >> 24) | ((v & 0x00FFFFFFu) << 8);
            }
        }
        return;
    }
    if (sh0 == 5u && sh1 == 0u && sh2 == 1u && sh3 == 2u) {
        for (uint32_t y = 0; y < h; y++) {
            const uint32_t *s = (const uint32_t *)(src_base + (uint64_t)y * src_pitch);
            uint32_t *d = (uint32_t *)CTIL_MEM_PTR((uint32_t)(ea + y * dst_pitch));
            for (uint32_t x = 0; x < w; x++) {
                uint32_t v = s[x];
                d[x] = 0x000000FFu | ((v & 0x00FFFFFFu) << 8);
            }
        }
        return;
    }
    if (sh0 == 0u && sh1 == 1u && sh2 == 2u && sh3 == 3u) {
        for (uint32_t y = 0; y < h; y++) {
            const unsigned char *s = src_base + (uint64_t)y * src_pitch;
            unsigned char *d = (unsigned char *)CTIL_MEM_PTR((uint32_t)(ea + y * dst_pitch));
            memcpy(d, s, (size_t)w * 4u);
        }
        return;
    }
    if (sh0 == 2u && sh1 == 1u && sh2 == 0u && sh3 == 3u) {
        for (uint32_t y = 0; y < h; y++) {
            const uint32_t *s = (const uint32_t *)(src_base + (uint64_t)y * src_pitch);
            uint32_t *d = (uint32_t *)CTIL_MEM_PTR((uint32_t)(ea + y * dst_pitch));
            for (uint32_t x = 0; x < w; x++) {
                uint32_t v = s[x];
                d[x] = AMDGPU_SWAP_RB(v);
            }
        }
        return;
    }
    for (uint32_t y = 0; y < h; y++) {
        const uint32_t *s = (const uint32_t *)(src_base + (uint64_t)y * src_pitch);
        unsigned char *d = (unsigned char *)CTIL_MEM_PTR((uint32_t)(ea + y * dst_pitch));
        for (uint32_t x = 0; x < w; x++) {
            uint32_t v = s[x];
            d[x * 4u + 0u] = rgba_pick(v, sh0);
            d[x * 4u + 1u] = rgba_pick(v, sh1);
            d[x * 4u + 2u] = rgba_pick(v, sh2);
            d[x * 4u + 3u] = rgba_pick(v, sh3);
        }
    }
}
#else
/* no amdgpu kernel driver here: every open says ENOSYS */
int32_t CTIL_N(host_amdgpu_open)(const char *path, int32_t n)
{
    (void)path;
    (void)n;
    last_errno = ENOSYS;
    return -ENOSYS;
}
int32_t CTIL_N(host_amdgpu_open_env)(void)
{
    last_errno = ENOSYS;
    return -ENOSYS;
}
void CTIL_N(host_amdgpu_close)(int32_t fd) { (void)fd; }
int32_t CTIL_N(host_amdgpu_ioctl)(int32_t fd, uint64_t request)
{
    (void)fd;
    (void)request;
    return -ENOSYS;
}
uint32_t CTIL_N(host_amdgpu_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    (void)fd;
    (void)offset;
    (void)size;
    last_errno = ENOSYS;
    return 0;
}
void CTIL_N(host_amdgpu_unmap)(uint32_t map) { (void)map; }
void CTIL_N(host_amdgpu_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    (void)map;
    (void)off;
    (void)v;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
void CTIL_N(host_amdgpu_map_write64)(uint32_t map, uint64_t off, uint64_t v)
{
    (void)map;
    (void)off;
    (void)v;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
uint32_t CTIL_N(host_amdgpu_map_read32)(uint32_t map, uint64_t off)
{
    (void)map;
    (void)off;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
    return 0;
}
uint64_t CTIL_N(host_amdgpu_map_read64)(uint32_t map, uint64_t off)
{
    (void)map;
    (void)off;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
    return 0;
}
void CTIL_N(host_amdgpu_map_put_span)(uint32_t map, uint64_t off, const uint32_t *words, uint32_t from, uint32_t count)
{
    (void)map;
    (void)off;
    (void)words;
    (void)from;
    (void)count;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
void CTIL_N(host_amdgpu_map_put_pages)(uint32_t map, uint64_t off, const uint32_t *words, uint32_t from, uint32_t count)
{
    (void)map;
    (void)off;
    (void)words;
    (void)from;
    (void)count;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
void CTIL_N(host_amdgpu_map_put_span64)(uint32_t map, uint64_t off, const uint64_t *words, uint32_t from, uint32_t count)
{
    (void)map;
    (void)off;
    (void)words;
    (void)from;
    (void)count;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
void CTIL_N(host_amdgpu_map_get_span)(uint32_t map, uint64_t off, uint32_t *words, uint32_t from, uint32_t count)
{
    (void)map;
    (void)off;
    (void)words;
    (void)from;
    (void)count;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
uint64_t CTIL_N(host_amdgpu_pages_addr)(const uint32_t *words) { return (uint64_t)(uintptr_t)words; }
void CTIL_N(host_amdgpu_map_to_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n)
{
    (void)map;
    (void)off;
    (void)ea;
    (void)n;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
void CTIL_N(host_amdgpu_map_from_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n)
{
    (void)map;
    (void)off;
    (void)ea;
    (void)n;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
uint64_t CTIL_N(host_amdgpu_map_to_host)(uint32_t map, uint64_t off, uint64_t dst, uint32_t n, uint32_t src_bgrx,
                                         uint32_t dst_bgrx, uint32_t hash)
{
    (void)map;
    (void)off;
    (void)dst;
    (void)n;
    (void)src_bgrx;
    (void)dst_bgrx;
    (void)hash;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
    return 0;
}
uint64_t CTIL_N(host_amdgpu_now_ns)(void) { return 0; }
uint32_t CTIL_N(host_amdgpu_is_ref)(void) { return 0; }
void CTIL_N(host_amdgpu_map_to_guest_rgba32)(uint32_t map, uint64_t off, uint32_t src_pitch, uint32_t ea,
                                             uint32_t dst_pitch, uint32_t w, uint32_t h, uint32_t sh0, uint32_t sh1,
                                             uint32_t sh2, uint32_t sh3)
{
    (void)map; (void)off; (void)src_pitch; (void)ea; (void)dst_pitch;
    (void)w; (void)h; (void)sh0; (void)sh1; (void)sh2; (void)sh3;
    CTIL_TRAP_HOST("no mapping here", "amdgpu");
}
#endif
