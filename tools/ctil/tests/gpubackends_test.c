/* The back ends that may open a GPU (ctil --gpu-backends, tools/btil/src/gpudisp.c's ctil_gpu_backends): one that is
 * left out opens no device and loads no library, whatever asks: a discovery, a probe, a price, a dispatch. gpudisp.c is
 * compiled in here with open, ioctl, mmap and dlopen of the test's own, a machine with one RDNA2 GPU at renderD128
 * that gives contexts and buffers and refuses each command buffer, so the test needs no GPU and touches none. And a
 * fork: no process has a device that another opened. And the names of the kept searches: a slot's times in this run
 * are in none (names()).
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#define _POSIX_C_SOURCE 200809L
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

static unsigned opens, ioctls, libs, cs_calls, cs_allow;
static int held; /* the render node's files that this process has open */
static int allow_lock_open;
static int test_open(const char *path, int flags, ...);
static int test_close(int fd);
static void *test_mmap(void *at, size_t n, int prot, int flags, int fd, off_t off);
static int test_ioctl(int fd, unsigned long req, ...);
#ifdef CTIL_HAVE_VULKAN_H
static void *test_dlopen(const char *path, int flags);
#endif
#define open test_open
#define ioctl test_ioctl
#define dlopen test_dlopen
#define close test_close
#define mmap test_mmap
#include "gpudisp.c"
#undef open
#undef ioctl
#undef dlopen
#undef close
#undef mmap

#define FD 1000 /* the render node: no file of this process */

void ctil_engine_par_for(void (*fn)(void *, uint32_t), void *ctx, uint32_t n)
{
	uint32_t i;
	for (i = 0; i < n; i++)
		fn(ctx, i);
}

static int test_open(const char *path, int flags, ...)
{
	if (allow_lock_open && strstr(path, "xspe-ctil-gpu-")) {
		va_list ap;
		mode_t mode = 0;
		if (flags & O_CREAT) {
			va_start(ap, flags);
			mode = (mode_t)va_arg(ap, int);
			va_end(ap);
			return open(path, flags, mode);
		}
		return open(path, flags);
	}
	(void)flags;
	opens++;
	if (!strcmp(path, "/dev/dri/renderD128")) {
		held++;
		return FD;
	}
	errno = ENOENT;
	return -1;
}

static int test_close(int fd)
{
	if (fd == FD)
		held--;
	return fd == FD ? 0 : close(fd);
}

static void *test_mmap(void *at, size_t n, int prot, int flags, int fd, off_t off)
{
	(void)off;
	return fd == FD ? mmap(at, n, prot, flags | MAP_ANONYMOUS, -1, 0) : mmap(at, n, prot, flags, fd, off);
}

#ifdef CTIL_HAVE_VULKAN_H
static void *test_dlopen(const char *path, int flags)
{
	(void)path;
	(void)flags;
	libs++;
	return NULL;
}
#endif

static int test_ioctl(int fd, unsigned long req, ...)
{
	va_list ap;
	void *arg;
	va_start(ap, req);
	arg = va_arg(ap, void *);
	va_end(ap);
	ioctls++;
	errno = EINVAL;
	if (fd != FD)
		return -1;
#ifdef CTIL_HAVE_AMDGPU_DRM
	if (req == DRM_IOCTL_VERSION) {
		struct drm_version *v = arg;
		memcpy(v->name, "amdgpu", 6);
		return 0;
	}
	if (req == DRM_IOCTL_AMDGPU_INFO) {
		const struct drm_amdgpu_info *q = arg;
		void *out = (void *)(uintptr_t)q->return_pointer;
		if (q->query == AMDGPU_INFO_DEV_INFO) {
			struct drm_amdgpu_info_device *d = out;
			d->device_id = 0x73df;
			d->family = 143u;
			d->external_rev = 0x32u;
			return 0;
		}
		if (q->query == AMDGPU_INFO_HW_IP_INFO) {
			struct drm_amdgpu_info_hw_ip *h = out;
			h->hw_ip_version_major = 10u;
			h->hw_ip_version_minor = 3u;
			h->available_rings = 0xffu;
			return 0;
		}
		return q->query == AMDGPU_INFO_MEMORY ? 0 : -1;
	}
	if (req == DRM_IOCTL_AMDGPU_CTX || req == DRM_IOCTL_AMDGPU_GEM_CREATE || req == DRM_IOCTL_AMDGPU_GEM_MMAP ||
	    req == DRM_IOCTL_AMDGPU_GEM_VA || req == DRM_IOCTL_GEM_CLOSE)
		return 0;
	if (req == DRM_IOCTL_AMDGPU_CS) {
		cs_calls++;
		if (cs_calls <= cs_allow) {
			if (cs_calls == 1 && g_amd_devs[0].ssbo.map) {
				uint32_t *dst = (uint32_t *)g_amd_devs[0].ssbo.map;
				uint32_t i;
				for (i = 0; i < 4096u; i++)
					dst[i] = probe_alu_ref_item(i, PROBE_ALU_ITERS);
			}
			return 0;
		}
		return -1;
	}
	if (req == DRM_IOCTL_AMDGPU_WAIT_CS) {
		union drm_amdgpu_wait_cs *wcs = arg;
		wcs->out.status = 0u;
		return cs_calls <= cs_allow ? 0 : -1;
	}
#else
	(void)arg;
	(void)req;
#endif
	return -1; /* a command buffer: refused */
}

