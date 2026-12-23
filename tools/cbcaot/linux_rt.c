/* linux_rt.c - freestanding Linux direct-syscall runtime for cbcaot_exe (X1).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Replaces glibc/musl -static + runtime.c + unix.c for cbcaot_exe on Linux
 * (x86-64, AArch64, RISC-V 64) so `cbcaot --exec` builds with `-nostdlib` on
 * any Linux host without a static C library or GNU ld `-Ttext-segment`.
 *
 * Exports the exact surface cbcaot_rt.c and compiled CBC objects expect:
 *   _start, cbc_aot_link ("CBCLINK1"), cbc_aot_call, __xcc_errno,
 *   aot_host_aot_{load,desc,block,run,map,slot,word}, aot_host_cbc_{sys,hcall},
 *   aot_host_{arg_byte,arg_setting,console_error,exit_status,write_buf}, aot_trap,
 *   plus compiler builtins (memcpy, memmove, memset, memcmp, __udivti3).
 */
#include <stddef.h>
#include <stdint.h>
#include "dispatch.h"

#ifndef CTIL_PREFIX
#define CTIL_PREFIX aot
#endif
#define RT_CAT2(a, b) a##_##b
#define RT_CAT(a, b)  RT_CAT2(a, b)
#define CTIL_N(x)     RT_CAT(CTIL_PREFIX, x)

/* ---- Linux syscall numbers (x86-64 vs asm-generic AArch64/RV64) ---- */
#if defined(__x86_64__)
#define LNR_read              0
#define LNR_write             1
#define LNR_close             3
#define LNR_fstat             5
#define LNR_lseek             8
#define LNR_mmap              9
#define LNR_mprotect          10
#define LNR_munmap            11
#define LNR_rt_sigaction      13
#define LNR_rt_sigprocmask    14
#define LNR_rt_sigreturn      15
#define LNR_ioctl             16
#define LNR_pread64           17
#define LNR_pwrite64          18
#define LNR_mincore           27
#define LNR_dup               32
#define LNR_nanosleep         35
#define LNR_getitimer         36
#define LNR_setitimer         38
#define LNR_getpid            39
#define LNR_socket            41
#define LNR_connect           42
#define LNR_accept            43
#define LNR_sendto            44
#define LNR_recvfrom          45
#define LNR_sendmsg           46
#define LNR_recvmsg           47
#define LNR_shutdown          48
#define LNR_bind              49
#define LNR_listen            50
#define LNR_getsockname       51
#define LNR_getpeername       52
#define LNR_socketpair        53
#define LNR_setsockopt        54
#define LNR_getsockopt        55
#define LNR_clone             56
#define LNR_execve            59
#define LNR_exit              60
#define LNR_wait4             61
#define LNR_kill              62
#define LNR_fcntl             72
#define LNR_flock             73
#define LNR_fsync             74
#define LNR_fdatasync         75
#define LNR_ftruncate         77
#define LNR_getcwd            79
#define LNR_fchmod            91
#define LNR_umask             95
#define LNR_getuid            102
#define LNR_setpgid           109
#define LNR_getppid           110
#define LNR_prctl             157
#define LNR_gettid            186
#define LNR_futex             202
#define LNR_sched_setaffinity 203
#define LNR_sched_getaffinity 204
#define LNR_getdents64        217
#define LNR_clock_gettime     228
#define LNR_exit_group        231
#define LNR_openat            257
#define LNR_mkdirat           258
#define LNR_newfstatat        262
#define LNR_unlinkat          263
#define LNR_renameat          264
#define LNR_readlinkat        267
#define LNR_fchmodat          268
#define LNR_faccessat         269
#define LNR_ppoll             271
#define LNR_utimensat         280
#define LNR_dup3              292
#define LNR_pipe2             293
#define LNR_memfd_create      319
#elif defined(__aarch64__) || (defined(__riscv) && __riscv_xlen == 64)
#define LNR_getcwd            17
#define LNR_dup               23
#define LNR_dup3              24
#define LNR_fcntl             25
#define LNR_ioctl             29
#define LNR_flock             32
#define LNR_mkdirat           34
#define LNR_unlinkat          35
#define LNR_renameat          38
#define LNR_ftruncate         46
#define LNR_faccessat         48
#define LNR_fchmod            52
#define LNR_fchmodat          53
#define LNR_openat            56
#define LNR_close             57
#define LNR_pipe2             59
#define LNR_getdents64        61
#define LNR_lseek             62
#define LNR_read              63
#define LNR_write             64
#define LNR_pread64           67
#define LNR_pwrite64          68
#define LNR_ppoll             73
#define LNR_readlinkat        78
#define LNR_newfstatat        79
#define LNR_fstat             80
#define LNR_fsync             82
#define LNR_fdatasync         83
#define LNR_utimensat         88
#define LNR_exit              93
#define LNR_exit_group        94
#define LNR_futex             98
#define LNR_nanosleep         101
#define LNR_getitimer         102
#define LNR_setitimer         103
#define LNR_clock_gettime     113
#define LNR_sched_setaffinity 122
#define LNR_sched_getaffinity 123
#define LNR_kill              129
#define LNR_rt_sigaction      134
#define LNR_rt_sigprocmask    135
#define LNR_rt_sigreturn      139
#define LNR_setpgid           154
#define LNR_umask             166
#define LNR_prctl             167
#define LNR_getpid            172
#define LNR_getppid           173
#define LNR_getuid            174
#define LNR_gettid            178
#define LNR_socket            198
#define LNR_socketpair        199
#define LNR_bind              200
#define LNR_listen            201
#define LNR_accept            202
#define LNR_connect           203
#define LNR_getsockname       204
#define LNR_getpeername       205
#define LNR_sendto            206
#define LNR_recvfrom          207
#define LNR_setsockopt        208
#define LNR_getsockopt        209
#define LNR_shutdown          210
#define LNR_sendmsg           211
#define LNR_recvmsg           212
#define LNR_munmap            215
#define LNR_clone             220
#define LNR_execve            221
#define LNR_mmap              222
#define LNR_mprotect          226
#define LNR_mincore           232
#define LNR_wait4             260
#define LNR_memfd_create      279
#else
#error "linux_rt.c supports Linux x86-64, AArch64, and RISC-V 64 only"
#endif

/* ---- raw Linux syscall wrappers ---- */
#if defined(__x86_64__)
static inline int64_t lsys6(long nr, long a0, long a1, long a2, long a3, long a4, long a5)
{
	long ret;
	register long r10 __asm__("r10") = a3;
	register long r8  __asm__("r8")  = a4;
	register long r9  __asm__("r9")  = a5;
	__asm__ volatile("syscall"
			 : "=a"(ret)
			 : "a"(nr), "D"(a0), "S"(a1), "d"(a2), "r"(r10), "r"(r8), "r"(r9)
			 : "rcx", "r11", "memory");
	return (int64_t)ret;
}
#elif defined(__aarch64__)
static inline int64_t lsys6(long nr, long a0, long a1, long a2, long a3, long a4, long a5)
{
	register long x8 __asm__("x8") = nr;
	register long x0 __asm__("x0") = a0;
	register long x1 __asm__("x1") = a1;
	register long x2 __asm__("x2") = a2;
	register long x3 __asm__("x3") = a3;
	register long x4 __asm__("x4") = a4;
	register long x5 __asm__("x5") = a5;
	__asm__ volatile("svc #0"
			 : "+r"(x0)
			 : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5)
			 : "memory");
	return (int64_t)x0;
}
#elif defined(__riscv) && __riscv_xlen == 64
static inline int64_t lsys6(long nr, long a0, long a1, long a2, long a3, long a4, long a5)
{
	register long a7 __asm__("a7") = nr;
	register long r0 __asm__("a0") = a0;
	register long r1 __asm__("a1") = a1;
	register long r2 __asm__("a2") = a2;
	register long r3 __asm__("a3") = a3;
	register long r4 __asm__("a4") = a4;
	register long r5 __asm__("a5") = a5;
	__asm__ volatile("ecall"
			 : "+r"(r0)
			 : "r"(a7), "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r5)
			 : "memory");
	return (int64_t)r0;
}
#endif

static inline int64_t lsys0(long nr) { return lsys6(nr, 0, 0, 0, 0, 0, 0); }
static inline int64_t lsys1(long nr, long a0) { return lsys6(nr, a0, 0, 0, 0, 0, 0); }
static inline int64_t lsys2(long nr, long a0, long a1) { return lsys6(nr, a0, a1, 0, 0, 0, 0); }
static inline int64_t lsys3(long nr, long a0, long a1, long a2) { return lsys6(nr, a0, a1, a2, 0, 0, 0); }
static inline int64_t lsys4(long nr, long a0, long a1, long a2, long a3) { return lsys6(nr, a0, a1, a2, a3, 0, 0); }
static inline int64_t lsys5(long nr, long a0, long a1, long a2, long a3, long a4) { return lsys6(nr, a0, a1, a2, a3, a4, 0); }

/* ---- freestanding memory & math builtins ---- */
__attribute__((used)) void *memcpy(void *dst, const void *src, size_t n)
{
	volatile uint8_t *d = (volatile uint8_t *)dst;
	const uint8_t *s = (const uint8_t *)src;
	for (size_t i = 0; i < n; i++)
		d[i] = s[i];
	return dst;
}

__attribute__((used)) void *memmove(void *dst, const void *src, size_t n)
{
	volatile uint8_t *d = (volatile uint8_t *)dst;
	const uint8_t *s = (const uint8_t *)src;
	if ((uintptr_t)d < (uintptr_t)s) {
		for (size_t i = 0; i < n; i++)
			d[i] = s[i];
	} else if ((uintptr_t)d > (uintptr_t)s) {
		for (size_t i = n; i > 0; i--)
			d[i - 1] = s[i - 1];
	}
	return dst;
}

__attribute__((used)) void *memset(void *dst, int c, size_t n)
{
	volatile uint8_t *d = (volatile uint8_t *)dst;
	for (size_t i = 0; i < n; i++)
		d[i] = (uint8_t)c;
	return dst;
}

__attribute__((used)) int memcmp(const void *a, const void *b, size_t n)
{
	const uint8_t *pa = (const uint8_t *)a, *pb = (const uint8_t *)b;
	for (size_t i = 0; i < n; i++) {
		if (pa[i] != pb[i])
			return (int)pa[i] - (int)pb[i];
	}
	return 0;
}

/* Defensive fortify-source entry points in case a caller TU was built with _FORTIFY_SOURCE > 0 */
__attribute__((used)) void *__memcpy_chk(void *dst, const void *src, size_t n, size_t dstlen)
{
	(void)dstlen;
	return memcpy(dst, src, n);
}

__attribute__((used)) void *__memmove_chk(void *dst, const void *src, size_t n, size_t dstlen)
{
	(void)dstlen;
	return memmove(dst, src, n);
}

__attribute__((used)) void *__memset_chk(void *dst, int c, size_t n, size_t dstlen)
{
	(void)dstlen;
	return memset(dst, c, n);
}

/* Freestanding SWAR 64-bit popcount (avoids libgcc __popcountdi2 on x86-64 baseline without POPCNT) */
static int rt_popcount64(uint64_t v)
{
	v -= (v >> 1) & UINT64_C(0x5555555555555555);
	v = (v & UINT64_C(0x3333333333333333)) + ((v >> 2) & UINT64_C(0x3333333333333333));
	v = (v + (v >> 4)) & UINT64_C(0x0f0f0f0f0f0f0f0f);
	return (int)((v * UINT64_C(0x0101010101010101)) >> 56);
}

__attribute__((used)) int __popcountdi2(uint64_t v)
{
	return rt_popcount64(v);
}

/* Freestanding instruction-cache maintenance (avoids libgcc __clear_cache under -nostdlib) */
static void rt_clear_cache(void *lo, void *hi)
{
#if defined(__aarch64__)
	uint64_t ctr;
	uintptr_t start = (uintptr_t)lo, end = (uintptr_t)hi;
	uintptr_t dline, iline, p;
	if (end <= start)
		return;
	__asm__ __volatile__("mrs %0, ctr_el0" : "=r"(ctr));
	dline = (uintptr_t)4u << ((ctr >> 16) & 0xfu);
	iline = (uintptr_t)4u << (ctr & 0xfu);
	for (p = start & ~(dline - 1u); p < end; p += dline)
		__asm__ __volatile__("dc cvau, %0" : : "r"(p) : "memory");
	__asm__ __volatile__("dsb ish" : : : "memory");
	for (p = start & ~(iline - 1u); p < end; p += iline)
		__asm__ __volatile__("ic ivau, %0" : : "r"(p) : "memory");
	__asm__ __volatile__("dsb ish\n\tisb" : : : "memory");
#elif defined(__riscv) && __riscv_xlen == 64
	/* Linux RISC-V sys_riscv_flush_icache = 259 (start, end, flags=0) */
	(void)lsys3(259, (long)(uintptr_t)lo, (long)(uintptr_t)hi, 0);
#else
	(void)lo;
	(void)hi;
#endif
}

static size_t rt_strlen(const char *s)
{
	size_t n = 0;
	while (s[n])
		n++;
	return n;
}

static int rt_strcmp(const char *a, const char *b)
{
	while (*a && *a == *b) {
		a++;
		b++;
	}
	return (unsigned char)*a - (unsigned char)*b;
}

__extension__ typedef unsigned __int128 rt_u128;

