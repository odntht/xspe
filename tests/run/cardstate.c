/* cardstate.c - what the save state tests of the memory cards ask of the platform (tests/sys/ps2/cardstate.lisp): a
 * file system root of their own, a state saved and loaded, and whether the first card's file is as it was; and what
 * the test of its file asks (cardfile.lisp): a disk that is full, a file that is no card's. MACHINE is 1 or 2, the
 * PlayStation the card is of: it names the folder and the file, so that two tests can run at once (3 the PS2's second
 * test) */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#ifdef _WIN32
#include <direct.h>
#define cardstate_mkdir(p) _mkdir(p)
#else
#include <signal.h>
#include <sys/resource.h>
#define cardstate_mkdir(p) mkdir((p), 0777)
#endif

#include "unix.h"
#include "setting.h" /* the run's settings: FS_ROOT and LOAD_STATE set here as the run sets them */

static uint64_t cardstate_kept;

/* FNV-1a of the file's bytes, 0 when it is not there */
static uint64_t cardstate_sum(const char *path)
{
	FILE *f = fopen(path, "rb");
	uint64_t h = UINT64_C(0xCBF29CE484222325);
	int c;
	if (!f)
		return 0;
	while ((c = fgetc(f)) != EOF)
		h = (h ^ (unsigned)c) * UINT64_C(0x100000001B3);
	fclose(f);
	return h;
}

/* no byte of a file past the first BYTES can be written, as on a disk that is full */
static void cardstate_full(unsigned bytes)
{
#ifndef _WIN32
	struct rlimit r;
	signal(SIGXFSZ, SIG_IGN);
	getrlimit(RLIMIT_FSIZE, &r);
	r.rlim_cur = bytes ? bytes : r.rlim_max;
	setrlimit(RLIMIT_FSIZE, &r);
#else
	(void)bytes;
#endif
}

void CTIL_N(host_test_cardstate)(unsigned machine, unsigned what)
{
	static char root[32], state[32]; /* the settings keep the pointers */
	char dir[48], card[80];
	snprintf(root, sizeof root, "ps%ucards", machine);
	snprintf(state, sizeof state, "ps%ucards.st", machine);
	snprintf(dir, sizeof dir, "%s/ps%u", root, machine == 1 ? 1 : 2);
	snprintf(card, sizeof card, "%s/%s", dir, machine == 1 ? "card1.mcd" : "mcard0.bin");
	switch (what) {
	case 0:
		(void)cardstate_mkdir(root);
		(void)cardstate_mkdir(dir);
		remove(card); /* a file, or the folder of case 8 */
		CTIL_N(setting_put)("FS_ROOT", NULL, root);
		CTIL_N(setting_put)("LOAD_STATE", NULL, state);
		break;
	case 1:
		printf("state saved: %d\n", (int)CTIL_N(host_state_save)());
		break;
	case 2:
		printf("state loaded: %d\n", (int)CTIL_N(host_state_load)());
		break;
	case 3:
		cardstate_kept = cardstate_sum(card);
		break;
	case 5: /* nothing past the first 4 KiB of a file; the test's own output is shorter */
		cardstate_full(4096);
		break;
	case 6:
		cardstate_full(0);
		break;
	case 7: {
		FILE *f = fopen(card, "wb");
		if (f) {
			fputs("not a card", f);
			fclose(f);
		}
		break;
	}
	case 8:
		remove(card);
		(void)cardstate_mkdir(card);
		break;
	case 9: {
		struct stat st;
		if (stat(card, &st) == 0)
			printf("the card's file has %lld bytes\n", (long long)st.st_size);
		else
			printf("the card has no file\n");
		break;
	}
	default:
		printf("the card's file is %s\n", cardstate_sum(card) == cardstate_kept ? "as it was" : "CHANGED");
	}
	fflush(stdout);
}
