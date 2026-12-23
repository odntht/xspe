#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""The one-sided plan golden files (tools/ci/goldplan.py, tests/goldcmp.cmake; test ci_goldplan): fake golden pairs,
each through goldplan.py and through goldcmp.cmake's GOLDEN_CHECK in cmake -P. A cheaper, equal or gained plan
passes and keeps the .got (an e-graph's plan cheaper than the tree cover's is priced by its own price, a count of
instructions covered by its count); a dearer or lost plan, a refuted proof, a changed exit status, a timed-out line
or a line goldplan cannot read fails; a golden file that is not a plan's (lower_*) is compared exactly; -DACCEPT=ON
writes the file as before. Prints OK, or each case that differs.

  test-goldplan.py CMAKE"""
import os
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True  # the source tree stays as it is
HERE = os.path.dirname(os.path.abspath(__file__))
PLAN = os.path.join(HERE, 'goldplan.py')
GOLDCMP = os.path.join(HERE, '..', '..', 'tests', 'goldcmp.cmake')
cmake = sys.argv[1] if len(sys.argv) > 1 else 'cmake'
bad = []

BASE = """x86 tiles: 3106 (cost model x86v4)
addi [252] (:GPR ISA.PPC::RT): (%1 ADD.R/M64.IMM32 (:REG RA) SI) when (/= RA 0) verified 8/8
addi [252] (:GPR ISA.PPC::RT): (:LEAF SI) when (= RA 0) verified 8/8
slw [6540] (:GPR ISA.PPC::RA): (%1 AND.R/M64.IMM8 (:REG RB) 63) (%2 SHLX (:REG RS) %1) verified 8/8
  (%3 MOV.R/M32.R32 %2)