__attribute__((used)) rt_u128 __udivmodti4(rt_u128 n, rt_u128 d, rt_u128 *rem)
{
	rt_u128 q = 0, r = 0;
	if (d == 0) {
		if (rem)
			*rem = 0;
		return 0;
	}
	for (int i = 127; i >= 0; i--) {
		r = (r << 1) | ((n >> i) & 1);
		if (r >= d) {
			r -= d;
			q |= ((rt_u128)1 << i);
		}
	}
	if (rem)
		*rem = r;
	return q;
}

__attribute__((used)) rt_u128 __udivti3(rt_u128 n, rt_u128 d)
{
	return __udivmodti4(n, d, NULL);
}

__attribute__((used)) rt_u128 __umodti3(rt_u128 n, rt_u128 d)
{
	rt_u128 r = 0;
	(void)__udivmodti4(n, d, &r);
	return r;
}

/* ---- Linux constants ---- */
#define L_AT_FDCWD          (-100)
#define L_AT_SYMLINK_NOFOL  0x100
#define L_AT_REMOVEDIR      0x200
#define L_O_RDONLY          0
#define L_O_WRONLY          1
#define L_O_RDWR            2
#define L_O_CREAT           0x40
#define L_O_TRUNC           0x200
#define L_O_APPEND          0x400
#define L_O_DIRECTORY       0x10000
#define L_O_CLOEXEC         0x80000
#define L_PROT_NONE         0
#define L_PROT_READ         1
#define L_PROT_WRITE        2
#define L_PROT_EXEC         4
#define L_MAP_SHARED        0x01
#define L_MAP_PRIVATE       0x02
#define L_MAP_FIXED         0x10
#define L_MAP_ANON          0x20
#define L_MAP_NORESERVE     0x4000
#define L_MAP_FIXED_NOREPL  0x100000
#define L_MFD_CLOEXEC       0x0001u
#define L_MFD_ALLOW_SEALING 0x0002u
#define L_MFD_EXEC          0x0010u
#define L_SEEK_SET          0
#define L_SEEK_CUR          1
#define L_SEEK_END          2
#define L_SEEK_DATA         3
#define L_SEEK_HOLE         4
#define L_EINTR             4
#define L_EIO               5
#define L_ENXIO             6
#define L_E2BIG             7
#define L_EBADF             9
#define L_EAGAIN            11
#define L_ENOMEM            12
#define L_EFAULT            14
#define L_EINVAL            22
#define L_ERANGE            34
#define L_EDEADLK           35
#define L_ENAMETOOLONG      36
#define L_ENOSYS            38
#define L_ESRCH             3
#define L_ENOENT            2
#define L_ENOPROTOOPT       92
#define L_ESOCKTNOSUPPORT   94
#define L_EAFNOSUPPORT      97
#define L_SIGCHLD           17
#define L_SA_SIGINFO        0x00000004ul
#define L_SA_RESTORER       0x04000000ul
#define L_SA_RESTART        0x10000000ul
#define L_SA_NODEFER        0x40000000ul
#define L_SA_RESETHAND      0x80000000ul
#define L_FUTEX_WAIT_PRIV   128
#define L_FUTEX_WAKE_PRIV   129
#define L_CLONE_THREAD_FLG  0x00350F00ul /* VM|FS|FILES|SIGHAND|THREAD|SYSVSEM|PARENT_SETTID|CHILD_CLEARTID */
#define L_AT_PAGESZ         6u
#define L_AT_HWCAP          16u
#define L_AT_HWCAP2         26u

/* ---- minimal stderr logger & futex lock ---- */
static void rt_write_all(int fd, const char *s, size_t n)
{
	while (n > 0) {
		int64_t w = lsys3(LNR_write, fd, (long)s, (long)n);
		if (w <= 0)
			break;
		s += w;
		n -= (size_t)w;
	}
}

static void rt_err(const char *s) { rt_write_all(2, s, rt_strlen(s)); }

static void rt_err_u64(uint64_t v)
{
	char b[24];
	int i = 0;
	do {
		b[i++] = (char)('0' + (v % 10));
		v /= 10;
	} while (v);
	while (i > 0) {
		char c = b[--i];
		rt_write_all(2, &c, 1);
	}
}

static void rt_err_hex(uint64_t v)
{
	static const char hx[] = "0123456789abcdef";
	char b[16];
	int i = 0;
	do {
		b[i++] = hx[v & 15];
		v >>= 4;
	} while (v);
	while (i > 0) {
		char c = b[--i];
		rt_write_all(2, &c, 1);
	}
}

static inline uint32_t rt_xchg32_acq(uint32_t *p, uint32_t v)
{
#if defined(__aarch64__)
	/* Inline ARMv8.0 LL/SC exchange so freestanding builds never call libgcc __aarch64_swp4_acq */
	uint32_t old, st;
	__asm__ __volatile__(
		"1:\n\t"
		"ldaxr %w0, [%2]\n\t"
		"stxr %w1, %w3, [%2]\n\t"
		"cbnz %w1, 1b\n\t"
		: "=&r"(old), "=&r"(st)
		: "r"(p), "r"(v)
		: "memory");
	return old;
#else
	return __atomic_exchange_n(p, v, __ATOMIC_ACQUIRE);
#endif
}

static inline void rt_lock(uint32_t *mu)
{
	while (rt_xchg32_acq(mu, 1u) != 0)
		lsys6(LNR_futex, (long)mu, L_FUTEX_WAIT_PRIV, 1, 0, 0, 0);
}

static inline void rt_unlock(uint32_t *mu)
{
	__atomic_store_n(mu, 0u, __ATOMIC_RELEASE);
	lsys6(LNR_futex, (long)mu, L_FUTEX_WAKE_PRIV, 1, 0, 0, 0);
}

/* ---- process startup state from Linux _start stack ---- */
static int rt_argc;
static char **rt_argv;
static char **rt_envp;
static uint64_t *rt_auxv;
static int rt_exit_code;
static int rt_console_err;
static uint64_t rt_cpu_mask = ~0ull;
static uint64_t rt_cpu_force_val;
static int rt_cpu_force_set;
static uint64_t rt_cpu_features;

void CTIL_N(main)(void);
uint64_t CTIL_N(aot_call)(uint32_t slot, uint64_t pc, uint64_t sig, uint64_t regs, uint64_t fault);
uint32_t CTIL_N(aot_tls_reset)(uint32_t slot);

static uint64_t rt_auxv_get(uint64_t type)
{
	const uint64_t *av = rt_auxv;
	if (!av)
		return 0;
	while (av[0] != 0) {
		if (av[0] == type)
			return av[1];
		av += 2;
	}
	return 0;
}

static uint64_t rt_page_size(void)
{
	uint64_t ps = rt_auxv_get(L_AT_PAGESZ);
	if (ps < 4096u || (ps & (ps - 1u)) != 0)
		return 4096u;
	return ps;
}

static int rt_has_prefix(const char *s, const char *pfx)
{
	while (*pfx) {
		if (*s++ != *pfx++)
			return 0;
	}
	return 1;
}

static int rt_parse_hex_u64(const char *s, uint64_t *out)
{
	uint64_t v = 0;
	int digits = 0;
	if (!s || !*s)
		return 0;
	if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X'))
		s += 2;
	if (!*s)
		return 0;
	while (*s) {
		unsigned d;
		char c = *s++;
		if (c >= '0' && c <= '9')
			d = (unsigned)(c - '0');
		else if (c >= 'a' && c <= 'f')
			d = (unsigned)(c - 'a' + 10);
		else if (c >= 'A' && c <= 'F')
			d = (unsigned)(c - 'A' + 10);
		else
			return 0;
		if (digits >= 16)
			return 0;
		v = (v << 4) | d;
		digits++;
	}
	*out = v;
	return 1;
}

static uint64_t rt_probe_cpu_features(void)
{
	uint64_t feat = 0;
#if defined(__x86_64__)
	uint32_t a = 0, b = 0, c = 0, d = 0, max_leaf = 0;
	int ymm_ok = 0, zmm_ok = 0;
	__asm__ volatile("cpuid" : "=a"(max_leaf), "=b"(b), "=c"(c), "=d"(d) : "a"(0u), "c"(0u));
	if (max_leaf >= 1u) {
		__asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(1u), "c"(0u));
		if (d & (1u << 26))
			feat |= CBC_CPU_X86_SSE2;
		if (c & (1u << 0))
			feat |= CBC_CPU_X86_SSE3;
		if (c & (1u << 1))
			feat |= CBC_CPU_X86_PCLMUL;
		if (c & (1u << 9))
			feat |= CBC_CPU_X86_SSSE3;
		if (c & (1u << 19))
			feat |= CBC_CPU_X86_SSE4_1;
		if (c & (1u << 20))
			feat |= CBC_CPU_X86_SSE4_2;
		if (c & (1u << 23))
			feat |= CBC_CPU_X86_POPCNT;
		if (c & (1u << 25))
			feat |= CBC_CPU_X86_AES;
		if (c & (1u << 27)) { /* OSXSAVE */
			uint32_t xlo = 0, xhi = 0;
			__asm__ volatile("xgetbv" : "=a"(xlo), "=d"(xhi) : "c"(0u));
			(void)xhi;
			ymm_ok = (xlo & 0x06u) == 0x06u;
			zmm_ok = (xlo & 0xE6u) == 0xE6u;
			if (ymm_ok) {
				if (c & (1u << 28))
					feat |= CBC_CPU_X86_AVX;
				if (c & (1u << 12))
					feat |= CBC_CPU_X86_FMA;
			}
		}
	}
	if (max_leaf >= 7u) {
		__asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(7u), "c"(0u));
		if (b & (1u << 3))
			feat |= CBC_CPU_X86_BMI1;
		if (b & (1u << 8))
			feat |= CBC_CPU_X86_BMI2;
		if (b & (1u << 29))
			feat |= CBC_CPU_X86_SHA;
		if (ymm_ok) {
			if (b & (1u << 5))
				feat |= CBC_CPU_X86_AVX2;
			if (c & (1u << 9))
				feat |= CBC_CPU_X86_VAES;
			if (c & (1u << 10))
				feat |= CBC_CPU_X86_VPCLMUL;
		}
		if (zmm_ok) {
			if (b & (1u << 16))
				feat |= CBC_CPU_X86_AVX512F;
			if (b & (1u << 17))
				feat |= CBC_CPU_X86_AVX512DQ;
			if (b & (1u << 30))
				feat |= CBC_CPU_X86_AVX512BW;
			if (b & (1u << 31))
				feat |= CBC_CPU_X86_AVX512VL;
		}
	}
#elif defined(__aarch64__)
	uint64_t hc = rt_auxv_get(L_AT_HWCAP);
	uint64_t hc2 = rt_auxv_get(L_AT_HWCAP2);
	if (hc & (1ull << 1))
		feat |= CBC_CPU_A64_ASIMD;
	if (hc & (1ull << 3))
		feat |= CBC_CPU_A64_AES;
	if (hc & (1ull << 4))
		feat |= CBC_CPU_A64_PMULL;
	if (hc & (1ull << 5))
		feat |= CBC_CPU_A64_SHA1;
	if (hc & (1ull << 6))
		feat |= CBC_CPU_A64_SHA2;
	if (hc & (1ull << 7))
		feat |= CBC_CPU_A64_CRC32;
	if (hc & (1ull << 8))
		feat |= CBC_CPU_A64_ATOMICS;
	if (hc & (1ull << 17))
		feat |= CBC_CPU_A64_SHA3;
	if (hc & (1ull << 20))
		feat |= CBC_CPU_A64_DOTPROD;
	if (hc & (1ull << 22))
		feat |= CBC_CPU_A64_SVE;
	if (hc2 & (1ull << 1))
		feat |= CBC_CPU_A64_SVE2;
	if (hc2 & (1ull << 13))
		feat |= CBC_CPU_A64_I8MM;
#elif defined(__riscv) && __riscv_xlen == 64
	uint64_t hc = rt_auxv_get(L_AT_HWCAP);
	if (hc & (1ull << 2))
		feat |= CBC_CPU_RV64_C;
	if (hc & (1ull << 21))
		feat |= CBC_CPU_RV64_V;
#endif
	if (rt_cpu_force_set)
		return rt_cpu_force_val;
	return feat & rt_cpu_mask;
}

static void rt_parse_dispatch_args(void)
{
	int i, out = 1, stop = 0;
	if (rt_argc <= 1)
		return;
	for (i = 1; i < rt_argc; i++) {
		char *a = rt_argv[i];
		uint64_t v = 0;
		if (!stop && a) {
			if (rt_strcmp(a, "--") == 0) {
				stop = 1;
			} else if (rt_has_prefix(a, "--cbcaot-cpu-mask=") &&
				   rt_parse_hex_u64(a + 18, &v)) {
				rt_cpu_mask = v;
				continue;
			} else if (rt_has_prefix(a, "--cbcaot-cpu-force=") &&
				   rt_parse_hex_u64(a + 19, &v)) {
				rt_cpu_force_val = v;
				rt_cpu_force_set = 1;
				continue;
			}
		}
		rt_argv[out++] = a;
	}
	rt_argv[out] = NULL;
	rt_argc = out;
}

__attribute__((noreturn)) static void rt_exit_group(int code)
{
	lsys1(LNR_exit_group, code & 0xff);
	for (;;)
		;
}

