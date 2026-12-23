/* lv2math.h - trunc and truncf in the registers of the PS3's processor, for a program that lv2.h is in.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The processor has no instruction for them, and plainc.h's take the number apart in memory: a call, and a load of what
 * was just stored, which this processor waits long for. It can make a number whole and make it a number again, which
 * is the same below 2^52 but for the sign of a zero.
 */
#ifndef CTIL_LV2MATH_H
#define CTIL_LV2MATH_H

static inline double lv2_trunc(double x)
{
	double r;
	if (!(__builtin_fabs(x) < 4503599627370496.0))
		return x; /* whole already, an infinity or a NaN */
	__asm__("fctidz %0, %1\n\tfcfid %0, %0" : "=f"(r) : "f"(x));
	return r != 0 ? r : x * 0; /* a zero has X's sign */
}
static inline float lv2_truncf(float x) { return (float)lv2_trunc(x); }
#define trunc(x) lv2_trunc(x)
#define truncf(x) lv2_truncf(x)

#endif
