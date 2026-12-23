/* cputopo_probe.c - C99 unit tests for runtime A64 HWCAP feature decoding (cpuidrt.h) and
 * Linux/Android sysfs CPU cluster topology probing (cputoport.h).
 * SPDX-License-Identifier: GPL-3.0-or-later */
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE /* u_int in sys/sysctl.h */
#endif
#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CTIL_N(x) x
#include "cpuidrt.h"
#include "cputoport.h"

static int fails = 0;

static void check_u64(const char *name, uint64_t got, uint64_t want)
{
	if (got == want) return;
	fprintf(stderr, "FAIL %s: got 0x%llx, want 0x%llx\n",
	        name, (unsigned long long)got, (unsigned long long)want);
	fails++;
}

static void test_a64_hwcap_decode(void)
{
	/* Tensor G4 / ARMv9.2 full 18-bit mask (matches src/isa/arm/a64/model/g4.lisp and cmake/hostcpu.c) */
	check_u64("g4_full", host_a64_features_from_hwcap(0xefffffffULL, 0x805ef3ffULL), 0x3ffffULL);
	/* Baseline ARMv8.0 */
	check_u64("v80_base", host_a64_features_from_hwcap(0x000000ffULL, 0ULL), 0ULL);
	/* ARMv8.2 + FP16 (bits 9&10) + LSE (bit 8) + DotProd (bit 20) */
	check_u64("v82_fp16_lse_dp", host_a64_features_from_hwcap(0x00100700ULL, 0ULL), 0x23ULL);
	/* Partial FP16 (only FPHP or only ASIMDHP) must NOT set bit 0 */
	check_u64("partial_fp16_a", host_a64_features_from_hwcap(1ULL << 9, 0ULL), 0ULL);
	check_u64("partial_fp16_b", host_a64_features_from_hwcap(1ULL << 10, 0ULL), 0ULL);
	/* Partial PAuth (only PACA or only PACG) must NOT set bit 8 */
	check_u64("partial_pauth_a", host_a64_features_from_hwcap(1ULL << 30, 0ULL), 0ULL);
	check_u64("partial_pauth_b", host_a64_features_from_hwcap(1ULL << 31, 0ULL), 0ULL);
	/* Individual HWCAP2 bits -> bits 10..16 */
	check_u64("hwcap2_sve2",    host_a64_features_from_hwcap(0ULL, 1ULL << 1),  1ULL << 10);
	check_u64("hwcap2_i8mm",    host_a64_features_from_hwcap(0ULL, 1ULL << 13), 1ULL << 11);
	check_u64("hwcap2_bf16",    host_a64_features_from_hwcap(0ULL, 1ULL << 14), 1ULL << 12);
	check_u64("hwcap2_bti",     host_a64_features_from_hwcap(0ULL, 1ULL << 17), 1ULL << 13);
	check_u64("hwcap2_mte",     host_a64_features_from_hwcap(0ULL, 1ULL << 18), 1ULL << 14);
	check_u64("hwcap2_frintts", host_a64_features_from_hwcap(0ULL, 1ULL << 8),  1ULL << 15);
	check_u64("hwcap2_dgh",     host_a64_features_from_hwcap(0ULL, 1ULL << 15), 1ULL << 16);
	/* HWCAP bit 24 is DIT, bit 27 is FLAGM, bit 25 is USCAT (FEAT_LSE2). */
	check_u64("hwcap_dit_not_flagm", host_a64_features_from_hwcap(1ULL << 24, 0ULL), 0ULL);
	check_u64("hwcap_flagm",         host_a64_features_from_hwcap(1ULL << 27, 0ULL), 1ULL << 6);
	check_u64("hwcap_lse2_uscat",    host_a64_features_from_hwcap(1ULL << 25, 0ULL), 1ULL << 17);
}

static int mock_apple_feat(const char *name, void *ctx)
{
	const char *const *keys = (const char *const *)ctx;
	size_t i;

	for (i = 0; keys && keys[i]; i++) {
		if (strcmp(keys[i], name) == 0) return 1;
	}
	return 0;
}