__attribute__((noinline)) int main(int argc, char **argv)
{
	(void)argc;
	(void)argv;
	CTIL_N(main)();
	return rt_exit_code;
}

__attribute__((used)) void linux_rt_start(uint64_t *sp)
{
	char **p;
	rt_argc = (int)sp[0];
	rt_argv = (char **)(sp + 1);
	p = rt_argv + rt_argc + 1;
	rt_envp = p;
	while (*p)
		p++;
	rt_auxv = (uint64_t *)(p + 1);
	rt_parse_dispatch_args();
	rt_cpu_features = rt_probe_cpu_features();
	rt_exit_group(main(rt_argc, rt_argv));
}

#if defined(__x86_64__)
__asm__(".text\n"
	".globl _start\n"
	".type _start, @function\n"
	"_start:\n"
	"	xor %rbp, %rbp\n"
	"	mov %rsp, %rdi\n"
	"	and $-16, %rsp\n"
	"	call linux_rt_start\n"
	".size _start, .-_start\n");
#elif defined(__aarch64__)
__asm__(".text\n"
	".globl _start\n"
	".type _start, @function\n"
	"_start:\n"
	"	mov x29, #0\n"
	"	mov x0, sp\n"
	"	bl linux_rt_start\n"
	".size _start, .-_start\n");
#elif defined(__riscv) && __riscv_xlen == 64
__asm__(".text\n"
	".globl _start\n"
	".type _start, @function\n"
	"_start:\n"
	"	mv fp, zero\n"
	"	mv a0, sp\n"
	"	call linux_rt_start\n"
	".size _start, .-_start\n");
#endif

/* ---- CBCLINK1 table & cbc_aot_enter way-in stub ---- */
struct cbc_aot_link_table {
	uint64_t magic; /* "CBCLINK1" */
	const uint8_t *image;
	const uint64_t *desc;
	uint32_t *table;
	const uint8_t *text;
	uint8_t *home;
	const uint64_t *fns;
};
__attribute__((used, section(".data"))) struct cbc_aot_link_table cbc_aot_link = {
	0x314B4E494C434243ull, NULL, NULL, NULL, NULL, NULL, NULL
};
#define cbc_aot_image (cbc_aot_link.image)
#define cbc_aot_desc  (cbc_aot_link.desc)
#define cbc_aot_table (cbc_aot_link.table)
#define cbc_aot_text  (cbc_aot_link.text)
#define cbc_aot_home  (cbc_aot_link.home)
#define cbc_aot_fns   (cbc_aot_link.fns)

uint64_t cbc_aot_call(const uint8_t *desc, const uint64_t *regs);

__attribute__((visibility("hidden"))) void cbc_aot_enter(void);
#if defined(__x86_64__)
__asm__(".text\n"
	".p2align 4\n"
	".globl cbc_aot_enter\n"
	".hidden cbc_aot_enter\n"
	".type cbc_aot_enter, @function\n"
	"cbc_aot_enter:\n"
	"	pop %r11\n"
	"	movslq -4(%r11), %rax\n"
	"	mov 8(%r11,%rax), %rax\n"
	"	sub $120, %rsp\n"
	"	mov %rdi, 0(%rsp)\n"
	"	mov %rsi, 8(%rsp)\n"
	"	mov %rdx, 16(%rsp)\n"
	"	mov %rcx, 24(%rsp)\n"
	"	mov %r8, 32(%rsp)\n"
	"	mov %r9, 40(%rsp)\n"
	"	movsd %xmm0, 48(%rsp)\n"
	"	movsd %xmm1, 56(%rsp)\n"
	"	movsd %xmm2, 64(%rsp)\n"
	"	movsd %xmm3, 72(%rsp)\n"
	"	movsd %xmm4, 80(%rsp)\n"
	"	movsd %xmm5, 88(%rsp)\n"
	"	movsd %xmm6, 96(%rsp)\n"
	"	movsd %xmm7, 104(%rsp)\n"
	"	mov %rax, %rdi\n"
	"	mov %rsp, %rsi\n"
	"	call cbc_aot_call\n"
	"	movq %rax, %xmm0\n"
	"	add $120, %rsp\n"
	"	ret\n"
	".size cbc_aot_enter, .-cbc_aot_enter\n");
#define WAY_BYTES 16u
#elif defined(__aarch64__)
__asm__(".text\n"
	".p2align 4\n"
	".globl cbc_aot_enter\n"
	".hidden cbc_aot_enter\n"
	".type cbc_aot_enter, @function\n"
	"cbc_aot_enter:\n"
	"	stp x29, x30, [sp, #-128]!\n"
	"	mov x29, sp\n"
	"	stp x0, x1, [sp, #16]\n"
	"	stp x2, x3, [sp, #32]\n"
	"	stp x4, x5, [sp, #48]\n"
	"	stp d0, d1, [sp, #64]\n"
	"	stp d2, d3, [sp, #80]\n"
	"	stp d4, d5, [sp, #96]\n"
	"	stp d6, d7, [sp, #112]\n"
	"	ldr x0, [x17, #24]\n"
	"	add x1, sp, #16\n"
	"	bl cbc_aot_call\n"
	"	fmov d0, x0\n"
	"	ldp x29, x30, [sp], #128\n"
	"	ret\n"
	".size cbc_aot_enter, .-cbc_aot_enter\n");
#define WAY_BYTES 32u
#elif defined(__riscv) && __riscv_xlen == 64
__asm__(".text\n"
	".p2align 4\n"
	".globl cbc_aot_enter\n"
	".hidden cbc_aot_enter\n"
	".type cbc_aot_enter, @function\n"
	"cbc_aot_enter:\n"
	"	addi sp, sp, -128\n"
	"	sd ra, 0(sp)\n"
	"	sd s0, 8(sp)\n"
	"	addi s0, sp, 128\n"
	"	sd a0, 16(sp)\n"
	"	sd a1, 24(sp)\n"
	"	sd a2, 32(sp)\n"
	"	sd a3, 40(sp)\n"
	"	sd a4, 48(sp)\n"
	"	sd a5, 56(sp)\n"
	"	fsd fa0, 64(sp)\n"
	"	fsd fa1, 72(sp)\n"
	"	fsd fa2, 80(sp)\n"
	"	fsd fa3, 88(sp)\n"
	"	fsd fa4, 96(sp)\n"
	"	fsd fa5, 104(sp)\n"
	"	fsd fa6, 112(sp)\n"
	"	fsd fa7, 120(sp)\n"
	"	ld a0, 24(t1)\n"
	"	addi a1, sp, 16\n"
	"	call cbc_aot_call\n"
	"	fmv.d.x fa0, a0\n"
	"	ld ra, 0(sp)\n"
	"	ld s0, 8(sp)\n"
	"	addi sp, sp, 128\n"
	"	ret\n"
	".size cbc_aot_enter, .-cbc_aot_enter\n");
#define WAY_BYTES 32u
#endif

/* ---- image loader & ways_in ---- */
#define CBC_AOT_THREADS     256u
#define CBC_AOT_SIGNAL_SLOT (CBC_AOT_THREADS - 1u)

static uint32_t load_mu;
static int load_done;
static int32_t load_status = -1;
static int image_fd = -1;
static uint32_t dispatch_mu;
static int dispatch_done;

static int rt_resolve_dispatch(void);

static const uint8_t *desc_next(const uint8_t *d)
{
	size_t n = 8 + rt_strlen((const char *)d + 8) + 1;
	n += rt_strlen((const char *)d + n) + 1;
	return d + ((n + 7) & ~(size_t)7);
}

static int64_t rt_mmap(uint64_t addr, uint64_t len, long prot, long flags, long fd, long off)
{
	return lsys6(LNR_mmap, (long)addr, (long)len, prot, flags, fd, off);
}

static int rt_mmap_err(int64_t r) { return r < 0 && r >= -4095; }

static int image_memfd(void)
{
	int64_t fd;
	if (cbc_aot_fns[0] != 0) {
		fd = lsys2(LNR_memfd_create, (long)"cbcaot-image", (long)(L_MFD_CLOEXEC | L_MFD_EXEC));
		if (fd == -L_EINVAL)
			fd = lsys2(LNR_memfd_create, (long)"cbcaot-image", (long)L_MFD_CLOEXEC);
		return (int)fd;
	}
	return (int)lsys2(LNR_memfd_create, (long)"cbcaot-image", (long)L_MFD_CLOEXEC);
}

static int ways_in(uint64_t base, uint64_t after)
{
	uint64_t n = cbc_aot_fns[0], code = 8 * cbc_aot_desc[3];
	uint64_t room = (WAY_BYTES * n + 4095) & ~(uint64_t)4095;
	uint64_t pages = (code + 4095) & ~(uint64_t)4095;
	const uint8_t *d = (const uint8_t *)&cbc_aot_fns[1];
	int64_t mr;
	uint64_t *slot, i;

	if (n == 0)
		return 0;
	mr = rt_mmap(after, room, L_PROT_READ | L_PROT_WRITE, L_MAP_PRIVATE | L_MAP_ANON | L_MAP_FIXED_NOREPL, -1, 0);
	if (rt_mmap_err(mr) || (uint64_t)mr != after) {
		if (!rt_mmap_err(mr))
			lsys2(LNR_munmap, (long)mr, (long)room);
		rt_err("cbcaot: the slots of functions a host may call do not map after the image\n");
		return -1;
	}
	slot = (uint64_t *)(uintptr_t)mr;
	for (i = 0; i < n; i++, d = desc_next(d)) {
		uint64_t pc;
		int64_t disp;
		uint8_t *at;
		memcpy(&pc, d, 8);
#if defined(__x86_64__)
		disp = (int64_t)((uint64_t)(uintptr_t)&slot[2 * i] - (pc + 6));
		if (pc < base || pc - base >= code || (pc & 7) != 0 || disp != (int32_t)disp)
			return -1;
		at = (uint8_t *)(uintptr_t)pc;
		{
			int32_t d32 = (int32_t)disp;
			slot[2 * i] = (uint64_t)(uintptr_t)cbc_aot_enter;
			slot[2 * i + 1] = (uint64_t)(uintptr_t)d;
			at[0] = 0xFF;
			at[1] = 0x15;
			memcpy(at + 2, &d32, 4);
		}
#elif defined(__riscv) && __riscv_xlen == 64
		disp = (int64_t)((uint64_t)(uintptr_t)&slot[4 * i] - pc);
		if (pc < base || pc - base >= code || (pc & 7) != 0 ||
		    disp < -((int64_t)1 << 31) || disp >= ((int64_t)1 << 31) - 0x800)
			return -1;
		at = (uint8_t *)(uintptr_t)pc;
		{
			uint32_t stub[4] = {0x00000317u, 0x01033283u, 0x00028067u, 0x00000013u};
			uint32_t hi20 = ((uint32_t)(disp + 0x800) >> 12) & 0xFFFFFu;
			uint32_t lo12 = (uint32_t)disp & 0xFFFu;
			uint32_t patch[2] = {0x00000317u | (hi20 << 12), 0x00030067u | (lo12 << 20)};
			memcpy(&slot[4 * i], stub, 16);
			slot[4 * i + 2] = (uint64_t)(uintptr_t)cbc_aot_enter;
			slot[4 * i + 3] = (uint64_t)(uintptr_t)d;
			memcpy(at, patch, 8);
		}
#else
		disp = (int64_t)((uint64_t)(uintptr_t)&slot[4 * i] - pc);
		if (pc < base || pc - base >= code || (pc & 7) != 0 || disp >= (1 << 27) || disp < -(1 << 27))
			return -1;
		at = (uint8_t *)(uintptr_t)pc;
		{
			uint32_t stub[4] = {0x10000011u, 0xF9400A30u, 0xD61F0200u, 0xD503201Fu};
			uint32_t b = 0x14000000u | ((uint32_t)(disp >> 2) & 0x03FFFFFFu);
			memcpy(&slot[4 * i], stub, 16);
			slot[4 * i + 2] = (uint64_t)(uintptr_t)cbc_aot_enter;
			slot[4 * i + 3] = (uint64_t)(uintptr_t)d;
			memcpy(at, &b, 4);
		}
#endif
	}
#if defined(__aarch64__) || (defined(__riscv) && __riscv_xlen == 64)
	rt_clear_cache((char *)(uintptr_t)mr, (char *)(uintptr_t)mr + WAY_BYTES * n);
	rt_clear_cache((char *)(uintptr_t)base, (char *)(uintptr_t)(base + code));
#endif
	if (lsys3(LNR_mprotect, (long)mr, (long)room, WAY_BYTES == 16 ? L_PROT_READ : L_PROT_READ | L_PROT_EXEC) != 0)
		return -1;
	if (lsys3(LNR_mprotect, (long)base, (long)pages, L_PROT_READ | L_PROT_EXEC) != 0)
		return -1;
	return 0;
}

