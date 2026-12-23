/* gpudisp.c - backend-agnostic runtime GPU slot discovery for ctil (Phase 1.5, docs/plan.md).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Loads Vulkan dynamically at runtime (never hard-linked; degrades cleanly to 0 slots on nogpu,
 * xcc, headless, or cross-compile builds) and reports all enumerated candidates with driver tier,
 * (vendor, device) shadowing metadata, queue/UMA/int64 properties, and bans.h compute flags as
 * plain data to core:gpuslot. Zero environment-variable reads (tools/ci/check-getenv.py). */
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE /* flock */
#endif
#if !defined(__FreeBSD__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "gpudisp.h"
#include "gpuback.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(__FreeBSD__)
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/file.h>
#include <unistd.h>
#elif (defined(__unix__) || defined(__APPLE__)) && !defined(__DJGPP__) && !defined(__MSDOS__) && \
    !defined(CTIL_NO_GPU) && !defined(__XCC__)
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>
#define CTIL_HAVE_PROC_GPU_LOCK 1
#endif

/* Cross-process serialization for GPU probes and compute submits on POSIX hosts (Linux, macOS,
 * Android): concurrent ctil processes (ctest -j, check-machines --jobs) otherwise saturate small
 * iGPU compute rings simultaneously and trip amdgpu drm_sched ring/MODE2 resets. FreeBSD already
 * serializes full sessions via fbsd_gpu_lock_acquire. Held only around synchronous probes and
 * submit+wait (never across fork() or idle CPU work). */
#ifdef CTIL_HAVE_PROC_GPU_LOCK
static int gpu_proc_lock_acquire(void)
{
	char path[96];
	int fd;
#ifdef __ANDROID__
	snprintf(path, sizeof path, "/data/local/tmp/xspe-ctil-gpu-%lu.lock", (unsigned long)getuid());
#else
	snprintf(path, sizeof path, "/tmp/xspe-ctil-gpu-%lu.lock", (unsigned long)getuid());
#endif
	fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
	if (fd < 0)
		return -1;
	while (flock(fd, LOCK_EX) < 0) {
		if (errno != EINTR) {
			close(fd);
			return -1;
		}
	}
	return fd;
}

static void gpu_proc_lock_release(int fd)
{
	if (fd >= 0) {
		(void)flock(fd, LOCK_UN);
		close(fd);
	}
}
#else
static int gpu_proc_lock_acquire(void) { return -1; }
static void gpu_proc_lock_release(int fd) { (void)fd; }
#endif

#if defined(_MSC_VER) && !defined(__clang__) && !defined(__GNUC__)
#include <intrin.h>
#endif

void ctil_engine_par_for(void (*fn)(void *, uint32_t), void *ctx, uint32_t n);

#if (defined(__unix__) || defined(__APPLE__)) && !defined(__DJGPP__) && !defined(__MSDOS__) && !defined(CTIL_NO_POOL)
#include <pthread.h>
static pthread_mutex_t g_gpu_mu = PTHREAD_MUTEX_INITIALIZER;
static void gpu_lock(void) { pthread_mutex_lock(&g_gpu_mu); }
static void gpu_unlock(void) { pthread_mutex_unlock(&g_gpu_mu); }

/* A fork copies an open device: the child would have the parent's file, context and mapped command buffer, and two
 * processes would write one command buffer, each under a lock of its own (WORKER-MAP's workers). So every device is
 * closed before a fork; what the probes measured stays, and each process opens its own at its next dispatch. */
#define GPU_FORKS 1
static void gpu_devs_close_locked(void);
static void gpu_before_fork(void)
{
	gpu_lock();
	gpu_devs_close_locked();
}
/* asked before a device is opened to be kept -> 0 when the system cannot call it before a fork: none is opened */
static int gpu_fork_guard_locked(void)
{
	static int on;
	if (!on)
		on = pthread_atfork(gpu_before_fork, gpu_unlock, gpu_unlock) == 0;
	return on;
}
#elif defined(_WIN32) && !defined(CTIL_NO_POOL) && !defined(__xspe_cc__)
typedef struct {
	void *Ptr;
} ctil_gpu_srwlock;
__declspec(dllimport) void __stdcall AcquireSRWLockExclusive(ctil_gpu_srwlock *);
__declspec(dllimport) void __stdcall ReleaseSRWLockExclusive(ctil_gpu_srwlock *);
static ctil_gpu_srwlock g_gpu_mu = {NULL};
static void gpu_lock(void) { AcquireSRWLockExclusive(&g_gpu_mu); }
static void gpu_unlock(void) { ReleaseSRWLockExclusive(&g_gpu_mu); }
#else
static void gpu_lock(void) {}
static void gpu_unlock(void) {}
#endif
#ifndef GPU_FORKS
#define gpu_fork_guard_locked() 1
#endif

#if defined(_WIN32) && !defined(__xspe_cc__)
__declspec(dllimport) int __stdcall QueryPerformanceCounter(int64_t *);
__declspec(dllimport) int __stdcall QueryPerformanceFrequency(int64_t *);

static uint64_t probe_now_ns(void)
{
	static int64_t freq = 0;
	int64_t cnt = 0;
	if (freq == 0)
		QueryPerformanceFrequency(&freq);
	if (freq <= 0 || !QueryPerformanceCounter(&cnt) || cnt < 0)
		return 0;
	return ((uint64_t)cnt / (uint64_t)freq) * UINT64_C(1000000000) +
	       (((uint64_t)cnt % (uint64_t)freq) * UINT64_C(1000000000)) / (uint64_t)freq;
}
#elif defined(__unix__) || defined(__APPLE__) || defined(__XCC__)
static uint64_t probe_now_ns(void)
{
	struct timespec ts;
	if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0 || ts.tv_sec < 0 || ts.tv_nsec < 0)
		return 0;
	return (uint64_t)ts.tv_sec * UINT64_C(1000000000) + (uint64_t)ts.tv_nsec;
}
#else
static uint64_t probe_now_ns(void) { return 0; }
#endif

static uint64_t probe_median_u64(uint64_t *vals, uint32_t n)
{
	uint32_t i, j;
	for (i = 1; i < n; i++) {
		uint64_t key = vals[i];
		j = i;
		while (j > 0 && vals[j - 1] > key) {
			vals[j] = vals[j - 1];
			j--;
		}
		vals[j] = key;
	}
	return vals[n / 2];
}

#define PROBE_ALU_ITERS 64u
#define PROBE_LANE_ITERS 4096u /* Probe D: a lane's chain long enough to time against PROBE_ALU_ITERS' */
#define PROBE_CPU_ITEMS 4096u
#define PROBE_RUNS 5u
#define PROBE_WG_RUNS 3u
#define PROBE_WARM_DISPATCHES 16u /* full-device dispatches before the launch is timed: the device out of its idle state */
#define PROBE_LAUNCH_RUNS 15u     /* noop dispatches the launch is the least of */

static uint32_t probe_alu_ref_item(uint32_t gid, uint32_t iters)
{
	uint32_t acc = gid ^ UINT32_C(0x9e3779b9);
	uint32_t k;
	for (k = 0; k < iters; k++) {
		acc = acc * UINT32_C(1664525) + UINT32_C(1013904223);
		acc ^= acc >> 16;
	}
	return acc;
}

void ctil_cpu_probe(struct ctil_cpu_probe *out)
{
	uint64_t samples[PROBE_RUNS];
	volatile uint32_t sink = 0;
	uint32_t r, i;
	uint64_t med_ns;
	if (!out)
		return;
	memset(out, 0, sizeof *out);
	/* 1 warm-up pass before timing */
	{
		uint32_t sum = 0;
		for (i = 0; i < PROBE_CPU_ITEMS; i++)
			sum ^= probe_alu_ref_item(i, PROBE_ALU_ITERS);
		sink = sum;
	}
	for (r = 0; r < PROBE_RUNS; r++) {
		uint64_t t0 = probe_now_ns(), t1;
		uint32_t sum = 0;
		for (i = 0; i < PROBE_CPU_ITEMS; i++)
			sum ^= probe_alu_ref_item(i, PROBE_ALU_ITERS);
		sink = sum;
		t1 = probe_now_ns();
		samples[r] = t1 > t0 ? t1 - t0 : 0;
	}
	(void)sink;
	med_ns = probe_median_u64(samples, PROBE_RUNS);
	if (med_ns == 0)
		return;
	out->ok = 1;
	out->item_fs = (med_ns * UINT64_C(1000000)) / PROBE_CPU_ITEMS;
	if (out->item_fs == 0)
		out->item_fs = 1;
	out->op_fs = (med_ns * UINT64_C(1000000)) / (PROBE_CPU_ITEMS * UINT64_C(256));
	if (out->op_fs == 0)
		out->op_fs = 1;
	/* Core clock cycle time (fs/cycle): 8x-unrolled 1-cycle dependent add chain (same method as poolbench.c). */
	{
		const uint32_t cyc_iters = 131072u; /* 1,048,576 dependent adds (~0.2 ms @ 5 GHz) */
#if defined(__GNUC__) || defined(__clang__)
		uint64_t cyc_samples[PROBE_RUNS];
		volatile uint64_t csink = 0;
		uint64_t cmed_ns;
		uint32_t k;
#if defined(__x86_64__) || defined(__i386__)
#define PROBE_CYC_STEP(v) \
	__asm__ volatile("add $1, %0\n\tadd $1, %0\n\tadd $1, %0\n\tadd $1, %0\n\t" \
	                 "add $1, %0\n\tadd $1, %0\n\tadd $1, %0\n\tadd $1, %0" \
	                 : "+r"(v))
#elif defined(__aarch64__)
#define PROBE_CYC_STEP(v) \
	__asm__ volatile("add %0, %0, #1\n\tadd %0, %0, #1\n\tadd %0, %0, #1\n\tadd %0, %0, #1\n\t" \
	                 "add %0, %0, #1\n\tadd %0, %0, #1\n\tadd %0, %0, #1\n\tadd %0, %0, #1" \
	                 : "+r"(v))
#else
#define PROBE_CYC_STEP(v) \
	do { \
		__asm__ volatile("" : "+r"(v)); (v)++; __asm__ volatile("" : "+r"(v)); (v)++; \
		__asm__ volatile("" : "+r"(v)); (v)++; __asm__ volatile("" : "+r"(v)); (v)++; \
		__asm__ volatile("" : "+r"(v)); (v)++; __asm__ volatile("" : "+r"(v)); (v)++; \
		__asm__ volatile("" : "+r"(v)); (v)++; __asm__ volatile("" : "+r"(v)); (v)++; \
	} while (0)
#endif
		{
			uint64_t x = 0;
			for (k = 0; k < cyc_iters; k++)
				PROBE_CYC_STEP(x);
			csink = x;
		}
		for (r = 0; r < PROBE_RUNS; r++) {
			uint64_t x = r, t0 = probe_now_ns(), t1;
			for (k = 0; k < cyc_iters; k++)
				PROBE_CYC_STEP(x);
			csink = x;
			t1 = probe_now_ns();
			cyc_samples[r] = t1 > t0 ? t1 - t0 : 0;
		}
#undef PROBE_CYC_STEP
		(void)csink;
		cmed_ns = probe_median_u64(cyc_samples, PROBE_RUNS);
		if (cmed_ns > 0) {
			out->cycle_fs = (cmed_ns * UINT64_C(1000000)) / ((uint64_t)cyc_iters * UINT64_C(8));
			if (out->cycle_fs == 0)
				out->cycle_fs = 1;
		}
#endif
		if (out->cycle_fs == 0)
			out->cycle_fs = out->op_fs;
	}
	{
		const uint32_t copy_bytes = 256u * 1024u;
		uint8_t *src = (uint8_t *)malloc(copy_bytes);
		uint8_t *dst = (uint8_t *)malloc(copy_bytes);
		if (src && dst) {
			uint64_t cp_samples[PROBE_RUNS];
			uint64_t cp_ns;
			volatile uint8_t csink = 0;
			memset(src, 0x5A, copy_bytes);
			memcpy(dst, src, copy_bytes);
			csink = dst[0];
			for (r = 0; r < PROBE_RUNS; r++) {
				uint64_t t0 = probe_now_ns(), t1;
				src[r * 1024u] = (uint8_t)(r + 1u);
				memcpy(dst, src, copy_bytes);
				csink ^= dst[r * 1024u];
				t1 = probe_now_ns();
				cp_samples[r] = t1 > t0 ? t1 - t0 : 0;
			}
			(void)csink;
			cp_ns = probe_median_u64(cp_samples, PROBE_RUNS);
			if (cp_ns > 0)
				out->stage_mbps = ((uint64_t)copy_bytes * UINT64_C(1000)) / cp_ns;
		}
		free(src);
		free(dst);
	}
}

int ctil_gpu_split(uint64_t n, uint64_t gran, uint32_t nslots,
                   const uint64_t *launch, const uint64_t *per,
                   uint64_t *out, uint64_t *out_end_fs)
{
	uint32_t order[CTIL_GPU_SLOTS_MAX];
	uint32_t k, i, m = 0, best_k = 0, fast;
	double best_t = 0.0, sum_r = 0.0, sum_ar = 0.0;
	uint64_t g = gran ? gran : 1, given = 0, end = 0;

	if (out_end_fs)
		*out_end_fs = 0;
	if (!launch || !per || !out || nslots == 0)
		return 0;
	if (nslots > CTIL_GPU_SLOTS_MAX)
		nslots = CTIL_GPU_SLOTS_MAX;
	for (k = 0; k < nslots; k++)
		out[k] = 0;
	for (k = 0; k < nslots; k++) {
		if (per[k] > 0) {
			uint32_t j = m;
			while (j > 0 && launch[order[j - 1]] > launch[k]) {
				order[j] = order[j - 1];
				j--;
			}
			order[j] = k;
			m++;
		}
	}
	if (m == 0)
		return 0;
	if (n == 0)
		return 1;
	for (i = 0; i < m; i++) {
		uint32_t sk = order[i];
		double r = 1.0 / (double)per[sk];
		double tt;
		sum_r += r;
		sum_ar += (double)launch[sk] * r;
		tt = ((double)n + sum_ar) / sum_r;
		if (i == 0 || tt < best_t) {
			best_t = tt;
			best_k = i + 1;
		}
		if (i + 1 < m && (double)launch[order[i + 1]] >= best_t)
			break;
	}
	fast = order[0];
	for (i = 0; i < best_k; i++) {
		uint32_t sk = order[i];
		double items = (best_t - (double)launch[sk]) / (double)per[sk];
		uint64_t q, whole;
		if (items < 0.0)
			items = 0.0;
		q = (items / (double)g) >= (double)n ? (n / g) : (uint64_t)(items / (double)g);
		whole = g * q;
		if (whole > n - given)
			whole = n - given;
		out[sk] = whole;
		given += whole;
		if (per[sk] < per[fast])
			fast = sk;
	}
	out[fast] += n - given;
	for (k = 0; k < nslots; k++) {
		if (out[k] > 0) {
			uint64_t e = launch[k] + out[k] * per[k];
			if (e > end)
				end = e;
		}
	}
	if (out_end_fs)
		*out_end_fs = end;
	return 1;
}

uint64_t ctil_gpu_kernel_key(const uint32_t *words, uint32_t nwords)
{
	uint64_t h = UINT64_C(14695981039346656037);
	uint32_t i = 5u, k;
	if (!words || nwords < 5u)
		return 0;
	for (k = 0; k < 5u; k++)
		h = (h ^ (uint64_t)words[k]) * UINT64_C(1099511628211);
	if (words[0] != UINT32_C(0x07230203)) {
		/* Non-SPIR-V target blob (e.g. raw RDNA2 "RDN2" or Vega GFX9 "GFX9"): hash all remaining words. */
		for (; i < nwords; i++)
			h = (h ^ (uint64_t)words[i]) * UINT64_C(1099511628211);
		return h ? h : 1u;
	}
	while (i < nwords) {
		uint32_t wc = words[i] >> 16, op = words[i] & 0xFFFFu;
		if (wc == 0 || i + wc > nwords)
			wc = nwords - i; /* not SPIR-V: the rest as words */
		for (k = 0; k < wc; k++) {
			/* OpSpecConstant (50): result type, id, then its default value, which is not the kernel's */
			uint32_t w = (op == 50u && k >= 3u) ? 0u : words[i + k];
			h = (h ^ (uint64_t)w) * UINT64_C(1099511628211);
		}
		i += wc;
	}
	return h ? h : 1u;
}

/* ctil_gpu_force_slot's: the slot a dispatch must run on (UINT32_MAX: any, priced) */
static uint32_t g_force_slot = UINT32_MAX;

/* A * B, or UINT64_MAX past it */
static uint64_t sat_mul_u64(uint64_t a, uint64_t b)
{
	return (a != 0 && b > UINT64_MAX / a) ? UINT64_MAX : a * b;
}

/* the copies' rate of a slot's probe as the dispatch takes it: the slower of the device copy and the staging */
static uint64_t probe_xfer_mbps(const struct ctil_gpu_probe *p)
{
	uint64_t mbps = p->copy_mbps;
	if (p->stage_mbps > 0 && (mbps == 0 || p->stage_mbps < mbps))
		mbps = p->stage_mbps;
	return mbps;
}

/* the whole batch of N iterations of OPS operations on a slot of probe P, XFER_BYTES copied: its launch and
 * copies, then the iterations at the device's rate but no less than one iteration's chain in a lane alone */
static uint64_t probe_batch_fs(const struct ctil_gpu_probe *p, uint32_t n, uint64_t ops, uint64_t xfer_bytes)
{
	uint64_t mbps = probe_xfer_mbps(p), xfer_fs = 0, work, lat, total;
	if (mbps > 0 && xfer_bytes > 0)
		xfer_fs = (xfer_bytes <= UINT64_C(1000000000)) ? ((xfer_bytes * UINT64_C(1000000000)) / mbps)
		                                               : sat_mul_u64(xfer_bytes / mbps, UINT64_C(1000000000));
	work = sat_mul_u64((uint64_t)n, sat_mul_u64(ops, p->op_fs ? p->op_fs : 1u));
	lat = sat_mul_u64(ops, p->lane_fs);
	if (work < lat)
		work = lat;
	total = p->launch_fs + xfer_fs < p->launch_fs ? UINT64_MAX : p->launch_fs + xfer_fs;
	return total + work < total ? UINT64_MAX : total + work;
}

/* ---- Per-slot epoch-resident read-only GPU buffer arena (Phase 1.5) ---- */
#define CTIL_RO_CACHE_MAX 32u
#define CTIL_RO_BASE_INIT_WORDS (UINT32_C(1) << 18) /* 1 MiB transient prefix before resident arena */
#define CTIL_RO_MIN_SSBO_BYTES (UINT64_C(32) << 20) /* 32 MiB initial resident SSBO to avoid realloc churn */

struct ctil_ro_entry {
	const void *host_ptr;
	uint32_t eff_len;
	uint8_t elem_bytes;
	uint8_t signed_elem;
	uint8_t valid;
	uint64_t epoch;
	uint32_t vram_word_off;
	uint32_t word_count;
};

struct ctil_ro_arena {
	struct ctil_ro_entry entries[CTIL_RO_CACHE_MAX];
	uint32_t nentries;
	uint32_t base_words;
	uint32_t top_words;
	uint64_t ssbo_cap_bytes;
};

static struct ctil_ro_arena g_ro_arenas[CTIL_GPU_SLOTS_MAX];

static void ro_arena_reset_locked(uint32_t slot, int keep_cap)
{
	uint64_t cap;
	if (slot >= CTIL_GPU_SLOTS_MAX)
		return;
	cap = keep_cap ? g_ro_arenas[slot].ssbo_cap_bytes : 0;
	memset(&g_ro_arenas[slot], 0, sizeof g_ro_arenas[slot]);
	g_ro_arenas[slot].base_words = CTIL_RO_BASE_INIT_WORDS;
	g_ro_arenas[slot].top_words = CTIL_RO_BASE_INIT_WORDS;
	g_ro_arenas[slot].ssbo_cap_bytes = cap;
}

static int ro_arena_has_locked(uint32_t slot, const struct ctil_gpu_buf_desc *bd, uint32_t eff_len)
{
	uint32_t i;
	uint64_t ep;
	uint8_t eb;
	struct ctil_ro_arena *ar;
	if (slot >= CTIL_GPU_SLOTS_MAX || !bd || !bd->epoch_ptr || !bd->host_ptr || eff_len == 0)
		return 0;
	if ((bd->flags & CTIL_GPU_BUF_WRITE) || (bd->flags & CTIL_GPU_BUF_SLICE_N))
		return 0;
	ar = &g_ro_arenas[slot];
	ep = *bd->epoch_ptr;
	eb = bd->elem_bytes ? bd->elem_bytes : 4u;
	for (i = 0; i < ar->nentries; i++) {
		const struct ctil_ro_entry *e = &ar->entries[i];
		if (e->valid && e->host_ptr == bd->host_ptr && e->eff_len == eff_len &&
		    e->elem_bytes == eb && e->signed_elem == bd->signed_elem && e->epoch == ep)
			return 1;
	}
	return 0;
}

static void ro_pack_upload(uint32_t *dst, const struct ctil_gpu_ro_upload *ru)
{
	uint32_t elem_b = ru->elem_bytes ? (uint32_t)ru->elem_bytes : 4u;
	if (elem_b < 4u && ru->word_count > 0)
		dst[ru->word_count - 1u] = 0u;
	memcpy(dst, ru->host_ptr, (size_t)ru->eff_len * (size_t)elem_b);
}

static uint32_t ro_align16(uint32_t w)
{
	return (w + 15u) & ~15u;
}

static uint32_t gpu_buf_eff_len(const struct ctil_gpu_buf_desc *bd, uint32_t n)
{
	return ((bd->flags & CTIL_GPU_BUF_SLICE_N) && n < bd->len) ? n : bd->len;
}

static uint64_t gpu_buf_word_count(const struct ctil_gpu_buf_desc *bd, uint32_t eff_len)
{
	uint32_t elem_b = bd->elem_bytes ? (uint32_t)bd->elem_bytes : 4u;
	uint32_t writable = (bd->flags & CTIL_GPU_BUF_WRITE) ? 1u : 0u;
	if (writable && elem_b < 4u)
		return (uint64_t)eff_len;
	if (!writable && elem_b < 4u)
		return ((uint64_t)eff_len * (uint64_t)elem_b + 3u) / 4u;
	if (elem_b == 8u)
		return (uint64_t)eff_len * 2u;
	return (uint64_t)eff_len;
}

/* Honest per-slot transfer bytes for N iterations of KDESC: writable buffers upload + read back;
 * epoch-resident read-only buffers already cached for SLOT at matching *epoch_ptr transfer 0 bytes;
 * cold or non-epoch read-only buffers upload once and are never read back. Caller holds gpu_lock(). */
static uint64_t kdesc_xfer_bytes_locked(uint32_t slot, const struct ctil_gpu_kernel_desc *kdesc, uint32_t n)
{
	uint64_t up = 0, rb = 0;
	uint32_t b;
	if (!kdesc)
		return 0;
	for (b = 0; b < kdesc->nbufs; b++) {
		const struct ctil_gpu_buf_desc *bd = &kdesc->bufs[b];
		uint32_t writable = (bd->flags & CTIL_GPU_BUF_WRITE) ? 1u : 0u;
		uint32_t eff_len = gpu_buf_eff_len(bd, n);
		uint64_t w;
		if (eff_len == 0)
			continue;
		if (!writable && ro_arena_has_locked(slot, bd, eff_len))
			continue;
		w = gpu_buf_word_count(bd, eff_len);
		up += w * UINT64_C(4);
		if (writable)
			rb += w * UINT64_C(4);
	}
	return up + rb;
}

static uint64_t kdesc_xfer_bytes_for_slot(uint32_t slot, const struct ctil_gpu_kernel_desc *kdesc, uint32_t n)
{
	uint64_t xb;
	gpu_lock();
	xb = kdesc_xfer_bytes_locked(slot, kdesc, n);
	gpu_unlock();
	return xb;
}

static uint64_t g_last_vk_exec_ns; /* steady-state GPU submit..wait duration (Vulkan or raw AMDGPU) */

/* What a device may be asked for, since it may draw a screen, and may hang. A wait for it ends (the raw AMD back end's has
 * the same 5 s). A batch goes to it in parts of about a frame's length. And an iteration that by itself takes longer than
 * MOST in a lane is not sent: such a batch lasts as long in parts as at once, and longer in all (STOKE's chains on an RX
 * 6700 XT: 1 chain 0.13 s, 256 chains 0.6 s, #2568) */
#define CTIL_GPU_WAIT_NS UINT64_C(5000000000)
#define CTIL_GPU_PART_NS UINT64_C(16000000)
#define CTIL_GPU_MOST_NS UINT64_C(100000000)
static uint64_t g_gpu_wait_ns = CTIL_GPU_WAIT_NS, g_gpu_part_ns = CTIL_GPU_PART_NS;
static uint64_t g_gpu_long_ns; /* the part that took more than MOST and ended the last dispatch, 0: none */

void ctil_gpu_limits(uint64_t wait_ns, uint64_t part_ns)
{
	g_gpu_wait_ns = wait_ns ? wait_ns : CTIL_GPU_WAIT_NS;
	g_gpu_part_ns = part_ns ? part_ns : CTIL_GPU_PART_NS;
}

/* ---- The back ends that may open a device (ctil_gpu_backends) ---- */
#ifndef CTIL_GPU_BACKENDS
#define CTIL_GPU_BACKENDS "all"
#endif
enum { GPU_BE_VK, GPU_BE_AMDGPU, GPU_BE_AMDGPU_GFX9, GPU_BE_NV, GPU_BE_N };
static const char *const gpu_be_names[GPU_BE_N] = {"vk", "amdgpu", "amdgpu_gfx9", "d3dkmt_nv"};
static int g_gpu_be_on = -1; /* a bit for each GPU_BE_..., -1 until a list is taken */

int ctil_gpu_backends(const char *list, char *bad, size_t nbad)
{
	int on = 0;
	const char *p = list;
	if (!strcmp(list, "all") || !strcmp(list, "none")) {
		g_gpu_be_on = list[0] == 'a' ? (1 << GPU_BE_N) - 1 : 0;
		return 1;
	}
	for (;;) {
		size_t n = strcspn(p, ",");
		int k;
		for (k = 0; k < GPU_BE_N; k++)
			if (strlen(gpu_be_names[k]) == n && !strncmp(gpu_be_names[k], p, n))
				break;
		if (k == GPU_BE_N) {
			snprintf(bad, nbad, "%.*s", (int)n, p);
			return 0;
		}
		on |= 1 << k;
		if (!p[n])
			break;
		p += n + 1;
	}
	g_gpu_be_on = on;
	return 1;
}

/* whether back end K may open a device: each place that opens one (vk_session_open, amd_open_render_node,
 * nv_kmt_load) asks first, so no caller reaches a device past the list */
static inline int gpu_be_on(int k)
{
	char bad[64];
	if (g_gpu_be_on < 0 && !ctil_gpu_backends(CTIL_GPU_BACKENDS, bad, sizeof bad)) {
		fprintf(stderr, "ctil: CTIL_GPU_BACKENDS \"%s\" of the build: '%s' is none of %s: no GPU is opened\n",
		        CTIL_GPU_BACKENDS, bad, CTIL_GPU_BACKENDS_KNOWN);
		g_gpu_be_on = 0;
	}
	return g_gpu_be_on >> k & 1;
}

/* ---- Raw Linux AMDGPU DRM compute backend (GFX10.3 wave32 & GFX9 wave64, zero Mesa/libdrm/Vulkan/ROCm) ---- */
#if defined(__linux__) && !defined(CTIL_NO_GPU) && !defined(__XCC__)
#if defined(__has_include)
#if __has_include(<drm/drm.h>) && __has_include(<drm/amdgpu_drm.h>)
#define CTIL_HAVE_AMDGPU_DRM 1
#endif
#endif
#endif

#ifdef CTIL_HAVE_AMDGPU_DRM
#include <drm/amdgpu_drm.h>
#include <drm/drm.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define AMD_KERN_CACHE_CAP 64u
#define AMD_KERN_BO_BYTES (UINT64_C(2) << 20)
#define AMD_IB_BO_BYTES UINT64_C(65536)
#define AMD_KARG_BO_BYTES UINT64_C(4096)
#define AMD_BLOB_MAGIC UINT32_C(0x52444E32) /* "RDN2" */
#define AMD_GFX9_BLOB_MAGIC UINT32_C(0x47465839) /* "GFX9" */

/* RDNA2 wave32 copy kernel (16 dwords, 4 VGPRs, 14 SGPRs; encoded via src/isa/rdna/encode.lisp):
 * kernarg s[0:1]: +0 src_va (u64), +8 dst_va (u64), +16 n_words (u32); local_x = 32. */
static const uint32_t amd_rdna2_copy[] = {
	0xF40C0100u, 0xFA000000u, 0x8F0C8502u, 0x4A02000Cu, 0xBF8C0000u, 0x7D880208u, 0xBE8D3C6Au, 0xBF880007u,
	0x34040282u, 0xDC308000u, 0x03040002u, 0xBF8C0000u, 0xDC708000u, 0x00060302u, 0xBF8C0000u, 0xBF810000u,
};

/* RDNA2 wave32 ALU probe kernel (30 dwords, 5 VGPRs, 16 SGPRs; matches probe_alu_ref_item bit-for-bit):
 * kernarg s[0:1]: +0 dst_va (u64), +8 iters (u32), +12 n_items (u32); local_x = 32. */
static const uint32_t amd_rdna2_probe[] = {
	0xF4080100u, 0xFA000000u, 0x8F0A8502u, 0x4A02000Au, 0xBE8B03FFu, 0x9E3779B9u, 0xBE8C03FFu, 0x0019660Du,
	0xBE8D03FFu, 0x3C6EF35Fu, 0x3A04020Bu, 0xBF8C0000u, 0xBE8E0380u, 0xBF0A060Eu, 0xBF840007u, 0xD5690002u,
	0x02001902u, 0x4A04040Du, 0x2C060490u, 0x3A040503u, 0x800E810Eu, 0xBF82FFF7u, 0x7D880207u, 0xBE8F3C6Au,
	0xBF880004u, 0x34080282u, 0xDC708000u, 0x00040204u, 0xBF8C0000u, 0xBF810000u,
};

/* GFX9 (GCN 5.1 / Vega [VEGAISA]) wave64 copy kernel (16 dwords, 4 VGPRs, 16 SGPRs; encoded via
 * src/isa/rdna/encode.lisp under gfx90c): kernarg s[0:1]: +0 src_va (u64), +8 dst_va (u64),
 * +16 n_words (u32); local_x = 64. */
static const uint32_t amd_gfx9_copy[] = {
	0xC00E0100u, 0x00000000u, 0x8E0C8602u, 0x6802000Cu, 0xBF8C0000u, 0x7D980208u, 0xBE8E206Au, 0xBF880007u,
	0x24040282u, 0xDC508000u, 0x03040002u, 0xBF8C0000u, 0xDC708000u, 0x00060302u, 0xBF8C0000u, 0xBF810000u,
};

/* GFX9 (GCN 5.1 / Vega [VEGAISA]) wave64 ALU probe kernel (30 dwords, 5 VGPRs, 16 SGPRs; encoded via
 * src/isa/rdna/encode.lisp under gfx90c; matches probe_alu_ref_item bit-for-bit):
 * kernarg s[0:1]: +0 dst_va (u64), +8 iters (u32), +12 n_items (u32); local_x = 64. */
static const uint32_t amd_gfx9_probe[] = {
	0xC00A0100u, 0x00000000u, 0x8E0A8602u, 0x6802000Au, 0xBE8B00FFu, 0x9E3779B9u, 0xBE8C00FFu, 0x0019660Du,
	0xBE8D00FFu, 0x3C6EF35Fu, 0x2A04020Bu, 0xBF8C0000u, 0xBE8E0080u, 0xBF0A060Eu, 0xBF840007u, 0xD2850002u,
	0x02001902u, 0x6804040Du, 0x20060490u, 0x2A040503u, 0x800E810Eu, 0xBF82FFF7u, 0x7D980207u, 0xBE88206Au,
	0xBF880004u, 0x24080282u, 0xDC708000u, 0x00040204u, 0xBF8C0000u, 0xBF810000u,
};

struct amd_bo {
	uint32_t handle;
	uint64_t va;
	uint64_t size;
	void *map;
};

struct amd_kern_ent {
	uint64_t hash;
	uint32_t dwords;
	uint32_t *words;
	uint64_t va;
};

struct amd_slot_dev {
	int ready;
	int fd;
	uint32_t gfx_gen; /* 9: GFX9 Vega wave64; 10: GFX10.3 RDNA2 wave32 */
	uint32_t ctx_id;
	uint32_t ib_size_align;
	uint32_t gpu_counter_freq; /* kHz */
	uint64_t va_align;
	uint64_t va_next;
	int vram_visible;
	int ssbo_in_vram;
	struct amd_bo ib;
	struct amd_bo kern;
	struct amd_bo karg;
	struct amd_bo ssbo;
	struct amd_bo rb_gtt;
	uint64_t kern_top;
	uint64_t copy_va;
	struct amd_kern_ent kcache[AMD_KERN_CACHE_CAP];
	uint32_t nkcache;
};

static int g_amd_slot_node[CTIL_GPU_SLOTS_MAX]; /* renderD number (128..135), or 0 if not an amdgpu slot */
static struct amd_slot_dev g_amd_devs[CTIL_GPU_SLOTS_MAX];

static int amd_ioctl_retry(int fd, unsigned long req, void *arg)
{
	int rc;
	do {
		rc = ioctl(fd, req, arg);
	} while (rc < 0 && (errno == EINTR || errno == EAGAIN));
	return rc;
}

static uint64_t amd_align_up(uint64_t v, uint64_t a)
{
	if (a <= 1u)
		return v;
	return ((v + a - 1u) / a) * a;
}

static uint64_t amd_fnv1a_64(const uint32_t *w, uint32_t n)
{
	uint64_t h = UINT64_C(14695981039346656037);
	uint32_t i;
	for (i = 0; i < n; i++)
		h = (h ^ (uint64_t)w[i]) * UINT64_C(1099511628211);
	return h;
}

static int amd_bo_alloc(struct amd_slot_dev *ad, uint64_t size, uint64_t domains, uint64_t flags,
                        uint32_t vm_flags, int map_it, struct amd_bo *out)
{
	union drm_amdgpu_gem_create gc;
	union drm_amdgpu_gem_mmap gm;
	struct drm_amdgpu_gem_va gva;
	struct drm_gem_close gcl;
	uint64_t asize = amd_align_up(size ? size : 4096u, 4096u);
	void *p = NULL;
	uint64_t va;

	memset(out, 0, sizeof *out);
	memset(&gc, 0, sizeof gc);
	gc.in.bo_size = asize;
	gc.in.alignment = 4096u;
	gc.in.domains = domains;
	gc.in.domain_flags = flags;
	if (amd_ioctl_retry(ad->fd, DRM_IOCTL_AMDGPU_GEM_CREATE, &gc) < 0) {
		if (flags & AMDGPU_GEM_CREATE_COHERENT) {
			memset(&gc, 0, sizeof gc);
			gc.in.bo_size = asize;
			gc.in.alignment = 4096u;
			gc.in.domains = domains;
			gc.in.domain_flags = flags & ~(uint64_t)AMDGPU_GEM_CREATE_COHERENT;
			if (amd_ioctl_retry(ad->fd, DRM_IOCTL_AMDGPU_GEM_CREATE, &gc) < 0)
				return 0;
		} else {
			return 0;
		}
	}
	if (map_it) {
		memset(&gm, 0, sizeof gm);
		gm.in.handle = gc.out.handle;
		if (amd_ioctl_retry(ad->fd, DRM_IOCTL_AMDGPU_GEM_MMAP, &gm) < 0) {
			memset(&gcl, 0, sizeof gcl);
			gcl.handle = gc.out.handle;
			(void)amd_ioctl_retry(ad->fd, DRM_IOCTL_GEM_CLOSE, &gcl);
			return 0;
		}
		p = mmap(NULL, (size_t)asize, PROT_READ | PROT_WRITE, MAP_SHARED, ad->fd, (off_t)gm.out.addr_ptr);
		if (p == MAP_FAILED) {
			memset(&gcl, 0, sizeof gcl);
			gcl.handle = gc.out.handle;
			(void)amd_ioctl_retry(ad->fd, DRM_IOCTL_GEM_CLOSE, &gcl);
			return 0;
		}
	}
	va = amd_align_up(ad->va_next, ad->va_align);
	ad->va_next = amd_align_up(va + asize, ad->va_align);
	memset(&gva, 0, sizeof gva);
	gva.handle = gc.out.handle;
	gva.operation = AMDGPU_VA_OP_MAP;
	gva.flags = vm_flags;
	gva.va_address = va;
	gva.offset_in_bo = 0;
	gva.map_size = asize;
	if (amd_ioctl_retry(ad->fd, DRM_IOCTL_AMDGPU_GEM_VA, &gva) < 0) {
		if (p)
			munmap(p, (size_t)asize);
		memset(&gcl, 0, sizeof gcl);
		gcl.handle = gc.out.handle;
		(void)amd_ioctl_retry(ad->fd, DRM_IOCTL_GEM_CLOSE, &gcl);
		return 0;
	}
	out->handle = gc.out.handle;
	out->va = va;
	out->size = asize;
	out->map = p;
	return 1;
}

static void amd_bo_free(struct amd_slot_dev *ad, struct amd_bo *bo)
{
	struct drm_amdgpu_gem_va gva;
	struct drm_gem_close gcl;
	if (!bo || bo->handle == 0)
		return;
	if (bo->map && bo->size > 0)
		munmap(bo->map, (size_t)bo->size);
	if (ad && ad->fd >= 0 && bo->va > 0) {
		memset(&gva, 0, sizeof gva);
		gva.handle = bo->handle;
		gva.operation = AMDGPU_VA_OP_UNMAP;
		gva.va_address = bo->va;
		gva.map_size = bo->size;
		(void)amd_ioctl_retry(ad->fd, DRM_IOCTL_AMDGPU_GEM_VA, &gva);
	}
	if (ad && ad->fd >= 0) {
		memset(&gcl, 0, sizeof gcl);
		gcl.handle = bo->handle;
		(void)amd_ioctl_retry(ad->fd, DRM_IOCTL_GEM_CLOSE, &gcl);
	}
	memset(bo, 0, sizeof *bo);
}

static void amd_slot_dev_destroy(struct amd_slot_dev *ad)
{
	uint32_t i;
	if (!ad || !ad->ready)
		return;
	for (i = 0; i < ad->nkcache; i++)
		free(ad->kcache[i].words);
	amd_bo_free(ad, &ad->rb_gtt);
	amd_bo_free(ad, &ad->ssbo);
	amd_bo_free(ad, &ad->karg);
	amd_bo_free(ad, &ad->kern);
	amd_bo_free(ad, &ad->ib);
	if (ad->ctx_id != 0 && ad->fd >= 0) {
		union drm_amdgpu_ctx ctx;
		memset(&ctx, 0, sizeof ctx);
		ctx.in.op = AMDGPU_CTX_OP_FREE_CTX;
		ctx.in.ctx_id = ad->ctx_id;
		(void)amd_ioctl_retry(ad->fd, DRM_IOCTL_AMDGPU_CTX, &ctx);
	}
	if (ad->fd >= 0)
		close(ad->fd);
	memset(ad, 0, sizeof *ad);
	ad->fd = -1;
}

static void amd_devs_close_locked(void)
{
	uint32_t i;
	for (i = 0; i < CTIL_GPU_SLOTS_MAX; i++)
		amd_slot_dev_destroy(&g_amd_devs[i]);
}

static void amd_global_shutdown_locked(void)
{
	amd_devs_close_locked();
	memset(g_amd_slot_node, 0, sizeof g_amd_slot_node);
}

static void nv_global_shutdown_locked(void);

static int g_amd_atexit_reg = 0;

static void amd_atexit(void)
{
	gpu_lock();
	amd_global_shutdown_locked();
	nv_global_shutdown_locked();
	gpu_unlock();
}

/* GFX9 / GFX10.3 compute PM4 packet emitters (mirrors src/isa/rdna/pm4.lisp [MESADEV]). */
static uint32_t amd_pm4_hdr(uint32_t opcode, uint32_t body_dw)
{
	return UINT32_C(0xC0000002) | ((body_dw - 1u) << 16) | (opcode << 8);
}

static void amd_ib_set_sh(uint32_t *ib, uint32_t *pos, uint32_t reg, uint32_t n, const uint32_t *v)
{
	uint32_t i;
	ib[(*pos)++] = amd_pm4_hdr(0x76u, n + 1u);
	ib[(*pos)++] = reg;
	for (i = 0; i < n; i++)
		ib[(*pos)++] = v[i];
}

static void amd_ib_acquire_mem_gen(uint32_t *ib, uint32_t *pos, uint32_t gfx_gen, int wb_inv)
{
	if (gfx_gen == 9u) {
		/* GFX9 6-body-dword PKT3_ACQUIRE_MEM with CP_COHER_CNTL in dword 1 [MESADEV]. */
		ib[(*pos)++] = amd_pm4_hdr(0x58u, 6u);
		ib[(*pos)++] = wb_inv ? UINT32_C(0x88C40000) : UINT32_C(0xA8C40000);
		ib[(*pos)++] = UINT32_C(0xFFFFFFFF);
		ib[(*pos)++] = UINT32_C(0x000000FF);
		ib[(*pos)++] = 0u;
		ib[(*pos)++] = 0u;
		ib[(*pos)++] = 0x0Au;
	} else {
		/* GFX10.3 7-body-dword PKT3_ACQUIRE_MEM with GCR_CNTL in dword 7 [MESADEV]. */
		ib[(*pos)++] = amd_pm4_hdr(0x58u, 7u);
		ib[(*pos)++] = 0u;
		ib[(*pos)++] = UINT32_C(0xFFFFFFFF);
		ib[(*pos)++] = UINT32_C(0x000000FF);
		ib[(*pos)++] = 0u;
		ib[(*pos)++] = 0u;
		ib[(*pos)++] = 0x0Au;
		ib[(*pos)++] = wb_inv ? UINT32_C(0x0000C380) : UINT32_C(0x0000C381);
	}
}

/* Top-of-pipe GPU clock timestamp via PKT3_COPY_DATA (0x40): SRC_SEL=9 (COPY_DATA_TIMESTAMP),
 * DST_SEL=5 (memory), COUNT_SEL=1 (64-bit), WR_CONFIRM=1 (Mesa sid.h / ac_cmdbuf_cp.c [MESADEV]).
 * Used before dispatch on GFX9 MEC because PKT3_RELEASE_MEM is asynchronous at the CP and would
 * otherwise race behind a single-workgroup Probe D dispatch. */
static void amd_ib_copy_ts(uint32_t *ib, uint32_t *pos, uint64_t dst_va)
{
	ib[(*pos)++] = amd_pm4_hdr(0x40u, 5u);
	ib[(*pos)++] = (9u << 0) | (5u << 8) | (1u << 16) | (1u << 20);
	ib[(*pos)++] = 0u;
	ib[(*pos)++] = 0u;
	ib[(*pos)++] = (uint32_t)(dst_va & UINT64_C(0xFFFFFFFF));
	ib[(*pos)++] = (uint32_t)(dst_va >> 32);
}

static void amd_ib_release_ts(uint32_t *ib, uint32_t *pos, uint64_t dst_va)
{
	ib[(*pos)++] = amd_pm4_hdr(0x49u, 7u);
	ib[(*pos)++] = 0x00000528u; /* BOTTOM_OF_PIPE_TS (40) | EOP (5 << 8) */
	ib[(*pos)++] = 0x60000000u; /* DATA_SEL=3 (GPU clock counter), DST_SEL=mem */
	ib[(*pos)++] = (uint32_t)(dst_va & UINT64_C(0xFFFFFFFF));
	ib[(*pos)++] = (uint32_t)(dst_va >> 32);
	ib[(*pos)++] = 0u;
	ib[(*pos)++] = 0u;
	ib[(*pos)++] = 0u;
}

static void amd_ib_dispatch(uint32_t *ib, uint32_t *pos, uint32_t gfx_gen, uint64_t shader_va,
                            uint64_t kernarg_va, uint32_t vgprs, uint32_t sgprs, uint32_t groups_x,
                            uint32_t local_x)
{
	uint32_t rsrc1, rsrc2, init_word;
	uint32_t v2[2], v3[3], v1 = 0u;

	if (gfx_gen == 9u) {
		/* GFX9 COMPUTE_PGM_RSRC1 [VEGAISA][MESADEV]: 4-VGPR / 8-SGPR granules, no RSRC3. */
		uint32_t vgran = vgprs > 0u ? (vgprs - 1u) / 4u : 0u;
		uint32_t sgprs_tot = (sgprs ? sgprs : 32u) + 4u; /* reserve VCC + XNACK_MASK pairs on GFX9 APUs */
		uint32_t sgran;
		if (sgprs_tot > 104u)
			sgprs_tot = 104u;
		sgran = (sgprs_tot - 1u) / 8u;
		rsrc1 = UINT32_C(0x00A00000) | (UINT32_C(0xC0) << 12) | ((sgran & 0xFu) << 6) | (vgran & 0x3Fu);
		rsrc2 = UINT32_C(0x00000084); /* USER_SGPR_COUNT=2 | ENABLE_SGPR_WORKGROUP_ID_X */
		init_word = UINT32_C(0x00000005); /* COMPUTE_SHADER_EN | FORCE_START_AT_000 (wave64) */
	} else {
		uint32_t gran = vgprs > 0u ? (vgprs - 1u) / 8u : 0u;
		rsrc1 = UINT32_C(0xE0A00000) | (UINT32_C(0xC0) << 12) | (gran & 0x3Fu);
		rsrc2 = UINT32_C(0x00000084); /* USER_SGPR_COUNT=2 | ENABLE_SGPR_WORKGROUP_ID_X */
		init_word = UINT32_C(0x00008005); /* COMPUTE_SHADER_EN | FORCE_START_AT_000 | CS_W32_EN */
	}

	v2[0] = (uint32_t)((shader_va >> 8) & UINT64_C(0xFFFFFFFF));
	v2[1] = (uint32_t)((shader_va >> 40) & UINT64_C(0xFFFFFF));
	amd_ib_set_sh(ib, pos, 0x20Cu, 2u, v2);
	v2[0] = rsrc1;
	v2[1] = rsrc2;
	amd_ib_set_sh(ib, pos, 0x212u, 2u, v2);
	if (gfx_gen != 9u)
		amd_ib_set_sh(ib, pos, 0x228u, 1u, &v1);
	amd_ib_set_sh(ib, pos, 0x215u, 1u, &v1);
	amd_ib_set_sh(ib, pos, 0x218u, 1u, &v1);
	v3[0] = 0u;
	v3[1] = 0u;
	v3[2] = 0u;
	amd_ib_set_sh(ib, pos, 0x204u, 3u, v3);
	v3[0] = local_x;
	v3[1] = 1u;
	v3[2] = 1u;
	amd_ib_set_sh(ib, pos, 0x207u, 3u, v3);
	v2[0] = (uint32_t)(kernarg_va & UINT64_C(0xFFFFFFFF));
	v2[1] = (uint32_t)(kernarg_va >> 32);
	amd_ib_set_sh(ib, pos, 0x240u, 2u, v2);
	ib[(*pos)++] = amd_pm4_hdr(0x15u, 4u); /* PKT3_DISPATCH_DIRECT */
	ib[(*pos)++] = groups_x;
	ib[(*pos)++] = 1u;
	ib[(*pos)++] = 1u;
	ib[(*pos)++] = init_word;
	ib[(*pos)++] = amd_pm4_hdr(0x46u, 1u); /* PKT3_EVENT_WRITE: CS_PARTIAL_FLUSH */
	ib[(*pos)++] = UINT32_C(0x00000407);
}

static int amd_ib_submit_wait(struct amd_slot_dev *ad, uint32_t pos)
{
	uint32_t *ib = (uint32_t *)ad->ib.map;
	uint32_t align_dw = ad->ib_size_align >= 4u ? (ad->ib_size_align / 4u) : 8u;
	struct drm_amdgpu_cs_chunk_ib ib_chunk;
	struct drm_amdgpu_cs_chunk chunk;
	uint64_t chunk_ptrs[1];
	union drm_amdgpu_cs cs;
	union drm_amdgpu_wait_cs wcs;

	if (align_dw < 8u)
		align_dw = 8u;
	while ((pos % align_dw) != 0u)
		ib[pos++] = UINT32_C(0xFFFF1000); /* PKT3_NOP 1-dw filler */

	memset(&ib_chunk, 0, sizeof ib_chunk);
	ib_chunk.flags = AMDGPU_IB_FLAG_EMIT_MEM_SYNC;
	ib_chunk.va_start = ad->ib.va;
	ib_chunk.ib_bytes = pos * 4u;
	ib_chunk.ip_type = AMDGPU_HW_IP_COMPUTE;
	ib_chunk.ip_instance = 0;
	ib_chunk.ring = 0;

	memset(&chunk, 0, sizeof chunk);
	chunk.chunk_id = AMDGPU_CHUNK_ID_IB;
	chunk.length_dw = (uint32_t)(sizeof ib_chunk / 4u);
	chunk.chunk_data = (uint64_t)(uintptr_t)&ib_chunk;
	chunk_ptrs[0] = (uint64_t)(uintptr_t)&chunk;

	memset(&cs, 0, sizeof cs);
	cs.in.ctx_id = ad->ctx_id;
	cs.in.bo_list_handle = 0; /* all BOs are AMDGPU_GEM_CREATE_VM_ALWAYS_VALID */
	cs.in.num_chunks = 1u;
	cs.in.chunks = (uint64_t)(uintptr_t)chunk_ptrs;
	if (amd_ioctl_retry(ad->fd, DRM_IOCTL_AMDGPU_CS, &cs) < 0)
		return 0;

	memset(&wcs, 0, sizeof wcs);
	wcs.in.handle = cs.out.handle;
	/* amdgpu_gem_timeout() takes an absolute CLOCK_MONOTONIC timestamp in nanoseconds. */
	wcs.in.timeout = probe_now_ns() + UINT64_C(5000000000);
	wcs.in.ip_type = AMDGPU_HW_IP_COMPUTE;
	wcs.in.ip_instance = 0;
	wcs.in.ring = 0;
	wcs.in.ctx_id = ad->ctx_id;
	if (amd_ioctl_retry(ad->fd, DRM_IOCTL_AMDGPU_WAIT_CS, &wcs) < 0)
		return 0;
	return wcs.out.status == 0u ? 1 : 0;
}

static int amd_open_render_node(int node, struct drm_amdgpu_info_device *di_out,
                                struct drm_amdgpu_info_hw_ip *hip_out, struct drm_amdgpu_memory_info *mi_out,
                                uint32_t *gfx_gen_out)
{
	char path[64], drv[32];
	struct drm_version ver;
	struct drm_amdgpu_info info;
	uint32_t gfx_gen = 0u;
	int fd;

	if (!gpu_be_on(GPU_BE_AMDGPU) && !gpu_be_on(GPU_BE_AMDGPU_GFX9))
		return -1;
	snprintf(path, sizeof path, "/dev/dri/renderD%d", node);
	fd = open(path, O_RDWR | O_CLOEXEC);
	if (fd < 0)
		return -1;

	memset(&ver, 0, sizeof ver);
	memset(drv, 0, sizeof drv);
	ver.name_len = sizeof(drv) - 1u;
	ver.name = drv;
	if (amd_ioctl_retry(fd, DRM_IOCTL_VERSION, &ver) < 0 || strcmp(drv, "amdgpu") != 0) {
		close(fd);
		return -1;
	}

	memset(di_out, 0, sizeof *di_out);
	memset(&info, 0, sizeof info);
	info.return_pointer = (uint64_t)(uintptr_t)di_out;
	info.return_size = (uint32_t)sizeof *di_out;
	info.query = AMDGPU_INFO_DEV_INFO;
	if (amd_ioctl_retry(fd, DRM_IOCTL_AMDGPU_INFO, &info) < 0) {
		close(fd);
		return -1;
	}

	memset(hip_out, 0, sizeof *hip_out);
	memset(&info, 0, sizeof info);
	info.return_pointer = (uint64_t)(uintptr_t)hip_out;
	info.return_size = (uint32_t)sizeof *hip_out;
	info.query = AMDGPU_INFO_HW_IP_INFO;
	info.query_hw_ip.type = AMDGPU_HW_IP_COMPUTE;
	info.query_hw_ip.ip_instance = 0;
	if (amd_ioctl_retry(fd, DRM_IOCTL_AMDGPU_INFO, &info) < 0 || hip_out->available_rings == 0u) {
		close(fd);
		return -1;
	}
	/* Advertise GFX10.3 RDNA2 wave32 (Navi2x family 143 rev>=0x28 and APUs 144/146/149/151)
	 * and GFX9 Vega wave64 (AMDGPU_FAMILY_AI=141 and AMDGPU_FAMILY_RV=142 [LNXAMDGPU-UAPI]). */
	if (hip_out->hw_ip_version_major == 10u &&
	    (di_out->family == 144u || di_out->family == 146u || di_out->family == 149u ||
	     di_out->family == 151u || (di_out->family == 143u && di_out->external_rev >= 0x28u))) {
		gfx_gen = 10u;
	} else if (hip_out->hw_ip_version_major == 9u && (di_out->family == 141u || di_out->family == 142u)) {
		gfx_gen = 9u;
	} else {
		close(fd);
		return -1;
	}
	if (!gpu_be_on(gfx_gen == 9u ? GPU_BE_AMDGPU_GFX9 : GPU_BE_AMDGPU)) {
		close(fd);
		return -1;
	}
	if (gfx_gen_out)
		*gfx_gen_out = gfx_gen;

	memset(mi_out, 0, sizeof *mi_out);
	memset(&info, 0, sizeof info);
	info.return_pointer = (uint64_t)(uintptr_t)mi_out;
	info.return_size = (uint32_t)sizeof *mi_out;
	info.query = AMDGPU_INFO_MEMORY;
	(void)amd_ioctl_retry(fd, DRM_IOCTL_AMDGPU_INFO, &info);
	return fd;
}

static struct amd_slot_dev *amd_get_slot_dev_locked(uint32_t slot_index)
{
	struct amd_slot_dev *ad;
	struct drm_amdgpu_info_device di;
	struct drm_amdgpu_info_hw_ip hip;
	struct drm_amdgpu_memory_info mi;
	union drm_amdgpu_ctx ctx;
	uint32_t gfx_gen = 0u;
	int node, fd;
	uint64_t gtt_flags = AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED | AMDGPU_GEM_CREATE_COHERENT |
	                     AMDGPU_GEM_CREATE_VM_ALWAYS_VALID;
	uint32_t vm_rw = AMDGPU_VM_PAGE_READABLE | AMDGPU_VM_PAGE_WRITEABLE;
	uint32_t vm_rwx = vm_rw | AMDGPU_VM_PAGE_EXECUTABLE;

	if (slot_index >= CTIL_GPU_SLOTS_MAX)
		return NULL;
	ad = &g_amd_devs[slot_index];
	if (ad->ready)
		return ad;
	node = g_amd_slot_node[slot_index];
	if (node <= 0 || !gpu_fork_guard_locked())
		return NULL;

	fd = amd_open_render_node(node, &di, &hip, &mi, &gfx_gen);
	if (fd < 0)
		return NULL;

	memset(ad, 0, sizeof *ad);
	ad->fd = fd;
	ad->gfx_gen = gfx_gen;
	ad->ib_size_align = hip.ib_size_alignment ? hip.ib_size_alignment : 32u;
	ad->gpu_counter_freq = di.gpu_counter_freq ? di.gpu_counter_freq : 100000u;
	ad->va_align = di.virtual_address_alignment > 65536u ? di.virtual_address_alignment : 65536u;
	ad->va_next = amd_align_up(di.virtual_address_offset > UINT64_C(0x100000000) ? di.virtual_address_offset
	                                                                              : UINT64_C(0x100000000),
	                           ad->va_align);
	{
		uint64_t vram = mi.vram.total_heap_size;
		uint64_t vis = mi.cpu_accessible_vram.total_heap_size;
		int dgpu = (di.ids_flags & AMDGPU_IDS_FLAGS_FUSION) == 0;
		ad->vram_visible = (dgpu && vram > 0 && vis * 10u > vram * 9u) ? 1 : 0;
	}

	memset(&ctx, 0, sizeof ctx);
	ctx.in.op = AMDGPU_CTX_OP_ALLOC_CTX;
	ctx.in.priority = AMDGPU_CTX_PRIORITY_LOW;
	if (amd_ioctl_retry(fd, DRM_IOCTL_AMDGPU_CTX, &ctx) < 0) {
		memset(&ctx, 0, sizeof ctx);
		ctx.in.op = AMDGPU_CTX_OP_ALLOC_CTX;
		ctx.in.priority = AMDGPU_CTX_PRIORITY_NORMAL;
		if (amd_ioctl_retry(fd, DRM_IOCTL_AMDGPU_CTX, &ctx) < 0) {
			close(fd);
			ad->fd = -1;
			return NULL;
		}
	}
	ad->ctx_id = ctx.out.alloc.ctx_id;

	if (!amd_bo_alloc(ad, AMD_IB_BO_BYTES, AMDGPU_GEM_DOMAIN_GTT, gtt_flags, vm_rwx, 1, &ad->ib) ||
	    !amd_bo_alloc(ad, AMD_KERN_BO_BYTES, AMDGPU_GEM_DOMAIN_GTT, gtt_flags, vm_rwx, 1, &ad->kern) ||
	    !amd_bo_alloc(ad, AMD_KARG_BO_BYTES, AMDGPU_GEM_DOMAIN_GTT, gtt_flags, vm_rwx, 1, &ad->karg)) {
		ad->ready = 1;
		amd_slot_dev_destroy(ad);
		return NULL;
	}
	if (!g_amd_atexit_reg) {
		atexit(amd_atexit);
		g_amd_atexit_reg = 1;
	}

	/* Place the built-in copy kernel (wave64 on GFX9, wave32 on GFX10.3) at offset 0 (256-byte aligned). */
	if (gfx_gen == 9u)
		memcpy(ad->kern.map, amd_gfx9_copy, sizeof amd_gfx9_copy);
	else
		memcpy(ad->kern.map, amd_rdna2_copy, sizeof amd_rdna2_copy);
	ad->copy_va = ad->kern.va;
	ad->kern_top = 256u;
	ad->ready = 1;
	return ad;
}

static uint64_t amd_get_shader_va_locked(struct amd_slot_dev *ad, const uint32_t *words, uint32_t dwords)
{
	uint64_t h = amd_fnv1a_64(words, dwords);
	uint32_t i;
	uint64_t bytes = (uint64_t)dwords * 4u;
	uint64_t aligned = amd_align_up(bytes, 256u);

	for (i = 0; i < ad->nkcache; i++) {
		if (ad->kcache[i].hash == h && ad->kcache[i].dwords == dwords &&
		    memcmp(ad->kcache[i].words, words, (size_t)bytes) == 0)
			return ad->kcache[i].va;
	}
	if (ad->nkcache >= AMD_KERN_CACHE_CAP || ad->kern_top + aligned > ad->kern.size) {
		for (i = 0; i < ad->nkcache; i++)
			free(ad->kcache[i].words);
		ad->nkcache = 0;
		ad->kern_top = 256u; /* preserve copy_va at offset 0 */
		if (ad->kern_top + aligned > ad->kern.size)
			return 0;
	}
	{
		struct amd_kern_ent *ke = &ad->kcache[ad->nkcache];
		ke->words = (uint32_t *)malloc((size_t)bytes);
		if (!ke->words)
			return 0;
		memcpy(ke->words, words, (size_t)bytes);
		memcpy((uint8_t *)ad->kern.map + ad->kern_top, words, (size_t)bytes);
		ke->hash = h;
		ke->dwords = dwords;
		ke->va = ad->kern.va + ad->kern_top;
		ad->kern_top += aligned;
		ad->nkcache++;
		return ke->va;
	}
}

static int amd_ensure_ssbo_locked(struct amd_slot_dev *ad, uint32_t slot_index, uint64_t ssbo_needed,
                                  uint64_t rb_needed, int for_resident)
{
	uint64_t alloc_bytes = ssbo_needed;
	uint32_t vm_rw = AMDGPU_VM_PAGE_READABLE | AMDGPU_VM_PAGE_WRITEABLE;
	uint64_t gtt_flags = AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED | AMDGPU_GEM_CREATE_COHERENT |
	                     AMDGPU_GEM_CREATE_VM_ALWAYS_VALID;

	if (ad->ssbo.handle == 0 || ad->ssbo.size < ssbo_needed) {
		if (for_resident && alloc_bytes < CTIL_RO_MIN_SSBO_BYTES)
			alloc_bytes = CTIL_RO_MIN_SSBO_BYTES;
		if (ad->ssbo.size > 0 && alloc_bytes < ad->ssbo.size * 2u)
			alloc_bytes = ad->ssbo.size * 2u;
		amd_bo_free(ad, &ad->ssbo);
		ad->ssbo_in_vram = 0;
		if (ad->vram_visible &&
		    amd_bo_alloc(ad, alloc_bytes, AMDGPU_GEM_DOMAIN_VRAM,
		                 AMDGPU_GEM_CREATE_CPU_ACCESS_REQUIRED | AMDGPU_GEM_CREATE_VM_ALWAYS_VALID, vm_rw, 1,
		                 &ad->ssbo)) {
			ad->ssbo_in_vram = 1;
		} else if (!amd_bo_alloc(ad, alloc_bytes, AMDGPU_GEM_DOMAIN_GTT, gtt_flags, vm_rw, 1, &ad->ssbo)) {
			return 0;
		}
	}
	if (ad->ssbo_in_vram && rb_needed > 0 && (ad->rb_gtt.handle == 0 || ad->rb_gtt.size < rb_needed)) {
		uint64_t rb_alloc = rb_needed < 65536u ? 65536u : rb_needed;
		if (ad->rb_gtt.size > 0 && rb_alloc < ad->rb_gtt.size * 2u)
			rb_alloc = ad->rb_gtt.size * 2u;
		amd_bo_free(ad, &ad->rb_gtt);
		if (!amd_bo_alloc(ad, rb_alloc, AMDGPU_GEM_DOMAIN_GTT, gtt_flags, vm_rw, 1, &ad->rb_gtt))
			return 0;
	}
	if (slot_index < CTIL_GPU_SLOTS_MAX)
		g_ro_arenas[slot_index].ssbo_cap_bytes = ad->ssbo.size;
	return 1;
}

static uint32_t ctil_discover_amdgpu(struct ctil_gpu_slot *out, uint32_t base_index, uint32_t max_slots)
{
	uint32_t count = 0;
	int node;
	for (node = 128; node < 136 && count < max_slots && base_index + count < CTIL_GPU_SLOTS_MAX; node++) {
		struct drm_amdgpu_info_device di;
		struct drm_amdgpu_info_hw_ip hip;
		struct drm_amdgpu_memory_info mi;
		struct ctil_gpu_slot *sl;
		uint32_t rings, qcnt = 0, gfx_gen = 0u;
		int fd = amd_open_render_node(node, &di, &hip, &mi, &gfx_gen);
		if (fd < 0)
			continue;
		close(fd);
		sl = &out[count];
		memset(sl, 0, sizeof *sl);
		sl->index = base_index + count;
		sl->backend = (gfx_gen == 9u) ? "amdgpu_gfx9" : "amdgpu";
		sl->vendor_id = 0x1002u;
		sl->device_id = di.device_id;
		sl->driver_id = 0u;
		sl->driver_version = (hip.hw_ip_version_major << 16) | hip.hw_ip_version_minor;
		sl->tier = CTIL_GPU_TIER_RAW;
		sl->shadowed = 0u;
		sl->discrete = (di.ids_flags & AMDGPU_IDS_FLAGS_FUSION) ? 0u : 1u;
		sl->uma = sl->discrete ? 0u : 1u;
		sl->int64_ok = 1u;
		sl->ban_opsrem = 0u;
		for (rings = hip.available_rings; rings; rings >>= 1)
			qcnt += rings & 1u;
		sl->compute_queues = qcnt ? qcnt : 1u;
		sl->shared_mem_bytes = 65536u;
		sl->max_wg_invocations = 1024u;
		sl->subgroup_size = (gfx_gen == 9u) ? 64u : 32u;
		sl->wg_size = (gfx_gen == 9u) ? 64u : 32u;
		sl->vram_mib = mi.vram.total_heap_size >> 20;
		if (gfx_gen == 9u)
			snprintf(sl->name, sizeof sl->name, "AMD Vega GFX9 raw (renderD%d, 0x%04x)", node, di.device_id);
		else
			snprintf(sl->name, sizeof sl->name, "AMD RDNA2 GFX10.3 raw (renderD%d, 0x%04x)", node, di.device_id);
		g_amd_slot_node[sl->index] = node;
		count++;
	}
	return count;
}

static int amd_run_probe_once(struct amd_slot_dev *ad, uint64_t shader_va, uint64_t dst_va,
                              uint32_t groups_x, uint32_t iters, uint32_t n_items,
                              uint64_t *wall_ns_out, uint64_t *gpu_fs_out)
{
	uint32_t *ka = (uint32_t *)ad->karg.map;
	uint64_t *ts = (uint64_t *)((uint8_t *)ad->karg.map + 256u);
	uint32_t *ib = (uint32_t *)ad->ib.map;
	uint32_t wave = (ad->gfx_gen == 9u) ? 64u : 32u;
	uint32_t pos = 0;
	uint64_t t0, t1;

	ka[0] = (uint32_t)(dst_va & UINT64_C(0xFFFFFFFF));
	ka[1] = (uint32_t)(dst_va >> 32);
	ka[2] = iters;
	ka[3] = n_items;
	ts[0] = 0u;
	ts[1] = 0u;

	amd_ib_acquire_mem_gen(ib, &pos, ad->gfx_gen, 0);
	if (gpu_fs_out) {
		if (ad->gfx_gen == 9u)
			amd_ib_copy_ts(ib, &pos, ad->karg.va + 256u);
		else
			amd_ib_release_ts(ib, &pos, ad->karg.va + 256u);
	}
	amd_ib_dispatch(ib, &pos, ad->gfx_gen, shader_va, ad->karg.va, 5u, 16u, groups_x, wave);
	if (gpu_fs_out)
		amd_ib_release_ts(ib, &pos, ad->karg.va + 264u);
	amd_ib_acquire_mem_gen(ib, &pos, ad->gfx_gen, 1);

	t0 = probe_now_ns();
	if (!amd_ib_submit_wait(ad, pos))
		return 0;
	t1 = probe_now_ns();
	if (wall_ns_out)
		*wall_ns_out = t1 > t0 ? (t1 - t0) : 1u;
	if (gpu_fs_out) {
		uint64_t ticks = ts[1] > ts[0] ? (ts[1] - ts[0]) : 0u;
		uint64_t fs_per_tick = UINT64_C(1000000000000) / (uint64_t)(ad->gpu_counter_freq ? ad->gpu_counter_freq : 100000u);
		*gpu_fs_out = ticks ? sat_mul_u64(ticks, fs_per_tick) : 0u;
	}
	return 1;
}

static uint32_t ctil_probe_amdgpu(uint32_t slot_index, struct ctil_gpu_probe *out, uint32_t max_slots)
{
	uint32_t s, count = 0;
	for (s = 0; s < CTIL_GPU_SLOTS_MAX && count < max_slots; s++) {
		struct amd_slot_dev *ad;
		struct ctil_gpu_probe *pr;
		const uint32_t *probe_words;
		uint32_t probe_dw, wave, n_wgs, n_items, big_wgs;
		uint64_t shader_va;
		uint64_t samples[PROBE_RUNS], lsamples[PROBE_LAUNCH_RUNS];
		uint64_t launch_fs = 0, wg_fs = 0, op_fs = 0, lane_fs = 0, stage_mbps = 0, copy_mbps = 0;
		uint8_t used_ts_b = 0u, used_ts_d = 0u;
		uint32_t r, i;
		int proc_lk = -1, probe_ok = 1;

		if (g_amd_slot_node[s] <= 0)
			continue;
		if (slot_index != UINT32_MAX && s != slot_index)
			continue;
		ad = amd_get_slot_dev_locked(s);
		if (!ad)
			continue;
		wave = (ad->gfx_gen == 9u) ? 64u : 32u;
		n_wgs = 4096u / wave; /* 4096 lanes for verification */
		n_items = n_wgs * wave;
		big_wgs = 65536u / wave; /* 65536 lanes for throughput saturation */
		if (!amd_ensure_ssbo_locked(ad, s, (uint64_t)big_wgs * wave * 4u, (uint64_t)n_items * 4u, 0))
			continue;
		probe_words = (ad->gfx_gen == 9u) ? amd_gfx9_probe : amd_rdna2_probe;
		probe_dw = (uint32_t)((ad->gfx_gen == 9u) ? (sizeof amd_gfx9_probe / sizeof amd_gfx9_probe[0])
		                                          : (sizeof amd_rdna2_probe / sizeof amd_rdna2_probe[0]));
		shader_va = amd_get_shader_va_locked(ad, probe_words, probe_dw);
		if (shader_va == 0)
			continue;

		pr = &out[count];
		memset(pr, 0, sizeof *pr);
		pr->index = s;

		proc_lk = gpu_proc_lock_acquire();

		/* Correctness verification on 4096 lanes against probe_alu_ref_item(i, 64). */
		{
			uint32_t *verify_src;
			if (!amd_run_probe_once(ad, shader_va, ad->ssbo.va, n_wgs, PROBE_ALU_ITERS, n_items, NULL, NULL)) {
				probe_ok = 0;
			} else if (ad->ssbo_in_vram) {
				uint32_t *ka = (uint32_t *)ad->karg.map;
				uint32_t *ib = (uint32_t *)ad->ib.map;
				uint32_t pos = 0;
				ka[0] = (uint32_t)ad->ssbo.va;
				ka[1] = (uint32_t)(ad->ssbo.va >> 32);
				ka[2] = (uint32_t)ad->rb_gtt.va;
				ka[3] = (uint32_t)(ad->rb_gtt.va >> 32);
				ka[4] = n_items;
				amd_ib_acquire_mem_gen(ib, &pos, ad->gfx_gen, 0);
				amd_ib_dispatch(ib, &pos, ad->gfx_gen, ad->copy_va, ad->karg.va, 4u, 16u, n_wgs, wave);
				amd_ib_acquire_mem_gen(ib, &pos, ad->gfx_gen, 1);
				if (!amd_ib_submit_wait(ad, pos))
					probe_ok = 0;
				verify_src = (uint32_t *)ad->rb_gtt.map;
			} else {
				verify_src = (uint32_t *)ad->ssbo.map;
			}
			if (probe_ok) {
				for (i = 0; i < n_items; i++) {
					if (verify_src[i] != probe_alu_ref_item(i, PROBE_ALU_ITERS)) {
						probe_ok = 0;
						break;
					}
				}
			}
		}

		/* Warm up GPU clocks */
		for (r = 0; probe_ok && r < PROBE_WARM_DISPATCHES; r++) {
			if (!amd_run_probe_once(ad, shader_va, ad->ssbo.va, big_wgs, PROBE_ALU_ITERS, big_wgs * wave,
			                        NULL, NULL))
				probe_ok = 0;
		}

		/* Probe A: noop launch round-trip latency (min of PROBE_LAUNCH_RUNS medians of 5) */
		if (probe_ok) {
			uint64_t best_ns = UINT64_MAX;
			for (r = 0; probe_ok && r < PROBE_LAUNCH_RUNS; r++) {
				uint64_t sub[PROBE_RUNS];
				uint32_t k;
				for (k = 0; probe_ok && k < PROBE_RUNS; k++) {
					uint64_t wns = 0;
					if (!amd_run_probe_once(ad, shader_va, ad->ssbo.va, 1u, 0u, wave, &wns, NULL)) {
						probe_ok = 0;
						break;
					}
					sub[k] = wns;
				}
				if (probe_ok) {
					lsamples[r] = probe_median_u64(sub, PROBE_RUNS);
					if (lsamples[r] < best_ns)
						best_ns = lsamples[r];
				}
			}
			launch_fs = best_ns * UINT64_C(1000000);
		}

		/* Probe B: saturated throughput via EOP GPU clock timestamps, falling back to wall clock if 0 */
		if (probe_ok) {
			uint64_t gfs_lo[PROBE_RUNS], gfs_hi[PROBE_RUNS];
			uint64_t wns_lo[PROBE_RUNS], wns_hi[PROBE_RUNS];
			uint64_t med_lo, med_hi, wmed_lo, wmed_hi, delta_fs;
			const uint32_t it_lo = PROBE_ALU_ITERS, it_hi = PROBE_ALU_ITERS * 8u;
			for (r = 0; probe_ok && r < PROBE_RUNS; r++) {
				gfs_lo[r] = gfs_hi[r] = wns_lo[r] = wns_hi[r] = 0u;
				if (!amd_run_probe_once(ad, shader_va, ad->ssbo.va, big_wgs, it_lo, big_wgs * wave,
				                        &wns_lo[r], &gfs_lo[r]) ||
				    !amd_run_probe_once(ad, shader_va, ad->ssbo.va, big_wgs, it_hi, big_wgs * wave,
				                        &wns_hi[r], &gfs_hi[r])) {
					probe_ok = 0;
					break;
				}
			}
			if (probe_ok) {
				med_lo = probe_median_u64(gfs_lo, PROBE_RUNS);
				med_hi = probe_median_u64(gfs_hi, PROBE_RUNS);
				wmed_lo = probe_median_u64(wns_lo, PROBE_RUNS);
				wmed_hi = probe_median_u64(wns_hi, PROBE_RUNS);
				if (med_hi > med_lo) {
					delta_fs = med_hi - med_lo;
					used_ts_b = 1u;
				} else {
					uint64_t wdelta = wmed_hi > wmed_lo ? (wmed_hi - wmed_lo) : (wmed_hi ? wmed_hi : 1u);
					delta_fs = sat_mul_u64(wdelta, UINT64_C(1000000));
					used_ts_b = 0u;
				}
				{
					uint64_t total_ops = (uint64_t)big_wgs * (uint64_t)wave * (uint64_t)(it_hi - it_lo) * UINT64_C(4);
					op_fs = delta_fs / total_ops;
					if (op_fs == 0)
						op_fs = 1u;
					wg_fs = sat_mul_u64(op_fs, UINT64_C(64) * (uint64_t)PROBE_ALU_ITERS * UINT64_C(4));
				}
			}
		}

		/* Probe D: single-lane dependent chain latency (1 WG, PROBE_LANE_ITERS vs PROBE_ALU_ITERS) */
		if (probe_ok) {
			uint64_t gfs_s[PROBE_RUNS], gfs_l[PROBE_RUNS];
			uint64_t wns_s[PROBE_RUNS], wns_l[PROBE_RUNS];
			uint64_t med_s, med_l, wmed_s, wmed_l, df;
			for (r = 0; probe_ok && r < PROBE_RUNS; r++) {
				gfs_s[r] = gfs_l[r] = wns_s[r] = wns_l[r] = 0u;
				if (!amd_run_probe_once(ad, shader_va, ad->ssbo.va, 1u, PROBE_ALU_ITERS, wave,
				                        &wns_s[r], &gfs_s[r]) ||
				    !amd_run_probe_once(ad, shader_va, ad->ssbo.va, 1u, PROBE_LANE_ITERS, wave,
				                        &wns_l[r], &gfs_l[r])) {
					probe_ok = 0;
					break;
				}
			}
			if (probe_ok) {
				med_s = probe_median_u64(gfs_s, PROBE_RUNS);
				med_l = probe_median_u64(gfs_l, PROBE_RUNS);
				wmed_s = probe_median_u64(wns_s, PROBE_RUNS);
				wmed_l = probe_median_u64(wns_l, PROBE_RUNS);
				if (med_l > med_s) {
					df = med_l - med_s;
					used_ts_d = 1u;
				} else {
					uint64_t wdelta = wmed_l > wmed_s ? (wmed_l - wmed_s) : (wmed_l ? wmed_l : 1u);
					df = sat_mul_u64(wdelta, UINT64_C(1000000));
					used_ts_d = 0u;
				}
				lane_fs = df / ((uint64_t)(PROBE_LANE_ITERS - PROBE_ALU_ITERS) * UINT64_C(4));
				if (lane_fs == 0)
					lane_fs = op_fs;
			}
		}

		gpu_proc_lock_release(proc_lk);
		if (!probe_ok) {
			amd_slot_dev_destroy(ad);
			ro_arena_reset_locked(s, 0);
			continue;
		}

		/* Probe C: host -> SSBO write bandwidth (4 MiB or available SSBO size) */
		{
			size_t cbytes = ad->ssbo.size >= (4u << 20) ? (4u << 20) : (size_t)ad->ssbo.size;
			uint8_t *tmp = (uint8_t *)malloc(cbytes);
			if (tmp) {
				memset(tmp, 0x5A, cbytes);
				for (r = 0; r < PROBE_RUNS; r++) {
					uint64_t t0 = probe_now_ns();
					memcpy(ad->ssbo.map, tmp, cbytes);
					uint64_t t1 = probe_now_ns();
					samples[r] = t1 > t0 ? (t1 - t0) : 1u;
				}
				free(tmp);
				{
					uint64_t med_ns = probe_median_u64(samples, PROBE_RUNS);
					stage_mbps = med_ns ? ((uint64_t)cbytes * UINT64_C(1000)) / med_ns : UINT64_C(10000);
					copy_mbps = stage_mbps;
				}
			}
		}

		pr->ok = 1u;
		pr->used_timestamp = (uint8_t)(used_ts_b && used_ts_d);
		pr->launch_fs = launch_fs;
		pr->wg_fs = wg_fs;
		pr->op_fs = op_fs;
		pr->lane_fs = lane_fs;
		pr->copy_mbps = copy_mbps;
		pr->stage_mbps = stage_mbps;
		pr->cost_fs = launch_fs + sat_mul_u64(UINT64_C(64), wg_fs);
		pr->wg_size = wave;
		pr->warm_dispatches = PROBE_WARM_DISPATCHES;
		pr->launch_runs = PROBE_LAUNCH_RUNS;
		count++;
	}
	return count;
}

static int amd_exec_cached(uint32_t slot_index, const uint32_t *blob_words, uint32_t blob_word_count,
                           const uint32_t *u0_words, uint32_t u0_word_count,
                           uint32_t *buf_words, uint32_t buf_word_count, uint32_t readback_word_count,
                           uint32_t ssbo_min_words, const struct ctil_gpu_ro_upload *ro_uploads,
                           uint32_t nro_uploads, uint32_t groups_x)
{
	struct amd_slot_dev *ad;
	uint32_t vgprs, sgprs, wave, expect_magic, code_dwords, k, pos = 0;
	uint32_t rb_words = (readback_word_count > 0 && readback_word_count < buf_word_count)
	                        ? readback_word_count
	                        : buf_word_count;
	uint64_t buf_bytes = (uint64_t)buf_word_count * 4u;
	uint64_t rb_bytes = (uint64_t)rb_words * 4u;
	uint64_t ssbo_needed = buf_bytes;
	uint64_t shader_va;
	uint32_t *ka, *ib;
	uint64_t t0, t1;
	int ok = 0;

	if (!blob_words || blob_word_count < 3u ||
	    (blob_words[0] != AMD_BLOB_MAGIC && blob_words[0] != AMD_GFX9_BLOB_MAGIC) ||
	    !buf_words || buf_word_count == 0 || groups_x == 0 || nro_uploads > CTIL_RO_CACHE_MAX)
		return 0;
	vgprs = blob_words[1] & 0xFFFFu;
	sgprs = (blob_words[1] >> 16) & 0xFFFFu;
	code_dwords = blob_word_count - 2u;
	if (ssbo_min_words > 0 && (uint64_t)ssbo_min_words * 4u > ssbo_needed)
		ssbo_needed = (uint64_t)ssbo_min_words * 4u;
	for (k = 0; k < nro_uploads; k++) {
		uint64_t eb = (uint64_t)(ro_uploads[k].vram_word_off + ro_uploads[k].word_count) * 4u;
		if (eb > ssbo_needed)
			ssbo_needed = eb;
	}

	gpu_lock();
	ad = amd_get_slot_dev_locked(slot_index);
	if (!ad)
		goto out;
	expect_magic = (ad->gfx_gen == 9u) ? AMD_GFX9_BLOB_MAGIC : AMD_BLOB_MAGIC;
	if (blob_words[0] != expect_magic)
		goto out;
	wave = (ad->gfx_gen == 9u) ? 64u : 32u;
	if (!amd_ensure_ssbo_locked(ad, slot_index, ssbo_needed, rb_bytes, ssbo_min_words > 0 || nro_uploads > 0))
		goto out;
	shader_va = amd_get_shader_va_locked(ad, blob_words + 2u, code_dwords);
	if (shader_va == 0)
		goto out;

	/* Upload transient dynamic prefix + any dirty epoch-resident read-only pools. */
	memcpy(ad->ssbo.map, buf_words, (size_t)buf_bytes);
	for (k = 0; k < nro_uploads; k++)
		ro_pack_upload((uint32_t *)ad->ssbo.map + ro_uploads[k].vram_word_off, &ro_uploads[k]);

	/* Populate grvrdna kernarg block: bytes 0..63 = bindings 0..7 VAs, bytes 64..95 = params 0..7. */
	ka = (uint32_t *)ad->karg.map;
	memset(ka, 0, 128u);
	ka[0] = (uint32_t)(ad->ssbo.va & UINT64_C(0xFFFFFFFF));
	ka[1] = (uint32_t)(ad->ssbo.va >> 32);
	if (u0_words && u0_word_count > 0) {
		uint32_t np = u0_word_count < 8u ? u0_word_count : 8u;
		for (k = 0; k < np; k++)
			ka[16u + k] = u0_words[k];
	}

	ib = (uint32_t *)ad->ib.map;
	amd_ib_acquire_mem_gen(ib, &pos, ad->gfx_gen, 0);
	amd_ib_dispatch(ib, &pos, ad->gfx_gen, shader_va, ad->karg.va,
	                vgprs ? vgprs : 8u, sgprs ? sgprs : 32u, groups_x, wave);
	amd_ib_acquire_mem_gen(ib, &pos, ad->gfx_gen, 1);

	if (ad->ssbo_in_vram && rb_words > 0) {
		uint32_t *cka = ka + 32u; /* kernarg + 128 bytes */
		uint32_t copy_groups = (rb_words + wave - 1u) / wave;
		cka[0] = (uint32_t)(ad->ssbo.va & UINT64_C(0xFFFFFFFF));
		cka[1] = (uint32_t)(ad->ssbo.va >> 32);
		cka[2] = (uint32_t)(ad->rb_gtt.va & UINT64_C(0xFFFFFFFF));
		cka[3] = (uint32_t)(ad->rb_gtt.va >> 32);
		cka[4] = rb_words;
		amd_ib_dispatch(ib, &pos, ad->gfx_gen, ad->copy_va, ad->karg.va + 128u, 4u, 16u, copy_groups, wave);
		amd_ib_acquire_mem_gen(ib, &pos, ad->gfx_gen, 1);
	}

	{
		int proc_lk = gpu_proc_lock_acquire();
		int sub_ok;
		t0 = probe_now_ns();
		sub_ok = amd_ib_submit_wait(ad, pos);
		t1 = probe_now_ns();
		gpu_proc_lock_release(proc_lk);
		if (!sub_ok) {
			amd_slot_dev_destroy(ad);
			ro_arena_reset_locked(slot_index, 0);
			goto out;
		}
	}
	g_last_vk_exec_ns = t1 > t0 ? (t1 - t0) : 0u;

	memcpy(buf_words, ad->ssbo_in_vram ? ad->rb_gtt.map : ad->ssbo.map, (size_t)rb_bytes);
	ok = 1;

out:
	gpu_unlock();
	return ok;
}

struct amd_launch_handle {
	int executed;
};

static int amd_backend_upload(void **handle, const struct ctil_gpu_launch_req *req)
{
	struct amd_launch_handle *h;
	if (!handle || !req || !req->blob || !req->blob->code || req->blob->code_bytes < 12u)
		return 0;
	h = (struct amd_launch_handle *)calloc(1, sizeof *h);
	if (!h)
		return 0;
	*handle = h;
	return 1;
}

static int amd_backend_launch(void *handle, const struct ctil_gpu_launch_req *req)
{
	struct amd_launch_handle *h = (struct amd_launch_handle *)handle;
	if (!h || !req || !req->blob || !req->blob->code)
		return 0;
	if (!amd_exec_cached(req->slot_index, (const uint32_t *)req->blob->code, req->blob->code_bytes / 4u,
	                     req->u0_words, req->u0_word_count, req->buf_words, req->buf_word_count,
	                     req->readback_word_count, req->ssbo_min_words, req->ro_uploads, req->nro_uploads,
	                     req->groups_x))
		return 0;
	h->executed = 1;
	return 1;
}

static int amd_backend_readback(void *handle, struct ctil_gpu_launch_req *req)
{
	struct amd_launch_handle *h = (struct amd_launch_handle *)handle;
	(void)req;
	return h && h->executed ? 1 : 0;
}

static uint32_t amd_backend_counter(void *handle, const struct ctil_gpu_launch_req *req)
{
	(void)handle;
	return (req && req->buf_words && req->buf_word_count > 0) ? req->buf_words[0] : 0u;
}

static void amd_backend_finish(void *handle)
{
	free(handle);
}

static const struct ctil_gpu_backend_ops g_amdgpu_backend_ops = {
	"amdgpu",
	amd_backend_upload,
	amd_backend_launch,
	amd_backend_readback,
	amd_backend_counter,
	amd_backend_finish
};

static const struct ctil_gpu_backend_ops g_amdgpu_gfx9_backend_ops = {
	"amdgpu_gfx9",
	amd_backend_upload,
	amd_backend_launch,
	amd_backend_readback,
	amd_backend_counter,
	amd_backend_finish
};
#else
static uint32_t ctil_discover_amdgpu(struct ctil_gpu_slot *out, uint32_t base_index, uint32_t max_slots)
{
	(void)out;
	(void)base_index;
	(void)max_slots;
	return 0;
}
static uint32_t ctil_probe_amdgpu(uint32_t slot_index, struct ctil_gpu_probe *out, uint32_t max_slots)
{
	(void)slot_index;
	(void)out;
	(void)max_slots;
	return 0;
}
static void amd_global_shutdown_locked(void) {}
#ifdef GPU_FORKS
static void amd_devs_close_locked(void) {}
#endif
#endif

/* ---- Raw Windows NVIDIA D3DKMT compute backend (SM89 Ada NVC9C0, zero CUDA/Vulkan/DX12 deps) ---- */
#if defined(_WIN32) && !defined(CTIL_NO_GPU) && !defined(__XCC__) && !defined(__xspe_cc__)

#define NV_WINAPI __stdcall
#ifndef CTIL_NV_DLLIMPORT
#define CTIL_NV_DLLIMPORT __declspec(dllimport)
#endif

typedef void (*ctil_nv_dyn_fn)(void);
CTIL_NV_DLLIMPORT void *NV_WINAPI LoadLibraryA(const char *);
CTIL_NV_DLLIMPORT ctil_nv_dyn_fn NV_WINAPI GetProcAddress(void *, const char *);
CTIL_NV_DLLIMPORT void *NV_WINAPI VirtualAlloc(void *, size_t, uint32_t, uint32_t);
CTIL_NV_DLLIMPORT int NV_WINAPI VirtualFree(void *, size_t, uint32_t);
CTIL_NV_DLLIMPORT uint32_t NV_WINAPI GetCurrentProcessId(void);
CTIL_NV_DLLIMPORT void *NV_WINAPI CreateEventW(void *, int, int, const void *);
CTIL_NV_DLLIMPORT uint32_t NV_WINAPI WaitForSingleObject(void *, uint32_t);
CTIL_NV_DLLIMPORT int NV_WINAPI CloseHandle(void *);

#define NV_BLOB_MAGIC UINT32_C(0x534D3839) /* "SM89" */
#define NV_KERN_CACHE_CAP 64u
#define NV_RING_ENTRIES 1024u
#define NV_RING_BO_BYTES UINT32_C(0x20000)
#define NV_CMD_BO_BYTES UINT32_C(0x20000)
#define NV_KERN_BO_BYTES UINT32_C(0x20000)
#define NV_CB0_OFF UINT32_C(0x0000)
#define NV_QMD_OFF UINT32_C(0x0200)
#define NV_PB_OFF UINT32_C(0x0400)
#define NV_TS_OFF UINT32_C(0x0800)

struct nv_wddm_adapterinfo {
	uint32_t h_adapter;
	uint32_t luid_low;
	int32_t luid_high;
	uint32_t num_of_sources;
	uint32_t b_precise_present_preferred;
};

struct nv_wddm_enumadapters2 {
	uint32_t num_adapters;
	uint32_t pad0;
	struct nv_wddm_adapterinfo *p_adapters;
};

struct nv_wddm_closeadapter {
	uint32_t h_adapter;
};

struct nv_wddm_qai {
	uint32_t h_adapter;
	uint32_t type;
	uint64_t p_private_driver_data;
	uint32_t private_driver_data_size;
	uint32_t pad0;
};

struct nv_wddm_phys_ids {
	uint32_t physical_adapter_index;
	uint32_t vendor_id;
	uint32_t device_id;
	uint32_t sub_vendor_id;
	uint32_t sub_system_id;
	uint32_t revision_id;
	uint32_t bus_type;
};

struct nv_wddm_escape {
	uint32_t h_adapter;
	uint32_t h_device;
	uint32_t type;
	uint32_t flags;
	uint64_t p_private_driver_data;
	uint32_t private_driver_data_size;
	uint32_t h_context;
};

struct nv_wddm_createdev {
	uint64_t h_adapter;
	uint32_t flags;
	uint32_t h_device;
	uint64_t p_command_buffer;
	uint32_t command_buffer_size;
	uint32_t pad1;
	uint64_t p_allocation_list;
	uint32_t allocation_list_size;
	uint32_t pad2;
	uint64_t p_patch_location_list;
	uint32_t patch_location_list_size;
	uint32_t pad3;
};

struct nv_wddm_destroydev {
	uint32_t h_device;
};

struct nv_wddm_handle_arg {
	uint32_t handle;
};

struct nv_wddm_createctxvirt {
	uint32_t h_device;
	uint32_t node_ordinal;
	uint32_t engine_affinity;
	uint32_t flags;
	uint64_t p_private_driver_data;
	uint32_t private_driver_data_size;
	uint32_t client_hint;
	uint32_t h_context;
	uint32_t pad0;
};

struct nv_wddm_createhwq {
	uint32_t h_hw_context;
	uint32_t flags;
	uint32_t private_driver_data_size;
	uint32_t pad0;
	uint64_t p_private_driver_data;
	uint32_t h_hw_queue;
	uint32_t h_hw_queue_progress_fence;
	uint64_t fence_cpu_va;
	uint64_t fence_gpu_va;
};

struct nv_wddm_createpq {
	uint32_t h_device;
	uint32_t priority;
	uint32_t h_paging_queue;
	uint32_t h_sync_object;
	uint64_t fence_cpu_va;
	uint32_t physical_adapter_index;
	uint32_t pad0;
};

struct nv_wddm_createsync2 {
	uint32_t h_device;
	uint32_t pad0;
	uint32_t info_type;
	uint32_t info_flags;
	uint64_t initial_fence_value;
	uint64_t fence_cpu_va;
	uint64_t fence_gpu_va;
	uint32_t engine_affinity;
	uint32_t pad1;
	uint64_t reserved[5];
	uint32_t h_sync_object;
	uint32_t pad2;
};

struct nv_wddm_waitcpu {
	uint32_t h_device;
	uint32_t object_count;
	uint64_t object_handle_array;
	uint64_t fence_value_array;
	uint64_t h_async_event;
	uint32_t flags;
	uint32_t pad0;
};

struct nv_wddm_mapva {
	uint32_t h_paging_queue;
	uint32_t pad0;
	uint64_t base_address;
	uint64_t minimum_address;
	uint64_t maximum_address;
	uint32_t h_allocation;
	uint32_t pad1;
	uint64_t offset_in_pages;
	uint64_t size_in_pages;
	uint64_t protection;
	uint64_t driver_protection;
	uint32_t reserved0;
	uint32_t pad2;
	uint64_t reserved1;
	uint64_t virtual_address;
	uint64_t paging_fence_value;
};

struct nv_wddm_freeva {
	uint32_t h_adapter;
	uint32_t pad0;
	uint64_t base_address;
	uint64_t size;
};

struct nv_wddm_allocinfo2 {
	uint32_t h_allocation;
	uint32_t pad0;
	uint64_t p_system_mem;
	uint64_t p_private_driver_data;
	uint32_t private_driver_data_size;
	uint32_t vidpn_source_id;
	uint32_t flags;
	uint32_t pad1;
	uint64_t gpu_virtual_address;
	uint32_t priority;
	uint32_t pad2;
	uint64_t reserved[5];
};

struct nv_wddm_stdalloc {
	uint32_t type;
	uint32_t pad0;
	uint64_t existing_heap_size;
	uint32_t flags;
	uint32_t pad1;
};

struct nv_wddm_createalloc {
	uint32_t h_device;
	uint32_t h_resource;
	uint32_t h_global_share;
	uint32_t pad0;
	uint64_t p_private_runtime_data;
	uint32_t private_runtime_data_size;
	uint32_t pad1;
	uint64_t p_standard_allocation;
	uint32_t private_driver_data_size;
	uint32_t num_allocations;
	uint64_t p_allocation_info2;
	uint32_t flags;
	uint32_t pad2;
	uint64_t h_private_runtime_resource_handle;
};

struct nv_wddm_destroyalloc2 {
	uint32_t h_device;
	uint32_t h_resource;
	uint64_t p_allocation_list;
	uint32_t allocation_count;
	uint32_t flags;
};

struct nv_wddm_lock2 {
	uint32_t h_device;
	uint32_t h_allocation;
	uint32_t flags;
	uint32_t pad0;
	uint64_t p_data;
};

struct nv_wddm_unlock2 {
	uint32_t h_device;
	uint32_t h_allocation;
};

struct nv_wddm_makeresident {
	uint32_t h_paging_queue;
	uint32_t num_allocations;
	uint64_t allocation_list;
	uint64_t priority_list;
	uint32_t flags;
	uint32_t pad0;
	uint64_t paging_fence_value;
	uint64_t num_bytes_to_trim;
};

struct nv_wddm_evict {
	uint32_t h_device;
	uint32_t num_allocations;
	uint64_t allocation_list;
	uint32_t flags;
	uint32_t pad0;
	uint64_t num_bytes_to_trim;
};

struct nv_wddm_submithwq {
	uint32_t h_hw_queue;
	uint32_t pad0;
	uint64_t hw_queue_progress_fence_id;
	uint64_t command_buffer;
	uint32_t command_length;
	uint32_t private_driver_data_size;
	uint64_t p_private_driver_data;
	uint32_t num_primaries;
	uint32_t pad1;
	uint64_t written_primaries;
};

struct nv_kmt_api {
	int loaded;
	int failed;
	int32_t(NV_WINAPI *enum_adapters2)(struct nv_wddm_enumadapters2 *);
	int32_t(NV_WINAPI *close_adapter)(const struct nv_wddm_closeadapter *);
	int32_t(NV_WINAPI *query_adapter_info)(struct nv_wddm_qai *);
	int32_t(NV_WINAPI *escape)(const struct nv_wddm_escape *);
	int32_t(NV_WINAPI *create_device)(struct nv_wddm_createdev *);
	int32_t(NV_WINAPI *destroy_device)(const struct nv_wddm_destroydev *);
	int32_t(NV_WINAPI *create_paging_queue)(struct nv_wddm_createpq *);
	int32_t(NV_WINAPI *destroy_paging_queue)(const struct nv_wddm_handle_arg *);
	int32_t(NV_WINAPI *create_sync2)(struct nv_wddm_createsync2 *);
	int32_t(NV_WINAPI *destroy_sync)(const struct nv_wddm_handle_arg *);
	int32_t(NV_WINAPI *wait_cpu)(const struct nv_wddm_waitcpu *);
	int32_t(NV_WINAPI *create_alloc2)(struct nv_wddm_createalloc *);
	int32_t(NV_WINAPI *destroy_alloc2)(const struct nv_wddm_destroyalloc2 *);
	int32_t(NV_WINAPI *lock2)(struct nv_wddm_lock2 *);
	int32_t(NV_WINAPI *unlock2)(const struct nv_wddm_unlock2 *);
	int32_t(NV_WINAPI *map_gpu_va)(struct nv_wddm_mapva *);
	int32_t(NV_WINAPI *free_gpu_va)(const struct nv_wddm_freeva *);
	int32_t(NV_WINAPI *make_resident)(struct nv_wddm_makeresident *);
	int32_t(NV_WINAPI *evict)(struct nv_wddm_evict *);
	int32_t(NV_WINAPI *create_ctx_virt)(struct nv_wddm_createctxvirt *);
	int32_t(NV_WINAPI *destroy_ctx)(const struct nv_wddm_handle_arg *);
	int32_t(NV_WINAPI *create_hwq)(struct nv_wddm_createhwq *);
	int32_t(NV_WINAPI *destroy_hwq)(const struct nv_wddm_handle_arg *);
	int32_t(NV_WINAPI *submit_hwq)(const struct nv_wddm_submithwq *);
};

static struct nv_kmt_api g_nvk;

static int nv_kmt_load(void)
{
	void *gdi;
	if (!gpu_be_on(GPU_BE_NV))
		return 0;
	if (g_nvk.loaded)
		return 1;
	if (g_nvk.failed)
		return 0;
	gdi = LoadLibraryA("gdi32.dll");
	if (!gdi) {
		g_nvk.failed = 1;
		return 0;
	}
#define NV_SYM(field, sym)                                                                                              \
	do {                                                                                                           \
		ctil_nv_dyn_fn p_ = GetProcAddress(gdi, sym);                                                          \
		memcpy(&g_nvk.field, &p_, sizeof p_);                                                                  \
		if (!p_) {                                                                                             \
			g_nvk.failed = 1;                                                                              \
			return 0;                                                                                      \
		}                                                                                                      \
	} while (0)
	NV_SYM(enum_adapters2, "D3DKMTEnumAdapters2");
	NV_SYM(close_adapter, "D3DKMTCloseAdapter");
	NV_SYM(query_adapter_info, "D3DKMTQueryAdapterInfo");
	NV_SYM(escape, "D3DKMTEscape");
	NV_SYM(create_device, "D3DKMTCreateDevice");
	NV_SYM(destroy_device, "D3DKMTDestroyDevice");
	NV_SYM(create_paging_queue, "D3DKMTCreatePagingQueue");
	NV_SYM(destroy_paging_queue, "D3DKMTDestroyPagingQueue");
	NV_SYM(create_sync2, "D3DKMTCreateSynchronizationObject2");
	NV_SYM(destroy_sync, "D3DKMTDestroySynchronizationObject");
	NV_SYM(wait_cpu, "D3DKMTWaitForSynchronizationObjectFromCpu");
	NV_SYM(create_alloc2, "D3DKMTCreateAllocation2");
	NV_SYM(destroy_alloc2, "D3DKMTDestroyAllocation2");
	NV_SYM(lock2, "D3DKMTLock2");
	NV_SYM(unlock2, "D3DKMTUnlock2");
	NV_SYM(map_gpu_va, "D3DKMTMapGpuVirtualAddress");
	NV_SYM(free_gpu_va, "D3DKMTFreeGpuVirtualAddress");
	NV_SYM(make_resident, "D3DKMTMakeResident");
	NV_SYM(evict, "D3DKMTEvict");
	NV_SYM(create_ctx_virt, "D3DKMTCreateContextVirtual");
	NV_SYM(destroy_ctx, "D3DKMTDestroyContext");
	NV_SYM(create_hwq, "D3DKMTCreateHwQueue");
	NV_SYM(destroy_hwq, "D3DKMTDestroyHwQueue");
	NV_SYM(submit_hwq, "D3DKMTSubmitCommandToHwQueue");
#undef NV_SYM
	g_nvk.loaded = 1;
	return 1;
}

struct nv_bo {
	uint32_t handle;
	uint64_t size;
	uint64_t gpu_va;
	void *cpu_va;
	int locked;
	int sysmem;
	int resident;
};

struct nv_kern_ent {
	uint64_t hash;
	uint32_t dwords;
	uint32_t *words;
	uint64_t va;
};

struct nv_slot_dev {
	int ready;
	uint32_t h_adapter;
	uint32_t h_device;
	uint32_t h_paging_queue;
	uint32_t h_paging_sync;
	uint32_t h_fence;
	uint32_t h_context;
	uint32_t h_hw_queue;
	uint32_t h_hw_fence;
	uint64_t hw_fence_cpu_va;
	uint64_t hw_fence_gpu_va;
	uint64_t progress_id;
	uint32_t ring_put;
	struct nv_bo ring;
	struct nv_bo cmd;
	struct nv_bo kern;
	struct nv_bo ssbo;
	uint64_t kern_top;
	struct nv_kern_ent kcache[NV_KERN_CACHE_CAP];
	uint32_t nkcache;
};

static uint8_t g_nv_slot_set[CTIL_GPU_SLOTS_MAX];
static uint32_t g_nv_slot_luid_lo[CTIL_GPU_SLOTS_MAX];
static int32_t g_nv_slot_luid_hi[CTIL_GPU_SLOTS_MAX];
static struct nv_slot_dev g_nv_devs[CTIL_GPU_SLOTS_MAX];

/* SM89 compute ALU calibration probe generated via src/isel/grvnv.lisp:
 * binding 0 = uint32_t dst[], param 0 = iters, param 1 = n_items, wg_size = 64. */
static const uint32_t nv_sm89_probe[] = {
	UINT32_C(0x534D3839), 18u, UINT32_C(0x00067A02), UINT32_C(0x00000000), UINT32_C(0x00000F00), UINT32_C(0x000E1E00), UINT32_C(0x00077A02), UINT32_C(0x00000100),
	UINT32_C(0x00000F00), UINT32_C(0x000E1E00), UINT32_C(0x00087919), UINT32_C(0x00000000), UINT32_C(0x00002100), UINT32_C(0x000E1E00), UINT32_C(0x00097919), UINT32_C(0x00000000),
	UINT32_C(0x00002500), UINT32_C(0x000E1E00), UINT32_C(0x000A7A02), UINT32_C(0x00001000), UINT32_C(0x00000F00), UINT32_C(0x000E1E00), UINT32_C(0x000B7A02), UINT32_C(0x00001100),
	UINT32_C(0x00000F00), UINT32_C(0x000E1E00), UINT32_C(0x00047802), UINT32_C(0x00000006), UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x090C7219), UINT32_C(0x00000004),
	UINT32_C(0x000004FF), UINT32_C(0x001FCC00), UINT32_C(0x0C097210), UINT32_C(0x00000008), UINT32_C(0x07FFE0FF), UINT32_C(0x000FCC00), UINT32_C(0x00047802), UINT32_C(0x9E3779B9),
	UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x09087212), UINT32_C(0x00000004), UINT32_C(0x078E3CFF), UINT32_C(0x000FCC00), UINT32_C(0x0A00720C), UINT32_C(0x000000FF),
	UINT32_C(0x03F25070), UINT32_C(0x000FD000), UINT32_C(0x00007945), UINT32_C(0x00000150), UINT32_C(0x03800000), UINT32_C(0x000FCC00), UINT32_C(0x00007947), UINT32_C(0x00000130),
	UINT32_C(0x04800000), UINT32_C(0x000FDE00), UINT32_C(0x000E7202), UINT32_C(0x00000008), UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x000D7802), UINT32_C(0x00000000),
	UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x00017945), UINT32_C(0x000000D0), UINT32_C(0x03800000), UINT32_C(0x000FCC00), UINT32_C(0x00047802), UINT32_C(0x0019660D),
	UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x0E0F7224), UINT32_C(0x00000004), UINT32_C(0x078E00FF), UINT32_C(0x000FCC00), UINT32_C(0x00047802), UINT32_C(0x3C6EF35F),
	UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x0F107210), UINT32_C(0x00000004), UINT32_C(0x07FFE0FF), UINT32_C(0x000FCC00), UINT32_C(0x00047802), UINT32_C(0x00000010),
	UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x100F7219), UINT32_C(0x00000004), UINT32_C(0x000016FF), UINT32_C(0x000FCC00), UINT32_C(0x10117212), UINT32_C(0x0000000F),
	UINT32_C(0x078E3CFF), UINT32_C(0x000FCC00), UINT32_C(0x00047802), UINT32_C(0x00000001), UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x0D0F7210), UINT32_C(0x00000004),
	UINT32_C(0x07FFE0FF), UINT32_C(0x000FCC00), UINT32_C(0x0F00720C), UINT32_C(0x0000000A), UINT32_C(0x03F21070), UINT32_C(0x000FD000), UINT32_C(0x000E7202), UINT32_C(0x00000011),
	UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x000D7202), UINT32_C(0x0000000F), UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x00007947), UINT32_C(0xFFFFFF30),
	UINT32_C(0x0083FFFF), UINT32_C(0x000FDE00), UINT32_C(0x00017941), UINT32_C(0x00000000), UINT32_C(0x03800000), UINT32_C(0x000FDE00), UINT32_C(0x000C7202), UINT32_C(0x0000000E),
	UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x00007947), UINT32_C(0x00000010), UINT32_C(0x03800000), UINT32_C(0x000FCC00), UINT32_C(0x000C7202), UINT32_C(0x00000008),
	UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x00007941), UINT32_C(0x00000000), UINT32_C(0x03800000), UINT32_C(0x000FDE00), UINT32_C(0x0900720C), UINT32_C(0x0000000B),
	UINT32_C(0x03F21070), UINT32_C(0x000FD000), UINT32_C(0x00007945), UINT32_C(0x00000070), UINT32_C(0x03800000), UINT32_C(0x000FCC00), UINT32_C(0x00007947), UINT32_C(0x00000060),
	UINT32_C(0x04800000), UINT32_C(0x000FDE00), UINT32_C(0x00047802), UINT32_C(0x00000002), UINT32_C(0x00000F00), UINT32_C(0x000FCC00), UINT32_C(0x09087219), UINT32_C(0x00000004),
	UINT32_C(0x000004FF), UINT32_C(0x000FCC00), UINT32_C(0x06007210), UINT32_C(0x00000008), UINT32_C(0x07F1E0FF), UINT32_C(0x000FC800), UINT32_C(0x07017210), UINT32_C(0x000000FF),
	UINT32_C(0x07FE04FF), UINT32_C(0x000FCC00), UINT32_C(0x00007986), UINT32_C(0x0000000C), UINT32_C(0x0C11493F), UINT32_C(0x0001DE00), UINT32_C(0x00007947), UINT32_C(0x00000000),
	UINT32_C(0x03800000), UINT32_C(0x000FCC00), UINT32_C(0x00007941), UINT32_C(0x00000000), UINT32_C(0x03800000), UINT32_C(0x000FDE00), UINT32_C(0x0000794D), UINT32_C(0x00000000),
	UINT32_C(0x03800000), UINT32_C(0x000FDE00)
};

static uint64_t nv_align_up(uint64_t v, uint64_t a)
{
	return a <= 1u ? v : ((v + a - 1u) / a) * a;
}

static uint64_t nv_fnv1a_64(const uint32_t *w, uint32_t n)
{
	uint64_t h = UINT64_C(14695981039346656037);
	uint32_t i;
	for (i = 0; i < n; i++)
		h = (h ^ (uint64_t)w[i]) * UINT64_C(1099511628211);
	return h;
}

static uint32_t nv_pb_hdr(uint32_t mode, uint32_t method, uint32_t subch, uint32_t count)
{
	return (mode << 29) | (count << 16) | (subch << 13) | (method >> 2);
}

static uint64_t nv_gpfifo_turing(uint64_t addr, uint32_t bytes)
{
	uint32_t lo = (uint32_t)addr & UINT32_C(0xFFFFFFFC);
	uint32_t hi = (uint32_t)((addr >> 32) & UINT64_C(0xFF)) | ((bytes >> 2) << 10);
	return (uint64_t)lo | ((uint64_t)hi << 32);
}

static void nv_bits_set(uint32_t *words, uint32_t lo_bit, uint32_t hi_bit, uint64_t val)
{
	uint32_t b;
	for (b = lo_bit; b <= hi_bit; b++, val >>= 1) {
		uint32_t wi = b >> 5;
		uint32_t mask = UINT32_C(1) << (b & 31u);
		if (val & 1u)
			words[wi] |= mask;
		else
			words[wi] &= ~mask;
	}
}

static int nv_wait_sync_cpu(uint32_t h_device, uint32_t h_sync, uint64_t val, uint32_t timeout_ms)
{
	struct nv_wddm_waitcpu wc;
	void *ev;
	int32_t st;
	uint32_t wr;
	if (!h_device || !h_sync)
		return 0;
	ev = CreateEventW(NULL, 0, 0, NULL);
	if (!ev)
		return 0;
	memset(&wc, 0, sizeof wc);
	wc.h_device = h_device;
	wc.object_count = 1u;
	wc.object_handle_array = (uint64_t)(uintptr_t)&h_sync;
	wc.fence_value_array = (uint64_t)(uintptr_t)&val;
	wc.h_async_event = (uint64_t)(uintptr_t)ev;
	st = g_nvk.wait_cpu(&wc);
	if (st != 0) {
		CloseHandle(ev);
		return 0;
	}
	wr = WaitForSingleObject(ev, timeout_ms);
	CloseHandle(ev);
	return wr == 0u ? 1 : 0;
}

static void nv_bo_free(struct nv_slot_dev *nd, struct nv_bo *bo)
{
	if (!nd || !bo)
		return;
	if (bo->resident && nd->h_device && bo->handle) {
		struct nv_wddm_evict ev;
		memset(&ev, 0, sizeof ev);
		ev.h_device = nd->h_device;
		ev.num_allocations = 1u;
		ev.allocation_list = (uint64_t)(uintptr_t)&bo->handle;
		(void)g_nvk.evict(&ev);
	}
	if (bo->gpu_va && nd->h_adapter) {
		struct nv_wddm_freeva fva;
		memset(&fva, 0, sizeof fva);
		fva.h_adapter = nd->h_adapter;
		fva.base_address = bo->gpu_va;
		fva.size = bo->size;
		(void)g_nvk.free_gpu_va(&fva);
	}
	if (bo->locked && nd->h_device && bo->handle) {
		struct nv_wddm_unlock2 ul;
		ul.h_device = nd->h_device;
		ul.h_allocation = bo->handle;
		(void)g_nvk.unlock2(&ul);
	}
	if (nd->h_device && bo->handle) {
		struct nv_wddm_destroyalloc2 da;
		memset(&da, 0, sizeof da);
		da.h_device = nd->h_device;
		da.p_allocation_list = (uint64_t)(uintptr_t)&bo->handle;
		da.allocation_count = 1u;
		(void)g_nvk.destroy_alloc2(&da);
	}
	if (bo->sysmem && bo->cpu_va)
		VirtualFree(bo->cpu_va, 0, 0x8000u);
	memset(bo, 0, sizeof *bo);
}

static int nv_bo_finish_map(struct nv_slot_dev *nd, struct nv_bo *bo, uint32_t pages)
{
	struct nv_wddm_mapva mva;
	struct nv_wddm_makeresident mr;
	int32_t st;
	memset(&mva, 0, sizeof mva);
	mva.h_paging_queue = nd->h_paging_queue;
	mva.h_allocation = bo->handle;
	mva.size_in_pages = pages;
	mva.protection = 1u; /* D3DDDI_ALLOCATION_PROTECTION_WRITE */
	st = g_nvk.map_gpu_va(&mva);
	if (st != 0 && st != 0x00000103)
		return 0;
	bo->gpu_va = mva.virtual_address;
	if (!bo->gpu_va)
		return 0;
	if (mva.paging_fence_value > 0 && nd->h_paging_sync) {
		if (!nv_wait_sync_cpu(nd->h_device, nd->h_paging_sync, mva.paging_fence_value, 2000u))
			return 0;
	}
	memset(&mr, 0, sizeof mr);
	mr.h_paging_queue = nd->h_paging_queue;
	mr.num_allocations = 1u;
	mr.allocation_list = (uint64_t)(uintptr_t)&bo->handle;
	st = g_nvk.make_resident(&mr);
	if (st != 0 && st != 0x00000103)
		return 0;
	bo->resident = 1;
	if (mr.paging_fence_value > 0 && nd->h_paging_sync) {
		if (!nv_wait_sync_cpu(nd->h_device, nd->h_paging_sync, mr.paging_fence_value, 2000u))
			return 0;
	}
	return 1;
}

static int nv_bo_alloc(struct nv_slot_dev *nd, uint64_t size_bytes, int prefer_sysmem, struct nv_bo *out)
{
	uint64_t asize = nv_align_up(size_bytes ? size_bytes : 4096u, 4096u);
	uint32_t pages = (uint32_t)(asize >> 12);
	uint8_t pdd[0x24A];
	memset(out, 0, sizeof *out);
	if (pages == 0)
		return 0;
	if (prefer_sysmem) {
		void *mem = VirtualAlloc(NULL, (size_t)asize, 0x3000u, 0x04u);
		if (mem) {
			struct nv_wddm_stdalloc sa;
			struct nv_wddm_allocinfo2 ai;
			struct nv_wddm_createalloc ca;
			memset(&sa, 0, sizeof sa);
			memset(&ai, 0, sizeof ai);
			memset(&ca, 0, sizeof ca);
			sa.type = 1u; /* EXISTINGHEAP */
			sa.existing_heap_size = asize;
			ai.p_system_mem = (uint64_t)(uintptr_t)mem;
			ca.h_device = nd->h_device;
			ca.p_standard_allocation = (uint64_t)(uintptr_t)&sa;
			ca.num_allocations = 1u;
			ca.p_allocation_info2 = (uint64_t)(uintptr_t)&ai;
			ca.flags = 0x00010020u; /* StandardAllocation | ExistingSysMem */
			if (g_nvk.create_alloc2(&ca) == 0 && ai.h_allocation) {
				out->handle = ai.h_allocation;
				out->size = asize;
				out->cpu_va = mem;
				out->sysmem = 1;
				if (nv_bo_finish_map(nd, out, pages))
					return 1;
			} else {
				VirtualFree(mem, 0, 0x8000u);
			}
			nv_bo_free(nd, out);
		}
	}
	/* NVDX 0x24A descriptor fallback / command allocations (>= 0x20000 for 128 KiB alignment) */
	{
		struct nv_wddm_allocinfo2 ai;
		struct nv_wddm_createalloc ca;
		struct nv_wddm_lock2 lk;
		if (asize < UINT64_C(0x20000)) {
			asize = UINT64_C(0x20000);
			pages = 32u;
		}
		memset(pdd, 0, sizeof pdd);
		*(uint32_t *)(pdd + 0x000) = UINT32_C(0x4E564441);
		*(uint32_t *)(pdd + 0x004) = UINT32_C(0x00010004);
		*(uint32_t *)(pdd + 0x008) = UINT32_C(0x0000024A);
		*(uint32_t *)(pdd + 0x00C) = UINT32_C(0x4E564458);
		*(uint32_t *)(pdd + 0x014) = UINT32_C(0x00000100);
		*(uint32_t *)(pdd + 0x020) = (uint32_t)asize;
		*(uint32_t *)(pdd + 0x070) = UINT32_C(0x00020000);
		*(uint32_t *)(pdd + 0x074) = UINT32_C(0x00020000);
		*(uint32_t *)(pdd + 0x078) = UINT32_C(0x00020000);
		*(uint32_t *)(pdd + 0x08C) = UINT32_C(0x00007810);
		*(uint32_t *)(pdd + 0x090) = UINT32_C(0x00010000);
		*(uint32_t *)(pdd + 0x110) = 1u;
		*(uint32_t *)(pdd + 0x114) = 1u;
		*(uint32_t *)(pdd + 0x120) = UINT32_C(0x00080000);
		*(uint32_t *)(pdd + 0x1AC) = UINT32_C(0xFFFF0000);
		*(uint32_t *)(pdd + 0x1B0) = UINT32_C(0x0000FFFF);
		*(uint32_t *)(pdd + 0x1CC) = 1u;
		memset(&ai, 0, sizeof ai);
		memset(&ca, 0, sizeof ca);
		ai.p_private_driver_data = (uint64_t)(uintptr_t)pdd;
		ai.private_driver_data_size = (uint32_t)sizeof pdd;
		ca.h_device = nd->h_device;
		ca.num_allocations = 1u;
		ca.p_allocation_info2 = (uint64_t)(uintptr_t)&ai;
		ca.flags = 0x00004000u; /* ZEROED */
		if (g_nvk.create_alloc2(&ca) != 0 || !ai.h_allocation)
			return 0;
		out->handle = ai.h_allocation;
		out->size = asize;
		memset(&lk, 0, sizeof lk);
		lk.h_device = nd->h_device;
		lk.h_allocation = ai.h_allocation;
		if (g_nvk.lock2(&lk) != 0 || !lk.p_data) {
			nv_bo_free(nd, out);
			return 0;
		}
		out->cpu_va = (void *)(uintptr_t)lk.p_data;
		out->locked = 1;
		if (!nv_bo_finish_map(nd, out, pages)) {
			nv_bo_free(nd, out);
			return 0;
		}
		return 1;
	}
}

static void nv_slot_dev_destroy(struct nv_slot_dev *nd)
{
	uint32_t i;
	if (!nd)
		return;
	for (i = 0; i < nd->nkcache; i++)
		free(nd->kcache[i].words);
	if (nd->h_hw_queue && g_nvk.destroy_hwq) {
		struct nv_wddm_handle_arg ha = {nd->h_hw_queue};
		(void)g_nvk.destroy_hwq(&ha);
	}
	if (nd->h_context && g_nvk.destroy_ctx) {
		struct nv_wddm_handle_arg ha = {nd->h_context};
		(void)g_nvk.destroy_ctx(&ha);
	}
	nv_bo_free(nd, &nd->ssbo);
	nv_bo_free(nd, &nd->kern);
	nv_bo_free(nd, &nd->cmd);
	nv_bo_free(nd, &nd->ring);
	if (nd->h_fence && g_nvk.destroy_sync) {
		struct nv_wddm_handle_arg ha = {nd->h_fence};
		(void)g_nvk.destroy_sync(&ha);
	}
	if (nd->h_paging_queue && g_nvk.destroy_paging_queue) {
		struct nv_wddm_handle_arg ha = {nd->h_paging_queue};
		(void)g_nvk.destroy_paging_queue(&ha);
	}
	if (nd->h_device && g_nvk.destroy_device) {
		struct nv_wddm_destroydev dd = {nd->h_device};
		(void)g_nvk.destroy_device(&dd);
	}
	if (nd->h_adapter && g_nvk.close_adapter) {
		struct nv_wddm_closeadapter ca = {nd->h_adapter};
		(void)g_nvk.close_adapter(&ca);
	}
	memset(nd, 0, sizeof *nd);
}

static void nv_global_shutdown_locked(void)
{
	uint32_t i;
	for (i = 0; i < CTIL_GPU_SLOTS_MAX; i++) {
		nv_slot_dev_destroy(&g_nv_devs[i]);
		g_nv_slot_set[i] = 0u;
	}
}

static int g_nv_atexit_reg = 0;

static void nv_atexit(void)
{
	gpu_lock();
	nv_global_shutdown_locked();
	gpu_unlock();
}

static int nv_query_umdriver(uint32_t h_adapter, uint32_t *arch_out, uint32_t *drv_out)
{
	uint32_t sizes[2] = {UINT32_C(0xCDF8), UINT32_C(0xC115)};
	uint32_t s;
	uint8_t *buf = (uint8_t *)calloc(1, sizes[0]);
	if (!buf)
		return 0;
	for (s = 0; s < 2; s++) {
		uint32_t sz = sizes[s];
		struct nv_wddm_qai q;
		memset(buf, 0, sz);
		*(uint32_t *)(buf + 0) = UINT32_C(0x4E564441);
		*(uint32_t *)(buf + 4) = UINT32_C(0x00010004);
		*(uint32_t *)(buf + 8) = sz;
		*(uint32_t *)(buf + 12) = UINT32_C(0x4E562A2A);
		memset(&q, 0, sizeof q);
		q.h_adapter = h_adapter;
		q.type = 0u; /* KMTQAITYPE_UMDRIVERPRIVATE */
		q.p_private_driver_data = (uint64_t)(uintptr_t)buf;
		q.private_driver_data_size = sz;
		if (g_nvk.query_adapter_info(&q) == 0) {
			if (arch_out)
				*arch_out = *(uint32_t *)(buf + 0x00ECu);
			if (drv_out)
				*drv_out = (sz >= UINT32_C(0xBCC4)) ? *(uint32_t *)(buf + 0xBCC0u) : 0u;
			free(buf);
			return 1;
		}
	}
	free(buf);
	return 0;
}

static uint32_t nv_query_vram_kb(uint32_t h_adapter)
{
	uint8_t buf[0x30u + 36u];
	struct nv_wddm_escape esc;
	memset(buf, 0, sizeof buf);
	*(uint32_t *)(buf + 0x00) = UINT32_C(0x4E564441);
	*(uint32_t *)(buf + 0x04) = UINT32_C(0x00010002);
	*(uint32_t *)(buf + 0x08) = (uint32_t)sizeof buf;
	*(uint32_t *)(buf + 0x0C) = UINT32_C(0x4E564B4D); /* NVKM */
	*(uint32_t *)(buf + 0x10) = UINT32_C(0x01000012); /* GET_VRAM_MEMORY_INFO */
	memset(&esc, 0, sizeof esc);
	esc.h_adapter = h_adapter;
	esc.p_private_driver_data = (uint64_t)(uintptr_t)buf;
	esc.private_driver_data_size = (uint32_t)sizeof buf;
	if (g_nvk.escape(&esc) != 0)
		return 0u;
	return *(uint32_t *)(buf + 0x30u);
}

static uint32_t nv_open_adapter_by_luid(uint32_t luid_lo, int32_t luid_hi)
{
	struct nv_wddm_adapterinfo ad[64];
	struct nv_wddm_enumadapters2 req;
	uint32_t chosen = 0u, i;
	memset(ad, 0, sizeof ad);
	memset(&req, 0, sizeof req);
	req.num_adapters = 64u;
	req.p_adapters = ad;
	if (g_nvk.enum_adapters2(&req) != 0)
		return 0u;
	if (req.num_adapters > 64u)
		req.num_adapters = 64u;
	for (i = 0; i < req.num_adapters; i++) {
		uint32_t h = ad[i].h_adapter;
		if (!h)
			continue;
		if (!chosen && ad[i].luid_low == luid_lo && ad[i].luid_high == luid_hi) {
			chosen = h;
		} else {
			struct nv_wddm_closeadapter ca = {h};
			(void)g_nvk.close_adapter(&ca);
		}
	}
	return chosen;
}

static struct nv_slot_dev *nv_get_slot_dev_locked(uint32_t slot_index)
{
	struct nv_slot_dev *nd;
	uint32_t h_ad, k;
	struct nv_wddm_createdev cd;
	struct nv_wddm_createpq pq;
	struct nv_wddm_createsync2 cs;
	struct nv_wddm_createctxvirt cv;
	struct nv_wddm_createhwq hq;
	uint8_t *ctx_pdd;
	uint8_t hq_pdd[0xB4];

	if (slot_index >= CTIL_GPU_SLOTS_MAX || !g_nv_slot_set[slot_index])
		return NULL;
	nd = &g_nv_devs[slot_index];
	if (nd->ready)
		return nd;
	if (!nv_kmt_load())
		return NULL;
	h_ad = nv_open_adapter_by_luid(g_nv_slot_luid_lo[slot_index], g_nv_slot_luid_hi[slot_index]);
	if (!h_ad)
		return NULL;
	memset(nd, 0, sizeof *nd);
	nd->h_adapter = h_ad;
	memset(&cd, 0, sizeof cd);
	cd.h_adapter = (uint64_t)h_ad;
	if (g_nvk.create_device(&cd) != 0 || !cd.h_device)
		goto fail;
	nd->h_device = cd.h_device;

	memset(&pq, 0, sizeof pq);
	pq.h_device = nd->h_device;
	if (g_nvk.create_paging_queue(&pq) != 0 || !pq.h_paging_queue)
		goto fail;
	nd->h_paging_queue = pq.h_paging_queue;
	nd->h_paging_sync = pq.h_sync_object;

	memset(&cs, 0, sizeof cs);
	cs.h_device = nd->h_device;
	cs.info_type = 5u; /* MONITORED_FENCE */
	cs.engine_affinity = 1u;
	if (g_nvk.create_sync2(&cs) != 0 || !cs.h_sync_object)
		goto fail;
	nd->h_fence = cs.h_sync_object;

	if (!nv_bo_alloc(nd, NV_RING_BO_BYTES, 0, &nd->ring) ||
	    !nv_bo_alloc(nd, NV_CMD_BO_BYTES, 0, &nd->cmd) ||
	    !nv_bo_alloc(nd, NV_KERN_BO_BYTES, 0, &nd->kern))
		goto fail;

	ctx_pdd = (uint8_t *)calloc(1, 0x0C84u);
	if (!ctx_pdd)
		goto fail;
	*(uint32_t *)(ctx_pdd + 0x000) = UINT32_C(0x4E564441);
	*(uint32_t *)(ctx_pdd + 0x004) = UINT32_C(0x00010000);
	*(uint32_t *)(ctx_pdd + 0x008) = UINT32_C(0x00000C84);
	*(uint32_t *)(ctx_pdd + 0x00C) = UINT32_C(0x4E562A2A);
	*(uint32_t *)(ctx_pdd + 0x010) = 5u;
	*(uint32_t *)(ctx_pdd + 0x018) = 3u;
	*(uint32_t *)(ctx_pdd + 0x01C) = 0x0Cu;
	*(uint32_t *)(ctx_pdd + 0xC40) = GetCurrentProcessId();
	for (k = 0; k < 6u; k++)
		*(uint32_t *)(ctx_pdd + 0xC48u + k * 4u) = UINT32_C(0xFFFFFFFF);
	*(uint32_t *)(ctx_pdd + 0xC74) = 1u;
	memset(&cv, 0, sizeof cv);
	cv.h_device = nd->h_device;
	cv.engine_affinity = 1u;
	cv.flags = 0x04u | 0x10u; /* DISABLE_GPU_TIMEOUT | HW_QUEUE_SUPPORTED */
	cv.p_private_driver_data = (uint64_t)(uintptr_t)ctx_pdd;
	cv.private_driver_data_size = 0x0C84u;
	cv.client_hint = 5u; /* D3DKMT_CLIENTHINT_CUDA */
	if (g_nvk.create_ctx_virt(&cv) != 0 || !cv.h_context) {
		free(ctx_pdd);
		goto fail;
	}
	free(ctx_pdd);
	nd->h_context = cv.h_context;

	memset(hq_pdd, 0, sizeof hq_pdd);
	*(uint32_t *)(hq_pdd + 0x00) = UINT32_C(0x4E564441);
	*(uint32_t *)(hq_pdd + 0x04) = UINT32_C(0x00010000);
	*(uint32_t *)(hq_pdd + 0x08) = UINT32_C(0x000000B4);
	*(uint32_t *)(hq_pdd + 0x0C) = UINT32_C(0x4E562A2A);
	*(uint32_t *)(hq_pdd + 0x10) = UINT32_C(0x00000A00);
	*(uint64_t *)(hq_pdd + 0x18) = nd->ring.gpu_va;
	*(uint32_t *)(hq_pdd + 0x20) = NV_RING_ENTRIES * 8u;
	*(uint32_t *)(hq_pdd + 0x24) = nd->ring.handle;
	memset(&hq, 0, sizeof hq);
	hq.h_hw_context = nd->h_context;
	hq.flags = 1u;
	hq.private_driver_data_size = (uint32_t)sizeof hq_pdd;
	hq.p_private_driver_data = (uint64_t)(uintptr_t)hq_pdd;
	if (g_nvk.create_hwq(&hq) != 0 || !hq.h_hw_queue)
		goto fail;
	nd->h_hw_queue = hq.h_hw_queue;
	nd->h_hw_fence = hq.h_hw_queue_progress_fence;
	nd->hw_fence_cpu_va = hq.fence_cpu_va;
	nd->hw_fence_gpu_va = hq.fence_gpu_va;

	/* Static 8-byte NVC56F_NON_STALL_INTERRUPT pushbuffer right after the 8 KiB ring */
	{
		uint32_t *intr = (uint32_t *)((uint8_t *)nd->ring.cpu_va + (NV_RING_ENTRIES * 8u));
		intr[0] = nv_pb_hdr(1u, 0x0020u, 0u, 1u);
		intr[1] = 0u;
	}
	if (!g_nv_atexit_reg) {
		atexit(nv_atexit);
		g_nv_atexit_reg = 1;
	}
	nd->ready = 1;
	return nd;

fail:
	nv_slot_dev_destroy(nd);
	return NULL;
}

static uint64_t nv_get_shader_va_locked(struct nv_slot_dev *nd, const uint32_t *words, uint32_t dwords)
{
	uint64_t h = nv_fnv1a_64(words, dwords);
	uint64_t bytes = (uint64_t)dwords * 4u;
	uint64_t aligned = nv_align_up(bytes, 256u);
	uint32_t i;
	for (i = 0; i < nd->nkcache; i++) {
		if (nd->kcache[i].hash == h && nd->kcache[i].dwords == dwords &&
		    memcmp(nd->kcache[i].words, words, (size_t)bytes) == 0)
			return nd->kcache[i].va;
	}
	if (nd->nkcache >= NV_KERN_CACHE_CAP || nd->kern_top + aligned > nd->kern.size) {
		for (i = 0; i < nd->nkcache; i++)
			free(nd->kcache[i].words);
		nd->nkcache = 0;
		nd->kern_top = 0;
		if (aligned > nd->kern.size)
			return 0;
	}
	{
		struct nv_kern_ent *ke = &nd->kcache[nd->nkcache];
		ke->words = (uint32_t *)malloc((size_t)bytes);
		if (!ke->words)
			return 0;
		memcpy(ke->words, words, (size_t)bytes);
		memcpy((uint8_t *)nd->kern.cpu_va + nd->kern_top, words, (size_t)bytes);
		ke->hash = h;
		ke->dwords = dwords;
		ke->va = nd->kern.gpu_va + nd->kern_top;
		nd->kern_top += aligned;
		nd->nkcache++;
		return ke->va;
	}
}

static int nv_ensure_ssbo_locked(struct nv_slot_dev *nd, uint32_t slot_index, uint64_t ssbo_needed, int for_resident)
{
	uint64_t alloc_bytes = ssbo_needed;
	if (nd->ssbo.handle == 0 || nd->ssbo.size < ssbo_needed) {
		if (for_resident && alloc_bytes < CTIL_RO_MIN_SSBO_BYTES)
			alloc_bytes = CTIL_RO_MIN_SSBO_BYTES;
		if (nd->ssbo.size > 0 && alloc_bytes < nd->ssbo.size * 2u)
			alloc_bytes = nd->ssbo.size * 2u;
		nv_bo_free(nd, &nd->ssbo);
		if (!nv_bo_alloc(nd, alloc_bytes, 1, &nd->ssbo))
			return 0;
	}
	if (slot_index < CTIL_GPU_SLOTS_MAX)
		g_ro_arenas[slot_index].ssbo_cap_bytes = nd->ssbo.size;
	return 1;
}

static int nv_launch_qmd_wait(struct nv_slot_dev *nd, uint64_t prog_va, uint32_t gx, uint32_t bx, uint32_t cb0_bytes,
                              uint32_t gpr_count, uint64_t *gpu_fs_out)
{
	uint32_t *qmd = (uint32_t *)((uint8_t *)nd->cmd.cpu_va + NV_QMD_OFF);
	uint32_t *pb = (uint32_t *)((uint8_t *)nd->cmd.cpu_va + NV_PB_OFF);
	volatile uint64_t *ts0 = (volatile uint64_t *)((uint8_t *)nd->cmd.cpu_va + NV_TS_OFF);
	volatile uint64_t *ts1 = (volatile uint64_t *)((uint8_t *)nd->cmd.cpu_va + NV_TS_OFF + 32u);
	uint64_t cb0_va = nd->cmd.gpu_va + NV_CB0_OFF;
	uint64_t qmd_va = nd->cmd.gpu_va + NV_QMD_OFF;
	uint64_t pb_va = nd->cmd.gpu_va + NV_PB_OFF;
	uint64_t ts0_va = nd->cmd.gpu_va + NV_TS_OFF;
	uint64_t ts1_va = nd->cmd.gpu_va + NV_TS_OFF + 32u;
	uint64_t intr_va = nd->ring.gpu_va + (NV_RING_ENTRIES * 8u);
	uint32_t need = gpr_count + 2u;
	uint32_t regs = ((need < 16u ? 16u : need) + 7u) & ~7u;
	uint32_t sz4 = ((cb0_bytes + 15u) >> 4) & 0x1FFFu;
	uint32_t slot, slot1, put, pi = 0;
	uint64_t *ring = (uint64_t *)nd->ring.cpu_va;
	uint64_t fid, max_inflight = NV_RING_ENTRIES >> 1;
	uint8_t sub_pdd[0x180];
	struct nv_wddm_submithwq shw;
	int32_t st;
	uint64_t got;

	if (regs > 255u)
		regs = 255u;
	memset(qmd, 0, 256u);
	nv_bits_set(qmd, 128u, 133u, 0x3Fu);
	nv_bits_set(qmd, 134u, 134u, 1u);
	nv_bits_set(qmd, 186u, 191u, 0x3Fu);
	nv_bits_set(qmd, 256u, 287u, (prog_va >> 8) & UINT64_C(0xFFFFFFFF));
	nv_bits_set(qmd, 368u, 369u, 1u); /* CWD_MEMBAR_L1_SYSMEMBAR */
	nv_bits_set(qmd, 378u, 378u, 1u);
	nv_bits_set(qmd, 382u, 382u, 1u);
	nv_bits_set(qmd, 384u, 415u, gx);
	nv_bits_set(qmd, 416u, 431u, 1u);
	nv_bits_set(qmd, 448u, 463u, 1u);
	nv_bits_set(qmd, 562u, 567u, 0x09u);
	nv_bits_set(qmd, 569u, 574u, 0x1Au);
	nv_bits_set(qmd, 576u, 579u, 0u);
	nv_bits_set(qmd, 580u, 583u, 3u);
	nv_bits_set(qmd, 592u, 607u, bx);
	nv_bits_set(qmd, 608u, 623u, 1u);
	nv_bits_set(qmd, 624u, 639u, 1u);
	nv_bits_set(qmd, 648u, 656u, regs);
	nv_bits_set(qmd, 657u, 662u, 0x09u);
	nv_bits_set(qmd, 1536u, 1567u, prog_va & UINT64_C(0xFFFFFFFF));
	nv_bits_set(qmd, 1568u, 1584u, (prog_va >> 32) & UINT64_C(0x1FFFF));
	nv_bits_set(qmd, 1632u, 1640u, (prog_va >> 40) & UINT64_C(0x1FF));
	nv_bits_set(qmd, 1641u, 1649u, 4u);
	nv_bits_set(qmd, 1656u, 1663u, 0x89u);
	if (cb0_bytes > 0) {
		nv_bits_set(qmd, 640u, 640u, 1u);
		nv_bits_set(qmd, 1024u, 1055u, cb0_va & UINT64_C(0xFFFFFFFF));
		nv_bits_set(qmd, 1056u, 1072u, (cb0_va >> 32) & UINT64_C(0x1FFFF));
		nv_bits_set(qmd, 1074u, 1074u, 1u);
		nv_bits_set(qmd, 1075u, 1087u, sz4);
	}

	ts0[0] = 0u;
	ts0[1] = 0u;
	ts1[0] = 0u;
	ts1[1] = 0u;

	pb[pi++] = nv_pb_hdr(1u, 0x02A0u, 1u, 2u); /* SET_SHADER_SHARED_MEMORY_WINDOW */
	pb[pi++] = 0u;
	pb[pi++] = UINT32_C(0xFE000000);
	pb[pi++] = nv_pb_hdr(1u, 0x07B0u, 1u, 2u); /* SET_SHADER_LOCAL_MEMORY_WINDOW */
	pb[pi++] = 0u;
	pb[pi++] = UINT32_C(0xFF000000);
	if (gpu_fs_out) {
		pb[pi++] = nv_pb_hdr(1u, 0x0010u, 0u, 4u); /* NVC56F_SEMAPHOREA..D (pre-TS) */
		pb[pi++] = (uint32_t)(ts0_va >> 32);
		pb[pi++] = (uint32_t)(ts0_va & UINT64_C(0xFFFFFFFF));
		pb[pi++] = 1u;
		pb[pi++] = UINT32_C(0x10000002);
	}
	pb[pi++] = nv_pb_hdr(1u, 0x1698u, 1u, 1u); /* INVALIDATE_SHADER_CACHES_NO_WFI */
	pb[pi++] = 0x1011u;
	pb[pi++] = nv_pb_hdr(1u, 0x02B4u, 1u, 1u); /* SEND_PCAS_A */
	pb[pi++] = (uint32_t)(qmd_va >> 8);
	pb[pi++] = nv_pb_hdr(1u, 0x02C0u, 1u, 1u); /* SEND_SIGNALING_PCAS2_B */
	pb[pi++] = 3u;
	if (gpu_fs_out) {
		pb[pi++] = nv_pb_hdr(1u, 0x0010u, 0u, 4u); /* NVC56F_SEMAPHOREA..D (post-TS + WFI) */
		pb[pi++] = (uint32_t)(ts1_va >> 32);
		pb[pi++] = (uint32_t)(ts1_va & UINT64_C(0xFFFFFFFF));
		pb[pi++] = 2u;
		pb[pi++] = UINT32_C(0x10000002);
	}
	pb[pi++] = nv_pb_hdr(1u, 0x0010u, 0u, 4u); /* HwQueue progress fence release */
	pb[pi++] = (uint32_t)(nd->hw_fence_gpu_va >> 32);
	pb[pi++] = (uint32_t)(nd->hw_fence_gpu_va & UINT64_C(0xFFFFFFFF));
	fid = nd->progress_id + 1u;
	pb[pi++] = (uint32_t)fid;
	pb[pi++] = UINT32_C(0x10000002);

	slot = nd->ring_put % NV_RING_ENTRIES;
	if (fid > max_inflight && nd->hw_fence_cpu_va) {
		uint64_t need_f = fid - max_inflight;
		uint32_t spins = 0u;
		while (*(volatile uint64_t *)(uintptr_t)nd->hw_fence_cpu_va < need_f && spins < 2000000u)
			spins++;
		if (*(volatile uint64_t *)(uintptr_t)nd->hw_fence_cpu_va < need_f)
			return 0;
	}
	ring[slot] = nv_gpfifo_turing(pb_va, pi * 4u);
	slot1 = (slot + 1u == NV_RING_ENTRIES) ? 0u : (slot + 1u);
	ring[slot1] = nv_gpfifo_turing(intr_va, 8u);
	put = (slot1 + 1u == NV_RING_ENTRIES) ? 0u : (slot1 + 1u);
	nd->ring_put = put;
	nd->progress_id = fid;

	memset(sub_pdd, 0, sizeof sub_pdd);
	*(uint32_t *)(sub_pdd + 0x000) = UINT32_C(0x4E564441);
	*(uint32_t *)(sub_pdd + 0x004) = UINT32_C(0x00010000);
	*(uint32_t *)(sub_pdd + 0x00C) = UINT32_C(0x00000180);
	*(uint32_t *)(sub_pdd + 0x010) = UINT32_C(0x00000020);
	*(uint32_t *)(sub_pdd + 0x014) = 2u;
	*(uint32_t *)(sub_pdd + 0x078) = put;
	*(uint32_t *)(sub_pdd + 0x178) = UINT32_C(0x00000010);
	memset(&shw, 0, sizeof shw);
	shw.h_hw_queue = nd->h_hw_queue;
	shw.hw_queue_progress_fence_id = fid;
	shw.command_buffer = pb_va;
	shw.command_length = 1u;
	shw.private_driver_data_size = (uint32_t)sizeof sub_pdd;
	shw.p_private_driver_data = (uint64_t)(uintptr_t)sub_pdd;
	st = g_nvk.submit_hwq(&shw);
	if (st != 0)
		return 0;
	if (!nv_wait_sync_cpu(nd->h_device, nd->h_hw_fence, fid, 2000u))
		return 0;
	got = *(volatile uint64_t *)(uintptr_t)nd->hw_fence_cpu_va;
	if (got == UINT64_MAX || got < fid)
		return 0;
	if (gpu_fs_out) {
		uint64_t t0_gpu = ts0[1], t1_gpu = ts1[1];
		if (t1_gpu > t0_gpu)
			*gpu_fs_out = sat_mul_u64(t1_gpu - t0_gpu, UINT64_C(1000000));
		else
			*gpu_fs_out = 0u;
	}
	return 1;
}

static uint32_t ctil_discover_nv(struct ctil_gpu_slot *out, uint32_t base_index, uint32_t max_slots)
{
	struct nv_wddm_adapterinfo adapters[64];
	struct nv_wddm_enumadapters2 req;
	uint32_t count = 0u, i;

	if (!out || max_slots == 0 || !nv_kmt_load())
		return 0u;
	memset(adapters, 0, sizeof adapters);
	memset(&req, 0, sizeof req);
	req.num_adapters = 64u;
	req.p_adapters = adapters;
	if (g_nvk.enum_adapters2(&req) != 0)
		return 0u;
	if (req.num_adapters > 64u)
		req.num_adapters = 64u;

	for (i = 0; i < req.num_adapters; i++) {
		uint32_t h = adapters[i].h_adapter;
		struct nv_wddm_closeadapter ca;
		struct nv_wddm_phys_ids ids;
		struct nv_wddm_qai q;
		uint32_t arch_id = 0u, drv_ver = 0u, vram_kb = 0u;
		if (!h)
			continue;
		if (count < max_slots && base_index + count < CTIL_GPU_SLOTS_MAX) {
			memset(&ids, 0, sizeof ids);
			memset(&q, 0, sizeof q);
			q.h_adapter = h;
			q.type = 31u; /* PHYSICALADAPTERDEVICEIDS */
			q.p_private_driver_data = (uint64_t)(uintptr_t)&ids;
			q.private_driver_data_size = (uint32_t)sizeof ids;
			if (g_nvk.query_adapter_info(&q) == 0 && ids.vendor_id == UINT32_C(0x10DE) &&
			    nv_query_umdriver(h, &arch_id, &drv_ver) && arch_id == UINT32_C(0x0190)) {
				struct ctil_gpu_slot *sl = &out[count];
				vram_kb = nv_query_vram_kb(h);
				memset(sl, 0, sizeof *sl);
				sl->index = base_index + count;
				sl->backend = "d3dkmt_nv";
				sl->vendor_id = ids.vendor_id;
				sl->device_id = ids.device_id;
				sl->driver_version = drv_ver;
				sl->tier = CTIL_GPU_TIER_RAW;
				sl->shadowed = 0u;
				sl->discrete = 1u;
				sl->uma = 0u;
				sl->int64_ok = 1u;
				sl->ban_opsrem = 0u;
				sl->compute_queues = 1u;
				sl->shared_mem_bytes = 49152u;
				sl->max_wg_invocations = 1024u;
				sl->subgroup_size = 32u;
				sl->wg_size = 64u;
				sl->vram_mib = vram_kb >> 10;
				snprintf(sl->name, sizeof sl->name, "NVIDIA SM89 raw (D3DKMT, 0x%04x)", ids.device_id);
				g_nv_slot_luid_lo[sl->index] = adapters[i].luid_low;
				g_nv_slot_luid_hi[sl->index] = adapters[i].luid_high;
				g_nv_slot_set[sl->index] = 1u;
				count++;
			}
		}
		ca.h_adapter = h;
		(void)g_nvk.close_adapter(&ca);
	}
	return count;
}

static int nv_run_probe_once(struct nv_slot_dev *nd, uint64_t shader_va, uint32_t gpr_count, uint32_t groups_x,
                             uint32_t iters, uint32_t n_items, uint64_t *wall_ns_out, uint64_t *gpu_fs_out)
{
	uint32_t *cb0 = (uint32_t *)((uint8_t *)nd->cmd.cpu_va + NV_CB0_OFF);
	uint64_t t0, t1;
	uint64_t gfs = 0u;
	memset(cb0, 0, 128u);
	cb0[0] = (uint32_t)(nd->ssbo.gpu_va & UINT64_C(0xFFFFFFFF));
	cb0[1] = (uint32_t)(nd->ssbo.gpu_va >> 32);
	cb0[16] = iters;
	cb0[17] = n_items;
	t0 = probe_now_ns();
	if (!nv_launch_qmd_wait(nd, shader_va, groups_x, 64u, 128u, gpr_count, gpu_fs_out ? &gfs : NULL))
		return 0;
	t1 = probe_now_ns();
	if (wall_ns_out)
		*wall_ns_out = t1 > t0 ? (t1 - t0) : 1u;
	if (gpu_fs_out) {
		if (gfs > 0)
			*gpu_fs_out = gfs;
		else
			*gpu_fs_out = sat_mul_u64(t1 > t0 ? (t1 - t0) : 1u, UINT64_C(1000000));
	}
	return 1;
}

static uint32_t ctil_probe_nv(uint32_t slot_index, struct ctil_gpu_probe *out, uint32_t max_slots)
{
	uint32_t s, count = 0u;
	if (!out || max_slots == 0 || !nv_kmt_load())
		return 0u;
	for (s = 0; s < CTIL_GPU_SLOTS_MAX && count < max_slots; s++) {
		struct nv_slot_dev *nd;
		struct ctil_gpu_probe *pr;
		uint64_t shader_va;
		uint64_t samples[PROBE_RUNS];
		uint64_t launch_fs = 0, wg_fs = 0, op_fs = 0, lane_fs = 0, stage_mbps = 0, copy_mbps = 0;
		uint32_t gprs = nv_sm89_probe[1];
		uint32_t dwords = (uint32_t)(sizeof nv_sm89_probe / sizeof nv_sm89_probe[0]) - 2u;
		uint32_t r, i;
		const uint32_t n_wgs = 64u;
		const uint32_t n_items = n_wgs * 64u;
		const uint32_t big_wgs = 1024u;
		uint8_t used_ts = 1u;

		if (!g_nv_slot_set[s])
			continue;
		if (slot_index != UINT32_MAX && s != slot_index)
			continue;
		nd = nv_get_slot_dev_locked(s);
		if (!nd)
			continue;
		if (!nv_ensure_ssbo_locked(nd, s, (uint64_t)big_wgs * 64u * 4u, 0))
			continue;
		shader_va = nv_get_shader_va_locked(nd, nv_sm89_probe + 2u, dwords);
		if (!shader_va)
			continue;

		pr = &out[count];
		memset(pr, 0, sizeof *pr);
		pr->index = s;

		/* Correctness check on 4096 lanes against probe_alu_ref_item(i, PROBE_ALU_ITERS) */
		if (!nv_run_probe_once(nd, shader_va, gprs, n_wgs, PROBE_ALU_ITERS, n_items, NULL, NULL))
			continue;
		{
			const uint32_t *got = (const uint32_t *)nd->ssbo.cpu_va;
			for (i = 0; i < n_items; i++) {
				if (got[i] != probe_alu_ref_item(i, PROBE_ALU_ITERS))
					break;
			}
			if (i < n_items)
				continue;
		}

		for (r = 0; r < PROBE_WARM_DISPATCHES; r++)
			(void)nv_run_probe_once(nd, shader_va, gprs, big_wgs, PROBE_ALU_ITERS, big_wgs * 64u, NULL, NULL);

		/* Probe A: noop launch round-trip latency */
		{
			uint64_t best_ns = UINT64_MAX;
			for (r = 0; r < PROBE_LAUNCH_RUNS; r++) {
				uint64_t sub[PROBE_RUNS];
				uint32_t k;
				for (k = 0; k < PROBE_RUNS; k++) {
					uint64_t wns = 0;
					(void)nv_run_probe_once(nd, shader_va, gprs, 1u, 0u, 64u, &wns, NULL);
					sub[k] = wns;
				}
				{
					uint64_t med = probe_median_u64(sub, PROBE_RUNS);
					if (med < best_ns)
						best_ns = med;
				}
			}
			launch_fs = sat_mul_u64(best_ns, UINT64_C(1000000));
		}

		/* Probe B: saturated throughput */
		{
			uint64_t gfs_lo[PROBE_RUNS], gfs_hi[PROBE_RUNS];
			uint64_t med_lo, med_hi, delta_fs;
			const uint32_t it_lo = PROBE_ALU_ITERS, it_hi = PROBE_ALU_ITERS * 8u;
			for (r = 0; r < PROBE_RUNS; r++) {
				uint64_t raw_gfs = 0u;
				(void)nv_run_probe_once(nd, shader_va, gprs, big_wgs, it_lo, big_wgs * 64u, NULL, &raw_gfs);
				gfs_lo[r] = raw_gfs;
				(void)nv_run_probe_once(nd, shader_va, gprs, big_wgs, it_hi, big_wgs * 64u, NULL, &gfs_hi[r]);
			}
			med_lo = probe_median_u64(gfs_lo, PROBE_RUNS);
			med_hi = probe_median_u64(gfs_hi, PROBE_RUNS);
			delta_fs = med_hi > med_lo ? (med_hi - med_lo) : (med_hi ? med_hi : UINT64_C(1000000));
			{
				uint64_t total_ops = (uint64_t)big_wgs * UINT64_C(64) * (uint64_t)(it_hi - it_lo) * UINT64_C(4);
				op_fs = delta_fs / total_ops;
				if (op_fs == 0)
					op_fs = 1u;
				wg_fs = sat_mul_u64(op_fs, UINT64_C(64) * (uint64_t)PROBE_ALU_ITERS * UINT64_C(4));
			}
		}

		/* Probe D: single-lane dependent chain latency */
		{
			uint64_t gfs_s[PROBE_RUNS], gfs_l[PROBE_RUNS];
			uint64_t med_s, med_l, df;
			for (r = 0; r < PROBE_RUNS; r++) {
				(void)nv_run_probe_once(nd, shader_va, gprs, 1u, PROBE_ALU_ITERS, 64u, NULL, &gfs_s[r]);
				(void)nv_run_probe_once(nd, shader_va, gprs, 1u, PROBE_LANE_ITERS, 64u, NULL, &gfs_l[r]);
			}
			med_s = probe_median_u64(gfs_s, PROBE_RUNS);
			med_l = probe_median_u64(gfs_l, PROBE_RUNS);
			df = med_l > med_s ? (med_l - med_s) : (med_l ? med_l : UINT64_C(1000000));
			lane_fs = df / ((uint64_t)(PROBE_LANE_ITERS - PROBE_ALU_ITERS) * UINT64_C(4));
			if (lane_fs == 0)
				lane_fs = op_fs;
		}

		/* Probe C: host -> SSBO write bandwidth (4 MiB or available SSBO size) */
		{
			size_t cbytes = nd->ssbo.size >= (4u << 20) ? (4u << 20) : (size_t)nd->ssbo.size;
			uint8_t *tmp = (uint8_t *)malloc(cbytes);
			if (tmp) {
				memset(tmp, 0x5A, cbytes);
				for (r = 0; r < PROBE_RUNS; r++) {
					uint64_t t0 = probe_now_ns();
					memcpy(nd->ssbo.cpu_va, tmp, cbytes);
					uint64_t t1 = probe_now_ns();
					samples[r] = t1 > t0 ? (t1 - t0) : 1u;
				}
				free(tmp);
				{
					uint64_t med_ns = probe_median_u64(samples, PROBE_RUNS);
					stage_mbps = med_ns ? ((uint64_t)cbytes * UINT64_C(1000)) / med_ns : UINT64_C(10000);
					copy_mbps = stage_mbps;
				}
			}
		}

		pr->ok = 1u;
		pr->used_timestamp = used_ts;
		pr->launch_fs = launch_fs;
		pr->wg_fs = wg_fs;
		pr->op_fs = op_fs;
		pr->lane_fs = lane_fs;
		pr->copy_mbps = copy_mbps;
		pr->stage_mbps = stage_mbps;
		pr->cost_fs = launch_fs + sat_mul_u64(UINT64_C(64), wg_fs);
		pr->wg_size = 64u;
		pr->warm_dispatches = PROBE_WARM_DISPATCHES;
		pr->launch_runs = PROBE_LAUNCH_RUNS;
		count++;
	}
	return count;
}

static int nv_exec_cached(uint32_t slot_index, const uint32_t *blob_words, uint32_t blob_word_count,
                          uint32_t wg_size, const uint32_t *u0_words, uint32_t u0_word_count,
                          uint32_t *buf_words, uint32_t buf_word_count, uint32_t readback_word_count,
                          uint32_t ssbo_min_words, const struct ctil_gpu_ro_upload *ro_uploads,
                          uint32_t nro_uploads, uint32_t groups_x)
{
	struct nv_slot_dev *nd;
	uint32_t gprs, code_dwords, k;
	uint32_t rb_words = (readback_word_count > 0 && readback_word_count < buf_word_count)
	                        ? readback_word_count
	                        : buf_word_count;
	uint64_t buf_bytes = (uint64_t)buf_word_count * 4u;
	uint64_t rb_bytes = (uint64_t)rb_words * 4u;
	uint64_t ssbo_needed = buf_bytes;
	uint64_t shader_va;
	uint32_t *cb0;
	uint64_t t0, t1;
	int ok = 0;

	if (!blob_words || blob_word_count < 3u || blob_words[0] != NV_BLOB_MAGIC ||
	    !buf_words || buf_word_count == 0 || groups_x == 0 || nro_uploads > CTIL_RO_CACHE_MAX)
		return 0;
	gprs = blob_words[1] & 0xFFFFu;
	code_dwords = blob_word_count - 2u;
	if (ssbo_min_words > 0 && (uint64_t)ssbo_min_words * 4u > ssbo_needed)
		ssbo_needed = (uint64_t)ssbo_min_words * 4u;
	for (k = 0; k < nro_uploads; k++) {
		uint64_t eb = (uint64_t)(ro_uploads[k].vram_word_off + ro_uploads[k].word_count) * 4u;
		if (eb > ssbo_needed)
			ssbo_needed = eb;
	}

	gpu_lock();
	nd = nv_get_slot_dev_locked(slot_index);
	if (!nd)
		goto out;
	if (!nv_ensure_ssbo_locked(nd, slot_index, ssbo_needed, ssbo_min_words > 0 || nro_uploads > 0))
		goto out;
	shader_va = nv_get_shader_va_locked(nd, blob_words + 2u, code_dwords);
	if (shader_va == 0)
		goto out;

	memcpy(nd->ssbo.cpu_va, buf_words, (size_t)buf_bytes);
	for (k = 0; k < nro_uploads; k++)
		ro_pack_upload((uint32_t *)nd->ssbo.cpu_va + ro_uploads[k].vram_word_off, &ro_uploads[k]);

	/* grvsm89 c[0] ABI: c[0][0..63] = 8 x 64-bit binding VAs; c[0][64..127] = params 0..15 */
	cb0 = (uint32_t *)((uint8_t *)nd->cmd.cpu_va + NV_CB0_OFF);
	memset(cb0, 0, 128u);
	for (k = 0; k < 8u; k++) {
		cb0[k * 2u] = (uint32_t)(nd->ssbo.gpu_va & UINT64_C(0xFFFFFFFF));
		cb0[k * 2u + 1u] = (uint32_t)(nd->ssbo.gpu_va >> 32);
	}
	if (u0_words && u0_word_count > 0) {
		uint32_t np = u0_word_count < 16u ? u0_word_count : 16u;
		for (k = 0; k < np; k++)
			cb0[16u + k] = u0_words[k];
	}

	t0 = probe_now_ns();
	if (!nv_launch_qmd_wait(nd, shader_va, groups_x, wg_size ? wg_size : 64u, 128u, gprs ? gprs : 16u, NULL))
		goto out;
	t1 = probe_now_ns();
	g_last_vk_exec_ns = t1 > t0 ? (t1 - t0) : 0u;

	memcpy(buf_words, nd->ssbo.cpu_va, (size_t)rb_bytes);
	ok = 1;

out:
	gpu_unlock();
	return ok;
}

struct nv_launch_handle {
	int executed;
};

static int nv_backend_upload(void **handle, const struct ctil_gpu_launch_req *req)
{
	struct nv_launch_handle *h;
	if (!handle || !req || !req->blob || !req->blob->code || req->blob->code_bytes < 12u)
		return 0;
	h = (struct nv_launch_handle *)calloc(1, sizeof *h);
	if (!h)
		return 0;
	*handle = h;
	return 1;
}

static int nv_backend_launch(void *handle, const struct ctil_gpu_launch_req *req)
{
	struct nv_launch_handle *h = (struct nv_launch_handle *)handle;
	if (!h || !req || !req->blob || !req->blob->code)
		return 0;
	if (!nv_exec_cached(req->slot_index, (const uint32_t *)req->blob->code, req->blob->code_bytes / 4u,
	                    req->wg_size, req->u0_words, req->u0_word_count, req->buf_words, req->buf_word_count,
	                    req->readback_word_count, req->ssbo_min_words, req->ro_uploads, req->nro_uploads,
	                    req->groups_x))
		return 0;
	h->executed = 1;
	return 1;
}

static int nv_backend_readback(void *handle, struct ctil_gpu_launch_req *req)
{
	struct nv_launch_handle *h = (struct nv_launch_handle *)handle;
	(void)req;
	return h && h->executed ? 1 : 0;
}

static uint32_t nv_backend_counter(void *handle, const struct ctil_gpu_launch_req *req)
{
	(void)handle;
	return (req && req->buf_words && req->buf_word_count > 0) ? req->buf_words[0] : 0u;
}

static void nv_backend_finish(void *handle)
{
	free(handle);
}

static const struct ctil_gpu_backend_ops g_nv_backend_ops = {
	"d3dkmt_nv",
	nv_backend_upload,
	nv_backend_launch,
	nv_backend_readback,
	nv_backend_counter,
	nv_backend_finish
};
#else
static uint32_t ctil_discover_nv(struct ctil_gpu_slot *out, uint32_t base_index, uint32_t max_slots)
{
	(void)out;
	(void)base_index;
	(void)max_slots;
	return 0u;
}
static uint32_t ctil_probe_nv(uint32_t slot_index, struct ctil_gpu_probe *out, uint32_t max_slots)
{
	(void)slot_index;
	(void)out;
	(void)max_slots;
	return 0u;
}
static void nv_global_shutdown_locked(void) {}
#endif

#if !defined(CTIL_NO_GPU) && !defined(__XCC__) && defined(CTIL_HAVE_VULKAN_H)

#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>
#include "gpupick.h"
#include "bans.h"

#if defined(_WIN32) && !defined(__xspe_cc__)
typedef void (*ctil_dyn_fn)(void);
__declspec(dllimport) void *__stdcall LoadLibraryA(const char *);
__declspec(dllimport) ctil_dyn_fn __stdcall GetProcAddress(void *, const char *);
__declspec(dllimport) int __stdcall FreeLibrary(void *);

static void *vk_dlopen(void) { return LoadLibraryA("vulkan-1.dll"); }
static void vk_dlclose(void *h) { if (h) FreeLibrary(h); }
static PFN_vkVoidFunction vk_dlsym_gipa(void *h)
{
	union {
		ctil_dyn_fn fn;
		PFN_vkVoidFunction vk;
	} u;
	u.fn = GetProcAddress(h, "vkGetInstanceProcAddr");
	return u.vk;
}
static const char *ctil_sys_name(void) { return "windows"; }
#elif defined(__unix__) || defined(__APPLE__)
#include <dlfcn.h>

static void *vk_dlopen(void)
{
#ifdef __APPLE__
	void *h = dlopen("libvulkan.1.dylib", RTLD_LAZY | RTLD_LOCAL);
	return h ? h : dlopen("libMoltenVK.dylib", RTLD_LAZY | RTLD_LOCAL);
#else
	void *h = dlopen("libvulkan.so.1", RTLD_LAZY | RTLD_LOCAL);
	return h ? h : dlopen("libvulkan.so", RTLD_LAZY | RTLD_LOCAL);
#endif
}
static void vk_dlclose(void *h) { if (h) dlclose(h); }
static PFN_vkVoidFunction vk_dlsym_gipa(void *h)
{
	union {
		void *p;
		PFN_vkVoidFunction vk;
	} u;
	u.p = dlsym(h, "vkGetInstanceProcAddr");
	return u.vk;
}
static const char *ctil_sys_name(void)
{
#ifdef __linux__
	return "linux";
#elif defined(__FreeBSD__)
	return "freebsd";
#elif defined(__APPLE__)
	return "macos";
#else
	return "unix";
#endif
}
#else
static void *vk_dlopen(void) { return NULL; }
static void vk_dlclose(void *h) { (void)h; }
static PFN_vkVoidFunction vk_dlsym_gipa(void *h) { (void)h; return NULL; }
static const char *ctil_sys_name(void) { return "any"; }
#endif

#define VK_SYM(gipa, inst, dst, name)                   \
	do {                                            \
		union {                                 \
			PFN_vkVoidFunction vf;          \
			__typeof__(dst) fn;             \
		} _u;                                   \
		_u.vf = (gipa)((inst), (name));         \
		(dst) = _u.fn;                          \
	} while (0)

struct vk_session {
	void *lib;
	PFN_vkGetInstanceProcAddr gipa;
	PFN_vkDestroyInstance destroy;
	PFN_vkEnumeratePhysicalDevices enum_pds;
	PFN_vkGetPhysicalDeviceProperties props;
	PFN_vkGetPhysicalDeviceProperties2 props2;
	PFN_vkGetPhysicalDeviceFeatures feats;
	PFN_vkGetPhysicalDeviceQueueFamilyProperties queues;
	PFN_vkGetPhysicalDeviceMemoryProperties mem;
	VkInstance inst;
	VkPhysicalDevice pds[CTIL_GPU_SLOTS_MAX];
	uint32_t ndevs;
#ifdef __FreeBSD__
	int fbsd_locked;
#endif
};

#ifdef __FreeBSD__
/* FreeBSD drm-kmod (i915kms) can triple-fault when multiple concurrent processes
 * open/submit/tear down GPU contexts simultaneously or get killed mid-batch.
 * Serialize GPU sessions across concurrent ctil planners and defer SIGINT/SIGTERM
 * until the active batch and Vulkan device teardown complete cleanly. */
static int g_fbsd_gpu_lock_fd = -1;
static int g_fbsd_gpu_lock_depth = 0;
static volatile sig_atomic_t g_fbsd_gpu_sig = 0;
static struct sigaction g_fbsd_old_int;
static struct sigaction g_fbsd_old_term;
static int g_fbsd_sig_installed = 0;

static void fbsd_gpu_sig_handler(int sig)
{
	if (g_fbsd_gpu_sig == 0)
		g_fbsd_gpu_sig = sig;
}

static int fbsd_gpu_lock_acquire(void)
{
	int fd;
	struct sigaction sa;
	if (g_fbsd_gpu_lock_depth > 0) {
		g_fbsd_gpu_lock_depth++;
		return 1;
	}
	fd = open("/tmp/xspe-fbsd-gpu.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0666);
	if (fd < 0)
		return 0;
	while (flock(fd, LOCK_EX) < 0) {
		if (errno != EINTR) {
			close(fd);
			return 0;
		}
	}
	memset(&sa, 0, sizeof sa);
	sa.sa_handler = fbsd_gpu_sig_handler;
	sigemptyset(&sa.sa_mask);
	sa.sa_flags = 0;
	if (!g_fbsd_sig_installed) {
		sigaction(SIGINT, &sa, &g_fbsd_old_int);
		sigaction(SIGTERM, &sa, &g_fbsd_old_term);
		g_fbsd_sig_installed = 1;
	}
	g_fbsd_gpu_lock_fd = fd;
	g_fbsd_gpu_lock_depth = 1;
	return 1;
}

static void fbsd_gpu_lock_release(void)
{
	if (g_fbsd_gpu_lock_depth <= 0)
		return;
	g_fbsd_gpu_lock_depth--;
	if (g_fbsd_gpu_lock_depth > 0)
		return;
	if (g_fbsd_gpu_lock_fd >= 0) {
		(void)flock(g_fbsd_gpu_lock_fd, LOCK_UN);
		close(g_fbsd_gpu_lock_fd);
		g_fbsd_gpu_lock_fd = -1;
	}
	if (g_fbsd_sig_installed) {
		sigaction(SIGINT, &g_fbsd_old_int, NULL);
		sigaction(SIGTERM, &g_fbsd_old_term, NULL);
		g_fbsd_sig_installed = 0;
	}
}

static void fbsd_gpu_raise_if_signaled(void)
{
	int sig = (int)g_fbsd_gpu_sig;
	if (sig != 0) {
		g_fbsd_gpu_sig = 0;
		raise(sig);
	}
}
#endif

/* a wait on a fence ran out (vk_wait): work that may never end is on a device of this process. Nothing of Vulkan is used
 * again here, and nothing taken down: a device's end waits for its work */
static int g_vk_stuck;

/* FENCE of DEV, waited for no longer than g_gpu_wait_ns */
static VkResult vk_wait(PFN_vkWaitForFences wait, VkDevice dev, const VkFence *fence)
{
	VkResult r = wait(dev, 1, fence, VK_TRUE, g_gpu_wait_ns);
	if (r == VK_TIMEOUT) {
		g_vk_stuck = 1;
		fprintf(stderr, "ctil: a GPU did not answer within %.1f s: its work is done on the CPU, and this run asks no "
		        "Vulkan device again\n", (double)g_gpu_wait_ns / 1e9);
	}
	return r;
}

static void vk_session_close(struct vk_session *s)
{
#ifdef __FreeBSD__
	int locked = s->fbsd_locked;
#endif
	if (!g_vk_stuck) {
		if (s->destroy && s->inst)
			s->destroy(s->inst, NULL);
		vk_dlclose(s->lib);
	}
	memset(s, 0, sizeof *s);
#ifdef __FreeBSD__
	if (locked)
		fbsd_gpu_lock_release();
#endif
}

static int vk_session_open(struct vk_session *s, const char *app_name, uint32_t max_slots)
{
	PFN_vkCreateInstance p_create = NULL;
	VkApplicationInfo app;
	VkInstanceCreateInfo ici;

	memset(s, 0, sizeof *s);
	if (!gpu_be_on(GPU_BE_VK) || g_vk_stuck)
		return 0;
#ifdef __FreeBSD__
	s->fbsd_locked = fbsd_gpu_lock_acquire();
#endif
	s->lib = vk_dlopen();
	if (!s->lib || max_slots == 0)
		goto fail;
	{
		union {
			PFN_vkVoidFunction vf;
			PFN_vkGetInstanceProcAddr gipa;
		} u;
		u.vf = vk_dlsym_gipa(s->lib);
		s->gipa = u.gipa;
	}
	if (!s->gipa)
		goto fail;
	VK_SYM(s->gipa, VK_NULL_HANDLE, p_create, "vkCreateInstance");
	if (!p_create)
		goto fail;

	memset(&app, 0, sizeof app);
	app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
	app.pApplicationName = app_name;
	app.apiVersion = VK_MAKE_API_VERSION(0, 1, 2, 0);
	memset(&ici, 0, sizeof ici);
	ici.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
	ici.pApplicationInfo = &app;
	if (p_create(&ici, NULL, &s->inst) != VK_SUCCESS || !s->inst) {
		app.apiVersion = VK_MAKE_API_VERSION(0, 1, 0, 0);
		if (p_create(&ici, NULL, &s->inst) != VK_SUCCESS || !s->inst)
			goto fail;
	}

	VK_SYM(s->gipa, s->inst, s->destroy, "vkDestroyInstance");
	VK_SYM(s->gipa, s->inst, s->enum_pds, "vkEnumeratePhysicalDevices");
	VK_SYM(s->gipa, s->inst, s->props, "vkGetPhysicalDeviceProperties");
	VK_SYM(s->gipa, s->inst, s->props2, "vkGetPhysicalDeviceProperties2");
	VK_SYM(s->gipa, s->inst, s->feats, "vkGetPhysicalDeviceFeatures");
	VK_SYM(s->gipa, s->inst, s->queues, "vkGetPhysicalDeviceQueueFamilyProperties");
	VK_SYM(s->gipa, s->inst, s->mem, "vkGetPhysicalDeviceMemoryProperties");
	if (!s->destroy || !s->enum_pds || !s->props || !s->feats || !s->queues || !s->mem)
		goto fail;

	if (s->enum_pds(s->inst, &s->ndevs, NULL) != VK_SUCCESS || s->ndevs == 0)
		goto fail;
	if (s->ndevs > CTIL_GPU_SLOTS_MAX)
		s->ndevs = CTIL_GPU_SLOTS_MAX;
	if (s->ndevs > max_slots)
		s->ndevs = max_slots;
	if (s->enum_pds(s->inst, &s->ndevs, s->pds) != VK_SUCCESS)
		goto fail;
	return 1;
fail:
	vk_session_close(s);
	return 0;
}

static uint32_t vk_wg_cap(const VkPhysicalDeviceProperties *pp)
{
	uint32_t max_inv = pp->limits.maxComputeWorkGroupInvocations;
	uint32_t max_x = pp->limits.maxComputeWorkGroupSize[0];
	if (max_inv > 0 && max_x > 0)
		return max_inv < max_x ? max_inv : max_x;
	return max_inv > 0 ? max_inv : max_x;
}

static uint32_t vk_subgroup_wg_size(const VkPhysicalDeviceProperties *pp, uint32_t sg_size)
{
	uint32_t cap = vk_wg_cap(pp);
	if (sg_size == 0)
		return 0u;
	return (cap > 0 && sg_size > cap) ? cap : sg_size;
}

static uint32_t vk_wg_candidates(const VkPhysicalDeviceProperties *pp, uint32_t sg_size,
                                 uint32_t *out, uint32_t max_out)
{
	uint32_t cap = vk_wg_cap(pp);
	uint32_t n = 0, w;
	if (!out || max_out == 0)
		return 0;
	if (cap == 0) {
		if (sg_size > 0) {
			out[0] = sg_size;
			return 1u;
		}
		return 0;
	}
	w = (sg_size > 0) ? sg_size : (cap >= 16u ? 16u : 1u);
	while (w >= 1u && w <= cap && n < max_out) {
		out[n++] = w;
		if (w > cap / 2u)
			break;
		w *= 2u;
	}
	if (n == 0)
		out[n++] = cap;
	return n;
}

static uint32_t ctil_discover_vk(struct ctil_gpu_slot *out, uint32_t max_slots)
{
	struct vk_session vs;
	VkGpuId ids[CTIL_GPU_SLOTS_MAX];
	uint8_t tiers[CTIL_GPU_SLOTS_MAX], shadowed[CTIL_GPU_SLOTS_MAX];
	uint32_t i;

	if (!vk_session_open(&vs, "xspe-ctil", max_slots))
		return 0;

	memset(ids, 0, sizeof ids);
	memset(out, 0, vs.ndevs * sizeof out[0]);

	for (i = 0; i < vs.ndevs; i++) {
		VkPhysicalDeviceProperties pp;
		VkPhysicalDeviceFeatures feats;
		VkPhysicalDeviceMemoryProperties mp;
		VkQueueFamilyProperties qf[32];
		uint32_t nqf = 32, qi, hi;
		uint32_t ded_compute = 0, any_compute = 0, sg_size = 0;
		uint64_t dev_bytes = 0;
		int has_host_vis = 0;
		struct vk_ban_device bdev;

		memset(&pp, 0, sizeof pp);
		vs.props(vs.pds[i], &pp);
		snprintf(out[i].name, sizeof out[i].name, "%s", pp.deviceName);
		out[i].index = i;
		out[i].backend = "vk";
		out[i].vendor_id = pp.vendorID;
		out[i].device_id = pp.deviceID;
		out[i].driver_version = pp.driverVersion;
		out[i].discrete = pp.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 1 : 0;
		out[i].shared_mem_bytes = pp.limits.maxComputeSharedMemorySize;
		out[i].max_wg_invocations = pp.limits.maxComputeWorkGroupInvocations;

		ids[i].vendor = pp.vendorID;
		ids[i].device = pp.deviceID;
		ids[i].discrete = out[i].discrete;
		ids[i].cpu = pp.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU ? 1 : 0;

		if (vs.props2 && (VK_API_VERSION_MAJOR(pp.apiVersion) > 1 || VK_API_VERSION_MINOR(pp.apiVersion) >= 1)) {
			VkPhysicalDeviceProperties2 p2;
			VkPhysicalDeviceSubgroupProperties sgp;
			VkPhysicalDeviceDriverProperties dp;
			memset(&p2, 0, sizeof p2);
			memset(&sgp, 0, sizeof sgp);
			memset(&dp, 0, sizeof dp);
			p2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
			sgp.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES;
			p2.pNext = &sgp;
			if (VK_API_VERSION_MAJOR(pp.apiVersion) > 1 || VK_API_VERSION_MINOR(pp.apiVersion) >= 2) {
				dp.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES;
				sgp.pNext = &dp;
			}
			vs.props2(vs.pds[i], &p2);
			sg_size = sgp.subgroupSize;
			if (VK_API_VERSION_MAJOR(pp.apiVersion) > 1 || VK_API_VERSION_MINOR(pp.apiVersion) >= 2) {
				ids[i].driver = (uint32_t)dp.driverID;
				out[i].driver_id = (uint32_t)dp.driverID;
			}
		}
		out[i].subgroup_size = sg_size;
		out[i].wg_size = vk_subgroup_wg_size(&pp, sg_size);

		memset(&feats, 0, sizeof feats);
		vs.feats(vs.pds[i], &feats);
		out[i].int64_ok = feats.shaderInt64 ? 1 : 0;

		vs.queues(vs.pds[i], &nqf, qf);
		for (qi = 0; qi < nqf; qi++) {
			if (qf[qi].queueFlags & VK_QUEUE_COMPUTE_BIT) {
				any_compute += qf[qi].queueCount;
				if (!(qf[qi].queueFlags & VK_QUEUE_GRAPHICS_BIT))
					ded_compute += qf[qi].queueCount;
			}
		}
		out[i].compute_queues = ded_compute ? ded_compute : any_compute;

		memset(&mp, 0, sizeof mp);
		vs.mem(vs.pds[i], &mp);
		for (hi = 0; hi < mp.memoryHeapCount; hi++) {
			if (mp.memoryHeaps[hi].flags & VK_MEMORY_HEAP_DEVICE_LOCAL_BIT)
				dev_bytes += mp.memoryHeaps[hi].size;
		}
		for (hi = 0; hi < mp.memoryTypeCount; hi++) {
			VkMemoryPropertyFlags pf = mp.memoryTypes[hi].propertyFlags;
			if ((pf & (VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)) ==
			    (VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT))
				has_host_vis = 1;
		}
		out[i].vram_mib = dev_bytes >> 20;
		out[i].uma = (!out[i].discrete && !ids[i].cpu && has_host_vis) ? 1 : 0;

		bdev.driver_id = out[i].driver_id;
		bdev.driver_version = out[i].driver_version;
		bdev.system = ctil_sys_name();
		for (qi = 0; qi < (uint32_t)(sizeof vk_bans / sizeof vk_bans[0]); qi++) {
			if (strcmp(vk_bans[qi].key, "OpSRem") == 0 && strcmp(vk_bans[qi].action, "off") == 0 &&
			    vk_ban_holds(&vk_bans[qi], &bdev) == 1) {
				out[i].ban_opsrem = 1;
				break;
			}
		}
	}

	vkgpu_classify(ids, vs.ndevs, tiers, shadowed);
	for (i = 0; i < vs.ndevs; i++) {
		out[i].tier = tiers[i];
		out[i].shadowed = shadowed[i];
	}
	i = vs.ndevs;
	vk_session_close(&vs);
	return i;
}

/* SPIR-V 1.0 GLCompute probe shader (LocalSize=64, 1 storage buffer binding=0, 4-byte push constant iters):
 * computes gid ^ 0x9e3779b9u and runs iters steps of LCG + xorshift16, writing data[gid].
 * Validated with spirv-val --target-env vulkan1.0 (241 words). */
static const uint32_t spv_probe_alu[] = {
	0x07230203u, 0x00010000u, 0x00000000u, 0x0000002eu, 0x00000000u, 0x00020011u, 0x00000001u, 0x0003000eu,
	0x00000000u, 0x00000001u, 0x0006000fu, 0x00000005u, 0x00000001u, 0x6e69616du, 0x00000000u, 0x00000002u,
	0x00060010u, 0x00000001u, 0x00000011u, 0x00000040u, 0x00000001u, 0x00000001u, 0x00040047u, 0x00000002u,
	0x0000000bu, 0x0000001cu, 0x00040047u, 0x00000008u, 0x00000006u, 0x00000004u, 0x00030047u, 0x00000009u,
	0x00000003u, 0x00050048u, 0x00000009u, 0x00000000u, 0x00000023u, 0x00000000u, 0x00040047u, 0x0000000bu,
	0x00000022u, 0x00000000u, 0x00040047u, 0x0000000bu, 0x00000021u, 0x00000000u, 0x00030047u, 0x0000000du,
	0x00000002u, 0x00050048u, 0x0000000du, 0x00000000u, 0x00000023u, 0x00000000u, 0x00020013u, 0x00000003u,
	0x00030021u, 0x00000004u, 0x00000003u, 0x00040015u, 0x00000005u, 0x00000020u, 0x00000000u, 0x00020014u,
	0x00000018u, 0x00040017u, 0x00000006u, 0x00000005u, 0x00000003u, 0x00040020u, 0x00000007u, 0x00000001u,
	0x00000006u, 0x0003001du, 0x00000008u, 0x00000005u, 0x0003001eu, 0x00000009u, 0x00000008u, 0x00040020u,
	0x0000000au, 0x00000002u, 0x00000009u, 0x00040020u, 0x0000000cu, 0x00000002u, 0x00000005u, 0x0003001eu,
	0x0000000du, 0x00000005u, 0x00040020u, 0x0000000eu, 0x00000009u, 0x0000000du, 0x00040020u, 0x00000010u,
	0x00000009u, 0x00000005u, 0x0004002bu, 0x00000005u, 0x00000011u, 0x00000000u, 0x0004002bu, 0x00000005u,
	0x00000012u, 0x00000001u, 0x0004002bu, 0x00000005u, 0x00000014u, 0x9e3779b9u, 0x0004002bu, 0x00000005u,
	0x00000015u, 0x0019660du, 0x0004002bu, 0x00000005u, 0x00000016u, 0x3c6ef35fu, 0x0004002bu, 0x00000005u,
	0x00000017u, 0x00000010u, 0x0004003bu, 0x00000007u, 0x00000002u, 0x00000001u, 0x0004003bu, 0x0000000au,
	0x0000000bu, 0x00000002u, 0x0004003bu, 0x0000000eu, 0x0000000fu, 0x00000009u, 0x00050036u, 0x00000003u,
	0x00000001u, 0x00000000u, 0x00000004u, 0x000200f8u, 0x0000001au, 0x0004003du, 0x00000006u, 0x0000001bu,
	0x00000002u, 0x00050051u, 0x00000005u, 0x0000001cu, 0x0000001bu, 0x00000000u, 0x000500c6u, 0x00000005u,
	0x0000001du, 0x0000001cu, 0x00000014u, 0x00050041u, 0x00000010u, 0x0000001eu, 0x0000000fu, 0x00000011u,
	0x0004003du, 0x00000005u, 0x0000001fu, 0x0000001eu, 0x000200f9u, 0x00000020u, 0x000200f8u, 0x00000020u,
	0x000700f5u, 0x00000005u, 0x00000021u, 0x0000001du, 0x0000001au, 0x00000028u, 0x00000024u, 0x000700f5u,
	0x00000005u, 0x00000022u, 0x00000011u, 0x0000001au, 0x00000029u, 0x00000024u, 0x000500b0u, 0x00000018u,
	0x00000023u, 0x00000022u, 0x0000001fu, 0x000400f6u, 0x00000025u, 0x00000024u, 0x00000000u, 0x000400fau,
	0x00000023u, 0x00000026u, 0x00000025u, 0x000200f8u, 0x00000026u, 0x00050084u, 0x00000005u, 0x00000027u,
	0x00000021u, 0x00000015u, 0x00050080u, 0x00000005u, 0x0000002au, 0x00000027u, 0x00000016u, 0x000500c2u,
	0x00000005u, 0x0000002bu, 0x0000002au, 0x00000017u, 0x000500c6u, 0x00000005u, 0x00000028u, 0x0000002au,
	0x0000002bu, 0x00050080u, 0x00000005u, 0x00000029u, 0x00000022u, 0x00000012u, 0x000200f9u, 0x00000024u,
	0x000200f8u, 0x00000024u, 0x000200f9u, 0x00000020u, 0x000200f8u, 0x00000025u, 0x00060041u, 0x0000000cu,
	0x0000002cu, 0x0000000bu, 0x00000011u, 0x0000001cu, 0x0003003eu, 0x0000002cu, 0x00000021u, 0x000100fdu,
	0x00010038u,
};

static int32_t probe_find_mem(const VkPhysicalDeviceMemoryProperties *mp, uint32_t bits,
                              VkMemoryPropertyFlags want, VkMemoryPropertyFlags avoid)
{
	uint32_t i;
	for (i = 0; i < mp->memoryTypeCount; i++) {
		VkMemoryPropertyFlags f = mp->memoryTypes[i].propertyFlags;
		if ((bits & (1u << i)) && (f & want) == want && (f & avoid) == 0)
			return (int32_t)i;
	}
	return -1;
}

static int probe_alloc_buf(VkDevice dev, const VkPhysicalDeviceMemoryProperties *mp, VkDeviceSize bytes,
                           VkBufferUsageFlags usage, VkMemoryPropertyFlags want, VkMemoryPropertyFlags avoid,
                           PFN_vkCreateBuffer d_cbuf, PFN_vkGetBufferMemoryRequirements d_req,
                           PFN_vkAllocateMemory d_amem, PFN_vkBindBufferMemory d_bind,
                           VkBuffer *out_buf, VkDeviceMemory *out_mem)
{
	VkBufferCreateInfo bci;
	VkMemoryRequirements req;
	VkMemoryAllocateInfo mai;
	int32_t mt;
	memset(&bci, 0, sizeof bci);
	bci.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
	bci.size = bytes;
	bci.usage = usage;
	bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
	if (d_cbuf(dev, &bci, NULL, out_buf) != VK_SUCCESS)
		return 0;
	d_req(dev, *out_buf, &req);
	mt = probe_find_mem(mp, req.memoryTypeBits, want, avoid);
	if (mt < 0)
		return 0;
	memset(&mai, 0, sizeof mai);
	mai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
	mai.allocationSize = req.size;
	mai.memoryTypeIndex = (uint32_t)mt;
	if (d_amem(dev, &mai, NULL, out_mem) != VK_SUCCESS)
		return 0;
	return d_bind(dev, *out_buf, *out_mem, 0) == VK_SUCCESS;
}

static int probe_time_cpu_dispatch(VkDevice dev, VkQueue q, VkCommandBuffer cb, VkFence fence,
                                   VkPipeline pipe, VkPipelineLayout pl, VkDescriptorSet ds,
                                   uint32_t iters, uint32_t wgs,
                                   PFN_vkResetCommandBuffer d_rcb, PFN_vkBeginCommandBuffer d_bcb,
                                   PFN_vkEndCommandBuffer d_ecb, PFN_vkCmdBindPipeline d_bindp,
                                   PFN_vkCmdBindDescriptorSets d_bindds, PFN_vkCmdPushConstants d_push,
                                   PFN_vkCmdDispatch d_disp, PFN_vkResetFences d_rfences,
                                   PFN_vkQueueSubmit d_submit, PFN_vkWaitForFences d_wfences,
                                   uint64_t *out_med_ns)
{
	VkCommandBufferBeginInfo cbbi;
	VkSubmitInfo si;
	uint64_t samples[PROBE_RUNS];
	uint32_t r;

	d_rcb(cb, 0);
	memset(&cbbi, 0, sizeof cbbi);
	cbbi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
	if (d_bcb(cb, &cbbi) != VK_SUCCESS)
		return 0;
	d_bindp(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
	d_bindds(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &ds, 0, NULL);
	d_push(cb, pl, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof iters, &iters);
	d_disp(cb, wgs, 1, 1);
	if (d_ecb(cb) != VK_SUCCESS)
		return 0;

	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	si.commandBufferCount = 1;
	si.pCommandBuffers = &cb;
	d_rfences(dev, 1, &fence);
	if (d_submit(q, 1, &si, fence) != VK_SUCCESS ||
	    vk_wait(d_wfences, dev, &fence) != VK_SUCCESS)
		return 0;
	for (r = 0; r < PROBE_RUNS; r++) {
		uint64_t t0, t1;
		d_rfences(dev, 1, &fence);
		t0 = probe_now_ns();
		if (d_submit(q, 1, &si, fence) != VK_SUCCESS ||
		    vk_wait(d_wfences, dev, &fence) != VK_SUCCESS)
			return 0;
		t1 = probe_now_ns();
		samples[r] = t1 > t0 ? t1 - t0 : 0;
	}
	*out_med_ns = probe_median_u64(samples, PROBE_RUNS);
	return 1;
}

static int probe_make_alu_pipeline(VkDevice dev, VkPipelineLayout pl, uint32_t wg_size,
                                   PFN_vkCreateShaderModule d_csm, PFN_vkDestroyShaderModule d_dsm,
                                   PFN_vkCreateComputePipelines d_ccp,
                                   VkShaderModule *out_sm, VkPipeline *out_pipe)
{
	uint32_t spv[sizeof spv_probe_alu / sizeof spv_probe_alu[0]];
	VkShaderModuleCreateInfo smci;
	VkComputePipelineCreateInfo cpci;
	VkShaderModule sm = VK_NULL_HANDLE;
	VkPipeline pipe = VK_NULL_HANDLE;

	memcpy(spv, spv_probe_alu, sizeof spv);
	spv[19] = wg_size; /* OpExecutionMode %main LocalSize X 1 1 */

	memset(&smci, 0, sizeof smci);
	smci.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO;
	smci.codeSize = sizeof spv;
	smci.pCode = spv;
	if (d_csm(dev, &smci, NULL, &sm) != VK_SUCCESS)
		return 0;

	memset(&cpci, 0, sizeof cpci);
	cpci.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
	cpci.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
	cpci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
	cpci.stage.module = sm;
	cpci.stage.pName = "main";
	cpci.layout = pl;
	if (d_ccp(dev, VK_NULL_HANDLE, 1, &cpci, NULL, &pipe) != VK_SUCCESS) {
		d_dsm(dev, sm, NULL);
		return 0;
	}
	*out_sm = sm;
	*out_pipe = pipe;
	return 1;
}

static int probe_time_gpu_wg_candidate(VkDevice dev, VkQueue q, VkCommandBuffer cb, VkFence fence,
                                       VkPipeline pipe, VkPipelineLayout pl, VkDescriptorSet ds,
                                       VkQueryPool qp, uint64_t ts_mask, float ts_period,
                                       uint32_t iters, uint32_t wgs,
                                       PFN_vkResetCommandBuffer d_rcb, PFN_vkBeginCommandBuffer d_bcb,
                                       PFN_vkEndCommandBuffer d_ecb, PFN_vkCmdBindPipeline d_bindp,
                                       PFN_vkCmdBindDescriptorSets d_bindds, PFN_vkCmdPushConstants d_push,
                                       PFN_vkCmdDispatch d_disp, PFN_vkResetFences d_rfences,
                                       PFN_vkQueueSubmit d_submit, PFN_vkWaitForFences d_wfences,
                                       PFN_vkCmdResetQueryPool d_rqp, PFN_vkCmdWriteTimestamp d_ts,
                                       PFN_vkGetQueryPoolResults d_qres, uint64_t *out_med_ns)
{
	VkCommandBufferBeginInfo cbbi;
	VkSubmitInfo si;
	uint64_t samples[PROBE_WG_RUNS];
	uint32_t r;

	d_rcb(cb, 0);
	memset(&cbbi, 0, sizeof cbbi);
	cbbi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
	if (d_bcb(cb, &cbbi) != VK_SUCCESS)
		return 0;
	d_rqp(cb, qp, 0, 2);
	d_bindp(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
	d_bindds(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &ds, 0, NULL);
	d_push(cb, pl, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof iters, &iters);
	d_ts(cb, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, qp, 0);
	d_disp(cb, wgs, 1, 1);
	d_ts(cb, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, qp, 1);
	if (d_ecb(cb) != VK_SUCCESS)
		return 0;

	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	si.commandBufferCount = 1;
	si.pCommandBuffers = &cb;
	d_rfences(dev, 1, &fence);
	if (d_submit(q, 1, &si, fence) != VK_SUCCESS ||
	    vk_wait(d_wfences, dev, &fence) != VK_SUCCESS)
		return 0;

	for (r = 0; r < PROBE_WG_RUNS; r++) {
		uint64_t qv[2] = {0, 0}, dt;
		d_rfences(dev, 1, &fence);
		if (d_submit(q, 1, &si, fence) != VK_SUCCESS ||
		    vk_wait(d_wfences, dev, &fence) != VK_SUCCESS)
			return 0;
		if (d_qres(dev, qp, 0, 2, sizeof qv, qv, sizeof(uint64_t),
		           VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT) != VK_SUCCESS)
			return 0;
		dt = (qv[1] - qv[0]) & ts_mask;
		samples[r] = (uint64_t)((double)dt * (double)ts_period);
	}
	*out_med_ns = probe_median_u64(samples, PROBE_WG_RUNS);
	return 1;
}

static void probe_one_vk_device(const struct vk_session *vs, VkPhysicalDevice pd,
                                uint32_t slot_index, struct ctil_gpu_probe *out)
{
	PFN_vkCreateDevice p_cdev;
	PFN_vkGetDeviceProcAddr p_gdpa;

	PFN_vkDestroyDevice d_destroy = NULL;
	PFN_vkGetDeviceQueue d_queue = NULL;
	PFN_vkDeviceWaitIdle d_idle = NULL;
	PFN_vkCreateCommandPool d_cpool = NULL;
	PFN_vkDestroyCommandPool d_dpool = NULL;
	PFN_vkAllocateCommandBuffers d_acb = NULL;
	PFN_vkResetCommandBuffer d_rcb = NULL;
	PFN_vkBeginCommandBuffer d_bcb = NULL;
	PFN_vkEndCommandBuffer d_ecb = NULL;
	PFN_vkCreateFence d_cfence = NULL;
	PFN_vkDestroyFence d_dfence = NULL;
	PFN_vkResetFences d_rfences = NULL;
	PFN_vkWaitForFences d_wfences = NULL;
	PFN_vkQueueSubmit d_submit = NULL;
	PFN_vkCreateBuffer d_cbuf = NULL;
	PFN_vkDestroyBuffer d_dbuf = NULL;
	PFN_vkGetBufferMemoryRequirements d_req = NULL;
	PFN_vkAllocateMemory d_amem = NULL;
	PFN_vkFreeMemory d_fmem = NULL;
	PFN_vkBindBufferMemory d_bind = NULL;
	PFN_vkMapMemory d_map = NULL;
	PFN_vkUnmapMemory d_unmap = NULL;
	PFN_vkCreateDescriptorSetLayout d_cdsl = NULL;
	PFN_vkDestroyDescriptorSetLayout d_ddsl = NULL;
	PFN_vkCreatePipelineLayout d_cpl = NULL;
	PFN_vkDestroyPipelineLayout d_dpl = NULL;
	PFN_vkCreateShaderModule d_csm = NULL;
	PFN_vkDestroyShaderModule d_dsm = NULL;
	PFN_vkCreateComputePipelines d_ccp = NULL;
	PFN_vkDestroyPipeline d_dp = NULL;
	PFN_vkCreateDescriptorPool d_cdp = NULL;
	PFN_vkDestroyDescriptorPool d_ddp = NULL;
	PFN_vkAllocateDescriptorSets d_ads = NULL;
	PFN_vkUpdateDescriptorSets d_uds = NULL;
	PFN_vkCmdBindPipeline d_bindp = NULL;
	PFN_vkCmdBindDescriptorSets d_bindds = NULL;
	PFN_vkCmdPushConstants d_push = NULL;
	PFN_vkCmdDispatch d_disp = NULL;
	PFN_vkCmdPipelineBarrier d_bar = NULL;
	PFN_vkCmdCopyBuffer d_copy = NULL;
	PFN_vkCreateQueryPool d_cqp = NULL;
	PFN_vkDestroyQueryPool d_dqp = NULL;
	PFN_vkCmdResetQueryPool d_rqp = NULL;
	PFN_vkCmdWriteTimestamp d_ts = NULL;
	PFN_vkGetQueryPoolResults d_qres = NULL;

	VkPhysicalDeviceProperties pp;
	VkPhysicalDeviceMemoryProperties mp;
	VkQueueFamilyProperties qf[32];
	uint32_t nqf = 32, qfam = UINT32_MAX, qi, ts_bits = 0;
	int have_ded = 0, discrete = 0;
	float qprio = 1.0f;
	VkDeviceQueueCreateInfo qci;
	VkDeviceCreateInfo dci;
	VkDevice dev = VK_NULL_HANDLE;
	VkQueue q = VK_NULL_HANDLE;
	VkCommandPool cpool = VK_NULL_HANDLE;
	VkCommandBuffer cb = VK_NULL_HANDLE;
	VkFence fence = VK_NULL_HANDLE;
	VkBuffer sbuf = VK_NULL_HANDLE, dbuf = VK_NULL_HANDLE, xsrc = VK_NULL_HANDLE;
	VkDeviceMemory smem = VK_NULL_HANDLE, dmem = VK_NULL_HANDLE, xmem = VK_NULL_HANDLE;
	VkDescriptorSetLayout dsl = VK_NULL_HANDLE;
	VkPipelineLayout pl = VK_NULL_HANDLE;
	VkShaderModule sm = VK_NULL_HANDLE;
	VkPipeline pipe = VK_NULL_HANDLE;
	VkDescriptorPool dp = VK_NULL_HANDLE;
	VkDescriptorSet ds = VK_NULL_HANDLE;
	VkQueryPool qp = VK_NULL_HANDLE;
	uint32_t r, iters = PROBE_ALU_ITERS, sg_size = 0;
	uint32_t cands[32], ncands = 0, ci, best_wg = 0, probe_wgs = 0, max_items = 0;
	double best_per_item_ns = 0.0;
	uint64_t wg_samples[PROBE_RUNS], cp_samples[PROBE_RUNS];
	uint64_t launch_ns = 0, delta_ns = 0;
	const uint32_t target_items = 16384u;
	VkDeviceSize sbuf_bytes = 0;
	const VkDeviceSize copy_bytes = 256u * 1024u;

	memset(out, 0, sizeof *out);
	out->index = slot_index;

	VK_SYM(vs->gipa, vs->inst, p_cdev, "vkCreateDevice");
	VK_SYM(vs->gipa, vs->inst, p_gdpa, "vkGetDeviceProcAddr");
	if (!p_cdev || !p_gdpa)
		return;

	memset(&pp, 0, sizeof pp);
	vs->props(pd, &pp);
	discrete = pp.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ? 1 : 0;
	memset(&mp, 0, sizeof mp);
	vs->mem(pd, &mp);
	vs->queues(pd, &nqf, qf);
	for (qi = 0; qi < nqf; qi++) {
		if (qf[qi].queueFlags & VK_QUEUE_COMPUTE_BIT) {
			int ded = !(qf[qi].queueFlags & VK_QUEUE_GRAPHICS_BIT);
			if (qfam == UINT32_MAX || (ded && !have_ded)) {
				qfam = qi;
				have_ded = ded;
				ts_bits = qf[qi].timestampValidBits;
			}
		}
	}
	if (qfam == UINT32_MAX)
		return;

	if (vs->props2 && (VK_API_VERSION_MAJOR(pp.apiVersion) > 1 || VK_API_VERSION_MINOR(pp.apiVersion) >= 1)) {
		VkPhysicalDeviceProperties2 p2;
		VkPhysicalDeviceSubgroupProperties sgp;
		memset(&p2, 0, sizeof p2);
		memset(&sgp, 0, sizeof sgp);
		p2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
		sgp.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES;
		p2.pNext = &sgp;
		vs->props2(pd, &p2);
		sg_size = sgp.subgroupSize;
	}
	ncands = vk_wg_candidates(&pp, sg_size, cands, (uint32_t)(sizeof cands / sizeof cands[0]));
	if (ncands == 0)
		return;
	max_items = target_items;
	for (ci = 0; ci < ncands; ci++) {
		uint32_t wgs_b = target_items / cands[ci];
		uint32_t items;
		if (wgs_b < 2u)
			wgs_b = 2u;
		if (pp.limits.maxComputeWorkGroupCount[0] > 0 && wgs_b > pp.limits.maxComputeWorkGroupCount[0])
			wgs_b = pp.limits.maxComputeWorkGroupCount[0];
		items = wgs_b * cands[ci];
		if (items > max_items)
			max_items = items;
	}
	sbuf_bytes = (VkDeviceSize)max_items * sizeof(uint32_t);

	memset(&qci, 0, sizeof qci);
	qci.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
	qci.queueFamilyIndex = qfam;
	qci.queueCount = 1;
	qci.pQueuePriorities = &qprio;
	memset(&dci, 0, sizeof dci);
	dci.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
	dci.queueCreateInfoCount = 1;
	dci.pQueueCreateInfos = &qci;
	if (p_cdev(pd, &dci, NULL, &dev) != VK_SUCCESS || dev == VK_NULL_HANDLE)
		return;

#define DSYM(dst, name)                                 \
	do {                                            \
		union {                                 \
			PFN_vkVoidFunction vf;          \
			__typeof__(dst) fn;             \
		} _u;                                   \
		_u.vf = p_gdpa(dev, name);              \
		dst = _u.fn;                            \
	} while (0)
	DSYM(d_destroy, "vkDestroyDevice");
	DSYM(d_queue, "vkGetDeviceQueue");
	DSYM(d_idle, "vkDeviceWaitIdle");
	DSYM(d_cpool, "vkCreateCommandPool");
	DSYM(d_dpool, "vkDestroyCommandPool");
	DSYM(d_acb, "vkAllocateCommandBuffers");
	DSYM(d_rcb, "vkResetCommandBuffer");
	DSYM(d_bcb, "vkBeginCommandBuffer");
	DSYM(d_ecb, "vkEndCommandBuffer");
	DSYM(d_cfence, "vkCreateFence");
	DSYM(d_dfence, "vkDestroyFence");
	DSYM(d_rfences, "vkResetFences");
	DSYM(d_wfences, "vkWaitForFences");
	DSYM(d_submit, "vkQueueSubmit");
	DSYM(d_cbuf, "vkCreateBuffer");
	DSYM(d_dbuf, "vkDestroyBuffer");
	DSYM(d_req, "vkGetBufferMemoryRequirements");
	DSYM(d_amem, "vkAllocateMemory");
	DSYM(d_fmem, "vkFreeMemory");
	DSYM(d_bind, "vkBindBufferMemory");
	DSYM(d_map, "vkMapMemory");
	DSYM(d_unmap, "vkUnmapMemory");
	DSYM(d_cdsl, "vkCreateDescriptorSetLayout");
	DSYM(d_ddsl, "vkDestroyDescriptorSetLayout");
	DSYM(d_cpl, "vkCreatePipelineLayout");
	DSYM(d_dpl, "vkDestroyPipelineLayout");
	DSYM(d_csm, "vkCreateShaderModule");
	DSYM(d_dsm, "vkDestroyShaderModule");
	DSYM(d_ccp, "vkCreateComputePipelines");
	DSYM(d_dp, "vkDestroyPipeline");
	DSYM(d_cdp, "vkCreateDescriptorPool");
	DSYM(d_ddp, "vkDestroyDescriptorPool");
	DSYM(d_ads, "vkAllocateDescriptorSets");
	DSYM(d_uds, "vkUpdateDescriptorSets");
	DSYM(d_bindp, "vkCmdBindPipeline");
	DSYM(d_bindds, "vkCmdBindDescriptorSets");
	DSYM(d_push, "vkCmdPushConstants");
	DSYM(d_disp, "vkCmdDispatch");
	DSYM(d_bar, "vkCmdPipelineBarrier");
	DSYM(d_copy, "vkCmdCopyBuffer");
	DSYM(d_cqp, "vkCreateQueryPool");
	DSYM(d_dqp, "vkDestroyQueryPool");
	DSYM(d_rqp, "vkCmdResetQueryPool");
	DSYM(d_ts, "vkCmdWriteTimestamp");
	DSYM(d_qres, "vkGetQueryPoolResults");
#undef DSYM

	if (!d_destroy || !d_queue || !d_cpool || !d_dpool || !d_acb || !d_rcb || !d_bcb || !d_ecb ||
	    !d_cfence || !d_dfence || !d_rfences || !d_wfences || !d_submit || !d_cbuf || !d_dbuf ||
	    !d_req || !d_amem || !d_fmem || !d_bind || !d_map || !d_unmap || !d_cdsl || !d_ddsl ||
	    !d_cpl || !d_dpl || !d_csm || !d_dsm || !d_ccp || !d_dp || !d_cdp || !d_ddp || !d_ads ||
	    !d_uds || !d_bindp || !d_bindds || !d_push || !d_disp || !d_bar)
		goto cleanup;

	d_queue(dev, qfam, 0, &q);

	{
		VkCommandPoolCreateInfo cpci;
		VkCommandBufferAllocateInfo cbai;
		VkFenceCreateInfo fci;
		memset(&cpci, 0, sizeof cpci);
		cpci.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
		cpci.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
		cpci.queueFamilyIndex = qfam;
		if (d_cpool(dev, &cpci, NULL, &cpool) != VK_SUCCESS)
			goto cleanup;
		memset(&cbai, 0, sizeof cbai);
		cbai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
		cbai.commandPool = cpool;
		cbai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
		cbai.commandBufferCount = 1;
		if (d_acb(dev, &cbai, &cb) != VK_SUCCESS)
			goto cleanup;
		memset(&fci, 0, sizeof fci);
		fci.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
		if (d_cfence(dev, &fci, NULL, &fence) != VK_SUCCESS)
			goto cleanup;
	}

	if (!probe_alloc_buf(dev, &mp, sbuf_bytes, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
	                     VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, 0,
	                     d_cbuf, d_req, d_amem, d_bind, &sbuf, &smem))
		goto cleanup;

	{
		VkDescriptorSetLayoutBinding bind;
		VkDescriptorSetLayoutCreateInfo dslci;
		VkPushConstantRange pcr;
		VkPipelineLayoutCreateInfo plci;
		VkDescriptorPoolSize dps;
		VkDescriptorPoolCreateInfo dpci;
		VkDescriptorSetAllocateInfo dsai;
		VkDescriptorBufferInfo dbi;
		VkWriteDescriptorSet wds;

		memset(&bind, 0, sizeof bind);
		bind.binding = 0;
		bind.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		bind.descriptorCount = 1;
		bind.stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;
		memset(&dslci, 0, sizeof dslci);
		dslci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
		dslci.bindingCount = 1;
		dslci.pBindings = &bind;
		if (d_cdsl(dev, &dslci, NULL, &dsl) != VK_SUCCESS)
			goto cleanup;

		memset(&pcr, 0, sizeof pcr);
		pcr.stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;
		pcr.offset = 0;
		pcr.size = sizeof(uint32_t);
		memset(&plci, 0, sizeof plci);
		plci.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
		plci.setLayoutCount = 1;
		plci.pSetLayouts = &dsl;
		plci.pushConstantRangeCount = 1;
		plci.pPushConstantRanges = &pcr;
		if (d_cpl(dev, &plci, NULL, &pl) != VK_SUCCESS)
			goto cleanup;

		memset(&dps, 0, sizeof dps);
		dps.type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		dps.descriptorCount = 1;
		memset(&dpci, 0, sizeof dpci);
		dpci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
		dpci.maxSets = 1;
		dpci.poolSizeCount = 1;
		dpci.pPoolSizes = &dps;
		if (d_cdp(dev, &dpci, NULL, &dp) != VK_SUCCESS)
			goto cleanup;
		memset(&dsai, 0, sizeof dsai);
		dsai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
		dsai.descriptorPool = dp;
		dsai.descriptorSetCount = 1;
		dsai.pSetLayouts = &dsl;
		if (d_ads(dev, &dsai, &ds) != VK_SUCCESS)
			goto cleanup;
		memset(&dbi, 0, sizeof dbi);
		dbi.buffer = sbuf;
		dbi.offset = 0;
		dbi.range = sbuf_bytes;
		memset(&wds, 0, sizeof wds);
		wds.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		wds.dstSet = ds;
		wds.dstBinding = 0;
		wds.descriptorCount = 1;
		wds.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		wds.pBufferInfo = &dbi;
		d_uds(dev, 1, &wds, 0, NULL);
	}

	if (ts_bits > 0 && pp.limits.timestampPeriod > 0.0f && d_cqp && d_dqp && d_rqp && d_ts && d_qres) {
		VkQueryPoolCreateInfo qpci;
		memset(&qpci, 0, sizeof qpci);
		qpci.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO;
		qpci.queryType = VK_QUERY_TYPE_TIMESTAMP;
		qpci.queryCount = 4;
		if (d_cqp(dev, &qpci, NULL, &qp) != VK_SUCCESS)
			qp = VK_NULL_HANDLE;
	}

	/* Sweep legal WG-size candidates (power-of-two multiples of subgroup size up to device limit) */
	{
		uint64_t ts_mask = ts_bits >= 64 ? ~UINT64_C(0) : ((UINT64_C(1) << ts_bits) - UINT64_C(1));
		for (ci = 0; ci < ncands; ci++) {
			uint32_t cand_wg = cands[ci];
			uint32_t cand_wgs = target_items / cand_wg;
			VkShaderModule cand_sm = VK_NULL_HANDLE;
			VkPipeline cand_pipe = VK_NULL_HANDLE;
			uint64_t cand_ns = 0;
			double per_item_ns;
			int timed_ok;

			if (cand_wgs == 0)
				cand_wgs = 1u;
			if (pp.limits.maxComputeWorkGroupCount[0] > 0 && cand_wgs > pp.limits.maxComputeWorkGroupCount[0])
				cand_wgs = pp.limits.maxComputeWorkGroupCount[0];
			if (!probe_make_alu_pipeline(dev, pl, cand_wg, d_csm, d_dsm, d_ccp, &cand_sm, &cand_pipe))
				continue;

			if (qp != VK_NULL_HANDLE)
				timed_ok = probe_time_gpu_wg_candidate(
				    dev, q, cb, fence, cand_pipe, pl, ds, qp, ts_mask, pp.limits.timestampPeriod, iters,
				    cand_wgs, d_rcb, d_bcb, d_ecb, d_bindp, d_bindds, d_push, d_disp, d_rfences,
				    d_submit, d_wfences, d_rqp, d_ts, d_qres, &cand_ns);
			else
				timed_ok = probe_time_cpu_dispatch(dev, q, cb, fence, cand_pipe, pl, ds, iters,
				                                   cand_wgs, d_rcb, d_bcb, d_ecb, d_bindp, d_bindds,
				                                   d_push, d_disp, d_rfences, d_submit, d_wfences,
				                                   &cand_ns);
			if (!timed_ok) {
				d_dp(dev, cand_pipe, NULL);
				d_dsm(dev, cand_sm, NULL);
				continue;
			}
			per_item_ns = (double)cand_ns / (double)((uint64_t)cand_wgs * (uint64_t)cand_wg);
			if (best_wg == 0 || per_item_ns < best_per_item_ns) {
				if (pipe != VK_NULL_HANDLE)
					d_dp(dev, pipe, NULL);
				if (sm != VK_NULL_HANDLE)
					d_dsm(dev, sm, NULL);
				best_wg = cand_wg;
				best_per_item_ns = per_item_ns;
				pipe = cand_pipe;
				sm = cand_sm;
			} else {
				d_dp(dev, cand_pipe, NULL);
				d_dsm(dev, cand_sm, NULL);
			}
		}
	}
	if (best_wg == 0 || pipe == VK_NULL_HANDLE)
		goto cleanup;

	probe_wgs = target_items / best_wg;
	if (probe_wgs < 2u)
		probe_wgs = 2u;
	if (pp.limits.maxComputeWorkGroupCount[0] > 0 && probe_wgs > pp.limits.maxComputeWorkGroupCount[0])
		probe_wgs = pp.limits.maxComputeWorkGroupCount[0];

	/* Probe A: minimal 1-WG noop (iters=0) submit+wait round-trip latency, after PROBE_WARM_DISPATCHES dispatches of
	 * the whole device (out of its idle state), the least of PROBE_LAUNCH_RUNS (a round trip is never shorter than
	 * the device's; a longer one is the host's wake-up or another process) */
	{
		uint64_t warm_ns = 0, one_ns = 0;
		uint32_t k;
		for (k = 0; k < PROBE_WARM_DISPATCHES; k++)
			if (!probe_time_cpu_dispatch(dev, q, cb, fence, pipe, pl, ds, iters, probe_wgs, d_rcb, d_bcb, d_ecb,
			                             d_bindp, d_bindds, d_push, d_disp, d_rfences, d_submit, d_wfences, &warm_ns))
				goto cleanup;
		launch_ns = UINT64_MAX;
		for (k = 0; k < PROBE_LAUNCH_RUNS; k++) {
			if (!probe_time_cpu_dispatch(dev, q, cb, fence, pipe, pl, ds, 0u, 1u, d_rcb, d_bcb, d_ecb, d_bindp,
			                             d_bindds, d_push, d_disp, d_rfences, d_submit, d_wfences, &one_ns))
				goto cleanup;
			if (one_ns < launch_ns)
				launch_ns = one_ns;
		}
		out->warm_dispatches = PROBE_WARM_DISPATCHES;
		out->launch_runs = PROBE_LAUNCH_RUNS;
	}

	/* Probe B: 1 WG vs 256 WGs with iters=64 (differential throughput + correctness check) */
	if (qp != VK_NULL_HANDLE) {
		VkCommandBufferBeginInfo cbbi;
		VkMemoryBarrier mb;
		VkSubmitInfo si;
		uint64_t ts_mask = ts_bits >= 64 ? ~UINT64_C(0) : ((UINT64_C(1) << ts_bits) - UINT64_C(1));
		d_rcb(cb, 0);
		memset(&cbbi, 0, sizeof cbbi);
		cbbi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
		if (d_bcb(cb, &cbbi) != VK_SUCCESS)
			goto cleanup;
		d_rqp(cb, qp, 0, 4);
		d_bindp(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
		d_bindds(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &ds, 0, NULL);
		d_push(cb, pl, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof iters, &iters);
		d_ts(cb, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, qp, 0);
		d_disp(cb, 1, 1, 1);
		memset(&mb, 0, sizeof mb);
		mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
		mb.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
		mb.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
		d_bar(cb, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 1, &mb, 0,
		      NULL, 0, NULL);
		d_ts(cb, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, qp, 1);
		d_ts(cb, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, qp, 2);
		d_disp(cb, probe_wgs, 1, 1);
		d_ts(cb, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, qp, 3);
		if (d_ecb(cb) != VK_SUCCESS)
			goto cleanup;

		memset(&si, 0, sizeof si);
		si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
		si.commandBufferCount = 1;
		si.pCommandBuffers = &cb;
		d_rfences(dev, 1, &fence);
		if (d_submit(q, 1, &si, fence) != VK_SUCCESS ||
		    vk_wait(d_wfences, dev, &fence) != VK_SUCCESS)
			goto cleanup;
		for (r = 0; r < PROBE_RUNS; r++) {
			uint64_t qv[4] = {0, 0, 0, 0}, ts_s, ts_l, d_ticks;
			d_rfences(dev, 1, &fence);
			if (d_submit(q, 1, &si, fence) != VK_SUCCESS ||
			    vk_wait(d_wfences, dev, &fence) != VK_SUCCESS)
				goto cleanup;
			if (d_qres(dev, qp, 0, 4, sizeof qv, qv, sizeof(uint64_t),
			           VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT) != VK_SUCCESS)
				goto cleanup;
			ts_s = (qv[1] - qv[0]) & ts_mask;
			ts_l = (qv[3] - qv[2]) & ts_mask;
			d_ticks = ts_l > ts_s ? ts_l - ts_s : ts_l;
			wg_samples[r] = (uint64_t)((double)d_ticks * (double)pp.limits.timestampPeriod);
		}
		delta_ns = probe_median_u64(wg_samples, PROBE_RUNS);
		out->used_timestamp = 1;
	} else {
		uint64_t small_ns = 0, large_ns = 0;
		if (!probe_time_cpu_dispatch(dev, q, cb, fence, pipe, pl, ds, iters, 1u,
		                             d_rcb, d_bcb, d_ecb, d_bindp, d_bindds, d_push, d_disp,
		                             d_rfences, d_submit, d_wfences, &small_ns))
			goto cleanup;
		if (!probe_time_cpu_dispatch(dev, q, cb, fence, pipe, pl, ds, iters, probe_wgs,
		                             d_rcb, d_bcb, d_ecb, d_bindp, d_bindds, d_push, d_disp,
		                             d_rfences, d_submit, d_wfences, &large_ns))
			goto cleanup;
		delta_ns = large_ns > small_ns ? large_ns - small_ns : large_ns;
	}

	/* Verify the GPU actually executed the shader and wrote the expected ALU result */
	{
		void *mapped = NULL;
		uint32_t got0 = 0, got_last = 0;
		uint32_t last_idx = probe_wgs * best_wg - 1u;
		if (d_map(dev, smem, 0, sbuf_bytes, 0, &mapped) != VK_SUCCESS || !mapped)
			goto cleanup;
		got0 = ((const uint32_t *)mapped)[0];
		got_last = ((const uint32_t *)mapped)[last_idx];
		d_unmap(dev, smem);
		if (got0 != probe_alu_ref_item(0, iters) || got_last != probe_alu_ref_item(last_idx, iters))
			goto cleanup;
	}

	/* Probe D: one subgroup alone (a work group of the smallest legal size), at PROBE_ALU_ITERS and at
	 * PROBE_LANE_ITERS iterations. Each lane runs its item's chain of dependent ALU ops one after another and no
	 * other work hides its latency, so the extra ops' time is what an op costs a lane that runs by itself
	 * (lane_fs): the price of a kernel whose items are few and long, where op_fs (the device's rate over all its
	 * lanes) is that of a kernel of many items */
	{
		uint64_t lo_ns = 0, hi_ns = 0;
		int ok_lo = 0, ok_hi = 0;
		VkShaderModule lane_sm = VK_NULL_HANDLE;
		VkPipeline lane_pipe = VK_NULL_HANDLE;
		if (ncands > 0 && probe_make_alu_pipeline(dev, pl, cands[0], d_csm, d_dsm, d_ccp, &lane_sm, &lane_pipe)) {
			if (qp != VK_NULL_HANDLE) {
				uint64_t ts_mask = ts_bits >= 64 ? ~UINT64_C(0) : ((UINT64_C(1) << ts_bits) - UINT64_C(1));
				ok_lo = probe_time_gpu_wg_candidate(dev, q, cb, fence, lane_pipe, pl, ds, qp, ts_mask,
				                                    pp.limits.timestampPeriod, PROBE_ALU_ITERS, 1u, d_rcb,
				                                    d_bcb, d_ecb, d_bindp, d_bindds, d_push, d_disp, d_rfences,
				                                    d_submit, d_wfences, d_rqp, d_ts, d_qres, &lo_ns);
				ok_hi = ok_lo && probe_time_gpu_wg_candidate(dev, q, cb, fence, lane_pipe, pl, ds, qp, ts_mask,
				                                             pp.limits.timestampPeriod, PROBE_LANE_ITERS, 1u,
				                                             d_rcb, d_bcb, d_ecb, d_bindp, d_bindds, d_push,
				                                             d_disp, d_rfences, d_submit, d_wfences, d_rqp,
				                                             d_ts, d_qres, &hi_ns);
			} else {
				ok_lo = probe_time_cpu_dispatch(dev, q, cb, fence, lane_pipe, pl, ds, PROBE_ALU_ITERS, 1u, d_rcb,
				                                d_bcb, d_ecb, d_bindp, d_bindds, d_push, d_disp, d_rfences,
				                                d_submit, d_wfences, &lo_ns);
				ok_hi = ok_lo && probe_time_cpu_dispatch(dev, q, cb, fence, lane_pipe, pl, ds, PROBE_LANE_ITERS,
				                                         1u, d_rcb, d_bcb, d_ecb, d_bindp, d_bindds, d_push,
				                                         d_disp, d_rfences, d_submit, d_wfences, &hi_ns);
			}
			d_dp(dev, lane_pipe, NULL);
			d_dsm(dev, lane_sm, NULL);
		}
		/* no lane price: the slot is not calibrated (a kernel of few items would be priced as one of many) */
		if (!ok_hi || hi_ns <= lo_ns)
			goto cleanup;
		out->lane_fs = ((hi_ns - lo_ns) * UINT64_C(1000000)) /
		               ((uint64_t)(PROBE_LANE_ITERS - PROBE_ALU_ITERS) * UINT64_C(4));
		if (out->lane_fs == 0)
			out->lane_fs = 1;
	}

	/* Probe C: host-visible staging memcpy rate (stage_mbps) + device-local copy rate */
	if (probe_alloc_buf(dev, &mp, copy_bytes, VK_BUFFER_USAGE_TRANSFER_SRC_BIT,
	                    VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, 0,
	                    d_cbuf, d_req, d_amem, d_bind, &xsrc, &xmem)) {
		uint8_t *hsrc = (uint8_t *)malloc((size_t)copy_bytes);
		void *xmapped = NULL;
		if (hsrc && d_map(dev, xmem, 0, copy_bytes, 0, &xmapped) == VK_SUCCESS && xmapped) {
			uint64_t st_samples[PROBE_RUNS];
			uint64_t st_ns;
			memset(hsrc, 0x3C, (size_t)copy_bytes);
			memcpy(xmapped, hsrc, (size_t)copy_bytes);
			for (r = 0; r < PROBE_RUNS; r++) {
				uint64_t t0 = probe_now_ns(), t1;
				hsrc[r * 1024u] = (uint8_t)(r + 1u);
				memcpy(xmapped, hsrc, (size_t)copy_bytes);
				t1 = probe_now_ns();
				st_samples[r] = t1 > t0 ? t1 - t0 : 0;
			}
			d_unmap(dev, xmem);
			st_ns = probe_median_u64(st_samples, PROBE_RUNS);
			if (st_ns > 0)
				out->stage_mbps = ((uint64_t)copy_bytes * UINT64_C(1000)) / st_ns;
		}
		free(hsrc);
	}
	if (discrete && d_copy && xsrc != VK_NULL_HANDLE &&
	    probe_alloc_buf(dev, &mp, copy_bytes, VK_BUFFER_USAGE_TRANSFER_DST_BIT,
	                    VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT,
	                    d_cbuf, d_req, d_amem, d_bind, &dbuf, &dmem)) {
		VkCommandBufferBeginInfo cbbi;
		VkBufferCopy reg;
		VkSubmitInfo si;
		d_rcb(cb, 0);
		memset(&cbbi, 0, sizeof cbbi);
		cbbi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
		if (d_bcb(cb, &cbbi) == VK_SUCCESS) {
			memset(&reg, 0, sizeof reg);
			reg.size = copy_bytes;
			if (qp != VK_NULL_HANDLE) {
				d_rqp(cb, qp, 0, 2);
				d_ts(cb, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, qp, 0);
			}
			d_copy(cb, xsrc, dbuf, 1, &reg);
			if (qp != VK_NULL_HANDLE)
				d_ts(cb, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT, qp, 1);
			if (d_ecb(cb) == VK_SUCCESS) {
				memset(&si, 0, sizeof si);
				si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
				si.commandBufferCount = 1;
				si.pCommandBuffers = &cb;
				d_rfences(dev, 1, &fence);
				if (d_submit(q, 1, &si, fence) == VK_SUCCESS &&
				    vk_wait(d_wfences, dev, &fence) == VK_SUCCESS) {
					uint64_t ts_mask = ts_bits >= 64
					                       ? ~UINT64_C(0)
					                       : ((UINT64_C(1) << ts_bits) - UINT64_C(1));
					uint64_t cp_ns;
					for (r = 0; r < PROBE_RUNS; r++) {
						uint64_t t0 = probe_now_ns(), t1;
						d_rfences(dev, 1, &fence);
						if (d_submit(q, 1, &si, fence) != VK_SUCCESS ||
						    vk_wait(d_wfences, dev, &fence) != VK_SUCCESS)
							goto cleanup;
						t1 = probe_now_ns();
						if (qp != VK_NULL_HANDLE) {
							uint64_t qv[2] = {0, 0};
							if (d_qres(dev, qp, 0, 2, sizeof qv, qv, sizeof(uint64_t),
							           VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT) ==
							    VK_SUCCESS) {
								uint64_t dt = (qv[1] - qv[0]) & ts_mask;
								cp_samples[r] = (uint64_t)((double)dt *
								                           (double)pp.limits.timestampPeriod);
								continue;
							}
						}
						cp_ns = t1 > t0 ? t1 - t0 : 0;
						cp_samples[r] = cp_ns > launch_ns ? cp_ns - launch_ns : cp_ns;
					}
					cp_ns = probe_median_u64(cp_samples, PROBE_RUNS);
					if (cp_ns > 0)
						out->copy_mbps = ((uint64_t)copy_bytes * UINT64_C(1000)) / cp_ns;
				}
			}
		}
	}

	{
		uint64_t marginal_inv = (probe_wgs > 1u ? (uint64_t)(probe_wgs - 1u) : UINT64_C(1)) * (uint64_t)best_wg;
		out->launch_fs = launch_ns * UINT64_C(1000000);
		out->wg_fs = (delta_ns * UINT64_C(1000000) * UINT64_C(64)) / marginal_inv;
		if (out->wg_fs == 0 && launch_ns > 0)
			out->wg_fs = 1;
		out->op_fs = (delta_ns * UINT64_C(1000000)) / (marginal_inv * UINT64_C(256));
		if (out->wg_fs > 0 && out->op_fs == 0)
			out->op_fs = 1;
		out->cost_fs = out->launch_fs + UINT64_C(64) * out->wg_fs;
		out->wg_size = best_wg;
		out->ok = 1;
	}

cleanup:
	if (g_vk_stuck)
		return;
	if (d_idle && dev != VK_NULL_HANDLE)
		d_idle(dev);
	if (d_dqp && qp != VK_NULL_HANDLE)
		d_dqp(dev, qp, NULL);
	if (d_ddp && dp != VK_NULL_HANDLE)
		d_ddp(dev, dp, NULL);
	if (d_dp && pipe != VK_NULL_HANDLE)
		d_dp(dev, pipe, NULL);
	if (d_dsm && sm != VK_NULL_HANDLE)
		d_dsm(dev, sm, NULL);
	if (d_dpl && pl != VK_NULL_HANDLE)
		d_dpl(dev, pl, NULL);
	if (d_ddsl && dsl != VK_NULL_HANDLE)
		d_ddsl(dev, dsl, NULL);
	if (d_dbuf && dbuf != VK_NULL_HANDLE)
		d_dbuf(dev, dbuf, NULL);
	if (d_dbuf && xsrc != VK_NULL_HANDLE)
		d_dbuf(dev, xsrc, NULL);
	if (d_fmem && dmem != VK_NULL_HANDLE)
		d_fmem(dev, dmem, NULL);
	if (d_fmem && xmem != VK_NULL_HANDLE)
		d_fmem(dev, xmem, NULL);
	if (d_dbuf && sbuf != VK_NULL_HANDLE)
		d_dbuf(dev, sbuf, NULL);
	if (d_fmem && smem != VK_NULL_HANDLE)
		d_fmem(dev, smem, NULL);
	if (d_dfence && fence != VK_NULL_HANDLE)
		d_dfence(dev, fence, NULL);
	if (d_dpool && cpool != VK_NULL_HANDLE)
		d_dpool(dev, cpool, NULL);
	if (d_destroy && dev != VK_NULL_HANDLE)
		d_destroy(dev, NULL);
}

static uint32_t ctil_probe_vk(uint32_t slot_index, struct ctil_gpu_probe *out, uint32_t max_slots)
{
	struct vk_session vs;
	uint32_t count = 0, i;
	int proc_lk;

	if (!vk_session_open(&vs, "xspe-ctil-probe", CTIL_GPU_SLOTS_MAX))
		return 0;

	proc_lk = gpu_proc_lock_acquire();
	if (slot_index != UINT32_MAX) {
		if (slot_index < vs.ndevs) {
			probe_one_vk_device(&vs, vs.pds[slot_index], slot_index, &out[0]);
			count = 1;
		}
	} else {
		for (i = 0; i < vs.ndevs && count < max_slots; i++) {
			VkQueueFamilyProperties qf[32];
			uint32_t nqf = 32, qi;
			int has_compute = 0;
			vs.queues(vs.pds[i], &nqf, qf);
			for (qi = 0; qi < nqf; qi++) {
				if (qf[qi].queueFlags & VK_QUEUE_COMPUTE_BIT) {
					has_compute = 1;
					break;
				}
			}
			if (has_compute)
				probe_one_vk_device(&vs, vs.pds[i], i, &out[count++]);
		}
	}
	gpu_proc_lock_release(proc_lk);

	vk_session_close(&vs);
	return count;
}

uint32_t ctil_gpu_discover(struct ctil_gpu_slot *out, uint32_t max_slots)
{
	uint32_t n = 0;
	if (!out || max_slots == 0)
		return 0;
	n += ctil_discover_vk(out, max_slots);
	if (n < max_slots)
		n += ctil_discover_amdgpu(out + n, n, max_slots - n);
	if (n < max_slots)
		n += ctil_discover_nv(out + n, n, max_slots - n);
	return n;
}

uint32_t ctil_gpu_probe(uint32_t slot_index, struct ctil_gpu_probe *out, uint32_t max_slots)
{
	uint32_t n = 0;
	if (!out || max_slots == 0)
		return 0;
	n += ctil_probe_vk(slot_index, out, max_slots);
	if (n < max_slots)
		n += ctil_probe_amdgpu(slot_index, out + n, max_slots - n);
	if (n < max_slots)
		n += ctil_probe_nv(slot_index, out + n, max_slots - n);
	return n;
}

#define VK_PIPE_CACHE_CAP 64u

struct vk_pipe_entry {
	uint64_t hash;
	uint32_t word_count;
	uint32_t wg_size;
	uint32_t *words;
	VkShaderModule sm;
	VkPipeline pipe;
};

struct vk_slot_dev {
	int ready;
	uint32_t slot_index;
	uint32_t qfam;
	uint32_t max_groups_x;
	VkDeviceSize max_storage_range;
	VkPhysicalDeviceMemoryProperties mp;
	VkDevice dev;
	VkQueue q;
	VkCommandPool cpool;
	VkCommandBuffer cb;
	VkFence fence;
	VkDescriptorSetLayout sl[3];
	VkPipelineLayout pl;
	VkDescriptorPool dp;
	VkDescriptorSet sets[3];
	VkBuffer b0, b1, bs, stage;
	VkDeviceMemory m0, m1, ms, mstage;
	VkDeviceSize b0_cap, b1_cap, bs_cap, stage_cap;
	void *b0_map, *b1_map, *bs_map, *stage_map;
	int bs_staged;
	int desc_valid;
	PFN_vkDestroyDevice d_destroy;
	PFN_vkGetDeviceQueue d_queue;
	PFN_vkDeviceWaitIdle d_idle;
	PFN_vkCreateCommandPool d_cpool;
	PFN_vkDestroyCommandPool d_dpool;
	PFN_vkAllocateCommandBuffers d_acb;
	PFN_vkResetCommandBuffer d_rcb;
	PFN_vkBeginCommandBuffer d_bcb;
	PFN_vkEndCommandBuffer d_ecb;
	PFN_vkCreateFence d_cfence;
	PFN_vkDestroyFence d_dfence;
	PFN_vkResetFences d_rfences;
	PFN_vkWaitForFences d_wfences;
	PFN_vkQueueSubmit d_submit;
	PFN_vkCreateBuffer d_cbuf;
	PFN_vkDestroyBuffer d_dbuf;
	PFN_vkGetBufferMemoryRequirements d_req;
	PFN_vkAllocateMemory d_amem;
	PFN_vkFreeMemory d_fmem;
	PFN_vkBindBufferMemory d_bind;
	PFN_vkMapMemory d_map;
	PFN_vkUnmapMemory d_unmap;
	PFN_vkCreateDescriptorSetLayout d_cdsl;
	PFN_vkDestroyDescriptorSetLayout d_ddsl;
	PFN_vkCreatePipelineLayout d_cpl;
	PFN_vkDestroyPipelineLayout d_dpl;
	PFN_vkCreateShaderModule d_csm;
	PFN_vkDestroyShaderModule d_dsm;
	PFN_vkCreateComputePipelines d_ccp;
	PFN_vkDestroyPipeline d_dp;
	PFN_vkCreateDescriptorPool d_cdp;
	PFN_vkDestroyDescriptorPool d_ddp;
	PFN_vkAllocateDescriptorSets d_ads;
	PFN_vkUpdateDescriptorSets d_uds;
	PFN_vkCmdBindPipeline d_bindp;
	PFN_vkCmdBindDescriptorSets d_bindds;
	PFN_vkCmdDispatch d_disp;
	PFN_vkCmdDispatchBase d_dispbase; /* NULL below Vulkan 1.1: a batch is one part */
	PFN_vkCmdPipelineBarrier d_bar;
	PFN_vkCmdCopyBuffer d_copy;
	struct vk_pipe_entry pipes[VK_PIPE_CACHE_CAP];
	uint32_t pipe_next;
};

static struct {
	struct vk_session vs;
	int vs_open;
	int probed;
	int atexit_reg;
	uint32_t nslots;
	struct ctil_gpu_slot slots[CTIL_GPU_SLOTS_MAX];
	uint32_t nprobes;
	struct ctil_gpu_probe probes[CTIL_GPU_SLOTS_MAX];
	struct ctil_cpu_probe cpu_probe;
	struct vk_slot_dev devs[CTIL_GPU_SLOTS_MAX];
} g_vk;

static uint64_t fnv1a_64(const uint32_t *w, uint32_t n)
{
	uint64_t h = UINT64_C(14695981039346656037);
	uint32_t i;
	for (i = 0; i < n; i++) {
		h ^= (uint64_t)w[i];
		h *= UINT64_C(1099511628211);
	}
	return h;
}

static void vk_slot_dev_destroy(struct vk_slot_dev *sd)
{
	uint32_t i;
	if (!sd || g_vk_stuck)
		return;
	if (sd->d_idle && sd->dev != VK_NULL_HANDLE)
		sd->d_idle(sd->dev);
	for (i = 0; i < VK_PIPE_CACHE_CAP; i++) {
		if (sd->d_dp && sd->pipes[i].pipe != VK_NULL_HANDLE)
			sd->d_dp(sd->dev, sd->pipes[i].pipe, NULL);
		if (sd->d_dsm && sd->pipes[i].sm != VK_NULL_HANDLE)
			sd->d_dsm(sd->dev, sd->pipes[i].sm, NULL);
		free(sd->pipes[i].words);
	}
	if (sd->d_ddp && sd->dp != VK_NULL_HANDLE)
		sd->d_ddp(sd->dev, sd->dp, NULL);
	if (sd->d_dpl && sd->pl != VK_NULL_HANDLE)
		sd->d_dpl(sd->dev, sd->pl, NULL);
	for (i = 0; i < 3; i++) {
		if (sd->d_ddsl && sd->sl[i] != VK_NULL_HANDLE)
			sd->d_ddsl(sd->dev, sd->sl[i], NULL);
	}
	if (sd->d_unmap) {
		if (sd->b0_map && sd->m0 != VK_NULL_HANDLE)
			sd->d_unmap(sd->dev, sd->m0);
		if (sd->b1_map && sd->m1 != VK_NULL_HANDLE)
			sd->d_unmap(sd->dev, sd->m1);
		if (sd->bs_map && sd->ms != VK_NULL_HANDLE)
			sd->d_unmap(sd->dev, sd->ms);
		if (sd->stage_map && sd->mstage != VK_NULL_HANDLE)
			sd->d_unmap(sd->dev, sd->mstage);
	}
	if (sd->d_dbuf && sd->b0 != VK_NULL_HANDLE)
		sd->d_dbuf(sd->dev, sd->b0, NULL);
	if (sd->d_dbuf && sd->b1 != VK_NULL_HANDLE)
		sd->d_dbuf(sd->dev, sd->b1, NULL);
	if (sd->d_dbuf && sd->bs != VK_NULL_HANDLE)
		sd->d_dbuf(sd->dev, sd->bs, NULL);
	if (sd->d_dbuf && sd->stage != VK_NULL_HANDLE)
		sd->d_dbuf(sd->dev, sd->stage, NULL);
	if (sd->d_fmem && sd->m0 != VK_NULL_HANDLE)
		sd->d_fmem(sd->dev, sd->m0, NULL);
	if (sd->d_fmem && sd->m1 != VK_NULL_HANDLE)
		sd->d_fmem(sd->dev, sd->m1, NULL);
	if (sd->d_fmem && sd->ms != VK_NULL_HANDLE)
		sd->d_fmem(sd->dev, sd->ms, NULL);
	if (sd->d_fmem && sd->mstage != VK_NULL_HANDLE)
		sd->d_fmem(sd->dev, sd->mstage, NULL);
	if (sd->d_dfence && sd->fence != VK_NULL_HANDLE)
		sd->d_dfence(sd->dev, sd->fence, NULL);
	if (sd->d_dpool && sd->cpool != VK_NULL_HANDLE)
		sd->d_dpool(sd->dev, sd->cpool, NULL);
	if (sd->d_destroy && sd->dev != VK_NULL_HANDLE)
		sd->d_destroy(sd->dev, NULL);
	memset(sd, 0, sizeof *sd);
}

static void vk_devs_close_locked(void)
{
	uint32_t i;
	for (i = 0; i < CTIL_GPU_SLOTS_MAX; i++) {
		vk_slot_dev_destroy(&g_vk.devs[i]);
		ro_arena_reset_locked(i, 0);
	}
	if (g_vk.vs_open) {
		vk_session_close(&g_vk.vs);
		g_vk.vs_open = 0;
	}
}

#ifdef GPU_FORKS
static void gpu_devs_close_locked(void)
{
	vk_devs_close_locked();
	amd_devs_close_locked();
}
#endif

static void vk_global_atexit(void)
{
	gpu_lock();
	vk_devs_close_locked();
	amd_global_shutdown_locked();
	nv_global_shutdown_locked();
	g_vk.probed = 0;
	gpu_unlock();
}

static int vk_ensure_session_locked(void)
{
	if (!g_vk.atexit_reg) {
		atexit(vk_global_atexit);
		g_vk.atexit_reg = 1;
	}
	if (!g_vk.vs_open) {
		if (!gpu_fork_guard_locked() || !vk_session_open(&g_vk.vs, "xspe-ctil-rt", CTIL_GPU_SLOTS_MAX))
			return 0;
		g_vk.vs_open = 1;
	}
	return 1;
}

static struct vk_slot_dev *vk_get_slot_dev_locked(uint32_t slot_index)
{
	struct vk_slot_dev *sd;
	VkPhysicalDevice pd;
	VkPhysicalDeviceProperties pp;
	VkPhysicalDeviceFeatures feats, enable_feats;
	VkQueueFamilyProperties qf[32];
	uint32_t nqf = 32, qi, i;
	int have_ded = 0;
	float qprio = 1.0f;
	PFN_vkCreateDevice p_cdev;
	PFN_vkGetDeviceProcAddr p_gdpa;

	if (slot_index >= CTIL_GPU_SLOTS_MAX || g_vk_stuck)
		return NULL;
	sd = &g_vk.devs[slot_index];
	if (sd->ready)
		return sd;
	if (!vk_ensure_session_locked() || slot_index >= g_vk.vs.ndevs)
		return NULL;

	pd = g_vk.vs.pds[slot_index];
	VK_SYM(g_vk.vs.gipa, g_vk.vs.inst, p_cdev, "vkCreateDevice");
	VK_SYM(g_vk.vs.gipa, g_vk.vs.inst, p_gdpa, "vkGetDeviceProcAddr");
	if (!p_cdev || !p_gdpa)
		return NULL;

	memset(sd, 0, sizeof *sd);
	sd->slot_index = slot_index;
	sd->qfam = UINT32_MAX;
	memset(&pp, 0, sizeof pp);
	g_vk.vs.props(pd, &pp);
	sd->max_groups_x = pp.limits.maxComputeWorkGroupCount[0];
	sd->max_storage_range = pp.limits.maxStorageBufferRange;
	g_vk.vs.mem(pd, &sd->mp);
	g_vk.vs.queues(pd, &nqf, qf);
	for (qi = 0; qi < nqf; qi++) {
		if (qf[qi].queueFlags & VK_QUEUE_COMPUTE_BIT) {
			int ded = !(qf[qi].queueFlags & VK_QUEUE_GRAPHICS_BIT);
			if (sd->qfam == UINT32_MAX || (ded && !have_ded)) {
				sd->qfam = qi;
				have_ded = ded;
			}
		}
	}
	if (sd->qfam == UINT32_MAX)
		return NULL;

	memset(&feats, 0, sizeof feats);
	memset(&enable_feats, 0, sizeof enable_feats);
	g_vk.vs.feats(pd, &feats);
	if (feats.shaderInt64)
		enable_feats.shaderInt64 = VK_TRUE;

	{
		VkDeviceQueueCreateInfo qci;
		VkDeviceCreateInfo dci;
		memset(&qci, 0, sizeof qci);
		qci.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
		qci.queueFamilyIndex = sd->qfam;
		qci.queueCount = 1;
		qci.pQueuePriorities = &qprio;
		memset(&dci, 0, sizeof dci);
		dci.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
		dci.queueCreateInfoCount = 1;
		dci.pQueueCreateInfos = &qci;
		if (feats.shaderInt64)
			dci.pEnabledFeatures = &enable_feats;
		if (p_cdev(pd, &dci, NULL, &sd->dev) != VK_SUCCESS || sd->dev == VK_NULL_HANDLE)
			return NULL;
	}

#define DSYM(dst, name)                                 \
	do {                                            \
		union {                                 \
			PFN_vkVoidFunction vf;          \
			__typeof__(dst) fn;             \
		} _u;                                   \
		_u.vf = p_gdpa(sd->dev, name);          \
		dst = _u.fn;                            \
	} while (0)
	DSYM(sd->d_destroy, "vkDestroyDevice");
	DSYM(sd->d_queue, "vkGetDeviceQueue");
	DSYM(sd->d_idle, "vkDeviceWaitIdle");
	DSYM(sd->d_cpool, "vkCreateCommandPool");
	DSYM(sd->d_dpool, "vkDestroyCommandPool");
	DSYM(sd->d_acb, "vkAllocateCommandBuffers");
	DSYM(sd->d_rcb, "vkResetCommandBuffer");
	DSYM(sd->d_bcb, "vkBeginCommandBuffer");
	DSYM(sd->d_ecb, "vkEndCommandBuffer");
	DSYM(sd->d_cfence, "vkCreateFence");
	DSYM(sd->d_dfence, "vkDestroyFence");
	DSYM(sd->d_rfences, "vkResetFences");
	DSYM(sd->d_wfences, "vkWaitForFences");
	DSYM(sd->d_submit, "vkQueueSubmit");
	DSYM(sd->d_cbuf, "vkCreateBuffer");
	DSYM(sd->d_dbuf, "vkDestroyBuffer");
	DSYM(sd->d_req, "vkGetBufferMemoryRequirements");
	DSYM(sd->d_amem, "vkAllocateMemory");
	DSYM(sd->d_fmem, "vkFreeMemory");
	DSYM(sd->d_bind, "vkBindBufferMemory");
	DSYM(sd->d_map, "vkMapMemory");
	DSYM(sd->d_unmap, "vkUnmapMemory");
	DSYM(sd->d_cdsl, "vkCreateDescriptorSetLayout");
	DSYM(sd->d_ddsl, "vkDestroyDescriptorSetLayout");
	DSYM(sd->d_cpl, "vkCreatePipelineLayout");
	DSYM(sd->d_dpl, "vkDestroyPipelineLayout");
	DSYM(sd->d_csm, "vkCreateShaderModule");
	DSYM(sd->d_dsm, "vkDestroyShaderModule");
	DSYM(sd->d_ccp, "vkCreateComputePipelines");
	DSYM(sd->d_dp, "vkDestroyPipeline");
	DSYM(sd->d_cdp, "vkCreateDescriptorPool");
	DSYM(sd->d_ddp, "vkDestroyDescriptorPool");
	DSYM(sd->d_ads, "vkAllocateDescriptorSets");
	DSYM(sd->d_uds, "vkUpdateDescriptorSets");
	DSYM(sd->d_bindp, "vkCmdBindPipeline");
	DSYM(sd->d_bindds, "vkCmdBindDescriptorSets");
	DSYM(sd->d_disp, "vkCmdDispatch");
	if (VK_API_VERSION_MAJOR(pp.apiVersion) > 1 || VK_API_VERSION_MINOR(pp.apiVersion) >= 1)
		DSYM(sd->d_dispbase, "vkCmdDispatchBase");
	DSYM(sd->d_bar, "vkCmdPipelineBarrier");
	DSYM(sd->d_copy, "vkCmdCopyBuffer");
#undef DSYM

	if (!sd->d_destroy || !sd->d_queue || !sd->d_cpool || !sd->d_dpool || !sd->d_acb || !sd->d_rcb ||
	    !sd->d_bcb || !sd->d_ecb || !sd->d_cfence || !sd->d_dfence || !sd->d_rfences || !sd->d_wfences ||
	    !sd->d_submit || !sd->d_cbuf || !sd->d_dbuf || !sd->d_req || !sd->d_amem || !sd->d_fmem ||
	    !sd->d_bind || !sd->d_map || !sd->d_unmap || !sd->d_cdsl || !sd->d_ddsl || !sd->d_cpl ||
	    !sd->d_dpl || !sd->d_csm || !sd->d_dsm || !sd->d_ccp || !sd->d_dp || !sd->d_cdp || !sd->d_ddp ||
	    !sd->d_ads || !sd->d_uds || !sd->d_bindp || !sd->d_bindds || !sd->d_disp)
		goto fail;

	sd->d_queue(sd->dev, sd->qfam, 0, &sd->q);

	{
		VkCommandPoolCreateInfo cpci;
		VkCommandBufferAllocateInfo cbai;
		VkFenceCreateInfo fci;
		VkDescriptorSetLayoutBinding lb[2];
		VkDescriptorSetLayoutCreateInfo dl;
		VkPipelineLayoutCreateInfo pli;
		VkDescriptorPoolSize dps[2];
		VkDescriptorPoolCreateInfo dpci;
		VkDescriptorSetAllocateInfo dsai;

		memset(&cpci, 0, sizeof cpci);
		cpci.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
		cpci.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
		cpci.queueFamilyIndex = sd->qfam;
		if (sd->d_cpool(sd->dev, &cpci, NULL, &sd->cpool) != VK_SUCCESS)
			goto fail;
		memset(&cbai, 0, sizeof cbai);
		cbai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
		cbai.commandPool = sd->cpool;
		cbai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
		cbai.commandBufferCount = 1;
		if (sd->d_acb(sd->dev, &cbai, &sd->cb) != VK_SUCCESS)
			goto fail;
		memset(&fci, 0, sizeof fci);
		fci.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
		if (sd->d_cfence(sd->dev, &fci, NULL, &sd->fence) != VK_SUCCESS)
			goto fail;

		memset(&dl, 0, sizeof dl);
		dl.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
		if (sd->d_cdsl(sd->dev, &dl, NULL, &sd->sl[0]) != VK_SUCCESS)
			goto fail;
		memset(lb, 0, sizeof lb);
		for (i = 0; i < 2; i++) {
			lb[i].binding = i;
			lb[i].descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
			lb[i].descriptorCount = 1;
			lb[i].stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;
		}
		dl.bindingCount = 2;
		dl.pBindings = lb;
		if (sd->d_cdsl(sd->dev, &dl, NULL, &sd->sl[1]) != VK_SUCCESS)
			goto fail;
		lb[0].binding = 0;
		lb[0].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		dl.bindingCount = 1;
		dl.pBindings = lb;
		if (sd->d_cdsl(sd->dev, &dl, NULL, &sd->sl[2]) != VK_SUCCESS)
			goto fail;

		memset(&pli, 0, sizeof pli);
		pli.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
		pli.setLayoutCount = 3;
		pli.pSetLayouts = sd->sl;
		if (sd->d_cpl(sd->dev, &pli, NULL, &sd->pl) != VK_SUCCESS)
			goto fail;

		memset(dps, 0, sizeof dps);
		dps[0].type = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
		dps[0].descriptorCount = 2;
		dps[1].type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		dps[1].descriptorCount = 1;
		memset(&dpci, 0, sizeof dpci);
		dpci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
		dpci.maxSets = 3;
		dpci.poolSizeCount = 2;
		dpci.pPoolSizes = dps;
		if (sd->d_cdp(sd->dev, &dpci, NULL, &sd->dp) != VK_SUCCESS)
			goto fail;

		memset(&dsai, 0, sizeof dsai);
		dsai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
		dsai.descriptorPool = sd->dp;
		dsai.descriptorSetCount = 3;
		dsai.pSetLayouts = sd->sl;
		if (sd->d_ads(sd->dev, &dsai, sd->sets) != VK_SUCCESS)
			goto fail;
	}
	sd->ready = 1;
	return sd;

fail:
	vk_slot_dev_destroy(sd);
	return NULL;
}

static void vk_free_buf_locked(struct vk_slot_dev *sd, VkBuffer *buf, VkDeviceMemory *mem, void **map,
                               VkDeviceSize *cap)
{
	if (map && *map && *mem != VK_NULL_HANDLE) {
		sd->d_unmap(sd->dev, *mem);
		*map = NULL;
	}
	if (*buf != VK_NULL_HANDLE) {
		sd->d_dbuf(sd->dev, *buf, NULL);
		*buf = VK_NULL_HANDLE;
	}
	if (*mem != VK_NULL_HANDLE) {
		sd->d_fmem(sd->dev, *mem, NULL);
		*mem = VK_NULL_HANDLE;
	}
	if (cap)
		*cap = 0;
}

static int vk_try_alloc_buf_locked(struct vk_slot_dev *sd, VkDeviceSize bytes, VkBufferUsageFlags usage,
                                   VkMemoryPropertyFlags want, VkMemoryPropertyFlags avoid, int map_it,
                                   VkBuffer *out_buf, VkDeviceMemory *out_mem, void **out_map)
{
	VkBuffer b = VK_NULL_HANDLE;
	VkDeviceMemory m = VK_NULL_HANDLE;
	void *p = NULL;
	if (!probe_alloc_buf(sd->dev, &sd->mp, bytes, usage, want, avoid, sd->d_cbuf, sd->d_req, sd->d_amem, sd->d_bind,
	                     &b, &m)) {
		if (b != VK_NULL_HANDLE)
			sd->d_dbuf(sd->dev, b, NULL);
		if (m != VK_NULL_HANDLE)
			sd->d_fmem(sd->dev, m, NULL);
		return 0;
	}
	if (map_it) {
		if (sd->d_map(sd->dev, m, 0, VK_WHOLE_SIZE, 0, &p) != VK_SUCCESS || !p) {
			sd->d_dbuf(sd->dev, b, NULL);
			sd->d_fmem(sd->dev, m, NULL);
			return 0;
		}
		if (out_map)
			*out_map = p;
	}
	*out_buf = b;
	*out_mem = m;
	return 1;
}

static int vk_ensure_ubo_locked(struct vk_slot_dev *sd, VkBuffer *buf, VkDeviceMemory *mem, void **map,
                                VkDeviceSize *cap, VkDeviceSize needed)
{
	VkMemoryPropertyFlags hv = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
	if (*buf != VK_NULL_HANDLE && *cap >= needed)
		return 1;
	vk_free_buf_locked(sd, buf, mem, map, cap);
	sd->desc_valid = 0;
	if (!vk_try_alloc_buf_locked(sd, needed, VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT,
	                             VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | hv, 0, 1, buf, mem, map) &&
	    !vk_try_alloc_buf_locked(sd, needed, VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT, hv, 0, 1, buf, mem, map))
		return 0;
	*cap = needed;
	memset(*map, 0, (size_t)needed);
	return 1;
}

static int vk_ensure_ssbo_locked(struct vk_slot_dev *sd, uint32_t slot_index,
                                 VkDeviceSize ssbo_needed, VkDeviceSize stage_needed, int for_resident)
{
	VkMemoryPropertyFlags hv = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
	VkMemoryPropertyFlags cached = hv | VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
	VkBufferUsageFlags dev_usage =
	    VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT;
	VkBufferUsageFlags stg_usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT;
	VkDeviceSize alloc_bytes = ssbo_needed;
	VkDeviceSize stg_bytes = stage_needed > 0 ? stage_needed : ssbo_needed;

	if (sd->bs != VK_NULL_HANDLE && sd->bs_cap >= ssbo_needed) {
		/* SSBO already large enough: preserve VRAM contents! Only grow staging if needed. */
		if (sd->bs_staged && sd->stage_cap < stg_bytes) {
			VkDeviceSize new_stg = stg_bytes;
			if (sd->stage_cap > 0 && new_stg < sd->stage_cap * 2u)
				new_stg = sd->stage_cap * 2u;
			vk_free_buf_locked(sd, &sd->stage, &sd->mstage, &sd->stage_map, &sd->stage_cap);
			if (!vk_try_alloc_buf_locked(sd, new_stg, stg_usage, cached, 0, 1, &sd->stage, &sd->mstage,
			                             &sd->stage_map) &&
			    !vk_try_alloc_buf_locked(sd, new_stg, stg_usage, hv, 0, 1, &sd->stage, &sd->mstage,
			                             &sd->stage_map))
				return 0;
			sd->stage_cap = new_stg;
		}
		if (slot_index < CTIL_GPU_SLOTS_MAX)
			g_ro_arenas[slot_index].ssbo_cap_bytes = (uint64_t)sd->bs_cap;
		return 1;
	}
	if (for_resident && alloc_bytes < CTIL_RO_MIN_SSBO_BYTES) {
		alloc_bytes = CTIL_RO_MIN_SSBO_BYTES;
		if (sd->max_storage_range > 0 && alloc_bytes > sd->max_storage_range)
			alloc_bytes = sd->max_storage_range;
	}
	if (sd->bs_cap > 0 && alloc_bytes < sd->bs_cap * 2u) {
		alloc_bytes = sd->bs_cap * 2u;
		if (sd->max_storage_range > 0 && alloc_bytes > sd->max_storage_range)
			alloc_bytes = sd->max_storage_range;
	}
	if (alloc_bytes < ssbo_needed)
		alloc_bytes = ssbo_needed;
	if (stg_bytes < ssbo_needed && !for_resident)
		stg_bytes = alloc_bytes;
	vk_free_buf_locked(sd, &sd->bs, &sd->ms, &sd->bs_map, &sd->bs_cap);
	vk_free_buf_locked(sd, &sd->stage, &sd->mstage, &sd->stage_map, &sd->stage_cap);
	sd->bs_staged = 0;
	sd->desc_valid = 0;

	/* 1. Zero-copy path for UMA / cached ReBAR: DEVICE_LOCAL + HOST_VISIBLE + HOST_COHERENT + HOST_CACHED */
	if (vk_try_alloc_buf_locked(sd, alloc_bytes, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
	                            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | cached, 0, 1, &sd->bs, &sd->ms,
	                            &sd->bs_map)) {
		sd->bs_cap = alloc_bytes;
		if (slot_index < CTIL_GPU_SLOTS_MAX)
			g_ro_arenas[slot_index].ssbo_cap_bytes = (uint64_t)sd->bs_cap;
		return 1;
	}

	/* 2. Discrete GPU path: DEVICE_LOCAL compute SSBO + persistent HOST_CACHED staging buffer via vkCmdCopyBuffer.
	 *    Keeps shader memory traffic in VRAM (not PCIe GTT) and CPU readback in cached RAM (not uncached BAR). */
	if (sd->d_copy && sd->d_bar) {
		int got_dev = vk_try_alloc_buf_locked(sd, alloc_bytes, dev_usage, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
		                                      VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, 0, &sd->bs, &sd->ms, NULL) ||
		              vk_try_alloc_buf_locked(sd, alloc_bytes, dev_usage, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT,
		                                      0, 0, &sd->bs, &sd->ms, NULL);
		if (got_dev) {
			if (vk_try_alloc_buf_locked(sd, stg_bytes, stg_usage, cached, 0, 1, &sd->stage, &sd->mstage,
			                            &sd->stage_map) ||
			    vk_try_alloc_buf_locked(sd, stg_bytes, stg_usage, hv, 0, 1, &sd->stage, &sd->mstage,
			                            &sd->stage_map)) {
				sd->bs_cap = alloc_bytes;
				sd->stage_cap = stg_bytes;
				sd->bs_staged = 1;
				if (slot_index < CTIL_GPU_SLOTS_MAX)
					g_ro_arenas[slot_index].ssbo_cap_bytes = (uint64_t)sd->bs_cap;
				return 1;
			}
			vk_free_buf_locked(sd, &sd->bs, &sd->ms, &sd->bs_map, &sd->bs_cap);
		}
	}

	/* 3. Fallback: persistently mapped host-visible SSBO (preferring HOST_CACHED) */
	if (vk_try_alloc_buf_locked(sd, alloc_bytes, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, cached, 0, 1, &sd->bs,
	                            &sd->ms, &sd->bs_map) ||
	    vk_try_alloc_buf_locked(sd, alloc_bytes, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, hv, 0, 1, &sd->bs, &sd->ms,
	                            &sd->bs_map)) {
		sd->bs_cap = alloc_bytes;
		if (slot_index < CTIL_GPU_SLOTS_MAX)
			g_ro_arenas[slot_index].ssbo_cap_bytes = (uint64_t)sd->bs_cap;
		return 1;
	}
	return 0;
}

static VkPipeline vk_get_pipeline_locked(struct vk_slot_dev *sd, const uint32_t *code_words,
                                         uint32_t code_word_count, uint32_t wg_size, int *dev_lost)
{
	uint64_t h = fnv1a_64(code_words, code_word_count);
	uint32_t i, slot;
	struct vk_pipe_entry *pe;
	VkShaderModuleCreateInfo smci;
	VkComputePipelineCreateInfo cpci;
	VkSpecializationMapEntry smap;
	VkSpecializationInfo sinfo;
	VkResult vr;

	for (i = 0; i < VK_PIPE_CACHE_CAP; i++) {
		pe = &sd->pipes[i];
		if (pe->pipe != VK_NULL_HANDLE && pe->hash == h && pe->word_count == code_word_count &&
		    pe->wg_size == wg_size && pe->words &&
		    memcmp(pe->words, code_words, (size_t)code_word_count * sizeof(uint32_t)) == 0)
			return pe->pipe;
	}

	slot = sd->pipe_next % VK_PIPE_CACHE_CAP;
	sd->pipe_next = (sd->pipe_next + 1u) % VK_PIPE_CACHE_CAP;
	pe = &sd->pipes[slot];
	if (pe->pipe != VK_NULL_HANDLE)
		sd->d_dp(sd->dev, pe->pipe, NULL);
	if (pe->sm != VK_NULL_HANDLE)
		sd->d_dsm(sd->dev, pe->sm, NULL);
	free(pe->words);
	memset(pe, 0, sizeof *pe);

	pe->words = (uint32_t *)malloc((size_t)code_word_count * sizeof(uint32_t));
	if (!pe->words)
		return VK_NULL_HANDLE;
	memcpy(pe->words, code_words, (size_t)code_word_count * sizeof(uint32_t));

	memset(&smci, 0, sizeof smci);
	smci.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO;
	smci.codeSize = (size_t)code_word_count * sizeof(uint32_t);
	smci.pCode = code_words;
	vr = sd->d_csm(sd->dev, &smci, NULL, &pe->sm);
	if (vr != VK_SUCCESS) {
		if (vr == VK_ERROR_DEVICE_LOST)
			*dev_lost = 1;
		free(pe->words);
		pe->words = NULL;
		return VK_NULL_HANDLE;
	}

	memset(&cpci, 0, sizeof cpci);
	cpci.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
	cpci.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
	cpci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
	cpci.stage.module = pe->sm;
	cpci.stage.pName = "main";
	if (wg_size > 0) {
		memset(&smap, 0, sizeof smap);
		smap.constantID = 0;
		smap.offset = 0;
		smap.size = sizeof(uint32_t);
		memset(&sinfo, 0, sizeof sinfo);
		sinfo.mapEntryCount = 1;
		sinfo.pMapEntries = &smap;
		sinfo.dataSize = sizeof(uint32_t);
		sinfo.pData = &wg_size;
		cpci.stage.pSpecializationInfo = &sinfo;
	}
	cpci.layout = sd->pl;
	if (sd->d_dispbase)
		cpci.flags = VK_PIPELINE_CREATE_DISPATCH_BASE_BIT;
	vr = sd->d_ccp(sd->dev, VK_NULL_HANDLE, 1, &cpci, NULL, &pe->pipe);
	if (vr != VK_SUCCESS) {
		if (vr == VK_ERROR_DEVICE_LOST)
			*dev_lost = 1;
		sd->d_dsm(sd->dev, pe->sm, NULL);
		pe->sm = VK_NULL_HANDLE;
		free(pe->words);
		pe->words = NULL;
		return VK_NULL_HANDLE;
	}
	pe->hash = h;
	pe->word_count = code_word_count;
	pe->wg_size = wg_size;
	return pe->pipe;
}

static int gpudisp_exec_cached(uint32_t slot_index, const uint32_t *code_words, uint32_t code_word_count,
                               uint32_t wg_size, const uint32_t *u0_words, uint32_t u0_word_count,
                               uint32_t *buf_words, uint32_t buf_word_count, uint32_t readback_word_count,
                               uint32_t ssbo_min_words, const struct ctil_gpu_ro_upload *ro_uploads,
                               uint32_t nro_uploads, uint32_t groups_x, uint32_t groups_y, uint32_t groups_z,
                               uint64_t est_ns, uint64_t most_ns)
{
	struct vk_slot_dev *sd;
	VkPipeline pipe;
	VkDeviceSize u0_bytes, u1_bytes = 64u, buf_bytes, rb_bytes, ssbo_needed, stage_needed;
	VkDescriptorBufferInfo dbi[3];
	VkWriteDescriptorSet w[3];
	VkCommandBufferBeginInfo cbbi;
	VkSubmitInfo si;
	void *mapped = NULL;
	uint32_t gy = groups_y ? groups_y : 1u;
	uint32_t gz = groups_z ? groups_z : 1u;
	uint32_t rb_words = (readback_word_count > 0 && readback_word_count < buf_word_count)
	                        ? readback_word_count
	                        : buf_word_count;
	uint32_t k, g0, part;
	int dev_lost = 0, ok = 0;
	VkResult vr;

	if (!code_words || code_word_count == 0 || !buf_words || buf_word_count == 0 || groups_x == 0)
		return 0;
	if (nro_uploads > CTIL_RO_CACHE_MAX)
		return 0;
	u0_bytes = (u0_words && u0_word_count > 0) ? (VkDeviceSize)u0_word_count * sizeof(uint32_t) : (VkDeviceSize)64u;
	buf_bytes = (VkDeviceSize)buf_word_count * sizeof(uint32_t);
	rb_bytes = (VkDeviceSize)rb_words * sizeof(uint32_t);
	ssbo_needed = buf_bytes;
	if (ssbo_min_words > 0 && (VkDeviceSize)ssbo_min_words * sizeof(uint32_t) > ssbo_needed)
		ssbo_needed = (VkDeviceSize)ssbo_min_words * sizeof(uint32_t);
	stage_needed = buf_bytes;
	for (k = 0; k < nro_uploads; k++) {
		VkDeviceSize eb = (VkDeviceSize)(ro_uploads[k].vram_word_off + ro_uploads[k].word_count) * sizeof(uint32_t);
		if (eb > ssbo_needed)
			ssbo_needed = eb;
		stage_needed += (VkDeviceSize)ro_uploads[k].word_count * sizeof(uint32_t);
	}

	gpu_lock();
	sd = vk_get_slot_dev_locked(slot_index);
	if (!sd)
		goto out;
	if (sd->max_groups_x > 0 && groups_x > sd->max_groups_x)
		goto out;
	if (sd->max_storage_range > 0 && ssbo_needed > (VkDeviceSize)sd->max_storage_range)
		goto out;
	if (!vk_ensure_ubo_locked(sd, &sd->b0, &sd->m0, &sd->b0_map, &sd->b0_cap, u0_bytes) ||
	    !vk_ensure_ubo_locked(sd, &sd->b1, &sd->m1, &sd->b1_map, &sd->b1_cap, u1_bytes) ||
	    !vk_ensure_ssbo_locked(sd, slot_index, ssbo_needed, stage_needed, ssbo_min_words > 0 || nro_uploads > 0))
		goto out;

	if (u0_words && u0_word_count > 0)
		memcpy(sd->b0_map, u0_words, (size_t)u0_bytes);
	else
		memset(sd->b0_map, 0, (size_t)u0_bytes);

	mapped = sd->bs_staged ? sd->stage_map : sd->bs_map;
	if (!mapped)
		goto out;
	memcpy(mapped, buf_words, (size_t)buf_bytes);
	if (sd->bs_staged) {
		VkDeviceSize stg_off = buf_bytes;
		for (k = 0; k < nro_uploads; k++) {
			ro_pack_upload((uint32_t *)((uint8_t *)sd->stage_map + stg_off), &ro_uploads[k]);
			stg_off += (VkDeviceSize)ro_uploads[k].word_count * sizeof(uint32_t);
		}
	} else {
		for (k = 0; k < nro_uploads; k++)
			ro_pack_upload((uint32_t *)sd->bs_map + ro_uploads[k].vram_word_off, &ro_uploads[k]);
	}

	pipe = vk_get_pipeline_locked(sd, code_words, code_word_count, wg_size, &dev_lost);
	if (pipe == VK_NULL_HANDLE)
		goto out;

	if (!sd->desc_valid) {
		memset(dbi, 0, sizeof dbi);
		dbi[0].buffer = sd->b0;
		dbi[0].range = sd->b0_cap;
		dbi[1].buffer = sd->b1;
		dbi[1].range = sd->b1_cap;
		dbi[2].buffer = sd->bs;
		dbi[2].range = sd->bs_cap;
		memset(w, 0, sizeof w);
		w[0].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w[0].dstSet = sd->sets[1];
		w[0].dstBinding = 0;
		w[0].descriptorCount = 1;
		w[0].descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
		w[0].pBufferInfo = &dbi[0];
		w[1].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w[1].dstSet = sd->sets[1];
		w[1].dstBinding = 1;
		w[1].descriptorCount = 1;
		w[1].descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
		w[1].pBufferInfo = &dbi[1];
		w[2].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w[2].dstSet = sd->sets[2];
		w[2].dstBinding = 0;
		w[2].descriptorCount = 1;
		w[2].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		w[2].pBufferInfo = &dbi[2];
		sd->d_uds(sd->dev, 3, w, 0, NULL);
		sd->desc_valid = 1;
	}

	/* the batch in parts, each short enough for a device that draws the screen too: the first by the price, the next by the
	 * time that the one before took */
	part = groups_x;
	if (sd->d_dispbase && est_ns > g_gpu_part_ns)
		part = (uint32_t)(((uint64_t)groups_x * g_gpu_part_ns) / est_ns);
	if (part == 0)
		part = 1;
	g_last_vk_exec_ns = g_gpu_long_ns = 0;
	for (g0 = 0; g0 < groups_x;) {
		if (part > groups_x - g0 || !sd->d_dispbase)
			part = groups_x - g0;
		sd->d_rcb(sd->cb, 0);
		memset(&cbbi, 0, sizeof cbbi);
		cbbi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
		if (sd->d_bcb(sd->cb, &cbbi) != VK_SUCCESS)
			goto out;
		if (g0 > 0) { /* what the part before wrote (the counter of the groups, a store) */
			VkMemoryBarrier mb;
			memset(&mb, 0, sizeof mb);
			mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
			mb.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
			mb.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
			sd->d_bar(sd->cb, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 1, &mb, 0,
			          NULL, 0, NULL);
		} else if (sd->bs_staged) {
			VkBufferCopy regs[1u + CTIL_RO_CACHE_MAX];
			VkMemoryBarrier mb;
			VkDeviceSize stg_off = buf_bytes;
			memset(&regs[0], 0, sizeof regs[0]);
			regs[0].srcOffset = 0;
			regs[0].dstOffset = 0;
			regs[0].size = buf_bytes;
			for (k = 0; k < nro_uploads; k++) {
				VkDeviceSize rbytes = (VkDeviceSize)ro_uploads[k].word_count * sizeof(uint32_t);
				memset(&regs[1u + k], 0, sizeof regs[1u + k]);
				regs[1u + k].srcOffset = stg_off;
				regs[1u + k].dstOffset = (VkDeviceSize)ro_uploads[k].vram_word_off * sizeof(uint32_t);
				regs[1u + k].size = rbytes;
				stg_off += rbytes;
			}
			sd->d_copy(sd->cb, sd->stage, sd->bs, 1u + nro_uploads, regs);
			memset(&mb, 0, sizeof mb);
			mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
			mb.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
			mb.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
			sd->d_bar(sd->cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 1, &mb, 0,
			          NULL, 0, NULL);
		}
		sd->d_bindp(sd->cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
		sd->d_bindds(sd->cb, VK_PIPELINE_BIND_POINT_COMPUTE, sd->pl, 0, 3, sd->sets, 0, NULL);
		if (sd->d_dispbase)
			sd->d_dispbase(sd->cb, g0, 0, 0, part, gy, gz);
		else
			sd->d_disp(sd->cb, part, gy, gz);
		if (sd->bs_staged && g0 + part == groups_x) {
			VkBufferCopy reg;
			VkMemoryBarrier mb;
			memset(&mb, 0, sizeof mb);
			mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
			mb.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
			mb.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
			sd->d_bar(sd->cb, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &mb, 0,
			          NULL, 0, NULL);
			memset(&reg, 0, sizeof reg);
			reg.size = rb_bytes;
			sd->d_copy(sd->cb, sd->bs, sd->stage, 1, &reg);
			memset(&mb, 0, sizeof mb);
			mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
			mb.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
			mb.dstAccessMask = VK_ACCESS_HOST_READ_BIT;
			sd->d_bar(sd->cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &mb, 0, NULL, 0,
			          NULL);
		}
		if (sd->d_ecb(sd->cb) != VK_SUCCESS)
			goto out;

		memset(&si, 0, sizeof si);
		si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
		si.commandBufferCount = 1;
		si.pCommandBuffers = &sd->cb;
		sd->d_rfences(sd->dev, 1, &sd->fence);
		{
			int proc_lk = gpu_proc_lock_acquire();
			uint64_t t_sub0 = probe_now_ns();
			vr = sd->d_submit(sd->q, 1, &si, sd->fence);
			if (vr != VK_SUCCESS) {
				gpu_proc_lock_release(proc_lk);
				if (vr == VK_ERROR_DEVICE_LOST)
					dev_lost = 1;
				goto out;
			}
			vr = vk_wait(sd->d_wfences, sd->dev, &sd->fence);
			gpu_proc_lock_release(proc_lk);
			if (vr != VK_SUCCESS) {
				if (vr == VK_ERROR_DEVICE_LOST)
					dev_lost = 1;
				goto out;
			}
			{
				uint64_t t_sub1 = probe_now_ns(), took = t_sub1 > t_sub0 ? (t_sub1 - t_sub0) : 0;
				uint64_t next = took > 0 ? ((uint64_t)part * g_gpu_part_ns) / took : UINT64_C(4) * part;
				g_last_vk_exec_ns += took;
				if (took > most_ns && g0 + part < groups_x) {
					/* the time is in each iteration, not in their count: smaller parts would only add up */
					g_gpu_long_ns = took;
					goto out;
				}
				g0 += part;
				part = next > UINT64_C(4) * part ? 4u * part : next > 0 ? (uint32_t)next : 1u;
			}
		}
	}

	memcpy(buf_words, mapped, (size_t)rb_bytes);
	ok = 1;

out:
	if (g_vk_stuck) {
		for (k = 0; k < g_vk.nprobes; k++) /* no price takes them again */
			for (g0 = 0; g0 < g_vk.nslots; g0++)
				if (g_vk.slots[g0].index == g_vk.probes[k].index &&
				    (!g_vk.slots[g0].backend || !strcmp(g_vk.slots[g0].backend, "vk")))
					g_vk.probes[k].ok = 0;
	} else if (dev_lost && sd) {
		vk_slot_dev_destroy(sd);
		ro_arena_reset_locked(slot_index, 0);
	}
	gpu_unlock();
#ifdef __FreeBSD__
	if (g_fbsd_gpu_sig != 0) {
		vk_global_atexit();
		fbsd_gpu_raise_if_signaled();
	}
#endif
	return ok;
}

static const struct ctil_gpu_backend_ops *gpu_find_backend_locked(const char *backend);

static int gpudisp_ensure_probed_locked(int allow_probe, struct ctil_gpu_slot **slots_out, uint32_t *nslots_out,
                                        struct ctil_gpu_probe **probes_out, uint32_t *nprobes_out,
                                        struct ctil_cpu_probe *cpu_out)
{
	if (!g_vk.probed && allow_probe) {
		if (!g_vk.atexit_reg) {
			atexit(vk_global_atexit);
			g_vk.atexit_reg = 1;
		}
		g_vk.nslots = ctil_gpu_discover(g_vk.slots, CTIL_GPU_SLOTS_MAX);
		if (g_vk.nslots > 0)
			g_vk.nprobes = ctil_gpu_probe(UINT32_MAX, g_vk.probes, CTIL_GPU_SLOTS_MAX);
		ctil_cpu_probe(&g_vk.cpu_probe);
		g_vk.probed = 1;
	}
	if (slots_out)
		*slots_out = g_vk.probed ? g_vk.slots : NULL;
	if (nslots_out)
		*nslots_out = g_vk.probed ? g_vk.nslots : 0u;
	if (probes_out)
		*probes_out = g_vk.probed ? g_vk.probes : NULL;
	if (nprobes_out)
		*nprobes_out = g_vk.probed ? g_vk.nprobes : 0u;
	if (cpu_out) {
		if (g_vk.probed)
			*cpu_out = g_vk.cpu_probe;
		else
			memset(cpu_out, 0, sizeof *cpu_out);
	}
	return g_vk.probed ? 1 : 0;
}

/* the slot of least whole-batch price (probe_batch_fs) for N iterations of OPS operations, XFER_BYTES copied, among
 * those that can run the kernel KD (a backend and a blob for it, shaderInt64 and OpSRem as it needs) */
static int gpudisp_get_cached_slot(const struct ctil_gpu_kernel_desc *kd, uint32_t n, uint64_t ops, uint64_t xfer_bytes,
                                   struct ctil_gpu_slot *slot_out, struct ctil_gpu_probe *probe_out,
                                   struct ctil_cpu_probe *cpu_out)
{
	uint32_t i, j;
	int best = -1;
	const struct ctil_gpu_slot *best_sl = NULL;
	uint64_t best_fs = UINT64_MAX;

	gpu_lock();
	(void)gpudisp_ensure_probed_locked(1, NULL, NULL, NULL, NULL, cpu_out);

	for (i = 0; i < g_vk.nprobes; i++) {
		uint32_t idx = g_vk.probes[i].index;
		const struct ctil_gpu_slot *sl = NULL;
		const char *bname;
		const struct ctil_gpu_kernel_blob *blob;
		uint64_t fs;
		if (!g_vk.probes[i].ok || g_vk.probes[i].lane_fs == 0)
			continue;
		for (j = 0; j < g_vk.nslots; j++) {
			if (g_vk.slots[j].index == idx) {
				sl = &g_vk.slots[j];
				break;
			}
		}
		if (!sl || sl->shadowed || sl->compute_queues == 0 || (g_force_slot != UINT32_MAX && idx != g_force_slot))
			continue;
		bname = sl->backend ? sl->backend : "vk";
		if (!gpu_find_backend_locked(bname))
			continue;
		blob = kd ? ctil_gpu_find_blob(kd, bname) : NULL;
		if (kd && !blob)
			continue;
		if (blob ? (blob->needs_int64 && !sl->int64_ok) : (kd && kd->needs_int64 && !sl->int64_ok))
			continue;
		if (blob ? (!blob->ban_opsrem_ok && sl->ban_opsrem) : (kd && !kd->ban_opsrem_ok && sl->ban_opsrem))
			continue;
		fs = probe_batch_fs(&g_vk.probes[i], n, ops, kd ? kdesc_xfer_bytes_locked(idx, kd, n) : xfer_bytes);
		if (best < 0 || fs < best_fs) {
			best = (int)i;
			best_sl = sl;
			best_fs = fs;
		}
	}
	if (best >= 0 && best_sl) {
		if (probe_out)
			*probe_out = g_vk.probes[best];
		if (slot_out)
			*slot_out = *best_sl;
	}
	gpu_unlock();
	return best >= 0 ? 1 : 0;
}

int ctil_gpu_dispatch(const struct ctil_gpu_dispatch_desc *desc)
{
	if (!desc || !desc->code || desc->code_bytes < 4u || (desc->code_bytes & 3u) != 0)
		return 0;
	return gpudisp_exec_cached(desc->slot_index, (const uint32_t *)desc->code,
	                           desc->code_bytes / (uint32_t)sizeof(uint32_t), 0,
	                           desc->u0_words, desc->u0_word_count,
	                           desc->buf_words, desc->buf_word_count, 0u, 0u, NULL, 0u,
	                           desc->groups_x, desc->groups_y, desc->groups_z, 0u, UINT64_MAX);
}

#else

uint32_t ctil_gpu_discover(struct ctil_gpu_slot *out, uint32_t max_slots)
{
	uint32_t n = 0;
	if (!out || max_slots == 0)
		return 0;
	n += ctil_discover_amdgpu(out, 0u, max_slots);
	if (n < max_slots)
		n += ctil_discover_nv(out + n, n, max_slots - n);
	return n;
}

uint32_t ctil_gpu_probe(uint32_t slot_index, struct ctil_gpu_probe *out, uint32_t max_slots)
{
	uint32_t n = 0;
	if (!out || max_slots == 0)
		return 0;
	n += ctil_probe_amdgpu(slot_index, out, max_slots);
	if (n < max_slots)
		n += ctil_probe_nv(slot_index, out + n, max_slots - n);
	return n;
}

int ctil_gpu_dispatch(const struct ctil_gpu_dispatch_desc *desc)
{
	(void)desc;
	return 0;
}

static const struct ctil_gpu_backend_ops *gpu_find_backend_locked(const char *backend);

static int gpudisp_ensure_probed_locked(int allow_probe, struct ctil_gpu_slot **slots_out, uint32_t *nslots_out,
                                        struct ctil_gpu_probe **probes_out, uint32_t *nprobes_out,
                                        struct ctil_cpu_probe *cpu_out)
{
	static int cpu_done = 0;
	static struct ctil_cpu_probe cpu_cached;
	if (!cpu_done && allow_probe) {
		ctil_cpu_probe(&cpu_cached);
		cpu_done = 1;
	}
	if (slots_out)
		*slots_out = NULL;
	if (nslots_out)
		*nslots_out = 0u;
	if (probes_out)
		*probes_out = NULL;
	if (nprobes_out)
		*nprobes_out = 0u;
	if (cpu_out) {
		if (cpu_done)
			*cpu_out = cpu_cached;
		else
			memset(cpu_out, 0, sizeof *cpu_out);
	}
	return cpu_done;
}

static int gpudisp_get_cached_slot(const struct ctil_gpu_kernel_desc *kd, uint32_t n, uint64_t ops, uint64_t xfer_bytes,
                                   struct ctil_gpu_slot *slot_out, struct ctil_gpu_probe *probe_out,
                                   struct ctil_cpu_probe *cpu_out)
{
	(void)kd;
	(void)n;
	(void)ops;
	(void)xfer_bytes;
	(void)slot_out;
	(void)probe_out;
	if (cpu_out)
		memset(cpu_out, 0, sizeof *cpu_out);
	return 0;
}

#ifdef GPU_FORKS
static void gpu_devs_close_locked(void)
{
	uint32_t i;
	amd_devs_close_locked();
	for (i = 0; i < CTIL_GPU_SLOTS_MAX; i++)
		ro_arena_reset_locked(i, 0);
}
#endif

static int gpudisp_exec_cached(uint32_t slot_index, const uint32_t *code_words, uint32_t code_word_count,
                               uint32_t wg_size, const uint32_t *u0_words, uint32_t u0_word_count,
                               uint32_t *buf_words, uint32_t buf_word_count, uint32_t readback_word_count,
                               uint32_t ssbo_min_words, const struct ctil_gpu_ro_upload *ro_uploads,
                               uint32_t nro_uploads, uint32_t groups_x, uint32_t groups_y, uint32_t groups_z,
                               uint64_t est_ns, uint64_t most_ns)
{
	(void)est_ns;
	(void)most_ns;
	(void)slot_index;
	(void)code_words;
	(void)code_word_count;
	(void)wg_size;
	(void)u0_words;
	(void)u0_word_count;
	(void)buf_words;
	(void)buf_word_count;
	(void)readback_word_count;
	(void)ssbo_min_words;
	(void)ro_uploads;
	(void)nro_uploads;
	(void)groups_x;
	(void)groups_y;
	(void)groups_z;
	return 0;
}

#endif

static struct ctil_gpu_stats g_gpu_stats;
static int g_gpu_force_fail = 0;
static int g_gpu_force_gpu = 0;
static int g_gpu_fallback_logged = 0;

#define CTIL_GPU_BACKENDS_MAX 16
static const struct ctil_gpu_backend_ops *g_gpu_backends[CTIL_GPU_BACKENDS_MAX];
static uint32_t g_gpu_nbackends = 0;
static int g_gpu_vk_registered = 0;

struct vk_launch_handle {
	struct ctil_gpu_launch_req req;
	int executed;
};

static int vk_backend_upload(void **handle, const struct ctil_gpu_launch_req *req)
{
	struct vk_launch_handle *h;
	if (!handle || !req || !req->blob || !req->blob->code || req->blob->code_bytes < 4u)
		return 0;
	h = (struct vk_launch_handle *)calloc(1, sizeof *h);
	if (!h)
		return 0;
	h->req = *req;
	*handle = h;
	return 1;
}

static int vk_backend_launch(void *handle, const struct ctil_gpu_launch_req *req)
{
	struct vk_launch_handle *h = (struct vk_launch_handle *)handle;
	const uint32_t *spv;
	uint32_t words;
	if (!h || !req || !req->blob || !req->blob->code)
		return 0;
	spv = (const uint32_t *)req->blob->code;
	words = req->blob->code_bytes / 4u;
	if (!gpudisp_exec_cached(req->slot_index, spv, words, req->wg_size,
	                         req->u0_words, req->u0_word_count,
	                         req->buf_words, req->buf_word_count, req->readback_word_count,
	                         req->ssbo_min_words, req->ro_uploads, req->nro_uploads,
	                         req->groups_x, req->groups_y, req->groups_z, req->est_ns, req->most_ns))
		return 0;
	h->executed = 1;
	return 1;
}

static int vk_backend_readback(void *handle, struct ctil_gpu_launch_req *req)
{
	struct vk_launch_handle *h = (struct vk_launch_handle *)handle;
	(void)req;
	return h && h->executed ? 1 : 0;
}

static uint32_t vk_backend_counter(void *handle, const struct ctil_gpu_launch_req *req)
{
	(void)handle;
	return (req && req->buf_words && req->buf_word_count > 0) ? req->buf_words[0] : 0u;
}

static void vk_backend_finish(void *handle)
{
	free(handle);
}

static const struct ctil_gpu_backend_ops g_vk_backend_ops = {
	"vk",
	vk_backend_upload,
	vk_backend_launch,
	vk_backend_readback,
	vk_backend_counter,
	vk_backend_finish
};

static void gpu_ensure_default_backends_locked(void)
{
	if (!g_gpu_vk_registered) {
		g_gpu_vk_registered = 1;
		if (g_gpu_nbackends < CTIL_GPU_BACKENDS_MAX)
			g_gpu_backends[g_gpu_nbackends++] = &g_vk_backend_ops;
#ifdef CTIL_HAVE_AMDGPU_DRM
		if (g_gpu_nbackends < CTIL_GPU_BACKENDS_MAX)
			g_gpu_backends[g_gpu_nbackends++] = &g_amdgpu_backend_ops;
		if (g_gpu_nbackends < CTIL_GPU_BACKENDS_MAX)
			g_gpu_backends[g_gpu_nbackends++] = &g_amdgpu_gfx9_backend_ops;
#endif
#if defined(_WIN32) && !defined(CTIL_NO_GPU) && !defined(__XCC__) && !defined(__xspe_cc__)
		if (g_gpu_nbackends < CTIL_GPU_BACKENDS_MAX)
			g_gpu_backends[g_gpu_nbackends++] = &g_nv_backend_ops;
#endif
	}
}

static const struct ctil_gpu_backend_ops *gpu_find_backend_locked(const char *backend)
{
	uint32_t i;
	gpu_ensure_default_backends_locked();
	if (!backend)
		return NULL;
	for (i = 0; i < g_gpu_nbackends; i++) {
		if (g_gpu_backends[i] && g_gpu_backends[i]->backend &&
		    strcmp(g_gpu_backends[i]->backend, backend) == 0)
			return g_gpu_backends[i];
	}
	return NULL;
}

int ctil_gpu_register_backend(const struct ctil_gpu_backend_ops *ops)
{
	uint32_t i;
	if (!ops || !ops->backend || !ops->launch)
		return 0;
	gpu_lock();
	gpu_ensure_default_backends_locked();
	for (i = 0; i < g_gpu_nbackends; i++) {
		if (g_gpu_backends[i] && g_gpu_backends[i]->backend &&
		    strcmp(g_gpu_backends[i]->backend, ops->backend) == 0) {
			g_gpu_backends[i] = ops;
			gpu_unlock();
			return 1;
		}
	}
	if (g_gpu_nbackends >= CTIL_GPU_BACKENDS_MAX) {
		gpu_unlock();
		return 0;
	}
	g_gpu_backends[g_gpu_nbackends++] = ops;
	gpu_unlock();
	return 1;
}

const struct ctil_gpu_backend_ops *ctil_gpu_find_backend(const char *backend)
{
	const struct ctil_gpu_backend_ops *ops;
	gpu_lock();
	ops = gpu_find_backend_locked(backend);
	gpu_unlock();
	return ops;
}

const struct ctil_gpu_kernel_blob *ctil_gpu_find_blob(const struct ctil_gpu_kernel_desc *kdesc, const char *backend)
{
	uint32_t i;
	if (!kdesc || !backend || !kdesc->blobs)
		return NULL;
	for (i = 0; i < kdesc->nblobs; i++) {
		const struct ctil_gpu_kernel_blob *b = &kdesc->blobs[i];
		if (b->backend && b->code && b->code_bytes > 0 && strcmp(b->backend, backend) == 0)
			return b;
	}
	return NULL;
}

static void gpu_log_fallback_once(const char *reason)
{
	gpu_lock();
	g_gpu_stats.cpu_fallbacks++;
	if (!g_gpu_fallback_logged) {
		g_gpu_fallback_logged = 1;
		fprintf(stderr, "ctil: GPU dispatch fallback to CPU (%s)\n", reason);
	}
	gpu_unlock();
}

static void pack_kernel_args(uint32_t *dst, const void *ctx, const struct ctil_gpu_kernel_desc *kd,
                             const uint32_t *buf_byte_offs)
{
	uint32_t pos = 0, i;
	const uint8_t *base = (const uint8_t *)ctx;
	for (i = 0; i < kd->nscalars; i++) {
		const struct ctil_gpu_scalar_desc *sc = &kd->scalars[i];
		const uint8_t *p = sc->addr ? (const uint8_t *)sc->addr : base ? base + sc->ctx_off : NULL;
		if (!p) {
			dst[pos++] = 0;
			if (sc->size_bytes == 8)
				dst[pos++] = 0;
			continue;
		}
		if (sc->size_bytes == 1) {
			dst[pos++] = sc->signed_val ? (uint32_t)(int32_t)*(const int8_t *)p
			                            : (uint32_t)*(const uint8_t *)p;
		} else if (sc->size_bytes == 2) {
			int16_t s16 = 0;
			uint16_t u16 = 0;
			if (sc->signed_val) {
				memcpy(&s16, p, 2);
				dst[pos++] = (uint32_t)(int32_t)s16;
			} else {
				memcpy(&u16, p, 2);
				dst[pos++] = (uint32_t)u16;
			}
		} else if (sc->size_bytes == 8) {
			uint64_t v64 = 0;
			memcpy(&v64, p, 8);
			dst[pos++] = (uint32_t)(v64 & UINT64_C(0xFFFFFFFF));
			dst[pos++] = (uint32_t)(v64 >> 32);
		} else {
			uint32_t v32 = 0;
			memcpy(&v32, p, 4);
			dst[pos++] = v32;
		}
	}
	for (i = 0; i < kd->nbufs; i++)
		dst[pos++] = buf_byte_offs[i];
}

static int g_gpu_stats_on;

void ctil_gpu_stats_say(void)
{
	const struct ctil_gpu_stats *s = &g_gpu_stats;
	/* a worker that no loop asked says nothing; ctil itself says so */
	if (!g_gpu_stats_on || (g_gpu_stats_on == 2 && s->gpu_dispatches + s->cpu_fallbacks + s->cpu_priced_skips + s->trap_fallbacks +
	                        s->long_fallbacks + s->small_skips + s->no_device_skips == 0))
		return;
	fprintf(stderr, "ctil: GPU: %llu batches taken from it (last on %s), %.3f s there and back; on the CPU %llu too small to ask, "
	        "%llu with no device priced, %llu for the price, %llu too long, %llu trapped, %llu failed\n",
	        (unsigned long long)s->gpu_dispatches, s->last_backend ? s->last_backend : "none", (double)s->device_ns / 1e9,
	        (unsigned long long)s->small_skips, (unsigned long long)s->no_device_skips, (unsigned long long)s->cpu_priced_skips,
	        (unsigned long long)s->long_fallbacks, (unsigned long long)s->trap_fallbacks, (unsigned long long)s->cpu_fallbacks);
	fflush(stderr);
}

#ifdef GPU_FORKS
/* a worker says its own, not what ctil did before it */
static void gpu_stats_child(void) { memset(&g_gpu_stats, 0, sizeof g_gpu_stats); g_gpu_stats_on = 2; }
#endif

void ctil_gpu_stats_on(void)
{
	g_gpu_stats_on = 1;
	atexit(ctil_gpu_stats_say);
#ifdef GPU_FORKS
	(void)pthread_atfork(NULL, NULL, gpu_stats_child);
#endif
}

void ctil_gpu_get_stats(struct ctil_gpu_stats *out)
{
	if (!out)
		return;
	gpu_lock();
	*out = g_gpu_stats;
	gpu_unlock();
}

static void rt_clear_obs_locked(void);

void ctil_gpu_reset_stats(void)
{
	uint32_t i;
	gpu_lock();
	memset(&g_gpu_stats, 0, sizeof g_gpu_stats);
	rt_clear_obs_locked();
	for (i = 0; i < CTIL_GPU_SLOTS_MAX; i++)
		ro_arena_reset_locked(i, 1);
	gpu_unlock();
}

void ctil_gpu_force_fail(int fail)
{
	gpu_lock();
	g_gpu_force_fail = fail;
	gpu_unlock();
}

static void (*g_dispatch_log)(uint32_t, uint64_t, uint32_t, uint64_t);

void ctil_gpu_force_slot(uint32_t index)
{
	gpu_lock();
	g_force_slot = index;
	gpu_unlock();
}

void ctil_gpu_set_dispatch_log(void (*fn)(uint32_t slot, uint64_t key, uint32_t n, uint64_t exec_fs))
{
	gpu_lock();
	g_dispatch_log = fn;
	gpu_unlock();
}

void ctil_gpu_force_gpu(int on)
{
	gpu_lock();
	g_gpu_force_gpu = on;
	gpu_unlock();
}

/* ---- Runtime passplan calibration cache & adaptive per-kernel observations (Phase 1.5 ruling 2(b)) ---- */
#define CTIL_RT_KERNELS_MAX 128

struct ctil_rt_kernel_cal {
	uint32_t slot;
	uint64_t key;
	uint64_t lat_fs;
	uint64_t per_fs;
	uint32_t obs_n;
	uint8_t from_file;
};

struct ctil_rt_cal_state {
	int loaded;
	uint64_t cpu_cycle_fs;
	uint64_t step_fs;
	uint32_t wg_size;
	struct ctil_rt_domain slots[CTIL_GPU_SLOTS_MAX];
	char slot_backends[CTIL_GPU_SLOTS_MAX][24];
	uint32_t nslots;
	struct ctil_rt_kernel_cal kernels[CTIL_RT_KERNELS_MAX];
	uint32_t nkernels;
};

static struct ctil_rt_cal_state g_rt_cal;

static void rt_clear_obs_locked(void)
{
	uint32_t i, j;
	for (i = 0, j = 0; i < g_rt_cal.nkernels; i++)
		if (g_rt_cal.kernels[i].from_file)
			g_rt_cal.kernels[j++] = g_rt_cal.kernels[i];
	g_rt_cal.nkernels = j;
}

static uint64_t rt_probe_mbps(const struct ctil_gpu_probe *p)
{
	if (!p)
		return 0;
	if (p->copy_mbps > 0 && p->stage_mbps > 0)
		return (p->copy_mbps * p->stage_mbps) / (p->copy_mbps + p->stage_mbps);
	return p->copy_mbps > 0 ? p->copy_mbps : p->stage_mbps;
}

static uint64_t rt_mc_to_fs(uint64_t mc, uint64_t cycle_fs)
{
	uint64_t q = mc / UINT64_C(1000);
	uint64_t r = mc % UINT64_C(1000);
	uint64_t hi = sat_mul_u64(q, cycle_fs);
	uint64_t lo = (r * cycle_fs) / UINT64_C(1000);
	uint64_t tot = (hi + lo < hi) ? UINT64_MAX : hi + lo;
	return tot ? tot : UINT64_C(1);
}

static uint64_t rt_xfer_fs(uint64_t xfer_bytes, uint64_t mbps)
{
	if (xfer_bytes == 0 || mbps == 0)
		return 0;
	return sat_mul_u64(xfer_bytes, UINT64_C(1000000000)) / mbps;
}

static uint64_t rt_kdesc_key(const struct ctil_gpu_kernel_desc *kd, const char *backend)
{
	const struct ctil_gpu_kernel_blob *kb = kd ? ctil_gpu_find_blob(kd, backend ? backend : "vk") : NULL;
	if (!kb || !kb->code || kb->code_bytes < 4u)
		return 0;
	return ctil_gpu_kernel_key((const uint32_t *)kb->code, kb->code_bytes / 4u);
}

/* the times of the kernel KEY on SLOT: the calibration file's, or, SEEN, those that this run's dispatches took */
static int rt_find_kernel_locked(uint32_t slot, uint64_t key, int seen, uint64_t *lat_out, uint64_t *per_out)
{
	uint32_t i;
	if (key == 0)
		return 0;
	for (i = 0; i < g_rt_cal.nkernels; i++) {
		if (g_rt_cal.kernels[i].slot == slot && g_rt_cal.kernels[i].key == key &&
		    (seen || g_rt_cal.kernels[i].from_file)) {
			if (lat_out)
				*lat_out = g_rt_cal.kernels[i].lat_fs;
			if (per_out)
				*per_out = g_rt_cal.kernels[i].per_fs;
			return 1;
		}
	}
	return 0;
}

static void rt_observe_kernel_locked(uint32_t slot, uint64_t key, uint32_t n, uint32_t wg_size, uint64_t exec_fs)
{
	uint32_t i;
	uint64_t per_fs, lat_fs;
	if (key == 0 || n == 0 || exec_fs == 0)
		return;
	per_fs = exec_fs / (uint64_t)n;
	if (per_fs == 0)
		per_fs = 1u;
	lat_fs = (wg_size > 0 && n > wg_size) ? sat_mul_u64(per_fs, (uint64_t)wg_size) : exec_fs;
	if (lat_fs > exec_fs)
		lat_fs = exec_fs;
	for (i = 0; i < g_rt_cal.nkernels; i++) {
		if (g_rt_cal.kernels[i].slot == slot && g_rt_cal.kernels[i].key == key) {
			/* explicit --gpu-cal file entry stays authoritative */
			if (g_rt_cal.kernels[i].from_file)
				return;
			g_rt_cal.kernels[i].per_fs = (g_rt_cal.kernels[i].per_fs + per_fs) / 2u;
			if (g_rt_cal.kernels[i].per_fs == 0)
				g_rt_cal.kernels[i].per_fs = 1u;
			if (n <= g_rt_cal.kernels[i].obs_n || lat_fs > g_rt_cal.kernels[i].lat_fs)
				g_rt_cal.kernels[i].lat_fs = (g_rt_cal.kernels[i].lat_fs + lat_fs) / 2u;
			if (n > g_rt_cal.kernels[i].obs_n)
				g_rt_cal.kernels[i].obs_n = n;
			return;
		}
	}
	if (g_rt_cal.nkernels < CTIL_RT_KERNELS_MAX) {
		struct ctil_rt_kernel_cal *k = &g_rt_cal.kernels[g_rt_cal.nkernels++];
		k->slot = slot;
		k->key = key;
		k->lat_fs = lat_fs;
		k->per_fs = per_fs;
		k->obs_n = n;
		k->from_file = 0;
	}
}

int ctil_gpu_load_cal(const char *path)
{
	FILE *f;
	char line[512];
	struct ctil_rt_cal_state tmp;
	if (!path || !*path)
		return 0;
	f = fopen(path, "r");
	if (!f)
		return 0;
	memset(&tmp, 0, sizeof tmp);
	while (fgets(line, sizeof line, f)) {
		unsigned long long a[8];
		unsigned idx, i64, wg;
		char *p = line;
		while (*p == ' ' || *p == '\t')
			p++;
		if (*p == '#' || *p == '\n' || *p == '\r' || !*p)
			continue;
		if (sscanf(p, "cpu %llu", &a[0]) == 1) {
			tmp.cpu_cycle_fs = a[0];
		} else if (sscanf(p, "wg %llu", &a[0]) == 1) {
			tmp.wg_size = (uint32_t)a[0];
		} else if (sscanf(p, "step %llu", &a[0]) == 1) {
			tmp.step_fs = a[0];
		} else if (sscanf(p, "slot %u %llu %llu %llu %llu %u %u", &idx, &a[0], &a[1], &a[2], &a[3], &i64,
		                  &wg) == 7) {
			if (tmp.nslots < CTIL_GPU_SLOTS_MAX) {
				uint32_t si = tmp.nslots++;
				struct ctil_rt_domain *d = &tmp.slots[si];
				const char *bp = strstr(p, "[backend=");
				memset(d, 0, sizeof *d);
				d->slot = idx;
				d->launch_fs = a[0];
				d->op_fs = a[1];
				d->lane_fs = a[2];
				d->mbps = a[3];
				d->int64_ok = i64 ? 1u : 0u;
				if (bp) {
					size_t bl = 0;
					bp += 9;
					while (bp[bl] && bp[bl] != ']' && bp[bl] != '\n' && bp[bl] != '\r' &&
					       bl + 1u < sizeof tmp.slot_backends[si])
						bl++;
					memcpy(tmp.slot_backends[si], bp, bl);
					tmp.slot_backends[si][bl] = '\0';
				} else {
					snprintf(tmp.slot_backends[si], sizeof tmp.slot_backends[si], "%s", "vk");
				}
			}
		} else if (sscanf(p, "kernel %u %llx %llu %llu", &idx, &a[0], &a[1], &a[2]) == 4) {
			if (tmp.nkernels < CTIL_RT_KERNELS_MAX) {
				struct ctil_rt_kernel_cal *k = &tmp.kernels[tmp.nkernels++];
				k->slot = idx;
				k->key = a[0];
				k->lat_fs = a[1];
				k->per_fs = a[2] ? a[2] : 1u;
				k->obs_n = 0;
				k->from_file = 1;
			}
		}
	}
	fclose(f);
	tmp.loaded = (tmp.cpu_cycle_fs > 0 || tmp.nslots > 0 || tmp.nkernels > 0 || tmp.step_fs > 0) ? 1 : 0;
	gpu_lock();
	g_rt_cal = tmp;
	{
		uint32_t si;
		for (si = 0; si < g_rt_cal.nslots; si++)
			g_rt_cal.slots[si].backend = g_rt_cal.slot_backends[si][0] ? g_rt_cal.slot_backends[si] : "vk";
	}
	gpu_unlock();
	return tmp.loaded;
}

uint32_t ctil_gpu_rt_domains(uint64_t kernel_key, int allow_probe,
                             uint64_t *cpu_cycle_fs_out, uint64_t *step_fs_out,
                             struct ctil_rt_domain *out, uint32_t max_out)
{
	struct ctil_gpu_slot *slots = NULL;
	struct ctil_gpu_probe *probes = NULL;
	struct ctil_cpu_probe cpr;
	uint32_t nslots = 0, nprobes = 0, n = 0, i, j;
	uint64_t cy = 0, st = 0;

	gpu_lock();
	if (g_rt_cal.loaded) {
		cy = g_rt_cal.cpu_cycle_fs;
		st = g_rt_cal.step_fs;
		for (i = 0; i < g_rt_cal.nslots && n < max_out; i++) {
			struct ctil_rt_domain d = g_rt_cal.slots[i];
			uint64_t kl = 0, kp = 0;
			if (g_force_slot != UINT32_MAX && d.slot != g_force_slot)
				continue;
			if (rt_find_kernel_locked(d.slot, kernel_key, allow_probe, &kl, &kp)) {
				d.klat_fs = kl;
				d.kper_fs = kp;
			}
			if (out)
				out[n] = d;
			n++;
		}
	}
	/* without ALLOW_PROBE the calibration file's alone, not the slots that a dispatch of this run has probed */
	if (n == 0 && allow_probe) {
		(void)gpudisp_ensure_probed_locked(1, &slots, &nslots, &probes, &nprobes, &cpr);
		if (cy == 0)
			cy = cpr.ok ? (cpr.cycle_fs ? cpr.cycle_fs : cpr.op_fs) : 0;
		for (i = 0; i < nprobes && n < max_out; i++) {
			uint32_t idx = probes[i].index;
			const struct ctil_gpu_slot *sl = NULL;
			struct ctil_rt_domain d;
			uint64_t kl = 0, kp = 0;
			if (!probes[i].ok || probes[i].op_fs == 0 || probes[i].lane_fs == 0)
				continue;
			for (j = 0; j < nslots; j++) {
				if (slots[j].index == idx) {
					sl = &slots[j];
					break;
				}
			}
			if (!sl || sl->shadowed || sl->compute_queues == 0)
				continue;
			if (g_force_slot != UINT32_MAX && idx != g_force_slot)
				continue;
			memset(&d, 0, sizeof d);
			d.slot = idx;
			d.backend = sl->backend ? sl->backend : "vk";
			d.int64_ok = sl->int64_ok;
			d.launch_fs = probes[i].launch_fs;
			d.op_fs = probes[i].op_fs;
			d.lane_fs = probes[i].lane_fs;
			d.mbps = rt_probe_mbps(&probes[i]);
			if (rt_find_kernel_locked(idx, kernel_key, 1, &kl, &kp)) {
				d.klat_fs = kl;
				d.kper_fs = kp;
			}
			if (out)
				out[n] = d;
			n++;
		}
	}
	if (cy == 0) {
		if (!allow_probe && n > 0) {
			ctil_cpu_probe(&cpr);
			cy = cpr.ok ? (cpr.cycle_fs ? cpr.cycle_fs : cpr.op_fs) : UINT64_C(200000);
		} else {
			cy = UINT64_C(200000);
		}
	}
	gpu_unlock();
	if (cpu_cycle_fs_out)
		*cpu_cycle_fs_out = cy;
	if (step_fs_out)
		*step_fs_out = st;
	return n;
}

/* Minimum CPU batch cost (thousandths of a core cycle: 50k cycles ~= 10 us at 5 GHz) below which
 * ctil_passplan_pick skips GPU probing completely when neither force_gpu nor a calibration file is active. */
#define CTIL_GPU_PROBE_MIN_MC UINT64_C(50000000)

int ctil_passplan_pick(uint32_t n, const struct ctil_gpu_kernel_desc *kdesc,
                       uint64_t cpu_small_mc, uint64_t cpu_wrk_start_mc,
                       uint64_t cpu_wrk_per_mc, uint32_t wrk_avail)
{
	uint64_t cpu_1_mc, cpu_w_mc, cpu_best_mc, cpu_best_fs, best_gpu_fs = UINT64_MAX;
	uint64_t cy = 0, ops, xfer_bytes;
	struct ctil_rt_domain doms[CTIL_GPU_SLOTS_MAX];
	uint32_t nd, i;
	int cpu_plan, force_gpu, cal_loaded;

	if (n == 0)
		return CTIL_PLAN_SERIAL;
	cpu_1_mc = sat_mul_u64((uint64_t)n, cpu_small_mc ? cpu_small_mc : UINT64_C(1));
	if (wrk_avail && n > 1u) {
		uint64_t w = sat_mul_u64((uint64_t)n, cpu_wrk_per_mc);
		cpu_w_mc = (cpu_wrk_start_mc + w < cpu_wrk_start_mc) ? UINT64_MAX : cpu_wrk_start_mc + w;
	} else {
		cpu_w_mc = UINT64_MAX;
	}
	cpu_best_mc = (cpu_w_mc < cpu_1_mc) ? cpu_w_mc : cpu_1_mc;
	cpu_plan = (cpu_w_mc < cpu_1_mc) ? CTIL_PLAN_WORKERS : CTIL_PLAN_SERIAL;

	if (!kdesc || kdesc->nblobs == 0 || !kdesc->blobs)
		return cpu_plan;

	gpu_lock();
	force_gpu = g_gpu_force_gpu;
	cal_loaded = g_rt_cal.loaded;
	if (!force_gpu && !cal_loaded && cpu_best_mc < CTIL_GPU_PROBE_MIN_MC)
		g_gpu_stats.small_skips++;
	gpu_unlock();

	if (force_gpu)
		return CTIL_PLAN_GPU;
	if (!cal_loaded && cpu_best_mc < CTIL_GPU_PROBE_MIN_MC)
		return cpu_plan;

	ops = kdesc->ops_per_item ? kdesc->ops_per_item : UINT64_C(1);
	nd = ctil_gpu_rt_domains(0, 1, &cy, NULL, doms, CTIL_GPU_SLOTS_MAX);
	if (nd == 0 || cy == 0) {
		gpu_lock();
		g_gpu_stats.no_device_skips++;
		gpu_unlock();
		return cpu_plan;
	}

	cpu_best_fs = rt_mc_to_fs(cpu_best_mc, cy);
	for (i = 0; i < nd; i++) {
		const struct ctil_rt_domain *d = &doms[i];
		const char *bname = d->backend ? d->backend : "vk";
		const struct ctil_gpu_kernel_blob *blob = ctil_gpu_find_blob(kdesc, bname);
		uint64_t xfer, work_probe, work_cal = 0, work, total;
		uint64_t kl = 0, kp = 0, bk;
		if (!blob)
			continue;
		if ((blob->needs_int64 || kdesc->needs_int64) && !d->int64_ok)
			continue;
		bk = rt_kdesc_key(kdesc, bname);
		gpu_lock();
		(void)rt_find_kernel_locked(d->slot, bk, 1, &kl, &kp);
		gpu_unlock();
		xfer_bytes = kdesc_xfer_bytes_for_slot(d->slot, kdesc, n);
		xfer = rt_xfer_fs(xfer_bytes, d->mbps);
		work_probe = sat_mul_u64(sat_mul_u64((uint64_t)n, ops), d->op_fs);
		{
			uint64_t lane_floor = sat_mul_u64(ops, d->lane_fs);
			if (lane_floor > work_probe)
				work_probe = lane_floor;
			if ((kl > lane_floor ? kl : lane_floor) / UINT64_C(1000000) > CTIL_GPU_MOST_NS)
				continue; /* an iteration too long for a device that may draw a screen */
		}
		if (kp > 0 || kl > 0) {
			work_cal = sat_mul_u64((uint64_t)n, kp);
			if (kl > work_cal)
				work_cal = kl;
		}
		work = work_cal > work_probe ? work_cal : work_probe;
		total = d->launch_fs;
		total = (total + xfer < total) ? UINT64_MAX : total + xfer;
		total = (total + work < total) ? UINT64_MAX : total + work;
		if (total < best_gpu_fs)
			best_gpu_fs = total;
	}
	if (best_gpu_fs < cpu_best_fs)
		return CTIL_PLAN_GPU;
	gpu_lock();
	g_gpu_stats.cpu_priced_skips++;
	gpu_unlock();
	return cpu_plan;
}

#if defined(_MSC_VER)
static __declspec(thread) int g_gpu_in_cpu_fallback = 0;
#elif defined(__GNUC__) || defined(__clang__)
static __thread int g_gpu_in_cpu_fallback = 0;
#else
static int g_gpu_in_cpu_fallback = 0;
#endif

static void gpu_fallback_run_cpu(void (*fn)(void *, uint32_t), void *ctx, uint32_t n)
{
	g_gpu_in_cpu_fallback++;
	ctil_engine_par_for(fn, ctx, n);
	g_gpu_in_cpu_fallback--;
}

void ctil_gpu_for(void (*fn)(void *, uint32_t), void *ctx, uint32_t n,
                  const struct ctil_gpu_kernel_desc *kdesc,
                  uint64_t gl, uint64_t gp, uint64_t cp)
{
	struct ctil_gpu_slot slot = {0};
	struct ctil_gpu_probe probe = {0};
	struct ctil_cpu_probe cpu_probe = {0};
	uint32_t wg_size, groups_x, b, i;
	uint32_t scalar_words = 0, total_u0_slots, spill_words, wr_end_words, total_words, ssbo_min_words = 0;
	uint32_t u0_words[16];
	uint32_t *buf_byte_offs = NULL, *buf_off_words = NULL, *buf_wcnts = NULL, *buf_words = NULL;
	uint8_t *buf_is_ro_res = NULL;
	struct ctil_gpu_ro_upload ro_uploads[CTIL_RO_CACHE_MAX];
	uint32_t ro_upload_idx[CTIL_RO_CACHE_MAX];
	uint32_t nro_uploads = 0, ro_hit_cnt = 0;
	uint64_t up_bytes = 0, rb_bytes = 0;
	uint64_t ops, cpu_per, gpu_total, cpu_total, lat_fs, t_disp0 = 0, t_disp1 = 0;
	void (*log_fn)(uint32_t, uint64_t, uint32_t, uint64_t) = NULL;
	int force_fail, force_gpu, trapped = 0;

	if (n == 0)
		return;
	if (g_gpu_in_cpu_fallback > 0) {
		ctil_engine_par_for(fn, ctx, n);
		return;
	}

	gpu_lock();
	force_fail = g_gpu_force_fail;
	force_gpu = g_gpu_force_gpu;
	gpu_unlock();

	if (!kdesc || kdesc->nblobs == 0 || !kdesc->blobs) {
		if (force_fail)
			gpu_log_fallback_once("forced launch failure");
		else {
			gpu_lock();
			g_gpu_stats.cpu_priced_skips++;
			gpu_unlock();
		}
		ctil_engine_par_for(fn, ctx, n);
		return;
	}

	ops = kdesc->ops_per_item ? kdesc->ops_per_item : 1u;
	if (!gpudisp_get_cached_slot(kdesc, n, ops, 0u, &slot, &probe, &cpu_probe)) {
		if (force_fail)
			gpu_log_fallback_once("forced launch failure (no GPU slot)");
		else {
			gpu_lock();
			g_gpu_stats.cpu_priced_skips++;
			gpu_unlock();
		}
		gpu_fallback_run_cpu(fn, ctx, n);
		return;
	}

	wg_size = probe.wg_size ? probe.wg_size : (slot.wg_size ? slot.wg_size : slot.subgroup_size);
	if (wg_size == 0) {
		gpu_log_fallback_once("no calibrated or subgroup workgroup size");
		ctil_engine_par_for(fn, ctx, n);
		return;
	}

	for (i = 0; i < kdesc->nscalars; i++)
		scalar_words += (kdesc->scalars[i].size_bytes == 8) ? 2u : 1u;
	total_u0_slots = 2u + scalar_words + kdesc->nbufs;
	{
		const char *bname0 = slot.backend ? slot.backend : "vk";
		const struct ctil_gpu_kernel_blob *b0 = ctil_gpu_find_blob(kdesc, bname0);
		uint32_t max_u0 = (b0 && b0->max_u0_params) ? (uint32_t)b0->max_u0_params : 16u;
		spill_words = (total_u0_slots > max_u0) ? (total_u0_slots - 2u) : 0u;
	}
	total_words = 1u + spill_words;

	if (kdesc->nbufs > 0) {
		buf_byte_offs = (uint32_t *)malloc((size_t)kdesc->nbufs * sizeof(uint32_t));
		buf_off_words = (uint32_t *)malloc((size_t)kdesc->nbufs * sizeof(uint32_t));
		buf_wcnts = (uint32_t *)malloc((size_t)kdesc->nbufs * sizeof(uint32_t));
		buf_is_ro_res = (uint8_t *)calloc((size_t)kdesc->nbufs, sizeof(uint8_t));
		if (!buf_byte_offs || !buf_off_words || !buf_wcnts || !buf_is_ro_res) {
			free(buf_byte_offs);
			free(buf_off_words);
			free(buf_wcnts);
			free(buf_is_ro_res);
			gpu_log_fallback_once("staging metadata allocation failed");
			ctil_engine_par_for(fn, ctx, n);
			return;
		}
	}

	/* Pass 1: writable buffers first in [1 + spill_words .. wr_end_words) so readback copies ONLY writable outputs. */
	for (b = 0; b < kdesc->nbufs; b++) {
		const struct ctil_gpu_buf_desc *bd = &kdesc->bufs[b];
		uint32_t writable = (bd->flags & CTIL_GPU_BUF_WRITE) ? 1u : 0u;
		uint32_t eff_len = gpu_buf_eff_len(bd, n);
		uint64_t wcnt64 = gpu_buf_word_count(bd, eff_len);
		if (wcnt64 > (uint64_t)UINT32_MAX) {
			free(buf_byte_offs);
			free(buf_off_words);
			free(buf_wcnts);
			free(buf_is_ro_res);
			gpu_log_fallback_once("staging buffer exceeds safety limit");
			ctil_engine_par_for(fn, ctx, n);
			return;
		}
		buf_wcnts[b] = (uint32_t)wcnt64;
		if (!writable) {
			if (!(bd->flags & CTIL_GPU_BUF_SLICE_N) && bd->epoch_ptr && bd->host_ptr && eff_len > 0 &&
			    slot.index < CTIL_GPU_SLOTS_MAX)
				buf_is_ro_res[b] = 1u;
			continue;
		}
		if ((uint64_t)total_words + wcnt64 > (uint64_t)(UINT32_C(1) << 28)) {
			free(buf_byte_offs);
			free(buf_off_words);
			free(buf_wcnts);
			free(buf_is_ro_res);
			gpu_log_fallback_once("staging buffer exceeds safety limit");
			ctil_engine_par_for(fn, ctx, n);
			return;
		}
		buf_off_words[b] = total_words;
		buf_byte_offs[b] = total_words * 4u;
		total_words += (uint32_t)wcnt64;
		up_bytes += wcnt64 * UINT64_C(4);
		rb_bytes += wcnt64 * UINT64_C(4);
	}
	wr_end_words = total_words;

	/* Pass 2: non-resident read-only buffers in [wr_end_words .. total_words): uploaded, never read back. */
	for (b = 0; b < kdesc->nbufs; b++) {
		const struct ctil_gpu_buf_desc *bd = &kdesc->bufs[b];
		uint64_t wcnt64;
		if ((bd->flags & CTIL_GPU_BUF_WRITE) || buf_is_ro_res[b])
			continue;
		wcnt64 = (uint64_t)buf_wcnts[b];
		if ((uint64_t)total_words + wcnt64 > (uint64_t)(UINT32_C(1) << 28)) {
			free(buf_byte_offs);
			free(buf_off_words);
			free(buf_wcnts);
			free(buf_is_ro_res);
			gpu_log_fallback_once("staging buffer exceeds safety limit");
			ctil_engine_par_for(fn, ctx, n);
			return;
		}
		buf_off_words[b] = total_words;
		buf_byte_offs[b] = total_words * 4u;
		total_words += (uint32_t)wcnt64;
		up_bytes += wcnt64 * UINT64_C(4);
	}

	/* Pass 3: epoch-resident read-only pools in persistent VRAM arena [ro_base_words .. ro_top_words). */
	{
		uint32_t nres = 0;
		for (b = 0; b < kdesc->nbufs; b++)
			if (buf_is_ro_res[b])
				nres++;
		if (nres > 0) {
			struct ctil_ro_arena *ar;
			uint32_t add_words = 0, add_cnt = 0;
			int need_reset = 0;
			gpu_lock();
			ar = &g_ro_arenas[slot.index];
			if (ar->base_words == 0)
				ro_arena_reset_locked(slot.index, 1);
			if (total_words > ar->base_words) {
				ar->base_words = ro_align16(total_words * 2u);
				ar->nentries = 0;
				ar->top_words = ar->base_words;
			}
			for (b = 0; b < kdesc->nbufs; b++) {
				const struct ctil_gpu_buf_desc *bd = &kdesc->bufs[b];
				uint32_t eff_len, j;
				uint8_t eb;
				int found = 0;
				if (!buf_is_ro_res[b])
					continue;
				eff_len = gpu_buf_eff_len(bd, n);
				eb = bd->elem_bytes ? bd->elem_bytes : 4u;
				for (j = 0; j < ar->nentries; j++) {
					if (ar->entries[j].host_ptr == bd->host_ptr && ar->entries[j].eff_len == eff_len &&
					    ar->entries[j].elem_bytes == eb &&
					    ar->entries[j].signed_elem == bd->signed_elem) {
						found = 1;
						break;
					}
				}
				if (!found) {
					add_words += ro_align16(buf_wcnts[b]);
					add_cnt++;
				}
			}
			if (ar->nentries + add_cnt > CTIL_RO_CACHE_MAX)
				need_reset = 1;
			if (ar->ssbo_cap_bytes > 0 &&
			    (uint64_t)(ar->top_words + add_words) * UINT64_C(4) > ar->ssbo_cap_bytes)
				need_reset = 1;
			if (need_reset) {
				ar->nentries = 0;
				ar->top_words = ar->base_words;
			}
			for (b = 0; b < kdesc->nbufs; b++) {
				const struct ctil_gpu_buf_desc *bd = &kdesc->bufs[b];
				uint32_t eff_len, wcnt, j;
				uint64_t ep;
				uint8_t eb;
				int idx = -1;
				if (!buf_is_ro_res[b])
					continue;
				eff_len = gpu_buf_eff_len(bd, n);
				wcnt = buf_wcnts[b];
				eb = bd->elem_bytes ? bd->elem_bytes : 4u;
				ep = *bd->epoch_ptr;
				for (j = 0; j < ar->nentries; j++) {
					if (ar->entries[j].host_ptr == bd->host_ptr && ar->entries[j].eff_len == eff_len &&
					    ar->entries[j].elem_bytes == eb &&
					    ar->entries[j].signed_elem == bd->signed_elem) {
						idx = (int)j;
						break;
					}
				}
				if (idx >= 0 && ar->entries[idx].valid && ar->entries[idx].epoch == ep) {
					buf_off_words[b] = ar->entries[idx].vram_word_off;
					buf_byte_offs[b] = ar->entries[idx].vram_word_off * 4u;
					if (ar->entries[idx].vram_word_off + wcnt > ssbo_min_words)
						ssbo_min_words = ar->entries[idx].vram_word_off + wcnt;
					ro_hit_cnt++;
					continue;
				}
				if (idx < 0) {
					if (ar->nentries >= CTIL_RO_CACHE_MAX ||
					    (uint64_t)ar->top_words + (uint64_t)wcnt > (uint64_t)(UINT32_C(1) << 28)) {
						/* Fallback: place in dynamic prefix if arena full or exceeds limit */
						buf_is_ro_res[b] = 0;
						buf_off_words[b] = total_words;
						buf_byte_offs[b] = total_words * 4u;
						total_words += wcnt;
						up_bytes += (uint64_t)wcnt * UINT64_C(4);
						continue;
					}
					idx = (int)ar->nentries++;
					ar->entries[idx].host_ptr = bd->host_ptr;
					ar->entries[idx].eff_len = eff_len;
					ar->entries[idx].elem_bytes = eb;
					ar->entries[idx].signed_elem = bd->signed_elem;
					ar->entries[idx].valid = 0;
					ar->entries[idx].epoch = 0;
					ar->entries[idx].vram_word_off = ar->top_words;
					ar->entries[idx].word_count = wcnt;
					ar->top_words += ro_align16(wcnt);
				}
				if (nro_uploads < CTIL_RO_CACHE_MAX) {
					struct ctil_gpu_ro_upload *ru = &ro_uploads[nro_uploads];
					ru->host_ptr = bd->host_ptr;
					ru->eff_len = eff_len;
					ru->elem_bytes = eb;
					ru->signed_elem = bd->signed_elem;
					ru->vram_word_off = ar->entries[idx].vram_word_off;
					ru->word_count = wcnt;
					ru->epoch = ep;
					ro_upload_idx[nro_uploads] = (uint32_t)idx;
					nro_uploads++;
				}
				buf_off_words[b] = ar->entries[idx].vram_word_off;
				buf_byte_offs[b] = ar->entries[idx].vram_word_off * 4u;
				if (ar->entries[idx].vram_word_off + wcnt > ssbo_min_words)
					ssbo_min_words = ar->entries[idx].vram_word_off + wcnt;
				up_bytes += (uint64_t)wcnt * UINT64_C(4);
			}
			gpu_unlock();
		}
	}

	cpu_per = cp ? cp : sat_mul_u64(ops, cpu_probe.op_fs ? cpu_probe.op_fs : UINT64_C(1000));
	if (cpu_per == 0)
		cpu_per = 1u;

	/* the dispatch runs every iteration on the GPU: compare the whole batch there against the whole batch on the
	 * CPU, honoring the runtime device probe (probe_batch_fs), any compiled calibration (gl, gp, cal_lat_fs),
	 * and any runtime calibration/adaptive observation (g_rt_cal) */
	gpu_total = probe_batch_fs(&probe, n, ops, up_bytes + rb_bytes);
	lat_fs = sat_mul_u64(ops, probe.lane_fs); /* an iteration alone in a lane */
	if (kdesc->cal_lat_fs > lat_fs)
		lat_fs = kdesc->cal_lat_fs;
	if (gl > 0 || gp > 0 || kdesc->cal_lat_fs > 0) {
		uint64_t cal_work = sat_mul_u64((uint64_t)n, gp);
		uint64_t cal_total;
		if (kdesc->cal_lat_fs > cal_work)
			cal_work = kdesc->cal_lat_fs;
		cal_total = (gl + cal_work < gl) ? UINT64_MAX : gl + cal_work;
		if (cal_total > gpu_total)
			gpu_total = cal_total;
	}
	{
		uint64_t kkey = rt_kdesc_key(kdesc, slot.backend ? slot.backend : "vk");
		uint64_t rlat = 0, rper = 0;
		int has_rt;
		gpu_lock();
		has_rt = rt_find_kernel_locked(slot.index, kkey, 1, &rlat, &rper);
		gpu_unlock();
		if (has_rt && rlat > lat_fs)
			lat_fs = rlat;
		if (has_rt && (rlat > 0 || rper > 0)) {
			uint64_t fixed = probe_batch_fs(&probe, 0u, 0u, up_bytes + rb_bytes);
			uint64_t rwork = sat_mul_u64((uint64_t)n, rper);
			uint64_t rtot;
			if (rlat > rwork)
				rwork = rlat;
			rtot = (fixed + rwork < fixed) ? UINT64_MAX : fixed + rwork;
			if (rtot > gpu_total)
				gpu_total = rtot;
		}
	}
	cpu_total = sat_mul_u64((uint64_t)n, cpu_per);
	if (!force_gpu && !force_fail && (gpu_total >= cpu_total || lat_fs / UINT64_C(1000000) > CTIL_GPU_MOST_NS)) {
		free(buf_byte_offs);
		free(buf_off_words);
		free(buf_wcnts);
		free(buf_is_ro_res);
		gpu_lock();
		g_gpu_stats.cpu_priced_skips++;
		gpu_unlock();
		ctil_engine_par_for(fn, ctx, n);
		return;
	}

	if (force_fail == 1) {
		free(buf_byte_offs);
		free(buf_off_words);
		free(buf_wcnts);
		free(buf_is_ro_res);
		gpu_log_fallback_once("forced launch failure");
		ctil_engine_par_for(fn, ctx, n);
		return;
	}

	groups_x = (uint32_t)(((uint64_t)n + (uint64_t)wg_size - 1u) / (uint64_t)wg_size);
	buf_words = (uint32_t *)malloc((size_t)total_words * sizeof(uint32_t));
	if (!buf_words) {
		free(buf_byte_offs);
		free(buf_off_words);
		free(buf_wcnts);
		free(buf_is_ro_res);
		gpu_log_fallback_once("staging buffer allocation failed");
		ctil_engine_par_for(fn, ctx, n);
		return;
	}
	buf_words[0] = 0u;

	memset(u0_words, 0, sizeof u0_words);
	u0_words[0] = n;
	u0_words[1] = wg_size;
	if (spill_words == 0)
		pack_kernel_args(&u0_words[2], ctx, kdesc, buf_byte_offs);
	else
		pack_kernel_args(&buf_words[1], ctx, kdesc, buf_byte_offs);

	for (b = 0; b < kdesc->nbufs; b++) {
		const struct ctil_gpu_buf_desc *bd = &kdesc->bufs[b];
		uint32_t *dst;
		uint32_t elem_b = bd->elem_bytes ? (uint32_t)bd->elem_bytes : 4u;
		uint32_t writable = (bd->flags & CTIL_GPU_BUF_WRITE) ? 1u : 0u;
		uint32_t eff_len = gpu_buf_eff_len(bd, n);
		uint32_t j;
		if (buf_is_ro_res[b])
			continue;
		if (!bd->host_ptr && eff_len > 0) {
			free(buf_words);
			free(buf_byte_offs);
			free(buf_off_words);
			free(buf_wcnts);
			free(buf_is_ro_res);
			gpu_log_fallback_once("null host buffer pointer");
			ctil_engine_par_for(fn, ctx, n);
			return;
		}
		if (eff_len == 0)
			continue;
		dst = buf_words + buf_off_words[b];
		if (writable && elem_b == 1u) {
			if (bd->signed_elem) {
				const int8_t *s8 = (const int8_t *)bd->host_ptr;
				for (j = 0; j < eff_len; j++)
					dst[j] = (uint32_t)(int32_t)s8[j];
			} else {
				const uint8_t *u8 = (const uint8_t *)bd->host_ptr;
				for (j = 0; j < eff_len; j++)
					dst[j] = (uint32_t)u8[j];
			}
		} else if (writable && elem_b == 2u) {
			if (bd->signed_elem) {
				const int16_t *s16 = (const int16_t *)bd->host_ptr;
				for (j = 0; j < eff_len; j++)
					dst[j] = (uint32_t)(int32_t)s16[j];
			} else {
				const uint16_t *u16 = (const uint16_t *)bd->host_ptr;
				for (j = 0; j < eff_len; j++)
					dst[j] = (uint32_t)u16[j];
			}
		} else {
			if (!writable && elem_b < 4u && buf_wcnts[b] > 0)
				dst[buf_wcnts[b] - 1u] = 0u;
			memcpy(dst, bd->host_ptr, (size_t)eff_len * (size_t)elem_b);
		}
	}

	{
		const char *bname = slot.backend ? slot.backend : "vk";
		const struct ctil_gpu_backend_ops *ops = ctil_gpu_find_backend(bname);
		const struct ctil_gpu_kernel_blob *blob = ctil_gpu_find_blob(kdesc, bname);
		struct ctil_gpu_launch_req req;
		void *handle = NULL;
		int ok = 1;
		if (!ops || !blob) {
			free(buf_words);
			free(buf_byte_offs);
			free(buf_off_words);
			free(buf_wcnts);
			free(buf_is_ro_res);
			gpu_lock();
			g_gpu_stats.cpu_priced_skips++;
			gpu_unlock();
			ctil_engine_par_for(fn, ctx, n);
			return;
		}
		memset(&req, 0, sizeof req);
		req.slot_index = slot.index;
		req.blob = blob;
		req.wg_size = wg_size;
		req.u0_words = u0_words;
		req.u0_word_count = 16u;
		req.buf_words = buf_words;
		req.buf_word_count = total_words;
		req.readback_word_count = wr_end_words;
		req.ssbo_min_words = ssbo_min_words;
		req.ro_uploads = nro_uploads > 0 ? ro_uploads : NULL;
		req.nro_uploads = nro_uploads;
		req.groups_x = groups_x;
		req.groups_y = 1u;
		req.groups_z = 1u;
		req.est_ns = gpu_total / UINT64_C(1000000);
		req.most_ns = force_gpu ? UINT64_MAX : CTIL_GPU_MOST_NS;
		g_gpu_long_ns = 0;
		t_disp0 = probe_now_ns();
		if (ops->upload && !ops->upload(&handle, &req))
			ok = 0;
		if (ok && ops->launch && !ops->launch(handle, &req))
			ok = 0;
		if (ok && ops->readback && !ops->readback(handle, &req))
			ok = 0;
		if (ok && kdesc->has_exec_counter) {
			/* the work groups that ran, and bit 31: an iteration failed a check its C makes (kern.inc) */
			uint32_t cnt = ops->counter ? ops->counter(handle, &req) : buf_words[0];
			req.exec_counter_out = cnt;
			if (cnt & UINT32_C(0x80000000))
				trapped = 1, ok = 0;
			else if (cnt != groups_x)
				ok = 0;
		}
		if (ok && force_fail == 2)
			ok = 0;
		t_disp1 = probe_now_ns();
		if (ops->finish)
			ops->finish(handle);
		if (!ok) {
			free(buf_words);
			free(buf_byte_offs);
			free(buf_off_words);
			free(buf_wcnts);
			free(buf_is_ro_res);
			if (trapped) {
				/* the CPU runs it again, and traps where the C does */
				gpu_lock();
				g_gpu_stats.trap_fallbacks++;
				gpu_unlock();
			} else if (g_gpu_long_ns) {
				/* known now, so that the next price keeps it here */
				gpu_lock();
				g_gpu_stats.long_fallbacks++;
				rt_observe_kernel_locked(slot.index, rt_kdesc_key(kdesc, bname), 1u, wg_size,
				                         g_gpu_long_ns * UINT64_C(1000000));
				gpu_unlock();
				fprintf(stderr, "ctil: a loop's iterations took %llu ms on a GPU at once, and %llu is the most: "
				        "this loop stays on the CPU\n", (unsigned long long)(g_gpu_long_ns / 1000000u),
				        (unsigned long long)(CTIL_GPU_MOST_NS / 1000000u));
			} else
				gpu_log_fallback_once(force_fail == 2 ? "forced mid-batch launch failure"
				                                      : "GPU backend dispatch failed");
			ctil_engine_par_for(fn, ctx, n);
			return;
		}
	}

	for (b = 0; b < kdesc->nbufs; b++) {
		const struct ctil_gpu_buf_desc *bd = &kdesc->bufs[b];
		const uint32_t *src = buf_words + buf_off_words[b];
		uint32_t elem_b = bd->elem_bytes ? (uint32_t)bd->elem_bytes : 4u;
		uint32_t eff_len = gpu_buf_eff_len(bd, n);
		uint32_t j;
		if (!(bd->flags & CTIL_GPU_BUF_WRITE) || eff_len == 0)
			continue;
		if (elem_b == 1u) {
			uint8_t *d8 = (uint8_t *)bd->host_ptr;
			for (j = 0; j < eff_len; j++)
				d8[j] = (uint8_t)(src[j] & 0xFFu);
		} else if (elem_b == 2u) {
			uint16_t *d16 = (uint16_t *)bd->host_ptr;
			for (j = 0; j < eff_len; j++)
				d16[j] = (uint16_t)(src[j] & 0xFFFFu);
		} else {
			memcpy(bd->host_ptr, src, (size_t)eff_len * (size_t)elem_b);
		}
	}

	gpu_lock();
	if (slot.index < CTIL_GPU_SLOTS_MAX && nro_uploads > 0) {
		struct ctil_ro_arena *ar = &g_ro_arenas[slot.index];
		uint32_t k;
		for (k = 0; k < nro_uploads; k++) {
			uint32_t idx = ro_upload_idx[k];
			if (idx < ar->nentries && ar->entries[idx].host_ptr == ro_uploads[k].host_ptr) {
				ar->entries[idx].epoch = ro_uploads[k].epoch;
				ar->entries[idx].valid = 1;
			}
		}
	}
	g_gpu_stats.gpu_dispatches++;
	g_gpu_stats.device_ns += t_disp1 > t_disp0 ? t_disp1 - t_disp0 : 0;
	g_gpu_stats.ro_resident_hits += ro_hit_cnt;
	g_gpu_stats.ro_resident_uploads += nro_uploads;
	g_gpu_stats.last_xfer_bytes = up_bytes + rb_bytes;
	g_gpu_stats.last_slot = slot.index;
	g_gpu_stats.last_groups_x = groups_x;
	g_gpu_stats.last_exec_counter = buf_words[0];
	g_gpu_stats.last_backend = slot.backend ? slot.backend : "vk";
	{
		const struct ctil_gpu_kernel_blob *kb = ctil_gpu_find_blob(kdesc, g_gpu_stats.last_backend);
		g_gpu_stats.last_key = kb ? ctil_gpu_kernel_key((const uint32_t *)kb->code, kb->code_bytes / 4u) : 0;
	}
	g_gpu_stats.last_n = n;
	g_gpu_stats.last_dispatch_fs = t_disp1 > t_disp0 ? (t_disp1 - t_disp0) * UINT64_C(1000000) : 0;
	{
		/* record steady-state kernel execution time (excluding cold pipeline compilation) into adaptive cache
		 * when compute clearly exceeds fixed launch+transfer overhead (avoiding clock/DMA jitter on tiny kernels) */
		uint64_t fixed = probe_batch_fs(&probe, 0u, 0u, up_bytes + rb_bytes);
		uint64_t steady_fs = g_last_vk_exec_ns ? g_last_vk_exec_ns * UINT64_C(1000000)
		                                       : g_gpu_stats.last_dispatch_fs;
		if (steady_fs > sat_mul_u64(fixed, UINT64_C(2))) {
			uint64_t exec_fs = steady_fs - fixed;
			rt_observe_kernel_locked(slot.index, g_gpu_stats.last_key, n, wg_size, exec_fs);
		}
	}
	log_fn = g_dispatch_log;
	gpu_unlock();
	if (log_fn) {
		/* the kernel's own time: the dispatch less the probed launch and copies (probe_batch_fs with no work) */
		uint64_t fixed = probe_batch_fs(&probe, 0u, 0u, up_bytes + rb_bytes), d = g_gpu_stats.last_dispatch_fs;
		log_fn(slot.index, g_gpu_stats.last_key, n, d > fixed ? d - fixed : 1u);
	}

	free(buf_words);
	free(buf_byte_offs);
	free(buf_off_words);
	free(buf_wcnts);
	free(buf_is_ro_res);
}