static int failed;

static void check(const char *list, const char *what, unsigned got, unsigned want)
{
	if (got == want)
		return;
	printf("%s: %s: %u, not %u\n", list, what, got, want);
	failed++;
}

/* the devices closed and the slots still known, as when a list is taken before the first device is opened */
static void closed(void)
{
#ifdef CTIL_HAVE_AMDGPU_DRM
	gpu_lock();
	amd_devs_close_locked();
	gpu_unlock();
#endif
}

/* LIST taken, all that may open a device asked: RAW slots found; the node and the library asked for or not */
static void with(const char *list, unsigned raw, int node, int lib)
{
	static const uint32_t code[4];
	uint32_t buf[4] = {0}, n;
	struct ctil_gpu_slot slots[CTIL_GPU_SLOTS_MAX];
	struct ctil_gpu_probe probes[CTIL_GPU_SLOTS_MAX];
	struct ctil_gpu_dispatch_desc d = {0};
	char bad[64];
#ifndef CTIL_HAVE_AMDGPU_DRM
	raw = 0, node = 0;
#endif
#ifndef CTIL_HAVE_VULKAN_H
	lib = 0;
#endif
	closed();
	opens = ioctls = libs = 0;
	check(list, "taken", (unsigned)ctil_gpu_backends(list, bad, sizeof bad), 1);
	n = ctil_gpu_discover(slots, CTIL_GPU_SLOTS_MAX);
	check(list, "slots", n, raw);
	if (raw && n)
		check(list, "the slot is the raw one", !strcmp(slots[0].backend, "amdgpu") && slots[0].tier == CTIL_GPU_TIER_RAW, 1);
	check(list, "probes", ctil_gpu_probe(UINT32_MAX, probes, CTIL_GPU_SLOTS_MAX), 0);
	check(list, "domains", ctil_gpu_rt_domains(0, 1, NULL, NULL, NULL, 0), 0);
	d.code = code, d.code_bytes = sizeof code, d.buf_words = buf, d.buf_word_count = 4;
	d.groups_x = d.groups_y = d.groups_z = 1;
	check(list, "dispatched", (unsigned)ctil_gpu_dispatch(&d), 0);
	check(list, "a render node was opened", opens > 0, (unsigned)node);
	check(list, "a render node was asked", ioctls > 0, (unsigned)node);
	check(list, "Vulkan's library was loaded", libs > 0, (unsigned)lib);
}

/* a slot whose timings differ from run to run: LAUNCH and PER are this one's */
static void probed(uint64_t launch, uint64_t per)
{
	gpu_lock();
	g_vk.probed = 1;
	g_vk.nslots = g_vk.nprobes = 1;
	memset(&g_vk.slots[0], 0, sizeof g_vk.slots[0]);
	memset(&g_vk.probes[0], 0, sizeof g_vk.probes[0]);
	g_vk.slots[0].backend = "vk";
	g_vk.slots[0].compute_queues = 1;
	g_vk.probes[0].ok = 1;
	g_vk.probes[0].launch_fs = launch;
	g_vk.probes[0].op_fs = g_vk.probes[0].lane_fs = per;
	rt_clear_obs_locked();
	rt_observe_kernel_locked(0, 7, 100, 64, per * 1000);
	gpu_unlock();
}

