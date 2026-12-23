/* cpuidrt.h - runtime host CPU feature probes (src/lib/hosts.lisp):
 *   x86 / x86-64: CPUID and XGETBV0 ([SDM] Vol. 2A), for xcc -march=native / --host-cpu.
 *   AArch64:
 *     - Linux / Android: getauxval(AT_HWCAP / AT_HWCAP2) and prctl(PR_SVE_GET_VL / PR_GET_TAGGED_ADDR_CTRL).
 *     - macOS / iOS: sysctlbyname("hw.optional.arm.FEAT_*").
 *     - Windows ARM64: IsProcessorFeaturePresent(PF_ARM_V8* / PF_ARM_SVE*).
 *   All AArch64 probes normalize into the same 17-bit feature mask matching cmake/hostcpu.c and
 *   src/isa/a64/model/g4.lisp; the decoders are portable and unit-tested directly on Linux.
 * Included by each platform resolute once.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef CTIL_CPUIDRT_H
#define CTIL_CPUIDRT_H

#include <stddef.h>
#include <stdint.h>

#if (defined(__x86_64__) || defined(__i386__)) && defined(__GNUC__)
#include <cpuid.h>

uint32_t CTIL_N(host_cpuid_ok)(void) { return 1; }

uint32_t CTIL_N(host_cpuid)(uint32_t leaf, uint32_t sub, uint32_t reg)
{
	unsigned r[4] = {0, 0, 0, 0};

	__cpuid_count(leaf, sub, r[0], r[1], r[2], r[3]);
	return reg < 4 ? r[reg] : 0;
}

uint64_t CTIL_N(host_xgetbv0)(void)
{
	uint32_t lo, hi;

	__asm__ volatile(".byte 0x0f, 0x01, 0xd0" : "=a"(lo), "=d"(hi) : "c"(0));
	return ((uint64_t)hi << 32) | lo;
}
#elif (defined(_M_X64) || defined(_M_IX86)) && defined(_MSC_VER)
#include <intrin.h>

uint32_t CTIL_N(host_cpuid_ok)(void) { return 1; }

uint32_t CTIL_N(host_cpuid)(uint32_t leaf, uint32_t sub, uint32_t reg)
{
	int r[4] = {0, 0, 0, 0};

	__cpuidex(r, (int)leaf, (int)sub);
	return reg < 4 ? (uint32_t)r[reg] : 0;
}

uint64_t CTIL_N(host_xgetbv0)(void)
{
	return (uint64_t)_xgetbv(0);
}
#else
uint32_t CTIL_N(host_cpuid_ok)(void) { return 0; }
uint32_t CTIL_N(host_cpuid)(uint32_t leaf, uint32_t sub, uint32_t reg) { (void)leaf; (void)sub; (void)reg; return 0; }
uint64_t CTIL_N(host_xgetbv0)(void) { return 0; }
#endif

/* Portable AArch64 AT_HWCAP / AT_HWCAP2 -> normalized 18-bit feature mask (matches cmake/hostcpu.c
 * and src/isa/arm/a64/model/g4.lisp):
 *   bit  0: fp16     (HWCAP FPHP[9] & ASIMDHP[10])
 *   bit  1: lse      (HWCAP ATOMICS[8])
 *   bit  2: rdm      (HWCAP ASIMDRDM[12])
 *   bit  3: jscvt    (HWCAP JSCVT[13])
 *   bit  4: rcpc     (HWCAP LRCPC[15])
 *   bit  5: dotprod  (HWCAP ASIMDDP[20])
 *   bit  6: flagm    (HWCAP FLAGM[27])
 *   bit  7: rcpc2    (HWCAP ILRCPC[26])
 *   bit  8: pauth    (HWCAP PACA[30] & PACG[31])
 *   bit  9: sve      (HWCAP SVE[22])
 *   bit 10: sve2     (HWCAP2 SVE2[1])
 *   bit 11: i8mm     (HWCAP2 SVEI8MM[9] | I8MM[13])
 *   bit 12: bf16     (HWCAP2 SVEBF16[12] | BF16[14])
 *   bit 13: bti      (HWCAP2 BTI[17])
 *   bit 14: mte      (HWCAP2 MTE[18])
 *   bit 15: frintts  (HWCAP2 FRINT[8])
 *   bit 16: dgh      (HWCAP2 DGH[15])
 *   bit 17: lse2     (HWCAP USCAT[25]) */
