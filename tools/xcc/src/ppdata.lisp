;;;; ppdata.lisp - the built-in headers of xcc's preprocessor, and the declarations of every unit
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; pp.c's preludes[] and builtins_text, with their comments: a known system header (#include <name>) is
;;;; read as this text, once a unit; an unknown one gives nothing. The <stdint.h>, <stddef.h> and
;;;; <limits.h> texts are written with the macros the target defines (pp.lisp, TARGET-PREDEFINES), so one
;;;; text serves every target. The texts become one byte table at compile time (PRELUDE-...).
;;;;
;;;; <inttypes.h>: printf's conversions of <stdint.h>'s types (C11 7.8.1); no scanf in tools/xcc/libc, so
;;;; none of its. <errno.h>, <xcc/sys.h>: the bitcode's system calls (src/isa/cbc/sys.lisp), for xcc's C
;;;; library (tools/xcc/libc), a result or minus an errno. <math.h>: the quiet comparisons (C23 7.12.17),
;;;; each operand worked out once, lower.c's floating comparisons, which raise nothing. <setjmp.h>,
;;;; <signal.h>, <sys/stat.h> and the others of POSIX: x86-64 glibc's layouts and values, the sizes the
;;;; code may take and the calls it may make ([POSIX]). <stdarg.h>: xcc's convention (lower.c), the variable
;;;; arguments in an area of the caller's frame, each in a multiple of 8 bytes. <pthread.h>: the sizes are
;;;; x86-64 glibc's, for a program of --native; without --native, xcc's library
;;;; (tools/xcc/libc/pthread.c) has one thread. <sys/prctl.h>: prctl takes variable arguments; a call by
;;;; name passes its five words in registers, where the host's reads them, so it is declared with them.
;;;;
;;;; The declarations of every unit (*BUILTINS-TEXT*): GNU's builtins that C code calls without a header;
;;;; the type-generic overflow checks take any arguments; GCC's atomics, on the bitcode's (lower.c's
;;;; atomic_call), the type of a value the one the pointer points to (parse.c).

