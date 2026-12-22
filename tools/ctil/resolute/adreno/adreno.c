/* adreno.c - the adreno resolute: open, ioctl and mmap on an Adreno's kernel driver (adreno.h).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * src/isa/adreno/kmd.lisp says which node, which ioctl and what its struct holds; this file makes the
 * calls on Linux (the msm DRM render node, Android's /dev/kgsl-3d0). The argument block is aligned for
 * any struct the ioctls take. A bad offset into the block or a map is a trap, never a write elsewhere.
 * It goes with the unix resolute (a derivative of it: the console, the trap and main are unix's).
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "adreno.h"
#include "unix.h"

#define ADRENO_ARG_BYTES 4096
#define ADRENO_MAPS 16

/* aligned for every struct the ioctls take (their widest member is 8 bytes) */
static union {
    unsigned char b[ADRENO_ARG_BYTES];
    uint64_t align;
} block;
#define arg block.b
static int last_errno;

static unsigned char *arg_at(uint32_t off, uint32_t bytes)
{
    if (off > ADRENO_ARG_BYTES || bytes > ADRENO_ARG_BYTES - off) {
        CTIL_TRAP_HOST("an argument block access past its 4096 bytes", "adreno");
        return arg;
    }
    return arg + off;
}

void CTIL_N(host_adreno_arg_clear)(void) { memset(arg, 0, ADRENO_ARG_BYTES); }

void CTIL_N(host_adreno_arg_set32)(uint32_t off, uint32_t v) { memcpy(arg_at(off, 4), &v, 4); }

void CTIL_N(host_adreno_arg_set64)(uint32_t off, uint64_t v) { memcpy(arg_at(off, 8), &v, 8); }

uint32_t CTIL_N(host_adreno_arg_get32)(uint32_t off)
{
    uint32_t v;
    memcpy(&v, arg_at(off, 4), 4);
    return v;
}

uint64_t CTIL_N(host_adreno_arg_get64)(uint32_t off)
{
    uint64_t v;
    memcpy(&v, arg_at(off, 8), 8);
    return v;
}

uint64_t CTIL_N(host_adreno_arg_addr)(uint32_t off) { return (uint64_t)(uintptr_t)arg_at(off, 0); }

uint64_t CTIL_N(host_adreno_guest_addr)(uint32_t ea) { return (uint64_t)(uintptr_t)CTIL_N(mem_at)(ea); }

uint32_t CTIL_N(host_adreno_arg_is)(uint32_t off, const char *text)
{
    char tbuf[256];
    const char *ht = ctil_kit_name(text, tbuf, sizeof tbuf);
    size_t n = strlen(ht);
    unsigned char *p = arg_at(off, (uint32_t)n + 1);
    return memcmp(p, ht, n) == 0 && p[n] == 0;
}

void CTIL_N(host_adreno_say_arg)(uint32_t off, uint32_t n)
{
    unsigned char *p = arg_at(off, n);
    uint32_t len = 0;
    char text[ADRENO_ARG_BYTES + 1];
    while (len < n && p[len])
        len++;
    memcpy(text, p, len);
    text[len] = 0;
    CTIL_N(host_write_host_string)(text);
}

int32_t CTIL_N(host_adreno_errno)(void) { return last_errno; }

void CTIL_N(host_adreno_say_errno)(int32_t e) { CTIL_N(host_write_host_string)(strerror(e)); }

#if defined(__linux__)
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static struct {
    void *p;
    uint64_t size;
} maps[ADRENO_MAPS];

int32_t CTIL_N(host_adreno_open)(const char *path, int32_t n)
{
    char pbuf[256], name[272];
    const char *hp = ctil_kit_name(path, pbuf, sizeof pbuf);
    int fd;
    if (n >= 0)
        snprintf(name, sizeof name, "%s%d", hp, (int)n);
    else
        snprintf(name, sizeof name, "%s", hp);
    fd = open(name, O_RDWR);
    if (fd < 0) {
        last_errno = errno;
        return -errno;
    }
    /* FD_CLOEXEC, not O_CLOEXEC: the file may be compiled after a header that fixed the feature macros */
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    return fd;
}

void CTIL_N(host_adreno_close)(int32_t fd) { close(fd); }

int32_t CTIL_N(host_adreno_ioctl)(int32_t fd, uint64_t request)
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

uint32_t CTIL_N(host_adreno_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    for (uint32_t i = 0; i < ADRENO_MAPS; i++)
        if (!maps[i].p) {
            void *p = mmap(NULL, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)offset);
            if (p == MAP_FAILED) {
                last_errno = errno;
                return 0;
            }
            maps[i].p = p;
            maps[i].size = size;
            return i + 1;
        }
    last_errno = ENOMEM;
    return 0;
}

