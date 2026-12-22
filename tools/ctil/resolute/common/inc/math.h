/* math.h - C99 7.12 for a freestanding resolute: what plainc.h and the host's own file define, and the macros, which
 * are the compiler's. A function that is not here is not there: a call of it does not compile.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef CTIL_INC_MATH_H
#define CTIL_INC_MATH_H

#define HUGE_VAL __builtin_huge_val()
#define INFINITY __builtin_inff()
#define NAN __builtin_nanf("")

#define FP_NAN 0
#define FP_INFINITE 1
#define FP_ZERO 2
#define FP_SUBNORMAL 3
#define FP_NORMAL 4
#define fpclassify(x) __builtin_fpclassify(FP_NAN, FP_INFINITE, FP_NORMAL, FP_SUBNORMAL, FP_ZERO, x)
#define isnan(x) __builtin_isnan(x)
#define isinf(x) __builtin_isinf(x)
#define isfinite(x) __builtin_isfinite(x)
#define isnormal(x) __builtin_isnormal(x)
#define signbit(x) __builtin_signbit(x)
#define isgreater(x, y) __builtin_isgreater(x, y)
#define isgreaterequal(x, y) __builtin_isgreaterequal(x, y)
#define isless(x, y) __builtin_isless(x, y)
#define islessequal(x, y) __builtin_islessequal(x, y)
#define islessgreater(x, y) __builtin_islessgreater(x, y)
#define isunordered(x, y) __builtin_isunordered(x, y)

double fabs(double x);
float fabsf(float x);
double copysign(double x, double y);
float copysignf(float x, float y);
double trunc(double x);
float truncf(float x);
double floor(double x);
float floorf(float x);
double modf(double x, double *ip);
double sqrt(double x);
float sqrtf(float x);
double scalbn(double x, int n);
double ldexp(double x, int n);
double fma(double x, double y, double z);
float fmaf(float x, float y, float z);
double log2(double x);
float log2f(float x);
double exp2(double x);
float exp2f(float x);
float powf(float x, float y);
float sinf(float x);
float cosf(float x);

#endif
