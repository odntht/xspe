/* Builtin functions of the transpile-time evaluator.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#define _DEFAULT_SOURCE /* glibc: clock_gettime under -std=c99 */
#include "lisp.h"
#include "engine.h"
#include "gpudisp.h"
#include "value.h"

#include <ctype.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define A0 car(args)
#define A1 car(cdr(args))
#define A2 car(cdr(cdr(args)))
#define A3 car(cdr(cdr(cdr(args))))
#define DEF(name) static L name(L args, L form)

void mark_special(L sym);

#if defined(__GNUC__)
__attribute__((noreturn))
#endif
static L type_err(L x, const char *want, L form);
static L type_err(L x, const char *want, L form)
{
	ctil_error(form, "%s is not %s", print_to_string(x, 1), want);
}

static iv int_arg(L x, L form)
{
	if (!INTP(x))
		type_err(x, "an integer", form);
	return INT_IV(x);
}

static L S_KW_KEY, S_KW_TEST, S_KW_TEST_NOT, S_KW_START, S_KW_END, S_KW_FROM_END;
static L S_PCT_STRUCT_INCLUDE, S_STAR_STDOUT, S_ENDP_SYM, S_CHAR_SYM;
static L S_KW_INTERNAL, S_KW_EXTERNAL, S_KW_INHERITED;

static inline int small_int(L x, L form)
{
	if (IMMP(x))
		return (int)ctil_imm_decode(x);
	{
		iv v = int_arg(x, form);
		if (!iv_fits_i64(v) || iv_to_i64(v) < -2147483647 || iv_to_i64(v) > 2147483647)
			ctil_error(form, "integer out of range");
		return (int)iv_to_i64(v);
	}
}

static L chk_ovf(iv v, int ovf, L form)
{
	if (ovf)
		ctil_error(form, "integer arithmetic exceeds 1023 bits at transpile time");
	return mk_int(v);
}

static double flt_val(L x, L form)
{
	if (KIND(x) == K_FLT)
		return FLT_V(x);
	if (INTP(x))
		return iv_to_double(INT_IV(x));
	type_err(x, "a number", form);
}

static int numberp(L x) { return KIND(x) == K_INT || KIND(x) == K_FLT; }

static const char *str_arg(L x, L form)
{
	if (STRP(x))
		return STR_P(x);
	if (SYMBOLP(x))
		return SYM_NAME(x)[0] == ':' && SYM_NAME(x)[1] ? SYM_NAME(x) + 1 : SYM_NAME(x);
	if (KIND(x) == K_CHR) {
		static char b[2];
		b[0] = (char)CHR_CODE(x);
		b[1] = 0;
		return b;
	}
	type_err(x, "a string designator", form);
}

/* ---- arithmetic ---------------------------------------------------------- */

enum { OP_ADD, OP_SUB, OP_MUL };

static L arith2(int op, L a, L b, L form)
{
	if (IMMP(a) && IMMP(b)) {
		int64_t x = ctil_imm_decode(a), y = ctil_imm_decode(b);
		int64_t r = op == OP_ADD ? x + y : op == OP_SUB ? x - y : x * y;
		return ctil_imm_fits(r) ? ctil_imm_encode(r) : mk_int64(r);
	}
	if (INTP(a) && INTP(b)) {
		int ovf = 0;
		iv r = op == OP_ADD ? iv_add(INT_IV(a), INT_IV(b), &ovf)
			 : op == OP_SUB ? iv_sub(INT_IV(a), INT_IV(b), &ovf)
					: iv_mul(INT_IV(a), INT_IV(b), &ovf);
		return chk_ovf(r, ovf, form);
	}
	{
		double x = flt_val(a, form), y = flt_val(b, form), r;
		int dbl = (KIND(a) == K_FLT && FLT_DBL(a)) || (KIND(b) == K_FLT && FLT_DBL(b));
		r = op == OP_ADD ? x + y : op == OP_SUB ? x - y : x * y;
		if (!dbl)
			r = (float)r;
		return mk_flt(r, dbl);
	}
}

L btil_arith2(int op, L a, L b, L form) { return arith2(op, a, b, form); }

DEF(p_add)
{
	L r;
	if (!CONSP(args))
		return ctil_imm_encode(0);
	r = CAR(args);
	args = CDR(args);
	if (!CONSP(args))
		return numberp(r) ? r : arith2(OP_ADD, ctil_imm_encode(0), r, form);
	for (; CONSP(args); args = CDR(args))
		r = arith2(OP_ADD, r, CAR(args), form);
	return r;
}

DEF(p_mul)
{
	L r;
	if (!CONSP(args))
		return ctil_imm_encode(1);
	r = CAR(args);
	args = CDR(args);
	if (!CONSP(args))
		return numberp(r) ? r : arith2(OP_MUL, ctil_imm_encode(1), r, form);
	for (; CONSP(args); args = CDR(args))
		r = arith2(OP_MUL, r, CAR(args), form);
	return r;
}

DEF(p_sub)
{
	L r = A0;
	if (CDR(args) == NIL) {
		if (IMMP(r)) {
			int64_t v = -ctil_imm_decode(r);
			return v == 0 ? r : mk_int64(v);
		}
		if (KIND(r) == K_FLT) /* negation, not 0 - x: (- 0.0) is -0.0 */
			return mk_flt(-FLT_V(r), FLT_DBL(r));
		return arith2(OP_SUB, ctil_imm_encode(0), r, form);
	}
	for (args = CDR(args); CONSP(args); args = CDR(args))
		r = arith2(OP_SUB, r, CAR(args), form);
	return r;
}

DEF(p_div)
{
	L r = A0;
	if (CDR(args) == NIL)
		args = list2(mk_int64(1), r), r = mk_int64(1);
	for (args = CDR(args); CONSP(args); args = CDR(args)) {
		L b = CAR(args);
		if (INTP(r) && INTP(b)) {
			iv rem;
			int ovf = 0;
			iv q = iv_div(INT_IV(r), INT_IV(b), 0, &rem, &ovf);
			if (ovf)
				ctil_error(form, "division by zero");
			if (iv_sign(rem))
				ctil_error(form, "/ would make a ratio (not supported); use FLOOR or TRUNCATE");
			r = mk_int(q);
		} else {
			int dbl = (KIND(r) == K_FLT && FLT_DBL(r)) || (KIND(b) == K_FLT && FLT_DBL(b));
			double v = flt_val(r, form) / flt_val(b, form);
			r = mk_flt(dbl ? v : (float)v, dbl);
		}
	}
	return r;
}

static int num_cmp(L a, L b, L form)
{
	if (IMMP(a) && IMMP(b))
		return a < b ? -1 : a > b ? 1 : 0;
	if (INTP(a) && INTP(b))
		return iv_cmp(INT_IV(a), INT_IV(b));
	{
		double x = flt_val(a, form), y = flt_val(b, form);
		return x < y ? -1 : x > y ? 1 : x == y ? 0 : 2; /* 2: unordered (a NaN) */
	}
}

int btil_num_cmp(L a, L b, L form) { return num_cmp(a, b, form); }

#define CMPDEF(name, test)                                                     \
	DEF(name)                                                              \
	{                                                                      \
		for (; CONSP(CDR(args)); args = CDR(args)) {                   \
			int c = num_cmp(CAR(args), CAR(CDR(args)), form);      \
			if (!(test))                                           \
				return NIL;                                    \
		}                                                              \
		if (!numberp(A0))                                              \
			type_err(A0, "a number", form);                        \
		return T;                                                      \
	}
CMPDEF(p_numeq, c == 0)
CMPDEF(p_lt, c == -1)
CMPDEF(p_gt, c == 1)
CMPDEF(p_le, c == -1 || c == 0)
CMPDEF(p_ge, c == 1 || c == 0)

DEF(p_numne)
{
	L a, b;
	for (a = args; CONSP(a); a = CDR(a))
		for (b = CDR(a); CONSP(b); b = CDR(b))
			if (num_cmp(CAR(a), CAR(b), form) == 0)
				return NIL;
	return T;
}

DEF(p_max)
{
	L r = A0;
	for (args = CDR(args); CONSP(args); args = CDR(args))
		if (num_cmp(CAR(args), r, form) == 1)
			r = CAR(args);
	return r;
}

DEF(p_min)
{
	L r = A0;
	for (args = CDR(args); CONSP(args); args = CDR(args))
		if (num_cmp(CAR(args), r, form) == -1)
			r = CAR(args);
	return r;
}

/* floor/ceiling/truncate/round with optional divisor; two values */
static L divide(L args, L form, int mode)
{
	L a = A0, b = CDR(args) != NIL ? A1 : ctil_imm_encode(1);
	if (IMMP(a) && IMMP(b) && (mode == 0 || mode == 1)) {
		uint32_t x = a & CTIL_HANDLE_MASK, y = b & CTIL_HANDLE_MASK;
		if (y == 0)
			ctil_error(form, "division by zero");
		return call_values(list2(ctil_imm_encode((int64_t)(x / y)), ctil_imm_encode((int64_t)(x % y))));
	}
	if (INTP(a) && INTP(b)) {
		int ovf = 0;
		iv rem, q = iv_div(INT_IV(a), INT_IV(b), mode == 0, &rem, &ovf);
		if (iv_sign(INT_IV(b)) == 0)
			ctil_error(form, "division by zero");
		if (mode == 2 && iv_sign(rem) && iv_negp(rem) == iv_negp(INT_IV(b))) {
			/* ceiling from truncate */
			q = iv_add(q, iv_from_i64(1), &ovf);
			rem = iv_sub(rem, INT_IV(b), &ovf);
		}
		if (mode == 3) { /* round to even */
			iv r2, babs, rabs;
			int o2 = 0;
			q = iv_div(INT_IV(a), INT_IV(b), 1, &rem, &ovf);
			r2 = iv_shl(rem, 1, &o2);
			babs = iv_negp(INT_IV(b)) ? iv_neg(INT_IV(b), &o2) : INT_IV(b);
			rabs = iv_negp(r2) ? iv_neg(r2, &o2) : r2;
			if (iv_cmp(rabs, babs) > 0 || (iv_cmp(rabs, babs) == 0 && (iv_lo(q) & 1))) {
				q = iv_add(q, iv_from_i64(1), &ovf);
				rem = iv_sub(rem, INT_IV(b), &ovf);
			}
		}
		return call_values(list2(chk_ovf(q, ovf, form), mk_int(rem)));
	}
	{
		double x = flt_val(a, form), y = flt_val(b, form), q;
		double qq = x / y;
		q = mode == 0 ? floor(qq) : mode == 1 ? trunc(qq) : mode == 2 ? ceil(qq) : nearbyint(qq);
		{
			int dbl = (KIND(a) == K_FLT && FLT_DBL(a)) || (KIND(b) == K_FLT && FLT_DBL(b));
			iv qi;
			if (fabs(q) < 9.2e18)
				qi = iv_from_i64((int64_t)q);
			else
				ctil_error(form, "float too large to convert to integer");
			return call_values(list2(mk_int(qi), mk_flt(x - q * y, dbl)));
		}
	}
}

DEF(p_floor) { return divide(args, form, 0); }
DEF(p_truncate) { return divide(args, form, 1); }
DEF(p_ceiling) { return divide(args, form, 2); }
DEF(p_round) { return divide(args, form, 3); }

DEF(p_mod)
{
	L a = A0, b = A1;
	if (IMMP(a) && IMMP(b)) {
		uint32_t y = b & CTIL_HANDLE_MASK;
		if (y == 0)
			ctil_error(form, "division by zero");
		return ctil_imm_encode((int64_t)((a & CTIL_HANDLE_MASK) % y));
	}
	divide(args, form, 0);
	mv_set = 0;
	return car(cdr(mv_list));
}

DEF(p_rem)
{
	L a = A0, b = A1;
	if (IMMP(a) && IMMP(b)) {
		uint32_t y = b & CTIL_HANDLE_MASK;
		if (y == 0)
			ctil_error(form, "division by zero");
		return ctil_imm_encode((int64_t)((a & CTIL_HANDLE_MASK) % y));
	}
	divide(args, form, 1);
	mv_set = 0;
	return car(cdr(mv_list));
}

DEF(p_abs)
{
	if (IMMP(A0))
		return A0;
	if (INTP(A0)) {
		int ovf = 0;
		iv r;
		if (!iv_negp(INT_IV(A0)))
			return A0;
		r = iv_neg(INT_IV(A0), &ovf); /* before chk_ovf reads ovf: C does not order a call's arguments */
		return chk_ovf(r, ovf, form);
	}
	return mk_flt(fabs(flt_val(A0, form)), FLT_DBL(A0));
}

DEF(p_expt)
{
	L b = A0, e = A1;
	if (INTP(b) && INTP(e) && iv_sign(INT_IV(e)) >= 0) {
		int64_t n = iv_to_i64(INT_IV(e));
		L r = mk_int64(1);
		while (n-- > 0)
			r = arith2(OP_MUL, r, b, form);
		return r;
	}
	{
		int dbl = (KIND(b) == K_FLT && FLT_DBL(b)) || (KIND(e) == K_FLT && FLT_DBL(e));
		double v = pow(flt_val(b, form), flt_val(e, form));
		return mk_flt(dbl ? v : (float)v, dbl);
	}
}

DEF(p_sqrt)
{
	int dbl = KIND(A0) == K_FLT && FLT_DBL(A0);
	double v = sqrt(flt_val(A0, form));
	return mk_flt(dbl ? v : (float)v, dbl);
}

/* the transcendental functions of real floats (no complex results: a
   negative LOG or SQRT argument gives a NaN, as the C the lowering emits) */
static L flt_fn(L args, L form, double (*f)(double))
{
	int dbl = KIND(A0) == K_FLT && FLT_DBL(A0);
	double v = f(flt_val(A0, form));
	return mk_flt(dbl ? v : (float)v, dbl);
}
DEF(p_exp) { return flt_fn(args, form, exp); }
DEF(p_sin) { return flt_fn(args, form, sin); }
DEF(p_cos) { return flt_fn(args, form, cos); }
DEF(p_tan) { return flt_fn(args, form, tan); }
DEF(p_asin) { return flt_fn(args, form, asin); }
DEF(p_acos) { return flt_fn(args, form, acos); }
/* (atan y) or (atan y x), the angle of the point (x, y) */
DEF(p_atan)
{
	int dbl = (KIND(A0) == K_FLT && FLT_DBL(A0)) || (CDR(args) != NIL && KIND(A1) == K_FLT && FLT_DBL(A1));
	double v = CDR(args) == NIL ? atan(flt_val(A0, form)) : atan2(flt_val(A0, form), flt_val(A1, form));
	return mk_flt(dbl ? v : (float)v, dbl);
}
DEF(p_log)
{
	int dbl = (KIND(A0) == K_FLT && FLT_DBL(A0)) || (CDR(args) != NIL && KIND(A1) == K_FLT && FLT_DBL(A1));
	double x = flt_val(A0, form), v;
	if (CDR(args) == NIL)
		v = log(x);
	else {
		double b = flt_val(A1, form);
		v = b == 2.0 ? log2(x) : b == 10.0 ? log10(x) : log(x) / log(b);
	}
	return mk_flt(dbl ? v : (float)v, dbl);
}

DEF(p_float)
{
	int dbl = 0;
	if (CDR(args) != NIL)
		dbl = KIND(A1) == K_FLT && FLT_DBL(A1);
	else if (KIND(A0) == K_FLT)
		return A0;
	if (!dbl && INTP(A0)) /* one rounding to a single, not two through a double */
		return mk_flt(iv_to_float(INT_IV(A0)), 0);
	{
		double v = flt_val(A0, form);
		return mk_flt(dbl ? v : (float)v, dbl);
	}
}

DEF(p_float_bits)
{
	/* (%float-bits x) -> IEEE bits of a single or double float */
	L x = A0;
	if (KIND(x) != K_FLT)
		type_err(x, "a float", form);
	if (FLT_DBL(x)) {
		uint64_t u;
		memcpy(&u, &FLT_V(x), 8);
		return mk_int(iv_from_u64(u));
	} else {
		float f = (float)FLT_V(x);
		uint32_t u;
		memcpy(&u, &f, 4);
		return mk_int(iv_from_u64(u));
	}
}

DEF(p_bits_float)
{
	/* (%bits-float bits double-p) */
	uint64_t u = iv_lo(int_arg(A0, form));
	if (A1 != NIL) {
		double d;
		memcpy(&d, &u, 8);
		return mk_flt(d, 1);
	} else {
		uint32_t w = (uint32_t)u;
		float f;
		memcpy(&f, &w, 4);
		return mk_flt(f, 0);
	}
}

DEF(p_zerop)
{
	L a = A0;
	if (IMMP(a))
		return BOOL(a == ctil_imm_encode(0));
	return BOOL(num_cmp(a, ctil_imm_encode(0), form) == 0);
}
DEF(p_plusp)
{
	L a = A0;
	if (IMMP(a))
		return BOOL(a != ctil_imm_encode(0));
	return BOOL(num_cmp(a, ctil_imm_encode(0), form) > 0);
}
DEF(p_minusp)
{
	L a = A0;
	if (IMMP(a))
		return NIL;
	return BOOL(num_cmp(a, ctil_imm_encode(0), form) < 0);
}
DEF(p_oddp)
{
	L a = A0;
	if (IMMP(a))
		return BOOL(a & 1u);
	return BOOL(iv_lo(int_arg(a, form)) & 1);
}
DEF(p_evenp)
{
	L a = A0;
	if (IMMP(a))
		return BOOL(!(a & 1u));
	return BOOL(!(iv_lo(int_arg(a, form)) & 1));
}
DEF(p_1p) { return arith2(OP_ADD, A0, ctil_imm_encode(1), form); }
DEF(p_1m) { return arith2(OP_SUB, A0, ctil_imm_encode(1), form); }

/* ---- bits ------------------------------------------------------------------ */

L btil_logand2(L a, L b, L form)
{
	if (IMMP(a) && IMMP(b))
		return a & b;
	return mk_int(iv_and(int_arg(a, form), int_arg(b, form)));
}

L btil_logior2(L a, L b, L form)
{
	if (IMMP(a) && IMMP(b))
		return a | b;
	return mk_int(iv_or(int_arg(a, form), int_arg(b, form)));
}

L btil_logxor2(L a, L b, L form)
{
	if (IMMP(a) && IMMP(b))
		return CTIL_IMM_BIT | (a ^ b);
	return mk_int(iv_xor(int_arg(a, form), int_arg(b, form)));
}

L btil_ash2(L a, L b, L form)
{
	int n = small_int(b, form), ovf = 0;
	if (IMMP(a)) {
		uint64_t v = (uint64_t)(a & CTIL_HANDLE_MASK);
		if (n <= 0)
			return n <= -31 ? ctil_imm_encode(0) : ctil_imm_encode((int64_t)(v >> (-n)));
		if (n <= 31) {
			uint64_t r = v << n;
			return r <= (uint64_t)CTIL_IMM_MAX ? ctil_imm_encode((int64_t)r) : mk_int64((int64_t)r);
		}
	}
	{
		iv v = int_arg(a, form);
		if (n >= 0) {
			iv r = iv_shl(v, n, &ovf); /* before chk_ovf reads ovf */
			return chk_ovf(r, ovf, form);
		}
		return mk_int(iv_sar(v, -n));
	}
}

DEF(p_logand)
{
	iv r;
	if (!CONSP(args))
		return mk_int64(-1);
	if (IMMP(CAR(args))) {
		L acc = CAR(args);
		for (args = CDR(args); CONSP(args) && IMMP(CAR(args)); args = CDR(args))
			acc &= CAR(args);
		if (!CONSP(args))
			return acc;
		r = iv_from_u64((uint64_t)(acc & CTIL_HANDLE_MASK));
	} else {
		r = int_arg(CAR(args), form);
		args = CDR(args);
	}
	for (; CONSP(args); args = CDR(args))
		r = iv_and(r, int_arg(CAR(args), form));
	return mk_int(r);
}

DEF(p_logior)
{
	iv r;
	if (!CONSP(args))
		return ctil_imm_encode(0);
	if (IMMP(CAR(args))) {
		L acc = CAR(args);
		for (args = CDR(args); CONSP(args) && IMMP(CAR(args)); args = CDR(args))
			acc |= CAR(args);
		if (!CONSP(args))
			return acc;
		r = iv_from_u64((uint64_t)(acc & CTIL_HANDLE_MASK));
	} else {
		r = int_arg(CAR(args), form);
		args = CDR(args);
	}
	for (; CONSP(args); args = CDR(args))
		r = iv_or(r, int_arg(CAR(args), form));
	return mk_int(r);
}

DEF(p_logxor)
{
	iv r;
	if (!CONSP(args))
		return ctil_imm_encode(0);
	if (IMMP(CAR(args))) {
		uint32_t acc = CAR(args) & CTIL_HANDLE_MASK;
		for (args = CDR(args); CONSP(args) && IMMP(CAR(args)); args = CDR(args))
			acc ^= (CAR(args) & CTIL_HANDLE_MASK);
		if (!CONSP(args))
			return CTIL_IMM_BIT | acc;
		r = iv_from_u64((uint64_t)acc);
	} else {
		r = int_arg(CAR(args), form);
		args = CDR(args);
	}
	for (; CONSP(args); args = CDR(args))
		r = iv_xor(r, int_arg(CAR(args), form));
	return mk_int(r);
}

