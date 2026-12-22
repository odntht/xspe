#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""ref.py - a second reading of the GCN ALU opcodes, for tests/isa/gcn/vectors.lisp.

It shares no code with the kit: no body, no primitive. The author is the bodies' (AO56), reading the same guides, so
it holds slips of writing, not a misreading of the guide: for those, bodies.lisp has the guide's worked examples.
The guides: [AMDCI] chapter 12 (the opcodes one by one), 5.4-5.7, 6.2-6.4, and
where that guide has only a sentence, the same opcode in [RDNA1ISA] chapter 12 (div_scale, div_fixup,
div_fmas, trig_preop, the SADs, the signed zeros of min and max). Arithmetic is exact (integers and
Fractions), rounded once.
"""
from fractions import Fraction as Q
import math

RNE, RUP, RDN, RTZ = 0, 1, 2, 3          # MODE.FP_ROUND's codes ([AMDCI] table 3.3)
M32, M64 = (1 << 32) - 1, (1 << 64) - 1


class Fmt:
    def __init__(s, w, e, f): s.w, s.e, s.f = w, e, f; s.bias = (1 << (e - 1)) - 1; s.emax = (1 << e) - 1
F32, F64, F16 = Fmt(32, 8, 23), Fmt(64, 11, 52), Fmt(16, 5, 10)


def sgn(F, x): return x >> (F.w - 1)
def exp_(F, x): return (x >> F.f) & F.emax
def man(F, x): return x & ((1 << F.f) - 1)
def isnan(F, x): return exp_(F, x) == F.emax and man(F, x) != 0
def issnan(F, x): return isnan(F, x) and not (x >> (F.f - 1)) & 1
def isinf(F, x): return exp_(F, x) == F.emax and man(F, x) == 0
def iszero(F, x): return exp_(F, x) == 0 and man(F, x) == 0
def isden(F, x): return exp_(F, x) == 0 and man(F, x) != 0
def inf(F, s): return (s << (F.w - 1)) | (F.emax << F.f)
def zero(F, s): return s << (F.w - 1)
def maxf(F, s): return inf(F, s) - 1
def nan(F): return (F.emax << F.f) | (1 << (F.f - 1))
def neg(F, x): return x ^ (1 << (F.w - 1))
def fabs(F, x): return x & ((1 << (F.w - 1)) - 1)


def val(F, x):
    e = exp_(F, x); m = man(F, x)
    v = Q(m) * Q(2) ** (1 - F.bias - F.f) if e == 0 else Q(m | (1 << F.f)) * Q(2) ** (e - F.bias - F.f)
    return -v if sgn(F, x) else v


def rint(q, rm):
    """the integer a Fraction rounds to"""
    n = math.floor(q); r = q - n
    if r == 0: return n
    if rm == RNE: return n + (1 if r > Q(1, 2) or (r == Q(1, 2) and n & 1) else 0)
    if rm == RUP: return n + 1
    if rm == RDN: return n
    return n + 1 if q < 0 else n


def rnd(F, q, rm=RNE, s0=0):
    """a Fraction rounded to F; an exact zero has the sign S0"""
    if q == 0: return zero(F, s0)
    s = 1 if q < 0 else 0; a = abs(q)
    e = a.numerator.bit_length() - a.denominator.bit_length()
    if a < Q(2) ** e: e -= 1
    e = max(e, 1 - F.bias)
    n = abs(rint(q / Q(2) ** (e - F.f), rm))
    if n >> (F.f + 1): n >>= 1; e += 1
    if n >> F.f == 0: return (s << (F.w - 1)) | n            # subnormal or zero
    if e + F.bias >= F.emax:
        away = rm == RNE or (rm == RUP and not s) or (rm == RDN and s)
        return inf(F, s) if away else maxf(F, s)
    return (s << (F.w - 1)) | ((e + F.bias) << F.f) | (n - (1 << F.f))


def fadd(F, a, b, rm=RNE):
    if isnan(F, a) or isnan(F, b): return nan(F)
    if isinf(F, a): return nan(F) if isinf(F, b) and sgn(F, a) != sgn(F, b) else a
    if isinf(F, b): return b
    same = iszero(F, a) and iszero(F, b) and sgn(F, a) == sgn(F, b)
    return rnd(F, val(F, a) + val(F, b), rm, sgn(F, a) if same else int(rm == RDN))
def fsub(F, a, b, rm=RNE): return nan(F) if isnan(F, b) else fadd(F, a, neg(F, b), rm)
def fmul(F, a, b, rm=RNE):
    if isnan(F, a) or isnan(F, b): return nan(F)
    s = sgn(F, a) ^ sgn(F, b)
    if isinf(F, a) or isinf(F, b): return nan(F) if iszero(F, a) or iszero(F, b) else inf(F, s)
    return rnd(F, val(F, a) * val(F, b), rm, s)
def fma(F, a, b, c, rm=RNE, scale=0):
    if isnan(F, a) or isnan(F, b) or isnan(F, c): return nan(F)
    s = sgn(F, a) ^ sgn(F, b)
    if isinf(F, a) or isinf(F, b):
        if iszero(F, a) or iszero(F, b): return nan(F)
        return nan(F) if isinf(F, c) and sgn(F, c) != s else inf(F, s)
    if isinf(F, c): return c
    p = val(F, a) * val(F, b)
    same = p == 0 and iszero(F, c) and s == sgn(F, c)
    return rnd(F, (p + val(F, c)) * Q(2) ** scale, rm, s if same else int(rm == RDN))
def fdiv(F, a, b, rm=RNE):
    if isnan(F, a) or isnan(F, b): return nan(F)
    s = sgn(F, a) ^ sgn(F, b)
    if isinf(F, a): return nan(F) if isinf(F, b) else inf(F, s)
    if isinf(F, b): return zero(F, s)
    if iszero(F, b): return nan(F) if iszero(F, a) else inf(F, s)
    return rnd(F, val(F, a) / val(F, b), rm, s)
def fsqrt(F, a, rm=RNE):
    if isnan(F, a) or (sgn(F, a) and not iszero(F, a)): return nan(F)
    if isinf(F, a) or iszero(F, a): return a
    k = 1200 if F.w > 32 else 200                          # floor(sqrt(v) 2^k), a half unit more when not exact
    n = val(F, a) * Q(4) ** k; r = math.isqrt(n.numerator // n.denominator)
    return rnd(F, (Q(r) if Q(r) ** 2 == n else Q(2 * r + 1, 2)) / Q(2) ** k, rm)
def order(F, a): m = fabs(F, a); return -m if sgn(F, a) else m
def lt(F, a, b): return int(not isnan(F, a) and not isnan(F, b) and order(F, a) < order(F, b))
def eq(F, a, b): return int(not isnan(F, a) and not isnan(F, b) and order(F, a) == order(F, b))
def roundint(F, a, rm):
    if isnan(F, a): return nan(F)
    if isinf(F, a) or iszero(F, a): return a
    return rnd(F, Q(rint(val(F, a), rm)), RNE, sgn(F, a))
def toint(F, a, lo, hi, rm=RTZ):
    if isnan(F, a): return 0
    if isinf(F, a): return lo if sgn(F, a) else hi
    return max(lo, min(hi, rint(val(F, a), rm)))
def cvt(T, F, a, rm=RNE):
    if isnan(F, a): return nan(T)
    if isinf(F, a): return inf(T, sgn(F, a))
    return rnd(T, val(F, a), rm, sgn(F, a))
def ldexp(F, a, n, rm=RNE):
    if isnan(F, a): return nan(F)
    if isinf(F, a) or iszero(F, a): return a
    return rnd(F, val(F, a) * Q(2) ** max(-5000, min(5000, n)), rm)
def pick(F, a, b, low):
    """[RDNA1ISA] 12.7 V_MIN_F32, V_MAX_F32 in IEEE mode: a NaN gives the other operand, a signalling one a
    NaN; -0 is below +0"""
    if issnan(F, a) or issnan(F, b): return nan(F)
    if isnan(F, a): return nan(F) if isnan(F, b) else b
    if isnan(F, b): return a
    k = lambda x: (order(F, x), -sgn(F, x))
    return min(a, b, key=k) if low else max(a, b, key=k)
def fmin(F, a, b): return pick(F, a, b, 1)
def fmax(F, a, b): return pick(F, a, b, 0)


def sx(x, n): x &= (1 << n) - 1; return x - (1 << n) if x >> (n - 1) else x
def s32(x): return sx(x, 32)
def s64(x): return sx(x, 64)
def fl(x, F=F32): return rnd(F, Q(x))


class In:
    """an opcode's inputs: s0 s1 s2, d (the old destination), scc, vcc (this lane's bit), exec, k, lane, rm"""
    def __init__(s, s0=0, s1=0, s2=0, d=0, scc=0, vcc=0, exec=0, k=0, lane=0, rm=RNE):
        s.s0, s.s1, s.s2, s.d, s.scc, s.vcc, s.exec, s.k, s.lane, s.rm = s0, s1, s2, d, scc, vcc, exec, k, lane, rm


# name -> (fn, kinds of s0 s1 s2, what else it reads); fn(In) -> {'d': .., 'scc': .., 'vcc': .., 'exec': ..}
# kinds: i u32, l u64, q u128, a f32, e f64, h f16, k SIMM16, f a scalar field (offset, width), c a class mask, t 0-31
OPS = {}
def op(names, kinds, takes=''):
    def dec(f):
        for n in names.split(): OPS[n] = ((lambda i, f=f, n=n: f(i, n)), kinds.split(), takes.split())
        return f
    return dec
def nz(v): return {'d': v, 'scc': int(v != 0)}
def D(names, kinds, f, takes=''): op(names, kinds, takes)(lambda i, n: {'d': f(i)})
def Z(names, kinds, f, takes=''): op(names, kinds, takes)(lambda i, n: nz(f(i)))
def C(names, kinds, f, takes=''): op(names, kinds, takes)(lambda i, n: {'scc': int(f(i))})


# ---- SOP2 ([AMDCI] 12.1)
def over(t): return {'d': t & M32, 'scc': int(t != s32(t))}
op('s_add_u32', 'i i')(lambda i, n: {'d': i.s0 + i.s1 & M32, 'scc': i.s0 + i.s1 >> 32})
op('s_addc_u32', 'i i', 'scc')(lambda i, n: {'d': i.s0 + i.s1 + i.scc & M32, 'scc': i.s0 + i.s1 + i.scc >> 32})
op('s_sub_u32', 'i i')(lambda i, n: {'d': i.s0 - i.s1 & M32, 'scc': int(i.s0 < i.s1)})
op('s_subb_u32', 'i i', 'scc')(lambda i, n: {'d': i.s0 - i.s1 - i.scc & M32, 'scc': int(i.s0 < i.s1 + i.scc)})
op('s_add_i32', 'i i')(lambda i, n: over(s32(i.s0) + s32(i.s1))); op('s_sub_i32', 'i i')(lambda i, n: over(s32(i.s0) - s32(i.s1)))
for t, g in (('i32', s32), ('u32', int)):
    op('s_min_' + t, 'i i')(lambda i, n, g=g: {'d': i.s0 if g(i.s0) < g(i.s1) else i.s1, 'scc': int(g(i.s0) < g(i.s1))})
    op('s_max_' + t, 'i i')(lambda i, n, g=g: {'d': i.s0 if g(i.s0) > g(i.s1) else i.s1, 'scc': int(g(i.s0) > g(i.s1))})
D('s_cselect_b32', 'i i', lambda i: i.s0 if i.scc else i.s1, 'scc'); D('s_cselect_b64', 'l l', lambda i: i.s0 if i.scc else i.s1, 'scc')
LOG = {'and': lambda a, b, m: a & b, 'or': lambda a, b, m: a | b, 'xor': lambda a, b, m: a ^ b,
       'andn2': lambda a, b, m: a & (b ^ m), 'orn2': lambda a, b, m: a | (b ^ m), 'nand': lambda a, b, m: (a & b) ^ m,
       'nor': lambda a, b, m: (a | b) ^ m, 'xnor': lambda a, b, m: a ^ b ^ m}
for l, f in LOG.items():
    Z('s_%s_b32' % l, 'i i', lambda i, f=f: f(i.s0, i.s1, M32)); Z('s_%s_b64' % l, 'l l', lambda i, f=f: f(i.s0, i.s1, M64))
    op('s_%s_saveexec_b64' % l, 'l', 'exec')(lambda i, n, f=f: {'d': i.exec, 'exec': f(i.s0, i.exec, M64), 'scc': int(f(i.s0, i.exec, M64) != 0)})
Z('s_lshl_b32', 'i i', lambda i: i.s0 << (i.s1 & 31) & M32); Z('s_lshl_b64', 'l i', lambda i: i.s0 << (i.s1 & 63) & M64)
Z('s_lshr_b32', 'i i', lambda i: i.s0 >> (i.s1 & 31)); Z('s_lshr_b64', 'l i', lambda i: i.s0 >> (i.s1 & 63))
Z('s_ashr_i32', 'i i', lambda i: s32(i.s0) >> (i.s1 & 31) & M32); Z('s_ashr_i64', 'l i', lambda i: s64(i.s0) >> (i.s1 & 63) & M64)
D('s_bfm_b32 v_bfm_b32', 'i i', lambda i: ((1 << (i.s0 & 31)) - 1) << (i.s1 & 31) & M32); D('s_bfm_b64', 'i i', lambda i: ((1 << (i.s0 & 63)) - 1) << (i.s1 & 63) & M64)
D('s_mul_i32 v_mul_lo_u32 v_mul_lo_i32', 'i i', lambda i: i.s0 * i.s1 & M32)
def bfe(x, o, w, bits, signed):
    """the W bits of the BITS-bit X from bit O (12.1 S_BFE, 12.10 V_BFE): past the top, the sign or 0; no bits, 0"""
    if w == 0: return 0
    v = (sx(x, bits) if signed else x) >> o
    if w < bits: v = sx(v, w) if signed else v & ((1 << w) - 1)
    return v & ((1 << bits) - 1)
for b, m, k in ((32, 31, 'i'), (64, 63, 'l')):
    for t in 'ui': Z('s_bfe_%s%d' % (t, b), k + ' f', lambda i, b=b, m=m, t=t: bfe(i.s0, i.s1 & m, i.s1 >> 16 & 127, b, t == 'i'))
Z('s_absdiff_i32', 'i i', lambda i: abs(s32(s32(i.s0) - s32(i.s1))) & M32)
# ---- SOPK (12.2): s1 is SIMM16, d the register; SOPC (12.4)
D('s_movk_i32', '- k', lambda i: sx(i.s1, 16) & M32); D('s_cmovk_i32', '- k', lambda i: sx(i.s1, 16) & M32 if i.scc else i.d, 'scc d')
CMP = {'eq': lambda a, b: a == b, 'lg': lambda a, b: a != b, 'gt': lambda a, b: a > b, 'ge': lambda a, b: a >= b,
       'lt': lambda a, b: a < b, 'le': lambda a, b: a <= b, 'f': lambda a, b: False, 'tru': lambda a, b: True}
for c in 'eq lg gt ge lt le'.split():
    f = CMP[c]
    C('s_cmpk_%s_i32' % c, '- k', lambda i, f=f: f(s32(i.d), sx(i.s1, 16)), 'd'); C('s_cmpk_%s_u32' % c, '- k', lambda i, f=f: f(i.d, i.s1 & 65535), 'd')
    C('s_cmp_%s_i32' % c, 'i i', lambda i, f=f: f(s32(i.s0), s32(i.s1))); C('s_cmp_%s_u32' % c, 'i i', lambda i, f=f: f(i.s0, i.s1))
op('s_addk_i32', '- k', 'd')(lambda i, n: over(s32(i.d) + sx(i.s1, 16))); D('s_mulk_i32', '- k', lambda i: i.d * sx(i.s1, 16) & M32, 'd')
C('s_bitcmp0_b32', 'i i', lambda i: not i.s0 >> (i.s1 & 31) & 1); C('s_bitcmp1_b32', 'i i', lambda i: i.s0 >> (i.s1 & 31) & 1)
C('s_bitcmp0_b64', 'l i', lambda i: not i.s0 >> (i.s1 & 63) & 1); C('s_bitcmp1_b64', 'l i', lambda i: i.s0 >> (i.s1 & 63) & 1)
# ---- SOP1 (12.3)
D('s_mov_b32 v_mov_b32', 'i', lambda i: i.s0); D('s_mov_b64', 'l', lambda i: i.s0)
D('s_cmov_b32', 'i', lambda i: i.s0 if i.scc else i.d, 'scc d'); D('s_cmov_b64', 'l', lambda i: i.s0 if i.scc else i.d, 'scc dl')
Z('s_not_b32', 'i', lambda i: i.s0 ^ M32); Z('s_not_b64', 'l', lambda i: i.s0 ^ M64)
def bits(x): return bin(x).count('1')
def rev(x, w): return int(format(x, '0%db' % w)[::-1], 2)
def ff(x, w, b): return next((k for k in range(w) if x >> k & 1 == b), M32)
def fh(x, w): return next((k for k in range(w) if x >> (w - 1 - k) & 1), M32)
def fsh(x, w):
    """table 5.5's loop: how many bits from the top are the sign bit; -1 for 0 and for -1"""
    if x in (0, (1 << w) - 1): return M32
    d = 0
    while x >> (w - 1 - d) & 1 == x >> (w - 1): d += 1
    return d
