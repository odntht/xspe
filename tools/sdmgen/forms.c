/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The instruction forms of the opcode tables: one per row valid in 64-bit mode, with its encoding (prefixes, REX.W,
   VEX fields, opcode, ModRM, immediates) and its operands (class, width, how each is encoded, read or written).
   Ported in part from ScarletNX's tools/sailgen/isel.c (parse_opcode, operand_kind, forms_of), widened to the SSE and
   AVX forms and to the operands the description models. A row this can't read is a skip, with why, which main.c
   writes into the unread list (src/isa/x86/gen/unread.lisp) */
#include "sdmgen.h"
#include <stdlib.h>
#include <string.h>

static int starts(const char* s, const char* p) { return !strncmp(s, p, strlen(p)); }
static const char* ws(const char* s) {
    while (*s == ' ') ++s;
    return s;
}

static void skip(Forms* out, const Page* p, const PRow* r, const char* why) {
    if (out->nskips == out->skips_cap) {
        out->skips_cap = out->skips_cap ? out->skips_cap * 2 : 256;
        out->skips = (struct Skip*)realloc(out->skips, out->skips_cap * sizeof *out->skips);
        if (!out->skips) exit(1);
    }
    out->skips[out->nskips].page = p;
    out->skips[out->nskips].row = r;
    out->skips[out->nskips++].why = why;
}

static int hex2(const char* s, int* out) {
    int v = 0, k;
    for (k = 0; k < 2; ++k) {
        int c = s[k], d;
        if (c >= '0' && c <= '9') d = c - '0';
        else if (c >= 'A' && c <= 'F') d = c - 'A' + 10;
        else if (c >= 'a' && c <= 'f') d = c - 'a' + 10; /* PMOVSX's '66 0f 38 20' (S-10) */
        else return 0;
        v = v * 16 + d;
    }
    *out = v;
    return 1;
}

/* the opcode column: NULL, or why it isn't read */
/* the EVEX.256 forms read, each because no VEX.256 form does the same: the 128-bit lane moves of a ymm (Vol. 2C,
   VINSERTI128/VINSERTI32x4/..., and VEXTRACTI128/VEXTRACTI32x4/...), which reach xmm16-xmm31's upper halves; the
   integer operations on a ymm's lanes that AVX-512 brought, whose EVEX.128 forms the vector plans have; and the
   moves of each lane's low half, a ymm's lanes into an xmm's. The other EVEX.256 forms stay unread: those a VEX.256
   form repeats, the permutes across lanes, and masks */
static const char* const k_evex256[] = {
    /* the lane moves */
    "VINSERTI32X4", "VINSERTI64X2", "VEXTRACTI32X4", "VEXTRACTI64X2",
    /* any function of three bits; the shifts of 16-bit lanes, and VPSRAD's and VPSRAVD's at 64 bits */
    "VPTERNLOGD", "VPTERNLOGQ", "VPSLLVW", "VPSRLVW", "VPSRAVW", "VPSRAQ", "VPSRAVQ",
    /* the double shifts, the rotates */
    "VPSHLDW", "VPSHLDD", "VPSHLDQ", "VPSHLDVW", "VPSHLDVD", "VPSHLDVQ", "VPSHRDW", "VPSHRDD", "VPSHRDQ",
    "VPSHRDVW", "VPSHRDVD", "VPSHRDVQ", "VPROLD", "VPROLQ", "VPROLVD", "VPROLVQ", "VPRORD", "VPRORQ", "VPRORVD",
    "VPRORVQ",
    /* arithmetic AVX2 has no form of */
    "VPLZCNTD", "VPLZCNTQ", "VPMULLQ", "VPABSQ", "VPMINSQ", "VPMINUQ", "VPMAXSQ", "VPMAXUQ",
    /* each lane's low half, into an xmm */
    "VPMOVQD", "VPMOVDW", "VPMOVWB"};

/* Unmasked EVEX.512 lane moves already modelled by the x86 register file. */
static int evex512_read(const char* mnem) {
    return !strcmp(mnem, "VINSERTI32X4") || !strcmp(mnem, "VEXTRACTI32X4") ||
           !strcmp(mnem, "VINSERTI64X4") || !strcmp(mnem, "VEXTRACTI64X4") ||
           !strcmp(mnem, "VINSERTF32X4") || !strcmp(mnem, "VEXTRACTF32X4");
}

static int evex256_read(const char* mnem) {
    unsigned i;
    for (i = 0; i < sizeof k_evex256 / sizeof *k_evex256; ++i)
        if (!strcmp(mnem, k_evex256[i])) return 1;
    return 0;
}

