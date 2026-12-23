/* gpukern_run.c - the engines' own loops as GPU kernels (tests/isel/gpukern.lisp): each search run on the CPU,
 * then on the GPU, its answers compared bit for bit.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#if !defined(__FreeBSD__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "gpudisp.h"

static jmp_buf g_trap_jmp;
static int g_trap_expected = 0;

void ctil_engine_par_for(void (*fn)(void *, uint32_t), void *ctx, uint32_t n)
{
	uint32_t i;
	for (i = 0; i < n; i++)
		fn(ctx, i);
}

#include "kernels.c"

/* after the kernels: ctilrt.h, which they include, declares it with its attributes */
void kit_trap(const char *what, const char *where)
{
	if (g_trap_expected) {
		g_trap_expected = 0;
		longjmp(g_trap_jmp, 1);
	}
	fprintf(stderr, "ctil trap: %s (%s)\n", what, where);
	exit(2);
}

void kit_host_par_for(ctil_par_fn fn, void *ctx, uint32_t n)
{
	ctil_engine_par_for(fn, ctx, n);
}

static int has_viable_vk_compute(void)
{
	struct ctil_gpu_slot slots[CTIL_GPU_SLOTS_MAX];
	struct ctil_gpu_probe probes[CTIL_GPU_SLOTS_MAX];
	uint32_t ns = ctil_gpu_discover(slots, CTIL_GPU_SLOTS_MAX), np, i, j;
	if (ns == 0)
		return 0;
	np = ctil_gpu_probe(UINT32_MAX, probes, CTIL_GPU_SLOTS_MAX);
	for (i = 0; i < np; i++)
		for (j = 0; j < ns; j++)
			if (probes[i].ok && probes[i].op_fs && slots[j].index == probes[i].index && !slots[j].shadowed &&
			    slots[j].compute_queues > 0)
				return 1;
	return 0;
}

/* the run of a search on the CPU (every dispatch falls back before its launch) or on the GPU (every kernel
 * launched, whatever its price) */
static void device(int gpu)
{
	ctil_gpu_force_fail(gpu ? 0 : 1);
	ctil_gpu_force_gpu(gpu);
	ctil_gpu_reset_stats();
}

/* the GPU run's dispatches: some, none dropped */
static int gpu_ran(const char *what)
{
	struct ctil_gpu_stats st;
	ctil_gpu_get_stats(&st);
	if (st.gpu_dispatches == 0 || st.cpu_fallbacks != 0 || st.trap_fallbacks != 0) {
		fprintf(stderr, "FAIL: %s: the GPU run made gpu=%llu fb=%llu traps=%llu\n", what,
		        (unsigned long long)st.gpu_dispatches, (unsigned long long)st.cpu_fallbacks,
		        (unsigned long long)st.trap_fallbacks);
		return 0;
	}
	return 1;
}

/* ---- a body of the test's own (gk_run): calls, inner loops, exits, a store ---- */

#define GK_N 4096u

struct gk_answer {
	uint64_t out[GK_N];
	uint8_t cnt[GK_N];
	uint32_t tmp[GK_N * 8u];
};

static void gk_go(struct gk_answer *a, uint32_t len, uint64_t seed, uint64_t mask)
{
	uint32_t i;
	kit_gk_init(seed, len, mask);
	kit_gk_run(GK_N);
	for (i = 0; i < GK_N; i++)
		a->out[i] = kit_gk_out(i), a->cnt[i] = kit_gk_cnt(i);
	for (i = 0; i < GK_N * 8u; i++)
		a->tmp[i] = kit_gk_tmp(i);
}

static int gk_check(uint32_t len, uint64_t seed, uint64_t mask)
{
	static struct gk_answer cpu, gpu;
	uint32_t i;
	device(0);
	gk_go(&cpu, len, seed, mask);
	device(1);
	gk_go(&gpu, len, seed, mask);
	if (!gpu_ran("gk_run"))
		return 0;
	device(0);
	for (i = 0; i < GK_N; i++)
		if (cpu.out[i] != gpu.out[i] || cpu.cnt[i] != gpu.cnt[i]) {
			fprintf(stderr, "FAIL: gk_run len %u: item %u: out %016llx (CPU) %016llx (GPU), cnt %u %u\n", len, i,
			        (unsigned long long)cpu.out[i], (unsigned long long)gpu.out[i], cpu.cnt[i], gpu.cnt[i]);
			return 0;
		}
	for (i = 0; i < GK_N * 8u; i++)
		if (cpu.tmp[i] != gpu.tmp[i]) {
			fprintf(stderr, "FAIL: gk_run len %u: tmp %u: %08x (CPU) %08x (GPU)\n", len, i, cpu.tmp[i], gpu.tmp[i]);
			return 0;
		}
	return 1;
}