for w, k in ((32, 'i'), (64, 'l')):
    Z('s_wqm_b%d' % w, k, lambda i, w=w: sum(15 << b for b in range(0, w, 4) if i.s0 >> b & 15)); Z('s_quadmask_b%d' % w, k, lambda i, w=w: sum(1 << b // 4 for b in range(0, w, 4) if i.s0 >> b & 15))
    D('s_brev_b%d' % w, k, lambda i, w=w: rev(i.s0, w)); Z('s_bcnt0_i32_b%d' % w, k, lambda i, w=w: w - bits(i.s0)); Z('s_bcnt1_i32_b%d' % w, k, lambda i: bits(i.s0))
    D('s_ff0_i32_b%d' % w, k, lambda i, w=w: ff(i.s0, w, 0)); D('s_ff1_i32_b%d' % w, k, lambda i, w=w: ff(i.s0, w, 1)); D('s_flbit_i32_b%d' % w, k, lambda i, w=w: fh(i.s0, w))
    D('s_bitset0_b%d' % w, 'i', lambda i, w=w: i.d & ~(1 << (i.s0 & w - 1)), 'd' if w == 32 else 'dl'); D('s_bitset1_b%d' % w, 'i', lambda i, w=w: i.d | 1 << (i.s0 & w - 1), 'd' if w == 32 else 'dl')
D('s_flbit_i32 v_ffbh_i32', 'i', lambda i: fsh(i.s0, 32)); D('s_flbit_i32_i64', 'l', lambda i: fsh(i.s0, 64))
D('v_bfrev_b32', 'i', lambda i: rev(i.s0, 32)); D('v_ffbh_u32', 'i', lambda i: fh(i.s0, 32)); D('v_ffbl_b32', 'i', lambda i: ff(i.s0, 32, 1)); D('v_not_b32', 'i', lambda i: i.s0 ^ M32)
D('s_sext_i32_i8', 'i', lambda i: sx(i.s0, 8) & M32); D('s_sext_i32_i16', 'i', lambda i: sx(i.s0, 16) & M32); Z('s_abs_i32', 'i', lambda i: abs(s32(i.s0)) & M32)
# ---- VOP2 (12.7)
D('v_cndmask_b32', 'i i', lambda i: i.s1 if i.vcc else i.s0, 'vcc')
D('v_add_f32', 'a a', lambda i: fadd(F32, i.s0, i.s1, i.rm)); D('v_sub_f32', 'a a', lambda i: fsub(F32, i.s0, i.s1, i.rm)); D('v_subrev_f32', 'a a', lambda i: fsub(F32, i.s1, i.s0, i.rm))
D('v_mul_f32', 'a a', lambda i: fmul(F32, i.s0, i.s1, i.rm))
def mul0(a, b, rm): return 0 if iszero(F32, a) or iszero(F32, b) else fmul(F32, a, b, rm)       # the DX9 rule, 0 * x = 0
def mad(a, b, c, rm): return fadd(F32, fmul(F32, a, b, rm), c, rm)                                # "same result as ADD after MUL"
D('v_mul_legacy_f32', 'a a', lambda i: mul0(i.s0, i.s1, i.rm)); D('v_mac_legacy_f32', 'a a', lambda i: fadd(F32, mul0(i.s0, i.s1, i.rm), i.d, i.rm), 'da')
D('v_mad_legacy_f32', 'a a a', lambda i: fadd(F32, mul0(i.s0, i.s1, i.rm), i.s2, i.rm)); D('v_mac_f32', 'a a', lambda i: mad(i.s0, i.s1, i.d, i.rm), 'da')
D('v_mad_f32', 'a a a', lambda i: mad(i.s0, i.s1, i.s2, i.rm)); D('v_madmk_f32', 'a a', lambda i: mad(i.s0, i.k, i.s1, i.rm), 'k'); D('v_madak_f32', 'a a', lambda i: mad(i.s0, i.s1, i.k, i.rm), 'k')
def i24(i): return sx(i.s0, 24) * sx(i.s1, 24)
def u24(i): return (i.s0 & 0xFFFFFF) * (i.s1 & 0xFFFFFF)
D('v_mul_i32_i24', 'i i', lambda i: i24(i) & M32); D('v_mul_hi_i32_i24', 'i i', lambda i: i24(i) >> 32 & M32); D('v_mul_u32_u24', 'i i', lambda i: u24(i) & M32); D('v_mul_hi_u32_u24', 'i i', lambda i: u24(i) >> 32)
D('v_mad_i32_i24', 'i i i', lambda i: i24(i) + i.s2 & M32); D('v_mad_u32_u24', 'i i i', lambda i: u24(i) + i.s2 & M32)
D('v_min_legacy_f32', 'a a', lambda i: i.s0 if lt(F32, i.s0, i.s1) else i.s1); D('v_max_legacy_f32', 'a a', lambda i: i.s0 if lt(F32, i.s1, i.s0) or eq(F32, i.s0, i.s1) else i.s1)
D('v_min_f32', 'a a', lambda i: fmin(F32, i.s0, i.s1)); D('v_max_f32', 'a a', lambda i: fmax(F32, i.s0, i.s1)); D('v_min_f64', 'e e', lambda i: fmin(F64, i.s0, i.s1)); D('v_max_f64', 'e e', lambda i: fmax(F64, i.s0, i.s1))
for t, g in (('i32', s32), ('u32', int)):
    D('v_min_' + t, 'i i', lambda i, g=g: min(i.s0, i.s1, key=g)); D('v_max_' + t, 'i i', lambda i, g=g: max(i.s0, i.s1, key=g))
    D('v_min3_' + t, 'i i i', lambda i, g=g: min(i.s0, i.s1, i.s2, key=g)); D('v_max3_' + t, 'i i i', lambda i, g=g: max(i.s0, i.s1, i.s2, key=g)); D('v_med3_' + t, 'i i i', lambda i, g=g: sorted((i.s0, i.s1, i.s2), key=g)[1])
D('v_lshr_b32', 'i i', lambda i: i.s0 >> (i.s1 & 31)); D('v_lshrrev_b32', 'i i', lambda i: i.s1 >> (i.s0 & 31)); D('v_ashr_i32', 'i i', lambda i: s32(i.s0) >> (i.s1 & 31) & M32); D('v_ashrrev_i32', 'i i', lambda i: s32(i.s1) >> (i.s0 & 31) & M32)
D('v_lshl_b32', 'i i', lambda i: i.s0 << (i.s1 & 31) & M32); D('v_lshlrev_b32', 'i i', lambda i: i.s1 << (i.s0 & 31) & M32); D('v_and_b32', 'i i', lambda i: i.s0 & i.s1); D('v_or_b32', 'i i', lambda i: i.s0 | i.s1); D('v_xor_b32', 'i i', lambda i: i.s0 ^ i.s1)
D('v_bcnt_u32_b32', 'i i', lambda i: bits(i.s0) + i.s1 & M32)
D('v_mbcnt_lo_u32_b32', 'i i', lambda i: bits(i.s0 & (1 << i.lane) - 1 & M32) + i.s1 & M32, 'lane'); D('v_mbcnt_hi_u32_b32', 'i i', lambda i: bits(i.s0 & (1 << i.lane) - 1 >> 32) + i.s1 & M32, 'lane')
def carry(t): return {'d': t & M32, 'vcc': int(t < 0 or t > M32)}
op('v_add_i32', 'i i')(lambda i, n: carry(i.s0 + i.s1)); op('v_addc_u32', 'i i', 'vcc')(lambda i, n: carry(i.s0 + i.s1 + i.vcc)); op('v_sub_i32', 'i i')(lambda i, n: carry(i.s0 - i.s1))
op('v_subb_u32', 'i i', 'vcc')(lambda i, n: carry(i.s0 - i.s1 - i.vcc)); op('v_subrev_i32', 'i i')(lambda i, n: carry(i.s1 - i.s0)); op('v_subbrev_u32', 'i i', 'vcc')(lambda i, n: carry(i.s1 - i.s0 - i.vcc))
D('v_ldexp_f32', 'a i', lambda i: ldexp(F32, i.s0, s32(i.s1), i.rm)); D('v_ldexp_f64', 'e i', lambda i: ldexp(F64, i.s0, s32(i.s1), i.rm))
def putbyte(w, k, b): return w & ~(255 << 8 * k) & M32 | b << 8 * k
D('v_cvt_pkaccum_u8_f32', 'a i', lambda i: putbyte(i.d, i.s1 & 3, toint(F32, i.s0, 0, 255)), 'd'); D('v_cvt_pk_u8_f32', 'a i i', lambda i: putbyte(i.s2, i.s1 & 3, toint(F32, i.s0, 0, 255)))
def norm(a, m, lo): return (0 if isnan(F32, a) else (lo if sgn(F32, a) else m) if isinf(F32, a) else max(lo, min(m, rint(val(F32, a) * m, RNE)))) & 65535
D('v_cvt_pknorm_i16_f32', 'a a', lambda i: norm(i.s1, 32767, -32767) << 16 | norm(i.s0, 32767, -32767)); D('v_cvt_pknorm_u16_f32', 'a a', lambda i: norm(i.s1, 65535, 0) << 16 | norm(i.s0, 65535, 0))
D('v_cvt_pkrtz_f16_f32', 'a a', lambda i: cvt(F16, F32, i.s1, RTZ) << 16 | cvt(F16, F32, i.s0, RTZ)); D('v_cvt_pk_u16_u32', 'i i', lambda i: min(i.s1, 65535) << 16 | min(i.s0, 65535))
def sat16(x): return max(-32768, min(32767, s32(x))) & 65535
D('v_cvt_pk_i16_i32', 'i i', lambda i: sat16(i.s1) << 16 | sat16(i.s0))
# ---- VOP1 (12.8)
for F, t, k in ((F32, 'f32', 'a'), (F64, 'f64', 'e')):
    D('v_cvt_i32_' + t, k, lambda i, F=F: toint(F, i.s0, -2**31, 2**31 - 1) & M32); D('v_cvt_u32_' + t, k, lambda i, F=F: toint(F, i.s0, 0, M32))
    D('v_cvt_%s_i32' % t, 'i', lambda i, F=F: rnd(F, Q(s32(i.s0)), i.rm)); D('v_cvt_%s_u32' % t, 'i', lambda i, F=F: rnd(F, Q(i.s0), i.rm))
    for nm, rm in (('trunc', RTZ), ('ceil', RUP), ('rndne', RNE), ('floor', RDN)): D('v_%s_%s' % (nm, t), k, lambda i, F=F, rm=rm: roundint(F, i.s0, rm))
    def lim(F, r): return maxf(F, sgn(F, r)) if isinf(F, r) else r
    one = fl(1, F); rcp = lambda i, F=F, one=one: fdiv(F, one, i.s0, i.rm); rsq = lambda i, F=F, one=one: fdiv(F, one, fsqrt(F, i.s0, i.rm), i.rm)
    # below 1, where the difference would round to it: LLVM's word for all but the first generation
    D('v_fract_' + t, k, lambda i, F=F, one=one: (lambda r: r - (F is F32 and r == one))(fsub(F, i.s0, roundint(F, i.s0, RDN), i.rm))); D('v_rcp_' + t, k, rcp); D('v_rsq_' + t, k, rsq); D('v_sqrt_' + t, k, lambda i, F=F: fsqrt(F, i.s0, i.rm))
    D('v_rcp_clamp_' + t, k, lambda i, F=F, r=rcp: lim(F, r(i))); D('v_rsq_clamp_' + t, k, lambda i, F=F, r=rsq: lim(F, r(i)))
    def fexp(F, a):
        """e of |a| = m 2^e, m in [1/2, 1); 0 for 0, an infinity and a NaN"""
        if isnan(F, a) or isinf(F, a) or iszero(F, a): return 0
        v = abs(val(F, a)); e = v.numerator.bit_length() - v.denominator.bit_length()
        return e if v < Q(2) ** e else e + 1
    D('v_frexp_exp_i32_' + t, k, lambda i, F=F: fexp(F, i.s0) & M32)
    D('v_frexp_mant_' + t, k, lambda i, F=F: i.s0 if isnan(F, i.s0) or isinf(F, i.s0) or iszero(F, i.s0) else rnd(F, val(F, i.s0) / Q(2) ** fexp(F, i.s0)))
D('v_rcp_iflag_f32', 'a', lambda i: fdiv(F32, fl(1), i.s0, i.rm))
def legacy(i, r): return 0 if iszero(F32, i.s0) else zero(F32, sgn(F32, r)) if isinf(F32, r) else r
D('v_rcp_legacy_f32', 'a', lambda i: legacy(i, fdiv(F32, fl(1), i.s0, i.rm))); D('v_rsq_legacy_f32', 'a', lambda i: 0 if iszero(F32, i.s0) else lim(F32, fdiv(F32, fl(1), fsqrt(F32, i.s0, i.rm), i.rm)))
D('v_cvt_f16_f32', 'a', lambda i: cvt(F16, F32, i.s0, i.rm)); D('v_cvt_f32_f16', 'h', lambda i: cvt(F32, F16, i.s0 & 65535)); D('v_cvt_f32_f64', 'e', lambda i: cvt(F32, F64, i.s0, i.rm)); D('v_cvt_f64_f32', 'a', lambda i: cvt(F64, F32, i.s0))
def floori(a, add):
    """floor(a + add), the sum exact; "unbiased exponent > 30 saturate to max_int or -max_int" ([AMDCI] 12.8), a NaN's too"""
    if exp_(F32, a) == F32.emax: return (2**31 - 1 + sgn(F32, a)) & M32
    return max(-2**31, min(2**31 - 1, math.floor(val(F32, a) + add))) & M32
D('v_cvt_flr_i32_f32', 'a', lambda i: floori(i.s0, 0)); D('v_cvt_rpi_i32_f32', 'a', lambda i: floori(i.s0, Q(1, 2)))
D('v_cvt_off_f32_i4', 'i', lambda i: fl(Q(sx(i.s0, 4), 16)))
for b in range(4): D('v_cvt_f32_ubyte%d' % b, 'i', lambda i, b=b: fl(i.s0 >> 8 * b & 255))
# ---- VOPC (12.9): d is the lane's bit; CMPX writes EXEC's too. l e u: less, equal, unordered
FC = {'f': lambda l, e, u: 0, 'lt': lambda l, e, u: l, 'eq': lambda l, e, u: e, 'le': lambda l, e, u: l or e, 'gt': lambda l, e, u: not (l or e or u), 'lg': lambda l, e, u: not (e or u),
      'ge': lambda l, e, u: not (l or u), 'o': lambda l, e, u: not u, 'u': lambda l, e, u: u, 'nge': lambda l, e, u: l or u, 'nlg': lambda l, e, u: e or u, 'ngt': lambda l, e, u: l or e or u,
      'nle': lambda l, e, u: not (l or e), 'neq': lambda l, e, u: not e, 'nlt': lambda l, e, u: not l, 'tru': lambda l, e, u: 1}
def bit(n, r): return {'d': int(bool(r)), 'exec': int(bool(r))} if 'x_' in n[:8] else {'d': int(bool(r))}
def fclass(F, a):
    if isnan(F, a): return 1 if issnan(F, a) else 2
    k = 0 if isinf(F, a) else 3 if iszero(F, a) else 2 if isden(F, a) else 1
    return (4 << k) if sgn(F, a) else (512 >> k)
for F, t, k in ((F32, 'f32', 'a'), (F64, 'f64', 'e')):
    for c, f in FC.items():
        for p in ('cmp', 'cmpx', 'cmps', 'cmpsx'):
            op('v_%s_%s_%s' % (p, c, t), k + ' ' + k)(lambda i, n, F=F, f=f: bit(n, f(lt(F, i.s0, i.s1), eq(F, i.s0, i.s1), isnan(F, i.s0) or isnan(F, i.s1))))
    for p in ('cmp', 'cmpx'): op('v_%s_class_%s' % (p, t), k + ' c')(lambda i, n, F=F: bit(n, fclass(F, i.s0) & i.s1))
for c, f in CMP.items():
    for p in ('cmp', 'cmpx'):
        for t, k, g in (('i32', 'i i', s32), ('u32', 'i i', int), ('i64', 'l l', s64), ('u64', 'l l', int)): op('v_%s_%s_%s' % (p, c, t), k)(lambda i, n, f=f, g=g: bit(n, f(g(i.s0), g(i.s1))))
# ---- VOP3 (12.10)
def major(i):
    x, y, z = (fabs(F32, v) for v in (i.s0, i.s1, i.s2)); ge = lambda a, b: lt(F32, b, a) or eq(F32, a, b)
    return 2 if ge(z, x) and ge(z, y) else 1 if ge(y, x) else 0
def lz(a): return lt(F32, a, 0)
D('v_cubeid_f32', 'a a a', lambda i: fl(2 * major(i) + lz((i.s0, i.s1, i.s2)[major(i)]))); D('v_cubema_f32', 'a a a', lambda i: fmul(F32, fl(2), (i.s0, i.s1, i.s2)[major(i)], i.rm))
D('v_cubesc_f32', 'a a a', lambda i: [i.s2 if lz(i.s0) else neg(F32, i.s2), i.s0, neg(F32, i.s0) if lz(i.s2) else i.s0][major(i)]); D('v_cubetc_f32', 'a a a', lambda i: [neg(F32, i.s1), neg(F32, i.s2) if lz(i.s1) else i.s2, neg(F32, i.s1)][major(i)])
D('v_bfe_u32', 'i i i', lambda i: bfe(i.s0, i.s1 & 31, i.s2 & 31, 32, 0)); D('v_bfe_i32', 'i i i', lambda i: bfe(i.s0, i.s1 & 31, i.s2 & 31, 32, 1)); D('v_bfi_b32', 'i i i', lambda i: i.s0 & i.s1 | ~i.s0 & i.s2 & M32)
D('v_fma_f32', 'a a a', lambda i: fma(F32, i.s0, i.s1, i.s2, i.rm)); D('v_fma_f64', 'e e e', lambda i: fma(F64, i.s0, i.s1, i.s2, i.rm))
def by(x, k): return x >> 8 * k & 255
D('v_lerp_u8', 'i i i', lambda i: sum((by(i.s0, k) + by(i.s1, k) + (by(i.s2, k) & 1) >> 1) << 8 * k for k in range(4)))
D('v_alignbit_b32', 'i i i', lambda i: (i.s0 << 32 | i.s1) >> (i.s2 & 31) & M32); D('v_alignbyte_b32', 'i i i', lambda i: (i.s0 << 32 | i.s1) >> 8 * (i.s2 & 3) & M32)
D('v_min3_f32', 'a a a', lambda i: fmin(F32, fmin(F32, i.s0, i.s1), i.s2)); D('v_max3_f32', 'a a a', lambda i: fmax(F32, fmax(F32, i.s0, i.s1), i.s2))
def med3(a, b, c):
    if isnan(F32, a) or isnan(F32, b) or isnan(F32, c): return fmin(F32, fmin(F32, a, b), c)
    m = fmax(F32, fmax(F32, a, b), c)
    return fmax(F32, b, c) if eq(F32, m, a) else fmax(F32, a, c) if eq(F32, m, b) else fmax(F32, a, b)
D('v_med3_f32', 'a a a', lambda i: med3(i.s0, i.s1, i.s2))
def sad(a, b, masked=0): return sum(abs(by(a, k) - by(b, k)) for k in range(4) if not masked or by(b, k))
D('v_sad_u8', 'i i i', lambda i: sad(i.s0, i.s1) + i.s2 & M32); D('v_sad_hi_u8', 'i i i', lambda i: (sad(i.s0, i.s1) << 16) + i.s2 & M32); D('v_msad_u8', 'i i i', lambda i: sad(i.s0, i.s1, 1) + i.s2 & M32)
D('v_sad_u16', 'i i i', lambda i: abs((i.s0 & 65535) - (i.s1 & 65535)) + abs((i.s0 >> 16) - (i.s1 >> 16)) + i.s2 & M32); D('v_sad_u32', 'i i i', lambda i: abs(i.s0 - i.s1) + i.s2 & M32)
def quads(i, w, masked): return sum((sad(i.s0 >> 8 * k & M32, i.s1, masked) + (i.s2 >> w * k) & (1 << w) - 1) << w * k for k in range(4))
D('v_qsad_pk_u16_u8', 'l i l', lambda i: quads(i, 16, 0)); D('v_mqsad_pk_u16_u8', 'l i l', lambda i: quads(i, 16, 1)); D('v_mqsad_u32_u8', 'l i q', lambda i: quads(i, 32, 1))
D('v_lshl_b64', 'l i', lambda i: i.s0 << (i.s1 & 63) & M64); D('v_lshr_b64', 'l i', lambda i: i.s0 >> (i.s1 & 63)); D('v_ashr_i64', 'l i', lambda i: s64(i.s0) >> (i.s1 & 63) & M64)
D('v_add_f64', 'e e', lambda i: fadd(F64, i.s0, i.s1, i.rm)); D('v_mul_f64', 'e e', lambda i: fmul(F64, i.s0, i.s1, i.rm)); D('v_mul_hi_u32', 'i i', lambda i: i.s0 * i.s1 >> 32); D('v_mul_hi_i32', 'i i', lambda i: s32(i.s0) * s32(i.s1) >> 32 & M32)
def top(t): return {'d': t & M64, 'vcc': t >> 64 & 1}                       # {vcc_out, D} = S0 * S1 + S2
op('v_mad_u64_u32', 'i i l')(lambda i, n: top(i.s0 * i.s1 + i.s2)); op('v_mad_i64_i32', 'i i l')(lambda i, n: top(s32(i.s0) * s32(i.s1) + s64(i.s2)))
def fixup(F, i, low):
    q, d, m = i.s0, i.s1, i.s2; s = sgn(F, d) ^ sgn(F, m)
    if isnan(F, m) or isnan(F, d) or (iszero(F, d) and iszero(F, m)) or (isinf(F, d) and isinf(F, m)): return nan(F)
    if iszero(F, d) or isinf(F, m): return inf(F, s)
    if isinf(F, d) or iszero(F, m): return zero(F, s)
    if exp_(F, m) - exp_(F, d) < low: return rnd(F, (-1) ** s * Q(1, 2 ** 3000), i.rm)
    return fabs(F, q) | zero(F, s)
def scale(F, i, near, tiny, sh):
    a, d, m = i.s0, i.s1, i.s2; up = ldexp(F, a, sh); r = lambda v, c: {'d': v, 'vcc': c}
    if iszero(F, m) or iszero(F, d): return r(nan(F), 0)
    if exp_(F, m) - exp_(F, d) >= near: return r(up if eq(F, a, d) else a, 1)
    if isden(F, d): return r(up, 0)
    rd = isden(F, fdiv(F, fl(1, F), d)); qd = isden(F, fdiv(F, m, d))
    if rd and qd: return r(up if eq(F, a, d) else a, 1)
    if rd: return r(ldexp(F, a, -sh), 0)
    if qd: return r(up if eq(F, a, m) else a, 1)
    return r(up if exp_(F, m) <= tiny else a, 0)
D('v_div_fmas_f32', 'a a a', lambda i: fma(F32, i.s0, i.s1, i.s2, i.rm, 32 * i.vcc), 'vcc'); D('v_div_fmas_f64', 'e e e', lambda i: fma(F64, i.s0, i.s1, i.s2, i.rm, 64 * i.vcc), 'vcc')
D('v_div_fixup_f32', 'a a a', lambda i: fixup(F32, i, -150)); D('v_div_fixup_f64', 'e e e', lambda i: fixup(F64, i, -1075))
op('v_div_scale_f32', 'a a a', 'same')(lambda i, n: scale(F32, i, 96, 23, 64)); op('v_div_scale_f64', 'e e e', 'same')(lambda i, n: scale(F64, i, 768, 53, 128))
def two_over_pi(n):
    """floor(2/pi 2^n), pi by Machin's formula in integers"""
    one = 1 << n + 64
    def atan_inv(x):
        t = one // x; s = t; k = 3; g = -1
        while t: t //= x * x; s += g * (t // k); g = -g; k += 2
        return s
    return (one * 2 << n) // (4 * (4 * atan_inv(5) - atan_inv(239)))
def preop(i, table=two_over_pi(1201)):
    e = exp_(F64, i.s0); sh = (i.s1 & 31) * 53 + max(e - 1077, 0)
    v = (table << sh & (1 << 1201) - 1) >> 1201 - 53
    return rnd(F64, Q(v) * Q(2) ** (-53 - sh + (128 if e >= 1968 else 0)), RTZ)
D('v_trig_preop_f64', 'e t', preop)


# ---- the vectors: rows of inputs a signature (the operands' kinds and what else is read) shares, each opcode's
# outputs on them. `python3 tests/isa/gcn/ref.py > tests/isa/gcn/vectors.lisp`
EDGES = {
    'i': [0, 1, 2, 5, 31, 32, 33, 0x7FFFFFFF, 0x80000000, M32, 0xFFFF0000, 0x0000FFFF, 0x00800000, 0x00FFFFFF, 0x01000001, 0xAAAAAAAA, 0x80000001, 0xFFFFFFF0],
    'l': [0, 1, 63, 64, 0x7FFFFFFF, 1 << 31, M32, 1 << 32, M64 >> 1, 1 << 63, M64, 0x0123456789ABCDEF, 0xFFFFFFFF00000000, 0x8000000080000000],
    'a': [0, 0x80000000, 1, 0x807FFFFF, 0x00800000, 0x3F800000, 0xBF800000, 0x40490FDB, 0x7F7FFFFF, 0xFF7FFFFF, 0x7F800000, 0xFF800000, 0x7FC00000, 0x7F800001, 0x3EFFFFFF, 0x4B000001, 0xCF000000, 0x4F800000, 0x3F000000, 0xC0200000, 0x42C80000, 0x20000000],
    'e': [0, 1 << 63, 1, 1 << 63 | (1 << 52) - 1, 1 << 52, fl(1, F64), fl(-1, F64), fl(Q(314159, 100000), F64), maxf(F64, 0), maxf(F64, 1), inf(F64, 0), inf(F64, 1), nan(F64), 0x7FF0000000000001, fl(-2 ** 31, F64), fl(2 ** 32, F64), fl(Q(5, 2), F64), 0x7E00000000000000, 0x0300000000000000],
    'h': [0, 0x8000, 1, 0x3FF, 0x400, 0x3C00, 0x7BFF, 0x7C00, 0xFC00, 0x7E00], 'k': [0, 1, 0x7FFF, 0x8000, 0xFFFF, 0xFFFD], 'c': [1 << b for b in range(10)] + [0, 0x3FF, 0x204, 0x88],
    'f': [o | w << 16 for o, w in ((0, 0), (0, 32), (4, 1), (16, 16), (16, 17), (31, 1), (31, 32), (8, 8), (0, 31), (1, 127), (40, 24), (40, 25), (63, 1), (0, 64), (33, 31))], 't': list(range(0, 32, 5))}
# rows no draw is likely to meet: ties, a -0 as the major axis, quotients below the least subnormal, a product
# whose rounding shows (V_MAD_F32 is not V_FMA_F32), 0 times an infinity
RARE = {
    'i i': [(5, 5), (1 << 31, 1 << 31), (M32, 1)], 'a a': [(0, 0x7F800000), (0x80000000, 0x7FC00000), (0, 0x80000000), (0x80000000, 0)],
    'a a a': [(0x80000000, 0x7FC00000, 0x7FC00000), (0x80000000, 0x7FC00000, 0x378BF01E), (0x3F800000, 0x7F7FFFFF, 0xB22DF37B),
              (0x3B77E346, 0x40490FDB, 0x32DBC1E6), (0, 0x7F800000, 0x40490FDB)],
    'e e e': [(fl(1, F64), 0x7E00000000000000, 0x0300000000000000), (fl(1, F64), 0x7E00000000000000, 0x8300000000000000)]}
def draw(r, k):
    if k == '-': return 0
    if k == 'q': return r.getrandbits(128)
    if k in 'ckft' or r.random() < .7: return r.choice(EDGES[k]) | (r.getrandbits(16) << 16 if k == 'h' else 0)
    if k == 'a': return r.getrandbits(1) << 31 | r.randrange(100, 155) << 23 | r.getrandbits(23)
    if k == 'e': return r.getrandbits(1) << 63 | r.randrange(980, 1066) << 52 | r.getrandbits(52)
    return r.getrandbits({'i': r.choice((6, 32)), 'l': 64, 'h': 16}[k])
def rows(kinds, takes, n):
    import random
    r = random.Random(' '.join(kinds + takes)); out = [In(*s) for s in RARE.get(' '.join(kinds), []) if not takes]
    while len(out) < n:
        i = In(*[draw(r, k) for k in kinds])
        if 'same' in takes: i.s0 = r.choice((i.s1, i.s2))
        for t, k in (('d', 'i'), ('da', 'a'), ('dl', 'l')):
            if t in takes: i.d = draw(r, k)
        if 'scc' in takes: i.scc = len(out) & 1
        if 'vcc' in takes: i.vcc = len(out) & 1
        if 'exec' in takes: i.exec = draw(r, 'l')
        if 'k' in takes: i.k = draw(r, 'a')
        if 'lane' in takes: i.lane = r.choice((0, 1, 31, 32, 33, 63))
        out.append(i)
    return out
def trim(l):
    while len(l) > 1 and l[-1] == '0': l.pop()
    return l
def wrap(head, items):
    line = head; res = []
    for x in items:
        if len(line) + 1 + len(x) > 116: res.append(line); line = '  '
        line += ' ' + x
    return '\n'.join(res + [line])
def main():
    print(""";;;; vectors.lisp - what the GCN ALU opcodes give on edge and other values, from a second reading of the guides.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; GENERATED by tests/isa/gcn/ref.py (its header says from what), not from the kit's bodies. Do not edit.
;;;; A signature's rows: (S0 S1 S2 D SCC VCC EXEC K LANE), the zeros at its end left out; SIMM16 is S1. An opcode: its signature, then for each
;;;; output it writes (:d :scc :vcc :exec) the values in the rows' order; one-bit outputs are one integer, row 0
;;;; its lowest bit.

(in-package :isa.gcn)
""")
    sigs = {}
    for n, (f, kinds, takes) in OPS.items(): sigs.setdefault((tuple(kinds), tuple(takes)), []).append(n)
    h = lambda v: '%d' % v if v < 10 else '#x%X' % v
    print('(defparameter *gcn-rows* \'(')
    table = {}
    for k, s in enumerate(sigs):
        table[s] = rows(list(s[0]), list(s[1]), 40 if len(s[0]) == 3 else 28)
        print(wrap('(%d' % k, ['(%s)' % ' '.join(trim([h(v) for v in (i.s0, i.s1, i.s2, i.d, i.scc, i.vcc, i.exec, i.k, i.lane)])) for i in table[s]]) + ')')
    print('))\n\n(defparameter *gcn-wants* \'(')
    for k, s in enumerate(sigs):
        for n in sigs[s]:
            outs = [OPS[n][0](i) for i in table[s]]; parts = []
            for key in ('d', 'scc', 'vcc', 'exec'):
                if key in outs[0]:
                    vals = [o[key] for o in outs]
                    one = key in ('scc', 'vcc') or (key == 'exec' and 'exec' not in s[1]) or (key == 'd' and n.startswith('v_cmp'))
                    parts += [':' + key] + ([h(sum(v << b for b, v in enumerate(vals)))] if one else ['(' + h(vals[0])] + [h(v) for v in vals[1:-1]] + [h(vals[-1]) + ')'])
            print(wrap('(%s %d' % (n, k), parts) + ')')
    print('))')
if __name__ == '__main__': main()