uint64_t CTIL_N(host_a64_features_from_hwcap)(uint64_t h1, uint64_t h2)
{
	uint64_t f = 0;

	if (((h1 >> 9) & 1ULL) && ((h1 >> 10) & 1ULL)) f |= 1ULL << 0;  /* fp16 */
	if ((h1 >> 8) & 1ULL) f |= 1ULL << 1;                            /* lse */
	if ((h1 >> 12) & 1ULL) f |= 1ULL << 2;                           /* rdm */
	if ((h1 >> 13) & 1ULL) f |= 1ULL << 3;                           /* jscvt */
	if ((h1 >> 15) & 1ULL) f |= 1ULL << 4;                           /* rcpc */
	if ((h1 >> 20) & 1ULL) f |= 1ULL << 5;                           /* dotprod */
	if ((h1 >> 27) & 1ULL) f |= 1ULL << 6;                           /* flagm */
	if ((h1 >> 26) & 1ULL) f |= 1ULL << 7;                           /* rcpc2 */
	if (((h1 >> 30) & 1ULL) && ((h1 >> 31) & 1ULL)) f |= 1ULL << 8;  /* pauth */
	if ((h1 >> 22) & 1ULL) f |= 1ULL << 9;                           /* sve */
	if ((h2 >> 1) & 1ULL) f |= 1ULL << 10;                           /* sve2 */
	if (((h2 >> 9) & 1ULL) || ((h2 >> 13) & 1ULL)) f |= 1ULL << 11;  /* i8mm */
	if (((h2 >> 12) & 1ULL) || ((h2 >> 14) & 1ULL)) f |= 1ULL << 12; /* bf16 */
	if ((h2 >> 17) & 1ULL) f |= 1ULL << 13;                          /* bti */
	if ((h2 >> 18) & 1ULL) f |= 1ULL << 14;                          /* mte */
	if ((h2 >> 8) & 1ULL) f |= 1ULL << 15;                           /* frintts */
	if ((h2 >> 15) & 1ULL) f |= 1ULL << 16;                          /* dgh */
	if ((h1 >> 25) & 1ULL) f |= 1ULL << 17;                          /* lse2 */
	return f;
}

/* Portable macOS / iOS sysctlbyname("hw.optional.arm.FEAT_*") -> normalized 18-bit A64 feature mask.
 * HAS_FEAT(name, ctx) returns nonzero when sysctl key NAME is present and nonzero. */
