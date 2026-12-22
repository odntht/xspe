#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""switches.py LISTING FUNCTION=N...: of a listing by llvm-objdump -d --no-show-raw-insn of an x86-64 object by cbcaot, the jumps
by a table in each FUNCTION: there must be N, one for each tree of compares that has one (tools/cbcaot/switch.lisp)."""
import re
import sys


def main():
    want = dict(a.split('=') for a in sys.argv[2:])
    have, name, before = {}, None, []
    for line in open(sys.argv[1]):
        head = re.match(r'[0-9a-f]+ <(.+)>:$', line)
        if head:
            name = head[1].removesuffix('.cbc')
            have[name] = 0
            continue
        insn = re.match(r'\s*[0-9a-f]+:\s+(\S+)', line)
        if not insn:
            continue
        # the entry's load and the table's place added to it: an entry's own bytes can read as a jump too
        if name and insn[1] == 'jmpq' and '*%r' in line and before[-2:] == ['movslq', 'addq']:
            have[name] += 1
        before.append(insn[1])
    bad = [f'{f}: {have.get(f, "no such function,")} jumps by a table, not {n}' for f, n in want.items() if have.get(f) != int(n)]
    print('\n'.join(bad))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