static int mock_win32_pf(uint32_t pf, void *ctx)
{
	const uint32_t *list = (const uint32_t *)ctx;
	size_t i;

	for (i = 0; list && list[i] != 0; i++) {
		if (list[i] == pf) return 1;
	}
	return 0;
}

static void test_apple_and_win32_a64_features(void)
{
	/* Apple M1/M2 baseline: FP16, LSE, RDM, JSCVT, LRCPC, DotProd, FlagM, LRCPC2, PAuth, FRINTTS */
	static const char *const apple_m1[] = {
		"hw.optional.arm.FEAT_FP16", "hw.optional.arm.FEAT_LSE", "hw.optional.arm.FEAT_RDM",
		"hw.optional.arm.FEAT_JSCVT", "hw.optional.arm.FEAT_LRCPC", "hw.optional.arm.FEAT_DotProd",
		"hw.optional.arm.FEAT_FlagM", "hw.optional.arm.FEAT_LRCPC2", "hw.optional.arm.FEAT_PAuth",
		"hw.optional.arm.FEAT_FRINTTS", NULL
	};
	/* Apple M2/M3/M4 adds I8MM, BF16, BTI */
	static const char *const apple_m4[] = {
		"hw.optional.arm.FEAT_FP16", "hw.optional.arm.FEAT_LSE", "hw.optional.arm.FEAT_RDM",
		"hw.optional.arm.FEAT_JSCVT", "hw.optional.arm.FEAT_LRCPC", "hw.optional.arm.FEAT_DotProd",
		"hw.optional.arm.FEAT_FlagM", "hw.optional.arm.FEAT_LRCPC2", "hw.optional.arm.FEAT_PAuth",
		"hw.optional.arm.FEAT_I8MM", "hw.optional.arm.FEAT_BF16", "hw.optional.arm.FEAT_BTI",
		"hw.optional.arm.FEAT_FRINTTS", NULL
	};
	/* Legacy Darwin sysctl names */
	static const char *const apple_legacy[] = {
		"hw.optional.neon_fp16", "hw.optional.armv8_1_atomics", NULL
	};
	/* Full 18-bit Apple table */
	static const char *const apple_all[] = {
		"hw.optional.arm.FEAT_FP16", "hw.optional.arm.FEAT_LSE", "hw.optional.arm.FEAT_RDM",
		"hw.optional.arm.FEAT_JSCVT", "hw.optional.arm.FEAT_LRCPC", "hw.optional.arm.FEAT_DotProd",
		"hw.optional.arm.FEAT_FlagM", "hw.optional.arm.FEAT_LRCPC2", "hw.optional.arm.FEAT_PAuth",
		"hw.optional.arm.FEAT_SVE", "hw.optional.arm.FEAT_SVE2", "hw.optional.arm.FEAT_I8MM",
		"hw.optional.arm.FEAT_BF16", "hw.optional.arm.FEAT_BTI", "hw.optional.arm.FEAT_MTE",
		"hw.optional.arm.FEAT_FRINTTS", "hw.optional.arm.FEAT_DGH", "hw.optional.arm.FEAT_LSE2", NULL
	};
	/* Windows ARM64 profiles */
	static const uint32_t win_snapdragon[] = {
		CTIL_PF_ARM_V82_FP16, CTIL_PF_ARM_V81_ATOMIC, CTIL_PF_ARM_V83_JSCVT,
		CTIL_PF_ARM_V83_LRCPC, CTIL_PF_ARM_V82_DP, CTIL_PF_ARM_V82_I8MM, 0
	};
	static const uint32_t win_sve2[] = {
		CTIL_PF_ARM_V81_ATOMIC, CTIL_PF_ARM_SVE, CTIL_PF_ARM_SVE2,
		CTIL_PF_ARM_SVE_I8MM, CTIL_PF_ARM_SVE_BF16, 0
	};
	static const uint32_t win_empty[] = { 0 };

	check_u64("apple_empty",  ctil_a64_features_from_apple_probe(mock_apple_feat, NULL), 0ULL);
	check_u64("apple_m1",     ctil_a64_features_from_apple_probe(mock_apple_feat, (void *)apple_m1),
	          0x01ffULL | (1ULL << 15));
	check_u64("apple_m4",     ctil_a64_features_from_apple_probe(mock_apple_feat, (void *)apple_m4),
	          0x01ffULL | (1ULL << 11) | (1ULL << 12) | (1ULL << 13) | (1ULL << 15));
	check_u64("apple_legacy", ctil_a64_features_from_apple_probe(mock_apple_feat, (void *)apple_legacy), 0x3ULL);
	check_u64("apple_all18",  ctil_a64_features_from_apple_probe(mock_apple_feat, (void *)apple_all), 0x3ffffULL);

	check_u64("win_empty",    ctil_a64_features_from_win32_probe(mock_win32_pf, (void *)win_empty), 0ULL);
	check_u64("win_snap",     ctil_a64_features_from_win32_probe(mock_win32_pf, (void *)win_snapdragon),
	          (1ULL << 0) | (1ULL << 1) | (1ULL << 3) | (1ULL << 4) | (1ULL << 5) | (1ULL << 11));
	check_u64("win_sve2",     ctil_a64_features_from_win32_probe(mock_win32_pf, (void *)win_sve2),
	          (1ULL << 1) | (1ULL << 9) | (1ULL << 10) | (1ULL << 11) | (1ULL << 12));
}

