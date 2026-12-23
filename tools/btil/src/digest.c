/* ctil: the digest of what an evaluation has read, for a cache of a search's result.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Every input the Lisp can see is noted in order: each file loaded (its bytes), each file opened
 * for reading (its path and bytes) or probed (its path and whether it is there), each environment
 * value read. A digest is SHA-256 (FIPS 180-4) of ctil's own binary, those notes as they stand, and a
 * name the caller gives: two evaluations that read the same things before they ask it get the same
 * digest. The binary counts without the one part that says where it was built, the paths of the Lisp
 * files it loads first (ctil_lisp_paths): their bytes are inputs as loads, so the ctil of another
 * tree built the same from the same sources is the same ctil.
 *
 *   (%input-digest NAME)   -> the digest as 64 hex digits (an error when ctil cannot read its own
 *                            binary: /proc/self/exe, else the path it was started by)
 *   (%cache-read PATH)     -> the whole file PATH as a string, NIL when there is none; not an input
 *                            (NIL under ctil --cache-verify, which runs the search again; with a second
 *                            argument that is not NIL the file all the same, for a caller that checks it)
 *   (%cache-verify-p)      -> T under ctil --cache-verify
 *   (%cache-write PATH STR) -> STR written to PATH through a temporary file renamed over it, so that a
 *                            reader sees the whole file or none; T (nothing written under --cache-verify)
 *   (%form-tag TAG OWNED...) -> T: the top-level form that LOAD evaluates now is TAG's (a string: core's
 *                            REGISTER-INSN gives "isa name"), and may define the symbols OWNED (the
 *                            instruction's function); NIL outside a load
 *   (%form-digest NAME TAG) -> as %INPUT-DIGEST, but of each file loaded with a tagged form only the
 *                            forms that are TAG's or no other tag's: one instruction's digest, which an
 *                            edit of another instruction's form does not change
 *
 * What the Lisp reads from the cache is no input of the digest: a search that ran and one that was
 * read back leave the same notes for what comes after.
 */
#define _POSIX_C_SOURCE 200809L /* rename, getpid: ctil is C99 */
#include "lisp.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32) && !defined(__xspe_cc__)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <process.h>
#else
#include <unistd.h>
#endif
#if (defined(__unix__) || defined(__APPLE__)) && !defined(__xspe_cc__) && !defined(__DJGPP__)
#include <sys/utsname.h>
#define HAVE_UNAME 1
#endif

typedef ctil_sha256 sha256;

static const uint32_t K[64] = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};

static uint32_t ror(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }

