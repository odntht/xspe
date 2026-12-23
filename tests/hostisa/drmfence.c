/* drmfence.c - does this kernel's i915 driver give a batch's end as a file, and do poll and kevent wake on it?
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * On its own, with libdrm's or Linux's headers and nothing of the kit's:
 *   cc -O2 -o drmfence drmfence.c -I/usr/local/include/libdrm -lpthread     (FreeBSD)
 *   cc -O2 -o drmfence drmfence.c -I/usr/include/libdrm -lpthread           (Linux)
 *   ./drmfence [/dev/dri/renderD128]
 *
 * A batch waits on the GPU for a word in memory (MI_SEMAPHORE_WAIT, Intel gen 8 to 11), which another thread writes 5 ms
 * later: so the batch's end is known, and each way to wait for it is timed from there. 20 batches for each way:
 *   GEM_WAIT        the driver's own wait, as the presenter used it (DRM_IOCTL_I915_GEM_WAIT)
 *   poll, kevent    on the sync file that the driver gives with the batch (I915_EXEC_FENCE_OUT)
 * It prints each way's lateness, median and slowest, then how long a wait takes that is told to give up after 2 ms, and
 * how long the submission itself takes. "SKIP: " and why where there is no such driver or GPU. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#if defined(__FreeBSD__) || defined(__DragonFly__)
#include <sys/event.h>
#define HAS_KEVENT 1
#endif
#include <drm.h>
#include <i915_drm.h>

enum { WAYS = 3, TIMES = 20 };
static const char *way_name[WAYS] = { "GEM_WAIT", "poll", "kevent" };

static uint64_t now(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static int ask(int fd, unsigned long request, void *arg)
{
	int rc;
	do
		rc = ioctl(fd, request, arg);
	while (rc == -1 && (errno == EINTR || errno == EAGAIN));
	return rc == -1 ? -errno : 0;
}

static volatile uint32_t *word; /* what the batch waits for: 1 */
static volatile uint64_t released;

static void release(void)
{
	released = now();
	__atomic_thread_fence(__ATOMIC_SEQ_CST);
	*word = 1;
	__atomic_thread_fence(__ATOMIC_SEQ_CST);
}

static void *later(void *ms)
{
	struct timespec ts = { 0, (long)(intptr_t)ms * 1000000 };
	nanosleep(&ts, NULL);
	release();
	return NULL;
}

/* until FILE is readable or MS have gone -> 1, 0 or -errno */
static int by_poll(int file, int ms)
{
	struct pollfd p = { file, POLLIN, 0 };
	int n = poll(&p, 1, ms);
	return n < 0 ? -errno : n;
}

static int by_kevent(int file, int ms)
{
#ifdef HAS_KEVENT
	struct timespec ts = { ms / 1000, (long)(ms % 1000) * 1000000 };
	struct kevent ev, got;
	int q = kqueue(), n;
	if (q < 0)
		return -errno;
	EV_SET(&ev, file, EVFILT_READ, EV_ADD | EV_ONESHOT, 0, 0, 0);
	n = kevent(q, &ev, 1, &got, 1, &ts);
	n = n < 0 ? -errno : n == 1 && got.flags & EV_ERROR ? -(int)got.data : n;
	close(q);
	return n;
#else
	(void)file;
	(void)ms;
	return -ENOSYS;
#endif
}

static int cmp(const void *a, const void *b)
{
	uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
	return x < y ? -1 : x > y;
}

static int gpu;
static uint32_t ctx, bo;
static const uint64_t at = 1 << 20; /* the buffer's address on the GPU: the batch, and the word at its end */

/* the batch given to the GPU -> its sync file with OUT 1, else 0; or -errno */
static int submit(int out)
{
	struct drm_i915_gem_exec_object2 o;
	struct drm_i915_gem_execbuffer2 e;
	int rc;
	*word = 0;
	memset(&o, 0, sizeof o);
	memset(&e, 0, sizeof e);
	o.handle = bo;
	o.offset = at;
	o.flags = EXEC_OBJECT_PINNED | EXEC_OBJECT_SUPPORTS_48B_ADDRESS;
	e.buffers_ptr = (uintptr_t)&o;
	e.buffer_count = 1;
	e.batch_len = 32;
	e.flags = I915_EXEC_RENDER | I915_EXEC_NO_RELOC | (out ? I915_EXEC_FENCE_OUT : 0);
	e.rsvd1 = ctx;
	rc = ask(gpu, out ? DRM_IOCTL_I915_GEM_EXECBUFFER2_WR : DRM_IOCTL_I915_GEM_EXECBUFFER2, &e);
	return rc < 0 ? rc : out ? (int)(e.rsvd2 >> 32) : 0;
}

static int gem_wait(int64_t ns)
{
	struct drm_i915_gem_wait w;
	memset(&w, 0, sizeof w);
	w.bo_handle = bo;
	w.timeout_ns = ns;
	return ask(gpu, DRM_IOCTL_I915_GEM_WAIT, &w);
}

/* until the batch ends or MS have gone -> 1, 0 or -errno */
static int wait_way(int way, int file, int ms)
{
	int rc = way == 0 ? gem_wait((int64_t)ms * 1000000) : way == 1 ? by_poll(file, ms) : by_kevent(file, ms);
	return way != 0 ? rc : rc == 0 ? 1 : rc == -ETIME || rc == -ETIMEDOUT ? 0 : rc;
}