static inline uint64_t ctil_a64_features_from_apple_probe(int (*has_feat)(const char *, void *), void *ctx)
{
	uint64_t f = 0;

	if (!has_feat) return 0;
	if (has_feat("hw.optional.arm.FEAT_FP16", ctx) || has_feat("hw.optional.neon_fp16", ctx))
		f |= 1ULL << 0;  /* fp16 */
	if (has_feat("hw.optional.arm.FEAT_LSE", ctx) || has_feat("hw.optional.armv8_1_atomics", ctx))
		f |= 1ULL << 1;  /* lse */
	if (has_feat("hw.optional.arm.FEAT_RDM", ctx))     f |= 1ULL << 2;  /* rdm */
	if (has_feat("hw.optional.arm.FEAT_JSCVT", ctx))   f |= 1ULL << 3;  /* jscvt */
	if (has_feat("hw.optional.arm.FEAT_LRCPC", ctx))   f |= 1ULL << 4;  /* rcpc */
	if (has_feat("hw.optional.arm.FEAT_DotProd", ctx)) f |= 1ULL << 5;  /* dotprod */
	if (has_feat("hw.optional.arm.FEAT_FlagM", ctx))   f |= 1ULL << 6;  /* flagm */
	if (has_feat("hw.optional.arm.FEAT_LRCPC2", ctx))  f |= 1ULL << 7;  /* rcpc2 */
	if (has_feat("hw.optional.arm.FEAT_PAuth", ctx))   f |= 1ULL << 8;  /* pauth */
	if (has_feat("hw.optional.arm.FEAT_SVE", ctx))     f |= 1ULL << 9;  /* sve */
	if (has_feat("hw.optional.arm.FEAT_SVE2", ctx))    f |= 1ULL << 10; /* sve2 */
	if (has_feat("hw.optional.arm.FEAT_I8MM", ctx))    f |= 1ULL << 11; /* i8mm */
	if (has_feat("hw.optional.arm.FEAT_BF16", ctx))    f |= 1ULL << 12; /* bf16 */
	if (has_feat("hw.optional.arm.FEAT_BTI", ctx))     f |= 1ULL << 13; /* bti */
	if (has_feat("hw.optional.arm.FEAT_MTE", ctx))     f |= 1ULL << 14; /* mte */
	if (has_feat("hw.optional.arm.FEAT_FRINTTS", ctx)) f |= 1ULL << 15; /* frintts */
	if (has_feat("hw.optional.arm.FEAT_DGH", ctx))     f |= 1ULL << 16; /* dgh */
	if (has_feat("hw.optional.arm.FEAT_LSE2", ctx))    f |= 1ULL << 17; /* lse2 */
	return f;
}

/* Official Windows winnt.h PF_ARM_* feature IDs for IsProcessorFeaturePresent(). */
#define CTIL_PF_ARM_V81_ATOMIC   34U /* PF_ARM_V81_ATOMIC_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_V82_DP       43U /* PF_ARM_V82_DP_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_V83_JSCVT    44U /* PF_ARM_V83_JSCVT_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_V83_LRCPC    45U /* PF_ARM_V83_LRCPC_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_SVE          46U /* PF_ARM_SVE_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_SVE2         47U /* PF_ARM_SVE2_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_SVE_BF16     52U /* PF_ARM_SVE_BF16_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_SVE_I8MM     57U /* PF_ARM_SVE_I8MM_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_V82_I8MM     66U /* PF_ARM_V82_I8MM_INSTRUCTIONS_AVAILABLE */
#define CTIL_PF_ARM_V82_FP16     67U /* PF_ARM_V82_FP16_INSTRUCTIONS_AVAILABLE */

/* Portable Windows ARM64 IsProcessorFeaturePresent(PF_ARM_*) -> normalized 18-bit A64 feature mask. */
static inline uint64_t ctil_a64_features_from_win32_probe(int (*has_pf)(uint32_t, void *), void *ctx)
{
	uint64_t f = 0;

	if (!has_pf) return 0;
	if (has_pf(CTIL_PF_ARM_V82_FP16, ctx)) f |= 1ULL << 0;  /* fp16 */
	if (has_pf(CTIL_PF_ARM_V81_ATOMIC, ctx)) f |= 1ULL << 1; /* lse */
	if (has_pf(CTIL_PF_ARM_V83_JSCVT, ctx)) f |= 1ULL << 3;  /* jscvt */
	if (has_pf(CTIL_PF_ARM_V83_LRCPC, ctx)) f |= 1ULL << 4;  /* rcpc */
	if (has_pf(CTIL_PF_ARM_V82_DP, ctx)) f |= 1ULL << 5;     /* dotprod */
	if (has_pf(CTIL_PF_ARM_SVE, ctx)) f |= 1ULL << 9;        /* sve */
	if (has_pf(CTIL_PF_ARM_SVE2, ctx)) f |= 1ULL << 10;      /* sve2 */
	if (has_pf(CTIL_PF_ARM_V82_I8MM, ctx) || has_pf(CTIL_PF_ARM_SVE_I8MM, ctx))
		f |= 1ULL << 11;                                      /* i8mm */
	if (has_pf(CTIL_PF_ARM_SVE_BF16, ctx)) f |= 1ULL << 12;  /* bf16 */
	return f;
}

