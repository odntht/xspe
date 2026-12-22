/* mali.c - the mali resolute: kbase's open, ioctl, mmap and event read (mali.h).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * src/isa/mali/kmd.lisp and drm.lisp say which node, which ioctl and what its struct holds; this file
 * makes the calls. It goes
 * with the unix resolute, whose argument block (host_dev_arg_*) the ioctls take. POSIX only: on a host
 * with no kbase (no /dev/mali0) the open answers ENOENT and the description says so. A bad map access
 * is a trap, never a write elsewhere.
 */
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE   /* O_CLOEXEC under c99 (glibc) */
#endif
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include "mali.h"
#include "unix.h"

#define MALI_MAPS 16

static struct {
    void *p;
    uint64_t size;
} maps[MALI_MAPS];
static int last_errno;

int32_t CTIL_N(host_mali_open)(const char *path, int32_t n)
{
    char pbuf[256], name[272];
    const char *hp = ctil_kit_name(path, pbuf, sizeof pbuf);
    struct stat st;
    if (n >= 0)
        snprintf(name, sizeof name, "%s%d", hp, (int)n);
    else
        snprintf(name, sizeof name, "%s", hp);
    int fd = open(name, O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        last_errno = errno;
        return -errno;
    }
    if (fstat(fd, &st) != 0 || !S_ISCHR(st.st_mode)) {
        close(fd);
        last_errno = ENODEV;
        return -ENODEV;
    }
    return fd;
}

void CTIL_N(host_mali_close)(int32_t fd)
{
    if (fd >= 0)
        close(fd);
}

int32_t CTIL_N(host_mali_ioctl)(int32_t fd, uint64_t request)
{
    void *arg = (void *)(uintptr_t)CTIL_N(host_dev_arg_addr)(0);
    int r;
    do
        r = ioctl(fd, (unsigned long)request, arg);
    while (r < 0 && errno == EINTR);
    if (r < 0) {
        last_errno = errno;
        return -errno;
    }
    return r;
}

uint32_t CTIL_N(host_mali_map)(int32_t fd, uint64_t offset, uint64_t size, uint32_t prot)
{
    int p = (prot & 1 ? PROT_READ : 0) | (prot & 2 ? PROT_WRITE : 0);
    for (uint32_t i = 0; i < MALI_MAPS; i++)
        if (!maps[i].p) {
            void *m = mmap(NULL, (size_t)size, p ? p : PROT_NONE, MAP_SHARED, fd, (off_t)offset);
            if (m == MAP_FAILED) {
                last_errno = errno;
                return 0;
            }
            maps[i].p = m;
            maps[i].size = size;
            return i + 1;
        }
    last_errno = ENOMEM;
    return 0;
}

static unsigned char *map_at(uint32_t map, uint64_t off, uint64_t n)
{
    static uint64_t none[2];
    if (map < 1 || map > MALI_MAPS || !maps[map - 1].p || off > maps[map - 1].size || maps[map - 1].size - off < n) {
        CTIL_TRAP_HOST("a map access outside its mapping", "mali");
        return (unsigned char *)none;
    }
    return (unsigned char *)maps[map - 1].p + off;
}

void CTIL_N(host_mali_unmap)(uint32_t map)
{
    if (map >= 1 && map <= MALI_MAPS && maps[map - 1].p) {
        munmap(maps[map - 1].p, (size_t)maps[map - 1].size);
        maps[map - 1].p = NULL;
    }
}

uint64_t CTIL_N(host_mali_map_addr)(uint32_t map, uint64_t off) { return (uint64_t)(uintptr_t)map_at(map, off, 0); }

/* volatile: the GPU and the firmware read and write these pages too */
void CTIL_N(host_mali_map_write32)(uint32_t map, uint64_t off, uint32_t v)
{
    *(volatile uint32_t *)(void *)map_at(map, off, 4) = v;
}

uint32_t CTIL_N(host_mali_map_read32)(uint32_t map, uint64_t off)
{
    return *(volatile uint32_t *)(void *)map_at(map, off, 4);
}

void CTIL_N(host_mali_map_write64)(uint32_t map, uint64_t off, uint64_t v)
{
    *(volatile uint64_t *)(void *)map_at(map, off, 8) = v;
}

uint64_t CTIL_N(host_mali_map_read64)(uint32_t map, uint64_t off)
{
    return *(volatile uint64_t *)(void *)map_at(map, off, 8);
}

void CTIL_N(host_mali_barrier)(void)
{
#if defined(__aarch64__)
    __asm__ volatile("dsb sy" ::: "memory");
#else
    __sync_synchronize();
#endif
}

int32_t CTIL_N(host_mali_read)(int32_t fd, uint32_t off, uint32_t n, int32_t ms)
{
    struct pollfd p = {.fd = fd, .events = POLLIN};
    int r = poll(&p, 1, ms);
    if (r < 0) {
        last_errno = errno;
        return -errno;
    }
    if (r == 0)
        return 0;
    void *at = (void *)(uintptr_t)CTIL_N(host_dev_arg_addr)(off);
    (void)CTIL_N(host_dev_arg_get32)(off + n - 4); /* the record's end inside the block, or a trap */
    ssize_t got = read(fd, at, n);
    if (got < 0) {
        if (errno == EAGAIN)
            return 0;
        last_errno = errno;
        return -errno;
    }
    return (int32_t)got;
}

int32_t CTIL_N(host_mali_errno)(void) { return last_errno; }