static const char* parse_opcode(Form* f, const char* s0) {
    char buf[96];
    char* tok[24];
    int n = 0, i, bytes[8], nb = 0;
    size_t len = strlen(s0);
    if (len >= sizeof buf) return "an opcode column too long";
    memcpy(buf, s0, len + 1);
    for (i = 0; buf[i]; ++i)
        if (buf[i] == ',') buf[i] = ' '; /* PAVGB's '66 0F E0, /r' (S-9) */
    for (i = 0; buf[i]; ++i)
        if (buf[i] == '.' && buf[i + 1] == ' ') memmove(buf + i + 1, buf + i + 2, strlen(buf + i + 2) + 1);
    /* PMOVSX's '66 0f 38 20' (S-10): hex digits in capitals */
    for (i = 0; buf[i]; ++i)
        if (buf[i] >= 'a' && buf[i] <= 'f' && (i == 0 || buf[i - 1] == ' ' || (buf[i - 1] >= '0' && buf[i - 1] <= '9')) &&
            (buf[i + 1] == ' ' || !buf[i + 1] || (buf[i + 1] >= '0' && buf[i + 1] <= '9')) && (i == 0 || buf[i - 1] != '/'))
            buf[i] = (char)(buf[i] - 'a' + 'A');
    for (i = 0; buf[i]; ++i)
        if (buf[i] == ' ' && buf[i + 1] == ' ') memmove(buf + i, buf + i + 1, strlen(buf + i + 1) + 1), --i;
    /* L-56: VPMOVZXDQ xmm's 'VEX.128.66.0F 38.WIG 35 /r', a space inside the prefix's map;
       PMOVZX's 'EVEX.128.66.0F38 30.WIG /r', .WIG after the opcode; '/ib' -> 'ib' */
    if (starts(buf, "VEX.") || starts(buf, "EVEX.")) {
        char* q = strstr(buf, ".0F 38.");
        if (!q) q = strstr(buf, ".0F 3A.");
        if (q && q < strchr(buf, ' ') + 1) memmove(q + 3, q + 4, strlen(q + 4) + 1);
    }
    {
        char* w = strstr(buf, ".WIG ");
        char* sp0 = strchr(buf, ' ');
        if (w && sp0 && w > sp0) {
            /* move '.WIG' from the opcode byte to the end of the prefix token */
            memmove(w, w + 4, strlen(w + 4) + 1);
            if (strlen(buf) + 4 < sizeof buf) {
                memmove(sp0 + 4, sp0, strlen(sp0) + 1);
                memcpy(sp0, ".WIG", 4);
            }
        }
    }
    {
        char* ib = strstr(buf, " /ib");
        if (ib && (!ib[4] || ib[4] == ' ')) memmove(ib + 1, ib + 2, strlen(ib + 2) + 1);
    }
    /* L-107: ADX spells W in lower case; the legacy SSE4.2 string compares spell ib as imm8. */
    {
        char* w = strstr(buf, "REX.w ");
        /* Separate the system rows' ModR/M word for the encoder too. */
        char* op = strstr(buf, "0F ");
        if (op && (!strcmp(op, "0F 01/7") || !strcmp(op, "0F 02/r"))) {
            if (strlen(buf) + 1 >= sizeof buf) return "an opcode column too long";
            memmove(op + 6, op + 5, 3);
            op[5] = ' ';
        }
        if (w) w[4] = 'W';
        if ((w = strstr(buf, " /r imm8")) && !w[8]) strcpy(w + 4, "ib");
    }
    /* the column as the description keeps it: pdftotext's spaces and commas mended */
    snprintf(f->opcode, sizeof f->opcode, "%s", buf);
    {
        char* p = buf;
        while (*p && n < 24) {
            while (*p == ' ') ++p;
            if (!*p) break;
            tok[n++] = p;
            while (*p && *p != ' ') ++p;
            if (*p) *p++ = 0;
        }
    }
    f->modrm = -1;
    f->extra = -1;
    for (i = 0; i < n; ++i) {
        char* t = tok[i];
        int b;
        if (!strcmp(t, "+") || !strcmp(t, "NP") || !strcmp(t, "NFx")) continue;
        if (!strcmp(t, "REX.W")) {
            f->rex_w = 1;
            continue;
        }
        if (!strcmp(t, "REX") || starts(t, "REX.R")) return "a REX row (the encoder adds REX where it is needed)";
        if (starts(t, "VEX.") || starts(t, "EVEX.")) {
            /* EVEX's fields as VEX's (Vol. 2A, 2.7.1, Table 2-32): its pp, map and W; 'LLIG', EVEX.L'L ignored,
               is a scalar form's */
            int ev = t[0] == 'E';
            char* q = t + (ev ? 5 : 4);
            /* 32-bit mode reads no EVEX form (no i386 model has AVX-512) */
            if (ev && sd_mode == 32) return "EVEX (AVX-512) is not modelled";
            f->vex = 1;
            f->evex = ev;
            while (*q) {
                char* dot = strchr(q, '.');
                size_t l = dot ? (size_t)(dot - q) : strlen(q);
#define IS(x) (l == strlen(x) && !strncmp(q, x, l))
                if (ev && IS("256") && evex256_read(f->mnem)) f->vex_l = 1;
                else if (ev && (IS("256") || (IS("512") && !evex512_read(f->mnem))))
                    return "an EVEX 256/512-bit vector form is not modelled";
                if (ev && (IS("MAP5") || IS("MAP6"))) return "an EVEX map 5 or 6 form (AVX512-FP16) is not modelled";
                if (ev && IS("LLIG")) f->vex_l = 0, f->vex_lig = 1;
                else if (ev && IS("NP")) f->vex_pp = 0;
                else if (ev && IS("512")) f->vex_l = 0; /* enc.c records L'L in E_RC */
                else if (IS("LZ") || IS("L0") || IS("128")) f->vex_l = 0;
                else if (IS("LIG")) f->vex_l = 0, f->vex_lig = 1;
                else if (IS("L1") || IS("256")) f->vex_l = 1;
                else if (IS("66")) f->vex_pp = 1;
                else if (IS("F3")) f->vex_pp = 2;
                else if (IS("F2")) f->vex_pp = 3;
                else if (IS("0F")) f->vex_map = 1;
                else if (IS("0F38")) f->vex_map = 2;
                else if (IS("0F3A")) f->vex_map = 3;
                else if (IS("W0")) f->vex_w = 0;
                else if (IS("W1")) f->vex_w = 1;
                else if (IS("WIG")) f->vex_w = 0, f->vex_wig = 1;
                else return ev ? "an EVEX field it can't read" : "a VEX field it can't read";
#undef IS
                q += l;
                if (*q == '.') ++q;
            }
            if (!f->vex_map) return ev ? "an EVEX prefix without its map" : "a VEX prefix without its map";
            f->map = f->vex_map;
            continue;
        }
        if (t[0] == '/' && t[1] == 'r' && (!t[2] || (t[2] >= '0' && t[2] <= '9' && !t[3]))) { /* '/r1': a footnote */
            f->modrm = 8;
            continue;
        }
        if (t[0] == '/' && t[1] >= '0' && t[1] <= '7' && !t[2]) {
            f->modrm = t[1] - '0';
            continue;
        }
        if (!strcmp(t, "/is4")) {
            f->imm_bytes = 1;
            continue;
        }
        if (!strcmp(t, "ib") || !strcmp(t, "iw") || !strcmp(t, "id") || !strcmp(t, "io") || !strcmp(t, "cb") ||
            !strcmp(t, "cw") || !strcmp(t, "cd")) {
            int k = t[1] == 'b' ? 1 : t[1] == 'w' ? 2 : t[1] == 'd' ? 4 : 8;
            if (f->imm_bytes) f->imm2_bytes = k;
            else
                f->imm_bytes = k;
            continue;
        }
        if (!strcmp(t, "cp") || !strcmp(t, "co") || !strcmp(t, "ct")) return "a far pointer";
        if (!strcmp(t, "rb") || !strcmp(t, "rw") || !strcmp(t, "rd") || !strcmp(t, "ro")) {
            f->plus_r = 1;
            continue;
        }
        if (strlen(t) >= 2 && hex2(t, &b)) {
            const char* rest = t + 2;
            if (*rest == '+') {
                ++rest;
                if (*rest == 'i') return "an x87 register in the opcode";
                f->plus_r = 1;
                if (*rest && strcmp(rest, "rb") && strcmp(rest, "rw") && strcmp(rest, "rd") && strcmp(rest, "ro"))
                    return "an opcode it can't read";
            } else if (*rest) {
                if (!strcmp(rest, "/r")) f->modrm = 8; /* '55/r' */
                else if (hex2(rest, &bytes[7]) && !rest[2] && b == 0x0F) {
                    /* GF2P8AFFINEQB's '0F3A' (S-11) */
                    if (nb >= 6) return "an opcode too long";
                    bytes[nb++] = b;
                    b = bytes[7];
                } else
                    return "an opcode it can't read";
            }
            if (!nb && !f->vex && (b == 0x66 || b == 0xF2 || b == 0xF3) && i + 1 < n) {
                if (b == 0x66) f->p66 = 1;
                else
                    f->prep = b == 0xF3 ? 1 : 2;
                continue;
            }
            if (nb >= 6) return "an opcode too long";
            bytes[nb++] = b;
            continue;
        }
        return "an opcode column word it can't read";
    }
    if (!nb) return "no opcode byte";
    /* FSTCW, FINIT, FCLEX...: FWAIT (9B), then the no-wait form's bytes: two instructions (Vol. 1, 8.3.12), which
       the decoder sees as such */
    if (bytes[0] == 0x9B && nb > 1 && !f->vex) return "FWAIT and a no-wait form: two instructions";
    i = 0;
    if (!f->vex) {
        if (bytes[0] == 0x0F && nb >= 2) {
            i = 1;
            f->map = 1;
            if (nb >= 3 && (bytes[1] == 0x38 || bytes[1] == 0x3A)) {
                f->map = bytes[1] == 0x38 ? 2 : 3;
                i = 2;
            }
        }
    }
    f->opc = bytes[i++];
    if (i < nb) f->extra = bytes[i++];
    if (i < nb) return "an opcode of more bytes than it models";
    return NULL;
}

