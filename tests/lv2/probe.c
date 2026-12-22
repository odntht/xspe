/* probe.c - a program for a console: each thing the lv2 resolute does that no console is known to have answered, one
 * after the other, a refusal and all. What each gave is a line of the log (xspe.log) and of the screen: green where it
 * went, red where not, with the answer; the one being tried is there before it is tried, so that a hang names itself.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * It ends by itself, through liblv2, while the core's watching thread still waits for an event: that is the last thing
 * it asks. Whether the page fault event comes at all is trap.c's to ask (HOLE), since it ends the process.
 */
#include "check.h"
#include "lv2prx.h"
#include "../../tools/ctil/resolute/screen/screen.h"

#ifndef PROBE_WAIT_MS
#define PROBE_WAIT_MS 20000u /* how long the last picture stays */
#endif

LV2_PRX(int32_t, sys_ppu_thread_get_id, uint32_t id);
LV2_PRX(int32_t, sys_lwmutex_create, uint32_t mutex, uint32_t attributes);
LV2_PRX(int32_t, sys_lwmutex_lock, uint32_t mutex, uint64_t timeout);
LV2_PRX(int32_t, sys_lwmutex_unlock, uint32_t mutex);
LV2_PRX(int32_t, sys_lwmutex_destroy, uint32_t mutex);

/* ---- the screen: letters of 5 x 7 in cells of 6 x 9; 320 x 200 is shown three times as large on 1280 x 720, with a
 * border that a television's overscan can take ---- */

enum { W = 320, H = 200, ROWS = 22, COLUMNS = 53 };
#define RGB(r, g, b) (0xFF000000u | (uint32_t)(b) << 16 | (uint32_t)(g) << 8 | (uint32_t)(r))
#define GREEN RGB(96, 255, 96)
#define RED RGB(255, 96, 96)
#define YELLOW RGB(255, 255, 96)
#define WHITE RGB(255, 255, 255)

/* a letter's rows from the top, five bits each, the left one highest */
static const struct {
	char c;
	uint8_t row[7];
} letters[] = {
	{ '0', { 14, 17, 19, 21, 25, 17, 14 } }, { '1', { 4, 12, 4, 4, 4, 4, 14 } },
	{ '2', { 14, 17, 1, 2, 4, 8, 31 } },     { '3', { 31, 2, 4, 2, 1, 17, 14 } },
	{ '4', { 2, 6, 10, 18, 31, 2, 2 } },     { '5', { 31, 16, 30, 1, 1, 17, 14 } },
	{ '6', { 6, 8, 16, 30, 17, 17, 14 } },   { '7', { 31, 1, 2, 4, 8, 8, 8 } },
	{ '8', { 14, 17, 17, 14, 17, 17, 14 } }, { '9', { 14, 17, 17, 15, 1, 2, 12 } },
	{ 'A', { 14, 17, 17, 31, 17, 17, 17 } }, { 'B', { 30, 17, 17, 30, 17, 17, 30 } },
	{ 'C', { 14, 17, 16, 16, 16, 17, 14 } }, { 'D', { 28, 18, 17, 17, 17, 18, 28 } },
	{ 'E', { 31, 16, 16, 30, 16, 16, 31 } }, { 'F', { 31, 16, 16, 30, 16, 16, 16 } },
	{ 'G', { 14, 17, 16, 23, 17, 17, 15 } }, { 'H', { 17, 17, 17, 31, 17, 17, 17 } },
	{ 'I', { 14, 4, 4, 4, 4, 4, 14 } },      { 'J', { 7, 2, 2, 2, 2, 18, 12 } },
	{ 'K', { 17, 18, 20, 24, 20, 18, 17 } }, { 'L', { 16, 16, 16, 16, 16, 16, 31 } },
	{ 'M', { 17, 27, 21, 21, 17, 17, 17 } }, { 'N', { 17, 17, 25, 21, 19, 17, 17 } },
	{ 'O', { 14, 17, 17, 17, 17, 17, 14 } }, { 'P', { 30, 17, 17, 30, 16, 16, 16 } },
	{ 'Q', { 14, 17, 17, 17, 21, 18, 13 } }, { 'R', { 30, 17, 17, 30, 20, 18, 17 } },
	{ 'S', { 15, 16, 16, 14, 1, 1, 30 } },   { 'T', { 31, 4, 4, 4, 4, 4, 4 } },
	{ 'U', { 17, 17, 17, 17, 17, 17, 14 } }, { 'V', { 17, 17, 17, 17, 17, 10, 4 } },
	{ 'W', { 17, 17, 17, 21, 21, 21, 10 } }, { 'X', { 17, 17, 10, 4, 10, 17, 17 } },
	{ 'Y', { 17, 17, 17, 10, 4, 4, 4 } },    { 'Z', { 31, 1, 2, 4, 8, 16, 31 } },
	{ ',', { 0, 0, 0, 0, 6, 4, 8 } },        { '.', { 0, 0, 0, 0, 0, 12, 12 } },
	{ ':', { 0, 12, 12, 0, 12, 12, 0 } },    { '-', { 0, 0, 0, 31, 0, 0, 0 } },
};

