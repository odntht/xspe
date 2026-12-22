/* nvrm.c - the nvrm resolute: open, ioctl and mmap on Linux's /dev/nvidia* driver (nvrm.h).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * src/hostisa/nvrm/linux.lisp says which device node, which ioctl and what its struct holds;
 * this file makes the system calls on Linux (/dev/nvidiactl, /dev/nvidiaN). The argument block
 * (16 KiB) is aligned for every struct the ioctls take. A bad offset into the block or a map is
 * a trap, never a write elsewhere. It goes with the unix resolute.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "nvrm.h"
#include "unix.h"

#define NVRM_ARG_BYTES 16384u
#define NVRM_MAPS 32u

/* aligned for every struct the ioctls take (their widest member is 8 bytes) */
static union {
    unsigned char b[NVRM_ARG_BYTES];
    uint64_t align;
} block;
#define arg block.b
static int last_errno;

static unsigned char *arg_at(uint32_t off, uint32_t bytes)
{
    if (off > NVRM_ARG_BYTES || bytes > NVRM_ARG_BYTES - off) {
        CTIL_TRAP_HOST("an argument block access past its 16384 bytes", "nvrm");
        return arg;
    }
    return arg + off;
}

static unsigned char *arg_range(uint32_t off, uint32_t bytes)
{
    if (off > NVRM_ARG_BYTES || bytes > NVRM_ARG_BYTES - off) {
        CTIL_TRAP_HOST("an argument block access past its 16384 bytes", "nvrm");
        return NULL;
    }
    return arg + off;
}

void CTIL_N(host_nvrm_arg_clear)(void) { memset(arg, 0, NVRM_ARG_BYTES); }

void CTIL_N(host_nvrm_arg_set8)(uint32_t off, uint8_t v) { *arg_at(off, 1) = v; }

void CTIL_N(host_nvrm_arg_set16)(uint32_t off, uint16_t v) { memcpy(arg_at(off, 2), &v, 2); }

void CTIL_N(host_nvrm_arg_set32)(uint32_t off, uint32_t v) { memcpy(arg_at(off, 4), &v, 4); }

void CTIL_N(host_nvrm_arg_set64)(uint32_t off, uint64_t v) { memcpy(arg_at(off, 8), &v, 8); }

uint8_t CTIL_N(host_nvrm_arg_get8)(uint32_t off) { return *arg_at(off, 1); }

uint16_t CTIL_N(host_nvrm_arg_get16)(uint32_t off)
{
    uint16_t v;
    memcpy(&v, arg_at(off, 2), 2);
    return v;
}

uint32_t CTIL_N(host_nvrm_arg_get32)(uint32_t off)
{
    uint32_t v;
    memcpy(&v, arg_at(off, 4), 4);
    return v;
}

uint64_t CTIL_N(host_nvrm_arg_get64)(uint32_t off)
{
    uint64_t v;
    memcpy(&v, arg_at(off, 8), 8);
    return v;
}

uint64_t CTIL_N(host_nvrm_arg_addr)(uint32_t off) { return (uint64_t)(uintptr_t)arg_at(off, 0); }

uint32_t CTIL_N(host_nvrm_arg_is)(uint32_t off, const char *text)
{
    char tbuf[256];
    const char *ht = ctil_kit_name(text, tbuf, sizeof tbuf);
    size_t n = strlen(ht);
    unsigned char *p;
    if (n >= NVRM_ARG_BYTES)
        return 0;
    p = arg_at(off, (uint32_t)n + 1);
    return memcmp(p, ht, n) == 0 && p[n] == 0;
}

void CTIL_N(host_nvrm_say_arg)(uint32_t off, uint32_t max_bytes)
{
    unsigned char *p = arg_at(off, max_bytes);
    uint32_t len = 0;
    char text[NVRM_ARG_BYTES + 1];
    while (len < max_bytes && p[len])
        len++;
    memcpy(text, p, len);
    text[len] = 0;
    CTIL_N(host_write_host_string)(text);
}

int32_t CTIL_N(host_nvrm_errno)(void) { return last_errno; }

void CTIL_N(host_nvrm_say_errno)(int32_t e) { CTIL_N(host_write_host_string)(strerror(e)); }

void CTIL_N(host_nvrm_fence)(void)
{
#if (defined(__x86_64__) || defined(__i386__)) && (defined(__GNUC__) || defined(__clang__))
    __asm__ __volatile__("mfence" ::: "memory");
#elif defined(__GNUC__) || defined(__clang__)
    __sync_synchronize();
#endif
}

#if defined(__linux__)
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static struct {
    void *p;
    uint64_t size;
} maps[NVRM_MAPS];

int32_t CTIL_N(host_nvrm_open)(const char *path, int32_t n)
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
    /* FD_CLOEXEC, not O_CLOEXEC: the file may be compiled after a header that fixed feature macros */
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    return fd;
}

void CTIL_N(host_nvrm_close)(int32_t fd) { close(fd); }

int32_t CTIL_N(host_nvrm_ioctl)(int32_t fd, uint64_t request)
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

uint32_t CTIL_N(host_nvrm_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    for (uint32_t i = 0; i < NVRM_MAPS; i++) {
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
    }
    last_errno = ENOMEM;
    return 0;
}

static unsigned char *map_at(uint32_t map, uint64_t off, uint64_t bytes)
{
    static uint64_t none;
    if (map < 1 || map > NVRM_MAPS || !maps[map - 1].p || off > maps[map - 1].size ||
        maps[map - 1].size - off < bytes || off % bytes) {
        CTIL_TRAP_HOST("a map access outside its mapping", "nvrm");
        return (unsigned char *)&none;
    }
    return (unsigned char *)maps[map - 1].p + off;
}