/* an operand of the instruction column: 1, or 0 with *why */
static int operand(Form* f, const char* s, Opnd* o, const char** why) {
    static const char* const f64[] = {"RAX", "RCX", "RDX", "RBX", NULL};
    static const char* const f32[] = {"EAX", "ECX", "EDX", "EBX", NULL};
    static const char* const f16[] = {"AX", "CX", "DX", "BX", NULL};
    static const char* const f8[] = {"AL", "CL", "DL", "BL", NULL};
    int k, n;
    char* end;
    memset(o, 0, sizeof *o);
    /* LAR and LSL (L-107): the same width on either side, as in the system forms. */
    if (!strcmp(s, "r16/m16")) s = "r/m16";
    snprintf(o->text, sizeof o->text, "%s", s);
    /* IN and OUT's port (Vol. 2A, IN; Vol. 2B, OUT): DX or a byte immediate, a number in the I/O address space
       (Vol. 1, 20.3), which the machine's port space answers (defx86's port class); its width the access's, the
       other operand's (forms below). 64-bit mode's are not modelled */
    if (sd_mode == 32 && (!strcmp(f->mnem, "IN") || !strcmp(f->mnem, "OUT"))) {
        if (!strcmp(s, "DX")) return o->cls = CL_PORT, o->role = R_FIXED, o->fixed = 2, o->regonly = 1, 1;
        if (!strcmp(s, "imm8")) return o->cls = CL_PORT, o->role = R_IMM, 1;
    }
    for (k = 0; f64[k]; ++k) {
        int w = !strcmp(s, f64[k]) ? 64 : !strcmp(s, f32[k]) ? 32 : !strcmp(s, f16[k]) ? 16 : !strcmp(s, f8[k]) ? 8 : 0;
        if (w) {
            if (k == 2 && w == 16 && (!strcmp(f->mnem, "IN") || !strcmp(f->mnem, "OUT")))
                return *why = "an I/O port", 0;
            o->cls = CL_GPR, o->width = w, o->role = R_FIXED, o->fixed = k, o->regonly = 1;
            return 1;
        }
    }
    if (!strcmp(s, "1")) return o->cls = CL_ONE, o->width = 8, o->role = R_FIXED, 1;
    if (starts(s, "xmm") || starts(s, "ymm") || starts(s, "zmm")) {
        const char* q = s + 3;
        o->cls = CL_VEC;
        o->width = s[0] == 'x' ? 128 : s[0] == 'y' ? 256 : 512;
        if (*q >= '0' && *q <= '9') ++q;
        if (!*q) return o->regonly = 1, 1;
        if (*q == '/') {
            const char* m = q + 1;
            while (*m == ' ') ++m; /* SDM typo: 'xmm2/ m128' (VPSLLDQ EVEX.128) */
            if (*m == 'm') {
                ++m;
                if (*m == 'm') ++m; /* SDM typo: 'xmm2/mm128' (VMOVDQU32 EVEX.128) */
                if ((n = (int)strtol(m, &end, 10)) >= 8 && n <= 256 && !*end)
                    return o->mem = n, 1;
            }
        }
        return *why = "a vector operand it can't read", 0;
    }
    if (!strcmp(s, "<XMM0>")) return o->cls = CL_VEC, o->width = 128, o->role = R_FIXED, o->fixed = 0, o->regonly = 1, 1;
    if (starts(s, "mm") || starts(s, "ST(") || !strcmp(s, "ST")) return *why = "MMX and x87 are not modelled", 0;
    if (starts(s, "k") || strchr(s, '{')) return *why = "AVX-512 is not modelled", 0;
    if (!strcmp(s, "reg")) return o->cls = CL_GPR, o->width = f->rex_w || (f->vex && f->vex_w) ? 64 : 32, o->regonly = 1, 1;
    /* MOV's 'r16/r32/m16, Sreg' (8C /r, L-106): its 16-bit operand size is the row before ('r/m16, Sreg',
       66H), so this one is the 32-bit size's: a register zero-extended to 32 bits, or 16 bits of memory */
    if (starts(s, "reg/m") || starts(s, "r32/m") || starts(s, "r64/m") || starts(s, "r16/r32/m")) {
        n = atoi(strrchr(s, 'm') + 1);
        if (n != 8 && n != 16 && n != 32 && n != 64) return *why = "an operand it can't read", 0;
        o->cls = CL_GPR;
        o->width = starts(s, "r64") ? 64 : starts(s, "r32") || starts(s, "r16/r32") ? 32 : (f->rex_w ? 64 : 32);
        o->mem = n;
        return 1;
    }
    if (starts(s, "r/m")) {
        n = (int)strtol(s + 3, &end, 10);
        if ((n == 8 || n == 16 || n == 32 || n == 64) && !*end) return o->cls = CL_GPR, o->width = n, o->mem = n, 1;
        return *why = "an operand it can't read", 0;
    }
    if (s[0] == 'r' && s[1] >= '0' && s[1] <= '9') {
        n = (int)strtol(s + 1, &end, 10);
        if ((n == 8 || n == 16 || n == 32 || n == 64) && (!*end || ((*end == 'a' || *end == 'b') && !end[1])))
            return o->cls = CL_GPR, o->width = n, o->regonly = 1, 1;
        return *why = "an operand it can't read", 0;
    }
    if (starts(s, "imm")) {
        n = (int)strtol(s + 3, &end, 10);
        if ((n == 8 || n == 16 || n == 32 || n == 64) && !*end) return o->cls = CL_IMM, o->width = n, 1;
    }
    if (starts(s, "rel")) {
        n = (int)strtol(s + 3, &end, 10);
        if ((n == 8 || n == 16 || n == 32) && !*end) return o->cls = CL_REL, o->width = n, 1;
    }
    if (!strcmp(s, "m") || !strcmp(s, "mem")) return o->cls = CL_MEM, o->width = 64, o->mem = 8, 1;
    if (s[0] == 'm' && s[1] >= '0' && s[1] <= '9') {
        n = (int)strtol(s + 1, &end, 10);
        if ((n == 8 || n == 16 || n == 32 || n == 64 || n == 128 || n == 256) && !*end)
            return o->cls = CL_MEM, o->width = n, o->mem = n, 1;
    }
    /* the x87 control and status words' memory operand (FLDCW, FSTCW, FSTSW) */
    if (!strcmp(s, "m2byte")) return o->cls = CL_MEM, o->width = 16, o->mem = 16, 1;
    /* the x87 environment and state images (FLDENV, FNSTENV, FRSTOR, FNSAVE): memory at an address, as 'm' */
    if (!strcmp(s, "m14/28byte") || !strcmp(s, "m94/108byte")) return o->cls = CL_MEM, o->width = 64, o->mem = 8, 1;
    if (starts(s, "vm")) return *why = "a vector of indices (VSIB) is not modelled", 0;
    /* MOV's memory offset (A0-A3): the operand at an address the instruction holds, of the address size
       (Vol. 2B, MOV, note 3: 'a simple offset relative to the segment base'; L-67). 64-bit mode's (an 8-byte
       offset, or 4 with 67H) is not modelled */
    if (starts(s, "moffs")) {
        n = (int)strtol(s + 5, &end, 10);
        if ((n != 8 && n != 16 && n != 32 && n != 64) || *end) return *why = "an operand it can't read", 0;
        if (sd_mode == 64) return *why = "a memory offset operand is not modelled in 64-bit mode", 0;
        return o->cls = CL_MEM, o->width = n, o->role = R_MOFFS, 1;
    }
    /* a segment register (ModRM.reg): defx86's sreg class, what 64-bit mode makes of it (Vol. 3A, 3.4.4) */
    if (!strcmp(s, "Sreg")) return o->cls = CL_SREG, o->width = 16, o->regonly = 1, 1;
    if (starts(s, "CR") || starts(s, "DR") || starts(s, "ptr") || starts(s, "bnd") ||
        starts(s, "tmm") || starts(s, "m16:") || strchr(s, '&') || strchr(s, ':') || !strcmp(s, "DX") ||
        !strcmp(s, "SS") || !strcmp(s, "CS") || !strcmp(s, "DS") || !strcmp(s, "ES") || !strcmp(s, "FS") ||
        !strcmp(s, "GS"))
        return *why = "a system or segment operand is not modelled", 0;
    return *why = "an operand it can't read", 0;
}

