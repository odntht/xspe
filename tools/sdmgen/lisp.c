/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The pseudocode of a form, transliterated into the core vocabulary (docs/lisp.md).

   The SDM's Operation section is a program over the form's operands, the registers and the flags. It is read for one
   form at a time, so what the form fixes is known while it is read: the operand size, the mnemonic, REX.W, VEX.L.
   The reading is a partial evaluation: what those decide is decided here (an IF OperandSize = 64 keeps one branch, a
   FOR of constant bounds is unrolled), and what depends on the operands' values becomes Lisp that computes it.

   Values. Every Lisp value is an exact integer (or a boolean for a condition). A value read here is a constant, bits
   of a known width (an operand, a slice, a register), an integer (a sum, a product, a sign extension: exact, of any
   sign, as the manual's arithmetic is) or a condition. An assignment truncates to the destination's width with WRAP,
   so a sum keeps its carry until it is stored, as the manual's 'set according to the result' needs.

   Spellings. One meaning is one spelling: a slice is BIT-FIELD, a bit BIT-AT, a sign extension SEXT, a lane-wise
   statement list over a whole vector VMAP (X86-VMAP256 for a ymm), the flags of an addition CARRY-OUT and ADD-OVERFLOW,
   of a subtraction X86-BORROW-OUT and X86-SUB-OVERFLOW (src/isa/x86/flags.lisp), PF X86-EVEN-PARITY.

   Flags. The Flags Affected prose is read sentence by sentence (as ScarletNX's isel.c apply_flags does): a flag 'set
   according to the result' is computed at each assignment of a result (an operand or a register; a temporary when
   it is a sum or a difference), from the sum's or difference's terms for CF, OF and AF; a flag cleared or set is set
   at the end; an undefined one is listed in (:undefined ...); a sentence that says anything else lists the flags it
   names in (:flags-unread ...) unless the Operation sets them itself. Nothing is guessed: what isn't read is said */
#include "sdmgen.h"
#include <stdarg.h>
#include <ctype.h>
#include <stdlib.h>
#include <string.h>

/* 1 when S starts with the upper-case ASCII word P, in either case. strncasecmp is POSIX, not C99. */
static int prefix_ci(const char* s, const char* p) {
    for (; *p; s++, p++)
        if (toupper((unsigned char)*s) != *p) return 0;
    return 1;
}

enum { K_NONE, K_CONST, K_BITS, K_INT, K_BOOL };

typedef struct {
    int k;
    long long c; /* K_CONST */
    int w;       /* K_BITS: the width */
    char* s;     /* the Lisp text (K_CONST too) */
    int sgn;     /* K_INT: a signed product or quotient (IMUL's, IDIV's), which can be negative */
} V;

typedef struct {
    char sdm[48];  /* the manual's name */
    char lisp[48]; /* the Lisp variable */
    int k, w;      /* K_CONST (c), K_BITS (w), K_INT, K_BOOL */
    long long c;
    int declared;  /* a Lisp variable exists (bound in the body's LET) */
    int sgn;       /* it holds a signed value (V's sgn): a wide one is declared signed-byte, not unsigned-byte */
    int has_c;     /* c holds its latest constant value (even when declared for another branch/step) */
    char* lisp_alias; /* read as this text instead (a loop's closed form) */
    char lane_src[48]; /* operand name when initialized from a vector slice (COUNT_0 := SRC2[31:0]) */
    int lane_lo, lane_w;
} Local;

#define NFLAG 6
static const char* const k_flags[NFLAG] = {"CF", "PF", "AF", "ZF", "SF", "OF"};
static const char* const k_lflags[NFLAG] = {"cf", "pf", "af", "zf", "sf", "of"};
static const char* const k_gpr64[16] = {"RAX", "RCX", "RDX", "RBX", "RSP", "RBP", "RSI", "RDI",
                                        "R8",  "R9",  "R10", "R11", "R12", "R13", "R14", "R15"};
static const char* const k_gpr32[8] = {"EAX", "ECX", "EDX", "EBX", "ESP", "EBP", "ESI", "EDI"};
static const char* const k_gpr16[8] = {"AX", "CX", "DX", "BX", "SP", "BP", "SI", "DI"};
static const char* const k_gpr8[4] = {"AL", "CL", "DL", "BL"};
static const char* const k_gpr8h[4] = {"AH", "CH", "DH", "BH"};

typedef struct {
    Form* f;
    const XCode* code;
    const char* why;
    char why_buf[200];
    Local loc[128];
    int nloc;
    int rt;          /* inside a choice or loop decided at run time */
    int signed_ctx;  /* bits read as signed (a SaturateToSigned* argument) */
    int fp;          /* the page's arithmetic on 32- and 64-bit lanes is floating point */
    int sig;         /* the page's vector slices are signed integers (its override's '@signed') */
    int used_float;  /* the body has floating-point arithmetic */
    int kl, vl;      /* (KL, VL) tuple from an EVEX section, for 2D vector indexing DEST[j][k] */
    int src1_sext, src2_sext; /* VPDP* src1extend/src2extend (1 = SIGN_EXTEND, -1 = ZERO_EXTEND, 0 = unset) */
    int slice_shift; /* bit offset added when unrolling a Repeat indexed-temporary run */
    int assign_w;    /* width of the current assignment target slice, for ZeroExtend() */
    /* the rounding SET_ROUNDING_MODE_FOR_THIS_INSTRUCTION(EVEX.RC) set, as the kit names it (:rne...): fp.lisp's
       forms take it as :er, EVEX's embedded rounding with its implied SAE (Vol. 2A, 2.7.8); NULL: MXCSR's */
    const char* er;
    unsigned prev;   /* the statement before the one being read, in its list */
    unsigned first;  /* the section's first statement */
    /* the page's procedures (PSLLW's LOGICAL_LEFT_SHIFT_WORDS(SRC, COUNT_SRC)), inlined where they are called */
    struct Proc {
        char name[64];
        char params[4][32];
        int nparams;
        char* body;
    } procs[32];
    int nprocs, inlining;
    Buf* out;  /* where the statement being read emits (the inlined bodies go before it) */
    int ind;
    /* the lane a VMAP's body is read for: its slices of the operands are the lambda's parameters */
    int lane_on, lane_lo, lane_w;
    char lane_ops[4][16];
    int nlane_ops;
    /* flags */
    char cls[NFLAG];     /* the prose's class of each: R 0 1 U K ?, or 0 for unnamed */
    int op_sets[NFLAG];  /* the Operation assigns it */
    int result_done[NFLAG];
    int undefined[NFLAG];
    int unread_flag[NFLAG];
    unsigned unchanged_if; /* the IF whose THEN leaves all flags unchanged (SAL's count of 0), 0 none */
    /* the result SF, ZF and PF are of, read at the end: the last sum's, else the last result's */
    char* res_readback;
    int res_w, res_arith;
    char undef_names[160];
    int count0_unaffected; /* 'If the count is 0, the flags are not affected' (SHLD's) */ /* the temporaries and operands the Operation leaves undefined */
    const char* operation;
} Cx;

static void unreadable(Cx* c, const char* fmt, ...) {
    va_list ap;
    if (c->why) return;
    va_start(ap, fmt);
    vsnprintf(c->why_buf, sizeof c->why_buf, fmt, ap);
    va_end(ap);
    c->why = c->why_buf;
}

static char* fmt(const char* f, ...) {
    va_list ap;
    char small[256];
    int n;
    char* s;
    va_start(ap, f);
    n = vsnprintf(small, sizeof small, f, ap);
    va_end(ap);
    s = (char*)sd_alloc((size_t)n + 1);
    if ((size_t)n < sizeof small) memcpy(s, small, (size_t)n);
    else {
        va_start(ap, f);
        vsnprintf(s, (size_t)n + 1, f, ap);
        va_end(ap);
    }
    return s;
}

static V vnone(void) {
    V v = {K_NONE, 0, 0, NULL};
    return v;
}
static V vconst(long long k) {
    V v = {K_CONST, k, 0, NULL};
    v.s = fmt("%lld", k);
    return v;
}
static V vbits(int w, char* s) {
    V v = {K_BITS, 0, w, s};
    return v;
}
static V vint(char* s) {
    V v = {K_INT, 0, 0, s};
    return v;
}
static V vbool(char* s) {
    V v = {K_BOOL, 0, 0, s};
    return v;
}

static int ieq(const char* a, const char* b) {
    for (; *a && *b; ++a, ++b) {
        char x = *a, y = *b;
        if (x >= 'a' && x <= 'z') x = (char)(x - 'a' + 'A');
        if (y >= 'a' && y <= 'z') y = (char)(y - 'a' + 'A');
        if (x != y) return 0;
    }
    return !*a && !*b;
}
static int ihas(const char* s, const char* what) {
    size_t n = strlen(what), i, j;
    for (i = 0; s[i]; ++i) {
        for (j = 0; j < n && s[i + j]; ++j) {
            char x = s[i + j], y = what[j];
            if (x >= 'A' && x <= 'Z') x = (char)(x - 'A' + 'a');
            if (y >= 'A' && y <= 'Z') y = (char)(y - 'A' + 'a');
            if (x != y) break;
        }
        if (j == n) return 1;
    }
    return 0;
}

/* bits needed for a nonnegative constant */
static int cwidth(long long k) {
    int w = 1;
    if (k < 0) return 64;
    while (w < 63 && (k >> w)) ++w;
    return w;
}

/* ---- conversions ---- */

static char* as_int(V v) {
    if (v.k == K_BOOL) return fmt("(b2i %s)", v.s);
    return v.s;
}
/* v as bits of width w */
static char* as_bits(V v, int w) {
    if (v.k == K_CONST) {
        if (v.c >= 0 && (w >= 63 || v.c < (1ll << w))) return v.s;
        if (w >= 64) return fmt("(wrap %d %lld)", w, v.c);
        return fmt("%lld", v.c & ((1ll << w) - 1));
    }
    if (v.k == K_BOOL) return fmt("(b2i %s)", v.s);
    if (v.k == K_BITS && v.w <= w) return v.s;
    return fmt("(wrap %d %s)", w, v.s);
}
static char* as_bool(Cx* c, V v) {
    if (v.k == K_BOOL) return v.s;
    if (v.k == K_CONST) return v.c ? "t" : "nil";
    if (v.k == K_NONE) {
        unreadable(c, "a condition of no value");
        return "nil";
    }
    return fmt("(/= %s 0)", v.s);
}

/* ---- names ---- */

static Local* local(Cx* c, const char* name) {
    int i;
    for (i = 0; i < c->nloc; ++i)
        if (!strcmp(c->loc[i].sdm, name)) return &c->loc[i];
    return NULL;
}

static const char* const k_reserved[] = {"t", "nil", "pi", "cpu", "dest", "src", "src1", "src2", "src3", "src4", "a",
                                         "b", "c", "d", "cf", "pf", "af", "zf", "sf", "of", NULL};

static Local* new_local(Cx* c, const char* name) {
    Local* l;
    char* p;
    int i, clash;
    if (c->nloc == 128) {
        unreadable(c, "more than 128 temporaries");
        return NULL;
    }
    l = &c->loc[c->nloc++];
    memset(l, 0, sizeof *l);
    snprintf(l->sdm, sizeof l->sdm, "%s", name);
    snprintf(l->lisp, sizeof l->lisp, "%s", name);
    for (p = l->lisp; *p; ++p) {
        if (*p >= 'A' && *p <= 'Z') *p = (char)(*p - 'A' + 'a');
        else if (!((*p >= 'a' && *p <= 'z') || (*p >= '0' && *p <= '9'))) *p = '-';
    }
    do {
        clash = 0;
        for (i = 0; k_reserved[i]; ++i)
            if (!strcmp(l->lisp, k_reserved[i])) clash = 1;
        for (i = 0; i < 16; ++i)
            if (ieq(l->lisp, k_gpr64[i])) clash = 1;
        for (i = 0; i < 8 && sd_mode == 32; ++i)
            if (ieq(l->lisp, k_gpr32[i])) clash = 1;
        for (i = 0; i < c->nloc - 1; ++i)
            if (!strcmp(c->loc[i].lisp, l->lisp)) clash = 1;
        if (clash) {
            size_t n = strlen(l->lisp);
            if (n + 2 >= sizeof l->lisp) break;
            l->lisp[n] = '%', l->lisp[n + 1] = 0;
        }
    } while (clash);
    l->k = K_NONE;
    return l;
}

/* the operand a name of the pseudocode is: its index, or -1 */
static int operand_of(Cx* c, const char* n) {
    const Form* f = c->f;
    int nops = f->nops, k;
    if (c->operation && strstr(c->operation, "DEST2")) {
        /* MULX's: DEST1 ModRM:reg, DEST2 VEX.vvvv, SRC2 the r/m; SRC1 is RDX, a temporary */
        if (ieq(n, "DEST1")) return 0;
        if (ieq(n, "DEST2")) return 1;
        if (ieq(n, "SRC2")) return nops >= 3 ? 2 : -1;
        if (ieq(n, "SRC1") || ieq(n, "DEST")) return -1;
    }
    /* an operand named by its spelling in the instruction column (LDMXCSR's 'MXCSR := m32') */
    for (k = 0; k < nops; ++k)
        if (f->op[k].cls == CL_MEM && !strcmp(n, f->op[k].text)) return k;
    if (ieq(n, "XMM0"))
        for (k = 0; k < nops; ++k)
            if (f->op[k].cls == CL_VEC && f->op[k].role == R_FIXED) return k; /* PBLENDVB's <XMM0> */
    if (c->operation && strstr(c->operation, "DEST, SRC2, SRC3") && !strstr(c->operation, "SRC1")) {
        /* VPSHLD/VPSHLDV/VPSHRD/VPSHRDV: 'DEST, SRC2, SRC3[, imm8]' for operands (dest, src1, src2[, src3]) */
        if (ieq(n, "SRC2")) return nops >= 2 ? 1 : -1;
        if (ieq(n, "SRC3")) return nops >= 3 ? 2 : -1;
    }
    if (nops == 3 && !strcmp(f->op[1].name, "src2")) {
        /* the FMA pages' DEST, SRC2, SRC3 (forms.c names them so) */
        if (ieq(n, "SRC2")) return 1;
        if (ieq(n, "SRC3")) return 2;
    }
    if (c->operation && ihas(c->operation, "SRCDEST")) {
        /* PSIGNB/W/D, GF2P8MULB, VDPBF16PS: 'srcdest' is operand 0; in 2-operand forms 'SRC1' is operand 1 */
        if (ieq(n, "SRCDEST")) return nops ? 0 : -1;
        if (nops == 2 && ieq(n, "SRC1")) return 1;
    }
    if (ieq(n, "DEST") || ieq(n, "BitBase")) return nops ? 0 : -1;
    if (nops == 1) return ieq(n, "SRC") || ieq(n, "SRC1") ? 0 : -1;
    if (nops == 2) {
        if (ieq(n, "SRC1")) return 0;
        if (ieq(n, "SRC") || ieq(n, "SRC2") || ieq(n, "COUNT") || ieq(n, "BitOffset")) return 1;
    }
    if ((c->fp || f->op[0].cls == CL_VEC) && nops == 3 && !f->vex && f->op[2].cls == CL_IMM && f->op[0].read) {
        /* a legacy float (or vector) form of two registers and an immediate whose section names them SRC1 and SRC2
           (CMPPD's 'CMP0 := SRC1[63:0] OP3 SRC2[63:0]', SHUFPS's 'Select4(SRC2[127:0], imm8[5:4])'): the
           destination, which is the first source, and the r/m */
        if (ieq(n, "SRC1")) return 0;
        if (ieq(n, "SRC2")) return 1;
    }
    if (nops >= 3) {
        if (ieq(n, "SRC1") || ieq(n, "SRC")) return 1;
        if (ieq(n, "SRC2")) return 2;
        if (ieq(n, "COUNT") && (f->op[2].cls == CL_IMM || f->op[2].role == R_FIXED)) return 2;
        if (ieq(n, "SRC3") && nops >= 4) return 3;
    }
    if (ieq(n, "imm8") || ieq(n, "imm") || ieq(n, "ib") || ieq(n, "imm32") || ieq(n, "imm16") ||
        !strcmp(n, "ORDER")) /* PSHUFD's ORDER, its imm8 (the Description's 'the order operand') */
        for (k = nops - 1; k >= 0; --k)
            if (f->op[k].cls == CL_IMM) return k;
    return -1;
}

/* a string instruction's page (MOVS, STOS, LODS, SCAS, CMPS) read for one of its operandless forms: its operands
   are memory at RSI (the source) and RDI (the destination), of the element's size (Vol. 1, 7.3.9) */
static int string_form(Cx* c) {
    const char* m = c->f->mnem;
    return c->f->nops == 0 && strlen(m) == 5 &&
           (!strncmp(m, "MOVS", 4) || !strncmp(m, "STOS", 4) || !strncmp(m, "LODS", 4) || !strncmp(m, "SCAS", 4) ||
            !strncmp(m, "CMPS", 4));
}
/* the memory of a string operand: SRC and SRC1 at RSI, DEST and SRC2 (CMPS's, SCAS's SRC) at RDI; NULL for another */
static const char* string_operand(Cx* c, const char* n) {
    int scas = !strncmp(c->f->mnem, "SCAS", 4);
    if (!string_form(c)) return NULL;
    if (ieq(n, "DEST") || ieq(n, "SRC2") || (scas && ieq(n, "SRC"))) return sd_mode == 64 ? "rdi" : "edi";
    if (ieq(n, "SRC") || ieq(n, "SRC1")) return sd_mode == 64 ? "rsi" : "esi";
    return NULL;
}

/* PSHUFB's 'SRC.byte[i]': the element width of a name's .byte/.word/.dword/.qword suffix (0: none), the name
   without it in BASE */
static int element_of(const char* n, char* base, size_t cap) {
    static const char* const sfx[4] = {".byte", ".word", ".dword", ".qword"};
    static const int ws[4] = {8, 16, 32, 64};
    size_t l = strlen(n), k;
    for (k = 0; k < 4; ++k) {
        size_t sl = strlen(sfx[k]);
        if (l > sl && l - sl < cap && !strcmp(n + l - sl, sfx[k])) {
            memcpy(base, n, l - sl);
            base[l - sl] = 0;
            return ws[k];
        }
    }
    return 0;
}

static int gpr_of(const char* n, int* w, int* lo) {
    int k;
    /* 32-bit mode has eight 32-bit registers: RAX..R15 name none (Vol. 1, 3.4.1) */
    for (k = 0; k < 16 && sd_mode == 64; ++k)
        if (!strcmp(n, k_gpr64[k])) return *w = 64, *lo = 0, k;
    for (k = 0; k < 8; ++k) {
        if (!strcmp(n, k_gpr32[k])) return *w = 32, *lo = 0, k;
        if (!strcmp(n, k_gpr16[k])) return *w = 16, *lo = 0, k;
    }
    for (k = 0; k < 4; ++k) {
        if (!strcmp(n, k_gpr8[k])) return *w = 8, *lo = 0, k;
        if (!strcmp(n, k_gpr8h[k])) return *w = 8, *lo = 8, k;
    }
    return -1;
}
static char* gpr_lisp(int k) {
    char* s = fmt("%s", sd_mode == 64 ? k_gpr64[k] : k_gpr32[k]);
    char* p;
    for (p = s; *p; ++p)
        if (*p >= 'A' && *p <= 'Z') *p = (char)(*p - 'A' + 'a');
    return s;
}

static int flag_of(const char* n) {
    int k;
    if (!strncmp(n, "RFLAGS.", 7) || !strncmp(n, "EFLAGS.", 7)) n += 7;
    for (k = 0; k < NFLAG; ++k)
        if (!strcmp(n, k_flags[k])) return k;
    return -1;
}

/* ---- expressions ---- */

static V eval(Cx* c, unsigned x);
static V prose_cond(Cx* c, const char* text);

static int const_of(V v, long long* k) {
    if (v.k != K_CONST) return 0;
    *k = v.c;
    return 1;
}

/* the lane parameter of operand slice [lo + w - 1 : lo] while a VMAP's body is read: its name, or NULL */
static const char* lane_param(Cx* c, const char* opname) {
    int i;
    static const char* const names[4] = {"a", "b", "c", "d"};
    for (i = 0; i < c->nlane_ops; ++i)
        if (!strcmp(c->lane_ops[i], opname)) return names[i];
    if (c->nlane_ops == 4) return NULL;
    snprintf(c->lane_ops[c->nlane_ops], sizeof c->lane_ops[0], "%s", opname);
    return names[c->nlane_ops++];
}

/* the x87 FPU's words the model keeps, as the pages name them, and their state names (state.lisp) */
static const char* const k_fpu_names[] = {"FPUControlWord", "FPUStatusWord", "FPUTagWord", NULL};
static const char* const k_fpu_words[] = {"fcw", "fsw", "ftw"};
static int fpu_word(const char* n) {
    int k;
    for (k = 0; k_fpu_names[k]; ++k)
        if (!strcmp(n, k_fpu_names[k])) return k;
    return -1;
}
static int fpu_pointer(const char* n) {
    return !strcmp(n, "FPUDataPointer") || !strcmp(n, "FPUInstructionPointer") || !strcmp(n, "FPULastInstructionOpcode");
}

static V read_name(Cx* c, const char* n) {
    Local* l = local(c, n);
    int k, w, lo;
    if (l) {
        if (c->lane_on && l->lane_src[0] && l->lane_w == c->lane_w && l->lane_lo == c->lane_lo) {
            int ok2 = operand_of(c, l->lane_src);
            if (ok2 >= 0) {
                const char* p = lane_param(c, c->f->op[ok2].name);
                if (!p) return unreadable(c, "a lane of too many operands"), vnone();
                if (c->signed_ctx || (c->sig && c->lane_w >= 8)) return vint(fmt("(sext %d %s)", c->lane_w, p));
                return vbits(c->lane_w, (char*)p);
            }
        }
        if (l->k == K_CONST && !l->declared) return vconst(l->c);
        if (l->lisp_alias) return vbits(l->w, l->lisp_alias);
        if (l->k == K_BITS) return vbits(l->w, l->lisp);
        if (l->k == K_BOOL) return vbool(l->lisp);
        if (l->k == K_NONE) {
            unreadable(c, "%s read before it is set", n);
            return vnone();
        }
        return vint(l->lisp);
    }
    if (string_operand(c, n)) return vbits(c->f->opsize, fmt("(mem %d %s)", c->f->opsize, string_operand(c, n)));
    if (!strcmp(n, "mem")) {
        /* VMASKMOV's 'Load_32(mem)': the address of the form's memory operand, which defx86's memory form
           binds as <operand>-ea (the operand itself is not read: only the loads and stores the body makes) */
        for (k = 0; k < c->f->nops; ++k)
            if (c->f->op[k].cls == CL_MEM) return vbits(sd_mode, fmt("%s-ea", c->f->op[k].name));
        return unreadable(c, "mem in a form with no memory operand"), vnone();
    }
    k = operand_of(c, n);
    if (k >= 0) {
        const Opnd* o = &c->f->op[k];
        int width = o->sext ? o->sext : o->cls == CL_ONE ? 8 : o->width;
        if (o->cls == CL_ONE) return vconst(1);
        /* a relative branch's displacement is signed (Vol. 2A, 2.2.1.3; JMP's 'RIP + DEST' of a rel32) */
        if (o->cls == CL_REL) return vint(fmt("(sext %d %s)", o->width, o->name));
        if (c->signed_ctx && o->cls != CL_IMM) return vint(fmt("(sext %d %s)", width, o->name));
        return vbits(width, (char*)o->name);
    }
    k = gpr_of(n, &w, &lo);
    if (k >= 0) {
        char* r = gpr_lisp(k);
        if (w == sd_mode) return vbits(w, r);
        if (lo) return vbits(w, fmt("(bit-field %s %d %d)", r, lo, w));
        return vbits(w, fmt("(wrap %d %s)", w, r));
    }
    k = flag_of(n);
    if (k >= 0) return vbits(1, (char*)k_lflags[k]);
    /* the instruction pointer: in 64-bit mode RIP, which during an instruction holds the next instruction's address
       (Vol. 1, 3.5.1; JMP's 'RIP is instruction following JMP instruction'); EIP its low half, which the 64-bit paths
       don't use apart. defx86 binds rip to the next instruction's address and makes a write of it the branch */
    if (sd_mode == 64 && (!strcmp(n, "RIP") || !strcmp(n, "EIP"))) return vbits(64, "rip");
    /* 32-bit mode: EIP, the next instruction's address while an instruction runs (Vol. 1, 3.5) */
    if (sd_mode == 32 && !strcmp(n, "EIP")) return vbits(32, "eip");
    /* the guest's mode: 64-bit mode (IA-32e, which is protected mode: PE = 1, VM = 0, Vol. 3A, 9.8.5), user code
       (CPL = 3) */
    if (!strcmp(n, "PE") || !strcmp(n, "CR0.PE")) return vconst(1);
    if (!strcmp(n, "CR4.TSD")) return vconst(0); /* RDTSC is allowed at CPL 3 */
    /* the time-stamp counter: the machine's (x86-tsc, a hook state.lisp declares) */
    if (!strcmp(n, "TimeStampCounter")) return vbits(64, "(x86-tsc cpu)");
    /* the x87 FPU's control, status and tag words (Vol. 1, 8.1.5, 8.1.3, 8.1.7): state.lisp's fcw, fsw, ftw, which
       defx86 binds and writes back; its last instruction and data pointers and opcode (8.1.8, 8.1.9) are not kept:
       they read 0 */
    k = fpu_word(n);
    if (k >= 0) return vbits(16, (char*)k_fpu_words[k]);
    /* MXCSR as a whole (LDMXCSR, STMXCSR): defx86 binds mxcsr and writes it back */
    if (!strcmp(n, "MXCSR")) return vbits(32, "mxcsr");
    if (fpu_pointer(n)) return vconst(0);
    /* the direction flag, RFLAGS bit 10 (Vol. 1, 3.4.3.2): a field of rflags of its own, not a status flag */
    if (!strcmp(n, "DF") || !strcmp(n, "EFLAGS.DF") || !strcmp(n, "RFLAGS.DF"))
        return vbits(1, sd_mode == 64 ? "(reg-field rflags df)" : "(reg-field eflags df)");
    /* PUSHF's RFLAGS: the register (the status flags and DF the model keeps, bit 1 set) */
    if (sd_mode == 64 && (!strcmp(n, "RFLAGS") || !strcmp(n, "EFLAGS"))) return vbits(64, "(reg rflags)");
    if (sd_mode == 32 && !strcmp(n, "EFLAGS")) return vbits(32, "(reg eflags)");
    if (!strcmp(n, "IOPL")) return vconst(0); /* a user process's (Vol. 3A, 2.3) */
    if (!strcmp(n, "VM")) return vconst(0);
    if (!strcmp(n, "CPL")) return vconst(3);
    if (ieq(n, "OperandSize") || !strcmp(n, "SIZE") || !strcmp(n, "OSIZE")) {
        if (!c->f->opsize) unreadable(c, "an operand size of a vector form");
        return vconst(c->f->opsize);
    }
    /* the address and stack sizes: 64 in 64-bit mode; a flat 32-bit program's code and stack segments are 32-bit
       (Vol. 1, 3.6; the D flag and the B flag set, Vol. 3A, 3.4.5) */
    if (!strcmp(n, "AddressSize") || !strcmp(n, "StackAddrSize") || !strcmp(n, "StackAddressSize")) return vconst(sd_mode);
    if (!strcmp(n, "NumberOfOperands")) return vconst(c->f->nops);
    if (!strcmp(n, "CS.L") || !strcmp(n, "IA32_EFER.LMA")) return vconst(sd_mode == 64);
    if (sd_mode == 32 && (!strcmp(n, "CS.D") || !strcmp(n, "SS.B"))) return vconst(1);
    if (!strcmp(n, "REX.W")) return vconst(c->f->rex_w);
    if (!strcmp(n, "VEX.W")) return vconst(c->f->vex_w);
    if (!strcmp(n, "VEX.W1")) return vconst(c->f->vex && c->f->vex_w);
    if (!strcmp(n, "VEX.W0")) return vconst(c->f->vex && !c->f->vex_w);
    if (!strcmp(n, "VEX.L")) return vconst(c->f->vex_l);
    /* an EVEX form's: EVEX.b, set in the forms with embedded rounding (Vol. 2A, 2.7.8); its opmask, k0 (EVEX.aaa =
       000: 'no masking', every element written, 2.7.3), which an Operation names k1 */
    if (!strcmp(n, "EVEX.b") && c->f->evex) return vconst(c->f->rc >= 0);
    if (c->f->evex && n[0] == 'k' && n[1] >= '1' && n[1] <= '7' && !n[2]) return vconst(0xFFFF);
    /* the comparison pages' CMP0 = TRUE; COMISD's results (x86-fp-compare's codes); ROUNDSD's ROUND_CONTROL, its imm8 */
    if (!strcmp(n, "TRUE")) return vbool("t");
    if (!strcmp(n, "FALSE")) return vbool("nil");
    if (c->fp && !strcmp(n, "UNORDERED")) return vconst(0);
    if (c->fp && !strcmp(n, "GREATER_THAN")) return vconst(1);
    if (c->fp && !strcmp(n, "LESS_THAN")) return vconst(2);
    if (c->fp && !strcmp(n, "EQUAL")) return vconst(3);
    if (c->fp && !strcmp(n, "ROUND_CONTROL")) return read_name(c, "imm8");
    if (!strcmp(n, "VEX.128")) return vconst(c->f->vex && !c->f->vex_l);
    if (!strcmp(n, "VEX.256")) return vconst(c->f->vex && c->f->vex_l);
    if (!strcmp(n, "VL") && c->f->vlen) return vconst(c->f->vlen);
    if (!strcmp(n, "condition") && c->f->cc >= 0) return prose_cond(c, "condition");
    unreadable(c, "the name %s", n);
    return vnone();
}

/* fp.lisp's option for the rounding SET_ROUNDING_MODE_FOR_THIS_INSTRUCTION set: ' :er :rtz', or nothing */
static const char* er_option(Cx* c) { return c->er ? fmt(" :er %s", c->er) : ""; }

/* the arithmetic of a floating-point page: an operator on two lanes of 32 or 64 bits, the IEEE primitive of
   src/core/float.lisp under x86's rules (src/isa/x86/fp.lisp: MXCSR's rounding, DAZ, FTZ, NaNs, exceptions) */
static V float_op(Cx* c, const char* op, V a, V b) {
    int w = a.k == K_BITS ? a.w : b.w;
    const char* prim = op[0] == '+' ? "fadd" : op[0] == '-' ? "fsub" : op[0] == '*' ? "fmul" : "fdiv";
    c->used_float = 1;
    return vbits(w, fmt("(x86-fp %s :f%d (%s %s)%s)", prim, w, a.s, b.s, er_option(c)));
}

static int is_lane_float(Cx* c, V a, V b) {
    if (!c->fp) return 0;
    if (a.k != K_BITS || b.k != K_BITS || a.w != b.w) return 0;
    return a.w == 32 || a.w == 64;
}

static V binop(Cx* c, const char* op, int sign, V a, V b) {
    long long x, y;
    if (a.k == K_NONE || b.k == K_NONE) return vnone();
    if (!strcmp(op, "+") || !strcmp(op, "-")) {
        if (const_of(a, &x) && const_of(b, &y)) return vconst(op[0] == '+' ? x + y : x - y);
        if (is_lane_float(c, a, b)) return float_op(c, op, a, b);
        if (op[0] == '-' && b.k == K_CONST && b.c == 0) return a;
        if (op[0] == '+' && b.k == K_CONST && b.c == 0) return a;
        return vint(fmt("(%s %s %s)", op, as_int(a), as_int(b)));
    }
    if (!strcmp(op, "*")) {
        if (const_of(a, &x) && const_of(b, &y)) return vconst(x * y);
        if (is_lane_float(c, a, b)) return float_op(c, op, a, b);
        if (sign == 1) {
            /* IMUL's 'Signed multiplication' (erratum E-9): the operands' signed values */
            char* sa = a.k == K_BITS ? fmt("(sext %d %s)", a.w, a.s) : as_int(a);
            char* sb = b.k == K_BITS ? fmt("(sext %d %s)", b.w, b.s) : as_int(b);
            V v = vint(fmt("(* %s %s)", sa, sb));
            v.sgn = 1;
            return v;
        }
        return vint(fmt("(* %s %s)", as_int(a), as_int(b)));
    }
    if (!strcmp(op, "/")) {
        if (const_of(a, &x) && const_of(b, &y) && y) return vconst(x / y);
        if (is_lane_float(c, a, b)) return float_op(c, op, a, b);
        if (sign == 1) {
            /* SAR's 'signed divide, rounding toward negative infinity' (S-5) */
            char* sa = a.k == K_BITS ? fmt("(sext %d %s)", a.w, a.s) : as_int(a);
            /* by a constant, SAR's step: rounding toward negative infinity, as its comment says; by a value,
               IDIV's: truncated toward zero (its override, E-2) */
            V v = b.k == K_CONST ? vint(fmt("(floor %s %s)", sa, b.s))
                                 : vint(fmt("(truncate %s %s)", sa, b.k == K_BITS ? fmt("(sext %d %s)", b.w, b.s) : as_int(b)));
            v.sgn = 1;
            return v;
        }
        return vint(fmt("(floor %s %s)", as_int(a), as_int(b)));
    }
    if (!strcmp(op, "MOD")) {
        if (const_of(a, &x) && const_of(b, &y) && y) return vconst(x % y);
        if (b.k == K_CONST && b.c > 0 && !(b.c & (b.c - 1))) {
            int k = 0;
            while ((1ll << k) != b.c) ++k;
            if (a.k == K_BITS && a.w <= k) return a;
            return vbits(k, fmt("(wrap %d %s)", k, as_int(a)));
        }
        return vint(fmt("(mod %s %s)", as_int(a), as_int(b)));
    }
    if (!strcmp(op, "SignedModulus")) return vint(fmt("(rem %s %s)", as_int(a), as_int(b)));
    if (!strcmp(op, "AND") || !strcmp(op, "OR") || !strcmp(op, "XOR")) {
        if (const_of(a, &x) && const_of(b, &y)) return vconst(op[0] == 'A' ? (x & y) : op[0] == 'O' ? (x | y) : (x ^ y));
        if (a.k == K_BOOL || b.k == K_BOOL) {
            char* p = as_bool(c, a);
            char* q = as_bool(c, b);
            if (op[0] == 'A') {
                if (a.k == K_CONST) return a.c ? vbool(q) : vconst(0);
                if (b.k == K_CONST) return b.c ? vbool(p) : vconst(0);
                return vbool(fmt("(and %s %s)", p, q));
            }
            if (op[0] == 'O') {
                if (a.k == K_CONST) return a.c ? vconst(1) : vbool(q);
                if (b.k == K_CONST) return b.c ? vconst(1) : vbool(p);
                return vbool(fmt("(or %s %s)", p, q));
            }
            return vbool(fmt("(not (eq %s %s))", p, q));
        }
        {
            int w = 0;
            if (a.k == K_BITS) w = a.w;
            if (b.k == K_BITS && b.w > w) w = b.w;
            if (a.k == K_CONST && b.k == K_BITS && cwidth(a.c) <= b.w) w = op[0] == 'A' ? b.w : w;
            if (b.k == K_CONST && a.k == K_BITS && cwidth(b.c) <= a.w) w = op[0] == 'A' ? a.w : w;
            if (a.k == K_CONST && w < cwidth(a.c)) w = cwidth(a.c);
            if (b.k == K_CONST && w < cwidth(b.c)) w = cwidth(b.c);
            {
                char* s = fmt("(%s %s %s)", op[0] == 'A' ? "logand" : op[0] == 'O' ? "logior" : "logxor", as_int(a),
                              as_int(b));
                if (a.k == K_INT || b.k == K_INT) return vint(s);
                return vbits(w, s);
            }
        }
    }
    if (!strcmp(op, "=") || !strcmp(op, "!=") || !strcmp(op, "<") || !strcmp(op, ">") || !strcmp(op, "<=") ||
        !strcmp(op, ">=")) {
        if (const_of(a, &x) && const_of(b, &y)) {
            int r = !strcmp(op, "=")    ? x == y
                    : !strcmp(op, "!=") ? x != y
                    : !strcmp(op, "<")  ? x < y
                    : !strcmp(op, ">")  ? x > y
                    : !strcmp(op, "<=") ? x <= y
                                        : x >= y;
            return vconst(r);
        }
        if (a.k == K_BOOL && b.k == K_BOOL && (!strcmp(op, "=") || !strcmp(op, "!=")))
            return vbool(fmt(op[0] == '=' ? "(eq %s %s)" : "(not (eq %s %s))", a.s, b.s));
        return vbool(fmt("(%s %s %s)", !strcmp(op, "!=") ? "/=" : op, as_int(a), as_int(b)));
    }
    if (!strcmp(op, "<<")) {
        if (const_of(a, &x) && const_of(b, &y) && y < 62 && x >= 0 && x < (1ll << (62 - y))) return vconst(x << y);
        /* a value of known width shifted past 128 bits (PALIGNR's 'DEST << 128'): as wide as it gets, a 256-bit
           value (ctil's arithmetic of 128-bit operands stays within 128 bits, docs/ctil.md) */
        if (a.k == K_BITS && const_of(b, &y) && y > 0 && a.w + y > 128 && a.w + y <= 256)
            return vbits((int)(a.w + y), fmt("(wrap %d (ash %s %lld))", (int)(a.w + y), as_int(a), y));
        return vint(fmt("(ash %s %s)", as_int(a), as_int(b)));
    }
    if (!strcmp(op, ">>")) {
        if (const_of(a, &x) && const_of(b, &y) && x >= 0) return vconst(x >> y);
        {
            char* s = b.k == K_CONST ? fmt("(ash %s %lld)", as_int(a), -b.c) : fmt("(ash %s (- %s))", as_int(a), b.s);
            return a.k == K_BITS ? vbits(a.w, s) : vint(s);
        }
    }
    unreadable(c, "the operator %s", op);
    return vnone();
}

/* the FMA pages' RoundFPControl_MXCSR(A*B + C), with A*B - C, -(A*B) + C, -(A*B) - C ('"*" and "+" symbols
   represent multiplication and addition with infinite precision inputs and outputs (no rounding)'): one fused
   multiply-add, the IEEE primitive ffma under x86's rules (x86-fp-fma, src/isa/x86/fp.lisp) */
static V fused(Cx* c, unsigned x) {
    const XNode* e = &c->code->nodes[x];
    const XNode* m;
    int negp = 0, k;
    unsigned t[3];
    V v[3];
    if (e->kind != X_BIN || (strcmp(e->text, "+") && strcmp(e->text, "-"))) return unreadable(c, "a rounding of no fused multiply-add"), vnone();
    m = &c->code->nodes[e->a];
    if (m->kind == X_UN && m->text[0] == '-') negp = 1, m = &c->code->nodes[m->a];
    if (m->kind != X_BIN || strcmp(m->text, "*")) return unreadable(c, "a rounding of no fused multiply-add"), vnone();
    t[0] = m->a, t[1] = m->b, t[2] = e->b;
    for (k = 0; k < 3; ++k) {
        v[k] = eval(c, t[k]);
        if (v[k].k == K_NONE) return vnone();
        if (v[k].k != K_BITS || v[k].w != v[0].w || (v[k].w != 32 && v[k].w != 64))
            return unreadable(c, "a fused multiply-add of no float lanes"), vnone();
    }
    c->used_float = 1;
    return vbits(v[0].w, fmt("(x86-fp-fma :f%d (%s %s %s)%s%s%s)", v[0].w, v[0].s, v[1].s, v[2].s,
                             negp ? " :negate-product" : "", e->text[0] == '-' ? " :negate-addend" : "",
                             er_option(c)));
}

/* a Convert_From_To function's type at S: 32/64 floats ('Single_Precision_Floating_Point', 'Double_Precision'),
   or integers: 'Integer' (W bits, signed), 'UInteger', 'QuadInteger', 'UQuadInteger' (64); *n its length */
static int cvt_type(const char* s, size_t* n, int* fl, int* sgn, int iw) {
    static const struct {
        const char* name;
        int fl, w, sgn;
    } k[] = {{"Single_Precision_Floating_Point", 1, 32, 0}, {"Single_Precision", 1, 32, 0},
             {"Double_Precision_Floating_Point", 1, 64, 0}, {"Double_Precision", 1, 64, 0},
             {"UQuadInteger", 0, 64, 0},                      {"QuadInteger", 0, 64, 1},
             {"UInteger", 0, 0, 0},                           {"Integer", 0, 0, 1}};
    size_t j;
    for (j = 0; j < sizeof k / sizeof k[0]; ++j)
        if (!strncmp(s, k[j].name, strlen(k[j].name))) {
            *n = strlen(k[j].name), *fl = k[j].fl, *sgn = k[j].sgn;
            return k[j].w ? k[j].w : iw;
        }
    return 0;
}

/* the conversions of a floating-point page, Convert_<From>_To_<To>[_Truncate](x): float to float, an integer
   to a float, a float to an integer ('Integer': the general-purpose destination's size, else 32 bits), as the
   forms of src/isa/x86/fp.lisp */
static V convert(Cx* c, const char* fn, V x) {
    const char* p = fn + 8;
    size_t n;
    int ffl, fw, fs, tfl, tw, ts, trunc, k, iw = 32;
    for (k = 0; k < c->f->nops; ++k)
        if (c->f->op[k].cls == CL_GPR) iw = c->f->op[k].width;
    if (!(fw = cvt_type(p, &n, &ffl, &fs, x.k == K_BITS ? x.w : iw)) || strncmp(p + n, "_To_", 4))
        return unreadable(c, "the function %s", fn), vnone();
    p += n + 4;
    if (!(tw = cvt_type(p, &n, &tfl, &ts, iw))) return unreadable(c, "the function %s", fn), vnone();
    p += n;
    trunc = !strcmp(p, "_Truncate");
    if (*p && !trunc) return unreadable(c, "the function %s", fn), vnone();
    if (x.k != K_BITS || (ffl && x.w != fw)) return unreadable(c, "a conversion of no %d-bit value", fw), vnone();
    c->used_float = 1;
    if (trunc && c->er) return unreadable(c, "a truncation in an embedded rounding"), vnone();
    if (ffl && tfl) return vbits(tw, fmt("(x86-fp-cvt :f%d :f%d (%s)%s)", tw, fw, x.s, er_option(c)));
    /* a source of fewer than 64 bits is the low bits of what it names (SRC2[31:0] of a 32-bit form's register,
       which holds 64): signed, its sign extended; unsigned, the rest dropped */
    if (tfl)
        return vbits(tw, fmt("(x86-fp-from-int :f%d (%s)%s)", tw,
                             fs ? fmt("(sext %d %s)", x.w, x.s) : x.w < 64 ? fmt("(wrap %d %s)", x.w, x.s) : x.s,
                             er_option(c)));
    if (ffl) return vbits(tw, fmt("(x86-fp-to-int :f%d %d %s%s%s (%s))", fw, tw, ts ? ":signed" : ":unsigned",
                                  trunc ? " :truncate" : "", er_option(c), x.s));
    return unreadable(c, "the function %s", fn), vnone();
}

static V inline_proc(Cx* c, struct Proc* p, V* a, int n);
static struct Proc* global_proc(const char* name);
static void emit(Buf* out, int ind, const char* text);
static int is_segment(const char* n) {
    return !strcmp(n, "SS") || !strcmp(n, "DS") || !strcmp(n, "ES") || !strcmp(n, "CS");
}
static V call(Cx* c, const char* fn, unsigned args) {
    V a[4];
    unsigned x, arg0 = args;
    int n = 0;
    long long k;
    if (c->fp && (!strcmp(fn, "RoundFPControl_MXCSR") || !strcmp(fn, "RoundFPControl")) && args &&
        !c->code->nodes[args].next)
        return fused(c, args);
    if (!strcmp(fn, "APPROXIMATE") && args && !c->code->nodes[args].next) {
        /* RCPSS's 'APPROXIMATE(1/SRC[31:0])', RSQRTSS's 'APPROXIMATE(1/SQRT(SRC2[31:0]))', and AVX-512
           VRCP14/VRSQRT14 (:f32 and :f64): fp.lisp's x86-fp-rcp and x86-fp-rsqrt */
        const XNode* d = &c->code->nodes[args];
        if (d->kind == X_BIN && !strcmp(d->text, "/") && c->code->nodes[d->a].kind == X_NUM &&
            c->code->nodes[d->a].value == 1) {
            const XNode* r = &c->code->nodes[d->b];
            int sq = r->kind == X_CALL && ieq(r->text, "SQRT") && r->a && !c->code->nodes[r->a].next;
            V v = eval(c, sq ? r->a : d->b);
            if (v.k == K_NONE) return v;
            if (v.k != K_BITS || (v.w != 32 && v.w != 64))
                return unreadable(c, "an approximation of no single or double"), vnone();
            return vbits(v.w, fmt("(x86-fp-%s :f%d %s)", sq ? "rsqrt" : "rcp", v.w, v.s));
        }
    }
    if ((!strcmp(fn, "SIGNED_DWORD_SATURATE") || !strcmp(fn, "UNSIGNED_DWORD_SATURATE")) && arg0) {
        int tsigned = fn[0] == 'S';
        V v;
        if (tsigned) c->signed_ctx++;
        v = eval(c, arg0);
        if (tsigned) c->signed_ctx--;
        if (v.k == K_NONE) return v;
        if (v.k == K_BITS && tsigned) v = vint(fmt("(sext %d %s)", v.w, v.s));
        if (tsigned) return vbits(32, fmt("(wrap 32 (saturate -2147483648 2147483647 %s))", as_int(v)));
        return vbits(32, fmt("(saturate 0 4294967295 %s)", as_int(v)));
    }
    if (!strncmp(fn, "Saturate", 8)) {
        /* SaturateSignedWordToSignedByte, SaturateToUnsignedWord, ...: the target's range; the argument read as
           signed where the source is (Signed..., or a SaturateToSigned* of a sum) */
        int tsigned = strstr(fn, "ToSigned") != NULL ||
                      (!strstr(fn, "ToUnsigned") && !strstr(fn, "ToUnSigned") && prefix_ci(fn, "SATURATESIGNED")),
            tw = 0, ssigned;
        const char* to = strstr(fn, "To");
        V v;
        if (!to) return unreadable(c, "the function %s", fn), vnone();
        to += prefix_ci(to + 2, "SIGNED") ? 8 : prefix_ci(to + 2, "UNSIGNED") ? 10 : 2;
        tw = !strcmp(to, "Byte") ? 8 : !strcmp(to, "Word") ? 16 :
             !strcmp(to, "Dword") || !strcmp(to, "DWord") || !strcmp(to, "DoubleWord") ? 32 : 0;
        if (!tw) return unreadable(c, "the function %s", fn), vnone();
        ssigned = !prefix_ci(fn, "SATURATEUNSIGNED") && (!prefix_ci(fn, "SATURATETO") || tsigned);
        if (ssigned) c->signed_ctx++;
        v = eval(c, arg0);
        if (ssigned) c->signed_ctx--;
        if (v.k == K_NONE) return v;
        if (v.k == K_BITS && ssigned) v = vint(fmt("(sext %d %s)", v.w, v.s));
        if (tsigned)
            return vbits(tw, fmt("(wrap %d (saturate %lld %lld %s))", tw, -(1ll << (tw - 1)), (1ll << (tw - 1)) - 1,
                                 as_int(v)));
        return vbits(tw, fmt("(saturate 0 %lld %s)", (1ll << tw) - 1, as_int(v)));
    }
    if (!strncmp(fn, "Load_", 5) && args && !c->code->nodes[args].next) {
        /* VMASKMOV's and VPMASKMOV's 'Load_32(mem + 4)': N bits at the address, read only where the
           statement runs (a lane its mask leaves out touches no memory) */
        int w = atoi(fn + 5);
        V ad;
        if (w != 8 && w != 16 && w != 32 && w != 64 && w != 128 && w != 256)
            return unreadable(c, "a load of %s bits", fn + 5), vnone();
        ad = eval(c, args);
        if (ad.k == K_NONE) return ad;
        return vbits(w, fmt("(mem %d %s)", w, as_int(ad)));
    }
    if (!strcmp(fn, "EffectiveAddress") && args && c->code->nodes[args].kind == X_NAME) {
        /* LEA's: the address of its memory operand, which defx86's memory form binds as <operand>-ea */
        k = operand_of(c, c->code->nodes[args].text);
        if (k < 0 || c->f->op[k].cls != CL_MEM) return unreadable(c, "an EffectiveAddress of no memory operand"), vnone();
        return vbits(sd_mode, fmt("%s-ea", c->f->op[k].name));
    }
    if (!strcmp(fn, "Pop") && !args) {
        /* RET's 'RIP := Pop()': the quadword at RSP, RSP after it (64-bit mode: 8 bytes, Vol. 1, 6.2.5) */
        Local* t;
        if (!c->out) return unreadable(c, "a Pop it can't place"), vnone();
        t = new_local(c, "popped");
        if (!t) return vnone();
        if (sd_mode == 32) {
            /* 32-bit mode: the operand size's bytes at ESP (Vol. 1, 6.2.5; a 32-bit stack) */
            int w = c->f->opsize ? c->f->opsize : 32;
            t->declared = 1, t->k = K_BITS, t->w = w;
            emit(c->out, c->ind, fmt("(setq %s (mem %d esp))", t->lisp, w));
            emit(c->out, c->ind, fmt("(setq esp (wrap 32 (+ esp %d)))", w / 8));
            return vbits(w, t->lisp);
        }
        t->declared = 1, t->k = K_BITS, t->w = 64;
        emit(c->out, c->ind, fmt("(setq %s (mem 64 rsp))", t->lisp));
        emit(c->out, c->ind, "(setq rsp (wrap 64 (+ rsp 8)))");
        return vbits(64, t->lisp);
    }
    if (!strcmp(fn, "MaskBit") && c->f->evex && args && !c->code->nodes[args].next) return vconst(1);
    if (!strcmp(fn, "ShadowStackEnabled") || !strcmp(fn, "EndbranchEnabledAndNotSuppressed") ||
        !strcmp(fn, "EndbranchEnabled"))
        return vconst(0); /* CET is off: the guest has no shadow stacks */
    if (!strcmp(fn, "Concat") && args && c->code->nodes[args].kind == X_NAME && c->code->nodes[args].next &&
        is_segment(c->code->nodes[args].text)) {
        /* POP's 'DEST := SS:RSP': the operand size's memory at the address (segments are flat in 64-bit mode, Vol.
           3A, 3.2.4; FS and GS bases are the memory operands', not these) */
        V ad = eval(c, c->code->nodes[args].next);
        int w = c->f->opsize ? c->f->opsize : 64;
        if (ad.k == K_NONE) return ad;
        return vbits(w, fmt("(mem %d %s)", w, as_int(ad)));
    }
    if (ieq(fn, "SignExtend") && args && !c->code->nodes[args].next && c->code->nodes[args].kind == X_BIN &&
        !strcmp(c->code->nodes[args].text, ">>")) {
        /* SignExtend(lhs >> rhs): arithmetic right shift of signed lhs by unsigned rhs (VPSRAVW/D/Q) */
        const XNode* sh = &c->code->nodes[args];
        int sc = c->signed_ctx;
        V lv, rv;
        c->signed_ctx = sc + 1;
        lv = eval(c, sh->a);
        c->signed_ctx = 0;
        rv = eval(c, sh->b);
        c->signed_ctx = sc;
        if (lv.k == K_NONE || rv.k == K_NONE) return vnone();
        if (lv.k == K_BITS) lv = vint(fmt("(sext %d %s)", lv.w, lv.s));
        return binop(c, ">>", 0, lv, rv);
    }
    {
        /* ZeroExtend's argument is read unsigned, also where the expression around it is read signed (a
           SaturateToSigned* argument: PMADDUBSW's unsigned bytes, L-97) */
        int sc = c->signed_ctx, zx = ieq(fn, "ZeroExtend") || ieq(fn, "ZERO_EXTEND") || ieq(fn, "ZeroExtend64") ||
                                     (!strcmp(fn, "src1extend") && (c->src1_sext < 0 || (!c->src1_sext && prefix_ci(c->f->mnem, "VPDPBUSD")))) ||
                                     (!strcmp(fn, "src2extend") && c->src2_sext < 0);
        if (zx) c->signed_ctx = 0;
        for (x = args; x && n < 4; x = c->code->nodes[x].next) a[n++] = eval(c, x);
        c->signed_ctx = sc;
    }
    for (k = 0; k < n; ++k)
        if (a[k].k == K_NONE) return vnone();
    for (k = 0; k < c->nprocs; ++k)
        if (!strcmp(c->procs[k].name, fn)) return inline_proc(c, &c->procs[k], a, n);
    if (global_proc(fn)) return inline_proc(c, global_proc(fn), a, n);
    /* ZeroExtend64(x), SignExtend64(x) (PMULUDQ's, PMULDQ's and VPMADD52*'s VEX sections): the extension to 64 bits */
    if ((ieq(fn, "ZeroExtend64") || ieq(fn, "SignExtend64")) && n == 1) {
        if (a[0].k != K_BITS) return a[0];
        if (fn[0] == 'Z' || fn[0] == 'z') return vbits(64, a[0].s);
        return vbits(64, fmt("(wrap 64 (sext %d %s))", a[0].w, a[0].s));
    }
    if ((ieq(fn, "ZeroExtend") || ieq(fn, "ZERO_EXTEND") || ieq(fn, "ZERO_EXTEND_TO_512") ||
         (!strcmp(fn, "src1extend") && (c->src1_sext < 0 || (!c->src1_sext && prefix_ci(c->f->mnem, "VPDPBUSD")))) ||
         (!strcmp(fn, "src2extend") && c->src2_sext < 0)) &&
        n >= 1) {
        int w = c->lane_on ? c->lane_w : c->assign_w ? c->assign_w : c->f->opsize ? c->f->opsize : c->f->vlen;
        if (n == 2 && const_of(a[1], &k)) w = (int)k;
        if (a[0].k == K_BITS) return vbits(a[0].w > w ? a[0].w : w, a[0].s);
        if (a[0].k == K_CONST) return a[0];
        return vbits(w, fmt("(wrap %d %s)", w, as_int(a[0])));
    }
    if ((ieq(fn, "SignExtend") || ieq(fn, "SIGN_EXTEND") ||
         (!strcmp(fn, "src1extend") && c->src1_sext > 0) ||
         (!strcmp(fn, "src2extend") && (c->src2_sext > 0 || (!c->src2_sext && prefix_ci(c->f->mnem, "VPDPBUSD"))))) &&
        n >= 1) {
        int w = c->f->opsize ? c->f->opsize : 64;
        if (n == 2 && const_of(a[1], &k)) w = (int)k;
        /* the value of the bits read as signed, exact; to a width given, its bits */
        if (a[0].k != K_BITS) return a[0];
        if (n == 2 && a[0].w >= w) return a[0];
        if (n == 2) return vbits(w, fmt("(wrap %d (sext %d %s))", w, a[0].w, a[0].s));
        return vint(fmt("(sext %d %s)", a[0].w, a[0].s));
    }
    if (!strcmp(fn, "gf2p8mul_byte") && n == 2)
        return vbits(8, fmt("(x86-gf2p8-mul %s %s)", as_bits(a[0], 8), as_bits(a[1], 8)));
    if ((!strcmp(fn, "affine_byte") || !strcmp(fn, "affine_inverse_byte")) && n == 3)
        return vbits(8, fmt("(x86-gf2p8-%s %s %s %s)", fn[7] == 'i' ? "affine-inv" : "affine",
                            as_bits(a[0], 64), as_bits(a[1], 8), as_bits(a[2], 8)));
    if ((!strcmp(fn, "lower_t") || !strcmp(fn, "SM4_SBOX")) && n == 1)
        return vbits(32, fmt("(x86-sm4-sbox %s)", as_bits(a[0], 32)));
    if (!strcmp(fn, "CLMUL64") && n == 2)
        return vbits(128, fmt("(clmul 64 %s %s)", a[0].s, a[1].s));
    if (!strcmp(fn, "CRC32_STEP") && n == 2 && a[1].k == K_BITS)
        return vbits(32, fmt("(crc32-le %s %s %d #x82F63B78)", as_bits(a[0], 32), a[1].s, a[1].w));
    if (!strcmp(fn, "ROL32") && n == 2) {
        char* x = as_bits(a[0], 32);
        if (const_of(a[1], &k)) {
            int s = (int)(k & 31);
            return s == 0 ? vbits(32, x) : vbits(32, fmt("(wrap 32 (logior (ash %s %d) (ash %s %d)))", x, s, x, s - 32));
        }
        return vbits(32, fmt("(let ((_r (logand %s 31))) (wrap 32 (logior (ash %s _r) (ash %s (- 0 (logand (- 32 _r) 31))))))",
                             as_int(a[1]), x, x));
    }
    if (!strcmp(fn, "ROR32") && n == 2) {
        char* x = as_bits(a[0], 32);
        if (const_of(a[1], &k)) {
            int s = (int)(k & 31);
            return s == 0 ? vbits(32, x) : vbits(32, fmt("(wrap 32 (logior (ash %s %d) (ash %s %d)))", x, -s, x, 32 - s));
        }
        return vbits(32, fmt("(let ((_r (logand %s 31))) (wrap 32 (logior (ash %s (- 0 _r)) (ash %s (logand (- 32 _r) 31)))))",
                             as_int(a[1]), x, x));
    }
    if (!strcmp(fn, "ROR64") && n == 2) {
        char* x = as_bits(a[0], 64);
        if (const_of(a[1], &k)) {
            int s = (int)(k & 63);
            return s == 0 ? vbits(64, x) : vbits(64, fmt("(wrap 64 (logior (ash %s %d) (ash %s %d)))", x, -s, x, 64 - s));
        }
        return vbits(64, fmt("(let ((_r (logand %s 63))) (wrap 64 (logior (ash %s (- 0 _r)) (ash %s (logand (- 64 _r) 63)))))",
                             as_int(a[1]), x, x));
    }
    if (!strcmp(fn, "convert_fp32_to_bfloat16") && n == 1)
        return vbits(16, fmt("(x86-fp32-to-bf16 %s)", as_bits(a[0], 32)));
    if (!strcmp(fn, "DPBF16PS") && n == 3)
        return vbits(32, fmt("(x86-dpbf16ps %s %s %s)", as_bits(a[0], 32), as_bits(a[1], 32), as_bits(a[2], 32)));
    if ((!strcmp(fn, "BROADCAST64") || !strcmp(fn, "BROADCAST32")) && n == 1)
        return a[0];
    if ((!strcmp(fn, "RoundToIntegerDP") || !strcmp(fn, "RoundToIntegerSP") || !strcmp(fn, "round_fp16_to_integer")) && n == 2) {
        int w = !strcmp(fn, "RoundToIntegerDP") ? 64 : !strcmp(fn, "RoundToIntegerSP") ? 32 : 16;
        c->used_float = 1;
        return vbits(w, fmt("(x86-fp-rndscale :f%d %s %s)", w, as_int(a[1]), as_bits(a[0], w)));
    }
    if ((!strcmp(fn, "ReduceArgumentDP") || !strcmp(fn, "ReduceArgumentSP") || !strcmp(fn, "reduce_fp16")) && n == 2) {
        int w = !strcmp(fn, "ReduceArgumentDP") ? 64 : !strcmp(fn, "ReduceArgumentSP") ? 32 : 16;
        c->used_float = 1;
        return vbits(w, fmt("(x86-fp-reduce :f%d %s %s)", w, as_int(a[1]), as_bits(a[0], w)));
    }
    if ((!strcmp(fn, "ConvertExpDPFP") || !strcmp(fn, "ConvertExpSPFP")) && n == 1) {
        int w = fn[10] == 'D' ? 64 : 32;
        c->used_float = 1;
        return vbits(w, fmt("(x86-fp-getexp :f%d %s)", w, as_bits(a[0], w)));
    }
    if ((!strcmp(fn, "GetMantDP") || !strcmp(fn, "GetMantSP") || !strcmp(fn, "GetMantFP16")) && n == 2) {
        int w = !strcmp(fn, "GetMantDP") ? 64 : !strcmp(fn, "GetMantSP") ? 32 : 16;
        c->used_float = 1;
        return vbits(w, fmt("(x86-fp-getmant :f%d %s %s)", w, as_int(a[1]), as_bits(a[0], w)));
    }
    if (!strcmp(fn, "SCALE") && n == 2 && a[0].k == K_BITS && (a[0].w == 32 || a[0].w == 64)) {
        c->used_float = 1;
        return vbits(a[0].w, fmt("(x86-fp-scalef :f%d %s %s%s)", a[0].w, a[0].s, as_bits(a[1], a[0].w), er_option(c)));
    }
    if (!strcmp(fn, "FIXUPIMM_DP") && n == 4) {
        c->used_float = 1;
        return vbits(64, fmt("(x86-fp-fixupimm :f64 %s %s %s %s)",
                             as_bits(a[0], 64), as_bits(a[1], 64), as_bits(a[2], 64), as_int(a[3])));
    }
    if ((!strcmp(fn, "byte_sign") || !strcmp(fn, "word_sign") || !strcmp(fn, "dword_sign")) && n == 2) {
        int w = fn[0] == 'b' ? 8 : fn[0] == 'w' ? 16 : 32;
        char* ctrl = as_bits(a[0], w);
        char* val = as_bits(a[1], w);
        return vbits(w, fmt("(if (< (sext %d %s) 0) (wrap %d (- 0 %s)) (if (= %s 0) 0 %s))",
                            w, ctrl, w, val, ctrl, val));
    }
    if ((ieq(fn, "MSB") || ieq(fn, "LSB")) && n == 1 && a[0].k == K_BITS)
        return vbits(1, fn[0] == 'M' || fn[0] == 'm' ? fmt("(bit-at %s %d)", a[0].s, a[0].w - 1) : fmt("(bit-at %s 0)", a[0].s));
    if (ieq(fn, "Bit") && n == 2) return vbits(1, fmt("(bit-at %s %s)", as_int(a[0]), as_int(a[1])));
    if (!strcmp(fn, "SInt") && n == 1) return a[0].k == K_BITS ? vint(fmt("(sext %d %s)", a[0].w, a[0].s)) : a[0];
    if (!strcmp(fn, "UInt") && n == 1) return a[0];
    if (!strcmp(fn, "IsZero") && n == 1) return vbool(fmt("(= %s 0)", as_int(a[0])));
    if ((!strcmp(fn, "BitCount") || !strcmp(fn, "POPCNT")) && n == 1 && a[0].k == K_BITS)
        return vbits(cwidth(a[0].w), fmt("(popcnt %d %s)", a[0].w, a[0].s));
    /* CPUID's leaves and XGETBV's extended control registers (the overrides CPUID.sdm, XGETBV.sdm): the machine's
       (x86-cpuid, x86-xcr, hooks state.lisp declares) */
    if (!strcmp(fn, "CPUID_INFO") && n == 3)
        return vbits(32, fmt("(x86-cpuid cpu %s %s %s)", as_int(a[0]), as_int(a[1]), as_int(a[2])));
    if (!strcmp(fn, "XCR") && n == 1) return vbits(64, fmt("(x86-xcr cpu %s)", as_int(a[0])));
    if (!strcmp(fn, "TruncateToOperandSize") && n == 1 && c->f->opsize)
        return vbits(c->f->opsize, as_bits(a[0], c->f->opsize));
    if (!strncmp(fn, "Truncate", 8) && n == 1) {
        const char* to = strstr(fn + 8, "To");
        if (to) {
            int tw = !strcmp(to + 2, "Byte") ? 8 : !strcmp(to + 2, "Word") ? 16 :
                     !strcmp(to + 2, "DWord") || !strcmp(to + 2, "DoubleWord") ? 32 : 0;
            if (tw) return vbits(tw, as_bits(a[0], tw));
        }
    }
    if (!strcmp(fn, "BitwiseXNOR") && n == 1) return vbits(1, fmt("(even-parity 8 %s)", as_int(a[0])));
    if (!strcmp(fn, "ABS") && n == 1)
        return vint(a[0].k == K_BITS ? fmt("(abs (sext %d %s))", a[0].w, a[0].s) : fmt("(abs %s)", as_int(a[0])));
    if (ieq(fn, "Concat") && n == 2 && a[1].k == K_BITS) {
        int w = a[0].k == K_BITS ? a[0].w + a[1].w : 0;
        char* s = fmt("(logior (ash %s %d) %s)", as_int(a[0]), a[1].w, a[1].s);
        return w ? vbits(w, s) : vint(s);
    }
    if (n == 1 && !strncmp(fn, "Convert_", 8) && strstr(fn, "_To_") && !strstr(fn, "fp16")) return convert(c, fn, a[0]);
    /* the AES transformations the AES-NI pages call by [FIPS197]'s names and do not define: src/isa/x86/aes.lisp's
       macros, on a 128-bit state or (SubWord, RotWord) a 32-bit word */
    if (n == 1) {
        static const char* const aes[][2] = {{"ShiftRows", "x86-aes-shift-rows"},
                                             {"InvShiftRows", "x86-aes-inv-shift-rows"},
                                             {"SubBytes", "x86-aes-sub-bytes"},
                                             {"InvSubBytes", "x86-aes-inv-sub-bytes"},
                                             {"MixColumns", "x86-aes-mix-columns"},
                                             {"InvMixColumns", "x86-aes-inv-mix-columns"},
                                             {"SubWord", "x86-aes-sub-word"},
                                             {"RotWord", "x86-aes-rot-word"}};
        size_t j;
        for (j = 0; j < sizeof aes / sizeof aes[0]; ++j)
            if (!strcmp(fn, aes[j][0])) {
                int w = !strcmp(fn, "SubWord") || !strcmp(fn, "RotWord") ? 32 : 128;
                if (a[0].k != K_BITS || a[0].w > w)
                    return unreadable(c, "the function %s of no %d-bit value", fn, w), vnone();
                return vbits(w, fmt("(%s %s)", aes[j][1], a[0].s));
            }
    }
    /* F16C's conversions (VCVTPH2PS's, VCVTPS2PH's vCvt_h2s and vCvt_s2h): fp.lisp's x86-fp-cvt16; _FP_Imm rounds
       as the immediate's bits 1:0 say (VCVTPS2PH's Table 5-3), _FP_Mxcsr as MXCSR.RC */
    if (n == 1 && (!strcmp(fn, "Cvt_Half_Precision_To_Single_Precision") ||
                   !strcmp(fn, "Cvt_Single_Precision_To_Half_Precision_FP_Imm") ||
                   !strcmp(fn, "Cvt_Single_Precision_To_Half_Precision_FP_Mxcsr"))) {
        int to16 = fn[4] == 'S', w = to16 ? 32 : 16;
        const char* imm = NULL;
        if (a[0].k != K_BITS || a[0].w != w) return unreadable(c, "a conversion of no %d-bit value", w), vnone();
        if (strstr(fn, "_Imm")) {
            for (k = 0; k < c->f->nops; ++k)
                if (c->f->op[k].cls == CL_IMM) imm = c->f->op[k].name;
            if (!imm) return unreadable(c, "the function %s in a form with no immediate", fn), vnone();
        }
        c->used_float = 1;
        return vbits(to16 ? 16 : 32, fmt("(x86-fp-cvt16 %s (%s)%s%s%s)", to16 ? ":f16 :f32" : ":f32 :f16", a[0].s,
                                         imm ? " :rc (bit-field " : "", imm ? imm : "", imm ? " 0 2)" : ""));
    }
    /* COMISD's OrderedCompare(DEST[63:0], SRC[63:0]), UCOMISD's UnorderedCompare: x86-fp-compare's code (0
       unordered, 1 greater, 2 less, 3 equal); ROUNDSD's RoundToInteger(SRC[63:0], ROUND_CONTROL): x86-fp-round */
    if (c->er && (!strcmp(fn, "OrderedCompare") || !strcmp(fn, "UnorderedCompare") || !strcmp(fn, "RoundToInteger") ||
                  !strcmp(fn, "MIN") || !strcmp(fn, "MAX")))
        return unreadable(c, "the function %s in an embedded rounding", fn), vnone();
    if (c->fp && n == 2 && (!strcmp(fn, "OrderedCompare") || !strcmp(fn, "UnorderedCompare")) && a[0].k == K_BITS &&
        a[1].k == K_BITS && a[0].w == a[1].w && (a[0].w == 32 || a[0].w == 64)) {
        c->used_float = 1;
        return vint(fmt("(x86-fp-compare :f%d %s (%s %s))", a[0].w, fn[0] == 'O' ? ":signaling" : ":quiet", a[0].s,
                        a[1].s));
    }
    if (c->fp && n == 2 && !strcmp(fn, "RoundToInteger") && a[0].k == K_BITS && (a[0].w == 32 || a[0].w == 64)) {
        c->used_float = 1;
        return vbits(a[0].w, fmt("(x86-fp-round :f%d %s (%s))", a[0].w, as_int(a[1]), a[0].s));
    }
    /* a floating-point page's functions: SQRT, an IEEE primitive; MIN and MAX, the procedures the pages define
       (MINPD's 'MIN(SRC1, SRC2) { IF ((SRC1 = 0.0) and (SRC2 = 0.0)) THEN DEST := SRC2; ... }'), written out as
       x86-fp-min and x86-fp-max (src/isa/x86/fp.lisp) */
    if (c->fp && n == 1 && ieq(fn, "SQRT") && a[0].k == K_BITS && (a[0].w == 32 || a[0].w == 64)) {
        c->used_float = 1;
        return vbits(a[0].w, fmt("(x86-fp fsqrt :f%d (%s)%s)", a[0].w, a[0].s, er_option(c)));
    }
    if (c->fp && n == 2 && (!strcmp(fn, "MIN") || !strcmp(fn, "MAX")) && a[0].k == K_BITS && a[1].k == K_BITS &&
        a[0].w == a[1].w && (a[0].w == 32 || a[0].w == 64)) {
        c->used_float = 1;
        return vbits(a[0].w, fmt("(x86-fp-%s :f%d (%s %s))", fn[1] == 'I' ? "min" : "max", a[0].w, a[0].s, a[1].s));
    }
    unreadable(c, "the function %s", fn);
    return vnone();
}

/* two expressions the same tree (a slice's bounds i+31 and i) */
static int same_tree(const XCode* code, unsigned a, unsigned b) {
    const XNode *x = &code->nodes[a], *y = &code->nodes[b];
    if (x->kind != y->kind) return 0;
    switch (x->kind) {
    case X_NUM: return x->value == y->value;
    case X_NAME: return !strcmp(x->text, y->text);
    case X_BIN: return !strcmp(x->text, y->text) && same_tree(code, x->a, y->a) && same_tree(code, x->b, y->b);
    case X_SLICE:
        return same_tree(code, x->a, y->a) && same_tree(code, x->b, y->b) && same_tree(code, x->c, y->c);
    default: return 0;
    }
}

static V slice(Cx* c, unsigned base, unsigned hi_x, unsigned lo_x, int index) {
    V hi = eval(c, hi_x), lo = index ? hi : eval(c, lo_x);
    long long h, l;
    const XNode* bn = &c->code->nodes[base];
    V v;
    if (hi.k == K_NONE || lo.k == K_NONE) return vnone();
    if (const_of(hi, &h) && const_of(lo, &l)) {
        if (h < l) { /* TEST's TEMP[0:7] */
            long long t = h;
            h = l;
            l = t;
        }
        h += c->slice_shift;
        l += c->slice_shift;
        if (h - l + 1 > 512 || l < 0 || h >= 512) return unreadable(c, "a slice it can't place"), vnone();
        if (index && bn->kind == X_NAME && c->f->evex && bn->text[0] == 'k' && bn->text[1] >= '1' &&
            bn->text[1] <= '7' && !bn->text[2])
            return vconst(1);
        /* a lane or sub-slice inside a VMAP's body */
        if (c->lane_on && bn->kind == X_NAME && l >= c->lane_lo && h < c->lane_lo + c->lane_w &&
            ((local(c, bn->text) && local(c, bn->text)->k == K_BITS && local(c, bn->text)->declared &&
              !local(c, bn->text)->lane_src[0]) ||
             (!local(c, bn->text) && operand_of(c, bn->text) >= 0))) {
            const char* p = lane_param(c, local(c, bn->text) ? local(c, bn->text)->lisp
                                                             : c->f->op[operand_of(c, bn->text)].name);
            long long slo = l - c->lane_lo;
            int sw = (int)(h - l + 1);
            char* s;
            if (!p) return unreadable(c, "a lane of too many operands"), vnone();
            s = sw == c->lane_w ? (char*)p
                : slo == 0      ? fmt("(wrap %d %s)", sw, p)
                                : fmt("(bit-field %s %lld %d)", p, slo, sw);
            if (c->signed_ctx || (c->sig && sw >= 8)) return vint(fmt("(sext %d %s)", sw, s));
            return vbits(sw, s);
        }
        {
            /* the base read as it is; the slice's bits are what is signed */
            int sc = c->signed_ctx;
            c->signed_ctx = 0;
            v = eval(c, base);
            c->signed_ctx = sc;
        }
        if (v.k == K_NONE) return v;
        if (bn->kind == X_NAME && h >= 64) {
            Local* l = local(c, bn->text);
            if (l && l->declared && l->w < (h >= 128 ? 256 : 128)) {
                l->k = K_BITS;
                l->w = h >= 128 ? 256 : 128;
            }
        }
        if (v.k == K_CONST) return vconst((v.c >> l) & (h - l + 1 >= 63 ? -1ll : (1ll << (h - l + 1)) - 1));
        {
            int w = (int)(h - l + 1);
            char* s;
            if (index) s = fmt("(bit-at %s %lld)", as_int(v), l);
            else if (l == 0)
                s = v.k == K_BITS && v.w <= w ? v.s : fmt("(wrap %d %s)", w, as_int(v));
            else
                s = fmt("(bit-field %s %lld %d)", as_int(v), l, w);
            if (c->signed_ctx && w > 1) return vint(fmt("(sext %d %s)", w, s));
            if (c->sig && w >= 8 && bn->kind == X_NAME && operand_of(c, bn->text) >= 0 &&
                c->f->op[operand_of(c, bn->text)].cls == CL_VEC)
                return vint(fmt("(sext %d %s)", w, s));
            return vbits(w, s);
        }
    }
    /* a slice at a run-time place: [i+K:i] */
    v = eval(c, base);
    if (v.k == K_NONE) return v;
    if (index) return vbits(1, fmt("(bit-at %s %s)", as_int(v), as_int(lo)));
    {
        const XNode* hn = &c->code->nodes[hi_x];
        if (hn->kind == X_BIN && !strcmp(hn->text, "+") && same_tree(c->code, hn->a, lo_x) &&
            c->code->nodes[hn->b].kind == X_NUM) {
            int w = (int)c->code->nodes[hn->b].value + 1;
            return vbits(w, fmt("(bit-field %s %s %d)", as_int(v), as_int(lo), w));
        }
        if (hn->kind == X_BIN && !strcmp(hn->text, "-") && c->code->nodes[hn->b].kind == X_NUM &&
            c->code->nodes[hn->b].value == 1) {
            /* TEMP[START+LEN-1:START] (BEXTR's) */
            const XNode* sum = &c->code->nodes[hn->a];
            if (sum->kind == X_BIN && !strcmp(sum->text, "+") && same_tree(c->code, sum->a, lo_x)) {
                V len = eval(c, sum->b);
                if (len.k == K_NONE) return len;
                return vint(fmt("(ldb (byte %s %s) %s)", as_int(len), as_int(lo), as_int(v)));
            }
        }
    }
    unreadable(c, "a slice of a width known at run time");
    return vnone();
}

/* 'DEST[FPUControlWord]' (FLDENV, FNSTENV): a field of the environment's image in memory, whose layout is a figure
   of Volume 1 (8-9 to 8-12): not read (guest.lisp writes those forms) */
static int env_field(Cx* c, unsigned x) {
    const XNode* n = &c->code->nodes[x];
    if (!x || n->kind != X_INDEX) return 0;
    n = &c->code->nodes[n->b];
    return n->kind == X_NAME && (fpu_word(n->text) >= 0 || fpu_pointer(n->text));
}

static V eval(Cx* c, unsigned x) {
    if (env_field(c, x)) return unreadable(c, "a field of the x87 environment image"), vnone();
    if (x && c->code->nodes[x].kind == X_INDEX && c->code->nodes[c->code->nodes[x].a].kind == X_INDEX &&
        c->code->nodes[c->code->nodes[c->code->nodes[x].a].a].kind == X_NAME && c->kl > 0 && c->vl > 0) {
        /* VPTERNLOGD's 'DEST[j][k]': bit k of lane j */
        const XNode* in = &c->code->nodes[c->code->nodes[x].a];
        V j = eval(c, in->b), k = eval(c, c->code->nodes[x].b), base = eval(c, in->a);
        if (j.k == K_NONE || k.k == K_NONE || base.k == K_NONE) return vnone();
        if (j.k == K_CONST && k.k == K_CONST)
            return vbits(1, fmt("(bit-at %s %lld)", as_int(base), j.c * (c->vl / c->kl) + k.c));
    }
    if (x && c->code->nodes[x].kind == X_INDEX && c->code->nodes[c->code->nodes[x].a].kind == X_NAME) {
        char bn[48];
        int ew = element_of(c->code->nodes[c->code->nodes[x].a].text, bn, sizeof bn);
        if (ew) {
            int sc = c->signed_ctx;
            V b, i;
            char* s;
            c->signed_ctx = 0;
            b = read_name(c, bn);
            i = eval(c, c->code->nodes[x].b);
            c->signed_ctx = sc;
            if (b.k == K_NONE || i.k == K_NONE) return vnone();
            if (i.k == K_CONST) {
                long long off = i.c * ew;
                s = off == 0 ? fmt("(wrap %d %s)", ew, as_int(b)) : fmt("(bit-field %s %lld %d)", as_int(b), off, ew);
            } else
                s = fmt("(ldb (byte %d (* %d %s)) %s)", ew, ew, as_int(i), as_int(b));
            if (c->signed_ctx && ew > 1) return vint(fmt("(sext %d %s)", ew, s));
            return vbits(ew, s);
        }
    }
    if (x && c->code->nodes[x].kind == X_INDEX && c->code->nodes[c->code->nodes[x].a].kind == X_NAME &&
        !strcmp(c->code->nodes[c->code->nodes[x].a].text, "Memory")) {
        /* 'Memory[SS:RSP]' read: the operand size's memory at the address */
        const XNode* ix = &c->code->nodes[c->code->nodes[x].b];
        int w = c->f->opsize ? c->f->opsize : 64;
        V ad = (ix->kind == X_CALL && !strcmp(ix->text, "Concat") && ix->a && c->code->nodes[ix->a].kind == X_NAME &&
                is_segment(c->code->nodes[ix->a].text))
                   ? eval(c, c->code->nodes[ix->a].next)
                   : eval(c, c->code->nodes[x].b);
        if (ad.k == K_NONE) return ad;
        return vbits(w, fmt("(mem %d %s)", w, as_int(ad)));
    }
    const XNode* n = &c->code->nodes[x];
    if (!x) return unreadable(c, "an empty expression"), vnone();
    switch (n->kind) {
    case X_NUM:
        if (n->value > 0x3FFFFFFFFFFFFFFFull) {
            V v = {K_INT, 0, 0, NULL};
            v.s = fmt("%llu", n->value);
            v.k = K_BITS;
            v.w = 64;
            return v;
        }
        return vconst((long long)n->value);
    case X_NAME: return read_name(c, n->text);
    case X_BIN: {
        V a, b;
        /* INSERTPS's 'IF (SRC = REG)': is the r/m operand a register (defx86 binds rm-reg-p: 1 in the register
           function, 0 in the memory one) */
        if (!strcmp(n->text, "=") && c->code->nodes[n->b].kind == X_NAME && !strcmp(c->code->nodes[n->b].text, "REG") &&
            c->code->nodes[n->a].kind == X_NAME && operand_of(c, c->code->nodes[n->a].text) >= 0)
            return vbool("(= rm-reg-p 1)");
        a = eval(c, n->a), b = eval(c, n->b);
        return binop(c, n->text, n->sign, a, b);
    }
    case X_UN: {
        V a = eval(c, n->a);
        if (a.k == K_NONE) return a;
        if (n->text[0] == '-') {
            if (a.k == K_CONST) return vconst(-a.c);
            return vint(fmt("(- %s)", as_int(a)));
        }
        if (a.k == K_BOOL) return vbool(fmt("(not %s)", a.s));
        if (a.k == K_CONST && (a.c == 0 || a.c == 1)) return vconst(!a.c);
        if (a.k == K_BITS) return vbits(a.w, fmt("(wrap %d (lognot %s))", a.w, a.s));
        if (a.k == K_INT && c->f->opsize) return vbits(c->f->opsize, fmt("(wrap %d (lognot %s))", c->f->opsize, a.s));
        unreadable(c, "a NOT of a value of no width");
        return vnone();
    }
    case X_CALL: return call(c, n->text, n->a);
    case X_SLICE: return slice(c, n->a, n->b, n->c, 0);
    case X_INDEX: return slice(c, n->a, n->b, n->b, 1);
    case X_TERN: {
        V g = eval(c, n->a);
        if (g.k == K_NONE) return g;
        if (g.k == K_CONST) return eval(c, g.c ? n->b : n->c);
        {
            V t = eval(c, n->b), f = eval(c, n->c);
            char* cond = as_bool(c, g);
            if (t.k == K_NONE || f.k == K_NONE) return vnone();
            if (t.k == K_BITS && f.k == K_BITS && t.w == f.w) return vbits(t.w, fmt("(if %s %s %s)", cond, t.s, f.s));
            return vint(fmt("(if %s %s %s)", cond, as_int(t), as_int(f)));
        }
    }
    case X_PROSE: return prose_cond(c, n->text);
    default: unreadable(c, "an expression of kind %d", n->kind); return vnone();
    }
}

/* ---- conditions in words ---- */

static V prose_atom(Cx* c, const char* t0) {
    char buf[200];
    const char* t = t0;
    size_t n;
    while (*t == ' ' || *t == '(') ++t;
    n = strlen(t);
    if (n >= sizeof buf) n = sizeof buf - 1;
    memcpy(buf, t, n);
    buf[n] = 0;
    while (n && (buf[n - 1] == ' ' || buf[n - 1] == ')')) buf[--n] = 0;
    if (ihas(buf, "64 - bit mode") || ihas(buf, "64-bit mode") || ihas(buf, "ia - 32e mode") || ihas(buf, "ia-32e mode") ||
        ihas(buf, "64 - Bit Mode"))
        return vconst(sd_mode == 64);
    if (c->fp && (strstr(buf, " OP3 ") || strstr(buf, " OP5 "))) {
        /* CMPSD's 'DEST[63:0] OP3 SRC[63:0]': the predicate the page's CASE gives OP3 (imm8[2:0]) or OP5
           (imm8[4:0]), x86-fp-cmp */
        const char* op = strstr(buf, " OP3 ") ? strstr(buf, " OP3 ") : strstr(buf, " OP5 ");
        int bits = op[3] == '3' ? 3 : 5, k;
        V v[2], imm = read_name(c, "imm8");
        for (k = 0; k < 2; ++k) {
            XCode code = {0};
            char src[200];
            unsigned st;
            const XCode* saved = c->code;
            snprintf(src, sizeof src, "_c := (%.*s);", k ? (int)strlen(op + 5) : (int)(op - buf), k ? op + 5 : buf);
            st = x_parse(&code, src);
            if (!st || code.nodes[st].kind != X_ASSIGN || code.nodes[code.nodes[st].b].kind == X_PROSE) {
                x_code_free(&code);
                return unreadable(c, "a comparison's operand: %s", src), vnone();
            }
            c->code = &code;
            v[k] = eval(c, code.nodes[st].b);
            c->code = saved;
            x_code_free(&code);
            if (v[k].k == K_NONE) return vnone();
        }
        if (v[0].k != K_BITS || v[1].k != K_BITS || v[0].w != v[1].w || (v[0].w != 32 && v[0].w != 64) || imm.k == K_NONE)
            return unreadable(c, "a comparison of no float lanes"), vnone();
        c->used_float = 1;
        return vbool(fmt("(= (x86-fp-cmp :f%d (bit-field %s 0 %d) (%s %s)) 1)", v[0].w, as_int(imm), bits, v[0].s, v[1].s));
    }
    if (ieq(buf, "byte operation")) return vconst(c->f->opsize == 8);
    /* the EVEX sections' 'SRC2 *is a register*' / 'SRC2 *is memory*' / 'SRC3 is broadcast memop' */
    if (strchr(buf, '*') && (ihas(buf, " is a register") || ihas(buf, " is register"))) {
        char nm[48];
        size_t l = strcspn(buf, " *");
        int k2;
        if (l >= sizeof nm) return unreadable(c, "a condition in words: %s", buf), vnone();
        memcpy(nm, buf, l);
        nm[l] = 0;
        k2 = operand_of(c, nm);
        if (k2 < 0) return unreadable(c, "a register test of no operand: %s", buf), vnone();
        if (!c->f->op[k2].mem) return vconst(1);
        return vbool("(= rm-reg-p 1)");
    }
    if (ihas(buf, "is memory") || ihas(buf, "is a memory")) {
        char nm[48];
        const char* b = buf + strspn(buf, "* ");
        size_t l = strcspn(b, " *");
        int k2;
        if (l >= sizeof nm) return unreadable(c, "a condition in words: %s", buf), vnone();
        memcpy(nm, b, l);
        nm[l] = 0;
        k2 = operand_of(c, nm);
        if (k2 < 0) return unreadable(c, "a memory test of no operand: %s", buf), vnone();
        if (!c->f->op[k2].mem) return vconst(0);
        return vbool("(= rm-reg-p 0)");
    }
    if (ihas(buf, "is broadcast memop")) return vconst(0); /* broadcast (EVEX.b=1) is not modelled */
    if (prefix_ci(buf, "MASKBIT") && (buf[7] == ' ' || buf[7] == '(' || !buf[7])) return vconst(c->f->evex);
    /* 'j * is even *' (EVEX VFMADDSUB/VFMSUBADD) */
    if (strchr(buf, '*') && (ihas(buf, "* is even *") || ihas(buf, "*is even*"))) {
        char nm[48];
        size_t l = strcspn(buf, " *");
        if (l > 0 && l < sizeof nm) {
            V v;
            memcpy(nm, buf, l);
            nm[l] = 0;
            v = read_name(c, nm);
            if (v.k == K_CONST) return vconst((v.c & 1) == 0);
            if (v.k != K_NONE) return vbool(fmt("(= (logand %s 1) 0)", as_int(v)));
        }
    }
    /* '*no writemask*', '*no controlmask*', '*zeroing*', '*zeroing-masking*', '*merging-masking*' */
    if (strchr(buf, '*')) {
        /* the words between the stars, collapsing spaces around '-' ('* merging - masking *' -> 'merging-masking') */
        char w[64];
        const char* b = buf + strspn(buf, "* ");
        const char* end = buf + strlen(buf);
        size_t o = 0;
        while (end > b && (end[-1] == '*' || end[-1] == ' ')) --end;
        while (b < end && o + 1 < sizeof w) {
            if (*b == ' ' && b + 1 < end && b[1] == '-') {
                ++b;
                continue;
            }
            if (*b == '-' && b + 1 < end && b[1] == ' ') {
                w[o++] = '-';
                b += 2;
                continue;
            }
            w[o++] = *b++;
        }
        w[o] = 0;
        if (ieq(w, "no writemask") || ieq(w, "no controlmask")) return vconst(c->f->evex);
        if (ieq(w, "zeroing") || ieq(w, "zeroing-masking")) return vconst(0);
        if (ieq(w, "merging-masking")) return vconst(1);
        /* VPDPB[SU,UU,SS]D[,S] and VPDPW[SU,US,UU]D[,S]: mnemonic encodes src1/src2 signedness and saturation */
        if (prefix_ci(c->f->mnem, "VPDP") && strlen(c->f->mnem) >= 8) {
            const char* m = c->f->mnem;
            if (ieq(w, "src1 is signed")) return vconst(m[5] == 'S');
            if (ieq(w, "src2 is signed")) return vconst(m[6] == 'S');
            if (ieq(w, "saturating") || ieq(w, "saturating version")) return vconst(m[strlen(m) - 1] == 'S');
            if (ieq(w, "uu instruction version")) return vconst(m[5] == 'U' && m[6] == 'U');
        }
    }
    /* branches: a near one (the far forms' operands, m16:64, are not read as forms); relative when the form has a
       rel operand; RET's near return its C3/C2 opcode, with an immediate C2's */
    if (ieq(buf, "near jump") || ieq(buf, "near call")) return vconst(1);
    if (ieq(buf, "near relative jump") || ieq(buf, "near relative call")) {
        int k2, rel = 0;
        for (k2 = 0; k2 < c->f->nops; ++k2)
            if (c->f->op[k2].cls == CL_REL) rel = 1;
        return vconst(rel);
    }
    /* a string instruction's element: MOVSB's 'Byte move', STOSQ's 'Quadword store' */
    if (string_form(c) && (ihas(buf, "byte ") || ihas(buf, "word ") || ihas(buf, "doubleword ") ||
                           ihas(buf, "quadword ")) &&
        (ihas(buf, " move") || ihas(buf, " store") || ihas(buf, " load") || ihas(buf, " comparison") ||
         ihas(buf, " scan") || ihas(buf, " compare"))) {
        int w = ihas(buf, "quadword") ? 64 : ihas(buf, "doubleword") ? 32 : ihas(buf, "word") ? 16 : 8;
        return vconst(c->f->opsize == w);
    }
    /* CBW's 'OperandSize = 32, Instruction = CWDE': a comma is AND; the instruction its mnemonic */
    if (strstr(buf, ", ")) return prose_cond(c, buf);
    if (!strncmp(buf, "Instruction = ", 14) || !strncmp(buf, "instruction = ", 14)) {
        const char* m = buf + 14;
        if (strcmp(m, "near return") && strcmp(m, "far return")) return vconst(!strcmp(m, c->f->mnem));
    }
    if (ieq(buf, "instruction = far return"))
        return vconst(strstr(c->f->opcode, "CB") != NULL || strstr(c->f->opcode, "CA") != NULL);
    if (ieq(buf, "target mode = Compatibility mode") || ieq(buf, "far jump") || ieq(buf, "far call")) return vconst(0);
    if (ieq(buf, "instruction = near return"))
        return vconst(strstr(c->f->opcode, "C3") != NULL || strstr(c->f->opcode, "C2") != NULL);
    if (ieq(buf, "instruction has immediate operand")) {
        int k2, imm = 0;
        for (k2 = 0; k2 < c->f->nops; ++k2)
            if (c->f->op[k2].cls == CL_IMM) imm = 1;
        return vconst(imm);
    }
    /* checks 64-bit mode doesn't make: no code segment limit (Vol. 3A, 5.3.1), the guest's addresses are canonical
       and its stacks large enough (the kit's flat guest memory has no limits to fault on) */
    if (ihas(buf, "within code segment limit") || ihas(buf, "outside code segment limit") ||
        ihas(buf, "is not canonical") || ihas(buf, "stack not large enough") ||
        ihas(buf, "not within stack limits"))
        return vconst(0);
    if (ihas(buf, "operandsize is 64")) return vconst(c->f->opsize == 64); /* ADCX's 'OperandSize is 64-bit' */
    if (ieq(buf, "condition") || ieq(buf, "condition true")) {
        XCode code = {0};
        char src[160];
        unsigned st;
        V v;
        const XCode* saved = c->code;
        if (!c->f->cond[0]) return unreadable(c, "a condition the row doesn't give"), vnone();
        snprintf(src, sizeof src, "_c := (%s);", c->f->cond);
        st = x_parse(&code, src);
        if (!st || code.nodes[st].kind != X_ASSIGN || code.nodes[code.nodes[st].b].kind == X_PROSE) {
            x_code_free(&code);
            return unreadable(c, "the condition %s", c->f->cond), vnone();
        }
        c->code = &code;
        v = eval(c, code.nodes[st].b);
        c->code = saved;
        /* the parse's names are freed with it: the Lisp text is the evaluator's own */
        x_code_free(&code);
        return v.k == K_NONE ? v : vbool(as_bool(c, v));
    }
    if (ihas(buf, "instruction is ")) {
        /* 'instruction is SAL or SHL' */
        const char* p = strstr(buf, "is ") + 3;
        char word[32];
        int any = 0;
        while (*p) {
            size_t l = 0;
            while (*p == ' ') ++p;
            while (p[l] && p[l] != ' ' && l + 1 < sizeof word) word[l] = p[l], ++l;
            word[l] = 0;
            p += l;
            if (!strcmp(word, "or") || !strcmp(word, "OR") || !l) continue;
            if (!strcmp(word, c->f->mnem)) any = 1;
        }
        return vconst(any);
    }
    {
        /* an expression after all (a part of a conjunction the whole of which wasn't one) */
        XCode code = {0};
        char src[260];
        unsigned st;
        snprintf(src, sizeof src, "_c := (%s);", buf);
        st = x_parse(&code, src);
        if (st && code.nodes[st].kind == X_ASSIGN && code.nodes[code.nodes[st].b].kind != X_PROSE) {
            const XCode* saved = c->code;
            V v;
            c->code = &code;
            v = eval(c, code.nodes[st].b);
            c->code = saved;
            x_code_free(&code);
            return v;
        }
        x_code_free(&code);
    }
    if (sd_mode == 64 && ieq(buf, "FS / GS segment base address") &&
        (strstr(c->f->mnem, "FS") || strstr(c->f->mnem, "GS")))
        return vbits(64, strstr(c->f->mnem, "FS") ? "(x86-fsbase cpu)" : "(x86-gsbase cpu)");
    unreadable(c, "a condition in words: %s", buf);
    return vnone();
}

static V prose_cond(Cx* c, const char* text) {
    /* CVTSI2SD's 'IF 64-Bit Mode And OperandSize = 64': 'And' too */
    static const char* const ors[] = {" or ", " OR ", " Or ", NULL};
    static const char* const ands[] = {" and ", " AND ", " And ", ", ", NULL};
    int k;
    if (ihas(text, "instruction is ")) return prose_atom(c, text);
    for (k = 0; ors[k]; ++k) {
        const char* p = strstr(text, ors[k]);
        if (p) {
            char* left = sd_dupn(text, (size_t)(p - text));
            V a = prose_cond(c, left), b = prose_cond(c, p + strlen(ors[k]));
            free(left);
            return binop(c, "OR", 0, a, b);
        }
    }
    for (k = 0; ands[k]; ++k) {
        const char* p = strstr(text, ands[k]);
        if (p) {
            char* left = sd_dupn(text, (size_t)(p - text));
            V a = prose_cond(c, left), b = prose_cond(c, p + strlen(ands[k]));
            free(left);
            return binop(c, "AND", 0, a, b);
        }
    }
    return prose_atom(c, text);
}

/* ---- statements ---- */

static void emit(Buf* out, int ind, const char* text) {
    buf_fmt(out, "\n%*s%s", ind, "", text);
}

static void exec_list(Cx* c, Buf* out, int ind, unsigned s);
static void assign(Cx* c, Buf* out, int ind, unsigned s);
static void materialize(Cx* c, Buf* out, int ind, unsigned s);

/* the lines of s two columns further in */
static char* indent2(const char* s) {
    Buf b = {0};
    for (; *s; ++s) {
        buf_add(&b, s, 1);
        if (*s == '\n') buf_str(&b, "  ");
    }
    return b.s ? b.s : sd_dup("");
}

/* the names a list of statements assigns (a slice's base's too) */
static void assigned(const XCode* code, unsigned s, const char** names, int* n, int max) {
    for (; s; s = code->nodes[s].next) {
        const XNode* x = &code->nodes[s];
        if (x->kind == X_ASSIGN) {
            const XNode* t = &code->nodes[x->a];
            const char* name = NULL;
            int i;
            if (t->kind == X_NAME) name = t->text;
            else if ((t->kind == X_SLICE || t->kind == X_INDEX) && code->nodes[t->a].kind == X_NAME)
                name = code->nodes[t->a].text;
            else if (t->kind == X_CALL && t->a && code->nodes[t->a].kind == X_NAME)
                name = code->nodes[t->a].text;
            if (name) {
                for (i = 0; i < *n; ++i)
                    if (!strcmp(names[i], name)) break;
                if (i == *n && *n < max) names[(*n)++] = name;
            }
        } else if (x->kind == X_IF) {
            assigned(code, x->b, names, n, max);
            assigned(code, x->c, names, n, max);
        } else if (x->kind == X_WHILE) {
            assigned(code, x->b, names, n, max);
        } else if (x->kind == X_FOR) {
            assigned(code, x->c, names, n, max);
        } else if (x->kind == X_CASE) {
            unsigned a;
            for (a = x->b; a; a = code->nodes[a].next) assigned(code, code->nodes[a].b, names, n, max);
        }
    }
}

/* the temporaries a choice or loop at run time assigns become variables before it: a constant one is set */
static void materialize(Cx* c, Buf* out, int ind, unsigned s) {
    const char* names[64];
    int n = 0, i;
    assigned(c->code, s, names, &n, 64);
    for (i = 0; i < n; ++i) {
        Local* l = local(c, names[i]);
        if (l && l->k == K_CONST && !l->declared) {
            l->declared = 1;
            l->k = K_INT;
            emit(out, ind, fmt("(setq %s %lld)", l->lisp, l->c));
        }
    }
}

/* a sum or difference whose flags the prose wants: ADD (a + b), ADC (a + b + CF), SUB (a - b), SBB (a - (b + CF)),
   NEG (-a), INC (a + 1), DEC (a - 1). 1 with the terms' Lisp, 0 when the value is not one */
static int arith(Cx* c, unsigned x, int* sub, char** ta, char** tb, char** tc) {
    const XNode* n = &c->code->nodes[x];
    *tc = NULL;
    if (n->kind == X_UN && n->text[0] == '-') {
        V a = eval(c, n->a);
        if (a.k == K_NONE) return 0;
        *sub = 1, *ta = "0", *tb = as_int(a);
        return 1;
    }
    if (n->kind != X_BIN || (strcmp(n->text, "+") && strcmp(n->text, "-"))) return 0;
    *sub = n->text[0] == '-';
    {
        const XNode* l = &c->code->nodes[n->a];
        const XNode* r = &c->code->nodes[n->b];
        V a, b, cin;
        if (!*sub && l->kind == X_BIN && !strcmp(l->text, "+")) {
            /* (a + b) + cin */
            a = eval(c, l->a), b = eval(c, l->b), cin = eval(c, n->b);
            if (a.k == K_NONE || b.k == K_NONE || cin.k == K_NONE) return 0;
            *ta = as_int(a), *tb = as_int(b), *tc = as_int(cin);
            return 1;
        }
        if (*sub && r->kind == X_BIN && !strcmp(r->text, "+")) {
            /* a - (b + cin) */
            a = eval(c, n->a), b = eval(c, r->a), cin = eval(c, r->b);
            if (a.k == K_NONE || b.k == K_NONE || cin.k == K_NONE) return 0;
            *ta = as_int(a), *tb = as_int(b), *tc = as_int(cin);
            return 1;
        }
        a = eval(c, n->a), b = eval(c, n->b);
        if (a.k == K_NONE || b.k == K_NONE) return 0;
        *ta = as_int(a), *tb = as_int(b);
        return 1;
    }
}

static int wants_result_flags(Cx* c) {
    int k;
    for (k = 0; k < NFLAG; ++k)
        if (c->cls[k] == 'R' && !c->op_sets[k]) return 1;
    return 0;
}

/* stores: "var value" pairs (up to two) of an assignment of v to the target; the width of what is stored, 0 none */
typedef struct {
    char* var[2];
    char* val[2];
    int n;
    int w;        /* the width of the result (for its flags), 0 when it is no result */
    char* readback; /* the stored value, read back (for SF, ZF, PF) */
    int local_new; /* a temporary */
} Store;

static int target_store(Cx* c, unsigned t, V v, Store* st, int whole_only) {
    const XNode* n = &c->code->nodes[t];
    int k, w, lo;
    memset(st, 0, sizeof *st);
    if (env_field(c, t)) return unreadable(c, "a field of the x87 environment image"), 0;
    if (n->kind == X_NAME) {
        Local* l = local(c, n->text);
        if (!l) {
            k = operand_of(c, n->text);
            if (k >= 0) {
                const Opnd* o = &c->f->op[k];
                if (o->cls == CL_ONE || o->cls == CL_REL) return unreadable(c, "an assignment to an immediate"), 0;
                if (!o->write) {
                    /* an operand the instruction only reads (SHLD's 'COUNT := COUNT MOD 64' of CL or an imm8):
                       a temporary of that name from here on */
                    Local* sh = new_local(c, n->text);
                    if (!sh) return 0;
                    sh->k = v.k == K_CONST ? K_INT : v.k == K_BOOL ? K_INT : v.k;
                    sh->w = v.w;
                    sh->declared = 1;
                    st->var[0] = sh->lisp, st->n = 1, st->readback = sh->lisp;
                    st->val[0] = sh->k == K_BITS ? as_bits(v, sh->w) : as_int(v);
                    st->w = sh->k == K_BITS ? sh->w : 0;
                    return 1;
                }
                st->var[0] = (char*)o->name, st->val[0] = as_bits(v, o->sext ? o->sext : o->width), st->n = 1;
                st->w = o->width, st->readback = (char*)o->name;
                return 1;
            }
            k = gpr_of(n->text, &w, &lo);
            if (k >= 0) {
                char* r = gpr_lisp(k);
                st->var[0] = r, st->n = 1, st->w = w;
                if (w == sd_mode) st->val[0] = as_bits(v, w), st->readback = r;
                else if (w == 32) st->val[0] = as_bits(v, 32), st->readback = fmt("(wrap 32 %s)", r);
                else {
                    st->val[0] = fmt("(dpb %s (byte %d %d) %s)", as_int(v), w, lo, r);
                    st->readback = lo ? fmt("(bit-field %s %d %d)", r, lo, w) : fmt("(wrap %d %s)", w, r);
                }
                return 1;
            }
            if (sd_mode == 64 && (!strcmp(n->text, "RIP") || !strcmp(n->text, "EIP"))) {
                st->var[0] = "rip", st->val[0] = as_bits(v, 64), st->n = 1, st->w = 0;
                return 1;
            }
            if (sd_mode == 32 && !strcmp(n->text, "EIP")) {
                st->var[0] = "eip", st->val[0] = as_bits(v, 32), st->n = 1, st->w = 0;
                return 1;
            }
            if (!strcmp(n->text, "MXCSR")) {
                st->var[0] = "mxcsr", st->val[0] = as_bits(v, 32), st->n = 1, st->w = 0;
                return 1;
            }
            k = fpu_word(n->text);
            if (k >= 0) {
                st->var[0] = (char*)k_fpu_words[k], st->val[0] = as_bits(v, 16), st->n = 1, st->w = 0;
                return 1;
            }
            if (fpu_pointer(n->text)) return st->n = 0, 1; /* not kept (above) */
            k = flag_of(n->text);
            if (k >= 0) {
                st->var[0] = (char*)k_lflags[k], st->val[0] = as_bits(v, 1), st->n = 1;
                c->op_sets[k] = 1;
                return 1;
            }
            if ((!strncmp(n->text, "DEST", 4) || !strncmp(n->text, "SRC", 3)) &&
                !(c->operation && strstr(c->operation, "DEST2")))
                return unreadable(c, "the operand %s", n->text), 0;
            l = new_local(c, n->text);
            if (!l) return 0;
            st->local_new = 1;
        }
        /* a temporary */
        if (l->k == K_NONE || (l->k == K_CONST && !l->declared)) {
            if (v.k == K_CONST && !c->rt) {
                l->k = K_CONST, l->c = v.c, l->declared = 0;
                st->n = 0;
                return 1;
            }
            if (l->k == K_NONE) {
                l->k = v.k == K_CONST ? K_INT : v.k;
                l->w = v.w;
            } else
                l->k = K_INT;
            l->declared = 1;
        }
        if (v.k == K_CONST && !c->rt) l->c = v.c, l->has_c = 1;
        else l->has_c = 0;
        if (v.k == K_INT && v.sgn) l->sgn = 1;
        st->var[0] = l->lisp, st->n = 1, st->readback = l->lisp;
        if (l->k == K_BITS) st->val[0] = as_bits(v, l->w), st->w = l->w;
        else if (l->k == K_BOOL) st->val[0] = as_bool(c, v);
        else {
            st->val[0] = as_int(v), st->w = c->f->opsize;
            /* a sum kept in a temporary (CMP's) has the operand size: its
               flags are read from the value at that width (L-10) */
            if (st->w) st->readback = fmt("(wrap %d %s)", st->w, l->lisp);
        }
        return 1;
    }
    if (whole_only) return 0;
    if (n->kind == X_INDEX && c->code->nodes[n->a].kind == X_INDEX &&
        c->code->nodes[c->code->nodes[n->a].a].kind == X_NAME && c->kl > 0 && c->vl > 0) {
        /* VPTERNLOGD's 'DEST[j][k] := bit': single bit j*(VL/KL)+k of DEST */
        const XNode* in = &c->code->nodes[n->a];
        V j = eval(c, in->b), k = eval(c, n->b), cur = read_name(c, c->code->nodes[in->a].text);
        Store bs;
        if (j.k != K_CONST || k.k != K_CONST || cur.k == K_NONE)
            return unreadable(c, "a 2D bit assignment it can't place"), 0;
        v = vint(fmt("(dpb %s (byte 1 %lld) %s)", as_int(v), j.c * (c->vl / c->kl) + k.c, as_int(cur)));
        if (cur.k == K_BITS) v.k = K_BITS, v.w = cur.w;
        if (!target_store(c, in->a, v, &bs, 1)) return 0;
        *st = bs;
        st->w = 0;
        return 1;
    }
    if (n->kind == X_CALL && !strcmp(n->text, "Concat")) {
        /* RDX:RAX := v, ADCX's CF:DEST := v: the high part the bits above the low part's width */
        unsigned a = n->a, b = c->code->nodes[a].next;
        V lo = vnone();
        Store sa, sb;
        char* x;
        int wb;
        if (!b) return unreadable(c, "a pair"), 0;
        lo = eval(c, b);
        if (lo.k != K_BITS) return unreadable(c, "a pair whose low part has no width"), 0;
        wb = lo.w;
        x = as_int(v);
        if (!target_store(c, b, vbits(wb, fmt("(wrap %d %s)", wb, x)), &sb, 1)) return 0;
        if (!target_store(c, a, vint(fmt("(ash %s %d)", x, -wb)), &sa, 1)) return 0;
        if (sa.n != 1 || sb.n != 1) return unreadable(c, "a pair it can't place"), 0;
        st->n = 2;
        st->var[0] = sb.var[0], st->val[0] = sb.val[0];
        st->var[1] = sa.var[0], st->val[1] = sa.val[0];
        st->w = 0;
        return 1;
    }
    if (n->kind == X_SLICE || n->kind == X_INDEX || (n->kind == X_CALL && ieq(n->text, "Bit"))) {
        unsigned base, hx, lx;
        V h, l;
        long long hi, lo2;
        Store bs;
        V cur;
        if (n->kind == X_CALL) {
            base = n->a;
            hx = lx = c->code->nodes[n->a].next;
            if (!hx) return unreadable(c, "a Bit of one argument"), 0;
        } else {
            base = n->a, hx = n->b, lx = n->kind == X_SLICE ? n->c : n->b;
        }
        if (c->code->nodes[base].kind != X_NAME) return unreadable(c, "a slice assignment it can't place"), 0;
        h = eval(c, hx), l = n->kind == X_SLICE ? eval(c, lx) : h;
        if (h.k == K_NONE || l.k == K_NONE) return 0;
        {
            /* L-37: a temporary set a slice at a time ('TEMP[255:0] := SRC1[255:0]', VINSERTF128; 'TEMP0[31:0]
               := ...', VPMULHW; INSERTPS's 'TMP2[31:0] := TMP'): a variable as wide as the highest slice so far, 0
               before its first */
            const char* bn = c->code->nodes[base].text;
            Local* tl = local(c, bn);
            long long hh, ll;
            if ((prefix_ci(bn, "TEMP") || !strncmp(bn, "TMP", 3)) && const_of(h, &hh) && const_of(l, &ll)) {
                if (hh < ll) hh = ll;
                if (!tl && operand_of(c, bn) < 0) {
                    tl = new_local(c, bn);
                    if (!tl) return 0;
                    tl->declared = 1, tl->k = K_BITS, tl->w = (int)hh + 1;
                }
                if (tl && tl->k == K_BITS && tl->declared && tl->w < hh + 1) tl->w = (int)hh + 1;
            }
        }
        cur = read_name(c, c->code->nodes[base].text);
        if (cur.k == K_NONE) return 0;
        if (const_of(h, &hi) && const_of(l, &lo2)) {
            int w2;
            if (hi < lo2) {
                long long tt = hi;
                hi = lo2, lo2 = tt;
            }
            w2 = (int)(hi - lo2 + 1);
            if (lo2 < 0 || hi >= 512 || w2 > 512) return unreadable(c, "a slice it can't place"), 0;
            if (cur.k == K_BITS && cur.w > 0 && c->f->nops > 0 && operand_of(c, c->code->nodes[base].text) >= 0) {
                int maxw = (cur.w == 32 && sd_mode == 64 && c->f->op[0].cls == CL_GPR) ? 64 : cur.w;
                if (hi >= maxw) return unreadable(c, "a slice it can't place"), 0;
            }
            v = vint(fmt("(dpb %s (byte %d %lld) %s)", as_int(v), w2, lo2, as_int(cur)));
        } else if (lx == hx || n->kind != X_SLICE) {
            v = vint(fmt("(dpb %s (byte 1 %s) %s)", as_int(v), as_int(l), as_int(cur)));
        } else {
            const XNode* hn = &c->code->nodes[hx];
            if (hn->kind == X_BIN && !strcmp(hn->text, "+") && same_tree(c->code, hn->a, lx) &&
                c->code->nodes[hn->b].kind == X_NUM)
                v = vint(fmt("(dpb %s (byte %d %s) %s)", as_int(v), (int)c->code->nodes[hn->b].value + 1, as_int(l),
                             as_int(cur)));
            else if (const_of(h, &hi))
                /* BZHI's DEST[OperandSize-1:N] */
                v = vint(fmt("(dpb %s (byte (- %lld %s) %s) %s)", as_int(v), hi + 1, as_int(l), as_int(l), as_int(cur)));
            else
                return unreadable(c, "a slice assignment of a width known at run time"), 0;
        }
        if (cur.k == K_BITS) v.k = K_BITS, v.w = cur.w; /* the deposit keeps the base's width */
        if (!target_store(c, base, v, &bs, 1)) {
            if (!c->why) unreadable(c, "a slice of %s", c->code->nodes[base].text);
            return 0;
        }
        *st = bs;
        st->w = 0; /* a part: no result */
        return 1;
    }
    unreadable(c, "an assignment to %s", n->kind == X_PROSE ? n->text : "this");
    return 0;
}

static int mentions_maxvl(const XCode* code, unsigned x) {
    const XNode* n;
    if (!x) return 0;
    n = &code->nodes[x];
    if (n->kind == X_NAME) return !strcmp(n->text, "MAXVL") || !strcmp(n->text, "VLMAX") || !strcmp(n->text, "MAX_VL") ||
                                  !strcmp(n->text, "MAXKL") || !strcmp(n->text, "MAX_KL");
    if (n->kind == X_PROSE) return strstr(n->text, "MAXVL") || strstr(n->text, "VLMAX") || strstr(n->text, "MAX_VL") ||
                                   strstr(n->text, "MAXKL") || strstr(n->text, "MAX_KL");
    return mentions_maxvl(code, n->a) || ((n->kind == X_BIN || n->kind == X_SLICE || n->kind == X_INDEX) &&
                                          (mentions_maxvl(code, n->b) || mentions_maxvl(code, n->c)));
}

static void assign(Cx* c, Buf* out, int ind, unsigned s) {
    const XNode* x = &c->code->nodes[s];
    const XNode* t = &c->code->nodes[x->a];
    int sub = 0, k, isarith = 0, result;
    char *ta = NULL, *tb = NULL, *tc = NULL;
    V v;
    Store st;
    Buf line = {0};
    if (t->kind == X_NAME && (!strcmp(t->text, "src1extend") || !strcmp(t->text, "src2extend")) &&
        c->code->nodes[x->b].kind == X_NAME &&
        (!strcmp(c->code->nodes[x->b].text, "SIGN_EXTEND") || !strcmp(c->code->nodes[x->b].text, "ZERO_EXTEND"))) {
        int val = c->code->nodes[x->b].text[0] == 'S' ? 1 : -1;
        if (t->text[3] == '1') c->src1_sext = val;
        else c->src2_sext = val;
        return;
    }
    if (sd_mode == 64 && t->kind == X_PROSE && ieq(t->text, "FS / GS segment base address") &&
        (strstr(c->f->mnem, "FS") || strstr(c->f->mnem, "GS"))) {
        v = eval(c, x->b);
        if (v.k == K_NONE) return;
        emit(out, ind, fmt("(setf (%s cpu) %s)", strstr(c->f->mnem, "FS") ? "x86-fsbase" : "x86-gsbase", as_bits(v, 64)));
        return;
    }
    if (mentions_maxvl(c->code, x->a)) {
        /* The bits above the form's vector length are the write-back's (defx86). 'DEST[MAXVL-1:k] := v'
           with k below it also writes DEST[VL-1:k] (VMOVQ's 'DEST[MAXVL-1:64] := 0', L-42; VPMOVDB's
           'DEST[MAXVL-1:VL/4] := 0'): that part is stored as 'DEST[VL-1:k] := v'. */
        int vl = 128;
        V lov = t->kind == X_SLICE ? eval(c, t->c) : vnone();
        /* an xmm destination only, at a byte boundary (a ymm form given a VEX.128 section, PUNPCKHDQ's
           'DEST[MAXVL-1:127]', are not this) */
        if (lov.k == K_CONST && (int)lov.c < vl && lov.c >= 0 && lov.c % 8 == 0 && c->f->nops > 0 &&
            c->f->op[0].cls == CL_VEC && c->f->op[0].width == 128 && c->code->nodes[t->a].kind == X_NAME &&
            !mentions_maxvl(c->code, t->a) && c->code->nodes[x->b].kind == X_NUM && c->code->nodes[x->b].value == 0) {
            XCode tmp = {0};
            unsigned st2;
            char src[128];
            const XCode* saved = c->code;
            snprintf(src, sizeof src, "%s[%d:%d] := 0;", c->code->nodes[t->a].text, vl - 1, (int)lov.c);
            st2 = x_parse(&tmp, src);
            if (!st2) return unreadable(c, "a store below MAXVL");
            c->code = &tmp;
            assign(c, out, ind, st2);
            c->code = saved;
            x_code_free(&tmp);
        }
        return;
    }
    if (t->kind == X_NAME && !strcmp(t->text, "VL") && c->f->vlen && c->code->nodes[x->b].kind == X_PROSE) return;
    if (c->code->nodes[x->b].kind == X_NAME && ieq(c->code->nodes[x->b].text, "undefined")) {
        /* 'OF := undefined': core's (undefined 1) (docs/norm.md, topic 6) */
        k = t->kind == X_NAME ? flag_of(t->text) : -1;
        if (k >= 0) {
            c->undefined[k] = 1;
            emit(out, ind, fmt("(setq %s (undefined 1))", k_lflags[k]));
        } else
            return unreadable(c, "an undefined value of %s", t->kind == X_NAME ? t->text : "this");
        return;
    }
    c->assign_w = 0;
    if (t->kind == X_SLICE) {
        V hv = eval(c, t->b), lv = eval(c, t->c);
        if (hv.k == K_CONST && lv.k == K_CONST && hv.c >= lv.c) c->assign_w = (int)(hv.c - lv.c + 1);
    } else if (t->kind == X_INDEX && c->code->nodes[t->a].kind == X_NAME) {
        char bn[48];
        int ew = element_of(c->code->nodes[t->a].text, bn, sizeof bn);
        if (ew) c->assign_w = ew;
    }
    v = eval(c, x->b);
    c->assign_w = 0;
    if (v.k == K_NONE) {
        if (!c->why) unreadable(c, "a value of no meaning");
        return;
    }
    if (t->kind == X_INDEX && c->code->nodes[t->a].kind == X_NAME) {
        char bn[48];
        int ew = element_of(c->code->nodes[t->a].text, bn, sizeof bn);
        if (ew) {
            /* 'DEST.byte[i] := v': the element deposited in the name's value */
            V cur = read_name(c, bn), i = eval(c, t->b);
            XCode tmp = {0};
            unsigned st2;
            char src[96];
            Store bs;
            if (cur.k == K_NONE || i.k == K_NONE) return;
            snprintf(src, sizeof src, "%s := 0;", bn);
            st2 = x_parse(&tmp, src);
            if (!st2) return unreadable(c, "an element store");
            {
                const XCode* saved = c->code;
                V nv = vbits(cur.k == K_BITS ? cur.w : 128,
                             i.k == K_CONST ? fmt("(dpb %s (byte %d %lld) %s)", as_bits(v, ew), ew, ew * i.c, as_int(cur))
                                            : fmt("(dpb %s (byte %d (* %d %s)) %s)", as_bits(v, ew), ew, ew, as_int(i), as_int(cur)));
                c->code = &tmp;
                if (!target_store(c, tmp.nodes[st2].a, nv, &bs, 1)) {
                    c->code = saved;
                    x_code_free(&tmp);
                    return;
                }
                c->code = saved;
            }
            x_code_free(&tmp);
            if (bs.n) {
                Buf line = {0};
                int k2;
                buf_str(&line, bs.n > 1 ? "(psetq" : "(setq");
                for (k2 = 0; k2 < bs.n; ++k2) buf_fmt(&line, " %s %s", bs.var[k2], bs.val[k2]);
                buf_str(&line, ")");
                emit(out, ind, line.s);
                free(line.s);
            }
            return;
        }
    }
    if (t->kind == X_NAME && string_operand(c, t->text)) {
        emit(out, ind, fmt("(set-mem %d %s %s)", c->f->opsize, string_operand(c, t->text), as_bits(v, c->f->opsize)));
        return;
    }
    if (t->kind == X_NAME && (!strcmp(t->text, "RFLAGS") || !strcmp(t->text, "EFLAGS"))) {
        /* POPF's 'RFLAGS := Pop()' at CPL 3 and SAHF's write: the bits it may write that the model keeps, the
           status flags and DF (bits 0 2 4 6 7 10 11), bit 1 set; every other bit as it was. A system model's
           EFLAGS also holds TF, IF, IOPL and NT, and SAHF does not change them ([SDM] SAHF) */
        emit(out, ind, fmt("(set-reg %s (logior 2 (logand (reg %s) %s) (logand %s #xCD5)))",
                           sd_mode == 64 ? "rflags" : "eflags", sd_mode == 64 ? "rflags" : "eflags",
                           sd_mode == 64 ? "#xFFFFFFFFFFFFF32A" : "#xFFFFF32A", as_int(v)));
        return;
    }
    if (t->kind == X_NAME && (!strcmp(t->text, "DF") || !strcmp(t->text, "EFLAGS.DF") || !strcmp(t->text, "RFLAGS.DF"))) {
        emit(out, ind, fmt("(set-reg-field %s df %s)", sd_mode == 64 ? "rflags" : "eflags", as_bits(v, 1)));
        return;
    }
    if (t->kind == X_INDEX && c->code->nodes[t->a].kind == X_NAME && !strcmp(c->code->nodes[t->a].text, "MEM")) {
        /* VPSCATTERDD's and the masked stores' 'MEM[address] := SRC[i+31:i]': a store of the value's width at
           the address, nothing else of the operand touched */
        V ad = eval(c, t->b);
        if (ad.k == K_NONE) return;
        if (v.k != K_BITS) {
            unreadable(c, "a MEM store of a value with no width");
            return;
        }
        emit(out, ind, fmt("(set-mem %d %s %s)", v.w, as_int(ad), v.s));
        return;
    }
    if (t->kind == X_INDEX && c->code->nodes[t->a].kind == X_NAME && !strcmp(c->code->nodes[t->a].text, "Memory")) {
        /* PUSH's 'Memory[SS:RSP] := SRC': a store of the operand size at the address (flat segments) */
        const XNode* ix = &c->code->nodes[t->b];
        int w = c->f->opsize ? c->f->opsize : 64;
        V ad;
        if (ix->kind == X_CALL && !strcmp(ix->text, "Concat") && ix->a && c->code->nodes[ix->a].kind == X_NAME &&
            is_segment(c->code->nodes[ix->a].text))
            ad = eval(c, c->code->nodes[ix->a].next);
        else
            ad = eval(c, t->b);
        if (ad.k == K_NONE) return;
        emit(out, ind, fmt("(set-mem %d %s %s)", w, as_int(ad), as_bits(v, w)));
        return;
    }
    if (!target_store(c, x->a, v, &st, 0)) return;
    if (!st.n) return;
    /* the result of the instruction: an operand, a register, or a sum kept in a temporary (CMP's) */
    result = st.w && wants_result_flags(c) && flag_of(t->kind == X_NAME ? t->text : "") < 0;
    {
        /* a string instruction's RSI and RDI steps are not its result (its comparison's temporary is) */
        int gw, glo;
        if (result && string_form(c) && t->kind == X_NAME && gpr_of(t->text, &gw, &glo) >= 0) result = 0;
    }
    if (result) {
        isarith = arith(c, x->b, &sub, &ta, &tb, &tc);
        /* a temporary is the result when it is a new sum (CMP's temp) */
        if (t->kind == X_NAME && local(c, t->text) && !(st.local_new && isarith)) result = 0;
    }
    if (result && isarith && c->unchanged_if && !c->rt) {
        unreadable(c, "the flags of a sum that leaves them unchanged at times");
        return;
    }
    buf_str(&line, (result && isarith) || st.n > 1 ? "(psetq" : "(setq");
    for (k = 0; k < st.n; ++k) buf_fmt(&line, " %s %s", st.var[k], st.val[k]);
    if (result && isarith) {
        const char* carry = sub ? "borrow-out" : "carry-out";
        const char* ovf = sub ? "sub-overflow" : "add-overflow";
        int w = st.w;
        for (k = 0; k < NFLAG; ++k) {
            if (c->cls[k] != 'R' || c->op_sets[k]) continue;
            if (k == 0) buf_fmt(&line, "\n%*scf (%s %d %s %s%s%s)", ind + 6, "", carry, w, ta, tb, tc ? " " : "", tc ? tc : "");
            if (k == 5) buf_fmt(&line, "\n%*sof (%s %d %s %s%s%s)", ind + 6, "", ovf, w, ta, tb, tc ? " " : "", tc ? tc : "");
            if (k == 2) buf_fmt(&line, "\n%*saf (%s 4 %s %s%s%s)", ind + 6, "", carry, ta, tb, tc ? " " : "", tc ? tc : "");
            if (k == 0 || k == 5 || k == 2) c->result_done[k] = 1;
        }
    }
    buf_str(&line, ")");
    emit(out, ind, line.s);
    free(line.s);
    if (result && st.readback && (isarith || !c->res_arith)) {
        /* SF, ZF and PF are read from it at the end (sd_semantics) */
        c->res_readback = st.readback;
        c->res_w = st.w;
        c->res_arith = isarith;
    }
    if (!c->rt && t->kind == X_NAME && c->code->nodes[x->b].kind == X_SLICE &&
        c->code->nodes[c->code->nodes[x->b].a].kind == X_NAME &&
        operand_of(c, c->code->nodes[c->code->nodes[x->b].a].text) >= 0) {
        size_t tn = strlen(t->text);
        if (tn > 0 && t->text[tn - 1] >= '0' && t->text[tn - 1] <= '9') {
            Local* ll = local(c, t->text);
            V hv = eval(c, c->code->nodes[x->b].b), lv = eval(c, c->code->nodes[x->b].c);
            if (ll && hv.k == K_CONST && lv.k == K_CONST && hv.c >= lv.c) {
                snprintf(ll->lane_src, sizeof ll->lane_src, "%s", c->code->nodes[c->code->nodes[x->b].a].text);
                ll->lane_lo = (int)lv.c + c->slice_shift;
                ll->lane_w = (int)(hv.c - lv.c + 1);
            }
        }
    } else if (t->kind == X_NAME && local(c, t->text)) {
        local(c, t->text)->lane_src[0] = 0;
    }
}

/* a lane statement: an assignment, or an IF whose THEN and ELSE are one assignment each to the same slice (PMAXSB's
   'IF DEST[7:0] > SRC[7:0] THEN DEST[7:0] := DEST[7:0]; ELSE DEST[7:0] := SRC[7:0]; FI;'): the (first) assignment, or 0 */
static unsigned lane_assign(const XCode* code, unsigned s) {
    const XNode* x = &code->nodes[s];
    if (x->kind == X_ASSIGN) return s;
    if (x->kind == X_IF && x->b && x->c && !code->nodes[x->b].next && !code->nodes[x->c].next &&
        code->nodes[x->b].kind == X_ASSIGN && code->nodes[x->c].kind == X_ASSIGN) {
        const XNode* ta = &code->nodes[code->nodes[x->b].a];
        const XNode* tb = &code->nodes[code->nodes[x->c].a];
        if (ta->kind == X_SLICE && tb->kind == X_SLICE && code->nodes[ta->a].kind == X_NAME &&
            code->nodes[tb->a].kind == X_NAME && !strcmp(code->nodes[ta->a].text, code->nodes[tb->a].text) &&
            code->nodes[ta->b].kind == X_NUM && code->nodes[tb->b].kind == X_NUM &&
            code->nodes[ta->b].value == code->nodes[tb->b].value && code->nodes[ta->c].kind == X_NUM &&
            code->nodes[tb->c].kind == X_NUM && code->nodes[ta->c].value == code->nodes[tb->c].value)
            return x->b;
    }
    return 0;
}

/* a run of lane assignments DEST[(k+1)w-1:kw] := f(lanes k) over the whole vector, as one VMAP: the number of
   statements it takes, 0 when the run is not one */
static int lanes(Cx* c, Buf* out, int ind, unsigned s) {
    const XCode* code = c->code;
    const XNode* t;
    const char* base;
    int opk, w = 0, count = 0, gap = 0, vlen;
    long long expect = 0;
    unsigned u, stmts[64];
    char* first = NULL;
    char params[4][16];
    int nparams = 0, i;
    if (!lane_assign(code, s)) return 0;
    t = &code->nodes[code->nodes[lane_assign(code, s)].a];
    if (t->kind != X_SLICE || code->nodes[t->a].kind != X_NAME) return 0;
    base = code->nodes[t->a].text;
    opk = operand_of(c, base);
    if (local(c, base)) {
        /* a procedure's DEST */
        if (local(c, base)->k != K_BITS || local(c, base)->w < 128) return 0;
        vlen = local(c, base)->w;
        opk = -1;
    } else if (opk < 0 || c->f->op[opk].cls != CL_VEC)
        return 0;
    else
        vlen = c->f->op[opk].width;
    for (u = s; u && count < 64; u = code->nodes[u].next) {
        const XNode* y = &code->nodes[u];
        const XNode* ty;
        long long h, l;
        unsigned as = lane_assign(code, u);
        if (!as) break;
        y = &code->nodes[u];
        ty = &code->nodes[code->nodes[as].a];
        if (ty->kind != X_SLICE || code->nodes[ty->a].kind != X_NAME || strcmp(code->nodes[ty->a].text, base)) break;
        if (code->nodes[ty->b].kind != X_NUM || code->nodes[ty->c].kind != X_NUM) break;
        h = (long long)code->nodes[ty->b].value, l = (long long)code->nodes[ty->c].value;
        if (!count) {
            w = (int)(h - l + 1);
            if (l != 0) return 0; /* a run starts at lane 0 */
        }
        if (h - l + 1 != w || w <= 0) break;
        if (l != expect) {
            if (y->repeat && !gap && l > expect && (l - expect) % w == 0) gap = 1;
            else
                break;
        }
        expect = h + 1;
        stmts[count++] = u;
    }
    if (count < 1 || expect != vlen || (count == 1 && w == vlen)) return 0;
    if (w != 8 && w != 16 && w != 32 && w != 64) return 0;
    /* each lane's value, its slices of the operands the lambda's parameters */
    for (i = 0; i < count; ++i) {
        const XNode* ty = &code->nodes[code->nodes[lane_assign(code, stmts[i])].a];
        const XNode* st = &code->nodes[stmts[i]];
        V v;
        const char* saved = c->why;
        c->lane_on = 1, c->lane_lo = (int)code->nodes[ty->c].value, c->lane_w = w, c->nlane_ops = 0;
        if (st->kind == X_IF) {
            /* IF lane-cond THEN DEST[lane] := a ELSE DEST[lane] := b FI: (if cond a b) */
            V g = eval(c, st->a), a = eval(c, code->nodes[st->b].b), b = eval(c, code->nodes[st->c].b);
            if (g.k == K_NONE || a.k == K_NONE || b.k == K_NONE) v = vnone();
            else
                v = vint(fmt("(if %s %s %s)", as_bool(c, g), as_int(a), as_int(b)));
        } else
            v = eval(c, st->b);
        c->lane_on = 0;
        if (c->why != saved || v.k == K_NONE) {
            c->why = saved;
            if (gap) return unreadable(c, "an elided repetition of lanes it can't read"), count;
            return 0;
        }
        {
            char* text = v.k == K_BOOL ? fmt("(b2i %s)", v.s) : v.s;
            if (!i) {
                first = text;
                nparams = c->nlane_ops;
                memcpy(params, c->lane_ops, sizeof params);
            } else if (strcmp(first, text) || nparams != c->nlane_ops || memcmp(params, c->lane_ops, sizeof params)) {
                if (gap) return unreadable(c, "an elided repetition of lanes that differ"), count;
                return 0;
            }
        }
    }
    {
        Buf l = {0};
        static const char* const names[4] = {"a", "b", "c", "d"};
        buf_fmt(&l, "(setq %s (%s %d (lambda (", opk >= 0 ? c->f->op[opk].name : local(c, base)->lisp,
                vlen == 256 ? "x86-vmap256" : "vmap", w);
        for (i = 0; i < nparams; ++i) buf_fmt(&l, "%s%s", i ? " " : "", names[i]);
        buf_fmt(&l, ") %s)", first);
        for (i = 0; i < nparams; ++i) buf_fmt(&l, " %s", params[i]);
        buf_str(&l, "))");
        if (!nparams) {
            free(l.s);
            return 0;
        }
        emit(out, ind, l.s);
        free(l.s);
    }
    return count;
}


/* ---- loops in closed form ---- */

/* the statements of a loop body with the IFs the form decides taken: into list; 0 when one is decided at run time */
static int flat_body(Cx* c, unsigned s, unsigned* list, int* n, int max) {
    for (; s; s = c->code->nodes[s].next) {
        const XNode* x = &c->code->nodes[s];
        if (x->kind == X_ASSIGN) {
            if (*n == max) return 0;
            list[(*n)++] = s;
        } else if (x->kind == X_IF) {
            const char* saved = c->why;
            V g = eval(c, x->a);
            c->why = saved;
            if (g.k != K_CONST) return 0;
            if (!flat_body(c, g.c ? x->b : x->c, list, n, max)) return 0;
        } else
            return 0;
    }
    return 1;
}

/* x is NAME op NUM: the name, else NULL */
static const char* name_op_num(const XCode* code, unsigned x, const char* op, XU64 num) {
    const XNode* n = &code->nodes[x];
    if (n->kind != X_BIN || strcmp(n->text, op) || code->nodes[n->a].kind != X_NAME || code->nodes[n->b].kind != X_NUM ||
        code->nodes[n->b].value != num)
        return NULL;
    return code->nodes[n->a].text;
}

/* SAL's, SHR's, SAR's, ROL's, ROR's 'WHILE (tempCOUNT != 0) DO ... tempDEST := tempDEST * 2 ... tempCOUNT :=
   tempCOUNT - 1 OD': the shift or rotation by the count in one step (ASH, ROTL, ROTR); what the body sets from the
   value (CF := MSB(tempDEST)) is what it sets on the last step, from the value one step short. 1 when it is one */
static int closed_shift(Cx* c, Buf* out, int ind, unsigned s) {
    const XCode* code = c->code;
    const XNode* x = &code->nodes[s];
    unsigned list[16];
    int n = 0, i, kind = 0, w0, lo0; /* kind: 1 shl, 2 shr, 3 sar, 4 rol, 5 ror */
    const char *cnt, *val = NULL, *tmp = NULL;
    Local *lc, *lv;
    V nv;
    if (!(cnt = name_op_num(code, x->a, "!=", 0))) return 0;
    if (!flat_body(c, x->b, list, &n, 16)) return 0;
    lc = local(c, cnt);
    if (!lc) return 0;
    /* the counter's step, the value's step, a temporary of the value's top or bottom bit (ROL's tempCF) */
    for (i = 0; i < n; ++i) {
        const XNode* a = &code->nodes[list[i]];
        const XNode* t = &code->nodes[a->a];
        const XNode* v = &code->nodes[a->b];
        if (t->kind != X_NAME) return 0;
        if (!strcmp(t->text, cnt)) {
            if (!name_op_num(code, a->b, "-", 1) || strcmp(name_op_num(code, a->b, "-", 1), cnt)) return 0;
            continue;
        }
        if (name_op_num(code, a->b, "*", 2) && !strcmp(name_op_num(code, a->b, "*", 2), t->text)) {
            kind = 1, val = t->text;
            continue;
        }
        if (name_op_num(code, a->b, "/", 2) && !strcmp(name_op_num(code, a->b, "/", 2), t->text)) {
            kind = v->sign == 1 ? 3 : 2, val = t->text;
            continue;
        }
        if (v->kind == X_BIN && !strcmp(v->text, "+") && name_op_num(code, v->a, "*", 2) &&
            code->nodes[v->b].kind == X_NAME && tmp && !strcmp(code->nodes[v->b].text, tmp)) {
            kind = 4, val = t->text; /* (tempDEST * 2) + tempCF */
            continue;
        }
        if (v->kind == X_BIN && !strcmp(v->text, "+") && name_op_num(code, v->a, "/", 2) && tmp &&
            code->nodes[v->b].kind == X_BIN && !strcmp(code->nodes[v->b].text, "<<")) {
            /* (tempDEST / 2) + (ZeroExtend(tempCF) << (SIZE - 1)): ROR's, not RCR's (whose bit is CF's) */
            const XNode* in = &code->nodes[code->nodes[v->b].a];
            if (in->kind == X_CALL && in->a) in = &code->nodes[in->a];
            if (in->kind != X_NAME || strcmp(in->text, tmp)) return 0;
            kind = 5, val = t->text;
            continue;
        }
        if (flag_of(t->text) >= 0) {
            /* a value of the last step (CF := MSB(tempDEST)); not RCL's CF := tempCF, carried from step to step */
            if (tmp && code->nodes[a->b].kind == X_NAME && !strcmp(code->nodes[a->b].text, tmp)) return 0;
            continue;
        }
        if (!local(c, t->text) && operand_of(c, t->text) < 0 && gpr_of(t->text, &w0, &lo0) < 0) {
            tmp = t->text; /* ROL's tempCF: the step's own */
            continue;
        }
        if (local(c, t->text)) continue;
        return 0;
    }
    if (!kind || !val) return 0;
    lv = local(c, val);
    if (!lv || lv->k != K_BITS) return 0;
    /* every other assignment must come before the value's step and read only the value */
    nv = read_name(c, cnt);
    if (nv.k == K_NONE) return 0;
    {
        int w = lv->w;
        char* by = as_int(nv);
        char* old = lv->lisp;
        char* last;
        char* closed;
        Buf b = {0};
        switch (kind) {
        case 1: closed = fmt("(wrap %d (ash %s %s))", w, old, by); break;
        case 2: closed = fmt("(ash %s (- %s))", old, by); break;
        case 3: closed = fmt("(wrap %d (ash (sext %d %s) (- %s)))", w, w, old, by); break;
        case 4: closed = fmt("(rotl %d %s %s)", w, old, by); break;
        default: closed = fmt("(rotr %d %s %s)", w, old, by); break;
        }
        switch (kind) {
        case 1: last = fmt("(wrap %d (ash %s (- %s 1)))", w, old, by); break;
        /* right by COUNT - 1, a count known not 0 here (the step is under (unless (= count 0))), masked to its
           six bits so that a right shift is all the shift can be (ctil keeps the value 64 bits wide) */
        case 2: last = fmt("(ash %s (- (wrap 6 (- %s 1))))", old, by); break;
        case 3: last = fmt("(wrap %d (ash (sext %d %s) (- (wrap 6 (- %s 1)))))", w, w, old, by); break;
        case 4: last = fmt("(rotl %d %s (- %s 1))", w, old, by); break;
        default: last = fmt("(rotr %d %s (- %s 1))", w, old, by); break;
        }
        /* the last step's other values, from the value one step short */
        lv->lisp_alias = last;
        for (i = 0; i < n && !c->why; ++i) {
            const XNode* a = &code->nodes[list[i]];
            const XNode* t = &code->nodes[a->a];
            if (!strcmp(t->text, cnt) || !strcmp(t->text, val) || (tmp && !strcmp(t->text, tmp))) continue;
            c->rt++;
            assign(c, &b, ind + 2, list[i]);
            c->rt--;
        }
        lv->lisp_alias = NULL;
        if (c->why) return 1;
        if (b.n) emit(out, ind, fmt("(unless (= %s 0)%s)", by, b.s));
        free(b.s);
        materialize(c, out, ind, s);
        emit(out, ind, fmt("(setq %s %s)", lv->lisp, closed));
        if (lc->declared) emit(out, ind, fmt("(setq %s 0)", lc->lisp));
        else
            lc->c = 0;
    }
    return 1;
}

static const char* target_op_num(const XCode* code, unsigned x, unsigned tg, const char* op, XU64 num) {
    const XNode* n = &code->nodes[x];
    if (n->kind != X_BIN || strcmp(n->text, op) || !same_tree(code, n->a, tg) ||
        code->nodes[n->b].kind != X_NUM || code->nodes[n->b].value != num)
        return NULL;
    return "match";
}

/* BSF's 'WHILE Bit(SRC, temp) = 0 DO temp := temp + 1 OD', LZCNT's 'WHILE (temp >= 0) AND (Bit(SRC, temp) = 0) DO
   temp := temp - 1; DEST := DEST + 1 OD', and VPLZCNTD's 'WHILE (temp > 0) AND (SRC[i+temp-1] = 0) DO ... OD': the
   steps are CTZ (counting up from 0) or CLZ (down from the top) of the source (or its lane slice). 1 when it is one */
static int closed_scan(Cx* c, Buf* out, int ind, unsigned s) {
    const XCode* code = c->code;
    const XNode* x = &code->nodes[s];
    unsigned conj[4], list[8];
    int nc = 0, n = 0, i, w = 0, up = 0, base_lo = 0, lane_mode = 0;
    const char* t = NULL;
    V src = vnone();
    /* the conjuncts */
    conj[nc++] = x->a;
    for (i = 0; i < nc; ++i) {
        const XNode* b = &code->nodes[conj[i]];
        if (b->kind == X_BIN && !strcmp(b->text, "AND") && nc < 3) {
            conj[i] = b->a;
            conj[nc++] = b->b;
            --i;
        }
    }
    for (i = 0; i < nc; ++i) {
        const XNode* b = &code->nodes[conj[i]];
        const XNode* l;
        if (b->kind == X_BIN && !strcmp(b->text, "=") && code->nodes[b->b].kind == X_NUM && !code->nodes[b->b].value) {
            l = &code->nodes[b->a];
            if (l->kind == X_CALL && ieq(l->text, "Bit") && l->a && code->nodes[l->a].next &&
                code->nodes[code->nodes[l->a].next].kind == X_NAME) {
                t = code->nodes[code->nodes[l->a].next].text;
                src = eval(c, l->a);
                continue;
            }
            if (l->kind == X_INDEX && code->nodes[l->b].kind == X_NAME) {
                t = code->nodes[l->b].text;
                src = eval(c, l->a);
                continue;
            }
            if (l->kind == X_INDEX && code->nodes[l->b].kind == X_BIN && !strcmp(code->nodes[l->b].text, "-") &&
                code->nodes[code->nodes[l->b].b].kind == X_NUM && code->nodes[code->nodes[l->b].b].value == 1) {
                /* VPLZCNTD's 'SRC[i+temp-1] = 0' */
                const XNode* ix = &code->nodes[code->nodes[l->b].a];
                if (ix->kind == X_NAME) {
                    t = ix->text;
                    src = eval(c, l->a);
                    lane_mode = 1;
                    continue;
                }
                if (ix->kind == X_BIN && !strcmp(ix->text, "+")) {
                    V off = vnone();
                    const char* saved = c->why;
                    if (code->nodes[ix->b].kind == X_NAME && local(c, code->nodes[ix->b].text)) {
                        t = code->nodes[ix->b].text;
                        off = eval(c, ix->a);
                    } else if (code->nodes[ix->a].kind == X_NAME && local(c, code->nodes[ix->a].text)) {
                        t = code->nodes[ix->a].text;
                        off = eval(c, ix->b);
                    }
                    c->why = saved;
                    if (t && off.k == K_CONST) {
                        base_lo = (int)off.c;
                        src = eval(c, l->a);
                        lane_mode = 1;
                        continue;
                    }
                }
            }
        }
    }
    if (!t || src.k != K_BITS) return 0;
    w = src.w;
    {
        /* where the counter starts: a constant, or the statement before the loop's (BSF's 'temp := 0' inside
           its IF) */
        Local* lt = local(c, t);
        long long start;
        if (!lt) return 0;
        if (lt->k == K_CONST && !lt->declared) start = lt->c;
        else if (lt->has_c) start = lt->c;
        else {
            const XNode* p = c->prev ? &code->nodes[c->prev] : NULL;
            V v;
            const char* saved = c->why;
            if (!p || p->kind != X_ASSIGN || code->nodes[p->a].kind != X_NAME || strcmp(code->nodes[p->a].text, t))
                return 0;
            v = eval(c, p->b);
            c->why = saved;
            if (v.k != K_CONST) return 0;
            start = v.c;
        }
        if (start == 0) up = 1;
        else if (lane_mode && start > 0 && base_lo + start <= w) {
            w = (int)start;
            src = vbits(w, base_lo == 0 ? fmt("(wrap %d %s)", w, src.s) : fmt("(bit-field %s %d %d)", src.s, base_lo, w));
        } else if (start != w - 1)
            return 0;
    }
    /* the other conjuncts: the counter's bounds */
    for (i = 0; i < nc; ++i) {
        const XNode* b = &code->nodes[conj[i]];
        if (b->kind == X_BIN && (!strcmp(b->text, "<") || !strcmp(b->text, ">=") || !strcmp(b->text, ">")) &&
            code->nodes[b->a].kind == X_NAME && !strcmp(code->nodes[b->a].text, t))
            continue;
        if (b->kind == X_BIN && !strcmp(b->text, "=")) continue; /* the bit's */
        return 0;
    }
    if (!flat_body(c, x->b, list, &n, 8)) return 0;
    for (i = 0; i < n; ++i) {
        const XNode* a = &code->nodes[list[i]];
        const XNode* tg = &code->nodes[a->a];
        int plus = target_op_num(code, a->b, a->a, "+", 1) != NULL;
        int minus = !plus && target_op_num(code, a->b, a->a, "-", 1) != NULL;
        if (tg->kind != X_NAME && !(tg->kind == X_SLICE && code->nodes[tg->a].kind == X_NAME)) return 0;
        if (!plus && !minus) return 0;
        if (tg->kind == X_NAME && !strcmp(tg->text, t) && plus != up) return 0;
    }
    {
        char* k = fmt("(%s %d %s)", up ? "ctz" : "clz", w, src.s);
        for (i = 0; i < n && !c->why; ++i) {
            const XNode* a = &code->nodes[list[i]];
            V cur;
            Store st;
            V nv;
            int prev_zero = c->prev && code->nodes[c->prev].kind == X_ASSIGN &&
                            same_tree(code, code->nodes[c->prev].a, a->a) &&
                            code->nodes[code->nodes[c->prev].b].kind == X_NUM &&
                            code->nodes[code->nodes[c->prev].b].value == 0;
            if (prev_zero) cur = vconst(0);
            else {
                cur = eval(c, a->a);
                if (cur.k == K_NONE) return 1;
            }
            nv = cur.k == K_CONST && !cur.c ? (code->nodes[a->b].text[0] == '+' ? vint(k) : vint(fmt("(- %s)", k)))
                                            : vint(fmt("(%s %s %s)", code->nodes[a->b].text[0] == '+' ? "+" : "-",
                                                       as_int(cur), k));
            c->rt++;
            if (!target_store(c, a->a, nv, &st, code->nodes[a->a].kind == X_NAME)) {
                c->rt--;
                return 1;
            }
            c->rt--;
            if (st.n) emit(out, ind, fmt("(setq %s %s)", st.var[0], st.val[0]));
        }
    }
    return 1;
}

static int mentions_name(const XCode* code, unsigned x, const char* nm) {
    const XNode* n;
    if (!x) return 0;
    n = &code->nodes[x];
    if (n->kind == X_NAME && !strcmp(n->text, nm)) return 1;
    return mentions_name(code, n->a, nm) || mentions_name(code, n->b, nm) || mentions_name(code, n->c, nm) ||
           mentions_name(code, n->next, nm);
}

static unsigned find_single_assign(Cx* c, unsigned s) {
    while (s) {
        const XNode* n = &c->code->nodes[s];
        if (n->next) return 0;
        if (n->kind == X_ASSIGN) return s;
        if (n->kind == X_IF) {
            V g = eval(c, n->a);
            if (g.k != K_CONST) return 0;
            s = g.c ? n->b : n->c;
            continue;
        }
        return 0;
    }
    return 0;
}

static char* slice_of(V v, long long off, int w) {
    return off == 0 ? fmt("(wrap %d %s)", w, as_int(v)) : fmt("(bit-field %s %lld %d)", as_int(v), off, w);
}

static int bit_fill_for(Cx* c, Buf* out, int ind, const XNode* x, long long a, long long b, Local* l) {
    const XCode* code = c->code;
    unsigned sa;
    const XNode *ass, *lhs, *rhs;
    int w;
    if (x->down || a != 0 || (b != 7 && b != 15 && b != 31 && b != 63)) return 0;
    w = (int)(b + 1);
    l->k = K_CONST, l->c = 0;
    sa = find_single_assign(c, x->c);
    if (!sa) return 0;
    ass = &code->nodes[sa];
    lhs = &code->nodes[ass->a], rhs = &code->nodes[ass->b];
    /* Pattern 1: DEST[base + k] := constant-wrt-k (VPSRAVW/VPSRAVD/VPSRAVQ sign fill) */
    if (lhs->kind == X_INDEX && code->nodes[lhs->a].kind == X_NAME && !mentions_name(code, ass->b, x->text) &&
        mentions_name(code, lhs->b, x->text)) {
        V k0, k1, val, cur;
        Store bs;
        k0 = eval(c, lhs->b);
        l->c = 1;
        k1 = eval(c, lhs->b);
        l->c = 0;
        if (k0.k == K_CONST && k1.k == K_CONST && k1.c - k0.c == 1) {
            val = eval(c, ass->b);
            cur = read_name(c, code->nodes[lhs->a].text);
            if (val.k == K_NONE || cur.k == K_NONE) return 1;
            {
                char* ones = w == 64 ? fmt("18446744073709551615") : fmt("%llu", (1ULL << w) - 1);
                V nv = vint(fmt("(dpb (if (/= %s 0) %s 0) (byte %d %lld) %s)", as_int(val), ones, w, k0.c, as_int(cur)));
                if (cur.k == K_BITS) nv.k = K_BITS, nv.w = cur.w;
                if (!target_store(c, lhs->a, nv, &bs, 1)) return 1;
                if (bs.n == 1) emit(out, ind, fmt("(setq %s %s)", bs.var[0], bs.val[0]));
                return 1;
            }
        }
    }
    /* Pattern 2: DEST[j][k] := imm[(A[i+k] << 2) + (B[i+k] << 1) + C[i+k]] (VPTERNLOGD/VPTERNLOGQ) */
    if (lhs->kind == X_INDEX && code->nodes[lhs->a].kind == X_INDEX &&
        code->nodes[code->nodes[lhs->a].a].kind == X_NAME && code->nodes[lhs->b].kind == X_NAME &&
        !strcmp(code->nodes[lhs->b].text, x->text) && c->kl > 0 && c->vl > 0 && w == c->vl / c->kl &&
        rhs->kind == X_INDEX) {
        const XNode* sum = &code->nodes[rhs->b];
        const XNode *p1, *sh2, *sh1, *ia, *ib, *ic;
        V jv, immv, av, bv, cv, o0, o1, o2, cur;
        long long off;
        jv = eval(c, code->nodes[lhs->a].b);
        if (jv.k != K_CONST) return 0;
        off = jv.c * w;
        if (sum->kind != X_BIN || (strcmp(sum->text, "+") && strcmp(sum->text, "|"))) return 0;
        p1 = &code->nodes[sum->a], ic = &code->nodes[sum->b];
        if (p1->kind != X_BIN || (strcmp(p1->text, "+") && strcmp(p1->text, "|"))) return 0;
        sh2 = &code->nodes[p1->a], sh1 = &code->nodes[p1->b];
        if (sh2->kind != X_BIN || strcmp(sh2->text, "<<") || code->nodes[sh2->b].kind != X_NUM ||
            code->nodes[sh2->b].value != 2)
            return 0;
        if (sh1->kind != X_BIN || strcmp(sh1->text, "<<") || code->nodes[sh1->b].kind != X_NUM ||
            code->nodes[sh1->b].value != 1)
            return 0;
        ia = &code->nodes[sh2->a], ib = &code->nodes[sh1->a];
        if (ia->kind != X_INDEX || ib->kind != X_INDEX || ic->kind != X_INDEX) return 0;
        if (code->nodes[ia->a].kind != X_NAME || code->nodes[ib->a].kind != X_NAME ||
            code->nodes[ic->a].kind != X_NAME)
            return 0;
        o0 = eval(c, ia->b), o1 = eval(c, ib->b), o2 = eval(c, ic->b);
        if (o0.k != K_CONST || o1.k != K_CONST || o2.k != K_CONST || o0.c != off || o1.c != off || o2.c != off) return 0;
        immv = eval(c, rhs->a);
        av = read_name(c, code->nodes[ia->a].text);
        bv = read_name(c, code->nodes[ib->a].text);
        cv = read_name(c, code->nodes[ic->a].text);
        cur = read_name(c, code->nodes[code->nodes[lhs->a].a].text);
        if (immv.k == K_NONE || av.k == K_NONE || bv.k == K_NONE || cv.k == K_NONE || cur.k == K_NONE) return 1;
        {
            static const char* const ln[6] = {"TA", "TB", "TC", "NA", "NB", "NC"};
            Local* ls[6];
            int k2;
            Store bs;
            char* expr;
            V nv;
            for (k2 = 0; k2 < 6; ++k2) {
                ls[k2] = local(c, ln[k2]);
                if (!ls[k2]) ls[k2] = new_local(c, ln[k2]);
                if (!ls[k2]) return 1;
                ls[k2]->declared = 1, ls[k2]->k = K_BITS, ls[k2]->w = w;
            }
            emit(out, ind, fmt("(setq %s %s)", ls[0]->lisp, slice_of(av, off, w)));
            emit(out, ind, fmt("(setq %s %s)", ls[1]->lisp, slice_of(bv, off, w)));
            emit(out, ind, fmt("(setq %s %s)", ls[2]->lisp, slice_of(cv, off, w)));
            emit(out, ind, fmt("(setq %s (wrap %d (lognot %s)))", ls[3]->lisp, w, ls[0]->lisp));
            emit(out, ind, fmt("(setq %s (wrap %d (lognot %s)))", ls[4]->lisp, w, ls[1]->lisp));
            emit(out, ind, fmt("(setq %s (wrap %d (lognot %s)))", ls[5]->lisp, w, ls[2]->lisp));
            expr = fmt("(logior (if (/= (bit-at %s 0) 0) (logand %s %s %s) 0)"
                       " (if (/= (bit-at %s 1) 0) (logand %s %s %s) 0)"
                       " (if (/= (bit-at %s 2) 0) (logand %s %s %s) 0)"
                       " (if (/= (bit-at %s 3) 0) (logand %s %s %s) 0)"
                       " (if (/= (bit-at %s 4) 0) (logand %s %s %s) 0)"
                       " (if (/= (bit-at %s 5) 0) (logand %s %s %s) 0)"
                       " (if (/= (bit-at %s 6) 0) (logand %s %s %s) 0)"
                       " (if (/= (bit-at %s 7) 0) (logand %s %s %s) 0))",
                       as_int(immv), ls[3]->lisp, ls[4]->lisp, ls[5]->lisp,
                       as_int(immv), ls[3]->lisp, ls[4]->lisp, ls[2]->lisp,
                       as_int(immv), ls[3]->lisp, ls[1]->lisp, ls[5]->lisp,
                       as_int(immv), ls[3]->lisp, ls[1]->lisp, ls[2]->lisp,
                       as_int(immv), ls[0]->lisp, ls[4]->lisp, ls[5]->lisp,
                       as_int(immv), ls[0]->lisp, ls[4]->lisp, ls[2]->lisp,
                       as_int(immv), ls[0]->lisp, ls[1]->lisp, ls[5]->lisp,
                       as_int(immv), ls[0]->lisp, ls[1]->lisp, ls[2]->lisp);
            nv = vint(fmt("(dpb %s (byte %d %lld) %s)", expr, w, off, as_int(cur)));
            if (cur.k == K_BITS) nv.k = K_BITS, nv.w = cur.w;
            if (!target_store(c, code->nodes[lhs->a].a, nv, &bs, 1)) return 1;
            if (bs.n == 1) emit(out, ind, fmt("(setq %s %s)", bs.var[0], bs.val[0]));
            return 1;
        }
    }
    return 0;
}

static void exec(Cx* c, Buf* out, int ind, unsigned s) {
    const XNode* x = &c->code->nodes[s];
    switch (x->kind) {
    case X_ASSIGN: c->out = out, c->ind = ind; assign(c, out, ind, s); return;
    case X_IF: {
        V g = eval(c, x->a);
        if (g.k == K_NONE) return;
        if (g.k == K_CONST) {
            exec_list(c, out, ind, g.c ? x->b : x->c);
            return;
        }
        {
            Buf a = {0}, b = {0};
            char* cond = as_bool(c, g);
            materialize(c, out, ind, s);
            c->rt++;
            exec_list(c, &a, ind + 2, x->b);
            exec_list(c, &b, ind + 2, x->c);
            c->rt--;
            if (!a.n && !b.n) return;
            if (!b.n) emit(out, ind, fmt("(when %s%s)", cond, a.s));
            else if (!a.n)
                emit(out, ind, fmt("(unless %s%s)", cond, b.s));
            else {
                /* (if c x y) of one statement each, else a progn of each */
                int one = !strchr(a.s + 1, '\n') && !strchr(b.s + 1, '\n');
                if (one) emit(out, ind, fmt("(if %s%s%s)", cond, indent2(a.s), indent2(b.s)));
                else
                    emit(out, ind, fmt("(if %s\n%*s(progn%s)\n%*s(progn%s))", cond, ind + 4, "", indent2(indent2(a.s)),
                                       ind + 4, "", indent2(indent2(b.s))));
            }
            free(a.s);
            free(b.s);
        }
        return;
    }
    case X_WHILE: {
        Buf b = {0};
        V g;
        if (closed_scan(c, out, ind, s) || closed_shift(c, out, ind, s)) return;
        materialize(c, out, ind, s);
        c->rt++;
        g = eval(c, x->a);
        if (g.k == K_NONE) {
            c->rt--;
            return;
        }
        if (g.k == K_CONST) {
            c->rt--;
            if (g.c) unreadable(c, "a loop that doesn't end");
            return;
        }
        exec_list(c, &b, ind + 2, x->b);
        c->rt--;
        emit(out, ind, fmt("(loop while %s do%s)", as_bool(c, g), b.s ? b.s : ""));
        free(b.s);
        return;
    }
    case X_FOR: {
        V lo = eval(c, x->a), hi = eval(c, x->b);
        long long a, b, i;
        Local* l;
        if (lo.k == K_NONE || hi.k == K_NONE) return;
        if (!const_of(lo, &a) || !const_of(hi, &b)) {
            /* bounds known at run time (SHLD's): a LOOP */
            Buf bd = {0};
            l = local(c, x->text);
            if (!l) l = new_local(c, x->text);
            if (!l) return;
            materialize(c, out, ind, s);
            l->k = K_INT, l->declared = 1;
            c->rt++;
            exec_list(c, &bd, ind + 2, x->c);
            c->rt--;
            emit(out, ind, fmt("(loop for %s from %s %s %s do%s)", l->lisp, as_int(lo), x->down ? "downto" : "to",
                               as_int(hi), bd.s ? bd.s : ""));
            free(bd.s);
            return;
        }
        {
            long long step = x->width ? x->width : 1;
            if ((x->down ? a - b : b - a) / step > 256) return unreadable(c, "a FOR of more than 256 steps");
            l = local(c, x->text);
            if (!l) l = new_local(c, x->text);
            if (!l) return;
            if (l->declared) return unreadable(c, "a FOR over a variable");
            if (step == 1 && bit_fill_for(c, out, ind, x, a, b, l)) return;
            for (i = a; x->down ? i >= b : i <= b; i += x->down ? -step : step) {
                l->k = K_CONST, l->c = i;
                exec_list(c, out, ind, x->c);
                if (c->why) return;
            }
            return;
        }
    }
    case X_RAISE: {
        char* e = fmt("%s", x->text);
        if (!c->rt && !(s == c->first && !x->next)) { /* UD2's '#UD' alone is its semantics */
            /* a fault whatever the operands: the page (or its override, IDIV's 8- and 16-bit forms) has no
               semantics for this form */
            unreadable(c, "a fault whatever the operands (#%s)", x->text);
            return;
        }
        /* the fault by its meaning, core's raise (docs/norm.md, topic 3; src/isa/x86/state.lisp's defexceptions) */
        static const char* const kinds[][2] = {
            {"DE", "divide-error"}, {"DB", "debug"},     {"NMI", "interrupt"},    {"BP", "breakpoint"},
            {"OF", "overflow"},     {"BR", "bound"},     {"UD", "illegal"},       {"NM", "cop-unusable"},
            {"DF", "double-fault"}, {"MF", "x87-float"}, {"TS", "invalid-tss"},   {"NP", "segment-not-present"},
            {"SS", "stack-fault"},  {"GP", "protection"}, {"PF", "page-fault"},    {"AC", "alignment"},
            {"MC", "machine-check"}, {"XM", "float"},    {"VE", "virtualization"}, {"CP", "control-protection"}};
        size_t j;
        for (j = 0; j < sizeof kinds / sizeof kinds[0]; ++j)
            if (!strcmp(e, kinds[j][0])) break;
        if (j == sizeof kinds / sizeof kinds[0]) {
            unreadable(c, "the fault #%s", e);
            return;
        }
        emit(out, ind, fmt("(raise :%s)", kinds[j][1]));
        return;
    }
    case X_DO: {
        const XNode* d = &c->code->nodes[x->a];
        const char* tx = d->text;
        int k;
        if (d->kind == X_NAME && !strcmp(tx, "ModifyStatusFlags")) return; /* CMP's: its temporary's flags */
        if (d->kind == X_CALL && !strcmp(tx, "SetStatusFlags")) return;    /* SCAS's, CMPS's: the same */
        if (d->kind == X_CALL && (!strcmp(tx, "Push") || !strcmp(tx, "push")) && d->a && !c->code->nodes[d->a].next) {
            /* CALL's 'Push(RIP)': RSP less 8, the quadword there (64-bit mode, Vol. 1, 6.2.5); PUSHF's
               'push (EFLAGS)' of its operand size */
            V v = eval(c, d->a);
            int w = tx[0] == 'P' && sd_mode == 64 ? 64 : c->f->opsize ? c->f->opsize : sd_mode;
            if (v.k == K_NONE) return;
            if (sd_mode == 32) {
                /* 32-bit mode: ESP less the operand size's bytes (Vol. 1, 6.2.5) */
                emit(out, ind, fmt("(setq esp (wrap 32 (- esp %d)))", w / 8));
                emit(out, ind, fmt("(set-mem %d esp %s)", w, as_bits(v, w)));
                return;
            }
            emit(out, ind, fmt("(setq rsp (wrap 64 (- rsp %d)))", w / 8));
            emit(out, ind, fmt("(set-mem %d rsp %s)", w, as_bits(v, w)));
            return;
        }
        if (d->kind == X_NAME && (!strcmp(tx, "FI") || !strcmp(tx, "OD") || !strcmp(tx, "ENDFOR"))) return;
        /* the EVEX sections' SET_ROUNDING_MODE_FOR_THIS_INSTRUCTION(EVEX.RC): the rounding of the form's embedded
           rounding, which the float operations after it take (er_option); (MXCSR.RC): MXCSR's */
        if (d->kind == X_CALL && !strcmp(tx, "SET_ROUNDING_MODE_FOR_THIS_INSTRUCTION") && d->a &&
            !c->code->nodes[d->a].next && c->code->nodes[d->a].kind == X_NAME) {
            static const char* const modes[4] = {":rne", ":rdn", ":rup", ":rtz"};
            const char* arg = c->code->nodes[d->a].text;
            if (c->rt) return unreadable(c, "a rounding mode chosen at run time");
            if (!strcmp(arg, "MXCSR.RC")) {
                c->er = NULL;
                return;
            }
            if (!strcmp(arg, "EVEX.RC") && c->f->rc >= 0) {
                c->er = modes[c->f->rc];
                return;
            }
            return unreadable(c, "a rounding mode from %s", arg);
        }
        /* what the model of one thread in order doesn't see: PAUSE's hint, the fences' ordering (Vol. 3A, 9.2: a
           processor's own accesses are seen in order), prefetches (hints, no architectural effect), the multi-byte
           NOP's prose; 'Continue' (WBINVD's: the execution goes on); the cache-line statements of CLFLUSH,
           CLFLUSHOPT, CLWB and CLDEMOTE (the model has no caches: memory is what every access sees, so writing a line
           back or dropping it changes nothing it can see) */
        if (d->kind == X_CALL && !strcmp(tx, "ZERO_UPPER_SIMD_REG_FILE")) {
            emit(out, ind, "(dotimes (_i 16) (x86-set-vreg cpu _i 128 (aref (x86-xmm cpu) _i) t))");
            return;
        }
        if (d->kind == X_CALL && !strcmp(tx, "ZERO_SIMD_REG_FILE")) {
            emit(out, ind, fmt("(dotimes (_i 16) (setf (aref (x86-xmm cpu) _i) 0 (aref (x86-ymmh cpu) _i) 0))"));
            return;
        }
        if (d->kind == X_CALL && (!strcmp(tx, "PCMPESTRI_EXEC") || !strcmp(tx, "PCMPESTRM_EXEC") ||
                                  !strcmp(tx, "PCMPISTRI_EXEC") || !strcmp(tx, "PCMPISTRM_EXEC"))) {
            emit(out, ind, fmt("(x86-pcmpstr-exec %s %s dest src1 src2)", tx[4] == 'E' ? "t" : "nil",
                               tx[8] == 'I' ? "t" : "nil"));
            return;
        }
        if ((d->kind == X_NAME || d->kind == X_CALL || d->kind == X_PROSE) &&
            (!strcmp(tx, "Execute_Next_Instruction") || !strcmp(tx, "Continue") ||
             !strncmp(tx, "Wait_On_Following_", 18) || !strncmp(tx, "Wait_On_Fetch_And_Execution_", 28) ||
             !strcmp(tx, "FETCH") || !strcmp(tx, "FETCH_WITH_EXCLUSIVE_OWNERSHIP") ||
             !strcmp(tx, "Prefetch") || !strncmp(tx, "PREFETCH ( mem", 14) ||
             !strcmp(tx, "Flush_Cache_Line") || !strcmp(tx, "Flush_Cache_Line_Optimized") ||
             !strcmp(tx, "Cache_Line_Write_Back") || !strcmp(tx, "Cache_Line_Demote") ||
             /* FWAIT's: no x87 exception is ever pending (the model raises none: Vol. 1, 8.6) */
             !strcmp(tx, "CheckForPendingUnmaskedFloatingPointExceptions") ||
             !strncmp(tx, "The one - byte NOP instruction", 30) || !strncmp(tx, "The one-byte NOP instruction", 28)))
            return;
        if (d->kind == X_PROSE && (strstr(tx, "( KL , VL )") || strstr(tx, "( VL , KL )"))) {
            /* EVEX '(KL, VL) = (4, 128), (8, 256), (16, 512)' tuple assignment (and VFMADDSUB132PS's shifted '=') */
            int kl_first = strstr(tx, "( KL , VL )") != NULL;
            const char* p = strchr(tx, ')');
            int found = 0;
            if (p) ++p;
            while (p && (p = strchr(p, '(')) != NULL) {
                long long a = 0, b = 0;
                if (sscanf(p, "( %lld , %lld )", &a, &b) == 2 || sscanf(p, "(%lld,%lld)", &a, &b) == 2) {
                    long long klv = kl_first ? a : b, vlv = kl_first ? b : a;
                    if (vlv == c->f->vlen) {
                        Local* kl = local(c, "KL");
                        if (!kl) kl = new_local(c, "KL");
                        if (kl) kl->k = K_CONST, kl->c = klv, kl->declared = 0;
                        /* VPMOVWB's SDM typo 'FOR j := 0 TO Kl-1' */
                        {
                            Local* kl2 = local(c, "Kl");
                            if (!kl2) kl2 = new_local(c, "Kl");
                            if (kl2) kl2->k = K_CONST, kl2->c = klv, kl2->declared = 0;
                        }
                        c->kl = (int)klv, c->vl = (int)vlv;
                        found = 1;
                        break;
                    }
                }
                ++p;
            }
            if (found) return;
        }
        if (d->kind == X_PROSE && (!tx[0] || !strcmp(tx, ":") || !strcmp(tx, ";"))) return;
        if (d->kind == X_PROSE && (!strncmp(tx, "1 . ModRM . MOD != 011B", 23) ||
                                   !strncmp(tx, "1 . The Mod field of the ModR / M byte cannot have value 11B", 60)))
            return;
        if (d->kind == X_PROSE && ihas(tx, "remains unchanged")) return;
        if (d->kind == X_PROSE && (ihas(tx, "flags unchanged") || ihas(tx, "not affected"))) return;
        if (d->kind == X_PROSE && (ihas(tx, "unmodified") || mentions_maxvl(c->code, x->a))) return;
        if (d->kind == X_PROSE && ihas(tx, " undefined")) {
            /* 'OF is undefined', 'CF, OF, SF, ZF, AF, PF are undefined', 'tempDEST is undefined' */
            int any = 0;
            for (k = 0; k < NFLAG; ++k)
                if (strstr(tx, k_flags[k])) {
                    c->undefined[k] = 1, any = 1;
                    emit(out, ind, fmt("(setq %s (undefined 1))", k_lflags[k]));
                }
            if (any) return;
            {
                /* 'tempDEST is undefined': SHLD's count past the size; the body keeps a value */
                char nm[48];
                size_t l = strcspn(tx, " ");
                if (l < sizeof nm && ihas(tx, " is undefined")) {
                    memcpy(nm, tx, l);
                    nm[l] = 0;
                    if (local(c, nm) || operand_of(c, nm) >= 0) {
                        size_t u = strlen(c->undef_names);
                        char* p;
                        snprintf(c->undef_names + u, sizeof c->undef_names - u, " %s", nm);
                        for (p = c->undef_names + u; *p; ++p)
                            if (*p >= 'A' && *p <= 'Z') *p = (char)(*p - 'A' + 'a');
                        return;
                    }
                }
            }
        }
        if (d->kind == X_BIN && !strcmp(d->text, "=")) {
            /* 'DEST[i+63:i] = 0': an assignment with '=' (the manual's typo) */
            unreadable(c, "a statement '=' (an assignment?)");
            return;
        }
        unreadable(c, "a statement: %s", d->kind == X_PROSE || d->kind == X_NAME || d->kind == X_CALL ? tx : "?");
        return;
    }
    case X_CASE: {
        unsigned arm, subj = x->a;
        int words = c->code->nodes[subj].kind == X_PROSE, runtime = 0;
        V sv = words ? vnone() : eval(c, subj);
        Buf cl = {0};
        if (!words && sv.k == K_NONE) return;
        for (arm = x->b; arm && !c->why; arm = c->code->nodes[arm].next) {
            unsigned label = c->code->nodes[arm].a;
            V g;
            if (!label) g = vconst(1);
            else if (c->code->nodes[label].kind == X_PROSE && strstr(c->code->nodes[label].text, ":=")) {
                char buf[128];
                const char* tt = c->code->nodes[label].text;
                const char* q = strstr(tt, ":=");
                snprintf(buf, sizeof buf, "%.*s = %s", (int)(q - tt), tt, q + 2);
                g = prose_cond(c, buf);
            } else if (words)
                g = eval(c, label);
            else if (c->code->nodes[label].kind == X_NAME && !local(c, c->code->nodes[label].text) &&
                     operand_of(c, c->code->nodes[label].text) < 0)
                g = vconst(!strcmp(c->code->nodes[label].text, c->f->mnem)); /* PEXTRB: */
            else
                g = binop(c, "=", 0, sv, eval(c, label));
            if (g.k == K_NONE) return;
            if (g.k == K_CONST && !runtime) {
                if (g.c) {
                    exec_list(c, out, ind, c->code->nodes[arm].b);
                    return;
                }
                continue;
            }
            /* a choice at run time (VPERM2I128's CASE IMM8[1:0]): a COND of the arms */
            if (!runtime) {
                materialize(c, out, ind, s);
                runtime = 1;
                buf_str(&cl, "(cond");
            }
            {
                Buf a = {0};
                c->rt++;
                exec_list(c, &a, ind + 4, c->code->nodes[arm].b);
                c->rt--;
                buf_fmt(&cl, "\n%*s(%s%s)", ind + 2, "", g.k == K_CONST ? (g.c ? "t" : "nil") : as_bool(c, g),
                        a.s ? a.s : "");
                free(a.s);
            }
        }
        if (runtime) {
            buf_str(&cl, ")");
            emit(out, ind, cl.s);
        }
        free(cl.s);
        return;
    }
    default: unreadable(c, "a statement of kind %d", x->kind); return;
    }
}

static int split_idx_name(const char* s, char* pre, size_t cap, int* idx) {
    size_t n = strlen(s), d = n;
    while (d > 0 && s[d - 1] >= '0' && s[d - 1] <= '9') --d;
    if (d == n || d == 0 || d >= cap) return 0;
    memcpy(pre, s, d);
    pre[d] = 0;
    *idx = atoi(s + d);
    return 1;
}

static int first_slice(const XCode* code, unsigned x, long long* hi, long long* lo) {
    const XNode* n;
    if (!x) return 0;
    n = &code->nodes[x];
    if (n->kind == X_SLICE && code->nodes[n->b].kind == X_NUM && code->nodes[n->c].kind == X_NUM) {
        *hi = (long long)code->nodes[n->b].value;
        *lo = (long long)code->nodes[n->c].value;
        return 1;
    }
    return first_slice(code, n->a, hi, lo) || first_slice(code, n->b, hi, lo) || first_slice(code, n->c, hi, lo);
}

static int repeat_temps(Cx* c, Buf* out, int ind, unsigned s) {
    const XCode* code = c->code;
    unsigned nx = code->nodes[s].next;
    const XNode *a, *b;
    char p0[48], p1[48];
    int i0, i1, k, span;
    long long h0, l0, h1, l1;
    if (!nx || !code->nodes[nx].repeat) return 0;
    a = &code->nodes[s], b = &code->nodes[nx];
    if (a->kind != X_ASSIGN || b->kind != X_ASSIGN) return 0;
    if (code->nodes[a->a].kind != X_NAME || code->nodes[b->a].kind != X_NAME) return 0;
    if (!split_idx_name(code->nodes[a->a].text, p0, sizeof p0, &i0) ||
        !split_idx_name(code->nodes[b->a].text, p1, sizeof p1, &i1))
        return 0;
    if (strcmp(p0, p1) || i1 <= i0 || i1 - i0 > 64) return 0;
    if (!first_slice(code, a->b, &h0, &l0) || !first_slice(code, b->b, &h1, &l1)) return 0;
    if (l1 <= l0 || (l1 - l0) % (i1 - i0) != 0 || (h1 - l1) != (h0 - l0)) return 0;
    span = (int)((l1 - l0) / (i1 - i0));
    for (k = i0; k <= i1 && !c->why; ++k) {
        XCode tmp = {0};
        unsigned s2;
        XNode* orig = (XNode*)a;
        const char* saved_name = orig->text;
        char nm[64];
        snprintf(nm, sizeof nm, "%s%d", p0, k);
        /* reuse statement s's AST with shifted slices and target name nm */
        c->slice_shift = (k - i0) * span;
        {
            XNode* tgt = (XNode*)&code->nodes[a->a];
            const char* saved_tgt = tgt->text;
            tgt->text = nm;
            c->out = out, c->ind = ind;
            assign(c, out, ind, s);
            tgt->text = saved_tgt;
        }
        c->slice_shift = 0;
        (void)tmp, (void)s2, (void)saved_name;
    }
    return 1;
}

static void exec_list(Cx* c, Buf* out, int ind, unsigned s) {
    while (s && !c->why) {
        int n = lanes(c, out, ind, s);
        if (n) {
            while (n-- && s) s = c->code->nodes[s].next;
            continue;
        }
        if (repeat_temps(c, out, ind, s)) {
            c->prev = c->code->nodes[s].next;
            s = c->code->nodes[c->code->nodes[s].next].next;
            continue;
        }
        if (c->code->nodes[s].repeat) {
            /* '(* Repeat ... *)' before a statement no lane run takes: the elided steps can't be read */
            unreadable(c, "an elided repetition ('Repeat ...') it can't expand");
            return;
        }
        exec(c, out, ind, s);
        c->prev = s;
        s = c->code->nodes[s].next;
    }
}


/* ---- the page's procedures ---- */

static void exec_list(Cx* c, Buf* out, int ind, unsigned s);

/* a call of a procedure of the page: its body read with its parameters bound to the arguments and its own DEST (the
   value it returns) as temporaries, emitted before the statement that calls it */
static V inline_proc(Cx* c, struct Proc* p, V* a, int n) {
    XCode code = {0};
    const XCode* saved = c->code;
    unsigned first, saved_first = c->first, saved_prev = c->prev;
    int base = c->nloc, i, w = c->f->vlen >= 256 ? 256 : 128;
    Local* d;
    V r;
    if (n != p->nparams) return unreadable(c, "%s of %d arguments, not %d", p->name, n, p->nparams), vnone();
    if (c->inlining > 4 || !c->out) return unreadable(c, "a procedure call it can't place"), vnone();
    /* the parameters, then DEST */
    for (i = 0; i < n; ++i) {
        Local* l = new_local(c, p->params[i]);
        if (!l) return vnone();
        l->declared = 1;
        l->k = a[i].k == K_CONST ? K_INT : a[i].k == K_BOOL ? K_INT : a[i].k;
        l->w = a[i].w;
        emit(c->out, c->ind, fmt("(setq %s %s)", l->lisp, as_int(a[i])));
    }
    d = new_local(c, "DEST");
    if (!d) return vnone();
    d->declared = 1, d->k = K_BITS, d->w = w;
    emit(c->out, c->ind, fmt("(setq %s 0)", d->lisp));
    first = x_parse(&code, p->body);
    c->code = &code;
    c->first = first;
    c->prev = 0;
    c->inlining++;
    exec_list(c, c->out, c->ind, first);
    c->inlining--;
    c->code = saved;
    c->first = saved_first;
    c->prev = saved_prev;
    r = vbits(c->loc[base + n].w, c->loc[base + n].lisp);
    /* the procedure's names go out of scope: its temporaries stay variables, under names no one reads */
    for (i = base; i < c->nloc; ++i) c->loc[i].sdm[0] = '\001';
    x_code_free(&code);
    return c->why ? vnone() : r;
}

/* the procedures every page defines, for a page that calls one another page defines (VPERMILPS's Select4,
   SHUFPS's) */
static const Pages* g_pages;
static struct Proc* g_procs;
static int g_nprocs = -1;
static char* take_procs(Cx* c, const char* op);

void sd_set_pages(const Pages* p) { g_pages = p; }

static struct Proc* global_proc(const char* name) {
    int i;
    if (g_nprocs < 0) {
        unsigned pg;
        Cx* t = (Cx*)sd_alloc(sizeof *t);
        g_nprocs = 0;
        g_procs = (struct Proc*)sd_alloc(sizeof *g_procs * 1024);
        for (pg = 0; g_pages && pg < g_pages->npages; ++pg) {
            if (!g_pages->pages[pg].operation) continue;
            memset(t, 0, sizeof *t);
            free(take_procs(t, g_pages->pages[pg].operation));
            for (i = 0; i < t->nprocs && g_nprocs < 1024; ++i) {
                int j, dup = 0;
                for (j = 0; j < g_nprocs; ++j) dup |= !strcmp(g_procs[j].name, t->procs[i].name);
                if (!dup) g_procs[g_nprocs++] = t->procs[i];
            }
        }
        free(t);
    }
    for (i = 0; i < g_nprocs; ++i)
        if (!strcmp(g_procs[i].name, name)) return &g_procs[i];
    return NULL;
}

/* the procedure definitions of an Operation section ('NAME(A, B)' on a line of its own, its body up to a blank line),
   into c->procs; the text without them */
static char* take_procs(Cx* c, const char* op) {
    Buf rest = {0};
    const char* q = op;
    while (*q) {
        const char* e = strchr(q, '\n');
        size_t len = e ? (size_t)(e - q) : strlen(q);
        const char* s = q;
        size_t k = 0;
        while (s < q + len && *s == ' ') ++s;
        while (s + k < q + len && ((s[k] >= 'A' && s[k] <= 'Z') || (s[k] >= '0' && s[k] <= '9') || s[k] == '_' ||
                                   (s[k] >= 'a' && s[k] <= 'z')))
            ++k;
        /* a definition in braces: SHUFPS's 'Select4(SRC, control) {', its body up to a '}' line */
        int brace = len > 2 && q[len - 1] == '{' && q[len - 2] == ' ' && memchr(s, ')', len - (size_t)(s - q));
        if (brace) {
            len -= 2;
            while (len && q[len - 1] == ' ') --len;
        }
        if (k > 3 && (memchr(s, '_', k) || brace) && s[k] == '(' && q[len - 1] == ')' &&
            !memchr(s, '=', len - (size_t)(s - q)) && !memchr(s, '[', len - (size_t)(s - q)) && c->nprocs < 32) {
            /* NAME(PARAMS), names only (a call continued on its own line, CVTDQ2PD's
               'Convert_Integer_To_Double_Precision_Floating_Point(SRC[k+31:k])', is no definition) */
            struct Proc* p = &c->procs[c->nprocs++];
            const char* a = s + k + 1;
            Buf body = {0};
            memset(p, 0, sizeof *p);
            snprintf(p->name, sizeof p->name, "%.*s", (int)k, s);
            while (a < q + len - 1 && p->nparams < 4) {
                size_t l = 0;
                while (*a == ' ') ++a;
                while (a + l < q + len - 1 && a[l] != ',') ++l;
                snprintf(p->params[p->nparams], sizeof p->params[0], "%.*s", (int)l, a);
                while (l && p->params[p->nparams][l - 1] == ' ') p->params[p->nparams][--l] = 0;
                p->nparams++;
                a += l;
                if (*a == ',') ++a;
            }
            /* the body: up to a blank line, or the closing brace; its 'RETURN X' is 'DEST := X' (the result) */
            q = e ? e + 1 : q + len;
            while (*q) {
                const char* e2 = strchr(q, '\n');
                size_t l2 = e2 ? (size_t)(e2 - q) : strlen(q);
                size_t j = 0;
                while (j < l2 && q[j] == ' ') ++j;
                if (j == l2 && !brace) break;
                if (brace && l2 - j >= 1 && q[j] == '}') {
                    q = e2 ? e2 + 1 : q + l2;
                    break;
                }
                if (!strncmp(q + j, "RETURN ", 7)) {
                    buf_str(&body, "DEST := ");
                    buf_add(&body, q + j + 7, l2 - j - 7);
                } else
                    buf_add(&body, q, l2);
                buf_str(&body, "\n");
                q = e2 ? e2 + 1 : q + l2;
            }
            p->body = body.s ? body.s : sd_dup("");
            continue;
        }
        buf_add(&rest, q, len);
        buf_str(&rest, "\n");
        q = e ? e + 1 : q + len;
    }
    return rest.s ? rest.s : sd_dup("");
}

/* ---- the flags' prose ---- */

/* s, past spaces, starts with the word p (any case) */
static int ihas_prefix(const char* s, const char* p) {
    size_t n = strlen(p), i;
    while (*s == ' ') ++s;
    for (i = 0; i < n; ++i) {
        char x = s[i];
        if (x >= 'A' && x <= 'Z') x = (char)(x - 'A' + 'a');
        if (x != p[i]) return 0;
    }
    return 1;
}

static void read_flags(Cx* c, const char* prose) {
    char text[4096];
    size_t n = strlen(prose), i = 0;
    int j, unsure = 0, mentioned[NFLAG] = {0};
    if (n >= sizeof text) n = sizeof text - 1;
    memcpy(text, prose, n);
    text[n] = 0;
    {
        const char* p = text;
        while (*p == ' ') ++p;
        if (!*p || !strncmp(p, "None", 4)) return;
    }
    while (text[i]) {
        size_t s = i;
        char sent[600];
        int flags[NFLAG] = {0}, any = 0;
        char cls;
        /* sentences, and the clauses of one apart by ';' (AND's 'The OF and CF flags are cleared; the SF, ZF, and
           PF flags are set according to the result') */
        while (text[i] && !(text[i] == ';' && !ihas_prefix(text + i + 1, "otherwise")) &&
               !(text[i] == '.' && (text[i + 1] == ' ' || !text[i + 1] || (text[i + 1] >= '0' && text[i + 1] <= '9'))))
            ++i;
        if (i - s >= sizeof sent) {
            unsure = 1;
            if (text[i]) ++i;
            continue;
        }
        memcpy(sent, text + s, i - s);
        sent[i - s] = 0;
        if (text[i]) ++i;
        for (j = 0; j < NFLAG; ++j) {
            const char* q = sent;
            size_t l = 2;
            while ((q = strstr(q, k_flags[j])) != NULL) {
                int before = q == sent || !((q[-1] >= 'A' && q[-1] <= 'Z') || (q[-1] >= 'a' && q[-1] <= 'z'));
                int after = !((q[l] >= 'A' && q[l] <= 'Z') || (q[l] >= 'a' && q[l] <= 'z'));
                if (before && after) flags[j] = 1, any = 1;
                q += l;
            }
        }
        if (!any) {
            if (ihas(sent, "count") && ihas(sent, "is 0") && ihas(sent, "not affected")) c->count0_unaffected = 1;
            if (ihas(sent, "all other flags") && ihas(sent, "cleared")) {
                /* BEXTR's 'All other flags are cleared' */
                for (j = 0; j < NFLAG; ++j)
                    if (!mentioned[j]) mentioned[j] = 1, c->cls[j] = '0';
            }
            continue;
        }
        if (ihas(sent, "according to the result") || ihas(sent, "based on result") || ihas(sent, "based on the result") ||
            ihas(sent, "according to the temporary result") ||
            ihas(sent, "according to the value of the result"))
            cls = 'R';
        else if ((ihas(sent, "cleared") || ihas(sent, "set to 0")) && !ihas(sent, " if ") && !ihas(sent, "otherwise"))
            cls = '0';
        else if (ihas(sent, "set to 1") && !ihas(sent, " if ") && !ihas(sent, "otherwise"))
            cls = '1';
        else if (ihas(sent, "undefined") && !ihas(sent, " if ") && !ihas(sent, "otherwise") && !ihas(sent, "only"))
            cls = 'U';
        else if (ihas(sent, "unaffected") || ihas(sent, "not affected"))
            cls = 'K';
        else if ((ihas(sent, "if the source operand is 0") || ihas(sent, "if the source operand is zero") ||
                  ihas(sent, "if SRC = 0") || ihas(sent, "if the input was zero") || ihas(sent, "if input was zero")) &&
                 (ihas(sent, "otherwise") || ihas(sent, "cleared")))
            cls = 'Z'; /* set when the source is 0 (BSF's ZF, TZCNT's CF) */
        else if (ihas(sent, "is set if the source is not zero"))
            cls = 'N'; /* BLSI's CF */
        else if (ihas(sent, "number of bits set in the source operand is even"))
            cls = 'P'; /* BSF's PF: the parity of the whole source */
        else
            cls = '?', unsure = 1;
        for (j = 0; j < NFLAG; ++j) {
            if (!flags[j]) continue;
            /* a flag a sentence it can't read names stays unread (SHLD's OF: 'For a 1-bit shift, the OF flag is
               set if a sign change occurred', then 'For shifts greater than 1 bit, the OF flag is undefined') */
            if (mentioned[j] && c->cls[j] == '?') continue;
            mentioned[j] = 1;
            c->cls[j] = cls;
        }
    }
    if (unsure)
        for (j = 0; j < NFLAG; ++j)
            if (!mentioned[j]) c->cls[j] = '?';
}

/* the Operation's own flag assignments; the IF whose THEN leaves all flags unchanged */
static void scan_flags(Cx* c, unsigned s) {
    for (; s; s = c->code->nodes[s].next) {
        const XNode* x = &c->code->nodes[s];
        if (x->kind == X_ASSIGN) {
            const XNode* t = &c->code->nodes[x->a];
            if (t->kind == X_NAME && flag_of(t->text) >= 0) c->op_sets[flag_of(t->text)] = 1;
        } else if (x->kind == X_IF) {
            unsigned b;
            for (b = x->b; b; b = c->code->nodes[b].next) {
                const XNode* d = &c->code->nodes[b];
                if (d->kind == X_DO && c->code->nodes[d->a].kind == X_PROSE &&
                    (ihas(c->code->nodes[d->a].text, "flags unchanged") || ihas(c->code->nodes[d->a].text, "not affected")))
                    c->unchanged_if = s;
            }
            scan_flags(c, x->b);
            scan_flags(c, x->c);
        } else if (x->kind == X_WHILE)
            scan_flags(c, x->b);
        else if (x->kind == X_FOR)
            scan_flags(c, x->c);
        else if (x->kind == X_CASE) {
            unsigned a;
            for (a = x->b; a; a = c->code->nodes[a].next) scan_flags(c, c->code->nodes[a].b);
        }
    }
}

/* ---- the section of a page for a form ---- */

/* the mnemonics a header line names ("VPADDB/VPADDW (VEX.128 Encoded Instruction)"): 1 when it is a header */
/* match a mnemonic against an SDM bracket pattern like 'VPDPB[SU,UU,SS]D[,S]' */
static int bracket_match(const char* pat, const char* s) {
    while (*pat) {
        if (*pat == '[') {
            const char* end = strchr(pat, ']');
            const char* p = pat + 1;
            if (!end) return 0;
            while (p <= end) {
                const char* c = p;
                while (c < end && *c != ',') ++c;
                size_t len = (size_t)(c - p);
                if (!strncmp(s, p, len) && bracket_match(end + 1, s + len)) return 1;
                if (c == end) break;
                p = c + 1;
            }
            return 0;
        }
        if (*pat != *s) return 0;
        ++pat, ++s;
    }
    return *s == 0;
}

static int mnem_matches_word(const char* word, const char* mnem) {
    if (!strcmp(word, mnem)) return 1;
    if (strchr(word, '[') && bracket_match(word, mnem)) return 1;
    /* SDM header typos: VPMADDHUQ/VPMADDLUQ (missing '52'), VPSHUFPS (for VSHUFPS), VPORD (omitting VPORQ) */
    if (!strcmp(word, "VPMADDHUQ") && !strcmp(mnem, "VPMADD52HUQ")) return 1;
    if (!strcmp(word, "VPMADDLUQ") && !strcmp(mnem, "VPMADD52LUQ")) return 1;
    if (!strcmp(word, "VPSHUFPS") && !strcmp(mnem, "VSHUFPS")) return 1;
    if (!strcmp(word, "VPORD") && !strcmp(mnem, "VPORQ")) return 1;
    return 0;
}

static int header(const Page* p, const char* line, const char** qual) {
    const char* s = line;
    char word[64];
    size_t l = 0;
    unsigned r;
    int any = 0;
    while (*s == ' ') ++s;
    if (!strncmp(s, "(V)", 3)) s += 3; /* CVTSD2SI's '(V)CVTSD2SI', '(V)CVTTSD2SI (All Versions)' */
    if (!(*s >= 'A' && *s <= 'Z') || strstr(s, ":=") || strchr(s, ';')) return 0;
    while (s[l] && s[l] != ' ' && s[l] != '(' && l + 1 < sizeof word) word[l] = s[l], ++l;
    word[l] = 0;
    {
        char* w = word;
        while (*w && !any) {
            char* slash = strchr(w, '/');
            if (slash) *slash = 0;
            for (r = 0; r < p->nrows && !any; ++r) {
                const char* m = p->rows[r].c[1];
                char mb[64];
                size_t ml = strcspn(m, " ");
                if (ml < sizeof mb) {
                    memcpy(mb, m, ml);
                    mb[ml] = 0;
                    if (mnem_matches_word(w, mb)) any = 1;
                }
            }
            if (!strcmp(w, "IF") || !strcmp(w, "FOR") || !strcmp(w, "CASE") || !strcmp(w, "DEST")) return 0;
            w = slash ? slash + 1 : w + strlen(w);
        }
    }
    *qual = s + l;
    return any;
}

static int header_names(const char* line, const char* mnem) {
    const char* s = line;
    size_t n = strlen(mnem);
    while (*s == ' ') ++s;
    if (!strncmp(s, "(V)", 3)) {
        /* '(V)CVTSD2SI': the legacy form and its VEX one */
        s += 3;
        if (mnem[0] == 'V' && !strncmp(s, mnem + 1, n - 1) && (s[n - 1] == ' ' || s[n - 1] == '(' || !s[n - 1])) return 1;
    }
    while (*s && *s != ' ' && *s != '(') {
        char w[64];
        size_t wl = 0;
        while (*s && *s != '/' && *s != ' ' && *s != '(' && wl + 1 < sizeof w) w[wl++] = *s++;
        w[wl] = 0;
        if (mnem_matches_word(w, mnem)) return 1;
        while (*s && *s != '/' && *s != ' ' && *s != '(') ++s;
        if (*s == '/') ++s;
    }
    return 0;
}

/* 'VEX' as a word of its own (not EVEX's) */
static int vex_word(const char* q) {
    const char* s;
    for (s = q; (s = strstr(s, "VEX")) != NULL; s += 3)
        if (s == q || s[-1] != 'E') return 1;
    return 0;
}

/* a vector length ('128', '256', '512') in a header qualifier, not a memory operand's width ('m128') */
static int has_vlen(const char* q, const char* num) {
    size_t n = strlen(num);
    const char* s;
    for (s = q; (s = strstr(s, num)) != NULL; s += n) {
        if (s > q && (s[-1] == 'm' || s[-1] == 'M' || isdigit((unsigned char)s[-1]))) continue;
        if (isdigit((unsigned char)s[n])) continue;
        return 1;
    }
    return 0;
}

/* the form's part of the Operation: the whole where the page has no headers; NULL (with why) where none fits */
static char* section_for(Cx* c, const char* op) {
    const Page* p = c->f->page;
    const char* lines[2048];
    int nl = 0, i, best = -1, best_score = -1000, ties = 0, nheaders = 0, pass;
    const char* q = op;
    while (*q && nl < 2048) {
        lines[nl++] = q;
        q = strchr(q, '\n');
        if (!q) break;
        ++q;
    }
    /* an override's 'FORM <name>' line heads the section of the form of that Lisp name (a page whose sections the
       manual heads in prose: MOVSS's): consecutive FORM lines share the body that follows them, up to the next FORM */
    for (i = 0; i < nl; ++i)
        if (!strncmp(lines[i], "FORM ", 5)) {
            size_t ln = strcspn(lines[i] + 5, "\n");
            if (ln == strlen(c->f->name) && !strncmp(lines[i] + 5, c->f->name, ln)) {
                int j = i + 1;
                const char* start;
                const char* end = op + strlen(op);
                while (j < nl && !strncmp(lines[j], "FORM ", 5)) ++j;
                start = j < nl ? lines[j] : end;
                for (; j < nl; ++j)
                    if (!strncmp(lines[j], "FORM ", 5)) {
                        end = lines[j];
                        break;
                    }
                return sd_dupn(start, (size_t)(end - start));
            }
        }
    /* A trailing FORM * delegates all remaining forms to the original SDM text. */
    for (i = 0; i < nl; ++i)
        if (!strncmp(lines[i], "FORM *\n", 7)) return section_for(c, lines[i] + 7);
    for (i = 0; i < nl; ++i)
        if (!strncmp(lines[i], "FORM ", 5)) {
            unreadable(c, "no FORM section of the override for this form");
            return NULL;
        }
    /* a VEX form no section names (VMOVD r32/m32, xmm1): the legacy mnemonic's sections, second */
    for (pass = 0; pass < 2 && best < 0; ++pass)
    for (i = 0; i < nl; ++i) {
        const char* qual;
        char buf[256];
        size_t len = strcspn(lines[i], "\n");
        /* L-36: and a legacy form's section headed by the VEX mnemonic alone (MOVHPD's store: 'VMOVHPD (Store)') */
        if (pass && !(c->f->vex && c->f->mnem[0] == 'V') && c->f->vex) break;
        if (len >= sizeof buf) continue;
        memcpy(buf, lines[i], len);
        buf[len] = 0;
        if (!header(p, buf, &qual)) continue;
        if (!pass) ++nheaders;
        if (pass && !c->f->vex) {
            char vm[32];
            snprintf(vm, sizeof vm, "V%s", c->f->mnem);
            if (!header_names(buf, vm)) continue;
        } else if (!header_names(buf, pass ? c->f->mnem + 1 : c->f->mnem))
            continue;
        {
            int score = 0;
            /* 'VMOVHPD (VEX.128 & EVEX Encoded Load)': a VEX section that names EVEX too (L-41) */
            int vexw = vex_word(qual);
            int evex = ihas(qual, "evex") && !vexw, vex = vexw, mmx = ihas(qual, "64-bit operand");
            int legacy = ihas(qual, "legacy") || ihas(qual, "sse");
            /* an EVEX form prefers a header saying EVEX; on EVEX-only pages (VPLZCNTD, VPOPCNTB, VPSHLD), the section
               header names the mnemonic without '(EVEX ...)' — exclude only explicit VEX/legacy/MMX sections */
            if (c->f->evex) {
                if (vexw && !ihas(qual, "evex")) continue;
                if (legacy || (mmx && c->f->vlen)) continue;
                vex = 1, legacy = 0;
                if (ihas(qual, "evex")) score += 4;
            } else if (evex || (mmx && c->f->vlen))
                continue;
            /* MOVD's 'MOVD (When Destination Operand is an XMM Register)', 'MOVQ (When Destination Operand is
               r/m64)', 'MOVD (When Source Operand is an MMX Technology or XMM Register)': the destination's or the
               source's class (an MMX register is no form's); a destination's says more than a source's */
            /* MOVQ's 'When Source Operand is Memory Location ...' and its MMX section: an r/m form's register
               section is its semantics with the operand in memory too (an operand's bits are the same) */
            if (ihas(qual, "memory location") || (ihas(qual, "MMX") && !ihas(qual, "XMM"))) continue;
            /* VEXTRACTF128's 'Memory Destination Form' and 'Register Destination Form', and EVEX pages'
               'When SRC2 Operand is a Memory Source' / 'When SRC2 is Memory' / 'when dest is memory' / 'With Memory
               DEST': an unmasked non-broadcast r/m form's register section gives its semantics in memory too (upper
               register bits are zeroed by write-back; memory stores write only the operand's width) */
            if (ihas(qual, "memory destination") || ihas(qual, "memory source") || ihas(qual, "is memory") ||
                ihas(qual, "memory dest") || ihas(qual, "mem-reg") || ihas(qual, "memory form"))
                continue;
            /* VPERMILPS's '(256-bit immediate version)' and '(256-bit variable version)': an imm8 or not */
            if (ihas(qual, "immediate version") || ihas(qual, "variable version")) {
                int fimm = 0, k2;
                for (k2 = 0; k2 < c->f->nops; ++k2) fimm |= c->f->op[k2].cls == CL_IMM;
                if (fimm != (ihas(qual, "immediate version") != 0)) continue;
                score += 1;
            }
            /* L-35: VMOVUPS's 'VEX.256 Encoded Version, Load - and Register Copy' and '..., Store-Form' (both
               headed VEX.256): the store's destination is the r/m operand, the load's a register */
            if (ihas(qual, "store")) {
                if (!(c->f->nops && c->f->op[0].mem)) continue;
                score += 1;
            } else if (ihas(qual, "load")) {
                if (c->f->nops && c->f->op[0].mem) continue;
                score += 1;
            }
            if (ihas(qual, "When Source and Destination Operands are XMM")) {
                score += 3;
            } else if (ihas(qual, "When Destination") || ihas(qual, "When Source")) {
                int dst = ihas(qual, "When Destination") != 0, k2 = dst ? 0 : 1;
                int isvec = k2 < c->f->nops && c->f->op[k2].cls == CL_VEC;
                int isgpr = k2 < c->f->nops && c->f->op[k2].cls == CL_GPR;
                int ok = (ihas(qual, "XMM") && isvec) || (ihas(qual, "r/m") && isgpr);
                if (!ok) continue;
                score += dst ? 3 : 1;
            }
            /* VMOVQ's 'VMOVQ (VEX.128.F3.0F 7E) With XMM Register Source and Destination': the opcode named */
            while (*qual == ' ') ++qual;
            if (qual[0] == '(' && strstr(qual, "VEX.") && !ihas(qual, "encoded")) {
                char opq[64];
                size_t ol = strcspn(qual + 1, ")");
                if (ol < sizeof opq && ol > 3) {
                    memcpy(opq, qual + 1, ol);
                    opq[ol] = 0;
                    if (opq[ol - 1] == 'H') opq[--ol] = 0; /* VMOVSD's '(VEX.128.F2.0F 11H)' */
                    /* an opcode only: 'VEX... XX', two hex digits last (not '(VEX.256 Version)') */
                    if (ol < 4 || opq[ol - 3] != ' ' || !isxdigit((unsigned char)opq[ol - 1]) ||
                        !isxdigit((unsigned char)opq[ol - 2]))
                        goto not_opcode;
                    {
                        /* the form's opcode without its W field (VEX.128.F3.0F.WIG 7E) */
                        char fo[64];
                        const char* src2 = c->f->opcode;
                        size_t n2 = 0;
                        while (*src2 && n2 + 1 < sizeof fo) {
                            if (!strncmp(src2, ".WIG", 4)) src2 += 4;
                            else if (!strncmp(src2, ".W0", 3) || !strncmp(src2, ".W1", 3)) src2 += 3;
                            else fo[n2++] = *src2++;
                        }
                        fo[n2] = 0;
                        if (!strstr(fo, opq)) continue;
                    }
                    score += 3;
                }
            }
            /* VMOVQ's '(7E - EVEX Encoded Version)' and '(D6 - EVEX Encoded Version)': the primary opcode byte named */
            if (qual[0] == '(' && isxdigit((unsigned char)qual[1]) && isxdigit((unsigned char)qual[2]) &&
                qual[3] == ' ' && qual[4] == '-') {
                char pat[5];
                pat[0] = ' ';
                pat[1] = qual[1];
                pat[2] = qual[2];
                pat[3] = ' ';
                pat[4] = 0;
                if (!strstr(c->f->opcode, pat)) continue;
                score += 3;
            }
        not_opcode:
            /* PSLLW's 'PSLLW (xmm, imm8)' and 'PSLLW (xmm, xmm, xmm/m128)': the operands' shape */
            if (strchr(qual, '(') && (ihas(qual, "xmm") || ihas(qual, "ymm") || ihas(qual, "imm8"))) {
                int fimm = 0, k2;
                for (k2 = 0; k2 < c->f->nops; ++k2) fimm |= c->f->op[k2].cls == CL_IMM;
                if (fimm != (ihas(qual, "imm8") != 0)) continue;
                if (ihas(qual, "ymm") && c->f->vlen != 256) continue;
                /* 'VPSRAQ (EVEX Versions, xmm/m128)' names the count alone, an xmm at every vector length */
                if (!ihas(qual, "ymm") && ihas(qual, "xmm") && c->f->vlen == 256 &&
                    !(c->f->evex && ihas(qual, "Versions, xmm/m128)")))
                    continue;
                score += 1;
            }
            if (c->f->vex && !pass) {
                if (legacy && !vex) continue;
                if (vex) score += 2;
                if (c->f->vlen == 256 && (has_vlen(qual, "256") || ihas(qual, "L1"))) score += 2;
                else if (c->f->vlen == 128 && (has_vlen(qual, "128") || ihas(qual, "L0"))) score += 2;
                else if (c->f->vlen == 128 && ihas(qual, "EVEX.U1.512")) score += 1;
                else if (has_vlen(qual, "128") || has_vlen(qual, "256") || has_vlen(qual, "512"))
                    continue;
            } else {
                if (vex && !legacy) continue;
                if (legacy) score += 2;
            }
            if (score > best_score) best = i, best_score = score, ties = 0;
            else if (score == best_score)
                ++ties;
        }
    }
    if (!nheaders) return sd_dup(op);
    if (best < 0) {
        unreadable(c, "no Operation section for this form");
        return NULL;
    }
    if (ties) {
        unreadable(c, "two Operation sections for this form");
        return NULL;
    }
    {
        /* up to the next header */
        const char* start = lines[best];
        const char* end = op + strlen(op);
        start = strchr(start, '\n');
        start = start ? start + 1 : op + strlen(op);
        for (i = best + 1; i < nl; ++i) {
            const char* qual;
            char buf[256];
            size_t len = strcspn(lines[i], "\n");
            if (len >= sizeof buf) continue;
            memcpy(buf, lines[i], len);
            buf[len] = 0;
            if (header(p, buf, &qual)) {
                end = lines[i];
                break;
            }
        }
        return sd_dupn(start, (size_t)(end - start));
    }
}

static int fp_page(const Page* p) {
    /* 'Floating-Point', or a precision named: SQRTSS's 'Compute Square Root of Scalar Single Precision Value'; the
       FMA pages' titles, cut at their first line ('Fused Negative Multiply-Subtract of') */
    return (ihas(p->title, "Floating-Point") || ihas(p->title, "Single Precision") || ihas(p->title, "Double Precision") ||
            ihas(p->title, "Fused Multiply") || ihas(p->title, "Fused Negative Multiply")) &&
           !ihas(p->title, "Integer") && !ihas(p->title, "Bitwise") &&
           !ihas(p->title, "Logical") && !ihas(p->title, "Move") && !ihas(p->title, "Blend") &&
           !ihas(p->title, "Shuffle") && !ihas(p->title, "Unpack") && !ihas(p->title, "Extract") &&
           !ihas(p->title, "Insert") && !ihas(p->title, "Broadcast") && !ihas(p->title, "Convert");
}

/* POPCNT's Operation is a C loop ('For (i=0; i < OperandSize; i++) { ... Count++; }'), which the notation doesn't
   have: the override tools/sdmgen/sdm/POPCNT.sdm says it as BitCount */

const char* sd_semantics(Form* f, Buf* out, Buf* attrs) {
    Cx* c = (Cx*)sd_alloc(sizeof *c);
    XCode code = {0};
    unsigned first;
    char* text;
    Buf body = {0};
    int k, any;
    const char* why;
    c->f = f;
    c->operation = f->page->operation;
    c->fp = fp_page(f->page);
    c->sig = f->page->sig;
    if (!f->page->operation[0] || !strcmp(f->page->operation, "\n")) {
        free(c);
        return "no Operation section";
    }
    {
        char* body = take_procs(c, f->page->operation);
        text = section_for(c, body);
        free(body);
    }
    if (!text) {
        why = sd_dup(c->why);
        free(c);
        return why;
    }
    first = x_parse(&code, text);
    c->code = &code;
    c->first = first;
    if (!first) unreadable(c, "an empty section");
    read_flags(c, f->page->flags);
    if (!c->why) scan_flags(c, first);
    if (!c->why) exec_list(c, &body, 4, first);
    if (!c->why && c->res_readback) {
        /* SF, ZF and PF of the result */
        Buf f2 = {0};
        any = 0;
        for (k = 0; k < NFLAG; ++k) {
            if (c->cls[k] != 'R' || c->op_sets[k] || !(k == 1 || k == 3 || k == 4)) continue;
            if (!any) buf_str(&f2, "(setq");
            any = 1;
            if (k == 4) buf_fmt(&f2, " sf (bit-at %s %d)", c->res_readback, c->res_w - 1);
            if (k == 3) buf_fmt(&f2, " zf (b2i (= %s 0))", c->res_readback);
            if (k == 1) buf_fmt(&f2, " pf (even-parity 8 %s)", c->res_readback);
            c->result_done[k] = 1;
        }
        if (any) {
            buf_str(&f2, ")");
            if (c->unchanged_if) {
                /* SAL's: the flags of the result, but where the count is 0 */
                const XNode* ifn = &c->code->nodes[c->unchanged_if];
                V g = eval(c, ifn->a);
                if (g.k == K_CONST) {
                    if (!g.c) emit(&body, 4, f2.s);
                } else if (g.k != K_NONE)
                    emit(&body, 4, fmt("(unless %s\n%*s%s)", as_bool(c, g), 6, "", f2.s));
            } else if (c->count0_unaffected) {
                V g = read_name(c, "COUNT");
                if (g.k != K_NONE) emit(&body, 4, fmt("(unless (= %s 0)\n%*s%s)", as_int(g), 6, "", f2.s));
            } else
                emit(&body, 4, f2.s);
        }
        free(f2.s);
    }
    if (!c->why) {
        /* the flags the prose clears or sets */
        Buf f2 = {0};
        any = 0;
        for (k = 0; k < NFLAG; ++k) {
            if (c->op_sets[k]) continue;
            if (c->cls[k] == '0' || c->cls[k] == '1') {
                buf_fmt(&f2, "%s %s %c", any ? "" : "(setq", k_lflags[k], c->cls[k]);
                any = 1;
            } else if (c->cls[k] == 'P') {
                V src = read_name(c, "SRC");
                if (src.k != K_BITS) break;
                buf_fmt(&f2, "%s %s (even-parity %d %s)", any ? "" : "(setq", k_lflags[k], src.w, src.s);
                any = 1;
            } else if (c->cls[k] == 'Z' || c->cls[k] == 'N') {
                V src = read_name(c, "SRC");
                if (src.k == K_NONE) break;
                buf_fmt(&f2, "%s %s (b2i (%s %s 0))", any ? "" : "(setq", k_lflags[k], c->cls[k] == 'Z' ? "=" : "/=",
                        as_int(src));
                any = 1;
            }
        }
        if (any) {
            buf_str(&f2, ")");
            emit(&body, 4, f2.s);
        }
        free(f2.s);
    }
    if (!c->why) {
        /* the flags the prose leaves undefined (and the Operation does not set): (undefined 1) */
        Buf f2 = {0};
        any = 0;
        for (k = 0; k < NFLAG; ++k)
            if (c->cls[k] == 'U' && !c->op_sets[k]) {
                buf_fmt(&f2, "%s %s (undefined 1)", any ? "" : "(setq", k_lflags[k]);
                any = 1;
            }
        if (any) {
            buf_str(&f2, ")");
            if (c->unchanged_if) {
                /* SAL's: not where the count is 0 (the flags unaffected) */
                const XNode* ifn = &c->code->nodes[c->unchanged_if];
                V g = eval(c, ifn->a);
                if (g.k == K_CONST) {
                    if (!g.c) emit(&body, 4, f2.s);
                } else if (g.k != K_NONE)
                    emit(&body, 4, fmt("(unless %s\n%*s%s)", as_bool(c, g), 6, "", f2.s));
            } else if (c->count0_unaffected) {
                V g = read_name(c, "COUNT");
                if (g.k != K_NONE) emit(&body, 4, fmt("(unless (= %s 0)\n%*s%s)", as_int(g), 6, "", f2.s));
            } else
                emit(&body, 4, f2.s);
        }
        free(f2.s);
    }
    if (c->why) {
        why = sd_dup(c->why);
        x_code_free(&code);
        free(text);
        free(body.s);
        free(c);
        return why;
    }
    /* attributes: what the flags are where the body doesn't say */
    any = 0;
    for (k = 0; k < NFLAG; ++k)
        if ((c->cls[k] == 'U' || c->undefined[k]) && !(c->op_sets[k] && !c->undefined[k] && c->cls[k] != 'U')) {
            buf_str(attrs, any ? " " : "\n   :undefined (");
            buf_str(attrs, k_lflags[k]);
            any = 1;
        }
    if (c->undef_names[0]) {
        buf_str(attrs, any ? c->undef_names : "\n   :undefined (");
        if (!any) buf_str(attrs, c->undef_names + 1);
        any = 1;
    }
    if (any) buf_str(attrs, ")");
    any = 0;
    for (k = 0; k < NFLAG; ++k)
        if (!c->op_sets[k] && ((c->cls[k] == '?') || (c->cls[k] == 'R' && !c->result_done[k]))) {
            buf_str(attrs, any ? " " : "\n   :flags-unread (");
            buf_str(attrs, k_lflags[k]);
            any = 1;
        }
    if (any) buf_str(attrs, ")");
    /* the temporaries */
    any = 0;
    for (k = 0; k < c->nloc; ++k)
        if (c->loc[k].declared) {
            if (!any) buf_str(out, "\n  (let (");
            buf_fmt(out, "%s(%s %s)", any ? " " : "", c->loc[k].lisp, c->loc[k].k == K_BOOL ? "nil" : "0");
            any = 1;
        }
    if (any) {
        buf_str(out, ")");
        /* a temporary wider than 64 bits at its width: ctil grows a local's type with each assignment and,
           past a few, freezes it at its storage class (a loop counter's), so TEMP built by DPBs of 16 bits
           at a time froze at 64 and the DPB at bit 64 trapped at run time. Include full-width ZMM
           temporaries only for forms that actually operate on ZMM registers. */
        any = 0;
        for (k = 0; k < c->nloc; ++k)
            if (c->loc[k].declared && c->loc[k].k == K_BITS && c->loc[k].w > 64 &&
                c->loc[k].w <= (c->f->vlen == 512 ? 512 : 256)) {
                if (!any) buf_str(out, "\n    (declare");
                /* IMUL's TMP_XP holds the signed product of two operands of W/2 bits (its SignExtend compare
                   reads it as signed): (signed-byte W), as an (unsigned-byte W) trapped on a negative product */
                buf_fmt(out, " (type (%s %d) %s)", c->loc[k].sgn ? "signed-byte" : "unsigned-byte", c->loc[k].w,
                        c->loc[k].lisp);
                any = 1;
            }
        if (any) buf_str(out, ")");
        buf_str(out, body.s ? body.s : "");
        buf_str(out, ")");
    } else if (body.s) {
        /* the body's lines one level out */
        const char* s = body.s;
        while (*s) {
            if (*s == '\n' && s[1] == ' ' && s[2] == ' ') {
                buf_str(out, "\n");
                s += 3;
                continue;
            }
            buf_add(out, s, 1);
            ++s;
        }
    }
    x_code_free(&code);
    free(text);
    free(body.s);
    free(c);
    return NULL;
}
