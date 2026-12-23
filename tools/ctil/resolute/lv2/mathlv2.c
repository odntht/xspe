/* mathlv2.c - the functions of <math.h> that take a series: sin, cos, log2, exp2, pow and their like, about one ulp off
 * at most (that file's head says of each how it is made). They are xcc's C library's (tools/xcc/libc/math.c), in plain C.
 * What lv2rt.c has in fewer instructions stays lv2rt.c's: here those have names of this file's own.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Compiled with -fno-builtin, as lv2rt.c is.
 */
#include <errno.h>
#include <math.h>

int errno;

#define fabs lv2m_fabs
#define fabsf lv2m_fabsf
#define sqrt lv2m_sqrt
#define sqrtf lv2m_sqrtf
#define trunc lv2m_trunc
#define truncf lv2m_truncf
#define floor lv2m_floor
#define floorf lv2m_floorf
#define __xcc_sqrt lv2m_fsqrt
double lv2m_fsqrt(double x);
double lv2m_fsqrt(double x)
{
	double r;
	__asm__("fsqrt %0, %1" : "=f"(r) : "f"(x));
	return r;
}
#include "../../../xcc/libc/math.c"

double scalbn(double x, int n) { return ldexp(x, n); } /* FLT_RADIX is 2 */
double exp2(double x) { return pow(2.0, x); }          /* a whole X by squaring, so exact */
float exp2f(float x) { return (float)exp2((double)x); }
