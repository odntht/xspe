/* fastrpc.c - the fastrpc resolute: open, ioctl and mmap on Qualcomm's FastRPC kernel drivers (fastrpc.h).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * src/isa/hexagon/kmd.lisp says which /dev/ node, which ioctl and what its struct holds; this file
 * makes the OS calls on Linux (mainline /dev/fastrpc-* and Android /dev/adsprpc-smd*). The argument
 * block (4 KiB) is aligned for any struct the ioctls take. A bad offset into the block or a map is
 * a trap, never a write elsewhere. It goes with the unix resolute (console, trap and main are unix's).
 */
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "fastrpc.h"
#include "unix.h"

#define FASTRPC_ARG_BYTES 4096
#define FASTRPC_MAPS 32

/* aligned for every struct the ioctls take (their widest member is 8 bytes) */
static union {
    unsigned char b[FASTRPC_ARG_BYTES];
    uint64_t align;
} block;
#define arg block.b
static int last_errno;

static unsigned char *arg_at(uint32_t off, uint32_t bytes)
{
    if (off > FASTRPC_ARG_BYTES || bytes > FASTRPC_ARG_BYTES - off) {
        CTIL_TRAP_HOST("an argument block access past its 4096 bytes", "fastrpc");
        return arg;
    }
    return arg + off;
}

void CTIL_N(host_fastrpc_arg_clear)(void) { memset(arg, 0, FASTRPC_ARG_BYTES); }

void CTIL_N(host_fastrpc_arg_set32)(uint32_t off, uint32_t v) { memcpy(arg_at(off, 4), &v, 4); }

void CTIL_N(host_fastrpc_arg_set64)(uint32_t off, uint64_t v) { memcpy(arg_at(off, 8), &v, 8); }

uint32_t CTIL_N(host_fastrpc_arg_get32)(uint32_t off)
{
    uint32_t v;
    memcpy(&v, arg_at(off, 4), 4);
    return v;
}

uint64_t CTIL_N(host_fastrpc_arg_get64)(uint32_t off)
{
    uint64_t v;
    memcpy(&v, arg_at(off, 8), 8);
    return v;
}

uint64_t CTIL_N(host_fastrpc_arg_addr)(uint32_t off) { return (uint64_t)(uintptr_t)arg_at(off, 0); }

void CTIL_N(host_fastrpc_arg_put_bytes)(uint32_t off, const uint8_t *src, uint32_t n)
{
    unsigned char *dst = arg_at(off, n);
    if (n > 0)
        memcpy(dst, src, n);
}

int32_t CTIL_N(host_fastrpc_errno)(void) { return last_errno; }

void CTIL_N(host_fastrpc_say_errno)(int32_t e) { CTIL_N(host_write_host_string)(strerror(e)); }

#if defined(__linux__)
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static struct {
    void *p;
    uint64_t size;
} maps[FASTRPC_MAPS];

int32_t CTIL_N(host_fastrpc_open)(const char *path)
{
    char pbuf[256];
    struct stat st;
    int fd = open(ctil_kit_name(path, pbuf, sizeof pbuf), O_RDWR);
    if (fd < 0) {
        last_errno = errno;
        return -errno;
    }
    /* FD_CLOEXEC, not O_CLOEXEC: the file may be compiled after a header that fixed feature macros */
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    if (fstat(fd, &st) != 0 || !S_ISCHR(st.st_mode)) {
        close(fd);
        last_errno = ENODEV;
        return -ENODEV;
    }
    return fd;
}

void CTIL_N(host_fastrpc_close)(int32_t fd)
{
    if (fd >= 0)
        close(fd);
}

int32_t CTIL_N(host_fastrpc_ioctl)(int32_t fd, uint64_t request)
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

uint32_t CTIL_N(host_fastrpc_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    if (size == 0) {
        last_errno = EINVAL;
        return 0;
    }
    for (uint32_t i = 0; i < FASTRPC_MAPS; i++) {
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
    static uint64_t none[2];
    if (map < 1 || map > FASTRPC_MAPS || !maps[map - 1].p || off > maps[map - 1].size ||
        maps[map - 1].size - off < bytes) {
        CTIL_TRAP_HOST("a map access outside its mapping", "fastrpc");
        return (unsigned char *)none;
    }
    return (unsigned char *)maps[map - 1].p + off;
}

void CTIL_N(host_fastrpc_unmap)(uint32_t map)
{
    if (map >= 1 && map <= FASTRPC_MAPS && maps[map - 1].p) {
        munmap(maps[map - 1].p, (size_t)maps[map - 1].size);
        maps[map - 1].p = NULL;
        maps[map - 1].size = 0;
    }
}

uint64_t CTIL_N(host_fastrpc_map_addr)(uint32_t map, uint64_t off)
{
    return (uint64_t)(uintptr_t)map_at(map, off, 0);
}

void CTIL_N(host_fastrpc_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    if (off % 4 != 0) {
        CTIL_TRAP_HOST("an unaligned 32-bit map write", "fastrpc");
        return;
    }
    *(volatile uint32_t *)(void *)map_at(map, off, 4) = v;
}

uint32_t CTIL_N(host_fastrpc_map_read32)(uint32_t map, uint64_t off)
{
    if (off % 4 != 0) {
        CTIL_TRAP_HOST("an unaligned 32-bit map read", "fastrpc");
        return 0;
    }
    return *(volatile uint32_t *)(void *)map_at(map, off, 4);
}

void CTIL_N(host_fastrpc_map_put_bytes)(uint32_t map, uint64_t off, const uint8_t *src, uint32_t n)
{
    unsigned char *dst = map_at(map, off, n);
    if (n > 0)
        memcpy(dst, src, n);
}

uint64_t CTIL_N(host_fastrpc_now_ns)(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}
#else
/* no FastRPC kernel driver off Linux: every open says ENOSYS */
int32_t CTIL_N(host_fastrpc_open)(const char *path)
{
    (void)path;
    last_errno = ENOSYS;
    return -ENOSYS;
}
void CTIL_N(host_fastrpc_close)(int32_t fd) { (void)fd; }
int32_t CTIL_N(host_fastrpc_ioctl)(int32_t fd, uint64_t request)
{
    (void)fd;
    (void)request;
    last_errno = ENOSYS;
    return -ENOSYS;
}
uint32_t CTIL_N(host_fastrpc_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    (void)fd;
    (void)offset;
    (void)size;
    last_errno = ENOSYS;
    return 0;
}
void CTIL_N(host_fastrpc_unmap)(uint32_t map) { (void)map; }
uint64_t CTIL_N(host_fastrpc_map_addr)(uint32_t map, uint64_t off)
{
    (void)map;
    (void)off;
    CTIL_TRAP_HOST("no mapping here", "fastrpc");
    return 0;
}
void CTIL_N(host_fastrpc_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    (void)map;
    (void)off;
    (void)v;
    CTIL_TRAP_HOST("no mapping here", "fastrpc");
}
uint32_t CTIL_N(host_fastrpc_map_read32)(uint32_t map, uint64_t off)
{
    (void)map;
    (void)off;
    CTIL_TRAP_HOST("no mapping here", "fastrpc");
    return 0;
}
void CTIL_N(host_fastrpc_map_put_bytes)(uint32_t map, uint64_t off, const uint8_t *src, uint32_t n)
{
    (void)map;
    (void)off;
    (void)src;
    (void)n;
    CTIL_TRAP_HOST("no mapping here", "fastrpc");
}
uint64_t CTIL_N(host_fastrpc_now_ns)(void) { return 0; }
#endif
