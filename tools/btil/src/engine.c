/* engine.c - the evaluator's side of the engines: ctil's own parts written in the static subset, lowered into
 * ctil and run as C in place of their Lisp (docs/ctil.md, "Engines").
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 *   (%engine 'name)  at the end of the file that defines engine NAME's entries (define-engine-entry): the
 *                    evaluator runs them as the C this ctil was built with, from now on, when that file is
 *                    byte for byte the one the C was lowered from (its SHA-256): -> T. NIL when this ctil
 *                    has no such engine (the first stage, built without any), or when the file is another,
 *                    which is said on stderr: its entries then run as the Lisp they are. Either way the
 *                    file is the engine's, for ctil --emit --engine NAME (lower.c).
 *
 *   (%engine-digest 'entry n)  SHA-256, in hex, of the numbers ENTRY gives for 0 to N - 1 (an entry of one
 *                    unsigned argument, run as C), of the C its engine was lowered to and of what compiled that C:
 *                    the name of an answer of the engine's that depends on those numbers alone, for a cache that
 *                    outlives this ctil. NIL when the entry runs as Lisp (no engine, another file, %NATIVES off)
 *                    or the build did not say what compiled it (CTIL_ENGINE_BUILD).
 *
 * An entry's C runs through builtin.c's natives (%NATIVES turns them all off, as tests do to compare), for the
 * definition it was made from: a later definition of the name runs as written. Each argument must be an
 * integer of the entry's declared type, else the call is an error that names the value and the type.
 */
#include "engine.h"
#include "lisp.h"
#include "value.h"

#include <stdlib.h>
#include <string.h>

#define DEF(name) static L name(L args, L form)
#define A0 car(args)
#define A1 car(cdr(args))

/* an entry run as C: its Lisp definition (kept, so that its handle names no other function) -> the entry */
#define ENGINE_SLOTS 1024
static struct {
	L def;
	const struct ctil_engine *engine;
	const struct ctil_engine_entry *entry;
} slots[ENGINE_SLOTS];
static int slots_used;
static unsigned found;       /* the slot engine_native found, which engine_call runs next */
static L call_form = ABSENT; /* the form of the entry's call that runs, for its trap */

static unsigned slot_of(L def) { return (unsigned)((def * 2654435761u) >> 22) & (ENGINE_SLOTS - 1); }

static const char *type_name(int t)
{
	static char buf[2][32];
	static int at;
	at ^= 1;
	snprintf(buf[at], sizeof buf[at], "(%s-byte %d)", t < 0 ? "signed" : "unsigned", t < 0 ? -t : t);
	return buf[at];
}

/* argument I of entry E, X, as its 64-bit two's complement */
static uint64_t arg_word(const struct ctil_engine_entry *e, int i, L x, L form)
{
	int t = e->args[i], bits = t < 0 ? -t : t;
	iv v;
	if (ctil_is_imm(x)) { /* the common case, 0 to 2^31 - 1, without a 512-bit value */
		int64_t w = ctil_imm_decode(x);
		if (bits >= 32 || (t > 0 && (w >> bits) == 0) || (t < 0 && w < (INT64_C(1) << (bits - 1))))
			return (uint64_t)w;
		ctil_error(form, "%s: argument %d is %s, not of the entry's type %s", e->name, i + 1, print_to_string(x, 1),
			   type_name(t));
	}
	if (!INTP(x))
		ctil_error(form, "%s: argument %d is %s, not an integer: the entry takes %s", e->name, i + 1,
			   print_to_string(x, 1), type_name(t));
	v = int_iv(x);
	if (t > 0) {
		if (iv_negp(v) || !iv_fits_u64(v) || (bits < 64 && (iv_lo(v) >> bits) != 0))
			ctil_error(form, "%s: argument %d is %s, not of the entry's type %s", e->name, i + 1, print_to_string(x, 1),
				   type_name(t));
		return iv_lo(v);
	}
	if (!iv_fits_i64(v) ||
	    (bits < 64 && (iv_to_i64(v) < -(INT64_C(1) << (bits - 1)) || iv_to_i64(v) >= (INT64_C(1) << (bits - 1)))))
		ctil_error(form, "%s: argument %d is %s, not of the entry's type %s", e->name, i + 1, print_to_string(x, 1),
			   type_name(t));
	return (uint64_t)iv_to_i64(v);
}