/* gk_trap with iteration OVER indexing past its array: did it trap, and what the array holds after */
static int gk_trap_go(uint32_t over, uint32_t *small)
{
	volatile int trapped = 0;
	uint32_t i;
	for (i = 0; i < 4096u; i++)
		kit_gk_small_set(i, UINT32_C(0x5A5A5A5A));
	g_trap_expected = 1;
	if (setjmp(g_trap_jmp) == 0)
		kit_gk_trap(4096u, over);
	else
		trapped = 1;
	g_trap_expected = 0;
	for (i = 0; i < 4096u; i++)
		small[i] = kit_gk_small(i);
	return trapped;
}

static int gk_trap_check(uint32_t over)
{
	static uint32_t cpu[4096], gpu[4096];
	struct ctil_gpu_stats st;
	int tc, tg;
	device(0);
	tc = gk_trap_go(over, cpu);
	device(1);
	tg = gk_trap_go(over, gpu);
	ctil_gpu_get_stats(&st);
	device(0);
	if (!tc || !tg || st.trap_fallbacks != 1 || st.gpu_dispatches != 0) {
		fprintf(stderr, "FAIL: gk_trap %u: trapped %d (CPU) %d (GPU), the GPU run traps=%llu gpu=%llu\n", over, tc, tg,
		        (unsigned long long)st.trap_fallbacks, (unsigned long long)st.gpu_dispatches);
		return 0;
	}
	if (memcmp(cpu, gpu, sizeof cpu) != 0) {
		fprintf(stderr, "FAIL: gk_trap %u: the array differs after the GPU's dropped run and the CPU's\n", over);
		return 0;
	}
	return 1;
}

/* ---- holecore's hole fits ---- */

#define HL_SCAN 512u
#define HL_HITS 32u

struct hk_answer {
	uint32_t nhit;
	uint64_t fit[5][HL_SCAN];
	uint64_t hit[HL_HITS][5];
};

static void hk_run(struct hk_answer *a, uint64_t seed, uint32_t n, uint32_t w, uint32_t ask, uint32_t max)
{
	uint32_t i, k;
	memset(a, 0, sizeof *a);
	kit_hk_setup(seed, n, w, ask);
	a->nhit = kit_hk_holes(max);
	for (k = 0; k < 5u; k++)
		for (i = 0; i < HL_SCAN; i++)
			a->fit[k][i] = kit_hk_fit(k, i);
	for (i = 0; i < a->nhit && i < HL_HITS; i++)
		for (k = 0; k < 5u; k++)
			a->hit[i][k] = kit_hk_hit(i, k);
}

static int hk_check(uint64_t seed, uint32_t n, uint32_t w, uint32_t ask, uint32_t max, uint32_t *hits)
{
	static struct hk_answer cpu, gpu;
	uint32_t i, k;
	device(0);
	hk_run(&cpu, seed, n, w, ask, max);
	device(1);
	hk_run(&gpu, seed, n, w, ask, max);
	if (!gpu_ran("holes"))
		return 0;
	device(0);
	*hits += cpu.nhit;
	for (k = 0; k < 5u; k++)
		for (i = 0; i < HL_SCAN; i++)
			if (cpu.fit[k][i] != gpu.fit[k][i]) {
				fprintf(stderr, "FAIL: holes n %u w %u: fit %u of term %u: %016llx (CPU) %016llx (GPU)\n", n, w, k, i,
				        (unsigned long long)cpu.fit[k][i], (unsigned long long)gpu.fit[k][i]);
				return 0;
			}
	if (memcmp(&cpu, &gpu, sizeof cpu) != 0) {
		fprintf(stderr, "FAIL: holes n %u w %u: the hits differ (%u CPU, %u GPU)\n", n, w, cpu.nhit, gpu.nhit);
		return 0;
	}
	return 1;
}

