/* statefs.c - tests/lower/statefs.lisp: a save state's open files under another fs root, a file that cannot be
 * reopened, the guest's clock carried across boots, and the states of earlier versions refused; every path relative
 * to the test's directory, so the output is the same wherever the build is */
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#ifdef _WIN32
#include <direct.h>
#define statefs_mkdir(p) _mkdir(p)
#else
#define statefs_mkdir(p) mkdir((p), 0777)
#endif

#include "unix.h"
#include "setting.h" /* the run's settings: LOAD_STATE and FS_ROOT set here as the run sets one */

#define STATEFS_PATH_EA 0x10000u
#define STATEFS_READ_EA 0x20000u

/* ROOT/dev_hdd0/f.txt holding TEXT */
static void statefs_put(const char *root, const char *text)
{
	char p[256];
	FILE *f;
	statefs_mkdir("statefs");
	statefs_mkdir(root);
	snprintf(p, sizeof p, "%s/dev_hdd0", root);
	statefs_mkdir(p);
	snprintf(p, sizeof p, "%s/dev_hdd0/f.txt", root);
	f = fopen(p, "wb");
	if (!f || fputs(text, f) < 0 || fclose(f)) {
		printf("cannot write %s\n", p);
		exit(1);
	}
}

/* 4 bytes from handle H, as the guest reads them */
static void statefs_read(int32_t h, const char *what)
{
	char b[5] = {0};
	int64_t n = CTIL_N(host_fs_read)((uint32_t)h, STATEFS_READ_EA, 4);
	if (n == 4)
		memcpy(b, CTIL_N(mem) + STATEFS_READ_EA, 4);
	printf("%s: read %lld, \"%s\"\n", what, (long long)n, b);
}

static int32_t statefs_save(const char *state)
{
	CTIL_N(setting_put)("LOAD_STATE", NULL, state);
	return CTIL_N(host_state_save)();
}

static int32_t statefs_load(const char *state, const char *root)
{
	CTIL_N(setting_put)("LOAD_STATE", NULL, state);
	CTIL_N(setting_put)("FS_ROOT", NULL, root);
	return CTIL_N(host_state_load)();
}

/* a state's head from F: HEAD the 28 bytes of the layout before KITSTAT6 (the magic, the pad, the clock, the count of
 * files), without the kit's name, which goes to KIT */
static void statefs_head(FILE *f, char head[28], char kit[64])
{
	uint32_t len;
	if (!f || fread(head, 1, 8, f) != 8 || fread(&len, 4, 1, f) != 1 || len >= 64 || fread(kit, 1, len, f) != len ||
	    fread(head + 8, 1, 20, f) != 20)
		exit(1);
	kit[len] = 0;
}

/* a head of this version into T, saved by KIT */
static void statefs_head_put(FILE *t, const char head[28], const char *kit)
{
	uint32_t len = (uint32_t)strlen(kit);
	if (!t)
		exit(1);
	fwrite(head, 1, 8, t);
	fwrite(&len, 4, 1, t);
	fwrite(kit, 1, len, t);
	fwrite(head + 8, 1, 20, t);
}

/* the rest of F after what T has, and both closed */
static void statefs_rest(FILE *f, FILE *t)
{
	int c;
	while ((c = getc(f)) != EOF)
		putc(c, t);
	fclose(f);
	fclose(t);
}

/* FROM (KITSTAT6) rewritten as TO in an older layout: VERSION 5 to 3 (no kit's name), 2 (no clock), or 1 (no clock, the
 * one file named by the host path HOST) */
