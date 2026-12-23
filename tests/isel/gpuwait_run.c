/* gpuwait_run.c - a wait for a GPU that never ends (tools/btil/src/gpudisp.c): the dispatch gives up after its limit and the
 * loop is done on the CPU, the device is asked nothing again, in a child neither, and the process ends.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * It hangs a device on purpose, so it runs on a software one alone (lavapipe, tests/isel/gpuwait.cmake) and asks first.
 */
#define _POSIX_C_SOURCE 200809L
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "gpudisp.h"

/* layout(local_size_x = 1) in; layout(set = 2, binding = 0) buffer B { uint w[]; };
 * void main() { w[gl_WorkGroupID.x] += 1u + gl_WorkGroupID.x; } */
static const uint32_t good[] = {
	0x07230203, 0x00010000, 0x0008000b, 0x0000001e, 0x00000000, 0x00020011, 0x00000001, 0x0006000b,
	0x00000001, 0x4c534c47, 0x6474732e, 0x3035342e, 0x00000000, 0x0003000e, 0x00000000, 0x00000001,
	0x0006000f, 0x00000005, 0x00000004, 0x6e69616d, 0x00000000, 0x0000000f, 0x00060010, 0x00000004,
	0x00000011, 0x00000001, 0x00000001, 0x00000001, 0x00040047, 0x00000007, 0x00000006, 0x00000004,
	0x00030047, 0x00000008, 0x00000003, 0x00050048, 0x00000008, 0x00000000, 0x00000023, 0x00000000,
	0x00040047, 0x0000000a, 0x00000021, 0x00000000, 0x00040047, 0x0000000a, 0x00000022, 0x00000002,
	0x00040047, 0x0000000f, 0x0000000b, 0x0000001a, 0x00040047, 0x0000001d, 0x0000000b, 0x00000019,
	0x00020013, 0x00000002, 0x00030021, 0x00000003, 0x00000002, 0x00040015, 0x00000006, 0x00000020,
	0x00000000, 0x0003001d, 0x00000007, 0x00000006, 0x0003001e, 0x00000008, 0x00000007, 0x00040020,
	0x00000009, 0x00000002, 0x00000008, 0x0004003b, 0x00000009, 0x0000000a, 0x00000002, 0x00040015,
	0x0000000b, 0x00000020, 0x00000001, 0x0004002b, 0x0000000b, 0x0000000c, 0x00000000, 0x00040017,
	0x0000000d, 0x00000006, 0x00000003, 0x00040020, 0x0000000e, 0x00000001, 0x0000000d, 0x0004003b,
	0x0000000e, 0x0000000f, 0x00000001, 0x0004002b, 0x00000006, 0x00000010, 0x00000000, 0x00040020,
	0x00000011, 0x00000001, 0x00000006, 0x0004002b, 0x00000006, 0x00000014, 0x00000001, 0x00040020,
	0x00000018, 0x00000002, 0x00000006, 0x0006002c, 0x0000000d, 0x0000001d, 0x00000014, 0x00000014,
	0x00000014, 0x00050036, 0x00000002, 0x00000004, 0x00000000, 0x00000003, 0x000200f8, 0x00000005,
	0x00050041, 0x00000011, 0x00000012, 0x0000000f, 0x00000010, 0x0004003d, 0x00000006, 0x00000013,
	0x00000012, 0x00050041, 0x00000011, 0x00000015, 0x0000000f, 0x00000010, 0x0004003d, 0x00000006,
	0x00000016, 0x00000015, 0x00050080, 0x00000006, 0x00000017, 0x00000014, 0x00000016, 0x00060041,
	0x00000018, 0x00000019, 0x0000000a, 0x0000000c, 0x00000013, 0x0004003d, 0x00000006, 0x0000001a,
	0x00000019, 0x00050080, 0x00000006, 0x0000001b, 0x0000001a, 0x00000017, 0x00060041, 0x00000018,
	0x0000001c, 0x0000000a, 0x0000000c, 0x00000013, 0x0003003e, 0x0000001c, 0x0000001b, 0x000100fd,
	0x00010038,
};
/* the same, but: void main() { while (true) atomicAdd(w[0], 1u); } */
static const uint32_t endless[] = {
	0x07230203, 0x00010000, 0x0008000b, 0x0000001b, 0x00000000, 0x00020011, 0x00000001, 0x0006000b,
	0x00000001, 0x4c534c47, 0x6474732e, 0x3035342e, 0x00000000, 0x0003000e, 0x00000000, 0x00000001,
	0x0005000f, 0x00000005, 0x00000004, 0x6e69616d, 0x00000000, 0x00060010, 0x00000004, 0x00000011,
	0x00000001, 0x00000001, 0x00000001, 0x00040047, 0x0000000e, 0x00000006, 0x00000004, 0x00030047,
	0x0000000f, 0x00000003, 0x00050048, 0x0000000f, 0x00000000, 0x00000023, 0x00000000, 0x00040047,
	0x00000011, 0x00000021, 0x00000000, 0x00040047, 0x00000011, 0x00000022, 0x00000002, 0x00040047,
	0x0000001a, 0x0000000b, 0x00000019, 0x00020013, 0x00000002, 0x00030021, 0x00000003, 0x00000002,
	0x00020014, 0x0000000b, 0x00030029, 0x0000000b, 0x0000000c, 0x00040015, 0x0000000d, 0x00000020,
	0x00000000, 0x0003001d, 0x0000000e, 0x0000000d, 0x0003001e, 0x0000000f, 0x0000000e, 0x00040020,
	0x00000010, 0x00000002, 0x0000000f, 0x0004003b, 0x00000010, 0x00000011, 0x00000002, 0x00040015,
	0x00000012, 0x00000020, 0x00000001, 0x0004002b, 0x00000012, 0x00000013, 0x00000000, 0x00040020,
	0x00000014, 0x00000002, 0x0000000d, 0x0004002b, 0x0000000d, 0x00000016, 0x00000001, 0x0004002b,
	0x0000000d, 0x00000017, 0x00000000, 0x00040017, 0x00000019, 0x0000000d, 0x00000003, 0x0006002c,
	0x00000019, 0x0000001a, 0x00000016, 0x00000016, 0x00000016, 0x00050036, 0x00000002, 0x00000004,
	0x00000000, 0x00000003, 0x000200f8, 0x00000005, 0x000200f9, 0x00000006, 0x000200f8, 0x00000006,
	0x000400f6, 0x00000008, 0x00000009, 0x00000000, 0x000200f9, 0x0000000a, 0x000200f8, 0x0000000a,
	0x000400fa, 0x0000000c, 0x00000007, 0x00000008, 0x000200f8, 0x00000007, 0x00060041, 0x00000014,
	0x00000015, 0x00000011, 0x00000013, 0x00000013, 0x000700ea, 0x0000000d, 0x00000018, 0x00000015,
	0x00000016, 0x00000017, 0x00000016, 0x000200f9, 0x00000009, 0x000200f8, 0x00000009, 0x000200f9,
	0x00000006, 0x000200f8, 0x00000008, 0x000100fd, 0x00010038,
};