/* ---- STOKE's chains ---- */

#define STK_CHAINS 256u
#define STK_MAXLEN 12u
#define STK_MAXHITS 16u
#define STKP_HIT 2u

struct sk_answer {
	uint32_t nhit;
	uint32_t chain[STK_CHAINS][6];
	uint32_t hit[STK_MAXHITS][2];
	uint64_t slot[STK_MAXHITS][STK_MAXLEN][10];
};

static uint64_t g_rng = UINT64_C(0x9E3779B97F4A7C15);
static uint64_t rnd64(void)
{
	uint64_t z = (g_rng += UINT64_C(0x9E3779B97F4A7C15));
	z = (z ^ (z >> 30)) * UINT64_C(0xBF58476D1CE4E5B9);
	z = (z ^ (z >> 27)) * UINT64_C(0x94D049BB133111EB);
	return z ^ (z >> 31);
}

/* a target a short program computes, of A, B and C at W bits */
static uint64_t sk_target(int kind, uint64_t a, uint64_t b, uint64_t c, uint32_t w)
{
	uint64_t m = w >= 64 ? UINT64_MAX : (UINT64_C(1) << w) - 1u;
	switch (kind) {
	case 0: return (a & (a - 1u)) & m;
	case 1: return (~a & b) & m;
	case 2: return (4u * a + 1u) & m;
	case 3: return (a ^ UINT64_C(0x5DEECE66D)) & m;
	case 4: return (a - b) & m;
	case 5: return ((a & b) | c) & m;
	default: return (a + b) & m;
	}
}

static void sk_run(struct sk_answer *a, uint32_t w, uint32_t np, uint32_t len, uint32_t steps, uint32_t nchains,
                   uint64_t seed, int kind, uint32_t ntests, uint64_t tseed)
{
	uint32_t i, k, t;
	uint64_t m = w >= 64 ? UINT64_MAX : (UINT64_C(1) << w) - 1u;
	memset(a, 0, sizeof *a);
	kit_sk_begin((int32_t)w, (int32_t)np, (int32_t)len, steps, nchains, seed, 1u, kind & 1 ? 1u : 0u);
	g_rng = tseed;
	for (t = 0; t < ntests; t++) {
		uint64_t x[3];
		for (i = 0; i < 3u; i++)
			x[i] = rnd64() & m;
		for (i = 0; i < np; i++)
			kit_sk_test(t, i, x[i]);
		kit_sk_result(t, sk_target(kind, x[0], np > 1 ? x[1] : 7u, np > 2 ? x[2] : 3u, w));
	}
	a->nhit = kit_sk_search();
	for (i = 0; i < nchains && i < STK_CHAINS; i++)
		for (k = 0; k < 6u; k++)
			a->chain[i][k] = kit_sk_chain(i, k);
	for (i = 0; i < a->nhit && i < STK_MAXHITS; i++) {
		a->hit[i][0] = kit_sk_hit(i, 0);
		a->hit[i][1] = kit_sk_hit(i, 1);
		for (t = 0; t < STK_MAXLEN; t++)
			for (k = 0; k < 10u; k++)
				a->slot[i][t][k] = kit_sk_slot(STKP_HIT + i, t, k);
	}
}

static int sk_check(uint32_t w, uint32_t np, uint32_t len, uint32_t steps, uint32_t nchains, uint64_t seed, int kind,
                    uint32_t ntests, uint64_t tseed, uint32_t *hits, uint64_t *props)
{
	static struct sk_answer cpu, gpu;
	uint32_t i, k;
	device(0);
	sk_run(&cpu, w, np, len, steps, nchains, seed, kind, ntests, tseed);
	device(1);
	sk_run(&gpu, w, np, len, steps, nchains, seed, kind, ntests, tseed);
	if (!gpu_ran("stoke"))
		return 0;
	device(0);
	*hits += cpu.nhit;
	for (i = 0; i < nchains; i++) {
		*props += cpu.chain[i][2];
		for (k = 0; k < 6u; k++)
			if (cpu.chain[i][k] != gpu.chain[i][k]) {
				fprintf(stderr, "FAIL: stoke w %u len %u chains %u: chain %u output %u: %u (CPU) %u (GPU)\n", w, len,
				        nchains, i, k, cpu.chain[i][k], gpu.chain[i][k]);
				return 0;
			}
	}
	if (memcmp(&cpu, &gpu, sizeof cpu) != 0) {
		fprintf(stderr, "FAIL: stoke w %u len %u chains %u: the hits differ (%u CPU, %u GPU)\n", w, len, nchains, cpu.nhit,
		        gpu.nhit);
		return 0;
	}
	return 1;
}