static int role_of(const char* s, int* read, int* write) {
    const char* paren = strchr(s, '(');
    *read = *write = 0;
    if (paren) {
        *read = strchr(paren, 'r') != NULL;
        *write = strchr(paren, 'w') != NULL;
    }
    if (starts(s, "ModRM:reg")) return R_REG;
    if (starts(s, "ModRM:r/m")) return R_RM;
    /* 'EVEX.vvvv' too, in a VEX row whose Op/En the page shares with an EVEX row (VMOVSD's 11 /r, L-66) */
    if (starts(s, "VEX.vvvv") || starts(s, "EVEX.vvvv")) return R_VVVV;
    if (starts(s, "imm8[7:4]") || starts(s, "Imm8[7:4]") || starts(s, "is4")) return *read = 1, R_IS4;
    if (starts(s, "imm") || starts(s, "Imm") || starts(s, "iw") || starts(s, "ib") || starts(s, "id") ||
        starts(s, "Offset") || starts(s, "offset"))
        return *read = 1, R_IMM;
    if (starts(s, "opcode") || starts(s, "Opcode")) return R_OPREG;
    if (starts(s, "Moffs")) return *read = !*write || *read, R_MOFFS;
    return R_FIXED;
}

/* the encoding tables of the pages with EVEX forms have a tuple type before the operands: 1 when ENC's first
   entry is one (for a form of N operands), else 0 */
static int enc_skipcol(const PEnc* enc, int n) {
    return n && enc->nop > n &&
           (!strcmp(enc->op[0], "N/A") || !strcmp(enc->op[0], "NA") || strstr(enc->op[0], "Tuple") ||
            strstr(enc->op[0], "Full") || strstr(enc->op[0], "Half") || strstr(enc->op[0], "Quarter") ||
            strstr(enc->op[0], "Eighth") || strstr(enc->op[0], "Mem") || strstr(enc->op[0], "Scalar") ||
            strstr(enc->op[0], "MOVDDUP"));
}

/* does Op/En row ENC fit form F's N operands: is each column that names a fixed register (AX/EAX/RAX) an operand
   the form names as one, not a register it takes from the encoding (r16 in 'XCHG AX, r16')? */
static int enc_fits(const Form* f, const PEnc* enc, int n) {
    int k, skip = enc_skipcol(enc, n), rd, wr;
    for (k = 0; k < n && k + skip < enc->nop; ++k) {
        const Opnd* o = &f->op[k];
        if (role_of(enc->op[k + skip], &rd, &wr) == R_FIXED && o->role != R_FIXED && o->role != R_MOFFS &&
            o->cls != CL_PORT && o->cls != CL_IMM && o->cls != CL_REL)
            return 0;
    }
    return 1;
}

/* an EVEX row's instruction column as its forms read it: the opmask ('{k1}{z}', '{k1}') dropped, the forms having
   none (EVEX.aaa = 000: no masking, Vol. 2A, 2.7.3), and the operand marked '{er}' a register with the mark
   removed, embedded rounding being of the register-to-register forms only (2.7.8: 'Static rounding control ...
   applies only to register-to-register flavor'). 1 when the row has an {er} operand, its last; 0 when it has none;
   -1 when one is not the last (no row has it so) */
static int evex_column(char* ins) {
    char *p, *start, *slash;
    while ((p = strstr(ins, "{k1}")) != NULL) {
        char* e = p + 4;
        if (!strncmp(e, "{z}", 3)) e += 3;
        while (p > ins && p[-1] == ' ') --p;
        memmove(p, e, strlen(e) + 1);
    }
    while ((p = strstr(ins, "bcst")) != NULL) {
        char* s = p;
        while (s > ins && s[-1] != '/' && s[-1] != ' ' && s[-1] != ',') --s;
        if (s > ins && s[-1] == '/') memmove(s - 1, p + 4, strlen(p + 4) + 1);
        else
            break;
    }
    p = strstr(ins, "{er}");
    if (!p) return 0;
    if (p[4] && strspn(p + 4, " ") != strlen(p + 4)) return -1;
    while (p > ins && p[-1] == ' ') --p;
    *p = 0;
    for (start = p; start > ins && start[-1] != ' ' && start[-1] != ','; --start)
        ;
    /* xmm3/m64 -> xmm3, r/m64 -> r64, r64/m64 -> r64 */
    slash = strchr(start, '/');
    if (slash && slash[1] == 'm' && slash == start + 1 && start[0] == 'r') memmove(slash, slash + 2, strlen(slash + 2) + 1);
    else if (slash)
        *slash = 0;
    return 1;
}

