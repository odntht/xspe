/* Lowering of the static runtime subset to C99.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Every function reachable from *CTIL-ENTRIES* is specialised for the types
 * of its arguments and emitted as a C function. The rules (docs/ctil.md):
 *
 *  - Integer expressions have exact types (unsigned-byte N) / (signed-byte N).
 *    Inside (ldb (byte N P) e), (logand MASK e) and (the (unsigned-byte N) e)
 *    the operands of + - * logand logior logxor lognot ash are computed
 *    modulo 2^64 (uint64_t), which is exact for the bits kept.
 *  - Elsewhere arithmetic is exact: plain C when the result fits 64 bits,
 *    else a checked helper (ctilrt.h) that traps. Values held by variables,
 *    slots, parameters and returns are at most 64 bits wide.
 *  - Types of let variables and block results that are assigned wider
 *    values are found by iterating the function to a fixpoint.
 *  - Global variables become C data initialised from their compile-time
 *    values; struct and array values are pointers to that storage.
 */
#include "lower.h"
#include "engine.h"
#include "gpudisp.h"

#include <ctype.h>
#include <math.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

/* The C prefix (--prefix, default "kit"): every name the generated C shares
 * with the resolutes (the ctilrt.h helpers and types, host functions,
 * entries) starts with "<prefix>_". The lowering writes PFX for it, and
 * lower_program replaces each PFX byte as it writes the file. */
#define PFX "\001"
const char *ctil_prefix = "kit";

/* ---- strings ----------------------------------------------------------------- */

void sb_addn(sbuf *b, const char *s, size_t n)
{
	if (b->n + n + 1 > b->cap) {
		b->cap = (b->n + n + 1) * 2 + 64;
		b->p = realloc(b->p, b->cap);
	}
	memcpy(b->p + b->n, s, n);
	b->n += n;
	b->p[b->n] = 0;
}

void sb_add(sbuf *b, const char *s) { sb_addn(b, s, strlen(s)); }

void sb_printf(sbuf *b, const char *f, ...)
{
	char tmp[4096];
	va_list ap;
	int n;
	va_start(ap, f);
	n = vsnprintf(tmp, sizeof tmp, f, ap);
	va_end(ap);
	if (n < (int)sizeof tmp) {
		sb_addn(b, tmp, (size_t)n);
		return;
	}
	{
		char *big = malloc((size_t)n + 1);
		va_start(ap, f);
		vsnprintf(big, (size_t)n + 1, f, ap);
		va_end(ap);
		sb_addn(b, big, (size_t)n);
		free(big);
	}
}

char *sb_take(sbuf *b)
{
	char *r = ctil_strdup(b->p ? b->p : "", b->n);
	free(b->p);
	b->p = NULL;
	b->n = b->cap = 0;
	return r;
}

static int ctil_vfmt(char *buf, size_t cap, const char *f, va_list ap)
{
	size_t len = 0;
	const char *p = f;
	if (cap == 0)
		return -1;
	buf[0] = 0;
	while (*p) {
		if (*p != '%') {
			if (len + 1 >= cap)
				return -1;
			buf[len++] = *p++;
			buf[len] = 0;
			continue;
		}
		p++;
		if (*p == '%') {
			if (len + 1 >= cap)
				return -1;
			buf[len++] = '%';
			buf[len] = 0;
			p++;
			continue;
		}
		{
			int is_long = 0, is_ll = 0;
			char conv;
			if (*p == 'l') {
				p++;
				if (*p == 'l') {
					is_ll = 1;
					p++;
				} else {
					is_long = 1;
				}
			}
			conv = *p;
			if (!conv || (conv != 'c' && conv != 's' && conv != 'd' && conv != 'u' && conv != 'x' && conv != 'X'))
				return -1;
			if ((is_long || is_ll) && (conv == 'c' || conv == 's'))
				return -1;
			p++;
			if (conv == 'c') {
				int v = va_arg(ap, int);
				if (len + 1 >= cap)
					return -1;
				buf[len++] = (char)v;
				buf[len] = 0;
			} else if (conv == 's') {
				const char *s = va_arg(ap, char *);
				size_t sl;
				if (!s)
					s = "(null)";
				sl = strlen(s);
				if (len + sl >= cap)
					return -1;
				memcpy(buf + len, s, sl);
				len += sl;
				buf[len] = 0;
			} else {
				uint64_t u;
				char tmp[32];
				int tl = 0;
				const char *digits = (conv == 'x' || conv == 'd' || conv == 'u') ? "0123456789abcdef" : "0123456789ABCDEF";
				int negative = 0;
				if (conv == 'd') {
					if (is_ll) {
						long long v = va_arg(ap, long long);
						if (v < 0) {
							negative = 1;
							u = (uint64_t)(-(v + 1)) + 1u;
						} else
							u = (uint64_t)v;
					} else if (is_long) {
						long v = va_arg(ap, long);
						if (v < 0) {
							negative = 1;
							u = (uint64_t)(-(v + 1)) + 1u;
						} else
						u = (uint64_t)v;
					} else {
						int v = va_arg(ap, int);
						if (v < 0) {
							negative = 1;
							u = (uint64_t)(-(v + 1)) + 1u;
						} else
						u = (uint64_t)v;
					}
				} else {
					if (is_ll)
						u = va_arg(ap, unsigned long long);
					else if (is_long)
						u = va_arg(ap, unsigned long);
					else
						u = va_arg(ap, unsigned int);
				}
				if (negative) {
					if (len + 1 >= cap)
						return -1;
					buf[len++] = '-';
					buf[len] = 0;
				}
				if (u == 0)
					tmp[tl++] = '0';
				else {
					char rev[32];
					int rl = 0;
					unsigned base = (conv == 'x' || conv == 'X') ? 16u : 10u;
					while (u) {
						rev[rl++] = digits[u % base];
						u /= base;
					}
					while (rl > 0)
						tmp[tl++] = rev[--rl];
				}
				if (len + (size_t)tl >= cap)
					return -1;
				memcpy(buf + len, tmp, (size_t)tl);
				len += (size_t)tl;
				buf[len] = 0;
			}
		}
	}
	return (int)len;
}

char *fmt(const char *f, ...)
{
	char tmp[8192];
	va_list ap, ap2;
	int n;
	va_start(ap, f);
	va_copy(ap2, ap);
	n = ctil_vfmt(tmp, sizeof tmp, f, ap2);
	va_end(ap2);
	if (n >= 0) {
		va_end(ap);
		return ctil_strdup(tmp, (size_t)n);
	}
	n = vsnprintf(tmp, sizeof tmp, f, ap);
	va_end(ap);
	if (n >= (int)sizeof tmp) {
		char *big = malloc((size_t)n + 1);
		char *r;
		va_start(ap, f);
		vsnprintf(big, (size_t)n + 1, f, ap);
		va_end(ap);
		r = ctil_strdup(big, (size_t)n);
		free(big);
		return r;
	}
	return ctil_strdup(tmp, (size_t)n);
}

/* ---- symbols used here --------------------------------------------------------- */

static L S_P_TYPE = ABSENT, S_P_STRUCT_SLOTS = ABSENT, S_P_STRUCT_INCLUDE = ABSENT;
static L S_P_STRUCT_OWN_SLOTS = ABSENT, S_P_DEFTYPE = ABSENT, S_P_POSITIONAL_TWIN = ABSENT;
static L S_LW_IF = ABSENT, S_LW_ADD = ABSENT, S_LW_SUB = ABSENT;
static L S_LW_NUMEQ = ABSENT, S_LW_GT = ABSENT, S_LW_LT = ABSENT;
static L S_LW_LOGBITP = ABSENT, S_LW_NOT = ABSENT;

static void lower_syms_init(void)
{
	if (S_P_TYPE != ABSENT)
		return;
	S_P_TYPE = intern("%TYPE");
	S_P_STRUCT_SLOTS = intern("%STRUCT-SLOTS");
	S_P_STRUCT_INCLUDE = intern("%STRUCT-INCLUDE");
	S_P_STRUCT_OWN_SLOTS = intern("%STRUCT-OWN-SLOTS");
	S_P_DEFTYPE = intern("%DEFTYPE");
	S_P_POSITIONAL_TWIN = intern("%POSITIONAL-TWIN");
	S_LW_IF = intern("IF");
	S_LW_ADD = intern("+");
	S_LW_SUB = intern("-");
	S_LW_NUMEQ = intern("=");
	S_LW_GT = intern(">");
	S_LW_LT = intern("<");
	S_LW_LOGBITP = intern("LOGBITP");
	S_LW_NOT = intern("NOT");
}

static inline L getprop_sym(L sym, L k)
{
	L pl;
	if (!SYMBOLP(sym))
		return NIL;
	for (pl = SYM_PLIST(sym); CONSP(pl) && CONSP(CDR(pl)); pl = CDR(CDR(pl)))
		if (CAR(pl) == k)
			return CAR(CDR(pl));
	return NIL;
}

static L getprop(L sym, const char *ind)
{
	return getprop_sym(sym, intern(ind));
}

static int sym_is(L x, nview name) { return SYMBOLP(x) && NV_EQ(SYM_NV(x), name); }

/* X (a function's body) assigns SYM: SETQ, PSETQ or SETF of it, INCF or DECF of it, or
 * MULTIPLE-VALUE-SETQ into it, anywhere but quoted */
static int body_assigns(L x, L sym)
{
	L p;
	if (!CONSP(x) || sym_is(CAR(x), NV(QUOTE)))
		return 0;
	if (sym_is(CAR(x), NV(SETQ)) || sym_is(CAR(x), NV(PSETQ)) || sym_is(CAR(x), NV(SETF))) {
		for (p = CDR(x); CONSP(p); p = CONSP(CDR(p)) ? CDR(CDR(p)) : NIL)
			if (CAR(p) == sym)
				return 1;
	} else if (sym_is(CAR(x), NV(INCF)) || sym_is(CAR(x), NV(DECF))) {
		if (CONSP(CDR(x)) && CAR(CDR(x)) == sym)
			return 1;
	} else if (sym_is(CAR(x), NV(MULTIPLE_VALUE_SETQ)) && CONSP(CDR(x))) {
		for (p = CAR(CDR(x)); CONSP(p); p = CDR(p))
			if (CAR(p) == sym)
				return 1;
	}
	for (p = x; CONSP(p); p = CDR(p))
		if (body_assigns(CAR(p), sym))
			return 1;
	return 0;
}

/* ---- types --------------------------------------------------------------------- */

static lt *lt_new(int k)
{
	lt *t = ctil_alloc(sizeof *t);
	memset(t, 0, sizeof *t);
	t->k = k;
	return t;
}

lt *lt_k(int k) { return lt_new(k); }

lt *lt_int(int sgn, int bits)
{
	lt *t = lt_new(LT_INT);
	t->sgn = sgn;
	t->bits = bits < 1 ? 1 : bits;
	return t;
}

int lt_same(const lt *a, const lt *b)
{
	if (a == b)
		return 1;
	if (!a || !b || a->k != b->k)
		return 0;
	switch (a->k) {
	case LT_INT:
		return a->sgn == b->sgn && a->bits == b->bits && a->isconst == b->isconst &&
		       (!a->isconst || iv_eq(a->cval, b->cval));
	case LT_STRUCT:
		return a->sname == b->sname;
	case LT_ARRAY:
		return a->n == b->n && lt_same(a->elem, b->elem) && (a->ne == b->ne || (a->ne && b->ne && !strcmp(a->ne, b->ne)));
	case LT_KW:
		return a->isconst == b->isconst && (!a->isconst || iv_eq(a->cval, b->cval));
	case LT_MV: {
		int i;
		if (a->nv != b->nv)
			return 0;
		for (i = 0; i < a->nv; i++)
			if (!lt_same(a->vs[i], b->vs[i]))
				return 0;
		return 1;
	}
	default:
		return 1;
	}
}

static int sbits(const lt *t) { return t->sgn ? t->bits : t->bits + 1; }

static L struct_parent(L s)
{
	if (S_P_STRUCT_INCLUDE == ABSENT)
		lower_syms_init();
	return getprop_sym(s, S_P_STRUCT_INCLUDE);
}

static int struct_isa(L child, L parent)
{
	while (child != NIL) {
		if (child == parent)
			return 1;
		child = struct_parent(child);
	}
	return 0;
}

lt *lt_join(lt *a, lt *b)
{
	if (!a || a->k == LT_BOT)
		return b;
	if (!b || b->k == LT_BOT)
		return a;
	if (a->k == LT_INT && b->k == LT_INT && (a->isconst || b->isconst)) {
		lt *x = lt_int(a->sgn, a->bits), *y = lt_int(b->sgn, b->bits);
		return lt_join(x, y);
	}
	if (lt_same(a, b))
		return a;
	if (a->k == LT_INT && b->k == LT_INT) {
		int s = sbits(a) > sbits(b) ? sbits(a) : sbits(b);
		if (!a->sgn && !b->sgn)
			return lt_int(0, a->bits > b->bits ? a->bits : b->bits);
		/* values of at most 128 bits stay in that class (a 128-bit unsigned
		 * and a signed one: the signed 128 bits, checked where narrowed) */
		return lt_int(1, a->bits <= 128 && b->bits <= 128 && s > 128 ? 128 : s);
	}
	if ((a->k == LT_BOOL || a->k == LT_NIL) && (b->k == LT_BOOL || b->k == LT_NIL))
		return lt_k(LT_BOOL);
	if (a->k == LT_KW && b->k == LT_KW)
		return lt_k(LT_KW); /* two keywords, not both the one constant */
	if (a->k == LT_MV && b->k == LT_MV && a->nv == b->nv) {
		lt *t = lt_new(LT_MV);
		int i;
		t->nv = a->nv;
		t->vs = ctil_alloc(sizeof(lt *) * (size_t)t->nv);
		for (i = 0; i < t->nv; i++) {
			t->vs[i] = lt_join(a->vs[i], b->vs[i]);
			if (t->vs[i]->k == LT_NONE)
				return lt_k(LT_NONE);
		}
		return t;
	}
	if (a->k == LT_STRUCT && b->k == LT_STRUCT) {
		if (struct_isa(a->sname, b->sname))
			return b;
		if (struct_isa(b->sname, a->sname))
			return a;
	}
	return lt_k(LT_NONE);
}

/* clamp an exact integer type to what storage holds: 256 bits, checked, as
 * an exact result's type grows (a loop's variable converges there); a type
 * of exactly 512 bits, a zmm value's (a declaration, WRAP 512, a field of
 * a 512-bit value), keeps its <prefix>_u512 */
static lt *lt_clamp(lt *t)
{
	if (t && t->k == LT_INT && t->bits > 256 && t->bits != 512)
		return lt_int(t->sgn, 256);
	return t;
}

/* widen an integer type to its C storage class (fewer specialisations) */
static lt *lt_storage(lt *t)
{
	if (t && t->k == LT_INT) {
		int b = t->bits <= 8 ? 8 : t->bits <= 16 ? 16 : t->bits <= 32 ? 32 : t->bits <= 64 ? 64
			: t->bits <= 128 ? 128 : t->bits <= 256 ? 256 : 512;
		return lt_int(t->sgn, b);
	}
	if (t && t->k == LT_KW && t->isconst)
		return lt_k(LT_KW);
	return t;
}

/* ---- keywords at run time: each its number, from 1 in the order the lowering meets them (nil is
 * never a keyword's value: a keyword or nil has no type) ---------------------------------------- */

static L kw_table = NIL; /* the keywords met, the last first */
static int kw_count = 0;

static int kw_id(L sym)
{
	L p;
	int i = kw_count;
	for (p = kw_table; CONSP(p); p = CDR(p), i--)
		if (CAR(p) == sym)
			return i;
	kw_table = cons(sym, kw_table);
	return ++kw_count;
}

static lt *lt_kw_const(int id)
{
	lt *t = lt_new(LT_KW);
	t->isconst = 1;
	t->cval = iv_from_i64(id);
	return t;
}

static void need_struct(L name);

static int is_struct_name(L s)
{
	if (S_P_STRUCT_SLOTS == ABSENT)
		lower_syms_init();
	return SYMBOLP(s) && getprop_sym(s, S_P_STRUCT_SLOTS) != NIL;
}

L expand_deftype(L spec, L form)
{
	int guard = 0;
	if (S_P_DEFTYPE == ABSENT)
		lower_syms_init();
	if (CONSP(spec) && CAR(spec) == S_QUOTE && CONSP(CDR(spec)))
		spec = CAR(CDR(spec));
	for (;;) {
		L name = CONSP(spec) ? CAR(spec) : spec;
		L fn;
		if (!SYMBOLP(name))
			return spec;
		fn = getprop_sym(name, S_P_DEFTYPE);
		if (fn == NIL)
			return spec;
		if (++guard > 32)
			ctil_error(form != NIL ? form : spec, "deftype expansion limit exceeded (32 rounds)");
		spec = apply_fn(fn, CONSP(spec) ? CDR(spec) : NIL);
	}
}

static int int_of(L x, L form)
{
	if (!INTP(x) || !iv_fits_i64(INT_IV(x)))
		ctil_error(form, "integer expected in type specifier");
	return (int)iv_to_i64(INT_IV(x));
}

static int len_of_iv(iv v) { return iv_length(v); }

lt *lt_parse(L spec, L form)
{
	spec = expand_deftype(spec, form);
	if (spec == T)
		return NULL;
	if (SYMBOLP(spec)) {
		const char *n = SYM_NAME(spec);
		nview nv = SYM_NV(spec);
		if (NV_EQ(nv, NV(BIT)))
			return lt_int(0, 1);
		if (NV_EQ(nv, NV(FIXNUM)))
			return lt_int(1, 64);
		if (NV_EQ(nv, NV(BOOLEAN)))
			return lt_k(LT_BOOL);
		if (NV_EQ(nv, NV(NULL)))
			return lt_k(LT_NIL);
		if (NV_EQ(nv, NV(SINGLE_FLOAT)) || NV_EQ(nv, NV(SHORT_FLOAT)))
			return lt_k(LT_F32);
		if (NV_EQ(nv, NV(DOUBLE_FLOAT)) || NV_EQ(nv, NV(LONG_FLOAT)))
			return lt_k(LT_F64);
		if (NV_EQ(nv, NV(STRING)) || NV_EQ(nv, NV(SIMPLE_STRING)))
			return lt_k(LT_STR);
		if (NV_EQ(nv, NV(KEYWORD)))
			return lt_k(LT_KW);
		if (is_struct_name(spec)) {
			lt *t = lt_new(LT_STRUCT);
			t->sname = spec;
			need_struct(spec);
			return t;
		}
		ctil_error(form, "type %s has no fixed-width runtime representation", n);
	}
	if (CONSP(spec)) {
		L h = CAR(spec), a = CDR(spec);
		if (sym_is(h, NV(UNSIGNED_BYTE)))
			return lt_int(0, int_of(car(a), form));
		if (sym_is(h, NV(SIGNED_BYTE)))
			return lt_int(1, int_of(car(a), form));
		if (sym_is(h, NV(MOD))) {
			int o = 0;
			return lt_int(0, len_of_iv(iv_sub(INT_IV(car(a)), iv_from_i64(1), &o)));
		}
		if (sym_is(h, NV(INTEGER))) {
			L lo = car(a), hi = car(cdr(a));
			if (!INTP(lo) || !INTP(hi))
				ctil_error(form, "unbounded INTEGER type has no runtime representation");
			if (iv_sign(INT_IV(lo)) >= 0)
				return lt_int(0, len_of_iv(INT_IV(hi)));
			{
				int l1 = len_of_iv(INT_IV(lo)), l2 = len_of_iv(INT_IV(hi));
				return lt_int(1, (l1 > l2 ? l1 : l2) + 1);
			}
		}
		if (sym_is(h, NV(SIMPLE_ARRAY)) || sym_is(h, NV(ARRAY)) || sym_is(h, NV(VECTOR))) {
			lt *t = lt_new(LT_ARRAY);
			L dims = car(cdr(a));
			t->elem = lt_parse(car(a), form);
			if (!t->elem)
				ctil_error(form, "array element type T has no runtime representation");
			if (sym_is(h, NV(VECTOR)))
				t->n = int_of(dims, form);
			else if (CONSP(dims) && CDR(dims) == NIL)
				t->n = int_of(CAR(dims), form);
			else
				ctil_error(form, "only one-dimensional arrays of constant size are supported");
			return t;
		}
		if (sym_is(h, NV(MEMBER)) && list_length(a) == 2 &&
		    ((car(a) == T && car(cdr(a)) == NIL) || (car(a) == NIL && car(cdr(a)) == T)))
			return lt_k(LT_BOOL);
		if (sym_is(h, NV(EQL)) && INTP(car(a))) {
			iv v = INT_IV(car(a));
			return iv_negp(v) ? lt_int(1, len_of_iv(v) + 1) : lt_int(0, len_of_iv(v));
		}
	}
	ctil_error(form, "unsupported runtime type %s", print_to_string(spec, 1));
}

char *lt_str(const lt *t)
{
	if (!t)
		return "T";
	switch (t->k) {
	case LT_BOT:
		return "<unknown>";
	case LT_INT:
		return fmt("(%s %d)", t->sgn ? "signed-byte" : "unsigned-byte", t->bits);
	case LT_BOOL:
		return "boolean";
	case LT_NIL:
		return "null";
	case LT_F32:
		return "single-float";
	case LT_F64:
		return "double-float";
	case LT_STRUCT:
		return fmt("%s", SYM_NAME(t->sname));
	case LT_ARRAY:
		return fmt("(simple-array %s (%ld))", lt_str(t->elem), t->n);
	case LT_KW:
		return "keyword";
	case LT_MV: {
		sbuf b = {0, 0, 0};
		int i;
		sb_add(&b, "(values");
		for (i = 0; i < t->nv; i++)
			sb_printf(&b, " %s", lt_str(t->vs[i]));
		sb_add(&b, ")");
		return sb_take(&b);
	}
	case LT_STR:
		return "string";
	default:
		return "<no value>";
	}
}

static char *mangle(const char *prefix, L sym)
{
	sbuf b = {0, 0, 0};
	const char *p = SYM_NAME(sym);
	sb_add(&b, prefix);
	/* symbols of the description's packages carry the last component of the
	 * package name: ISA.PPC::GPR -> ppc__gpr */
	if (strcmp(prefix, PFX "host_") && SYM_HOME(sym) && SYM_HOME(sym) != pkg_cl &&
	    SYM_HOME(sym) != pkg_user && SYM_HOME(sym) != pkg_kw) {
		const char *pn = SYM_HOME(sym)->name, *dot = strrchr(pn, '.');
		for (pn = dot ? dot + 1 : pn; *pn; pn++)
			sb_printf(&b, "%c", isalnum((unsigned char)*pn) ? tolower((unsigned char)*pn) : '_');
		sb_add(&b, "__");
	}
	for (; *p; p++) {
		unsigned char c = (unsigned char)*p;
		if (isalnum(c))
			sb_printf(&b, "%c", tolower(c));
		else if (c == '-')
			sb_add(&b, "_");
		else if (c == '*')
			sb_add(&b, "S");
		else if (c == '+')
			sb_add(&b, "P");
		else if (c == '%')
			sb_add(&b, "Q");
		else if (c == '/')
			sb_add(&b, "__");
		else
			sb_printf(&b, "X%02x", c);
	}
	return sb_take(&b);
}

/* MANGLE for a variable: an uninterned symbol's name without its last digits. GENSYM ends a name with its counter,
 * which the evaluator draws from too, and again after each collection (it expands a form once more when a
 * collection has cleared its expansions), so that number follows the collections and would rename the variable
 * with them. A local carries its number in the function instead (bind_local), a parameter its position. */
static char *mangle_var(const char *prefix, L sym)
{
	char *m = mangle(prefix, sym);
	size_t k = strlen(m), lo = strlen(prefix);
	if (!SYM_HOME(sym))
		while (k > lo && isdigit((unsigned char)m[k - 1]))
			m[--k] = 0;
	return m;
}

/* parameter I's C name */
static char *param_name(L sym, int i)
{
	return SYM_HOME(sym) ? mangle("p_", sym) : fmt("%s_%d", mangle_var("p_", sym), i);
}

static const char *int_ctype(int sgn, int bits)
{
	if (bits > 64)
		return sgn ? "int64_t" : "uint64_t";
	if (sgn)
		return bits <= 8 ? "int8_t" : bits <= 16 ? "int16_t" : bits <= 32 ? "int32_t" : "int64_t";
	return bits <= 8 ? "uint8_t" : bits <= 16 ? "uint16_t" : bits <= 32 ? "uint32_t" : "uint64_t";
}

static const char *mv_struct(const lt *t);

static char *c_ident_case(const char *s, int upper)
{
	sbuf b = {0, 0, 0};
	for (; *s; s++) {
		unsigned char c = (unsigned char)*s;
		if (isalnum(c) || c == '_')
			sb_printf(&b, "%c", upper ? toupper(c) : tolower(c));
		else
			sb_add(&b, "_");
	}
	return sb_take(&b);
}

static int host_var_spec(L sym, const char **cname_out, int *tls_out, int *vol_out)
{
	L vs = sym_in("CORE", "*CTIL-HOST-VARS*"), l;
	if (vs == ABSENT || !(SYM_FLAGS(vs) & SF_BOUND))
		return 0;
	for (l = SYM_VALUE(vs); CONSP(l); l = CDR(l)) {
		L e = CAR(l);
		if (CONSP(e) && CAR(e) == sym) {
			L r = CDR(e);
			if (cname_out)
				*cname_out = CONSP(r) && STRP(CAR(r)) ? STR_P(CAR(r)) : NULL;
			if (tls_out)
				*tls_out = CONSP(r) && CONSP(CDR(r)) && CAR(CDR(r)) != NIL;
			if (vol_out)
				*vol_out = CONSP(r) && CONSP(CDR(r)) && CONSP(CDR(CDR(r))) && CAR(CDR(CDR(r))) != NIL;
			return 1;
		}
	}
	return 0;
}

static const char *host_struct_raw_cname(L sname)
{
	L vs = sym_in("CORE", "*CTIL-HOST-VARS*"), l;
	if (vs == ABSENT || !(SYM_FLAGS(vs) & SF_BOUND))
		return NULL;
	for (l = SYM_VALUE(vs); CONSP(l); l = CDR(l)) {
		L e = CAR(l);
		L sym, ty;
		if (!CONSP(e) || !SYMBOLP(CAR(e)) || !CONSP(CDR(e)) || !STRP(CAR(CDR(e))))
			continue;
		sym = CAR(e);
		ty = getprop_sym(sym, S_P_TYPE);
		if (ty == sname)
			return STR_P(CAR(CDR(e)));
		if (CONSP(ty) && CONSP(CDR(ty)) && CAR(CDR(ty)) == sname)
			return STR_P(CAR(CDR(e)));
		if ((SYM_FLAGS(sym) & SF_BOUND) && KIND(SYM_VALUE(sym)) == K_STRUCT &&
		    STRUCT_TYPE(SYM_VALUE(sym)) == sname)
			return STR_P(CAR(CDR(e)));
	}
	return NULL;
}

static char *struct_cname(L sname)
{
	const char *hc = host_struct_raw_cname(sname);
	if (hc)
		return fmt(PFX "%s_s", hc);
	return mangle("s_", sname);
}

static char *field_cname(L sname, L slot_sym)
{
	if (host_struct_raw_cname(sname))
		return c_ident_case(SYM_NAME(slot_sym), 0);
	return mangle("f_", slot_sym);
}

const char *lt_ctype(const lt *t)
{
	switch (t->k) {
	case LT_INT:
		if (t->bits > 512)
			ctil_error(ABSENT, "%s has no runtime storage", lt_str(t));
		if (t->bits > 256)
			return PFX "u512";
		if (t->bits > 128)
			return PFX "u256";
		if (t->bits > 64)
			return PFX "u128";
		return int_ctype(t->sgn, t->bits);
	case LT_BOOL:
	case LT_NIL:
		return "int";
	case LT_F32:
		return "float";
	case LT_F64:
		return "double";
	case LT_STRUCT:
		return fmt("struct %s *", struct_cname(t->sname));
	case LT_ARRAY:
		return fmt("%s *", t->elem->k == LT_STRUCT ? fmt("struct %s", struct_cname(t->elem->sname))
							  : lt_ctype(t->elem));
	case LT_STR:
		return "const char *";
	case LT_KW:
		return "uint32_t";
	case LT_MV:
		return mv_struct(t);
	default:
		return "void";
	}
}

/* ---- program state --------------------------------------------------------------- */

/* the type store: the type of each variable at each binding form, for each specialisation. One arena of
 * all the specialisations' entries, a structure of arrays indexed by a u32 (0: none), with an
 * open-addressing index on (specialisation, form, variable). Entries are never removed: a specialisation
 * keeps its store across its passes, and the collector sees each entry's form and variable (lower_roots) */
#define TS_SLOTS (2u * CTIL_MAX_TYPE_ENTRIES)
static uint32_t ts_n;                              /* entries made; entry 0 is none */
static uint32_t ts_spec[CTIL_MAX_TYPE_ENTRIES];    /* the specialisation's id */
static L ts_key[CTIL_MAX_TYPE_ENTRIES];            /* the binding form */
static L ts_var[CTIL_MAX_TYPE_ENTRIES];            /* the variable (NIL: the form's own value) */
static lt *ts_t[CTIL_MAX_TYPE_ENTRIES];
static int ts_lastit[CTIL_MAX_TYPE_ENTRIES];       /* the spec's pass of the last growth (one a pass counts) */
static unsigned char ts_nchg[CTIL_MAX_TYPE_ENTRIES]; /* passes in which the type grew, at most 255:
						     * widen after a few (loop counters) */
static unsigned char ts_frozen[CTIL_MAX_TYPE_ENTRIES];   /* widened: later growth is checked at the assignment */
static unsigned char ts_assigned[CTIL_MAX_TYPE_ENTRIES]; /* the variable is assigned (no constant propagation) */
static uint32_t ts_slot[TS_SLOTS];                 /* entry indices, 0 empty */

typedef struct spec {
	L sym;     /* function name symbol */
	L fn;      /* closure */
	int nargs;
	lt **plt;  /* parameter types */
	lt *ret;
	char *cname;
	int state; /* 0 new, 1 lowering, 2 done */
	int ret_used_while_lowering;
	int iters;      /* iterations of lower_spec done (a BOT return after one is real) */
	int redo;       /* a callee lowered inside this iteration took its unknown return */
	int provisional; /* lowered with the unknown return of an outer spec in progress */
	uint32_t id;    /* from 1: its entries' owner in the type store */
	char *code;
	char *proto;
	int pgtab;      /* its DEFINE-PAGED cache is declared (lw_call) */
	char *par;      /* the functions its independent loops' workers run (lw_independent), before it */
	struct pfacts *facts; /* what its body does, counted as it was lowered (pf_..., lw_independent) */
	int has_text_host;    /* directly calls text/diagnostic output hosts (*CTIL-TEXT-HOSTS* / format) */
	int sec_cls;          /* solver section placement: 0 default (.text), 1 hot (.stext), -1 cold */
	struct spec *next;
} spec;

/* ---- the facts of a body, for the plan of an independent loop (lw_independent) -------------------
 * Counts, not judgements: the operations a body does by class, as the lowering meets them, with their
 * types (an element's width). Each count is at the depth of the inner loops of no constant count around
 * it (0, 1, 2 for two or more); an inner DOTIMES of a constant count multiplies instead. A call adds the
 * callee's own facts (the spec's, counted when it was lowered). The plan engine (tools/ctil/src/plancore.lisp)
 * prices them; the classes are its +PLNK-...+ codes, in the same order. */
enum {
	PF_ALU, PF_MUL, PF_DIV, PF_SHIFT, PF_BRANCH,
	PF_LOAD8, PF_LOAD16, PF_LOAD32, PF_LOAD64, PF_STORE8, PF_STORE16, PF_STORE32, PF_STORE64,
	PF_FADD, PF_FMUL, PF_FDIV, PF_CALL, PF_HOST, PF_LOOP, PF_WIDE, PF_CLASSES
};
#define PF_DEPTHS 3
#define PF_MAX 0xFFFFFu /* a count saturates there (the engine's +PLNK-FACT-MAX+) */

typedef struct pfacts {
	uint32_t n[PF_CLASSES][PF_DEPTHS];
	uint32_t wmax; /* the widest value met, in bits (64 at most) */
} pfacts;

static pfacts *pf_cur;          /* the facts being counted, or NULL */
static int pf_depth;            /* inner loops of no constant count around the form, in them */
static uint32_t pf_mult = 1;    /* the constant counts of the inner loops around it, multiplied */
static uint32_t pf_const_next;  /* a DOTIMES of a constant count: the count, for its TAGBODY */
static L pf_counted = ABSENT;   /* a form a modular lowering counted (lw_mod): not again in lw_one */

static uint32_t pf_sat(uint64_t x) { return x > PF_MAX ? PF_MAX : (uint32_t)x; }

static void pf_add_at(int cls, int depth, uint64_t n)
{
	uint32_t *at;
	if (!pf_cur || !n)
		return;
	at = &pf_cur->n[cls][depth > PF_DEPTHS - 1 ? PF_DEPTHS - 1 : depth];
	*at = pf_sat((uint64_t)*at + (uint64_t)pf_sat(n) * pf_mult);
}

static void pf_add(int cls, uint64_t n) { pf_add_at(cls, pf_depth, n); }

static void pf_width(int bits)
{
	if (pf_cur && bits > 0 && (uint32_t)bits > pf_cur->wmax)
		pf_cur->wmax = bits > 64 ? 64 : (uint32_t)bits;
}

/* a load (STORE 0) or a store (1) of a value of type T */
static void pf_mem(lt *t, int store)
{
	int bits = 64;
	if (!pf_cur || !t)
		return;
	if (t->k == LT_INT)
		bits = t->bits;
	else if (t->k == LT_F32 || t->k == LT_KW)
		bits = 32;
	else if (t->k == LT_BOOL)
		bits = 8;
	pf_width(t->k == LT_STRUCT || t->k == LT_ARRAY ? 0 : bits);
	pf_add((store ? PF_STORE8 : PF_LOAD8) + (bits <= 8 ? 0 : bits <= 16 ? 1 : bits <= 32 ? 2 : 3), 1);
}

/* the facts of FROM, as met DEPTH loops deeper, into the facts being counted */
static void pf_merge(const pfacts *from, int depth)
{
	int k, d;
	if (!pf_cur || !from)
		return;
	for (k = 0; k < PF_CLASSES; k++)
		for (d = 0; d < PF_DEPTHS; d++)
			pf_add_at(k, pf_depth + depth + d, from->n[k][d]);
	pf_width((int)from->wmax);
}

/* a primitive form OP lowered in place, of result type T */
static void pf_prim(const char *op, lt *t)
{
	static const char *const alu[] = {"+", "-", "1+", "1-", "LOGAND", "LOGIOR", "LOGXOR", "LOGNOT", "LOGANDC1",
					  "LOGANDC2", "LOGORC1", "LOGORC2", "LOGNAND", "LOGNOR", "LOGEQV", "MIN",
					  "MAX", "ABS", "LOGCOUNT", "INTEGER-LENGTH", "FLOAT", 0};
	static const char *const cmp[] = {"IF", "=", "/=", "<", ">", "<=", ">=", "EQ", "EQL", "ZEROP", "PLUSP",
					  "MINUSP", "ODDP", "EVENP", "NOT", "NULL", "LOGBITP", "LOGTEST", "CASE", 0};
	static const char *const div[] = {"/", "FLOOR", "TRUNCATE", "CEILING", "ROUND", "MOD", "REM", 0};
	static const char *const sh[] = {"ASH", "LDB", "DPB", 0};
	int fl = t && (t->k == LT_F32 || t->k == LT_F64), i, cls = -1;
	if (!pf_cur)
		return;
	for (i = 0; cmp[i] && cls < 0; i++)
		if (!strcmp(op, cmp[i]))
			cls = PF_BRANCH;
	for (i = 0; alu[i] && cls < 0; i++)
		if (!strcmp(op, alu[i]))
			cls = fl ? PF_FADD : PF_ALU;
	if (cls < 0 && !strcmp(op, "*"))
		cls = fl ? PF_FMUL : PF_MUL;
	for (i = 0; div[i] && cls < 0; i++)
		if (!strcmp(op, div[i]))
			cls = fl ? PF_FDIV : PF_DIV;
	for (i = 0; sh[i] && cls < 0; i++)
		if (!strcmp(op, sh[i]))
			cls = PF_SHIFT;
	if (cls < 0)
		return;
	if (t && t->k == LT_INT && t->bits > 64 && cls != PF_BRANCH)
		cls = PF_WIDE;
	if (t && t->k == LT_INT && cls != PF_BRANCH)
		pf_width(t->bits);
	else if (fl)
		pf_width(t->k == LT_F32 ? 32 : 64);
	pf_add(cls, 1);
}

typedef struct gvar {
	L sym;
	char *cname;
	char *expr;
	lt *t;
	int is_tls;
	int is_host_var;
	int is_volatile;
	const char *host_cname;
	struct gvar *next;
} gvar;

typedef struct sdef {
	L name;
	int emitted;
	struct sdef *next;
} sdef;

static spec *specs;
static L addr_entries = NIL;

static int addr_entry_has(L sym)
{
	L e;
	for (e = addr_entries; CONSP(e); e = CDR(e))
		if (CAR(e) == sym)
			return 1;
	return 0;
}

static void addr_entry_add(L sym)
{
	if (!addr_entry_has(sym))
		addr_entries = cons(sym, addr_entries);
}

/* each function's specs, beside the list above: GET-SPEC's lookup and LW-CALL's count of a function's
 * constant specialisations read that function's specs alone, not the whole list at every call site
 * (which made lowering O(call sites x specs): two thirds of the time on 15 680x0 models) */
typedef struct {
	L sym;
	spec **v; /* its specs, in the order they were made */
	int n, cap;
	int nconst; /* those with a constant integer parameter (lw_call's limit of 8) */
} sym_specs;
static sym_specs *sym_spec_tab;
static size_t sym_spec_cap, sym_spec_used;

static size_t sym_spec_slot(sym_specs *tab, size_t cap, L sym)
{
	size_t i = (size_t)(((uintptr_t)sym >> 4) * 2654435761u) & (cap - 1);
	while (tab[i].sym && tab[i].sym != sym)
		i = (i + 1) & (cap - 1);
	return i;
}

/* SYM's specs; NULL when it has none and MAKE is 0 */
static sym_specs *specs_of(L sym, int make)
{
	size_t i;
	if (!sym_spec_cap) {
		if (!make)
			return NULL;
		sym_spec_cap = 1024;
		sym_spec_tab = calloc(sym_spec_cap, sizeof *sym_spec_tab);
		if (!sym_spec_tab)
			ctil_error(ABSENT, "lowering: no memory for the table of %zu functions' specs", sym_spec_cap);
	}
	i = sym_spec_slot(sym_spec_tab, sym_spec_cap, sym);
	if (sym_spec_tab[i].sym || !make)
		return sym_spec_tab[i].sym ? &sym_spec_tab[i] : NULL;
	if (2 * (sym_spec_used + 1) > sym_spec_cap) {
		size_t cap = 2 * sym_spec_cap, k;
		sym_specs *tab = calloc(cap, sizeof *tab);
		if (!tab)
			ctil_error(ABSENT, "lowering: no memory for the table of %zu functions' specs", cap);
		for (k = 0; k < sym_spec_cap; k++)
			if (sym_spec_tab[k].sym)
				tab[sym_spec_slot(tab, cap, sym_spec_tab[k].sym)] = sym_spec_tab[k];
		free(sym_spec_tab);
		sym_spec_tab = tab;
		sym_spec_cap = cap;
		i = sym_spec_slot(sym_spec_tab, sym_spec_cap, sym);
	}
	sym_spec_tab[i].sym = sym;
	sym_spec_used++;
	return &sym_spec_tab[i];
}
static gvar *gvars;
static sdef *sdefs;
static sbuf structs_out;
static sbuf host_structs_out;
static sbuf part0_defs; /* definitions for split-TU mode (--emit-parts > 1): ctil_ep_*, pgo_*, pgg_*, pgtab */
static const char *lowering_engine;
static int spec_counter;

void ctil_part_path(const char *out, int part, char *buf, size_t cap)
{
	size_t len = strlen(out), stem = len;
	if (part == 0) {
		snprintf(buf, cap, "%s", out);
		return;
	}
	if (len >= 5 && !strcmp(out + len - 5, "_p0.c"))
		stem = len - 5;
	else if (len >= 2 && !strcmp(out + len - 2, ".c"))
		stem = len - 2;
	if (part < 0)
		snprintf(buf, cap, "%.*s_shared.h", (int)stem, out);
	else
		snprintf(buf, cap, "%.*s_p%d.c", (int)stem, out, part);
}

/* ---- function context ----------------------------------------------------------- */

typedef struct var {
	L sym;
	char *c;
	lt *t;
	int declared;
	int has_const; /* bound to a constant and never assigned */
	iv cval;
	uint8_t memo_arr; /* 1 when bound to a classified pure-function memo array */
	const char *ep_name; /* epoch counter C name if bound to a global/store array */
	L key; /* binding form, for the type store */
	struct var *next;
} var;

typedef struct blk {
	L name;
	char *label;
	char *res;
	L key;
	int want;
	int mv; /* its value may be multiple values */
	struct blk *next;
} blk;

typedef struct tag {
	L name;
	char *label;
	struct tag *next;
} tag;

typedef struct fctx {
	sbuf *out;
	int ind;
	var *vars;
	blk *blks;
	tag *tags;
	spec *sp;
	int changed;
	int tmp;
	L fenv; /* macrolet environment for macroexpansion */
	int mv_ok;   /* the next LW may give multiple values (its form's are wanted) */
	int mv_here; /* the form being lowered may give multiple values: its tail forms may */
} fctx;

typedef struct {
	char *e;
	lt *t;
} cv;

static cv CV(char *e, lt *t)
{
	cv r;
	r.e = e;
	r.t = t;
	return r;
}

static void emit(fctx *c, const char *f, ...)
#if defined(__GNUC__)
    __attribute__((format(printf, 2, 3)))
#endif
    ;

static void emit(fctx *c, const char *f, ...)
{
	static const char tabs[] = "\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t";
	char buf[4096];
	va_list ap, ap2;
	int ind = c->ind, n;
	while (ind > 0) {
		int chunk = ind > 32 ? 32 : ind;
		sb_addn(c->out, tabs, (size_t)chunk);
		ind -= chunk;
	}
	va_start(ap, f);
	va_copy(ap2, ap);
	n = ctil_vfmt(buf, sizeof buf - 1, f, ap2);
	va_end(ap2);
	if (n >= 0) {
		va_end(ap);
		buf[n] = '\n';
		sb_addn(c->out, buf, (size_t)n + 1);
		return;
	}
	n = vsnprintf(buf, sizeof buf - 1, f, ap);
	va_end(ap);
	if (n < (int)(sizeof buf - 1)) {
		buf[n] = '\n';
		sb_addn(c->out, buf, (size_t)n + 1);
		return;
	}
	{
		char *tmp = malloc((size_t)n + 2);
		va_start(ap, f);
		vsnprintf(tmp, (size_t)n + 1, f, ap);
		va_end(ap);
		tmp[n] = '\n';
		sb_addn(c->out, tmp, (size_t)n + 1);
		free(tmp);
	}
}

/* the condition of an if: redundant outer parentheses removed, so that
   "if ((a == b))" (clang -Wparentheses-equality) is never written */
static char *cond_text(const char *e)
{
	size_t n = strlen(e);
	while (n >= 2 && e[0] == '(' && e[n - 1] == ')') {
		size_t i;
		int d = 0;
		for (i = 0; i < n; i++) {
			if (e[i] == '(')
				d++;
			else if (e[i] == ')' && --d == 0)
				break;
		}
		if (i != n - 1)
			break;
		e++;
		n -= 2;
	}
	return ctil_strdup(e, n);
}

static char *newtmp(fctx *c, const char *base) { return fmt("%s%d", base, ++c->tmp); }

static char *where(L form)
{
	L w = form != ABSENT && OBJ_LINE(form) ? form : ctil_cur_form;
	if (w != ABSENT && OBJ_LINE(w)) {
		const char *f = ctil_file_name(OBJ_FILE(w)), *s = strrchr(f, '/');
		return fmt("\"%s:%u\"", s ? s + 1 : f, OBJ_LINE(w));
	}
	return "\"?\"";
}

/* the index's first slot for (spec, key, var): SplitMix64's mixing function [SPLITMIX] on the two
 * handles, the spec's id added as its increment */
static uint32_t ts_hash(uint32_t sp, L key, L v)
{
	uint64_t z = ((uint64_t)key << 32 | v) + (uint64_t)sp * 0x9E3779B97F4A7C15ull;
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ull;
	z = (z ^ (z >> 27)) * 0x94D049BB133111EBull;
	return (uint32_t)(z ^ (z >> 31)) & (TS_SLOTS - 1);
}

/* the slot that holds (spec, key, var)'s entry, or the empty slot where it goes */
static uint32_t ts_find(uint32_t sp, L key, L v)
{
	uint32_t i = ts_hash(sp, key, v), e;
	while ((e = ts_slot[i]) != 0) {
		if (ts_key[e] == key && ts_var[e] == v && ts_spec[e] == sp)
			break;
		i = (i + 1) & (TS_SLOTS - 1);
	}
	return i;
}

/* the entry of (key, var) in this spec's store, 0 if none */
static uint32_t store_entry(fctx *c, L key, L v)
{
	return ts_slot[ts_find(c->sp->id, key, v)];
}

static lt *store_get(fctx *c, L key, L v)
{
	uint32_t e = store_entry(c, key, v);
	return e ? ts_t[e] : NULL;
}

static void store_join(fctx *c, L key, L v, lt *t)
{
	uint32_t i = ts_find(c->sp->id, key, v), e = ts_slot[i];
	if (e) {
		lt *j = lt_join(ts_t[e], t);
		if (ts_frozen[e] && j->k == LT_INT && ts_t[e]->k == LT_INT && j->sgn == ts_t[e]->sgn)
			return;
		if (!lt_same(j, ts_t[e])) {
			/* a loop counter grows once a pass, unbounded; straight-line code (fields
			 * deposited one after another higher up) grows many times in one pass, to a
			 * bound: one pass's growths count once, so that code gets its full width */
			if (ts_lastit[e] != c->sp->iters) {
				ts_lastit[e] = c->sp->iters;
				if (ts_nchg[e] < 255)
					ts_nchg[e]++;
			}
			if (ts_nchg[e] > 2 && j->k == LT_INT) {
				j = lt_int(j->sgn, j->sgn || j->bits <= 64 ? 64 : j->bits <= 128 ? 128 : j->bits <= 256 ? 256 : 512);
				ts_frozen[e] = 1;
			}
			ts_t[e] = j;
			c->changed = 1;
		}
		return;
	}
	if (ts_n + 1 >= CTIL_MAX_TYPE_ENTRIES)
		ctil_error(key, "lowering's type store is full: CTIL_MAX_TYPE_ENTRIES is %u, all in use",
			   (unsigned)CTIL_MAX_TYPE_ENTRIES);
	e = ++ts_n;
	ts_spec[e] = c->sp->id;
	ts_key[e] = key;
	ts_var[e] = v;
	ts_t[e] = t;
	ts_lastit[e] = c->sp->iters;
	ts_slot[i] = e;
	c->changed = 1;
}

static void store_seed(fctx *c, L key, L v, lt *t)
{
	uint32_t i = ts_find(c->sp->id, key, v), e = ts_slot[i];
	if (e) {
		store_join(c, key, v, t);
		return;
	}
	if (ts_n + 1 >= CTIL_MAX_TYPE_ENTRIES)
		ctil_error(key, "lowering's type store is full: CTIL_MAX_TYPE_ENTRIES is %u, all in use",
			   (unsigned)CTIL_MAX_TYPE_ENTRIES);
	e = ++ts_n;
	ts_spec[e] = c->sp->id;
	ts_key[e] = key;
	ts_var[e] = v;
	ts_t[e] = t;
	ts_lastit[e] = c->sp->iters;
	ts_slot[i] = e;
}

/* ---- literals ---------------------------------------------------------------------- */

/* a <prefix>_u256 constant: the value modulo 2^256 (two's complement) */
static char *mk256_lit(iv v)
{
	return fmt(PFX "mk256(UINT64_C(0x%llx), UINT64_C(0x%llx), UINT64_C(0x%llx), UINT64_C(0x%llx))",
		   (unsigned long long)v.w[3], (unsigned long long)v.w[2], (unsigned long long)v.w[1],
		   (unsigned long long)v.w[0]);
}

/* a <prefix>_u512 constant: the value modulo 2^512 (two's complement) */
static char *mk512_lit(iv v)
{
	return fmt(PFX "mk512(UINT64_C(0x%llx), UINT64_C(0x%llx), UINT64_C(0x%llx), UINT64_C(0x%llx), "
		   "UINT64_C(0x%llx), UINT64_C(0x%llx), UINT64_C(0x%llx), UINT64_C(0x%llx))",
		   (unsigned long long)v.w[7], (unsigned long long)v.w[6], (unsigned long long)v.w[5],
		   (unsigned long long)v.w[4], (unsigned long long)v.w[3], (unsigned long long)v.w[2],
		   (unsigned long long)v.w[1], (unsigned long long)v.w[0]);
}

static cv int_lit(iv v)
{
	char buf[600];
	if (!iv_negp(v)) {
		if (!iv_fits_u64(v)) {
			if (iv_length(v) <= 128)
				return CV(fmt(PFX "mk128(UINT64_C(0x%llx), UINT64_C(0x%llx))", (unsigned long long)v.w[1],
					      (unsigned long long)v.w[0]),
					  lt_int(0, iv_length(v)));
			if (iv_length(v) <= 256)
				return CV(mk256_lit(v), lt_int(0, iv_length(v)));
			if (iv_length(v) <= 512)
				return CV(mk512_lit(v), lt_int(0, iv_length(v)));
			return CV(NULL, lt_int(0, iv_length(v)));
		}
		iv_to_str(v, 16, buf);
		return CV(fmt("UINT64_C(0x%s)", buf), lt_int(0, iv_length(v)));
	}
	if (!iv_fits_i64(v)) {
		if (iv_length(v) + 1 <= 128)
			return CV(fmt(PFX "mk128(UINT64_C(0x%llx), UINT64_C(0x%llx))", (unsigned long long)v.w[1],
				      (unsigned long long)v.w[0]),
				  lt_int(1, iv_length(v) + 1));
		if (iv_length(v) + 1 <= 256)
			return CV(mk256_lit(v), lt_int(1, iv_length(v) + 1));
		if (iv_length(v) + 1 <= 512)
			return CV(mk512_lit(v), lt_int(1, iv_length(v) + 1));
		return CV(NULL, lt_int(1, iv_length(v) + 1));
	}
	if (iv_to_i64(v) == INT64_MIN)
		return CV("INT64_MIN", lt_int(1, 64));
	return CV(fmt("INT64_C(%lld)", (long long)iv_to_i64(v)), lt_int(1, iv_length(v) + 1));
}

static char *u64_lit(uint64_t v) { return fmt("UINT64_C(0x%llx)", (unsigned long long)v); }

static char *mask_lit(int n)
{
	return n >= 64 ? "UINT64_MAX" : u64_lit(((uint64_t)1 << n) - 1);
}

static char *flt_lit(double v, int dbl)
{
	char b[64];
	snprintf(b, sizeof b, dbl ? "%.17g" : "%.9g", v);
	if (!strchr(b, '.') && !strchr(b, 'e') && !strchr(b, 'n') && !strchr(b, 'i'))
		strcat(b, ".0");
	return dbl ? fmt("%s", b) : fmt("%sf", b);
}

static char *c_string(L s)
{
	sbuf b = {0, 0, 0};
	size_t i;
	sb_add(&b, "\"");
	for (i = 0; i < STR_N(s); i++) {
		unsigned char ch = (unsigned char)STR_P(s)[i];
		if (ch == '"' || ch == '\\')
			sb_printf(&b, "\\%c", ch);
		else if (ch == '\n')
			sb_add(&b, "\\n");
		else if (ch == '\t')
			sb_add(&b, "\\t");
		else if (ch == '\r')
			sb_add(&b, "\\r");
		else if (ch == '\b')
			sb_add(&b, "\\b");
		else if (ch == '\f')
			sb_add(&b, "\\f");
		else if (ch == '\v')
			sb_add(&b, "\\v");
		else if (ch == '\a')
			sb_add(&b, "\\a");
		else if (ch < 32 || ch > 126)
			sb_printf(&b, "\\%03o", ch);
		else
			sb_printf(&b, "%c", ch);
	}
	sb_add(&b, "\"");
	return sb_take(&b);
}

/* ---- memoised expansions: the fixpoint keys types by form identity, so a
 * form must expand to the same forms (and gensyms) on every pass ---------- */

typedef struct {
	L form; /* ABSENT = empty */
	L val;
	uint8_t tag;
} memo_ent;

static memo_ent *memo_ents;
static size_t memo_cap, memo_n;
static int memo_rooted;

static void memo_mark(void)
{
	size_t i;
	for (i = 0; i < memo_cap; i++)
		if (memo_ents[i].form != ABSENT) {
			gc_mark(memo_ents[i].form);
			gc_mark(memo_ents[i].val);
		}
}

static inline size_t memo_hash(L form, uint8_t tag)
{
	uint64_t h = ((uint64_t)tag << 32) | (uint64_t)form;
	h ^= h >> 33;
	h *= 0xff51afd7ed558ccdULL;
	h ^= h >> 33;
	return (size_t)h;
}

static void memo_grow(void)
{
	size_t ncap = memo_cap ? memo_cap * 2 : 8192;
	memo_ent *nt = malloc(ncap * sizeof *nt);
	size_t i, mask = ncap - 1;
	if (!nt) {
		fputs("ctil: out of memory\n", stderr);
		exit(2);
	}
	for (i = 0; i < ncap; i++) {
		nt[i].form = ABSENT;
		nt[i].val = ABSENT;
		nt[i].tag = 0;
	}
	for (i = 0; i < memo_cap; i++)
		if (memo_ents[i].form != ABSENT) {
			size_t s = memo_hash(memo_ents[i].form, memo_ents[i].tag) & mask;
			while (nt[s].form != ABSENT)
				s = (s + 1) & mask;
			nt[s] = memo_ents[i];
		}
	free(memo_ents);
	memo_ents = nt;
	memo_cap = ncap;
	if (!memo_rooted) {
		memo_rooted = 1;
		gc_root_fn(memo_mark);
	}
}

static L memo_get(L form, int tag)
{
	size_t mask, s;
	uint8_t t = (uint8_t)tag;
	if (!memo_cap)
		return ABSENT;
	mask = memo_cap - 1;
	s = memo_hash(form, t) & mask;
	for (;;) {
		L f = memo_ents[s].form;
		if (f == ABSENT)
			return ABSENT;
		if (f == form && memo_ents[s].tag == t)
			return memo_ents[s].val;
		s = (s + 1) & mask;
	}
}

static void memo_put(L form, int tag, L val)
{
	size_t mask, s;
	uint8_t t = (uint8_t)tag;
	if ((memo_n + 1) * 2 > memo_cap)
		memo_grow();
	mask = memo_cap - 1;
	s = memo_hash(form, t) & mask;
	for (;;) {
		L f = memo_ents[s].form;
		if (f == ABSENT) {
			memo_ents[s].form = form;
			memo_ents[s].val = val;
			memo_ents[s].tag = t;
			memo_n++;
			return;
		}
		if (f == form && memo_ents[s].tag == t) {
			memo_ents[s].val = val;
			return;
		}
		s = (s + 1) & mask;
	}
}

/* the form lowered in FORM's place (a loop's rewrite, a LET*'s fusion): a GPU kernel walks what the C lowered
 * (kern.inc) */
#define MEMO_LOWERED_AS 30

static void lowered_as(L form, L r)
{
	if (memo_get(form, MEMO_LOWERED_AS) != r)
		memo_put(form, MEMO_LOWERED_AS, r);
}

static L mexpand(L form, L fenv)
{
	L r, v, op;
	if (!CONSP(form))
		return form;
	op = CAR(form);
	if (!SYMBOLP(op))
		return form;
	/* memoised once for each set of local macros it was expanded under
	 * (MACRO_KEY, eval.c): a form shared by two WITH-ISA bodies, or by two
	 * operands one of which sits inside the other's MACROLET, would
	 * otherwise expand again each time, with new gensyms, and the types of
	 * the function lowering it would never settle */
	if (fenv == NIL || macro_key_eq(NIL, fenv)) {
		if (!(SYM_FLAGS(op) & SF_MACRO))
			return form;
		r = memo_get(form, 0);
		if (r != ABSENT)
			return r;
		r = macroexpand(form, fenv);
		memo_put(form, 0, r);
		return r;
	}
	v = memo_get(form, 100);
	for (r = v; r != ABSENT && CONSP(r); r = CDR(r))
		if (macro_key_eq(CAR(CAR(r)), fenv))
			return CDR(CAR(r));
	r = macroexpand(form, fenv);
	memo_put(form, 100, cons(cons(macro_key(fenv), r), v != ABSENT ? v : NIL));
	return r;
}

/* FORM expanded once (memoised as MEXPAND is, under tag 4): lowering expands a macro a step at a
 * time, so that a primitive a macro expands to (CORE's FMUL from a description's own macro) is
 * lowered as that primitive and not as its expansion */
static L mexpand1(L form, L fenv)
{
	L r, v, op;
	int e;
	if (!CONSP(form))
		return form;
	op = CAR(form);
	if (!SYMBOLP(op))
		return form;
	if (fenv == NIL || macro_key_eq(NIL, fenv)) {
		if (!(SYM_FLAGS(op) & SF_MACRO))
			return form;
		r = memo_get(form, 4);
		if (r != ABSENT)
			return r;
		r = macroexpand_1(form, fenv, &e);
		memo_put(form, 4, r);
		return r;
	}
	v = memo_get(form, 104);
	for (r = v; r != ABSENT && CONSP(r); r = CDR(r))
		if (macro_key_eq(CAR(CAR(r)), fenv))
			return CDR(CAR(r));
	r = macroexpand_1(form, fenv, &e);
	memo_put(form, 104, cons(cons(macro_key(fenv), r), v != ABSENT ? v : NIL));
	return r;
}

/* ---- forward declarations -------------------------------------------------- */

static cv lw(fctx *c, L form, int want);
static cv lw_tail(fctx *c, L form, int want);
static char *lw_mod(fctx *c, L form, int n);
static spec *get_spec(L sym, L fn, lt **plt, int n, L form);
static void lower_spec(spec *s);
static gvar *get_gvar(L sym, L form);
static int core_list_has(const char *varname, L sym);
static int is_int(cv v) { return v.t && v.t->k == LT_INT; }
static int is_wide_t(const lt *t) { return t && t->k == LT_INT && t->bits > 64; }
static int is_wide(cv v) { return is_wide_t(v.t); }

/* The width class of an integer: 64 (a C integer), 128 (65 to 128 bits, a
 * <prefix>_u128), 256 (129 to 256 bits, a <prefix>_u256) or 512 (257 to 512
 * bits, a <prefix>_u512: a zmm register's value). The helpers of the wide
 * classes are named for 128 bits (add128, shr128_chk, s128to64); WN gives
 * the one of a class, its "128" read "256" or "512". */
static int ncls(int n) { return n > 256 ? 512 : n > 128 ? 256 : 128; }
static int wcls_t(const lt *t) { return !is_wide_t(t) ? 64 : ncls(t->bits); }
static int wcls(cv v) { return wcls_t(v.t); }

/* the wide class two operands are computed in: the wider one's, at least 128 */
static int wmax(cv a, cv b)
{
	int x = wcls(a), y = wcls(b), m = x > y ? x : y;
	return m < 128 ? 128 : m;
}

static const char *WN(int w, const char *h)
{
	const char *p = strstr(h, "128");
	if (w == 128 || !p)
		return h;
	return fmt("%.*s%d%s", (int)(p - h), h, w, p + 3);
}

/* the C type, the zero and the low 64 bits of wide class w */
static const char *wtype(int w) { return w == 512 ? PFX "u512" : w == 256 ? PFX "u256" : PFX "u128"; }
static const char *wzero(int w)
{
	return w == 512 ? PFX "mk512(0, 0, 0, 0, 0, 0, 0, 0)" : w == 256 ? PFX "mk256(0, 0, 0, 0)" : PFX "mk128(0, 0)";
}
static const char *LO64(int w) { return w == 512 ? PFX "lo64_512" : w == 256 ? PFX "lo64_256" : PFX "lo64"; }

/* expression E of class FROM (64: uint64_t) as class TO, modulo 2^TO:
 * zero-extended to a wider class, truncated to a narrower one (modular
 * contexts, where only the low bits count) */
static char *mcvt(char *e, int from, int to)
{
	if (from == to)
		return e;
	if (from == 64)
		return to == 128 ? fmt(PFX "from64(%s)", e) : fmt(PFX "from64_%d(%s)", to, e);
	if (from > to)
		return fmt(PFX "lo%d_%d(%s)", to, from, e);
	return fmt(PFX "from%d_%d(%s)", from, to, e);
}

/* an integer value in wide class w (128, 256 or 512); a signed value is
 * taken modulo 2^w (sign-extended); a wider value read in a narrower class
 * is truncated, which only modular contexts ask for */
static char *tow(cv v, int w)
{
	int k = wcls(v);
	if (k == w)
		return v.e; /* signed wide values are two's complement already */
	if (k > w)
		return fmt(PFX "lo%d_%d(%s)", w, k, v.e);
	if (k > 64)
		return fmt(PFX "%s%d_%d(%s)", v.t->sgn ? "from_s" : "from", k, w, v.e);
	if (w > 128)
		return v.t->sgn ? fmt(PFX "from_s64_%d((int64_t)(%s))", w, v.e) : fmt(PFX "from64_%d((uint64_t)(%s))", w, v.e);
	if (v.t->sgn)
		return fmt(PFX "from_s64((int64_t)(%s))", v.e);
	return fmt(PFX "from64((uint64_t)(%s))", v.e);
}

/* an integer value as <prefix>_u128 (its class at most 128) */
static char *to128(cv v) { return tow(v, 128); }

/* an integer used as a count or position (shift, bit index): a wide value
 * is narrowed to 64 bits, checked */
static char *cnt64(cv v, L form);

/* the low 64 bits of an integer value, as uint64_t */
static char *lo64(cv v)
{
	if (is_wide(v))
		return fmt("%s(%s)", LO64(wcls(v)), v.e);
	return fmt("((uint64_t)(%s))", v.e);
}

static const char *lowering_fn = "?";
static cv need_int(cv v, L form)
{
	/* an unknown (recursive) value during the fixpoint: a placeholder; the
	 * function is lowered again once the type is known */
	if (v.t && v.t->k == LT_BOT)
		return CV("0", lt_int(1, 64));
	if (!is_int(v))
		ctil_error(form, "integer expected, got a value of type %s (in %s)", lt_str(v.t), lowering_fn);
	return v;
}

/* the C domain (int64_t/uint64_t) an integer of type t is computed in */
static const char *dom(int sgn) { return sgn ? "int64_t" : "uint64_t"; }

/* convert integer value v into the 64-bit domain of signedness sgn, checked */
static char *to_dom(cv v, int sgn, L form);
static char *arr_bound(const lt *t);
static int text_form_p(L f);
static L text_rewrite(L forms);
static int text_host_p(L op);

static char *cnt64(cv v, L form)
{
	if (is_wide(v))
		return to_dom(v, v.t->sgn, form);
	return v.e;
}

static char *to_dom(cv v, int sgn, L form)
{
	if (is_wide(v)) {
		int w = wcls(v);
		if (v.t->sgn)
			return sgn ? fmt("%s(%s, 64, %s)", WN(w, PFX "s128to64"), v.e, where(form))
				   : fmt("%s(%s, 64, %s)", WN(w, PFX "s128tou64"), v.e, where(form));
		return sgn ? fmt("((int64_t)%s(%s, 63, %s))", WN(w, PFX "128to64"), v.e, where(form))
			   : fmt("%s(%s, 64, %s)", WN(w, PFX "128to64"), v.e, where(form));
	}
	if (v.t->sgn == sgn)
		return fmt("((%s)(%s))", dom(sgn), v.e);
	if (sgn) /* unsigned -> signed: fits unless 64 bits wide */
		return v.t->bits < 64 ? fmt("((int64_t)(%s))", v.e) : fmt(PFX "u2s((%s), 64, %s)", v.e, where(form));
	return fmt(PFX "s2u((%s), 64, %s)", v.e, where(form));
}

/* convert v to the storage of type t (assignment, parameter, return) */
static char *conv(fctx *c, cv v, lt *t, L form)
{
	(void)c;
	if (!t)
		ctil_error(form, "no runtime type");
	if (v.t && v.t->k == LT_BOT)
		return fmt("((%s)0)", lt_ctype(t));
	switch (t->k) {
	case LT_INT:
		need_int(v, form);
		if (is_wide_t(t)) {
			int fits = t->sgn == v.t->sgn ? v.t->bits <= t->bits : (!v.t->sgn && v.t->bits < t->bits);
			int tw = wcls_t(t);
			if (fits)
				return tow(v, tw);
			if (wcls(v) > tw)
				return fmt(PFX "fit%d_%d(%s, %d, %d, %d, %s)", wcls(v), tw, v.e, v.t->sgn, t->sgn, t->bits,
					   where(form));
			return fmt("%s(%s, %d, %d, %d, %s)", WN(tw, PFX "fit128"), tow(v, tw), v.t->sgn, t->sgn, t->bits,
				   where(form));
		}
		if (is_wide(v)) {
			int w = wcls(v);
			if (v.t->sgn)
				return t->sgn ? fmt("((%s)%s(%s, %d, %s))", lt_ctype(t), WN(w, PFX "s128to64"), v.e, t->bits, where(form))
					      : fmt("((%s)%s(%s, %d, %s))", lt_ctype(t), WN(w, PFX "s128tou64"), v.e, t->bits, where(form));
			if (t->sgn)
				return fmt("((%s)(int64_t)%s(%s, %d, %s))", lt_ctype(t), WN(w, PFX "128to64"), v.e, t->bits - 1,
					   where(form));
			return fmt("((%s)%s(%s, %d, %s))", lt_ctype(t), WN(w, PFX "128to64"), v.e, t->bits, where(form));
		}
		if (t->sgn == v.t->sgn ? v.t->bits <= t->bits : (!v.t->sgn && v.t->bits < t->bits))
			return fmt("((%s)(%s))", lt_ctype(t), v.e);
		if (t->sgn)
			return fmt("((%s)%s((%s)(%s), %d, %s))", lt_ctype(t), v.t->sgn ? PFX "s2s" : PFX "u2s",
				   dom(v.t->sgn), v.e, t->bits, where(form));
		return fmt("((%s)%s((%s)(%s), %d, %s))", lt_ctype(t), v.t->sgn ? PFX "s2u" : PFX "u2u",
			   dom(v.t->sgn), v.e, t->bits, where(form));
	case LT_BOOL:
		if (v.t->k == LT_BOOL || v.t->k == LT_NIL)
			return v.e;
		ctil_error(form, "boolean expected, got %s", lt_str(v.t));
	case LT_NIL:
		if (v.t->k == LT_NIL)
			return v.e;
		ctil_error(form, "NIL expected, got %s", lt_str(v.t));
	case LT_F32:
	case LT_F64:
		if (v.t->k == t->k)
			return v.e;
		ctil_error(form, "%s expected, got %s", lt_str(t), lt_str(v.t));
	case LT_STRUCT:
		if (v.t->k == LT_STRUCT && struct_isa(v.t->sname, t->sname)) {
			char *e = v.e;
			L s = v.t->sname;
			while (s != t->sname) {
				e = fmt("(&(%s)->base)", e);
				s = struct_parent(s);
			}
			return e;
		}
		ctil_error(form, "%s expected, got %s", lt_str(t), lt_str(v.t));
	case LT_ARRAY:
		if (lt_same(v.t, t))
			return v.e;
		ctil_error(form, "%s expected, got %s", lt_str(t), lt_str(v.t));
	case LT_STR:
		if (v.t->k == LT_STR)
			return v.e;
		ctil_error(form, "string literal expected");
	case LT_KW:
		if (v.t->k == LT_KW)
			return v.e;
		ctil_error(form, "keyword expected, got %s", lt_str(v.t));
	case LT_MV:
		if (v.t->k == LT_MV && v.t->nv == t->nv) {
			/* member by member, from a temporary when V is no variable (emitted here: the caller
			   takes the value after what it emitted, never inside an expression; see LW_IF) */
			const char *tc = lt_ctype(t), *x = v.e;
			const char *q;
			sbuf b = {0, 0, 0};
			int i;
			if (!strcmp(lt_ctype(v.t), tc))
				return v.e;
			for (q = x; *q && (isalnum((unsigned char)*q) || *q == '_'); q++)
				;
			if (*q) {
				char *tmp = newtmp(c, "mv");
				emit(c, "%s %s = %s;", lt_ctype(v.t), tmp, v.e);
				x = tmp;
			}
			sb_printf(&b, "((%s){", tc);
			for (i = 0; i < t->nv; i++)
				sb_printf(&b, "%s%s", i ? ", " : "",
					  conv(c, CV(fmt("%s.v%d", x, i), v.t->vs[i]), t->vs[i], form));
			sb_add(&b, "})");
			return sb_take(&b);
		}
		ctil_error(form, "%s expected, got %s", lt_str(t), lt_str(v.t));
	default:
		ctil_error(form, "value of type %s cannot be stored", lt_str(t));
	}
}

/* materialise v into a temporary (when a later operand has side effects) */
static cv materialise(fctx *c, cv v)
{
	char *t;
	if (!v.e || v.t->k == LT_NONE || v.t->k == LT_BOT || v.t->k == LT_STR)
		return v;
	t = newtmp(c, "t");
	emit(c, "%s %s = %s;", lt_ctype(lt_clamp(v.t)), t, v.e);
	return CV(t, lt_clamp(v.t));
}

/* ---- purity (does lowering this form have side effects?) ------------------------- */

/* what a call of a function with a constant body gives (const_call) */
enum { CC_NONE, CC_INT, CC_T, CC_NIL };
static int const_call(fctx *c, L form, iv *out, int depth);

static int pure_form(fctx *c, L form, int depth)
{
	L op;
	iv k;
	if (depth > 40)
		return 0;
	if (!CONSP(form))
		return 1;
	op = CAR(form);
	if (op == S_QUOTE)
		return 1;
	if (SYMBOLP(op)) {
		static const char *pure[] = {
		    "+", "-", "*", "LOGAND", "LOGIOR", "LOGXOR", "LOGNOT", "ASH", "LDB", "BYTE", "DPB",
		    "LOGBITP", "=", "/=", "<", ">", "<=", ">=", "NOT", "NULL", "THE", "IF", "1+", "1-",
		    "MIN", "MAX", "ABS", "INTEGER-LENGTH", "LOGCOUNT", "ZEROP", "PLUSP", "MINUSP", "EQ",
		    "EQL", "%STRUCT-REF", "AREF", "SVREF", "PROGN", "LET", "LET*", "FLOAT", NULL};
		static nview pure_nv[sizeof pure / sizeof *pure];
		if (nv_member(SYM_NV(op), pure, pure_nv)) {
			L a;
			for (a = CDR(form); CONSP(a); a = CDR(a))
				if (!pure_form(c, CAR(a), depth + 1))
					return 0;
			return 1;
		}
		if (SYM_FLAGS(op) & SF_MACRO) {
			L e = mexpand(form, c->fenv);
			return pure_form(c, e, depth + 1);
		}
		return const_call(c, form, &k, depth + 1) != CC_NONE;
	}
	return 0;
}

/* lower a list of argument forms in order, keeping CL's left-to-right order
 * when a later argument has side effects */
static cv *lw_args(fctx *c, L args, int *n)
{
	int cnt = list_length(args), i, j;
	cv *v = ctil_alloc(sizeof(cv) * (size_t)(cnt ? cnt : 1));
	L a = args;
	for (i = 0; i < cnt; i++, a = CDR(a)) {
		if (i > 0 && !pure_form(c, CAR(a), 0))
			for (j = 0; j < i; j++)
				if (v[j].e && strncmp(v[j].e, "UINT64_C(", 9) && strncmp(v[j].e, "INT64_C(", 8) &&
				    strncmp(v[j].e, "t", 1))
					v[j] = materialise(c, v[j]);
		v[i] = lw(c, CAR(a), 1);
	}
	*n = cnt;
	return v;
}

/* ---- integer arithmetic ---------------------------------------------------- */

enum { AR_ADD, AR_SUB, AR_MUL };

static cv arith2(fctx *c, int op, cv a, cv b, L form)
{
	int sgn, bits;
	need_int(a, form);
	need_int(b, form);
	(void)c;
	if (op == AR_ADD) {
		sgn = a.t->sgn || b.t->sgn;
		bits = (sgn ? (sbits(a.t) > sbits(b.t) ? sbits(a.t) : sbits(b.t))
			    : (a.t->bits > b.t->bits ? a.t->bits : b.t->bits)) + 1;
	} else if (op == AR_SUB) {
		sgn = 1;
		bits = (sbits(a.t) > sbits(b.t) ? sbits(a.t) : sbits(b.t)) + 1;
	} else {
		sgn = a.t->sgn || b.t->sgn;
		bits = sgn ? sbits(a.t) + sbits(b.t) : a.t->bits + b.t->bits;
	}
	/* results up to 128 bits are exact in <prefix>_u128 (two's complement),
	 * and up to 256 (512) bits in <prefix>_u256 (<prefix>_u512) when an
	 * operand is of that class; an exact result of narrower operands that
	 * may exceed 128 bits stays checked 128-bit arithmetic (a 256-bit
	 * context, such as (wrap 256 ...), computes it in 256 bits) */
	if ((bits > 64 || is_wide(a) || is_wide(b)) && (bits <= 128 || bits <= wmax(a, b))) {
		int w = ncls(bits);
		if (op == AR_ADD)
			return CV(fmt("%s(%s, %s)", WN(w, PFX "add128"), tow(a, w), tow(b, w)), lt_int(sgn, bits));
		if (op == AR_SUB)
			return CV(fmt("%s(%s, %s)", WN(w, PFX "sub128"), tow(a, w), tow(b, w)), lt_int(1, bits));
		if (!sgn && !is_wide(a) && !is_wide(b))
			return CV(fmt(PFX "mul64x64((uint64_t)(%s), (uint64_t)(%s))", a.e, b.e), lt_int(0, bits));
		/* two operands that fit a signed word (an unsigned one of 63 bits at most): one signed widening multiply,
		   the product exact in 128 bits as MUL128 of the sign-extended operands gives it */
		if (w == 128 && !is_wide(a) && !is_wide(b) && sbits(a.t) <= 64 && sbits(b.t) <= 64)
			return CV(fmt(PFX "mul_s64x64((int64_t)(%s), (int64_t)(%s))", a.e, b.e), lt_int(sgn, bits));
		return CV(fmt("%s(%s, %s)", WN(w, PFX "mul128"), tow(a, w), tow(b, w)), lt_int(sgn, bits));
	}
	if (is_wide(a) || is_wide(b) || bits > 128) {
		/* the exact result may exceed 128 (256, 512) bits: checked arithmetic */
		int w = wmax(a, b);
		char *x, *y;
		if (op == AR_SUB)
			sgn = 1;
		x = tow(a, w);
		y = tow(b, w);
		if (sgn) {
			if (!a.t->sgn && a.t->bits >= w)
				x = fmt("%s(%s, %s)", WN(w, PFX "u2s128"), x, where(form));
			if (!b.t->sgn && b.t->bits >= w)
				y = fmt("%s(%s, %s)", WN(w, PFX "u2s128"), y, where(form));
		}
		return CV(fmt("%s(%s, %s, %s)",
			      WN(w, op == AR_ADD ? (sgn ? PFX "adds128" : PFX "addu128")
				    : op == AR_SUB ? PFX "subs128"
						   : (sgn ? PFX "muls128" : PFX "mulu128")),
			      x, y, where(form)),
			  lt_int(sgn, w));
	}
	if (bits <= 64) {
		const char *o = op == AR_ADD ? "+" : op == AR_SUB ? "-" : "*";
		if (op == AR_MUL && sgn) /* avoid signed overflow UB in the product's C type */
			return CV(fmt("((int64_t)((uint64_t)%s * (uint64_t)%s))", to_dom(a, 1, form), to_dom(b, 1, form)),
				  lt_int(1, bits));
		return CV(fmt("(%s %s %s)", to_dom(a, sgn, form), o, to_dom(b, sgn, form)), lt_int(sgn, bits));
	}
	/* beyond 128 bits: checked 64-bit arithmetic that traps on overflow */
	{
		const char *h = op == AR_ADD ? (sgn ? PFX "adds" : PFX "addu")
				: op == AR_SUB ? PFX "subs"
					       : (sgn ? PFX "muls" : PFX "mulu");
		if (op == AR_SUB)
			sgn = 1;
		return CV(fmt("%s(%s, %s, %s)", h, to_dom(a, sgn, form), to_dom(b, sgn, form), where(form)), lt_int(sgn, 64));
	}
}

static cv logop(int op, cv a, cv b, L form)
{
	/* op: '&', '|', '^' */
	int sgn, bits;
	need_int(a, form);
	need_int(b, form);
	if (op == '&') {
		if (!a.t->sgn && !b.t->sgn) {
			sgn = 0;
			bits = a.t->bits < b.t->bits ? a.t->bits : b.t->bits;
		} else if (!a.t->sgn) {
			sgn = 0;
			bits = a.t->bits;
		} else if (!b.t->sgn) {
			sgn = 0;
			bits = b.t->bits;
		} else {
			sgn = 1;
			bits = a.t->bits > b.t->bits ? a.t->bits : b.t->bits;
		}
	} else if (!a.t->sgn && !b.t->sgn) {
		sgn = 0;
		bits = a.t->bits > b.t->bits ? a.t->bits : b.t->bits;
	} else {
		sgn = 1;
		bits = sbits(a.t) > sbits(b.t) ? sbits(a.t) : sbits(b.t);
	}
	if (bits > 64 || (sgn && (is_wide(a) || is_wide(b)))) {
		/* in the result's class: an operand of a wider class is truncated,
		 * which is exact (the result's other bits are the narrower one's);
		 * operands of at most 128 bits stay in 128 */
		int w = bits > 128 ? (ncls(bits) < wmax(a, b) ? ncls(bits) : wmax(a, b)) : 128;
		const char *h = op == '&' ? PFX "and128" : op == '|' ? PFX "or128" : PFX "xor128";
		return CV(fmt("%s(%s, %s)", WN(w, h), tow(a, w), tow(b, w)), lt_int(sgn, bits > w ? w : bits));
	}
	/* both in uint64_t: bitwise ops are exact on two's complement */
	{
		char *e = fmt("(%s %c %s)", lo64(a), op, lo64(b));
		if (sgn)
			e = fmt("((int64_t)%s)", e);
		return CV(e, lt_int(sgn, bits));
	}
}

/* constant integer value of a form, if it is one */
static int const_bool_d(fctx *c, L form, int depth);

static int const_int_d(fctx *c, L form, iv *out, int depth)
{
	if (INTP(form)) {
		*out = INT_IV(form);
		return 1;
	}
	if (SYMBOLP(form)) {
		var *v;
		for (v = c->vars; v; v = v->next)
			if (v->sym == form) {
				if (v->has_const) {
					*out = v->cval;
					return 1;
				}
				return 0;
			}
		if ((SYM_FLAGS(form) & SF_CONST) && (SYM_FLAGS(form) & SF_BOUND) && INTP(SYM_VALUE(form))) {
			*out = INT_IV(SYM_VALUE(form));
			return 1;
		}
		return 0;
	}
	if (!CONSP(form) || depth > 30)
		return 0;
	if (CAR(form) == S_QUOTE && INTP(car(CDR(form)))) {
		*out = INT_IV(car(CDR(form)));
		return 1;
	}
	if (CAR(form) == S_LW_IF) {
		int t;
		ctil_check_if(form);
		t = const_bool_d(c, car(CDR(form)), depth + 1);
		if (t < 0)
			return 0;
		return const_int_d(c, t ? car(CDR(CDR(form))) : car(CDR(CDR(CDR(form)))), out, depth + 1);
	}
	if (SYMBOLP(CAR(form))) {
		static const char *foldable[] = {"+", "-", "*", "ASH", "LOGAND", "LOGIOR", "LOGXOR", "LOGNOT",
						 "1+", "1-", "MIN", "MAX", "ABS", "INTEGER-LENGTH", "LOGCOUNT", "MOD",
						 "REM", "FLOOR", "TRUNCATE", "CEILING", NULL};
		L op = CAR(form), a, vals = NIL;
		if (SYM_FLAGS(op) & SF_MACRO) {
			L e = mexpand(form, c->fenv);
			return e != form && const_int_d(c, e, out, depth + 1);
		}
		static nview foldable_nv[sizeof foldable / sizeof *foldable];
		if (!nv_member(SYM_NV(op), foldable, foldable_nv) || !(SYM_FLAGS(op) & SF_FBOUND))
			return const_call(c, form, out, depth + 1) == CC_INT;
		for (a = CDR(form); CONSP(a); a = CDR(a)) {
			iv v;
			if (!const_int_d(c, CAR(a), &v, depth + 1))
				return 0;
			vals = cons(mk_int(v), vals);
		}
		{
			L r = apply_fn(SYM_FN(op), nreverse(vals));
			if (!INTP(r))
				return 0;
			*out = INT_IV(r);
			return 1;
		}
	}
	return 0;
}

static int const_int(fctx *c, L form, iv *out) { return const_int_d(c, form, out, 0); }

/* a keyword known at compile time (a literal, quoted or not, or a variable bound to one): its number */
static int const_kw(fctx *c, L form, iv *out)
{
	if (CONSP(form) && CAR(form) == S_QUOTE)
		form = car(CDR(form));
	if (SYMBOLP(form) && is_keyword(form)) {
		*out = iv_from_i64(kw_id(form));
		return 1;
	}
	if (SYMBOLP(form)) {
		var *v;
		for (v = c->vars; v; v = v->next)
			if (v->sym == form) {
				if (v->has_const && v->t && v->t->k == LT_KW) {
					*out = v->cval;
					return 1;
				}
				return 0;
			}
	}
	return 0;
}

/* a test whose truth is known at compile time: 1 true, 0 false, -1 unknown */
static int const_bool_d(fctx *c, L form, int depth)
{
	static const int cmps[] = {NM_eq, NM_slash_eq, NM_lt, NM_gt, NM_lt_eq, NM_gt_eq, -1};
	int i;
	if (depth > 30)
		return -1;
	if (form == T)
		return 1;
	if (form == NIL)
		return 0;
	if (INTP(form))
		return 1;
	if (!CONSP(form) || !SYMBOLP(CAR(form)))
		return -1;
	if (sym_is(CAR(form), NV(NOT)) || sym_is(CAR(form), NV(NULL))) {
		int r = const_bool_d(c, car(CDR(form)), depth + 1);
		return r < 0 ? -1 : !r;
	}
	if (CAR(form) == S_LW_IF) {
		int t;
		ctil_check_if(form);
		t = const_bool_d(c, car(CDR(form)), depth + 1);
		if (t < 0)
			return -1;
		return const_bool_d(c, t ? car(CDR(CDR(form))) : car(CDR(CDR(CDR(form)))), depth + 1);
	}
	if ((sym_is(CAR(form), NV(EQ)) || sym_is(CAR(form), NV(EQL))) && list_length(CDR(form)) == 2) {
		iv x, y;
		if (const_kw(c, car(CDR(form)), &x) && const_kw(c, car(CDR(CDR(form))), &y))
			return iv_eq(x, y);
	}
	for (i = 0; cmps[i] >= 0; i++)
		if (sym_is(CAR(form), nm_tab[cmps[i]])) {
			L a, vals = NIL;
			for (a = CDR(form); CONSP(a); a = CDR(a)) {
				iv v;
				if (!const_int_d(c, CAR(a), &v, depth + 1))
					return -1;
				vals = cons(mk_int(v), vals);
			}
			return apply_fn(SYM_FN(CAR(form)), nreverse(vals)) != NIL;
		}
	if (SYM_FLAGS(CAR(form)) & SF_MACRO) {
		L e = mexpand(form, c->fenv);
		return e != form ? const_bool_d(c, e, depth + 1) : -1;
	}
	{
		iv k;
		int r = const_call(c, form, &k, depth + 1);
		return r == CC_NONE ? -1 : r != CC_NIL;
	}
}

static int const_bool(fctx *c, L form) { return const_bool_d(c, form, 0); }

/* A call of a function of the description whose body is one constant (an integer, T, NIL, or a form that folds to
 * one with no variable of the function): that constant, when the arguments have no effect to keep. What such a
 * function gives does not depend on the call, so it is asked once: const_fns maps its name to (function . answer),
 * the answer an integer, T, NIL, or :NONE. It is asked under the function's own macros and with none of the caller's
 * variables, whose names may be its parameters'. A name that ctil's C tests for (names.def: PAR-WORKER) is lowered as
 * its own place says, whatever its body is for the evaluator. */
static L const_fns = ABSENT;
static L host_entry(L sym);

static L const_fn_answer(fctx *c, L op, L fn)
{
	L body = parse_body(FN_BODY(fn), NULL, NULL), e, p;
	fctx own = *c;
	iv k;
	int i;
	for (i = 0; i < NM_COUNT_; i++)
		if (NV_EQ(SYM_NV(op), nm_tab[i]))
			return intern(":NONE");
	if (FN_ENV(fn) != NIL)
		return intern(":NONE");
	for (p = FN_PARAMS(fn); CONSP(p); p = CDR(p))
		if (!SYMBOLP(CAR(p)) || CAR(p) == S_OPTIONAL || CAR(p) == S_KEY || CAR(p) == S_REST || CAR(p) == S_AUX)
			return intern(":NONE"); /* lw_call makes its call anew with every argument */
	for (;;) { /* through (block name x), (progn x) and (the type x) to the one form x; no form is NIL */
		if (CONSP(body) && CDR(body) != NIL)
			return intern(":NONE");
		e = car(body);
		if (CONSP(e) && (sym_is(CAR(e), NV(BLOCK)) || sym_is(CAR(e), NV(THE))))
			body = cdr(CDR(e));
		else if (CONSP(e) && sym_is(CAR(e), NV(PROGN)))
			body = CDR(e);
		else
			break;
	}
	own.vars = NULL;
	own.fenv = FN_FENV(fn);
	if (const_int_d(&own, e, &k, 0))
		return mk_int(k);
	i = const_bool_d(&own, e, 0);
	return i < 0 ? intern(":NONE") : i ? T : NIL;
}

static int const_call(fctx *c, L form, iv *out, int depth)
{
	L op = CAR(form), fn, a, p, v;
	int found;
	if (depth > 30 || !SYMBOLP(op) || (SYM_FLAGS(op) & (SF_SPECOP | SF_MACRO)) || !(SYM_FLAGS(op) & SF_FBOUND) ||
	    KIND(SYM_FN(op)) != K_FN || SYM_HOME(op) == pkg_cl || host_entry(op) != ABSENT)
		return CC_NONE;
	fn = SYM_FN(op);
	if (const_fns == ABSENT) {
		const_fns = mk_hash(0);
		gc_root(&const_fns);
	}
	v = hash_get(const_fns, op, &found);
	if (!found || CAR(v) != fn) { /* or a second definition of the name (NOTINLINE) */
		hash_put(const_fns, op, cons(fn, intern(":NONE"))); /* one that calls itself has no constant */
		v = cons(fn, const_fn_answer(c, op, fn));
		hash_put(const_fns, op, v);
	}
	v = CDR(v);
	if (v != NIL && v != T && !INTP(v))
		return CC_NONE;
	for (a = CDR(form), p = FN_PARAMS(fn); CONSP(a) && CONSP(p); a = CDR(a), p = CDR(p))
		if (!pure_form(c, CAR(a), depth + 1))
			return CC_NONE;
	if (CONSP(a) || CONSP(p))
		return CC_NONE; /* a wrong count: lw_call names it */
	if (INTP(v)) {
		*out = INT_IV(v);
		return CC_INT;
	}
	return v == T ? CC_T : CC_NIL;
}

static int const_small(fctx *c, L form, int *out)
{
	iv v;
	if (!const_int(c, form, &v) || !iv_fits_i64(v) || iv_to_i64(v) > 100000 || iv_to_i64(v) < -100000)
		return 0;
	*out = (int)iv_to_i64(v);
	return 1;
}

/* (byte s p) with constant s and p */
static int const_bytespec(fctx *c, L bs, int *s, int *p)
{
	bs = mexpand(bs, c->fenv);
	if (CONSP(bs) && sym_is(CAR(bs), NV(BYTE)) && const_small(c, car(CDR(bs)), s) &&
	    const_small(c, car(CDR(CDR(bs))), p))
		return 1;
	return 0;
}

/* ---- modular lowering: an expression of type uint64_t equal to the exact
 * value modulo 2^n (n <= 64) ------------------------------------------------- */

static char *mod_fallback(fctx *c, L form, int n)
{
	cv v = lw(c, form, 1);
	need_int(v, form);
	(void)n;
	return lo64(v);
}

static char *lw_modw(fctx *c, L form, int n);
static int binop(L f, nview name, L *x, L *y);

/* (logior (ash V S) (ash V (- S K))), either order, wanted modulo 2^n for n <= K: V rotated left by S within K
 * bits when V is an unsigned variable of at most K bits and S an unsigned variable no greater than K (rotl's
 * expansion, core/bits.lisp). Lowered as one rotate, where the two shifts would each test their count's sign:
 * uint64_t for n <= 64, kit_u128 above. NULL when FORM is not that, or K is not a width the rotates take
 * (up to 64, or 128) */
static char *lw_rot(fctx *c, L form, int n)
{
	int pass;
	if (!CONSP(form) || !sym_is(CAR(form), NV(LOGIOR)) || list_length(CDR(form)) != 2)
		return NULL;
	for (pass = 0; pass < 2; pass++) {
		L a = mexpand(car(CDR(form)), c->fenv), b = mexpand(car(CDR(CDR(form))), c->fenv);
		L v, s, v2, d, s2, kf;
		iv k;
		int kk;
		cv xv, sv;
		if (pass) {
			L t = a;
			a = b;
			b = t;
		}
		if (!binop(a, NV(ASH), &v, &s) || !binop(b, NV(ASH), &v2, &d) || !binop(mexpand(d, c->fenv), NV(minus), &s2, &kf))
			continue;
		if (!SYMBOLP(v) || v != v2 || !SYMBOLP(s) || s != s2 || mexpand(v, c->fenv) != v ||
		    mexpand(s, c->fenv) != s || const_int(c, v, &k) || const_int(c, s, &k) || !const_small(c, kf, &kk))
			continue;
		if (!(kk >= 1 && kk <= 64) && kk != 128)
			continue;
		if (n > kk)
			continue;
		xv = lw(c, v, 1);
		sv = lw(c, s, 1);
		/* V below 2^K, and 0 <= S <= K: S has fewer bits than K + 1 needs */
		if (xv.t->k != LT_INT || xv.t->sgn || xv.t->bits > kk || sv.t->k != LT_INT || sv.t->sgn ||
		    sv.t->bits > 63 || ((uint64_t)1 << sv.t->bits) - 1 > (uint64_t)kk)
			continue;
		if (kk == 128)
			return fmt(n > 64 ? PFX "rotl128(%s, (uint64_t)(%s))" : PFX "lo64(" PFX "rotl128(%s, (uint64_t)(%s)))",
				   tow(xv, 128), sv.e);
		return fmt(PFX "rotl((uint64_t)(%s), (uint64_t)(%s), %d)", xv.e, sv.e, kk);
	}
	return NULL;
}

/* In the body of an independent loop what is wanted modulo 2^32 is computed in 32 bits, not as the low half of 64, so that
   the C compiler has lanes of 32 bits; a host may have no others (VMX), and carries wider ones out one by one */
static int indep_depth;

/* E, a uint64_t, as an operand of arithmetic modulo 2^N, and what comes of it as a uint64_t */
static char *mod_arg(char *e, int n) { return indep_depth && n <= 32 ? fmt("(uint32_t)%s", e) : e; }
static char *mod_res(char *e, int n) { return indep_depth && n <= 32 ? fmt("((uint64_t)%s)", e) : e; }

/* true when FORM is (logand ... K ...) with a constant K of 0 to 31 */
static int below_32(fctx *c, L form)
{
	L a;
	iv k;
	if (!CONSP(form) || !sym_is(CAR(form), NV(LOGAND)))
		return 0;
	for (a = CDR(form); CONSP(a); a = CDR(a))
		if (const_int(c, CAR(a), &k) && !iv_negp(k) && iv_fits_u64(k) && iv_lo(k) <= 31)
			return 1;
	return 0;
}

static char *lw_mod(fctx *c, L form, int n)
{
	iv k;
	L op;
	form = mexpand(form, c->fenv);
	if (const_int(c, form, &k)) {
		uint64_t m = iv_lo(k);
		if (n < 64)
			m &= ((uint64_t)1 << n) - 1;
		return u64_lit(m);
	}
	if (!CONSP(form) || !SYMBOLP(CAR(form)))
		return mod_fallback(c, form, n);
	op = CAR(form);
	if (pf_cur) {
		pf_prim(SYM_NAME(op), lt_int(0, n));
		pf_counted = form;
	}
	{
		char *r = lw_rot(c, form, n);
		if (r)
			return r;
	}
	if (sym_is(op, NV(plus)) || sym_is(op, NV(star)) || sym_is(op, NV(LOGAND)) || sym_is(op, NV(LOGIOR)) ||
	    sym_is(op, NV(LOGXOR))) {
		const char *o = sym_is(op, NV(plus)) ? " + " : sym_is(op, NV(star)) ? " * " : sym_is(op, NV(LOGAND)) ? " & "
						     : sym_is(op, NV(LOGIOR))                       ? " | "
												  : " ^ ";
		L a = CDR(form);
		sbuf b = {0, 0, 0};
		int first = 1;
		if (a == NIL)
			return sym_is(op, NV(star)) ? "UINT64_C(1)" : sym_is(op, NV(LOGAND)) ? "UINT64_MAX" : "UINT64_C(0)";
		/* operands with side effects keep their order: materialise first */
		for (; CONSP(a); a = CDR(a)) {
			char *e = lw_mod(c, CAR(a), n);
			if (CONSP(CDR(a)) && !pure_form(c, CAR(CDR(a)), 0)) {
				char *t = newtmp(c, "m");
				emit(c, "uint64_t %s = %s;", t, e);
				e = t;
			}
			sb_add(&b, first ? "(" : o);
			sb_add(&b, mod_arg(e, n));
			first = 0;
		}
		sb_add(&b, ")");
		return mod_res(sb_take(&b), n);
	}
	if (sym_is(op, NV(minus))) {
		L a = CDR(form);
		if (CDR(a) == NIL)
			return mod_res(fmt(indep_depth && n <= 32 ? "((uint32_t)0 - %s)" : "((uint64_t)0 - %s)",
					   mod_arg(lw_mod(c, CAR(a), n), n)),
				       n);
		{
			sbuf b = {0, 0, 0};
			int first = 1;
			for (; CONSP(a); a = CDR(a)) {
				char *e = lw_mod(c, CAR(a), n);
				if (CONSP(CDR(a)) && !pure_form(c, CAR(CDR(a)), 0)) {
					char *t = newtmp(c, "m");
					emit(c, "uint64_t %s = %s;", t, e);
					e = t;
				}
				sb_add(&b, first ? "(" : " - ");
				sb_add(&b, mod_arg(e, n));
				first = 0;
			}
			sb_add(&b, ")");
			return mod_res(sb_take(&b), n);
		}
	}
	if (sym_is(op, NV(LOGNOT)))
		return fmt("(~%s)", lw_mod(c, car(CDR(form)), n));
	if (sym_is(op, NV(1_plus)))
		return fmt("(%s + 1u)", lw_mod(c, car(CDR(form)), n));
	if (sym_is(op, NV(1_minus)))
		return fmt("(%s - 1u)", lw_mod(c, car(CDR(form)), n));
	if (sym_is(op, NV(ASH))) {
		L x = car(CDR(form)), kf = car(CDR(CDR(form)));
		int sh;
		if (const_small(c, kf, &sh)) {
			if (sh >= 0) {
				if (sh >= n) {
					if (!pure_form(c, x, 0))
						lw(c, x, 0);
					return "UINT64_C(0)";
				}
				return fmt("(%s << %d)", lw_mod(c, x, n - sh), sh);
			}
			/* of a signed value of 32 bits likewise in 32 bits */
			if (indep_depth && sh > -32 && CONSP(x) && SYMBOLP(CAR(x)) && !strcmp(SYM_NAME(CAR(x)), "SEXT") && CONSP(CDR(x)) &&
			    INTP(CAR(CDR(x))) && iv_lo(INT_IV(CAR(CDR(x)))) <= 32) {
				cv xv = need_int(lw(c, x, 1), form);
				if (!is_wide(xv) && xv.t->sgn && xv.t->bits <= 32)
					return fmt("((uint64_t)(int64_t)((int32_t)(%s) >> %d))", xv.e, -sh);
			}
			if (n - sh <= 64)
				return fmt("(%s >> %d)", lw_mod(c, x, n - sh), -sh);
			{
				cv xv = need_int(lw(c, x, 1), form);
				if (is_wide(xv))
					return fmt("%s(%s(%s, %d))", LO64(wcls(xv)), WN(wcls(xv), xv.t->sgn ? PFX "sar128" : PFX "shr128"),
						   xv.e, -sh);
				if (xv.t->sgn)
					return fmt("((uint64_t)" PFX "sar((int64_t)(%s), %d))", xv.e, -sh);
				return fmt("((uint64_t)" PFX "shr((uint64_t)(%s), %d))", xv.e, -sh);
			}
		}
		/* to the right by at most 31: of a value of 32 bits a shift of 32 bits, whose loop is vectors on a host that has
		   no lanes of 64 */
		if (indep_depth && CONSP(kf) && sym_is(CAR(kf), NV(minus)) && CONSP(CDR(kf)) && CDR(CDR(kf)) == NIL &&
		    (pure_form(c, kf, 0) || below_32(c, CAR(CDR(kf))))) {
			cv rv = need_int(lw(c, CAR(CDR(kf)), 1), form);
			if (!is_wide(rv) && !rv.t->sgn && rv.t->bits <= 5) {
				cv xv = need_int(lw(c, x, 1), form);
				if (is_wide(xv))
					return fmt("%s(%s(%s, (uint64_t)(%s)))", LO64(wcls(xv)),
						   WN(wcls(xv), xv.t->sgn ? PFX "sar128" : PFX "shr128"), xv.e, rv.e);
				if (xv.t->bits > 32)
					return xv.t->sgn ? fmt("((uint64_t)" PFX "sar((int64_t)(%s), (uint64_t)(%s)))", xv.e, rv.e)
							 : fmt("((uint64_t)(%s) >> (%s))", xv.e, rv.e);
				return xv.t->sgn ? fmt("((uint64_t)(int64_t)((int32_t)(%s) >> (%s)))", xv.e, rv.e)
						 : fmt("((uint64_t)((uint32_t)(%s) >> (%s)))", xv.e, rv.e);
			}
		}
		{
			cv kv = need_int(lw(c, kf, 1), form);
			if (indep_depth && !kv.t->sgn && kv.t->bits <= 5 && n <= 32)
				return fmt("((uint64_t)((uint32_t)(%s) << (%s)))", lw_mod(c, x, n), kv.e);
			kv.e = cnt64(kv, form);
			if (!kv.t->sgn)
				return fmt(PFX "shl(%s, (uint64_t)(%s))", lw_mod(c, x, n), kv.e);
			{
				cv xv = need_int(lw(c, x, 1), form);
				if (is_wide(xv) && !xv.t->sgn)
					/* a value wider than 64 bits shifted by a count of either sign, modulo 2^n
					   (n <= 64): its low half to the left, the whole value to the right */
					return fmt("((int64_t)(%s) >= 0 ? " PFX "shl(%s(%s), (uint64_t)(%s)) : "
						   "%s(%s(%s, (uint64_t)-(int64_t)(%s))))",
						   kv.e, LO64(wcls(xv)), xv.e, kv.e, LO64(wcls(xv)), WN(wcls(xv), PFX "shr128"), xv.e,
						   kv.e);
				if (is_wide(xv))
					/* a signed value wider than 64 bits likewise, shifted arithmetically
					   to the right */
					return fmt("((int64_t)(%s) >= 0 ? " PFX "shl(%s(%s), (uint64_t)(%s)) : "
						   "%s(%s(%s, (uint64_t)-(int64_t)(%s))))",
						   kv.e, LO64(wcls(xv)), xv.e, kv.e, LO64(wcls(xv)), WN(wcls(xv), PFX "sar128"), xv.e,
						   kv.e);
				if (xv.t->sgn)
					return fmt(PFX "ash_mod((uint64_t)(%s), (int64_t)(%s))", xv.e, kv.e);
				return fmt("((int64_t)(%s) >= 0 ? " PFX "shl((uint64_t)(%s), (uint64_t)(%s)) : "
					   PFX "shr((uint64_t)(%s), (uint64_t)-(int64_t)(%s)))",
					   kv.e, xv.e, kv.e, xv.e, kv.e);
			}
		}
	}
	if (sym_is(op, NV(LDB))) {
		int s, p;
		L x = car(CDR(CDR(form)));
		if (const_bytespec(c, car(CDR(form)), &s, &p) && (p < 0 || s < 0))
			return fmt("(" PFX "trap(\"negative byte specifier\", %s), UINT64_C(0))", where(form));
		if (const_bytespec(c, car(CDR(form)), &s, &p)) {
			int keep = s < n ? s : n, m = p + keep;
			char *e;
			if (m <= 64)
				e = lw_mod(c, x, m);
			else if (m <= 512) {
				int w = ncls(m);
				/* a field of the high half is read from it: through shr128, the vector code clang 22's
				 * SLP vectorizer made of both halves' fields was lowered wrong by x86's AVX-512 code
				 * generator (tests/lower/spucmp.lisp) */
				if (w == 128 && p >= 64)
					e = fmt("(" PFX "hi64(%s) >> %d)", lw_modw(c, x, m), p - 64);
				else
					e = fmt("%s(%s(%s, %d))", LO64(w), WN(w, PFX "shr128"), lw_modw(c, x, m), p);
				return s < n ? fmt("(%s & %s)", e, mask_lit(s)) : e;
			} else {
				cv xv = need_int(lw(c, x, 1), form);
				if (is_wide(xv)) {
					int w = wcls(xv);
					e = p >= w && !xv.t->sgn ? "UINT64_C(0)"
								 : fmt("%s(%s(%s, %d))", LO64(w), WN(w, xv.t->sgn ? PFX "sar128" : PFX "shr128"), xv.e, p);
					return s < n ? fmt("(%s & %s)", e, mask_lit(s)) : e;
				}
				e = fmt("((uint64_t)(%s))", xv.e);
				if (xv.t->sgn && p >= 64)
					return fmt("((uint64_t)(-(int64_t)((int64_t)(%s) < 0)) & %s)", xv.e, mask_lit(keep));
				if (p >= 64)
					return "UINT64_C(0)";
			}
			if (p)
				e = fmt("(%s >> %d)", e, p);
			if (s < n)
				e = fmt("(%s & %s)", e, mask_lit(s));
			return e;
		}
		return mod_fallback(c, form, n);
	}
	if (sym_is(op, NV(DPB))) {
		int s, p;
		if (const_bytespec(c, car(CDR(CDR(form))), &s, &p) && (p < 0 || s < 0))
			return fmt("(" PFX "trap(\"negative byte specifier\", %s), UINT64_C(0))", where(form));
		if (const_bytespec(c, car(CDR(CDR(form))), &s, &p) && p < 64) {
			char *nw = lw_mod(c, car(CDR(form)), n);
			char *x = lw_mod(c, car(CDR(CDR(CDR(form)))), n);
			char *m = fmt("(%s << %d)", mask_lit(s), p);
			return fmt("((%s & ~%s) | ((%s << %d) & %s))", x, m, nw, p, m);
		}
		return mod_fallback(c, form, n);
	}
	if (sym_is(op, NV(IF))) {
		/* ternary when both branches lower without statements */
		sbuf *save = c->out, ba = {0, 0, 0}, bb = {0, 0, 0};
		int kb = const_bool(c, car(CDR(form)));
		cv test;
		if (kb >= 0) /* a test known at compile time: only the live branch, as LW does */
			return lw_mod(c, kb ? car(CDR(CDR(form))) : car(CDR(CDR(CDR(form)))), n);
		test = lw(c, car(CDR(form)), 1);
		char *ea, *eb;
		if (test.t->k != LT_BOOL && test.t->k != LT_NIL) {
			c->out = save;
			return mod_fallback(c, form, n);
		}
		c->out = &ba;
		ea = lw_mod(c, car(CDR(CDR(form))), n);
		c->out = &bb;
		eb = lw_mod(c, car(CDR(CDR(CDR(form)))), n);
		c->out = save;
		if (ba.n == 0 && bb.n == 0)
			return fmt("(%s ? %s : %s)", test.e, ea, eb);
		{
			char *t = newtmp(c, "m");
			emit(c, "uint64_t %s;", t);
			emit(c, "if (%s) {", cond_text(test.e));
			if (ba.n)
				sb_add(c->out, ba.p);
			emit(c, "\t%s = %s;", t, ea);
			emit(c, "} else {");
			if (bb.n)
				sb_add(c->out, bb.p);
			emit(c, "\t%s = %s;", t, eb);
			emit(c, "}");
			free(ba.p);
			free(bb.p);
			return t;
		}
	}
	return mod_fallback(c, form, n);
}

/* modular lowering for 64 < n <= 512: an expression of n's wide class (a
 * <prefix>_u128 up to 128 bits, a <prefix>_u256 up to 256, a <prefix>_u512
 * above; NCLS) equal to the exact value modulo 2^n */

/* the same, in wide class w (at least n's) */
static char *lw_modc(fctx *c, L form, int n, int w)
{
	return mcvt(lw_modw(c, form, n), ncls(n), w);
}

static char *lw_modw(fctx *c, L form, int n)
{
	iv k;
	L op;
	int w = ncls(n);
	form = mexpand(form, c->fenv);
	if (const_int(c, form, &k)) {
		iv m;
		int i;
		for (i = 0; i < IV_WORDS; i++)
			m.w[i] = i * 64 >= n ? 0 : (i + 1) * 64 <= n ? k.w[i] : k.w[i] & (((uint64_t)1 << (n - i * 64)) - 1);
		if (w == 128)
			return fmt(PFX "mk128(UINT64_C(0x%llx), UINT64_C(0x%llx))", (unsigned long long)m.w[1],
				   (unsigned long long)m.w[0]);
		return w == 256 ? mk256_lit(m) : mk512_lit(m);
	}
	if (!CONSP(form) || !SYMBOLP(CAR(form)))
		goto fallback;
	op = CAR(form);
	if (pf_cur) {
		pf_prim(SYM_NAME(op), lt_int(0, n));
		pf_counted = form;
	}
	if (w == 128) {
		char *r = lw_rot(c, form, n);
		if (r)
			return r;
	}
	if (sym_is(op, NV(plus)) || sym_is(op, NV(star)) || sym_is(op, NV(LOGAND)) || sym_is(op, NV(LOGIOR)) ||
	    sym_is(op, NV(LOGXOR)) || sym_is(op, NV(minus))) {
		const char *h = WN(w, sym_is(op, NV(plus)) ? PFX "add128" : sym_is(op, NV(star)) ? PFX "mul128"
				      : sym_is(op, NV(LOGAND))                            ? PFX "and128"
				      : sym_is(op, NV(LOGIOR))                            ? PFX "or128"
				      : sym_is(op, NV(LOGXOR))                            ? PFX "xor128"
											: PFX "sub128");
		L a = CDR(form);
		char *acc;
		if (a == NIL)
			goto fallback;
		if (sym_is(op, NV(minus)) && CDR(a) == NIL)
			return fmt("%s(%s, %s)", WN(w, PFX "sub128"), wzero(w), lw_modw(c, CAR(a), n));
		acc = lw_modw(c, CAR(a), n);
		for (a = CDR(a); CONSP(a); a = CDR(a)) {
			if (!pure_form(c, CAR(a), 0)) {
				char *t = newtmp(c, "m");
				emit(c, "%s %s = %s;", wtype(w), t, acc);
				acc = t;
			}
			acc = fmt("%s(%s, %s)", h, acc, lw_modw(c, CAR(a), n));
		}
		return acc;
	}
	if (sym_is(op, NV(LOGNOT)))
		return fmt("%s(%s)", WN(w, PFX "not128"), lw_modw(c, car(CDR(form)), n));
	if (sym_is(op, NV(ASH))) {
		L x = car(CDR(form));
		int sh;
		if (const_small(c, car(CDR(CDR(form))), &sh)) {
			if (sh >= 0)
				return sh >= n ? (char *)wzero(w) : fmt("%s(%s, %d)", WN(w, PFX "shl128"), lw_modc(c, x, n - sh, w), sh);
			if (n - sh <= w) /* x modulo 2^(n - sh), shifted right */
				return fmt("%s(%s, %d)", WN(w, PFX "shr128"), lw_modc(c, x, n - sh, w), -sh);
			goto fallback;
		}
		{
			/* variable count: left shifts are modular, right shifts need x exact */
			cv kv = need_int(lw(c, car(CDR(CDR(form))), 1), form);
			cv xv = need_int(lw(c, x, 1), form);
			int wx = wcls(xv) > w ? wcls(xv) : w;
			kv.e = cnt64(kv, form);
			char *t = newtmp(c, "k");
			if (xv.t->sgn)
				goto fallback;
			emit(c, "int64_t %s = (int64_t)(%s);", t, kv.t->sgn ? kv.e : fmt(PFX "u2s(%s, 64, %s)", kv.e, where(form)));
			return mcvt(fmt("(%s >= 0 ? %s(%s, (uint64_t)%s) : %s(%s, (uint64_t)-%s))", t, WN(wx, PFX "shl128"),
					tow(xv, wx), t, WN(wx, PFX "shr128"), tow(xv, wx), t),
				    wx, w);
		}
	}
	if (sym_is(op, NV(LDB))) {
		int sz, p;
		if (const_bytespec(c, car(CDR(form)), &sz, &p) && (p < 0 || sz < 0))
			return fmt("(" PFX "trap(\"negative byte specifier\", %s), %s)", where(form), wzero(w));
		if (const_bytespec(c, car(CDR(form)), &sz, &p)) {
			int keep = sz < n ? sz : n, m = p + keep, wm;
			char *e;
			if (m > 512) {
				/* no class holds x modulo 2^m: x exact (512 bits at most), its bits from 512 up its sign's,
				   as lw_mod reads a field past 512 bits; the fallback would lower this LDB again, which
				   lw_prim hands back here */
				cv xv = need_int(lw(c, car(CDR(CDR(form))), 1), form);
				e = fmt("%s(%s, %d)", WN(512, xv.t->sgn ? PFX "sar128" : PFX "shr128"), tow(xv, 512), p);
				if (sz < n)
					e = fmt("%s(%s, %d)", WN(512, PFX "low128"), e, sz);
				return mcvt(e, 512, w);
			}
			if (m < 65)
				m = 65;
			wm = ncls(m) > w ? ncls(m) : w;
			e = fmt("%s(%s, %d)", WN(wm, PFX "shr128"), lw_modc(c, car(CDR(CDR(form))), m, wm), p);
			if (sz < n)
				e = fmt("%s(%s, %d)", WN(wm, PFX "low128"), e, sz);
			return mcvt(e, wm, w);
		}
		goto fallback;
	}
	if (sym_is(op, NV(DPB))) {
		int sz, p;
		if (const_bytespec(c, car(CDR(CDR(form))), &sz, &p) && p >= 0 && sz >= 0 && p + sz <= w) {
			char *x = lw_modw(c, car(CDR(CDR(CDR(form)))), n);
			char *nw = sz > 64 ? lw_modc(c, car(CDR(form)), sz, w) : mcvt(lw_mod(c, car(CDR(form)), sz), 64, w);
			return fmt("%s(%s, %s, %d, %d)", WN(w, PFX "dpb128"), x, nw, sz, p);
		}
		goto fallback;
	}
	if (sym_is(op, NV(IF))) {
		/* each branch modulo 2^n (SEXT's (if (logbitp ...) (- v (ash 1 n)) v),
		 * whose exact value may need more than 512 bits) */
		int kb = const_bool(c, car(CDR(form)));
		cv test;
		sbuf *save = c->out, ba = {0, 0, 0}, bb = {0, 0, 0};
		char *ea, *eb, *t;
		if (kb >= 0)
			return lw_modw(c, kb ? car(CDR(CDR(form))) : car(CDR(CDR(CDR(form)))), n);
		test = lw(c, car(CDR(form)), 1);
		if (test.t->k != LT_BOOL && test.t->k != LT_NIL)
			goto fallback;
		c->out = &ba;
		ea = lw_modw(c, car(CDR(CDR(form))), n);
		c->out = &bb;
		eb = lw_modw(c, car(CDR(CDR(CDR(form)))), n);
		c->out = save;
		/* the test as it is: cond_text takes its outer parentheses off, which a ?: of its own (an AND)
		   needs inside this one */
		if (ba.n == 0 && bb.n == 0)
			return fmt("(%s ? %s : %s)", test.e, ea, eb);
		t = newtmp(c, "m");
		emit(c, "%s %s;", wtype(w), t);
		emit(c, "if (%s) {", cond_text(test.e));
		if (ba.n)
			sb_add(c->out, ba.p);
		emit(c, "\t%s = %s;", t, ea);
		emit(c, "} else {");
		if (bb.n)
			sb_add(c->out, bb.p);
		emit(c, "\t%s = %s;", t, eb);
		emit(c, "}");
		free(ba.p);
		free(bb.p);
		return t;
	}
fallback: {
	cv v = need_int(lw(c, form, 1), form);
	return tow(v, w);
}
}

/* (the (unsigned-byte n) x) / (signed-byte n): the value is asserted to fit,
 * so it is computed modulo 2^n (like SBCL at safety 0) */
static cv lw_the_int(fctx *c, lt *t, L x)
{
	int n = t->bits > 64 ? 64 : t->bits;
	if (t->bits > 64) {
		int w = t->bits > 512 ? 512 : t->bits, k = ncls(w);
		char *e = lw_modw(c, x, w);
		if (t->sgn)
			return CV(w < k ? fmt("%s(%s, %d)", WN(k, PFX "sext128"), e, w) : e, lt_int(1, w > 256 ? 512 : w));
		return CV(w < k ? fmt("%s(%s, %d)", WN(k, PFX "low128"), e, w) : e, lt_int(0, w > 256 ? 512 : w));
	}
	char *e = lw_mod(c, x, n);
	if (!t->sgn)
		return CV(n < 64 ? fmt("(%s & %s)", e, mask_lit(n)) : e, lt_int(0, t->bits));
	if (n == 64)
		return CV(fmt("((int64_t)%s)", e), lt_int(1, 64));
	return CV(fmt("((int64_t)((%s ^ %s) & %s) - (int64_t)%s)", e, u64_lit((uint64_t)1 << (n - 1)), mask_lit(n),
		      u64_lit((uint64_t)1 << (n - 1))),
		  lt_int(1, n));
}

/* ---- comparisons ------------------------------------------------------------------ */

static char *cmp2(cv a, cv b, const char *op, L form)
{
	if (a.t->k == LT_F32 || a.t->k == LT_F64 || b.t->k == LT_F32 || b.t->k == LT_F64)
		return fmt("(%s %s %s)", a.e, op, b.e);
	need_int(a, form);
	need_int(b, form);
	if (is_wide(a) || is_wide(b)) {
		char *x, *y;
		int sg = a.t->sgn || b.t->sgn, w = wmax(a, b);
		const char *lt = WN(w, sg ? PFX "lts128" : PFX "lt128");
		const char *ng = WN(w, PFX "neg128p"), *eq = WN(w, PFX "eq128"), *ult = WN(w, PFX "lt128");
		x = tow(a, w);
		y = tow(b, w);
		if (sg && ((!a.t->sgn && a.t->bits >= w) || (!b.t->sgn && b.t->bits >= w))) {
			/* a signed value against an unsigned one that may have its top
			 * bit set: a negative value is below it, else compare unsigned */
			int a_signed = a.t->sgn;
			const char *s = a_signed ? x : y, *u = a_signed ? y : x;
			const char *rel = op;
			if (!a_signed) /* rewrite u OP s as s OP' u */
				rel = !strcmp(op, "<") ? ">" : !strcmp(op, ">") ? "<" : !strcmp(op, "<=") ? ">=" : !strcmp(op, ">=") ? "<=" : op;
			if (!strcmp(rel, "=="))
				return fmt("(!%s(%s) && %s(%s, %s))", ng, s, eq, s, u);
			if (!strcmp(rel, "!="))
				return fmt("(%s(%s) || !%s(%s, %s))", ng, s, eq, s, u);
			if (!strcmp(rel, "<"))
				return fmt("(%s(%s) || %s(%s, %s))", ng, s, ult, s, u);
			if (!strcmp(rel, "<="))
				return fmt("(%s(%s) || !%s(%s, %s))", ng, s, ult, u, s);
			if (!strcmp(rel, ">"))
				return fmt("(!%s(%s) && %s(%s, %s))", ng, s, ult, u, s);
			return fmt("(!%s(%s) && !%s(%s, %s))", ng, s, ult, s, u);
		}
		if (!strcmp(op, "=="))
			return fmt("%s(%s, %s)", eq, x, y);
		if (!strcmp(op, "!="))
			return fmt("(!%s(%s, %s))", eq, x, y);
		if (!strcmp(op, "<"))
			return fmt("%s(%s, %s)", lt, x, y);
		if (!strcmp(op, ">"))
			return fmt("%s(%s, %s)", lt, y, x);
		if (!strcmp(op, "<="))
			return fmt("(!%s(%s, %s))", lt, y, x);
		return fmt("(!%s(%s, %s))", lt, x, y);
	}
	if (a.t->sgn == b.t->sgn)
		return fmt("((%s)(%s) %s (%s)(%s))", dom(a.t->sgn), a.e, op, dom(a.t->sgn), b.e);
	/* mixed: if the unsigned one fits int64, compare signed */
	if ((!a.t->sgn && a.t->bits < 64) || (!b.t->sgn && b.t->bits < 64))
		return fmt("((int64_t)(%s) %s (int64_t)(%s))", a.e, op, b.e);
	{
		const char *sa = a.e, *sb = b.e;
		int a_signed = a.t->sgn;
		if (!strcmp(op, "=="))
			return a_signed ? fmt(PFX "eq_su(%s, %s)", sa, sb) : fmt(PFX "eq_su(%s, %s)", sb, sa);
		if (!strcmp(op, "!="))
			return a_signed ? fmt("(!" PFX "eq_su(%s, %s))", sa, sb) : fmt("(!" PFX "eq_su(%s, %s))", sb, sa);
		if (!strcmp(op, "<"))
			return a_signed ? fmt(PFX "lt_su(%s, %s)", sa, sb) : fmt(PFX "lt_us(%s, %s)", sa, sb);
		if (!strcmp(op, ">"))
			return a_signed ? fmt(PFX "lt_us(%s, %s)", sb, sa) : fmt(PFX "lt_su(%s, %s)", sb, sa);
		if (!strcmp(op, "<="))
			return a_signed ? fmt("(!" PFX "lt_us(%s, %s))", sb, sa) : fmt("(!" PFX "lt_su(%s, %s))", sb, sa);
		return a_signed ? fmt("(!" PFX "lt_su(%s, %s))", sa, sb) : fmt("(!" PFX "lt_us(%s, %s))", sa, sb);
	}
}

/* Compare a constant with the other operand's range in source order. At a range
   boundary an ordered comparison may reduce to equality even if neither answer
   is certain. lw_compare materialises the operands before folding their values. */
static int cmp_folds(fctx *c, cv a, cv b, const char **pair_op, L fa, L fb)
{
	const char *op = *pair_op;
	iv ka, kb;
	int ha = const_int(c, fa, &ka), hb = const_int(c, fb, &kb);
	if (a.t->k != LT_INT || b.t->k != LT_INT || is_wide(a) || is_wide(b))
		return -1;
	if (!ha && !hb)
		return -1;
	lt *t = ha ? b.t : a.t;
	if (t->bits < 1 || t->bits > 64)
		return -1;
	iv k = ha ? ka : kb, lo, hi;
	if (ha && hb) {
		lo = hi = kb;
	} else if (t->sgn) {
		if (t->bits >= 64) {
			lo = iv_from_i64(INT64_MIN);
			hi = iv_from_i64(INT64_MAX);
		} else {
			int64_t m = (int64_t)1 << (t->bits - 1);
			lo = iv_from_i64(-m);
			hi = iv_from_i64(m - 1);
		}
	} else {
		lo = iv_from_u64(0);
		hi = t->bits >= 64 ? iv_from_u64(UINT64_MAX)
					 : iv_from_u64((UINT64_C(1) << t->bits) - 1);
	}
	int xlo = ha ? iv_cmp(k, hi) : iv_cmp(lo, k);
	int xhi = ha ? iv_cmp(k, lo) : iv_cmp(hi, k);
	if ((xlo == 0 && !strcmp(op, "<=")) || (xhi == 0 && !strcmp(op, ">=")))
		*pair_op = "==";
	else if ((xlo == 0 && !strcmp(op, ">")) || (xhi == 0 && !strcmp(op, "<")))
		*pair_op = "!=";
	if (!strcmp(op, "<"))
		return xlo >= 0 ? 0 : xhi < 0 ? 1 : -1;
	if (!strcmp(op, "<="))
		return xlo > 0 ? 0 : xhi <= 0 ? 1 : -1;
	if (!strcmp(op, ">"))
		return xhi <= 0 ? 0 : xlo > 0 ? 1 : -1;
	if (!strcmp(op, ">="))
		return xhi < 0 ? 0 : xlo >= 0 ? 1 : -1;
	if (!strcmp(op, "=="))
		return xlo > 0 || xhi < 0 ? 0 : xlo == 0 && xhi == 0 ? 1 : -1;
	if (!strcmp(op, "!="))
		return xlo > 0 || xhi < 0 ? 1 : xlo == 0 && xhi == 0 ? 0 : -1;
	return -1;
}

static int fold_pending(const char *e)
{
	/* an expression already a temporary or a literal: no side effect to keep */
	return e && strncmp(e, "UINT64_C(", 9) && strncmp(e, "INT64_C(", 8) && strncmp(e, "t", 1);
}

static cv lw_compare(fctx *c, L form, const char *op)
{
	int n, i;
	cv *v = lw_args(c, CDR(form), &n);
	sbuf b = {0, 0, 0};
	L fa;
	if (n < 1)
		ctil_error(form, "comparison needs arguments");
	if (n == 1)
		return CV("1", lt_k(LT_BOOL));
	if (n > 2)
		for (i = 1; i < n - 1; i++)
			v[i] = materialise(c, v[i]);
	int first = 1;
	for (i = 0, fa = CDR(form); i + 1 < n; i++, fa = CDR(fa)) {
		/* the folded answer replaces the pair, so an operand's side effect runs first */
		if (fold_pending(v[i].e))
			v[i] = materialise(c, v[i]);
		if (fold_pending(v[i + 1].e))
			v[i + 1] = materialise(c, v[i + 1]);
		const char *pair_op = op;
		int f = cmp_folds(c, v[i], v[i + 1], &pair_op, CAR(fa), CAR(CDR(fa)));
		if (f == 0) {
			for (int j = i + 2; j < n; j++)
				if (fold_pending(v[j].e))
					v[j] = materialise(c, v[j]);
			free(b.p);
			return CV("(0)", lt_k(LT_BOOL)); /* one settled false: the conjunction is false */
		}
		if (f == 1)
			continue; /* settled true: it adds nothing to the conjunction */
		if (!first)
			sb_add(&b, " && ");
		sb_add(&b, cmp2(v[i], v[i + 1], pair_op, form));
		first = 0;
	}
	return CV(first ? "(1)" : fmt("(%s)", sb_take(&b)), lt_k(LT_BOOL));
}

/* ---- struct access ------------------------------------------------------------ */

static L struct_slots(L s)
{
	if (S_P_STRUCT_SLOTS == ABSENT)
		lower_syms_init();
	return getprop_sym(s, S_P_STRUCT_SLOTS);
}

static char *slot_path(L s, int idx)
{
	L parent = struct_parent(s);
	int np = parent != NIL ? list_length(struct_slots(parent)) : 0;
	if (idx < np)
		return fmt("base.%s", slot_path(parent, idx));
	return field_cname(s, car(nth(idx, struct_slots(s))));
}

static lt *slot_type(L s, int idx, L form)
{
	L slot = nth(idx, struct_slots(s));
	lt *t = lt_parse(car(CDR(CDR(slot))), form);
	if (!t)
		ctil_error(form, "slot %s of %s needs a :type for run time", SYM_NAME(car(slot)), SYM_NAME(s));
	return t;
}

/* value of a storage location of type t named by the C lvalue lv */
static cv place_value(char *lv, lt *t)
{
	if (t->k == LT_STRUCT)
		return CV(fmt("(&%s)", lv), t);
	return CV(lv, t); /* arrays decay to pointers */
}

static cv lw_struct_ref(fctx *c, L form, int set)
{
	L a = CDR(form);
	cv obj = lw(c, car(a), 1);
	L tsym = car(CDR(a));
	int idx;
	lt *st;
	if (CONSP(tsym) && CAR(tsym) == S_QUOTE)
		tsym = car(CDR(tsym));
	if (!const_small(c, car(CDR(CDR(a))), &idx))
		ctil_error(form, "%%STRUCT-REF needs a constant index");
	if (obj.t->k != LT_STRUCT)
		ctil_error(form, "struct accessor on %s", lt_str(obj.t));
	need_struct(obj.t->sname);
	{
		cv base = CV(obj.e, obj.t);
		lt want;
		memset(&want, 0, sizeof want);
		want.k = LT_STRUCT;
		want.sname = tsym;
		obj = CV(conv(c, base, &want, form), &want);
	}
	st = slot_type(tsym, idx, form);
	if (st->k != LT_STRUCT && st->k != LT_ARRAY)
		pf_mem(st, set);
	{
		char *lv = fmt("(%s)->%s", obj.e, slot_path(tsym, idx));
		if (!set)
			return place_value(lv, st);
		if (st->k == LT_STRUCT || st->k == LT_ARRAY)
			ctil_error(form, "a struct or array slot cannot be replaced at run time");
		{
			cv v = lw(c, car(CDR(CDR(CDR(a)))), 1);
			char *t = newtmp(c, "t");
			emit(c, "%s %s = %s;", lt_ctype(st), t, conv(c, v, st, form));
			emit(c, "%s = %s;", lv, t);
			return CV(t, st);
		}
	}
}

/* ---- arrays ------------------------------------------------------------------- */

static L indep_memos = NIL;  /* classified pure-function memo arrays ((base . slot) ...) for the current loop */
static L all_memo_arrs = NIL; /* all memo arrays classified in this lowering (so helpers emit atomic access too) */
static int indep_in_worker;  /* 1 while lowering the outlined worker body (indep_outline) */

/* Epoch counters for read-only global & global-store GPU buffers (Phase 1.5 resident VRAM pools). */
typedef struct gpu_epoch_ent {
	L sym;
	int slot;
	char *cname;
	struct gpu_epoch_ent *next;
} gpu_epoch_ent;

static gpu_epoch_ent *gpu_epochs;

static int gpu_epoch_enabled(void)
{
	return ctil_opt.multi_target || ctil_opt.gpu_plan;
}

static const char *gpu_epoch_for(L sym, int slot, L form)
{
	gpu_epoch_ent *e;
	gvar *g;
	char *cn;
	if (!gpu_epoch_enabled() || !SYMBOLP(sym))
		return NULL;
	for (e = gpu_epochs; e; e = e->next)
		if (e->sym == sym && e->slot == slot)
			return e->cname;
	g = get_gvar(sym, form);
	cn = slot < 0 ? fmt("ctil_ep_%s", g->cname) : fmt("ctil_ep_%s_%d", g->cname, slot);
	e = ctil_alloc(sizeof *e);
	e->sym = sym;
	e->slot = slot;
	e->cname = cn;
	e->next = gpu_epochs;
	gpu_epochs = e;
	if (ctil_opt.emit_parts > 1 && !lowering_engine) {
		sb_printf(&structs_out, "extern CTIL_PART_VIS uint64_t %s;\n", cn);
		sb_printf(&part0_defs, "CTIL_PART_VIS uint64_t %s = UINT64_C(1);\n", cn);
	} else {
		sb_printf(&structs_out, "static uint64_t %s = UINT64_C(1);\n", cn);
	}
	return cn;
}

static var *find_var(fctx *c, L sym);

/* Match a defstruct slot reader ((%struct-ref obj 'T idx)) or writer ((%struct-set obj 'T idx val)). */
static int fn_is_struct_accessor(L fsym, L *tsym_out, int *slot_out, int *is_set_out)
{
	L fn, body, e, tsym, idxf;
	int is_set = 0;
	if (!SYMBOLP(fsym) || !(SYM_FLAGS(fsym) & SF_FBOUND) || KIND(SYM_FN(fsym)) != K_FN)
		return 0;
	fn = SYM_FN(fsym);
	body = parse_body(FN_BODY(fn), NULL, NULL);
	if (!CONSP(body) || CDR(body) != NIL)
		return 0;
	e = CAR(body);
	for (;;) {
		if (CONSP(e) && SYMBOLP(CAR(e)) && NV_EQ(SYM_NV(CAR(e)), NV(BLOCK)) &&
		    CONSP(CDR(e)) && CONSP(CDR(CDR(e))) && CDR(CDR(CDR(e))) == NIL) {
			e = car(CDR(CDR(e)));
			continue;
		}
		if (CONSP(e) && SYMBOLP(CAR(e)) && NV_EQ(SYM_NV(CAR(e)), NV(THE)) &&
		    CONSP(CDR(e)) && CONSP(CDR(CDR(e)))) {
			e = car(CDR(CDR(e)));
			continue;
		}
		break;
	}
	if (!CONSP(e) || !SYMBOLP(CAR(e)))
		return 0;
	if (NV_EQ(SYM_NV(CAR(e)), NV(pct_STRUCT_REF)))
		is_set = 0;
	else if (NV_EQ(SYM_NV(CAR(e)), NV(pct_STRUCT_SET)))
		is_set = 1;
	else
		return 0;
	tsym = car(CDR(CDR(e)));
	idxf = car(CDR(CDR(CDR(e))));
	if (CONSP(tsym) && CAR(tsym) == S_QUOTE)
		tsym = car(CDR(tsym));
	if (!SYMBOLP(tsym) || !INTP(idxf) || !iv_fits_i64(INT_IV(idxf)))
		return 0;
	if (tsym_out)
		*tsym_out = tsym;
	if (slot_out)
		*slot_out = (int)iv_to_i64(INT_IV(idxf));
	if (is_set_out)
		*is_set_out = is_set;
	return 1;
}

static const char *gpu_epoch_of_form(fctx *c, L af, L fenv)
{
	L e = af;
	var *lv;
	if (!gpu_epoch_enabled())
		return NULL;
	while (CONSP(e) && SYMBOLP(CAR(e)) && NV_EQ(SYM_NV(CAR(e)), NV(THE)) && CONSP(CDR(e)) && CONSP(CDR(CDR(e))))
		e = car(CDR(CDR(e)));
	e = mexpand(e, fenv);
	while (CONSP(e) && SYMBOLP(CAR(e)) && NV_EQ(SYM_NV(CAR(e)), NV(THE)) && CONSP(CDR(e)) && CONSP(CDR(CDR(e))))
		e = car(CDR(CDR(e)));
	if (c && SYMBOLP(e) && (lv = find_var(c, e)))
		return lv->ep_name;
	if (SYMBOLP(e) && (SYM_FLAGS(e) & SF_SPECIAL)) {
		gvar *g = get_gvar(e, af);
		if (g->t->k == LT_ARRAY)
			return gpu_epoch_for(e, -1, af);
	}
	if (CONSP(e) && SYMBOLP(CAR(e)) && NV_EQ(SYM_NV(CAR(e)), NV(pct_STRUCT_REF))) {
		L base = car(CDR(e)), tsym = car(CDR(CDR(e))), idxf = car(CDR(CDR(CDR(e))));
		int idx = -1;
		if (CONSP(tsym) && CAR(tsym) == S_QUOTE)
			tsym = car(CDR(tsym));
		if (SYMBOLP(base) && (SYM_FLAGS(base) & SF_SPECIAL) && !(c && find_var(c, base)) &&
		    SYMBOLP(tsym) && const_small(c, idxf, &idx) && idx >= 0) {
			gvar *g = get_gvar(base, af);
			if (g->t->k == LT_STRUCT) {
				lt *st = slot_type(tsym, idx, af);
				if (st && st->k == LT_ARRAY)
					return gpu_epoch_for(base, idx, af);
			}
		}
	}
	if (CONSP(e) && SYMBOLP(CAR(e)) && CONSP(CDR(e)) && CDR(CDR(e)) == NIL) {
		L tsym = NIL;
		int idx = -1, is_set = 0;
		if (fn_is_struct_accessor(CAR(e), &tsym, &idx, &is_set) && !is_set && idx >= 0) {
			L base = car(CDR(e));
			if (SYMBOLP(base) && (SYM_FLAGS(base) & SF_SPECIAL) && !(c && find_var(c, base))) {
				gvar *g = get_gvar(base, af);
				if (g->t->k == LT_STRUCT) {
					lt *st = slot_type(tsym, idx, af);
					if (st && st->k == LT_ARRAY)
						return gpu_epoch_for(base, idx, af);
				}
			}
		}
	}
	return NULL;
}

static void gpu_epoch_bump_arg(fctx *c, L arg)
{
	const char *ep;
	L e;
	if (!gpu_epoch_enabled() || indep_in_worker)
		return;
	ep = gpu_epoch_of_form(c, arg, c->fenv);
	if (ep) {
		emit(c, "++%s;", ep);
		return;
	}
	e = mexpand(arg, c->fenv);
	if (SYMBOLP(e) && (SYM_FLAGS(e) & SF_SPECIAL) && !find_var(c, e)) {
		gvar *g = get_gvar(e, arg);
		if (g->t->k == LT_STRUCT) {
			L sl = struct_slots(g->t->sname);
			int idx = 0;
			for (; CONSP(sl); sl = CDR(sl), idx++) {
				lt *st = slot_type(g->t->sname, idx, arg);
				if (st && st->k == LT_ARRAY) {
					const char *sep = gpu_epoch_for(e, idx, arg);
					if (sep)
						emit(c, "++%s;", sep);
				}
			}
		}
	}
}

static void indep_record_memos(L memos)
{
	for (; CONSP(memos); memos = CDR(memos)) {
		L m = CAR(memos), p;
		int seen = 0;
		for (p = all_memo_arrs; CONSP(p); p = CDR(p))
			if (CAR(CAR(p)) == CAR(m) && iv_cmp(INT_IV(CDR(CAR(p))), INT_IV(CDR(m))) == 0)
				seen = 1;
		if (!seen)
			all_memo_arrs = cons(m, all_memo_arrs);
	}
}

static var *find_var(fctx *c, L sym);

static int indep_is_memo_arr(fctx *c, L af, L fenv)
{
	L e, p;
	var *lv;
	if (!indep_in_worker && all_memo_arrs == NIL)
		return 0;
	e = mexpand(af, fenv);
	if (c && SYMBOLP(e) && (lv = find_var(c, e)) && lv->memo_arr)
		return 1;
	for (int pass = 0; pass < 2; pass++) {
		L list = pass == 0 ? (indep_in_worker ? indep_memos : NIL) : all_memo_arrs;
		for (p = list; CONSP(p); p = CDR(p)) {
			L base = CAR(CAR(p));
			int slot = (int)iv_to_i64(INT_IV(CDR(CAR(p))));
			if (slot < 0 && e == base)
				return 1;
			if (slot >= 0 && CONSP(e) && SYMBOLP(CAR(e)) && NV_EQ(SYM_NV(CAR(e)), NV(pct_STRUCT_REF)) &&
			    car(CDR(e)) == base && INTP(car(CDR(CDR(CDR(e))))) &&
			    (int)iv_to_i64(INT_IV(car(CDR(CDR(CDR(e)))))) == slot)
				return 1;
		}
	}
	return 0;
}

static cv lw_aref(fctx *c, L form, int set)
{
	/* (aref a i) / (svref a i) / set: (%set-svref a i v) or (funcall #'(setf aref) v a i) */
	L a = CDR(form);
	L af, idxf, vf = ABSENT;
	cv arr, idx;
	char *lv;
	int memo_atomic = 0;
	if (set == 1) { /* %set-svref a i v */
		af = car(a);
		idxf = car(CDR(a));
		vf = car(CDR(CDR(a)));
	} else if (set == 2) { /* (setf aref) v a i */
		vf = car(a);
		af = car(CDR(a));
		idxf = car(CDR(CDR(a)));
	} else {
		af = car(a);
		idxf = car(CDR(a));
	}
	if (set == 2) {
		cv v;
		a = CDR(a); /* skip the function designator of the FUNCALL */
		vf = car(a);
		af = car(CDR(a));
		idxf = car(CDR(CDR(a)));
		memo_atomic = indep_is_memo_arr(c, af, c->fenv);
		v = lw(c, vf, 1);
		v = materialise(c, v);
		arr = lw(c, af, 1);
		idx = lw(c, idxf, 1);
		if (arr.t->k != LT_ARRAY)
			ctil_error(form, "AREF of %s", lt_str(arr.t));
		need_int(idx, form);
		lv = fmt("(%s)[" PFX "index((int64_t)%s, %s, %s)]", arr.e, to_dom(idx, 1, form), arr_bound(arr.t), where(form));
		if (arr.t->elem->k == LT_STRUCT || arr.t->elem->k == LT_ARRAY)
			ctil_error(form, "struct or array elements cannot be replaced at run time");
		pf_mem(arr.t->elem, 1);
		if (memo_atomic)
			emit(c, "CTIL_MEMO_STORE(&(%s), (%s)(%s));", lv, lt_ctype(arr.t->elem), conv(c, v, arr.t->elem, form));
		else
			emit(c, "%s = %s;", lv, conv(c, v, arr.t->elem, form));
		{
			const char *ep = gpu_epoch_of_form(c, af, c->fenv);
			if (ep && !indep_in_worker)
				emit(c, "++%s;", ep);
		}
		return v;
	}
	memo_atomic = indep_is_memo_arr(c, af, c->fenv);
	arr = lw(c, af, 1);
	idx = lw(c, idxf, 1);
	if (arr.t->k != LT_ARRAY)
		ctil_error(form, "AREF of %s", lt_str(arr.t));
	need_int(idx, form);
	{
		char *ie;
		iv k;
		if (!arr.t->ne && const_int(c, idxf, &k) && !iv_negp(k) && iv_fits_u64(k) && iv_lo(k) < (uint64_t)arr.t->n)
			ie = fmt("%llu", (unsigned long long)iv_lo(k));
		else
			ie = fmt(PFX "index(%s, %s, %s)", to_dom(idx, 1, form), arr_bound(arr.t), where(form));
		lv = fmt("(%s)[%s]", arr.e, ie);
	}
	pf_mem(arr.t->elem, set != 0);
	if (!set) {
		if (memo_atomic) {
			char *t = newtmp(c, "m");
			emit(c, "%s %s = CTIL_MEMO_LOAD(&(%s));", lt_ctype(arr.t->elem), t, lv);
			return CV(t, arr.t->elem);
		}
		return place_value(lv, arr.t->elem);
	}
	{
		cv v = lw(c, vf, 1);
		char *t = newtmp(c, "t");
		if (arr.t->elem->k == LT_STRUCT || arr.t->elem->k == LT_ARRAY)
			ctil_error(form, "struct or array elements cannot be replaced at run time");
		emit(c, "%s %s = %s;", lt_ctype(arr.t->elem), t, conv(c, v, arr.t->elem, form));
		if (memo_atomic)
			emit(c, "CTIL_MEMO_STORE(&(%s), %s);", lv, t);
		else
			emit(c, "%s = %s;", lv, t);
		{
			const char *ep = gpu_epoch_of_form(c, af, c->fenv);
			if (ep && !indep_in_worker)
				emit(c, "++%s;", ep);
		}
		return CV(t, arr.t->elem);
	}
}

/* ---- variables ------------------------------------------------------------------- */

static var *find_var(fctx *c, L sym)
{
	var *v;
	for (v = c->vars; v; v = v->next)
		if (v->sym == sym)
			return v;
	return NULL;
}

static cv lw_symbol(fctx *c, L sym, L form)
{
	var *v;
	if (sym == T)
		return CV("1", lt_k(LT_BOOL));
	if (sym == NIL)
		return CV("0", lt_k(LT_NIL));
	if (is_keyword(sym)) {
		int id = kw_id(sym);
		return CV(fmt("((uint32_t)%d)", id), lt_kw_const(id));
	}
	v = find_var(c, sym);
	if (v)
		return CV(v->c, v->t);
	if ((SYM_FLAGS(sym) & SF_CONST) && (SYM_FLAGS(sym) & SF_BOUND)) {
		L val = SYM_VALUE(sym);
		if (INTP(val)) {
			cv r = int_lit(INT_IV(val));
			if (!r.e)
				ctil_error(form, "constant %s exceeds 64 bits", SYM_NAME(sym));
			return r;
		}
		if (KIND(val) == K_FLT)
			return CV(flt_lit(FLT_V(val), FLT_DBL(val)), lt_k(FLT_DBL(val) ? LT_F64 : LT_F32));
		if (val == T)
			return CV("1", lt_k(LT_BOOL));
		if (val == NIL)
			return CV("0", lt_k(LT_NIL));
		ctil_error(sym, "constant has no runtime representation");
	}
	if (SYM_FLAGS(sym) & SF_SPECIAL) {
		gvar *g = get_gvar(sym, form);
		return place_value(g->expr, g->t);
	}
	ctil_error(sym, "unbound variable at run time");
}

static void decl_types(L decls, L *types)
{
	/* collect (var . typespec) from (declare (type T v...)) and (declare (T v...)) */
	L d, s;
	for (d = decls; CONSP(d); d = CDR(d))
		for (s = CDR(CAR(d)); CONSP(s); s = CDR(s)) {
			L spec = CAR(s), vs, ty;
			if (!CONSP(spec))
				continue;
			if (sym_is(CAR(spec), NV(TYPE))) {
				ty = car(CDR(spec));
				vs = CDR(CDR(spec));
			} else if (sym_is(CAR(spec), NV(IGNORE)) || sym_is(CAR(spec), NV(IGNORABLE)) ||
				   sym_is(CAR(spec), NV(OPTIMIZE)) || sym_is(CAR(spec), NV(INLINE)) ||
				   sym_is(CAR(spec), NV(NOTINLINE)) || sym_is(CAR(spec), NV(DYNAMIC_EXTENT)) ||
				   sym_is(CAR(spec), NV(FTYPE)) || sym_is(CAR(spec), NV(SPECIAL)) ||
				   sym_is(CAR(spec), NV(INDEPENDENT))) {
				continue;
			} else {
				ty = CAR(spec);
				vs = CDR(spec);
			}
			for (; CONSP(vs); vs = CDR(vs))
				*types = cons(cons(CAR(vs), ty), *types);
		}
}

static L decl_type_of(L types, L sym)
{
	for (; CONSP(types); types = CDR(types))
		if (CAR(CAR(types)) == sym)
			return CDR(CAR(types));
	return ABSENT;
}

static var *bind_local(fctx *c, L sym, lt *t, int declared, L key)
{
	var *v = ctil_alloc(sizeof *v);
	if (SYM_FLAGS(sym) & SF_SPECIAL)
		ctil_error(sym, "binding the special variable %s at run time is not supported", SYM_NAME(sym));
	v->sym = sym;
	v->c = fmt("%s_%d", mangle_var("v_", sym), ++c->tmp);
	v->t = t;
	v->declared = declared;
	v->key = key;
	v->next = c->vars;
	c->vars = v;
	return v;
}

/* ---- control forms ---------------------------------------------------------------- */

/* ---- weak waits (src/core/wait.lisp) -----------------------------------------------
 *
 * In a body, the first (wait-for (W) usec) of a weak wait starts at the head
 * of the body: the read of W's clock moves there, so the wait overlaps the
 * work before it, when that work reads no clock, waits for nothing and calls
 * no host function but those LOCK-FREE-HOSTS lists (W's clock excepted). The
 * walk goes into the functions the forms call, every branch taken; the body
 * becomes (let ((#:start (CLOCK))) f1 ... (wait-until (W) (+ #:start usec)) ...).
 * A strong wait, and a weak one after work that fails the walk, lower as
 * written. */

static int core_sym(L s, nview name);
static int kw_is(L x, nview name);
static L core_value(const char *name);
static int hoist_walk(L clock, L form, L fenv, L seen, int depth);

static int hoist_walk_list(L clock, L forms, L fenv, L seen, int depth)
{
	for (; CONSP(forms); forms = CDR(forms))
		if (!hoist_walk(clock, CAR(forms), fenv, seen, depth))
			return 0;
	return 1;
}

static int hoist_walk(L clock, L form, L fenv, L seen, int depth)
{
	L op, a, m, f;
	nview nv = NV_NONE;
	int found;
	if (!CONSP(form))
		return 1;
	if (depth > 2000)
		return 0;
	op = CAR(form);
	a = CDR(form);
	if (!SYMBOLP(op))
		return hoist_walk_list(clock, form, fenv, seen, depth + 1);
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_FUNCTION || op == S_DECLARE || NV_EQ(nv, NV(GO)))
		return 1;
	if (core_sym(op, NV(WAIT_FOR)) || core_sym(op, NV(WAIT_UNTIL)))
		return 0;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			L b;
			for (b = car(a); CONSP(b); b = CDR(b))
				if (CONSP(CAR(b)) && !hoist_walk(clock, car(CDR(CAR(b))), fenv, seen, depth + 1))
					return 0;
			return hoist_walk_list(clock, cdr(a), fenv, seen, depth + 1);
		}
		if (NV_EQ(nv, NV(MACROLET)))
			return hoist_walk_list(clock, cdr(a), fenv_add_macrolet(car(a), fenv), seen, depth + 1);
		if (NV_EQ(nv, NV(BLOCK)) || NV_EQ(nv, NV(RETURN_FROM)) || NV_EQ(nv, NV(THE)) || NV_EQ(nv, NV(EVAL_WHEN)))
			return hoist_walk_list(clock, cdr(a), fenv, seen, depth + 1);
		return hoist_walk_list(clock, a, fenv, seen, depth + 1);
	}
	m = mexpand(form, fenv);
	if (m != form)
		return hoist_walk(clock, m, fenv, seen, depth + 1);
	if (op == clock)
		return 0;
	if (host_entry(op) != ABSENT) {
		for (f = core_value("*CTIL-LOCK-FREE-HOSTS*"); CONSP(f); f = CDR(f))
			if (CAR(f) == op)
				break;
		if (!CONSP(f))
			return 0;
	} else if ((SYM_FLAGS(op) & SF_FBOUND) && KIND(SYM_FN(op)) == K_FN) {
		hash_get(seen, op, &found);
		if (!found) {
			L fn = SYM_FN(op);
			hash_put(seen, op, T);
			if (!hoist_walk_list(clock, parse_body(FN_BODY(fn), NULL, NULL), FN_FENV(fn), seen, depth + 1))
				return 0;
		}
	}
	return hoist_walk_list(clock, a, fenv, seen, depth + 1);
}

static L hoist_seen = ABSENT; /* the functions one hoist's walk went into: a hash table */

/* BODY with the start of its first weak WAIT-FOR at its head, or BODY */
static L weak_wait_hoist(fctx *c, L body)
{
	L memo, p, before = NIL, wf = ABSENT, weakp, findw, clock, start, rest, out;
	int k;
	if (!CONSP(body) || !CONSP(CDR(body)))
		return body;
	if ((memo = memo_get(body, 8)) != ABSENT)
		return memo;
	weakp = sym_in("CORE", "WAIT-WEAK-P");
	findw = sym_in("CORE", "FIND-WAIT");
	out = body;
	for (p = body, k = 0; weakp != ABSENT && findw != ABSENT && CONSP(p); p = CDR(p), k++) {
		L f = CAR(p);
		if (CONSP(f) && core_sym(CAR(f), NV(WAIT_FOR)) && CONSP(CDR(f)) && CONSP(car(CDR(f)))) {
			L name = car(car(CDR(f)));
			if (k > 0 &&
			    eval(list3(weakp, list2(S_QUOTE, name), list2(S_QUOTE, f)), NIL, NIL) != NIL)
				wf = p;
			break;
		}
	}
	if (wf != ABSENT) {
		L f = CAR(wf), name = car(car(CDR(f)));
		L entry = eval(list3(findw, list2(S_QUOTE, name), list2(S_QUOTE, f)), NIL, NIL);
		clock = ABSENT;
		for (p = CDR(entry); CONSP(p) && CONSP(CDR(p)); p = CDR(CDR(p)))
			if (kw_is(CAR(p), NV(k_CLOCK)))
				clock = CAR(CDR(p));
		if (hoist_seen == ABSENT)
			gc_root(&hoist_seen);
		hoist_seen = mk_hash(0);
		for (p = body; p != wf; p = CDR(p))
			if (!hoist_walk(clock, CAR(p), c->fenv, hoist_seen, 0))
				break;
		if (p == wf && clock != ABSENT) {
			start = make_symbol("START");
			for (p = body; p != wf; p = CDR(p))
				before = cons(CAR(p), before);
			rest = cons(list3(sym_in("CORE", "WAIT-UNTIL"), car(CDR(f)),
					  list3(sym_in("COMMON-LISP", "+"), start, car(CDR(CDR(f))))),
				    CDR(wf));
			for (; CONSP(before); before = CDR(before))
				rest = cons(CAR(before), rest);
			out = list1(cons(sym_in("COMMON-LISP", "LET"),
					 cons(list1(list2(start, list1(clock))), rest)));
		}
	}
	memo_put(body, 8, out);
	return out;
}

/* lower body forms; the last one's value if want */
static cv lw_progn(fctx *c, L body, int want)
{
	cv r = CV("0", lt_k(LT_NIL));
	body = weak_wait_hoist(c, body);
	if (body == NIL)
		return want ? r : CV(NULL, lt_k(LT_NONE));
	for (; CONSP(body); body = CDR(body)) {
		int last;
		/* a run of output forms: one form (docs/ctil.md, "Text"), the same object on each pass */
		if (text_form_p(CAR(body))) {
			if (c->sp)
				c->sp->has_text_host = 1;
			L m = memo_get(body, 20), e;
			if (m == ABSENT) {
				for (e = body; CONSP(e) && text_form_p(CAR(e)); e = CDR(e))
					;
				{
					L run = NIL, q;
					for (q = body; q != e; q = CDR(q))
						run = cons(CAR(q), run);
					m = cons(text_rewrite(nreverse(run)), e);
				}
				memo_put(body, 20, m);
			}
			r = CDR(m) == NIL ? lw_tail(c, CAR(m), want) : lw(c, CAR(m), 0);
			for (; CDR(body) != CDR(m); body = CDR(body))
				;
			continue;
		}
		last = CDR(body) == NIL;
		r = last ? lw_tail(c, CAR(body), want) : lw(c, CAR(body), 0);
	}
	return r;
}

/* a declared type, or (%below n) (a counter that never exceeds the integer
 * variable n, see dotimes in the prelude): n's width, unsigned */
static lt *below_type(fctx *c, L dt, L form)
{
	if (CONSP(dt) && sym_is(CAR(dt), NV(pct_BELOW))) {
		var *v = find_var(c, car(CDR(dt)));
		iv k;
		if (v && v->has_const && !iv_negp(v->cval))
			return lt_int(0, iv_length(v->cval) ? iv_length(v->cval) : 1);
		if (v && v->t->k == LT_INT)
			return lt_int(0, v->t->sgn ? (v->t->bits > 1 ? v->t->bits - 1 : 1) : v->t->bits);
		if (const_int(c, car(CDR(dt)), &k) && !iv_negp(k))
			return lt_int(0, iv_length(k) ? iv_length(k) : 1);
		/* unknown: as wide as a counter can usefully be (inferring it from its
		   initial 0 would make it one bit) */
		return lt_int(0, 64);
	}
	return lt_parse(dt, form);
}

/* a variable bound to a constant, never assigned (optimistic: an assignment
 * found later marks it and the function is lowered again) */
static void note_const(fctx *c, var *v, L init, L key)
{
	iv k;
	uint32_t e;
	if (v->t && v->t->k == LT_KW) {
		if (!const_kw(c, init, &k))
			return;
	} else if (!is_int(CV(NULL, v->t)) || !const_int(c, init, &k))
		return;
	e = store_entry(c, key, v->sym);
	if (!e) {
		store_seed(c, key, v->sym, v->t);
		e = store_entry(c, key, v->sym);
	}
	if (e && !ts_assigned[e]) {
		v->has_const = 1;
		v->cval = k;
	}
}

/* emit "<type> res;" + captured statements + "res = value;" for a value that
 * must escape a C scope */
static cv lw_let(fctx *c, L form, int seq)
{
	L bindings = car(CDR(form)), decls = NIL, types = NIL, body, b;
	var *saved = c->vars;
	sbuf inner = {0, 0, 0}, *save_out = c->out;
	cv r;
	int want = 1;
	body = parse_body(CDR(CDR(form)), &decls, NULL);
	decl_types(decls, &types);
	c->out = &inner;
	c->ind++;
	{
		/* parallel let: evaluate all inits before binding */
		int n = list_length(bindings), i;
		cv *vals = ctil_alloc(sizeof(cv) * (size_t)(n ? n : 1));
		L *syms = ctil_alloc(sizeof(L) * (size_t)(n ? n : 1));
		L *inits = ctil_alloc(sizeof(L) * (size_t)(n ? n : 1));
		for (i = 0, b = bindings; CONSP(b); b = CDR(b), i++) {
			L x = CAR(b);
			L init = CONSP(x) ? car(CDR(x)) : NIL;
			syms[i] = CONSP(x) ? CAR(x) : x;
			inits[i] = init;
			vals[i] = lw(c, init, 1);
			if (!seq && n > 1)
				vals[i] = materialise(c, vals[i]);
			if (seq) {
				L dt = decl_type_of(types, syms[i]);
				lt *t = dt != ABSENT ? below_type(c, dt, form) : NULL;
				var *v;
				if (!t) {
					lt *st = store_get(c, form, syms[i]);
					t = lt_clamp(vals[i].t);
					if (st)
						t = lt_join(st, t);
					if (!st)
						store_seed(c, form, syms[i], t);
					else if (!lt_same(st, t))
						store_join(c, form, syms[i], t);
					t = lt_clamp(t);
				}
				if (t->k == LT_BOT && c->changed)
					t = lt_int(0, 1); /* a recursive call's result, not known yet: the next pass has it */
				if (t->k == LT_NONE || t->k == LT_BOT)
					ctil_error(form, "cannot infer a runtime type for %s", SYM_NAME(syms[i]));
				v = bind_local(c, syms[i], t, dt != ABSENT, form);
				if (t->k == LT_NIL)
					t = lt_k(LT_BOOL), v->t = t;
				if (CONSP(CAR(b)) && indep_is_memo_arr(c, car(CDR(CAR(b))), c->fenv))
					v->memo_arr = 1;
				if (CONSP(CAR(b)))
					v->ep_name = gpu_epoch_of_form(c, car(CDR(CAR(b))), c->fenv);
				note_const(c, v, CONSP(CAR(b)) ? car(CDR(CAR(b))) : NIL, form);
				emit(c, "%s %s = %s;", lt_ctype(t), v->c, conv(c, vals[i], t, form));
			}
		}
		if (!seq)
			for (i = 0; i < n; i++) {
				L dt = decl_type_of(types, syms[i]);
				lt *t = dt != ABSENT ? below_type(c, dt, form) : NULL;
				var *v;
				if (!t) {
					lt *st = store_get(c, form, syms[i]);
					t = lt_clamp(vals[i].t);
					if (st)
						t = lt_join(st, t);
					if (!st)
						store_seed(c, form, syms[i], t);
					else if (!lt_same(st, t))
						store_join(c, form, syms[i], t);
					t = lt_clamp(t);
				}
				if (t->k == LT_NIL)
					t = lt_k(LT_BOOL);
				if (t->k == LT_BOT && c->changed)
					t = lt_int(0, 1); /* a recursive call's result, not known yet: the next pass has it */
				if (t->k == LT_NONE || t->k == LT_BOT)
					ctil_error(form, "cannot infer a runtime type for %s", SYM_NAME(syms[i]));
				v = bind_local(c, syms[i], t, dt != ABSENT, form);
				if (indep_is_memo_arr(c, inits[i], c->fenv))
					v->memo_arr = 1;
				v->ep_name = gpu_epoch_of_form(c, inits[i], c->fenv);
				note_const(c, v, inits[i], form);
				emit(c, "%s %s = %s;", lt_ctype(t), v->c, conv(c, vals[i], t, form));
			}
	}
	r = lw_progn(c, body, want);
	c->ind--;
	c->out = save_out;
	c->vars = saved;
	if (r.e && r.t->k != LT_NONE && r.t->k != LT_BOT) {
		lt *rt = lt_clamp(r.t);
		char *res = newtmp(c, "r");
		emit(c, "%s %s;", lt_ctype(rt), res);
		emit(c, "{");
		sb_add(c->out, inner.p ? inner.p : "");
		emit(c, "\t%s = %s;", res, conv(c, r, rt, form));
		emit(c, "}");
		free(inner.p);
		return CV(res, rt);
	}
	emit(c, "{");
	sb_add(c->out, inner.p ? inner.p : "");
	emit(c, "}");
	free(inner.p);
	return CV(NULL, r.t ? r.t : lt_k(LT_NONE));
}

static cv lw_setq(fctx *c, L form)
{
	L p;
	cv r = CV("0", lt_k(LT_NIL));
	for (p = CDR(form); CONSP(p); p = CDR(CDR(p))) {
		L sym = CAR(p);
		cv v = lw(c, car(CDR(p)), 1);
		var *lv = find_var(c, sym);
		if (lv) {
			if (lv->key != ABSENT) {
				uint32_t e = store_entry(c, lv->key, sym);
				if (e && !ts_assigned[e]) {
					ts_assigned[e] = 1;
					if (lv->has_const)
						c->changed = 1;
				}
				lv->has_const = 0;
			}
			if (!lv->declared && lv->key != ABSENT) {
				lt *j = lt_clamp(lt_join(lv->t, lt_clamp(v.t)));
				if (!lt_same(j, lv->t))
					store_join(c, lv->key, sym, j);
			}
			emit(c, "%s = %s;", lv->c, conv(c, v, lv->t, form));
			r = CV(lv->c, lv->t);
		} else if (SYMBOLP(sym) && (SYM_FLAGS(sym) & SF_SPECIAL) && !(SYM_FLAGS(sym) & SF_CONST)) {
			gvar *g = get_gvar(sym, form);
			if (g->t->k == LT_STRUCT || g->t->k == LT_ARRAY)
				ctil_error(form, "a struct or array global cannot be replaced at run time");
			emit(c, "%s = %s;", g->expr, conv(c, v, g->t, form));
			r = CV(g->expr, g->t);
		} else
			ctil_error(form, "SETQ of %s at run time", SYMBOLP(sym) ? SYM_NAME(sym) : "?");
	}
	return r;
}

static int test_kind(cv t)
{
	/* 1 always true, 0 always false, -1 depends */
	if (t.t->k == LT_NIL)
		return 0;
	if (t.t->k == LT_BOOL)
		return t.e && !strcmp(t.e, "1") ? 1 : t.e && !strcmp(t.e, "0") ? 0 : -1;
	return 1; /* any non-nil value is true */
}

/* the deepest nesting of brackets in the C expression E */
static int paren_depth(const char *e)
{
	int d = 0, most = 0;
	for (; e && *e; e++) {
		if (*e == '(' || *e == '[') {
			if (++d > most)
				most = d;
		} else if (*e == ')' || *e == ']')
			d--;
	}
	return most;
}

/* A chain of IFs as values (a decoder's tree) nests one ?: per IF; past
 * CTIL_IF_DEPTH brackets a C compiler refuses it (clang: 256), and so with
 * blocks: an IF whose statements are nested past CTIL_IF_DEPTH / 2 blocks.
 * Such an IF, and each IF around it, is lowered as statements without
 * nesting: the then-branch jumps past the else-branch (labels ctil_flat_N). */
#define CTIL_IF_DEPTH 200
#define CTIL_FLAT_MARK "ctil_flat_"

static cv lw_if(fctx *c, L form, int want)
{
	L thenf = car(CDR(CDR(form))), elsef = car(CDR(CDR(CDR(form))));
	int kb;
	ctil_check_if(form);
	kb = const_bool(c, car(CDR(form)));
	cv test;
	if (kb >= 0) /* a test known at compile time: only the live branch */
		return lw_tail(c, kb ? thenf : elsef, want);
	test = lw(c, car(CDR(form)), 1);
	sbuf ba = {0, 0, 0}, bb = {0, 0, 0}, *save = c->out;
	cv a, b;
	int k = test_kind(test);
	if (k >= 0) {
		/* the test is constant; it was evaluated for its effects */
		return lw_tail(c, k ? thenf : elsef, want);
	}
	c->out = &ba;
	c->ind++;
	a = lw_tail(c, thenf, want);
	c->ind--;
	c->out = &bb;
	c->ind++;
	b = lw_tail(c, elsef, want);
	c->ind--;
	c->out = save;
	if (!want) {
		if ((bb.n && strstr(bb.p, CTIL_FLAT_MARK)) || c->ind > CTIL_IF_DEPTH / 2) {
			/* statements nested past CTIL_IF_DEPTH / 2 blocks (a decoder's
			   tree of statements): flat, as below */
			char *done = newtmp(c, CTIL_FLAT_MARK);
			emit(c, "if (%s) {", cond_text(test.e));
			if (ba.n)
				sb_add(c->out, ba.p);
			emit(c, "\tgoto %s;", done);
			emit(c, "}");
			if (bb.n)
				sb_add(c->out, bb.p);
			emit(c, "%s:;", done);
			free(ba.p);
			free(bb.p);
			return CV(NULL, lt_k(LT_NONE));
		}
		emit(c, "if (%s) {", cond_text(test.e));
		if (ba.n)
			sb_add(c->out, ba.p);
		if (bb.n) {
			emit(c, "} else {");
			sb_add(c->out, bb.p);
		}
		emit(c, "}");
		free(ba.p);
		free(bb.p);
		return CV(NULL, lt_k(LT_NONE));
	}
	{
		lt *rt;
		/* a branch that never ends (bottom) and gives no C expression, as a LET around a LOOP left only by a
		   RETURN-FROM of the function: "0", as GO's and RETURN-FROM's, so that the IF keeps the other
		   branch's value (tests/lower/loopbot.lisp) */
		if (a.t && a.t->k == LT_BOT && !a.e)
			a.e = "0";
		if (b.t && b.t->k == LT_BOT && !b.e)
			b.e = "0";
		rt = lt_clamp(lt_join(a.t, b.t));
		if (a.t->k == LT_BOT && b.t->k == LT_BOT) {
			/* neither branch ends (a RETURN in one, a RETURN-FROM the function in the other): the IF gives
			   no value either, and no variable of C type void holds one (tests/lower/ifbot.lisp) */
			emit(c, "if (%s) {", cond_text(test.e));
			if (ba.n)
				sb_add(c->out, ba.p);
			emit(c, "} else {");
			if (bb.n)
				sb_add(c->out, bb.p);
			emit(c, "}");
			free(ba.p);
			free(bb.p);
			return CV("0", lt_k(LT_BOT));
		}
		if (rt->k == LT_NONE || !a.e || !b.e || a.t->k == LT_NONE || b.t->k == LT_NONE) {
			/* no usable value: still lower both branches, and a branch's
			   value that is dropped is still evaluated if it may have effects
			   (a host call's result, say, beside NIL) */
			emit(c, "if (%s) {", cond_text(test.e));
			if (ba.n)
				sb_add(c->out, ba.p);
			if (a.e && a.t->k != LT_NONE && a.t->k != LT_BOT && !pure_form(c, thenf, 0)) {
				c->ind++;
				emit(c, "(void)(%s);", a.e);
				c->ind--;
			}
			emit(c, "} else {");
			if (bb.n)
				sb_add(c->out, bb.p);
			if (b.e && b.t->k != LT_NONE && b.t->k != LT_BOT && !pure_form(c, elsef, 0)) {
				c->ind++;
				emit(c, "(void)(%s);", b.e);
				c->ind--;
			}
			emit(c, "}");
			free(ba.p);
			free(bb.p);
			return CV(NULL, lt_k(LT_NONE));
		}
		if (rt->k == LT_NIL)
			rt = lt_k(LT_BOOL);
		if (ba.n == 0 && bb.n == 0 && a.t->k != LT_BOT && b.t->k != LT_BOT && rt->k != LT_MV) {
			/* A bit test can have unsigned C type even though a Lisp boolean is stored as int. */
			const char *pattern = rt->k == LT_BOOL ? "(%s ? (int)(%s) : (int)(%s))" : "(%s ? %s : %s)";
			char *t = fmt(pattern, test.e, conv(c, a, rt, form), conv(c, b, rt, form));
			if (paren_depth(t) <= CTIL_IF_DEPTH)
				return CV(t, rt);
		}
		if ((bb.n && strstr(bb.p, CTIL_FLAT_MARK)) || paren_depth(a.e) > CTIL_IF_DEPTH / 2 ||
		    paren_depth(b.e) > CTIL_IF_DEPTH / 2 || c->ind > CTIL_IF_DEPTH / 2) {
			char *res = newtmp(c, "r"), *done = newtmp(c, CTIL_FLAT_MARK);
			emit(c, "%s %s;", lt_ctype(rt), res);
			emit(c, "if (%s) {", cond_text(test.e));
			if (ba.n)
				sb_add(c->out, ba.p);
			if (a.t->k != LT_BOT)
				emit(c, "\t%s = %s;", res, conv(c, a, rt, form));
			emit(c, "\tgoto %s;", done);
			emit(c, "}");
			if (bb.n) {
				/* the else-branch's statements one level up: no nesting */
				sb_add(c->out, bb.p);
			}
			if (b.t->k != LT_BOT)
				emit(c, "%s = %s;", res, conv(c, b, rt, form));
			emit(c, "%s:;", done);
			free(ba.p);
			free(bb.p);
			return CV(res, rt);
		}
		{
			char *res = newtmp(c, "r");
			emit(c, "%s %s;", lt_ctype(rt), res);
			emit(c, "if (%s) {", cond_text(test.e));
			if (ba.n)
				sb_add(c->out, ba.p);
			if (a.t->k != LT_BOT)
				emit(c, "\t%s = %s;", res, conv(c, a, rt, form));
			emit(c, "} else {");
			if (bb.n)
				sb_add(c->out, bb.p);
			if (b.t->k != LT_BOT)
				emit(c, "\t%s = %s;", res, conv(c, b, rt, form));
			emit(c, "}");
			free(ba.p);
			free(bb.p);
			return CV(res, rt);
		}
	}
}

/* (case key (keys body...) ... [(otherwise body...)]) with integer keys as a
 * C switch: CL's first matching clause wins, so a key seen before is
 * dropped; keys the key's type cannot hold are unreachable */
static int case_lowerable(L form)
{
	L cl;
	for (cl = CDR(CDR(form)); CONSP(cl); cl = CDR(cl)) {
		L keys = car(CAR(cl));
		if (sym_is(keys, NV(OTHERWISE)) || keys == T) {
			if (CDR(cl) != NIL)
				return 0;
			continue;
		}
		if (INTP(keys))
			continue;
		if (!LISTP(keys))
			return 0;
		for (; CONSP(keys); keys = CDR(keys))
			if (!INTP(CAR(keys)))
				return 0;
	}
	return 1;
}

static int key_fits(cv k, iv v)
{
	if (!k.t->sgn)
		return !iv_negp(v) && iv_fits_u64(v) && iv_length(v) <= k.t->bits;
	return iv_fits_i64(v) && iv_length(v) + 1 <= k.t->bits;
}

static cv lw_case(fctx *c, L form, int want)
{
	cv key = need_int(lw(c, car(CDR(form)), 1), form);
	L cl, seen = NIL;
	if (is_wide(key))
		ctil_error(form, "CASE on a 128-bit key");
	int n = 0, i, has_default = 0;
	sbuf *save = c->out;
	sbuf *bufs;
	cv *vals;
	char **labels;
	lt *rt = NULL;
	char *res = NULL;
	for (cl = CDR(CDR(form)); CONSP(cl); cl = CDR(cl))
		n++;
	bufs = ctil_alloc(sizeof(sbuf) * (size_t)(n + 1));
	vals = ctil_alloc(sizeof(cv) * (size_t)(n + 1));
	labels = ctil_alloc(sizeof(char *) * (size_t)(n + 1));
	memset(bufs, 0, sizeof(sbuf) * (size_t)(n + 1));
	key = materialise(c, key);
	for (i = 0, cl = CDR(CDR(form)); CONSP(cl); cl = CDR(cl), i++) {
		L keys = car(CAR(cl)), k;
		sbuf lb = {0, 0, 0};
		int any = 0;
		if (sym_is(keys, NV(OTHERWISE)) || keys == T) {
			sb_add(&lb, "default:");
			has_default = 1;
			any = 1;
		} else {
			if (INTP(keys))
				keys = list1(keys);
			for (k = keys; CONSP(k); k = CDR(k)) {
				L s2;
				int dup = 0;
				for (s2 = seen; CONSP(s2); s2 = CDR(s2))
					if (iv_eq(INT_IV(CAR(s2)), INT_IV(CAR(k))))
						dup = 1;
				if (dup || !key_fits(key, INT_IV(CAR(k))))
					continue;
				seen = cons(CAR(k), seen);
				sb_printf(&lb, "%scase %s:", any ? " " : "", int_lit(INT_IV(CAR(k))).e);
				any = 1;
			}
		}
		labels[i] = any ? sb_take(&lb) : NULL;
		c->out = &bufs[i];
		c->ind += 2;
		vals[i] = lw_progn(c, CDR(CAR(cl)), want);
		c->ind -= 2;
		c->out = save;
		if (labels[i] && want && vals[i].t && vals[i].t->k != LT_BOT)
			rt = rt ? lt_join(rt, vals[i].t) : vals[i].t;
	}
	if (want && !has_default)
		rt = rt ? lt_join(rt, lt_k(LT_NIL)) : lt_k(LT_NIL);
	if (want && rt)
		rt = lt_clamp(rt);
	if (want && rt && (rt->k == LT_NONE || rt->k == LT_BOT))
		rt = NULL;
	if (want && rt && rt->k == LT_NIL)
		rt = lt_k(LT_BOOL);
	for (i = 0; want && rt && i < n; i++)
		if (labels[i] && vals[i].t && vals[i].t->k != LT_BOT && (!vals[i].e || vals[i].t->k == LT_NONE))
			rt = NULL; /* a clause without a usable value */
	if (want && rt) {
		res = newtmp(c, "r");
		emit(c, "%s %s;", lt_ctype(rt), res);
	}
	emit(c, "switch ((%s)(%s)) {", dom(key.t->sgn), key.e);
	for (i = 0; i < n; i++) {
		if (!labels[i])
			continue;
		emit(c, "%s {", labels[i]);
		sb_add(c->out, bufs[i].p ? bufs[i].p : "");
		if (res && vals[i].t && vals[i].t->k != LT_BOT)
			emit(c, "\t\t%s = %s;", res, conv(c, vals[i], rt, form));
		emit(c, "\t\tbreak;");
		emit(c, "\t}");
	}
	if (!has_default) {
		emit(c, "default:");
		if (res)
			emit(c, "\t%s = 0;", res);
		emit(c, "\tbreak;");
	}
	emit(c, "}");
	for (i = 0; i < n; i++)
		free(bufs[i].p);
	if (res)
		return CV(res, rt);
	return CV(NULL, lt_k(LT_NONE));
}

static cv lw_block(fctx *c, L form, int want)
{
	blk bl;
	cv r;
	lt *st;
	sbuf inner = {0, 0, 0}, *save = c->out;
	bl.name = car(CDR(form));
	bl.label = newtmp(c, "B");
	bl.res = newtmp(c, "b");
	bl.key = form;
	bl.want = want;
	bl.mv = c->mv_here;
	bl.next = c->blks;
	c->blks = &bl;
	c->out = &inner;
	r = lw_progn(c, CDR(CDR(form)), want);
	c->out = save;
	c->blks = bl.next;
	if (!want) {
		sb_add(c->out, inner.p ? inner.p : "");
		emit(c, "%s:;", bl.label);
		free(inner.p);
		return CV(NULL, lt_k(LT_NONE));
	}
	if (r.e && r.t->k != LT_NONE)
		store_join(c, form, NIL, lt_clamp(r.t->k == LT_NIL ? lt_k(LT_NIL) : r.t));
	else if (r.t && r.t->k != LT_BOT)
		store_join(c, form, NIL, lt_k(LT_NONE));
	st = store_get(c, form, NIL);
	if (!st || st->k == LT_NONE || st->k == LT_BOT || st->k == LT_NIL) {
		sb_add(c->out, inner.p ? inner.p : "");
		emit(c, "%s:;", bl.label);
		free(inner.p);
		if (st && st->k == LT_NIL)
			return CV("0", st);
		return CV(NULL, st ? st : lt_k(LT_BOT));
	}
	emit(c, "%s %s;", lt_ctype(st), bl.res);
	sb_add(c->out, inner.p ? inner.p : "");
	if (r.e && r.t->k != LT_BOT)
		emit(c, "%s = %s;", bl.res, conv(c, r, st, form));
	emit(c, "%s:;", bl.label);
	free(inner.p);
	return CV(bl.res, st);
}

static cv lw_return_from(fctx *c, L form)
{
	L name = car(CDR(form));
	blk *b;
	for (b = c->blks; b; b = b->next)
		if (b->name == name)
			break;
	if (!b)
		ctil_error(form, "RETURN-FROM %s outside its block (at run time, blocks are lexical in one function)",
			  SYMBOLP(name) ? SYM_NAME(name) : "?");
	{
		cv v;
		c->mv_ok = b->mv;
		v = lw(c, car(CDR(CDR(form))), b->want);
		if (b->want) {
			lt *st;
			if (v.e && v.t->k != LT_NONE)
				store_join(c, b->key, NIL, lt_clamp(v.t));
			else
				store_join(c, b->key, NIL, lt_k(LT_NONE));
			st = store_get(c, b->key, NIL);
			if (st && st->k != LT_NONE && st->k != LT_BOT && st->k != LT_NIL && v.e && v.t->k != LT_BOT)
				emit(c, "%s = %s;", b->res, conv(c, v, st, form));
		}
		emit(c, "goto %s;", b->label);
	}
	return CV("0", lt_k(LT_BOT));
}

static cv lw_tagbody(fctx *c, L form)
{
	tag *saved = c->tags;
	L p;
	int last_bot = 0; /* the last form never returns (go, return-from) */
	int ntags = 0, save_depth = pf_depth;
	uint32_t save_mult = pf_mult, konst = pf_const_next;
	pf_const_next = 0;
	for (p = CDR(form); CONSP(p); p = CDR(p))
		if (!CONSP(CAR(p)))
			ntags++;
	/* the facts: a TAGBODY with tags is a loop (a GO back to one), of DOTIMES's constant count or of none */
	if (ntags && pf_cur) {
		pf_add(PF_LOOP, 1);
		if (konst)
			pf_mult = pf_sat((uint64_t)pf_mult * konst);
		else
			pf_depth++;
	}
	for (p = CDR(form); CONSP(p); p = CDR(p))
		if (!CONSP(CAR(p))) {
			tag *t = ctil_alloc(sizeof *t);
			t->name = CAR(p);
			t->label = newtmp(c, "T");
			t->next = c->tags;
			c->tags = t;
		}
	emit(c, "{");
	c->ind++;
	for (p = CDR(form); CONSP(p); p = CDR(p)) {
		if (CONSP(CAR(p))) {
			cv r = lw(c, CAR(p), 0);
			last_bot = r.t && r.t->k == LT_BOT;
		} else {
			last_bot = 0;
			tag *t;
			for (t = c->tags; t; t = t->next)
				if (eql(t->name, CAR(p)))
					break;
			c->ind--;
			emit(c, "%s:;", t->label);
			c->ind++;
		}
	}
	c->ind--;
	emit(c, "}");
	c->tags = saved;
	pf_depth = save_depth;
	pf_mult = save_mult;
	if (last_bot)
		return CV("0", lt_k(LT_BOT)); /* control never leaves through the end */
	return CV("0", lt_k(LT_NIL));
}

static cv lw_go(fctx *c, L form)
{
	tag *t;
	for (t = c->tags; t; t = t->next)
		if (eql(t->name, car(CDR(form))))
			break;
	if (!t)
		ctil_error(form, "GO to an unknown tag");
	emit(c, "goto %s;", t->label);
	return CV("0", lt_k(LT_BOT));
}

/* ---- calls ------------------------------------------------------------------------ */

typedef struct {
	L sym; /* ABSENT = empty */
	L entry;
} host_ent;

static host_ent *host_tab;
static size_t host_tab_cap;
static L host_tab_sym = ABSENT, host_tab_head = ABSENT;
static int host_tab_rooted;

static void host_tab_mark(void)
{
	size_t i;
	gc_mark(host_tab_sym);
	gc_mark(host_tab_head);
	for (i = 0; i < host_tab_cap; i++)
		if (host_tab[i].sym != ABSENT) {
			gc_mark(host_tab[i].sym);
			gc_mark(host_tab[i].entry);
		}
}

static inline size_t sym_hash_l(L s)
{
	uint32_t h = (uint32_t)s;
	h ^= h >> 16;
	h *= 0x85ebca6bu;
	h ^= h >> 13;
	return (size_t)h;
}

static L host_entry(L sym)
{
	L head, h;
	size_t mask, s;
	if (!SYMBOLP(sym))
		return ABSENT;
	if (host_tab_sym == ABSENT) {
		host_tab_sym = sym_in("CORE", "*CTIL-HOSTS*");
		if (host_tab_sym == ABSENT)
			host_tab_sym = sym_in("COMMON-LISP-USER", "*CTIL-HOSTS*");
		if (host_tab_sym == ABSENT)
			return ABSENT;
	}
	if (!(SYM_FLAGS(host_tab_sym) & SF_BOUND))
		return ABSENT;
	head = SYM_VALUE(host_tab_sym);
	if (!CONSP(head))
		return ABSENT;
	if (head != host_tab_head) {
		size_t n = 0, cap = 64, i;
		for (h = head; CONSP(h); h = CDR(h))
			n++;
		while (cap < n * 2 + 16)
			cap *= 2;
		if (cap > host_tab_cap) {
			free(host_tab);
			host_tab = malloc(cap * sizeof *host_tab);
			if (!host_tab) {
				fputs("ctil: out of memory\n", stderr);
				exit(2);
			}
			host_tab_cap = cap;
		}
		for (i = 0; i < host_tab_cap; i++) {
			host_tab[i].sym = ABSENT;
			host_tab[i].entry = ABSENT;
		}
		mask = host_tab_cap - 1;
		for (h = head; CONSP(h); h = CDR(h)) {
			L k = car(CAR(h));
			s = sym_hash_l(k) & mask;
			while (host_tab[s].sym != ABSENT && host_tab[s].sym != k)
				s = (s + 1) & mask;
			if (host_tab[s].sym == ABSENT) {
				host_tab[s].sym = k;
				host_tab[s].entry = CAR(h);
			}
		}
		host_tab_head = head;
		if (!host_tab_rooted) {
			host_tab_rooted = 1;
			gc_root_fn(host_tab_mark);
		}
	}
	mask = host_tab_cap - 1;
	s = sym_hash_l(sym) & mask;
	for (;;) {
		L k = host_tab[s].sym;
		if (k == ABSENT)
			return ABSENT;
		if (k == sym)
			return host_tab[s].entry;
		s = (s + 1) & mask;
	}
}

static sbuf os_externs_out = {0, 0, 0};
static char **os_externs_seen = NULL;
static char **os_externs_proto = NULL;
static size_t os_externs_n = 0, os_externs_cap = 0;
static int used_os_errno = 0;

static void os_externs_reset(void)
{
	size_t i;
	free(os_externs_out.p);
	os_externs_out.p = NULL;
	os_externs_out.n = 0;
	os_externs_out.cap = 0;
	for (i = 0; i < os_externs_n; i++) {
		free(os_externs_seen[i]);
		free(os_externs_proto[i]);
	}
	free(os_externs_seen);
	free(os_externs_proto);
	os_externs_seen = NULL;
	os_externs_proto = NULL;
	os_externs_n = 0;
	os_externs_cap = 0;
	used_os_errno = 0;
}

static L os_plist_get(L plist, const char *kw)
{
	for (; CONSP(plist) && CONSP(CDR(plist)); plist = CDR(CDR(plist)))
		if (is_keyword(CAR(plist)) && !strcmp(SYM_NAME(CAR(plist)), kw))
			return car(CDR(plist));
	return NIL;
}

static int os_type_tag(L spec)
{
	if (!is_keyword(spec))
		return 0;
	if (!strcmp(SYM_NAME(spec), ":PTR")) return 1;
	if (!strcmp(SYM_NAME(spec), ":SIZE")) return 2;
	if (!strcmp(SYM_NAME(spec), ":SSIZE")) return 3;
	if (!strcmp(SYM_NAME(spec), ":LONG")) return 4;
	if (!strcmp(SYM_NAME(spec), ":ULONG")) return 5;
	if (!strcmp(SYM_NAME(spec), ":CPTR")) return 6;
	return 0;
}

static const char *os_type_ctype(L spec, L form)
{
	if (spec == NIL)
		return "void";
	switch (os_type_tag(spec)) {
	case 1: return "void *";
	case 2: return "size_t";
	case 3: return "intptr_t";
	case 4: return "long";
	case 5: return "unsigned long";
	case 6: return "const void *";
	default: return lt_ctype(lt_parse(spec, form));
	}
}

static void os_extern_register(const char *cname, L params, L rt, int stdcall, int variadic_n, L form)
{
	size_t i;
	L p;
	sbuf decl = {0, 0, 0};
	sb_printf(&decl, "extern %s %s%s(", os_type_ctype(rt, form),
		  stdcall ? "CTIL_OS_STDCALL " : "", cname);
	if (params == NIL) {
		sb_add(&decl, "void");
	} else if (variadic_n > 0) {
		int k = 0;
		for (p = params; CONSP(p) && k < variadic_n; p = CDR(p), k++) {
			if (k)
				sb_add(&decl, ", ");
			sb_add(&decl, os_type_ctype(car(CDR(CAR(p))), form));
		}
		sb_add(&decl, ", ...");
	} else {
		int first = 1;
		for (p = params; CONSP(p); p = CDR(p)) {
			if (!first)
				sb_add(&decl, ", ");
			first = 0;
			sb_add(&decl, os_type_ctype(car(CDR(CAR(p))), form));
		}
	}
	sb_add(&decl, ");");
	for (i = 0; i < os_externs_n; i++) {
		if (!strcmp(os_externs_seen[i], cname)) {
			if (!strcmp(os_externs_proto[i], decl.p)) {
				free(decl.p);
				return;
			}
			{
				char *got = decl.p;
				const char *prev = os_externs_proto[i];
				ctil_error(form, "DEFOS-CALL extern %s declared with conflicting prototypes: %s vs %s",
					   cname, prev, got);
			}
		}
	}
	if (os_externs_n == os_externs_cap) {
		size_t nc = os_externs_cap ? os_externs_cap * 2 : 16;
		os_externs_seen = realloc(os_externs_seen, nc * sizeof *os_externs_seen);
		os_externs_proto = realloc(os_externs_proto, nc * sizeof *os_externs_proto);
		os_externs_cap = nc;
	}
	{
		size_t n = strlen(cname) + 1;
		char *copy = malloc(n);
		memcpy(copy, cname, n);
		os_externs_seen[os_externs_n] = copy;
		os_externs_proto[os_externs_n] = decl.p;
		os_externs_n++;
	}
	sb_add(&os_externs_out, os_externs_proto[os_externs_n - 1]);
	sb_add(&os_externs_out, "\n");
}

static cv lw_host_call(fctx *c, L h, L form)
{
	L params = car(CDR(h)), rt = car(CDR(CDR(h))), p;
	L meta = CONSP(CDR(CDR(CDR(h)))) ? car(CDR(CDR(CDR(h)))) : NIL;
	L ext_sym = meta != NIL ? os_plist_get(meta, ":EXTERN") : NIL;
	int n, i;
	cv *v = lw_args(c, CDR(form), &n);
	for (p = CDR(form); CONSP(p); p = CDR(p))
		gpu_epoch_bump_arg(c, CAR(p));
	sbuf b = {0, 0, 0};
	if (n != list_length(params))
		ctil_error(form, "host function %s takes %d arguments", SYM_NAME(CAR(h)), list_length(params));
	pf_add(PF_HOST, 1);
	if (ext_sym != NIL && KIND(ext_sym) == K_STR) {
		const char *cname = STR_P(ext_sym);
		int stdcall = is_keyword(os_plist_get(meta, ":CONV")) &&
			      !strcmp(SYM_NAME(os_plist_get(meta, ":CONV")), ":STDCALL");
		L var_v = os_plist_get(meta, ":VARIADIC");
		int variadic_n = 0;
		if (INTP(var_v)) {
			int64_t vn = iv_to_i64(INT_IV(var_v));
			if (vn > 0)
				variadic_n = (int)vn;
		} else if (var_v != NIL) {
			variadic_n = 1;
		}
		os_extern_register(cname, params, rt, stdcall, variadic_n, form);
		sb_printf(&b, "%s(", cname);
		for (i = 0, p = params; i < n; i++, p = CDR(p)) {
			L tspec = car(CDR(CAR(p)));
			int tag = os_type_tag(tspec);
			if (i)
				sb_add(&b, ", ");
			if (tag == 1)
				sb_printf(&b, "(void *)(uintptr_t)(%s)", conv(c, v[i], lt_int(0, 64), form));
			else if (tag == 6)
				sb_printf(&b, "(const void *)(uintptr_t)(%s)", conv(c, v[i], lt_int(0, 64), form));
			else if (tag == 2)
				sb_printf(&b, "(size_t)(%s)", conv(c, v[i], lt_int(0, 64), form));
			else if (tag == 3)
				sb_printf(&b, "(intptr_t)(%s)", conv(c, v[i], lt_int(1, 64), form));
			else if (tag == 4)
				sb_printf(&b, "(long)(%s)", conv(c, v[i], lt_int(1, 64), form));
			else if (tag == 5)
				sb_printf(&b, "(unsigned long)(%s)", conv(c, v[i], lt_int(0, 64), form));
			else {
				lt *t = lt_parse(tspec, form);
				if (!t)
					ctil_error(form, "OS call parameter without a type");
				sb_add(&b, conv(c, v[i], t, form));
			}
		}
		sb_add(&b, ")");
		if (rt == NIL) {
			emit(c, "%s;", sb_take(&b));
			return CV(NULL, lt_k(LT_NONE));
		}
		{
			char *call = sb_take(&b);
			int rtag = os_type_tag(rt);
			if (rtag == 1)
				return CV(fmt("((uint64_t)(uintptr_t)(%s))", call), lt_int(0, 64));
			if (rtag == 2 || rtag == 5)
				return CV(fmt("((uint64_t)(%s))", call), lt_int(0, 64));
			if (rtag == 3 || rtag == 4)
				return CV(fmt("((int64_t)(%s))", call), lt_int(1, 64));
			return CV(call, lt_parse(rt, form));
		}
	}
	if (c->sp && (text_host_p(CAR(h)) || !strcmp(SYM_NAME(CAR(h)), "HOST-WRITE-BUF")))
		c->sp->has_text_host = 1;
	{
		const char *hn = SYM_NAME(CAR(h));
		if (!strncmp(hn, "HOST-", 5))
			sb_printf(&b, "%s(", mangle(PFX "host_", make_symbol(hn + 5)));
		else
			sb_printf(&b, "%s(", mangle(PFX "host_", CAR(h)));
	}
	for (i = 0, p = params; i < n; i++, p = CDR(p)) {
		lt *t = lt_parse(car(CDR(CAR(p))), form);
		if (i)
			sb_add(&b, ", ");
		if (!t)
			ctil_error(form, "host parameter without a type");
		sb_add(&b, conv(c, v[i], t, form));
	}
	sb_add(&b, ")");
	if (rt == NIL) {
		emit(c, "%s;", sb_take(&b));
		return CV(NULL, lt_k(LT_NONE));
	}
	return CV(sb_take(&b), lt_parse(rt, form));
}

/* ---- calls once for each page (DEFINE-PAGED, docs/ctil.md "Calls once for each page") ----------------
 * (define-paged FN ARG BITS) declares that FN keeps the low BITS bits of its argument ARG in its result,
 * that the other bits depend only on that argument's page (its other bits), on FN's other arguments and on
 * memory, and that a call may be skipped when the same call of the page was made and no memory changed
 * since. Inside a DOTIMES that stores nothing (pg_walk), FN's calls are then computed once for each page:
 * the loop opens FN's scope (%PAGED-SCOPE), and each call looks in a table of its spec first (lw_call). The
 * scope and the tables are each thread's own (__thread): a thread that stores is not in another's scope. */

static L pg_seen = ABSENT; /* paged functions whose scope variables are declared */

static int pg_info(L fsym, int *arg, int *bits)
{
	L pl, v;
	if (!SYMBOLP(fsym))
		return 0;
	for (pl = SYM_PLIST(fsym); CONSP(pl) && CONSP(CDR(pl)); pl = CDR(CDR(pl)))
		if (kw_is(CAR(pl), NV(k_CTIL_PAGED))) {
			v = CAR(CDR(pl));
			if (!CONSP(v) || !INTP(CAR(v)) || !CONSP(CDR(v)) || !INTP(CAR(CDR(v))) ||
			    !iv_fits_i64(INT_IV(CAR(v))) || !iv_fits_i64(INT_IV(CAR(CDR(v)))))
				return 0;
			*arg = (int)iv_to_i64(INT_IV(CAR(v)));
			*bits = (int)iv_to_i64(INT_IV(CAR(CDR(v))));
			return *arg >= 0 && *bits > 0 && *bits < 64;
		}
	return 0;
}

/* FSYM's scope: open (pgo_) while a loop that stores nothing runs, and its generation (pgg_) */
static void pg_declare(L fsym)
{
	int found;
	if (pg_seen == ABSENT) {
		pg_seen = mk_hash(0);
		gc_root(&pg_seen);
	}
	hash_get(pg_seen, fsym, &found);
	if (found)
		return;
	hash_put(pg_seen, fsym, T);
	if (ctil_opt.emit_parts > 1 && !lowering_engine) {
		const char *pgo = mangle("pgo_", fsym), *pgg = mangle("pgg_", fsym);
		sb_printf(&structs_out,
			  "extern __thread CTIL_PART_VIS int %s __attribute__((unused));\n"
			  "extern __thread CTIL_PART_VIS uint64_t %s __attribute__((unused));\n\n",
			  pgo, pgg);
		sb_printf(&part0_defs,
			  "__thread CTIL_PART_VIS int %s __attribute__((unused));\n"
			  "__thread CTIL_PART_VIS uint64_t %s __attribute__((unused));\n\n",
			  pgo, pgg);
	} else {
		sb_printf(&structs_out, "static __thread int %s __attribute__((unused));\nstatic __thread uint64_t %s __attribute__((unused));\n\n",
			  mangle("pgo_", fsym), mangle("pgg_", fsym));
	}
}

static cv lw_call(fctx *c, L fsym, L argforms, L form)
{
	L fn;
	L params, p;
	int n, i, np = 0;
	cv *v;
	lt **plt;
	spec *s;
	L decls = NIL, types = NIL;
	if (!(SYM_FLAGS(fsym) & SF_FBOUND) || KIND(SYM_FN(fsym)) != K_FN)
		ctil_error(form, "%s has no runtime definition", SYM_NAME(fsym));
	fn = SYM_FN(fsym);
	if (FN_ENV(fn) != NIL)
		ctil_error(form, "%s is a closure; closures have no runtime representation", SYM_NAME(fsym));
	params = FN_PARAMS(fn);
	/* &optional / &key are resolved here: rebuild the call with all arguments */
	{
		int has_opt = 0;
		for (p = params; CONSP(p); p = CDR(p))
			if (CAR(p) == S_OPTIONAL || CAR(p) == S_KEY || CAR(p) == S_REST || CAR(p) == S_AUX)
				has_opt = 1;
		if (has_opt && memo_get(form, 1) != ABSENT)
			return lw(c, memo_get(form, 1), 1);
		if (has_opt) {
			/* (let* ((g1 a1)...) (let* ((p1 g1) ... (pk default)) (f p1..pk))) */
			L outer = NIL, inner = NIL, callargs = NIL, a = argforms;
			int state = 0; /* 0 req 1 opt 2 key */
			L supplied_keys = NIL;
			for (p = params; CONSP(p); p = CDR(p)) {
				L x = CAR(p), var, init = NIL;
				if (x == S_OPTIONAL) {
					state = 1;
					continue;
				}
				if (x == S_KEY) {
					state = 2;
					supplied_keys = a;
					continue;
				}
				if (x == S_REST || x == S_AUX || x == S_ALLOW_OTHER_KEYS)
					ctil_error(form, "&rest/&aux parameters are not supported at run time (%s)",
						  SYM_NAME(fsym));
				var = CONSP(x) ? CAR(x) : x;
				if (CONSP(var))
					var = car(CDR(var));
				if (CONSP(x))
					init = car(CDR(x));
				if (state == 0) {
					L g = make_symbol("A");
					if (!CONSP(a))
						ctil_error(form, "too few arguments to %s", SYM_NAME(fsym));
					outer = cons(list2(g, CAR(a)), outer);
					inner = cons(list2(var, g), inner);
					a = CDR(a);
				} else if (state == 1) {
					if (CONSP(a)) {
						L g = make_symbol("A");
						outer = cons(list2(g, CAR(a)), outer);
						inner = cons(list2(var, g), inner);
						a = CDR(a);
					} else
						inner = cons(list2(var, init), inner);
				} else {
					L kw = CONSP(x) && CONSP(CAR(x)) ? CAR(CAR(x)) : ABSENT, q, found = ABSENT;
					if (kw == ABSENT) {
						char buf[512];
						snprintf(buf, sizeof buf, ":%s", SYM_NAME(var));
						kw = intern(buf);
					}
					for (q = supplied_keys; CONSP(q) && CONSP(CDR(q)); q = CDR(CDR(q)))
						if (CAR(q) == kw) {
							found = CAR(CDR(q));
							break;
						}
					if (found != ABSENT) {
						L g = make_symbol("A");
						outer = cons(list2(g, found), outer);
						inner = cons(list2(var, g), inner);
					} else
						inner = cons(list2(var, init), inner);
				}
				callargs = cons(var, callargs);
			}
			if (state != 2 && a != NIL)
				ctil_error(form, "too many arguments to %s", SYM_NAME(fsym));
			{
				L call = cons(intern("%CALL-REQUIRED"), cons(fsym, nreverse(callargs)));
				L f2 = list3(intern("LET*"), nreverse(outer),
					     list3(intern("LET*"), nreverse(inner), call));
				OBJ_FILE(f2) = OBJ_FILE(form);
				OBJ_LINE(f2) = OBJ_LINE(form);
				memo_put(form, 1, f2);
				return lw(c, f2, 1);
			}
		}
	}
	v = lw_args(c, argforms, &n);
	if (!fn_is_struct_accessor(fsym, NULL, NULL, NULL))
		for (p = argforms; CONSP(p); p = CDR(p))
			gpu_epoch_bump_arg(c, CAR(p));
	np = list_length(params);
	if (np != n)
		ctil_error(form, "%s takes %d arguments, got %d", SYM_NAME(fsym), np, n);
	parse_body(FN_BODY(fn), &decls, NULL);
	decl_types(decls, &types);
	plt = ctil_alloc(sizeof(lt *) * (size_t)(n ? n : 1));
	{
		/* constant arguments specialise the callee (partial evaluation),
		 * up to CONST_SPECS specialisations per function; a parameter the
		 * callee assigns is not: the constant holds only until the assignment */
		sym_specs *mine = specs_of(fsym, 0);
		int nconst = mine ? mine->nconst : 0;
		L a2 = argforms;
		for (i = 0, p = params; i < n; i++, p = CDR(p), a2 = CDR(a2)) {
			L dt = decl_type_of(types, CAR(p));
			iv k;
			if (dt != ABSENT)
				plt[i] = lt_parse(dt, form);
			else {
				if (!v[i].t || v[i].t->k == LT_NONE || v[i].t->k == LT_BOT)
					ctil_error(form, "argument %d of %s has no runtime value", i + 1, SYM_NAME(fsym));
				plt[i] = lt_storage(lt_clamp(v[i].t->k == LT_NIL ? lt_k(LT_BOOL) : v[i].t));
			}
			if (plt[i] && plt[i]->k == LT_INT && nconst < 8 && const_int(c, CAR(a2), &k) && iv_fits_i64(k) &&
			    !body_assigns(FN_BODY(fn), CAR(p))) {
				lt *ct = lt_int(plt[i]->sgn, plt[i]->bits);
				ct->isconst = 1;
				ct->cval = k;
				plt[i] = ct;
			} else if (plt[i] && plt[i]->k == LT_KW && nconst < 8 && const_kw(c, CAR(a2), &k) &&
				   !body_assigns(FN_BODY(fn), CAR(p))) {
				/* a constant keyword specialises as an integer does: its tests fold */
				plt[i] = lt_kw_const((int)iv_to_i64(k));
			}
		}
	}
	s = get_spec(fsym, fn, plt, n, form);
	if (s->state == 0)
		lower_spec(s);
	if (pf_cur) {
		/* the facts: the call, and what the callee does (none known yet while it is being lowered) */
		pf_add(PF_CALL, 1);
		if (s->state != 1)
			pf_merge(s->facts, 0);
	}
	{
		sbuf b = {0, 0, 0};
		sb_printf(&b, "%s(", s->cname);
		for (i = 0; i < n; i++) {
			if (i)
				sb_add(&b, ", ");
			sb_add(&b, conv(c, v[i], plt[i], form));
		}
		sb_add(&b, ")");
		if (s->state == 1) {
			s->ret_used_while_lowering = 1;
			if (!s->ret || s->ret->k == LT_BOT) {
				if (s == c->sp)
					c->changed = 1;  /* recursion: this spec's next iteration knows it */
				else if (s->iters == 0) {
					/* mutual recursion: an outer spec in progress, its return not
					 * known yet. Iterating this one cannot learn it; the outer one
					 * iterates again and lowers this one again then. */
					s->redo = 1;
					if (c->sp)
						c->sp->provisional = 1;
				}
				emit(c, "%s;", sb_take(&b));
				return CV("0", lt_k(LT_BOT));
			}
		}
		if (s->ret && s->ret->k == LT_BOT && s->provisional) {
			/* a callee left provisional (it called an outer spec in progress, mutual
			 * recursion through it): its return is not known yet, nor this caller's,
			 * which is lowered again with it */
			if (c->sp)
				c->sp->provisional = 1;
			emit(c, "%s;", sb_take(&b));
			return CV("0", lt_k(LT_BOT));
		}
		if (!s->ret || s->ret->k == LT_NONE || s->ret->k == LT_BOT || s->ret->k == LT_NIL) {
			emit(c, "%s;", sb_take(&b));
			if (s->ret && s->ret->k == LT_NIL)
				return CV("0", s->ret);
			return CV(NULL, lt_k(LT_NONE));
		}
		{
			char *e = sb_take(&b);
			/* calls have effects: evaluate now, keep order */
			char *t = newtmp(c, "c");
			int pa, pb;
			if (pg_info(fsym, &pa, &pb)) {
				/* a paged function: its table first, while a loop has its scope open */
				char *tab = fmt("pgt_%s", s->cname), *pe = newtmp(c, "pe"), *pk = newtmp(c, "pk");
				char *open = mangle("pgo_", fsym), *gen = mangle("pgg_", fsym), **an;
				const char *rt = lt_ctype(s->ret);
				sbuf hit = {0, 0, 0}, put = {0, 0, 0}, call = {0, 0, 0};
				if (pa >= n || s->ret->k != LT_INT || s->ret->bits > 64 || plt[pa]->k != LT_INT ||
				    plt[pa]->bits > 64)
					ctil_error(form, "DEFINE-PAGED %s: its argument %d and its result must be integers of "
							 "64 bits or fewer", SYM_NAME(fsym), pa);
				pg_declare(fsym);
				if (!s->pgtab) {
					s->pgtab = 1;
					sb_printf(&structs_out, "struct %s_e {\n\tuint64_t gen, key;\n\t%s val;\n", tab, rt);
					for (i = 0; i < n; i++)
						if (i != pa)
							sb_printf(&structs_out, "\t%s a%d;\n", lt_ctype(plt[i]), i);
					if (ctil_opt.emit_parts > 1 && !lowering_engine) {
						sb_printf(&structs_out, "};\nextern __thread CTIL_PART_VIS struct %s_e %s[1024] __attribute__((unused));\n\n", tab, tab);
						sb_printf(&part0_defs, "__thread CTIL_PART_VIS struct %s_e %s[1024] __attribute__((unused));\n\n", tab, tab);
					} else {
						sb_printf(&structs_out, "};\nstatic __thread struct %s_e %s[1024] __attribute__((unused));\n\n", tab, tab);
					}
				}
				an = ctil_alloc(sizeof(char *) * (size_t)n);
				emit(c, "%s %s;", rt, t);
				emit(c, "{");
				for (i = 0; i < n; i++) {
					an[i] = newtmp(c, "pa");
					emit(c, "%s %s = %s;", lt_ctype(plt[i]), an[i], conv(c, v[i], plt[i], form));
				}
				emit(c, "uint64_t %s = (uint64_t)%s >> %d;", pk, an[pa], pb);
				emit(c, "struct %s_e *%s = &%s[%s & 1023u];", tab, pe, tab, pk);
				sb_printf(&hit, "%s && %s->gen == %s && %s->key == %s", open, pe, gen, pe, pk);
				sb_printf(&call, "%s(", s->cname);
				for (i = 0; i < n; i++) {
					sb_printf(&call, "%s%s", i ? ", " : "", an[i]);
					if (i != pa) {
						sb_printf(&hit, " && %s->a%d == %s", pe, i, an[i]);
						sb_printf(&put, " %s->a%d = %s;", pe, i, an[i]);
					}
				}
				sb_add(&call, ")");
				emit(c, "if (%s)", sb_take(&hit));
				emit(c, "\t%s = (%s)(%s->val | ((%s)%s & UINT64_C(%llu)));", t, rt, pe, rt, an[pa],
				     (unsigned long long)((UINT64_C(1) << pb) - 1));
				emit(c, "else {");
				emit(c, "\t%s = %s;", t, sb_take(&call));
				emit(c, "\tif (%s) {", open);
				emit(c, "\t\t%s->gen = %s; %s->key = %s; %s->val = (%s)(%s & ~(%s)UINT64_C(%llu));%s", pe, gen, pe,
				     pk, pe, rt, t, rt, (unsigned long long)((UINT64_C(1) << pb) - 1), put.p ? put.p : "");
				emit(c, "\t}");
				emit(c, "}");
				emit(c, "}");
				free(hit.p);
				free(put.p);
				return CV(t, s->ret);
			}
			emit(c, "%s %s = %s;", lt_ctype(s->ret), t, e);
			return CV(t, s->ret);
		}
	}
}

/* ---- floats ------------------------------------------------------------------------ */

static int is_flt(cv v) { return v.t && (v.t->k == LT_F32 || v.t->k == LT_F64); }

static cv to_flt(cv v, int k)
{
	if (v.t->k == k)
		return v;
	/* a 64-bit unsigned integer through ctilrt.h's one rounding (the x87 converts it signed, plus 2^64) */
	if (is_int(v) && !v.t->sgn && v.t->bits == 64)
		return CV(fmt(k == LT_F64 ? PFX "bits_f64(" PFX "f64_from_u64(%s))" : PFX "bits_f32(" PFX "f32_from_u64(%s))",
			      v.e),
			  lt_k(k));
	/* a wide integer (an exact product or sum past 64 bits) through ctilrt.h's flt_from_128: one rounding */
	if (is_wide_t(v.t) && v.t->bits <= 128)
		return CV(fmt(k == LT_F64 ? PFX "bits_f64(" PFX "flt_from_128(%s, %d, 0))"
					  : PFX "bits_f32((uint32_t)" PFX "flt_from_128(%s, %d, 1))",
			      v.e, v.t->sgn ? 1 : 0),
			  lt_k(k));
	return CV(fmt("((%s)(%s))", k == LT_F64 ? "double" : "float", v.e), lt_k(k));
}

/* (x op y) of floats of kind K, rounded to K once (ctilrt.h's rf32, rf64, dmul and ddiv: the identity but
   on the x87, where a result is held at another precision until it is stored) */
static char *flt_op(int k, char op, const char *x, const char *y)
{
	if (k == LT_F64 && (op == '*' || op == '/'))
		return fmt(PFX "%s(%s, %s)", op == '*' ? "dmul" : "ddiv", x, y);
	return fmt(PFX "rf%d((%s) %c (%s))", k == LT_F64 ? 64 : 32, x, op, y);
}

static cv flt_arith(cv *v, int n, char op, L form)
{
	int k = LT_F32, i;
	for (i = 0; i < n; i++) {
		if (v[i].t->k == LT_F64)
			k = LT_F64;
		else if (!is_flt(v[i]) && !is_int(v[i]))
			ctil_error(form, "number expected");
	}
	if (n == 1 && op == '-')
		return CV(fmt("(-%s)", to_flt(v[0], k).e), lt_k(k));
	if (n == 1 && op == '/')
		return CV(flt_op(k, '/', k == LT_F64 ? "1.0" : "1.0f", to_flt(v[0], k).e), lt_k(k));
	if (n == 1)
		return CV(fmt("(%s)", to_flt(v[0], k).e), lt_k(k));
	{
		char *e = flt_op(k, op, to_flt(v[0], k).e, to_flt(v[1], k).e);
		for (i = 2; i < n; i++)
			e = flt_op(k, op, e, to_flt(v[i], k).e);
		return CV(e, lt_k(k));
	}
}

/* ---- the IEEE primitives (src/core/float.lisp, docs/float.md) --------------------------
 *
 * CORE's FADD, FSUB, FMUL, FDIV, FSQRT, FFMA, FCVT, INT-TO-F and the quiet
 * comparisons are macros that expand to an exact integer reference. On f32
 * and f64 in round to nearest even (a constant :RNE) they mean what the C
 * operators mean on the host's IEEE floats in the default rounding mode, so
 * they lower to the inline functions of ctilrt.h ("IEEE primitives") on the
 * bits, which return the kit's default NaN for a NaN result. The C is
 * compiled without contraction (ctilrt.h's FP_CONTRACT pragma, and
 * -ffp-contract=off). FADD, FSUB, FMUL, FFMA, FDIV and FSQRT in the other modes,
 * FCVT from f64 to f32 in them, and their FFLAGS, take the fdir helpers below.
 * Anything else expands to the reference. */

static int core_sym(L s, nview name)
{
	return SYMBOLP(s) && NV_EQ(SYM_NV(s), name) && SYM_HOME(s) && NV_EQ(SYM_HOME(s)->nv, NV(CORE));
}

/* NAME is the keyword's whole name, its colon too */
static int kw_is(L x, nview name) { return SYMBOLP(x) && NV_EQ(SYM_NV(x), name); }

/* 32 for :F32, 64 for :F64, else 0 */
static int ieee_width(L x) { return kw_is(x, NV(k_F32)) ? 32 : kw_is(x, NV(k_F64)) ? 64 : 0; }

/* FADD, FSUB, FMUL, FFMA, FDIV and FSQRT on f32 and f64, and FCVT from f64 to
 * f32 (a single-precision result of a double computation), in another mode than :RNE and :RNA
 * (a constant :RTZ, :RUP or :RDN, or a mode read from the state), and their
 * FFLAGS in those modes and :RNE, lower to ctilrt.h's fdir helpers: the result
 * and the flags from the host's round to nearest even result and the sign of
 * its exact error, where the helper can be sure of them, and the reference
 * where it cannot. The form is rewritten once into
 *   (let ((#:a a) ... [(#:rm rm)]) (%IEEE-DIR op w out rm #:a ... reference))
 * so that each operand is evaluated once and the reference, the primitive's
 * own expansion, runs on the same values. */

static L s_ieee_dir = ABSENT; /* %IEEE-DIR, uninterned: only ieee_dir_form makes it */

static const struct {
	int nm; /* the name in core */
	const char *cname;
	int nargs;
} ieee_dir_ops[] = {{NM_FADD, "add", 2}, {NM_FSUB, "sub", 2}, {NM_FMUL, "mul", 2},
		     {NM_FFMA, "fma", 3}, {NM_FDIV, "div", 2}, {NM_FSQRT, "sqrt", 1}, {NM_FCVT, "cvt", 1}};
#define IEEE_DIR_NOPS ((int)(sizeof ieee_dir_ops / sizeof ieee_dir_ops[0]))
#define IEEE_DIR_CVT 6 /* FCVT: (fcvt :f32 :f64 rm x), its operand of 64 bits, its result of 32 */

/* the code of the rounding mode keyword rm, -1 for an expression, -2 for
   another keyword (the reference's expansion names it) */
static int ieee_rm_code(L rm)
{
	static const int names[] = {NM_k_RNE, NM_k_RNA, NM_k_RTZ, NM_k_RUP, NM_k_RDN};
	int i;
	if (!SYMBOLP(rm) || !is_keyword(rm))
		return -1;
	for (i = 0; i < 5; i++)
		if (kw_is(rm, nm_tab[names[i]]))
			return i;
	return -2;
}

/* the rewritten form of (op fmt rm args...) or (fflags op fmt rm args...
   [:tiny when]), FCVT's two formats in the place of fmt, or NULL when the
   fdir helpers do not apply */
static L ieee_dir_form(fctx *c, L form, int flags)
{
	static const char *gnames[] = {"A", "B", "C"};
	L a = flags ? CDR(CDR(form)) : CDR(form), op = flags ? car(CDR(form)) : CAR(form);
	L binds = NIL, gs = NIL, ref, rm, rmarg, dir, r, x, fmts;
	int k, w, n, code, out = 0, len, i;
	for (k = 0; k < IEEE_DIR_NOPS; k++)
		if (core_sym(op, nm_tab[ieee_dir_ops[k].nm]))
			break;
	if (k == IEEE_DIR_NOPS || !(w = ieee_width(car(a))))
		return ABSENT;
	/* the formats, then the mode and the operands */
	fmts = list1(car(a));
	if (k == IEEE_DIR_CVT) {
		if (w != 32 || ieee_width(car(CDR(a))) != 64)
			return ABSENT; /* a double as a single only: the other way is exact */
		fmts = list2(car(a), car(CDR(a)));
		a = CDR(a);
	}
	len = list_length(a);
	n = ieee_dir_ops[k].nargs;
	for (i = 0, x = a; i < n + 2 && CONSP(x); i++)
		x = CDR(x); /* x: the flags' options */
	if (flags && len == n + 4 && kw_is(car(x), NV(k_TINY)))
		out = kw_is(car(CDR(x)), NV(k_BEFORE)) ? 2 : kw_is(car(CDR(x)), NV(k_AFTER)) ? 1 : 0;
	else if (len == n + 2)
		out = flags ? 1 : 0;
	else
		return ABSENT;
	if (flags && !out)
		return ABSENT; /* the reference's expansion reports the option */
	rm = car(CDR(a));
	code = ieee_rm_code(rm);
	if (code == -2 || code == 1 || (code == 0 && !flags))
		return ABSENT;
	if (s_ieee_dir == ABSENT) {
		s_ieee_dir = make_symbol("%IEEE-DIR");
		gc_root(&s_ieee_dir);
	}
	rmarg = rm;
	if (code == -1) {
		rmarg = make_symbol("RM");
		binds = cons(list2(rmarg, rm), binds);
	}
	for (i = 0, x = CDR(CDR(a)); i < n; i++, x = CDR(x)) {
		L g = make_symbol(gnames[i]);
		binds = cons(list2(g, CAR(x)), binds);
		gs = cons(g, gs);
	}
	binds = nreverse(binds);
	gs = nreverse(gs);
	/* the reference on the bound values: the primitive's expansion */
	ref = cons(op, append2(fmts, cons(rmarg, gs)));
	if (flags)
		ref = cons(CAR(form), out == 2 ? append2(ref, list2(intern(":TINY"), intern(":BEFORE"))) : ref);
	ref = mexpand(ref, c->fenv);
	dir = cons(s_ieee_dir, cons(mk_int64(k), cons(mk_int64(w), cons(mk_int64(out),
		    cons(code == -1 ? rmarg : mk_int64(code), append2(gs, list1(ref)))))));
	r = list3(intern("LET"), binds, dir);
	OBJ_FILE(r) = OBJ_FILE(form);
	OBJ_LINE(r) = OBJ_LINE(form);
	return r;
}

/* (%IEEE-DIR op w out rm args... reference): the fdir helper, the reference
   where it answers 0 */
static cv lw_ieee_dir(fctx *c, L form)
{
	L a = CDR(form), x;
	int k = (int)iv_to_i64(INT_IV(car(a))), w = (int)iv_to_i64(INT_IV(car(CDR(a))));
	int out = (int)iv_to_i64(INT_IV(car(CDR(CDR(a))))), n = ieee_dir_ops[k].nargs, i;
	sbuf b = {0, 0, 0}, ref = {0, 0, 0}, *save = c->out;
	cv rm, v, fb;
	char *res, *bits, *fl;
	lt *rt;
	x = CDR(CDR(CDR(a)));
	rm = lw(c, CAR(x), 1);
	sb_printf(&b, PFX "fdir_%s%d(", ieee_dir_ops[k].cname, w);
	for (i = 0, x = CDR(x); i < n; i++, x = CDR(x)) {
		v = lw(c, CAR(x), 1);
		sb_printf(&b, "%s, ", conv(c, v, lt_int(0, k == IEEE_DIR_CVT ? 64 : w), form));
	}
	c->out = &ref;
	c->ind++;
	fb = lw(c, CAR(x), 1);
	c->ind--;
	c->out = save;
	rt = out ? lt_int(0, 5) : lt_int(0, w);
	res = newtmp(c, "r");
	bits = newtmp(c, "b");
	fl = newtmp(c, "f");
	emit(c, "%s %s;", lt_ctype(rt), res);
	emit(c, "uint%d_t %s;", w, bits);
	emit(c, "uint8_t %s;", fl);
	emit(c, "if (%s%s, &%s, &%s)) {", sb_take(&b), conv(c, rm, lt_int(0, 64), form), bits, fl);
	emit(c, "\t%s = %s;", res, out ? fl : bits);
	emit(c, "} else {");
	if (ref.n)
		sb_add(c->out, ref.p);
	emit(c, "\t%s = %s;", res, conv(c, fb, rt, form));
	emit(c, "}");
	free(ref.p);
	return CV(res, rt);
}

static cv lw_ieee(fctx *c, L form, int *handled)
{
	static const struct {
		int nm; /* the name in core */
		const char *cname;
		int nargs, rm; /* rm: the primitive has a rounding mode argument */
	} ops[] = {{NM_FADD, "fadd", 2, 1}, {NM_FSUB, "fsub", 2, 1}, {NM_FMUL, "fmul", 2, 1},
		   {NM_FDIV, "fdiv", 2, 1}, {NM_FSQRT, "fsqrt", 1, 1}, {NM_FFMA, "ffma", 3, 1},
		   {NM_FEQ, "feq", 2, 0},   {NM_FLT, "flt", 2, 0},     {NM_FLE, "fle", 2, 0},
		   {NM_FUNORD, "funord", 2, 0}};
	L op = CAR(form), a = CDR(form);
	int i, j, w;
	*handled = 0;
	{
		int flags = core_sym(op, NV(FFLAGS));
		L r = memo_get(form, 3);
		if (r == ABSENT && (flags || core_sym(op, NV(FADD)) || core_sym(op, NV(FSUB)) || core_sym(op, NV(FMUL)) ||
			   core_sym(op, NV(FFMA)) || core_sym(op, NV(FDIV)) || core_sym(op, NV(FSQRT)) ||
			   core_sym(op, NV(FCVT)))) {
			r = ieee_dir_form(c, form, flags);
			if (r != ABSENT)
				memo_put(form, 3, r);
		}
		if (r != ABSENT) {
			*handled = 1;
			return lw(c, r, 1);
		}
	}
	if (core_sym(op, NV(FCVT))) {
		/* (fcvt to from rm x): single to double is exact in every mode */
		int to = ieee_width(car(a)), from = ieee_width(car(CDR(a)));
		L rm = car(CDR(CDR(a)));
		cv x;
		if (!to || !from || to == from || !(kw_is(rm, NV(k_RNE)) || (to == 64 && is_keyword(rm))) ||
		    list_length(a) != 4)
			return CV(NULL, NULL);
		x = lw(c, car(CDR(CDR(CDR(a)))), 1);
		*handled = 1;
		return CV(fmt(PFX "fcvt%d_%d(%s)", to, from, conv(c, x, lt_int(0, from), form)), lt_int(0, to));
	}
	if (core_sym(op, NV(INT_TO_F))) {
		/* (int-to-f fmt :rne i) of an integer of at most 64 bits */
		cv x;
		w = ieee_width(car(a));
		if (!w || !kw_is(car(CDR(a)), NV(k_RNE)) || list_length(a) != 3)
			return CV(NULL, NULL);
		x = lw(c, car(CDR(CDR(a))), 1);
		need_int(x, form);
		if (is_wide(x))
			ctil_error(form, "INT-TO-F of more than 64 bits is not lowered natively yet");
		*handled = 1;
		return CV(fmt(PFX "f%d_from_%s((%s)(%s))", w, x.t->sgn ? "s64" : "u64", x.t->sgn ? "int64_t" : "uint64_t",
			      x.e),
			  lt_int(0, w));
	}
	for (i = 0; i < (int)(sizeof ops / sizeof ops[0]); i++)
		if (core_sym(op, nm_tab[ops[i].nm]))
			break;
	if (i == (int)(sizeof ops / sizeof ops[0]))
		return CV(NULL, NULL);
	w = ieee_width(car(a));
	if (!w || list_length(a) != 1 + ops[i].rm + ops[i].nargs || (ops[i].rm && !kw_is(car(CDR(a)), NV(k_RNE))))
		return CV(NULL, NULL);
	{
		sbuf b = {0, 0, 0};
		L args = ops[i].rm ? CDR(CDR(a)) : CDR(a);
		cv v[3];
		for (j = 0; j < ops[i].nargs; j++, args = CDR(args))
			v[j] = lw(c, CAR(args), 1);
		sb_printf(&b, PFX "%s%d(", ops[i].cname, w);
		for (j = 0; j < ops[i].nargs; j++)
			sb_printf(&b, "%s%s", j ? ", " : "", conv(c, v[j], lt_int(0, w), form));
		sb_add(&b, ")");
		*handled = 1;
		return CV(sb_take(&b), ops[i].rm ? lt_int(0, w) : lt_int(0, 1));
	}
}

/* ---- the dispatcher -------------------------------------------------------------- */

static cv lw_prim(fctx *c, L form, int want, int *handled);

static cv lw_one(fctx *c, L form, int want);

/* FORM's value; multiple values only where C->MV_OK asked for them (LW_TAIL), else the first */
static cv lw(fctx *c, L form, int want)
{
	int km = c->mv_ok, save_here = c->mv_here;
	cv r;
	c->mv_ok = 0;
	c->mv_here = km;
	r = lw_one(c, form, want);
	c->mv_here = save_here;
	if (!km && r.t && r.t->k == LT_MV)
		r = r.e ? CV(fmt("(%s).v0", r.e), r.t->vs[0]) : CV(NULL, r.t->vs[0]);
	return r;
}

/* FORM in the tail of the form being lowered: its multiple values are that form's */
static cv lw_tail(fctx *c, L form, int want)
{
	c->mv_ok = c->mv_here;
	return lw(c, form, want);
}

static cv lw_one(fctx *c, L form, int want)
{
	L save = ctil_cur_form;
	cv r;
	if (OBJ_LINE(form))
		ctil_cur_form = form;
	if (KIND(form) == K_SYM)
		r = lw_symbol(c, form, form);
	else if (KIND(form) == K_INT) {
		r = int_lit(INT_IV(form));
		if (!r.e)
			ctil_error(form, "integer literal exceeds 64 bits outside a modular context");
	} else if (KIND(form) == K_FLT)
		r = CV(flt_lit(FLT_V(form), FLT_DBL(form)), lt_k(FLT_DBL(form) ? LT_F64 : LT_F32));
	else if (KIND(form) == K_STR)
		r = CV(c_string(form), lt_k(LT_STR));
	else if (KIND(form) != K_CONS)
		ctil_error(form, "this object has no runtime representation");
	else {
		int handled = 0;
		iv k;
		/* an integer expression of constants: its value (even when a step,
		   such as (ash 1 128) in (1- (ash 1 128)), would not fit at run time) */
		if (SYMBOLP(CAR(form)) && CAR(form) != S_LW_IF && const_int(c, form, &k)) {
			r = int_lit(k);
			if (r.e) {
				ctil_cur_form = save;
				return r;
			}
		}
		if (text_form_p(form)) {
			if (c->sp)
				c->sp->has_text_host = 1;
			L m = memo_get(form, 21);
			if (m == ABSENT) {
				m = text_rewrite(list1(form));
				memo_put(form, 21, m);
			}
			ctil_cur_form = save;
			return lw(c, m, want);
		}
		r = lw_prim(c, form, want, &handled);
		if (handled && pf_cur && SYMBOLP(CAR(form)) && form != pf_counted)
			pf_prim(SYM_NAME(CAR(form)), r.t);
		if (form == pf_counted)
			pf_counted = ABSENT;
		if (!handled) {
			L op = CAR(form);
			L m = mexpand1(form, c->fenv);
			if (m != form)
				r = lw_tail(c, m, want);
			else if (SYMBOLP(op)) {
				L h = host_entry(op);
				if (h != ABSENT)
					r = lw_host_call(c, h, form);
				else
					r = lw_call(c, op, CDR(form), form);
			} else
				ctil_error(form, "illegal function call at run time");
		}
	}
	ctil_cur_form = save;
	if (!want && r.e && r.t && r.t->k != LT_NONE && r.t->k != LT_BOT) {
		/* a discarded value: emit it only if it may have effects */
		if (!pure_form(c, form, 0))
			emit(c, "(void)(%s);", r.e);
		return CV(NULL, lt_k(LT_NONE));
	}
	return r;
}

static cv lw_int_nary(fctx *c, L form, int op)
{
	int n, i;
	cv *v = lw_args(c, CDR(form), &n);
	cv r;
	for (i = 0; i < n; i++)
		if (is_flt(v[i]))
			return flt_arith(v, n, op == AR_ADD ? '+' : op == AR_SUB ? '-' : '*', form);
	if (n == 0)
		return op == AR_MUL ? CV("UINT64_C(1)", lt_int(0, 1)) : CV("UINT64_C(0)", lt_int(0, 1));
	if (n == 1) {
		if (op == AR_SUB)
			return arith2(c, AR_SUB, CV("UINT64_C(0)", lt_int(0, 1)), v[0], form);
		return need_int(v[0], form);
	}
	r = v[0];
	for (i = 1; i < n; i++) {
		r = arith2(c, op, r, v[i], form);
		if (i + 1 < n && r.t->bits > 64)
			r = materialise(c, r);
	}
	return r;
}

/* ---- byte gathers ------------------------------------------------------------------------------- */

/* A loop that gathers N bytes of a byte array big-endian, a byte at a time, wrapping at the array's end
 * (an SPU local store's load):
 *   (dotimes (i n) (setq v (wrap w (logior (ash v 8) BYTE))))
 * where BYTE expands to (aref a (logand (+ base i) m)), M = 2^k - 1 a constant and A a byte array of
 * M + 1 elements, is lowered as
 *   (let* ((#:n n) (#:b (logand base m)))
 *     (if (and (<= #:n 16) (<= (+ #:b #:n) (+ m 1)))
 *         (setq v (%be-gather w v a #:b #:n))    ; the bytes in one load and a byte swap
 *         (dotimes (i #:n) BODY)))               ; the loop, where they wrap
 * A and BASE (a symbol or an integer) are evaluated once: the loop changes only V. */

static int tree_has(L x, L s)
{
	for (; CONSP(x); x = CDR(x))
		if (tree_has(CAR(x), s))
			return 1;
	return x == s;
}

static L cl_sym(const char *name) { return pkg_intern(pkg_cl, name, strlen(name)); }

/* (OP X Y) with OP named NAME: X and Y in *X, *Y */
static int binop(L f, nview name, L *x, L *y)
{
	if (!CONSP(f) || !sym_is(CAR(f), name) || list_length(CDR(f)) != 2)
		return 0;
	*x = car(CDR(f));
	*y = car(CDR(CDR(f)));
	return 1;
}

/* ---- lane maps that share their operands, lowered lane by lane once ------------------------------
 *
 * A LET* whose consecutive bindings are lane maps of one width over the same operands,
 *   (let* (... (v1 (vmap w (lambda (p...) e1) a...)) (v2 (vmap w (lambda (q...) e2) a...)) ...) body)
 * (the value of a vector operation and its flags, each a map of the lanes: a vector guest's FMAC, VMX's
 * saturating forms), lowers each lane once for all the maps: the operands read once, each lane's
 * elements bound once, and a subform of the maps' bodies that more than one place has, over the lane's
 * elements alone and pure, bound once in each lane (the exact result both the value and the flags
 * test). VMAP's own expansion would compute it in each map. The rewritten form:
 *   (let* (... (#:a a) ... (#:p0 (ldb (byte w 0) #:a)) ... (#:t0 shared) ... (#:r0 e1') ...
 *           (v1 (logior (ash (ldb (byte w 0) #:r0) 0) ...)) (v2 ...) ...)
 *     (declare (type (unsigned-byte w) #:p0 ...))
 *     (let* (the bindings after them) body))
 * which is VMAP's value lane by lane (its lane I is the bits it reads it from and writes it to). */

static int vf_memq(L x, L l);

/* whether symbol S occurs in X */
static int vf_occurs(L x, L s)
{
	for (; CONSP(x); x = CDR(x))
		if (vf_occurs(CAR(x), s))
			return 1;
	return x == s;
}

/* X with each subform EQUAL to a key of the alist AL replaced by its value (symbols by EQ) */
static L vf_subst(L x, L al)
{
	L a;
	for (a = al; CONSP(a); a = CDR(a))
		if (SYMBOLP(CAR(CAR(a))) ? x == CAR(CAR(a)) : equal(x, CAR(CAR(a))))
			return CDR(CAR(a));
	if (!CONSP(x))
		return x;
	return cons(vf_subst(CAR(x), al), vf_subst(CDR(x), al));
}

/* the conses of X */
static int vf_size(L x)
{
	int n = 0;
	for (; CONSP(x); x = CDR(x))
		n += 1 + vf_size(CAR(x));
	return n;
}

/* the places in X EQUAL to Y */
static int vf_count(L x, L y)
{
	int n;
	if (equal(x, y))
		return 1;
	for (n = 0; CONSP(x); x = CDR(x))
		n += vf_count(CAR(x), y);
	return n;
}

/* whether X reads no variable but the lane's elements PS (keywords, NIL and T aside): HEAD, X is an
   operator's place */
static int vf_closed(L x, L ps, int head, int *uses)
{
	if (SYMBOLP(x)) {
		if (head || x == NIL || x == T || is_keyword(x))
			return 1;
		if (vf_memq(x, ps)) {
			*uses = 1;
			return 1;
		}
		return 0;
	}
	if (!CONSP(x))
		return 1;
	if (sym_is(CAR(x), NV(QUOTE)) || sym_is(CAR(x), NV(FUNCTION)) || sym_is(CAR(x), NV(LAMBDA)))
		return 0;
	if (!vf_closed(CAR(x), ps, 1, uses))
		return 0;
	for (x = CDR(x); CONSP(x); x = CDR(x))
		if (!vf_closed(CAR(x), ps, 0, uses))
			return 0;
	return x == NIL;
}

/* the calls in X (and in them) over the lane's elements PS alone, onto OUT */
static L vf_candidates(fctx *c, L x, L ps, L out)
{
	int uses = 0;
	(void)c;
	if (!CONSP(x))
		return out;
	if (SYMBOLP(CAR(x)) && vf_closed(x, ps, 0, &uses) && uses)
		out = cons(x, out);
	for (; CONSP(x); x = CDR(x))
		out = vf_candidates(c, CAR(x), ps, out);
	return out;
}

/* (vmap w (lambda params . body) args...): W, its params and its args, or 0 */
static int vf_vmap(L init, L *params, L *args)
{
	L fn;
	if (!CONSP(init) || !core_sym(CAR(init), NV(VMAP)) || list_length(init) < 4 || !INTP(car(CDR(init))))
		return 0;
	fn = car(CDR(CDR(init)));
	if (!CONSP(fn) || !sym_is(CAR(fn), NV(LAMBDA)) || list_length(fn) < 3)
		return 0;
	*params = car(CDR(fn));
	*args = CDR(CDR(CDR(init)));
	if (list_length(*params) != list_length(*args))
		return 0;
	return (int)iv_to_i64(INT_IV(car(CDR(init))));
}

/* ---- effect-free forms, through the functions they call ---- */

static L vf_pure_memo = ABSENT; /* function symbol -> T effect-free, NIL not, 2 while walked */

static int vf_memq(L x, L l)
{
	for (; CONSP(l); l = CDR(l))
		if (CAR(l) == x)
			return 1;
	return 0;
}

/* the builtins that change or make something, or reach outside: a call of one has an effect (a fresh
   object's identity is one: two maps that shared it would share it) */
static int vf_effect_prim(const char *n)
{
	static const char *const bad[] = {
	    "RPLACA", "RPLACD", "NCONC", "NREVERSE", "SET", "INTERN", "MAKE-SYMBOL", "GENSYM", "%SORT", "GETHASH",
	    "REMHASH", "CLRHASH", "VECTOR", "MAKE-STRING-OUTPUT-STREAM", "GET-OUTPUT-STREAM-STRING", "WRITE-STRING",
	    "WRITE-CHAR", "WRITE-BYTE", "PRINT", "FORMAT", "ERROR", "FINISH-OUTPUT", "FORCE-OUTPUT",
	    "GET-INTERNAL-REAL-TIME", "FUNCALL", "APPLY", "EVAL", "CONS", "LIST", "LIST*", "APPEND", "COPY-LIST",
	    "MAKE-LIST", "RANDOM", "THROW", "SIGNAL", NULL};
	if (!strncmp(n, "%SET", 4) || !strncmp(n, "%MAKE", 5) || !strncmp(n, "%PUT", 4) || !strncmp(n, "%WRITE", 6) ||
	    strstr(n, "STRUCT-SET") || strstr(n, "HASH-PAIRS") || !strncmp(n, "%LIST-TO", 8))
		return 1;
	static nview bad_nv[sizeof bad / sizeof *bad];
	nview v;
	return np_find(n, strlen(n), &v) && nv_member(v, bad, bad_nv);
}

static int vf_pure(L form, L fenv, L bound, int depth);

static int vf_pure_list(L forms, L fenv, L bound, int depth)
{
	for (; CONSP(forms); forms = CDR(forms))
		if (!vf_pure(CAR(forms), fenv, bound, depth))
			return 0;
	return 1;
}

/* the variables of lambda list LL onto BOUND */
static L vf_bind_ll(L ll, L bound)
{
	for (; CONSP(ll); ll = CDR(ll))
		if (SYMBOLP(CAR(ll)))
			bound = cons(CAR(ll), bound);
		else if (CONSP(CAR(ll)) && SYMBOLP(CAR(CAR(ll))))
			bound = cons(CAR(CAR(ll)), bound);
	if (SYMBOLP(ll) && ll != NIL)
		bound = cons(ll, bound);
	return bound;
}

/* whether evaluating FORM changes nothing and reaches nothing outside (it may read the state): no SETQ but
   of a variable bound inside it (BOUND), no host function, no builtin that changes or makes something, and
   the same of each function it calls (a call of one that calls itself is taken as the rest of it is) */
static int vf_pure(L form, L fenv, L bound, int depth)
{
	L op, a, m;
	nview nv = NV_NONE;
	if (!CONSP(form))
		return 1;
	if (depth > 4000)
		return 0;
	op = CAR(form);
	a = CDR(form);
	if (!SYMBOLP(op))
		return 0; /* ((lambda ...) ...): not walked */
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_DECLARE || NV_EQ(nv, NV(GO)))
		return 1;
	if (op == S_FUNCTION)
		return 0;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			L b, nb = bound;
			for (b = car(a); CONSP(b); b = CDR(b)) {
				L x = CAR(b);
				if (CONSP(x) && !vf_pure(car(CDR(x)), fenv, NV_EQ(nv, NV(LET_star)) ? nb : bound, depth + 1))
					return 0;
				nb = cons(CONSP(x) ? CAR(x) : x, nb);
			}
			return vf_pure_list(cdr(a), fenv, nb, depth + 1);
		}
		if (NV_EQ(nv, NV(SETQ))) {
			for (; CONSP(a) && CONSP(CDR(a)); a = CDR(CDR(a)))
				if (!vf_memq(CAR(a), bound) || !vf_pure(CAR(CDR(a)), fenv, bound, depth + 1))
					return 0;
			return 1;
		}
		if (NV_EQ(nv, NV(MULTIPLE_VALUE_BIND)))
			return vf_pure(car(CDR(a)), fenv, bound, depth + 1) &&
			       vf_pure_list(CDR(CDR(a)), fenv, vf_bind_ll(car(a), bound), depth + 1);
		if (NV_EQ(nv, NV(MACROLET)))
			return vf_pure_list(cdr(a), fenv_add_macrolet(car(a), fenv), bound, depth + 1);
		if (NV_EQ(nv, NV(BLOCK)) || NV_EQ(nv, NV(RETURN_FROM)) || NV_EQ(nv, NV(THE)) || NV_EQ(nv, NV(EVAL_WHEN)))
			return vf_pure_list(cdr(a), fenv, bound, depth + 1);
		if (NV_EQ(nv, NV(IF)) || NV_EQ(nv, NV(PROGN)) || NV_EQ(nv, NV(LOCALLY)) || NV_EQ(nv, NV(TAGBODY)) ||
		    NV_EQ(nv, NV(MULTIPLE_VALUE_PROG1)) || NV_EQ(nv, NV(MULTIPLE_VALUE_CALL)) || NV_EQ(nv, NV(VALUES)))
			return vf_pure_list(a, fenv, bound, depth + 1);
		return 0; /* FLET, LABELS, CATCH, UNWIND-PROTECT, PROGV ...: not walked */
	}
	m = mexpand1(form, fenv);
	if (m != form)
		return vf_pure(m, fenv, bound, depth + 1);
	if (host_entry(op) != ABSENT)
		return 0;
	if (!(SYM_FLAGS(op) & SF_FBOUND))
		return 0;
	if (KIND(SYM_FN(op)) == K_PRIM) {
		if (vf_effect_prim(PRIM_NAME(SYM_FN(op))))
			return 0;
	} else if (KIND(SYM_FN(op)) == K_FN) {
		int found;
		L st;
		if (vf_pure_memo == ABSENT) {
			vf_pure_memo = mk_hash(0);
			gc_root(&vf_pure_memo);
		}
		st = hash_get(vf_pure_memo, op, &found);
		if (!found) {
			L fn = SYM_FN(op);
			int ok;
			hash_put(vf_pure_memo, op, mk_int64(2)); /* walking it: a call back in is taken as the rest */
			ok = vf_pure_list(parse_body(FN_BODY(fn), NULL, NULL), FN_FENV(fn), vf_bind_ll(FN_PARAMS(fn), NIL),
					  depth + 1);
			hash_put(vf_pure_memo, op, ok ? T : NIL);
			if (!ok)
				return 0;
		} else if (st == NIL)
			return 0;
	} else
		return 0;
	return vf_pure_list(a, fenv, bound, depth + 1);
}

static L vmap_fuse_rewrite(fctx *c, L form)
{
	L r = memo_get(form, 13), bindings, b, before = NIL, run = NIL, after, args = NIL, ps, al, bodies = NIL;
	L asyms = NIL, out = NIL, decl = NIL, vars = NIL, cands = NIL, shared = NIL, x;
	int w = 0, n, k, decls;
	if (r != ABSENT)
		return r == NIL ? ABSENT : r;
	memo_put(form, 13, NIL);
	bindings = car(CDR(form));
	{
		L d = NIL;
		parse_body(CDR(CDR(form)), &d, NULL);
		decls = d != NIL;
	}
	/* the first run of two or more lane maps of one width over the same operands */
	for (b = bindings; CONSP(b); b = CDR(b)) {
		L x0 = CAR(b), p, a, rb;
		int w1;
		if (CONSP(x0) && SYMBOLP(CAR(x0)) && (w1 = vf_vmap(car(CDR(x0)), &p, &a)) > 0 && 128 % w1 == 0 &&
		    (run == NIL || (w1 == w && equal(a, args)))) {
			for (rb = run; CONSP(rb); rb = CDR(rb))
				if (vf_occurs(car(CDR(CAR(rb))), CAR(x0)) || vf_occurs(car(CDR(x0)), CAR(CAR(rb))))
					break;
			if (rb == NIL) {
				if (run == NIL) {
					w = w1;
					args = a;
				}
				run = cons(x0, run);
				continue;
			}
		}
		if (list_length(run) >= 2)
			break;
		/* not a run yet: what came before it */
		for (; CONSP(run); run = CDR(run))
			before = cons(CAR(run), before);
		before = cons(x0, before);
		w = 0;
		args = NIL;
	}
	if (list_length(run) < 2 || decls)
		return ABSENT;
	after = b;
	run = nreverse(run);
	before = nreverse(before);
	for (x = args; CONSP(x); x = CDR(x))
		if (!vf_pure(CAR(x), c->fenv, NIL, 0))
			return ABSENT;
	n = 128 / w;
	/* each map's body with its params renamed to the first map's */
	{
		L p0 = NIL, a0;
		vf_vmap(car(CDR(CAR(run))), &p0, &a0);
		ps = p0;
		for (b = run; CONSP(b); b = CDR(b)) {
			L p, a, fn = car(CDR(CDR(car(CDR(CAR(b)))))), body;
			vf_vmap(car(CDR(CAR(b))), &p, &a);
			body = CDR(CDR(fn));
			body = CDR(body) == NIL ? CAR(body) : cons(cl_sym("PROGN"), body);
			for (al = NIL, x = ps; CONSP(p); p = CDR(p), x = CDR(x))
				al = cons(cons(CAR(p), CAR(x)), al);
			bodies = cons(vf_subst(body, al), bodies);
		}
		bodies = nreverse(bodies);
	}
	/* the subforms shared: over the lane's elements alone, effect-free, at more than one place, the
	   largest first; SHARED holds the smaller ones first, each read by the ones after it */
	for (b = bodies; CONSP(b); b = CDR(b))
		cands = vf_candidates(c, CAR(b), ps, cands);
	for (;;) {
		L best = ABSENT;
		int bs = 0;
		for (x = cands; CONSP(x); x = CDR(x)) {
			int cnt = 0, sz = vf_size(CAR(x));
			for (b = bodies; CONSP(b); b = CDR(b))
				cnt += vf_count(CAR(b), CAR(x));
			if (cnt >= 2 && sz > bs && vf_pure(CAR(x), c->fenv, NIL, 0)) {
				best = CAR(x);
				bs = sz;
			}
		}
		if (best == ABSENT)
			break;
		{
			/* also in the larger ones bound before it, which then read it: it is bound first */
			L t = make_symbol("SHARED"), nb = NIL, al1 = list1(cons(best, t));
			for (b = bodies; CONSP(b); b = CDR(b))
				nb = cons(vf_subst(CAR(b), al1), nb);
			bodies = nreverse(nb);
			for (b = shared; CONSP(b); b = CDR(b))
				CDR(CAR(b)) = vf_subst(CDR(CAR(b)), al1);
			shared = cons(cons(t, best), shared);
		}
	}
	if (shared == NIL)
		return ABSENT; /* nothing to share: VMAP's own lowering */
	/* the operands, once */
	for (x = args; CONSP(x); x = CDR(x)) {
		L s = make_symbol("A");
		asyms = cons(s, asyms);
		out = cons(list2(s, CAR(x)), out);
	}
	asyms = nreverse(asyms);
	/* each lane: its elements, the shared subforms, each map's body */
	{
		L results = NIL; /* per map: the lanes' result symbols, lane 0 first */
		for (b = run; CONSP(b); b = CDR(b))
			results = cons(NIL, results);
		for (k = 0; k < n; k++) {
			L lal = NIL, rr, nr = NIL;
			for (x = ps, al = asyms; CONSP(x); x = CDR(x), al = CDR(al)) {
				L s = make_symbol("P");
				out = cons(list2(s, list3(cl_sym("LDB"), list3(cl_sym("BYTE"), mk_int64(w), mk_int64((int64_t)w * k)),
							     CAR(al))),
					   out);
				vars = cons(s, vars);
				lal = cons(cons(CAR(x), s), lal);
			}
			for (x = shared; CONSP(x); x = CDR(x)) {
				L s = make_symbol("SHARED");
				out = cons(list2(s, vf_subst(CDR(CAR(x)), lal)), out);
				lal = cons(cons(CAR(CAR(x)), s), lal);
			}
			for (x = bodies, rr = results; CONSP(x); x = CDR(x), rr = CDR(rr)) {
				L s = make_symbol("R");
				out = cons(list2(s, vf_subst(CAR(x), lal)), out);
				nr = cons(cons(s, CAR(rr)), nr);
			}
			results = nreverse(nr);
		}
		for (b = run, x = results; CONSP(b); b = CDR(b), x = CDR(x)) {
			L terms = NIL, rs = nreverse(CAR(x)), q;
			for (k = 0, q = rs; CONSP(q); q = CDR(q), k++)
				terms = cons(list3(cl_sym("ASH"),
						   list3(cl_sym("LDB"), list3(cl_sym("BYTE"), mk_int64(w), mk_int64(0)), CAR(q)),
						   mk_int64((int64_t)w * k)),
					     terms);
			out = cons(list2(CAR(CAR(b)), cons(cl_sym("LOGIOR"), nreverse(terms))), out);
		}
	}
	decl = list2(cl_sym("DECLARE"),
		     cons(cl_sym("TYPE"), cons(list2(cl_sym("UNSIGNED-BYTE"), mk_int64(w)), nreverse(vars))));
	r = list4(cl_sym("LET*"), nreverse(out), decl, cons(cl_sym("LET*"), cons(after, CDR(CDR(form)))));
	if (before != NIL)
		r = list3(cl_sym("LET*"), before, r);
	memo_put(form, 13, r);
	return r;
}

static L be_gather_rewrite(fctx *c, L form)
{
	L spec, body, i, n, set, v, wf, y, p, q, byte, arr, idx, s, mf, base, x1, x2, nn, bb, fallback;
	iv wv, mv;
	uint64_t m;
	int k;
	if (memo_get(form, 5) != ABSENT) /* a fallback loop this made */
		return ABSENT;
	/* the same form each time it is lowered (its gensyms keep their types) */
	if ((fallback = memo_get(form, 6)) != ABSENT)
		return fallback;
	spec = car(CDR(form));
	body = CDR(CDR(form));
	if (!CONSP(spec) || list_length(spec) != 2 || !SYMBOLP(CAR(spec)) || list_length(body) != 1)
		return ABSENT;
	i = CAR(spec);
	n = car(CDR(spec));
	set = CAR(body);
	if (!CONSP(set) || !sym_is(CAR(set), NV(SETQ)) || list_length(CDR(set)) != 2 || !SYMBOLP(car(CDR(set))))
		return ABSENT;
	v = car(CDR(set));
	if (v == i || !binop(car(CDR(CDR(set))), NV(WRAP), &wf, &y) || !const_int(c, wf, &wv) || !iv_fits_u64(wv) ||
	    iv_lo(wv) == 0 || iv_lo(wv) > 128)
		return ABSENT;
	if (!binop(y, NV(LOGIOR), &p, &q))
		return ABSENT;
	if (binop(q, NV(ASH), &x1, &x2) && x1 == v && INTP(x2) && iv_eq(INT_IV(x2), iv_from_i64(8))) {
		L t = p; p = q; q = t;
	}
	if (!binop(p, NV(ASH), &x1, &x2) || x1 != v || !INTP(x2) || !iv_eq(INT_IV(x2), iv_from_i64(8)))
		return ABSENT;
	for (byte = q, k = 0; CONSP(byte) && !sym_is(CAR(byte), NV(AREF)) && k < 8; k++)
		byte = mexpand(byte, c->fenv);
	if (!binop(byte, NV(AREF), &arr, &idx) || !binop(idx, NV(LOGAND), &s, &mf))
		return ABSENT;
	if (!const_int(c, mf, &mv)) {
		L t = s; s = mf; mf = t;
		if (!const_int(c, mf, &mv))
			return ABSENT;
	}
	if (!iv_fits_u64(mv) || (m = iv_lo(mv)) == 0 || ((m + 1) & m) != 0 || m > ((uint64_t)1 << 32))
		return ABSENT;
	if (!binop(s, NV(plus), &x1, &x2))
		return ABSENT;
	if (x1 == i)
		base = x2;
	else if (x2 == i)
		base = x1;
	else
		return ABSENT;
	if (!(INTP(base) || (SYMBOLP(base) && base != v && base != i)) || tree_has(arr, v) || tree_has(arr, i) ||
	    tree_has(n, v))
		return ABSENT;
	{ /* the array's type: bytes, M + 1 of them (its code is made again by the form below) */
		sbuf scratch = {0, 0, 0};
		sbuf *save = c->out;
		cv at;
		c->out = &scratch;
		at = lw(c, arr, 1);
		c->out = save;
		free(scratch.p);
		if (at.t->k != LT_ARRAY || at.t->elem->k != LT_INT || at.t->elem->bits != 8 || at.t->elem->sgn ||
		    (uint64_t)at.t->n != m + 1)
			return ABSENT;
	}
	nn = make_symbol("N");
	bb = make_symbol("B");
	/* the loop where the bytes wrap: the same, marked so as not to be matched again */
	fallback = list3(cl_sym("DOTIMES"), list2(i, nn), set);
	OBJ_FILE(fallback) = OBJ_FILE(form);
	OBJ_LINE(fallback) = OBJ_LINE(form);
	memo_put(fallback, 5, T);
	{
		L m1 = mk_int(iv_add(mv, iv_from_i64(1), &k));
		L test = list3(cl_sym("AND"), list3(cl_sym("<="), nn, mk_int64(16)),
			       list3(cl_sym("<="), list3(cl_sym("+"), bb, nn), m1));
		L fast = list3(cl_sym("SETQ"), v,
			       cons(cl_sym("%BE-GATHER"), cons(wf, cons(v, cons(arr, list2(bb, nn))))));
		L r = list3(cl_sym("LET*"), list2(list2(nn, n), list2(bb, list3(cl_sym("LOGAND"), base, mf))),
			    list4(cl_sym("IF"), test, fast, fallback));
		OBJ_FILE(r) = OBJ_FILE(form);
		OBJ_LINE(r) = OBJ_LINE(form);
		memo_put(form, 6, r);
		return r;
	}
}

/* Its counterpart for stores:
 *   (dotimes (i n) (setf BYTE (ldb (byte 8 (* 8 (- n 1 i))) v)))
 * with BYTE as above and N the loop's count, is lowered as
 *   (let* ((#:n n) (#:b (logand base m)))
 *     (if (and (<= #:n 16) (<= (+ #:b #:n) (+ m 1)))
 *         (%be-scatter a #:b #:n v)              ; the bytes in one byte swap and one store
 *         (dotimes (i #:n) BODY)))
 * A, BASE and V are evaluated once: the loop changes only the array. */

/* (* 8 (- N 1 I)), either factor first */
static int be_byte_shift(L f, L n, L i)
{
	L x, y, d;
	if (!binop(f, NV(star), &x, &y))
		return 0;
	d = INTP(x) && iv_eq(INT_IV(x), iv_from_i64(8)) ? y : INTP(y) && iv_eq(INT_IV(y), iv_from_i64(8)) ? x : ABSENT;
	return d != ABSENT && CONSP(d) && sym_is(CAR(d), NV(minus)) && list_length(CDR(d)) == 3 && car(CDR(d)) == n &&
	       INTP(car(CDR(CDR(d)))) && iv_eq(INT_IV(car(CDR(CDR(d)))), iv_from_i64(1)) && car(CDR(CDR(CDR(d)))) == i;
}

static L be_scatter_rewrite(fctx *c, L form)
{
	L spec, body, i, n, set, place, val, bs, v, w, pos, arr, idx, s, mf, base, x1, x2, nn, bb, fallback;
	iv mv;
	uint64_t m;
	int k;
	if (memo_get(form, 5) != ABSENT)
		return ABSENT;
	if ((fallback = memo_get(form, 6)) != ABSENT)
		return fallback;
	spec = car(CDR(form));
	body = CDR(CDR(form));
	if (!CONSP(spec) || list_length(spec) != 2 || !SYMBOLP(CAR(spec)) || list_length(body) != 1)
		return ABSENT;
	i = CAR(spec);
	n = car(CDR(spec));
	set = CAR(body);
	if (!binop(set, NV(SETF), &place, &val) || !binop(val, NV(LDB), &bs, &v) || !binop(bs, NV(BYTE), &w, &pos) ||
	    !INTP(w) || !iv_eq(INT_IV(w), iv_from_i64(8)) || !SYMBOLP(n) || n == i || !be_byte_shift(pos, n, i) ||
	    tree_has(v, i))
		return ABSENT;
	for (k = 0; CONSP(place) && !sym_is(CAR(place), NV(AREF)) && k < 8; k++)
		place = mexpand(place, c->fenv);
	if (!binop(place, NV(AREF), &arr, &idx) || !binop(idx, NV(LOGAND), &s, &mf))
		return ABSENT;
	if (!const_int(c, mf, &mv)) {
		L t = s; s = mf; mf = t;
		if (!const_int(c, mf, &mv))
			return ABSENT;
	}
	if (!iv_fits_u64(mv) || (m = iv_lo(mv)) == 0 || ((m + 1) & m) != 0 || m > ((uint64_t)1 << 32))
		return ABSENT;
	if (!binop(s, NV(plus), &x1, &x2))
		return ABSENT;
	if (x1 == i)
		base = x2;
	else if (x2 == i)
		base = x1;
	else
		return ABSENT;
	if (!(INTP(base) || (SYMBOLP(base) && base != i)) || tree_has(arr, i))
		return ABSENT;
	{ /* bytes, M + 1 of them */
		sbuf scratch = {0, 0, 0};
		sbuf *save = c->out;
		cv at;
		c->out = &scratch;
		at = lw(c, arr, 1);
		c->out = save;
		free(scratch.p);
		if (at.t->k != LT_ARRAY || at.t->elem->k != LT_INT || at.t->elem->bits != 8 || at.t->elem->sgn ||
		    (uint64_t)at.t->n != m + 1)
			return ABSENT;
	}
	nn = make_symbol("N");
	bb = make_symbol("B");
	/* the loop as written, for where the bytes wrap; N there is the original count, which it does not change */
	fallback = list3(cl_sym("DOTIMES"), list2(i, nn), set);
	OBJ_FILE(fallback) = OBJ_FILE(form);
	OBJ_LINE(fallback) = OBJ_LINE(form);
	memo_put(fallback, 5, T);
	{
		L m1 = mk_int(iv_add(mv, iv_from_i64(1), &k));
		L test = list3(cl_sym("AND"), list3(cl_sym("<="), nn, mk_int64(16)),
			       list3(cl_sym("<="), list3(cl_sym("+"), bb, nn), m1));
		L fast = cons(cl_sym("%BE-SCATTER"), cons(arr, cons(bb, list2(nn, v))));
		L r = list3(cl_sym("LET*"), list2(list2(nn, n), list2(bb, list3(cl_sym("LOGAND"), base, mf))),
			    list4(cl_sym("IF"), test, fast, fallback));
		OBJ_FILE(r) = OBJ_FILE(form);
		OBJ_LINE(r) = OBJ_LINE(form);
		memo_put(form, 6, r);
		return r;
	}
}

/* ---- byte copies, loop fission, loop widening and loop unswitching -----------------------------------
 *
 * Four general DOTIMES rewrites over the static subset:
 *   1. byte_copy_rewrite: single-sink contiguous byte copy between a byte array (plain or power-of-two
 *      wrapping) and guest memory -> %mem-get / %mem-put (one bulk copy where in bounds / unwrapped).
 *   2. loop_fission_rewrite: multi-sink contiguous guest-memory byte read into provably disjoint byte
 *      arrays -> guest-memory copy loop (triggers byte_copy_rewrite) followed by array-to-array copy loops.
 *   3. loop_widen_rewrite: read-only contiguous byte-array vs guest-memory compare with early exit ->
 *      64-bit word loop (%be-word64 vs host-mem-read64) + byte tail loop, falling back if short/unaligned.
 *   4. loop_unswitch_rewrite: hoist a provably loop-invariant, pure, trap-free branch (IF/WHEN/UNLESS)
 *      out of a bounded-size DOTIMES into two specialised loops. */

static L copy_loc(L dst, L src)
{
	if (CONSP(dst) && CONSP(src)) {
		OBJ_FILE(dst) = OBJ_FILE(src);
		OBJ_LINE(dst) = OBJ_LINE(src);
	}
	return dst;
}

static L copy_tree_loc(L x)
{
	if (!CONSP(x))
		return x;
	return copy_loc(cons(copy_tree_loc(CAR(x)), copy_tree_loc(CDR(x))), x);
}

static int addr_plus_i(L f, L i, L *base)
{
	L x1, x2;
	if (!binop(f, NV(plus), &x1, &x2))
		return 0;
	*base = x1 == i ? x2 : x2 == i ? x1 : ABSENT;
	return *base != ABSENT && (INTP(*base) || (SYMBOLP(*base) && *base != i));
}

/* root defining struct for slot IDX of SNAME (follows :include inheritance) */
static L struct_slot_root(L sname, int idx)
{
	while (SYMBOLP(sname) && sname != NIL) {
		L p = struct_parent(sname);
		if (p == NIL || !SYMBOLP(p))
			break;
		if (idx < list_length(struct_slots(p)))
			sname = p;
		else
			break;
	}
	return sname;
}

/* whether OP is a defstruct slot reader: root struct and slot index in *root_out, *idx_out */
static int struct_accessor_info(L op, L *root_out, int *idx_out)
{
	L fn, body, e, qtype, idxf;
	int idx;
	if (!SYMBOLP(op) || !(SYM_FLAGS(op) & SF_FBOUND) || KIND(SYM_FN(op)) != K_FN)
		return 0;
	fn = SYM_FN(op);
	if (!CONSP(FN_PARAMS(fn)) || CDR(FN_PARAMS(fn)) != NIL || !SYMBOLP(CAR(FN_PARAMS(fn))))
		return 0;
	body = parse_body(FN_BODY(fn), NULL, NULL);
	if (!CONSP(body) || CDR(body) != NIL)
		return 0;
	e = CAR(body);
	while (CONSP(e) && (sym_is(CAR(e), NV(BLOCK)) || sym_is(CAR(e), NV(THE))) && list_length(e) == 3)
		e = car(CDR(CDR(e)));
	if (!CONSP(e) || !sym_is(CAR(e), NV(pct_STRUCT_REF)) || list_length(e) != 4)
		return 0;
	if (car(CDR(e)) != CAR(FN_PARAMS(fn)))
		return 0;
	qtype = car(CDR(CDR(e)));
	idxf = car(CDR(CDR(CDR(e))));
	if (!CONSP(qtype) || CAR(qtype) != S_QUOTE || !SYMBOLP(car(CDR(qtype))) || !INTP(idxf))
		return 0;
	idx = (int)iv_to_i64(INT_IV(idxf));
	if (idx < 0)
		return 0;
	*idx_out = idx;
	*root_out = struct_slot_root(car(CDR(qtype)), idx);
	return 1;
}

enum { AP_UNKNOWN = 0, AP_GLOBAL, AP_SLOT, AP_LOCAL };

typedef struct {
	int kind;
	L sym;   /* AP_GLOBAL: global symbol; AP_SLOT: root struct symbol */
	int idx; /* AP_SLOT: slot index */
	var *v;  /* AP_LOCAL: local stack array var */
} arr_prov;

static void array_prov(fctx *c, L a, arr_prov *p)
{
	int k;
	p->kind = AP_UNKNOWN;
	p->sym = NIL;
	p->idx = -1;
	p->v = NULL;
	for (k = 0; CONSP(a) && k < 8; k++) {
		L m = mexpand1(a, c->fenv);
		if (m == a)
			break;
		a = m;
	}
	if (SYMBOLP(a)) {
		var *v = find_var(c, a);
		if (v) {
			if (v->t && v->t->k == LT_ARRAY && v->t->local) {
				p->kind = AP_LOCAL;
				p->v = v;
			}
			return;
		}
		if (SYM_FLAGS(a) & SF_BOUND) {
			p->kind = AP_GLOBAL;
			p->sym = a;
		}
		return;
	}
	if (CONSP(a) && SYMBOLP(CAR(a))) {
		L root;
		int idx;
		if (sym_is(CAR(a), NV(pct_STRUCT_REF)) && list_length(a) == 4) {
			L qtype = car(CDR(CDR(a))), idxf = car(CDR(CDR(CDR(a))));
			if (CONSP(qtype) && CAR(qtype) == S_QUOTE && SYMBOLP(car(CDR(qtype))) && INTP(idxf)) {
				idx = (int)iv_to_i64(INT_IV(idxf));
				if (idx >= 0) {
					p->kind = AP_SLOT;
					p->sym = struct_slot_root(car(CDR(qtype)), idx);
					p->idx = idx;
				}
			}
			return;
		}
		if (list_length(a) == 2 && struct_accessor_info(CAR(a), &root, &idx)) {
			p->kind = AP_SLOT;
			p->sym = root;
			p->idx = idx;
		}
	}
}

/* provably non-aliasing byte arrays: distinct globals, distinct embedded struct array slots,
   distinct local make-array bindings, or across those disjoint storage classes. Unknown/parameter
   arrays are conservatively treated as may-alias. */
static int arrays_disjoint(fctx *c, L a1, L a2)
{
	arr_prov p1, p2;
	array_prov(c, a1, &p1);
	array_prov(c, a2, &p2);
	if (p1.kind == AP_UNKNOWN || p2.kind == AP_UNKNOWN)
		return 0;
	if (p1.kind != p2.kind)
		return 1;
	if (p1.kind == AP_GLOBAL)
		return p1.sym != p2.sym;
	if (p1.kind == AP_SLOT)
		return p1.sym != p2.sym || p1.idx != p2.idx;
	return p1.v != p2.v;
}

typedef struct {
	L arr;
	L base;
	L mask_f;
	uint64_t size;
	int wrapped;
} byte_place;

/* (aref A (logand (+ B i) M)) of a byte array of M + 1 elements, OR plain (aref A (+ B i)) / (aref A i)
   of a static byte array of SIZE elements */
static int byte_array_place(fctx *c, L place, L i, byte_place *bp)
{
	L arr, idx, s, mk, base;
	iv mv;
	uint64_t m = 0;
	int k, wrapped = 0;
	for (k = 0; CONSP(place) && !sym_is(CAR(place), NV(AREF)) && k < 8; k++)
		place = mexpand(place, c->fenv);
	if (!binop(place, NV(AREF), &arr, &idx) || tree_has(arr, i) || !vf_pure(arr, c->fenv, NIL, 0))
		return 0;
	if (binop(idx, NV(LOGAND), &s, &mk)) {
		if (!const_int(c, mk, &mv)) {
			L t = s;
			s = mk;
			mk = t;
			if (!const_int(c, mk, &mv))
				return 0;
		}
		if (!iv_fits_u64(mv) || (m = iv_lo(mv)) == 0 || ((m + 1) & m) != 0 || m > ((uint64_t)1 << 32))
			return 0;
		if (s == i)
			base = mk_int64(0);
		else if (!addr_plus_i(s, i, &base))
			return 0;
		wrapped = 1;
	} else if (idx == i) {
		base = mk_int64(0);
		mk = ABSENT;
	} else if (addr_plus_i(idx, i, &base)) {
		mk = ABSENT;
	} else {
		return 0;
	}
	{
		sbuf scratch = {0, 0, 0};
		sbuf *save = c->out;
		cv at;
		c->out = &scratch;
		at = lw(c, arr, 1);
		c->out = save;
		free(scratch.p);
		if (at.t->k != LT_ARRAY || at.t->ne || at.t->elem->k != LT_INT || at.t->elem->bits != 8 ||
		    at.t->elem->sgn || at.t->n <= 0)
			return 0;
		if (wrapped && (uint64_t)at.t->n != m + 1)
			return 0;
		bp->arr = arr;
		bp->base = base;
		bp->mask_f = mk;
		bp->size = (uint64_t)at.t->n;
		bp->wrapped = wrapped;
		return 1;
	}
}

/* (OP (ldb (byte 32 0) (+ E i)) ...) or (OP (ldb (byte 32 0) i) ...) of host function OP: E in *e */
static int guest_byte_at(fctx *c, L f, nview op, L i, L *e)
{
	L addr, bs, x, w, pos;
	int k;
	if (!CONSP(f) || !sym_is(CAR(f), op) || !CONSP(CDR(f)))
		return 0;
	addr = car(CDR(f));
	for (k = 0; CONSP(addr) && !sym_is(CAR(addr), NV(LDB)) && k < 8; k++)
		addr = mexpand1(addr, c->fenv);
	if (!binop(addr, NV(LDB), &bs, &x) || !binop(bs, NV(BYTE), &w, &pos) || !INTP(w) ||
	    !iv_eq(INT_IV(w), iv_from_i64(32)) || !INTP(pos) || !iv_eq(INT_IV(pos), iv_from_i64(0)))
		return 0;
	if (x == i) {
		*e = mk_int64(0);
		return 1;
	}
	return addr_plus_i(x, i, e);
}

/* overflow-free bounds check: 0 <= n and (wrapped: n <= size - b; plain: 0 <= b <= size and n <= size - b) */
static L range_guard(L nn, L bb, uint64_t size, int wrapped)
{
	L sz = mk_int(iv_from_u64(size));
	L rem = list3(cl_sym("-"), sz, bb);
	L fits = list3(cl_sym("<="), nn, rem);
	L nn_ge = list3(cl_sym(">="), nn, mk_int64(0));
	if (wrapped)
		return list3(cl_sym("AND"), nn_ge, fits);
	return cons(cl_sym("AND"),
		    cons(nn_ge, cons(list3(cl_sym(">="), bb, mk_int64(0)),
				     list2(list3(cl_sym("<="), bb, sz), fits))));
}

static L bp_aref_expr(const byte_place *bp, L a_sym, L b_sym, L i_sym)
{
	L idx;
	if (bp->wrapped)
		idx = list3(cl_sym("LOGAND"), list3(cl_sym("+"), b_sym, i_sym), bp->mask_f);
	else if (INTP(bp->base) && iv_eq(INT_IV(bp->base), iv_from_i64(0)))
		idx = i_sym;
	else
		idx = list3(cl_sym("+"), b_sym, i_sym);
	return list3(cl_sym("AREF"), a_sym, idx);
}

static L byte_copy_rewrite(fctx *c, L form)
{
	L spec, body, i, n, f, place, val, e = ABSENT, nn, bb, fallback, prim;
	byte_place bp;
	int k;
	if (memo_get(form, 5) != ABSENT)
		return ABSENT;
	if ((fallback = memo_get(form, 9)) != ABSENT)
		return fallback;
	spec = car(CDR(form));
	body = CDR(CDR(form));
	if (!CONSP(spec) || list_length(spec) != 2 || !SYMBOLP(CAR(spec)) || list_length(body) != 1)
		return ABSENT;
	i = CAR(spec);
	n = car(CDR(spec));
	f = CAR(body);
	for (k = 0; CONSP(f) && !sym_is(CAR(f), NV(SETF)) && !sym_is(CAR(f), NV(HOST_MEM_WRITE8)) && k < 8; k++)
		f = mexpand(f, c->fenv);
	if (binop(f, NV(SETF), &place, &val)) {
		for (k = 0; CONSP(val) && !sym_is(CAR(val), NV(HOST_MEM_READ8)) && k < 8; k++)
			val = mexpand(val, c->fenv);
		if (!byte_array_place(c, place, i, &bp) || !guest_byte_at(c, val, NV(HOST_MEM_READ8), i, &e) ||
		    list_length(val) != 2)
			return ABSENT;
		prim = cl_sym("%MEM-GET");
	} else if (guest_byte_at(c, f, NV(HOST_MEM_WRITE8), i, &e) && list_length(f) == 3) {
		L bs, x, w, pos, v = car(CDR(CDR(f)));
		if (!binop(v, NV(LDB), &bs, &x) || !binop(bs, NV(BYTE), &w, &pos) || !INTP(w) ||
		    !iv_eq(INT_IV(w), iv_from_i64(8)) || !INTP(pos) || !iv_eq(INT_IV(pos), iv_from_i64(0)) ||
		    !byte_array_place(c, x, i, &bp))
			return ABSENT;
		prim = cl_sym("%MEM-PUT");
	} else
		return ABSENT;
	if (tree_has(n, i))
		return ABSENT;
	nn = make_symbol("N");
	bb = make_symbol("B");
	fallback = copy_loc(list3(cl_sym("DOTIMES"), list2(i, nn), copy_tree_loc(CAR(body))), form);
	memo_put(fallback, 5, T);
	memo_put(fallback, 24, T);
	{
		L b_init = bp.wrapped ? list3(cl_sym("LOGAND"), bp.base, bp.mask_f) : bp.base;
		L test = range_guard(nn, bb, bp.size, bp.wrapped);
		L fast = copy_loc(cons(prim, cons(bp.arr, cons(bb, list2(e, nn)))), form);
		L r = copy_loc(list3(cl_sym("LET*"), list2(list2(nn, n), list2(bb, b_init)),
				     list4(cl_sym("IF"), test, fast, fallback)),
			       form);
		memo_put(form, 9, r);
		return r;
	}
}

/* ---- loop fission for bulk host_mem_get fusion ------------------------------------------------------
 *
 * A counted byte loop reading contiguous guest memory into two or more provably disjoint byte arrays:
 *   (dotimes (i n) (let ((b (mem-read 8 (+ e i)))) (setf place1 b place2 b ...)))
 * or sequential:
 *   (dotimes (i n) (setf place1 (mem-read 8 (+ e i))) (setf place2 place1))
 * splits into a single-sink guest-memory read loop into place1 (which byte_copy_rewrite turns into
 * %mem-get -> host_mem_get) followed by array-to-array byte copy loops from place1 to place2...
 * Guarded so that place1 never wraps onto itself and no plain sink can trap out of order. */

enum { FISS_MAX_SINKS = 4 };

static int fiss_collect_setf_b(L forms, L b, L *places, int *nsinks)
{
	for (; CONSP(forms); forms = CDR(forms)) {
		L f = CAR(forms), p;
		if (!CONSP(f) || !sym_is(CAR(f), NV(SETF)))
			return 0;
		p = CDR(f);
		if (!CONSP(p) || (list_length(p) & 1) != 0)
			return 0;
		for (; CONSP(p); p = CDR(CDR(p))) {
			if (CAR(CDR(p)) != b || *nsinks >= FISS_MAX_SINKS)
				return 0;
			places[(*nsinks)++] = CAR(p);
		}
	}
	return *nsinks >= 2;
}

static L loop_fission_rewrite(fctx *c, L form)
{
	L spec, body, decls = NIL, i, n, e = ABSENT, b = NIL, mem_op = ABSENT;
	L places[FISS_MAX_SINKS], r, fallback;
	byte_place bp[FISS_MAX_SINKS];
	int nsinks = 0, k, j;
	if (memo_get(form, 5) != ABSENT)
		return ABSENT;
	if ((r = memo_get(form, 25)) != ABSENT)
		return r;
	spec = car(CDR(form));
	if (!CONSP(spec) || list_length(spec) != 2 || !SYMBOLP(CAR(spec)))
		return ABSENT;
	i = CAR(spec);
	n = car(CDR(spec));
	if (tree_has(n, i))
		return ABSENT;
	body = parse_body(CDR(CDR(form)), &decls, NULL);
	if (decls != NIL || !CONSP(body))
		return ABSENT;
	if (CDR(body) == NIL && CONSP(CAR(body)) &&
	    (sym_is(CAR(CAR(body)), NV(LET)) || sym_is(CAR(CAR(body)), NV(LET_star)))) {
		L lf = CAR(body), binds = car(CDR(lf)), ldecls = NIL, lbody, init;
		if (!CONSP(binds) || CDR(binds) != NIL || !CONSP(CAR(binds)) || list_length(CAR(binds)) != 2 ||
		    !SYMBOLP(CAR(CAR(binds))))
			return ABSENT;
		b = CAR(CAR(binds));
		if (b == i)
			return ABSENT;
		init = car(CDR(CAR(binds)));
		for (k = 0; CONSP(init) && !sym_is(CAR(init), NV(HOST_MEM_READ8)) && k < 8; k++)
			init = mexpand(init, c->fenv);
		if (!guest_byte_at(c, init, NV(HOST_MEM_READ8), i, &e) || list_length(init) != 2 || e == b)
			return ABSENT;
		mem_op = CAR(init);
		lbody = parse_body(CDR(CDR(lf)), &ldecls, NULL);
		if (!fiss_collect_setf_b(lbody, b, places, &nsinks))
			return ABSENT;
	} else {
		L f0 = CAR(body), p0, v0, rest;
		if (!binop(f0, NV(SETF), &p0, &v0))
			return ABSENT;
		for (k = 0; CONSP(v0) && !sym_is(CAR(v0), NV(HOST_MEM_READ8)) && k < 8; k++)
			v0 = mexpand(v0, c->fenv);
		if (!guest_byte_at(c, v0, NV(HOST_MEM_READ8), i, &e) || list_length(v0) != 2)
			return ABSENT;
		mem_op = CAR(v0);
		places[nsinks++] = p0;
		for (rest = CDR(body); CONSP(rest); rest = CDR(rest)) {
			L pk, vk;
			if (!binop(CAR(rest), NV(SETF), &pk, &vk) || !equal(vk, p0) || nsinks >= FISS_MAX_SINKS)
				return ABSENT;
			places[nsinks++] = pk;
		}
		if (nsinks < 2)
			return ABSENT;
	}
	for (k = 0; k < nsinks; k++) {
		if (!byte_array_place(c, places[k], i, &bp[k]))
			return ABSENT;
		if (b != NIL && (tree_has(bp[k].arr, b) || bp[k].base == b))
			return ABSENT;
	}
	for (j = 0; j < nsinks; j++)
		for (k = j + 1; k < nsinks; k++)
			if (!arrays_disjoint(c, bp[j].arr, bp[k].arr))
				return ABSENT;
	{
		L nn = make_symbol("N"), ee = make_symbol("E");
		L asyms[FISS_MAX_SINKS], bsyms[FISS_MAX_SINKS];
		L binds = NIL, guards = NIL, loops = NIL;
		L read0, loop0, mem_call, fast;
		binds = cons(list2(nn, n), binds);
		binds = cons(list2(ee, e), binds);
		for (k = 0; k < nsinks; k++) {
			L b_init = bp[k].wrapped ? list3(cl_sym("LOGAND"), bp[k].base, bp[k].mask_f) : bp[k].base;
			asyms[k] = make_symbol("A");
			bsyms[k] = make_symbol("B");
			binds = cons(list2(asyms[k], bp[k].arr), binds);
			binds = cons(list2(bsyms[k], b_init), binds);
		}
		binds = nreverse(binds);
		/* primary sink 0: must not wrap onto itself and must be in bounds */
		guards = cons(range_guard(nn, bsyms[0], bp[0].size, bp[0].wrapped), guards);
		for (k = 1; k < nsinks; k++)
			if (!bp[k].wrapped)
				guards = cons(range_guard(nn, bsyms[k], bp[k].size, 0), guards);
		guards = nreverse(guards);
		guards = CDR(guards) == NIL ? CAR(guards) : cons(cl_sym("AND"), guards);
		/* loop 0: contiguous guest memory read into sink 0 -> triggers byte_copy_rewrite */
		mem_call = list2(mem_op, list3(cl_sym("LDB"), list3(cl_sym("BYTE"), mk_int64(32), mk_int64(0)),
					       list3(cl_sym("+"), ee, i)));
		loop0 = copy_loc(list3(cl_sym("DOTIMES"), list2(i, nn),
				       copy_loc(list3(cl_sym("SETF"), bp_aref_expr(&bp[0], asyms[0], bsyms[0], i),
						      mem_call),
						form)),
				 form);
		memo_put(loop0, 24, T); /* skip unswitch, allow byte_copy_rewrite */
		loops = cons(loop0, loops);
		read0 = bp_aref_expr(&bp[0], asyms[0], bsyms[0], i);
		for (k = 1; k < nsinks; k++) {
			L lk = copy_loc(list3(cl_sym("DOTIMES"), list2(i, nn),
					      copy_loc(list3(cl_sym("SETF"),
							     bp_aref_expr(&bp[k], asyms[k], bsyms[k], i),
							     copy_tree_loc(read0)),
						       form)),
					form);
			memo_put(lk, 5, T);
			memo_put(lk, 24, T);
			loops = cons(lk, loops);
		}
		fast = copy_loc(cons(cl_sym("PROGN"), nreverse(loops)), form);
		fallback = copy_loc(cons(cl_sym("DOTIMES"), cons(list2(i, nn), copy_tree_loc(body))), form);
		memo_put(fallback, 5, T);
		memo_put(fallback, 24, T);
		r = copy_loc(list3(cl_sym("LET*"), binds, list4(cl_sym("IF"), guards, fast, fallback)), form);
		memo_put(form, 25, r);
		return r;
	}
}

/* ---- loop widening: byte-wise array vs guest-memory compare -> 64-bit word loads --------------------
 *
 * A pure read-only counted loop comparing contiguous bytes of a byte array against guest memory with
 * early return on mismatch (as an SPU lock-line reservation check is written):
 *   (dotimes (i n res) (unless (= (aref a (+ b i)) (mem-read 8 (+ e i))) (return mis)))
 * widens into a 64-bit word loop (%be-word64 vs host-mem-read64) plus a byte tail loop (folded away
 * when N is a constant multiple of 8), guarded to fall back to the original byte loop when N < 8 or
 * the array range wraps / goes out of bounds. */

static int widen_parse_exit(L exit_f, L i, L *blk_out, L *mis_out)
{
	if (!CONSP(exit_f) || !SYMBOLP(CAR(exit_f)))
		return 0;
	if (sym_is(CAR(exit_f), NV(RETURN)) && (list_length(exit_f) == 1 || list_length(exit_f) == 2)) {
		*blk_out = NIL;
		*mis_out = list_length(exit_f) == 2 ? car(CDR(exit_f)) : NIL;
		return !tree_has(*mis_out, i);
	}
	if (sym_is(CAR(exit_f), NV(RETURN_FROM)) && (list_length(exit_f) == 2 || list_length(exit_f) == 3) &&
	    SYMBOLP(car(CDR(exit_f)))) {
		*blk_out = car(CDR(exit_f));
		*mis_out = list_length(exit_f) == 3 ? car(CDR(CDR(exit_f))) : NIL;
		return !tree_has(*mis_out, i);
	}
	return 0;
}

static L loop_widen_rewrite(fctx *c, L form)
{
	L spec, decls = NIL, body, i, n, res = NIL, f, cond, exit_f, x, y, e = ABSENT;
	L mem_f, arr_f, read8, read64, exit_blk = NIL, mis = NIL, r;
	byte_place bp;
	int k, neg = 0, st;
	if (memo_get(form, 5) != ABSENT)
		return ABSENT;
	if ((r = memo_get(form, 26)) != ABSENT)
		return r;
	spec = car(CDR(form));
	if (!CONSP(spec) || (list_length(spec) != 2 && list_length(spec) != 3) || !SYMBOLP(CAR(spec)))
		return ABSENT;
	i = CAR(spec);
	n = car(CDR(spec));
	if (list_length(spec) == 3)
		res = car(CDR(CDR(spec)));
	if (tree_has(n, i) || tree_has(res, i))
		return ABSENT;
	body = parse_body(CDR(CDR(form)), &decls, NULL);
	if (decls != NIL || !CONSP(body) || CDR(body) != NIL)
		return ABSENT;
	f = CAR(body);
	if (!CONSP(f) || !SYMBOLP(CAR(f)))
		return ABSENT;
	if (sym_is(CAR(f), NV(UNLESS)) && list_length(f) == 3) {
		cond = car(CDR(f));
		exit_f = car(CDR(CDR(f)));
		neg = 0; /* exit when cond is false: expect (= x y) */
	} else if (sym_is(CAR(f), NV(WHEN)) && list_length(f) == 3) {
		cond = car(CDR(f));
		exit_f = car(CDR(CDR(f)));
		neg = 1; /* exit when cond is true: expect (/= x y) */
	} else if (sym_is(CAR(f), NV(IF)) && list_length(f) == 4 && car(CDR(CDR(f))) == NIL) {
		cond = car(CDR(f));
		exit_f = car(CDR(CDR(CDR(f))));
		neg = 0;
	} else if (sym_is(CAR(f), NV(IF)) && (list_length(f) == 3 || (list_length(f) == 4 && car(CDR(CDR(CDR(f)))) == NIL))) {
		cond = car(CDR(f));
		exit_f = car(CDR(CDR(f)));
		neg = 1;
	} else
		return ABSENT;
	if (!binop(cond, neg ? NV(slash_eq) : NV(eq), &x, &y))
		return ABSENT;
	if (!widen_parse_exit(exit_f, i, &exit_blk, &mis))
		return ABSENT;
	/* expand macros on both sides to see AREF and HOST-MEM-READ8 */
	for (k = 0; CONSP(x) && !sym_is(CAR(x), NV(HOST_MEM_READ8)) && !sym_is(CAR(x), NV(AREF)) && k < 8; k++)
		x = mexpand(x, c->fenv);
	for (k = 0; CONSP(y) && !sym_is(CAR(y), NV(HOST_MEM_READ8)) && !sym_is(CAR(y), NV(AREF)) && k < 8; k++)
		y = mexpand(y, c->fenv);
	if (guest_byte_at(c, y, NV(HOST_MEM_READ8), i, &e) && list_length(y) == 2 && byte_array_place(c, x, i, &bp)) {
		mem_f = y;
		arr_f = x;
	} else if (guest_byte_at(c, x, NV(HOST_MEM_READ8), i, &e) && list_length(x) == 2 &&
		   byte_array_place(c, y, i, &bp)) {
		mem_f = x;
		arr_f = y;
	} else
		return ABSENT;
	(void)arr_f;
	read8 = CAR(mem_f);
	if (!SYM_HOME(read8))
		return ABSENT;
	read64 = pkg_find_symbol(SYM_HOME(read8), "HOST-MEM-READ64", 15, &st);
	if (!st || read64 == ABSENT || host_entry(read64) == ABSENT)
		return ABSENT;
	{
		L done = make_symbol("DONE"), nn = make_symbol("N"), aa = make_symbol("A"), bb = make_symbol("B");
		L ee = make_symbol("E"), ww = make_symbol("W"), tt = make_symbol("T"), kk = make_symbol("K");
		L jj = make_symbol("J"), rem = make_symbol("REM"), oo = make_symbol("O"), oo2 = make_symbol("O");
		L b_init = bp.wrapped ? list3(cl_sym("LOGAND"), bp.base, bp.mask_f) : bp.base;
		L guard = list3(cl_sym("AND"), list3(cl_sym(">="), nn, mk_int64(8)),
				range_guard(nn, bb, bp.size, bp.wrapped));
		L exit_w = list3(cl_sym("RETURN-FROM"), exit_blk == NIL ? done : exit_blk, copy_tree_loc(mis));
		L exit_t = list3(cl_sym("RETURN-FROM"), exit_blk == NIL ? done : exit_blk, copy_tree_loc(mis));
		L w_off = list3(cl_sym("ASH"), kk, mk_int64(3));
		L w_arr = copy_loc(list3(cl_sym("%BE-WORD64"), aa, list3(cl_sym("+"), bb, oo)), form);
		L w_mem = list2(read64, list3(cl_sym("LDB"), list3(cl_sym("BYTE"), mk_int64(32), mk_int64(0)),
					      list3(cl_sym("+"), ee, oo)));
		L w_loop = copy_loc(list3(cl_sym("DOTIMES"), list2(kk, ww),
					  list3(cl_sym("LET"), list1(list2(oo, w_off)),
						list3(cl_sym("UNLESS"), list3(cl_sym("="), w_arr, w_mem), exit_w))),
				    form);
		L t_arr = list3(cl_sym("AREF"), aa, list3(cl_sym("+"), bb, oo2));
		L t_mem = list2(read8, list3(cl_sym("LDB"), list3(cl_sym("BYTE"), mk_int64(32), mk_int64(0)),
					     list3(cl_sym("+"), ee, oo2)));
		L t_loop = copy_loc(list3(cl_sym("DOTIMES"), list2(jj, tt),
					  list3(cl_sym("LET"), list1(list2(oo2, list3(cl_sym("+"), rem, jj))),
						list3(cl_sym("UNLESS"), list3(cl_sym("="), t_arr, t_mem), exit_t))),
				    form);
		L tail = list3(cl_sym("WHEN"), list3(cl_sym(">"), tt, mk_int64(0)),
			       list3(cl_sym("LET"), list1(list2(rem, list3(cl_sym("ASH"), ww, mk_int64(3)))), t_loop));
		L fast = list3(cl_sym("LET"),
			       list2(list2(ww, list3(cl_sym("ASH"), nn, mk_int64(-3))),
				     list2(tt, list3(cl_sym("LOGAND"), nn, mk_int64(7)))),
			       list4(cl_sym("PROGN"), w_loop, tail, copy_tree_loc(res)));
		L fb_spec = list_length(spec) == 3 ? list3(i, nn, copy_tree_loc(res)) : list2(i, nn);
		L fallback = copy_loc(list3(cl_sym("DOTIMES"), fb_spec, copy_tree_loc(CAR(body))), form);
		L binds = list4(list2(nn, n), list2(aa, bp.arr), list2(bb, b_init), list2(ee, e));
		memo_put(w_loop, 5, T);
		memo_put(w_loop, 24, T);
		memo_put(t_loop, 5, T);
		memo_put(t_loop, 24, T);
		memo_put(fallback, 5, T);
		memo_put(fallback, 24, T);
		r = copy_loc(list3(cl_sym("BLOCK"), done,
				   list3(cl_sym("LET*"), binds, list4(cl_sym("IF"), guard, fast, fallback))),
			     form);
		memo_put(form, 26, r);
		return r;
	}
}

/* ---- loop unswitching: hoist a loop-invariant pure trap-free branch out of DOTIMES ------------------
 *
 * When a counted loop body within LU_MAX_BODY_CONSES contains a branch (IF/WHEN/UNLESS) whose condition
 * is pure, trap-free, non-constant, and reads only lexical variables, globals or struct slots provably
 * unmodified by the loop body (and every callee for globals/slots), rewrite to:
 *   (let ((#:n count))
 *     (if (> #:n 0)
 *         (if cond (dotimes (i #:n [res]) body_true) (dotimes (i #:n [res]) body_false))
 *         [nil or (dotimes (i 0 res))]))
 * Each specialised loop is marked (tag 24) so unswitching never blows up code size exponentially. */

enum { LU_MAX_BODY_CONSES = 256 };

typedef struct {
	L vars;
	L slot_roots;
	L slot_idxs;
	int has_global;
	int has_slot;
} lu_reads;

static int lu_has_slot(const lu_reads *rd, L root, int idx)
{
	L r = rd->slot_roots, id = rd->slot_idxs;
	for (; CONSP(r) && CONSP(id); r = CDR(r), id = CDR(id))
		if (CAR(r) == root && (int)iv_to_i64(INT_IV(CAR(id))) == idx)
			return 1;
	return 0;
}

static void lu_add_slot(lu_reads *rd, L root, int idx)
{
	if (!lu_has_slot(rd, root, idx)) {
		rd->slot_roots = cons(root, rd->slot_roots);
		rd->slot_idxs = cons(mk_int64(idx), rd->slot_idxs);
		rd->has_slot = 1;
	}
}

/* whether EXPR is already a compile-time constant (partial evaluation folds it without duplicating) */
static int lu_is_static_const(fctx *c, L form, L fenv, L local_vars, int depth)
{
	iv k;
	if (depth > 32)
		return 0;
	if (form == NIL || form == T || INTP(form) || KIND(form) == K_FLT || is_keyword(form))
		return 1;
	if (SYMBOLP(form)) {
		if (vf_memq(form, local_vars))
			return 0;
		return const_int(c, form, &k) || const_kw(c, form, &k);
	}
	if (!CONSP(form) || !SYMBOLP(CAR(form)))
		return 0;
	if (CAR(form) == S_QUOTE)
		return 1;
	if (const_int(c, form, &k) || const_kw(c, form, &k))
		return 1;
	{
		L op = CAR(form), a = CDR(form), m;
		if (!(SYM_FLAGS(op) & SF_SPECOP)) {
			m = mexpand1(form, fenv);
			if (m != form)
				return lu_is_static_const(c, m, fenv, local_vars, depth + 1);
		}
		if (sym_is(op, NV(LET)) || sym_is(op, NV(LET_star)))
			return 0;
		for (; CONSP(a); a = CDR(a))
			if (!lu_is_static_const(c, CAR(a), fenv, local_vars, depth + 1))
				return 0;
		return 1;
	}
}

/* whether COND is pure, trap-free, reads no variable in SHADOWED, and records all free reads in RD */
static int lu_cond_ok(fctx *c, L form, L fenv, L shadowed, L local_vars, lu_reads *rd, int depth)
{
	L op, a, m;
	nview nv;
	if (depth > 64)
		return 0;
	if (form == NIL || form == T || INTP(form) || KIND(form) == K_FLT || is_keyword(form))
		return 1;
	if (SYMBOLP(form)) {
		if (vf_memq(form, local_vars))
			return 1;
		if (vf_memq(form, shadowed))
			return 0;
		if (SYM_FLAGS(form) & SF_CONST)
			return 1;
		if (find_var(c, form)) {
			if (!vf_memq(form, rd->vars))
				rd->vars = cons(form, rd->vars);
			return 1;
		}
		if ((SYM_FLAGS(form) & SF_SPECIAL) && (SYM_FLAGS(form) & SF_BOUND)) {
			if (!vf_memq(form, rd->vars))
				rd->vars = cons(form, rd->vars);
			rd->has_global = 1;
			return 1;
		}
		return 0;
	}
	if (!CONSP(form) || !SYMBOLP(CAR(form)))
		return 0;
	op = CAR(form);
	a = CDR(form);
	nv = SYM_NV(op);
	if (op == S_QUOTE)
		return 1;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(IF)) && (list_length(a) == 2 || list_length(a) == 3)) {
			for (; CONSP(a); a = CDR(a))
				if (!lu_cond_ok(c, CAR(a), fenv, shadowed, local_vars, rd, depth + 1))
					return 0;
			return 1;
		}
		if (NV_EQ(nv, NV(PROGN))) {
			for (; CONSP(a); a = CDR(a))
				if (!lu_cond_ok(c, CAR(a), fenv, shadowed, local_vars, rd, depth + 1))
					return 0;
			return 1;
		}
		if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			L b, lv = local_vars, body;
			for (b = car(a); CONSP(b); b = CDR(b)) {
				L x = CAR(b), sym = CONSP(x) ? CAR(x) : x;
				if (!SYMBOLP(sym))
					return 0;
				if (CONSP(x) &&
				    !lu_cond_ok(c, car(CDR(x)), fenv, shadowed, NV_EQ(nv, NV(LET_star)) ? lv : local_vars, rd,
						depth + 1))
					return 0;
				lv = cons(sym, lv);
			}
			for (body = parse_body(cdr(a), NULL, NULL); CONSP(body); body = CDR(body))
				if (!lu_cond_ok(c, CAR(body), fenv, shadowed, lv, rd, depth + 1))
					return 0;
			return 1;
		}
		if (NV_EQ(nv, NV(MACROLET))) {
			L nf = fenv_add_macrolet(car(a), fenv), body;
			for (body = parse_body(cdr(a), NULL, NULL); CONSP(body); body = CDR(body))
				if (!lu_cond_ok(c, CAR(body), nf, shadowed, local_vars, rd, depth + 1))
					return 0;
			return 1;
		}
		return 0;
	}
	if (NV_EQ(nv, NV(LOGBITP)) && list_length(a) == 2) {
		int bit;
		if (!const_small(c, car(a), &bit) || bit < 0)
			return 0;
		return lu_cond_ok(c, car(CDR(a)), fenv, shadowed, local_vars, rd, depth + 1);
	}
	if (NV_EQ(nv, NV(LDB)) && list_length(a) == 2) {
		L bs = car(a);
		int s, p;
		if (!CONSP(bs) || !sym_is(CAR(bs), NV(BYTE)) || list_length(bs) != 3 ||
		    !const_small(c, car(CDR(bs)), &s) || !const_small(c, car(CDR(CDR(bs))), &p) || s < 0 || s > 64 ||
		    p < 0)
			return 0;
		return lu_cond_ok(c, car(CDR(a)), fenv, shadowed, local_vars, rd, depth + 1);
	}
	if (NV_EQ(nv, NV(pct_STRUCT_REF)) && list_length(a) == 3) {
		L obj = car(a), qtype = car(CDR(a)), idxf = car(CDR(CDR(a)));
		int idx;
		if (!CONSP(qtype) || CAR(qtype) != S_QUOTE || !SYMBOLP(car(CDR(qtype))) || !INTP(idxf))
			return 0;
		idx = (int)iv_to_i64(INT_IV(idxf));
		if (idx < 0 || !lu_cond_ok(c, obj, fenv, shadowed, local_vars, rd, depth + 1))
			return 0;
		lu_add_slot(rd, struct_slot_root(car(CDR(qtype)), idx), idx);
		return 1;
	}
	/* pure trap-free comparisons and bitwise ops */
	if (NV_EQ(nv, NV(eq)) || NV_EQ(nv, NV(slash_eq)) || NV_EQ(nv, NV(lt)) || NV_EQ(nv, NV(lt_eq)) ||
	    NV_EQ(nv, NV(gt)) || NV_EQ(nv, NV(gt_eq)) || NV_EQ(nv, NV(EQ)) || NV_EQ(nv, NV(EQL)) ||
	    NV_EQ(nv, NV(NOT)) || NV_EQ(nv, NV(NULL)) || NV_EQ(nv, NV(ZEROP)) || NV_EQ(nv, NV(PLUSP)) ||
	    NV_EQ(nv, NV(MINUSP)) || NV_EQ(nv, NV(EVENP)) || NV_EQ(nv, NV(ODDP)) || NV_EQ(nv, NV(LOGAND)) ||
	    NV_EQ(nv, NV(LOGIOR)) || NV_EQ(nv, NV(LOGXOR)) || NV_EQ(nv, NV(LOGNOT)) || NV_EQ(nv, NV(LOGTEST)) ||
	    NV_EQ(nv, NV(LOGCOUNT)) || NV_EQ(nv, NV(INTEGER_LENGTH))) {
		for (; CONSP(a); a = CDR(a))
			if (!lu_cond_ok(c, CAR(a), fenv, shadowed, local_vars, rd, depth + 1))
				return 0;
		return 1;
	}
	/* macros such as AND, OR */
	m = mexpand1(form, fenv);
	if (m != form)
		return lu_cond_ok(c, m, fenv, shadowed, local_vars, rd, depth + 1);
	/* defstruct slot accessor */
	{
		L root;
		int idx;
		if (list_length(a) == 1 && struct_accessor_info(op, &root, &idx)) {
			if (!lu_cond_ok(c, car(a), fenv, shadowed, local_vars, rd, depth + 1))
				return 0;
			lu_add_slot(rd, root, idx);
			return 1;
		}
	}
	return 0;
}

static int lu_host_safe_for_state(L op)
{
	const char *n = SYM_NAME(op);
	if (vf_memq(op, core_value("*CTIL-STORELESS-HOSTS*")))
		return 1;
	return !strncmp(n, "HOST-MEM-READ", 13) || !strncmp(n, "HOST-MEM-WRITE", 14) ||
	       !strncmp(n, "HOST-WMEM-READ", 14) || !strncmp(n, "HOST-WMEM-WRITE", 15);
}

static int lu_body_safe(L form, L fenv, L bound, const lu_reads *rd, L visited, int depth);

static int lu_body_safe_list(L forms, L fenv, L bound, const lu_reads *rd, L visited, int depth)
{
	for (; CONSP(forms); forms = CDR(forms))
		if (!lu_body_safe(CAR(forms), fenv, bound, rd, visited, depth))
			return 0;
	return 1;
}

/* prove FORM does not assign any var in rd->vars nor mutate any struct slot in rd */
static int lu_body_safe(L form, L fenv, L bound, const lu_reads *rd, L visited, int depth)
{
	L op, a, m;
	nview nv;
	if (!CONSP(form))
		return 1;
	if (depth > 1500)
		return 0;
	op = CAR(form);
	a = CDR(form);
	if (!SYMBOLP(op))
		return 0;
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_FUNCTION || op == S_DECLARE || NV_EQ(nv, NV(GO)))
		return 1;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(SETQ))) {
			for (; CONSP(a) && CONSP(CDR(a)); a = CDR(CDR(a))) {
				if (!vf_memq(CAR(a), bound) && vf_memq(CAR(a), rd->vars))
					return 0;
				if (!lu_body_safe(CAR(CDR(a)), fenv, bound, rd, visited, depth + 1))
					return 0;
			}
			return 1;
		}
		if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			L b, nb = bound;
			for (b = car(a); CONSP(b); b = CDR(b)) {
				L x = CAR(b);
				if (CONSP(x) &&
				    !lu_body_safe(car(CDR(x)), fenv, NV_EQ(nv, NV(LET_star)) ? nb : bound, rd, visited,
						  depth + 1))
					return 0;
				nb = cons(CONSP(x) ? CAR(x) : x, nb);
			}
			return lu_body_safe_list(cdr(a), fenv, nb, rd, visited, depth + 1);
		}
		if (NV_EQ(nv, NV(MULTIPLE_VALUE_BIND)))
			return lu_body_safe(car(CDR(a)), fenv, bound, rd, visited, depth + 1) &&
			       lu_body_safe_list(CDR(CDR(a)), fenv, vf_bind_ll(car(a), bound), rd, visited, depth + 1);
		if (NV_EQ(nv, NV(MACROLET)))
			return lu_body_safe_list(cdr(a), fenv_add_macrolet(car(a), fenv), bound, rd, visited, depth + 1);
		if (NV_EQ(nv, NV(BLOCK)) || NV_EQ(nv, NV(RETURN_FROM)) || NV_EQ(nv, NV(THE)) ||
		    NV_EQ(nv, NV(EVAL_WHEN)))
			return lu_body_safe_list(cdr(a), fenv, bound, rd, visited, depth + 1);
		if (NV_EQ(nv, NV(IF)) || NV_EQ(nv, NV(PROGN)) || NV_EQ(nv, NV(LOCALLY)) || NV_EQ(nv, NV(TAGBODY)) ||
		    NV_EQ(nv, NV(MULTIPLE_VALUE_PROG1)) || NV_EQ(nv, NV(VALUES)))
			return lu_body_safe_list(a, fenv, bound, rd, visited, depth + 1);
		return 0;
	}
	m = mexpand1(form, fenv);
	if (m != form)
		return lu_body_safe(m, fenv, bound, rd, visited, depth + 1);
	if (NV_EQ(nv, NV(pct_STRUCT_SET))) {
		if (!lu_body_safe_list(a, fenv, bound, rd, visited, depth + 1))
			return 0;
		if (rd->has_slot) {
			L qtype = car(CDR(a)), idxf = car(CDR(CDR(a)));
			int idx;
			if (!CONSP(qtype) || CAR(qtype) != S_QUOTE || !SYMBOLP(car(CDR(qtype))) || !INTP(idxf))
				return 0;
			idx = (int)iv_to_i64(INT_IV(idxf));
			if (lu_has_slot(rd, struct_slot_root(car(CDR(qtype)), idx), idx))
				return 0;
		}
		return 1;
	}
	if (NV_EQ(nv, NV(FUNCALL))) {
		L f = car(a), name = ABSENT;
		if (CONSP(f) && (CAR(f) == S_FUNCTION || CAR(f) == S_QUOTE))
			name = fn_name_sym(car(CDR(f)));
		if (name == ABSENT)
			return 0;
		if (NV_EQ(SYM_NV(name), NV(setf_AREF)) || NV_EQ(SYM_NV(name), NV(setf_SVREF)) ||
		    NV_EQ(SYM_NV(name), NV(setf_ELT)))
			return lu_body_safe_list(CDR(a), fenv, bound, rd, visited, depth + 1);
		op = name;
		nv = SYM_NV(op);
		a = CDR(a);
	}
	if (!lu_body_safe_list(a, fenv, bound, rd, visited, depth + 1))
		return 0;
	if (!rd->has_global && !rd->has_slot)
		return 1; /* lexical locals cannot be mutated by any host or callee function */
	if (host_entry(op) != ABSENT)
		return lu_host_safe_for_state(op);
	if (!(SYM_FLAGS(op) & SF_FBOUND))
		return 0;
	if (KIND(SYM_FN(op)) == K_PRIM) {
		const char *pn = PRIM_NAME(SYM_FN(op));
		if (!strcmp(pn, "SET") || !strcmp(pn, "FUNCALL") || !strcmp(pn, "APPLY") || !strcmp(pn, "EVAL"))
			return 0;
		return 1;
	}
	if (KIND(SYM_FN(op)) == K_FN) {
		if (vf_memq(op, visited))
			return 1;
		return lu_body_safe_list(parse_body(FN_BODY(SYM_FN(op)), NULL, NULL), FN_FENV(SYM_FN(op)),
					 vf_bind_ll(FN_PARAMS(SYM_FN(op)), NIL), rd, cons(op, visited), depth + 1);
	}
	return 0;
}

/* reject raw tagbody labels or GO inside a loop body before unswitching */
static int lu_has_tagbody(L forms)
{
	for (; CONSP(forms); forms = CDR(forms)) {
		L f = CAR(forms);
		if (!CONSP(f))
			return 1; /* raw tagbody label */
		if (SYMBOLP(CAR(f)) && (sym_is(CAR(f), NV(TAGBODY)) || sym_is(CAR(f), NV(GO))))
			return 1;
	}
	return 0;
}

static L lu_find_branch(fctx *c, L form, L fenv, L shadowed, L full_body, L *cond_out)
{
	L op, a, cand = ABSENT;
	nview nv;
	if (!CONSP(form) || !SYMBOLP(CAR(form)))
		return ABSENT;
	op = CAR(form);
	a = CDR(form);
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_FUNCTION || op == S_DECLARE || NV_EQ(nv, NV(DOTIMES)) ||
	    NV_EQ(nv, NV(TAGBODY)) || NV_EQ(nv, NV(FLET)) || NV_EQ(nv, NV(LABELS)) || NV_EQ(nv, NV(MACROLET)))
		return ABSENT;
	if ((NV_EQ(nv, NV(IF)) && (list_length(a) == 2 || list_length(a) == 3)) ||
	    ((NV_EQ(nv, NV(WHEN)) || NV_EQ(nv, NV(UNLESS))) && CONSP(a))) {
		L cond = CAR(a);
		lu_reads rd;
		rd.vars = NIL;
		rd.slot_roots = NIL;
		rd.slot_idxs = NIL;
		rd.has_global = 0;
		rd.has_slot = 0;
		if (!lu_is_static_const(c, cond, fenv, NIL, 0) &&
		    lu_cond_ok(c, cond, fenv, shadowed, NIL, &rd, 0) &&
		    lu_body_safe_list(full_body, fenv, NIL, &rd, NIL, 0)) {
			*cond_out = cond;
			return form;
		}
		/* search inside branches of a variant IF/WHEN/UNLESS */
		for (a = CDR(a); CONSP(a); a = CDR(a))
			if ((cand = lu_find_branch(c, CAR(a), fenv, shadowed, full_body, cond_out)) != ABSENT)
				return cand;
		return ABSENT;
	}
	if (NV_EQ(nv, NV(PROGN))) {
		for (; CONSP(a); a = CDR(a))
			if ((cand = lu_find_branch(c, CAR(a), fenv, shadowed, full_body, cond_out)) != ABSENT)
				return cand;
		return ABSENT;
	}
	if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
		L b, ns = shadowed, lb;
		for (b = car(a); CONSP(b); b = CDR(b)) {
			L x = CAR(b), sym = CONSP(x) ? CAR(x) : x;
			if (SYMBOLP(sym))
				ns = cons(sym, ns);
		}
		for (lb = parse_body(cdr(a), NULL, NULL); CONSP(lb); lb = CDR(lb))
			if ((cand = lu_find_branch(c, CAR(lb), fenv, ns, full_body, cond_out)) != ABSENT)
				return cand;
		return ABSENT;
	}
	return ABSENT;
}

static L lu_branch_rep(L br, int take_true)
{
	L op = CAR(br), a = CDR(br);
	if (sym_is(op, NV(IF))) {
		if (take_true)
			return copy_tree_loc(car(CDR(a)));
		return list_length(a) == 3 ? copy_tree_loc(car(CDR(CDR(a)))) : NIL;
	}
	if (sym_is(op, NV(WHEN))) {
		L body = CDR(a);
		if (!take_true || body == NIL)
			return NIL;
		return CDR(body) == NIL ? copy_tree_loc(CAR(body))
					: copy_loc(cons(cl_sym("PROGN"), copy_tree_loc(body)), br);
	}
	/* UNLESS */
	{
		L body = CDR(a);
		if (take_true || body == NIL)
			return NIL;
		return CDR(body) == NIL ? copy_tree_loc(CAR(body))
					: copy_loc(cons(cl_sym("PROGN"), copy_tree_loc(body)), br);
	}
}

/* deep-copy X preserving file/line, replacing the exact cons cell TARGET with REP */
static L lu_subst_target(L x, L target, L rep)
{
	if (x == target)
		return rep;
	if (!CONSP(x))
		return x;
	return copy_loc(cons(lu_subst_target(CAR(x), target, rep), lu_subst_target(CDR(x), target, rep)), x);
}

static int lu_body_all_nil(L forms)
{
	for (; CONSP(forms); forms = CDR(forms))
		if (CAR(forms) != NIL)
			return 0;
	return 1;
}

static L loop_unswitch_rewrite(fctx *c, L form)
{
	L spec, decls = NIL, forms, i, n, res = NIL, br = ABSENT, cond = ABSENT, f, r;
	int has_res;
	iv nc;
	if (memo_get(form, 5) != ABSENT || memo_get(form, 24) != ABSENT)
		return ABSENT;
	if ((r = memo_get(form, 23)) != ABSENT)
		return r;
	spec = car(CDR(form));
	if (!CONSP(spec) || (list_length(spec) != 2 && list_length(spec) != 3) || !SYMBOLP(CAR(spec)))
		return ABSENT;
	i = CAR(spec);
	n = car(CDR(spec));
	has_res = list_length(spec) == 3;
	if (has_res)
		res = car(CDR(CDR(spec)));
	if (tree_has(n, i))
		return ABSENT;
	/* skip loops statically known to run at most once */
	if (const_int(c, n, &nc) && (!iv_fits_u64(nc) || iv_negp(nc) || iv_lo(nc) <= 1))
		return ABSENT;
	forms = parse_body(CDR(CDR(form)), &decls, NULL);
	if (!CONSP(forms) || vf_size(forms) > LU_MAX_BODY_CONSES || lu_has_tagbody(forms))
		return ABSENT;
	for (f = forms; CONSP(f); f = CDR(f))
		if ((br = lu_find_branch(c, CAR(f), c->fenv, list1(i), forms, &cond)) != ABSENT)
			break;
	if (br == ABSENT)
		return ABSENT;
	{
		L nn = make_symbol("N");
		L bt = lu_subst_target(forms, br, lu_branch_rep(br, 1));
		L bf = lu_subst_target(forms, br, lu_branch_rep(br, 0));
		L lt_spec = has_res ? list3(i, nn, copy_tree_loc(res)) : list2(i, nn);
		L lf_spec = has_res ? list3(i, nn, copy_tree_loc(res)) : list2(i, nn);
		L loop_t, loop_f, zero_branch;
		if (!has_res && lu_body_all_nil(bt))
			loop_t = NIL;
		else {
			loop_t = copy_loc(cons(cl_sym("DOTIMES"),
					       cons(lt_spec, append2(copy_tree_loc(decls), bt))),
					  form);
			memo_put(loop_t, 24, T);
		}
		if (!has_res && lu_body_all_nil(bf))
			loop_f = NIL;
		else {
			loop_f = copy_loc(cons(cl_sym("DOTIMES"),
					       cons(lf_spec, append2(copy_tree_loc(decls), bf))),
					  form);
			memo_put(loop_f, 24, T);
		}
		if (has_res) {
			zero_branch = copy_loc(cons(cl_sym("DOTIMES"),
						    cons(list3(i, mk_int64(0), copy_tree_loc(res)),
							 copy_tree_loc(decls))),
					       form);
			memo_put(zero_branch, 5, T);
			memo_put(zero_branch, 24, T);
		} else {
			zero_branch = NIL;
		}
		r = copy_loc(list3(cl_sym("LET"), list1(list2(nn, n)),
				   list4(cl_sym("IF"), list3(cl_sym(">"), nn, mk_int64(0)),
					 list4(cl_sym("IF"), copy_tree_loc(cond), loop_t, loop_f), zero_branch)),
			     form);
		memo_put(form, 23, r);
		return r;
	}
}

/* ---- weak sections (src/core/lock.lisp) --------------------------------------------
 *
 * (weak-section (LOCK) form else) runs FORM without LOCK where the build
 * weakens it, so everything FORM reaches is walked first: outside a
 * (strongly ...) it may call only the host
 * functions CORE::*CTIL-LOCK-FREE-HOSTS* lists and refer only to the globals
 * CORE::*CTIL-WEAK-GLOBALS* declares, never assigning a :frozen one. The walk
 * takes every branch (a test that is constant for one caller is not folded),
 * and a function is walked once, by the first chain of calls that reaches it. */

typedef struct wchain {
	L fn;
	struct wchain *up;
} wchain;

static L weak_seen = ABSENT; /* the functions walked: a hash table */

static L core_value(const char *name)
{
	L s = sym_in("CORE", name);
	return s != ABSENT && (SYM_FLAGS(s) & SF_BOUND) ? SYM_VALUE(s) : NIL;
}

static char *weak_chain(wchain *ch)
{
	sbuf b = {0, 0, 0};
	wchain *stack[64];
	int n = 0;
	for (; ch && n < 64; ch = ch->up)
		stack[n++] = ch;
	while (n--)
		sb_printf(&b, "%s%s", SYM_NAME(stack[n]->fn), n ? " -> " : "");
	return sb_take(&b);
}

static const char *weak_lock_role(L lock, L host)
{
	L l, p;
	for (l = core_value("*CTIL-LOCKS*"); CONSP(l); l = CDR(l)) {
		if (!NV_EQ(SYM_NV(car(CAR(l))), SYM_NV(lock)))
			continue;
		for (p = CDR(CAR(l)); CONSP(p) && CONSP(CDR(p)); p = CDR(CDR(p))) {
			L v = CAR(CDR(p)), w;
			if (v == host)
				return kw_is(CAR(p), NV(k_TAKE)) ? "takes the lock" : "lets the lock go";
			for (w = v; CONSP(w); w = CDR(w))
				if (CAR(w) == host)
					return "waits on the lock";
		}
	}
	return NULL;
}

static void weak_global(L lock, L sym, L form, wchain *ch, int assigned)
{
	L g;
	for (g = core_value("*CTIL-WEAK-GLOBALS*"); CONSP(g); g = CDR(g))
		if (car(CAR(g)) == sym) {
			if (assigned && kw_is(cdr(CAR(g)), NV(k_FROZEN)))
				ctil_error(form, "a section that runs without the lock %s assigns the global %s, declared "
						 ":frozen (through %s): only inside STRONGLY",
					   SYM_NAME(lock), SYM_NAME(sym), weak_chain(ch));
			return;
		}
	ctil_error(form, "a section that runs without the lock %s %s the global %s, which no WEAK-GLOBALS "
			 "declares (through %s): only inside STRONGLY",
		   SYM_NAME(lock), assigned ? "assigns" : "refers to", SYM_NAME(sym), weak_chain(ch));
}

static int weak_is_global(L x) { return SYMBOLP(x) && (SYM_FLAGS(x) & SF_SPECIAL) && !(SYM_FLAGS(x) & SF_CONST); }

static void weak_walk(L lock, L form, L fenv, wchain *ch, int depth);

static void weak_walk_list(L lock, L forms, L fenv, wchain *ch, int depth)
{
	for (; CONSP(forms); forms = CDR(forms))
		weak_walk(lock, CAR(forms), fenv, ch, depth);
}

static void weak_walk_fn(L lock, L fsym, wchain *ch, int depth)
{
	L fn = SYM_FN(fsym), save_pkg = code_pkg;
	wchain here;
	int found;
	if (weak_seen == ABSENT) {
		weak_seen = mk_hash(0);
		gc_root(&weak_seen);
	}
	hash_get(weak_seen, fsym, &found);
	if (found)
		return;
	hash_put(weak_seen, fsym, lock);
	here.fn = fsym;
	here.up = ch;
	code_pkg = FN_PKG(fn);
	weak_walk_list(lock, parse_body(FN_BODY(fn), NULL, NULL), FN_FENV(fn), &here, depth + 1);
	code_pkg = save_pkg;
}

static void weak_walk(L lock, L form, L fenv, wchain *ch, int depth)
{
	L op, a, m;
	nview nv = NV_NONE;
	if (depth > 4000)
		ctil_error(form, "a section that runs without the lock %s is too deep to check (through %s)",
			   SYM_NAME(lock), weak_chain(ch));
	if (weak_is_global(form)) {
		weak_global(lock, form, form, ch, 0);
		return;
	}
	if (!CONSP(form))
		return;
	op = CAR(form);
	a = CDR(form);
	if (!SYMBOLP(op)) {
		weak_walk_list(lock, form, fenv, ch, depth + 1);
		return;
	}
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_FUNCTION || op == S_DECLARE || NV_EQ(nv, NV(GO)) || NV_EQ(nv, NV(pct_SLOT_OFFSET)) ||
	    NV_EQ(nv, NV(pct_ENTRY_ADDRESS)) || NV_EQ(nv, NV(LOAD_TIME_VALUE)) || core_sym(op, NV(STRONGLY)))
		return;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			L b;
			for (b = car(a); CONSP(b); b = CDR(b))
				if (CONSP(CAR(b)))
					weak_walk(lock, car(CDR(CAR(b))), fenv, ch, depth + 1);
			weak_walk_list(lock, cdr(a), fenv, ch, depth + 1);
		} else if (NV_EQ(nv, NV(SETQ))) {
			for (; CONSP(a); a = cdr(CDR(a))) {
				if (weak_is_global(CAR(a)))
					weak_global(lock, CAR(a), form, ch, 1);
				weak_walk(lock, car(CDR(a)), fenv, ch, depth + 1);
			}
		} else if (NV_EQ(nv, NV(MACROLET)))
			weak_walk_list(lock, cdr(a), fenv_add_macrolet(car(a), fenv), ch, depth + 1);
		else if (NV_EQ(nv, NV(BLOCK)) || NV_EQ(nv, NV(RETURN_FROM)) || NV_EQ(nv, NV(THE)) ||
			 NV_EQ(nv, NV(EVAL_WHEN)) || NV_EQ(nv, NV(MULTIPLE_VALUE_BIND)))
			weak_walk_list(lock, cdr(a), fenv, ch, depth + 1);
		else if (NV_EQ(nv, NV(TAGBODY))) {
			for (; CONSP(a); a = CDR(a))
				if (CONSP(CAR(a)))
					weak_walk(lock, CAR(a), fenv, ch, depth + 1);
		} else
			weak_walk_list(lock, a, fenv, ch, depth + 1);
		return;
	}
	m = mexpand(form, fenv);
	if (m != form) {
		weak_walk(lock, m, fenv, ch, depth + 1);
		return;
	}
	if (NV_EQ(nv, NV(FUNCALL)) && CONSP(a) && CONSP(CAR(a)) && CAR(CAR(a)) == S_FUNCTION &&
	    SYMBOLP(car(CDR(CAR(a))))) {
		op = car(CDR(CAR(a)));
		a = CDR(a);
	}
	if (host_entry(op) != ABSENT) {
		L f;
		const char *role = weak_lock_role(lock, op);
		if (role)
			ctil_error(form, "a section that runs without the lock %s %s, by %s (through %s)", SYM_NAME(lock),
				   role, SYM_NAME(op), weak_chain(ch));
		for (f = core_value("*CTIL-LOCK-FREE-HOSTS*"); CONSP(f); f = CDR(f))
			if (CAR(f) == op)
				break;
		if (!CONSP(f))
			ctil_error(form, "a section that runs without the lock %s calls the host function %s, which no "
					 "LOCK-FREE-HOSTS lists (through %s): only inside STRONGLY",
				   SYM_NAME(lock), SYM_NAME(op), weak_chain(ch));
	} else if ((SYM_FLAGS(op) & SF_FBOUND) && KIND(SYM_FN(op)) == K_FN)
		weak_walk_fn(lock, op, ch, depth);
	weak_walk_list(lock, a, fenv, ch, depth + 1);
}

/* (weak-section (LOCK) form else): the macro gives FORM where the build
 * weakens LOCK and ELSE elsewhere; here FORM is checked before it is lowered */
static cv lw_weak_section(fctx *c, L form, int want)
{
	L lock = car(car(CDR(form))), body = car(CDR(CDR(form)));
	L weakened = sym_in("CORE", "LOCK-WEAKENED-P");
	if (weakened == ABSENT ||
	    eval(list3(weakened, list2(S_QUOTE, lock), list2(S_QUOTE, form)), NIL, NIL) == NIL)
		return lw_tail(c, car(CDR(CDR(CDR(form)))), want);
	if (memo_get(form, 7) == ABSENT) {
		wchain here;
		here.fn = c->sp->sym;
		here.up = NULL;
		weak_walk(lock, body, c->fenv, &here, 0);
		memo_put(form, 7, T);
	}
	return lw_tail(c, body, want);
}

/* ---- independent loops: workers and lanes (docs/ctil.md, "Independent loops") ---------------------------
 *
 * (dotimes (i n) (declare (independent)) body): the description says that no iteration reads what another
 * writes, and that the body leaves only by its end. The plans that map such a loop onto the host:
 *
 *   serial   the ordinary loop
 *   lanes    a leaf body (no loop, no call of a Lisp function or a host function: arithmetic, arrays,
 *            slots) is one C loop that the C compiler is told to vectorise without a dependence check
 *            (CTIL_LANES, ctilrt.h: clang's vectorize(assume_safety), GCC's ivdep): the host's vector width
 *            from the build's -march (AVX2: 8 lanes of 32 bits, SSE2: 4, NEON: 4)
 *   workers  the body becomes a C function of (context, i), the context a struct of the outer variables it
 *            reads, by value; the resolute's workers run the iterations (CTIL_PAR_FOR: the unix resolute's
 *            pool, ctil's own in an engine, engine.h; without one, a C loop). (par-worker) in the body is
 *            the worker's number, below +par-workers-max+, for the state each worker keeps of its own
 *   split    n < T ? (serial or lanes) : workers, both emitted
 *
 * lower.c decides none of it by cost. It lowers the body as the ordinary loop and counts its facts as it
 * goes (pf_...: the operations by class and depth, the calls with what their callees do), then asks the
 * plan engine (plancore, tools/ctil/src/plancore.lisp, through ctil_engines[]) with them, the leaf, the nesting,
 * the count and the context's bytes. ctil1 has no engine: its plan is the fixed one (a leaf: lanes; the
 * outermost other: workers; else serial), the bootstrap of the engines' own loops.
 *
 * The body may not assign an outer variable (a copy would take the write) or leave the loop: both are
 * refused with the form. ctil --independent serial|workers|lanes|all (default all) limits the plans, to
 * measure each (the speed of a plan against the ordinary loop): a plan it does not allow is serial, a
 * split's half it does not allow is serial. ctil --plan-debug says each loop's facts and plan on stderr. */

enum { PLAN_SERIAL, PLAN_LANES, PLAN_WORKERS, PLAN_SPLIT, PLAN_GPU }; /* plancore's +PLNK-...+ */

static const char *const plan_name[] = {"serial", "lanes", "workers", "split", "gpu"};

/* the entry NAME of the plan engine, or NULL in a ctil built without it (ctil1) */
static const struct ctil_engine_entry *plan_entry(const char *name)
{
	int i, k;
	for (i = 0; ctil_engines[i]; i++)
		if (!strcmp(ctil_engines[i]->name, "PLANCORE"))
			for (k = 0; k < ctil_engines[i]->n; k++)
				if (!strcmp(ctil_engines[i]->entries[k].name, name))
					return &ctil_engines[i]->entries[k];
	return NULL;
}

static uint64_t plan_call(const char *name, const uint64_t *a)
{
	const struct ctil_engine_entry *e = plan_entry(name);
	if (!e)
		ctil_error(ABSENT, "the plan engine has no entry %s", name);
	return e->call(a);
}

static uint32_t gpu_cal_wg_size = 0u;

/* ---- a calibration: this machine's slots as the probes measured them, and kernels as they ran -----------------
 *
 * ctil --gpu-calibrate FILE writes the CPU's probe and each usable slot's (a slot shadowed by a better tier of the
 * same device, with no compute queue, or with no lane price is none); ctil --gpu-cal FILE plans from them instead of
 * probing, so that two runs (ctil's two stages, docs/ctil.md "Engines") plan alike. A per-kernel calibration
 * (tests/isel/gpucal.cmake) appends a "kernel" line for each kernel it ran: on slot INDEX, the kernel of key KEY
 * (ctil_gpu_kernel_key) took LAT_FS for an iteration alone and PER_FS an iteration at its largest count. Lines:
 *   # comment
 *   cpu OP_FS
 *   slot INDEX LAUNCH_FS OP_FS LANE_FS MBPS INT64 WG WARM RUNS VENDOR DEVICE DRIVER DRIVER_VERSION : NAME
 *   kernel INDEX KEY LAT_FS PER_FS ITEMS : NAME
 *   step FS (an effort step's price: core's EFFORT-CHECK, in a reference search) */

#define GPU_CAL_SLOTS CTIL_GPU_SLOTS_MAX
#define GPU_CAL_KERNELS 64
#define GPU_MAX_TARGETS 8

typedef struct {
	uint32_t index, int64_ok, wg;
	char backend[24];
	uint64_t launch_fs, op_fs, lane_fs, mbps;
} gpu_cal_slot;

typedef struct {
	uint32_t index;
	uint64_t key, lat_fs, per_fs;
} gpu_cal_kernel;

static uint64_t gpu_cal_cpu_cycle_fs;
static uint64_t gpu_cal_step_fs; /* an effort step's price (tests/isel/gpucal.cmake's "step" line), 0: none */
static gpu_cal_slot gpu_cal_slots[GPU_CAL_SLOTS];
static uint32_t gpu_cal_nslots;
static gpu_cal_kernel gpu_cal_kernels[GPU_CAL_KERNELS];
static uint32_t gpu_cal_nkernels;

/* the copies' rate of probe P as the dispatch takes it (gpudisp.c): the slower of the device copy and the staging */
static uint64_t gpu_cal_mbps(const struct ctil_gpu_probe *p)
{
	uint64_t mbps = p->copy_mbps;
	if (p->stage_mbps > 0 && (mbps == 0 || p->stage_mbps < mbps))
		mbps = p->stage_mbps;
	return mbps;
}

/* this machine's probes into gpu_cal_*: the CPU's and every usable slot's (the cheapest's workgroup size the
 * kernels' default); the slots' discovery into GS (NS of them) */
static void gpu_cal_probe(struct ctil_gpu_slot *gs, uint32_t *ns, struct ctil_gpu_probe *gp, uint32_t *ngp)
{
	struct ctil_cpu_probe cp;
	uint32_t i, j;
	const struct ctil_gpu_probe *best = NULL;
	ctil_cpu_probe(&cp);
	gpu_cal_cpu_cycle_fs = cp.ok ? (cp.cycle_fs ? cp.cycle_fs : cp.op_fs) : 0;
	gpu_cal_nslots = 0;
	*ns = ctil_gpu_discover(gs, CTIL_GPU_SLOTS_MAX);
	*ngp = ctil_gpu_probe(UINT32_MAX, gp, CTIL_GPU_SLOTS_MAX);
	for (i = 0; i < *ngp; i++) {
		const struct ctil_gpu_slot *sl = NULL;
		gpu_cal_slot *c;
		if (!gp[i].ok || gp[i].op_fs == 0 || gp[i].lane_fs == 0 || gpu_cal_nslots >= GPU_CAL_SLOTS)
			continue;
		for (j = 0; j < *ns; j++)
			if (gs[j].index == gp[i].index) {
				sl = &gs[j];
				break;
			}
		if (sl && (sl->shadowed || sl->compute_queues == 0))
			continue;
		c = &gpu_cal_slots[gpu_cal_nslots++];
		c->index = gp[i].index;
		c->launch_fs = gp[i].launch_fs;
		c->op_fs = gp[i].op_fs;
		c->lane_fs = gp[i].lane_fs;
		c->mbps = gpu_cal_mbps(&gp[i]);
		c->int64_ok = sl ? sl->int64_ok : 1u;
		c->wg = gp[i].wg_size ? gp[i].wg_size : (sl ? (sl->wg_size ? sl->wg_size : sl->subgroup_size) : 0u);
		snprintf(c->backend, sizeof c->backend, "%s", (sl && sl->backend && *sl->backend) ? sl->backend : "vk");
		if (!best || gp[i].cost_fs < best->cost_fs) {
			best = &gp[i];
			gpu_cal_wg_size = c->wg;
		}
	}
}

/* ctil --gpu-calibrate FILE: this machine's probes into FILE -> 0, or 1 when FILE cannot be written */
int ctil_gpu_calibrate(const char *path)
{
	struct ctil_gpu_slot gs[CTIL_GPU_SLOTS_MAX];
	struct ctil_gpu_probe gp[CTIL_GPU_SLOTS_MAX];
	uint32_t ns, ngp, i, j, k;
	FILE *f;
	gpu_cal_probe(gs, &ns, gp, &ngp);
	f = fopen(path, "w");
	if (!f) {
		fprintf(stderr, "ctil: --gpu-calibrate %s: cannot write it\n", path);
		return 1;
	}
	fprintf(f, "# ctil --gpu-calibrate: this machine's GPU slots as tools/btil/src/gpudisp.c's probes measured them\n"
		   "# (femtoseconds, MB/s), for ctil --gpu-cal. Measured as they are: run it on a quiet machine (lock.sh measure).\n"
		   "# slot INDEX LAUNCH_FS OP_FS LANE_FS MBPS INT64 WG WARM RUNS VENDOR DEVICE DRIVER DRIVER_VERSION : NAME\n"
		   "# kernel INDEX KEY LAT_FS PER_FS ITEMS : NAME (tests/isel/gpucal.cmake)\n");
	for (i = 0; i < ns; i++)
		fprintf(f, "# discovered slot %u: %s, vendor 0x%04x device 0x%04x driver %u version %u, tier %u%s%s\n",
			gs[i].index, gs[i].name, gs[i].vendor_id, gs[i].device_id, gs[i].driver_id, gs[i].driver_version,
			gs[i].tier, gs[i].shadowed ? ", shadowed" : "", gs[i].compute_queues ? "" : ", no compute queue");
	fprintf(f, "# cpu CYCLE_FS (femtoseconds per CPU core cycle)\ncpu %llu\n# the kernels' default workgroup size: the slot of least probe cost's\nwg %u\n",
		(unsigned long long)gpu_cal_cpu_cycle_fs, gpu_cal_wg_size);
	for (k = 0; k < gpu_cal_nslots; k++) {
		const gpu_cal_slot *c = &gpu_cal_slots[k];
		const struct ctil_gpu_slot *sl = NULL;
		const struct ctil_gpu_probe *p = NULL;
		for (j = 0; j < ns; j++)
			if (gs[j].index == c->index)
				sl = &gs[j];
		for (j = 0; j < ngp; j++)
			if (gp[j].index == c->index)
				p = &gp[j];
		fprintf(f, "slot %u %llu %llu %llu %llu %u %u %u %u %u %u %u %u : %s [backend=%s]\n", c->index,
			(unsigned long long)c->launch_fs, (unsigned long long)c->op_fs, (unsigned long long)c->lane_fs,
			(unsigned long long)c->mbps, c->int64_ok, c->wg, p ? p->warm_dispatches : 0u, p ? p->launch_runs : 0u,
			sl ? sl->vendor_id : 0u, sl ? sl->device_id : 0u, sl ? sl->driver_id : 0u, sl ? sl->driver_version : 0u,
			sl ? sl->name : "?", c->backend[0] ? c->backend : "vk");
	}
	if (fclose(f) != 0) {
		fprintf(stderr, "ctil: --gpu-calibrate %s: cannot write it\n", path);
		return 1;
	}
	return 0;
}

/* --gpu-cal FILE into gpu_cal_*: a line it cannot read is an error that names it */
static void gpu_cal_read(const char *path)
{
	char line[1024];
	unsigned n = 0;
	FILE *f = fopen(path, "r");
	if (!f)
		ctil_error(ABSENT, "--gpu-cal %s: cannot read it", path);
	gpu_cal_cpu_cycle_fs = 0;
	gpu_cal_step_fs = 0;
	gpu_cal_nslots = gpu_cal_nkernels = 0;
	gpu_cal_wg_size = 0;
	while (fgets(line, sizeof line, f)) {
		unsigned long long a[13];
		unsigned idx;
		n++;
		if (line[0] == '#' || line[0] == '\n')
			continue;
		if (sscanf(line, "cpu %llu", &a[0]) == 1)
			gpu_cal_cpu_cycle_fs = a[0];
		else if (sscanf(line, "slot %u %llu %llu %llu %llu %llu %llu", &idx, &a[0], &a[1], &a[2], &a[3], &a[4],
				&a[5]) == 7) {
			gpu_cal_slot *c;
			if (gpu_cal_nslots >= GPU_CAL_SLOTS)
				ctil_error(ABSENT, "--gpu-cal %s:%u: more than %d slots", path, n, GPU_CAL_SLOTS);
			c = &gpu_cal_slots[gpu_cal_nslots++];
			c->index = idx, c->launch_fs = a[0], c->op_fs = a[1], c->lane_fs = a[2], c->mbps = a[3];
			c->int64_ok = a[4] != 0, c->wg = (uint32_t)a[5];
			{
				const char *bp = strstr(line, "[backend=");
				if (bp) {
					size_t bl = 0;
					bp += 9;
					while (bp[bl] && bp[bl] != ']' && bp[bl] != '\n' && bp[bl] != '\r' &&
					       bl + 1u < sizeof c->backend)
						bl++;
					memcpy(c->backend, bp, bl);
					c->backend[bl] = '\0';
				} else {
					snprintf(c->backend, sizeof c->backend, "%s", "vk");
				}
			}
		} else if (sscanf(line, "wg %llu", &a[0]) == 1)
			gpu_cal_wg_size = (uint32_t)a[0];
		else if (sscanf(line, "step %llu", &a[0]) == 1)
			gpu_cal_step_fs = a[0];
		else if (sscanf(line, "kernel %u %llx %llu %llu", &idx, &a[0], &a[1], &a[2]) == 4) {
			gpu_cal_kernel *kk;
			if (gpu_cal_nkernels >= GPU_CAL_KERNELS)
				ctil_error(ABSENT, "--gpu-cal %s:%u: more than %d kernels", path, n, GPU_CAL_KERNELS);
			kk = &gpu_cal_kernels[gpu_cal_nkernels++];
			kk->index = idx, kk->key = a[0], kk->lat_fs = a[1], kk->per_fs = a[2];
		} else
			ctil_error(ABSENT, "--gpu-cal %s:%u: not a line of a calibration: %s", path, n, line);
	}
	fclose(f);
}

/* --gpu-plan: this run's probes (or --gpu-cal's file) to plancore: the CPU's, then each slot a domain of its table
 * (PLNG-GPU-SLOT), with the measures as they are */
static void plan_calibrate_gpu(void)
{
	struct ctil_gpu_slot gs[CTIL_GPU_SLOTS_MAX];
	struct ctil_gpu_probe gp[CTIL_GPU_SLOTS_MAX];
	uint32_t ns, ngp, k;
	uint64_t a[8];

	if (!plan_entry("PLNG-GPU-CAL") || !plan_entry("PLNG-GPU-SLOT"))
		return;
	if (ctil_opt.gpu_cal)
		gpu_cal_read(ctil_opt.gpu_cal);
	else
		gpu_cal_probe(gs, &ns, gp, &ngp);
	memset(a, 0, sizeof a);
	a[0] = gpu_cal_cpu_cycle_fs > 0;
	a[1] = gpu_cal_cpu_cycle_fs;
	if (!plan_call("PLNG-GPU-CAL", a))
		return;
	for (k = 0; k < gpu_cal_nslots; k++) {
		const gpu_cal_slot *c = &gpu_cal_slots[k];
		memset(a, 0, sizeof a);
		a[0] = c->index, a[1] = c->launch_fs, a[2] = c->op_fs, a[3] = c->lane_fs, a[4] = c->mbps, a[5] = c->int64_ok;
		plan_call("PLNG-GPU-SLOT", a);
	}
}

/* 1 when plancore has a GPU's prices (--gpu-plan, or PLNG-GPU-CAL from Lisp): it may plan +PLNK-GPU+, and the
 * bodies' kernels are worth lowering to price them (kern.inc) */
static int plan_gpu_ok(void)
{
	uint64_t a[8] = {0};
	return plan_entry("PLNG-GPU-OK") && plan_call("PLNG-GPU-OK", a) == 1;
}

/* plancore's +PLNK-FLAG-...+: why a body cannot be a GPU kernel, or that it is one (kern.inc) */
#define PLNK_FLAG_F64       1u
#define PLNK_FLAG_STRUCT    2u
#define PLNK_FLAG_GLOBAL    4u
#define PLNK_FLAG_NO_KERNEL 8u
#define PLNK_FLAG_INDIRECT  16u
#define PLNK_FLAG_INT64     32u
#define PLNK_FLAG_KERNEL    64u

#define GPU_MAX_BUFS 32
#define GPU_MAX_SCALARS 32

/* a buffer of a kernel: an array a global holds (KB_GLOBAL), a slot of the struct a global holds (KB_SLOT, an
 * engine's store), a variable around the loop (KB_LOCAL) */
enum { KB_GLOBAL, KB_SLOT, KB_LOCAL };

typedef struct {
	uint8_t kind;
	L sym;       /* the global, or the variable */
	L sname;     /* KB_SLOT: the struct, and SLOT its slot (else NIL and -1) */
	int slot;
	char *c_expr; /* the host array, as C */
	lt *arr_t;
	lt *elem_t;
	uint8_t elem_bytes;
	uint8_t signed_elem;
	uint8_t is_float;
	uint8_t read;
	uint8_t write;
	uint8_t slice_n; /* 1 when every pass-1 access indexes exact gid (0..n-1): runtime stages min(n, len) */
} gpu_buf_info;

/* a parameter of a kernel: a variable around the loop (KS_CAPT, a field of the workers' context), a global
 * (KS_GLOBAL) or a slot of the struct a global holds (KS_SLOT), at its address */
enum { KS_CAPT, KS_GLOBAL, KS_SLOT };

typedef struct {
	uint8_t kind;
	L sym;
	L sname;
	int slot;
	char *c_field; /* KS_CAPT */
	char *c_addr;  /* KS_GLOBAL, KS_SLOT: a constant expression */
	lt *t;
	uint8_t size_bytes;
	uint8_t signed_val;
	uint8_t is_bool;
	uint8_t is_float;
	uint8_t word_count;
} gpu_scalar_info;

typedef struct {
	gpu_buf_info bufs[GPU_MAX_BUFS];
	int nbufs;
	gpu_scalar_info scalars[GPU_MAX_SCALARS];
	int nscalars;
	int scalar_words;
	int spill;
	uint32_t flags;
	const char *why; /* PLNK_FLAG_NO_KERNEL: what the kernel lowering refused, at WHY_FORM */
	L why_form;
	uint64_t key; /* PLNK_FLAG_KERNEL: the required target's ctil_gpu_kernel_key */
	int ntargets;
	char target_name[GPU_MAX_TARGETS][24];
	uint8_t target_ok[GPU_MAX_TARGETS];
	uint64_t target_key[GPU_MAX_TARGETS];
} gpu_loop_info;

/* plancore's +PLNK-GPU-...+ (PLNG-GPU-REFUSE) */
enum { PLNK_GPU_OK, PLNK_GPU_UNCAL, PLNK_GPU_PRICE = 13 };

static const char *const gpu_refuse_reasons[] = {
	"ok",
	"uncalibrated",
	"nested independent loop",
	"non-leaf body",
	"calls a Lisp function",
	"calls a host function",
	"integer wider than 64 bits",
	"uses f64 (64-bit float)",
	"uses struct/string aggregate",
	"writes global scalar state",
	"uses indirect array/pointer access",
	"uses 64-bit integer without device Int64 support",
	"the kernel lowering refused the body",
	"CPU is cheaper than GPU"
};

/* the plan of a loop of facts F; *THR and *SMALL the split's threshold and plan of one thread */
/* 1 when the last plan_decide's GPU prices are its kernel's measures (a calibration's), 0 when the lane probe's */
static int plan_gpu_measured;

/* the engine being lowered (--engine), and its loops' tables when the calibration (--gpu-cal) has an effort step's
 * price: plancore's table of each independent loop, for the Lisp to pick a count with (engine.h, %LOOP-PRICES) */
/* lowering_engine is declared near structs_out */
static sbuf loop_prices_c;
static int loop_prices_n;

/* the last plan_decide's table into loop_prices_c, as a struct ctil_loop_prices: the loop's of function FN */
static void plan_keep_prices(const char *fn, uint64_t ops_per_item, const gpu_loop_info *gi)
{
	/* the struct's rows of the domains, in its order, and plancore's PLNG-DOM-ROW of each */
	static const char *const row[] = {"avail", "mem", "kind", "slot", "launch", "per", "lat"};
	static const uint64_t row_k[] = {0, 1, 5, 6, 2, 3, 4};
	uint64_t a[8], nd, d, k, m, step_mc = 0;
	int gpu_elig = gi && (gi->flags & PLNK_FLAG_KERNEL) && !(gi->flags & PLNK_FLAG_GLOBAL) ? 1 : 0;
	int need_i64 = gi && (gi->flags & PLNK_FLAG_INT64) ? 1 : 0;
	uint64_t kkey = gi ? gi->key : 0;
	if (!lowering_engine || !plan_entry("PLNG-DOMS") || !plan_entry("PLNG-DOM-ROW"))
		return;
	memset(a, 0, sizeof a);
	nd = plan_call("PLNG-DOMS", a);
	if (nd > 8)
		nd = 8;
	if (gpu_cal_step_fs && plan_entry("PLNG-FS-TO-MC")) {
		memset(a, 0, sizeof a);
		a[0] = gpu_cal_step_fs;
		step_mc = plan_call("PLNG-FS-TO-MC", a);
	}
	sb_printf(&loop_prices_c, "\t{\"%s\", UINT64_C(%llu)", fn, (unsigned long long)step_mc);
	for (k = 0; k < 3; k++) {
		memset(a, 0, sizeof a);
		a[0] = k;
		sb_printf(&loop_prices_c, ", UINT64_C(%llu)",
			  (unsigned long long)(plan_entry("PLNG-LOOP-ROW") ? plan_call("PLNG-LOOP-ROW", a) : 0));
	}
	sb_printf(&loop_prices_c, ", %lluu", (unsigned long long)nd);
	for (k = 0; k < 7; k++) {
		sb_printf(&loop_prices_c, ",\n\t /* %s */ {", row[k]);
		for (d = 0; d < 8; d++) {
			uint64_t r = 0;
			if (d < nd) {
				memset(a, 0, sizeof a);
				a[0] = d, a[1] = row_k[k];
				r = plan_call("PLNG-DOM-ROW", a);
			}
			sb_printf(&loop_prices_c, k < 4 ? "%s%lluu" : "%sUINT64_C(%llu)", d ? ", " : "", (unsigned long long)r);
		}
		sb_add(&loop_prices_c, "}");
	}
	sb_add(&loop_prices_c, ",\n\t /* xfer_kib */ {");
	for (m = 0; m < 8; m++) {
		uint64_t r = 0;
		if (m && plan_entry("PLNG-XFER-KIB")) {
			memset(a, 0, sizeof a);
			a[0] = m;
			r = plan_call("PLNG-XFER-KIB", a);
		}
		sb_printf(&loop_prices_c, "%sUINT64_C(%llu)", m ? ", " : "", (unsigned long long)r);
	}
	sb_printf(&loop_prices_c, "}, UINT64_C(%llu), UINT64_C(0x%llx), %du, %du},\n",
		  (unsigned long long)ops_per_item, (unsigned long long)kkey, gpu_elig, need_i64);
	loop_prices_n++;
}

/* a loop's plan as plancore's segments (PLNG-SEGS): from count FROM[I] (the first 1), plan PLAN[I], on the GPU slot
 * SLOT[I] (a GPU one's) */
#define PLAN_SEGS_MAX 80
typedef struct {
	int n;
	uint32_t from[PLAN_SEGS_MAX];
	int plan[PLAN_SEGS_MAX];
	uint32_t slot[PLAN_SEGS_MAX];
} plan_segs;

/* SG with one more segment, or the last one lengthened when it is of PLAN */
static void plan_segs_add(plan_segs *sg, uint32_t from, int plan, uint32_t slot)
{
	if (sg->n > 0 && sg->plan[sg->n - 1] == plan)
		return;
	if (sg->n >= PLAN_SEGS_MAX)
		ctil_error(ABSENT, "a loop's plan has more than %d segments", PLAN_SEGS_MAX);
	sg->from[sg->n] = sg->n == 0 ? 1u : from;
	sg->plan[sg->n] = plan;
	sg->slot[sg->n] = slot;
	sg->n++;
}

static int plan_decide(const pfacts *f, int leaf, int nest, int has_const, uint32_t count, int cbits, uint32_t ctx,
		       const gpu_loop_info *gi, plan_segs *sg, uint32_t *thr, int *small, uint64_t *item,
		       uint64_t *gpu_launch, uint64_t *gpu_per, uint64_t *gpu_lat, uint64_t *cpu_per, uint32_t *gpu_refuse)
{
	uint64_t a[8];
	int k, d, plan, i, ns;
	sg->n = 0;
	plan_gpu_measured = 0;
	*thr = 0;
	*small = leaf ? PLAN_LANES : PLAN_SERIAL;
	*item = 0;
	*gpu_launch = 0;
	*gpu_per = 0;
	*gpu_lat = 0;
	*cpu_per = 0;
	if (gpu_refuse)
		*gpu_refuse = 1;
	if (!plan_entry("PLNG-BEGIN")) {
		plan = leaf ? PLAN_LANES : nest == 0 ? PLAN_WORKERS : PLAN_SERIAL;
		plan_segs_add(sg, 1u, plan, 0u);
		return plan;
	}
	a[0] = (uint64_t)leaf, a[1] = (uint64_t)nest, a[2] = (uint64_t)has_const, a[3] = count, a[4] = (uint64_t)cbits;
	a[5] = ctx, a[6] = f->wmax;
	plan_call("PLNG-BEGIN", a);
	for (k = 0; k < PF_CLASSES; k++)
		for (d = 0; d < PF_DEPTHS; d++)
			if (f->n[k][d]) {
				a[0] = (uint64_t)k, a[1] = (uint64_t)d, a[2] = f->n[k][d];
				plan_call("PLNG-FACT", a);
			}
	if (plan_entry("PLNG-GPU-FLAGS")) {
		memset(a, 0, sizeof a);
		a[0] = gi ? gi->flags : 0u;
		plan_call("PLNG-GPU-FLAGS", a);
	}
	if (gi && plan_entry("PLNG-GPU-ARR")) {
		int has_fixed = plan_entry("PLNG-GPU-FIXED") != NULL;
		for (i = 0; i < gi->nbufs; i++) {
			uint64_t eb = gi->bufs[i].elem_bytes ? gi->bufs[i].elem_bytes : 4u;
			uint64_t wr = gi->bufs[i].write ? 1u : 0u;
			memset(a, 0, sizeof a);
			if (gi->bufs[i].slice_n || !has_fixed) {
				/* sliced to min(n, len): transfer scales linearly with n */
				a[0] = eb;
				a[1] = eb * UINT64_C(8);
				a[2] = wr;
				plan_call("PLNG-GPU-ARR", a);
			} else {
				/* non-sliced: ctil_gpu_for uploads (and reads back if writable) the full array once */
				a[0] = (uint64_t)gi->bufs[i].arr_t->n * eb;
				a[1] = eb * UINT64_C(8);
				a[2] = wr;
				plan_call("PLNG-GPU-FIXED", a);
			}
		}
	}
	/* the kernel's own measures on a slot, a calibration's (--gpu-cal): they take the place of the probes' lane */
	if (gi && plan_entry("PLNG-GPU-KERNEL")) {
		uint32_t s;
		int t;
		for (s = 0; s < gpu_cal_nslots; s++) {
			const char *bname = gpu_cal_slots[s].backend[0] ? gpu_cal_slots[s].backend : "vk";
			int ok = 0;
			for (t = 0; t < gi->ntargets; t++)
				if (!strcmp(gi->target_name[t], bname)) {
					ok = gi->target_ok[t] != 0;
					break;
				}
			if (gi->ntargets > 0 && !ok) {
				memset(a, 0, sizeof a);
				a[0] = gpu_cal_slots[s].index;
				plan_call("PLNG-GPU-KERNEL", a);
			}
		}
		for (i = 0; i < (int)gpu_cal_nkernels; i++) {
			int matched = (gi->key && gpu_cal_kernels[i].key == gi->key);
			for (t = 0; !matched && t < gi->ntargets; t++)
				if (gi->target_ok[t] && gi->target_key[t] && gpu_cal_kernels[i].key == gi->target_key[t])
					matched = 1;
			if (matched) {
				memset(a, 0, sizeof a);
				a[0] = gpu_cal_kernels[i].index;
				a[1] = gpu_cal_kernels[i].lat_fs;
				a[2] = gpu_cal_kernels[i].per_fs;
				plan_call("PLNG-GPU-KERNEL", a);
			}
		}
	}
	plan = (int)plan_call("PLNG-DECIDE", a);
	*thr = (uint32_t)plan_call("PLNG-THRESHOLD", a);
	*small = (int)plan_call("PLNG-SMALL", a);
	*item = plan_call("PLNG-ITEM", a);
	if (gpu_refuse && plan_entry("PLNG-GPU-REFUSE"))
		*gpu_refuse = (uint32_t)plan_call("PLNG-GPU-REFUSE", a);
	/* the GPU's prices: of the plan, or of the refusal by price (--plan-debug says them, --independent gpu plans
	 * the loop there with them) */
	if ((gpu_refuse && (*gpu_refuse == PLNK_GPU_OK || *gpu_refuse == PLNK_GPU_PRICE))) {
		*gpu_launch = plan_entry("PLNG-GPU-LAUNCH") ? plan_call("PLNG-GPU-LAUNCH", a) : 0;
		*gpu_per = plan_entry("PLNG-GPU-PER") ? plan_call("PLNG-GPU-PER", a) : 0;
		*gpu_lat = plan_entry("PLNG-GPU-LAT") ? plan_call("PLNG-GPU-LAT", a) : 0;
		*cpu_per = plan_entry("PLNG-CPU-PER") ? plan_call("PLNG-CPU-PER", a) : 0;
		plan_gpu_measured = plan_entry("PLNG-GPU-MEASURED") ? (int)plan_call("PLNG-GPU-MEASURED", a) : 0;
	}
	if (plan < PLAN_SERIAL || plan > PLAN_GPU || *small < PLAN_SERIAL || *small > PLAN_LANES)
		ctil_error(ABSENT, "the plan engine gave the plan %d (small %d): no such plan", plan, *small);
	ns = (int)plan_call("PLNG-SEGS", a);
	for (i = 0; i < ns; i++) {
		int p;
		memset(a, 0, sizeof a);
		a[0] = (uint64_t)i;
		p = (int)plan_call("PLNG-SEG-PLAN", a);
		if (p < PLAN_SERIAL || p > PLAN_GPU || p == PLAN_SPLIT)
			ctil_error(ABSENT, "the plan engine gave segment %d the plan %d: no such plan", i, p);
		plan_segs_add(sg, (uint32_t)plan_call("PLNG-SEG-FROM", a), p, (uint32_t)plan_call("PLNG-SEG-SLOT", a));
	}
	if (sg->n == 0)
		ctil_error(ABSENT, "the plan engine gave no segment");
	return plan;
}

/* the bytes of a value of type T in a worker's context (its C type's size) */
static uint32_t lt_bytes(lt *t)
{
	if (t->k == LT_INT)
		return t->bits <= 8 ? 1 : t->bits <= 16 ? 2 : t->bits <= 32 ? 4 : t->bits <= 64 ? 8 : t->bits <= 128 ? 16 : t->bits <= 256 ? 32 : 64;
	if (t->k == LT_F32 || t->k == LT_KW)
		return 4;
	if (t->k == LT_BOOL)
		return 1;
	return 8;
}

/* SRC into DST, each line DEPTH tabs deeper */
static void sb_add_depth(sbuf *dst, const char *src, int depth)
{
	int bol = 1, k;
	for (; src && *src; src++) {
		if (bol && *src != '\n')
			for (k = 0; k < depth; k++)
				sb_add(dst, "\t");
		sb_addn(dst, src, 1);
		bol = *src == '\n';
	}
}

static int pg_member(L x, L list);
static int pg_exits(L form, L fenv, L blocks, L tags, int depth);

/* indep_depth (above lw_mod): independent loops around the form being lowered, in this function */
static L indep_reds = NIL;   /* local reductions of the independent loop being lowered: ((sym . op) ...), recog.inc */
static L indep_greds = NIL;  /* global scalar reductions of the independent loop: ((sym . op) ...), recog.inc */
static sbuf *par_out;        /* the outlined functions of the spec being lowered */
static int par_count;        /* outlined functions of the spec being lowered */

/* 1 for (declare (independent)), 2 for (declare (independent :lanes)), a loop too short for workers whatever its body costs */
static int indep_decl(L body)
{
	L decls = NIL, d, s;
	parse_body(body, &decls, NULL);
	for (d = decls; CONSP(d); d = CDR(d))
		for (s = CDR(CAR(d)); CONSP(s); s = CDR(s))
			if (CONSP(CAR(s)) && sym_is(CAR(CAR(s)), NV(INDEPENDENT))) {
				L a = CDR(CAR(s));
				return CONSP(a) && kw_is(CAR(a), NV(k_LANES)) ? 2 : 1;
			}
	return 0;
}

static int indep_allows(const char *plan)
{
	const char *e = ctil_opt.independent;
	if (!e || !strcmp(e, "all"))
		return 1;
	return !strcmp(e, plan);
}

/* 1 when FORM has no loop and calls no Lisp function and no host function (a lanes body) */
static int indep_leaf(L form, L fenv, int depth)
{
	L op, a, m, p;
	nview nv = NV_NONE;
	if (!CONSP(form))
		return 1;
	if (depth > 4000)
		return 0;
	op = CAR(form);
	a = CDR(form);
	if (!SYMBOLP(op))
		return 0;
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_FUNCTION || op == S_DECLARE)
		return 1;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(TAGBODY)) || NV_EQ(nv, NV(GO)))
			return 0;
		if (NV_EQ(nv, NV(MACROLET))) {
			fenv = fenv_add_macrolet(car(a), fenv);
			a = cdr(a);
		} else if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			for (p = car(a); CONSP(p); p = CDR(p))
				if (CONSP(CAR(p)) && !indep_leaf(car(CDR(CAR(p))), fenv, depth + 1))
					return 0;
			a = cdr(a);
		} else if (NV_EQ(nv, NV(BLOCK)) || NV_EQ(nv, NV(RETURN_FROM)))
			a = cdr(a);
		for (p = a; CONSP(p); p = CDR(p))
			if (!indep_leaf(CAR(p), fenv, depth + 1))
				return 0;
		return 1;
	}
	m = mexpand(form, fenv);
	if (m != form)
		return indep_leaf(m, fenv, depth + 1);
	if (host_entry(op) != ABSENT)
		return 0;
	/* the CL functions the prelude defines (AREF, LOGAND...) are lowered in place */
	if ((SYM_FLAGS(op) & SF_FBOUND) && KIND(SYM_FN(op)) == K_FN && SYM_HOME(op) != pkg_cl) {
		if (ctil_opt.indep_debug)
			fprintf(stderr, "ctil: not a leaf: calls %s\n", SYM_NAME(op));
		return 0;
	}
	for (p = a; CONSP(p); p = CDR(p))
		if (!indep_leaf(CAR(p), fenv, depth + 1))
			return 0;
	return 1;
}

/* every symbol in FORM and in the expansions of the macros it calls, once, into *SYMS: a macro's
 * expansion may name a variable of the function around the loop that FORM does not (a WITH-... macro
 * binds it, the body's accessor macros read it), and the workers' context must carry it too */
static void indep_syms(L form, L fenv, L *syms, int depth)
{
	if (depth > 4000)
		return;
	if (SYMBOLP(form) && form != NIL && form != T) {
		if (!pg_member(form, *syms))
			*syms = cons(form, *syms);
		return;
	}
	if (!CONSP(form) || CAR(form) == S_QUOTE)
		return;
	if (SYMBOLP(CAR(form)) && sym_is(CAR(form), NV(MACROLET))) {
		fenv = fenv_add_macrolet(car(CDR(form)), fenv);
	} else if (SYMBOLP(CAR(form)) && (SYM_FLAGS(CAR(form)) & SF_MACRO)) {
		L m = mexpand1(form, fenv);
		if (m != form) {
			indep_syms(m, fenv, syms, depth + 1);
			return;
		}
	}
	for (; CONSP(form); form = CDR(form))
		indep_syms(CAR(form), fenv, syms, depth + 1);
}

/* the first outer variable that FORM assigns (SETQ, SETF, INCF, DECF, PUSH, POP of a symbol in CAPT), or NIL */
static L indep_assigns(L form, L capt, int depth)
{
	L op, p, r;
	if (!CONSP(form) || depth > 4000)
		return NIL;
	op = CAR(form);
	if (op == S_QUOTE)
		return NIL;
	if (SYMBOLP(op) &&
	    (sym_is(op, NV(SETQ)) || sym_is(op, NV(SETF)) || sym_is(op, NV(PSETQ)) || sym_is(op, NV(PSETF)))) {
		for (p = CDR(form); CONSP(p); p = cdr(CDR(p)))
			if (SYMBOLP(CAR(p)) && pg_member(CAR(p), capt))
				return CAR(p);
	} else if (SYMBOLP(op) && (sym_is(op, NV(INCF)) || sym_is(op, NV(DECF)) || sym_is(op, NV(POP)))) {
		if (SYMBOLP(car(CDR(form))) && pg_member(car(CDR(form)), capt))
			return car(CDR(form));
	} else if (SYMBOLP(op) && sym_is(op, NV(PUSH))) {
		if (SYMBOLP(car(CDR(CDR(form)))) && pg_member(car(CDR(CDR(form))), capt))
			return car(CDR(CDR(form)));
	}
	for (p = form; CONSP(p); p = CDR(p))
		if ((r = indep_assigns(CAR(p), capt, depth + 1)) != NIL)
			return r;
	return NIL;
}

/* the reduction op of SYM in the loop being lowered (1 +, 2 LOGIOR, 3 LOGXOR, 4 LOGAND, 5 MIN, 6 MAX), or 0 */
static int indep_red_op(L sym)
{
	L p;
	for (p = indep_reds; CONSP(p); p = CDR(p))
		if (CAR(CAR(p)) == sym)
			return (int)iv_to_i64(INT_IV(CDR(CAR(p))));
	return 0;
}

/* the identity of reduction op OP in type T, as a C literal */
static const char *indep_red_identity_op(int op, lt *t)
{
	int64_t lo = 0, hi = 0;
	if (t->sgn)
		lo = t->bits >= 64 ? INT64_MIN : -((int64_t)1 << (t->bits - 1)),
		hi = t->bits >= 64 ? INT64_MAX : ((int64_t)1 << (t->bits - 1)) - 1;
	switch (op) {
	case 4: /* LOGAND: every bit */
		return t->sgn ? "-1" : t->bits >= 64 ? "UINT64_C(0xFFFFFFFFFFFFFFFF)"
						     : fmt("UINT64_C(0x%llx)", (unsigned long long)(((uint64_t)1 << t->bits) - 1));
	case 5: /* MIN: the type's largest */
		return t->sgn ? fmt("INT64_C(%lld)", (long long)hi)
			      : t->bits >= 64 ? "UINT64_C(0xFFFFFFFFFFFFFFFF)"
					      : fmt("UINT64_C(0x%llx)", (unsigned long long)(((uint64_t)1 << t->bits) - 1));
	case 6: /* MAX: the type's least */
		return t->sgn ? (t->bits >= 64 ? "INT64_MIN" : fmt("INT64_C(%lld)", (long long)lo)) : "0";
	default: /* +, LOGIOR, LOGXOR */
		return "0";
	}
}

/* the identity of SYM's reduction op in type T, as a C literal */
static const char *indep_red_identity(L sym, lt *t) { return indep_red_identity_op(indep_red_op(sym), t); }

/* outline the loop's body into a worker/kernel callback FN(ctx, i) */
static void indep_outline(fctx *c, L form, L lvar, L body, L capt, lt *it,
			  char **out_fname, char **out_ctx, char **out_sname)
{
	var *v, *iv2;
	fctx c2;
	sbuf fb = {0, 0, 0}, sb = {0, 0, 0}, *save_par = par_out;
	char *sname, *fname, *ctx;
	int k = ++par_count;
	sname = fmt("%s_par%d", c->sp->cname, k);
	fname = fmt("%s_parfn%d", c->sp->cname, k);
	ctx = newtmp(c, "pc");
	sb_printf(&sb, "struct %s {", sname);
	emit(c, "struct %s %s;", sname, ctx);
	memset(&c2, 0, sizeof c2);
	c2.out = &fb;
	c2.ind = 1;
	c2.sp = c->sp;
	c2.fenv = c->fenv;
	c2.vars = c->vars;
	c2.tmp = c->tmp;
	for (v = c->vars; v; v = v->next) {
		var *w;
		int shadowed = 0;
		for (w = c->vars; w != v; w = w->next)
			if (w->sym == v->sym)
				shadowed = 1;
		if (shadowed || !pg_member(v->sym, capt) || !strcmp(lt_ctype(v->t), "void"))
			continue;
		if (indep_red_op(v->sym)) {
			/* a reduction: a part for each worker, from the op's identity; the iteration accumulates
			 * into its worker's (indep_workers merges them) */
			sb_printf(&sb, " %s %s_red[32];", lt_ctype(v->t), v->c);
			emit(c, "for (uint32_t w_ = 0; w_ < 32u; w_++) %s.%s_red[w_] = (%s)(%s);", ctx, v->c, lt_ctype(v->t),
			     indep_red_identity(v->sym, v->t));
			emit(&c2, "%s %s = x_->%s_red[CTIL_PAR_WORKER()];", lt_ctype(v->t), v->c, v->c);
			continue;
		}
		sb_printf(&sb, " %s %s;", lt_ctype(v->t), v->c);
		emit(c, "%s.%s = %s;", ctx, v->c, v->c);
		emit(&c2, "%s %s = x_->%s;", lt_ctype(v->t), v->c, v->c);
	}
	/* global scalar reductions (e.g. effort counters): per-worker part in ctx, shadowed locally in c2 */
	{
		L gp;
		for (gp = indep_greds; CONSP(gp); gp = CDR(gp)) {
			L gs = CAR(CAR(gp));
			int op = (int)iv_to_i64(INT_IV(CDR(CAR(gp))));
			gvar *gv = get_gvar(gs, form);
			var *sv = ctil_alloc(sizeof *sv);
			sv->sym = gs;
			sv->c = fmt("%s_gr_%d", mangle_var("v_", gs), ++c2.tmp);
			sv->t = gv->t;
			sv->declared = 1;
			sv->key = ABSENT;
			sv->next = c2.vars;
			c2.vars = sv;
			sb_printf(&sb, " %s %s_gred[32];", lt_ctype(gv->t), gv->cname);
			emit(c, "for (uint32_t w_ = 0; w_ < 32u; w_++) %s.%s_gred[w_] = (%s)(%s);", ctx, gv->cname,
			     lt_ctype(gv->t), indep_red_identity_op(op, gv->t));
			emit(&c2, "%s %s = x_->%s_gred[CTIL_PAR_WORKER()];", lt_ctype(gv->t), sv->c, gv->cname);
		}
	}
	sb_printf(&sb, " int unused_; };\n");
	iv2 = bind_local(&c2, lvar, it, 1, form);
	emit(&c2, "%s %s = (%s)i_;", lt_ctype(it), iv2->c, lt_ctype(it));
	indep_depth++;
	{
		L save_reds = indep_reds, save_greds = indep_greds;
		int save_iw = indep_in_worker;
		indep_reds = NIL; /* an independent loop inside has its own */
		indep_greds = NIL;
		indep_in_worker = 1;
		(void)lw_progn(&c2, body, 0);
		indep_in_worker = save_iw;
		indep_reds = save_reds;
		indep_greds = save_greds;
	}
	indep_depth--;
	for (v = c->vars; v; v = v->next) {
		var *w;
		int shadowed = 0;
		for (w = c->vars; w != v; w = w->next)
			if (w->sym == v->sym)
				shadowed = 1;
		if (!shadowed && pg_member(v->sym, capt) && indep_red_op(v->sym))
			emit(&c2, "x_->%s_red[CTIL_PAR_WORKER()] = %s;", v->c, v->c);
	}
	for (L gp = indep_greds; CONSP(gp); gp = CDR(gp)) {
		L gs = CAR(CAR(gp));
		gvar *gv = get_gvar(gs, form);
		var *sv = find_var(&c2, gs);
		if (sv)
			emit(&c2, "x_->%s_gred[CTIL_PAR_WORKER()] = %s;", gv->cname, sv->c);
	}
	c->tmp = c2.tmp;
	c->changed |= c2.changed;
	par_out = save_par;
	if (par_out) {
		sb_add(par_out, sb.p);
		sb_printf(par_out, "CTIL_HOT_SECTION static void %s(void *p_, uint32_t i_)\n{\n\tstruct %s *x_ = p_;\n", fname, sname);
		sb_add(par_out, fb.p ? fb.p : "");
		sb_add(par_out, "\t(void)x_;\n}\n\n");
	}
	free(fb.p);
	free(sb.p);
	*out_fname = fname;
	*out_ctx = ctx;
	if (out_sname)
		*out_sname = sname;
}

/* the CTIL_PAR_FOR that runs an outlined body (the workers plan), then each reduction's parts merged
 * into its variable in the workers' order: (setq s (op s part)), lowered as the body's own */
static void indep_workers(fctx *c, L form, L lvar, L body, L capt, lt *it, const char *nv)
{
	char *fname, *ctx;
	var *v;
	indep_outline(c, form, lvar, body, capt, it, &fname, &ctx, NULL);
	emit(c, "CTIL_PAR_FOR(%s, &%s, %s);", fname, ctx, nv);
	for (v = c->vars; v; v = v->next) {
		static const char *const opn[] = {"", "+", "LOGIOR", "LOGXOR", "LOGAND", "MIN", "MAX"};
		var *w, *gv, *saved;
		int shadowed = 0, op;
		L g;
		for (w = c->vars; w != v; w = w->next)
			if (w->sym == v->sym)
				shadowed = 1;
		if (shadowed || !pg_member(v->sym, capt) || !(op = indep_red_op(v->sym)))
			continue;
		emit(c, "for (uint32_t w_ = 0; w_ < 32u; w_++) {");
		c->ind++;
		saved = c->vars;
		g = make_symbol("PART");
		gv = bind_local(c, g, v->t, 1, form);
		emit(c, "%s %s = %s.%s_red[w_];", lt_ctype(v->t), gv->c, ctx, v->c);
		(void)lw(c, list3(cl_sym("SETQ"), v->sym, list3(cl_sym(opn[op]), v->sym, g)), 0);
		c->vars = saved;
		c->ind--;
		emit(c, "}");
	}
	for (L gp = indep_greds; CONSP(gp); gp = CDR(gp)) {
		static const char *const opn[] = {"", "+", "LOGIOR", "LOGXOR", "LOGAND", "MIN", "MAX"};
		L gs = CAR(CAR(gp)), g;
		int op = (int)iv_to_i64(INT_IV(CDR(CAR(gp))));
		gvar *gv = get_gvar(gs, form);
		var *lv, *saved;
		emit(c, "for (uint32_t w_ = 0; w_ < 32u; w_++) {");
		c->ind++;
		saved = c->vars;
		g = make_symbol("PART");
		lv = bind_local(c, g, gv->t, 1, form);
		emit(c, "%s %s = %s.%s_gred[w_];", lt_ctype(gv->t), lv->c, ctx, gv->cname);
		(void)lw(c, list3(cl_sym("SETQ"), gs, list3(cl_sym(opn[op]), gs, g)), 0);
		c->vars = saved;
		c->ind--;
		emit(c, "}");
	}
}

static uint64_t pf_sum_ops(const pfacts *f)
{
	static const uint64_t w[PF_CLASSES] = {
		1, 1, 4, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 4, 0, 0, 0, 0
	};
	uint64_t tot = 0;
	int k;
	for (k = 0; k < PF_CLASSES; k++) {
		uint64_t n = (uint64_t)f->n[k][0] + UINT64_C(16) * f->n[k][1] + UINT64_C(256) * f->n[k][2];
		tot += n * w[k];
	}
	return tot ? tot : 1u;
}

#include "kern.inc"

static lt *type_of_value(L v, L form);

#include "recog.inc"

static cv lw_independent(fctx *c, L form, int want)
{
	L spec = car(CDR(form)), lvar = car(spec), count = car(CDR(spec)), result = car(cdr(CDR(spec)));
	L body = parse_body(CDR(CDR(form)), NULL, NULL);
	int leaf = indep_leaf(cons(intern("PROGN"), body), c->fenv, 0);
	int plan, small, has_const = 0, cbits = 32, base_ind = c->ind;
	uint32_t thr, kount = 0, ctxb = 0, gpu_refuse = 1;
	plan_segs segs;
	uint64_t item, gpu_launch = 0, gpu_per = 0, gpu_lat = 0, cpu_per = 0;
	gpu_loop_info gi;
	lt *it = lt_int(0, 32);
	L capt = NIL;
	cv n;
	char *nv, *ivn;
	pfacts f, *save_pf = pf_cur;
	int save_pfd = pf_depth;
	uint32_t save_pfm = pf_mult;
	sbuf lb = {0, 0, 0}, *save_out;
	L save_reds = indep_reds;   /* an independent loop in this one's body has its own */
	L save_greds = indep_greds;
	L save_memos = indep_memos;
	if (!SYMBOLP(lvar) || lvar == NIL)
		ctil_error(form, "an independent DOTIMES needs a variable");
	if (pg_exits(cons(intern("PROGN"), body), c->fenv, NIL, NIL, 0))
		ctil_error(form, "an independent loop's body leaves it (RETURN-FROM or GO out of it): its iterations are "
				 "not independent (docs/ctil.md, \"Independent loops\")");
	{
		/* the outer variables the body names; it may assign none, in any plan (a copy in a worker, a
		 * carried value in lanes) */
		L syms = NIL, bad;
		var *v;
		indep_syms(body, c->fenv, &syms, 0);
		for (v = c->vars; v; v = v->next) {
			var *w;
			int shadowed = 0;
			for (w = c->vars; w != v; w = w->next)
				if (w->sym == v->sym)
					shadowed = 1;
			if (!shadowed && pg_member(v->sym, syms) && v->sym != lvar) {
				capt = cons(v->sym, capt);
				if (strcmp(lt_ctype(v->t), "void"))
					ctxb += lt_bytes(v->t);
			}
		}
		{
			/* a reduction or pure-function memo the recognition found: each worker has its part */
			L reds = memo_get(form, RG_MEMO + 2), greds = memo_get(form, RG_MEMO + 3);
			L memos = memo_get(form, RG_MEMO + 4), plain = NIL, p;
			indep_reds = reds == ABSENT ? NIL : reds;
			indep_greds = greds == ABSENT ? NIL : greds;
			indep_memos = memos == ABSENT ? NIL : memos;
			if (indep_memos != NIL)
				indep_record_memos(indep_memos);
			if (indep_greds != NIL || indep_memos != NIL)
				leaf = 0; /* no SIMD lanes pragma across global reductions or shared memo slots */
			for (p = capt; CONSP(p); p = CDR(p))
				if (indep_red_op(CAR(p)))
					ctxb += 31 * 8;
				else
					plain = cons(CAR(p), plain);
			for (p = indep_greds; CONSP(p); p = CDR(p))
				ctxb += 32 * 8;
			if ((bad = indep_assigns(cons(intern("PROGN"), body), plain, 0)) != NIL)
				ctil_error(form, "an independent loop assigns the outer variable %s: each worker would "
						 "change a copy (docs/ctil.md, \"Independent loops\")", SYM_NAME(bad));
		}
	}
	n = lw(c, count, 1);
	if (!is_int(n))
		ctil_error(form, "the count of an independent DOTIMES is not an integer");
	nv = newtmp(c, "pn");
	emit(c, "uint32_t %s = (uint32_t)(%s);", nv, conv(c, n, it, form));
	{
		/* the variable as wide as the count (the prelude's (%below n)), so that ctil proves what it can */
		iv kk;
		int b = 32;
		if (const_int(c, count, &kk) && !iv_negp(kk)) {
			b = iv_length(kk) ? (int)iv_length(kk) : 1;
			has_const = 1;
			kount = iv_fits_u64(kk) && iv_lo(kk) <= 0xFFFFFFFFu ? (uint32_t)iv_lo(kk) : 0xFFFFFFFFu;
		} else if (n.t->k == LT_INT)
			b = n.t->sgn ? (n.t->bits > 1 ? n.t->bits - 1 : 1) : n.t->bits;
		if (b < 32)
			it = lt_int(0, b);
		cbits = b < 32 ? b : 32;
	}
	/* the ordinary loop, into LB, while the body's facts are counted */
	memset(&f, 0, sizeof f);
	pf_cur = &f;
	pf_depth = 0;
	pf_mult = 1;
	save_out = c->out;
	c->out = &lb;
	{
		var *saved = c->vars, *lv;
		ivn = newtmp(c, "pi");
		emit(c, "for (uint32_t %s = 0; %s < %s; %s++) {", ivn, ivn, nv, ivn);
		c->ind++;
		lv = bind_local(c, lvar, it, 1, form);
		emit(c, "%s %s = (%s)%s;", lt_ctype(it), lv->c, lt_ctype(it), ivn);
		indep_depth++;
		(void)lw_progn(c, body, 0);
		indep_depth--;
		c->ind--;
		c->vars = saved;
		emit(c, "}");
	}
	c->out = save_out;
	pf_cur = save_pf;
	pf_depth = save_pfd;
	pf_mult = save_pfm;
	/* the loop's facts are the enclosing body's too: of its constant count, or one loop deeper */
	if (pf_cur) {
		uint32_t m = pf_mult;
		pf_add(PF_LOOP, 1);
		if (has_const && kount) {
			pf_mult = pf_sat((uint64_t)pf_mult * kount);
			pf_merge(&f, 0);
		} else
			pf_merge(&f, 1);
		pf_mult = m;
	}
	kn_inspect(c, form, lvar, it, body, &gi);
	if (indep_reds != NIL || indep_greds != NIL || indep_memos != NIL)
		gi.flags |= PLNK_FLAG_GLOBAL; /* reductions and pure memo tables run on CPU workers */
	plan = plan_decide(&f, leaf, indep_depth, has_const, kount, cbits, ctxb, &gi, &segs, &thr, &small, &item,
			   &gpu_launch, &gpu_per, &gpu_lat, &cpu_per, &gpu_refuse);
	if (indep_depth == 0)
		plan_keep_prices(lowering_fn ? lowering_fn : "?", pf_sum_ops(&f), &gi);
	if (gpu_refuse > PLNK_GPU_UNCAL && gpu_refuse < PLNK_GPU_PRICE) {
		fprintf(stderr, "ctil: GPU refused: %s", gpu_refuse_reasons[gpu_refuse]);
		if (gi.why)
			fprintf(stderr, " (%s, %s)", gi.why, where(gi.why_form));
		fprintf(stderr, "\n");
	} else if ((gpu_refuse == PLNK_GPU_PRICE || gpu_refuse == PLNK_GPU_OK) && ctil_opt.independent &&
		   !strcmp(ctil_opt.independent, "gpu")) {
		/* ctil --independent gpu: the loop on the GPU for every count, whatever the price */
		segs.n = 0;
		plan_segs_add(&segs, 1u, PLAN_GPU, 0u);
		plan = PLAN_GPU;
		thr = 0;
	}
	if (ctil_opt.plan_debug) {
		int k, d;
		fprintf(stderr, "ctil: plan %s:%ld %s: %s", lowering_fn ? lowering_fn : "?", (long)OBJ_LINE(form),
			c->sp ? c->sp->cname : "", plan_name[plan]);
		if (segs.n > 1) {
			fprintf(stderr, " (");
			for (k = 0; k < segs.n; k++)
				fprintf(stderr, "%sn >= %u: %s", k ? ", " : "", segs.from[k], plan_name[segs.plan[k]]);
			fprintf(stderr, ")");
		}
		if (gpu_refuse == PLNK_GPU_OK || gpu_refuse == PLNK_GPU_PRICE)
			fprintf(stderr, " (gpu%s: launch=%llu per=%llu lane=%llu cpu_per=%llu fs, %s)",
				gpu_refuse == PLNK_GPU_PRICE ? " by price" : "", (unsigned long long)gpu_launch,
				(unsigned long long)gpu_per, (unsigned long long)gpu_lat, (unsigned long long)cpu_per,
				plan_gpu_measured ? "the kernel's measures" : "the lane probe's: a lower bound");
		fprintf(stderr, "; leaf %d nest %d count %s%u bits %d ctx %u wmax %u item %.1f cycles; facts", leaf,
			indep_depth, has_const ? "" : "max ", has_const ? kount : (cbits >= 32 ? 0xFFFFFFFFu : (1u << cbits) - 1),
			cbits, ctxb, f.wmax, (double)item / 1000.0);
		for (k = 0; k < PF_CLASSES; k++)
			for (d = 0; d < PF_DEPTHS; d++)
				if (f.n[k][d])
					fprintf(stderr, " %d.%d:%u", k, d, f.n[k][d]);
		fprintf(stderr, "\n");
	}
	/* ctil --independent: a plan it does not allow is the workers (the GPU's), the plan of one thread (the
	 * workers'), or serial; one that the loop does not want is the plan of one thread */
	{
		plan_segs all = segs;
		int i, lanes = indep_decl(CDR(CDR(form))) == 2;
		segs.n = 0;
		for (i = 0; i < all.n; i++) {
			int p = all.plan[i];
			if (lanes && (p == PLAN_GPU || p == PLAN_WORKERS))
				p = small;
			if (p == PLAN_GPU && !indep_allows("gpu"))
				p = indep_allows("workers") ? PLAN_WORKERS : small;
			if (p == PLAN_WORKERS && !indep_allows("workers"))
				p = small;
			if ((p == PLAN_SERIAL || p == PLAN_LANES) && !indep_allows(plan_name[p]))
				p = PLAN_SERIAL;
			plan_segs_add(&segs, all.from[i], p, all.slot[i]);
		}
	}
	/* Machine-independent multi-target dispatch (--multi-target without build-time --gpu-plan/--gpu-cal):
	 * emit CPU 1-thread, CPU workers, and embedded SPIR-V blob selected dynamically at runtime by
	 * CTIL_PASSPLAN_PICK across all runtime-probed/calibrated devices (Phase 1.5 ruling 2(b)). */
	{
		int emit_mt = 0;
		uint64_t cpu_small_mc = item, cpu_wrk_start_mc = 0, cpu_wrk_per_mc = item;
		uint32_t wrk_avail = 0;
		if (ctil_opt.multi_target && !plan_gpu_ok() && indep_depth == 0 && (gi.flags & PLNK_FLAG_KERNEL) &&
		    !(gi.flags & PLNK_FLAG_GLOBAL) && indep_reds == NIL && indep_greds == NIL && indep_memos == NIL &&
		    indep_allows("gpu") && indep_allows("workers") && plan_entry("PLNG-DOM-ROW")) {
			uint64_t a[8] = {0};
			uint64_t max_n = has_const ? (uint64_t)kount
						   : (cbits >= 32 ? UINT64_C(0xFFFFFFFF) : ((UINT64_C(1) << cbits) - 1u));
			a[0] = 0, a[1] = 3;
			cpu_small_mc = plan_call("PLNG-DOM-ROW", a);
			a[0] = 1, a[1] = 0;
			wrk_avail = (uint32_t)plan_call("PLNG-DOM-ROW", a);
			a[0] = 1, a[1] = 2;
			cpu_wrk_start_mc = plan_call("PLNG-DOM-ROW", a);
			a[0] = 1, a[1] = 3;
			cpu_wrk_per_mc = plan_call("PLNG-DOM-ROW", a);
			/* Skip emitting dead GPU blobs for tiny constant/bounded loops below any GPU dispatch floor. */
			if (cpu_small_mc > 0 && (max_n >= UINT64_C(50000000) / cpu_small_mc))
				emit_mt = 1;
		}
		pf_cur = NULL; /* counted already */
		if (emit_mt) {
			kn_emit_core(c, form, lvar, body, capt, it, nv, &gi, &f, 0, 0, 0, 0, 1, lb.p, base_ind, small,
				     cpu_small_mc, cpu_wrk_start_mc, cpu_wrk_per_mc, wrk_avail);
		} else {
			/* the cascade: the segments in order, each but the last under a test of the count against the
			 * next one's first; one segment, its plan alone */
			int i;
			for (i = 0; i < segs.n; i++) {
				int p = segs.plan[i], last = i == segs.n - 1;
				if (!last) {
					emit(c, "if (%s < UINT32_C(%u)) {", nv, segs.from[i + 1]);
					c->ind++;
				}
				if (p == PLAN_SERIAL || p == PLAN_LANES) {
					if (p == PLAN_LANES)
						emit(c, "CTIL_LANES");
					sb_add_depth(c->out, lb.p ? lb.p : "", c->ind - base_ind);
				} else if (p == PLAN_GPU)
					kn_emit(c, form, lvar, body, capt, it, nv, &gi, &f, gpu_launch, gpu_per,
						gpu_lat, cpu_per);
				else
					indep_workers(c, form, lvar, body, capt, it, nv);
				if (!last) {
					c->ind--;
					emit(c, "} else {");
					c->ind++;
				}
			}
			for (i = 0; i + 1 < segs.n; i++) {
				c->ind--;
				emit(c, "}");
			}
		}
		pf_cur = save_pf;
	}
	free(lb.p);
	indep_reds = save_reds;
	indep_greds = save_greds;
	indep_memos = save_memos;
	if (result != NIL)
		return lw_tail(c, result, want);
	return CV("0", lt_k(LT_NIL));
}

/* ---- the loops that open a paged function's scope (DEFINE-PAGED) -------------------------------------- */

static int pg_walk(L form, L fenv, L *calls, int depth);

static int pg_walk_list(L forms, L fenv, L *calls, int depth)
{
	for (; CONSP(forms); forms = CDR(forms))
		if (pg_walk(CAR(forms), fenv, calls, depth))
			return 1;
	return 0;
}

static L pg_fns = ABSENT; /* function -> 1 stores (or not known), 0 stores nothing; T while walked */

static int pg_member(L x, L list)
{
	for (; CONSP(list); list = CDR(list))
		if (CAR(list) == x)
			return 1;
	return 0;
}

/* 1 when FORM may store into memory: a global's SETQ, a slot's or an element's store, a byte copy, a host
 * function that STORELESS-HOSTS does not list, a function that does so; the paged functions it calls (their
 * own effects are declared skippable) are added to *CALLS */
static int pg_walk(L form, L fenv, L *calls, int depth)
{
	L op, a, m, f;
	nview nv = NV_NONE;
	int pa, pb, found;
	if (!CONSP(form))
		return 0;
	if (depth > 4000)
		return 1;
	op = CAR(form);
	a = CDR(form);
	if (!SYMBOLP(op))
		return pg_walk_list(form, fenv, calls, depth + 1);
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_FUNCTION || op == S_DECLARE || NV_EQ(nv, NV(GO)) || NV_EQ(nv, NV(pct_SLOT_OFFSET)) ||
	    NV_EQ(nv, NV(pct_ENTRY_ADDRESS)) || NV_EQ(nv, NV(LOAD_TIME_VALUE)))
		return 0;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			L b;
			for (b = car(a); CONSP(b); b = CDR(b))
				if (CONSP(CAR(b)) && pg_walk(car(CDR(CAR(b))), fenv, calls, depth + 1))
					return 1;
			return pg_walk_list(cdr(a), fenv, calls, depth + 1);
		}
		if (NV_EQ(nv, NV(SETQ))) {
			for (; CONSP(a); a = cdr(CDR(a))) {
				if (!SYMBOLP(CAR(a)) || (SYM_FLAGS(CAR(a)) & SF_SPECIAL))
					return 1;
				if (pg_walk(car(CDR(a)), fenv, calls, depth + 1))
					return 1;
			}
			return 0;
		}
		if (NV_EQ(nv, NV(MACROLET)))
			return pg_walk_list(cdr(a), fenv_add_macrolet(car(a), fenv), calls, depth + 1);
		if (NV_EQ(nv, NV(BLOCK)) || NV_EQ(nv, NV(RETURN_FROM)) || NV_EQ(nv, NV(THE)) || NV_EQ(nv, NV(EVAL_WHEN)) ||
		    NV_EQ(nv, NV(MULTIPLE_VALUE_BIND)))
			return pg_walk_list(cdr(a), fenv, calls, depth + 1);
		if (NV_EQ(nv, NV(TAGBODY))) {
			for (; CONSP(a); a = CDR(a))
				if (CONSP(CAR(a)) && pg_walk(CAR(a), fenv, calls, depth + 1))
					return 1;
			return 0;
		}
		return pg_walk_list(a, fenv, calls, depth + 1);
	}
	m = mexpand(form, fenv);
	if (m != form)
		return pg_walk(m, fenv, calls, depth + 1);
	if (NV_EQ(nv, NV(pct_STRUCT_SET)) || NV_EQ(nv, NV(pct_SET_SVREF)) || NV_EQ(nv, NV(pct_BE_SCATTER)) ||
	    NV_EQ(nv, NV(pct_MEM_GET)) || NV_EQ(nv, NV(pct_MEM_PUT)))
		return 1;
	if (NV_EQ(nv, NV(FUNCALL))) {
		L fn = car(a);
		if (!CONSP(fn) || (CAR(fn) != S_FUNCTION && CAR(fn) != S_QUOTE) || !SYMBOLP(car(CDR(fn))))
			return 1;
		op = car(CDR(fn));
		if (!strncmp(SYM_NAME(op), "(SETF ", 6))
			return 1;
		a = CDR(a);
	}
	if (pg_info(op, &pa, &pb)) {
		if (!pg_member(op, *calls))
			*calls = cons(op, *calls);
		return pg_walk_list(a, fenv, calls, depth + 1);
	}
	if (host_entry(op) != ABSENT) {
		if (!pg_member(op, core_value("*CTIL-STORELESS-HOSTS*")))
			return 1;
	} else if ((SYM_FLAGS(op) & SF_FBOUND) && KIND(SYM_FN(op)) == K_FN) {
		L r, fn = SYM_FN(op), mine = NIL;
		if (pg_fns == ABSENT) {
			pg_fns = mk_hash(0);
			gc_root(&pg_fns);
		}
		r = hash_get(pg_fns, op, &found);
		if (found && r == T)
			return 1; /* recursion: not known */
		if (!found) {
			int w;
			hash_put(pg_fns, op, T);
			w = pg_walk_list(parse_body(FN_BODY(fn), NULL, NULL), FN_FENV(fn), &mine, depth + 1);
			r = cons(w ? T : NIL, mine);
			hash_put(pg_fns, op, r);
		}
		if (CAR(r) != NIL)
			return 1;
		for (f = CDR(r); CONSP(f); f = CDR(f))
			if (!pg_member(CAR(f), *calls))
				*calls = cons(CAR(f), *calls);
	}
	return pg_walk_list(a, fenv, calls, depth + 1);
}

/* 1 when FORM leaves itself by a RETURN-FROM or GO to a block or tag that it does not make */
static int pg_exits(L form, L fenv, L blocks, L tags, int depth)
{
	L op, a, m, p;
	nview nv = NV_NONE;
	if (!CONSP(form))
		return 0;
	if (depth > 4000)
		return 1;
	op = CAR(form);
	a = CDR(form);
	if (!SYMBOLP(op)) {
		for (p = form; CONSP(p); p = CDR(p))
			if (pg_exits(CAR(p), fenv, blocks, tags, depth + 1))
				return 1;
		return 0;
	}
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_FUNCTION || op == S_DECLARE)
		return 0;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(GO)))
			return !pg_member(car(a), tags);
		if (NV_EQ(nv, NV(RETURN_FROM))) {
			if (!pg_member(car(a), blocks))
				return 1;
			a = cdr(a);
		} else if (NV_EQ(nv, NV(BLOCK))) {
			blocks = cons(car(a), blocks);
			a = cdr(a);
		} else if (NV_EQ(nv, NV(TAGBODY))) {
			for (p = a; CONSP(p); p = CDR(p))
				if (!CONSP(CAR(p)))
					tags = cons(CAR(p), tags);
		} else if (NV_EQ(nv, NV(MACROLET))) {
			fenv = fenv_add_macrolet(car(a), fenv);
			a = cdr(a);
		} else if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			for (p = car(a); CONSP(p); p = CDR(p))
				if (CONSP(CAR(p)) && pg_exits(car(CDR(CAR(p))), fenv, blocks, tags, depth + 1))
					return 1;
			a = cdr(a);
		}
		for (p = a; CONSP(p); p = CDR(p))
			if (pg_exits(CAR(p), fenv, blocks, tags, depth + 1))
				return 1;
		return 0;
	}
	m = mexpand(form, fenv);
	if (m != form)
		return pg_exits(m, fenv, blocks, tags, depth + 1);
	for (p = a; CONSP(p); p = CDR(p))
		if (pg_exits(CAR(p), fenv, blocks, tags, depth + 1))
			return 1;
	return 0;
}

static L pg_inner = ABSENT; /* the DOTIMES a %PAGED-SCOPE is lowering: not wrapped again */

/* (dotimes ...) -> (%paged-scope (FN...) (dotimes ...)) when it stores nothing, leaves only by its end and
 * calls paged functions FN...; ABSENT otherwise */
static L paged_scope_rewrite(fctx *c, L form)
{
	L calls = NIL, r;
	if (form == pg_inner) {
		pg_inner = ABSENT;
		return ABSENT;
	}
	if ((r = memo_get(form, 10)) != ABSENT)
		return r == NIL ? ABSENT : r;
	if (list_length(car(CDR(form))) > 2 || pg_exits(form, c->fenv, NIL, NIL, 0) ||
	    pg_walk(form, c->fenv, &calls, 0) || calls == NIL) {
		memo_put(form, 10, NIL);
		return ABSENT;
	}
	r = list3(cl_sym("%PAGED-SCOPE"), calls, form);
	memo_put(form, 10, r);
	return r;
}

/* ---- FLET and LABELS: lifted to functions of their own ------------------------------
 *
 * Each local function F becomes a fresh global function LF whose first parameters are the
 * enclosing function's variables F's body may read (CAPS), then F's own. The forms see F as a
 * local macro, (F a...) -> (LF g... a...), G the CAPS' values bound to fresh variables where the
 * FLET starts: nothing inside can shadow them. A LABELS function sees its siblings the same way.
 * Refused: a captured variable assigned in a body or in the forms (the lifted function has a copy),
 * and #'F (a local function is no value). */

static int tree_has_function_of(L x, L name)
{
	if (!CONSP(x))
		return 0;
	if (CAR(x) == S_QUOTE)
		return 0;
	if (CAR(x) == S_FUNCTION && car(CDR(x)) == name)
		return 1;
	for (; CONSP(x); x = CDR(x))
		if (tree_has_function_of(CAR(x), name))
			return 1;
	return 0;
}

static int lift_count = 0;

/* the local macros (NAME (&rest a) (list* 'LF 'g... a)) for the definitions DEFS lifted to LIFTED */
static L lift_macros(L defs, L lifted, L gs)
{
	L out = NIL, d, l, a = make_symbol("ARGS");
	for (d = defs, l = lifted; CONSP(d); d = CDR(d), l = CDR(l)) {
		/* (list* 'LF (append 'gs a)) */
		L body = list3(intern("LIST*"), list2(S_QUOTE, CAR(l)), list3(intern("APPEND"), list2(S_QUOTE, gs), a));
		out = cons(list3(CAR(CAR(d)), list2(S_REST, a), body), out);
	}
	return nreverse(out);
}

static L flet_lift(fctx *c, L form, int labels)
{
	L defs = car(CDR(form)), forms = CDR(CDR(form)), d, caps = NIL, gs = NIL, lifted = NIL, binds = NIL, p;
	var *v;
	L r = memo_get(form, 11);
	if (r != ABSENT)
		return r;
	for (d = defs; CONSP(d); d = CDR(d)) {
		if (!CONSP(CAR(d)) || !SYMBOLP(CAR(CAR(d))))
			ctil_error(form, "%s: a definition is (name lambda-list body...)", labels ? "LABELS" : "FLET");
		if (tree_has_function_of(forms, CAR(CAR(d))) ||
		    (labels && tree_has_function_of(defs, CAR(CAR(d)))))
			ctil_error(form, "#'%s: a local function is no value at run time", SYM_NAME(CAR(CAR(d))));
	}
	/* the captured variables: what any body may read of the enclosing function's, its own
	 * parameters aside (the innermost binding of a name only) */
	for (v = c->vars; v; v = v->next) {
		int shadowed = 0, used = 0;
		var *w;
		for (w = c->vars; w != v; w = w->next)
			if (w->sym == v->sym)
				shadowed = 1;
		if (shadowed)
			continue;
		for (d = defs; CONSP(d) && !used; d = CDR(d)) {
			L refs = lambda_refs(car(CDR(CAR(d))), CDR(CDR(CAR(d))), c->fenv);
			L q;
			for (q = refs; CONSP(q); q = CDR(q))
				if (CAR(q) == v->sym)
					used = 1;
		}
		if (!used)
			continue;
		for (d = defs; CONSP(d); d = CDR(d))
			if (body_assigns(CDR(CDR(CAR(d))), v->sym))
				ctil_error(form, "%s %s assigns %s of the function around it: a lifted function has a copy, not the variable",
					   labels ? "LABELS function" : "FLET function", SYM_NAME(CAR(CAR(d))), SYM_NAME(v->sym));
		if (body_assigns(forms, v->sym))
			ctil_error(form, "%s: %s is assigned while its local functions may read it: a lifted function has a copy",
				   labels ? "LABELS" : "FLET", SYM_NAME(v->sym));
		caps = cons(v->sym, caps);
	}
	for (p = caps; CONSP(p); p = CDR(p)) {
		L g = make_symbol(SYM_NAME(CAR(p)));
		gs = cons(g, gs);
		binds = cons(list2(g, CAR(p)), binds);
	}
	gs = nreverse(gs);
	binds = nreverse(binds);
	for (d = defs; CONSP(d); d = CDR(d))
		lifted = cons(make_symbol(fmt("%s/%s%d", SYM_NAME(CAR(CAR(d))), labels ? "LABELS" : "FLET", ++lift_count)), lifted);
	lifted = nreverse(lifted);
	{
		L l;
		for (d = defs, l = lifted; CONSP(d); d = CDR(d), l = CDR(l)) {
			L decls, body = parse_body(CDR(CDR(CAR(d))), &decls, NULL);
			L inner = cons(cons(intern("BLOCK"), cons(CAR(CAR(d)), body)), NIL);
			L params = append2(caps, car(CDR(CAR(d))));
			L def;
			if (labels) {
				/* the siblings, through fresh variables bound to the captured parameters */
				L igs = NIL, ibinds = NIL, q;
				for (q = caps; CONSP(q); q = CDR(q)) {
					L g = make_symbol(SYM_NAME(CAR(q)));
					igs = cons(g, igs);
					ibinds = cons(list2(g, CAR(q)), ibinds);
				}
				igs = nreverse(igs);
				inner = list1(list3(intern("LET"), nreverse(ibinds),
						    cons(intern("MACROLET"), cons(lift_macros(defs, lifted, igs), inner))));
			}
			def = cons(intern("%DEFUN"), cons(CAR(l), cons(params, append2(decls, inner))));
			OBJ_FILE(def) = OBJ_FILE(form);
			OBJ_LINE(def) = OBJ_LINE(form);
			eval(def, NIL, c->fenv);
		}
	}
	r = list3(intern("LET"), binds, cons(intern("MACROLET"), cons(lift_macros(defs, lifted, gs), forms)));
	OBJ_FILE(r) = OBJ_FILE(form);
	OBJ_LINE(r) = OBJ_LINE(form);
	memo_put(form, 11, r);
	return r;
}

/* ---- multiple values: a struct of their storage types ---------------------------------------
 *
 * (values a b ...) of two or more is an LT_MV: a C struct whose members v0, v1, ... have the values'
 * storage types (an integer its 64-bit class), named from them and defined once. Multiple values
 * pass through the tails of the forms that give them (LW_TAIL: progn, if, let, block and return-from,
 * a macro's expansion) and a function's result; anywhere else the first is taken (LW). */

typedef struct mvname {
	char *name;
	struct mvname *next;
} mvname;
static mvname *mv_names; /* the structs defined */

static const char *mv_struct(const lt *t)
{
	sbuf b = {0, 0, 0};
	char *name;
	mvname *p;
	int i;
	sb_add(&b, PFX "mv");
	for (i = 0; i < t->nv; i++) {
		const char *s = lt_ctype(t->vs[i]);
		sb_add(&b, "_");
		for (; *s; s++)
			if (isalnum((unsigned char)*s))
				sb_addn(&b, s, 1);
			else if (*s == '*')
				sb_add(&b, "p");
	}
	name = sb_take(&b);
	for (p = mv_names; p; p = p->next)
		if (!strcmp(p->name, name))
			return fmt("struct %s", name);
	p = ctil_alloc(sizeof *p);
	p->name = name;
	p->next = mv_names;
	mv_names = p;
	sb_printf(&structs_out, "struct %s {", name);
	for (i = 0; i < t->nv; i++)
		sb_printf(&structs_out, " %s v%d;", lt_ctype(t->vs[i]), i);
	sb_add(&structs_out, " };\n\n");
	return fmt("struct %s", name);
}

/* a value's type as a member of multiple values */
static lt *mv_member(lt *t)
{
	if (t->k == LT_NIL)
		return lt_k(LT_BOOL);
	if (t->k == LT_INT && t->bits <= 64)
		return lt_int(t->sgn, 64);
	return lt_storage(lt_clamp(t));
}

static cv lw_values(fctx *c, L form)
{
	int n, i;
	cv *v = lw_args(c, CDR(form), &n);
	lt *t = lt_new(LT_MV);
	sbuf b = {0, 0, 0};
	t->nv = n;
	t->vs = ctil_alloc(sizeof(lt *) * (size_t)n);
	for (i = 0; i < n; i++) {
		if (!v[i].t || v[i].t->k == LT_BOT)
			return CV("0", lt_k(LT_BOT));
		if (!v[i].e || v[i].t->k == LT_NONE || v[i].t->k == LT_STR || v[i].t->k == LT_MV)
			ctil_error(form, "value %d of VALUES has no run-time value", i + 1);
		t->vs[i] = mv_member(v[i].t);
	}
	sb_printf(&b, "((%s){", lt_ctype(t));
	for (i = 0; i < n; i++)
		sb_printf(&b, "%s%s", i ? ", " : "", conv(c, v[i], t->vs[i], form));
	sb_add(&b, "})");
	return CV(sb_take(&b), t);
}

/* (multiple-value-bind (v...) form body...): FORM's values in a temporary, each variable bound to
 * one, NIL past the last. A FLOOR or TRUNCATE of two integers gives the quotient and the remainder. */
static cv lw_mvb(fctx *c, L form, int want)
{
	L vars = car(CDR(form)), init = car(CDR(CDR(form))), body = CDR(CDR(CDR(form)));
	L g, binds = NIL, p, f2, m;
	cv v;
	var *tv;
	int i;
	if (CONSP(init) && (sym_is(CAR(init), NV(FLOOR)) || sym_is(CAR(init), NV(TRUNCATE))) &&
	    SYM_HOME(CAR(init)) == pkg_cl && list_length(CDR(init)) == 2 && list_length(vars) > 1) {
		L r = memo_get(init, 12);
		if (r == ABSENT) {
			L x = make_symbol("X"), y = make_symbol("Y");
			r = list3(intern("LET"), list2(list2(x, car(CDR(init))), list2(y, car(CDR(CDR(init))))),
				  list3(intern("VALUES"), list3(CAR(init), x, y),
					list3(intern(sym_is(CAR(init), NV(FLOOR)) ? "MOD" : "REM"), x, y)));
			OBJ_FILE(r) = OBJ_FILE(init);
			OBJ_LINE(r) = OBJ_LINE(init);
			memo_put(init, 12, r);
		}
		init = r;
	}
	c->mv_ok = 1;
	v = lw(c, init, 1);
	m = memo_get(form, 2);
	if (m == ABSENT) {
		g = make_symbol("VALUES");
		for (p = vars, i = 0; CONSP(p); p = CDR(p), i++)
			binds = cons(list2(CAR(p), list3(intern("%MV-REF"), g, mk_int64(i))), binds);
		f2 = cons(intern("LET"), cons(nreverse(binds), body));
		OBJ_FILE(f2) = OBJ_FILE(form);
		OBJ_LINE(f2) = OBJ_LINE(form);
		m = cons(g, f2);
		memo_put(form, 2, m);
	}
	g = CAR(m);
	f2 = CDR(m);
	var *saved = c->vars;
	if (v.t->k == LT_BOT || !v.e || v.t->k == LT_NONE) {
		/* not known yet (a callee's result in a fixpoint), or no value: the variables unknown */
		tv = bind_local(c, g, lt_k(LT_BOT), 1, form);
		tv->c = "0";
	} else {
		char *t = newtmp(c, "mv");
		v = materialise(c, v);
		emit(c, "%s %s = %s;", lt_ctype(v.t), t, v.e);
		tv = bind_local(c, g, v.t, 1, form);
		tv->c = t;
	}
	{
		cv r = lw_tail(c, f2, want);
		c->vars = saved;
		return r;
	}
}

/* (%mv-ref g k): value K of the multiple values LW_MVB keeps in G */
static cv lw_mv_ref(fctx *c, L form)
{
	var *v = find_var(c, car(CDR(form)));
	int k = (int)iv_to_i64(INT_IV(car(CDR(CDR(form)))));
	if (!v)
		ctil_error(form, "%%MV-REF outside its MULTIPLE-VALUE-BIND");
	if (v->t->k == LT_BOT)
		return CV("0", lt_k(LT_BOT));
	if (v->t->k != LT_MV)
		return k == 0 ? CV(v->c, v->t) : CV("0", lt_k(LT_NIL));
	if (k >= v->t->nv)
		return CV("0", lt_k(LT_NIL));
	return CV(fmt("(%s).v%d", v->c, k), v->t->vs[k]);
}

/* (make-array N :element-type 'T [:initial-element K]) at run time: a local array of N elements of an integer or
 * float type T, its storage in the C block of the form and its value a pointer to it (docs/lisp.md, "Local
 * arrays"). A constant N gives a fixed array; another N a C99 variable-length array, whose size is kept in a
 * constant of its own (the bound of each index check and of LENGTH) and checked at run time: 1 to
 * LOCAL_ARRAY_MAX bytes, a trap else, as the stack is not the heap. K is a constant, 0 when not given. The array
 * must not leave its function: a function that returns it is refused. */
#define LOCAL_ARRAY_MAX 65536
static cv lw_local_array(fctx *c, L form)
{
	L a = CDR(form), k, d = car(CDR(form));
	L ety = ABSENT, init = ABSENT;
	int n = -1;
	iv kv;
	lt *t;
	char *name, *size = NULL;
	if (CONSP(d) && CAR(d) != S_QUOTE) {
		if (CDR(d) != NIL || !const_small(c, CAR(d), &n))
			ctil_error(form, "MAKE-ARRAY at run time makes a one-dimensional array: a size, or a list of one "
			                 "constant size");
	} else if (!const_small(c, d, &n))
		n = -1;
	for (k = CDR(a); CONSP(k) && CONSP(CDR(k)); k = CDR(CDR(k))) {
		if (kw_is(CAR(k), NV(k_ELEMENT_TYPE)))
			ety = car(CDR(k));
		else if (kw_is(CAR(k), NV(k_INITIAL_ELEMENT)))
			init = car(CDR(k));
		else
			ctil_error(form, "MAKE-ARRAY at run time takes :element-type and :initial-element alone");
	}
	if (CONSP(k))
		ctil_error(form, "MAKE-ARRAY: a keyword without its value");
	if (!(CONSP(ety) && CAR(ety) == S_QUOTE))
		ctil_error(form, "MAKE-ARRAY at run time needs a quoted :element-type");
	t = lt_new(LT_ARRAY);
	t->elem = lt_parse(car(CDR(ety)), form);
	if (!t->elem || (t->elem->k != LT_INT && t->elem->k != LT_F32 && t->elem->k != LT_F64))
		ctil_error(form, "a local array's elements are integers or floats");
	t->local = 1;
	name = newtmp(c, "la");
	if (n >= 0) {
		if (n < 1 || (long)n * (long)sizeof(uint64_t) > LOCAL_ARRAY_MAX * 8L)
			ctil_error(form, "a local array has 1 to %d bytes: %d elements", LOCAL_ARRAY_MAX, n);
		t->n = n;
	} else {
		cv sz = lw(c, d, 1);
		need_int(sz, form);
		t->n = -1;
		t->ne = fmt("%s_n", name);
		emit(c, "const int64_t %s = (int64_t)%s;", t->ne, to_dom(sz, 1, form));
		emit(c, "if (%s < 1 || %s > %d / (int64_t)sizeof(%s)) " PFX "trap(\"local array size\", %s);", t->ne, t->ne,
		     LOCAL_ARRAY_MAX, lt_ctype(t->elem), where(form));
		size = t->ne;
	}
	if (size) {
		emit(c, "%s %s[%s];", lt_ctype(t->elem), name, size);
		if (init == ABSENT || (const_int(c, init, &kv) && !iv_sign(kv)))
			emit(c, "memset(%s, 0, sizeof %s);", name, name);
	} else if (init == ABSENT || (const_int(c, init, &kv) && !iv_sign(kv)))
		emit(c, "%s %s[%d] = {0};", lt_ctype(t->elem), name, n);
	else
		emit(c, "%s %s[%d];", lt_ctype(t->elem), name, n);
	if (init != ABSENT && !(const_int(c, init, &kv) && !iv_sign(kv))) {
		cv iv0;
		if (!const_int(c, init, &kv) && KIND(init) != K_FLT)
			ctil_error(form, "MAKE-ARRAY at run time needs a constant :initial-element");
		iv0 = lw(c, init, 1);
		emit(c, "for (int64_t %s_i = 0; %s_i < (int64_t)(sizeof %s / sizeof %s[0]); %s_i++) %s[%s_i] = %s;", name,
		     name, name, name, name, name, name, conv(c, iv0, t->elem, form));
	}
	return CV(name, t);
}

/* ---- the console's text (docs/ctil.md, "Text") ----------------------------------------------------------
 * A run of output forms in a body (FORMAT T with a constant control string, WRITE-STRING, WRITE-LINE,
 * WRITE-CHAR, PRINC, TERPRI, FRESH-LINE, and the calls of the hosts that core's TEXT-HOSTS names, by their
 * reference bodies) becomes one form: a byte buffer on the stack, sized here from the constant text and the most
 * bytes that each directive can write; the constant text joined here and copied in once; each integer directive
 * the form that core's %TEXT-DIRECTIVE gives for it (its meaning, or what the solver found for it); and one
 * HOST-WRITE-BUF at the end. A run of constant text alone is one HOST-WRITE-BUF of a literal. What the lowering
 * cannot write is refused with the directive's name. */

#define TEXT_SEG 4096 /* the most bytes of a buffer: past them the buffer is written, and used again */

typedef struct {
	L buf, at;   /* the buffer's and the index's variables */
	L stmts;     /* the statements, reversed */
	sbuf k;      /* constant text not yet put in */
	long seg;    /* the bytes this segment of the buffer may hold */
	long bound;  /* the buffer's size: the largest segment */
	int any;     /* a piece that is not constant: the buffer is needed */
	L frames;    /* the scopes of tb_args, innermost first: (bindings . statements before) */
	L form;      /* for messages */
} tbuild;

static L text_sym(const char *name)
{
	L s = intern_n(name, strlen(name));
	return s;
}

static void tb_stmt(tbuild *b, L s) { b->stmts = cons(s, b->stmts); }

/* the bytes of the next piece: a segment that would pass TEXT_SEG is written first */
static void tb_room(tbuild *b, long need)
{
	if (b->seg + need > TEXT_SEG && b->seg > 0) {
		tb_stmt(b, list3(text_sym("%TEXT-WRITE"), b->buf, b->at));
		tb_stmt(b, list3(text_sym("SETQ"), b->at, mk_int64(0)));
		b->seg = 0;
	}
	b->seg += need;
	if (b->seg > b->bound)
		b->bound = b->seg;
}

/* the constant text gathered so far: into the buffer, or, with no piece that needs one, kept for a literal */
static void tb_put_const(tbuild *b)
{
	L s;
	if (b->k.n == 0)
		return;
	s = mk_str(b->k.p, b->k.n);
	if ((long)b->k.n > TEXT_SEG / 2) {
		/* long text: written from its literal, after what the buffer holds */
		if (b->seg > 0) {
			tb_stmt(b, list3(text_sym("%TEXT-WRITE"), b->buf, b->at));
			tb_stmt(b, list3(text_sym("SETQ"), b->at, mk_int64(0)));
			b->seg = 0;
		}
		tb_stmt(b, list2(text_sym("%TEXT-LIT"), s));
	} else {
		tb_room(b, (long)b->k.n);
		tb_stmt(b, list3(text_sym("SETQ"), b->at, list4(text_sym("%TEXT-CONST"), b->buf, b->at, s)));
	}
	b->k.n = 0;
}

static void tb_var(tbuild *b, long need)
{
	b->any = 1;
	tb_put_const(b);
	tb_room(b, need);
}

/* the most bytes of an integer in BASE: its digits of 64 bits and a sign, and 8 that a word form may write past
   them */
static long text_digits(int base)
{
	long d = 0;
	uint64_t m = UINT64_MAX;
	while (m) {
		d++;
		m /= (uint64_t)base;
	}
	return d + 1 + 8;
}

/* ---- an argument that may print: the run's text before it is written first, so that the order stays */

static L text_quiet_memo = ABSENT; /* function symbol -> T (never prints) or NIL (may print) */

static int text_quiet(L form, L fenv, L *seen, int depth);

static int text_quiet_list(L forms, L fenv, L *seen, int depth)
{
	for (; CONSP(forms); forms = CDR(forms))
		if (!text_quiet(CAR(forms), fenv, seen, depth))
			return 0;
	return 1;
}

static int text_quiet(L form, L fenv, L *seen, int depth)
{
	static const char *const out[] = {"WRITE-STRING", "WRITE-LINE", "WRITE-CHAR", "TERPRI", "FRESH-LINE", "PRINC",
	                                  "PRIN1", "PRINT", "PPRINT", "WRITE", "FORMAT", "WRITE-BYTE", "WRITE-SEQUENCE",
	                                  "FINISH-OUTPUT", "FORCE-OUTPUT", NULL};
	static nview out_nv[sizeof out / sizeof *out];
	L op, a, m;
	nview nv = NV_NONE;
	int found;
	if (!CONSP(form))
		return 1;
	if (depth > 2000)
		return 0;
	op = CAR(form);
	a = CDR(form);
	if (!SYMBOLP(op))
		return text_quiet_list(form, fenv, seen, depth + 1);
	nv = SYM_NV(op);
	if (op == S_QUOTE || op == S_FUNCTION || op == S_DECLARE || NV_EQ(nv, NV(GO)))
		return 1;
	if (SYM_HOME(op) == pkg_cl && nv_member(nv, out, out_nv))
		return 0;
	if (text_host_p(op))
		return 0;
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (NV_EQ(nv, NV(LET)) || NV_EQ(nv, NV(LET_star))) {
			L bl;
			for (bl = car(a); CONSP(bl); bl = CDR(bl))
				if (CONSP(CAR(bl)) && !text_quiet(car(CDR(CAR(bl))), fenv, seen, depth + 1))
					return 0;
			return text_quiet_list(cdr(a), fenv, seen, depth + 1);
		}
		if (NV_EQ(nv, NV(MACROLET)))
			return text_quiet_list(cdr(a), fenv_add_macrolet(car(a), fenv), seen, depth + 1);
		if (NV_EQ(nv, NV(BLOCK)) || NV_EQ(nv, NV(RETURN_FROM)) || NV_EQ(nv, NV(THE)) || NV_EQ(nv, NV(EVAL_WHEN)))
			return text_quiet_list(cdr(a), fenv, seen, depth + 1);
		return text_quiet_list(a, fenv, seen, depth + 1);
	}
	m = mexpand(form, fenv);
	if (m != form)
		return text_quiet(m, fenv, seen, depth + 1);
	/* a function or a host's reference body: walked once; a cycle counts as quiet, as the whole walk decides */
	if ((SYM_FLAGS(op) & SF_FBOUND) && KIND(SYM_FN(op)) == K_FN) {
		L v = hash_get(text_quiet_memo, op, &found);
		if (found && v == NIL)
			return 0;
		if (!found && !vf_memq(op, *seen)) {
			L fn = SYM_FN(op);
			*seen = cons(op, *seen);
			if (!text_quiet_list(parse_body(FN_BODY(fn), NULL, NULL), FN_FENV(fn), seen, depth + 1))
				return 0;
		}
	}
	return text_quiet_list(a, fenv, seen, depth + 1);
}

/* FORM cannot print: each function that the walk went into is then quiet too */
static int text_arg_quiet(L form)
{
	L seen = NIL, p;
	int q;
	if (!CONSP(form))
		return 1;
	if (text_quiet_memo == ABSENT) {
		gc_root(&text_quiet_memo);
		text_quiet_memo = mk_hash(0);
	}
	q = text_quiet(form, NIL, &seen, 0);
	for (p = seen; CONSP(p); p = CDR(p))
		if (q)
			hash_put(text_quiet_memo, CAR(p), T);
	if (!q && CONSP(form) && SYMBOLP(CAR(form)))
		hash_put(text_quiet_memo, CAR(form), NIL);
	return q;
}

/* a form whose arguments ARGS may print: what the run holds is written, then each argument that is not a literal
   is bound to a temporary in its order (as the call evaluates them all before it prints); the rest of the run is
   in the binding's scope. The arguments to use, or ARGS when each is quiet. */
static L tb_args(tbuild *b, L args)
{
	L p, out = NIL, binds = NIL;
	for (p = args; CONSP(p); p = CDR(p))
		if (!text_arg_quiet(CAR(p)))
			break;
	if (!CONSP(p))
		return args;
	b->any = 1;
	tb_put_const(b);
	if (b->seg > 0) {
		tb_stmt(b, list3(text_sym("%TEXT-WRITE"), b->buf, b->at));
		tb_stmt(b, list3(text_sym("SETQ"), b->at, mk_int64(0)));
		b->seg = 0;
	}
	for (p = args; CONSP(p); p = CDR(p)) {
		L x = CAR(p), t;
		if (!CONSP(x) && !SYMBOLP(x)) {
			out = cons(x, out);
			continue;
		}
		if (SYMBOLP(x) && (x == NIL || x == T || (SYM_FLAGS(x) & SF_CONST))) {
			out = cons(x, out);
			continue;
		}
		t = make_symbol("TEXT-ARG");
		if (CONSP(x) && sym_is(CAR(x), NV(CODE_CHAR)) && CONSP(CDR(x))) {
			binds = cons(list2(t, car(CDR(x))), binds);
			out = cons(list2(CAR(x), t), out);
		} else {
			binds = cons(list2(t, x), binds);
			out = cons(t, out);
		}
	}
	b->frames = cons(cons(nreverse(binds), b->stmts), b->frames);
	b->stmts = NIL;
	return nreverse(out);
}

/* the scopes that tb_args opened, closed around the statements */
static void tb_close(tbuild *b)
{
	for (; CONSP(b->frames); b->frames = CDR(b->frames)) {
		L fr = CAR(b->frames);
		b->stmts = cons(cons(text_sym("LET"), cons(CAR(fr), nreverse(b->stmts))), CDR(fr));
	}
}

static void tb_int(tbuild *b, L x, int base, L mincol, long mincol_max, int pad)
{
	L f, kind;
	long need = text_digits(base);
	if (mincol_max > need - 8)
		need = mincol_max + 8;
	tb_var(b, need);
	kind = intern(base == 10 ? ":D" : base == 16 ? ":X" : base == 8 ? ":O" : base == 2 ? ":B" : ":R");
	{
		L hs = sym_in("CORE", "%TEXT-DIRECTIVE");
		if (hs == ABSENT || !(SYM_FLAGS(hs) & SF_FBOUND))
			ctil_error(b->form, "text at run time needs core's %%TEXT-DIRECTIVE (src/core/console.lisp)");
		f = apply_fn(SYM_FN(hs), cons(kind, cons(x, cons(mk_int64(base), cons(mincol, cons(mk_int64(pad),
		                                                                         list2(b->buf, b->at)))))));
	}
	tb_stmt(b, list3(text_sym("SETQ"), b->at, f));
}

static void tb_char(tbuild *b, L cf)
{
	if (KIND(cf) == K_CHR) {
		char ch = (char)(CHR_CODE(cf) & 0xFF);
		sb_addn(&b->k, &ch, 1);
		return;
	}
	if (CONSP(cf) && sym_is(CAR(cf), NV(CODE_CHAR)) && CONSP(CDR(cf)))
		cf = car(CDR(cf));
	else
		ctil_error(b->form, "a character at run time is a literal or (code-char N): %s", print_to_string(cf, 1));
	tb_var(b, 1);
	tb_stmt(b, list3(text_sym("SETQ"), b->at, list4(text_sym("%TEXT-BYTE"), b->buf, b->at, cf)));
}

/* ~A, PRINC, WRITE-STRING of a form: a literal string is constant text; else %TEXT-A decides by its type (a
   string: what the buffer holds written, then the string; an integer: its decimal digits) */
static void tb_a(tbuild *b, L x)
{
	if (KIND(x) == K_STR) {
		sb_addn(&b->k, STR_P(x), STR_N(x));
		return;
	}
	if (KIND(x) == K_CHR) {
		tb_char(b, x);
		return;
	}
	tb_var(b, text_digits(10));
	tb_stmt(b, list3(text_sym("SETQ"), b->at, list4(text_sym("%TEXT-A"), b->buf, b->at, x)));
}

static void tb_fresh(tbuild *b)
{
	tb_var(b, 1);
	tb_stmt(b, list3(text_sym("SETQ"), b->at, list3(text_sym("%TEXT-FRESH"), b->buf, b->at)));
}

/* a FORMAT parameter: an integer, 'c, V (the next argument), or none (DFLT) */
static L text_param(tbuild *b, const char **pp, L *args, long dflt, long *maxv, int *isv)
{
	const char *p = *pp;
	*isv = 0;
	if (*p == 'v' || *p == 'V') {
		if (!CONSP(*args))
			ctil_error(b->form, "FORMAT: ~V with no argument left");
		*pp = p + 1;
		*isv = 1;
		*maxv = 255;
		{
			L a = CAR(*args);
			*args = CDR(*args);
			return list3(text_sym("%TEXT-WIDTH"), a, mk_int64(255));
		}
	}
	if (*p == '\'') {
		if (!p[1])
			ctil_error(b->form, "FORMAT: ' at the end of the control string");
		*pp = p + 2;
		*maxv = (unsigned char)p[1];
		return mk_int64((unsigned char)p[1]);
	}
	if ((*p >= '0' && *p <= '9') || *p == '-' || *p == '+') {
		long v = strtol(p, (char **)pp, 10);
		if (v < 0)
			ctil_error(b->form, "FORMAT: a negative parameter at run time");
		*maxv = v;
		return mk_int64(v);
	}
	*maxv = dflt;
	return mk_int64(dflt);
}

static void tb_format(tbuild *b, L ctrl, L args)
{
	const char *p = STR_P(ctrl), *end = p + STR_N(ctrl);
	while (p < end) {
		L prm[3];
		long mx[3] = {0, 0, 0};
		int isv[3] = {0, 0, 0}, np = 0, colon = 0, at = 0;
		char d;
		if (*p != '~') {
			const char *q = p;
			while (q < end && *q != '~')
				q++;
			sb_addn(&b->k, p, (size_t)(q - p));
			p = q;
			continue;
		}
		p++;
		/* parameters: up to three, comma separated */
		for (;;) {
			if (np < 3 && (*p == 'v' || *p == 'V' || *p == '\'' || (*p >= '0' && *p <= '9') || *p == '-' || *p == '+'))
				prm[np] = text_param(b, &p, &args, 0, &mx[np], &isv[np]), np++;
			else if (np < 3 && *p == ',')
				prm[np] = ABSENT, np++;
			if (*p == ',') {
				p++;
				if (np == 0)
					prm[np++] = ABSENT;
				continue;
			}
			break;
		}
		while (*p == ':' || *p == '@') {
			if (*p == ':')
				colon = 1;
			else
				at = 1;
			p++;
		}
		if (p >= end)
			ctil_error(b->form, "FORMAT: the control string ends in a directive");
		d = (char)toupper((unsigned char)*p++);
		if (colon || at)
			ctil_error(b->form, "FORMAT: ~%s%s%c is not lowered at run time", colon ? ":" : "", at ? "@" : "", d);
		switch (d) {
		case '~':
			sb_add(&b->k, "~");
			break;
		case '%':
			sb_add(&b->k, "\n");
			break;
		case '&':
			tb_fresh(b);
			break;
		case '\n':
			while (p < end && (*p == ' ' || *p == '\t'))
				p++;
			break;
		case 'A':
			if (np)
				ctil_error(b->form, "FORMAT: ~A with parameters is not lowered at run time");
			if (!CONSP(args))
				ctil_error(b->form, "FORMAT: ~A with no argument left");
			tb_a(b, CAR(args));
			args = CDR(args);
			break;
		case 'C':
			if (!CONSP(args))
				ctil_error(b->form, "FORMAT: ~C with no argument left");
			tb_char(b, CAR(args));
			args = CDR(args);
			break;
		case 'D': case 'X': case 'O': case 'B': case 'R': {
			int base = d == 'D' ? 10 : d == 'X' ? 16 : d == 'O' ? 8 : d == 'B' ? 2 : 0, k = 0;
			L mincol, padc;
			long mmax, pad;
			if (d == 'R') {
				if (np < 1 || prm[0] == ABSENT || isv[0] || mx[0] < 2 || mx[0] > 36)
					ctil_error(b->form, "FORMAT: ~R at run time needs a constant base of 2 to 36");
				base = (int)mx[0];
				k = 1;
			}
			mincol = np > k && prm[k] != ABSENT ? prm[k] : mk_int64(0);
			mmax = np > k && prm[k] != ABSENT ? mx[k] : 0;
			padc = np > k + 1 && prm[k + 1] != ABSENT ? prm[k + 1] : ABSENT;
			if (padc != ABSENT && isv[k + 1])
				ctil_error(b->form, "FORMAT: a ~V pad character is not lowered at run time");
			pad = padc != ABSENT ? mx[k + 1] : ' ';
			if (np > k + 2)
				ctil_error(b->form, "FORMAT: ~%c's comma parameters are not lowered at run time", d);
			if (!CONSP(args))
				ctil_error(b->form, "FORMAT: ~%c with no argument left", d);
			tb_int(b, CAR(args), base, mincol, mmax, (int)pad);
			args = CDR(args);
			break;
		}
		default:
			ctil_error(b->form, "FORMAT: ~%c is not lowered at run time", d);
		}
	}
	if (args != NIL)
		ctil_error(b->form, "FORMAT: more arguments than the control string takes");
}

/* T for the standard output: no stream given, T, or *STANDARD-OUTPUT* */
static int text_stdout(L s) { return s == ABSENT || s == T || sym_is(s, NV(star_STANDARD_OUTPUT_star)); }

static int text_cl(L op, nview name) { return SYMBOLP(op) && NV_EQ(SYM_NV(op), name) && SYM_HOME(op) == pkg_cl; }

static L *text_host_tab;
static size_t text_host_cap;
static L text_host_sym = ABSENT, text_host_head = ABSENT;
static int text_host_rooted;

static void text_host_mark(void)
{
	size_t i;
	gc_mark(text_host_sym);
	gc_mark(text_host_head);
	for (i = 0; i < text_host_cap; i++)
		if (text_host_tab[i] != ABSENT)
			gc_mark(text_host_tab[i]);
}

static int text_host_p(L op)
{
	L head, l;
	size_t mask, s;
	if (!SYMBOLP(op))
		return 0;
	if (text_host_sym == ABSENT) {
		text_host_sym = sym_in("CORE", "*CTIL-TEXT-HOSTS*");
		if (text_host_sym == ABSENT)
			return 0;
	}
	if (!(SYM_FLAGS(text_host_sym) & SF_BOUND))
		return 0;
	head = SYM_VALUE(text_host_sym);
	if (!CONSP(head))
		return 0;
	if (head != text_host_head) {
		size_t n = 0, cap = 32, i;
		for (l = head; CONSP(l); l = CDR(l))
			n++;
		while (cap < n * 2 + 8)
			cap *= 2;
		if (cap > text_host_cap) {
			free(text_host_tab);
			text_host_tab = malloc(cap * sizeof *text_host_tab);
			if (!text_host_tab) {
				fputs("ctil: out of memory\n", stderr);
				exit(2);
			}
			text_host_cap = cap;
		}
		for (i = 0; i < text_host_cap; i++)
			text_host_tab[i] = ABSENT;
		mask = text_host_cap - 1;
		for (l = head; CONSP(l); l = CDR(l)) {
			L k = CAR(l);
			s = sym_hash_l(k) & mask;
			while (text_host_tab[s] != ABSENT && text_host_tab[s] != k)
				s = (s + 1) & mask;
			text_host_tab[s] = k;
		}
		text_host_head = head;
		if (!text_host_rooted) {
			text_host_rooted = 1;
			gc_root_fn(text_host_mark);
		}
	}
	mask = text_host_cap - 1;
	s = sym_hash_l(op) & mask;
	for (;;) {
		L k = text_host_tab[s];
		if (k == ABSENT)
			return 0;
		if (k == op)
			return 1;
		s = (s + 1) & mask;
	}
}

/* an output form that a run takes: 1 */
static int text_form_p(L f)
{
	L op;
	if (!CONSP(f) || !SYMBOLP(CAR(f)))
		return 0;
	op = CAR(f);
	if (text_cl(op, NV(FORMAT)))
		return car(CDR(f)) == T && CONSP(CDR(f)) && CONSP(CDR(CDR(f))) && KIND(car(CDR(CDR(f)))) == K_STR;
	if (text_cl(op, NV(WRITE_STRING)) || text_cl(op, NV(WRITE_LINE)) || text_cl(op, NV(WRITE_CHAR)) ||
	    text_cl(op, NV(PRINC)))
		return CONSP(CDR(f)) && (CDR(CDR(f)) == NIL || (text_stdout(car(CDR(CDR(f)))) && CDR(CDR(CDR(f))) == NIL));
	if (text_cl(op, NV(TERPRI)) || text_cl(op, NV(FRESH_LINE)))
		return CDR(f) == NIL || (text_stdout(car(CDR(f))) && CDR(CDR(f)) == NIL);
	return text_host_p(op);
}

/* TREE with each symbol that ALIST names replaced by its value (a fresh copy where it changes) */
static L sublis_simple(L alist, L tree)
{
	L a;
	if (SYMBOLP(tree)) {
		for (a = alist; CONSP(a); a = CDR(a))
			if (CAR(CAR(a)) == tree)
				return CDR(CAR(a));
		return tree;
	}
	if (!CONSP(tree))
		return tree;
	if (CAR(tree) == S_QUOTE)
		return tree;
	{
		L h = sublis_simple(alist, CAR(tree)), d = sublis_simple(alist, CDR(tree));
		return h == CAR(tree) && d == CDR(tree) ? tree : cons(h, d);
	}
}

/* a text host's call as its reference body: the body's first form, each parameter by its argument (each
   parameter is read once in such a body) */
static L text_host_body(L f)
{
	L fn = SYM_FN(CAR(f)), body = FN_BODY(fn), ps = FN_PARAMS(fn), as = CDR(f), alist = NIL;
	for (; CONSP(ps) && CONSP(as); ps = CDR(ps), as = CDR(as))
		alist = cons(cons(CAR(ps), CAR(as)), alist);
	if (CONSP(ps) || CONSP(as))
		ctil_error(f, "host function %s takes %d arguments", SYM_NAME(CAR(f)), list_length(FN_PARAMS(fn)));
	for (;;) {
		while (CONSP(body) && CONSP(CAR(body)) && sym_is(CAR(CAR(body)), NV(DECLARE)))
			body = CDR(body);
		/* the function's own BLOCKs, around its body */
		if (CONSP(body) && CONSP(CAR(body)) && sym_is(CAR(CAR(body)), NV(BLOCK)) && car(CDR(CAR(body))) == CAR(f))
			body = CDR(CDR(CAR(body)));
		else
			break;
	}
	if (!text_form_p(car(body)))
		ctil_error(f, "a text host's reference body starts with an output form: %s", print_to_string(car(body), 1));
	return sublis_simple(alist, car(body));
}

static void tb_form(tbuild *b, L f)
{
	L op = CAR(f), a = CDR(f);
	b->form = f;
	if (text_host_p(op)) {
		tb_form(b, text_host_body(f));
		return;
	}
	if (text_cl(op, NV(FORMAT)))
		tb_format(b, car(CDR(a)), tb_args(b, CDR(CDR(a))));
	else if (text_cl(op, NV(WRITE_STRING)) || text_cl(op, NV(PRINC)))
		tb_a(b, car(tb_args(b, list1(car(a)))));
	else if (text_cl(op, NV(WRITE_LINE))) {
		tb_a(b, car(tb_args(b, list1(car(a)))));
		sb_add(&b->k, "\n");
	} else if (text_cl(op, NV(WRITE_CHAR)))
		tb_char(b, car(tb_args(b, list1(car(a)))));
	else if (text_cl(op, NV(TERPRI)))
		sb_add(&b->k, "\n");
	else if (text_cl(op, NV(FRESH_LINE)))
		tb_fresh(b);
	else
		ctil_error(f, "not an output form");
}

/* the form of a run of output forms FORMS */
static L text_rewrite(L forms)
{
	tbuild b;
	L f, body;
	memset(&b, 0, sizeof b);
	b.buf = make_symbol("TEXT-BUF");
	b.at = make_symbol("TEXT-AT");
	for (f = forms; CONSP(f); f = CDR(f))
		tb_form(&b, CAR(f));
	if (!b.any) {
		/* constant text alone: its literals */
		if (b.k.n)
			tb_stmt(&b, list2(text_sym("%TEXT-LIT"), mk_str(b.k.p, b.k.n)));
		free(b.k.p);
		tb_close(&b);
		return cons(text_sym("PROGN"), nreverse(b.stmts));
	}
	tb_put_const(&b);
	free(b.k.p);
	/* the buffer's size, one of 4 classes: each function that a directive's form calls with the buffer is then
	   specialised for 4 sizes at most, not for each run's own */
	{
		static const long cls[] = {64, 256, 1024, TEXT_SEG};
		int i;
		for (i = 0; i < 4; i++)
			if (b.bound <= cls[i]) {
				b.bound = cls[i];
				break;
			}
	}
	tb_stmt(&b, list3(text_sym("%TEXT-WRITE"), b.buf, b.at));
	tb_close(&b);
	body = nreverse(b.stmts);
	return cons(text_sym("LET"),
	            cons(list2(list2(b.buf, list2(text_sym("%TEXT-BUFFER"), mk_int64(b.bound > 0 ? b.bound : 1))),
	                       list2(b.at, mk_int64(0))),
	                 cons(list2(text_sym("DECLARE"),
	                            list3(text_sym("TYPE"), list2(text_sym("UNSIGNED-BYTE"), mk_int64(32)), b.at)),
	                      body)));
}

/* the primitives of a run's form (text_rewrite) */
static char *text_host_c(const char *name) { return mangle(PFX "host_", make_symbol(name)); }

static cv lw_text_prim(fctx *c, L form, const char *n, nview nv, int *handled)
{
	L a = CDR(form);
	*handled = 1;
	if (NV_EQ(nv, NV(pct_TEXT_BUFFER))) {
		int k;
		lt *t;
		char *name;
		if (!const_small(c, car(a), &k) || k < 1)
			ctil_error(form, "%%TEXT-BUFFER needs a constant size");
		t = lt_new(LT_ARRAY);
		t->elem = lt_int(0, 8);
		t->n = k;
		t->local = 1;
		name = newtmp(c, "tb");
		emit(c, "uint8_t %s[%d];", name, k);
		return CV(name, t);
	}
	if (NV_EQ(nv, NV(pct_TEXT_LIT))) {
		L s = car(a);
		emit(c, "%s(%s, %zu);", text_host_c("WRITE-BUF"), c_string(s), (size_t)STR_N(s));
		return CV(NULL, lt_k(LT_NONE));
	}
	if (NV_EQ(nv, NV(pct_TEXT_WRITE))) {
		/* an empty buffer is not written: a run whose pieces were all strings written from their own storage */
		cv b = lw(c, car(a), 1), at = lw(c, car(CDR(a)), 1);
		emit(c, "if (%s) %s((const char *)(%s), (uint32_t)(%s));", at.e, text_host_c("WRITE-BUF"), b.e, at.e);
		return CV(NULL, lt_k(LT_NONE));
	}
	if (NV_EQ(nv, NV(pct_TEXT_CONST))) {
		cv b = lw(c, car(a), 1), at = lw(c, car(CDR(a)), 1);
		L s = car(CDR(CDR(a)));
		emit(c, "memcpy((%s) + (%s), %s, %zu);", b.e, at.e, c_string(s), (size_t)STR_N(s));
		return CV(fmt("((uint32_t)(%s + %zu))", at.e, (size_t)STR_N(s)), lt_int(0, 32));
	}
	if (NV_EQ(nv, NV(pct_TEXT_BYTE))) {
		cv b = lw(c, car(a), 1), at = lw(c, car(CDR(a)), 1), x = lw(c, car(CDR(CDR(a))), 1);
		need_int(x, form);
		emit(c, "(%s)[%s] = CTIL_EXEC_BYTE(%s);", b.e, at.e, to_dom(x, 0, form));
		return CV(fmt("((uint32_t)(%s + 1))", at.e), lt_int(0, 32));
	}
	if (NV_EQ(nv, NV(pct_TEXT_CODE))) {
		/* an ASCII byte as the kit's own text has it: a value, which an ordinary store writes at an index it checks */
		cv x = lw(c, car(a), 1);
		need_int(x, form);
		if (x.t->k != LT_INT || x.t->sgn || x.t->bits > 8)
			ctil_error(form, "%%TEXT-CODE needs an unsigned byte");
		return CV(fmt("CTIL_EXEC_BYTE(%s)", x.e), lt_int(0, 8));
	}
	if (NV_EQ(nv, NV(pct_TEXT_FRESH))) {
		cv b = lw(c, car(a), 1), at = lw(c, car(CDR(a)), 1);
		char *r = newtmp(c, "ta");
		emit(c, "uint32_t %s = %s;", r, at.e);
		emit(c, "if (%s == 0) %s(); else if ((%s)[%s - 1] != (uint8_t)'\\n') (%s)[%s++] = (uint8_t)'\\n';", r,
		     text_host_c("FRESH-LINE"), b.e, r, b.e, r);
		return CV(r, lt_int(0, 32));
	}
	if (NV_EQ(nv, NV(pct_TEXT_WIDTH))) {
		cv v = materialise(c, lw(c, car(a), 1));
		int mx;
		need_int(v, form);
		if (!const_small(c, car(CDR(a)), &mx))
			ctil_error(form, "%%TEXT-WIDTH needs a constant bound");
		/* a width whose type cannot pass the bound needs no check */
		if (v.t->k != LT_INT || v.t->sgn || v.t->bits > 63 || ((uint64_t)1 << v.t->bits) - 1 > (uint64_t)mx)
			emit(c, "if ((uint64_t)(%s) > %d) " PFX "trap(\"format: a ~V width above %d\", %s);", to_dom(v, 0, form),
			     mx, mx, where(form));
		return CV(fmt("((uint32_t)(%s))", to_dom(v, 0, form)), lt_int(0, 32));
	}
	if (NV_EQ(nv, NV(pct_TEXT_A))) {
		cv b = lw(c, car(a), 1), at = lw(c, car(CDR(a)), 1), x = lw(c, car(CDR(CDR(a))), 1);
		if (x.t->k == LT_STR) {
			emit(c, "if (%s) %s((const char *)(%s), (uint32_t)(%s));", at.e, text_host_c("WRITE-BUF"), b.e, at.e);
			emit(c, "%s(%s);", text_host_c("WRITE-STRING"), x.e);
			return CV("0", lt_int(0, 32));
		}
		if (x.t->k == LT_INT || x.t->k == LT_BOOL) {
			/* the hook's form, the same object on each pass (the fixpoint keys types by form identity) */
			L hs = sym_in("CORE", "%TEXT-DIRECTIVE"), m = memo_get(form, 22), tmp, f;
			var *saved = c->vars, *v;
			cv r;
			if (m == ABSENT) {
				tmp = make_symbol("TEXT-X");
				f = apply_fn(SYM_FN(hs), cons(intern(":D"), cons(tmp, cons(mk_int64(10), cons(mk_int64(0),
				                                                       cons(mk_int64(' '), list2(car(a), car(CDR(a)))))))));
				m = cons(tmp, f);
				memo_put(form, 22, m);
			}
			tmp = CAR(m);
			f = CDR(m);
			x = materialise(c, x);
			v = bind_local(c, tmp, x.t, 1, ABSENT);
			emit(c, "%s %s = %s;", lt_ctype(x.t), v->c, x.e);
			r = lw(c, f, 1);
			c->vars = saved;
			return r;
		}
		ctil_error(form, "~A or PRINC at run time of %s: a string or an integer is lowered", lt_str(x.t));
	}
	*handled = 0;
	return CV(NULL, NULL);
}

/* an array's bound: its constant size, or a VLA's size by name */
static char *arr_bound(const lt *t) { return t->ne ? t->ne : fmt("%ld", t->n); }

static cv lw_prim(fctx *c, L form, int want, int *handled)
{
	L op = CAR(form), a = CDR(form);
	const char *n;
	nview nv = NV_NONE;
	*handled = 1;
	if (!SYMBOLP(op)) {
		*handled = 0;
		return CV(NULL, NULL);
	}
	n = SYM_NAME(op);
	nv = SYM_NV(op);
	if (op == s_ieee_dir && s_ieee_dir != ABSENT)
		return lw_ieee_dir(c, form);
	if (sym_is(op, NV(pct_MV_REF)))
		return lw_mv_ref(c, form);
	if (sym_is(op, NV(NTH_VALUE)) && CONSP(a) && CONSP(CDR(a))) {
		int k;
		cv v;
		if (!const_small(c, car(a), &k) || k < 0)
			ctil_error(form, "NTH-VALUE at run time needs a constant index");
		c->mv_ok = 1;
		v = lw(c, car(CDR(a)), 1);
		if (v.t->k != LT_MV)
			return k == 0 ? v : CV("0", lt_k(LT_NIL));
		if (k >= v.t->nv)
			return CV("0", lt_k(LT_NIL));
		return v.e ? CV(fmt("(%s).v%d", v.e, k), v.t->vs[k]) : CV(NULL, v.t->vs[k]);
	}
	/* the number of the worker that runs an independent loop's iteration (lw_independent); 0 outside */
	if (core_sym(op, NV(PAR_WORKER)) && a == NIL)
		return CV("CTIL_PAR_WORKER()", lt_int(0, 5));
	/* raw host memory, pointer, errno and charset primitives for Lisp host layers (src/core/host.lisp) */
	if (!strncmp(n, "HOST-", 5) && SYM_HOME(op) && NV_EQ(SYM_HOME(op)->nv, NV(CORE))) {
		if (!strcmp(n, "HOST-BUF-ADDR")) {
			cv arr = lw(c, car(a), 1);
			cv off = CONSP(CDR(a)) ? lw(c, car(CDR(a)), 1) : CV("UINT32_C(0)", lt_int(0, 32));
			if (arr.t->k != LT_ARRAY)
				ctil_error(form, "HOST-BUF-ADDR needs a typed array");
			return CV(fmt("((uint64_t)(uintptr_t)&((%s)[%s]))", arr.e, conv(c, off, lt_int(0, 32), form)),
				  lt_int(0, 64));
		}
		if (!strcmp(n, "HOST-PEEK8")) {
			cv p = lw(c, car(a), 1);
			return CV(fmt("ctil_peek8(%s)", conv(c, p, lt_int(0, 64), form)), lt_int(0, 8));
		}
		if (!strcmp(n, "HOST-PEEK16")) {
			cv p = lw(c, car(a), 1);
			return CV(fmt("ctil_peek16(%s)", conv(c, p, lt_int(0, 64), form)), lt_int(0, 16));
		}
		if (!strcmp(n, "HOST-PEEK32")) {
			cv p = lw(c, car(a), 1);
			return CV(fmt("ctil_peek32(%s)", conv(c, p, lt_int(0, 64), form)), lt_int(0, 32));
		}
		if (!strcmp(n, "HOST-PEEK64")) {
			cv p = lw(c, car(a), 1);
			return CV(fmt("ctil_peek64(%s)", conv(c, p, lt_int(0, 64), form)), lt_int(0, 64));
		}
		if (!strcmp(n, "HOST-POKE8") || !strcmp(n, "HOST-POKE16") || !strcmp(n, "HOST-POKE32") || !strcmp(n, "HOST-POKE64")) {
			int w = atoi(n + 9);
			int nargs;
			cv *v = lw_args(c, a, &nargs);
			if (nargs != 2)
				ctil_error(form, "%s takes 2 arguments", n);
			emit(c, "ctil_poke%d(%s, %s);", w, conv(c, v[0], lt_int(0, 64), form),
			     conv(c, v[1], lt_int(0, w), form));
			return CV("0", lt_k(LT_NIL));
		}
		if (!strcmp(n, "HOST-ATOMIC-LOAD32")) {
			cv p = lw(c, car(a), 1);
			return CV(fmt("ctil_atomic_load32(%s)", conv(c, p, lt_int(0, 64), form)), lt_int(0, 32));
		}
		if (!strcmp(n, "HOST-ATOMIC-STORE32")) {
			int nargs;
			cv *v = lw_args(c, a, &nargs);
			if (nargs != 2)
				ctil_error(form, "HOST-ATOMIC-STORE32 takes 2 arguments");
			emit(c, "ctil_atomic_store32(%s, %s);", conv(c, v[0], lt_int(0, 64), form),
			     conv(c, v[1], lt_int(0, 32), form));
			return CV("0", lt_k(LT_NIL));
		}
		if (!strcmp(n, "HOST-OS-ERRNO")) {
			used_os_errno = 1;
			return CV("((int32_t)errno)", lt_int(1, 32));
		}
		if (!strcmp(n, "HOST-GUEST-TO-HOST-BYTE")) {
			cv b = lw(c, car(a), 1);
			return CV(fmt("ctil_guest_to_host_byte(%s)", conv(c, b, lt_int(0, 8), form)), lt_int(0, 8));
		}
		if (!strcmp(n, "HOST-HOST-TO-GUEST-BYTE")) {
			cv b = lw(c, car(a), 1);
			return CV(fmt("ctil_host_to_guest_byte(%s)", conv(c, b, lt_int(0, 8), form)), lt_int(0, 8));
		}
	}
	if (sym_is(op, NV(MAKE_ARRAY)) && SYM_HOME(op) == pkg_cl)
		return lw_local_array(c, form);
	if (!strncmp(n, "%TEXT-", 6)) {
		cv r = lw_text_prim(c, form, n, nv, handled);
		if (*handled)
			return r;
		*handled = 1;
	}
	/* local macros (macrolet) shadow everything below */
	if (SYM_FLAGS(op) & SF_SPECOP) {
		if (op == S_QUOTE) {
			L x = car(a);
			if (INTP(x) || KIND(x) == K_FLT)
				return lw(c, x, want);
			if (x == NIL)
				return CV("0", lt_k(LT_NIL));
			if (x == T)
				return CV("1", lt_k(LT_BOOL));
			if (is_keyword(x))
				return lw(c, x, want);
			ctil_error(form, "quoted %s has no runtime representation", print_to_string(x, 1));
		}
		if (NV_EQ(nv, NV(IF)))
			return lw_if(c, form, want);
		if (NV_EQ(nv, NV(PROGN)))
			return lw_progn(c, a, want);
		if (NV_EQ(nv, NV(LET)))
			return lw_let(c, form, 0);
		if (NV_EQ(nv, NV(LET_star))) {
			L f = vmap_fuse_rewrite(c, form);
			if (f != ABSENT) {
				lowered_as(form, f);
				return lw_tail(c, f, want);
			}
			return lw_let(c, form, 1);
		}
		if (NV_EQ(nv, NV(SETQ)))
			return lw_setq(c, form);
		if (NV_EQ(nv, NV(BLOCK)))
			return lw_block(c, form, want);
		if (NV_EQ(nv, NV(RETURN_FROM)))
			return lw_return_from(c, form);
		if (NV_EQ(nv, NV(TAGBODY)))
			return lw_tagbody(c, form);
		if (NV_EQ(nv, NV(GO)))
			return lw_go(c, form);
		if (NV_EQ(nv, NV(LOCALLY)))
			return lw_progn(c, parse_body(a, NULL, NULL), want);
		if (NV_EQ(nv, NV(EVAL_WHEN)))
			return lw_progn(c, CDR(a), want);
		if (NV_EQ(nv, NV(THE))) {
			lt *t = lt_parse(car(a), form);
			if (t && t->k == LT_INT)
				return lw_the_int(c, t, car(CDR(a)));
			return lw_tail(c, car(CDR(a)), want);
		}
		if (NV_EQ(nv, NV(LOAD_TIME_VALUE)))
			return lw(c, eval(car(a), NIL, NIL), want);
		if (NV_EQ(nv, NV(MACROLET))) {
			L saved = c->fenv;
			cv r;
			c->fenv = fenv_add_macrolet(car(a), c->fenv);
			r = lw_progn(c, parse_body(CDR(a), NULL, NULL), want);
			c->fenv = saved;
			return r;
		}
		if (NV_EQ(nv, NV(MULTIPLE_VALUE_BIND)))
			return lw_mvb(c, form, want);
		if (NV_EQ(nv, NV(FLET)) || NV_EQ(nv, NV(LABELS)))
			return lw_tail(c, flet_lift(c, form, n[0] == 'L'), want);
		ctil_error(form, "%s is not supported at run time", n);
	}
	if (SYM_FLAGS(op) & SF_MACRO) {
		/* DOTIMES loop rewrites: unswitch, byte gather/scatter, bulk byte copy, fission, 64-bit compare widen, paged */
		if (NV_EQ(nv, NV(DOTIMES)) && SYM_HOME(op) == pkg_cl) {
			L r;
			if (indep_decl(CDR(CDR(form)))) {
				if (ctil_opt.indep_debug && memo_get(form, RG_MEMO + 1) == ABSENT) {
					/* a declared loop: what the recognition finds, a missed proof or a wrong mark */
					rgres res;
					memo_put(form, RG_MEMO + 1, T);
					(void)rg_recognise(c, form, &res);
					rg_say(form, 1, &res);
				}
				return lw_independent(c, form, want);
			}
			r = loop_unswitch_rewrite(c, form);
			if (r == ABSENT)
				r = be_gather_rewrite(c, form);
			if (r == ABSENT)
				r = be_scatter_rewrite(c, form);
			if (r == ABSENT)
				r = byte_copy_rewrite(c, form);
			if (r == ABSENT)
				r = loop_fission_rewrite(c, form);
			if (r == ABSENT)
				r = loop_widen_rewrite(c, form);
			if (r == ABSENT)
				r = paged_scope_rewrite(c, form);
			if (r == ABSENT && ctil_opt.recognise)
				r = rg_rewrite(c, form, plan_entry("PLNG-BEGIN") != NULL);
			if (r != ABSENT) {
				lowered_as(form, r);
				return lw_tail(c, r, want);
			}
			if (pf_cur) {
				/* the facts: its count, for the TAGBODY of its expansion (lw_tagbody) */
				iv k;
				if (const_int(c, car(CDR(car(CDR(form)))), &k) && !iv_negp(k) && iv_fits_u64(k) && iv_lo(k))
					pf_const_next = pf_sat(iv_lo(k));
			}
		}
		/* integer CASE becomes a C switch */
		if (NV_EQ(nv, NV(CASE)) && SYM_HOME(op) == pkg_cl && case_lowerable(form))
			return lw_case(c, form, want);
		/* CORE's IEEE primitives on the host's floats where they can be */
		if (SYM_HOME(op) && NV_EQ(SYM_HOME(op)->nv, NV(CORE))) {
			int ieee = 0;
			cv r = lw_ieee(c, form, &ieee);
			if (ieee)
				return r;
		}
		if (core_sym(op, NV(WEAK_SECTION)))
			return lw_weak_section(c, form, want);
		/* a macro that is also one of our primitives is never expanded: the
		 * primitive table below lists functions only */
		*handled = 0;
		return CV(NULL, NULL);
	}
	if (NV_EQ(nv, NV(plus)))
		return lw_int_nary(c, form, AR_ADD);
	if (NV_EQ(nv, NV(minus)))
		return lw_int_nary(c, form, AR_SUB);
	if (NV_EQ(nv, NV(star)))
		return lw_int_nary(c, form, AR_MUL);
	if (NV_EQ(nv, NV(slash))) {
		int cnt;
		cv *v = lw_args(c, a, &cnt);
		return flt_arith(v, cnt, '/', form);
	}
	if (NV_EQ(nv, NV(1_plus)))
		return lw(c, list3(S_LW_ADD, car(a), mk_int64(1)), want);
	if (NV_EQ(nv, NV(1_minus)))
		return lw(c, list3(S_LW_SUB, car(a), mk_int64(1)), want);
	if (NV_EQ(nv, NV(LOGAND)) || NV_EQ(nv, NV(LOGIOR)) || NV_EQ(nv, NV(LOGXOR))) {
		int cnt, i;
		cv *v;
		char o = n[3] == 'A' ? '&' : n[3] == 'I' ? '|' : '^';
		cv r;
		/* (logand MASK e): e is needed modulo 2^(integer-length MASK) */
		if (o == '&' && list_length(a) == 2) {
			iv m;
			L other = ABSENT;
			if (const_int(c, car(a), &m))
				other = car(CDR(a));
			else if (const_int(c, car(CDR(a)), &m))
				other = car(a);
			if (other != ABSENT && !iv_negp(m) && iv_length(m) <= 64) {
				int len = iv_length(m);
				char *e = lw_mod(c, other, len ? len : 1);
				return CV(fmt("(%s & %s)", e, u64_lit(iv_lo(m))), lt_int(0, len));
			}
		}
		v = lw_args(c, a, &cnt);
		if (cnt == 0)
			return o == '&' ? CV("INT64_C(-1)", lt_int(1, 1)) : CV("UINT64_C(0)", lt_int(0, 1));
		r = need_int(v[0], form);
		for (i = 1; i < cnt; i++)
			r = logop(o, r, v[i], form);
		return r;
	}
	if (NV_EQ(nv, NV(LOGNOT))) {
		cv v = need_int(lw(c, car(a), 1), form);
		if (is_wide(v) || (!v.t->sgn && v.t->bits >= 64)) {
			int w = wcls(v) > 128 ? wcls(v) : 128;
			if (!v.t->sgn && v.t->bits >= w) /* exact when below 2^(w-1) */
				return CV(fmt("%s(%s(%s, %s))", WN(w, PFX "not128"), WN(w, PFX "u2s128"), v.e, where(form)), lt_int(1, w));
			return CV(fmt("%s(%s)", WN(w, PFX "not128"), tow(v, w)), lt_int(1, v.t->sgn ? v.t->bits : v.t->bits + 1));
		}
		if (v.t->sgn)
			return CV(fmt("(~(int64_t)(%s))", v.e), v.t);
		return CV(fmt("((int64_t)~(uint64_t)(%s))", v.e), lt_int(1, v.t->bits + 1));
	}
	if (NV_EQ(nv, NV(ASH))) {
		cv x = need_int(lw(c, car(a), 1), form);
		int k;
		int wx = wcls(x) > 128 ? wcls(x) : 128;
		if (const_small(c, car(CDR(a)), &k) && (is_wide(x) || x.t->bits + k > 64) && k >= 0 && x.t->bits + k > wx) {
			/* the exact result may not fit 128 (a 256- or 512-bit x: its class) bits: checked */
			if (x.t->sgn)
				return CV(fmt("%s(%s, %d, %s)", WN(wx, PFX "shl128s_chk"), tow(x, wx), k, where(form)),
					  lt_int(1, wx));
			return CV(fmt("%s(%s, %d, %d, %s)", WN(wx, PFX "shl128_chk"), tow(x, wx), k, wx, where(form)),
				  lt_int(0, wx));
		}
		if (const_small(c, car(CDR(a)), &k) && (is_wide(x) || (x.t->bits + k > 64 && x.t->bits + k <= 128))) {
			int bits = x.t->bits + k, sg = x.t->sgn;
			char *e;
			if (bits < 1)
				bits = 1;
			e = k >= 0 ? fmt("%s(%s, %d)", WN(wx, PFX "shl128"), tow(x, wx), k)
			    : fmt("%s(%s, %d)", WN(wx, sg ? PFX "sar128" : PFX "shr128"), tow(x, wx), -k);
			if (bits <= 64)
				return CV(sg ? fmt("((int64_t)%s(%s))", LO64(wx), e) : fmt("%s(%s)", LO64(wx), e), lt_int(sg, bits));
			if (ncls(bits) < wx) /* a wider value shifted right into a narrower class */
				e = mcvt(e, wx, ncls(bits));
			return CV(e, lt_int(sg, bits));
		}
		if (is_wide(x)) {
			/* a wide value shifted by a variable count: right shifts are
			 * exact, left shifts checked to stay within its class */
			cv kv = need_int(lw(c, car(CDR(a)), 1), form);
			char *t = newtmp(c, "k");
			x = materialise(c, x);
			emit(c, "int64_t %s = (int64_t)(%s);", t, kv.t->sgn ? cnt64(kv, form) : to_dom(kv, 1, form));
			if (x.t->sgn)
				return CV(fmt("(%s <= 0 ? %s(%s, (uint64_t)-%s) : %s(%s, (uint64_t)%s, %s))", t, WN(wx, PFX "sar128"),
					      x.e, t, WN(wx, PFX "shl128s_chk"), x.e, t, where(form)),
					  lt_int(1, wx));
			return CV(fmt("(%s <= 0 ? %s(%s, (uint64_t)-%s) : %s(%s, (uint64_t)%s, %d, %s))", t, WN(wx, PFX "shr128"),
				      x.e, t, WN(wx, PFX "shl128_chk"), x.e, t, x.t->bits, where(form)),
				  lt_int(x.t->sgn, wx));
		}
		if (const_small(c, car(CDR(a)), &k)) {
			if (k >= 0) {
				int bits = x.t->bits + k;
				if (bits <= 64 || (!x.t->sgn && bits <= 64))
					return CV(fmt("((%s)((uint64_t)(%s) << %d))", dom(x.t->sgn), x.e, k), lt_int(x.t->sgn, bits));
				return CV(fmt("%s((%s)(%s), %d, %s)", x.t->sgn ? PFX "ash_s" : PFX "ash_u", dom(x.t->sgn), x.e, k,
					      where(form)),
					  lt_int(x.t->sgn, 64));
			}
			if (x.t->sgn)
				return CV(fmt(PFX "sar((int64_t)(%s), %d)", x.e, -k), lt_int(1, x.t->bits + k < 1 ? 1 : x.t->bits + k));
			return CV(fmt(PFX "shr((uint64_t)(%s), %d)", x.e, -k), lt_int(0, x.t->bits + k < 1 ? 1 : x.t->bits + k));
		}
		{
			/* a run-time count of known unsigned width b shifts left by at
			 * most 2^b - 1: the result width is bounded */
			cv kv = need_int(lw(c, car(CDR(a)), 1), form);
			char *t;
			if (!kv.t->sgn && kv.t->bits <= 7 && !is_wide(x)) {
				int maxsh = (1 << kv.t->bits) - 1, bits = x.t->bits + maxsh;
				if (bits <= 64 && !x.t->sgn)
					return CV(fmt("((uint64_t)(%s) << (uint64_t)(%s))", x.e, kv.e), lt_int(0, bits));
				if (bits <= 64)
					return CV(fmt("((int64_t)((uint64_t)(int64_t)(%s) << (uint64_t)(%s)))", x.e, kv.e), lt_int(1, bits));
				if (bits <= 128)
					return CV(fmt(PFX "shl128(%s, (uint64_t)(%s))", to128(x), kv.e), lt_int(x.t->sgn, bits));
			}
			/* otherwise the exact result may need up to 128 bits */
			t = newtmp(c, "k");
			x = materialise(c, x);
			emit(c, "int64_t %s = (int64_t)(%s);", t, kv.t->sgn ? cnt64(kv, form) : to_dom(kv, 1, form));
			if (x.t->sgn)
				return CV(fmt("(%s <= 0 ? " PFX "sar128(%s, (uint64_t)-%s) : " PFX "shl128s_chk(%s, (uint64_t)%s, %s))", t,
					      to128(x), t, to128(x), t, where(form)),
					  lt_int(1, 128));
			return CV(fmt("(%s <= 0 ? " PFX "shr128(%s, (uint64_t)-%s) : " PFX "shl128_chk(%s, (uint64_t)%s, 128, %s))", t,
				      to128(x), t, to128(x), t, where(form)),
				  lt_int(x.t->sgn, 128));
		}
		{
			cv kv = need_int(lw(c, car(CDR(a)), 1), form);
			kv.e = cnt64(kv, form);
			return CV(fmt("%s((%s)(%s), (int64_t)(%s), %s)", x.t->sgn ? PFX "ash_s" : PFX "ash_u", dom(x.t->sgn),
				      x.e, kv.e, where(form)),
				  lt_int(x.t->sgn, 64));
		}
	}
	if (NV_EQ(nv, NV(LDB))) {
		int s, p;
		if (const_bytespec(c, car(a), &s, &p) && (p < 0 || s < 0))
			return CV(fmt("(" PFX "trap(\"negative byte specifier\", %s), UINT64_C(0))", where(form)), lt_int(0, 1));
		if (const_bytespec(c, car(a), &s, &p) && s <= 64) {
			char *e = lw_mod(c, form, s);
			return CV(s < 64 ? fmt("(%s & %s)", e, mask_lit(s)) : e, lt_int(0, s));
		}
		if (const_bytespec(c, car(a), &s, &p) && s <= 512) {
			int w = ncls(s);
			char *e = lw_modw(c, form, s);
			/* a field past 256 bits is a 512-bit value (LT_CLAMP) */
			return CV(s < w ? fmt("%s(%s, %d)", WN(w, PFX "low128"), e, s) : e, lt_int(0, s > 256 ? 512 : s));
		}
		{
			/* (ldb (byte s p) x) with a variable position */
			L bs = mexpand(car(a), c->fenv);
			if (CONSP(bs) && sym_is(CAR(bs), NV(BYTE)) && const_small(c, car(CDR(bs)), &s) && s <= 64) {
				cv pv = need_int(lw(c, car(CDR(CDR(bs))), 1), form);
				cv xv = need_int(lw(c, car(CDR(a)), 1), form);
				pv.e = cnt64(pv, form);
				char *sh = is_wide(xv) ? fmt("%s(%s(%s, (uint64_t)(%s)))", LO64(wcls(xv)),
							     WN(wcls(xv), xv.t->sgn ? PFX "sar128" : PFX "shr128"), xv.e, pv.e)
					   : xv.t->sgn ? fmt("(uint64_t)" PFX "sar((int64_t)(%s), (uint64_t)(%s))", xv.e, pv.e)
						     : fmt(PFX "shr((uint64_t)(%s), (uint64_t)(%s))", xv.e, pv.e);
				return CV(fmt("(%s & %s)", sh, mask_lit(s)), lt_int(0, s));
			}
		}
		{
			/* (ldb (byte s p) x) with a run-time size */
			L bs = mexpand(car(a), c->fenv);
			if (CONSP(bs) && sym_is(CAR(bs), NV(BYTE))) {
				cv sv = need_int(lw(c, car(CDR(bs)), 1), form);
				cv pv, xv;
				sv = materialise(c, sv);
				pv = need_int(lw(c, car(CDR(CDR(bs))), 1), form);
				pv = materialise(c, pv);
				xv = need_int(lw(c, car(CDR(a)), 1), form);
				sv.e = cnt64(sv, form);
				pv.e = cnt64(pv, form);
				if (!xv.t->sgn) {
					int w = wcls(xv);
					char *size = sv.e;
					if (sv.t->sgn || sv.t->bits >= iv_length(iv_from_i64(w)))
						size = fmt("((uint64_t)(%s) > %d ? %d : (uint64_t)(%s))", sv.e, w, w, sv.e);
					if (is_wide(xv))
						return CV(fmt("%s(%s(%s, (uint64_t)(%s)), (unsigned)(%s))",
							      WN(w, PFX "low128"), WN(w, PFX "shr128"), xv.e, pv.e, size),
							  lt_int(0, xv.t->bits));
					return CV(fmt("(" PFX "shr((uint64_t)(%s), (uint64_t)(%s)) & " PFX "mask((unsigned)(%s)))",
						      xv.e, pv.e, size), lt_int(0, xv.t->bits));
				}
				if (is_wide(xv))
					return CV(fmt("%s(%s, (uint64_t)(%s), (uint64_t)(%s), %s)", WN(wcls(xv), PFX "ldb_s128"), xv.e, sv.e,
						      pv.e, where(form)),
						  lt_int(0, wcls(xv)));
				return CV(fmt(PFX "ldb_s((int64_t)(%s), (uint64_t)(%s), (uint64_t)(%s), %s)", xv.e, sv.e, pv.e, where(form)),
					  lt_int(0, 64));
			}
		}
		ctil_error(form, "LDB needs a byte specifier");
	}
	if (NV_EQ(nv, NV(DPB))) {
		int s, p;
		if (const_bytespec(c, car(CDR(a)), &s, &p) && (p < 0 || s < 0))
			return CV(fmt("(" PFX "trap(\"negative byte specifier\", %s), UINT64_C(0))", where(form)), lt_int(0, 1));
		if (const_bytespec(c, car(CDR(a)), &s, &p) && p + s <= 512) {
			cv x0 = need_int(lw(c, car(CDR(CDR(a))), 1), form);
			if (!x0.t->sgn && (is_wide(x0) || p + s > 64)) {
				int bits = x0.t->bits > p + s ? x0.t->bits : p + s, w;
				if (bits > 256) /* a 512-bit value (LT_CLAMP) */
					bits = 512;
				w = ncls(bits);
				char *nw = s > 64 ? lw_modc(c, car(a), s, w) : mcvt(lw_mod(c, car(a), s), 64, w);
				return CV(fmt("%s(%s, %s, %d, %d)", WN(w, PFX "dpb128"), tow(x0, w), nw, s, p), lt_int(0, bits));
			}
			if (p + s > 64)
				ctil_error(form, "DPB beyond 64 bits into a signed value");
		}
		if (const_bytespec(c, car(CDR(a)), &s, &p) && p + s <= 64) {
			cv x = need_int(lw(c, car(CDR(CDR(a))), 1), form);
			int bits = x.t->sgn ? (sbits(x.t) > p + s + 1 ? sbits(x.t) : p + s + 1)
					    : (x.t->bits > p + s ? x.t->bits : p + s);
			char *nw = lw_mod(c, car(a), s);
			char *m = fmt("(%s << %d)", mask_lit(s), p);
			char *e = fmt("(((uint64_t)(%s) & ~%s) | ((%s << %d) & %s))", x.e, m, nw, p, m);
			if (x.t->sgn)
				e = fmt("((int64_t)%s)", e);
			return CV(e, lt_int(x.t->sgn, bits));
		}
		{
			/* constant size, run-time position */
			L bs = mexpand(car(CDR(a)), c->fenv);
			if (CONSP(bs) && sym_is(CAR(bs), NV(BYTE)) && const_small(c, car(CDR(bs)), &s) && s <= 64) {
				char *nw = lw_mod(c, car(a), s);
				cv pv, x;
				char *t = newtmp(c, "m");
				emit(c, "uint64_t %s = %s;", t, nw);
				pv = need_int(lw(c, car(CDR(CDR(bs))), 1), form);
				pv = materialise(c, pv);
				x = need_int(lw(c, car(CDR(CDR(a))), 1), form);
				if (is_wide(x) && !x.t->sgn)
					return CV(fmt("%s(%s, %s, %d, (uint64_t)(%s), %s)", WN(wcls(x), PFX "dpb128_var"), x.e, t, s,
						      cnt64(pv, form), where(form)),
						  lt_int(0, wcls(x)));
				if (is_wide(x) || x.t->sgn)
					ctil_error(form, "DPB with a run-time position into a signed value");
				return CV(fmt(PFX "dpb_var((uint64_t)(%s), %s, %d, (uint64_t)(%s), %s)", x.e, t, s, cnt64(pv, form),
					      where(form)),
					  lt_int(0, 64));
			}
		}
		{
			/* run-time size and position, into an unsigned value of at most 64 bits (BZHI's
			 * (dpb 0 (byte (- 32 n) n) dest)): checked to stay within 64 bits */
			L bs = mexpand(car(CDR(a)), c->fenv);
			if (CONSP(bs) && sym_is(CAR(bs), NV(BYTE))) {
				char *nw = lw_mod(c, car(a), 64);
				char *t = newtmp(c, "m");
				cv sv, pv, x;
				emit(c, "uint64_t %s = %s;", t, nw);
				sv = materialise(c, need_int(lw(c, car(CDR(bs)), 1), form));
				pv = materialise(c, need_int(lw(c, car(CDR(CDR(bs))), 1), form));
				x = need_int(lw(c, car(CDR(CDR(a))), 1), form);
				if (!is_wide(x) && !x.t->sgn)
					return CV(fmt(PFX "dpb_vs((uint64_t)(%s), %s, (uint64_t)(%s), (uint64_t)(%s), %s)", x.e, t,
						      cnt64(sv, form), cnt64(pv, form), where(form)),
						  lt_int(0, 64));
			}
		}
		ctil_error(form, "DPB needs a byte specifier of constant size");
	}
	if (NV_EQ(nv, NV(LOGBITP))) {
		int k;
		cv x;
		if (const_small(c, car(a), &k) && k >= 0) {
			x = need_int(lw(c, car(CDR(a)), 1), form);
			if (wcls(x) > 128)
				return CV(k >= wcls(x) ? (x.t->sgn ? fmt(PFX "neg%dp(%s)", wcls(x), x.e) : "0")
						       : fmt("(" PFX "lo64_%d(" PFX "shr%d(%s, %d)) & 1)", wcls(x), wcls(x), x.e, k),
					  lt_k(LT_BOOL));
			if (is_wide(x))
				return CV(k >= 128 ? (x.t->sgn ? fmt(PFX "neg128p(%s)", x.e) : "0") : k >= 64 ? fmt("((%s.hi >> %d) & 1)", x.e, k - 64) : fmt("((%s.lo >> %d) & 1)", x.e, k),
					  lt_k(LT_BOOL));
			if (k >= 64)
				return CV(x.t->sgn ? fmt("((int64_t)(%s) < 0)", x.e) : "0", lt_k(LT_BOOL));
			return CV(fmt("((((uint64_t)(%s)) >> %d) & 1)", x.e, k), lt_k(LT_BOOL));
		}
		{
			cv kv = need_int(lw(c, car(a), 1), form);
			x = need_int(lw(c, car(CDR(a)), 1), form);
			kv.e = cnt64(kv, form);
			if (is_wide(x))
				return CV(fmt("(%s(%s(%s, (uint64_t)(%s))) & 1)", LO64(wcls(x)), WN(wcls(x), x.t->sgn ? PFX "sar128" : PFX "shr128"),
					      x.e, kv.e),
					  lt_k(LT_BOOL));
			return CV(fmt("((%s ? (uint64_t)" PFX "sar((int64_t)(%s), (uint64_t)(%s)) : " PFX "shr((uint64_t)(%s), "
				      "(uint64_t)(%s))) & 1)",
				      x.t->sgn ? "1" : "0", x.e, kv.e, x.e, kv.e),
				  lt_k(LT_BOOL));
		}
	}
	if (NV_EQ(nv, NV(INTEGER_LENGTH))) {
		cv x = need_int(lw(c, car(a), 1), form);
		if (is_wide(x))
			return CV(fmt("%s(%s)", WN(wcls(x), x.t->sgn ? PFX "integer_length_s128" : PFX "integer_length128"), x.e),
				  lt_int(0, wcls(x) == 512 ? 10 : wcls(x) == 256 ? 9 : 8));
		return CV(fmt("%s(%s)", x.t->sgn ? PFX "integer_length_s" : PFX "integer_length_u", x.e), lt_int(0, 7));
	}
	if (NV_EQ(nv, NV(LOGCOUNT))) {
		cv x = need_int(lw(c, car(a), 1), form);
		if (is_wide(x))
			return CV(fmt("%s(%s)", WN(wcls(x), x.t->sgn ? PFX "logcount_s128" : PFX "logcount128"), x.e),
				  lt_int(0, wcls(x) == 512 ? 10 : wcls(x) == 256 ? 9 : 8));
		if (x.t->sgn)
			return CV(fmt(PFX "logcount((int64_t)(%s) < 0 ? ~(uint64_t)(%s) : (uint64_t)(%s))", x.e, x.e, x.e),
				  lt_int(0, 7));
		return CV(fmt(PFX "logcount(%s)", x.e), lt_int(0, 7));
	}
	if (NV_EQ(nv, NV(eq)) || NV_EQ(nv, NV(EQL)) || NV_EQ(nv, NV(EQ))) {
		if (n[0] != '=') {
			cv x = lw(c, car(a), 1), y;
			x = materialise(c, x);
			y = lw(c, car(CDR(a)), 1);
			if ((x.t->k == LT_BOOL || x.t->k == LT_NIL) && (y.t->k == LT_BOOL || y.t->k == LT_NIL))
				return CV(fmt("(!(%s) == !(%s))", x.e, y.e), lt_k(LT_BOOL));
			if (x.t->k == LT_STRUCT && y.t->k == LT_STRUCT)
				return CV(fmt("((void *)(%s) == (void *)(%s))", x.e, y.e), lt_k(LT_BOOL));
			if ((x.t->k == LT_KW && y.t->k == LT_NONE) || (x.t->k == LT_NONE && y.t->k == LT_KW))
				ctil_error(form, "a keyword compared with a value of no run-time type (a keyword or nil has none: a keyword is never nil)");
			if (x.t->k == LT_KW && y.t->k == LT_KW) {
				if (x.t->isconst && y.t->isconst)
					return CV(iv_eq(x.t->cval, y.t->cval) ? "1" : "0", lt_k(LT_BOOL));
				return CV(fmt("(%s == %s)", x.e, y.e), lt_k(LT_BOOL));
			}
			if (is_int(x) && is_int(y))
				return CV(cmp2(x, y, "==", form), lt_k(LT_BOOL));
			if (x.t->k == y.t->k && is_flt(x))
				return CV(fmt("(%s == %s)", x.e, y.e), lt_k(LT_BOOL));
			return CV("0", lt_k(LT_BOOL));
		}
		return lw_compare(c, form, "==");
	}
	if (NV_EQ(nv, NV(slash_eq)))
		return lw_compare(c, form, "!=");
	if (NV_EQ(nv, NV(lt)))
		return lw_compare(c, form, "<");
	if (NV_EQ(nv, NV(gt)))
		return lw_compare(c, form, ">");
	if (NV_EQ(nv, NV(lt_eq)))
		return lw_compare(c, form, "<=");
	if (NV_EQ(nv, NV(gt_eq)))
		return lw_compare(c, form, ">=");
	if (NV_EQ(nv, NV(ZEROP)))
		return lw(c, list3(S_LW_NUMEQ, car(a), mk_int64(0)), want);
	if (NV_EQ(nv, NV(PLUSP)))
		return lw(c, list3(S_LW_GT, car(a), mk_int64(0)), want);
	if (NV_EQ(nv, NV(MINUSP)))
		return lw(c, list3(S_LW_LT, car(a), mk_int64(0)), want);
	if (NV_EQ(nv, NV(ODDP)))
		return lw(c, list3(S_LW_LOGBITP, mk_int64(0), car(a)), want);
	if (NV_EQ(nv, NV(EVENP)))
		return lw(c, list2(S_LW_NOT, list3(S_LW_LOGBITP, mk_int64(0), car(a))), want);
	if (NV_EQ(nv, NV(NOT)) || NV_EQ(nv, NV(NULL))) {
		cv x = lw(c, car(a), 1);
		if (x.t->k == LT_BOOL || x.t->k == LT_NIL)
			return CV(fmt("(!(%s))", x.e), lt_k(LT_BOOL));
		return CV("0", lt_k(LT_BOOL)); /* any other value is non-nil */
	}
	if (NV_EQ(nv, NV(MIN)) || NV_EQ(nv, NV(MAX))) {
		int cnt, i;
		cv *v = lw_args(c, a, &cnt);
		cv r = materialise(c, v[0]);
		for (i = 1; i < cnt; i++) {
			cv y = materialise(c, v[i]);
			lt *jt = lt_clamp(lt_join(r.t, y.t));
			char *t = newtmp(c, "t");
			emit(c, "%s %s = %s ? %s : %s;", lt_ctype(jt), t,
			     cmp2(y, r, n[1] == 'I' ? "<" : ">", form), conv(c, y, jt, form), conv(c, r, jt, form));
			r = CV(t, jt);
		}
		return r;
	}
	if (NV_EQ(nv, NV(ABS))) {
		cv x = lw(c, car(a), 1);
		if (x.t->k == LT_F32)
			return CV(fmt("fabsf(%s)", x.e), x.t);
		if (x.t->k == LT_F64)
			return CV(fmt("fabs(%s)", x.e), x.t);
		need_int(x, form);
		if (!x.t->sgn)
			return x;
		x = materialise(c, x);
		if (is_wide(x)) {
			int w = wcls(x);
			return CV(fmt("(%s(%s) ? %s(%s, %s) : %s)", WN(w, PFX "neg128p"), x.e, WN(w, PFX "sub128"), wzero(w),
				      x.e, x.e),
				  lt_int(0, x.t->bits));
		}
		return CV(fmt("((int64_t)(%s) < 0 ? (uint64_t)0 - (uint64_t)(%s) : (uint64_t)(%s))", x.e, x.e, x.e),
			  lt_int(0, x.t->bits));
	}
	if (NV_EQ(nv, NV(FLOOR)) || NV_EQ(nv, NV(TRUNCATE)) || NV_EQ(nv, NV(CEILING)) || NV_EQ(nv, NV(MOD)) ||
	    NV_EQ(nv, NV(REM))) {
		cv x = lw(c, car(a), 1), y;
		if (CDR(a) == NIL) {
			if (is_flt(x)) {
				const char *f = n[0] == 'F' ? "floor" : n[0] == 'T' ? "trunc" : "ceil";
				return CV(fmt("((int64_t)%s%s(%s))", f, x.t->k == LT_F32 ? "f" : "", x.e), lt_int(1, 64));
			}
			return need_int(x, form);
		}
		x = materialise(c, x);
		y = lw(c, car(CDR(a)), 1);
		/* a float operand: the quotient of FLOOR, TRUNCATE or CEILING is the integer rounding of x/y, in the
		 * float type of the contagion (single when no operand is a double); a float MOD or REM is not lowered */
		if ((is_flt(x) || is_flt(y)) && n[0] != 'M' && n[0] != 'R') {
			int f32 = (!is_flt(x) || x.t->k == LT_F32) && (!is_flt(y) || y.t->k == LT_F32);
			const char *f = n[0] == 'F' ? "floor" : n[0] == 'T' ? "trunc" : "ceil";
			const char *ty = f32 ? "float" : "double";
			return CV(fmt("((int64_t)%s%s((%s)(%s) / (%s)(%s)))", f, f32 ? "f" : "", ty, x.e, ty, y.e),
				  lt_int(1, 64));
		}
		need_int(x, form);
		need_int(y, form);
		/* a signed quotient of 64-bit operands needs 65 bits (-2^63 / -1 is
		 * 2^63): it is computed in the wide class, as a wider operand's is */
		if (is_wide(x) || is_wide(y) ||
		    ((x.t->sgn || y.t->sgn) && n[0] != 'M' && n[0] != 'R' &&
		     x.t->bits + (!x.t->sgn) >= 64)) {
			int sgn = x.t->sgn || y.t->sgn;
			int kind = n[0] == 'F' ? 0 : n[0] == 'T' ? 1 : n[0] == 'C' ? 2 : n[0] == 'M' ? 3 : 4;
			int bits = (x.t->bits > y.t->bits ? x.t->bits : y.t->bits) + (sgn ? 1 : 0);
			int w = wmax(x, y);
			char *xe = tow(x, w), *ye = tow(y, w);
			if (sgn && !x.t->sgn && x.t->bits >= w)
				xe = fmt("%s(%s, %s)", WN(w, PFX "u2s128"), xe, where(form));
			if (sgn && !y.t->sgn && y.t->bits >= w)
				ye = fmt("%s(%s, %s)", WN(w, PFX "u2s128"), ye, where(form));
			return CV(fmt("%s(%s, %s, %d, %d, %s)", WN(w, PFX "div128"), xe, ye, sgn, kind, where(form)),
				  lt_int(sgn, bits > w ? w : bits));
		}
		{
			iv d;
			int sgn = x.t->sgn || y.t->sgn;
			int bits = x.t->bits + (sgn && !x.t->sgn);
			if (NV_EQ(nv, NV(MOD)) && const_int(c, car(CDR(a)), &d) && iv_sign(d) > 0) {
				int o = 0;
				int rb = iv_length(iv_sub(d, iv_from_i64(1), &o));
				if (!x.t->sgn)
					return CV(fmt(PFX "rem_u((uint64_t)(%s), %s, %s)", x.e, y.e, where(form)), lt_int(0, rb));
				return CV(fmt("((uint64_t)" PFX "mod_s((int64_t)(%s), (int64_t)(%s), %s))", x.e, y.e, where(form)),
					  lt_int(0, rb));
			}
			if (!sgn) {
				if (n[0] == 'M' || n[0] == 'R')
					return CV(fmt(PFX "rem_u(%s, %s, %s)", x.e, y.e, where(form)), lt_int(0, y.t->bits));
				if (n[0] == 'C')
					/* ceiling(x/y) <= x for y >= 1 (y = 0 traps) */
					return CV(fmt("(" PFX "div_u(%s, %s, %s) + (%s %% %s != 0))", x.e, y.e, where(form), x.e,
						      y.e),
						  lt_int(0, x.t->bits));
				return CV(fmt(PFX "div_u(%s, %s, %s)", x.e, y.e, where(form)), lt_int(0, x.t->bits));
			}
			{
				const char *h = n[0] == 'F' ? PFX "floor_s" : n[0] == 'T' ? PFX "trunc_s"
							  : n[0] == 'C'                  ? PFX "ceil_s"
							  : n[0] == 'M'                  ? PFX "mod_s"
											 : PFX "rem_s";
				return CV(fmt("%s(%s, %s, %s)", h, to_dom(x, 1, form), to_dom(y, 1, form), where(form)),
					  lt_int(1, bits + 1 > 64 ? 64 : bits + 1));
			}
		}
	}
	if (NV_EQ(nv, NV(FLOAT))) {
		cv x = lw(c, car(a), 1);
		int k = LT_F32;
		if (CDR(a) != NIL) {
			L proto = car(CDR(a));
			if (KIND(proto) == K_FLT)
				k = FLT_DBL(proto) ? LT_F64 : LT_F32;
			else {
				cv pv = lw(c, proto, 1);
				k = pv.t->k;
			}
		} else if (is_flt(x))
			return x;
		return to_flt(x, k);
	}
	if (NV_EQ(nv, NV(ATAN)) && CDR(a) != NIL) {
		/* (atan y x): C's atan2 */
		cv y = lw(c, car(a), 1), x = lw(c, car(CDR(a)), 1);
		int k = (x.t->k == LT_F64 || y.t->k == LT_F64) ? LT_F64 : LT_F32;
		return CV(fmt("atan2%s(%s, %s)", k == LT_F64 ? "" : "f", to_flt(y, k).e, to_flt(x, k).e), lt_k(k));
	}
	if (NV_EQ(nv, NV(EXP)) || NV_EQ(nv, NV(SIN)) || NV_EQ(nv, NV(COS)) || NV_EQ(nv, NV(TAN)) || NV_EQ(nv, NV(ASIN)) ||
	    NV_EQ(nv, NV(ACOS)) || NV_EQ(nv, NV(ATAN))) {
		cv x = lw(c, car(a), 1);
		const char *f = NV_EQ(nv, NV(EXP)) ? "exp" : NV_EQ(nv, NV(SIN)) ? "sin" : NV_EQ(nv, NV(COS)) ? "cos"
			      : NV_EQ(nv, NV(TAN)) ? "tan" : NV_EQ(nv, NV(ASIN)) ? "asin" : NV_EQ(nv, NV(ACOS)) ? "acos" : "atan";
		if (x.t->k == LT_F64)
			return CV(fmt("%s(%s)", f, x.e), x.t);
		return CV(fmt("%sf(%s)", f, to_flt(x, LT_F32).e), lt_k(LT_F32));
	}
	if (NV_EQ(nv, NV(LOG))) {
		cv x = lw(c, car(a), 1);
		int k = x.t->k == LT_F64 ? LT_F64 : LT_F32;
		const char *sf = k == LT_F64 ? "" : "f";
		if (CDR(a) == NIL)
			return CV(fmt("log%s(%s)", sf, to_flt(x, k).e), lt_k(k));
		{
			L b = car(CDR(a));
			if ((KIND(b) == K_FLT && FLT_V(b) == 2.0) || (INTP(b) && iv_to_i64(INT_IV(b)) == 2))
				return CV(fmt("log2%s(%s)", sf, to_flt(x, k).e), lt_k(k));
			/* base 10: C's log10, as base 2 is its log2; logf(x) / logf(10) is not always log10f(x) */
			if ((KIND(b) == K_FLT && FLT_V(b) == 10.0) || (INTP(b) && iv_to_i64(INT_IV(b)) == 10))
				return CV(fmt("log10%s(%s)", sf, to_flt(x, k).e), lt_k(k));
			{
				cv y = lw(c, b, 1);
				return CV(fmt("(log%s(%s) / log%s(%s))", sf, to_flt(x, k).e, sf, to_flt(y, k).e), lt_k(k));
			}
		}
	}
	if (NV_EQ(nv, NV(EXPT))) {
		cv x = lw(c, car(a), 1), y = lw(c, car(CDR(a)), 1);
		if (is_flt(x) || is_flt(y)) {
			int k = (x.t->k == LT_F64 || y.t->k == LT_F64) ? LT_F64 : LT_F32;
			return CV(fmt("pow%s(%s, %s)", k == LT_F64 ? "" : "f", to_flt(x, k).e, to_flt(y, k).e), lt_k(k));
		}
		ctil_error(form, "EXPT of integers is not lowered (fold it at transpile time)");
	}
	if (NV_EQ(nv, NV(SQRT))) {
		cv x = lw(c, car(a), 1);
		if (x.t->k == LT_F64)
			return CV(fmt(PFX "rf64(sqrt(%s))", x.e), x.t);
		return CV(fmt(PFX "rf32(sqrtf(%s))", to_flt(x, LT_F32).e), lt_k(LT_F32));
	}
	if (NV_EQ(nv, NV(pct_FLOAT_BITS))) {
		cv x = lw(c, car(a), 1);
		if (x.t->k == LT_F64)
			return CV(fmt(PFX "f64_bits(%s)", x.e), lt_int(0, 64));
		if (x.t->k == LT_F32)
			return CV(fmt(PFX "f32_bits(%s)", x.e), lt_int(0, 32));
		ctil_error(form, "%%FLOAT-BITS of a non-float");
	}
	if (NV_EQ(nv, NV(pct_BITS_FLOAT))) {
		cv x = need_int(lw(c, car(a), 1), form);
		if (car(CDR(a)) != NIL)
			return CV(fmt(PFX "bits_f64((uint64_t)(%s))", x.e), lt_k(LT_F64));
		return CV(fmt(PFX "bits_f32((uint32_t)(%s))", x.e), lt_k(LT_F32));
	}
	if (NV_EQ(nv, NV(pct_BE_GATHER))) { /* (%be-gather w v a b n): be_gather_rewrite's */
		iv wv;
		cv v, arr, b, nb;
		unsigned w;
		if (!const_int(c, car(a), &wv) || !iv_fits_u64(wv) || iv_lo(wv) == 0 || iv_lo(wv) > 128)
			ctil_error(form, "%%BE-GATHER's width is not a constant from 1 to 128");
		w = (unsigned)iv_lo(wv);
		v = need_int(lw(c, car(CDR(a)), 1), form);
		arr = lw(c, car(CDR(CDR(a))), 1);
		b = need_int(lw(c, car(CDR(CDR(CDR(a)))), 1), form);
		nb = need_int(lw(c, car(CDR(CDR(CDR(CDR(a))))), 1), form);
		if (arr.t->k != LT_ARRAY || arr.t->elem->k != LT_INT || arr.t->elem->bits != 8 || arr.t->elem->sgn)
			ctil_error(form, "%%BE-GATHER of %s, not a byte array", lt_str(arr.t));
		{
			char *e = fmt(PFX "be_gather(%s, (const uint8_t *)(%s), %ld, %s, %s, %u, %s)",
				      conv(c, v, lt_int(0, 128), form), arr.e, arr.t->n, to_dom(b, 0, form),
				      to_dom(nb, 0, form), w, where(form));
			return w > 64 ? CV(e, lt_int(0, w)) : CV(fmt(PFX "lo64(%s)", e), lt_int(0, w));
		}
	}
	if (NV_EQ(nv, NV(pct_BE_SCATTER))) { /* (%be-scatter a b n v): be_scatter_rewrite's */
		cv arr = lw(c, car(a), 1), b, nb, v;
		b = need_int(lw(c, car(CDR(a)), 1), form);
		nb = need_int(lw(c, car(CDR(CDR(a))), 1), form);
		v = need_int(lw(c, car(CDR(CDR(CDR(a)))), 1), form);
		if (arr.t->k != LT_ARRAY || arr.t->elem->k != LT_INT || arr.t->elem->bits != 8 || arr.t->elem->sgn)
			ctil_error(form, "%%BE-SCATTER into %s, not a byte array", lt_str(arr.t));
		emit(c, PFX "be_scatter((uint8_t *)(%s), %s, %s, %s, %s, %s);", arr.e, arr_bound(arr.t), to_dom(b, 0, form),
		     to_dom(nb, 0, form), conv(c, v, lt_int(0, 128), form), where(form));
		return CV("0", lt_k(LT_NIL));
	}
	if (NV_EQ(nv, NV(pct_BE_WORD64))) { /* (%be-word64 a b): loop_widen_rewrite's */
		cv arr = lw(c, car(a), 1), b = need_int(lw(c, car(CDR(a)), 1), form);
		if (arr.t->k != LT_ARRAY || arr.t->elem->k != LT_INT || arr.t->elem->bits != 8 || arr.t->elem->sgn)
			ctil_error(form, "%%BE-WORD64 of %s, not a byte array", lt_str(arr.t));
		return CV(fmt(PFX "be_word64((const uint8_t *)(%s), %s, %s, %s)", arr.e, arr_bound(arr.t),
			      to_dom(b, 0, form), where(form)),
			  lt_int(0, 64));
	}
	if (NV_EQ(nv, NV(pct_MEM_GET)) || NV_EQ(nv, NV(pct_MEM_PUT))) { /* (%mem-get a b e n): byte_copy_rewrite's */
		int get = n[5] == 'G';
		cv arr = lw(c, car(a), 1), b, e, nb;
		b = need_int(lw(c, car(CDR(a)), 1), form);
		e = need_int(lw(c, car(CDR(CDR(a))), 1), form);
		nb = need_int(lw(c, car(CDR(CDR(CDR(a)))), 1), form);
		if (arr.t->k != LT_ARRAY || arr.t->elem->k != LT_INT || arr.t->elem->bits != 8 || arr.t->elem->sgn)
			ctil_error(form, "%s of %s, not a byte array", n, lt_str(arr.t));
		emit(c, PFX "host_mem_%s((uint8_t *)(%s) + (%s), (uint32_t)(%s), (uint32_t)(%s));", get ? "get" : "put",
		     arr.e, to_dom(b, 0, form), to_dom(e, 0, form), to_dom(nb, 0, form));
		return CV("0", lt_k(LT_NIL));
	}
	if (NV_EQ(nv, NV(pct_PAGED_SCOPE))) { /* (%paged-scope (fn...) loop): paged_scope_rewrite's */
		L f, saved = ABSENT;
		char **sv;
		int k = 0, i;
		for (f = car(a); CONSP(f); f = CDR(f))
			k++;
		sv = ctil_alloc(sizeof(char *) * (size_t)(k ? k : 1));
		for (f = car(a), i = 0; CONSP(f); f = CDR(f), i++) {
			char *open = mangle("pgo_", CAR(f));
			pg_declare(CAR(f));
			sv[i] = newtmp(c, "pgs");
			emit(c, "int %s = %s;", sv[i], open);
			emit(c, "if (!%s)", sv[i]);
			emit(c, "\t%s++;", mangle("pgg_", CAR(f)));
			emit(c, "%s = 1;", open);
		}
		saved = pg_inner;
		pg_inner = car(CDR(a));
		lw(c, car(CDR(a)), 0);
		pg_inner = saved;
		for (f = car(a), i = 0; CONSP(f); f = CDR(f), i++)
			emit(c, "%s = %s;", mangle("pgo_", CAR(f)), sv[i]);
		return CV("0", lt_k(LT_NIL));
	}
	if (NV_EQ(nv, NV(pct_STRUCT_REF)))
		return lw_struct_ref(c, form, 0);
	if (NV_EQ(nv, NV(pct_STRUCT_SET)))
		return lw_struct_ref(c, form, 1);
	if (NV_EQ(nv, NV(AREF)) || NV_EQ(nv, NV(SVREF)) || NV_EQ(nv, NV(ELT)) || NV_EQ(nv, NV(ROW_MAJOR_AREF)))
		return lw_aref(c, form, 0);
	if (NV_EQ(nv, NV(pct_SET_SVREF)))
		return lw_aref(c, form, 1);
	if (NV_EQ(nv, NV(LENGTH)) || NV_EQ(nv, NV(ARRAY_TOTAL_SIZE))) {
		cv x = lw(c, car(a), 1);
		if (x.t->k != LT_ARRAY)
			ctil_error(form, "LENGTH at run time needs an array");
		if (x.t->ne)
			return CV(fmt("((uint32_t)%s)", x.t->ne), lt_int(0, 32));
		return int_lit(iv_from_i64(x.t->n));
	}
	if (NV_EQ(nv, NV(VALUES))) {
		if (a == NIL)
			return CV("0", lt_k(LT_NIL));
		if (CDR(a) != NIL)
			return lw_values(c, form);
		return lw(c, car(a), want); /* (values x): one value, x's first */
	}
	if (NV_EQ(nv, NV(FUNCALL))) {
		L f = car(a);
		L name = ABSENT;
		if (CONSP(f) && (CAR(f) == S_FUNCTION || CAR(f) == S_QUOTE))
			name = fn_name_sym(car(CDR(f)));
		if (name == ABSENT)
			ctil_error(form, "FUNCALL at run time needs a constant function name");
		if (NV_EQ(SYM_NV(name), NV(setf_AREF)) || NV_EQ(SYM_NV(name), NV(setf_SVREF)) ||
		    NV_EQ(SYM_NV(name), NV(setf_ELT)))
			return lw_aref(c, form, 2);
		{
			L h = host_entry(name);
			L f2 = cons(name, CDR(a));
			OBJ_FILE(f2) = OBJ_FILE(form);
			OBJ_LINE(f2) = OBJ_LINE(form);
			if (h != ABSENT)
				return lw_host_call(c, h, f2);
			return lw_call(c, name, CDR(a), f2);
		}
	}
	if (NV_EQ(nv, NV(pct_CALL_REQUIRED))) {
		/* a call whose &optional/&key arguments are all supplied positionally */
		L fsym = car(a);
		L fn = SYM_FN(fsym), p, req = NIL;
		/* strip lambda-list keywords into a positional list */
		for (p = FN_PARAMS(fn); CONSP(p); p = CDR(p))
			if (CAR(p) != S_OPTIONAL && CAR(p) != S_KEY && CAR(p) != S_ALLOW_OTHER_KEYS) {
				L x = CAR(p);
				L var = CONSP(x) ? CAR(x) : x;
				if (CONSP(var))
					var = car(CDR(var));
				req = cons(var, req);
			}
		req = nreverse(req);
		{
			/* lower via a positional twin of the function */
			L twin_name = getprop_sym(fsym, S_P_POSITIONAL_TWIN);
			if (twin_name == NIL) {
				L clo = obj_clone(fn);
				char buf[600];
				FN_PARAMS(clo) = req;
				snprintf(buf, sizeof buf, "%s/POS", SYM_NAME(fsym));
				twin_name = make_symbol(buf);
				SYM_FN(twin_name) = clo;
				SYM_FLAGS(twin_name) |= SF_FBOUND;
				{
					L pl = SYM_PLIST(fsym);
					SYM_PLIST(fsym) = cons(S_P_POSITIONAL_TWIN, cons(twin_name, pl));
				}
			}
			return lw_call(c, twin_name, CDR(a), form);
		}
	}
	if (NV_EQ(nv, NV(pct_SLOT_OFFSET))) {
		/* (%slot-offset 'type 'slot): the slot's byte offset in the C struct */
		L ts = car(a), sl = car(CDR(a)), s;
		int idx = 0;
		if (CONSP(ts) && CAR(ts) == S_QUOTE)
			ts = car(CDR(ts));
		if (CONSP(sl) && CAR(sl) == S_QUOTE)
			sl = car(CDR(sl));
		if (!is_struct_name(ts) || !SYMBOLP(sl))
			ctil_error(form, "%%SLOT-OFFSET needs a struct name and a slot name");
		for (s = struct_slots(ts); CONSP(s); s = CDR(s), idx++)
			if (NV_EQ(SYM_NV(car(CAR(s))), SYM_NV(sl)))
				break;
		if (!CONSP(s))
			ctil_error(form, "%s has no slot %s", SYM_NAME(ts), SYM_NAME(sl));
		need_struct(ts);
		return CV(fmt("((uint32_t)offsetof(struct %s, %s))", struct_cname(ts), slot_path(ts, idx)), lt_int(0, 32));
	}
	if (NV_EQ(nv, NV(pct_ENTRY_ADDRESS))) {
		/* (%entry-address 'name): the host address of an entry's C function */
		L name = car(a), entries = sym_in("CORE", "*CTIL-ENTRIES*"), e;
		if (CONSP(name) && CAR(name) == S_QUOTE)
			name = car(CDR(name));
		if (entries == ABSENT)
			entries = sym_in("COMMON-LISP-USER", "*CTIL-ENTRIES*");
		if (entries != ABSENT && (SYM_FLAGS(entries) & SF_BOUND))
			for (e = SYM_VALUE(entries); CONSP(e); e = CDR(e))
				if (car(CAR(e)) == name) {
					addr_entry_add(name);
					return CV(fmt("((uint64_t)(uintptr_t)&" PFX "%s)", STR_P(cdr(CAR(e)))), lt_int(0, 64));
				}
		ctil_error(form, "%%ENTRY-ADDRESS: %s is not an entry (define-entry)", SYMBOLP(name) ? SYM_NAME(name) : "?");
	}
	if (NV_EQ(nv, NV(pct_STRUCT_TYPEP))) {
		cv x = lw(c, car(a), 1);
		L ts = car(CDR(a));
		if (CONSP(ts))
			ts = car(CDR(ts));
		return CV(x.t->k == LT_STRUCT && struct_isa(x.t->sname, ts) ? "1" : "0", lt_k(LT_BOOL));
	}
	if (NV_EQ(nv, NV(ERROR)))
		ctil_error(form, "ERROR has no runtime representation (use a host trap)");
	*handled = 0;
	return CV(NULL, NULL);
}

/* ---- specialisations ---------------------------------------------------------------- */

static spec *get_spec(L sym, L fn, lt **plt, int n, L form)
{
	spec *s;
	sym_specs *mine = specs_of(sym, 0);
	int i, k;
	(void)form;
	for (k = 0; mine && k < mine->n; k++) {
		s = mine->v[k];
		if (s->nargs != n)
			continue;
		for (i = 0; i < n; i++)
			if (!lt_same(s->plt[i], plt[i]))
				break;
		if (i == n)
			return s;
	}
	mine = specs_of(sym, 1);
	if (mine->n == mine->cap) {
		int cap = mine->cap ? 2 * mine->cap : 4;
		spec **v = realloc(mine->v, sizeof *v * (size_t)cap);
		if (!v)
			ctil_error(form, "lowering: no memory for %d specs of %s", cap, SYM_NAME(sym));
		mine->v = v;
		mine->cap = cap;
	}
	for (i = 0; i < n; i++)
		if (plt[i]->k == LT_INT && plt[i]->isconst) {
			mine->nconst++;
			break;
		}
	s = ctil_alloc(sizeof *s);
	memset(s, 0, sizeof *s);
	s->sym = sym;
	s->fn = fn;
	s->nargs = n;
	s->plt = plt;
	s->ret = lt_k(LT_BOT);
	s->cname = fmt("%s_%d", mangle("f_", sym), ++spec_counter);
	s->id = (uint32_t)spec_counter;
	s->next = specs;
	specs = s;
	mine->v[mine->n++] = s;
	return s;
}

static void lower_spec(spec *s)
{
	int iter;
	L params = FN_PARAMS(s->fn), body;
	L save_pkg = code_pkg;
	const char *save_fn = lowering_fn;
	sbuf *save_par = par_out;
	int save_count = par_count, save_depth = indep_depth;
	pfacts *save_pf = pf_cur;
	int save_pfd = pf_depth;
	uint32_t save_pfm = pf_mult, save_pfc = pf_const_next;
	s->state = 1;
	if (!s->facts)
		s->facts = ctil_alloc(sizeof *s->facts);
	code_pkg = FN_PKG(s->fn);
	lowering_fn = SYM_NAME(s->sym);
	for (iter = 0; iter < 32; iter++) {
		fctx c;
		sbuf out = {0, 0, 0}, proto = {0, 0, 0}, par = {0, 0, 0};
		par_out = &par;
		par_count = 0;
		indep_depth = 0;
		/* the facts of this iteration's body: the last iteration's stay */
		memset(s->facts, 0, sizeof *s->facts);
		s->has_text_host = 0;
		pf_cur = s->facts;
		pf_depth = 0;
		pf_mult = 1;
		pf_const_next = 0;
		L p;
		int i;
		cv r;
		lt *ret;
		memset(&c, 0, sizeof c);
		c.out = &out;
		c.ind = 1;
		c.sp = s;
		c.fenv = FN_FENV(s->fn);
		s->ret_used_while_lowering = 0;
		s->redo = 0;
		s->provisional = 0;
		for (i = 0, p = params; i < s->nargs; i++, p = CDR(p)) {
			var *v = bind_local(&c, CAR(p), s->plt[i], 1, ABSENT);
			v->c = param_name(CAR(p), i);
			if ((s->plt[i]->k == LT_INT || s->plt[i]->k == LT_KW) && s->plt[i]->isconst) {
				v->has_const = 1;
				v->cval = s->plt[i]->cval;
			}
		}
		body = parse_body(FN_BODY(s->fn), NULL, NULL);
		c.mv_here = 1; /* a function may return multiple values */
		r = lw_progn(&c, body, 1);
		ret = (r.e && r.t->k != LT_NONE) ? lt_clamp(r.t) : (r.t && r.t->k == LT_BOT ? lt_k(LT_BOT) : lt_k(LT_NONE));
		if (r.t && r.t->k == LT_ARRAY && r.t->local)
			ctil_error(s->fn, "%s returns a local array (MAKE-ARRAY), whose storage ends with the function",
				   SYM_NAME(s->sym));
		if (r.e && r.t->k != LT_NONE && r.t->k != LT_BOT && ret->k != LT_NONE && ret->k != LT_NIL)
			emit(&c, "return %s;", conv(&c, r, ret, s->fn));
		{
			int changed = c.changed || (s->ret_used_while_lowering && !lt_same(ret, s->ret)) || s->redo;
			s->iters++;
			s->ret = ret;
			if (changed) {
				free(out.p);
				free(par.p);
				continue;
			}
			sb_printf(&proto, "static %s %s(", ret->k == LT_NONE || ret->k == LT_BOT || ret->k == LT_NIL ? "void" : lt_ctype(ret),
				  s->cname);
			for (i = 0, p = params; i < s->nargs; i++, p = CDR(p))
				sb_printf(&proto, "%s%s %s", i ? ", " : "", lt_ctype(s->plt[i]), param_name(CAR(p), i));
			if (!s->nargs)
				sb_add(&proto, "void");
			sb_add(&proto, ")");
			s->proto = sb_take(&proto);
			s->code = sb_take(&out);
			s->par = par.p ? sb_take(&par) : NULL;
			break;
		}
	}
	if (iter == 32)
		ctil_error(s->fn, "types of %s do not settle", SYM_NAME(s->sym));
	if (s->ret->k == LT_BOT && !s->provisional)
		s->ret = lt_k(LT_NONE);
	/* lowered with an outer spec's unknown return: lowered again at its next call
	 * (the outer spec's next iteration) or at the end (lower_pending) */
	s->state = s->provisional ? 0 : 2;
	code_pkg = save_pkg;
	lowering_fn = save_fn;
	par_out = save_par;
	par_count = save_count;
	indep_depth = save_depth;
	pf_cur = save_pf;
	pf_depth = save_pfd;
	pf_mult = save_pfm;
	pf_const_next = save_pfc;
}

/* ---- globals and data ------------------------------------------------------------- */

static lt *type_of_value(L v, L form)
{
	if (KIND(v) == K_STRUCT) {
		lt *t = lt_new(LT_STRUCT);
		t->sname = STRUCT_TYPE(v);
		return t;
	}
	if (KIND(v) == K_FLT)
		return lt_k(FLT_DBL(v) ? LT_F64 : LT_F32);
	if (v == T || v == NIL)
		return lt_k(LT_BOOL);
	if (INTP(v))
		return iv_negp(INT_IV(v)) ? lt_int(1, 64) : lt_int(0, 64);
	if (SYMBOLP(v) && is_keyword(v))
		return lt_k(LT_KW);
	if (KIND(v) == K_PVEC && PVEC_N(v) > 0) {
		/* a packed vector: its element type */
		lt *t = lt_new(LT_ARRAY);
		int ty = PVEC_TYPE(v);
		t->elem = ty == PV_SINGLE ? lt_k(LT_F32) : ty == PV_DOUBLE ? lt_k(LT_F64) : lt_int(ty < 0, ty < 0 ? -ty : ty);
		t->n = (long)PVEC_N(v);
		return t;
	}
	if (KIND(v) == K_VEC && VEC_N(v) > 0) {
		/* a simple-vector: its elements' one type (structs of one name, or integers, as wide as
		 * every element needs; a struct element is stored in the array, as a struct slot is) */
		lt *t = lt_new(LT_ARRAY), *e = NULL;
		size_t i, j;
		for (i = 0; i < VEC_N(v); i++) {
			L x = VEC_P(v)[i];
			lt *xt;
			if (KIND(x) == K_STRUCT) {
				/* stored in the array: one struct twice would become two */
				for (j = 0; j < i; j++)
					if (VEC_P(v)[j] == x)
						ctil_error(form, "the vector of this global holds one struct at elements %zu and %zu: an array element is a struct's storage, not a reference", j, i);
				xt = lt_new(LT_STRUCT);
				xt->sname = STRUCT_TYPE(x);
			} else if (INTP(x))
				xt = iv_negp(INT_IV(x)) ? lt_int(1, len_of_iv(INT_IV(x)) + 1) : lt_int(0, len_of_iv(INT_IV(x)) ? len_of_iv(INT_IV(x)) : 1);
			else
				ctil_error(form, "declaim the type of this global: element %zu of its vector has no default runtime type", i);
			if (!e)
				e = xt;
			else if (e->k == LT_STRUCT || xt->k == LT_STRUCT) {
				if (e->k != xt->k || e->sname != xt->sname)
					ctil_error(form, "declaim the type of this global: its vector's elements differ in type (%s, %s)",
						   lt_str(e), lt_str(xt));
			} else
				e = lt_join(e, xt);
		}
		if (e->k == LT_INT)
			e = e->sgn ? lt_int(1, 64) : lt_int(0, 64);
		t->elem = e;
		t->n = (long)VEC_N(v);
		return t;
	}
	ctil_error(form, "declaim the type of this global: its value has no default runtime type");
}

typedef struct {
	L key; /* ABSENT = empty */
	gvar *val;
} gvar_slot;

static gvar_slot *gvar_ht;
static size_t gvar_ht_cap, gvar_ht_n;

static gvar *gvar_ht_find(L sym)
{
	size_t mask, s;
	if (!gvar_ht_cap)
		return NULL;
	mask = gvar_ht_cap - 1;
	s = sym_hash_l(sym) & mask;
	for (;;) {
		L k = gvar_ht[s].key;
		if (k == ABSENT)
			return NULL;
		if (k == sym)
			return gvar_ht[s].val;
		s = (s + 1) & mask;
	}
}

static void gvar_ht_put(L sym, gvar *g)
{
	size_t mask, s;
	if ((gvar_ht_n + 1) * 2 > gvar_ht_cap) {
		size_t ncap = gvar_ht_cap ? gvar_ht_cap * 2 : 256, i;
		gvar_slot *nt = malloc(ncap * sizeof *nt);
		if (!nt) {
			fputs("ctil: out of memory\n", stderr);
			exit(2);
		}
		for (i = 0; i < ncap; i++) {
			nt[i].key = ABSENT;
			nt[i].val = NULL;
		}
		mask = ncap - 1;
		for (i = 0; i < gvar_ht_cap; i++)
			if (gvar_ht[i].key != ABSENT) {
				s = sym_hash_l(gvar_ht[i].key) & mask;
				while (nt[s].key != ABSENT)
					s = (s + 1) & mask;
				nt[s] = gvar_ht[i];
			}
		free(gvar_ht);
		gvar_ht = nt;
		gvar_ht_cap = ncap;
	}
	mask = gvar_ht_cap - 1;
	s = sym_hash_l(sym) & mask;
	while (gvar_ht[s].key != ABSENT && gvar_ht[s].key != sym)
		s = (s + 1) & mask;
	if (gvar_ht[s].key == ABSENT)
		gvar_ht_n++;
	gvar_ht[s].key = sym;
	gvar_ht[s].val = g;
}

static gvar *get_gvar(L sym, L form)
{
	gvar *g;
	L ty;
	const char *hcname = NULL;
	int htls = 0, hvol = 0;
	g = gvar_ht_find(sym);
	if (g)
		return g;
	if (!(SYM_FLAGS(sym) & SF_BOUND))
		ctil_error(form, "global %s has no value", SYM_NAME(sym));
	g = ctil_alloc(sizeof *g);
	g->sym = sym;
	if (host_var_spec(sym, &hcname, &htls, &hvol) && hcname) {
		g->is_host_var = 1;
		g->host_cname = hcname;
		g->cname = fmt(PFX "%s", hcname);
		g->is_tls = htls;
		g->is_volatile = hvol;
		g->expr = g->cname;
	} else {
		g->cname = mangle("g_", sym);
		g->is_tls = core_list_has("*CTIL-TLS-GLOBALS*", sym);
		g->expr = g->is_tls ? fmt("ctil_tls.%s", g->cname) : g->cname;
	}
	ty = getprop_sym(sym, S_P_TYPE);
	/* a declared SIMPLE-VECTOR (its elements of type T) takes its element type from the value */
	if (CONSP(ty) && sym_is(CAR(ty), NV(SIMPLE_VECTOR))) {
		g->t = type_of_value(SYM_VALUE(sym), form);
		if (g->t->k != LT_ARRAY || (CONSP(CDR(ty)) && INTP(CAR(CDR(ty))) && iv_to_i64(INT_IV(CAR(CDR(ty)))) != g->t->n))
			ctil_error(form, "the value of this global is not a %s", print_to_string(ty, 1));
	} else
		g->t = ty != NIL ? lt_parse(ty, form) : type_of_value(SYM_VALUE(sym), form);
	if (g->t->k == LT_STRUCT)
		need_struct(g->t->sname);
	if (g->t->k == LT_ARRAY && g->t->elem->k == LT_STRUCT)
		need_struct(g->t->elem->sname);
	g->next = gvars;
	gvars = g;
	gvar_ht_put(sym, g);
	return g;
}

typedef struct {
	L key; /* ABSENT = empty */
	sdef *val;
} sdef_slot;

static sdef_slot *sdef_ht;
static size_t sdef_ht_cap, sdef_ht_n;

static sdef *sdef_ht_find(L name)
{
	size_t mask, s;
	if (!sdef_ht_cap)
		return NULL;
	mask = sdef_ht_cap - 1;
	s = sym_hash_l(name) & mask;
	for (;;) {
		L k = sdef_ht[s].key;
		if (k == ABSENT)
			return NULL;
		if (k == name)
			return sdef_ht[s].val;
		s = (s + 1) & mask;
	}
}

static void sdef_ht_put(L name, sdef *d)
{
	size_t mask, s;
	if ((sdef_ht_n + 1) * 2 > sdef_ht_cap) {
		size_t ncap = sdef_ht_cap ? sdef_ht_cap * 2 : 128, i;
		sdef_slot *nt = malloc(ncap * sizeof *nt);
		if (!nt) {
			fputs("ctil: out of memory\n", stderr);
			exit(2);
		}
		for (i = 0; i < ncap; i++) {
			nt[i].key = ABSENT;
			nt[i].val = NULL;
		}
		mask = ncap - 1;
		for (i = 0; i < sdef_ht_cap; i++)
			if (sdef_ht[i].key != ABSENT) {
				s = sym_hash_l(sdef_ht[i].key) & mask;
				while (nt[s].key != ABSENT)
					s = (s + 1) & mask;
				nt[s] = sdef_ht[i];
			}
		free(sdef_ht);
		sdef_ht = nt;
		sdef_ht_cap = ncap;
	}
	mask = sdef_ht_cap - 1;
	s = sym_hash_l(name) & mask;
	while (sdef_ht[s].key != ABSENT && sdef_ht[s].key != name)
		s = (s + 1) & mask;
	if (sdef_ht[s].key == ABSENT)
		sdef_ht_n++;
	sdef_ht[s].key = name;
	sdef_ht[s].val = d;
}

static void need_struct(L name)
{
	sdef *d;
	L slots, s;
	int i;
	if (sdef_ht_find(name))
		return;
	d = ctil_alloc(sizeof *d);
	d->name = name;
	d->next = sdefs;
	sdefs = d;
	sdef_ht_put(name, d);
	/* dependencies first: parent and embedded structs */
	if (struct_parent(name) != NIL)
		need_struct(struct_parent(name));
	slots = getprop_sym(name, S_P_STRUCT_OWN_SLOTS);
	for (s = slots; CONSP(s); s = CDR(s)) {
		lt *t = lt_parse(car(CDR(CDR(CAR(s)))), CAR(s));
		if (t && t->k == LT_STRUCT)
			need_struct(t->sname);
		if (t && t->k == LT_ARRAY && t->elem->k == LT_STRUCT)
			need_struct(t->elem->sname);
	}
	{
		sbuf sb = {0, 0, 0};
		const char *hc = host_struct_raw_cname(name);
		char *guard = hc ? c_ident_case(hc, 1) : NULL;
		if (guard)
			sb_printf(&sb, "#ifndef CTIL_HOST_STRUCT_%s\n#define CTIL_HOST_STRUCT_%s\n", guard, guard);
		sb_printf(&sb, "struct %s {\n", struct_cname(name));
		if (struct_parent(name) != NIL)
			sb_printf(&sb, "\tstruct %s base;\n", struct_cname(struct_parent(name)));
		for (i = 0, s = slots; CONSP(s); s = CDR(s), i++) {
			lt *t = lt_parse(car(CDR(CDR(CAR(s)))), CAR(s));
			char *f = field_cname(name, car(CAR(s)));
			if (!t)
				ctil_error(CAR(s), "slot %s of %s needs a :type for run time", SYM_NAME(car(CAR(s))), SYM_NAME(name));
			if (t->k == LT_STRUCT)
				sb_printf(&sb, "\tstruct %s %s;\n", struct_cname(t->sname), f);
			else if (t->k == LT_ARRAY)
				sb_printf(&sb, "\t%s %s[%ld];\n",
					  t->elem->k == LT_STRUCT ? fmt("struct %s", struct_cname(t->elem->sname)) : lt_ctype(t->elem),
					  f, t->n);
			else
				sb_printf(&sb, "\t%s %s;\n", lt_ctype(t), f);
		}
		if (i == 0 && struct_parent(name) == NIL)
			sb_add(&sb, "\tchar empty_;\n");
		sb_add(&sb, "};\n");
		if (guard)
			sb_add(&sb, "#endif\n");
		sb_add(&sb, "\n");
		sb_add(&structs_out, sb.p);
		if (hc)
			sb_add(&host_structs_out, sb.p);
		free(sb.p);
	}
}

static void emit_init(sbuf *b, L v, lt *t, L form);

static void emit_struct_init(sbuf *b, L v, L sname, L form)
{
	L slots = struct_slots(sname), parent = struct_parent(sname);
	int np = parent != NIL ? list_length(struct_slots(parent)) : 0, i;
	L s;
	if (KIND(v) != K_STRUCT)
		ctil_error(form, "struct value expected in global initialiser");
	sb_add(b, "{");
	if (parent != NIL) {
		/* the parent's part, from the first np slots: SNAME, not V's type, says the layout */
		emit_struct_init(b, v, parent, form);
		sb_add(b, ", ");
	}
	for (i = 0, s = slots; CONSP(s); s = CDR(s), i++) {
		if (i < np)
			continue;
		if (i > np)
			sb_add(b, ", ");
		emit_init(b, STRUCT_SLOTS(v)[i], lt_parse(car(CDR(CDR(CAR(s)))), CAR(s)), form);
	}
	if (i == 0 && parent == NIL)
		sb_add(b, "0");
	sb_add(b, "}");
}

static void emit_init(sbuf *b, L v, lt *t, L form)
{
	switch (t->k) {
	case LT_KW:
		if (!SYMBOLP(v) || !is_keyword(v))
			ctil_error(form, "keyword expected in initialiser, got %s", print_to_string(v, 1));
		sb_printf(b, "%d", kw_id(v));
		break;
	case LT_INT:
		if (!INTP(v))
			ctil_error(form, "integer expected in initialiser, got %s", print_to_string(v, 1));
		if (wcls_t(t) == 512) {
			const iv wide = INT_IV(v);
			const uint64_t *w = wide.w;
			sb_printf(b,
				  "{.lo = {.lo = {.lo = UINT64_C(0x%llx), .hi = UINT64_C(0x%llx)}, "
				  ".hi = {.lo = UINT64_C(0x%llx), .hi = UINT64_C(0x%llx)}}, "
				  ".hi = {.lo = {.lo = UINT64_C(0x%llx), .hi = UINT64_C(0x%llx)}, "
				  ".hi = {.lo = UINT64_C(0x%llx), .hi = UINT64_C(0x%llx)}}}",
				  (unsigned long long)w[0], (unsigned long long)w[1], (unsigned long long)w[2],
				  (unsigned long long)w[3], (unsigned long long)w[4], (unsigned long long)w[5],
				  (unsigned long long)w[6], (unsigned long long)w[7]);
		} else if (wcls_t(t) == 256)
			sb_printf(b,
				  "{.lo = {.lo = UINT64_C(0x%llx), .hi = UINT64_C(0x%llx)}, "
				  ".hi = {.lo = UINT64_C(0x%llx), .hi = UINT64_C(0x%llx)}}",
				  (unsigned long long)INT_IV(v).w[0], (unsigned long long)INT_IV(v).w[1], (unsigned long long)INT_IV(v).w[2],
				  (unsigned long long)INT_IV(v).w[3]);
		else if (is_wide_t(t))
			sb_printf(b, "{.lo = UINT64_C(0x%llx), .hi = UINT64_C(0x%llx)}", (unsigned long long)INT_IV(v).w[0],
				  (unsigned long long)INT_IV(v).w[1]);
		else {
			cv lit = int_lit(INT_IV(v));
			if (!lit.e)
				ctil_error(form, "initial value exceeds 64 bits");
			sb_add(b, lit.e);
		}
		break;
	case LT_BOOL:
		sb_add(b, v == NIL ? "0" : "1");
		break;
	case LT_F32:
	case LT_F64:
		sb_add(b, flt_lit(KIND(v) == K_FLT ? FLT_V(v) : iv_to_double(INT_IV(v)), t->k == LT_F64));
		break;
	case LT_STRUCT:
		emit_struct_init(b, v, t->sname, form);
		break;
	case LT_ARRAY: {
		size_t i, n;
		if (!arrp(v) && KIND(v) != K_STR)
			ctil_error(form, "vector expected in array initialiser");
		n = arrp(v) ? arr_n(v) : STR_N(v);
		if ((long)n != t->n)
			ctil_error(form, "array initialiser has %zu elements, type says %ld", n, t->n);
		/* trailing zeros are implicit in C; a boolean's zero is NIL, so an
		   integer 0 in a boolean array is not one to drop (it reads as 1) */
		if (KIND(v) == K_VEC && t->elem->k == LT_INT)
			while (n > 0 && (VEC_P(v)[n - 1] == NIL ||
					 (INTP(VEC_P(v)[n - 1]) && iv_sign(INT_IV(VEC_P(v)[n - 1])) == 0)))
				n--;
		if (KIND(v) == K_PVEC && t->elem->k == LT_INT && PVEC_TYPE(v) != PV_SINGLE && PVEC_TYPE(v) != PV_DOUBLE)
			while (n > 0 && pv_zero_at(v, n - 1))
				n--;
		sb_add(b, "{");
		for (i = 0; i < n; i++) {
			if (i)
				sb_add(b, i % 16 ? ", " : ",\n\t");
			if (KIND(v) == K_STR)
				sb_printf(b, "%u", (unsigned char)STR_P(v)[i]);
			else
				emit_init(b, arr_ref(v, i), t->elem, form);
		}
		if (!n) {
			/* A wide array element is itself an aggregate in C. */
			if (is_wide_t(t->elem))
				emit_init(b, mk_int(iv_from_i64(0)), t->elem, form);
			else
				sb_add(b, "0");
		}
		sb_add(b, "}");
		break;
	}
	default:
		ctil_error(form, "unsupported global initialiser type %s", lt_str(t));
	}
}

static int value_zero(L v, lt *t);
static int leaf_same(L a, L b, lt *t);

/* whether a packed vector V's bytes say what value_zero and leaf_same say of its elements as leaves of
 * type T: an integer type that is not wide, or a float of the same kind. Then two elements are the same leaf
 * when their bytes are, and a zero leaf when its bytes are all zero; else each element is read as a value */
static int pv_raw(L v, lt *t)
{
	int ty = PVEC_TYPE(v);
	if (ty == PV_SINGLE)
		return t->k == LT_F32;
	if (ty == PV_DOUBLE)
		return t->k == LT_F64;
	return t->k == LT_INT && !is_wide_t(t);
}

/* element I of vector V (of either kind) is a zero leaf of type T */
static int elt_zero(L v, size_t i, lt *t)
{
	if (KIND(v) == K_PVEC && pv_raw(v, t))
		return pv_zero_at(v, i);
	return value_zero(arr_ref(v, i), t);
}

/* elements I and J of vector V (of either kind) are the same leaf of type T (leaf_same) */
static int elt_same(L v, size_t i, size_t j, lt *t)
{
	if (KIND(v) == K_PVEC && pv_raw(v, t)) {
		size_t w = pv_size(PVEC_TYPE(v));
		return !memcmp((const char *)PVEC_P(v) + i * w, (const char *)PVEC_P(v) + j * w, w);
	}
	return leaf_same(arr_ref(v, i), arr_ref(v, j), t);
}

/* a value every leaf of which is zero: C takes one {0} for such a value, which no compiler
   asks for more braces around (an all-zero vector of structs asked for them, and -Werror makes
   the request an error) */
typedef struct {
	lt *t;
	const char *fname;
} slayout_slot;

typedef struct {
	L sname; /* ABSENT = empty */
	L parent;
	int np;
	int nslots;
	slayout_slot *slots;
} slayout;

static slayout *slayout_ht;
static size_t slayout_cap, slayout_n;

static slayout *get_slayout(L sname)
{
	size_t mask, s;
	if (slayout_cap) {
		mask = slayout_cap - 1;
		s = sym_hash_l(sname) & mask;
		for (;;) {
			L k = slayout_ht[s].sname;
			if (k == ABSENT)
				break;
			if (k == sname)
				return &slayout_ht[s];
			s = (s + 1) & mask;
		}
	}
	if ((slayout_n + 1) * 2 > slayout_cap) {
		size_t ncap = slayout_cap ? slayout_cap * 2 : 128, i;
		slayout *nt = malloc(ncap * sizeof *nt);
		if (!nt) {
			fputs("ctil: out of memory\n", stderr);
			exit(2);
		}
		for (i = 0; i < ncap; i++) {
			nt[i].sname = ABSENT;
			nt[i].slots = NULL;
		}
		mask = ncap - 1;
		for (i = 0; i < slayout_cap; i++)
			if (slayout_ht[i].sname != ABSENT) {
				s = sym_hash_l(slayout_ht[i].sname) & mask;
				while (nt[s].sname != ABSENT)
					s = (s + 1) & mask;
				nt[s] = slayout_ht[i];
			}
		free(slayout_ht);
		slayout_ht = nt;
		slayout_cap = ncap;
	}
	{
		L slots = struct_slots(sname), parent = struct_parent(sname), sl;
		int np = parent != NIL ? list_length(struct_slots(parent)) : 0;
		int nslots = list_length(slots), i;
		slayout_slot *arr = ctil_alloc(sizeof *arr * (size_t)(nslots ? nslots : 1));
		for (i = 0, sl = slots; CONSP(sl); sl = CDR(sl), i++) {
			arr[i].t = lt_parse(car(CDR(CDR(CAR(sl)))), CAR(sl));
			arr[i].fname = i >= np ? field_cname(sname, car(CAR(sl))) : NULL;
		}
		mask = slayout_cap - 1;
		s = sym_hash_l(sname) & mask;
		while (slayout_ht[s].sname != ABSENT)
			s = (s + 1) & mask;
		slayout_ht[s].sname = sname;
		slayout_ht[s].parent = parent;
		slayout_ht[s].np = np;
		slayout_ht[s].nslots = nslots;
		slayout_ht[s].slots = arr;
		slayout_n++;
		return &slayout_ht[s];
	}
}

static int value_zero(L v, lt *t)
{
	size_t i;
	switch (t->k) {
	case LT_INT:
		if (IMMP(v))
			return v == CTIL_IMM_BIT;
		return INTP(v) && iv_sign(INT_IV(v)) == 0;
	case LT_BOOL:
		return v == NIL;
	case LT_F32:
	case LT_F64: {
		/* a float leaf writes as 0.0 (or -0.0, which is not zero) */
		double d;
		if (KIND(v) == K_FLT)
			d = FLT_V(v);
		else if (INTP(v))
			d = iv_to_double(INT_IV(v));
		else
			return 0;
		return d == 0.0 && !signbit(d);
	}
	case LT_ARRAY:
		if (arrp(v)) {
			/* one {0} stands for a value only when emit_init writes every leaf as
			   zero, and it takes a vector of exactly the type's length: another
			   length is emit_init's to refuse, so this does not decide it */
			if ((long)arr_n(v) != t->n)
				return 0;
			for (i = 0; i < arr_n(v); i++)
				if (!elt_zero(v, i, t->elem))
					return 0;
			return 1;
		}
		if (KIND(v) != K_STR)
			return 0;
		if ((long)STR_N(v) != t->n)
			return 0;
		for (i = 0; i < STR_N(v); i++)
			if (STR_P(v)[i])
				return 0;
		return 1;
	case LT_STRUCT: {
		slayout *ly;
		int i;
		if (KIND(v) != K_STRUCT)
			return 0;
		ly = get_slayout(t->sname);
		for (i = 0; i < ly->nslots; i++)
			if (!value_zero(STRUCT_SLOTS(v)[i], ly->slots[i].t))
				return 0;
		return 1;
	}
	default:
		return 0;
	}
}

/* A large global that is mostly zeros (a framebuffer, a table in a struct) is not written out
 * as an initialiser: C would put all its bytes in .data, in the binary and in memory at load.
 * It is zero (.bss), and a constructor stores its nonzero leaves. A run of GZERO_RUN or more
 * equal nonzero leaves of an array is one loop there, one store against GZERO_MAX: a table
 * filled with one value (a cache's empty tags, an erased memory card) would otherwise be one
 * initialiser per element, and the C file hundreds of megabytes. A shorter run, as in a
 * state's arrays of a few slots, stays single stores. */
#define GZERO_MIN 65536 /* leaves */
#define GZERO_MAX 4096	/* nonzero leaves */
#define GZERO_RUN 64	/* equal leaves */

/* the leaves of type T, at most LIMIT (then LIMIT) */
static long leaves_of(lt *t, long limit)
{
	long n = 0;
	if (t->k == LT_ARRAY) {
		long e = leaves_of(t->elem, limit);
		return e != 0 && t->n > limit / e ? limit : e * t->n;
	}
	if (t->k == LT_STRUCT) {
		L sl;
		for (sl = struct_slots(t->sname); CONSP(sl) && n < limit; sl = CDR(sl)) {
			lt *st = lt_parse(car(CDR(CDR(CAR(sl)))), CAR(sl));
			n += leaves_of(st, limit - n);
		}
		return n < limit ? n : limit;
	}
	return 1;
}

/* whether leaves A and B of scalar type T write the same C: two integers of one value, two
 * booleans both true or both false, two floats of one bit pattern. A value of another kind
 * equals nothing, so gzero_stores meets it alone and refuses it. */
static int leaf_same(L a, L b, lt *t)
{
	switch (t->k) {
	case LT_INT:
		return !is_wide_t(t) && INTP(a) && INTP(b) && (a == b || iv_eq(INT_IV(a), INT_IV(b)));
	case LT_BOOL:
		return (a == NIL) == (b == NIL);
	case LT_F32:
	case LT_F64: {
		double x, y;
		if ((KIND(a) != K_FLT && !INTP(a)) || (KIND(b) != K_FLT && !INTP(b)))
			return 0;
		x = KIND(a) == K_FLT ? FLT_V(a) : iv_to_double(INT_IV(a));
		y = KIND(b) == K_FLT ? FLT_V(b) : iv_to_double(INT_IV(b));
		return memcmp(&x, &y, sizeof x) == 0;
	}
	default:
		return 0;
	}
}

/* the stores of the nonzero leaves of value V of type T at LHS into B; -> their count, or -1
 * for a value this does not take (wide integers, a vector of another length than T's, more
 * than GZERO_MAX) */
static long gzero_stores(sbuf *b, const char *lhs, L v, lt *t, L sname, long count, L form)
{
	switch (t->k) {
	case LT_INT:
		if (!INTP(v) || is_wide_t(t))
			return -1;
		if (v == CTIL_IMM_BIT || (!IMMP(v) && iv_sign(INT_IV(v)) == 0))
			return count;
		if (count >= GZERO_MAX)
			return -1;
		sb_printf(b, "\t%s = ", lhs);
		emit_init(b, v, t, form);
		sb_add(b, ";\n");
		return count + 1;
	case LT_BOOL:
		if (v == NIL)
			return count;
		if (count >= GZERO_MAX)
			return -1;
		sb_printf(b, "\t%s = 1;\n", lhs);
		return count + 1;
	case LT_F32:
	case LT_F64: {
		double d = KIND(v) == K_FLT ? FLT_V(v) : iv_to_double(INT_IV(v));
		if (d == 0.0 && !signbit(d))
			return count;
		if (count >= GZERO_MAX)
			return -1;
		sb_printf(b, "\t%s = ", lhs);
		emit_init(b, v, t, form);
		sb_add(b, ";\n");
		return count + 1;
	}
	case LT_STRUCT: {
		slayout *ly;
		int i;
		if (sname == ABSENT)
			sname = t->sname;
		if (KIND(v) != K_STRUCT)
			return -1;
		ly = get_slayout(sname);
		if (ly->parent != NIL) {
			/* the parent's part, from the first slots: SNAME, not V's type, says the layout */
			count = gzero_stores(b, fmt("%s.base", lhs), v, t, ly->parent, count, form);
			if (count < 0)
				return -1;
		}
		for (i = ly->np; i < ly->nslots; i++) {
			lt *st = ly->slots[i].t;
			L sv = STRUCT_SLOTS(v)[i];
			/* fast-skip zero scalar slots without fmt() allocation */
			if (st->k == LT_INT && sv == CTIL_IMM_BIT && !is_wide_t(st))
				continue;
			if (st->k == LT_BOOL && sv == NIL)
				continue;
			count = gzero_stores(b, fmt("%s.%s", lhs, ly->slots[i].fname), sv, st,
					     st->k == LT_STRUCT ? st->sname : ABSENT, count, form);
			if (count < 0)
				return -1;
		}
		return count;
	}
	case LT_ARRAY: {
		long i, j, n;
		if (KIND(v) == K_STR) {
			/* another length is emit_init's to refuse */
			if ((long)STR_N(v) != t->n)
				return -1;
			for (i = 0; i < t->n; i = j) {
				unsigned char c = (unsigned char)STR_P(v)[i];
				for (j = i + 1; j < t->n && (unsigned char)STR_P(v)[j] == c; j++)
					;
				if (c == 0)
					continue;
				if (j - i >= GZERO_RUN) {
					if (count >= GZERO_MAX)
						return -1;
					sb_printf(b, "\tfor (size_t i = %ld; i < %ld; i++)\n\t\t%s[i] = %u;\n", i, j, lhs, c);
					count++;
					continue;
				}
				for (; i < j; i++) {
					if (count >= GZERO_MAX)
						return -1;
					sb_printf(b, "\t%s[%ld] = %u;\n", lhs, i, c);
					count++;
				}
			}
			return count;
		}
		if (!arrp(v) || (long)arr_n(v) != t->n)
			return -1;
		n = t->n;
		if (KIND(v) == K_PVEC && (t->elem->k == LT_INT || t->elem->k == LT_F32 || t->elem->k == LT_F64) &&
		    !is_wide_t(t->elem)) {
			size_t w = pv_size(PVEC_TYPE(v));
			const unsigned char *base = (const unsigned char *)PVEC_P(v);
			for (i = 0; i < n; i = j) {
				const unsigned char *pi = base + (size_t)i * w;
				/* fast-skip contiguous all-zero bytes (common for large zeroed packed arrays) */
				if (pv_zero_at(v, (size_t)i)) {
					size_t off = (size_t)(i + 1) * w, end = (size_t)n * w;
					while (off + 8 <= end) {
						uint64_t u;
						memcpy(&u, base + off, 8);
						if (u != 0)
							break;
						off += 8;
					}
					j = (long)(off / w);
					while (j < n && pv_zero_at(v, (size_t)j))
						j++;
					continue;
				}
				for (j = i + 1; j < n && memcmp(pi, base + (size_t)j * w, w) == 0; j++)
					;
				if (j - i >= GZERO_RUN) {
					if (count >= GZERO_MAX)
						return -1;
					sb_printf(b, "\tfor (size_t i = %ld; i < %ld; i++)\n\t\t%s[i] = ", i, j, lhs);
					emit_init(b, arr_ref(v, (size_t)i), t->elem, form);
					sb_add(b, ";\n");
					count++;
					continue;
				}
				for (; i < j; i++) {
					count = gzero_stores(b, fmt("%s[%ld]", lhs, i), arr_ref(v, (size_t)i), t->elem,
							     ABSENT, count, form);
					if (count < 0)
						return -1;
				}
			}
			return count;
		}
		if (KIND(v) == K_VEC && t->elem->k == LT_INT && !is_wide_t(t->elem)) {
			const L *vp = VEC_P(v);
			for (i = 0; i < n; i = j) {
				if (vp[i] == CTIL_IMM_BIT) {
					for (j = i + 1; j < n && vp[j] == CTIL_IMM_BIT; j++)
						;
					continue;
				}
				for (j = i + 1; j < n && leaf_same(vp[i], vp[j], t->elem); j++)
					;
				if (j - i > 1 && elt_zero(v, (size_t)i, t->elem))
					continue;
				if (j - i >= GZERO_RUN) {
					if (count >= GZERO_MAX)
						return -1;
					sb_printf(b, "\tfor (size_t i = %ld; i < %ld; i++)\n\t\t%s[i] = ", i, j, lhs);
					emit_init(b, vp[i], t->elem, form);
					sb_add(b, ";\n");
					count++;
					continue;
				}
				for (; i < j; i++) {
					count = gzero_stores(b, fmt("%s[%ld]", lhs, i), vp[i], t->elem, ABSENT, count,
							     form);
					if (count < 0)
						return -1;
				}
			}
			return count;
		}
		for (i = 0; i < n; i = j) {
			for (j = i + 1; j < n && elt_same(v, (size_t)i, (size_t)j, t->elem); j++)
				;
			/* a run of two or more is of scalar leaves (leaf_same joins no other kind),
			   and a run of zeros has nothing to store; nor has one zero element: a struct
			   is never a run of more, so an array of zero structs was each struct's
			   stores looked for, a name made for each (millions in a large pool) */
			if (elt_zero(v, (size_t)i, t->elem))
				continue;
			if (j - i >= GZERO_RUN) {
				if (count >= GZERO_MAX)
					return -1;
				sb_printf(b, "\tfor (size_t i = %ld; i < %ld; i++)\n\t\t%s[i] = ", i, j, lhs);
				emit_init(b, arr_ref(v, (size_t)i), t->elem, form);
				sb_add(b, ";\n");
				count++;
				continue;
			}
			for (; i < j; i++) {
				count = gzero_stores(b, fmt("%s[%ld]", lhs, i), arr_ref(v, (size_t)i), t->elem,
						     t->elem->k == LT_STRUCT ? t->elem->sname : ABSENT, count, form);
				if (count < 0)
					return -1;
			}
		}
		return count;
	}
	default:
		return -1;
	}
}

/* ---- program ------------------------------------------------------------------------ */

/* the globals of the description's state (CORE::*CTIL-STATE*, set by
 * define-state: package names and symbols), less CORE::*CTIL-STATE-EXCEPT*'s,
 * as <prefix>_state[], ended by a null name, for a resolute's save states;
 * only the end when it is not set */
static int in_state(L sym, L parts)
{
	for (; CONSP(parts); parts = CDR(parts)) {
		L p = CAR(parts);
		if (p == sym)
			return 1;
		if (STRP(p) && SYM_HOME(sym) && !strcmp(SYM_HOME(sym)->name, STR_P(p)))
			return 1;
	}
	return 0;
}

static void emit_state(FILE *out)
{
	L st = sym_in("CORE", "*CTIL-STATE*"), ex = sym_in("CORE", "*CTIL-STATE-EXCEPT*");
	L parts = st != ABSENT && (SYM_FLAGS(st) & SF_BOUND) ? SYM_VALUE(st) : NIL;
	L except = ex != ABSENT && (SYM_FLAGS(ex) & SF_BOUND) ? SYM_VALUE(ex) : NIL;
	gvar *g;
	fprintf(out, "const struct ctil_state_var " PFX "state[] = {\n");
	for (g = gvars; g; g = g->next)
		if (in_state(g->sym, parts) && !in_state(g->sym, except)) {
			if (g->is_tls)
				ctil_error(g->sym, "thread-local global %s cannot be in define-state", SYM_NAME(g->sym));
			fprintf(out, "\t{\"%s\", &%s, sizeof %s},\n", g->cname, g->cname, g->cname);
		}
	fprintf(out, "\t{0, 0, 0}\n};\n\n");
}

/* the Lisp objects the program state holds in malloc'd memory, which the collector's stack scan
 * doesn't see: the specialisations' names, closures and type stores (a store's key and variable:
 * the gensyms of macro expansions are often held by nothing else; a gensym collected and its cell
 * reused let another variable's entry match, and its type flow in), the globals, the structs */
static void lower_roots(void)
{
	spec *s;
	uint32_t e;
	gvar *g;
	sdef *d;
	gc_mark(addr_entries);
	for (s = specs; s; s = s->next) {
		gc_mark(s->sym);
		gc_mark(s->fn);
	}
	for (e = 1; e <= ts_n; e++) {
		gc_mark(ts_key[e]);
		gc_mark(ts_var[e]);
	}
	for (g = gvars; g; g = g->next)
		gc_mark(g->sym);
	for (d = sdefs; d; d = d->next)
		gc_mark(d->name);
}

void lower_init(void) { gc_root_fn(lower_roots); }
void lower_note_toplevel(L form) { (void)form; }

/* the entries lower_program lowers: the kit's (CORE::*CTIL-ENTRIES*, define-entry), or engine ENGINE's
 * (CORE::*CTIL-ENGINES*, define-engine-entry), its name in any case */
static L program_entries(const char *engine)
{
	L var, e;
	sbuf known = {0, 0, 0};
	if (!engine) {
		var = sym_in("CORE", "*CTIL-ENTRIES*");
		if (var == ABSENT)
			var = sym_in("COMMON-LISP-USER", "*CTIL-ENTRIES*");
		if (var == ABSENT || !(SYM_FLAGS(var) & SF_BOUND) || SYM_VALUE(var) == NIL)
			ctil_error(ABSENT, "no entry points (define-entry)");
		return SYM_VALUE(var);
	}
	var = sym_in("CORE", "*CTIL-ENGINES*");
	if (var != ABSENT && (SYM_FLAGS(var) & SF_BOUND))
		for (e = SYM_VALUE(var); CONSP(e); e = CDR(e)) {
			const char *a, *b;
			if (!CONSP(CAR(e)) || !SYMBOLP(CAR(CAR(e))))
				continue;
			for (a = SYM_NAME(CAR(CAR(e))), b = engine; *a && toupper((unsigned char)*a) == toupper((unsigned char)*b);
			     a++, b++)
				;
			if (!*a && !*b && CDR(CAR(e)) != NIL)
				return CDR(CAR(e));
			sb_printf(&known, "%s%s", known.n ? ", " : "", SYM_NAME(CAR(CAR(e))));
		}
	ctil_error(ABSENT, "--engine %s: no engine of that name has entries (define-engine-entry); the files loaded have %s",
		   engine, known.n ? known.p : "none");
	return NIL;
}

/* after the entries of engine ENGINE (the N symbols SYMS, lowered as SPS, their arguments' types PLTS): the
 * trap of its lowered code and the table of its entries for ctil's evaluator (engine.h, engine.c) */
static void emit_engine(FILE *out, const char *engine, L *syms, L *cnames, spec **sps, lt ***plts, int n)
{
	char up[64], low[64], hex[65];
	int i, k, file;
	const char *path, *base;
	unsigned char *bytes, d[32];
	char c_hex[65];
	size_t nb;
	ctil_sha256 sh;
	for (i = 0; engine[i] && i < 63; i++) {
		if (!isalnum((unsigned char)engine[i]) && engine[i] != '-')
			ctil_error(ABSENT, "--engine %s: an engine's name is letters, digits and '-'", engine);
		up[i] = (char)toupper((unsigned char)engine[i]);
		low[i] = engine[i] == '-' ? '_' : (char)tolower((unsigned char)engine[i]);
	}
	if (engine[i])
		ctil_error(ABSENT, "--engine %s: an engine's name is 63 characters at most", engine);
	up[i] = low[i] = 0;
	file = engine_file(up);
	if (!file)
		ctil_error(ABSENT, "engine %s: no file loaded calls (%%engine '%s), which says where its entries are", up,
			   engine);
	path = ctil_file_name(file);
	base = strrchr(path, '/');
	bytes = ctil_read_whole(path, &nb);
	if (!bytes)
		ctil_error(syms[0], "engine %s: cannot read %s, the file of its entries", up, path);
	ctil_sha_init(&sh);
	ctil_sha_add(&sh, bytes, nb);
	ctil_sha_end(&sh, d);
	ctil_sha_hex(d, hex);
	free(bytes);
	fprintf(out, "/* engine %s: its trap, and its entries as ctil's evaluator calls them (engine.h) */\n", up);
	fprintf(out, "void " PFX "trap(const char *what, const char *where)\n{\n\tctil_engine_trap(\"%s\", what, where);\n}\n\n",
		up);
	for (k = 0; k < n; k++) {
		const lt *r = sps[k]->ret;
		if (r->k != LT_INT || r->bits > 64)
			ctil_error(syms[k], "engine %s: entry %s returns %s; the evaluator takes an integer of 64 bits at most",
				   up, SYM_NAME(syms[k]), lt_str(r));
		if (list_length(FN_PARAMS(SYM_FN(syms[k]))) > CTIL_ENGINE_ARGS)
			ctil_error(syms[k], "engine %s: entry %s takes %d arguments; an engine's entry takes %d at most", up,
				   SYM_NAME(syms[k]), list_length(FN_PARAMS(SYM_FN(syms[k]))), CTIL_ENGINE_ARGS);
		fprintf(out, "static uint64_t ctil_engine_call_%d(const uint64_t *a)\n{\n\t(void)a;\n\t", k);
		fprintf(out, r->sgn ? "return (uint64_t)(int64_t)" PFX "%s(" : "return (uint64_t)" PFX "%s(", STR_P(cnames[k]));
		for (i = 0; i < list_length(FN_PARAMS(SYM_FN(syms[k]))); i++) {
			const lt *t = plts[k][i];
			if (t->k != LT_INT || t->bits > 64)
				ctil_error(syms[k], "engine %s: argument %d of entry %s is %s; the evaluator gives an integer of 64 "
						    "bits at most",
					   up, i + 1, SYM_NAME(syms[k]), lt_str(t));
			fprintf(out, t->sgn ? "%s(%s)ctil_engine_signed(a[%d])" : "%s(%s)a[%d]", i ? ", " : "", lt_ctype(t), i);
		}
		fprintf(out, ");\n}\n\n");
	}
	fprintf(out, "static const struct ctil_engine_entry ctil_engine_entries[] = {\n");
	for (k = 0; k < n; k++) {
		int na = list_length(FN_PARAMS(SYM_FN(syms[k])));
		fprintf(out, "\t{\"%s\", \"%s\", %d, {", SYM_HOME(syms[k]) ? SYM_HOME(syms[k])->name : "", SYM_NAME(syms[k]), na);
		for (i = 0; i < na; i++)
			fprintf(out, "%s%d", i ? ", " : "", plts[k][i]->sgn ? -plts[k][i]->bits : plts[k][i]->bits);
		fprintf(out, "%s}, %d, ctil_engine_call_%d},\n", na ? "" : "0",
			sps[k]->ret->sgn ? -sps[k]->ret->bits : sps[k]->ret->bits, k);
	}
	fprintf(out, "};\n\n");
	/* the loops' tables, with a calibration that prices an effort step (plan_keep_prices); none, no field */
	if (loop_prices_n)
		fprintf(out, "static const struct ctil_loop_prices ctil_engine_loops[] = {\n%s};\n\n", loop_prices_c.p);
	/* the digest of all the C before the line that holds it (%ENGINE-DIGEST), read back from OUT, a temporary file
	 * (lower_program), where the prefix is still one character (PFX) */
	{
		unsigned char buf[4096];
		long at = fflush(out) == 0 ? ftell(out) : -1;
		size_t got, sum = 0;
		ctil_sha_init(&sh);
		if (at > 0 && fseek(out, 0, SEEK_SET) == 0)
			for (; (got = fread(buf, 1, sizeof buf, out)) > 0; sum += got)
				ctil_sha_add(&sh, buf, got);
		if (at <= 0 || sum != (size_t)at || fseek(out, at, SEEK_SET) != 0)
			ctil_error(ABSENT, "engine %s: its C cannot be read back for its digest (%zu bytes of %ld)", up, sum, at);
		ctil_sha_end(&sh, d);
		ctil_sha_hex(d, c_hex);
	}
	fprintf(out, "const struct ctil_engine ctil_engine_%s = {\"%s\", \"%s\", \"%s\", \"%s\", CTIL_ENGINE_BUILD, %d, "
		     "ctil_engine_entries", low, up, base ? base + 1 : path, hex, c_hex, n);
	if (loop_prices_n)
		fprintf(out, ", ctil_engine_loops, %d", loop_prices_n);
	fprintf(out, "};\n");
}

/* ---- Solver-driven hot-section (.stext) & cold-helper placement (core:hot-section-placement) ---- */

static int core_list_has(const char *varname, L sym)
{
	L vs = sym_in("CORE", varname), l;
	if (vs == ABSENT || !(SYM_FLAGS(vs) & SF_BOUND))
		return 0;
	for (l = SYM_VALUE(vs); CONSP(l); l = CDR(l))
		if (CAR(l) == sym)
			return 1;
	return 0;
}

static int core_alist_u32(const char *varname, L sym, uint32_t *out)
{
	L vs = sym_in("CORE", varname), l;
	if (vs == ABSENT || !(SYM_FLAGS(vs) & SF_BOUND))
		return 0;
	for (l = SYM_VALUE(vs); CONSP(l); l = CDR(l)) {
		L e = CAR(l);
		if (CONSP(e) && CAR(e) == sym) {
			L v = CDR(e);
			if (out) {
				int64_t iv_v = 0;
				if (INTP(v) && iv_fits_i64(INT_IV(v)))
					iv_v = iv_to_i64(INT_IV(v));
				*out = iv_v > 0 && iv_v <= 4096 ? (uint32_t)iv_v : 0u;
			}
			return 1;
		}
	}
	return 0;
}

static uint32_t model_l1i_bytes(void)
{
	L cpu = sym_in("CORE", "*COST-CPU*");
	L mods = sym_in("CORE", "*MODELS*");
	if (cpu == ABSENT || mods == ABSENT)
		return 32768u;
	if (!(SYM_FLAGS(cpu) & SF_BOUND) || !(SYM_FLAGS(mods) & SF_BOUND))
		return 32768u;
	L name = SYM_VALUE(cpu), l;
	if (!SYMBOLP(name))
		return 32768u;
	for (l = SYM_VALUE(mods); CONSP(l); l = CDR(l)) {
		L e = CAR(l);
		if (CONSP(e) && SYMBOLP(CAR(e)) && !strcmp(SYM_NAME(CAR(e)), SYM_NAME(name))) {
			L p = CDR(e);
			while (CONSP(p) && CONSP(CDR(p))) {
				if (SYMBOLP(CAR(p)) && !strcmp(SYM_NAME(CAR(p)), "ICACHE-BYTES")) {
					L val = CAR(CDR(p));
					if (INTP(val) && iv_fits_i64(INT_IV(val))) {
						int64_t v = iv_to_i64(INT_IV(val));
						if (v >= 4096 && v <= 1048576)
							return (uint32_t)v;
					}
					break;
				}
				p = CDR(CDR(p));
			}
			break;
		}
	}
	return 32768u;
}

typedef struct hot_cand {
	spec *s;
	uint64_t score;
	uint32_t est_bytes;
} hot_cand;

static int hot_cand_cmp(const void *a, const void *b)
{
	const hot_cand *x = a, *y = b;
	if (x->score != y->score)
		return x->score > y->score ? -1 : 1;
	if (x->s->id != y->s->id)
		return x->s->id < y->s->id ? -1 : 1;
	return 0;
}

static void assign_spec_sections(spec **esps, L *ecnames, int nent)
{
	uint32_t icache = model_l1i_bytes();
	uint32_t total_budget = (icache * 3u) / 4u; /* 75% of L1i (24 KiB on 32 KiB L1i) */
	uint32_t per_fn_budget = icache / 4u;       /* 25% of L1i (core:hot-section-placement) */
	uint32_t uop_budget = 2048u;                /* uop-cache budget (core:hot-section-placement) */
	size_t ncand = 0, cap = 0;
	hot_cand *cands = NULL;
	spec *s;
	for (s = specs; s; s = s->next) {
		int is_main = 0, k, d;
		int is_cold = core_list_has("*CTIL-COLD-FNS*", s->sym);
		int is_hot = core_alist_u32("*CTIL-HOT-FNS*", s->sym, NULL);
		uint64_t loops = 0, total_ops = 0, loop_ops = 0;
		size_t clen = s->code ? strlen(s->code) : 0;
		uint32_t est_bytes = (uint32_t)(clen / 12u) + 32u;
		uint32_t est_uops;
		for (k = 0; k < nent; k++) {
			if (esps[k] == s && !strcmp(STR_P(ecnames[k]), "main")) {
				is_main = 1;
				break;
			}
		}
		if (s->facts) {
			for (d = 0; d < PF_DEPTHS; d++)
				loops += s->facts->n[PF_LOOP][d];
			for (k = 0; k < PF_CLASSES; k++) {
				if (k == PF_CALL || k == PF_HOST || k == PF_LOOP)
					continue;
				uint64_t d0 = s->facts->n[k][0];
				uint64_t d1 = s->facts->n[k][1];
				uint64_t d2 = s->facts->n[k][2];
				total_ops += d0 + d1 + d2;
				loop_ops += d0 + 4u * d1 + 16u * d2;
			}
		}
		est_uops = (uint32_t)(total_ops + loops * 4u + 8u);
		s->sec_cls = 0;
		if (is_cold || (s->has_text_host && loops == 0 && !is_hot)) {
			s->sec_cls = -1;
			continue;
		}
		if ((is_hot || (!is_main && !s->has_text_host && loops > 0)) &&
		    est_bytes <= per_fn_budget && est_uops <= uop_budget) {
			uint64_t score = (is_hot ? (UINT64_C(1) << 48) : UINT64_C(0)) +
					 ((loop_ops + 1u) * 256u) / (est_bytes ? est_bytes : 1u);
			if (ncand == cap) {
				cap = cap ? cap * 2 : 32;
				cands = realloc(cands, cap * sizeof *cands);
				if (!cands) {
					fputs("ctil: out of memory\n", stderr);
					exit(2);
				}
			}
			cands[ncand].s = s;
			cands[ncand].score = score;
			cands[ncand].est_bytes = est_bytes;
			ncand++;
		}
	}
	if (ncand > 1)
		qsort(cands, ncand, sizeof *cands, hot_cand_cmp);
	{
		uint32_t used = 0;
		size_t i;
		for (i = 0; i < ncand; i++) {
			if (used + cands[i].est_bytes <= total_budget) {
				cands[i].s->sec_cls = 1;
				used += cands[i].est_bytes;
			}
		}
	}
	free(cands);
}

static const char *spec_sec_attr(const spec *s)
{
	if (s->sec_cls < 0)
		return "CTIL_COLD_FN ";
	if (s->sec_cls > 0)
		return "CTIL_HOT_SECTION ";
	return "";
}

static void pfx_flush(FILE *dst, unsigned char *outbuf, size_t *outn)
{
	if (*outn) {
		fwrite(outbuf, 1, *outn, dst);
		*outn = 0;
	}
}

static void pfx_add(FILE *dst, unsigned char *outbuf, size_t *outn, const void *data, size_t n)
{
	const unsigned char *p = data;
	while (n) {
		size_t room = 65536 - *outn;
		size_t take = n < room ? n : room;
		if (take == 0) {
			pfx_flush(dst, outbuf, outn);
			continue;
		}
		memcpy(outbuf + *outn, p, take);
		*outn += take;
		p += take;
		n -= take;
		if (*outn == 65536)
			pfx_flush(dst, outbuf, outn);
	}
}

static void emit_pfx_copy(FILE *src, FILE *dst)
{
	unsigned char buf[65536];
	unsigned char outbuf[65536];
	size_t outn = 0;
	size_t plen = strlen(ctil_prefix);
	size_t got;
	rewind(src);
	while ((got = fread(buf, 1, sizeof buf, src)) > 0) {
		unsigned char *p = buf, *end = buf + got, *hit;
		while ((hit = memchr(p, (unsigned char)PFX[0], (size_t)(end - p))) != NULL) {
			if (hit > p)
				pfx_add(dst, outbuf, &outn, p, (size_t)(hit - p));
			pfx_add(dst, outbuf, &outn, ctil_prefix, plen);
			pfx_add(dst, outbuf, &outn, "_", 1);
			p = hit + 1;
		}
		if (p < end)
			pfx_add(dst, outbuf, &outn, p, (size_t)(end - p));
	}
	pfx_flush(dst, outbuf, &outn);
}

static void emit_preamble(FILE *out, const char *resolutes, const char *engine)
{
	fprintf(out, "/* Generated by ctil from the description. Do not edit. */\n");
	fprintf(out, "#define CTIL_PREFIX %s\n#define CTIL_ENV_PREFIX \"", ctil_prefix);
	{
		const char *p;
		for (p = ctil_prefix; *p; p++)
			putc(toupper((unsigned char)*p), out);
	}
	fprintf(out, "_\"\n");
	fprintf(out, "#include <stddef.h>\n#include <stdint.h>\n#include <math.h>\n#include \"ctilrt.h\"\n");
	if (used_os_errno)
		fprintf(out, "#include <errno.h>\n");
	if (engine)
		fprintf(out, "#include \"engine.h\"\n");
	{
		char buf[256], *tok;
		snprintf(buf, sizeof buf, "%s", resolutes);
		for (tok = strtok(buf, ","); tok; tok = strtok(NULL, ","))
			fprintf(out, "#include \"%s.h\"\n", tok);
	}
	if (os_externs_out.p)
		fputs(os_externs_out.p, out);
	fprintf(out, "\n");
	/* independent loops' workers and GPU dispatch (lw_independent): a resolute with workers/GPU defines them;
	 * else CPU fallback / plain C loop */
	fprintf(out, "#ifndef CTIL_PAR_FOR\n#define CTIL_PAR_FOR(fn, ctx, n) do { uint32_t ctil_i_; "
		     "for (ctil_i_ = 0; ctil_i_ < (n); ctil_i_++) (fn)((ctx), ctil_i_); } while (0)\n#endif\n"
		     "#ifndef CTIL_GPU_FOR\n#define CTIL_GPU_FOR(fn, ctx, n, gl, gp, cp) do { (void)(gl); "
		     "(void)(gp); (void)(cp); CTIL_PAR_FOR((fn), (ctx), (n)); } while (0)\n#endif\n"
		     "#ifndef CTIL_GPU_FOR_KERNEL\n"
		     "#ifndef CTIL_GPUDISP_H\n"
		     "struct ctil_gpu_buf_desc { void *host_ptr; uint32_t len; uint8_t elem_bytes; uint8_t signed_elem; uint8_t flags; uint8_t is_float; const uint64_t *epoch_ptr; };\n"
		     "struct ctil_gpu_scalar_desc { uint32_t ctx_off; uint8_t size_bytes; uint8_t signed_val; uint8_t is_bool; uint8_t is_float; const void *addr; };\n"
		     "struct ctil_gpu_kernel_blob { const char *backend; const void *code; uint32_t code_bytes; uint8_t needs_int64; uint8_t ban_opsrem_ok; uint8_t max_u0_params; };\n"
		     "struct ctil_gpu_kernel_desc { const struct ctil_gpu_buf_desc *bufs; uint32_t nbufs; const struct ctil_gpu_scalar_desc *scalars; uint32_t nscalars; uint64_t ops_per_item; uint8_t has_exec_counter; uint8_t needs_int64; uint8_t ban_opsrem_ok; const struct ctil_gpu_kernel_blob *blobs; uint32_t nblobs; uint64_t cal_lat_fs; };\n"
		     "#endif\n"
		     "#define CTIL_GPU_FOR_KERNEL(fn, ctx, n, kdesc, gl, gp, cp) do { (void)(kdesc); (void)(gl); "
		     "(void)(gp); (void)(cp); CTIL_PAR_FOR((fn), (ctx), (n)); } while (0)\n#endif\n"
		     "#ifndef CTIL_PASSPLAN_PICK\n"
		     "static inline int ctil_passplan_pick_cpu_(uint32_t n, const void *kd, uint64_t cs, uint64_t ws, uint64_t wp, uint32_t wa) {\n"
		     "\t(void)kd; if (!wa || n <= 1u) return 0;\n"
		     "\treturn ((uint64_t)n * wp + ws < (uint64_t)n * cs) ? 1 : 0;\n}\n"
		     "#define CTIL_PASSPLAN_PICK(n, kdesc, cs, ws, wp, wa) ctil_passplan_pick_cpu_((n), (kdesc), (cs), (ws), (wp), (wa))\n"
		     "#endif\n"
		     "#ifndef CTIL_PAR_WORKER\n#define CTIL_PAR_WORKER() 0u\n#endif\n"
		     "#ifndef CTIL_MEMO_LOAD\n"
		     "#if defined(__GNUC__) || defined(__clang__)\n"
		     "#define CTIL_MEMO_LOAD(p) __atomic_load_n((p), __ATOMIC_RELAXED)\n"
		     "#define CTIL_MEMO_STORE(p, v) __atomic_store_n((p), (v), __ATOMIC_RELAXED)\n"
		     "#else\n"
		     "#define CTIL_MEMO_LOAD(p) (*(p))\n"
		     "#define CTIL_MEMO_STORE(p, v) (*(p) = (v))\n"
		     "#endif\n#endif\n\n");
}

static const char *spec_proto_nostatic(const spec *s)
{
	return !strncmp(s->proto, "static ", 7) ? s->proto + 7 : s->proto;
}

static int gvar_has_tls(void)
{
	gvar *g;
	for (g = gvars; g; g = g->next)
		if (g->is_tls && !g->is_host_var)
			return 1;
	return 0;
}

static void emit_tls_struct_def(FILE *out)
{
	gvar *g;
	fprintf(out, "typedef struct ctil_tls_state {\n");
	for (g = gvars; g; g = g->next) {
		uint32_t galign = 0;
		char abuf[32];
		const char *apfx = "";
		if (!g->is_tls || g->is_host_var)
			continue;
		if (core_alist_u32("*CTIL-ALIGNED-GLOBALS*", g->sym, &galign) &&
		    galign >= 8u && (galign & (galign - 1u)) == 0u) {
			snprintf(abuf, sizeof abuf, "CTIL_ALIGN(%u) ", galign);
			apfx = abuf;
		}
		if (g->t->k == LT_STRUCT)
			fprintf(out, "\t%sstruct %s %s;\n", apfx, struct_cname(g->t->sname), g->cname);
		else if (g->t->k == LT_ARRAY)
			fprintf(out, "\t%s%s %s[%ld];\n", apfx,
				g->t->elem->k == LT_STRUCT ? fmt("struct %s", struct_cname(g->t->elem->sname))
							   : lt_ctype(g->t->elem),
				g->cname, g->t->n);
		else
			fprintf(out, "\t%s%s %s;\n", apfx, lt_ctype(g->t), g->cname);
	}
	fprintf(out, "} ctil_tls_state_t;\n");
}

static void emit_tls_var_def(FILE *out, const char *storage)
{
	gvar *g;
	int has_nonzero = 0;
	char sbuf_st[64];
	if (!strcmp(storage, "static "))
		snprintf(sbuf_st, sizeof sbuf_st, "static CTIL_TLS ");
	else
		snprintf(sbuf_st, sizeof sbuf_st, "CTIL_TLS %s", storage);
	for (g = gvars; g; g = g->next) {
		if (g->is_tls && !g->is_host_var && !value_zero(SYM_VALUE(g->sym), g->t)) {
			has_nonzero = 1;
			break;
		}
	}
	if (!has_nonzero) {
		/* Zero-initialised file-scope TLS stays in .tbss (NOBITS, 0 bytes on disk). */
		fprintf(out, "%sctil_tls_state_t ctil_tls;\n", sbuf_st);
		return;
	}
	fprintf(out, "%sctil_tls_state_t ctil_tls = {\n", sbuf_st);
	for (g = gvars; g; g = g->next) {
		sbuf b = {0, 0, 0};
		if (!g->is_tls || g->is_host_var || value_zero(SYM_VALUE(g->sym), g->t))
			continue;
		emit_init(&b, SYM_VALUE(g->sym), g->t, g->sym);
		fprintf(out, "\t.%s = %s,\n", g->cname, b.p);
		free(b.p);
	}
	fprintf(out, "};\n");
}

/* G's type around the declarator NAME: "struct s NAME", "uint8_t NAME", "uint32_t NAME[8]" */
static void emit_host_var_as(FILE *out, const gvar *g, const char *name)
{
	const char *volp = g->is_volatile ? "volatile " : "";
	if (g->t->k == LT_STRUCT)
		fprintf(out, "%sstruct %s %s", volp, struct_cname(g->t->sname), name);
	else if (g->t->k == LT_ARRAY)
		fprintf(out, "%s%s %s[%ld]", volp,
			g->t->elem->k == LT_STRUCT ? fmt("struct %s", struct_cname(g->t->elem->sname))
						   : lt_ctype(g->t->elem),
			name, g->t->n);
	else
		fprintf(out, "%s%s %s", volp, lt_ctype(g->t), name);
}

static void emit_host_var_decl(FILE *out, const gvar *g)
{
	fprintf(out, "extern %s", g->is_tls ? "CTIL_TLS " : "");
	emit_host_var_as(out, g, g->cname);
	fprintf(out, ";\n");
}

static void emit_gvar_def(FILE *out, sbuf *ginit, const gvar *g, const char *storage);

static void emit_host_header(const char *path)
{
	FILE *tmp = tmpfile(), *hf;
	gvar *g;
	if (!tmp)
		ctil_error(ABSENT, "cannot make a temporary file");
	fprintf(tmp, "/* Generated by ctil from Lisp DEFINE-HOST-VAR declarations. Do not edit. */\n"
		     "#ifndef CTIL_HOST_STATE_H\n"
		     "#define CTIL_HOST_STATE_H\n"
		     "#include <stdint.h>\n"
		     "#ifndef CTIL_TLS\n"
		     "#if defined(CTIL_ONE_THREAD) || defined(__DJGPP__) || defined(__MSDOS__)\n"
		     "#define CTIL_TLS\n"
		     "#else\n"
		     "#define CTIL_TLS __thread\n"
		     "#endif\n"
		     "#endif\n\n");
	if (host_structs_out.p)
		fputs(host_structs_out.p, tmp);
	for (g = gvars; g; g = g->next) {
		char *up;
		if (!g->is_host_var || !g->host_cname)
			continue;
		up = c_ident_case(g->host_cname, 1);
		fprintf(tmp, "#define CTIL_HAVE_HOST_VAR_%s 1\n", up);
		emit_host_var_decl(tmp, g);
		if (g->is_tls) {
			fprintf(tmp, "#ifdef CTIL_HOST_TLS_HERE\n");
			emit_gvar_def(tmp, NULL, g, "");
			emit_host_var_as(tmp, g, fmt("(*%s_here(void))", g->cname));
			fprintf(tmp, " { return &%s; }\n#endif\n", g->cname);
		}
	}
	{
		L hb = sym_in("CORE", "*CTIL-HOST-BODIES*"), l;
		if (hb != ABSENT && (SYM_FLAGS(hb) & SF_BOUND)) {
			for (l = SYM_VALUE(hb); CONSP(l); l = CDR(l)) {
				if (SYMBOLP(CAR(l))) {
					char *up = c_ident_case(SYM_NAME(CAR(l)), 1);
					fprintf(tmp, "#define CTIL_HOST_BODY_%s 1\n", up);
				}
			}
		}
	}
	fprintf(tmp, "\n#endif\n");
	hf = fopen(path, "wb");
	if (!hf) {
		fclose(tmp);
		ctil_error(ABSENT, "cannot write %s", path);
	}
	emit_pfx_copy(tmp, hf);
	fclose(tmp);
	if (fclose(hf) != 0)
		ctil_error(ABSENT, "cannot write %s", path);
}

/* the global G defined, STORAGE its class; what GINIT gets sets a large one to its zeros */
static void emit_gvar_def(FILE *out, sbuf *ginit, const gvar *g, const char *storage)
{
	sbuf b = {0, 0, 0};
	uint32_t galign = 0;
	char abuf[32], gstbuf[64];
	const char *apfx = "", *gst = storage;
	if (g->is_host_var) {
		snprintf(gstbuf, sizeof gstbuf, "%s%s", g->is_tls ? "CTIL_TLS " : "",
			 g->is_volatile ? "volatile " : "");
		gst = gstbuf;
	}
	if (core_alist_u32("*CTIL-ALIGNED-GLOBALS*", g->sym, &galign) &&
	    galign >= 8u && (galign & (galign - 1u)) == 0u) {
		snprintf(abuf, sizeof abuf, "CTIL_ALIGN(%u) ", galign);
		apfx = abuf;
	}
	if (!g->is_tls && (g->t->k == LT_STRUCT || g->t->k == LT_ARRAY) && leaves_of(g->t, GZERO_MIN) >= GZERO_MIN) {
		sbuf z = {0, 0, 0};
		if (gzero_stores(&z, g->t->k == LT_ARRAY ? fmt("(%s)", g->cname) : g->cname, SYM_VALUE(g->sym),
				 g->t, ABSENT, 0, g->sym) >= 0) {
			if (g->t->k == LT_STRUCT)
				fprintf(out, "%s%sstruct %s %s;\n", apfx, gst, struct_cname(g->t->sname), g->cname);
			else
				fprintf(out, "%s%s%s %s[%ld];\n", apfx, gst,
					g->t->elem->k == LT_STRUCT ? fmt("struct %s", struct_cname(g->t->elem->sname))
								   : lt_ctype(g->t->elem),
					g->cname, g->t->n);
			sb_add(ginit, z.p ? z.p : "");
			free(z.p);
			return;
		}
		free(z.p);
	}
	if ((g->t->k == LT_STRUCT || g->t->k == LT_ARRAY) && value_zero(SYM_VALUE(g->sym), g->t)) {
		/* one {0}: no compiler asks for more braces around an all-zero aggregate */
		if (g->t->k == LT_STRUCT)
			fprintf(out, "%s%sstruct %s %s = {0};\n", apfx, gst, struct_cname(g->t->sname), g->cname);
		else
			fprintf(out, "%s%s%s %s[%ld] = {0};\n", apfx, gst,
				g->t->elem->k == LT_STRUCT ? fmt("struct %s", struct_cname(g->t->elem->sname))
							   : lt_ctype(g->t->elem),
				g->cname, g->t->n);
		return;
	}
	emit_init(&b, SYM_VALUE(g->sym), g->t, g->sym);
	if (g->t->k == LT_STRUCT)
		fprintf(out, "%s%sstruct %s %s = %s;\n", apfx, gst, struct_cname(g->t->sname), g->cname, b.p);
	else if (g->t->k == LT_ARRAY)
		fprintf(out, "%s%s%s %s[%ld] = %s;\n", apfx, gst,
			g->t->elem->k == LT_STRUCT ? fmt("struct %s", struct_cname(g->t->elem->sname))
						   : lt_ctype(g->t->elem),
			g->cname, g->t->n, b.p);
	else
		fprintf(out, "%s%s%s %s = %s;\n", apfx, gst, lt_ctype(g->t), g->cname, b.p);
	free(b.p);
}

/* A thread-local variable that the runtime shares (DEFINE-HOST-VAR :TLS). xcc's thread-local objects are its image's own, and
 * the runtime beside a kit.c of xcc's is another compiler's (__xspe_cc_native__). There the runtime has the object
 * (emit_host_header, resolute/common/hosttls.c), and kit.c asks for its address once a thread, as for the
 * recompiler's counters (unix.h) */
static void emit_host_tls_def(FILE *out, const gvar *g)
{
	fprintf(out, "#ifdef __xspe_cc_native__\n");
	emit_host_var_as(out, g, fmt("(*%s_here(void))", g->cname));
	fprintf(out, ";\nstatic CTIL_TLS ");
	emit_host_var_as(out, g, fmt("(*%s_at)", g->cname));
	fprintf(out, ";\n#define %s (*(%s_at ? %s_at : (%s_at = %s_here())))\n#else\n", g->cname, g->cname, g->cname, g->cname,
		g->cname);
	emit_gvar_def(out, NULL, g, "");
	fprintf(out, "#endif\n");
}

static void emit_gvars_block(FILE *out, sbuf *ginit, const char *storage, int emit_tls_typedef)
{
	gvar *g;
	for (g = gvars; g; g = g->next)
		if (g->is_host_var && g->is_tls)
			emit_host_tls_def(out, g);
		else if (!g->is_tls)
			emit_gvar_def(out, ginit, g, storage);
	if (gvar_has_tls()) {
		if (emit_tls_typedef) {
			fprintf(out, "\n");
			emit_tls_struct_def(out);
		}
		emit_tls_var_def(out, storage);
	}
}

/* Every structure and array that the globals' values hold, each with the place that holds it. A global is storage of
 * its own in C, and so is a slot and an array's element, so one object in two places would be two there, where eval
 * has one: a write by one name would not be seen by the other. arrays_disjoint, the recognised loops and the GPU's
 * kernels take two globals, and a global and a slot, for two storages, so the second name cannot be made another
 * name of the first one's place either. */
typedef struct {
	L obj;
	L name;	   /* the global's or the slot's; NIL for an array's element */
	size_t up; /* the place that holds this one + 1; 0: the global's own value */
	size_t at; /* this place's number, or the element's index in the array that holds it */
	int is_struct;
} gplace;

static gplace *gplaces;
static size_t gplaces_n, gplaces_cap;

static void gplace_note(L v, lt *t, L name, size_t up, size_t at)
{
	size_t i, me, n;
	if (t->k == LT_STRUCT ? KIND(v) != K_STRUCT : t->k != LT_ARRAY || (!arrp(v) && KIND(v) != K_STR))
		return;
	n = t->k == LT_STRUCT ? 0 : arrp(v) ? arr_n(v) : STR_N(v);
	if (t->k == LT_ARRAY && n == 0)
		return; /* nothing in it to write */
	if (gplaces_n == gplaces_cap) {
		gplaces_cap = gplaces_cap ? gplaces_cap * 2 : 1024;
		gplaces = realloc(gplaces, gplaces_cap * sizeof *gplaces);
		if (!gplaces) {
			fputs("ctil: out of memory\n", stderr);
			exit(2);
		}
	}
	me = gplaces_n++;
	gplaces[me] = (gplace){v, name, up, at, t->k == LT_STRUCT};
	if (t->k == LT_STRUCT) {
		slayout *ly = get_slayout(t->sname);
		L s = struct_slots(t->sname);
		for (i = 0; i < (size_t)ly->nslots; i++, s = CDR(s))
			gplace_note(STRUCT_SLOTS(v)[i], ly->slots[i].t, car(CAR(s)), me + 1, 0);
	} else if (KIND(v) == K_VEC && (t->elem->k == LT_STRUCT || t->elem->k == LT_ARRAY))
		for (i = 0; i < n; i++)
			gplace_note(VEC_P(v)[i], t->elem, NIL, me + 1, i);
}

/* *O*.I, *V*[3].X */
static void gplace_path(sbuf *b, const gplace *p)
{
	if (p->up)
		gplace_path(b, &gplaces[p->up - 1]);
	if (p->name == NIL)
		sb_printf(b, "[%zu]", p->at);
	else
		sb_printf(b, "%s%s", p->up ? "." : "", SYM_NAME(p->name));
}

static int gplace_cmp(const void *x, const void *y)
{
	const gplace *a = &gplaces[*(const size_t *)x], *b = &gplaces[*(const size_t *)y];
	return a->obj != b->obj ? ((uintptr_t)a->obj < (uintptr_t)b->obj ? -1 : 1) : a < b ? -1 : a > b;
}

/* refuse one structure or array in two places of the globals: the first such pair, in the globals' order */
static void refuse_shared_places(void)
{
	gvar *g;
	size_t *by, i, first = 0, second = 0;
	gplaces_n = 0;
	for (g = gvars; g; g = g->next)
		if (!g->is_host_var)
			gplace_note(SYM_VALUE(g->sym), g->t, g->sym, 0, 0);
	if (gplaces_n < 2)
		return;
	by = ctil_alloc(gplaces_n * sizeof *by);
	for (i = 0; i < gplaces_n; i++)
		by[i] = i;
	qsort(by, gplaces_n, sizeof *by, gplace_cmp);
	for (i = 1; i < gplaces_n; i++)
		if (gplaces[by[i]].obj == gplaces[by[i - 1]].obj && (!second || by[i] < second))
			first = by[i - 1], second = by[i];
	if (second) {
		sbuf a = {0, 0, 0}, b = {0, 0, 0};
		const char *what = gplaces[first].is_struct ? "structure" : "array";
		L form;
		/* a global that is the whole of it comes first: it is the one to name otherwise */
		if (gplaces[first].up && !gplaces[second].up)
			i = first, first = second, second = i;
		gplace_path(&a, &gplaces[first]);
		gplace_path(&b, &gplaces[second]);
		for (i = first; gplaces[i].up;)
			i = gplaces[i].up - 1;
		form = gplaces[i].name;
		ctil_error(form, "%s and %s are one %s, and would be two in the C, where a write to one is not seen in the "
				 "other: name the place by a macro, or give each %s of its own",
			   a.p, b.p, what, gplaces[first].is_struct ? "a structure" : "an array");
	}
}

void lower_program(FILE *out, const char *resolutes, const char *engine)
{
	lower_syms_init();
	os_externs_reset();
	host_tab_sym = ABSENT;
	host_tab_head = ABSENT;
	text_host_sym = ABSENT;
	text_host_head = ABSENT;
	if (slayout_cap) {
		size_t si;
		for (si = 0; si < slayout_cap; si++) {
			slayout_ht[si].sname = ABSENT;
			slayout_ht[si].slots = NULL;
		}
		slayout_n = 0;
	}
	L entries = (lowering_engine = engine, program_entries(engine)), e;
	sbuf wrappers = {0, 0, 0}, wprotos = {0, 0, 0}, ginit = {0, 0, 0};
	spec *s;
	gvar *g;
	int nent = list_length(entries), k = 0;
	L *esyms = ctil_alloc(sizeof(L) * (size_t)(nent ? nent : 1)), *ecnames = ctil_alloc(sizeof(L) * (size_t)(nent ? nent : 1));
	spec **esps = ctil_alloc(sizeof(spec *) * (size_t)(nent ? nent : 1));
	lt ***eplts = ctil_alloc(sizeof(lt **) * (size_t)(nent ? nent : 1));
	addr_entries = NIL;
	all_memo_arrs = NIL;
	if (ctil_opt.gpu_plan)
		plan_calibrate_gpu();
	for (e = entries; CONSP(e); e = CDR(e), k++) {
		L sym = car(CAR(e)), cname = cdr(CAR(e)), p, decls = NIL, types = NIL;
		L fn;
		int n, i;
		lt **plt;
		spec *sp;
		if (!(SYM_FLAGS(sym) & SF_FBOUND) || KIND(SYM_FN(sym)) != K_FN)
			ctil_error(sym, "entry %s is not a function", SYM_NAME(sym));
		fn = SYM_FN(sym);
		n = list_length(FN_PARAMS(fn));
		if (n < 0)
			ctil_error(fn, "entry with a non-simple lambda list");
		parse_body(FN_BODY(fn), &decls, NULL);
		decl_types(decls, &types);
		plt = ctil_alloc(sizeof(lt *) * (size_t)(n ? n : 1));
		for (i = 0, p = FN_PARAMS(fn); i < n; i++, p = CDR(p)) {
			L dt = decl_type_of(types, CAR(p));
			if (dt == ABSENT)
				ctil_error(fn, "entry parameter %s needs a declared type", SYM_NAME(CAR(p)));
			plt[i] = lt_parse(dt, fn);
		}
		sp = get_spec(sym, fn, plt, n, fn);
		if (sp->state == 0)
			lower_spec(sp);
		esyms[k] = sym, ecnames[k] = cname, esps[k] = sp, eplts[k] = plt;
	}
	/* specs left provisional (state 0) are lowered again, now that what they call is known */
	for (;;) {
		spec *q;
		for (q = specs; q && q->state != 0; q = q->next)
			;
		if (!q)
			break;
		lower_spec(q);
		if (q->state == 0)
			ctil_error(q->fn, "types of %s do not settle", SYM_NAME(q->sym));
	}
	/* Ensure every DEFINE-HOST-VAR global is typed and emitted so C resolutes can link against it. */
	if (!engine) {
		L hv = sym_in("CORE", "*CTIL-HOST-VARS*"), l;
		if (hv != ABSENT && (SYM_FLAGS(hv) & SF_BOUND)) {
			for (l = SYM_VALUE(hv); CONSP(l); l = CDR(l)) {
				L item = CAR(l);
				if (CONSP(item) && SYMBOLP(CAR(item)))
					get_gvar(CAR(item), item);
			}
		}
	}
	refuse_shared_places();
	if (!out) {
		addr_entries = NIL;
		return;
	}
	if (ctil_opt.emit_host_h && !engine)
		emit_host_header(ctil_opt.emit_host_h);
	assign_spec_sections(esps, ecnames, nent);
	for (k = 0; k < nent; k++) {
		spec *sp = esps[k];
		L cname = ecnames[k];
		lt **plt = eplts[k];
		int n = sp->nargs, i;
		int vd = sp->ret->k == LT_NONE || sp->ret->k == LT_NIL;
		const char *abi = !engine && addr_entry_has(esyms[k]) ? "CTIL_SYSV_ABI " : "";
		sb_printf(&wrappers, "%s%s " PFX "%s(", abi, vd ? "void" : lt_ctype(sp->ret), STR_P(cname));
		sb_printf(&wprotos, "%s%s " PFX "%s(", abi, vd ? "void" : lt_ctype(sp->ret), STR_P(cname));
		for (i = 0; i < n; i++) {
			sb_printf(&wrappers, "%s%s a%d", i ? ", " : "", lt_ctype(plt[i]), i);
			sb_printf(&wprotos, "%s%s", i ? ", " : "", lt_ctype(plt[i]));
		}
		sb_printf(&wprotos, "%s);\n", n ? "" : "void");
		sb_printf(&wrappers, "%s)\n{\n\t%s%s(", n ? "" : "void", vd ? "" : "return ", sp->cname);
		for (i = 0; i < n; i++)
			sb_printf(&wrappers, "%sa%d", i ? ", " : "", i);
		sb_add(&wrappers, ");\n}\n\n");
	}
	addr_entries = NIL;
	all_memo_arrs = NIL;
	/* Multi-TU split emission (--emit-parts N, N > 1): emit <stem>_shared.h, part 0 (out), and <stem>_p1..p{N-1}.c */
	if (ctil_opt.emit_parts > 1 && !engine && ctil_opt.emit_out_path) {
		int nparts = (int)ctil_opt.emit_parts;
		char sh_path[4096], part_path[4096];
		const char *sh_base;
		FILE *tmp, *shf;
		size_t nspecs = 0, total_bytes = 0, i;
		spec **sarr;
		size_t *sbytes;
		size_t pstart[64], pend[64];
		int p;
		ctil_part_path(ctil_opt.emit_out_path, -1, sh_path, sizeof sh_path);
		sh_base = sh_path;
		for (i = 0; sh_path[i]; i++)
			if (sh_path[i] == '/' || sh_path[i] == '\\')
				sh_base = sh_path + i + 1;
		/* 1. Shared header: preamble, CTIL_PART_VIS, structs, wprotos, extern spec protos, extern gvars */
		tmp = tmpfile();
		if (!tmp)
			ctil_error(ABSENT, "cannot make a temporary file");
		emit_preamble(tmp, resolutes, NULL);
		fprintf(tmp, "#if (defined(__GNUC__) || defined(__clang__)) && !defined(_WIN32) && !defined(__CYGWIN__)\n"
			     "#define CTIL_PART_VIS __attribute__((visibility(\"hidden\")))\n"
			     "#else\n#define CTIL_PART_VIS\n#endif\n\n");
		fputs(structs_out.p ? structs_out.p : "", tmp);
		fputs(wprotos.p ? wprotos.p : "", tmp);
		free(wprotos.p);
		for (s = specs; s; s = s->next)
			fprintf(tmp, "extern CTIL_PART_VIS %s%s;\n", spec_sec_attr(s), spec_proto_nostatic(s));
		fprintf(tmp, "\n");
		for (g = gvars; g; g = g->next) {
			uint32_t galign = 0;
			char abuf[32];
			const char *apfx = "";
			if (g->is_host_var) {
				emit_host_var_decl(tmp, g);
				continue;
			}
			if (g->is_tls)
				continue;
			if (core_alist_u32("*CTIL-ALIGNED-GLOBALS*", g->sym, &galign) &&
			    galign >= 8u && (galign & (galign - 1u)) == 0u) {
				snprintf(abuf, sizeof abuf, "CTIL_ALIGN(%u) ", galign);
				apfx = abuf;
			}
			if (g->t->k == LT_STRUCT)
				fprintf(tmp, "%sextern CTIL_PART_VIS struct %s %s;\n", apfx, struct_cname(g->t->sname), g->cname);
			else if (g->t->k == LT_ARRAY)
				fprintf(tmp, "%sextern CTIL_PART_VIS %s %s[%ld];\n", apfx,
					g->t->elem->k == LT_STRUCT ? fmt("struct %s", struct_cname(g->t->elem->sname))
								   : lt_ctype(g->t->elem),
					g->cname, g->t->n);
			else
				fprintf(tmp, "%sextern CTIL_PART_VIS %s %s;\n", apfx, lt_ctype(g->t), g->cname);
		}
		if (gvar_has_tls()) {
			fprintf(tmp, "\n");
			emit_tls_struct_def(tmp);
			fprintf(tmp, "extern CTIL_TLS CTIL_PART_VIS ctil_tls_state_t ctil_tls;\n");
		}
		shf = fopen(sh_path, "wb");
		if (!shf) {
			fclose(tmp);
			ctil_error(ABSENT, "cannot write %s", sh_path);
		}
		emit_pfx_copy(tmp, shf);
		fclose(tmp);
		if (fclose(shf) != 0)
			ctil_error(ABSENT, "cannot write %s", sh_path);
		/* 2. Partition specs into N contiguous byte-balanced slices (preserving DFS call locality) */
		for (s = specs; s; s = s->next)
			nspecs++;
		sarr = malloc((nspecs ? nspecs : 1) * sizeof(spec *));
		sbytes = malloc((nspecs ? nspecs : 1) * sizeof(size_t));
		for (i = 0, s = specs; s; s = s->next, i++) {
			sarr[i] = s;
			sbytes[i] = strlen(s->code) + (s->par ? strlen(s->par) : 0) + 128;
			total_bytes += sbytes[i];
		}
		{
			size_t cur = 0, rem_bytes = total_bytes;
			for (p = 0; p < nparts; p++) {
				pstart[p] = cur;
				if (p == nparts - 1) {
					cur = nspecs;
				} else if (cur < nspecs) {
					size_t target = rem_bytes / (size_t)(nparts - p);
					size_t acc = 0;
					while (cur < nspecs) {
						size_t sz = sbytes[cur];
						if (acc > 0 && acc + sz > target &&
						    (acc + sz - target) > (target - acc))
							break;
						acc += sz;
						cur++;
						if (acc >= target)
							break;
					}
					rem_bytes = acc < rem_bytes ? rem_bytes - acc : 0;
				}
				pend[p] = cur;
			}
		}
		/* 3. Part 0 (out): gvars, part0_defs, ctil_globals_init, emit_state, slice 0 of specs, wrappers */
		tmp = tmpfile();
		if (!tmp)
			ctil_error(ABSENT, "cannot make a temporary file");
		fprintf(tmp, "/* Generated by ctil from the description (part 0 of %d). Do not edit. */\n", nparts);
		fprintf(tmp, "#include \"%s\"\n\n", sh_base);
		if (part0_defs.p)
			fputs(part0_defs.p, tmp);
		emit_gvars_block(tmp, &ginit, "CTIL_PART_VIS ", 0);
		if (ginit.p) {
			fprintf(tmp, "\n__attribute__((constructor)) static void ctil_globals_init(void)\n{\n"
				     "\t__asm__ __volatile__(\"\");\n%s}\n", ginit.p);
			free(ginit.p);
		}
		fprintf(tmp, "\n");
		emit_state(tmp);
		for (i = pstart[0]; i < pend[0]; i++) {
			spec *sp = sarr[i];
			if (sp->par)
				fputs(sp->par, tmp);
			fprintf(tmp, "CTIL_PART_VIS %s%s\n{\n%s}\n\n", spec_sec_attr(sp), spec_proto_nostatic(sp), sp->code);
		}
		fputs(wrappers.p ? wrappers.p : "", tmp);
		free(wrappers.p);
		emit_pfx_copy(tmp, out);
		fclose(tmp);
		/* 4. Parts 1..N-1: <stem>_p<p>.c */
		for (p = 1; p < nparts; p++) {
			FILE *pf;
			ctil_part_path(ctil_opt.emit_out_path, p, part_path, sizeof part_path);
			tmp = tmpfile();
			if (!tmp)
				ctil_error(ABSENT, "cannot make a temporary file");
			fprintf(tmp, "/* Generated by ctil from the description (part %d of %d). Do not edit. */\n", p, nparts);
			fprintf(tmp, "#include \"%s\"\n\n", sh_base);
			if (pstart[p] == pend[p]) {
				fprintf(tmp, "typedef int ctil_empty_part_%d_;\n", p);
			} else {
				for (i = pstart[p]; i < pend[p]; i++) {
					spec *sp = sarr[i];
					if (sp->par)
						fputs(sp->par, tmp);
					fprintf(tmp, "CTIL_PART_VIS %s%s\n{\n%s}\n\n", spec_sec_attr(sp), spec_proto_nostatic(sp), sp->code);
				}
			}
			pf = fopen(part_path, "wb");
			if (!pf) {
				fclose(tmp);
				ctil_error(ABSENT, "cannot write %s", part_path);
			}
			emit_pfx_copy(tmp, pf);
			fclose(tmp);
			if (fclose(pf) != 0)
				ctil_error(ABSENT, "cannot write %s", part_path);
		}
		free(sarr);
		free(sbytes);
		return;
	}
	FILE *final = out;
	out = tmpfile();
	if (!out)
		ctil_error(ABSENT, "cannot make a temporary file");
	setvbuf(out, NULL, _IOFBF, 262144);
	setvbuf(final, NULL, _IOFBF, 262144);
	emit_preamble(out, resolutes, engine);
	fputs(structs_out.p ? structs_out.p : "", out);
	/* the entries first: lowered code may take their addresses */
	fputs(wprotos.p ? wprotos.p : "", out);
	free(wprotos.p);
	for (s = specs; s; s = s->next)
		fprintf(out, "%s%s;\n", spec_sec_attr(s), s->proto);
	fprintf(out, "\n");
	emit_gvars_block(out, &ginit, "static ", 1);
	if (ginit.p) {
		/* the nonzero leaves of the large globals (before main: ELF .init_array). The empty asm
		 * keeps LLVM's GlobalOpt from running the constructor at compile time, which would put
		 * the stores back into an initialiser in .data */
		fprintf(out, "\n__attribute__((constructor)) static void ctil_globals_init(void)\n{\n"
			     "\t__asm__ __volatile__(\"\");\n%s}\n", ginit.p);
		free(ginit.p);
	}
	fprintf(out, "\n");
	emit_state(out);
	for (s = specs; s; s = s->next) {
		if (s->par)
			fputs(s->par, out);
		fprintf(out, "%s%s\n{\n%s}\n\n", spec_sec_attr(s), s->proto, s->code);
	}
	fputs(wrappers.p ? wrappers.p : "", out);
	free(wrappers.p);
	if (engine)
		emit_engine(out, engine, esyms, ecnames, esps, eplts, k);
	/* PFX -> "<prefix>_" */
	emit_pfx_copy(out, final);
	fclose(out);
}