/* ---- a per-kernel calibration (tests/isel/gpucal.cmake): each kernel's own time on the GPU ----

 * Every search above runs once with each kernel on the GPU; each dispatch's kernel time (gpudisp.c's log) goes to
 * its slot and kernel: an iteration alone is priced at the longest dispatch's time (its iterations are fewer than
 * the lanes, so they ran at once), an iteration at the largest count at that dispatch's time over its count. */

#define CAL_KERNELS 64

static struct {
	uint32_t slot, n_max, dispatches;
	uint64_t key, lat_fs, exec_at_max;
} g_cal[CAL_KERNELS];
static uint32_t g_ncal, g_cal_lost;

static void cal_log(uint32_t slot, uint64_t key, uint32_t n, uint64_t exec_fs)
{
	uint32_t i;
	for (i = 0; i < g_ncal; i++)
		if (g_cal[i].slot == slot && g_cal[i].key == key)
			break;
	if (i == g_ncal) {
		if (g_ncal == CAL_KERNELS) {
			g_cal_lost++;
			return;
		}
		memset(&g_cal[g_ncal], 0, sizeof g_cal[0]);
		g_cal[g_ncal].slot = slot, g_cal[g_ncal].key = key;
		g_ncal++;
	}
	g_cal[i].dispatches++;
	if (exec_fs > g_cal[i].lat_fs)
		g_cal[i].lat_fs = exec_fs;
	if (n > g_cal[i].n_max || (n == g_cal[i].n_max && exec_fs > g_cal[i].exec_at_max))
		g_cal[i].n_max = n, g_cal[i].exec_at_max = exec_fs;
}

static int calibrate(const char *path, const uint32_t *hn, uint32_t nhn, const uint32_t *hw, uint32_t nhw)
{
	static struct gk_answer ga;
	static struct hk_answer ha;
	static struct sk_answer sa;
	static const struct {
		uint32_t w, np, len, steps, nchains;
		int kind;
		uint32_t ntests;
	} sk[] = {{16u, 2u, 6u, 2000u, 1u, 0, 25u},  {16u, 2u, 6u, 2000u, 8u, 0, 25u},  {64u, 2u, 6u, 2000u, 64u, 6, 20u},
	          {64u, 2u, 6u, 2000u, 256u, 6, 20u}};
	struct ctil_gpu_probe probes[CTIL_GPU_SLOTS_MAX];
	uint32_t i, j, p, np = ctil_gpu_probe(UINT32_MAX, probes, CTIL_GPU_SLOTS_MAX);
	FILE *f;
	ctil_gpu_set_dispatch_log(cal_log);
	device(1);
	/* every slot that probed: each kernel measured on each */
	for (p = 0; p < np; p++) {
		if (!probes[p].ok || !probes[p].lane_fs)
			continue;
		ctil_gpu_force_slot(probes[p].index);
		for (i = 0; i < 4u; i++)
			gk_go(&ga, i * 2u, UINT64_C(0x570CE123456789AB) + i, UINT64_MAX);
		for (i = 0; i < nhn; i++)
			for (j = 0; j < nhw; j++)
				hk_run(&ha, UINT64_C(0x1234567887654321) + i * 31u + j, hn[i], hw[j], (i * 7u + j * 11u) % hn[i],
				       HL_HITS);
		for (i = 0; i < sizeof sk / sizeof *sk; i++)
			sk_run(&sa, sk[i].w, sk[i].np, sk[i].len, sk[i].steps, sk[i].nchains, UINT64_C(0x570CE123456789AB) ^ i,
			       sk[i].kind, sk[i].ntests, UINT64_C(0xC0FFEE) + i);
	}
	ctil_gpu_force_slot(UINT32_MAX);
	ctil_gpu_set_dispatch_log(NULL);
	device(0);
	if (g_cal_lost) {
		fprintf(stderr, "FAIL: calibrate: more than %d kernels, %u dispatches not kept\n", CAL_KERNELS, g_cal_lost);
		return 1;
	}
	f = fopen(path, "a");
	if (!f) {
		fprintf(stderr, "FAIL: calibrate: cannot append to %s\n", path);
		return 1;
	}
	fprintf(f, "# the kernels of tests/isel/gpukern.lisp's searches (tests/isel/gpucal.cmake), each on the GPU\n");
	for (i = 0; i < g_ncal; i++)
		fprintf(f, "kernel %u %016llx %llu %llu %u : %u dispatches\n", g_cal[i].slot, (unsigned long long)g_cal[i].key,
		        (unsigned long long)g_cal[i].lat_fs,
		        (unsigned long long)(g_cal[i].n_max ? g_cal[i].exec_at_max / g_cal[i].n_max : g_cal[i].lat_fs),
		        g_cal[i].n_max, g_cal[i].dispatches);
	if (fclose(f) != 0) {
		fprintf(stderr, "FAIL: calibrate: cannot write %s\n", path);
		return 1;
	}
	printf("PASS: gpukern_run --calibrate: %u kernels into %s\n", g_ncal, path);
	return 0;
}