static struct {
	char text[COLUMNS + 1];
	uint32_t colour;
} rows[ROWS];
static uint32_t rows_n;
static int screen;

static uint32_t pixel(uint32_t x, uint32_t y)
{
	uint32_t r = y / 9, c = x / 6, k;
	if (r >= rows_n || c >= COLUMNS || x % 6 == 5 || y % 9 >= 7 || strlen(rows[r].text) <= c)
		return RGB(16, 16, 40);
	for (k = 0; k < sizeof letters / sizeof letters[0]; k++)
		if (letters[k].c == rows[r].text[c])
			return letters[k].row[y % 9] >> (4 - x % 6) & 1 ? rows[r].colour : RGB(16, 16, 40);
	return RGB(16, 16, 40);
}

static void show(void)
{
	uint32_t x, y;
	if (!screen)
		return;
	CTIL_N(host_scr_begin)(W, H);
	for (y = 0; y < H; y++)
		for (x = 0; x < W; x++)
			CTIL_N(host_scr_put)(y * W + x, pixel(x, y));
	CTIL_N(host_scr_show)(W, H);
	CTIL_N(host_scr_poll)();
}

static void row_set(uint32_t r, const char *text, uint32_t colour)
{
	uint32_t i;
	if (r >= ROWS)
		return;
	for (i = 0; i < COLUMNS && text[i]; i++)
		rows[r].text[i] = text[i];
	rows[r].text[i] = 0;
	rows[r].colour = colour;
	if (rows_n <= r)
		rows_n = r + 1;
}

/* ---- a line made up, and one step ---- */

static char line[128];
static uint32_t line_n;

static void add(const char *s)
{
	while (*s && line_n < sizeof line - 1)
		line[line_n++] = *s++;
	line[line_n] = 0;
}
static void add_number(uint64_t x, uint32_t base, uint32_t width)
{
	char d[24];
	uint32_t n = sizeof d - 1;
	d[n] = 0;
	do {
		d[--n] = "0123456789ABCDEF"[x % base];
		x /= base;
	} while (x || sizeof d - 1 - n < width);
	add(d + n);
}

static const char *step_name;
static uint32_t step_row, refused;

static void say(uint32_t colour)
{
	lv2_puts("probe: ");
	lv2_puts(line);
	lv2_putc('\n');
	row_set(step_row, line, colour);
	show();
}

static void step(const char *name)
{
	step_name = name;
	step_row = rows_n;
	line_n = 0;
	add("TRYING ");
	add(name);
	say(YELLOW);
}

/* the step's end: R 0 went; else the answer. What was added since STEP is said with it */
static char more[64];
static void done(int64_t r)
{
	line_n = 0;
	add(r ? "NO  " : "OK  ");
	add(step_name);
	add(more);
	if (r) {
		add(" ");
		add_number((uint32_t)r, 16, 8);
		refused++;
	}
	more[0] = 0;
	say(r ? RED : GREEN);
}
static void note(const char *a, uint64_t n, const char *b)
{
	line_n = 0;
	add(more);
	add(a);
	add_number(n, 10, 1);
	add(b);
	line[sizeof more - 1] = 0;
	strcpy(more, line);
}

/* ---- the things ---- */

