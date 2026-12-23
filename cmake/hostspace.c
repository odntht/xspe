/* hostspace.c - prints the largest N of which this system gives a process 2^N bytes of address space and a page.
 * SPDX-License-Identifier: GPL-3.0-or-later
 * Run by cmake/guestspace.cmake at configure time. The mapping is the one that host_wmem_reserve makes
 * (tools/ctil/resolute/unix/unix.c): no memory stands behind it.
 */
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>

#ifndef MAP_ANON
#define MAP_ANON MAP_ANONYMOUS
#endif
#ifndef MAP_NORESERVE
#define MAP_NORESERVE 0
#endif

int main(void)
{
	unsigned n;
	for (n = sizeof(void *) * 8 - 1; n >= 20; n--) {
		size_t size = ((size_t)1 << n) + 4096;
		void *m = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
		if (m != MAP_FAILED) {
			munmap(m, size);
			printf("%u\n", n);
			return 0;
		}
	}
	return 1;
}