void ctil_sha_init(ctil_sha256 *s)
{
	static const uint32_t h0[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
				       0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
	memcpy(s->h, h0, sizeof h0);
	s->n = 0;
	s->used = 0;
}

static void sha_block(sha256 *s, const unsigned char *p)
{
	uint32_t w[64], a, b, c, d, e, f, g, h, t1, t2;
	int i;
	for (i = 0; i < 16; i++)
		w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
	for (; i < 64; i++)
		w[i] = (ror(w[i - 2], 17) ^ ror(w[i - 2], 19) ^ (w[i - 2] >> 10)) + w[i - 7] +
		       (ror(w[i - 15], 7) ^ ror(w[i - 15], 18) ^ (w[i - 15] >> 3)) + w[i - 16];
	a = s->h[0], b = s->h[1], c = s->h[2], d = s->h[3], e = s->h[4], f = s->h[5], g = s->h[6], h = s->h[7];
	for (i = 0; i < 64; i++) {
		t1 = h + (ror(e, 6) ^ ror(e, 11) ^ ror(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i];
		t2 = (ror(a, 2) ^ ror(a, 13) ^ ror(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		h = g, g = f, f = e, e = d + t1, d = c, c = b, b = a, a = t1 + t2;
	}
	s->h[0] += a, s->h[1] += b, s->h[2] += c, s->h[3] += d, s->h[4] += e, s->h[5] += f, s->h[6] += g, s->h[7] += h;
}

void ctil_sha_add(ctil_sha256 *s, const void *data, size_t n)
{
	const unsigned char *p = data;
	s->n += n;
	while (n) {
		size_t k = 64 - s->used < n ? 64 - s->used : n;
		memcpy(s->buf + s->used, p, k);
		s->used += (unsigned)k, p += k, n -= k;
		if (s->used == 64) {
			sha_block(s, s->buf);
			s->used = 0;
		}
	}
}

void ctil_sha_end(ctil_sha256 *s, unsigned char out[32])
{
	uint64_t bits = s->n * 8;
	unsigned char pad = 0x80, len[8];
	int i;
	ctil_sha_add(s, &pad, 1);
	pad = 0;
	while (s->used != 56)
		ctil_sha_add(s, &pad, 1);
	for (i = 0; i < 8; i++)
		len[i] = (unsigned char)(bits >> (56 - 8 * i));
	ctil_sha_add(s, len, 8);
	for (i = 0; i < 8; i++) {
		out[4 * i] = (unsigned char)(s->h[i] >> 24), out[4 * i + 1] = (unsigned char)(s->h[i] >> 16);
		out[4 * i + 2] = (unsigned char)(s->h[i] >> 8), out[4 * i + 3] = (unsigned char)s->h[i];
	}
}

const char *ctil_argv0;

static sha256 inputs; /* every note, in order */
static int inputs_begun;

/* The notes again, kept apart for %FORM-DIGEST: a run of notes between two loads as its digest, and each
 * file loaded as the digest of its bytes and of each of its top-level forms (its bytes from the end of
 * the form before), with the tags the form took (%FORM-TAG), the symbols they own and those it defined
 * (ctil_form_def: a function, a macro, a variable, a property, a value set). */
#define FORM_DEFS 16 /* past these, a form defines too much to own: no tag drops it */
typedef struct {
	unsigned char d[32];
	char **tags;
	int ntags;
	unsigned *owned, ndefs, defs[FORM_DEFS];
	int nowned, shared; /* shared: a definition no tag owns (or past FORM_DEFS) */
} form_note;
typedef struct {
	int load; /* 0: notes between loads (d), 1: a file loaded (d: its bytes; forms) */
	unsigned char d[32];
	form_note *forms;
	size_t nforms, cap;
} seg_note;
static seg_note *segs;
static size_t nsegs, capsegs;
static sha256 plain; /* the notes since the last load */
static int plain_n;
static long cur_seg = -1, cur_form = -1; /* the form LOAD evaluates now */

static void note_into(sha256 *s, const char *kind, const void *a, size_t na, const void *b, size_t nb)
{
	uint64_t len[2];
	len[0] = na, len[1] = nb;
	ctil_sha_add(s, kind, strlen(kind) + 1);
	ctil_sha_add(s, len, sizeof len);
	ctil_sha_add(s, a, na);
	ctil_sha_add(s, b, nb);
}

static seg_note *push_seg(int load)
{
	seg_note *g;
	if (nsegs == capsegs) {
		seg_note *q = realloc(segs, (capsegs = capsegs ? 2 * capsegs : 256) * sizeof *segs);
		if (!q)
			ctil_error(ABSENT, "%%form-digest: no memory for the notes of %lu files", (unsigned long)nsegs);
		segs = q;
	}
	g = &segs[nsegs++];
	memset(g, 0, sizeof *g);
	g->load = load;
	return g;
}

/* the notes since the last load, as a segment of their own */
static void flush_plain(void)
{
	if (plain_n) {
		ctil_sha_end(&plain, push_seg(0)->d);
		plain_n = 0;
	}
}

/* a note: its kind, then each part's length and bytes, so that no two notes read alike */
void ctil_note_input(const char *kind, const void *a, size_t na, const void *b, size_t nb)
{
	if (!inputs_begun) {
		ctil_sha_init(&inputs);
		inputs_begun = 1;
	}
	note_into(&inputs, kind, a, na, b, nb);
	if (!plain_n)
		ctil_sha_init(&plain);
	plain_n++;
	note_into(&plain, kind, a, na, b, nb);
}

long ctil_form_begin(long seg, const void *bytes, size_t n)
{
	long prev = cur_seg < 0 ? -1 : cur_seg * 0x100000L + cur_form;
	seg_note *g;
	form_note *f;
	sha256 s;
	if (seg < 0 || (size_t)seg >= nsegs)
		return prev;
	g = &segs[seg];
	if (g->nforms == g->cap) {
		form_note *q = realloc(g->forms, (g->cap = g->cap ? 2 * g->cap : 64) * sizeof *g->forms);
		if (!q)
			ctil_error(ABSENT, "%%form-digest: no memory for the notes of a file's %lu forms",
				   (unsigned long)g->nforms);
		g->forms = q;
	}
	f = &g->forms[g->nforms];
	memset(f, 0, sizeof *f);
	ctil_sha_init(&s);
	ctil_sha_add(&s, bytes, n);
	ctil_sha_end(&s, f->d);
	cur_seg = seg, cur_form = (long)g->nforms++;
	return prev;
}

void ctil_form_end(long prev)
{
	cur_seg = prev < 0 ? -1 : prev / 0x100000L;
	cur_form = prev < 0 ? -1 : prev % 0x100000L;
}

long ctil_form_seg(void) { return nsegs ? (long)nsegs - 1 : -1; }

static form_note *cur_note(void)
{
	if (cur_seg < 0 || (size_t)cur_seg >= nsegs || cur_form < 0 || (size_t)cur_form >= segs[cur_seg].nforms)
		return NULL;
	return &segs[cur_seg].forms[cur_form];
}

void ctil_form_def(L sym)
{
	form_note *f = cur_note();
	unsigned id, i;
	if (!f || f->shared || !SYMBOLP(sym))
		return;
	id = SYM_ID(sym);
	for (i = 0; i < f->ndefs; i++)
		if (f->defs[i] == id)
			return;
	if (f->ndefs == FORM_DEFS)
		f->shared = 1;
	else
		f->defs[f->ndefs++] = id;
}

/* does form F hold a definition no tag of it owns? */
static int form_shared(const form_note *f)
{
	unsigned i;
	int k;
	if (f->shared)
		return 1;
	for (i = 0; i < f->ndefs; i++) {
		for (k = 0; k < f->nowned && f->owned[k] != f->defs[i]; k++)
			;
		if (k == f->nowned)
			return 1;
	}
	return 0;
}

/* the whole of FILE in a buffer of its own (*N its length), NULL when it cannot be read */
unsigned char *ctil_read_whole(const char *path, size_t *n)
{
	FILE *f = fopen(path, "rb");
	unsigned char *p = NULL;
	size_t cap = 0, k;
	*n = 0;
	if (!f)
		return NULL;
	for (;;) {
		if (*n == cap) {
			unsigned char *q = realloc(p, cap = cap ? 2 * cap : 1 << 20);
			if (!q) {
				free(p);
				fclose(f);
				return NULL;
			}
			p = q;
		}
		k = fread(p + *n, 1, cap - *n, f);
		*n += k;
		if (k == 0)
			break;
	}
	if (ferror(f)) {
		free(p);
		p = NULL;
	}
	fclose(f);
	return p;
}

void ctil_sha_hex(const unsigned char d[32], char hex[65])
{
	int i;
	for (i = 0; i < 32; i++)
		sprintf(hex + 2 * i, "%02x", d[i]);
}

static void bytes_hex(const void *p, size_t n, char hex[65])
{
	sha256 s;
	unsigned char d[32];
	ctil_sha_init(&s);
	ctil_sha_add(&s, p, n);
	ctil_sha_end(&s, d);
	ctil_sha_hex(d, hex);
}

/* Each input is noted twice: in the digest's notes, and for the run cache (runcache.c), which keeps
 * what the Lisp read besides the files ctil was started with, by name, to ask it again. */

static const char *ctil_src_root(void)
{
	static int known;
	static char root[CTIL_LISP_PATH_MAX];
	if (!known) {
		static const char suffix[] = "/tools/ctil/lisp/prelude.lisp";
		const size_t slen = sizeof suffix - 1;
		size_t n = 0;
		char tmp[CTIL_LISP_PATH_MAX];
		const char *p = ctil_lisp_paths[0];
		while (p[n] && n + 1 < sizeof tmp) {
			tmp[n] = p[n] == '\\' ? '/' : p[n];
			n++;
		}
		tmp[n] = 0;
		if (!p[n] && n > slen && !strcmp(tmp + n - slen, suffix)) {
			memcpy(root, tmp, n - slen);
			root[n - slen] = 0;
			known = 1;
		} else {
			known = -1;
		}
	}
	return known > 0 ? root : NULL;
}

static int char_path_eq(char a, char b)
{
	if (a == '\\')
		a = '/';
	if (b == '\\')
		b = '/';
#ifdef _WIN32
	if (a >= 'A' && a <= 'Z')
		a = (char)(a - 'A' + 'a');
	if (b >= 'A' && b <= 'Z')
		b = (char)(b - 'A' + 'a');
#endif
	return a == b;
}

const char *ctil_canon_path(const char *path, char *buf, size_t cap)
{
	const char *root = ctil_src_root();
	size_t rlen, i, pos;
	if (!path || !buf || cap < 6 || !root)
		return path;
	rlen = strlen(root);
	for (i = 0; i < rlen; i++) {
		if (!path[i] || !char_path_eq(path[i], root[i]))
			return path;
	}
	if (path[rlen] == '\0') {
		snprintf(buf, cap, "$SRC");
		return buf;
	}
	if (path[rlen] != '/' && path[rlen] != '\\')
		return path;
	i = rlen + 1;
	while (path[i] == '/' || path[i] == '\\')
		i++;
	if (path[i] == '\0') {
		snprintf(buf, cap, "$SRC");
		return buf;
	}
	if (4 + 1 + strlen(path + i) + 1 > cap)
		return path;
	memcpy(buf, "$SRC/", 5);
	pos = 5;
	for (; path[i]; i++)
		buf[pos++] = path[i] == '\\' ? '/' : path[i];
	buf[pos] = 0;
	return buf;
}

const char *ctil_canon_file_path(const char *path, char *buf, size_t cap)
{
	const char *c = ctil_canon_path(path, buf, cap);
	if (c != path)
		return c;
#ifdef _WIN32
	if (path && buf && cap > 0 && !(path[0] == '\\' && path[1] == '\\')) {
		size_t n = strlen(path), i;
		if (n + 1 <= cap) {
			for (i = 0; i < n; i++)
				buf[i] = path[i] == '\\' ? '/' : path[i];
			if (n >= 2 && buf[1] == ':' && buf[0] >= 'A' && buf[0] <= 'Z')
				buf[0] = (char)(buf[0] - 'A' + 'a');
			buf[n] = 0;
			return buf;
		}
	}
#endif
	return path;
}

const char *ctil_uncanon_path(const char *path, char *buf, size_t cap)
{
	const char *root = ctil_src_root();
	if (!path || !buf || !cap || !root)
		return path;
	if (!strcmp(path, "$SRC"))
		return root;
	if (!strncmp(path, "$SRC/", 5)) {
		if ((size_t)snprintf(buf, cap, "%s/%s", root, path + 5) < cap)
			return buf;
	}
	return path;
}

void ctil_note_load(const char *path, const void *bytes, size_t n)
{
	sha256 s;
	if (!inputs_begun) {
		ctil_sha_init(&inputs);
		inputs_begun = 1;
	}
	note_into(&inputs, "load", "", 0, bytes, n);
	flush_plain();
	ctil_sha_init(&s);
	note_into(&s, "load", "", 0, bytes, n);
	ctil_sha_end(&s, push_seg(1)->d);
	if (runcache_notes()) {
		char hex[65];
		bytes_hex(bytes, n, hex);
		runcache_note_load(path, bytes, n, hex);
	}
}

void ctil_note_file(const char *path)
{
	size_t n;
	unsigned char *p = ctil_read_whole(path, &n);
	char hex[65], cbuf[CTIL_LISP_PATH_MAX];
	const char *canon = ctil_canon_file_path(path, cbuf, sizeof cbuf);
	if (p)
		ctil_note_input("file", canon, strlen(canon), p, n);
	else
		ctil_note_input("no file", canon, strlen(canon), "", 0);
	if (runcache_notes()) {
		if (p)
			bytes_hex(p, n, hex);
		runcache_note("file", canon, p ? hex : "none");
	}
	free(p);
}

void ctil_note_probe(const char *path, int there)
{
	char cbuf[CTIL_LISP_PATH_MAX];
	const char *canon = ctil_canon_file_path(path, cbuf, sizeof cbuf);
	ctil_note_input(there ? "probe there" : "probe missing", canon, strlen(canon), "", 0);
	if (runcache_notes())
		runcache_note("probe", canon, there ? "there" : "missing");
}

/* whether NAME's value, one for the whole run, is in the notes already: a search that ran has read settings that one a
 * cache gave back has not, and what comes after both must have one name (CTIL_SETTINGS_NOTED: past it, noted again) */
static int setting_noted(const char *name)
{
	enum { CTIL_SETTINGS_NOTED = 128 };
	static char *noted[CTIL_SETTINGS_NOTED];
	static size_t n;
	size_t i, len = strlen(name) + 1;
	for (i = 0; i < n; i++)
		if (!strcmp(noted[i], name))
			return 1;
	if (n < CTIL_SETTINGS_NOTED && (noted[n] = malloc(len)))
		memcpy(noted[n++], name, len);
	return 0;
}

/* plan-set and plan-set-out (src/core/bits.lisp) are inputs of the run and of no search: what a set gives has the
 * set's own words in its name */
void ctil_note_setting(const char *name, const char *value)
{
	char hex[65];
	int input = strcmp(name, "plan-set") && strcmp(name, "plan-set-out") && !setting_noted(name);
	if (!strcmp(name, "search-cache")) {
		const char *mode = (value && *value) ? "on" : "off";
		if (input)
			ctil_note_input("set", name, strlen(name), mode, strlen(mode));
		if (runcache_notes()) {
			bytes_hex(mode, strlen(mode), hex);
			runcache_note("set", name, hex);
		}
		return;
	}
	{
		char cbuf[CTIL_LISP_PATH_MAX];
		const char *canon = value ? ctil_canon_path(value, cbuf, sizeof cbuf) : NULL;
		if (input)
			ctil_note_input(canon ? "set" : "no set", name, strlen(name), canon ? canon : "",
					canon ? strlen(canon) : 0);
		if (runcache_notes()) {
			if (canon)
				bytes_hex(canon, strlen(canon), hex);
			runcache_note("set", name, canon ? hex : "none");
		}
	}
}

static uint16_t rd16(const unsigned char *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t rd32(const unsigned char *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

/* an ELF word of W bytes (2, 4 or 8) at P, in the file's byte order (BE: big-endian) */
static uint64_t elf_rd(const unsigned char *p, int w, int be)
{
	uint64_t v = 0;
	int i;
	for (i = 0; i < w; i++)
		v |= (uint64_t)p[be ? w - 1 - i : i] << (8 * i);
	return v;
}

static int is_dwarf_section(const char *name, size_t max_len)
{
	size_t len = 0;
	while (len < max_len && name[len])
		len++;
	if (len == max_len && name[len - 1] != 0)
		return 0;
	return (len >= 7 && !memcmp(name, ".debug_", 7)) || (len >= 8 && !memcmp(name, ".zdebug_", 8));
}

/* Clear the GNU build-id and DWARF debug sections of the ELF binary P (N bytes): the linker's hash
 * of the whole file, and compilation-dir / source-path debug records from RelWithDebInfo, so builds
 * from different worktrees share the same self-digest. Anything not well-formed ELF is left untouched. */
static void elf_clear_build_id(unsigned char *p, size_t n)
{
	int w, be;
	uint64_t phoff, phent, phnum, shoff, shent, shnum, shstr, k;
	if (n < 0x34 || memcmp(p, "\177ELF", 4) || (p[4] != 1 && p[4] != 2) || (p[5] != 1 && p[5] != 2))
		return;
	w = p[4] == 2 ? 8 : 4;
	be = p[5] == 2;
	if (w == 8 && n < 0x40)
		return;
	phoff = elf_rd(p + (w == 8 ? 0x20 : 0x1c), w, be);
	phent = elf_rd(p + (w == 8 ? 0x36 : 0x2a), 2, be);
	phnum = elf_rd(p + (w == 8 ? 0x38 : 0x2c), 2, be);
	if (phent >= (w == 8 ? 0x38u : 0x20u) && phoff <= n && phnum <= (n - phoff) / phent) {
		for (k = 0; k < phnum; k++) {
			const unsigned char *ph = p + phoff + k * phent;
			uint64_t off, size, align, at;
			if (elf_rd(ph, 4, be) != 4) /* PT_NOTE */
				continue;
			off = elf_rd(ph + (w == 8 ? 0x08 : 0x04), w, be);
			size = elf_rd(ph + (w == 8 ? 0x20 : 0x10), w, be);
			align = elf_rd(ph + (w == 8 ? 0x30 : 0x1c), w, be) == 8 ? 8 : 4;
			if (off > n || size > n - off)
				continue;
			for (at = 0; at + 12 <= size;) {
				unsigned char *nt = p + off + at;
				uint64_t namesz = elf_rd(nt, 4, be), descsz = elf_rd(nt + 4, 4, be),
					 type = elf_rd(nt + 8, 4, be);
				uint64_t name_end = 12 + ((namesz + align - 1) & ~(align - 1));
				uint64_t desc_end = name_end + ((descsz + align - 1) & ~(align - 1));
				if (desc_end > size - at)
					break;
				if (type == 3 && namesz == 4 && !memcmp(nt + 12, "GNU", 4))
					memset(nt + name_end, 0, (size_t)descsz);
				at += desc_end;
			}
		}
	}
	shoff = elf_rd(p + (w == 8 ? 0x28 : 0x20), w, be);
	shent = elf_rd(p + (w == 8 ? 0x3a : 0x2e), 2, be);
	shnum = elf_rd(p + (w == 8 ? 0x3c : 0x30), 2, be);
	shstr = elf_rd(p + (w == 8 ? 0x3e : 0x32), 2, be);
	if (shent >= (w == 8 ? 64u : 40u) && shoff <= n && shnum <= (n - shoff) / shent && shstr < shnum) {
		const unsigned char *str_sh = p + shoff + shstr * shent;
		uint64_t str_off = elf_rd(str_sh + (w == 8 ? 0x18 : 0x10), w, be);
		uint64_t str_sz = elf_rd(str_sh + (w == 8 ? 0x20 : 0x14), w, be);
		if (str_off <= n && str_sz <= n - str_off) {
			for (k = 0; k < shnum; k++) {
				const unsigned char *sh = p + shoff + k * shent;
				uint64_t stype = elf_rd(sh + 4, 4, be);
				uint64_t sname = elf_rd(sh, 4, be);
				uint64_t soff = elf_rd(sh + (w == 8 ? 0x18 : 0x10), w, be);
				uint64_t ssz = elf_rd(sh + (w == 8 ? 0x20 : 0x14), w, be);
				if (stype == 8 || sname >= str_sz) /* SHT_NOBITS or bad name */
					continue;
				if (is_dwarf_section((const char *)(p + str_off + sname), (size_t)(str_sz - sname)) &&
				    soff <= n && ssz <= n - soff)
					memset(p + soff, 0, (size_t)ssz);
			}
		}
	}
}

static void pe_clear_metadata(unsigned char *p, size_t n)
{
	uint32_t pe, sym, nsym;
	uint16_t nsec, opt, k;
	size_t sec_off, str_off = 0, str_sz = 0, sym_end = 0;
	if (n < 0x40 || p[0] != 'M' || p[1] != 'Z')
		return;
	pe = rd32(p + 0x3c);
	if (pe > n - 24 || memcmp(p + pe, "PE\0\0", 4))
		return;
	nsec = rd16(p + pe + 6);
	sym = rd32(p + pe + 12), nsym = rd32(p + pe + 16);
	opt = rd16(p + pe + 20);
	memset(p + pe + 8, 0, 4); /* COFF TimeDateStamp */
	if (opt >= 68 && (size_t)pe + 24 + opt <= n) {
		uint16_t magic = rd16(p + pe + 24);
		if (magic == 0x10b || magic == 0x20b)
			memset(p + pe + 24 + 64, 0, 4); /* PE CheckSum */
	}
	if (sym && nsym && (size_t)sym >= (size_t)pe + 24 + opt && (size_t)sym <= n &&
	    (size_t)nsym <= (n - sym) / 18) {
		sym_end = (size_t)sym + (size_t)nsym * 18;
		if (sym_end + 4 <= n) {
			uint32_t ssz = rd32(p + sym_end);
			if (ssz >= 4 && (size_t)ssz <= n - sym_end) {
				str_off = sym_end;
				str_sz = ssz;
				sym_end += ssz;
			} else {
				sym_end += 4;
			}
		}
	}
	sec_off = (size_t)pe + 24 + opt;
	if (sec_off <= n && (size_t)nsec <= (n - sec_off) / 40) {
		for (k = 0; k < nsec; k++) {
			const unsigned char *sh = p + sec_off + (size_t)k * 40;
			char nbuf[9];
			const char *sname = NULL;
			size_t smax = 0;
			if (sh[0] == '/' && str_sz >= 4) {
				size_t off = 0, j;
				int ok = 0;
				for (j = 1; j < 8 && sh[j] >= '0' && sh[j] <= '9'; j++) {
					off = off * 10 + (size_t)(sh[j] - '0');
					ok = 1;
				}
				if (ok && (j == 8 || sh[j] == 0) && off >= 4 && off < str_sz) {
					sname = (const char *)(p + str_off + off);
					smax = str_sz - off;
				}
			} else {
				memcpy(nbuf, sh, 8);
				nbuf[8] = 0;
				sname = nbuf;
				smax = 9;
			}
			if (sname && is_dwarf_section(sname, smax)) {
				uint32_t rsz = rd32(sh + 16), rptr = rd32(sh + 20);
				if (rptr && rsz && (size_t)rptr >= sec_off && (size_t)rptr <= n &&
				    (size_t)rsz <= n - rptr)
					memset(p + rptr, 0, rsz);
			}
		}
	}
	if (sym_end > sym)
		memset(p + sym, 0, sym_end - sym);
}

/* SHA-256 of ctil's own binary, the bytes of ctil_lisp_paths (paths.c) in it as zeros; 0 when ctil
 * cannot read it. A binary that does not hold those bytes once (packed, or another file at the path
 * ctil was started by) counts whole. On PE binaries (Windows), also clear COFF TimeDateStamp, PE
 * CheckSum, and the trailing COFF symbol/string table (whose .rdata CRC varies with ctil_lisp_paths).
 * On ELF binaries, also clear the GNU build-id, the linker's hash of the whole file. */
int ctil_self_digest(unsigned char out[32])
{
	static int known; /* 0 not read yet, 1 read, -1 cannot be read */
	static unsigned char digest[32];
	if (!known) {
		size_t n, i, at = 0, found = 0;
		const size_t field = sizeof ctil_lisp_paths;
		unsigned char *p = ctil_read_whole("/proc/self/exe", &n);
#if defined(_WIN32) && !defined(__xspe_cc__)
		if (!p) {
			char exe[4096];
			DWORD m = GetModuleFileNameA(NULL, exe, sizeof exe);
			if (m > 0 && m < sizeof exe)
				p = ctil_read_whole(exe, &n);
		}
#endif
		if (!p && ctil_argv0 && (strchr(ctil_argv0, '/') || strchr(ctil_argv0, '\\')))
			p = ctil_read_whole(ctil_argv0, &n);
		if (p) {
			sha256 s;
			for (i = 0; i + field <= n; i++)
				if (p[i] == (unsigned char)ctil_lisp_paths[0][0] && !memcmp(p + i, ctil_lisp_paths, field)) {
					at = i;
					found++;
				}
			if (found == 1) {
				memset(p + at, 0, field);
				elf_clear_build_id(p, n);
				pe_clear_metadata(p, n);
			}
			ctil_sha_init(&s);
			ctil_sha_add(&s, p, n);
			ctil_sha_end(&s, digest);
			known = 1;
			free(p);
		} else
			known = -1;
	}
	if (known > 0)
		memcpy(out, digest, 32);
	return known > 0;
}

/* what names ctil in a search's key: its sources' digest, the same on every machine for one commit; the binary's own
 * where the build gives none. 0 when there is neither */
static int ctil_id_add(sha256 *s)
{
	unsigned char self[32];
	if (ctil_sources_id[0]) {
		ctil_sha_add(s, ctil_sources_id, strlen(ctil_sources_id));
		return 1;
	}
	if (!ctil_self_digest(self))
		return 0;
	ctil_sha_add(s, self, sizeof self);
	return 1;
}

#define DEF(name) static L name(L args, L form)
#define A0 car(args)
#define A1 car(cdr(args))

static const char *string_arg(L x, size_t *n, L form)
{
	if (!STRP(x))
		ctil_error(form, "%s is not a string", print_to_string(x, 1));
	*n = STR_N(x);
	return STR_P(x);
}

DEF(p_input_digest)
{
	size_t nn;
	const char *name = string_arg(A0, &nn, form);
	sha256 s;
	unsigned char d[32];
	char hex[65];
	if (!inputs_begun) {
		ctil_sha_init(&inputs);
		inputs_begun = 1;
	}
	s = inputs; /* the notes go on after this digest */
	if (!ctil_id_add(&s))
		ctil_error(form, "%%input-digest: ctil cannot read its own binary (/proc/self/exe, nor %s): no digest for %.*s",
			   ctil_argv0 ? ctil_argv0 : "a path it was started by", (int)nn, name);
	ctil_sha_add(&s, name, nn);
	ctil_sha_end(&s, d);
	ctil_sha_hex(d, hex);
	return mk_str(hex, 64);
}

/* (%ctil-build) -> what wrote an entry of the search cache, for whoever finds another answer than it holds: the first 16
 * digits of ctil's own binary's digest, then the system and the processor. Not the machine's name: entries travel */
DEF(p_ctil_build)
{
	unsigned char self[32];
	char hex[65], s[160];
	(void)args;
	if (!ctil_self_digest(self))
		ctil_error(form, "%%ctil-build: ctil cannot read its own binary (/proc/self/exe, nor %s)",
			   ctil_argv0 ? ctil_argv0 : "a path it was started by");
	ctil_sha_hex(self, hex);
#ifdef HAVE_UNAME
	{
		struct utsname u;
		if (uname(&u) == 0) {
			snprintf(s, sizeof s, "%.16s %.60s %.60s", hex, u.sysname, u.machine);
			return mk_str(s, strlen(s));
		}
	}
#endif
	snprintf(s, sizeof s, "%.16s", hex);
	return mk_str(s, strlen(s));
}

DEF(p_form_tag)
{
	size_t n;
	const char *tag = string_arg(A0, &n, form);
	form_note *f = cur_note();
	L p;
	char *t;
	if (!f)
		return NIL;
	t = malloc(n + 1);
	if (!t || !(f->tags = realloc(f->tags, (size_t)(f->ntags + 1) * sizeof *f->tags)))
		ctil_error(form, "%%form-tag: no memory for the tag %.*s", (int)n, tag);
	memcpy(t, tag, n);
	t[n] = 0;
	f->tags[f->ntags++] = t;
	for (p = CDR(args); CONSP(p); p = CDR(p)) {
		if (!SYMBOLP(CAR(p)))
			ctil_error(form, "%%form-tag: %s is not a symbol", print_to_string(CAR(p), 1));
		if (!(f->owned = realloc(f->owned, (size_t)(f->nowned + 1) * sizeof *f->owned)))
			ctil_error(form, "%%form-tag: no memory for the symbols of %.*s", (int)n, tag);
		f->owned[f->nowned++] = SYM_ID(CAR(p));
	}
	return T;
}

/* is form F out of TAG's digest: another tag's, and no definition of it shared? */
static int form_other(const form_note *f, const char *tag, size_t n)
{
	int k;
	if (!f->ntags)
		return 0;
	for (k = 0; k < f->ntags; k++)
		if (strlen(f->tags[k]) == n && !memcmp(f->tags[k], tag, n))
			return 0;
	return !form_shared(f);
}

DEF(p_form_digest)
{
	size_t nn, nt, i, j;
	const char *name = string_arg(A0, &nn, form);
	const char *tag = string_arg(A1, &nt, form);
	sha256 s, t;
	unsigned char d[32];
	char hex[65];
	uint64_t kept;
	ctil_sha_init(&s);
	ctil_sha_add(&s, "form digest", 12);
	for (i = 0; i < nsegs; i++) {
		const seg_note *g = &segs[i];
		int tagged = 0;
		for (j = 0; j < g->nforms && !tagged; j++)
			tagged = g->forms[j].ntags > 0;
		if (!tagged) {
			ctil_sha_add(&s, g->load ? "L" : "N", 1);
			ctil_sha_add(&s, g->d, 32);
			continue;
		}
		/* the forms kept, each with how many were kept before it: where it stands among them */
		ctil_sha_add(&s, "F", 1);
		for (j = 0, kept = 0; j < g->nforms; j++)
			if (!form_other(&g->forms[j], tag, nt)) {
				ctil_sha_add(&s, &kept, sizeof kept);
				ctil_sha_add(&s, g->forms[j].d, 32);
				kept++;
			}
		ctil_sha_add(&s, &kept, sizeof kept);
	}
	if (plain_n) {
		t = plain;
		ctil_sha_end(&t, d);
		ctil_sha_add(&s, "N", 1);
		ctil_sha_add(&s, d, 32);
	}
	if (!ctil_id_add(&s))
		ctil_error(form, "%%form-digest: ctil cannot read its own binary (/proc/self/exe, nor %s): no digest for %.*s",
			   ctil_argv0 ? ctil_argv0 : "a path it was started by", (int)nn, name);
	ctil_sha_add(&s, tag, nt);
	ctil_sha_add(&s, "", 1);
	ctil_sha_add(&s, name, nn);
	ctil_sha_end(&s, d);
	ctil_sha_hex(d, hex);
	return mk_str(hex, 64);
}

DEF(p_cache_read)
{
	size_t plen, n = 0;
	const char *path = string_arg(A0, &plen, form);
	unsigned char *p = NULL;
	L r;
	if (ctil_cache_verify && (!CONSP(CDR(args)) || A1 == NIL))
		return NIL; /* the search runs again, and its result is held to the kept run's */
	if (!worker_replay_cache_read(&p, &n)) {
		p = ctil_read_whole(path, &n);
		worker_record_cache_read(p, n);
	}
	if (!p)
		return NIL;
	runcache_search_hit(path);
	r = mk_str((const char *)p, n);
	free(p);
	return r;
}

DEF(p_cache_verify_p)
{
	(void)args, (void)form;
	return BOOL(ctil_cache_verify);
}

DEF(p_cache_write)
{
	size_t plen, n;
	const char *path = string_arg(A0, &plen, form);
	const char *text = string_arg(A1, &n, form);
	char *tmp;
	FILE *f;
	if (worker_in_replay() || ctil_cache_verify)
		return T;
	tmp = malloc(plen + 32);
	if (!tmp)
		ctil_error(form, "%%cache-write: no memory for the name of %s's temporary file", path);
#if defined(_WIN32) && !defined(__xspe_cc__)
	sprintf(tmp, "%s.%ld.tmp", path, (long)_getpid());
#else
	sprintf(tmp, "%s.%ld.tmp", path, (long)getpid());
#endif
	f = fopen(tmp, "wb");
	if (!f || fwrite(text, 1, n, f) != n || fclose(f) != 0) {
		if (f)
			remove(tmp);
		ctil_error(form, "%%cache-write: cannot write %s", tmp);
	}
#if defined(_WIN32) && !defined(__xspe_cc__)
	if (!MoveFileExA(tmp, path, MOVEFILE_REPLACE_EXISTING)) {
		remove(tmp);
		ctil_error(form, "%%cache-write: cannot rename %s to %s", tmp, path);
	}
#else
	if (rename(tmp, path) != 0) {
		remove(tmp);
		ctil_error(form, "%%cache-write: cannot rename %s to %s", tmp, path);
	}
#endif
	free(tmp);
	return T;
}

void digest_init(void)
{
	defprim("%INPUT-DIGEST", p_input_digest, 1, 1);
	defprim("%CTIL-BUILD", p_ctil_build, 0, 0);
	defprim("%CACHE-READ", p_cache_read, 1, 2);
	defprim("%CACHE-VERIFY-P", p_cache_verify_p, 0, 0);
	defprim("%CACHE-WRITE", p_cache_write, 2, 2);
	defprim("%FORM-TAG", p_form_tag, 1, -1);
	defprim("%FORM-DIGEST", p_form_digest, 2, 2);
}
