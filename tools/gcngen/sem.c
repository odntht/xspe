/* SPDX-License-Identifier: GPL-3.0-or-later */
/* sem.c: gcngen's reader of the opcodes' descriptions into semantic bodies (src/isa/gcn/gen/sem.lisp).
   AMD's "Sea Islands Series Instruction Set Architecture" Reference Guide, Revision 1.3 [AMDCI], chapter 13,
   gives most ALU opcodes a one-line C-like description, "D.u = S0.u + S1.u. SCC = carry out.": a destination,
   an expression over the sources (S0 S1 S2, D, SCC, VCC, SIMM16, K) typed by suffix (.u .i .f; .d for f64),
   then sentences for SCC and VCC. This reads that form into the core vocabulary (docs/norm.md, docs/float.md):
   values are u32 bit patterns, floats IEEE singles operated on by the core's primitives,
     (defgcnsem v_add_f32 32 (gcn-d (fadd :f32 :rne (gcn-s 0) (gcn-s 1))))
   with what a lane reads and writes as the GCN forms (src/isa/gcn/sem.lisp): (gcn-s i) source i, (gcn-d) the
   destination, (gcn-scc), (gcn-vcc) this lane's VCC bit, (gcn-simm16), (gcn-k) the literal; written by
   (gcn-d x), (gcn-set-scc x), (gcn-set-vcc x). A description this cannot read is listed in unread.lisp with why
   (the hand-written remainder, src/isa/gcn/README.md); a description the guide gets wrong is mended first
   (k_sem_errata, "Errata" G-7..).
   With sem_family("rdna") it reads AMD's '"RDNA 2" Instruction Set Architecture Reference Guide', 30 November
   2020 [RDNA2ISA], chapter 12's pseudo-code (gfx10.c gives it), which spells the types with their widths
   (.u32 .i32 .b32 .f32, .u24 and .i24 for the low 24 bits) and a compare's result as D[threadId]; the bodies
   are the same forms named rdna- (src/isa/rdna/sem.lisp), (defrdnasem v_add_nc_u32 32 (rdna-d ...)). The "RDNA 1.0"
   guide, 25 September 2020 [RDNA1ISA], is read the same way (its spelling is GCN's: .u .i .f, .u64 for the scalar
   unit's 64-bit operands). An RDNA scalar opcode of 64-bit operands reads each as one 64-bit value and wraps its
   results at 64 bits; a sentence after the result that reads D (SCC = (D.u != 0)) reads the result. */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sem.h"

/* errata of the descriptions: the opcode, what is read instead, why */
typedef struct { const char *name, *desc, *why; } SemErratum;
static const SemErratum k_sem_errata[] = {
    {"s_mov_b64", "D.u = S0.u.", "G-7: printed 'D/u = S0.u.'"},
    {"s_ashr_i32", "D.i = S0.i >> S1.u[4:0]. SCC = 1 if result is non-zero.",
     "G-8: printed 'signtext(S0.i)', a typo; an arithmetic shift of the signed source"},
    {"s_ashr_i64", "D.i = S0.i >> S1.u[5:0]. SCC = 1 if result is non-zero.", "G-8"},
    {"v_ldexp_f32", "D.f = ldexp(S0.f, S1.i).",
     "G-9: printed 'D.d = pow(S0.f, S1.i)'; chapter 12's V_LDEXP_F32: Result = S0.f * (2 ^ S1.i), a float 32"},
    {"v_madmk_f32", "D.f = S0.f * K + S1.f.", "G-10: VOP2 table (13.x) and chapter 12 agree; the literal after"},
    {"v_sin_f32", "D.f = sin(S0.f * PI2).",
     "G-11: chapter 12's V_SIN_F32: the input is normalised from radians by dividing by 2*PI"},
    {"v_cos_f32", "D.f = cos(S0.f * PI2).", "G-11: as V_SIN_F32 (chapter 12's V_COS_F32)"},
    {"v_floor_f32", "D.f = floor(S0.f).", "G-12: printed as an implementation (trunc, then a statement); floor"},
    {"v_ceil_f32", "D.f = ceil(S0.f).", "G-12: printed as an implementation; ceil"},
    {"v_trunc_f32", "D.f = trunc(S0.f).", "G-12: printed with prose after; trunc"},
    {"s_absdiff_i32", "D.i = abs(S0.i - S1.i). SCC = 1 if result is non-zero.",
     "G-16: chapter 13 prints '>>' for the minus of chapter 12 and of table 5.2"},
    {"s_cmpk_gt_i32", "SCC = (D.i > signext(SIMM16)).", "G-17: chapter 13 prints '!='; chapter 12 '>'"},
    {"s_cmpk_le_u32", "SCC = (D.u <= SIMM16).", "G-15: printed 'D.u = SCC = ...'; a compare writes no D"},
    {"v_mul_legacy_f32", "D.f = (S0.f == 0.0 || S1.f == 0.0) ? 0.0 : S0.f * S1.f.", "G-18: 'DX9 rules, 0.0*x = 0.0'"},
    {"v_mac_legacy_f32", "D.f = ((S0.f == 0.0 || S1.f == 0.0) ? 0.0 : S0.f * S1.f) + D.f.", "G-18"},
    {"v_mad_legacy_f32", "D.f = ((S0.f == 0.0 || S1.f == 0.0) ? 0.0 : S0.f * S1.f) + S2.f.", "G-18"},
    {"v_min_legacy_f32", "D.f = (S0.f < S1.f) ? S0.f : S1.f.",
     "G-19: 'DX9 rules for NaN' are chapter 12's If: a NaN on either side gives S1"},
    {"v_max_legacy_f32", "D.f = (S0.f >= S1.f) ? S0.f : S1.f.", "G-19"},
    {"v_med3_f32",
     "D.f = (isNaN(S0.f) || isNaN(S1.f) || isNaN(S2.f)) ? min(S0.f, S1.f, S2.f) : (max(S0.f, S1.f, S2.f) == S0.f) ? "
     "max(S1.f, S2.f) : (max(S0.f, S1.f, S2.f) == S1.f) ? max(S0.f, S2.f) : max(S0.f, S1.f).",
     "G-20: chapter 12 says what 'median' does with a NaN"},
    {"v_mad_i32_i24", "D.i = S0.i[23:0] * S1.i[23:0] + S2.i.", "G-21: chapter 13 leaves the [23:0] of chapter 12 out"},
    {"v_mad_u32_u24", "D.u = S0.u[23:0] * S1.u[23:0] + S2.u.", "G-21"},
    {"v_fma_f32", "D.f = fma(S0.f, S1.f, S2.f).", "G-22: printed as V_MAD_F32's sum; chapter 12: fused, one rounding"},
    {NULL, NULL, NULL}};

/* the RDNA 2 guide's errata (src/isa/rdna/README.md, "Errata"), each found by tests/isa/rdna/semgpu.lisp on the
   device */
static const SemErratum k_sem_errata_rdna[] = {
    {"v_alignbyte_b32", "D.u = ({S0,S1} >> (8*S2.u[1:0])) & 0xffffffff.",
     "R-4: printed 8*S2.u[4:0]; the device shifts by S2's low two bits' bytes (rdna_sem_gpu)"},
    {"s_abs_i32", "D.i = (S0.i < 0 ? -S0.i : S0.i); SCC = (D.i != 0).",
     "guide typo: printed S.i for S0.i"},
    {"v_rsq_f64", "D.d = 1.0 / sqrt(S0.d).",
     "guide typo: printed D.f16 = 1.0 / sqrt(S0.f16)"},
    {"v_log_f16", "D.f16 = log2(S0.f16).",
     "guide typo: printed S0.f for S0.f16"},
    {"v_subbrev_co_u32",
     "D.u = S1.u - S0.u - VCC[threadId]; VCC[threadId] = (S0.u + VCC[threadId] > S1.u ? 1 : 0).",
     "V-2: [VEGAISA] 12.7 prints S1.u + VCC[threadId] > S0.u, reversed from S1 - S0 - VCC"},
    {NULL, NULL, NULL}};