L btil_lognot(L a, L form)
{
	if (IMMP(a))
		return mk_int64(~ctil_imm_decode(a));
	return mk_int(iv_not(int_arg(a, form)));
}

DEF(p_lognot) { return btil_lognot(A0, form); }

DEF(p_ash) { return btil_ash2(A0, A1, form); }

L btil_logbitp(L ni, L x, L form)
{
	int n = small_int(ni, form);
	if (n < 0)
		n = 0;
	if (IMMP(x))
		return BOOL(n < 31 && (((x & CTIL_HANDLE_MASK) >> n) & 1u));
	return BOOL(iv_bit(int_arg(x, form), n));
}

DEF(p_logbitp) { return btil_logbitp(A0, A1, form); }

L btil_min2(L a, L b, L form)
{
	if (IMMP(a) && IMMP(b))
		return a <= b ? a : b;
	return num_cmp(a, b, form) <= 0 ? a : b;
}

L btil_max2(L a, L b, L form)
{
	if (IMMP(a) && IMMP(b))
		return a >= b ? a : b;
	return num_cmp(a, b, form) >= 0 ? a : b;
}

DEF(p_logcount)
{
	L x = A0;
	if (IMMP(x)) {
#if defined(__GNUC__)
		return ctil_imm_encode(__builtin_popcount(x & CTIL_HANDLE_MASK));
#else
		uint32_t v = x & CTIL_HANDLE_MASK;
		int c = 0;
		for (; v; v &= v - 1)
			c++;
		return ctil_imm_encode(c);
#endif
	}
	return mk_int64(iv_logcount(int_arg(x, form)));
}

DEF(p_integer_length)
{
	L x = A0;
	if (IMMP(x)) {
		uint32_t v = x & CTIL_HANDLE_MASK;
		if (!v)
			return ctil_imm_encode(0);
#if defined(__GNUC__)
		return ctil_imm_encode(32 - __builtin_clz(v));
#else
		{
			int c = 0;
			while (v) {
				v >>= 1;
				c++;
			}
			return ctil_imm_encode(c);
		}
#endif
	}
	return mk_int64(iv_length(int_arg(x, form)));
}

static iv low_mask(int size, L form)
{
	iv r;
	int full, rem, i;
	if (size < 0 || size > 510)
		ctil_error(form, "byte size %d out of range", size);
	memset(&r, 0, sizeof r);
	full = size >> 6;
	rem = size & 63;
	for (i = 0; i < full; i++)
		r.w[i] = ~(uint64_t)0;
	if (rem)
		r.w[full] = ((uint64_t)1 << rem) - 1;
	return r;
}

/* byte specifiers are (size . position) conses */
DEF(p_byte) { return cons(A0, A1); }
DEF(p_byte_size) { return car(A0); }
DEF(p_byte_position) { return cdr(A0); }

L btil_ldb3(L sz_o, L pos_o, L x, L form)
{
	int size = small_int(sz_o, form), pos = small_int(pos_o, form);
	if (size < 0 || size > 510)
		ctil_error(form, "byte size %d out of range", size);
	if (IMMP(x) && size <= 31 && pos >= 0) {
		uint32_t v = pos >= 31 ? 0u : ((x & CTIL_HANDLE_MASK) >> pos);
		uint32_t m = size == 31 ? 0x7FFFFFFFu : ((1u << size) - 1u);
		return CTIL_IMM_BIT | (v & m);
	}
	if (size == 0) {
		if (!INTP(x))
			int_arg(x, form);
		return CTIL_IMM_BIT;
	}
	if (size <= 64 && pos >= 0 && INTP(x)) {
		uint64_t val;
		if (IMMP(x)) {
			uint64_t u = (uint64_t)(x & CTIL_HANDLE_MASK);
			val = pos >= 31 ? 0 : (u >> pos);
		} else {
			const iv *vp = &g_objs.i.v[H_IDX(x)];
			int ws = pos >> 6, bs = pos & 63;
			uint64_t ext = (vp->w[IV_WORDS - 1] >> 63) ? ~(uint64_t)0 : 0;
			uint64_t lo = ws < IV_WORDS ? vp->w[ws] : ext;
			if (bs == 0) {
				val = lo;
			} else {
				uint64_t hi = ws + 1 < IV_WORDS ? vp->w[ws + 1] : ext;
				val = (lo >> bs) | (hi << (64 - bs));
			}
		}
		if (size < 64)
			val &= ((uint64_t)1 << size) - 1;
		return mk_int_u64(val);
	}
	return mk_int(iv_and(iv_sar(int_arg(x, form), pos), low_mask(size, form)));
}

DEF(p_ldb)
{
	L bs = A0;
	return btil_ldb3(car(bs), cdr(bs), A1, form);
}

L btil_dpb4(L nv_o, L sz_o, L pos_o, L x, L form)
{
	int size = small_int(sz_o, form), pos = small_int(pos_o, form), ovf = 0;
	if (size < 0 || size > 510)
		ctil_error(form, "byte size %d out of range", size);
	if (size == 0) {
		if (!INTP(nv_o))
			int_arg(nv_o, form);
		if (!INTP(x))
			int_arg(x, form);
		return x;
	}
	if (IMMP(nv_o) && IMMP(x) && pos >= 0 && size + pos <= 31) {
		uint32_t m = size == 31 ? 0x7FFFFFFFu : ((1u << size) - 1u);
		uint32_t ins = ((nv_o & CTIL_HANDLE_MASK) & m) << pos;
		uint32_t res = ((x & CTIL_HANDLE_MASK) & ~(m << pos)) | ins;
		return CTIL_IMM_BIT | res;
	}
	if (pos >= 0 && size <= 64 && pos + size <= 64 && INTP(nv_o) && INTP(x)) {
		uint64_t nv_lo = IMMP(nv_o) ? (uint64_t)(nv_o & CTIL_HANDLE_MASK) : g_objs.i.v[H_IDX(nv_o)].w[0];
		uint64_t mask = size == 64 ? ~(uint64_t)0 : (((uint64_t)1 << size) - 1);
		uint64_t pmask = mask << pos;
		uint64_t ins = (nv_lo & mask) << pos;
		if (IMMP(x)) {
			uint64_t res = (((uint64_t)(x & CTIL_HANDLE_MASK)) & ~pmask) | ins;
			return mk_int_u64(res);
		} else {
			iv r = g_objs.i.v[H_IDX(x)];
			r.w[0] = (r.w[0] & ~pmask) | ins;
			return mk_int(r);
		}
	}
	{
		iv m = iv_shl(low_mask(size, form), pos, &ovf);
		iv nv = iv_shl(int_arg(nv_o, form), pos, &ovf);
		return mk_int(iv_or(iv_and(int_arg(x, form), iv_not(m)), iv_and(nv, m)));
	}
}

DEF(p_dpb)
{
	L bs = A1;
	return btil_dpb4(A0, car(bs), cdr(bs), A2, form);
}

/* ---- equality ----------------------------------------------------------- */

int eql(L a, L b)
{
	if (a == b)
		return 1;
	if (KIND(a) != KIND(b))
		return 0;
	if (KIND(a) == K_INT) /* an integer an immediate holds is never boxed (mk_int): two differ as words */
		return !IMMP(a) && !IMMP(b) && iv_eq(INT_IV(a), INT_IV(b));
	if (KIND(a) == K_FLT)
		return FLT_DBL(a) == FLT_DBL(b) && FLT_V(a) == FLT_V(b);
	if (KIND(a) == K_CHR)
		return CHR_CODE(a) == CHR_CODE(b);
	return 0;
}

/* EQUAL and EQUALP of one object are true whatever it holds: the eq test first keeps a walk of shared
 * structure (a DAG, symexec's values that hold the same old value under each DPB) linear, where walking it as a
 * tree was exponential in the sharing */
int equal(L a, L b)
{
	while (CONSP(a) && CONSP(b)) {
		if (a == b)
			return 1;
		if (!equal(CAR(a), CAR(b)))
			return 0;
		a = CDR(a);
		b = CDR(b);
	}
	if (STRP(a) && STRP(b))
		return STR_N(a) == STR_N(b) && !memcmp(STR_P(a), STR_P(b), STR_N(a));
	return eql(a, b);
}

static int equalp(L a, L b)
{
	if (a == b)
		return 1;
	if (STRP(a) && STRP(b)) {
		size_t i;
		if (STR_N(a) != STR_N(b))
			return 0;
		for (i = 0; i < STR_N(a); i++)
			if (toupper((unsigned char)STR_P(a)[i]) != toupper((unsigned char)STR_P(b)[i]))
				return 0;
		return 1;
	}
	if (numberp(a) && numberp(b))
		return num_cmp(a, b, ABSENT) == 0;
	if (CONSP(a) && CONSP(b))
		return equalp(CAR(a), CAR(b)) && equalp(CDR(a), CDR(b));
	if (arrp(a) && arrp(b)) {
		size_t i;
		if (arr_n(a) != arr_n(b))
			return 0;
		for (i = 0; i < arr_n(a); i++)
			if (!equalp(arr_ref(a, i), arr_ref(b, i)))
				return 0;
		return 1;
	}
	return eql(a, b);
}

DEF(p_eq)
{
	L a = A0, b = A1;
	if (a == b)
		return T;
	if (IMMP(a) || IMMP(b))
		return NIL;
	return BOOL((H_KIND(a) == K_INT && H_KIND(b) == K_INT && iv_eq(g_objs.i.v[H_IDX(a)], g_objs.i.v[H_IDX(b)])) ||
		    (H_KIND(a) == K_CHR && H_KIND(b) == K_CHR && CHR_CODE(a) == CHR_CODE(b)));
}
DEF(p_eql) { return BOOL(eql(A0, A1)); }
DEF(p_equal) { return BOOL(equal(A0, A1)); }
DEF(p_equalp) { return BOOL(equalp(A0, A1)); }

/* ---- type predicates ------------------------------------------------------ */

DEF(p_consp) { return BOOL(CONSP(A0)); }
DEF(p_listp) { return BOOL(LISTP(A0)); }
DEF(p_atom) { return BOOL(!CONSP(A0)); }
DEF(p_null) { return BOOL(A0 == NIL); }
DEF(p_symbolp) { return BOOL(SYMBOLP(A0)); }
DEF(p_keywordp) { return BOOL(is_keyword(A0)); }
DEF(p_stringp) { return BOOL(STRP(A0)); }
DEF(p_numberp) { return BOOL(numberp(A0)); }
DEF(p_integerp) { return BOOL(INTP(A0)); }
DEF(p_floatp) { return BOOL(KIND(A0) == K_FLT); }
DEF(p_characterp) { return BOOL(KIND(A0) == K_CHR); }
DEF(p_functionp) { return BOOL(KIND(A0) == K_FN || KIND(A0) == K_PRIM); }
DEF(p_vectorp) { return BOOL(arrp(A0) || STRP(A0)); }
DEF(p_hash_table_p) { return BOOL(KIND(A0) == K_HASH); }

/* ---- lists ------------------------------------------------------------------ */

DEF(p_car) { return car(A0); }
DEF(p_cdr) { return cdr(A0); }
DEF(p_cons) { return cons(A0, A1); }
DEF(p_list) { return estk_copy(args); }

DEF(p_liststar)
{
	L head = NIL, tail = NIL;
	for (; CONSP(CDR(args)); args = CDR(args)) {
		L c = cons(CAR(args), NIL);
		if (tail == NIL)
			head = c;
		else
			CDR(tail) = c;
		tail = c;
	}
	if (tail == NIL)
		return CAR(args);
	CDR(tail) = CAR(args);
	return head;
}

DEF(p_rplaca)
{
	if (!CONSP(A0))
		type_err(A0, "a cons", form);
	CAR(A0) = A1;
	return A0;
}

DEF(p_rplacd)
{
	if (!CONSP(A0))
		type_err(A0, "a cons", form);
	CDR(A0) = A1;
	return A0;
}

DEF(p_append)
{
	L r = NIL, parts = NIL;
	for (; CONSP(args); args = CDR(args))
		parts = cons(CAR(args), parts);
	if (parts == NIL)
		return NIL;
	r = CAR(parts);
	for (parts = CDR(parts); CONSP(parts); parts = CDR(parts))
		r = append2(CAR(parts), r);
	return r;
}

DEF(p_nconc)
{
	L r = NIL, tail = NIL;
	for (; CONSP(args); args = CDR(args)) {
		L x = CAR(args);
		if (x == NIL)
			continue;
		if (tail == NIL)
			r = x;
		else
			CDR(tail) = x;
		tail = x;
		while (CONSP(tail) && CONSP(CDR(tail)))
			tail = CDR(tail);
	}
	return r;
}

/* a copy of list X's conses, ending in X's own tail: (copy-list '(1 2 . 3)) is (1 2 . 3) (CLHS COPY-LIST) */
static L copy_list(L x)
{
	L head = NIL, tail = NIL;
	for (; CONSP(x); x = CDR(x)) {
		L c = cons(CAR(x), NIL);
		if (tail == NIL)
			head = c;
		else
			CDR(tail) = c;
		tail = c;
	}
	if (tail == NIL)
		return x;
	CDR(tail) = x;
	return head;
}

L btil_reverse(L x, L form)
{
	L r = NIL;
	(void)form;
	if (STRP(x)) {
		L s = mk_str(STR_P(x), STR_N(x));
		size_t i, n = STR_N(x);
		for (i = 0; i < n; i++)
			STR_P(s)[i] = STR_P(x)[n - 1 - i];
		return s;
	}
	if (KIND(x) == K_VEC) {
		L v = mk_vec(VEC_N(x), NIL);
		size_t i, n = VEC_N(x);
		for (i = 0; i < n; i++)
			VEC_P(v)[i] = VEC_P(x)[n - 1 - i];
		return v;
	}
	if (KIND(x) == K_PVEC) {
		L v = mk_pvec(PVEC_N(x), PVEC_TYPE(x));
		size_t i, n = PVEC_N(x), w = pv_size(PVEC_TYPE(x));
		for (i = 0; i < n; i++)
			memcpy((char *)PVEC_P(v) + i * w, (char *)PVEC_P(x) + (n - 1 - i) * w, w);
		return v;
	}
	for (; CONSP(x); x = CDR(x))
		r = cons(CAR(x), r);
	return r;
}

DEF(p_reverse) { return btil_reverse(A0, form); }

L btil_nreverse(L x, L form)
{
	if (CONSP(x) || x == NIL)
		return nreverse(x);
	return btil_reverse(x, form);
}

DEF(p_nreverse) { return btil_nreverse(A0, form); }

L btil_length(L x, L form)
{
	if (STRP(x))
		return mk_int64((int64_t)STR_N(x));
	if (arrp(x))
		return mk_int64((int64_t)arr_n(x));
	{
		int n = list_length(x);
		if (n < 0)
			type_err(x, "a proper sequence", form);
		return mk_int64(n);
	}
}

DEF(p_length) { return btil_length(A0, form); }

L btil_nth(L idx, L list, L form) { return nth(small_int(idx, form), list); }

DEF(p_nth) { return btil_nth(A0, A1, form); }

DEF(p_nthcdr)
{
	int n = small_int(A0, form);
	L x = A1;
	while (n-- > 0)
		x = cdr(x);
	return x;
}

DEF(p_last)
{
	L x = A0;
	while (CONSP(x) && CONSP(CDR(x)))
		x = CDR(x);
	return x;
}

DEF(p_copy_list) { return copy_list(A0); }

DEF(p_copy_tree)
{
	L x = A0;
	if (!CONSP(x))
		return x;
	return cons(p_copy_tree(list1(CAR(x)), form), p_copy_tree(list1(CDR(x)), form));
}

/* ---- functions ------------------------------------------------------------ */

static L to_fn(L f, L form)
{
	if (SYMBOLP(f)) {
		if (!(SYM_FLAGS(f) & SF_FBOUND) || (SYM_FLAGS(f) & SF_MACRO))
			ctil_error(form, "undefined function %s", SYM_NAME(f));
		return SYM_FN(f);
	}
	if (KIND(f) != K_FN && KIND(f) != K_PRIM)
		type_err(f, "a function", form);
	return f;
}

DEF(p_funcall) { return apply_fn(to_fn(A0, form), CDR(args)); }

DEF(p_apply)
{
	L fn = to_fn(A0, form);
	return apply_fn(fn, p_liststar(CDR(args), form));
}

DEF(p_values) { return call_values(estk_copy(args)); }

DEF(p_values_list) { return call_values(A0); }

DEF(p_identity) { return A0; }

/* ---- natives: C versions of prelude functions, for the evaluator -----------------------------
 * The prelude defines MEMBER, ASSOC, GETF, ENDP, FIND-IF, SOME, EVERY, MAPCAR, STRING= and SEARCH in Lisp: that
 * is what the lowering
 * compiles and what ECL compares. Interpreted, each element of a list costs them a Lisp call or
 * two and their keyword arguments a parse, and they are most of the transpile time (MEMBER alone
 * makes a third of every allocation while the PPU plans are searched). (%NATIVE-EVAL 'NAME) after
 * a definition makes the evaluator run its C version here instead, while NAME still names that
 * definition. Each gives what the Lisp gives; a case it does not take itself (an unknown keyword,
 * an odd keyword list, a dotted list, a vector, :START, :END, :FROM-END) runs the Lisp definition,
 * which signals or computes as before; a list that ends in an atom signals through ENDP, as the
 * prelude's loops do. */

/* (key . value) pairs of the keyword arguments ARGS, each of NAMES or else not taken: 0 when
 * the list is odd or names another keyword; the first of a repeated keyword counts */
static int native_keys_syms(L args, const L *kws, L *vals, int n)
{
	int i;
	char seen[8] = {0};
	for (i = 0; i < n; i++)
		vals[i] = NIL;
	for (; CONSP(args); args = CDR(CDR(args))) {
		L k = CAR(args);
		if (!CONSP(CDR(args)))
			return 0;
		for (i = 0; i < n; i++)
			if (k == kws[i])
				break;
		if (i == n)
			return 0;
		if (!seen[i]) {
			seen[i] = 1;
			vals[i] = CAR(CDR(args));
		}
	}
	return args == NIL;
}

/* FN applied to (A) and to (A B), the argument list on the evaluator's stack as eval_args makes a call's:
 * the call returns before it goes back, and a function that keeps its arguments copies them */
static L call1(L fn, L a) { return apply_fn1(fn, a); }

static L call2(L fn, L a, L b) { return apply_fn2(fn, a, b); }

enum { NT_EQL = 0, NT_EQ = 1, NT_EQUAL = 2, NT_GENERAL = 3 };

static inline int native_eq_val(L a, L b)
{
	return a == b || (INTP(a) && INTP(b) && iv_eq(INT_IV(a), INT_IV(b))) ||
	       (KIND(a) == K_CHR && KIND(b) == K_CHR && CHR_CODE(a) == CHR_CODE(b));
}

static inline int native_test_kind(L test, L test_not)
{
	L tf;
	if (test_not != NIL)
		return NT_GENERAL;
	if (test == NIL)
		return NT_EQL;
	tf = test;
	if (SYMBOLP(tf) && (SYM_FLAGS(tf) & SF_FBOUND) && !(SYM_FLAGS(tf) & SF_MACRO))
		tf = SYM_FN(tf);
	if (KIND(tf) == K_PRIM) {
		if (PRIM_FN(tf) == p_eql)
			return NT_EQL;
		if (PRIM_FN(tf) == p_eq)
			return NT_EQ;
		if (PRIM_FN(tf) == p_equal)
			return NT_EQUAL;
	}
	return NT_GENERAL;
}

static inline int native_is_id_key(L key)
{
	L kf;
	if (key == NIL)
		return 1;
	kf = key;
	if (SYMBOLP(kf) && (SYM_FLAGS(kf) & SF_FBOUND) && !(SYM_FLAGS(kf) & SF_MACRO))
		kf = SYM_FN(kf);
	return KIND(kf) == K_PRIM && PRIM_FN(kf) == p_identity;
}

/* the test of TEST and TEST-NOT (the prelude's %TEST-FN) applied to A and B */
static int native_test(L test, L test_not, L a, L b)
{
	switch (native_test_kind(test, test_not)) {
	case NT_EQL:
		return eql(a, b);
	case NT_EQ:
		return native_eq_val(a, b);
	case NT_EQUAL:
		return equal(a, b);
	default:
		if (test_not != NIL)
			return call2(test_not, a, b) == NIL;
		return call2(test, a, b) != NIL;
	}
}

/* KEY (the prelude's %KEY-FN) applied to X */
static L native_key(L key, L x)
{
	if (native_is_id_key(key))
		return x;
	return call1(key, x);
}

