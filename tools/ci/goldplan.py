#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""goldplan.py - the one-sided comparison of a plan golden file (isel_*, rec_*; tests/goldcmp.cmake).

  goldplan.py WANT GOT

WANT is the checked-in golden file, GOT what the test printed. Every line that moved is classified:

  fails   lost     a plan, a variant of a plan or a proof that WANT has and GOT has not (an instruction that leaves
                   an auto pair's "with a plan:" list or joins a "not covered:" list, a priced record gone, a proved
                   line no longer proved, a count of plans or proofs that went down, `N of M instructions covered`
                   too)
          dearer   a priced record or variant (`name [price]`, `...: cost N`, `bytes addr N hash`, an e-graph's
                   `cheaper: name A < B, proved` priced A) whose price went up
          refuted  a proof refuted that was not (a claim marked "(false" or "(not proved" is expected to be refuted)
          crash    the exit status changed
          timeout  a new line that says "timed out", and any form a "timed out" line names that left "with a plan:"
                   (machine-local: run the test again on an unloaded machine)
          other    a moved line none of the above reads: compared exactly, as before
  passes  cheaper, equal (the same price, another plan or text of a record), gained (a new plan, variant or proof)

Exit 0 when nothing fails, printing the improvements (counts and lines); 1 when something fails, printing what;
2 on a refused argument."""

import difflib
import re
import sys

RECORD = re.compile(r'^(\S.*?) \[(\d+|NIL)\]')
COST = re.compile(r'^(\S.*?): cost (\d+)\b')
BYTES = re.compile(r'^bytes (\S+) (\d+) (\S+)$')
STATUS = re.compile(r'^(\S.*?): (proved|refuted|unknown|unsupported)\b')
COUNTS = re.compile(r'(\d+) coverings, (\d+) proved, (\d+) refuted, (\d+) unknown, (\d+) unsupported')
AUTO = re.compile(r'^(.*?): (\d+) of (\d+) instructions .*with a proved plan')
NATIVE = re.compile(r'^(\S+): (\d+) instructions, (\d+) with native code')
COVERED = re.compile(r'^(.*?), (\d+) covered$')
SAMPLED = re.compile(r'(\d+) variants, (\d+) fail a sample')
PRICE = re.compile(r'^(\S.*?)=(\d+|NIL)$')
# the e-graph's plan cheaper than the tree cover's (isel_egraph): priced by the e-graph's, A; the tree's, B, may move
EGRAPH = re.compile(r'^(cheaper: \S+) (\d+) < \d+, proved$')
INSNS_COVERED = re.compile(r'^(.*?): (\d+) of (\d+) instructions covered$')
# rec differential tests: separate native and fallback counts (higher native, lower fallback = coverage gain)
REC_NATIVE = re.compile(r'^instructions native (\d+)$')
REC_FALLBACK = re.compile(r'^instructions fallback (\d+)$')
# the same counts in one line with others (rec_r5900_ps2, rec_allegrex_psp), and the native delay slots: (what, its
# number, more is better); every other number of the line has to stay
REC_LINE = tuple((what, re.compile(rx), up) for what, rx, up in (
    ('instructions native', r'(?<=\binstructions native )\d+(?=, interpreted )', True),
    ('interpreted', r'(?<=, interpreted )\d+', False),
    ('interpreter calls run', r'(?<=\binterpreter calls run )\d+', False),
    ('native slots', r'(?<=\(native slots )\d+(?=\))', True)))
# VU1 differential test: held register counts and synced bare calls move across host CPU models (e.g. znver4 vs znver5)
REC_HELD = re.compile(r'^held: VI (\d+), VF and ACC (\d+); calls synced (\d+)$')
REC_HELD_SYNC_SLACK = 8
CLOCK_STOP = re.compile(r'isel: (.+?): the search ran past \d+ s on this machine')
TIMEOUT = re.compile(r'timed out', re.I)
TIMEOUT_LINE = re.compile(r'^\s+\d+\s+.*timed out.*:\s*(.+)$', re.I)
# the lists of the instructions with no plan
NOT_PLANNED = ('not covered:', 'not native:')
# lines that only count what the host or the run holds: informational, never a plan
INFO = (re.compile(r'^\S+ tiles: \d+'), re.compile(r'^lane tiles of \d+ bits: \d+$'),
        re.compile(r'^forms of the plans:'))
FAILS = ('lost', 'dearer', 'refuted', 'crash', 'timeout', 'other')
PASSES = ('cheaper', 'gained', 'equal')
EXPECTED_FALSE = ('(false', '(not proved')


def priced(line):
    """the match of LINE as a priced record (group 1 its name, group 2 its price), or None"""
    return RECORD.match(line) or COST.match(line) or PRICE.match(line) or EGRAPH.match(line)


def section(line):
    """the key of the section a record is in: its header with the numbers taken out"""
    return re.sub(r'\d+', '#', line)


def balanced(text):
    """the parenthesized expression TEXT starts with, or ''"""
    depth = 0
    for i, c in enumerate(text):
        depth += c == '('
        depth -= c == ')'
        if depth == 0:
            return text[:i + 1] if i else ''
    return ''


def variant(line, m):
    """a priced record's variant: what it writes and the guard it holds under"""
    rest = line[m.end():]
    target = balanced(rest.lstrip()) if rest.startswith(' (') else ''
    k = rest.rfind(' when ')
    guard = re.sub(r' verified \d+/\d+$', '', rest[k + 6:]) if k >= 0 else ''
    return (target, guard)


