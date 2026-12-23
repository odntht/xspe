#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""tools/ci/check-weakenings.py on small trees (test ci_check_weakenings)."""
import importlib.util
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True  # the source tree stays as it is
spec = importlib.util.spec_from_file_location('cw', str(Path(__file__).resolve().parent / 'check-weakenings.py'))
cw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cw)

FORM = '(in-package :isa.a)\n(defweakening a-flag\n  :what (:field a flag) :when :always\n  :page "The flag")\n(defun f () 0)\n'
PAGE = '# Page\n\n## The flag\n\n**Weakening.** `a-flag`, always: HLE.\n'
CASES = [
    ('both', FORM, PAGE, []),
    ('no section', FORM, '# Page\n', ['src/isa/a.lisp:2: a-flag has no']),
    ('another section', FORM, PAGE.replace('## The flag', '## Flags'), ['src/isa/a.lisp:2: a-flag names the section "The flag"']),
    ('always unsaid', FORM, PAGE.replace(', always', ''), ['src/isa/a.lisp:2: a-flag has no condition']),
    ('always said of a condition', FORM.replace(':always', ':uncontended'), PAGE, ['src/isa/a.lisp:2: a-flag has a condition']),
    ('no declaration', '(in-package :isa.a)\n', PAGE, ['docs/relaxations.md:5: a-flag is declared nowhere']),
]
bad = 0
for what, form, page, want in CASES:
    with tempfile.TemporaryDirectory() as t:
        root = Path(t)
        for rel, text in (('src/isa/a.lisp', form), ('docs/relaxations.md', page)):
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            (root / rel).write_text(text, encoding='utf-8')
        got = cw.check(root)[0]
    if len(got) != len(want) or any(not g.startswith(w) for g, w in zip(got, want)):
        bad += 1
        print(f'FAIL {what}: want {want}, got {got}')
print('OK' if not bad else f'{bad} failures')
sys.exit(1 if bad else 0)