static void load_image(void)
{
	uint64_t base, words, bss, size;
	int64_t m, h;
	int fd;

	if (cbc_aot_desc == NULL) {
		rt_err("cbcaot: this is cbcaot's runtime with no program: cbcaot --exec binds it to one\n");
		return;
	}
	base = cbc_aot_desc[0];
	words = cbc_aot_desc[2];
	bss = cbc_aot_desc[4];
	size = (8 * words + bss + 4095) & ~(uint64_t)4095;
	fd = image_memfd();
	if (fd < 0 || lsys2(LNR_ftruncate, fd, (long)size) != 0) {
		if (fd >= 0)
			lsys1(LNR_close, fd);
		rt_err("cbcaot: cannot allocate image memfd\n");
		return;
	}
	m = rt_mmap(base, size, L_PROT_READ | L_PROT_WRITE, L_MAP_SHARED | L_MAP_FIXED_NOREPL, fd, 0);
	if (rt_mmap_err(m) || (uint64_t)m != base) {
		if (!rt_mmap_err(m))
			lsys2(LNR_munmap, (long)m, (long)size);
		lsys1(LNR_close, fd);
		rt_err("cbcaot: the image's bytes at its base 0x");
		rt_err_hex(base);
		rt_err(" do not map there\n");
		return;
	}
	h = rt_mmap((uint64_t)(uintptr_t)cbc_aot_home, size, L_PROT_READ | L_PROT_WRITE,
		    L_MAP_SHARED | L_MAP_FIXED, fd, 0);
	image_fd = fd;
	if (rt_mmap_err(h) || (uint64_t)h != (uint64_t)(uintptr_t)cbc_aot_home) {
		rt_err("cbcaot: the image's bytes over its home do not map\n");
		return;
	}
	memcpy((void *)(uintptr_t)m, cbc_aot_image, (size_t)(8 * words));
	if (ways_in(base, base + size) != 0)
		return;
	load_status = 0;
}

int32_t CTIL_N(host_aot_load)(void)
{
	if (!__atomic_load_n(&load_done, __ATOMIC_ACQUIRE)) {
		rt_lock(&load_mu);
		if (!load_done) {
			load_image();
			__atomic_store_n(&load_done, 1, __ATOMIC_RELEASE);
		}
		rt_unlock(&load_mu);
	}
	if (load_status == 0 && !__atomic_load_n(&dispatch_done, __ATOMIC_ACQUIRE)) {
		rt_lock(&dispatch_mu);
		if (!dispatch_done) {
			if (rt_resolve_dispatch() != 0)
				load_status = -1;
			__atomic_store_n(&dispatch_done, 1, __ATOMIC_RELEASE);
		}
		rt_unlock(&dispatch_mu);
	}
	return load_status;
}

uint64_t CTIL_N(host_aot_desc)(uint32_t i) { return i < 8 ? cbc_aot_desc[i] : 0; }

uint32_t CTIL_N(host_aot_block)(uint64_t pc)
{
	uint64_t at = pc - cbc_aot_desc[0];
	return pc >= cbc_aot_desc[0] && at / 8 < cbc_aot_desc[3] && (at & 7) == 0 ? cbc_aot_table[at / 8] : 0;
}

uint32_t CTIL_N(host_aot_run)(uint32_t off, void *cpu)
{
	/* x86-64: one stub, .text's first, enters every block, given the table's word - 1 (src/rec/emitx86.lisp);
	 * elsewhere each block of the table is entered at its own first byte */
#if defined(__x86_64__)
	uint32_t (*fn)(void *, uint8_t *, uint32_t);
	const uint8_t *p = cbc_aot_text;
	memcpy(&fn, &p, sizeof fn);
	return fn(cpu, NULL, off);
#else
	uint32_t (*fn)(void *, uint8_t *);
	const uint8_t *p = cbc_aot_text + off;
	memcpy(&fn, &p, sizeof fn);
	return fn(cpu, NULL);
#endif
}

uint64_t CTIL_N(host_aot_word)(uint64_t pc)
{
	uint64_t at = pc - cbc_aot_desc[0], w;
	if (pc >= cbc_aot_desc[0] && at / 8 < cbc_aot_desc[3])
		memcpy(&w, cbc_aot_image + (at & ~(uint64_t)7), 8);
	else
		memcpy(&w, (const void *)(uintptr_t)pc, 8);
	return w;
}

uint64_t CTIL_N(host_aot_map)(uint64_t n)
{
	int64_t m = rt_mmap(0, n, L_PROT_READ | L_PROT_WRITE, L_MAP_PRIVATE | L_MAP_ANON, -1, 0);
	return rt_mmap_err(m) ? 0 : (uint64_t)m;
}

/* ---- thread slots, clone+futex threads, and __xcc_errno ---- */
static uint32_t thr_mu;
static uint8_t slot_used[CBC_AOT_SIGNAL_SLOT];
static uint8_t slot_dirty[CBC_AOT_SIGNAL_SLOT];
static uint32_t slot_ktid[CBC_AOT_SIGNAL_SLOT];
static uint64_t slot_self_id[CBC_AOT_SIGNAL_SLOT];
static int slot_errno[CBC_AOT_THREADS];

struct cbc_thread_ent {
	uint64_t tid;
	uint32_t ktid;
	uint64_t fn;
	uint64_t arg;
	uint64_t retval;
	uint32_t aot_slot;
	void *stack_base;
	int detached;
	int exited;
	int joined;
};

#define RT_THREAD_STACK_SZ (1024u * 1024u)
static struct cbc_thread_ent cbc_thrs[CBC_AOT_SIGNAL_SLOT];
static uint64_t cbc_thr_next_id = 2;

static void call_end(uint64_t fault)
{
	if (fault >= 2)
		rt_exit_group((int)((fault >> 8) & 0xff));
	if (fault)
		rt_exit_group(3);
}

static uint32_t slot_take_locked(int *was_dirty)
{
	uint32_t s;
	for (s = 0; s < CBC_AOT_SIGNAL_SLOT; s++) {
		if (!slot_used[s]) {
			slot_used[s] = 1;
			*was_dirty = slot_dirty[s];
			slot_dirty[s] = 0;
			return s;
		}
	}
	return CBC_AOT_THREADS;
}

uint32_t CTIL_N(host_aot_slot)(void)
{
	uint32_t kt = (uint32_t)lsys0(LNR_gettid);
	uint32_t s;
	int dirty = 0;

	for (s = 0; s < CBC_AOT_SIGNAL_SLOT; s++) {
		if (slot_used[s] && __atomic_load_n(&slot_ktid[s], __ATOMIC_ACQUIRE) == kt)
			return s;
	}
	rt_lock(&thr_mu);
	for (s = 0; s < CBC_AOT_SIGNAL_SLOT; s++) {
		if (slot_used[s] && slot_ktid[s] == kt) {
			rt_unlock(&thr_mu);
			return s;
		}
	}
	s = slot_take_locked(&dirty);
	if (s < CBC_AOT_SIGNAL_SLOT) {
		slot_self_id[s] = 1;
		__atomic_store_n(&slot_ktid[s], kt, __ATOMIC_RELEASE);
	}
	rt_unlock(&thr_mu);
	if (s >= CBC_AOT_SIGNAL_SLOT) {
		rt_err("cbcaot: host thread runs bitcode: no free slot\n");
		return CBC_AOT_THREADS;
	}
	if (dirty)
		(void)CTIL_N(aot_tls_reset)(s);
	return s;
}

/* ---- _start load-time CPU feature dispatch patching (CBCDISP1) ---- */
static int rt_patch_text_jump(uint32_t target_off, uint32_t winner_off)
{
	uint8_t patch[8];
	size_t patch_len;
	uint64_t pagesz;
	uintptr_t at, pstart, pend;
	size_t plen;

	if (target_off == winner_off)
		return 0;
#if defined(__x86_64__)
	{
		int64_t disp = (int64_t)winner_off - ((int64_t)target_off + 5);
		int32_t d32;
		if (disp != (int32_t)disp)
			return -1;
		d32 = (int32_t)disp;
		patch[0] = 0xE9u;
		memcpy(patch + 1, &d32, 4);
		patch_len = 5u;
	}
#elif defined(__aarch64__)
	{
		int64_t disp = (int64_t)winner_off - (int64_t)target_off;
		uint32_t b;
		if ((disp & 3) != 0 || disp >= ((int64_t)1 << 27) || disp < -((int64_t)1 << 27))
			return -1;
		b = 0x14000000u | ((uint32_t)(disp >> 2) & 0x03FFFFFFu);
		memcpy(patch, &b, 4);
		patch_len = 4u;
	}
#elif defined(__riscv) && __riscv_xlen == 64
	{
		int64_t disp = (int64_t)winner_off - (int64_t)target_off;
		uint32_t hi20, lo12, insn[2];
		if (disp < -((int64_t)1 << 31) || disp >= ((int64_t)1 << 31) - 0x800)
			return -1;
		hi20 = ((uint32_t)(disp + 0x800) >> 12) & 0xFFFFFu;
		lo12 = (uint32_t)disp & 0xFFFu;
		insn[0] = 0x00000317u | (hi20 << 12); /* auipc t1, hi20 */
		insn[1] = 0x00030067u | (lo12 << 20); /* jr lo12(t1) */
		memcpy(patch, insn, 8);
		patch_len = 8u;
	}
#endif
	pagesz = rt_page_size();
	at = (uintptr_t)(cbc_aot_text + target_off);
	pstart = at & ~(uintptr_t)(pagesz - 1u);
	pend = (at + patch_len + (uintptr_t)(pagesz - 1u)) & ~(uintptr_t)(pagesz - 1u);
	plen = (size_t)(pend - pstart);
	if (lsys3(LNR_mprotect, (long)pstart, (long)plen, L_PROT_READ | L_PROT_WRITE) != 0)
		return -1;
	memcpy((void *)at, patch, patch_len);
#if defined(__aarch64__) || (defined(__riscv) && __riscv_xlen == 64)
	rt_clear_cache((char *)at, (char *)at + patch_len);
#endif
	if (lsys3(LNR_mprotect, (long)pstart, (long)plen, L_PROT_READ | L_PROT_EXEC) != 0)
		return -1;
	return 0;
}

static int rt_resolve_dispatch(void)
{
	uint64_t base, words, ncode, bss, img_end, code_end, data_end, addr;
	uint64_t features = rt_cpu_features;

	if (!cbc_aot_desc || !cbc_aot_table || !cbc_aot_text)
		return 0;
	base = cbc_aot_desc[0];
	words = cbc_aot_desc[2];
	ncode = cbc_aot_desc[3];
	bss = cbc_aot_desc[4];
	code_end = base + 8u * ncode;
	data_end = base + 8u * words;
	img_end = base + ((8u * words + bss + 4095u) & ~(uint64_t)4095u);
	if (data_end <= code_end || data_end - code_end < sizeof(struct cbc_dispatch_desc))
		return 0;

	for (addr = code_end; addr + sizeof(struct cbc_dispatch_desc) <= data_end; addr += 8u) {
		uint64_t m0, m1;
		struct cbc_dispatch_desc *d;
		uint64_t target_pc, resolver_pc, winner_pc = 0;
		uint64_t tidx, widx;
		uint32_t target_ent, winner_ent;

		memcpy(&m0, (const void *)(uintptr_t)addr, 8);
		if (m0 != CBC_DISPATCH_MAGIC0)
			continue;
		memcpy(&m1, (const void *)(uintptr_t)(addr + 8u), 8);
		if (m1 != CBC_DISPATCH_MAGIC1)
			continue;
		d = (struct cbc_dispatch_desc *)(uintptr_t)addr;
		if (d->version != CBC_DISPATCH_VERSION || d->reserved != 0)
			continue;

		target_pc = (uint64_t)(uintptr_t)d->target_fn;
		resolver_pc = (uint64_t)(uintptr_t)d->resolver_fn;
		if (target_pc < base || target_pc >= code_end || ((target_pc - base) & 7u) != 0) {
			rt_err("cbcaot: dispatch target_fn outside code range\n");
			return -1;
		}
		tidx = (target_pc - base) / 8u;
		target_ent = cbc_aot_table[tidx];
		if (target_ent == 0) {
			rt_err("cbcaot: dispatch target_fn has no compiled block\n");
			return -1;
		}

		if (resolver_pc != 0) {
			static const char sig[] = "i:i";
			uint64_t regs[14];
			uint64_t fault = 0;
			uint32_t s;
			if (resolver_pc < base || resolver_pc >= code_end || ((resolver_pc - base) & 7u) != 0 ||
			    cbc_aot_table[(resolver_pc - base) / 8u] == 0) {
				rt_err("cbcaot: dispatch resolver_fn invalid\n");
				return -1;
			}
			s = CTIL_N(host_aot_slot)();
			if (s >= CBC_AOT_SIGNAL_SLOT)
				return -1;
			memset(regs, 0, sizeof regs);
			regs[0] = features;
			winner_pc = CTIL_N(aot_call)(s, resolver_pc, (uint64_t)(uintptr_t)sig,
						     (uint64_t)(uintptr_t)regs, (uint64_t)(uintptr_t)&fault);
			if (fault != 0) {
				rt_err("cbcaot: dispatch resolver faulted\n");
				return -1;
			}
		} else if (d->tiers != NULL && d->ntiers > 0) {
			uint64_t taddr = (uint64_t)(uintptr_t)d->tiers;
			uint64_t tbytes = d->ntiers * sizeof(struct cbc_dispatch_tier);
			uint64_t i;
			if (d->ntiers > 1024u || taddr < base || taddr + tbytes < taddr || taddr + tbytes > img_end) {
				rt_err("cbcaot: dispatch tier table out of bounds\n");
				return -1;
			}
			for (i = 0; i < d->ntiers; i++) {
				uint64_t req = d->tiers[i].req_features;
				uint64_t impl = (uint64_t)(uintptr_t)d->tiers[i].impl_fn;
				if ((features & req) == req && impl != 0) {
					winner_pc = impl;
					break;
				}
			}
		}

		if (winner_pc == 0)
			winner_pc = target_pc;
		if (winner_pc < base || winner_pc >= code_end || ((winner_pc - base) & 7u) != 0) {
			rt_err("cbcaot: dispatch resolved function outside code range\n");
			return -1;
		}
		widx = (winner_pc - base) / 8u;
		winner_ent = cbc_aot_table[widx];
		if (winner_ent == 0) {
			rt_err("cbcaot: dispatch resolved function has no compiled block\n");
			return -1;
		}

		if (winner_ent != target_ent) {
			if (rt_patch_text_jump(target_ent - 1u, winner_ent - 1u) != 0) {
				rt_err("cbcaot: dispatch failed to patch target jump\n");
				return -1;
			}
			cbc_aot_table[tidx] = winner_ent;
		}
		if (d->slot_ptr != NULL)
			memcpy(d->slot_ptr, &winner_pc, 8);
		d->resolved_fn = (cbc_dispatch_fn_t)(uintptr_t)winner_pc;
		d->resolved_features = features;
		d->flags |= CBC_DISPATCH_FLAG_RESOLVED;
		addr += sizeof(struct cbc_dispatch_desc) - 8u;
	}
	return 0;
}

