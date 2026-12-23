/* SPDX-License-Identifier: GPL-3.0-or-later */
/* A call from the host into the image takes no lock once the image is loaded (aotlib.cmake): the linker's --wrap puts
 * this file between the program and pthread_mutex_lock, and in the place of the image's kit_main. */
#include <pthread.h>
#include <stdio.h>

int aot_square(int x);
int __real_pthread_mutex_lock(pthread_mutex_t *m);

static long locks;

int
__wrap_pthread_mutex_lock(pthread_mutex_t *m)
{
	locks++;
	return __real_pthread_mutex_lock(m);
}

void
__wrap_kit_main(void)
{
	long sum = aot_square(1), first = locks;
	int i;

	for (i = 0; i < 1000; i++)
		sum += aot_square(3);
	printf("%ld locks in 1000 calls after the first, sum %ld\n", locks - first, sum);
}