def records(lines):
    """(section, name) -> [(variant, price), ...] of the priced records, in order; a NIL price as None"""
    out, head = {}, ''
    for l in lines:
        m = priced(l)
        if m:
            p = None if m.group(2) == 'NIL' else int(m.group(2))
            out.setdefault((head, m.group(1)), []).append((variant(l, m), p))
        elif l and not l[0].isspace() and not STATUS.match(l):
            head = section(l)
    return out


def pair_variants(a, b):
    """the variants of A and B paired: the same write and guard first, in order, then what is left by place;
    -> [(price or 'absent', price or 'absent'), ...]"""
    left_a, left_b, pairs = list(a), list(b), []
    for va in a:
        for vb in left_b:
            if vb[0] == va[0]:
                pairs.append((va[1], vb[1]))
                left_b.remove(vb)
                left_a.remove(va)
                break
    for i in range(max(len(left_a), len(left_b))):
        pairs.append((left_a[i][1] if i < len(left_a) else 'absent', left_b[i][1] if i < len(left_b) else 'absent'))
    return pairs


def names_after(lines, head):
    s = set()
    for l in lines:
        if l.startswith(head):
            s |= set(l[len(head):].split())
    return s


def timed_out_names(lines):
    """the form names an auto pair's "timed out" refusal lines of LINES list"""
    s = set()
    for l in lines:
        m = TIMEOUT_LINE.match(l)
        if m:
            s |= set(m.group(1).split())
    return s


def statuses(lines):
    out = {}
    for l in lines:
        if priced(l):
            continue
        m = STATUS.match(l)
        if m:
            out.setdefault(m.group(1), (m.group(2), l))
    return out


def counted(lines, rx, groups):
    """the numbers GROUPS of every line RX matches, keyed by the line with its numbers taken out"""
    out = {}
    for l in lines:
        m = rx.search(l)
        if m:
            out[section(l)] = (tuple(int(m.group(g)) for g in groups), l)
    return out


def rec_lines(lines):
    """{a line with REC_LINE's numbers taken out: (those numbers by what they count, the line)}"""
    out = {}
    for l in lines:
        found = [(what, rx.search(l)) for what, rx, up in REC_LINE]
        if any(m for what, m in found):
            key = l
            for what, rx, up in REC_LINE:
                key = rx.sub('*', key)
            out[key] = ({what: int(m.group(0)) for what, m in found if m}, l)
    return out


