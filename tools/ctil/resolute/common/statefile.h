/* statefile.h - a save state's head, and what is said of a state that is not loaded (host_state_save and
 * host_state_load: ../unix/unix.c, ../win32/win32.c). One text and one version for every host.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The head: "KITSTAT" and the version's digit | the kit's name: length u32, bytes (CTIL_KIT_NAME: the machine, its
 * CPU and mode).
 *
 * A player reads these lines: an older kit of the same machine saved the state far more often than another machine's
 * did, and what he fears for is his progress, which the game keeps in files of its own. */
#ifndef CTIL_STATEFILE_H
#define CTIL_STATEFILE_H

#define STATE_VERSION_ASCII 0x36u /* '6' in ASCII */
#define STATE_VERSION '6'
#define STATE_KEPT "and is not loaded; the save files of the game are not touched"

/* the head into F -> 0, or -1 */
static int state_head_put(FILE *f)
{
	static const uint8_t magic[8] = {0x4B, 0x49, 0x54, 0x53, 0x54, 0x41, 0x54, STATE_VERSION_ASCII}; /* "KITSTAT6" ASCII */
	uint32_t len = (uint32_t)strlen(CTIL_KIT_NAME);
	return fwrite(magic, 1, 8, f) == 8 && fwrite(&len, 1, 4, f) == 4 && fwrite(CTIL_KIT_NAME, 1, len, f) == len ? 0 : -1;
}

/* why a state of VERSION, an older one, is not loaded */
static const char *state_version_why(char version)
{
	if (version <= '3')
		return "before 4 a state held none of the thread machinery: its threads, their waits, the clock";
	if (version == '4')
		return "a build of then could leave out memory that was in swap";
	return "before 6 a state did not name its kit";
}

/* the head of the state PATH from F -> 0 when this kit's states have the same, or -1 after saying why not */
static int state_head_get(FILE *f, const char *path)
{
	static const uint8_t prefix[7] = {0x4B, 0x49, 0x54, 0x53, 0x54, 0x41, 0x54}; /* "KITSTAT" ASCII */
	uint8_t magic[8];
	char kit[256];
	uint32_t len;
	if (fread(magic, 1, 8, f) != 8 || memcmp(magic, prefix, 7) || magic[7] < 0x31u || magic[7] > 0x39u) {
		fprintf(stderr, "state: %s is not a save state, and is not loaded\n", path);
		return -1;
	}
	if (magic[7] != STATE_VERSION_ASCII) {
		char vch = (char)ctil_guest_to_host_byte(magic[7]);
		fprintf(stderr, "state: %s was saved by another version of the kit " STATE_KEPT " (it is a KITSTAT%c, this kit "
				"loads KITSTAT%c: %s)\n", path, vch, STATE_VERSION,
			magic[7] < STATE_VERSION_ASCII ? state_version_why(vch) : "a newer kit saved it");
		return -1;
	}
	if (fread(&len, 1, 4, f) != 4 || len >= sizeof kit || fread(kit, 1, len, f) != len) {
		fprintf(stderr, "state: %s ends in its head, and is not loaded\n", path);
		return -1;
	}
	kit[len] = 0;
	if (strcmp(kit, CTIL_KIT_NAME)) {
		fprintf(stderr, "state: %s is another machine's or another mode's and is not loaded (%s saved it, this is %s)\n",
			path, kit, CTIL_KIT_NAME);
		return -1;
	}
	return 0;
}

/* 1 after saying why a state cannot be WHAT ("saved", "loaded") now: LIVE threads of the guest run on host threads, whose
 * places in their code, and what they wait on in the host, no state holds. src/run/machine.lisp refuses by the options
 * before (state-refused-p); this is by what runs, whatever a machine says of itself */
static int state_threads_refused(int live, const char *what)
{
	if (live > 0)
		fprintf(stderr, "state: %d of the guest's threads run on host threads, whose places a state cannot hold: not %s "
				"(run it with --deterministic)\n", live, what);
	return live > 0;
}

/* the state PATH has SIZE bytes of the global NAME, and this kit HERE */
static void state_size_said(const char *path, const char *name, uint64_t size, size_t here)
{
	fprintf(stderr, "state: %s was saved by another version of this machine's kit " STATE_KEPT " (%s has %llu bytes in "
			"it, %llu in this kit)\n", path, name, (unsigned long long)size, (unsigned long long)here);
}

#endif