/* what Lisp gets of the slots (%LOOP-PRICES), which goes into the names of the kept searches, into OUT as a text; what a
 * dispatch is priced by into SEEN */
static void named(char *out, char *seen, size_t cap)
{
	struct ctil_rt_domain d[2];
	uint32_t n, i, k;
	for (k = 0; k < 2; k++) {
		char *to = k ? seen : out;
		size_t at = 0;
		uint64_t cy = 0, st = 0;
		memset(d, 0, sizeof d);
		n = ctil_gpu_rt_domains(7, (int)k, &cy, &st, d, 2);
		at += (size_t)snprintf(to + at, cap - at, "%u slots, step %llu", n, (unsigned long long)st);
		for (i = 0; i < n && at < cap; i++)
			at += (size_t)snprintf(to + at, cap - at, ", %llu %llu %llu %llu %llu", (unsigned long long)d[i].launch_fs,
			                       (unsigned long long)d[i].op_fs, (unsigned long long)d[i].lane_fs,
			                       (unsigned long long)d[i].klat_fs, (unsigned long long)d[i].kper_fs);
	}
}

/* two runs that time one slot differently: the same names, with no calibration file and with one */
static void names(void)
{
	static const char cal[] = "cpu 260000\nslot 0 60000000000 700 18000000 9800 1 64\nstep 14000000\n";
	char a[256], b[256], sa[256], sb[256], path[] = "/tmp/ctil-gpucal.XXXXXX";
	int fd = -1, k;
	for (k = 0; k < 2; k++) {
		const char *what = k ? "a calibration file" : "no calibration file";
		probed(450102149, 325931676);
		named(a, sa, sizeof a);
		probed(178374385, 178046588);
		named(b, sb, sizeof b);
		printf("%s: a name has \"%s\" and \"%s\"; a dispatch \"%s\" and \"%s\"\n", what, a, b, sa, sb);
		check(what, "the names are the same", !strcmp(a, b), 1);
		check(what, "a dispatch has the run's own times", strcmp(sa, sb) != 0, 1);
		if (k)
			break;
		fd = mkstemp(path);
		if (fd < 0 || write(fd, cal, sizeof cal - 1) != (ssize_t)(sizeof cal - 1) || !ctil_gpu_load_cal(path)) {
			printf("no calibration file %s\n", path);
			failed++;
			break;
		}
	}
	if (fd >= 0) {
		close(fd);
		unlink(path);
	}
	gpu_lock();
	memset(&g_rt_cal, 0, sizeof g_rt_cal);
	g_vk.probed = 0;
	g_vk.nslots = g_vk.nprobes = 0;
	gpu_unlock();
}

static void unknown(const char *list, const char *name)
{
	char bad[64] = "?";
	int before = g_gpu_be_on;
	check(list, "taken", (unsigned)ctil_gpu_backends(list, bad, sizeof bad), 0);
	if (strcmp(bad, name)) {
		printf("%s: names '%s', not '%s'\n", list, bad, name);
		failed++;
	}
	check(list, "the list before it stands", g_gpu_be_on == before, 1);
}

#ifdef CTIL_HAVE_AMDGPU_DRM
/* 0 when this process has no device open, and opens one of its own; else what is wrong */
static int own_device(void)
{
	struct amd_slot_dev *ad;
	if (g_amd_devs[0].ready || held)
		return 1;
	gpu_lock();
	ad = amd_get_slot_dev_locked(0);
	gpu_unlock();
	return !ad ? 2 : held != 1 ? 3 : 0;
}

static void forked(void)
{
	int st = -1;
	pid_t pid;
	check("fork", "a device of the parent's own", (unsigned)own_device(), 0);
	pid = fork();
	if (pid == 0)
		_exit(own_device());
	if (pid < 0 || waitpid(pid, &st, 0) != pid || !WIFEXITED(st))
		check("fork", "the child ran", 0, 1);
	check("fork", "a device of the child's own", (unsigned)WEXITSTATUS(st), 0);
	check("fork", "one of the parent's own again", (unsigned)own_device(), 0);
}