/* X, the atom a list ended in: the error the prelude's ENDP gives for it */
static L native_not_list(L x)
{
	return apply_lisp(SYM_FN(S_ENDP_SYM), list1(x));
}

static L native_endp(L fn, L args, L form)
{
	L x = car(args);
	(void)form;
	if (!LISTP(x) || CDR(args) != NIL)
		return apply_lisp(fn, args);
	return BOOL(x == NIL);
}

static L native_member(L fn, L args, L form)
{
	L kws[3] = {S_KW_KEY, S_KW_TEST, S_KW_TEST_NOT};
	L kv[3], item, l;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)))
		return apply_lisp(fn, args);
	if (CDR(CDR(args)) == NIL) {
		item = CAR(args);
		for (l = CAR(CDR(args)); CONSP(l); l = CDR(l))
			if (eql(item, CAR(l)))
				return l;
		return l == NIL ? NIL : native_not_list(l);
	}
	if (!native_keys_syms(CDR(CDR(args)), kws, kv, 3))
		return apply_lisp(fn, args);
	item = CAR(args);
	{
		int tk = native_test_kind(kv[1], kv[2]);
		int no_key = native_is_id_key(kv[0]);
		if (no_key && tk != NT_GENERAL) {
			for (l = CAR(CDR(args)); CONSP(l); l = CDR(l)) {
				L el = CAR(l);
				if ((tk == NT_EQL && eql(item, el)) || (tk == NT_EQ && native_eq_val(item, el)) || (tk == NT_EQUAL && equal(item, el)))
					return l;
			}
			return l == NIL ? NIL : native_not_list(l);
		}
		for (l = CAR(CDR(args)); CONSP(l); l = CDR(l))
			if (native_test(kv[1], kv[2], item, native_key(kv[0], CAR(l))))
				return l;
	}
	return l == NIL ? NIL : native_not_list(l);
}

static L native_assoc(L fn, L args, L form)
{
	L kws[3] = {S_KW_KEY, S_KW_TEST, S_KW_TEST_NOT};
	L kv[3], item, l;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)))
		return apply_lisp(fn, args);
	if (CDR(CDR(args)) == NIL) {
		item = CAR(args);
		for (l = CAR(CDR(args)); CONSP(l); l = CDR(l)) {
			L p = CAR(l);
			if (p == NIL)
				continue;
			if (eql(item, (CONSP(p) ? CAR(p) : car(p))))
				return p;
		}
		return l == NIL ? NIL : native_not_list(l);
	}
	if (!native_keys_syms(CDR(CDR(args)), kws, kv, 3))
		return apply_lisp(fn, args);
	item = CAR(args);
	{
		int tk = native_test_kind(kv[1], kv[2]);
		int no_key = native_is_id_key(kv[0]);
		if (no_key && tk != NT_GENERAL) {
			for (l = CAR(CDR(args)); CONSP(l); l = CDR(l)) {
				L p = CAR(l);
				if (p == NIL)
					continue;
				{
					L el = CONSP(p) ? CAR(p) : car(p);
					if ((tk == NT_EQL && eql(item, el)) || (tk == NT_EQ && native_eq_val(item, el)) || (tk == NT_EQUAL && equal(item, el)))
						return p;
				}
			}
			return l == NIL ? NIL : native_not_list(l);
		}
		for (l = CAR(CDR(args)); CONSP(l); l = CDR(l)) {
			L p = CAR(l);
			if (p == NIL)
				continue;
			if (native_test(kv[1], kv[2], item, native_key(kv[0], car(p))))
				return p;
		}
	}
	return l == NIL ? NIL : native_not_list(l);
}

static L native_getf(L fn, L args, L form)
{
	L p, ind;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)) || (CDR(CDR(args)) != NIL && CDR(CDR(CDR(args))) != NIL))
		return apply_lisp(fn, args);
	ind = CAR(CDR(args));
	for (p = CAR(args); CONSP(p); p = CDR(CDR(p))) {
		if (CAR(p) == ind)
			return CONSP(CDR(p)) ? CAR(CDR(p)) : CDR(p) == NIL ? NIL : apply_lisp(fn, args);
		if (!LISTP(CDR(p)))
			return apply_lisp(fn, args);
	}
	return p == NIL ? car(CDR(CDR(args))) : apply_lisp(fn, args);
}

static L native_find_if(L fn, L args, L form)
{
	L kws[4] = {S_KW_KEY, S_KW_START, S_KW_END, S_KW_FROM_END};
	L kv[4], pred, l;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)) || !LISTP(CAR(CDR(args))) ||
	    !native_keys_syms(CDR(CDR(args)), kws, kv, 4) ||
	    (kv[1] != NIL && !(INTP(kv[1]) && (IMMP(kv[1]) ? kv[1] == ctil_imm_encode(0) : iv_sign(INT_IV(kv[1])) == 0))) ||
	    kv[2] != NIL || kv[3] != NIL)
		return apply_lisp(fn, args);
	pred = CAR(args);
	for (l = CAR(CDR(args)); CONSP(l); l = CDR(l))
		if (call1(pred, native_key(kv[0], CAR(l))) != NIL)
			return CAR(l);
	return l == NIL ? NIL : native_not_list(l);
}

/* a string's or a vector's length, and its element I (a string's as a character, as %SEQ-LIST gives it) */
static size_t native_seq_n(L x) { return STRP(x) ? STR_N(x) : arr_n(x); }
static L native_seq_ref(L x, size_t i) { return STRP(x) ? mk_chr((unsigned char)STR_P(x)[i]) : arr_ref(x, i); }

/* (some pred seq1 [seq2]), one or two sequences: PRED of each element in order */
static L native_some(L fn, L args, L form)
{
	L pred, l;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)))
		return apply_lisp(fn, args);
	pred = CAR(args);
	l = CAR(CDR(args));
	if (CDR(CDR(args)) != NIL) {
		L l2;
		if (!CONSP(CDR(CDR(args))) || CDR(CDR(CDR(args))) != NIL)
			return apply_lisp(fn, args);
		l2 = CAR(CDR(CDR(args)));
		if (LISTP(l) && LISTP(l2)) {
			for (; CONSP(l) && CONSP(l2); l = CDR(l), l2 = CDR(l2)) {
				L v = call2(pred, CAR(l), CAR(l2));
				if (v != NIL)
					return v;
			}
			if (l != NIL && !CONSP(l))
				return native_not_list(l);
			if (l2 != NIL && !CONSP(l2))
				return native_not_list(l2);
			return NIL;
		}
		return apply_lisp(fn, args);
	}
	if (STRP(l) || arrp(l)) {
		size_t i;
		for (i = 0; i < native_seq_n(l); i++) {
			L v = call1(pred, native_seq_ref(l, i));
			if (v != NIL)
				return v;
		}
		return NIL;
	}
	for (; CONSP(l); l = CDR(l)) {
		L v = call1(pred, CAR(l));
		if (v != NIL)
			return v;
	}
	return l == NIL ? NIL : native_not_list(l);
}

static L native_every(L fn, L args, L form)
{
	L pred, l;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)))
		return apply_lisp(fn, args);
	pred = CAR(args);
	l = CAR(CDR(args));
	if (CDR(CDR(args)) != NIL) {
		L l2;
		if (!CONSP(CDR(CDR(args))) || CDR(CDR(CDR(args))) != NIL)
			return apply_lisp(fn, args);
		l2 = CAR(CDR(CDR(args)));
		if (LISTP(l) && LISTP(l2)) {
			for (; CONSP(l) && CONSP(l2); l = CDR(l), l2 = CDR(l2))
				if (call2(pred, CAR(l), CAR(l2)) == NIL)
					return NIL;
			if (l != NIL && !CONSP(l))
				return native_not_list(l);
			if (l2 != NIL && !CONSP(l2))
				return native_not_list(l2);
			return T;
		}
		return apply_lisp(fn, args);
	}
	if (STRP(l) || arrp(l)) {
		size_t i;
		for (i = 0; i < native_seq_n(l); i++)
			if (call1(pred, native_seq_ref(l, i)) == NIL)
				return NIL;
		return T;
	}
	for (; CONSP(l); l = CDR(l))
		if (call1(pred, CAR(l)) == NIL)
			return NIL;
	return l == NIL ? T : native_not_list(l);
}

/* (mapcar fn list [list2]), one or two lists: FN of each element in order */
static L native_mapcar(L fn, L args, L form)
{
	L f, l, head = NIL, tail = NIL;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)))
		return apply_lisp(fn, args);
	f = CAR(args);
	l = CAR(CDR(args));
	if (CDR(CDR(args)) != NIL) {
		L l2;
		if (!CONSP(CDR(CDR(args))) || CDR(CDR(CDR(args))) != NIL)
			return apply_lisp(fn, args);
		l2 = CAR(CDR(CDR(args)));
		for (; CONSP(l) && CONSP(l2); l = CDR(l), l2 = CDR(l2)) {
			L c = cons(call2(f, CAR(l), CAR(l2)), NIL);
			if (tail == NIL)
				head = c;
			else
				CDR(tail) = c;
			tail = c;
		}
		if (l != NIL && !CONSP(l))
			return native_not_list(l);
		if (l2 != NIL && !CONSP(l2))
			return native_not_list(l2);
		return head;
	}
	for (; CONSP(l); l = CDR(l)) {
		L c = cons(call1(f, CAR(l)), NIL);
		if (tail == NIL)
			head = c;
		else
			CDR(tail) = c;
		tail = c;
	}
	return l == NIL ? head : native_not_list(l);
}

static L native_remove_if_gen(L fn, L args, int invert)
{
	L kws[1] = {S_KW_KEY};
	L kv[1], pred, l, head = NIL, tail = NIL;
	if (!CONSP(args) || !CONSP(CDR(args)) || !LISTP(CAR(CDR(args))))
		return apply_lisp(fn, args);
	if (CDR(CDR(args)) != NIL) {
		if (!native_keys_syms(CDR(CDR(args)), kws, kv, 1))
			return apply_lisp(fn, args);
	} else {
		kv[0] = NIL;
	}
	pred = CAR(args);
	for (l = CAR(CDR(args)); CONSP(l); l = CDR(l)) {
		L x = CAR(l);
		int hit = call1(pred, native_key(kv[0], x)) != NIL;
		if (invert ? hit : !hit) {
			L c = cons(x, NIL);
			if (tail == NIL)
				head = c;
			else
				CDR(tail) = c;
			tail = c;
		}
	}
	return l == NIL ? head : native_not_list(l);
}

static L native_remove_if(L fn, L args, L form)
{
	(void)form;
	return native_remove_if_gen(fn, args, 0);
}

static L native_remove_if_not(L fn, L args, L form)
{
	(void)form;
	return native_remove_if_gen(fn, args, 1);
}

static L native_position_if(L fn, L args, L form)
{
	L kws[4] = {S_KW_KEY, S_KW_START, S_KW_END, S_KW_FROM_END};
	L kv[4], pred, seq;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)))
		return apply_lisp(fn, args);
	if (CDR(CDR(args)) != NIL) {
		if (!native_keys_syms(CDR(CDR(args)), kws, kv, 4) ||
		    (kv[1] != NIL && !(INTP(kv[1]) && (IMMP(kv[1]) ? kv[1] == ctil_imm_encode(0) : iv_sign(INT_IV(kv[1])) == 0))) ||
		    kv[2] != NIL || kv[3] != NIL)
			return apply_lisp(fn, args);
	} else {
		kv[0] = NIL;
	}
	pred = CAR(args);
	seq = CAR(CDR(args));
	if (STRP(seq) || arrp(seq)) {
		size_t i, n = native_seq_n(seq);
		for (i = 0; i < n; i++)
			if (call1(pred, native_key(kv[0], native_seq_ref(seq, i))) != NIL)
				return mk_int64((int64_t)i);
		return NIL;
	}
	if (LISTP(seq)) {
		size_t i = 0;
		for (; CONSP(seq); seq = CDR(seq), i++)
			if (call1(pred, native_key(kv[0], CAR(seq))) != NIL)
				return mk_int64((int64_t)i);
		return seq == NIL ? NIL : native_not_list(seq);
	}
	return apply_lisp(fn, args);
}

static L native_position(L fn, L args, L form)
{
	L kws[3] = {S_KW_KEY, S_KW_TEST, S_KW_TEST_NOT};
	L kv[3], item, seq;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)))
		return apply_lisp(fn, args);
	if (CDR(CDR(args)) != NIL) {
		if (!native_keys_syms(CDR(CDR(args)), kws, kv, 3))
			return apply_lisp(fn, args);
	} else {
		kv[0] = kv[1] = kv[2] = NIL;
	}
	item = CAR(args);
	seq = CAR(CDR(args));
	if (STRP(seq) || arrp(seq)) {
		size_t i, n = native_seq_n(seq);
		for (i = 0; i < n; i++)
			if (native_test(kv[1], kv[2], item, native_key(kv[0], native_seq_ref(seq, i))))
				return mk_int64((int64_t)i);
		return NIL;
	}
	if (LISTP(seq)) {
		size_t i = 0;
		{
			int tk = native_test_kind(kv[1], kv[2]);
			int no_key = native_is_id_key(kv[0]);
			if (no_key && tk != NT_GENERAL) {
				for (; CONSP(seq); seq = CDR(seq), i++) {
					L el = CAR(seq);
					if ((tk == NT_EQL && eql(item, el)) || (tk == NT_EQ && native_eq_val(item, el)) || (tk == NT_EQUAL && equal(item, el)))
						return mk_int64((int64_t)i);
				}
				return seq == NIL ? NIL : native_not_list(seq);
			}
			for (; CONSP(seq); seq = CDR(seq), i++)
				if (native_test(kv[1], kv[2], item, native_key(kv[0], CAR(seq))))
					return mk_int64((int64_t)i);
		}
		return seq == NIL ? NIL : native_not_list(seq);
	}
	return apply_lisp(fn, args);
}

static L native_find(L fn, L args, L form)
{
	L kws[3] = {S_KW_KEY, S_KW_TEST, S_KW_TEST_NOT};
	L kv[3], item, seq;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)))
		return apply_lisp(fn, args);
	if (CDR(CDR(args)) != NIL) {
		if (!native_keys_syms(CDR(CDR(args)), kws, kv, 3))
			return apply_lisp(fn, args);
	} else {
		kv[0] = kv[1] = kv[2] = NIL;
	}
	item = CAR(args);
	seq = CAR(CDR(args));
	if (STRP(seq) || arrp(seq)) {
		size_t i, n = native_seq_n(seq);
		for (i = 0; i < n; i++) {
			L el = native_seq_ref(seq, i);
			if (native_test(kv[1], kv[2], item, native_key(kv[0], el)))
				return el;
		}
		return NIL;
	}
	if (LISTP(seq)) {
		{
			int tk = native_test_kind(kv[1], kv[2]);
			int no_key = native_is_id_key(kv[0]);
			if (no_key && tk != NT_GENERAL) {
				for (; CONSP(seq); seq = CDR(seq)) {
					L el = CAR(seq);
					if ((tk == NT_EQL && eql(item, el)) || (tk == NT_EQ && native_eq_val(item, el)) || (tk == NT_EQUAL && equal(item, el)))
						return el;
				}
				return seq == NIL ? NIL : native_not_list(seq);
			}
			for (; CONSP(seq); seq = CDR(seq)) {
				L el = CAR(seq);
				if (native_test(kv[1], kv[2], item, native_key(kv[0], el)))
					return el;
			}
		}
		return seq == NIL ? NIL : native_not_list(seq);
	}
	return apply_lisp(fn, args);
}

static L native_make_hash_table(L fn, L args, L form)
{
	if (args == NIL)
		return mk_hash(1);
	if (CONSP(args) && CONSP(CDR(args)) && CDR(CDR(args)) == NIL && CAR(args) == S_KW_TEST)
		return btil_make_hash_test(CAR(CDR(args)), form);
	return apply_lisp(fn, args);
}

/* (string= a b), no bounds, each a string or a symbol: %STRING='s compare; bounds, or another designator (whose
 * error the Lisp gives), run the Lisp definition */
static L native_string_eq(L fn, L args, L form)
{
	L a, b;
	if (!CONSP(args) || !CONSP(CDR(args)) || CDR(CDR(args)) != NIL)
		return apply_lisp(fn, args);
	a = CAR(args);
	b = CAR(CDR(args));
	if (!(STRP(a) || SYMBOLP(a)) || !(STRP(b) || SYMBOLP(b)))
		return apply_lisp(fn, args);
	return btil_string_eq(a, b, form);
}

/* (search needle haystack), two strings and no keyword: the index of NEEDLE's first place in HAYSTACK, or NIL, its
 * characters compared as EQL compares them (their codes); anything else runs the Lisp definition */
static L native_search(L fn, L args, L form)
{
	L a, b;
	size_t n, h, i;
	(void)form;
	if (!CONSP(args) || !CONSP(CDR(args)) || CDR(CDR(args)) != NIL)
		return apply_lisp(fn, args);
	a = CAR(args);
	b = CAR(CDR(args));
	if (!STRP(a) || !STRP(b))
		return apply_lisp(fn, args);
	n = STR_N(a);
	h = STR_N(b);
	for (i = 0; i + n <= h; i++)
		if (memcmp(STR_P(b) + i, STR_P(a), n) == 0)
			return mk_int64((int64_t)i);
	return NIL;
}

static struct native {
	const char *name;
	native_fn fn;
	int values; /* it sets its values itself (else it returns one) */
	L def;      /* the Lisp definition it stands for: a later definition of the name is run as written */
} natives[] = {{"ENDP", native_endp, 0, ABSENT},
	       {"MEMBER", native_member, 0, ABSENT},
	       {"ASSOC", native_assoc, 0, ABSENT},
	       {"GETF", native_getf, 0, ABSENT},
	       {"FIND-IF", native_find_if, 0, ABSENT},
	       {"SOME", native_some, 0, ABSENT},
	       {"EVERY", native_every, 0, ABSENT},
	       {"MAPCAR", native_mapcar, 0, ABSENT},
	       {"REMOVE-IF", native_remove_if, 0, ABSENT},
	       {"REMOVE-IF-NOT", native_remove_if_not, 0, ABSENT},
	       {"POSITION-IF", native_position_if, 0, ABSENT},
	       {"POSITION", native_position, 0, ABSENT},
	       {"FIND", native_find, 0, ABSENT},
	       {"MAKE-HASH-TABLE", native_make_hash_table, 0, ABSENT},
	       {"STRING=", native_string_eq, 0, ABSENT},
	       {"SEARCH", native_search, 0, ABSENT}};

int btil_natives_on = 1;

/* O(1) cache for native_of(fn): avoids linear scan of engine_native() + natives[] on every SF_NATIVE call */
#define NATIVE_HT_SZ 1024u
static struct {
	L key; /* ABSENT = empty */
	native_fn fn;
	int values;
} native_ht[NATIVE_HT_SZ];
static int native_ht_inited;

static void native_ht_clear(void)
{
	size_t i;
	for (i = 0; i < NATIVE_HT_SZ; i++)
		native_ht[i].key = ABSENT;
	native_ht_inited = 1;
}

native_fn native_of(L fn, int *values)
{
	size_t i, s;
	native_fn nf;
	if (!btil_natives_on)
		return NULL;
	if (!native_ht_inited)
		native_ht_clear();
	s = (size_t)(((uint32_t)fn * 2654435761u) >> 22) & (NATIVE_HT_SZ - 1u);
	if (native_ht[s].key == fn) {
		*values = native_ht[s].values;
		return native_ht[s].fn;
	}
	nf = engine_native(fn); /* an engine's entry run as its C (engine.c, sets engine's `found` slot) */
	if (nf) {
		*values = 0;
		return nf;
	}
	for (i = 0; i < sizeof natives / sizeof natives[0]; i++)
		if (natives[i].def == fn) {
			*values = natives[i].values;
			native_ht[s].key = fn;
			native_ht[s].fn = natives[i].fn;
			native_ht[s].values = natives[i].values;
			return natives[i].fn;
		}
	return NULL;
}

/* (%native-eval 'name): the evaluator runs NAME's native from now on, while NAME names the Lisp
 * definition it has now */
DEF(p_native_eval)
{
	L sym = A0;
	size_t i;
	if (!SYMBOLP(sym) || !(SYM_FLAGS(sym) & SF_FBOUND) || KIND(SYM_FN(sym)) != K_FN)
		ctil_error(form, "%%NATIVE-EVAL: %s is not a Lisp function", print_to_string(sym, 1));
	for (i = 0; i < sizeof natives / sizeof natives[0]; i++)
		if (!strcmp(natives[i].name, SYM_NAME(sym))) {
			if (natives[i].def == ABSENT)
				gc_root(&natives[i].def); /* kept, so that its address names no other function */
			natives[i].def = SYM_FN(sym);
			SYM_FLAGS(sym) |= SF_NATIVE;
			native_ht_clear();
			return sym;
		}
	ctil_error(form, "%%NATIVE-EVAL: no native for %s (builtin.c's natives[] names them)", SYM_NAME(sym));
	return NIL;
}

