/* spawn.c - does one program start another, and that one the first again? Programs of one folder made from this source:
 * EBOOT.BIN, and with SECOND the other one, second.self. They take turns:
 *
 *   start 1  the first    starts the second with two arguments
 *   start 2  the second   starts the first with none: first.self, the same program as EBOOT.BIN in another file
 *   start 3  the first    has a window open, closes it, starts the second with two arguments
 *   start 4  the second   has a window open, closes it, starts EBOOT.BIN with none
 *   start 5  the first    starts nothing and ends: the system's menu comes back
 *
 * A package's EBOOT.BIN is signed for the network's store (NPDRM, program type 8), which the system's menu wants of it.
 * A second program that was signed so did not start (a console of 4.92): the one that asked for it ended, and the menu
 * came back. The second programs of the console's homebrew are plain signed ones, of type 4, and so are second.self and
 * first.self. EBOOT.BIN is the last to be asked for: that console started all the plain ones, about 3 seconds after the
 * call, and not EBOOT.BIN.
 *
 * Each start is a line of SPAWN_DIR/spawn.txt, on the disk before the next program is started: the microseconds since
 * 1970, how many starts, who, with which arguments, how long after the start before. No program ever empties that file,
 * and its lines are the count: with five in it, or when a line cannot be written and read back, nothing is started. So
 * the two cannot go round for ever, whatever the call does with the arguments. To ask again, remove the file.
 *
 * Where the second never comes, the next run from the system's menu finds the line that nobody answered, and asks
 * another way: for bare.self, a program that writes its line by LV2's calls and does nothing else (with BARE), and then
 * for the second by the folder's other name, /app_home. One way a run.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#ifdef BARE
#include "lv2sc.h"

static uint32_t length(const char *s)
{
	uint32_t n = 0;
	while (s[n])
		n++;
	return n;
}

int main(int argc, char **argv, char **envp)
{
	static const char said[] = "0 start: the bare program, arguments:";
	uint32_t fd = 0;
	uint64_t at = 0;
	int i;
	(void)envp;
	if (LV2_SC(sys_fs_open, lv2_ptr(SPAWN_DIR "/spawn.txt"), 0000102, lv2_ptr(&fd), 0666, 0, 0))
		return 1;
	LV2_SC(sys_fs_lseek, fd, 0, 2, lv2_ptr(&at));
	LV2_SC(sys_fs_write, fd, lv2_ptr(said), sizeof said - 1, lv2_ptr(&at));
	for (i = 0; i < argc; i++) {
		LV2_SC(sys_fs_write, fd, lv2_ptr(" ["), 2, lv2_ptr(&at));
		LV2_SC(sys_fs_write, fd, lv2_ptr(argv[i]), length(argv[i]), lv2_ptr(&at));
		LV2_SC(sys_fs_write, fd, lv2_ptr("]"), 1, lv2_ptr(&at));
	}
	LV2_SC(sys_fs_write, fd, lv2_ptr("\n"), 1, lv2_ptr(&at));
	LV2_SC(sys_fs_fsync, fd);
	LV2_SC(sys_fs_close, fd);
	return 0;
}
#else
#define PROBE_WAIT_MS 0u
#include "probe.h"

/* sysPrxForUser's: the arguments are 32-bit addresses with a 0 at the end; the new program has PATH before them */
LV2_PRX(void, sys_game_process_exitspawn2, uint32_t path, uint32_t argv, uint32_t envp, uint32_t data, uint32_t size,
	int32_t priority, uint64_t flags);

#ifndef SPAWN_DIR
#define SPAWN_DIR "/app_home"
#endif
#ifndef SPAWN_SHOW_MS
#define SPAWN_SHOW_MS 2000u
#endif
#define SPAWN_FILE SPAWN_DIR "/spawn.txt"

enum {
	STARTS = 5, TEXT = 4096, AT = 0x02000000,
	FS_RDWR = 0000002, FS_CREAT = 0000100, FS_SEEK_END = 2,
	PRIORITY = 1001, STACK_1M = 0x70 /* what the console's own homebrew gives */
};
#ifdef SECOND
enum { WHO = 1 };
static const char *const who = "the second program", *const other = SPAWN_DIR "/first.self";
#else
enum { WHO = 0 };
static const char *const who = "the first program", *const other = SPAWN_DIR "/second.self";
#endif

static char text[TEXT + 1];
static uint32_t text_n;

static void put(const char *s)
{
	while (*s && text_n < TEXT)
		text[text_n++] = *s++;
	text[text_n] = 0;
}
static void put_number(uint64_t x)
{
	line_n = 0;
	add_number(x, 10, 1);
	put(line);
}

static int has(const char *s, const char *word)
{
	for (; *s; s++)
		if (!strncmp(s, word, strlen(word)))
			return 1;
	return 0;
}

/* the file's bytes into TEXT -> how many, 0 for no file, or -1 when they do not come whole */
static int32_t file_get(void)
{
	uint32_t fd = 0;
	uint64_t n = 0;
	int64_t r = LV2_SC(sys_fs_open, lv2_ptr(SPAWN_FILE), 0, lv2_ptr(&fd), 0, 0, 0);
	text_n = 0;
	text[0] = 0;
	if ((uint32_t)r == LV2_ENOENT)
		return 0;
	if (r)
		return -1;
	r = LV2_SC(sys_fs_read, fd, lv2_ptr(text), TEXT, lv2_ptr(&n));
	LV2_SC(sys_fs_close, fd);
	if (r || n >= TEXT)
		return -1;
	text_n = (uint32_t)n;
	text[text_n] = 0;
	return (int32_t)n;
}