def classify(want, got):
    """-> {kind: [line, ...]} of the moved lines of WANT against GOT"""
    r = {k: [] for k in FAILS + PASSES}
    wl, gl = want.splitlines(), got.splitlines()
    sm = difflib.SequenceMatcher(None, wl, gl, autojunk=False)
    gone = [l for t, i1, i2, j1, j2 in sm.get_opcodes() if t != 'equal' for l in wl[i1:i2]]
    new = [l for t, i1, i2, j1, j2 in sm.get_opcodes() if t != 'equal' for l in gl[j1:j2]]
    if not gone and not new:
        return r
    # A fatal worker stop truncates the report. The missing suffix says nothing about coverage.
    for line in new:
        stop = CLOCK_STOP.search(line)
        if stop:
            r['timeout'].append(stop.group(0))
            return r
    read = set()          # the moved lines a rule below has read

    # the exit status
    we = [l for l in wl if l.startswith('[exit ')]
    ge = [l for l in gl if l.startswith('[exit ')]
    if we != ge:
        r['crash'].append('%s -> %s' % (' '.join(we) or 'none', ' '.join(ge) or 'none'))
    read |= {l for l in gone + new if l.startswith('[exit ')}

    # a new line the clock stopped
    for l in new:
        if TIMEOUT.search(l):
            r['timeout'].append(l)
            read.add(l)

    # an auto pair's planned instructions, and the lists of what is not covered
    timed_out = timed_out_names(gl)
    wp, gp = names_after(wl, 'with a plan:'), names_after(gl, 'with a plan:')
    auto = bool(wp or gp)
    for n in sorted(wp - gp):
        if n in timed_out:
            r['timeout'].append('%s: timed out, left "with a plan:"' % n)
        else:
            r['lost'].append('%s: no longer in "with a plan:"' % n)
    for n in sorted(gp - wp):
        r['gained'].append('%s: planned' % n)
    for head in NOT_PLANNED:
        wn, gn = names_after(wl, head), names_after(gl, head)
        for n in sorted(gn - wn):
            if n in timed_out:
                r['timeout'].append('%s: timed out, now in "%s"' % (n, head))
            else:
                r['lost'].append('%s: now in "%s"' % (n, head))
        for n in sorted(wn - gn):
            r['gained'].append('%s: no longer in "%s"' % (n, head))
    for l in gone + new:
        if l.startswith('with a plan:') or any(l.startswith(h) for h in NOT_PLANNED):
            read.add(l)
        # an auto pair's refusals by reason: the planned list above says what was lost or gained
        if auto and re.match(r'^  \d+ [^:]+:', l):
            read.add(l)

    # the counts of plans and proofs
    timed_lost = (wp - gp) & timed_out
    for rx, groups, what in ((COUNTS, (2,), 'proved'), (COUNTS, (3,), 'refuted'), (AUTO, (2,), 'planned'),
                             (NATIVE, (3,), 'with native code'), (COVERED, (2,), 'covered'),
                             (INSNS_COVERED, (2,), 'instructions covered'),
                             (REC_NATIVE, (1,), 'instructions native'),
                             (REC_FALLBACK, (1,), 'instructions fallback'),
                             (SAMPLED, (1,), 'variants'), (SAMPLED, (2,), 'fail a sample')):
        a, b = counted(wl, rx, groups), counted(gl, rx, groups)
        for k in sorted(set(a) & set(b)):
            (na, _), (nb, lb) = a[k], b[k]
            if na == nb:
                continue
            rising_refuted = what in ('refuted', 'fail a sample')
            lower_better = what == 'instructions fallback'
            worse = nb > na if (rising_refuted or lower_better) else nb < na
            line = '%s %d -> %d: %s' % (what, na[0], nb[0], lb)
            if worse:
                if what == 'planned' and (na[0] - nb[0]) <= len(timed_lost):
                    r['timeout'].append(line)
                else:
                    r['refuted' if rising_refuted else 'lost'].append(line)
            else:
                r['equal' if rising_refuted else 'gained'].append(line)
        read |= {l for l in gone + new if rx.search(l)}

    # those counts within one line: read only where nothing else of the line moved
    ra, rb = rec_lines(wl), rec_lines(gl)
    for k in sorted(set(ra) & set(rb)):
        (na, la), (nb, lb) = ra[k], rb[k]
        if la == lb:
            continue
        for what, rx, up in REC_LINE:
            if what in na and na[what] != nb[what]:
                r['gained' if (nb[what] > na[what]) == up else 'lost'].append(
                    '%s %d -> %d: %s' % (what, na[what], nb[what], lb))
        read |= {la, lb}

    # VU1 held registers and synced bare calls: floor on VI and VF/ACC, small slack on extra syncs when more
    # vectors stay live across host CPU models
    ha, hb = counted(wl, REC_HELD, (1, 2, 3)), counted(gl, REC_HELD, (1, 2, 3))
    for k in sorted(set(ha) & set(hb)):
        (wa, _), (wb, lb) = ha[k], hb[k]
        if wa == wb:
            continue
        vi_a, vec_a, sync_a = wa
        vi_b, vec_b, sync_b = wb
        if vi_b < vi_a:
            r['lost'].append('held VI %d -> %d: %s' % (vi_a, vi_b, lb))
        elif vi_b > vi_a:
            r['gained'].append('held VI %d -> %d: %s' % (vi_a, vi_b, lb))
        if vec_b < vec_a:
            r['lost'].append('held VF and ACC %d -> %d: %s' % (vec_a, vec_b, lb))
        elif vec_b > vec_a:
            r['gained'].append('held VF and ACC %d -> %d: %s' % (vec_a, vec_b, lb))
        if sync_b > sync_a + REC_HELD_SYNC_SLACK:
            r['dearer'].append('calls synced %d -> %d: %s' % (sync_a, sync_b, lb))
        elif sync_b < sync_a:
            r['cheaper'].append('calls synced %d -> %d: %s' % (sync_a, sync_b, lb))
        elif sync_b > sync_a:
            r['equal'].append('calls synced %d -> %d (within +%d): %s' % (sync_a, sync_b, REC_HELD_SYNC_SLACK, lb))
    read |= {l for l in gone + new if REC_HELD.search(l)}

    # priced records, by section and name, each variant against the one in its place
    wr, gr = records(wl), records(gl)
    moved_keys = set()
    for l in gone + new:
        m = priced(l)
        if m:
            read.add(l)
    for key in set(wr) | set(gr):
        a, b = wr.get(key, []), gr.get(key, [])
        if a == b:
            continue
        moved_keys.add(key)
        name = key[1]
        for x, y in pair_variants(a, b):
            line = '%s [%s] -> [%s]' % (name, 'NIL' if x is None else x, 'NIL' if y is None else y)
            if x == 'absent' or (x is None and y not in ('absent', None)):
                r['gained'].append(line)
            elif y == 'absent' or (y is None and x is not None):
                r['lost'].append(line)
            elif x is None and y is None:
                continue
            elif y > x:
                r['dearer'].append(line)
            elif y < x:
                r['cheaper'].append(line)
    # a record's moved plan text under an unchanged price: its lines are read with it
    for t, i1, i2, j1, j2 in sm.get_opcodes():
        if t == 'equal':
            continue
        for lines, lo, hi in ((wl, i1, i2), (gl, j1, j2)):
            for i in range(lo, hi):
                if lines[i][:1].isspace():
                    k = i - 1
                    while k >= 0 and lines[k][:1].isspace():
                        k -= 1
                    if k >= 0 and priced(lines[k]):
                        read.add(lines[i])
    moved_names = {priced(l).group(1) for l in gone + new if priced(l)}
    for key in sorted(set(wr) & set(gr)):
        if key not in moved_keys and key[1] in moved_names:
            r['equal'].append('%s [%s]: another plan, the same price'
                              % (key[1], '+'.join('NIL' if v[1] is None else str(v[1]) for v in wr[key])))

    # bytes records, in their places
    for t, i1, i2, j1, j2 in sm.get_opcodes():
        if t != 'replace' or i2 - i1 != j2 - j1:
            continue
        for x, y in zip(wl[i1:i2], gl[j1:j2]):
            mx, my = BYTES.match(x), BYTES.match(y)
            if mx and my and mx.group(1) == my.group(1):
                a, b = int(mx.group(2)), int(my.group(2))
                k = 'dearer' if b > a else 'cheaper' if b < a else 'equal'
                r[k].append('bytes %s %d -> %d' % (mx.group(1), a, b))
                read |= {x, y}

    # proofs by their claims
    ws_, gs_ = statuses(wl), statuses(gl)
    for k in sorted(set(ws_) | set(gs_)):
        (a, la), (b, lb) = ws_.get(k, (None, None)), gs_.get(k, (None, None))
        if a == b:
            if la != lb:
                r['equal'].append('%s: %s, another text' % (k, a))
            continue
        false_claim = any(e in k for e in EXPECTED_FALSE)
        line = '%s: %s -> %s' % (k, a or 'absent', b or 'absent')
        if b == 'refuted' and not false_claim:
            r['refuted'].append(line)
        elif a == 'proved' and b != 'proved':
            r['lost'].append(line)
        elif b == 'proved' or (b == 'refuted' and false_claim):
            r['gained'].append(line)
        elif b is None:
            r['lost' if a in ('proved',) else 'equal'].append(line)
        else:
            r['equal'].append(line)
    for l in gone + new:
        m = STATUS.match(l)
        if m and not priced(l):
            read.add(l)

    # what only counts the host's tiles or lists the forms used
    for l in gone + new:
        if any(rx.match(l) for rx in INFO):
            read.add(l)

    for l in gone:
        if l not in read:
            r['other'].append('- ' + l)
    for l in new:
        if l not in read:
            r['other'].append('+ ' + l)
    return r


def report(r, out=sys.stdout, most=40, moved=True):
    if not moved:
        out.write('goldplan: pass (the same)\n')
        return 0
    bad = [k for k in FAILS if r[k]]
    counts = ', '.join('%s %d' % (k, len(r[k])) for k in FAILS + PASSES if r[k])
    out.write('goldplan: %s (%s)\n' % ('FAIL' if bad else 'pass, the golden file is stale: accept it',
                                       counts or 'only lines that count the host\'s tiles or forms moved'))
    for k in (bad or PASSES):
        for line in r[k][:most]:
            out.write('  %-8s %s\n' % (k, line[:240]))
        if len(r[k]) > most:
            out.write('  %-8s ... %d more\n' % (k, len(r[k]) - most))
    return 1 if bad else 0


def main(argv):
    if len(argv) != 3:
        sys.stderr.write('goldplan.py: usage: goldplan.py WANT GOT (given %d arguments)\n' % (len(argv) - 1))
        return 2
    with open(argv[1], encoding='utf-8', errors='replace') as f:
        want = f.read()
    with open(argv[2], encoding='utf-8', errors='replace') as f:
        got = f.read()
    return report(classify(want, got), moved=want != got)


if __name__ == '__main__':
    sys.exit(main(sys.argv))