/* (%natives flag): whether the evaluator runs the natives (on at the start); -> whether it did. Tests run one
 * computation both ways and compare (tests/isel/egnative.lisp) */
DEF(p_natives)
{
	L was = BOOL(btil_natives_on);
	int want = A0 != NIL;
	if (btil_natives_on != want) {
		btil_natives_on = want;
		g_eval_epoch++;
	}
	return was;
}

/* (%apply-lisp 'name args...): NAME's Lisp definition on ARGS, past its native (tests/eval/native.lisp) */
DEF(p_apply_lisp)
{
	L sym = A0;
	if (!SYMBOLP(sym) || !(SYM_FLAGS(sym) & SF_FBOUND))
		ctil_error(form, "%%APPLY-LISP: %s is not a function", print_to_string(sym, 1));
	return apply_lisp(SYM_FN(sym), cdr(args));
}

DEF(p_symbol_function)
{
	return to_fn(A0, form);
}

DEF(p_fdefinition) { return to_fn(fn_name_sym(A0), form); }

DEF(p_set_fdefinition)
{
	/* (%set-fdefinition name fn) */
	L s = fn_name_sym(A0);
	ctil_form_def(s);
	if (SYM_FLAGS(s) & (SF_BUILTIN | SF_PRELUDE))
		g_eval_epoch++;
	SYM_FN(s) = A1;
	SYM_FLAGS(s) = (SYM_FLAGS(s) | SF_FBOUND) & ~(SF_MACRO | SF_BUILTIN | SF_PRELUDE);
	native_ht_clear();
	return A1;
}

DEF(p_special_operator_p)
{
	return BOOL(SYMBOLP(A0) && (SYM_FLAGS(A0) & SF_SPECOP));
}

DEF(p_fboundp)
{
	L s = fn_name_sym(A0);
	return BOOL(SYM_FLAGS(s) & SF_FBOUND);
}

DEF(p_macro_function)
{
	L s = A0;
	return (SYMBOLP(s) && (SYM_FLAGS(s) & SF_MACRO)) ? SYM_FN(s) : NIL;
}

DEF(p_macroexpand_1)
{
	int e;
	L r = macroexpand_1(A0, CONSP(cdr(args)) ? A1 : NIL, &e);
	return call_values(list2(r, BOOL(e)));
}

DEF(p_macroexpand)
{
	L x = A0;
	int e, any = 0;
	do {
		x = macroexpand_1(x, CONSP(cdr(args)) ? A1 : NIL, &e);
		any |= e;
	} while (e);
	return call_values(list2(x, BOOL(any)));
}

DEF(p_eval) { return eval_null_env(A0); }

/* ---- symbols ------------------------------------------------------------------ */

DEF(p_symbol_name)
{
	if (!SYMBOLP(A0))
		type_err(A0, "a symbol", form);
	{
		const char *n = str_arg(A0, form);
		return mk_str(n, strlen(n));
	}
}

DEF(p_symbol_value)
{
	if (!SYMBOLP(A0) || !(SYM_FLAGS(A0) & SF_BOUND))
		ctil_error(form, "unbound variable %s", print_to_string(A0, 1));
	return SYM_VALUE(A0);
}

DEF(p_set)
{
	if (!SYMBOLP(A0) || (SYM_FLAGS(A0) & SF_CONST))
		type_err(A0, "a settable symbol", form);
	ctil_form_def(A0);
	SYM_VALUE(A0) = A1;
	SYM_FLAGS(A0) |= SF_BOUND;
	return A1;
}

DEF(p_boundp) { return BOOL(SYMBOLP(A0) && (SYM_FLAGS(A0) & SF_BOUND)); }

DEF(p_makunbound)
{
	SYM_FLAGS(A0) &= ~SF_BOUND;
	return A0;
}

static L status_kw(int st)
{
	return st == 0 ? NIL : st == 1 ? S_KW_INTERNAL : st == 2 ? S_KW_EXTERNAL : S_KW_INHERITED;
}

DEF(p_intern)
{
	const char *s = STRP(A0) ? STR_P(A0) : str_arg(A0, form);
	pkg *p = CDR(args) != NIL ? pkg_designator(A1, form) : cur_pkg();
	int st;
	L sym = pkg_find_symbol(p, s, strlen(s), &st);
	if (sym != ABSENT)
		return call_values(list2(sym, status_kw(st)));
	return call_values(list2(pkg_intern(p, s, strlen(s)), NIL));
}

DEF(p_find_symbol)
{
	const char *s = STRP(A0) ? STR_P(A0) : str_arg(A0, form);
	pkg *p = CDR(args) != NIL ? pkg_designator(A1, form) : cur_pkg();
	int st;
	L sym;
	if (p == pkg_kw && s[0] != ':') {
		char buf[1024];
		snprintf(buf, sizeof buf, ":%s", s);
		sym = pkg_find_symbol(p, buf, strlen(buf), &st);
	} else
		sym = pkg_find_symbol(p, s, strlen(s), &st);
	return call_values(list2(sym != ABSENT ? sym : NIL, status_kw(st)));
}

DEF(p_find_package)
{
	pkg *p;
	if (KIND(A0) == K_PKG)
		return A0;
	p = pkg_find_in(form, STRP(A0) ? STR_P(A0) : str_arg(A0, form));
	return p ? p->obj : NIL;
}

DEF(p_package_name) { return mk_str(pkg_designator(A0, form)->name, strlen(pkg_designator(A0, form)->name)); }
DEF(p_packagep) { return BOOL(KIND(A0) == K_PKG); }
DEF(p_list_all_packages) { (void)args; return pkg_all(); }

DEF(p_symbol_package)
{
	if (!SYMBOLP(A0))
		type_err(A0, "a symbol", form);
	return SYM_HOME(A0) ? SYM_HOME(A0)->obj : NIL;
}

static L sym_list(L x) { return LISTP(x) ? x : list1(x); }

DEF(p_export)
{
	pkg *p = CDR(args) != NIL ? pkg_designator(A1, form) : cur_pkg();
	L l;
	for (l = sym_list(A0); CONSP(l); l = CDR(l))
		pkg_export(p, CAR(l));
	return T;
}

DEF(p_import)
{
	pkg *p = CDR(args) != NIL ? pkg_designator(A1, form) : cur_pkg();
	L l;
	for (l = sym_list(A0); CONSP(l); l = CDR(l))
		pkg_import(p, CAR(l));
	return T;
}

DEF(p_use_package)
{
	pkg *p = CDR(args) != NIL ? pkg_designator(A1, form) : cur_pkg();
	L l;
	for (l = sym_list(A0); CONSP(l); l = CDR(l))
		pkg_use(p, pkg_designator(CAR(l), form));
	return T;
}

DEF(p_cl_seal)
{
	static const char *const prelude_syms[] = {
	    "FIRST", "REST", "SECOND", "THIRD", "FOURTH",
	    "CAAR", "CADR", "CDAR", "CDDR", "CADDR", "CDDDR",
	    "ENDP", "MEMBER", "ASSOC", "GETF", "(SETF GETHASH)",
	    "(SETF CAR)", "(SETF CDR)", "(SETF SVREF)", "MAKE-HASH-TABLE"
	};
	size_t i;
	pkg_seal_cl(args);
	for (i = 0; i < sizeof prelude_syms / sizeof prelude_syms[0]; i++) {
		int st;
		L s = pkg_find_symbol(pkg_cl, prelude_syms[i], strlen(prelude_syms[i]), &st);
		if (s != ABSENT && (SYM_FLAGS(s) & SF_FBOUND) && !(SYM_FLAGS(s) & SF_MACRO))
			SYM_FLAGS(s) |= SF_PRELUDE;
	}
	return T;
}

DEF(p_package_use_list)
{
	pkg *p = pkg_designator(A0, form);
	L r = NIL;
	int i;
	for (i = p->nuse - 1; i >= 0; i--)
		r = cons(p->use[i]->obj, r);
	return r;
}

/* (%defpackage name nicknames uses exports shadows imports): imports is a
 * list of (package-designator symbol-name...) */
DEF(p_defpackage)
{
	const char *n = pkg_alias_resolve_form(form, STRP(A0) ? STR_P(A0) : str_arg(A0, form));
	pkg *p = pkg_find_raw(n);
	L l, rest = CDR(CDR(CDR(args)));
	L exports = car(rest), shadows = car(cdr(rest)), imports = car(cdr(cdr(rest)));
	if (!p)
		p = pkg_make(n);
	for (l = A1; CONSP(l); l = CDR(l)) {
		const char *nn = STRP(CAR(l)) ? STR_P(CAR(l)) : str_arg(CAR(l), form);
		p->nicknames = cons(mk_str(nn, strlen(nn)), p->nicknames != ABSENT ? p->nicknames : NIL);
	}
	if (p->nicknames == ABSENT)
		p->nicknames = NIL;
	for (l = shadows; CONSP(l); l = CDR(l)) {
		const char *sn = str_arg(CAR(l), form);
		int st;
		L s = pkg_find_symbol(p, sn, strlen(sn), &st);
		if (s == ABSENT || st == 3) {
			L ns = make_symbol(sn);
			SYM_FLAGS(ns) &= ~SF_UNINTERNED;
			SYM_HOME(ns) = p;
			pkg_import(p, ns);
		}
	}
	for (l = imports; CONSP(l); l = CDR(l)) {
		pkg *from = pkg_designator(car(CAR(l)), form);
		L sn;
		for (sn = cdr(CAR(l)); CONSP(sn); sn = CDR(sn)) {
			const char *nm = str_arg(CAR(sn), form);
			int st;
			L s = pkg_find_symbol(from, nm, strlen(nm), &st);
			if (s == ABSENT)
				ctil_error(form, "symbol %s not found in %s", nm, from->name);
			pkg_import(p, s);
		}
	}
	for (l = car(CDR(CDR(args))); CONSP(l); l = CDR(l))
		pkg_use(p, pkg_designator(CAR(l), form));
	for (l = exports; CONSP(l); l = CDR(l)) {
		const char *en = str_arg(CAR(l), form);
		pkg_export(p, pkg_intern(p, en, strlen(en)));
	}
	return p->obj;
}

DEF(p_make_symbol) { return make_symbol(str_arg(A0, form)); }

static unsigned gensym_counter = 1;

DEF(p_gensym)
{
	char buf[256];
	const char *prefix = "G";
	if (CONSP(args) && STRP(A0))
		prefix = STR_P(A0);
	snprintf(buf, sizeof buf, "%s%u", prefix, gensym_counter++);
	return make_symbol(buf);
}

DEF(p_get)
{
	L pl = SYM_PLIST(A0);
	for (; CONSP(pl) && CONSP(CDR(pl)); pl = CDR(CDR(pl)))
		if (CAR(pl) == A1)
			return CAR(CDR(pl));
	return CDR(cdr(args)) != NIL ? A2 : NIL;
}

DEF(p_put)
{
	/* (%put sym ind val) */
	L s = A0, pl;
	ctil_form_def(s);
	for (pl = SYM_PLIST(s); CONSP(pl) && CONSP(CDR(pl)); pl = CDR(CDR(pl)))
		if (CAR(pl) == A1) {
			CAR(CDR(pl)) = A2;
			return A2;
		}
	SYM_PLIST(s) = cons(A1, cons(A2, SYM_PLIST(s)));
	return A2;
}

DEF(p_symbol_plist) { return SYM_PLIST(A0); }

DEF(p_mark_special)
{
	mark_special(A0);
	return A0;
}

DEF(p_mark_constant)
{
	if (!(SYM_FLAGS(A0) & SF_CONST) && (SYM_FLAGS(A0) & SF_LEX_BOUND))
		g_eval_epoch++;
	SYM_FLAGS(A0) |= SF_CONST | SF_BOUND;
	return A0;
}

DEF(p_constantp)
{
	L x = A0;
	if (SYMBOLP(x))
		return BOOL(SYM_FLAGS(x) & SF_CONST);
	if (CONSP(x))
		return BOOL(CAR(x) == S_QUOTE);
	return T;
}

DEF(p_special_var_p) { return BOOL(SYMBOLP(A0) && (SYM_FLAGS(A0) & SF_SPECIAL)); }

/* ---- characters and strings -------------------------------------------- */

DEF(p_char_code)
{
	if (KIND(A0) != K_CHR)
		type_err(A0, "a character", form);
	return mk_int64(CHR_CODE(A0));
}

DEF(p_code_char) { return mk_chr(small_int(A0, form)); }

DEF(p_char_upcase) { return mk_chr(toupper(CHR_CODE(A0))); }
DEF(p_char_downcase) { return mk_chr(tolower(CHR_CODE(A0))); }
DEF(p_char_eq) { return BOOL(KIND(A0) == K_CHR && KIND(A1) == K_CHR && CHR_CODE(A0) == CHR_CODE(A1)); }
DEF(p_char_lt) { return BOOL(CHR_CODE(A0) < CHR_CODE(A1)); }
DEF(p_digit_char_p)
{
	int radix = CDR(args) != NIL ? small_int(A1, form) : 10;
	int c = toupper(CHR_CODE(A0)), d;
	d = isdigit(c) ? c - '0' : isalpha(c) ? c - 'A' + 10 : 99;
	return d < radix ? mk_int64(d) : NIL;
}
DEF(p_alpha_char_p) { return BOOL(isalpha(CHR_CODE(A0))); }
DEF(p_alphanumericp) { return BOOL(isalnum(CHR_CODE(A0))); }
DEF(p_upper_case_p) { return BOOL(isupper(CHR_CODE(A0))); }
DEF(p_lower_case_p) { return BOOL(islower(CHR_CODE(A0))); }

DEF(p_char)
{
	L s = A0;
	int i = small_int(A1, form);
	if (!STRP(s) || i < 0 || (size_t)i >= STR_N(s))
		ctil_error(form, "CHAR index out of range");
	return mk_chr((unsigned char)STR_P(s)[i]);
}

DEF(p_set_char)
{
	/* (%set-char string index char) */
	L s = A0;
	int i = small_int(A1, form);
	if (!STRP(s) || i < 0 || (size_t)i >= STR_N(s))
		ctil_error(form, "CHAR index out of range");
	STR_P(s)[i] = (char)CHR_CODE(A2);
	return A2;
}

DEF(p_string)
{
	const char *s;
	if (STRP(A0))
		return A0;
	if (KIND(A0) == K_CHR) {
		char c = (char)CHR_CODE(A0);
		return mk_str(&c, 1);
	}
	s = str_arg(A0, form);
	return mk_str(s, strlen(s));
}

static L str_case(L args, L form, int up)
{
	const char *s = str_arg(A0, form);
	L r = mk_str(s, strlen(s));
	size_t i;
	for (i = 0; i < STR_N(r); i++)
		STR_P(r)[i] = (char)(up ? toupper((unsigned char)STR_P(r)[i])
					  : tolower((unsigned char)STR_P(r)[i]));
	return r;
}

DEF(p_string_upcase) { return str_case(args, form, 1); }
DEF(p_string_downcase) { return str_case(args, form, 0); }

L btil_string_eq(L a, L b, L form)
{
	if (STRP(a) && STRP(b))
		return BOOL(STR_N(a) == STR_N(b) && !memcmp(STR_P(a), STR_P(b), STR_N(a)));
	{
		const char *sa = str_arg(a, form), *sb = str_arg(b, form);
		return BOOL(!strcmp(sa, sb));
	}
}

DEF(p_string_eq) { return btil_string_eq(A0, A1, form); }

DEF(p_string_equal)
{
	const char *a = str_arg(A0, form), *b = str_arg(A1, form);
	for (; *a && *b; a++, b++)
		if (toupper((unsigned char)*a) != toupper((unsigned char)*b))
			return NIL;
	return BOOL(!*a && !*b);
}

DEF(p_string_lt)
{
	const char *a = str_arg(A0, form), *b = str_arg(A1, form);
	return BOOL(strcmp(a, b) < 0);
}

DEF(p_make_string)
{
	/* (%make-string n initial-char) */
	int n = small_int(A0, form);
	char *buf = malloc((size_t)n + 1);
	L r;
	memset(buf, CDR(args) != NIL && A1 != NIL ? CHR_CODE(A1) : ' ', (size_t)n);
	r = mk_str(buf, (size_t)n);
	free(buf);
	return r;
}

DEF(p_parse_integer)
{
	/* (parse-integer string &key radix start end junk-allowed) as
	 * (%parse-integer string radix start end junk-allowed) */
	const char *s = str_arg(A0, form);
	int radix = A1 != NIL ? small_int(A1, form) : 10;
	size_t start = A2 != NIL ? (size_t)small_int(A2, form) : 0;
	size_t end = A3 != NIL ? (size_t)small_int(A3, form) : strlen(s);
	int junk = car(cdr(cdr(cdr(cdr(args))))) != NIL;
	size_t i = start;
	int neg = 0, any = 0, ovf = 0;
	iv v = iv_from_i64(0);
	while (i < end && isspace((unsigned char)s[i]))
		i++;
	if (i < end && (s[i] == '+' || s[i] == '-'))
		neg = s[i++] == '-';
	for (; i < end; i++) {
		int c = toupper((unsigned char)s[i]);
		int d = isdigit(c) ? c - '0' : isalpha(c) ? c - 'A' + 10 : 99;
		if (d >= radix)
			break;
		v = iv_add(iv_mul(v, iv_from_i64(radix), &ovf), iv_from_i64(d), &ovf);
		any = 1;
	}
	while (i < end && isspace((unsigned char)s[i]) && !junk)
		i++;
	if ((!any || i < end) && !junk)
		ctil_error(form, "PARSE-INTEGER: junk in string \"%s\"", s);
	if (neg)
		v = iv_neg(v, &ovf);
	return call_values(list2(any ? chk_ovf(v, ovf, form) : NIL, mk_int64((int64_t)i)));
}

DEF(p_prin1_to_string)
{
	char *s = print_lisp(A0, 1);
	return mk_str(s, strlen(s));
}

DEF(p_princ_to_string)
{
	char *s = print_lisp(A0, 0);
	return mk_str(s, strlen(s));
}

DEF(p_read_from_string)
{
	const char *s = str_arg(A0, form);
	size_t used;
	L x = read_from_string(s, strlen(s), &used);
	return call_values(list2(x, mk_int64((int64_t)used)));
}

/* ---- sequences ---------------------------------------------------------- */

DEF(p_subseq)
{
	L x = A0;
	int start = small_int(A1, form);
	if (STRP(x)) {
		int end = CDR(CDR(args)) != NIL && A2 != NIL ? small_int(A2, form) : (int)STR_N(x);
		if (start < 0 || end > (int)STR_N(x) || start > end)
			ctil_error(form, "SUBSEQ bounds");
		return mk_str(STR_P(x) + start, (size_t)(end - start));
	}
	if (KIND(x) == K_VEC) {
		int end = CDR(CDR(args)) != NIL && A2 != NIL ? small_int(A2, form) : (int)VEC_N(x);
		L v;
		int i;
		if (start < 0 || end > (int)VEC_N(x) || start > end)
			ctil_error(form, "SUBSEQ bounds");
		v = mk_vec((size_t)(end - start), NIL);
		for (i = start; i < end; i++)
			VEC_P(v)[i - start] = VEC_P(x)[i];
		return v;
	}
	if (KIND(x) == K_PVEC) {
		/* a packed vector of the same element type */
		int end = CDR(CDR(args)) != NIL && A2 != NIL ? small_int(A2, form) : (int)PVEC_N(x);
		size_t w = pv_size(PVEC_TYPE(x));
		L v;
		if (start < 0 || end > (int)PVEC_N(x) || start > end)
			ctil_error(form, "SUBSEQ bounds");
		v = mk_pvec((size_t)(end - start), PVEC_TYPE(x));
		memcpy(PVEC_P(v), (char *)PVEC_P(x) + (size_t)start * w, (size_t)(end - start) * w);
		return v;
	}
	{
		L head = NIL, tail = NIL;
		int i, end = CDR(CDR(args)) != NIL && A2 != NIL ? small_int(A2, form) : list_length(x);
		for (i = 0; i < start; i++)
			x = cdr(x);
		for (; i < end; i++, x = cdr(x)) {
			L c = cons(car(x), NIL);
			if (tail == NIL)
				head = c;
			else
				CDR(tail) = c;
			tail = c;
		}
		return head;
	}
}

DEF(p_elt)
{
	L x = A0;
	int i = small_int(A1, form);
	if (STRP(x))
		return p_char(args, form);
	if (arrp(x)) {
		if (i < 0 || (size_t)i >= arr_n(x))
			ctil_error(form, "index %d out of range", i);
		return arr_ref(x, i);
	}
	return nth(i, x);
}

DEF(p_vector)
{
	int n = list_length(args), i;
	L v = mk_vec((size_t)n, NIL);
	for (i = 0; i < n; i++, args = CDR(args))
		VEC_P(v)[i] = CAR(args);
	return v;
}

DEF(p_make_vector)
{
	/* (%make-vector n init) */
	return mk_vec((size_t)small_int(A0, form), A1);
}