#if defined(__aarch64__) && (defined(__linux__) || defined(__ANDROID__))
#include <sys/auxv.h>
#include <sys/prctl.h>
#ifndef AT_HWCAP
#define AT_HWCAP 16
#endif
#ifndef AT_HWCAP2
#define AT_HWCAP2 26
#endif
#ifndef PR_SVE_GET_VL
#define PR_SVE_GET_VL 51
#endif
#ifndef PR_SVE_VL_LEN_MASK
#define PR_SVE_VL_LEN_MASK 0xffff
#endif
#ifndef PR_GET_TAGGED_ADDR_CTRL
#define PR_GET_TAGGED_ADDR_CTRL 56
#endif

uint32_t CTIL_N(host_auxv_ok)(void) { return 1; }

uint64_t CTIL_N(host_auxv_hwcap)(uint32_t which)
{
	if (which == 0) return (uint64_t)getauxval(AT_HWCAP);
	if (which == 1) return (uint64_t)getauxval(AT_HWCAP2);
	if (which == 2) {
		unsigned long h1 = getauxval(AT_HWCAP);
		if ((h1 >> 22) & 1UL) {
			long vl = prctl(PR_SVE_GET_VL, 0, 0, 0, 0);
			return vl >= 0 ? (uint64_t)(vl & PR_SVE_VL_LEN_MASK) : 0;
		}
		return 0;
	}
	if (which == 3) {
		long tag = prctl(PR_GET_TAGGED_ADDR_CTRL, 0, 0, 0, 0);
		return tag >= 0 ? (uint64_t)tag : 0;
	}
	return 0;
}

uint64_t CTIL_N(host_a64_features)(void)
{
	return CTIL_N(host_a64_features_from_hwcap)(
		(uint64_t)getauxval(AT_HWCAP),
		(uint64_t)getauxval(AT_HWCAP2));
}
#elif defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
#include <sys/sysctl.h>

static int ctil_apple_sysctl_flag(const char *name, void *ctx)
{
	int val = 0;
	size_t sz = sizeof val;
	(void)ctx;
	return sysctlbyname(name, &val, &sz, NULL, 0) == 0 && val != 0;
}

uint32_t CTIL_N(host_auxv_ok)(void) { return 0; }
uint64_t CTIL_N(host_auxv_hwcap)(uint32_t which) { (void)which; return 0; }

uint64_t CTIL_N(host_a64_features)(void)
{
	return ctil_a64_features_from_apple_probe(ctil_apple_sysctl_flag, NULL);
}
#elif defined(__aarch64__) && defined(__FreeBSD__)
#include <sys/auxv.h>
#ifndef AT_HWCAP
#define AT_HWCAP 25
#endif
#ifndef AT_HWCAP2
#define AT_HWCAP2 26
#endif

static uint64_t ctil_freebsd_auxv(int which)
{
	unsigned long v = 0;
	return elf_aux_info(which, &v, sizeof v) == 0 ? (uint64_t)v : 0;
}

uint32_t CTIL_N(host_auxv_ok)(void) { return 1; }

uint64_t CTIL_N(host_auxv_hwcap)(uint32_t which)
{
	if (which == 0) return ctil_freebsd_auxv(AT_HWCAP);
	if (which == 1) return ctil_freebsd_auxv(AT_HWCAP2);
	return 0;
}

uint64_t CTIL_N(host_a64_features)(void)
{
	return CTIL_N(host_a64_features_from_hwcap)(
		ctil_freebsd_auxv(AT_HWCAP),
		ctil_freebsd_auxv(AT_HWCAP2));
}
#elif defined(_WIN32) && (defined(__aarch64__) || defined(_M_ARM64))
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

static int ctil_win32_pf_flag(uint32_t pf, void *ctx)
{
	(void)ctx;
	return IsProcessorFeaturePresent((DWORD)pf) != 0;
}

uint32_t CTIL_N(host_auxv_ok)(void) { return 0; }
uint64_t CTIL_N(host_auxv_hwcap)(uint32_t which) { (void)which; return 0; }