static void statefs_old(const char *from, const char *to, int version, const char *host)
{
	FILE *f = fopen(from, "rb"), *t = fopen(to, "wb");
	char head[28], name[1024], kit[64];
	uint32_t n, i, h, flags, kind, len, hl = (uint32_t)strlen(host);
	int64_t pos;
	statefs_head(f, head, kit);
	if (!t)
		exit(1);
	memcpy(&n, head + 24, 4);
	head[7] = (char)('0' + version);
	if (version >= 3) {
		fwrite(head, 1, 28, t);
		statefs_rest(f, t);
		return;
	}
	fwrite(head, 1, 16, t);
	fwrite(&n, 4, 1, t);
	for (i = 0; i < n; i++) {
		if (fread(&h, 4, 1, f) != 1 || fread(&flags, 4, 1, f) != 1 || fread(&pos, 8, 1, f) != 1 ||
		    fread(&kind, 4, 1, f) != 1 || fread(&len, 4, 1, f) != 1 || len >= sizeof name ||
		    fread(name, 1, len, f) != len)
			exit(1);
		fwrite(&h, 4, 1, t);
		fwrite(&flags, 4, 1, t);
		fwrite(&pos, 8, 1, t);
		if (version == 1) {
			fwrite(&hl, 4, 1, t);
			fwrite(host, 1, hl, t);
		} else {
			fwrite(&kind, 4, 1, t);
			fwrite(&len, 4, 1, t);
			fwrite(name, 1, len, t);
		}
	}
	statefs_rest(f, t);
}

/* FROM (KITSTAT6) as TO with its guest clock ADD nanoseconds later: a state saved that much longer after its host's
 * boot, as one from before a reboot is */
static uint64_t statefs_later(const char *from, const char *to, uint64_t add)
{
	FILE *f = fopen(from, "rb"), *t = fopen(to, "wb");
	char head[28], kit[64];
	uint64_t clock;
	statefs_head(f, head, kit);
	memcpy(&clock, head + 16, 8);
	clock += add;
	memcpy(head + 16, &clock, 8);
	statefs_head_put(t, head, kit);
	statefs_rest(f, t);
	return clock;
}

/* FROM (KITSTAT6) as TO, saved by KIT ("": the same) and of VERSION; with SIZED, its first global 4 bytes longer, as a
 * kit whose struct has a field more saves it */
static void statefs_as(const char *from, const char *to, const char *kit, char version, int sized)
{
	FILE *f = fopen(from, "rb"), *t = fopen(to, "wb");
	char head[28], own[64], name[1024];
	uint32_t n, len;
	uint64_t size;
	statefs_head(f, head, own);
	head[7] = version;
	statefs_head_put(t, head, kit[0] ? kit : own);
	if (sized) {
		/* the one file, then the count of the globals and the first one's name and size */
		if (fread(name, 1, 20, f) != 20 || fread(&len, 4, 1, f) != 1 || len >= sizeof name - 20 ||
		    fread(name + 20, 1, len, f) != len)
			exit(1);
		fwrite(name, 1, 20, t);
		fwrite(&len, 4, 1, t);
		fwrite(name + 20, 1, len, t);
		if (fread(&n, 4, 1, f) != 1 || fread(&len, 4, 1, f) != 1 || len >= sizeof name || fread(name, 1, len, f) != len ||
		    fread(&size, 8, 1, f) != 1)
			exit(1);
		fwrite(&n, 4, 1, t);
		fwrite(&len, 4, 1, t);
		fwrite(name, 1, len, t);
		size += 4;
		fwrite(&size, 8, 1, t);
		fwrite("\0\0\0", 1, 4, t);
	}
	statefs_rest(f, t);
}

/* the timebase's ticks at NS nanoseconds (unix.c's host_timebase) */
static uint64_t statefs_ticks(uint64_t ns) { return ns / 1000000000u * 79800000u + ns % 1000000000u * 798u / 10000u; }