L btil_svref(L v, L idx, L form)
{
	int i = small_int(idx, form);
	if (KIND(v) == K_VEC) {
		if (i < 0 || (size_t)i >= VEC_N(v))
			ctil_error(form, "index %d out of range for vector of length %zu", i, VEC_N(v));
		return VEC_P(v)[i];
	}
	if (KIND(v) == K_STR) {
		if (i < 0 || (size_t)i >= STR_N(v))
			ctil_error(form, "CHAR index out of range");
		return mk_chr((unsigned char)STR_P(v)[i]);
	}
	if (KIND(v) == K_PVEC)
		type_err(v, "a simple-vector (SVREF takes no array of a specialized element type: AREF does)", form);
	type_err(v, "a vector", form);
}

L btil_set_svref(L v, L idx, L val, L form)
{
	int i = small_int(idx, form);
	if (KIND(v) == K_VEC) {
		if (i < 0 || (size_t)i >= VEC_N(v))
			ctil_error(form, "index %d out of range", i);
		VEC_P(v)[i] = val;
		return val;
	}
	if (KIND(v) == K_STR) {
		if (i < 0 || (size_t)i >= STR_N(v))
			ctil_error(form, "CHAR index out of range");
		STR_P(v)[i] = (char)CHR_CODE(val);
		return val;
	}
	if (KIND(v) == K_PVEC)
		type_err(v, "a simple-vector (SVREF takes no array of a specialized element type: AREF does)", form);
	type_err(v, "a vector", form);
}

L btil_aref(L v, L idx, L form)
{
	int i = small_int(idx, form);
	if (KIND(v) == K_VEC) {
		if (i < 0 || (size_t)i >= VEC_N(v))
			ctil_error(form, "index %d out of range for vector of length %zu", i, VEC_N(v));
		return VEC_P(v)[i];
	}
	if (KIND(v) == K_PVEC) {
		if (i < 0 || (size_t)i >= PVEC_N(v))
			ctil_error(form, "index %d out of range for vector of length %zu", i, PVEC_N(v));
		return pv_ref(v, (size_t)i);
	}
	if (KIND(v) == K_STR) {
		if (i < 0 || (size_t)i >= STR_N(v))
			ctil_error(form, "CHAR index out of range");
		return mk_chr((unsigned char)STR_P(v)[i]);
	}
	type_err(v, "an array", form);
}

L btil_set_aref(L v, L idx, L val, L form)
{
	int i = small_int(idx, form);
	if (KIND(v) == K_VEC) {
		if (i < 0 || (size_t)i >= VEC_N(v))
			ctil_error(form, "index %d out of range for vector of length %zu", i, VEC_N(v));
		VEC_P(v)[i] = val;
		return val;
	}
	if (KIND(v) == K_PVEC) {
		if (i < 0 || (size_t)i >= PVEC_N(v))
			ctil_error(form, "index %d out of range for vector of length %zu", i, PVEC_N(v));
		arr_set(v, (size_t)i, val, form);
		return val;
	}
	if (KIND(v) == K_STR) {
		if (i < 0 || (size_t)i >= STR_N(v))
			ctil_error(form, "CHAR index out of range");
		STR_P(v)[i] = (char)CHR_CODE(val);
		return val;
	}
	type_err(v, "an array", form);
}

DEF(p_svref) { return btil_svref(A0, A1, form); }

DEF(p_set_svref) { return btil_set_svref(A0, A1, A2, form); }

/* (%aref v i): AREF and ROW-MAJOR-AREF of a vector of any element type: a string, a simple-vector, a packed
 * vector */
DEF(p_aref) { return btil_aref(A0, A1, form); }

/* (%set-aref v i x): (SETF AREF) and (SETF ELT); X must be of a packed vector's element type */
DEF(p_set_aref) { return btil_set_aref(A0, A1, A2, form); }

/* (%make-packed n type init-p init): a packed vector of N elements of TYPE ((unsigned-byte k) or (signed-byte
 * k), k from 1 to 64, single-float or double-float; lisp.h), each INIT when INIT-P. No INIT, or one whose bytes
 * are all zero, leaves the memory as calloc gave it */
DEF(p_make_packed)
{
	int n = small_int(A0, form), type = pv_parse_type(A1);
	L init = A2 != NIL ? A3 : ABSENT, v;
	size_t i, w;
	if (n < 0)
		ctil_error(form, "MAKE-ARRAY: %d elements", n);
	if (!type)
		ctil_error(form, "%%MAKE-PACKED: %s is no packed element type", print_to_string(A1, 1));
	if (init != ABSENT && !pv_fits(type, init))
		ctil_error(form, "MAKE-ARRAY: the initial element %s is not of the element type %s", print_to_string(init, 1),
			   print_to_string(pv_type_spec(type), 1));
	v = mk_pvec((size_t)n, type);
	if (init == ABSENT || !n)
		return v;
	pv_put(v, 0, init);
	if (pv_zero_at(v, 0))
		return v;
	for (w = pv_size(type), i = 1; i < (size_t)n; i++)
		memcpy((char *)PVEC_P(v) + i * w, PVEC_P(v), w);
	return v;
}

/* (%array-element-type v): T for a simple-vector, CHARACTER for a string, a packed vector's element type */
DEF(p_array_element_type)
{
	L v = A0;
	if (KIND(v) == K_PVEC)
		return pv_type_spec(PVEC_TYPE(v));
	if (STRP(v))
		return S_CHAR_SYM;
	if (KIND(v) != K_VEC)
		type_err(v, "an array", form);
	return T;
}

DEF(p_packedp) { return BOOL(KIND(A0) == K_PVEC); }

DEF(p_list_to_vector)
{
	return p_vector(A0, form);
}

DEF(p_vector_to_list)
{
	L v = A0, r = NIL;
	size_t i;
	if (STRP(v)) {
		for (i = STR_N(v); i-- > 0;)
			r = cons(mk_chr((unsigned char)STR_P(v)[i]), r);
		return r;
	}
	if (!arrp(v))
		return v;
	for (i = arr_n(v); i-- > 0;)
		r = cons(arr_ref(v, i), r);
	return r;
}

DEF(p_chars_to_string)
{
	L l = A0;
	int n = list_length(l), i;
	char *buf = malloc((size_t)n + 1);
	L r;
	for (i = 0; i < n; i++, l = CDR(l)) {
		if (KIND(CAR(l)) != K_CHR)
			type_err(CAR(l), "a character", form);
		buf[i] = (char)CHR_CODE(CAR(l));
	}
	r = mk_str(buf, (size_t)n);
	free(buf);
	return r;
}

DEF(p_string_concat)
{
	size_t n = 0;
	L a;
	char *buf, *p;
	L r;
	for (a = args; CONSP(a); a = CDR(a))
		n += strlen(str_arg(CAR(a), form));
	buf = malloc(n + 1);
	p = buf;
	for (a = args; CONSP(a); a = CDR(a)) {
		const char *s = str_arg(CAR(a), form);
		size_t l = strlen(s);
		memcpy(p, s, l);
		p += l;
	}
	r = mk_str(buf, n);
	free(buf);
	return r;
}

static int sort_cmp_le(L pred, L key, L a, L b)
{
	if (key != NIL) {
		a = call1(to_fn(key, ABSENT), a);
		b = call1(to_fn(key, ABSENT), b);
	}
	return call2(to_fn(pred, ABSENT), a, b) != NIL;
}

static L merge_sort(L l, L pred, L key)
{
	int n = list_length(l), i;
	L a, b, head = NIL, tail = NIL, p;
	if (n < 2)
		return l;
	p = l;
	for (i = 1; i < n / 2; i++)
		p = CDR(p);
	b = CDR(p);
	CDR(p) = NIL;
	a = merge_sort(l, pred, key);
	b = merge_sort(b, pred, key);
	while (CONSP(a) && CONSP(b)) {
		L take;
		if (sort_cmp_le(pred, key, CAR(b), CAR(a))) {
			take = b;
			b = CDR(b);
		} else {
			take = a;
			a = CDR(a);
		}
		if (tail == NIL)
			head = take;
		else
			CDR(tail) = take;
		tail = take;
	}
	if (tail == NIL)
		return CONSP(a) ? a : b;
	CDR(tail) = CONSP(a) ? a : b;
	return head;
}

DEF(p_sort)
{
	/* (%sort list pred key) - stable */
	return merge_sort(copy_list(A0), A1, A2);
}

/* ---- hash tables -------------------------------------------------------- */

/* An EQUAL key's hash reads at most HASH_CONS_BUDGET of its conses' elements, the first ones a walk in order
 * meets: a key with fewer hashes as it did when the walk had no bound. A larger key, a DAG most of all (isel's
 * forms, where a LET's value is one object at each of its reads), was hashed as the tree it unfolds to: its
 * size can be exponential in the sharing, as EQUAL's walk was before its EQ test. Keys that differ only past
 * the budget share a hash and EQUAL tells them apart */
#define HASH_CONS_BUDGET 256

static uint64_t hash_obj_in(L x, int test, int *budget);

/* A hash's slot: all of its bits mixed into the low ones the mask keeps (MurmurHash3's 64-bit finalizer, fmix64).
 * The hashes below multiply by an odd constant, whose low bits depend only on the key's low bits: keys that share
 * K trailing zero bits (addresses, pages, a stride of 4 or 4096) all took slots that are multiples of 2^K, and a
 * float's bits (1.0, 2.0, ...) mostly have the low ones clear, so their probes ran in one cluster, a table of N
 * such keys N^2 probes. Each step is a bijection on 64 bits (a shift right by 33 xored in is its own inverse; an
 * odd multiplier has one, ucas: 0xff51afd7ed558ccd * 0x4f74430c22a54005 and 0xc4ceb9fe1a85ec53 *
 * 0x9cb4b2f8129337db are 1 mod 2^64), so two hashes that differ still differ before the mask */
static size_t hash_spread(uint64_t h)
{
	h ^= h >> 33;
	h *= 0xff51afd7ed558ccdull;
	h ^= h >> 33;
	h *= 0xc4ceb9fe1a85ec53ull;
	h ^= h >> 33;
	return (size_t)h;
}

static uint64_t hash_obj(L x, int test)
{
	int budget = HASH_CONS_BUDGET;
	return hash_obj_in(x, test, &budget);
}

static uint64_t hash_obj_in(L x, int test, int *budget)
{
	switch (KIND(x)) {
	case K_INT: {
		iv v;
		if (IMMP(x)) /* the hash below, read off the word: an immediate's iv words past the first are 0 */
			return (uint64_t)ctil_imm_decode(x) * 0x9E3779B97F4A7C15ull;
		v = INT_IV(x);
		return v.w[0] * 0x9E3779B97F4A7C15ull ^ v.w[1] ^ v.w[3];
	}
	case K_CHR:
		return (uint64_t)CHR_CODE(x) * 31u;
	case K_FLT: {
		/* -0.0 hashes as 0.0: EQL holds them the same (eql, ==), and a key read back as the other was not found */
		uint64_t u = 0;
		if (FLT_V(x) != 0.0)
			memcpy(&u, &FLT_V(x), 8);
		return u * 0x9E3779B97F4A7C15ull;
	}
	case K_STR:
		if (test >= 2) {
			uint64_t h = 5381;
			size_t i;
			for (i = 0; i < STR_N(x); i++)
				h = h * 33 + (unsigned char)(test == 3 ? toupper((unsigned char)STR_P(x)[i])
								       : STR_P(x)[i]);
			return h;
		}
		break;
	case K_CONS:
		if (test >= 2) {
			uint64_t h = 17;
			int k = 0;
			for (; CONSP(x) && k < 8 && *budget > 0; x = CDR(x), k++) {
				int sub = (*budget > 1 && CDR(x) != NIL) ? (*budget + 1) / 2 : *budget;
				int left = sub - 1;
				h = h * 31 + hash_obj_in(CAR(x), test, &left);
				*budget -= (sub - left);
			}
			if (x != NIL && !CONSP(x) && *budget > 0) {
				--*budget;
				h = h * 31 + hash_obj_in(x, test, budget);
			}
			return h;
		}
		break;
	default:
		break;
	}
	return (uint64_t)x * 2654435761u; /* a handle's low bits are an index: spread them */
}

static int hash_test(L a, L b, int test)
{
	return test == 0 ? (a == b || eql(a, b)) : test == 1 ? eql(a, b) : test == 2 ? equal(a, b) : equalp(a, b);
}

L mk_hash(int test)
{
	L h = obj_new(K_HASH);
	HASH_TEST(h) = test;
	HASH_CAP(h) = 16;
	HASH_KEYS(h) = absent_slots(16);
	HASH_VALS(h) = calloc(16, sizeof(L));
	return h;
}

static L TOMB;

static size_t hash_slot(L h, L key, int *found)
{
	int test = HASH_TEST(h);
	size_t mask = HASH_CAP(h) - 1, tomb = (size_t)-1;
	L *keys = HASH_KEYS(h);
	if (test <= 1) {
		int knd = KIND(key);
		if (IMMP(key) || (knd != K_INT && knd != K_FLT && knd != K_CHR)) {
			size_t i = hash_spread(IMMP(key) ? (uint64_t)ctil_imm_decode(key) : (uint64_t)key) & mask;
			for (;;) {
				L k = keys[i];
				if (k == key) {
					*found = 1;
					return i;
				}
				if (k == ABSENT) {
					*found = 0;
					return tomb != (size_t)-1 ? tomb : i;
				}
				if (k == TOMB && tomb == (size_t)-1)
					tomb = i;
				i = (i + 1) & mask;
			}
		}
	}
	{
		size_t i = hash_spread(hash_obj(key, test)) & mask;
		for (;;) {
			L k = keys[i];
			if (k == ABSENT) {
				*found = 0;
				return tomb != (size_t)-1 ? tomb : i;
			}
			if (k == TOMB) {
				if (tomb == (size_t)-1)
					tomb = i;
			} else if (k == key || hash_test(k, key, test)) {
				*found = 1;
				return i;
			}
			i = (i + 1) & mask;
		}
	}
}

L hash_get(L h, L key, int *found)
{
	size_t i = hash_slot(h, key, found);
	return *found ? HASH_VALS(h)[i] : NIL;
}

void hash_put(L h, L key, L val)
{
	int found;
	size_t i;
	/* removed slots count as used: a table full of them would never end a
	   probe for a missing key. Rehash, doubling only when the live keys
	   need it */
	if ((HASH_COUNT(h) + HASH_TOMBS(h) + 1) * 2 > HASH_CAP(h)) {
		L *ok = HASH_KEYS(h), *ov = HASH_VALS(h);
		size_t oc = HASH_CAP(h), j, mask;
		int test = HASH_TEST(h);
		L *nk, *nv;
		if ((HASH_COUNT(h) + 1) * 4 > HASH_CAP(h))
			HASH_CAP(h) *= 2;
		nk = absent_slots(HASH_CAP(h));
		nv = calloc(HASH_CAP(h), sizeof(L));
		HASH_KEYS(h) = nk;
		HASH_VALS(h) = nv;
		HASH_COUNT(h) = 0;
		HASH_TOMBS(h) = 0;
		mask = HASH_CAP(h) - 1;
		for (j = 0; j < oc; j++) {
			L k = ok[j];
			if (k != ABSENT && k != TOMB) {
				size_t s;
				if (test <= 1 && (IMMP(k) || (KIND(k) != K_INT && KIND(k) != K_FLT && KIND(k) != K_CHR)))
					s = hash_spread(IMMP(k) ? (uint64_t)ctil_imm_decode(k) : (uint64_t)k) & mask;
				else
					s = hash_spread(hash_obj(k, test)) & mask;
				while (nk[s] != ABSENT)
					s = (s + 1) & mask;
				nk[s] = k;
				nv[s] = ov[j];
				HASH_COUNT(h)++;
			}
		}
		free(ok);
		free(ov);
	}
	i = hash_slot(h, key, &found);
	if (!found) {
		HASH_COUNT(h)++;
		if (HASH_KEYS(h)[i] == TOMB)
			HASH_TOMBS(h)--;
	}
	HASH_KEYS(h)[i] = key;
	HASH_VALS(h)[i] = val;
}

int hash_rem(L h, L key)
{
	int found;
	size_t i = hash_slot(h, key, &found);
	if (found) {
		HASH_KEYS(h)[i] = TOMB;
		HASH_COUNT(h)--;
		HASH_TOMBS(h)++;
	}
	return found;
}

L btil_make_hash_test(L t, L form)
{
	int test = 1;
	(void)form;
	if (SYMBOLP(t)) {
		nview nv = SYM_NV(t);
		test = NV_EQ(nv, NV(EQ)) ? 0 : NV_EQ(nv, NV(EQUAL)) ? 2 : NV_EQ(nv, NV(EQUALP)) ? 3 : 1;
	} else if (KIND(t) == K_PRIM) {
		if (PRIM_FN(t) == p_eq) test = 0;
		else if (PRIM_FN(t) == p_equal) test = 2;
		else if (PRIM_FN(t) == p_equalp) test = 3;
	}
	return mk_hash(test);
}

DEF(p_make_hash_table)
{
	/* (%make-hash-table test-symbol) */
	L t = A0;
	nview nv = SYMBOLP(t) ? SYM_NV(t) : NV(EQL);
	int test = NV_EQ(nv, NV(EQ)) ? 0 : NV_EQ(nv, NV(EQUAL)) ? 2 : NV_EQ(nv, NV(EQUALP)) ? 3 : 1;
	return mk_hash(test);
}

L btil_gethash(L key, L h, L def, L form)
{
	int found;
	L v;
	if (KIND(h) != K_HASH)
		type_err(h, "a hash table", form);
	v = hash_get(h, key, &found);
	if (!found)
		v = def;
	return call_values(list2(v, BOOL(found)));
}

L btil_gethash_one(L key, L h, L def, L form)
{
	int found;
	L v;
	if (KIND(h) != K_HASH)
		type_err(h, "a hash table", form);
	v = hash_get(h, key, &found);
	return found ? v : def;
}

L btil_puthash(L key, L h, L val, L form)
{
	if (KIND(h) != K_HASH)
		type_err(h, "a hash table", form);
	hash_put(h, key, val);
	return val;
}

DEF(p_gethash) { return btil_gethash(A0, A1, CDR(CDR(args)) != NIL ? A2 : NIL, form); }

DEF(p_puthash) { return btil_puthash(A0, A1, A2, form); }

DEF(p_remhash) { return BOOL(hash_rem(A1, A0)); }

DEF(p_clrhash)
{
	size_t i;
	for (i = 0; i < HASH_CAP(A0); i++)
		HASH_KEYS(A0)[i] = ABSENT;
	HASH_COUNT(A0) = 0;
	HASH_TOMBS(A0) = 0;
	return A0;
}

DEF(p_hash_table_count) { return mk_int64((int64_t)HASH_COUNT(A0)); }

DEF(p_hash_pairs)
{
	/* (%hash-pairs table) -> ((k . v) ...) in insertion-independent slot order */
	L h = A0, r = NIL;
	size_t i;
	for (i = HASH_CAP(h); i-- > 0;)
		if (HASH_KEYS(h)[i] != ABSENT && HASH_KEYS(h)[i] != TOMB)
			r = cons(cons(HASH_KEYS(h)[i], HASH_VALS(h)[i]), r);
	return r;
}

/* ---- structs ------------------------------------------------------------- */

DEF(p_make_struct)
{
	/* (%make-struct type slot-values...) */
	int n = list_length(CDR(args)), i;
	L o = obj_new(K_STRUCT);
	L a = CDR(args);
	STRUCT_TYPE(o) = A0;
	STRUCT_N(o) = (size_t)n;
	STRUCT_SLOTS(o) = malloc((size_t)(n ? n : 1) * sizeof(L));
	for (i = 0; i < n; i++, a = CDR(a))
		STRUCT_SLOTS(o)[i] = CAR(a);
	return o;
}

static L struct_check(L o, L type, L form)
{
	if (KIND(o) != K_STRUCT)
		type_err(o, "a structure", form);
	if (type != NIL && STRUCT_TYPE(o) != type) {
		/* include: a struct is of its type or any type it includes */
		L t = STRUCT_TYPE(o);
		L incl = S_PCT_STRUCT_INCLUDE;
		while (t != NIL && t != type) {
			L pl = SYM_PLIST(t);
			L next = NIL;
			for (; CONSP(pl) && CONSP(CDR(pl)); pl = CDR(CDR(pl)))
				if (CAR(pl) == incl)
					next = CAR(CDR(pl));
			t = next;
		}
		if (t == NIL)
			ctil_error(form, "%s is not a %s", print_to_string(o, 1), SYM_NAME(type));
	}
	return o;
}

L btil_struct_ref(L o, L type, L idx, L form)
{
	o = struct_check(o, type, form);
	return STRUCT_SLOTS(o)[small_int(idx, form)];
}

L btil_struct_set(L o, L type, L idx, L val, L form)
{
	o = struct_check(o, type, form);
	STRUCT_SLOTS(o)[small_int(idx, form)] = val;
	return val;
}