#define NO_KEY 0xFFFF000000000000ull
#define MIB 0x100000u
#define WRONG ((int64_t)(int32_t)0x80000001) /* a call went and gave something else than it should */

static uint32_t free_kib(void)
{
	struct {
		uint32_t total, free;
	} info = { 0, 0 };
	LV2_CALL(0, "the memory that is free", sys_memory_get_user_memory_size, lv2_ptr(&info));
	return info.free >> 10;
}

static void area(uint32_t mib, const char *name)
{
	uint32_t at = 0;
	int64_t r;
	step(name);
	r = LV2_CALL(0, name, sys_mmapper_allocate_address, (uint64_t)mib * MIB, 0x40F, 0x10000000, lv2_ptr(&at));
	if (!r) {
		note(", AT MIB ", at / MIB, "");
		r = LV2_CALL(0, name, sys_mmapper_free_address, at);
	}
	done(r);
}

/* 32 MiB in pages of PAGE at an address of our choice (334), or where LV2 likes (337) */
static void map(uint32_t page, int search, const char *name)
{
	uint32_t at = 0, id = 0, gone = 0, where, before, during, i, bad = 0;
	int64_t r;
	step(name);
	before = free_kib();
	r = LV2_CALL(0, name, sys_mmapper_allocate_address, 0x10000000, page | 0xF, 0x10000000, lv2_ptr(&at));
	if (r) {
		done(r);
		return;
	}
	where = at + 0x08000000u;
	r = LV2_CALL(0, name, sys_mmapper_allocate_shared_memory, NO_KEY, 32 * MIB, page, lv2_ptr(&id));
	if (!r) {
		if (search)
			r = LV2_CALL(0, name, sys_mmapper_search_and_map, at, id, 0x40000, lv2_ptr(&where));
		else
			r = LV2_CALL(0, name, sys_mmapper_map_shared_memory, where, id, 0x40000);
		if (!r) {
			during = free_kib();
			for (i = 0; i < 32 * MIB; i += 65536)
				bad += *(volatile uint32_t *)(uintptr_t)(where + i) != 0;
			for (i = 0; i < 32 * MIB; i += 65536)
				*(volatile uint32_t *)(uintptr_t)(where + i) = i;
			for (i = 0; i < 32 * MIB; i += 65536)
				bad += *(volatile uint32_t *)(uintptr_t)(where + i) != i;
			note(", TOOK ", before - during, " KIB");
			if (bad)
				note(", WRONG WORDS ", bad, "");
			r = LV2_CALL(0, name, sys_mmapper_unmap_shared_memory, where, lv2_ptr(&gone));
		}
		LV2_CALL(0, name, sys_mmapper_free_shared_memory, id);
	}
	LV2_CALL(0, name, sys_mmapper_free_address, at);
	done(r ? r : bad ? WRONG : 0);
}

/* what a thread finds: its id by liblv2 (which keeps it in the thread's own storage), and a lightweight mutex */
static volatile struct {
	uint64_t id;
	int32_t id_answer, make, lock, unlock, end, ran;
} found;

static void in_thread(void *arg)
{
	static uint8_t mutex[24] __attribute__((aligned(8)));
	static struct {
		uint32_t protocol, recursive;
		char name[8];
	} attributes = { 2, 0x20, "probe" };
	uint64_t id = 0;
	(void)arg;
	found.id_answer = sys_ppu_thread_get_id(lv2_ptr(&id));
	found.id = id;
	found.make = sys_lwmutex_create(lv2_ptr(mutex), lv2_ptr(&attributes));
	found.lock = sys_lwmutex_lock(lv2_ptr(mutex), 1000000);
	found.unlock = sys_lwmutex_unlock(lv2_ptr(mutex));
	found.end = sys_lwmutex_destroy(lv2_ptr(mutex));
	found.ran = 1;
}

static void thread_found(int64_t r, uint64_t id)
{
	if (!r && !found.ran)
		r = WRONG;
	if (!r)
		r = found.make ? found.make : found.lock ? found.lock : found.unlock ? found.unlock : found.end;
	if (!r)
		r = found.id_answer;
	if (!r && found.id != id) {
		note(", ID ", found.id, "");
		r = WRONG;
	}
	done(r);
	memset((void *)&found, 0, sizeof found);
}