void CTIL_N(host_test_statefs)(void)
{
	static const char guest[] = "/dev_hdd0/f.txt";
	int32_t h;
	uint64_t clock, tb;
	statefs_put("statefs/a", "AAAA0123");
	statefs_put("statefs/b", "BBBB4567");
	CTIL_N(setting_put)("FS_ROOT", NULL, "statefs/a");
	memcpy(CTIL_N(mem) + STATEFS_PATH_EA, guest, sizeof guest - 1);
	h = CTIL_N(host_fs_open)(STATEFS_PATH_EA, (uint32_t)(sizeof guest - 1), 0);
	printf("opened %s under statefs/a: handle %d, at %lld\n", guest, h, (long long)CTIL_N(host_fs_seek)((uint32_t)h, 4, 0));
	printf("saved: %d\n", statefs_save("statefs/s6.st"));
	statefs_read(h, "under statefs/a, after the save");
	printf("loaded under statefs/b: %d\n", statefs_load("statefs/s6.st", "statefs/b"));
	statefs_read(h, "the handle, reopened under statefs/b");
	/* a state saved 11.6 days after its host's boot, loaded now: the timebase goes on from its clock */
	clock = statefs_later("statefs/s6.st", "statefs/s6-later.st", UINT64_C(1000000000000000));
	printf("a state saved 1000000 s further into its host's boot, loaded: %d\n", statefs_load("statefs/s6-later.st", "statefs/b"));
	tb = CTIL_N(host_timebase)();
	printf("its timebase %s\n", tb < statefs_ticks(clock) ? "went back" :
	       tb - statefs_ticks(clock) < statefs_ticks(UINT64_C(10000000000)) ? "goes on from the saved clock" :
									   "jumped more than 10 s past the saved clock");
	/* another version, another machine's, another size: each refused before anything changes, so the handle stays under
	   statefs/b, though the load names statefs/a */
	statefs_as("statefs/s6.st", "statefs/s7.st", "", '7', 0);
	printf("a KITSTAT7 state: %d\n", statefs_load("statefs/s7.st", "statefs/a"));
	statefs_as("statefs/s6.st", "statefs/other.st", "ps9.cpu.hle", '6', 0);
	printf("another machine's state: %d\n", statefs_load("statefs/other.st", "statefs/a"));
	statefs_as("statefs/s6.st", "statefs/sized.st", "", '6', 1);
	printf("a state of a kit whose global is longer: %d\n", statefs_load("statefs/sized.st", "statefs/a"));
	statefs_old("statefs/s6.st", "statefs/s5.st", 5, "");
	printf("a KITSTAT5 state: %d\n", statefs_load("statefs/s5.st", "statefs/a"));
	statefs_old("statefs/s6.st", "statefs/s4.st", 4, "");
	printf("a KITSTAT4 state: %d\n", statefs_load("statefs/s4.st", "statefs/a"));
	statefs_old("statefs/s6.st", "statefs/s3.st", 3, "");
	printf("a KITSTAT3 state: %d\n", statefs_load("statefs/s3.st", "statefs/a"));
	statefs_old("statefs/s6.st", "statefs/s2.st", 2, "");
	printf("a KITSTAT2 state: %d\n", statefs_load("statefs/s2.st", "statefs/a"));
	statefs_old("statefs/s6.st", "statefs/s1.st", 1, "statefs/a/dev_hdd0/f.txt");
	printf("a KITSTAT1 state: %d\n", statefs_load("statefs/s1.st", "statefs/a"));
	statefs_read(h, "the handle, as the last state loaded left it");
	if (remove("statefs/b/dev_hdd0/f.txt"))
		printf("cannot remove statefs/b/dev_hdd0/f.txt: %s\n", strerror(errno));
	fflush(stdout);
	printf("loaded under statefs/b with its file gone: %d\n", statefs_load("statefs/s6.st", "statefs/b"));
	statefs_read(h, "the handle");
	/* the wide space (a machine's RAM there: xpsh266's, q35's): a page written before the save comes back, a page
	   written after it is zero again */
	{
		const uint64_t at = UINT64_C(0x2C0001000), later = UINT64_C(0x100000000);
		CTIL_N(host_wmem_reserve)(34);
		memset(CTIL_N(wmem) + at, 0x5A, 4096);
		printf("wide: saved: %d\n", statefs_save("statefs/w.st"));
		memset(CTIL_N(wmem) + at, 0x11, 4096);
		memset(CTIL_N(wmem) + later, 0x22, 4096);
		printf("wide: loaded: %d\n", statefs_load("statefs/w.st", "statefs/b"));
		printf("wide: the page saved %02X..%02X, the page written after the save %02X\n", CTIL_N(wmem)[at],
		       CTIL_N(wmem)[at + 4095], CTIL_N(wmem)[later]);
	}
}