/* the compare family's U: the guide prints D.u = (!isNaN(S0) || !isNaN(S1)), O's negation is meant */
const char* sem_mend_compare(const char* op, const char* desc) {
    if (!strcmp(op, "U")) return "D.u = (isNaN(S0) || isNaN(S1))";
    return desc;
}

/* ---- the expression tree ---------------------------------------------------------------------------- */

enum { T_U, T_I, T_F, T_D, T_H, T_U16, T_I16 }; /* .u .i .f .d/.f64 .f16 .u16 .i16 */
typedef struct Node {
    int kind;    /* 'n' number, 'r' real, 'o' operand, 'b' binary, 'u' unary, 'c' cast, 'f' call, '?', '{' */
    int type;
    char op[32];    /* binary or unary operator, call name, cast type, operand name */
    long long num;
    double real;
    int hi, lo;    /* operand bits [hi:lo], -1 none */
    struct Node *a, *b, *c, *idx;
} Node;

static int rdna;    /* sem_family("rdna"): the RDNA guide's spelling, the rdna- forms */
/* an RDNA scalar opcode of 64-bit operands (_b64, _u64, _i64): its .u64 .b64 .i64 operands are read as one
   64-bit value each and its integer results wrap at 64 bits (the scalar unit's values: what the translator's walk
   evaluates, src/isel/rdnaspv.lisp). GCN's 64-bit opcodes are read the same way */
static int wide;
/* the description says "with round-toward-zero" */
static int rtz;
/* a sentence after the result that reads D: D is the result's form (SCC = (D.u != 0)) */
static int dsubst;
void sem_family(const char* f) { rdna = !strcmp(f, "rdna"); }

static char dexpr[4096];    /* the result's form: what 'result' in a sentence reads (reads are of the values before) */
static Node pool[4096];
static int npool;
static const char *src, *why;
static char whybuf[256];
static int dtype;    /* the destination's type: the type of an untyped operand */
static int nametype; /* the type the opcode's name gives (_f32 _i32 _u32), -1 none */

static Node* mk(int kind) {
    Node* n;
    if (npool >= (int)(sizeof pool / sizeof *pool)) {
        why = "too large";
        n = &pool[0];
    } else
        n = &pool[npool++];
    memset(n, 0, sizeof *n);
    n->kind = kind, n->hi = n->lo = -1;
    return n;
}

static void fail(const char* w) {
    if (!why) {
        snprintf(whybuf, sizeof whybuf, "%s", w);
        why = whybuf;
    }
}

static void ws(void) {
    while (*src == ' ') ++src;
}
static int eat(const char* t) {
    ws();
    if (!strncmp(src, t, strlen(t))) return src += strlen(t), 1;
    return 0;
}

static Node* expr(void);

static int width24;    /* the last suffix was .u24 or .i24: the operand's low 24 bits */

static int suffix(void) {
    width24 = 0;
    if (rdna && *src == '.' && strchr("uibf", src[1])) {
        /* the RDNA guide's widths: .u32 .i32 .b32 .f32, .u64 .i64 .b64 .f64, .u16 .i16 .b16 .f16 (_lo),
           .u24 .i24 (a multiply's 24-bit operands) */
        int w = 0, len = 2;
        while (isdigit((unsigned char)src[len])) w = w * 10 + (src[len++] - '0');
        if (len > 2 && (!isalnum((unsigned char)src[len]) || !strncmp(src + len, "_lo", 3))) {
            int t = src[1] == 'u' || src[1] == 'b' ? T_U : src[1] == 'i' ? T_I : T_F;
            if (!strncmp(src + len, "_lo", 3)) len += 3;
            if (w == 32 || (w == 24 && t != T_F)) {
                src += len;
                width24 = w == 24;
                return t;
            }
            if (w == 64) {
                src += len;
                return t == T_F ? T_D : t;
            }
            if (w == 16) {
                src += len;
                return t == T_F ? T_H : t == T_I ? T_I16 : T_U16;
            }
            fail("an operand of another width");
            src += len;
            return T_U;
        }
    }
    if (!strncmp(src, ".f16", 4)) return src += 4, rdna ? T_H : T_U;    /* a half's bits, in the low 16 */
    if (*src == '.' && strchr("uifd", src[1]) && !isalnum((unsigned char)src[2])) {
        int t = src[1] == 'u' ? T_U : src[1] == 'i' ? T_I : src[1] == 'f' ? T_F : T_D;
        src += 2;
        return t;
    }
    return -1;
}

