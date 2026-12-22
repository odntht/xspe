#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Self-test for tools/ci/check-reads.py: a small tree that reads, then one planted fault at a time."""

import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

TREE = {
    # b uses a, and comes before it in the tree's order; c's name is exported by a form of its file
    'src/a/b.lisp': '(defpackage :b (:use :cl :a) (:import-from :a #:inner) (:export #:twice))\n(in-package :b)\n(defun twice (x) (a:once (a:once x)))\n',
    'src/z/a.lisp': '(defpackage :a (:use :cl) (:export #:once))\n(in-package :a)\n'
    '(defun once (x)\n  "a text with ( and ; and\n(a line that begins as a form does"\n  (list x #\\( #\\; \'|a (b| "\\"(")) ; a (comment\n'
    '#| (((\n#| nested |# ( |#\n(defconstant +wide+ #.(* 2 +nobody-knows+))\n',
    'src/z/c.lisp': "(in-package :a)\n(export '(later))\n(defun later () 1)\n(in-package :b)\n(defun f () (a:later))\n",
    'tools/t.lisp': '(in-package :b)\n(defun g () (b::unseen))\n',
}
# what is planted: (file, the text, what is in its place, what the check must say)
FAULTS = (
    ('src/z/a.lisp', "(list x #\\(", "(list (x #\\(", 'src/z/a.lisp:3: a form that does not close'),
    ('src/z/a.lisp', '"\\"("))', '"\\"(")))', 'src/z/a.lisp:6: one closing parenthesis too many'),
    ('src/z/c.lisp', '(a:later)', '(nosuch:later)', 'src/z/c.lisp:5: there is no package named NOSUCH'),
    ('src/z/c.lisp', "'(later)", "'(other)", 'src/z/c.lisp:5: symbol LATER is not external in package A'),
    ('tools/t.lisp', '(in-package :b)', '(in-package :nosuch)', 'there is no package named NOSUCH'),
    ('tools/t.lisp', '(b::unseen))', '"no end))', 'tools/t.lisp:'),
)


def check(ctil: str, root: Path):
    r = subprocess.run(
        [sys.executable, str(ROOT / 'tools/ci/check-reads.py'), '--ctil', ctil, '--root', str(root), '--jobs', '2'],
        capture_output=True, text=True, timeout=120,
    )
    return r.returncode, r.stdout + r.stderr


def main() -> int:
    if len(sys.argv) != 2:
        print('usage: test-check-reads.py CTIL', file=sys.stderr)
        return 2
    bad = 0
    with tempfile.TemporaryDirectory(prefix='xspe-test-check-reads-') as td:
        root = Path(td)
        (root / 'tools/ci').mkdir(parents=True)
        (root / 'tools/ci/reads.lisp').write_text((ROOT / 'tools/ci/reads.lisp').read_text(encoding='utf-8'), encoding='utf-8')

        def write(tree):
            for name, text in tree.items():
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text(text, encoding='utf-8')

        write(TREE)
        rc, said = check(sys.argv[1], root)
        if rc != 0 or '0 that do not read' not in said:
            print(f'FAIL: the tree without a fault: exit {rc}\n{said}')
            bad += 1
        for name, text, planted, want in FAULTS:
            assert TREE[name].count(text) == 1, (name, text)
            write({**TREE, name: TREE[name].replace(text, planted)})
            rc, said = check(sys.argv[1], root)
            if rc != 1 or want not in said or '1 that do not read' not in said:
                print(f'FAIL: {name} with {planted!r}: exit {rc}, wanted {want!r}\n{said}')
                bad += 1
        # two bad files: both are named in one run
        write({**TREE, 'src/a/b.lisp': TREE['src/a/b.lisp'] + ')\n', 'tools/t.lisp': TREE['tools/t.lisp'] + '(a\n'})
        rc, said = check(sys.argv[1], root)
        if rc != 1 or 'src/a/b.lisp:4: one closing' not in said or 'tools/t.lisp:3: a form' not in said:
            print(f'FAIL: two bad files: exit {rc}\n{said}')
            bad += 1
    print(f'test-check-reads: {len(FAULTS) + 2 - bad} of {len(FAULTS) + 2} pass')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
