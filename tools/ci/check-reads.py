#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""check-reads.py - every Lisp file of the tree through ctil's reader: the floor under check-machines.py.

check-machines.py loads whole machines, and most files are in none of its cases: other hosts and machines, the
tools. This reads each .lisp file of src, tools and cmake with ctil's own reader and evaluates none of it, some
seconds for the whole tree. It finds a parenthesis or a string that does not close, one parenthesis too many, a
package that no file makes, and a name read as PACKAGE:NAME that the package does not export. It does not find an
unknown call, a macro that refuses its form or a wrong type: that is a load's work.

The packages come first: every (defpackage ...) of the tree, those it uses before it, then the (export '(...)) forms.
Names that a macro exports as it expands are not in the text: MACRO_EXPORTS says how they begin.
Not read: tests/, whose stand-ins make packages of the same names, and which has files that must not read.
"""

import argparse
import concurrent.futures
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PLACES = ('src', 'tools', 'cmake')
MOST = 40  # bad files a run names: each costs another run of the files after it
# (package, how the name begins): exported by a macro as it expands, not by a form of the text
MACRO_EXPORTS = (
    ('CORE', 'GFX-'),  # src/core/gfx: define-gfx's names
    ('ISEL', 'MXGFX-'),  # src/isel/mxgfx.lisp
    ('ISEL', 'SM86SPV-'),  # the Switch 2's shader translator, and its structures
    ('ISEL', 'MAKE-SM86SPV-'),
)

IN_PACKAGE = re.compile(rb'^[ \t]*\(in-package\s+[:#"]*([^\s)"]+)', re.M | re.I)
DEFPACKAGE = re.compile(rb'^[ \t]*(\((?:cl:)?defpackage\s+([^\s()]+))', re.M | re.I)
EXPORT = re.compile(rb"\(export\s+'(?=\()", re.I)
EXPORT_TO = re.compile(rb'\s+[:\'"#]+([^\s()"]+)', re.I)
COMMENT = re.compile(r';.*')


def name_of(text: str) -> str:
    return text.strip('#:"\'').upper()


def tokens(b: bytes, at: int):
    """(position, b'(' or b')') of B from AT on, those in strings, comments, |names| and characters left out"""
    n = len(b)
    while at < n:
        c = b[at : at + 1]
        if c in (b'(', b')'):
            yield at, c
        elif c in (b'"', b'|') and b[at : at + 2] != b'|#':
            at += 1
            while at < n and b[at : at + 1] != c:
                at += 2 if b[at : at + 1] == b'\\' else 1
        elif c == b';':
            at = b.find(b'\n', at)
            if at < 0:
                return
        elif c == b'\\':
            at += 1
        elif b[at : at + 2] == b'#|':
            depth, at = 1, at + 2
            while at < n and depth:
                two = b[at : at + 2]
                step = {b'#|': 1, b'|#': -1}.get(two, 0)
                depth, at = depth + step, at + (2 if step else 1)
            continue
        at += 1


def form_end(b: bytes, at: int) -> int:
    """past the form that begins with the parenthesis at AT; the end of B when it does not close"""
    depth = 0
    for i, c in tokens(b, at):
        depth += 1 if c == b'(' else -1
        if depth == 0:
            return i + 1
    return len(b)


def unclosed(b: bytes, start: int):
    """the line of the form in column 1 that does not close before the next one in column 1, else None"""
    depth, began = 0, None
    for i, c in tokens(b, start):
        if c == b'(':
            if i == start or b[i - 1 : i] == b'\n':
                if depth > 0:
                    return b.count(b'\n', 0, began) + 1
                began = i
            depth += 1
        else:
            depth -= 1
    return b.count(b'\n', 0, began) + 1 if depth > 0 and began is not None else None


def lisp_files(root: Path):
    r = subprocess.run(['git', '-C', str(root), 'ls-files', '-co', '--exclude-standard', '--', *PLACES], capture_output=True, text=True)
    names = r.stdout.splitlines() if r.returncode == 0 else [str(p.relative_to(root)) for d in PLACES for p in (root / d).rglob('*')]
    return sorted(n for n in names if n.endswith('.lisp') and (root / n).is_file())


def packages_text(texts):
    """the Lisp that makes every package of TEXTS ({file: bytes}), and exports what their (export '(...)) forms do"""
    made = {}
    for b in texts.values():
        for m in DEFPACKAGE.finditer(b):
            form = b[m.start(1) : form_end(b, m.start(1))].decode('utf-8', 'replace')
            plain = COMMENT.sub('', form)
            uses = [name_of(x) for g in re.findall(r'\(:use\b([^)]*)\)', plain, re.I) for x in g.split()]
            imports = [
                (name_of(p), [name_of(x) for x in names.split()])
                for p, names in re.findall(r'\(:(?:shadowing-)?import-from\s+([^\s()]+)([^()]*)\)', plain, re.I)
            ]
            made.setdefault(name_of(m.group(2).decode()), []).append((form, uses, imports))
    out, seen = [], set()

    def make(name):
        if name in seen or name not in made:
            return
        seen.add(name)
        for _, uses, imports in made[name]:
            for other in [*uses, *(p for p, _ in imports)]:
                make(other)
        for form, _, imports in made[name]:
            # a name taken from another package is there by then in a load: a file before makes it
            out.extend(f'(intern "{x}" "{p}")' for p, names in imports for x in names)
            out.append(form)

    for name in made:
        make(name)
    for b in texts.values():
        for m in EXPORT.finditer(b):
            end = form_end(b, m.end())
            names = b[m.end() : end].decode('utf-8', 'replace')
            to = EXPORT_TO.match(b[end : end + 80])
            before = [x for x in IN_PACKAGE.finditer(b, 0, m.start())]
            package = name_of((to.group(1) if to else before[-1].group(1) if before else b'CL-USER').decode())
            if package in made and not re.search(r'[`,@]', names):
                out.append(f'(export \'{names} "{package}")')
    exported = {}
    for package, begins in MACRO_EXPORTS:
        of = re.compile(rb'(?<![\w:.*+-])%s:(%s[^\s():;"\'`,|]*)' % (re.escape(package).encode(), re.escape(begins).encode()), re.I)
        for b in texts.values():
            for x in of.findall(b):
                exported[package, x.decode().upper()] = True
    out.extend(f'(export (intern "{x}" "{p}") "{p}")' for p, x in exported)
    return '\n'.join(out) + '\n'


def units_of(name: str, b: bytes):
    """(file, start, end, package, has a #.) of each stretch of B in one package; one package: the whole file"""
    at = [(m.start(), name_of(m.group(1).decode())) for m in IN_PACKAGE.finditer(b)]
    timed = b'#.' in b
    if len(at) <= 1:
        return [(name, 0, 0, at[0][1] if at else 'CL-USER', timed)] if b.strip() else []
    at = ([(0, 'CL-USER')] if b[: at[0][0]].strip() else []) + at
    return [(name, s, at[k + 1][0] if k + 1 < len(at) else len(b), p, timed) for k, (s, p) in enumerate(at)]


def read_units(ctil: Path, root: Path, work: Path, k: int, units, texts, timeout: int):
    """[(file, line or 0, what)] of UNITS that do not read"""
    bad = []
    while units:
        last = work / f'units{k}.lisp'
        lines = ['(in-package :cl-user)']
        for i, (f, start, end, package, timed) in enumerate(units):
            lines.append(f'(progn (format t "@ {i}~%") (read-only-this "{root / f}" {start} {end} "{package}" {"t" if timed else "nil"}))')
        last.write_text('\n'.join([*lines, '(format t "=~%")']) + '\n', encoding='utf-8')
        c = subprocess.run(
            [str(ctil), '--eval', str(work / 'packages.lisp'), str(root / 'tools/ci/reads.lisp'), str(last)],
            capture_output=True, text=True, errors='replace', timeout=timeout,
        )
        said = c.stdout.splitlines()
        if c.returncode == 0 and said and said[-1] == '=':
            break
        why = (c.stderr or c.stdout).strip().splitlines()
        why = why[0] if why else f'ctil exited {c.returncode}'
        at = [int(x[2:]) for x in said if re.fullmatch(r'@ \d+', x)]
        if not at:
            raise ValueError(f'the packages of the tree do not load: {why}')
        f, start, *_ = units[at[-1]]
        m = re.search(r'\?:(\d+): (.*)', why)
        line = int(m.group(1)) + texts[f].count(b'\n', 0, start) if m else 0
        what = re.sub(r'^read error: ', '', m.group(2)) if m else why
        if 'unterminated list' in what:
            line = unclosed(texts[f], start) or line
            what = 'a form that does not close: a parenthesis is missing'
        bad.append((f, line, re.sub(r': \(ERROR ".*$', '', what)))
        units = units[at[-1] + 1 :]
        if len(bad) >= MOST:
            break
    return bad


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--ctil', required=True, type=Path, help='Path to existing ctil binary')
    ap.add_argument('--root', type=Path, default=ROOT, help='Repository source root')
    ap.add_argument('--jobs', type=int, default=min(4, os.cpu_count() or 1), help='ctil processes at once')
    ap.add_argument('--timeout', type=int, default=120, help='seconds a process may take')
    args = ap.parse_args()
    root, ctil, t0 = args.root.resolve(), args.ctil.resolve(), time.monotonic()
    texts = {f: (root / f).read_bytes() for f in lisp_files(root)}
    if not texts:
        print(f'check-reads: no Lisp file under {root}', file=sys.stderr)
        return 2
    units = [u for f, b in texts.items() for u in units_of(f, b)]
    jobs = max(1, min(args.jobs, len(units)))
    shares, sizes = [[] for _ in range(jobs)], [0] * jobs
    for u in sorted(units, key=lambda u: -((u[2] - u[1]) or len(texts[u[0]]))):
        k = sizes.index(min(sizes))
        shares[k].append(u)
        sizes[k] += (u[2] - u[1]) or len(texts[u[0]])
    with tempfile.TemporaryDirectory(prefix='xspe-check-reads-') as td:
        work = Path(td)
        (work / 'packages.lisp').write_text(packages_text(texts), encoding='utf-8')
        try:
            with concurrent.futures.ThreadPoolExecutor(jobs) as pool:
                futures = [pool.submit(read_units, ctil, root, work, k, s, texts, args.timeout) for k, s in enumerate(shares)]
                bad = sorted(x for f in futures for x in f.result())
        except (ValueError, subprocess.TimeoutExpired) as e:
            print(f'check-reads: {e}')
            return 1
    for f, line, what in bad:
        print(f'{f}:{line}: {what}')
        if 'is not external' in what:
            print('  (a name that a macro exports: MACRO_EXPORTS in tools/ci/check-reads.py)')
    print(f'check-reads: {len(texts)} files, {len(bad)} that do not read, in {time.monotonic() - t0:.1f}s (jobs={jobs})')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