static L engine_call(L fn, L args, L form)
{
	const struct ctil_engine_entry *e = slots[found].entry;
	uint64_t a[CTIL_ENGINE_ARGS], r;
	L p, saved = call_form;
	int i;
	(void)fn;
	for (i = 0, p = args; CONSP(p) && i < e->nargs; p = CDR(p), i++)
		a[i] = arg_word(e, i, CAR(p), form);
	if (i != e->nargs || CONSP(p))
		ctil_error(form, "%s: called with %d arguments; the entry takes %d", e->name, list_length(args), e->nargs);
	call_form = form;
	r = e->call(a);
	call_form = saved;
	if (r <= (uint64_t)CTIL_IMM_MAX) /* a signed result below 0 is past it, as a 64-bit word */
		return ctil_imm_encode((int64_t)r);
	if (e->ret < 0)
		return mk_int64(ctil_engine_signed(r));
	return r <= (uint64_t)INT64_MAX ? mk_int64((int64_t)r) : mk_int(iv_from_u64(r));
}

native_fn engine_native(L fn)
{
	unsigned h;
	if (!slots_used)
		return NULL;
	for (h = slot_of(fn); slots[h].entry; h = (h + 1) & (ENGINE_SLOTS - 1))
		if (slots[h].def == fn) {
			found = h;
			return engine_call;
		}
	return NULL;
}

void ctil_engine_trap(const char *engine, const char *what, const char *where)
{
	L form;
	ctil_engine_pool_trap(engine, what, where); /* in an iteration on the pool: it ends the iteration */
	form = call_form;
	call_form = ABSENT;
	ctil_error(form, "engine %s: %s (%s)", engine, what, where);
	abort(); /* ctil_error does not return */
}

/* the file that called (%engine 'NAME) last, for each name: where the engine's entries are, which ctil --emit
 * --engine lowers and takes the SHA-256 of */
#define ENGINE_NAMES 64
static struct {
	char name[64];
	int file;
} engine_files[ENGINE_NAMES];

int engine_file(const char *name)
{
	int i;
	for (i = 0; i < ENGINE_NAMES && engine_files[i].file; i++)
		if (!strcmp(engine_files[i].name, name))
			return engine_files[i].file;
	return 0;
}

/* the engine of this ctil named NAME, or NULL */
static const struct ctil_engine *engine_named(const char *name)
{
	int i;
	for (i = 0; ctil_engines[i]; i++)
		if (!strcmp(ctil_engines[i]->name, name))
			return ctil_engines[i];
	return NULL;
}