L btil_struct_typep(L o, L type)
{
	L t;
	if (KIND(o) != K_STRUCT)
		return NIL;
	if (STRUCT_TYPE(o) == type)
		return T;
	for (t = STRUCT_TYPE(o); t != NIL;) {
		L pl = SYM_PLIST(t), next = NIL;
		if (t == type)
			return T;
		for (; CONSP(pl) && CONSP(CDR(pl)); pl = CDR(CDR(pl)))
			if (CAR(pl) == S_PCT_STRUCT_INCLUDE)
				next = CAR(CDR(pl));
		t = next;
	}
	return NIL;
}

DEF(p_struct_ref) { return btil_struct_ref(A0, A1, A2, form); }

DEF(p_struct_set) { return btil_struct_set(A0, A1, A2, A3, form); }

/* (%slot-offset 'type 'slot) / (%entry-address 'name): host facts only the
 * lowered C knows (a slot's byte offset, an entry's address); the evaluator,
 * which runs no host code, answers 0, as the ECL reference does */
DEF(p_host_fact)
{
	(void)args;
	(void)form;
	return ctil_imm_encode(0);
}

DEF(p_struct_typep) { return btil_struct_typep(A0, A1); }

DEF(p_struct_type) { return KIND(A0) == K_STRUCT ? STRUCT_TYPE(A0) : NIL; }

DEF(p_copy_struct)
{
	L o = struct_check(A0, NIL, form), c = obj_clone(o);
	STRUCT_SLOTS(c) = malloc(STRUCT_N(o) * sizeof(L) + 1);
	memcpy(STRUCT_SLOTS(c), STRUCT_SLOTS(o), STRUCT_N(o) * sizeof(L));
	return c;
}

/* ---- streams and output -------------------------------------------------- */

static L stdout_stream = ABSENT;

L mk_string_stream(int input, const char *s, size_t n)
{
	/* S copied before the stream is made, as mk_str does: making it may collect S's string */
	char *buf = NULL;
	L o;
	if (s) {
		buf = malloc(n + 1);
		if (!buf) {
			fprintf(stderr, "ctil: out of memory for a string stream of %zu characters\n", n);
			exit(2);
		}
		memcpy(buf, s, n);
	}
	o = obj_new(K_STREAM);
	STREAM_INPUT(o) = input;
	if (s) {
		STREAM_BUF(o) = buf;
		STREAM_N(o) = n;
		STREAM_CAP(o) = n + 1;
	}
	return o;
}

L std_output(void)
{
	if (stdout_stream == ABSENT) {
		stdout_stream = mk_string_stream(0, NULL, 0);
		STREAM_F(stdout_stream) = stdout;
	}
	return stdout_stream;
}

void stream_write(L s, const char *p, size_t n)
{
	if (STREAM_F(s)) {
		fwrite(p, 1, n, STREAM_F(s));
		return;
	}
	if (STREAM_N(s) + n + 1 > STREAM_CAP(s)) {
		STREAM_CAP(s) = (STREAM_N(s) + n + 1) * 2;
		STREAM_BUF(s) = realloc(STREAM_BUF(s), STREAM_CAP(s));
	}
	memcpy(STREAM_BUF(s) + STREAM_N(s), p, n);
	STREAM_N(s) += n;
}

L stream_string(L s) { return mk_str(STREAM_BUF(s) ? STREAM_BUF(s) : "", STREAM_N(s)); }

static int stream_col(L s)
{
	size_t i;
	if (STREAM_F(s))
		return 0;
	for (i = STREAM_N(s); i > 0; i--)
		if (STREAM_BUF(s)[i - 1] == '\n')
			return (int)(STREAM_N(s) - i);
	return (int)STREAM_N(s);
}

static int stdout_col;

static L out_stream(L x, L form)
{
	if (x == NIL || x == T) {
		L s = S_STAR_STDOUT;
		if (SYM_FLAGS(s) & SF_BOUND)
			return SYM_VALUE(s);
		return std_output();
	}
	if (KIND(x) != K_STREAM)
		type_err(x, "a stream", form);
	return x;
}

static void out_str(L s, const char *p, size_t n)
{
	stream_write(s, p, n);
	if (STREAM_F(s) && n) {
		const char *nl = NULL;
		size_t i;
		for (i = 0; i < n; i++)
			if (p[i] == '\n')
				nl = p + i;
		stdout_col = nl ? (int)(n - (size_t)(nl - p) - 1) : stdout_col + (int)n;
	}
}

static int col_of(L s) { return STREAM_F(s) ? stdout_col : stream_col(s); }

DEF(p_make_string_output_stream) { return mk_string_stream(0, NULL, 0); }
DEF(p_get_output_stream_string)
{
	L r = stream_string(A0);
	STREAM_N(A0) = 0;
	return r;
}

DEF(p_write_string)
{
	L s = out_stream(CDR(args) != NIL ? A1 : NIL, form);
	const char *p = str_arg(A0, form);
	out_str(s, p, strlen(p));
	return A0;
}

DEF(p_write_char)
{
	L s = out_stream(CDR(args) != NIL ? A1 : NIL, form);
	char c = (char)CHR_CODE(A0);
	out_str(s, &c, 1);
	return A0;
}

DEF(p_terpri)
{
	L s = out_stream(CONSP(args) ? A0 : NIL, form);
	out_str(s, "\n", 1);
	return NIL;
}

DEF(p_fresh_line)
{
	L s = out_stream(CONSP(args) ? A0 : NIL, form);
	if (col_of(s) != 0) {
		out_str(s, "\n", 1);
		return T;
	}
	return NIL;
}

DEF(p_prin1)
{
	L s = out_stream(CDR(args) != NIL ? A1 : NIL, form);
	char *p = print_lisp(A0, 1);
	out_str(s, p, strlen(p));
	return A0;
}

DEF(p_princ)
{
	L s = out_stream(CDR(args) != NIL ? A1 : NIL, form);
	char *p = print_lisp(A0, 0);
	out_str(s, p, strlen(p));
	return A0;
}

DEF(p_print)
{
	L s = out_stream(CDR(args) != NIL ? A1 : NIL, form);
	char *p = print_lisp(A0, 1);
	out_str(s, "\n", 1);
	out_str(s, p, strlen(p));
	out_str(s, " ", 1);
	return A0;
}

DEF(p_finish_output)
{
	fflush(stdout);
	return NIL;
}

/* the elapsed real time in microseconds (INTERNAL-TIME-UNITS-PER-SECOND is
 * 1000000), for timing build-time work; transpile time only */
DEF(p_get_internal_real_time)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return mk_int(iv_from_u64((uint64_t)ts.tv_sec * 1000000u + (uint64_t)ts.tv_nsec / 1000u));
}

/* ---- ctil --time (lisp.h): the steps' times, kept in one array and sorted once at the end ---- */
int ctil_time_on;

uint64_t ctil_now_us(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000u + (uint64_t)ts.tv_nsec / 1000u;
}

#define CTIL_TIME_MAX 4096
static struct ctil_time {
	const char *step;
	char what[96];
	uint64_t us;
} ctil_times[CTIL_TIME_MAX];
static int ctil_ntimes;
static uint64_t ctil_time_lost; /* the time of the steps past CTIL_TIME_MAX: counted, not named */

void ctil_time_note(const char *step, const char *what, uint64_t us)
{
	size_t n = strlen(what);
	struct ctil_time *t;
	if (ctil_ntimes == CTIL_TIME_MAX) {
		ctil_time_lost += us;
		return;
	}
	t = &ctil_times[ctil_ntimes++];
	t->step = step;
	/* the end of a long path: its file name stays */
	strcpy(t->what, n < sizeof t->what ? what : what + n - (sizeof t->what - 1));
	t->us = us;
}

static int ctil_time_cmp(const void *a, const void *b)
{
	uint64_t x = ((const struct ctil_time *)a)->us, y = ((const struct ctil_time *)b)->us;
	return x < y ? 1 : x > y ? -1 : 0;
}

void ctil_time_report(void)
{
	uint64_t sum = ctil_time_lost;
	int k;
	if (!ctil_time_on)
		return;
	for (k = 0; k < ctil_ntimes; k++)
		sum += ctil_times[k].us;
	qsort(ctil_times, (size_t)ctil_ntimes, sizeof ctil_times[0], ctil_time_cmp);
	fprintf(stderr, "ctil-time: %d steps, %.3f s in all\n", ctil_ntimes, (double)sum / 1e6);
	for (k = 0; k < ctil_ntimes && k < 40; k++)
		fprintf(stderr, "ctil-time: %9.3f s %5.1f%% %-6s %s\n", (double)ctil_times[k].us / 1e6,
			sum ? 100.0 * (double)ctil_times[k].us / (double)sum : 0.0, ctil_times[k].step, ctil_times[k].what);
	if (ctil_time_lost)
		fprintf(stderr, "ctil-time: %9.3f s in steps past the %d kept\n", (double)ctil_time_lost / 1e6, CTIL_TIME_MAX);
}

/* binary/text files: (%open path output-p binary-p &optional missing-ok);
 * with missing-ok a missing input file gives NIL */
DEF(p_open)
{
	const char *path = str_arg(A0, form);
	FILE *f = fopen(path, A1 != NIL ? "wb" : "rb");
	L o;
	if (A1 == NIL)
		ctil_note_file(path); /* an input of %INPUT-DIGEST (digest.c) */
	else
		runcache_wrote(path); /* a run that writes files is not kept (runcache.c) */
	if (!f && A1 == NIL && car(cdr(cdr(cdr(args)))) != NIL)
		return NIL;
	if (!f)
		ctil_error(form, "cannot open %s", path);
	o = mk_string_stream(A1 == NIL, NULL, 0);
	STREAM_F(o) = f;
	return o;
}

DEF(p_probe_file)
{
	const char *path = str_arg(A0, form);
	FILE *f = fopen(path, "rb");
	ctil_note_probe(path, f != NULL);
	if (!f)
		return NIL;
	fclose(f);
	return A0;
}

DEF(p_close)
{
	if (A0 == NIL)
		return NIL;
	if (KIND(A0) == K_STREAM && STREAM_F(A0) && STREAM_F(A0) != stdout) {
		fclose(STREAM_F(A0));
		STREAM_F(A0) = NULL;
	}
	return T;
}

DEF(p_write_byte)
{
	L s = A1;
	unsigned char b = (unsigned char)iv_lo(int_arg(A0, form));
	if (KIND(s) != K_STREAM || !STREAM_F(s))
		type_err(s, "an open file stream", form);
	fputc(b, STREAM_F(s));
	return A0;
}

DEF(p_read_byte)
{
	L s = A0;
	int c;
	if (KIND(s) != K_STREAM || !STREAM_F(s))
		type_err(s, "an open file stream", form);
	c = fgetc(STREAM_F(s));
	if (c == EOF)
		return CDR(args) != NIL ? A1 : NIL;
	return mk_int64(c);
}

DEF(p_read_line)
{
	L s = A0;
	char buf[8192];
	if (KIND(s) != K_STREAM || !STREAM_F(s))
		type_err(s, "an open file stream", form);
	if (!fgets(buf, sizeof buf, STREAM_F(s)))
		return call_values(list2(NIL, T));
	{
		size_t n = strlen(buf);
		int nl = n && buf[n - 1] == '\n';
		if (nl)
			buf[--n] = 0;
		return call_values(list2(mk_str(buf, n), BOOL(!nl)));
	}
}

static FILE *file_of(L s, L form)
{
	if (KIND(s) != K_STREAM || !STREAM_F(s))
		type_err(s, "an open file stream", form);
	return STREAM_F(s);
}

/* (%read-sequence seq stream start end) -> index after the last element read */
DEF(p_read_sequence)
{
	L seq = A0;
	FILE *f = file_of(A1, form);
	size_t start = A2 != NIL ? (size_t)small_int(A2, form) : 0, i;
	size_t len = STRP(seq) ? STR_N(seq) : arrp(seq) ? arr_n(seq) : 0;
	size_t end = A3 != NIL ? (size_t)small_int(A3, form) : len;
	if (!STRP(seq) && !arrp(seq))
		type_err(seq, "a vector", form);
	if (end > len)
		ctil_error(form, "READ-SEQUENCE: end %zu past the length %zu", end, len);
	if (KIND(seq) == K_PVEC && PVEC_TYPE(seq) == 8 && start <= end) /* bytes: read in one call */
		return mk_int64((int64_t)(start + fread((char *)PVEC_P(seq) + start, 1, end - start, f)));
	for (i = start; i < end; i++) {
		int ch = fgetc(f);
		if (ch == EOF)
			break;
		if (STRP(seq))
			STR_P(seq)[i] = (char)ch;
		else
			arr_set(seq, i, mk_int64(ch), form);
	}
	return mk_int64((int64_t)i);
}

/* (%write-sequence seq stream start end) */
DEF(p_write_sequence)
{
	L seq = A0;
	FILE *f = file_of(A1, form);
	size_t start = A2 != NIL ? (size_t)small_int(A2, form) : 0, i;
	size_t len = STRP(seq) ? STR_N(seq) : arrp(seq) ? arr_n(seq) : 0;
	size_t end = A3 != NIL ? (size_t)small_int(A3, form) : len;
	if (end > len)
		ctil_error(form, "WRITE-SEQUENCE: end %zu past the length %zu", end, len);
	for (i = start; i < end; i++)
		fputc(STRP(seq) ? (unsigned char)STR_P(seq)[i] : (int)iv_lo(int_arg(arr_ref(seq, i), form)), f);
	return seq;
}

/* (file-position stream &optional position) */
DEF(p_file_position)
{
	FILE *f = file_of(A0, form);
	if (CDR(args) != NIL) {
		L pos = A1;
		int r;
		if (SYMBOLP(pos) && NV_EQ(SYM_NV(pos), NV(k_START)))
			r = fseek(f, 0, SEEK_SET);
		else if (SYMBOLP(pos) && NV_EQ(SYM_NV(pos), NV(k_END)))
			r = fseek(f, 0, SEEK_END);
		else
			r = fseek(f, (long)iv_to_i64(int_arg(pos, form)), SEEK_SET);
		return BOOL(r == 0);
	}
	return mk_int64((int64_t)ftell(f));
}

DEF(p_file_length)
{
	FILE *f = file_of(A0, form);
	long here = ftell(f), n;
	fseek(f, 0, SEEK_END);
	n = ftell(f);
	fseek(f, here, SEEK_SET);
	return mk_int64((int64_t)n);
}

DEF(p_read_file_forms)
{
	/* (%read-file-forms path) */
	ctil_note_file(str_arg(A0, form)); /* an input of %INPUT-DIGEST (digest.c) */
	return read_file(str_arg(A0, form));
}

/* ---- format ------------------------------------------------------------------ */

static void fmt_pad(L s, const char *p, int mincol, char pad, int left)
{
	int n = (int)strlen(p), i;
	if (left)
		for (i = n; i < mincol; i++)
			out_str(s, &pad, 1);
	out_str(s, p, (size_t)n);
	if (!left)
		for (i = n; i < mincol; i++)
			out_str(s, &pad, 1);
}

static const char *fmt_run(L s, const char *f, const char *end, L *argsp, L all, L form, int *stop);

/* find the matching close directive for ~{ ~[ ~( starting after the open */
static const char *fmt_find_close(const char *f, const char *end, char close)
{
	int depth = 0;
	while (f < end) {
		if (*f == '~') {
			const char *p = f + 1;
			while (p < end && (isdigit((unsigned char)*p) || *p == ',' || *p == '\'' || *p == ':' ||
					   *p == '@' || *p == '#' || *p == 'v' || *p == 'V')) {
				if (*p == '\'')
					p++;
				p++;
			}
			if (p >= end)
				return end;
			if (*p == '{' || *p == '[' || *p == '(')
				depth++;
			else if (*p == '}' || *p == ']' || *p == ')') {
				if (depth == 0 && *p == close)
					return f;
				depth--;
			}
			f = p + 1;
		} else
			f++;
	}
	return end;
}

static L next_arg(L *argsp, L form)
{
	L a;
	if (!CONSP(*argsp))
		ctil_error(form, "FORMAT: not enough arguments");
	a = CAR(*argsp);
	*argsp = CDR(*argsp);
	return a;
}

