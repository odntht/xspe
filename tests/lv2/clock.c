/* clock.c - the clock on LV2: the time base's rate, a clock that never goes back, a sleep that is as long as asked,
 * the date. SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"

void CTIL_N(main)(void)
{
	uint64_t last = lv2_ticks(), t, a, b;
	uint32_t i, back = 0;
	CHECK(lv2_tick_hz == 79800000u, lv2_tick_hz); /* [PS3CON], as ps3autotests' console answered */
	for (i = 0; i < 100000; i++) {
		t = lv2_ticks();
		back += t < last;
		last = t;
	}
	CHECK(back == 0, back);
	CHECK(CTIL_N(host_real_usec)() > 0, 0);
	for (i = 0; i < 5; i++) {
		static const uint32_t us[5] = { 1, 100, 2000, 16667, 50000 };
		a = CTIL_N(host_real_usec)();
		CTIL_N(host_sleep_usec)(us[i]);
		b = CTIL_N(host_real_usec)();
		CHECK(b - a >= us[i], b - a);
		CHECK(b - a < us[i] + 20000, b - a);
	}
	a = CTIL_N(host_time_usec)(1);
	CHECK(a > 1700000000000000ull && a < 4000000000000000ull, a); /* 2023 to 2096 */
	CTIL_N(host_sleep_usec)(20000);
	b = CTIL_N(host_time_usec)(1);
	CHECK(b - a >= 19000 && b - a < 60000, b - a);
	check_end("clock");
}