void CTIL_N(host_nvrm_unmap)(uint32_t map)
{
    if (map >= 1 && map <= NVRM_MAPS && maps[map - 1].p) {
        munmap(maps[map - 1].p, (size_t)maps[map - 1].size);
        maps[map - 1].p = NULL;
        maps[map - 1].size = 0;
    }
}

void CTIL_N(host_nvrm_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    *(volatile uint32_t *)map_at(map, off, 4) = v;
}

void CTIL_N(host_nvrm_map_write64)(uint32_t map, uint64_t off, uint64_t v)
{
    *(volatile uint64_t *)map_at(map, off, 8) = v;
}

uint32_t CTIL_N(host_nvrm_map_read32)(uint32_t map, uint64_t off)
{
    return *(volatile uint32_t *)map_at(map, off, 4);
}

uint64_t CTIL_N(host_nvrm_map_read64)(uint32_t map, uint64_t off)
{
    return *(volatile uint64_t *)map_at(map, off, 8);
}

static unsigned char *map_range(uint32_t map, uint64_t off, uint32_t bytes)
{
    if (map < 1 || map > NVRM_MAPS || !maps[map - 1].p || off > maps[map - 1].size ||
        maps[map - 1].size - off < (uint64_t)bytes) {
        CTIL_TRAP_HOST("a map range outside its mapping", "nvrm");
        return NULL;
    }
    return (unsigned char *)maps[map - 1].p + off;
}

void CTIL_N(host_nvrm_map_write_arg)(uint32_t map, uint64_t dst_off, uint32_t arg_off, uint32_t bytes)
{
    unsigned char *dst, *src;
    if (bytes == 0)
        return;
    dst = map_range(map, dst_off, bytes);
    src = arg_range(arg_off, bytes);
    if (dst && src)
        memcpy(dst, src, bytes);
}

void CTIL_N(host_nvrm_map_read_arg)(uint32_t map, uint64_t src_off, uint32_t arg_off, uint32_t bytes)
{
    unsigned char *dst, *src;
    if (bytes == 0)
        return;
    dst = arg_range(arg_off, bytes);
    src = map_range(map, src_off, bytes);
    if (dst && src)
        memcpy(dst, src, bytes);
}

void CTIL_N(host_nvrm_map_zero)(uint32_t map, uint64_t dst_off, uint32_t bytes)
{
    unsigned char *dst;
    if (bytes == 0)
        return;
    dst = map_range(map, dst_off, bytes);
    if (dst)
        memset(dst, 0, bytes);
}

uint64_t CTIL_N(host_nvrm_now_ns)(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}
#else
/* no Linux NVIDIA kernel driver here: every open and ioctl answers -ENOSYS */
int32_t CTIL_N(host_nvrm_open)(const char *path, int32_t n)
{
    (void)path;
    (void)n;
    last_errno = ENOSYS;
    return -ENOSYS;
}

void CTIL_N(host_nvrm_close)(int32_t fd) { (void)fd; }

int32_t CTIL_N(host_nvrm_ioctl)(int32_t fd, uint64_t request)
{
    (void)fd;
    (void)request;
    last_errno = ENOSYS;
    return -ENOSYS;
}

uint32_t CTIL_N(host_nvrm_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    (void)fd;
    (void)offset;
    (void)size;
    last_errno = ENOSYS;
    return 0;
}

void CTIL_N(host_nvrm_unmap)(uint32_t map) { (void)map; }

void CTIL_N(host_nvrm_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    (void)map;
    (void)off;
    (void)v;
    CTIL_TRAP_HOST("no mapping here", "nvrm");
}

void CTIL_N(host_nvrm_map_write64)(uint32_t map, uint64_t off, uint64_t v)
{
    (void)map;
    (void)off;
    (void)v;
    CTIL_TRAP_HOST("no mapping here", "nvrm");
}

uint32_t CTIL_N(host_nvrm_map_read32)(uint32_t map, uint64_t off)
{
    (void)map;
    (void)off;
    CTIL_TRAP_HOST("no mapping here", "nvrm");
    return 0;
}

uint64_t CTIL_N(host_nvrm_map_read64)(uint32_t map, uint64_t off)
{
    (void)map;
    (void)off;
    CTIL_TRAP_HOST("no mapping here", "nvrm");
    return 0;
}

void CTIL_N(host_nvrm_map_write_arg)(uint32_t map, uint64_t dst_off, uint32_t arg_off, uint32_t bytes)
{
    (void)map;
    (void)dst_off;
    (void)arg_off;
    (void)bytes;
    CTIL_TRAP_HOST("no mapping here", "nvrm");
}

void CTIL_N(host_nvrm_map_read_arg)(uint32_t map, uint64_t src_off, uint32_t arg_off, uint32_t bytes)
{
    (void)map;
    (void)src_off;
    (void)arg_off;
    (void)bytes;
    CTIL_TRAP_HOST("no mapping here", "nvrm");
}

void CTIL_N(host_nvrm_map_zero)(uint32_t map, uint64_t dst_off, uint32_t bytes)
{
    (void)map;
    (void)dst_off;
    (void)bytes;
    CTIL_TRAP_HOST("no mapping here", "nvrm");
}

uint64_t CTIL_N(host_nvrm_now_ns)(void) { return 0; }
#endif