static const char *fmt_run(L s, const char *f, const char *end, L *argsp, L all, L form, int *stop)
{
	while (f < end) {
		int params[4] = {-1, -1, -1, -1}, np = 0, colon = 0, at = 0;
		char padc = ' ';
		char d;
		if (*f != '~') {
			const char *q = f;
			while (q < end && *q != '~')
				q++;
			out_str(s, f, (size_t)(q - f));
			f = q;
			continue;
		}
		f++;
		for (;;) {
			if (f < end && *f == '\'') {
				padc = f[1];
				params[np] = (unsigned char)f[1];
				f += 2;
			} else if (f < end && (*f == 'v' || *f == 'V')) {
				params[np] = small_int(next_arg(argsp, form), form);
				f++;
			} else if (f < end && *f == '#') {
				params[np] = list_length(*argsp);
				f++;
			} else if (f < end && (isdigit((unsigned char)*f) || *f == '-')) {
				params[np] = (int)strtol(f, (char **)&f, 10);
			}
			if (f < end && *f == ',') {
				if (np < 3)
					np++;
				f++;
				continue;
			}
			break;
		}
		while (f < end && (*f == ':' || *f == '@')) {
			if (*f == ':')
				colon = 1;
			else
				at = 1;
			f++;
		}
		if (f >= end)
			ctil_error(form, "FORMAT: directive at end of string");
		d = (char)toupper((unsigned char)*f++);
		switch (d) {
		case 'A':
		case 'S': {
			L a = next_arg(argsp, form);
			char *p = (colon && a == NIL) ? "()" : print_lisp(a, d == 'S');
			fmt_pad(s, p, params[0] < 0 ? 0 : params[0], params[1] == -1 ? ' ' : padc, at);
			break;
		}
		case 'F': {
			/* ~w,dF: fixed point, d digits after the point (CLHS 22.3.3.1); with no d, the fewest
			   digits that read back as the same number, and always a point; ~@F, a sign for a
			   positive number too; not a number: as ~A */
			L a = next_arg(argsp, form);
			char buf[400];
			if (!numberp(a)) {
				fmt_pad(s, print_lisp(a, 0), params[0] < 0 ? 0 : params[0], ' ', 1);
				break;
			}
			{
				double v = flt_val(a, form);
				if (params[1] == 0)
					ctil_error(form, "FORMAT: ~,0F (no digit after the point) is not done: say ~,1F or ~D");
				if (params[1] >= 0) {
					snprintf(buf, sizeof buf, at ? "%+.*f" : "%.*f", params[1] > 300 ? 300 : params[1], v);
				} else {
					int prec;
					for (prec = 1; prec < 17; prec++) {
						snprintf(buf, sizeof buf, at ? "%+.*f" : "%.*f", prec, v);
						if (strtod(buf, NULL) == v)
							break;
					}
					if (prec == 17)
						snprintf(buf, sizeof buf, at ? "%+.17f" : "%.17f", v);
				}
			}
			fmt_pad(s, buf, params[0] < 0 ? 0 : params[0], ' ', 1);
			break;
		}
		case 'P': {
			/* ~P: "s" unless the argument is 1; ~@P "y" or "ies"; with the colon, the argument is the
			   last one used again (CLHS 22.3.8.3) */
			L a;
			char buf[600];
			int one;
			if (colon) {
				L c = all, prev = NIL;
				while (CONSP(c) && c != *argsp) {
					prev = c;
					c = CDR(c);
				}
				if (prev == NIL)
					ctil_error(form, "FORMAT: ~:P with no argument before it");
				a = CAR(prev);
			} else
				a = next_arg(argsp, form);
			one = 0;
			if (INTP(a)) {
				iv_to_str(INT_IV(a), 10, buf);
				one = strcmp(buf, "1") == 0;
			}
			if (at)
				out_str(s, one ? "y" : "ies", one ? 1 : 3);
			else if (!one)
				out_str(s, "s", 1);
			break;
		}
		case 'D':
		case 'X':
		case 'B':
		case 'O':
		case 'R': {
			L a = next_arg(argsp, form);
			int radix = d == 'D' ? 10 : d == 'X' ? 16 : d == 'B' ? 2 : d == 'O' ? 8 : params[0];
			int mincol = d == 'R' ? params[1] : params[0];
			char pc = (d == 'R' ? params[2] : params[1]) >= 0 ? padc : ' ';
			char buf[600];
			if (INTP(a) && (radix < 2 || radix > 36))
				/* ~R with no radix prints English words (CLHS 22.3.2.1): not done, and iv_to_str
				   takes a radix from 2 to 36 only */
				ctil_error(form, "FORMAT: ~R with no radix from 2 to 36 is not done");
			if (INTP(a)) {
				iv_to_str(INT_IV(a), radix, buf);
				if (at && !iv_negp(INT_IV(a))) {
					memmove(buf + 1, buf, strlen(buf) + 1);
					buf[0] = '+';
				}
				if (colon) {
					/* comma groups of 3 digits */
					char tmp[300];
					int len = (int)strlen(buf), i, j = 0, digits = 0;
					for (i = 0; i < len; i++)
						if (isalnum((unsigned char)buf[i]))
							digits++;
					for (i = 0; i < len; i++) {
						tmp[j++] = buf[i];
						if (isalnum((unsigned char)buf[i])) {
							digits--;
							if (digits > 0 && digits % 3 == 0)
								tmp[j++] = ',';
						}
					}
					tmp[j] = 0;
					strcpy(buf, tmp);
				}
				{
					int i;
					for (i = 0; buf[i]; i++)
						buf[i] = (char)toupper((unsigned char)buf[i]);
				}
				fmt_pad(s, buf, mincol < 0 ? 0 : mincol, pc, 1);
			} else {
				char *p = print_lisp(a, 0);
				fmt_pad(s, p, mincol < 0 ? 0 : mincol, pc, 1);
			}
			break;
		}
		case 'C': {
			L a = next_arg(argsp, form);
			if (colon && CHR_CODE(a) == ' ')
				out_str(s, "Space", 5);
			else {
				char c = (char)CHR_CODE(a);
				out_str(s, &c, 1);
			}
			break;
		}
		case '%': {
			int i, n = params[0] < 0 ? 1 : params[0];
			for (i = 0; i < n; i++)
				out_str(s, "\n", 1);
			break;
		}
		case '&':
			if (col_of(s) != 0)
				out_str(s, "\n", 1);
			break;
		case '~':
			out_str(s, "~", 1);
			break;
		case '\n':
			while (f < end && isspace((unsigned char)*f))
				f++;
			break;
		case 'T': {
			int col = params[0] < 0 ? 1 : params[0], c = col_of(s);
			while (c++ < col)
				out_str(s, " ", 1);
			break;
		}
		case '*':
			if (colon) {
				/* back up: rebuild args from all */
				int pos = list_length(all) - list_length(*argsp) - (params[0] < 0 ? 1 : params[0]);
				L a = all;
				while (pos-- > 0)
					a = CDR(a);
				*argsp = a;
			} else {
				int n = params[0] < 0 ? 1 : params[0];
				while (n-- > 0)
					next_arg(argsp, form);
			}
			break;
		case '?': {
			/* recursive processing (CLHS 22.3.7.6): a control string, then a list of its arguments;
			 * with @, the control string takes the outer arguments and consumes them */
			L ctl = next_arg(argsp, form);
			int st = 0;
			if (!STRP(ctl))
				type_err(ctl, "a format control string (~? takes no function)", form);
			if (at)
				fmt_run(s, STR_P(ctl), STR_P(ctl) + STR_N(ctl), argsp, *argsp, form, &st);
			else {
				L sub = next_arg(argsp, form);
				if (sub != NIL && !CONSP(sub))
					type_err(sub, "a list of format arguments", form);
				fmt_run(s, STR_P(ctl), STR_P(ctl) + STR_N(ctl), &sub, sub, form, &st);
			}
			break;
		}
		case '^':
			if (*argsp == NIL) {
				*stop = 1;
				return end;
			}
			break;
		case '(': {
			const char *close = fmt_find_close(f, end, ')');
			L sub = mk_string_stream(0, NULL, 0);
			int st = 0;
			size_t i;
			L str;
			fmt_run(sub, f, close, argsp, all, form, &st);
			str = stream_string(sub);
			for (i = 0; i < STR_N(str); i++) {
				char *c = &STR_P(str)[i];
				if (colon && at)
					*c = (char)toupper((unsigned char)*c);
				else if (!colon && !at)
					*c = (char)tolower((unsigned char)*c);
				else if (colon)
					*c = (char)((i == 0 || !isalnum((unsigned char)STR_P(str)[i - 1]))
							? toupper((unsigned char)*c)
							: tolower((unsigned char)*c));
				else
					*c = (char)(i == 0 ? toupper((unsigned char)*c) : tolower((unsigned char)*c));
			}
			out_str(s, STR_P(str), STR_N(str));
			f = close + 2;
			break;
		}
		case '{': {
			const char *close = fmt_find_close(f, end, '}');
			L list = at ? *argsp : next_arg(argsp, form);
			int guard = 0;
			while (CONSP(list) && guard++ < 100000) {
				int st = 0;
				if (colon) {
					L sub = CAR(list);
					fmt_run(s, f, close, &sub, CAR(list), form, &st);
					list = CDR(list);
				} else
					fmt_run(s, f, close, &list, list, form, &st);
				if (st && !colon)
					break;
			}
			if (at)
				*argsp = list;
			f = close + 2;
			break;
		}
		case '[': {
			const char *close = fmt_find_close(f, end, ']');
			const char *clauses[64], *p = f;
			int nc = 0, sel, deflt = -1;
			clauses[nc++] = f;
			/* split on top-level ~; */
			while (p < close) {
				if (*p == '~') {
					const char *q = p + 1;
					int ccolon = 0;
					while (q < close && (isdigit((unsigned char)*q) || *q == ',' || *q == ':' || *q == '@')) {
						if (*q == ':')
							ccolon = 1;
						q++;
					}
					if (*q == '[' || *q == '{' || *q == '(') {
						char cl = *q == '[' ? ']' : *q == '{' ? '}' : ')';
						p = fmt_find_close(q + 1, close, cl) + 2;
						continue;
					}
					if (*q == ';' && nc < 64) {
						if (ccolon)
							deflt = nc;
						clauses[nc++] = q + 1;
					}
					p = q + 1;
				} else
					p++;
			}
			if (colon) {
				L a = next_arg(argsp, form);
				sel = a != NIL ? 1 : 0;
			} else if (at) {
				L a = CONSP(*argsp) ? CAR(*argsp) : NIL;
				if (a != NIL)
					sel = 0;
				else {
					next_arg(argsp, form);
					sel = -1;
				}
			} else
				sel = params[0] >= 0 ? params[0] : small_int(next_arg(argsp, form), form);
			if (sel >= nc || (sel >= 0 && deflt >= 0 && sel >= deflt))
				sel = deflt;
			if (sel >= 0) {
				const char *cend = sel + 1 < nc ? clauses[sel + 1] : close;
				/* clause text ends before its ~; */
				const char *ce = cend;
				if (sel + 1 < nc) {
					ce = cend - 1;
					while (ce > clauses[sel] && *ce != '~')
						ce--;
				}
				fmt_run(s, clauses[sel], ce, argsp, all, form, stop);
			}
			f = close + 2;
			break;
		}
		default:
			ctil_error(form, "FORMAT: unsupported directive ~%c", d);
		}
	}
	return f;
}

DEF(p_format)
{
	L dest = A0, s, fmt = A1, rest = CDR(CDR(args));
	int st = 0;
	if (!STRP(fmt))
		type_err(fmt, "a format string", form);
	s = dest == NIL ? mk_string_stream(0, NULL, 0) : out_stream(dest, form);
	fmt_run(s, STR_P(fmt), STR_P(fmt) + STR_N(fmt), &rest, rest, form, &st);
	if (dest == NIL)
		return stream_string(s);
	return NIL;
}

DEF(p_error)
{
	L x = A0;
	if (STRP(x)) {
		L msg = p_format(estk_cons(NIL, args), form);
		ctil_error(form, "%s", STR_P(msg));
	}
	ctil_error(form, "error: %s", print_to_string(args, 0));
}

DEF(p_warn)
{
	L msg = p_format(estk_cons(NIL, args), form);
	if (form != ABSENT && OBJ_LINE(form))
		fprintf(stderr, "%s:%u: warning: %s\n", ctil_file_name(OBJ_FILE(form)), OBJ_LINE(form), STR_P(msg));
	else
		fprintf(stderr, "warning: %s\n", STR_P(msg));
	return NIL;
}

/* ---- misc ------------------------------------------------------------------ */

DEF(p_type_of_kind)
{
	/* (%kind x) -> keyword naming the object kind */
	static const char *names[] = {":SYMBOL", ":CONS", ":INTEGER", ":FLOAT", ":STRING",
				      ":CHARACTER", ":FUNCTION", ":FUNCTION", ":VECTOR", ":STRUCT",
				      ":HASH-TABLE", ":STREAM", ":PACKAGE", ":VECTOR"};
	L x = A0;
	if (x == NIL)
		return intern(":NULL");
	if (KIND(x) == K_FLT)
		return intern(FLT_DBL(x) ? ":DOUBLE-FLOAT" : ":SINGLE-FLOAT");
	return intern(names[KIND(x)]);
}

/* (%setting "NAME"): ctil's --set NAME=VALUE, or NIL; ctil reads no environment variable */
DEF(p_setting)
{
	const char *name = str_arg(A0, form), *v = ctil_setting(name);
	ctil_note_setting(name, v);
	return v ? mk_str(v, strlen(v)) : NIL;
}

static L plist_u64(L pl, const char *key, uint64_t v)
{
	return cons(intern(key), cons(mk_int(iv_from_u64(v)), pl));
}

static uint64_t lp_sat_mul(uint64_t a, uint64_t b)
{
	if (a == 0 || b == 0)
		return 0;
	return a > UINT64_MAX / b ? UINT64_MAX : a * b;
}

static uint64_t lp_sat_add(uint64_t a, uint64_t b) { return a + b < a ? UINT64_MAX : a + b; }

static uint64_t lp_fs_to_mc(uint64_t fs, uint64_t cy)
{
	uint64_t q, r;
	if (cy == 0)
		cy = UINT64_C(200000);
	q = fs / cy;
	r = fs % cy;
	return lp_sat_add(lp_sat_mul(q, UINT64_C(1000)), lp_sat_mul(r, UINT64_C(1000)) / cy);
}

/* (%loop-prices "FN") -> the passplan table of the independent loop of function FN of an engine
 * (engine.h's ctil_loop_prices): (:step S :fixed-in B :item-in B :item-out B :domains ((:avail :mem :kind :slot
 * :launch :per :lat) ...) :xfer-kib (K ...)), each price in the build CPU model's thousandths of a cycle.
 * When the engine carries machine-independent loop facts (lp->step == 0, Phase 1.5 ruling 2(b)), merges the
 * CPU domains with those of a --gpu-cal file (ctil_gpu_rt_domains). A slot that this run probes is not among them: a
 * loop's count follows from this table, and the table is in the names of the kept searches (PASSPLAN-COUNT-NAME), so with
 * a run's own timings no later run would find them. ctil_passplan_pick still takes such a slot, dispatch by dispatch. */
DEF(p_loop_prices)
{
	const char *fn = str_arg(A0, form);
	const struct ctil_loop_prices *best = NULL;
	int i, k;
	for (i = 0; ctil_engines[i]; i++)
		for (k = 0; k < ctil_engines[i]->nloops; k++) {
			const struct ctil_loop_prices *lp = &ctil_engines[i]->loops[k];
			if (strcmp(lp->fn, fn))
				continue;
			/* prefer the final converged GPU-eligible / highest-work loop of FN */
			if (!best || (lp->gpu_eligible > best->gpu_eligible) ||
			    (lp->gpu_eligible == best->gpu_eligible && lp->ops_per_item >= best->ops_per_item))
				best = lp;
		}
	if (!best)
		return NIL;
	{
		const struct ctil_loop_prices *lp = best;
		L doms = NIL, kib = NIL, pl = NIL;
		uint32_t d;
		if (lp->step != 0) {
			/* legacy build-time --gpu-cal static table */
			for (d = lp->ndom; d-- > 0;) {
				L dp = NIL;
				dp = plist_u64(dp, ":LAT", lp->lat[d]);
				dp = plist_u64(dp, ":PER", lp->per[d]);
				dp = plist_u64(dp, ":LAUNCH", lp->launch[d]);
				dp = plist_u64(dp, ":SLOT", lp->slot[d]);
				dp = plist_u64(dp, ":KIND", lp->kind[d]);
				dp = plist_u64(dp, ":MEM", lp->mem[d]);
				dp = plist_u64(dp, ":AVAIL", lp->avail[d]);
				doms = cons(dp, doms);
			}
			for (d = CTIL_LOOP_DOMS; d-- > 0;)
				kib = cons(mk_int(iv_from_u64(lp->xfer_kib[d])), kib);
			pl = cons(intern(":XFER-KIB"), cons(kib, pl));
			pl = cons(intern(":DOMAINS"), cons(doms, pl));
			pl = plist_u64(pl, ":ITEM-OUT", lp->item_out);
			pl = plist_u64(pl, ":ITEM-IN", lp->item_in);
			pl = plist_u64(pl, ":FIXED-IN", lp->fixed_in);
			pl = plist_u64(pl, ":STEP", lp->step);
			return pl;
		}
		/* Runtime passplan table (2(b)): CPU domains from machine-independent engine facts + a calibration file's
		 * GPU/accelerator domains converted via its cpu_cycle_fs. */
		{
			struct ctil_rt_domain rtd[CTIL_LOOP_DOMS];
			uint64_t cy = 0, step_fs = 0, step_mc;
			uint64_t xfer_kib[CTIL_LOOP_DOMS];
			uint32_t cpu_nd = lp->ndom > 2u ? 2u : lp->ndom;
			uint32_t ng = 0, max_g = CTIL_LOOP_DOMS > cpu_nd ? CTIL_LOOP_DOMS - cpu_nd : 0u;
			uint64_t ops = lp->ops_per_item ? lp->ops_per_item : UINT64_C(1);
			memset(xfer_kib, 0, sizeof xfer_kib);
			ng = ctil_gpu_rt_domains(lp->kernel_key, 0, &cy, &step_fs, rtd,
			                         lp->gpu_eligible ? max_g : 0u);
			step_mc = step_fs > 0 ? lp_fs_to_mc(step_fs, cy) : UINT64_C(250000000);
			if (step_mc == 0)
				step_mc = 1u;
			for (d = ng; d-- > 0;) {
				const struct ctil_rt_domain *rd = &rtd[d];
				uint32_t mem = 1u + d;
				uint32_t avail = (!lp->needs_int64 || rd->int64_ok) ? 1u : 0u;
				uint64_t launch_mc = lp_fs_to_mc(rd->launch_fs, cy);
				uint64_t per_fs = rd->kper_fs ? rd->kper_fs : lp_sat_mul(ops, rd->op_fs);
				uint64_t lat_fs = rd->klat_fs ? rd->klat_fs : lp_sat_mul(ops, rd->lane_fs);
				uint64_t per_mc = lp_fs_to_mc(per_fs, cy);
				uint64_t lat_mc = lp_fs_to_mc(lat_fs, cy);
				uint64_t pk_fs = rd->mbps > 0 ? (UINT64_C(1024) * UINT64_C(1000000000)) / rd->mbps : 0;
				L dp = NIL;
				if (per_mc == 0)
					per_mc = 1u;
				if (mem < CTIL_LOOP_DOMS)
					xfer_kib[mem] = lp_fs_to_mc(pk_fs, cy);
				dp = plist_u64(dp, ":LAT", lat_mc);
				dp = plist_u64(dp, ":PER", per_mc);
				dp = plist_u64(dp, ":LAUNCH", launch_mc);
				dp = plist_u64(dp, ":SLOT", rd->slot);
				dp = plist_u64(dp, ":KIND", 2u);
				dp = plist_u64(dp, ":MEM", mem);
				dp = plist_u64(dp, ":AVAIL", avail);
				doms = cons(dp, doms);
			}
			for (d = cpu_nd; d-- > 0;) {
				L dp = NIL;
				dp = plist_u64(dp, ":LAT", lp->lat[d]);
				dp = plist_u64(dp, ":PER", lp->per[d]);
				dp = plist_u64(dp, ":LAUNCH", lp->launch[d]);
				dp = plist_u64(dp, ":SLOT", lp->slot[d]);
				dp = plist_u64(dp, ":KIND", lp->kind[d]);
				dp = plist_u64(dp, ":MEM", lp->mem[d]);
				dp = plist_u64(dp, ":AVAIL", lp->avail[d]);
				doms = cons(dp, doms);
			}
			for (d = CTIL_LOOP_DOMS; d-- > 0;)
				kib = cons(mk_int(iv_from_u64(xfer_kib[d])), kib);
			pl = cons(intern(":XFER-KIB"), cons(kib, pl));
			pl = cons(intern(":DOMAINS"), cons(doms, pl));
			pl = plist_u64(pl, ":ITEM-OUT", lp->item_out);
			pl = plist_u64(pl, ":ITEM-IN", lp->item_in);
			pl = plist_u64(pl, ":FIXED-IN", lp->fixed_in);
			pl = plist_u64(pl, ":STEP", step_mc);
			return pl;
		}
	}
}

/* (%say TEXT) -> T, and TEXT on stderr as "ctil: TEXT": what a run did, with no file and line as WARN's (a kept run
 * whose output names a tree serves that tree alone, runcache.c) */
DEF(p_say)
{
	fprintf(stderr, "ctil: %s\n", str_arg(A0, form));
	return T;
}

/* (%plan-debug [TEXT]) -> T under ctil --plan-debug, and TEXT on stderr as "ctil: TEXT": a plan the Lisp makes says
 * there what it picked and why (the C's plans say it as lower.c's --plan-debug does) */
DEF(p_plan_debug)
{
	if (ctil_opt.plan_debug && args != NIL && A0 != NIL)
		fprintf(stderr, "ctil: %s\n", str_arg(A0, form));
	return ctil_opt.plan_debug ? T : NIL;
}

static L gpu_tier_sym(uint8_t tier)
{
	switch (tier) {
	case CTIL_GPU_TIER_RAW:
		return intern(":RAW");
	case CTIL_GPU_TIER_NATIVE:
		return intern(":NATIVE");
	case CTIL_GPU_TIER_WRAPPER:
		return intern(":WRAPPER");
	default:
		return intern(":SOFTWARE");
	}
}

/* (%gpu-slots) -> list of discovered GPU slot plists (pure data for core:gpuslot) */
DEF(p_gpu_slots)
{
	struct ctil_gpu_slot slots[CTIL_GPU_SLOTS_MAX];
	uint32_t n = ctil_gpu_discover(slots, CTIL_GPU_SLOTS_MAX), i;
	L res = NIL;
	for (i = n; i-- > 0;) {
		const struct ctil_gpu_slot *s = &slots[i];
		L pl = NIL;
		pl = cons(intern(":NAME"), cons(mk_str(s->name, strlen(s->name)), pl));
		pl = cons(intern(":BAN-SREM"), cons(s->ban_opsrem ? T : NIL, pl));
		pl = cons(intern(":INT64"), cons(s->int64_ok ? T : NIL, pl));
		pl = cons(intern(":VRAM-MIB"), cons(mk_int64((int64_t)s->vram_mib), pl));
		pl = cons(intern(":MAX-WG"), cons(mk_int64((int64_t)s->max_wg_invocations), pl));
		pl = cons(intern(":SUBGROUP-SIZE"), cons(mk_int64((int64_t)s->subgroup_size), pl));
		pl = cons(intern(":WG-SIZE"), cons(mk_int64((int64_t)s->wg_size), pl));
		pl = cons(intern(":SHARED-BYTES"), cons(mk_int64((int64_t)s->shared_mem_bytes), pl));
		pl = cons(intern(":COMPUTE-QUEUES"), cons(mk_int64((int64_t)s->compute_queues), pl));
		pl = cons(intern(":UMA"), cons(s->uma ? T : NIL, pl));
		pl = cons(intern(":DISCRETE"), cons(s->discrete ? T : NIL, pl));
		pl = cons(intern(":SHADOWED"), cons(s->shadowed ? T : NIL, pl));
		pl = cons(intern(":TIER"), cons(gpu_tier_sym(s->tier), pl));
		pl = cons(intern(":DRIVER-VERSION"), cons(mk_int64((int64_t)s->driver_version), pl));
		pl = cons(intern(":DRIVER"), cons(mk_int64((int64_t)s->driver_id), pl));
		pl = cons(intern(":DEVICE"), cons(mk_int64((int64_t)s->device_id), pl));
		pl = cons(intern(":VENDOR"), cons(mk_int64((int64_t)s->vendor_id), pl));
		pl = cons(intern(":HOST"), cons(s->backend && strcmp(s->backend, "vk") == 0 ? intern(":VK") : NIL, pl));
		pl = cons(intern(":INDEX"), cons(mk_int64((int64_t)s->index), pl));
		res = cons(pl, res);
	}
	return res;
}

static L gpu_probe_plist(const struct ctil_gpu_probe *p)
{
	L pl = NIL;
	pl = cons(intern(":WG-SIZE"), cons(mk_int(iv_from_u64(p->wg_size)), pl));
	pl = cons(intern(":COST-FS"), cons(mk_int(iv_from_u64(p->cost_fs)), pl));
	pl = cons(intern(":COPY-MBPS"), cons(mk_int(iv_from_u64(p->copy_mbps)), pl));
	pl = cons(intern(":LANE-FS"), cons(mk_int(iv_from_u64(p->lane_fs)), pl));
	pl = cons(intern(":OP-FS"), cons(mk_int(iv_from_u64(p->op_fs)), pl));
	pl = cons(intern(":WG-FS"), cons(mk_int(iv_from_u64(p->wg_fs)), pl));
	pl = cons(intern(":LAUNCH-FS"), cons(mk_int(iv_from_u64(p->launch_fs)), pl));
	pl = cons(intern(":TIMESTAMP"), cons(p->used_timestamp ? T : NIL, pl));
	pl = cons(intern(":OK"), cons(p->ok ? T : NIL, pl));
	pl = cons(intern(":INDEX"), cons(mk_int(iv_from_u64(p->index)), pl));
	return pl;
}