static void amdgpu_fail_cleanup(void)
{
	struct ctil_gpu_slot slots[CTIL_GPU_SLOTS_MAX];
	struct ctil_gpu_probe probes[CTIL_GPU_SLOTS_MAX];
	static const uint32_t blob[4] = {AMD_BLOB_MAGIC, 0x00100004u, 0xBF810000u, 0xBF810000u};
	uint32_t buf[4] = {0};
	char bad[64];

	closed();
	check("amd-fail", "backend amdgpu", (unsigned)ctil_gpu_backends("amdgpu", bad, sizeof bad), 1);
	check("amd-fail", "discover", ctil_gpu_discover(slots, CTIL_GPU_SLOTS_MAX), 1);

	/* Probe aborts immediately when warm-up CS fails after verify CS succeeds, and tears down the device. */
	cs_calls = 0;
	cs_allow = 1;
	check("amd-fail", "probe returns 0 on warm-up CS fail",
	      ctil_gpu_probe(UINT32_MAX, probes, CTIL_GPU_SLOTS_MAX), 0);
	check("amd-fail", "probe stopped at CS #2", cs_calls, 2);
	check("amd-fail", "probe closed failed device", (unsigned)held, 0);
	check("amd-fail", "probe cleared ready flag", (unsigned)g_amd_devs[0].ready, 0);

	/* amd_exec_cached tears down the device on CS failure instead of reusing a guilty context. */
	cs_calls = 0;
	cs_allow = 0;
	check("amd-fail", "exec returns 0 on CS fail",
	      (unsigned)amd_exec_cached(0, blob, 4, NULL, 0, buf, 4, 4, 0, NULL, 0, 1), 0);
	check("amd-fail", "exec closed failed device", (unsigned)held, 0);
	check("amd-fail", "exec cleared ready flag", (unsigned)g_amd_devs[0].ready, 0);
}
#endif

#ifdef CTIL_HAVE_PROC_GPU_LOCK
static void proc_lock_test(void)
{
	int lk, st = -1;
	pid_t pid;
	allow_lock_open = 1;
	lk = gpu_proc_lock_acquire();
	check("proclock", "parent acquired lock", lk >= 0, 1);
	pid = fork();
	if (pid == 0) {
		char path[96];
		int fd, rc;
#ifdef __ANDROID__
		snprintf(path, sizeof path, "/data/local/tmp/xspe-ctil-gpu-%lu.lock", (unsigned long)getuid());
#else
		snprintf(path, sizeof path, "/tmp/xspe-ctil-gpu-%lu.lock", (unsigned long)getuid());
#endif
		fd = open(path, O_RDWR | O_CLOEXEC);
		if (fd < 0)
			_exit(2);
		rc = flock(fd, LOCK_EX | LOCK_NB);
		close(fd);
		_exit(rc < 0 && errno == EWOULDBLOCK ? 0 : 1);
	}
	if (pid < 0 || waitpid(pid, &st, 0) != pid || !WIFEXITED(st))
		check("proclock", "child ran", 0, 1);
	check("proclock", "child saw lock contended", (unsigned)WEXITSTATUS(st), 0);
	gpu_proc_lock_release(lk);
	lk = gpu_proc_lock_acquire();
	check("proclock", "reacquired after release", lk >= 0, 1);
	gpu_proc_lock_release(lk);
	allow_lock_open = 0;
}
#endif

int main(void)
{
	/* all first: the raw slot it found is still known when the lists without it probe */
	with("all", 1, 1, 1);
	with("vk", 0, 0, 1);
	with("none", 0, 0, 0);
	with("amdgpu", 1, 1, 0);
	with("amdgpu_gfx9", 0, 1, 0);
	with("vk,d3dkmt_nv", 0, 0, 1);
#ifdef CTIL_HAVE_AMDGPU_DRM
	with("all", 1, 1, 1);
	closed();
	forked();
	amdgpu_fail_cleanup();
#endif
#ifdef CTIL_HAVE_PROC_GPU_LOCK
	proc_lock_test();
#endif
	names();
	unknown("glide", "glide");
	unknown("vk,glide", "glide");
	unknown("vk,", "");
	unknown("", "");
	unknown("amd", "amd");
	if (failed)
		return 1;
	puts("ok");
	return 0;
}