/* the 16-bit forms whose rows have no operand to say so: the operand-size prefix the opcode column leaves out */
static int word_form(const char* m) {
    static const char* const w[] = {"CBW", "CWD", "CMPSW", "LODSW", "MOVSW", "SCASW", "STOSW", "INSW", "OUTSW",
                                    "PUSHF", "POPF", "IRET", NULL};
    int k;
    for (k = 0; w[k]; ++k)
        if (!strcmp(m, w[k])) return 1;
    return 0;
}

/* a 'Jcc'-style condition in the row's description: "(CF=0 and ZF=0)" */
static void condition_of(Form* f, const char* desc) {
    const char* o = strrchr(desc, '(');
    const char* c = o ? strchr(o, ')') : NULL;
    f->cond[0] = 0;
    /* JRCXZ's and JECXZ's "Jump short if RCX register is 0." */
    if (strstr(desc, "RCX register is 0")) {
        snprintf(f->cond, sizeof f->cond, "RCX = 0");
        return;
    }
    if (strstr(desc, "ECX register is 0")) {
        snprintf(f->cond, sizeof f->cond, "ECX = 0");
        return;
    }
    if (!o || !c || c - o - 1 >= (long)sizeof f->cond) return;
    if (!strstr(o, "F=") && !strstr(o, "F\xE2\x89\xA0") && !strstr(o, "F =")) return;
    memcpy(f->cond, o + 1, (size_t)(c - o - 1));
    f->cond[c - o - 1] = 0;
}

static void lisp_name(Form* f) {
    char* p = f->name;
    char* e = f->name + sizeof f->name - 1;
    const char* q;
    int k;
    for (q = f->mnem; *q && p < e; ++q) *p++ = (char)(*q >= 'A' && *q <= 'Z' ? *q - 'A' + 'a' : *q);
    for (k = 0; k < f->nops; ++k) {
        const char* t = f->op[k].text;
        if (p < e) *p++ = '.';
        if (f->op[k].cls == CL_VEC && f->op[k].role != R_FIXED) {
            /* xmm1 -> xmm, xmm2/m128 -> xmm/m128 (and SDM typos xmm2/mm128, xmm2/ m128) */
            int w = snprintf(p, (size_t)(e - p + 1), f->op[k].mem ? "%s/m%d" : "%s",
                             f->op[k].width == 512 ? "zmm" : f->op[k].width == 256 ? "ymm" : "xmm", f->op[k].mem);
            if (w > 0) p += w < e - p ? w : (int)(e - p);
            continue;
        }
        for (; *t && p < e; ++t) {
            char c = *t;
            if (c == '<' || c == '>') continue;
            *p++ = (char)(c >= 'A' && c <= 'Z' ? c - 'A' + 'a' : c);
        }
    }
    *p = 0;
}

static void add_form(Forms* out, const Form* f) {
    unsigned k, dup = 1;
    Form g = *f;
    for (k = 0; k < out->n; ++k)
        if (!strncmp(out->forms[k].name, f->name, strlen(f->name)) &&
            (!out->forms[k].name[strlen(f->name)] || out->forms[k].name[strlen(f->name)] == '~'))
            ++dup;
    if (dup > 1) {
        size_t l = strlen(g.name);
        if (l + 4 < sizeof g.name) snprintf(g.name + l, sizeof g.name - l, "~%u", dup);
    }
    if (out->n == out->cap) {
        out->cap = out->cap ? out->cap * 2 : 1024;
        out->forms = (Form*)realloc(out->forms, out->cap * sizeof *out->forms);
        if (!out->forms) exit(1);
    }
    out->forms[out->n++] = g;
}