static void thread_liblv2(void)
{
	uint64_t id = 0;
	int64_t r;
	step("THREAD BY LIBLV2, MODULE CALLS");
	r = lv2_thread_start(&id, in_thread, NULL, 1000, 0x10000, "probe");
	thread_found(r ? r : lv2_thread_join(id), id);
}

__attribute__((used)) static void raw_enter(uint64_t arg)
{
	(void)arg;
	in_thread(NULL);
	LV2_SC(_sys_ppu_thread_exit, 0);
}
LV2_OPD(raw_opd, raw_enter);

static void thread_raw(void)
{
	struct {
		uint32_t entry, tls;
	} param = { lv2_ptr(&raw_opd), 0 };
	uint64_t id = 0;
	int64_t r;
	uint8_t *own;
	step("THREAD BY 52, WHICH NO KIT USES"); /* the core's are liblv2's, which fills the storage in */
	own = lv2_alloc(0x10000, &r);
	if (own) {
		param.tls = lv2_ptr(own) + 0x7030u;
		r = LV2_CALL(0, "a thread", _sys_ppu_thread_create, lv2_ptr(&id), lv2_ptr(&param), 0, 0, 1000, 0x10000,
			     1, lv2_ptr("probe raw"));
	}
	if (!r)
		r = LV2_CALL(0, "a thread", sys_ppu_thread_start, id);
	thread_found(r ? r : lv2_thread_join(id), id);
}

/* files in the folder DIR, by LV2's calls alone */
static char path_a[256], path_b[256];
static void paths(const char *dir)
{
	strcpy(path_a, dir);
	strcpy(path_a + strlen(path_a), "/probe.a");
	strcpy(path_b, dir);
	strcpy(path_b + strlen(path_b), "/probe.b");
}

static int64_t make(const char *path, int32_t *fd)
{
	return LV2_CALL(0, path, sys_fs_open, lv2_ptr(path), 01102, lv2_ptr(fd), 0666, 0, 0);
}

static int64_t put(int32_t fd, const char *text)
{
	uint64_t n = 0;
	int64_t r = LV2_CALL(0, text, sys_fs_write, fd, lv2_ptr(text), strlen(text), lv2_ptr(&n));
	return r ? r : n == strlen(text) ? 0 : WRONG;
}

static void files(const char *dir, const char *sync, const char *move, const char *onto, const char *names)
{
	struct {
		uint8_t type, len;
		char name[256];
	} e;
	int32_t fd = -1;
	uint32_t seen = 0, n = 0;
	uint64_t t;
	int64_t r;
	paths(dir);
	LV2_CALL(LV2_ENOENT, path_a, sys_fs_unlink, lv2_ptr(path_a));
	LV2_CALL(LV2_ENOENT, path_b, sys_fs_unlink, lv2_ptr(path_b));
	step(sync);
	r = make(path_a, &fd);
	if (!r) {
		r = put(fd, "one\n");
		t = lv2_usec();
		if (!r)
			r = LV2_CALL(0, path_a, sys_fs_fsync, fd);
		note(", US ", lv2_usec() - t, "");
		LV2_CALL(0, path_a, sys_fs_close, fd);
	}
	done(r);
	step(move);
	done(LV2_CALL(0, path_a, sys_fs_rename, lv2_ptr(path_a), lv2_ptr(path_b)));
	/* the core takes it that this is refused, and removes the old file first; if it goes, a save needs one step less */
	step(onto);
	r = make(path_a, &fd);
	if (!r) {
		LV2_CALL(0, path_a, sys_fs_close, fd);
		r = LV2_CALL(LV2_EEXIST, path_a, sys_fs_rename, lv2_ptr(path_a), lv2_ptr(path_b));
		if (r) {
			strcpy(more, ", REFUSED AS EXPECTED");
			r = (uint32_t)r == LV2_EEXIST ? 0 : r;
		} else
			strcpy(more, ", IT REPLACES");
	}
	done(r);
	step(names);
	r = LV2_CALL(0, dir, sys_fs_opendir, lv2_ptr(dir), lv2_ptr(&fd));
	if (!r) {
		for (;;) {
			uint64_t got = 0;
			r = LV2_CALL(0, dir, sys_fs_readdir, fd, lv2_ptr(&e), lv2_ptr(&got));
			if (r || !got || n == 1000)
				break;
			n++;
			seen += !strcmp(e.name, "probe.b");
		}
		LV2_CALL(0, dir, sys_fs_closedir, fd);
		note(", ENTRIES ", n, "");
		if (!r && seen != 1)
			r = WRONG;
	}
	done(r);
	LV2_CALL(LV2_ENOENT, path_a, sys_fs_unlink, lv2_ptr(path_a));
	LV2_CALL(LV2_ENOENT, path_b, sys_fs_unlink, lv2_ptr(path_b));
}