int main(int argc, char **argv)
{
	static const uint32_t hn[] = {100u, 512u, 700u}, hw[] = {8u, 16u, 32u, 64u};
	static const struct {
		uint32_t w, np, len, steps, nchains;
		int kind;
		uint32_t ntests;
	} sk[] = {
		{8u, 1u, 4u, 300u, 8u, 0, 8u},   {16u, 2u, 6u, 400u, 16u, 1, 12u}, {32u, 2u, 6u, 300u, 64u, 4, 16u},
		{64u, 3u, 8u, 200u, 32u, 5, 10u}, {13u, 1u, 12u, 250u, 256u, 2, 6u}, {64u, 1u, 1u, 150u, 4u, 3, 5u},
		/* STOKE's own sizes: 6 slots, 4000 steps, 8 chains */
		{16u, 2u, 6u, 4000u, 8u, 0, 25u}, {64u, 2u, 6u, 4000u, 8u, 6, 20u},
	};
	uint32_t i, j, hits = 0, sk_hits = 0, nh = 0, ns = 0, parts;
	uint64_t props = 0;
	if (!has_viable_vk_compute()) {
		printf("SKIP: no Vulkan compute device\n");
		return 0;
	}
	if (argc == 3 && !strcmp(argv[1], "--calibrate"))
		return calibrate(argv[2], hn, sizeof hn / sizeof *hn, hw, sizeof hw / sizeof *hw);
	/* each batch as the dispatcher sends it, then in parts of one work group */
	for (parts = 0; parts < 2u; parts++) {
		ctil_gpu_limits(0, parts);
		for (i = 0; i < 4u; i++) {
			static const uint32_t lens[] = {0u, 1u, 3u, 8u};
			if (!gk_check(lens[i], UINT64_C(0x570CE123456789AB) + i, i & 1u ? UINT64_MAX : UINT64_C(0x00FF00FF00FF00FF)))
				return 1;
		}
		if (!gk_trap_check(0u) || !gk_trap_check(4095u))
			return 1;
		for (i = 0; i < sizeof hn / sizeof *hn; i++)
			for (j = 0; j < sizeof hw / sizeof *hw; j++, nh++)
				if (!hk_check(UINT64_C(0x1234567887654321) + i * 31u + j, hn[i], hw[j], (i * 7u + j * 11u) % hn[i], HL_HITS,
				              &hits))
					return 1;
		for (i = 0; i < (parts ? 6u : sizeof sk / sizeof *sk); i++, ns++)
			if (!sk_check(sk[i].w, sk[i].np, sk[i].len, sk[i].steps, sk[i].nchains, UINT64_C(0x570CE123456789AB) ^ i,
			              sk[i].kind, sk[i].ntests, UINT64_C(0xC0FFEE) + i, &sk_hits, &props))
				return 1;
	}
	ctil_gpu_limits(0, 0);
	printf("PASS: gpukern_run: 8 runs of a body of calls and loops, 4 traps, %u hole lookups (%u hits) and %u STOKE "
	       "searches (%u hits, %llu proposals), at once and in parts, the CPU's and the GPU's the same\n",
	       nh, hits, ns, sk_hits, (unsigned long long)props);
	return 0;
}