(in-package :xcc)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; (name text): the order is pp.c's, which the bits of a unit's known headers follow
  (defparameter *preludes*
      '(("stdint.h"
         "typedef __INT8_TYPE__ int8_t; typedef __UINT8_TYPE__ uint8_t; typedef __INT8_TYPE__ int_least8_t; typedef __UINT8_TYPE__ uint_least8_t; typedef __INT8_TYPE__ int_fast8_t; typedef __UINT8_TYPE__ uint_fast8_t; typedef __INT16_TYPE__ int16_t; typedef __UINT16_TYPE__ uint16_t; typedef __INT16_TYPE__ int_least16_t; typedef __UINT16_TYPE__ uint_least16_t; typedef __INTPTR_TYPE__ int_fast16_t; typedef __UINTPTR_TYPE__ uint_fast16_t; typedef __INT32_TYPE__ int32_t; typedef __UINT32_TYPE__ uint32_t; typedef __INT32_TYPE__ int_least32_t; typedef __UINT32_TYPE__ uint_least32_t; typedef __INTPTR_TYPE__ int_fast32_t; typedef __UINTPTR_TYPE__ uint_fast32_t; typedef __INT64_TYPE__ int64_t; typedef __UINT64_TYPE__ uint64_t; typedef __INT64_TYPE__ int_least64_t; typedef __UINT64_TYPE__ uint_least64_t; typedef __INT64_TYPE__ int_fast64_t; typedef __UINT64_TYPE__ uint_fast64_t; typedef __INTPTR_TYPE__ intptr_t; typedef __UINTPTR_TYPE__ uintptr_t; typedef __INT64_TYPE__ intmax_t; typedef __UINT64_TYPE__ uintmax_t;
#define INT8_MIN (-128)
#define INT8_MAX 127
#define UINT8_MAX 255
#define INT16_MIN (-32767-1)
#define INT16_MAX 32767
#define UINT16_MAX 65535
#define INT32_MIN (-INT32_MAX-1)
#define INT32_MAX __INT32_MAX__
#define UINT32_MAX __UINT32_MAX__
#define INT64_MIN (-INT64_MAX-1)
#define INT64_MAX __INT64_MAX__
#define UINT64_MAX __UINT64_MAX__
#define SIZE_MAX __SIZE_MAX__
#define INTPTR_MAX __INTPTR_MAX__
#define UINTPTR_MAX __UINTPTR_MAX__
#define INT8_C(x) x
#define INT16_C(x) x
#define INT32_C(x) __INT32_C(x)
#define INT64_C(x) __INT64_C(x)
#define UINT8_C(x) x
#define UINT16_C(x) x
#define UINT32_C(x) __UINT32_C(x)
#define UINT64_C(x) __UINT64_C(x)
")
        ("inttypes.h"
         "#include <stdint.h>
#define PRId8 \"d\"
#define PRIi8 \"i\"
#define PRIu8 \"u\"
#define PRIo8 \"o\"
#define PRIx8 \"x\"
#define PRIX8 \"X\"
#define PRId16 \"d\"
#define PRIi16 \"i\"
#define PRIu16 \"u\"
#define PRIo16 \"o\"
#define PRIx16 \"x\"
#define PRIX16 \"X\"
#define PRId32 __PRI32 \"d\"
#define PRIi32 __PRI32 \"i\"
#define PRIu32 __PRI32 \"u\"
#define PRIo32 __PRI32 \"o\"
#define PRIx32 __PRI32 \"x\"
#define PRIX32 __PRI32 \"X\"
#define PRId64 __PRI64 \"d\"
#define PRIi64 __PRI64 \"i\"
#define PRIu64 __PRI64 \"u\"
#define PRIo64 __PRI64 \"o\"
#define PRIx64 __PRI64 \"x\"
#define PRIX64 __PRI64 \"X\"
#define PRIdMAX PRId64
#define PRIiMAX PRIi64
#define PRIuMAX PRIu64
#define PRIoMAX PRIo64
#define PRIxMAX PRIx64
#define PRIXMAX PRIX64
#define PRIdPTR __PRIPTR \"d\"
#define PRIiPTR __PRIPTR \"i\"
#define PRIuPTR __PRIPTR \"u\"
#define PRIoPTR __PRIPTR \"o\"
#define PRIxPTR __PRIPTR \"x\"
#define PRIXPTR __PRIPTR \"X\"
")
        ("stddef.h"
         "typedef __SIZE_TYPE__ size_t; typedef __PTRDIFF_TYPE__ ptrdiff_t; typedef int wchar_t; typedef void *nullptr_t;
#define NULL ((void*)0)
#define offsetof(t, m) ((size_t)&((t*)0)->m)
")
        ("stdbool.h"
         "#define bool _Bool
#define true 1
#define false 0
#define __bool_true_false_are_defined 1
")
        ("limits.h"
         "#define CHAR_BIT 8
#define SCHAR_MIN (-128)
#define SCHAR_MAX 127
#define UCHAR_MAX 255
#define CHAR_MIN __CHAR_MIN__
#define CHAR_MAX __CHAR_MAX__
#define SHRT_MIN (-SHRT_MAX-1)
#define SHRT_MAX __SHRT_MAX__
#define USHRT_MAX __USHRT_MAX__
#define INT_MIN (-INT_MAX-1)
#define INT_MAX __INT_MAX__
#define UINT_MAX __UINT_MAX__
#define LONG_MIN (-LONG_MAX-1)
#define LONG_MAX __LONG_MAX__
#define ULONG_MAX __ULONG_MAX__
#define LLONG_MIN (-LLONG_MAX-1)
#define LLONG_MAX __LONG_LONG_MAX__
#define ULLONG_MAX __ULLONG_MAX__
#define PATH_MAX 4096
")
        ("string.h"
         "#include <stddef.h>
void *memcpy(void *restrict d, const void *restrict s, size_t n); void *memmove(void *d, const void *s, size_t n); void *memset(void *d, int c, size_t n); int memcmp(const void *a, const void *b, size_t n); size_t strlen(const char *s); int strcmp(const char *a, const char *b); char *strcpy(char *restrict d, const char *restrict s); void *memchr(const void *s, int c, size_t n); char *strchr(const char *s, int c); int strncmp(const char *a, const char *b, size_t n); char *strncpy(char *restrict d, const char *restrict s, size_t n); char *strcat(char *restrict d, const char *restrict s); char *strrchr(const char *s, int c); char *strncat(char *restrict d, const char *restrict s, size_t n); char *strstr(const char *h, const char *n); size_t strspn(const char *s, const char *a); size_t strcspn(const char *s, const char *r); char *strpbrk(const char *s, const char *a); char *strtok(char *restrict s, const char *restrict d); char *strtok_r(char *restrict s, const char *restrict d, char **restrict save); char *strerror(int e); int strcoll(const char *a, const char *b); char *strdup(const char *s); char *strndup(const char *s, size_t n); size_t strnlen(const char *s, size_t n); void *memmem(const void *h, size_t hn, const void *n, size_t nn); char *strcasestr(const char *h, const char *n);
")
        ("stdlib.h"
         "#include <stddef.h>
void *malloc(size_t n); void *calloc(size_t n, size_t m); void *realloc(void *p, size_t n); void free(void *p); void *alloca(size_t n); void abort(void); void exit(int s); void _Exit(int s); int atexit(void (*f)(void)); int abs(int x); long labs(long x); long long llabs(long long x); int rand(void); void srand(unsigned s); int atoi(const char *s); long atol(const char *s); long long atoll(const char *s); double atof(const char *s); long strtol(const char *restrict s, char **restrict e, int b); unsigned long strtoul(const char *restrict s, char **restrict e, int b); long long strtoll(const char *restrict s, char **restrict e, int b); unsigned long long strtoull(const char *restrict s, char **restrict e, int b); double strtod(const char *restrict s, char **restrict e); float strtof(const char *restrict s, char **restrict e); long double strtold(const char *restrict s, char **restrict e); void qsort(void *b, size_t n, size_t sz, int (*cmp)(const void *, const void *)); void *bsearch(const void *k, const void *b, size_t n, size_t sz, int (*cmp)(const void *, const void *)); char *getenv(const char *name); int setenv(const char *name, const char *v, int over); int unsetenv(const char *name); int system(const char *cmd); char *realpath(const char *restrict p, char *restrict r); char *mkdtemp(char *t); int mkstemp(char *t); int mkstemps(char *t, int suffixlen);
#define EXIT_SUCCESS 0
#define EXIT_FAILURE 1
#define RAND_MAX 2147483647
")
        ("ctype.h"
         "int isdigit(int c); int isalpha(int c); int isalnum(int c); int isspace(int c); int isupper(int c); int islower(int c); int isxdigit(int c); int isprint(int c); int ispunct(int c); int iscntrl(int c); int isgraph(int c); int isblank(int c); int toupper(int c); int tolower(int c);
")
        ("errno.h"
         "#ifdef __xspe_cc_native__
int *__xcc_errno(void);
#define errno (*__xcc_errno())
#else
extern int errno;
#endif
#define EDOM 33
#define ERANGE 34
#define EINVAL 22
#define ENOMEM 12
#define EINTR 4
#define EAGAIN 11
#define ENOENT 2
#define EEXIST 17
#define EPIPE 32
#define EACCES 13
#define EIO 5
#define EBADF 9
#define ENOTDIR 20
#define EISDIR 21
#define EMFILE 24
#define ENOSPC 28
#define ESPIPE 29
#define EROFS 30
#define ENAMETOOLONG 36
#define ENOSYS 38
#define EOVERFLOW 75
#define EFAULT 14
#define EPERM 1
#define ESRCH 3
#define E2BIG 7
#define ECHILD 10
#define EBUSY 16
#define ENFILE 23
#define ENOTEMPTY 39
#define EWOULDBLOCK 11
#define EINPROGRESS 115
#define EALREADY 114
#define ENOTSOCK 88
#define EDESTADDRREQ 89
#define EMSGSIZE 90
#define EPROTOTYPE 91
#define ENOPROTOOPT 92
#define EPROTONOSUPPORT 93
#define ESOCKTNOSUPPORT 94
#define EOPNOTSUPP 95
#define ENOTSUP 95
#define EPFNOSUPPORT 96
#define EAFNOSUPPORT 97
#define EADDRINUSE 98
#define EADDRNOTAVAIL 99
#define ENETDOWN 100
#define ENETUNREACH 101
#define ENETRESET 102
#define ECONNABORTED 103
#define ECONNRESET 104
#define ENOBUFS 105
#define EISCONN 106
#define ENOTCONN 107
#define ESHUTDOWN 108
#define ETOOMANYREFS 109
#define ETIMEDOUT 110
#define ECONNREFUSED 111
#define EHOSTDOWN 112
#define EHOSTUNREACH 113
#define ECANCELED 125
#define EOWNERDEAD 130
#define ETIME 62
#define ELOOP 40
#define EXDEV 18
#define ENODEV 19
#define ENXIO 6
#define ENOEXEC 8
#define ENOTTY 25
")
        ("stdio.h"
         "#include <stddef.h>
#include <stdarg.h>
#include <sys/types.h>
typedef struct __FILE FILE; typedef long fpos_t; extern FILE *stdin, *stdout, *stderr; int printf(const char *restrict f, ...); int fprintf(FILE *restrict o, const char *restrict f, ...); int puts(const char *s); int putchar(int c); int fputs(const char *restrict s, FILE *restrict o); int fputc(int c, FILE *o); int putc(int c, FILE *o); size_t fwrite(const void *restrict p, size_t s, size_t n, FILE *restrict o); int sprintf(char *restrict d, const char *restrict f, ...); int snprintf(char *restrict d, size_t n, const char *restrict f, ...); int vprintf(const char *restrict f, va_list a); int vfprintf(FILE *restrict o, const char *restrict f, va_list a); int vsprintf(char *restrict d, const char *restrict f, va_list a); int vsnprintf(char *restrict d, size_t n, const char *restrict f, va_list a); int scanf(const char *restrict f, ...); int fscanf(FILE *restrict i, const char *restrict f, ...); int sscanf(const char *restrict s, const char *restrict f, ...); FILE *fopen(const char *restrict p, const char *restrict m); FILE *freopen(const char *restrict p, const char *restrict m, FILE *restrict f); FILE *fdopen(int fd, const char *m); int fclose(FILE *f); int fflush(FILE *f); size_t fread(void *restrict p, size_t s, size_t n, FILE *restrict f); int fgetc(FILE *f); int getc(FILE *f); int getchar(void); int ungetc(int c, FILE *f); char *fgets(char *restrict s, int n, FILE *restrict f); int fseek(FILE *f, long o, int w); long ftell(FILE *f); int fseeko(FILE *f, off_t o, int w); off_t ftello(FILE *f); void rewind(FILE *f); int feof(FILE *f); int ferror(FILE *f); void clearerr(FILE *f); int fileno(FILE *f); void perror(const char *s); int setvbuf(FILE *restrict f, char *restrict b, int m, size_t n); FILE *tmpfile(void); int remove(const char *p); int rename(const char *a, const char *b); FILE *popen(const char *c, const char *m); int pclose(FILE *f); FILE *open_memstream(char **p, size_t *n); FILE *fmemopen(void *restrict b, size_t n, const char *restrict m);
#define EOF (-1)
#define BUFSIZ 8192
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2
#define SEEK_DATA 3
#define SEEK_HOLE 4
#define _IOFBF 0
#define _IOLBF 1
#define _IONBF 2
")
        ("math.h"
         "double sqrt(double x); float sqrtf(float x); long double sqrtl(long double x); double fabs(double x); float fabsf(float x); long double fabsl(long double x); double floor(double x); float floorf(float x); long double floorl(long double x); double ceil(double x); float ceilf(float x); long double ceill(long double x); double sin(double x); float sinf(float x); long double sinl(long double x); double cos(double x); float cosf(float x); long double cosl(long double x); double tan(double x); float tanf(float x); long double tanl(long double x); double asin(double x); float asinf(float x); long double asinl(long double x); double acos(double x); float acosf(float x); long double acosl(long double x); double atan(double x); float atanf(float x); long double atanl(long double x); double sinh(double x); float sinhf(float x); long double sinhl(long double x); double cosh(double x); float coshf(float x); long double coshl(long double x); double tanh(double x); float tanhf(float x); long double tanhl(long double x); double asinh(double x); float asinhf(float x); long double asinhl(long double x); double acosh(double x); float acoshf(float x); long double acoshl(long double x); double atanh(double x); float atanhf(float x); long double atanhl(long double x); double exp(double x); float expf(float x); long double expl(long double x); double exp2(double x); float exp2f(float x); long double exp2l(long double x); double expm1(double x); float expm1f(float x); long double expm1l(long double x); double log(double x); float logf(float x); long double logl(long double x); double log10(double x); float log10f(float x); long double log10l(long double x); double log2(double x); float log2f(float x); long double log2l(long double x); double log1p(double x); float log1pf(float x); long double log1pl(long double x); double logb(double x); float logbf(float x); long double logbl(long double x); double cbrt(double x); float cbrtf(float x); long double cbrtl(long double x); double round(double x); float roundf(float x); long double roundl(long double x); double trunc(double x); float truncf(float x); long double truncl(long double x); double rint(double x); float rintf(float x); long double rintl(long double x); double nearbyint(double x); float nearbyintf(float x); long double nearbyintl(long double x); double erf(double x); float erff(float x); long double erfl(long double x); double erfc(double x); float erfcf(float x); long double erfcl(long double x); double tgamma(double x); float tgammaf(float x); long double tgammal(long double x); double lgamma(double x); float lgammaf(float x); long double lgammal(long double x); double pow(double x, double y); float powf(float x, float y); long double powl(long double x, long double y); double fmin(double x, double y); float fminf(float x, float y); long double fminl(long double x, long double y); double fmax(double x, double y); float fmaxf(float x, float y); long double fmaxl(long double x, long double y); double fmod(double x, double y); float fmodf(float x, float y); long double fmodl(long double x, long double y); double atan2(double x, double y); float atan2f(float x, float y); long double atan2l(long double x, long double y); double hypot(double x, double y); float hypotf(float x, float y); long double hypotl(long double x, long double y); double copysign(double x, double y); float copysignf(float x, float y); long double copysignl(long double x, long double y); double nextafter(double x, double y); float nextafterf(float x, float y); long double nextafterl(long double x, long double y); double remainder(double x, double y); float remainderf(float x, float y); long double remainderl(long double x, long double y); double fdim(double x, double y); float fdimf(float x, float y); long double fdiml(long double x, long double y); double fma(double x, double y, double z); float fmaf(float x, float y, float z); long double fmal(long double x, long double y, long double z); double frexp(double x, int *e); float frexpf(float x, int *e); long double frexpl(long double x, int *e); double ldexp(double x, int e); float ldexpf(float x, int e); long double ldexpl(long double x, int e); double scalbn(double x, int e); float scalbnf(float x, int e); long double scalbnl(long double x, int e); double modf(double x, double *i); float modff(float x, float *i); long double modfl(long double x, long double *i); int ilogb(double x); int ilogbf(float x); int ilogbl(long double x); long lround(double x); long lroundf(float x); long lroundl(long double x); long long llround(double x); long long llroundf(float x); long long llroundl(long double x); long lrint(double x); long lrintf(float x); long lrintl(long double x); long long llrint(double x); long long llrintf(float x); long long llrintl(long double x); double nan(const char *t); float nanf(const char *t); long double nanl(const char *t); 
#define INFINITY (1e300 * 1e300)
#define NAN (0.0 / 0.0)
#define HUGE_VAL INFINITY
#define HUGE_VALF ((float)INFINITY)
#define M_E 2.7182818284590452354
#define M_LN2 0.69314718055994530942
#define M_LN10 2.30258509299404568402
#define M_PI 3.14159265358979323846
#define M_PI_2 1.57079632679489661923
#define M_SQRT2 1.41421356237309504880
#define isnan(x) ((x) != (x))
#define isinf(x) ((x) == INFINITY || (x) == -INFINITY)
#define isfinite(x) (!isnan(x) && !isinf(x))
#define signbit(x) __cf_signbit((double)(x))
int __cf_signbit(double x);
#define isgreater(x, y) __builtin_isgreater(x, y)
#define isgreaterequal(x, y) __builtin_isgreaterequal(x, y)
#define isless(x, y) __builtin_isless(x, y)
#define islessequal(x, y) __builtin_islessequal(x, y)
#define islessgreater(x, y) __builtin_islessgreater(x, y)
#define isunordered(x, y) __builtin_isunordered(x, y)
")
        ("assert.h"
         "#define assert(e) ((void)0)
#ifndef static_assert
#define static_assert _Static_assert
#endif
")
        ("immintrin.h"
         "typedef struct __cf_m128i { long __v[2]; } __m128i; typedef struct __cf_m256i { long __v[4]; } __m256i; typedef struct __cf_m512i { long __v[8]; } __m512i; typedef struct __cf_m128 { float __v[4]; } __m128; typedef struct __cf_m256 { float __v[8]; } __m256; typedef struct __cf_m512 { float __v[16]; } __m512; typedef struct __cf_m128d { double __v[2]; } __m128d; typedef struct __cf_m256d { double __v[4]; } __m256d; typedef struct __cf_m512d { double __v[8]; } __m512d; unsigned long long __rdtsc(void); void _mm_lfence(void); void _mm_pause(void);
")
        ("x86intrin.h"
         "#include <immintrin.h>
")
        ("emmintrin.h"
         "#include <immintrin.h>
")
        ("smmintrin.h"
         "#include <immintrin.h>
")
        ("nmmintrin.h"
         "#include <immintrin.h>
")
        ("tmmintrin.h"
         "#include <immintrin.h>
")
        ("xmmintrin.h"
         "#include <immintrin.h>
")
        ("float.h"
         "#define FLT_MAX 3.40282347e+38F
#define DBL_MAX 1.7976931348623157e+308
#define FLT_EPSILON 1.19209290e-7F
#define DBL_EPSILON 2.2204460492503131e-16
#define FLT_MIN 1.17549435e-38F
#define DBL_MIN 2.2250738585072014e-308
#define FLT_MANT_DIG 24
#define DBL_MANT_DIG 53
#define LDBL_MANT_DIG 64
#define FLT_DIG 6
#define DBL_DIG 15
#define LDBL_MAX 1.18973149535723176502e+4932L
#define LDBL_MIN 3.36210314311209350626e-4932L
#define LDBL_EPSILON 1.08420217248550443401e-19L
#define FLT_RADIX 2
#define FLT_EVAL_METHOD 0
")
        ("setjmp.h"
         "typedef long jmp_buf[25]; typedef long sigjmp_buf[25]; int setjmp(jmp_buf e); _Noreturn void longjmp(jmp_buf e, int v); int _setjmp(jmp_buf e); _Noreturn void _longjmp(jmp_buf e, int v); int sigsetjmp(sigjmp_buf e, int m); _Noreturn void siglongjmp(sigjmp_buf e, int v);
")
        ("xcc/sys.h"
         "long long __xcc_sys(int k, long long a0, long long a1, long long a2, long long a3, long long a4, long long a5);
#define XCC_SYS_EXIT 0
#define XCC_SYS_READ 1
#define XCC_SYS_WRITE 2
#define XCC_SYS_OPEN 3
#define XCC_SYS_CLOSE 4
#define XCC_SYS_SEEK 5
#define XCC_SYS_UNLINK 6
#define XCC_SYS_RENAME 7
#define XCC_SYS_CLOCK 8
#define XCC_SYS_GETPID 9
#define XCC_SYS_MAP 10
#define XCC_SYS_UNMAP 11
#define XCC_SYS_ARG 12
#define XCC_SYS_ENV 13
#define XCC_SYS_FORK 14
#define XCC_SYS_WAIT 15
#define XCC_SYS_PIPE 16
#define XCC_SYS_DUP 17
#define XCC_SYS_DUP2 18
#define XCC_SYS_KILL 19
#define XCC_SYS_GETPPID 20
#define XCC_SYS_POLL 21
#define XCC_SYS_SIGNAL 22
#define XCC_SYS_ALARM 23
#define XCC_SYS_PARENT_DEATH 24
#define XCC_SYS_CPUS 25
#define XCC_SYS_STAT 26
#define XCC_SYS_DIR 27
#define XCC_SYS_TOUCH 28
#define XCC_SYS_EXEC 29
#define XCC_SYS_UMASK 30
#define XCC_SYS_CHMOD 31
#define XCC_SYS_GETCWD 32
#define XCC_SYS_PREAD 33
#define XCC_SYS_PWRITE 34
#define XCC_SYS_FSTAT 35
#define XCC_SYS_LSTAT 36
#define XCC_SYS_FTRUNCATE 37
#define XCC_SYS_FCNTL 38
#define XCC_SYS_MKDIR 39
#define XCC_SYS_RMDIR 40
#define XCC_SYS_READLINK 41
#define XCC_SYS_ACCESS 42
#define XCC_SYS_PATHCONF 43
#define XCC_SYS_UTIMENSAT 44
#define XCC_SYS_FSYNC 45
#define XCC_SYS_MMAP_EX 46
#define XCC_SYS_MUNMAP_EX 47
#define XCC_SYS_MPROTECT 48
#define XCC_SYS_MINCORE 49
#define XCC_SYS_MEMFD_CREATE 50
#define XCC_SYS_NANOSLEEP 51
#define XCC_SYS_SIGPROCMASK 52
#define XCC_SYS_SIGACTION_EX 53
#define XCC_SYS_IOCTL 54
#define XCC_SYS_SYSCALL 55
#define XCC_SYS_PAGESIZE 56
#define XCC_SYS_THREAD_CREATE 57
#define XCC_SYS_THREAD_JOIN 58
#define XCC_SYS_THREAD_DETACH 59
#define XCC_SYS_THREAD_SELF 60
#define XCC_SYS_FUTEX_WAIT 61
#define XCC_SYS_FUTEX_WAKE 62
#define XCC_SYS_GETAUXVAL 63
#define XCC_SYS_SOCKET 64
#define XCC_SYS_BIND 65
#define XCC_SYS_LISTEN 66
#define XCC_SYS_ACCEPT 67
#define XCC_SYS_CONNECT 68
#define XCC_SYS_SENDTO 69
#define XCC_SYS_RECVFROM 70
#define XCC_SYS_SENDMSG 71
#define XCC_SYS_RECVMSG 72
#define XCC_SYS_SETSOCKOPT 73
#define XCC_SYS_GETSOCKOPT 74
#define XCC_SYS_SHUTDOWN 75
#define XCC_SYS_GETSOCKNAME 76
#define XCC_SYS_GETPEERNAME 77
#define XCC_SYS_SOCKETPAIR 78
#define XCC_SYS_GETADDRINFO 79
#define XCC_SYS_CAS128 80
#define XCC_SYS_WAIT_LINE 81
#define XCC_SYS_RDTSC 82
#define XCC_SYS_SETITIMER 83
")
        ("stdarg.h"
         "typedef char *va_list; char *__xcc_va_area(void);
#define __xcc_va_slot(t) ((sizeof(t) + 7) / 8 * 8)
#define va_start(a, ...) ((void)((a) = __xcc_va_area()))
#define va_arg(a, t) (*(t *)(((a) += __xcc_va_slot(t)) - __xcc_va_slot(t)))
#define va_end(a) ((void)(a))
#define va_copy(d, s) ((void)((d) = (s)))
")
        ("strings.h"
         "#include <stddef.h>
int strcasecmp(const char *a, const char *b); int strncasecmp(const char *a, const char *b, size_t n); int ffs(int i);
")
        ("sys/types.h"
         "#include <stddef.h>
typedef long ssize_t; typedef long off_t; typedef int pid_t; typedef unsigned mode_t; typedef unsigned uid_t; typedef unsigned gid_t; typedef long time_t; typedef long clock_t; typedef int clockid_t; typedef long suseconds_t; typedef unsigned long dev_t; typedef unsigned long ino_t; typedef unsigned long nlink_t; typedef long blksize_t; typedef long blkcnt_t;
")
        ("unistd.h"
         "#include <sys/types.h>
ssize_t read(int fd, void *b, size_t n); ssize_t write(int fd, const void *b, size_t n); ssize_t pread(int fd, void *b, size_t n, off_t o); ssize_t pwrite(int fd, const void *b, size_t n, off_t o); int close(int fd); off_t lseek(int fd, off_t o, int w); int ftruncate(int fd, off_t l); int truncate(const char *p, off_t l); int fsync(int fd); int fdatasync(int fd); int pipe(int fd[2]); int dup(int fd); int dup2(int a, int b); pid_t fork(void); int execv(const char *p, char *const a[]); int execvp(const char *f, char *const a[]); _Noreturn void _exit(int s); pid_t getpid(void); pid_t getppid(void); uid_t getuid(void); int pause(void); int setpgid(pid_t p, pid_t g); uid_t geteuid(void); gid_t getgid(void); gid_t getegid(void); int isatty(int fd); int access(const char *p, int m); int unlink(const char *p); int rmdir(const char *p); int chdir(const char *p); char *getcwd(char *b, size_t n); ssize_t readlink(const char *restrict p, char *restrict b, size_t n); unsigned sleep(unsigned s); int usleep(unsigned u); long sysconf(int n); long pathconf(const char *p, int n); long fpathconf(int fd, int n); long syscall(long n, ...); unsigned alarm(unsigned s);
#define _SC_PAGESIZE 30
#define _SC_PAGE_SIZE 30
#define _SC_NPROCESSORS_ONLN 84
#define _PC_NAME_MAX 3
#define _PC_PATH_MAX 4
#define STDIN_FILENO 0
#define STDOUT_FILENO 1
#define STDERR_FILENO 2
#define F_OK 0
#define X_OK 1
#define W_OK 2
#define R_OK 4
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2
#define SEEK_DATA 3
#define SEEK_HOLE 4
")
        ("time.h"
         "#include <sys/types.h>
struct timespec { time_t tv_sec; long tv_nsec; }; struct tm { int tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year, tm_wday, tm_yday, tm_isdst; long tm_gmtoff; const char *tm_zone; }; clock_t clock(void); time_t time(time_t *t); int clock_gettime(clockid_t c, struct timespec *t); double difftime(time_t a, time_t b); int nanosleep(const struct timespec *r, struct timespec *rem); struct tm *localtime(const time_t *t); struct tm *gmtime(const time_t *t); size_t strftime(char *restrict s, size_t n, const char *restrict f, const struct tm *restrict t);
#define CLOCKS_PER_SEC 1000000L
#define CLOCK_REALTIME 0
#define CLOCK_MONOTONIC 1
#define CLOCK_PROCESS_CPUTIME_ID 2
#define CLOCK_THREAD_CPUTIME_ID 3
")
        ("signal.h"
         "#include <sys/types.h>
typedef int sig_atomic_t; typedef void (*sighandler_t)(int); sighandler_t signal(int s, sighandler_t h); int raise(int s); int kill(pid_t p, int s);
#define SIG_DFL ((sighandler_t)0)
#define SIG_IGN ((sighandler_t)1)
#define SIG_ERR ((sighandler_t)-1)
#define SIGHUP 1
#define SIGINT 2
#define SIGQUIT 3
#define SIGILL 4
#define SIGTRAP 5
#define SIGABRT 6
#define SIGBUS 7
#define SIGFPE 8
#define SIGKILL 9
#define SIGUSR1 10
#define SIGSEGV 11
#define SIGUSR2 12
#define SIGPIPE 13
#define SIGALRM 14
#define SIGTERM 15
#define SIGCHLD 17
#define SIGXCPU 24
#define SIGXFSZ 25
#define SIGVTALRM 26
#define SIGPROF 27
union sigval { int sival_int; void *sival_ptr; };
#ifdef __mips__
typedef struct { int si_signo, si_code, si_errno; union { int __pad[128 / sizeof(int) - (sizeof(void *) == 8 ? 4 : 3)]; void *__addr; struct { int __pid; unsigned int __uid; union { int __status; union sigval __value; } __u; } __who; } __f; } siginfo_t;
#else
typedef struct { int si_signo, si_errno, si_code; union { int __pad[128 / sizeof(int) - (sizeof(void *) == 8 ? 4 : 3)]; void *__addr; struct { int __pid; unsigned int __uid; union { int __status; union sigval __value; } __u; } __who; } __f; } siginfo_t;
#endif
#define si_addr __f.__addr
#define si_pid __f.__who.__pid
#define si_uid __f.__who.__uid
#define si_status __f.__who.__u.__status
#define si_value __f.__who.__u.__value
typedef struct { unsigned long __val[16]; } sigset_t; struct sigaction { union { sighandler_t sa_handler; void (*sa_sigaction)(int, siginfo_t *, void *); } __sa_handler; sigset_t sa_mask; int sa_flags; void (*sa_restorer)(void); }; int sigaction(int s, const struct sigaction *restrict a, struct sigaction *restrict o); int sigemptyset(sigset_t *m); int sigfillset(sigset_t *m); int sigaddset(sigset_t *m, int s); int sigdelset(sigset_t *m, int s); int sigismember(const sigset_t *m, int s);
#define SA_SIGINFO 4
#define SA_ONSTACK 0x08000000
#define SA_RESTART 0x10000000
#define SA_NODEFER 0x40000000
#define SA_RESETHAND 0x80000000
#define sa_handler __sa_handler.sa_handler
#define sa_sigaction __sa_handler.sa_sigaction
")
        ("sys/time.h"
         "#include <sys/types.h>
struct timeval { time_t tv_sec; suseconds_t tv_usec; }; struct itimerval { struct timeval it_interval, it_value; }; int getitimer(int w, struct itimerval *v); int setitimer(int w, const struct itimerval *restrict v, struct itimerval *restrict o);
#define ITIMER_REAL 0
#define ITIMER_VIRTUAL 1
#define ITIMER_PROF 2
")
        ("pthread.h"
         "#include <time.h>
typedef unsigned long pthread_t; typedef union { char __size[56]; long __align; } pthread_attr_t; typedef union { char __size[40]; long __align; } pthread_mutex_t; typedef union { char __size[48]; long long __align; } pthread_cond_t; typedef union { char __size[4]; int __align; } pthread_mutexattr_t; typedef union { char __size[4]; int __align; } pthread_condattr_t; typedef int pthread_once_t; typedef unsigned pthread_key_t; int pthread_create(pthread_t *restrict t, const pthread_attr_t *restrict a, void *(*f)(void *), void *restrict arg); int pthread_join(pthread_t t, void **r); int pthread_detach(pthread_t t); pthread_t pthread_self(void); int pthread_equal(pthread_t a, pthread_t b); int pthread_attr_init(pthread_attr_t *a); int pthread_attr_destroy(pthread_attr_t *a); int pthread_attr_setdetachstate(pthread_attr_t *a, int s); int pthread_attr_setstacksize(pthread_attr_t *a, size_t n); int pthread_mutex_init(pthread_mutex_t *restrict m, const pthread_mutexattr_t *restrict a); int pthread_mutex_destroy(pthread_mutex_t *m); int pthread_mutex_lock(pthread_mutex_t *m); int pthread_mutex_trylock(pthread_mutex_t *m); int pthread_mutex_unlock(pthread_mutex_t *m); int pthread_mutexattr_init(pthread_mutexattr_t *a); int pthread_mutexattr_destroy(pthread_mutexattr_t *a); int pthread_mutexattr_settype(pthread_mutexattr_t *a, int t); int pthread_cond_init(pthread_cond_t *restrict c, const pthread_condattr_t *restrict a); int pthread_cond_destroy(pthread_cond_t *c); int pthread_cond_wait(pthread_cond_t *restrict c, pthread_mutex_t *restrict m); int pthread_cond_timedwait(pthread_cond_t *restrict c, pthread_mutex_t *restrict m, const struct timespec *restrict t); int pthread_cond_signal(pthread_cond_t *c); int pthread_cond_broadcast(pthread_cond_t *c); int pthread_condattr_init(pthread_condattr_t *a); int pthread_condattr_destroy(pthread_condattr_t *a); int pthread_condattr_setclock(pthread_condattr_t *a, clockid_t c); int pthread_condattr_getclock(const pthread_condattr_t *restrict a, clockid_t *restrict c); int pthread_once(pthread_once_t *o, void (*f)(void)); int pthread_atfork(void (*prepare)(void), void (*parent)(void), void (*child)(void)); int pthread_key_create(pthread_key_t *k, void (*dtor)(void *)); int pthread_key_delete(pthread_key_t k); void *pthread_getspecific(pthread_key_t k); int pthread_setspecific(pthread_key_t k, const void *v);
#define PTHREAD_MUTEX_INITIALIZER {{0}}
#define PTHREAD_COND_INITIALIZER {{0}}
#define PTHREAD_ONCE_INIT 0
#define PTHREAD_CREATE_JOINABLE 0
#define PTHREAD_CREATE_DETACHED 1
")
        ("fcntl.h"
         "#include <sys/types.h>
int open(const char *p, int f, ...); int openat(int dfd, const char *p, int f, ...); int fcntl(int fd, int c, ...);
#define O_RDONLY 0
#define O_WRONLY 1
#define O_RDWR 2
#define O_ACCMODE 3
#define O_CREAT 0100
#define O_EXCL 0200
#define O_TRUNC 01000
#define O_APPEND 02000
#define O_NONBLOCK 04000
#define O_CLOEXEC 02000000
#define F_DUPFD 0
#define F_GETFD 1
#define F_SETFD 2
#define F_GETFL 3
#define F_SETFL 4
#define F_DUPFD_CLOEXEC 1030
#define FD_CLOEXEC 1
#define F_ADD_SEALS 1033
#define F_GET_SEALS 1034
#define F_SEAL_SEAL 1
#define F_SEAL_SHRINK 2
#define F_SEAL_GROW 4
#define F_SEAL_WRITE 8
#define AT_FDCWD (-100)
#define AT_SYMLINK_NOFOLLOW 0x100
#define AT_REMOVEDIR 0x200
#ifndef UTIME_NOW
#define UTIME_NOW 0x3fffffff
#define UTIME_OMIT 0x3ffffffe
#endif
")
        ("sys/stat.h"
         "#include <time.h>
struct stat { dev_t st_dev; ino_t st_ino; nlink_t st_nlink; mode_t st_mode; uid_t st_uid; gid_t st_gid; int __pad0; dev_t st_rdev; off_t st_size; blksize_t st_blksize; blkcnt_t st_blocks; struct timespec st_atim, st_mtim, st_ctim; long __unused[3]; }; int stat(const char *restrict p, struct stat *restrict b); int lstat(const char *restrict p, struct stat *restrict b); int fstat(int fd, struct stat *b); int fstatat(int dfd, const char *restrict p, struct stat *restrict b, int f); int mkdir(const char *p, mode_t m); mode_t umask(mode_t m); int chmod(const char *p, mode_t m); int fchmod(int fd, mode_t m); int futimens(int fd, const struct timespec t[2]); int utimensat(int dfd, const char *p, const struct timespec t[2], int f);
#define st_atime st_atim.tv_sec
#define st_mtime st_mtim.tv_sec
#define st_ctime st_ctim.tv_sec
#define S_IFMT 0170000
#define S_IFIFO 0010000
#define S_IFCHR 0020000
#define S_IFDIR 0040000
#define S_IFBLK 0060000
#define S_IFREG 0100000
#define S_IFLNK 0120000
#define S_IFSOCK 0140000
#define S_ISFIFO(m) (((m) & S_IFMT) == S_IFIFO)
#define S_ISCHR(m) (((m) & S_IFMT) == S_IFCHR)
#define S_ISDIR(m) (((m) & S_IFMT) == S_IFDIR)
#define S_ISBLK(m) (((m) & S_IFMT) == S_IFBLK)
#define S_ISREG(m) (((m) & S_IFMT) == S_IFREG)
#define S_ISLNK(m) (((m) & S_IFMT) == S_IFLNK)
#define S_ISSOCK(m) (((m) & S_IFMT) == S_IFSOCK)
#define S_IRWXU 0700
#define S_IRUSR 0400
#define S_IWUSR 0200
#define S_IXUSR 0100
#define S_IRWXG 0070
#define S_IRGRP 0040
#define S_IWGRP 0020
#define S_IXGRP 0010
#define S_IRWXO 0007
#define S_IROTH 0004
#define S_IWOTH 0002
#define S_IXOTH 0001
#ifndef UTIME_NOW
#define UTIME_NOW 0x3fffffff
#define UTIME_OMIT 0x3ffffffe
#endif
")
        ("dirent.h"
         "#include <sys/types.h>
typedef struct __dirstream DIR; struct dirent { ino_t d_ino; off_t d_off; unsigned short d_reclen; unsigned char d_type; char d_name[256]; }; DIR *opendir(const char *p); struct dirent *readdir(DIR *d); int closedir(DIR *d);
#define DT_UNKNOWN 0
#define DT_FIFO 1
#define DT_CHR 2
#define DT_DIR 4
#define DT_BLK 6
#define DT_REG 8
#define DT_LNK 10
#define DT_SOCK 12
#define DT_WHT 14
")
        ("sys/prctl.h"
         "int prctl(int o, unsigned long a, unsigned long b, unsigned long c, unsigned long d);
#define PR_SET_PDEATHSIG 1
#define PR_SET_NAME 15
#define PR_GET_NAME 16
#define PR_SET_TIMERSLACK 29
#define PR_GET_TIMERSLACK 30
#define PR_SVE_GET_VL 51
#define PR_SVE_VL_LEN_MASK 0xffff
#define PR_GET_TAGGED_ADDR_CTRL 56
")
        ("sys/wait.h"
         "#include <sys/types.h>
pid_t wait(int *s); pid_t waitpid(pid_t p, int *s, int o);
#define WNOHANG 1
#define WEXITSTATUS(s) (((s) & 0xff00) >> 8)
#define WTERMSIG(s) ((s) & 0x7f)
#define WIFEXITED(s) (WTERMSIG(s) == 0)
#define WIFSIGNALED(s) (((signed char)(((s) & 0x7f) + 1) >> 1) > 0)
")
        ("sys/mman.h"
         "#include <sys/types.h>
void *mmap(void *a, size_t n, int p, int f, int fd, off_t o); int munmap(void *a, size_t n); int mprotect(void *a, size_t n, int p); int mincore(void *a, size_t n, unsigned char *v); int memfd_create(const char *name, unsigned int flags); int madvise(void *a, size_t n, int adv); int msync(void *a, size_t n, int f); int mlock(const void *a, size_t n); int munlock(const void *a, size_t n);
#define PROT_NONE 0
#define PROT_READ 1
#define PROT_WRITE 2
#define PROT_EXEC 4
#define MAP_SHARED 1
#define MAP_PRIVATE 2
#define MAP_FIXED 0x10
#define MAP_ANONYMOUS 0x20
#define MAP_ANON MAP_ANONYMOUS
#define MAP_NORESERVE 0x4000
#define MAP_FIXED_NOREPLACE 0x100000
#define MAP_FAILED ((void *)-1)
#define MFD_CLOEXEC 0x1
#define MFD_ALLOW_SEALING 0x2
#define MADV_NORMAL 0
#define MADV_RANDOM 1
#define MADV_SEQUENTIAL 2
#define MADV_WILLNEED 3
#define MADV_DONTNEED 4
")
        ("sys/resource.h"
         "#include <sys/types.h>
typedef unsigned long rlim_t; struct rlimit { rlim_t rlim_cur, rlim_max; }; int getrlimit(int r, struct rlimit *l); int setrlimit(int r, const struct rlimit *l);
#define RLIMIT_CPU 0
#define RLIMIT_FSIZE 1
#define RLIMIT_DATA 2
#define RLIMIT_STACK 3
#define RLIMIT_CORE 4
#define RLIMIT_AS 9
#define RLIM_INFINITY (~0UL)
")
        ("poll.h"
         "struct pollfd { int fd; short events, revents; }; typedef unsigned long nfds_t; int poll(struct pollfd *f, nfds_t n, int t);
#define POLLIN 1
#define POLLPRI 2
#define POLLOUT 4
#define POLLERR 8
#define POLLHUP 16
#define POLLNVAL 32
")
        ("dlfcn.h"
         "void *dlopen(const char *f, int m); void *dlsym(void *restrict h, const char *restrict s); int dlclose(void *h); char *dlerror(void);
#define RTLD_LAZY 1
#define RTLD_NOW 2
#define RTLD_GLOBAL 0x100
#define RTLD_NEXT ((void *)-1L)
#define RTLD_DEFAULT ((void *)0)
")
        ("sys/sysctl.h"
         "#include <stddef.h>
")
        ("complex.h"
         "#define complex _Complex
#define _Complex_I ((double _Complex)1.0)
#define I _Complex_I
double creal(double _Complex z); double cimag(double _Complex z); double cabs(double _Complex z); double carg(double _Complex z); double _Complex conj(double _Complex z); double _Complex cexp(double _Complex z); double _Complex clog(double _Complex z); double _Complex cpow(double _Complex a, double _Complex b); double _Complex csqrt(double _Complex z); double _Complex csin(double _Complex z); double _Complex ccos(double _Complex z); double _Complex ctan(double _Complex z); double _Complex csinh(double _Complex z); double _Complex ccosh(double _Complex z); double _Complex ctanh(double _Complex z); double _Complex casin(double _Complex z); double _Complex cacos(double _Complex z); double _Complex catan(double _Complex z); float crealf(float _Complex z); float cimagf(float _Complex z); float cabsf(float _Complex z); float _Complex conjf(float _Complex z);
")
        ("ftw.h"
         "#include <sys/stat.h>
struct FTW { int base; int level; }; int ftw(const char *p, int (*fn)(const char *, const struct stat *, int), int n); int nftw(const char *p, int (*fn)(const char *, const struct stat *, int, struct FTW *), int n, int f);
#define FTW_F 0
#define FTW_D 1
#define FTW_DNR 2
#define FTW_NS 3
#define FTW_SL 4
#define FTW_DP 5
#define FTW_SLN 6
#define FTW_PHYS 1
#define FTW_MOUNT 2
#define FTW_CHDIR 4
#define FTW_DEPTH 8
")
        ("sched.h"
         "#include <sys/types.h>
typedef struct { unsigned long __bits[16]; } cpu_set_t; int sched_yield(void); int sched_setaffinity(pid_t pid, size_t cpusetsize, const cpu_set_t *mask); int sched_getaffinity(pid_t pid, size_t cpusetsize, cpu_set_t *mask);
#define CPU_SETSIZE 1024
#define CPU_ZERO(s) do { size_t __i; for (__i = 0; __i < 16; __i++) (s)->__bits[__i] = 0; } while (0)
#define CPU_SET(c, s) ((s)->__bits[(size_t)(c) / (8 * sizeof(unsigned long))] |= 1UL << ((size_t)(c) % (8 * sizeof(unsigned long))))
#define CPU_CLR(c, s) ((s)->__bits[(size_t)(c) / (8 * sizeof(unsigned long))] &= ~(1UL << ((size_t)(c) % (8 * sizeof(unsigned long)))))
#define CPU_ISSET(c, s) (((s)->__bits[(size_t)(c) / (8 * sizeof(unsigned long))] >> ((size_t)(c) % (8 * sizeof(unsigned long)))) & 1UL)
")
        ("sys/file.h"
         "#define LOCK_SH 1
#define LOCK_EX 2
#define LOCK_NB 4
#define LOCK_UN 8
int flock(int fd, int op);
")
        ("sys/ioctl.h"
         "int ioctl(int fd, unsigned long req, ...);
#define FIONREAD 0x541b
#define FIONBIO 0x5421
#define _IOC_NRBITS 8
#define _IOC_TYPEBITS 8
#define _IOC_SIZEBITS 14
#define _IOC_DIRBITS 2
#define _IOC_NRMASK ((1 << _IOC_NRBITS) - 1)
#define _IOC_TYPEMASK ((1 << _IOC_TYPEBITS) - 1)
#define _IOC_SIZEMASK ((1 << _IOC_SIZEBITS) - 1)
#define _IOC_DIRMASK ((1 << _IOC_DIRBITS) - 1)
#define _IOC_NRSHIFT 0
#define _IOC_TYPESHIFT 8
#define _IOC_SIZESHIFT 16
#define _IOC_DIRSHIFT 30
#define _IOC_NONE 0U
#define _IOC_WRITE 1U
#define _IOC_READ 2U
#define _IOC(dir, type, nr, size) (((dir) << _IOC_DIRSHIFT) | ((type) << _IOC_TYPESHIFT) | ((nr) << _IOC_NRSHIFT) | ((size) << _IOC_SIZESHIFT))
#define _IOC_TYPECHECK(t) (sizeof(t))
#define _IO(type, nr) _IOC(_IOC_NONE, (type), (nr), 0)
#define _IOR(type, nr, argtype) _IOC(_IOC_READ, (type), (nr), _IOC_TYPECHECK(argtype))
#define _IOW(type, nr, argtype) _IOC(_IOC_WRITE, (type), (nr), _IOC_TYPECHECK(argtype))
#define _IOWR(type, nr, argtype) _IOC(_IOC_READ | _IOC_WRITE, (type), (nr), _IOC_TYPECHECK(argtype))
#define _IOC_DIR(nr) (((nr) >> _IOC_DIRSHIFT) & _IOC_DIRMASK)
#define _IOC_TYPE(nr) (((nr) >> _IOC_TYPESHIFT) & _IOC_TYPEMASK)
#define _IOC_NR(nr) (((nr) >> _IOC_NRSHIFT) & _IOC_NRMASK)
#define _IOC_SIZE(nr) (((nr) >> _IOC_SIZESHIFT) & _IOC_SIZEMASK)
")
        ("sys/select.h"
         "#include <sys/time.h>
#include <signal.h>
typedef struct { unsigned long fds_bits[16]; } fd_set; int select(int nfds, fd_set *restrict r, fd_set *restrict w, fd_set *restrict e, struct timeval *restrict tv); int pselect(int nfds, fd_set *restrict r, fd_set *restrict w, fd_set *restrict e, const struct timespec *restrict ts, const sigset_t *restrict sm);
#define FD_SETSIZE 1024
#define FD_ZERO(s) do { unsigned __i; for (__i = 0; __i < 16; __i++) (s)->fds_bits[__i] = 0; } while (0)
#define FD_SET(d, s) ((s)->fds_bits[(unsigned)(d) / (8 * sizeof(unsigned long))] |= 1UL << ((unsigned)(d) % (8 * sizeof(unsigned long))))
#define FD_CLR(d, s) ((s)->fds_bits[(unsigned)(d) / (8 * sizeof(unsigned long))] &= ~(1UL << ((unsigned)(d) % (8 * sizeof(unsigned long)))))
#define FD_ISSET(d, s) (((s)->fds_bits[(unsigned)(d) / (8 * sizeof(unsigned long))] >> ((unsigned)(d) % (8 * sizeof(unsigned long)))) & 1UL)
")
        ("sys/syscall.h"
         "#define __NR_flock 73
#define __NR_fchmod 91
#define __NR_getuid 102
#define __NR_setpgid 109
#define __NR_gettid 186
#define __NR_futex 202
#define __NR_sched_setaffinity 203
#define __NR_memfd_create 319
#define SYS_flock __NR_flock
#define SYS_fchmod __NR_fchmod
#define SYS_getuid __NR_getuid
#define SYS_setpgid __NR_setpgid
#define SYS_gettid __NR_gettid
#define SYS_futex __NR_futex
#define SYS_sched_setaffinity __NR_sched_setaffinity
#define SYS_memfd_create __NR_memfd_create
")
        ("sys/socket.h"
         "#include <sys/types.h>
#include <stdint.h>
typedef unsigned int socklen_t; typedef unsigned short sa_family_t; struct sockaddr { sa_family_t sa_family; char sa_data[14]; }; struct sockaddr_storage { sa_family_t ss_family; char __ss_padding[118]; unsigned long __ss_align; }; struct iovec { void *iov_base; size_t iov_len; }; struct msghdr { void *msg_name; socklen_t msg_namelen; struct iovec *msg_iov; size_t msg_iovlen; void *msg_control; size_t msg_controllen; int msg_flags; }; struct linger { int l_onoff; int l_linger; }; int socket(int d, int t, int p); int bind(int fd, const struct sockaddr *a, socklen_t n); int listen(int fd, int b); int accept(int fd, struct sockaddr *restrict a, socklen_t *restrict n); int connect(int fd, const struct sockaddr *a, socklen_t n); ssize_t send(int fd, const void *b, size_t n, int f); ssize_t recv(int fd, void *b, size_t n, int f); ssize_t sendto(int fd, const void *b, size_t n, int f, const struct sockaddr *a, socklen_t al); ssize_t recvfrom(int fd, void *restrict b, size_t n, int f, struct sockaddr *restrict a, socklen_t *restrict al); ssize_t sendmsg(int fd, const struct msghdr *m, int f); ssize_t recvmsg(int fd, struct msghdr *m, int f); int shutdown(int fd, int how); int setsockopt(int fd, int lvl, int opt, const void *v, socklen_t n); int getsockopt(int fd, int lvl, int opt, void *restrict v, socklen_t *restrict n); int getsockname(int fd, struct sockaddr *restrict a, socklen_t *restrict n); int getpeername(int fd, struct sockaddr *restrict a, socklen_t *restrict n); int socketpair(int d, int t, int p, int sv[2]);
#define AF_UNSPEC 0
#define AF_UNIX 1
#define AF_LOCAL 1
#define AF_INET 2
#define AF_INET6 10
#define PF_UNSPEC AF_UNSPEC
#define PF_UNIX AF_UNIX
#define PF_LOCAL AF_LOCAL
#define PF_INET AF_INET
#define PF_INET6 AF_INET6
#define SOCK_STREAM 1
#define SOCK_DGRAM 2
#define SOCK_RAW 3
#define SOCK_NONBLOCK 0x800
#define SOCK_CLOEXEC 0x80000
#define SOL_SOCKET 1
#define SO_DEBUG 1
#define SO_REUSEADDR 2
#define SO_TYPE 3
#define SO_ERROR 4
#define SO_DONTROUTE 5
#define SO_BROADCAST 6
#define SO_SNDBUF 7
#define SO_RCVBUF 8
#define SO_KEEPALIVE 9
#define SO_OOBINLINE 10
#define SO_LINGER 13
#define SO_REUSEPORT 15
#define SO_RCVLOWAT 18
#define SO_SNDLOWAT 19
#define SO_RCVTIMEO 20
#define SO_SNDTIMEO 21
#define MSG_OOB 0x1
#define MSG_PEEK 0x2
#define MSG_DONTROUTE 0x4
#define MSG_DONTWAIT 0x40
#define MSG_WAITALL 0x100
#define MSG_NOSIGNAL 0x4000
#define SHUT_RD 0
#define SHUT_WR 1
#define SHUT_RDWR 2
")
        ("netinet/in.h"
         "#include <sys/socket.h>
typedef uint16_t in_port_t; typedef uint32_t in_addr_t; struct in_addr { in_addr_t s_addr; }; struct sockaddr_in { sa_family_t sin_family; in_port_t sin_port; struct in_addr sin_addr; unsigned char sin_zero[8]; }; struct in6_addr { union { uint8_t __u6_addr8[16]; uint16_t __u6_addr16[8]; uint32_t __u6_addr32[4]; } __in6_u; }; struct sockaddr_in6 { sa_family_t sin6_family; in_port_t sin6_port; uint32_t sin6_flowinfo; struct in6_addr sin6_addr; uint32_t sin6_scope_id; }; struct ip_mreq { struct in_addr imr_multiaddr; struct in_addr imr_interface; }; uint32_t htonl(uint32_t x); uint16_t htons(uint16_t x); uint32_t ntohl(uint32_t x); uint16_t ntohs(uint16_t x);
#define s6_addr __in6_u.__u6_addr8
#define IPPROTO_IP 0
#define IPPROTO_ICMP 1
#define IPPROTO_TCP 6
#define IPPROTO_UDP 17
#define IPPROTO_IPV6 41
#define IPPROTO_ICMPV6 58
#define IPPROTO_RAW 255
#define IP_TOS 1
#define IP_TTL 2
#define IP_MULTICAST_IF 32
#define IP_MULTICAST_TTL 33
#define IP_MULTICAST_LOOP 34
#define IP_ADD_MEMBERSHIP 35
#define IP_DROP_MEMBERSHIP 36
#define IPV6_UNICAST_HOPS 16
#define IPV6_MULTICAST_HOPS 18
#define IPV6_MULTICAST_LOOP 19
#define IPV6_V6ONLY 26
#define INADDR_ANY 0U
#define INADDR_BROADCAST 0xffffffffU
#define INADDR_LOOPBACK 0x7f000001U
#define INADDR_NONE 0xffffffffU
#define INET_ADDRSTRLEN 16
#define INET6_ADDRSTRLEN 46
")
        ("netinet/tcp.h"
         "#define TCP_NODELAY 1
")
        ("arpa/inet.h"
         "#include <netinet/in.h>
in_addr_t inet_addr(const char *cp); char *inet_ntoa(struct in_addr in); int inet_pton(int af, const char *restrict src, void *restrict dst); const char *inet_ntop(int af, const void *restrict src, char *restrict dst, socklen_t size);
")
        ("netdb.h"
         "#include <netinet/in.h>
struct addrinfo { int ai_flags; int ai_family; int ai_socktype; int ai_protocol; socklen_t ai_addrlen; struct sockaddr *ai_addr; char *ai_canonname; struct addrinfo *ai_next; }; int getaddrinfo(const char *restrict node, const char *restrict service, const struct addrinfo *restrict hints, struct addrinfo **restrict res); void freeaddrinfo(struct addrinfo *res); const char *gai_strerror(int errcode); int getnameinfo(const struct sockaddr *restrict addr, socklen_t addrlen, char *restrict host, socklen_t hostlen, char *restrict serv, socklen_t servlen, int flags);
#define EAI_BADFLAGS (-1)
#define EAI_NONAME (-2)
#define EAI_AGAIN (-3)
#define EAI_FAIL (-4)
#define EAI_NODATA (-5)
#define EAI_FAMILY (-6)
#define EAI_SOCKTYPE (-7)
#define EAI_SERVICE (-8)
#define EAI_MEMORY (-10)
#define EAI_SYSTEM (-11)
#define EAI_OVERFLOW (-12)
#define AI_PASSIVE 0x1
#define AI_CANONNAME 0x2
#define AI_NUMERICHOST 0x4
#define AI_NUMERICSERV 0x400
#define NI_NUMERICHOST 0x1
#define NI_NUMERICSERV 0x2
#define NI_NOFQDN 0x4
#define NI_NAMEREQD 0x8
#define NI_DGRAM 0x10
")
        ("net/if.h"
         "#include <sys/socket.h>
unsigned int if_nametoindex(const char *ifname); char *if_indextoname(unsigned int ifindex, char *ifname);
#define IFNAMSIZ 16
#define IFF_UP 0x1
#define IFF_BROADCAST 0x2
#define IFF_LOOPBACK 0x8
#define IFF_RUNNING 0x40
")
        ("ifaddrs.h"
         "#include <sys/socket.h>
struct ifaddrs { struct ifaddrs *ifa_next; char *ifa_name; unsigned int ifa_flags; struct sockaddr *ifa_addr; struct sockaddr *ifa_netmask; union { struct sockaddr *ifu_broadaddr; struct sockaddr *ifu_dstaddr; } ifa_ifu; void *ifa_data; }; int getifaddrs(struct ifaddrs **ifap); void freeifaddrs(struct ifaddrs *ifa);
#define ifa_broadaddr ifa_ifu.ifu_broadaddr
#define ifa_dstaddr ifa_ifu.ifu_dstaddr
")
        ("cpuid.h"
         "static inline int __get_cpuid(unsigned int __leaf, unsigned int *__eax, unsigned int *__ebx, unsigned int *__ecx, unsigned int *__edx) { *__eax = 0; *__ebx = 0; *__ecx = 0; *__edx = 0; (void)__leaf; return 0; } static inline int __get_cpuid_count(unsigned int __leaf, unsigned int __subleaf, unsigned int *__eax, unsigned int *__ebx, unsigned int *__ecx, unsigned int *__edx) { *__eax = 0; *__ebx = 0; *__ecx = 0; *__edx = 0; (void)__leaf; (void)__subleaf; return 0; }
#define __cpuid(level, a, b, c, d) ((a) = 0, (b) = 0, (c) = 0, (d) = 0, (void)(level))
#define __cpuid_count(level, count, a, b, c, d) ((a) = 0, (b) = 0, (c) = 0, (d) = 0, (void)(level), (void)(count))
")
        ("sys/auxv.h"
         "unsigned long getauxval(unsigned long type);
#define AT_PAGESZ 6
#define AT_HWCAP 16
#define AT_HWCAP2 26
")
        ("sys/epoll.h"
         "#include <stdint.h>
#include <signal.h>
#include <time.h>
typedef union epoll_data { void *ptr; int fd; uint32_t u32; uint64_t u64; } epoll_data_t; struct epoll_event { uint32_t events; epoll_data_t data; }; int epoll_create(int size); int epoll_create1(int flags); int epoll_ctl(int epfd, int op, int fd, struct epoll_event *event); int epoll_wait(int epfd, struct epoll_event *events, int maxevents, int timeout); int epoll_pwait(int epfd, struct epoll_event *events, int maxevents, int timeout, const sigset_t *sigmask); int epoll_pwait2(int epfd, struct epoll_event *events, int maxevents, const struct timespec *timeout, const sigset_t *sigmask);
#define EPOLLIN 0x1
#define EPOLLOUT 0x4
#define EPOLLERR 0x8
#define EPOLLHUP 0x10
#define EPOLLET 0x80000000
#define EPOLL_CLOEXEC 0x80000
#define EPOLL_CTL_ADD 1
#define EPOLL_CTL_DEL 2
#define EPOLL_CTL_MOD 3
")
        ("linux/udmabuf.h"
         "#include <stdint.h>
#include <sys/ioctl.h>
#define UDMABUF_FLAGS_CLOEXEC 0x01
struct udmabuf_create { uint32_t memfd; uint32_t flags; uint64_t offset; uint64_t size; }; struct udmabuf_create_item { uint32_t memfd; uint32_t __pad; uint64_t offset; uint64_t size; }; struct udmabuf_create_list { uint32_t flags; uint32_t count; struct udmabuf_create_item list[]; };
#define UDMABUF_CREATE _IOW('u', 0x42, struct udmabuf_create)
#define UDMABUF_CREATE_LIST _IOW('u', 0x43, struct udmabuf_create_list)
")
        ("alloca.h"
         "#include <stddef.h>
void *alloca(size_t n);
")))
  
    (defparameter *builtins-text*
      "int __builtin_popcount(unsigned x); int __builtin_popcountl(unsigned long x); int __builtin_popcountll(unsigned long long x); int __builtin_clz(unsigned x); int __builtin_clzl(unsigned long x); int __builtin_clzll(unsigned long long x); int __builtin_ctz(unsigned x); int __builtin_ctzl(unsigned long x); int __builtin_ctzll(unsigned long long x); int __builtin_parity(unsigned x); int __builtin_parityll(unsigned long long x); int __builtin_ffs(int x); int __builtin_ffsll(long long x); unsigned short __builtin_bswap16(unsigned short x); unsigned __builtin_bswap32(unsigned x); unsigned long long __builtin_bswap64(unsigned long long x); _Bool __builtin_add_overflow(); _Bool __builtin_sub_overflow(); _Bool __builtin_mul_overflow(); void __builtin_prefetch(const void *p, ...); void __builtin___clear_cache(void *begin, void *end); _Noreturn void __builtin_unreachable(void); _Noreturn void __builtin_trap(void); int __builtin_cbc_cas128(void *addr, void *expected, unsigned long long new_lo, unsigned long long new_hi); void __builtin_cbc_wait(const volatile void *addr, unsigned int ticks); void __builtin_ia32_pause(void); int __builtin_isgreater(); int __builtin_isgreaterequal(); int __builtin_isless(); int __builtin_islessequal(); int __builtin_islessgreater(); int __builtin_isunordered(); typedef __int128 __int128_t; typedef unsigned __int128 __uint128_t;
void __atomic_thread_fence(); void __atomic_signal_fence(); _Bool __atomic_always_lock_free(); _Bool __atomic_is_lock_free(); _Bool __atomic_test_and_set(); void __atomic_clear(); int __atomic_load_n(); void __atomic_load(); void __atomic_store_n(); void __atomic_store(); int __atomic_exchange_n(); void __atomic_exchange(); _Bool __atomic_compare_exchange_n(); _Bool __atomic_compare_exchange(); int __atomic_fetch_add(); int __atomic_fetch_sub(); int __atomic_fetch_and(); int __atomic_fetch_or(); int __atomic_fetch_xor(); int __atomic_fetch_nand(); int __atomic_add_fetch(); int __atomic_sub_fetch(); int __atomic_and_fetch(); int __atomic_or_fetch(); int __atomic_xor_fetch(); int __atomic_nand_fetch();
#define __ATOMIC_RELAXED 0
#define __ATOMIC_CONSUME 1
#define __ATOMIC_ACQUIRE 2
#define __ATOMIC_RELEASE 3
#define __ATOMIC_ACQ_REL 4
#define __ATOMIC_SEQ_CST 5
#define __builtin_expect(e, c) (e)
"))

(defconstant +npreludes+ #.(length *preludes*))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun text-codes (s) (map 'list #'char-code s))
  (defparameter *prelude-table*
    ;; every prelude's bytes, then the builtins' text: (bytes . offsets), offset k the start of prelude k,
    ;; offset +npreludes+ the builtins' start, and one more the end
    (let ((bytes nil) (offs nil) (at 0))
      (dolist (p *preludes*)
        (push at offs)
        (dolist (c (text-codes (second p))) (push c bytes))
        (setq at (+ at (length (second p)))))
      (push at offs)
      (dolist (c (text-codes *builtins-text*)) (push c bytes))
      (setq at (+ at (length *builtins-text*)))
      (push at offs)
      (cons (nreverse bytes) (nreverse offs)))))

(defconstant +prelude-bytes+ #.(length (car *prelude-table*)))
(declaim (type (simple-array (unsigned-byte 8) (#.(length (car *prelude-table*)))) *prelude-bytes*))
(defvar *prelude-bytes*
  (make-array #.(length (car *prelude-table*)) :element-type '(unsigned-byte 8)
              :initial-contents '#.(car *prelude-table*)))
(declaim (type (simple-array (unsigned-byte 32) (#.(+ 2 (length *preludes*)))) *prelude-off*))
(defvar *prelude-off*
  (make-array #.(+ 2 (length *preludes*)) :element-type '(unsigned-byte 32)
              :initial-contents '#.(cdr *prelude-table*)))

(defun prelude-start (k) (declare (type (unsigned-byte 32) k)) (aref *prelude-off* k))
(defun prelude-len (k)
  "the bytes of prelude K, +npreludes+ for the builtins' text"
  (declare (type (unsigned-byte 32) k))
  (- (aref *prelude-off* (+ k 1)) (aref *prelude-off* k)))

(defun prelude-find-scr (off len)
  "the prelude of the header named by the scratch's LEN bytes at OFF, or #xFFFFFFFF"
  (declare (type (unsigned-byte 32) off len))
  (let ((r #xFFFFFFFF))
    (declare (type (unsigned-byte 32) r))
    (macrolet ((tries ()
                 `(progn
                    ,@(loop for p in *preludes* for i from 0
                            collect `(when (and (= r #xFFFFFFFF) (= len ,(length (first p)))
                                                ,@(loop for c across (first p) for j from 0
                                                        collect `(= (tx scr (+ off ,j)) ,(char-code c))))
                                       (setq r ,i))))))
      (tries))
    r))