static void synced_lines(const char *dir)
{
	int32_t fd = -1;
	uint32_t i;
	uint64_t t;
	int64_t r;
	paths(dir);
	step("256 LINES, EACH SYNCED");
	r = make(path_a, &fd);
	if (!r) {
		t = lv2_usec();
		for (i = 0; i < 256 && !r; i++) {
			r = put(fd, "a line of a log, about as long as one is\n");
			if (!r)
				r = LV2_CALL(0, path_a, sys_fs_fsync, fd);
		}
		note(", MS ", (lv2_usec() - t) / 1000, "");
		LV2_CALL(0, path_a, sys_fs_close, fd);
		LV2_CALL(0, path_a, sys_fs_unlink, lv2_ptr(path_a));
	}
	done(r);
}

static void sleeps(void)
{
	uint32_t i;
	uint64_t t, most = 0;
	int64_t r = 0;
	step("SLEEP OF 1000 US, THE LONGEST OF 100");
	for (i = 0; i < 100 && !r; i++) {
		t = lv2_usec();
		r = LV2_CALL(0, "a sleep", sys_timer_usleep, 1000);
		t = lv2_usec() - t;
		if (t > most)
			most = t;
	}
	note(": ", most, "");
	done(r);
}

void CTIL_N(main)(void)
{
	static const char *const dir = "/dev_hdd0/tmp";
	struct {
		uint32_t mode, rest[12]; /* CellFsStat's 52 bytes */
	} st = { 0 };
	uint64_t end;
	screen = CTIL_N(host_scr_open)(W, H, 1) == 0;
	row_set(0, "XSPE PROBE. GREEN: WENT. RED: REFUSED.", WHITE);
	show();
	area(1024, "ADDRESSES, 1024 MIB");
	area(512, "ADDRESSES, 512 MIB");
	area(256, "ADDRESSES, 256 MIB");
	map(0x400, 0, "32 MIB BY 334, PAGES OF 1 MIB");
	map(0x200, 0, "32 MIB BY 334, PAGES OF 64 KIB");
	map(0x400, 1, "32 MIB BY 337, PAGES OF 1 MIB");
	thread_liblv2();
	thread_raw();
	LV2_CALL(LV2_EEXIST, dir, sys_fs_mkdir, lv2_ptr(dir), 0777);
	files(dir, "DISK: FSYNC", "DISK: RENAME", "DISK: RENAME ONTO A FILE", "DISK: FOLDER");
	synced_lines(dir);
	sleeps();
	if (LV2_SC(sys_fs_stat, lv2_ptr("/dev_usb000"), lv2_ptr(&st)) == 0)
		files("/dev_usb000", "USB: FSYNC", "USB: RENAME", "USB: RENAME ONTO A FILE", "USB: FOLDER");
	else
		lv2_puts("probe: no USB drive is there: its files are not tried\n");
	step_row = 0;
	line_n = 0;
	add("DONE, REFUSED: ");
	add_number(refused, 10, 1);
	add(". IT ENDS BY ITSELF. SEND XSPE.LOG");
	say(WHITE);
	for (end = lv2_usec() + PROBE_WAIT_MS * 1000ull; lv2_usec() < end && !lv2_stop;) {
		CTIL_N(host_sleep_usec)(16000);
		show();
	}
	CTIL_N(host_scr_close)();
	/* the watching thread sleeps in sys_event_queue_receive now, as in every kit: the process has to end all the same */
	lv2_puts("probe: DONE\n");
	CTIL_N(host_exit_status)(0);
}
