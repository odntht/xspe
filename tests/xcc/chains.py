#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""chains.py LISTING FUNCTION...: of a listing by llvm-objdump -d --no-show-raw-insn of an object by cbcaot, each jump (jmp)
forward in one of the FUNCTIONs to a place that no other jump or branch of it goes to and nothing runs on into: the block
there could stand right behind the jump, which then goes (src/rec/aot.lisp, aot-after). And each jump, either way, to a return
of at most four instructions: that is written again where the jump stood (aot-short-end-p, which counts six words; some of them
are no instruction). There must be none of the two."""
import re
import sys

ENDS = ('jmp', 'jmpq', 'ret', 'retq', 'int3', 'ud2')


def functions(text):
    name, body = None, []
    for line in text.splitlines():
        head = re.match(r'[0-9a-f]+ <(.+)>:$', line)
        if head:
            if name:
                yield name, body
            name, body = head[1], []
            continue
        insn = re.match(r'\s*([0-9a-f]+):\s+(\S+)\s*(.*)$', line)
        if insn and name:
            body.append((int(insn[1], 16), insn[2], insn[3]))
    if name:
        yield name, body


SHORT = 4


def jumps(body):
    at = {a: i for i, (a, _, _) in enumerate(body)}
    goal = [None] * len(body)
    ways = [0] * len(body)
    for i, (_, op, args) in enumerate(body):
        m = re.match(r'(?:0x)?([0-9a-f]+)\b', args) if op.startswith('j') else None
        if m and int(m[1], 16) in at:
            goal[i] = at[int(m[1], 16)]
            ways[goal[i]] += 1
    for i, (a, op, _) in enumerate(body):
        g = goal[i]
        if not op.startswith('jmp') or g is None:
            continue
        if g > i and ways[g] == 1 and body[g - 1][1] in ENDS:
            yield a, body[g][0], 'where nothing else does'
        for _, end, _ in body[g:g + SHORT]:
            if end.startswith('ret'):
                yield a, body[g][0], 'a short return'
            if end.startswith(('ret', 'j', 'call')):
                break


def main():
    bad, want = 0, {f'{name}.cbc' for name in sys.argv[2:]}
    for name, body in functions(open(sys.argv[1]).read()):
        if name not in want:
            continue
        want.remove(name)
        for a, to, why in jumps(body):
            bad += 1
            print(f'{name}: the jump at {a:x} goes to {to:x}, {why}')
    for name in sorted(want):
        print(f'the listing has no function {name}')
    return 1 if bad or want else 0


if __name__ == '__main__':
    sys.exit(main())