static void test_portable_win32_and_apple_topo(void)
{
	/* 1. Windows Intel hybrid: 2 P-cores (2-way SMT, eff=1, cpus 0..3) + 4 E-cores (1-way, eff=0, cpus 4..7) + shared 24M L3 */
	static const ctil_win32_core_desc_t intel_cores[] = {
		{ 0x03ULL, 0ULL, 1U, 0U }, { 0x0cULL, 0ULL, 1U, 0U },
		{ 0x10ULL, 0ULL, 0U, 0U }, { 0x20ULL, 0ULL, 0U, 0U },
		{ 0x40ULL, 0ULL, 0U, 0U }, { 0x80ULL, 0ULL, 0U, 0U },
	};
	static const ctil_win32_l3_desc_t intel_l3[] = {
		{ 0xffULL, 0ULL, 24576U },
	};
	/* 2. Windows AMD X3D asymmetric L3: 2 CCDs (eff=0 all, 96M CCD0 cpus 0..3, 32M CCD1 cpus 4..7) */
	static const ctil_win32_core_desc_t x3d_cores[] = {
		{ 0x03ULL, 0ULL, 0U, 0U }, { 0x0cULL, 0ULL, 0U, 0U },
		{ 0x30ULL, 0ULL, 0U, 0U }, { 0xc0ULL, 0ULL, 0U, 0U },
	};
	static const ctil_win32_l3_desc_t x3d_l3[] = {
		{ 0x0fULL, 0ULL, 98304U }, { 0xf0ULL, 0ULL, 32768U },
	};
	/* 3. Windows >64-CPU multi-group (group 0 cpus 0..1, group 1 cpus 64..65) */
	static const ctil_win32_core_desc_t mg_cores[] = {
		{ 0x03ULL, 0ULL, 0U, 0U }, { 0ULL, 0x03ULL, 0U, 0U },
	};
	static const ctil_win32_l3_desc_t mg_l3[] = {
		{ 0x03ULL, 0ULL, 32768U }, { 0ULL, 0x03ULL, 32768U },
	};
	/* 4. Windows 3-tier ARM64 big.LITTLE (eff 0, 1, 2) */
	static const ctil_win32_core_desc_t arm3_cores[] = {
		{ 0x01ULL, 0ULL, 0U, 1U }, { 0x02ULL, 0ULL, 1U, 1U }, { 0x04ULL, 0ULL, 2U, 1U },
	};
	/* 5. Apple Silicon M-series (8 P-cores + 4 E-cores, clock_mhz=0 -> nominal 1000 MHz) */
	static const ctil_apple_perflevel_t apple_pe[] = {
		{ 8U, 8U, 16384U, 0U },
		{ 4U, 4U, 4096U, 0U },
	};
	/* 6. Single-level Intel Mac fallback (4 cores / 8 logical, 2-way SMT, 3200 MHz) */
	static const ctil_apple_perflevel_t apple_intel[] = {
		{ 8U, 4U, 12288U, 3200U },
	};
	uint32_t n;

	n = ctil_topo_build_win32(intel_cores, 6, intel_l3, 1, 0U);
	check_u64("win_intel_n",      n, 2);
	check_u64("win_intel_p_mask", host_cputopo_field(0, 0), 0x0fULL);
	check_u64("win_intel_p_cor",  host_cputopo_field(0, 2), 2);
	check_u64("win_intel_p_smt",  host_cputopo_field(0, 3), 2);
	check_u64("win_intel_p_mhz",  host_cputopo_field(0, 4), CTIL_TOPO_DEFAULT_MHZ);
	check_u64("win_intel_p_l3",   host_cputopo_field(0, 5), 24576ULL);
	check_u64("win_intel_p_cap",  host_cputopo_field(0, 6), 1024ULL);
	check_u64("win_intel_p_midr", host_cputopo_field(0, 7), 0ULL);
	check_u64("win_intel_e_mask", host_cputopo_field(1, 0), 0xf0ULL);
	check_u64("win_intel_e_cor",  host_cputopo_field(1, 2), 4);
	check_u64("win_intel_e_smt",  host_cputopo_field(1, 3), 1);
	check_u64("win_intel_e_cap",  host_cputopo_field(1, 6), 512ULL);
	check_u64("win_intel_e_midr", host_cputopo_field(1, 7), 1ULL);

	n = ctil_topo_build_win32(x3d_cores, 4, x3d_l3, 2, 5700U);
	check_u64("win_x3d_n",       n, 2);
	check_u64("win_x3d_c0_mask", host_cputopo_field(0, 0), 0x0fULL);
	check_u64("win_x3d_c0_cor",  host_cputopo_field(0, 2), 2);
	check_u64("win_x3d_c0_smt",  host_cputopo_field(0, 3), 2);
	check_u64("win_x3d_c0_mhz",  host_cputopo_field(0, 4), 5700ULL);
	check_u64("win_x3d_c0_l3",   host_cputopo_field(0, 5), 98304ULL);
	check_u64("win_x3d_c0_cap",  host_cputopo_field(0, 6), 1024ULL);
	check_u64("win_x3d_c1_mask", host_cputopo_field(1, 0), 0xf0ULL);
	check_u64("win_x3d_c1_l3",   host_cputopo_field(1, 5), 32768ULL);
	check_u64("win_x3d_c1_cap",  host_cputopo_field(1, 6), 1024ULL);

	n = ctil_topo_build_win32(mg_cores, 2, mg_l3, 2, 3000U);
	check_u64("win_mg_n",       n, 2);
	check_u64("win_mg_c0_lo",   host_cputopo_field(0, 0), 0x03ULL);
	check_u64("win_mg_c0_hi",   host_cputopo_field(0, 1), 0ULL);
	check_u64("win_mg_c1_lo",   host_cputopo_field(1, 0), 0ULL);
	check_u64("win_mg_c1_hi",   host_cputopo_field(1, 1), 0x03ULL);

	n = ctil_topo_build_win32(arm3_cores, 3, NULL, 0, 0U);
	check_u64("win_arm3_n",     n, 3);
	check_u64("win_arm3_c0",    host_cputopo_field(0, 6), 341ULL);
	check_u64("win_arm3_c1",    host_cputopo_field(1, 6), 682ULL);
	check_u64("win_arm3_c2",    host_cputopo_field(2, 6), 1024ULL);

	n = ctil_topo_build_apple(apple_pe, 2);
	check_u64("apple_pe_n",      n, 2);
	check_u64("apple_pe_p_mask", host_cputopo_field(0, 0), 0x0ffULL);
	check_u64("apple_pe_p_cor",  host_cputopo_field(0, 2), 8);
	check_u64("apple_pe_p_smt",  host_cputopo_field(0, 3), 1);
	check_u64("apple_pe_p_mhz",  host_cputopo_field(0, 4), CTIL_TOPO_DEFAULT_MHZ);
	check_u64("apple_pe_p_l2",   host_cputopo_field(0, 5), 16384ULL);
	check_u64("apple_pe_p_cap",  host_cputopo_field(0, 6), 1024ULL);
	check_u64("apple_pe_e_mask", host_cputopo_field(1, 0), 0xf00ULL);
	check_u64("apple_pe_e_cor",  host_cputopo_field(1, 2), 4);
	check_u64("apple_pe_e_l2",   host_cputopo_field(1, 5), 4096ULL);
	check_u64("apple_pe_e_cap",  host_cputopo_field(1, 6), 512ULL);

	/* Apple QoS tier classification from cluster masks */
	check_u64("apple_qos_empty", (uint64_t)ctil_apple_qos_tier_for_mask(0ULL, 0ULL), 0ULL);
	check_u64("apple_qos_p",     (uint64_t)ctil_apple_qos_tier_for_mask(0x0ffULL, 0ULL), 2ULL);
	check_u64("apple_qos_e",     (uint64_t)ctil_apple_qos_tier_for_mask(0xf00ULL, 0ULL), 1ULL);
	check_u64("apple_qos_mix",   (uint64_t)ctil_apple_qos_tier_for_mask(0x101ULL, 0ULL), 3ULL);
	check_u64("apple_qos_full",  (uint64_t)ctil_apple_qos_tier_for_mask(0xfffULL, 0ULL), 0ULL);

	n = ctil_topo_build_apple(apple_intel, 1);
	check_u64("apple_intel_n",   n, 1);
	check_u64("apple_intel_cor", host_cputopo_field(0, 2), 4);
	check_u64("apple_intel_smt", host_cputopo_field(0, 3), 2);
	check_u64("apple_intel_mhz", host_cputopo_field(0, 4), 3200ULL);
	check_u64("apple_intel_cap", host_cputopo_field(0, 6), 1024ULL);
	check_u64("apple_intel_qos", (uint64_t)ctil_apple_qos_tier_for_mask(0x0fULL, 0ULL), 0ULL);
}