static Node* primary(void) {
    Node* n;
    ws();
    if (eat("(")) {
        /* a cast: (float) (double) (int) (unsigned) (uint) (unorm) (snorm) */
        static const char* casts[] = {"float)", "int)", "unsigned)", "uint)", "unorm)", "snorm)", "double)",
                                      "float16)", "short)", "ushort)", NULL};
        int k;
        for (k = 0; casts[k]; ++k)
            if ((rdna || k < 6) && !strncmp(src, casts[k], strlen(casts[k]))) {
                src += strlen(casts[k]);
                n = mk('c');
                snprintf(n->op, sizeof n->op, "%.*s", (int)strlen(casts[k]) - 1, casts[k]);
                n->a = primary();
                n->type = k == 0 ? T_F : k == 1 ? T_I : k == 6 ? T_D : k == 7 ? T_H : k == 8 ? T_I16 : k == 9 ? T_U16 : T_U;
                return n;
            }
        n = expr();
        if (!eat(")")) fail("an unclosed parenthesis");
        return n;
    }
    if (eat("{")) {
        n = mk('{');
        n->a = expr();
        if (!eat(",")) fail("a {} without a second part");
        n->b = expr();
        if (!eat("}")) fail("an unclosed {}");
        n->type = T_U;
        return n;
    }
    if (isdigit((unsigned char)*src)) {
        char* e;
        if (src[0] == '0' && (src[1] == 'x' || src[1] == 'X')) {
            n = mk('n');
            n->num = strtoll(src, &e, 16);
        } else {
            double d = strtod(src, &e);
            const char* dot = strchr(src, '.');
            if (dot && dot < e && isdigit((unsigned char)dot[1])) {
                n = mk('r');
                n->real = d;
                n->type = (rdna && (dtype == T_D || dtype == T_H)) ? dtype : T_F;
                src = e;
                if (rdna && (*src == 'f' || *src == 'F')) ++src;
                return n;
            }
            n = mk('n');
            n->num = strtoll(src, &e, 10);
        }
        src = e;
        if (rdna) while (*src == 'U' || *src == 'u' || *src == 'L' || *src == 'l') ++src;
        n->type = -1;
        return n;
    }
    if (isalpha((unsigned char)*src) || *src == '_') {
        char name[32];
        int l = 0;
        while ((isalnum((unsigned char)*src) || *src == '_') && l < 31) name[l++] = *src++;
        name[l] = 0;
        ws();
        if (*src == '(') {
            ++src;
            n = mk('f');
            snprintf(n->op, sizeof n->op, "%s", name);
            n->a = expr();
            if (eat(",")) n->b = expr();
            if (eat(",")) n->c = expr();
            if (!eat(")")) fail("a call without its ')'");
            n->type = -1;
            if (rdna) {
                if (!strcmp(name, "sqrt") || !strcmp(name, "floor") || !strcmp(name, "ceil") ||
                    !strcmp(name, "trunc") || !strcmp(name, "round_nearest_even") || !strcmp(name, "log2") ||
                    !strcmp(name, "pow") || !strcmp(name, "sin") || !strcmp(name, "cos") || !strcmp(name, "ldexp"))
                    n->type = (n->a && (n->a->type == T_D || n->a->type == T_F || n->a->type == T_H)) ? n->a->type : dtype;
                else if (!strcmp(name, "flt16_to_flt32")) n->type = T_F;
                else if (!strcmp(name, "flt32_to_flt16")) n->type = T_H;
            }
            return n;
        }
        if (!strcmp(name, "S0") || !strcmp(name, "S1") || !strcmp(name, "S2") || !strcmp(name, "D") ||
            !strcmp(name, "SCC") || !strcmp(name, "VCC") || !strcmp(name, "SIMM16") || !strcmp(name, "K") ||
            !strcmp(name, "EXEC") || (rdna && !strcmp(name, "EXEC_LO"))) {
            n = mk('o');
            snprintf(n->op, sizeof n->op, "%s", !strcmp(name, "EXEC_LO") ? "EXEC" : name);
            n->type = suffix();
            if (width24) n->hi = 23, n->lo = 0;
            if (*src == '[' && isdigit((unsigned char)src[1])) {
                int hi, lo, used;
                if (rdna && n->type == T_H)
                    fail("packed half-word element index");
                else if (sscanf(src, "[%d:%d]%n", &hi, &lo, &used) == 2) {
                    if (hi < lo) fail("bits reversed ([0:31]: a bit reversal)");
                    n->hi = hi, n->lo = lo, src += used;
                } else if (sscanf(src, "[%d]%n", &hi, &used) == 1 && strcmp(name, "VCC") && strcmp(name, "S2"))
                    n->hi = n->lo = hi, src += used;
                else if (!strncmp(src, "[i]", 3))
                    src += 3, n->num = 1;
            } else if (!strncmp(src, "[i]", 3))
                src += 3, n->num = 1;
            else if (rdna && !strncmp(src, "[threadId]", 10))
                src += 10, n->num = 1;
            else if (rdna && *src == '[') {
                /* dynamic bit index: S0.u[S1.u[4:0]] (s_bitcmp0/1_b32/b64) */
                ++src;
                n->idx = expr();
                if (!eat("]")) fail("an unclosed '['");
            }
            if (!strcmp(name, "SCC") || !strcmp(name, "VCC")) n->type = T_U;
            /* RDNA's SIMM16[15:0] next to a .u32 operand is the field's bits, as the opcode's type reads them
               (S_CMPK_GT_U32: SCC = (S0.u32 > SIMM16[15:0]), unsigned); a signed one is written signext(...) */
            if (n->type < 0 && rdna && n->hi >= 0) n->type = nametype >= 0 ? nametype : T_U;
            /* a bare SIMM16 is the field's 16 bits as the opcode's name reads them: S_CMPK_GT_U32 compares unsigned */
            if (n->type < 0) n->type = (!strcmp(name, "SIMM16") && nametype != T_U) ? T_I : (nametype >= 0 ? nametype : dtype);
            if (!rdna && n->type == T_D) fail("a double (.d) operand: f64 is not modelled");
            return n;
        }
        if (!strcmp(name, "PI2")) {    /* 2 pi, as the errata spell it */
            n = mk('r');
            n->real = 6.283185307179586;
            n->type = T_F;
            return n;
        }
        {
            char w[sizeof whybuf];
            snprintf(w, sizeof w, "the name %s", name);
            fail(w);
        }
        return mk('n');
    }
    fail("an unknown token");
    return mk('n');
}

static Node* unary(void) {
    Node* n;
    ws();
    if (*src == '~' || *src == '!' || (*src == '-' && !isdigit((unsigned char)src[1]))) {
        n = mk('u');
        n->op[0] = *src++;
        n->a = unary();
        n->type = n->op[0] == '!' ? T_U : n->a->type;
        return n;
    }
    if (*src == '-') {    /* a negative literal */
        ++src;
        n = primary();
        n->num = -n->num, n->real = -n->real;
        return n;
    }
    return primary();
}

static int is_float_t(int t) { return t == T_F || t == T_D || t == T_H; }
static int is_signed_t(int t) { return t == T_I || t == T_I16; }
static const char* flt_fmt(int t) { return t == T_D ? ":f64" : t == T_H ? ":f16" : ":f32"; }
static int int_bits(int t) {
    if (rdna && (dtype == T_U || dtype == T_I) && (t == T_U16 || t == T_I16)) return wide ? 64 : 32;
    if (rdna && (dtype == T_U16 || dtype == T_I16)) return 16;
    return (t == T_U16 || t == T_I16) ? 16 : wide ? 64 : 32;
}

static int numtype(Node* a, Node* b) {
    int ta = a->type, tb = b ? b->type : -1;
    if (ta == T_D || tb == T_D) return T_D;
    if (ta == T_F || tb == T_F) return T_F;
    if (ta == T_H || tb == T_H) return T_H;
    if (ta == T_I16 || tb == T_I16) return T_I16;
    if (ta == T_U16 || tb == T_U16) return T_U16;
    if (ta == T_I || tb == T_I) return T_I;
    if (ta < 0 && tb < 0) return dtype;
    return T_U;
}

/* binary levels, lowest first: || && | ^ & == != < > <= >= <> << >> + - * / ** */
static const char* levels[][5] = {{"||", 0}, {"&&", 0}, {"|", 0}, {"^", 0}, {"&", 0}, {"==", "!=", 0},
                                  {"<=", ">=", "<>", "<", ">"}, {"<<", ">>", 0}, {"+", "-", 0}, {"*", "/", 0},
                                  {"**", 0}};
#define NLEVELS ((int)(sizeof levels / sizeof *levels))

static Node* binary(int lv) {
    Node* l;
    if (lv == NLEVELS) return unary();
    l = binary(lv + 1);
    for (;;) {
        int k, hit = -1;
        ws();
        for (k = 0; k < 5 && levels[lv][k]; ++k) {
            size_t len = strlen(levels[lv][k]);
            if (lv == NLEVELS - 1 && !rdna) continue; /* ** only for RDNA */
            if (!strncmp(src, levels[lv][k], len)) {
                /* '|' is not '||', '&' not '&&', '<' not '<<' or '<=', '*' not '**' */
                if (len == 1 && (src[1] == src[0] || src[1] == '=' || (src[0] == '<' && src[1] == '>'))) continue;
                hit = k;
                break;
            }
        }
        if (hit < 0) return l;
        {
            Node* n = mk('b');
            snprintf(n->op, sizeof n->op, "%s", levels[lv][hit]);
            src += strlen(levels[lv][hit]);
            n->a = l;
            n->b = binary(lv + 1);
            n->type = lv <= 1 || (lv >= 5 && lv <= 6) ? T_U : numtype(n->a, n->b);
            if (lv == 7) n->type = n->a->type < 0 ? dtype : n->a->type;
            l = n;
        }
    }
}

static Node* expr(void) {
    Node* c = binary(0);
    ws();
    if (*src == '?') {
        Node* n = mk('?');
        ++src;
        n->a = c;
        n->b = expr();
        if (!eat(":")) fail("a ?: without its ':'");
        n->c = expr();
        n->type = numtype(n->b, n->c);
        return n;
    }
    return c;
}

/* ---- Lisp ------------------------------------------------------------------------------------------- */

