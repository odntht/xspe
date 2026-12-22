#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Self-test for check-machines.py's cases with a recompiler (+rec): a fault planted in src/rec or in the sample of
plans must fail the case that loads it, and say where. Each tree is this one through links but for the one file."""

import concurrent.futures
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CASE = 'gba:sw+rec'  # the smallest machine with a pair whose plans are sampled
PLANTED = '\n(in-package :rec)\n'
# name: (the file, what is put at its end or (text, what is in its place), what the check must say)
FAULTS = {
    # no entry reaches the function: ctil --check alone passes it
    'a call of an unknown function': (
        'src/rec/block.lisp',
        PLANTED + '(defun planted-function (x) (declare (type u32 x)) (planted-nowhere x))\n',
        'REC::PLANTED-NOWHERE is called in REC::PLANTED-FUNCTION, and nobody defines it',
    ),
    # the emitters' generator runs for a plan and for nothing else: with no plan sampled this passes
    'an error in what only a plan expands': (
        'src/rec/gen.lisp',
        PLANTED + '(eval-when (:compile-toplevel :load-toplevel :execute)\n  (declaim (notinline gen-emitter))\n'
        '  (defun gen-emitter (&rest args) (declare (ignore args)) (error "planted in the generator")))\n',
        'planted in the generator',
    ),
    # a sample that takes nothing must not pass for one that found nothing wrong
    'a sample with no plan': (
        'tools/ci/sample-plans.lisp',
        (':budget 20000', ':budget 1'),
        'has a plan on X86 within the sample',
    ),
}


def tree(at: Path, name: str, change):
    """ROOT at AT through links, with the file NAME changed"""
    at.mkdir()
    here, parts = ROOT, Path(name).parts
    for part in parts:
        for x in here.iterdir():
            if x.name not in (part, '.git'):
                (at / x.name).symlink_to(x)
        here, at = here / part, at / part
        if here.is_dir():
            at.mkdir()
    text = here.read_text(encoding='utf-8')
    if isinstance(change, tuple):
        if text.count(change[0]) != 1:
            raise ValueError(f'{name} has {change[0]!r} {text.count(change[0])} times, not once: this test needs a new place')
        text = text.replace(*change)
    else:
        text += change
    at.write_text(text, encoding='utf-8')


def check(ctil: str, root: Path, work: Path):
    r = subprocess.run(
        [sys.executable, str(ROOT / 'tools/ci/check-machines.py'), '--ctil', ctil, '--root', str(root), '--work-dir', str(work), CASE],
        capture_output=True, text=True, timeout=900,
    )
    return r.returncode, r.stdout + r.stderr


def main() -> int:
    if len(sys.argv) != 2:
        print('usage: test-check-recompilers.py CTIL', file=sys.stderr)
        return 2
    bad = 0
    with tempfile.TemporaryDirectory(prefix='xspe-test-check-rec-') as td:
        top = Path(td)
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            runs = {'': pool.submit(check, sys.argv[1], ROOT, top / 'work')}
            for k, (name, (file, change, _)) in enumerate(FAULTS.items()):
                tree(top / f'tree{k}', file, change)
                runs[name] = pool.submit(check, sys.argv[1], top / f'tree{k}', top / f'work{k}')
            rc, said = runs.pop('').result()
            taken = re.search(r'plans sampled: a32x86 (\d+)/', said)
            if rc != 0 or not taken or int(taken.group(1)) == 0:
                print(f'FAIL: {CASE} without a fault: exit {rc}\n{said}')
                bad += 1
            for name, run in runs.items():
                rc, said = run.result()
                if rc != 1 or FAULTS[name][2] not in said:
                    print(f'FAIL: {name}: exit {rc}, wanted {FAULTS[name][2]!r}\n{said}')
                    bad += 1
    print(f'test-check-recompilers: {len(FAULTS) + 1 - bad} of {len(FAULTS) + 1} pass')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
