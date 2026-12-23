#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""check-weakenings.py [--root DIR]: each weakening declared in src/ (DEFWEAKENING, src/core/weaken.lisp) has the section of
docs/relaxations.md that its :page names, that section names it ("**Weakening.** `name`"), and the page names no other. One
without a condition (:when :always) says so there: "**Weakening.** `name`, always"."""
import argparse
import re
import sys
from pathlib import Path

FORM_RE = re.compile(r'^\(defweakening\s+([^\s()]+)(.*?)(?=^\()', re.M | re.S)


def check(root):
    lines, declared = [], {}
    for path in sorted((root / 'src').rglob('*.lisp')):
        text = path.read_text(encoding='utf-8', errors='replace')
        if '(defweakening ' not in text:
            continue
        for m in FORM_RE.finditer(text + '\n('):
            page = re.search(r':page\s+"([^"]*)"', m[2])
            declared[m[1].lower()] = (path.relative_to(root).as_posix(), text.count('\n', 0, m.start()) + 1, page and page[1],
                                      bool(re.search(r':when\s+:always\b', m[2])))
    page = root / 'docs/relaxations.md'
    named, title = {}, None
    for n, line in enumerate(page.read_text(encoding='utf-8').splitlines(), 1):
        if line.startswith('## '):
            title = line[3:].strip()
        m = re.match(r'\*\*Weakening\.\*\* `([^`]+)`(, always\b)?', line)
        if m:
            named[m[1].lower()] = (n, title, bool(m[2]))
    for name, (rel, n, want, always) in sorted(declared.items()):
        have = named.get(name)
        if have is None:
            lines.append(f'{rel}:{n}: {name} has no "**Weakening.** `{name}`" in docs/relaxations.md')
        elif have[1] != want:
            lines.append(f'{rel}:{n}: {name} names the section "{want}", docs/relaxations.md:{have[0]} has it in "{have[1]}"')
        elif have[2] != always:
            lines.append(f'{rel}:{n}: {name} {"has no condition (:always)" if always else "has a condition"}, and '
                         f'docs/relaxations.md:{have[0]} {"does not say" if always else "says"} "always" after its name')
    for name, (n, *_) in sorted(named.items()):
        if name not in declared:
            lines.append(f'docs/relaxations.md:{n}: {name} is declared nowhere in src/')
    return lines, len(declared)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split(':')[0])
    ap.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[2])
    lines, n = check(ap.parse_args().root.resolve())
    print('\n'.join(lines) if lines else f'OK: {n} weakenings, each on its page')
    return 1 if lines else 0


if __name__ == '__main__':
    sys.exit(main())