/* (%gpu-probe [index]) -> runtime compute calibration probe plist (for index) or list of plists */
DEF(p_gpu_probe)
{
	struct ctil_gpu_probe probes[CTIL_GPU_SLOTS_MAX];
	uint32_t target = UINT32_MAX, n, i;
	int single = 0;
	if (args != NIL && A0 != NIL) {
		int idx = small_int(A0, form);
		if (idx < 0)
			return NIL;
		target = (uint32_t)idx;
		single = 1;
	}
	n = ctil_gpu_probe(target, probes, CTIL_GPU_SLOTS_MAX);
	if (single)
		return n > 0 ? gpu_probe_plist(&probes[0]) : NIL;
	{
		L res = NIL;
		for (i = n; i-- > 0;)
			res = cons(gpu_probe_plist(&probes[i]), res);
		return res;
	}
}

/* (%cpu-probe) -> runtime CPU reference calibration probe plist */
DEF(p_cpu_probe)
{
	struct ctil_cpu_probe p;
	L pl = NIL;
	(void)args;
	(void)form;
	ctil_cpu_probe(&p);
	pl = cons(intern(":CYCLE-FS"), cons(mk_int(iv_from_u64(p.cycle_fs)), pl));
	pl = cons(intern(":ITEM-FS"), cons(mk_int(iv_from_u64(p.item_fs)), pl));
	pl = cons(intern(":OP-FS"), cons(mk_int(iv_from_u64(p.op_fs)), pl));
	pl = cons(intern(":OK"), cons(p.ok ? T : NIL, pl));
	return pl;
}

/* (%gpu-dispatch slot-index spv-words spv-n u0-words u0-n buf-words buf-n groups-x) -> T on GPU run, NIL on fallback */
DEF(p_gpu_dispatch)
{
	L av[8], p;
	int i;
	int slot_idx, spv_n, u0_n, buf_n, groups_x;
	struct ctil_gpu_dispatch_desc desc;

	for (i = 0, p = args; i < 8 && CONSP(p); i++, p = CDR(p))
		av[i] = CAR(p);
	slot_idx = small_int(av[0], form);
	spv_n = small_int(av[2], form);
	u0_n = small_int(av[4], form);
	buf_n = small_int(av[6], form);
	groups_x = small_int(av[7], form);

	if (KIND(av[1]) != K_PVEC || PVEC_TYPE(av[1]) != 32)
		type_err(av[1], "a (simple-array (unsigned-byte 32) (*))", form);
	if (spv_n < 0 || (size_t)spv_n > PVEC_N(av[1]))
		ctil_error(form, "%%GPU-DISPATCH: spv-n %d out of range [0, %llu]", spv_n,
			   (unsigned long long)PVEC_N(av[1]));

	if (av[3] != NIL) {
		if (KIND(av[3]) != K_PVEC || PVEC_TYPE(av[3]) != 32)
			type_err(av[3], "nil or a (simple-array (unsigned-byte 32) (*))", form);
		if (u0_n < 0 || (size_t)u0_n > PVEC_N(av[3]))
			ctil_error(form, "%%GPU-DISPATCH: u0-n %d out of range [0, %llu]", u0_n,
				   (unsigned long long)PVEC_N(av[3]));
	} else {
		u0_n = 0;
	}

	if (KIND(av[5]) != K_PVEC || PVEC_TYPE(av[5]) != 32)
		type_err(av[5], "a (simple-array (unsigned-byte 32) (*))", form);
	if (buf_n < 0 || (size_t)buf_n > PVEC_N(av[5]))
		ctil_error(form, "%%GPU-DISPATCH: buf-n %d out of range [0, %llu]", buf_n,
			   (unsigned long long)PVEC_N(av[5]));

	if (slot_idx < 0 || spv_n == 0 || buf_n == 0 || groups_x <= 0)
		return NIL;

	memset(&desc, 0, sizeof desc);
	desc.slot_index = (uint32_t)slot_idx;
	desc.code = PVEC_P(av[1]);
	desc.code_bytes = (uint32_t)spv_n * (uint32_t)sizeof(uint32_t);
	desc.u0_words = av[3] != NIL ? (const uint32_t *)PVEC_P(av[3]) : NULL;
	desc.u0_word_count = (uint32_t)u0_n;
	desc.buf_words = (uint32_t *)PVEC_P(av[5]);
	desc.buf_word_count = (uint32_t)buf_n;
	desc.groups_x = (uint32_t)groups_x;
	desc.groups_y = 1u;
	desc.groups_z = 1u;
	return ctil_gpu_dispatch(&desc) ? T : NIL;
}

DEF(p_load) {
	load_file(str_arg(A0, form));
	return T;
}

void builtins_init(void)
{
	TOMB = make_symbol("TOMBSTONE");
	gc_root(&TOMB);
	gc_root(&stdout_stream);
	defprim("+", p_add, 0, -1);
	defprim("-", p_sub, 1, -1);
	defprim("*", p_mul, 0, -1);
	defprim("/", p_div, 1, -1);
	defprim("=", p_numeq, 1, -1);
	defprim("/=", p_numne, 1, -1);
	defprim("<", p_lt, 1, -1);
	defprim(">", p_gt, 1, -1);
	defprim("<=", p_le, 1, -1);
	defprim(">=", p_ge, 1, -1);
	defprim("MAX", p_max, 1, -1);
	defprim("MIN", p_min, 1, -1);
	defprim("FLOOR", p_floor, 1, 2);
	defprim("TRUNCATE", p_truncate, 1, 2);
	defprim("CEILING", p_ceiling, 1, 2);
	defprim("ROUND", p_round, 1, 2);
	defprim("MOD", p_mod, 2, 2);
	defprim("REM", p_rem, 2, 2);
	defprim("ABS", p_abs, 1, 1);
	defprim("EXPT", p_expt, 2, 2);
	defprim("SQRT", p_sqrt, 1, 1);
	defprim("EXP", p_exp, 1, 1);
	defprim("LOG", p_log, 1, 2);
	defprim("SIN", p_sin, 1, 1);
	defprim("COS", p_cos, 1, 1);
	defprim("TAN", p_tan, 1, 1);
	defprim("ASIN", p_asin, 1, 1);
	defprim("ACOS", p_acos, 1, 1);
	defprim("ATAN", p_atan, 1, 2);
	defprim("FLOAT", p_float, 1, 2);
	defprim("%FLOAT-BITS", p_float_bits, 1, 1);
	defprim("%BITS-FLOAT", p_bits_float, 2, 2);
	defprim("ZEROP", p_zerop, 1, 1);
	defprim("PLUSP", p_plusp, 1, 1);
	defprim("MINUSP", p_minusp, 1, 1);
	defprim("ODDP", p_oddp, 1, 1);
	defprim("EVENP", p_evenp, 1, 1);
	defprim("1+", p_1p, 1, 1);
	defprim("1-", p_1m, 1, 1);
	defprim("LOGAND", p_logand, 0, -1);
	defprim("LOGIOR", p_logior, 0, -1);
	defprim("LOGXOR", p_logxor, 0, -1);
	defprim("LOGNOT", p_lognot, 1, 1);
	defprim("ASH", p_ash, 2, 2);
	defprim("LOGBITP", p_logbitp, 2, 2);
	defprim("LOGCOUNT", p_logcount, 1, 1);
	defprim("INTEGER-LENGTH", p_integer_length, 1, 1);
	defprim("BYTE", p_byte, 2, 2);
	defprim("BYTE-SIZE", p_byte_size, 1, 1);
	defprim("BYTE-POSITION", p_byte_position, 1, 1);
	defprim("LDB", p_ldb, 2, 2);
	defprim("DPB", p_dpb, 3, 3);
	defprim("EQ", p_eq, 2, 2);
	defprim("EQL", p_eql, 2, 2);
	defprim("EQUAL", p_equal, 2, 2);
	defprim("EQUALP", p_equalp, 2, 2);
	defprim("CONSP", p_consp, 1, 1);
	defprim("LISTP", p_listp, 1, 1);
	defprim("ATOM", p_atom, 1, 1);
	defprim("NULL", p_null, 1, 1);
	defprim("NOT", p_null, 1, 1);
	defprim("SYMBOLP", p_symbolp, 1, 1);
	defprim("KEYWORDP", p_keywordp, 1, 1);
	defprim("STRINGP", p_stringp, 1, 1);
	defprim("NUMBERP", p_numberp, 1, 1);
	defprim("INTEGERP", p_integerp, 1, 1);
	defprim("FLOATP", p_floatp, 1, 1);
	defprim("CHARACTERP", p_characterp, 1, 1);
	defprim("FUNCTIONP", p_functionp, 1, 1);
	defprim("VECTORP", p_vectorp, 1, 1);
	defprim("SIMPLE-VECTOR-P", p_vectorp, 1, 1);
	defprim("HASH-TABLE-P", p_hash_table_p, 1, 1);
	defprim("CAR", p_car, 1, 1);
	defprim("CDR", p_cdr, 1, 1);
	defprim("CONS", p_cons, 2, 2);
	defprim("LIST", p_list, 0, -1);
	defprim("LIST*", p_liststar, 1, -1);
	defprim("RPLACA", p_rplaca, 2, 2);
	defprim("RPLACD", p_rplacd, 2, 2);
	defprim("APPEND", p_append, 0, -1);
	defprim("NCONC", p_nconc, 0, -1);
	defprim("REVERSE", p_reverse, 1, 1);
	defprim("NREVERSE", p_nreverse, 1, 1);
	defprim("LENGTH", p_length, 1, 1);
	defprim("NTH", p_nth, 2, 2);
	defprim("NTHCDR", p_nthcdr, 2, 2);
	defprim("LAST", p_last, 1, 1);
	defprim("COPY-LIST", p_copy_list, 1, 1);
	defprim("COPY-TREE", p_copy_tree, 1, 1);
	defprim("FUNCALL", p_funcall, 1, -1);
	defprim("APPLY", p_apply, 2, -1);
	defprim("VALUES", p_values, 0, -1);
	defprim("VALUES-LIST", p_values_list, 1, 1);
	defprim("IDENTITY", p_identity, 1, 1);
	defprim("%NATIVE-EVAL", p_native_eval, 1, 1);
	defprim("%APPLY-LISP", p_apply_lisp, 1, -1);
	defprim("%NATIVES", p_natives, 1, 1);
	defprim("SYMBOL-FUNCTION", p_symbol_function, 1, 1);
	defprim("FDEFINITION", p_fdefinition, 1, 1);
	defprim("%SET-FDEFINITION", p_set_fdefinition, 2, 2);
	defprim("FBOUNDP", p_fboundp, 1, 1);
	defprim("SPECIAL-OPERATOR-P", p_special_operator_p, 1, 1);
	defprim("MACRO-FUNCTION", p_macro_function, 1, 2);
	defprim("MACROEXPAND-1", p_macroexpand_1, 1, 2);
	defprim("MACROEXPAND", p_macroexpand, 1, 2);
	defprim("EVAL", p_eval, 1, 1);
	defprim("SYMBOL-NAME", p_symbol_name, 1, 1);
	defprim("SYMBOL-VALUE", p_symbol_value, 1, 1);
	defprim("SET", p_set, 2, 2);
	defprim("BOUNDP", p_boundp, 1, 1);
	defprim("MAKUNBOUND", p_makunbound, 1, 1);
	defprim("INTERN", p_intern, 1, 2);
	defprim("FIND-SYMBOL", p_find_symbol, 1, 2);
	defprim("FIND-PACKAGE", p_find_package, 1, 1);
	defprim("PACKAGE-NAME", p_package_name, 1, 1);
	defprim("PACKAGEP", p_packagep, 1, 1);
	defprim("LIST-ALL-PACKAGES", p_list_all_packages, 0, 0);
	defprim("SYMBOL-PACKAGE", p_symbol_package, 1, 1);
	defprim("EXPORT", p_export, 1, 2);
	defprim("IMPORT", p_import, 1, 2);
	defprim("USE-PACKAGE", p_use_package, 1, 2);
	defprim("PACKAGE-USE-LIST", p_package_use_list, 1, 1);
	defprim("%DEFPACKAGE", p_defpackage, 6, 6);
	defprim("%CL-SEAL", p_cl_seal, 0, -1);
	defprim("MAKE-SYMBOL", p_make_symbol, 1, 1);
	defprim("GENSYM", p_gensym, 0, 1);
	defprim("GET", p_get, 2, 3);
	defprim("%PUT", p_put, 3, 3);
	defprim("SYMBOL-PLIST", p_symbol_plist, 1, 1);
	defprim("%MARK-SPECIAL", p_mark_special, 1, 1);
	defprim("%MARK-CONSTANT", p_mark_constant, 1, 1);
	defprim("CONSTANTP", p_constantp, 1, 2);
	defprim("%SPECIAL-VAR-P", p_special_var_p, 1, 1);
	defprim("CHAR-CODE", p_char_code, 1, 1);
	defprim("CODE-CHAR", p_code_char, 1, 1);
	defprim("CHAR-UPCASE", p_char_upcase, 1, 1);
	defprim("CHAR-DOWNCASE", p_char_downcase, 1, 1);
	defprim("CHAR=", p_char_eq, 2, 2);
	defprim("CHAR<", p_char_lt, 2, 2);
	defprim("DIGIT-CHAR-P", p_digit_char_p, 1, 2);
	defprim("ALPHA-CHAR-P", p_alpha_char_p, 1, 1);
	defprim("ALPHANUMERICP", p_alphanumericp, 1, 1);
	defprim("UPPER-CASE-P", p_upper_case_p, 1, 1);
	defprim("LOWER-CASE-P", p_lower_case_p, 1, 1);
	defprim("CHAR", p_char, 2, 2);
	defprim("SCHAR", p_char, 2, 2);
	defprim("%SET-CHAR", p_set_char, 3, 3);
	defprim("STRING", p_string, 1, 1);
	defprim("STRING-UPCASE", p_string_upcase, 1, 1);
	defprim("STRING-DOWNCASE", p_string_downcase, 1, 1);
	defprim("%STRING=", p_string_eq, 2, 2);
	defprim("%STRING-EQUAL", p_string_equal, 2, 2);
	defprim("STRING<", p_string_lt, 2, 2);
	defprim("%MAKE-STRING", p_make_string, 1, 2);
	defprim("%PARSE-INTEGER", p_parse_integer, 5, 5);
	defprim("PRIN1-TO-STRING", p_prin1_to_string, 1, 1);
	defprim("PRINC-TO-STRING", p_princ_to_string, 1, 1);
	defprim("READ-FROM-STRING", p_read_from_string, 1, 1);
	defprim("SUBSEQ", p_subseq, 2, 3);
	defprim("ELT", p_elt, 2, 2);
	defprim("VECTOR", p_vector, 0, -1);
	defprim("%MAKE-VECTOR", p_make_vector, 2, 2);
	defprim("SVREF", p_svref, 2, 2);
	defprim("%SET-SVREF", p_set_svref, 3, 3);
	defprim("%AREF", p_aref, 2, 2);
	defprim("%SET-AREF", p_set_aref, 3, 3);
	defprim("%MAKE-PACKED", p_make_packed, 4, 4);
	defprim("%ARRAY-ELEMENT-TYPE", p_array_element_type, 1, 1);
	defprim("%PACKEDP", p_packedp, 1, 1);
	defprim("%LIST-TO-VECTOR", p_list_to_vector, 1, 1);
	defprim("%SEQ-TO-LIST", p_vector_to_list, 1, 1);
	defprim("%CHARS-TO-STRING", p_chars_to_string, 1, 1);
	defprim("%STRING-CONCAT", p_string_concat, 0, -1);
	defprim("%SORT", p_sort, 3, 3);
	defprim("%MAKE-HASH-TABLE", p_make_hash_table, 1, 1);
	defprim("GETHASH", p_gethash, 2, 3);
	defprim("%PUTHASH", p_puthash, 3, 3);
	defprim("REMHASH", p_remhash, 2, 2);
	defprim("CLRHASH", p_clrhash, 1, 1);
	defprim("HASH-TABLE-COUNT", p_hash_table_count, 1, 1);
	defprim("%HASH-PAIRS", p_hash_pairs, 1, 1);
	defprim("%MAKE-STRUCT", p_make_struct, 1, -1);
	defprim("%STRUCT-REF", p_struct_ref, 3, 3);
	defprim("%STRUCT-SET", p_struct_set, 4, 4);
	defprim("%STRUCT-TYPEP", p_struct_typep, 2, 2);
	defprim("%SLOT-OFFSET", p_host_fact, 2, 2);
	defprim("%ENTRY-ADDRESS", p_host_fact, 1, 1);
	defprim("%STRUCT-TYPE", p_struct_type, 1, 1);
	defprim("%COPY-STRUCT", p_copy_struct, 1, 1);
	defprim("MAKE-STRING-OUTPUT-STREAM", p_make_string_output_stream, 0, 0);
	defprim("GET-OUTPUT-STREAM-STRING", p_get_output_stream_string, 1, 1);
	defprim("WRITE-STRING", p_write_string, 1, 2);
	defprim("WRITE-CHAR", p_write_char, 1, 2);
	defprim("TERPRI", p_terpri, 0, 1);
	defprim("FRESH-LINE", p_fresh_line, 0, 1);
	defprim("PRIN1", p_prin1, 1, 2);
	defprim("PRINC", p_princ, 1, 2);
	defprim("PRINT", p_print, 1, 2);
	defprim("FINISH-OUTPUT", p_finish_output, 0, 1);
	defprim("GET-INTERNAL-REAL-TIME", p_get_internal_real_time, 0, 0);
	defprim("FORCE-OUTPUT", p_finish_output, 0, 1);
	defprim("%OPEN", p_open, 3, 4);
	defprim("PROBE-FILE", p_probe_file, 1, 1);
	defprim("CLOSE", p_close, 1, 1);
	defprim("WRITE-BYTE", p_write_byte, 2, 2);
	defprim("READ-BYTE", p_read_byte, 1, 3);
	defprim("READ-LINE", p_read_line, 1, 3);
	defprim("%READ-FILE-FORMS", p_read_file_forms, 1, 1);
	defprim("%READ-SEQUENCE", p_read_sequence, 4, 4);
	defprim("%WRITE-SEQUENCE", p_write_sequence, 4, 4);
	defprim("FILE-POSITION", p_file_position, 1, 2);
	defprim("FILE-LENGTH", p_file_length, 1, 1);
	defprim("FORMAT", p_format, 2, -1);
	defprim("ERROR", p_error, 1, -1);
	defprim("WARN", p_warn, 1, -1);
	defprim("%SAY", p_say, 1, 1);
	defprim("%KIND", p_type_of_kind, 1, 1);
	defprim("%SETTING", p_setting, 1, 1);
	defprim("%GPU-SLOTS", p_gpu_slots, 0, 0);
	defprim("%GPU-PROBE", p_gpu_probe, 0, 1);
	defprim("%LOOP-PRICES", p_loop_prices, 1, 1);
	defprim("%PLAN-DEBUG", p_plan_debug, 0, 1);
	defprim("%CPU-PROBE", p_cpu_probe, 0, 0);
	defprim("%GPU-DISPATCH", p_gpu_dispatch, 8, 8);
	defprim("LOAD", p_load, 1, 1);
	{
		L so = intern("*STANDARD-OUTPUT*");
		SYM_VALUE(so) = std_output();
		SYM_FLAGS(so) |= SF_BOUND | SF_SPECIAL;
		S_STAR_STDOUT = so;
	}
	S_KW_KEY = intern(":KEY");
	S_KW_TEST = intern(":TEST");
	S_KW_TEST_NOT = intern(":TEST-NOT");
	S_KW_START = intern(":START");
	S_KW_END = intern(":END");
	S_KW_FROM_END = intern(":FROM-END");
	S_PCT_STRUCT_INCLUDE = intern("%STRUCT-INCLUDE");
	S_ENDP_SYM = intern("ENDP");
	S_CHAR_SYM = intern("CHARACTER");
	S_KW_INTERNAL = intern(":INTERNAL");
	S_KW_EXTERNAL = intern(":EXTERNAL");
	S_KW_INHERITED = intern(":INHERITED");
	{
		/* print.c: labels for what the printed object holds more than once */
		L pc = intern("*PRINT-CIRCLE*");
		SYM_VALUE(pc) = NIL;
		SYM_FLAGS(pc) |= SF_BOUND | SF_SPECIAL;
	}
	{
		/* print.c: an error for an object that does not read back */
		L pr = intern("*PRINT-READABLY*");
		SYM_VALUE(pr) = NIL;
		SYM_FLAGS(pr) |= SF_BOUND | SF_SPECIAL;
	}
}