#if defined(__linux__) || defined(__ANDROID__)
#include <sys/stat.h>
#include <unistd.h>

static void mk_dir(const char *p)
{
	(void)mkdir(p, 0755);
}

static void write_file(const char *p, const char *s)
{
	FILE *f = fopen(p, "w");
	if (!f) {
		fprintf(stderr, "FAIL write_file: cannot open %s\n", p);
		fails++;
		return;
	}
	fputs(s, f);
	fclose(f);
}

static void mk_cpu(const char *root, unsigned n, const char *sib, int use_legacy_sib,
                   const char *midr, const char *freq, const char *cap,
                   const char *l3id, const char *l3sz)
{
	char p[512];

	snprintf(p, sizeof p, "%s/cpu%u", root, n); mk_dir(p);
	snprintf(p, sizeof p, "%s/cpu%u/topology", root, n); mk_dir(p);
	if (use_legacy_sib) {
		snprintf(p, sizeof p, "%s/cpu%u/topology/thread_siblings_list", root, n);
	} else {
		snprintf(p, sizeof p, "%s/cpu%u/topology/core_cpus_list", root, n);
	}
	write_file(p, sib);

	if (midr) {
		snprintf(p, sizeof p, "%s/cpu%u/regs", root, n); mk_dir(p);
		snprintf(p, sizeof p, "%s/cpu%u/regs/identification", root, n); mk_dir(p);
		snprintf(p, sizeof p, "%s/cpu%u/regs/identification/midr_el1", root, n);
		write_file(p, midr);
	}
	if (freq) {
		snprintf(p, sizeof p, "%s/cpu%u/cpufreq", root, n); mk_dir(p);
		snprintf(p, sizeof p, "%s/cpu%u/cpufreq/cpuinfo_max_freq", root, n);
		write_file(p, freq);
	}
	if (cap) {
		snprintf(p, sizeof p, "%s/cpu%u/cpu_capacity", root, n);
		write_file(p, cap);
	}
	if (l3id && l3sz) {
		snprintf(p, sizeof p, "%s/cpu%u/cache", root, n); mk_dir(p);
		snprintf(p, sizeof p, "%s/cpu%u/cache/index3", root, n); mk_dir(p);
		snprintf(p, sizeof p, "%s/cpu%u/cache/index3/id", root, n);
		write_file(p, l3id);
		snprintf(p, sizeof p, "%s/cpu%u/cache/index3/size", root, n);
		write_file(p, l3sz);
	}
}