int main(int argc, char **argv)
{
	const char *path = argc > 1 ? argv[1] : "/dev/dri/renderD128";
	char name[64] = "";
	struct drm_version v;
	struct drm_i915_getparam g;
	struct drm_i915_gem_context_create c;
	struct drm_i915_gem_create m;
	struct drm_i915_gem_mmap_offset o;
	uint32_t *b;
	int chip = 0, rc, way, k, failed = 0, files, waited;
	uint64_t sub[TIMES];
	setvbuf(stdout, NULL, _IONBF, 0);
	if ((gpu = open(path, O_RDWR | O_CLOEXEC)) < 0) {
		printf("SKIP: %s: %s\n", path, strerror(errno));
		return 0;
	}
	memset(&v, 0, sizeof v);
	v.name = name;
	v.name_len = sizeof name - 1;
	if ((rc = ask(gpu, DRM_IOCTL_VERSION, &v)) < 0 || strcmp(name, "i915") != 0) {
		printf("SKIP: %s: the driver is %s, not i915\n", path, rc < 0 ? strerror(-rc) : name);
		return 0;
	}
	memset(&g, 0, sizeof g);
	g.param = I915_PARAM_CHIPSET_ID;
	g.value = &chip;
	ask(gpu, DRM_IOCTL_I915_GETPARAM, &g);
	printf("%s: i915 %d.%d.%d, device %04X\n", path, v.version_major, v.version_minor, v.version_patchlevel, (unsigned)chip);
	memset(&c, 0, sizeof c);
	memset(&m, 0, sizeof m);
	memset(&o, 0, sizeof o);
	m.size = 4096;
	if ((rc = ask(gpu, DRM_IOCTL_I915_GEM_CONTEXT_CREATE, &c)) < 0 || (rc = ask(gpu, DRM_IOCTL_I915_GEM_CREATE, &m)) < 0) {
		printf("SKIP: no context or no buffer: %s\n", strerror(-rc));
		return 0;
	}
	ctx = c.ctx_id;
	bo = o.handle = m.handle;
	o.flags = I915_MMAP_OFFSET_WC;
	if ((rc = ask(gpu, DRM_IOCTL_I915_GEM_MMAP_OFFSET, &o)) < 0
	    || (b = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, gpu, (off_t)o.offset)) == MAP_FAILED) {
		printf("SKIP: the buffer cannot be mapped: %s\n", strerror(rc < 0 ? -rc : errno));
		return 0;
	}
	word = b + 1023;
	/* MI_SEMAPHORE_WAIT: polled, until the word equals 1; then MI_BATCH_BUFFER_END */
	b[0] = 0x1Cu << 23 | 1u << 15 | 4u << 12 | 2u;
	b[1] = 1;
	b[2] = (uint32_t)(at + 1023 * 4);
	b[3] = 0;
	b[4] = 0x0Au << 23;
	for (k = 5; k < 8; k++)
		b[k] = 0;
	/* one batch first: it has to wait for the word, and to end with it */
	if ((rc = submit(0)) < 0) {
		printf("FAIL a batch: %s\n", strerror(-rc));
		return 1;
	}
	waited = wait_way(0, -1, 5) == 0;
	release();
	if (wait_way(0, -1, 1000) != 1 || !waited) {
		printf("SKIP: this GPU's batch did not wait for the word, or did not end with it (gen 8 to 11 do)\n");
		return 0;
	}
	rc = submit(1);
	files = rc >= 0;
	release();
	if (files) {
		by_poll(rc, 1000);
		close(rc);
	} else
		gem_wait(1000000000);
	printf("%s a sync file with a batch%s%s\n", files ? "ok" : "FAIL", files ? "" : ": refused: ", files ? "" : strerror(-rc));
	for (way = 0; way < WAYS; way++) {
		uint64_t late[TIMES], give_up[TIMES];
		int bad = 0, early = 0;
		if (way > 0 && !files)
			break;
#ifndef HAS_KEVENT
		if (way == 2)
			break;
#endif
		for (k = 0; k < TIMES; k++) {
			pthread_t th;
			uint64_t t;
			int file = submit(files), r;
			if (file < 0) {
				printf("FAIL a batch: %s\n", strerror(-file));
				return 1;
			}
			/* still running: a wait of 2 ms gives up, and says how long that took */
			t = now();
			r = wait_way(way, file, 2);
			give_up[k] = now() - t;
			early += r != 0;
			pthread_create(&th, NULL, later, (void *)(intptr_t)5);
			r = wait_way(way, file, 1000);
			t = now();
			pthread_join(th, NULL);
			bad += r != 1;
			early += t < released;
			late[k] = t > released ? t - released : 0;
			if (files)
				close(file);
		}
		qsort(late, TIMES, sizeof late[0], cmp);
		qsort(give_up, TIMES, sizeof give_up[0], cmp);
		failed |= bad || early;
		printf("%s %s: wakes %llu us after the end (median; slowest %llu us); told to give up after 2 ms: %llu us (slowest "
		       "%llu us); %d of %d refused, %d too early\n", bad || early ? "FAIL" : "ok", way_name[way],
		       (unsigned long long)late[TIMES / 2] / 1000, (unsigned long long)late[TIMES - 1] / 1000,
		       (unsigned long long)give_up[TIMES / 2] / 1000, (unsigned long long)give_up[TIMES - 1] / 1000, bad, TIMES, early);
	}
	/* the submission, with the last batch done */
	for (k = 0; k < TIMES; k++) {
		uint64_t t = now();
		int file = submit(files);
		sub[k] = now() - t;
		release();
		gem_wait(1000000000);
		if (files && file >= 0)
			close(file);
	}
	qsort(sub, TIMES, sizeof sub[0], cmp);
	printf("a submission takes %llu us (median; slowest %llu us)\n", (unsigned long long)sub[TIMES / 2] / 1000,
	       (unsigned long long)sub[TIMES - 1] / 1000);
	return failed || !files;
}
