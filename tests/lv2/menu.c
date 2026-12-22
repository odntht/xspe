/* menu.c - a menu and the program that it starts (menu.cmake): bar.self starts kit.gba.self of its folder with three
 * arguments, by the host function that a front end calls (src/os/lv2/host.lisp, HOST-EXEC-RUN); with SECOND it is that
 * program, whose end starts bar.self again (lv2.c). Each has options and a log of its own name. With HANG a part of the
 * host never closes, and the program must end all the same.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"

#define EA 0x02000000u

#ifdef SECOND
#ifdef HANG
static void hang(void)
{
	lv2_step("closes what never closes");
	for (;;)
		LV2_SC(sys_timer_usleep, 100000);
}
#endif

void CTIL_N(main)(void)
{
	char got[64];
	int32_t i, n;
	CHECK(lv2_second == 1, lv2_second);
	for (i = 0; (n = CTIL_N(host_arg)((uint32_t)i, EA, sizeof got - 1)) >= 0; i++) {
		CTIL_N(host_mem_get)((uint8_t *)got, EA, (uint32_t)n);
		got[n] = 0;
		lv2_puts("an option: ");
		lv2_puts(got);
		lv2_putc('\n');
	}
#ifdef HANG
	lv2_closer(hang);
#endif
	check_end("the kit");
}
#else
int32_t CTIL_N(host_exec_run)(uint32_t ea, uint32_t len);

void CTIL_N(main)(void)
{
	static const char argv[] = "kit.gba.self\0games/a game.gba\0--scale\0" "2";
	CHECK(lv2_second == 0, lv2_second);
	CHECK(CTIL_N(host_file_exec_p)(EA, guest_put(EA, "kit.gba.self")) == 1, 0);
	CTIL_N(host_mem_put)((const uint8_t *)argv, EA, sizeof argv);
	CHECK(CTIL_N(host_exec_run)(EA, sizeof argv - 1) == -1, 0);     /* no 0 at its end */
	CTIL_N(host_mem_put)((const uint8_t *)argv, EA, sizeof argv);
	check_end("the menu");
	CTIL_N(host_exec_run)(EA, sizeof argv);
	check_failed = 1; /* it came back */
	check_end("the menu");
}
#endif