DEF(p_engine)
{
	const struct ctil_engine *en;
	const char *path;
	unsigned char *bytes, d[32];
	char hex[65];
	size_t n;
	ctil_sha256 sh;
	int i;
	if (!SYMBOLP(A0) || strlen(SYM_NAME(A0)) >= sizeof engine_files[0].name)
		ctil_error(form, "%%ENGINE: %s is not an engine's name (a symbol of %d characters at most)", print_to_string(A0, 1),
			   (int)sizeof engine_files[0].name - 1);
	for (i = 0; i < ENGINE_NAMES && engine_files[i].file && strcmp(engine_files[i].name, SYM_NAME(A0)); i++)
		;
	if (i == ENGINE_NAMES)
		ctil_error(form, "%%ENGINE %s: %d engines are named already, the most engine.c keeps (ENGINE_NAMES)",
			   SYM_NAME(A0), ENGINE_NAMES);
	strcpy(engine_files[i].name, SYM_NAME(A0));
	engine_files[i].file = (int)OBJ_FILE(form);
	en = engine_named(SYM_NAME(A0));
	if (!en)
		return NIL;
	path = ctil_file_name((int)OBJ_FILE(form));
	bytes = ctil_read_whole(path, &n);
	if (!bytes)
		ctil_error(form, "%%ENGINE %s: cannot read %s, the file that names it", en->name, path);
	ctil_sha_init(&sh);
	ctil_sha_add(&sh, bytes, n);
	ctil_sha_end(&sh, d);
	ctil_sha_hex(d, hex);
	free(bytes);
	if (strcmp(hex, en->sha256)) {
		fprintf(stderr,
			"ctil: engine %s: %s (SHA-256 %s) is not the %s this ctil was built from (SHA-256 %s): its entries "
			"run as Lisp\n",
			en->name, path, hex, en->file, en->sha256);
		return NIL;
	}
	for (i = 0; i < en->n; i++) {
		const struct ctil_engine_entry *e = &en->entries[i];
		L sym = sym_in(e->package, e->name), fn;
		unsigned h;
		if (sym == ABSENT || !(SYM_FLAGS(sym) & SF_FBOUND) || KIND(SYM_FN(sym)) != K_FN)
			ctil_error(form, "%%ENGINE %s: %s::%s is not a Lisp function, though %s has it as an entry", en->name,
				   e->package, e->name, en->file);
		fn = SYM_FN(sym);
		if (slots_used + 1 >= ENGINE_SLOTS)
			ctil_error(form, "%%ENGINE %s: %d entries run as C already, the most engine.c keeps (ENGINE_SLOTS)",
				   en->name, slots_used);
		for (h = slot_of(fn); slots[h].entry && slots[h].def != fn; h = (h + 1) & (ENGINE_SLOTS - 1))
			;
		if (!slots[h].entry) {
			gc_root(&slots[h].def);
			slots_used++;
		}
		slots[h].def = fn, slots[h].engine = en, slots[h].entry = e;
		SYM_FLAGS(sym) |= SF_NATIVE;
	}
	return T;
}

DEF(p_engine_digest)
{
	const struct ctil_engine *en;
	const struct ctil_engine_entry *e;
	ctil_sha256 sh;
	unsigned char d[32], w[8];
	char hex[65];
	uint64_t i, n, x;
	L saved;
	int k;
	if (!SYMBOLP(A0) || !(SYM_FLAGS(A0) & SF_FBOUND) || !INTP(A1) || iv_negp(int_iv(A1)) ||
	    !iv_fits_u64(int_iv(A1)))
		ctil_error(form, "%%ENGINE-DIGEST: %s and %s are not an entry's name and a count", print_to_string(A0, 1),
			   print_to_string(A1, 1));
	if (!btil_natives_on || !engine_native(SYM_FN(A0)))
		return NIL;
	en = slots[found].engine, e = slots[found].entry;
	n = iv_lo(int_iv(A1));
	if (e->nargs != 1 || e->args[0] < 0 || (e->args[0] < 64 && n >> e->args[0]))
		ctil_error(form, "%%ENGINE-DIGEST: %s does not take the numbers 0 to %llu - 1", e->name, (unsigned long long)n);
	if (strcmp(en->name, "SATCORE") || !ctil_solver_id[0])
		return NIL;
	ctil_sha_init(&sh);
	ctil_sha_add(&sh, en->name, strlen(en->name) + 1);
	ctil_sha_add(&sh, ctil_solver_id, strlen(ctil_solver_id) + 1);
	ctil_sha_add(&sh, e->name, strlen(e->name) + 1);
	saved = call_form, call_form = form;
	for (i = 0; i < n; i++) {
		x = e->call(&i);
		for (k = 0; k < 8; k++)
			w[k] = (unsigned char)(x >> (8 * k));
		ctil_sha_add(&sh, w, sizeof w);
	}
	call_form = saved;
	ctil_sha_end(&sh, d);
	ctil_sha_hex(d, hex);
	return mk_str(hex, 64);
}

void engine_init(void)
{
	defprim("%ENGINE", p_engine, 1, 1);
	defprim("%ENGINE-DIGEST", p_engine_digest, 2, 2);
}