int *__xcc_errno(void)
{
	uint32_t s = CTIL_N(host_aot_slot)();
	return &slot_errno[s < CBC_AOT_THREADS ? s : CBC_AOT_SIGNAL_SLOT];
}

static uint64_t thread_self_run(void)
{
	uint32_t kt = (uint32_t)lsys0(LNR_gettid);
	uint32_t s;
	for (s = 0; s < CBC_AOT_SIGNAL_SLOT; s++) {
		if (slot_used[s] && __atomic_load_n(&slot_ktid[s], __ATOMIC_ACQUIRE) == kt)
			return slot_self_id[s] ? slot_self_id[s] : 1;
	}
	return 1;
}

__attribute__((used)) static void cbc_thread_trampoline(struct cbc_thread_ent *e)
{
	static const char letters[] = "i:i";
	uint64_t fn, arg, tid, r, fault = 0;
	uint64_t regs[14];
	uint32_t s, kt = (uint32_t)lsys0(LNR_gettid);
	int dirty;

	rt_lock(&thr_mu);
	fn = e->fn;
	arg = e->arg;
	tid = e->tid;
	s = e->aot_slot;
	dirty = slot_dirty[s];
	slot_dirty[s] = 0;
	slot_self_id[s] = tid;
	__atomic_store_n(&slot_ktid[s], kt, __ATOMIC_RELEASE);
	rt_unlock(&thr_mu);

	if (dirty)
		(void)CTIL_N(aot_tls_reset)(s);
	memset(regs, 0, sizeof regs);
	regs[0] = arg;
	r = CTIL_N(aot_call)(s, fn, (uint64_t)(uintptr_t)letters, (uint64_t)(uintptr_t)regs,
			     (uint64_t)(uintptr_t)&fault);

	rt_lock(&thr_mu);
	__atomic_store_n(&slot_ktid[s], 0, __ATOMIC_RELEASE);
	slot_self_id[s] = 0;
	slot_dirty[s] = 1;
	slot_used[s] = 0;
	e->retval = r;
	e->exited = 1;
	if (e->detached)
		e->tid = 0;
	rt_unlock(&thr_mu);

	call_end(fault);
	lsys1(LNR_exit, 0);
	for (;;)
		;
}

/* Raw Linux clone wrapper: child enters fn(arg) on child_stack_top; parent gets child tid or -errno */
static int64_t rt_clone_thread(void *child_stack_top, uint32_t *ktid_ptr,
			       void (*fn)(struct cbc_thread_ent *), struct cbc_thread_ent *arg)
{
	uint64_t sp = ((uint64_t)(uintptr_t)child_stack_top) & ~(uint64_t)15;
#if defined(__x86_64__)
	int64_t ret;
	sp -= 16;
	((uint64_t *)(uintptr_t)sp)[0] = (uint64_t)(uintptr_t)fn;
	((uint64_t *)(uintptr_t)sp)[1] = (uint64_t)(uintptr_t)arg;
	{
		register long r10 __asm__("r10") = (long)ktid_ptr; /* ctid on x86-64 */
		register long r8  __asm__("r8")  = 0;              /* tls */
		__asm__ volatile(
			"syscall\n"
			"test %%rax, %%rax\n"
			"jnz 1f\n"
			"xor %%rbp, %%rbp\n"
			"pop %%rax\n"
			"pop %%rdi\n"
			"call *%%rax\n"
			"mov $60, %%eax\n"
			"xor %%edi, %%edi\n"
			"syscall\n"
			"1:\n"
			: "=a"(ret)
			: "a"((long)LNR_clone), "D"((long)L_CLONE_THREAD_FLG),
			  "S"((long)sp), "d"((long)ktid_ptr), "r"(r10), "r"(r8)
			: "rcx", "r11", "memory");
	}
	return ret;
#elif defined(__aarch64__)
	sp -= 16;
	((uint64_t *)(uintptr_t)sp)[0] = (uint64_t)(uintptr_t)fn;
	((uint64_t *)(uintptr_t)sp)[1] = (uint64_t)(uintptr_t)arg;
	{
		register long x8 __asm__("x8") = LNR_clone;
		register long x0 __asm__("x0") = (long)L_CLONE_THREAD_FLG;
		register long x1 __asm__("x1") = (long)sp;
		register long x2 __asm__("x2") = (long)ktid_ptr; /* ptid */
		register long x3 __asm__("x3") = 0;              /* tls */
		register long x4 __asm__("x4") = (long)ktid_ptr; /* ctid */
		__asm__ volatile(
			"svc #0\n"
			"cbnz x0, 1f\n"
			"mov x29, #0\n"
			"ldp x9, x0, [sp], #16\n"
			"blr x9\n"
			"mov x8, #93\n"
			"mov x0, #0\n"
			"svc #0\n"
			"1:\n"
			: "+r"(x0)
			: "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4)
			: "x9", "memory");
		return (int64_t)x0;
	}
#elif defined(__riscv) && __riscv_xlen == 64
	sp -= 16;
	((uint64_t *)(uintptr_t)sp)[0] = (uint64_t)(uintptr_t)fn;
	((uint64_t *)(uintptr_t)sp)[1] = (uint64_t)(uintptr_t)arg;
	{
		register long a7 __asm__("a7") = LNR_clone;
		register long a0 __asm__("a0") = (long)L_CLONE_THREAD_FLG;
		register long a1 __asm__("a1") = (long)sp;
		register long a2 __asm__("a2") = (long)ktid_ptr; /* ptid */
		register long a3 __asm__("a3") = 0;              /* tls */
		register long a4 __asm__("a4") = (long)ktid_ptr; /* ctid */
		__asm__ volatile(
			"ecall\n"
			"bnez a0, 1f\n"
			"mv fp, zero\n"
			"ld t0, 0(sp)\n"
			"ld a0, 8(sp)\n"
			"addi sp, sp, 16\n"
			"jalr t0\n"
			"li a7, 93\n"
			"li a0, 0\n"
			"ecall\n"
			"1:\n"
			: "+r"(a0)
			: "r"(a7), "r"(a1), "r"(a2), "r"(a3), "r"(a4)
			: "t0", "memory");
		return (int64_t)a0;
	}
#endif
}

static int64_t thread_create_run(uint64_t fn, uint64_t arg, int detached)
{
	uint32_t i, s;
	int dirty = 0;
	struct cbc_thread_ent *e = NULL;
	uint64_t tid;
	int64_t cr;

	rt_lock(&thr_mu);
	for (i = 0; i < CBC_AOT_SIGNAL_SLOT; i++) {
		if (cbc_thrs[i].tid == 0 && __atomic_load_n(&cbc_thrs[i].ktid, __ATOMIC_ACQUIRE) == 0) {
			e = &cbc_thrs[i];
			break;
		}
	}
	if (!e) {
		rt_unlock(&thr_mu);
		return -L_EAGAIN;
	}
	if (!e->stack_base) {
		int64_t sm = rt_mmap(0, RT_THREAD_STACK_SZ, L_PROT_READ | L_PROT_WRITE,
				     L_MAP_PRIVATE | L_MAP_ANON, -1, 0);
		if (rt_mmap_err(sm)) {
			rt_unlock(&thr_mu);
			return -L_ENOMEM;
		}
		e->stack_base = (void *)(uintptr_t)sm;
	}
	s = slot_take_locked(&dirty);
	if (s >= CBC_AOT_SIGNAL_SLOT) {
		rt_unlock(&thr_mu);
		return -L_EAGAIN;
	}
	slot_dirty[s] = (uint8_t)dirty;
	tid = cbc_thr_next_id++;
	e->tid = tid;
	e->fn = fn;
	e->arg = arg;
	e->retval = 0;
	e->aot_slot = s;
	e->detached = detached ? 1 : 0;
	e->exited = 0;
	e->joined = 0;
	__atomic_store_n(&e->ktid, 1u, __ATOMIC_RELEASE);
	cr = rt_clone_thread((uint8_t *)e->stack_base + RT_THREAD_STACK_SZ, &e->ktid, cbc_thread_trampoline, e);
	if (cr < 0) {
		__atomic_store_n(&e->ktid, 0u, __ATOMIC_RELEASE);
		e->tid = 0;
		slot_used[s] = 0;
		rt_unlock(&thr_mu);
		return cr;
	}
	rt_unlock(&thr_mu);
	return (int64_t)tid;
}

static int64_t thread_join_run(uint64_t tid, uint64_t *retval)
{
	uint32_t i, kt;
	struct cbc_thread_ent *e = NULL;

	if (tid == thread_self_run())
		return -L_EDEADLK;
	rt_lock(&thr_mu);
	for (i = 0; i < CBC_AOT_SIGNAL_SLOT; i++) {
		if (cbc_thrs[i].tid == tid) {
			e = &cbc_thrs[i];
			break;
		}
	}
	if (!e) {
		rt_unlock(&thr_mu);
		return -L_ESRCH;
	}
	if (e->detached || e->joined) {
		rt_unlock(&thr_mu);
		return -L_EINVAL;
	}
	e->joined = 1;
	rt_unlock(&thr_mu);

	while ((kt = __atomic_load_n(&e->ktid, __ATOMIC_ACQUIRE)) != 0)
		lsys6(LNR_futex, (long)&e->ktid, 0 /* FUTEX_WAIT: matches kernel CLONE_CHILD_CLEARTID */, (long)kt, 0, 0, 0);

	rt_lock(&thr_mu);
	if (retval)
		*retval = e->retval;
	e->tid = 0;
	rt_unlock(&thr_mu);
	return 0;
}

static int64_t thread_detach_run(uint64_t tid)
{
	uint32_t i;
	struct cbc_thread_ent *e = NULL;

	rt_lock(&thr_mu);
	for (i = 0; i < CBC_AOT_SIGNAL_SLOT; i++) {
		if (cbc_thrs[i].tid == tid) {
			e = &cbc_thrs[i];
			break;
		}
	}
	if (!e) {
		rt_unlock(&thr_mu);
		return -L_ESRCH;
	}
	if (e->detached || e->joined) {
		rt_unlock(&thr_mu);
		return -L_EINVAL;
	}
	e->detached = 1;
	if (e->exited)
		e->tid = 0;
	rt_unlock(&thr_mu);
	return 0;
}

/* ---- fork CoW for image_fd ---- */
static int fork_fd = -1;
static int fork_err;

static void fork_prepare(void)
{
	uint64_t base = cbc_aot_desc[0], words = cbc_aot_desc[2], bss = cbc_aot_desc[4];
	uint64_t size = (8 * words + bss + 4095) & ~(uint64_t)4095;
	int64_t at = 0, end;
	int fd;

	fork_fd = -1;
	fork_err = 0;
	if (load_status != 0)
		return;
	fd = image_memfd();
	if (fd < 0 || lsys2(LNR_ftruncate, fd, (long)size) != 0) {
		fork_err = 1;
		if (fd >= 0)
			lsys1(LNR_close, fd);
		return;
	}
	while (!fork_err && (uint64_t)at < size) {
		at = lsys3(LNR_lseek, image_fd, (long)at, L_SEEK_DATA);
		if (at < 0) {
			if (at != -L_ENXIO)
				fork_err = 1;
			break;
		}
		end = lsys3(LNR_lseek, image_fd, (long)at, L_SEEK_HOLE);
		if (end < 0) {
			fork_err = 1;
			break;
		}
		if ((uint64_t)end > size)
			end = (int64_t)size;
		while (!fork_err && at < end) {
			int64_t n = lsys4(LNR_pwrite64, fd, (long)(base + (uint64_t)at), (long)(end - at), (long)at);
			if (n == -L_EINTR)
				continue;
			if (n <= 0)
				fork_err = 1;
			else
				at += n;
		}
	}
	if (fork_err) {
		lsys1(LNR_close, fd);
		return;
	}
	fork_fd = fd;
}

static void fork_parent(void)
{
	if (fork_fd >= 0)
		lsys1(LNR_close, fork_fd);
	fork_fd = -1;
}