static void forms_of(const Page* p, Forms* out) {
    unsigned r;
    for (r = 0; r < p->nrows; ++r) {
        const PRow* row = &p->rows[r];
        Form f;
        char ins[128];
        char* ops[6];
        int n = 0, k, skipcol = 0, er = 0;
        const PEnc* enc = NULL;
        const char* why = NULL;
        memset(&f, 0, sizeof f);
        f.page = p;
        f.row = row;
        f.cc = -1;
        f.rc = -1;
        /* SHLD's 'MRC Valid | N.E.': pdftotext ran the Op/En and the 64-bit mode's cell together, so the modes are
           one cell to the left (S-13) */
        {
            const char* sp = strchr(row->c[2], ' ');
            if (sp && (!strcmp(sp + 1, "Valid") || !strcmp(sp + 1, "Invalid") || !strcmp(sp + 1, "N.E."))) {
                PRow* w = (PRow*)row;
                free(w->c[4]);
                w->c[4] = w->c[3];
                w->c[3] = sd_dup(sp + 1);
                w->c[2][sp - row->c[2]] = 0;
            }
        }
        /* BSWAP r32's 'Valid*' (a footnote's mark), CMOVG r64's 'V/N.E.' (erratum E-7); in 32-bit mode the
           'Compat/Leg Mode' column (protected mode, Vol. 2A, 3.1.1.1) */
        if (sd_mode == 64 && strcmp(row->c[3], "Valid") && strcmp(row->c[3], "Valid*") && strcmp(row->c[3], "V/N.E."))
            continue;
        if (sd_mode == 32) {
            /* the x87 pages' tables have no Op/En column ('D9 /5 | FLDCW m2byte | Valid | Valid | ...'): the
               modes are one cell to the left */
            const char* m2 = row->c[2];
            int no_open = !strcmp(m2, "Valid") || !strcmp(m2, "Valid*") || !strcmp(m2, "N.E.") || !strcmp(m2, "Invalid") ||
                          !strcmp(m2, "N.S.") || !strcmp(m2, "Inv.");
            const char* compat = no_open ? row->c[3] : row->c[4];
            if (strcmp(compat, "Valid") && strcmp(compat, "Valid*")) continue;
        }
        if (strlen(row->c[1]) >= sizeof ins) {
            skip(out, p, row, "an instruction column too long");
            continue;
        }
        strcpy(ins, row->c[1]);
        /* The extract rows spell the lane count with a lowercase x. */
        if (starts(row->c[0], "EVEX.512.") && starts(ins, "VEXTRACT")) {
            char* x = strchr(ins, 'x');
            if (x && x < ins + strcspn(ins, " ")) *x = 'X';
        }
        if (starts(row->c[0], "EVEX.")) er = evex_column(ins);
        {
            char* sp = strchr(ins, ' ');
            char* q;
            size_t ml = sp ? (size_t)(sp - ins) : strlen(ins);
            if (ml >= sizeof f.mnem) {
                skip(out, p, row, "a mnemonic too long");
                continue;
            }
            memcpy(f.mnem, ins, ml);
            f.mnem[ml] = 0;
            /* L-52: (pdftotext) the x87 no-wait forms' footnote mark run into the mnemonic ('FNSTCW1 m2byte',
               'FNINIT1'): no FN... mnemonic ends in a digit */
            if (!strncmp(f.mnem, "FN", 2) && ml > 2 && f.mnem[ml - 1] == '1') {
                f.mnem[--ml] = 0;
                memmove(ins + ml, ins + ml + 1, strlen(ins + ml + 1) + 1);
                sp = strchr(ins, ' ');
            }
            /* L-67: (pdftotext) MOV's note mark run into the memory offset's width ('MOV AL, moffs83', 'moffs163',
               'moffs643'): the widths are 8, 16, 32 and 64 */
            {
                char* m = strstr(ins, "moffs");
                if (m && (!strncmp(m + 5, "83", 2) || !strncmp(m + 5, "163", 3) || !strncmp(m + 5, "643", 3))) {
                    char* d = m + 5 + (m[5] == '8' ? 1 : 2);
                    memmove(d, d + 1, strlen(d + 1) + 1);
                }
            }
            /* L-84: (pdftotext) a space before a register operand's memory alternative ('VPCMPEQD ymm1, ymm2,
               ymm3 /m256' of PCMPEQB/W/D/Q's and PSADBW's VEX.256 rows): one operand, 'ymm3/m256' */
            {
                char* m;
                while ((m = strstr(ins, " /m")) != NULL && m > ins && m[-1] >= '0' && m[-1] <= '9')
                    memmove(m, m + 1, strlen(m + 1) + 1);
                /* L-85: VPAND's VEX.256 row 'ymm3/.m256', a stray period */
                while ((m = strstr(ins, "/.m")) != NULL) memmove(m + 1, m + 2, strlen(m + 2) + 1);
            }
            /* L-107: LAR's REX.W row prints r32, but its Description specifies a 64-bit destination. */
            if (!strcmp(ins, "LAR r32, r64/m16") && starts(row->c[0], "REX.W")) memcpy(ins + 4, "r64", 3);
            snprintf(f.text, sizeof f.text, "%s", ins);
            q = sp ? sp + 1 : NULL;
            while (q && n < 6) {
                char* comma = strchr(q, ',');
                size_t l;
                if (comma) *comma = 0;
                ops[n] = (char*)ws(q);
                l = strlen(ops[n]);
                while (l && ops[n][l - 1] == ' ') ops[n][--l] = 0;
                if (l) ++n;
                q = comma ? comma + 1 : NULL;
            }
        }
        snprintf(f.open, sizeof f.open, "%s", row->c[2]);
        if (n > 5) {
            skip(out, p, row, "more than five operands");
            continue;
        }
        {
            /* L-86: VFMADD231PS's VEX.256 row 'VEX.256.66.0F38.0 B8 /r', the W field's letter lost: W0, as its
               VEX.128 row and the other VEX.256 rows of the page have it */
            char opc[256];
            char* w;
            snprintf(opc, sizeof opc, "%s", row->c[0]);
            if ((w = strstr(opc, ".0F38.0 ")) != NULL && strlen(opc) + 2 < sizeof opc) {
                memmove(w + 7, w + 6, strlen(w + 6) + 1);
                w[6] = 'W';
            }
            why = parse_opcode(&f, opc);
        }
        /* 32-bit mode has no REX prefix (Vol. 2A, 2.2.1); its VEX forms (AVX) no model of i386 has */
        if (!why && sd_mode == 32 && f.rex_w) why = "REX.W: 64-bit mode only";
        if (!why && sd_mode == 32 && f.vex) why = "VEX (AVX): no i386 model has it";
        /* of EVEX, the scalar forms whose rounding the instruction fixes (EVEX.b = 1, EVEX.RC), the native code of a
           guest's operation in a rounding mode of its own; the forms under MXCSR's are VEX's */
        if (!why && f.evex && f.vex_lig && !er)
            why = "an EVEX scalar form without embedded rounding: only the scalar forms with {er} are read";
        if (!why && f.evex && er < 0) why = "an {er} operand that is not the last";
        if (why) {
            skip(out, p, row, why);
            continue;
        }
        f.nops = n;
        for (k = 0; k < n && !why; ++k)
            if (!operand(&f, ops[k], &f.op[k], &why)) break;
        if (why) {
            skip(out, p, row, why);
            continue;
        }
        snprintf(f.feature, sizeof f.feature, "%s", !strcmp(p->name, "POPCNT") ? "POPCNT" : row->c[5]);
        /* the row's Op/En; of several rows of one name (XCHG's two O rows, one per operand order: an override's),
           the last whose fixed registers are those the form names (enc_fits), else the last */
        {
            const PEnc* last = NULL;
            for (k = 0; k < (int)p->nenc; ++k)
                if (!strcmp(p->enc[k].open, row->c[2])) {
                    last = &p->enc[k];
                    if (enc_fits(&f, last, n)) enc = last;
                }
            if (!enc) enc = last;
        }
        skipcol = enc ? enc_skipcol(enc, n) : 0;
        for (k = 0; k < n; ++k) {
            Opnd* o = &f.op[k];
            if (enc) {
                int role = role_of(enc->op[k + skipcol], &o->read, &o->write);
                if (o->role != R_FIXED && o->role != R_MOFFS && o->cls != CL_PORT) o->role = role;
                /* L-49: a register the column names with no access, first ('I | AL/AX/EAX/RAX | imm8/16/32' of
                   ADD, AND, SUB, ...): the destination, read and written (CMP and TEST only read it, and their
                   Operation doesn't assign it) */
                if (k == 0 && role == R_FIXED && !strchr(enc->op[k + skipcol], '(')) o->read = o->write = 1;
                if (o->cls == CL_IMM || o->cls == CL_REL) {
                    if (o->role != R_IS4) o->role = R_IMM;
                    o->read = 1;
                }
                if (o->role == R_IS4 && o->cls != CL_VEC) o->role = R_IMM;
            } else {
                /* no Op/En row for it (a page whose table the extraction lost): an immediate the immediate, the
                   operand that may be memory ModRM.rm, of the registers with /digit the one r/m, else the first
                   ModRM.reg and the other r/m; the first operand written, every operand read */
                int regs_before = 0, j, other_memory = 0;
                o->read = 1;
                o->write = k == 0;
                for (j = 0; j < k; ++j) regs_before += f.op[j].role == R_REG || f.op[j].role == R_RM;
                for (j = 0; j < n; ++j)
                    if (j != k && f.op[j].mem) other_memory = 1;
                if (o->role == R_FIXED || o->role == R_MOFFS) continue;
                if (o->cls == CL_IMM || o->cls == CL_REL) o->role = R_IMM;
                else if (f.plus_r) o->role = R_OPREG;
                else if (o->mem || (f.modrm >= 0 && f.modrm < 8)) o->role = R_RM;
                else
                    o->role = other_memory || !regs_before ? R_REG : R_RM;
            }
        }
        /* IN and OUT: the port read (IN) or written (OUT), the register the other way; the port's width the
           register's, the size of the access (the opcode's for 8 bits, else the operand size) */
        for (k = 0; k < n; ++k) {
            Opnd* o = &f.op[k];
            if (o->cls != CL_PORT) continue;
            o->read = !strcmp(f.mnem, "IN"), o->write = !o->read;
            o->width = f.op[1 - k].width;
            f.op[1 - k].read = o->write, f.op[1 - k].write = o->read;
        }
        /* roles against the operands */
        for (k = 0; k < n && !why; ++k) {
            Opnd* o = &f.op[k];
            if (o->role == R_FIXED && o->cls != CL_ONE && !(o->cls == CL_GPR || o->cls == CL_VEC || o->cls == CL_PORT))
                why = "an operand of the encoding table it can't place";
            if (o->role == R_RM && f.modrm < 0 && !f.plus_r) f.modrm = 0; /* SETcc's rows (E-16) */
            if ((o->role == R_REG && f.modrm != 8) || (o->role == R_VVVV && !f.vex) ||
                (o->role == R_OPREG && !f.plus_r) || (o->role == R_IMM && !f.imm_bytes))
                why = "an operand whose encoding the opcode column doesn't have";
            if (o->role == R_RM && o->cls == CL_IMM) why = "an operand whose encoding the opcode column doesn't have";
        }
        {
            /* two operands in one field: the encoding table's error, which an override mends */
            int rm = 0, rg = 0, vv = 0;
            for (k = 0; k < n; ++k) rm += f.op[k].role == R_RM, rg += f.op[k].role == R_REG, vv += f.op[k].role == R_VVVV;
            if (rm > 1 || rg > 1 || vv > 1) why = "two operands in one encoding field (the Op/En table's error)";
        }
        if (why) {
            skip(out, p, row, why);
            continue;
        }
        /* the names the pseudocode gives the operands; a destination that is also the first source of three
           operands is DEST, SRC2, SRC3 where the page says so (the FMA pages: 'DEST[63:0]*SRC3[63:0] + SRC2[63:0]') */
        for (k = 0; k < n; ++k) {
            const char* nm;
            int dest_src1 = n == 3 && f.op[0].read && f.op[0].write && strstr(p->operation, "SRC3") &&
                            !strstr(p->operation, "SRC1[");
            if (n == 1) nm = f.op[k].write ? "dest" : "src";
            else if (k == 0) nm = "dest";
            else if (n == 2) nm = "src";
            else if (dest_src1) nm = k == 1 ? "src2" : "src3";
            else
                nm = k == 1 ? "src1" : k == 2 ? "src2" : k == 3 ? "src3" : "src4";
            snprintf(f.op[k].name, sizeof f.op[k].name, "%s", nm);
        }
        /* the operand size: the first general-purpose operand's (MOVZX's destination; SHL r/m64, CL's r/m64) */
        for (k = 0; k < n && !f.opsize; ++k)
            if (f.op[k].cls == CL_GPR) f.opsize = f.op[k].width;
        if (!f.opsize) {
            int vec = 0;
            for (k = 0; k < n; ++k) vec |= f.op[k].cls == CL_VEC;
            if (!vec) f.opsize = word_form(f.mnem) ? 16 : f.rex_w || (f.vex && f.vex_w) ? 64 : 32;
            /* 32-bit mode: a near branch of a rel16 has the 16-bit operand size (the 66H prefix, Vol. 2A, 2.1.1) */
            if (!vec && sd_mode == 32)
                for (k = 0; k < n; ++k)
                    if (f.op[k].cls == CL_REL && f.op[k].width == 16) f.opsize = 16;
            /* PUSH imm16: the operand size is the immediate's */
            if (!vec && !strcmp(f.mnem, "PUSH") && n == 1 && f.op[0].cls == CL_IMM && f.op[0].width == 16) f.opsize = 16;
        }
        for (k = 0; k < n; ++k)
            if (f.op[k].cls == CL_VEC && f.op[k].width > f.vlen) f.vlen = f.op[k].width;
        /* an unsized 'mem' operand of a vector form (LDDQU xmm1, mem) has the form's vector length, not 8 bits */
        if (f.vlen)
            for (k = 0; k < n; ++k)
                if (f.op[k].cls == CL_MEM && (!strcmp(f.op[k].text, "m") || !strcmp(f.op[k].text, "mem")))
                    f.op[k].width = f.op[k].mem = f.vlen;
        /* a string instruction's operand size is its element's: MOVSB 8 ... STOSQ 64 (the operands, at RSI and
           RDI, aren't in the row) */
        if (!n && (!strncmp(f.mnem, "MOVS", 4) || !strncmp(f.mnem, "STOS", 4) || !strncmp(f.mnem, "LODS", 4) ||
                   !strncmp(f.mnem, "SCAS", 4) || !strncmp(f.mnem, "CMPS", 4)) && strlen(f.mnem) == 5) {
            char e = f.mnem[4];
            f.opsize = e == 'B' ? 8 : e == 'W' ? 16 : e == 'D' ? 32 : e == 'Q' ? 64 : f.opsize;
            f.p66 = e == 'W';
        }
        /* in 64-bit mode near branches and the instructions that reference RSP implicitly have a 64-bit operand size
           by default (Vol. 1, 3.6.1, "Operand Size and Address Size in 64-Bit Mode"): their 32-bit rows are 64 */
        if (sd_mode == 64 && f.opsize == 32 && !f.vlen &&
            (!strcmp(f.mnem, "CALL") || !strcmp(f.mnem, "JMP") || !strcmp(f.mnem, "RET") || !strcmp(f.mnem, "PUSH") ||
             !strcmp(f.mnem, "POP") || !strcmp(f.mnem, "LEAVE") || !strcmp(f.mnem, "ENTER") ||
             !strcmp(f.mnem, "PUSHFQ") || !strcmp(f.mnem, "POPFQ") ||
             (f.mnem[0] == 'J' && strstr(p->name, "Jcc"))))
            f.opsize = 64;
        /* immediates narrower than the operand size are sign extended to it (Vol. 2A, 2.2.1.5) */
        for (k = 0; k < n; ++k)
            if (f.op[k].cls == CL_IMM && f.vlen == 0 && f.opsize > f.op[k].width && f.op[k].role == R_IMM)
                f.op[k].sext = f.opsize;
        /* the x87's escape opcodes (D8-DF) fix their operands' sizes in the opcode: FNSTSW AX (DF E0) has no
           operand-size prefix (its row has none, as the x87's memory forms have none); its operand size is the
           mode's default */
        if (!f.vex && f.map == 0 && f.opc >= 0xD8 && f.opc <= 0xDF && f.opsize == 16) f.opsize = 32;
        /* MOV Sreg, r/m16 (8E /r, L-106): it reads 16 bits at any operand size, and the row is the encoding with no
           66H (as sysforms.lisp's form of the name has it); its 'r/m16' names what it reads, not the size */
        if (!f.vex && f.map == 0 && f.opc == 0x8E && !f.rex_w && f.opsize == 16) f.opsize = 32;
        /* a 16-bit operand size is the operand-size prefix's, which the opcode column leaves out (Vol. 2A, 2.1.1) */
        if (f.opsize == 16 && !f.vex && !f.vlen) f.p66 = 1;
        if (strstr(p->name, "cc") || (f.mnem[0] == 'J' && strcmp(f.mnem, "JMP") && strstr(p->name, "Jcc"))) {
            f.cc = f.opc & 15;
            condition_of(&f, row->c[6]);
        }
        lisp_name(&f);
        /* The string mask result is implicitly XMM0 (Vol. 2B, 4.1). Let ordinary vector
           writeback preserve its upper lanes for legacy encodings and clear them for VEX. */
        if (n == 3 && (!strcmp(p->name, "PCMPESTRM") || !strcmp(p->name, "PCMPISTRM")))
            f.op[f.nops++] = (Opnd){.name = "res", .role = R_FIXED, .cls = CL_VEC, .width = 128, .write = 1};
        if (!f.evex || !er) {
            add_form(out, &f);
            continue;
        }
        /* an {er} row: a form per rounding EVEX.RC names, each its own instruction (Vol. 2A, 2.7.8, Table 2-38:
           '00b: SAE + RNE ... 11b: SAE + RZ'), the mode written as an assembler writes it */
        for (k = 0; k < 4; ++k) {
            static const char* const rcs[4] = {"rn-sae", "rd-sae", "ru-sae", "rz-sae"};
            Form g = f;
            size_t l;
            g.rc = k;
            l = strlen(g.name);
            snprintf(g.name + l, sizeof g.name - l, ".%s", rcs[k]);
            l = strlen(g.text);
            snprintf(g.text + l, sizeof g.text - l, "{%s}", rcs[k]);
            l = strlen(g.opcode);
            snprintf(g.opcode + l, sizeof g.opcode - l, " {%s}", rcs[k]);
            add_form(out, &g);
        }
    }
}