/* the N bytes at S after the file's, on the disk -> 1 */
static int file_add(const char *s, uint32_t n)
{
	uint32_t fd = 0;
	uint64_t at = 0, wrote = 0;
	int ok;
	if (LV2_SC(sys_fs_open, lv2_ptr(SPAWN_FILE), FS_RDWR | FS_CREAT, lv2_ptr(&fd), 0666, 0, 0))
		return 0;
	ok = LV2_SC(sys_fs_lseek, fd, 0, FS_SEEK_END, lv2_ptr(&at)) == 0 &&
	     LV2_SC(sys_fs_write, fd, lv2_ptr(s), n, lv2_ptr(&wrote)) == 0 && wrote == n;
	ok = LV2_SC(sys_fs_fsync, fd) == 0 && ok;
	return LV2_SC(sys_fs_close, fd) == 0 && ok;
}

static void show_for(uint32_t start)
{
	uint64_t end;
	line_n = 0;
	add("START ");
	add_number(start, 10, 1);
	add(WHO ? " OF 5, THE SECOND PROGRAM" : " OF 5, THE FIRST PROGRAM");
	probe_begin(line);
	for (end = lv2_usec() + SPAWN_SHOW_MS * 1000ull; lv2_usec() < end && !lv2_stop;) {
		CTIL_N(host_sleep_usec)(16000);
		show();
	}
	CTIL_N(host_scr_close)();
}

/* it ends here, with what is wrong */
static void stop(const char *why)
{
	lv2_puts("spawn: ");
	lv2_puts(why);
	lv2_puts(", so nothing is started\nspawn: FAIL\n");
	CTIL_N(host_exit_status)(1);
}

void CTIL_N(main)(void)
{
	static const char *const given[] = { "from the first program", "two words" };
	uint64_t now = CTIL_N(host_time_usec)(1), before = 0;
	uint32_t starts = 0, last = 0, asked = 0, argv[3] = { 0 }, i, n;
	int32_t size = file_get();
	const char *next = other;
	if (size < 0) {
		stop("the file of the starts cannot be read");
		return;
	}
	for (i = 0; i < text_n; i++)
		if (text[i] == '\n') {
			text[i] = 0;
			starts++;
			/* for the first program: its starts at the file's end, which nobody answered */
			asked = !WHO && has(text + last, "the first program,") ? asked + 1 : 0;
			if (i + 1 < text_n)
				last = i + 1;
		}
	if (starts >= STARTS) {
		lv2_puts("spawn: the five starts were made before: " SPAWN_FILE " has them\n");
		return;
	}
	for (i = last; i < text_n && text[i] >= '0' && text[i] <= '9'; i++)
		before = before * 10 + (uint64_t)(text[i] - '0');
	text_n = 0;
	put_number(now);
	put(" start ");
	put_number(starts + 1);
	put(": ");
	put(who);
	put(", arguments:");
	for (i = 0; (n = (uint32_t)CTIL_N(host_arg)(i, AT, 128)) != (uint32_t)-1; i++) {
		put(" [");
		CTIL_N(host_mem_get)((uint8_t *)text + text_n, AT, n);
		text_n += n;
		put("]");
	}
	if (!i)
		put(" none");
	if (before && now >= before) {
		put(", ");
		put_number((now - before) / 1000);
		put(" ms after the start before");
	}
	put("\n");
	lv2_puts("spawn: ");
	lv2_puts(text);
	n = text_n;
	if (!file_add(text, n)) {
		stop("the line of this start did not get to the disk");
		return;
	}
	if (file_get() != size + (int32_t)n) {
		stop("the file has not grown by this start's line");
		return;
	}
	starts++;
	if (asked == 1)
		next = SPAWN_DIR "/bare.self";
	else if (asked == 2)
		next = "/app_home/PS3_GAME/USRDIR/second.self";
	else if (asked || (starts & 1) == WHO) {
		stop("this is not the program whose turn it is");
		return;
	}
	if (starts >= 3 && !asked)
		show_for(starts);
	if (starts == STARTS) {
		lv2_puts(text);
		lv2_puts("spawn: PASS\n");
		return;
	}
	if (lv2_stop) {
		stop("the system asked this program to end");
		return;
	}
	if (!WHO)
		for (i = 0; i < 2; i++)
			argv[i] = lv2_ptr(given[i]);
	if (starts == STARTS - 1)
		next = SPAWN_DIR "/EBOOT.BIN";
	lv2_puts("spawn: starts ");
	lv2_puts(next);
	lv2_putc('\n');
	lv2_flush();
	sys_game_process_exitspawn2(lv2_ptr(next), WHO ? 0 : lv2_ptr(argv), 0, 0, 0, PRIORITY, STACK_1M);
	/* only an error comes back */
	file_add("(the call came back: nothing was started)\n", 42);
	stop("the call came back");
}
#endif
