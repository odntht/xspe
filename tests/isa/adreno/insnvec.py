#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""insnvec.py - writes insnvec.lisp, the values ir3's ALU instructions must give, for insn.lisp.

Exact arithmetic (fractions, one rounding at the end), written from what Mesa says of each instruction and not
from alu.lisp's bodies. A row: (name width (operands) :cond c :sat s :neg code-of-each-source value). DAZ rows,
whose operands or result f16 has as a denormal, come twice: flushed (up to the a7xx) and kept (the a8xx).
Run: python3 tests/isa/adreno/insnvec.py > tests/isa/adreno/insnvec.lisp"""
import random
from fractions import Fraction as F

FMT = {32: (8, 23), 16: (5, 10)}


def dec(x, w):
    """(kind, sign, value) of pattern X: 'n' a number, 'i' an infinity, 'q' a NaN"""
    e, m = FMT[w]
    s, ex, fr = x >> (w - 1), (x >> m) & ((1 << e) - 1), x & ((1 << m) - 1)
    if ex == (1 << e) - 1:
        return ('q', s, None) if fr else ('i', s, None)
    bias = (1 << (e - 1)) - 1
    v = F(fr, 1 << m) * F(2) ** (1 - bias) if ex == 0 else (1 + F(fr, 1 << m)) * F(2) ** (ex - bias)
    return ('n', s, -v if s else v)


def enc(v, w, sign, mode='e'):
    """the pattern of the exact value V, rounded once: 'e' nearest even, 'z' toward zero, 'u' up, 'd' down"""
    e, m = FMT[w]
    bias = (1 << (e - 1)) - 1
    if v == 0:
        return sign << (w - 1)
    s, a = int(v < 0), abs(v)
    ex = a.numerator.bit_length() - a.denominator.bit_length()
    if a < F(2) ** ex:
        ex -= 1
    ex = max(ex, 1 - bias)
    q = a / F(2) ** (ex - m)
    n, r = q.numerator // q.denominator, q - q.numerator // q.denominator
    up = {'e': r > F(1, 2) or (r == F(1, 2) and n & 1), 'z': False, 'u': r > 0 and not s, 'd': r > 0 and s}[mode]
    n += bool(up)
    if n >> (m + 1):
        n, ex = n >> 1, ex + 1
    if ex > bias:
        big = {'e': True, 'z': False, 'u': not s, 'd': bool(s)}[mode]
        return s << (w - 1) | (((1 << e) - 1) << m if big else (((1 << e) - 1) << m) - 1)
    return s << (w - 1) | ((n - (1 << m)) + ((ex + bias) << m) if n >> m else n)


def nan(w):
    return 'nan'


def flush(x, w, on):
    e, m = FMT[w]
    return x & (1 << (w - 1)) if on and x != 'nan' and (x >> m) & ((1 << e) - 1) == 0 else x


def add(a, b, w):
    (ka, sa, va), (kb, sb, vb) = dec(a, w), dec(b, w)
    if 'q' in (ka, kb) or (ka == kb == 'i' and sa != sb):
        return nan(w)
    if ka == 'i':
        return a
    if kb == 'i':
        return b
    return enc(va + vb, w, sa & sb)


def mul(a, b, w):
    (ka, sa, va), (kb, sb, vb) = dec(a, w), dec(b, w)
    e, m = FMT[w]
    if 'q' in (ka, kb) or (ka == 'i' and vb == 0) or (kb == 'i' and va == 0):
        return nan(w)
    if 'i' in (ka, kb):
        return (sa ^ sb) << (w - 1) | ((1 << e) - 1) << m
    return enc(va * vb, w, sa ^ sb)


def order(a, b, w):
    """-1, 0, 1, or None with a NaN"""
    ka, kb = dec(a, w), dec(b, w)
    if 'q' in (ka[0], kb[0]):
        return None
    key = [(F(10) ** 60 * (-1 if k[1] else 1)) if k[0] == 'i' else k[2] for k in (ka, kb)]
    return (key[0] > key[1]) - (key[0] < key[1])


def sat(x, w):
    if x == 'nan' or dec(x, w)[0] == 'q':
        return 0
    k, s, v = dec(x, w)
    one = 0x3F800000 if w == 32 else 0x3C00
    return 0 if s or (k == 'n' and v <= 0) else one if k == 'i' or v >= 1 else x


def minmax(a, b, w, big):
    if dec(a, w)[0] == 'q':
        return b
    if dec(b, w)[0] == 'q':
        return a
    o = order(a, b, w)
    if o == 0:                                      # -0 is below +0
        return min(a, b) if big else max(a, b)
    return (a if o > 0 else b) if big else (a if o < 0 else b)


def rint(a, w, how):
    k, s, v = dec(a, w)
    if k != 'n':
        return a if k == 'i' else nan(w)
    fl = v.numerator // v.denominator
    n = {'floor': fl, 'ceil': -((-v).numerator // (-v).denominator), 'trunc': fl if v >= 0 else -((-v).numerator // (-v).denominator),
         'even': round(v)}[how]
    return enc(F(n), w, s)


def sx(x, n):
    x &= (1 << n) - 1
    return x - (1 << n) if x >> (n - 1) else x


def clampf(lo, hi, x):
    return max(lo, min(hi, x))


def cond(c, lt, eq, un=False):
    return int([lt, lt or eq, not un and not lt and not eq, not un and not lt, eq, not eq][c])


rng = random.Random(6103)
ROWS = []
SPECIAL = {32: [0, 0x80000000, 1, 0x80000001, 0x007FFFFF, 0x00800000, 0x80800001, 0x3F800000, 0xBF800000, 0x3F000000,
                0x40200000, 0xC0200000, 0x3FC00000, 0x7F7FFFFF, 0x7F800000, 0xFF800000, 0x7FC00000, 0x7F800001, 0x33800000,
                0x33800001, 0x4B000001, 0x1E3CE508],
           16: [0, 0x8000, 1, 0x8001, 0x3FF, 0x400, 0x8401, 0x3C00, 0xBC00, 0x3800, 0x4100, 0xC100, 0x3E00, 0x7BFF, 0x7C00,
                0xFC00, 0x7E00, 0x7C01, 0x1000, 0x1001, 0x6401]}
INTS = {32: [0, 1, 2, 31, 32, 33, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFF, 0x00800000, 0x00FFFFFF, 0xFF000003, 0x12345678, 0xFFFF0000],
        16: [0, 1, 2, 15, 16, 17, 0x7FFF, 0x8000, 0xFFFF, 0x1234, 0xFF00]}


def row(name, w, ops, v, c=0, s=0, neg=()):
    ROWS.append((name, w, tuple(ops), c, s, tuple(neg), v))


def mod(x, code, w):
    return (x & ((1 << (w - 1)) - 1) if code & 2 else x) ^ ((1 << (w - 1)) if code & 1 else 0)


def fl(name, w, n, fn, count=14, sats=True, conds=False, cat3=False, out=True):
    """rows of a float instruction: operands flushed, FN, the result flushed, clamped under (sat)"""
    for k in range(count):
        ops = [rng.choice(SPECIAL[w]) if rng.random() < .6 else rng.getrandbits(w) for _ in range(n)]
        neg = [rng.choice([0, 0, 1] if cat3 else [0, 0, 1, 2, 3]) for _ in range(n)]
        s, c = int(sats and rng.random() < .3), rng.randrange(6) if conds else 0
        got = []
        for on in ([True] if w == 32 else [True, False]):
            r = fn([flush(mod(x, m, w), w, on) for x, m in zip(ops, neg)], c, on)
            if out:
                r = flush(r, w, on)
                r = sat(r, w) if s else 'nan' if r == 'nan' or dec(r, w)[0] == 'q' else r
            got.append(r)
        row(name, w, ops, got[0] if len(set(got)) == 1 else tuple(got), c, s, neg)


def it(name, w, n, fn, count=10, sats=False, conds=False, neg=None):
    for k in range(count):
        ops = [rng.choice(INTS[w]) if rng.random() < .6 else rng.getrandbits(w) for _ in range(n)]
        s, c = int(sats and rng.random() < .5), rng.randrange(6) if conds else 0
        codes = [rng.choice(neg or [0]) for _ in range(n)]
        row(name, w, ops, fn(ops, s, c, codes), c, s, codes)


for w in (32, 16):
    M = (1 << w) - 1
    fl('add.f', w, 2, lambda o, c, on: add(o[0], o[1], w), 24)
    fl('mul.f', w, 2, lambda o, c, on: mul(o[0], o[1], w), 24)
    fl('min.f', w, 2, lambda o, c, on: minmax(o[0], o[1], w, False))
    fl('max.f', w, 2, lambda o, c, on: minmax(o[0], o[1], w, True))
    fl('absneg.f', w, 1, lambda o, c, on: o[0], 8)
    for n, how in (('floor.f', 'floor'), ('ceil.f', 'ceil'), ('trunc.f', 'trunc'), ('rndne.f', 'even')):
        fl(n, w, 1, lambda o, c, on: rint(o[0], w, how), 12)
    fl('sign.f', w, 1, lambda o, c, on: 0 if dec(o[0], w)[0] == 'q' else o[0] if dec(o[0], w)[2] == 0
       else (o[0] & (1 << (w - 1))) | (0x3F800000 if w == 32 else 0x3C00), 8)
    fl('cmps.f', w, 2, lambda o, c, on: cond(c, order(*o, w) == -1, order(*o, w) == 0, order(*o, w) is None), 20,
       sats=False, conds=True, out=False)
    fl('mad.f%d' % w, w, 3, lambda o, c, on: (lambda p: nan(w) if p == 'nan' else add(flush(p, w, on), o[2], w))(mul(o[0], o[1], w)),
       24, cat3=True)
    # mad is unfused: rows whose product, rounded or flushed alone, changes the sum
    small, near = (0x00800000, 0x00C00000) if w == 32 else (0x0400, 0x0600)
    half = 0x3F000000 if w == 32 else 0x3800
    unfused = lambda o, on: add(flush(mul(o[0], o[1], w), w, on), flush(o[2], w, on), w)
    exact = lambda o: enc(dec(o[0], w)[2] * dec(o[1], w)[2] + dec(o[2], w)[2], w, 0)
    picks = [(near, half, small), (near, half | 1, small | 1 << (w - 1))]
    while len(picks) < 8:
        one = (0x7F, 0xF)[w == 16] << (23 if w == 32 else 10)
        o = [one | rng.getrandbits(23 if w == 32 else 10) for _ in range(2)]
        o.append(mul(o[0], o[1], w) ^ (1 << (w - 1)) ^ rng.getrandbits(2))
        if unfused(o, True) != exact(o):
            picks.append(tuple(o))
    for o in picks:
        got = [flush(unfused(o, on), w, on) for on in ([True] if w == 32 else [True, False])]
        row('mad.f%d' % w, w, o, got[0] if len(set(got)) == 1 else tuple(got), neg=(0, 0, 0))
    it('add.u', w, 2, lambda o, s, c, n: min(M, o[0] + o[1]) if s else (o[0] + o[1]) & M, sats=True)
    it('sub.u', w, 2, lambda o, s, c, n: max(0, o[0] - o[1]) if s else (o[0] - o[1]) & M, sats=True)
    it('add.s', w, 2, lambda o, s, c, n: (clampf(-(1 << (w - 1)), M >> 1, sx(o[0], w) + sx(o[1], w)) if s else o[0] + o[1]) & M, sats=True)
    it('sub.s', w, 2, lambda o, s, c, n: (clampf(-(1 << (w - 1)), M >> 1, sx(o[0], w) - sx(o[1], w)) if s else o[0] - o[1]) & M, sats=True)
    it('cmps.u', w, 2, lambda o, s, c, n: cond(c, o[0] < o[1], o[0] == o[1]), conds=True)
    it('cmps.s', w, 2, lambda o, s, c, n: cond(c, sx(o[0], w) < sx(o[1], w), o[0] == o[1]), conds=True)
    it('min.u', w, 2, lambda o, s, c, n: min(o), 5)
    it('max.u', w, 2, lambda o, s, c, n: max(o), 5)
    it('min.s', w, 2, lambda o, s, c, n: min(sx(o[0], w), sx(o[1], w)) & M, 5)
    it('max.s', w, 2, lambda o, s, c, n: max(sx(o[0], w), sx(o[1], w)) & M, 5)
    it('absneg.s', w, 1, lambda o, s, c, n: ((-1 if n[0] & 1 else 1) * (abs(sx(o[0], w)) if n[0] & 2 else o[0])) & M, 8, neg=[0, 1, 2, 3])
    inv = lambda x, k: x ^ M if k else x
    it('and.b', w, 2, lambda o, s, c, n: inv(o[0], n[0]) & inv(o[1], n[1]), 6, neg=[0, 1])
    it('or.b', w, 2, lambda o, s, c, n: inv(o[0], n[0]) | inv(o[1], n[1]), 6, neg=[0, 1])
    it('xor.b', w, 2, lambda o, s, c, n: inv(o[0], n[0]) ^ inv(o[1], n[1]), 6, neg=[0, 1])
    it('not.b', w, 1, lambda o, s, c, n: o[0] ^ M, 4)
    it('shl.b', w, 2, lambda o, s, c, n: o[0] << (o[1] % w) & M)
    it('shr.b', w, 2, lambda o, s, c, n: o[0] >> (o[1] % w))
    it('ashr.b', w, 2, lambda o, s, c, n: sx(o[0], w) >> (o[1] % w) & M)
    it('getbit.b', w, 2, lambda o, s, c, n: o[0] >> (o[1] % w) & 1)
    it('bfrev.b', w, 1, lambda o, s, c, n: int(format(o[0], '0%db' % w)[::-1], 2), 5)
    it('sel.b%d' % w, w, 3, lambda o, s, c, n: o[0] if o[1] else o[2], 8)
    it('sad.s%d' % w, w, 3, lambda o, s, c, n: (o[0] + (-o[1] if n[1] else o[1]) + o[2]) & M, 8)
    for n, sh, j in (('shrm', '>>', '&'), ('shlm', '<<', '&'), ('shrg', '>>', '|'), ('shlg', '<<', '|')):
        it(n, w, 3, lambda o, s, c, k: (lambda x: x & o[2] if j == '&' else x | o[2])(
            (o[1] >> (o[0] % w) if sh == '>>' else o[1] << (o[0] % w)) & M), 6)
    it('andg', w, 3, lambda o, s, c, n: o[0] & o[1] | o[2], 6)
it('mul.u24', 32, 2, lambda o, s, c, n: (o[0] & 0xFFFFFF) * (o[1] & 0xFFFFFF) & 0xFFFFFFFF)
it('mul.s24', 32, 2, lambda o, s, c, n: sx(o[0], 24) * sx(o[1], 24) & 0xFFFFFFFF)
it('mull.u', 32, 2, lambda o, s, c, n: (o[0] & 0xFFFF) * (o[1] & 0xFFFF))
it('mad.s24', 32, 3, lambda o, s, c, n: sx(o[0], 24) * sx(o[1], 24) + o[2] & 0xFFFFFFFF)
it('madsh.m16', 32, 3, lambda o, s, c, n: ((o[0] & 0xFFFF) * (o[1] >> 16) << 16) + o[2] & 0xFFFFFFFF)
it('mgen.b', 32, 2, lambda o, s, c, n: ((1 << (o[0] & 31)) - 1) << (o[1] & 31) & 0xFFFFFFFF)
it('clz.b', 32, 1, lambda o, s, c, n: 32 - o[0].bit_length() if o[0] else 0xFFFFFFFF, 6)
it('clz.s', 32, 1, lambda o, s, c, n: (lambda x: 32 - x.bit_length() if x else 0xFFFFFFFF)(o[0] ^ 0xFFFFFFFF if o[0] >> 31 else o[0]), 8)
it('cbits.b', 16, 1, lambda o, s, c, n: bin(o[0]).count('1'), 5)

TY = {'f16': 16, 'f32': 32, 'u16': 16, 'u32': 32, 's16': 16, 's32': 32}
COV = []
for st, sw in TY.items():
    for dt, dw in TY.items():
        for k in range(8):
            r = rng.randrange(4)
            x = (rng.choice(SPECIAL[sw]) if rng.random() < .5 else rng.getrandbits(sw)) if st[0] == 'f' else (
                rng.choice(INTS[sw] + ([0x01000001, 0x01000003, 0xFEFFFFFF] if sw == 32 else [])) if rng.random() < .7 else rng.getrandbits(sw))
            if st == dt:
                COV.append((st, dt, r, x, x))
                continue
            if st[0] == 'f' and dt[0] != 'f' and k < 6:                     # a value in the integer's reach
                x = enc(F(rng.randrange(-4000, 4000) if dt[0] == 's' else rng.randrange(0, 4000), 16), sw, 0)
            got = []
            for on in ((True,) if 'f16' not in (st, dt) else (True, False)):
                y = flush(x, sw, sw == 32 or on) if st[0] == 'f' else x
                if st[0] == 'f':
                    kind, s, v = dec(y, sw)
                    if dt[0] == 'f':
                        # f2f32 is exact; an f32 above f16's largest follows the rounding
                        g = 'nan' if kind == 'q' else (s << (dw - 1) | (0x7F800000 if dw == 32 else 0x7C00)) if kind == 'i' else enc(v, dw, s, 'ezud'[(1, 0, 2, 3)[r]])
                        g = flush(g, dw, dw == 32 or on)
                    else:
                        lo, hi = (-(1 << (dw - 1)), (1 << (dw - 1)) - 1) if dt[0] == 's' else (0, (1 << dw) - 1)
                        n = None if kind != 'n' or (dt[0] == 'u' and v < 0) else int(v)
                        g = n & ((1 << dw) - 1) if n is not None and lo <= n <= hi else None
                elif dt[0] == 'f':
                    v = sx(x, sw) if st[0] == 's' else x
                    g = flush(enc(F(v), dw, 0, 'ezud'[(1, 0, 2, 3)[r]]), dw, dw == 32 or on)
                else:
                    g = (sx(x, sw) if st[0] == 's' else x) & ((1 << dw) - 1)
                got.append(g)
            if got[0] is not None:                                          # out of the integer's reach: not said
                COV.append((st, dt, r, x, got[0] if len(set(got)) == 1 else tuple(got)))


def lisp(v):
    return ':nan' if v == 'nan' else '(%s)' % ' '.join(map(lisp, v)) if isinstance(v, tuple) else '#x%X' % v


print(''';;;; insnvec.lisp - values ir3's ALU instructions and conversions must give (insn.lisp). Written by insnvec.py.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.adreno)

;;; (name width (operands) cond sat (each source's modifier code) value); a value (A B): A where the model flushes
;;; 16-bit denormals, B where it keeps them; :nan any NaN
(defvar *insn-rows*
  '(''' + '\n    '.join('("%s" %d (%s) %d %d (%s) %s)' % (n, w, ' '.join(map(lisp, o)), c, s, ' '.join(map(str, g)), lisp(v))
                         for n, w, o, c, s, g, v in ROWS) + '''))

;;; (source type, destination type, #round's value, operand, value)
(defvar *cov-rows*
  '(''' + '\n    '.join('("%s" "%s" %d %s %s)' % (a, b, r, lisp(x), lisp(v)) for a, b, r, x, v in COV) + '))')