static void fork_child(uint32_t old_ktid)
{
	uint64_t base = cbc_aot_desc[0], words = cbc_aot_desc[2], bss = cbc_aot_desc[4];
	uint64_t size = (8 * words + bss + 4095) & ~(uint64_t)4095;
	uint64_t code = (8 * cbc_aot_desc[3] + 4095) & ~(uint64_t)4095;
	uint32_t new_ktid = (uint32_t)lsys0(LNR_gettid);
	uint32_t s;

	if (load_status != 0)
		return;
	if (fork_err || fork_fd < 0) {
		rt_err("cbcaot: fork child failed to clone image memory\n");
		rt_exit_group(127);
	}
	if ((uint64_t)rt_mmap(base, size, L_PROT_READ | L_PROT_WRITE, L_MAP_SHARED | L_MAP_FIXED, fork_fd, 0) != base ||
	    (uint64_t)rt_mmap((uint64_t)(uintptr_t)cbc_aot_home, size, L_PROT_READ | L_PROT_WRITE,
			      L_MAP_SHARED | L_MAP_FIXED, fork_fd, 0) != (uint64_t)(uintptr_t)cbc_aot_home) {
		rt_err("cbcaot: fork child failed to remap image memory\n");
		rt_exit_group(127);
	}
	if (cbc_aot_fns[0] != 0 && lsys3(LNR_mprotect, (long)base, (long)code, L_PROT_READ | L_PROT_EXEC) != 0) {
		rt_err("cbcaot: fork child failed to re-protect code pages\n");
		rt_exit_group(127);
	}
	lsys1(LNR_close, image_fd);
	image_fd = fork_fd;
	fork_fd = -1;
	thr_mu = 0;
	for (s = 0; s < CBC_AOT_SIGNAL_SLOT; s++) {
		if (slot_used[s] && slot_ktid[s] == old_ktid)
			slot_ktid[s] = new_ktid;
	}
}

/* ---- signal handlers (direct Linux rt_sigaction + SA_RESTORER on x86-64) ---- */
static uint64_t cbc_sig_fn[32];
static uint8_t cbc_sig_is_info[32];
static uint32_t sig_busy;

struct k_sigaction {
	union {
		void (*sa_handler)(int);
		void (*sa_sigaction)(int, void *, void *);
	} u;
	unsigned long flags;
	void (*restorer)(void);
	uint64_t mask;
};

#if defined(__x86_64__)
extern void rt_sigreturn_tramp(void);
__asm__(".text\n"
	".globl rt_sigreturn_tramp\n"
	".hidden rt_sigreturn_tramp\n"
	"rt_sigreturn_tramp:\n"
	"	mov $15, %rax\n"
	"	syscall\n");
#endif

static void signal_run(uint64_t pc, int sig)
{
	static const char letters[] = "v:i";
	uint64_t regs[14] = {(uint64_t)sig}, fault = 0;
	if (rt_xchg32_acq(&sig_busy, 1u)) {
		rt_err("cbcaot: a signal came while a handler ran: its handler does not run\n");
		return;
	}
	(void)CTIL_N(aot_call)(CBC_AOT_SIGNAL_SLOT, pc, (uint64_t)(uintptr_t)letters, (uint64_t)(uintptr_t)regs,
			       (uint64_t)(uintptr_t)&fault);
	__atomic_store_n(&sig_busy, 0u, __ATOMIC_RELEASE);
	call_end(fault);
}

static void signal_run_info(uint64_t pc, int sig, uint64_t info, uint64_t uctx)
{
	static const char letters[] = "v:iii";
	uint64_t regs[14] = {(uint64_t)sig, info, uctx}, fault = 0;
	if (rt_xchg32_acq(&sig_busy, 1u)) {
		rt_err("cbcaot: a signal came while a handler ran: its handler does not run\n");
		return;
	}
	(void)CTIL_N(aot_call)(CBC_AOT_SIGNAL_SLOT, pc, (uint64_t)(uintptr_t)letters, (uint64_t)(uintptr_t)regs,
			       (uint64_t)(uintptr_t)&fault);
	__atomic_store_n(&sig_busy, 0u, __ATOMIC_RELEASE);
	call_end(fault);
}

static void rt_on_signal(int sig)
{
	if (sig > 0 && sig < 32 && cbc_sig_fn[sig] > 1)
		signal_run(cbc_sig_fn[sig], sig);
}

static void rt_on_siginfo(int sig, void *info, void *uctx)
{
	(void)uctx;
	if (sig > 0 && sig < 32 && cbc_sig_fn[sig] > 1) {
		uint8_t si[128];
		memset(si, 0, sizeof si);
		if (info)
			memcpy(si, info, sizeof si);
		else
			memcpy(si, &sig, 4);
		signal_run_info(cbc_sig_fn[sig], sig, (uint64_t)(uintptr_t)si, 0);
	}
}

/* ---- cbc_aot_call (thunks & ways_in) ---- */
uint64_t cbc_aot_call(const uint8_t *desc, const uint64_t *regs)
{
	const char *sig = (const char *)desc + 8, *c;
	uint64_t pc, r, fault = 0;
	uint32_t slot, ni = 0;

	memcpy(&pc, desc, 8);
	for (c = sig + 1; *c; c++)
		ni += *c == 'i';
	if (sig[0] == 0 || ni > 6) {
		rt_err("cbcaot: unsupported host callback signature\n");
		rt_exit_group(3);
	}
	if (CTIL_N(host_aot_load)() != 0)
		rt_exit_group(2);
	slot = CTIL_N(host_aot_slot)();
	if (slot >= CBC_AOT_THREADS)
		rt_exit_group(3);
	r = CTIL_N(aot_call)(slot, pc, (uint64_t)(uintptr_t)(desc + 8), (uint64_t)(uintptr_t)regs,
			     (uint64_t)(uintptr_t)&fault);
	call_end(fault);
	return r;
}

/* ---- ctil host console/arg/trap surface ---- */
void CTIL_N(host_console_error)(uint8_t on) { rt_console_err = on ? 1 : 0; }
void CTIL_N(host_exit_status)(int32_t status) { rt_exit_code = (int)status; }

void CTIL_N(host_write_buf)(const char *s, uint32_t n)
{
	if (n > 0)
		rt_write_all(rt_console_err ? 2 : 1, s, n);
}

void CTIL_N(trap)(const char *what, const char *where)
{
	rt_err("trap: ");
	rt_err(what ? what : "error");
	rt_err(" (");
	rt_err(where ? where : "?");
	rt_err(")\n");
	rt_exit_group(1);
}

int32_t CTIL_N(host_arg_byte)(uint32_t i, uint32_t k)
{
	if (i + 1u >= (uint32_t)rt_argc || !rt_argv[i + 1u])
		return -2;
	{
		const char *s = rt_argv[i + 1u];
		size_t n = rt_strlen(s);
		return k < n ? (int32_t)(unsigned char)s[k] : -1;
	}
}

int32_t CTIL_N(host_arg_setting)(const char *name, uint32_t i)
{
	(void)name;
	(void)i;
	return -1;
}

/* ---- cbc_map reservation (sys 10/11) ---- */
#define CBC_MAP_ROOM ((uint64_t)1 << 36)
static uint64_t cbc_map_base, cbc_map_next;
static uint32_t cbc_map_mu;

static uint64_t rt_cbc_map(uint64_t n)
{
	uint64_t size = (n + 0xFFFFu) & ~(uint64_t)0xFFFFu, at;
	rt_lock(&cbc_map_mu);
	if (cbc_map_base == 0) {
		int64_t m = rt_mmap(0, CBC_MAP_ROOM + 0x10000u, L_PROT_READ | L_PROT_WRITE,
				    L_MAP_PRIVATE | L_MAP_ANON | L_MAP_NORESERVE, -1, 0);
		if (rt_mmap_err(m)) {
			rt_unlock(&cbc_map_mu);
			return 0;
		}
		cbc_map_base = ((uint64_t)m + 0xFFFFu) & ~(uint64_t)0xFFFFu;
		cbc_map_next = cbc_map_base;
	}
	if (size < n || size > cbc_map_base + CBC_MAP_ROOM - cbc_map_next) {
		rt_unlock(&cbc_map_mu);
		return 0;
	}
	at = cbc_map_next;
	cbc_map_next += size;
	rt_unlock(&cbc_map_mu);
	return at;
}

/* ---- stat packing (x86-64 direct 144B, AArch64/RV64 unpack 128B -> 144B) ---- */
static void rt_pack_stat(const uint8_t *kbuf, uint8_t out[144])
{
#if defined(__x86_64__)
	memcpy(out, kbuf, 144);
#else
	uint64_t w;
	uint32_t mode, nlink, uid, gid;
	int32_t blksz;
	memset(out, 0, 144);
	memcpy(out + 0, kbuf + 0, 8);   /* st_dev */
	memcpy(out + 8, kbuf + 8, 8);   /* st_ino */
	memcpy(&mode, kbuf + 16, 4);
	memcpy(&nlink, kbuf + 20, 4);
	memcpy(&uid, kbuf + 24, 4);
	memcpy(&gid, kbuf + 28, 4);
	w = nlink;
	memcpy(out + 16, &w, 8);        /* st_nlink */
	memcpy(out + 24, &mode, 4);     /* st_mode */
	memcpy(out + 28, &uid, 4);      /* st_uid */
	memcpy(out + 32, &gid, 4);      /* st_gid */
	memcpy(out + 40, kbuf + 32, 8); /* st_rdev */
	memcpy(out + 48, kbuf + 48, 8); /* st_size */
	memcpy(&blksz, kbuf + 56, 4);
	w = (uint64_t)(int64_t)blksz;
	memcpy(out + 56, &w, 8);        /* st_blksize */
	memcpy(out + 64, kbuf + 64, 8); /* st_blocks */
	memcpy(out + 72, kbuf + 72, 48);/* atime/mtime/ctime sec+nsec */
#endif
}

/* ---- numeric IPv4 / IPv6 / localhost parser for sys 79 (getaddrinfo) ---- */
static int rt_parse_ipv4(const char *s, uint8_t out[4])
{
	int part = 0;
	for (part = 0; part < 4; part++) {
		unsigned v = 0;
		int d = 0;
		while (*s >= '0' && *s <= '9') {
			v = v * 10u + (unsigned)(*s++ - '0');
			if (v > 255u)
				return 0;
			d++;
		}
		if (d == 0)
			return 0;
		out[part] = (uint8_t)v;
		if (part < 3) {
			if (*s != '.')
				return 0;
			s++;
		}
	}
	return *s == '\0';
}

static int rt_parse_ipv6(const char *s, uint8_t out[16])
{
	uint16_t head[8], tail[8];
	int nh = 0, nt = 0, seen_cc = 0, i;
	memset(out, 0, 16);
	if (s[0] == ':' && s[1] == ':') {
		seen_cc = 1;
		s += 2;
		if (*s == '\0')
			return 1;
	}
	while (*s) {
		unsigned v = 0;
		int d = 0;
		while ((*s >= '0' && *s <= '9') || (*s >= 'a' && *s <= 'f') || (*s >= 'A' && *s <= 'F')) {
			unsigned h = (*s <= '9') ? (unsigned)(*s - '0')
				   : (*s <= 'F') ? (unsigned)(*s - 'A' + 10)
						 : (unsigned)(*s - 'a' + 10);
			v = (v << 4) | h;
			if (++d > 4)
				return 0;
			s++;
		}
		if (d == 0)
			return 0;
		if (!seen_cc) {
			if (nh >= 8)
				return 0;
			head[nh++] = (uint16_t)v;
		} else {
			if (nt >= 8)
				return 0;
			tail[nt++] = (uint16_t)v;
		}
		if (*s == '\0')
			break;
		if (*s != ':')
			return 0;
		s++;
		if (*s == ':') {
			if (seen_cc)
				return 0;
			seen_cc = 1;
			s++;
			if (*s == '\0')
				break;
		}
	}
	if ((!seen_cc && nh != 8) || (seen_cc && nh + nt >= 8))
		return 0;
	for (i = 0; i < nh; i++) {
		out[2 * i] = (uint8_t)(head[i] >> 8);
		out[2 * i + 1] = (uint8_t)(head[i] & 0xff);
	}
	for (i = 0; i < nt; i++) {
		int p = 8 - nt + i;
		out[2 * p] = (uint8_t)(tail[i] >> 8);
		out[2 * p + 1] = (uint8_t)(tail[i] & 0xff);
	}
	return 1;
}

static uint64_t rt_auxval(uint64_t type)
{
	uint64_t *a = rt_auxv;
	if (!a)
		return 0;
	while (a[0] != 0) {
		if (a[0] == type)
			return a[1];
		a += 2;
	}
	return 0;
}

static int64_t rt_string_out(const char *s, uint64_t dst, uint64_t cap)
{
	size_t n = rt_strlen(s) + 1;
	if (cap > 0 && dst != 0) {
		size_t copy = n <= cap ? n : (size_t)cap;
		memcpy((void *)(uintptr_t)dst, s, copy);
		if (n > cap)
			((uint8_t *)(uintptr_t)dst)[cap - 1] = 0;
	}
	return (int64_t)n;
}

