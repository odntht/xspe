/* launch.c - the EBOOT.BIN of a folder with more programs than one: it starts the one whose path is in start.txt beside
 * it, and nothing else. The system starts EBOOT.BIN alone, and wants it signed for the store; a running program can start
 * only plain signed ones (tests/lv2/spawn.c), so the menu that the kits come back to is a program of its own.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "lv2sc.h"
#include "lv2prx.h"

LV2_PRX(void, sys_game_process_exitspawn2, uint32_t path, uint32_t argv, uint32_t envp, uint32_t data, uint32_t size, int32_t priority, uint64_t flags);

int main(int argc, char **argv, char **envp)
{
	static char path[1024], list[1024];
	static const char name[] = "start.txt";
	uint32_t fd = 0, i, n = 0;
	uint64_t got = 0;
	(void)envp;
	for (i = 0; argc > 0 && argv[0][i] && i < sizeof list - sizeof name; i++) {
		list[i] = argv[0][i];
		if (list[i] == '/')
			n = i + 1;
	}
	for (i = 0; i < sizeof name; i++)
		list[n + i] = name[i];
	if (LV2_SC(sys_fs_open, lv2_ptr(list), 0, lv2_ptr(&fd), 0, 0, 0))
		return 1;
	LV2_SC(sys_fs_read, fd, lv2_ptr(path), sizeof path - 1, lv2_ptr(&got));
	LV2_SC(sys_fs_close, fd);
	for (i = 0; i < got && (uint8_t)path[i] >= ' '; i++)
		;
	path[i] = 0;
	/* (the priority and the stack of 1 MiB: lv2.c) */
	sys_game_process_exitspawn2(lv2_ptr(path), 0, 0, 0, 0, 1001, 0x70);
	return 2; /* only an error comes back */
}