uint64_t CTIL_N(host_a64_features)(void)
{
	return ctil_a64_features_from_win32_probe(ctil_win32_pf_flag, NULL);
}
#else
uint32_t CTIL_N(host_auxv_ok)(void) { return 0; }
uint64_t CTIL_N(host_auxv_hwcap)(uint32_t which) { (void)which; return 0; }
uint64_t CTIL_N(host_a64_features)(void) { return 0; }
#endif

/* Startup-cached crypto feature bitmask (probed once at process start; zero serializing CPUID on hot paths):
 *   kind 1 (x86-64): bit 0 AES, bit 1 AVX+XCR0[2:1], bit 2 AVX2+YMM, bit 3 VAES+YMM,
 *                    bit 4 AVX512F+XCR0[7:5,2:1], bit 5 AVX512BW+ZMM, bit 6 AVX512VL+ZMM, bit 63 valid.
 *   kind 2 (AArch64): bit 0 AES (AT_HWCAP[3]), bit 63 valid. */
static uint64_t ctil_crypto_mask_x86_cached;
static uint64_t ctil_crypto_mask_a64_cached;

static void ctil_crypto_mask_init(void)
{
	uint64_t m = 0;

	if (CTIL_N(host_cpuid_ok)()) {
		uint32_t max_leaf = CTIL_N(host_cpuid)(0, 0, 0);
		uint32_t ecx1 = CTIL_N(host_cpuid)(1, 0, 2);
		int osxsave = (int)((ecx1 >> 27) & 1U);
		uint64_t xcr0 = osxsave ? CTIL_N(host_xgetbv0)() : 0ULL;
		int ymm_ok = osxsave && ((xcr0 & 6ULL) == 6ULL);
		int zmm_ok = ymm_ok && ((xcr0 & 0xE6ULL) == 0xE6ULL);
		uint32_t ebx7 = max_leaf >= 7U ? CTIL_N(host_cpuid)(7, 0, 1) : 0U;
		uint32_t ecx7 = max_leaf >= 7U ? CTIL_N(host_cpuid)(7, 0, 2) : 0U;

		m = 1ULL << 63;
		if ((ecx1 >> 25) & 1U) m |= 1ULL << 0;
		if (ymm_ok && ((ecx1 >> 28) & 1U)) m |= 1ULL << 1;
		if (ymm_ok && ((ebx7 >> 5) & 1U)) m |= 1ULL << 2;
		if (ymm_ok && ((ecx7 >> 9) & 1U)) m |= 1ULL << 3;
		if (ymm_ok && ((ecx7 >> 10) & 1U)) m |= 1ULL << 7;
		if (zmm_ok && ((ebx7 >> 16) & 1U)) m |= 1ULL << 4;
		if (zmm_ok && ((ebx7 >> 30) & 1U)) m |= 1ULL << 5;
		if (zmm_ok && ((ebx7 >> 31) & 1U)) m |= 1ULL << 6;
		ctil_crypto_mask_x86_cached = m;
	}
	if (CTIL_N(host_auxv_ok)()) {
		m = 1ULL << 63;
		if ((CTIL_N(host_auxv_hwcap)(0) >> 3) & 1ULL) m |= 1ULL << 0;
		ctil_crypto_mask_a64_cached = m;
	}
}

#if defined(__GNUC__) || defined(__clang__)
__attribute__((constructor))
static void ctil_crypto_mask_ctor(void) { ctil_crypto_mask_init(); }
#endif

uint64_t CTIL_N(host_crypto_mask)(uint32_t kind)
{
	if (kind == 1U) {
		uint64_t m = ctil_crypto_mask_x86_cached;
		if (!m && CTIL_N(host_cpuid_ok)()) {
			ctil_crypto_mask_init();
			m = ctil_crypto_mask_x86_cached;
		}
		return m;
	}
	if (kind == 2U) {
		uint64_t m = ctil_crypto_mask_a64_cached;
		if (!m && CTIL_N(host_auxv_ok)()) {
			ctil_crypto_mask_init();
			m = ctil_crypto_mask_a64_cached;
		}
		return m;
	}
	return 0ULL;
}

#endif /* CTIL_CPUIDRT_H */