/* ---- portable CBC sys 1..79 directly over Linux kernel syscalls ---- */
int64_t CTIL_N(host_cbc_sys)(uint32_t k, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4,
			     uint64_t a5)
{
	switch (k) {
	case 1: /* read */
		return lsys3(LNR_read, (long)a0, (long)a1, (long)a2);
	case 2: /* write */
		return lsys3(LNR_write, (long)a0, (long)a1, (long)a2);
	case 3: { /* open */
		long fl = (long)(a1 & 3);
		if (fl == 3 || (a1 & ~(uint64_t)(3 | 0x40 | 0x200 | 0x400)))
			return -L_EINVAL;
		if (a1 & 0x40) fl |= L_O_CREAT;
		if (a1 & 0x200) fl |= L_O_TRUNC;
		if (a1 & 0x400) fl |= L_O_APPEND;
		return lsys4(LNR_openat, L_AT_FDCWD, (long)a0, fl | L_O_CLOEXEC, (long)a2);
	}
	case 4: /* close */
		return lsys1(LNR_close, (long)a0);
	case 5: /* seek */
		if (a2 > 2)
			return -L_EINVAL;
		return lsys3(LNR_lseek, (long)a0, (long)a1, (long)a2);
	case 6: /* unlink */
		return lsys3(LNR_unlinkat, L_AT_FDCWD, (long)a0, 0);
	case 7: /* rename */
		return lsys4(LNR_renameat, L_AT_FDCWD, (long)a0, L_AT_FDCWD, (long)a1);
	case 8: /* clock_gettime: 0 realtime, 1 monotonic, 2 process CPU */
		return lsys2(LNR_clock_gettime, a0 == 0 ? 0 : a0 == 2 ? 2 : 1, (long)a1);
	case 9: /* getpid */
		return lsys0(LNR_getpid);
	case 10: { /* map */
		uint64_t at = rt_cbc_map(a0);
		return at ? (int64_t)at : -L_ENOMEM;
	}
	case 11: /* unmap */
		if (a1 == 0 || (a0 & 0xFFFFu) || a0 < cbc_map_base || a0 >= cbc_map_next || a1 > cbc_map_next - a0)
			return -L_EINVAL;
		return lsys2(LNR_munmap, (long)a0, (long)((a1 + 0xFFFFu) & ~(uint64_t)0xFFFFu));
	case 12: { /* arg */
		const char *v = a0 == 0xFFFFFFFEu ? (rt_argc > 0 ? rt_argv[0] : NULL)
			      : (a0 + 1 < (uint64_t)rt_argc ? rt_argv[a0 + 1] : NULL);
		return v ? rt_string_out(v, a1, a2) : -L_ENOENT;
	}
	case 13: { /* env */
		const char *name = (const char *)(uintptr_t)a0;
		size_t nl = rt_strlen(name);
		char **ep = rt_envp;
		while (ep && *ep) {
			if (memcmp(*ep, name, nl) == 0 && (*ep)[nl] == '=')
				return rt_string_out(*ep + nl + 1, a1, a2);
			ep++;
		}
		return -L_ENOENT;
	}
	case 14: { /* fork */
		uint32_t old_ktid = (uint32_t)lsys0(LNR_gettid);
		int64_t pid;
		fork_prepare();
		pid = lsys5(LNR_clone, L_SIGCHLD, 0, 0, 0, 0);
		if (pid == 0)
			fork_child(old_ktid);
		else
			fork_parent();
		return pid;
	}
	case 15: { /* wait4 */
		int32_t st = 0;
		int64_t pid = lsys4(LNR_wait4, (long)(int64_t)a0, (long)&st, (a2 & 1) ? 1 : 0, 0);
		if (pid > 0 && a1 != 0)
			memcpy((void *)(uintptr_t)a1, &st, 4);
		return pid;
	}
	case 16: { /* pipe */
		int32_t fds[2];
		int64_t r = lsys2(LNR_pipe2, (long)fds, 0);
		if (r < 0)
			return r;
		memcpy((void *)(uintptr_t)a0, fds, 8);
		return 0;
	}
	case 17: /* dup */
		return lsys1(LNR_dup, (long)a0);
	case 18: /* dup2 */
		if ((int)a0 == (int)a1)
			return lsys2(LNR_fcntl, (long)a0, 1 /* F_GETFD */) < 0 ? -L_EBADF : (int64_t)(int)a1;
		return lsys3(LNR_dup3, (long)a0, (long)a1, 0);
	case 19: /* kill */
		if (a1 >= 32)
			return -L_EINVAL;
		return lsys2(LNR_kill, (long)(int64_t)a0, (long)a1);
	case 20: /* getppid */
		return lsys0(LNR_getppid);
	case 21: { /* poll (fds, nfds, timeout_ms) via ppoll */
		int64_t ms = (int64_t)a2;
		uint64_t ts[2];
		uint64_t *tsp = NULL;
		if (a1 > 256)
			return -L_EINVAL;
		if (ms >= 0) {
			ts[0] = (uint64_t)(ms / 1000);
			ts[1] = (uint64_t)((ms % 1000) * 1000000);
			tsp = ts;
		}
		return lsys5(LNR_ppoll, (long)a0, (long)a1, (long)tsp, 0, 8);
	}
	case 22: { /* signal */
		struct k_sigaction sa;
		uint64_t old;
		if (a0 == 0 || a0 >= 32 || a0 == 9)
			return -L_EINVAL;
		memset(&sa, 0, sizeof sa);
		sa.flags = L_SA_RESTART;
#if defined(__x86_64__)
		sa.flags |= L_SA_RESTORER;
		sa.restorer = rt_sigreturn_tramp;
#endif
		sa.u.sa_handler = a1 == 0 ? (void (*)(int))0 : a1 == 1 ? (void (*)(int))1 : rt_on_signal;
		old = cbc_sig_fn[a0];
		cbc_sig_fn[a0] = a1;
		cbc_sig_is_info[a0] = 0;
		{
			int64_t r = lsys4(LNR_rt_sigaction, (long)a0, (long)&sa, 0, 8);
			if (r < 0) {
				cbc_sig_fn[a0] = old;
				return r;
			}
		}
		return (int64_t)old;
	}
	case 23: { /* alarm */
		int64_t it[4] = {0, 0, (int64_t)a0, 0}, old[4] = {0, 0, 0, 0};
		lsys3(LNR_setitimer, 0, (long)it, (long)old);
		return old[2] + (old[3] > 0 ? 1 : 0);
	}
	case 24: /* parent-death signal */
		if (a0 >= 32)
			return -L_EINVAL;
		return lsys5(LNR_prctl, 1 /* PR_SET_PDEATHSIG */, (long)a0, 0, 0, 0);
	case 25: { /* cpus online via sched_getaffinity */
		uint64_t mask[16];
		int64_t r = lsys3(LNR_sched_getaffinity, 0, sizeof mask, (long)mask);
		int64_t cnt = 0, i;
		if (r <= 0)
			return 1;
		for (i = 0; i < r / 8; i++)
			cnt += rt_popcount64(mask[i]);
		return cnt < 1 ? 1 : cnt;
	}
	case 26: { /* stat */
		uint8_t kbuf[144], out[144];
		int64_t r = lsys4(LNR_newfstatat, L_AT_FDCWD, (long)a0, (long)kbuf, 0);
		if (r < 0)
			return r;
		rt_pack_stat(kbuf, out);
		memcpy((void *)(uintptr_t)a1, out, 144);
		return 0;
	}
	case 27: { /* dir (path, buf, max) via getdents64: 8B LE d_ino + 1B d_type + NUL d_name (B11) */
		int64_t fd = lsys4(LNR_openat, L_AT_FDCWD, (long)a0, L_O_RDONLY | L_O_DIRECTORY | L_O_CLOEXEC, 0);
		uint8_t dbuf[4096];
		uint64_t at = 0;
		if (fd < 0)
			return fd;
		for (;;) {
			int64_t got = lsys3(LNR_getdents64, (long)fd, (long)dbuf, sizeof dbuf);
			int64_t pos = 0;
			if (got < 0) {
				lsys1(LNR_close, (long)fd);
				return got;
			}
			if (got == 0)
				break;
			while (pos < got) {
				uint16_t reclen;
				uint8_t hdr[9];
				const char *nm = (const char *)(dbuf + pos + 19);
				size_t nl = rt_strlen(nm) + 1;
				size_t rec = 9 + nl;
				memcpy(&reclen, dbuf + pos + 16, 2);
				memcpy(hdr, dbuf + pos + 0, 8); /* d_ino */
				hdr[8] = dbuf[pos + 18];        /* d_type */
				if (at + rec <= a2 && a1 != 0) {
					memcpy((uint8_t *)(uintptr_t)a1 + at, hdr, 9);
					memcpy((uint8_t *)(uintptr_t)a1 + at + 9, nm, nl);
				}
				at += rec;
				pos += reclen;
			}
		}
		lsys1(LNR_close, (long)fd);
		return (int64_t)at;
	}
	case 28: /* touch (fd) */
		return lsys4(LNR_utimensat, (long)a0, 0, 0, 0);
	case 29: { /* exec (path, argv) */
		char *av[257];
		uint64_t ea;
		int i;
		for (i = 0;; i++) {
			memcpy(&ea, (const void *)(uintptr_t)(a1 + 8 * (uint64_t)i), 8);
			if (ea == 0)
				break;
			if (i == 255)
				return -L_E2BIG;
			av[i] = (char *)(uintptr_t)ea;
		}
		av[i] = NULL;
		return lsys3(LNR_execve, (long)a0, (long)av, (long)rt_envp);
	}
	case 30: /* umask */
		return lsys1(LNR_umask, (long)(a0 & 0777));
	case 31: /* chmod */
		return lsys4(LNR_fchmodat, L_AT_FDCWD, (long)a0, (long)(a1 & 07777), 0);
	case 32: { /* getcwd */
		char p0[4096];
		int64_t r = lsys2(LNR_getcwd, (long)p0, sizeof p0);
		if (r < 0)
			return r;
		if ((uint64_t)r > a1)
			return -L_ERANGE;
		memcpy((void *)(uintptr_t)a0, p0, (size_t)r);
		return r;
	}
	case 33: /* pread */
		return lsys4(LNR_pread64, (long)a0, (long)a1, (long)a2, (long)a3);
	case 34: /* pwrite */
		return lsys4(LNR_pwrite64, (long)a0, (long)a1, (long)a2, (long)a3);
	case 35: { /* fstat */
		uint8_t kbuf[144], out[144];
		int64_t r = lsys2(LNR_fstat, (long)a0, (long)kbuf);
		if (r < 0)
			return r;
		rt_pack_stat(kbuf, out);
		memcpy((void *)(uintptr_t)a1, out, 144);
		return 0;
	}
	case 36: { /* lstat */
		uint8_t kbuf[144], out[144];
		int64_t r = lsys4(LNR_newfstatat, L_AT_FDCWD, (long)a0, (long)kbuf, L_AT_SYMLINK_NOFOL);
		if (r < 0)
			return r;
		rt_pack_stat(kbuf, out);
		memcpy((void *)(uintptr_t)a1, out, 144);
		return 0;
	}
	case 37: /* ftruncate */
		return lsys2(LNR_ftruncate, (long)a0, (long)a1);
	case 38: /* fcntl */
		if (a1 == 0 || a1 == 1 || a1 == 2 || a1 == 3 || a1 == 4 || a1 == 1030 || a1 == 1033 || a1 == 1034)
			return lsys3(LNR_fcntl, (long)a0, (long)a1, (long)a2);
		return -L_EINVAL;
	case 39: /* mkdir */
		return lsys3(LNR_mkdirat, L_AT_FDCWD, (long)a0, (long)(a1 & 07777));
	case 40: /* rmdir */
		return lsys3(LNR_unlinkat, L_AT_FDCWD, (long)a0, L_AT_REMOVEDIR);
	case 41: /* readlink */
		return lsys4(LNR_readlinkat, L_AT_FDCWD, (long)a0, (long)a1, (long)a2);
	case 42: /* access */
		if (a1 & ~(uint64_t)7)
			return -L_EINVAL;
		return lsys4(LNR_faccessat, L_AT_FDCWD, (long)a0, (long)a1, 0);
	case 43: { /* pathconf */
		int64_t r = lsys4(LNR_faccessat, L_AT_FDCWD, (long)a0, 0, 0);
		if (r < 0)
			return r;
		if (a1 == 3)
			return 255;  /* _PC_NAME_MAX */
		if (a1 == 4)
			return 4096; /* _PC_PATH_MAX */
		return -L_EINVAL;
	}
	case 44: { /* utimensat / futimens */
		if (a3 & ~(uint64_t)0x100)
			return -L_EINVAL;
		return lsys4(LNR_utimensat, (long)(int64_t)a0, (long)a1, (long)a2, a1 ? (long)(a3 & 0x100) : 0);
	}
	case 45: /* fsync / fdatasync */
		if (a1 == 0)
			return lsys1(LNR_fsync, (long)a0);
		if (a1 == 1)
			return lsys1(LNR_fdatasync, (long)a0);
		return -L_EINVAL;
	case 46: /* mmap_ex */
		if (a1 == 0)
			return -L_EINVAL;
		return lsys6(LNR_mmap, (long)a0, (long)a1, (long)a2, (long)a3, (long)(int64_t)a4, (long)(int64_t)a5);
	case 47: /* munmap_ex */
		if (a1 == 0)
			return -L_EINVAL;
		return lsys2(LNR_munmap, (long)a0, (long)a1);
	case 48: /* mprotect */
		return lsys3(LNR_mprotect, (long)a0, (long)a1, (long)a2);
	case 49: /* mincore */
		return lsys3(LNR_mincore, (long)a0, (long)a1, (long)a2);
	case 50: /* memfd_create */
		return lsys2(LNR_memfd_create, (long)a0, (long)(a1 & (L_MFD_CLOEXEC | L_MFD_ALLOW_SEALING)));
	case 51: /* nanosleep */
		return lsys2(LNR_nanosleep, (long)a0, (long)a1);
	case 52: /* sigprocmask */
		if (a0 > 2)
			return -L_EINVAL;
		return lsys4(LNR_rt_sigprocmask, (long)a0, (long)a1, (long)a2, 8);
	case 53: { /* sigaction_ex */
		struct k_sigaction sa;
		uint64_t old;
		int want_info = (a2 & 4) != 0;
		if (a0 == 0 || a0 >= 32 || a0 == 9)
			return -L_EINVAL;
		memset(&sa, 0, sizeof sa);
		sa.mask = a3;
		if (a2 & 0x10000000u) sa.flags |= L_SA_RESTART;
		if (a2 & 0x40000000u) sa.flags |= L_SA_NODEFER;
		if (a2 & 0x80000000u) sa.flags |= L_SA_RESETHAND;
#if defined(__x86_64__)
		sa.flags |= L_SA_RESTORER;
		sa.restorer = rt_sigreturn_tramp;
#endif
		if (want_info && a1 > 1) {
			sa.flags |= L_SA_SIGINFO;
			sa.u.sa_sigaction = rt_on_siginfo;
		} else {
			sa.u.sa_handler = a1 == 0 ? (void (*)(int))0 : a1 == 1 ? (void (*)(int))1 : rt_on_signal;
		}
		old = cbc_sig_fn[a0];
		cbc_sig_fn[a0] = a1;
		cbc_sig_is_info[a0] = (uint8_t)(want_info && a1 > 1);
		{
			int64_t r = lsys4(LNR_rt_sigaction, (long)a0, (long)&sa, 0, 8);
			if (r < 0) {
				cbc_sig_fn[a0] = old;
				return r;
			}
		}
		return (int64_t)old;
	}
	case 54: /* ioctl */
		return lsys3(LNR_ioctl, (long)a0, (long)a1, (long)a2);
	case 55: { /* portable Linux x86-64 __NR_* syscall passthrough */
		long hnr;
		switch (a0) {
		case 73: hnr = LNR_flock; break;
		case 91: hnr = LNR_fchmod; break;
		case 102: hnr = LNR_getuid; break;
		case 109: hnr = LNR_setpgid; break;
		case 186: hnr = LNR_gettid; break;
		case 202: hnr = LNR_futex; break;
		case 203: hnr = LNR_sched_setaffinity; break;
		case 319: hnr = LNR_memfd_create; break;
		default: return -L_ENOSYS;
		}
		return lsys5(hnr, (long)a1, (long)a2, (long)a3, (long)a4, (long)a5);
	}
	case 56: { /* pagesize */
		uint64_t pg = rt_auxval(6);
		return pg >= 4096 ? (int64_t)pg : 4096;
	}
	case 57: /* thread-create */
		return thread_create_run(a0, a1, (int)a2);
	case 58: { /* thread-join */
		uint64_t rv = 0;
		int64_t r = thread_join_run(a0, &rv);
		if (r == 0 && a1 != 0)
			memcpy((void *)(uintptr_t)a1, &rv, 8);
		return r;
	}
	case 59: /* thread-detach */
		return thread_detach_run(a0);
	case 60: /* thread-self */
		return (int64_t)thread_self_run();
	case 61: { /* futex-wait (addr, expected, timeout_ts, flags) */
		uint64_t tw[2];
		if (a2 != 0) {
			memcpy(tw, (const void *)(uintptr_t)a2, 16);
			if ((int64_t)tw[0] < 0 || tw[1] >= 1000000000ull)
				return -L_EINVAL;
		}
		if (a2 == 0 || a3 == 0)
			return lsys6(LNR_futex, (long)a0, L_FUTEX_WAIT_PRIV, (long)(uint32_t)a1, (long)a2, 0, 0);
		if (a3 == 1)
			return lsys6(LNR_futex, (long)a0, 9 | 128 | 256, (long)(uint32_t)a1, (long)a2, 0, 0xffffffffl);
		if (a3 == 2)
			return lsys6(LNR_futex, (long)a0, 9 | 128, (long)(uint32_t)a1, (long)a2, 0, 0xffffffffl);
		return -L_EINVAL;
	}
	case 62: /* futex-wake */
		return lsys6(LNR_futex, (long)a0, L_FUTEX_WAKE_PRIV, (long)(int)a1, 0, 0, 0);
	case 63: { /* getauxval */
		if (a0 == 6) {
			uint64_t pg = rt_auxval(6);
			return pg >= 4096 ? (int64_t)pg : 4096;
		}
		if (a0 == 16 || a0 == 26)
			return (int64_t)rt_auxval(a0);
		return 0;
	}
	case 64: /* socket */
		return lsys3(LNR_socket, (long)a0, (long)a1, (long)a2);
	case 65: /* bind */
		return lsys3(LNR_bind, (long)a0, (long)a1, (long)a2);
	case 66: /* listen */
		return lsys2(LNR_listen, (long)a0, (long)a1);
	case 67: /* accept */
		return lsys3(LNR_accept, (long)a0, (long)a1, (long)a2);
	case 68: /* connect */
		return lsys3(LNR_connect, (long)a0, (long)a1, (long)a2);
	case 69: /* sendto */
		return lsys6(LNR_sendto, (long)a0, (long)a1, (long)a2, (long)a3, (long)a4, (long)a5);
	case 70: /* recvfrom */
		return lsys6(LNR_recvfrom, (long)a0, (long)a1, (long)a2, (long)a3, (long)a4, (long)a5);
	case 71: /* sendmsg */
		return lsys3(LNR_sendmsg, (long)a0, (long)a1, (long)a2);
	case 72: /* recvmsg */
		return lsys3(LNR_recvmsg, (long)a0, (long)a1, (long)a2);
	case 73: /* setsockopt */
		return lsys5(LNR_setsockopt, (long)a0, (long)a1, (long)a2, (long)a3, (long)a4);
	case 74: /* getsockopt */
		return lsys5(LNR_getsockopt, (long)a0, (long)a1, (long)a2, (long)a3, (long)a4);
	case 75: /* shutdown */
		return lsys2(LNR_shutdown, (long)a0, (long)a1);
	case 76: /* getsockname */
		return lsys3(LNR_getsockname, (long)a0, (long)a1, (long)a2);
	case 77: /* getpeername */
		return lsys3(LNR_getpeername, (long)a0, (long)a1, (long)a2);
	case 78: /* socketpair */
		return lsys4(LNR_socketpair, (long)a0, (long)a1, (long)a2, (long)a3);
	case 79: { /* getaddrinfo (numeric IPv4/IPv6 + localhost + numeric port) */
		const char *np = a0 ? (const char *)(uintptr_t)a0 : NULL;
		const char *sp = a1 ? (const char *)(uintptr_t)a1 : NULL;
		int32_t hbuf[4] = {0, 0, 0, 0};
		uint32_t maxn = (uint32_t)a4;
		unsigned long port = 0;
		uint8_t ip4[4], ip6[16];
		int fam = 0, stype = 1, proto = 6;

		if (a2 != 0)
			memcpy(hbuf, (const void *)(uintptr_t)a2, 16);
		if (sp && *sp) {
			const char *p = sp;
			while (*p >= '0' && *p <= '9') {
				port = port * 10ul + (unsigned long)(*p++ - '0');
				if (port > 65535ul)
					return -8;
			}
			if (*p != '\0')
				return -8;
		}
		if (hbuf[2] != 0)
			stype = hbuf[2];
		proto = hbuf[3] ? hbuf[3] : (stype == 2 ? 17 : 6);
		if (np == NULL) {
			fam = hbuf[1] == 10 ? 10 : 2;
			memset(ip4, 0, 4);
			memset(ip6, 0, 16);
			if (!(hbuf[0] & 1)) { /* !AI_PASSIVE -> loopback */
				ip4[0] = 127; ip4[3] = 1;
				ip6[15] = 1;
			}
		} else if ((hbuf[1] == 0 || hbuf[1] == 2) &&
			   (rt_parse_ipv4(np, ip4) || rt_strcmp(np, "localhost") == 0)) {
			if (rt_strcmp(np, "localhost") == 0) {
				ip4[0] = 127; ip4[1] = 0; ip4[2] = 0; ip4[3] = 1;
			}
			fam = 2;
		} else if ((hbuf[1] == 0 || hbuf[1] == 10) &&
			   (rt_parse_ipv6(np, ip6) || rt_strcmp(np, "localhost") == 0)) {
			if (rt_strcmp(np, "localhost") == 0) {
				memset(ip6, 0, 16);
				ip6[15] = 1;
			}
			fam = 10;
		} else {
			return -2; /* EAI_NONAME */
		}
		if (maxn == 0)
			return 0;
		{
			uint8_t rec[152];
			int32_t flds[4] = {0, fam, stype, proto};
			uint32_t alen = fam == 2 ? 16u : 28u;
			memset(rec, 0, sizeof rec);
			memcpy(rec + 0, flds, 16);
			memcpy(rec + 16, &alen, 4);
			rec[24] = (uint8_t)fam;
			rec[25] = 0;
			rec[26] = (uint8_t)(port >> 8);
			rec[27] = (uint8_t)(port & 0xff);
			if (fam == 2)
				memcpy(rec + 28, ip4, 4);
			else
				memcpy(rec + 32, ip6, 16);
			memcpy((void *)(uintptr_t)a3, rec, sizeof rec);
			return 1;
		}
	}
	case 80: { /* cas128 (addr, exp_ptr, new_lo, new_hi) -> 1 swapped, 0 mismatch (S1 2b) */
		static uint32_t cas128_mu;
		uint64_t exp[2];
		volatile uint64_t *slot = (volatile uint64_t *)(uintptr_t)a0;
		int ok;
		if ((a0 & 15u) != 0)
			return -L_EINVAL;
		memcpy(exp, (const void *)(uintptr_t)a1, 16);
		rt_lock(&cas128_mu);
		ok = slot[0] == exp[0] && slot[1] == exp[1];
		if (ok) {
			slot[0] = a2;
			slot[1] = a3;
		} else {
			exp[0] = slot[0];
			exp[1] = slot[1];
		}
		rt_unlock(&cas128_mu);
		if (!ok)
			memcpy((void *)(uintptr_t)a1, exp, 16);
		return ok ? 1 : 0;
	}
	case 81: { /* wait-line (addr, ticks) -> 0 (S1 2b) */
		(void)a0;
		(void)a1;
#if defined(__x86_64__)
		__asm__ volatile("pause" ::: "memory");
#elif defined(__aarch64__)
		__asm__ volatile("yield" ::: "memory");
#endif
		return 0;
	}
	case 82: { /* rdtsc () -> 64-bit monotonic counter (S1 2b) */
#if defined(__x86_64__)
		uint32_t lo, hi;
		__asm__ volatile("rdtsc" : "=a"(lo), "=d"(hi));
		return (int64_t)(((uint64_t)hi << 32) | lo);
#elif defined(__aarch64__)
		uint64_t v;
		__asm__ volatile("mrs %0, cntvct_el0" : "=r"(v));
		return (int64_t)v;
#else
		uint64_t ts[2] = {0, 0};
		lsys2(LNR_clock_gettime, 1, (long)ts);
		return (int64_t)(ts[0] * 1000000000ull + ts[1]);
#endif
	}
	case 83: { /* setitimer / getitimer (which, new_ptr, old_ptr) (B10) */
		if (a0 > 2)
			return -L_EINVAL;
		if (a1 != 0) {
			int64_t w4[4];
			memcpy(w4, (const void *)(uintptr_t)a1, 32);
			if (w4[0] < 0 || w4[1] < 0 || w4[1] >= 1000000 || w4[2] < 0 || w4[3] < 0 || w4[3] >= 1000000)
				return -L_EINVAL;
			return lsys3(LNR_setitimer, (long)a0, (long)a1, (long)a2);
		}
		if (a2 != 0)
			return lsys2(LNR_getitimer, (long)a0, (long)a2);
		return -L_EFAULT;
	}
	}
	rt_err("cbc sys ");
	rt_err_u64(k);
	rt_err(": no such call (src/isa/cbc/sys.lisp: 1 to 83 reach the host, 0 ends the program in the bitcode): -ENOSYS\n");
	return -L_ENOSYS;
}

int64_t CTIL_N(host_cbc_hcall)(uint32_t k)
{
	rt_err("cbc hcall ");
	rt_err_u64(k);
	rt_err(": this machine calls no host function (an ahead-of-time object does): -ENOSYS\n");
	return -L_ENOSYS;
}

/* --native images can name these host functions directly. Reuse the CBC
 * runtime's fork snapshot and the same per-thread errno as __xcc_errno. */
static int native_result(int64_t result)
{
	if (result < 0) {
		*__xcc_errno() = (int)-result;
		return -1;
	}
	return (int)result;
}

int dup(int fd)
{
	return native_result(lsys1(LNR_dup, fd));
}

int fork(void)
{
	return native_result(CTIL_N(host_cbc_sys)(14, 0, 0, 0, 0, 0, 0));
}

int waitpid(int pid, int *status, int options)
{
	return native_result(lsys4(LNR_wait4, pid, (long)status, options, 0));
}

__attribute__((noreturn)) void _exit(int status)
{
	rt_exit_group(status);
}