static void test_sysfs_big_little(const char *scratch)
{
	char root[384], p[512];
	uint32_t n;

	/* 1. Missing directory -> 0 clusters */
	snprintf(root, sizeof root, "%s/nonexistent", scratch);
	check_u64("missing_dir", ctil_topo_probe_dir(root), 0);
	check_u64("missing_count", host_cputopo_count(), 0);

	/* 2. Synthetic 3-cluster big.LITTLE (A520 x4, A720 x3, X4 x1) */
	snprintf(root, sizeof root, "%s/biglittle", scratch);
	mk_dir(root);
	snprintf(p, sizeof p, "%s/online", root);
	write_file(p, "0-7\n");

	mk_cpu(root, 0, "0\n", 0, "0x00000000410fd801\n", "1950000\n", "191\n",  NULL, NULL);
	mk_cpu(root, 1, "1\n", 0, "0x00000000410fd801\n", "1950000\n", "191\n",  NULL, NULL);
	mk_cpu(root, 2, "2\n", 0, "0x00000000410fd801\n", "1950000\n", "191\n",  NULL, NULL);
	mk_cpu(root, 3, "3\n", 0, "0x00000000410fd801\n", "1950000\n", "191\n",  NULL, NULL);
	mk_cpu(root, 4, "4\n", 0, "0x00000000410fd811\n", "2600000\n", "741\n",  NULL, NULL);
	mk_cpu(root, 5, "5\n", 0, "0x00000000410fd811\n", "2600000\n", "741\n",  NULL, NULL);
	mk_cpu(root, 6, "6\n", 0, "0x00000000410fd811\n", "2600000\n", "741\n",  NULL, NULL);
	mk_cpu(root, 7, "7\n", 0, "0x00000000410fd821\n", "3105000\n", "1024\n", NULL, NULL);

	n = ctil_topo_probe_dir(root);
	check_u64("bl_nclusters", n, 3);
	check_u64("bl_count", host_cputopo_count(), 3);
	/* Cluster 0: A520 cpus 0..3 */
	check_u64("bl_c0_mask",  host_cputopo_field(0, 0), 0x0fULL);
	check_u64("bl_c0_cores", host_cputopo_field(0, 2), 4);
	check_u64("bl_c0_smt",   host_cputopo_field(0, 3), 1);
	check_u64("bl_c0_mhz",   host_cputopo_field(0, 4), 1950);
	check_u64("bl_c0_cap",   host_cputopo_field(0, 6), 191);
	check_u64("bl_c0_midr",  host_cputopo_field(0, 7), 0x41d80ULL);
	/* Cluster 1: A720 cpus 4..6 */
	check_u64("bl_c1_mask",  host_cputopo_field(1, 0), 0x70ULL);
	check_u64("bl_c1_cores", host_cputopo_field(1, 2), 3);
	check_u64("bl_c1_mhz",   host_cputopo_field(1, 4), 2600);
	check_u64("bl_c1_cap",   host_cputopo_field(1, 6), 741);
	check_u64("bl_c1_midr",  host_cputopo_field(1, 7), 0x41d81ULL);
	/* Cluster 2: X4 cpu 7 */
	check_u64("bl_c2_mask",  host_cputopo_field(2, 0), 0x80ULL);
	check_u64("bl_c2_cores", host_cputopo_field(2, 2), 1);
	check_u64("bl_c2_mhz",   host_cputopo_field(2, 4), 3105);
	check_u64("bl_c2_cap",   host_cputopo_field(2, 6), 1024);
	check_u64("bl_c2_midr",  host_cputopo_field(2, 7), 0x41d82ULL);
	/* Out-of-bounds index/field */
	check_u64("bl_oob_idx",   host_cputopo_field(3, 0), 0);
	check_u64("bl_oob_field", host_cputopo_field(0, 99), 0);

	/* 3. Legacy thread_siblings_list fallback + 2-way SMT + asymmetric L3 (96M vs 32M) */
	snprintf(root, sizeof root, "%s/asym_l3", scratch);
	mk_dir(root);
	snprintf(p, sizeof p, "%s/online", root);
	write_file(p, "0-3\n");
	mk_cpu(root, 0, "0,1\n", 1, NULL, "5700000\n", NULL, "0\n", "96M\n");
	mk_cpu(root, 1, "0,1\n", 1, NULL, "5700000\n", NULL, "0\n", "96M\n");
	mk_cpu(root, 2, "2,3\n", 1, NULL, "5700000\n", NULL, "1\n", "32768K\n");
	mk_cpu(root, 3, "2,3\n", 1, NULL, "5700000\n", NULL, "1\n", "32768K\n");

	n = ctil_topo_probe_dir(root);
	check_u64("l3_nclusters", n, 2);
	check_u64("l3_c0_mask",   host_cputopo_field(0, 0), 0x3ULL);
	check_u64("l3_c0_cores",  host_cputopo_field(0, 2), 1);
	check_u64("l3_c0_smt",    host_cputopo_field(0, 3), 2);
	check_u64("l3_c0_l3",     host_cputopo_field(0, 5), 98304ULL);
	check_u64("l3_c1_mask",   host_cputopo_field(1, 0), 0xcULL);
	check_u64("l3_c1_cores",  host_cputopo_field(1, 2), 1);
	check_u64("l3_c1_smt",    host_cputopo_field(1, 3), 2);
	check_u64("l3_c1_l3",     host_cputopo_field(1, 5), 32768ULL);

	/* 4. Live host /sys/devices/system/cpu probe */
	ctil_topo_probed = 0;
	n = host_cputopo_probe();
	if (n < 1 || (host_cputopo_field(0, 0) | host_cputopo_field(0, 1)) == 0 ||
	    host_cputopo_field(0, 2) < 1) {
		fprintf(stderr, "FAIL live_sysfs: n=%u mask=0x%llx cores=%llu\n", n,
		        (unsigned long long)host_cputopo_field(0, 0),
		        (unsigned long long)host_cputopo_field(0, 2));
		fails++;
	}
}
#endif

int main(int argc, char **argv)
{
	test_a64_hwcap_decode();
	test_apple_and_win32_a64_features();
	test_portable_win32_and_apple_topo();
#if defined(__linux__) || defined(__ANDROID__)
	if (argc > 1 && argv[1][0]) {
		mk_dir(argv[1]);
		test_sysfs_big_little(argv[1]);
	} else {
		char tmpl[] = "/tmp/xspe-cputopo-XXXXXX";
		char *dir = mkdtemp(tmpl);
		if (!dir) {
			fprintf(stderr, "FAIL mkdtemp\n");
			return 1;
		}
		test_sysfs_big_little(dir);
	}
#else
	(void)argc;
	(void)argv;
#endif
	if (fails > 0) {
		fprintf(stderr, "cputopo_probe: %d failed\n", fails);
		return 1;
	}
	printf("cputopo_probe: OK\n");
	return 0;
}