static char obuf[8192];
static size_t olen;
static void put(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
#include <stdarg.h>
static void put(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    if (olen < sizeof obuf) olen += (size_t)vsnprintf(obuf + olen, sizeof obuf - olen, fmt, ap);
    va_end(ap);
}

static void lisp(Node* n, int want);

/* an integer read signed: (sext W x) */
static void lisp_signed(Node* n) {
    int w = n->type == T_I16 ? 16 : wide ? 64 : 32;
    put("(sext %d ", w);
    lisp(n, n->type == T_I16 ? T_I16 : T_I);
    put(")");
}

static void lisp_int2(const char* fmt, Node* a, Node* b, int sgn) {
    /* fmt has two %s: the operands */
    const char* p;
    for (p = fmt; *p; ++p) {
        if (p[0] == '%' && p[1] == 's') {
            Node* x = a;
            a = b;
            if (sgn) lisp_signed(x);
            else lisp(x, T_U);
            ++p;
        } else
            put("%c", *p);
    }
}

static int is_real(Node* n, double v) {
    return (n->kind == 'r' && n->real == v) || (n->kind == 'n' && n->num == (long long)v && v == (long long)v);
}

static void lisp_float_cmp(const char* op, Node* a, Node* b, int ft) {
    const char* f = flt_fmt(ft);
    if (!strcmp(op, "<")) put("(flt %s ", f), lisp(a, ft), put(" "), lisp(b, ft), put(")");
    else if (!strcmp(op, ">")) put("(flt %s ", f), lisp(b, ft), put(" "), lisp(a, ft), put(")");
    else if (!strcmp(op, "<=")) put("(fle %s ", f), lisp(a, ft), put(" "), lisp(b, ft), put(")");
    else if (!strcmp(op, ">=")) put("(fle %s ", f), lisp(b, ft), put(" "), lisp(a, ft), put(")");
    else if (!strcmp(op, "==")) put("(feq %s ", f), lisp(a, ft), put(" "), lisp(b, ft), put(")");
    else if (!strcmp(op, "!=")) put("(logxor 1 (feq %s ", f), lisp(a, ft), put(" "), lisp(b, ft), put("))");
    else /* <>: ordered and not equal */
        put("(logior (flt %s ", f), lisp(a, ft), put(" "), lisp(b, ft), put(") (flt %s ", f), lisp(b, ft), put(" "),
            lisp(a, ft), put("))");
}

static void lisp(Node* n, int want) {
    switch (n->kind) {
    case 'n':
        if (is_float_t(want)) put("(fconst %s %lld.0)", flt_fmt(want), n->num);
        else put("%lld", n->num < 0 ? (n->num & (wide ? -1ll : 0xFFFFFFFFll)) : n->num);
        return;
    case 'r':
        put("(fconst %s %.17g%s)", flt_fmt(is_float_t(want) ? want : (is_float_t(dtype) ? dtype : T_F)), n->real,
            n->real == (long long)n->real ? ".0" : "");
        return;
    case 'o': {
        char base[sizeof dexpr];
        if (!strcmp(n->op, "D") && dsubst) snprintf(base, sizeof base, "%s", dexpr);
        else if (!strcmp(n->op, "D")) snprintf(base, sizeof base, "(gcn-d)");
        else if (n->op[0] == 'S' && n->op[1] != 'C' && n->op[1] != 'I') snprintf(base, sizeof base, "(gcn-s %c)", n->op[1]);
        else if (!strcmp(n->op, "SCC")) snprintf(base, sizeof base, "(gcn-scc)");
        else if (!strcmp(n->op, "VCC")) snprintf(base, sizeof base, "(gcn-vcc)");
        else if (!strcmp(n->op, "EXEC")) snprintf(base, sizeof base, "(gcn-exec)");
        else if (!strcmp(n->op, "SIMM16")) snprintf(base, sizeof base, "(gcn-simm16)");
        else snprintf(base, sizeof base, "(gcn-k)");
        if (n->num == 1 && strcmp(n->op, "VCC")) {
            put("(gcn-lane %s)", base);    /* S2[i]: this lane's bit of a lane mask */
            return;
        }
        if (n->idx) {
            put("(logand 1 (ash %s (- ", base);
            lisp(n->idx, T_U);
            put(")))");
            return;
        }
        if (n->hi >= 0) {
            if (is_signed_t(n->type) && want != T_U && want != T_U16)
                put("(sext %d (ldb (byte %d %d) %s))", n->hi - n->lo + 1, n->hi - n->lo + 1, n->lo, base);
            else put("(ldb (byte %d %d) %s)", n->hi - n->lo + 1, n->lo, base);
        } else if (rdna && (n->type == T_H || n->type == T_U16 || n->type == T_I16))
            put("(ldb (byte 16 0) %s)", base);
        else
            put("%s", base);
        return;
    }
    case 'u':
        if (n->op[0] == '!') put("(logxor 1 "), lisp(n->a, T_U), put(")");
        else if (n->op[0] == '~') put("(wrap %d (lognot ", int_bits(n->type)), lisp(n->a, T_U), put("))");
        else if (is_float_t(n->a->type)) put("(fneg %s ", flt_fmt(n->a->type)), lisp(n->a, n->a->type), put(")");
        else put("(wrap %d (- ", int_bits(n->type)), lisp(n->a, T_U), put("))");
        return;
    case 'c': {
        int st = n->a->type < 0 ? dtype : n->a->type;
        if (!strcmp(n->op, "float") || !strcmp(n->op, "double") || !strcmp(n->op, "float16")) {
            int dt = !strcmp(n->op, "double") ? T_D : !strcmp(n->op, "float16") ? T_H : T_F;
            if (is_float_t(st)) {
                put("(fcvt %s %s :rne ", flt_fmt(dt), flt_fmt(st));
                lisp(n->a, st);
                put(")");
            } else if (is_signed_t(st)) {
                put("(int-to-f %s :rne ", flt_fmt(dt));
                lisp_signed(n->a);
                put(")");
            } else {
                put("(int-to-f %s :rne ", flt_fmt(dt));
                lisp(n->a, T_U);
                put(")");
            }
        } else if (!strcmp(n->op, "int"))
            put("(wrap 32 (fcvt-to-int %s :rtz ", flt_fmt(st)), lisp(n->a, st), put(" -2147483648 2147483647))");
        else if (!strcmp(n->op, "unsigned") || !strcmp(n->op, "uint"))
            put("(fcvt-to-int %s :rtz ", flt_fmt(st)), lisp(n->a, st), put(" 0 4294967295)");
        else if (!strcmp(n->op, "short"))
            put("(wrap 16 (fcvt-to-int %s :rtz ", flt_fmt(st)), lisp(n->a, st), put(" -32768 32767))");
        else if (!strcmp(n->op, "ushort"))
            put("(fcvt-to-int %s :rtz ", flt_fmt(st)), lisp(n->a, st), put(" 0 65535)");
        else
            fail("a normalising cast ((unorm), (snorm))");
        return;
    }
    case '?':
        put("(if (/= "), lisp(n->a, T_U), put(" 0) "), lisp(n->b, n->type), put(" "), lisp(n->c, n->type), put(")");
        return;
    case '{':
        if (rdna) { /* RDNA's {S0, S1}: 64-bit concat, or {S1[15:0], S0[15:0]} 32-bit pack */
            int sh = (n->b->kind == 'o' && n->b->hi >= 0) ? (n->b->hi - n->b->lo + 1) : 32;
            put("(logior (ash "), lisp(n->a, T_U), put(" %d) ", sh), lisp(n->b, T_U), put(")");
        } else if (n->a->kind == 'o' && n->a->hi < 0)
            fail("a pair {S0,S1} of whole operands: 64 bits (hand-written)");
        else
            put("(logior (ash (ldb (byte 16 0) "), lisp(n->a, T_U), put(") 16) (ldb (byte 16 0) "), lisp(n->b, T_U),
                put("))");
        return;
    case 'f': {
        const char* f = n->op;
        int t = n->a ? (n->a->type < 0 ? dtype : n->a->type) : dtype;
        int ft = is_float_t(t) ? t : (is_float_t(dtype) ? dtype : T_F);
        if (!strcmp(f, "min") || !strcmp(f, "max") || !strcmp(f, "median")) {
            int is3 = n->c != NULL;
            if (is_float_t(t)) {
                const char* g = !strcmp(f, "min") ? "fminnum" : "fmaxnum";
                const char* ff = flt_fmt(ft);
                if (!strcmp(f, "median")) {
                    /* median(a, b, c) = max(min(a, b), min(max(a, b), c)) */
                    put("(fmaxnum %s (fminnum %s ", ff, ff), lisp(n->a, ft), put(" "), lisp(n->b, ft),
                        put(") (fminnum %s (fmaxnum %s ", ff, ff), lisp(n->a, ft), put(" "), lisp(n->b, ft), put(") "),
                        lisp(n->c, ft), put("))");
                } else if (is3)
                    put("(%s %s (%s %s ", g, ff, g, ff), lisp(n->a, ft), put(" "), lisp(n->b, ft), put(") "),
                        lisp(n->c, ft), put(")");
                else
                    put("(%s %s ", g, ff), lisp(n->a, ft), put(" "), lisp(n->b, ft), put(")");
            } else {
                const char* g = !strcmp(f, "min") ? "min" : "max";
                int s = is_signed_t(t), bw = int_bits(t);
                if (!strcmp(f, "median")) {
                    put("(wrap %d (max (min ", bw), lisp_int2("%s %s", n->a, n->b, s),
                        put(") (min (max "), lisp_int2("%s %s", n->a, n->b, s), put(") "),
                        s ? lisp_signed(n->c) : lisp(n->c, T_U), put(")))");
                } else if (is3)
                    put("(wrap %d (%s ", bw, g), lisp_int2("%s %s", n->a, n->b, s), put(" "),
                        s ? lisp_signed(n->c) : lisp(n->c, T_U), put("))");
                else
                    put("(wrap %d (%s ", bw, g), lisp_int2("%s %s", n->a, n->b, s), put("))");
            }
        } else if (!strcmp(f, "sqrt"))
            put("(fsqrt %s :rne ", flt_fmt(ft)), lisp(n->a, ft), put(")");
        else if (!strcmp(f, "trunc"))
            put("(fround-int %s :rtz ", flt_fmt(ft)), lisp(n->a, ft), put(")");
        else if (!strcmp(f, "floor"))
            put("(fround-int %s :rdn ", flt_fmt(ft)), lisp(n->a, ft), put(")");
        else if (!strcmp(f, "ceil"))
            put("(fround-int %s :rup ", flt_fmt(ft)), lisp(n->a, ft), put(")");
        else if (!strcmp(f, "round_nearest_even"))
            put("(fround-int %s :rne ", flt_fmt(ft)), lisp(n->a, ft), put(")");
        else if (!strcmp(f, "log2"))
            put("(gcn-log2 "), lisp(n->a, ft), put(")");
        else if (!strcmp(f, "pow") && is_real(n->a, 2.0))
            put("(gcn-exp2 "), lisp(n->b, ft), put(")");
        else if (!strcmp(f, "sin") || !strcmp(f, "cos"))
            put("(gcn-%s ", f), lisp(n->a, ft), put(")");
        else if (!strcmp(f, "ldexp"))
            put("(gcn-ldexp "), lisp(n->a, ft), put(" "), lisp(n->b, T_I), put(")");
        else if (!strcmp(f, "abs"))
            put("(wrap %d (abs ", int_bits(t)), lisp_signed(n->a), put("))");
        else if (!strcmp(f, "isNaN") || (rdna && !strcmp(f, "isNan")))
            put("(funord %s ", flt_fmt(ft)), lisp(n->a, ft), put(" "), lisp(n->a, ft), put(")");
        else if (!strcmp(f, "signext") && n->a->kind == 'o' && !strcmp(n->a->op, "SIMM16"))
            put("(wrap 32 (sext 16 (gcn-simm16)))");
        else if (!strcmp(f, "signext") && n->a->kind == 'o' && n->a->hi >= 0) {
            int sw = n->a->hi - n->a->lo + 1;
            if (rdna) {
                if (want == 99) {
                    put("(sext %d ", sw);
                    lisp(n->a, T_U);
                    put(")");
                } else {
                    put("(wrap %d (sext %d ", int_bits(dtype), sw);
                    lisp(n->a, T_U);
                    put("))");
                }
            } else {
                put("(wrap 32 (sext %d (ldb (byte %d %d) ", sw, sw, n->a->lo);
                lisp(n->a, T_U);
                put(")))");
            }
        } else if (rdna && !strcmp(f, "signext") && n->a->kind == 'o') {
            int sw = int_bits(n->a->type);
            put("(sext %d ", sw);
            lisp(n->a, T_U);
            put(")");
        } else if (!strcmp(f, "UINT2FLT"))
            put("(int-to-f :f32 :rne "), lisp(n->a, T_U), put(")");
        else if (!strcmp(f, "fma") && n->b && n->c)
            put("(ffma %s :rne ", flt_fmt(ft)), lisp(n->a, ft), put(" "), lisp(n->b, ft), put(" "), lisp(n->c, ft), put(")");
        else if (!strcmp(f, "flt32_to_flt16"))
            /* toward zero where the description says so (v_cvt_pkrtz_f16_f32), else by the mode: to nearest */
            put("(fcvt :f16 :f32 %s ", rdna || rtz ? ":rtz" : ":rne"), lisp(n->a, T_F), put(")");
        else if (!strcmp(f, "flt16_to_flt32")) {
            if (rdna && n->a->type == T_H)
                put("(fcvt :f32 :f16 :rne "), lisp(n->a, T_H), put(")");
            else
                put("(fcvt :f32 :f16 :rne (ldb (byte 16 0) "), lisp(n->a, T_U), put("))");
        } else if (rdna && !strcmp(f, "flt16_to_int16"))
            put("(wrap 16 (fcvt-to-int :f16 :rtz "), lisp(n->a, T_H), put(" -32768 32767))");
        else if (rdna && !strcmp(f, "flt16_to_uint16"))
            put("(fcvt-to-int :f16 :rtz "), lisp(n->a, T_H), put(" 0 65535)");
        else if (rdna && !strcmp(f, "int16_to_flt16"))
            put("(int-to-f :f16 :rne (sext 16 "), lisp(n->a, T_U), put("))");
        else if (rdna && !strcmp(f, "uint16_to_flt16"))
            put("(int-to-f :f16 :rne (ldb (byte 16 0) "), lisp(n->a, T_U), put("))");
        else if (!strcmp(f, "CountOneBits"))
            put("(popcnt %d ", !rdna && wide ? 64 : 32), lisp(n->a, T_U), put(")");
        else {
            char w[64];
            snprintf(w, sizeof w, "the function %s", f);
            fail(w);
        }
        return;
    }
    case 'b': {
        const char* op = n->op;
        int t = numtype(n->a, n->b);
        int bw = int_bits(t);
        if (rdna && !strcmp(op, "*") && n->b->kind == 'b' && !strcmp(n->b->op, "**") && is_real(n->b->a, 2.0)) {
            /* S0.f * (2 ** S1.i): ldexp */
            put("(gcn-ldexp "), lisp(n->a, is_float_t(n->a->type) ? n->a->type : dtype), put(" "),
                lisp_signed(n->b->b), put(")");
            return;
        }
        if (!strcmp(op, "||")) put("(logior "), lisp(n->a, T_U), put(" "), lisp(n->b, T_U), put(")");
        else if (!strcmp(op, "&&")) put("(logand "), lisp(n->a, T_U), put(" "), lisp(n->b, T_U), put(")");
        else if (!strcmp(op, "&")) lisp_int2("(logand %s %s)", n->a, n->b, 0);
        else if (!strcmp(op, "|")) lisp_int2("(logior %s %s)", n->a, n->b, 0);
        else if (!strcmp(op, "^")) lisp_int2("(logxor %s %s)", n->a, n->b, 0);
        else if (!strcmp(op, "<<")) {
            put("(wrap %d (ash ", bw), lisp(n->a, T_U), put(" "), lisp(n->b, T_U), put("))");
        } else if (!strcmp(op, ">>") && n->a->kind == 'b' && !strcmp(n->a->op, "*") && n->b->kind == 'n' &&
                   n->b->num == 32) {
            /* (S0 * S1) >> 32: the high word of the 64-bit product, not of the product wrapped to 32 bits */
            if (n->a->type == T_I)
                put("(wrap 32 (ash (* "), lisp_signed(n->a->a), put(" "), lisp_signed(n->a->b), put(") (- 32)))");
            else
                put("(ash (* "), lisp(n->a->a, T_U), put(" "), lisp(n->a->b, T_U), put(") (- 32))");
        } else if (!strcmp(op, ">>")) {
            if (is_signed_t(n->a->type) || (n->a->kind == 'f' && !strcmp(n->a->op, "signext"))) {
                put("(wrap %d (ash ", bw);
                if (n->a->kind == 'f' && !strcmp(n->a->op, "signext")) lisp(n->a, 99);
                else lisp_signed(n->a);
                put(" (- "), lisp(n->b, T_U), put(")))");
            } else
                lisp_int2("(ash %s (- %s))", n->a, n->b, 0);
        } else if (is_float_t(t)) {
            const char* ff = flt_fmt(t);
            if (!strcmp(op, "+")) put("(fadd %s :rne ", ff), lisp(n->a, t), put(" "), lisp(n->b, t), put(")");
            else if (!strcmp(op, "-")) put("(fsub %s :rne ", ff), lisp(n->a, t), put(" "), lisp(n->b, t), put(")");
            else if (!strcmp(op, "*")) put("(fmul %s :rne ", ff), lisp(n->a, t), put(" "), lisp(n->b, t), put(")");
            else if (!strcmp(op, "/")) put("(fdiv %s :rne ", ff), lisp(n->a, t), put(" "), lisp(n->b, t), put(")");
            else lisp_float_cmp(op, n->a, n->b, t);
        } else {
            int s = is_signed_t(t);
            if (!strcmp(op, "+")) {
                put("(wrap %d (+ ", bw), lisp(n->a, T_U), put(" "), lisp(n->b, T_U), put("))");
            } else if (!strcmp(op, "-")) {
                put("(wrap %d (- ", bw), lisp(n->a, T_U), put(" "), lisp(n->b, T_U), put("))");
            } else if (!strcmp(op, "*")) {
                put("(wrap %d (* ", bw), lisp_int2("%s %s", n->a, n->b, s), put("))");
            } else if (!strcmp(op, "/")) fail("an integer division");
            else if (!strcmp(op, "==")) lisp_int2("(b2i (= %s %s))", n->a, n->b, 0);
            else if (!strcmp(op, "!=")) lisp_int2("(b2i (/= %s %s))", n->a, n->b, 0);
            else if (!strcmp(op, "<>")) lisp_int2("(b2i (/= %s %s))", n->a, n->b, 0);
            else {
                char f[32];
                snprintf(f, sizeof f, "(b2i (%s %%s %%s))", op);
                lisp_int2(f, n->a, n->b, s);
            }
        }
        return;
    }
    }
}

/* the operands of the D expression's top addition or subtraction, for 'carry out' and 'overflow' */
static Node* top;

/* ---- one description --------------------------------------------------------------------------------- */

static int ends_with(const char* s, const char* t) {
    size_t a = strlen(s), b = strlen(t);
    return a >= b && !strcmp(s + a - b, t);
}

static int type_of_name(const char* name) {
    if (rdna) {
        if (ends_with(name, "_f64")) return T_D;
        if (ends_with(name, "_f16") && !strstr(name, "_f32_f16") && !strstr(name, "_f16_f32")) return T_H;
        if (ends_with(name, "_i16") && !strstr(name, "_i32_i16")) return T_I16;
        if ((ends_with(name, "_u16") || ends_with(name, "_b16")) && !strstr(name, "_b32_b16")) return T_U16;
        if (ends_with(name, "_i64")) return T_I;
        if (ends_with(name, "_u64")) return T_U;
    }
    if (ends_with(name, "_f32")) return T_F;
    if (ends_with(name, "_i32")) return T_I;
    if (ends_with(name, "_u32")) return T_U;
    return -1;
}

/* the definition of NAME's body (obuf): the GCN forms' names, or with sem_family("rdna") the RDNA ones */
static void emit_def(FILE* o, const char* name, int width) {
    const char* p;
    if (!rdna) {
        fprintf(o, "(defgcnsem %s %d\n  %s)\n", name, width, obuf);
        return;
    }
    fprintf(o, "(defrdnasem %s %d\n  ", name, width);
    for (p = obuf; *p; ++p) {
        if (!strncmp(p, "(gcn-", 5)) fputs("(rdna-", o), p += 4;
        else fputc(*p, o);
    }
    fputs(")\n", o);
}

/* NAME's description DESC -> 1 with its body written to OUT, or 0 with why (sem_why) */
static char why_out[300];
const char* sem_why(void) { return why_out; }

int sem_read(FILE* o, const char* name, const char* fmt, const char* desc_in) {
    char desc[512], *p;
    const char* d = desc_in;
    int k, width = 32;
    olen = 0;
    obuf[0] = 0;
    why = NULL;
    npool = 0;
    for (k = 0; !rdna && k_sem_errata[k].name; ++k)
        if (!strcmp(k_sem_errata[k].name, name)) d = k_sem_errata[k].desc;
    for (k = 0; rdna && k_sem_errata_rdna[k].name; ++k)
        if (!strcmp(k_sem_errata_rdna[k].name, name)) d = k_sem_errata_rdna[k].desc;
    while (*d == ' ' || *d == '=') ++d;
    snprintf(desc, sizeof desc, "%s", d);
    wide = ends_with(name, "_b64") || (rdna && (ends_with(name, "_u64") || ends_with(name, "_i64")));
    rtz = strstr(desc, "round-toward-zero") != NULL;
    dsubst = 0;
    /* what the guide adds after a description: a page footer, prose */
    if ((p = strstr(desc, "Vector ALU instructions"))) *p = 0;
    if ((p = strstr(desc, "Scalar ALU"))) *p = 0;
    if (!rdna && !wide && (ends_with(name, "_f64") || ends_with(name, "_i64") || ends_with(name, "_u64") ||
                           strstr(name, "_f64_") || strstr(name, "_x2"))) {
        snprintf(why_out, sizeof why_out, "64-bit operands (f64, i64, u64): not modelled in the lanes yet");
        return 0;
    }
    if (rdna && (ends_with(name, "_f64") || strstr(name, "_f64_") || wide))
        width = 64;
    else if (rdna && (ends_with(name, "_f16") || ends_with(name, "_i16") || ends_with(name, "_u16") ||
                      ends_with(name, "_b16")) &&
             !strstr(name, "_b32_b16") && !strstr(name, "_i32_i16") && !strstr(name, "_u32_u16") &&
             !strstr(name, "_f32_f16") && !strstr(name, "_i16_f32") && !strstr(name, "_u16_f32") &&
             !strstr(name, "_u16_u32") && !strstr(name, "_i16_i32") && !strstr(name, "_pk_"))
        width = 16;
    else if (ends_with(name, "_b64") || wide)
        width = 64;
    nametype = type_of_name(name);
    /* the hand-written (src/isa/gcn/sem.lisp): where the guide's formula is not the hardware's */
    if (!strcmp(name, "v_bfe_i32") || !strcmp(name, "s_bfe_i32") || !strcmp(name, "s_bfe_i64")) {
        snprintf(why_out, sizeof why_out, "G-14: the guide's formula does not sign-extend the field (hand-written)");
        return 0;
    }
    if (!strcmp(name, "v_rsq_legacy_f32")) {
        snprintf(why_out, sizeof why_out, "G-23: chapter 12: 'rsq_legacy(+/-0)=+0', which the formula does not say (hand-written)");
        return 0;
    }
    /* a description whose formula follows a sentence of prose: 'Bit field extract. ... D.u = ...' */
    if (strncmp(desc, "D", 1) && strncmp(desc, "SCC", 3) && strncmp(desc, "if", 2)) {
        char* at = strstr(desc, ". D.");
        if (at && at[4] && strchr("uif", at[4]) && at[5] == ' ') memmove(desc, at + 2, strlen(at + 2) + 1);
    }
    src = desc;
    ws();
    /* SCC = expr: the scalar compares (s_cmp_*, s_cmpk_*, whose closing parenthesis the guide leaves out: G-13) */
    if (!strncmp(src, "SCC = ", 6)) {
        int open = 0;
        const char* q;
        Node* e;
        for (q = src; *q; ++q) open += *q == '(' ? 1 : *q == ')' ? -1 : 0;
        if (open == 1) {
            p = desc + strlen(desc);
            while (p > desc && (p[-1] == '.' || p[-1] == ' ')) --p;
            if ((size_t)(p - desc) + 2 < sizeof desc) p[0] = ')', p[1] = 0;
        }
        src += 6;
        dtype = nametype >= 0 ? nametype : T_U;
        e = expr();
        put("(gcn-set-scc ");
        lisp(e, T_U);
        put(")");
        if (why) {
            snprintf(why_out, sizeof why_out, "%s", why);
            return 0;
        }
        emit_def(o, name, width);
        return 1;
    }
    /* if (SCC) [then] D.t = expr; [else NOP | endif]: s_cmov, s_cmovk */
    if (!strncmp(src, "if (SCC) ", 9) || !strncmp(src, "if(SCC) ", 8)) {
        Node* e;
        src = strchr(src, ')') + 1;
        ws();
        if (rdna && !strncmp(src, "then", 4) && !isalnum((unsigned char)src[4])) {
            src += 4;
            ws();
        }
        if (*src != 'D') {
            snprintf(why_out, sizeof why_out, "an if without 'D ='");
            return 0;
        }
        ++src;
        dtype = suffix();
        if (dtype < 0) dtype = T_U;
        if (!eat("=")) fail("an if without 'D ='");
        e = expr();
        put("(gcn-d (if (/= (gcn-scc) 0) ");
        lisp(e, dtype);
        put(" (gcn-d)))");
        if (why) {
            snprintf(why_out, sizeof why_out, "%s", why);
            return 0;
        }
        emit_def(o, name, width);
        return 1;
    }
    /* RDNA's V_CMPX rows: EXEC[threadId] = expr, this lane's bit of EXEC alone ([RDNA1ISA] 6.2.2: "All V_CMPX
       instructions write the result of their comparison (one bit per thread) the EXEC mask"; 1.2's changes:
       "V_CMPX writes only EXEC, not also an SGPR"). The compare's operands are the name's type */
    if (rdna && !strncmp(src, "EXEC[threadId]", 14)) {
        Node* e;
        int also_d = 0;
        src += 14;
        ws();
        if (*src != '=' || src[1] == '=') {
            snprintf(why_out, sizeof why_out, "no 'EXEC[threadId] = ' form");
            return 0;
        }
        ++src;
        ws();
        if (!strncmp(src, "D.u64[threadId]", 15)) {
            src += 15;
            ws();
            if (*src == '=' && src[1] != '=') { ++src; also_d = 1; }
        }
        e = expr();
        ws();
        while (*src == '.' || *src == ' ') ++src;
        if (*src && !why) fail("a statement after the result");
        if (also_d) {
            put("(gcn-d ");
            lisp(e, T_U);
            put(") ");
        }
        put("(gcn-set-exec ");
        lisp(e, T_U);
        put(")");
        if (why) {
            snprintf(why_out, sizeof why_out, "%s", why);
            return 0;
        }
        emit_def(o, name, width);
        return 1;
    }
    /* the destination: D.t, or D for a packed result */
    if (strncmp(src, "D", 1) || isalnum((unsigned char)src[1])) {
        snprintf(why_out, sizeof why_out, "prose, no 'D = ' form");
        return 0;
    }
    ++src;
    /* RDNA's compares: D[threadId], this lane's bit of the destination mask (VCC, or VOP3's SDST) */
    int cmp_dst = 0;
    if (rdna && !strncmp(src, "[threadId]", 10)) {
        src += 10;
        cmp_dst = 1;
    }
    dtype = suffix();
    if (rdna && !cmp_dst && !strncmp(src, "[threadId]", 10)) {
        src += 10;
        cmp_dst = 1;
    }
    /* RDNA's D.u[31:0] / D.u[15:0] / D.i[15:0] */
    if (rdna && *src == '[' && isdigit((unsigned char)src[1])) {
        int hi, lo, used;
        if (sscanf(src, "[%d:%d]%n", &hi, &lo, &used) == 2 && lo == 0 && (hi == 31 || hi == 15)) {
            src += used;
            if (hi == 15 && dtype == T_I) dtype = T_I16;
            else if (hi == 15 && dtype == T_U) dtype = T_U16;
        }
    }
    if (dtype < 0) dtype = nametype >= 0 ? nametype : T_U;
    if (!rdna && dtype == T_D) {
        snprintf(why_out, sizeof why_out, "a double (.d) result: f64 is not modelled");
        return 0;
    }
    ws();
    if (*src != '=' || src[1] == '=') {
        snprintf(why_out, sizeof why_out, "no 'D = ' form");
        return 0;
    }
    ++src;
    {
        Node* e = expr();
        const char* rest;
        top = e;
        ws();
        rest = src;
        put("(gcn-d ");
        {
            size_t at = olen;
            lisp(e, cmp_dst ? T_U : dtype);
            snprintf(dexpr, sizeof dexpr, "%.*s", (int)(olen - at), obuf + at);
        }
        put(")");
        /* the sentences after: SCC and VCC */
        while (!why && *rest) {
            while (*rest == '.' || *rest == ';' || *rest == ',' || *rest == ' ') ++rest;
            if (!*rest) break;
            if (!strncmp(rest, "SCC = carry out", 15) || !strncmp(rest, "SCC = carry-out", 15) ||
                !strncmp(rest, "VCC=carry-out", 13) || !strncmp(rest, "VCC = carry-out", 15)) {
                int vcc = rest[0] == 'V';
                if (top->kind != 'b' || (strcmp(top->op, "+") && strcmp(top->op, "-"))) {
                    fail("a carry of a result that is not a sum");
                    break;
                }
                put(vcc ? " (gcn-set-vcc " : " (gcn-set-scc ");
                /* a + b [+ cin] or a - b [- bin]: the carry (borrow) out of 32 bits */
                if (top->a->kind == 'b' && !strcmp(top->a->op, top->op)) {
                    put(top->op[0] == '+' ? "(carry-out 32 " : "(borrow-out 32 ");
                    lisp(top->a->a, T_U), put(" "), lisp(top->a->b, T_U), put(" "), lisp(top->b, T_U), put("))");
                } else {
                    put(top->op[0] == '+' ? "(carry-out 32 " : "(borrow-out 32 ");
                    lisp(top->a, T_U), put(" "), lisp(top->b, T_U), put("))");
                }
                rest = strchr(rest, ')') && vcc ? strchr(rest, ')') + 1 : rest + 15;
                if (!vcc) rest = strchr(rest, '.') ? strchr(rest, '.') : rest + strlen(rest);
            } else if (!strncmp(rest, "SCC = overflow", 14)) {
                if (top->kind != 'b' || (strcmp(top->op, "+") && strcmp(top->op, "-"))) {
                    fail("an overflow of a result that is not a sum");
                    break;
                }
                put(" (gcn-set-scc (%s 32 ", top->op[0] == '+' ? "add-overflow" : "sub-overflow");
                lisp(top->a, T_U), put(" "), lisp(top->b, T_U), put("))");
                rest += 14;
            } else if (!strncmp(rest, "SCC = 1 if result is non-zero", 29) ||
                       !strncmp(rest, "SCC=1 if result is non-zero", 27) ||
                       !strncmp(rest, "SCC = 1 if result non-zero", 26)) {
                put(" (gcn-set-scc (b2i (/= %s 0)))", dexpr);
                rest = strstr(rest, "zero") + 4;
            } else if (rdna && !strncmp(rest, "SCC = (D != 0)", 14)) {
                put(" (gcn-set-scc (b2i (/= %s 0)))", dexpr); /* RDNA's spelling of the GCN sentence above */
                rest += 14;
            } else if (rdna && (!strncmp(rest, "SCC = ", 6) || !strncmp(rest, "VCC = ", 6) ||
                                !strncmp(rest, "VCC[threadId] = ", 16))) {
                /* RDNA's SCC/VCC sentences: carry-out (>= 0x100000000), borrow-out with carry-in, or an expr over D */
                int vcc = rest[0] == 'V';
                const char* rhs = strchr(rest, '=') + 1;
                while (*rhs == ' ') ++rhs;
                if (strstr(rhs, "0x100000000") && top->kind == 'b' && !strcmp(top->op, "+")) {
                    put(vcc ? " (gcn-set-vcc " : " (gcn-set-scc ");
                    if (top->a->kind == 'b' && !strcmp(top->a->op, "+")) {
                        put("(carry-out 32 ");
                        lisp(top->a->a, T_U), put(" "), lisp(top->a->b, T_U), put(" "), lisp(top->b, T_U), put("))");
                    } else {
                        put("(carry-out 32 ");
                        lisp(top->a, T_U), put(" "), lisp(top->b, T_U), put("))");
                    }
                    rest = rhs + strlen(rhs);
                } else if (top->kind == 'b' && !strcmp(top->op, "-") && top->a->kind == 'b' &&
                           !strcmp(top->a->op, "-") && strstr(rhs, " > ")) {
                    /* borrow-out of (a - b - cin): (S1 + cin > S0) would wrap if emitted via + */
                    put(vcc ? " (gcn-set-vcc (borrow-out 32 " : " (gcn-set-scc (borrow-out 32 ");
                    lisp(top->a->a, T_U), put(" "), lisp(top->a->b, T_U), put(" "), lisp(top->b, T_U), put("))");
                    rest = rhs + strlen(rhs);
                } else {
                    Node* e2;
                    src = rhs;
                    dsubst = 1;
                    e2 = expr();
                    put(vcc ? " (gcn-set-vcc " : " (gcn-set-scc ");
                    lisp(e2, T_U);
                    put(")");
                    dsubst = 0;
                    rest = src;
                }
            } else if (!strncmp(rest, "SCC = 1 if S0 is min", 20) || !strncmp(rest, "SCC = 1 if S0 is max", 20)) {
                /* S0 is the one the result's own comparison picks: not in a tie ([RDNA1ISA] 12.1: SCC = (S0.i < S1.i)) */
                if (top->kind != '?') {
                    fail("a minimum that is not a ?:");
                    break;
                }
                put(" (gcn-set-scc "), lisp(top->a, T_U), put(")");
                rest += 20;
            } else if (!strncmp(rest, "EXEC = ", 7) || (rdna && !strncmp(rest, "EXEC_LO = ", 10))) {
                /* the saveexec rows: D.u = EXEC, EXEC = expr. SCC = 1 if the new value of EXEC is non-zero */
                char ex[4096];
                size_t at;
                Node* e2;
                src = strchr(rest, '=') + 1;
                e2 = expr();
                at = olen;
                lisp(e2, T_U);
                snprintf(ex, sizeof ex, "%.*s", (int)(olen - at), obuf + at);
                olen = at;
                obuf[olen] = 0;
                put(" (gcn-set-exec %s)", ex);
                rest = src;
                while (*rest == '.' || *rest == ';' || *rest == ' ') ++rest;
                if (!strncmp(rest, "SCC = 1 if the new value of EXEC is non-zero", 44)) {
                    put(" (gcn-set-scc (b2i (/= %s 0)))", ex);
                    rest += 44;
                } else if (rdna && (!strncmp(rest, "SCC = (EXEC != 0)", 17) || !strncmp(rest, "SCC = (EXEC_LO != 0)", 20))) {
                    put(" (gcn-set-scc (b2i (/= %s 0)))", ex);
                    rest = strchr(rest, ')') + 1;
                }
            } else if (isupper((unsigned char)*rest) && (!strncmp(rest, "SCC", 3) || !strncmp(rest, "VCC", 3) ||
                                                         !strncmp(rest, "EXEC", 4) || !strncmp(rest, "D", 1))) {
                char w[sizeof whybuf];
                snprintf(w, sizeof w, "a sentence: %.60s", rest);
                fail(w);
            } else if (rdna) {
                /* RDNA's pseudo-code has no prose left in it (gfx10.c keeps only the code): a statement after
                   the result is the rest of the opcode's body, which a body of one result cannot hold */
                char w[sizeof whybuf];
                snprintf(w, sizeof w, "a statement after the result: %.60s", rest);
                fail(w);
            } else {
                /* prose that says no more than the formula does; any other changes the result, and is not dropped */
                static const char* plain[] = {"(i = threadID", "K is a 32-bit", "S0=bitfield_width", "bitfield", "Bit count",
                                              "return integer part", "only integer div_by_zero", "Base 2 logarithm",
                                              "with round-toward-zero", "Same as", "Also write EXEC", "All other values",
                                              "On 32-bit", "On unsigned", "Signal on", NULL};
                for (k = 0; plain[k] && strncmp(rest, plain[k], strlen(plain[k])); ++k) {}
                if (!plain[k]) {
                    char w[sizeof whybuf];
                    snprintf(w, sizeof w, "a sentence the reader does not know: %.60s", rest);
                    fail(w);
                }
                break;
            }
        }
    }
    /* the compare families' CMPX rows: the result is EXEC's too */
    if (!why && strstr(desc_in, "Also write EXEC")) put(" (gcn-set-exec %s)", dexpr);
    if (why) {
        snprintf(why_out, sizeof why_out, "%s", why);
        return 0;
    }
    (void)fmt;
    if (wide) {
        /* a 64-bit scalar opcode's integer results wrap at 64 bits */
        char* q;
        while ((q = strstr(obuf, "(wrap 32 "))) q[6] = '6', q[7] = '4';
    }
    emit_def(o, name, width);
    return 1;
}