not covered: rothm
addi: proved
slw: proved
a + b = b + a (64): proved
the clamp (false): refuted ((X . 1))
ppu -> x86-64: 2 coverings, 2 proved, 0 refuted, 0 unknown, 0 unsupported
ppu -> x86-64 in a PS3 build: 191 of 194 instructions covered
rlwinm tiled over its classes: cost 755, forms rol.r/m32.imm8 and.r/m64.r64
cheaper: subf 4778 < 5030, proved
[exit 0]
"""

# (name, the text that came out, goldplan's exit, words its output must hold)
CASES = [
    ('the same', BASE, 0, ['pass']),
    ('cheaper', BASE.replace('slw [6540]', 'slw [6289]'), 0, ['cheaper', 'slw [6540] -> [6289]']),
    ('cheaper, another plan', BASE.replace('slw [6540]', 'slw [502]').replace('  (%3 MOV.R/M32.R32 %2)\n', ''), 0,
     ['cheaper']),
    ('equal price, another plan', BASE.replace('(%1 ADD.R/M64.IMM32 (:REG RA) SI)', '(%1 LEA (:REG RA) SI)'), 0,
     ['equal']),
    ('gained', BASE.replace('not covered: rothm\n', 'rothm [20056] (:GPR RT): (%1 NEG (:REG RB)) verified 8/8\n'
                            'not covered:\n').replace('slw: proved\n', 'slw: proved\nrothm: proved\n')
     .replace('2 coverings, 2 proved', '3 coverings, 3 proved'), 0, ['gained', 'rothm']),
    ('a new variant', BASE.replace('slw [6540]', 'slw [100] (:GPR ISA.PPC::RA): (%1 SHLX) when (= RB 0) verified '
                                   '8/8\nslw [6540]'), 0, ['gained']),
    ('dearer', BASE.replace('slw [6540]', 'slw [7000]'), 1, ['FAIL', 'dearer', 'slw [6540] -> [7000]']),
    ('a dearer variant beside a cheaper one', BASE.replace('addi [252] (:GPR ISA.PPC::RT): (%1', 'addi [100] '
                                                           '(:GPR ISA.PPC::RT): (%1')
     .replace('addi [252] (:GPR ISA.PPC::RT): (:LEAF', 'addi [400] (:GPR ISA.PPC::RT): (:LEAF'), 1,
     ['dearer', 'cheaper']),
    ('lost', BASE.replace('slw [6540] (:GPR ISA.PPC::RA): (%1 AND.R/M64.IMM8 (:REG RB) 63) (%2 SHLX (:REG RS) %1) '
                          'verified 8/8\n  (%3 MOV.R/M32.R32 %2)\n', '').replace('not covered: rothm',
                                                                                 'not covered: rothm slw')
     .replace('slw: proved\n', '').replace('2 coverings, 2 proved', '1 coverings, 1 proved'), 1, ['FAIL', 'lost',
                                                                                                 'slw']),
    ('lost variant', BASE.replace('addi [252] (:GPR ISA.PPC::RT): (:LEAF SI) when (= RA 0) verified 8/8\n', ''), 1,
     ['lost']),
    ('refuted', BASE.replace('a + b = b + a (64): proved', 'a + b = b + a (64): refuted ((A . 1))'), 1,
     ['refuted']),
    ('a false claim refuted otherwise', BASE.replace('refuted ((X . 1))', 'refuted ((X . 7))'), 0, ['equal']),
    ('crash', BASE.replace('[exit 0]', 'ctil: stack overflow\n[exit 1]'), 1, ['crash']),
    ('timed out', BASE.replace('not covered: rothm', 'not covered: rothm\n  1 timed out: past the clock: slw'), 1,
     ['timeout']),
    ('a line it cannot read', BASE.replace('x86 tiles: 3106 (cost model x86v4)\n',
                                           'x86 tiles: 3106 (cost model x86v4)\nsomething new\n'), 1, ['other']),
    ('the host\'s tile count', BASE.replace('x86 tiles: 3106', 'x86 tiles: 3110'), 0, ['pass']),
    ('more instructions covered', BASE.replace('191 of 194', '192 of 194'), 0,
     ['gained', 'instructions covered 191 -> 192']),
    ('fewer instructions covered', BASE.replace('191 of 194', '190 of 194'), 1,
     ['lost', 'instructions covered 191 -> 190']),
    ('a cost line cheaper', BASE.replace('cost 755, forms rol.r/m32.imm8 and.r/m64.r64',
                                         'cost 504, forms rol.r/m32.imm8 and.r/m32.imm32'), 0,
     ['cheaper', '[755] -> [504]']),
    ('the e-graph\'s plan cheaper', BASE.replace('subf 4778 < 5030', 'subf 4500 < 5030'), 0,
     ['cheaper', 'cheaper: subf [4778] -> [4500]']),
    ('the tree cover cheaper, the e-graph\'s plan the same', BASE.replace('subf 4778 < 5030', 'subf 4778 < 4900'), 0,
     ['equal']),
    ('the e-graph\'s plan dearer', BASE.replace('subf 4778 < 5030', 'subf 4900 < 5030'), 1,
     ['dearer', 'cheaper: subf [4778] -> [4900]']),
    ('the e-graph\'s plan no longer cheaper', BASE.replace('cheaper: subf 4778 < 5030, proved\n', ''), 1, ['lost']),
]


def write(d, name, text):
    p = os.path.join(d, name)
    with open(p, 'w') as f:
        f.write(text)
    return p


AUTO_BASE = """a64 -> x86-64, part 15 of 16: 37 of 46 instructions (835 in all) with a proved plan (79 variants), 0 of them partial; 0 with only plans that write nothing (0 variants); 9 refused
  9 no covering: the host's tiles cover none of its cases: foo bar
with a plan: add-imm mvni-advsimd sub-imm
[exit 0]
"""

AUTO_TIMEOUT = """a64 -> x86-64, part 15 of 16: 36 of 46 instructions (835 in all) with a proved plan (77 variants), 0 of them partial; 0 with only plans that write nothing (0 variants); 9 refused, 1 timed out (the clock's stop, not a refusal: this machine's)
  9 no covering: the host's tiles cover none of its cases: foo bar
  1 timed out: past the clock's stop of 900 s: mvni-advsimd
