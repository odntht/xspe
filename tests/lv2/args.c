/* args.c - the options: xspe.txt's lines, then the command line's words; the settings store; the console's text.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"

void CTIL_N(main)(void)
{
	uint32_t i;
	int32_t k, c;
	for (i = 0; CTIL_N(host_arg_byte)(i, 0) != -2; i++) {
		lv2_putc('[');
		for (k = 0; (c = CTIL_N(host_arg_byte)(i, (uint32_t)k)) >= 0; k++)
			lv2_putc(c);
		lv2_puts("]\n");
	}
	CHECK(CTIL_N(host_setting_given)("FS_ROOT") == 0, 0);
	CHECK(CTIL_N(host_arg_setting)("FS_ROOT", 1) == 0, 0);
	CHECK(CTIL_N(host_setting_given)("FS_ROOT") == 1, 0);
	CHECK(CTIL_N(host_setting_byte)("FS_ROOT", 0) == CTIL_N(host_arg_byte)(1, 0), 0);
	CHECK(CTIL_N(host_arg_setting)("FS_ROOT", 100) == -1, 0);
	CTIL_N(host_write_dec)(-1234567890123);
	CTIL_N(host_newline)();
	CTIL_N(host_write_hex)(0xBEEF, 8);
	CTIL_N(host_fresh_line)();
	CTIL_N(host_fresh_line)();
	CTIL_N(host_console_error)(1);
	CTIL_N(host_write_string)("an error's line\n");
	CTIL_N(host_console_error)(0);
	CTIL_N(host_state_save)();
	CTIL_N(host_state_save)();
	check_end("args");
}