/* pdftotext runs two rows of a table into one where their cells share a line: 'VEX.LIG.F2.0F.W0 2A /r | VCVTSI2SD
   xmm1, xmm2, r/m32 VEX.LIG.F2.0F.W1 2A /r VCVTSI2SD xmm1, xmm2, r/m64 | ...' (and MOVD's, whose first opcode loses
   its 'r'): the second row's opcode and instruction are in the first's instruction cell. Each is made a row of its
   own, the other cells copied (L-30). */
static void split_runs(Page* p) {
    unsigned r, k;
    for (r = 0; r < p->nrows; ++r) {
        PRow* row = &p->rows[r];
        /* VCVTSD2SI's footnote mark '1', which pdftotext puts after one row's opcode and before the next row's
           instruction ('VEX.LIG.F2.0F.W0 2D /r 1', '1 VCVTSD2SI r64, xmm1/m64'): dropped */
        {
            size_t l = strlen(row->c[0]);
            if (l > 5 && !strcmp(row->c[0] + l - 5, " /r 1")) row->c[0][l - 2] = 0;
            {
                char* q = row->c[1];
                char* junk = strstr(row->c[1], ", -bit mode.");
                while (*q == ' ') ++q;
                if (!strncmp(q, "1 V", 3)) memmove(row->c[1], q + 2, strlen(q + 2) + 1);
                /* Jcc's 'JNS rel32, -bit mode.': a piece of the description's '... Not supported in 64-bit
                   mode.' run into the instruction cell */
                if (junk) *junk = 0;
            }
        }
    }
    for (r = 0; r < p->nrows; ++r) {
        PRow* row = &p->rows[r];
        char* at = strstr(row->c[1], " VEX.");
        char* ev = strstr(row->c[1], " EVEX.");
        char* sp;
        PRow two;
        if (ev && (!at || ev < at)) at = ev;
        if (!at) continue;
        sp = strstr(at + 1, " /r ");
        if (!sp) continue;
        p->rows = (PRow*)realloc(p->rows, (p->nrows + 1) * sizeof *p->rows);
        if (!p->rows) exit(1);
        row = &p->rows[r];
        memmove(&p->rows[r + 2], &p->rows[r + 1], (p->nrows - r - 1) * sizeof *p->rows);
        ++p->nrows;
        for (k = 0; k < 7; ++k) two.c[k] = sd_dup(row->c[k]);
        free(two.c[0]);
        two.c[0] = sd_dupn(at + 1, (size_t)(sp + 3 - (at + 1)));
        free(two.c[1]);
        two.c[1] = sd_dup(sp + 4);
        *at = 0;
        {
            size_t l = strlen(row->c[0]);
            if (l >= 2 && !strcmp(row->c[0] + l - 2, " /")) {
                char* m = (char*)malloc(l + 2);
                if (!m) exit(1);
                memcpy(m, row->c[0], l);
                m[l] = 'r', m[l + 1] = 0;
                free(row->c[0]);
                row->c[0] = m;
            }
        }
        p->rows[r + 1] = two;
    }
    for (r = 0; r < p->nrows; ++r) {
        char* q = p->rows[r].c[1];
        while (*q == ' ') ++q;
        if (!strncmp(q, "1 V", 3)) memmove(p->rows[r].c[1], q + 2, strlen(q + 2) + 1);
    }
}