with a plan: add-imm sub-imm
[exit 0]
"""

AUTO_TIMEOUT_AND_LOST = """a64 -> x86-64, part 15 of 16: 35 of 46 instructions (835 in all) with a proved plan (75 variants), 0 of them partial; 0 with only plans that write nothing (0 variants); 10 refused, 1 timed out (the clock's stop, not a refusal: this machine's)
  10 no covering: the host's tiles cover none of its cases: foo bar sub-imm
  1 timed out: past the clock's stop of 900 s: mvni-advsimd
with a plan: add-imm
[exit 0]
"""

REC_BASE = """prog 0 at 000 budget 1000: state 1122334455667788 same
blocks 100
instructions native 1000
instructions fallback 200
"""


def plan(d, got, base=BASE):
    want = write(d, 'want.out', base)
    path = write(d, 'got.out', got)
    p = subprocess.run([sys.executable, PLAN, want, path], capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def golden_check(d, golden, text, accept=False):
    """GOLDEN_CHECK of TEXT against the file GOLDEN in D (cmake -P): -> exit status, output, .got kept"""
    textf = write(d, 'text.txt', text)
    script = write(d, 'check.cmake', 'include(%s)\nfile(READ "%s" t)\ngolden_check("${t}" "%s")\n'
                   % (GOLDCMP.replace('\\', '/'), textf.replace('\\', '/'), golden.replace('\\', '/')))
    p = subprocess.run([cmake] + (['-DACCEPT=ON'] if accept else []) + ['-P', script], capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr, os.path.exists(golden + '.got')


for name, got, want_rc, words in CASES:
    d = tempfile.mkdtemp(prefix='goldplan-')
    rc, out = plan(d, got)
    if rc != want_rc or any(w not in out for w in words):
        bad.append('goldplan.py, %s: exit %d (want %d), output:\n%s' % (name, rc, want_rc, out))
    # the same pair through goldcmp.cmake, as a plan golden file
    golden = write(d, 'isel_fake.out', BASE)
    rc, out, kept = golden_check(d, golden, got)
    if (rc == 0) != (want_rc == 0) or (rc == 0 and got != BASE and not kept):
        bad.append('goldcmp, %s: exit %d (want %s), .got kept %s, output:\n%s'
                   % (name, rc, 'success' if want_rc == 0 else 'failure', kept, out))

# an auto-pair form that leaves "with a plan:" because of a clock stop is timeout, not lost
d = tempfile.mkdtemp(prefix='goldplan-')
rc, out = plan(d, AUTO_TIMEOUT, base=AUTO_BASE)
if rc != 1 or 'timeout' not in out or 'mvni-advsimd' not in out or 'lost' in out:
    bad.append('goldplan.py, auto-pair clock stop: exit %d (want 1), output:\n%s' % (rc, out))
golden = write(d, 'isel_fake_auto.out', AUTO_BASE)
rc, out, _ = golden_check(d, golden, AUTO_TIMEOUT)
if rc == 0:
    bad.append('goldcmp, auto-pair clock stop: exit 0 (want failure), output:\n%s' % out)
# A fatal stop can leave no summary or planned list. Never accept the truncated report.
stop = 'isel: mvni-advsimd: the search ran past 1 s on this machine'
stopped = 'ctil: <src>/src/isel/autopair.lisp:<line>: ' + stop + ': (ERROR ...)\n[exit 1]\n'
rc, out = plan(d, stopped, base=AUTO_BASE)
if rc != 1 or 'timeout' not in out or stop not in out or 'lost' in out or 'crash' in out:
    bad.append('goldplan.py, fatal clock stop: ' + out)
for accept in (False, True):
    rc, out, _ = golden_check(d, golden, stopped, accept=accept)
    with open(golden) as f:
        if rc == 0 or 'mvni-advsimd' not in out or f.read() != AUTO_BASE:
            bad.append('goldcmp, fatal clock stop: ' + out)
# a genuine loss beside a clock stop still reports both timeout and lost
d = tempfile.mkdtemp(prefix='goldplan-')
rc, out = plan(d, AUTO_TIMEOUT_AND_LOST, base=AUTO_BASE)
if rc != 1 or 'timeout' not in out or 'lost' not in out or 'sub-imm' not in out:
    bad.append('goldplan.py, auto-pair clock stop + lost: exit %d (want 1), output:\n%s' % (rc, out))

# rec differential goldens: more native + fewer fallback is a gain; fewer native, more fallback, or a moved hash fails
for label, got, want_rc, words in (
    ('rec native gain', REC_BASE.replace('native 1000', 'native 1050').replace('fallback 200', 'fallback 150'), 0,
     ['gained', 'instructions native 1000 -> 1050', 'instructions fallback 200 -> 150']),
    ('rec native loss', REC_BASE.replace('native 1000', 'native 950'), 1, ['FAIL', 'lost', 'instructions native']),
    ('rec fallback rise', REC_BASE.replace('fallback 200', 'fallback 250'), 1, ['FAIL', 'lost', 'instructions fallback']),
    ('rec hash moved', REC_BASE.replace('1122334455667788', '99AABBCCDDEEFF00'), 1, ['FAIL', 'other']),
):
    d = tempfile.mkdtemp(prefix='goldplan-')
    rc, out = plan(d, got, base=REC_BASE)
    if rc != want_rc or any(w not in out for w in words):
        bad.append('goldplan.py, %s: exit %d (want %d), output:\n%s' % (label, rc, want_rc, out))
    golden = write(d, 'rec_fake.out', REC_BASE)
    rc, out, _ = golden_check(d, golden, got)
    if (rc == 0) != (want_rc == 0):
        bad.append('goldcmp, %s: exit %d (want %s), output:\n%s' % (label, rc, want_rc, out))

# the same counts within one line, as the R5900's and the Allegrex's tests print them: a gain passes when nothing else
# of the line moved; a count that got worse is lost, another number that moved is no gain
LINE_BASE = ('blocks 300; instructions native 2000, interpreted 90 (through the step that decodes 0), interpreter calls '
             'run 700; branches 300 (native slots 250), lines dropped 14, cells emptied for a dropped block 23\n'
             'branches 60 (native slots 40)\n[exit 0]\n')
for label, got, want_rc, words in (
    ('rec line gain', LINE_BASE.replace('native 2000, interpreted 90', 'native 2010, interpreted 80')
     .replace('run 700', 'run 600').replace('slots 40', 'slots 41'), 0,
     ['instructions native 2000 -> 2010', 'interpreted 90 -> 80', 'interpreter calls run 700 -> 600',
      'native slots 40 -> 41']),
    ('rec line fewer native', LINE_BASE.replace('native 2000', 'native 1990'), 1, ['FAIL', 'lost', '2000 -> 1990']),
    ('rec line more interpreted', LINE_BASE.replace('interpreted 90', 'interpreted 91'), 1, ['FAIL', 'lost', '90 -> 91']),
    ('rec line fewer slots', LINE_BASE.replace('slots 40', 'slots 39'), 1, ['FAIL', 'lost', '40 -> 39']),
    ('rec line gain beside another number', LINE_BASE.replace('native 2000', 'native 2010').replace('dropped 14', 'dropped 15'),
     1, ['FAIL', 'other']),
):
    d = tempfile.mkdtemp(prefix='goldplan-')
    rc, out = plan(d, got, base=LINE_BASE)
    if rc != want_rc or any(w not in out for w in words):
        bad.append('goldplan.py, %s: exit %d (want %d), output:\n%s' % (label, rc, want_rc, out))

# VU1 held-register summary line: floor on VI and VF/ACC, small slack on synced calls across host CPU models
VU_BASE = "held: VI 363, VF and ACC 16; calls synced 228\n[exit 0]\n"
for label, got, want_rc, words in (
    ('vu held more vec within sync slack', VU_BASE.replace('16; calls synced 228', '41; calls synced 231'), 0,
     ['gained', 'held VF and ACC 16 -> 41', 'calls synced 228 -> 231']),
    ('vu held fewer syncs', VU_BASE.replace('228', '220'), 0, ['cheaper', 'calls synced 228 -> 220']),
    ('vu held vec below floor', VU_BASE.replace('16;', '15;'), 1, ['FAIL', 'lost', 'held VF and ACC 16 -> 15']),
    ('vu held vi below floor', VU_BASE.replace('363,', '360,'), 1, ['FAIL', 'lost', 'held VI 363 -> 360']),
    ('vu held syncs over slack', VU_BASE.replace('16; calls synced 228', '41; calls synced 239'), 1,
     ['FAIL', 'dearer', 'calls synced 228 -> 239']),
):
    d = tempfile.mkdtemp(prefix='goldplan-')
    rc, out = plan(d, got, base=VU_BASE)
    if rc != want_rc or any(w not in out for w in words):
        bad.append('goldplan.py, %s: exit %d (want %d), output:\n%s' % (label, rc, want_rc, out))
    golden = write(d, 'rec_vu1_fake.out', VU_BASE)
    rc, out, _ = golden_check(d, golden, got)
    if (rc == 0) != (want_rc == 0):
        bad.append('goldcmp, %s: exit %d (want %s), output:\n%s' % (label, rc, want_rc, out))

# a golden file that is not a plan's: any change fails, a cheaper plan too
d = tempfile.mkdtemp(prefix='goldplan-')
rc, out, _ = golden_check(d, write(d, 'lower_fake.out', BASE), BASE.replace('slw [6540]', 'slw [6289]'))
if rc == 0 or 'output differs' not in out:
    bad.append('goldcmp, lower_fake.out cheaper: exit %d (want failure), output:\n%s' % (rc, out))
# the accept switch writes the file, dearer or not
d = tempfile.mkdtemp(prefix='goldplan-')
g = write(d, 'isel_fake.out', BASE)
rc, out, _ = golden_check(d, g, BASE.replace('slw [6540]', 'slw [7000]'), accept=True)
with open(g) as f:
    if rc != 0 or 'slw [7000]' not in f.read():
        bad.append('goldcmp -DACCEPT=ON: exit %d, the file not written, output:\n%s' % (rc, out))
# nor over a golden that ended well the output of a run that stopped; a refusal's golden ([exit 1]) and a test with no
# golden yet are written
stopped = 'ctil: gen.lisp:1: no guest ISA is bound\n[exit 1]\n'
for label, was, text, written in (('a stopped run', 'a\n[exit 0]\n', 'a\n' + stopped, False),
                                  ('a run cut short', 'a\n[exit 0]\n', 'a\n', False),
                                  ('a run that ended well', 'a\n[exit 0]\n', 'b\n[exit 0]\n', True),
                                  ('a refusal', 'a\n[exit 1]\n', stopped, True), ('no golden yet', None, stopped, True)):
    d = tempfile.mkdtemp(prefix='goldplan-')
    g = os.path.join(d, 'rec_fake.out') if was is None else write(d, 'rec_fake.out', was)
    rc, out, _ = golden_check(d, g, text, accept=True)
    now = open(g).read() if os.path.exists(g) else None
    if (rc == 0) != written or now != (text if written else was) or (not written and 'not accepted' not in out):
        bad.append('goldcmp -DACCEPT=ON, %s: exit %d, output:\n%s' % (label, rc, out))

if bad:
    print('\n'.join(bad))
    sys.exit(1)
print('OK: %d golden pairs through goldplan.py and goldcmp.cmake, an exact file, the accept switch' % len(CASES))