static int failed;

static void check(const char *what, long got, long want)
{
	if (got != want) {
		printf("FAIL: %s: %ld, not %ld\n", what, got, want);
		failed = 1;
	}
}

static double now(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

void ctil_engine_par_for(void (*fn)(void *, uint32_t), void *ctx, uint32_t n)
{
	uint32_t i;
	for (i = 0; i < n; i++)
		fn(ctx, i);
}

static void item(void *ctx, uint32_t i) { ((uint32_t *)ctx)[i] = i * i; }

/* the good kernel on the device: did it run, and are its four words right (untouched when it did not) */
static int runs(void)
{
	uint32_t w[4] = {10, 20, 30, 40};
	struct ctil_gpu_dispatch_desc d;
	int ran;
	memset(&d, 0, sizeof d);
	d.code = good, d.code_bytes = sizeof good, d.buf_words = w, d.buf_word_count = 4;
	d.groups_x = 4, d.groups_y = d.groups_z = 1;
	ran = ctil_gpu_dispatch(&d);
	check("the words", w[0] == (ran ? 11u : 10u) && w[1] == (ran ? 22u : 20u) && w[2] == (ran ? 33u : 30u) &&
	      w[3] == (ran ? 44u : 40u), 1);
	return ran;
}

#define NO_PRICE 77

/* the test in a process of its own -> 0, 1 failed, NO_PRICE: the device's probe gave no price (a busy machine), so that nothing
 * was sent to it */
static int test(void)
{
	static uint32_t out[64];
	struct ctil_gpu_slot slots[CTIL_GPU_SLOTS_MAX];
	struct ctil_gpu_probe probes[CTIL_GPU_SLOTS_MAX];
	struct ctil_gpu_kernel_blob blob;
	struct ctil_gpu_kernel_desc kd;
	struct ctil_gpu_stats st;
	uint32_t i, n = ctil_gpu_discover(slots, CTIL_GPU_SLOTS_MAX);
	double t;
	int status = -1;
	pid_t pid;

	for (i = 0; i < n; i++)
		if (slots[i].tier != CTIL_GPU_TIER_SOFTWARE) {
			printf("SKIP: slot %u is no software device, and this test hangs its device\n", slots[i].index);
			return 0;
		}
	if (n == 0) {
		printf("SKIP: no software Vulkan device\n");
		return 0;
	}
	check("a dispatch before", runs(), 1);

	memset(&blob, 0, sizeof blob);
	blob.backend = "vk", blob.code = endless, blob.code_bytes = sizeof endless;
	memset(&kd, 0, sizeof kd);
	kd.blobs = &blob, kd.nblobs = 1, kd.ops_per_item = 1;
	ctil_gpu_force_gpu(1);
	(void)ctil_gpu_probe(UINT32_MAX, probes, CTIL_GPU_SLOTS_MAX); /* the probes have the default limit */
	ctil_gpu_limits(UINT64_C(300000000), 0);
	t = now();
	ctil_gpu_for(item, out, 64, &kd, 0, 0, 0);
	t = now() - t;
	ctil_gpu_get_stats(&st);
	if (st.cpu_priced_skips)
		return NO_PRICE;
	for (i = 0; i < 64; i++)
		if (out[i] != i * i)
			break;
	check("the loop, done on the CPU", (long)i, 64);
	check("a dispatch that ended", (long)st.gpu_dispatches, 0);
	check("work given back to the CPU", (long)st.cpu_fallbacks, 1);
	check("the wait took its limit", t >= 0.3, 1);

	t = now();
	check("a dispatch after", runs(), 0);
	check("slots probed after", (long)ctil_gpu_probe(UINT32_MAX, probes, CTIL_GPU_SLOTS_MAX), 0);
	fflush(stdout);
	pid = fork();
	if (pid == 0)
		_exit(runs());
	check("a child", pid > 0 && waitpid(pid, &status, 0) == pid && WIFEXITED(status) ? WEXITSTATUS(status) : -1, 0);
	check("nothing waits again", now() - t < 0.2, 1);
	puts(failed ? "FAIL: gpuwait_run" : "PASS: gpuwait_run");
	return failed;
}

int main(void)
{
	int i, status;
	for (i = 0; i < 20; i++) {
		pid_t pid = fork();
		if (pid == 0) {
			status = test();
			fflush(stdout);
			_exit(status);
		}
		if (pid < 0 || waitpid(pid, &status, 0) != pid || !WIFEXITED(status)) {
			puts("FAIL: gpuwait_run: the test's process did not end by itself");
			return 1;
		}
		if (WEXITSTATUS(status) != NO_PRICE)
			return WEXITSTATUS(status);
	}
	puts("SKIP: the device's probe gave no price in 20 runs");
	return 0;
}