static volatile uint32_t *map_at(uint32_t map, uint64_t off)
{
    static uint32_t none;
    if (map < 1 || map > ADRENO_MAPS || !maps[map - 1].p || off > maps[map - 1].size ||
        maps[map - 1].size - off < 4 || off % 4) {
        CTIL_TRAP_HOST("a map access outside its mapping", "adreno");
        return &none;
    }
    return (volatile uint32_t *)((unsigned char *)maps[map - 1].p + off);
}

void CTIL_N(host_adreno_unmap)(uint32_t map)
{
    if (map >= 1 && map <= ADRENO_MAPS && maps[map - 1].p) {
        munmap(maps[map - 1].p, (size_t)maps[map - 1].size);
        maps[map - 1].p = NULL;
    }
}

void CTIL_N(host_adreno_map_write32)(uint32_t map, uint64_t off, uint32_t v) { *map_at(map, off) = v; }

uint32_t CTIL_N(host_adreno_map_read32)(uint32_t map, uint64_t off) { return *map_at(map, off); }

void CTIL_N(host_adreno_map_from_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n, uint32_t swap)
{
    const unsigned char *s;
    unsigned char *d;
    if (n == 0)
        return;
    if (map < 1 || map > ADRENO_MAPS || !maps[map - 1].p || off > maps[map - 1].size || maps[map - 1].size - off < n) {
        CTIL_TRAP_HOST("a copy outside its mapping", "adreno");
        return;
    }
    if ((uint64_t)ea + n - 1 > (uint64_t)CTIL_MEM_TOP) {
        CTIL_TRAP_HOST("a copy from guest memory past its top", "adreno");
        return;
    }
    if ((swap != 1 && swap != 2 && swap != 4 && swap != 8 && swap != 16) || n % swap) {
        CTIL_TRAP_HOST("a copy whose groups are not of 1, 2, 4, 8 or 16 bytes", "adreno");
        return;
    }
    s = CTIL_MEM_PTR(ea);
    d = (unsigned char *)maps[map - 1].p + off;
    /* memcpy in and out: neither side is aligned to the group for certain, and the compiler reverses many at once */
    if (swap == 1)
        memcpy(d, s, n);
    else if (swap == 2)
        for (uint32_t i = 0; i < n; i += 2) {
            uint16_t v;
            memcpy(&v, s + i, 2);
            v = __builtin_bswap16(v);
            memcpy(d + i, &v, 2);
        }
    else if (swap == 4)
        for (uint32_t i = 0; i < n; i += 4) {
            uint32_t v;
            memcpy(&v, s + i, 4);
            v = __builtin_bswap32(v);
            memcpy(d + i, &v, 4);
        }
    else
        for (uint32_t i = 0; i < n; i += 8) {
            uint64_t v;
            memcpy(&v, s + i, 8);
            v = __builtin_bswap64(v);
            memcpy(d + (i ^ (swap - 8)), &v, 8);
        }
}

uint64_t CTIL_N(host_adreno_now_ns)(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}
#else
/* no Adreno kernel driver here: every open says ENOSYS */
int32_t CTIL_N(host_adreno_open)(const char *path, int32_t n)
{
    (void)path;
    (void)n;
    last_errno = ENOSYS;
    return -ENOSYS;
}
void CTIL_N(host_adreno_close)(int32_t fd) { (void)fd; }
int32_t CTIL_N(host_adreno_ioctl)(int32_t fd, uint64_t request)
{
    (void)fd;
    (void)request;
    return -ENOSYS;
}
uint32_t CTIL_N(host_adreno_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    (void)fd;
    (void)offset;
    (void)size;
    last_errno = ENOSYS;
    return 0;
}
void CTIL_N(host_adreno_unmap)(uint32_t map) { (void)map; }
void CTIL_N(host_adreno_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    (void)map;
    (void)off;
    (void)v;
    CTIL_TRAP_HOST("no mapping here", "adreno");
}
void CTIL_N(host_adreno_map_from_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n, uint32_t swap)
{
    (void)map;
    (void)off;
    (void)ea;
    (void)n;
    (void)swap;
    CTIL_TRAP_HOST("no mapping here", "adreno");
}
uint32_t CTIL_N(host_adreno_map_read32)(uint32_t map, uint64_t off)
{
    (void)map;
    (void)off;
    CTIL_TRAP_HOST("no mapping here", "adreno");
    return 0;
}
uint64_t CTIL_N(host_adreno_now_ns)(void) { return 0; }
#endif
