#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""switchgen.py SEED: a random C program whose floats and doubles live over switches: by a table, by a tree (cases far apart or few), arms that leave the function,
fall into the next, or loop. Most functions make no call: over a call a float is in the frame, not in a register. No undefined behaviour; bits are printed with every NaN as one."""
import random, sys
R = random.Random(int(sys.argv[1])); P = print
P('''#include <stdio.h>
#include <string.h>
typedef unsigned long long u64;
#define NI __attribute__((noinline))
#define MIX(h, x) (((h) ^ (u64)(x)) * 0x100000001b3ull + ((h) >> 29))
static u64 db(double d) { u64 u; if (d != d) return 0x7ff8; memcpy(&u, &d, 8); return u; }
static u64 fb(float f) { unsigned u; if (f != f) return 0x7fc0; memcpy(&u, &f, 4); return u; }
static double AD[8] = {0.0, 1.0, -1.5, 3.25e10, -2.5, 0.1, 7.0, 0.5};
static float AF[8] = {0.0f, 1.0f, -1.5f, 3.25e5f, -2.5f, 0.1f, 7.0f, 0.5f};
static volatile unsigned vx;''')
N = R.randint(3, 6)
for f in range(N):
    nf, nd, ni = R.randint(0, 5), R.randint(0, 5), R.randint(1, 4)
    if nf + nd == 0: nd = 2
    V = [(f'f{k}', 'float') for k in range(nf)] + [(f'd{k}', 'double') for k in range(nd)] + [(f'i{k}', 'unsigned') for k in range(ni)]
    FL = [v for v in V if v[1] != 'unsigned']
    def ex(t, d=0):
        c = [n for n, u in V if u == t]
        if c and (d > 1 or R.random() < .5): return R.choice(c)
        if t == 'unsigned': return f'({ex(t, d + 1)} {R.choice("+-*^&|")} {ex(t, d + 1)})' if d < 2 else str(R.randrange(1, 99))
        o = 'double' if t == 'float' else 'float'; k = R.randrange(6)
        if d > 1: return ('AF' if t == 'float' else 'AD') + f'[{ex("unsigned", 3)} & 7]'
        return f'({ex(t, d + 1)} {R.choice("+-*")} {ex(t, d + 1)})' if k < 4 else f'({t}){ex(o, d + 1)}' if k == 4 else f'({t})({ex("unsigned", d + 1)} & 1023)'
    leaf = R.random() < .75; ret = R.choice(['double', 'double', 'float']) if leaf else R.choice(['u64', 'double', 'float'])
    mix = lambda v, t: (f's = s * 0.5 + {v};' if t != 'unsigned' else f'h = MIX(h, {v});') if leaf else f'h = MIX(h, {"db" if t == "double" else "fb" if t == "float" else ""}({v}));'
    P(f'static NI {ret} g{f}(unsigned x, double a, float b, unsigned y) {{\n  u64 h = {R.randrange(1 << 30)}; double s = 0;')
    for n, t in V: P(f'  {t} {n} = ' + {'float': R.choice(['b', 'b * 1.5f', '(float)a', 'AF[y & 7]', 'b + (float)(y & 63)']), 'double': R.choice(['a', 'a - 0.25', '(double)b', 'AD[y & 7]', 'a * b']), 'unsigned': R.choice(['x', 'y', 'x ^ y', 'x * 3u'])}[t] + ';')
    out = {'u64': lambda: '%s' % ('h' if R.random() < .3 else f'MIX(h, {"db" if (v := R.choice(FL))[1] == "double" else "fb"}({v[0]}))'), 'double': lambda: ex('double'), 'float': lambda: ex('float')}[ret]
    loop = R.random() < .4; after = R.choice([0, .2, .6])
    if loop: P(f'  for (unsigned n = 0; n < {R.randint(2, 9)}u; n++) {{')
    for _ in range(R.randint(1, 2)):
        for _ in range(R.randint(0, 3)): v, t = R.choice(V); P(f'  {v} = {ex(t)};')
        form = R.choice(['table', 'table', 'low', 'apart', 'few']); k = R.randint(5, 40) if form in ('table', 'low') else R.randint(5, 14) if form == 'apart' else R.randint(2, 4)
        cs = list(range(k)) if form in ('table', 'few') else [c + 100 for c in range(k)] if form == 'low' else sorted(R.sample(range(1, 4000), k))
        if form in ('table', 'low') and R.random() < .5: cs = [c for c in cs if R.random() < .8] or cs
        sel = R.choice(['x', 'i0', '(x ^ y)' if not loop else '(x + n)', 'x + n' if loop else 'x']); m = max(cs) + R.randint(1, 4)
        way = R.choice(['plain', 'plain', 'mask', 'mask', 'rest'])     # a division starts a new block, where every float is stored: the others matter more
        if form == 'apart': al = cs + [5000, 0]; al += al[:16 - len(al)]; P(f'  switch ((unsigned[]){{{", ".join(map(str, al))}}}[({sel}) & 15]) {{')
        else: P(f'  switch (({sel})' + ('' if way == 'plain' else f' & {(1 << m.bit_length()) - 1}u' if way == 'mask' else f' % {m + 1}u') + ') {')
        R.shuffle(cs)
        for c in cs + (['default'] if R.random() < .8 else []):
            P(f'  case {c}:' if c != 'default' else '  default:')
            if R.random() < .1 and c != 'default': continue
            for _ in range(R.randint(0, 3)):
                if R.random() < .4: v, t = R.choice(FL); P('    ' + mix(v, t))
                else: v, t = R.choice(V); P(f'    {v} = {ex(t)};')
            if R.random() < .15: P(f'    vx = {ex("unsigned")};')
            e = R.random(); P(f'    return {out()};' if e < .15 else '    /* on */;' if e < .25 else '    continue;' if e < .32 and loop else '    break;')
        P('  }')
    if loop: P('  }')
    for v, t in V:
        if R.random() < after: P('  ' + mix(v, t))
    P(f'  return {out()}' + (' + s' if leaf and R.random() < .7 else '') + ';\n}')
    P(f'static u64 w{f}(unsigned x, double a, float b, unsigned y) {{ {ret} r = g{f}(x, a, b, y); return {"r" if ret == "u64" else "db(r)" if ret == "double" else "fb(r)"}; }}')
P('int main(void) {\n  u64 t = 1;\n  for (unsigned x = 0; x < 160; x++)\n    for (unsigned y = 0; y < 4; y++) {')
for f in range(N): P(f'      t = MIX(t, w{f}(x, AD[(x + y) & 7] + x, AF[(x * 3 + y) & 7] * y, y * 77u + x));')
P('      if ((x & 7) == 7 && y == 3) printf("%016llx\\n", t);\n    }\n  return 0;\n}')