void sd_forms(const Pages* pages, Forms* out) {
    unsigned i, k, j;
    memset(out, 0, sizeof *out);
    for (i = 0; i < pages->npages; ++i) split_runs((Page*)&pages->pages[i]);
    for (i = 0; i < pages->npages; ++i) forms_of(&pages->pages[i], out);
    /* a cc form whose row's description lost its condition takes it from a row of the same page and condition */
    for (k = 0; k < out->n; ++k) {
        Form* f = &out->forms[k];
        if (f->cc < 0 || f->cond[0]) continue;
        for (j = 0; j < out->n; ++j)
            if (out->forms[j].page == f->page && out->forms[j].cc == f->cc &&
                !strcmp(out->forms[j].mnem, f->mnem) && out->forms[j].cond[0]) {
                memcpy(f->cond, out->forms[j].cond, sizeof f->cond);
                break;
            }
        /* none of its mnemonic's rows kept it (JNBE's descriptions run onto a second line, lost): a row of the same
           page and condition code under another mnemonic (JA's, the same test) */
        for (j = 0; j < out->n && !f->cond[0]; ++j)
            if (out->forms[j].page == f->page && out->forms[j].cc == f->cc && out->forms[j].cond[0])
                memcpy(f->cond, out->forms[j].cond, sizeof f->cond);
    }
}
